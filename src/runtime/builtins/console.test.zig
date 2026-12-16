//
// Tests for console.zig.
//

const std = @import("std");
const console = @import("console.zig");

const expectEqual = std.testing.expectEqual;

test "parse_integer_prefix reads decimal and hex prefixes" {
    try expectEqual(@as(f64, 42), console.parse_integer_prefix("42abc"));
    try expectEqual(@as(f64, 16), console.parse_integer_prefix("0x10"));
    try expectEqual(@as(f64, -7), console.parse_integer_prefix("  -7.9"));
    try expectEqual(@as(f64, 1), console.parse_integer_prefix("1e+21"));
    try std.testing.expect(std.math.isNan(console.parse_integer_prefix("abc")));
    try std.testing.expect(std.math.isNan(console.parse_integer_prefix("+")));
}

test "parse_float_prefix reads the longest decimal literal" {
    try expectEqual(@as(f64, 3.25), console.parse_float_prefix("3.25"));
    try expectEqual(@as(f64, -0.5), console.parse_float_prefix(" -.5x"));
    try expectEqual(@as(f64, 5), console.parse_float_prefix("5."));
    try expectEqual(@as(f64, 1500), console.parse_float_prefix("1.5e3e"));
    try expectEqual(@as(f64, 2), console.parse_float_prefix("2e+"));
    try expectEqual(std.math.inf(f64), console.parse_float_prefix("+Infinityx"));
    try std.testing.expect(std.math.isNan(console.parse_float_prefix(".")));
    try std.testing.expect(std.math.isNan(console.parse_float_prefix("x1")));
}

test "__skip_space and __count_digits" {
    try expectEqual(@as(usize, 3), console.__skip_space(" \t\n1"));
    try expectEqual(@as(usize, 0), console.__skip_space(""));
    try expectEqual(@as(usize, 2), console.__count_digits("12a3"));
}

const test_runtime = @import("../test-runtime.zig");
const inspect = @import("../inspect.zig");
const runtime_state = @import("../runtime-state.zig");
const value_module = @import("../value.zig");
const define = @import("define.zig");

fn expect_format(rt: *runtime_state.Runtime, arguments: []const value_module.Value, expected: []const u8) !void {
    var text: inspect.Text = .empty;
    defer text.deinit(runtime_state.system_allocator(rt));
    try console.format_arguments(rt, &text, arguments);
    try std.testing.expectEqualStrings(expected, text.items);
}

test "format_arguments expands every directive" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const t = test_runtime.text;
    const n = test_runtime.number;
    const nested = try test_runtime.call_value(rt, "JSON.parse", value_module.undefined_value, &.{t(rt, "{\"a\":{\"b\":1}}")});
    const symbol = try test_runtime.call_value(rt, "Symbol", value_module.undefined_value, &.{t(rt, "s")});
    const big = try test_runtime.call_value(rt, "BigInt", value_module.undefined_value, &.{n(12)});
    try expect_format(rt, &.{}, "");
    try expect_format(rt, &.{t(rt, "plain")}, "plain");
    try expect_format(rt, &.{ n(1), t(rt, "x"), n(2) }, "1 x 2");
    try expect_format(rt, &.{ t(rt, "a%"), n(1) }, "a% 1");
    try expect_format(rt, &.{ t(rt, "%% %q %s"), t(rt, "v") }, "% %q v");
    try expect_format(rt, &.{ t(rt, "%s %s"), n(1) }, "1 %s");
    try expect_format(rt, &.{ t(rt, "%s|%s|%s"), nested, symbol, n(3) }, "{ a: [Object] }|Symbol(s)|3");
    try expect_format(rt, &.{ t(rt, "%d|%d|%d|%d"), big, symbol, t(rt, "7"), value_module.undefined_value }, "12n|NaN|7|NaN");
    try expect_format(rt, &.{ t(rt, "%i|%i|%i"), big, symbol, t(rt, "42.9x") }, "12n|NaN|42");
    try expect_format(rt, &.{ t(rt, "%f|%f|%f"), big, symbol, t(rt, "1.5e1z") }, "12|NaN|15");
    try expect_format(rt, &.{ t(rt, "%j|%j"), nested, value_module.undefined_value }, "{\"a\":{\"b\":1}}|undefined");
    try expect_format(rt, &.{ t(rt, "%o"), nested }, "{ a: { b: 1 } }");
    try expect_format(rt, &.{ t(rt, "%O%c|"), nested, t(rt, "color: red") }, "{ a: { b: 1 } }|");
    try expect_format(rt, &.{ t(rt, "%s"), t(rt, "a"), nested, t(rt, "b") }, "a { a: { b: 1 } } b");
}

