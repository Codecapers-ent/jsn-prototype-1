//
// Tests node-abort.zig, the translation of node's lib/internal/abort_controller.js, against
// the real modules a runtime evaluates: AbortController and AbortSignal with their members
// in node's order, aborting and the abort event, the default reason, AbortSignal.abort,
// AbortSignal.timeout and its weak timer, AbortSignal.any and the composite signals' sources
// and dependants, the three FinalizationRegistry cleanups, gcPersistentSignals, the custom
// inspect methods, aborted, transferableAbortSignal, transferableAbortController,
// ClonedAbortSignal and abortSignal. Each expectation is what node v26 gives.
//

const std = @import("std");
const abort = @import("node-abort.zig");
const collections = @import("collections.zig");
const define = @import("define.zig");
const event_loop = @import("../event-loop.zig");
const event_target = @import("node-event-target.zig");
const function = @import("../function.zig");
const node_dom_exception = @import("node-dom-exception.zig");
const node_errors = @import("node-errors.zig");
const node_modules_test = @import("node-modules.test.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const promise = @import("../promise.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const test_runtime = @import("../test-runtime.zig");
const u = @import("node-undici-shared.zig");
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
const path = "node:internal/globals/abort";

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
        return define.slots_of(self.get("AbortSignal"))[0];
    }

    //
    // One of the state's values, such as an internal symbol.
    //
    fn held(self: *Fixture, name: []const u8) !Value {
        return node_shared.state_get(self.host.rt, self.state(), name);
    }

    //
    // new AbortController().
    //
    fn controller(self: *Fixture) !Value {
        const class = self.get("AbortController");
        return function.construct(self.host.rt, class, &.{}, class);
    }

    //
    // A string value.
    //
    fn text(self: *Fixture, bytes: []const u8) Value {
        return string.string_from_latin1(self.host.rt, bytes);
    }
};

//
// A module state for node-abort.zig built without the module table, for the tests of
// modules built on it: the event-target state of make_event_target_state, internal/errors'
// state from create_errors and a DOMException from create_dom_exception. The classes and
// functions are in the state under their names.
//
pub fn make_abort_state(rt: *Runtime) !Value {
    const event_state = try @import("node-event-target.test.zig").make_event_target_state(rt);
    const errors_state = try node_errors.create_errors(rt);
    const state = node_shared.make_state(rt);
    node_shared.state_set(rt, state, "DOMException", try node_dom_exception.create_dom_exception(rt));
    const event_names = [_][]const u8{
        "EventTarget", "Event", "kEvents", "kTrustEvent", "kNewListener",
        "kRemoveListener", "kResistStopPropagation", "kWeakHandler",
    };
    for (event_names) |name| {
        node_shared.state_set(rt, state, name, try node_shared.state_get(rt, event_state, name));
    }
    const define_handler = node_shared.make_plain_function(rt, event_target.define_event_handler_body, "defineEventHandler", 2, event_state);
    node_shared.state_set(rt, state, "defineEventHandler", define_handler);
    const codes = try node_shared.state_get(rt, errors_state, "codes");
    for (abort.error_codes) |name| {
        node_shared.state_set(rt, state, name, try property(rt, codes, name));
    }
    for (abort.error_values) |name| {
        node_shared.state_set(rt, state, name, try node_shared.state_get(rt, errors_state, name));
    }
    const emitter = try node_shared.state_get(rt, event_state, "EventEmitter");
    node_shared.state_set(rt, state, "kMaxEventTargetListeners", try property(rt, emitter, "kMaxEventTargetListeners"));
    try abort.fill_state(rt, state);
    try abort.create_classes(rt, state);
    return state;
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
    if (!string.equals_latin1(rt, value, expected)) {
        std.debug.print("expected \"{s}\"\n", .{expected});
        return error.TestUnexpectedText;
    }
}

//
// Expects `result` to throw an error whose name, code (or undefined) and message are given,
// and clears the exception.
//
fn expect_error(rt: *Runtime, result: anytype, name: []const u8, code: ?[]const u8, message: []const u8) !void {
    if (result) |_| {
        return error.TestExpectedThrow;
    } else |_| {}
    const thrown = rt.pending_exception;
    rt.pending_exception = undefined_value;
    try expect_text(rt, try property(rt, thrown, "name"), name);
    if (code) |expected| {
        try expect_text(rt, try property(rt, thrown, "code"), expected);
    } else {
        try testing.expectEqual(undefined_value, try property(rt, thrown, "code"));
    }
    try expect_text(rt, try property(rt, thrown, "message"), message);
}

