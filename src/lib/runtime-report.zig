//
// Writes the listing `jsn --runtime-parts` prints: every part of the runtime a program's
// executable holds, with its size and why it is there, the chain of references from the runtime
// function the program's code calls, with the file, line and column of the first call, or from
// jsn_runtime_start, which every program runs, to the part (docs/tree-shaking.md). A part is a node of the runtime package: a function, a piece of
// data or a string.
//

const std = @import("std");
const runtime_image = @import("runtime-image.zig");
const runtime_pack = @import("runtime-pack.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const RuntimeImage = runtime_image.RuntimeImage;
const RuntimePack = runtime_pack.RuntimePack;

//
// Why a root node is in the program: the exported runtime symbol it holds and the module whose
// code calls it, or no module for jsn_runtime_start.
//
pub const Root = struct {
    //
    // The node.
    //
    node: u32,

    //
    // The name of the runtime symbol.
    //
    symbol: []const u8,

    //
    // The path of the first module whose code calls it, or null for the startup function.
    //
    module_path: ?[]const u8,

    //
    // The line and column in that module of the first call, from 1, or 0 when the listing does
    // not know them, as for a global's name or the global object.
    //
    line: u32 = 0,

    //
    // The column of that call, from 1, or 0 with `line`.
    //
    column: u32 = 0,
};

//
// The prefix of the runtime symbols that name the built-in area making a global's value, which
// the listing shows as the global's name.
//
pub const global_symbol_prefix = "jsn_global_";

//
// The runtime symbol that refers to every built-in area.
//
pub const all_areas_symbol = "jsn_area_all";

//
// The most bytes of a string's text the listing shows.
//
pub const string_preview_length: usize = 40;

//
// Writes the listing of the shaken `image` to `writer`: a heading line with the count and the
// total size, then one line per kept node, the largest first, each with its size in bytes, its
// name and the chain that reached it. `parents` gives, for each node, the node that reached it,
// and `roots` why each root is there.
//
pub fn write_runtime_report(
    gpa: Allocator,
    image: *const RuntimeImage,
    parents: []const u32,
    roots: []const Root,
    target_name: []const u8,
    writer: *std.Io.Writer,
) (Allocator.Error || std.Io.Writer.Error)!void {
    const pack = image.pack.?;
    const order = try gpa.dupe(u32, image.live_nodes);
    defer gpa.free(order);
    const BySize = struct {
        pack: *const RuntimePack,
        fn before(context: @This(), a: u32, b: u32) bool {
            const size_a = context.pack.node_size[a];
            const size_b = context.pack.node_size[b];
            if (size_a != size_b) return size_a > size_b;
            return a < b;
        }
    };
    std.mem.sort(u32, order, BySize{ .pack = pack }, BySize.before);
    var total: u64 = 0;
    for (order) |node| total += pack.node_size[node];
    try writer.print("{d} runtime parts, {d} bytes, in the executable for {s}.\n", .{ order.len, total, target_name });
    for (order) |node| {
        try writer.print("{d}\t", .{pack.node_size[node]});
        try write_part_name(pack, node, writer);
        try writer.writeAll("\t");
        try write_chain(pack, parents, roots, node, writer);
        try writer.writeAll("\n");
    }
}

//
// Writes the chain that reached `node`: each node that reached the one before it, then the root
// and why the root is there.
//
pub fn write_chain(
    pack: *const RuntimePack,
    parents: []const u32,
    roots: []const Root,
    node: u32,
    writer: *std.Io.Writer,
) std.Io.Writer.Error!void {
    var current = node;
    var steps: usize = 0;
    while (parents[current] != runtime_image.not_kept) {
        current = parents[current];
        try writer.writeAll(if (steps == 0) "from " else " < ");
        try write_part_name(pack, current, writer);
        steps += 1;
        assert(steps <= parents.len);
    }
    for (roots) |root| {
        if (root.node != current) continue;
        if (steps > 0) try writer.writeAll(" < ");
        if (root.module_path) |path| {
            if (std.mem.startsWith(u8, root.symbol, global_symbol_prefix)) {
                try writer.print("the global {s}, which {s} names", .{ root.symbol[global_symbol_prefix.len..], path });
            } else if (std.mem.eql(u8, root.symbol, all_areas_symbol)) {
                try writer.print("every built-in area, since {s} can reach the global object", .{path});
            } else if (root.line > 0) {
                try writer.print("{s}, which {s}:{d}:{d} calls", .{ root.symbol, path, root.line, root.column });
            } else {
                try writer.print("{s}, which {s} calls", .{ root.symbol, path });
            }
        } else {
            try writer.print("{s}, which starts every program", .{root.symbol});
        }
        return;
    }
}

//
// Writes the name of `node`: its function or data, without the section prefix the object gives
// it, or `string` and the start of the text for a string.
//
pub fn write_part_name(pack: *const RuntimePack, node: u32, writer: *std.Io.Writer) std.Io.Writer.Error!void {
    const name = runtime_pack.node_name_of(pack, node);
    if (std.mem.indexOfScalar(u8, name, '#') != null and runtime_pack.node_kind_of(pack, node) == .rodata) {
        const text = runtime_pack.node_bytes(pack, node);
        const shown = text[0..@min(text.len -| 1, string_preview_length)];
        try writer.writeAll("string \"");
        for (shown) |byte| {
            if (byte >= 0x20 and byte < 0x7f and byte != '"' and byte != '\\') {
                try writer.writeByte(byte);
            } else {
                try writer.print("\\x{x:0>2}", .{byte});
            }
        }
        try writer.writeAll(if (text.len -| 1 > string_preview_length) "...\"" else "\"");
        return;
    }
    try writer.writeAll(short_name(name));
}

//
// Returns `name` without the section prefix: `.text.`, `.rodata.`, `.data.rel.ro.`, `.data.` or
// `.bss.`, and the `.L` of a local name after it.
//
pub fn short_name(name: []const u8) []const u8 {
    const prefixes = [_][]const u8{ ".text.", ".rodata.", ".data.rel.ro.", ".data.", ".bss." };
    var rest = name;
    for (prefixes) |prefix| {
        if (std.mem.startsWith(u8, rest, prefix)) {
            rest = rest[prefix.len..];
            break;
        }
    }
    if (std.mem.startsWith(u8, rest, ".L")) rest = rest[2..];
    return if (rest.len > 0) rest else name;
}

test {
    _ = @import("runtime-report.test.zig");
}
