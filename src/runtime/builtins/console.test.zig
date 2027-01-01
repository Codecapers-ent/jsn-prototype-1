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
    console.note_failed_write(rt, -28);
    console.note_failed_write(rt, -28);
    try std.testing.expect(rt.standard_output_failed);
    console.process_failed_writes(rt);
    try std.testing.expect(!rt.standard_output_failed);
    try std.testing.expect(rt.standard_output_error_emitted);
    console.process_failed_writes(rt);
    try std.testing.expect(rt.standard_output_error_emitted);
    try std.testing.expectEqual(-28, rt.standard_output_error);
}

test "a failed write's error has node's message for a file and for a pipe" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const windows = rt.platform.os == .windows;
    var buffer: [128]u8 = undefined;
    const pipe = console.describe_write_error(rt, .standard_output, if (windows) -4047 else -32, &buffer);
    try std.testing.expectEqualStrings("EPIPE", pipe.name);
    try std.testing.expectEqualStrings("write EPIPE", pipe.message);
    try std.testing.expect(pipe.through_stream);
    const file = console.describe_write_error(rt, .standard_output, if (windows) -4055 else -28, &buffer);
    try std.testing.expectEqualStrings("ENOSPC", file.name);
    if (!file.through_stream) {
        try std.testing.expectEqualStrings("ENOSPC: no space left on device, write", file.message);
    }
    const other = console.describe_write_error(rt, .standard_output, -122, &buffer);
    try std.testing.expectEqualStrings("Unknown system error -122", other.name);
}

test "note_failed_write calls the process's hook instead of noting the failure once it is set" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    rt.write_failed_hook = test_runtime.lookup(rt, "Object.is");
    console.note_failed_write(rt, -28);
    try std.testing.expect(!rt.standard_output_failed);
    // A hook that throws loses its exception rather than passing it to console.log's caller.
    rt.write_failed_hook = test_runtime.lookup(rt, "Symbol.prototype.toString");
    console.note_failed_write(rt, -28);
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
    try expect_text(rt, "ERR_CONSOLE_WRITABLE_STREAM", code);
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
// Checks a string value holds `expected`, for comparing an error code, and frees the text it
// reads.
//
fn expect_text(rt: *runtime_state.Runtime, expected: []const u8, value: value_module.Value) !void {
    var text: inspect.Text = .empty;
    defer text.deinit(runtime_state.system_allocator(rt));
    inspect.append_string_units(rt, &text, value);
    try std.testing.expectEqualStrings(expected, text.items);
}

//
// The tests below drive node:console through the native module harness, as a
// compiled program importing the module does, with recording streams in place of
// the process streams so no test writes to the test process's own output.
//
const mod_function = @import("../function.zig");
const mod_node_shared = @import("node-shared.zig");
const mod_object = @import("../object.zig");
const mod_string = @import("../string.zig");
const node_modules_test = @import("node-modules.test.zig");

const mod_testing = std.testing;
const mod_runtime = runtime_state.Runtime;
const mod_value = value_module.Value;
const mod_undefined = value_module.undefined_value;

//
// Returns property `name` of `target` for the module tests.
//
fn mod_prop(rt: *mod_runtime, target: mod_value, name: []const u8) !mod_value {
    return mod_node_shared.property(rt, target, name);
}

//
// Returns a string value for Latin-1 text for the module tests.
//
fn mod_text(rt: *mod_runtime, bytes: []const u8) mod_value {
    return test_runtime.text(rt, bytes);
}

//
// Calls method `name` of `target` and returns its outcome.
//
fn mod_call(
    rt: *mod_runtime,
    target: mod_value,
    name: []const u8,
    arguments: []const mod_value,
) test_runtime.Outcome {
    return test_runtime.outcome_of(
        rt,
        mod_node_shared.call_method(rt, target, name, arguments),
    );
}

