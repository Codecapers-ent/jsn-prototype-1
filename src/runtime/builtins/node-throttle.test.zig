//
// Tests node-throttle.zig: validation order, the window and strict limiters, queueing,
// concurrency, overflow, cancel, ref and unref, abort signals and the properties defined
// on a throttled function, against a full runtime with validators, timers and an abort
// listener standing in for the module's dependencies. Timers are fake and fired by the
// tests, promise settlement is read from the promise itself, and the few tests that need
// a window to end sleep for tens of milliseconds on the monotonic clock the limiter
// reads.
//


const std = @import("std");
const node_throttle = @import("node-throttle.zig");
const array_module = @import("../array.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const platform_module = @import("../platform.zig");
const promise = @import("../promise.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;

//
// One field of an options object a test builds: its name and the value it holds.
//
const OptionField = struct {
    //
    // The option's name.
    //
    name: []const u8,

    //
    // The option's value.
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
// Returns the number `name` of a state object holds.
//
fn state_number(rt: *Runtime, state: Value, name: []const u8) !f64 {
    const value = try node_shared.state_get(rt, state, name);
    try testing.expect(value_module.is_number(value));
    return value_module.to_number_unchecked(value);
}

//
// Checks that `value` is the string `expected`.
//
fn expect_text(rt: *Runtime, value: Value, expected: []const u8) !void {
    try testing.expect(string.equals_latin1(rt, value, expected));
}

//
// Checks that `list`, an array of strings, holds exactly `expected` in order.
//
fn expect_text_list(rt: *Runtime, list: Value, expected: []const []const u8) !void {
    try testing.expectEqual(
        @as(u64, @intCast(expected.len)),
        array_module.length_of(list),
    );
    for (expected, 0..) |text, index| {
        try expect_text(rt, array_module.dense_elements_of(list)[index], text);
    }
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
// A validator standing in for one of node:internal/errors': records its name and the
// argument name it was given, then checks the value the way node's validator does and
// throws a TypeError when it is wrong. Its slot holds its name and the recorded state.
//
fn fake_validator(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const held = node_shared.state_of(call);
    const name = try node_shared.state_get(rt, held, "name");
    const recorded = try node_shared.state_get(rt, held, "recorded");
    const calls = try node_shared.state_get(rt, recorded, "validatorCalls");
    const argument_name = define.argument(call, 1);
    const entry = try string.concat(rt, name, node_shared.text_value(rt, ":"));
    const full = try string.concat(rt, entry, argument_name);
    array_module.append(rt, calls, full);
    const value = define.argument(call, 0);
    if (string.equals_latin1(rt, name, "validateFunction")) {
        if (!object.is_callable(value)) {
            return errors.throw_type_error(rt, "The \"fn\" argument must be of type function");
        }
        return undefined_value;
    }
    if (string.equals_latin1(rt, name, "validateInteger")) {
        if (!value_module.is_number(value)) {
            return errors.throw_type_error(rt, "The argument must be of type number");
        }
        const number = value_module.to_number_unchecked(value);
        if (number != @floor(number)) {
            return errors.throw_type_error(rt, "The argument must be an integer");
        }
        const minimum = value_module.to_number_unchecked(define.argument(call, 2));
        var maximum = std.math.inf(f64);
        if (define.argument(call, 3) != undefined_value) {
            maximum = value_module.to_number_unchecked(define.argument(call, 3));
        }
        if (number < minimum or number > maximum) {
            return errors.throw_type_error(rt, "The argument is out of range");
        }
        return undefined_value;
    }
    if (string.equals_latin1(rt, name, "validateObject")) {
        if (!node_shared.has_object_type(value) or object.is_array(value)) {
            return errors.throw_type_error(rt, "The \"options\" argument must be of type object");
        }
        return undefined_value;
    }
    if (string.equals_latin1(rt, name, "validateBoolean")) {
        if (!value_module.is_boolean(value)) {
            return errors.throw_type_error(rt, "The argument must be of type boolean");
        }
        return undefined_value;
    }
    if (string.equals_latin1(rt, name, "validateOneOf")) {
        const choices = define.argument(call, 2);
        const count = array_module.length_of(choices);
        var index: u64 = 0;
        while (index < count) : (index += 1) {
            const choice = array_module.dense_elements_of(choices)[index];
            if (string.equals(rt, value, choice)) {
                return undefined_value;
            }
        }
        return errors.throw_type_error(rt, "The argument must be one of the choices");
    }
    if (value != undefined_value) {
        if (!node_shared.has_object_type(value)) {
            return errors.throw_type_error(rt, "The argument must be an AbortSignal");
        }
        if (!try object.has_property(rt, value, define.key_of(rt, "aborted"))) {
            return errors.throw_type_error(rt, "The argument must be an AbortSignal");
        }
    }
    return undefined_value;
}

//
// The AbortError constructor standing in for node:internal/errors': counts its
// constructions in the recorded state in its slot, and makes an object with the message
// given or node's default, the name AbortError, the code ABORT_ERR and the cause its
// options hold when they hold one.
//
fn fake_abort_error(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const recorded = node_shared.state_of(call);
    const count = try node_shared.state_get(rt, recorded, "abortErrorCount");
    const next = value_module.to_number_unchecked(count) + 1;
    node_shared.state_set(rt, recorded, "abortErrorCount", value_module.from_number(next));
    var message = define.argument(call, 0);
    if (message == undefined_value) {
        message = node_shared.text_value(rt, "The operation was aborted");
    }
    const error_object = object.create_plain_object(rt);
    node_shared.define_data(rt, error_object, "message", message, 7);
    node_shared.define_data(rt, error_object, "name", node_shared.text_value(rt, "AbortError"), 7);
    node_shared.define_data(rt, error_object, "code", node_shared.text_value(rt, "ABORT_ERR"), 7);
    const options = define.argument(call, 1);
    if (value_module.is_object(options)) {
        if (try object.has_property(rt, options, define.key_of(rt, "cause"))) {
            const cause = try property(rt, options, "cause");
            node_shared.define_data(rt, error_object, "cause", cause, 7);
        }
    }
    return node_shared.finish_construct(made, error_object);
}

//
// The ERR_THROTTLED constructor standing in for node:internal/errors': counts its
// constructions in the recorded state in its slot, and makes an error with node's name,
// code and message for a dropped call.
//
fn fake_throttled_error(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const recorded = node_shared.state_of(call);
    const count = try node_shared.state_get(rt, recorded, "throttledErrorCount");
    const next = value_module.to_number_unchecked(count) + 1;
    node_shared.state_set(rt, recorded, "throttledErrorCount", value_module.from_number(next));
    const error_object = object.create_plain_object(rt);
    const message = node_shared.text_value(rt, "The call was dropped by the throttled function");
    node_shared.define_data(rt, error_object, "message", message, 7);
    node_shared.define_data(rt, error_object, "name", node_shared.text_value(rt, "Error"), 7);
    const code = node_shared.text_value(rt, "ERR_THROTTLED");
    node_shared.define_data(rt, error_object, "code", code, 7);
    return node_shared.finish_construct(made, error_object);
}

//
// The refresh method of a fake timeout handle, counting in the handle's record.
//
fn fake_refresh(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const record = node_shared.state_of(call);
    const count = try node_shared.state_get(rt, record, "refreshCount");
    const next = value_module.to_number_unchecked(count) + 1;
    node_shared.state_set(rt, record, "refreshCount", value_module.from_number(next));
    return node_shared.state_get(rt, record, "handle");
}

//
// The ref method of a fake timeout handle, counting in the handle's record.
//
fn fake_ref(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const record = node_shared.state_of(call);
    const count = try node_shared.state_get(rt, record, "refCount");
    const next = value_module.to_number_unchecked(count) + 1;
    node_shared.state_set(rt, record, "refCount", value_module.from_number(next));
    return node_shared.state_get(rt, record, "handle");
}

//
// The unref method of a fake timeout handle, counting in the handle's record.
//
fn fake_unref(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const record = node_shared.state_of(call);
    const count = try node_shared.state_get(rt, record, "unrefCount");
    const next = value_module.to_number_unchecked(count) + 1;
    node_shared.state_set(rt, record, "unrefCount", value_module.from_number(next));
    return node_shared.state_get(rt, record, "handle");
}

//
// The setTimeout standing in for node:timers': records the callback and delay in a new
// timer record, makes a handle object with refresh, ref and unref methods counting in
// that record, and returns the handle.
//
fn fake_set_timeout(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const recorded = node_shared.state_of(call);
    const record = node_shared.make_state(rt);
    node_shared.state_set(rt, record, "callback", define.argument(call, 0));
    node_shared.state_set(rt, record, "delay", define.argument(call, 1));
    node_shared.state_set(rt, record, "refreshCount", value_module.from_number(0));
    node_shared.state_set(rt, record, "refCount", value_module.from_number(0));
    node_shared.state_set(rt, record, "unrefCount", value_module.from_number(0));
    const handle = object.create_plain_object(rt);
    node_shared.state_set(rt, record, "handle", handle);
    const refresh = node_shared.make_plain_function(rt, fake_refresh, "refresh", 0, record);
    const ref = node_shared.make_plain_function(rt, fake_ref, "ref", 0, record);
    const unref = node_shared.make_plain_function(rt, fake_unref, "unref", 0, record);
    node_shared.define_data(rt, handle, "refresh", refresh, 7);
    node_shared.define_data(rt, handle, "ref", ref, 7);
    node_shared.define_data(rt, handle, "unref", unref, 7);
    const timers = try node_shared.state_get(rt, recorded, "timers");
    array_module.append(rt, timers, record);
    return handle;
}

//
// The clearTimeout standing in for node:timers': records the handle it was given.
//
fn fake_clear_timeout(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const recorded = node_shared.state_of(call);
    const cleared = try node_shared.state_get(rt, recorded, "cleared");
    array_module.append(rt, cleared, define.argument(call, 0));
    return undefined_value;
}

//
// The addAbortListener standing in for node:events': records the signal and listener
// and counts its calls.
//
fn fake_add_abort_listener(
    rt: *Runtime,
    call: *const define.NativeCall,
) runtime_state.Thrown!Value {
    const recorded = node_shared.state_of(call);
    node_shared.state_set(rt, recorded, "listenerSignal", define.argument(call, 0));
    node_shared.state_set(rt, recorded, "listener", define.argument(call, 1));
    const count = try node_shared.state_get(rt, recorded, "listenerCount");
    const next = value_module.to_number_unchecked(count) + 1;
    node_shared.state_set(rt, recorded, "listenerCount", value_module.from_number(next));
    return undefined_value;
}

//
// Makes the fixture a test runs against: the recorded state the fakes write to, the
// module state holding the fakes the way evaluate_throttle holds its dependencies, and
// the throttle function made from it, in a state object under recorded, moduleState and
// throttle.
//
fn make_fixture(rt: *Runtime) !Value {
    const recorded = node_shared.make_state(rt);
    node_shared.state_set(rt, recorded, "validatorCalls", node_shared.make_array(rt));
    node_shared.state_set(rt, recorded, "getterCalls", node_shared.make_array(rt));
    node_shared.state_set(rt, recorded, "timers", node_shared.make_array(rt));
    node_shared.state_set(rt, recorded, "cleared", node_shared.make_array(rt));
    node_shared.state_set(rt, recorded, "abortErrorCount", value_module.from_number(0));
    node_shared.state_set(rt, recorded, "throttledErrorCount", value_module.from_number(0));
    node_shared.state_set(rt, recorded, "listenerCount", value_module.from_number(0));
    node_shared.state_set(rt, recorded, "listener", undefined_value);
    node_shared.state_set(rt, recorded, "listenerSignal", undefined_value);
    const state = node_shared.make_state(rt);
    const abort_error = node_shared.make_plain_function(
        rt,
        fake_abort_error,
        "AbortError",
        0,
        recorded,
    );
    node_shared.state_set(rt, state, "AbortError", abort_error);
    const throttled_error = node_shared.make_plain_function(
        rt,
        fake_throttled_error,
        "ERR_THROTTLED",
        0,
        recorded,
    );
    node_shared.state_set(rt, state, "ERR_THROTTLED", throttled_error);
    const validator_names = [_][]const u8{
        "validateAbortSignal", "validateBoolean", "validateFunction",
        "validateInteger",     "validateObject",  "validateOneOf",
    };
    for (validator_names) |name| {
        const held = node_shared.make_state(rt);
        node_shared.state_set(rt, held, "name", node_shared.text_value(rt, name));
        node_shared.state_set(rt, held, "recorded", recorded);
        const made = node_shared.make_plain_function(rt, fake_validator, name, 2, held);
        node_shared.state_set(rt, state, name, made);
    }
    const add_listener = node_shared.make_plain_function(
        rt,
        fake_add_abort_listener,
        "addAbortListener",
        2,
        recorded,
    );
    node_shared.state_set(rt, state, "addAbortListener", add_listener);
    const set_timeout = node_shared.make_plain_function(
        rt,
        fake_set_timeout,
        "setTimeout",
        2,
        recorded,
    );
    node_shared.state_set(rt, state, "setTimeout", set_timeout);
    const clear_timeout = node_shared.make_plain_function(
        rt,
        fake_clear_timeout,
        "clearTimeout",
        1,
        recorded,
    );
    node_shared.state_set(rt, state, "clearTimeout", clear_timeout);
    const fixture = node_shared.make_state(rt);
    node_shared.state_set(rt, fixture, "recorded", recorded);
    node_shared.state_set(rt, fixture, "moduleState", state);
    node_shared.state_set(rt, fixture, "throttle", node_throttle.create_throttle(rt, state));
    return fixture;
}

//
// The function a test throttles: records each call's this and arguments in its state,
// throws the error the state holds when it is set to throw, and otherwise returns the
// result the state holds.
//
fn work_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const held = node_shared.state_of(call);
    const calls = try node_shared.state_get(rt, held, "calls");
    const record = node_shared.make_state(rt);
    node_shared.state_set(rt, record, "this", call.this);
    const args = array_module.create_array_from(rt, call.arguments);
    node_shared.state_set(rt, record, "args", args);
    array_module.append(rt, calls, record);
    const should_throw = try node_shared.state_get(rt, held, "shouldThrow");
    if (should_throw == value_module.true_value) {
        const error_value = try node_shared.state_get(rt, held, "errorValue");
        return runtime_state.throw_value(rt, error_value);
    }
    return node_shared.state_get(rt, held, "result");
}

//
// Makes a function to throttle, named `name` with length `length`, returning `result`,
// and returns its state object, holding the function under fn and its calls under calls.
//
fn make_work(rt: *Runtime, name: []const u8, length: u32, result: Value) Value {
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "calls", node_shared.make_array(rt));
    node_shared.state_set(rt, held, "result", result);
    node_shared.state_set(rt, held, "errorValue", undefined_value);
    node_shared.state_set(rt, held, "shouldThrow", value_module.false_value);
    const made = node_shared.make_plain_function(rt, work_body, name, length, held);
    node_shared.state_set(rt, held, "fn", made);
    return held;
}

//
// Returns how many times the work function has been called.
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
    return array_module.dense_elements_of(calls)[index];
}

//
// Makes an options object holding `fields` as its own enumerable properties.
//
fn make_options(rt: *Runtime, fields: []const OptionField) Value {
    const made = object.create_plain_object(rt);
    for (fields) |field| {
        node_shared.define_data(rt, made, field.name, field.value, 7);
    }
    return made;
}

//
// A getter for an options property: records the option's name in the recorded state's
// getterCalls and returns the value its slot holds.
//
fn option_getter(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const held = node_shared.state_of(call);
    const recorded = try node_shared.state_get(rt, held, "recorded");
    const calls = try node_shared.state_get(rt, recorded, "getterCalls");
    const name = try node_shared.state_get(rt, held, "name");
    array_module.append(rt, calls, name);
    return node_shared.state_get(rt, held, "value");
}

//
// Defines option `name` on `options` as a getter recording its read and giving `value`.
//
fn define_option_getter(
    rt: *Runtime,
    options: Value,
    name: []const u8,
    recorded: Value,
    value: Value,
) void {
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "name", node_shared.text_value(rt, name));
    node_shared.state_set(rt, held, "recorded", recorded);
    node_shared.state_set(rt, held, "value", value);
    const getter = define.create_function(rt, option_getter, define.key_of(rt, "get"), 0);
    define.slots_of(getter)[0] = held;
    object.define_accessor_with_attributes(
        rt,
        options,
        define.key_of(rt, name),
        getter,
        undefined_value,
        7,
    );
}

