//
// Tests node-events.zig: the EventEmitter constructor and prototype, emitting,
// adding, wrapping and removing listeners, captured rejections, the helper
// functions, the once promise, the on async iterator and addAbortListener, against
// a full runtime with substitutes for node:internal/errors' exports and for
// node:internal/globals/event-target's targetListeners. Promise settlement and
// queued microtasks are read after running the job queue, so no test waits on a
// timer.
//

const std = @import("std");
const node_events = @import("node-events.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const promise = @import("../promise.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const symbol = @import("../symbol.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;

//
// Returns property `name` of `target`, failing the test when reading it throws.
//
fn property(rt: *Runtime, target: Value, name: []const u8) !Value {
    return object.get_property(rt, target, define.key_of(rt, name));
}

//
// Returns the string value of `text`.
//
fn text(rt: *Runtime, bytes: []const u8) Value {
    return node_shared.text_value(rt, bytes);
}

//
// Returns the number value of `value`.
//
fn number(value: f64) Value {
    return value_module.from_number(value);
}

//
// A recorder function body: records `this` and the arguments as one array in its
// held state, throws the held throw value when one is set, and otherwise returns
// the held return value.
//
fn recorder_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const held = define.slots_of(call.callee)[0];
    const entry = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, entry, call.this);
    for (call.arguments) |value| {
        _ = try node_shared.array_push(rt, entry, value);
    }
    const calls = try node_shared.state_get(rt, held, "calls");
    _ = try node_shared.array_push(rt, calls, entry);
    const has_throw = try node_shared.state_get(rt, held, "hasThrow");
    if (has_throw == value_module.true_value) {
        const thrown = try node_shared.state_get(rt, held, "throwValue");
        return runtime_state.throw_value(rt, thrown);
    }
    return node_shared.state_get(rt, held, "returnValue");
}

//
// Makes a recorder function named `name` with its own held state.
//
fn make_recorder(rt: *Runtime, name: []const u8) Value {
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "calls", node_shared.make_array(rt));
    node_shared.state_set(rt, held, "returnValue", undefined_value);
    node_shared.state_set(rt, held, "throwValue", undefined_value);
    node_shared.state_set(rt, held, "hasThrow", value_module.false_value);
    return node_shared.make_plain_function(rt, recorder_body, name, 0, held);
}

//
// Returns the calls a recorder recorded, each an array of `this` then arguments.
//
fn calls_of(rt: *Runtime, recorder: Value) !Value {
    const held = define.slots_of(recorder)[0];
    return node_shared.state_get(rt, held, "calls");
}

//
// Returns how many calls a recorder recorded.
//
fn call_count(rt: *Runtime, recorder: Value) !u64 {
    return node_shared.array_length(rt, try calls_of(rt, recorder));
}

//
// Returns element `index` of the call at `at` a recorder recorded, where element
// zero is `this` and the rest are the arguments.
//
fn call_element(rt: *Runtime, recorder: Value, at: u64, index: u64) !Value {
    const entry = try node_shared.array_at(rt, try calls_of(rt, recorder), at);
    return node_shared.array_at(rt, entry, index);
}

//
// Sets the value a recorder returns.
//
fn set_return(rt: *Runtime, recorder: Value, value: Value) void {
    const held = define.slots_of(recorder)[0];
    node_shared.state_set(rt, held, "returnValue", value);
}

//
// Sets the value a recorder throws.
//
fn set_throw(rt: *Runtime, recorder: Value, value: Value) void {
    const held = define.slots_of(recorder)[0];
    node_shared.state_set(rt, held, "throwValue", value);
    node_shared.state_set(rt, held, "hasThrow", value_module.true_value);
}

//
// An AbortError substituting for node:internal/errors': an object holding the
// message argument, the cause from the options and the name AbortError.
//
fn abort_error_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const this = node_events.effective_this(made, call.this);
    try node_events.set_named(rt, this, "name", text(rt, "AbortError"));
    try node_events.set_named(rt, this, "message", define.argument(call, 0));
    const options = define.argument(call, 1);
    const cause = try node_events.optional_named(rt, options, "cause");
    try node_events.set_named(rt, this, "cause", cause);
    return node_shared.finish_construct(made, this);
}

//
// An error constructor substituting for ERR_INVALID_ARG_TYPE and
// ERR_UNHANDLED_ERROR: an object holding its arguments and a name from its held
// state, with the first argument as its message when that is a string.
//
fn node_error_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const held = define.slots_of(call.callee)[0];
    const made = try node_shared.begin_construct(rt, call);
    const this = node_events.effective_this(made, call.this);
    const name = try node_shared.state_get(rt, held, "errorName");
    try node_events.set_named(rt, this, "name", name);
    const args = try node_events.array_of(rt, call.arguments);
    try node_events.set_named(rt, this, "args", args);
    var message = text(rt, "node error");
    if (value_module.is_string(define.argument(call, 0))) {
        message = define.argument(call, 0);
    }
    try node_events.set_named(rt, this, "message", message);
    return node_shared.finish_construct(made, this);
}

//
// Makes a substitute error constructor with the given error name.
//
fn make_node_error(rt: *Runtime, name: []const u8) Value {
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "errorName", text(rt, name));
    return node_shared.make_plain_function(rt, node_error_body, name, 1, held);
}

//
// inspect substituting for node:internal/errors': a string of the value it was
// given, prefixed so a test can tell it ran.
//
fn inspect_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const value = define.argument(call, 0);
    if (value_module.is_string(value)) {
        return string.concat(rt, text(rt, "inspected:"), value);
    }
    return text(rt, "inspected-value");
}

//
// validateBoolean substituting for node:internal/errors': throws for a value that
// is not a boolean.
//
fn validate_boolean(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    if (!value_module.is_boolean(define.argument(call, 0))) {
        return errors.throw_type_error(rt, "must be of type boolean");
    }
    return undefined_value;
}

//
// validateFunction substituting for node:internal/errors': throws for a value that
// is not a function.
//
fn validate_function(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    if (!node_shared.is_function_value(rt, define.argument(call, 0))) {
        return errors.throw_type_error(rt, "must be of type function");
    }
    return undefined_value;
}

//
// validateNumber substituting for node:internal/errors': throws for a value that is
// not a number of at least the minimum argument.
//
fn validate_number(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const value = define.argument(call, 0);
    if (!value_module.is_number(value)) {
        return errors.throw_type_error(rt, "must be of type number");
    }
    const minimum = value_module.to_number_unchecked(define.argument(call, 2));
    if (value_module.to_number_unchecked(value) < minimum) {
        return errors.throw_range_error(rt, "out of range");
    }
    return undefined_value;
}

//
// validateInteger substituting for node:internal/errors': throws for a value that
// is not an integer of at least the minimum argument.
//
fn validate_integer(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const value = define.argument(call, 0);
    if (!value_module.is_number(value)) {
        return errors.throw_type_error(rt, "must be of type number");
    }
    const given = value_module.to_number_unchecked(value);
    const minimum = value_module.to_number_unchecked(define.argument(call, 2));
    if (given != @floor(given) or given < minimum) {
        return errors.throw_range_error(rt, "out of range");
    }
    return undefined_value;
}

//
// validateObject substituting for node:internal/errors': throws for a value whose
// type is not object, null included.
//
fn validate_object(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    if (!node_shared.has_object_type(define.argument(call, 0))) {
        return errors.throw_type_error(rt, "must be of type object");
    }
    return undefined_value;
}

//
// validateAbortSignal substituting for node:internal/errors': accepts undefined
// and an object holding an aborted property, and throws for anything else.
//
fn validate_abort_signal(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const value = define.argument(call, 0);
    if (value == undefined_value) {
        return undefined_value;
    }
    if (!value_module.is_object(value)) {
        return errors.throw_type_error(rt, "must be an instance of AbortSignal");
    }
    const key = define.key_of(rt, "aborted");
    if (!try object.has_property(rt, value, key)) {
        return errors.throw_type_error(rt, "must be an instance of AbortSignal");
    }
    return undefined_value;
}

//
// isEventTarget standing in for node:internal/globals/event-target's, as node's reads it:
// value?.constructor?.[Symbol.for('nodejs.event_target')].
//
fn is_event_target_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const value = define.argument(call, 0);
    if (!value_module.is_object(value)) {
        return undefined_value;
    }
    const constructor = try node_events.get_named(rt, value, "constructor");
    if (!value_module.is_object(constructor)) {
        return undefined_value;
    }
    return object.get_property(rt, constructor, event_target_flag(rt));
}

//
// Symbol.for('nodejs.event_target'), the flag an EventTarget's constructor holds.
//
fn event_target_flag(rt: *Runtime) Value {
    return @import("symbol.zig").registered_symbol(rt, string.string_from_latin1(rt, "nodejs.event_target"));
}

//
// genericNodeError standing in for node:internal/errors': an object holding the message
// and the given properties.
//
fn generic_node_error_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const made = object.create_plain_object(rt);
    node_shared.define_data(rt, made, "message", define.argument(call, 0), 7);
    const properties = define.argument(call, 1);
    const names = [_][]const u8{ "name", "emitter", "type", "count" };
    for (names) |name| {
        const value = try property(rt, properties, name);
        node_shared.define_data(rt, made, name, value, 7);
    }
    return made;
}

//
// process.emitWarning standing in for the global's: keeps the warning in the module state
// under lastWarning and counts the calls under warningCount.
//
fn emit_warning_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    node_shared.state_set(rt, state, "lastWarning", define.argument(call, 0));
    const count = try node_shared.state_get(rt, state, "warningCount");
    const next = value_module.to_number_unchecked(count) + 1;
    node_shared.state_set(rt, state, "warningCount", number(next));
    return undefined_value;
}

//
//
// validateString substituting for node:internal/errors': throws for a value
// that is not a string.
//
fn validate_string(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    if (!value_module.is_string(define.argument(call, 0))) {
        return errors.throw_type_error(rt, "must be of type string");
    }
    return undefined_value;
}
// Makes the module state and the EventEmitter the way evaluate_events does, with
// the substitutes above for the dependencies, and returns the state.
//
fn make_events(rt: *Runtime) !Value {
    const state = try node_events.make_module_state(rt);
    const abort_error = node_shared.make_plain_function(
        rt,
        abort_error_body,
        "AbortError",
        1,
        state,
    );
    node_shared.state_set(rt, state, "AbortError", abort_error);
    const invalid = make_node_error(rt, "ERR_INVALID_ARG_TYPE");
    node_shared.state_set(rt, state, "ERR_INVALID_ARG_TYPE", invalid);
    const unhandled = make_node_error(rt, "ERR_UNHANDLED_ERROR");
    node_shared.state_set(rt, state, "ERR_UNHANDLED_ERROR", unhandled);
    const invalid_this = make_node_error(rt, "ERR_INVALID_THIS");
    node_shared.state_set(rt, state, "ERR_INVALID_THIS", invalid_this);
    const inspect = node_shared.make_plain_function(rt, inspect_body, "inspect", 1, state);
    node_shared.state_set(rt, state, "inspect", inspect);
    const generic = node_shared.make_plain_function(
        rt,
        generic_node_error_body,
        "genericNodeError",
        2,
        state,
    );
    node_shared.state_set(rt, state, "genericNodeError", generic);
    const process = object.create_plain_object(rt);
    const emit_warning = node_shared.make_plain_function(
        rt,
        emit_warning_body,
        "emitWarning",
        1,
        state,
    );
    node_shared.define_data(rt, process, "emitWarning", emit_warning, 7);
    node_shared.define_global(rt, "process", process, false);
    node_shared.state_set(rt, state, "warningCount", number(0));
    const validators = [_]struct { name: []const u8, body: define.NativeBody }{
        .{ .name = "validateAbortSignal", .body = validate_abort_signal },
        .{ .name = "validateBoolean", .body = validate_boolean },
        .{ .name = "validateFunction", .body = validate_function },
        .{ .name = "validateInteger", .body = validate_integer },
        .{ .name = "validateNumber", .body = validate_number },
        .{ .name = "validateObject", .body = validate_object },
        .{ .name = "validateString", .body = validate_string },
    };
    inline for (validators) |validator| {
        const made = node_shared.make_plain_function(rt, validator.body, validator.name, 2, state);
        node_shared.state_set(rt, state, validator.name, made);
    }
    node_shared.state_set(rt, state, "kEnhanceStackBeforeInspector", symbol.create_symbol(rt, text(rt, "kEnhanceStackBeforeInspector")));
    const emitter = try node_events.create_events(rt, state);
    const is_target = node_shared.make_plain_function(rt, is_event_target_body, "isEventTarget", 1, state);
    const events_key = symbol.create_symbol(rt, text(rt, "kEvents"));
    const resist_key = symbol.create_symbol(rt, text(rt, "kResistStopPropagation"));
    try node_events.register_event_target(rt, emitter, is_target, events_key, resist_key);
    return state;
}

