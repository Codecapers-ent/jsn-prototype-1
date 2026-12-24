//
// Tests node-events.zig, the translation of node v26's lib/events.js and of
// lib/internal/events/abort_listener.js, against the real modules a runtime evaluates:
// EventEmitter's own properties and its prototype in node's order, init and shape mode,
// setMaxListeners, emit with its error paths and the listener array that emitting keeps,
// addCatch and the rejection symbol, adding, prepending, once and removing listeners with
// their events, the max-listeners warning, the listener readers, getEventListeners,
// getMaxListeners and listenerCount on emitters and EventTargets, once, on with its water
// marks, addAbortListener, EventEmitterAsyncResource and the module's helpers. Each
// expectation is what node v26 gives.
//

const std = @import("std");
const define = @import("define.zig");
const event_loop = @import("../event-loop.zig");
const function = @import("../function.zig");
const node_events = @import("node-events.zig");
const node_modules_test = @import("node-modules.test.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const property_table = @import("../property-table.zig");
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
const path = "node:events";

//
// A runtime with every native module evaluated, and shorthands over node:events.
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
    // The runtime.
    //
    fn rt(self: *Fixture) *Runtime {
        return self.host.rt;
    }

    //
    // EventEmitter, the module's default export.
    //
    fn emitter_class(self: *Fixture) Value {
        return self.modules.export_of(path, "default");
    }

    //
    // The module state, which EventEmitter holds in its first slot.
    //
    fn state(self: *Fixture) Value {
        return define.slots_of(self.emitter_class())[0];
    }

    //
    // One of the state's values, such as an internal symbol.
    //
    fn held(self: *Fixture, name: []const u8) !Value {
        return node_shared.state_get(self.rt(), self.state(), name);
    }

    //
    // new EventEmitter(options).
    //
    fn emitter(self: *Fixture, arguments: []const Value) !Value {
        const class = self.emitter_class();
        return function.construct(self.rt(), class, arguments, class);
    }

    //
    // A static of EventEmitter.
    //
    fn static(self: *Fixture, name: []const u8) !Value {
        return property(self.rt(), self.emitter_class(), name);
    }

    //
    // A string value.
    //
    fn text(self: *Fixture, bytes: []const u8) Value {
        return string.string_from_latin1(self.rt(), bytes);
    }

    //
    // Runs the tick queue and the microtasks.
    //
    fn run_ticks(self: *Fixture) !void {
        try testing.expectEqual(event_loop.Outcome.completed, event_loop.drain_microtasks(self.rt()));
    }

    //
    // Gives a promise a rejection handler, so a test can check a rejection after the
    // microtasks run, and returns the promise.
    //
    fn handled(self: *Fixture, made: Value) !Value {
        _ = try method(self.rt(), made, "catch", &.{recorder(self.rt(), undefined_value)});
        return made;
    }

    //
    // A new EventTarget.
    //
    fn event_target(self: *Fixture) !Value {
        const class = self.modules.export_of("node:internal/globals/event-target", "EventTarget");
        return function.construct(self.rt(), class, &.{}, class);
    }

    //
    // A new AbortController.
    //
    fn controller(self: *Fixture) !Value {
        const class = self.modules.export_of("node:internal/globals/abort", "AbortController");
        return function.construct(self.rt(), class, &.{}, class);
    }
};

//
// Returns property `name` of `target`.
//
fn property(rt: *Runtime, target: Value, name: []const u8) !Value {
    return node_shared.property(rt, target, name);
}

//
// Calls method `name` of `target`.
//
fn method(rt: *Runtime, target: Value, name: []const u8, arguments: []const Value) !Value {
    return node_shared.call_method(rt, target, name, arguments);
}

//
// A number value.
//
fn number(value: f64) Value {
    return value_module.from_number(value);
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
// Expects `result` to throw an error whose name, code (or none) and message are given, and
// clears the exception.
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
    }
    try expect_text(rt, try property(rt, thrown, "message"), message);
}

//
// Takes the pending exception after a call that threw, failing the test when it did not.
//
fn take_thrown(rt: *Runtime, result: anytype) !Value {
    if (result) |_| {
        return error.TestExpectedThrow;
    } else |_| {}
    const thrown = rt.pending_exception;
    rt.pending_exception = undefined_value;
    return thrown;
}

//
// The body of a recording function: pushes [this, ...arguments] onto its state's "calls"
// array and returns its state's "result".
//
fn record_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const record = node_shared.state_of(call);
    const entry = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, entry, call.this);
    for (call.arguments) |argument| {
        _ = try node_shared.array_push(rt, entry, argument);
    }
    _ = try node_shared.array_push(rt, try node_shared.state_get(rt, record, "calls"), entry);
    return node_shared.state_get(rt, record, "result");
}

//
// A recording function, which keeps its calls and returns `result`.
//
fn recorder(rt: *Runtime, result: Value) Value {
    const record = node_shared.make_state(rt);
    node_shared.state_set(rt, record, "calls", node_shared.make_array(rt));
    node_shared.state_set(rt, record, "result", result);
    return node_shared.make_plain_function(rt, record_body, "recorder", 0, record);
}

//
// How many times a recording function ran.
//
fn calls(rt: *Runtime, made: Value) !u64 {
    return node_shared.array_length(rt, try node_shared.state_get(rt, define.slots_of(made)[0], "calls"));
}

//
// Argument `index` of call `which` of a recording function; index 0 is its this.
//
fn call_argument(rt: *Runtime, made: Value, which: u64, index: u64) !Value {
    const entry = try node_shared.array_at(rt, try node_shared.state_get(rt, define.slots_of(made)[0], "calls"), which);
    return node_shared.array_at(rt, entry, index);
}

//
// The body of a function that throws its state's "error".
//
fn throw_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    return runtime_state.throw_value(rt, try node_shared.state_get(rt, node_shared.state_of(call), "error"));
}

//
// A function that throws `err`.
//
fn thrower(rt: *Runtime, err: Value) Value {
    const record = node_shared.make_state(rt);
    node_shared.state_set(rt, record, "error", err);
    return node_shared.make_plain_function(rt, throw_body, "thrower", 0, record);
}

//
// new Error(message).
//
fn make_error(rt: *Runtime, message: []const u8) !Value {
    const class = runtime_state.intrinsic(rt, .error_constructor);
    return function.construct(rt, class, &.{string.string_from_latin1(rt, message)}, class);
}

//
// Whether `target`'s own property `key` has the given attributes.
//
fn expect_attributes(rt: *Runtime, target: Value, key: Value, enumerable: bool, configurable: bool) !void {
    var descriptor: object.PropertyDescriptor = .{};
    try testing.expect(try object.get_own_property(rt, target, key, &descriptor));
    try testing.expectEqual(enumerable, descriptor.fields & object.descriptor_field.enumerable != 0);
    try testing.expectEqual(configurable, descriptor.fields & object.descriptor_field.configurable != 0);
}

//
// The getter and setter of `target`'s own accessor `name`.
//
fn accessor_of(rt: *Runtime, target: Value, name: []const u8) ![2]Value {
    var descriptor: object.PropertyDescriptor = .{};
    try testing.expect(try object.get_own_property(rt, target, define.key_of(rt, name), &descriptor));
    return .{ descriptor.getter, descriptor.setter };
}

//
// Expects a function's name and length.
//
fn expect_name_length(rt: *Runtime, made: Value, name: []const u8, length: f64) !void {
    try expect_text(rt, try property(rt, made, "name"), name);
    try testing.expectEqual(number(length), try property(rt, made, "length"));
}

//
// Expects the own keys of `target`, strings only, in order, followed by `symbols` symbols.
//
fn expect_keys(rt: *Runtime, target: Value, names: []const []const u8, symbols: u64) !void {
    const reflect = @import("proxy-reflect.zig");
    const keys = try node_shared.call_primordial(rt, reflect.reflect_own_keys, undefined_value, &.{target});
    try testing.expectEqual(@as(u64, names.len) + symbols, try node_shared.array_length(rt, keys));
    for (names, 0..) |name, index| {
        try expect_text(rt, try node_shared.array_at(rt, keys, index), name);
    }
}

