//
// Implements node:internal/buffer in Zig: FastBuffer, the Uint8Array subclass every
// Buffer is, and the read and write methods for numbers and the slice and write
// methods for strings that node:buffer adds to Buffer.prototype, following node's
// lib/internal/buffer.js from v26.15.0 as the JavaScript module in
// src/node/internal/buffer.js wrote it. What node reads from internalBinding('buffer')
// comes from node:internal/buffer-binding, a dependency here. Node's noAssert argument
// (DEP0102) was removed by node itself. node-modules.zig evaluates the module by
// calling evaluate_internal_buffer here. docs/node-modules.md explains how built-in
// modules work.
//

const std = @import("std");
const bigint = @import("../bigint.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const node_modules = @import("node-modules.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const operators = @import("../operators.zig");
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
// Lists the module's exports in the order the JavaScript module exported them, so
// evaluate_internal_buffer fills the export cells in that order from the shared state.
//
pub const export_names = [_][]const u8{
    "FastBuffer",            "addBufferPrototypeMethods", "alignmentPadding",
    "markAsUntransferable",  "isMarkedAsUntransferable",  "createUnsafeBuffer",
    "createUnsafeAlignedBuffer", "readUInt16BE",          "readUInt32BE",
    "hexSlice",              "asciiWrite",                "latin1Write",
    "utf8Write",
};

//
// Lists the primordials this module destructured from node:internal/primordials, its
// first dependency, in the order the JavaScript module destructured them.
//
pub const primordial_names = [_][]const u8{
    "BigInt", "Float32Array", "Float64Array", "MathFloor",
    "MathMax", "Number", "Symbol", "Uint8Array",
};

//
// Lists the exports this module reads from node:internal/buffer-binding, its second
// dependency, in the order the JavaScript module destructured them.
//
pub const binding_names = [_][]const u8{
    "asciiSlice",    "base64Slice",   "base64urlSlice", "latin1Slice",
    "hexSlice",      "ucs2Slice",     "utf8Slice",      "asciiWriteStatic",
    "base64Write",   "base64urlWrite", "latin1WriteStatic", "hexWrite",
    "ucs2Write",     "utf8WriteStatic", "arrayBufferAlignedOffset",
    "createUnsafeArrayBuffer", "setDetachKey",
};

//
// Lists the exports this module reads from node:internal/errors, its third dependency,
// in the order the JavaScript module imported them.
//
pub const error_names = [_][]const u8{
    "ERR_BUFFER_OUT_OF_BOUNDS", "ERR_INVALID_ARG_TYPE", "ERR_OUT_OF_RANGE",
    "validateNumber",
};

//
// Lists the exports this module reads from node:util/types, its fourth dependency.
//
pub const type_names = [_][]const u8{"isArrayBuffer"};

//
// Describes one function the module creates: its name, its body, its length and the
// code its body reads from its second slot to tell which of a family of functions it
// is, such as which read of a number it does.
//
pub const FunctionEntry = struct {
    //
    // The function's name, empty for a function expression assigned to a property.
    //
    name: []const u8,

    //
    // The Zig function the function runs.
    //
    body: define.NativeBody,

    //
    // The function's length, the number of parameters before the first default.
    //
    length: u32,

    //
    // The code telling the body which function of its family this is.
    //
    code: u32,
};

//
// Describes a write of a number through one of the internal write functions: the
// internal function's name in the shared state and the smallest and largest values it
// accepts for this write.
//
pub const WriteDescriptor = struct {
    //
    // The internal write function's name in the shared state.
    //
    internal_name: []const u8,

    //
    // The smallest value the write accepts.
    //
    min: f64,

    //
    // The largest value the write accepts.
    //
    max: f64,
};

//
// Describes one group of integer read methods addBufferPrototypeMethods assigns: a
// dispatch read, the reads that take a buffer and get an anonymous wrapper each, the
// property names they are assigned under, and the Uint spelling of the dispatch and
// wrappers where node gives one, empty where it does not.
//
pub const ReadMethodGroup = struct {
    //
    // The dispatch read's name, in the shared state and on the prototype.
    //
    dispatch: []const u8,

    //
    // The names of the reads that take a buffer, in the shared state.
    //
    wrapped: []const []const u8,

    //
    // The property names the wrappers are assigned under, in the same order.
    //
    targets: []const []const u8,

    //
    // The Uint spelling of the dispatch read's property name, or empty.
    //
    alias_dispatch: []const u8,

    //
    // The Uint spellings of the wrappers' property names, or none.
    //
    alias_targets: []const []const u8,
};

//
// Fills node:internal/buffer's exports. The module's dependencies, in the order its
// description in the module table lists them, are node:internal/primordials,
// node:internal/buffer-binding, node:internal/errors and node:util/types, which are
// the imports the JavaScript module had.
//
pub fn evaluate_internal_buffer(rt: *Runtime, index: u64) Thrown!void {
    const state = node_shared.make_state(rt);
    const primordials = try node_modules.dependency_export(rt, index, 0, "default");
    assert(value_module.is_object(primordials));
    node_shared.state_set(rt, state, "primordials", primordials);
    const binding = try read_dependency(rt, index, 1, &binding_names);
    node_shared.state_set(rt, state, "bufferBinding", binding);
    const errors_object = try read_dependency(rt, index, 2, &error_names);
    node_shared.state_set(rt, state, "errors", errors_object);
    const types = try read_dependency(rt, index, 3, &type_names);
    node_shared.state_set(rt, state, "utilTypes", types);
    try create_internal_buffer(rt, state);
    for (export_names) |name| {
        const value = try state_value(rt, state, name);
        assert(value != value_module.empty_value);
        try node_modules.set_export(rt, index, name, value);
    }
    assert(value_module.is_object(state));
}

//
// Reads exports `names` of the dependency at `position` into a null-prototype object
// holding each under its name, as an import binding held each value the JavaScript
// module imported, and returns the object.
//
pub fn read_dependency(
    rt: *Runtime,
    index: u64,
    position: u64,
    names: []const []const u8,
) Thrown!Value {
    assert(names.len > 0);
    const made = object.create_object(rt, value_module.null_value);
    for (names) |name| {
        const value = try node_modules.dependency_export(rt, index, position, name);
        assert(value != value_module.empty_value);
        node_shared.define_data(rt, made, name, value, attribute.default_data);
    }
    assert(value_module.is_object(made));
    return made;
}

//
// Creates every value the module exports and keeps each in the shared state under its
// export name, in the order the JavaScript module created them. The state holds the
// dependency objects evaluate_internal_buffer read, under primordials, bufferBinding,
// errors and utilTypes.
//
pub fn create_internal_buffer(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    try capture_dependencies(rt, state);
    try create_module_values(rt, state);
    try create_functions(rt, state);
    assert(value_module.is_object(state));
}

//
// Captures the values the module took from its dependencies in the shared state, each
// under its own name: the primordials, the buffer-binding slices, writes and helpers,
// the error constructors and validateNumber, and isArrayBuffer.
//
pub fn capture_dependencies(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    try capture_names(rt, state, "primordials", &primordial_names);
    try capture_names(rt, state, "bufferBinding", &binding_names);
    try capture_names(rt, state, "errors", &error_names);
    try capture_names(rt, state, "utilTypes", &type_names);
    assert(value_module.is_object(state));
}

//
// Captures properties `names` of the dependency object the shared state holds under
// `dependency_name`, each in the shared state under its own name, as destructuring the
// dependency did in the JavaScript module.
//
pub fn capture_names(
    rt: *Runtime,
    state: Value,
    dependency_name: []const u8,
    names: []const []const u8,
) Thrown!void {
    assert(dependency_name.len > 0);
    assert(names.len > 0);
    const dependency = try state_value(rt, state, dependency_name);
    assert(value_module.is_object(dependency));
    for (names) |name| {
        const value = try property_value(rt, dependency, name);
        assert(value != value_module.empty_value);
        set_state_value(rt, state, name, value);
    }
}

//
// Creates the values the JavaScript module made at its top level and keeps each in the
// shared state: the WeakSet of untransferable objects, the temporary float arrays
// number conversions go through and whether the machine is big-endian, which the
// module worked out from the bytes of -1 as a float.
//
pub fn create_module_values(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    const weak_set = try construct_global(rt, "WeakSet", &.{});
    set_state_value(rt, state, "untransferableObjects", weak_set);
    const float32_array = try construct_state(rt, state, "Float32Array", &.{number_value(1)});
    set_state_value(rt, state, "float32Array", float32_array);
    const float32_buffer = try property_value(rt, float32_array, "buffer");
    const uint8_float32 = try construct_state(rt, state, "Uint8Array", &.{float32_buffer});
    set_state_value(rt, state, "uInt8Float32Array", uint8_float32);
    const float64_array = try construct_state(rt, state, "Float64Array", &.{number_value(1)});
    set_state_value(rt, state, "float64Array", float64_array);
    const float64_buffer = try property_value(rt, float64_array, "buffer");
    const uint8_float64 = try construct_state(rt, state, "Uint8Array", &.{float64_buffer});
    set_state_value(rt, state, "uInt8Float64Array", uint8_float64);
    try assign_element(rt, float32_array, number_value(0), number_value(-1));
    const last_byte = try element_value(rt, uint8_float32, number_value(3));
    const big_endian = value_module.from_boolean(strictly_equal(rt, last_byte, number_value(0)));
    set_state_value(rt, state, "bigEndian", big_endian);
    assert(value_module.is_object(weak_set));
}
//
// Returns the value the shared state holds under `name`.
//
pub fn state_value(rt: *Runtime, state: Value, name: []const u8) Thrown!Value {
    assert(name.len > 0);
    assert(value_module.is_object(state));
    const value = try node_shared.state_get(rt, state, name);
    assert(value != value_module.empty_value);
    return value;
}

//
// Stores `value` in the shared state under `name`, replacing any value held there.
//
pub fn set_state_value(rt: *Runtime, state: Value, name: []const u8, value: Value) void {
    assert(name.len > 0);
    assert(value_module.is_object(state));
    node_shared.state_set(rt, state, name, value);
    assert(state_value(rt, state, name) catch unreachable == value);
}

//
// Returns the number value of `number`.
//
pub fn number_value(number: f64) Value {
    const made = value_module.from_number(number);
    assert(value_module.is_number(made));
    assert(made != value_module.empty_value);
    return made;
}

//
// Returns property `name` of `target`, as reading it in JavaScript does, wrapping a
// primitive target and throwing for undefined and null.
//
pub fn property_value(rt: *Runtime, target: Value, name: []const u8) Thrown!Value {
    assert(name.len > 0);
    assert(target != value_module.empty_value);
    return conversions.get_value_property(rt, target, define.key_of(rt, name));
}

//
// Returns property `key` of `target`, as reading it in JavaScript does.
//
pub fn property_key_value(rt: *Runtime, target: Value, key: Value) Thrown!Value {
    assert(key != value_module.empty_value);
    assert(target != value_module.empty_value);
    return conversions.get_value_property(rt, target, normalized_key(rt, key));
}

//
// Returns `key` as a normalized property key: a string interned, a number as an
// index key when it is one, and a symbol as itself.
//
pub fn normalized_key(rt: *Runtime, key: Value) Value {
    assert(key != value_module.empty_value);
    if (value_module.is_string(key)) {
        return object.key_from_string(rt, key);
    }
    if (value_module.is_number(key)) {
        return object.key_from_number(rt, value_module.to_number_unchecked(key));
    }
    assert(value_module.is_symbol(key));
    return key;
}

//
// Assigns `value` to property `key` of `target` as an assignment in strict code does,
// throwing a TypeError when the assignment fails, for a target of any type.
//
pub fn assign_value(rt: *Runtime, target: Value, given_key: Value, value: Value) Thrown!void {
    const key = normalized_key(rt, given_key);
    assert(object.is_property_key(key));
    assert(target != value_module.empty_value);
    assert(value != value_module.empty_value);
    if (value_module.is_nullish(target)) {
        return errors.throw_property_of_nullish(rt, target, key, "set");
    }
    if (value_module.is_object(target)) {
        try object.set_property(rt, target, key, value);
        return;
    }
    const wrapper = conversions.create_wrapper(rt, target);
    assert(value_module.is_object(wrapper));
    if (!try object.set(rt, wrapper, key, value, target)) {
        return errors.throw_read_only_assignment(rt, key, target);
    }
}

//
// Returns element `index` of `target`, as reading it in JavaScript does, the index a
// value a program supplied.
//
pub fn element_value(rt: *Runtime, target: Value, index: Value) Thrown!Value {
    assert(target != value_module.empty_value);
    assert(index != value_module.empty_value);
    const key = try conversions.to_property_key(rt, index);
    return conversions.get_value_property(rt, target, key);
}

//
// Assigns `value` to element `index` of `target`, as an assignment in JavaScript does.
//
pub fn assign_element(rt: *Runtime, target: Value, index: Value, value: Value) Thrown!void {
    assert(target != value_module.empty_value);
    assert(index != value_module.empty_value);
    const key = try conversions.to_property_key(rt, index);
    try assign_value(rt, target, key, value);
}

//
// Makes a plain function as a function declaration makes one: constructible, with a
// prototype object, holding the shared state in its first slot.
//
pub fn make_plain(
    rt: *Runtime,
    comptime body: define.NativeBody,
    name: []const u8,
    length: u32,
    state: Value,
) Value {
    assert(value_module.is_object(state));
    assert(length <= 6);
    const made = node_shared.make_plain_function(rt, body, name, length, state);
    assert(object.is_callable(made));
    assert(object.is_constructor(made));
    return made;
}

//
// Calls the function the shared state holds under `name` with `this` and `arguments`,
// as the JavaScript module called its own functions and imports, and returns what it
// returns.
//
pub fn call_state(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    this: Value,
    arguments: []const Value,
) Thrown!Value {
    assert(name.len > 0);
    assert(value_module.is_object(state));
    const callee = try state_value(rt, state, name);
    return function.call(rt, callee, this, arguments);
}

//
// Throws an error made with the constructor the shared state holds under `name`, as the
// JavaScript threw `new ERR_UNKNOWN_ENCODING(...)`.
//
pub fn throw_state_error(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    arguments: []const Value,
) Thrown {
    assert(name.len > 0);
    assert(value_module.is_object(state));
    const constructor = try state_value(rt, state, name);
    return node_shared.throw_node_error(rt, constructor, arguments);
}

//
// Returns whether `left` and `right` are strictly equal, as `===` in the JavaScript
// module compared them.
//
pub fn strictly_equal(rt: *Runtime, left: Value, right: Value) bool {
    assert(left != value_module.empty_value);
    assert(right != value_module.empty_value);
    return operators.strictly_equal(rt, left, right);
}

//
// Returns whether `value` is the string `text`, as `value === text` in the JavaScript
// module compared them.
//
pub fn equals_text(rt: *Runtime, value: Value, text: []const u8) bool {
    assert(value != value_module.empty_value);
    assert(text.len > 0);
    if (!value_module.is_string(value)) {
        return false;
    }
    return string.equals_latin1(rt, value, text);
}

//
// Compares `left` and `right` with the relational operator `relation`, as the
// JavaScript module compared them, converting each as that operator does.
//
pub fn compare_values(
    rt: *Runtime,
    relation: operators.Relation,
    left: Value,
    right: Value,
) Thrown!bool {
    assert(left != value_module.empty_value);
    assert(right != value_module.empty_value);
    return operators.compare(rt, relation, left, right);
}

//
// Adds `left` and `right` with the + operator, as the JavaScript module added them.
//
pub fn add_values(rt: *Runtime, left: Value, right: Value) Thrown!Value {
    assert(left != value_module.empty_value);
    assert(right != value_module.empty_value);
    return operators.add(rt, left, right);
}

//
// Applies the numeric operator `operator` to `left` and `right`, as the JavaScript
// module applied it, converting each as that operator does.
//
pub fn numeric_values(
    rt: *Runtime,
    operator: operators.NumericOperator,
    left: Value,
    right: Value,
) Thrown!Value {
    assert(left != value_module.empty_value);
    assert(right != value_module.empty_value);
    return operators.numeric(rt, operator, left, right);
}

//
// Calls method `method_name` of the global `global_name` with `arguments`, reading the
// global and the method at call time as the JavaScript module read them, and returns
// what it returns.
//
pub fn call_global_method(
    rt: *Runtime,
    global_name: []const u8,
    method_name: []const u8,
    arguments: []const Value,
) Thrown!Value {
    assert(global_name.len > 0);
    assert(method_name.len > 0);
    const owner = try node_shared.read_global(rt, global_name);
    const method = try property_value(rt, owner, method_name);
    return function.call(rt, method, owner, arguments);
}

//
// Constructs the global `global_name` with `arguments`, reading the global at call time
// as the JavaScript module read it, and returns the object made.
//
pub fn construct_global(
    rt: *Runtime,
    global_name: []const u8,
    arguments: []const Value,
) Thrown!Value {
    assert(global_name.len > 0);
    assert(arguments.len <= 3);
    const constructor = try node_shared.read_global(rt, global_name);
    const made = try function.construct(rt, constructor, arguments, constructor);
    assert(made != value_module.empty_value);
    return made;
}


//
// Constructs the constructor the shared state holds under `name` with `arguments`, as
// the JavaScript module constructed its imports, and returns the object made.
//
pub fn construct_state(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    arguments: []const Value,
) Thrown!Value {
    assert(name.len > 0);
    assert(value_module.is_object(state));
    const constructor = try state_value(rt, state, name);
    const made = try function.construct(rt, constructor, arguments, constructor);
    assert(made != value_module.empty_value);
    return made;
}

//
// Assigns `value` to property `name` of `target`, as an assignment in the JavaScript
// module did.
//
pub fn assign_named(rt: *Runtime, target: Value, name: []const u8, value: Value) Thrown!void {
    assert(name.len > 0);
    assert(target != value_module.empty_value);
    try assign_value(rt, target, define.key_of(rt, name), value);
}

//
// Returns the string of `value` as a template substitution gives it, so a symbol
// throws and an object's toString runs.
//
pub fn to_text(rt: *Runtime, value: Value) Thrown!Value {
    assert(value != value_module.empty_value);
    assert(value != value_module.exception_value);
    const text = try node_shared.to_string_value(rt, value);
    assert(value_module.is_string(text));
    return text;
}

//
// Joins the strings in `pieces` into one string, in order.
//
pub fn join_text(rt: *Runtime, pieces: []const Value) Thrown!Value {
    assert(pieces.len > 0);
    var joined = node_shared.text_value(rt, "");
    for (pieces) |piece| {
        assert(value_module.is_string(piece));
        joined = try string.concat(rt, joined, piece);
    }
    assert(value_module.is_string(joined));
    return joined;
}

//
// Returns the code the called function holds in its second slot, telling its body
// which function of its family it is.
//
pub fn code_of(call: *const NativeCall) u32 {
    assert(value_module.is_object(call.callee));
    const code = define.slots_of(call.callee)[1];
    assert(value_module.is_number(code));
    const number = value_module.to_number_unchecked(code);
    assert(number >= 0);
    return @intFromFloat(number);
}

//
// Checks that `offset` is a number, by validateNumber from node:internal/errors, as
// the JavaScript module checked every offset it was given.
//
pub fn validate_offset_number(rt: *Runtime, state: Value, offset: Value) Thrown!void {
    assert(value_module.is_object(state));
    assert(offset != value_module.empty_value);
    const name = node_shared.text_value(rt, "offset");
    _ = try call_state(rt, state, "validateNumber", undefined_value, &.{ offset, name });
}

//
// Throws the bounds error for `value` outside 0 to `length`, naming it `type` or
// offset when `type` is undefined, as node's boundsError does: an integer error for a
// value that is not a whole number, ERR_BUFFER_OUT_OF_BOUNDS for a negative length and
// an out-of-range error otherwise.
//
pub fn bounds_error(
    rt: *Runtime,
    state: Value,
    value: Value,
    length: Value,
    type_name: Value,
) Thrown {
    assert(value_module.is_object(state));
    assert(value != value_module.empty_value);
    const floored = try call_state(rt, state, "MathFloor", undefined_value, &.{value});
    if (!strictly_equal(rt, floored, value)) {
        _ = try call_state(rt, state, "validateNumber", undefined_value, &.{ value, type_name });
        var name = type_name;
        if (!conversions.to_boolean(name)) {
            name = node_shared.text_value(rt, "offset");
        }
        const range = node_shared.text_value(rt, "an integer");
        return throw_state_error(rt, state, "ERR_OUT_OF_RANGE", &.{ name, range, value });
    }
    if (try compare_values(rt, .less, length, number_value(0))) {
        return throw_state_error(rt, state, "ERR_BUFFER_OUT_OF_BOUNDS", &.{});
    }
    var name = type_name;
    var low = number_value(0);
    if (conversions.to_boolean(name)) {
        low = number_value(1);
    } else {
        name = node_shared.text_value(rt, "offset");
    }
    const range = try join_text(rt, &.{
        node_shared.text_value(rt, ">= "),
        try to_text(rt, low),
        node_shared.text_value(rt, " and <= "),
        try to_text(rt, length),
    });
    return throw_state_error(rt, state, "ERR_OUT_OF_RANGE", &.{ name, range, value });
}

//
// Checks that `buf` holds bytes at `offset` and at `offset` plus `byte_length`, the
// last byte a read or write touches, throwing the bounds error when either is
// undefined, as node's checkBounds does.
//
pub fn check_bounds(
    rt: *Runtime,
    state: Value,
    buf: Value,
    offset: Value,
    byte_length: f64,
) Thrown!void {
    assert(value_module.is_object(state));
    assert(byte_length >= 0);
    try validate_offset_number(rt, state, offset);
    const first = try element_value(rt, buf, offset);
    const last_index = try add_values(rt, offset, number_value(byte_length));
    const last = try element_value(rt, buf, last_index);
    if (first == undefined_value or last == undefined_value) {
        const length = try property_value(rt, buf, "length");
        const span = try add_values(rt, number_value(byte_length), number_value(1));
        const limit = try numeric_values(rt, .subtract, length, span);
        return bounds_error(rt, state, offset, limit, undefined_value);
    }
    assert(first != value_module.empty_value);
}

//
// Checks that `value` is between `min` and `max` and that `buf` holds the bytes at
// `offset` to `offset` plus `byte_length`, throwing ERR_OUT_OF_RANGE naming the range
// when the value is outside it, as node's checkInt does. The range wording counts the
// bytes from `byte_length`, which is one less than the number of bytes written.
//
pub fn check_int(
    rt: *Runtime,
    state: Value,
    value: Value,
    min: Value,
    max: Value,
    buf: Value,
    offset: Value,
    byte_length: f64,
) Thrown!void {
    assert(value_module.is_object(state));
    assert(byte_length >= 0);
    var outside = try compare_values(rt, .greater, value, max);
    if (!outside) {
        outside = try compare_values(rt, .less, value, min);
    }
    if (outside) {
        const range = try int_range_text(rt, min, max, byte_length);
        return throw_state_error(rt, state, "ERR_OUT_OF_RANGE", &.{
            node_shared.text_value(rt, "value"),
            range,
            value,
        });
    }
    try check_bounds(rt, state, buf, offset, byte_length);
}

//
// Returns the range wording checkInt gives for a value between `min` and `max` written
// in `byte_length` plus one bytes, with an n after each number when the bounds are
// BigInts, as node's checkInt words it.
//
pub fn int_range_text(rt: *Runtime, min: Value, max: Value, byte_length: f64) Thrown!Value {
    assert(min != value_module.empty_value);
    assert(byte_length >= 0);
    var suffix = node_shared.text_value(rt, "");
    if (value_module.is_bigint(min)) {
        suffix = node_shared.text_value(rt, "n");
    }
    if (byte_length > 3) {
        return wide_int_range_text(rt, min, byte_length, suffix);
    }
    const range = try join_text(rt, &.{
        node_shared.text_value(rt, ">= "),
        try to_text(rt, min),
        suffix,
        node_shared.text_value(rt, " and <= "),
        try to_text(rt, max),
        suffix,
    });
    assert(value_module.is_string(range));
    return range;
}

//
// Returns the range wording checkInt gives for a value written in more than four
// bytes, as a power of two, signed when `min` is not zero.
//
pub fn wide_int_range_text(
    rt: *Runtime,
    min: Value,
    byte_length: f64,
    suffix: Value,
) Thrown!Value {
    assert(min != value_module.empty_value);
    assert(byte_length > 3);
    const bits = (byte_length + 1) * 8;
    const zero_number = strictly_equal(rt, min, number_value(0));
    const zero_bigint = strictly_equal(rt, min, bigint.from_integer(rt, 0));
    if (zero_number or zero_bigint) {
        const range = try join_text(rt, &.{
            node_shared.text_value(rt, ">= 0"),
            suffix,
            node_shared.text_value(rt, " and < 2"),
            suffix,
            node_shared.text_value(rt, " ** "),
            try to_text(rt, number_value(bits)),
            suffix,
        });
        assert(value_module.is_string(range));
        return range;
    }
    const range = try join_text(rt, &.{
        node_shared.text_value(rt, ">= -(2"),
        suffix,
        node_shared.text_value(rt, " ** "),
        try to_text(rt, number_value(bits - 1)),
        suffix,
        node_shared.text_value(rt, ") and < 2"),
        suffix,
        node_shared.text_value(rt, " ** "),
        try to_text(rt, number_value(bits - 1)),
        suffix,
    });
    assert(value_module.is_string(range));
    return range;
}

//
// Creates the module's functions in the order the JavaScript module created them and
// keeps each in the shared state under its name: the read and write declarations as
// plain functions holding a code in the second slot that gives a shared body which
// read or write it is, FastBuffer as a class extending Uint8Array, and the rest as
// plain functions. The detach key symbol is created where the JavaScript module
// created it, after addBufferPrototypeMethods.
//
pub fn create_functions(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    const number_entries = [_]FunctionEntry{
        .{
            .name = "readBigUInt64LE",
            .body = read_body,
            .length = 0,
            .code = 0,
        },
        .{
            .name = "readBigUInt64BE",
            .body = read_body,
            .length = 0,
            .code = 1,
        },
        .{
            .name = "readBigInt64LE",
            .body = read_body,
            .length = 0,
            .code = 2,
        },
        .{
            .name = "readBigInt64BE",
            .body = read_body,
            .length = 0,
            .code = 3,
        },
        .{
            .name = "readUIntLE",
            .body = read_dispatch_body,
            .length = 2,
            .code = 0,
        },
        .{
            .name = "readUInt48LE",
            .body = read_body,
            .length = 1,
            .code = 4,
        },
        .{
            .name = "readUInt40LE",
            .body = read_body,
            .length = 1,
            .code = 5,
        },
        .{
            .name = "readUInt32LE",
            .body = read_body,
            .length = 1,
            .code = 6,
        },
        .{
            .name = "readUInt24LE",
            .body = read_body,
            .length = 1,
            .code = 7,
        },
        .{
            .name = "readUInt16LE",
            .body = read_body,
            .length = 1,
            .code = 8,
        },
        .{
            .name = "readUInt8",
            .body = read_body,
            .length = 1,
            .code = 9,
        },
        .{
            .name = "readUIntBE",
            .body = read_dispatch_body,
            .length = 2,
            .code = 1,
        },
        .{
            .name = "readUInt48BE",
            .body = read_body,
            .length = 1,
            .code = 10,
        },
        .{
            .name = "readUInt40BE",
            .body = read_body,
            .length = 1,
            .code = 11,
        },
        .{
            .name = "readUInt32BE",
            .body = read_body,
            .length = 1,
            .code = 12,
        },
        .{
            .name = "readUInt24BE",
            .body = read_body,
            .length = 1,
            .code = 13,
        },
        .{
            .name = "readUInt16BE",
            .body = read_body,
            .length = 1,
            .code = 14,
        },
        .{
            .name = "readIntLE",
            .body = read_dispatch_body,
            .length = 2,
            .code = 2,
        },
        .{
            .name = "readInt48LE",
            .body = read_body,
            .length = 1,
            .code = 15,
        },
        .{
            .name = "readInt40LE",
            .body = read_body,
            .length = 1,
            .code = 16,
        },
        .{
            .name = "readInt32LE",
            .body = read_body,
            .length = 1,
            .code = 17,
        },
        .{
            .name = "readInt24LE",
            .body = read_body,
            .length = 1,
            .code = 18,
        },
        .{
            .name = "readInt16LE",
            .body = read_body,
            .length = 1,
            .code = 19,
        },
        .{
            .name = "readInt8",
            .body = read_body,
            .length = 1,
            .code = 20,
        },
        .{
            .name = "readIntBE",
            .body = read_dispatch_body,
            .length = 2,
            .code = 3,
        },
        .{
            .name = "readInt48BE",
            .body = read_body,
            .length = 1,
            .code = 21,
        },
        .{
            .name = "readInt40BE",
            .body = read_body,
            .length = 1,
            .code = 22,
        },
        .{
            .name = "readInt32BE",
            .body = read_body,
            .length = 1,
            .code = 23,
        },
        .{
            .name = "readInt24BE",
            .body = read_body,
            .length = 1,
            .code = 24,
        },
        .{
            .name = "readInt16BE",
            .body = read_body,
            .length = 1,
            .code = 25,
        },
        .{
            .name = "readFloatBackwards",
            .body = read_float_body,
            .length = 0,
            .code = 1,
        },
        .{
            .name = "readFloatForwards",
            .body = read_float_body,
            .length = 0,
            .code = 0,
        },
        .{
            .name = "readDoubleBackwards",
            .body = read_float_body,
            .length = 0,
            .code = 3,
        },
        .{
            .name = "readDoubleForwards",
            .body = read_float_body,
            .length = 0,
            .code = 2,
        },
        .{
            .name = "writeBigU_Int64LE",
            .body = write_big_internal_body,
            .length = 5,
            .code = 0,
        },
        .{
            .name = "writeBigUInt64LE",
            .body = write_big_body,
            .length = 1,
            .code = 0,
        },
        .{
            .name = "writeBigU_Int64BE",
            .body = write_big_internal_body,
            .length = 5,
            .code = 1,
        },
        .{
            .name = "writeBigUInt64BE",
            .body = write_big_body,
            .length = 1,
            .code = 1,
        },
        .{
            .name = "writeBigInt64LE",
            .body = write_big_body,
            .length = 1,
            .code = 2,
        },
        .{
            .name = "writeBigInt64BE",
            .body = write_big_body,
            .length = 1,
            .code = 3,
        },
        .{
            .name = "writeUIntLE",
            .body = write_dispatch_body,
            .length = 3,
            .code = 0,
        },
        .{
            .name = "writeU_Int48LE",
            .body = write_u_int_body,
            .length = 5,
            .code = 0,
        },
        .{
            .name = "writeU_Int40LE",
            .body = write_u_int_body,
            .length = 5,
            .code = 1,
        },
        .{
            .name = "writeU_Int32LE",
            .body = write_u_int_body,
            .length = 5,
            .code = 2,
        },
        .{
            .name = "writeUInt32LE",
            .body = write_specific_body,
            .length = 1,
            .code = 0,
        },
        .{
            .name = "writeU_Int24LE",
            .body = write_u_int_body,
            .length = 5,
            .code = 3,
        },
        .{
            .name = "writeU_Int16LE",
            .body = write_u_int_body,
            .length = 5,
            .code = 4,
        },
        .{
            .name = "writeUInt16LE",
            .body = write_specific_body,
            .length = 1,
            .code = 1,
        },
        .{
            .name = "writeU_Int8",
            .body = write_u_int_body,
            .length = 5,
            .code = 5,
        },
        .{
            .name = "writeUInt8",
            .body = write_specific_body,
            .length = 1,
            .code = 2,
        },
        .{
            .name = "writeUIntBE",
            .body = write_dispatch_body,
            .length = 3,
            .code = 1,
        },
        .{
            .name = "writeU_Int48BE",
            .body = write_u_int_body,
            .length = 5,
            .code = 6,
        },
        .{
            .name = "writeU_Int40BE",
            .body = write_u_int_body,
            .length = 5,
            .code = 7,
        },
        .{
            .name = "writeU_Int32BE",
            .body = write_u_int_body,
            .length = 5,
            .code = 8,
        },
        .{
            .name = "writeUInt32BE",
            .body = write_specific_body,
            .length = 1,
            .code = 3,
        },
        .{
            .name = "writeU_Int24BE",
            .body = write_u_int_body,
            .length = 5,
            .code = 9,
        },
        .{
            .name = "writeU_Int16BE",
            .body = write_u_int_body,
            .length = 5,
            .code = 10,
        },
        .{
            .name = "writeUInt16BE",
            .body = write_specific_body,
            .length = 1,
            .code = 4,
        },
        .{
            .name = "writeIntLE",
            .body = write_dispatch_body,
            .length = 3,
            .code = 2,
        },
        .{
            .name = "writeInt32LE",
            .body = write_specific_body,
            .length = 1,
            .code = 5,
        },
        .{
            .name = "writeInt16LE",
            .body = write_specific_body,
            .length = 1,
            .code = 6,
        },
        .{
            .name = "writeInt8",
            .body = write_specific_body,
            .length = 1,
            .code = 7,
        },
        .{
            .name = "writeIntBE",
            .body = write_dispatch_body,
            .length = 3,
            .code = 3,
        },
        .{
            .name = "writeInt32BE",
            .body = write_specific_body,
            .length = 1,
            .code = 8,
        },
        .{
            .name = "writeInt16BE",
            .body = write_specific_body,
            .length = 1,
            .code = 9,
        },
        .{
            .name = "writeDoubleForwards",
            .body = write_float_body,
            .length = 1,
            .code = 2,
        },
        .{
            .name = "writeDoubleBackwards",
            .body = write_float_body,
            .length = 1,
            .code = 3,
        },
        .{
            .name = "writeFloatForwards",
            .body = write_float_body,
            .length = 1,
            .code = 0,
        },
        .{
            .name = "writeFloatBackwards",
            .body = write_float_body,
            .length = 1,
            .code = 1,
        },
    };
    try create_entries(rt, state, &number_entries);
    const fast_buffer = try create_fast_buffer(rt, state);
    set_state_value(rt, state, "FastBuffer", fast_buffer);
    const string_entries = [_]FunctionEntry{
        .{
            .name = "asciiWrite",
            .body = write_string_body,
            .length = 2,
            .code = 0,
        },
        .{
            .name = "latin1Write",
            .body = write_string_body,
            .length = 2,
            .code = 1,
        },
        .{
            .name = "utf8Write",
            .body = write_string_body,
            .length = 2,
            .code = 2,
        },
        .{
            .name = "addBufferPrototypeMethods",
            .body = add_buffer_prototype_methods_body,
            .length = 1,
            .code = 0,
        },
    };
    try create_entries(rt, state, &string_entries);
    const symbol_constructor = try state_value(rt, state, "Symbol");
    const description = node_shared.text_value(rt, "detach_key_for_untransferable_arraybuffer");
    const detach_key = try function.call(rt, symbol_constructor, undefined_value, &.{description});
    assert(value_module.is_symbol(detach_key));
    set_state_value(rt, state, "kDetachKey", detach_key);
    const rest_entries = [_]FunctionEntry{
        .{
            .name = "markAsUntransferable",
            .body = mark_as_untransferable_body,
            .length = 1,
            .code = 0,
        },
        .{
            .name = "isMarkedAsUntransferable",
            .body = is_marked_as_untransferable_body,
            .length = 1,
            .code = 0,
        },
        .{
            .name = "createUnsafeBuffer",
            .body = create_unsafe_buffer_body,
            .length = 1,
            .code = 0,
        },
        .{
            .name = "alignmentPadding",
            .body = alignment_padding_body,
            .length = 1,
            .code = 0,
        },
        .{
            .name = "createUnsafeAlignedBuffer",
            .body = create_unsafe_aligned_buffer_body,
            .length = 2,
            .code = 0,
        },
    };
    try create_entries(rt, state, &rest_entries);
    assert(value_module.is_object(fast_buffer));
}

//
// Creates each function in `entries` as a plain function holding the shared state in
// its first slot and its code in its second, and keeps each in the shared state under
// its name.
//
pub fn create_entries(
    rt: *Runtime,
    state: Value,
    comptime entries: []const FunctionEntry,
) Thrown!void {
    assert(value_module.is_object(state));
    assert(entries.len > 0);
    inline for (entries) |entry| {
        const made = make_plain(rt, entry.body, entry.name, entry.length, state);
        define.slots_of(made)[1] = number_value(@floatFromInt(entry.code));
        assert(object.is_callable(made));
        set_state_value(rt, state, entry.name, made);
    }
}

//
// Creates FastBuffer, a class extending the Uint8Array the primordials gave, whose
// prototype's prototype is Uint8Array.prototype, and returns it. Constructing it
// constructs a Uint8Array with the new target it was given, as the default derived
// constructor's super call did.
//
pub fn create_fast_buffer(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const uint8_array = try state_value(rt, state, "Uint8Array");
    const uint8_prototype = try property_value(rt, uint8_array, "prototype");
    assert(value_module.is_object(uint8_prototype));
    const prototype = object.create_object(rt, uint8_prototype);
    const made = node_shared.create_class(
        rt,
        fast_buffer_body,
        "FastBuffer",
        0,
        prototype,
        uint8_array,
        state,
    );
    assert(value_module.is_object(made));
    return made;
}

//
// Constructs a FastBuffer: throws when called without new, as a class constructor
// does, and otherwise constructs a Uint8Array with every argument and the new target
// given, as the default derived constructor did.
//
pub fn fast_buffer_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "FastBuffer");
    const state = node_shared.state_of(call);
    assert(value_module.is_object(state));
    const uint8_array = try state_value(rt, state, "Uint8Array");
    const made = try function.construct(rt, uint8_array, call.arguments, call.new_target);
    assert(value_module.is_object(made));
    return made;
}