//
// A recording listener: counts its calls in `record` and keeps the last event and this.
//
fn recording_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const record = node_shared.state_of(call);
    const count = try node_shared.state_get(rt, record, "count");
    node_shared.state_set(rt, record, "count", value_module.from_number(value_module.to_number_unchecked(count) + 1));
    node_shared.state_set(rt, record, "event", define.argument(call, 0));
    node_shared.state_set(rt, record, "this", call.this);
    return undefined_value;
}

//
// A new record and the listener that writes to it.
//
fn recorder(rt: *Runtime) [2]Value {
    const record = node_shared.make_state(rt);
    node_shared.state_set(rt, record, "count", value_module.from_number(0));
    return .{ record, node_shared.make_plain_function(rt, recording_body, "listener", 1, record) };
}

//
// The calls a record counted.
//
fn count_of(rt: *Runtime, record: Value) !f64 {
    return value_module.to_number_unchecked(try node_shared.state_get(rt, record, "count"));
}

//
// Runs the queued promise jobs.
//
fn run_jobs(rt: *Runtime) !void {
    try testing.expectEqual(@as(?Value, null), promise.run_jobs(rt));
}

//
// The state of a promise.
//
fn state_of(promise_value: Value) u64 {
    return promise.promise_of(promise_value).state;
}

//
// The result of a settled promise.
//
fn result_of(promise_value: Value) Value {
    return promise.promise_of(promise_value).result;
}

//
// The getter of the accessor `name` on `target`.
//
fn getter_of(rt: *Runtime, target: Value, name: []const u8) !Value {
    var descriptor: object.PropertyDescriptor = .{};
    try testing.expect(try object.get_own_property(rt, target, define.key_of(rt, name), &descriptor));
    return descriptor.getter;
}

//
// Whether gcPersistentSignals holds `signal`.
//
fn persisted(fixture: *Fixture, signal: Value) !bool {
    const set = try fixture.held("gcPersistentSignals");
    return u.truthy(try node_shared.call_primordial(fixture.host.rt, collections.set_has, set, &.{signal}));
}

//
// signal[symbol] for one of the state's symbols.
//
fn field(fixture: *Fixture, signal: Value, name: []const u8) !Value {
    return abort.sget(fixture.host.rt, fixture.state(), signal, name);
}

test "make_abort_state builds a state whose classes work" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_abort_state(rt);
    const class = try node_shared.state_get(rt, state, "AbortController");
    const controller = try function.construct(rt, class, &.{}, class);
    _ = try method(rt, controller, "abort", &.{});
    const reason = try property(rt, try property(rt, controller, "signal"), "reason");
    try expect_text(rt, try property(rt, reason, "name"), "AbortError");
}

test "AbortSignal and AbortController have node's members in node's order" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const rt = fixture.host.rt;
    const signal_class = fixture.get("AbortSignal");
    const prototype = try property(rt, signal_class, "prototype");
    const names = try test_runtime.call_value(rt, "Object.getOwnPropertyNames", undefined_value, &.{prototype});
    try expect_text(rt, try method(rt, names, "join", &.{fixture.text(",")}), "constructor,aborted,reason,throwIfAborted,onabort");
    const keys = try test_runtime.call_value(rt, "Object.keys", undefined_value, &.{prototype});
    try expect_text(rt, try method(rt, keys, "join", &.{fixture.text(",")}), "aborted,onabort");
    const statics = try test_runtime.call_value(rt, "Object.getOwnPropertyNames", undefined_value, &.{signal_class});
    try expect_text(rt, try method(rt, statics, "join", &.{fixture.text(",")}), "length,name,prototype,abort,timeout,any");
    const controller_prototype = try property(rt, fixture.get("AbortController"), "prototype");
    const controller_keys = try test_runtime.call_value(rt, "Object.keys", undefined_value, &.{controller_prototype});
    try expect_text(rt, try method(rt, controller_keys, "join", &.{fixture.text(",")}), "signal,abort");
    const tag = try object.get_property(rt, prototype, runtime_state.well_known_symbol(rt, .to_string_tag));
    try expect_text(rt, tag, "AbortSignal");
    // The signal extends EventTarget.
    const target_prototype = try property(rt, try fixture.held("EventTarget"), "prototype");
    try testing.expectEqual(target_prototype, try object.get_prototype_of(rt, prototype));
}

