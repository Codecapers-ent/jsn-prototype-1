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
        .callee = test_runtime.lookup(rt, "console.group"),
        .this = value_module.undefined_value,
        .arguments = &.{},
        .new_target = value_module.undefined_value,
    };
    _ = try console.console_group(rt, &empty_call);
    _ = try console.console_group_end(rt, &empty_call);
    _ = try console.console_group_end(rt, &empty_call);
    const passing: define.NativeCall = .{
        .callee = test_runtime.lookup(rt, "console.assert"),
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
    // The counts are the global console's own, in its counts Map.
    const global_console = runtime_state.intrinsic(rt, .console_object);
    const counts = try console.counts_of(rt, global_console);
    const default_count = try console.call_method(rt, counts, "get", &.{t(rt, "default")});
    try std.testing.expectEqual(@as(f64, 1), value_module.to_number_unchecked(default_count));
    const label_count = try console.call_method(rt, counts, "get", &.{t(rt, "coverage-label")});
    try std.testing.expectEqual(@as(f64, 0), value_module.to_number_unchecked(label_count));
    const missing = try console.call_method(rt, counts, "has", &.{t(rt, "coverage-missing")});
    try std.testing.expectEqual(value_module.false_value, missing);
    try std.testing.expectEqual(@as(u64, 0), try console.indentation_of(rt, global_console));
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

test "append_duration and trim_decimal_zeros write Node's timer durations" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const cases = [_]struct { u64, []const u8 }{
        .{ 0, "0ms" },
        .{ 65_281_000, "65.281ms" },
        .{ 500_000_000, "500ms" },
        .{ 1_200_000_000, "1.200s" },
        .{ 65_000_000_000, "1m 5.000s" },
        .{ 3_725_000_000_000, "1h 2m 5.000s" },
    };
    for (cases) |case| {
        var text: inspect.Text = .empty;
        defer text.deinit(runtime_state.system_allocator(rt));
        console.append_duration(rt, &text, case[0]);
        try std.testing.expectEqualStrings(case[1], text.items);
    }
    try std.testing.expectEqualStrings("1.5", console.trim_decimal_zeros("1.500"));
    try std.testing.expectEqualStrings("2", console.trim_decimal_zeros("2.000"));
    try std.testing.expectEqualStrings("0", console.trim_decimal_zeros("0.000"));
}

test "type_name_of names values as Node's errors do" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    try std.testing.expectEqualStrings("undefined", console.type_name_of(value_module.undefined_value));
    try std.testing.expectEqualStrings("object", console.type_name_of(value_module.null_value));
    try std.testing.expectEqualStrings("string", console.type_name_of(test_runtime.text(rt, "x")));
    try std.testing.expectEqualStrings("number", console.type_name_of(test_runtime.number(1)));
    try std.testing.expectEqualStrings("boolean", console.type_name_of(value_module.true_value));
    const symbol = try test_runtime.call_value(rt, "Symbol", value_module.undefined_value, &.{});
    try std.testing.expectEqualStrings("symbol", console.type_name_of(symbol));
    const big = try test_runtime.call_value(rt, "BigInt", value_module.undefined_value, &.{test_runtime.number(1)});
    try std.testing.expectEqualStrings("bigint", console.type_name_of(big));
    try std.testing.expectEqualStrings("function", console.type_name_of(test_runtime.lookup(rt, "Object.is")));
    const object = @import("../object.zig");
    try std.testing.expectEqualStrings("object", console.type_name_of(object.create_plain_object(rt)));
}