//
// Reads a number from a buffer, for every read declaration whose code the called
// function holds in its second slot: the BigInt reads and the float reads take the
// buffer as `this`, the other reads take it as the first argument, and the offset
// defaults to 0 as each declaration's parameter default gave it.
//
pub fn read_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const code = code_of(call);
    var buf = call.this;
    var offset = argument(call, 0);
    if (code >= 4) {
        buf = argument(call, 0);
        offset = argument(call, 1);
    }
    if (offset == undefined_value) {
        offset = number_value(0);
    }
    const result = try read_value(rt, state, code, buf, offset);
    assert(result != value_module.empty_value);
    return node_shared.finish_construct(made, result);
}

//
// Returns how many bytes the read with `code` reads: eight for the BigInt reads and
// the byte count in each other read's name.
//
pub fn read_size(code: u32) u32 {
    assert(code <= 25);
    const sizes = [_]u32{
        8, 8, 8, 8, 6, 5, 4, 3, 2, 1, 6, 5, 4, 3, 2,
        6, 5, 4, 3, 2, 1, 6, 5, 4, 3, 2,
    };
    const size = sizes[code];
    assert(size >= 1);
    assert(size <= 8);
    return size;
}

//
// Reads the bytes a read touches, in the order the JavaScript read them: the first and
// the last byte first, throwing the bounds error when either is undefined, then the
// bytes between them. Returns them by position in an array of eight values.
//
pub fn checked_bytes(
    rt: *Runtime,
    state: Value,
    buf: Value,
    offset: Value,
    size: u32,
) Thrown![8]Value {
    assert(value_module.is_object(state));
    assert(size >= 1);
    assert(size <= 8);
    try validate_offset_number(rt, state, offset);
    var bytes: [8]Value = [_]Value{undefined_value} ** 8;
    bytes[0] = try element_value(rt, buf, offset);
    const last_index = try add_values(rt, offset, number_value(@floatFromInt(size - 1)));
    bytes[size - 1] = try element_value(rt, buf, last_index);
    if (bytes[0] == undefined_value or bytes[size - 1] == undefined_value) {
        const length = try property_value(rt, buf, "length");
        const limit = try numeric_values(rt, .subtract, length, number_value(@floatFromInt(size)));
        return bounds_error(rt, state, offset, limit, undefined_value);
    }
    var position: u32 = 1;
    while (position + 1 < size) : (position += 1) {
        const index = try add_values(rt, offset, number_value(@floatFromInt(position)));
        bytes[position] = try element_value(rt, buf, index);
    }
    assert(bytes[0] != value_module.empty_value);
    return bytes;
}

