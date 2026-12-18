//
// Tests node-util.zig: the default object and function names and lengths, inspect and
// its default options, colors and styles, format, stripVTControlCharacters, styleText,
// inherits, callbackify, promisify, deprecate, debuglog, the equality wrappers,
// markPromiseAsHandled, aborted and the transferable abort values, against a full
// runtime with validators, error constructors, emitWarning, types and the other
// dependency values standing in for the module's dependencies and recording how they
// were called. The AbortSignal, AbortController, TextEncoder and TextDecoder globals
// are fakes the tests install, as the global modules define the real ones before
// node:util evaluates. Promise settlement is read from the promise itself and microtasks
// are run by the tests, so no test waits.
//

const std = @import("std");
const node_util = @import("node-util.zig");
const array_module = @import("../array.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const function = @import("../function.zig");
const node_shared = @import("node-shared.zig");
const node_uv_errors = @import("node-uv-errors.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const promise = @import("../promise.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");


const testing = std.testing;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;

//
// One field of an object a test builds: its name and the value it holds.
//
const Field = struct {
    //
    // The field's name.
    //
    name: []const u8,

    //
    // The field's value.
    //
    value: Value,
};

//
// Returns property `name` of `target`, failing the test when reading it throws.
//
fn property(rt: *Runtime, target: Value, name: []const u8) !Value {
    return object.get_property(rt, target, define.key_of(rt, name));
}

//
// Returns the text value of `text`.
//
fn text(rt: *Runtime, bytes: []const u8) Value {
    return node_shared.text_value(rt, bytes);
}

//
// Returns the number value of `number`.
//
fn number(number_value: f64) Value {
    return value_module.from_number(number_value);
}

//
// Checks that `value` is the string `expected`, whose bytes are the string's UTF-8.
//
fn expect_text(rt: *Runtime, value: Value, expected: []const u8) !void {
    try testing.expect(value_module.is_string(value));
    const gpa = runtime_state.system_allocator(rt);
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(gpa);
    try string.append_utf8(rt, &bytes, gpa, value, false);
    try testing.expectEqualStrings(expected, bytes.items);
}

//
// Checks that `list`, an array of strings, holds exactly `expected` in order.
//
fn expect_text_list(rt: *Runtime, list: Value, expected: []const []const u8) !void {
    try testing.expectEqual(@as(u64, @intCast(expected.len)), array_module.length_of(list));
    for (expected, 0..) |expected_text, index| {
        try expect_text(rt, array_module.dense_elements_of(list)[index], expected_text);
    }
}

//
// Checks that the own keys of `target` are exactly `expected` in order. Symbol keys are
// checked by their descriptions in brackets.
//
fn expect_own_keys(rt: *Runtime, target: Value, expected: []const []const u8) !void {
    const keys = try object.own_property_keys(rt, target);
    try testing.expectEqual(
        @as(u64, @intCast(expected.len)),
        @as(u64, @intCast(object.keys_of(keys).len)),
    );
    for (expected, 0..) |name, index| {
        const key = object.keys_of(keys)[index];
        if (value_module.is_symbol(key)) {
            const shown = define.symbol_function_name(rt, key, "");
            try expect_text(rt, shown, name);
        } else {
            try expect_text(rt, object.key_to_value(rt, key), name);
        }
    }
}

//
// Returns the descriptor of property `name` of `target`, failing when it has none.
//
fn descriptor_of(rt: *Runtime, target: Value, name: []const u8) !object.PropertyDescriptor {
    var descriptor: object.PropertyDescriptor = .{};
    const found = try object.get_own_property(rt, target, define.key_of(rt, name), &descriptor);
    try testing.expect(found);
    return descriptor;
}

//
// Checks a data descriptor's value and its writable, enumerable and configurable bits.
//
fn expect_data_descriptor(
    descriptor: object.PropertyDescriptor,
    value: Value,
    writable: bool,
    enumerable: bool,
    configurable: bool,
) !void {
    try testing.expect(!object.is_accessor_descriptor(&descriptor));
    try testing.expectEqual(value, descriptor.value);
    const fields = object.descriptor_field;
    try testing.expectEqual(writable, descriptor.fields & fields.writable != 0);
    try testing.expectEqual(enumerable, descriptor.fields & fields.enumerable != 0);
    try testing.expectEqual(configurable, descriptor.fields & fields.configurable != 0);
}

//
// Checks an accessor descriptor's getter and setter names and lengths and its enumerable
// and configurable bits. A setter name of "" means there is no setter.
//
fn expect_accessor_descriptor(
    rt: *Runtime,
    descriptor: object.PropertyDescriptor,
    getter_name: []const u8,
    setter_name: []const u8,
    enumerable: bool,
    configurable: bool,
) !void {
    try testing.expect(object.is_accessor_descriptor(&descriptor));
    try expect_text(rt, try property(rt, descriptor.getter, "name"), getter_name);
    try testing.expectEqual(number(0), try property(rt, descriptor.getter, "length"));
    try testing.expect(!object.is_constructor(descriptor.getter));
    try testing.expectEqual(undefined_value, try property(rt, descriptor.getter, "prototype"));
    if (setter_name.len == 0) {
        try testing.expectEqual(undefined_value, descriptor.setter);
    } else {
        try expect_text(rt, try property(rt, descriptor.setter, "name"), setter_name);
        try testing.expectEqual(number(1), try property(rt, descriptor.setter, "length"));
        try testing.expect(!object.is_constructor(descriptor.setter));
    }
    const fields = object.descriptor_field;
    try testing.expectEqual(enumerable, descriptor.fields & fields.enumerable != 0);
    try testing.expectEqual(configurable, descriptor.fields & fields.configurable != 0);
}

//
// Checks a function's name, length, constructibility and whether it holds a prototype
// object of its own.
//
fn expect_function(
    rt: *Runtime,
    function_value: Value,
    name: []const u8,
    length: f64,
    constructible: bool,
    holds_prototype: bool,
) !void {
    try testing.expect(object.is_callable(function_value));
    try expect_text(rt, try property(rt, function_value, "name"), name);
    try testing.expectEqual(number(length), try property(rt, function_value, "length"));
    try testing.expectEqual(constructible, object.is_constructor(function_value));
    const prototype = try property(rt, function_value, "prototype");
    try testing.expectEqual(holds_prototype, value_module.is_object(prototype));
    try expect_data_descriptor(
        try descriptor_of(rt, function_value, "length"),
        number(length),
        false,
        false,
        true,
    );
    try expect_data_descriptor(
        try descriptor_of(rt, function_value, "name"),
        try property(rt, function_value, "name"),
        false,
        false,
        true,
    );
}

//
// Calls `callee` with undefined as `this` and `arguments`, failing the test on a throw.
//
fn call(rt: *Runtime, callee: Value, arguments: []const Value) !Value {
    return function.call(rt, callee, undefined_value, arguments);
}

//
// Calls `callee` with `this_value` and `arguments`, failing the test on a throw.
//
fn call_on(rt: *Runtime, callee: Value, this_value: Value, arguments: []const Value) !Value {
    return function.call(rt, callee, this_value, arguments);
}

//
// Calls method `name` of `target` with `arguments`, failing the test on a throw.
//
fn call_method(rt: *Runtime, target: Value, name: []const u8, arguments: []const Value) !Value {
    return node_shared.call_method(rt, target, name, arguments);
}

//
// Checks that `promise_value` is still pending.
//
fn expect_pending(promise_value: Value) !void {
    try testing.expect(promise.is_promise(promise_value));
    try testing.expectEqual(
        object_layout.promise_state.pending,
        promise.promise_of(promise_value).state,
    );
}

//
// Checks that `promise_value` fulfilled with `expected`.
//
fn expect_fulfilled(promise_value: Value, expected: Value) !void {
    try testing.expect(promise.is_promise(promise_value));
    try testing.expectEqual(
        object_layout.promise_state.fulfilled,
        promise.promise_of(promise_value).state,
    );
    try testing.expectEqual(expected, promise.promise_of(promise_value).result);
}

//
// Checks that `promise_value` rejected, and returns the rejection reason.
//
fn expect_rejected(promise_value: Value) !Value {
    try testing.expect(promise.is_promise(promise_value));
    try testing.expectEqual(
        object_layout.promise_state.rejected,
        promise.promise_of(promise_value).state,
    );
    return promise.promise_of(promise_value).result;
}

//
// Runs the queued microtask jobs, failing the test when one throws uncaught.
//
fn run_jobs(rt: *Runtime) !void {
    try testing.expectEqual(@as(?Value, null), promise.run_jobs(rt));
}

//
// Makes an object holding `fields` as its own enumerable properties.
//
fn make_object(rt: *Runtime, fields: []const Field) Value {
    const made = object.create_plain_object(rt);
    for (fields) |field| {
        node_shared.define_data(rt, made, field.name, field.value, 7);
    }
    return made;
}

//
// Throws a TypeError object holding `code` and `message`, as a fake validator or warning
// function throws when a test asks it to.
//
fn throw_fake_error(rt: *Runtime, code: []const u8, message: []const u8) runtime_state.Thrown {
    const error_object = object.create_plain_object(rt);
    node_shared.define_data(rt, error_object, "name", text(rt, "TypeError"), 7);
    node_shared.define_data(rt, error_object, "code", text(rt, code), 7);
    node_shared.define_data(rt, error_object, "message", text(rt, message), 7);
    return runtime_state.throw_value(rt, error_object);
}

//
// A validator standing in for one of node:internal/errors': records its name and the
// argument name it was given, with the option bits for validateObject and the choice
// count for validateOneOf, then checks the value the way node's validator does and
// throws a TypeError holding node's code when it is wrong. Its slot holds its name and
// the recorded state.
//
fn fake_validator(rt: *Runtime, call_value: *const define.NativeCall) runtime_state.Thrown!Value {
    const held = node_shared.state_of(call_value);
    const name = try node_shared.state_get(rt, held, "name");
    const recorded = try node_shared.state_get(rt, held, "recorded");
    const calls = try node_shared.state_get(rt, recorded, "validatorCalls");
    const argument_name = define.argument(call_value, 1);
    var entry = try string.concat(rt, name, text(rt, ":"));
    entry = try string.concat(rt, entry, argument_name);
    if (string.equals_latin1(rt, name, "validateObject")) {
        var options = define.argument(call_value, 2);
        if (options == undefined_value) {
            options = number(0);
        }
        entry = try string.concat(rt, entry, text(rt, ":"));
        entry = try string.concat(rt, entry, try conversions.to_string(rt, options));
        node_shared.state_set(rt, recorded, "lastValidateObjectOptions", options);
    }
    if (string.equals_latin1(rt, name, "validateOneOf")) {
        const choices = define.argument(call_value, 2);
        node_shared.state_set(rt, recorded, "lastOneOfChoices", choices);
    }
    array_module.append(rt, calls, entry);
    const value = define.argument(call_value, 0);
    if (string.equals_latin1(rt, name, "validateString")) {
        if (!value_module.is_string(value)) {
            return throw_fake_error(rt, "ERR_INVALID_ARG_TYPE", "must be a string");
        }
        return undefined_value;
    }
    if (string.equals_latin1(rt, name, "validateNumber")) {
        if (!value_module.is_number(value)) {
            return throw_fake_error(rt, "ERR_INVALID_ARG_TYPE", "must be a number");
        }
        return undefined_value;
    }
    if (string.equals_latin1(rt, name, "validateInteger")) {
        if (!value_module.is_number(value)) {
            return throw_fake_error(rt, "ERR_INVALID_ARG_TYPE", "must be a number");
        }
        const number_value = value_module.to_number_unchecked(value);
        const lowest = value_module.to_number_unchecked(define.argument(call_value, 2));
        const highest = value_module.to_number_unchecked(define.argument(call_value, 3));
        if (@trunc(number_value) != number_value) {
            return throw_fake_error(rt, "ERR_OUT_OF_RANGE", "must be an integer");
        }
        if (number_value < lowest or number_value > highest) {
            return throw_fake_error(rt, "ERR_OUT_OF_RANGE", "out of range");
        }
        return undefined_value;
    }
    if (string.equals_latin1(rt, name, "validateBoolean")) {
        if (!value_module.is_boolean(value)) {
            return throw_fake_error(rt, "ERR_INVALID_ARG_TYPE", "must be a boolean");
        }
        return undefined_value;
    }
    if (string.equals_latin1(rt, name, "validateFunction")) {
        if (!object.is_callable(value)) {
            return throw_fake_error(rt, "ERR_INVALID_ARG_TYPE", "must be a function");
        }
        return undefined_value;
    }
    if (string.equals_latin1(rt, name, "validateObject")) {
        var options = define.argument(call_value, 2);
        if (options == undefined_value) {
            options = number(0);
        }
        const bits = try conversions.to_int32(rt, options);
        var invalid = false;
        if (value == value_module.null_value) {
            if (bits & 1 == 0) {
                invalid = true;
            }
        } else if (object.is_array(value)) {
            if (bits & 2 == 0) {
                invalid = true;
            }
        } else if (!node_shared.has_object_type(value)) {
            if (!object.is_callable(value)) {
                invalid = true;
            } else if (bits & 4 == 0) {
                invalid = true;
            }
        }
        if (invalid) {
            return throw_fake_error(rt, "ERR_INVALID_ARG_TYPE", "must be an object");
        }
        return undefined_value;
    }
    if (string.equals_latin1(rt, name, "validateAbortSignal")) {
        if (value == undefined_value) {
            return undefined_value;
        }
        var invalid = false;
        if (!node_shared.has_object_type(value)) {
            invalid = true;
        } else if (!try object.has_property(rt, value, define.key_of(rt, "aborted"))) {
            invalid = true;
        }
        if (invalid) {
            return throw_fake_error(rt, "ERR_INVALID_ARG_TYPE", "must be an AbortSignal");
        }
        return undefined_value;
    }
    const choices = define.argument(call_value, 2);
    const included = try node_shared.call_method(rt, choices, "includes", &.{value});
    if (!conversions.to_boolean(included)) {
        return throw_fake_error(rt, "ERR_INVALID_ARG_VALUE", "must be one of the choices");
    }
    return undefined_value;
}

//
// An error constructor standing in for one of node:internal/errors': records its name
// and arguments in the recorded state and makes an object holding the name TypeError for
// the argument errors and Error otherwise, the code its name gives and a message naming
// the constructor and its first argument when it holds text.
//
fn fake_error_constructor(
    rt: *Runtime,
    call_value: *const define.NativeCall,
) runtime_state.Thrown!Value {
    const made = try node_shared.begin_construct(rt, call_value);
    const held = node_shared.state_of(call_value);
    const name = try node_shared.state_get(rt, held, "name");
    const recorded = try node_shared.state_get(rt, held, "recorded");
    const constructions = try node_shared.state_get(rt, recorded, "errorConstructions");
    const record = node_shared.make_state(rt);
    node_shared.state_set(rt, record, "name", name);
    const arguments = array_module.create_array_from(rt, call_value.arguments);
    node_shared.state_set(rt, record, "arguments", arguments);
    array_module.append(rt, constructions, record);
    const error_object = object.create_plain_object(rt);
    var error_name = text(rt, "Error");
    if (string.equals_latin1(rt, name, "ERR_INVALID_ARG_TYPE")) {
        error_name = text(rt, "TypeError");
    }
    if (string.equals_latin1(rt, name, "ERR_INVALID_ARG_VALUE")) {
        error_name = text(rt, "TypeError");
    }
    node_shared.define_data(rt, error_object, "name", error_name, 7);
    node_shared.define_data(rt, error_object, "code", name, 7);
    var message = name;
    if (call_value.arguments.len > 0) {
        if (value_module.is_string(call_value.arguments[0])) {
            message = try string.concat(rt, message, text(rt, ": "));
            message = try string.concat(rt, message, call_value.arguments[0]);
        }
    }
    node_shared.define_data(rt, error_object, "message", message, 7);
    return node_shared.finish_construct(made, error_object);
}

//
// The emitWarning standing in for node:internal/warnings': records how many arguments it
// was given and their text in the recorded state, and throws when the recorded state
// asks it to.
//
fn fake_emit_warning(
    rt: *Runtime,
    call_value: *const define.NativeCall,
) runtime_state.Thrown!Value {
    const recorded = node_shared.state_of(call_value);
    const warnings = try node_shared.state_get(rt, recorded, "warnings");
    var entry = try conversions.to_string(
        rt,
        number(@floatFromInt(call_value.arguments.len)),
    );
    for (call_value.arguments) |argument_value| {
        entry = try string.concat(rt, entry, text(rt, "|"));
        entry = try string.concat(rt, entry, try conversions.to_string(rt, argument_value));
    }
    array_module.append(rt, warnings, entry);
    const should_throw = try node_shared.state_get(rt, recorded, "warningThrows");
    if (should_throw == value_module.true_value) {
        return throw_fake_error(rt, "ERR_TEST_WARNING", "the warning threw");
    }
    return undefined_value;
}

//
// The isPromise standing in for util.types.isPromise: records its `this` and argument,
// gives the override the recorded state holds when one is set, and otherwise tells
// whether the value is a promise of the runtime.
//
fn fake_is_promise(rt: *Runtime, call_value: *const define.NativeCall) runtime_state.Thrown!Value {
    const recorded = node_shared.state_of(call_value);
    node_shared.state_set(rt, recorded, "isPromiseThis", call_value.this);
    node_shared.state_set(rt, recorded, "isPromiseArgument", define.argument(call_value, 0));
    const count = try node_shared.state_get(rt, recorded, "isPromiseCount");
    const next = value_module.to_number_unchecked(count) + 1;
    node_shared.state_set(rt, recorded, "isPromiseCount", number(next));
    const override = try node_shared.state_get(rt, recorded, "isPromiseOverride");
    if (override != undefined_value) {
        return override;
    }
    if (promise.is_promise(define.argument(call_value, 0))) {
        return value_module.true_value;
    }
    return value_module.false_value;
}

//
// A comparisons function standing in for one of node:internal/util/comparisons':
// records its arguments and gives the result the recorded state holds for it. Its slot
// holds its name and the recorded state.
//
fn fake_comparison(rt: *Runtime, call_value: *const define.NativeCall) runtime_state.Thrown!Value {
    const held = node_shared.state_of(call_value);
    const name = try node_shared.state_get(rt, held, "name");
    const recorded = try node_shared.state_get(rt, held, "recorded");
    const record = node_shared.make_state(rt);
    const arguments = array_module.create_array_from(rt, call_value.arguments);
    node_shared.state_set(rt, record, "arguments", arguments);
    node_shared.state_set(rt, record, "this", call_value.this);
    if (string.equals_latin1(rt, name, "isDeepStrictEqual")) {
        node_shared.state_set(rt, recorded, "deepCall", record);
        return node_shared.state_get(rt, recorded, "deepResult");
    }
    node_shared.state_set(rt, recorded, "partialCall", record);
    return node_shared.state_get(rt, recorded, "partialResult");
}

//
// The AbortController standing in for the global: counts its constructions in the
// recorded state and makes an object holding a fresh fake signal as its signal.
//
fn fake_abort_controller(
    rt: *Runtime,
    call_value: *const define.NativeCall,
) runtime_state.Thrown!Value {
    const made = try node_shared.begin_construct(rt, call_value);
    const recorded = node_shared.state_of(call_value);
    const count = try node_shared.state_get(rt, recorded, "controllerCount");
    const next = value_module.to_number_unchecked(count) + 1;
    node_shared.state_set(rt, recorded, "controllerCount", number(next));
    const controller = object.create_plain_object(rt);
    const signal = try make_signal(rt, recorded, false);
    node_shared.define_data(rt, controller, "signal", signal, 7);
    return node_shared.finish_construct(made, controller);
}

//
// The addEventListener of a fake signal: records the event name, listener and options
// in the signal's record.
//
fn fake_add_event_listener(
    rt: *Runtime,
    call_value: *const define.NativeCall,
) runtime_state.Thrown!Value {
    const held = node_shared.state_of(call_value);
    node_shared.state_set(rt, held, "listenerName", define.argument(call_value, 0));
    node_shared.state_set(rt, held, "listener", define.argument(call_value, 1));
    node_shared.state_set(rt, held, "listenerOptions", define.argument(call_value, 2));
    node_shared.state_set(rt, held, "listenerThis", call_value.this);
    const count = try node_shared.state_get(rt, held, "listenerCount");
    const next = value_module.to_number_unchecked(count) + 1;
    node_shared.state_set(rt, held, "listenerCount", number(next));
    return undefined_value;
}

//
// Makes a fake AbortSignal with the given aborted flag, holding the global AbortSignal
// fake's prototype, an addEventListener recording in its record, and the record kept in
// the recorded state under lastSignalRecord. Its reason is a fresh object.
//
fn make_signal(rt: *Runtime, recorded: Value, aborted: bool) !Value {
    const abort_signal = try node_shared.read_global(rt, "AbortSignal");
    const prototype = try property(rt, abort_signal, "prototype");
    const signal = object.create_object(rt, prototype);
    var aborted_value = value_module.false_value;
    if (aborted) {
        aborted_value = value_module.true_value;
    }
    node_shared.define_data(rt, signal, "aborted", aborted_value, 7);
    node_shared.define_data(rt, signal, "reason", object.create_plain_object(rt), 7);
    const record = node_shared.make_state(rt);
    node_shared.state_set(rt, record, "listenerCount", number(0));
    node_shared.state_set(rt, record, "listener", undefined_value);
    const add_listener = node_shared.make_plain_function(
        rt,
        fake_add_event_listener,
        "addEventListener",
        2,
        record,
    );
    node_shared.define_data(rt, signal, "addEventListener", add_listener, 7);
    node_shared.state_set(rt, recorded, "lastSignalRecord", record);
    node_shared.state_set(rt, record, "signal", signal);
    return signal;
}

//
// Installs the fake AbortSignal, AbortController, TextEncoder and TextDecoder globals
// and keeps them in the recorded state, as the global modules define the real ones
// before node:util evaluates.
//
fn install_globals(rt: *Runtime, recorded: Value) void {
    const abort_signal = node_shared.make_plain_function(
        rt,
        marker_body,
        "AbortSignal",
        0,
        recorded,
    );
    node_shared.define_global(rt, "AbortSignal", abort_signal, false);
    node_shared.state_set(rt, recorded, "AbortSignal", abort_signal);
    const abort_controller = node_shared.make_plain_function(
        rt,
        fake_abort_controller,
        "AbortController",
        0,
        recorded,
    );
    node_shared.define_global(rt, "AbortController", abort_controller, false);
    node_shared.state_set(rt, recorded, "AbortController", abort_controller);
    const encoder = node_shared.make_plain_function(rt, marker_body, "TextEncoder", 0, recorded);
    node_shared.define_global(rt, "TextEncoder", encoder, false);
    node_shared.state_set(rt, recorded, "TextEncoder", encoder);
    const decoder = node_shared.make_plain_function(rt, marker_body, "TextDecoder", 0, recorded);
    node_shared.define_global(rt, "TextDecoder", decoder, false);
    node_shared.state_set(rt, recorded, "TextDecoder", decoder);
    const process = object.create_plain_object(rt);
    const next_tick = node_shared.make_plain_function(rt, fake_next_tick, "nextTick", 1, recorded);
    node_shared.define_data(rt, process, "nextTick", next_tick, 7);
    node_shared.define_global(rt, "process", process, false);
}

//
// A stand-in for process.nextTick(callback, ...arguments): queues the call as a microtask,
// so run_jobs runs the ticks a test's callbackified calls queue.
//
fn fake_next_tick(rt: *Runtime, native_call: *const define.NativeCall) runtime_state.Thrown!Value {
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "callback", native_call.arguments[0]);
    node_shared.state_set(rt, held, "arguments", array_module.create_array_from(rt, native_call.arguments[1..]));
    const queued = node_shared.make_plain_function(rt, fake_tick_body, "", 0, held);
    const queue = try node_shared.read_global(rt, "queueMicrotask");
    return function.call(rt, queue, undefined_value, &.{queued});
}

//
// The microtask fake_next_tick queues: calls the callback with the arguments.
//
fn fake_tick_body(rt: *Runtime, native_call: *const define.NativeCall) runtime_state.Thrown!Value {
    const held = node_shared.state_of(native_call);
    const callback = try node_shared.state_get(rt, held, "callback");
    const arguments = try node_shared.state_get(rt, held, "arguments");
    return function.call(rt, callback, undefined_value, array_module.dense_elements_of(arguments));
}

//
// The body of a marker function standing in for a dependency value or a global class:
// gives undefined, since the tests check the function's identity, name and length.
//
fn marker_body(rt: *Runtime, call_value: *const define.NativeCall) runtime_state.Thrown!Value {
    const made = try node_shared.begin_construct(rt, call_value);
    return node_shared.finish_construct(made, undefined_value);
}

//
// Makes the recorded state the fakes write to, with empty call lists and the defaults
// the tests change as they need.
//
fn make_recorded(rt: *Runtime) Value {
    const recorded = node_shared.make_state(rt);
    node_shared.state_set(rt, recorded, "validatorCalls", node_shared.make_array(rt));
    node_shared.state_set(rt, recorded, "errorConstructions", node_shared.make_array(rt));
    node_shared.state_set(rt, recorded, "warnings", node_shared.make_array(rt));
    node_shared.state_set(rt, recorded, "warningThrows", value_module.false_value);
    node_shared.state_set(rt, recorded, "getterCalls", node_shared.make_array(rt));
    node_shared.state_set(rt, recorded, "isPromiseCount", number(0));
    node_shared.state_set(rt, recorded, "isPromiseOverride", undefined_value);
    node_shared.state_set(rt, recorded, "isPromiseThis", undefined_value);
    node_shared.state_set(rt, recorded, "deepResult", value_module.true_value);
    node_shared.state_set(rt, recorded, "partialResult", value_module.false_value);
    node_shared.state_set(rt, recorded, "controllerCount", number(0));
    node_shared.state_set(rt, recorded, "lastOneOfChoices", undefined_value);
    node_shared.state_set(rt, recorded, "lastSignalRecord", undefined_value);
    return recorded;
}

//
// Makes the module state holding the fakes the way evaluate_util holds its dependencies:
// the error constructors and validators, emitWarning, the types object, the comparisons
// functions and marker functions for debounce, throttle, MIMEType, MIMEParams, parseArgs
// and diff.
//
fn make_module_state(rt: *Runtime, recorded: Value) Value {
    const state = node_shared.make_state(rt);
    const error_names = [_][]const u8{
        "ERR_FALSY_VALUE_REJECTION", "ERR_INVALID_ARG_TYPE", "ERR_INVALID_ARG_VALUE",
        "ERR_OUT_OF_RANGE",
    };
    for (error_names) |name| {
        const held = node_shared.make_state(rt);
        node_shared.state_set(rt, held, "name", text(rt, name));
        node_shared.state_set(rt, held, "recorded", recorded);
        const made = node_shared.make_plain_function(rt, fake_error_constructor, name, 0, held);
        node_shared.state_set(rt, state, name, made);
    }
    node_shared.state_set(rt, state, "kValidateObjectAllowArray", number(2));
    const validator_names = [_][]const u8{
        "validateAbortSignal", "validateBoolean", "validateFunction",
        "validateInteger",     "validateNumber",  "validateObject",
        "validateOneOf",       "validateString",
    };
    for (validator_names) |name| {
        const held = node_shared.make_state(rt);
        node_shared.state_set(rt, held, "name", text(rt, name));
        node_shared.state_set(rt, held, "recorded", recorded);
        const made = node_shared.make_plain_function(rt, fake_validator, name, 2, held);
        node_shared.state_set(rt, state, name, made);
    }
    const emit_warning = node_shared.make_plain_function(
        rt,
        fake_emit_warning,
        "emitWarning",
        1,
        recorded,
    );
    node_shared.state_set(rt, state, "emitWarning", emit_warning);
    const types = object.create_plain_object(rt);
    const is_promise = node_shared.make_plain_function(
        rt,
        fake_is_promise,
        "isPromise",
        1,
        recorded,
    );
    node_shared.define_data(rt, types, "isPromise", is_promise, 7);
    node_shared.state_set(rt, state, "types", types);
    node_shared.state_set(rt, recorded, "types", types);
    const comparison_names = [_][]const u8{ "isDeepStrictEqual", "isPartialStrictEqual" };
    for (comparison_names) |name| {
        const held = node_shared.make_state(rt);
        node_shared.state_set(rt, held, "name", text(rt, name));
        node_shared.state_set(rt, held, "recorded", recorded);
        const made = node_shared.make_plain_function(rt, fake_comparison, name, 2, held);
        var state_name: []const u8 = "deepStrictEqual";
        if (std.mem.eql(u8, name, "isPartialStrictEqual")) {
            state_name = "isPartialStrictEqual";
        }
        node_shared.state_set(rt, state, state_name, made);
    }
    const marker_names = [_][]const u8{
        "debounce", "throttle", "MIMEType", "MIMEParams", "parseArgs", "diff",
    };
    for (marker_names) |name| {
        const made = node_shared.make_plain_function(rt, marker_body, name, 0, recorded);
        node_shared.state_set(rt, state, name, made);
        node_shared.state_set(rt, recorded, name, made);
    }
    return state;
}

//
// Makes the fixture a test runs against: the recorded state, the fake globals, the
// module state and the util default object create_util makes from it, in a state object
// under recorded, moduleState and util.
//
fn make_fixture(rt: *Runtime) !Value {
    const recorded = make_recorded(rt);
    install_globals(rt, recorded);
    const state = make_module_state(rt, recorded);
    const util = try node_util.create_util(rt, state);
    const fixture = node_shared.make_state(rt);
    node_shared.state_set(rt, fixture, "recorded", recorded);
    node_shared.state_set(rt, fixture, "moduleState", state);
    node_shared.state_set(rt, fixture, "util", util);
    return fixture;
}

//
// Returns the recorded state of a fixture.
//
fn recorded_of(rt: *Runtime, fixture: Value) !Value {
    return node_shared.state_get(rt, fixture, "recorded");
}

//
// Returns the util default object of a fixture.
//
fn util_of(rt: *Runtime, fixture: Value) !Value {
    return node_shared.state_get(rt, fixture, "util");
}

//
// Returns one util function of a fixture by name.
//
fn util_function(rt: *Runtime, fixture: Value, name: []const u8) !Value {
    const util = try util_of(rt, fixture);
    return property(rt, util, name);
}

//
// Returns the number the recorded state holds under `name`.
//
fn recorded_number(rt: *Runtime, recorded: Value, name: []const u8) !f64 {
    const value = try node_shared.state_get(rt, recorded, name);
    try testing.expect(value_module.is_number(value));
    return value_module.to_number_unchecked(value);
}

//
// Returns the validator calls the recorded state holds.
//
fn validator_calls(rt: *Runtime, recorded: Value) !Value {
    return node_shared.state_get(rt, recorded, "validatorCalls");
}

//
// Returns the warnings the recorded state holds.
//
fn warnings_of(rt: *Runtime, recorded: Value) !Value {
    return node_shared.state_get(rt, recorded, "warnings");
}

//
// Returns the record of error construction `index` the recorded state holds, with its
// name and arguments.
//
fn error_construction(rt: *Runtime, recorded: Value, index: u64) !Value {
    const constructions = try node_shared.state_get(rt, recorded, "errorConstructions");
    try testing.expect(index < array_module.length_of(constructions));
    return array_module.dense_elements_of(constructions)[@intCast(index)];
}

//
// Checks that error construction `index` was made with the constructor `name` and
// arguments whose text is `expected`, a value with no text checked by identity through
// the record the caller reads itself.
//
fn expect_error_construction(
    rt: *Runtime,
    recorded: Value,
    index: u64,
    name: []const u8,
    expected: []const []const u8,
) !void {
    const record = try error_construction(rt, recorded, index);
    try expect_text(rt, try node_shared.state_get(rt, record, "name"), name);
    const arguments = try node_shared.state_get(rt, record, "arguments");
    try testing.expectEqual(
        @as(u64, @intCast(expected.len)),
        array_module.length_of(arguments),
    );
    for (expected, 0..) |expected_text, position| {
        const argument_value = array_module.dense_elements_of(arguments)[position];
        const shown = try conversions.to_string(rt, argument_value);
        try expect_text(rt, shown, expected_text);
    }
}

//
// The work function a test hands to callbackify, promisify or deprecate: records each
// call's `this`, arguments and new.target in its state, throws the error the state
// holds when it is set to throw, calls the last argument as a callback with the
// callback arguments the state holds when it is set to, and otherwise gives the result
// the state holds, which may be a promise the test made.
//
fn work_body(rt: *Runtime, call_value: *const define.NativeCall) runtime_state.Thrown!Value {
    const made = try node_shared.begin_construct(rt, call_value);
    const held = node_shared.state_of(call_value);
    const calls = try node_shared.state_get(rt, held, "calls");
    const record = node_shared.make_state(rt);
    node_shared.state_set(rt, record, "this", call_value.this);
    const arguments = array_module.create_array_from(rt, call_value.arguments);
    node_shared.state_set(rt, record, "arguments", arguments);
    node_shared.state_set(rt, record, "newTarget", call_value.new_target);
    array_module.append(rt, calls, record);
    const should_throw = try node_shared.state_get(rt, held, "shouldThrow");
    if (should_throw == value_module.true_value) {
        const error_value = try node_shared.state_get(rt, held, "errorValue");
        return runtime_state.throw_value(rt, error_value);
    }
    const call_callback = try node_shared.state_get(rt, held, "callCallback");
    if (call_callback == value_module.true_value) {
        const callback_arguments = try node_shared.state_get(rt, held, "callbackArguments");
        const elements = array_module.dense_elements_of(callback_arguments);
        const callback = call_value.arguments[call_value.arguments.len - 1];
        const callback_result = try function.call(rt, callback, undefined_value, elements);
        node_shared.state_set(rt, held, "callbackResult", callback_result);
    }
    const result = try node_shared.state_get(rt, held, "result");
    return node_shared.finish_construct(made, result);
}

//
// Makes a work function named `name` with length `length` giving `result`, and returns
// its state object, holding the function under fn and its calls under calls.
//
fn make_work(rt: *Runtime, name: []const u8, length: u32, result: Value) Value {
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "calls", node_shared.make_array(rt));
    node_shared.state_set(rt, held, "result", result);
    node_shared.state_set(rt, held, "errorValue", undefined_value);
    node_shared.state_set(rt, held, "shouldThrow", value_module.false_value);
    node_shared.state_set(rt, held, "callCallback", value_module.false_value);
    node_shared.state_set(rt, held, "callbackArguments", node_shared.make_array(rt));
    node_shared.state_set(rt, held, "callbackResult", undefined_value);
    const made = node_shared.make_plain_function(rt, work_body, name, length, held);
    node_shared.state_set(rt, held, "fn", made);
    return held;
}