test "the Console class makes consoles that write to their own streams" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const object = @import("../object.zig");
    const t = test_runtime.text;
    const undef = value_module.undefined_value;
    // A stream whose write, on and removeListener do nothing and give true.
    const stream = object.create_plain_object(rt);
    const noop = test_runtime.lookup(rt, "Object.is");
    for ([_][]const u8{ "write", "on", "removeListener" }) |name| {
        try object.set_property(rt, stream, define.key_of(rt, name), noop);
    }
    const options = object.create_plain_object(rt);
    try object.set_property(rt, options, define.key_of(rt, "stdout"), stream);
    try object.set_property(rt, options, define.key_of(rt, "groupIndentation"), test_runtime.number(4));
    const made = try test_runtime.call_value(rt, "console.Console", undef, &.{options});
    try std.testing.expect(value_module.is_object(made));
    try std.testing.expect(!console.is_global_console(rt, made));
    // Every method runs against the instance's stream.
    const calls = [_]struct { []const u8, []const value_module.Value }{
        .{ "log", &.{t(rt, "hello %s"), t(rt, "world")} },
        .{ "info", &.{} },
        .{ "debug", &.{} },
        .{ "warn", &.{t(rt, "careful")} },
        .{ "error", &.{t(rt, "bad")} },
        .{ "dir", &.{options} },
        .{ "time", &.{t(rt, "timer")} },
        .{ "time", &.{t(rt, "timer")} },
        .{ "timeLog", &.{ t(rt, "timer"), t(rt, "extra") } },
        .{ "timeEnd", &.{t(rt, "timer")} },
        .{ "timeEnd", &.{t(rt, "missing")} },
        .{ "trace", &.{t(rt, "where")} },
        .{ "assert", &.{ value_module.false_value, t(rt, "no") } },
        .{ "clear", &.{} },
        .{ "count", &.{t(rt, "calls")} },
        .{ "count", &.{t(rt, "calls")} },
        .{ "countReset", &.{t(rt, "calls")} },
        .{ "countReset", &.{t(rt, "missing")} },
        .{ "group", &.{t(rt, "group")} },
        .{ "log", &.{t(rt, "indented")} },
        .{ "groupEnd", &.{} },
        .{ "table", &.{options} },
        .{ "dirxml", &.{t(rt, "xml")} },
        .{ "groupCollapsed", &.{} },
        .{ "groupEnd", &.{} },
    };
    for (calls) |entry| {
        const method = try object.get_property(rt, made, define.key_of(rt, entry[0]));
        const function = @import("../function.zig");
        const result = try function.call(rt, method, undef, entry[1]);
        try std.testing.expectEqual(undef, result);
    }
    try std.testing.expectEqual(@as(u64, 0), try console.indentation_of(rt, made));
    // A console with no writable stream throws Node's coded error.
    const empty = object.create_plain_object(rt);
    const outcome = test_runtime.call(rt, "console.Console", undef, &.{empty});
    try std.testing.expect(outcome == .thrown);
    const code = try object.get_property(rt, outcome.thrown, define.key_of(rt, "code"));
    try std.testing.expectEqualStrings("ERR_CONSOLE_WRITABLE_STREAM", text_of(rt, code));
    rt.pending_exception = undef;
    // The global console holds the inspector methods and a context of its own.
    const context = try test_runtime.call_value(rt, "console.context", undef, &.{});
    try std.testing.expect(value_module.is_object(context));
    const task = try test_runtime.call_value(rt, "console.createTask", undef, &.{t(rt, "job")});
    const run = try object.get_property(rt, task, define.key_of(rt, "run"));
    const function = @import("../function.zig");
    const ran = try function.call(rt, run, undef, &.{test_runtime.lookup(rt, "Object.is")});
    try std.testing.expectEqual(value_module.true_value, ran);
    try test_runtime.expect_thrown(
        rt,
        test_runtime.call(rt, "console.createTask", undef, &.{t(rt, "")}),
        "Error",
    );
    rt.pending_exception = undef;
}

//
// Returns the text of a string value, for comparing an error code.
//
fn text_of(rt: *runtime_state.Runtime, value: value_module.Value) []const u8 {
    var text: inspect.Text = .empty;
    inspect.append_string_units(rt, &text, value);
    return text.items;
}
