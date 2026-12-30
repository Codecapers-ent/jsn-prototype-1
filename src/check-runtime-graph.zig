//
// The check-runtime-graph command, which `zig build` runs in a debug build: it reads the x86_64
// runtime package (src/lib/runtime-pack.zig) and works out the graph of the runtime's parts from
// the package's real references, then compares it with src/runtime/graph.zon, the listing of
// what each part needs that a person keeps (docs/runtime-graph.md). It changes nothing. Where
// the two disagree it names both ends of each link and fails, so a link is cut by two edits: the
// code that made the reference and the line in the file. It runs only in the build: none of it
// goes into the compiler or an executable.
//
// A part is a source file of src/runtime/, named by its path without `.zig`, as
// `builtins/json`, and holds the package's nodes whose names start with the file's namespace,
// as `builtins.json.stringify` does. Every other node, such as a constant, a string, the
// standard library's code, a C library's or a member's slot, belongs to no part and passes the
// references through it on to the parts it reaches, so a part needs each part its own nodes reach
// directly or through nodes of no part. A built-in area's marker (`marker_of` in registry.zig),
// which `runtime_state.intrinsic` refers to, passes its references through too, so a part that
// reads an intrinsic needs the file that installs it. `reads` lists the built-in members a part
// names by text, as the linker sees them (runtime-shake.zig). `startup` lists every part that
// starting a program reaches, from jsn_runtime_start, and no other part repeats one of those.
//
// `print` writes the graph the package holds to standard output in graph.zon's form: it made the
// file, once, and shows a person what an entry should now say.
//