test "EventEmitter's own properties and its prototype are node's, in node's order" {
    var fx: Fixture = undefined;
    try fx.init();
    defer fx.deinit();
    const rt = fx.rt();
    const class = fx.emitter_class();
    try expect_keys(rt, class, &.{
        "length",              "name",                     "prototype",         "addAbortListener",
        "once",                "on",                       "getEventListeners", "getMaxListeners",
        "listenerCount",       "EventEmitter",             "usingDomains",      "captureRejectionSymbol",
        "captureRejections",   "EventEmitterAsyncResource", "errorMonitor",     "defaultMaxListeners",
        "kMaxEventTargetListeners", "kMaxEventTargetListenersWarned", "setMaxListeners", "init",
    }, 0);
    const names = [_]struct { name: []const u8, shown: []const u8, length: f64 }{
        .{ .name = "once", .shown = "once", .length = 2 },
        .{ .name = "on", .shown = "on", .length = 2 },
        .{ .name = "getEventListeners", .shown = "getEventListeners", .length = 2 },
        .{ .name = "getMaxListeners", .shown = "getMaxListeners", .length = 1 },
        .{ .name = "listenerCount", .shown = "listenerCount", .length = 2 },
        .{ .name = "addAbortListener", .shown = "addAbortListener", .length = 2 },
        .{ .name = "setMaxListeners", .shown = "", .length = 0 },
        .{ .name = "init", .shown = "", .length = 1 },
    };
    for (names) |entry| {
        try expect_name_length(rt, try fx.static(entry.name), entry.shown, entry.length);
    }
    // once is an async function, with no prototype.
    try testing.expectEqual(undefined_value, try property(rt, try fx.static("once"), "prototype"));
    try testing.expectEqual(class, try fx.static("EventEmitter"));
    try testing.expectEqual(false_value, try fx.static("usingDomains"));
    const symbol_builtins = @import("symbol.zig");
    try testing.expectEqual(symbol_builtins.registered_symbol(rt, fx.text("nodejs.rejection")), try fx.static("captureRejectionSymbol"));
    try expect_text(rt, symbol.description_of(try fx.static("errorMonitor")), "events.errorMonitor");
    try expect_attributes(rt, class, define.key_of(rt, "kMaxEventTargetListeners"), false, false);
    const capture = try accessor_of(rt, class, "captureRejections");
    try expect_name_length(rt, capture[0], "get", 0);
    try expect_name_length(rt, capture[1], "set", 1);
    try expect_attributes(rt, class, define.key_of(rt, "captureRejections"), true, false);
    try expect_attributes(rt, class, define.key_of(rt, "EventEmitterAsyncResource"), true, true);
    const lazy = try accessor_of(rt, class, "EventEmitterAsyncResource");
    try expect_text(rt, try property(rt, lazy[0], "name"), "lazyEventEmitterAsyncResource");
    try testing.expectEqual(undefined_value, lazy[1]);
    const prototype = try property(rt, class, "prototype");
    try expect_keys(rt, prototype, &.{
        "constructor",     "_events",         "_eventsCount",        "_maxListeners",
        "setMaxListeners", "getMaxListeners", "emit",                "addListener",
        "on",              "prependListener", "once",                "prependOnceListener",
        "removeListener",  "off",             "removeAllListeners",  "listeners",
        "rawListeners",    "listenerCount",   "eventNames",
    }, 1);
    try testing.expectEqual(try property(rt, prototype, "addListener"), try property(rt, prototype, "on"));
    try testing.expectEqual(try property(rt, prototype, "removeListener"), try property(rt, prototype, "off"));
    // prototype[kCapture] is false, writable, not enumerable and not configurable.
    const k_capture = try fx.held("kCapture");
    try testing.expectEqual(false_value, try object.get_property(rt, prototype, k_capture));
    try expect_attributes(rt, prototype, k_capture, false, false);
}

test "captureRejections and defaultMaxListeners read and check their values" {
    var fx: Fixture = undefined;
    try fx.init();
    defer fx.deinit();
    const rt = fx.rt();
    const class = fx.emitter_class();
    const prototype = try property(rt, class, "prototype");
    try node_shared.set_property(rt, class, "captureRejections", true_value);
    try testing.expectEqual(true_value, try object.get_property(rt, prototype, try fx.held("kCapture")));
    try testing.expectEqual(true_value, try fx.static("captureRejections"));
    try node_shared.set_property(rt, class, "captureRejections", false_value);
    try expect_error(rt, node_shared.set_property(rt, class, "captureRejections", fx.text("yes")), "TypeError", "ERR_INVALID_ARG_TYPE", "The \"EventEmitter.captureRejections\" property must be of type boolean. Received type string ('yes')");
    try testing.expectEqual(number(10), try fx.static("defaultMaxListeners"));
    try node_shared.set_property(rt, class, "defaultMaxListeners", number(4));
    try testing.expectEqual(number(4), try fx.static("defaultMaxListeners"));
    // The ESM named export keeps its value until syncBuiltinESMExports.
    try testing.expectEqual(number(10), fx.modules.export_of(path, "defaultMaxListeners"));
    try expect_error(rt, node_shared.set_property(rt, class, "defaultMaxListeners", number(-1)), "RangeError", "ERR_OUT_OF_RANGE", "The value of \"defaultMaxListeners\" is out of range. It must be >= 0. Received -1");
    // EventEmitter.setMaxListeners with no targets sets the default, and n defaults to it.
    _ = try function.call(rt, try fx.static("setMaxListeners"), undefined_value, &.{number(7)});
    try testing.expectEqual(number(7), try fx.static("defaultMaxListeners"));
    _ = try function.call(rt, try fx.static("setMaxListeners"), undefined_value, &.{});
    try testing.expectEqual(number(7), try fx.static("defaultMaxListeners"));
}

test "init sets an emitter up and marks shape mode for an emitter that has events" {
    var fx: Fixture = undefined;
    try fx.init();
    defer fx.deinit();
    const rt = fx.rt();
    const made = try fx.emitter(&.{});
    const events = try property(rt, made, "_events");
    try testing.expectEqual(null_value, try object.get_prototype_of(rt, events));
    try testing.expectEqual(number(0), try property(rt, made, "_eventsCount"));
    try testing.expectEqual(false_value, try object.get_property(rt, made, try fx.held("kShapeMode")));
    try testing.expectEqual(false_value, try object.get_property(rt, made, try fx.held("kCapture")));
    // A second init keeps _events and turns shape mode on; _maxListeners ||= undefined.
    try node_shared.set_property(rt, made, "_maxListeners", number(0));
    _ = try function.call(rt, try fx.static("init"), made, &.{});
    try testing.expectEqual(events, try property(rt, made, "_events"));
    try testing.expectEqual(true_value, try object.get_property(rt, made, try fx.held("kShapeMode")));
    try testing.expectEqual(undefined_value, try property(rt, made, "_maxListeners"));
    // Calling EventEmitter on an object sets it up too.
    const plain = object.create_plain_object(rt);
    _ = try function.call(rt, fx.emitter_class(), plain, &.{});
    try testing.expectEqual(number(0), try property(rt, plain, "_eventsCount"));
    // captureRejections from the options.
    const options = object.create_plain_object(rt);
    try node_shared.set_property(rt, options, "captureRejections", true_value);
    const capturing = try fx.emitter(&.{options});
    try testing.expectEqual(true_value, try object.get_property(rt, capturing, try fx.held("kCapture")));
    try node_shared.set_property(rt, options, "captureRejections", number(1));
    try expect_error(rt, fx.emitter(&.{options}), "TypeError", "ERR_INVALID_ARG_TYPE", "The \"options.captureRejections\" property must be of type boolean. Received type number (1)");
}