//
// Multiplies `value` by `multiplier`, as a read's arithmetic multiplied a byte by a
// power of two.
//
pub fn scaled(rt: *Runtime, value: Value, multiplier: f64) Thrown!Value {
    assert(value != value_module.empty_value);
    assert(multiplier > 0);
    return numeric_values(rt, .multiply, value, number_value(multiplier));
}

//
// Adds the values in `terms` from left to right, as a read's arithmetic added its
// bytes and their scaled forms.
//
pub fn sum_terms(rt: *Runtime, terms: []const Value) Thrown!Value {
    assert(terms.len > 0);
    var total = terms[0];
    for (terms[1..]) |term| {
        total = try add_values(rt, total, term);
    }
    assert(total != value_module.empty_value);
    return total;
}

//
// Shifts `value` left by `bits`, as a read's arithmetic shifted a byte into the sign
// bit with the << operator.
//
pub fn shifted_left(rt: *Runtime, value: Value, bits: f64) Thrown!Value {
    assert(value != value_module.empty_value);
    assert(bits > 0);
    return numeric_values(rt, .shift_left, value, number_value(bits));
}

//
// Adjusts `value` for its sign bit, as a signed read did with
// `value | (value & sign_bit) * multiplier`, which fills the bits above the sign bit
// when it is set.
//
pub fn sign_adjusted(
    rt: *Runtime,
    value: Value,
    sign_bit: f64,
    multiplier: f64,
) Thrown!Value {
    assert(value != value_module.empty_value);
    assert(sign_bit > 0);
    const masked = try numeric_values(rt, .bitwise_and, value, number_value(sign_bit));
    const filled = try scaled(rt, masked, multiplier);
    const adjusted = try numeric_values(rt, .bitwise_or, value, filled);
    assert(adjusted != value_module.empty_value);
    return adjusted;
}