//
// Returns the work function of a work state.
//
fn work_function(rt: *Runtime, work: Value) !Value {
    return node_shared.state_get(rt, work, "fn");
}

//
// Returns how many times a work function has been called.
//
fn work_count(rt: *Runtime, work: Value) !u64 {
    const calls = try node_shared.state_get(rt, work, "calls");
    return array_module.length_of(calls);
}

//
// Returns the record of work call `index`.
//
fn work_call(rt: *Runtime, work: Value, index: u64) !Value {
    const calls = try node_shared.state_get(rt, work, "calls");
    return array_module.dense_elements_of(calls)[@intCast(index)];
}

//
// A getter a test defines on an object: records its name in the recorded state's
// getterCalls and gives the value its slot holds.
//
fn recording_getter(rt: *Runtime, call_value: *const define.NativeCall) runtime_state.Thrown!Value {
    const held = node_shared.state_of(call_value);
    const recorded = try node_shared.state_get(rt, held, "recorded");
    const calls = try node_shared.state_get(rt, recorded, "getterCalls");
    const name = try node_shared.state_get(rt, held, "name");
    array_module.append(rt, calls, name);
    node_shared.state_set(rt, held, "this", call_value.this);
    return node_shared.state_get(rt, held, "value");
}

//
// Defines `name` on `target` as an enumerable, configurable getter recording its read
// under `record_name` and giving `value`, and returns the getter's state object.
//
fn define_recording_getter(
    rt: *Runtime,
    target: Value,
    name: []const u8,
    record_name: []const u8,
    recorded: Value,
    value: Value,
) Value {
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "name", text(rt, record_name));
    node_shared.state_set(rt, held, "recorded", recorded);
    node_shared.state_set(rt, held, "value", value);
    node_shared.state_set(rt, held, "this", undefined_value);
    const getter = define.create_function(rt, recording_getter, define.key_of(rt, "get"), 0);
    define.slots_of(getter)[0] = held;
    object.define_accessor_with_attributes(
        rt,
        target,
        define.key_of(rt, name),
        getter,
        undefined_value,
        7,
    );
    return held;
}

