//
// Tests node-event-target.zig, node's lib/internal/event_target.js: Event, CustomEvent, the
// Listener list, EventTarget, NodeEventTarget, defineEventHandler and undici's three event
// classes. Each test evaluates every native module, as a compiled program does, so the module
// runs over the real node:internal/errors, node:events and process.
//

const std = @import("std");
const define = @import("define.zig");
const event_target = @import("node-event-target.zig");
const function = @import("../function.zig");
const node_modules_test = @import("node-modules.test.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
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
const null_value = value_module.null_value;
const true_value = value_module.true_value;
const false_value = value_module.false_value;

//
// The module path every test reads its exports from.
//
const path = "node:internal/globals/event-target";

//
// A runtime with every native module evaluated, and shorthands over the module's exports
// and state.
//
const Fixture = struct {
    //
    // The test runtime.
    //
    host: test_runtime.TestRuntime,

    //
    // The evaluated native modules.
    //
    modules: node_modules_test.NativeModules,

    //
    // Sets the runtime up and evaluates every module. The fixture must not move afterwards.
    //
    fn init(self: *Fixture) !void {
        self.host.init();
        try self.modules.init(self.host.rt);
    }

    //
    // Frees the modules and the runtime.
    //
    fn deinit(self: *Fixture) void {
        self.modules.deinit(self.host.rt);
        self.host.deinit();
    }

    //
    // An export of the module.
    //
    fn get(self: *Fixture, name: []const u8) Value {
        return self.modules.export_of(path, name);
    }

    //
    // The module state, which every class holds in its first slot.
    //
    fn state(self: *Fixture) Value {
        return define.slots_of(self.get("EventTarget"))[0];
    }

    //
    // One of the state's values, such as an internal symbol.
    //
    fn held(self: *Fixture, name: []const u8) !Value {
        return node_shared.state_get(self.host.rt, self.state(), name);
    }

    //
    // new class(...arguments) for the export `name`.
    //
    fn make(self: *Fixture, name: []const u8, arguments: []const Value) !Value {
        const class = self.get(name);
        return function.construct(self.host.rt, class, arguments, class);
    }

    //
    // A string value.
    //
    fn text(self: *Fixture, bytes: []const u8) Value {
        return string.string_from_latin1(self.host.rt, bytes);
    }
};

//
// A module state for node-event-target.zig built without the module table, for the tests of
// modules built on it: node:internal/errors' state from create_errors for the coded errors,
// validators and inspect, and stand-ins for EventEmitter, which holds defaultMaxListeners and
// the two maximum-listener symbols, and process, whose emitWarning and nextTick do nothing.
// The classes are in the state under their names.
//
pub fn make_event_target_state(rt: *Runtime) !Value {
    const errors_state = try @import("node-errors.zig").create_errors(rt);
    const state = node_shared.make_state(rt);
    const codes = try node_shared.state_get(rt, errors_state, "codes");
    for (event_target.error_codes) |name| {
        node_shared.state_set(rt, state, name, try property(rt, codes, name));
    }
    for (event_target.validator_names) |name| {
        node_shared.state_set(rt, state, name, try node_shared.state_get(rt, errors_state, name));
    }
    const emitter = object.create_plain_object(rt);
    try node_shared.set_property(rt, emitter, "defaultMaxListeners", value_module.from_number(10));
    try node_shared.set_property(rt, emitter, "kMaxEventTargetListeners", symbol.create_symbol(rt, string.string_from_latin1(rt, "events.maxEventTargetListeners")));
    try node_shared.set_property(rt, emitter, "kMaxEventTargetListenersWarned", symbol.create_symbol(rt, string.string_from_latin1(rt, "events.maxEventTargetListenersWarned")));
    const process = object.create_plain_object(rt);
    const quiet = new_record(rt);
    try node_shared.set_property(rt, process, "emitWarning", recorder(rt, quiet));
    try node_shared.set_property(rt, process, "nextTick", recorder(rt, quiet));
    node_shared.state_set(rt, state, "process", process);
    try event_target.fill_state(rt, state, emitter);
    try event_target.create_classes(rt, state);
    return state;
}

test "make_event_target_state builds a state whose classes work" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_event_target_state(rt);
    const target_class = try node_shared.state_get(rt, state, "EventTarget");
    const target = try function.construct(rt, target_class, &.{}, target_class);
    const record = new_record(rt);
    _ = try method(rt, target, "addEventListener", &.{ string.string_from_latin1(rt, "go"), recorder(rt, record) });
    const event_class = try node_shared.state_get(rt, state, "Event");
    const event = try function.construct(rt, event_class, &.{string.string_from_latin1(rt, "go")}, event_class);
    _ = try method(rt, target, "dispatchEvent", &.{event});
    try testing.expectEqual(@as(f64, 1), try count_of(rt, record));
}

//
// Returns property `name` of `target`.
//
fn property(rt: *Runtime, target: Value, name: []const u8) !Value {
    return object.get_property(rt, target, define.key_of(rt, name));
}

//
// Calls method `name` of `target`.
//
fn method(rt: *Runtime, target: Value, name: []const u8, arguments: []const Value) !Value {
    return node_shared.call_method(rt, target, name, arguments);
}

