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
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const iteration = @import("../iteration.zig");
const node_buffer = @import("node-buffer.zig");
const node_modules = @import("node-modules.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const operators = @import("../operators.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const typed_array_buffer = @import("../typed-array-buffer.zig");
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
// Lists the exports this module reads from node:internal/errors, its first dependency,
// in the order the JavaScript module imported them.
//
pub const error_names = [_][]const u8{"ERR_UNKNOWN_ENCODING"};

//
// Lists the exports this module reads from node:internal/globals/encoding, its second
// dependency, in the order the JavaScript module imported them.
//
pub const encoding_names = [_][]const u8{ "atob", "btoa" };

//
// Fills node:internal/buffer-binding's exports. The module's dependencies, in the order
// its description in the module table lists them, are node:internal/errors first and
// node:internal/globals/encoding second, which are the imports the JavaScript module
// had.
//
pub fn evaluate_buffer_binding(rt: *Runtime, index: u64) Thrown!void {
    const state = node_shared.make_state(rt);
    const errors_object = try read_dependency(rt, index, 0, &error_names);
    node_shared.state_set(rt, state, "errors", errors_object);
    const encoding_object = try read_dependency(rt, index, 1, &encoding_names);
    node_shared.state_set(rt, state, "encoding", encoding_object);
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
    const encoding_entries = [_]struct {
        name: []const u8,
        number: f64,
    }{
        .{
            .name = "utf8",
            .number = 0,
        },
        .{
            .name = "utf16le",
            .number = 1,
        },
        .{
            .name = "latin1",
            .number = 2,
        },
        .{
            .name = "ascii",
            .number = 3,
        },
        .{
            .name = "base64",
            .number = 4,
        },
        .{
            .name = "base64url",
            .number = 5,
        },
        .{
            .name = "hex",
            .number = 6,
        },
    };
    for (encoding_entries) |entry| {
        const number = number_value(entry.number);
        node_shared.define_data(rt, encodings_map, entry.name, number, attribute.default_data);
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
// Captures the values the module imported from its dependencies in the shared state:
// ERR_UNKNOWN_ENCODING, atob and btoa, each the very value its dependency exported.
//
pub fn capture_dependencies(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    const errors_object = try state_value(rt, state, "errors");
    const unknown = try property_value(rt, errors_object, "ERR_UNKNOWN_ENCODING");
    set_state_value(rt, state, "ERR_UNKNOWN_ENCODING", unknown);
    const encoding_object = try state_value(rt, state, "encoding");
    for (encoding_names) |name| {
        const value = try property_value(rt, encoding_object, name);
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
    const slice_names = [_][]const u8{
        "utf8Slice", "ucs2Slice", "latin1Slice", "asciiSlice",
        "base64Slice", "base64urlSlice", "hexSlice",
    };
    for (slice_names, 0..) |name, encoding| {
        const made = make_arrow(rt, slicer_body, "", 3, state);
        define.slots_of(made)[1] = number_value(@floatFromInt(encoding));
        set_state_value(rt, state, name, made);
    }
    const write_names = [_][]const u8{
        "utf8WriteStatic", "ucs2Write", "latin1WriteStatic", "asciiWriteStatic",
        "base64Write", "base64urlWrite", "hexWrite",
    };
    for (write_names, 0..) |name, encoding| {
        const made = make_arrow(rt, writer_body, "", 2, state);
        define.slots_of(made)[1] = number_value(@floatFromInt(encoding));
        set_state_value(rt, state, name, made);
    }
    const native_names = [_][]const u8{
        "byteLengthUtf8", "stringLengthUtf8", "isUtf8", "isAscii", "isLatin1",
    };
    const native_bodies = [_]define.NativeBody{
        node_buffer.byte_length_utf8,
        node_buffer.string_length_utf8,
        node_buffer.is_utf8,
        node_buffer.is_ascii,
        node_buffer.is_latin1,
    };
    inline for (native_names, native_bodies) |name, body| {
        const made = define.create_function(rt, body, define.key_of(rt, name), 1);
        define.slots_of(made)[0] = state;
        assert(object.is_callable(made));
        set_state_value(rt, state, name, made);
    }
    const plain_entries = [_]struct {
        name: []const u8,
        body: define.NativeBody,
        length: u32,
    }{
        .{
            .name = "byteLengthUtf8Fast",
            .body = byte_length_utf8_fast_body,
            .length = 1,
        },
        .{
            .name = "compare",
            .body = compare_body,
            .length = 2,
        },
        .{
            .name = "compareOffset",
            .body = compare_offset_body,
            .length = 6,
        },
        .{
            .name = "copy",
            .body = copy_body,
            .length = 5,
        },
        .{
            .name = "fill",
            .body = fill_body,
            .length = 5,
        },
        .{
            .name = "indexOfBuffer",
            .body = index_of_buffer_body,
            .length = 6,
        },
        .{
            .name = "indexOfNumber",
            .body = index_of_number_body,
            .length = 5,
        },
        .{
            .name = "indexOfString",
            .body = index_of_string_body,
            .length = 6,
        },
    };
    inline for (plain_entries) |entry| {
        const made = make_plain(rt, entry.body, entry.name, entry.length, state);
        set_state_value(rt, state, entry.name, made);
    }
    const swap_names = [_][]const u8{ "swap16", "swap32", "swap64" };
    const swap_sizes = [_]f64{ 2, 4, 8 };
    for (swap_names, swap_sizes) |name, size| {
        const made = make_arrow(rt, swapper_body, "", 1, state);
        define.slots_of(made)[1] = number_value(size);
        set_state_value(rt, state, name, made);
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
// Returns the text of `enc` as a template substitution gives it, lowered by the
// toLowerCase method read from it at call time, as `${enc}`.toLowerCase() in the
// JavaScript module did.
//
pub fn lowered_template(rt: *Runtime, enc: Value) Thrown!Value {
    assert(enc != value_module.empty_value);
    assert(!value_module.is_nullish(enc));
    const text = try node_shared.to_string_value(rt, enc);
    const lowered = try node_shared.call_method(rt, text, "toLowerCase", &.{});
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
// Returns the string of the bytes of `buf` from `start` to `end` in the encoding whose
// number the called slicer holds in its second slot, by the native in node-buffer.zig.
//
pub fn slicer_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    assert(value_module.is_object(state));
    const encoding = define.slots_of(call.callee)[1];
    assert(value_module.is_number(encoding));
    const arguments = [_]Value{ argument(call, 0), encoding, argument(call, 1), argument(call, 2) };
    return call_native(rt, node_buffer.buffer_slice, &arguments);
}

//
// Writes `string` into `buf` from `offset`, at most `length` bytes, in the encoding
// whose number the called writer holds in its second slot, and returns how many bytes
// it wrote. The offset defaults to 0 and the length to the bytes left in the buffer,
// as the arrow function's parameter defaults gave them.
//
pub fn writer_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    assert(value_module.is_object(state));
    const encoding = define.slots_of(call.callee)[1];
    assert(value_module.is_number(encoding));
    const buf = argument(call, 0);
    var offset = argument(call, 2);
    if (offset == undefined_value) {
        offset = number_value(0);
    }
    var length = argument(call, 3);
    if (length == undefined_value) {
        const byte_length = try property_value(rt, buf, "byteLength");
        length = try numeric_values(rt, .subtract, byte_length, offset);
    }
    const arguments = [_]Value{ buf, argument(call, 1), encoding, offset, length };
    return call_native(rt, node_buffer.buffer_write, &arguments);
}

//
// Calls a native function of node-buffer.zig with `arguments` and returns what it
// returns, as the JavaScript module called it through import.meta.jsn.
//
pub fn call_native(
    rt: *Runtime,
    comptime body: define.NativeBody,
    arguments: []const Value,
) Thrown!Value {
    assert(arguments.len > 0);
    assert(arguments.len <= 6);
    const call: NativeCall = .{
        .callee = undefined_value,
        .this = undefined_value,
        .arguments = arguments,
        .new_target = undefined_value,
    };
    const result = try body(rt, &call);
    assert(result != value_module.empty_value);
    return result;
}

//
// byteLengthUtf8Fast(string): how many bytes a string takes as UTF-8. Node's gives -1
// when it cannot count; the native always can.
//
pub fn byte_length_utf8_fast_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    assert(value_module.is_object(state));
    const arguments = [_]Value{argument(call, 0)};
    const result = try call_native(rt, node_buffer.byte_length_utf8, &arguments);
    assert(value_module.is_number(result));
    return node_shared.finish_construct(made, result);
}

//
// compare(a, b): -1, 0 or 1 as the bytes of `a` sort before, the same as or after the
// bytes of `b`.
//
pub fn compare_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    assert(value_module.is_object(state));
    const arguments = [_]Value{ argument(call, 0), argument(call, 1) };
    const result = try call_native(rt, node_buffer.buffer_compare, &arguments);
    assert(value_module.is_number(result));
    return node_shared.finish_construct(made, result);
}

//
// compareOffset(source, target, targetStart, sourceStart, targetEnd, sourceEnd): -1, 0
// or 1 as the source bytes from sourceStart to sourceEnd sort against the target bytes
// from targetStart to targetEnd.
//
pub fn compare_offset_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    assert(value_module.is_object(state));
    const arguments = [_]Value{
        argument(call, 0), argument(call, 1), argument(call, 3),
        argument(call, 5), argument(call, 2), argument(call, 4),
    };
    const result = try call_native(rt, node_buffer.buffer_compare, &arguments);
    assert(value_module.is_number(result));
    return node_shared.finish_construct(made, result);
}

//
// Returns a Uint8Array over `buffer` from `byte_offset` of `length` bytes, by
// constructing the global Uint8Array read at call time, as the JavaScript module did.
// A length of undefined gives a view to the end of the buffer.
//
pub fn make_uint8_view(
    rt: *Runtime,
    buffer: Value,
    byte_offset: Value,
    length: Value,
) Thrown!Value {
    assert(buffer != value_module.empty_value);
    assert(byte_offset != value_module.empty_value);
    const arguments = [_]Value{ buffer, byte_offset, length };
    const made = try construct_global(rt, "Uint8Array", &arguments);
    assert(value_module.is_object(made));
    return made;
}

//
// Returns a Uint8Array of `length` zero bytes, by constructing the global Uint8Array
// read at call time.
//
pub fn make_uint8_array(rt: *Runtime, length: Value) Thrown!Value {
    assert(length != value_module.empty_value);
    assert(length != value_module.exception_value);
    const made = try construct_global(rt, "Uint8Array", &.{length});
    assert(value_module.is_object(made));
    return made;
}

//
// Returns a view of the whole of `view`'s bytes: a Uint8Array over its buffer from its
// byte offset of its byte length, reading those properties as the JavaScript module
// read them.
//
pub fn whole_view(rt: *Runtime, view: Value) Thrown!Value {
    assert(view != value_module.empty_value);
    assert(view != value_module.exception_value);
    const buffer = try property_value(rt, view, "buffer");
    const byte_offset = try property_value(rt, view, "byteOffset");
    const byte_length = try property_value(rt, view, "byteLength");
    return make_uint8_view(rt, buffer, byte_offset, byte_length);
}

//
// copy(source, target, targetStart, sourceStart, nb): copies `nb` bytes of `source`
// from `sourceStart` into `target` at `targetStart` and returns `nb`.
//
pub fn copy_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const source = argument(call, 0);
    const target = argument(call, 1);
    const target_start = argument(call, 2);
    const source_start = argument(call, 3);
    const count = argument(call, 4);
    const source_buffer = try property_value(rt, source, "buffer");
    const source_offset = try property_value(rt, source, "byteOffset");
    const from_offset = try add_values(rt, source_offset, source_start);
    const from = try make_uint8_view(rt, source_buffer, from_offset, count);
    const target_bytes = try whole_view(rt, target);
    _ = try call_state(rt, state, "typedArraySet", target_bytes, &.{ from, target_start });
    assert(count != value_module.empty_value);
    return node_shared.finish_construct(made, count);
}

//
// fill(buf, value, offset, end, encoding): fills `buf` from `offset` to `end` with a
// string in an encoding or a view's bytes, repeated, or with a byte value, and returns
// 0, -1 when the value makes no bytes, or -2 when the range is outside the buffer.
//
pub fn fill_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const result = try fill_value(
        rt,
        state,
        argument(call, 0),
        argument(call, 1),
        argument(call, 2),
        argument(call, 3),
        argument(call, 4),
    );
    assert(value_module.is_number(result));
    return node_shared.finish_construct(made, result);
}