test "emit runs the listeners and gives the unhandled error paths node's errors" {
    var fx: Fixture = undefined;
    try fx.init();
    defer fx.deinit();
    const rt = fx.rt();
    const made = try fx.emitter(&.{});
    try testing.expectEqual(false_value, try method(rt, made, "emit", &.{fx.text("none")}));
    const first = recorder(rt, undefined_value);
    const second = recorder(rt, undefined_value);
    _ = try method(rt, made, "on", &.{ fx.text("x"), first });
    try testing.expectEqual(true_value, try method(rt, made, "emit", &.{ fx.text("x"), number(1), number(2) }));
    try testing.expectEqual(made, try call_argument(rt, first, 0, 0));
    try testing.expectEqual(number(2), try call_argument(rt, first, 0, 2));
    _ = try method(rt, made, "on", &.{ fx.text("x"), second });
    _ = try method(rt, made, "emit", &.{fx.text("x")});
    try testing.expectEqual(@as(u64, 2), try calls(rt, first));
    try testing.expectEqual(@as(u64, 1), try calls(rt, second));
    // An Error is thrown as itself, given a [kEnhanceStackBeforeInspector] function.
    const monitor = recorder(rt, undefined_value);
    _ = try method(rt, made, "on", &.{ try fx.static("errorMonitor"), monitor });
    const err = try make_error(rt, "boom");
    const thrown = try take_thrown(rt, method(rt, made, "emit", &.{ fx.text("error"), err }));
    try testing.expectEqual(err, thrown);
    try testing.expectEqual(@as(u64, 1), try calls(rt, monitor));
    const enhance = try object.get_property(rt, err, try fx.held("kEnhanceStackBeforeInspector"));
    const enhanced = try function.call(rt, enhance, undefined_value, &.{});
    try testing.expect(value_module.is_string(enhanced));
    try testing.expectEqual(true_value, try method(rt, enhanced, "includes", &.{fx.text("\nEmitted 'error' event at:\n")}));
    // Anything else goes in an ERR_UNHANDLED_ERROR with it as the context.
    const unhandled = try take_thrown(rt, method(rt, made, "emit", &.{ fx.text("error"), fx.text("oops") }));
    try expect_text(rt, try property(rt, unhandled, "code"), "ERR_UNHANDLED_ERROR");
    try expect_text(rt, try property(rt, unhandled, "message"), "Unhandled error. ('oops')");
    try expect_text(rt, try property(rt, unhandled, "context"), "oops");
    // Without _events, an error event with no argument still throws.
    const bare = object.create_plain_object(rt);
    const bare_thrown = try take_thrown(rt, function.call(rt, try property(rt, try property(rt, fx.emitter_class(), "prototype"), "emit"), bare, &.{fx.text("error")}));
    try expect_text(rt, try property(rt, bare_thrown, "message"), "Unhandled error. (undefined)");
    try testing.expectEqual(false_value, try function.call(rt, try property(rt, try property(rt, fx.emitter_class(), "prototype"), "emit"), bare, &.{fx.text("x")}));
    // A throwing listener in an array lowers kEmitting again in the finally.
    const failing = thrower(rt, fx.text("fail"));
    _ = try method(rt, made, "on", &.{ fx.text("y"), failing });
    _ = try method(rt, made, "on", &.{ fx.text("y"), first });
    try expect_text(rt, try take_thrown(rt, method(rt, made, "emit", &.{fx.text("y")})), "fail");
    const list = try property(rt, try property(rt, made, "_events"), "y");
    try testing.expectEqual(number(0), try object.get_property(rt, list, try fx.held("kEmitting")));
}

//
// The state of a listener that adds a listener to its emitter while the emit runs.
//
fn adding_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const held = node_shared.state_of(call);
    _ = try node_shared.call_method(rt, call.this, "on", &.{ try node_shared.state_get(rt, held, "type"), try node_shared.state_get(rt, held, "added") });
    _ = try node_shared.call_method(rt, call.this, "removeListener", &.{ try node_shared.state_get(rt, held, "type"), try node_shared.state_get(rt, held, "removed") });
    return undefined_value;
}

test "a listener array being emitted is copied before a listener goes on or off it" {
    var fx: Fixture = undefined;
    try fx.init();
    defer fx.deinit();
    const rt = fx.rt();
    const made = try fx.emitter(&.{});
    const later = recorder(rt, undefined_value);
    const added = recorder(rt, undefined_value);
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "type", fx.text("x"));
    node_shared.state_set(rt, held, "added", added);
    node_shared.state_set(rt, held, "removed", later);
    const adding = node_shared.make_plain_function(rt, adding_body, "adding", 0, held);
    _ = try method(rt, made, "on", &.{ fx.text("x"), adding });
    _ = try method(rt, made, "on", &.{ fx.text("x"), later });
    const before = try property(rt, try property(rt, made, "_events"), "x");
    try node_shared.set_property(rt, before, "warned", true_value);
    _ = try method(rt, made, "emit", &.{fx.text("x")});
    // The emit in progress kept its listeners: later ran, added did not.
    try testing.expectEqual(@as(u64, 1), try calls(rt, later));
    try testing.expectEqual(@as(u64, 0), try calls(rt, added));
    const after = try property(rt, try property(rt, made, "_events"), "x");
    try testing.expect(after != before);
    try testing.expectEqual(true_value, try property(rt, after, "warned"));
    try testing.expectEqual(number(2), try property(rt, after, "length"));
    try testing.expectEqual(number(0), try object.get_property(rt, after, try fx.held("kEmitting")));
}

test "a rejected listener result reaches the error event or the rejection symbol" {
    var fx: Fixture = undefined;
    try fx.init();
    defer fx.deinit();
    const rt = fx.rt();
    const options = object.create_plain_object(rt);
    try node_shared.set_property(rt, options, "captureRejections", true_value);
    const made = try fx.emitter(&.{options});
    const handled = recorder(rt, undefined_value);
    _ = try method(rt, made, "on", &.{ fx.text("error"), handled });
    const promise_builtins = @import("promise.zig");
    const promise_class = runtime_state.intrinsic(rt, .promise_constructor);
    const rejected = try node_shared.call_primordial(rt, promise_builtins.promise_reject, promise_class, &.{fx.text("bad")});
    const listener = recorder(rt, rejected);
    _ = try method(rt, made, "on", &.{ fx.text("go"), listener });
    _ = try method(rt, made, "emit", &.{fx.text("go")});
    try testing.expectEqual(@as(u64, 0), try calls(rt, handled));
    try fx.run_ticks();
    try testing.expectEqual(@as(u64, 1), try calls(rt, handled));
    try expect_text(rt, try call_argument(rt, handled, 0, 1), "bad");
    // kCapture is back on after the error event.
    try testing.expectEqual(true_value, try object.get_property(rt, made, try fx.held("kCapture")));
    // A [kRejection] method gets the error, the type and the arguments instead.
    const rejection = recorder(rt, undefined_value);
    try object.set_property(rt, made, try fx.static("captureRejectionSymbol"), rejection);
    _ = try method(rt, made, "emit", &.{ fx.text("go"), number(7) });
    try fx.run_ticks();
    try testing.expectEqual(@as(u64, 1), try calls(rt, rejection));
    try expect_text(rt, try call_argument(rt, rejection, 0, 2), "go");
    try testing.expectEqual(number(7), try call_argument(rt, rejection, 0, 3));
    // A result whose then throws emits 'error' with what it threw, at once.
    const bad_then = object.create_plain_object(rt);
    const getter_error = fx.text("then threw");
    object.define_accessor_with_attributes(rt, bad_then, define.key_of(rt, "then"), thrower(rt, getter_error), undefined_value, property_table.attribute.configurable);
    node_shared.state_set(rt, define.slots_of(listener)[0], "result", bad_then);
    _ = try method(rt, made, "emit", &.{fx.text("go")});
    try testing.expectEqual(@as(u64, 2), try calls(rt, handled));
    try testing.expectEqual(getter_error, try call_argument(rt, handled, 1, 1));
    // emitUnhandledRejectionOrErr puts kCapture back when the error event throws.
    const fresh = try fx.emitter(&.{});
    try object.set_property(rt, fresh, try fx.held("kCapture"), true_value);
    const unhandled = try take_thrown(rt, node_events.emit_unhandled_rejection_or_err(rt, fx.state(), fresh, fx.text("x"), fx.text("t"), node_shared.make_array(rt)));
    try expect_text(rt, try property(rt, unhandled, "code"), "ERR_UNHANDLED_ERROR");
    try testing.expectEqual(true_value, try object.get_property(rt, fresh, try fx.held("kCapture")));
}