//
// Expects `value` to be the string `expected`.
//
fn expect_text(rt: *Runtime, value: Value, expected: []const u8) !void {
    try testing.expect(value_module.is_string(value));
    try testing.expect(string.equals_latin1(rt, value, expected));
}

//
// Expects the call to throw, and that the exception's code property is `code`.
//
fn expect_code(rt: *Runtime, result: anytype, code: []const u8) !void {
    try testing.expectError(error.Thrown, result);
    const thrown = promise.take_exception(rt);
    try expect_text(rt, try property(rt, thrown, "code"), code);
}

//
// A record of the calls a recorder function gets: `count` and the `this` and first argument
// of the last call.
//
fn new_record(rt: *Runtime) Value {
    const record = object.create_plain_object(rt);
    node_shared.define_data(rt, record, "count", value_module.from_number(0), @import("../property-table.zig").attribute.default_data);
    return record;
}

//
// The body of a recorder: counts the call in the record its first slot holds and keeps `this`
// and the first argument, returning the record's `result`.
//
fn recorder_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const record = define.slots_of(call.callee)[0];
    const count = try node_shared.property(rt, record, "count");
    try node_shared.set_property(rt, record, "count", value_module.from_number(value_module.to_number_unchecked(count) + 1));
    try node_shared.set_property(rt, record, "this", call.this);
    try node_shared.set_property(rt, record, "argument", define.argument(call, 0));
    return node_shared.property(rt, record, "result");
}

//
// A function that records its calls in `record`.
//
fn recorder(rt: *Runtime, record: Value) Value {
    return node_shared.make_plain_function(rt, recorder_body, "recorder", 1, record);
}

//
// The body of a listener that calls stopImmediatePropagation on its event.
//
fn stopping_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = try node_shared.call_method(rt, define.argument(call, 0), "stopImmediatePropagation", &.{});
    return undefined_value;
}

//
// The body of a listener that calls preventDefault on its event and records it.
//
fn preventing_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = try node_shared.call_method(rt, define.argument(call, 0), "preventDefault", &.{});
    return recorder_body(rt, call);
}

//
// The body of a listener that throws its record's `error`.
//
fn throwing_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const record = define.slots_of(call.callee)[0];
    return runtime_state.throw_value(rt, try node_shared.property(rt, record, "error"));
}

//
// Count of the record.
//
fn count_of(rt: *Runtime, record: Value) !f64 {
    return value_module.to_number_unchecked(try property(rt, record, "count"));
}

test "an Event keeps its type and flags, and its getters check this" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const rt = fixture.host.rt;
    const options = object.create_plain_object(rt);
    try node_shared.set_property(rt, options, "cancelable", true_value);
    try node_shared.set_property(rt, options, "bubbles", value_module.from_number(1));
    const event = try fixture.make("Event", &.{ fixture.text("go"), options });
    try expect_text(rt, try property(rt, event, "type"), "go");
    try testing.expectEqual(true_value, try property(rt, event, "cancelable"));
    try testing.expectEqual(true_value, try property(rt, event, "bubbles"));
    try testing.expectEqual(false_value, try property(rt, event, "composed"));
    try testing.expectEqual(null_value, try property(rt, event, "target"));
    try testing.expectEqual(null_value, try property(rt, event, "currentTarget"));
    try testing.expectEqual(null_value, try property(rt, event, "srcElement"));
    try testing.expectEqual(value_module.from_number(0), try property(rt, event, "eventPhase"));
    try testing.expectEqual(false_value, try property(rt, event, "isTrusted"));
    try testing.expect(value_module.is_number(try property(rt, event, "timeStamp")));
    try testing.expectEqual(true_value, try property(rt, event, "returnValue"));
    try testing.expectEqual(false_value, try property(rt, event, "defaultPrevented"));
    _ = try method(rt, event, "preventDefault", &.{});
    try testing.expectEqual(true_value, try property(rt, event, "defaultPrevented"));
    try testing.expectEqual(false_value, try property(rt, event, "returnValue"));
    try testing.expectEqual(false_value, try property(rt, event, "cancelBubble"));
    try node_shared.set_property(rt, event, "cancelBubble", false_value);
    try testing.expectEqual(false_value, try property(rt, event, "cancelBubble"));
    try node_shared.set_property(rt, event, "cancelBubble", true_value);
    try testing.expectEqual(true_value, try property(rt, event, "cancelBubble"));
    const path_now = try method(rt, event, "composedPath", &.{});
    try testing.expectEqual(@as(u64, 0), try node_shared.array_length(rt, path_now));
    _ = try method(rt, event, "initEvent", &.{ fixture.text("again"), true_value });
    try expect_text(rt, try property(rt, event, "type"), "again");
    try testing.expectEqual(false_value, try property(rt, event, "cancelable"));
    try expect_code(rt, method(rt, event, "initEvent", &.{}), "ERR_MISSING_ARGS");
    // The constructor's own checks.
    try expect_code(rt, fixture.make("Event", &.{}), "ERR_MISSING_ARGS");
    try expect_code(rt, fixture.make("Event", &.{ fixture.text("x"), value_module.from_number(1) }), "ERR_INVALID_ARG_TYPE");
    try testing.expectError(error.Thrown, function.call(rt, fixture.get("Event"), undefined_value, &.{fixture.text("x")}));
    _ = promise.take_exception(rt);
    // A getter on another object throws ERR_INVALID_THIS.
    const prototype = try property(rt, fixture.get("Event"), "prototype");
    try expect_code(rt, property(rt, prototype, "type"), "ERR_INVALID_THIS");
    try testing.expectEqual(false_value, try property(rt, prototype, "isTrusted"));
    // The static phase constants.
    try testing.expectEqual(value_module.from_number(2), try property(rt, fixture.get("Event"), "AT_TARGET"));
    try testing.expectEqual(value_module.from_number(3), try property(rt, fixture.get("Event"), "BUBBLING_PHASE"));
}

