//
// Implements node:internal/util/types in Zig: node's checks of what kind of built-in
// object a value is, which node:util/types and util.types give and node's other modules
// use. Node asks V8 for most of them; jsn asks its runtime for the class of an object as
// object-layout.zig keeps it, such as "map" or "promise", through tag_of_object in
// node-native.zig. The typed array checks read %TypedArray%.prototype's
// Symbol.toStringTag getter, captured when the module evaluates, as the JavaScript
// module captured it. isNativeError is here only for node's own modules: node:util/types
// leaves it out, because node deprecates it (DEP0197). isExternal is always false, because jsn has no external values.
// isKeyObject and isCryptoKey read the brand symbols node:crypto defines on
// the keys it makes. node-modules.zig evaluates the module by calling evaluate_internal_util_types
// here. docs/node-modules.md explains how built-in modules work.
//

const std = @import("std");
const define = @import("define.zig");
const function = @import("../function.zig");
const node_native = @import("node-native.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const attribute = property_table.attribute;
const undefined_value = value_module.undefined_value;

//
// One check the module exports: its name, and the tag its body compares the value's tag
// with, or the name of the body that makes it when the tag is empty.
//
pub const Check = struct {
    name: []const u8,
    tag: []const u8 = "",
};

//
// Every check, in the order node's module.exports holds them: the types binding's
// VALUE_METHOD_MAP checks and then isAnyArrayBuffer and isBoxedPrimitive, as
// InitializeTypes in src/node_types.cc sets them and the object literal spreads them,
// then the checks the JavaScript module declares in its literal's order, and last
// isKeyObject and isCryptoKey, which its ObjectDefineProperties adds.
//
pub const checks = [_]Check{
    .{ .name = "isArgumentsObject", .tag = "arguments" },
    .{ .name = "isArrayBuffer", .tag = "array_buffer" },
    .{ .name = "isAsyncFunction" },
    .{ .name = "isBigIntObject", .tag = "bigint_wrapper" },
    .{ .name = "isBooleanObject", .tag = "boolean_wrapper" },
    .{ .name = "isDate", .tag = "date" },
    .{ .name = "isExternal" },
    .{ .name = "isGeneratorFunction" },
    .{ .name = "isGeneratorObject" },
    .{ .name = "isMap", .tag = "map" },
    .{ .name = "isMapIterator", .tag = "map_iterator" },
    .{ .name = "isModuleNamespaceObject", .tag = "module_namespace" },
    .{ .name = "isNativeError", .tag = "error" },
    .{ .name = "isNumberObject", .tag = "number_wrapper" },
    .{ .name = "isPromise", .tag = "promise" },
    .{ .name = "isProxy", .tag = "proxy" },
    .{ .name = "isRegExp", .tag = "regexp" },
    .{ .name = "isSet", .tag = "set" },
    .{ .name = "isSetIterator", .tag = "set_iterator" },
    .{ .name = "isSharedArrayBuffer", .tag = "shared_array_buffer" },
    .{ .name = "isStringObject", .tag = "string_wrapper" },
    .{ .name = "isSymbolObject", .tag = "symbol_wrapper" },
    .{ .name = "isWeakMap", .tag = "weak_map" },
    .{ .name = "isWeakSet", .tag = "weak_set" },
    .{ .name = "isAnyArrayBuffer" },
    .{ .name = "isBoxedPrimitive" },
    .{ .name = "isArrayBufferView" },
    .{ .name = "isDataView" },
    .{ .name = "isTypedArray" },
    .{ .name = "isUint8Array" },
    .{ .name = "isUint8ClampedArray" },
    .{ .name = "isUint16Array" },
    .{ .name = "isUint32Array" },
    .{ .name = "isInt8Array" },
    .{ .name = "isInt16Array" },
    .{ .name = "isInt32Array" },
    .{ .name = "isFloat16Array" },
    .{ .name = "isFloat32Array" },
    .{ .name = "isFloat64Array" },
    .{ .name = "isBigInt64Array" },
    .{ .name = "isBigUint64Array" },
    .{ .name = "isKeyObject" },
    .{ .name = "isCryptoKey" },
};

//
// Fills node:internal/util/types' exports: each check as a named export and the checks
// object as the default export. The module has no dependencies; the values it captures
// come from the global object when it evaluates, as the JavaScript module read them.
//
pub fn evaluate_internal_util_types(rt: *Runtime, index: u64) Thrown!void {
    const node_modules = @import("node-modules.zig");
    const state = try create_util_types(rt);
    const types = try node_shared.state_get(rt, state, "types");
    assert(value_module.is_object(types));
    try node_modules.set_export(rt, index, "default", types);
    for (checks) |check| {
        const made = try node_shared.state_get(rt, state, check.name);
        assert(value_module.is_object(made));
        try node_modules.set_export(rt, index, check.name, made);
    }
}

//
// Makes every check and the checks object, sharing one state object holding the
// %TypedArray%.prototype Symbol.toStringTag getter and ArrayBuffer.isView captured from
// the global object, and returns the state. The checks node's runtime gives natively
// have an empty name and a length of 0, so the tag checks and the arrow-function checks
// do too; the checks the JavaScript module declared as functions keep their name, a
// length of 1 and a prototype, and isArrayBufferView is ArrayBuffer.isView itself.
//
pub fn create_util_types(rt: *Runtime) Thrown!Value {
    const state = node_shared.make_state(rt);
    try capture_typed_array_tag(rt, state);
    const array_buffer = try node_shared.read_global(rt, "ArrayBuffer");
    const is_view = try node_shared.property(rt, array_buffer, "isView");
    assert(value_module.is_object(is_view));
    node_shared.state_set(rt, state, "isArrayBufferView", is_view);
    for (checks) |check| {
        if (std.mem.eql(u8, check.name, "isArrayBufferView")) {
            continue;
        }
        const made = make_check(rt, state, check);
        assert(value_module.is_object(made));
        node_shared.state_set(rt, state, check.name, made);
    }
    const types = object.create_plain_object(rt);
    node_shared.state_set(rt, state, "types", types);
    for (checks) |check| {
        const made = try node_shared.state_get(rt, state, check.name);
        node_shared.define_data(rt, types, check.name, made, attributes_of(check.name));
    }
    assert(value_module.is_object(types));
    return state;
}

//
// The attributes of the check `name` on the checks object: isKeyObject and isCryptoKey
// are enumerable and neither writable nor configurable, as the descriptors node's
// ObjectDefineProperties gives them say, and every other check is a plain data property,
// as the object literal makes it.
//
pub fn attributes_of(name: []const u8) u64 {
    assert(name.len > 0);
    if (std.mem.eql(u8, name, "isKeyObject") or std.mem.eql(u8, name, "isCryptoKey")) {
        return attribute.enumerable;
    }
    return attribute.default_data;
}

//
// Captures %TypedArray%.prototype's Symbol.toStringTag getter in the state, reading
// Object and Uint8Array from the global object as the JavaScript module read them when
// it evaluated.
//
pub fn capture_typed_array_tag(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    const object_constructor = try node_shared.read_global(rt, "Object");
    const uint8_array = try node_shared.read_global(rt, "Uint8Array");
    const prototype = try node_shared.property(rt, uint8_array, "prototype");
    const typed_array_prototype = try node_shared.call_method(
        rt,
        object_constructor,
        "getPrototypeOf",
        &.{prototype},
    );
    const descriptor = try node_shared.call_method(
        rt,
        object_constructor,
        "getOwnPropertyDescriptor",
        &.{ typed_array_prototype, runtime_state.well_known_symbol(rt, .to_string_tag) },
    );
    const getter = try node_shared.property(rt, descriptor, "get");
    assert(value_module.is_object(getter));
    node_shared.state_set(rt, state, "typedArrayTag", getter);
}

//
// Makes the check `check` describes: a tag check holding its tag in its second slot, an
// arrow-function check with an empty name and length 0, or a declared-function check
// with its name, a length of 1 and a prototype.
//
pub fn make_check(rt: *Runtime, state: Value, check: Check) Value {
    assert(value_module.is_object(state));
    assert(check.name.len > 0);
    if (check.tag.len > 0) {
        const made = define.create_function(rt, tag_check_body, node_shared.text_value(rt, ""), 0);
        define.slots_of(made)[0] = state;
        define.slots_of(made)[1] = node_shared.text_value(rt, check.tag);
        assert(define.slots_of(made)[0] == state);
        return made;
    }
    inline for (named_bodies) |entry| {
        if (std.mem.eql(u8, check.name, entry[0])) {
            if (is_declared_function(check.name)) {
                return node_shared.make_plain_function(rt, entry[1], check.name, 1, state);
            }
            const made = define.create_function(rt, entry[1], node_shared.text_value(rt, ""), 0);
            define.slots_of(made)[0] = state;
            assert(define.slots_of(made)[0] == state);
            return made;
        }
    }
    unreachable;
}

//
// Returns whether the JavaScript module declared the check `name` as a function, with a
// prototype, rather than as an arrow function.
//
pub fn is_declared_function(name: []const u8) bool {
    assert(name.len > 0);
    const declared = [_][]const u8{
        "isDataView",        "isTypedArray",      "isUint8Array",     "isUint8ClampedArray",
        "isUint16Array",     "isUint32Array",     "isInt8Array",      "isInt16Array",
        "isInt32Array",      "isFloat16Array",    "isFloat32Array",   "isFloat64Array",
        "isBigInt64Array",   "isBigUint64Array",  "isKeyObject",      "isCryptoKey",
    };
    for (declared) |each| {
        if (std.mem.eql(u8, name, each)) {
            return true;
        }
    }
    return false;
}

//
// The body of each check that is not a tag check, by name.
//
pub const named_bodies = .{
    .{ "isAsyncFunction", is_async_function_body },
    .{ "isExternal", always_false_body },
    .{ "isGeneratorFunction", is_generator_function_body },
    .{ "isGeneratorObject", is_generator_object_body },
    .{ "isAnyArrayBuffer", is_any_array_buffer_body },
    .{ "isBoxedPrimitive", is_boxed_primitive_body },
    .{ "isDataView", is_data_view_body },
    .{ "isTypedArray", is_typed_array_body },
    .{ "isUint8Array", is_uint8_array_body },
    .{ "isUint8ClampedArray", is_uint8_clamped_array_body },
    .{ "isUint16Array", is_uint16_array_body },
    .{ "isUint32Array", is_uint32_array_body },
    .{ "isInt8Array", is_int8_array_body },
    .{ "isInt16Array", is_int16_array_body },
    .{ "isInt32Array", is_int32_array_body },
    .{ "isFloat16Array", is_float16_array_body },
    .{ "isFloat32Array", is_float32_array_body },
    .{ "isFloat64Array", is_float64_array_body },
    .{ "isBigInt64Array", is_big_int64_array_body },
    .{ "isBigUint64Array", is_big_uint64_array_body },
    .{ "isKeyObject", is_key_object_body },
    .{ "isCryptoKey", is_crypto_key_body },
};

//
// Returns the tag of `value`: the empty text for a value that is not an object, and the
// object's class name otherwise.
//
pub fn tag_of(value: Value) []const u8 {
    if (!value_module.is_object(value)) {
        return "";
    }
    return node_native.tag_of_object(value);
}

//
// Returns whether the first argument's tag is the tag the check holds in its second
// slot.
//
pub fn tag_check_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const wanted = define.slots_of(call.callee)[1];
    assert(value_module.is_string(wanted));
    const tag = tag_of(argument(call, 0));
    return value_module.from_boolean(string.equals_latin1(rt, wanted, tag));
}