//
// Returns the EventEmitter constructor from the module state.
//
fn emitter_class(rt: *Runtime, state: Value) !Value {
    return node_shared.state_get(rt, state, "EventEmitter");
}

//
// Makes a new EventEmitter with no options.
//
fn new_emitter(rt: *Runtime, state: Value) !Value {
    const class = try emitter_class(rt, state);
    return function.construct(rt, class, &.{}, class);
}

//
// Calls method `name` of `target` with `arguments`.
//
fn call_method(rt: *Runtime, target: Value, name: []const u8, arguments: []const Value) !Value {
    return node_shared.call_method(rt, target, name, arguments);
}

//
// Checks a function's name and length.
//
fn expect_name_length(rt: *Runtime, value: Value, name: []const u8, length: f64) !void {
    try testing.expect(string.equals_latin1(rt, try property(rt, value, "name"), name));
    const actual = value_module.to_number_unchecked(try property(rt, value, "length"));
    try testing.expectEqual(length, actual);
}

//
// Checks the writable, enumerable and configurable attributes of a data property.
//
fn expect_descriptor(
    rt: *Runtime,
    target: Value,
    key: Value,
    writable: bool,
    enumerable: bool,
    configurable: bool,
) !void {
    var descriptor: object.PropertyDescriptor = .{};
    try testing.expect(try object.get_own_property(rt, target, key, &descriptor));
    const fields = object.descriptor_field;
    try testing.expectEqual(writable, descriptor.fields & fields.writable != 0);
    try testing.expectEqual(enumerable, descriptor.fields & fields.enumerable != 0);
    try testing.expectEqual(configurable, descriptor.fields & fields.configurable != 0);
}

//
// The addEventListener of a fake signal or target: records the name, listener and
// options in its held state.
//
fn fake_add_event_listener(
    rt: *Runtime,
    call: *const define.NativeCall,
) runtime_state.Thrown!Value {
    const held = define.slots_of(call.callee)[0];
    const entry = try node_events.array_of(rt, call.arguments);
    const listeners = try node_shared.state_get(rt, held, "listeners");
    _ = try node_shared.array_push(rt, listeners, entry);
    return undefined_value;
}

//
// The removeEventListener of a fake signal or target: takes the first recorded
// listener with the given name and listener out of its held state.
//
fn fake_remove_event_listener(
    rt: *Runtime,
    call: *const define.NativeCall,
) runtime_state.Thrown!Value {
    const held = define.slots_of(call.callee)[0];
    const listeners = try node_shared.state_get(rt, held, "listeners");
    const length = try node_shared.array_length(rt, listeners);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const entry = try node_shared.array_at(rt, listeners, index);
        const name = try node_shared.array_at(rt, entry, 0);
        const listener = try node_shared.array_at(rt, entry, 1);
        const same_name = string.equals(rt, name, define.argument(call, 0));
        if (same_name and listener == define.argument(call, 1)) {
            _ = try node_shared.array_remove_at(rt, listeners, index);
            return undefined_value;
        }
    }
    return undefined_value;
}

//
// Makes a fake AbortSignal or EventTarget: an object with aborted and reason
// properties and addEventListener, removeEventListener and dispatchEvent methods
// recording their listeners in a held state the test reaches through the object.
//
fn make_fake_target(rt: *Runtime) !Value {
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "listeners", node_shared.make_array(rt));
    const target = object.create_plain_object(rt);
    node_shared.define_data(rt, target, "aborted", value_module.false_value, 7);
    node_shared.define_data(rt, target, "reason", undefined_value, 7);
    const add = node_shared.make_plain_function(
        rt,
        fake_add_event_listener,
        "addEventListener",
        2,
        held,
    );
    node_shared.define_data(rt, target, "addEventListener", add, 7);
    const remove = node_shared.make_plain_function(
        rt,
        fake_remove_event_listener,
        "removeEventListener",
        2,
        held,
    );
    node_shared.define_data(rt, target, "removeEventListener", remove, 7);
    const dispatch = make_recorder(rt, "dispatchEvent");
    node_shared.define_data(rt, target, "dispatchEvent", dispatch, 7);
    node_shared.state_set(rt, held, "target", target);
    node_shared.define_data(rt, target, "heldState", held, 7);
    const constructor = object.create_plain_object(rt);
    _ = try object.create_data_property(rt, constructor, event_target_flag(rt), value_module.true_value);
    node_shared.define_data(rt, target, "constructor", constructor, 7);
    return target;
}

//
// Returns the listeners a fake target recorded, each an array of the arguments its
// addEventListener was given.
//
fn fake_listeners(rt: *Runtime, target: Value) !Value {
    const held = try property(rt, target, "heldState");
    return node_shared.state_get(rt, held, "listeners");
}

//
// Fires the listeners a fake target recorded for `name` with `arguments`, taking
// once listeners off first, as a dispatch does.
//
fn fire_fake(rt: *Runtime, target: Value, name: []const u8, arguments: []const Value) !void {
    const listeners = try fake_listeners(rt, target);
    const copy = try node_shared.array_copy(rt, listeners);
    const length = try node_shared.array_length(rt, copy);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const entry = try node_shared.array_at(rt, copy, index);
        const entry_name = try node_shared.array_at(rt, entry, 0);
        if (!string.equals_latin1(rt, entry_name, name)) {
            continue;
        }
        const listener = try node_shared.array_at(rt, entry, 1);
        const options = try node_shared.array_at(rt, entry, 2);
        const once = try node_events.optional_named(rt, options, "once");
        if (once == value_module.true_value) {
            _ = try call_method(rt, target, "removeEventListener", &.{ entry_name, listener });
        }
        _ = try function.call(rt, listener, target, arguments);
    }
}

//
// Aborts a fake signal with `reason` and fires its abort listeners.
//
fn abort_fake(rt: *Runtime, signal: Value, reason: Value) !void {
    try node_events.set_named(rt, signal, "aborted", value_module.true_value);
    try node_events.set_named(rt, signal, "reason", reason);
    try fire_fake(rt, signal, "abort", &.{});
}

//
// Runs the job queue and checks no microtask threw.
//
fn run_jobs(rt: *Runtime) !void {
    try testing.expectEqual(@as(?Value, null), promise.run_jobs(rt));
}

//
// Assigns `value` to property `name` of `target` and returns undefined, so a test
// can read the outcome of an assignment that may throw.
//
fn set_named_value(
    rt: *Runtime,
    target: Value,
    name: []const u8,
    value: Value,
) runtime_state.Thrown!Value {
    try node_events.set_named(rt, target, name, value);
    return undefined_value;
}

test "the constructor, prototype and helpers have node's names, lengths and descriptors" {
    //
    // EventEmitter is a plain constructible function of length one, its accessors
    // are enumerable and configurable, the maximum symbols are fixed, the prototype
    // fields and methods are enumerable assignments with on and off aliasing
    // addListener and removeListener, the helpers keep their names and lengths with
    // once an async function, and the statics sit on the constructor.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_events(rt);
    const class = try emitter_class(rt, state);
    try expect_name_length(rt, class, "EventEmitter", 1);
    try expect_descriptor(rt, class, define.key_of(rt, "prototype"), true, false, false);
    const prototype = try property(rt, class, "prototype");
    try testing.expectEqual(class, try property(rt, prototype, "constructor"));
    try expect_descriptor(rt, prototype, define.key_of(rt, "constructor"), true, false, true);
    const accessors = [_][]const u8{ "captureRejections", "defaultMaxListeners" };
    for (accessors) |name| {
        var descriptor: object.PropertyDescriptor = .{};
        const key = define.key_of(rt, name);
        try testing.expect(try object.get_own_property(rt, class, key, &descriptor));
        const fields = object.descriptor_field;
        try testing.expect(descriptor.fields & fields.enumerable != 0);
        try testing.expect(descriptor.fields & fields.configurable != 0);
        const getter_name = try std.fmt.allocPrint(testing.allocator, "get {s}", .{name});
        defer testing.allocator.free(getter_name);
        try expect_name_length(rt, descriptor.getter, getter_name, 0);
        const setter_name = try std.fmt.allocPrint(testing.allocator, "set {s}", .{name});
        defer testing.allocator.free(setter_name);
        try expect_name_length(rt, descriptor.setter, setter_name, 1);
    }
    const maximum_names = [_][]const u8{
        "kMaxEventTargetListeners",
        "kMaxEventTargetListenersWarned",
    };
    for (maximum_names) |name| {
        try expect_descriptor(rt, class, define.key_of(rt, name), false, false, false);
        const held = try property(rt, class, name);
        try testing.expect(value_module.is_symbol(held));
        try testing.expectEqual(try node_shared.state_get(rt, state, name), held);
    }
    const init = try property(rt, class, "init");
    try expect_name_length(rt, init, "init", 1);
    try expect_descriptor(rt, class, define.key_of(rt, "init"), true, true, true);
    try testing.expectEqual(init, try node_shared.state_get(rt, state, "init"));
    try testing.expectEqual(undefined_value, try property(rt, prototype, "_events"));
    try testing.expectEqual(number(0), try property(rt, prototype, "_eventsCount"));
    try testing.expectEqual(undefined_value, try property(rt, prototype, "_maxListeners"));
    const capture = try node_shared.state_get(rt, state, "kCapture");
    try testing.expectEqual(
        value_module.false_value,
        try object.get_property(rt, prototype, capture),
    );
    try expect_descriptor(rt, prototype, capture, true, true, true);
    const methods = [_]struct { name: []const u8, length: f64 }{
        .{ .name = "setMaxListeners", .length = 1 },
        .{ .name = "getMaxListeners", .length = 0 },
        .{ .name = "emit", .length = 1 },
        .{ .name = "addListener", .length = 2 },
        .{ .name = "prependListener", .length = 2 },
        .{ .name = "once", .length = 2 },
        .{ .name = "prependOnceListener", .length = 2 },
        .{ .name = "removeListener", .length = 2 },
        .{ .name = "removeAllListeners", .length = 1 },
        .{ .name = "listeners", .length = 1 },
        .{ .name = "rawListeners", .length = 1 },
        .{ .name = "listenerCount", .length = 2 },
        .{ .name = "eventNames", .length = 0 },
    };
    for (methods) |method| {
        const value = try property(rt, prototype, method.name);
        try expect_name_length(rt, value, method.name, method.length);
        try expect_descriptor(rt, prototype, define.key_of(rt, method.name), true, true, true);
        _ = try property(rt, value, "prototype");
    }
    try testing.expectEqual(
        try property(rt, prototype, "addListener"),
        try property(rt, prototype, "on"),
    );
    try testing.expectEqual(
        try property(rt, prototype, "removeListener"),
        try property(rt, prototype, "off"),
    );
    const helpers = [_]struct { name: []const u8, length: f64 }{
        .{ .name = "getEventListeners", .length = 2 },
        .{ .name = "listenerCount", .length = 2 },
        .{ .name = "getMaxListeners", .length = 1 },
        .{ .name = "setMaxListeners", .length = 0 },
        .{ .name = "once", .length = 2 },
        .{ .name = "on", .length = 2 },
        .{ .name = "addAbortListener", .length = 2 },
    };
    for (helpers) |helper| {
        const value = try node_shared.state_get(rt, state, helper.name);
        try expect_name_length(rt, value, helper.name, helper.length);
        try testing.expectEqual(value, try property(rt, class, helper.name));
        try expect_descriptor(rt, class, define.key_of(rt, helper.name), true, true, true);
    }
    const once = try node_shared.state_get(rt, state, "once");
    const async_prototype = runtime_state.intrinsic(rt, .async_function_prototype);
    try testing.expectEqual(async_prototype, try object.get_prototype_of(rt, once));
    var descriptor: object.PropertyDescriptor = .{};
    const prototype_key = define.key_of(rt, "prototype");
    try testing.expect(!try object.get_own_property(rt, once, prototype_key, &descriptor));
    try testing.expectEqual(class, try property(rt, class, "EventEmitter"));
    try testing.expectEqual(value_module.false_value, try property(rt, class, "usingDomains"));
    const monitor = try node_shared.state_get(rt, state, "errorMonitor");
    try testing.expectEqual(monitor, try property(rt, class, "errorMonitor"));
    const monitor_description = symbol.description_of(monitor);
    try testing.expect(string.equals_latin1(rt, monitor_description, "events.errorMonitor"));
    const rejection = try property(rt, class, "captureRejectionSymbol");
    const rejection_description = symbol.description_of(rejection);
    try testing.expect(string.equals_latin1(rt, rejection_description, "nodejs.rejection"));
    const symbol_global = try node_shared.read_global(rt, "Symbol");
    const for_name = text(rt, "nodejs.rejection");
    const registered = try node_shared.call_method(rt, symbol_global, "for", &.{for_name});
    try testing.expectEqual(registered, rejection);
    const descriptions = [_]struct { name: []const u8, description: []const u8 }{
        .{ .name = "kCapture", .description = "kCapture" },
        .{ .name = "kShapeMode", .description = "shapeMode" },
        .{ .name = "kMaxEventTargetListeners", .description = "events.maxEventTargetListeners" },
        .{
            .name = "kMaxEventTargetListenersWarned",
            .description = "events.maxEventTargetListenersWarned",
        },
        .{ .name = "kFirstEventParam", .description = "nodejs.kFirstEventParam" },
        .{ .name = "kResistStopPropagation", .description = "kResistStopPropagation" },
    };
    for (descriptions) |entry| {
        const held = try node_shared.state_get(rt, state, entry.name);
        const description = symbol.description_of(held);
        try testing.expect(string.equals_latin1(rt, description, entry.description));
    }

    const class_keys = try node_events.reflect_own_keys(rt, class);
    const expected_class_keys = [_][]const u8{
        "length",                "name",
        "prototype",             "captureRejections",
        "defaultMaxListeners",   "kMaxEventTargetListeners",
        "kMaxEventTargetListenersWarned", "init",
        "EventEmitter",          "usingDomains",
        "captureRejectionSymbol", "EventEmitterAsyncResource",
        "errorMonitor",
        "once",                  "on",
        "getEventListeners",     "listenerCount",
        "getMaxListeners",       "setMaxListeners",
        "addAbortListener",
    };
    try testing.expectEqual(
        @as(u64, expected_class_keys.len),
        try node_shared.array_length(rt, class_keys),
    );
    for (expected_class_keys, 0..) |name, index| {
        const key = try node_shared.array_at(rt, class_keys, index);
        try testing.expect(string.equals_latin1(rt, key, name));
    }
    const prototype_keys = try node_events.reflect_own_keys(rt, prototype);
    const expected_prototype_keys = [_][]const u8{
        "constructor",       "_events",
        "_eventsCount",      "_maxListeners",
        "setMaxListeners",   "getMaxListeners",
        "emit",              "addListener",
        "on",                "prependListener",
        "once",              "prependOnceListener",
        "removeListener",    "off",
        "removeAllListeners", "listeners",
        "rawListeners",      "listenerCount",
        "eventNames",
    };
    try testing.expectEqual(
        @as(u64, expected_prototype_keys.len + 1),
        try node_shared.array_length(rt, prototype_keys),
    );
    for (expected_prototype_keys, 0..) |name, index| {
        const key = try node_shared.array_at(rt, prototype_keys, index);
        try testing.expect(string.equals_latin1(rt, key, name));
    }
    const last_key = try node_shared.array_at(rt, prototype_keys, expected_prototype_keys.len);
    try testing.expectEqual(capture, last_key);
}