//
// Checks that `outcome` returned undefined, as a console method does.
//
fn mod_expect_undefined(outcome: test_runtime.Outcome) !void {
    try mod_testing.expect(outcome == .value);
    try mod_testing.expectEqual(mod_undefined, outcome.value);
}

//
// Checks that `outcome` threw an error whose name is `name` and whose code is
// `code`, when a code is given.
//
fn mod_expect_thrown(
    rt: *mod_runtime,
    outcome: test_runtime.Outcome,
    name: []const u8,
    code: ?[]const u8,
) !void {
    try mod_testing.expect(outcome == .thrown);
    const error_name = try mod_prop(rt, outcome.thrown, "name");
    try mod_testing.expect(mod_string.equals_latin1(rt, error_name, name));
    if (code) |expected| {
        const error_code = try mod_prop(rt, outcome.thrown, "code");
        try mod_testing.expect(mod_string.equals_latin1(rt, error_code, expected));
    }
}

//
// The write method of a recording stream: records the text it is given in the
// array the function holds as its state, and gives true.
//
fn mod_stream_write(
    rt: *mod_runtime,
    call: *const define.NativeCall,
) runtime_state.Thrown!mod_value {
    const chunks = mod_node_shared.state_of(call);
    _ = try mod_node_shared.array_push(rt, chunks, define.argument(call, 0));
    return value_module.true_value;
}

//
// The once and removeListener methods of a recording stream: they accept the
// error handler a console adds and takes off, and give true.
//
fn mod_stream_listen(
    rt: *mod_runtime,
    call: *const define.NativeCall,
) runtime_state.Thrown!mod_value {
    _ = rt;
    _ = call;
    return value_module.true_value;
}

//
// Makes a recording stream and the array of text chunks written to it.
//
fn mod_stream(rt: *mod_runtime) struct { stream: mod_value, chunks: mod_value } {
    const chunks = mod_node_shared.make_array(rt);
    const stream = mod_object.create_plain_object(rt);
    const write = mod_node_shared.make_plain_function(rt, mod_stream_write, "write", 1, chunks);
    const once = mod_node_shared.make_plain_function(rt, mod_stream_listen, "once", 2, chunks);
    const remove = mod_node_shared.make_plain_function(
        rt,
        mod_stream_listen,
        "removeListener",
        2,
        chunks,
    );
    mod_node_shared.define_data(rt, stream, "write", write, 7);
    mod_node_shared.define_data(rt, stream, "once", once, 7);
    mod_node_shared.define_data(rt, stream, "removeListener", remove, 7);
    return .{ .stream = stream, .chunks = chunks };
}

//
// Returns the text written to a recording stream, joined into one buffer the
// caller frees with the runtime's system allocator.
//
fn mod_written(rt: *mod_runtime, chunks: mod_value) !inspect.Text {
    var text: inspect.Text = .empty;
    const count = try mod_node_shared.array_length(rt, chunks);
    for (0..count) |index| {
        const chunk = try mod_node_shared.array_at(rt, chunks, index);
        inspect.append_string_units(rt, &text, chunk);
    }
    return text;
}

//
// Makes a Console writing to recording streams, and gives the console and the
// two chunk arrays.
//
fn mod_console(
    rt: *mod_runtime,
    class: mod_value,
) !struct { made: mod_value, out: mod_value, err: mod_value } {
    const out = mod_stream(rt);
    const err = mod_stream(rt);
    const options = mod_object.create_plain_object(rt);
    mod_node_shared.define_data(rt, options, "stdout", out.stream, 7);
    mod_node_shared.define_data(rt, options, "stderr", err.stream, 7);
    const made = try mod_function.construct(rt, class, &.{options}, class);
    return .{ .made = made, .out = out.chunks, .err = err.chunks };
}