//
// Returns the BigInt of `value`, by the BigInt primordial, as a BigInt read converted
// each half of the number it read.
//
pub fn bigint_of(rt: *Runtime, state: Value, value: Value) Thrown!Value {
    assert(value_module.is_object(state));
    assert(value != value_module.empty_value);
    const made = try call_state(rt, state, "BigInt", undefined_value, &.{value});
    assert(value_module.is_bigint(made));
    return made;
}

//
// Returns `high` shifted left 32 bits as a BigInt plus `low` as a BigInt, in the order
// `high_first` gives: the BigInt reads added the halves in the order their code wrote
// them, which a conversion of either half can observe.
//
pub fn bigint_halves(
    rt: *Runtime,
    state: Value,
    high: Value,
    low: Value,
    high_first: bool,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(high != value_module.empty_value);
    const shift = bigint.from_integer(rt, 32);
    if (high_first) {
        const high_bigint = try bigint_of(rt, state, high);
        const shifted = try numeric_values(rt, .shift_left, high_bigint, shift);
        const low_bigint = try bigint_of(rt, state, low);
        return add_values(rt, shifted, low_bigint);
    }
    const low_bigint = try bigint_of(rt, state, low);
    const high_bigint = try bigint_of(rt, state, high);
    const shifted = try numeric_values(rt, .shift_left, high_bigint, shift);
    return add_values(rt, low_bigint, shifted);
}

//
// Reads the number the read with `code` reads from `buf` at `offset`, by the formula
// node's declaration for that read used, so the arithmetic converts the bytes as it
// did there.
//
pub fn read_value(
    rt: *Runtime,
    state: Value,
    code: u32,
    buf: Value,
    offset: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(code <= 25);
    const bytes = try checked_bytes(rt, state, buf, offset, read_size(code));
    switch (code) {
        0 => {
            const low = try sum_terms(rt, &.{
                bytes[0],
                try scaled(rt, bytes[1], 256),
                try scaled(rt, bytes[2], 65536),
                try scaled(rt, bytes[3], 16777216),
            });
            const high = try sum_terms(rt, &.{
                bytes[4],
                try scaled(rt, bytes[5], 256),
                try scaled(rt, bytes[6], 65536),
                try scaled(rt, bytes[7], 16777216),
            });
            return bigint_halves(rt, state, high, low, false);
        },
        1 => {
            const high = try sum_terms(rt, &.{
                try scaled(rt, bytes[0], 16777216),
                try scaled(rt, bytes[1], 65536),
                try scaled(rt, bytes[2], 256),
                bytes[3],
            });
            const low = try sum_terms(rt, &.{
                try scaled(rt, bytes[4], 16777216),
                try scaled(rt, bytes[5], 65536),
                try scaled(rt, bytes[6], 256),
                bytes[7],
            });
            return bigint_halves(rt, state, high, low, true);
        },
        2 => {
            const high = try sum_terms(rt, &.{
                bytes[4],
                try scaled(rt, bytes[5], 256),
                try scaled(rt, bytes[6], 65536),
                try shifted_left(rt, bytes[7], 24),
            });
            const low = try sum_terms(rt, &.{
                bytes[0],
                try scaled(rt, bytes[1], 256),
                try scaled(rt, bytes[2], 65536),
                try scaled(rt, bytes[3], 16777216),
            });
            return bigint_halves(rt, state, high, low, true);
        },
        3 => {
            const high = try sum_terms(rt, &.{
                try shifted_left(rt, bytes[0], 24),
                try scaled(rt, bytes[1], 65536),
                try scaled(rt, bytes[2], 256),
                bytes[3],
            });
            const low = try sum_terms(rt, &.{
                try scaled(rt, bytes[4], 16777216),
                try scaled(rt, bytes[5], 65536),
                try scaled(rt, bytes[6], 256),
                bytes[7],
            });
            return bigint_halves(rt, state, high, low, true);
        },
        else => {
            return read_number_value(rt, state, code, &bytes);
        },
    }
}