test "new AbortSignal throws ERR_ILLEGAL_CONSTRUCTOR without the module's token" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const rt = fixture.host.rt;
    const class = fixture.get("AbortSignal");
    try expect_error(rt, function.construct(rt, class, &.{}, class), "TypeError", "ERR_ILLEGAL_CONSTRUCTOR", "Illegal constructor");
    const token = try fixture.held("kDontThrowSymbol");
    const made = try function.construct(rt, class, &.{token}, class);
    try testing.expectEqual(false_value, try property(rt, made, "aborted"));
    try testing.expectEqual(value_module.from_number(0), try field(&fixture, made, "kMaxEventTargetListeners"));
    try testing.expectEqual(false_value, try field(&fixture, made, "kComposite"));
    // A composite signal starts with its sources undefined and not following.
    const composite = try function.construct(rt, class, &.{ token, false_value, undefined_value, false_value, true_value }, class);
    try testing.expectEqual(false_value, try field(&fixture, composite, "kTimeout"));
    try testing.expectEqual(false_value, try field(&fixture, composite, "kFollowing"));
    try testing.expectEqual(undefined_value, try field(&fixture, composite, "kSourceSignals"));
    const outcome = test_runtime.outcome_of(rt, function.call(rt, class, undefined_value, &.{token}));
    try test_runtime.expect_thrown(rt, outcome, "TypeError");
}

test "a controller aborts its signal once, firing a trusted abort event" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const rt = fixture.host.rt;
    const controller = try fixture.controller();
    const signal = try property(rt, controller, "signal");
    try testing.expectEqual(signal, try property(rt, controller, "signal"));
    try testing.expectEqual(false_value, try property(rt, signal, "aborted"));
    try testing.expectEqual(undefined_value, try property(rt, signal, "reason"));
    try testing.expectEqual(undefined_value, try method(rt, signal, "throwIfAborted", &.{}));
    const listener = recorder(rt);
    _ = try method(rt, signal, "addEventListener", &.{ fixture.text("abort"), listener[1] });
    _ = try method(rt, controller, "abort", &.{fixture.text("why")});
    try testing.expectEqual(true_value, try property(rt, signal, "aborted"));
    try expect_text(rt, try property(rt, signal, "reason"), "why");
    try testing.expectEqual(@as(f64, 1), try count_of(rt, listener[0]));
    const event = try node_shared.state_get(rt, listener[0], "event");
    try expect_text(rt, try property(rt, event, "type"), "abort");
    try testing.expectEqual(true_value, try property(rt, event, "isTrusted"));
    _ = try method(rt, controller, "abort", &.{fixture.text("again")});
    try expect_text(rt, try property(rt, signal, "reason"), "why");
    try testing.expectEqual(@as(f64, 1), try count_of(rt, listener[0]));
    try testing.expectError(error.Thrown, method(rt, signal, "throwIfAborted", &.{}));
    try expect_text(rt, rt.pending_exception, "why");
    rt.pending_exception = undefined_value;
}

test "abort without a reason gives an AbortError DOMException with no stack frames" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const rt = fixture.host.rt;
    const controller = try fixture.controller();
    _ = try method(rt, controller, "abort", &.{});
    const reason = try property(rt, try property(rt, controller, "signal"), "reason");
    const dom_prototype = try property(rt, try fixture.held("DOMException"), "prototype");
    try testing.expectEqual(dom_prototype, try object.get_prototype_of(rt, reason));
    try expect_text(rt, try property(rt, reason, "name"), "AbortError");
    try expect_text(rt, try property(rt, reason, "message"), "This operation was aborted");
    try expect_text(rt, try property(rt, reason, "stack"), "AbortError: This operation was aborted");
    // Error.stackTraceLimit is put back.
    const error_class = try node_shared.read_global(rt, "Error");
    const limit = try property(rt, error_class, "stackTraceLimit");
    try testing.expect(value_module.is_number(limit) and value_module.to_number_unchecked(limit) != 0);
    // With the limit not writable, the reason is made without changing it.
    try node_shared.set_property(rt, error_class, "stackTraceLimit", value_module.from_number(7));
    _ = try test_runtime.call_value(rt, "Object.freeze", undefined_value, &.{error_class});
    const second = try abort.create_default_abort_reason(rt, fixture.state());
    try expect_text(rt, try property(rt, second, "name"), "AbortError");
    try testing.expectEqual(value_module.from_number(7), try property(rt, error_class, "stackTraceLimit"));
}

