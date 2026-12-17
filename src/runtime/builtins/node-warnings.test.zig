//
// Tests node-warnings.zig: evaluating node:internal/warnings against module records made by
// hand, the warning text and its hint, the coercions of message, type, code and detail, and
// the queueMicrotask and console.error calls reading the global object at call time. A
// recorder function stands in for console.error and queueMicrotask where a test checks what
// they were called with, so no test prints a warning.
//

const std = @import("std");
const array = @import("../array.zig");
const define = @import("define.zig");
const function = @import("../function.zig");
const module_records = @import("../module-records.zig");
const node_warnings = @import("node-warnings.zig");
const object = @import("../object.zig");
const platform_module = @import("../platform.zig");
const program_info = @import("../program-info.zig");
const promise = @import("../promise.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const symbol = @import("../symbol.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const ExportInfo = program_info.ExportInfo;
const ModuleInfo = program_info.ModuleInfo;
const ProgramInfo = program_info.ProgramInfo;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;

//
// A ProgramInfo followed by its one module record, as the linker lays them out.
//
const Program = extern struct {
    program: ProgramInfo,
    modules: [1]ModuleInfo,
};

//
// Returns an export record for `name` bound to program cell `slot`.
//
fn export_record(name: []const u8, slot: u64) ExportInfo {
    return .{
        .name_address = @intFromPtr(name.ptr),
        .name_length = name.len,
        .kind = program_info.export_kind_global,
        .module_index = 0,
        .slot = slot,
    };
}

//
// Points the runtime at a one-module program holding node:internal/warnings with its two
// exports in cells 0 and 1, and makes its module records. The caller deinits the module
// records before the runtime and keeps `program`, `exports` and `globals` alive until then.
//
fn install_warnings_module(
    rt: *Runtime,
    program: *Program,
    exports: []const ExportInfo,
    globals: []u64,
) void {
    const path = "node:internal/warnings";
    program.* = .{
        .program = .{
            .module_count = 1,
            .globals_address = @intFromPtr(globals.ptr),
            .globals_count = globals.len,
            .relocations_address = 0,
            .relocation_count = 0,
            .linked_image_base = 0,
        },
        .modules = .{.{
            .instantiate_info = 0,
            .body_info = 0,
            .flags = 0,
            .path_address = @intFromPtr(path.ptr),
            .path_length = path.len,
            .requested_modules_address = 0,
            .requested_module_count = 0,
            .environment_cell_address = 0,
            .exports_address = @intFromPtr(exports.ptr),
            .export_count = exports.len,
        }},
    };
    rt.program = &program.program;
    module_records.init_module_records(rt);
}

//
// Records a call: appends its first argument and its `this` to the arrays in the first two
// slots and returns the value in the third slot.
//
fn record_call(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const slots = define.slots_of(call.callee);
    array.append(rt, slots[0], define.argument(call, 0));
    array.append(rt, slots[1], call.this);
    return slots[2];
}

//
// Throws the value in the third slot, after recording the call as record_call does.
//
fn record_and_throw(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = try record_call(rt, call);
    return runtime_state.throw_value(rt, define.slots_of(call.callee)[2]);
}

//
// A recorder function and the arrays it records its first arguments and `this` values in.
//
const Recorder = struct {
    function_value: Value,
    arguments: Value,
    thises: Value,
};

//
// Makes a recorder function returning `result`, or throwing it when `throws` holds.
//
fn make_recorder(rt: *Runtime, name: []const u8, result: Value, throws: bool) Recorder {
    var made: Value = undefined;
    if (throws) {
        made = define.create_function(rt, record_and_throw, define.key_of(rt, name), 1);
    } else {
        made = define.create_function(rt, record_call, define.key_of(rt, name), 1);
    }
    const arguments = array.create_array(rt, 0);
    const thises = array.create_array(rt, 0);
    define.slots_of(made)[0] = arguments;
    define.slots_of(made)[1] = thises;
    define.slots_of(made)[2] = result;
    return .{
        .function_value = made,
        .arguments = arguments,
        .thises = thises,
    };
}

//
// Puts a recorder in place as console.error on a fresh console object on the global object
// and returns the recorder and the console object through `console_out`.
//
fn install_console(rt: *Runtime, result: Value, throws: bool, console_out: *Value) Recorder {
    const recorder = make_recorder(rt, "error", result, throws);
    const console = object.create_plain_object(rt);
    define.define_value(rt, console, "error", recorder.function_value, 7);
    const global = runtime_state.intrinsic(rt, .global_object);
    object.set_property(rt, global, define.key_of(rt, "console"), console) catch unreachable;
    console_out.* = console;
    return recorder;
}

//
// Puts a recorder in place as the queueMicrotask global and returns it. It records the
// callback and does not run it, so a test runs the callback when it chooses.
//
fn install_queue_microtask(rt: *Runtime, result: Value, throws: bool) Recorder {
    const recorder = make_recorder(rt, "queueMicrotask", result, throws);
    const global = runtime_state.intrinsic(rt, .global_object);
    const key = define.key_of(rt, "queueMicrotask");
    object.set_property(rt, global, key, recorder.function_value) catch unreachable;
    return recorder;
}

//
// Returns element `index` of an array a recorder filled.
//
fn element(rt: *Runtime, values: Value, index: u32) !Value {
    return object.get_property(rt, values, object.index_key(index));
}

//
// Checks that a recorded warning text equals the expected text with this process's pid in
// the "(node:<pid>)" head, where `tail` is everything after the head and its space.
//
fn expect_warning_text(rt: *Runtime, actual: Value, tail: []const u8) !void {
    const pid = platform_module.process_id(&rt.platform);
    const expected = try std.fmt.allocPrint(
        testing.allocator,
        "(node:{d}) {s}",
        .{ pid, tail },
    );
    defer testing.allocator.free(expected);
    try testing.expect(string.equals_latin1(rt, actual, expected));
}

//
// Checks that a call threw an error whose name is `name`, clearing the pending exception.
//
fn expect_thrown_name(rt: *Runtime, result: anytype, name: []const u8) !void {
    if (result) |_| {
        return error.TestExpectedThrow;
    } else |_| {}
    const thrown = rt.pending_exception;
    rt.pending_exception = value_module.undefined_value;
    try testing.expect(value_module.is_object(thrown));
    const actual = try object.get_property(rt, thrown, runtime_state.name_value(rt, .name));
    try testing.expect(string.equals_latin1(rt, actual, name));
}

//
// Returns an object whose toString returns `text`, or throws `text` as a string when
// `throws` holds, recording each toString call in the recorder it returns through
// `recorder_out`.
//
fn make_coercible(rt: *Runtime, text: []const u8, throws: bool, recorder_out: *Recorder) Value {
    const recorder = make_recorder(rt, "toString", test_runtime.text(rt, text), throws);
    recorder_out.* = recorder;
    const made = object.create_plain_object(rt);
    define.define_value(rt, made, "toString", recorder.function_value, 7);
    return made;
}

//
// Records a getter read: appends the name in the second slot to the array in the first and
// returns the value in the third.
//
fn record_getter(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const slots = define.slots_of(call.callee);
    array.append(rt, slots[0], slots[1]);
    return slots[2];
}

//
// Throws the value in the third slot after recording the getter read.
//
fn record_getter_and_throw(
    rt: *Runtime,
    call: *const define.NativeCall,
) runtime_state.Thrown!Value {
    _ = try record_getter(rt, call);
    return runtime_state.throw_value(rt, define.slots_of(call.callee)[2]);
}

//
// Defines an accessor on `target` whose getter records its name in `order` and returns
// `value`, or throws it when `throws` holds.
//
fn define_recording_getter(
    rt: *Runtime,
    target: Value,
    name: []const u8,
    order: Value,
    value: Value,
    throws: bool,
) void {
    var getter: Value = undefined;
    if (throws) {
        getter = define.create_function(rt, record_getter_and_throw, define.key_of(rt, name), 0);
    } else {
        getter = define.create_function(rt, record_getter, define.key_of(rt, name), 0);
    }
    define.slots_of(getter)[0] = order;
    define.slots_of(getter)[1] = test_runtime.text(rt, name);
    define.slots_of(getter)[2] = value;
    object.define_accessor_with_attributes(
        rt,
        target,
        define.key_of(rt, name),
        getter,
        value_module.undefined_value,
        7,
    );
}

test "evaluate_warnings fills emitWarning and writeWarning sharing one hint" {
    //
    // The exports are functions named emitWarning and writeWarning of length 1, each with a
    // prototype whose constructor is the function. emitWarning queues a microtask callback
    // instead of printing, the callback prints through console.error with console as `this`,
    // the first warning of either kind carries the hint and the second does not, and a `new`
    // call returns an object with the function's prototype.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const exports = [_]ExportInfo{
        export_record("emitWarning", 0),
        export_record("writeWarning", 1),
    };
    var program: Program = undefined;
    var globals = [_]u64{ value_module.empty_value, value_module.empty_value };
    install_warnings_module(rt, &program, &exports, &globals);
    defer module_records.deinit_module_records(rt);
    try node_warnings.evaluate_warnings(rt, 0);
    const emit_warning = globals[0];
    const write_warning = globals[1];
    try testing.expect(object.is_callable(emit_warning));
    try testing.expect(object.is_callable(write_warning));
    const name_key = runtime_state.name_value(rt, .name);
    const length_key = runtime_state.name_value(rt, .length);
    const emit_name = try object.get_property(rt, emit_warning, name_key);
    try testing.expect(string.equals_latin1(rt, emit_name, "emitWarning"));
    const write_name = try object.get_property(rt, write_warning, name_key);
    try testing.expect(string.equals_latin1(rt, write_name, "writeWarning"));
    try testing.expectEqual(
        @as(f64, 1),
        value_module.to_number_unchecked(try object.get_property(rt, emit_warning, length_key)),
    );
    try testing.expectEqual(
        @as(f64, 1),
        value_module.to_number_unchecked(try object.get_property(rt, write_warning, length_key)),
    );
    const prototype_key = runtime_state.name_value(rt, .prototype);
    const emit_prototype = try object.get_property(rt, emit_warning, prototype_key);
    const constructor_key = runtime_state.name_value(rt, .constructor);
    try testing.expectEqual(
        emit_warning,
        try object.get_property(rt, emit_prototype, constructor_key),
    );

    var console: Value = undefined;
    const error_recorder = install_console(rt, value_module.undefined_value, false, &console);
    const queue_recorder = install_queue_microtask(rt, test_runtime.number(9), false);
    const returned = try function.call(
        rt,
        emit_warning,
        value_module.undefined_value,
        &.{test_runtime.text(rt, "first")},
    );
    try testing.expectEqual(value_module.undefined_value, returned);
    try testing.expectEqual(@as(u64, 1), array.length_of(queue_recorder.arguments));
    try testing.expectEqual(@as(u64, 0), array.length_of(error_recorder.arguments));
    try testing.expectEqual(
        value_module.undefined_value,
        try element(rt, queue_recorder.thises, 0),
    );
    const callback = try element(rt, queue_recorder.arguments, 0);
    const callback_name = try object.get_property(rt, callback, name_key);
    try testing.expect(string.equals_latin1(rt, callback_name, ""));
    try testing.expectEqual(
        @as(f64, 0),
        value_module.to_number_unchecked(try object.get_property(rt, callback, length_key)),
    );
    _ = try function.call(rt, callback, value_module.undefined_value, &.{});
    try testing.expectEqual(@as(u64, 1), array.length_of(error_recorder.arguments));
    try testing.expectEqual(console, try element(rt, error_recorder.thises, 0));
    const hint = "\n(Use `node --trace-warnings ...` to show where the warning was created)";
    try expect_warning_text(
        rt,
        try element(rt, error_recorder.arguments, 0),
        "Warning: first" ++ hint,
    );

    const warning = object.create_plain_object(rt);
    define.define_value(rt, warning, "message", test_runtime.text(rt, "second"), 7);
    define.define_value(rt, warning, "name", test_runtime.text(rt, "CustomWarning"), 7);
    define.define_value(rt, warning, "code", test_runtime.text(rt, "CODE1"), 7);
    define.define_value(rt, warning, "detail", test_runtime.text(rt, "the detail"), 7);
    const written = try function.call(rt, write_warning, value_module.undefined_value, &.{warning});
    try testing.expectEqual(value_module.undefined_value, written);
    try testing.expectEqual(@as(u64, 2), array.length_of(error_recorder.arguments));
    try expect_warning_text(
        rt,
        try element(rt, error_recorder.arguments, 1),
        "[CODE1] CustomWarning: second\nthe detail",
    );

    const made = try function.construct(
        rt,
        emit_warning,
        &.{test_runtime.text(rt, "third")},
        emit_warning,
    );
    try testing.expect(value_module.is_object(made));
    try testing.expectEqual(emit_prototype, try object.get_prototype_of(rt, made));
    try testing.expectEqual(@as(u64, 2), array.length_of(queue_recorder.arguments));
}