//
// The custom inspect method a test defines on an object: records the depth, options and
// inspect function it was given in its state and gives the result the state holds.
//
fn custom_inspect_body(
    rt: *Runtime,
    call_value: *const define.NativeCall,
) runtime_state.Thrown!Value {
    const held = node_shared.state_of(call_value);
    node_shared.state_set(rt, held, "this", call_value.this);
    node_shared.state_set(rt, held, "depth", define.argument(call_value, 0));
    node_shared.state_set(rt, held, "options", define.argument(call_value, 1));
    node_shared.state_set(rt, held, "inspect", define.argument(call_value, 2));
    const count = try node_shared.state_get(rt, held, "count");
    const next = value_module.to_number_unchecked(count) + 1;
    node_shared.state_set(rt, held, "count", number(next));
    return node_shared.state_get(rt, held, "result");
}

//
// Makes an object with a custom inspect method giving `result`, and returns its state
// object, holding the object under target and the method's records.
//
fn make_custom_inspect(rt: *Runtime, fixture: Value, result: Value) !Value {
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "result", result);
    node_shared.state_set(rt, held, "count", number(0));
    node_shared.state_set(rt, held, "depth", undefined_value);
    node_shared.state_set(rt, held, "options", undefined_value);
    node_shared.state_set(rt, held, "inspect", undefined_value);
    const target = object.create_plain_object(rt);
    const inspect = try util_function(rt, fixture, "inspect");
    const custom_symbol = try property(rt, inspect, "custom");
    const method = node_shared.make_plain_function(
        rt,
        custom_inspect_body,
        "[nodejs.util.inspect.custom]",
        3,
        held,
    );
    const method_attributes = property_table.attribute.writable |
        property_table.attribute.configurable;
    object.define_property_with_attributes(rt, target, custom_symbol, method, method_attributes);
    node_shared.state_set(rt, held, "target", target);
    node_shared.state_set(rt, held, "method", method);
    return held;
}

test "the default object holds node's keys in order with the module's values" {
    //
    // The default object is a plain object with the keys util.js listed, in that order,
    // each writable, enumerable and configurable, debug the same function as debuglog,
    // the dependency values and the text coders from the globals by identity, and no
    // deprecated helper. Every function carries node's name and length and is
    // constructible with a prototype, except aborted, which is async.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const recorded = try recorded_of(rt, fixture);
    const util = try util_of(rt, fixture);
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    try testing.expectEqual(object_prototype, try object.get_prototype_of(rt, util));
    try expect_own_keys(rt, util, &.{
        "_errnoException",   "_exceptionWithHostPort",
        "callbackify",       "convertProcessSignalToExitCode",
        "debug",             "debuglog",
        "deprecate",         "format",         "styleText",
        "formatWithOptions", "getCallSites",   "getSystemErrorMap",
        "getSystemErrorName",                  "getSystemErrorMessage",
        "inherits",          "inspect",
        "isDeepStrictEqual", "isPartialDeepStrictEqual",
        "markPromiseAsHandled",                "promisify",
        "stripVTControlCharacters",            "transferableAbortSignal",
        "transferableAbortController",         "aborted",
        "types",             "parseEnv",       "parseArgs",
        "TextDecoder",       "TextEncoder",    "MIMEType",
        "MIMEParams",        "diff",           "debounce",
        "throttle",          "setTraceSigInt",
    });
    const state = try node_shared.state_get(rt, fixture, "moduleState");
    const names = [_][]const u8{
        "_errnoException", "_exceptionWithHostPort", "callbackify",
        "convertProcessSignalToExitCode", "debug", "debuglog", "deprecate",
        "format", "styleText",
        "formatWithOptions", "getCallSites", "getSystemErrorMap", "getSystemErrorName",
        "getSystemErrorMessage", "inherits", "inspect", "isDeepStrictEqual",
        "isPartialDeepStrictEqual", "markPromiseAsHandled", "promisify",
        "stripVTControlCharacters", "transferableAbortSignal",
        "transferableAbortController", "aborted", "types", "parseEnv", "parseArgs",
        "TextDecoder", "TextEncoder", "MIMEType", "MIMEParams", "diff",
        "debounce", "throttle", "setTraceSigInt",
    };
    for (names) |name| {
        const value = try property(rt, util, name);
        try testing.expectEqual(try node_shared.state_get(rt, state, name), value);
        try expect_data_descriptor(try descriptor_of(rt, util, name), value, true, true, true);
    }
    try testing.expectEqual(
        try property(rt, util, "debuglog"),
        try property(rt, util, "debug"),
    );
    const identity_names = [_][]const u8{
        "types", "parseArgs", "TextDecoder", "TextEncoder", "MIMEType",
        "MIMEParams", "diff", "debounce", "throttle",
    };
    for (identity_names) |name| {
        try testing.expectEqual(
            try node_shared.state_get(rt, recorded, name),
            try property(rt, util, name),
        );
    }
    const absent_names = [_][]const u8{
        "isArray", "_extend", "toUSVString",
    };
    for (absent_names) |name| {
        try testing.expect(!try object.has_property(rt, util, define.key_of(rt, name)));
    }
    const function_specs = [_]struct {
        name: []const u8,
        length: f64,
    }{
        .{ .name = "callbackify", .length = 1 },
        .{ .name = "debuglog", .length = 2 },
        .{ .name = "deprecate", .length = 3 },
        .{ .name = "format", .length = 0 },
        .{ .name = "styleText", .length = 3 },
        .{ .name = "formatWithOptions", .length = 1 },
        .{ .name = "inherits", .length = 2 },
        .{ .name = "inspect", .length = 2 },
        .{ .name = "isDeepStrictEqual", .length = 3 },
        .{ .name = "isPartialDeepStrictEqual", .length = 2 },
        .{ .name = "markPromiseAsHandled", .length = 1 },
        .{ .name = "promisify", .length = 1 },
        .{ .name = "stripVTControlCharacters", .length = 1 },
        .{ .name = "transferableAbortSignal", .length = 1 },
        .{ .name = "transferableAbortController", .length = 0 },
        .{ .name = "_errnoException", .length = 0 },
        .{ .name = "_exceptionWithHostPort", .length = 0 },
        .{ .name = "getCallSites", .length = 0 },
        .{ .name = "setTraceSigInt", .length = 1 },
        .{ .name = "convertProcessSignalToExitCode", .length = 1 },
        .{ .name = "getSystemErrorMap", .length = 0 },
        .{ .name = "getSystemErrorName", .length = 1 },
        .{ .name = "getSystemErrorMessage", .length = 1 },
        .{ .name = "parseEnv", .length = 1 },
    };
    for (function_specs) |spec| {
        const function_value = try property(rt, util, spec.name);
        try expect_function(rt, function_value, spec.name, spec.length, true, true);
        const prototype = try property(rt, function_value, "prototype");
        try testing.expectEqual(function_value, try property(rt, prototype, "constructor"));
        try expect_data_descriptor(
            try descriptor_of(rt, function_value, "prototype"),
            prototype,
            true,
            false,
            false,
        );
    }
    try expect_function(rt, try property(rt, util, "debug"), "debuglog", 2, true, true);
    const aborted = try property(rt, util, "aborted");
    try expect_function(rt, aborted, "aborted", 2, false, false);
    const async_prototype = runtime_state.intrinsic(rt, .async_function_prototype);
    try testing.expectEqual(async_prototype, try object.get_prototype_of(rt, aborted));
    const inspect = try property(rt, util, "inspect");
    try testing.expectEqual(inspect, rt.inspect_function);
    const custom_symbol = try property(rt, inspect, "custom");
    const registered = try test_runtime.call_value(rt, "Symbol.for", undefined_value, &.{
        text(rt, "nodejs.util.inspect.custom"),
    });
    try testing.expectEqual(registered, custom_symbol);
    try expect_data_descriptor(
        try descriptor_of(rt, inspect, "custom"),
        custom_symbol,
        true,
        true,
        true,
    );
    const promisify = try property(rt, util, "promisify");
    const promisify_symbol = try property(rt, promisify, "custom");
    const registered_promisify = try test_runtime.call_value(
        rt,
        "Symbol.for",
        undefined_value,
        &.{text(rt, "nodejs.util.promisify.custom")},
    );
    try testing.expectEqual(registered_promisify, promisify_symbol);
    try expect_data_descriptor(
        try descriptor_of(rt, promisify, "custom"),
        promisify_symbol,
        true,
        true,
        true,
    );
}

test "inspect.defaultOptions is the sealed defaults object" {
    //
    // The accessor is not enumerable and not configurable, with a getter named get and a
    // setter named set, neither constructible. The getter gives the one sealed object
    // with node's keys and values in order, each writable and enumerable and not
    // configurable. The setter validates its argument as an object, assigns held keys
    // onto the defaults and throws for a key the sealed object does not hold.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const recorded = try recorded_of(rt, fixture);
    const inspect = try util_function(rt, fixture, "inspect");
    const descriptor = try descriptor_of(rt, inspect, "defaultOptions");
    try expect_accessor_descriptor(rt, descriptor, "get", "set", false, false);
    const defaults = try property(rt, inspect, "defaultOptions");
    try testing.expectEqual(defaults, try property(rt, inspect, "defaultOptions"));
    try expect_own_keys(rt, defaults, &.{
        "showHidden",    "depth",        "colors",
        "customInspect", "showProxy",    "maxArrayLength",
        "maxStringLength",               "breakLength",
        "compact",       "sorted",       "getters",
        "numericSeparator",
    });
    try testing.expect(!try object.is_extensible(rt, defaults));
    const expected = [_]Field{
        .{ .name = "showHidden", .value = value_module.false_value },
        .{ .name = "depth", .value = number(2) },
        .{ .name = "colors", .value = value_module.false_value },
        .{ .name = "customInspect", .value = value_module.true_value },
        .{ .name = "showProxy", .value = value_module.false_value },
        .{ .name = "maxArrayLength", .value = number(100) },
        .{ .name = "maxStringLength", .value = number(10000) },
        .{ .name = "breakLength", .value = number(80) },
        .{ .name = "compact", .value = number(3) },
        .{ .name = "sorted", .value = value_module.false_value },
        .{ .name = "getters", .value = value_module.false_value },
        .{ .name = "numericSeparator", .value = value_module.false_value },
    };
    for (expected) |field| {
        try expect_data_descriptor(
            try descriptor_of(rt, defaults, field.name),
            field.value,
            true,
            true,
            false,
        );
    }
    const assigned = try call(rt, descriptor.setter, &.{
        make_object(rt, &.{.{ .name = "depth", .value = number(5) }}),
    });
    try testing.expectEqual(defaults, assigned);
    try testing.expectEqual(number(5), try property(rt, defaults, "depth"));
    try expect_text_list(rt, try validator_calls(rt, recorded), &.{"validateObject:options:0"});
    const outcome = test_runtime.outcome_of(rt, call(rt, descriptor.setter, &.{
        make_object(rt, &.{.{ .name = "unknownKey", .value = number(1) }}),
    }));
    try test_runtime.expect_thrown(rt, outcome, "TypeError");
    const array_outcome = test_runtime.outcome_of(rt, call(rt, descriptor.setter, &.{
        node_shared.make_array(rt),
    }));
    try test_runtime.expect_thrown(rt, array_outcome, "TypeError");
    const null_outcome = test_runtime.outcome_of(rt, call(rt, descriptor.setter, &.{
        value_module.null_value,
    }));
    try test_runtime.expect_thrown(rt, null_outcome, "TypeError");
    try testing.expectEqual(number(5), try property(rt, defaults, "depth"));
}

test "inspect gives node's text with the depth and options it is given" {
    //
    // The default depth shows two levels, the depth option and the legacy depth argument
    // change it, depth null shows every level, a boolean opts and the legacy colors
    // argument take their places, changed default options are taken, and the other
    // options keep their defaults in the runtime's inspect.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const inspect = try util_function(rt, fixture, "inspect");
    const nested = make_object(rt, &.{
        .{
            .name = "a",
            .value = make_object(rt, &.{
                .{
                    .name = "b",
                    .value = make_object(rt, &.{
                        .{
                            .name = "c",
                            .value = make_object(rt, &.{
                                .{ .name = "d", .value = number(1) },
                            }),
                        },
                    }),
                },
            }),
        },
    });
    try expect_text(rt, try call(rt, inspect, &.{nested}), "{ a: { b: { c: [Object] } } }");
    const depth_zero = make_object(rt, &.{.{ .name = "depth", .value = number(0) }});
    try expect_text(rt, try call(rt, inspect, &.{ nested, depth_zero }), "{ a: [Object] }");
    const depth_null = make_object(rt, &.{.{ .name = "depth", .value = value_module.null_value }});
    const full = "{\n  a: { b: { c: { d: 1 } } }\n}";
    try expect_text(rt, try call(rt, inspect, &.{ nested, depth_null }), full);
    const legacy = try call(rt, inspect, &.{ nested, value_module.false_value, number(1) });
    try expect_text(rt, legacy, "{ a: { b: [Object] } }");
    const legacy_colors = try call(rt, inspect, &.{
        nested,
        value_module.true_value,
        undefined_value,
        value_module.true_value,
    });
    try expect_text(rt, legacy_colors, "{ a: { b: { c: [Object] } } }");
    const list = array_module.create_array_from(rt, &.{
        number(1),
        text(rt, "two"),
        value_module.null_value,
    });
    try expect_text(rt, try call(rt, inspect, &.{list}), "[ 1, 'two', null ]");
    try expect_text(rt, try call(rt, inspect, &.{text(rt, "text")}), "'text'");
    const defaults = try property(rt, inspect, "defaultOptions");
    try object.set_property(rt, defaults, define.key_of(rt, "depth"), number(0));
    try expect_text(rt, try call(rt, inspect, &.{nested}), "{ a: [Object] }");
    try object.set_property(rt, defaults, define.key_of(rt, "depth"), number(2));
    const made = try function.construct(rt, inspect, &.{nested}, inspect);
    try testing.expect(value_module.is_object(made));
    try testing.expect(!value_module.is_string(made));
}

test "inspect calls a custom inspect method with depth, options and itself" {
    //
    // A custom inspect method is called on the value with the depth left, an options
    // object holding stylize and node's option names in order with the caller's other
    // keys after them, and util.inspect itself. customInspect false leaves the method
    // alone, a stylize option replaces the stylize function, and an opts value that is
    // no object with known keys is kept as userOptions for the method to see through
    // the options it is given only when it holds enumerable keys.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const inspect = try util_function(rt, fixture, "inspect");
    const custom = try make_custom_inspect(rt, fixture, text(rt, "custom text"));
    const target = try node_shared.state_get(rt, custom, "target");
    const options = make_object(rt, &.{
        .{ .name = "unit", .value = text(rt, "C") },
        .{ .name = "depth", .value = number(4) },
    });
    try expect_text(rt, try call(rt, inspect, &.{ target, options }), "custom text");
    try testing.expectEqual(target, try node_shared.state_get(rt, custom, "this"));
    try testing.expectEqual(number(4), try node_shared.state_get(rt, custom, "depth"));
    try testing.expectEqual(inspect, try node_shared.state_get(rt, custom, "inspect"));
    const given_options = try node_shared.state_get(rt, custom, "options");
    try expect_own_keys(rt, given_options, &.{
        "stylize",       "showHidden",   "depth",
        "colors",        "customInspect", "showProxy",
        "maxArrayLength",                "maxStringLength",
        "breakLength",   "compact",      "sorted",
        "getters",       "numericSeparator",
        "unit",
    });
    try expect_text(rt, try property(rt, given_options, "unit"), "C");
    try testing.expectEqual(number(4), try property(rt, given_options, "depth"));
    const stylize = try property(rt, given_options, "stylize");
    try expect_function(rt, stylize, "stylizeNoColor", 1, true, true);
    try expect_text(rt, try call(rt, stylize, &.{text(rt, "kept")}), "kept");
    const no_custom = make_object(rt, &.{
        .{ .name = "customInspect", .value = value_module.false_value },
    });
    try expect_text(rt, try call(rt, inspect, &.{ target, no_custom }), "{}");
    try testing.expectEqual(@as(f64, 1), try recorded_number(rt, custom, "count"));
    const own_stylize = try util_function(rt, fixture, "format");
    const stylize_options = make_object(rt, &.{
        .{ .name = "stylize", .value = own_stylize },
    });
    _ = try call(rt, inspect, &.{ target, stylize_options });
    const second_options = try node_shared.state_get(rt, custom, "options");
    try testing.expectEqual(own_stylize, try property(rt, second_options, "stylize"));
    const nested = make_object(rt, &.{.{ .name = "room", .value = target }});
    const depth_zero = make_object(rt, &.{.{ .name = "depth", .value = number(0) }});
    _ = try call(rt, inspect, &.{ nested, depth_zero });
    try testing.expectEqual(number(-1), try node_shared.state_get(rt, custom, "depth"));
    const defaults = try property(rt, inspect, "defaultOptions");
    try object.set_property(rt, defaults, define.key_of(rt, "customInspect"), undefined_value);
    _ = try call(rt, inspect, &.{target});
    const third_options = try node_shared.state_get(rt, custom, "options");
    try testing.expectEqual(
        undefined_value,
        try property(rt, third_options, "customInspect"),
    );
    try testing.expectEqual(@as(f64, 4), try recorded_number(rt, custom, "count"));
}

