//
// Tests node-undici-websocket-events.zig, undici's lib/web/websocket/events.js, against the
// real modules a runtime evaluates: MessageEvent, CloseEvent and ErrorEvent with their
// lengths, enumerable getters and toStringTags, the argument count, the three dictionary
// converters with their defaults, conversions and undici's messages, the brand checks,
// ports frozen on first read, MessagePort sources and ports, and createFastMessageEvent.
// Each expectation is what node v26 gives.
//

const std = @import("std");
const define = @import("define.zig");
const function = @import("../function.zig");
const node_modules_test = @import("node-modules.test.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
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
// The module the classes are exported from.
//
const path = "node:internal/globals/event-target";

//
// A runtime with every native module evaluated.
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
    // An export of the event-target module.
    //
    fn get(self: *Fixture, name: []const u8) Value {
        return self.modules.export_of(path, name);
    }

    //
    // new <name>(...arguments).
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
// Returns property `name` of `target`.
//
fn property(rt: *Runtime, target: Value, name: []const u8) !Value {
    return node_shared.property(rt, target, name);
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
// Expects `result` to throw a TypeError with `message`, and `code` when given, and clears
// the exception.
//
fn expect_type_error(rt: *Runtime, result: anytype, code: ?[]const u8, message: []const u8) !void {
    if (result) |_| {
        return error.TestExpectedThrow;
    } else |_| {}
    const thrown = rt.pending_exception;
    rt.pending_exception = undefined_value;
    try expect_text(rt, try property(rt, thrown, "name"), "TypeError");
    if (code) |expected| {
        try expect_text(rt, try property(rt, thrown, "code"), expected);
    } else {
        try testing.expectEqual(undefined_value, try property(rt, thrown, "code"));
    }
    try expect_text(rt, try property(rt, thrown, "message"), message);
}

//
// A plain object with the given members.
//
fn options_of(rt: *Runtime, members: []const struct { []const u8, Value }) !Value {
    const made = object.create_plain_object(rt);
    for (members) |entry| {
        try node_shared.set_property(rt, made, entry[0], entry[1]);
    }
    return made;
}

test "the three classes have undici's lengths, getters and tags" {
    var fx: Fixture = undefined;
    try fx.init();
    defer fx.deinit();
    const rt = fx.host.rt;
    const classes = [_]struct { name: []const u8, length: f64, getters: []const []const u8 }{
        .{ .name = "MessageEvent", .length = 1, .getters = &.{ "data", "origin", "lastEventId", "source", "ports" } },
        .{ .name = "CloseEvent", .length = 1, .getters = &.{ "wasClean", "code", "reason" } },
        .{ .name = "ErrorEvent", .length = 2, .getters = &.{ "message", "filename", "lineno", "colno", "error" } },
    };
    const event = fx.get("Event");
    for (classes) |entry| {
        const class = fx.get(entry.name);
        try testing.expectEqual(number(entry.length), try property(rt, class, "length"));
        try testing.expectEqual(event, try object.get_prototype_of(rt, class));
        const prototype = try property(rt, class, "prototype");
        try testing.expectEqual(try property(rt, event, "prototype"), try object.get_prototype_of(rt, prototype));
        for (entry.getters) |name| {
            var descriptor: object.PropertyDescriptor = .{};
            try testing.expect(try object.get_own_property(rt, prototype, define.key_of(rt, name), &descriptor));
            try testing.expect(descriptor.fields & object.descriptor_field.enumerable != 0);
            try testing.expect(descriptor.fields & object.descriptor_field.configurable != 0);
            try testing.expectEqual(undefined_value, descriptor.setter);
            // A getter on an object of another class is an illegal invocation.
            try expect_type_error(rt, function.call(rt, descriptor.getter, object.create_plain_object(rt), &.{}), "ERR_INVALID_THIS", "Illegal invocation");
            try expect_type_error(rt, function.call(rt, descriptor.getter, number(1), &.{}), "ERR_INVALID_THIS", "Illegal invocation");
        }
        const tag = try object.get_property(rt, prototype, runtime_state.well_known_symbol(rt, .to_string_tag));
        try expect_text(rt, tag, entry.name);
        var buffer: [80]u8 = undefined;
        try expect_type_error(rt, function.construct(rt, class, &.{}, class), null, try std.fmt.bufPrint(&buffer, "{s} constructor: 1 argument required, but 0 found.", .{entry.name}));
        try expect_type_error(rt, function.call(rt, class, undefined_value, &.{fx.text("x")}), null, try std.fmt.bufPrint(&buffer, "Class constructor {s} cannot be invoked without 'new'", .{entry.name}));
    }
}

test "MessageEvent converts its dictionary and freezes ports on first read" {
    var fx: Fixture = undefined;
    try fx.init();
    defer fx.deinit();
    const rt = fx.host.rt;
    const bare = try fx.make("MessageEvent", &.{fx.text("m")});
    try testing.expectEqual(null_value, try property(rt, bare, "data"));
    try expect_text(rt, try property(rt, bare, "origin"), "");
    try expect_text(rt, try property(rt, bare, "lastEventId"), "");
    try testing.expectEqual(null_value, try property(rt, bare, "source"));
    try testing.expectEqual(false_value, try property(rt, bare, "bubbles"));
    const options = try options_of(rt, &.{
        .{ "data", number(1) },
        .{ "origin", number(5) },
        .{ "lastEventId", number(7) },
        .{ "bubbles", number(1) },
        .{ "ports", node_shared.make_array(rt) },
    });
    const made = try fx.make("MessageEvent", &.{ number(3), options });
    try expect_text(rt, try property(rt, made, "type"), "3");
    try testing.expectEqual(number(1), try property(rt, made, "data"));
    try expect_text(rt, try property(rt, made, "origin"), "5");
    try expect_text(rt, try property(rt, made, "lastEventId"), "7");
    try testing.expectEqual(true_value, try property(rt, made, "bubbles"));
    const ports = try property(rt, made, "ports");
    const object_class = runtime_state.intrinsic(rt, .object_constructor);
    try testing.expectEqual(true_value, try node_shared.call_method(rt, object_class, "isFrozen", &.{ports}));
    try testing.expectEqual(ports, try property(rt, made, "ports"));
    try expect_type_error(rt, fx.make("MessageEvent", &.{ fx.text("m"), number(5) }), null, "MessageEvent constructor: Expected 5 to be one of: Null, Undefined, Object.");
    try expect_type_error(rt, fx.make("MessageEvent", &.{ symbol.create_symbol(rt, fx.text("s")), options }), null, "MessageEvent constructor: type is a symbol, which cannot be converted to a DOMString.");
    const bad_ports = try options_of(rt, &.{.{ "ports", try node_shared.call_method(rt, runtime_state.intrinsic(rt, .array_constructor), "of", &.{number(1)}) }});
    try expect_type_error(rt, fx.make("MessageEvent", &.{ fx.text("m"), bad_ports }), null, "MessageEvent constructor: Expected eventInitDict.ports[0] (\"1\") to be an instance of MessagePort.");
    const not_iterable = try options_of(rt, &.{.{ "ports", number(1) }});
    try expect_type_error(rt, fx.make("MessageEvent", &.{ fx.text("m"), not_iterable }), null, "MessageEvent constructor: eventInitDict.ports (1) is not iterable.");
    const bad_source = try options_of(rt, &.{.{ "source", object.create_plain_object(rt) }});
    try expect_type_error(rt, fx.make("MessageEvent", &.{ fx.text("m"), bad_source }), null, "MessageEvent constructor: Expected eventInitDict.source (\"{}\") to be an instance of MessagePort.");
    const last_symbol = try options_of(rt, &.{.{ "lastEventId", symbol.create_symbol(rt, fx.text("s")) }});
    try expect_type_error(rt, fx.make("MessageEvent", &.{ fx.text("m"), last_symbol }), null, "MessageEvent constructor: eventInitDict.lastEventId is a symbol, which cannot be converted to a DOMString.");
}

test "a MessagePort is a valid source and port" {
    var fx: Fixture = undefined;
    try fx.init();
    defer fx.deinit();
    const rt = fx.host.rt;
    const channel_class = fx.modules.export_of("node:internal/globals/messaging", "MessageChannel");
    const channel = try function.construct(rt, channel_class, &.{}, channel_class);
    const port = try property(rt, channel, "port1");
    const ports = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, ports, port);
    const options = try options_of(rt, &.{ .{ "source", port }, .{ "ports", ports } });
    const made = try fx.make("MessageEvent", &.{ fx.text("m"), options });
    try testing.expectEqual(port, try property(rt, made, "source"));
    try testing.expectEqual(port, try node_shared.array_at(rt, try property(rt, made, "ports"), 0));
    _ = try node_shared.call_method(rt, port, "close", &.{});
    _ = try node_shared.call_method(rt, try property(rt, channel, "port2"), "close", &.{});
}

test "createFastMessageEvent keeps its init, filling the missing members" {
    var fx: Fixture = undefined;
    try fx.init();
    defer fx.deinit();
    const rt = fx.host.rt;
    const fast = fx.get("createFastMessageEvent");
    try expect_text(rt, try property(rt, fast, "name"), "createFastMessageEvent");
    try testing.expectEqual(undefined_value, try property(rt, fast, "prototype"));
    const init = try options_of(rt, &.{ .{ "data", number(9) }, .{ "bubbles", true_value } });
    const made = try function.call(rt, fast, undefined_value, &.{ fx.text("message"), init });
    try testing.expectEqual(number(9), try property(rt, made, "data"));
    try testing.expectEqual(true_value, try property(rt, made, "bubbles"));
    // The init object itself is the event's #eventInit, given its defaults.
    try expect_text(rt, try property(rt, init, "origin"), "");
    try testing.expectEqual(null_value, try property(rt, init, "source"));
    try testing.expectEqual(try property(rt, init, "ports"), try property(rt, made, "ports"));
    // new MessageEvent(kConstruct, type, init) alone gives an Event with no #eventInit.
    const state = define.slots_of(fx.get("MessageEvent"))[0];
    const k_construct = try node_shared.state_get(rt, state, "kConstruct");
    const raw = try fx.make("MessageEvent", &.{ k_construct, fx.text("raw") });
    try expect_text(rt, try property(rt, raw, "type"), "raw");
    try expect_type_error(rt, property(rt, raw, "data"), "ERR_INVALID_THIS", "Illegal invocation");
}

test "CloseEvent and ErrorEvent convert their dictionaries with no prefix" {
    var fx: Fixture = undefined;
    try fx.init();
    defer fx.deinit();
    const rt = fx.host.rt;
    const close_options = try options_of(rt, &.{ .{ "code", number(70000) }, .{ "reason", number(5) }, .{ "wasClean", number(1) } });
    const close = try fx.make("CloseEvent", &.{ fx.text("c"), close_options });
    try testing.expectEqual(number(4464), try property(rt, close, "code"));
    try expect_text(rt, try property(rt, close, "reason"), "5");
    try testing.expectEqual(true_value, try property(rt, close, "wasClean"));
    const bare = try fx.make("CloseEvent", &.{fx.text("c")});
    try testing.expectEqual(number(0), try property(rt, bare, "code"));
    try testing.expectEqual(false_value, try property(rt, bare, "wasClean"));
    try expect_type_error(rt, fx.make("CloseEvent", &.{ fx.text("c"), number(5) }), null, "undefined: Expected 5 to be one of: Null, Undefined, Object.");
    const error_options = try options_of(rt, &.{ .{ "lineno", number(-1) }, .{ "message", number(3) }, .{ "colno", number(4294967297) } });
    const failure = try fx.make("ErrorEvent", &.{ fx.text("e"), error_options });
    try testing.expectEqual(number(-1), try property(rt, failure, "lineno"));
    try testing.expectEqual(number(1), try property(rt, failure, "colno"));
    try expect_text(rt, try property(rt, failure, "message"), "3");
    try expect_text(rt, try property(rt, failure, "filename"), "");
    try testing.expectEqual(undefined_value, try property(rt, failure, "error"));
    const with_error = try fx.make("ErrorEvent", &.{ fx.text("e"), try options_of(rt, &.{.{ "error", number(8) }}) });
    try testing.expectEqual(number(8), try property(rt, with_error, "error"));
    const null_options = try fx.make("ErrorEvent", &.{ fx.text("e"), null_value });
    try expect_text(rt, try property(rt, null_options, "message"), "");
    const message_symbol = try options_of(rt, &.{.{ "message", symbol.create_symbol(rt, fx.text("s")) }});
    try expect_type_error(rt, fx.make("ErrorEvent", &.{ fx.text("e"), message_symbol }), null, "undefined: undefined.message is a symbol, which cannot be converted to a DOMString.");
}