//
// Fills `buf` from `offset` to `end` for fill, returning 0, -1 or -2 as fill does.
//
pub fn fill_value(
    rt: *Runtime,
    state: Value,
    buf: Value,
    value: Value,
    offset: Value,
    end: Value,
    encoding: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(buf != value_module.empty_value);
    if (try compare_values(rt, .greater, offset, end)) {
        return number_value(-2);
    }
    const byte_length = try property_value(rt, buf, "byteLength");
    if (try compare_values(rt, .greater, end, byte_length)) {
        return number_value(-2);
    }
    const bytes = try whole_view(rt, buf);
    var pattern = undefined_value;
    if (value_module.is_string(value)) {
        pattern = try fill_string_pattern(rt, state, value, encoding);
    } else {
        const is_view = try call_global_method(rt, "ArrayBuffer", "isView", &.{value});
        if (conversions.to_boolean(is_view)) {
            pattern = try whole_view(rt, value);
        } else {
            const byte = try numeric_values(rt, .bitwise_and, value, number_value(255));
            _ = try call_state(rt, state, "typedArrayFill", bytes, &.{ byte, offset, end });
            return number_value(0);
        }
    }
    const pattern_length = try property_value(rt, pattern, "length");
    if (strictly_equal(rt, pattern_length, number_value(0))) {
        return number_value(-1);
    }
    const total = try numeric_values(rt, .subtract, end, offset);
    if (strictly_equal(rt, total, number_value(0))) {
        return number_value(0);
    }
    try fill_pattern(rt, state, bytes, pattern, pattern_length, offset, total);
    return number_value(0);
}

