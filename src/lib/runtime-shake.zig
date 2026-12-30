//
// Shakes a runtime package for one program: keeps the nodes the program reaches from the runtime
// functions its code calls and from jsn_runtime_start, through the links between nodes, lays
// them out in a read-only data segment, a code segment and a writable segment, and works out the
// bytes each relocation of a kept node writes once the linker knows where the runtime lands
// (docs/tree-shaking.md). The result is a RuntimeImage the linker places as it places an image
// read from an ELF executable, with each kept node written as a part of the executable that
// borrows the package's bytes and patches its relocations as it is written, so the compile holds
// no copy of the runtime.
//

const std = @import("std");
const executable_module = @import("executable.zig");
const runtime_image = @import("runtime-image.zig");
const runtime_pack = @import("runtime-pack.zig");
const target_module = @import("target.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const RelocationKind = runtime_pack.RelocationKind;
const RuntimeImage = runtime_image.RuntimeImage;
const RuntimePack = runtime_pack.RuntimePack;

//
// The error shake_runtime returns when a kept node has a relocation the layout cannot satisfy: an
// absolute address in a segment the program cannot write, which the loader could not move.
//
pub const ShakeError = error{InvalidRuntimePack} || Allocator.Error;

//
// One change to the bytes of a run of kept nodes, which the executable applies as it writes them.
//
pub const Patch = executable_module.Patch;

//
// The most a run of kept nodes copied as one may need its first node aligned to: the alignment
// of every node after it must divide this, or the run ends there.
//
pub const run_alignment: u64 = 64;

//
// Keeps the nodes of `pack` that the nodes `roots` reach and lays them out into `image`, which
// free_shaken_image frees. When `parents` is not null, it gets, for each node, the node that
// first reached it, or not_kept for a root or a node left out, so the compiler can say why each
// part is there.
//
pub fn shake_runtime(
    gpa: Allocator,
    pack: *const RuntimePack,
    roots: []const u32,
    image: *RuntimeImage,
    parents: ?[]u32,
) ShakeError!void {
    return shake_runtime_with_names(gpa, pack, roots, .{}, pack.page_size, image, parents);
}

//
// The property names a program uses, which keep the built-in methods of those names.
//
pub const ProgramNames = struct {
    //
    // The names.
    //
    names: []const []const u8 = &.{},

    //
    // Whether the program can name any property, so every built-in method is kept.
    //
    all: bool = false,

    //
    // The fixed starts of keys the program works out as it runs, as "get" in `value["get" +
    // part]`: each keeps the built-in members whose names start with it.
    //
    prefixes: []const []const u8 = &.{},

    //
    // The holders, as define.Holder names them (`object_prototype`, `array_prototype`), whose
    // every member the program can ask for by a key worked out as it runs, as `key in table`
    // does for an object of its own.
    //
    holders: []const []const u8 = &.{},
};

//
// The prefix of the names of the nodes that hold a built-in method's slot, which the method's
// name, a colon and a tag follow (src/runtime/builtins/define.zig). The slot's references are the method's code.
//
pub const member_slot_prefix = ".data.rel.ro.jsn_weak.member.";

//
// The prefix of the symbols at the marker of the built-in area that makes a global's value,
// jsn_global_ and the global's name.
//
pub const global_symbol_prefix = "jsn_global_";

//
// The prefix of the markers of the well-known symbols, as runtime_state.symbol_marker_prefix:
// reaching one keeps the methods keyed by that symbol, the members named symbol_member_prefix and
// the symbol's name.
//
pub const symbol_marker_prefix = "jsn_symbol_";

//
// What the name of a member keyed by a well-known symbol starts with, as
// define.symbol_member_prefix.
//
pub const symbol_member_prefix = "@@";

//
// The runtime symbol whose node, when kept, keeps every built-in method.
//
pub const all_members_symbol = "jsn_members_all";

//
// shake_runtime with `page_size`, the target's page size, to lay the segments out on, which
// also keeps a built-in method when both its slot is kept, because the
// code that defines it is, and its name is used: by `names`, or by a kept node that refers to a
// string of that text, which is how runtime code names a property it looks up.
//
pub fn shake_runtime_with_names(
    gpa: Allocator,
    pack: *const RuntimePack,
    roots: []const u32,
    names: ProgramNames,
    page_size: u64,
    image: *RuntimeImage,
    parents: ?[]u32,
) ShakeError!void {
    assert(std.math.isPowerOfTwo(page_size) and page_size >= runtime_image.page_size_min);
    const node_count: u32 = @intCast(pack.node_size.len);
    var reached = try std.DynamicBitSetUnmanaged.initEmpty(gpa, node_count);
    defer reached.deinit(gpa);
    // The string nodes whose text from their start has been taken as a name: the kept code
    // refers to the same strings many thousands of times, and a name is the same each time.
    var strings_named = try std.DynamicBitSetUnmanaged.initEmpty(gpa, node_count);
    defer strings_named.deinit(gpa);
    // The nodes found not to be strings, so the relocations that point at them are passed over
    // without looking at the node's name again.
    var not_strings = try std.DynamicBitSetUnmanaged.initEmpty(gpa, node_count);
    defer not_strings.deinit(gpa);
    if (parents) |list| {
        assert(list.len == node_count);
        @memset(list, runtime_image.not_kept);
    }
    var queue: std.ArrayList(u32) = .empty;
    defer queue.deinit(gpa);
    for (roots) |root| {
        assert(root < node_count);
        if (reached.isSet(root)) continue;
        reached.set(root);
        try queue.append(gpa, root);
    }
    var members: Members = .{};
    defer members.deinit(gpa);
    try members.collect(gpa, pack);
    const all_node: u32 = if (runtime_pack.find_symbol(pack, all_members_symbol)) |symbol| pack.symbols[symbol].node else runtime_pack.no_node;
    var walk: Walk = .{ .gpa = gpa, .pack = pack, .reached = &reached, .queue = &queue, .parents = parents, .members = &members };
    defer walk.live.deinit(gpa);
    defer walk.named.deinit(gpa);
    if (names.all) try walk.make_all_live();
    for (names.names) |name| try walk.make_live(name, runtime_image.not_kept);
    try walk.make_prefixes_live(names.prefixes);
    try walk.make_holders_live(names.holders);
    var next: usize = 0;
    while (next < queue.items.len) : (next += 1) {
        const node = queue.items[next];
        for (runtime_pack.node_edges_of(pack, node)) |edge| {
            if (edge >= node_count) return error.InvalidRuntimePack;
            try walk.reach(edge, node);
        }
        if (members.count() == 0 and members.global_markers.count() == 0) continue;
        if (node == all_node) try walk.make_all_live();
        if (members.symbol_markers.get(node)) |name| try walk.make_live(name, node);
        if (members.name_of_slot.get(node)) |name| {
            if (walk.live.get(name)) |by| try walk.reach_entries(node, by);
        }
        for (runtime_pack.node_relocations_of(pack, node)) |relocation| {
            if (relocation.target == runtime_pack.no_node) continue;
            if (not_strings.isSet(relocation.target)) continue;
            const from_start = string_offset(relocation) == 0;
            if (from_start and strings_named.isSet(relocation.target)) continue;
            if (!is_string_node(pack, relocation.target)) {
                not_strings.set(relocation.target);
                continue;
            }
            const text = string_text(pack, relocation) orelse continue;
            if (from_start) strings_named.set(relocation.target);
            try walk.make_live(text, node);
            // Runtime code that reads a global by its name, as node:path reads RegExp, keeps the
            // area that makes it.
            if (members.global_markers.get(text)) |marker| try walk.reach(marker, node);
        }
    }

    const node_addresses = try gpa.alloc(u32, node_count);
    errdefer gpa.free(node_addresses);
    @memset(node_addresses, runtime_image.not_kept);
    const live_nodes = try gpa.alloc(u32, queue.items.len);
    errdefer gpa.free(live_nodes);
    var segments: std.ArrayList(runtime_image.Segment) = .empty;
    errdefer segments.deinit(gpa);

    // Place the kept nodes in package order, which is segment order: read-only data, code, then
    // writable data followed by bss. Nodes that follow each other in the package and are both
    // kept stay as far apart as they are in the package, so a run of them is one copy of the
    // package's bytes.
    var address: u64 = 0;
    var live_count: usize = 0;
    var relocation_total: u64 = 0;
    var current: ?runtime_image.Segment = null;
    var runs: std.ArrayList(runtime_image.Run) = .empty;
    errdefer runs.deinit(gpa);
    var previous: u32 = runtime_image.not_kept;
    var iterator = reached.iterator(.{});
    while (iterator.next()) |index| {
        const node: u32 = @intCast(index);
        const kind = runtime_pack.node_kind_of(pack, node);
        const is_writable = kind == .data or kind == .bss;
        // Read-only data shares the code's segment: the linker puts both in the executable's
        // text segment, so a page boundary between them would only add padding.
        const is_executable = kind == .code or kind == .rodata;
        var starts_segment = false;
        if (current == null or current.?.is_writable != is_writable or current.?.is_executable != is_executable) {
            if (current) |segment| try segments.append(gpa, segment);
            address = std.mem.alignForward(u64, address, page_size);
            current = .{
                .file_offset = address,
                .file_size = 0,
                .address = address,
                .memory_size = 0,
                .is_writable = is_writable,
                .is_executable = is_executable,
                .alignment = page_size,
            };
            starts_segment = true;
        }
        const alignment = runtime_pack.node_alignment_of(pack, node);
        const continues = !starts_segment and kind != .bss and previous != runtime_image.not_kept and
            node == previous + 1 and runtime_pack.node_kind_of(pack, previous) == kind and
            alignment <= run_alignment and runs.items.len > 0;
        if (continues) {
            const run = &runs.items[runs.items.len - 1];
            address = run.address + (pack.node_content[node] - run.content_offset);
            run.size = @intCast(address + pack.node_size[node] - run.address);
            run.node_count += 1;
        } else {
            // A new run starts at an address with the same offset from a multiple of
            // run_alignment as its bytes have in the package, so every later node of the run
            // keeps its own alignment.
            const modulus = @max(alignment, run_alignment);
            const want = pack.node_content[node] % modulus;
            var start = std.mem.alignForward(u64, address, alignment);
            if (kind != .bss) {
                start = std.mem.alignBackward(u64, start, modulus) + want;
                if (start < address) start += modulus;
                try runs.append(gpa, .{
                    .first = @intCast(live_count),
                    .node_count = 1,
                    .address = @intCast(start),
                    .content_offset = pack.node_content[node],
                    .size = pack.node_size[node],
                });
            }
            address = start;
        }
        if (address + pack.node_size[node] > std.math.maxInt(u32)) return error.InvalidRuntimePack;
        node_addresses[node] = @intCast(address);
        live_nodes[live_count] = node;
        live_count += 1;
        address += pack.node_size[node];
        previous = node;
        const segment = &current.?;
        segment.memory_size = address - segment.address;
        if (kind != .bss) segment.file_size = segment.memory_size;
        relocation_total += runtime_pack.node_relocations_of(pack, node).len;
    }
    if (current) |segment| try segments.append(gpa, segment);
    assert(live_count == live_nodes.len);

    // The slots that hold absolute addresses, which the executable lists for its loader. They are
    // in address order, since the nodes are placed in order and each node's relocations are
    // sorted by offset.
    var slots: std.ArrayList(runtime_image.Relocation) = .empty;
    errdefer slots.deinit(gpa);
    for (live_nodes) |node| {
        for (runtime_pack.node_relocations_of(pack, node)) |relocation| {
            if (relocation.kind != @intFromEnum(RelocationKind.absolute64)) continue;
            if (relocation.target == runtime_pack.no_node) continue;
            // An entry of a table whose references keep nothing stays zero when its target is
            // left out.
            if (node_addresses[relocation.target] == runtime_image.not_kept) continue;
            const kind = runtime_pack.node_kind_of(pack, node);
            if (kind != .data) return error.InvalidRuntimePack;
            try slots.append(gpa, .{
                .address = node_addresses[node] + @as(u64, relocation.offset),
                .addend = target_address(node_addresses, relocation),
            });
        }
    }

    // The image names only jsn_runtime_start, the one symbol the linker looks up by name: the
    // others are found by their index in the package (symbol_address), so the names of the
    // package's thousands of symbols are never read.
    var symbols: std.StringHashMapUnmanaged(u64) = .empty;
    errdefer symbols.deinit(gpa);
    if (runtime_pack.find_symbol(pack, start_symbol)) |index| {
        const symbol = pack.symbols[index];
        if (symbol.node >= node_count) return error.InvalidRuntimePack;
        const base = node_addresses[symbol.node];
        if (base != runtime_image.not_kept) {
            try symbols.put(gpa, start_symbol, base + @as(u64, symbol.offset));
        }
    }

    const end_address = std.mem.alignForward(u64, address, page_size);
    const owned_segments = try segments.toOwnedSlice(gpa);
    errdefer gpa.free(owned_segments);
    const owned_slots = try slots.toOwnedSlice(gpa);
    errdefer gpa.free(owned_slots);
    const owned_runs = try runs.toOwnedSlice(gpa);
    image.* = .{
        .bytes = pack.bytes,
        .processor = pack.processor,
        .segments = owned_segments,
        .page_size = page_size,
        .end_address = end_address,
        .relocations = owned_slots,
        .symbols = symbols,
        .pack = pack,
        .node_addresses = node_addresses,
        .live_nodes = live_nodes,
        .runs = owned_runs,
        .relocation_total = relocation_total,
    };
}

//
// The runtime function the startup code calls, the one symbol a shaken image names.
//
pub const start_symbol = "jsn_runtime_start";

//
// Frees what shake_runtime allocated for `image`.
//
pub fn free_shaken_image(gpa: Allocator, image: *RuntimeImage) void {
    gpa.free(image.segments);
    gpa.free(image.relocations);
    image.symbols.deinit(gpa);
    gpa.free(image.node_addresses);
    gpa.free(image.live_nodes);
    gpa.free(image.runs);
    image.* = undefined;
}

//
// Returns the address, counted from the image's base address, that `relocation` refers to: its
// target node's address plus its addend, or the addend alone for an undefined weak symbol.
//
pub fn target_address(node_addresses: []const u32, relocation: runtime_pack.Relocation) u64 {
    if (relocation.target == runtime_pack.no_node) {
        return @bitCast(@as(i64, relocation.addend));
    }
    const base = node_addresses[relocation.target];
    assert(base != runtime_image.not_kept);
    return @bitCast(@as(i64, base) + relocation.addend);
}

//
// Returns the address of the runtime package's exported symbol `symbol` in the shaken `image`,
// counted from its base address.
//
pub fn symbol_address(image: *const RuntimeImage, symbol: u32) u64 {
    const pack = image.pack.?;
    const entry = pack.symbols[symbol];
    const base = image.node_addresses[entry.node];
    assert(base != runtime_image.not_kept);
    return base + @as(u64, entry.offset);
}

//
// The error relocation_patch returns when a relocation's target is too far from its place for
// the instruction to reach, which only a runtime over 128 MiB could cause.
//
pub const PatchError = error{RelocationOutOfRange};

//
// Works out the patches of the nodes of `run` into `patches`, which has room for one per
// relocation of its nodes, for a runtime whose base address is `base`, and returns how many it
// wrote. Each patch's offset counts from the start of the run.
//
pub fn run_patches(
    image: *const RuntimeImage,
    run: runtime_image.Run,
    base: u64,
    patches: []Patch,
) PatchError!usize {
    const pack = image.pack.?;
    var count: usize = 0;
    for (image.live_nodes[run.first..][0..run.node_count]) |node| {
        const node_offset = image.node_addresses[node] - run.address;
        for (runtime_pack.node_relocations_of(pack, node)) |relocation| {
            var patch = try relocation_patch(image, node, relocation, base);
            patch.offset += node_offset;
            patches[count] = patch;
            count += 1;
        }
    }
    return count;
}

//
// Works out the patch `relocation` of node `node` makes when the runtime's base address is
// `base`, reading the instruction it changes from the node's bytes.
//
pub fn relocation_patch(
    image: *const RuntimeImage,
    node: u32,
    relocation: runtime_pack.Relocation,
    base: u64,
) PatchError!Patch {
    const pack = image.pack.?;
    const place = base + image.node_addresses[node] + @as(u64, relocation.offset);
    const kind: RelocationKind = @enumFromInt(relocation.kind);
    if (relocation.target != runtime_pack.no_node and image.node_addresses[relocation.target] == runtime_image.not_kept) {
        // Only a table whose references keep nothing refers to a node that is left out, and its
        // entry stays zero.
        assert(runtime_pack.has_weak_references(pack, node));
        if (kind != .absolute64) return error.RelocationOutOfRange;
        return .{ .offset = relocation.offset, .size = 8, .value = 0 };
    }
    if (relocation.target == runtime_pack.no_node and kind != .absolute64) {
        // A call to an undefined weak symbol, which its caller only makes after finding the
        // symbol's address in a global offset table slot, which holds zero: as the ELF ABIs have
        // a linker do, the call goes to the next instruction instead.
        switch (kind) {
            .x86_64_pc32 => return .{ .offset = relocation.offset, .size = 4, .value = 0 },
            .aarch64_branch26 => {
                const bytes = runtime_pack.node_bytes(pack, node);
                const instruction = std.mem.readInt(u32, bytes[relocation.offset..][0..4], .little);
                return .{ .offset = relocation.offset, .size = 4, .value = (instruction & ~@as(u32, 0x3ffffff)) | 1 };
            },
            else => return error.RelocationOutOfRange,
        }
    }
    const relative = target_address(image.node_addresses, relocation);
    const target = if (relocation.target == runtime_pack.no_node) relative else base +% relative;
    switch (kind) {
        .absolute64 => return .{ .offset = relocation.offset, .size = 8, .value = target },
        .x86_64_pc32, .aarch64_prel32 => {
            const delta = @as(i64, @bitCast(target)) - @as(i64, @bitCast(place));
            const value = std.math.cast(i32, delta) orelse return error.RelocationOutOfRange;
            return .{ .offset = relocation.offset, .size = 4, .value = @as(u32, @bitCast(value)) };
        },
        else => {},
    }
    const bytes = runtime_pack.node_bytes(pack, node);
    const instruction = std.mem.readInt(u32, bytes[relocation.offset..][0..4], .little);
    const patched: u32 = switch (kind) {
        .aarch64_branch26 => blk: {
            const delta = @as(i64, @bitCast(target)) - @as(i64, @bitCast(place));
            if (delta & 3 != 0 or delta < -(1 << 27) or delta >= (1 << 27)) return error.RelocationOutOfRange;
            const field: u32 = @truncate(@as(u64, @bitCast(delta >> 2)) & 0x3ffffff);
            break :blk (instruction & ~@as(u32, 0x3ffffff)) | field;
        },
        .aarch64_page21 => blk: {
            const pages = @as(i64, @bitCast(target & ~@as(u64, 0xfff))) - @as(i64, @bitCast(place & ~@as(u64, 0xfff)));
            const delta = pages >> 12;
            if (delta < -(1 << 20) or delta >= (1 << 20)) return error.RelocationOutOfRange;
            const bits: u32 = @truncate(@as(u64, @bitCast(delta)) & 0x1fffff);
            const low = bits & 0x3;
            const high = bits >> 2;
            break :blk (instruction & ~(@as(u32, 0x3) << 29 | @as(u32, 0x7ffff) << 5)) | low << 29 | high << 5;
        },
        .aarch64_add_lo12 => (instruction & ~(@as(u32, 0xfff) << 10)) | @as(u32, @truncate(target & 0xfff)) << 10,
        .aarch64_load_store8_lo12,
        .aarch64_load_store16_lo12,
        .aarch64_load_store32_lo12,
        .aarch64_load_store64_lo12,
        .aarch64_load_store128_lo12,
        => blk: {
            const shift: u6 = @intCast(relocation.kind - @intFromEnum(RelocationKind.aarch64_load_store8_lo12));
            const field: u32 = @truncate((target & 0xfff) >> shift);
            break :blk (instruction & ~(@as(u32, 0xfff) << 10)) | field << 10;
        },
        .absolute64, .x86_64_pc32, .aarch64_prel32 => unreachable,
    };
    return .{ .offset = relocation.offset, .size = 4, .value = patched };
}

test {
    _ = @import("runtime-shake.test.zig");
}

//
// The built-in methods of a runtime package: the nodes that hold their slots, by name.
//
const Members = struct {
    //
    // The slot nodes of each name.
    //
    slots: std.StringHashMapUnmanaged(std.ArrayList(u32)) = .empty,

    //
    // The name of each slot node.
    //
    name_of_slot: std.AutoHashMapUnmanaged(u32, []const u8) = .empty,

    //
    // The holder of each slot node that has one, the name after the `@` at the end of its
    // section name (define.Holder).
    //
    holder_of_slot: std.AutoHashMapUnmanaged(u32, []const u8) = .empty,

    //
    // The marker node of the built-in area that makes each global, by the global's name, from
    // the package's symbols jsn_global_ and the name (src/runtime/builtins/registry.zig).
    //
    global_markers: std.StringHashMapUnmanaged(u32) = .empty,

    //
    // The name of the members keyed by each well-known symbol, `@@` and the symbol's name, by the
    // node of the symbol's marker (runtime_state.well_known_symbol), for the symbols some member
    // is keyed by.
    //
    symbol_markers: std.AutoHashMapUnmanaged(u32, []const u8) = .empty,

    //
    // Finds the slot nodes by their names.
    //
    fn collect(members: *Members, gpa: Allocator, pack: *const RuntimePack) Allocator.Error!void {
        for (0..pack.node_size.len) |index| {
            const node: u32 = @intCast(index);
            const name = runtime_pack.node_name_of(pack, node);
            if (!std.mem.startsWith(u8, name, member_slot_prefix)) continue;
            const rest = name[member_slot_prefix.len..];
            const colon = std.mem.lastIndexOfScalar(u8, rest, ':') orelse rest.len;
            const method = rest[0..colon];
            const entry = try members.slots.getOrPut(gpa, method);
            if (!entry.found_existing) entry.value_ptr.* = .empty;
            try entry.value_ptr.append(gpa, node);
            try members.name_of_slot.put(gpa, node, method);
            // The tag after the colon ends with `@` and the holder's name for a member of a
            // holder's object.
            if (colon < rest.len) {
                const tag = rest[colon + 1 ..];
                if (std.mem.indexOfScalar(u8, tag, '@')) |at| try members.holder_of_slot.put(gpa, node, tag[at + 1 ..]);
            }
        }
        for (pack.symbols) |symbol| {
            const name = runtime_pack.name_at(pack, symbol.name);
            if (std.mem.startsWith(u8, name, global_symbol_prefix)) {
                try members.global_markers.put(gpa, name[global_symbol_prefix.len..], symbol.node);
            } else if (std.mem.startsWith(u8, name, symbol_marker_prefix)) {
                const key = members.symbol_member(name[symbol_marker_prefix.len..]) orelse continue;
                try members.symbol_markers.put(gpa, symbol.node, key);
            }
        }
    }

    //
    // The name of the members keyed by the well-known symbol named `name`, `@@` and the name, as
    // the slots hold it, or null when no member is keyed by it.
    //
    fn symbol_member(members: *const Members, name: []const u8) ?[]const u8 {
        var buffer: [64]u8 = undefined;
        if (symbol_member_prefix.len + name.len > buffer.len) return null;
        @memcpy(buffer[0..symbol_member_prefix.len], symbol_member_prefix);
        @memcpy(buffer[symbol_member_prefix.len..][0..name.len], name);
        return members.slots.getKey(buffer[0 .. symbol_member_prefix.len + name.len]);
    }

    //
    // The number of names.
    //
    fn count(members: *const Members) usize {
        return members.slots.count();
    }

    //
    // Frees the lists.
    //
    fn deinit(members: *Members, gpa: Allocator) void {
        var lists = members.slots.valueIterator();
        while (lists.next()) |list| list.deinit(gpa);
        members.slots.deinit(gpa);
        members.name_of_slot.deinit(gpa);
        members.holder_of_slot.deinit(gpa);
        members.global_markers.deinit(gpa);
        members.symbol_markers.deinit(gpa);
    }
};

//
// The state of the walk over the nodes a program reaches.
//
const Walk = struct {
    gpa: Allocator,
    pack: *const RuntimePack,
    reached: *std.DynamicBitSetUnmanaged,
    queue: *std.ArrayList(u32),
    parents: ?[]u32,
    members: *const Members,

    //
    // The names of methods that are used.
    //
    live: std.StringHashMapUnmanaged(u32) = .empty,

    //
    // Every name make_live has been given, so a name the program and the runtime's strings give
    // many times is looked at once: its symbol and primordial members were made live the first
    // time.
    //
    named: std.StringHashMapUnmanaged(void) = .empty,

    //
    // Keeps `node`, reached from `parent`.
    //
    fn reach(walk: *Walk, node: u32, parent: u32) Allocator.Error!void {
        if (walk.reached.isSet(node)) return;
        walk.reached.set(node);
        if (walk.parents) |list| list[node] = parent;
        try walk.queue.append(walk.gpa, node);
    }

    //
    // Keeps the code of the method whose slot is `slot`.
    //
    fn reach_entries(walk: *Walk, slot: u32, by: u32) Allocator.Error!void {
        // The listing shows the node that named the method, or the slot when the program did.
        const parent = if (by == runtime_image.not_kept) slot else by;
        for (runtime_pack.node_relocations_of(walk.pack, slot)) |relocation| {
            if (relocation.target == runtime_pack.no_node) continue;
            try walk.reach(relocation.target, parent);
        }
    }

    //
    // Marks the methods named `name` used, by the node `by` or by the program when it is
    // not_kept, and keeps those whose slot is kept.
    //
    fn make_live(walk: *Walk, name: []const u8, by: u32) Allocator.Error!void {
        // A name that is no member's, no well-known symbol member's and no primordial's names
        // nothing, so it is passed over without being kept in `named`: a program's string
        // constants are most of the names, a million in a large program, and keeping each took
        // tens of megabytes.
        const may_name_symbol = !std.mem.startsWith(u8, name, symbol_member_prefix) and walk.members.symbol_member(name) != null;
        const may_be_primordial = name.len > 1 and std.ascii.isUpper(name[0]);
        if (!may_name_symbol and !may_be_primordial and !walk.members.slots.contains(name)) return;
        const seen = try walk.named.getOrPut(walk.gpa, name);
        if (seen.found_existing) return;
        // A name that is a well-known symbol's, as `iterator` in `Symbol.iterator`, names the
        // symbol too.
        if (!std.mem.startsWith(u8, name, symbol_member_prefix)) {
            if (walk.members.symbol_member(name)) |key| try walk.make_live(key, by);
        }
        // A primordial's name, such as ArrayPrototypePush or TypedArrayPrototypeGetLength, which
        // node's primordials make from a global's name and a member's, names the member.
        if (name.len > 1 and std.ascii.isUpper(name[0])) try walk.make_primordial_live(name, by);
        const slots = walk.members.slots.get(name) orelse return;
        const entry = try walk.live.getOrPut(walk.gpa, name);
        if (entry.found_existing) return;
        entry.value_ptr.* = by;
        for (slots.items) |slot| {
            if (walk.reached.isSet(slot)) try walk.reach_entries(slot, by);
        }
    }

    //
    // Marks used, by the program, every member whose name starts with one of `prefixes`.
    //
    fn make_prefixes_live(walk: *Walk, prefixes: []const []const u8) Allocator.Error!void {
        if (prefixes.len == 0) return;
        var names = walk.members.slots.keyIterator();
        while (names.next()) |name| {
            for (prefixes) |prefix| {
                if (!std.mem.startsWith(u8, name.*, prefix)) continue;
                try walk.make_live(name.*, runtime_image.not_kept);
                break;
            }
        }
    }

    //
    // Marks used, by the program, every member of the holders `holders` names.
    //
    fn make_holders_live(walk: *Walk, holders: []const []const u8) Allocator.Error!void {
        if (holders.len == 0) return;
        var slots = walk.members.holder_of_slot.iterator();
        while (slots.next()) |entry| {
            for (holders) |holder| {
                if (!std.mem.eql(u8, entry.value_ptr.*, holder)) continue;
                try walk.make_live(walk.members.name_of_slot.get(entry.key_ptr.*).?, runtime_image.not_kept);
                break;
            }
        }
    }

    //
    // Marks used the members a primordial's name `name` can name: when it starts with the name
    // of a global a built-in area makes followed by a capital letter, as Array in
    // ArrayPrototypePush, each part of the rest from a capital letter on, with that letter in
    // lower case, as `prototypePush` and `push`.
    //
    fn make_primordial_live(walk: *Walk, name: []const u8, by: u32) Allocator.Error!void {
        // A primordial's name is an identifier; the runtime's other strings, such as its error
        // messages, are not, and looking each of their capitals up took most of a compile.
        for (name) |byte| {
            if (!std.ascii.isAlphanumeric(byte) and byte != '_' and byte != '$') return;
        }
        var global_end: usize = 1;
        while (global_end < name.len) : (global_end += 1) {
            if (!std.ascii.isUpper(name[global_end])) continue;
            if (walk.members.global_markers.contains(name[0..global_end])) break;
        }
        if (global_end == name.len) return;
        var buffer: [128]u8 = undefined;
        var start: usize = global_end;
        while (start < name.len) : (start += 1) {
            if (!std.ascii.isUpper(name[start])) continue;
            const part = name[start..];
            if (part.len > buffer.len) continue;
            @memcpy(buffer[0..part.len], part);
            buffer[0] = std.ascii.toLower(buffer[0]);
            if (walk.members.slots.getKey(buffer[0..part.len])) |key| try walk.make_live(key, by);
            if (walk.members.symbol_member(buffer[0..part.len])) |key| try walk.make_live(key, by);
        }
    }

    //
    // Marks every method used.
    //
    fn make_all_live(walk: *Walk) Allocator.Error!void {
        var names = walk.members.slots.keyIterator();
        while (names.next()) |name| try walk.make_live(name.*, runtime_image.not_kept);
    }
};

//
// Whether `node` is one of the runtime's strings: read-only data whose name ends in `#` and its
// offset (src/pack-runtime.zig).
//
pub fn is_string_node(pack: *const RuntimePack, node: u32) bool {
    if (runtime_pack.node_kind_of(pack, node) != .rodata) return false;
    return std.mem.indexOfScalar(u8, runtime_pack.node_name_of(pack, node), '#') != null;
}

//
// The offset in its target node of the byte `relocation` points at: its addend, less the
// x86_64 pc32 relocation's own -4.
//
fn string_offset(relocation: runtime_pack.Relocation) i64 {
    var offset: i64 = relocation.addend;
    if (relocation.kind == @intFromEnum(RelocationKind.x86_64_pc32)) offset += 4;
    return offset;
}

//
// The text `relocation` points at when its target is one of the runtime's strings, a node whose
// name ends in `#` and its offset (src/pack-runtime.zig): its bytes from that place to the
// terminating zero. Null for any other target.
//
pub fn string_text(pack: *const RuntimePack, relocation: runtime_pack.Relocation) ?[]const u8 {
    if (relocation.target == runtime_pack.no_node) return null;
    if (!is_string_node(pack, relocation.target)) return null;
    const bytes = runtime_pack.node_bytes(pack, relocation.target);
    const offset = string_offset(relocation);
    if (offset < 0 or offset >= bytes.len) return null;
    const rest = bytes[@intCast(offset)..];
    return rest[0 .. std.mem.indexOfScalar(u8, rest, 0) orelse rest.len];
}