test "adding, prepending and once listeners, with newListener and the max listeners warning" {
    var fx: Fixture = undefined;
    try fx.init();
    defer fx.deinit();
    const rt = fx.rt();
    const made = try fx.emitter(&.{});
    const announced = recorder(rt, undefined_value);
    _ = try method(rt, made, "on", &.{ fx.text("newListener"), announced });
    const a = recorder(rt, undefined_value);
    const b = recorder(rt, undefined_value);
    const c = recorder(rt, undefined_value);
    try testing.expectEqual(made, try method(rt, made, "addListener", &.{ fx.text("x"), a }));
    try testing.expectEqual(made, try method(rt, made, "prependListener", &.{ fx.text("x"), b }));
    try testing.expectEqual(made, try method(rt, made, "prependOnceListener", &.{ fx.text("x"), c }));
    // newListener was told of each, the once listener by itself, not its wrapper.
    try testing.expectEqual(@as(u64, 3), try calls(rt, announced));
    try testing.expectEqual(c, try call_argument(rt, announced, 2, 2));
    const raw = try method(rt, made, "rawListeners", &.{fx.text("x")});
    const wrapper = try node_shared.array_at(rt, raw, 0);
    try expect_name_length(rt, wrapper, "wrapper", 0);
    try testing.expectEqual(c, try property(rt, wrapper, "listener"));
    try testing.expectEqual(b, try node_shared.array_at(rt, raw, 1));
    const shown = try method(rt, made, "listeners", &.{fx.text("x")});
    try testing.expectEqual(c, try node_shared.array_at(rt, shown, 0));
    _ = try method(rt, made, "emit", &.{fx.text("x")});
    _ = try method(rt, made, "emit", &.{fx.text("x")});
    try testing.expectEqual(@as(u64, 1), try calls(rt, c));
    try testing.expectEqual(@as(u64, 2), try calls(rt, a));
    // Calling a fired wrapper again does nothing.
    try testing.expectEqual(undefined_value, try function.call(rt, wrapper, made, &.{}));
    try testing.expectEqual(@as(u64, 1), try calls(rt, c));
    _ = try method(rt, made, "once", &.{ fx.text("y"), c });
    _ = try method(rt, made, "emit", &.{fx.text("y")});
    try testing.expectEqual(@as(u64, 2), try calls(rt, c));
    try expect_error(rt, method(rt, made, "on", &.{ fx.text("x"), number(1) }), "TypeError", "ERR_INVALID_ARG_TYPE", "The \"listener\" argument must be of type function. Received type number (1)");
    try expect_error(rt, method(rt, made, "once", &.{ fx.text("x"), number(1) }), "TypeError", "ERR_INVALID_ARG_TYPE", "The \"listener\" argument must be of type function. Received type number (1)");
    try expect_error(rt, method(rt, made, "prependOnceListener", &.{ fx.text("x"), number(1) }), "TypeError", "ERR_INVALID_ARG_TYPE", "The \"listener\" argument must be of type function. Received type number (1)");
    // Past the maximum, the array is marked warned and process.emitWarning gets the warning.
    try testing.expectEqual(made, try method(rt, made, "setMaxListeners", &.{number(1)}));
    try testing.expectEqual(number(1), try method(rt, made, "getMaxListeners", &.{}));
    const process = try node_shared.read_global(rt, "process");
    const warnings = recorder(rt, undefined_value);
    try node_shared.set_property(rt, process, "emitWarning", warnings);
    _ = try method(rt, made, "on", &.{ fx.text("x"), c });
    try testing.expectEqual(@as(u64, 1), try calls(rt, warnings));
    const warning = try call_argument(rt, warnings, 0, 1);
    try expect_text(rt, try property(rt, warning, "name"), "MaxListenersExceededWarning");
    try testing.expectEqual(made, try property(rt, warning, "emitter"));
    try testing.expectEqual(number(3), try property(rt, warning, "count"));
    const list = try property(rt, try property(rt, made, "_events"), "x");
    try testing.expectEqual(true_value, try property(rt, list, "warned"));
    _ = try method(rt, made, "on", &.{ fx.text("x"), c });
    try testing.expectEqual(@as(u64, 1), try calls(rt, warnings));
    // A symbol type is shown by String(type).
    const tick = symbol.create_symbol(rt, fx.text("tick"));
    _ = try method(rt, made, "on", &.{ tick, a });
    _ = try method(rt, made, "on", &.{ tick, b });
    const symbol_warning = try call_argument(rt, warnings, 1, 1);
    try expect_text(rt, try property(rt, symbol_warning, "message"), "Possible EventEmitter memory leak detected. 2 Symbol(tick) listeners added to [EventEmitter]. MaxListeners is 1. Use emitter.setMaxListeners() to increase limit");
    try expect_error(rt, method(rt, made, "setMaxListeners", &.{number(-1)}), "RangeError", "ERR_OUT_OF_RANGE", "The value of \"setMaxListeners\" is out of range. It must be >= 0. Received -1");
    // The default comes from EventEmitter.defaultMaxListeners.
    const other = try fx.emitter(&.{});
    try testing.expectEqual(number(10), try method(rt, other, "getMaxListeners", &.{}));
}

test "removeListener and removeAllListeners take listeners off and say so" {
    var fx: Fixture = undefined;
    try fx.init();
    defer fx.deinit();
    const rt = fx.rt();
    const made = try fx.emitter(&.{});
    const removed = recorder(rt, undefined_value);
    const a = recorder(rt, undefined_value);
    const b = recorder(rt, undefined_value);
    const c = recorder(rt, undefined_value);
    // Nothing to remove.
    try testing.expectEqual(made, try method(rt, made, "removeListener", &.{ fx.text("x"), a }));
    _ = try method(rt, made, "on", &.{ fx.text("removeListener"), removed });
    try testing.expectEqual(made, try method(rt, made, "off", &.{ fx.text("x"), a }));
    // A lone listener goes, and the key with it.
    _ = try method(rt, made, "on", &.{ fx.text("x"), a });
    _ = try method(rt, made, "off", &.{ fx.text("x"), a });
    try testing.expectEqual(@as(u64, 1), try calls(rt, removed));
    try testing.expectEqual(a, try call_argument(rt, removed, 0, 2));
    try testing.expectEqual(undefined_value, try property(rt, try property(rt, made, "_events"), "x"));
    // In an array the last matching entry goes; one left becomes the value itself.
    _ = try method(rt, made, "on", &.{ fx.text("x"), a });
    _ = try method(rt, made, "on", &.{ fx.text("x"), b });
    _ = try method(rt, made, "on", &.{ fx.text("x"), c });
    _ = try method(rt, made, "on", &.{ fx.text("x"), b });
    _ = try method(rt, made, "off", &.{ fx.text("x"), b });
    try testing.expectEqual(number(3), try method(rt, made, "listenerCount", &.{fx.text("x")}));
    try testing.expectEqual(number(1), try method(rt, made, "listenerCount", &.{ fx.text("x"), b }));
    _ = try method(rt, made, "off", &.{ fx.text("x"), a });
    try testing.expectEqual(number(2), try method(rt, made, "listenerCount", &.{fx.text("x")}));
}

