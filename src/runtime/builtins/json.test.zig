//
// Tests of json.zig.
//

const std = @import("std");
const test_runtime = @import("../test-runtime.zig");
const array = @import("../array.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const json = @import("json.zig");
const object = @import("../object.zig");
const platform_module = @import("../platform.zig");
const realm = @import("../realm.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");

const testing = std.testing;

const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;


//
// Makes a runtime on the host for one test.
//
pub fn create_test_runtime(platform: *platform_module.Platform) *Runtime {
    test_runtime.init_host_platform(platform);
    return realm.create_runtime(platform, @frameAddress());
}

//
// Calls a native body with arguments and `this` undefined.
//
pub fn call_body(rt: *Runtime, comptime body: define.NativeBody, arguments: []const Value) runtime_state.Thrown!Value {
    const call: NativeCall = .{
        .callee = value_module.undefined_value,
        .this = value_module.undefined_value,
        .arguments = arguments,
        .new_target = value_module.undefined_value,
    };
    return body(rt, &call);
}

//
// Parses ASCII JSON text.
//
pub fn parse_text(rt: *Runtime, text: []const u8) runtime_state.Thrown!Value {
    return call_body(rt, json.parse, &.{string.string_from_latin1(rt, text)});
}

//
// Checks that stringify writes `expected` for the arguments.
//
pub fn expect_stringify(rt: *Runtime, expected: []const u8, arguments: []const Value) !void {
    const result = try call_body(rt, json.stringify, arguments);
    try testing.expect(string.equals_latin1(rt, result, expected));
}

//
// Checks that parsing the text throws, and drops the exception.
//
pub fn expect_parse_error(rt: *Runtime, text: []const u8) !void {
    try testing.expectError(error.Thrown, parse_text(rt, text));
    rt.pending_exception = value_module.undefined_value;
}

test "parse reads every kind of JSON value and round-trips through stringify" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const text = " {\"a\":[1,-2.5e1,0,true,false,null],\"b\":\"x\\\"\\\\\\/\\b\\f\\n\\r\\t\\u00e9\",\"c\":{}," ++
        "\"d\":[],\"a\":[0.5E+1]} ";
    const parsed = try parse_text(rt, text);
    try expect_stringify(rt, "{\"a\":[5],\"b\":\"x\\\"\\\\/\\b\\f\\n\\r\\t\xe9\",\"c\":{},\"d\":[]}", &.{parsed});
}

test "parse rejects text JSON does not allow" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const bad = [_][]const u8{
        "",       "{a:1}", "[1,]",  "01",       "1.",      ".5",   "-",       "1e",  "tru",
        "nul",    "[1 2]", "{\"a\" 1}", "{\"a\":1 \"b\":2}", "\"\\x\"", "\"\\u12\"", "\"",
        "\"\\",   "\"\t\"", "[",    "{",        "{\"a\":1", "1 2",  "+1",      "{\"a\":1,}",
    };
    for (bad) |text| {
        try expect_parse_error(rt, text);
    }
}

test "parse calls the reviver innermost first and deletes undefined results" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const reviver = define.create_function(rt, drop_b, string.string_from_latin1(rt, "r"), 2);
    const text = string.string_from_latin1(rt, "{\"a\":[1,{\"b\":2}],\"b\":3}");
    const parsed = try call_body(rt, json.parse, &.{ text, reviver });
    try expect_stringify(rt, "{\"a\":[1,{}]}", &.{parsed});
}

test "parse with a reviver reads the record of every element of a long array" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const reviver = define.create_function(rt, drop_b, string.string_from_latin1(rt, "r"), 2);
    const text = string.string_from_latin1(rt, "[1,2,3,4,5,{\"b\":6,\"c\":7}]");
    const parsed = try call_body(rt, json.parse, &.{ text, reviver });
    try expect_stringify(rt, "[1,2,3,4,5,{\"c\":7}]", &.{parsed});
}

//
// A reviver that drops every property named "b".
//
pub fn drop_b(rt: *Runtime, call: *const NativeCall) runtime_state.Thrown!Value {
    if (string.equals_latin1(rt, define.argument(call, 0), "b")) {
        return value_module.undefined_value;
    }
    return define.argument(call, 1);
}