test "new EventEmitter, a subclass call and init set an emitter up" {
    //
    // A new emitter holds a null-prototype events object, a zero count, an
    // undefined maximum, the marked mode false and captureRejections from the
    // options; calling the constructor on an object with the prototype sets that
    // object up; a second init marks the mode true; a bad captureRejections option
    // throws through the validator.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_events(rt);
    const class = try emitter_class(rt, state);
    const emitter = try new_emitter(rt, state);
    const prototype = try property(rt, class, "prototype");
    try testing.expectEqual(prototype, try object.get_prototype_of(rt, emitter));
    const events = try property(rt, emitter, "_events");
    try testing.expectEqual(value_module.null_value, try object.get_prototype_of(rt, events));
    try testing.expectEqual(number(0), try property(rt, emitter, "_eventsCount"));
    try testing.expectEqual(undefined_value, try property(rt, emitter, "_maxListeners"));
    const marked = try node_shared.state_get(rt, state, "kShapeMode");
    try testing.expectEqual(value_module.false_value, try object.get_property(rt, emitter, marked));
    const capture = try node_shared.state_get(rt, state, "kCapture");
    try testing.expectEqual(
        value_module.false_value,
        try object.get_property(rt, emitter, capture),
    );
    const options = object.create_plain_object(rt);
    node_shared.define_data(rt, options, "captureRejections", value_module.true_value, 7);
    const capturing = try function.construct(rt, class, &.{options}, class);
    try testing.expectEqual(
        value_module.true_value,
        try object.get_property(rt, capturing, capture),
    );
    const subclass = object.create_object(rt, prototype);
    _ = try function.call(rt, class, subclass, &.{});
    try testing.expect(value_module.is_object(try property(rt, subclass, "_events")));
    const init = try property(rt, class, "init");
    _ = try function.call(rt, init, emitter, &.{});
    try testing.expectEqual(value_module.true_value, try object.get_property(rt, emitter, marked));
    const bad = object.create_plain_object(rt);
    node_shared.define_data(rt, bad, "captureRejections", number(1), 7);
    const outcome = test_runtime.outcome_of(rt, function.construct(rt, class, &.{bad}, class));
    try test_runtime.expect_thrown(rt, outcome, "TypeError");
    const plain = object.create_plain_object(rt);
    _ = try function.call(rt, init, plain, &.{});
    try testing.expect(value_module.is_object(try property(rt, plain, "_events")));
}

test "emit runs listeners in order and reports whether any ran" {
    //
    // addListener, on, prependListener and a symbol type keep their order, emit
    // passes its arguments with the emitter as this and returns true, an unknown
    // type returns false, and a listener added during an emit waits for the next
    // one because the list is copied.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_events(rt);
    const emitter = try new_emitter(rt, state);
    const first = make_recorder(rt, "first");
    const second = make_recorder(rt, "second");
    const front = make_recorder(rt, "front");
    try testing.expectEqual(
        emitter,
        try call_method(rt, emitter, "on", &.{ text(rt, "go"), first }),
    );
    _ = try call_method(rt, emitter, "addListener", &.{ text(rt, "go"), second });
    _ = try call_method(rt, emitter, "prependListener", &.{ text(rt, "go"), front });
    const ran = try call_method(
        rt,
        emitter,
        "emit",
        &.{ text(rt, "go"), number(1), text(rt, "two") },
    );
    try testing.expectEqual(value_module.true_value, ran);
    for ([_]Value{ front, first, second }) |recorder| {
        try testing.expectEqual(@as(u64, 1), try call_count(rt, recorder));
        try testing.expectEqual(emitter, try call_element(rt, recorder, 0, 0));
        try testing.expectEqual(number(1), try call_element(rt, recorder, 0, 1));
        try testing.expect(string.equals_latin1(rt, try call_element(rt, recorder, 0, 2), "two"));
    }
    const missing = try call_method(rt, emitter, "emit", &.{text(rt, "missing")});
    try testing.expectEqual(value_module.false_value, missing);
    const kind = symbol.create_symbol(rt, text(rt, "kind"));
    _ = try call_method(rt, emitter, "on", &.{ kind, first });
    _ = try call_method(rt, emitter, "emit", &.{kind});
    try testing.expectEqual(@as(u64, 2), try call_count(rt, first));
    const names = try call_method(rt, emitter, "eventNames", &.{});
    try testing.expectEqual(@as(u64, 2), try node_shared.array_length(rt, names));
    const bad = test_runtime.outcome_of(
        rt,
        call_method(rt, emitter, "on", &.{ text(rt, "go"), number(1) }),
    );
    try test_runtime.expect_thrown(rt, bad, "TypeError");
}

test "newListener and removeListener events run around changes" {
    //
    // Adding a listener emits newListener with the type and the unwrapped listener
    // before it is added, removing one emits removeListener, and the counts,
    // listener lists and event names follow each change.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_events(rt);
    const emitter = try new_emitter(rt, state);
    const watched = make_recorder(rt, "watched");
    _ = try call_method(rt, emitter, "on", &.{ text(rt, "newListener"), watched });
    const removed = make_recorder(rt, "removed");
    _ = try call_method(rt, emitter, "on", &.{ text(rt, "removeListener"), removed });
    const listener = make_recorder(rt, "listener");
    _ = try call_method(rt, emitter, "once", &.{ text(rt, "go"), listener });
    try testing.expectEqual(@as(u64, 2), try call_count(rt, watched));
    try testing.expect(string.equals_latin1(rt, try call_element(rt, watched, 1, 1), "go"));
    try testing.expectEqual(listener, try call_element(rt, watched, 1, 2));
    const count = try call_method(rt, emitter, "listenerCount", &.{text(rt, "go")});
    try testing.expectEqual(number(1), count);
    const matching = try call_method(rt, emitter, "listenerCount", &.{ text(rt, "go"), listener });
    try testing.expectEqual(number(1), matching);
    const other = make_recorder(rt, "other");
    const unmatched = try call_method(rt, emitter, "listenerCount", &.{ text(rt, "go"), other });
    try testing.expectEqual(number(0), unmatched);
    const listed = try call_method(rt, emitter, "listeners", &.{text(rt, "go")});
    try testing.expectEqual(listener, try node_shared.array_at(rt, listed, 0));
    const raw = try call_method(rt, emitter, "rawListeners", &.{text(rt, "go")});
    const wrapper = try node_shared.array_at(rt, raw, 0);
    try testing.expect(wrapper != listener);
    try testing.expectEqual(listener, try property(rt, wrapper, "listener"));
    try expect_name_length(rt, wrapper, "wrapper", 0);
    _ = try call_method(rt, emitter, "emit", &.{text(rt, "go")});
    try testing.expectEqual(@as(u64, 1), try call_count(rt, listener));
    try testing.expectEqual(@as(u64, 1), try call_count(rt, removed));
    try testing.expect(string.equals_latin1(rt, try call_element(rt, removed, 0, 1), "go"));
    _ = try call_method(rt, emitter, "emit", &.{text(rt, "go")});
    try testing.expectEqual(@as(u64, 1), try call_count(rt, listener));
    const empty = try call_method(rt, emitter, "listeners", &.{text(rt, "go")});
    try testing.expectEqual(@as(u64, 0), try node_shared.array_length(rt, empty));
}

test "removeListener and removeAllListeners take listeners off" {
    //
    // Removing one of several keeps the rest in order, removing the last of a type
    // deletes the entry, removeAllListeners with a type and with no argument clear
    // what they should, and an emitter with no events object returns itself from
    // each removal.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_events(rt);
    const emitter = try new_emitter(rt, state);
    const first = make_recorder(rt, "first");
    const second = make_recorder(rt, "second");
    const third = make_recorder(rt, "third");
    for ([_]Value{ first, second, third }) |listener| {
        _ = try call_method(rt, emitter, "on", &.{ text(rt, "go"), listener });
    }
    _ = try call_method(rt, emitter, "on", &.{ text(rt, "stop"), first });
    try testing.expectEqual(
        emitter,
        try call_method(rt, emitter, "off", &.{ text(rt, "go"), second }),
    );
    const listed = try call_method(rt, emitter, "listeners", &.{text(rt, "go")});
    try testing.expectEqual(@as(u64, 2), try node_shared.array_length(rt, listed));
    try testing.expectEqual(first, try node_shared.array_at(rt, listed, 0));
    try testing.expectEqual(third, try node_shared.array_at(rt, listed, 1));
    _ = try call_method(rt, emitter, "removeListener", &.{ text(rt, "go"), first });
    const single = try call_method(rt, emitter, "listeners", &.{text(rt, "go")});
    try testing.expectEqual(third, try node_shared.array_at(rt, single, 0));
    _ = try call_method(rt, emitter, "removeAllListeners", &.{text(rt, "go")});
    const names = try call_method(rt, emitter, "eventNames", &.{});
    try testing.expectEqual(@as(u64, 1), try node_shared.array_length(rt, names));
    _ = try call_method(rt, emitter, "removeAllListeners", &.{});
    const cleared = try call_method(rt, emitter, "eventNames", &.{});
    try testing.expectEqual(@as(u64, 0), try node_shared.array_length(rt, cleared));
    try testing.expectEqual(number(0), try property(rt, emitter, "_eventsCount"));
    const bare = object.create_plain_object(rt);
    const class = try emitter_class(rt, state);
    const prototype = try property(rt, class, "prototype");
    const remove = try property(rt, prototype, "removeListener");
    try testing.expectEqual(bare, try function.call(rt, remove, bare, &.{ text(rt, "go"), first }));
    const remove_all = try property(rt, prototype, "removeAllListeners");
    try testing.expectEqual(bare, try function.call(rt, remove_all, bare, &.{}));
    const listeners = try property(rt, prototype, "listeners");
    const none = try function.call(rt, listeners, bare, &.{text(rt, "go")});
    try testing.expectEqual(@as(u64, 0), try node_shared.array_length(rt, none));
}