//
// Returns whether the first argument is an async function or an async generator
// function.
//
pub fn is_async_function_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    const tag = tag_of(argument(call, 0));
    const matches = std.mem.eql(u8, tag, "async_function") or
        std.mem.eql(u8, tag, "async_generator_function");
    return value_module.from_boolean(matches);
}

//
// Returns whether the first argument is a generator function or an async generator
// function.
//
pub fn is_generator_function_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    const tag = tag_of(argument(call, 0));
    const matches = std.mem.eql(u8, tag, "generator_function") or
        std.mem.eql(u8, tag, "async_generator_function");
    return value_module.from_boolean(matches);
}

//
// Returns whether the first argument is a generator object or an async generator
// object.
//
pub fn is_generator_object_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    const tag = tag_of(argument(call, 0));
    const matches = std.mem.eql(u8, tag, "generator") or
        std.mem.eql(u8, tag, "async_generator");
    return value_module.from_boolean(matches);
}

//
// Returns whether the first argument is an ArrayBuffer or a SharedArrayBuffer.
//
pub fn is_any_array_buffer_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    const tag = tag_of(argument(call, 0));
    const matches = std.mem.eql(u8, tag, "array_buffer") or
        std.mem.eql(u8, tag, "shared_array_buffer");
    return value_module.from_boolean(matches);
}