//
// Makes a signal object with the given aborted flag and reason.
//
fn make_signal(rt: *Runtime, aborted: bool, reason: Value) Value {
    const made = object.create_plain_object(rt);
    var aborted_value = value_module.false_value;
    if (aborted) {
        aborted_value = value_module.true_value;
    }
    node_shared.define_data(rt, made, "aborted", aborted_value, 7);
    node_shared.define_data(rt, made, "reason", reason, 7);
    return made;
}

//
// Returns the record of fake timer `index`.
//
fn timer_record(rt: *Runtime, recorded: Value, index: u64) !Value {
    const timers = try node_shared.state_get(rt, recorded, "timers");
    return array_module.dense_elements_of(timers)[index];
}

//
// Returns how many fake timers have been made.
//
fn timer_count(rt: *Runtime, recorded: Value) !u64 {
    const timers = try node_shared.state_get(rt, recorded, "timers");
    return array_module.length_of(timers);
}

//
// Fires fake timer `index`, calling its callback with no arguments as the timer would.
//
fn fire_timer(rt: *Runtime, recorded: Value, index: u64) !void {
    const record = try timer_record(rt, recorded, index);
    const callback = try node_shared.state_get(rt, record, "callback");
    _ = try function.call(rt, callback, undefined_value, &.{});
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

test "the throttle function and a throttled function carry node's properties" {
    //
    // throttle is a plain function named throttle of length 3, and a throttled function
    // takes fn's length and name, cancel, hasImmediateCapacity, ref and unref
    // enumerable, pending and activeCount as non-enumerable, non-configurable getters
    // named get, and pendingCount as the same kind of accessor whose getter is the
    // plain pendingCount function, in node's own-keys order.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const throttle = try node_shared.state_get(rt, fixture, "throttle");
    try expect_text(rt, try property(rt, throttle, "name"), "throttle");
    try testing.expectEqual(
        value_module.from_number(3),
        try property(rt, throttle, "length"),
    );
    try testing.expect(object.is_constructor(throttle));
    const work = make_work(rt, "work", 2, value_module.from_number(7));
    const fn_value = try node_shared.state_get(rt, work, "fn");
    const throttled = try function.call(rt, throttle, undefined_value, &.{
        fn_value,
        value_module.from_number(2),
        value_module.from_number(100),
    });
    try testing.expect(object.is_callable(throttled));
    try testing.expect(object.is_constructor(throttled));
    try expect_text(rt, try property(rt, throttled, "name"), "work");
    try testing.expectEqual(
        value_module.from_number(2),
        try property(rt, throttled, "length"),
    );
    try expect_data_descriptor(
        try descriptor_of(rt, throttled, "length"),
        value_module.from_number(2),
        false,
        false,
        true,
    );
    const helper_names = [_][]const u8{ "cancel", "hasImmediateCapacity", "ref", "unref" };
    for (helper_names) |name| {
        const helper = try property(rt, throttled, name);
        try expect_data_descriptor(
            try descriptor_of(rt, throttled, name),
            helper,
            true,
            true,
            true,
        );
        try expect_text(rt, try property(rt, helper, "name"), name);
        try testing.expect(object.is_constructor(helper));
        try testing.expect(value_module.is_object(try property(rt, helper, "prototype")));
    }
    try testing.expectEqual(
        value_module.from_number(1),
        try property(rt, try property(rt, throttled, "cancel"), "length"),
    );
    const getter_names = [_][]const u8{ "pending", "activeCount" };
    for (getter_names) |name| {
        const descriptor = try descriptor_of(rt, throttled, name);
        try testing.expect(object.is_accessor_descriptor(&descriptor));
        try testing.expectEqual(undefined_value, descriptor.setter);
        const fields = object.descriptor_field;
        try testing.expect(descriptor.fields & fields.enumerable == 0);
        try testing.expect(descriptor.fields & fields.configurable == 0);
        try expect_text(rt, try property(rt, descriptor.getter, "name"), "get");
        try testing.expect(!object.is_constructor(descriptor.getter));
        try testing.expectEqual(undefined_value, try property(rt, descriptor.getter, "prototype"));
    }
    const pending_count = try descriptor_of(rt, throttled, "pendingCount");
    try testing.expect(object.is_accessor_descriptor(&pending_count));
    try testing.expectEqual(undefined_value, pending_count.setter);
    const fields = object.descriptor_field;
    try testing.expect(pending_count.fields & fields.enumerable == 0);
    try testing.expect(pending_count.fields & fields.configurable == 0);
    try expect_text(rt, try property(rt, pending_count.getter, "name"), "pendingCount");
    try testing.expect(object.is_constructor(pending_count.getter));
    try testing.expect(value_module.is_object(try property(rt, pending_count.getter, "prototype")));
    const keys = try object.own_property_keys(rt, throttled);
    const expected_keys = [_][]const u8{
        "length",       "name",   "prototype", "cancel",
        "hasImmediateCapacity",   "ref",       "unref",
        "pending",      "pendingCount",        "activeCount",
    };
    try testing.expectEqual(
        @as(u64, @intCast(expected_keys.len)),
        @as(u64, @intCast(object.keys_of(keys).len)),
    );
    for (expected_keys, 0..) |name, index| {
        try expect_text(rt, object.key_to_value(rt, object.keys_of(keys)[index]), name);
    }
    try testing.expectEqual(value_module.null_value, try property(rt, throttled, "pending"));
    try testing.expectEqual(
        value_module.from_number(0),
        try property(rt, throttled, "pendingCount"),
    );
    try testing.expectEqual(
        value_module.from_number(0),
        try property(rt, throttled, "activeCount"),
    );
    const capacity = try property(rt, throttled, "hasImmediateCapacity");
    try testing.expectEqual(
        value_module.true_value,
        try function.call(rt, capacity, undefined_value, &.{}),
    );
}

test "validation runs in node's order and reads the options once each" {
    //
    // The validators run fn, limit, interval, options, concurrency, maxPending,
    // overflow, signal, strict, and the option getters are read concurrency, maxPending,
    // overflow, signal, strict.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const recorded = try node_shared.state_get(rt, fixture, "recorded");
    const throttle = try node_shared.state_get(rt, fixture, "throttle");
    const work = make_work(rt, "work", 1, undefined_value);
    const fn_value = try node_shared.state_get(rt, work, "fn");
    const signal = make_signal(rt, false, undefined_value);
    const options = object.create_plain_object(rt);
    define_option_getter(rt, options, "concurrency", recorded, value_module.from_number(2));
    define_option_getter(rt, options, "maxPending", recorded, value_module.from_number(3));
    define_option_getter(rt, options, "overflow", recorded, node_shared.text_value(rt, "drop"));
    define_option_getter(rt, options, "signal", recorded, signal);
    define_option_getter(rt, options, "strict", recorded, value_module.true_value);
    _ = try function.call(rt, throttle, undefined_value, &.{
        fn_value,
        value_module.from_number(2),
        value_module.from_number(100),
        options,
    });
    const validator_calls = try node_shared.state_get(rt, recorded, "validatorCalls");
    try expect_text_list(rt, validator_calls, &.{
        "validateFunction:fn",
        "validateInteger:limit",
        "validateInteger:interval",
        "validateObject:options",
        "validateInteger:options.concurrency",
        "validateInteger:options.maxPending",
        "validateOneOf:options.overflow",
        "validateAbortSignal:options.signal",
        "validateBoolean:options.strict",
    });
    const getter_calls = try node_shared.state_get(rt, recorded, "getterCalls");
    try expect_text_list(rt, getter_calls, &.{
        "concurrency",
        "maxPending",
        "overflow",
        "signal",
        "strict",
    });
    try testing.expectEqual(@as(f64, 1), try state_number(rt, recorded, "listenerCount"));
    const listener = try node_shared.state_get(rt, recorded, "listener");
    try expect_text(rt, try property(rt, listener, "name"), "abort");
}

test "Infinity bounds skip their validators and wrong arguments throw" {
    //
    // The defaults and an explicit Infinity for concurrency and maxPending are not
    // validated, and a wrong fn, limit, interval, options, concurrency, maxPending,
    // overflow, signal or strict throws from its validator.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const recorded = try node_shared.state_get(rt, fixture, "recorded");
    const throttle = try node_shared.state_get(rt, fixture, "throttle");
    const work = make_work(rt, "work", 1, undefined_value);
    const fn_value = try node_shared.state_get(rt, work, "fn");
    const infinity = value_module.from_number(std.math.inf(f64));
    const options = make_options(rt, &.{
        .{
            .name = "concurrency",
            .value = infinity,
        },
        .{
            .name = "maxPending",
            .value = infinity,
        },
    });
    _ = try function.call(rt, throttle, undefined_value, &.{
        fn_value,
        value_module.from_number(1),
        value_module.from_number(10),
        options,
    });
    const validator_calls = try node_shared.state_get(rt, recorded, "validatorCalls");
    try expect_text_list(rt, validator_calls, &.{
        "validateFunction:fn",
        "validateInteger:limit",
        "validateInteger:interval",
        "validateObject:options",
        "validateOneOf:options.overflow",
        "validateAbortSignal:options.signal",
        "validateBoolean:options.strict",
    });
    const bad_options = [_]Value{
        make_options(rt, &.{.{
            .name = "concurrency",
            .value = value_module.from_number(0),
        }}),
        make_options(rt, &.{.{
            .name = "concurrency",
            .value = value_module.from_number(-std.math.inf(f64)),
        }}),
        make_options(rt, &.{.{
            .name = "maxPending",
            .value = value_module.from_number(-1),
        }}),
        make_options(rt, &.{.{
            .name = "maxPending",
            .value = value_module.from_number(1.5),
        }}),
        make_options(rt, &.{.{
            .name = "overflow",
            .value = node_shared.text_value(rt, "wait"),
        }}),
        make_options(rt, &.{.{
            .name = "signal",
            .value = object.create_plain_object(rt),
        }}),
        make_options(rt, &.{.{
            .name = "strict",
            .value = value_module.from_number(1),
        }}),
    };
    for (bad_options) |bad| {
        const outcome = test_runtime.outcome_of(rt, function.call(rt, throttle, undefined_value, &.{
            fn_value,
            value_module.from_number(1),
            value_module.from_number(10),
            bad,
        }));
        try test_runtime.expect_thrown(rt, outcome, "TypeError");
    }
    const bad_calls = [_][]const Value{
        &.{ value_module.from_number(1), value_module.from_number(1), value_module.from_number(1) },
        &.{ fn_value, value_module.from_number(0), value_module.from_number(1) },
        &.{ fn_value, value_module.from_number(1.5), value_module.from_number(1) },
        &.{ fn_value, value_module.from_number(1), value_module.from_number(-1) },
        &.{ fn_value, value_module.from_number(1), value_module.from_number(2147483648) },
        &.{
            fn_value,
            value_module.from_number(1),
            value_module.from_number(1),
            value_module.null_value,
        },
        &.{
            fn_value,
            value_module.from_number(1),
            value_module.from_number(1),
            node_shared.make_array(rt),
        },
    };
    for (bad_calls) |arguments| {
        const outcome = test_runtime.outcome_of(
            rt,
            function.call(rt, throttle, undefined_value, arguments),
        );
        try test_runtime.expect_thrown(rt, outcome, "TypeError");
    }
}

test "the window queues calls past the limit and cancel resets it" {
    //
    // With a limit of one in a long window the first call invokes at once, the next two
    // queue behind one timer, pending is the most recent queued promise, and cancel
    // rejects the queued calls, clears the timer and resets the window so the next call
    // invokes at once. The active count falls once the first call's promise settles.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const recorded = try node_shared.state_get(rt, fixture, "recorded");
    const throttle = try node_shared.state_get(rt, fixture, "throttle");
    const work = make_work(rt, "work", 1, value_module.from_number(5));
    const fn_value = try node_shared.state_get(rt, work, "fn");
    const throttled = try function.call(rt, throttle, undefined_value, &.{
        fn_value,
        value_module.from_number(1),
        value_module.from_number(10000),
    });
    const first = try function.call(rt, throttled, undefined_value, &.{
        value_module.from_number(1),
    });
    try testing.expectEqual(@as(u64, 1), try work_count(rt, work));
    const call = try work_call(rt, work, 0);
    try testing.expectEqual(throttled, try node_shared.state_get(rt, call, "this"));
    try testing.expectEqual(
        value_module.from_number(1),
        try property(rt, throttled, "activeCount"),
    );
    const second = try function.call(rt, throttled, undefined_value, &.{
        value_module.from_number(2),
    });
    const third = try function.call(rt, throttled, undefined_value, &.{
        value_module.from_number(3),
    });
    try expect_pending(second);
    try expect_pending(third);
    try testing.expectEqual(third, try property(rt, throttled, "pending"));
    try testing.expectEqual(
        value_module.from_number(2),
        try property(rt, throttled, "pendingCount"),
    );
    try testing.expectEqual(@as(u64, 1), try timer_count(rt, recorded));
    const record = try timer_record(rt, recorded, 0);
    const delay = try state_number(rt, record, "delay");
    try testing.expect(delay > 9000);
    try testing.expect(delay <= 10000);
    const callback = try node_shared.state_get(rt, record, "callback");
    try expect_text(rt, try property(rt, callback, "name"), "onTimeout");
    const capacity = try property(rt, throttled, "hasImmediateCapacity");
    try testing.expectEqual(
        value_module.false_value,
        try function.call(rt, capacity, undefined_value, &.{}),
    );
    const cancel = try property(rt, throttled, "cancel");
    const reason = object.create_plain_object(rt);
    _ = try function.call(rt, cancel, undefined_value, &.{reason});
    const rejected = try expect_rejected(second);
    try expect_text(rt, try property(rt, rejected, "name"), "AbortError");
    try testing.expectEqual(reason, try property(rt, rejected, "cause"));
    try testing.expectEqual(rejected, try expect_rejected(third));
    const cleared = try node_shared.state_get(rt, recorded, "cleared");
    try testing.expectEqual(@as(u64, 1), array_module.length_of(cleared));
    try testing.expectEqual(value_module.null_value, try property(rt, throttled, "pending"));
    try testing.expectEqual(@as(?Value, null), promise.run_jobs(rt));
    try expect_fulfilled(first, value_module.from_number(5));
    try testing.expectEqual(
        value_module.from_number(0),
        try property(rt, throttled, "activeCount"),
    );
    const fourth = try function.call(rt, throttled, undefined_value, &.{
        value_module.from_number(4),
    });
    try testing.expectEqual(@as(u64, 2), try work_count(rt, work));
    try testing.expectEqual(@as(?Value, null), promise.run_jobs(rt));
    try expect_fulfilled(fourth, value_module.from_number(5));
}

test "a queued call drains when the window ends" {
    //
    // A call queued behind a short window invokes when the timeout fires after the
    // window has ended, in both the window and strict limiters.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const recorded = try node_shared.state_get(rt, fixture, "recorded");
    const throttle = try node_shared.state_get(rt, fixture, "throttle");
    const work = make_work(rt, "work", 1, value_module.from_number(5));
    const fn_value = try node_shared.state_get(rt, work, "fn");
    const throttled = try function.call(rt, throttle, undefined_value, &.{
        fn_value,
        value_module.from_number(1),
        value_module.from_number(20),
    });
    _ = try function.call(rt, throttled, undefined_value, &.{value_module.from_number(1)});
    const second = try function.call(rt, throttled, undefined_value, &.{
        value_module.from_number(2),
    });
    try expect_pending(second);
    platform_module.sleep_nanoseconds(&rt.platform, 40_000_000);
    try fire_timer(rt, recorded, 0);
    try testing.expectEqual(@as(u64, 2), try work_count(rt, work));
    try testing.expectEqual(@as(?Value, null), promise.run_jobs(rt));
    try expect_fulfilled(second, value_module.from_number(5));
    const options = make_options(rt, &.{.{
        .name = "strict",
        .value = value_module.true_value,
    }});
    const strict_throttled = try function.call(rt, throttle, undefined_value, &.{
        fn_value,
        value_module.from_number(1),
        value_module.from_number(20),
        options,
    });
    _ = try function.call(rt, strict_throttled, undefined_value, &.{
        value_module.from_number(3),
    });
    const fourth = try function.call(rt, strict_throttled, undefined_value, &.{
        value_module.from_number(4),
    });
    try expect_pending(fourth);
    platform_module.sleep_nanoseconds(&rt.platform, 40_000_000);
    try fire_timer(rt, recorded, 1);
    try testing.expectEqual(@as(u64, 4), try work_count(rt, work));
    try testing.expectEqual(@as(?Value, null), promise.run_jobs(rt));
    try expect_fulfilled(fourth, value_module.from_number(5));
}

test "concurrency queues calls until an active call settles" {
    //
    // With concurrency one, a second call queues with no timer while the first is
    // active, and drains when the first call's result promise settles.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const recorded = try node_shared.state_get(rt, fixture, "recorded");
    const throttle = try node_shared.state_get(rt, fixture, "throttle");
    const first_result = promise.create_intrinsic_promise(rt);
    const work = make_work(rt, "work", 1, first_result);
    const fn_value = try node_shared.state_get(rt, work, "fn");
    const options = make_options(rt, &.{.{
        .name = "concurrency",
        .value = value_module.from_number(1),
    }});
    const throttled = try function.call(rt, throttle, undefined_value, &.{
        fn_value,
        value_module.from_number(10),
        value_module.from_number(10000),
        options,
    });
    const first = try function.call(rt, throttled, undefined_value, &.{
        value_module.from_number(1),
    });
    const second_result = promise.create_intrinsic_promise(rt);
    node_shared.state_set(rt, work, "result", second_result);
    const second = try function.call(rt, throttled, undefined_value, &.{
        value_module.from_number(2),
    });
    try expect_pending(first);
    try expect_pending(second);
    try testing.expectEqual(@as(u64, 1), try work_count(rt, work));
    try testing.expectEqual(@as(u64, 0), try timer_count(rt, recorded));
    try testing.expectEqual(
        value_module.from_number(1),
        try property(rt, throttled, "activeCount"),
    );
    try testing.expectEqual(
        value_module.from_number(1),
        try property(rt, throttled, "pendingCount"),
    );
    const capacity = try property(rt, throttled, "hasImmediateCapacity");
    try testing.expectEqual(
        value_module.false_value,
        try function.call(rt, capacity, undefined_value, &.{}),
    );
    promise.fulfill_promise(rt, first_result, value_module.from_number(11));
    try testing.expectEqual(@as(?Value, null), promise.run_jobs(rt));
    try expect_fulfilled(first, value_module.from_number(11));
    try testing.expectEqual(@as(u64, 2), try work_count(rt, work));
    try testing.expectEqual(
        value_module.from_number(0),
        try property(rt, throttled, "pendingCount"),
    );
    promise.fulfill_promise(rt, second_result, value_module.from_number(12));
    try testing.expectEqual(@as(?Value, null), promise.run_jobs(rt));
    try expect_fulfilled(second, value_module.from_number(12));
    try testing.expectEqual(
        value_module.from_number(0),
        try property(rt, throttled, "activeCount"),
    );
}

test "overflow drop and maxPending drop calls with ERR_THROTTLED" {
    //
    // With overflow drop, a call past the limit rejects with ERR_THROTTLED and is
    // marked handled; with maxPending, calls queue up to the bound and the next drops,
    // and maxPending of zero drops every call that cannot invoke at once.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const recorded = try node_shared.state_get(rt, fixture, "recorded");
    const throttle = try node_shared.state_get(rt, fixture, "throttle");
    const work = make_work(rt, "work", 1, value_module.from_number(5));
    const fn_value = try node_shared.state_get(rt, work, "fn");
    const drop_options = make_options(rt, &.{.{
        .name = "overflow",
        .value = node_shared.text_value(rt, "drop"),
    }});
    const dropping = try function.call(rt, throttle, undefined_value, &.{
        fn_value,
        value_module.from_number(1),
        value_module.from_number(10000),
        drop_options,
    });
    _ = try function.call(rt, dropping, undefined_value, &.{});
    const dropped = try function.call(rt, dropping, undefined_value, &.{});
    const dropped_reason = try expect_rejected(dropped);
    try expect_text(rt, try property(rt, dropped_reason, "name"), "Error");
    try expect_text(rt, try property(rt, dropped_reason, "code"), "ERR_THROTTLED");
    try expect_text(
        rt,
        try property(rt, dropped_reason, "message"),
        "The call was dropped by the throttled function",
    );
    try testing.expectEqual(@as(u64, 1), promise.promise_of(dropped).is_handled);
    try testing.expectEqual(
        value_module.from_number(0),
        try property(rt, dropping, "pendingCount"),
    );
    const bounded_options = make_options(rt, &.{.{
        .name = "maxPending",
        .value = value_module.from_number(1),
    }});
    const bounded = try function.call(rt, throttle, undefined_value, &.{
        fn_value,
        value_module.from_number(1),
        value_module.from_number(10000),
        bounded_options,
    });
    _ = try function.call(rt, bounded, undefined_value, &.{});
    const queued = try function.call(rt, bounded, undefined_value, &.{});
    try expect_pending(queued);
    const over = try function.call(rt, bounded, undefined_value, &.{});
    const over_reason = try expect_rejected(over);
    try expect_text(rt, try property(rt, over_reason, "code"), "ERR_THROTTLED");
    const zero_options = make_options(rt, &.{.{
        .name = "maxPending",
        .value = value_module.from_number(0),
    }});
    const zero = try function.call(rt, throttle, undefined_value, &.{
        fn_value,
        value_module.from_number(1),
        value_module.from_number(10000),
        zero_options,
    });
    _ = try function.call(rt, zero, undefined_value, &.{});
    const zero_dropped = try function.call(rt, zero, undefined_value, &.{});
    _ = try expect_rejected(zero_dropped);
    try testing.expectEqual(@as(f64, 3), try state_number(rt, recorded, "throttledErrorCount"));
    const cancel = try property(rt, bounded, "cancel");
    _ = try function.call(rt, cancel, undefined_value, &.{});
    _ = try expect_rejected(queued);
}

test "the strict limiter counts invocations in a rolling interval" {
    //
    // With strict and a limit of two, two calls invoke, the third queues behind a
    // timer for when the oldest tick leaves the interval, and cancel resets the ticks.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const recorded = try node_shared.state_get(rt, fixture, "recorded");
    const throttle = try node_shared.state_get(rt, fixture, "throttle");
    const work = make_work(rt, "work", 1, value_module.from_number(5));
    const fn_value = try node_shared.state_get(rt, work, "fn");
    const options = make_options(rt, &.{.{
        .name = "strict",
        .value = value_module.true_value,
    }});
    const throttled = try function.call(rt, throttle, undefined_value, &.{
        fn_value,
        value_module.from_number(2),
        value_module.from_number(10000),
        options,
    });
    _ = try function.call(rt, throttled, undefined_value, &.{});
    const capacity = try property(rt, throttled, "hasImmediateCapacity");
    try testing.expectEqual(
        value_module.true_value,
        try function.call(rt, capacity, undefined_value, &.{}),
    );
    _ = try function.call(rt, throttled, undefined_value, &.{});
    try testing.expectEqual(@as(u64, 2), try work_count(rt, work));
    try testing.expectEqual(
        value_module.false_value,
        try function.call(rt, capacity, undefined_value, &.{}),
    );
    const third = try function.call(rt, throttled, undefined_value, &.{});
    try expect_pending(third);
    try testing.expectEqual(@as(u64, 1), try timer_count(rt, recorded));
    const record = try timer_record(rt, recorded, 0);
    const delay = try state_number(rt, record, "delay");
    try testing.expect(delay > 9000);
    try testing.expect(delay <= 10000);
    const cancel = try property(rt, throttled, "cancel");
    _ = try function.call(rt, cancel, undefined_value, &.{});
    const cancelled = try expect_rejected(third);
    try testing.expect(!try object.has_property(rt, cancelled, define.key_of(rt, "cause")));
    try testing.expectEqual(@as(?Value, null), promise.run_jobs(rt));
    _ = try function.call(rt, throttled, undefined_value, &.{});
    try testing.expectEqual(@as(u64, 3), try work_count(rt, work));
}

test "an interval of zero never holds a call back" {
    //
    // With interval zero, every call invokes at once in both limiters, because the
    // window has always ended and every strict tick is old enough.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const throttle = try node_shared.state_get(rt, fixture, "throttle");
    const work = make_work(rt, "work", 1, value_module.from_number(5));
    const fn_value = try node_shared.state_get(rt, work, "fn");
    const throttled = try function.call(rt, throttle, undefined_value, &.{
        fn_value,
        value_module.from_number(1),
        value_module.from_number(0),
    });
    _ = try function.call(rt, throttled, undefined_value, &.{});
    _ = try function.call(rt, throttled, undefined_value, &.{});
    try testing.expectEqual(@as(u64, 2), try work_count(rt, work));
    const options = make_options(rt, &.{.{
        .name = "strict",
        .value = value_module.true_value,
    }});
    const strict_throttled = try function.call(rt, throttle, undefined_value, &.{
        fn_value,
        value_module.from_number(1),
        value_module.from_number(0),
        options,
    });
    _ = try function.call(rt, strict_throttled, undefined_value, &.{});
    _ = try function.call(rt, strict_throttled, undefined_value, &.{});
    try testing.expectEqual(@as(u64, 4), try work_count(rt, work));
    try testing.expectEqual(@as(?Value, null), promise.run_jobs(rt));
}

test "an aborted signal rejects queued and later calls with one error" {
    //
    // The abort listener rejects the queued call with an AbortError holding the
    // signal's reason as cause and clears the timer, the active call still settles,
    // and later calls reject with the same error without invoking fn.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const recorded = try node_shared.state_get(rt, fixture, "recorded");
    const throttle = try node_shared.state_get(rt, fixture, "throttle");
    const result = promise.create_intrinsic_promise(rt);
    const work = make_work(rt, "work", 1, result);
    const fn_value = try node_shared.state_get(rt, work, "fn");
    const reason = object.create_plain_object(rt);
    const signal = make_signal(rt, false, reason);
    const options = make_options(rt, &.{.{
        .name = "signal",
        .value = signal,
    }});
    const throttled = try function.call(rt, throttle, undefined_value, &.{
        fn_value,
        value_module.from_number(1),
        value_module.from_number(10000),
        options,
    });
    const first = try function.call(rt, throttled, undefined_value, &.{});
    const second = try function.call(rt, throttled, undefined_value, &.{});
    try expect_pending(second);
    const capacity = try property(rt, throttled, "hasImmediateCapacity");
    node_shared.define_data(rt, signal, "aborted", value_module.true_value, 7);
    try testing.expectEqual(
        value_module.false_value,
        try function.call(rt, capacity, undefined_value, &.{}),
    );
    const listener = try node_shared.state_get(rt, recorded, "listener");
    _ = try function.call(rt, listener, signal, &.{});
    const rejected = try expect_rejected(second);
    try expect_text(rt, try property(rt, rejected, "name"), "AbortError");
    try testing.expectEqual(reason, try property(rt, rejected, "cause"));
    const cleared = try node_shared.state_get(rt, recorded, "cleared");
    try testing.expectEqual(@as(u64, 1), array_module.length_of(cleared));
    const third = try function.call(rt, throttled, undefined_value, &.{});
    try testing.expectEqual(rejected, try expect_rejected(third));
    try testing.expectEqual(@as(u64, 1), try work_count(rt, work));
    promise.fulfill_promise(rt, result, value_module.from_number(9));
    try testing.expectEqual(@as(?Value, null), promise.run_jobs(rt));
    try expect_fulfilled(first, value_module.from_number(9));
    try testing.expectEqual(
        value_module.from_number(0),
        try property(rt, throttled, "activeCount"),
    );
    try testing.expectEqual(@as(f64, 1), try state_number(rt, recorded, "abortErrorCount"));
}

test "aborting without the listener and an already aborted signal" {
    //
    // A call after the signal aborted, with no listener run, aborts the throttled
    // function and rejects the queued and new calls; a reason of undefined gives an
    // AbortError with no cause. An already aborted signal throws at creation with the
    // reason as cause, even when it is undefined, and registers no listener.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const recorded = try node_shared.state_get(rt, fixture, "recorded");
    const throttle = try node_shared.state_get(rt, fixture, "throttle");
    const work = make_work(rt, "work", 1, value_module.from_number(5));
    const fn_value = try node_shared.state_get(rt, work, "fn");
    const signal = make_signal(rt, false, undefined_value);
    const options = make_options(rt, &.{.{
        .name = "signal",
        .value = signal,
    }});
    const throttled = try function.call(rt, throttle, undefined_value, &.{
        fn_value,
        value_module.from_number(1),
        value_module.from_number(10000),
        options,
    });
    _ = try function.call(rt, throttled, undefined_value, &.{});
    const queued = try function.call(rt, throttled, undefined_value, &.{});
    node_shared.define_data(rt, signal, "aborted", value_module.true_value, 7);
    const later = try function.call(rt, throttled, undefined_value, &.{});
    const rejected = try expect_rejected(queued);
    try testing.expectEqual(rejected, try expect_rejected(later));
    try testing.expect(!try object.has_property(rt, rejected, define.key_of(rt, "cause")));
    const reason = object.create_plain_object(rt);
    const aborted_signal = make_signal(rt, true, reason);
    const aborted_options = make_options(rt, &.{.{
        .name = "signal",
        .value = aborted_signal,
    }});
    const outcome = test_runtime.outcome_of(rt, function.call(rt, throttle, undefined_value, &.{
        fn_value,
        value_module.from_number(1),
        value_module.from_number(10),
        aborted_options,
    }));
    switch (outcome) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| {
            try expect_text(rt, try property(rt, thrown, "name"), "AbortError");
            try testing.expectEqual(reason, try property(rt, thrown, "cause"));
        },
    }
    const undefined_signal = make_signal(rt, true, undefined_value);
    const undefined_options = make_options(rt, &.{.{
        .name = "signal",
        .value = undefined_signal,
    }});
    const second = test_runtime.outcome_of(rt, function.call(rt, throttle, undefined_value, &.{
        fn_value,
        value_module.from_number(1),
        value_module.from_number(10),
        undefined_options,
    }));
    switch (second) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| {
            try testing.expect(try object.has_property(rt, thrown, define.key_of(rt, "cause")));
            try testing.expectEqual(undefined_value, try property(rt, thrown, "cause"));
        },
    }
    try testing.expectEqual(@as(f64, 1), try state_number(rt, recorded, "listenerCount"));
}