test "inspect.colors and inspect.styles hold node's entries and aliases" {
    //
    // colors is a null-prototype object with each color's code array in node's order and
    // the aliases as not enumerable, configurable accessors after them, reaching the
    // color they alias on the object they are called on. styles is a null-prototype
    // object with node's style names, the regexp style a function holding its colors.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const inspect = try util_function(rt, fixture, "inspect");
    const colors = try property(rt, inspect, "colors");
    try testing.expectEqual(value_module.null_value, try object.get_prototype_of(rt, colors));
    try expect_data_descriptor(
        try descriptor_of(rt, inspect, "colors"),
        colors,
        true,
        true,
        true,
    );
    const color_names = [_][]const u8{
        "reset", "bold", "dim", "italic", "underline", "blink", "inverse", "hidden",
        "strikethrough", "doubleunderline", "black", "red", "green", "yellow", "blue",
        "magenta", "cyan", "white", "bgBlack", "bgRed", "bgGreen", "bgYellow", "bgBlue",
        "bgMagenta", "bgCyan", "bgWhite", "framed", "overlined", "gray", "redBright",
        "greenBright", "yellowBright", "blueBright", "magentaBright", "cyanBright",
        "whiteBright", "bgGray", "bgRedBright", "bgGreenBright", "bgYellowBright",
        "bgBlueBright", "bgMagentaBright", "bgCyanBright", "bgWhiteBright",
    };
    const alias_names = [_][]const u8{
        "grey", "blackBright", "bgGrey", "bgBlackBright", "faint", "crossedout",
        "strikeThrough", "crossedOut", "conceal", "swapColors", "swapcolors",
        "doubleUnderline",
    };
    var expected_keys: std.ArrayList([]const u8) = .empty;
    defer expected_keys.deinit(testing.allocator);
    try expected_keys.appendSlice(testing.allocator, &color_names);
    try expected_keys.appendSlice(testing.allocator, &alias_names);
    try expect_own_keys(rt, colors, expected_keys.items);
    const red = try property(rt, colors, "red");
    try testing.expect(object.is_array(red));
    try testing.expectEqual(number(31), array_module.dense_elements_of(red)[0]);
    try testing.expectEqual(number(39), array_module.dense_elements_of(red)[1]);
    try expect_data_descriptor(try descriptor_of(rt, colors, "red"), red, true, true, true);
    const grey_descriptor = try descriptor_of(rt, colors, "grey");
    try expect_accessor_descriptor(rt, grey_descriptor, "get", "set", false, true);
    try testing.expectEqual(try property(rt, colors, "gray"), try property(rt, colors, "grey"));
    try testing.expectEqual(
        try property(rt, colors, "gray"),
        try property(rt, colors, "blackBright"),
    );
    const replacement = array_module.create_array_from(rt, &.{ number(90), number(39) });
    try object.set_property(rt, colors, define.key_of(rt, "grey"), replacement);
    try testing.expectEqual(replacement, try property(rt, colors, "gray"));
    const other = object.create_plain_object(rt);
    const other_gray = array_module.create_array_from(rt, &.{ number(1), number(2) });
    node_shared.define_data(rt, other, "gray", other_gray, 7);
    try testing.expectEqual(other_gray, try call_on(rt, grey_descriptor.getter, other, &.{}));
    _ = try call_on(rt, grey_descriptor.setter, other, &.{red});
    try testing.expectEqual(red, try property(rt, other, "gray"));
    const styles = try property(rt, inspect, "styles");
    try testing.expectEqual(value_module.null_value, try object.get_prototype_of(rt, styles));
    try expect_data_descriptor(
        try descriptor_of(rt, inspect, "styles"),
        styles,
        true,
        true,
        true,
    );
    try expect_own_keys(rt, styles, &.{
        "special", "number", "bigint", "boolean", "undefined", "null",
        "string", "symbol", "date", "regexp", "module",
    });
    const style_values = [_]Field{
        .{ .name = "special", .value = text(rt, "cyan") },
        .{ .name = "number", .value = text(rt, "yellow") },
        .{ .name = "bigint", .value = text(rt, "yellow") },
        .{ .name = "boolean", .value = text(rt, "yellow") },
        .{ .name = "undefined", .value = text(rt, "grey") },
        .{ .name = "null", .value = text(rt, "bold") },
        .{ .name = "string", .value = text(rt, "green") },
        .{ .name = "symbol", .value = text(rt, "green") },
        .{ .name = "date", .value = text(rt, "magenta") },
        .{ .name = "module", .value = text(rt, "underline") },
    };
    for (style_values) |field| {
        const value = try property(rt, styles, field.name);
        try testing.expect(string.equals(rt, value, field.value));
    }
    const regexp_style = try property(rt, styles, "regexp");
    try expect_function(rt, regexp_style, "highlightRegExp", 1, true, true);
    try expect_text(rt, try call(rt, regexp_style, &.{text(rt, "/a/")}), "/a/");
    const regexp_colors = try property(rt, regexp_style, "colors");
    try expect_text_list(rt, regexp_colors, &.{ "green", "red", "yellow", "cyan", "magenta" });
    try expect_data_descriptor(
        try descriptor_of(rt, regexp_style, "colors"),
        regexp_colors,
        true,
        true,
        true,
    );
}

test "format and formatWithOptions give node's formatted text" {
    //
    // format takes a first string's directives and the remaining values as console.log
    // does. formatWithOptions validates its options as an object an array counts as,
    // with the allow-array flag, and formats the rest with node's defaults, so a colors
    // option changes no text.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const recorded = try recorded_of(rt, fixture);
    const format = try util_function(rt, fixture, "format");
    const formatted = try call(rt, format, &.{
        text(rt, "%s is %d and %j %%"),
        text(rt, "Bob"),
        number(42.5),
        make_object(rt, &.{.{ .name = "a", .value = number(1) }}),
    });
    try expect_text(rt, formatted, "Bob is 42.5 and {\"a\":1} %");
    const leftover = try call(rt, format, &.{
        number(1),
        text(rt, "x"),
        make_object(rt, &.{
            .{
                .name = "y",
                .value = array_module.create_array_from(rt, &.{ number(1), number(2) }),
            },
        }),
    });
    try expect_text(rt, leftover, "1 x { y: [ 1, 2 ] }");
    try expect_text(rt, try call(rt, format, &.{}), "");
    const format_with_options = try util_function(rt, fixture, "formatWithOptions");
    const options = make_object(rt, &.{.{ .name = "colors", .value = value_module.true_value }});
    const with_options = try call(rt, format_with_options, &.{
        options,
        text(rt, "%s and %O"),
        text(rt, "text"),
        make_object(rt, &.{.{ .name = "a", .value = number(1) }}),
    });
    try expect_text(rt, with_options, "text and { a: 1 }");
    const array_options = array_module.create_array_from(rt, &.{options});
    try expect_text(
        rt,
        try call(rt, format_with_options, &.{ array_options, text(rt, "kept") }),
        "kept",
    );
    try expect_text_list(rt, try validator_calls(rt, recorded), &.{
        "validateObject:inspectOptions:2",
        "validateObject:inspectOptions:2",
    });
    const bad_options = [_]Value{
        value_module.null_value,
        undefined_value,
        number(1),
        text(rt, "options"),
        format,
    };
    for (bad_options) |bad| {
        const outcome = test_runtime.outcome_of(
            rt,
            call(rt, format_with_options, &.{ bad, text(rt, "x") }),
        );
        try test_runtime.expect_thrown(rt, outcome, "TypeError");
    }
}

test "stripVTControlCharacters removes VT sequences and validates its argument" {
    //
    // Text with no escape and no control sequence introducer is given unchanged, color
    // and link sequences and introducer sequences are removed, and a value that is no
    // string throws from validateString.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const recorded = try recorded_of(rt, fixture);
    const strip = try util_function(rt, fixture, "stripVTControlCharacters");
    try expect_text(rt, try call(rt, strip, &.{text(rt, "plain")}), "plain");
    const colored = text(rt, "\u{001b}[31mred\u{001b}[39m plain");
    try expect_text(rt, try call(rt, strip, &.{colored}), "red plain");
    const link = text(rt, "\u{001b}]8;;http://x\u{0007}link\u{001b}]8;;\u{0007}");
    try expect_text(rt, try call(rt, strip, &.{link}), "link");
    const introducer_text = string.string_from_utf16(rt, &.{
        0x009b, '3', '1', 'm', 'r', 'e', 'd', 0x009b, '3', '9', 'm',
    });
    const introducer = introducer_text;
    try expect_text(rt, try call(rt, strip, &.{introducer}), "red");
    const outcome = test_runtime.outcome_of(rt, call(rt, strip, &.{number(1)}));
    try test_runtime.expect_thrown(rt, outcome, "TypeError");
    const calls = try validator_calls(rt, recorded);
    const last_call = array_module.dense_elements_of(calls)[array_module.length_of(calls) - 1];
    try expect_text(rt, last_call, "validateString:str");
}

test "styleText checks formats and colors only with validateStream false" {
    //
    // With validateStream left at its default the text is given unchanged and every
    // format entry is still checked. With validateStream false one color, several
    // colors in order, none, hex colors and a closing sequence already in the text give
    // node's sequences, the bold closing sequence kept before its opening sequence is
    // put back.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const style_text = try util_function(rt, fixture, "styleText");
    const no_color = make_object(rt, &.{
        .{ .name = "validateStream", .value = value_module.false_value },
    });
    try expect_text(rt, try call(rt, style_text, &.{ text(rt, "red"), text(rt, "hi") }), "hi");
    const skipped_hex = try call(rt, style_text, &.{ text(rt, "#f00"), text(rt, "hi") });
    try expect_text(rt, skipped_hex, "hi");
    const red = try call(rt, style_text, &.{ text(rt, "red"), text(rt, "hi"), no_color });
    try expect_text(rt, red, "\u{001b}[31mhi\u{001b}[39m");
    const both = array_module.create_array_from(rt, &.{ text(rt, "red"), text(rt, "bold") });
    const colored = try call(rt, style_text, &.{ both, text(rt, "hi"), no_color });
    try expect_text(rt, colored, "\u{001b}[31m\u{001b}[1mhi\u{001b}[22m\u{001b}[39m");
    const none = try call(rt, style_text, &.{ text(rt, "none"), text(rt, "hi"), no_color });
    try expect_text(rt, none, "hi");
    const short_hex = try call(rt, style_text, &.{ text(rt, "#f00"), text(rt, "hi"), no_color });
    try expect_text(rt, short_hex, "\u{001b}[38;2;255;0;0mhi\u{001b}[39m");
    const long_hex = try call(rt, style_text, &.{
        text(rt, "#12ab34"),
        text(rt, "hi"),
        no_color,
    });
    try expect_text(rt, long_hex, "\u{001b}[38;2;18;171;52mhi\u{001b}[39m");
    const nested = text(rt, "a\u{001b}[39mb");
    const reopened = try call(rt, style_text, &.{ text(rt, "red"), nested, no_color });
    try expect_text(rt, reopened, "\u{001b}[31ma\u{001b}[31mb\u{001b}[39m");
    const bold_nested = text(rt, "a\u{001b}[22mb");
    const kept = try call(rt, style_text, &.{ text(rt, "bold"), bold_nested, no_color });
    try expect_text(rt, kept, "\u{001b}[1ma\u{001b}[22m\u{001b}[1mb\u{001b}[22m");
    const at_end = text(rt, "a\u{001b}[39m");
    const ended = try call(rt, style_text, &.{ text(rt, "red"), at_end, no_color });
    try expect_text(rt, ended, "\u{001b}[31ma\u{001b}[39m\u{001b}[39m");
    const alias = try call(rt, style_text, &.{ text(rt, "grey"), text(rt, "hi"), no_color });
    try expect_text(rt, alias, "\u{001b}[90mhi\u{001b}[39m");
}

test "styleText validates its arguments in node's order" {
    //
    // The validateStream option is read before text is validated, text before the
    // options object, and the options before validateStream is validated as a boolean.
    // An unknown format throws through validateOneOf with the color names, aliases
    // included, an invalid hex color throws ERR_INVALID_ARG_VALUE, and both throw with
    // coloring skipped as well.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const recorded = try recorded_of(rt, fixture);
    const style_text = try util_function(rt, fixture, "styleText");
    const options = object.create_plain_object(rt);
    _ = define_recording_getter(
        rt,
        options,
        "validateStream",
        "validateStream",
        recorded,
        value_module.false_value,
    );
    _ = try call(rt, style_text, &.{ text(rt, "red"), text(rt, "hi"), options });
    try expect_text_list(rt, try validator_calls(rt, recorded), &.{
        "validateString:text",
        "validateObject:options:0",
        "validateBoolean:options.validateStream",
    });
    const getter_calls = try node_shared.state_get(rt, recorded, "getterCalls");
    try expect_text_list(rt, getter_calls, &.{"validateStream"});
    const bad_calls = [_][]const Value{
        &.{ text(rt, "red"), number(1) },
        &.{ text(rt, "red"), text(rt, "hi"), value_module.null_value },
        &.{ text(rt, "red"), text(rt, "hi"), node_shared.make_array(rt) },
        &.{
            text(rt, "red"),
            text(rt, "hi"),
            make_object(rt, &.{.{ .name = "validateStream", .value = number(1) }}),
        },
        &.{ text(rt, "unknownColor"), text(rt, "hi") },
        &.{ number(1), text(rt, "hi") },
        &.{ text(rt, "#12"), text(rt, "hi") },
        &.{ text(rt, "#12345g"), text(rt, "hi") },
        &.{ text(rt, ""), text(rt, "hi") },
    };
    for (bad_calls) |arguments| {
        const outcome = test_runtime.outcome_of(rt, call(rt, style_text, arguments));
        try test_runtime.expect_thrown(rt, outcome, "TypeError");
    }
    const choices = try node_shared.state_get(rt, recorded, "lastOneOfChoices");
    const inspect = try util_function(rt, fixture, "inspect");
    const colors = try property(rt, inspect, "colors");
    const names = try test_runtime.call_value(rt, "Object.getOwnPropertyNames", undefined_value, &.{
        colors,
    });
    try testing.expectEqual(array_module.length_of(names), array_module.length_of(choices));
    for (array_module.dense_elements_of(names), 0..) |name, index| {
        const choice = array_module.dense_elements_of(choices)[index];
        try testing.expect(string.equals(rt, name, choice));
    }
    try expect_error_construction(rt, recorded, 0, "ERR_INVALID_ARG_VALUE", &.{
        "format",
        "#12",
        "must be a valid hex color (#RGB or #RRGGBB)",
    });
    try expect_error_construction(rt, recorded, 1, "ERR_INVALID_ARG_VALUE", &.{
        "format",
        "#12345g",
        "must be a valid hex color (#RGB or #RRGGBB)",
    });
}