//
// A replacer that drops numbers.
//
pub fn drop_numbers(rt: *Runtime, call: *const NativeCall) runtime_state.Thrown!Value {
    _ = rt;
    if (value_module.is_number(define.argument(call, 1))) {
        return value_module.undefined_value;
    }
    return define.argument(call, 1);
}

test "stringify writes primitives, escapes strings and skips values without a JSON form" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    try expect_stringify(rt, "null", &.{value_module.null_value});
    try expect_stringify(rt, "true", &.{value_module.true_value});
    try expect_stringify(rt, "false", &.{value_module.false_value});
    try expect_stringify(rt, "null", &.{value_module.from_number(std.math.inf(f64))});
    try expect_stringify(rt, "1e+21", &.{value_module.from_number(1e21)});
    const units = [_]u16{ 0x01, 0xD800, 0xD83D, 0xDE00, 0xDFFF, 'a' };
    const result = try call_body(rt, json.stringify, &.{string.string_from_utf16(rt, &units)});
    const expected = [_]u16{ '"', '\\', 'u', '0', '0', '0', '1', '\\', 'u', 'd', '8', '0', '0', 0xD83D, 0xDE00, '\\', 'u', 'd', 'f', 'f', 'f', 'a', '"' };
    try testing.expect(string.equals(rt, result, string.string_from_utf16(rt, &expected)));
    const skipped = try call_body(rt, json.stringify, &.{value_module.undefined_value});
    try testing.expectEqual(value_module.undefined_value, skipped);
}

test "stringify indents, follows a property list and calls a replacer" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const parsed = try parse_text(rt, "{\"a\":[1,{}],\"b\":{\"c\":\"d\"},\"e\":[]}");
    const two = value_module.from_number(2);
    try expect_stringify(rt, "{\n  \"a\": [\n    1,\n    {}\n  ],\n  \"b\": {\n    \"c\": \"d\"\n  },\n  \"e\": []\n}", &.{ parsed, value_module.null_value, two });
    const dash = string.string_from_latin1(rt, "--------------");
    try expect_stringify(rt, "{\n----------\"e\": []\n}", &.{ try parse_text(rt, "{\"e\":[]}"), value_module.null_value, dash });
    const list = array.create_array(rt, 0);
    array.append(rt, list, string.string_from_latin1(rt, "b"));
    array.append(rt, list, value_module.from_number(1));
    array.append(rt, list, string.string_from_latin1(rt, "b"));
    array.append(rt, list, value_module.true_value);
    try expect_stringify(rt, "{\"b\":{}}", &.{ parsed, list });
    const replacer = define.create_function(rt, drop_numbers, string.string_from_latin1(rt, "r"), 2);
    try expect_stringify(rt, "{\"a\":[null,{}],\"b\":{\"c\":\"d\"},\"e\":[]}", &.{ parsed, replacer });
}

test "stringify throws on cycles and BigInts" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const cyclic = object.create_plain_object(rt);
    try object.set_property(rt, cyclic, define.key_of(rt, "self"), cyclic);
    try testing.expectError(error.Thrown, call_body(rt, json.stringify, &.{cyclic}));
    rt.pending_exception = value_module.undefined_value;
    try testing.expect(errors.is_error(cyclic) == false);
}

//
// A toJSON method that returns the key it was given.
//
pub fn key_to_json(rt: *Runtime, call: *const NativeCall) runtime_state.Thrown!Value {
    _ = rt;
    return define.argument(call, 0);
}

test "stringify unwraps wrapper objects, calls toJSON and skips non-enumerable properties" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const list = array.create_array(rt, 0);
    array.append(rt, list, conversions.create_wrapper(rt, value_module.from_number(3)));
    array.append(rt, list, conversions.create_wrapper(rt, string.string_from_latin1(rt, "s")));
    array.append(rt, list, conversions.create_wrapper(rt, value_module.false_value));
    const space = conversions.create_wrapper(rt, value_module.from_number(1));
    try expect_stringify(rt, "[\n 3,\n \"s\",\n false\n]", &.{ list, value_module.null_value, space });
    const holder = object.create_plain_object(rt);
    const inner = object.create_plain_object(rt);
    const to_json = define.create_function(rt, key_to_json, string.string_from_latin1(rt, "toJSON"), 1);
    try object.set_property(rt, inner, define.key_of(rt, "toJSON"), to_json);
    try object.set_property(rt, holder, define.key_of(rt, "k"), inner);
    object.define_property_with_attributes(rt, holder, define.key_of(rt, "hidden"), inner, 0);
    try expect_stringify(rt, "{\"k\":\"k\"}", &.{holder});
}