test "returnValue, preventDefault and passive listeners leave a non-cancelable event alone" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const rt = fixture.host.rt;
    const event = try fixture.make("Event", &.{fixture.text("go")});
    _ = try method(rt, event, "preventDefault", &.{});
    try node_shared.set_property(rt, event, "returnValue", false_value);
    try testing.expectEqual(false_value, try property(rt, event, "defaultPrevented"));
    const options = object.create_plain_object(rt);
    try node_shared.set_property(rt, options, "cancelable", true_value);
    const cancelable = try fixture.make("Event", &.{ fixture.text("go"), options });
    try node_shared.set_property(rt, cancelable, "returnValue", true_value);
    try testing.expectEqual(false_value, try property(rt, cancelable, "defaultPrevented"));
    try node_shared.set_property(rt, cancelable, "returnValue", false_value);
    try testing.expectEqual(true_value, try property(rt, cancelable, "defaultPrevented"));
    // A passive listener's preventDefault does nothing.
    const target = try fixture.make("EventTarget", &.{});
    const record = new_record(rt);
    const preventing = node_shared.make_plain_function(rt, preventing_body, "preventing", 1, record);
    const passive = object.create_plain_object(rt);
    try node_shared.set_property(rt, passive, "passive", true_value);
    _ = try method(rt, target, "addEventListener", &.{ fixture.text("go"), preventing, passive });
    const fresh = try fixture.make("Event", &.{ fixture.text("go"), options });
    try testing.expectEqual(true_value, try method(rt, target, "dispatchEvent", &.{fresh}));
    try testing.expectEqual(@as(f64, 1), try count_of(rt, record));
}

test "a CustomEvent holds its detail and a trusted event reads as trusted" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const rt = fixture.host.rt;
    const options = object.create_plain_object(rt);
    try node_shared.set_property(rt, options, "detail", value_module.from_number(7));
    const custom = try fixture.make("CustomEvent", &.{ fixture.text("x"), options });
    try testing.expectEqual(value_module.from_number(7), try property(rt, custom, "detail"));
    const bare = try fixture.make("CustomEvent", &.{fixture.text("x")});
    try testing.expectEqual(null_value, try property(rt, bare, "detail"));
    try expect_code(rt, fixture.make("CustomEvent", &.{}), "ERR_MISSING_ARGS");
    const plain = try fixture.make("Event", &.{fixture.text("x")});
    const getter_owner = try property(rt, fixture.get("CustomEvent"), "prototype");
    const descriptor_detail = try method(rt, test_runtime.lookup(rt, "Object"), "getOwnPropertyDescriptor", &.{ getter_owner, fixture.text("detail") });
    const detail_getter = try property(rt, descriptor_detail, "get");
    try expect_code(rt, function.call(rt, detail_getter, plain, &.{}), "ERR_INVALID_THIS");
    const trusted_init = object.create_plain_object(rt);
    _ = try object.create_data_property(rt, trusted_init, fixture.get("kTrustEvent"), true_value);
    const trusted = try fixture.make("Event", &.{ fixture.text("x"), trusted_init });
    try testing.expectEqual(true_value, try property(rt, trusted, "isTrusted"));
}

test "an Event's custom inspect shows its name and fields, or the name alone below depth 0" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const rt = fixture.host.rt;
    const event = try fixture.make("Event", &.{fixture.text("go")});
    const inspect_key = try fixture.held("customInspectSymbol");
    const inspect = try object.get_property(rt, event, inspect_key);
    const short = try function.call(rt, inspect, event, &.{ value_module.from_number(-1), object.create_plain_object(rt) });
    try expect_text(rt, short, "Event");
    const options = object.create_plain_object(rt);
    try node_shared.set_property(rt, options, "depth", value_module.from_number(2));
    const long = try function.call(rt, inspect, event, &.{ value_module.from_number(2), options });
    try testing.expect(value_module.is_string(long));
    const target = try fixture.make("EventTarget", &.{});
    const target_inspect = try object.get_property(rt, target, inspect_key);
    try expect_text(rt, try function.call(rt, target_inspect, target, &.{ value_module.from_number(-1), options }), "EventTarget");
    try expect_text(rt, try function.call(rt, target_inspect, target, &.{ value_module.from_number(1), options }), "EventTarget {}");
}