//
// Returns the bytes a fill string makes in `encoding`, throwing ERR_UNKNOWN_ENCODING
// for an encoding node does not know, cut to the bytes the write of the string made.
//
pub fn fill_string_pattern(
    rt: *Runtime,
    state: Value,
    value: Value,
    encoding: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(value_module.is_string(value));
    const enc = try normalize_encoding_value(rt, state, encoding);
    if (enc == undefined_value) {
        return throw_state_error(rt, state, "ERR_UNKNOWN_ENCODING", &.{encoding});
    }
    var length = try property_value(rt, value, "length");
    if (equals_text(rt, enc, "utf8")) {
        length = try call_native(rt, node_buffer.byte_length_utf8, &.{value});
    } else {
        if (equals_text(rt, enc, "utf16le")) {
            length = try numeric_values(rt, .multiply, length, number_value(2));
        }
    }
    const pattern = try make_uint8_array(rt, length);
    const encodings_map = try state_value(rt, state, "encodingsMap");
    const encoding_number = try property_key_value(rt, encodings_map, enc);
    const write_arguments = [_]Value{ pattern, value, encoding_number, number_value(0), length };
    const written = try call_native(rt, node_buffer.buffer_write, &write_arguments);
    const cut_arguments = [_]Value{ number_value(0), written };
    const cut = try call_state(rt, state, "typedArraySubarray", pattern, &cut_arguments);
    assert(value_module.is_object(cut));
    return cut;
}