test "the getters and throwIfAborted throw ERR_INVALID_THIS for a non-signal" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const rt = fixture.host.rt;
    const prototype = try property(rt, fixture.get("AbortSignal"), "prototype");
    const names = [_][]const u8{ "aborted", "reason" };
    for (names) |name| {
        const getter = try getter_of(rt, prototype, name);
        try expect_error(rt, function.call(rt, getter, object.create_plain_object(rt), &.{}), "TypeError", "ERR_INVALID_THIS", "Value of \"this\" must be of type AbortSignal");
        try expect_error(rt, function.call(rt, getter, null_value, &.{}), "TypeError", "ERR_INVALID_THIS", "Value of \"this\" must be of type AbortSignal");
    }
    const throw_if = try property(rt, prototype, "throwIfAborted");
    try expect_error(rt, function.call(rt, throw_if, value_module.from_number(1), &.{}), "TypeError", "ERR_INVALID_THIS", "Value of \"this\" must be of type AbortSignal");
}

test "the controller's #signal throws V8's private member error on another object" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const rt = fixture.host.rt;
    const prototype = try property(rt, fixture.get("AbortController"), "prototype");
    const getter = try getter_of(rt, prototype, "signal");
    const message = "Cannot read private member #signal from an object whose class did not declare it";
    try expect_error(rt, function.call(rt, getter, object.create_plain_object(rt), &.{}), "TypeError", null, message);
    try expect_error(rt, function.call(rt, getter, undefined_value, &.{}), "TypeError", null, message);
    try expect_error(rt, function.call(rt, try property(rt, prototype, "abort"), object.create_plain_object(rt), &.{}), "TypeError", null, message);
    const class = fixture.get("AbortController");
    try test_runtime.expect_thrown(rt, test_runtime.outcome_of(rt, function.call(rt, class, undefined_value, &.{})), "TypeError");
}

test "AbortSignal.abort gives an aborted signal with the reason or the default" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const rt = fixture.host.rt;
    const class = fixture.get("AbortSignal");
    const given = try method(rt, class, "abort", &.{fixture.text("early")});
    try testing.expectEqual(true_value, try property(rt, given, "aborted"));
    try expect_text(rt, try property(rt, given, "reason"), "early");
    const default = try method(rt, class, "abort", &.{});
    try expect_text(rt, try property(rt, try property(rt, default, "reason"), "name"), "AbortError");
}

test "AbortSignal.timeout validates the delay and aborts with a TimeoutError on its timer" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const rt = fixture.host.rt;
    const class = fixture.get("AbortSignal");
    try expect_error(rt, method(rt, class, "timeout", &.{value_module.from_number(-1)}), "RangeError", "ERR_OUT_OF_RANGE", "The value of \"delay\" is out of range. It must be >= 0 && <= 4294967295. Received -1");
    try expect_error(rt, method(rt, class, "timeout", &.{fixture.text("1")}), "TypeError", "ERR_INVALID_ARG_TYPE", "The \"delay\" argument must be of type number. Received type string ('1')");
    const signal = try method(rt, class, "timeout", &.{value_module.from_number(5)});
    try testing.expectEqual(true_value, try field(&fixture, signal, "kTimeout"));
    try testing.expectEqual(false_value, try property(rt, signal, "aborted"));
    // The first strong abort listener keeps the signal alive, and its removal lets it go.
    const listener = recorder(rt);
    _ = try method(rt, signal, "addEventListener", &.{ fixture.text("abort"), listener[1] });
    try testing.expect(try persisted(&fixture, signal));
    _ = try method(rt, signal, "removeEventListener", &.{ fixture.text("abort"), listener[1] });
    try testing.expect(!try persisted(&fixture, signal));
    _ = try method(rt, signal, "addEventListener", &.{ fixture.text("abort"), listener[1] });
    // A listener for another type, or a second abort listener, changes nothing.
    const other = recorder(rt);
    _ = try method(rt, signal, "addEventListener", &.{ fixture.text("other"), other[1] });
    try testing.expect(event_loop.run_timers(rt, std.math.floatMax(f64)) == .completed);
    try testing.expectEqual(true_value, try property(rt, signal, "aborted"));
    const reason = try property(rt, signal, "reason");
    try expect_text(rt, try property(rt, reason, "name"), "TimeoutError");
    try expect_text(rt, try property(rt, reason, "message"), "The operation was aborted due to timeout");
    try testing.expectEqual(@as(f64, 1), try count_of(rt, listener[0]));
    try testing.expect(!try persisted(&fixture, signal));
}