test "dispatchEvent runs each listener once in order, with once, capture and duplicates" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const rt = fixture.host.rt;
    const target = try fixture.make("EventTarget", &.{});
    const record = new_record(rt);
    const listener = recorder(rt, record);
    const go = fixture.text("go");
    _ = try method(rt, target, "addEventListener", &.{ go, listener });
    _ = try method(rt, target, "addEventListener", &.{ go, listener });
    _ = try method(rt, target, "addEventListener", &.{ go, listener, true_value });
    const event = try fixture.make("Event", &.{go});
    try testing.expectEqual(true_value, try method(rt, target, "dispatchEvent", &.{event}));
    try testing.expectEqual(@as(f64, 2), try count_of(rt, record));
    try testing.expectEqual(target, try property(rt, record, "this"));
    try testing.expectEqual(event, try property(rt, record, "argument"));
    try testing.expectEqual(target, try property(rt, event, "target"));
    // Removing takes the matching capture only.
    _ = try method(rt, target, "removeEventListener", &.{ go, listener, true_value });
    const again = try fixture.make("Event", &.{go});
    _ = try method(rt, target, "dispatchEvent", &.{again});
    try testing.expectEqual(@as(f64, 3), try count_of(rt, record));
    const capture_options = object.create_plain_object(rt);
    try node_shared.set_property(rt, capture_options, "capture", false_value);
    _ = try method(rt, target, "removeEventListener", &.{ go, listener, capture_options });
    _ = try method(rt, target, "dispatchEvent", &.{try fixture.make("Event", &.{go})});
    try testing.expectEqual(@as(f64, 3), try count_of(rt, record));
    // A once listener comes off after its first call.
    const once_options = object.create_plain_object(rt);
    try node_shared.set_property(rt, once_options, "once", true_value);
    _ = try method(rt, target, "addEventListener", &.{ go, listener, once_options });
    _ = try method(rt, target, "dispatchEvent", &.{try fixture.make("Event", &.{go})});
    _ = try method(rt, target, "dispatchEvent", &.{try fixture.make("Event", &.{go})});
    try testing.expectEqual(@as(f64, 4), try count_of(rt, record));
    // Removing what is not there does nothing.
    _ = try method(rt, target, "removeEventListener", &.{ go, listener });
    _ = try method(rt, target, "removeEventListener", &.{ fixture.text("other"), listener });
    _ = try method(rt, target, "removeEventListener", &.{ go, null_value });
}

test "dispatchEvent checks this, its argument and recursion, and the listener checks its kind" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const rt = fixture.host.rt;
    const target = try fixture.make("EventTarget", &.{});
    const plain = object.create_plain_object(rt);
    const prototype = try property(rt, fixture.get("EventTarget"), "prototype");
    const dispatch = try property(rt, prototype, "dispatchEvent");
    try expect_code(rt, function.call(rt, dispatch, plain, &.{}), "ERR_INVALID_THIS");
    try expect_code(rt, method(rt, target, "dispatchEvent", &.{}), "ERR_MISSING_ARGS");
    try expect_code(rt, method(rt, target, "dispatchEvent", &.{plain}), "ERR_INVALID_ARG_TYPE");
    const event = try fixture.make("Event", &.{fixture.text("go")});
    try object.set_property(rt, event, try fixture.held("kIsBeingDispatched"), true_value);
    try expect_code(rt, method(rt, target, "dispatchEvent", &.{event}), "ERR_EVENT_RECURSION");
    const add = try property(rt, prototype, "addEventListener");
    try expect_code(rt, function.call(rt, add, plain, &.{}), "ERR_INVALID_THIS");
    try expect_code(rt, method(rt, target, "addEventListener", &.{fixture.text("go")}), "ERR_MISSING_ARGS");
    try expect_code(rt, method(rt, target, "addEventListener", &.{ fixture.text("go"), value_module.from_number(5) }), "ERR_INVALID_ARG_TYPE");
    try expect_code(rt, method(rt, target, "removeEventListener", &.{fixture.text("go")}), "ERR_MISSING_ARGS");
    const remove = try property(rt, prototype, "removeEventListener");
    try expect_code(rt, function.call(rt, remove, plain, &.{}), "ERR_INVALID_THIS");
    const made_symbol = symbol.create_symbol(rt, fixture.text("s"));
    const record = new_record(rt);
    try expect_code(rt, method(rt, target, "addEventListener", &.{ made_symbol, recorder(rt, record) }), "ERR_INVALID_ARG_TYPE");
    try expect_code(rt, method(rt, target, "addEventListener", &.{ fixture.text("go"), recorder(rt, record), value_module.from_number(3) }), "ERR_INVALID_ARG_TYPE");
}

test "a listener that has no effect gives a warning and is not added" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const rt = fixture.host.rt;
    const process = try fixture.held("process");
    const record = new_record(rt);
    try node_shared.set_property(rt, process, "emitWarning", recorder(rt, record));
    const target = try fixture.make("EventTarget", &.{});
    _ = try method(rt, target, "addEventListener", &.{ fixture.text("go"), undefined_value });
    try testing.expectEqual(@as(f64, 1), try count_of(rt, record));
    const warning = try property(rt, record, "argument");
    try expect_text(rt, try property(rt, warning, "name"), "AddEventListenerArgumentTypeWarning");
    try expect_text(rt, try property(rt, warning, "message"), "addEventListener called with undefined which has no effect.");
    try testing.expectEqual(undefined_value, try object.get_property(rt, target, try fixture.held("kEvents")));
}