//
// Repeats `pattern` over `bytes` from `offset` for `total` bytes, doubling the part
// already filled with copyWithin as the JavaScript module did.
//
pub fn fill_pattern(
    rt: *Runtime,
    state: Value,
    bytes: Value,
    pattern: Value,
    pattern_length: Value,
    offset: Value,
    total: Value,
) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(bytes));
    const first = try call_global_method(rt, "Math", "min", &.{ pattern_length, total });
    const part_arguments = [_]Value{ number_value(0), first };
    const part = try call_state(rt, state, "typedArraySubarray", pattern, &part_arguments);
    _ = try call_state(rt, state, "typedArraySet", bytes, &.{ part, offset });
    var filled = try call_global_method(rt, "Math", "min", &.{ pattern_length, total });
    while (try compare_values(rt, .less, filled, total)) {
        const left = try numeric_values(rt, .subtract, total, filled);
        const chunk = try call_global_method(rt, "Math", "min", &.{ filled, left });
        const target = try add_values(rt, offset, filled);
        const source_end = try add_values(rt, offset, chunk);
        _ = try node_shared.call_method(rt, bytes, "copyWithin", &.{ target, offset, source_end });
        filled = try add_values(rt, filled, chunk);
    }
    assert(filled != value_module.empty_value);
}

//
// Returns the first `end` bytes of `buffer`, the range node's searches look in, or
// `buffer` itself when `end` is undefined or not below its byte length.
//
pub fn search_range(rt: *Runtime, buffer: Value, end: Value) Thrown!Value {
    assert(buffer != value_module.empty_value);
    assert(end != value_module.empty_value);
    if (end == undefined_value) {
        return buffer;
    }
    const byte_length = try property_value(rt, buffer, "byteLength");
    const below = try compare_values(rt, .less, end, byte_length);
    if (!below) {
        return buffer;
    }
    var length = number_value(0);
    if (try compare_values(rt, .greater, end, number_value(0))) {
        length = try call_global_method(rt, "Math", "trunc", &.{end});
    }
    const backing = try property_value(rt, buffer, "buffer");
    const byte_offset = try property_value(rt, buffer, "byteOffset");
    return make_uint8_view(rt, backing, byte_offset, length);
}

//
// indexOfBuffer(buffer, value, byteOffset, encoding, dir, end): where the bytes of
// `value` first are in `buffer` from `byteOffset` on, or last are at or before it when
// `dir` is false, looking only in the first `end` bytes, or -1.
//
pub fn index_of_buffer_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const result = try index_of_buffer_value(
        rt,
        state,
        argument(call, 0),
        argument(call, 1),
        argument(call, 2),
        argument(call, 3),
        argument(call, 4),
        argument(call, 5),
    );
    assert(value_module.is_number(result));
    return node_shared.finish_construct(made, result);
}