test "warning text defaults, coercions and the deprecation flag" {
    //
    // A missing message and type print as undefined and Warning, null and numbers and
    // objects convert as a template converts them, a code of null or a number prints in
    // brackets, the deprecation flag follows only the exact DeprecationWarning string, and a
    // symbol in the message, type or code throws a TypeError that leaves the hint for the
    // next warning that prints.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = node_warnings.__make_hint_state(rt);
    const emit_warning = node_warnings.__make_warning_function(
        rt,
        node_warnings.__emit_warning,
        "emitWarning",
        state,
    );
    var console: Value = undefined;
    const error_recorder = install_console(rt, test_runtime.number(5), false, &console);
    const queue_recorder = install_queue_microtask(rt, value_module.undefined_value, false);
    const hint = "\n(Use `node --trace-warnings ...` to show where the warning was created)";

    const symbol_value = symbol.create_symbol(rt, test_runtime.text(rt, "s"));
    try expect_thrown_name(
        rt,
        function.call(rt, emit_warning, value_module.undefined_value, &.{symbol_value}),
        "TypeError",
    );
    try expect_thrown_name(
        rt,
        function.call(
            rt,
            emit_warning,
            value_module.undefined_value,
            &.{ test_runtime.text(rt, "m"), test_runtime.text(rt, "T"), symbol_value },
        ),
        "TypeError",
    );
    try testing.expectEqual(@as(u64, 0), array.length_of(queue_recorder.arguments));
    try testing.expect(!try node_warnings.__hint_shown(rt, state));

    var coercion_recorder: Recorder = undefined;
    const deprecation_object = make_coercible(rt, "DeprecationWarning", false, &coercion_recorder);
    _ = try function.call(
        rt,
        emit_warning,
        value_module.undefined_value,
        &.{ value_module.undefined_value, deprecation_object, value_module.null_value },
    );
    const first_callback = try element(rt, queue_recorder.arguments, 0);
    _ = try function.call(rt, first_callback, value_module.undefined_value, &.{});
    try expect_warning_text(
        rt,
        try element(rt, error_recorder.arguments, 0),
        "[null] DeprecationWarning: undefined" ++ hint,
    );

    const cases = [_]struct {
        arguments: []const Value,
        tail: []const u8,
    }{
        .{
            .arguments = &.{},
            .tail = "Warning: undefined",
        },
        .{
            .arguments = &.{ value_module.null_value, value_module.null_value },
            .tail = "null: null",
        },
        .{
            .arguments = &.{
                test_runtime.number(42),
                test_runtime.number(7),
                test_runtime.number(3),
            },
            .tail = "[3] 7: 42",
        },
        .{
            .arguments = &.{
                test_runtime.text(rt, "m"),
                test_runtime.text(rt, "DeprecationWarning"),
            },
            .tail = "DeprecationWarning: m",
        },
    };
    for (cases, 0..) |case, position| {
        _ = try function.call(rt, emit_warning, value_module.undefined_value, case.arguments);
        const callback = try element(rt, queue_recorder.arguments, @intCast(position + 1));
        _ = try function.call(rt, callback, value_module.undefined_value, &.{});
        const printed = try element(rt, error_recorder.arguments, @intCast(position + 1));
        try expect_warning_text(rt, printed, case.tail);
    }

    const fresh_state = node_warnings.__make_hint_state(rt);
    const deprecation_text = try node_warnings.__warning_text(
        rt,
        fresh_state,
        test_runtime.text(rt, "old"),
        test_runtime.text(rt, "DeprecationWarning"),
        undefined_value,
        undefined_value,
    );
    const deprecation_hint =
        "\n(Use `node --trace-deprecation ...` to show where the warning was created)";
    try expect_warning_text(rt, deprecation_text, "DeprecationWarning: old" ++ deprecation_hint);
    try testing.expect(try node_warnings.__hint_shown(rt, fresh_state));
}