test "the weak timer empties its holder and aborts the signal its WeakRef holds" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const rt = fixture.host.rt;
    const state = fixture.state();
    const signal = try property(rt, try fixture.controller(), "signal");
    try abort.persist(rt, state, signal, true);
    const holder = u.plain(rt);
    try node_shared.set_property(rt, holder, "timeout", value_module.from_number(1));
    const frame = u.plain(rt);
    try node_shared.set_property(rt, frame, "holder", holder);
    try node_shared.set_property(rt, frame, "weakRef", try abort.get_weak_ref(rt, state, signal));
    const fired = u.closure(rt, abort.weak_timeout_fired, "", 0, state, frame);
    _ = try function.call(rt, fired, undefined_value, &.{});
    try testing.expectEqual(undefined_value, try property(rt, holder, "timeout"));
    try expect_text(rt, try property(rt, try property(rt, signal, "reason"), "name"), "TimeoutError");
    try testing.expect(!try persisted(&fixture, signal));
    // The cleanup of the clear-timeout registry clears a set timeout and skips an empty one.
    const timer_holder = try abort.set_weak_abort_signal_timeout(rt, state, try abort.get_weak_ref(rt, state, signal), value_module.from_number(1000));
    try testing.expect((try property(rt, timer_holder, "timeout")) != undefined_value);
    const cleanup = u.closure(rt, abort.clear_timeout_cleanup, "", 1, state, undefined_value);
    _ = try function.call(rt, cleanup, undefined_value, &.{timer_holder});
    const empty = u.plain(rt);
    try node_shared.set_property(rt, empty, "timeout", undefined_value);
    _ = try function.call(rt, cleanup, undefined_value, &.{empty});
}

test "AbortSignal.any follows its sources and flattens composite ones" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const rt = fixture.host.rt;
    const class = fixture.get("AbortSignal");
    const empty = try method(rt, class, "any", &.{node_shared.make_array(rt)});
    try testing.expectEqual(true_value, try field(&fixture, empty, "kComposite"));
    try testing.expectEqual(undefined_value, try field(&fixture, empty, "kSourceSignals"));
    const first = try fixture.controller();
    const second = try fixture.controller();
    const sources = node_shared.make_array(rt);
    try u.push(rt, sources, try property(rt, first, "signal"));
    try u.push(rt, sources, try property(rt, second, "signal"));
    const composite = try method(rt, class, "any", &.{sources});
    try testing.expectEqual(@as(f64, 2), try abort.set_size(rt, try field(&fixture, composite, "kSourceSignals")));
    try testing.expectEqual(true_value, try field(&fixture, composite, "kFollowing"));
    // A composite of the composite holds its two sources, not the composite.
    const outer_sources = node_shared.make_array(rt);
    try u.push(rt, outer_sources, composite);
    try u.push(rt, outer_sources, try property(rt, first, "signal"));
    const outer = try method(rt, class, "any", &.{outer_sources});
    try testing.expectEqual(@as(f64, 2), try abort.set_size(rt, try field(&fixture, outer, "kSourceSignals")));
    const listener = recorder(rt);
    _ = try method(rt, composite, "addEventListener", &.{ fixture.text("abort"), listener[1] });
    try testing.expect(try persisted(&fixture, composite));
    _ = try method(rt, second, "abort", &.{fixture.text("second")});
    try testing.expectEqual(true_value, try property(rt, composite, "aborted"));
    try expect_text(rt, try property(rt, composite, "reason"), "second");
    try expect_text(rt, try property(rt, outer, "reason"), "second");
    try testing.expectEqual(@as(f64, 1), try count_of(rt, listener[0]));
    try testing.expect(!try persisted(&fixture, composite));
    // A source that has aborted aborts the result at once, with its reason.
    const now = try method(rt, class, "any", &.{sources});
    try expect_text(rt, try property(rt, now, "reason"), "second");
    // A composite source that has aborted does the same.
    const via_composite = node_shared.make_array(rt);
    try u.push(rt, via_composite, composite);
    try expect_text(rt, try property(rt, try method(rt, class, "any", &.{via_composite}), "reason"), "second");
}

