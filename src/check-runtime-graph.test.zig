//
// Tests of check-runtime-graph: the graph of a small runtime package built here, the form it is
// written in, and the differences the check reports.
//

const std = @import("std");
const check = @import("check-runtime-graph.zig");
const pack_runtime = @import("pack-runtime.zig");
const pack_runtime_test = @import("pack-runtime.test.zig");
const runtime_pack = @import("lib/runtime-pack.zig");

const testing = std.testing;

//
// The graph of a package where starting a program reaches part a, which reaches builtins/c
// through a node of no part, and part b, which nothing starts, needs builtins/c and builtins
// and reads the member toJSON by text.
//
test "the graph of a package: startup, needs through nodes of no part, and reads" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const gpa = arena.allocator();
    const code = [_]u8{0x90} ** 16;
    const slot = [_]u8{0} ** 8;
    const code_flags = pack_runtime_test.code_flags;
    const slot_flags = pack_runtime.SHF_ALLOC | pack_runtime.SHF_WRITE;
    const object = try pack_runtime_test.build_object(gpa, .x86_64, &.{
        .{ .name = ".text.jsn_runtime_start", .flags = code_flags, .bytes = &code, .alignment = 16 },
        .{ .name = ".text.a.start", .flags = code_flags, .bytes = &code, .alignment = 16 },
        .{ .name = ".text.helper", .flags = code_flags, .bytes = &code, .alignment = 16 },
        .{ .name = ".text.builtins.c.go", .flags = code_flags, .bytes = &code, .alignment = 16 },
        .{ .name = ".text.b.run", .flags = code_flags, .bytes = &code, .alignment = 16 },
        .{ .name = ".text.builtins.thing", .flags = code_flags, .bytes = &code, .alignment = 16 },
        .{ .name = ".data.rel.ro.jsn_weak.member.toJSON:1", .flags = slot_flags, .bytes = &slot, .alignment = 8 },
        .{ .name = ".rodata.str1.1", .flags = pack_runtime_test.string_flags, .bytes = "toJSON\x00", .entry_size = 1 },
    }, &.{
        .{ .name = "jsn_runtime_start", .section = 1 },
        .{ .name = "a_start", .section = 2, .binding = 0 },
        .{ .name = "helper", .section = 3, .binding = 0 },
        .{ .name = "c_go", .section = 4, .binding = 0 },
        .{ .name = "b_run", .section = 5, .binding = 0 },
        .{ .name = "thing", .section = 6, .binding = 0 },
        .{ .name = "to_json_slot", .section = 7, .binding = 0, .kind = 1 },
        .{ .name = "", .section = 8, .binding = 0, .kind = pack_runtime.STT_SECTION },
    }, &.{
        .{ .section = 1, .offset = 0, .type = pack_runtime.R_X86_64_PC32, .symbol = 2, .addend = -4 },
        .{ .section = 2, .offset = 0, .type = pack_runtime.R_X86_64_PC32, .symbol = 3, .addend = -4 },
        .{ .section = 3, .offset = 0, .type = pack_runtime.R_X86_64_PC32, .symbol = 4, .addend = -4 },
        .{ .section = 5, .offset = 0, .type = pack_runtime.R_X86_64_PC32, .symbol = 4, .addend = -4 },
        .{ .section = 5, .offset = 4, .type = pack_runtime.R_X86_64_PC32, .symbol = 6, .addend = -4 },
        .{ .section = 5, .offset = 8, .type = pack_runtime.R_X86_64_PC32, .symbol = 8, .addend = -4 },
        .{ .section = 7, .offset = 0, .type = pack_runtime.R_X86_64_64, .symbol = 5 },
    });
    var problem: pack_runtime.Problem = .{};
    const bytes = try pack_runtime.pack_object(gpa, object, &problem);
    var pack: runtime_pack.RuntimePack = undefined;
    try runtime_pack.read_runtime_pack(bytes, &pack);
    const files = [_][]const u8{ "a", "b", "builtins", "builtins/c" };
    const graph = try check.graph_of(gpa, &pack, &files);

    try testing.expectEqual(@as(usize, 2), graph.len);
    try testing.expectEqualStrings(check.startup_part, graph[0].part);
    try testing.expectEqual(@as(usize, 2), graph[0].needs.len);
    try testing.expectEqualStrings("a", graph[0].needs[0]);
    try testing.expectEqualStrings("builtins/c", graph[0].needs[1]);
    try testing.expectEqualStrings("b", graph[1].part);
    // builtins/c is startup's, so b does not repeat it.
    try testing.expectEqual(@as(usize, 1), graph[1].needs.len);
    try testing.expectEqualStrings("builtins", graph[1].needs[0]);
    try testing.expectEqual(@as(usize, 1), graph[1].reads.len);
    try testing.expectEqualStrings("toJSON", graph[1].reads[0]);
}