test "writeWarning reads message, name, code and detail in order" {
    //
    // The four properties are read in that order, a throwing getter stops the warning and
    // leaves the hint unshown, a string warning prints undefined for each missing property,
    // and undefined and null warnings throw a TypeError.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = node_warnings.__make_hint_state(rt);
    const write_warning = node_warnings.__make_warning_function(
        rt,
        node_warnings.__write_warning,
        "writeWarning",
        state,
    );
    var console: Value = undefined;
    const error_recorder = install_console(rt, value_module.undefined_value, false, &console);

    const order = array.create_array(rt, 0);
    const warning = object.create_plain_object(rt);
    define_recording_getter(rt, warning, "message", order, test_runtime.text(rt, "m"), false);
    define_recording_getter(rt, warning, "name", order, test_runtime.text(rt, "N"), false);
    define_recording_getter(rt, warning, "code", order, undefined_value, false);
    define_recording_getter(rt, warning, "detail", order, test_runtime.text(rt, "d"), false);
    _ = try function.call(rt, write_warning, value_module.undefined_value, &.{warning});
    const expected_order = [_][]const u8{ "message", "name", "code", "detail" };
    try testing.expectEqual(@as(u64, 4), array.length_of(order));
    for (expected_order, 0..) |name, position| {
        const read = try element(rt, order, @intCast(position));
        try testing.expect(string.equals_latin1(rt, read, name));
    }
    const hint = "\n(Use `node --trace-warnings ...` to show where the warning was created)";
    try expect_warning_text(rt, try element(rt, error_recorder.arguments, 0), "N: m\nd" ++ hint);

    const throwing_order = array.create_array(rt, 0);
    const throwing = object.create_plain_object(rt);
    const boom = test_runtime.text(rt, "getter boom");
    const message_text = test_runtime.text(rt, "m");
    define_recording_getter(rt, throwing, "message", throwing_order, message_text, false);
    define_recording_getter(rt, throwing, "name", throwing_order, boom, true);
    const thrown_result = function.call(
        rt,
        write_warning,
        value_module.undefined_value,
        &.{throwing},
    );
    try testing.expectError(error.Thrown, thrown_result);
    try testing.expectEqual(boom, rt.pending_exception);
    rt.pending_exception = value_module.undefined_value;
    try testing.expectEqual(@as(u64, 2), array.length_of(throwing_order));
    try testing.expectEqual(@as(u64, 1), array.length_of(error_recorder.arguments));

    _ = try function.call(
        rt,
        write_warning,
        value_module.undefined_value,
        &.{test_runtime.text(rt, "str")},
    );
    try expect_warning_text(
        rt,
        try element(rt, error_recorder.arguments, 1),
        "undefined: undefined",
    );
    try expect_thrown_name(
        rt,
        function.call(rt, write_warning, value_module.undefined_value, &.{}),
        "TypeError",
    );
    try expect_thrown_name(
        rt,
        function.call(rt, write_warning, value_module.undefined_value, &.{value_module.null_value}),
        "TypeError",
    );
}

