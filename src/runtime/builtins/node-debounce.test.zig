//
// Tests node-debounce.zig: validation order, the trailing and leading edges, superseded
// calls, cancel, flush, ref and unref, abort signals and the properties defined on a
// debounced function, against a full runtime with validators, timers and an abort
// listener standing in for the module's dependencies. Timers are fake and fired by the
// tests, and promise settlement is read from the promise itself, so no test waits.
//

const std = @import("std");
const node_debounce = @import("node-debounce.zig");
const array_module = @import("../array.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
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
        const maximum = value_module.to_number_unchecked(define.argument(call, 3));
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
// module state holding the fakes the way evaluate_debounce holds its dependencies, and
// the debounce function made from it, in a state object under recorded, moduleState and
// debounce.
//
fn make_fixture(rt: *Runtime) !Value {
    const recorded = node_shared.make_state(rt);
    node_shared.state_set(rt, recorded, "validatorCalls", node_shared.make_array(rt));
    node_shared.state_set(rt, recorded, "getterCalls", node_shared.make_array(rt));
    node_shared.state_set(rt, recorded, "timers", node_shared.make_array(rt));
    node_shared.state_set(rt, recorded, "cleared", node_shared.make_array(rt));
    node_shared.state_set(rt, recorded, "abortErrorCount", value_module.from_number(0));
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
    const validator_names = [_][]const u8{
        "validateAbortSignal", "validateBoolean", "validateFunction",
        "validateInteger",     "validateObject",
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
    node_shared.state_set(rt, fixture, "debounce", node_debounce.create_debounce(rt, state));
    return fixture;
}

//
// The function a test debounces: records each call's this and arguments in its state,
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
// Makes a function to debounce, named `name` with length `length`, returning `result`,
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

test "the debounce function and a debounced function carry node's properties" {
    //
    // debounce is a plain function named debounce of length 2, and a debounced function
    // takes fn's length and name, cancel, flush, ref and unref enumerable, and pending
    // and pendingCount as non-enumerable, non-configurable getters named get, in node's
    // own-keys order.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const debounce = try node_shared.state_get(rt, fixture, "debounce");
    try expect_text(rt, try property(rt, debounce, "name"), "debounce");
    try testing.expectEqual(
        value_module.from_number(2),
        try property(rt, debounce, "length"),
    );
    try testing.expect(object.is_constructor(debounce));
    const work = make_work(rt, "work", 2, value_module.from_number(7));
    const fn_value = try node_shared.state_get(rt, work, "fn");
    const debounced = try function.call(
        rt,
        debounce,
        undefined_value,
        &.{ fn_value, value_module.from_number(10) },
    );
    try testing.expect(object.is_callable(debounced));
    try testing.expect(object.is_constructor(debounced));
    try expect_text(rt, try property(rt, debounced, "name"), "work");
    try testing.expectEqual(
        value_module.from_number(2),
        try property(rt, debounced, "length"),
    );
    try expect_data_descriptor(
        try descriptor_of(rt, debounced, "length"),
        value_module.from_number(2),
        false,
        false,
        true,
    );
    const helper_names = [_][]const u8{ "cancel", "flush", "ref", "unref" };
    for (helper_names) |name| {
        const helper = try property(rt, debounced, name);
        try expect_data_descriptor(
            try descriptor_of(rt, debounced, name),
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
        try property(rt, try property(rt, debounced, "cancel"), "length"),
    );
    const getter_names = [_][]const u8{ "pending", "pendingCount" };
    for (getter_names) |name| {
        const descriptor = try descriptor_of(rt, debounced, name);
        try testing.expect(object.is_accessor_descriptor(&descriptor));
        try testing.expectEqual(undefined_value, descriptor.setter);
        const fields = object.descriptor_field;
        try testing.expect(descriptor.fields & fields.enumerable == 0);
        try testing.expect(descriptor.fields & fields.configurable == 0);
        try expect_text(rt, try property(rt, descriptor.getter, "name"), "get");
        try testing.expectEqual(
            value_module.from_number(0),
            try property(rt, descriptor.getter, "length"),
        );
        try testing.expect(!object.is_constructor(descriptor.getter));
        try testing.expectEqual(undefined_value, try property(rt, descriptor.getter, "prototype"));
    }
    const keys = try object.own_property_keys(rt, debounced);
    const expected_keys = [_][]const u8{
        "length", "name", "prototype", "cancel",
        "flush",  "ref",  "unref",     "pending",
        "pendingCount",
    };
    try testing.expectEqual(
        @as(u64, @intCast(expected_keys.len)),
        @as(u64, @intCast(object.keys_of(keys).len)),
    );
    for (expected_keys, 0..) |name, index| {
        try expect_text(rt, object.key_to_value(rt, object.keys_of(keys)[index]), name);
    }
    try testing.expectEqual(value_module.null_value, try property(rt, debounced, "pending"));
    try testing.expectEqual(
        value_module.from_number(0),
        try property(rt, debounced, "pendingCount"),
    );
}

test "validation runs in node's order and reads the options once each" {
    //
    // The validators run fn, wait, options, leading, rejectOnCancel, signal, the option
    // getters are read leading, rejectOnCancel, signal, and each wrong argument throws
    // at its own validator with the earlier ones already run.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const recorded = try node_shared.state_get(rt, fixture, "recorded");
    const debounce = try node_shared.state_get(rt, fixture, "debounce");
    const work = make_work(rt, "work", 1, undefined_value);
    const fn_value = try node_shared.state_get(rt, work, "fn");
    const signal = make_signal(rt, false, undefined_value);
    const options = object.create_plain_object(rt);
    define_option_getter(rt, options, "leading", recorded, value_module.true_value);
    define_option_getter(rt, options, "rejectOnCancel", recorded, value_module.false_value);
    define_option_getter(rt, options, "signal", recorded, signal);
    _ = try function.call(rt, debounce, undefined_value, &.{
        fn_value,
        value_module.from_number(5),
        options,
    });
    const validator_calls = try node_shared.state_get(rt, recorded, "validatorCalls");
    try expect_text_list(rt, validator_calls, &.{
        "validateFunction:fn",
        "validateInteger:wait",
        "validateObject:options",
        "validateBoolean:options.leading",
        "validateBoolean:options.rejectOnCancel",
        "validateAbortSignal:options.signal",
    });
    const getter_calls = try node_shared.state_get(rt, recorded, "getterCalls");
    try expect_text_list(rt, getter_calls, &.{ "leading", "rejectOnCancel", "signal" });
    try testing.expectEqual(@as(f64, 1), try state_number(rt, recorded, "listenerCount"));
    try testing.expectEqual(signal, try node_shared.state_get(rt, recorded, "listenerSignal"));
    const listener = try node_shared.state_get(rt, recorded, "listener");
    try expect_text(rt, try property(rt, listener, "name"), "abort");
    try testing.expectEqual(
        value_module.from_number(0),
        try property(rt, listener, "length"),
    );
}

test "wrong arguments throw from their validators" {
    //
    // A fn that is not a function, a wait outside 0 to 2^31-1 or not an integer, options
    // that are not an object, non-boolean leading and rejectOnCancel, and a signal that
    // is not a signal each throw.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const debounce = try node_shared.state_get(rt, fixture, "debounce");
    const work = make_work(rt, "work", 1, undefined_value);
    const fn_value = try node_shared.state_get(rt, work, "fn");
    const bad_calls = [_][]const Value{
        &.{ value_module.from_number(1), value_module.from_number(1) },
        &.{ fn_value, value_module.from_number(-1) },
        &.{ fn_value, value_module.from_number(2147483648) },
        &.{ fn_value, value_module.from_number(1.5) },
        &.{ fn_value, node_shared.text_value(rt, "soon") },
        &.{ fn_value, value_module.from_number(1), value_module.null_value },
        &.{ fn_value, value_module.from_number(1), node_shared.make_array(rt) },
        &.{
            fn_value,
            value_module.from_number(1),
            make_options(rt, &.{.{
                .name = "leading",
                .value = value_module.from_number(1),
            }}),
        },
        &.{
            fn_value,
            value_module.from_number(1),
            make_options(rt, &.{.{
                .name = "rejectOnCancel",
                .value = node_shared.text_value(rt, "yes"),
            }}),
        },
        &.{
            fn_value,
            value_module.from_number(1),
            make_options(rt, &.{.{
                .name = "signal",
                .value = object.create_plain_object(rt),
            }}),
        },
        &.{
            fn_value,
            value_module.from_number(1),
            make_options(rt, &.{.{
                .name = "signal",
                .value = value_module.null_value,
            }}),
        },
    };
    for (bad_calls) |arguments| {
        const outcome = test_runtime.outcome_of(
            rt,
            function.call(rt, debounce, undefined_value, arguments),
        );
        try test_runtime.expect_thrown(rt, outcome, "TypeError");
    }
    const edge = try function.call(rt, debounce, undefined_value, &.{
        fn_value,
        value_module.from_number(2147483647),
    });
    try testing.expect(object.is_callable(edge));
}

test "the trailing edge invokes once with the latest arguments" {
    //
    // Two calls queue two promises, the second refreshes the one timer and marks the
    // first promise as handled, and the timer invokes fn once with the second call's
    // arguments and the debounced function as this, fulfilling both promises.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const recorded = try node_shared.state_get(rt, fixture, "recorded");
    const debounce = try node_shared.state_get(rt, fixture, "debounce");
    const work = make_work(rt, "work", 2, node_shared.text_value(rt, "done"));
    const fn_value = try node_shared.state_get(rt, work, "fn");
    const debounced = try function.call(rt, debounce, undefined_value, &.{
        fn_value,
        value_module.from_number(25),
    });
    const first = try function.call(rt, debounced, undefined_value, &.{
        value_module.from_number(1),
        value_module.from_number(2),
    });
    try expect_pending(first);
    try testing.expectEqual(first, try property(rt, debounced, "pending"));
    try testing.expectEqual(
        value_module.from_number(1),
        try property(rt, debounced, "pendingCount"),
    );
    const second = try function.call(rt, debounced, undefined_value, &.{
        value_module.from_number(3),
    });
    try expect_pending(second);
    try testing.expectEqual(second, try property(rt, debounced, "pending"));
    try testing.expectEqual(
        value_module.from_number(2),
        try property(rt, debounced, "pendingCount"),
    );
    try testing.expectEqual(@as(u64, 1), try timer_count(rt, recorded));
    const record = try timer_record(rt, recorded, 0);
    try testing.expectEqual(@as(f64, 25), try state_number(rt, record, "delay"));
    try testing.expectEqual(@as(f64, 1), try state_number(rt, record, "refreshCount"));
    try testing.expectEqual(@as(u64, 1), promise.promise_of(first).is_handled);
    const callback = try node_shared.state_get(rt, record, "callback");
    try expect_text(rt, try property(rt, callback, "name"), "onTimeout");
    try fire_timer(rt, recorded, 0);
    try testing.expectEqual(@as(u64, 1), try work_count(rt, work));
    const call = try work_call(rt, work, 0);
    try testing.expectEqual(debounced, try node_shared.state_get(rt, call, "this"));
    const args = try node_shared.state_get(rt, call, "args");
    try testing.expectEqual(@as(u64, 1), array_module.length_of(args));
    try testing.expectEqual(
        value_module.from_number(3),
        array_module.dense_elements_of(args)[0],
    );
    const result = node_shared.text_value(rt, "done");
    _ = result;
    try expect_fulfilled(first, promise.promise_of(second).result);
    try testing.expectEqual(
        object_layout.promise_state.fulfilled,
        promise.promise_of(second).state,
    );
    try testing.expectEqual(value_module.null_value, try property(rt, debounced, "pending"));
    try testing.expectEqual(
        value_module.from_number(0),
        try property(rt, debounced, "pendingCount"),
    );
}

test "flush invokes pending calls now and does nothing with none pending" {
    //
    // flush with no pending call clears no timer, and flush with one clears its timer
    // and invokes fn with the stored arguments.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const recorded = try node_shared.state_get(rt, fixture, "recorded");
    const debounce = try node_shared.state_get(rt, fixture, "debounce");
    const work = make_work(rt, "work", 1, value_module.from_number(9));
    const fn_value = try node_shared.state_get(rt, work, "fn");
    const debounced = try function.call(rt, debounce, undefined_value, &.{
        fn_value,
        value_module.from_number(10),
    });
    const flush = try property(rt, debounced, "flush");
    _ = try function.call(rt, flush, undefined_value, &.{});
    const cleared = try node_shared.state_get(rt, recorded, "cleared");
    try testing.expectEqual(@as(u64, 0), array_module.length_of(cleared));
    const made = try function.call(rt, debounced, undefined_value, &.{
        value_module.from_number(4),
    });
    _ = try function.call(rt, flush, undefined_value, &.{});
    try testing.expectEqual(@as(u64, 1), array_module.length_of(cleared));
    const record = try timer_record(rt, recorded, 0);
    const handle = try node_shared.state_get(rt, record, "handle");
    try testing.expectEqual(handle, array_module.dense_elements_of(cleared)[0]);
    try testing.expectEqual(@as(u64, 1), try work_count(rt, work));
    try expect_fulfilled(made, value_module.from_number(9));
}

test "rejectOnCancel rejects superseded calls with an AbortError" {
    //
    // With rejectOnCancel, a superseding call rejects the earlier promise with an
    // AbortError for the superseded call, and the later call still fulfils.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const recorded = try node_shared.state_get(rt, fixture, "recorded");
    const debounce = try node_shared.state_get(rt, fixture, "debounce");
    const work = make_work(rt, "work", 1, value_module.from_number(3));
    const fn_value = try node_shared.state_get(rt, work, "fn");
    const options = make_options(rt, &.{.{
        .name = "rejectOnCancel",
        .value = value_module.true_value,
    }});
    const debounced = try function.call(rt, debounce, undefined_value, &.{
        fn_value,
        value_module.from_number(10),
        options,
    });
    const first = try function.call(rt, debounced, undefined_value, &.{
        value_module.from_number(1),
    });
    const second = try function.call(rt, debounced, undefined_value, &.{
        value_module.from_number(2),
    });
    const reason = try expect_rejected(first);
    try expect_text(rt, try property(rt, reason, "name"), "AbortError");
    try expect_text(rt, try property(rt, reason, "code"), "ABORT_ERR");
    try expect_text(
        rt,
        try property(rt, reason, "message"),
        "The debounced call was superseded",
    );
    try testing.expectEqual(@as(u64, 1), promise.promise_of(first).is_handled);
    try testing.expectEqual(
        value_module.from_number(1),
        try property(rt, debounced, "pendingCount"),
    );
    try fire_timer(rt, recorded, 0);
    try expect_fulfilled(second, value_module.from_number(3));
}

test "the leading edge invokes at once and cools down" {
    //
    // A leading call invokes fn immediately, a call during the cooldown queues and
    // refreshes the timer, flush during a cooldown with no pending call does nothing,
    // and after the timer the next call leads again.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const recorded = try node_shared.state_get(rt, fixture, "recorded");
    const debounce = try node_shared.state_get(rt, fixture, "debounce");
    const work = make_work(rt, "work", 1, value_module.from_number(5));
    const fn_value = try node_shared.state_get(rt, work, "fn");
    const options = make_options(rt, &.{.{
        .name = "leading",
        .value = value_module.true_value,
    }});
    const debounced = try function.call(rt, debounce, undefined_value, &.{
        fn_value,
        value_module.from_number(10),
        options,
    });
    const first = try function.call(rt, debounced, undefined_value, &.{
        value_module.from_number(1),
    });
    try expect_fulfilled(first, value_module.from_number(5));
    try testing.expectEqual(@as(u64, 1), try work_count(rt, work));
    try testing.expectEqual(value_module.null_value, try property(rt, debounced, "pending"));
    const flush = try property(rt, debounced, "flush");
    _ = try function.call(rt, flush, undefined_value, &.{});
    const cleared = try node_shared.state_get(rt, recorded, "cleared");
    try testing.expectEqual(@as(u64, 0), array_module.length_of(cleared));
    const second = try function.call(rt, debounced, undefined_value, &.{
        value_module.from_number(2),
    });
    try expect_pending(second);
    try testing.expectEqual(@as(u64, 1), try work_count(rt, work));
    const record = try timer_record(rt, recorded, 0);
    try testing.expectEqual(@as(f64, 1), try state_number(rt, record, "refreshCount"));
    try fire_timer(rt, recorded, 0);
    try expect_fulfilled(second, value_module.from_number(5));
    try testing.expectEqual(@as(u64, 2), try work_count(rt, work));
    const third = try function.call(rt, debounced, undefined_value, &.{
        value_module.from_number(3),
    });
    try expect_fulfilled(third, value_module.from_number(5));
    try testing.expectEqual(@as(u64, 3), try work_count(rt, work));
    try testing.expectEqual(@as(u64, 2), try timer_count(rt, recorded));
}

test "cancel rejects pending calls and ends a leading cooldown" {
    //
    // cancel with a reason rejects with an AbortError holding it as cause, cancel with
    // no reason holds no cause, cancel with no timeout running makes no error, and
    // cancelling a leading cooldown lets the next call lead again.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const recorded = try node_shared.state_get(rt, fixture, "recorded");
    const debounce = try node_shared.state_get(rt, fixture, "debounce");
    const work = make_work(rt, "work", 1, value_module.from_number(5));
    const fn_value = try node_shared.state_get(rt, work, "fn");
    const debounced = try function.call(rt, debounce, undefined_value, &.{
        fn_value,
        value_module.from_number(10),
    });
    const cancel = try property(rt, debounced, "cancel");
    _ = try function.call(rt, cancel, undefined_value, &.{});
    try testing.expectEqual(@as(f64, 0), try state_number(rt, recorded, "abortErrorCount"));
    const first = try function.call(rt, debounced, undefined_value, &.{
        value_module.from_number(1),
    });
    const reason = object.create_plain_object(rt);
    _ = try function.call(rt, cancel, undefined_value, &.{reason});
    const rejected = try expect_rejected(first);
    try expect_text(rt, try property(rt, rejected, "name"), "AbortError");
    try testing.expectEqual(reason, try property(rt, rejected, "cause"));
    try testing.expectEqual(value_module.null_value, try property(rt, debounced, "pending"));
    const second = try function.call(rt, debounced, undefined_value, &.{
        value_module.from_number(2),
    });
    _ = try function.call(rt, cancel, undefined_value, &.{});
    const second_reason = try expect_rejected(second);
    try testing.expect(
        !try object.has_property(rt, second_reason, define.key_of(rt, "cause")),
    );
    const options = make_options(rt, &.{.{
        .name = "leading",
        .value = value_module.true_value,
    }});
    const leading = try function.call(rt, debounce, undefined_value, &.{
        fn_value,
        value_module.from_number(10),
        options,
    });
    _ = try function.call(rt, leading, undefined_value, &.{value_module.from_number(1)});
    try testing.expectEqual(@as(u64, 1), try work_count(rt, work));
    const leading_cancel = try property(rt, leading, "cancel");
    _ = try function.call(rt, leading_cancel, undefined_value, &.{});
    _ = try function.call(rt, leading, undefined_value, &.{value_module.from_number(2)});
    try testing.expectEqual(@as(u64, 2), try work_count(rt, work));
}

test "ref and unref reach the timeout and later timers" {
    //
    // unref before any timer makes the first timer unrefed, ref and unref call the
    // running timeout's own methods and return the debounced function, and a timer made
    // while unrefed is unrefed again.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const recorded = try node_shared.state_get(rt, fixture, "recorded");
    const debounce = try node_shared.state_get(rt, fixture, "debounce");
    const work = make_work(rt, "work", 1, undefined_value);
    const fn_value = try node_shared.state_get(rt, work, "fn");
    const debounced = try function.call(rt, debounce, undefined_value, &.{
        fn_value,
        value_module.from_number(10),
    });
    const ref = try property(rt, debounced, "ref");
    const unref = try property(rt, debounced, "unref");
    try testing.expectEqual(
        debounced,
        try function.call(rt, unref, undefined_value, &.{}),
    );
    _ = try function.call(rt, debounced, undefined_value, &.{});
    const first = try timer_record(rt, recorded, 0);
    try testing.expectEqual(@as(f64, 1), try state_number(rt, first, "unrefCount"));
    try testing.expectEqual(debounced, try function.call(rt, ref, undefined_value, &.{}));
    try testing.expectEqual(@as(f64, 1), try state_number(rt, first, "refCount"));
    _ = try function.call(rt, unref, undefined_value, &.{});
    try testing.expectEqual(@as(f64, 2), try state_number(rt, first, "unrefCount"));
    try fire_timer(rt, recorded, 0);
    _ = try function.call(rt, debounced, undefined_value, &.{});
    const second = try timer_record(rt, recorded, 1);
    try testing.expectEqual(@as(f64, 1), try state_number(rt, second, "unrefCount"));
    try fire_timer(rt, recorded, 1);
}

test "an aborted signal rejects pending and later calls with one error" {
    //
    // The abort listener rejects the pending call with an AbortError holding the
    // signal's reason as cause, later calls reject with the same error and make no
    // timer, and fn is not called again.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const recorded = try node_shared.state_get(rt, fixture, "recorded");
    const debounce = try node_shared.state_get(rt, fixture, "debounce");
    const work = make_work(rt, "work", 1, value_module.from_number(5));
    const fn_value = try node_shared.state_get(rt, work, "fn");
    const reason = object.create_plain_object(rt);
    const signal = make_signal(rt, false, reason);
    const options = make_options(rt, &.{.{
        .name = "signal",
        .value = signal,
    }});
    const debounced = try function.call(rt, debounce, undefined_value, &.{
        fn_value,
        value_module.from_number(10),
        options,
    });
    const first = try function.call(rt, debounced, undefined_value, &.{});
    node_shared.define_data(rt, signal, "aborted", value_module.true_value, 7);
    const listener = try node_shared.state_get(rt, recorded, "listener");
    _ = try function.call(rt, listener, signal, &.{});
    const rejected = try expect_rejected(first);
    try expect_text(rt, try property(rt, rejected, "name"), "AbortError");
    try testing.expectEqual(reason, try property(rt, rejected, "cause"));
    const cleared = try node_shared.state_get(rt, recorded, "cleared");
    try testing.expectEqual(@as(u64, 1), array_module.length_of(cleared));
    const second = try function.call(rt, debounced, undefined_value, &.{});
    try testing.expectEqual(rejected, try expect_rejected(second));
    try testing.expectEqual(@as(u64, 1), try timer_count(rt, recorded));
    try testing.expectEqual(@as(u64, 0), try work_count(rt, work));
    try testing.expectEqual(@as(f64, 1), try state_number(rt, recorded, "abortErrorCount"));
}

test "aborting without the listener and at invoke time rejects the same way" {
    //
    // A call after the signal aborted, with no listener run, aborts the debounced
    // function and rejects both the pending and the new call; a timer firing after the
    // signal aborted does not call fn. A reason of undefined gives an AbortError with
    // no cause.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const recorded = try node_shared.state_get(rt, fixture, "recorded");
    const debounce = try node_shared.state_get(rt, fixture, "debounce");
    const work = make_work(rt, "work", 1, undefined_value);
    const fn_value = try node_shared.state_get(rt, work, "fn");
    const signal = make_signal(rt, false, undefined_value);
    const options = make_options(rt, &.{.{
        .name = "signal",
        .value = signal,
    }});
    const debounced = try function.call(rt, debounce, undefined_value, &.{
        fn_value,
        value_module.from_number(10),
        options,
    });
    const first = try function.call(rt, debounced, undefined_value, &.{});
    node_shared.define_data(rt, signal, "aborted", value_module.true_value, 7);
    const second = try function.call(rt, debounced, undefined_value, &.{});
    const rejected = try expect_rejected(first);
    try testing.expectEqual(rejected, try expect_rejected(second));
    try testing.expect(!try object.has_property(rt, rejected, define.key_of(rt, "cause")));
    const second_signal = make_signal(rt, false, undefined_value);
    const second_options = make_options(rt, &.{.{
        .name = "signal",
        .value = second_signal,
    }});
    const second_debounced = try function.call(rt, debounce, undefined_value, &.{
        fn_value,
        value_module.from_number(10),
        second_options,
    });
    const third = try function.call(rt, second_debounced, undefined_value, &.{});
    node_shared.define_data(rt, second_signal, "aborted", value_module.true_value, 7);
    try fire_timer(rt, recorded, 1);
    _ = try expect_rejected(third);
    try testing.expectEqual(@as(u64, 0), try work_count(rt, work));
}

test "an already aborted signal throws at creation with the reason as cause" {
    //
    // debounce with an aborted signal throws an AbortError holding the reason as cause,
    // even when the reason is undefined, and registers no listener.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const recorded = try node_shared.state_get(rt, fixture, "recorded");
    const debounce = try node_shared.state_get(rt, fixture, "debounce");
    const work = make_work(rt, "work", 1, undefined_value);
    const fn_value = try node_shared.state_get(rt, work, "fn");
    const reason = object.create_plain_object(rt);
    const signal = make_signal(rt, true, reason);
    const options = make_options(rt, &.{.{
        .name = "signal",
        .value = signal,
    }});
    const outcome = test_runtime.outcome_of(rt, function.call(rt, debounce, undefined_value, &.{
        fn_value,
        value_module.from_number(10),
        options,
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
    const second = test_runtime.outcome_of(rt, function.call(rt, debounce, undefined_value, &.{
        fn_value,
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
    try testing.expectEqual(@as(f64, 0), try state_number(rt, recorded, "listenerCount"));
}

test "what fn throws rejects every pending call" {
    //
    // A trailing invocation that throws rejects all its calls with the thrown value,
    // and a leading invocation that throws rejects its call and still cools down.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const recorded = try node_shared.state_get(rt, fixture, "recorded");
    const debounce = try node_shared.state_get(rt, fixture, "debounce");
    const work = make_work(rt, "work", 1, undefined_value);
    const fn_value = try node_shared.state_get(rt, work, "fn");
    const failure = object.create_plain_object(rt);
    node_shared.state_set(rt, work, "errorValue", failure);
    node_shared.state_set(rt, work, "shouldThrow", value_module.true_value);
    const debounced = try function.call(rt, debounce, undefined_value, &.{
        fn_value,
        value_module.from_number(10),
    });
    const first = try function.call(rt, debounced, undefined_value, &.{});
    const second = try function.call(rt, debounced, undefined_value, &.{});
    try fire_timer(rt, recorded, 0);
    try testing.expectEqual(failure, try expect_rejected(first));
    try testing.expectEqual(failure, try expect_rejected(second));
    const options = make_options(rt, &.{.{
        .name = "leading",
        .value = value_module.true_value,
    }});
    const leading = try function.call(rt, debounce, undefined_value, &.{
        fn_value,
        value_module.from_number(10),
        options,
    });
    const third = try function.call(rt, leading, undefined_value, &.{});
    try testing.expectEqual(failure, try expect_rejected(third));
    node_shared.state_set(rt, work, "shouldThrow", value_module.false_value);
    node_shared.state_set(rt, work, "result", value_module.from_number(8));
    const fourth = try function.call(rt, leading, undefined_value, &.{});
    try expect_pending(fourth);
    try fire_timer(rt, recorded, 1);
    try expect_fulfilled(fourth, value_module.from_number(8));
}

test "a promise fn returns is adopted by the pending calls" {
    //
    // Resolving with a promise queues the thenable job, and running the jobs fulfils
    // the call's promise with its value.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const recorded = try node_shared.state_get(rt, fixture, "recorded");
    const debounce = try node_shared.state_get(rt, fixture, "debounce");
    const inner = promise.create_intrinsic_promise(rt);
    promise.fulfill_promise(rt, inner, value_module.from_number(42));
    const work = make_work(rt, "work", 0, inner);
    const fn_value = try node_shared.state_get(rt, work, "fn");
    const debounced = try function.call(rt, debounce, undefined_value, &.{
        fn_value,
        value_module.from_number(10),
    });
    const made = try function.call(rt, debounced, undefined_value, &.{});
    try fire_timer(rt, recorded, 0);
    try expect_pending(made);
    try testing.expectEqual(@as(?Value, null), promise.run_jobs(rt));
    try expect_fulfilled(made, value_module.from_number(42));
}

test "replacing globals and prototypes changes only the unprotected reads" {
    //
    // With the global Promise replaced, a call still gives an intrinsic promise; with
    // Promise.prototype.then replaced, marking a superseded promise as handled goes
    // through the replacement, as the JavaScript module's then call did; and fn is
    // invoked even when its apply property would throw.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const recorded = try node_shared.state_get(rt, fixture, "recorded");
    const debounce = try node_shared.state_get(rt, fixture, "debounce");
    const work = make_work(rt, "work", 1, value_module.from_number(6));
    const fn_value = try node_shared.state_get(rt, work, "fn");
    const global = runtime_state.intrinsic(rt, .global_object);
    node_shared.define_data(rt, global, "Promise", object.create_plain_object(rt), 7);
    const debounced = try function.call(rt, debounce, undefined_value, &.{
        fn_value,
        value_module.from_number(10),
    });
    const first = try function.call(rt, debounced, undefined_value, &.{});
    const prototype = runtime_state.intrinsic(rt, .promise_prototype);
    try testing.expectEqual(prototype, try object.get_prototype_of(rt, first));
    const then_calls = node_shared.make_array(rt);
    node_shared.state_set(rt, recorded, "thenCalls", then_calls);
    const replacement = node_shared.make_plain_function(rt, fake_then, "then", 2, recorded);
    node_shared.define_data(rt, prototype, "then", replacement, 7);
    const second = try function.call(rt, debounced, undefined_value, &.{});
    try testing.expectEqual(@as(u64, 1), array_module.length_of(then_calls));
    try testing.expectEqual(first, array_module.dense_elements_of(then_calls)[0]);
    node_shared.define_data(rt, fn_value, "apply", value_module.from_number(1), 7);
    try fire_timer(rt, recorded, 0);
    try expect_fulfilled(second, value_module.from_number(6));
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
    // new debounce gives the debounced function, new on a debounced function gives its
    // promise, new cancel gives the object new made and still cancels, and new ref
    // gives the debounced function.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const debounce = try node_shared.state_get(rt, fixture, "debounce");
    const work = make_work(rt, "work", 1, value_module.from_number(2));
    const fn_value = try node_shared.state_get(rt, work, "fn");
    const debounced = try function.construct(rt, debounce, &.{
        fn_value,
        value_module.from_number(10),
    }, debounce);
    try testing.expect(object.is_callable(debounced));
    const made = try function.construct(rt, debounced, &.{}, debounced);
    try expect_pending(made);
    const cancel = try property(rt, debounced, "cancel");
    const cancelled = try function.construct(rt, cancel, &.{}, cancel);
    try testing.expect(value_module.is_object(cancelled));
    try testing.expect(!promise.is_promise(cancelled));
    _ = try expect_rejected(made);
    const ref = try property(rt, debounced, "ref");
    const refed = try function.construct(rt, ref, &.{}, ref);
    try testing.expectEqual(debounced, refed);
}

test "a length getter on fn that throws stops creation before the listener" {
    //
    // Reading fn.length for the debounced function's properties throws out of debounce,
    // and addAbortListener is not reached.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fixture = try make_fixture(rt);
    const recorded = try node_shared.state_get(rt, fixture, "recorded");
    const debounce = try node_shared.state_get(rt, fixture, "debounce");
    const work = make_work(rt, "work", 1, undefined_value);
    const fn_value = try node_shared.state_get(rt, work, "fn");
    const failure = object.create_plain_object(rt);
    node_shared.state_set(rt, recorded, "lengthFailure", failure);
    const getter = node_shared.make_plain_function(rt, length_getter, "get", 0, recorded);
    const fields = object.descriptor_field;
    const descriptor: object.PropertyDescriptor = .{
        .getter = getter,
        .fields = fields.has_get | fields.has_set | fields.has_enumerable |
            fields.has_configurable | fields.configurable,
    };
    try object.define_property_or_throw(rt, fn_value, define.key_of(rt, "length"), &descriptor);
    const signal = make_signal(rt, false, undefined_value);
    const options = make_options(rt, &.{.{
        .name = "signal",
        .value = signal,
    }});
    const outcome = test_runtime.outcome_of(rt, function.call(rt, debounce, undefined_value, &.{
        fn_value,
        value_module.from_number(10),
        options,
    }));
    switch (outcome) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| try testing.expectEqual(failure, thrown),
    }
    try testing.expectEqual(@as(f64, 0), try state_number(rt, recorded, "listenerCount"));
}

//
// A length getter that throws the failure the recorded state holds.
//
fn length_getter(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const recorded = node_shared.state_of(call);
    const failure = try node_shared.state_get(rt, recorded, "lengthFailure");
    return runtime_state.throw_value(rt, failure);
}