test "node:console default export is the global console with node's members" {
    //
    // The default export is the global console, every named export is the member
    // of that name, the global console's methods have length 0 as node's do, and
    // Console is a constructor of length 1. The global console's own writing
    // methods are not called here; the instance tests below cover them.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const global_console = modules.export_of("node:console", "default");
    try mod_testing.expect(value_module.is_object(global_console));
    try mod_testing.expectEqual(global_console, test_runtime.lookup(rt, "console"));
    const names = [_][]const u8{
        "log", "info", "debug", "warn", "error", "dir", "time", "timeEnd",
        "timeLog", "trace", "assert", "clear", "count", "countReset", "group",
        "groupEnd", "table", "dirxml", "groupCollapsed", "Console", "profile",
        "profileEnd", "timeStamp", "context", "createTask",
    };
    for (names) |name| {
        const held = try mod_prop(rt, global_console, name);
        try mod_testing.expectEqual(modules.export_of("node:console", name), held);
        try mod_testing.expect(mod_object.is_callable(held));
        const held_name = try mod_prop(rt, held, "name");
        try mod_testing.expect(mod_string.equals_latin1(rt, held_name, name));
    }
    for (names[0..19]) |name| {
        const held = try mod_prop(rt, global_console, name);
        const length = try mod_prop(rt, held, "length");
        try mod_testing.expectEqual(@as(f64, 0), value_module.to_number_unchecked(length));
    }
    const class = modules.export_of("node:console", "Console");
    try mod_testing.expectEqual(
        @as(f64, 1),
        value_module.to_number_unchecked(try mod_prop(rt, class, "length")),
    );
    const prototype = try mod_prop(rt, class, "prototype");
    try mod_testing.expectEqual(class, try mod_prop(rt, prototype, "constructor"));
    const instance_lengths = [_]struct { name: []const u8, length: f64 }{
        .{ .name = "log", .length = 0 },
        .{ .name = "dir", .length = 2 },
        .{ .name = "table", .length = 2 },
        .{ .name = "assert", .length = 1 },
        .{ .name = "count", .length = 0 },
        .{ .name = "group", .length = 0 },
        .{ .name = "trace", .length = 0 },
        .{ .name = "clear", .length = 0 },
        .{ .name = "time", .length = 0 },
    };
    for (instance_lengths) |entry| {
        const held = try mod_prop(rt, prototype, entry.name);
        try mod_testing.expect(mod_object.is_callable(held));
        const length = try mod_prop(rt, held, "length");
        try mod_testing.expectEqual(entry.length, value_module.to_number_unchecked(length));
    }
    for ([_][]const u8{ "profile", "profileEnd", "timeStamp" }) |name| {
        try mod_expect_undefined(mod_call(rt, global_console, name, &.{mod_text(rt, "mark")}));
    }
    const context = mod_call(rt, global_console, "context", &.{});
    try mod_testing.expect(context == .value);
    try mod_testing.expect(value_module.is_object(context.value));
    for ([_][]const u8{ "log", "dir", "table", "groupEnd", "clear", "profile" }) |name| {
        try mod_testing.expect(mod_object.is_callable(try mod_prop(rt, context.value, name)));
    }
    const task = mod_call(rt, global_console, "createTask", &.{mod_text(rt, "job")});
    try mod_testing.expect(task == .value);
    const run = try mod_prop(rt, task.value, "run");
    try mod_testing.expect(mod_object.is_callable(run));
    const ran = try mod_function.call(
        rt,
        run,
        mod_undefined,
        &.{test_runtime.lookup(rt, "Object.is")},
    );
    try mod_testing.expectEqual(value_module.true_value, ran);
    try mod_expect_thrown(
        rt,
        mod_call(rt, global_console, "createTask", &.{mod_text(rt, "")}),
        "Error",
        null,
    );
}