test "what fn throws rejects its call and frees its concurrency place" {
    //
    // A call whose fn throws rejects with the thrown value, stays active until the
    // rejection settles through the jobs, and then the queued call drains.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const throttle = try node_shared.state_get(rt, fixture, "throttle");
    const work = make_work(rt, "work", 1, value_module.from_number(5));
    const fn_value = try node_shared.state_get(rt, work, "fn");
    const failure = object.create_plain_object(rt);
    node_shared.state_set(rt, work, "errorValue", failure);
    node_shared.state_set(rt, work, "shouldThrow", value_module.true_value);
    const options = make_options(rt, &.{.{
        .name = "concurrency",
        .value = value_module.from_number(1),
    }});
    const throttled = try function.call(rt, throttle, undefined_value, &.{
        fn_value,
        value_module.from_number(10),
        value_module.from_number(10000),
        options,
    });
    const first = try function.call(rt, throttled, undefined_value, &.{});
    node_shared.state_set(rt, work, "shouldThrow", value_module.false_value);
    const second = try function.call(rt, throttled, undefined_value, &.{});
    try expect_pending(second);
    try testing.expectEqual(
        value_module.from_number(1),
        try property(rt, throttled, "activeCount"),
    );
    try testing.expectEqual(@as(?Value, null), promise.run_jobs(rt));
    try testing.expectEqual(failure, try expect_rejected(first));
    try testing.expectEqual(@as(u64, 2), try work_count(rt, work));
    try testing.expectEqual(@as(?Value, null), promise.run_jobs(rt));
    try expect_fulfilled(second, value_module.from_number(5));
    try testing.expectEqual(
        value_module.from_number(0),
        try property(rt, throttled, "activeCount"),
    );
}