test "queueMicrotask and console are read from the global object at call time" {
    //
    // A queueMicrotask that throws propagates after the hint is spent, the queued callback
    // reads console when it runs rather than when the warning was made, a console.error that
    // throws propagates from writeWarning, and deleting either global makes the call throw a
    // ReferenceError. With the real queueMicrotask the warning prints when the jobs run.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = node_warnings.__make_hint_state(rt);
    const emit_warning = node_warnings.__make_warning_function(
        rt,
        node_warnings.__emit_warning,
        "emitWarning",
        state,
    );
    const write_warning = node_warnings.__make_warning_function(
        rt,
        node_warnings.__write_warning,
        "writeWarning",
        state,
    );
    var console: Value = undefined;
    const error_recorder = install_console(rt, value_module.undefined_value, false, &console);
    const boom = test_runtime.text(rt, "queue boom");
    _ = install_queue_microtask(rt, boom, true);
    const queue_result = function.call(
        rt,
        emit_warning,
        value_module.undefined_value,
        &.{test_runtime.text(rt, "m")},
    );
    try testing.expectError(error.Thrown, queue_result);
    try testing.expectEqual(boom, rt.pending_exception);
    rt.pending_exception = value_module.undefined_value;
    try testing.expect(try node_warnings.__hint_shown(rt, state));

    const queue_recorder = install_queue_microtask(rt, value_module.undefined_value, false);
    _ = try function.call(
        rt,
        emit_warning,
        value_module.undefined_value,
        &.{test_runtime.text(rt, "later")},
    );
    var second_console: Value = undefined;
    const second_recorder = install_console(rt, test_runtime.number(6), false, &second_console);
    const callback = try element(rt, queue_recorder.arguments, 0);
    const callback_result = try function.call(rt, callback, value_module.undefined_value, &.{});
    try testing.expectEqual(test_runtime.number(6), callback_result);
    try testing.expectEqual(@as(u64, 0), array.length_of(error_recorder.arguments));
    try testing.expectEqual(@as(u64, 1), array.length_of(second_recorder.arguments));
    try testing.expectEqual(second_console, try element(rt, second_recorder.thises, 0));

    var throwing_console: Value = undefined;
    _ = install_console(rt, boom, true, &throwing_console);
    const warning = object.create_plain_object(rt);
    define.define_value(rt, warning, "message", test_runtime.text(rt, "m"), 7);
    define.define_value(rt, warning, "name", test_runtime.text(rt, "N"), 7);
    const write_result = function.call(
        rt,
        write_warning,
        value_module.undefined_value,
        &.{warning},
    );
    try testing.expectError(error.Thrown, write_result);
    try testing.expectEqual(boom, rt.pending_exception);
    rt.pending_exception = value_module.undefined_value;

    const global = runtime_state.intrinsic(rt, .global_object);
    _ = try object.delete(rt, global, define.key_of(rt, "console"));
    try expect_thrown_name(
        rt,
        function.call(rt, write_warning, value_module.undefined_value, &.{warning}),
        "ReferenceError",
    );
    _ = try object.delete(rt, global, define.key_of(rt, "queueMicrotask"));
    try expect_thrown_name(
        rt,
        function.call(
            rt,
            emit_warning,
            value_module.undefined_value,
            &.{test_runtime.text(rt, "m")},
        ),
        "ReferenceError",
    );
}