test "inherits links a constructor to its super constructor" {
    //
    // super_ is defined on ctor writable and configurable and not enumerable, holding
    // superCtor, and ctor.prototype's prototype becomes superCtor.prototype, read again
    // for the setting. Null or undefined constructors and a superCtor with no prototype
    // throw ERR_INVALID_ARG_TYPE with node's arguments.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const recorded = try recorded_of(rt, fixture);
    const inherits = try util_function(rt, fixture, "inherits");
    const animal = make_work(rt, "Animal", 0, undefined_value);
    const dog = make_work(rt, "Dog", 0, undefined_value);
    const animal_function = try work_function(rt, animal);
    const dog_function = try work_function(rt, dog);
    const animal_prototype = try property(rt, animal_function, "prototype");
    node_shared.define_data(rt, animal_prototype, "speak", text(rt, "..."), 7);
    try testing.expectEqual(
        undefined_value,
        try call(rt, inherits, &.{ dog_function, animal_function }),
    );
    try expect_data_descriptor(
        try descriptor_of(rt, dog_function, "super_"),
        animal_function,
        true,
        false,
        true,
    );
    const dog_prototype = try property(rt, dog_function, "prototype");
    try testing.expectEqual(animal_prototype, try object.get_prototype_of(rt, dog_prototype));
    const instance = try function.construct(rt, dog_function, &.{}, dog_function);
    try expect_text(rt, try property(rt, instance, "speak"), "...");
    const bad_calls = [_][]const Value{
        &.{ value_module.null_value, animal_function },
        &.{ undefined_value, animal_function },
        &.{ dog_function, value_module.null_value },
        &.{ dog_function, undefined_value },
        &.{ dog_function, object.create_plain_object(rt) },
        &.{ dog_function, number(5) },
    };
    for (bad_calls) |arguments| {
        const outcome = test_runtime.outcome_of(rt, call(rt, inherits, arguments));
        switch (outcome) {
            .value => return error.TestExpectedThrow,
            .thrown => |thrown| {
                try expect_text(rt, try property(rt, thrown, "code"), "ERR_INVALID_ARG_TYPE");
            },
        }
    }
    try expect_error_construction(rt, recorded, 0, "ERR_INVALID_ARG_TYPE", &.{
        "ctor",
        "Function",
        "null",
    });
    try expect_error_construction(rt, recorded, 2, "ERR_INVALID_ARG_TYPE", &.{
        "superCtor",
        "Function",
        "null",
    });
    try expect_error_construction(rt, recorded, 4, "ERR_INVALID_ARG_TYPE", &.{
        "superCtor.prototype",
        "Object",
        "undefined",
    });
    const primitive_outcome = test_runtime.outcome_of(
        rt,
        call(rt, inherits, &.{ number(5), animal_function }),
    );
    try test_runtime.expect_thrown(rt, primitive_outcome, "TypeError");
}

test "callbackify copies descriptors with a longer length and name" {
    //
    // The callbackified function holds original's own properties, its length one more
    // and its name with the Callbackified ending, each descriptor with the attributes
    // original held. Original is validated, and an original with no length descriptor
    // throws when the descriptors are adjusted.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const recorded = try recorded_of(rt, fixture);
    const callbackify = try util_function(rt, fixture, "callbackify");
    const work = make_work(rt, "later", 2, undefined_value);
    const original = try work_function(rt, work);
    const custom_value = text(rt, "kept");
    node_shared.define_data(rt, original, "custom", custom_value, 7);
    const callbackified = try call(rt, callbackify, &.{original});
    try expect_function(rt, callbackified, "laterCallbackified", 3, true, true);
    try expect_text(rt, try property(rt, callbackified, "custom"), "kept");
    try expect_data_descriptor(
        try descriptor_of(rt, callbackified, "custom"),
        custom_value,
        true,
        true,
        true,
    );
    try testing.expectEqual(
        try property(rt, original, "prototype"),
        try property(rt, callbackified, "prototype"),
    );
    try expect_text_list(rt, try validator_calls(rt, recorded), &.{
        "validateFunction:original",
    });
    const outcome = test_runtime.outcome_of(rt, call(rt, callbackify, &.{number(1)}));
    try test_runtime.expect_thrown(rt, outcome, "TypeError");
    const bare = make_work(rt, "bare", 1, undefined_value);
    const bare_function = try work_function(rt, bare);
    _ = try object.delete(rt, bare_function, define.key_of(rt, "length"));
    const bare_outcome = test_runtime.outcome_of(rt, call(rt, callbackify, &.{bare_function}));
    try test_runtime.expect_thrown(rt, bare_outcome, "TypeError");
}

test "a callbackified function calls back on process.nextTick with the result" {
    //
    // Original is called with the remaining arguments and the call's `this`, the
    // callback is bound to that `this` and is not called until the ticks run, and then it
    // is called with null and the result. A rejection calls it with the reason,
    // and a falsy rejection with an ERR_FALSY_VALUE_REJECTION holding the reason.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const callbackify = try util_function(rt, fixture, "callbackify");
    const fulfilled = promise.create_intrinsic_promise(rt);
    promise.resolve_promise(rt, fulfilled, number(42));
    const work = make_work(rt, "later", 1, fulfilled);
    const callbackified = try call(rt, callbackify, &.{try work_function(rt, work)});
    const callback_work = make_work(rt, "callback", 2, text(rt, "callback result"));
    const callback = try work_function(rt, callback_work);
    const this_value = object.create_plain_object(rt);
    try testing.expectEqual(
        undefined_value,
        try call_on(rt, callbackified, this_value, &.{ number(21), callback }),
    );
    try testing.expectEqual(@as(u64, 1), try work_count(rt, work));
    const work_record = try work_call(rt, work, 0);
    try testing.expectEqual(this_value, try node_shared.state_get(rt, work_record, "this"));
    const work_arguments = try node_shared.state_get(rt, work_record, "arguments");
    try testing.expectEqual(@as(u64, 1), array_module.length_of(work_arguments));
    try testing.expectEqual(number(21), array_module.dense_elements_of(work_arguments)[0]);
    try testing.expectEqual(@as(u64, 0), try work_count(rt, callback_work));
    try run_jobs(rt);
    try testing.expectEqual(@as(u64, 1), try work_count(rt, callback_work));
    const callback_record = try work_call(rt, callback_work, 0);
    try testing.expectEqual(this_value, try node_shared.state_get(rt, callback_record, "this"));
    const callback_arguments = try node_shared.state_get(rt, callback_record, "arguments");
    try testing.expectEqual(
        value_module.null_value,
        array_module.dense_elements_of(callback_arguments)[0],
    );
    try testing.expectEqual(number(42), array_module.dense_elements_of(callback_arguments)[1]);
    const reason = object.create_plain_object(rt);
    const rejected = promise.create_intrinsic_promise(rt);
    promise.reject_promise(rt, rejected, reason);
    const failing = make_work(rt, "failing", 0, rejected);
    const failing_callbackified = try call(rt, callbackify, &.{try work_function(rt, failing)});
    _ = try call(rt, failing_callbackified, &.{callback});
    try run_jobs(rt);
    try testing.expectEqual(@as(u64, 2), try work_count(rt, callback_work));
    const second_record = try work_call(rt, callback_work, 1);
    const second_arguments = try node_shared.state_get(rt, second_record, "arguments");
    try testing.expectEqual(reason, array_module.dense_elements_of(second_arguments)[0]);
    const falsy = promise.create_intrinsic_promise(rt);
    promise.reject_promise(rt, falsy, value_module.null_value);
    const falsy_work = make_work(rt, "falsy", 0, falsy);
    const falsy_callbackified = try call(rt, callbackify, &.{try work_function(rt, falsy_work)});
    _ = try call(rt, falsy_callbackified, &.{callback});
    try run_jobs(rt);
    const third_record = try work_call(rt, callback_work, 2);
    const third_arguments = try node_shared.state_get(rt, third_record, "arguments");
    const falsy_error = array_module.dense_elements_of(third_arguments)[0];
    try expect_text(rt, try property(rt, falsy_error, "code"), "ERR_FALSY_VALUE_REJECTION");
    try testing.expectEqual(value_module.null_value, try property(rt, falsy_error, "reason"));
    const recorded = try recorded_of(rt, fixture);
    try expect_error_construction(rt, recorded, 0, "ERR_FALSY_VALUE_REJECTION", &.{});
}

test "a callbackified function validates its callback and needs a thenable" {
    //
    // No last argument and a last argument that is no function throw from
    // validateFunction, and an original giving a value with no then throws when then is
    // read from it, before any callback.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const recorded = try recorded_of(rt, fixture);
    const callbackify = try util_function(rt, fixture, "callbackify");
    const work = make_work(rt, "later", 1, number(1));
    const callbackified = try call(rt, callbackify, &.{try work_function(rt, work)});
    const empty_outcome = test_runtime.outcome_of(rt, call(rt, callbackified, &.{}));
    try test_runtime.expect_thrown(rt, empty_outcome, "TypeError");
    const bad_outcome = test_runtime.outcome_of(
        rt,
        call(rt, callbackified, &.{number(1)}),
    );
    try test_runtime.expect_thrown(rt, bad_outcome, "TypeError");
    const callback_work = make_work(rt, "callback", 1, undefined_value);
    const callback = try work_function(rt, callback_work);
    const then_outcome = test_runtime.outcome_of(rt, call(rt, callbackified, &.{callback}));
    try test_runtime.expect_thrown(rt, then_outcome, "TypeError");
    try testing.expectEqual(@as(u64, 0), try work_count(rt, callback_work));
    const calls = try validator_calls(rt, recorded);
    try expect_text_list(rt, calls, &.{
        "validateFunction:original",
        "validateFunction:last argument",
        "validateFunction:last argument",
        "validateFunction:last argument",
    });
}

test "promisify copies descriptors, prototype and the custom symbol" {
    //
    // The promisified function is named fn before original's descriptors give it
    // original's name and length and custom properties, its prototype is original's
    // prototype, and the custom symbol holds the function itself, not enumerable, not
    // writable and configurable. Original is validated.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const recorded = try recorded_of(rt, fixture);
    const promisify = try util_function(rt, fixture, "promisify");
    const work = make_work(rt, "later", 2, undefined_value);
    const original = try work_function(rt, work);
    node_shared.define_data(rt, original, "custom", text(rt, "kept"), 7);
    const parent = object.create_plain_object(rt);
    _ = try object.set_prototype_of(rt, original, parent);
    const promisified = try call(rt, promisify, &.{original});
    try expect_function(rt, promisified, "later", 2, true, true);
    try expect_text(rt, try property(rt, promisified, "custom"), "kept");
    try testing.expectEqual(parent, try object.get_prototype_of(rt, promisified));
    try testing.expectEqual(
        try property(rt, original, "prototype"),
        try property(rt, promisified, "prototype"),
    );
    const custom_symbol = try property(rt, promisify, "custom");
    try testing.expectEqual(promisified, try object.get_property(rt, promisified, custom_symbol));
    var descriptor: object.PropertyDescriptor = .{};
    const found = try object.get_own_property(rt, promisified, custom_symbol, &descriptor);
    try testing.expect(found);
    try expect_data_descriptor(descriptor, promisified, false, false, true);
    try expect_text_list(rt, try validator_calls(rt, recorded), &.{
        "validateFunction:original",
    });
    const outcome = test_runtime.outcome_of(rt, call(rt, promisify, &.{number(1)}));
    try test_runtime.expect_thrown(rt, outcome, "TypeError");
}

test "a promisified function resolves and rejects through its callback" {
    //
    // Original is called with the arguments, the callback added, and the call's `this`.
    // A callback with null and a value resolves with the value, a callback with an error
    // rejects with it, a synchronous throw rejects, and several values resolve with the
    // first when no argument names were given.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const promisify = try util_function(rt, fixture, "promisify");
    const work = make_work(rt, "later", 2, undefined_value);
    node_shared.state_set(rt, work, "callCallback", value_module.true_value);
    const callback_arguments = array_module.create_array_from(rt, &.{
        value_module.null_value,
        number(42),
    });
    node_shared.state_set(rt, work, "callbackArguments", callback_arguments);
    const promisified = try call(rt, promisify, &.{try work_function(rt, work)});
    const this_value = object.create_plain_object(rt);
    const given = try call_on(rt, promisified, this_value, &.{number(21)});
    try expect_fulfilled(given, number(42));
    const record = try work_call(rt, work, 0);
    try testing.expectEqual(this_value, try node_shared.state_get(rt, record, "this"));
    const arguments = try node_shared.state_get(rt, record, "arguments");
    try testing.expectEqual(@as(u64, 2), array_module.length_of(arguments));
    try testing.expectEqual(number(21), array_module.dense_elements_of(arguments)[0]);
    const callback = array_module.dense_elements_of(arguments)[1];
    try expect_function(rt, callback, "", 1, false, false);
    const failure = object.create_plain_object(rt);
    const failing_arguments = array_module.create_array_from(rt, &.{failure});
    node_shared.state_set(rt, work, "callbackArguments", failing_arguments);
    const rejected = try call(rt, promisified, &.{});
    try testing.expectEqual(failure, try expect_rejected(rejected));
    node_shared.state_set(rt, work, "callCallback", value_module.false_value);
    node_shared.state_set(rt, work, "shouldThrow", value_module.true_value);
    node_shared.state_set(rt, work, "errorValue", failure);
    const thrown = try call(rt, promisified, &.{});
    try testing.expectEqual(failure, try expect_rejected(thrown));
    node_shared.state_set(rt, work, "shouldThrow", value_module.false_value);
    node_shared.state_set(rt, work, "callCallback", value_module.true_value);
    const several = array_module.create_array_from(rt, &.{
        value_module.null_value,
        number(1),
        number(2),
    });
    node_shared.state_set(rt, work, "callbackArguments", several);
    const first = try call(rt, promisified, &.{});
    try expect_fulfilled(first, number(1));
    const recorded = try recorded_of(rt, fixture);
    try testing.expectEqual(@as(f64, 3), try recorded_number(rt, recorded, "isPromiseCount"));
    const types = try node_shared.state_get(rt, recorded, "types");
    try testing.expectEqual(types, try node_shared.state_get(rt, recorded, "isPromiseThis"));
    try expect_text_list(rt, try warnings_of(rt, recorded), &.{});
}

test "a promisified function resolves named values under their names" {
    //
    // With argument names held under the module's symbol, several callback values
    // resolve with an object holding them under the names in order, a name past the
    // values holding undefined, and one value still resolves as itself.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const promisify = try util_function(rt, fixture, "promisify");
    const state = try node_shared.state_get(rt, fixture, "moduleState");
    const names_symbol = try node_shared.state_get(rt, state, "kCustomPromisifyArgsSymbol");
    const work = make_work(rt, "later", 1, undefined_value);
    const original = try work_function(rt, work);
    const names = array_module.create_array_from(rt, &.{
        text(rt, "first"),
        text(rt, "second"),
        text(rt, "third"),
    });
    try object.set_property(rt, original, names_symbol, names);
    node_shared.state_set(rt, work, "callCallback", value_module.true_value);
    const callback_arguments = array_module.create_array_from(rt, &.{
        value_module.null_value,
        number(1),
        number(2),
    });
    node_shared.state_set(rt, work, "callbackArguments", callback_arguments);
    const promisified = try call(rt, promisify, &.{original});
    const given = try call(rt, promisified, &.{});
    try testing.expect(promise.is_promise(given));
    const resolved = promise.promise_of(given).result;
    try expect_own_keys(rt, resolved, &.{ "first", "second", "third" });
    try testing.expectEqual(number(1), try property(rt, resolved, "first"));
    try testing.expectEqual(number(2), try property(rt, resolved, "second"));
    try testing.expectEqual(undefined_value, try property(rt, resolved, "third"));
    const one_value = array_module.create_array_from(rt, &.{
        value_module.null_value,
        number(9),
    });
    node_shared.state_set(rt, work, "callbackArguments", one_value);
    try expect_fulfilled(try call(rt, promisified, &.{}), number(9));
}

test "promisify gives a custom promisified form and warns on a promise result" {
    //
    // A truthy custom form is read twice, validated and given with the custom symbol
    // defined on it. A falsy custom value is copied as a descriptor instead. An
    // original giving a promise warns with DEP0174 and still resolves through its
    // callback, and a warning that throws rejects the promise.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const recorded = try recorded_of(rt, fixture);
    const promisify = try util_function(rt, fixture, "promisify");
    const custom_symbol = try property(rt, promisify, "custom");
    const work = make_work(rt, "custom", 0, undefined_value);
    const original = try work_function(rt, work);
    const custom_work = make_work(rt, "customForm", 0, text(rt, "custom result"));
    const custom_function = try work_function(rt, custom_work);
    const getter_held = node_shared.make_state(rt);
    node_shared.state_set(rt, getter_held, "name", text(rt, "custom"));
    node_shared.state_set(rt, getter_held, "recorded", recorded);
    node_shared.state_set(rt, getter_held, "value", custom_function);
    const getter = define.create_function(rt, recording_getter, define.key_of(rt, "get"), 0);
    define.slots_of(getter)[0] = getter_held;
    object.define_accessor_with_attributes(rt, original, custom_symbol, getter, undefined_value, 7);
    const given = try call(rt, promisify, &.{original});
    try testing.expectEqual(custom_function, given);
    const getter_calls = try node_shared.state_get(rt, recorded, "getterCalls");
    try expect_text_list(rt, getter_calls, &.{ "custom", "custom" });
    try testing.expectEqual(
        custom_function,
        try object.get_property(rt, custom_function, custom_symbol),
    );
    const bad_work = make_work(rt, "bad", 0, undefined_value);
    const bad_original = try work_function(rt, bad_work);
    try object.set_property(rt, bad_original, custom_symbol, number(1));
    const bad_outcome = test_runtime.outcome_of(rt, call(rt, promisify, &.{bad_original}));
    try test_runtime.expect_thrown(rt, bad_outcome, "TypeError");
    const falsy_work = make_work(rt, "falsy", 0, undefined_value);
    const falsy_original = try work_function(rt, falsy_work);
    try object.set_property(rt, falsy_original, custom_symbol, value_module.false_value);
    const falsy_promisified = try call(rt, promisify, &.{falsy_original});
    try testing.expectEqual(
        value_module.false_value,
        try object.get_property(rt, falsy_promisified, custom_symbol),
    );
    const promise_result = promise.create_intrinsic_promise(rt);
    const warning_work = make_work(rt, "warning", 1, promise_result);
    node_shared.state_set(rt, warning_work, "callCallback", value_module.true_value);
    const callback_arguments = array_module.create_array_from(rt, &.{
        value_module.null_value,
        number(3),
    });
    node_shared.state_set(rt, warning_work, "callbackArguments", callback_arguments);
    const warning_promisified = try call(rt, promisify, &.{try work_function(rt, warning_work)});
    try expect_fulfilled(try call(rt, warning_promisified, &.{}), number(3));
    try expect_text_list(rt, try warnings_of(rt, recorded), &.{
        "3|Calling promisify on a function that returns a Promise is likely a mistake." ++
            "|DeprecationWarning|DEP0174",
    });
    node_shared.state_set(rt, warning_work, "callCallback", value_module.false_value);
    node_shared.state_set(rt, recorded, "warningThrows", value_module.true_value);
    const rejected = try call(rt, warning_promisified, &.{});
    const reason = try expect_rejected(rejected);
    try expect_text(rt, try property(rt, reason, "code"), "ERR_TEST_WARNING");
}