test "hex_value reads hexadecimal digits" {
    try testing.expectEqual(@as(?u16, 10), json.hex_value('a'));
    try testing.expectEqual(@as(?u16, 15), json.hex_value('F'));
    try testing.expectEqual(@as(?u16, 9), json.hex_value('9'));
    try testing.expectEqual(@as(?u16, null), json.hex_value('g'));
}

//
// Checks that JSON.rawJSON throws a SyntaxError for the text, and drops the exception.
//
pub fn expect_raw_json_error(rt: *Runtime, text: []const u8) !void {
    try testing.expectError(error.Thrown, call_body(rt, json.raw_json, &.{string.string_from_latin1(rt, text)}));
    try testing.expect(errors.is_error(rt.pending_exception));
    rt.pending_exception = value_module.undefined_value;
}

test "rawJSON takes one JSON primitive, isRawJSON knows its objects and stringify writes them as they are" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const raw = try call_body(rt, json.raw_json, &.{string.string_from_latin1(rt, "1e1000")});
    try testing.expectEqual(value_module.true_value, try call_body(rt, json.is_raw_json, &.{raw}));
    try testing.expectEqual(value_module.false_value, try call_body(rt, json.is_raw_json, &.{object.create_plain_object(rt)}));
    try testing.expectEqual(value_module.false_value, try call_body(rt, json.is_raw_json, &.{}));
    try expect_stringify(rt, "1e1000", &.{raw});
    const list = array.create_array_from(rt, &.{ raw, try call_body(rt, json.raw_json, &.{string.string_from_latin1(rt, "\"x\"")}) });
    try expect_stringify(rt, "[1e1000,\"x\"]", &.{list});
    const from_number = try call_body(rt, json.raw_json, &.{value_module.from_number(12)});
    try expect_stringify(rt, "12", &.{from_number});
    for ([_][]const u8{ "", " 1", "1 ", "\t1", "1\n", "{}", "[1]", "1x", "nul", "\"a" }) |text| {
        try expect_raw_json_error(rt, text);
    }
    try testing.expect(json.is_json_white_space('\r'));
    try testing.expect(!json.is_json_white_space('a'));
}

test "stringify throws on a revoked proxy as the replacer or a value" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const target = array.create_array(rt, 0);
    const pair = try test_runtime.call_value(rt, "Proxy.revocable", value_module.undefined_value, &.{ target, object.create_plain_object(rt) });
    const proxy = try object.get_property(rt, pair, object.key_from_bytes(rt, "proxy"));
    const revoke = try object.get_property(rt, pair, object.key_from_bytes(rt, "revoke"));
    _ = try test_runtime.call_value(rt, "Function.prototype.call", revoke, &.{});
    const one = value_module.from_number(1);
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "JSON.stringify", value_module.undefined_value, &.{ one, proxy }), "TypeError");
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "JSON.stringify", value_module.undefined_value, &.{proxy}), "TypeError");
}

//
// A replacer (two arguments) or reviver (three) that deletes this.b when it visits "a", and gives "<replaced>" for a
// "b" whose value is undefined.
//
fn delete_b_on_a(rt: *Runtime, callee: Value, this: Value, argument_count: u64, arguments: [*]const Value, new_target: Value) callconv(.c) Value {
    _ = .{ callee, new_target };
    std.debug.assert(argument_count >= 2);
    const key = arguments[0];
    if (string.equals_latin1(rt, key, "a")) {
        _ = object.delete(rt, this, object.key_from_bytes(rt, "b")) catch unreachable;
    }
    if (string.equals_latin1(rt, key, "b") and arguments[1] == value_module.undefined_value) {
        return test_runtime.text(rt, "<replaced>");
    }
    return arguments[1];
}

