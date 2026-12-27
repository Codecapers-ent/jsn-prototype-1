//
// Tests node-util-types.zig: the checks of what kind of built-in object a value is,
// their names and lengths, the checks object's key order, and the typed array checks
// reading %TypedArray%.prototype's Symbol.toStringTag getter.
//

const std = @import("std");
const node_util_types = @import("node-util-types.zig");
const define = @import("define.zig");
const function = @import("../function.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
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
// Returns the text of a Latin-1 string value, failing the test when it is not one.
//
fn text_of(rt: *Runtime, value: Value) ![]const u8 {
    try testing.expect(value_module.is_string(value));
    const units = string.units_of(rt, value);
    try testing.expect(units.latin1 != null);
    return units.latin1.?;
}

//
// Calls the check `name` in `state` with `value` and returns whether it gave true.
//
fn check(rt: *Runtime, state: Value, name: []const u8, value: Value) !bool {
    const made = try node_shared.state_get(rt, state, name);
    const result = try function.call(rt, made, undefined_value, &.{value});
    return result == value_module.true_value;
}

//
// Makes a value with the intrinsic constructor `which` and `arguments`.
//
fn construct_intrinsic(
    rt: *Runtime,
    which: runtime_state.Intrinsic,
    arguments: []const Value,
) !Value {
    const constructor = runtime_state.intrinsic_of(rt, which);
    return function.construct(rt, constructor, arguments, constructor);
}

//
// Makes a value with the global constructor `name` and `arguments`.
//
fn construct_global(rt: *Runtime, name: []const u8, arguments: []const Value) !Value {
    const constructor = try node_shared.read_global(rt, name);
    return function.construct(rt, constructor, arguments, constructor);
}

test "the tag checks tell built-in objects apart" {
    //
    // A Map, a Date, an Error, a Promise and the wrappers are told apart, and a value
    // that is not an object passes no check.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try node_util_types.create_util_types(rt);
    const map = try construct_intrinsic(rt, .map_constructor, &.{});
    try testing.expect(try check(rt, state, "isMap", map));
    try testing.expect(!try check(rt, state, "isSet", map));
    const date = try construct_intrinsic(rt, .date_constructor, &.{});
    try testing.expect(try check(rt, state, "isDate", date));
    const error_value = try construct_intrinsic(rt, .error_constructor, &.{});
    try testing.expect(try check(rt, state, "isNativeError", error_value));
    const promise = try construct_intrinsic(rt, .promise_constructor, &.{
        node_shared.make_plain_function(rt, executor_body, "executor", 2, state),
    });
    try testing.expect(try check(rt, state, "isPromise", promise));
    const number = try construct_intrinsic(rt, .number_constructor, &.{
        value_module.from_number(3),
    });
    try testing.expect(try check(rt, state, "isNumberObject", number));
    try testing.expect(try check(rt, state, "isBoxedPrimitive", number));
    try testing.expect(!try check(rt, state, "isBoxedPrimitive", map));
    try testing.expect(!try check(rt, state, "isMap", value_module.from_number(3)));
    try testing.expect(!try check(rt, state, "isExternal", map));
    try testing.expect(!try check(rt, state, "isKeyObject", map));
    try testing.expect(!try check(rt, state, "isCryptoKey", map));
    const buffer = try construct_intrinsic(rt, .array_buffer_constructor, &.{
        value_module.from_number(4),
    });
    try testing.expect(try check(rt, state, "isArrayBuffer", buffer));
    try testing.expect(try check(rt, state, "isAnyArrayBuffer", buffer));
    try testing.expect(!try check(rt, state, "isSharedArrayBuffer", buffer));
}

//
// A promise executor that settles nothing, for making a Promise in a test.
//
fn executor_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = rt;
    _ = call;
    return undefined_value;
}

test "the typed array checks read the Symbol.toStringTag getter" {
    //
    // Each typed array kind is told apart, a DataView is a view and not a typed array,
    // and a plain object passes none of them.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try node_util_types.create_util_types(rt);
    const bytes = try construct_global(rt, "Uint8Array", &.{value_module.from_number(2)});
    try testing.expect(try check(rt, state, "isUint8Array", bytes));
    try testing.expect(try check(rt, state, "isTypedArray", bytes));
    try testing.expect(try check(rt, state, "isArrayBufferView", bytes));
    try testing.expect(!try check(rt, state, "isInt8Array", bytes));
    try testing.expect(!try check(rt, state, "isDataView", bytes));
    const floats = try construct_global(rt, "Float64Array", &.{value_module.from_number(1)});
    try testing.expect(try check(rt, state, "isFloat64Array", floats));
    try testing.expect(!try check(rt, state, "isFloat32Array", floats));
    const buffer = try construct_intrinsic(rt, .array_buffer_constructor, &.{
        value_module.from_number(4),
    });
    const view = try construct_global(rt, "DataView", &.{buffer});
    try testing.expect(try check(rt, state, "isDataView", view));
    try testing.expect(!try check(rt, state, "isTypedArray", view));
    const plain = object.create_plain_object(rt);
    try testing.expect(!try check(rt, state, "isTypedArray", plain));
    try testing.expect(!try check(rt, state, "isDataView", plain));
    try testing.expect(!try check(rt, state, "isArrayBufferView", plain));
}