test "a Console instance writes log, info, debug, warn and error to its streams" {
    //
    // log, info and debug write formatted lines to the stdout stream, warn and
    // error write to the stderr stream, dir and dirxml inspect their argument,
    // and every method gives undefined. A detached method still writes to its
    // console's stream.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const class = modules.export_of("node:console", "Console");
    const made = try mod_console(rt, class);
    const prototype = try mod_prop(rt, class, "prototype");
    try mod_testing.expectEqual(prototype, try mod_object.get_prototype_of(rt, made.made));
    try mod_expect_undefined(mod_call(rt, made.made, "log", &.{
        mod_text(rt, "hello %s %d"),
        mod_text(rt, "world"),
        test_runtime.number(42),
    }));
    try mod_expect_undefined(mod_call(rt, made.made, "info", &.{mod_text(rt, "info")}));
    try mod_expect_undefined(mod_call(rt, made.made, "debug", &.{mod_text(rt, "dbg")}));
    try mod_expect_undefined(mod_call(rt, made.made, "warn", &.{mod_text(rt, "careful")}));
    try mod_expect_undefined(mod_call(rt, made.made, "error", &.{
        mod_text(rt, "bad %s"),
        mod_text(rt, "x"),
    }));
    const object_value = try test_runtime.call_value(
        rt,
        "JSON.parse",
        mod_undefined,
        &.{mod_text(rt, "{\"a\":1}")},
    );
    try mod_expect_undefined(mod_call(rt, made.made, "dir", &.{object_value}));
    try mod_expect_undefined(mod_call(rt, made.made, "dir", &.{mod_text(rt, "str")}));
    try mod_expect_undefined(mod_call(rt, made.made, "dirxml", &.{object_value}));
    try mod_expect_undefined(mod_call(rt, made.made, "log", &.{}));
    const log = try mod_prop(rt, made.made, "log");
    const detached = test_runtime.outcome_of(rt, mod_function.call(
        rt,
        log,
        mod_undefined,
        &.{mod_text(rt, "detached")},
    ));
    try mod_expect_undefined(detached);
    var out = try mod_written(rt, made.out);
    defer out.deinit(runtime_state.system_allocator(rt));
    try mod_testing.expectEqualStrings(
        "hello world 42\ninfo\ndbg\n{ a: 1 }\n'str'\n{ a: 1 }\n\ndetached\n",
        out.items,
    );
    var err = try mod_written(rt, made.err);
    defer err.deinit(runtime_state.system_allocator(rt));
    try mod_testing.expectEqualStrings("careful\nbad x\n", err.items);
}