test "more listeners than the maximum give MaxListenersExceededWarning once" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const rt = fixture.host.rt;
    const process = try fixture.held("process");
    const record = new_record(rt);
    try node_shared.set_property(rt, process, "emitWarning", recorder(rt, record));
    const target = try fixture.make("EventTarget", &.{});
    try object.set_property(rt, target, try fixture.held("kMaxEventTargetListeners"), value_module.from_number(1));
    for (0..3) |_| {
        const other = new_record(rt);
        _ = try method(rt, target, "addEventListener", &.{ fixture.text("go"), recorder(rt, other) });
    }
    try testing.expectEqual(@as(f64, 1), try count_of(rt, record));
    const warning = try property(rt, record, "argument");
    try expect_text(rt, try property(rt, warning, "name"), "MaxListenersExceededWarning");
    try testing.expectEqual(value_module.from_number(2), try property(rt, warning, "count"));
    try testing.expectEqual(target, try property(rt, warning, "target"));
}

test "stopImmediatePropagation skips the rest unless a listener resists it" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const rt = fixture.host.rt;
    const target = try fixture.make("EventTarget", &.{});
    const go = fixture.text("go");
    const stopping = node_shared.make_plain_function(rt, stopping_body, "stopping", 1, object.create_plain_object(rt));
    const record = new_record(rt);
    _ = try method(rt, target, "addEventListener", &.{ go, stopping });
    _ = try method(rt, target, "addEventListener", &.{ go, recorder(rt, record) });
    _ = try method(rt, target, "dispatchEvent", &.{try fixture.make("Event", &.{go})});
    try testing.expectEqual(@as(f64, 0), try count_of(rt, record));
    const resisting = new_record(rt);
    const options = object.create_plain_object(rt);
    _ = try object.create_data_property(rt, options, fixture.get("kResistStopPropagation"), true_value);
    _ = try method(rt, target, "addEventListener", &.{ go, recorder(rt, resisting), options });
    _ = try method(rt, target, "dispatchEvent", &.{try fixture.make("Event", &.{go})});
    try testing.expectEqual(@as(f64, 1), try count_of(rt, resisting));
    try testing.expectEqual(@as(f64, 0), try count_of(rt, record));
}

test "an object listener's handleEvent runs, and its callback returns a promise" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const rt = fixture.host.rt;
    const target = try fixture.make("EventTarget", &.{});
    const record = new_record(rt);
    const listener = object.create_plain_object(rt);
    try node_shared.set_property(rt, listener, "handleEvent", recorder(rt, record));
    _ = try method(rt, target, "addEventListener", &.{ fixture.text("go"), listener });
    const empty_listener = object.create_plain_object(rt);
    _ = try method(rt, target, "addEventListener", &.{ fixture.text("go"), empty_listener });
    const event = try fixture.make("Event", &.{fixture.text("go")});
    _ = try method(rt, target, "dispatchEvent", &.{event});
    try testing.expectEqual(@as(f64, 1), try count_of(rt, record));
    try testing.expectEqual(listener, try property(rt, record, "this"));
    // getEventListeners of node:events reads the list, each listener as it was added.
    const get_listeners = node_modules_test_export(&fixture, "node:events", "getEventListeners");
    const listed = try function.call(rt, get_listeners, undefined_value, &.{ target, fixture.text("go") });
    try testing.expectEqual(@as(u64, 2), try node_shared.array_length(rt, listed));
    try testing.expectEqual(listener, try node_shared.array_at(rt, listed, 0));
    const count = node_modules_test_export(&fixture, "node:events", "listenerCount");
    try testing.expectEqual(value_module.from_number(2), try function.call(rt, count, undefined_value, &.{ target, fixture.text("go") }));
    try testing.expectEqual(value_module.from_number(0), try function.call(rt, count, undefined_value, &.{ target, fixture.text("none") }));
}

//
// An export of another module.
//
fn node_modules_test_export(fixture: *Fixture, module_path: []const u8, name: []const u8) Value {
    return fixture.modules.export_of(module_path, name);
}

test "a listener's throw and a returned promise's rejection go to process.nextTick" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const rt = fixture.host.rt;
    const process = try fixture.held("process");
    const ticks = new_record(rt);
    try node_shared.set_property(rt, process, "nextTick", recorder(rt, ticks));
    const target = try fixture.make("EventTarget", &.{});
    const thrower_record = new_record(rt);
    try node_shared.set_property(rt, thrower_record, "error", fixture.text("broke"));
    const thrower = node_shared.make_plain_function(rt, throwing_body, "thrower", 1, thrower_record);
    _ = try method(rt, target, "addEventListener", &.{ fixture.text("go"), thrower });
    _ = try method(rt, target, "dispatchEvent", &.{try fixture.make("Event", &.{fixture.text("go")})});
    try testing.expectEqual(@as(f64, 1), try count_of(rt, ticks));
    // The queued tick throws the error.
    const tick = try property(rt, ticks, "argument");
    try testing.expectError(error.Thrown, function.call(rt, tick, undefined_value, &.{}));
    try expect_text(rt, promise.take_exception(rt), "broke");
    // A listener returning a thenable gets addCatch's rejection handler.
    const thenable_record = new_record(rt);
    const thenable = object.create_plain_object(rt);
    try node_shared.set_property(rt, thenable, "then", recorder(rt, thenable_record));
    const returning = new_record(rt);
    try node_shared.set_property(rt, returning, "result", thenable);
    _ = try method(rt, target, "addEventListener", &.{ fixture.text("ret"), recorder(rt, returning) });
    _ = try method(rt, target, "dispatchEvent", &.{try fixture.make("Event", &.{fixture.text("ret")})});
    try testing.expectEqual(@as(f64, 1), try count_of(rt, thenable_record));
}