test "AbortSignal.any marks a result with a timeout source and keeps the timeout source" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const rt = fixture.host.rt;
    const class = fixture.get("AbortSignal");
    const timeout = try method(rt, class, "timeout", &.{value_module.from_number(100000)});
    const sources = node_shared.make_array(rt);
    try u.push(rt, sources, timeout);
    const result = try method(rt, class, "any", &.{sources});
    try testing.expectEqual(true_value, try field(&fixture, result, "kTimeout"));
    try testing.expect(try persisted(&fixture, timeout));
    // A composite source with no sources is skipped.
    const empty = try method(rt, class, "any", &.{node_shared.make_array(rt)});
    const with_empty = node_shared.make_array(rt);
    try u.push(rt, with_empty, empty);
    const skipped = try method(rt, class, "any", &.{with_empty});
    try testing.expectEqual(@as(f64, 0), try abort.set_size(rt, try field(&fixture, skipped, "kSourceSignals")));
    try testing.expectEqual(false_value, try field(&fixture, skipped, "kTimeout"));
}

test "AbortSignal.any checks its argument with webidl's sequence and interface converters" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const rt = fixture.host.rt;
    const class = fixture.get("AbortSignal");
    try expect_error(rt, method(rt, class, "any", &.{value_module.from_number(1)}), "TypeError", "ERR_INVALID_ARG_TYPE", "signals cannot be converted to sequence.");
    const bad = node_shared.make_array(rt);
    try u.push(rt, bad, value_module.from_number(1));
    try expect_error(rt, method(rt, class, "any", &.{bad}), "TypeError", "ERR_INVALID_ARG_TYPE", "signals[0] is not of type AbortSignal.");
    const fake = node_shared.make_array(rt);
    try u.push(rt, fake, object.create_object(rt, try property(rt, class, "prototype")));
    try expect_error(rt, method(rt, class, "any", &.{fake}), "TypeError", "ERR_INVALID_ARG_TYPE", "signals[0] is not of type AbortSignal.");
}

test "the composite refresh drops a source that is gone and aborts on an aborted one" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const rt = fixture.host.rt;
    const state = fixture.state();
    const composite = try abort.new_signal(rt, state, false_value, undefined_value, false_value, true_value);
    const sources = try abort.make_set(rt);
    try abort.sput(rt, state, composite, "kSourceSignals", sources);
    // A source that has aborted, held by a WeakRef, aborts the composite with its reason.
    const plain = object.create_plain_object(rt);
    try abort.sput(rt, state, plain, "kAborted", true_value);
    try abort.sput(rt, state, plain, "kReason", fixture.text("from plain"));
    _ = try abort.set_call(rt, collections.set_add, sources, &.{try abort.make_weak_ref(rt, plain)});
    try abort.refresh_composite_signal(rt, state, composite);
    try expect_text(rt, try property(rt, composite, "reason"), "from plain");
    // Not composite, aborted, or with no sources: nothing happens.
    const plain_signal = try abort.new_signal(rt, state, false_value, undefined_value, false_value, false_value);
    try abort.refresh_composite_signal(rt, state, plain_signal);
    try abort.follow_composite_signal(rt, state, composite);
    try testing.expectEqual(false_value, try field(&fixture, composite, "kFollowing"));
}