test "ref and unref reach the timeout and later timers" {
    //
    // unref before the timer is made makes it unrefed, ref and unref call the running
    // timeout's own methods and return the throttled function.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const recorded = try node_shared.state_get(rt, fixture, "recorded");
    const throttle = try node_shared.state_get(rt, fixture, "throttle");
    const work = make_work(rt, "work", 1, value_module.from_number(5));
    const fn_value = try node_shared.state_get(rt, work, "fn");
    const throttled = try function.call(rt, throttle, undefined_value, &.{
        fn_value,
        value_module.from_number(1),
        value_module.from_number(10000),
    });
    const ref = try property(rt, throttled, "ref");
    const unref = try property(rt, throttled, "unref");
    try testing.expectEqual(throttled, try function.call(rt, unref, undefined_value, &.{}));
    _ = try function.call(rt, throttled, undefined_value, &.{});
    _ = try function.call(rt, throttled, undefined_value, &.{});
    const record = try timer_record(rt, recorded, 0);
    try testing.expectEqual(@as(f64, 1), try state_number(rt, record, "unrefCount"));
    try testing.expectEqual(throttled, try function.call(rt, ref, undefined_value, &.{}));
    try testing.expectEqual(@as(f64, 1), try state_number(rt, record, "refCount"));
    const cancel = try property(rt, throttled, "cancel");
    _ = try function.call(rt, cancel, undefined_value, &.{});
}