//
// Returns where the bytes of `value` are in `buffer` for indexOfBuffer and
// indexOfString, which called it in the JavaScript module.
//
pub fn index_of_buffer_value(
    rt: *Runtime,
    state: Value,
    buffer: Value,
    value: Value,
    byte_offset: Value,
    encoding: Value,
    dir: Value,
    end: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(buffer != value_module.empty_value);
    const range = try search_range(rt, buffer, end);
    const utf16le = try encoding_number_of(rt, state, "utf16le");
    const ucs2 = value_module.from_boolean(strictly_equal(rt, encoding, utf16le));
    const arguments = [_]Value{ range, value, byte_offset, ucs2, dir };
    return call_native(rt, node_buffer.buffer_index_of, &arguments);
}

//
// indexOfNumber(buffer, value, byteOffset, dir, end): where the byte `value` first is
// in `buffer` from `byteOffset` on, or last is at or before it when `dir` is false,
// looking only in the first `end` bytes, or -1.
//
pub fn index_of_number_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    assert(value_module.is_object(state));
    const range = try search_range(rt, argument(call, 0), argument(call, 4));
    const arguments = [_]Value{ range, argument(call, 1), argument(call, 2), argument(call, 3) };
    const result = try call_native(rt, node_buffer.buffer_index_of_byte, &arguments);
    assert(value_module.is_number(result));
    return node_shared.finish_construct(made, result);
}

//
// indexOfString(buffer, value, byteOffset, encoding, dir, end): where the bytes of the
// string `value` in `encoding` first are in `buffer` from `byteOffset` on, or last are
// at or before it when `dir` is false, looking only in the first `end` bytes, or -1.
//
pub fn index_of_string_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const value = argument(call, 1);
    const encoding = argument(call, 3);
    const utf8 = try encoding_number_of(rt, state, "utf8");
    const utf16le = try encoding_number_of(rt, state, "utf16le");
    var length = undefined_value;
    if (strictly_equal(rt, encoding, utf8)) {
        length = try call_native(rt, node_buffer.byte_length_utf8, &.{value});
    } else {
        length = try property_value(rt, value, "length");
        if (strictly_equal(rt, encoding, utf16le)) {
            length = try numeric_values(rt, .multiply, length, number_value(2));
        }
    }
    const needle = try make_uint8_array(rt, length);
    const write_arguments = [_]Value{ needle, value, encoding, number_value(0), length };
    _ = try call_native(rt, node_buffer.buffer_write, &write_arguments);
    const result = try index_of_buffer_value(
        rt,
        state,
        argument(call, 0),
        needle,
        argument(call, 2),
        encoding,
        argument(call, 4),
        argument(call, 5),
    );
    assert(value_module.is_number(result));
    return node_shared.finish_construct(made, result);
}

//
// Swaps the bytes of `buf` in groups of the size the called swapper holds in its
// second slot, reversing each group, and returns `buf`.
//
pub fn swapper_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    assert(value_module.is_object(state));
    const size = define.slots_of(call.callee)[1];
    assert(value_module.is_number(size));
    const buf = argument(call, 0);
    const bytes = try whole_view(rt, buf);
    var index = number_value(0);
    while (true) {
        const length = try property_value(rt, bytes, "length");
        if (!try compare_values(rt, .less, index, length)) {
            break;
        }
        try swap_group(rt, bytes, index, size);
        index = try add_values(rt, index, size);
    }
    assert(buf != value_module.empty_value);
    return buf;
}

//
// Reverses the group of `size` bytes of `bytes` starting at `index`, swapping the
// outermost pair and moving inwards as the JavaScript module did.
//
pub fn swap_group(rt: *Runtime, bytes: Value, index: Value, size: Value) Thrown!void {
    assert(value_module.is_object(bytes));
    assert(value_module.is_number(size));
    var low = index;
    var high = try numeric_values(rt, .subtract, try add_values(rt, index, size), number_value(1));
    while (try compare_values(rt, .less, low, high)) {
        const byte = try element_value(rt, bytes, low);
        const other = try element_value(rt, bytes, high);
        try assign_element(rt, bytes, low, other);
        try assign_element(rt, bytes, high, byte);
        low = try add_values(rt, low, number_value(1));
        high = try numeric_values(rt, .subtract, high, number_value(1));
    }
    assert(low != value_module.empty_value);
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