test "a signal's abort removes the listener, and an aborted signal adds none" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const rt = fixture.host.rt;
    const target = try fixture.make("EventTarget", &.{});
    const controller_class = fixture.modules.export_of("node:internal/globals/abort", "AbortController");
    const controller = try function.construct(rt, controller_class, &.{}, controller_class);
    const signal = try property(rt, controller, "signal");
    const record = new_record(rt);
    const listener = recorder(rt, record);
    const options = object.create_plain_object(rt);
    try node_shared.set_property(rt, options, "signal", signal);
    _ = try method(rt, target, "addEventListener", &.{ fixture.text("go"), listener, options });
    _ = try method(rt, controller, "abort", &.{});
    _ = try method(rt, target, "dispatchEvent", &.{try fixture.make("Event", &.{fixture.text("go")})});
    try testing.expectEqual(@as(f64, 0), try count_of(rt, record));
    _ = try method(rt, target, "addEventListener", &.{ fixture.text("go"), listener, options });
    _ = try method(rt, target, "dispatchEvent", &.{try fixture.make("Event", &.{fixture.text("go")})});
    try testing.expectEqual(@as(f64, 0), try count_of(rt, record));
    try node_shared.set_property(rt, options, "signal", value_module.from_number(1));
    try expect_code(rt, method(rt, target, "addEventListener", &.{ fixture.text("go"), listener, options }), "ERR_INVALID_ARG_TYPE");
}

test "a weak listener is removed through kRemoveWeakListenerHelper and its Listener methods" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const rt = fixture.host.rt;
    const target = try fixture.make("EventTarget", &.{});
    const retainer = object.create_plain_object(rt);
    const record = new_record(rt);
    const listener = recorder(rt, record);
    const options = object.create_plain_object(rt);
    _ = try object.create_data_property(rt, options, fixture.get("kWeakHandler"), retainer);
    _ = try method(rt, target, "addEventListener", &.{ fixture.text("go"), listener, options });
    _ = try method(rt, target, "dispatchEvent", &.{try fixture.make("Event", &.{fixture.text("go")})});
    try testing.expectEqual(@as(f64, 1), try count_of(rt, record));
    const events = try object.get_property(rt, target, fixture.get("kEvents"));
    const root = try node_shared.call_map(rt, events, "get", &.{fixture.text("go")});
    const node = try property(rt, root, "next");
    try testing.expectEqual(true_value, try property(rt, node, "weak"));
    try testing.expectEqual(false_value, try property(rt, node, "once"));
    try testing.expectEqual(false_value, try property(rt, node, "capture"));
    try testing.expectEqual(false_value, try property(rt, node, "passive"));
    try testing.expectEqual(false_value, try property(rt, node, "isNodeStyleListener"));
    try testing.expectEqual(false_value, try property(rt, node, "resistStopPropagation"));
    try testing.expectEqual(true_value, try method(rt, node, "same", &.{ listener, false_value }));
    try node_shared.set_property(rt, node, "removed", true_value);
    try testing.expectEqual(true_value, try property(rt, node, "removed"));
    try node_shared.set_property(rt, node, "removed", false_value);
    const helper = try object.get_property(rt, target, try fixture.held("kRemoveWeakListenerHelper"));
    _ = try function.call(rt, helper, target, &.{ fixture.text("go"), node });
    try testing.expectEqual(true_value, try property(rt, node, "removed"));
    try testing.expectEqual(undefined_value, try node_shared.call_map(rt, events, "get", &.{fixture.text("go")}));
    _ = try function.call(rt, helper, target, &.{ fixture.text("go"), node });
    // The cleanup the registry runs for a collected listener calls the helper too.
    const held_value = object.create_plain_object(rt);
    try node_shared.set_property(rt, held_value, "eventTarget", try event_target.make_weak_ref(rt, target));
    try node_shared.set_property(rt, held_value, "listener", node);
    try node_shared.set_property(rt, held_value, "eventType", fixture.text("go"));
    const cleanup = @import("node-undici-shared.zig").closure(rt, event_target.weak_listener_cleanup, "", 1, fixture.state(), undefined_value);
    _ = try function.call(rt, cleanup, undefined_value, &.{held_value});
    // A Listener can be made through the class a listener's prototype names.
    const listener_class = try fixture.held("Listener");
    const root_object = object.create_plain_object(rt);
    const made = try function.construct(rt, listener_class, &.{ target, fixture.text("x"), root_object, listener }, listener_class);
    try testing.expectEqual(made, try property(rt, root_object, "next"));
    _ = try method(rt, made, "remove", &.{});
    try testing.expectEqual(undefined_value, try property(rt, root_object, "next"));
}