//
// Reads the number the read with `code` reads from the bytes `bytes` holds, for the
// reads of one to six bytes, by the formula node's declaration for that read used.
//
pub fn read_number_value(
    rt: *Runtime,
    state: Value,
    code: u32,
    bytes: *const [8]Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(code >= 4);
    assert(code <= 25);
    switch (code) {
        4 => {
            const high = try sum_terms(rt, &.{ bytes[4], try scaled(rt, bytes[5], 256) });
            return sum_terms(rt, &.{
                bytes[0],
                try scaled(rt, bytes[1], 256),
                try scaled(rt, bytes[2], 65536),
                try scaled(rt, bytes[3], 16777216),
                try scaled(rt, high, 4294967296),
            });
        },
        5 => {
            return sum_terms(rt, &.{
                bytes[0],
                try scaled(rt, bytes[1], 256),
                try scaled(rt, bytes[2], 65536),
                try scaled(rt, bytes[3], 16777216),
                try scaled(rt, bytes[4], 4294967296),
            });
        },
        6 => {
            return sum_terms(rt, &.{
                bytes[0],
                try scaled(rt, bytes[1], 256),
                try scaled(rt, bytes[2], 65536),
                try scaled(rt, bytes[3], 16777216),
            });
        },
        7 => {
            return sum_terms(rt, &.{
                bytes[0],
                try scaled(rt, bytes[1], 256),
                try scaled(rt, bytes[2], 65536),
            });
        },
        8 => {
            return sum_terms(rt, &.{ bytes[0], try scaled(rt, bytes[1], 256) });
        },
        9, 20 => {
            if (code == 9) {
                assert(bytes[0] != value_module.empty_value);
                return bytes[0];
            }
            return sign_adjusted(rt, bytes[0], 128, 33554430);
        },
        10 => {
            const high = try sum_terms(rt, &.{ try scaled(rt, bytes[0], 256), bytes[1] });
            return sum_terms(rt, &.{
                try scaled(rt, high, 4294967296),
                try scaled(rt, bytes[2], 16777216),
                try scaled(rt, bytes[3], 65536),
                try scaled(rt, bytes[4], 256),
                bytes[5],
            });
        },
        11 => {
            return sum_terms(rt, &.{
                try scaled(rt, bytes[0], 4294967296),
                try scaled(rt, bytes[1], 16777216),
                try scaled(rt, bytes[2], 65536),
                try scaled(rt, bytes[3], 256),
                bytes[4],
            });
        },
        12 => {
            return sum_terms(rt, &.{
                try scaled(rt, bytes[0], 16777216),
                try scaled(rt, bytes[1], 65536),
                try scaled(rt, bytes[2], 256),
                bytes[3],
            });
        },
        13 => {
            return sum_terms(rt, &.{
                try scaled(rt, bytes[0], 65536),
                try scaled(rt, bytes[1], 256),
                bytes[2],
            });
        },
        14 => {
            return sum_terms(rt, &.{ try scaled(rt, bytes[0], 256), bytes[1] });
        },
        15 => {
            const high = try sum_terms(rt, &.{ bytes[4], try scaled(rt, bytes[5], 256) });
            const adjusted = try sign_adjusted(rt, high, 32768, 131070);
            return sum_terms(rt, &.{
                try scaled(rt, adjusted, 4294967296),
                bytes[0],
                try scaled(rt, bytes[1], 256),
                try scaled(rt, bytes[2], 65536),
                try scaled(rt, bytes[3], 16777216),
            });
        },
        16 => {
            const adjusted = try sign_adjusted(rt, bytes[4], 128, 33554430);
            return sum_terms(rt, &.{
                try scaled(rt, adjusted, 4294967296),
                bytes[0],
                try scaled(rt, bytes[1], 256),
                try scaled(rt, bytes[2], 65536),
                try scaled(rt, bytes[3], 16777216),
            });
        },
        17 => {
            return sum_terms(rt, &.{
                bytes[0],
                try scaled(rt, bytes[1], 256),
                try scaled(rt, bytes[2], 65536),
                try shifted_left(rt, bytes[3], 24),
            });
        },
        18 => {
            const value = try sum_terms(rt, &.{
                bytes[0],
                try scaled(rt, bytes[1], 256),
                try scaled(rt, bytes[2], 65536),
            });
            return sign_adjusted(rt, value, 8388608, 510);
        },
        19 => {
            const value = try sum_terms(rt, &.{ bytes[0], try scaled(rt, bytes[1], 256) });
            return sign_adjusted(rt, value, 32768, 131070);
        },
        21 => {
            const high = try sum_terms(rt, &.{ bytes[1], try scaled(rt, bytes[0], 256) });
            const adjusted = try sign_adjusted(rt, high, 32768, 131070);
            return sum_terms(rt, &.{
                try scaled(rt, adjusted, 4294967296),
                try scaled(rt, bytes[2], 16777216),
                try scaled(rt, bytes[3], 65536),
                try scaled(rt, bytes[4], 256),
                bytes[5],
            });
        },
        22 => {
            const adjusted = try sign_adjusted(rt, bytes[0], 128, 33554430);
            return sum_terms(rt, &.{
                try scaled(rt, adjusted, 4294967296),
                try scaled(rt, bytes[1], 16777216),
                try scaled(rt, bytes[2], 65536),
                try scaled(rt, bytes[3], 256),
                bytes[4],
            });
        },
        23 => {
            return sum_terms(rt, &.{
                try shifted_left(rt, bytes[0], 24),
                try scaled(rt, bytes[1], 65536),
                try scaled(rt, bytes[2], 256),
                bytes[3],
            });
        },
        24 => {
            const value = try sum_terms(rt, &.{
                try scaled(rt, bytes[0], 65536),
                try scaled(rt, bytes[1], 256),
                bytes[2],
            });
            return sign_adjusted(rt, value, 8388608, 510);
        },
        25 => {
            const value = try sum_terms(rt, &.{ try scaled(rt, bytes[0], 256), bytes[1] });
            return sign_adjusted(rt, value, 32768, 131070);
        },
        else => {
            unreachable;
        },
    }
}

//
// Reads a number of `byteLength` bytes from `this` at `offset`, for readUIntLE,
// readUIntBE, readIntLE and readIntBE, whose code the called function holds in its
// second slot. An undefined offset throws ERR_INVALID_ARG_TYPE and a byte length
// outside 1 to 6 throws the bounds error naming byteLength, as node's declarations
// did.
//
pub fn read_dispatch_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const code = code_of(call);
    const offset = argument(call, 0);
    const byte_length = argument(call, 1);
    if (offset == undefined_value) {
        const name = node_shared.text_value(rt, "offset");
        const kind = node_shared.text_value(rt, "number");
        return throw_state_error(rt, state, "ERR_INVALID_ARG_TYPE", &.{ name, kind, offset });
    }
    const internal_name = read_dispatch_name(code, byte_length);
    if (internal_name.len == 0) {
        const type_name = node_shared.text_value(rt, "byteLength");
        return bounds_error(rt, state, byte_length, number_value(6), type_name);
    }
    const arguments = [_]Value{ call.this, offset };
    const result = try call_state(rt, state, internal_name, undefined_value, &arguments);
    assert(result != value_module.empty_value);
    return node_shared.finish_construct(made, result);
}

//
// Returns the name of the internal read function a dispatch read with `code` calls for
// `byte_length` bytes, checking the lengths in node's order 6, 5, 3, 4, 2, 1, or an
// empty name for a byte length no read has.
//
pub fn read_dispatch_name(code: u32, byte_length: Value) []const u8 {
    assert(code <= 3);
    assert(byte_length != value_module.empty_value);
    const names = [4][7][]const u8{
        .{
            "",
            "readUInt8",
            "readUInt16LE",
            "readUInt24LE",
            "readUInt32LE",
            "readUInt40LE",
            "readUInt48LE",
        },
        .{
            "",
            "readUInt8",
            "readUInt16BE",
            "readUInt24BE",
            "readUInt32BE",
            "readUInt40BE",
            "readUInt48BE",
        },
        .{
            "",
            "readInt8",
            "readInt16LE",
            "readInt24LE",
            "readInt32LE",
            "readInt40LE",
            "readInt48LE",
        },
        .{
            "",
            "readInt8",
            "readInt16BE",
            "readInt24BE",
            "readInt32BE",
            "readInt40BE",
            "readInt48BE",
        },
    };
    const order = [_]f64{ 6, 5, 3, 4, 2, 1 };
    for (order) |length| {
        if (value_module.is_number(byte_length)) {
            if (value_module.to_number_unchecked(byte_length) == length) {
                const name = names[code][@intFromFloat(length)];
                assert(name.len > 0);
                return name;
            }
        }
    }
    return "";
}

//
// Reads a float or double from `this` at `offset`, for readFloatForwards,
// readFloatBackwards, readDoubleForwards and readDoubleBackwards, whose code the
// called function holds in its second slot. The bytes go through the temporary float
// array the module made, in the order the declaration assigned them.
//
pub fn read_float_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const code = code_of(call);
    var offset = argument(call, 0);
    if (offset == undefined_value) {
        offset = number_value(0);
    }
    const result = try read_float_value(rt, state, code, call.this, offset);
    assert(result != value_module.empty_value);
    return node_shared.finish_construct(made, result);
}

//
// Returns the float or double the read with `code` reads from `buf` at `offset`:
// forwards copies the bytes into the temporary array in order, backwards in reverse
// order, and the float array's first element is the result.
//
pub fn read_float_value(
    rt: *Runtime,
    state: Value,
    code: u32,
    buf: Value,
    offset: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(code <= 3);
    var size: u32 = 4;
    var array_name: []const u8 = "float32Array";
    var bytes_name: []const u8 = "uInt8Float32Array";
    if (code >= 2) {
        size = 8;
        array_name = "float64Array";
        bytes_name = "uInt8Float64Array";
    }
    const bytes = try checked_bytes(rt, state, buf, offset, size);
    const byte_array = try state_value(rt, state, bytes_name);
    const backwards = code == 1 or code == 3;
    var position: u32 = 0;
    while (position < size) : (position += 1) {
        var target = position;
        if (backwards) {
            target = size - 1 - position;
        }
        const index = number_value(@floatFromInt(target));
        try assign_element(rt, byte_array, index, bytes[position]);
    }
    const float_array = try state_value(rt, state, array_name);
    const result = try element_value(rt, float_array, number_value(0));
    assert(result != value_module.empty_value);
    return result;
}

//
// Writes a BigInt into a buffer, for writeBigU_Int64LE and writeBigU_Int64BE, whose
// code the called function holds in its second slot: the buffer, value, offset and
// the smallest and largest values accepted are its arguments.
//
pub fn write_big_internal_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const result = try write_big_value(
        rt,
        state,
        code_of(call),
        argument(call, 0),
        argument(call, 1),
        argument(call, 2),
        argument(call, 3),
        argument(call, 4),
    );
    assert(result != value_module.empty_value);
    return node_shared.finish_construct(made, result);
}