const std = @import("std");
const runtime_pack = @import("lib/runtime-pack.zig");
const runtime_report = @import("lib/runtime-report.zig");
const runtime_shake = @import("lib/runtime-shake.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const RuntimePack = runtime_pack.RuntimePack;

//
// The text main prints when the arguments are wrong.
//
pub const usage_text =
    \\Usage: check-runtime-graph check <package> <runtime-source-directory> <graph.zon>
    \\       check-runtime-graph print <package> <runtime-source-directory>
    \\check compares graph.zon with the graph of the runtime's parts that <package> holds and
    \\fails naming each link they disagree on; print writes the package's graph.
    \\
;

//
// The name of the entry that lists what starting a program reaches.
//
pub const startup_part = "startup";

//
// The runtime symbol starting a program begins at.
//
pub const start_symbol = "jsn_runtime_start";

//
// One entry of graph.zon: a part, the parts it needs and the members it reads.
//
pub const Entry = struct {
    //
    // The part, as `builtins/json`, or `startup`.
    //
    part: []const u8,

    //
    // The parts it needs, sorted.
    //
    needs: []const []const u8 = &.{},

    //
    // The names of the built-in members it reads by text, sorted.
    //
    reads: []const []const u8 = &.{},
};

//
// Runs the command the first argument names, then exits: 0 when the graph matches or was
// printed, 1 with each difference on standard error when it does not, and 2 for wrong
// arguments.
//
pub fn main(init: std.process.Init) !void {
    const gpa = init.arena.allocator();
    const arguments = try init.minimal.args.toSlice(gpa);
    var stderr_buffer: [4096]u8 = undefined;
    var stderr_writer = std.Io.File.stderr().writer(init.io, &stderr_buffer);
    const stderr = &stderr_writer.interface;
    const is_check = arguments.len == 5 and std.mem.eql(u8, arguments[1], "check");
    const is_print = arguments.len == 4 and std.mem.eql(u8, arguments[1], "print");
    if (!is_check and !is_print) {
        try stderr.writeAll(usage_text);
        try stderr.flush();
        std.process.exit(2);
    }
    const cwd = std.Io.Dir.cwd();
    const bytes = try cwd.readFileAlloc(init.io, arguments[2], gpa, .unlimited);
    var pack: RuntimePack = undefined;
    runtime_pack.read_runtime_pack(bytes, &pack) catch {
        try stderr.print("check-runtime-graph: {s} is not a runtime package.\n", .{arguments[2]});
        try stderr.flush();
        std.process.exit(1);
    };
    const files = try runtime_files(gpa, init.io, arguments[3]);
    const found = try graph_of(gpa, &pack, files);
    if (is_print) {
        var stdout_buffer: [4096]u8 = undefined;
        var stdout_writer = std.Io.File.stdout().writer(init.io, &stdout_buffer);
        try write_graph(&stdout_writer.interface, found);
        try stdout_writer.interface.flush();
        return;
    }
    const text = try cwd.readFileAllocOptions(init.io, arguments[4], gpa, .unlimited, .of(u8), 0);
    var diagnostics: std.zon.parse.Diagnostics = .{};
    const listed = std.zon.parse.fromSliceAlloc([]const Entry, gpa, text, &diagnostics, .{}) catch {
        try stderr.print("check-runtime-graph: {s} could not be read: {f}\n", .{ arguments[4], diagnostics });
        try stderr.flush();
        std.process.exit(1);
    };
    const problems = try compare(gpa, stderr, arguments[4], listed, found);
    try stderr.flush();
    if (problems > 0) std.process.exit(1);
}

//
// The runtime's source files below `directory`, as their paths without `.zig`, leaving out the
// unit tests' files, which are never in the package.
//
pub fn runtime_files(gpa: Allocator, io: std.Io, directory: []const u8) ![]const []const u8 {
    var dir = try std.Io.Dir.cwd().openDir(io, directory, .{ .iterate = true });
    defer dir.close(io);
    var walker = try dir.walk(gpa);
    defer walker.deinit();
    var made: std.ArrayList([]const u8) = .empty;
    while (try walker.next(io)) |entry| {
        if (entry.kind != .file) continue;
        if (!std.mem.endsWith(u8, entry.path, ".zig")) continue;
        if (std.mem.endsWith(u8, entry.path, ".test.zig")) continue;
        const path = try gpa.dupe(u8, entry.path[0 .. entry.path.len - ".zig".len]);
        std.mem.replaceScalar(u8, path, '\\', '/');
        try made.append(gpa, path);
    }
    std.mem.sort([]const u8, made.items, {}, less_text);
    return made.items;
}

//
// Orders text by its bytes, for sorting names.
//
fn less_text(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.order(u8, a, b) == .lt;
}

//
// The part each node of `pack` belongs to, as an index into `files`, or null for a node of no
// part: the file whose namespace, the path with `/` as `.`, is the longest that starts the
// node's name and is followed by a `.` there. A built-in area's marker is of no part.
//
pub fn parts_of_nodes(gpa: Allocator, pack: *const RuntimePack, files: []const []const u8) ![]?u32 {
    var namespaces: std.StringHashMapUnmanaged(u32) = .empty;
    defer namespaces.deinit(gpa);
    var longest: usize = 0;
    for (files, 0..) |file, index| {
        const namespace = try gpa.dupe(u8, file);
        std.mem.replaceScalar(u8, namespace, '/', '.');
        try namespaces.put(gpa, namespace, @intCast(index));
        longest = @max(longest, namespace.len);
    }
    const node_count = pack.node_size.len;
    const made = try gpa.alloc(?u32, node_count);
    for (made, 0..) |*part, index| {
        part.* = null;
        const name = runtime_report.short_name(runtime_pack.node_name_of(pack, @intCast(index)));
        if (std.mem.indexOf(u8, name, ".marker_of(") != null) continue;
        // The longest namespace first, so builtins.json wins over builtins.
        var end = @min(name.len, longest);
        while (end > 0) : (end -= 1) {
            if (end >= name.len or name[end] != '.') continue;
            if (namespaces.get(name[0..end])) |file| {
                part.* = file;
                break;
            }
        }
    }
    return made;
}

//
// The names of the built-in members, as the member slots' section names give them.
//
pub fn member_names(gpa: Allocator, pack: *const RuntimePack) !std.StringHashMapUnmanaged(void) {
    var made: std.StringHashMapUnmanaged(void) = .empty;
    for (0..pack.node_size.len) |index| {
        const name = runtime_pack.node_name_of(pack, @intCast(index));
        if (!std.mem.startsWith(u8, name, runtime_shake.member_slot_prefix)) continue;
        const rest = name[runtime_shake.member_slot_prefix.len..];
        const colon = std.mem.lastIndexOfScalar(u8, rest, ':') orelse rest.len;
        try made.put(gpa, rest[0..colon], {});
    }
    return made;
}

//
// Works out the graph `pack` holds: an entry for startup, then one for each part that needs a
// part startup does not reach or reads a member, sorted by part.
//
pub fn graph_of(gpa: Allocator, pack: *const RuntimePack, files: []const []const u8) ![]const Entry {
    const node_count: u32 = @intCast(pack.node_size.len);
    const part_of = try parts_of_nodes(gpa, pack, files);
    var members = try member_names(gpa, pack);
    defer members.deinit(gpa);

    // What starting a program reaches, through every reference.
    var started = try std.DynamicBitSetUnmanaged.initEmpty(gpa, files.len);
    {
        var reached = try std.DynamicBitSetUnmanaged.initEmpty(gpa, node_count);
        defer reached.deinit(gpa);
        var queue: std.ArrayList(u32) = .empty;
        defer queue.deinit(gpa);
        const symbol = runtime_pack.find_symbol(pack, start_symbol) orelse return error.InvalidRuntimePack;
        const root = pack.symbols[symbol].node;
        reached.set(root);
        try queue.append(gpa, root);
        var next: usize = 0;
        while (next < queue.items.len) : (next += 1) {
            const node = queue.items[next];
            if (part_of[node]) |part| started.set(part);
            for (runtime_pack.node_edges_of(pack, node)) |edge| {
                if (edge >= node_count or reached.isSet(edge)) continue;
                reached.set(edge);
                try queue.append(gpa, edge);
            }
        }
    }

    // The nodes of each part.
    const nodes_of = try gpa.alloc(std.ArrayList(u32), files.len);
    for (nodes_of) |*list| list.* = .empty;
    for (part_of, 0..) |part, node| {
        if (part) |index| try nodes_of[index].append(gpa, @intCast(node));
    }

    var entries: std.ArrayList(Entry) = .empty;
    var startup_needs: std.ArrayList([]const u8) = .empty;
    for (files, 0..) |file, index| {
        if (started.isSet(index)) try startup_needs.append(gpa, file);
    }
    try entries.append(gpa, .{ .part = startup_part, .needs = startup_needs.items });

    var seen = try std.DynamicBitSetUnmanaged.initEmpty(gpa, node_count);
    defer seen.deinit(gpa);
    var queue: std.ArrayList(u32) = .empty;
    defer queue.deinit(gpa);
    for (files, 0..) |file, index| {
        // Each part's own nodes and the nodes of no part they reach, stopping at other parts.
        seen.unsetAll();
        queue.clearRetainingCapacity();
        var needed = try std.DynamicBitSetUnmanaged.initEmpty(gpa, files.len);
        defer needed.deinit(gpa);
        var reads: std.StringArrayHashMapUnmanaged(void) = .empty;
        for (nodes_of[index].items) |node| {
            seen.set(node);
            try queue.append(gpa, node);
        }
        var next: usize = 0;
        while (next < queue.items.len) : (next += 1) {
            const node = queue.items[next];
            for (runtime_pack.node_relocations_of(pack, node)) |relocation| {
                const text = runtime_shake.string_text(pack, relocation) orelse continue;
                if (members.contains(text)) try reads.put(gpa, text, {});
            }
            for (runtime_pack.node_edges_of(pack, node)) |edge| {
                if (edge >= node_count or seen.isSet(edge)) continue;
                seen.set(edge);
                if (part_of[edge]) |other| {
                    if (other != index) needed.set(other);
                    continue;
                }
                try queue.append(gpa, edge);
            }
        }
        var needs: std.ArrayList([]const u8) = .empty;
        var parts = needed.iterator(.{});
        while (parts.next()) |other| {
            if (!started.isSet(other)) try needs.append(gpa, files[other]);
        }
        const read_names = try gpa.dupe([]const u8, reads.keys());
        std.mem.sort([]const u8, read_names, {}, less_text);
        if (needs.items.len == 0 and read_names.len == 0) continue;
        try entries.append(gpa, .{ .part = file, .needs = needs.items, .reads = read_names });
    }
    return entries.items;
}

//
// Writes `graph` in graph.zon's form: one entry to a part and one name to a line, so a diff of
// the file shows exactly which link changed.
//
pub fn write_graph(writer: *std.Io.Writer, graph: []const Entry) !void {
    try writer.writeAll("// What each part of the runtime needs: docs/runtime-graph.md. `zig build` checks it against\n");
    try writer.writeAll("// the runtime's real references, and `zig build runtime-graph` prints what it finds.\n");
    try writer.writeAll(".{\n");
    for (graph) |entry| {
        try writer.writeAll("    .{\n        .part = ");
        try write_text(writer, entry.part);
        try writer.writeAll(",\n");
        try write_list(writer, "needs", entry.needs);
        try write_list(writer, "reads", entry.reads);
        try writer.writeAll("    },\n");
    }
    try writer.writeAll("}\n");
}

//
// Writes the field `field` of an entry, a list of names, one to a line, or nothing when it is
// empty.
//
fn write_list(writer: *std.Io.Writer, field: []const u8, names: []const []const u8) !void {
    if (names.len == 0) return;
    try writer.print("        .{s} = .{{\n", .{field});
    for (names) |name| {
        try writer.writeAll("            ");
        try write_text(writer, name);
        try writer.writeAll(",\n");
    }
    try writer.writeAll("        },\n");
}

//
// Writes `text` as a ZON string literal.
//
fn write_text(writer: *std.Io.Writer, text: []const u8) !void {
    try writer.writeByte('"');
    for (text) |byte| {
        switch (byte) {
            '"', '\\' => {
                try writer.writeByte('\\');
                try writer.writeByte(byte);
            },
            0x20...0x21, 0x23...0x5b, 0x5d...0x7e => try writer.writeByte(byte),
            else => try writer.print("\\x{x:0>2}", .{byte}),
        }
    }
    try writer.writeByte('"');
}

//
// Compares the graph the file `path` lists with the one the package holds, writing a line for
// each link that differs, and gives how many it wrote.
//
pub fn compare(
    gpa: Allocator,
    writer: *std.Io.Writer,
    path: []const u8,
    listed: []const Entry,
    found: []const Entry,
) !usize {
    var problems: usize = 0;
    var listed_by_part: std.StringHashMapUnmanaged(Entry) = .empty;
    defer listed_by_part.deinit(gpa);
    for (listed) |entry| {
        const slot = try listed_by_part.getOrPut(gpa, entry.part);
        if (slot.found_existing) {
            try writer.print("{s}: {s} is listed twice: keep one entry for it.\n", .{ path, entry.part });
            problems += 1;
        }
        slot.value_ptr.* = entry;
    }
    var found_by_part: std.StringHashMapUnmanaged(Entry) = .empty;
    defer found_by_part.deinit(gpa);
    for (found) |entry| try found_by_part.put(gpa, entry.part, entry);
    for (found) |entry| {
        const mine = listed_by_part.get(entry.part) orelse Entry{ .part = entry.part };
        problems += try compare_list(writer, path, entry.part, "needs", mine.needs, entry.needs);
        problems += try compare_list(writer, path, entry.part, "reads", mine.reads, entry.reads);
    }
    for (listed) |entry| {
        if (found_by_part.contains(entry.part)) continue;
        problems += try compare_list(writer, path, entry.part, "needs", entry.needs, &.{});
        problems += try compare_list(writer, path, entry.part, "reads", entry.reads, &.{});
    }
    return problems;
}

//
// Compares one list of an entry, `listed` in the file with `found` in the package, writing a line
// for each name that is in only one of them, and gives how many it wrote.
//
fn compare_list(
    writer: *std.Io.Writer,
    path: []const u8,
    part: []const u8,
    field: []const u8,
    listed: []const []const u8,
    found: []const []const u8,
) !usize {
    var problems: usize = 0;
    for (found) |name| {
        if (contains(listed, name)) continue;
        try writer.print("{s}: {s} {s} {s}, which the file does not list: add the link, or take out the reference in the code.\n", .{ path, part, field, name });
        problems += 1;
    }
    for (listed) |name| {
        if (contains(found, name)) continue;
        try writer.print("{s}: {s} lists {s} under {s}, but the runtime holds no such reference: take the line out.\n", .{ path, part, name, field });
        problems += 1;
    }
    return problems;
}

//
// Whether `names` holds `name`.
//
fn contains(names: []const []const u8, name: []const u8) bool {
    for (names) |each| {
        if (std.mem.eql(u8, each, name)) return true;
    }
    return false;
}

test {
    _ = @import("check-runtime-graph.test.zig");
}
