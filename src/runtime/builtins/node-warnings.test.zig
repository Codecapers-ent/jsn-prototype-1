//
// Tests node-warnings.zig, node:internal/process/warning, through the native module harness,
// as a compiled program reaches it through the process: emitWarning's argument forms, its
// checks and its next-tick delivery, noDeprecation and throwDeprecation, the warning object
// createWarningObject makes, emitWarningSync, and onWarning's text with the console's error
// replaced by a recorder, so no test prints a warning.
//

const std = @import("std");
const define = @import("define.zig");
const function = @import("../function.zig");
const node_modules_test = @import("node-modules.test.zig");
const node_shared = @import("node-shared.zig");
const node_warnings = @import("node-warnings.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;
const text = test_runtime.text;

//
// Records its first argument in the array in its second slot.
//
fn record(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = try node_shared.array_push(rt, define.slots_of(call.callee)[1], define.argument(call, 0));
    return undefined_value;
}

//
// A recording function and the array it records into.
//
const Recorder = struct {
    function: Value,
    seen: Value,
};

//
// Makes a recorder.
//
fn recorder(rt: *Runtime) Recorder {
    const seen = node_shared.make_array(rt);
    const made = node_shared.make_plain_function(rt, record, "record", 1, node_shared.make_state(rt));
    define.slots_of(made)[1] = seen;
    return .{ .function = made, .seen = seen };
}

//
// Runs the queued ticks.
//
fn run_ticks(rt: *Runtime) !void {
    _ = try function.call(rt, rt.tick_hook, undefined_value, &.{});
}

//
// Checks that `value` is the string `expected`.
//
fn expect_text(rt: *Runtime, value: Value, expected: []const u8) !void {
    const bytes = try text_of(rt, value);
    defer testing.allocator.free(bytes);
    try testing.expectEqualStrings(expected, bytes);
}

//
// Returns the text of a string value, which the caller frees.
//
fn text_of(rt: *Runtime, value: Value) ![]u8 {
    try testing.expect(value_module.is_string(value));
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(testing.allocator);
    try string.append_utf8(rt, &out, testing.allocator, value, false);
    return out.toOwnedSlice(testing.allocator);
}

//
// Checks that `outcome` threw an error named `name` with the code `code`.
//
fn expect_thrown(rt: *Runtime, outcome: test_runtime.Outcome, name: []const u8, code: []const u8) !void {
    try testing.expect(outcome == .thrown);
    try expect_text(rt, try node_shared.property(rt, outcome.thrown, "name"), name);
    try expect_text(rt, try node_shared.property(rt, outcome.thrown, "code"), code);
}

//
// Calls process.emitWarning with `arguments`.
//
fn emit(rt: *Runtime, process: Value, arguments: []const Value) test_runtime.Outcome {
    return test_runtime.outcome_of(rt, node_shared.call_method(rt, process, "emitWarning", arguments));
}

//
// The harness, the process and a recorder listening for 'warning', with the process's own
// onWarning taken off so nothing prints.
//
const Fixture = struct {
    host: test_runtime.TestRuntime,
    modules: node_modules_test.NativeModules,
    process: Value,
    heard: Recorder,
    printed: Recorder,

    //
    // Sets the fixture up: a runtime, the modules, the process with its onWarning listener
    // removed, a recorder for 'warning' and one standing in for console.error.
    //
    fn init(self: *Fixture) !void {
        self.host.init();
        const rt = self.host.rt;
        try self.modules.init(rt);
        self.process = self.modules.export_of("node:process", "default");
        const on_warning = self.modules.export_of("node:internal/process/warning", "onWarning");
        _ = try node_shared.call_method(rt, self.process, "removeListener", &.{ text(rt, "warning"), on_warning });
        self.heard = recorder(rt);
        _ = try node_shared.call_method(rt, self.process, "on", &.{ text(rt, "warning"), self.heard.function });
        self.printed = recorder(rt);
        const console = try node_shared.read_global(rt, "console");
        try node_shared.set_property(rt, console, "error", self.printed.function);
    }

    //
    // Tears the fixture down.
    //
    fn deinit(self: *Fixture) void {
        self.modules.deinit(self.host.rt);
        self.host.deinit();
    }

    //
    // Returns the module export `name`.
    //
    fn get(self: *Fixture, name: []const u8) Value {
        return self.modules.export_of("node:internal/process/warning", name);
    }
};

test "the module's exports are node's, and process.emitWarning is emitWarning" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const rt = fixture.host.rt;
    const names = [_][]const u8{ "emitWarning", "emitWarningSync", "onWarning", "resetForSerialization" };
    const lengths = [_]f64{ 4, 4, 1, 0 };
    for (names, lengths) |name, length| {
        const made = fixture.get(name);
        try expect_text(rt, try node_shared.property(rt, made, "name"), name);
        try testing.expectEqual(length, value_module.to_number_unchecked(try node_shared.property(rt, made, "length")));
    }
    try testing.expectEqual(fixture.get("emitWarning"), try node_shared.property(rt, fixture.process, "emitWarning"));
}

