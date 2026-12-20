//
// Tests node-http2-util.zig against a full runtime with every native module evaluated:
// setup_util runs on a state record holding the dependencies node-http2.zig gives it, and
// each util.js function, validator and binding function is called as node's JavaScript
// calls it. The expected values are what node v26.15.0 gives for the same calls (run with
// `node --expose-internals`, requiring internal/http2/util, internal/validators and
// internalBinding('http2') through internal/test/binding), compared as JSON.stringify
// gives them.
//

const std = @import("std");
const array = @import("../array.zig");
const define = @import("define.zig");
const function = @import("../function.zig");
const http2_util = @import("node-http2-util.zig");
const nghttp2 = @import("node-nghttp2.zig");
const node_modules_test = @import("node-modules.test.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const Outcome = test_runtime.Outcome;
const undefined_value = value_module.undefined_value;
const null_value = value_module.null_value;
const true_value = value_module.true_value;
const false_value = value_module.false_value;

//
// The coded errors util.js throws, read from node:internal/errors' codes into the state
// as node-http2.zig reads them.
//
const error_names = [_][]const u8{
    "ERR_HTTP2_CONNECT_AUTHORITY",          "ERR_HTTP2_CONNECT_PATH",
    "ERR_HTTP2_CONNECT_SCHEME",             "ERR_HTTP2_HEADER_SINGLE_VALUE",
    "ERR_HTTP2_INVALID_CONNECTION_HEADERS", "ERR_HTTP2_INVALID_PSEUDOHEADER",
    "ERR_HTTP2_INVALID_SETTING_VALUE",      "ERR_HTTP2_TOO_MANY_CUSTOM_SETTINGS",
    "ERR_INVALID_ARG_TYPE",                 "ERR_INVALID_ARG_VALUE",
    "ERR_INVALID_HTTP_TOKEN",               "ERR_OUT_OF_RANGE",
};

//
// Whether node-errors.zig's ERR_HTTP2_INVALID_SETTING_VALUE takes its fourth argument,
// max. Its argument_at asserts an index of 2 or less, so constructing the error with a
// min and a max, as util.js does, stops a debug build; the checks of those errors run
// once node-errors.zig's argument_at allows index 3.
//
const setting_errors_take_max = true;

//
// A full runtime with every native module evaluated and a state record set up by
// setup_util.
//
const Harness = struct {
    host: test_runtime.TestRuntime,
    modules: node_modules_test.NativeModules,
    rt: *Runtime,
    state: Value,

    fn init(self: *Harness) !void {
        self.host.init();
        self.rt = self.host.rt;
        try self.modules.init(self.rt);
        const rt = self.rt;
        self.state = node_shared.make_state(rt);
        const codes = self.modules.export_of("node:internal/errors", "codes");
        for (error_names) |name| {
            node_shared.state_set(rt, self.state, name, try prop(rt, codes, name));
        }
        node_shared.state_set(rt, self.state, "process", self.modules.export_of("node:internal/globals/process", "default"));
        node_shared.state_set(rt, self.state, "FastBuffer", self.modules.export_of("node:internal/buffer", "FastBuffer"));
        try http2_util.setup_util(rt, self.state);
    }

    fn deinit(self: *Harness) void {
        self.modules.deinit(self.rt);
        self.host.deinit();
    }

    //
    // Returns what the state holds under `name`.
    //
    fn get(self: *Harness, name: []const u8) Value {
        return node_shared.state_get(self.rt, self.state, name) catch unreachable;
    }

    //
    // Calls the function the state holds under `name` with `arguments`.
    //
    fn call(self: *Harness, name: []const u8, arguments: []const Value) Outcome {
        return test_runtime.outcome_of(self.rt, function.call(self.rt, self.get(name), undefined_value, arguments));
    }

    //
    // Calls method `name` of the binding with `arguments`.
    //
    fn binding_call(self: *Harness, name: []const u8, arguments: []const Value) Outcome {
        return test_runtime.outcome_of(self.rt, node_shared.call_method(self.rt, self.get("binding"), name, arguments));
    }
};

fn prop(rt: *Runtime, target: Value, name: []const u8) !Value {
    return object.get_property(rt, target, define.key_of(rt, name));
}

fn text(rt: *Runtime, bytes: []const u8) Value {
    return node_shared.text_value(rt, bytes);
}

fn number(held: f64) Value {
    return value_module.from_number(held);
}

fn list(rt: *Runtime, values: []const Value) Value {
    return array.create_array_from(rt, values);
}

//
// Makes a plain object of the named values, in order.
//
fn obj(rt: *Runtime, pairs: []const struct { []const u8, Value }) !Value {
    const made = object.create_plain_object(rt);
    for (pairs) |pair| {
        try object.set_property(rt, made, define.key_of(rt, pair[0]), pair[1]);
    }
    return made;
}

//
// Checks a string value is the Latin-1 text `expected`, printing both when not.
//
fn expect_text(rt: *Runtime, value: Value, expected: []const u8) !void {
    try testing.expect(value_module.is_string(value));
    if (!string.equals_latin1(rt, value, expected)) {
        const units = string.units_of(rt, value);
        if (units.latin1) |bytes| {
            std.debug.print("expected '{s}', got '{s}'\n", .{ expected, bytes });
        }
        return error.TestExpectedEqual;
    }
}

//
// Checks JSON.stringify(value) is `expected`, as node prints it.
//
fn expect_json(rt: *Runtime, value: Value, expected: []const u8) !void {
    const outcome = test_runtime.call(rt, "JSON.stringify", undefined_value, &.{value});
    try testing.expect(outcome == .value);
    try expect_text(rt, outcome.value, expected);
}

//
// Checks an outcome returned a value whose JSON is `expected`.
//
fn expect_result(rt: *Runtime, outcome: Outcome, expected: []const u8) !void {
    if (outcome == .thrown) {
        const message = prop(rt, outcome.thrown, "message") catch undefined_value;
        if (value_module.is_string(message)) {
            if (string.units_of(rt, message).latin1) |bytes| {
                std.debug.print("unexpected throw: {s}\n", .{bytes});
            }
        }
        return error.TestUnexpectedThrow;
    }
    try expect_json(rt, outcome.value, expected);
}

//
// Checks an outcome returned undefined.
//
fn expect_undefined(rt: *Runtime, outcome: Outcome) !void {
    if (outcome == .thrown) {
        return expect_result(rt, outcome, "");
    }
    try testing.expectEqual(undefined_value, outcome.value);
}

//
// Checks an outcome threw an error named `name` with `code` and `message`.
//
fn expect_thrown(rt: *Runtime, outcome: Outcome, name: []const u8, code: []const u8, message: []const u8) !void {
    try testing.expect(outcome == .thrown);
    try expect_text(rt, try prop(rt, outcome.thrown, "name"), name);
    try expect_text(rt, try prop(rt, outcome.thrown, "code"), code);
    try expect_text(rt, try prop(rt, outcome.thrown, "message"), message);
}

//
// Returns the attributes of own property `name` of `target`.
//
fn attributes_of(rt: *Runtime, target: Value, name: []const u8) !u64 {
    var descriptor: object.PropertyDescriptor = .{};
    try testing.expect(try object.get_own_property(rt, target, define.key_of(rt, name), &descriptor));
    var bits: u64 = 0;
    if (descriptor.fields & object.descriptor_field.writable != 0) bits |= property_table.attribute.writable;
    if (descriptor.fields & object.descriptor_field.enumerable != 0) bits |= property_table.attribute.enumerable;
    if (descriptor.fields & object.descriptor_field.configurable != 0) bits |= property_table.attribute.configurable;
    return bits;
}

//
// Returns Object.keys(target).length.
//
fn key_count(rt: *Runtime, target: Value) !f64 {
    const keys = try test_runtime.call_value(rt, "Object.keys", undefined_value, &.{target});
    return value_module.to_number_unchecked(try prop(rt, keys, "length"));
}

test "the binding holds node's constants, buffers and functions" {
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const binding = harness.get("binding");
    const constants = try prop(rt, binding, "constants");
    // Object.keys(require('http2').constants).length is 240 in node, and the constants
    // object has 13 hidden ones besides.
    try testing.expectEqual(@as(f64, 240), try key_count(rt, constants));
    const names = try test_runtime.call_value(rt, "Object.getOwnPropertyNames", undefined_value, &.{constants});
    try testing.expectEqual(number(253), try prop(rt, names, "length"));
    try expect_text(rt, try prop(rt, names, "0"), "NGHTTP2_HCAT_REQUEST");
    try expect_text(rt, try prop(rt, names, "13"), "NGHTTP2_ERR_FRAME_SIZE_ERROR");
    try expect_text(rt, try prop(rt, names, "252"), "HTTP_STATUS_NETWORK_AUTHENTICATION_REQUIRED");
    try testing.expectEqual(@as(u64, 0), try attributes_of(rt, constants, "NGHTTP2_NV_FLAG_NO_INDEX"));
    try testing.expectEqual(property_table.attribute.enumerable, try attributes_of(rt, constants, "HTTP2_HEADER_STATUS"));
    try testing.expectEqual(number(-522), try prop(rt, constants, "NGHTTP2_ERR_FRAME_SIZE_ERROR"));
    try testing.expectEqual(number(4294967295), try prop(rt, constants, "DEFAULT_SETTINGS_MAX_CONCURRENT_STREAMS"));
    try testing.expectEqual(number(16), try prop(rt, constants, "NGHTTP2_DEFAULT_WEIGHT"));
    try testing.expectEqual(number(1), try prop(rt, constants, "PADDING_STRATEGY_CALLBACK"));
    try testing.expectEqual(number(511), try prop(rt, constants, "HTTP_STATUS_NETWORK_AUTHENTICATION_REQUIRED"));
    try testing.expectEqual(number(418), try prop(rt, constants, "HTTP_STATUS_TEAPOT"));
    try expect_text(rt, try prop(rt, constants, "HTTP2_HEADER_HTTP2_SETTINGS"), "http2-settings");
    try expect_text(rt, try prop(rt, constants, "HTTP2_METHOD_VERSION_CONTROL"), "VERSION-CONTROL");
    try expect_text(rt, try prop(rt, constants, "HTTP2_HEADER_PRIORITY"), "priority");
    // The nghttp2 values agree with the protocol engine's, which are nghttp2.h's.
    const engine = [_]struct { []const u8, f64 }{
        .{ "NGHTTP2_ERR_DEFERRED", nghttp2.err_deferred },
        .{ "NGHTTP2_ERR_STREAM_ID_NOT_AVAILABLE", nghttp2.err_stream_id_not_available },
        .{ "NGHTTP2_ERR_INVALID_ARGUMENT", nghttp2.err_invalid_argument },
        .{ "NGHTTP2_ERR_STREAM_CLOSED", nghttp2.err_stream_closed },
        .{ "NGHTTP2_ERR_NOMEM", nghttp2.err_nomem },
        .{ "NGHTTP2_ERR_FRAME_SIZE_ERROR", nghttp2.err_frame_size_error },
        .{ "NGHTTP2_NV_FLAG_NO_INDEX", nghttp2.nv_flag_no_index },
        .{ "NGHTTP2_FLAG_END_HEADERS", nghttp2.flag_end_headers },
        .{ "NGHTTP2_FLAG_PRIORITY", nghttp2.flag_priority },
        .{ "NGHTTP2_SETTINGS_ENABLE_CONNECT_PROTOCOL", nghttp2.settings_enable_connect_protocol },
        .{ "NGHTTP2_HTTP_1_1_REQUIRED", nghttp2.http_1_1_required },
        .{ "NGHTTP2_ENHANCE_YOUR_CALM", nghttp2.enhance_your_calm },
    };
    for (engine) |entry| {
        try testing.expectEqual(number(entry[1]), try prop(rt, constants, entry[0]));
    }
    // The buffers lie over one 416-byte buffer at node's offsets.
    const views = [_]struct { []const u8, f64, f64 }{
        .{ "sessionState", 9, 0 },   .{ "streamState", 6, 72 },   .{ "settingsBuffer", 29, 300 },
        .{ "optionsBuffer", 15, 240 }, .{ "streamStats", 6, 120 }, .{ "sessionStats", 9, 168 },
    };
    for (views) |entry| {
        const view = try prop(rt, binding, entry[0]);
        try testing.expectEqual(number(entry[1]), try prop(rt, view, "length"));
        try testing.expectEqual(number(entry[2]), try prop(rt, view, "byteOffset"));
        try testing.expectEqual(number(416), try prop(rt, try prop(rt, view, "buffer"), "byteLength"));
    }
    try testing.expectEqual(@as(usize, 29), http2_util.settings_buffer(rt, harness.state).len);
    try testing.expectEqual(@as(usize, 15), http2_util.options_buffer(rt, harness.state).len);
    try testing.expectEqual(@as(usize, 9), http2_util.session_state(rt, harness.state).len);
    try testing.expectEqual(@as(usize, 6), http2_util.stream_state(rt, harness.state).len);
    try testing.expectEqual(number(12), try prop(rt, binding, "kSessionUint8FieldCount"));
    try testing.expectEqual(number(3), try prop(rt, binding, "kSessionHasAltsvcListeners"));
    const name_for_error_code = try prop(rt, binding, "nameForErrorCode");
    try testing.expectEqual(number(14), try prop(rt, name_for_error_code, "length"));
    try expect_text(rt, try prop(rt, name_for_error_code, "13"), "NGHTTP2_HTTP_1_1_REQUIRED");
    const pack = try prop(rt, binding, "packSettings");
    try expect_text(rt, try prop(rt, pack, "name"), "packSettings");
    try testing.expectEqual(number(0), try prop(rt, pack, "length"));
    try testing.expectEqual(undefined_value, try prop(rt, pack, "prototype"));
}

test "nghttp2ErrorString reads its code as V8's Uint32Value does" {
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const cases = [_]struct { Value, []const u8 }{
        .{ number(-505), "Protocol error" },
        .{ number(-1), "Unknown error code" },
        .{ number(5), "Unknown error code" },
        .{ text(rt, "-501"), "Success" },
        .{ number(-501), "Invalid argument" },
        .{ number(-501.7), "Invalid argument" },
        .{ text(rt, "0x10"), "Unknown error code" },
        .{ null_value, "Success" },
        .{ undefined_value, "Success" },
        .{ number(4294967296.0 - 505), "Protocol error" },
        .{ number(-901), "Out of memory" },
    };
    for (cases) |entry| {
        const outcome = harness.binding_call("nghttp2ErrorString", &.{entry[0]});
        try testing.expect(outcome == .value);
        try expect_text(rt, outcome.value, entry[1]);
    }
}

test "getDefaultSettings, updateSettingsBuffer and packSettings give node's settings" {
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    try expect_result(rt, harness.call("getDefaultSettings", &.{}),
        \\{"headerTableSize":4096,"enablePush":true,"initialWindowSize":65535,"maxFrameSize":16384,"maxConcurrentStreams":4294967295,"maxHeaderSize":65535,"maxHeaderListSize":65535,"enableConnectProtocol":false}
    );
    try testing.expectEqual(null_value, try object.get_prototype_of(rt, harness.call("getDefaultSettings", &.{}).value));
    const settings_buffer = harness.get("binding");
    const buffer = try prop(rt, settings_buffer, "settingsBuffer");
    const as_array = struct {
        fn of(inner_rt: *Runtime, typed: Value) !Value {
            return test_runtime.call_value(inner_rt, "Array.from", undefined_value, &.{typed});
        }
    };
    // packSettings after the defaults: every standard setting, in HTTP2_SETTINGS order.
    const packed_defaults = harness.binding_call("packSettings", &.{});
    try expect_result(rt, .{ .value = try as_array.of(rt, packed_defaults.value) },
        "[0,1,0,0,16,0,0,2,0,0,0,1,0,3,255,255,255,255,0,4,0,0,255,255,0,5,0,0,64,0,0,6,0,0,255,255,0,8,0,0,0,0]");
    const custom = try obj(rt, &.{
        .{ "9", number(10) }, .{ "1", number(0.5) }, .{ "2", number(3) }, .{ "100", number(4) }, .{ "101", number(5) },
    });
    const settings = try obj(rt, &.{
        .{ "headerTableSize", number(100) },   .{ "enablePush", false_value },
        .{ "initialWindowSize", number(5) },   .{ "maxFrameSize", number(16385) },
        .{ "maxConcurrentStreams", number(3) }, .{ "maxHeaderListSize", number(7) },
        .{ "enableConnectProtocol", true_value }, .{ "customSettings", custom },
    });
    try expect_undefined(rt, harness.call("updateSettingsBuffer", &.{settings}));
    try expect_json(rt, try as_array.of(rt, buffer), "[100,0,5,16385,3,7,1,127,3,9,10,100,4,101,5,0,0,0,0,0,0,0,0,0,0,0,0,0,0]");
    // Setting 9 (NO_RFC7540_PRIORITIES) with 10 is a value nghttp2 refuses to pack.
    try testing.expectEqual(undefined_value, harness.binding_call("packSettings", &.{}).value);
    var entries: [17]nghttp2.SettingsEntry = undefined;
    const count = http2_util.settings_entries(rt, harness.state, &entries);
    try testing.expectEqual(@as(usize, 10), count);
    try testing.expectEqual(nghttp2.settings_max_concurrent_streams, entries[2].settings_id);
    try testing.expectEqual(@as(i32, 101), entries[9].settings_id);
    try testing.expectEqual(@as(u32, 5), entries[9].value);
    try expect_undefined(rt, harness.call("updateSettingsBuffer", &.{try obj(rt, &.{.{ "enablePush", true_value }})}));
    try expect_json(rt, try as_array.of(rt, harness.binding_call("packSettings", &.{}).value), "[0,2,0,0,0,1]");
    try expect_undefined(rt, harness.call("updateSettingsBuffer", &.{try obj(rt, &.{.{ "initialWindowSize", number(2147483648) }})}));
    try testing.expectEqual(undefined_value, harness.binding_call("packSettings", &.{}).value);
    // Ten custom settings fill the buffer.
    const ten = object.create_plain_object(rt);
    for (0..10) |index| {
        const key = try std.fmt.allocPrint(testing.allocator, "{d}", .{100 + index});
        defer testing.allocator.free(key);
        try object.set_property(rt, ten, define.key_of(rt, key), number(@floatFromInt(index + 1)));
    }
    try expect_undefined(rt, harness.call("updateSettingsBuffer", &.{try obj(rt, &.{.{ "customSettings", ten }})}));
    try expect_json(rt, try as_array.of(rt, buffer), "[100,1,2147483648,16385,3,7,1,0,10,100,1,101,2,102,3,103,4,104,5,105,6,106,7,107,8,108,9,109,10]");
    // getDefaultSettings clears the custom settings and gives the defaults again.
    try expect_result(rt, harness.call("getDefaultSettings", &.{}),
        \\{"headerTableSize":4096,"enablePush":true,"initialWindowSize":65535,"maxFrameSize":16384,"maxConcurrentStreams":4294967295,"maxHeaderSize":65535,"maxHeaderListSize":65535,"enableConnectProtocol":false}
    );
    // remoteCustomSettingsToBuffer writes the ids alone.
    try expect_undefined(rt, harness.call("remoteCustomSettingsToBuffer", &.{list(rt, &.{ number(5), number(65535), number(0) })}));
    try expect_json(rt, try test_runtime.call_value(rt, "Array.from", undefined_value, &.{try node_shared.call_method(rt, buffer, "slice", &.{ number(7), number(15) })}), "[127,3,5,1,65535,2,0,3]");
}

test "updateSettingsBuffer, remoteCustomSettingsToBuffer and updateOptionsBuffer check as node does" {
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const range = "RangeError";
    const code = "ERR_HTTP2_INVALID_SETTING_VALUE";
    const bad = [_]struct { []const u8, Value, []const u8 }{
        .{ "0", number(1), "Invalid value for setting \"Range Error\": 0" },
        .{ "70000", number(1), "Invalid value for setting \"Range Error\": 70000" },
        .{ "10", number(0), "Invalid value for setting \"Range Error\": 0" },
        .{ "10", number(4294967296), "Invalid value for setting \"Range Error\": 4294967296" },
        .{ "abc", number(1), "Invalid value for setting \"Range Error\": NaN" },
    };
    if (setting_errors_take_max) {
        for (bad) |entry| {
            const custom = try obj(rt, &.{.{ entry[0], entry[1] }});
            const outcome = harness.call("updateSettingsBuffer", &.{try obj(rt, &.{.{ "customSettings", custom }})});
            try expect_thrown(rt, outcome, range, code, entry[2]);
        }
        const thrown = harness.call("updateSettingsBuffer", &.{try obj(rt, &.{.{ "customSettings", try obj(rt, &.{.{ "70000", number(1) }}) }})}).thrown;
        try testing.expectEqual(number(70000), try prop(rt, thrown, "actual"));
        try testing.expectEqual(number(0), try prop(rt, thrown, "min"));
        try testing.expectEqual(number(65535), try prop(rt, thrown, "max"));
        try expect_thrown(rt, harness.call("remoteCustomSettingsToBuffer", &.{list(rt, &.{ number(5), number(65536) })}), range, code, "Invalid value for setting \"Range Error\": 65536");
    }
    // A value that is not a number is skipped.
    try expect_undefined(rt, harness.call("updateSettingsBuffer", &.{try obj(rt, &.{.{ "customSettings", try obj(rt, &.{.{ "10", text(rt, "x") }}) }})}));
    const eleven = object.create_plain_object(rt);
    for (0..11) |index| {
        const key = try std.fmt.allocPrint(testing.allocator, "{d}", .{100 + index});
        defer testing.allocator.free(key);
        try object.set_property(rt, eleven, define.key_of(rt, key), number(1));
    }
    try expect_thrown(rt, harness.call("updateSettingsBuffer", &.{try obj(rt, &.{.{ "customSettings", eleven }})}), "Error", "ERR_HTTP2_TOO_MANY_CUSTOM_SETTINGS", "Number of custom settings exceeds MAX_ADDITIONAL_SETTINGS");
    var twelve: [11]Value = undefined;
    @memset(&twelve, number(1));
    try expect_thrown(rt, harness.call("remoteCustomSettingsToBuffer", &.{list(rt, &twelve)}), "Error", "ERR_HTTP2_TOO_MANY_CUSTOM_SETTINGS", "Number of custom settings exceeds MAX_ADDITIONAL_SETTINGS");
    const options = try obj(rt, &.{
        .{ "maxDeflateDynamicTableSize", number(1) }, .{ "maxReservedRemoteStreams", number(2) },
        .{ "maxSendHeaderBlockLength", number(3) },  .{ "peerMaxConcurrentStreams", number(4) },
        .{ "paddingStrategy", number(1) },          .{ "maxHeaderListPairs", number(6) },
        .{ "maxOutstandingPings", number(7) },      .{ "maxOutstandingSettings", number(0) },
        .{ "maxSessionMemory", number(-5) },        .{ "maxSettings", number(0.5) },
        .{ "streamResetRate", number(9) },          .{ "streamResetBurst", number(10) },
        .{ "strictFieldWhitespaceValidation", true_value }, .{ "connectionWindowSize", number(12) },
    });
    try expect_undefined(rt, harness.call("updateOptionsBuffer", &.{options}));
    const options_buffer = try prop(rt, harness.get("binding"), "optionsBuffer");
    try expect_json(rt, try test_runtime.call_value(rt, "Array.from", undefined_value, &.{options_buffer}), "[1,2,3,4,1,6,7,1,1,1,9,10,0,12,16383]");
    const fewer = try obj(rt, &.{ .{ "strictFieldWhitespaceValidation", false_value }, .{ "maxSessionMemory", number(std.math.nan(f64)) } });
    try expect_undefined(rt, harness.call("updateOptionsBuffer", &.{fewer}));
    try expect_json(rt, try test_runtime.call_value(rt, "Array.from", undefined_value, &.{options_buffer}), "[1,2,3,4,1,6,7,1,0,1,9,10,1,12,4352]");
    const wrapped = try obj(rt, &.{ .{ "headerTableSize", number(-1) }, .{ "initialWindowSize", number(4294967296.0 + 5) } });
    try expect_undefined(rt, harness.call("updateSettingsBuffer", &.{wrapped}));
    const settings = http2_util.settings_buffer(rt, harness.state);
    try testing.expectEqual(@as(u32, 4294967295), settings[0]);
    try testing.expectEqual(@as(u32, 5), settings[2]);
    try testing.expectEqual(@as(u32, 5), settings[7]);
}

test "buildNgHeaderString gives node's NgHeaders strings and errors" {
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const valid = harness.get("assertValidPseudoHeader");
    const response = harness.get("assertValidPseudoHeaderResponse");
    const trailer = harness.get("assertValidPseudoHeaderTrailer");
    const sensitive = harness.get("kSensitiveHeaders");
    const headers = try obj(rt, &.{
        .{ ":path", text(rt, "/") },                       .{ "Foo", list(rt, &.{ text(rt, "a"), text(rt, "b") }) },
        .{ "x", number(1) },                               .{ "cookie", list(rt, &.{}) },
        .{ "set-cookie", list(rt, &.{text(rt, "c")}) },
    });
    try object.set_property(rt, headers, sensitive, list(rt, &.{text(rt, "FOO")}));
    try expect_result(rt, harness.call("buildNgHeaderString", &.{ headers, valid, false_value }),
        \\[":path\u0000/\u0000\u0000foo\u0000a\u0000\u0001foo\u0000b\u0000\u0001x\u00001\u0000\u0000set-cookie\u0000c\u0000\u0000",5]
    );
    const flat = list(rt, &.{
        text(rt, ":method"), text(rt, "GET"), text(rt, "A"), text(rt, "1"), text(rt, "b"), undefined_value,
        text(rt, ""), text(rt, "x"), text(rt, "c"), list(rt, &.{ number(2), number(3) }),
    });
    try expect_result(rt, harness.call("buildNgHeaderString", &.{ flat, valid, true_value }),
        \\[":method\u0000GET\u0000\u0000a\u00001\u0000\u0000c\u00002\u0000\u0000c\u00003\u0000\u0000",4]
    );
    const pseudo = "ERR_HTTP2_INVALID_PSEUDOHEADER";
    try expect_thrown(rt, harness.call("buildNgHeaderString", &.{ try obj(rt, &.{.{ ":foo", text(rt, "x") }}), valid }), "TypeError", pseudo, "\":foo\" is an invalid pseudoheader or is used incorrectly");
    try expect_result(rt, harness.call("buildNgHeaderString", &.{ try obj(rt, &.{.{ ":status", text(rt, "200") }}), response }),
        \\[":status\u0000200\u0000\u0000",1]
    );
    try expect_thrown(rt, harness.call("buildNgHeaderString", &.{ try obj(rt, &.{.{ ":path", text(rt, "x") }}), response }), "TypeError", pseudo, "\":path\" is an invalid pseudoheader or is used incorrectly");
    try expect_thrown(rt, harness.call("buildNgHeaderString", &.{ try obj(rt, &.{.{ ":path", text(rt, "x") }}), trailer }), "TypeError", pseudo, "\":path\" is an invalid pseudoheader or is used incorrectly");
    try expect_thrown(rt, harness.call("buildNgHeaderString", &.{ try obj(rt, &.{.{ "bad name", text(rt, "x") }}), valid }), "TypeError", "ERR_INVALID_HTTP_TOKEN", "Header name must be a valid HTTP token [\"bad name\"]");
    try expect_thrown(rt, harness.call("buildNgHeaderString", &.{ try obj(rt, &.{.{ "connection", text(rt, "x") }}), valid }), "TypeError", "ERR_HTTP2_INVALID_CONNECTION_HEADERS", "HTTP/1 Connection specific headers are forbidden: \"connection\"");
    try expect_result(rt, harness.call("buildNgHeaderString", &.{ try obj(rt, &.{ .{ "te", text(rt, "trailers") }, .{ "TE2", text(rt, "x") } }), valid }),
        \\["te\u0000trailers\u0000\u0000te2\u0000x\u0000\u0000",2]
    );
    try expect_thrown(rt, harness.call("buildNgHeaderString", &.{ try obj(rt, &.{.{ "te", text(rt, "gzip") }}), valid }), "TypeError", "ERR_HTTP2_INVALID_CONNECTION_HEADERS", "HTTP/1 Connection specific headers are forbidden: \"te\"");
    const two_types = try obj(rt, &.{.{ "content-type", list(rt, &.{ text(rt, "a"), text(rt, "b") }) }});
    const single = "Header field \"content-type\" must only have a single value";
    try expect_thrown(rt, harness.call("buildNgHeaderString", &.{ two_types, valid, true_value }), "TypeError", "ERR_HTTP2_HEADER_SINGLE_VALUE", single);
    try expect_result(rt, harness.call("buildNgHeaderString", &.{ two_types, valid, false_value }),
        \\["content-type\u0000a\u0000\u0000content-type\u0000b\u0000\u0000",2]
    );
    const repeated = list(rt, &.{ text(rt, "content-type"), text(rt, "a"), text(rt, "Content-Type"), text(rt, "b") });
    try expect_thrown(rt, harness.call("buildNgHeaderString", &.{ repeated, valid, true_value }), "TypeError", "ERR_HTTP2_HEADER_SINGLE_VALUE", single);
    try expect_result(rt, harness.call("buildNgHeaderString", &.{ repeated, valid, false_value }),
        \\["content-type\u0000a\u0000\u0000content-type\u0000b\u0000\u0000",2]
    );
}

test "prepareRequestHeadersObject and prepareRequestHeadersArray fill node's defaults" {
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const session = object.create_plain_object(rt);
    try object.set_property(rt, session, harness.get("kAuthority"), text(rt, "example.org:80"));
    try object.set_property(rt, session, harness.get("kProtocol"), text(rt, "http:"));
    try object.set_property(rt, session, harness.get("kStrictSingleValueFields"), true_value);
    const method = text(rt, "CONNECT");
    try expect_result(rt, harness.call("prepareRequestHeadersObject", &.{ try obj(rt, &.{.{ "x", text(rt, "1") }}), session }),
        \\{"headersObject":{"x":"1",":method":"GET",":authority":"example.org:80",":scheme":"http",":path":"/"},"headersList":[":method\u0000GET\u0000\u0000:authority\u0000example.org:80\u0000\u0000:scheme\u0000http\u0000\u0000:path\u0000/\u0000\u0000x\u00001\u0000\u0000",5],"scheme":"http","authority":"example.org:80","method":"GET"}
    );
    try expect_result(rt, harness.call("prepareRequestHeadersObject", &.{ try obj(rt, &.{ .{ ":method", method }, .{ ":authority", text(rt, "a:1") } }), session }),
        \\{"headersObject":{":method":"CONNECT",":authority":"a:1"},"headersList":[":method\u0000CONNECT\u0000\u0000:authority\u0000a:1\u0000\u0000",2],"authority":"a:1","method":"CONNECT"}
    );
    try expect_thrown(rt, harness.call("prepareRequestHeadersObject", &.{ try obj(rt, &.{.{ ":method", method }}), session }), "Error", "ERR_HTTP2_CONNECT_AUTHORITY", ":authority header is required for CONNECT requests");
    try expect_thrown(rt, harness.call("prepareRequestHeadersObject", &.{ try obj(rt, &.{ .{ ":method", method }, .{ ":authority", text(rt, "a") }, .{ ":scheme", text(rt, "http") } }), session }), "Error", "ERR_HTTP2_CONNECT_SCHEME", "The :scheme header is forbidden for CONNECT requests");
    try expect_thrown(rt, harness.call("prepareRequestHeadersObject", &.{ try obj(rt, &.{ .{ ":method", method }, .{ ":authority", text(rt, "a") }, .{ ":path", text(rt, "/") } }), session }), "Error", "ERR_HTTP2_CONNECT_PATH", "The :path header is forbidden for CONNECT requests");
    try expect_result(rt, harness.call("prepareRequestHeadersObject", &.{ try obj(rt, &.{ .{ ":method", method }, .{ ":authority", text(rt, "a") }, .{ ":protocol", text(rt, "websocket") } }), session }),
        \\{"headersObject":{":method":"CONNECT",":authority":"a",":protocol":"websocket",":scheme":"http",":path":"/"},"headersList":[":method\u0000CONNECT\u0000\u0000:authority\u0000a\u0000\u0000:protocol\u0000websocket\u0000\u0000:scheme\u0000http\u0000\u0000:path\u0000/\u0000\u0000",5],"scheme":"http","authority":"a","method":"CONNECT"}
    );
    const with_host = harness.call("prepareRequestHeadersObject", &.{ try obj(rt, &.{.{ "host", text(rt, "h") }}), session });
    try expect_result(rt, with_host,
        \\{"headersObject":{"host":"h",":method":"GET",":scheme":"http",":path":"/"},"headersList":[":method\u0000GET\u0000\u0000:scheme\u0000http\u0000\u0000:path\u0000/\u0000\u0000host\u0000h\u0000\u0000",4],"scheme":"http","authority":"h","method":"GET"}
    );
    try testing.expectEqual(null_value, try object.get_prototype_of(rt, try prop(rt, with_host.value, "headersObject")));
    const flat = list(rt, &.{ text(rt, "x"), text(rt, "1"), text(rt, ":PATH"), text(rt, "/p") });
    try object.set_property(rt, flat, harness.get("kSensitiveHeaders"), list(rt, &.{text(rt, "x")}));
    const prepared = harness.call("prepareRequestHeadersArray", &.{ flat, session });
    try expect_result(rt, prepared,
        \\{"rawHeaders":[":method","GET",":authority","example.org:80",":scheme","http","x","1",":PATH","/p"],"headersList":[":method\u0000GET\u0000\u0000:authority\u0000example.org:80\u0000\u0000:scheme\u0000http\u0000\u0000:path\u0000/p\u0000\u0000x\u00001\u0000\u0001",5],"scheme":"http","authority":"example.org:80","method":"GET"}
    );
    const raw = try prop(rt, prepared.value, "rawHeaders");
    try expect_json(rt, try object.get_property(rt, raw, harness.get("kSensitiveHeaders")), "[\"x\"]");
    try expect_thrown(rt, harness.call("prepareRequestHeadersArray", &.{ list(rt, &.{ text(rt, ":method"), method }), session }), "Error", "ERR_HTTP2_CONNECT_AUTHORITY", ":authority header is required for CONNECT requests");
    try expect_result(rt, harness.call("prepareRequestHeadersArray", &.{ list(rt, &.{ text(rt, ":method"), method, text(rt, ":authority"), text(rt, "a") }), session }),
        \\{"rawHeaders":[":method","CONNECT",":authority","a"],"headersList":[":method\u0000CONNECT\u0000\u0000:authority\u0000a\u0000\u0000",2],"authority":"a","method":"CONNECT"}
    );
}

test "toHeaderObject, getAuthority, isPayloadMeaningless, sessionName and the asserts" {
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const received = list(rt, &.{
        text(rt, ":status"), text(rt, "200"), text(rt, "cookie"), text(rt, "a"), text(rt, "cookie"), text(rt, "b"),
        text(rt, "set-cookie"), text(rt, "c"), text(rt, "set-cookie"), text(rt, "d"), text(rt, "x"), text(rt, "1"),
        text(rt, "x"), text(rt, "2"), text(rt, "content-type"), text(rt, "t"), text(rt, "content-type"), text(rt, "u"),
    });
    const sensitive = list(rt, &.{text(rt, "x")});
    const headers = harness.call("toHeaderObject", &.{ received, sensitive });
    try expect_result(rt, headers,
        \\{":status":200,"cookie":"a; b","set-cookie":["c","d"],"x":"1, 2","content-type":"t"}
    );
    try testing.expectEqual(null_value, try object.get_prototype_of(rt, headers.value));
    try testing.expectEqual(sensitive, try object.get_property(rt, headers.value, harness.get("kSensitiveHeaders")));
    const odd = harness.call("toHeaderObject", &.{ list(rt, &.{ text(rt, ":status"), text(rt, "204abc") }), undefined_value });
    try testing.expectEqual(number(0), try prop(rt, odd.value, ":status"));
    try expect_result(rt, harness.call("getAuthority", &.{try obj(rt, &.{ .{ ":authority", text(rt, "a") }, .{ "host", text(rt, "h") } })}), "\"a\"");
    try expect_result(rt, harness.call("getAuthority", &.{try obj(rt, &.{.{ "host", text(rt, "h") }})}), "\"h\"");
    try testing.expectEqual(undefined_value, harness.call("getAuthority", &.{object.create_plain_object(rt)}).value);
    const methods = [_]struct { []const u8, Value }{
        .{ "GET", true_value }, .{ "POST", false_value }, .{ "DELETE", true_value }, .{ "HEAD", true_value }, .{ "get", false_value },
    };
    for (methods) |entry| {
        try testing.expectEqual(entry[1], harness.call("isPayloadMeaningless", &.{text(rt, entry[0])}).value);
    }
    try expect_result(rt, harness.call("sessionName", &.{number(0)}), "\"server\"");
    try expect_result(rt, harness.call("sessionName", &.{number(1)}), "\"client\"");
    try expect_result(rt, harness.call("sessionName", &.{number(2)}), "\"<invalid>\"");
    const arg_type = "ERR_INVALID_ARG_TYPE";
    try expect_thrown(rt, harness.call("assertIsObject", &.{ number(1), text(rt, "opt") }), "TypeError", arg_type, "The \"opt\" argument must be of type object. Received type number (1)");
    try expect_thrown(rt, harness.call("assertIsObject", &.{ list(rt, &.{}), text(rt, "opt"), text(rt, "X") }), "TypeError", arg_type, "The \"opt\" argument must be an instance of X. Received an instance of Array");
    try testing.expectEqual(undefined_value, harness.call("assertIsObject", &.{ undefined_value, text(rt, "opt") }).value);
    try expect_thrown(rt, harness.call("assertIsArray", &.{ object.create_plain_object(rt), text(rt, "arr") }), "TypeError", arg_type, "The \"arr\" argument must be an instance of Array. Received an instance of Object");
    const setting = "ERR_HTTP2_INVALID_SETTING_VALUE";
    if (setting_errors_take_max) {
        try expect_thrown(rt, harness.call("assertWithinRange", &.{ text(rt, "n"), number(-1), number(0), number(10) }), "RangeError", setting, "Invalid value for setting \"n\": -1");
        try expect_thrown(rt, harness.call("assertWithinRange", &.{ text(rt, "n"), text(rt, "5") }), "RangeError", setting, "Invalid value for setting \"n\": 5");
        const range = harness.call("assertWithinRange", &.{ text(rt, "n"), number(11), number(0), number(10) });
        try testing.expectEqual(number(11), try prop(rt, range.thrown, "actual"));
        try testing.expectEqual(number(10), try prop(rt, range.thrown, "max"));
    }
    try testing.expectEqual(undefined_value, harness.call("assertWithinRange", &.{ text(rt, "n"), number(5) }).value);
    // The wrapped asserts have node's form: wrappedFn of no parameters, holding the
    // anonymous arrow as withoutStackTrace.
    const assert_is_object = harness.get("assertIsObject");
    try expect_text(rt, try prop(rt, assert_is_object, "name"), "wrappedFn");
    try testing.expectEqual(number(0), try prop(rt, assert_is_object, "length"));
    const inner = try prop(rt, assert_is_object, "withoutStackTrace");
    try expect_text(rt, try prop(rt, inner, "name"), "");
    try testing.expectEqual(number(3), try prop(rt, inner, "length"));
    try testing.expectEqual(number(2), try prop(rt, try prop(rt, harness.get("assertWithinRange"), "withoutStackTrace"), "length"));
    try testing.expectEqual(number(10), harness.get("MAX_ADDITIONAL_SETTINGS"));
    try testing.expectEqual(number(3), try prop(rt, harness.get("buildNgHeaderString"), "length"));
}

//
// A session handle's methods for the getters' test: each writes the binding's buffers as
// node's Http2Session methods would.
//
fn local_settings(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    const buffer = http2_util.settings_buffer(rt, node_shared.state_of(call));
    const values = [_]u32{ 1, 0, 3, 4, 5, 6, 1 };
    @memcpy(buffer[0..7], &values);
    buffer[8] = 1;
    buffer[9] = 77;
    buffer[10] = 88;
    return undefined_value;
}

fn remote_settings(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    http2_util.settings_buffer(rt, node_shared.state_of(call))[8] = 0;
    return undefined_value;
}

fn refresh_session(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    for (http2_util.session_state(rt, node_shared.state_of(call)), 0..) |*slot, index| {
        slot.* = @as(f64, @floatFromInt(index)) * 1.5;
    }
    return undefined_value;
}

fn refresh_stream(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    for (http2_util.stream_state(rt, node_shared.state_of(call)), 0..) |*slot, index| {
        slot.* = @as(f64, @floatFromInt(index)) + 0.25;
    }
    return undefined_value;
}

test "getSettings, getSessionState and getStreamState read the handle's buffers" {
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const handle = object.create_plain_object(rt);
    _ = node_shared.define_method_on(rt, handle, "localSettings", local_settings, 0, harness.state, false);
    _ = node_shared.define_method_on(rt, handle, "remoteSettings", remote_settings, 0, harness.state, false);
    _ = node_shared.define_method_on(rt, handle, "refreshState", refresh_session, 0, harness.state, false);
    try expect_result(rt, harness.call("getSettings", &.{ handle, false_value }),
        \\{"headerTableSize":1,"enablePush":false,"initialWindowSize":3,"maxFrameSize":4,"maxConcurrentStreams":5,"maxHeaderListSize":6,"maxHeaderSize":6,"enableConnectProtocol":true,"customSettings":{"77":88}}
    );
    try expect_result(rt, harness.call("getSettings", &.{ handle, true_value }),
        \\{"headerTableSize":1,"enablePush":false,"initialWindowSize":3,"maxFrameSize":4,"maxConcurrentStreams":5,"maxHeaderListSize":6,"maxHeaderSize":6,"enableConnectProtocol":true}
    );
    try expect_result(rt, harness.call("getSessionState", &.{handle}),
        \\{"effectiveLocalWindowSize":0,"effectiveRecvDataLength":1.5,"nextStreamID":3,"localWindowSize":4.5,"lastProcStreamID":6,"remoteWindowSize":7.5,"outboundQueueSize":9,"deflateDynamicTableSize":10.5,"inflateDynamicTableSize":12}
    );
    const stream = object.create_plain_object(rt);
    _ = node_shared.define_method_on(rt, stream, "refreshState", refresh_stream, 0, harness.state, false);
    try expect_result(rt, harness.call("getStreamState", &.{stream}),
        \\{"state":0.25,"weight":1.25,"sumDependencyWeight":2.25,"localClose":3.25,"remoteClose":4.25,"localWindowSize":5.25}
    );
    const readable = try obj(rt, &.{ .{ "readableLength", number(10) }, .{ "readableEncoding", null_value } });
    try testing.expectEqual(number(10), harness.call("getQueuedDataSize", &.{readable}).value);
    const decoding = try obj(rt, &.{ .{ "readableLength", number(10) }, .{ "readableEncoding", text(rt, "utf8") } });
    try testing.expectEqual(number(33), harness.call("getQueuedDataSize", &.{decoding}).value);
}

test "NghttpError, the symbols, the validators and checkIsHttpToken" {
    var harness: Harness = undefined;
    try harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const nghttp_error = harness.get("NghttpError");
    try expect_text(rt, try prop(rt, nghttp_error, "name"), "NghttpError");
    try testing.expectEqual(number(2), try prop(rt, nghttp_error, "length"));
    const made = try function.construct(rt, nghttp_error, &.{number(-505)}, nghttp_error);
    try expect_text(rt, try prop(rt, made, "message"), "Protocol error");
    try expect_text(rt, try prop(rt, made, "code"), "ERR_HTTP2_ERROR");
    try testing.expectEqual(number(-505), try prop(rt, made, "errno"));
    try expect_text(rt, try prop(rt, made, "name"), "Error");
    try expect_json(rt, try test_runtime.call_value(rt, "Object.keys", undefined_value, &.{made}), "[\"code\",\"errno\"]");
    try expect_text(rt, try node_shared.call_method(rt, made, "toString", &.{}), "Error [ERR_HTTP2_ERROR]: Protocol error");
    const error_prototype = runtime_state.intrinsic(rt, .error_prototype);
    try testing.expectEqual(error_prototype, try object.get_prototype_of(rt, try prop(rt, nghttp_error, "prototype")));
    const custom = try function.construct(rt, nghttp_error, &.{ number(-505), text(rt, "ERR_HTTP2_TOO_MANY_INVALID_FRAMES") }, nghttp_error);
    try expect_text(rt, try prop(rt, custom, "message"), "Too many invalid HTTP/2 frames");
    try expect_text(rt, try node_shared.call_method(rt, custom, "toString", &.{}), "Error [ERR_HTTP2_TOO_MANY_INVALID_FRAMES]: Too many invalid HTTP/2 frames");
    try testing.expect(harness.call("NghttpError", &.{number(-505)}) == .thrown);
    const symbols = [_]struct { []const u8, []const u8 }{
        .{ "kAuthority", "Symbol(authority)" },           .{ "kSensitiveHeaders", "Symbol(sensitiveHeaders)" },
        .{ "kStrictSingleValueFields", "Symbol(strictSingleValueFields)" }, .{ "kSocket", "Symbol(socket)" },
        .{ "kProtocol", "Symbol(protocol)" },             .{ "kProxySocket", "Symbol(proxySocket)" },
        .{ "kRequest", "Symbol(request)" },               .{ "kConsumeInbound", "Symbol(consumeInbound)" },
    };
    for (symbols) |entry| {
        const described = try test_runtime.call_value(rt, "String", undefined_value, &.{harness.get(entry[0])});
        try expect_text(rt, described, entry[1]);
    }
    const range = "ERR_OUT_OF_RANGE";
    try expect_thrown(rt, harness.call("validateInt32", &.{ number(1.5), text(rt, "x") }), "RangeError", range, "The value of \"x\" is out of range. It must be an integer. Received 1.5");
    try expect_thrown(rt, harness.call("validateInt32", &.{ text(rt, "1"), text(rt, "x") }), "TypeError", "ERR_INVALID_ARG_TYPE", "The \"x\" argument must be of type number. Received type string ('1')");
    try expect_thrown(rt, harness.call("validateInt32", &.{ number(5), text(rt, "x"), number(6), number(7) }), "RangeError", range, "The value of \"x\" is out of range. It must be >= 6 && <= 7. Received 5");
    try expect_thrown(rt, harness.call("validateInt32", &.{ number(2147483648), text(rt, "x") }), "RangeError", range, "The value of \"x\" is out of range. It must be >= -2147483648 && <= 2147483647. Received 2147483648");
    try expect_thrown(rt, harness.call("validateUint32", &.{ number(-1), text(rt, "x") }), "RangeError", range, "The value of \"x\" is out of range. It must be >= 0 && <= 4294967295. Received -1");
    try expect_thrown(rt, harness.call("validateUint32", &.{ number(0), text(rt, "x"), true_value }), "RangeError", range, "The value of \"x\" is out of range. It must be >= 1 && <= 4294967295. Received 0");
    try testing.expectEqual(undefined_value, harness.call("validateUint32", &.{ number(4294967295), text(rt, "x") }).value);
    const uint32 = [_]struct { Value, Value }{
        .{ number(1), true_value },          .{ number(-1), false_value }, .{ text(rt, "1"), false_value },
        .{ number(4294967295), true_value }, .{ number(1.5), false_value }, .{ number(-0.0), true_value },
    };
    for (uint32) |entry| {
        try testing.expectEqual(entry[1], harness.call("isUint32", &.{entry[0]}).value);
    }
    try expect_result(rt, harness.call("validateLinkHeaderValue", &.{text(rt, "</a.css>; rel=preload; as=style")}), "\"</a.css>; rel=preload; as=style\"");
    try expect_result(rt, harness.call("validateLinkHeaderValue", &.{list(rt, &.{ text(rt, "</a>; rel=preload"), text(rt, "<b>") })}), "\"</a>; rel=preload, <b>\"");
    try expect_result(rt, harness.call("validateLinkHeaderValue", &.{list(rt, &.{})}), "\"\"");
    const link = "ERR_INVALID_ARG_VALUE";
    try expect_thrown(rt, harness.call("validateLinkHeaderValue", &.{text(rt, "bad")}), "TypeError", link, "The argument 'hints' must be an array or string of format \"</styles.css>; rel=preload; as=style\". Received 'bad'");
    try expect_thrown(rt, harness.call("validateLinkHeaderValue", &.{list(rt, &.{ text(rt, "<a>"), number(5) })}), "TypeError", link, "The argument 'hints' must be an array or string of format \"</styles.css>; rel=preload; as=style\". Received 5");
    try expect_thrown(rt, harness.call("validateLinkHeaderValue", &.{number(5)}), "TypeError", link, "The argument 'hints' must be an array or string of format \"</styles.css>; rel=preload; as=style\". Received 5");
    try expect_thrown(rt, harness.call("validateLinkHeaderValue", &.{list(rt, &.{ text(rt, "<a>; x=\"y\""), text(rt, "<b>; q=\"z") })}), "TypeError", link, "The argument 'hints' must be an array or string of format \"</styles.css>; rel=preload; as=style\". Received '<b>; q=\"z'");
    const tokens = [_]struct { []const u8, Value }{
        .{ "abc", true_value },           .{ "", false_value },           .{ "a b", false_value },
        .{ "abcdefghijklm", true_value }, .{ "abcdefghij:", false_value }, .{ "\xe9", false_value },
    };
    for (tokens) |entry| {
        try testing.expectEqual(entry[1], harness.call("checkIsHttpToken", &.{text(rt, entry[0])}).value);
    }
    try testing.expectEqual(true_value, harness.call("checkIsHttpToken", &.{number(5)}).value);
}