test "replacing globals and prototypes changes only the unprotected reads" {
    //
    // With the global Promise replaced, a call still gives an intrinsic promise; with
    // Promise.prototype.then replaced, marking a dropped call's promise as handled goes
    // through the replacement, as the JavaScript module's then call did, while the
    // settling handler is added through the intrinsic then; and fn is invoked even when
    // its apply property would throw.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const recorded = try node_shared.state_get(rt, fixture, "recorded");
    const throttle = try node_shared.state_get(rt, fixture, "throttle");
    const work = make_work(rt, "work", 1, value_module.from_number(6));
    const fn_value = try node_shared.state_get(rt, work, "fn");
    const global = runtime_state.intrinsic(rt, .global_object);
    node_shared.define_data(rt, global, "Promise", object.create_plain_object(rt), 7);
    const options = make_options(rt, &.{.{
        .name = "overflow",
        .value = node_shared.text_value(rt, "drop"),
    }});
    const throttled = try function.call(rt, throttle, undefined_value, &.{
        fn_value,
        value_module.from_number(1),
        value_module.from_number(10000),
        options,
    });
    node_shared.define_data(rt, fn_value, "apply", value_module.from_number(1), 7);
    const first = try function.call(rt, throttled, undefined_value, &.{});
    const prototype = runtime_state.intrinsic(rt, .promise_prototype);
    try testing.expectEqual(prototype, try object.get_prototype_of(rt, first));
    const then_calls = node_shared.make_array(rt);
    node_shared.state_set(rt, recorded, "thenCalls", then_calls);
    const replacement = node_shared.make_plain_function(rt, fake_then, "then", 2, recorded);
    node_shared.define_data(rt, prototype, "then", replacement, 7);
    const dropped = try function.call(rt, throttled, undefined_value, &.{});
    _ = try expect_rejected(dropped);
    try testing.expectEqual(@as(u64, 1), array_module.length_of(then_calls));
    try testing.expectEqual(dropped, array_module.dense_elements_of(then_calls)[0]);
    try testing.expectEqual(@as(?Value, null), promise.run_jobs(rt));
    try expect_fulfilled(first, value_module.from_number(6));
    try testing.expectEqual(
        value_module.from_number(0),
        try property(rt, throttled, "activeCount"),
    );
}