test "a Console instance counts, asserts, groups and times" {
    //
    // count writes the label with its count, countReset starts the label again,
    // a passing assert writes nothing and a failing one writes the assertion
    // line to stderr, group indents the lines inside it and groupEnd takes the
    // indentation off, and time, timeLog and timeEnd write the label with a
    // duration. clear on a stream that is not a terminal writes nothing.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const class = modules.export_of("node:console", "Console");
    const made = try mod_console(rt, class);
    try mod_expect_undefined(mod_call(rt, made.made, "count", &.{mod_text(rt, "x")}));
    try mod_expect_undefined(mod_call(rt, made.made, "count", &.{mod_text(rt, "x")}));
    try mod_expect_undefined(mod_call(rt, made.made, "count", &.{}));
    try mod_expect_undefined(mod_call(rt, made.made, "countReset", &.{mod_text(rt, "x")}));
    try mod_expect_undefined(mod_call(rt, made.made, "count", &.{mod_text(rt, "x")}));
    try mod_expect_undefined(mod_call(rt, made.made, "assert", &.{
        value_module.true_value,
        mod_text(rt, "no"),
    }));
    try mod_expect_undefined(mod_call(rt, made.made, "assert", &.{
        value_module.false_value,
        mod_text(rt, "failed %d"),
        test_runtime.number(7),
    }));
    try mod_expect_undefined(mod_call(rt, made.made, "assert", &.{value_module.false_value}));
    try mod_expect_undefined(mod_call(rt, made.made, "group", &.{mod_text(rt, "grp")}));
    try mod_expect_undefined(mod_call(rt, made.made, "log", &.{mod_text(rt, "inside")}));
    try mod_expect_undefined(mod_call(rt, made.made, "groupEnd", &.{}));
    try mod_expect_undefined(mod_call(rt, made.made, "groupCollapsed", &.{mod_text(rt, "gc")}));
    try mod_expect_undefined(mod_call(rt, made.made, "log", &.{mod_text(rt, "in2")}));
    try mod_expect_undefined(mod_call(rt, made.made, "groupEnd", &.{}));
    try mod_expect_undefined(mod_call(rt, made.made, "groupEnd", &.{}));
    try mod_expect_undefined(mod_call(rt, made.made, "log", &.{mod_text(rt, "outside")}));
    try mod_expect_undefined(mod_call(rt, made.made, "clear", &.{}));
    try mod_expect_undefined(mod_call(rt, made.made, "time", &.{mod_text(rt, "t")}));
    try mod_expect_undefined(mod_call(rt, made.made, "timeLog", &.{
        mod_text(rt, "t"),
        mod_text(rt, "extra"),
    }));
    try mod_expect_undefined(mod_call(rt, made.made, "timeEnd", &.{mod_text(rt, "t")}));
    try mod_expect_undefined(mod_call(rt, made.made, "trace", &.{mod_text(rt, "where")}));
    var out = try mod_written(rt, made.out);
    defer out.deinit(runtime_state.system_allocator(rt));
    const expected_head = "x: 1\nx: 2\ndefault: 1\nx: 1\ngrp\n  inside\ngc\n  in2\noutside\n";
    try mod_testing.expect(std.mem.startsWith(u8, out.items, expected_head));
    const rest = out.items[expected_head.len..];
    try mod_testing.expect(std.mem.startsWith(u8, rest, "t: "));
    try mod_testing.expect(std.mem.indexOf(u8, rest, " extra\n") != null);
    try mod_testing.expect(std.mem.indexOf(u8, rest, "\nt: ") != null);
    var err = try mod_written(rt, made.err);
    defer err.deinit(runtime_state.system_allocator(rt));
    try mod_testing.expect(std.mem.startsWith(
        u8,
        err.items,
        "Assertion failed: failed 7\nAssertion failed\nTrace: where",
    ));
}

test "a Console instance draws tables" {
    //
    // table draws node's box table for an array of objects, for an array of
    // values, for an object and for a column list, to the stdout stream.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const class = modules.export_of("node:console", "Console");
    const made = try mod_console(rt, class);
    const rows = try test_runtime.call_value(rt, "JSON.parse", mod_undefined, &.{
        mod_text(rt, "[{\"a\":1,\"b\":\"x\"},{\"a\":2,\"b\":\"y\"}]"),
    });
    try mod_expect_undefined(mod_call(rt, made.made, "table", &.{rows}));
    const values = try test_runtime.call_value(rt, "JSON.parse", mod_undefined, &.{
        mod_text(rt, "[1,2]"),
    });
    try mod_expect_undefined(mod_call(rt, made.made, "table", &.{values}));
    const record = try test_runtime.call_value(rt, "JSON.parse", mod_undefined, &.{
        mod_text(rt, "{\"a\":1}"),
    });
    try mod_expect_undefined(mod_call(rt, made.made, "table", &.{record}));
    const columns = try test_runtime.call_value(rt, "JSON.parse", mod_undefined, &.{
        mod_text(rt, "[\"a\"]"),
    });
    try mod_expect_undefined(mod_call(rt, made.made, "table", &.{ rows, columns }));
    var out = try mod_written(rt, made.out);
    defer out.deinit(runtime_state.system_allocator(rt));
    const first_table = "\u{250c}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}" ++
        "\u{2500}\u{2500}\u{252c}\u{2500}\u{2500}\u{2500}\u{252c}\u{2500}\u{2500}\u{2500}" ++
        "\u{2500}\u{2500}\u{2510}\n";
    try mod_testing.expect(std.mem.startsWith(u8, out.items, first_table));
    try mod_testing.expect(std.mem.indexOf(u8, out.items, "(index)") != null);
    try mod_testing.expect(std.mem.indexOf(u8, out.items, "'x'") != null);
    try mod_testing.expect(std.mem.indexOf(u8, out.items, "Values") != null);
    var err = try mod_written(rt, made.err);
    defer err.deinit(runtime_state.system_allocator(rt));
    try mod_testing.expectEqualStrings("", err.items);
}