test "removeAllListeners emits removeListener for each removal" {
    //
    // With a removeListener listener present, clearing every type removes each
    // listener through removeListener so the event runs for each, then the
    // removeListener listeners themselves, leaving a fresh events object.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_events(rt);
    const emitter = try new_emitter(rt, state);
    const removed = make_recorder(rt, "removed");
    _ = try call_method(rt, emitter, "on", &.{ text(rt, "removeListener"), removed });
    const first = make_recorder(rt, "first");
    const second = make_recorder(rt, "second");
    _ = try call_method(rt, emitter, "on", &.{ text(rt, "go"), first });
    _ = try call_method(rt, emitter, "on", &.{ text(rt, "go"), second });
    _ = try call_method(rt, emitter, "on", &.{ text(rt, "stop"), first });
    _ = try call_method(rt, emitter, "removeAllListeners", &.{});
    try testing.expectEqual(@as(u64, 3), try call_count(rt, removed));
    try testing.expectEqual(number(0), try property(rt, emitter, "_eventsCount"));
    const events = try property(rt, emitter, "_events");
    try testing.expectEqual(value_module.null_value, try object.get_prototype_of(rt, events));
    const names = try call_method(rt, emitter, "eventNames", &.{});
    try testing.expectEqual(@as(u64, 0), try node_shared.array_length(rt, names));
}

test "the marked mode keeps a removed entry and still emits removeListener" {
    //
    // An emitter whose init ran twice holds the marked mode, so removing its only
    // listener of a type leaves the entry undefined instead of deleting it, emitting
    // removeListener as node v26 does, and removeAllListeners clears the mark.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_events(rt);
    const emitter = try new_emitter(rt, state);
    const removed = make_recorder(rt, "removed");
    _ = try call_method(rt, emitter, "on", &.{ text(rt, "removeListener"), removed });
    const class = try emitter_class(rt, state);
    const init = try property(rt, class, "init");
    _ = try function.call(rt, init, emitter, &.{});
    const listener = make_recorder(rt, "listener");
    _ = try call_method(rt, emitter, "on", &.{ text(rt, "go"), listener });
    _ = try call_method(rt, emitter, "removeListener", &.{ text(rt, "go"), listener });
    try testing.expectEqual(@as(u64, 1), try call_count(rt, removed));
    const events = try property(rt, emitter, "_events");
    var descriptor: object.PropertyDescriptor = .{};
    const key = define.key_of(rt, "go");
    try testing.expect(try object.get_own_property(rt, events, key, &descriptor));
    try testing.expectEqual(undefined_value, descriptor.value);
    _ = try call_method(rt, emitter, "removeAllListeners", &.{});
    const marked = try node_shared.state_get(rt, state, "kShapeMode");
    try testing.expectEqual(value_module.false_value, try object.get_property(rt, emitter, marked));
}

test "maximum listeners are set, read and warned about" {
    //
    // An emitter reads the default of ten, setMaxListeners changes its own and
    // validates, the constructor accessor changes the default for new emitters and
    // rejects a bad value, and passing the maximum emits one MaxListenersExceededWarning
    // through process.emitWarning and marks the listener array warned.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_events(rt);
    const class = try emitter_class(rt, state);
    const emitter = try new_emitter(rt, state);
    try testing.expectEqual(number(10), try call_method(rt, emitter, "getMaxListeners", &.{}));
    try testing.expectEqual(
        emitter,
        try call_method(rt, emitter, "setMaxListeners", &.{number(2)}),
    );
    try testing.expectEqual(number(2), try call_method(rt, emitter, "getMaxListeners", &.{}));
    const bad = test_runtime.outcome_of(
        rt,
        call_method(rt, emitter, "setMaxListeners", &.{number(-1)}),
    );
    try test_runtime.expect_thrown(rt, bad, "RangeError");
    const first = make_recorder(rt, "first");
    const second = make_recorder(rt, "second");
    const third = make_recorder(rt, "third");
    for ([_]Value{ first, second, third }) |listener| {
        _ = try call_method(rt, emitter, "on", &.{ text(rt, "go"), listener });
    }
    const events = try property(rt, emitter, "_events");
    const list = try property(rt, events, "go");
    try testing.expectEqual(value_module.true_value, try property(rt, list, "warned"));
    try testing.expectEqual(number(1), try node_shared.state_get(rt, state, "warningCount"));
    const warning = try node_shared.state_get(rt, state, "lastWarning");
    try testing.expect(string.equals_latin1(rt, try property(rt, warning, "name"), "MaxListenersExceededWarning"));
    try testing.expectEqual(emitter, try property(rt, warning, "emitter"));
    try testing.expect(string.equals_latin1(rt, try property(rt, warning, "type"), "go"));
    try testing.expectEqual(number(3), try property(rt, warning, "count"));
    const message = "Possible EventEmitter memory leak detected. 3 go listeners added to " ++
        "inspected-value. MaxListeners is 2. Use emitter.setMaxListeners() to increase limit";
    try testing.expect(string.equals_latin1(rt, try property(rt, warning, "message"), message));
    _ = try call_method(rt, emitter, "on", &.{ text(rt, "go"), make_recorder(rt, "fourth") });
    try testing.expectEqual(number(1), try node_shared.state_get(rt, state, "warningCount"));
    try node_events.set_named(rt, class, "defaultMaxListeners", number(4));
    try testing.expectEqual(number(4), try property(rt, class, "defaultMaxListeners"));
    const fresh = try new_emitter(rt, state);
    try testing.expectEqual(number(4), try call_method(rt, fresh, "getMaxListeners", &.{}));
    const outcome = test_runtime.outcome_of(
        rt,
        set_named_value(rt, class, "defaultMaxListeners", text(rt, "many")),
    );
    try test_runtime.expect_thrown(rt, outcome, "TypeError");
    try testing.expectEqual(number(4), try property(rt, class, "defaultMaxListeners"));
}

test "an unhandled error event throws and errorMonitor runs first" {
    //
    // Emitting "error" with an Error and no listener throws that error, with a
    // value that is no Error it throws ERR_UNHANDLED_ERROR holding the value as its
    // context and its inspected form as the message, and errorMonitor listeners run
    // before either, as they do when an error listener handles the event.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_events(rt);
    const emitter = try new_emitter(rt, state);
    const monitor = try node_shared.state_get(rt, state, "errorMonitor");
    const watched = make_recorder(rt, "watched");
    _ = try call_method(rt, emitter, "on", &.{ monitor, watched });
    const error_constructor = runtime_state.intrinsic(rt, .error_constructor);
    const failure = try function.construct(
        rt,
        error_constructor,
        &.{text(rt, "boom")},
        error_constructor,
    );
    const outcome = test_runtime.outcome_of(
        rt,
        call_method(rt, emitter, "emit", &.{ text(rt, "error"), failure }),
    );
    switch (outcome) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| try testing.expectEqual(failure, thrown),
    }
    try testing.expectEqual(@as(u64, 1), try call_count(rt, watched));
    try testing.expectEqual(failure, try call_element(rt, watched, 0, 1));
    const second = test_runtime.outcome_of(
        rt,
        call_method(rt, emitter, "emit", &.{ text(rt, "error"), text(rt, "bad") }),
    );
    switch (second) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| {
            const thrown_name = try property(rt, thrown, "name");
            try testing.expect(string.equals_latin1(rt, thrown_name, "ERR_UNHANDLED_ERROR"));
            const thrown_message = try property(rt, thrown, "message");
            try testing.expect(string.equals_latin1(rt, thrown_message, "inspected:bad"));
            const thrown_context = try property(rt, thrown, "context");
            try testing.expect(string.equals_latin1(rt, thrown_context, "bad"));
        },
    }
    const handled = make_recorder(rt, "handled");
    _ = try call_method(rt, emitter, "on", &.{ text(rt, "error"), handled });
    const ran = try call_method(rt, emitter, "emit", &.{ text(rt, "error"), failure });
    try testing.expectEqual(value_module.true_value, ran);
    try testing.expectEqual(@as(u64, 1), try call_count(rt, handled));
    try testing.expectEqual(@as(u64, 3), try call_count(rt, watched));
}

test "captured rejections reach the error event or the rejection handler" {
    //
    // With captureRejections on, a listener returning a rejected promise emits
    // "error" with the reason from a microtask, an emitter with a
    // Symbol.for("nodejs.rejection") method gets the reason, type and arguments
    // there instead, and the constructor accessor validates and sets the prototype
    // default.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_events(rt);
    const class = try emitter_class(rt, state);
    try node_events.set_named(rt, class, "captureRejections", value_module.true_value);
    try testing.expectEqual(value_module.true_value, try property(rt, class, "captureRejections"));
    const bad = test_runtime.outcome_of(
        rt,
        set_named_value(rt, class, "captureRejections", number(1)),
    );
    try test_runtime.expect_thrown(rt, bad, "TypeError");
    const emitter = try new_emitter(rt, state);
    const handled = make_recorder(rt, "handled");
    _ = try call_method(rt, emitter, "on", &.{ text(rt, "error"), handled });
    const listener = make_recorder(rt, "listener");
    const reason = text(rt, "rejected");
    set_return(rt, listener, try node_events.promise_reject(rt, reason));
    _ = try call_method(rt, emitter, "on", &.{ text(rt, "go"), listener });
    _ = try call_method(rt, emitter, "emit", &.{text(rt, "go")});
    try testing.expectEqual(@as(u64, 0), try call_count(rt, handled));
    try run_jobs(rt);
    try testing.expectEqual(@as(u64, 1), try call_count(rt, handled));
    try testing.expectEqual(reason, try call_element(rt, handled, 0, 1));
    const rejection = try node_shared.state_get(rt, state, "kRejection");
    const handler = make_recorder(rt, "handler");
    try object.set_property(rt, emitter, rejection, handler);
    _ = try call_method(rt, emitter, "emit", &.{ text(rt, "go"), number(7) });
    try run_jobs(rt);
    try testing.expectEqual(@as(u64, 1), try call_count(rt, handler));
    try testing.expectEqual(emitter, try call_element(rt, handler, 0, 0));
    try testing.expectEqual(reason, try call_element(rt, handler, 0, 1));
    try testing.expect(string.equals_latin1(rt, try call_element(rt, handler, 0, 2), "go"));
    try testing.expectEqual(number(7), try call_element(rt, handler, 0, 3));
    try node_events.set_named(rt, class, "captureRejections", value_module.false_value);
}

