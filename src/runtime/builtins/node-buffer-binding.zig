//
// Implements node:internal/buffer-binding in Zig: what node's lib/buffer.js and
// lib/internal/buffer.js read from internalBinding('buffer') and internal/util, built
// on the natives in node-buffer.zig, which this file calls directly. The slices and
// writes take node's arguments: a slice (buf, start, end), a write (buf, string,
// offset, length). Copying, filling and swapping bytes are typed array methods here,
// where node uses C++. node-modules.zig evaluates the module by calling
// evaluate_buffer_binding here. docs/node-modules.md explains how built-in modules
// work.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const data_view = @import("data-view.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const iteration = @import("../iteration.zig");
const nbytes = @import("nbytes.zig");
const node_buffer = @import("node-buffer.zig");
const node_buffer_base64 = @import("node-buffer-base64.zig");
const node_i18n = @import("node-i18n.zig");
const node_modules = @import("node-modules.zig");
const node_shared = @import("node-shared.zig");
const node_string_bytes = @import("node-string-bytes.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const operators = @import("../operators.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const simdutf = @import("simdutf.zig");
const string = @import("../string.zig");
const string_methods = @import("string-methods.zig");
const typed_array_buffer = @import("../typed-array-buffer.zig");
const typed_array_object = @import("../typed-array-object.zig");
const v8_unicode = @import("v8-unicode.zig");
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
// evaluate_buffer_binding fills the export cells in that order from the shared state.
//
pub const export_names = [_][]const u8{
    "encodingsMap",          "kMaxLength",        "kStringMaxLength",
    "kIsEncodingSymbol",     "customInspectSymbol", "atob",
    "btoa",                  "normalizeEncoding", "lazyDOMException",
    "utf8Slice",             "ucs2Slice",         "latin1Slice",
    "asciiSlice",            "base64Slice",       "base64urlSlice",
    "hexSlice",              "utf8WriteStatic",   "ucs2Write",
    "latin1WriteStatic",     "asciiWriteStatic",  "base64Write",
    "base64urlWrite",        "hexWrite",          "byteLengthUtf8",
    "stringLengthUtf8",      "isUtf8",            "isAscii",
    "isLatin1",              "byteLengthUtf8Fast", "compare",
    "compareOffset",         "copy",              "fill",
    "indexOfBuffer",         "indexOfNumber",     "indexOfString",
    "swap16",                "swap32",            "swap64",
    "createUnsafeArrayBuffer", "arrayBufferAlignedOffset", "setDetachKey",
    "ALL_PROPERTIES",        "ONLY_ENUMERABLE",   "getOwnNonIndexProperties",
};

//
// Lists the exports this module reads from node:internal/errors, its one dependency, in
// the order the JavaScript modules imported them.
//
pub const error_names = [_][]const u8{ "ERR_UNKNOWN_ENCODING", "ERR_MISSING_ARGS" };

//
// Fills node:internal/buffer-binding's exports. The module's one dependency is
// node:internal/errors.
//
pub fn evaluate_buffer_binding(rt: *Runtime, index: u64) Thrown!void {
    const state = node_shared.make_state(rt);
    const errors_object = try read_dependency(rt, index, 0, &error_names);
    node_shared.state_set(rt, state, "errors", errors_object);
    try create_buffer_binding(rt, state);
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
// dependency objects evaluate_buffer_binding read, under errors and encoding.
//
pub fn create_buffer_binding(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    try capture_dependencies(rt, state);
    const encodings_map = object.create_object(rt, value_module.null_value);
    // internal/util's encodingsMap: each name of string_decoder's `encodings` array mapped
    // to its index, which is node's number for the encoding.
    for (node_string_bytes.encoding_names, 0..) |name, number| {
        node_shared.define_data(rt, encodings_map, name, number_value(@floatFromInt(number)), attribute.default_data);
    }
    set_state_value(rt, state, "encodingsMap", encodings_map);
    const max_length = number_value(@floatFromInt(typed_array_buffer.byte_length_max));
    set_state_value(rt, state, "kMaxLength", max_length);
    const string_max = number_value(@floatFromInt(string.length_max));
    set_state_value(rt, state, "kStringMaxLength", string_max);
    try create_symbols(rt, state);
    try capture_typed_array_methods(rt, state);
    try create_functions(rt, state);
    assert(value_module.is_object(encodings_map));
}

//
// Captures the values the module imported from node:internal/errors in the shared state,
// ERR_UNKNOWN_ENCODING and ERR_MISSING_ARGS, each the very value the module exported.
//
pub fn capture_dependencies(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    const errors_object = try state_value(rt, state, "errors");
    for (error_names) |name| {
        const value = try property_value(rt, errors_object, name);
        assert(value != value_module.empty_value);
        set_state_value(rt, state, name, value);
    }
    assert(value_module.is_object(errors_object));
}

//
// Creates kIsEncodingSymbol and customInspectSymbol by calling the global Symbol and
// Symbol.for as the JavaScript module called them when it evaluated, and keeps each in
// the shared state.
//
pub fn create_symbols(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    const symbol_constructor = try node_shared.read_global(rt, "Symbol");
    const description = node_shared.text_value(rt, "kIsEncodingSymbol");
    const is_encoding = try function.call(rt, symbol_constructor, undefined_value, &.{description});
    assert(value_module.is_symbol(is_encoding));
    set_state_value(rt, state, "kIsEncodingSymbol", is_encoding);
    const for_method = try property_value(rt, symbol_constructor, "for");
    const inspect_key = node_shared.text_value(rt, "nodejs.util.inspect.custom");
    const custom_inspect = try function.call(rt, for_method, symbol_constructor, &.{inspect_key});
    assert(value_module.is_symbol(custom_inspect));
    set_state_value(rt, state, "customInspectSymbol", custom_inspect);
}

//
// Captures the TypedArray prototype's set, subarray and fill functions in the shared
// state, reading Object and Uint8Array from the global object as the JavaScript module
// read them when it evaluated, so a program that replaces one of those methods later
// does not change this module.
//
pub fn capture_typed_array_methods(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    const object_constructor = try node_shared.read_global(rt, "Object");
    const uint8_array = try node_shared.read_global(rt, "Uint8Array");
    const prototype = try property_value(rt, uint8_array, "prototype");
    const typed_prototype = try node_shared.call_method(
        rt,
        object_constructor,
        "getPrototypeOf",
        &.{prototype},
    );
    assert(value_module.is_object(typed_prototype));
    const entries = [_][2][]const u8{
        .{ "set", "typedArraySet" },
        .{ "subarray", "typedArraySubarray" },
        .{ "fill", "typedArrayFill" },
    };
    for (entries) |entry| {
        const method = try property_value(rt, typed_prototype, entry[0]);
        assert(value_module.is_object(method));
        set_state_value(rt, state, entry[1], method);
    }
}

//
// Creates the module's functions in the order the JavaScript module created them and
// keeps each in the shared state under its export name: the plain function declarations
// as plain functions, the slicer, writer and swapper arrows as functions with no
// prototype holding their encoding or size in the second slot, and byteLengthUtf8,
// stringLengthUtf8, isUtf8, isAscii and isLatin1 as the natives in node-buffer.zig
// themselves.
//
pub fn create_functions(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    const normalize = make_plain(rt, normalize_encoding_body, "normalizeEncoding", 1, state);
    set_state_value(rt, state, "normalizeEncoding", normalize);
    const lazy = make_plain(rt, lazy_dom_exception_body, "lazyDOMException", 2, state);
    set_state_value(rt, state, "lazyDOMException", lazy);
    set_state_value(rt, state, "atob", make_plain(rt, node_buffer_base64.atob_body, "atob", 1, state));
    set_state_value(rt, state, "btoa", make_plain(rt, node_buffer_base64.btoa_body, "btoa", 1, state));
    const natives = [_]struct {
        name: []const u8,
        body: define.NativeBody,
    }{
        .{ .name = "utf8Slice", .body = string_slice(.utf8) },
        .{ .name = "ucs2Slice", .body = string_slice(.ucs2) },
        .{ .name = "latin1Slice", .body = string_slice(.latin1) },
        .{ .name = "asciiSlice", .body = string_slice(.ascii) },
        .{ .name = "base64Slice", .body = string_slice(.base64) },
        .{ .name = "base64urlSlice", .body = string_slice(.base64url) },
        .{ .name = "hexSlice", .body = string_slice(.hex) },
        .{ .name = "utf8WriteStatic", .body = string_write(.utf8) },
        .{ .name = "ucs2Write", .body = string_write(.ucs2) },
        .{ .name = "latin1WriteStatic", .body = string_write(.latin1) },
        .{ .name = "asciiWriteStatic", .body = string_write(.ascii) },
        .{ .name = "base64Write", .body = string_write(.base64) },
        .{ .name = "base64urlWrite", .body = string_write(.base64url) },
        .{ .name = "hexWrite", .body = string_write(.hex) },
        .{ .name = "byteLengthUtf8", .body = slow_byte_length_utf8 },
        .{ .name = "stringLengthUtf8", .body = string_length_utf8 },
        .{ .name = "isUtf8", .body = is_utf8 },
        .{ .name = "isAscii", .body = is_ascii },
        .{ .name = "isLatin1", .body = is_latin1 },
        .{ .name = "byteLengthUtf8Fast", .body = byte_length_utf8_fast_fallback },
        .{ .name = "compare", .body = compare },
        .{ .name = "compareOffset", .body = compare_offset },
        .{ .name = "copy", .body = copy_body },
        .{ .name = "fill", .body = fill },
        .{ .name = "indexOfBuffer", .body = index_of_buffer },
        .{ .name = "indexOfNumber", .body = slow_index_of_number },
        .{ .name = "indexOfString", .body = index_of_string },
        .{ .name = "swap16", .body = swap(2) },
        .{ .name = "swap32", .body = swap(4) },
        .{ .name = "swap64", .body = swap(8) },
    };
    inline for (natives) |entry| {
        set_state_value(rt, state, entry.name, make_binding_method(rt, entry.body, entry.name, state));
    }
    const rest_entries = [_]struct {
        name: []const u8,
        body: define.NativeBody,
        length: u32,
    }{
        .{
            .name = "createUnsafeArrayBuffer",
            .body = create_unsafe_array_buffer_body,
            .length = 1,
        },
        .{
            .name = "arrayBufferAlignedOffset",
            .body = array_buffer_aligned_offset_body,
            .length = 2,
        },
        .{
            .name = "setDetachKey",
            .body = set_detach_key_body,
            .length = 2,
        },
    };
    inline for (rest_entries) |entry| {
        const made = make_plain(rt, entry.body, entry.name, entry.length, state);
        set_state_value(rt, state, entry.name, made);
    }
    set_state_value(rt, state, "ALL_PROPERTIES", number_value(0));
    set_state_value(rt, state, "ONLY_ENUMERABLE", number_value(2));
    const get_own_name = "getOwnNonIndexProperties";
    const get_own = make_plain(rt, get_own_non_index_properties_body, get_own_name, 2, state);
    set_state_value(rt, state, "getOwnNonIndexProperties", get_own);
    assert(value_module.is_object(get_own));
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
// Makes a function that is not constructible and has no prototype, as an arrow function
// is, holding the shared state in its first slot.
//
pub fn make_arrow(
    rt: *Runtime,
    comptime body: define.NativeBody,
    name: []const u8,
    length: u32,
    state: Value,
) Value {
    assert(value_module.is_object(state));
    assert(length <= 3);
    const made = define.create_function(rt, body, node_shared.text_value(rt, name), length);
    define.slots_of(made)[0] = state;
    assert(object.is_callable(made));
    assert(!object.is_constructor(made));
    return made;
}
//
// SetMethod and SetFastMethod (src/util.cc): a function of the binding as a V8
// FunctionTemplate made with ConstructorBehavior::kThrow gives it, named by the method,
// of length 0, with no prototype and not a constructor, holding the shared state in its
// first slot.
//
pub fn make_binding_method(rt: *Runtime, comptime body: define.NativeBody, name: []const u8, state: Value) Value {
    assert(value_module.is_object(state));
    const made = define.create_function(rt, body, define.key_of(rt, name), 0);
    define.slots_of(made)[0] = state;
    assert(object.is_callable(made));
    assert(!object.is_constructor(made));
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
// Returns the encoding number the encodings map holds under `name`, reading the map the
// module exported as the JavaScript read it at call time, so a program that changed the
// map changes what this returns.
//
pub fn encoding_number_of(rt: *Runtime, state: Value, name: []const u8) Thrown!Value {
    assert(name.len > 0);
    assert(value_module.is_object(state));
    const encodings_map = try state_value(rt, state, "encodingsMap");
    return property_value(rt, encodings_map, name);
}

//
// normalizeEncoding(enc): the canonical name of an encoding, or undefined for one node
// does not know, as node's normalizeEncoding in lib/internal/util.js gives it.
//
pub fn normalize_encoding_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const result = try normalize_encoding_value(rt, state, argument(call, 0));
    assert(result != value_module.empty_value);
    return node_shared.finish_construct(made, result);
}

//
// Returns the canonical name of the encoding `enc`, or undefined, for
// normalizeEncoding and for fill, which called it in the JavaScript module.
//
pub fn normalize_encoding_value(rt: *Runtime, state: Value, enc: Value) Thrown!Value {
    assert(value_module.is_object(state));
    assert(enc != value_module.empty_value);
    if (value_module.is_nullish(enc)) {
        return node_shared.text_value(rt, "utf8");
    }
    if (equals_text(rt, enc, "utf8")) {
        return node_shared.text_value(rt, "utf8");
    }
    if (equals_text(rt, enc, "utf-8")) {
        return node_shared.text_value(rt, "utf8");
    }
    return slow_cases(rt, state, enc);
}

//
// Returns the canonical name of an encoding that is not null, utf8 or utf-8, by its
// length and then its text lowered, or undefined, as node's slowCases does.
//
pub fn slow_cases(rt: *Runtime, state: Value, enc: Value) Thrown!Value {
    assert(value_module.is_object(state));
    assert(!value_module.is_nullish(enc));
    const length = try property_value(rt, enc, "length");
    if (strictly_equal(rt, length, number_value(4))) {
        return slow_case_four(rt, enc);
    }
    if (strictly_equal(rt, length, number_value(3))) {
        return slow_case_three(rt, enc);
    }
    if (strictly_equal(rt, length, number_value(5))) {
        return slow_case_five(rt, enc);
    }
    if (strictly_equal(rt, length, number_value(6))) {
        return slow_case_six(rt, enc);
    }
    if (strictly_equal(rt, length, number_value(7))) {
        return slow_case_seven(rt, enc);
    }
    if (strictly_equal(rt, length, number_value(8))) {
        return slow_case_eight(rt, enc);
    }
    if (strictly_equal(rt, length, number_value(9))) {
        return slow_case_nine(rt, enc);
    }
    if (value_module.is_string(enc)) {
        if (string.length_of(enc) == 0) {
            return node_shared.text_value(rt, "utf8");
        }
    }
    return undefined_value;
}

//
// StringPrototypeToLowerCase(enc): String.prototype.toLowerCase as the primordial holds
// it, the realm's own method called with `enc` as this, so it converts `enc` to a string
// and a program that replaces String.prototype.toLowerCase changes nothing.
//
pub fn lowered_template(rt: *Runtime, enc: Value) Thrown!Value {
    assert(enc != value_module.empty_value);
    assert(!value_module.is_nullish(enc));
    const lowered = try node_shared.call_primordial(rt, string_methods.to_lower_case, enc, &.{});
    assert(lowered != value_module.empty_value);
    return lowered;
}

//
// Returns the canonical name of a four-character encoding, or undefined.
//
pub fn slow_case_four(rt: *Runtime, enc: Value) Thrown!Value {
    assert(enc != value_module.empty_value);
    assert(!value_module.is_nullish(enc));
    if (equals_text(rt, enc, "UTF8")) {
        return node_shared.text_value(rt, "utf8");
    }
    if (equals_text(rt, enc, "ucs2")) {
        return node_shared.text_value(rt, "utf16le");
    }
    if (equals_text(rt, enc, "UCS2")) {
        return node_shared.text_value(rt, "utf16le");
    }
    const lowered = try lowered_template(rt, enc);
    if (equals_text(rt, lowered, "utf8")) {
        return node_shared.text_value(rt, "utf8");
    }
    if (equals_text(rt, lowered, "ucs2")) {
        return node_shared.text_value(rt, "utf16le");
    }
    return undefined_value;
}

//
// Returns the canonical name of a three-character encoding, or undefined.
//
pub fn slow_case_three(rt: *Runtime, enc: Value) Thrown!Value {
    assert(enc != value_module.empty_value);
    assert(!value_module.is_nullish(enc));
    if (equals_text(rt, enc, "hex")) {
        return node_shared.text_value(rt, "hex");
    }
    if (equals_text(rt, enc, "HEX")) {
        return node_shared.text_value(rt, "hex");
    }
    const lowered = try lowered_template(rt, enc);
    if (equals_text(rt, lowered, "hex")) {
        return node_shared.text_value(rt, "hex");
    }
    return undefined_value;
}

//
// Returns the canonical name of a five-character encoding, or undefined.
//
pub fn slow_case_five(rt: *Runtime, enc: Value) Thrown!Value {
    assert(enc != value_module.empty_value);
    assert(!value_module.is_nullish(enc));
    if (equals_text(rt, enc, "ascii")) {
        return node_shared.text_value(rt, "ascii");
    }
    if (equals_text(rt, enc, "ucs-2")) {
        return node_shared.text_value(rt, "utf16le");
    }
    if (equals_text(rt, enc, "UTF-8")) {
        return node_shared.text_value(rt, "utf8");
    }
    if (equals_text(rt, enc, "ASCII")) {
        return node_shared.text_value(rt, "ascii");
    }
    if (equals_text(rt, enc, "UCS-2")) {
        return node_shared.text_value(rt, "utf16le");
    }
    const lowered = try lowered_template(rt, enc);
    if (equals_text(rt, lowered, "utf-8")) {
        return node_shared.text_value(rt, "utf8");
    }
    if (equals_text(rt, lowered, "ascii")) {
        return node_shared.text_value(rt, "ascii");
    }
    if (equals_text(rt, lowered, "ucs-2")) {
        return node_shared.text_value(rt, "utf16le");
    }
    return undefined_value;
}

//
// Returns the canonical name of a six-character encoding, or undefined.
//
pub fn slow_case_six(rt: *Runtime, enc: Value) Thrown!Value {
    assert(enc != value_module.empty_value);
    assert(!value_module.is_nullish(enc));
    if (equals_text(rt, enc, "base64")) {
        return node_shared.text_value(rt, "base64");
    }
    if (equals_text(rt, enc, "latin1")) {
        return node_shared.text_value(rt, "latin1");
    }
    if (equals_text(rt, enc, "binary")) {
        return node_shared.text_value(rt, "latin1");
    }
    if (equals_text(rt, enc, "BASE64")) {
        return node_shared.text_value(rt, "base64");
    }
    if (equals_text(rt, enc, "LATIN1")) {
        return node_shared.text_value(rt, "latin1");
    }
    if (equals_text(rt, enc, "BINARY")) {
        return node_shared.text_value(rt, "latin1");
    }
    const lowered = try lowered_template(rt, enc);
    if (equals_text(rt, lowered, "base64")) {
        return node_shared.text_value(rt, "base64");
    }
    if (equals_text(rt, lowered, "latin1")) {
        return node_shared.text_value(rt, "latin1");
    }
    if (equals_text(rt, lowered, "binary")) {
        return node_shared.text_value(rt, "latin1");
    }
    return undefined_value;
}

//
// Returns the canonical name of a seven-character encoding, or undefined.
//
pub fn slow_case_seven(rt: *Runtime, enc: Value) Thrown!Value {
    assert(enc != value_module.empty_value);
    assert(!value_module.is_nullish(enc));
    if (equals_text(rt, enc, "utf16le")) {
        return node_shared.text_value(rt, "utf16le");
    }
    if (equals_text(rt, enc, "UTF16LE")) {
        return node_shared.text_value(rt, "utf16le");
    }
    const lowered = try lowered_template(rt, enc);
    if (equals_text(rt, lowered, "utf16le")) {
        return node_shared.text_value(rt, "utf16le");
    }
    return undefined_value;
}

//
// Returns the canonical name of an eight-character encoding, or undefined.
//
pub fn slow_case_eight(rt: *Runtime, enc: Value) Thrown!Value {
    assert(enc != value_module.empty_value);
    assert(!value_module.is_nullish(enc));
    if (equals_text(rt, enc, "utf-16le")) {
        return node_shared.text_value(rt, "utf16le");
    }
    if (equals_text(rt, enc, "UTF-16LE")) {
        return node_shared.text_value(rt, "utf16le");
    }
    const lowered = try lowered_template(rt, enc);
    if (equals_text(rt, lowered, "utf-16le")) {
        return node_shared.text_value(rt, "utf16le");
    }
    return undefined_value;
}

//
// Returns the canonical name of a nine-character encoding, or undefined.
//
pub fn slow_case_nine(rt: *Runtime, enc: Value) Thrown!Value {
    assert(enc != value_module.empty_value);
    assert(!value_module.is_nullish(enc));
    if (equals_text(rt, enc, "base64url")) {
        return node_shared.text_value(rt, "base64url");
    }
    if (equals_text(rt, enc, "BASE64URL")) {
        return node_shared.text_value(rt, "base64url");
    }
    const lowered = try lowered_template(rt, enc);
    if (equals_text(rt, lowered, "base64url")) {
        return node_shared.text_value(rt, "base64url");
    }
    return undefined_value;
}

//
// lazyDOMException(message, name): a DOMException made only when it is thrown, by
// constructing the global DOMException read at call time.
//
pub fn lazy_dom_exception_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    assert(value_module.is_object(state));
    const arguments = [_]Value{ argument(call, 0), argument(call, 1) };
    const result = try construct_global(rt, "DOMException", &arguments);
    assert(value_module.is_object(result));
    return node_shared.finish_construct(made, result);
}

//
// copy(source, target, targetStart, sourceStart, nb): SlowCopy of src/node_buffer.cc.
// Reads the three numbers as doubles cast to size_t, copies with CopyImpl and gives the
// number of bytes it copied as a double. lib/buffer.js has checked every argument.
//
pub fn copy_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const source = argument(call, 0);
    const target = argument(call, 1);
    const target_start = size_of_number(argument(call, 2));
    const source_start = size_of_number(argument(call, 3));
    const to_copy = size_of_number(argument(call, 4));
    const copied = copy_impl(source, target, target_start, source_start, to_copy);
    return node_shared.finish_construct(made, value_module.from_number(@floatFromInt(copied)));
}

//
// static_cast<size_t>(args[i].As<Number>()->Value()), for a number lib/buffer.js has
// checked is a whole number from 0 up.
//
pub fn size_of_number(value: Value) u64 {
    assert(value_module.is_number(value));
    const number = value_module.to_number_unchecked(value);
    assert(number >= 0 and number < 18446744073709551616.0);
    return @intFromFloat(number);
}

//
// CopyImpl of src/node_buffer.cc: copies `to_copy` bytes from `source_start` in the view
// `source` to `target_start` in the view `target`, through their ArrayBuffers, and
// returns how many bytes V8 copied. The range is clamped to the buffers and a detached
// buffer copies nothing, as V8's CopyArrayBufferBytes does. When both buffers are
// SharedArrayBuffers the copy uses relaxed atomic loads and stores, as V8's
// Relaxed_Memmove does; otherwise it is a plain memmove.
//
pub fn copy_impl(source: Value, target: Value, target_start: u64, source_start: u64, to_copy: u64) u64 {
    const source_view = view_of(source);
    const target_view = view_of(target);
    const source_offset = source_view.byte_offset + source_start;
    const target_offset = target_view.byte_offset + target_start;
    const source_buffer = typed_array_buffer.buffer_of(source_view.buffer);
    const target_buffer = typed_array_buffer.buffer_of(target_view.buffer);
    if (typed_array_buffer.is_shared(source_buffer) and typed_array_buffer.is_shared(target_buffer)) {
        return copy_array_buffer_bytes(true, source_buffer, source_offset, to_copy, target_buffer, target_offset);
    }
    // v8::ArrayBuffer::CopyArrayBufferBytes: nothing from or into a detached buffer. jsn
    // has no immutable ArrayBuffers, so the target's is_immutable() is always false.
    if (typed_array_buffer.is_detached(source_buffer)) {
        return 0;
    }
    if (typed_array_buffer.is_detached(target_buffer)) {
        return 0;
    }
    return copy_array_buffer_bytes(false, source_buffer, source_offset, to_copy, target_buffer, target_offset);
}

//
// A view's ArrayBuffer and its byte offset, as V8's ArrayBufferView::Buffer() and
// ByteOffset() give them: the offset the view was made with, or 0 once its buffer is
// detached.
//
pub const ViewOfBuffer = struct {
    //
    // The ArrayBuffer or SharedArrayBuffer the view is on.
    //
    buffer: Value,

    //
    // Where the view starts in the buffer.
    //
    byte_offset: u64,
};

//
// Returns a typed array's or DataView's ArrayBuffer and byte offset (see ViewOfBuffer).
//
pub fn view_of(view: Value) ViewOfBuffer {
    assert(value_module.is_object(view));
    if (object_layout.class_of(view) == .typed_array) {
        const typed_array = typed_array_object.typed_array_of(view);
        const detached = typed_array_buffer.is_detached(typed_array_buffer.buffer_of(typed_array.buffer));
        return .{ .buffer = typed_array.buffer, .byte_offset = if (detached) 0 else typed_array.byte_offset };
    }
    const data = data_view.data_view_of(view);
    const detached = typed_array_buffer.is_detached(typed_array_buffer.buffer_of(data.buffer));
    return .{ .buffer = data.buffer, .byte_offset = if (detached) 0 else data.byte_offset };
}

//
// CopyArrayBufferBytesImpl of V8's src/api/api.cc: clamps both starts to their buffers'
// lengths and the count to what each holds from there, gives 0 when nothing is left, and
// otherwise moves the bytes, overlapping ranges included, and gives the count.
//
pub fn copy_array_buffer_bytes(
    comptime is_shared: bool,
    source: *const typed_array_buffer.ArrayBufferObject,
    given_source_start: u64,
    given_bytes_to_copy: u64,
    target: *const typed_array_buffer.ArrayBufferObject,
    given_target_start: u64,
) u64 {
    const source_bytes = typed_array_buffer.bytes_of(source);
    const target_bytes = typed_array_buffer.bytes_of(target);
    const source_start = @min(given_source_start, source_bytes.len);
    const target_start = @min(given_target_start, target_bytes.len);
    const source_size = source_bytes.len - source_start;
    const target_size = target_bytes.len - target_start;
    const bytes_to_copy = @min(given_bytes_to_copy, @min(source_size, target_size));
    if (bytes_to_copy == 0) {
        return 0;
    }
    const from = source_bytes[source_start..][0..bytes_to_copy];
    const to = target_bytes[target_start..][0..bytes_to_copy];
    if (is_shared) {
        relaxed_memmove(to, from);
    } else {
        @memmove(to, from);
    }
    return bytes_to_copy;
}

//
// base::Relaxed_Memmove of V8's src/base/atomicops.h, byte by byte: each byte is read and
// written with a relaxed (monotonic) atomic, copying from the end when the target starts
// after the source, so overlapping ranges move as memmove moves them.
//
pub fn relaxed_memmove(to: []u8, from: []const u8) void {
    assert(to.len == from.len);
    if (@intFromPtr(to.ptr) > @intFromPtr(from.ptr)) {
        var index = from.len;
        while (index > 0) {
            index -= 1;
            @atomicStore(u8, &to[index], @atomicLoad(u8, &from[index], .monotonic), .monotonic);
        }
        return;
    }
    for (from, 0..) |_, index| {
        @atomicStore(u8, &to[index], @atomicLoad(u8, &from[index], .monotonic), .monotonic);
    }
}
//
// Buffer::HasInstance: whether a value is an ArrayBufferView, a typed array or a DataView.
//
pub fn has_instance(value: Value) bool {
    if (!value_module.is_object(value)) return false;
    return switch (object_layout.class_of(value)) {
        .typed_array, .data_view => true,
        else => false,
    };
}

//
// THROW_AND_RETURN_UNLESS_BUFFER's error: ERR_INVALID_ARG_TYPE, "argument must be a buffer".
//
pub fn throw_not_buffer(rt: *Runtime) Thrown {
    return node_i18n.throw_coded(rt, .type_error, "ERR_INVALID_ARG_TYPE", "argument must be a buffer");
}

//
// THROW_AND_RETURN_IF_NOT_STRING's error: ERR_INVALID_ARG_TYPE, "argument must be a string".
//
pub fn throw_not_string(rt: *Runtime) Thrown {
    return node_i18n.throw_coded(rt, .type_error, "ERR_INVALID_ARG_TYPE", "argument must be a string");
}

//
// THROW_AND_RETURN_IF_OOB's error: ERR_OUT_OF_RANGE, "Index out of range".
//
pub fn throw_out_of_range(rt: *Runtime) Thrown {
    return node_i18n.throw_coded(rt, .range_error, "ERR_OUT_OF_RANGE", "Index out of range");
}

//
// node's CHECK: a failed one ends the process with node's message.
//
pub fn check(rt: *Runtime, condition: bool, comptime expression: []const u8) void {
    if (!condition) {
        runtime_state.fatal(rt, "node_buffer.cc: Assertion failed: " ++ expression);
    }
}

//
// ArrayBufferViewContents and SPREAD_BUFFER_ARG: the bytes a view sees, none when its
// buffer is detached or it is out of bounds. `value` is an ArrayBufferView, an
// ArrayBuffer or a SharedArrayBuffer.
//
pub fn view_contents(rt: *Runtime, value: Value) []u8 {
    return node_buffer.bytes_argument(rt, value) catch unreachable;
}

//
// view->Buffer()->IsSharedArrayBuffer() for a view.
//
pub fn is_shared_view(value: Value) bool {
    const view = view_of(value);
    return typed_array_buffer.is_shared(typed_array_buffer.buffer_of(view.buffer));
}

//
// NumberToInt64 (V8's src/numbers/conversions-inl.h): a number as an int64, NaN as 0 and
// out-of-range values saturated. Integer::Value and IntegerValue give this for a number.
//
pub fn number_to_int64(number: f64) i64 {
    if (std.math.isNan(number)) return 0;
    if (number >= 9223372036854775807.0) return std.math.maxInt(i64);
    if (number <= -9223372036854775808.0) return std.math.minInt(i64);
    return @intFromFloat(number);
}

//
// args[i].As<Integer>()->Value(), for an argument lib/buffer.js passes as a number.
//
pub fn integer_argument(value: Value) i64 {
    assert(value_module.is_number(value));
    return number_to_int64(value_module.to_number_unchecked(value));
}

//
// ParseArrayIndex: `def` for undefined, else the argument's IntegerValue, which converts
// an object with ToNumber; null for a negative index, which the caller throws for.
//
pub fn parse_array_index(rt: *Runtime, arg: Value, def: usize) Thrown!?usize {
    if (arg == undefined_value) return def;
    var number: f64 = undefined;
    if (value_module.is_number(arg)) {
        number = value_module.to_number_unchecked(arg);
    } else {
        number = conversions.integer_or_infinity(try conversions.to_number(rt, arg));
    }
    const tmp_i = number_to_int64(number);
    if (tmp_i < 0) return null;
    return @intCast(tmp_i);
}

//
// StringSlice<encoding>(buffer, start, end): the string of the bytes from start to end.
// Bytes of a SharedArrayBuffer are copied out first, so the string is made from one read.
//
pub fn string_slice(comptime encoding: node_string_bytes.Encoding) define.NativeBody {
    return struct {
        fn run(rt: *Runtime, call: *const NativeCall) Thrown!Value {
            const buffer_value = argument(call, 0);
            if (!has_instance(buffer_value)) return throw_not_buffer(rt);
            const buffer = view_contents(rt, buffer_value);
            const buffer_length = buffer.len;
            if (buffer_length == 0) return node_shared.text_value(rt, "");
            const start = (try parse_array_index(rt, argument(call, 1), 0)) orelse return throw_out_of_range(rt);
            const end = (try parse_array_index(rt, argument(call, 2), buffer_length)) orelse return throw_out_of_range(rt);
            if (end <= start) return node_shared.text_value(rt, "");
            if (!(end <= buffer_length)) return throw_out_of_range(rt);
            const length = end - start;
            if (is_shared_view(buffer_value)) {
                const gpa = runtime_state.system_allocator(rt);
                const data_copy = gpa.alloc(u8, length) catch return node_string_bytes.throw_allocation_failed(rt);
                defer gpa.free(data_copy);
                @memcpy(data_copy, buffer[start..][0..length]);
                return node_string_bytes.encode(rt, data_copy, encoding);
            }
            return node_string_bytes.encode(rt, buffer[start..][0..length], encoding);
        }
    }.run;
}

//
// The part StringWrite and SlowWriteString share: checks the buffer and the string,
// reads the offset and the most bytes to write, and writes the string's bytes with
// StringBytes::Write. node's SlowWriteString writes an external one-byte string with
// WriteOneByteString, which gives what StringBytes::Write gives; jsn has no external
// strings, so every string goes through StringBytes::Write.
//
pub fn write_string_body(rt: *Runtime, call: *const NativeCall, encoding: node_string_bytes.Encoding) Thrown!Value {
    const buffer_value = argument(call, 0);
    if (!has_instance(buffer_value)) return throw_not_buffer(rt);
    const ts_obj = view_contents(rt, buffer_value);
    const ts_obj_length = ts_obj.len;
    const str = argument(call, 1);
    if (!value_module.is_string(str)) return throw_not_string(rt);
    const offset = (try parse_array_index(rt, argument(call, 2), 0)) orelse return throw_out_of_range(rt);
    if (offset > ts_obj_length) {
        return node_i18n.throw_coded(rt, .range_error, "ERR_BUFFER_OUT_OF_BOUNDS", "\"offset\" is outside of buffer bounds");
    }
    var max_length = (try parse_array_index(rt, argument(call, 3), ts_obj_length - offset)) orelse return throw_out_of_range(rt);
    max_length = @min(ts_obj_length - offset, max_length);
    if (max_length == 0) return value_module.from_number(0);
    const written = node_string_bytes.write(rt, ts_obj[offset..][0..max_length], string.units_of(rt, str), encoding);
    return value_module.from_number(@floatFromInt(@as(u32, @truncate(written))));
}

//
// StringWrite<encoding>(buffer, string, offset, length) and SlowWriteString<encoding>:
// writes the string into the buffer and returns how many bytes it wrote.
//
pub fn string_write(comptime encoding: node_string_bytes.Encoding) define.NativeBody {
    return struct {
        fn run(rt: *Runtime, call: *const NativeCall) Thrown!Value {
            return write_string_body(rt, call, encoding);
        }
    }.run;
}

//
// SlowByteLengthUtf8(string): the bytes a string takes as UTF-8, by simdutf for a long
// two-byte string and by V8's Utf8LengthV2 otherwise.
//
pub fn slow_byte_length_utf8(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const str = argument(call, 0);
    check(rt, value_module.is_string(str), "args[0]->IsString()");
    const units = string.units_of(rt, str);
    if (string.units_length(units) >= 512 and units.latin1 == null) {
        const result = simdutf.utf8_length_from_utf16_with_replacement(units.utf16.?).count;
        return value_module.from_number(@floatFromInt(result));
    }
    return value_module.from_number(@floatFromInt(v8_unicode.utf8_length(units)));
}

//
// ByteLengthUtf8FastFallback: the -1 that tells lib/buffer.js to call byteLengthUtf8.
// V8 runs node's FastByteLengthUtf8 in its place only from optimized code; jsn compiles
// no such code, so the call always takes this fallback, as node's unoptimized code does.
//
pub fn byte_length_utf8_fast_fallback(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    _ = call;
    return value_module.from_number(-1);
}

//
// normalizeCompareVal: -1, 0 or 1 for memcmp's result, the shorter side first on a tie.
//
pub fn normalize_compare_val(val: i32, a_length: usize, b_length: usize) i32 {
    if (val == 0) {
        if (a_length > b_length) return 1;
        if (a_length < b_length) return -1;
    } else {
        if (val > 0) return 1;
        return -1;
    }
    return val;
}

//
// memcmp's sign for two ranges of the same length.
//
pub fn memcmp(a: []const u8, b: []const u8) i32 {
    return switch (std.mem.order(u8, a, b)) {
        .lt => -1,
        .eq => 0,
        .gt => 1,
    };
}

//
// CompareOffset(source, target, targetStart, sourceStart, targetEnd, sourceEnd).
//
pub fn compare_offset(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (!has_instance(argument(call, 0))) return throw_not_buffer(rt);
    if (!has_instance(argument(call, 1))) return throw_not_buffer(rt);
    const source = view_contents(rt, argument(call, 0));
    const target = view_contents(rt, argument(call, 1));
    const target_start = (try parse_array_index(rt, argument(call, 2), 0)) orelse return throw_out_of_range(rt);
    const source_start = (try parse_array_index(rt, argument(call, 3), 0)) orelse return throw_out_of_range(rt);
    const target_end = (try parse_array_index(rt, argument(call, 4), target.len)) orelse return throw_out_of_range(rt);
    const source_end = (try parse_array_index(rt, argument(call, 5), source.len)) orelse return throw_out_of_range(rt);
    if (source_start > source.len) {
        return node_i18n.throw_coded(rt, .range_error, "ERR_OUT_OF_RANGE", "The value of \"sourceStart\" is out of range.");
    }
    if (target_start > target.len) {
        return node_i18n.throw_coded(rt, .range_error, "ERR_OUT_OF_RANGE", "The value of \"targetStart\" is out of range.");
    }
    check(rt, source_start <= source_end, "(source_start) <= (source_end)");
    check(rt, target_start <= target_end, "(target_start) <= (target_end)");
    const to_cmp = @min(@min(source_end - source_start, target_end - target_start), source.len - source_start);
    const compared = if (to_cmp > 0) memcmp(source[source_start..][0..to_cmp], target[target_start..][0..to_cmp]) else 0;
    const val = normalize_compare_val(compared, source_end - source_start, target_end - target_start);
    return value_module.from_number(@floatFromInt(val));
}

//
// CompareImpl: compares the whole of two views.
//
pub fn compare_impl(rt: *Runtime, a_obj: Value, b_obj: Value) i32 {
    const a = view_contents(rt, a_obj);
    const b = view_contents(rt, b_obj);
    const cmp_length = @min(a.len, b.len);
    const compared = if (cmp_length > 0) memcmp(a[0..cmp_length], b[0..cmp_length]) else 0;
    return normalize_compare_val(compared, a.len, b.len);
}

//
// Compare(a, b).
//
pub fn compare(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (!has_instance(argument(call, 0))) return throw_not_buffer(rt);
    if (!has_instance(argument(call, 1))) return throw_not_buffer(rt);
    const val = compare_impl(rt, argument(call, 0), argument(call, 1));
    return value_module.from_number(@floatFromInt(val));
}

//
// Fill(buffer, value, start, end, encoding): fills the range with a view's bytes, a
// string's bytes or a byte, repeating what was written; -2 for a range outside the
// buffer and -1 for a value that writes no bytes, which lib/buffer.js throws for. memcpy
// of overlapping bytes, as filling a buffer from itself gives, is a memmove here.
//
pub fn fill(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const buffer_value = argument(call, 0);
    if (!has_instance(buffer_value)) return throw_not_buffer(rt);
    const ts_obj = view_contents(rt, buffer_value);
    const ts_obj_length = ts_obj.len;
    const start = (try parse_array_index(rt, argument(call, 2), 0)) orelse return throw_out_of_range(rt);
    const end = (try parse_array_index(rt, argument(call, 3), 0)) orelse return throw_out_of_range(rt);
    const fill_length = end -% start;
    if (start > end or fill_length +% start > ts_obj_length) return value_module.from_number(-2);
    const value = argument(call, 1);
    var str_length: usize = 0;
    if (has_instance(value)) {
        const fill_obj = view_contents(rt, value);
        str_length = fill_obj.len;
        const count = @min(str_length, fill_length);
        @memmove(ts_obj[start..][0..count], fill_obj[0..count]);
    } else if (!value_module.is_string(value)) {
        const val = try conversions.to_uint32(rt, value);
        const byte: u8 = @truncate(val & 255);
        @memset(ts_obj[start..][0..fill_length], byte);
        return undefined_value;
    } else {
        const enc = node_string_bytes.parse_encoding(rt, argument(call, 4), .utf8);
        const units = string.units_of(rt, value);
        const gpa = runtime_state.system_allocator(rt);
        if (enc == .utf8) {
            str_length = v8_unicode.utf8_length(units);
            const str = node_string_bytes.utf8_value(gpa, units) catch return node_string_bytes.throw_allocation_failed(rt);
            defer gpa.free(str);
            const count = @min(str_length, fill_length);
            @memcpy(ts_obj[start..][0..count], str[0..count]);
        } else if (enc == .ucs2) {
            str_length = string.units_length(units) * 2;
            const str = node_string_bytes.two_byte_value(gpa, units) catch return node_string_bytes.throw_allocation_failed(rt);
            defer gpa.free(str);
            const count = @min(str_length, fill_length);
            @memcpy(ts_obj[start..][0..count], std.mem.sliceAsBytes(str)[0..count]);
        } else {
            str_length = node_string_bytes.write(rt, ts_obj[start..][0..fill_length], units, enc);
        }
    }
    if (str_length >= fill_length) return undefined_value;
    if (str_length == 0) return value_module.from_number(-1);
    var in_there = str_length;
    var ptr = start + str_length;
    while (in_there < fill_length - in_there) {
        @memcpy(ts_obj[ptr..][0..in_there], ts_obj[start..][0..in_there]);
        ptr += in_there;
        in_there *= 2;
    }
    if (in_there < fill_length) {
        @memcpy(ts_obj[ptr..][0 .. fill_length - in_there], ts_obj[start..][0 .. fill_length - in_there]);
    }
    return undefined_value;
}

//
// IndexOfOffset: where a search of `needle_length` bytes in `length` starts, or -1.
//
pub fn index_of_offset(length: usize, offset_i64: i64, needle_length: i64, is_forward: bool) i64 {
    const length_i64: i64 = @intCast(length);
    if (offset_i64 < 0) {
        if (offset_i64 +% length_i64 >= 0) return length_i64 + offset_i64;
        if (is_forward or needle_length == 0) return 0;
        return -1;
    }
    if (offset_i64 +% needle_length <= length_i64) return offset_i64;
    if (needle_length == 0) return length_i64;
    if (is_forward) return -1;
    return length_i64 - 1;
}

//
// The units of `bytes` read as little-endian UTF-16, as node's
// reinterpret_cast<const uint16_t*> reads them on the little-endian processors jsn builds
// for; bytes that are not two-byte aligned are copied to aligned memory first.
//
pub const Units16 = struct {
    //
    // The units.
    //
    units: []const u16,

    //
    // The aligned copy, when one was made.
    //
    copy: ?[]u16,

    //
    // Frees the copy.
    //
    pub fn deinit(self: Units16, gpa: std.mem.Allocator) void {
        if (self.copy) |copy| gpa.free(copy);
    }
};

//
// Returns `bytes` as Units16, rounding its length down to whole units.
//
pub fn units16_of(gpa: std.mem.Allocator, bytes: []const u8) std.mem.Allocator.Error!Units16 {
    const count = bytes.len / 2;
    if (@intFromPtr(bytes.ptr) % 2 == 0) {
        const aligned: [*]const u16 = @ptrCast(@alignCast(bytes.ptr));
        return .{ .units = aligned[0..count], .copy = null };
    }
    const copy = try gpa.alloc(u16, count);
    @memcpy(std.mem.sliceAsBytes(copy), bytes[0 .. count * 2]);
    return .{ .units = copy, .copy = copy };
}

//
// The range check IndexOfString and IndexOfBuffer share after IndexOfOffset: the start
// offset, clamped into the search range, or null for no match.
//
fn search_offset(opt_offset: i64, search_end: usize, is_forward: bool) ?usize {
    if (opt_offset <= -1) return null;
    var offset: usize = @intCast(opt_offset);
    if (!is_forward and offset >= search_end) {
        if (search_end == 0) return null;
        offset = search_end - 1;
    } else if (is_forward and offset >= search_end) {
        return null;
    }
    return offset;
}

//
// search_end: the exclusive end of the search, `end_i64` clamped into the haystack.
//
fn search_end_of(end_i64: i64, haystack_length: usize) usize {
    const haystack_i64: i64 = @intCast(haystack_length);
    return @intCast(@min(@max(end_i64, 0), haystack_i64));
}

//
// IndexOfString(buffer, needle, byteOffset, encoding, dir, end): where the needle's bytes
// in `encoding` are in the buffer, or -1.
//
pub fn index_of_string(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    check(rt, value_module.is_string(argument(call, 1)), "args[1]->IsString()");
    check(rt, value_module.is_number(argument(call, 2)), "args[2]->IsNumber()");
    check(rt, value_module.is_number(argument(call, 3)), "args[3]->IsInt32()");
    check(rt, value_module.is_boolean(argument(call, 4)), "args[4]->IsBoolean()");
    check(rt, value_module.is_number(argument(call, 5)), "args[5]->IsNumber()");
    const enc: node_string_bytes.Encoding = @enumFromInt(@as(u8, @intCast(integer_argument(argument(call, 3)))));
    if (!has_instance(argument(call, 0))) return throw_not_buffer(rt);
    const buffer = view_contents(rt, argument(call, 0));
    const needle = argument(call, 1);
    const offset_i64 = integer_argument(argument(call, 2));
    const is_forward = argument(call, 4) == value_module.true_value;
    const end_i64 = integer_argument(argument(call, 5));
    const haystack_length = if (enc == .ucs2) buffer.len & ~@as(usize, 1) else buffer.len;
    const needle_units = string.units_of(rt, needle);
    const needle_length = node_string_bytes.size(needle_units, enc);
    var search_end = search_end_of(end_i64, haystack_length);
    if (enc == .ucs2) search_end &= ~@as(usize, 1);
    const opt_offset = index_of_offset(haystack_length, offset_i64, @intCast(needle_length), is_forward);
    if (needle_length == 0) {
        const clamped = @min(opt_offset, @as(i64, @intCast(search_end)));
        return value_module.from_number(@floatFromInt(clamped));
    }
    if (haystack_length == 0) return value_module.from_number(-1);
    var offset = search_offset(opt_offset, search_end, is_forward) orelse return value_module.from_number(-1);
    if (enc == .ucs2 and is_forward) {
        offset += offset % 2;
        if (offset >= search_end) return value_module.from_number(-1);
    }
    check(rt, offset < haystack_length, "(offset) < (haystack_length)");
    if ((is_forward and needle_length + offset > search_end) or needle_length > search_end) {
        return value_module.from_number(-1);
    }
    const gpa = runtime_state.system_allocator(rt);
    var result: usize = search_end;
    if (enc == .ucs2) {
        const needle_value = node_string_bytes.two_byte_value(gpa, needle_units) catch return node_string_bytes.throw_allocation_failed(rt);
        defer gpa.free(needle_value);
        if (search_end < 2 or needle_value.len < 1) return value_module.from_number(-1);
        const haystack = units16_of(gpa, buffer[0..search_end]) catch return node_string_bytes.throw_allocation_failed(rt);
        defer haystack.deinit(gpa);
        result = nbytes.search_string(u16, haystack.units.ptr, search_end / 2, needle_value.ptr, needle_value.len, offset / 2, is_forward);
        result *= 2;
    } else if (enc == .utf8) {
        const needle_value = node_string_bytes.utf8_value(gpa, needle_units) catch return node_string_bytes.throw_allocation_failed(rt);
        defer gpa.free(needle_value);
        check(rt, needle_length >= needle_value.len, "(needle_length) >= (needle_value.length())");
        result = nbytes.search_string(u8, buffer.ptr, search_end, needle_value.ptr, needle_length, offset, is_forward);
    } else if (enc == .ascii or enc == .latin1) {
        const needle_data = gpa.alloc(u8, needle_length) catch return node_string_bytes.throw_allocation_failed(rt);
        defer gpa.free(needle_data);
        _ = node_string_bytes.write(rt, needle_data, needle_units, enc);
        result = nbytes.search_string(u8, buffer.ptr, search_end, needle_data.ptr, needle_length, offset, is_forward);
    }
    if (result >= search_end) return value_module.from_number(-1);
    return value_module.from_number(@floatFromInt(result));
}

//
// IndexOfBuffer(buffer, needle, byteOffset, encoding, dir, end): where the needle's bytes
// are in the buffer, by whole units for UCS2, or -1.
//
pub fn index_of_buffer(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    check(rt, value_module.is_object(argument(call, 1)), "args[1]->IsObject()");
    check(rt, value_module.is_number(argument(call, 2)), "args[2]->IsNumber()");
    check(rt, value_module.is_number(argument(call, 3)), "args[3]->IsInt32()");
    check(rt, value_module.is_boolean(argument(call, 4)), "args[4]->IsBoolean()");
    check(rt, value_module.is_number(argument(call, 5)), "args[5]->IsNumber()");
    const enc: node_string_bytes.Encoding = @enumFromInt(@as(u8, @intCast(integer_argument(argument(call, 3)))));
    if (!has_instance(argument(call, 0))) return throw_not_buffer(rt);
    if (!has_instance(argument(call, 1))) return throw_not_buffer(rt);
    const haystack = view_contents(rt, argument(call, 0));
    const needle = view_contents(rt, argument(call, 1));
    const offset_i64 = integer_argument(argument(call, 2));
    const is_forward = argument(call, 4) == value_module.true_value;
    const end_i64 = integer_argument(argument(call, 5));
    const haystack_length = haystack.len;
    const needle_length = needle.len;
    var search_end = search_end_of(end_i64, haystack_length);
    if (enc == .ucs2) search_end &= ~@as(usize, 1);
    const opt_offset = index_of_offset(haystack_length, offset_i64, @intCast(needle_length), is_forward);
    if (needle_length == 0) {
        const clamped = @min(opt_offset, @as(i64, @intCast(search_end)));
        return value_module.from_number(@floatFromInt(clamped));
    }
    if (haystack_length == 0) return value_module.from_number(-1);
    const offset = search_offset(opt_offset, search_end, is_forward) orelse return value_module.from_number(-1);
    check(rt, offset < haystack_length, "(offset) < (haystack_length)");
    if ((is_forward and needle_length + offset > search_end) or needle_length > search_end) {
        return value_module.from_number(-1);
    }
    var result: usize = search_end;
    if (enc == .ucs2) {
        if (search_end < 2 or needle_length < 2) return value_module.from_number(-1);
        const gpa = runtime_state.system_allocator(rt);
        const haystack_units = units16_of(gpa, haystack[0..search_end]) catch return node_string_bytes.throw_allocation_failed(rt);
        defer haystack_units.deinit(gpa);
        const needle_units = units16_of(gpa, needle) catch return node_string_bytes.throw_allocation_failed(rt);
        defer needle_units.deinit(gpa);
        result = nbytes.search_string(u16, haystack_units.units.ptr, search_end / 2, needle_units.units.ptr, needle_length / 2, offset / 2, is_forward);
        result *= 2;
    } else {
        result = nbytes.search_string(u8, haystack.ptr, search_end, needle.ptr, needle_length, offset, is_forward);
    }
    if (result >= search_end) return value_module.from_number(-1);
    return value_module.from_number(@floatFromInt(result));
}

//
// IndexOfNumberImpl: where the byte `needle` is in the buffer, by memchr forward and
// MemrchrFill backward, or -1.
//
pub fn index_of_number_impl(rt: *Runtime, buffer_obj: Value, needle: u32, offset_i64: i64, end_i64: i64, is_forward: bool) i64 {
    const buffer = view_contents(rt, buffer_obj);
    const buffer_length = buffer.len;
    const opt_offset = index_of_offset(buffer_length, offset_i64, 1, is_forward);
    if (opt_offset <= -1 or buffer_length == 0) return -1;
    const offset: usize = @intCast(opt_offset);
    const search_end = search_end_of(end_i64, buffer_length);
    const byte: u8 = @truncate(needle);
    var ptr: ?[*]const u8 = null;
    if (is_forward) {
        if (offset >= search_end) return -1;
        ptr = nbytes.memchr(buffer.ptr + offset, byte, search_end - offset);
    } else {
        const backward_end = @min(offset + 1, search_end);
        if (backward_end == 0) return -1;
        ptr = nbytes.memrchr_fill(buffer.ptr, byte, backward_end);
    }
    if (ptr) |found| return @intCast(@intFromPtr(found) - @intFromPtr(buffer.ptr));
    return -1;
}

//
// SlowIndexOfNumber(buffer, needle, byteOffset, dir, end).
//
pub fn slow_index_of_number(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    check(rt, value_module.is_number(argument(call, 1)), "args[1]->IsUint32()");
    check(rt, value_module.is_number(argument(call, 2)), "args[2]->IsNumber()");
    check(rt, value_module.is_boolean(argument(call, 3)), "args[3]->IsBoolean()");
    check(rt, value_module.is_number(argument(call, 4)), "args[4]->IsNumber()");
    if (!has_instance(argument(call, 0))) return throw_not_buffer(rt);
    const needle = conversions.number_to_uint32(value_module.to_number_unchecked(argument(call, 1)));
    const offset_i64 = integer_argument(argument(call, 2));
    const is_forward = argument(call, 3) == value_module.true_value;
    const end_i64 = integer_argument(argument(call, 4));
    const result = index_of_number_impl(rt, argument(call, 0), needle, offset_i64, end_i64, is_forward);
    return value_module.from_number(@floatFromInt(result));
}

//
// Swap16, Swap32 and Swap64(buffer): reverses each group of two, four or eight bytes.
//
pub fn swap(comptime group: usize) define.NativeBody {
    return struct {
        fn run(rt: *Runtime, call: *const NativeCall) Thrown!Value {
            const bytes = view_contents(rt, argument(call, 0));
            const swapped = switch (group) {
                2 => nbytes.swap_bytes16(bytes),
                4 => nbytes.swap_bytes32(bytes),
                else => nbytes.swap_bytes64(bytes),
            };
            check(rt, swapped, "nbytes::SwapBytes(ts_obj_data, ts_obj_length)");
            return undefined_value;
        }
    }.run;
}

//
// The CHECK IsUtf8, IsAscii and StringLengthUtf8 make of their one argument: a typed
// array, an ArrayBuffer or a SharedArrayBuffer.
//
fn check_bytes_argument(rt: *Runtime, call: *const NativeCall) void {
    check(rt, call.arguments.len == 1, "(args.Length()) == (1)");
    const value = argument(call, 0);
    const is_bytes = value_module.is_object(value) and switch (object_layout.class_of(value)) {
        .typed_array, .array_buffer => true,
        else => false,
    };
    check(rt, is_bytes, "args[0]->IsTypedArray() || args[0]->IsArrayBuffer() || args[0]->IsSharedArrayBuffer()");
}

//
// IsUtf8(view): ValidateUtf8, whether the bytes are valid UTF-8.
//
pub fn is_utf8(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    check_bytes_argument(rt, call);
    const abv = view_contents(rt, argument(call, 0));
    return value_module.from_boolean(abv.len == 0 or simdutf.utf8_validate(abv));
}

//
// IsAscii(view): ValidateAscii, whether every byte is below 0x80.
//
pub fn is_ascii(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    check_bytes_argument(rt, call);
    const abv = view_contents(rt, argument(call, 0));
    return value_module.from_boolean(abv.len == 0 or simdutf.ascii_validate_with_errors(abv).error_code == .success);
}

//
// IsLatin1(string): ContainsOnlyOneByte, whether every unit is at most 0xFF.
//
pub fn is_latin1(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    check(rt, call.arguments.len == 1, "(args.Length()) == (1)");
    check(rt, value_module.is_string(argument(call, 0)), "args[0]->IsString()");
    const units = string.units_of(rt, argument(call, 0));
    if (units.utf16) |wide| {
        for (wide) |unit| {
            if (unit > 0xFF) return value_module.false_value;
        }
    }
    return value_module.true_value;
}

//
// Utf16LengthFromInvalidUtf8: the UTF-16 units UTF-8 decodes to, each maximal bad subpart
// counting one U+FFFD.
//
pub fn utf16_length_from_invalid_utf8(data: []const u8) usize {
    var units: usize = 0;
    var p: usize = 0;
    while (p < data.len) {
        const lead = data[p];
        if (lead < 0x80) {
            p += 1;
            units += 1;
            continue;
        }
        var len: usize = 0;
        var lo: u8 = 0x80;
        var hi: u8 = 0xBF;
        if (lead >= 0xC2 and lead <= 0xDF) {
            len = 2;
        } else if (lead >= 0xE0 and lead <= 0xEF) {
            len = 3;
            if (lead == 0xE0) lo = 0xA0;
            if (lead == 0xED) hi = 0x9F;
        } else if (lead >= 0xF0 and lead <= 0xF4) {
            len = 4;
            if (lead == 0xF0) lo = 0x90;
            if (lead == 0xF4) hi = 0x8F;
        } else {
            p += 1;
            units += 1;
            continue;
        }
        var i: usize = 1;
        while (i < len and p + i < data.len) : (i += 1) {
            const c = data[p + i];
            const bad = if (i == 1) (c < lo or c > hi) else (c < 0x80 or c > 0xBF);
            if (bad) break;
        }
        if (i == len) {
            p += len;
            units += if (len == 4) 2 else 1;
        } else {
            p += i;
            units += 1;
        }
    }
    return units;
}

//
// StringLengthUtf8Impl: the UTF-16 units the bytes decode to as UTF-8.
//
pub fn string_length_utf8_impl(data: []const u8) f64 {
    if (data.len == 0) return 0;
    const r = simdutf.utf8_validate_with_errors(data);
    if (r.error_code == .success) {
        return @floatFromInt(simdutf.utf16_length_from_utf8(data));
    }
    const valid = simdutf.utf16_length_from_utf8(data[0..r.count]);
    return @floatFromInt(valid + utf16_length_from_invalid_utf8(data[r.count..]));
}

//
// StringLengthUtf8(view).
//
pub fn string_length_utf8(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    check_bytes_argument(rt, call);
    return value_module.from_number(string_length_utf8_impl(view_contents(rt, argument(call, 0))));
}


//
// createUnsafeArrayBuffer(size): an ArrayBuffer of `size` bytes. Node's gives memory
// it has not cleared; jsn's is always cleared.
//
pub fn create_unsafe_array_buffer_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    assert(value_module.is_object(state));
    const result = try construct_global(rt, "ArrayBuffer", &.{argument(call, 0)});
    assert(value_module.is_object(result));
    return node_shared.finish_construct(made, result);
}