test "removeListener in an array and removeAllListeners in every form" {
    var fx: Fixture = undefined;
    try fx.init();
    defer fx.deinit();
    const rt = fx.rt();
    const made = try fx.emitter(&.{});
    const a = recorder(rt, undefined_value);
    const b = recorder(rt, undefined_value);
    const c = recorder(rt, undefined_value);
    _ = try method(rt, made, "on", &.{ fx.text("x"), a });
    _ = try method(rt, made, "on", &.{ fx.text("x"), b });
    _ = try method(rt, made, "on", &.{ fx.text("x"), c });
    // Not there: nothing changes.
    _ = try method(rt, made, "off", &.{ fx.text("x"), recorder(rt, undefined_value) });
    try testing.expectEqual(number(3), try method(rt, made, "listenerCount", &.{fx.text("x")}));
    // The first entry shifts off, a middle one splices out.
    _ = try method(rt, made, "off", &.{ fx.text("x"), a });
    _ = try method(rt, made, "on", &.{ fx.text("x"), a });
    _ = try method(rt, made, "off", &.{ fx.text("x"), c });
    const raw = try method(rt, made, "rawListeners", &.{fx.text("x")});
    try testing.expectEqual(b, try node_shared.array_at(rt, raw, 0));
    try testing.expectEqual(a, try node_shared.array_at(rt, raw, 1));
    _ = try method(rt, made, "off", &.{ fx.text("x"), b });
    try testing.expectEqual(a, try property(rt, try property(rt, made, "_events"), "x"));
    try expect_error(rt, method(rt, made, "off", &.{ fx.text("x"), number(0) }), "TypeError", "ERR_INVALID_ARG_TYPE", "The \"listener\" argument must be of type function. Received type number (0)");
    // removeAllListeners(type) with no removeListener listener, then with no argument.
    _ = try method(rt, made, "on", &.{ fx.text("y"), b });
    try testing.expectEqual(made, try method(rt, made, "removeAllListeners", &.{fx.text("x")}));
    try testing.expectEqual(number(1), try property(rt, made, "_eventsCount"));
    try testing.expectEqual(made, try method(rt, made, "removeAllListeners", &.{fx.text("y")}));
    try testing.expectEqual(number(0), try property(rt, made, "_eventsCount"));
    _ = try method(rt, made, "on", &.{ fx.text("x"), a });
    _ = try method(rt, made, "removeAllListeners", &.{});
    try testing.expectEqual(number(0), try property(rt, made, "_eventsCount"));
    const empty = try method(rt, made, "eventNames", &.{});
    try testing.expectEqual(@as(u64, 0), try node_shared.array_length(rt, empty));
    // With a removeListener listener, each goes through removeListener, last first.
    const removed = recorder(rt, undefined_value);
    _ = try method(rt, made, "on", &.{ fx.text("removeListener"), removed });
    _ = try method(rt, made, "on", &.{ fx.text("x"), a });
    _ = try method(rt, made, "on", &.{ fx.text("x"), b });
    _ = try method(rt, made, "on", &.{ fx.text("z"), c });
    _ = try method(rt, made, "removeAllListeners", &.{fx.text("x")});
    try testing.expectEqual(@as(u64, 2), try calls(rt, removed));
    try testing.expectEqual(b, try call_argument(rt, removed, 0, 2));
    _ = try method(rt, made, "removeAllListeners", &.{fx.text("z")});
    try testing.expectEqual(@as(u64, 3), try calls(rt, removed));
    _ = try method(rt, made, "on", &.{ fx.text("z"), c });
    _ = try method(rt, made, "removeAllListeners", &.{});
    // z is told; removeListener itself goes last, once _events is empty, so no one hears of it.
    try testing.expectEqual(@as(u64, 4), try calls(rt, removed));
    try testing.expectEqual(number(0), try property(rt, made, "_eventsCount"));
    _ = try method(rt, made, "removeAllListeners", &.{fx.text("none")});
    // Without _events, nothing happens.
    const bare = object.create_plain_object(rt);
    const prototype = try property(rt, fx.emitter_class(), "prototype");
    try testing.expectEqual(bare, try function.call(rt, try property(rt, prototype, "removeAllListeners"), bare, &.{}));
}

test "shape mode keeps the key and still emits removeListener" {
    var fx: Fixture = undefined;
    try fx.init();
    defer fx.deinit();
    const rt = fx.rt();
    const made = try fx.emitter(&.{});
    _ = try function.call(rt, try fx.static("init"), made, &.{});
    const removed = recorder(rt, undefined_value);
    const a = recorder(rt, undefined_value);
    _ = try method(rt, made, "on", &.{ fx.text("removeListener"), removed });
    _ = try method(rt, made, "on", &.{ fx.text("x"), a });
    _ = try method(rt, made, "off", &.{ fx.text("x"), a });
    try testing.expectEqual(@as(u64, 1), try calls(rt, removed));
    const events = try property(rt, made, "_events");
    var descriptor: object.PropertyDescriptor = .{};
    try testing.expect(try object.get_own_property(rt, events, define.key_of(rt, "x"), &descriptor));
    // eventNames leaves out the undefined key.
    const names = try method(rt, made, "eventNames", &.{});
    try testing.expectEqual(@as(u64, 1), try node_shared.array_length(rt, names));
}

test "the listener readers, arrayClone and unwrapListeners" {
    var fx: Fixture = undefined;
    try fx.init();
    defer fx.deinit();
    const rt = fx.rt();
    const made = try fx.emitter(&.{});
    try testing.expectEqual(@as(u64, 0), try node_shared.array_length(rt, try method(rt, made, "listeners", &.{fx.text("x")})));
    const a = recorder(rt, undefined_value);
    _ = try method(rt, made, "once", &.{ fx.text("x"), a });
    try testing.expectEqual(a, try node_shared.array_at(rt, try method(rt, made, "listeners", &.{fx.text("x")}), 0));
    try testing.expect(a != try node_shared.array_at(rt, try method(rt, made, "rawListeners", &.{fx.text("x")}), 0));
    try testing.expectEqual(number(1), try method(rt, made, "listenerCount", &.{fx.text("x")}));
    try testing.expectEqual(number(1), try method(rt, made, "listenerCount", &.{ fx.text("x"), a }));
    try testing.expectEqual(number(0), try method(rt, made, "listenerCount", &.{ fx.text("x"), made }));
    try testing.expectEqual(number(0), try method(rt, made, "listenerCount", &.{fx.text("y")}));
    // Seven entries go through ArrayPrototypeSlice, fewer are written out.
    var index: usize = 0;
    while (index < 6) : (index += 1) {
        _ = try method(rt, made, "on", &.{ fx.text("x"), a });
    }
    const raw = try method(rt, made, "rawListeners", &.{fx.text("x")});
    try testing.expectEqual(@as(u64, 7), try node_shared.array_length(rt, raw));
    const unwrapped = try method(rt, made, "listeners", &.{fx.text("x")});
    try testing.expectEqual(a, try node_shared.array_at(rt, unwrapped, 0));
    try testing.expectEqual(number(7), try method(rt, made, "listenerCount", &.{ fx.text("x"), a }));
    const pair = try node_events.array_of(rt, &.{ number(1), number(2) });
    const cloned = try node_events.array_clone(rt, pair);
    try testing.expect(cloned != pair);
    try testing.expectEqual(number(2), try node_shared.array_at(rt, cloned, 1));
    const one = try node_events.array_of(rt, &.{number(1)});
    try testing.expectEqual(@as(u64, 1), try node_shared.array_length(rt, try node_events.array_clone(rt, one)));
}

