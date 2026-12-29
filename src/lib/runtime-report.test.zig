//
// Tests of runtime-report: the listing of the test package's kept parts.
//

const std = @import("std");
const pack_runtime_test = @import("../pack-runtime.test.zig");
const runtime_image = @import("runtime-image.zig");
const runtime_pack = @import("runtime-pack.zig");
const runtime_report = @import("runtime-report.zig");
const runtime_shake = @import("runtime-shake.zig");

const testing = std.testing;

test "short_name leaves out the section prefix and a local name's .L" {
    try testing.expectEqualStrings("builtins.json.stringify", runtime_report.short_name(".text..Lbuiltins.json.stringify"));
    try testing.expectEqualStrings("gc.collect_garbage", runtime_report.short_name(".text.gc.collect_garbage"));
    try testing.expectEqualStrings("table", runtime_report.short_name(".data.rel.ro.table"));
    try testing.expectEqualStrings("counter", runtime_report.short_name(".bss.counter"));
    try testing.expectEqualStrings(".text.", runtime_report.short_name(".text."));
}

test "the listing gives each kept part, the largest first, with the chain that reached it" {
    const gpa = testing.allocator;
    var pack: runtime_pack.RuntimePack = undefined;
    const bytes = try pack_runtime_test.pack_x86_64_object(gpa, &pack);
    defer gpa.free(bytes);
    const start = pack.symbols[runtime_pack.find_symbol(&pack, "jsn_runtime_start").?].node;
    const table = pack.symbols[runtime_pack.find_symbol(&pack, "jsn_table").?].node;
    const parents = try gpa.alloc(u32, pack.node_size.len);
    defer gpa.free(parents);
    var image: runtime_image.RuntimeImage = undefined;
    try runtime_shake.shake_runtime(gpa, &pack, &.{ start, table }, &image, parents);
    defer runtime_shake.free_shaken_image(gpa, &image);

    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    try runtime_report.write_runtime_report(gpa, &image, parents, &.{
        .{ .node = start, .symbol = "jsn_runtime_start", .module_path = null },
        .{ .node = table, .symbol = "jsn_table", .module_path = "main.js" },
    }, "x86_64-linux", &out.writer);
    try testing.expectEqualStrings(
        "5 runtime parts, 52 bytes, in the executable for x86_64-linux.\n" ++
            "16\tjsn_runtime_start\tjsn_runtime_start, which starts every program\n" ++
            "16\thelper\tfrom jsn_runtime_start < jsn_runtime_start, which starts every program\n" ++
            "8\ttable\tjsn_table, which main.js calls\n" ++
            "8\tgot:weak\tfrom jsn_runtime_start < jsn_runtime_start, which starts every program\n" ++
            "4\tstring \"two\"\tfrom jsn_runtime_start < jsn_runtime_start, which starts every program\n",
        out.written(),
    );
}

test "the listing gives the file, line and column of a root's first call when it has them" {
    const gpa = testing.allocator;
    var pack: runtime_pack.RuntimePack = undefined;
    const bytes = try pack_runtime_test.pack_x86_64_object(gpa, &pack);
    defer gpa.free(bytes);
    const table = pack.symbols[runtime_pack.find_symbol(&pack, "jsn_table").?].node;
    const parents = try gpa.alloc(u32, pack.node_size.len);
    defer gpa.free(parents);
    var image: runtime_image.RuntimeImage = undefined;
    try runtime_shake.shake_runtime(gpa, &pack, &.{table}, &image, parents);
    defer runtime_shake.free_shaken_image(gpa, &image);

    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    try runtime_report.write_chain(&pack, parents, &.{
        .{ .node = table, .symbol = "jsn_table", .module_path = "main.js", .line = 3, .column = 7 },
    }, table, &out.writer);
    try testing.expectEqualStrings("jsn_table, which main.js:3:7 calls", out.written());
}