//
// The written form reads back as the same entries.
//
test "a written graph reads back as the same entries" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const gpa = arena.allocator();
    const graph = [_]check.Entry{
        .{ .part = check.startup_part, .needs = &.{"runtime"} },
        .{ .part = "builtins/json", .needs = &.{ "array", "number-format" }, .reads = &.{ "rawJSON", "toJSON" } },
        .{ .part = "quoted\"part", .reads = &.{"@@iterator"} },
    };
    var out: std.Io.Writer.Allocating = .init(gpa);
    try check.write_graph(&out.writer, &graph);
    const text = try gpa.dupeZ(u8, out.written());
    const read = try std.zon.parse.fromSliceAlloc([]const check.Entry, gpa, text, null, .{});
    try testing.expectEqual(graph.len, read.len);
    for (graph, read) |want, got| {
        try testing.expectEqualStrings(want.part, got.part);
        try testing.expectEqual(want.needs.len, got.needs.len);
        for (want.needs, got.needs) |a, b| try testing.expectEqualStrings(a, b);
        try testing.expectEqual(want.reads.len, got.reads.len);
        for (want.reads, got.reads) |a, b| try testing.expectEqualStrings(a, b);
    }
}

//
// The check names a link the file lacks, a link the runtime lacks, a part listed twice and a
// part the runtime no longer has, and finds nothing when the two agree.
//
test "the check names each link the file and the runtime disagree on" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const gpa = arena.allocator();
    const found = [_]check.Entry{
        .{ .part = check.startup_part, .needs = &.{"runtime"} },
        .{ .part = "builtins/json", .needs = &.{"array"}, .reads = &.{"toJSON"} },
    };
    var quiet: std.Io.Writer.Allocating = .init(gpa);
    try testing.expectEqual(@as(usize, 0), try check.compare(gpa, &quiet.writer, "graph.zon", &found, &found));
    try testing.expectEqual(@as(usize, 0), quiet.written().len);

    const listed = [_]check.Entry{
        .{ .part = check.startup_part, .needs = &.{"runtime"} },
        .{ .part = "builtins/json", .needs = &.{"number-format"}, .reads = &.{"toJSON"} },
        .{ .part = "builtins/json", .needs = &.{"array"}, .reads = &.{"toJSON"} },
        .{ .part = "gone", .needs = &.{"array"} },
    };
    var out: std.Io.Writer.Allocating = .init(gpa);
    // Listed twice; the second entry is the one compared, so only gone's link differs.
    try testing.expectEqual(@as(usize, 2), try check.compare(gpa, &out.writer, "graph.zon", &listed, &found));
    try testing.expect(std.mem.indexOf(u8, out.written(), "builtins/json is listed twice") != null);
    try testing.expect(std.mem.indexOf(u8, out.written(), "gone lists array under needs, but the runtime holds no such reference") != null);

    const short = [_]check.Entry{
        .{ .part = check.startup_part, .needs = &.{"runtime"} },
        .{ .part = "builtins/json", .reads = &.{ "rawJSON", "toJSON" } },
    };
    var missing: std.Io.Writer.Allocating = .init(gpa);
    try testing.expectEqual(@as(usize, 2), try check.compare(gpa, &missing.writer, "graph.zon", &short, &found));
    try testing.expect(std.mem.indexOf(u8, missing.written(), "builtins/json needs array, which the file does not list") != null);
    try testing.expect(std.mem.indexOf(u8, missing.written(), "builtins/json lists rawJSON under reads") != null);
}