test "deprecate warns once and points the deprecated function at fn" {
    //
    // The deprecated function warns on its first call only, as a DeprecationWarning with
    // the code, calls fn with the call's `this` and arguments and gives its result. Its
    // prototype is fn, its prototype property is fn.prototype and its length is fn's.
    // A second deprecated function with the same code does not warn, and one with no
    // code warns with two warning arguments.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const recorded = try recorded_of(rt, fixture);
    const deprecate = try util_function(rt, fixture, "deprecate");
    const work = make_work(rt, "old", 2, text(rt, "result"));
    const fn_value = try work_function(rt, work);
    const deprecated = try call(rt, deprecate, &.{
        fn_value,
        text(rt, "old is deprecated"),
        text(rt, "DEP0001"),
    });
    try expect_function(rt, deprecated, "deprecated", 2, true, true);
    try testing.expectEqual(fn_value, try object.get_prototype_of(rt, deprecated));
    try testing.expectEqual(
        try property(rt, fn_value, "prototype"),
        try property(rt, deprecated, "prototype"),
    );
    const this_value = object.create_plain_object(rt);
    const first = try call_on(rt, deprecated, this_value, &.{ number(1), number(2) });
    try expect_text(rt, first, "result");
    _ = try call(rt, deprecated, &.{});
    try testing.expectEqual(@as(u64, 2), try work_count(rt, work));
    const record = try work_call(rt, work, 0);
    try testing.expectEqual(this_value, try node_shared.state_get(rt, record, "this"));
    try expect_text_list(rt, try warnings_of(rt, recorded), &.{
        "3|old is deprecated|DeprecationWarning|DEP0001",
    });
    const second = try call(rt, deprecate, &.{
        fn_value,
        text(rt, "old is deprecated"),
        text(rt, "DEP0001"),
    });
    _ = try call(rt, second, &.{});
    try expect_text_list(rt, try warnings_of(rt, recorded), &.{
        "3|old is deprecated|DeprecationWarning|DEP0001",
    });
    const no_code = try call(rt, deprecate, &.{ fn_value, text(rt, "no code here") });
    _ = try call(rt, no_code, &.{});
    _ = try call(rt, no_code, &.{});
    try expect_text_list(rt, try warnings_of(rt, recorded), &.{
        "3|old is deprecated|DeprecationWarning|DEP0001",
        "2|no code here|DeprecationWarning",
    });
}

test "deprecate without modifyPrototype and with new" {
    //
    // With modifyPrototype false the deprecated function keeps its own prototype object,
    // Function.prototype as its prototype and length 0. Constructing a deprecated
    // function constructs fn with the new.target and gives fn's result. The options are
    // destructured before code is validated, a null options throws, and a code that is
    // no string throws from validateString.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const recorded = try recorded_of(rt, fixture);
    const deprecate = try util_function(rt, fixture, "deprecate");
    const made_object = object.create_plain_object(rt);
    const work = make_work(rt, "old", 2, made_object);
    const fn_value = try work_function(rt, work);
    const options = make_object(rt, &.{
        .{ .name = "modifyPrototype", .value = value_module.false_value },
    });
    const deprecated = try call(rt, deprecate, &.{
        fn_value,
        text(rt, "message"),
        undefined_value,
        options,
    });
    try expect_function(rt, deprecated, "deprecated", 0, true, true);
    const function_prototype = runtime_state.intrinsic(rt, .function_prototype);
    try testing.expectEqual(function_prototype, try object.get_prototype_of(rt, deprecated));
    try testing.expect(
        try property(rt, deprecated, "prototype") != try property(rt, fn_value, "prototype"),
    );
    const constructed = try function.construct(rt, deprecated, &.{number(1)}, deprecated);
    try testing.expectEqual(made_object, constructed);
    const record = try work_call(rt, work, 0);
    try testing.expectEqual(deprecated, try node_shared.state_get(rt, record, "newTarget"));
    const getter_options = object.create_plain_object(rt);
    _ = define_recording_getter(
        rt,
        getter_options,
        "modifyPrototype",
        "modifyPrototype",
        recorded,
        value_module.true_value,
    );
    const bad_code = test_runtime.outcome_of(rt, call(rt, deprecate, &.{
        fn_value,
        text(rt, "message"),
        number(1),
        getter_options,
    }));
    try test_runtime.expect_thrown(rt, bad_code, "TypeError");
    const getter_calls = try node_shared.state_get(rt, recorded, "getterCalls");
    try expect_text_list(rt, getter_calls, &.{"modifyPrototype"});
    try expect_text_list(rt, try validator_calls(rt, recorded), &.{"validateString:code"});
    const null_options = test_runtime.outcome_of(rt, call(rt, deprecate, &.{
        fn_value,
        text(rt, "message"),
        number(1),
        value_module.null_value,
    }));
    try test_runtime.expect_thrown(rt, null_options, "TypeError");
    try expect_text_list(rt, try validator_calls(rt, recorded), &.{"validateString:code"});
}

test "a deprecation warning that throws still marks the code as warned" {
    //
    // When emitWarning throws, fn is not called for that call, the next call does not
    // warn and calls fn, and another deprecated function with the same code does not
    // warn either, since the code was added before the warning was emitted.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const recorded = try recorded_of(rt, fixture);
    const deprecate = try util_function(rt, fixture, "deprecate");
    const work = make_work(rt, "old", 0, text(rt, "result"));
    const fn_value = try work_function(rt, work);
    const deprecated = try call(rt, deprecate, &.{
        fn_value,
        text(rt, "message"),
        text(rt, "DEP0002"),
    });
    node_shared.state_set(rt, recorded, "warningThrows", value_module.true_value);
    const outcome = test_runtime.outcome_of(rt, call(rt, deprecated, &.{}));
    switch (outcome) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| {
            try expect_text(rt, try property(rt, thrown, "code"), "ERR_TEST_WARNING");
        },
    }
    try testing.expectEqual(@as(u64, 0), try work_count(rt, work));
    node_shared.state_set(rt, recorded, "warningThrows", value_module.false_value);
    try expect_text(rt, try call(rt, deprecated, &.{}), "result");
    const second = try call(rt, deprecate, &.{
        fn_value,
        text(rt, "message"),
        text(rt, "DEP0002"),
    });
    _ = try call(rt, second, &.{});
    try expect_text_list(rt, try warnings_of(rt, recorded), &.{
        "3|message|DeprecationWarning|DEP0002",
    });
}

test "debuglog gives a logger that is not enabled when NODE_DEBUG is not set" {
    //
    // debug is debuglog itself. Each call gives a logger arrow function of length 0 that
    // gives undefined, with enabled an enumerable, configurable accessor whose getter
    // gives false and which has no setter. The arguments are not validated until the
    // section is upper-cased.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const state = try node_shared.state_get(rt, fixture, "moduleState");
    try node_util.initialize_debug_env(rt, state, null);
    const debuglog = try util_function(rt, fixture, "debuglog");
    const debug = try util_function(rt, fixture, "debug");
    try testing.expectEqual(debuglog, debug);
    const logger = try call(rt, debuglog, &.{ text(rt, "section"), number(1) });
    try expect_function(rt, logger, "logger", 0, false, false);
    try testing.expectEqual(undefined_value, try call(rt, logger, &.{text(rt, "never shown")}));
    const descriptor = try descriptor_of(rt, logger, "enabled");
    try expect_accessor_descriptor(rt, descriptor, "get", "", true, true);
    try testing.expectEqual(value_module.false_value, try property(rt, logger, "enabled"));
    const second = try call(rt, debug, &.{});
    try testing.expect(second != logger);
    const outcome = test_runtime.outcome_of(rt, object.get_property(rt, second, define.key_of(rt, "enabled")));
    try test_runtime.expect_thrown(rt, outcome, "TypeError");
    const constructed = test_runtime.outcome_of(rt, function.construct(rt, logger, &.{}, logger));
    try test_runtime.expect_thrown(rt, constructed, "TypeError");
}

test "debuglog writes to process.stderr for a section NODE_DEBUG names" {
    //
    // With NODE_DEBUG set to other,se*on,http, the section is upper-cased and tested
    // against ^other$|^se.*on$|^http$ without regard to case. The first call of an enabled
    // logger calls cb once with node's debug function, whose enabled getter gives true,
    // and every call writes "<SECTION> <pid>: <message>" and a newline to process.stderr.
    // Loggers for one section share one debug function. A section NODE_DEBUG does not name
    // writes nothing, and http warns through process.emitWarning before its first write.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const state = try node_shared.state_get(rt, fixture, "moduleState");
    try node_util.initialize_debug_env(rt, state, "other,se*on,http");
    const process = try node_shared.read_global(rt, "process");
    node_shared.define_data(rt, process, "pid", number(42), 7);
    const write = make_work(rt, "write", 1, value_module.true_value);
    const stderr = object.create_plain_object(rt);
    node_shared.define_data(rt, stderr, "write", try work_function(rt, write), 7);
    node_shared.define_data(rt, process, "stderr", stderr, 7);
    const warn = make_work(rt, "emitWarning", 1, undefined_value);
    node_shared.define_data(rt, process, "emitWarning", try work_function(rt, warn), 7);
    const debuglog = try util_function(rt, fixture, "debuglog");
    const cb = make_work(rt, "cb", 1, undefined_value);
    const logger = try call(rt, debuglog, &.{ text(rt, "section"), try work_function(rt, cb) });
    try testing.expectEqual(value_module.true_value, try property(rt, logger, "enabled"));
    const first = try call(rt, logger, &.{ text(rt, "a %d"), number(1) });
    try testing.expectEqual(undefined_value, first);
    try testing.expectEqual(@as(u64, 1), try work_count(rt, cb));
    const given = array_module.dense_elements_of(
        try node_shared.state_get(rt, try work_call(rt, cb, 0), "arguments"),
    )[0];
    try expect_function(rt, given, "debug", 0, true, true);
    try testing.expectEqual(value_module.true_value, try property(rt, given, "enabled"));
    _ = try call(rt, logger, &.{text(rt, "b")});
    try testing.expectEqual(@as(u64, 1), try work_count(rt, cb));
    const again = try call(rt, debuglog, &.{text(rt, "Section")});
    _ = try call(rt, again, &.{text(rt, "c")});
    const quiet = try call(rt, debuglog, &.{text(rt, "nope")});
    try testing.expectEqual(undefined_value, try call(rt, quiet, &.{text(rt, "d")}));
    try testing.expectEqual(value_module.false_value, try property(rt, quiet, "enabled"));
    try testing.expectEqual(@as(u64, 0), try work_count(rt, warn));
    const http = try call(rt, debuglog, &.{text(rt, "http")});
    _ = try call(rt, http, &.{text(rt, "e")});
    try testing.expectEqual(@as(u64, 1), try work_count(rt, warn));
    try expect_text_list(rt, try node_shared.state_get(rt, try work_call(rt, warn, 0), "arguments"), &.{
        "Setting the NODE_DEBUG environment variable to 'http' can expose sensitive data " ++
            "(such as passwords, tokens and authentication headers) in the resulting log.",
    });
    const lines = [_][]const u8{
        "SECTION 42: a 1\n", "SECTION 42: b\n", "SECTION 42: c\n", "HTTP 42: e\n",
    };
    try testing.expectEqual(@as(u64, lines.len), try work_count(rt, write));
    for (lines, 0..) |line, index| {
        const record = try work_call(rt, write, index);
        try expect_text_list(rt, try node_shared.state_get(rt, record, "arguments"), &.{line});
    }
}

test "convertProcessSignalToExitCode gives 128 plus the signal's number" {
    //
    // A signal name os.constants.signals holds gives 128 plus its number. Each call
    // passes the value through validateOneOf with "signalCode" and the signal names
    // first, which throws for a name the table does not hold.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const convert = try util_function(rt, fixture, "convertProcessSignalToExitCode");
    try expect_function(rt, convert, "convertProcessSignalToExitCode", 1, true, true);
    try testing.expectEqual(number(130), try call(rt, convert, &.{text(rt, "SIGINT")}));
    try testing.expectEqual(number(137), try call(rt, convert, &.{text(rt, "SIGKILL")}));
    const unknown = function.call(rt, convert, undefined_value, &.{text(rt, "SIGNOPE")});
    try testing.expect(test_runtime.outcome_of(rt, unknown) == .thrown);
    const recorded = try recorded_of(rt, fixture);
    const calls = try node_shared.state_get(rt, recorded, "validatorCalls");
    try expect_text_list(rt, calls, &.{
        "validateOneOf:signalCode", "validateOneOf:signalCode", "validateOneOf:signalCode",
    });
    const choices = try node_shared.state_get(rt, recorded, "lastOneOfChoices");
    try testing.expectEqual(value_module.true_value, try call_on(
        rt,
        try property(rt, choices, "includes"),
        choices,
        &.{text(rt, "SIGINT")},
    ));
}

test "parseEnv gives what node's dotenv parser finds" {
    //
    // parseEnv validates content as a string and gives a null-prototype object with the
    // keys in byte order: comments and lines with no equals sign are skipped, export is
    // dropped from a key, a value after # is cut off, quotes are taken off, \n in double
    // quotes becomes a newline, an unclosed quote keeps the line, a later key replaces an
    // earlier one and carriage returns are dropped.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const parse_env = try util_function(rt, fixture, "parseEnv");
    try expect_function(rt, parse_env, "parseEnv", 1, true, true);
    const content = "B=2\r\nA=1 # comment\n export  C = \"x\\ny\"\n=bad\nD\n" ++
        "E='q' trailing\nF=`open\n# note\n10=ten\nB=again\nG=";
    const parsed = try call(rt, parse_env, &.{text(rt, content)});
    try testing.expectEqual(value_module.null_value, try object.get_prototype_of(rt, parsed));
    try expect_own_keys(rt, parsed, &.{ "10", "A", "B", "C", "E", "F", "G" });
    try expect_text(rt, try property(rt, parsed, "10"), "ten");
    try expect_text(rt, try property(rt, parsed, "A"), "1");
    try expect_text(rt, try property(rt, parsed, "B"), "again");
    try expect_text(rt, try property(rt, parsed, "C"), "x\ny");
    try expect_text(rt, try property(rt, parsed, "E"), "q");
    try expect_text(rt, try property(rt, parsed, "F"), "`open");
    try expect_text(rt, try property(rt, parsed, "G"), "");
    const recorded = try recorded_of(rt, fixture);
    const calls = try node_shared.state_get(rt, recorded, "validatorCalls");
    try expect_text_list(rt, calls, &.{"validateString:content"});
    const outcome = function.call(rt, parse_env, undefined_value, &.{number(1)});
    try testing.expect(test_runtime.outcome_of(rt, outcome) == .thrown);
}

test "the equality wrappers and markPromiseAsHandled reach their dependencies" {
    //
    // isDeepStrictEqual and isPartialDeepStrictEqual give what the comparisons
    // functions give, called with undefined as `this` and every argument. A promise is
    // marked as handled through its then, and a value types.isPromise rejects throws
    // ERR_INVALID_ARG_TYPE with node's arguments.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const recorded = try recorded_of(rt, fixture);
    const deep = try util_function(rt, fixture, "isDeepStrictEqual");
    const left = object.create_plain_object(rt);
    const right = object.create_plain_object(rt);
    try testing.expectEqual(
        value_module.true_value,
        try call(rt, deep, &.{ left, right, value_module.true_value }),
    );
    const deep_call = try node_shared.state_get(rt, recorded, "deepCall");
    try testing.expectEqual(undefined_value, try node_shared.state_get(rt, deep_call, "this"));
    const deep_arguments = try node_shared.state_get(rt, deep_call, "arguments");
    try testing.expectEqual(@as(u64, 3), array_module.length_of(deep_arguments));
    try testing.expectEqual(left, array_module.dense_elements_of(deep_arguments)[0]);
    try testing.expectEqual(
        value_module.true_value,
        array_module.dense_elements_of(deep_arguments)[2],
    );
    const partial = try util_function(rt, fixture, "isPartialDeepStrictEqual");
    try testing.expectEqual(
        value_module.false_value,
        try call(rt, partial, &.{ left, right }),
    );
    const partial_call = try node_shared.state_get(rt, recorded, "partialCall");
    const partial_arguments = try node_shared.state_get(rt, partial_call, "arguments");
    try testing.expectEqual(@as(u64, 2), array_module.length_of(partial_arguments));
    const mark = try util_function(rt, fixture, "markPromiseAsHandled");
    const rejected = promise.create_intrinsic_promise(rt);
    promise.reject_promise(rt, rejected, text(rt, "reason"));
    try testing.expectEqual(undefined_value, try call(rt, mark, &.{rejected}));
    try testing.expectEqual(@as(u64, 1), promise.promise_of(rejected).is_handled);
    try run_jobs(rt);
    const outcome = test_runtime.outcome_of(rt, call(rt, mark, &.{number(1)}));
    switch (outcome) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| {
            try expect_text(rt, try property(rt, thrown, "code"), "ERR_INVALID_ARG_TYPE");
        },
    }
    try expect_error_construction(rt, recorded, 0, "ERR_INVALID_ARG_TYPE", &.{
        "promise",
        "Promise",
        "1",
    });
    const types = try node_shared.state_get(rt, recorded, "types");
    try testing.expectEqual(types, try node_shared.state_get(rt, recorded, "isPromiseThis"));
    node_shared.state_set(rt, recorded, "isPromiseOverride", value_module.true_value);
    const then_work = make_work(rt, "then", 2, undefined_value);
    const thenable = object.create_plain_object(rt);
    node_shared.define_data(rt, thenable, "then", try work_function(rt, then_work), 7);
    _ = try call(rt, mark, &.{thenable});
    try testing.expectEqual(@as(u64, 1), try work_count(rt, then_work));
    const then_record = try work_call(rt, then_work, 0);
    try testing.expectEqual(thenable, try node_shared.state_get(rt, then_record, "this"));
    const then_arguments = try node_shared.state_get(rt, then_record, "arguments");
    try testing.expectEqual(undefined_value, array_module.dense_elements_of(then_arguments)[0]);
    const handler = array_module.dense_elements_of(then_arguments)[1];
    try expect_function(rt, handler, "", 0, false, false);
    try testing.expectEqual(undefined_value, try call(rt, handler, &.{text(rt, "reason")}));
}