test "getEventListeners, getMaxListeners, listenerCount and setMaxListeners on targets" {
    var fx: Fixture = undefined;
    try fx.init();
    defer fx.deinit();
    const rt = fx.rt();
    const made = try fx.emitter(&.{});
    const a = recorder(rt, undefined_value);
    _ = try method(rt, made, "on", &.{ fx.text("x"), a });
    const get_listeners = try fx.static("getEventListeners");
    const count = try fx.static("listenerCount");
    const get_max = try fx.static("getMaxListeners");
    const set_max = try fx.static("setMaxListeners");
    try testing.expectEqual(a, try node_shared.array_at(rt, try function.call(rt, get_listeners, undefined_value, &.{ made, fx.text("x") }), 0));
    try testing.expectEqual(number(1), try function.call(rt, count, undefined_value, &.{ made, fx.text("x") }));
    try testing.expectEqual(number(10), try function.call(rt, get_max, undefined_value, &.{made}));
    const target = try fx.event_target();
    _ = try method(rt, target, "addEventListener", &.{ fx.text("x"), a });
    const options = object.create_plain_object(rt);
    try node_shared.set_property(rt, options, "once", true_value);
    _ = try method(rt, target, "addEventListener", &.{ fx.text("x"), recorder(rt, undefined_value), options });
    try testing.expectEqual(@as(u64, 2), try node_shared.array_length(rt, try function.call(rt, get_listeners, undefined_value, &.{ target, fx.text("x") })));
    try testing.expectEqual(@as(u64, 0), try node_shared.array_length(rt, try function.call(rt, get_listeners, undefined_value, &.{ target, fx.text("y") })));
    try testing.expectEqual(number(2), try function.call(rt, count, undefined_value, &.{ target, fx.text("x") }));
    try testing.expectEqual(number(0), try function.call(rt, count, undefined_value, &.{ target, fx.text("y") }));
    _ = try function.call(rt, set_max, undefined_value, &.{ number(3), target, made });
    try testing.expectEqual(number(3), try function.call(rt, get_max, undefined_value, &.{target}));
    try testing.expectEqual(number(3), try method(rt, made, "getMaxListeners", &.{}));
    const message = "The \"emitter\" argument must be an instance of EventEmitter or EventTarget. Received type number (1)";
    try expect_error(rt, function.call(rt, get_listeners, undefined_value, &.{ number(1), fx.text("x") }), "TypeError", "ERR_INVALID_ARG_TYPE", message);
    try expect_error(rt, function.call(rt, count, undefined_value, &.{ number(1), fx.text("x") }), "TypeError", "ERR_INVALID_ARG_TYPE", message);
    try expect_error(rt, function.call(rt, get_max, undefined_value, &.{number(1)}), "TypeError", "ERR_INVALID_ARG_TYPE", message);
    try expect_error(rt, function.call(rt, set_max, undefined_value, &.{ number(1), number(1) }), "TypeError", "ERR_INVALID_ARG_TYPE", "The \"eventTargets\" argument must be an instance of EventEmitter or EventTarget. Received type number (1)");
}

//
// The value a settled promise holds, failing the test when it is pending.
//
fn settled(made: Value) !Value {
    const object_layout = @import("../object-layout.zig");
    try testing.expect(promise.promise_of(made).state != object_layout.promise_state.pending);
    return promise.promise_of(made).result;
}

//
// Whether a promise rejected.
//
fn is_rejected(made: Value) bool {
    const object_layout = @import("../object-layout.zig");
    return promise.promise_of(made).state == object_layout.promise_state.rejected;
}

test "once resolves with the arguments, rejects with an error event and with an abort" {
    var fx: Fixture = undefined;
    try fx.init();
    defer fx.deinit();
    const rt = fx.rt();
    const once = try fx.static("once");
    const made = try fx.emitter(&.{});
    const pair = try function.call(rt, once, undefined_value, &.{ made, fx.text("y") });
    _ = try method(rt, made, "emit", &.{ fx.text("y"), number(1), number(2) });
    try fx.run_ticks();
    const values = try settled(pair);
    try testing.expectEqual(number(2), try node_shared.array_at(rt, values, 1));
    try testing.expectEqual(number(0), try method(rt, made, "listenerCount", &.{fx.text("error")}));
    const errored = try fx.handled(try function.call(rt, once, undefined_value, &.{ made, fx.text("y") }));
    const err = try make_error(rt, "once failed");
    _ = try method(rt, made, "emit", &.{ fx.text("error"), err });
    try fx.run_ticks();
    try testing.expect(is_rejected(errored));
    try testing.expectEqual(err, try settled(errored));
    try testing.expectEqual(number(0), try method(rt, made, "listenerCount", &.{fx.text("y")}));
    // An abort takes both listeners off and rejects with an AbortError whose cause is the reason.
    const controller = try fx.controller();
    const signal = try property(rt, controller, "signal");
    const options = object.create_plain_object(rt);
    try node_shared.set_property(rt, options, "signal", signal);
    const aborting = try fx.handled(try function.call(rt, once, undefined_value, &.{ made, fx.text("x"), options }));
    _ = try method(rt, controller, "abort", &.{fx.text("stop")});
    try fx.run_ticks();
    try testing.expect(is_rejected(aborting));
    const abort_error = try settled(aborting);
    try expect_text(rt, try property(rt, abort_error, "name"), "AbortError");
    try expect_text(rt, try property(rt, abort_error, "cause"), "stop");
    try testing.expectEqual(number(0), try method(rt, made, "listenerCount", &.{fx.text("x")}));
    try testing.expectEqual(number(0), try method(rt, made, "listenerCount", &.{fx.text("error")}));
    // A signal that has aborted rejects at once; bad options reject.
    const early = try fx.handled(try function.call(rt, once, undefined_value, &.{ made, fx.text("x"), options }));
    try testing.expect(is_rejected(early));
    const bad = try fx.handled(try function.call(rt, once, undefined_value, &.{ made, fx.text("x"), number(1) }));
    try testing.expect(is_rejected(bad));
    try expect_text(rt, try property(rt, try settled(bad), "code"), "ERR_INVALID_ARG_TYPE");
    // On an EventTarget the listener goes through addEventListener and gets the event.
    const target = try fx.event_target();
    const event_class = fx.modules.export_of("node:internal/globals/event-target", "Event");
    const from_target = try function.call(rt, once, undefined_value, &.{ target, fx.text("ping") });
    const event = try function.construct(rt, event_class, &.{fx.text("ping")}, event_class);
    _ = try method(rt, target, "dispatchEvent", &.{event});
    try fx.run_ticks();
    try testing.expectEqual(event, try node_shared.array_at(rt, try settled(from_target), 0));
    // Neither: ERR_INVALID_ARG_TYPE from eventTargetAgnosticAddListener.
    const neither = try fx.handled(try function.call(rt, once, undefined_value, &.{ object.create_plain_object(rt), fx.text("x") }));
    // once's own promise follows the Promise its body returned, a few jobs later.
    try fx.run_ticks();
    try testing.expect(is_rejected(neither));
    try expect_text(rt, try property(rt, try settled(neither), "message"), "The \"emitter\" argument must be an instance of EventEmitter. Received an instance of Object");
}