test "the FinalizationRegistry cleanups take collected signals out of the sets" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const rt = fixture.host.rt;
    const state = fixture.state();
    const source = try property(rt, try fixture.controller(), "signal");
    const composite = try abort.new_signal(rt, state, false_value, undefined_value, false_value, true_value);
    const source_ref = try abort.get_weak_ref(rt, state, source);
    try testing.expectEqual(source_ref, try abort.get_weak_ref(rt, state, source));
    const composite_ref = try abort.get_weak_ref(rt, state, composite);
    const source_signals = try abort.make_set(rt);
    _ = try abort.set_call(rt, collections.set_add, source_signals, &.{source_ref});
    try abort.sput(rt, state, composite, "kSourceSignals", source_signals);
    const dependants = try abort.make_set(rt);
    _ = try abort.set_call(rt, collections.set_add, dependants, &.{composite_ref});
    try abort.sput(rt, state, source, "kDependantSignals", dependants);
    try abort.persist(rt, state, composite, true);
    // The dependant cleanup takes the composite out of each source's dependants.
    const dependant_cleanup = u.closure(rt, abort.dependant_signals_cleanup, "", 1, state, undefined_value);
    const dependant_held = u.plain(rt);
    try node_shared.set_property(rt, dependant_held, "sourceSignals", source_signals);
    try node_shared.set_property(rt, dependant_held, "dependantSignalRef", composite_ref);
    _ = try function.call(rt, dependant_cleanup, undefined_value, &.{dependant_held});
    try testing.expectEqual(@as(f64, 0), try abort.set_size(rt, dependants));
    // The source cleanup takes the source out of each composite's sources, and lets a
    // composite left with none go.
    _ = try abort.set_call(rt, collections.set_add, dependants, &.{composite_ref});
    const source_cleanup = u.closure(rt, abort.source_signals_cleanup, "", 1, state, undefined_value);
    const source_held = u.plain(rt);
    try node_shared.set_property(rt, source_held, "sourceSignalRef", source_ref);
    try node_shared.set_property(rt, source_held, "dependantSignals", dependants);
    _ = try function.call(rt, source_cleanup, undefined_value, &.{source_held});
    try testing.expectEqual(@as(f64, 0), try abort.set_size(rt, source_signals));
    try testing.expect(!try persisted(&fixture, composite));
}

test "the custom inspect methods show the signal's aborted state by node's depth rule" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const rt = fixture.host.rt;
    const controller = try fixture.controller();
    const signal = try property(rt, controller, "signal");
    const custom = try fixture.held("customInspectSymbol");
    const options = u.plain(rt);
    try node_shared.set_property(rt, options, "depth", value_module.from_number(2));
    const signal_inspect = try object.get_property(rt, signal, custom);
    try expect_text(rt, try function.call(rt, signal_inspect, signal, &.{ value_module.from_number(2), options }), "AbortSignal { aborted: false }");
    try testing.expectEqual(signal, try function.call(rt, signal_inspect, signal, &.{ value_module.from_number(-1), options }));
    const controller_inspect = try object.get_property(rt, controller, custom);
    try expect_text(rt, try function.call(rt, controller_inspect, controller, &.{ value_module.from_number(2), options }), "AbortController { signal: AbortSignal { aborted: false } }");
    try node_shared.set_property(rt, options, "depth", null_value);
    try expect_text(rt, try function.call(rt, controller_inspect, controller, &.{ value_module.from_number(2), options }), "AbortController { signal: AbortSignal { aborted: false } }");
}

test "aborted resolves at once for an aborted signal and on abort otherwise" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const rt = fixture.host.rt;
    const aborted = fixture.get("aborted");
    try testing.expectEqual(runtime_state.intrinsic(rt, .async_function_prototype), try object.get_prototype_of(rt, aborted));
    try testing.expect(!object.is_constructor(aborted));
    const resource = object.create_plain_object(rt);
    const done = try method(rt, fixture.get("AbortSignal"), "abort", &.{});
    const first = try function.call(rt, aborted, undefined_value, &.{ done, resource });
    try run_jobs(rt);
    try testing.expectEqual(@as(u64, object_layout.promise_state.fulfilled), state_of(first));
    const controller = try fixture.controller();
    const signal = try property(rt, controller, "signal");
    const pending = try function.call(rt, aborted, undefined_value, &.{ signal, resource });
    try run_jobs(rt);
    try testing.expectEqual(@as(u64, object_layout.promise_state.pending), state_of(pending));
    _ = try method(rt, controller, "abort", &.{});
    try run_jobs(rt);
    try testing.expectEqual(@as(u64, object_layout.promise_state.fulfilled), state_of(pending));
    const event = result_of(pending);
    try expect_text(rt, try property(rt, event, "type"), "abort");
}