//
// Returns whether the first argument is a boxed primitive: a Number, String, Boolean,
// BigInt or Symbol wrapper object.
//
pub fn is_boxed_primitive_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    const tag = tag_of(argument(call, 0));
    const wrappers = [_][]const u8{
        "number_wrapper", "string_wrapper", "boolean_wrapper",
        "bigint_wrapper", "symbol_wrapper",
    };
    for (wrappers) |wrapper| {
        if (std.mem.eql(u8, tag, wrapper)) {
            return value_module.true_value;
        }
    }
    return value_module.false_value;
}

//
// Returns false, for isExternal, which jsn has no values for.
//
pub fn always_false_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    _ = call;
    return value_module.false_value;
}

//
// Returns whether the first argument holds the brand symbol `brand_name`
// names, which node:crypto defines on the keys it makes.
//
pub fn has_brand(rt: *Runtime, value: Value, brand_name: []const u8) Thrown!bool {
    assert(brand_name.len > 0);
    if (!value_module.is_object(value)) {
        return false;
    }
    const symbol_global = try node_shared.read_global(rt, "Symbol");
    const brand = try node_shared.call_method(
        rt,
        symbol_global,
        "for",
        &.{node_shared.text_value(rt, brand_name)},
    );
    const held = try object.get_property(rt, value, brand);
    return held == value_module.true_value;
}

