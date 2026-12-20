//
// Tests node-fetch-headers.zig and node-webidl.zig against a full runtime: the HeadersList
// operations, the Headers class with its guard, sorted iteration and Set-Cookie values, and
// the Web IDL conversions and errors undici gives.
//

const std = @import("std");
const define = @import("define.zig");
const function = @import("../function.zig");
const headers_module = @import("node-fetch-headers.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");
const webidl = @import("node-webidl.zig");

const testing = std.testing;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;

fn text(rt: *Runtime, bytes: []const u8) Value {
    return string.string_from_latin1(rt, bytes);
}

fn property(rt: *Runtime, target: Value, name: []const u8) !Value {
    return object.get_property(rt, target, define.key_of(rt, name));
}

//
// The thrown error's message, clearing the pending exception.
//
fn take_message(rt: *Runtime) !Value {
    const thrown = rt.pending_exception;
    rt.pending_exception = value_module.undefined_value;
    return property(rt, thrown, "message");
}

//
// Makes the module state with the Headers class, with util's types standing in from a
// small object whose isProxy says no.
//
fn make_state(rt: *Runtime) !Value {
    const state = node_shared.make_state(rt);
    const types = object.create_plain_object(rt);
    const is_proxy = define.create_function(rt, never, text(rt, "isProxy"), 1);
    try node_shared.set_property(rt, types, "isProxy", is_proxy);
    node_shared.state_set(rt, state, "types", types);
    _ = try headers_module.create_headers_class(rt, state);
    return state;
}

fn never(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = rt;
    _ = call;
    return value_module.false_value;
}

test "a HeadersList joins repeated names, keeps Set-Cookie values and sorts by name" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const list = try headers_module.make_list(rt);
    try headers_module.list_append(rt, list, text(rt, "X-B"), text(rt, "1"), false);
    try headers_module.list_append(rt, list, text(rt, "x-b"), text(rt, "2"), false);
    try headers_module.list_append(rt, list, text(rt, "Cookie"), text(rt, "a=1"), false);
    try headers_module.list_append(rt, list, text(rt, "cookie"), text(rt, "b=2"), false);
    try headers_module.list_append(rt, list, text(rt, "Set-Cookie"), text(rt, "s=1"), false);
    try headers_module.list_append(rt, list, text(rt, "set-cookie"), text(rt, "s=2"), false);
    try testing.expect(string.equals_latin1(rt, try headers_module.list_get_text(rt, list, "x-b"), "1, 2"));
    try testing.expect(string.equals_latin1(rt, try headers_module.list_get_text(rt, list, "cookie"), "a=1; b=2"));
    try testing.expectEqual(value_module.null_value, try headers_module.list_get_text(rt, list, "absent"));
    const sorted = try headers_module.sort_and_combine(rt, list);
    try testing.expectEqual(@as(u64, 4), try node_shared.array_length(rt, sorted));
    const first = try node_shared.array_at(rt, sorted, 0);
    try testing.expect(string.equals_latin1(rt, try node_shared.array_at(rt, first, 0), "cookie"));
    const second = try node_shared.array_at(rt, sorted, 1);
    try testing.expect(string.equals_latin1(rt, try node_shared.array_at(rt, second, 1), "s=1"));
    try testing.expectEqual(sorted, try headers_module.sort_and_combine(rt, list));
    const entries = try headers_module.list_entries_list(rt, list);
    try testing.expectEqual(@as(u64, 4), try node_shared.array_length(rt, entries));
    try headers_module.list_set(rt, list, text(rt, "set-cookie"), text(rt, "only"), true);
    const cookies = try property(rt, list, "cookies");
    try testing.expectEqual(@as(u64, 1), try node_shared.array_length(rt, cookies));
    try headers_module.list_delete(rt, list, text(rt, "SET-COOKIE"), false);
    try testing.expectEqual(value_module.null_value, try property(rt, list, "cookies"));
    try testing.expect(!try headers_module.list_contains(rt, list, text(rt, "set-cookie"), true));
    const copied = try headers_module.copy_list(rt, list);
    try headers_module.list_clear(rt, list);
    try testing.expect(try headers_module.list_contains(rt, copied, text(rt, "X-B"), false));
    try testing.expect(!try headers_module.list_contains(rt, list, text(rt, "x-b"), true));
}

test "header values are normalized and checked as fetch checks them" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try testing.expect(string.equals_latin1(rt, headers_module.header_value_normalize(rt, text(rt, " \t a b \r\n")), "a b"));
    try testing.expect(headers_module.is_valid_header_name(rt, text(rt, "X-Custom_1.~")));
    try testing.expect(!headers_module.is_valid_header_name(rt, text(rt, "bad name")));
    try testing.expect(!headers_module.is_valid_header_name(rt, text(rt, "")));
    try testing.expect(headers_module.is_valid_header_value(rt, text(rt, "a b")));
    try testing.expect(!headers_module.is_valid_header_value(rt, text(rt, " a")));
    try testing.expect(!headers_module.is_valid_header_value(rt, text(rt, "a\x00b")));
}