test "aborted resolves when the signal aborts and rejects on bad arguments" {
    //
    // A signal that has already aborted gives a promise fulfilled with undefined. A
    // pending signal registers the resolve function as a once abort listener, and the
    // promise fulfills with the event the listener is called with. An undefined signal,
    // a signal that is no signal and a resource that is no object reject with node's
    // errors, an array and a function counting as the resource.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const recorded = try recorded_of(rt, fixture);
    const aborted = try util_function(rt, fixture, "aborted");
    const resource = object.create_plain_object(rt);
    const already = try make_signal(rt, recorded, true);
    try expect_fulfilled(try call(rt, aborted, &.{ already, resource }), undefined_value);
    const signal = try make_signal(rt, recorded, false);
    const signal_record = try node_shared.state_get(rt, recorded, "lastSignalRecord");
    const pending = try call(rt, aborted, &.{ signal, resource });
    try expect_pending(pending);
    try testing.expectEqual(@as(f64, 1), try recorded_number(rt, signal_record, "listenerCount"));
    try expect_text(
        rt,
        try node_shared.state_get(rt, signal_record, "listenerName"),
        "abort",
    );
    const listener_options = try node_shared.state_get(rt, signal_record, "listenerOptions");
    try testing.expectEqual(value_module.true_value, try property(rt, listener_options, "once"));
    try expect_own_keys(rt, listener_options, &.{"once"});
    const listener = try node_shared.state_get(rt, signal_record, "listener");
    try expect_function(rt, listener, "", 1, false, false);
    try testing.expectEqual(signal, try node_shared.state_get(rt, signal_record, "listenerThis"));
    const event = object.create_plain_object(rt);
    _ = try call_on(rt, listener, signal, &.{event});
    try run_jobs(rt);
    try expect_fulfilled(pending, event);
    const array_resource = try call(rt, aborted, &.{ already, node_shared.make_array(rt) });
    try expect_fulfilled(array_resource, undefined_value);
    const function_resource = try call(rt, aborted, &.{ already, aborted });
    try expect_fulfilled(function_resource, undefined_value);
    const bad_calls = [_][]const Value{
        &.{ undefined_value, resource },
        &.{ object.create_plain_object(rt), resource },
        &.{ signal, value_module.null_value },
        &.{ signal, number(1) },
        &.{signal},
    };
    for (bad_calls) |arguments| {
        const given = try call(rt, aborted, arguments);
        const reason = try expect_rejected(given);
        try testing.expect(value_module.is_object(reason));
    }
    try expect_error_construction(rt, recorded, 0, "ERR_INVALID_ARG_TYPE", &.{
        "signal",
        "AbortSignal",
        "undefined",
    });
    const calls = try validator_calls(rt, recorded);
    const elements = array_module.dense_elements_of(calls);
    try expect_text(rt, elements[elements.len - 1], "validateObject:resource:6");
}

test "transferableAbortSignal and transferableAbortController give ordinary values" {
    //
    // A signal whose constructor is the global AbortSignal is given itself, and so is
    // an instance whose constructor is another value. Other values throw
    // ERR_INVALID_ARG_TYPE. A controller is a new object from the global
    // AbortController holding a signal.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const recorded = try recorded_of(rt, fixture);
    const transferable_signal = try util_function(rt, fixture, "transferableAbortSignal");
    const signal = try make_signal(rt, recorded, false);
    try testing.expectEqual(signal, try call(rt, transferable_signal, &.{signal}));
    const abort_signal = try node_shared.state_get(rt, recorded, "AbortSignal");
    const constructor_only = make_object(rt, &.{.{ .name = "constructor", .value = abort_signal }});
    try testing.expectEqual(
        constructor_only,
        try call(rt, transferable_signal, &.{constructor_only}),
    );
    const prototype = try property(rt, abort_signal, "prototype");
    const instance = object.create_object(rt, prototype);
    node_shared.define_data(rt, instance, "constructor", number(1), 7);
    try testing.expectEqual(instance, try call(rt, transferable_signal, &.{instance}));
    const bad_values = [_]Value{
        value_module.null_value,
        undefined_value,
        number(5),
        text(rt, "signal"),
        object.create_plain_object(rt),
    };
    for (bad_values) |bad| {
        const outcome = test_runtime.outcome_of(rt, call(rt, transferable_signal, &.{bad}));
        switch (outcome) {
            .value => return error.TestExpectedThrow,
            .thrown => |thrown| {
                try expect_text(rt, try property(rt, thrown, "code"), "ERR_INVALID_ARG_TYPE");
            },
        }
    }
    try expect_error_construction(rt, recorded, 0, "ERR_INVALID_ARG_TYPE", &.{
        "signal",
        "AbortSignal",
        "null",
    });
    const transferable_controller = try util_function(rt, fixture, "transferableAbortController");
    const controller = try call(rt, transferable_controller, &.{});
    try testing.expect(value_module.is_object(controller));
    try testing.expect(value_module.is_object(try property(rt, controller, "signal")));
    try testing.expectEqual(@as(f64, 1), try recorded_number(rt, recorded, "controllerCount"));
    const second = try function.construct(
        rt,
        transferable_controller,
        &.{},
        transferable_controller,
    );
    try testing.expect(second != controller);
    try testing.expectEqual(@as(f64, 2), try recorded_number(rt, recorded, "controllerCount"));
}

test "the module reads the globals it names where the JavaScript read them" {
    //
    // Symbol.for and Object.seal replaced before the module is made give inspect.custom
    // and the default options, TextEncoder is read from globalThis when the module is
    // made, and Object.defineProperty, process and Promise replaced after it is made change
    // debuglog, a callbackified call and a promisified call.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const recorded = make_recorded(rt);
    install_globals(rt, recorded);
    const state = make_module_state(rt, recorded);
    const symbol_global = try node_shared.read_global(rt, "Symbol");
    const original_for = try property(rt, symbol_global, "for");
    const marker_symbol = try test_runtime.call_value(rt, "Symbol", undefined_value, &.{
        text(rt, "marker"),
    });
    const for_work = make_work(rt, "for", 1, marker_symbol);
    try object.set_property(rt, symbol_global, define.key_of(rt, "for"), try work_function(
        rt,
        for_work,
    ));
    const object_global = try node_shared.read_global(rt, "Object");
    const original_seal = try property(rt, object_global, "seal");
    const sealed_marker = object.create_plain_object(rt);
    node_shared.define_data(rt, sealed_marker, "depth", number(7), 7);
    const seal_work = make_work(rt, "seal", 1, sealed_marker);
    try object.set_property(rt, object_global, define.key_of(rt, "seal"), try work_function(
        rt,
        seal_work,
    ));
    const encoder_marker = object.create_plain_object(rt);
    const global_for_encoder = runtime_state.intrinsic(rt, .global_object);
    try object.set_property(
        rt,
        global_for_encoder,
        define.key_of(rt, "TextEncoder"),
        encoder_marker,
    );
    const util = try node_util.create_util(rt, state);
    try object.set_property(rt, symbol_global, define.key_of(rt, "for"), original_for);
    try object.set_property(rt, object_global, define.key_of(rt, "seal"), original_seal);
    const inspect = try property(rt, util, "inspect");
    try testing.expectEqual(marker_symbol, try property(rt, inspect, "custom"));
    try testing.expectEqual(sealed_marker, try property(rt, inspect, "defaultOptions"));
    try testing.expectEqual(encoder_marker, try property(rt, util, "TextEncoder"));
    try testing.expectEqual(@as(u64, 2), try work_count(rt, for_work));
    const original_define = try property(rt, object_global, "defineProperty");
    const define_work = make_work(rt, "defineProperty", 3, undefined_value);
    const define_function = try work_function(rt, define_work);
    try object.set_property(
        rt,
        object_global,
        define.key_of(rt, "defineProperty"),
        define_function,
    );
    const debuglog = try property(rt, util, "debuglog");
    const logger = try call(rt, debuglog, &.{text(rt, "section")});
    const define_key = define.key_of(rt, "defineProperty");
    try object.set_property(rt, object_global, define_key, original_define);
    try testing.expectEqual(@as(u64, 1), try work_count(rt, define_work));
    try testing.expect(!try object.has_property(rt, logger, define.key_of(rt, "enabled")));
    const global_object = runtime_state.intrinsic(rt, .global_object);
    const process_key = define.key_of(rt, "process");
    const original_process = try property(rt, global_object, "process");
    const tick_work = make_work(rt, "nextTick", 3, undefined_value);
    const fake_process = object.create_plain_object(rt);
    try object.set_property(rt, fake_process, define.key_of(rt, "nextTick"), try work_function(rt, tick_work));
    try object.set_property(rt, global_object, process_key, fake_process);
    const callbackify = try property(rt, util, "callbackify");
    const fulfilled = promise.create_intrinsic_promise(rt);
    promise.resolve_promise(rt, fulfilled, number(1));
    const work = make_work(rt, "later", 0, fulfilled);
    const callbackified = try call(rt, callbackify, &.{try work_function(rt, work)});
    const callback_work = make_work(rt, "callback", 2, undefined_value);
    _ = try call(rt, callbackified, &.{try work_function(rt, callback_work)});
    try run_jobs(rt);
    try object.set_property(rt, global_object, process_key, original_process);
    try testing.expectEqual(@as(u64, 1), try work_count(rt, tick_work));
    try testing.expectEqual(@as(u64, 0), try work_count(rt, callback_work));
    const tick_record = try work_call(rt, tick_work, 0);
    const tick_arguments = array_module.dense_elements_of(try node_shared.state_get(rt, tick_record, "arguments"));
    try testing.expectEqual(value_module.null_value, tick_arguments[1]);
    try testing.expectEqual(number(1), tick_arguments[2]);
    _ = try call(rt, tick_arguments[0], &.{ tick_arguments[1], tick_arguments[2] });
    try testing.expectEqual(@as(u64, 1), try work_count(rt, callback_work));
    const original_promise = try property(rt, global_object, "Promise");
    const promise_marker = object.create_plain_object(rt);
    const promise_work = make_work(rt, "Promise", 1, promise_marker);
    try object.set_property(
        rt,
        global_object,
        define.key_of(rt, "Promise"),
        try work_function(rt, promise_work),
    );
    const promisify = try property(rt, util, "promisify");
    const promisified = try call(rt, promisify, &.{try work_function(rt, work)});
    const given = try call(rt, promisified, &.{});
    try object.set_property(rt, global_object, define.key_of(rt, "Promise"), original_promise);
    try testing.expectEqual(promise_marker, given);
    try testing.expectEqual(@as(u64, 1), try work_count(rt, promise_work));
    const promise_record = try work_call(rt, promise_work, 0);
    try testing.expectEqual(
        try work_function(rt, promise_work),
        try node_shared.state_get(rt, promise_record, "newTarget"),
    );
    const promise_arguments = try node_shared.state_get(rt, promise_record, "arguments");
    const executor = array_module.dense_elements_of(promise_arguments)[0];
    try expect_function(rt, executor, "", 2, false, false);
}

test "the helpers give the values the JavaScript helpers gave" {
    //
    // copy_data_properties copies own enumerable string and symbol keys and leaves a
    // null source alone, codes_to_style reads a color's codes, replace_close_code
    // reopens after a closing sequence, hex_to_rgb reads short and long colors,
    // destructure_three_values closes a longer iterator, assign_value reaches a setter
    // with a primitive receiver, and strictly_equal tells NaN and equal strings apart
    // as === does.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const recorded = try recorded_of(rt, fixture);
    const state = try node_shared.state_get(rt, fixture, "moduleState");
    const symbol_key = try test_runtime.call_value(rt, "Symbol", undefined_value, &.{
        text(rt, "key"),
    });
    const source = make_object(rt, &.{.{ .name = "kept", .value = number(1) }});
    try object.set_property(rt, source, symbol_key, number(2));
    node_shared.define_data(rt, source, "hidden", number(3), 0);
    const target = object.create_plain_object(rt);
    try node_util.copy_data_properties(rt, target, source);
    try testing.expectEqual(number(1), try property(rt, target, "kept"));
    try testing.expectEqual(number(2), try object.get_property(rt, target, symbol_key));
    try testing.expect(!try object.has_property(rt, target, define.key_of(rt, "hidden")));
    try node_util.copy_data_properties(rt, target, value_module.null_value);
    const codes = array_module.create_array_from(rt, &.{ number(31), number(39) });
    const style = try node_util.codes_to_style(rt, codes);
    try expect_text(rt, style.open_sequence, "\u{001b}[31m");
    try expect_text(rt, style.close_sequence, "\u{001b}[39m");
    try testing.expect(!style.keep_close);
    const bold_codes = array_module.create_array_from(rt, &.{ number(1), number(22) });
    try testing.expect((try node_util.codes_to_style(rt, bold_codes)).keep_close);
    const replaced = try node_util.replace_close_code(
        rt,
        text(rt, "a\u{001b}[39mb\u{001b}[39mc"),
        text(rt, "\u{001b}[39m"),
        text(rt, "\u{001b}[31m"),
        false,
    );
    try expect_text(rt, replaced, "a\u{001b}[31mb\u{001b}[31mc");
    const unchanged = try node_util.replace_close_code(
        rt,
        text(rt, "plain"),
        text(rt, "\u{001b}[39m"),
        text(rt, "\u{001b}[31m"),
        false,
    );
    try expect_text(rt, unchanged, "plain");
    const short_parts = try node_util.hex_to_rgb(rt, state, text(rt, "#0f8"));
    try testing.expectEqual(number(0), short_parts[0]);
    try testing.expectEqual(number(255), short_parts[1]);
    try testing.expectEqual(number(136), short_parts[2]);
    const long_parts = try node_util.hex_to_rgb(rt, state, text(rt, "#12ab34"));
    try testing.expectEqual(number(18), long_parts[0]);
    try testing.expectEqual(number(171), long_parts[1]);
    try testing.expectEqual(number(52), long_parts[2]);
    try expect_text(rt, try node_util.doubled_hex_digits(rt, text(rt, "#abc")), "aabbcc");
    const sequence = try node_util.hex_open_sequence(rt, long_parts);
    try expect_text(rt, sequence, "\u{001b}[38;2;18;171;52m");
    const list = array_module.create_array_from(rt, &.{ number(1), number(2) });
    const values = try node_util.destructure_three_values(rt, list);
    try testing.expectEqual(number(1), values[0]);
    try testing.expectEqual(number(2), values[1]);
    try testing.expectEqual(undefined_value, values[2]);
    try testing.expect(node_util.strictly_equal(rt, text(rt, "same"), text(rt, "same")));
    try testing.expect(!node_util.strictly_equal(rt, number(std.math.nan(f64)), number(0)));
    const nan = number(std.math.nan(f64));
    try testing.expect(!node_util.strictly_equal(rt, nan, nan));
    const string_global = try node_shared.read_global(rt, "String");
    const string_prototype = try property(rt, string_global, "prototype");
    const setter_work = make_work(rt, "setter", 1, undefined_value);
    const setter = try work_function(rt, setter_work);
    object.define_accessor_with_attributes(
        rt,
        string_prototype,
        define.key_of(rt, "held"),
        undefined_value,
        setter,
        7,
    );
    const receiver = text(rt, "receiver");
    try node_util.assign_value(rt, receiver, define.key_of(rt, "held"), number(1));
    _ = try object.delete(rt, string_prototype, define.key_of(rt, "held"));
    try testing.expectEqual(@as(u64, 1), try work_count(rt, setter_work));
    const setter_record = try work_call(rt, setter_work, 0);
    try testing.expectEqual(receiver, try node_shared.state_get(rt, setter_record, "this"));
    const setter_arguments = try node_shared.state_get(rt, setter_record, "arguments");
    try testing.expectEqual(number(1), array_module.dense_elements_of(setter_arguments)[0]);
    var null_threw = false;
    node_util.assign_value(
        rt,
        value_module.null_value,
        define.key_of(rt, "held"),
        number(1),
    ) catch {
        null_threw = true;
        const thrown = rt.pending_exception;
        rt.pending_exception = undefined_value;
        try expect_text(rt, try property(rt, thrown, "name"), "TypeError");
    };
    try testing.expect(null_threw);
    _ = recorded;
}