test "emitWarning takes a type, a code and an options object, and emits on the next tick" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const rt = fixture.host.rt;
    const process = fixture.process;
    try test_runtime.expect_value(emit(rt, process, &.{ text(rt, "one"), text(rt, "JsnWarning"), text(rt, "JSN001") }), undefined_value);
    const options = node_shared.make_state(rt);
    try node_shared.set_property(rt, options, "type", text(rt, "Custom"));
    try node_shared.set_property(rt, options, "code", text(rt, "C1"));
    try node_shared.set_property(rt, options, "detail", text(rt, "more"));
    _ = emit(rt, process, &.{ text(rt, "two"), options });
    _ = emit(rt, process, &.{ text(rt, "three"), fixture.get("emitWarning") });
    _ = emit(rt, process, &.{ text(rt, "four"), text(rt, "T"), fixture.get("emitWarning") });
    try testing.expectEqual(@as(u64, 0), try node_shared.array_length(rt, fixture.heard.seen));
    try run_ticks(rt);
    try testing.expectEqual(@as(u64, 4), try node_shared.array_length(rt, fixture.heard.seen));
    const first = try node_shared.array_at(rt, fixture.heard.seen, 0);
    try expect_text(rt, try node_shared.property(rt, first, "message"), "one");
    try expect_text(rt, try node_shared.property(rt, first, "name"), "JsnWarning");
    try expect_text(rt, try node_shared.property(rt, first, "code"), "JSN001");
    const second = try node_shared.array_at(rt, fixture.heard.seen, 1);
    try expect_text(rt, try node_shared.property(rt, second, "name"), "Custom");
    try expect_text(rt, try node_shared.property(rt, second, "code"), "C1");
    try expect_text(rt, try node_shared.property(rt, second, "detail"), "more");
    const third = try node_shared.array_at(rt, fixture.heard.seen, 2);
    try expect_text(rt, try node_shared.property(rt, third, "name"), "Warning");
    try testing.expectEqual(undefined_value, try node_shared.property(rt, third, "code"));
    const fourth = try node_shared.array_at(rt, fixture.heard.seen, 3);
    try expect_text(rt, try node_shared.property(rt, fourth, "name"), "T");
    try testing.expectEqual(undefined_value, try node_shared.property(rt, fourth, "code"));
    const error_constructor = try node_shared.read_global(rt, "Error");
    try testing.expectEqual(@as(f64, 10), value_module.to_number_unchecked(try node_shared.property(rt, error_constructor, "stackTraceLimit")));
}

test "emitWarning checks the type, the code and the warning" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const rt = fixture.host.rt;
    const process = fixture.process;
    try expect_thrown(rt, emit(rt, process, &.{ text(rt, "x"), test_runtime.number(5) }), "TypeError", "ERR_INVALID_ARG_TYPE");
    try expect_thrown(rt, emit(rt, process, &.{ text(rt, "x"), text(rt, "T"), test_runtime.number(5) }), "TypeError", "ERR_INVALID_ARG_TYPE");
    try expect_thrown(rt, emit(rt, process, &.{test_runtime.number(5)}), "TypeError", "ERR_INVALID_ARG_TYPE");
    const given = try function.construct(rt, try node_shared.read_global(rt, "Error"), &.{text(rt, "as is")}, try node_shared.read_global(rt, "Error"));
    _ = emit(rt, process, &.{given});
    try run_ticks(rt);
    try testing.expectEqual(given, try node_shared.array_at(rt, fixture.heard.seen, 0));
}

test "noDeprecation drops a deprecation, throwDeprecation throws it on the next tick" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const rt = fixture.host.rt;
    const process = fixture.process;
    try node_shared.set_property(rt, process, "noDeprecation", value_module.true_value);
    _ = emit(rt, process, &.{ text(rt, "old"), text(rt, "DeprecationWarning"), text(rt, "DEP1") });
    try run_ticks(rt);
    try testing.expectEqual(@as(u64, 0), try node_shared.array_length(rt, fixture.heard.seen));
    try node_shared.set_property(rt, process, "noDeprecation", value_module.false_value);
    try node_shared.set_property(rt, process, "throwDeprecation", value_module.true_value);
    try test_runtime.expect_value(emit(rt, process, &.{ text(rt, "old"), text(rt, "DeprecationWarning") }), undefined_value);
    const outcome = test_runtime.outcome_of(rt, function.call(rt, rt.tick_hook, undefined_value, &.{}));
    try testing.expect(outcome == .thrown);
    try expect_text(rt, try node_shared.property(rt, outcome.thrown, "message"), "old");
    try testing.expectEqual(@as(u64, 0), try node_shared.array_length(rt, fixture.heard.seen));
}

test "emitWarningSync emits at once" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const rt = fixture.host.rt;
    const sync = fixture.get("emitWarningSync");
    _ = try function.call(rt, sync, undefined_value, &.{ text(rt, "now"), text(rt, "W"), text(rt, "C") });
    try testing.expectEqual(@as(u64, 1), try node_shared.array_length(rt, fixture.heard.seen));
    const warning = try node_shared.array_at(rt, fixture.heard.seen, 0);
    try expect_text(rt, try node_shared.property(rt, warning, "name"), "W");
    try expect_text(rt, try node_shared.property(rt, warning, "code"), "C");
}