test "the helper functions read emitters and EventTargets" {
    //
    // getEventListeners and listenerCount read an emitter through its methods and
    // a target through its kEvents list, getMaxListeners reads each kind, and a
    // value that is neither throws ERR_INVALID_ARG_TYPE naming the argument.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_events(rt);
    const emitter = try new_emitter(rt, state);
    const listener = make_recorder(rt, "listener");
    _ = try call_method(rt, emitter, "on", &.{ text(rt, "go"), listener });
    const get_listeners = try node_shared.state_get(rt, state, "getEventListeners");
    const found = try function.call(
        rt,
        get_listeners,
        undefined_value,
        &.{ emitter, text(rt, "go") },
    );
    try testing.expectEqual(listener, try node_shared.array_at(rt, found, 0));
    const count = try node_shared.state_get(rt, state, "listenerCount");
    const counted = try function.call(rt, count, undefined_value, &.{ emitter, text(rt, "go") });
    try testing.expectEqual(number(1), counted);
    const target = try make_fake_target(rt);
    // The target's list as node's EventTarget keeps it: target[kEvents] maps the type to a
    // root whose next starts the linked listeners.
    const second_node = object.create_plain_object(rt);
    node_shared.define_data(rt, second_node, "listener", listener, 7);
    node_shared.define_data(rt, second_node, "next", undefined_value, 7);
    const first_node = object.create_plain_object(rt);
    node_shared.define_data(rt, first_node, "listener", listener, 7);
    node_shared.define_data(rt, first_node, "next", second_node, 7);
    const root = object.create_plain_object(rt);
    node_shared.define_data(rt, root, "size", number(2), 7);
    node_shared.define_data(rt, root, "next", first_node, 7);
    const events_map = try node_shared.make_map(rt);
    _ = try node_shared.call_map(rt, events_map, "set", &.{ text(rt, "go"), root });
    _ = try object.create_data_property(rt, target, try node_shared.state_get(rt, state, "kEvents"), events_map);
    _ = try object.create_data_property(rt, target, try node_shared.state_get(rt, state, "kMaxEventTargetListeners"), number(10));
    const from_target = try function.call(
        rt,
        get_listeners,
        undefined_value,
        &.{ target, text(rt, "go") },
    );
    try testing.expectEqual(@as(u64, 2), try node_shared.array_length(rt, from_target));
    try testing.expectEqual(listener, try node_shared.array_at(rt, from_target, 1));
    const target_count = try function.call(
        rt,
        count,
        undefined_value,
        &.{ target, text(rt, "go") },
    );
    try testing.expectEqual(number(2), target_count);
    const get_maximum = try node_shared.state_get(rt, state, "getMaxListeners");
    const emitter_maximum = try function.call(rt, get_maximum, undefined_value, &.{emitter});
    try testing.expectEqual(number(10), emitter_maximum);
    const target_maximum = try function.call(rt, get_maximum, undefined_value, &.{target});
    try testing.expectEqual(number(10), target_maximum);
    const outcome = test_runtime.outcome_of(
        rt,
        function.call(rt, get_listeners, undefined_value, &.{ number(1), text(rt, "go") }),
    );
    switch (outcome) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| {
            const name = try property(rt, thrown, "name");
            try testing.expect(string.equals_latin1(rt, name, "ERR_INVALID_ARG_TYPE"));
            const args = try property(rt, thrown, "args");
            const first = try node_shared.array_at(rt, args, 0);
            try testing.expect(string.equals_latin1(rt, first, "emitter"));
        },
    }
    const null_count = test_runtime.outcome_of(
        rt,
        function.call(rt, count, undefined_value, &.{ value_module.null_value, text(rt, "go") }),
    );
    try test_runtime.expect_thrown(rt, null_count, "TypeError");
}

test "setMaxListeners sets targets or the module default" {
    //
    // With no targets it changes the default the constructor accessor reads and
    // new emitters get, with targets it sets an EventTarget through the module
    // symbols and clears its warned mark, sets an emitter through its method, and
    // throws for a value that is neither after setting the ones before it.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_events(rt);
    const class = try emitter_class(rt, state);
    const set_maximum = try node_shared.state_get(rt, state, "setMaxListeners");
    const result = try function.call(rt, set_maximum, undefined_value, &.{number(3)});
    try testing.expectEqual(undefined_value, result);
    try testing.expectEqual(number(3), try property(rt, class, "defaultMaxListeners"));
    const emitter = try new_emitter(rt, state);
    try testing.expectEqual(number(3), try call_method(rt, emitter, "getMaxListeners", &.{}));
    _ = try function.call(rt, set_maximum, undefined_value, &.{});
    try testing.expectEqual(number(3), try property(rt, class, "defaultMaxListeners"));
    const target = try make_fake_target(rt);
    const warned = try node_shared.state_get(rt, state, "kMaxEventTargetListenersWarned");
    try object.set_property(rt, target, warned, value_module.true_value);
    _ = try function.call(rt, set_maximum, undefined_value, &.{ number(5), target, emitter });
    const maximum = try node_shared.state_get(rt, state, "kMaxEventTargetListeners");
    try testing.expectEqual(number(5), try object.get_property(rt, target, maximum));
    try testing.expectEqual(value_module.false_value, try object.get_property(rt, target, warned));
    try testing.expectEqual(number(5), try call_method(rt, emitter, "getMaxListeners", &.{}));
    const get_maximum = try node_shared.state_get(rt, state, "getMaxListeners");
    try testing.expectEqual(
        number(5),
        try function.call(rt, get_maximum, undefined_value, &.{target}),
    );
    const outcome = test_runtime.outcome_of(
        rt,
        function.call(rt, set_maximum, undefined_value, &.{ number(6), target, number(1) }),
    );
    switch (outcome) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| {
            const args = try property(rt, thrown, "args");
            const first = try node_shared.array_at(rt, args, 0);
            try testing.expect(string.equals_latin1(rt, first, "eventTargets"));
        },
    }
    try testing.expectEqual(number(6), try object.get_property(rt, target, maximum));
}

test "once resolves with the event arguments and cleans up" {
    //
    // The promise resolves with the array of the next event's arguments, the error
    // and abort listeners come off, and an "error" event first rejects with the
    // error and takes the result listener off.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_events(rt);
    const emitter = try new_emitter(rt, state);
    const once = try node_shared.state_get(rt, state, "once");
    const signal = try make_fake_target(rt);
    const options = object.create_plain_object(rt);
    node_shared.define_data(rt, options, "signal", signal, 7);
    const made = try function.call(
        rt,
        once,
        undefined_value,
        &.{ emitter, text(rt, "go"), options },
    );
    try testing.expectEqual(object_layout.promise_state.pending, promise.promise_of(made).state);
    _ = try call_method(rt, emitter, "emit", &.{ text(rt, "go"), number(1), text(rt, "two") });
    try run_jobs(rt);
    try testing.expectEqual(object_layout.promise_state.fulfilled, promise.promise_of(made).state);
    const args = promise.promise_of(made).result;
    try testing.expectEqual(number(1), try node_shared.array_at(rt, args, 0));
    try testing.expect(string.equals_latin1(rt, try node_shared.array_at(rt, args, 1), "two"));
    try testing.expectEqual(
        @as(u64, 0),
        try node_shared.array_length(rt, try fake_listeners(rt, signal)),
    );
    const names = try call_method(rt, emitter, "eventNames", &.{});
    try testing.expectEqual(@as(u64, 0), try node_shared.array_length(rt, names));
    const second = try function.call(rt, once, undefined_value, &.{ emitter, text(rt, "go") });
    const failure = text(rt, "failed");
    _ = try call_method(rt, emitter, "emit", &.{ text(rt, "error"), failure });
    try run_jobs(rt);
    try testing.expectEqual(object_layout.promise_state.rejected, promise.promise_of(second).state);
    try testing.expectEqual(failure, promise.promise_of(second).result);
    const after = try call_method(rt, emitter, "eventNames", &.{});
    try testing.expectEqual(@as(u64, 0), try node_shared.array_length(rt, after));
}

test "once rejects for an abort, an aborted signal and bad options" {
    //
    // A signal aborting rejects with an AbortError holding the reason as its
    // cause, a signal already aborted and options that fail validation reject
    // instead of throwing, as the async function gives them.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_events(rt);
    const emitter = try new_emitter(rt, state);
    const once = try node_shared.state_get(rt, state, "once");
    const signal = try make_fake_target(rt);
    const options = object.create_plain_object(rt);
    node_shared.define_data(rt, options, "signal", signal, 7);
    const made = try function.call(
        rt,
        once,
        undefined_value,
        &.{ emitter, text(rt, "go"), options },
    );
    const reason = text(rt, "stopped");
    try abort_fake(rt, signal, reason);
    try run_jobs(rt);
    try testing.expectEqual(object_layout.promise_state.rejected, promise.promise_of(made).state);
    const aborted = promise.promise_of(made).result;
    try testing.expect(string.equals_latin1(rt, try property(rt, aborted, "name"), "AbortError"));
    try testing.expectEqual(reason, try property(rt, aborted, "cause"));
    const again = try function.call(
        rt,
        once,
        undefined_value,
        &.{ emitter, text(rt, "go"), options },
    );
    try run_jobs(rt);
    try testing.expectEqual(object_layout.promise_state.rejected, promise.promise_of(again).state);
    const bad = try function.call(
        rt,
        once,
        undefined_value,
        &.{ emitter, text(rt, "go"), number(1) },
    );
    try run_jobs(rt);
    try testing.expectEqual(object_layout.promise_state.rejected, promise.promise_of(bad).state);
    const bad_signal = object.create_plain_object(rt);
    node_shared.define_data(rt, bad_signal, "signal", number(1), 7);
    const rejected = try function.call(
        rt,
        once,
        undefined_value,
        &.{ emitter, text(rt, "go"), bad_signal },
    );
    try run_jobs(rt);
    try testing.expectEqual(
        object_layout.promise_state.rejected,
        promise.promise_of(rejected).state,
    );
}

test "once works on an EventTarget and for the error event" {
    //
    // A target with only addEventListener gets the resolver with the once and
    // resist-stop-propagation flags, firing it resolves, and once for "error"
    // adds no second error listener.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_events(rt);
    const once = try node_shared.state_get(rt, state, "once");
    const target = try make_fake_target(rt);
    const made = try function.call(rt, once, undefined_value, &.{ target, text(rt, "go") });
    const listeners = try fake_listeners(rt, target);
    try testing.expectEqual(@as(u64, 1), try node_shared.array_length(rt, listeners));
    const entry = try node_shared.array_at(rt, listeners, 0);
    const flags = try node_shared.array_at(rt, entry, 2);
    try testing.expectEqual(value_module.null_value, try object.get_prototype_of(rt, flags));
    try testing.expectEqual(value_module.true_value, try property(rt, flags, "once"));
    const resist = try node_shared.state_get(rt, state, "kResistStopPropagation");
    try testing.expectEqual(value_module.true_value, try object.get_property(rt, flags, resist));
    try fire_fake(rt, target, "go", &.{number(9)});
    try run_jobs(rt);
    try testing.expectEqual(object_layout.promise_state.fulfilled, promise.promise_of(made).state);
    const args = promise.promise_of(made).result;
    try testing.expectEqual(number(9), try node_shared.array_at(rt, args, 0));
    const emitter = try new_emitter(rt, state);
    const error_once = try function.call(
        rt,
        once,
        undefined_value,
        &.{ emitter, text(rt, "error") },
    );
    const count = try call_method(rt, emitter, "listenerCount", &.{text(rt, "error")});
    try testing.expectEqual(number(1), count);
    _ = try call_method(rt, emitter, "emit", &.{ text(rt, "error"), text(rt, "bad") });
    try run_jobs(rt);
    try testing.expectEqual(
        object_layout.promise_state.fulfilled,
        promise.promise_of(error_once).state,
    );
}