//
// Writes a BigInt into `this`, for writeBigUInt64LE, writeBigUInt64BE,
// writeBigInt64LE and writeBigInt64BE, whose code the called function holds in its
// second slot. The offset defaults to 0 and the accepted range is the unsigned or
// signed 64-bit range the declaration gave its internal write.
//
pub fn write_big_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const code = code_of(call);
    var offset = argument(call, 1);
    if (offset == undefined_value) {
        offset = number_value(0);
    }
    var min = bigint.from_literal(rt, "0n");
    var max = bigint.from_literal(rt, "0xffffffffffffffffn");
    var internal_name: []const u8 = "writeBigU_Int64LE";
    if (code == 1) {
        internal_name = "writeBigU_Int64BE";
    }
    if (code >= 2) {
        min = bigint.negate(rt, bigint.from_literal(rt, "0x8000000000000000n"));
        max = bigint.from_literal(rt, "0x7fffffffffffffffn");
        internal_name = "writeBigU_Int64LE";
        if (code == 3) {
            internal_name = "writeBigU_Int64BE";
        }
    }
    const arguments = [_]Value{ call.this, argument(call, 0), offset, min, max };
    const result = try call_state(rt, state, internal_name, undefined_value, &arguments);
    assert(result != value_module.empty_value);
    return node_shared.finish_construct(made, result);
}

//
// Writes the BigInt `value` into `buf` at `offset`, little-endian when `code` is 0
// and big-endian when it is 1, checking it against `min` and `max`, and returns the
// offset after the eight bytes. The low and high halves go through the Number
// primordial, as node's internal writes converted them.
//
pub fn write_big_value(
    rt: *Runtime,
    state: Value,
    code: u32,
    buf: Value,
    value: Value,
    offset: Value,
    min: Value,
    max: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(code <= 1);
    try check_int(rt, state, value, min, max, buf, offset, 7);
    const mask = bigint.from_literal(rt, "0xffffffffn");
    const low_bits = try numeric_values(rt, .bitwise_and, value, mask);
    var low = try call_state(rt, state, "Number", undefined_value, &.{low_bits});
    const shift = bigint.from_integer(rt, 32);
    const high_shifted = try numeric_values(rt, .shift_right, value, shift);
    const high_bits = try numeric_values(rt, .bitwise_and, high_shifted, mask);
    var high = try call_state(rt, state, "Number", undefined_value, &.{high_bits});
    var position: u32 = 0;
    while (position < 8) : (position += 1) {
        var byte = low;
        if (position >= 4) {
            byte = high;
        }
        var target = position;
        if (code == 1) {
            target = 7 - position;
        }
        const index = try add_values(rt, offset, number_value(@floatFromInt(target)));
        try assign_element(rt, buf, index, byte);
        if (position < 4) {
            low = try numeric_values(rt, .shift_right, low, number_value(8));
        } else {
            high = try numeric_values(rt, .shift_right, high, number_value(8));
        }
    }
    const result = try add_values(rt, offset, number_value(8));
    assert(result != value_module.empty_value);
    return result;
}

//
// Writes a number into a buffer, for the internal writeU_Int functions, whose code
// the called function holds in its second slot: the buffer, value, offset and the
// smallest and largest values accepted are its arguments, and the code gives the byte
// count and the byte order.
//
pub fn write_u_int_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const result = try write_u_int_value(
        rt,
        state,
        code_of(call),
        argument(call, 0),
        argument(call, 1),
        argument(call, 2),
        argument(call, 3),
        argument(call, 4),
    );
    assert(result != value_module.empty_value);
    return node_shared.finish_construct(made, result);
}

//
// Returns how many bytes the internal write with `code` writes, and whether it writes
// them big-endian through the second return value's name in the comment of
// write_u_int_value: codes 0 to 5 are little-endian writes of 6, 5, 4, 3, 2 and 1
// bytes, and codes 6 to 10 are big-endian writes of 6, 5, 4, 3 and 2 bytes.
//
pub fn write_u_int_size(code: u32) u32 {
    assert(code <= 10);
    const sizes = [_]u32{ 6, 5, 4, 3, 2, 1, 6, 5, 4, 3, 2 };
    const size = sizes[code];
    assert(size >= 1);
    assert(size <= 6);
    return size;
}

//
// Writes the number `value` into `buf` at `offset` in the byte count and order
// `code` gives, checking it against `min` and `max`, and returns the offset after the
// bytes, by the assignments node's internal write for that size and order used.
//
pub fn write_u_int_value(
    rt: *Runtime,
    state: Value,
    code: u32,
    buf: Value,
    given_value: Value,
    offset: Value,
    min: Value,
    max: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(code <= 10);
    const size = write_u_int_size(code);
    const big_endian = code >= 6;
    const converted = try conversions.to_number(rt, given_value);
    var value = number_value(converted);
    if (size == 1) {
        return write_u_int8_value(rt, state, buf, value, offset, min, max);
    }
    try check_int(rt, state, value, min, max, buf, offset, @floatFromInt(size - 1));
    var high = undefined_value;
    if (size >= 5) {
        high = try write_high_part(rt, state, value, size);
    }
    if (big_endian and size >= 5) {
        try write_big_endian_high(rt, buf, offset, size, high);
        try write_low_bytes(rt, buf, offset, size, true, value);
        const result = try add_values(rt, offset, number_value(@floatFromInt(size)));
        assert(result != value_module.empty_value);
        return result;
    }
    var position: u32 = 0;
    while (position < size) : (position += 1) {
        var target = position;
        if (big_endian) {
            target = size - 1 - position;
        }
        var byte = value;
        if (position >= 4) {
            byte = high;
            if (size == 6 and position == 5) {
                byte = try numeric_values(rt, .shift_right_unsigned, high, number_value(8));
            }
        }
        const index = try add_values(rt, offset, number_value(@floatFromInt(target)));
        try assign_element(rt, buf, index, byte);
        if (position < 4) {
            value = try numeric_values(rt, .shift_right_unsigned, value, number_value(8));
        }
    }
    const result = try add_values(rt, offset, number_value(@floatFromInt(size)));
    assert(result != value_module.empty_value);
    return result;
}

//
// Writes the high byte or bytes of a big-endian write of five or six bytes at
// `offset`, before the low bytes, as node's internal big-endian writes assigned them
// first.
//
pub fn write_big_endian_high(
    rt: *Runtime,
    buf: Value,
    offset: Value,
    size: u32,
    high: Value,
) Thrown!void {
    assert(size >= 5);
    assert(size <= 6);
    if (size == 6) {
        const top = try numeric_values(rt, .shift_right_unsigned, high, number_value(8));
        try assign_element(rt, buf, offset, top);
        const second = try add_values(rt, offset, number_value(1));
        try assign_element(rt, buf, second, high);
        return;
    }
    try assign_element(rt, buf, offset, high);
    assert(high != value_module.empty_value);
}

//
// Writes the low four bytes of `value` into `buf` at `offset` in a write of `size`
// bytes, shifting the value right by eight bits after each byte as node's internal
// writes did, from the last byte backwards when the write is big-endian.
//
pub fn write_low_bytes(
    rt: *Runtime,
    buf: Value,
    offset: Value,
    size: u32,
    big_endian: bool,
    given_value: Value,
) Thrown!void {
    assert(size >= 5);
    assert(size <= 6);
    var value = given_value;
    var position: u32 = 0;
    while (position < 4) : (position += 1) {
        var target = position;
        if (big_endian) {
            target = size - 1 - position;
        }
        const index = try add_values(rt, offset, number_value(@floatFromInt(target)));
        try assign_element(rt, buf, index, value);
        value = try numeric_values(rt, .shift_right_unsigned, value, number_value(8));
    }
    assert(value != value_module.empty_value);
}

//
// Returns the part of `value` above its low four bytes, as the internal writes of
// five and six bytes worked it out: MathFloor of the value times 2 to the -32, for
// six bytes, and the same for five bytes where node's write kept the value itself and
// floored it as it assigned the fifth byte, which gives the same byte.
//
pub fn write_high_part(rt: *Runtime, state: Value, value: Value, size: u32) Thrown!Value {
    assert(value_module.is_object(state));
    assert(size >= 5);
    assert(size <= 6);
    const part = try scaled(rt, value, 0.00000000023283064365386963);
    const floored = try call_state(rt, state, "MathFloor", undefined_value, &.{part});
    assert(floored != value_module.empty_value);
    return floored;
}

//
// Writes the one-byte number `value` into `buf` at `offset`, checking it against
// `min` and `max` and the offset against the buffer, and returns the offset after the
// byte, as node's writeU_Int8 does, which cannot use checkInt because it checks two
// entries.
//
pub fn write_u_int8_value(
    rt: *Runtime,
    state: Value,
    buf: Value,
    value: Value,
    offset: Value,
    min: Value,
    max: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(value_module.is_number(value));
    try validate_offset_number(rt, state, offset);
    var outside = try compare_values(rt, .greater, value, max);
    if (!outside) {
        outside = try compare_values(rt, .less, value, min);
    }
    if (outside) {
        const range = try join_text(rt, &.{
            node_shared.text_value(rt, ">= "),
            try to_text(rt, min),
            node_shared.text_value(rt, " and <= "),
            try to_text(rt, max),
        });
        return throw_state_error(rt, state, "ERR_OUT_OF_RANGE", &.{
            node_shared.text_value(rt, "value"),
            range,
            value,
        });
    }
    const current = try element_value(rt, buf, offset);
    if (current == undefined_value) {
        const length = try property_value(rt, buf, "length");
        const limit = try numeric_values(rt, .subtract, length, number_value(1));
        return bounds_error(rt, state, offset, limit, undefined_value);
    }
    try assign_element(rt, buf, offset, value);
    const result = try add_values(rt, offset, number_value(1));
    assert(result != value_module.empty_value);
    return result;
}

//
// Returns the internal write and the accepted range a specific write with `code`
// uses: writeUInt32LE, writeUInt16LE, writeUInt8, writeUInt32BE, writeUInt16BE,
// writeInt32LE, writeInt16LE, writeInt8, writeInt32BE and writeInt16BE in that order.
//
pub fn specific_write_descriptor(code: u32) WriteDescriptor {
    assert(code <= 9);
    const descriptors = [_]WriteDescriptor{
        .{
            .internal_name = "writeU_Int32LE",
            .min = 0,
            .max = 4294967295,
        },
        .{
            .internal_name = "writeU_Int16LE",
            .min = 0,
            .max = 65535,
        },
        .{
            .internal_name = "writeU_Int8",
            .min = 0,
            .max = 255,
        },
        .{
            .internal_name = "writeU_Int32BE",
            .min = 0,
            .max = 4294967295,
        },
        .{
            .internal_name = "writeU_Int16BE",
            .min = 0,
            .max = 65535,
        },
        .{
            .internal_name = "writeU_Int32LE",
            .min = -2147483648,
            .max = 2147483647,
        },
        .{
            .internal_name = "writeU_Int16LE",
            .min = -32768,
            .max = 32767,
        },
        .{
            .internal_name = "writeU_Int8",
            .min = -128,
            .max = 127,
        },
        .{
            .internal_name = "writeU_Int32BE",
            .min = -2147483648,
            .max = 2147483647,
        },
        .{
            .internal_name = "writeU_Int16BE",
            .min = -32768,
            .max = 32767,
        },
    };
    const descriptor = descriptors[code];
    assert(descriptor.internal_name.len > 0);
    assert(descriptor.max > descriptor.min);
    return descriptor;
}

//
// Writes a number into `this`, for the specific writes such as writeUInt32LE, whose
// code the called function holds in its second slot, through the internal write and
// accepted range the declaration gave it. The offset defaults to 0.
//
pub fn write_specific_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    var offset = argument(call, 1);
    if (offset == undefined_value) {
        offset = number_value(0);
    }
    const descriptor = specific_write_descriptor(code_of(call));
    const arguments = [_]Value{
        call.this,
        argument(call, 0),
        offset,
        number_value(descriptor.min),
        number_value(descriptor.max),
    };
    const result = try call_state(rt, state, descriptor.internal_name, undefined_value, &arguments);
    assert(result != value_module.empty_value);
    return node_shared.finish_construct(made, result);
}