test "aborted rejects a value that is no signal and a resource that is no object" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const rt = fixture.host.rt;
    const aborted = fixture.get("aborted");
    const signal = try property(rt, try fixture.controller(), "signal");
    const not_signal = try function.call(rt, aborted, undefined_value, &.{ value_module.from_number(1), object.create_plain_object(rt) });
    try run_jobs(rt);
    try testing.expectEqual(@as(u64, object_layout.promise_state.rejected), state_of(not_signal));
    try expect_text(rt, try property(rt, result_of(not_signal), "message"), "signal is not of type AbortSignal.");
    const not_object = try function.call(rt, aborted, undefined_value, &.{ signal, value_module.from_number(1) });
    try run_jobs(rt);
    try testing.expectEqual(@as(u64, object_layout.promise_state.rejected), state_of(not_object));
    try expect_text(rt, try property(rt, result_of(not_object), "message"), "The \"resource\" argument must be of type object. Received type number (1)");
    // An array or a function is a resource.
    const done = try method(rt, fixture.get("AbortSignal"), "abort", &.{});
    const with_array = try function.call(rt, aborted, undefined_value, &.{ done, node_shared.make_array(rt) });
    const with_function = try function.call(rt, aborted, undefined_value, &.{ done, aborted });
    try run_jobs(rt);
    try testing.expectEqual(@as(u64, object_layout.promise_state.fulfilled), state_of(with_array));
    try testing.expectEqual(@as(u64, object_layout.promise_state.fulfilled), state_of(with_function));
}

test "transferableAbortSignal, transferableAbortController, ClonedAbortSignal and abortSignal" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const rt = fixture.host.rt;
    const signal = try property(rt, try fixture.controller(), "signal");
    const transferable_signal = fixture.get("transferableAbortSignal");
    try testing.expectEqual(signal, try function.call(rt, transferable_signal, undefined_value, &.{signal}));
    try expect_error(rt, function.call(rt, transferable_signal, undefined_value, &.{value_module.from_number(1)}), "TypeError", "ERR_INVALID_ARG_TYPE", "The \"signal\" argument must be an instance of AbortSignal. Received type number (1)");
    try expect_error(rt, function.call(rt, transferable_signal, undefined_value, &.{null_value}), "TypeError", "ERR_INVALID_ARG_TYPE", "The \"signal\" argument must be an instance of AbortSignal. Received null");
    const controller = try function.call(rt, fixture.get("transferableAbortController"), undefined_value, &.{});
    const transferred = try property(rt, controller, "signal");
    try testing.expectEqual(false_value, try property(rt, transferred, "aborted"));
    const cloned_class = fixture.get("ClonedAbortSignal");
    const cloned = try function.call(rt, cloned_class, undefined_value, &.{});
    try testing.expectEqual(false_value, try property(rt, cloned, "aborted"));
    const constructed = try function.construct(rt, cloned_class, &.{}, cloned_class);
    try testing.expectEqual(false_value, try property(rt, constructed, "aborted"));
    _ = try function.call(rt, fixture.get("abortSignal"), undefined_value, &.{ cloned, fixture.text("told") });
    try expect_text(rt, try property(rt, cloned, "reason"), "told");
    try expect_text(rt, try property(rt, fixture.get("abortSignal"), "name"), "abortSignal");
}

test "an abort reaches the dependants that are alive and not yet aborted" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const rt = fixture.host.rt;
    const state = fixture.state();
    const source = try property(rt, try fixture.controller(), "signal");
    const live = try abort.new_signal(rt, state, false_value, undefined_value, false_value, true_value);
    const already = try abort.new_signal(rt, state, true_value, fixture.text("before"), false_value, true_value);
    const dependants = try abort.make_set(rt);
    _ = try abort.set_call(rt, collections.set_add, dependants, &.{try abort.get_weak_ref(rt, state, live)});
    _ = try abort.set_call(rt, collections.set_add, dependants, &.{try abort.get_weak_ref(rt, state, already)});
    try abort.sput(rt, state, source, "kDependantSignals", dependants);
    const listener = recorder(rt);
    _ = try method(rt, live, "addEventListener", &.{ fixture.text("abort"), listener[1] });
    try abort.abort_signal(rt, state, source, fixture.text("now"));
    try expect_text(rt, try property(rt, live, "reason"), "now");
    try expect_text(rt, try field(&fixture, already, "kReason"), "before");
    try testing.expectEqual(@as(f64, 1), try count_of(rt, listener[0]));
    // A run_abort with no abort listener dispatches nothing.
    try abort.run_abort(rt, state, try property(rt, try fixture.controller(), "signal"));
}