test "on gives an async iterator of each event's arguments" {
    //
    // The iterator's prototype is the async iterator prototype, its methods keep
    // their names, lengths and enumerable descriptors, Symbol.asyncIterator gives
    // the iterator itself, events queue for next() calls, and return() closes it
    // and takes its listeners off.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_events(rt);
    const emitter = try new_emitter(rt, state);
    const on = try node_shared.state_get(rt, state, "on");
    const iterator = try function.call(rt, on, undefined_value, &.{ emitter, text(rt, "go") });
    const async_prototype = runtime_state.intrinsic(rt, .async_iterator_prototype);
    try testing.expectEqual(async_prototype, try object.get_prototype_of(rt, iterator));
    const methods = [_]struct { name: []const u8, length: f64 }{
        .{ .name = "next", .length = 0 },
        .{ .name = "return", .length = 0 },
        .{ .name = "throw", .length = 1 },
    };
    for (methods) |method| {
        const value = try property(rt, iterator, method.name);
        try expect_name_length(rt, value, method.name, method.length);
        try expect_descriptor(rt, iterator, define.key_of(rt, method.name), true, true, true);
    }
    const async_key = runtime_state.well_known_symbol(rt, .async_iterator);
    const async_method = try object.get_property(rt, iterator, async_key);
    try expect_name_length(rt, async_method, "[Symbol.asyncIterator]", 0);
    try expect_descriptor(rt, iterator, async_key, true, true, true);
    try testing.expectEqual(iterator, try function.call(rt, async_method, iterator, &.{}));
    const waiting = try call_method(rt, iterator, "next", &.{});
    try testing.expectEqual(object_layout.promise_state.pending, promise.promise_of(waiting).state);
    _ = try call_method(rt, emitter, "emit", &.{ text(rt, "go"), number(1) });
    try run_jobs(rt);
    try testing.expectEqual(
        object_layout.promise_state.fulfilled,
        promise.promise_of(waiting).state,
    );
    const first = promise.promise_of(waiting).result;
    try testing.expectEqual(value_module.false_value, try property(rt, first, "done"));
    const first_args = try property(rt, first, "value");
    try testing.expectEqual(number(1), try node_shared.array_at(rt, first_args, 0));
    _ = try call_method(rt, emitter, "emit", &.{ text(rt, "go"), number(2) });
    _ = try call_method(rt, emitter, "emit", &.{ text(rt, "go"), number(3) });
    const queued = try call_method(rt, iterator, "next", &.{});
    try run_jobs(rt);
    const queued_result = promise.promise_of(queued).result;
    const queued_args = try property(rt, queued_result, "value");
    try testing.expectEqual(number(2), try node_shared.array_at(rt, queued_args, 0));
    const returned = try call_method(rt, iterator, "return", &.{});
    try run_jobs(rt);
    const done = promise.promise_of(returned).result;
    try testing.expectEqual(value_module.true_value, try property(rt, done, "done"));
    try testing.expectEqual(undefined_value, try property(rt, done, "value"));
    const names = try call_method(rt, emitter, "eventNames", &.{});
    try testing.expectEqual(@as(u64, 0), try node_shared.array_length(rt, names));
    const drained = try call_method(rt, iterator, "next", &.{});
    try run_jobs(rt);
    const drained_result = promise.promise_of(drained).result;
    try testing.expectEqual(value_module.false_value, try property(rt, drained_result, "done"));
    const drained_args = try property(rt, drained_result, "value");
    try testing.expectEqual(number(3), try node_shared.array_at(rt, drained_args, 0));
    const after = try call_method(rt, iterator, "next", &.{});
    try run_jobs(rt);
    const after_result = promise.promise_of(after).result;
    try testing.expectEqual(value_module.true_value, try property(rt, after_result, "done"));
}

test "on ends on a close event and throws on an error event" {
    //
    // A close event finishes the iterator and resolves a waiting next() with the
    // done result, an error event rejects a waiting next() and closes, and an
    // error with no waiter is held for the next call to reject with.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_events(rt);
    const emitter = try new_emitter(rt, state);
    const on = try node_shared.state_get(rt, state, "on");
    const options = object.create_plain_object(rt);
    const close = try node_events.array_of(rt, &.{text(rt, "end")});
    node_shared.define_data(rt, options, "close", close, 7);
    const iterator = try function.call(
        rt,
        on,
        undefined_value,
        &.{ emitter, text(rt, "go"), options },
    );
    const waiting = try call_method(rt, iterator, "next", &.{});
    _ = try call_method(rt, emitter, "emit", &.{text(rt, "end")});
    try run_jobs(rt);
    const done = promise.promise_of(waiting).result;
    try testing.expectEqual(value_module.true_value, try property(rt, done, "done"));
    const second = try function.call(rt, on, undefined_value, &.{ emitter, text(rt, "go") });
    const waiting_error = try call_method(rt, second, "next", &.{});
    const failure = text(rt, "failed");
    _ = try call_method(rt, emitter, "emit", &.{ text(rt, "error"), failure });
    try run_jobs(rt);
    try testing.expectEqual(
        object_layout.promise_state.rejected,
        promise.promise_of(waiting_error).state,
    );
    try testing.expectEqual(failure, promise.promise_of(waiting_error).result);
    const third = try function.call(rt, on, undefined_value, &.{ emitter, text(rt, "go") });
    _ = try call_method(rt, emitter, "emit", &.{ text(rt, "error"), failure });
    const held = try call_method(rt, third, "next", &.{});
    try run_jobs(rt);
    try testing.expectEqual(object_layout.promise_state.rejected, promise.promise_of(held).state);
    try testing.expectEqual(failure, promise.promise_of(held).result);
    const after = try call_method(rt, third, "next", &.{});
    try run_jobs(rt);
    const after_result = promise.promise_of(after).result;
    try testing.expectEqual(value_module.true_value, try property(rt, after_result, "done"));
}

test "on pauses and resumes at its water marks" {
    //
    // Passing the high water mark pauses the emitter once, draining below the low
    // water mark resumes it, and the marks come from either spelling in the
    // options, validated as integers of at least one.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_events(rt);
    const emitter = try new_emitter(rt, state);
    const pause = make_recorder(rt, "pause");
    node_shared.define_data(rt, emitter, "pause", pause, 7);
    const resume_method = make_recorder(rt, "resume");
    node_shared.define_data(rt, emitter, "resume", resume_method, 7);
    const on = try node_shared.state_get(rt, state, "on");
    const options = object.create_plain_object(rt);
    node_shared.define_data(rt, options, "highWatermark", number(1), 7);
    node_shared.define_data(rt, options, "lowWaterMark", number(1), 7);
    const iterator = try function.call(
        rt,
        on,
        undefined_value,
        &.{ emitter, text(rt, "go"), options },
    );
    _ = try call_method(rt, emitter, "emit", &.{text(rt, "go")});
    try testing.expectEqual(@as(u64, 0), try call_count(rt, pause));
    _ = try call_method(rt, emitter, "emit", &.{text(rt, "go")});
    try testing.expectEqual(@as(u64, 1), try call_count(rt, pause));
    _ = try call_method(rt, emitter, "emit", &.{text(rt, "go")});
    try testing.expectEqual(@as(u64, 1), try call_count(rt, pause));
    _ = try call_method(rt, iterator, "next", &.{});
    try testing.expectEqual(@as(u64, 0), try call_count(rt, resume_method));
    _ = try call_method(rt, iterator, "next", &.{});
    try testing.expectEqual(@as(u64, 0), try call_count(rt, resume_method));
    _ = try call_method(rt, iterator, "next", &.{});
    try testing.expectEqual(@as(u64, 1), try call_count(rt, resume_method));
    _ = try call_method(rt, iterator, "return", &.{});
    const bad = object.create_plain_object(rt);
    node_shared.define_data(rt, bad, "highWaterMark", number(0), 7);
    const outcome = test_runtime.outcome_of(
        rt,
        function.call(rt, on, undefined_value, &.{ emitter, text(rt, "go"), bad }),
    );
    try test_runtime.expect_thrown(rt, outcome, "RangeError");
    const bad_options = test_runtime.outcome_of(
        rt,
        function.call(rt, on, undefined_value, &.{ emitter, text(rt, "go"), number(1) }),
    );
    try test_runtime.expect_thrown(rt, bad_options, "TypeError");
}

test "on takes several events, the first parameter and an abort" {
    //
    // An array of event names listens for each without a second error listener
    // when error is among them, the first-event-parameter symbol gives the first
    // argument alone, a signal aborting rejects the waiting next() with an
    // AbortError, and throw() closes with an Error and rejects anything else.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_events(rt);
    const emitter = try new_emitter(rt, state);
    const on = try node_shared.state_get(rt, state, "on");
    const events = try node_events.array_of(rt, &.{ text(rt, "go"), text(rt, "error") });
    const iterator = try function.call(rt, on, undefined_value, &.{ emitter, events });
    const error_count = try call_method(rt, emitter, "listenerCount", &.{text(rt, "error")});
    try testing.expectEqual(number(1), error_count);
    _ = try call_method(rt, iterator, "return", &.{});
    const options = object.create_plain_object(rt);
    const first_key = try node_shared.state_get(rt, state, "kFirstEventParam");
    try object.set_property(rt, options, first_key, value_module.true_value);
    const first_only = try function.call(
        rt,
        on,
        undefined_value,
        &.{ emitter, text(rt, "go"), options },
    );
    _ = try call_method(rt, emitter, "emit", &.{ text(rt, "go"), number(1), number(2) });
    const next = try call_method(rt, first_only, "next", &.{});
    try run_jobs(rt);
    const result = promise.promise_of(next).result;
    try testing.expectEqual(number(1), try property(rt, result, "value"));
    _ = try call_method(rt, first_only, "return", &.{});
    const signal = try make_fake_target(rt);
    const abort_options = object.create_plain_object(rt);
    node_shared.define_data(rt, abort_options, "signal", signal, 7);
    const aborting = try function.call(
        rt,
        on,
        undefined_value,
        &.{ emitter, text(rt, "go"), abort_options },
    );
    const waiting = try call_method(rt, aborting, "next", &.{});
    try abort_fake(rt, signal, text(rt, "stopped"));
    try run_jobs(rt);
    try testing.expectEqual(
        object_layout.promise_state.rejected,
        promise.promise_of(waiting).state,
    );
    const reason = promise.promise_of(waiting).result;
    try testing.expect(string.equals_latin1(rt, try property(rt, reason, "name"), "AbortError"));
    const throwing = try function.call(rt, on, undefined_value, &.{ emitter, text(rt, "go") });
    const outcome = test_runtime.outcome_of(
        rt,
        call_method(rt, throwing, "throw", &.{text(rt, "not an error")}),
    );
    switch (outcome) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| {
            const args = try property(rt, thrown, "args");
            const first = try node_shared.array_at(rt, args, 0);
            try testing.expect(string.equals_latin1(rt, first, "EventEmitter.AsyncIterator"));
        },
    }
    const error_constructor = runtime_state.intrinsic(rt, .error_constructor);
    const failure = try function.construct(
        rt,
        error_constructor,
        &.{text(rt, "boom")},
        error_constructor,
    );
    const thrown_result = try call_method(rt, throwing, "throw", &.{failure});
    try testing.expectEqual(undefined_value, thrown_result);
    const held = try call_method(rt, throwing, "next", &.{});
    try run_jobs(rt);
    try testing.expectEqual(object_layout.promise_state.rejected, promise.promise_of(held).state);
    try testing.expectEqual(failure, promise.promise_of(held).result);
}

test "addAbortListener calls once and gives a disposable" {
    //
    // A listener on a signal that has not aborted runs when it aborts, disposing
    // first stops it, a signal already aborted queues the listener in a microtask,
    // the disposable has no prototype and an enumerable Symbol.dispose method, and
    // a missing signal throws ERR_INVALID_ARG_TYPE.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_events(rt);
    const add_abort = try node_shared.state_get(rt, state, "addAbortListener");
    const signal = try make_fake_target(rt);
    const listener = make_recorder(rt, "listener");
    const disposable = try function.call(rt, add_abort, undefined_value, &.{ signal, listener });
    try testing.expectEqual(value_module.null_value, try object.get_prototype_of(rt, disposable));
    const dispose_key = runtime_state.well_known_symbol(rt, .dispose);
    const dispose = try object.get_property(rt, disposable, dispose_key);
    try expect_name_length(rt, dispose, "[Symbol.dispose]", 0);
    try expect_descriptor(rt, disposable, dispose_key, true, true, true);
    const listeners = try fake_listeners(rt, signal);
    try testing.expectEqual(@as(u64, 1), try node_shared.array_length(rt, listeners));
    const entry = try node_shared.array_at(rt, listeners, 0);
    const flags = try node_shared.array_at(rt, entry, 2);
    try testing.expectEqual(value_module.true_value, try property(rt, flags, "once"));
    try abort_fake(rt, signal, text(rt, "stopped"));
    try testing.expectEqual(@as(u64, 1), try call_count(rt, listener));
    const second_signal = try make_fake_target(rt);
    const second = make_recorder(rt, "second");
    const second_disposable = try function.call(
        rt,
        add_abort,
        undefined_value,
        &.{ second_signal, second },
    );
    const second_dispose = try object.get_property(rt, second_disposable, dispose_key);
    _ = try function.call(rt, second_dispose, second_disposable, &.{});
    try abort_fake(rt, second_signal, text(rt, "stopped"));
    try testing.expectEqual(@as(u64, 0), try call_count(rt, second));
    const aborted_signal = try make_fake_target(rt);
    try node_events.set_named(rt, aborted_signal, "aborted", value_module.true_value);
    const queued = make_recorder(rt, "queued");
    const queued_disposable = try function.call(
        rt,
        add_abort,
        undefined_value,
        &.{ aborted_signal, queued },
    );
    try testing.expectEqual(@as(u64, 0), try call_count(rt, queued));
    try run_jobs(rt);
    try testing.expectEqual(@as(u64, 1), try call_count(rt, queued));
    const queued_dispose = try object.get_property(rt, queued_disposable, dispose_key);
    _ = try function.call(rt, queued_dispose, queued_disposable, &.{});
    const outcome = test_runtime.outcome_of(
        rt,
        function.call(rt, add_abort, undefined_value, &.{ undefined_value, queued }),
    );
    switch (outcome) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| {
            const args = try property(rt, thrown, "args");
            const first = try node_shared.array_at(rt, args, 0);
            try testing.expect(string.equals_latin1(rt, first, "signal"));
        },
    }
    const bad_listener = test_runtime.outcome_of(
        rt,
        function.call(rt, add_abort, undefined_value, &.{ signal, number(1) }),
    );
    try test_runtime.expect_thrown(rt, bad_listener, "TypeError");
}