//
// arrayBufferAlignedOffset(buffer, alignment): 0, because jsn's ArrayBuffer memory
// always starts 8-byte aligned and a program cannot see addresses, so a buffer starts
// aligned at offset 0.
//
pub fn array_buffer_aligned_offset_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    assert(value_module.is_object(state));
    assert(argument(call, 0) != value_module.empty_value);
    return node_shared.finish_construct(made, number_value(0));
}

//
// setDetachKey(buffer, key): returns undefined and changes no state, because only
// worker threads transfer buffers and jsn has none.
//
pub fn set_detach_key_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    assert(value_module.is_object(state));
    assert(argument(call, 0) != value_module.empty_value);
    return node_shared.finish_construct(made, undefined_value);
}

//
// getOwnNonIndexProperties(target, filter): the own keys of `target` that are not array
// indices, enumerable only when `filter` is ONLY_ENUMERABLE.
//
pub fn get_own_non_index_properties_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const target = argument(call, 0);
    const filter = argument(call, 1);
    const keys = node_shared.make_array(rt);
    const own_keys = try call_global_method(rt, "Reflect", "ownKeys", &.{target});
    const record = try iteration.get_iterator(rt, own_keys, false);
    while (true) {
        const key = try iteration.step(rt, record);
        if (key == value_module.empty_value) {
            break;
        }
        if (try is_index_key(rt, key)) {
            continue;
        }
        if (strictly_equal(rt, filter, number_value(2))) {
            const enumerable = try is_enumerable_key(rt, target, key);
            if (!enumerable) {
                continue;
            }
        }
        _ = try node_shared.call_method(rt, keys, "push", &.{key});
    }
    assert(value_module.is_object(state));
    assert(value_module.is_object(keys));
    return node_shared.finish_construct(made, keys);
}