test "emitWarning prints through the real queueMicrotask when jobs run" {
    //
    // With queueMicrotask as the realm made it, nothing prints during the call and the
    // warning prints when the job queue runs.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = node_warnings.__make_hint_state(rt);
    const emit_warning = node_warnings.__make_warning_function(
        rt,
        node_warnings.__emit_warning,
        "emitWarning",
        state,
    );
    var console: Value = undefined;
    const error_recorder = install_console(rt, value_module.undefined_value, false, &console);
    _ = try function.call(
        rt,
        emit_warning,
        value_module.undefined_value,
        &.{test_runtime.text(rt, "queued")},
    );
    try testing.expectEqual(@as(u64, 0), array.length_of(error_recorder.arguments));
    try testing.expectEqual(@as(?Value, null), promise.run_jobs(rt));
    try testing.expectEqual(@as(u64, 1), array.length_of(error_recorder.arguments));
    const hint = "\n(Use `node --trace-warnings ...` to show where the warning was created)";
    try expect_warning_text(
        rt,
        try element(rt, error_recorder.arguments, 0),
        "Warning: queued" ++ hint,
    );
}

test "warning helpers build text and read globals" {
    //
    // The hint state starts unshown and marks shown, the append helpers join text and
    // converted values and throw for a symbol, __read_global returns a global and throws a
    // ReferenceError for a missing one, and the construct helpers pass a plain result
    // through and prefer a returned object over the made one.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = node_warnings.__make_hint_state(rt);
    try testing.expect(!try node_warnings.__hint_shown(rt, state));
    try node_warnings.__mark_hint_shown(rt, state);
    try testing.expect(try node_warnings.__hint_shown(rt, state));
    const prototype = try object.get_prototype_of(rt, state);
    try testing.expectEqual(value_module.null_value, prototype);

    var text = string.string_from_latin1(rt, "a");
    text = try node_warnings.__append_text(rt, text, "b");
    text = try node_warnings.__append_value(rt, text, test_runtime.number(3));
    try testing.expect(string.equals_latin1(rt, text, "ab3"));
    const symbol_value = symbol.create_symbol(rt, test_runtime.text(rt, "s"));
    try expect_thrown_name(rt, node_warnings.__append_value(rt, text, symbol_value), "TypeError");

    const global = runtime_state.intrinsic(rt, .global_object);
    try testing.expectEqual(global, try node_warnings.__read_global(rt, "globalThis"));
    try expect_thrown_name(
        rt,
        node_warnings.__read_global(rt, "noSuchGlobalForWarnings"),
        "ReferenceError",
    );

    const plain_call: define.NativeCall = .{
        .callee = global,
        .this = value_module.undefined_value,
        .arguments = &.{},
        .new_target = value_module.undefined_value,
    };
    try testing.expectEqual(
        value_module.undefined_value,
        try node_warnings.__begin_construct(rt, &plain_call),
    );
    try testing.expectEqual(
        test_runtime.number(4),
        node_warnings.__finish_construct(value_module.undefined_value, test_runtime.number(4)),
    );
    const made = object.create_plain_object(rt);
    try testing.expectEqual(
        made,
        node_warnings.__finish_construct(made, test_runtime.number(4)),
    );
    const other = object.create_plain_object(rt);
    try testing.expectEqual(other, node_warnings.__finish_construct(made, other));

    var console: Value = undefined;
    const error_recorder = install_console(rt, test_runtime.number(8), false, &console);
    const printed = try node_warnings.__call_console_error(rt, test_runtime.text(rt, "direct"));
    try testing.expectEqual(test_runtime.number(8), printed);
    try testing.expectEqual(console, try element(rt, error_recorder.thises, 0));
    const print_function = define.create_function(
        rt,
        node_warnings.__print_warning,
        string.string_from_latin1(rt, ""),
        0,
    );
    define.slots_of(print_function)[0] = test_runtime.text(rt, "from slot");
    const print_result = try function.call(rt, print_function, value_module.undefined_value, &.{});
    try testing.expectEqual(test_runtime.number(8), print_result);
    const slot_text = try element(rt, error_recorder.arguments, 1);
    try testing.expect(string.equals_latin1(rt, slot_text, "from slot"));

    const warning_function = node_warnings.__make_warning_function(
        rt,
        node_warnings.__emit_warning,
        "emitWarning",
        state,
    );
    const call: define.NativeCall = .{
        .callee = warning_function,
        .this = value_module.undefined_value,
        .arguments = &.{},
        .new_target = value_module.undefined_value,
    };
    try testing.expectEqual(state, node_warnings.__hint_state_of(&call));
}