test "format_arguments prints [Circular] for %j of a cycle" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const t = test_runtime.text;
    const list = try test_runtime.call_value(rt, "JSON.parse", value_module.undefined_value, &.{t(rt, "[1]")});
    _ = try test_runtime.call_value(rt, "Array.prototype.push", list, &.{list});
    try expect_format(rt, &.{ t(rt, "%j"), list }, "[Circular]");
    try std.testing.expect(!console.__is_circular_error(rt));
    rt.pending_exception = test_runtime.number(1);
    try std.testing.expect(!console.__is_circular_error(rt));
    rt.pending_exception = value_module.undefined_value;
}

test "__append_json passes on errors that are not cycles" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const big = try test_runtime.call_value(rt, "BigInt", value_module.undefined_value, &.{test_runtime.number(1)});
    var text: inspect.Text = .empty;
    defer text.deinit(runtime_state.system_allocator(rt));
    try std.testing.expectError(error.Thrown, console.__append_json(rt, &text, big));
    rt.pending_exception = value_module.undefined_value;
}

test "__append_label, group, groupEnd and a passing assert write nothing" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    var label: inspect.Text = .empty;
    defer label.deinit(runtime_state.system_allocator(rt));
    try console.__append_label(rt, &label, &.{});
    try console.__append_label(rt, &label, &.{value_module.undefined_value});
    try console.__append_label(rt, &label, &.{test_runtime.number(5)});
    try std.testing.expectEqualStrings("defaultdefault5", label.items);
    const empty_call: define.NativeCall = .{
        .callee = value_module.undefined_value,
        .this = value_module.undefined_value,
        .arguments = &.{},
        .new_target = value_module.undefined_value,
    };
    _ = try console.console_group(rt, &empty_call);
    _ = try console.console_group_end(rt, &empty_call);
    _ = try console.console_group_end(rt, &empty_call);
    const passing: define.NativeCall = .{
        .callee = value_module.undefined_value,
        .this = value_module.undefined_value,
        .arguments = &.{value_module.true_value},
        .new_target = value_module.undefined_value,
    };
    _ = try console.console_assert(rt, &passing);
}

test "render_table draws Node's box table and table_text_width counts code points" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const gpa = runtime_state.system_allocator(rt);
    try std.testing.expectEqual(@as(u64, 3), console.table_text_width("a─b"));
    var columns: std.ArrayList(console.TableColumn) = .empty;
    defer {
        for (columns.items) |*column| {
            column.header.deinit(gpa);
            for (column.cells) |*cell| cell.deinit(gpa);
            gpa.free(column.cells);
        }
        columns.deinit(gpa);
    }
    const index = console.__table_column(rt, &columns, "(index)", 2);
    inspect.append_bytes(rt, &index.cells[0], "0");
    inspect.append_bytes(rt, &index.cells[1], "1");
    const values = console.__table_column(rt, &columns, "Values", 2);
    inspect.append_bytes(rt, &values.cells[0], "'long'");
    try std.testing.expectEqual(values, console.__table_column(rt, &columns, "Values", 2));
    var text: inspect.Text = .empty;
    defer text.deinit(gpa);
    console.render_table(rt, &text, columns.items, 2);
    try std.testing.expectEqualStrings(
        "┌─────────┬────────┐\n│ (index) │ Values │\n├─────────┼────────┤\n" ++
            "│ 0       │ 'long' │\n│ 1       │        │\n└─────────┴────────┘",
        text.items,
    );
}

test "console.table formats cells and accepts primitives, objects and a column list" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    rt.platform.standard_output = 999_999;
    const gpa = runtime_state.system_allocator(rt);
    const t = test_runtime.text;
    const rows = try test_runtime.call_value(rt, "JSON.parse", value_module.undefined_value, &.{t(rt, "[1,{\"a\":1,\"b\":{\"c\":1,\"d\":2,\"e\":3}},[5]]")});
    const columns = try test_runtime.call_value(rt, "JSON.parse", value_module.undefined_value, &.{t(rt, "[\"a\",0]")});
    var cell: inspect.Text = .empty;
    defer cell.deinit(gpa);
    const wide = try test_runtime.call_value(rt, "JSON.parse", value_module.undefined_value, &.{t(rt, "{\"c\":1,\"d\":2,\"e\":3}")});
    try console.__append_table_value(rt, &cell, wide);
    try std.testing.expectEqualStrings("[Object]", cell.items);
    cell.clearRetainingCapacity();
    try console.__append_table_value(rt, &cell, t(rt, "s"));
    try std.testing.expectEqualStrings("'s'", cell.items);
    try test_runtime.expect_value(test_runtime.call(rt, "console.table", value_module.undefined_value, &.{rows}), value_module.undefined_value);
    try test_runtime.expect_value(test_runtime.call(rt, "console.table", value_module.undefined_value, &.{ rows, columns }), value_module.undefined_value);
    try test_runtime.expect_value(test_runtime.call(rt, "console.table", value_module.undefined_value, &.{t(rt, "plain")}), value_module.undefined_value);
    try test_runtime.expect_value(test_runtime.call(rt, "console.dirxml", value_module.undefined_value, &.{t(rt, "plain")}), value_module.undefined_value);
}