test "the Console constructor options and errors" {
    //
    // A console is made from an options object, from two streams, and without
    // new, with groupIndentation and colorMode taken from the options. No
    // stream, a bad colorMode and a bad groupIndentation throw node's coded
    // errors.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const class = modules.export_of("node:console", "Console");
    const out = mod_stream(rt);
    const err = mod_stream(rt);
    const positional = try mod_function.construct(
        rt,
        class,
        &.{ out.stream, err.stream },
        class,
    );
    try mod_expect_undefined(mod_call(rt, positional, "log", &.{mod_text(rt, "positional")}));
    var written = try mod_written(rt, out.chunks);
    defer written.deinit(runtime_state.system_allocator(rt));
    try mod_testing.expectEqualStrings("positional\n", written.items);
    const options = mod_object.create_plain_object(rt);
    const out2 = mod_stream(rt);
    mod_node_shared.define_data(rt, options, "stdout", out2.stream, 7);
    mod_node_shared.define_data(rt, options, "groupIndentation", test_runtime.number(4), 7);
    mod_node_shared.define_data(rt, options, "colorMode", value_module.false_value, 7);
    mod_node_shared.define_data(rt, options, "ignoreErrors", value_module.true_value, 7);
    const called = test_runtime.outcome_of(rt, mod_function.call(
        rt,
        class,
        mod_undefined,
        &.{options},
    ));
    try mod_testing.expect(called == .value);
    try mod_expect_undefined(mod_call(rt, called.value, "group", &.{mod_text(rt, "g")}));
    try mod_expect_undefined(mod_call(rt, called.value, "log", &.{mod_text(rt, "deep")}));
    try mod_expect_undefined(mod_call(rt, called.value, "groupEnd", &.{}));
    var written2 = try mod_written(rt, out2.chunks);
    defer written2.deinit(runtime_state.system_allocator(rt));
    try mod_testing.expectEqualStrings("g\n    deep\n", written2.items);
    const empty = mod_object.create_plain_object(rt);
    try mod_expect_thrown(
        rt,
        test_runtime.outcome_of(rt, mod_function.construct(rt, class, &.{empty}, class)),
        "TypeError",
        "ERR_CONSOLE_WRITABLE_STREAM",
    );
    try mod_expect_thrown(
        rt,
        test_runtime.outcome_of(rt, mod_function.construct(rt, class, &.{}, class)),
        "TypeError",
        "ERR_CONSOLE_WRITABLE_STREAM",
    );
    const bad_color = mod_object.create_plain_object(rt);
    mod_node_shared.define_data(rt, bad_color, "stdout", out.stream, 7);
    mod_node_shared.define_data(rt, bad_color, "colorMode", mod_text(rt, "bogus"), 7);
    try mod_expect_thrown(
        rt,
        test_runtime.outcome_of(rt, mod_function.construct(rt, class, &.{bad_color}, class)),
        "TypeError",
        "ERR_INVALID_ARG_VALUE",
    );
    const bad_indent = mod_object.create_plain_object(rt);
    mod_node_shared.define_data(rt, bad_indent, "stdout", out.stream, 7);
    mod_node_shared.define_data(rt, bad_indent, "groupIndentation", test_runtime.number(-1), 7);
    try mod_expect_thrown(
        rt,
        test_runtime.outcome_of(rt, mod_function.construct(rt, class, &.{bad_indent}, class)),
        "RangeError",
        "ERR_OUT_OF_RANGE",
    );
    const fractional = mod_object.create_plain_object(rt);
    mod_node_shared.define_data(rt, fractional, "stdout", out.stream, 7);
    mod_node_shared.define_data(rt, fractional, "groupIndentation", test_runtime.number(1.5), 7);
    try mod_expect_thrown(
        rt,
        test_runtime.outcome_of(rt, mod_function.construct(rt, class, &.{fractional}, class)),
        "RangeError",
        "ERR_OUT_OF_RANGE",
    );
    const text_indent = mod_object.create_plain_object(rt);
    mod_node_shared.define_data(rt, text_indent, "stdout", out.stream, 7);
    mod_node_shared.define_data(rt, text_indent, "groupIndentation", mod_text(rt, "x"), 7);
    try mod_expect_thrown(
        rt,
        test_runtime.outcome_of(rt, mod_function.construct(rt, class, &.{text_indent}, class)),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
    );
}