//
// A replacement Promise.prototype.then: records its this in the recorded state's
// thenCalls and returns a pending intrinsic promise.
//
fn fake_then(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const recorded = node_shared.state_of(call);
    const calls = try node_shared.state_get(rt, recorded, "thenCalls");
    array_module.append(rt, calls, call.this);
    const handler = define.argument(call, 1);
    if (!object.is_callable(handler)) {
        return errors.throw_type_error(rt, "The handler must be a function");
    }
    return promise.create_intrinsic_promise(rt);
}

test "calling the functions with new follows plain function rules" {
    //
    // new throttle gives the throttled function, new on a throttled function gives its
    // promise, new cancel gives the object new made, new hasImmediateCapacity gives
    // the object new made, and new on the pendingCount getter gives the object new
    // made.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const throttle = try node_shared.state_get(rt, fixture, "throttle");
    const work = make_work(rt, "work", 1, value_module.from_number(2));
    const fn_value = try node_shared.state_get(rt, work, "fn");
    const throttled = try function.construct(rt, throttle, &.{
        fn_value,
        value_module.from_number(1),
        value_module.from_number(10000),
    }, throttle);
    try testing.expect(object.is_callable(throttled));
    const capacity = try property(rt, throttled, "hasImmediateCapacity");
    const capacity_made = try function.construct(rt, capacity, &.{}, capacity);
    try testing.expect(value_module.is_object(capacity_made));
    const descriptor = try descriptor_of(rt, throttled, "pendingCount");
    const count_made = try function.construct(rt, descriptor.getter, &.{}, descriptor.getter);
    try testing.expect(value_module.is_object(count_made));
    const made = try function.construct(rt, throttled, &.{}, throttled);
    try testing.expect(promise.is_promise(made));
    const cancel = try property(rt, throttled, "cancel");
    const cancelled = try function.construct(rt, cancel, &.{}, cancel);
    try testing.expect(value_module.is_object(cancelled));
    try testing.expect(!promise.is_promise(cancelled));
    try testing.expectEqual(@as(?Value, null), promise.run_jobs(rt));
    try expect_fulfilled(made, value_module.from_number(2));
}