test "onWarning prints node's text, the hint once, and skips what is not a warning" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const rt = fixture.host.rt;
    const on_warning = fixture.get("onWarning");
    const sync = fixture.get("emitWarningSync");
    _ = try node_shared.call_method(rt, fixture.process, "on", &.{ text(rt, "warning"), on_warning });
    _ = try function.call(rt, sync, undefined_value, &.{ text(rt, "careful"), text(rt, "JsnWarning"), text(rt, "J1") });
    _ = try function.call(rt, sync, undefined_value, &.{ text(rt, "again"), text(rt, "JsnWarning") });
    _ = try function.call(rt, on_warning, undefined_value, &.{text(rt, "not an error")});
    _ = try function.call(rt, on_warning, undefined_value, &.{undefined_value});
    try testing.expectEqual(@as(u64, 2), try node_shared.array_length(rt, fixture.printed.seen));
    const pid = value_module.to_number_unchecked(try node_shared.property(rt, fixture.process, "pid"));
    var expected_buffer: [256]u8 = undefined;
    const first = try text_of(rt, try node_shared.array_at(rt, fixture.printed.seen, 0));
    defer testing.allocator.free(first);
    const head = try std.fmt.bufPrint(&expected_buffer, "(node:{d}) [J1] JsnWarning: careful\n(Use `", .{pid});
    try testing.expect(std.mem.startsWith(u8, first, head));
    try testing.expect(std.mem.endsWith(u8, first, " --trace-warnings ...` to show where the warning was created)"));
    const second = try text_of(rt, try node_shared.array_at(rt, fixture.printed.seen, 1));
    defer testing.allocator.free(second);
    try testing.expectEqualStrings(try std.fmt.bufPrint(&expected_buffer, "(node:{d}) JsnWarning: again", .{pid}), second);
    _ = try function.call(rt, fixture.get("resetForSerialization"), undefined_value, &.{});
    const options = node_shared.make_state(rt);
    try node_shared.set_property(rt, options, "type", text(rt, "DeprecationWarning"));
    try node_shared.set_property(rt, options, "detail", text(rt, "see the docs"));
    _ = try node_shared.call_method(rt, fixture.process, "emitWarning", &.{ text(rt, "old"), options });
    try run_ticks(rt);
    const third = try text_of(rt, try node_shared.array_at(rt, fixture.printed.seen, 2));
    defer testing.allocator.free(third);
    try testing.expect(std.mem.indexOf(u8, third, "DeprecationWarning: old\nsee the docs\n(Use `") != null);
    try testing.expect(std.mem.endsWith(u8, third, " --trace-deprecation ...` to show where the warning was created)"));
}

test "onWarning prints the stack when tracing and toString's text otherwise" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const rt = fixture.host.rt;
    const on_warning = fixture.get("onWarning");
    const error_constructor = try node_shared.read_global(rt, "Error");
    const warning = try function.construct(rt, error_constructor, &.{text(rt, "m")}, error_constructor);
    try node_shared.set_property(rt, warning, "toString", undefined_value);
    _ = try function.call(rt, on_warning, undefined_value, &.{warning});
    const plain = try text_of(rt, try node_shared.array_at(rt, fixture.printed.seen, 0));
    defer testing.allocator.free(plain);
    try testing.expect(std.mem.indexOf(u8, plain, ") Error: m\n(Use `") != null);
    try node_shared.set_property(rt, fixture.process, "traceProcessWarnings", value_module.true_value);
    try node_shared.set_property(rt, warning, "stack", text(rt, "STACK"));
    _ = try function.call(rt, on_warning, undefined_value, &.{warning});
    const traced = try text_of(rt, try node_shared.array_at(rt, fixture.printed.seen, 1));
    defer testing.allocator.free(traced);
    try testing.expect(std.mem.endsWith(u8, traced, ") STACK"));
    try node_shared.set_property(rt, fixture.process, "traceProcessWarnings", value_module.false_value);
    try node_shared.set_property(rt, fixture.process, "noDeprecation", value_module.true_value);
    try node_shared.set_property(rt, warning, "name", text(rt, "DeprecationWarning"));
    _ = try function.call(rt, on_warning, undefined_value, &.{warning});
    try testing.expectEqual(@as(u64, 2), try node_shared.array_length(rt, fixture.printed.seen));
}

test "is_text and optional_property follow === and ?." {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try testing.expect(node_warnings.is_text(rt, text(rt, "a"), "a"));
    try testing.expect(!node_warnings.is_text(rt, test_runtime.number(1), "1"));
    try testing.expectEqual(undefined_value, try node_warnings.optional_property(rt, value_module.null_value, "code"));
    try testing.expectEqual(undefined_value, try node_warnings.optional_property(rt, undefined_value, "code"));
}