//
// Returns whether `key` is an array index key, as `${+key >>> 0}` === key with the
// index not 4294967295, as in the JavaScript module. A symbol key is not one.
//
pub fn is_index_key(rt: *Runtime, key: Value) Thrown!bool {
    assert(key != value_module.empty_value);
    assert(key != value_module.exception_value);
    if (!value_module.is_string(key)) {
        return false;
    }
    const number = try conversions.to_number(rt, key);
    const index = conversions.number_to_uint32(number);
    if (index == 4294967295) {
        return false;
    }
    const text = try conversions.to_string(rt, number_value(@floatFromInt(index)));
    assert(value_module.is_string(text));
    return strictly_equal(rt, text, key);
}

//
// Returns whether `key` of `target` is enumerable, by the propertyIsEnumerable
// method of Object.prototype, read from the global Object at call time as the
// JavaScript module read it.
//
pub fn is_enumerable_key(rt: *Runtime, target: Value, key: Value) Thrown!bool {
    assert(target != value_module.empty_value);
    assert(key != value_module.empty_value);
    const object_constructor = try node_shared.read_global(rt, "Object");
    const prototype = try property_value(rt, object_constructor, "prototype");
    const method = try property_value(rt, prototype, "propertyIsEnumerable");
    const result = try function.call(rt, method, target, &.{key});
    assert(result != value_module.empty_value);
    return conversions.to_boolean(result);
}

test {
    _ = @import("node-buffer-binding.test.zig");
}