test "plain functions construct and the async once does not" {
    //
    // Calling a prototype method or helper with new gives the made object when the
    // body returns a value that is no object, and constructing the async once or
    // an iterator method throws, as the JavaScript functions did.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_events(rt);
    const class = try emitter_class(rt, state);
    const prototype = try property(rt, class, "prototype");
    const emit = try property(rt, prototype, "emit");
    const made = try function.construct(rt, emit, &.{text(rt, "go")}, emit);
    try testing.expect(value_module.is_object(made));
    const count = try node_shared.state_get(rt, state, "listenerCount");
    const emitter = try new_emitter(rt, state);
    const counted = try function.construct(rt, count, &.{ emitter, text(rt, "go") }, count);
    try testing.expect(value_module.is_object(counted));
    const once = try node_shared.state_get(rt, state, "once");
    const outcome = test_runtime.outcome_of(rt, function.construct(rt, once, &.{}, once));
    try test_runtime.expect_thrown(rt, outcome, "TypeError");
    const on = try node_shared.state_get(rt, state, "on");
    const iterator = try function.call(rt, on, undefined_value, &.{ emitter, text(rt, "go") });
    const next = try property(rt, iterator, "next");
    const next_outcome = test_runtime.outcome_of(rt, function.construct(rt, next, &.{}, next));
    try test_runtime.expect_thrown(rt, next_outcome, "TypeError");
    _ = try call_method(rt, iterator, "return", &.{});
}

test "the property and value helpers follow JavaScript" {
    //
    // Reading, assigning and deleting through the helpers throw for undefined and
    // for a primitive assignment, optional reads give undefined for null, the
    // array and iterator result makers keep their properties, and collecting an
    // iterable gives its values.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_events(rt);
    const target = object.create_plain_object(rt);
    try node_events.set_named(rt, target, "value", number(1));
    try testing.expectEqual(number(1), try node_events.get_named(rt, target, "value"));
    const key = define.key_of(rt, "value");
    try node_events.delete_key(rt, target, key);
    try testing.expectEqual(undefined_value, try node_events.get_key(rt, target, key));
    const read_outcome = test_runtime.outcome_of(
        rt,
        node_events.get_named(rt, undefined_value, "value"),
    );
    try test_runtime.expect_thrown(rt, read_outcome, "TypeError");
    const write_outcome = test_runtime.outcome_of(
        rt,
        set_named_value(rt, number(5), "value", number(1)),
    );
    try test_runtime.expect_thrown(rt, write_outcome, "TypeError");
    const optional = try node_events.optional_named(rt, value_module.null_value, "value");
    try testing.expectEqual(undefined_value, optional);
    try testing.expect(!try node_events.optional_is_function(rt, value_module.null_value, "value"));
    try testing.expect(try node_events.is_event_target(rt, state, try make_fake_target(rt)));
    try testing.expect(!try node_events.is_event_target(rt, state, target));
    const texts = try node_events.text_array(rt, &.{ "one", "two" });
    try testing.expect(string.equals_latin1(rt, try node_shared.array_at(rt, texts, 1), "two"));
    const result = node_events.iterator_result(rt, number(3), true);
    try testing.expectEqual(number(3), try property(rt, result, "value"));
    try testing.expectEqual(value_module.true_value, try property(rt, result, "done"));
    const values = try node_events.array_of(rt, &.{ number(1), number(2) });
    var collected: std.ArrayList(Value) = .empty;
    defer collected.deinit(runtime_state.system_allocator(rt));
    try node_events.collect_iterable(rt, values, &collected);
    try testing.expectEqual(@as(usize, 2), collected.items.len);
    try testing.expectEqual(number(2), collected.items[1]);
    const flags = try node_events.make_listener_flags(rt, state);
    try testing.expectEqual(value_module.null_value, try object.get_prototype_of(rt, flags));
    const options = object.create_plain_object(rt);
    node_shared.define_data(rt, options, "highWatermark", number(8), 7);
    const high = try node_events.watermark_of(rt, options, "highWaterMark", "highWatermark", true);
    try testing.expectEqual(number(8), high);
    const low = try node_events.watermark_of(rt, options, "lowWaterMark", "lowWatermark", false);
    try testing.expectEqual(number(1), low);
    const keys = try node_events.reflect_own_keys(rt, target);
    try testing.expectEqual(@as(u64, 0), try node_shared.array_length(rt, keys));
    try testing.expect(try node_events.is_array_value(rt, values));
    try testing.expect(!try node_events.is_array_value(rt, target));
    const symbol_key = try node_events.global_symbol_key(rt, "dispose");
    try testing.expectEqual(runtime_state.well_known_symbol(rt, .dispose), symbol_key);
}

test "captured rejection from a throwing then emits error" {
    //
    // A listener returning a value whose then throws when called emits "error"
    // with what it threw when the emitter captures rejections, and a value whose
    // then is no function is left alone.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_events(rt);
    const class = try emitter_class(rt, state);
    try node_events.set_named(rt, class, "captureRejections", value_module.true_value);
    const emitter = try new_emitter(rt, state);
    const handled = make_recorder(rt, "handled");
    _ = try call_method(rt, emitter, "on", &.{ text(rt, "error"), handled });
    const thenable = object.create_plain_object(rt);
    const then = make_recorder(rt, "then");
    set_throw(rt, then, text(rt, "then failed"));
    node_shared.define_data(rt, thenable, "then", then, 7);
    const listener = make_recorder(rt, "listener");
    set_return(rt, listener, thenable);
    _ = try call_method(rt, emitter, "on", &.{ text(rt, "go"), listener });
    _ = try call_method(rt, emitter, "emit", &.{text(rt, "go")});
    try testing.expectEqual(@as(u64, 1), try call_count(rt, handled));
    const handled_reason = try call_element(rt, handled, 0, 1);
    try testing.expect(string.equals_latin1(rt, handled_reason, "then failed"));
    const plain = object.create_plain_object(rt);
    node_shared.define_data(rt, plain, "then", number(1), 7);
    set_return(rt, listener, plain);
    _ = try call_method(rt, emitter, "emit", &.{text(rt, "go")});
    try testing.expectEqual(@as(u64, 1), try call_count(rt, handled));
    try node_events.set_named(rt, class, "captureRejections", value_module.false_value);
}

test "array_of defines its elements past a read-only index on Array.prototype" {
    //
    // A rest parameter defines its elements, so a read-only or accessor index on
    // Array.prototype neither blocks them nor runs. A Set would leave the element out.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const array_prototype = test_runtime.lookup(rt, "Array.prototype");
    node_shared.define_data(rt, array_prototype, "0", number(9), 0);
    const made = try node_events.array_of(rt, &.{ number(1), number(2) });
    try testing.expectEqual(@as(u64, 2), try node_shared.array_length(rt, made));
    try testing.expectEqual(number(1), try node_shared.array_at(rt, made, 0));
    try testing.expectEqual(number(2), try node_shared.array_at(rt, made, 1));
    const empty = try node_events.array_of(rt, &.{});
    try testing.expectEqual(@as(u64, 0), try node_shared.array_length(rt, empty));
}


test "EventEmitterAsyncResource holds a referencing resource and emits in its scope" {
    //
    // The class extends EventEmitter, its resource extends AsyncResource and
    // points back at the emitter, emit runs listeners in the resource scope
    // with the emitter as this, and emitDestroy gives undefined.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_events(rt);
    const emitter = try emitter_class(rt, state);
    const class = try node_shared.state_get(rt, state, "EventEmitterAsyncResource");
    try expect_name_length(rt, class, "EventEmitterAsyncResource", 0);
    try testing.expectEqual(class, try property(rt, emitter, "EventEmitterAsyncResource"));
    try testing.expectEqual(emitter, try object.get_prototype_of(rt, class));
    const prototype = try property(rt, class, "prototype");
    try testing.expectEqual(
        try property(rt, emitter, "prototype"),
        try object.get_prototype_of(rt, prototype),
    );
    try expect_name_length(rt, try property(rt, prototype, "emit"), "emit", 1);
    try expect_name_length(rt, try property(rt, prototype, "emitDestroy"), "emitDestroy", 0);
    const options = object.create_plain_object(rt);
    node_shared.define_data(rt, options, "name", text(rt, "mine"), 7);
    node_shared.define_data(rt, options, "triggerAsyncId", number(7), 7);
    const instance = try function.construct(rt, class, &.{options}, class);
    try testing.expectEqual(number(7), try property(rt, instance, "triggerAsyncId"));
    const async_id = try property(rt, instance, "asyncId");
    try testing.expect(value_module.to_number_unchecked(async_id) > 1);
    const resource = try property(rt, instance, "asyncResource");
    try testing.expectEqual(async_id, try call_method(rt, resource, "asyncId", &.{}));
    try testing.expectEqual(instance, try property(rt, resource, "eventEmitter"));
    const referencing = try node_shared.state_get(
        rt,
        state,
        "EventEmitterReferencingAsyncResource",
    );
    try expect_name_length(rt, referencing, "EventEmitterReferencingAsyncResource", 3);
    try testing.expectEqual(
        try property(rt, referencing, "prototype"),
        try object.get_prototype_of(rt, resource),
    );
    const resource_class = try node_shared.state_get(rt, state, "AsyncResource");
    try testing.expectEqual(resource_class, try object.get_prototype_of(rt, referencing));
    const listener = make_recorder(rt, "listener");
    _ = try call_method(rt, instance, "on", &.{ text(rt, "go"), listener });
    const emitted = try call_method(rt, instance, "emit", &.{ text(rt, "go"), number(3) });
    try testing.expectEqual(value_module.true_value, emitted);
    try testing.expectEqual(@as(u64, 1), try call_count(rt, listener));
    try testing.expectEqual(instance, try call_element(rt, listener, 0, 0));
    try testing.expectEqual(number(3), try call_element(rt, listener, 0, 1));
    const missing = try call_method(rt, instance, "emit", &.{text(rt, "none")});
    try testing.expectEqual(value_module.false_value, missing);
    try testing.expectEqual(
        undefined_value,
        try call_method(rt, instance, "emitDestroy", &.{}),
    );
}