test "failed writes before a tick join one error, and the first error is ignored" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    console.process_failed_writes(rt);
    try std.testing.expect(!rt.standard_output_error_emitted);
    console.note_failed_write(rt);
    console.note_failed_write(rt);
    try std.testing.expect(rt.standard_output_failed);
    console.process_failed_writes(rt);
    try std.testing.expect(!rt.standard_output_failed);
    try std.testing.expect(rt.standard_output_error_emitted);
    console.process_failed_writes(rt);
    try std.testing.expect(rt.standard_output_error_emitted);
}

test "note_failed_write calls the process's hook instead of noting the failure once it is set" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    rt.write_failed_hook = test_runtime.lookup(rt, "Object.is");
    console.note_failed_write(rt);
    try std.testing.expect(!rt.standard_output_failed);
    // A hook that throws loses its exception rather than passing it to console.log's caller.
    rt.write_failed_hook = test_runtime.lookup(rt, "Symbol.prototype.toString");
    console.note_failed_write(rt);
    try std.testing.expect(!rt.standard_output_failed);
    try std.testing.expectEqual(value_module.undefined_value, rt.pending_exception);
    rt.write_failed_hook = value_module.undefined_value;
}

test "console.error, count, countReset, a failing assert, trace and dir write to closed streams" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    // console.count keeps its labels in a process-wide table whose memory this runtime owns.
    defer console.counters = .empty;
    const rt = harness.rt;
    rt.platform.standard_output = 999_999;
    rt.platform.standard_error = 999_999;
    const t = test_runtime.text;
    const n = test_runtime.number;
    const undef = value_module.undefined_value;
    const nested = try test_runtime.call_value(rt, "JSON.parse", undef, &.{t(rt, "{\"a\":[1,2]}")});
    const calls = [_]struct { []const u8, []const value_module.Value }{
        .{ "console.error", &.{ t(rt, "e"), n(1) } },
        .{ "console.warn", &.{} },
        .{ "console.count", &.{} },
        .{ "console.count", &.{} },
        .{ "console.count", &.{t(rt, "coverage-label")} },
        .{ "console.countReset", &.{} },
        .{ "console.countReset", &.{t(rt, "coverage-label")} },
        .{ "console.countReset", &.{t(rt, "coverage-missing")} },
        .{ "console.count", &.{} },
        .{ "console.assert", &.{} },
        .{ "console.assert", &.{ value_module.false_value, t(rt, "message %d"), n(3) } },
        .{ "console.assert", &.{ n(0), nested } },
        .{ "console.trace", &.{} },
        .{ "console.trace", &.{ t(rt, "where"), nested } },
        .{ "console.dir", &.{} },
        .{ "console.dir", &.{nested} },
        .{ "console.dir", &.{t(rt, "quoted")} },
        .{ "console.groupCollapsed", &.{t(rt, "group")} },
        .{ "console.log", &.{t(rt, "two\nlines")} },
        .{ "console.groupEnd", &.{} },
    };
    for (calls) |entry| {
        try test_runtime.expect_value(test_runtime.call(rt, entry[0], undef, entry[1]), undef);
    }
    try std.testing.expectEqual(@as(u64, 0), console.group_indentation);
    try std.testing.expectEqual(@as(u64, 1), console.counters.get("default").?);
    try std.testing.expectEqual(@as(u64, 0), console.counters.get("coverage-label").?);
    try std.testing.expect(console.counters.get("coverage-missing") == null);
    // A label that cannot become a string throws.
    const symbol = try test_runtime.call_value(rt, "Symbol", undef, &.{});
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "console.count", undef, &.{symbol}), "TypeError");
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "console.countReset", undef, &.{symbol}), "TypeError");
}

test "console.table rejects a column list whose length is not a number, and __table_keys skips primitives and symbols" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    rt.platform.standard_output = 999_999;
    const t = test_runtime.text;
    const undef = value_module.undefined_value;
    const gpa = runtime_state.system_allocator(rt);
    const object = @import("../object.zig");
    const rows = try test_runtime.call_value(rt, "JSON.parse", undef, &.{t(rt, "[{\"a\":1}]")});
    const columns = try test_runtime.call_value(rt, "JSON.parse", undef, &.{t(rt, "{}")});
    const symbol = try test_runtime.call_value(rt, "Symbol", undef, &.{});
    try object.set_property(rt, columns, define.key_of(rt, "length"), symbol);
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "console.table", undef, &.{ rows, columns }), "TypeError");
    var keys: std.ArrayList(value_module.Value) = .empty;
    defer keys.deinit(gpa);
    try console.__table_keys(rt, test_runtime.number(1), &keys);
    try std.testing.expectEqual(@as(usize, 0), keys.items.len);
    const keyed = try test_runtime.call_value(rt, "JSON.parse", undef, &.{t(rt, "{\"b\":2}")});
    try object.set_property(rt, keyed, symbol, test_runtime.number(3));
    try console.__table_keys(rt, keyed, &keys);
    try std.testing.expectEqual(@as(usize, 1), keys.items.len);
}