test "on gives an async iterator with water marks, close events, errors, throw and return" {
    var fx: Fixture = undefined;
    try fx.init();
    defer fx.deinit();
    const rt = fx.rt();
    const on = try fx.static("on");
    const made = try fx.emitter(&.{});
    const pause = recorder(rt, undefined_value);
    const resume_ = recorder(rt, undefined_value);
    try node_shared.set_property(rt, made, "pause", pause);
    try node_shared.set_property(rt, made, "resume", resume_);
    const options = object.create_plain_object(rt);
    try node_shared.set_property(rt, options, "highWaterMark", number(2));
    try node_shared.set_property(rt, options, "lowWaterMark", number(2));
    try node_shared.set_property(rt, options, "close", try node_events.text_array(rt, &.{"end"}));
    const iterator = try function.call(rt, on, undefined_value, &.{ made, fx.text("data"), options });
    try expect_keys(rt, iterator, &.{ "next", "return", "throw" }, 2);
    try testing.expectEqual(runtime_state.intrinsic(rt, .async_iterator_prototype), try object.get_prototype_of(rt, iterator));
    const self_method = try object.get_property(rt, iterator, runtime_state.well_known_symbol(rt, .async_iterator));
    try testing.expectEqual(iterator, try function.call(rt, self_method, iterator, &.{}));
    const marks = try object.get_property(rt, iterator, try fx.held("kWatermarkData"));
    try expect_keys(rt, marks, &.{ "size", "low", "high", "isPaused" }, 0);
    _ = try method(rt, made, "emit", &.{ fx.text("data"), number(1) });
    _ = try method(rt, made, "emit", &.{ fx.text("data"), number(2), fx.text("two") });
    _ = try method(rt, made, "emit", &.{ fx.text("data"), number(3) });
    try testing.expectEqual(number(3), try property(rt, marks, "size"));
    try testing.expectEqual(number(2), try property(rt, marks, "high"));
    try testing.expectEqual(number(2), try property(rt, marks, "low"));
    try testing.expectEqual(true_value, try property(rt, marks, "isPaused"));
    try testing.expectEqual(@as(u64, 1), try calls(rt, pause));
    const first = try settled(try method(rt, iterator, "next", &.{}));
    try testing.expectEqual(number(1), try node_shared.array_at(rt, try property(rt, first, "value"), 0));
    _ = try method(rt, iterator, "next", &.{});
    try testing.expectEqual(@as(u64, 1), try calls(rt, resume_));
    try testing.expectEqual(false_value, try property(rt, marks, "isPaused"));
    _ = try method(rt, iterator, "next", &.{});
    // A waiting next is resolved by the next event.
    const waiting = try method(rt, iterator, "next", &.{});
    _ = try method(rt, made, "emit", &.{ fx.text("data"), number(4) });
    try fx.run_ticks();
    try testing.expectEqual(number(4), try node_shared.array_at(rt, try property(rt, try settled(waiting), "value"), 0));
    // The close event finishes it and takes every listener off.
    const pending = try method(rt, iterator, "next", &.{});
    _ = try method(rt, made, "emit", &.{fx.text("end")});
    try fx.run_ticks();
    try testing.expectEqual(true_value, try property(rt, try settled(pending), "done"));
    try testing.expectEqual(true_value, try property(rt, try settled(try method(rt, iterator, "next", &.{})), "done"));
    try testing.expectEqual(number(0), try method(rt, made, "listenerCount", &.{fx.text("data")}));
    try testing.expectEqual(number(0), try method(rt, made, "listenerCount", &.{fx.text("error")}));
    try testing.expectEqual(number(0), try method(rt, made, "listenerCount", &.{fx.text("end")}));
    // An error event is held for the next next, and then it is done.
    const failing = try fx.emitter(&.{});
    const errors = try function.call(rt, on, undefined_value, &.{ failing, fx.text("data") });
    const err = try make_error(rt, "bad");
    _ = try method(rt, failing, "emit", &.{ fx.text("error"), err });
    const held_error = try fx.handled(try method(rt, errors, "next", &.{}));
    try fx.run_ticks();
    try testing.expect(is_rejected(held_error));
    try testing.expectEqual(true_value, try property(rt, try settled(try method(rt, errors, "next", &.{})), "done"));
    // throw needs an Error; it rejects a waiting next.
    const thrown = try function.call(rt, on, undefined_value, &.{ try fx.emitter(&.{}), fx.text("x") });
    try expect_error(rt, method(rt, thrown, "throw", &.{fx.text("no")}), "TypeError", "ERR_INVALID_ARG_TYPE", "The \"EventEmitter.AsyncIterator\" property must be an instance of Error. Received type string ('no')");
    const waiting_throw = try fx.handled(try method(rt, thrown, "next", &.{}));
    _ = try method(rt, thrown, "throw", &.{err});
    try fx.run_ticks();
    try testing.expect(is_rejected(waiting_throw));
    // return resolves the waiting promises as done.
    const returned = try function.call(rt, on, undefined_value, &.{ try fx.emitter(&.{}), fx.text("x") });
    const waiting_return = try method(rt, returned, "next", &.{});
    const done = try settled(try method(rt, returned, "return", &.{}));
    try testing.expectEqual(true_value, try property(rt, done, "done"));
    try fx.run_ticks();
    try testing.expectEqual(true_value, try property(rt, try settled(waiting_return), "done"));
}

test "on checks its options, follows a signal and can take the first argument alone" {
    var fx: Fixture = undefined;
    try fx.init();
    defer fx.deinit();
    const rt = fx.rt();
    const on = try fx.static("on");
    const made = try fx.emitter(&.{});
    const controller = try fx.controller();
    const options = object.create_plain_object(rt);
    try node_shared.set_property(rt, options, "signal", try property(rt, controller, "signal"));
    const iterator = try function.call(rt, on, undefined_value, &.{ made, fx.text("x"), options });
    const next = try fx.handled(try method(rt, iterator, "next", &.{}));
    _ = try method(rt, controller, "abort", &.{fx.text("why")});
    try fx.run_ticks();
    try testing.expect(is_rejected(next));
    try expect_text(rt, try property(rt, try settled(next), "cause"), "why");
    try expect_error(rt, function.call(rt, on, undefined_value, &.{ made, fx.text("x"), options }), "AbortError", "ABORT_ERR", "The operation was aborted");
    const bad = object.create_plain_object(rt);
    try node_shared.set_property(rt, bad, "highWaterMark", number(0));
    try expect_error(rt, function.call(rt, on, undefined_value, &.{ made, fx.text("x"), bad }), "RangeError", "ERR_OUT_OF_RANGE", "The value of \"options.highWaterMark\" is out of range. It must be >= 1 && <= 9007199254740991. Received 0");
    const low = object.create_plain_object(rt);
    try node_shared.set_property(rt, low, "lowWatermark", number(1.5));
    try expect_error(rt, function.call(rt, on, undefined_value, &.{ made, fx.text("x"), low }), "RangeError", "ERR_OUT_OF_RANGE", "The value of \"options.lowWaterMark\" is out of range. It must be an integer. Received 1.5");
    try expect_error(rt, function.call(rt, on, undefined_value, &.{ made, fx.text("x"), number(1) }), "TypeError", "ERR_INVALID_ARG_TYPE", "The \"options\" argument must be of type object. Received type number (1)");
    // options[kFirstEventParam] gives the first argument alone.
    const first = object.create_plain_object(rt);
    try object.set_property(rt, first, try fx.held("kFirstEventParam"), true_value);
    const alone = try function.call(rt, on, undefined_value, &.{ made, fx.text("y"), first });
    _ = try method(rt, made, "emit", &.{ fx.text("y"), number(5), number(6) });
    try testing.expectEqual(number(5), try property(rt, try settled(try method(rt, alone, "next", &.{})), "value"));
    // An EventTarget gets no error listener; its events go through addEventListener.
    const target = try fx.event_target();
    const from_target = try function.call(rt, on, undefined_value, &.{ target, fx.text("ping") });
    _ = try method(rt, from_target, "return", &.{});
    // closeHandler before on() set abortListenerDisposable is in the temporal dead zone.
    const tdz = node_shared.make_state(rt);
    node_shared.state_set(rt, tdz, "abortListenerDisposable", value_module.empty_value);
    try expect_error(rt, node_events.close_handler(rt, tdz), "ReferenceError", null, "Cannot access 'abortListenerDisposable' before initialization");
}

test "addAbortListener calls the listener once, later for an aborted signal, and disposes" {
    var fx: Fixture = undefined;
    try fx.init();
    defer fx.deinit();
    const rt = fx.rt();
    const add = try fx.static("addAbortListener");
    const signal_class = fx.modules.export_of("node:internal/globals/abort", "AbortSignal");
    const aborted = try method(rt, signal_class, "abort", &.{fx.text("done")});
    const listener = recorder(rt, undefined_value);
    const disposable = try function.call(rt, add, undefined_value, &.{ aborted, listener });
    try testing.expectEqual(null_value, try object.get_prototype_of(rt, disposable));
    try testing.expectEqual(@as(u64, 0), try calls(rt, listener));
    try fx.run_ticks();
    try testing.expectEqual(@as(u64, 1), try calls(rt, listener));
    const event = try call_argument(rt, listener, 0, 1);
    try expect_text(rt, try property(rt, event, "type"), "abort");
    try testing.expectEqual(true_value, try property(rt, event, "isTrusted"));
    try testing.expectEqual(aborted, try property(rt, event, "target"));
    const dispose = runtime_state.well_known_symbol(rt, .dispose);
    // Disposed before the microtask runs, the listener never runs.
    const skipped = recorder(rt, undefined_value);
    const skip = try function.call(rt, add, undefined_value, &.{ aborted, skipped });
    _ = try function.call(rt, try object.get_property(rt, skip, dispose), skip, &.{});
    try fx.run_ticks();
    try testing.expectEqual(@as(u64, 0), try calls(rt, skipped));
    // A live signal: the listener runs on abort, once; disposing takes it off.
    const controller = try fx.controller();
    const signal = try property(rt, controller, "signal");
    const live = recorder(rt, undefined_value);
    _ = try function.call(rt, add, undefined_value, &.{ signal, live });
    const removed = recorder(rt, undefined_value);
    const removable = try function.call(rt, add, undefined_value, &.{ signal, removed });
    _ = try function.call(rt, try object.get_property(rt, removable, dispose), removable, &.{});
    _ = try method(rt, controller, "abort", &.{});
    try testing.expectEqual(@as(u64, 1), try calls(rt, live));
    try testing.expectEqual(@as(u64, 0), try calls(rt, removed));
    try expect_error(rt, function.call(rt, add, undefined_value, &.{ undefined_value, live }), "TypeError", "ERR_INVALID_ARG_TYPE", "The \"signal\" argument must be an instance of AbortSignal. Received undefined");
    try expect_error(rt, function.call(rt, add, undefined_value, &.{ number(1), live }), "TypeError", "ERR_INVALID_ARG_TYPE", "The \"signal\" argument must be an instance of AbortSignal. Received type number (1)");
    try expect_error(rt, function.call(rt, add, undefined_value, &.{ signal, number(1) }), "TypeError", "ERR_INVALID_ARG_TYPE", "The \"listener\" argument must be of type function. Received type number (1)");
}