test "EventEmitterAsyncResource validation and private member errors" {
    //
    // options.name must be a string, the class cannot be called without new,
    // and the getters and emit refuse a receiver the class did not make.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_events(rt);
    const class = try node_shared.state_get(rt, state, "EventEmitterAsyncResource");
    const bad_options = [_]Value{
        undefined_value, value_module.null_value, number(5), object.create_plain_object(rt),
    };
    for (bad_options) |bad| {
        if (function.construct(rt, class, &.{bad}, class)) |_| {
            return error.TestExpectedThrow;
        } else |_| {
            rt.pending_exception = undefined_value;
            rt.pending_is_return = 0;
        }
    }
    if (function.call(rt, class, undefined_value, &.{})) |_| {
        return error.TestExpectedThrow;
    } else |_| {
        const thrown = rt.pending_exception;
        rt.pending_exception = undefined_value;
        rt.pending_is_return = 0;
        const message = try property(rt, thrown, "message");
        try testing.expect(string.equals_latin1(
            rt,
            message,
            "Class constructor EventEmitterAsyncResource cannot be invoked without 'new'",
        ));
    }
    const prototype = try property(rt, class, "prototype");
    const object_global = try node_shared.read_global(rt, "Object");
    for ([_][]const u8{ "asyncId", "triggerAsyncId", "asyncResource" }) |name| {
        const descriptor = try call_method(
            rt,
            object_global,
            "getOwnPropertyDescriptor",
            &.{ prototype, text(rt, name) },
        );
        const getter = try property(rt, descriptor, "get");
        try testing.expectEqual(undefined_value, try property(rt, descriptor, "set"));
        if (function.call(rt, getter, object.create_plain_object(rt), &.{})) |_| {
            return error.TestExpectedThrow;
        } else |_| {
            const thrown = rt.pending_exception;
            rt.pending_exception = undefined_value;
            rt.pending_is_return = 0;
            const message = try property(rt, thrown, "message");
            try testing.expect(string.equals_latin1(
                rt,
                message,
                "Cannot read private member #asyncResource from an object whose class " ++
                    "did not declare it",
            ));
        }
    }
    const emit = try property(rt, prototype, "emit");
    if (function.call(rt, emit, object.create_plain_object(rt), &.{text(rt, "go")})) |_| {
        return error.TestExpectedThrow;
    } else |_| {
        rt.pending_exception = undefined_value;
        rt.pending_is_return = 0;
    }
    const referencing = try node_shared.state_get(
        rt,
        state,
        "EventEmitterReferencingAsyncResource",
    );
    const referencing_prototype = try property(rt, referencing, "prototype");
    const descriptor = try call_method(
        rt,
        object_global,
        "getOwnPropertyDescriptor",
        &.{ referencing_prototype, text(rt, "eventEmitter") },
    );
    const getter = try property(rt, descriptor, "get");
    if (function.call(rt, getter, object.create_plain_object(rt), &.{})) |_| {
        return error.TestExpectedThrow;
    } else |_| {
        const thrown = rt.pending_exception;
        rt.pending_exception = undefined_value;
        rt.pending_is_return = 0;
        const message = try property(rt, thrown, "message");
        try testing.expect(string.equals_latin1(
            rt,
            message,
            "Cannot read private member #eventEmitter from an object whose class " ++
                "did not declare it",
        ));
    }
    const direct = try function.construct(
        rt,
        referencing,
        &.{ object.create_plain_object(rt), text(rt, "direct") },
        referencing,
    );
    try testing.expect(value_module.is_object(direct));
}

//
// A listener that adds `recorder` for "go" on the emitter it was called on and takes off
// the listener in its state's "remove" entry, for the tests of a listener array changed
// while it is emitted.
//
fn change_during_emit(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const held = node_shared.state_of(call);
    _ = try node_shared.call_method(rt, call.this, "on", &.{ text(rt, "go"), try node_shared.state_get(rt, held, "add") });
    _ = try node_shared.call_method(rt, call.this, "removeListener", &.{ text(rt, "go"), try node_shared.state_get(rt, held, "remove") });
    return undefined_value;
}

test "a listener array changed while it is emitted is copied, and the emit runs the listeners it started with" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_events(rt);
    const emitter = try new_emitter(rt, state);
    const second = make_recorder(rt, "second");
    const added = make_recorder(rt, "added");
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "add", added);
    node_shared.state_set(rt, held, "remove", second);
    const first = node_shared.make_plain_function(rt, change_during_emit, "first", 0, held);
    _ = try call_method(rt, emitter, "on", &.{ text(rt, "go"), first });
    _ = try call_method(rt, emitter, "on", &.{ text(rt, "go"), second });
    const events = try property(rt, emitter, "_events");
    const before = try property(rt, events, "go");
    const emitting = try node_shared.state_get(rt, state, "kEmitting");
    try testing.expectEqual(number(0), try object.get_property(rt, before, emitting));
    _ = try call_method(rt, emitter, "emit", &.{text(rt, "go")});
    // The second listener ran though the first took it off, and the added one did not.
    try testing.expectEqual(@as(u64, 1), try call_count(rt, second));
    try testing.expectEqual(@as(u64, 0), try call_count(rt, added));
    const after = try property(rt, events, "go");
    try testing.expect(after != before);
    try testing.expectEqual(number(0), try object.get_property(rt, before, emitting));
    try testing.expectEqual(number(0), try object.get_property(rt, after, emitting));
    try testing.expectEqual(number(2), try property(rt, before, "length"));
    try testing.expectEqual(number(2), try property(rt, after, "length"));
}

test "a listener that throws leaves the array counted as not emitting" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_events(rt);
    const emitter = try new_emitter(rt, state);
    const thrower = make_recorder(rt, "thrower");
    set_throw(rt, thrower, text(rt, "broke"));
    const later = make_recorder(rt, "later");
    _ = try call_method(rt, emitter, "on", &.{ text(rt, "x"), thrower });
    _ = try call_method(rt, emitter, "on", &.{ text(rt, "x"), later });
    try testing.expectError(error.Thrown, call_method(rt, emitter, "emit", &.{text(rt, "x")}));
    try testing.expect(string.equals_latin1(rt, promise.take_exception(rt), "broke"));
    try testing.expectEqual(@as(u64, 0), try call_count(rt, later));
    const list = try property(rt, try property(rt, emitter, "_events"), "x");
    try testing.expectEqual(number(0), try object.get_property(rt, list, try node_shared.state_get(rt, state, "kEmitting")));
    // Adding now goes into the same array.
    _ = try call_method(rt, emitter, "on", &.{ text(rt, "x"), make_recorder(rt, "third") });
    try testing.expectEqual(list, try property(rt, try property(rt, emitter, "_events"), "x"));
}

test "arrayClone, cloneEventListenerArray and ensureMutableListenerArray copy as node's do" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_events(rt);
    var lengths = [_]u32{ 0, 1, 2, 3, 4, 5, 6, 7 };
    for (&lengths) |length| {
        const source = node_shared.make_array(rt);
        var index: u32 = 0;
        while (index < length) : (index += 1) {
            _ = try node_shared.array_push(rt, source, number(@floatFromInt(index * 10)));
        }
        const copy = try node_events.array_clone(rt, source);
        try testing.expect(copy != source);
        try testing.expectEqual(number(@floatFromInt(length)), try property(rt, copy, "length"));
        if (length > 0) {
            try testing.expectEqual(number(@floatFromInt((length - 1) * 10)), try node_shared.array_at(rt, copy, length - 1));
        }
    }
    const warned = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, warned, number(1));
    try node_events.set_named(rt, warned, "warned", value_module.true_value);
    const emitting = try node_shared.state_get(rt, state, "kEmitting");
    try object.set_property(rt, warned, emitting, number(2));
    const cloned = try node_events.clone_event_listener_array(rt, state, warned);
    try testing.expectEqual(value_module.true_value, try property(rt, cloned, "warned"));
    try testing.expectEqual(number(0), try object.get_property(rt, cloned, emitting));
    const plain = node_shared.make_array(rt);
    try testing.expectEqual(undefined_value, try property(rt, try node_events.clone_event_listener_array(rt, state, plain), "warned"));
    const events = object.create_object(rt, value_module.null_value);
    // Being emitted: a copy goes into events[type]; not being emitted: the array itself.
    const mutable = try node_events.ensure_mutable_listener_array(rt, state, events, text(rt, "go"), warned);
    try testing.expect(mutable != warned);
    try testing.expectEqual(mutable, try property(rt, events, "go"));
    try testing.expectEqual(mutable, try node_events.ensure_mutable_listener_array(rt, state, events, text(rt, "go"), mutable));
}

test "spliceOne moves the later entries down and pops the last" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const list = node_shared.make_array(rt);
    for ([_]f64{ 1, 2, 3, 4 }) |entry| {
        _ = try node_shared.array_push(rt, list, number(entry));
    }
    try node_events.splice_one(rt, list, 1);
    try testing.expectEqual(number(3), try property(rt, list, "length"));
    try testing.expectEqual(number(3), try node_shared.array_at(rt, list, 1));
    try testing.expectEqual(number(4), try node_shared.array_at(rt, list, 2));
    try node_events.splice_one(rt, list, 2);
    try testing.expectEqual(number(2), try property(rt, list, "length"));
}

test "_getMaxListeners reads EventEmitter.defaultMaxListeners when the emitter has none" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_events(rt);
    const emitter = try new_emitter(rt, state);
    try testing.expectEqual(number(10), try node_events.get_max_listeners_of(rt, state, emitter));
    const class = try emitter_class(rt, state);
    try node_events.set_named(rt, class, "defaultMaxListeners", number(4));
    try testing.expectEqual(number(4), try node_events.get_max_listeners_of(rt, state, emitter));
    try node_events.set_named(rt, emitter, "_maxListeners", number(2));
    try testing.expectEqual(number(2), try node_events.get_max_listeners_of(rt, state, emitter));
    try node_events.set_named(rt, class, "defaultMaxListeners", number(10));
}

test "an unhandled Error gets enhanceStackTrace bound to the emitter, the error and a capture" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_events(rt);
    const emitter = try new_emitter(rt, state);
    const failure = try test_runtime.call_value(rt, "Error", undefined_value, &.{text(rt, "boom")});
    const thrown = try node_events.get_unhandled_error_exception(rt, state, emitter, &.{failure});
    try testing.expectEqual(failure, thrown);
    const key = try node_shared.state_get(rt, state, "kEnhanceStackBeforeInspector");
    var descriptor: object.PropertyDescriptor = .{};
    try testing.expect(try object.get_own_property(rt, failure, key, &descriptor));
    try testing.expect(descriptor.fields & object.descriptor_field.configurable != 0);
    try testing.expect(descriptor.fields & object.descriptor_field.writable == 0);
    try testing.expect(descriptor.fields & object.descriptor_field.enumerable == 0);
    try expect_name_length(rt, descriptor.value, "bound enhanceStackTrace", 0);
    const enhanced = try function.call(rt, descriptor.value, undefined_value, &.{});
    const expected = "Error: boom\n    at <anonymous>\nEmitted 'error' event at:\n    at <anonymous>";
    try testing.expect(string.equals_latin1(rt, enhanced, expected));
    // A frozen error cannot take the property, and is given back all the same.
    const frozen = try test_runtime.call_value(rt, "Error", undefined_value, &.{text(rt, "frozen")});
    _ = try test_runtime.call_value(rt, "Object.freeze", undefined_value, &.{frozen});
    try testing.expectEqual(frozen, try node_events.get_unhandled_error_exception(rt, state, emitter, &.{frozen}));
    try testing.expect(!try object.get_own_property(rt, frozen, key, &descriptor));
}

test "enhanceStackTrace names a constructor that is not EventEmitter and survives one that throws" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_events(rt);
    const enhance = try node_shared.state_get(rt, state, "enhanceStackTrace");
    const err = object.create_plain_object(rt);
    try node_events.set_named(rt, err, "stack", text(rt, "E: m\n    at a\n    at b"));
    const own = object.create_plain_object(rt);
    try node_events.set_named(rt, own, "stack", text(rt, "Error\n    at c"));
    const named = object.create_plain_object(rt);
    const constructor = object.create_plain_object(rt);
    try node_events.set_named(rt, constructor, "name", text(rt, "Mine"));
    try node_events.set_named(rt, named, "constructor", constructor);
    const shown = try function.call(rt, enhance, named, &.{ err, own });
    try testing.expect(string.equals_latin1(rt, shown, "E: m\n    at a\n    at b\nEmitted 'error' event on Mine instance at:\n    at c"));
    // this.constructor on undefined throws; the error is ignored.
    const bare = try function.call(rt, enhance, undefined_value, &.{ err, own });
    try testing.expect(string.equals_latin1(rt, bare, "E: m\n    at a\n    at b\nEmitted 'error' event at:\n    at c"));
    // A stack that is not a string makes split throw, as String.prototype.split does on
    // undefined.
    const empty = object.create_plain_object(rt);
    try testing.expectError(error.Thrown, function.call(rt, enhance, named, &.{ empty, own }));
    _ = promise.take_exception(rt);
}

test "a once wrapper marks itself fired before it takes itself off" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_events(rt);
    const emitter = try new_emitter(rt, state);
    const listener = make_recorder(rt, "listener");
    const wrapper = try node_events.once_wrap(rt, emitter, text(rt, "y"), listener);
    try expect_name_length(rt, wrapper, "wrapper", 0);
    try testing.expectEqual(listener, try property(rt, wrapper, "listener"));
    _ = try call_method(rt, emitter, "on", &.{ text(rt, "y"), wrapper });
    _ = try function.call(rt, wrapper, undefined_value, &.{number(1)});
    _ = try function.call(rt, wrapper, undefined_value, &.{number(2)});
    try testing.expectEqual(@as(u64, 1), try call_count(rt, listener));
    try testing.expectEqual(number(0), try call_method(rt, emitter, "listenerCount", &.{text(rt, "y")}));
    const constructed = try function.construct(rt, wrapper, &.{}, wrapper);
    try testing.expect(value_module.is_object(constructed));
}