test "a console's Maps: the timers and counts each console holds, and the inspect options the first console with options makes" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const object = @import("../object.zig");
    const object_layout = @import("../object-layout.zig");
    const undef = value_module.undefined_value;
    const state = console.shared_state(rt);
    const global_console = test_runtime.lookup(rt, "console");
    // The global console's timers and counts are Maps; no console has inspect options yet, so
    // there is no Map of them.
    try std.testing.expectEqual(object_layout.ObjectClass.map, object_layout.class_of(try console.times_of(rt, global_console)));
    try std.testing.expectEqual(object_layout.ObjectClass.map, object_layout.class_of(try console.counts_of(rt, global_console)));
    try std.testing.expectEqual(undef, try console.state_get(rt, state, "inspectOptionsMap"));
    try std.testing.expectEqual(undef, try console.inspect_options_of(rt, global_console));
    // A console made without inspect options makes no Map of them either.
    const stream = object.create_plain_object(rt);
    const noop = test_runtime.lookup(rt, "Object.is");
    for ([_][]const u8{ "write", "on", "removeListener" }) |name| {
        try object.set_property(rt, stream, define.key_of(rt, name), noop);
    }
    const plain_options = object.create_plain_object(rt);
    try object.set_property(rt, plain_options, define.key_of(rt, "stdout"), stream);
    const plain = try test_runtime.call_value(rt, "console.Console", undef, &.{plain_options});
    try std.testing.expectEqual(object_layout.ObjectClass.map, object_layout.class_of(try console.times_of(rt, plain)));
    try std.testing.expectEqual(object_layout.ObjectClass.map, object_layout.class_of(try console.counts_of(rt, plain)));
    try std.testing.expectEqual(undef, try console.state_get(rt, state, "inspectOptionsMap"));
    // The first console with inspect options makes the Map and records them there.
    const inspect_options = object.create_plain_object(rt);
    try object.set_property(rt, inspect_options, define.key_of(rt, "depth"), test_runtime.number(1));
    const options = object.create_plain_object(rt);
    try object.set_property(rt, options, define.key_of(rt, "stdout"), stream);
    try object.set_property(rt, options, define.key_of(rt, "inspectOptions"), inspect_options);
    const made = try test_runtime.call_value(rt, "console.Console", undef, &.{options});
    const map = try console.state_get(rt, state, "inspectOptionsMap");
    try std.testing.expectEqual(object_layout.ObjectClass.map, object_layout.class_of(map));
    try std.testing.expectEqual(inspect_options, try console.inspect_options_of(rt, made));
    try std.testing.expectEqual(undef, try console.inspect_options_of(rt, plain));
    // A second one adds to the same Map.
    const second = try test_runtime.call_value(rt, "console.Console", undef, &.{options});
    try std.testing.expectEqual(map, try console.state_get(rt, state, "inspectOptionsMap"));
    try std.testing.expectEqual(inspect_options, try console.inspect_options_of(rt, second));
}