test "EventEmitterAsyncResource is made on first use and runs emit in its resource's scope" {
    var fx: Fixture = undefined;
    try fx.init();
    defer fx.deinit();
    const rt = fx.rt();
    // node:events' named exports read the getter, so the class is made when the module runs.
    const class = try fx.held("EventEmitterAsyncResource");
    try testing.expectEqual(class, try fx.static("EventEmitterAsyncResource"));
    try testing.expectEqual(class, try fx.static("EventEmitterAsyncResource"));
    try testing.expectEqual(class, fx.modules.export_of(path, "EventEmitterAsyncResource"));
    try expect_name_length(rt, class, "EventEmitterAsyncResource", 0);
    try expect_keys(rt, try property(rt, class, "prototype"), &.{ "constructor", "emit", "emitDestroy", "asyncId", "triggerAsyncId", "asyncResource" }, 0);
    const named = try function.construct(rt, class, &.{fx.text("by string")}, class);
    const resource = try property(rt, named, "asyncResource");
    try expect_text(rt, try property(rt, try property(rt, resource, "constructor"), "name"), "EventEmitterReferencingAsyncResource");
    try testing.expectEqual(named, try property(rt, resource, "eventEmitter"));
    try testing.expect(value_module.is_number(try property(rt, named, "asyncId")));
    try testing.expect(value_module.is_number(try property(rt, named, "triggerAsyncId")));
    const listener = recorder(rt, undefined_value);
    _ = try method(rt, named, "on", &.{ fx.text("x"), listener });
    try testing.expectEqual(true_value, try method(rt, named, "emit", &.{ fx.text("x"), number(1) }));
    try testing.expectEqual(named, try call_argument(rt, listener, 0, 0));
    try testing.expectEqual(number(1), try call_argument(rt, listener, 0, 1));
    _ = try method(rt, named, "emitDestroy", &.{});
    const options = object.create_plain_object(rt);
    try node_shared.set_property(rt, options, "name", number(1));
    try expect_error(rt, function.construct(rt, class, &.{options}, class), "TypeError", "ERR_INVALID_ARG_TYPE", "The \"options.name\" property must be of type string. Received type number (1)");
    try expect_error(rt, function.call(rt, class, undefined_value, &.{}), "TypeError", null, "Class constructor EventEmitterAsyncResource cannot be invoked without 'new'");
    const getter = try accessor_of(rt, try property(rt, class, "prototype"), "asyncResource");
    try expect_error(rt, function.call(rt, getter[0], object.create_plain_object(rt), &.{}), "TypeError", null, "Cannot read private member #asyncResource from an object whose class did not declare it");
    const referencing = try fx.held("EventEmitterReferencingAsyncResource");
    const event_getter = try accessor_of(rt, try property(rt, referencing, "prototype"), "eventEmitter");
    try expect_error(rt, function.call(rt, event_getter[0], number(1), &.{}), "TypeError", null, "Cannot read private member #eventEmitter from an object whose class did not declare it");
    try expect_error(rt, function.call(rt, referencing, undefined_value, &.{}), "TypeError", null, "Class constructor EventEmitterReferencingAsyncResource cannot be invoked without 'new'");
    // A construct of the getter itself makes an object, as calling a plain function with new does.
    const lazy = try accessor_of(rt, fx.emitter_class(), "EventEmitterAsyncResource");
    try testing.expectEqual(class, try function.call(rt, lazy[0], undefined_value, &.{}));
}

test "the helpers read, write and delete as JavaScript does" {
    var fx: Fixture = undefined;
    try fx.init();
    defer fx.deinit();
    const rt = fx.rt();
    const state = fx.state();
    try expect_error(rt, node_events.set_named(rt, null_value, "x", number(1)), "TypeError", null, "Cannot set properties of null (setting 'x')");
    // A refused write to a primitive throws a TypeError, as strict code does.
    _ = try take_thrown(rt, node_events.set_named(rt, fx.text("s"), "length", number(1)));
    const frozen = try node_events.empty_object(rt);
    try testing.expectEqual(null_value, try object.get_prototype_of(rt, frozen));
    try node_shared.set_property(rt, fx.emitter_class(), "probe", number(1));
    const sealed = object.create_plain_object(rt);
    object.define_property_with_attributes(rt, sealed, define.key_of(rt, "x"), number(1), 0);
    _ = try take_thrown(rt, node_events.delete_key(rt, sealed, define.key_of(rt, "x")));
    try testing.expectEqual(undefined_value, try node_events.optional_named(rt, null_value, "x"));
    try testing.expect(!try node_events.optional_is_function(rt, null_value, "x"));
    try testing.expect(node_events.effective_this(undefined_value, number(1)) == number(1));
    var collected: std.ArrayList(Value) = .empty;
    defer collected.deinit(runtime_state.system_allocator(rt));
    try node_events.collect_iterable(rt, try node_events.array_of(rt, &.{ number(1), number(2) }), &collected);
    try testing.expectEqual(@as(usize, 2), collected.items.len);
    const result = node_events.create_iter_result(rt, number(3), true_value);
    try testing.expectEqual(number(3), try property(rt, result, "value"));
    try testing.expectEqual(true_value, try property(rt, result, "done"));
    // eventTargetAgnosticRemoveListener on something that is neither.
    try expect_error(rt, node_events.event_target_agnostic_remove_listener(rt, state, object.create_plain_object(rt), fx.text("x"), number(1), undefined_value), "TypeError", "ERR_INVALID_ARG_TYPE", "The \"emitter\" argument must be an instance of EventEmitter. Received an instance of Object");
    // listenersController records and removes in reverse order.
    const controller = try node_events.listeners_controller(rt, state);
    const made = try fx.emitter(&.{});
    const a = recorder(rt, undefined_value);
    _ = try function.call(rt, try property(rt, controller, "addEventListener"), undefined_value, &.{ made, fx.text("x"), a, undefined_value });
    try testing.expectEqual(number(1), try method(rt, made, "listenerCount", &.{fx.text("x")}));
    _ = try function.call(rt, try property(rt, controller, "removeAll"), undefined_value, &.{});
    try testing.expectEqual(number(0), try method(rt, made, "listenerCount", &.{fx.text("x")}));
    // enhanceStackTrace names the emitter's constructor when it is not EventEmitter, and goes
    // on with '' when reading the constructor throws.
    const enhance = try fx.held("enhanceStackTrace");
    const err = object.create_plain_object(rt);
    try node_shared.set_property(rt, err, "stack", fx.text("Error: x\n    at a"));
    const own = object.create_plain_object(rt);
    try node_shared.set_property(rt, own, "stack", fx.text("Error\n    at b"));
    const host = object.create_plain_object(rt);
    const shown = try function.call(rt, enhance, host, &.{ err, own });
    try expect_text(rt, shown, "Error: x\n    at a\nEmitted 'error' event on Object instance at:\n    at b");
    const null_host = object.create_object(rt, null_value);
    try expect_text(rt, try function.call(rt, enhance, null_host, &.{ err, own }), "Error: x\n    at a\nEmitted 'error' event at:\n    at b");
    try testing.expectEqual(undefined_value, rt.pending_exception);
}