test "a NodeEventTarget gives node:events-style methods" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const rt = fixture.host.rt;
    const target = try fixture.make("NodeEventTarget", &.{});
    const record = new_record(rt);
    const listener = recorder(rt, record);
    const go = fixture.text("go");
    try testing.expectEqual(@as(u64, 0), try node_shared.array_length(rt, try method(rt, target, "eventNames", &.{})));
    try testing.expectEqual(value_module.from_number(0), try method(rt, target, "listenerCount", &.{go}));
    try testing.expectEqual(target, try method(rt, target, "removeAllListeners", &.{}));
    try testing.expectEqual(target, try method(rt, target, "on", &.{ go, listener }));
    try testing.expectEqual(value_module.from_number(1), try method(rt, target, "listenerCount", &.{go}));
    try testing.expectEqual(true_value, try method(rt, target, "emit", &.{ go, value_module.from_number(9) }));
    try testing.expectEqual(value_module.from_number(9), try property(rt, record, "argument"));
    try testing.expectEqual(target, try method(rt, target, "off", &.{ go, listener }));
    try testing.expectEqual(false_value, try method(rt, target, "emit", &.{ go, value_module.from_number(9) }));
    _ = try method(rt, target, "once", &.{ go, listener });
    _ = try method(rt, target, "emit", &.{go});
    _ = try method(rt, target, "emit", &.{go});
    try testing.expectEqual(@as(f64, 2), try count_of(rt, record));
    _ = try method(rt, target, "addListener", &.{ go, listener });
    const names = try method(rt, target, "eventNames", &.{});
    try expect_text(rt, try node_shared.array_at(rt, names, 0), "go");
    _ = try method(rt, target, "removeListener", &.{ go, listener });
    _ = try method(rt, target, "addListener", &.{ go, listener });
    try testing.expectEqual(target, try method(rt, target, "removeAllListeners", &.{go}));
    try testing.expectEqual(value_module.from_number(0), try method(rt, target, "listenerCount", &.{go}));
    _ = try method(rt, target, "addListener", &.{ go, listener });
    _ = try method(rt, target, "removeAllListeners", &.{});
    // A Symbol type is counted under its descriptive string.
    try testing.expectEqual(value_module.from_number(0), try method(rt, target, "listenerCount", &.{symbol.create_symbol(rt, go)}));
    _ = try method(rt, target, "setMaxListeners", &.{value_module.from_number(3)});
    try testing.expectEqual(value_module.from_number(3), try method(rt, target, "getMaxListeners", &.{}));
    try expect_code(rt, method(rt, target, "emit", &.{value_module.from_number(1)}), "ERR_INVALID_ARG_TYPE");
    // Each method checks this.
    const plain = try fixture.make("EventTarget", &.{});
    const prototype = try property(rt, fixture.get("NodeEventTarget"), "prototype");
    const names_to_check = [_][]const u8{ "setMaxListeners", "getMaxListeners", "eventNames", "listenerCount", "off", "on", "emit", "once", "removeAllListeners" };
    for (names_to_check) |name| {
        try expect_code(rt, function.call(rt, try property(rt, prototype, name), plain, &.{}), "ERR_INVALID_THIS");
    }
}

test "isEventTarget reads the constructor's flag and initEventTarget sets the fields" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const rt = fixture.host.rt;
    const is_target = fixture.get("isEventTarget");
    const target = try fixture.make("EventTarget", &.{});
    try testing.expectEqual(true_value, try function.call(rt, is_target, undefined_value, &.{target}));
    try testing.expectEqual(undefined_value, try function.call(rt, is_target, undefined_value, &.{null_value}));
    try testing.expectEqual(undefined_value, try function.call(rt, is_target, undefined_value, &.{value_module.from_number(1)}));
    const plain = object.create_plain_object(rt);
    _ = try function.call(rt, fixture.get("initEventTarget"), undefined_value, &.{plain});
    _ = try function.call(rt, fixture.get("initNodeEventTarget"), undefined_value, &.{plain});
    try testing.expectEqual(value_module.from_number(10), try object.get_property(rt, plain, try fixture.held("kMaxEventTargetListeners")));
    // kCreateEvent makes a CustomEvent with the value as its detail.
    const create = try object.get_property(rt, target, fixture.get("kCreateEvent"));
    const made = try function.call(rt, create, target, &.{ value_module.from_number(4), fixture.text("x") });
    try testing.expectEqual(value_module.from_number(4), try property(rt, made, "detail"));
    // kRemoveListener does nothing.
    const remove_hook = try object.get_property(rt, target, fixture.get("kRemoveListener"));
    try testing.expectEqual(undefined_value, try function.call(rt, remove_hook, target, &.{}));
    // The private field check names the field.
    try testing.expectError(error.Thrown, event_target.private_get(rt, fixture.state(), plain, "bubbles"));
    _ = promise.take_exception(rt);
    try testing.expectError(error.Thrown, event_target.private_set(rt, fixture.state(), plain, "bubbles", true_value));
    _ = promise.take_exception(rt);
    try testing.expect(event_target.is_integer(value_module.from_number(3)));
    try testing.expect(!event_target.is_integer(value_module.from_number(3.5)));
    try testing.expect(!event_target.is_integer(fixture.text("3")));
}