test "the monotonic clock gives whole milliseconds that do not go back" {
    //
    // monotonic_milliseconds floors to whole milliseconds and never decreases.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const first = node_throttle.monotonic_milliseconds(rt);
    const second = node_throttle.monotonic_milliseconds(rt);
    try testing.expect(first >= 0);
    try testing.expectEqual(first, @floor(first));
    try testing.expect(second >= first);
}

test "dequeue compacts the pending list at node's thresholds" {
    //
    // Taking calls from a list of 2100 clears their places, slices the list once more
    // than 1024 places are cleared and they are at least half the list, and starts a
    // fresh list once the last call is taken.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const held = node_shared.make_state(rt);
    const calls = node_shared.make_array(rt);
    var index: u64 = 0;
    while (index < 2100) : (index += 1) {
        const args = node_shared.make_array(rt);
        array_module.append(rt, calls, node_throttle.make_call(rt, args));
    }
    node_shared.state_set(rt, held, "pendingCalls", calls);
    node_shared.state_set(rt, held, "pendingIndex", value_module.from_number(0));
    var taken: u64 = 0;
    while (taken < 1049) : (taken += 1) {
        _ = try node_throttle.dequeue(rt, held);
    }
    try testing.expectEqual(@as(f64, 1049), try state_number(rt, held, "pendingIndex"));
    _ = try node_throttle.dequeue(rt, held);
    try testing.expectEqual(@as(f64, 0), try state_number(rt, held, "pendingIndex"));
    const sliced = try node_shared.state_get(rt, held, "pendingCalls");
    try testing.expectEqual(@as(u64, 1050), array_module.length_of(sliced));
    try testing.expectEqual(@as(f64, 1050), try node_throttle.pending_count(rt, held));
    while (taken < 2099) : (taken += 1) {
        _ = try node_throttle.dequeue(rt, held);
    }
    try testing.expectEqual(@as(f64, 0), try node_throttle.pending_count(rt, held));
    const fresh = try node_shared.state_get(rt, held, "pendingCalls");
    try testing.expectEqual(@as(u64, 0), array_module.length_of(fresh));
}