test "Headers guards, brand checks and its argument errors" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const class = try node_shared.state_get(rt, state, "Headers");
    const init = object.create_plain_object(rt);
    try node_shared.set_property(rt, init, "Accept", text(rt, " text/html "));
    const headers = try function.construct(rt, class, &.{init}, class);
    try testing.expect(try headers_module.is_headers(rt, state, headers));
    const get = try property(rt, headers, "get");
    try testing.expect(string.equals_latin1(rt, try function.call(rt, get, headers, &.{text(rt, "accept")}), "text/html"));
    try testing.expectError(error.Thrown, function.call(rt, get, headers, &.{}));
    try testing.expect(string.equals_latin1(rt, try take_message(rt), "Headers.get: 1 argument required, but 0 found."));
    try testing.expectError(error.Thrown, function.call(rt, get, init, &.{text(rt, "a")}));
    try testing.expect(string.equals_latin1(rt, try take_message(rt), "Illegal invocation"));
    try headers_module.set_guard(rt, state, headers, "immutable");
    const append = try property(rt, headers, "append");
    try testing.expectError(error.Thrown, function.call(rt, append, headers, &.{ text(rt, "a"), text(rt, "b") }));
    try testing.expect(string.equals_latin1(rt, try take_message(rt), "immutable"));
    try testing.expectError(error.Thrown, function.construct(rt, class, &.{value_module.from_number(5)}, class));
    try testing.expect(string.equals_latin1(rt, try take_message(rt), "Headers constructor: Argument 1 could not be converted to one of: sequence<sequence<ByteString>>, record<ByteString, ByteString>."));
    const empty = try headers_module.construct_empty(rt, state);
    try testing.expect(try headers_module.is_headers(rt, state, empty));
    try headers_module.set_list(rt, state, empty, try headers_module.make_list(rt));
    try testing.expect(value_module.is_object(try headers_module.get_list(rt, state, empty)));
}

test "the Web IDL conversions throw undici's messages" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try testing.expectError(error.Thrown, webidl.byte_string(rt, string.string_from_utf16(rt, &.{ 'a', 0x100 }), "P", "x"));
    try testing.expect(string.equals_latin1(rt, try take_message(rt), "Cannot convert argument to a ByteString because the character at index 1 has a value of 256 which is greater than 255."));
    try testing.expectError(error.Thrown, webidl.argument_length_check(rt, 1, 2, "Ctx"));
    try testing.expect(string.equals_latin1(rt, try take_message(rt), "Ctx: 2 arguments required, but only 1 found."));
    try webidl.argument_length_check(rt, 2, 2, "Ctx");
    try testing.expectError(error.Thrown, webidl.sequence(rt, value_module.from_number(1), "P", "arg", null, webidl.byte_string_converter));
    try testing.expect(string.equals_latin1(rt, try take_message(rt), "P: arg (1) is not iterable."));
    try testing.expectError(error.Thrown, webidl.check_dictionary(rt, value_module.from_number(3), "P"));
    try testing.expect(string.equals_latin1(rt, try take_message(rt), "P: Expected 3 to be one of: Null, Undefined, Object."));
    try testing.expectError(error.Thrown, webidl.check_allowed(rt, text(rt, "x"), "P", &.{ "a", "b" }));
    try testing.expect(string.equals_latin1(rt, try take_message(rt), "P: x is not an accepted type. Expected one of a, b."));
    try testing.expectError(error.Thrown, @as(runtime_state.Thrown!void, webidl.illegal_constructor(rt)));
    try testing.expect(string.equals_latin1(rt, try take_message(rt), "TypeError: Illegal constructor"));
    try testing.expect(string.equals_latin1(rt, try webidl.dom_string(rt, value_module.from_number(1.5), "P", "a"), "1.5"));
    try testing.expectEqualStrings("Undefined", webidl.type_value_name(value_module.undefined_value));
    try testing.expect(webidl.string_contains_unit(rt, text(rt, "a\nb"), '\n'));
    const well_formed = try webidl.usv_string(rt, string.string_from_utf16(rt, &.{ 'a', 0xd800 }));
    const units = string.units_of(rt, well_formed);
    try testing.expectEqual(@as(usize, 2), string.units_length(units));
    try testing.expectEqual(@as(u16, 0xfffd), string.unit_at(units, 1));
}