//
// Returns whether the first argument is a KeyObject node:crypto made.
//
pub fn is_key_object_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = try has_brand(rt, argument(call, 0), "jsn.keyObject");
    return value_module.from_boolean(held);
}

//
// Returns whether the first argument is a CryptoKey node:crypto made.
//
pub fn is_crypto_key_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = try has_brand(rt, argument(call, 0), "jsn.cryptoKey");
    return value_module.from_boolean(held);
}

//
// Returns what %TypedArray%.prototype's Symbol.toStringTag getter gives for `value`:
// the typed array's name, or undefined for a value that is not a typed array.
//
pub fn typed_array_tag_of(rt: *Runtime, state: Value, value: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const getter = try node_shared.state_get(rt, state, "typedArrayTag");
    assert(value_module.is_object(getter));
    return function.call(rt, getter, value, &.{});
}

//
// Returns whether the first argument is a DataView: an ArrayBuffer view whose typed
// array tag is undefined. ArrayBuffer.isView is read from the global object at call
// time, as the JavaScript module read it.
//
pub fn is_data_view_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const value = argument(call, 0);
    const array_buffer = try node_shared.read_global(rt, "ArrayBuffer");
    const is_view = try node_shared.call_method(rt, array_buffer, "isView", &.{value});
    if (is_view != value_module.true_value) {
        return value_module.false_value;
    }
    const state = node_shared.state_of(call);
    const tag = try typed_array_tag_of(rt, state, value);
    return value_module.from_boolean(tag == undefined_value);
}

//
// Returns whether the first argument is a typed array.
//
pub fn is_typed_array_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const tag = try typed_array_tag_of(rt, state, argument(call, 0));
    return value_module.from_boolean(tag != undefined_value);
}

//
// Returns whether the first argument's typed array tag is `name`.
//
pub fn tag_is_typed_array(rt: *Runtime, call: *const NativeCall, name: []const u8) Thrown!Value {
    assert(name.len > 0);
    const state = node_shared.state_of(call);
    const tag = try typed_array_tag_of(rt, state, argument(call, 0));
    if (!value_module.is_string(tag)) {
        return value_module.false_value;
    }
    return value_module.from_boolean(string.equals_latin1(rt, tag, name));
}

//
// Returns whether the first argument is a Uint8Array.
//
pub fn is_uint8_array_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return tag_is_typed_array(rt, call, "Uint8Array");
}

//
// Returns whether the first argument is a Uint8ClampedArray.
//
pub fn is_uint8_clamped_array_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return tag_is_typed_array(rt, call, "Uint8ClampedArray");
}

//
// Returns whether the first argument is a Uint16Array.
//
pub fn is_uint16_array_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return tag_is_typed_array(rt, call, "Uint16Array");
}

//
// Returns whether the first argument is a Uint32Array.
//
pub fn is_uint32_array_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return tag_is_typed_array(rt, call, "Uint32Array");
}

//
// Returns whether the first argument is an Int8Array.
//
pub fn is_int8_array_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return tag_is_typed_array(rt, call, "Int8Array");
}

//
// Returns whether the first argument is an Int16Array.
//
pub fn is_int16_array_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return tag_is_typed_array(rt, call, "Int16Array");
}

//
// Returns whether the first argument is an Int32Array.
//
pub fn is_int32_array_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return tag_is_typed_array(rt, call, "Int32Array");
}

//
// Returns whether the first argument is a Float16Array.
//
pub fn is_float16_array_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return tag_is_typed_array(rt, call, "Float16Array");
}

//
// Returns whether the first argument is a Float32Array.
//
pub fn is_float32_array_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return tag_is_typed_array(rt, call, "Float32Array");
}

//
// Returns whether the first argument is a Float64Array.
//
pub fn is_float64_array_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return tag_is_typed_array(rt, call, "Float64Array");
}

//
// Returns whether the first argument is a BigInt64Array.
//
pub fn is_big_int64_array_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return tag_is_typed_array(rt, call, "BigInt64Array");
}

//
// Returns whether the first argument is a BigUint64Array.
//
pub fn is_big_uint64_array_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return tag_is_typed_array(rt, call, "BigUint64Array");
}

test {
    _ = @import("node-util-types.test.zig");
}