test "the checks keep their names, lengths and key order" {
    //
    // The tag checks have an empty name and length 0 and no prototype, the declared
    // checks keep their name, length 1 and a prototype, isArrayBufferView is
    // ArrayBuffer.isView itself, and the checks object holds them in node's order, with
    // isNativeError after isModuleNamespaceObject and isKeyObject and isCryptoKey last.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try node_util_types.create_util_types(rt);
    const is_map = try node_shared.state_get(rt, state, "isMap");
    try testing.expectEqualStrings("", try text_of(rt, try property(rt, is_map, "name")));
    try testing.expectEqual(
        @as(f64, 0),
        value_module.to_number_unchecked(try property(rt, is_map, "length")),
    );
    try testing.expectEqual(undefined_value, try property(rt, is_map, "prototype"));
    const is_typed = try node_shared.state_get(rt, state, "isTypedArray");
    try testing.expectEqualStrings(
        "isTypedArray",
        try text_of(rt, try property(rt, is_typed, "name")),
    );
    try testing.expectEqual(
        @as(f64, 1),
        value_module.to_number_unchecked(try property(rt, is_typed, "length")),
    );
    try testing.expect(value_module.is_object(try property(rt, is_typed, "prototype")));
    const array_buffer = try node_shared.read_global(rt, "ArrayBuffer");
    const is_view = try property(rt, array_buffer, "isView");
    const is_array_buffer_view = try node_shared.state_get(rt, state, "isArrayBufferView");
    try testing.expectEqual(is_view, is_array_buffer_view);
    const types = try node_shared.state_get(rt, state, "types");
    const keys = try node_shared.call_method(
        rt,
        try node_shared.read_global(rt, "Object"),
        "keys",
        &.{types},
    );
    for (node_util_types.checks, 0..) |each, position| {
        const key = try node_shared.array_at(rt, keys, position);
        try testing.expectEqualStrings(each.name, try text_of(rt, key));
    }
    try testing.expectEqualStrings("isNativeError", node_util_types.checks[12].name);
    try testing.expectEqualStrings("isCryptoKey", node_util_types.checks[node_util_types.checks.len - 1].name);
    try testing.expectEqual(
        @as(u64, node_util_types.checks.len),
        try node_shared.array_length(rt, keys),
    );
}

test "tag_of names no tag for a value that is not an object" {
    //
    // A number, a string and undefined have the empty tag, and a Map has "map".
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try testing.expectEqualStrings("", node_util_types.tag_of(value_module.from_number(1)));
    try testing.expectEqualStrings("", node_util_types.tag_of(undefined_value));
    const map = try construct_intrinsic(rt, .map_constructor, &.{});
    try testing.expectEqualStrings("map", node_util_types.tag_of(map));
    try testing.expect(node_util_types.is_declared_function("isDataView"));
    try testing.expect(!node_util_types.is_declared_function("isMap"));
}

test "isKeyObject and isCryptoKey are neither writable nor configurable" {
    //
    // node's ObjectDefineProperties gives the two checks enumerable, non-writable,
    // non-configurable descriptors; every other check is a plain data property.
    //
    try testing.expectEqual(property_table.attribute.enumerable, node_util_types.attributes_of("isKeyObject"));
    try testing.expectEqual(property_table.attribute.enumerable, node_util_types.attributes_of("isCryptoKey"));
    try testing.expectEqual(property_table.attribute.default_data, node_util_types.attributes_of("isMap"));
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try node_util_types.create_util_types(rt);
    const types = try node_shared.state_get(rt, state, "types");
    const descriptor = try node_shared.call_method(
        rt,
        try node_shared.read_global(rt, "Object"),
        "getOwnPropertyDescriptor",
        &.{ types, node_shared.text_value(rt, "isKeyObject") },
    );
    try testing.expectEqual(value_module.false_value, try property(rt, descriptor, "writable"));
    try testing.expectEqual(value_module.false_value, try property(rt, descriptor, "configurable"));
    try testing.expectEqual(value_module.true_value, try property(rt, descriptor, "enumerable"));
}
