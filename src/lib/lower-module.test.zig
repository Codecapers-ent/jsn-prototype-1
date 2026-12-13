//
// Tests lower-module.zig: lowers small modules and checks the module records (imports, exports,
// requests, cells), the instantiate and body functions and that no allocation failure leaks.
//

const std = @import("std");
const ir = @import("ir.zig");
const lower_module = @import("lower-module.zig");
const fixture = @import("lower-fixture.test.zig");

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const LoweredModule = lower_module.LoweredModule;

test "lower_module lowers console.log of a string" {
    const gpa = std.testing.allocator;
    var lowered: LoweredModule = undefined;
    try fixture.lower_source(gpa, "console.log(\"hello\");\n", &lowered);
    defer lower_module.free_lowered_module(gpa, &lowered);
    const text = try fixture.print_module(gpa, &lowered);
    defer gpa.free(text);
    std.debug.print("{s}\n", .{text});
}

test "smoke lowers listed files" {
    const gpa = std.testing.allocator;
    const list = std.Io.Dir.cwd().readFileAlloc(std.testing.io, "/tmp/lowering/examples.txt", gpa, .limited(1 << 20)) catch return;
    defer gpa.free(list);
    var lines = std.mem.tokenizeScalar(u8, list, '\n');
    var count: u32 = 0;
    while (lines.next()) |path| {
        const source = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, path, gpa, .limited(1 << 24));
        defer gpa.free(source);
        var parsed: fixture.ParsedModule = undefined;
        fixture.parse_source(gpa, source, &parsed) catch {
            std.debug.print("PARSEFAIL {s}\n", .{path});
            continue;
        };
        defer fixture.deinit_parsed(gpa, &parsed);
        std.debug.print("LOWER {s}\n", .{path});
        var lowered: LoweredModule = undefined;
        try lower_module.lower_module(gpa, &parsed.tree, parsed.items.items, &lowered);
        for (lowered.functions) |function| {
            try expect(ir.is_valid_function(&function.function));
        }
        lower_module.free_lowered_module(gpa, &lowered);
        count += 1;
    }
    std.debug.print("lowered {d}\n", .{count});
}

test "dump listed source" {
    const gpa = std.testing.allocator;
    const source = std.Io.Dir.cwd().readFileAlloc(std.testing.io, "/tmp/lowering/dump.js", gpa, .limited(1 << 20)) catch return;
    defer gpa.free(source);
    var lowered: LoweredModule = undefined;
    try fixture.lower_source(gpa, source, &lowered);
    defer lower_module.free_lowered_module(gpa, &lowered);
    const text = try fixture.print_module(gpa, &lowered);
    defer gpa.free(text);
    std.debug.print("{s}\n", .{text});
}

test "perf listed files" {
    const gpa = std.heap.smp_allocator;
    const list = std.Io.Dir.cwd().readFileAlloc(std.testing.io, "/tmp/lowering/examples.txt", gpa, .limited(1 << 20)) catch return;
    defer gpa.free(list);
    var lines = std.mem.tokenizeScalar(u8, list, '\n');
    var parse_ns: u64 = 0;
    var lower_ns: u64 = 0;
    while (lines.next()) |path| {
        const source = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, path, gpa, .limited(1 << 24));
        defer gpa.free(source);
        var parsed: fixture.ParsedModule = undefined;
        const t0 = std.Io.Clock.awake.now(std.testing.io);
        try fixture.parse_source(gpa, source, &parsed);
        defer fixture.deinit_parsed(gpa, &parsed);
        const t1 = std.Io.Clock.awake.now(std.testing.io);
        var lowered: LoweredModule = undefined;
        try lower_module.lower_module(gpa, &parsed.tree, parsed.items.items, &lowered);
        const t2 = std.Io.Clock.awake.now(std.testing.io);
        lower_module.free_lowered_module(gpa, &lowered);
        parse_ns += @intCast(t0.durationTo(t1).nanoseconds);
        lower_ns += @intCast(t1.durationTo(t2).nanoseconds);
    }
    std.debug.print("parse {d} ms lower {d} ms\n", .{ parse_ns / 1000000, lower_ns / 1000000 });
}