//
// Writes a number of `byteLength` bytes into `this` at `offset`, for writeUIntLE,
// writeUIntBE, writeIntLE and writeIntBE, whose code the called function holds in its
// second slot. A byte length outside 1 to 6 throws the bounds error naming
// byteLength, as node's declarations did.
//
pub fn write_dispatch_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const descriptor = dispatch_write_descriptor(code_of(call), argument(call, 2));
    if (descriptor.internal_name.len == 0) {
        const type_name = node_shared.text_value(rt, "byteLength");
        return bounds_error(rt, state, argument(call, 2), number_value(6), type_name);
    }
    const arguments = [_]Value{
        call.this,
        argument(call, 0),
        argument(call, 1),
        number_value(descriptor.min),
        number_value(descriptor.max),
    };
    const result = try call_state(rt, state, descriptor.internal_name, undefined_value, &arguments);
    assert(result != value_module.empty_value);
    return node_shared.finish_construct(made, result);
}

//
// Returns the internal write and accepted range a dispatch write with `code` uses for
// `byte_length` bytes, checking the lengths in node's order 6, 5, 3, 4, 2, 1, or a
// descriptor with an empty name for a byte length no write has. Codes 0 and 1 are the
// unsigned little-endian and big-endian writes, and codes 2 and 3 the signed ones.
//
pub fn dispatch_write_descriptor(code: u32, byte_length: Value) WriteDescriptor {
    assert(code <= 3);
    assert(byte_length != value_module.empty_value);
    const order = [_]f64{ 6, 5, 3, 4, 2, 1 };
    for (order) |length| {
        if (value_module.is_number(byte_length)) {
            if (value_module.to_number_unchecked(byte_length) == length) {
                return dispatch_write_for_length(code, @intFromFloat(length));
            }
        }
    }
    return .{
        .internal_name = "",
        .min = 0,
        .max = 0,
    };
}

//
// Returns the internal write and accepted range a dispatch write with `code` uses for
// `length` bytes, which is between 1 and 6.
//
pub fn dispatch_write_for_length(code: u32, length: u32) WriteDescriptor {
    assert(code <= 3);
    assert(length >= 1);
    assert(length <= 6);
    const little_names = [_][]const u8{
        "", "writeU_Int8", "writeU_Int16LE", "writeU_Int24LE",
        "writeU_Int32LE", "writeU_Int40LE", "writeU_Int48LE",
    };
    const big_names = [_][]const u8{
        "", "writeU_Int8", "writeU_Int16BE", "writeU_Int24BE",
        "writeU_Int32BE", "writeU_Int40BE", "writeU_Int48BE",
    };
    const unsigned_max = [_]f64{
        0, 255, 65535, 16777215, 4294967295, 1099511627775, 281474976710655,
    };
    const signed_min = [_]f64{
        0, -128, -32768, -8388608, -2147483648, -549755813888, -140737488355328,
    };
    const signed_max = [_]f64{ 0, 127, 32767, 8388607, 2147483647, 549755813887, 140737488355327 };
    var descriptor: WriteDescriptor = .{
        .internal_name = little_names[length],
        .min = 0,
        .max = unsigned_max[length],
    };
    if (code == 1 or code == 3) {
        descriptor.internal_name = big_names[length];
    }
    if (code >= 2) {
        descriptor.min = signed_min[length];
        descriptor.max = signed_max[length];
    }
    assert(descriptor.internal_name.len > 0);
    return descriptor;
}

//
// Writes a float or double into `this`, for writeFloatForwards, writeFloatBackwards,
// writeDoubleForwards and writeDoubleBackwards, whose code the called function holds
// in its second slot. The offset defaults to 0 and the result is the offset after the
// bytes.
//
pub fn write_float_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    var offset = argument(call, 1);
    if (offset == undefined_value) {
        offset = number_value(0);
    }
    const value = argument(call, 0);
    const result = try write_float_value(rt, state, code_of(call), call.this, value, offset);
    assert(result != value_module.empty_value);
    return node_shared.finish_construct(made, result);
}

//
// Writes `given_value` as a float or double into `buf` at `offset`, in the byte order
// `code` gives, through the temporary float array the module made, and returns the
// offset after the bytes. The value is converted to a number first, as the unary plus
// in node's declarations converted it, before the bounds are checked.
//
pub fn write_float_value(
    rt: *Runtime,
    state: Value,
    code: u32,
    buf: Value,
    given_value: Value,
    offset: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(code <= 3);
    const converted = try conversions.to_number(rt, given_value);
    const value = number_value(converted);
    var size: u32 = 4;
    var array_name: []const u8 = "float32Array";
    var bytes_name: []const u8 = "uInt8Float32Array";
    if (code >= 2) {
        size = 8;
        array_name = "float64Array";
        bytes_name = "uInt8Float64Array";
    }
    try check_bounds(rt, state, buf, offset, @floatFromInt(size - 1));
    const float_array = try state_value(rt, state, array_name);
    try assign_element(rt, float_array, number_value(0), value);
    const byte_array = try state_value(rt, state, bytes_name);
    const backwards = code == 1 or code == 3;
    var position: u32 = 0;
    while (position < size) : (position += 1) {
        var source = position;
        if (backwards) {
            source = size - 1 - position;
        }
        const byte = try element_value(rt, byte_array, number_value(@floatFromInt(source)));
        const index = try add_values(rt, offset, number_value(@floatFromInt(position)));
        try assign_element(rt, buf, index, byte);
    }
    const result = try add_values(rt, offset, number_value(@floatFromInt(size)));
    assert(result != value_module.empty_value);
    return result;
}

//
// Writes a string into a buffer, for asciiWrite, latin1Write and utf8Write, whose
// code the called function holds in its second slot: the buffer, string, offset and
// length are its arguments, the offset defaults to 0, and an offset or length outside
// the buffer throws ERR_BUFFER_OUT_OF_BOUNDS naming it.
//
pub fn write_string_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    var offset = argument(call, 2);
    if (offset == undefined_value) {
        offset = number_value(0);
    }
    const result = try write_string_value(
        rt,
        state,
        code_of(call),
        argument(call, 0),
        argument(call, 1),
        offset,
        argument(call, 3),
    );
    assert(result != value_module.empty_value);
    return node_shared.finish_construct(made, result);
}

//
// Writes `text` into `buf` from `offset` for at most `given_length` bytes in the
// encoding `code` gives, through the static write node:internal/buffer-binding gave
// for that encoding, and returns how many bytes it wrote.
//
pub fn write_string_value(
    rt: *Runtime,
    state: Value,
    code: u32,
    buf: Value,
    text: Value,
    given_offset: Value,
    given_length: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(code <= 2);
    const offset = try call_state(rt, state, "Number", undefined_value, &.{given_offset});
    var outside = try compare_values(rt, .less, offset, number_value(0));
    if (!outside) {
        const byte_length = try property_value(rt, buf, "byteLength");
        outside = try compare_values(rt, .greater, offset, byte_length);
    }
    if (outside) {
        const name = node_shared.text_value(rt, "offset");
        return throw_state_error(rt, state, "ERR_BUFFER_OUT_OF_BOUNDS", &.{name});
    }
    var length = given_length;
    if (length == undefined_value) {
        const byte_length = try property_value(rt, buf, "byteLength");
        length = try numeric_values(rt, .subtract, byte_length, offset);
    } else {
        length = try call_state(rt, state, "Number", undefined_value, &.{length});
    }
    var length_outside = try compare_values(rt, .less, length, number_value(0));
    if (!length_outside) {
        const byte_length = try property_value(rt, buf, "byteLength");
        const room = try numeric_values(rt, .subtract, byte_length, offset);
        length_outside = try compare_values(rt, .greater, length, room);
    }
    if (length_outside) {
        const name = node_shared.text_value(rt, "length");
        return throw_state_error(rt, state, "ERR_BUFFER_OUT_OF_BOUNDS", &.{name});
    }
    const static_names = [_][]const u8{
        "asciiWriteStatic", "latin1WriteStatic", "utf8WriteStatic",
    };
    const arguments = [_]Value{ buf, text, offset, length };
    const result = try call_state(rt, state, static_names[code], undefined_value, &arguments);
    assert(result != value_module.empty_value);
    return result;
}

//
// addBufferPrototypeMethods(proto): assigns the read and write methods for numbers
// and the slice and write methods for strings onto `proto`, in node's order, each
// enumerable, writable and configurable as an assignment makes it. The wrappers for
// the reads that take a buffer, the slices and the writes are new anonymous functions
// on every call, as the function expressions in node's code made them.
//
pub fn add_buffer_prototype_methods_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    try add_buffer_prototype_methods(rt, state, argument(call, 0));
    assert(value_module.is_object(state));
    return node_shared.finish_construct(made, undefined_value);
}

//
// Assigns the buffer prototype methods onto `proto` for addBufferPrototypeMethods.
//
pub fn add_buffer_prototype_methods(rt: *Runtime, state: Value, proto: Value) Thrown!void {
    assert(value_module.is_object(state));
    assert(proto != value_module.empty_value);
    const direct_names = [_][]const u8{
        "readBigUInt64LE", "readBigUInt64BE", "readBigUInt64LE", "readBigUInt64BE",
        "readBigInt64LE", "readBigInt64BE",
        "writeBigUInt64LE", "writeBigUInt64BE", "writeBigUInt64LE", "writeBigUInt64BE",
        "writeBigInt64LE", "writeBigInt64BE",
    };
    const direct_targets = [_][]const u8{
        "readBigUInt64LE", "readBigUInt64BE", "readBigUint64LE", "readBigUint64BE",
        "readBigInt64LE", "readBigInt64BE",
        "writeBigUInt64LE", "writeBigUInt64BE", "writeBigUint64LE", "writeBigUint64BE",
        "writeBigInt64LE", "writeBigInt64BE",
    };
    for (direct_names, direct_targets) |name, target| {
        const method = try state_value(rt, state, name);
        try assign_named(rt, proto, target, method);
    }
    try add_read_methods(rt, state, proto);
    try add_write_methods(rt, state, proto);
    try add_float_methods(rt, state, proto);
    try add_slice_methods(rt, state, proto);
    try add_string_write_methods(rt, state, proto);
    assert(proto != value_module.exception_value);
}