test "defineEventHandler's accessor keeps its wrapper as the handler changes" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const rt = fixture.host.rt;
    const target = try fixture.make("EventTarget", &.{});
    const ping = fixture.text("ping");
    _ = try function.call(rt, fixture.get("defineEventHandler"), undefined_value, &.{ target, ping });
    const key = define.key_of(rt, "onping");
    try testing.expectEqual(null_value, try object.get_property(rt, target, key));
    const record = new_record(rt);
    const first = recorder(rt, record);
    const second = recorder(rt, record);
    try object.set_property(rt, target, key, first);
    try testing.expectEqual(first, try object.get_property(rt, target, key));
    try object.set_property(rt, target, key, second);
    try testing.expectEqual(second, try object.get_property(rt, target, key));
    _ = try method(rt, target, "dispatchEvent", &.{try fixture.make("Event", &.{ping})});
    try testing.expectEqual(@as(f64, 1), try count_of(rt, record));
    // An object handler is kept, but the wrapper calls only a function.
    const holder = object.create_plain_object(rt);
    try object.set_property(rt, target, key, holder);
    try testing.expectEqual(holder, try object.get_property(rt, target, key));
    _ = try method(rt, target, "dispatchEvent", &.{try fixture.make("Event", &.{ping})});
    try testing.expectEqual(@as(f64, 1), try count_of(rt, record));
    // A primitive turns the handler off.
    try object.set_property(rt, target, key, value_module.from_number(1));
    try testing.expectEqual(null_value, try object.get_property(rt, target, key));
    // A wrapper something removed is added again when a function is set.
    try object.set_property(rt, target, key, second);
    const get_listeners = node_modules_test_export(&fixture, "node:events", "getEventListeners");
    const listed = try function.call(rt, get_listeners, undefined_value, &.{ target, ping });
    const wrapper = try node_shared.array_at(rt, listed, 0);
    _ = try method(rt, target, "removeEventListener", &.{ ping, wrapper });
    try object.set_property(rt, target, key, first);
    _ = try method(rt, target, "dispatchEvent", &.{try fixture.make("Event", &.{ping})});
    try testing.expectEqual(@as(f64, 2), try count_of(rt, record));
    // The accessor checks this has the handlers field.
    const descriptor = try method(rt, test_runtime.lookup(rt, "Object"), "getOwnPropertyDescriptor", &.{ target, fixture.text("onping") });
    const getter = try property(rt, descriptor, "get");
    try expect_code(rt, function.call(rt, getter, object.create_plain_object(rt), &.{}), "ERR_INVALID_THIS");
    try expect_text(rt, try property(rt, getter, "name"), "get onping");
    try expect_code(rt, function.construct(rt, getter, &.{}, getter), "ERR_INVALID_THIS");
    const setter = try property(rt, descriptor, "set");
    try expect_code(rt, function.construct(rt, setter, &.{}, setter), "ERR_INVALID_THIS");
}

test "ErrorEvent, MessageEvent and CloseEvent hold their fields behind getters" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const rt = fixture.host.rt;
    const options = object.create_plain_object(rt);
    try node_shared.set_property(rt, options, "message", fixture.text("broke"));
    try node_shared.set_property(rt, options, "lineno", value_module.from_number(12.9));
    try node_shared.set_property(rt, options, "data", value_module.from_number(42));
    try node_shared.set_property(rt, options, "wasClean", true_value);
    try node_shared.set_property(rt, options, "code", value_module.from_number(70000));
    try node_shared.set_property(rt, options, "reason", fixture.text("done"));
    const type_text = fixture.text("x");
    const error_event = try fixture.make("ErrorEvent", &.{ type_text, options });
    try expect_text(rt, try property(rt, error_event, "message"), "broke");
    try testing.expectEqual(value_module.from_number(12), try property(rt, error_event, "lineno"));
    try testing.expectEqual(undefined_value, try property(rt, error_event, "error"));
    const message_event = try fixture.make("MessageEvent", &.{ type_text, options });
    try testing.expectEqual(value_module.from_number(42), try property(rt, message_event, "data"));
    try testing.expectEqual(null_value, try property(rt, message_event, "source"));
    try testing.expectEqual(@as(u64, 0), try node_shared.array_length(rt, try property(rt, message_event, "ports")));
    const close_event = try fixture.make("CloseEvent", &.{ type_text, options });
    try testing.expectEqual(true_value, try property(rt, close_event, "wasClean"));
    try testing.expectEqual(value_module.from_number(4464), try property(rt, close_event, "code"));
    try expect_text(rt, try property(rt, close_event, "reason"), "done");
    const bare = try fixture.make("CloseEvent", &.{type_text});
    try testing.expectEqual(false_value, try property(rt, bare, "wasClean"));
    try testing.expectEqual(value_module.from_number(0), try property(rt, bare, "code"));
    const prototype = try property(rt, fixture.get("ErrorEvent"), "prototype");
    try testing.expectError(error.Thrown, property(rt, prototype, "message"));
    _ = promise.take_exception(rt);
    try testing.expectError(error.Thrown, function.call(rt, fixture.get("ErrorEvent"), undefined_value, &.{type_text}));
    _ = promise.take_exception(rt);
    try expect_code(rt, fixture.make("MessageEvent", &.{}), "ERR_MISSING_ARGS");
}

test "whole_number_of wraps into its range and gives zero for NaN" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try testing.expectEqual(@as(f64, 0), try event_target.whole_number_of(rt, undefined_value, 65536));
    try testing.expectEqual(@as(f64, 65535), try event_target.whole_number_of(rt, value_module.from_number(-1), 65536));
    try testing.expectEqual(@as(f64, 0), try event_target.whole_number_of(rt, value_module.from_number(std.math.nan(f64)), 65536));
}