test "pruning strict ticks compacts at node's thresholds" {
    //
    // Ticks at least interval old are dropped, the list is sliced once more than 1024
    // are dropped and they are at least half the list, and a fresh list replaces it
    // once every tick is dropped.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "interval", value_module.from_number(100));
    const ticks = node_shared.make_array(rt);
    var index: u64 = 0;
    while (index < 2100) : (index += 1) {
        var tick: f64 = 1000;
        if (index >= 1050) {
            tick = 1050;
        }
        array_module.append(rt, ticks, value_module.from_number(tick));
    }
    node_shared.state_set(rt, held, "strictTicks", ticks);
    node_shared.state_set(rt, held, "strictIndex", value_module.from_number(0));
    try node_throttle.prune_strict_ticks(rt, held, 1100);
    try testing.expectEqual(@as(f64, 0), try state_number(rt, held, "strictIndex"));
    const sliced = try node_shared.state_get(rt, held, "strictTicks");
    try testing.expectEqual(@as(u64, 1050), array_module.length_of(sliced));
    try node_throttle.prune_strict_ticks(rt, held, 1200);
    const fresh = try node_shared.state_get(rt, held, "strictTicks");
    try testing.expectEqual(@as(u64, 0), array_module.length_of(fresh));
    try testing.expectEqual(@as(f64, 0), try state_number(rt, held, "strictIndex"));
}

test "the window limiter starts, fills and restarts" {
    //
    // has_capacity starts a window at the first ask, reserve fills it to the limit,
    // and an ask after the interval starts a fresh window.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "limit", value_module.from_number(2));
    node_shared.state_set(rt, held, "interval", value_module.from_number(100));
    node_shared.state_set(rt, held, "strict", value_module.false_value);
    node_shared.state_set(rt, held, "windowCount", value_module.from_number(0));
    node_shared.state_set(rt, held, "windowStart", undefined_value);
    try testing.expect(try node_throttle.has_capacity(rt, held, 1000));
    try node_throttle.reserve(rt, held, 1000);
    try testing.expect(try node_throttle.has_capacity(rt, held, 1050));
    try node_throttle.reserve(rt, held, 1050);
    try testing.expect(!try node_throttle.has_capacity(rt, held, 1099));
    try testing.expect(try node_throttle.has_capacity(rt, held, 1100));
    try testing.expectEqual(@as(f64, 0), try state_number(rt, held, "windowCount"));
    try testing.expectEqual(@as(f64, 1100), try state_number(rt, held, "windowStart"));
}