//
// Assigns the integer read methods onto `proto`, in node's order, making the
// anonymous wrapper for each read that takes a buffer and reusing it for the Uint
// spelling of the same read.
//
pub fn add_read_methods(rt: *Runtime, state: Value, proto: Value) Thrown!void {
    assert(value_module.is_object(state));
    assert(proto != value_module.empty_value);
    const groups = [_]ReadMethodGroup{
        .{
            .dispatch = "readUIntLE",
            .wrapped = &.{ "readUInt32LE", "readUInt16LE", "readUInt8" },
            .targets = &.{ "readUInt32LE", "readUInt16LE", "readUInt8" },
            .alias_dispatch = "readUintLE",
            .alias_targets = &.{ "readUint32LE", "readUint16LE", "readUint8" },
        },
        .{
            .dispatch = "readUIntBE",
            .wrapped = &.{ "readUInt32BE", "readUInt16BE" },
            .targets = &.{ "readUInt32BE", "readUInt16BE" },
            .alias_dispatch = "readUintBE",
            .alias_targets = &.{ "readUint32BE", "readUint16BE" },
        },
        .{
            .dispatch = "readIntLE",
            .wrapped = &.{ "readInt32LE", "readInt16LE", "readInt8" },
            .targets = &.{ "readInt32LE", "readInt16LE", "readInt8" },
            .alias_dispatch = "",
            .alias_targets = &.{},
        },
        .{
            .dispatch = "readIntBE",
            .wrapped = &.{ "readInt32BE", "readInt16BE" },
            .targets = &.{ "readInt32BE", "readInt16BE" },
            .alias_dispatch = "",
            .alias_targets = &.{},
        },
    };
    for (groups) |group| {
        const dispatch = try state_value(rt, state, group.dispatch);
        try assign_named(rt, proto, group.dispatch, dispatch);
        var wrappers: [3]Value = [_]Value{undefined_value} ** 3;
        for (group.wrapped, group.targets, 0..) |name, target, position| {
            const internal = try state_value(rt, state, name);
            wrappers[position] = make_wrapper(rt, state, internal, 0, 1);
            try assign_named(rt, proto, target, wrappers[position]);
        }
        if (group.alias_dispatch.len > 0) {
            try assign_named(rt, proto, group.alias_dispatch, dispatch);
            for (group.alias_targets, 0..) |target, position| {
                try assign_named(rt, proto, target, wrappers[position]);
            }
        }
    }
    assert(proto != value_module.exception_value);
}

//
// Assigns the integer write methods onto `proto`, in node's order, with the Uint
// spellings holding the same functions as the UInt spellings.
//
pub fn add_write_methods(rt: *Runtime, state: Value, proto: Value) Thrown!void {
    assert(value_module.is_object(state));
    assert(proto != value_module.empty_value);
    const names = [_][]const u8{
        "writeUIntLE", "writeUInt32LE", "writeUInt16LE", "writeUInt8",
        "writeUIntBE", "writeUInt32BE", "writeUInt16BE",
        "writeUIntLE", "writeUInt32LE", "writeUInt16LE", "writeUInt8",
        "writeUIntBE", "writeUInt32BE", "writeUInt16BE",
        "writeIntLE", "writeInt32LE", "writeInt16LE", "writeInt8",
        "writeIntBE", "writeInt32BE", "writeInt16BE",
    };
    const targets = [_][]const u8{
        "writeUIntLE", "writeUInt32LE", "writeUInt16LE", "writeUInt8",
        "writeUIntBE", "writeUInt32BE", "writeUInt16BE",
        "writeUintLE", "writeUint32LE", "writeUint16LE", "writeUint8",
        "writeUintBE", "writeUint32BE", "writeUint16BE",
        "writeIntLE", "writeInt32LE", "writeInt16LE", "writeInt8",
        "writeIntBE", "writeInt32BE", "writeInt16BE",
    };
    for (names, targets) |name, target| {
        const method = try state_value(rt, state, name);
        try assign_named(rt, proto, target, method);
    }
    assert(proto != value_module.exception_value);
}

//
// Assigns the float read and write methods onto `proto`, choosing the forwards or
// backwards declaration for each by whether the machine is big-endian, as node's code
// chose when it assigned them.
//
pub fn add_float_methods(rt: *Runtime, state: Value, proto: Value) Thrown!void {
    assert(value_module.is_object(state));
    assert(proto != value_module.empty_value);
    const big_endian_value = try state_value(rt, state, "bigEndian");
    const big_endian = conversions.to_boolean(big_endian_value);
    const targets = [_][]const u8{
        "readFloatLE", "readFloatBE", "readDoubleLE", "readDoubleBE",
        "writeFloatLE", "writeFloatBE", "writeDoubleLE", "writeDoubleBE",
    };
    const little_names = [_][]const u8{
        "readFloatForwards", "readFloatBackwards", "readDoubleForwards", "readDoubleBackwards",
        "writeFloatForwards", "writeFloatBackwards", "writeDoubleForwards", "writeDoubleBackwards",
    };
    const big_names = [_][]const u8{
        "readFloatBackwards", "readFloatForwards", "readDoubleBackwards", "readDoubleForwards",
        "writeFloatBackwards", "writeFloatForwards", "writeDoubleBackwards", "writeDoubleForwards",
    };
    for (targets, little_names, big_names) |target, little_name, big_name| {
        var name = little_name;
        if (big_endian) {
            name = big_name;
        }
        const method = try state_value(rt, state, name);
        try assign_named(rt, proto, target, method);
    }
    assert(proto != value_module.exception_value);
}

//
// Assigns the slice methods onto `proto`, in node's order, each a new anonymous
// wrapper calling the slice node:internal/buffer-binding gave for its encoding with
// `this`, start and end.
//
pub fn add_slice_methods(rt: *Runtime, state: Value, proto: Value) Thrown!void {
    assert(value_module.is_object(state));
    assert(proto != value_module.empty_value);
    const names = [_][]const u8{
        "asciiSlice", "base64Slice", "base64urlSlice", "latin1Slice",
        "hexSlice", "ucs2Slice", "utf8Slice",
    };
    for (names) |name| {
        const slice = try state_value(rt, state, name);
        const wrapper = make_wrapper(rt, state, slice, 1, 2);
        try assign_named(rt, proto, name, wrapper);
    }
    assert(proto != value_module.exception_value);
}

//
// Assigns the string write methods onto `proto`, in node's order, each a new anonymous
// wrapper calling the write for its encoding with `this`, the string, offset and
// length. The ascii, latin1 and utf8 writes are this module's own and the rest are
// node:internal/buffer-binding's.
//
pub fn add_string_write_methods(rt: *Runtime, state: Value, proto: Value) Thrown!void {
    assert(value_module.is_object(state));
    assert(proto != value_module.empty_value);
    const names = [_][]const u8{
        "asciiWrite", "base64Write", "base64urlWrite", "latin1Write",
        "hexWrite", "ucs2Write", "utf8Write",
    };
    for (names) |name| {
        const write = try state_value(rt, state, name);
        const wrapper = make_wrapper(rt, state, write, 2, 3);
        try assign_named(rt, proto, name, wrapper);
    }
    assert(proto != value_module.exception_value);
}

//
// Makes an anonymous plain function of `length` parameters calling `internal` with
// `this` first and then its arguments, as the function expressions in
// addBufferPrototypeMethods made one for each read, slice and write. The code in its
// third slot is how many arguments it passes on: one for a read, two for a slice and
// three for a write.
//
pub fn make_wrapper(rt: *Runtime, state: Value, internal: Value, code: u32, length: u32) Value {
    assert(value_module.is_object(state));
    assert(value_module.is_object(internal));
    const made = make_plain(rt, wrapper_body, "", length, state);
    define.slots_of(made)[1] = internal;
    define.slots_of(made)[2] = number_value(@floatFromInt(code));
    assert(object.is_callable(made));
    return made;
}

//
// Calls the function the called wrapper holds in its second slot with `this` and the
// arguments its code in the third slot counts, and returns what it returns.
//
pub fn wrapper_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    assert(value_module.is_object(state));
    const internal = define.slots_of(call.callee)[1];
    const code_value = define.slots_of(call.callee)[2];
    const code = value_module.to_number_unchecked(code_value);
    var arguments = [_]Value{ call.this, argument(call, 0), argument(call, 1), argument(call, 2) };
    var count: usize = 2;
    if (code == 1) {
        count = 3;
    }
    if (code == 2) {
        count = 4;
    }
    const result = try function.call(rt, internal, undefined_value, arguments[0..count]);
    assert(result != value_module.empty_value);
    return node_shared.finish_construct(made, result);
}

//
// markAsUntransferable(obj): marks `obj` as untransferable in the module's WeakSet,
// and gives an ArrayBuffer the detach key through node:internal/buffer-binding. A
// primitive is already untransferable, so it returns without marking one.
//
pub fn mark_as_untransferable_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const obj = argument(call, 0);
    if (!value_module.is_object(obj)) {
        return node_shared.finish_construct(made, undefined_value);
    }
    const objects = try state_value(rt, state, "untransferableObjects");
    _ = try node_shared.call_method(rt, objects, "add", &.{obj});
    const is_array_buffer = try call_state(rt, state, "isArrayBuffer", undefined_value, &.{obj});
    if (conversions.to_boolean(is_array_buffer)) {
        const detach_key = try state_value(rt, state, "kDetachKey");
        _ = try call_state(rt, state, "setDetachKey", undefined_value, &.{ obj, detach_key });
    }
    assert(value_module.is_object(state));
    return node_shared.finish_construct(made, undefined_value);
}

//
// isMarkedAsUntransferable(obj): whether `obj` was marked as untransferable, which is
// false for undefined and null.
//
pub fn is_marked_as_untransferable_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const obj = argument(call, 0);
    if (value_module.is_nullish(obj)) {
        return node_shared.finish_construct(made, value_module.false_value);
    }
    const objects = try state_value(rt, state, "untransferableObjects");
    const result = try node_shared.call_method(rt, objects, "has", &.{obj});
    assert(result != value_module.empty_value);
    return node_shared.finish_construct(made, result);
}

//
// createUnsafeBuffer(size): a FastBuffer of `size` bytes, made directly for a size of
// at most 64 and over a new ArrayBuffer from node:internal/buffer-binding above that,
// as node's createUnsafeBuffer made one.
//
pub fn create_unsafe_buffer_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const size = argument(call, 0);
    var result = undefined_value;
    if (try compare_values(rt, .less_equal, size, number_value(64))) {
        result = try construct_state(rt, state, "FastBuffer", &.{size});
    } else {
        const create_name = "createUnsafeArrayBuffer";
        const buffer = try call_state(rt, state, create_name, undefined_value, &.{size});
        result = try construct_state(rt, state, "FastBuffer", &.{buffer});
    }
    assert(value_module.is_object(result));
    return node_shared.finish_construct(made, result);
}

//
// alignmentPadding(alignment): the padding a buffer of a given alignment is given,
// the larger of the alignment and 8, by the MathMax primordial.
//
pub fn alignment_padding_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const arguments = [_]Value{ argument(call, 0), number_value(8) };
    const result = try call_state(rt, state, "MathMax", undefined_value, &arguments);
    assert(result != value_module.empty_value);
    return node_shared.finish_construct(made, result);
}

//
// createUnsafeAlignedBuffer(size, alignment): a FastBuffer of `size` bytes whose
// first byte is at an address that is a multiple of `alignment`, over an ArrayBuffer
// with the alignment padding added, at the offset node:internal/buffer-binding gives
// for that alignment. A size of zero gives an empty FastBuffer.
//
pub fn create_unsafe_aligned_buffer_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const size = argument(call, 0);
    const alignment = argument(call, 1);
    if (strictly_equal(rt, size, number_value(0))) {
        const result = try construct_state(rt, state, "FastBuffer", &.{});
        assert(value_module.is_object(result));
        return node_shared.finish_construct(made, result);
    }
    const padding = try call_state(rt, state, "alignmentPadding", undefined_value, &.{alignment});
    const total = try add_values(rt, size, padding);
    const buffer = try call_state(rt, state, "createUnsafeArrayBuffer", undefined_value, &.{total});
    const offset_arguments = [_]Value{ buffer, alignment };
    const offset_name = "arrayBufferAlignedOffset";
    const offset = try call_state(rt, state, offset_name, undefined_value, &offset_arguments);
    const result = try construct_state(rt, state, "FastBuffer", &.{ buffer, offset, size });
    assert(value_module.is_object(result));
    return node_shared.finish_construct(made, result);
}

test {
    _ = @import("node-internal-buffer.test.zig");
}