test "constructing the plain functions gives the objects new gives" {
    //
    // new on a function whose body gives a string or undefined gives the object made
    // for the call, new on callbackify, promisify, deprecate and debuglog gives the
    // function or logger they make, and new on aborted throws, as an async function is
    // no constructor.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const inspect = try util_function(rt, fixture, "inspect");
    const inspected = try function.construct(rt, inspect, &.{number(1)}, inspect);
    try testing.expect(value_module.is_object(inspected));
    const inspect_prototype = try property(rt, inspect, "prototype");
    try testing.expectEqual(inspect_prototype, try object.get_prototype_of(rt, inspected));
    const format = try util_function(rt, fixture, "format");
    const formatted = try function.construct(rt, format, &.{text(rt, "x")}, format);
    try testing.expect(value_module.is_object(formatted));
    const work = make_work(rt, "later", 1, undefined_value);
    const callbackify = try util_function(rt, fixture, "callbackify");
    const callbackified = try function.construct(
        rt,
        callbackify,
        &.{try work_function(rt, work)},
        callbackify,
    );
    try testing.expect(object.is_callable(callbackified));
    const promisify = try util_function(rt, fixture, "promisify");
    const promisified = try function.construct(
        rt,
        promisify,
        &.{try work_function(rt, work)},
        promisify,
    );
    try testing.expect(object.is_callable(promisified));
    const deprecate = try util_function(rt, fixture, "deprecate");
    const deprecated = try function.construct(
        rt,
        deprecate,
        &.{ try work_function(rt, work), text(rt, "message") },
        deprecate,
    );
    try testing.expect(object.is_callable(deprecated));
    const debuglog = try util_function(rt, fixture, "debuglog");
    const logger = try function.construct(rt, debuglog, &.{text(rt, "section")}, debuglog);
    try expect_function(rt, logger, "logger", 0, false, false);
    const aborted = try util_function(rt, fixture, "aborted");
    const outcome = test_runtime.outcome_of(
        rt,
        function.construct(rt, aborted, &.{}, aborted),
    );
    try test_runtime.expect_thrown(rt, outcome, "TypeError");
}

test "getSystemErrorName, getSystemErrorMessage and getSystemErrorMap read libuv's errors" {
    //
    // The name and message functions validate err as a number and throw
    // ERR_OUT_OF_RANGE for one that is not a negative safe integer, then give the libuv
    // name and message for the system's code, or "Unknown system error <err>". The map
    // function gives a new Map from every code to its [name, message] each time.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const get_name = try util_function(rt, fixture, "getSystemErrorName");
    try expect_function(rt, get_name, "getSystemErrorName", 1, true, true);
    const get_message = try util_function(rt, fixture, "getSystemErrorMessage");
    try expect_function(rt, get_message, "getSystemErrorMessage", 1, true, true);
    const get_map = try util_function(rt, fixture, "getSystemErrorMap");
    try expect_function(rt, get_map, "getSystemErrorMap", 0, true, true);
    var no_entry_code: i32 = 0;
    for (node_uv_errors.uv_errors) |entry| {
        if (std.mem.eql(u8, entry.name, "ENOENT")) {
            no_entry_code = node_uv_errors.code_on(entry, rt.platform.os);
        }
    }
    const no_entry = number(@floatFromInt(no_entry_code));
    try expect_text(rt, try call(rt, get_name, &.{no_entry}), "ENOENT");
    try expect_text(rt, try call(rt, get_message, &.{no_entry}), "no such file or directory");
    try expect_text(rt, try call(rt, get_name, &.{number(-4095)}), "EOF");
    try expect_text(rt, try call(rt, get_message, &.{number(-4095)}), "end of file");
    try expect_text(rt, try call(rt, get_name, &.{number(-1234)}), "Unknown system error -1234");
    try expect_text(
        rt,
        try call(rt, get_message, &.{number(-1234)}),
        "Unknown system error -1234",
    );
    const bad_values = [_]Value{
        number(0), number(1.5), number(-1.5), number(-9007199254740992),
    };
    for (bad_values) |bad| {
        const outcome = function.call(rt, get_name, undefined_value, &.{bad});
        try testing.expect(test_runtime.outcome_of(rt, outcome) == .thrown);
        const message_outcome = function.call(rt, get_message, undefined_value, &.{bad});
        try testing.expect(test_runtime.outcome_of(rt, message_outcome) == .thrown);
    }
    const recorded = try recorded_of(rt, fixture);
    const constructions = try node_shared.state_get(rt, recorded, "errorConstructions");
    const last = try property(rt, constructions, "7");
    try expect_text(rt, try node_shared.state_get(rt, last, "name"), "ERR_OUT_OF_RANGE");
    const string_outcome = function.call(rt, get_name, undefined_value, &.{text(rt, "x")});
    try testing.expect(test_runtime.outcome_of(rt, string_outcome) == .thrown);
    const map = try call(rt, get_map, &.{});
    try testing.expect(map != try call(rt, get_map, &.{}));
    try testing.expectEqual(number(85), try property(rt, map, "size"));
    const pair = try node_shared.call_map(rt, map, "get", &.{no_entry});
    try expect_text(rt, try property(rt, pair, "0"), "ENOENT");
    try expect_text(rt, try property(rt, pair, "1"), "no such file or directory");
}

test "the table has node's 85 errors with negative codes on every system" {
    try std.testing.expectEqual(@as(usize, 85), node_uv_errors.uv_errors.len);
    try std.testing.expectEqualStrings("E2BIG", node_uv_errors.uv_errors[0].name);
    try std.testing.expectEqual(@as(i32, -2), node_uv_errors.find_by_code(-2, .linux).?.linux);
    const windows_entry = node_uv_errors.find_by_code(-4058, .windows).?;
    try std.testing.expectEqualStrings("ENOENT", windows_entry.name);
    try std.testing.expectEqualStrings("EOF", node_uv_errors.find_by_code(-4095, .macos).?.name);
    try std.testing.expect(node_uv_errors.find_by_code(-1234, .linux) == null);
    var buffer: [64]u8 = undefined;
    const unknown = node_uv_errors.message_for(-1234, .linux, &buffer);
    try std.testing.expectEqualStrings("Unknown system error -1234", unknown);
    const known = node_uv_errors.message_for(-2, .macos, &buffer);
    try std.testing.expectEqualStrings("no such file or directory", known);
}

test "_errnoException makes node's system error object" {
    //
    // The message is the syscall, the error name and a truthy original, errno, code
    // and syscall are writable, enumerable and configurable properties holding the
    // arguments as given, extra arguments are ignored, an unknown code names itself
    // and the code is validated as getSystemErrorName validates it.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const errno_exception = try util_function(rt, fixture, "_errnoException");
    try expect_function(rt, errno_exception, "_errnoException", 0, true, true);
    var no_entry_code: i32 = 0;
    for (node_uv_errors.uv_errors) |entry| {
        if (std.mem.eql(u8, entry.name, "ENOENT")) {
            no_entry_code = node_uv_errors.code_on(entry, rt.platform.os);
        }
    }
    const made = try call(rt, errno_exception, &.{
        number(@floatFromInt(no_entry_code)),
        text(rt, "open"),
        text(rt, "/tmp/x"),
        text(rt, "ignored"),
    });
    try expect_text(rt, try property(rt, made, "message"), "open ENOENT /tmp/x");
    try testing.expectEqual(
        number(@floatFromInt(no_entry_code)),
        try property(rt, made, "errno"),
    );
    try expect_text(rt, try property(rt, made, "code"), "ENOENT");
    try expect_text(rt, try property(rt, made, "syscall"), "open");
    try testing.expect(!try object.has_property(rt, made, define.key_of(rt, "path")));
    try testing.expect(!try object.has_property(rt, made, define.key_of(rt, "dest")));
    const errno_descriptor = try descriptor_of(rt, made, "errno");
    try expect_data_descriptor(
        errno_descriptor,
        number(@floatFromInt(no_entry_code)),
        true,
        true,
        true,
    );
    const falsy = [_]Value{
        text(rt, ""), number(0), value_module.false_value, value_module.null_value,
        undefined_value,
    };
    for (falsy) |original| {
        const bare = try call(rt, errno_exception, &.{
            number(@floatFromInt(no_entry_code)), text(rt, "open"), original,
        });
        try expect_text(rt, try property(rt, bare, "message"), "open ENOENT");
    }
    const numeric = try call(rt, errno_exception, &.{
        number(@floatFromInt(no_entry_code)), number(123), number(456),
    });
    try expect_text(rt, try property(rt, numeric, "message"), "123 ENOENT 456");
    try testing.expectEqual(number(123), try property(rt, numeric, "syscall"));
    const missing = try call(rt, errno_exception, &.{number(@floatFromInt(no_entry_code))});
    try expect_text(rt, try property(rt, missing, "message"), "undefined ENOENT");
    try testing.expectEqual(undefined_value, try property(rt, missing, "syscall"));
    const unknown = try call(rt, errno_exception, &.{
        number(-9999), text(rt, "open"), text(rt, "/x"),
    });
    try expect_text(rt, try property(rt, unknown, "code"), "Unknown system error -9999");
    try expect_text(
        rt,
        try property(rt, unknown, "message"),
        "open Unknown system error -9999 /x",
    );
    const zero_outcome = test_runtime.outcome_of(rt, call(rt, errno_exception, &.{
        number(0), text(rt, "open"),
    }));
    try testing.expect(zero_outcome == .thrown);
    const text_outcome = test_runtime.outcome_of(rt, call(rt, errno_exception, &.{
        text(rt, "x"), text(rt, "open"),
    }));
    try testing.expect(text_outcome == .thrown);
    const state = try node_shared.state_get(rt, fixture, "moduleState");
    const direct_name = try node_util.system_error_name(rt, state, number(-4095));
    try expect_text(rt, direct_name, "EOF");
    const direct = try node_util.errno_exception(
        rt,
        state,
        number(-4095),
        text(rt, "read"),
        undefined_value,
    );
    try expect_text(rt, try property(rt, direct, "message"), "read EOF");
}

test "_exceptionWithHostPort makes node's connection error object" {
    //
    // The address is always assigned, the port only when truthy, the message holds
    // the address and port, the address alone, or neither, with the local address
    // named when truthy, and a null or undefined err throws for the code read node
    // makes before validating the code.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const host_port = try util_function(rt, fixture, "_exceptionWithHostPort");
    try expect_function(rt, host_port, "_exceptionWithHostPort", 0, true, true);
    var refused_code: i32 = 0;
    for (node_uv_errors.uv_errors) |entry| {
        if (std.mem.eql(u8, entry.name, "ECONNREFUSED")) {
            refused_code = node_uv_errors.code_on(entry, rt.platform.os);
        }
    }
    const code = number(@floatFromInt(refused_code));
    const made = try call(rt, host_port, &.{
        code, text(rt, "connect"), text(rt, "127.0.0.1"), number(1234),
    });
    try expect_text(
        rt,
        try property(rt, made, "message"),
        "connect ECONNREFUSED 127.0.0.1:1234",
    );
    try expect_text(rt, try property(rt, made, "code"), "ECONNREFUSED");
    try testing.expectEqual(code, try property(rt, made, "errno"));
    try expect_text(rt, try property(rt, made, "address"), "127.0.0.1");
    try testing.expectEqual(number(1234), try property(rt, made, "port"));
    const port_descriptor = try descriptor_of(rt, made, "port");
    try expect_data_descriptor(port_descriptor, number(1234), true, true, true);
    const no_port = try call(rt, host_port, &.{
        code, text(rt, "connect"), text(rt, "127.0.0.1"), number(0),
    });
    try expect_text(
        rt,
        try property(rt, no_port, "message"),
        "connect ECONNREFUSED 127.0.0.1",
    );
    try testing.expect(!try object.has_property(rt, no_port, define.key_of(rt, "port")));
    const empty_address = try call(rt, host_port, &.{
        code, text(rt, "connect"), text(rt, ""), number(80),
    });
    try expect_text(
        rt,
        try property(rt, empty_address, "message"),
        "connect ECONNREFUSED :80",
    );
    const missing_address = try call(rt, host_port, &.{
        code, text(rt, "connect"), undefined_value, number(80),
    });
    try expect_text(
        rt,
        try property(rt, missing_address, "message"),
        "connect ECONNREFUSED undefined:80",
    );
    try testing.expectEqual(undefined_value, try property(rt, missing_address, "address"));
    const local = try call(rt, host_port, &.{
        code, text(rt, "connect"), text(rt, "127.0.0.1"), number(80), text(rt, "10.0.0.1"),
    });
    try expect_text(
        rt,
        try property(rt, local, "message"),
        "connect ECONNREFUSED 127.0.0.1:80 - Local (10.0.0.1)",
    );
    try testing.expect(!try object.has_property(rt, local, define.key_of(rt, "localAddress")));
    const local_only = try call(rt, host_port, &.{
        code, text(rt, "connect"), undefined_value, undefined_value, text(rt, "local"),
    });
    try expect_text(
        rt,
        try property(rt, local_only, "message"),
        "connect ECONNREFUSED - Local (local)",
    );
    const empty_local = try call(rt, host_port, &.{
        code, text(rt, "connect"), text(rt, "127.0.0.1"), number(80), text(rt, ""),
    });
    try expect_text(
        rt,
        try property(rt, empty_local, "message"),
        "connect ECONNREFUSED 127.0.0.1:80",
    );
    const null_outcome = test_runtime.outcome_of(rt, call(rt, host_port, &.{
        value_module.null_value, text(rt, "connect"), text(rt, "127.0.0.1"), number(80),
    }));
    try testing.expect(null_outcome == .thrown);
    const undefined_outcome = test_runtime.outcome_of(rt, call(rt, host_port, &.{
        undefined_value, text(rt, "connect"),
    }));
    try testing.expect(undefined_outcome == .thrown);
    const state = try node_shared.state_get(rt, fixture, "moduleState");
    const direct = try node_util.exception_with_host_port(
        rt,
        state,
        code,
        text(rt, "connect"),
        text(rt, "127.0.0.1"),
        number(80),
        undefined_value,
    );
    try expect_text(
        rt,
        try property(rt, direct, "message"),
        "connect ECONNREFUSED 127.0.0.1:80",
    );
}

test "getCallSites validates as node validates and gives an empty array" {
    //
    // jsn keeps no source positions, so the array is empty where node gives one
    // object per frame. The options and its sourceMap are validated before the
    // frame count, an options object may stand in for the frame count, and the
    // frame count is an integer from 1 to 200.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const get_call_sites = try util_function(rt, fixture, "getCallSites");
    try expect_function(rt, get_call_sites, "getCallSites", 0, true, true);
    const empty_options = object.create_plain_object(rt);
    const source_map_options = object.create_plain_object(rt);
    node_shared.define_data(
        rt,
        source_map_options,
        "sourceMap",
        value_module.true_value,
        property_table.attribute.default_data,
    );
    const valid = [_][]const Value{
        &.{},
        &.{number(1)},
        &.{number(200)},
        &.{empty_options},
        &.{ number(1), empty_options },
        &.{ number(1), source_map_options },
        &.{source_map_options},
    };
    for (valid) |arguments| {
        const sites = try call(rt, get_call_sites, arguments);
        try testing.expect(object.is_array(sites));
        try testing.expectEqual(@as(u64, 0), array_module.length_of(sites));
    }
    const bad_source_map = object.create_plain_object(rt);
    node_shared.define_data(
        rt,
        bad_source_map,
        "sourceMap",
        text(rt, "x"),
        property_table.attribute.default_data,
    );
    const invalid = [_][]const Value{
        &.{number(0)},
        &.{number(-1)},
        &.{number(201)},
        &.{number(1.5)},
        &.{text(rt, "1")},
        &.{value_module.true_value},
        &.{value_module.null_value},
        &.{node_shared.make_array(rt)},
        &.{ number(1), number(123) },
        &.{ number(1), bad_source_map },
        &.{bad_source_map},
        &.{ number(0), bad_source_map },
    };
    for (invalid) |arguments| {
        const outcome = test_runtime.outcome_of(rt, call(rt, get_call_sites, arguments));
        try testing.expect(outcome == .thrown);
    }
    const recorded = try recorded_of(rt, fixture);
    const calls = try validator_calls(rt, recorded);
    const last = array_module.dense_elements_of(calls)[array_module.length_of(calls) - 1];
    try expect_text(rt, last, "validateBoolean:options.sourceMap");
}

test "setTraceSigInt records the flag and gives undefined" {
    //
    // The argument is taken for its truth, as node takes it, and the flag is
    // recorded in the runtime; jsn keeps no call stack, so no trace is written
    // when SIGINT arrives.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const set_trace = try util_function(rt, fixture, "setTraceSigInt");
    try expect_function(rt, set_trace, "setTraceSigInt", 1, true, true);
    try testing.expect(!rt.trace_sig_int);
    try testing.expectEqual(undefined_value, try call(rt, set_trace, &.{}));
    try testing.expect(!rt.trace_sig_int);
    try testing.expectEqual(
        undefined_value,
        try call(rt, set_trace, &.{value_module.true_value}),
    );
    try testing.expect(rt.trace_sig_int);
    try testing.expectEqual(undefined_value, try call(rt, set_trace, &.{text(rt, "yes")}));
    try testing.expect(rt.trace_sig_int);
    try testing.expectEqual(
        undefined_value,
        try call(rt, set_trace, &.{value_module.false_value}),
    );
    try testing.expect(!rt.trace_sig_int);
    try testing.expectEqual(undefined_value, try call(rt, set_trace, &.{number(0)}));
    try testing.expect(!rt.trace_sig_int);
}