test "stringify and parse visit the keys that were enumerable before a callback deleted one" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const callback = function.create_native_function(rt, &delete_b_on_a, function.native_name(rt, "callback"), 2, .{});
    const undefined_value = value_module.undefined_value;

    // stringify still serializes b after the replacer deleted it, as undefined.
    const target = object.create_plain_object(rt);
    try object.set_property(rt, target, object.key_from_bytes(rt, "a"), value_module.from_number(1));
    try object.set_property(rt, target, object.key_from_bytes(rt, "b"), value_module.from_number(2));
    try test_runtime.expect_text(rt, test_runtime.call(rt, "JSON.stringify", undefined_value, &.{ target, callback }), "{\"a\":1,\"b\":\"<replaced>\"}");

    // parse revives b after the reviver deleted it, reading it from the prototype.
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    try object.set_property(rt, object_prototype, object.key_from_bytes(rt, "b"), value_module.from_number(3));
    const parsed = try test_runtime.call_value(rt, "JSON.parse", undefined_value, &.{ test_runtime.text(rt, "{\"a\":1,\"b\":2}"), callback });
    _ = try object.delete(rt, object_prototype, object.key_from_bytes(rt, "b"));
    try test_runtime.expect_value(test_runtime.call(rt, "Object.hasOwn", undefined_value, &.{ parsed, test_runtime.text(rt, "b") }), value_module.true_value);
    try test_runtime.expect_number(test_runtime.outcome_of(rt, object.get_property(rt, parsed, object.key_from_bytes(rt, "b"))), 3);
}

//
// A reviver that returns the source text its context gives, or the value when it gives none. On
// the key "a" it also replaces the holder's "b" with [9], so "b" loses its parse record.
//
pub fn source_or_value(rt: *Runtime, call: *const NativeCall) runtime_state.Thrown!Value {
    const context = define.argument(call, 2);
    std.debug.assert(value_module.is_object(context));
    if (string.equals_latin1(rt, define.argument(call, 0), "a") and value_module.is_object(call.this)) {
        const replacement = array.create_array(rt, 0);
        array.append(rt, replacement, value_module.from_number(9));
        try object.set_property(rt, call.this, object.key_from_bytes(rt, "b"), replacement);
    }
    const source = try object.get_property(rt, context, object.key_from_bytes(rt, "source"));
    if (source != value_module.undefined_value) {
        return source;
    }
    return define.argument(call, 1);
}

test "parse gives the reviver the source text of each primitive it has not replaced" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const reviver = define.create_function(rt, source_or_value, string.string_from_latin1(rt, "r"), 3);

    const text = string.string_from_latin1(rt, "[1.0, {\"x\": -2e0, \"x\": \"y\"}, [true, null]]");
    const parsed = try call_body(rt, json.parse, &.{ text, reviver });
    try expect_stringify(rt, "[\"1.0\",{\"x\":\"\\\"y\\\"\"},[\"true\",\"null\"]]", &.{parsed});

    // The reviver replaced "b" while reviving "a", so its elements get no source.
    const replaced = string.string_from_latin1(rt, "{\"a\": 1E0, \"b\": [2.50]}");
    const revived = try call_body(rt, json.parse, &.{ replaced, reviver });
    try expect_stringify(rt, "{\"a\":\"1E0\",\"b\":[9]}", &.{revived});

    // A primitive at the top gets its source too.
    const top = try call_body(rt, json.parse, &.{ string.string_from_latin1(rt, " 10.00 "), reviver });
    try testing.expect(string.equals_latin1(rt, top, "10.00"));
}

test "create_parse_record keeps its parts and record_part reads them" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const source = string.string_from_latin1(rt, "1.50");
    const record = json.create_parse_record(rt, value_module.from_number(1.5), source, value_module.undefined_value, value_module.undefined_value);
    try testing.expectEqual(@as(u64, 4), array.length_of(record));
    try testing.expectEqual(value_module.from_number(1.5), json.record_part(rt, record, json.parse_record.value));
    try testing.expect(string.equals_latin1(rt, json.record_part(rt, record, json.parse_record.source), "1.50"));
    try testing.expectEqual(value_module.undefined_value, json.record_part(rt, record, json.parse_record.elements));
    try testing.expectEqual(value_module.undefined_value, json.record_part(rt, record, json.parse_record.entries));
}
