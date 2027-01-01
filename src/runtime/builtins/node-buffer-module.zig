//
// Implements node:buffer in Zig: Buffer, the Uint8Array subclass for bytes, with its
// encodings, and the module's helpers, following node's lib/buffer.js from v26.15.0
// as the JavaScript module in src/node/buffer.js wrote it. What node reads from
// internalBinding('buffer') comes from node:internal/buffer-binding, a dependency
// here. Node's deprecated Buffer() and new Buffer() (DEP0005) throw, buf.slice()
// (DEP0158) is left out, so Uint8Array's copying slice is the one found, and SlowBuffer
// (DEP0030) was removed by node itself. transcode gives what node's ICU binding gives,
// from node-buffer.zig, and Blob, File and resolveObjectURL are not here yet.
// INSPECT_MAX_BYTES can only be read and set as a property of the default export, as
// node's module.exports. node-modules.zig evaluates the module by calling
// evaluate_buffer_module here. docs/node-modules.md explains how built-in modules
// work.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const node_buffer = @import("node-buffer.zig");
const node_modules = @import("node-modules.zig");
const node_shared = @import("node-shared.zig");
const node_string_bytes = @import("node-string-bytes.zig");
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
// evaluate_buffer_module fills the export cells in that order from the shared state.
//
pub const export_names = [_][]const u8{
    "default", "Buffer", "transcode", "isUtf8", "isAscii", "isLatin1",
    "kMaxLength", "kStringMaxLength", "btoa", "atob", "constants", "Blob",
    "resolveObjectURL", "File",
};

//
// Lists the primordials this module destructured from node:internal/primordials, its
// first dependency, in the order the JavaScript module destructured them.
//
pub const primordial_names = [_][]const u8{
    "Array", "ArrayBufferIsView", "ArrayIsArray", "ArrayPrototypeForEach",
    "MathCeil", "MathFloor", "MathMin", "MathTrunc", "NumberIsInteger",
    "NumberIsNaN", "NumberMAX_SAFE_INTEGER", "NumberMIN_SAFE_INTEGER",
    "ObjectDefineProperties", "ObjectDefineProperty",
    "ObjectPrototypeHasOwnProperty", "ObjectSetPrototypeOf",
    "RegExpPrototypeSymbolReplace", "StringPrototypeCharCodeAt",
    "StringPrototypeSlice", "StringPrototypeToLowerCase", "StringPrototypeTrim",
    "SymbolSpecies", "SymbolToPrimitive", "TypedArrayPrototypeFill",
    "TypedArrayPrototypeGetBuffer", "TypedArrayPrototypeGetByteLength",
    "TypedArrayPrototypeGetByteOffset", "TypedArrayPrototypeGetLength",
    "TypedArrayPrototypeSet", "TypedArrayPrototypeSubarray", "Uint8Array",
};

//
// Describes one value captured from a dependency: the dependency export's name and
// the name it is kept under in the shared state, which differs where the module's own
// value of the same name would clash with it.
//
pub const CaptureEntry = struct {
    //
    // The dependency export's name.
    //
    export_name: []const u8,

    //
    // The name the value is kept under in the shared state.
    //
    state_name: []const u8,
};

//
// Lists the values this module reads from node:internal/buffer-binding, its second
// dependency, in the order the JavaScript module destructured and imported them.
//
pub const binding_entries = [_]CaptureEntry{
    .{
        .export_name = "byteLengthUtf8",
        .state_name = "byteLengthUtf8Slow",
    },
    .{
        .export_name = "byteLengthUtf8Fast",
        .state_name = "byteLengthUtf8Fast",
    },
    .{
        .export_name = "compare",
        .state_name = "bindingCompare",
    },
    .{
        .export_name = "compareOffset",
        .state_name = "compareOffset",
    },
    .{
        .export_name = "copy",
        .state_name = "bindingCopy",
    },
    .{
        .export_name = "fill",
        .state_name = "bindingFill",
    },
    .{
        .export_name = "isAscii",
        .state_name = "bindingIsAscii",
    },
    .{
        .export_name = "isLatin1",
        .state_name = "bindingIsLatin1",
    },
    .{
        .export_name = "isUtf8",
        .state_name = "bindingIsUtf8",
    },
    .{
        .export_name = "stringLengthUtf8",
        .state_name = "bindingStringLengthUtf8",
    },
    .{
        .export_name = "indexOfBuffer",
        .state_name = "indexOfBuffer",
    },
    .{
        .export_name = "indexOfNumber",
        .state_name = "indexOfNumber",
    },
    .{
        .export_name = "indexOfString",
        .state_name = "indexOfString",
    },
    .{
        .export_name = "swap16",
        .state_name = "bindingSwap16",
    },
    .{
        .export_name = "swap32",
        .state_name = "bindingSwap32",
    },
    .{
        .export_name = "swap64",
        .state_name = "bindingSwap64",
    },
    .{
        .export_name = "kMaxLength",
        .state_name = "kMaxLength",
    },
    .{
        .export_name = "kStringMaxLength",
        .state_name = "kStringMaxLength",
    },
    .{
        .export_name = "atob",
        .state_name = "atob",
    },
    .{
        .export_name = "btoa",
        .state_name = "btoa",
    },
    .{
        .export_name = "asciiSlice",
        .state_name = "asciiSlice",
    },
    .{
        .export_name = "base64Slice",
        .state_name = "base64Slice",
    },
    .{
        .export_name = "base64urlSlice",
        .state_name = "base64urlSlice",
    },
    .{
        .export_name = "latin1Slice",
        .state_name = "latin1Slice",
    },
    .{
        .export_name = "hexSlice",
        .state_name = "hexSlice",
    },
    .{
        .export_name = "ucs2Slice",
        .state_name = "ucs2Slice",
    },
    .{
        .export_name = "utf8Slice",
        .state_name = "utf8Slice",
    },
    .{
        .export_name = "base64Write",
        .state_name = "base64Write",
    },
    .{
        .export_name = "base64urlWrite",
        .state_name = "base64urlWrite",
    },
    .{
        .export_name = "hexWrite",
        .state_name = "hexWrite",
    },
    .{
        .export_name = "ucs2Write",
        .state_name = "ucs2Write",
    },
    .{
        .export_name = "ALL_PROPERTIES",
        .state_name = "ALL_PROPERTIES",
    },
    .{
        .export_name = "ONLY_ENUMERABLE",
        .state_name = "ONLY_ENUMERABLE",
    },
    .{
        .export_name = "getOwnNonIndexProperties",
        .state_name = "getOwnNonIndexProperties",
    },
    .{
        .export_name = "customInspectSymbol",
        .state_name = "customInspectSymbol",
    },
    .{
        .export_name = "lazyDOMException",
        .state_name = "lazyDOMException",
    },
    .{
        .export_name = "normalizeEncoding",
        .state_name = "normalizeEncoding",
    },
    .{
        .export_name = "kIsEncodingSymbol",
        .state_name = "kIsEncodingSymbol",
    },
    .{
        .export_name = "encodingsMap",
        .state_name = "encodingsMap",
    },
};

//
// Lists the exports this module reads from node:util/types, its third dependency, in
// the order the JavaScript module imported them.
//
pub const type_names = [_][]const u8{
    "isAnyArrayBuffer", "isArrayBufferView", "isUint8Array", "isTypedArray",
};

//
// Lists the exports this module reads from node:internal/errors, its fifth
// dependency, in the order the JavaScript module imported them. The fourth dependency
// is node:util, for inspect.
//
pub const error_names = [_][]const u8{
    "ERR_BUFFER_OUT_OF_BOUNDS", "ERR_INVALID_ARG_TYPE", "ERR_INVALID_ARG_VALUE",
    "ERR_INVALID_BUFFER_SIZE", "ERR_MISSING_ARGS", "ERR_OUT_OF_RANGE",
    "ERR_UNKNOWN_ENCODING", "genericNodeError", "validateArray", "validateBuffer",
    "validateInteger", "validateNumber", "validateString",
};

//
// Lists the exports this module reads from node:internal/buffer, its sixth
// dependency, in the order the JavaScript module imported them.
//
pub const internal_names = [_][]const u8{
    "FastBuffer", "markAsUntransferable", "addBufferPrototypeMethods",
    "createUnsafeBuffer", "createUnsafeAlignedBuffer", "alignmentPadding",
    "asciiWrite", "latin1Write", "utf8Write",
};

//
// Gives the encodings node's encodingOps table holds, one entry for each name
// getEncodingOps can return, with ucs2 and utf16le apart as node's table keeps them
// apart although they share an encoding number, a write and a slice.
//
pub const EncodingOps = enum {
    utf8,
    ucs2,
    utf16le,
    latin1,
    ascii,
    base64,
    base64url,
    hex,
};

//
// Describes one function the module creates: the name it is kept under in the shared
// state, the function's own name, its body, its length and whether it is a plain
// function or a closure function with no prototype, as an arrow function, a method or
// a getter is.
//
pub const FunctionEntry = struct {
    //
    // The name the function is kept under in the shared state.
    //
    state_name: []const u8,

    //
    // The function's own name.
    //
    function_name: []const u8,

    //
    // The Zig function the function runs.
    //
    body: define.NativeBody,

    //
    // The function's length.
    //
    length: u32,

    //
    // Whether the function is a closure function: true for an arrow function, a
    // method or a getter, false for a plain function.
    //
    closure: bool,
};

//
// Fills node:buffer's exports. The module's dependencies, in the order its
// description in the module table lists them, are node:internal/primordials,
// node:internal/buffer-binding, node:util/types, node:util, node:internal/errors and
// node:internal/buffer and node:internal/globals/web-streams, which are the
// imports the JavaScript module had.
//
pub fn evaluate_buffer_module(rt: *Runtime, index: u64) Thrown!void {
    const state = node_shared.make_state(rt);
    const primordials = try node_modules.dependency_export(rt, index, 0, "default");
    assert(value_module.is_object(primordials));
    node_shared.state_set(rt, state, "primordials", primordials);
    const binding = try read_dependency_entries(rt, index, 1, &binding_entries);
    node_shared.state_set(rt, state, "bufferBinding", binding);
    const types = try read_dependency(rt, index, 2, &type_names);
    node_shared.state_set(rt, state, "utilTypes", types);
    const util = try read_dependency(rt, index, 3, &.{"inspect"});
    node_shared.state_set(rt, state, "util", util);
    const errors_object = try read_dependency(rt, index, 4, &error_names);
    node_shared.state_set(rt, state, "errors", errors_object);
    const internal = try read_dependency(rt, index, 5, &internal_names);
    node_shared.state_set(rt, state, "internalBuffer", internal);
    const web_names = [_][]const u8{ "Blob", "File", "resolveObjectURL" };
    for (web_names) |name| {
        const value = try node_modules.dependency_export(rt, index, 6, name);
        node_shared.state_set(rt, state, name, value);
    }
    try create_buffer_module(rt, state);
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
// Reads the dependency exports `entries` lists from the dependency at `position` into
// a null-prototype object holding each under its export name, and returns the object.
//
pub fn read_dependency_entries(
    rt: *Runtime,
    index: u64,
    position: u64,
    entries: []const CaptureEntry,
) Thrown!Value {
    assert(entries.len > 0);
    const made = object.create_object(rt, value_module.null_value);
    for (entries) |entry| {
        const value = try node_modules.dependency_export(rt, index, position, entry.export_name);
        assert(value != value_module.empty_value);
        node_shared.define_data(rt, made, entry.export_name, value, attribute.default_data);
    }
    assert(value_module.is_object(made));
    return made;
}

//
// Creates Buffer, its prototype methods, the pool, the constants and the default
// export object, and keeps each export in the shared state under its export name, in
// the order the JavaScript module created and assigned them. The state holds the
// dependency objects evaluate_buffer_module read.
//
pub fn create_buffer_module(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    try capture_dependencies(rt, state);
    try create_functions(rt, state);
    rt.buffer_constructor = try state_value(rt, state, "Buffer");
    const buffer = try state_value(rt, state, "Buffer");
    const fast_buffer = try state_value(rt, state, "FastBuffer");
    const prototype = try property_value(rt, fast_buffer, "prototype");
    try assign_named(rt, prototype, "constructor", buffer);
    try assign_named(rt, buffer, "prototype", prototype);
    _ = try call_state(rt, state, "addBufferPrototypeMethods", undefined_value, &.{prototype});
    try create_constants(rt, state);
    try assign_named(rt, buffer, "poolSize", number_value(64 * 1024));
    try create_pool_state(rt, state);
    try assign_buffer_statics(rt, state, buffer);
    try capture_encoding_values(rt, state);
    try assign_named(rt, buffer, "byteLength", try state_value(rt, state, "byteLength"));
    try assign_named(rt, buffer, "stringLength", try state_value(rt, state, "stringLength"));
    try define_prototype_accessors(rt, state, prototype);
    try assign_prototype_methods(rt, state, prototype);
    try create_default_object(rt, state);
    assert(value_module.is_object(buffer));
}

//
// Captures the values the module took from its dependencies in the shared state: the
// primordials, the buffer-binding values, the util/types checks, util.inspect, the
// error constructors and validators, and the internal buffer values, each under the
// name the JavaScript module held it by or a name that keeps it apart from the
// module's own value of the same name.
//
pub fn capture_dependencies(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    try capture_names(rt, state, "primordials", &primordial_names);
    try capture_entry_names(rt, state, "bufferBinding", &binding_entries);
    try capture_names(rt, state, "utilTypes", &type_names);
    const util = try state_value(rt, state, "util");
    const inspect = try property_value(rt, util, "inspect");
    set_state_value(rt, state, "utilInspect", inspect);
    try capture_names(rt, state, "errors", &error_names);
    try capture_names(rt, state, "internalBuffer", &internal_names);
    assert(value_module.is_object(util));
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
// Captures the properties `entries` lists of the dependency object the shared state
// holds under `dependency_name`, each in the shared state under the state name its
// entry gives.
//
pub fn capture_entry_names(
    rt: *Runtime,
    state: Value,
    dependency_name: []const u8,
    entries: []const CaptureEntry,
) Thrown!void {
    assert(dependency_name.len > 0);
    assert(entries.len > 0);
    const dependency = try state_value(rt, state, dependency_name);
    assert(value_module.is_object(dependency));
    for (entries) |entry| {
        const value = try property_value(rt, dependency, entry.export_name);
        assert(value != value_module.empty_value);
        set_state_value(rt, state, entry.state_name, value);
    }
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
// Makes a function that is not constructible and has no prototype, as an arrow
// function, a method or a getter is, holding the shared state in its first slot.
//
pub fn make_closure(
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
// Returns an array holding the strings in `names`, as an array literal of the
// expected type names an error constructor takes.
//
pub fn text_array(rt: *Runtime, names: []const []const u8) Value {
    assert(names.len > 0);
    const made = node_shared.make_array(rt);
    for (names) |name| {
        const text = node_shared.text_value(rt, name);
        _ = node_shared.array_push(rt, made, text) catch unreachable;
    }
    assert(value_module.is_object(made));
    return made;
}

//
// Checks `value` as an offset named `name` between 0 and `max`, by validateInteger
// from node:internal/errors with kMaxLength as the default maximum, as the module's
// validateOffset did. A maximum of undefined gives that default.
//
pub fn validate_offset(
    rt: *Runtime,
    state: Value,
    value: Value,
    name: []const u8,
    max: Value,
) Thrown!void {
    assert(name.len > 0);
    assert(value_module.is_object(state));
    var limit = max;
    if (limit == undefined_value) {
        limit = try state_value(rt, state, "kMaxLength");
    }
    const arguments = [_]Value{ value, node_shared.text_value(rt, name), number_value(0), limit };
    _ = try call_state(rt, state, "validateInteger", undefined_value, &arguments);
}

//
// Returns whether `value` is a Buffer, as `value instanceof Buffer` gives it, through
// the Symbol.hasInstance method Buffer inherits.
//
pub fn is_buffer_value(rt: *Runtime, state: Value, value: Value) Thrown!bool {
    assert(value_module.is_object(state));
    assert(value != value_module.empty_value);
    const buffer = try state_value(rt, state, "Buffer");
    const result = try operators.instance_of(rt, value, buffer);
    assert(buffer != value_module.empty_value);
    return result;
}

//
// Returns whether `value` is a Uint8Array, by isUint8Array from node:util/types.
//
pub fn is_uint8_array_value(rt: *Runtime, state: Value, value: Value) Thrown!bool {
    assert(value_module.is_object(state));
    assert(value != value_module.empty_value);
    const result = try call_state(rt, state, "isUint8Array", undefined_value, &.{value});
    assert(result != value_module.empty_value);
    return conversions.to_boolean(result);
}

//
// Throws ERR_INVALID_ARG_TYPE naming `name`, the expected types in `expected` and the
// value received, as the JavaScript module threw it for a value of the wrong type.
//
pub fn throw_invalid_arg_type(
    rt: *Runtime,
    state: Value,
    name: Value,
    expected: []const []const u8,
    value: Value,
) Thrown {
    assert(value_module.is_object(state));
    assert(expected.len > 0);
    const kinds = text_array(rt, expected);
    return throw_state_error(rt, state, "ERR_INVALID_ARG_TYPE", &.{ name, kinds, value });
}

//
// Defines an accessor named by `key` on `target` with `getter` and, when `setter` is
// not undefined, `setter`, with `attributes`, as Object.defineProperty defined the
// module's accessors. The getter and setter are the functions the module made for
// them, named get and set.
//
pub fn define_accessor(
    rt: *Runtime,
    target: Value,
    key: Value,
    getter: Value,
    setter: Value,
    attributes: u64,
) void {
    assert(value_module.is_object(target));
    assert(object.is_property_key(key));
    object.define_accessor_with_attributes(rt, target, key, getter, setter, attributes);
    assert(value_module.is_object(getter));
}

//
// Creates the module's functions and keeps each in the shared state under the name
// its entry gives: the plain functions Buffer, its statics and the prototype methods
// as plain functions, and Buffer.of, the getters and the setter as closure functions
// with no prototype, as the arrow function, methods and accessors in node's code
// were.
//
pub fn create_functions(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    const entries = [_]FunctionEntry{
        .{
            .state_name = "Buffer",
            .function_name = "Buffer",
            .body = buffer_body,
            .length = 3,
            .closure = false,
        },
        .{
            .state_name = "speciesGetter",
            .function_name = "get",
            .body = species_getter_body,
            .length = 0,
            .closure = true,
        },
        .{
            .state_name = "Buffer.from",
            .function_name = "from",
            .body = from_body,
            .length = 3,
            .closure = false,
        },
        .{
            .state_name = "Buffer.copyBytesFrom",
            .function_name = "copyBytesFrom",
            .body = copy_bytes_from_body,
            .length = 3,
            .closure = false,
        },
        .{
            .state_name = "Buffer.of",
            .function_name = "of",
            .body = of_body,
            .length = 0,
            .closure = true,
        },
        .{
            .state_name = "Buffer.alloc",
            .function_name = "alloc",
            .body = alloc_body,
            .length = 3,
            .closure = false,
        },
        .{
            .state_name = "Buffer.allocUnsafe",
            .function_name = "allocUnsafe",
            .body = alloc_unsafe_body,
            .length = 2,
            .closure = false,
        },
        .{
            .state_name = "Buffer.allocUnsafeSlow",
            .function_name = "allocUnsafeSlow",
            .body = alloc_unsafe_slow_body,
            .length = 2,
            .closure = false,
        },
        .{
            .state_name = "Buffer.isBuffer",
            .function_name = "isBuffer",
            .body = is_buffer_body,
            .length = 1,
            .closure = false,
        },
        .{
            .state_name = "Buffer.compare",
            .function_name = "compare",
            .body = compare_static_body,
            .length = 2,
            .closure = false,
        },
        .{
            .state_name = "Buffer.isEncoding",
            .function_name = "isEncoding",
            .body = is_encoding_body,
            .length = 1,
            .closure = false,
        },
        .{
            .state_name = "Buffer.concat",
            .function_name = "concat",
            .body = concat_body,
            .length = 2,
            .closure = false,
        },
        .{
            .state_name = "byteLength",
            .function_name = "byteLength",
            .body = byte_length_body,
            .length = 2,
            .closure = false,
        },
        .{
            .state_name = "stringLength",
            .function_name = "stringLength",
            .body = string_length_body,
            .length = 1,
            .closure = false,
        },
        .{
            .state_name = "parentGetter",
            .function_name = "get",
            .body = parent_getter_body,
            .length = 0,
            .closure = true,
        },
        .{
            .state_name = "offsetGetter",
            .function_name = "get",
            .body = offset_getter_body,
            .length = 0,
            .closure = true,
        },
        .{
            .state_name = "prototype.copy",
            .function_name = "copy",
            .body = copy_prototype_body,
            .length = 4,
            .closure = false,
        },
        .{
            .state_name = "prototype.toString",
            .function_name = "toString",
            .body = to_string_body,
            .length = 3,
            .closure = false,
        },
        .{
            .state_name = "prototype.equals",
            .function_name = "equals",
            .body = equals_body,
            .length = 1,
            .closure = false,
        },
        .{
            .state_name = "prototype.inspect",
            .function_name = "inspect",
            .body = inspect_body,
            .length = 2,
            .closure = false,
        },
        .{
            .state_name = "prototype.compare",
            .function_name = "compare",
            .body = compare_prototype_body,
            .length = 5,
            .closure = false,
        },
        .{
            .state_name = "prototype.indexOf",
            .function_name = "indexOf",
            .body = index_of_body,
            .length = 4,
            .closure = false,
        },
        .{
            .state_name = "prototype.lastIndexOf",
            .function_name = "lastIndexOf",
            .body = last_index_of_body,
            .length = 4,
            .closure = false,
        },
        .{
            .state_name = "prototype.includes",
            .function_name = "includes",
            .body = includes_body,
            .length = 4,
            .closure = false,
        },
        .{
            .state_name = "prototype.fill",
            .function_name = "fill",
            .body = fill_prototype_body,
            .length = 4,
            .closure = false,
        },
        .{
            .state_name = "prototype.write",
            .function_name = "write",
            .body = write_prototype_body,
            .length = 4,
            .closure = false,
        },
        .{
            .state_name = "prototype.toJSON",
            .function_name = "toJSON",
            .body = to_json_body,
            .length = 0,
            .closure = false,
        },
        .{
            .state_name = "prototype.subarray",
            .function_name = "subarray",
            .body = subarray_body,
            .length = 2,
            .closure = false,
        },
        .{
            .state_name = "prototype.swap16",
            .function_name = "swap16",
            .body = swap16_body,
            .length = 0,
            .closure = false,
        },
        .{
            .state_name = "prototype.swap32",
            .function_name = "swap32",
            .body = swap32_body,
            .length = 0,
            .closure = false,
        },
        .{
            .state_name = "prototype.swap64",
            .function_name = "swap64",
            .body = swap64_body,
            .length = 0,
            .closure = false,
        },
        .{
            .state_name = "transcode",
            .function_name = "transcode",
            .body = transcode_body,
            .length = 3,
            .closure = false,
        },
        .{
            .state_name = "isUtf8",
            .function_name = "isUtf8",
            .body = is_utf8_body,
            .length = 1,
            .closure = false,
        },
        .{
            .state_name = "isAscii",
            .function_name = "isAscii",
            .body = is_ascii_body,
            .length = 1,
            .closure = false,
        },
        .{
            .state_name = "isLatin1",
            .function_name = "isLatin1",
            .body = is_latin1_body,
            .length = 1,
            .closure = false,
        },
        .{
            .state_name = "inspectMaxBytesGetter",
            .function_name = "get",
            .body = inspect_max_bytes_getter_body,
            .length = 0,
            .closure = true,
        },
        .{
            .state_name = "inspectMaxBytesSetter",
            .function_name = "set",
            .body = inspect_max_bytes_setter_body,
            .length = 1,
            .closure = true,
        },
    };
    inline for (entries) |entry| {
        var made = undefined_value;
        if (entry.closure) {
            made = make_closure(rt, entry.body, entry.function_name, entry.length, state);
        } else {
            made = make_plain(rt, entry.body, entry.function_name, entry.length, state);
        }
        assert(object.is_callable(made));
        set_state_value(rt, state, entry.state_name, made);
    }
    assert(value_module.is_object(state));
}


//
// Creates the constants object with MAX_LENGTH and MAX_STRING_LENGTH, enumerable and
// neither writable nor configurable as Object.defineProperties defined them, and keeps
// it in the shared state.
//
pub fn create_constants(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    const constants = object.create_plain_object(rt);
    const max_length = try state_value(rt, state, "kMaxLength");
    node_shared.define_data(rt, constants, "MAX_LENGTH", max_length, attribute.enumerable);
    const max_string = try state_value(rt, state, "kStringMaxLength");
    const max_string_name = "MAX_STRING_LENGTH";
    node_shared.define_data(rt, constants, max_string_name, max_string, attribute.enumerable);
    set_state_value(rt, state, "constants", constants);
    assert(value_module.is_object(constants));
}

//
// Creates the pool the module allocates small buffers from: the pool variables start
// undefined, as the module's let declarations left them, and createPool fills them.
//
pub fn create_pool_state(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    const names = [_][]const u8{ "poolSize", "poolOffset", "poolBase", "allocPool", "allocBuffer" };
    for (names) |name| {
        set_state_value(rt, state, name, undefined_value);
    }
    try create_pool(rt, state);
    assert(value_module.is_object(state));
}

//
// Creates a new pool: an aligned buffer of Buffer.poolSize bytes, whose ArrayBuffer
// is marked untransferable, with the pool offset back at the start, as node's
// createPool did. The pool is over-allocated to be able to align it, so poolBase is
// where the pool starts inside the allocation.
//
pub fn create_pool(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    const buffer = try state_value(rt, state, "Buffer");
    const pool_size = try property_value(rt, buffer, "poolSize");
    set_state_value(rt, state, "poolSize", pool_size);
    const arguments = [_]Value{ pool_size, number_value(64) };
    const create_name = "createUnsafeAlignedBuffer";
    const alloc_buffer = try call_state(rt, state, create_name, undefined_value, &arguments);
    set_state_value(rt, state, "allocBuffer", alloc_buffer);
    const alloc_pool = try property_value(rt, alloc_buffer, "buffer");
    set_state_value(rt, state, "allocPool", alloc_pool);
    const get_byte_offset = try state_value(rt, state, "TypedArrayPrototypeGetByteOffset");
    const pool_base = try function.call(rt, get_byte_offset, undefined_value, &.{alloc_buffer});
    set_state_value(rt, state, "poolBase", pool_base);
    _ = try call_state(rt, state, "markAsUntransferable", undefined_value, &.{alloc_pool});
    set_state_value(rt, state, "poolOffset", number_value(0));
    assert(value_module.is_object(alloc_buffer));
}

//
// Aligns the pool offset up to a multiple of eight, so slices handed out of the pool
// are 8 byte aligned relative to the start of the pool, as node's alignPool did.
//
pub fn align_pool(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    var pool_offset = try state_value(rt, state, "poolOffset");
    const remainder = try numeric_values(rt, .bitwise_and, pool_offset, number_value(7));
    if (conversions.to_boolean(remainder)) {
        pool_offset = try numeric_values(rt, .bitwise_or, pool_offset, number_value(7));
        pool_offset = try add_values(rt, pool_offset, number_value(1));
        set_state_value(rt, state, "poolOffset", pool_offset);
    }
    assert(pool_offset != value_module.empty_value);
}

//
// Assigns Buffer's static methods onto Buffer in node's order, each enumerable,
// writable and configurable as an assignment makes it, defines the Symbol.species
// getter before from, sets Buffer's prototype to Uint8Array where node's code set it,
// and assigns the isEncoding function under the kIsEncodingSymbol after isEncoding.
//
pub fn assign_buffer_statics(rt: *Runtime, state: Value, buffer: Value) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(buffer));
    const species = try state_value(rt, state, "SymbolSpecies");
    const species_getter = try state_value(rt, state, "speciesGetter");
    define_accessor(rt, buffer, species, species_getter, undefined_value, attribute.configurable);
    const first_names = [_][]const u8{ "from", "copyBytesFrom", "of" };
    for (first_names) |name| {
        const state_name = try buffer_state_name(rt, name);
        const method = try state_value(rt, state, state_name);
        try assign_named(rt, buffer, name, method);
    }
    const uint8_array = try state_value(rt, state, "Uint8Array");
    const set_prototype = try state_value(rt, state, "ObjectSetPrototypeOf");
    _ = try function.call(rt, set_prototype, undefined_value, &.{ buffer, uint8_array });
    const rest_names = [_][]const u8{
        "alloc", "allocUnsafe", "allocUnsafeSlow", "isBuffer", "compare", "isEncoding",
    };
    for (rest_names) |name| {
        const state_name = try buffer_state_name(rt, name);
        const method = try state_value(rt, state, state_name);
        try assign_named(rt, buffer, name, method);
    }
    const is_encoding = try state_value(rt, state, "Buffer.isEncoding");
    const is_encoding_symbol = try state_value(rt, state, "kIsEncodingSymbol");
    try assign_value(rt, buffer, is_encoding_symbol, is_encoding);
    const concat = try state_value(rt, state, "Buffer.concat");
    try assign_named(rt, buffer, "concat", concat);
    assert(value_module.is_object(buffer));
}

//
// Returns the text of `value` as a slice of bytes, for a state name built as a
// string value. The text is Latin-1, as every state name here is.
//
pub fn text_slice(rt: *Runtime, value: Value) Thrown![]const u8 {
    assert(value_module.is_string(value));
    const units = string.units_of(rt, value);
    assert(units.latin1 != null);
    return units.latin1.?;
}

//
// Returns the state name of Buffer's static method `name`, which is the method's name
// with Buffer. in front of it, as create_functions kept it.
//
pub fn buffer_state_name(rt: *Runtime, name: []const u8) Thrown![]const u8 {
    assert(name.len > 0);
    const joined = try join_text(rt, &.{
        node_shared.text_value(rt, "Buffer."),
        node_shared.text_value(rt, name),
    });
    const slice = try text_slice(rt, joined);
    assert(slice.len > name.len);
    return slice;
}

//
// Captures the encoding numbers the encodingOps table held, reading encodingsMap in
// the table's order and keeping each number in the shared state under the encoding's
// name, so a later change to the map does not change the operations.
//
pub fn capture_encoding_values(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    const encodings_map = try state_value(rt, state, "encodingsMap");
    const entries = [_][2][]const u8{
        .{ "utf8", "utf8" },
        .{ "ucs2", "utf16le" },
        .{ "utf16le", "utf16le" },
        .{ "latin1", "latin1" },
        .{ "ascii", "ascii" },
        .{ "base64", "base64" },
        .{ "base64url", "base64url" },
        .{ "hex", "hex" },
    };
    inline for (entries) |entry| {
        const number = try property_value(rt, encodings_map, entry[1]);
        const key = try join_text(rt, &.{
            node_shared.text_value(rt, "encodingVal:"),
            node_shared.text_value(rt, entry[0]),
        });
        set_state_value(rt, state, try text_slice(rt, key), number);
    }
    assert(value_module.is_object(encodings_map));
}

//
// Defines the parent and offset getters on Buffer.prototype, enumerable and not
// configurable as Object.defineProperty defined them, in node's order.
//
pub fn define_prototype_accessors(rt: *Runtime, state: Value, prototype: Value) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(prototype));
    const parent_getter = try state_value(rt, state, "parentGetter");
    define_accessor(
        rt,
        prototype,
        define.key_of(rt, "parent"),
        parent_getter,
        undefined_value,
        attribute.enumerable,
    );
    const offset_getter = try state_value(rt, state, "offsetGetter");
    define_accessor(
        rt,
        prototype,
        define.key_of(rt, "offset"),
        offset_getter,
        undefined_value,
        attribute.enumerable,
    );
    assert(value_module.is_object(prototype));
}

//
// Assigns Buffer.prototype's own methods in node's order, each enumerable, writable
// and configurable as an assignment makes it: copy, toString, equals, the inspect
// method under the custom inspect symbol and as inspect, compare, indexOf,
// lastIndexOf, includes, fill, write, toJSON, subarray, the swaps and toLocaleString,
// which is the toString function itself. INSPECT_MAX_BYTES starts at 50, where node's
// code declared it before the inspect method.
//
pub fn assign_prototype_methods(rt: *Runtime, state: Value, prototype: Value) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(prototype));
    const first_names = [_][]const u8{ "copy", "toString", "equals" };
    for (first_names) |name| {
        try assign_prototype_method(rt, state, prototype, name);
    }
    set_state_value(rt, state, "INSPECT_MAX_BYTES", number_value(50));
    const inspect = try state_value(rt, state, "prototype.inspect");
    const custom_symbol = try state_value(rt, state, "customInspectSymbol");
    try assign_value(rt, prototype, custom_symbol, inspect);
    try assign_named(rt, prototype, "inspect", inspect);
    const rest_names = [_][]const u8{
        "compare", "indexOf", "lastIndexOf", "includes", "fill", "write",
        "toJSON", "subarray", "swap16", "swap32", "swap64",
    };
    for (rest_names) |name| {
        try assign_prototype_method(rt, state, prototype, name);
    }
    const to_string = try state_value(rt, state, "prototype.toString");
    try assign_named(rt, prototype, "toLocaleString", to_string);
    assert(value_module.is_object(prototype));
}

//
// Assigns the prototype method `name` onto `prototype`, from the function the shared
// state holds for it.
//
pub fn assign_prototype_method(
    rt: *Runtime,
    state: Value,
    prototype: Value,
    name: []const u8,
) Thrown!void {
    assert(name.len > 0);
    assert(value_module.is_object(prototype));
    const key = try join_text(rt, &.{
        node_shared.text_value(rt, "prototype."),
        node_shared.text_value(rt, name),
    });
    const method = try state_value(rt, state, try text_slice(rt, key));
    try assign_named(rt, prototype, name, method);
    assert(object.is_callable(method));
}

//
// Creates the default export object with Buffer, transcode, isUtf8, isAscii,
// isLatin1, kMaxLength, kStringMaxLength, btoa and atob in node's order, each
// enumerable, writable and configurable as an object literal makes it, then defines
// constants, enumerable and neither writable nor configurable, and the
// INSPECT_MAX_BYTES accessor, enumerable and configurable, as
// Object.defineProperties defined them.
//
pub fn create_default_object(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    const made = object.create_plain_object(rt);
    const names = [_][]const u8{
        "Buffer", "transcode", "isUtf8", "isAscii", "isLatin1",
        "kMaxLength", "kStringMaxLength", "btoa", "atob",
    };
    for (names) |name| {
        const value = try state_value(rt, state, name);
        node_shared.define_data(rt, made, name, value, attribute.default_data);
    }
    const constants = try state_value(rt, state, "constants");
    node_shared.define_data(rt, made, "constants", constants, attribute.enumerable);
    const getter = try state_value(rt, state, "inspectMaxBytesGetter");
    const setter = try state_value(rt, state, "inspectMaxBytesSetter");
    const attributes = attribute.enumerable | attribute.configurable;
    define_accessor(rt, made, define.key_of(rt, "INSPECT_MAX_BYTES"), getter, setter, attributes);
    const web_names = [_][]const u8{ "Blob", "resolveObjectURL", "File" };
    for (web_names) |name| {
        const value = try state_value(rt, state, name);
        node_shared.define_data(rt, made, name, value, attribute.default_data);
    }
    set_state_value(rt, state, "default", made);
    assert(value_module.is_object(made));
}

//
// Returns the name of the encoding `ops` is for, as the encodingOps table named it.
//
pub fn ops_name(ops: EncodingOps) []const u8 {
    const names = [_][]const u8{
        "utf8", "ucs2", "utf16le", "latin1", "ascii", "base64", "base64url", "hex",
    };
    const name = names[@intFromEnum(ops)];
    assert(name.len > 0);
    assert(name.len <= 9);
    return name;
}

//
// Returns the encoding number the encodingOps entry for `ops` held, captured from
// encodingsMap when the module evaluated.
//
pub fn ops_encoding_value(rt: *Runtime, state: Value, ops: EncodingOps) Thrown!Value {
    assert(value_module.is_object(state));
    const key = try join_text(rt, &.{
        node_shared.text_value(rt, "encodingVal:"),
        node_shared.text_value(rt, ops_name(ops)),
    });
    const value = try state_value(rt, state, try text_slice(rt, key));
    assert(value != value_module.empty_value);
    return value;
}

//
// Returns how many bytes `text` takes in the encoding `ops` is for, by the byteLength
// function the encodingOps entry held.
//
pub fn ops_byte_length(rt: *Runtime, state: Value, ops: EncodingOps, text: Value) Thrown!Value {
    assert(value_module.is_object(state));
    assert(text != value_module.empty_value);
    switch (ops) {
        .utf8 => {
            return byte_length_utf8_value(rt, state, text);
        },
        .ucs2, .utf16le => {
            const length = try property_value(rt, text, "length");
            return numeric_values(rt, .multiply, length, number_value(2));
        },
        .latin1, .ascii => {
            return property_value(rt, text, "length");
        },
        .base64, .base64url => {
            const length = try property_value(rt, text, "length");
            return base64_byte_length(rt, state, text, length);
        },
        .hex => {
            const length = try property_value(rt, text, "length");
            return numeric_values(rt, .shift_right_unsigned, length, number_value(1));
        },
    }
}

//
// Writes `text` into `buf` from `offset` for at most `length` bytes in the encoding
// `ops` is for, by the write function the encodingOps entry held, and returns how
// many bytes it wrote.
//
pub fn ops_write(
    rt: *Runtime,
    state: Value,
    ops: EncodingOps,
    buf: Value,
    text: Value,
    offset: Value,
    length: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(buf != value_module.empty_value);
    const names = [_][]const u8{
        "utf8Write", "ucs2Write", "ucs2Write", "latin1Write",
        "asciiWrite", "base64Write", "base64urlWrite", "hexWrite",
    };
    const arguments = [_]Value{ buf, text, offset, length };
    const result = try call_state(rt, state, names[@intFromEnum(ops)], undefined_value, &arguments);
    assert(result != value_module.empty_value);
    return result;
}

//
// Returns the string of the bytes of `buf` from `start` to `end` in the encoding
// `ops` is for, by the slice function the encodingOps entry held.
//
pub fn ops_slice(
    rt: *Runtime,
    state: Value,
    ops: EncodingOps,
    buf: Value,
    start: Value,
    end: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(buf != value_module.empty_value);
    const names = [_][]const u8{
        "utf8Slice", "ucs2Slice", "ucs2Slice", "latin1Slice",
        "asciiSlice", "base64Slice", "base64urlSlice", "hexSlice",
    };
    const arguments = [_]Value{ buf, start, end };
    const result = try call_state(rt, state, names[@intFromEnum(ops)], undefined_value, &arguments);
    assert(result != value_module.empty_value);
    return result;
}

//
// Returns where `value` is in `buf` from `byte_offset` on, or last is at or before it
// when `dir` is false, looking only in the first `end` bytes, in the encoding `ops`
// is for, by the indexOf function the encodingOps entry held. For the encodings whose
// entry made a buffer of the string first, that buffer comes from the pool as node's
// entry made it.
//
pub fn ops_index_of(
    rt: *Runtime,
    state: Value,
    ops: EncodingOps,
    buf: Value,
    value: Value,
    byte_offset: Value,
    dir: Value,
    end: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(buf != value_module.empty_value);
    const encoding_value = try ops_encoding_value(rt, state, ops);
    switch (ops) {
        .utf8, .ucs2, .utf16le, .latin1 => {
            const arguments = [_]Value{ buf, value, byte_offset, encoding_value, dir, end };
            return call_state(rt, state, "indexOfString", undefined_value, &arguments);
        },
        .ascii, .base64, .base64url, .hex => {
            const needle = try from_string_fast(rt, state, value, ops);
            const arguments = [_]Value{ buf, needle, byte_offset, encoding_value, dir, end };
            return call_state(rt, state, "indexOfBuffer", undefined_value, &arguments);
        },
    }
}

//
// Returns the encodingOps entry for `encoding`, or null for an encoding node does not
// know, as node's getEncodingOps does: the encoding is converted to a string, then
// matched by its length and its text, lowered where node's code lowered it by the
// StringPrototypeToLowerCase primordial.
//
pub fn get_encoding_ops(rt: *Runtime, state: Value, encoding: Value) Thrown!?EncodingOps {
    assert(value_module.is_object(state));
    assert(encoding != value_module.empty_value);
    const text = try add_values(rt, encoding, node_shared.text_value(rt, ""));
    assert(value_module.is_string(text));
    switch (string.length_of(text)) {
        4 => {
            if (equals_text(rt, text, "utf8")) {
                return .utf8;
            }
            if (equals_text(rt, text, "ucs2")) {
                return .ucs2;
            }
            const lowered = try lowered_text(rt, state, text);
            if (equals_text(rt, lowered, "utf8")) {
                return .utf8;
            }
            if (equals_text(rt, lowered, "ucs2")) {
                return .ucs2;
            }
        },
        5 => {
            if (equals_text(rt, text, "utf-8")) {
                return .utf8;
            }
            if (equals_text(rt, text, "ascii")) {
                return .ascii;
            }
            if (equals_text(rt, text, "ucs-2")) {
                return .ucs2;
            }
            const lowered = try lowered_text(rt, state, text);
            if (equals_text(rt, lowered, "utf-8")) {
                return .utf8;
            }
            if (equals_text(rt, lowered, "ascii")) {
                return .ascii;
            }
            if (equals_text(rt, lowered, "ucs-2")) {
                return .ucs2;
            }
        },
        7 => {
            if (equals_text(rt, text, "utf16le")) {
                return .utf16le;
            }
            const lowered = try lowered_text(rt, state, text);
            if (equals_text(rt, lowered, "utf16le")) {
                return .utf16le;
            }
        },
        8 => {
            if (equals_text(rt, text, "utf-16le")) {
                return .utf16le;
            }
            const lowered = try lowered_text(rt, state, text);
            if (equals_text(rt, lowered, "utf-16le")) {
                return .utf16le;
            }
        },
        6 => {
            if (equals_text(rt, text, "latin1")) {
                return .latin1;
            }
            if (equals_text(rt, text, "binary")) {
                return .latin1;
            }
            if (equals_text(rt, text, "base64")) {
                return .base64;
            }
            const lowered = try lowered_text(rt, state, text);
            if (equals_text(rt, lowered, "latin1")) {
                return .latin1;
            }
            if (equals_text(rt, lowered, "binary")) {
                return .latin1;
            }
            if (equals_text(rt, lowered, "base64")) {
                return .base64;
            }
        },
        3 => {
            if (equals_text(rt, text, "hex")) {
                return .hex;
            }
            const lowered = try lowered_text(rt, state, text);
            if (equals_text(rt, lowered, "hex")) {
                return .hex;
            }
        },
        9 => {
            if (equals_text(rt, text, "base64url")) {
                return .base64url;
            }
            const lowered = try lowered_text(rt, state, text);
            if (equals_text(rt, lowered, "base64url")) {
                return .base64url;
            }
        },
        else => {},
    }
    return null;
}

//
// Returns `text` lowered, by the StringPrototypeToLowerCase primordial, as
// getEncodingOps lowered an encoding.
//
pub fn lowered_text(rt: *Runtime, state: Value, text: Value) Thrown!Value {
    assert(value_module.is_object(state));
    assert(value_module.is_string(text));
    const lower_name = "StringPrototypeToLowerCase";
    const lowered = try call_state(rt, state, lower_name, undefined_value, &.{text});
    assert(lowered != value_module.empty_value);
    return lowered;
}

//
// Returns how many bytes `text` takes as UTF-8, by byteLengthUtf8Fast from
// node:internal/buffer-binding and its slow form when the fast form gives -1, as the
// module's byteLengthUtf8 did.
//
pub fn byte_length_utf8_value(rt: *Runtime, state: Value, text: Value) Thrown!Value {
    assert(value_module.is_object(state));
    assert(text != value_module.empty_value);
    const length = try call_state(rt, state, "byteLengthUtf8Fast", undefined_value, &.{text});
    if (strictly_equal(rt, length, number_value(-1))) {
        return call_state(rt, state, "byteLengthUtf8Slow", undefined_value, &.{text});
    }
    assert(length != value_module.empty_value);
    return length;
}

//
// Returns how many bytes the base64 text `text` of `bytes` characters makes, taking
// padding off the count first, as node's base64ByteLength does.
//
pub fn base64_byte_length(
    rt: *Runtime,
    state: Value,
    text: Value,
    given_bytes: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(text != value_module.empty_value);
    var bytes = given_bytes;
    const last_index = try numeric_values(rt, .subtract, bytes, number_value(1));
    const last_code = try char_code_at(rt, state, text, last_index);
    if (strictly_equal(rt, last_code, number_value(0x3d))) {
        bytes = try numeric_values(rt, .subtract, bytes, number_value(1));
    }
    if (try compare_values(rt, .greater, bytes, number_value(1))) {
        const index = try numeric_values(rt, .subtract, bytes, number_value(1));
        const code = try char_code_at(rt, state, text, index);
        if (strictly_equal(rt, code, number_value(0x3d))) {
            bytes = try numeric_values(rt, .subtract, bytes, number_value(1));
        }
    }
    const scaled = try numeric_values(rt, .multiply, bytes, number_value(3));
    const result = try numeric_values(rt, .shift_right_unsigned, scaled, number_value(2));
    assert(result != value_module.empty_value);
    return result;
}

//
// Returns the code unit of `text` at `index`, by the StringPrototypeCharCodeAt
// primordial.
//
pub fn char_code_at(rt: *Runtime, state: Value, text: Value, index: Value) Thrown!Value {
    assert(value_module.is_object(state));
    assert(text != value_module.empty_value);
    const arguments = [_]Value{ text, index };
    const char_name = "StringPrototypeCharCodeAt";
    const result = try call_state(rt, state, char_name, undefined_value, &arguments);
    assert(result != value_module.empty_value);
    return result;
}

//
// Returns half of Buffer.poolSize, shifted right one bit as node's allocation code
// worked out the largest size it hands out of the pool, reading Buffer.poolSize at
// call time.
//
pub fn pool_half_size(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const buffer = try state_value(rt, state, "Buffer");
    const pool_size = try property_value(rt, buffer, "poolSize");
    const half = try numeric_values(rt, .shift_right_unsigned, pool_size, number_value(1));
    assert(half != value_module.empty_value);
    return half;
}

//
// Returns a FastBuffer slice of the pool of `size` bytes at the pool offset, making a
// new pool first when `size` does not fit in what is left, and advances the pool
// offset past it aligned, as node's allocation code did in each place it handed out a
// slice. The caller has already decided the size belongs in the pool.
//
pub fn pool_slice(rt: *Runtime, state: Value, size: Value) Thrown!Value {
    return make_pool_slice(rt, state, size, true);
}

//
// Returns a FastBuffer slice of the pool of `size` bytes at the pool offset, making a
// new pool first when `size` does not fit in what is left, and advances the pool
// offset past it aligned when `advance` is set. fromArrayLike advances it only after
// copying the elements in, as node's code did.
//
pub fn make_pool_slice(rt: *Runtime, state: Value, size: Value, advance: bool) Thrown!Value {
    assert(value_module.is_object(state));
    assert(size != value_module.empty_value);
    const pool_size = try state_value(rt, state, "poolSize");
    var pool_offset = try state_value(rt, state, "poolOffset");
    const left = try numeric_values(rt, .subtract, pool_size, pool_offset);
    if (try compare_values(rt, .greater, size, left)) {
        try create_pool(rt, state);
        pool_offset = try state_value(rt, state, "poolOffset");
    }
    const alloc_pool = try state_value(rt, state, "allocPool");
    const pool_base = try state_value(rt, state, "poolBase");
    const start = try add_values(rt, pool_base, pool_offset);
    const made = try construct_state(rt, state, "FastBuffer", &.{ alloc_pool, start, size });
    if (advance) {
        try advance_pool(rt, state, size);
    }
    assert(value_module.is_object(made));
    return made;
}

//
// Advances the pool offset by `size` and aligns it, as node's allocation code did
// after handing out a slice of the pool.
//
pub fn advance_pool(rt: *Runtime, state: Value, size: Value) Thrown!void {
    assert(value_module.is_object(state));
    assert(size != value_module.empty_value);
    const pool_offset = try state_value(rt, state, "poolOffset");
    const advanced = try add_values(rt, pool_offset, size);
    set_state_value(rt, state, "poolOffset", advanced);
    try align_pool(rt, state);
    assert(advanced != value_module.empty_value);
}

//
// Returns a buffer of `size` bytes from the pool when the size is below half the pool
// size, an empty buffer for a size of zero or below, and a buffer of its own above
// that, as node's allocate did.
//
pub fn allocate(rt: *Runtime, state: Value, size: Value) Thrown!Value {
    assert(value_module.is_object(state));
    assert(size != value_module.empty_value);
    if (try compare_values(rt, .less_equal, size, number_value(0))) {
        return construct_state(rt, state, "FastBuffer", &.{});
    }
    const half = try pool_half_size(rt, state);
    if (try compare_values(rt, .less, size, half)) {
        return pool_slice(rt, state, size);
    }
    return call_state(rt, state, "createUnsafeBuffer", undefined_value, &.{size});
}

//
// Returns a buffer of `size` bytes whose first byte is at an address that is a
// multiple of `alignment`, from the pool when the alignment is at most the pool
// alignment of 64 and the size below half the pool size, and of its own otherwise, as
// node's allocateAligned did.
//
pub fn allocate_aligned(rt: *Runtime, state: Value, size: Value, alignment: Value) Thrown!Value {
    assert(value_module.is_object(state));
    assert(size != value_module.empty_value);
    if (try compare_values(rt, .less_equal, size, number_value(0))) {
        return construct_state(rt, state, "FastBuffer", &.{});
    }
    const half = try pool_half_size(rt, state);
    var own = try compare_values(rt, .greater, alignment, number_value(64));
    if (!own) {
        own = try compare_values(rt, .greater_equal, size, half);
    }
    if (own) {
        const arguments = [_]Value{ size, alignment };
        return call_state(rt, state, "createUnsafeAlignedBuffer", undefined_value, &arguments);
    }
    var pool_offset = try state_value(rt, state, "poolOffset");
    const raised = try numeric_values(
        rt,
        .subtract,
        try add_values(rt, pool_offset, alignment),
        number_value(1),
    );
    const lowered_alignment = try numeric_values(rt, .subtract, alignment, number_value(1));
    const mask = try operators.bitwise_not(rt, lowered_alignment);
    pool_offset = try numeric_values(rt, .bitwise_and, raised, mask);
    set_state_value(rt, state, "poolOffset", pool_offset);
    return pool_slice(rt, state, size);
}

//
// Returns a buffer holding `text` in the encoding `ops` is for, writing it into the
// pool when it fits there and making a buffer of its own when it does not, as node's
// fromStringFast did. The length is worked out from the string length first and from
// the encoding's byte length only when that could reach half the pool size.
//
pub fn from_string_fast(rt: *Runtime, state: Value, text: Value, ops: EncodingOps) Thrown!Value {
    assert(value_module.is_object(state));
    assert(text != value_module.empty_value);
    const max_length = try pool_half_size(rt, state);
    var length = try property_value(rt, text, "length");
    if (try compare_values(rt, .greater_equal, length, max_length)) {
        return create_from_string(rt, state, text, ops, undefined_value);
    }
    length = try numeric_values(rt, .multiply, length, number_value(4));
    if (try compare_values(rt, .greater_equal, length, max_length)) {
        length = try ops_byte_length(rt, state, ops, text);
    }
    if (try compare_values(rt, .greater_equal, length, max_length)) {
        return create_from_string(rt, state, text, ops, length);
    }
    const pool_size = try state_value(rt, state, "poolSize");
    var pool_offset = try state_value(rt, state, "poolOffset");
    const left = try numeric_values(rt, .subtract, pool_size, pool_offset);
    if (try compare_values(rt, .greater, length, left)) {
        try create_pool(rt, state);
        pool_offset = try state_value(rt, state, "poolOffset");
    }
    const alloc_buffer = try state_value(rt, state, "allocBuffer");
    const actual = try ops_write(rt, state, ops, alloc_buffer, text, pool_offset, length);
    const alloc_pool = try state_value(rt, state, "allocPool");
    const pool_base = try state_value(rt, state, "poolBase");
    const start = try add_values(rt, pool_base, pool_offset);
    const made = try construct_state(rt, state, "FastBuffer", &.{ alloc_pool, start, actual });
    const advanced = try add_values(rt, pool_offset, actual);
    set_state_value(rt, state, "poolOffset", advanced);
    try align_pool(rt, state);
    assert(value_module.is_object(made));
    return made;
}

//
// Returns a buffer of its own holding `text` in the encoding `ops` is for, cut to the
// bytes the write made when it made fewer than `given_length`, which defaults to the
// encoding's byte length of the string, as node's createFromString did. The buffer
// comes from Buffer.allocUnsafeSlow read at call time.
//
pub fn create_from_string(
    rt: *Runtime,
    state: Value,
    text: Value,
    ops: EncodingOps,
    given_length: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(text != value_module.empty_value);
    var length = given_length;
    if (length == undefined_value) {
        length = try ops_byte_length(rt, state, ops, text);
    }
    const buffer = try state_value(rt, state, "Buffer");
    const buf = try node_shared.call_method(rt, buffer, "allocUnsafeSlow", &.{length});
    const actual = try ops_write(rt, state, ops, buf, text, number_value(0), length);
    if (try compare_values(rt, .less, actual, length)) {
        const backing = try property_value(rt, buf, "buffer");
        return construct_state(rt, state, "FastBuffer", &.{ backing, number_value(0), actual });
    }
    assert(value_module.is_object(buf));
    return buf;
}

//
// Returns a buffer holding the string `text` in `encoding`, throwing
// ERR_UNKNOWN_ENCODING for an encoding node does not know, and an empty buffer for an
// empty string, as node's fromString did. A missing or non-string encoding is utf8.
//
pub fn from_string(rt: *Runtime, state: Value, text: Value, encoding: Value) Thrown!Value {
    assert(value_module.is_object(state));
    assert(value_module.is_string(text));
    var ops: EncodingOps = .utf8;
    var known = true;
    if (conversions.to_boolean(encoding)) {
        if (!equals_text(rt, encoding, "utf8")) {
            if (value_module.is_string(encoding)) {
                const found = try get_encoding_ops(rt, state, encoding);
                if (found) |entry| {
                    ops = entry;
                } else {
                    known = false;
                }
            }
        }
    }
    if (!known) {
        return throw_state_error(rt, state, "ERR_UNKNOWN_ENCODING", &.{encoding});
    }
    const length = try property_value(rt, text, "length");
    if (strictly_equal(rt, length, number_value(0))) {
        return construct_state(rt, state, "FastBuffer", &.{});
    }
    return from_string_fast(rt, state, text, ops);
}

//
// Returns a buffer over the ArrayBuffer `obj` from `byte_offset` for `length` bytes,
// throwing ERR_BUFFER_OUT_OF_BOUNDS naming offset or length when either is outside
// the buffer, as node's fromArrayBuffer did.
//
pub fn from_array_buffer(
    rt: *Runtime,
    state: Value,
    obj: Value,
    given_offset: Value,
    given_length: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(obj != value_module.empty_value);
    var byte_offset = given_offset;
    if (byte_offset == undefined_value) {
        byte_offset = number_value(0);
    } else {
        const converted = try conversions.to_number(rt, byte_offset);
        byte_offset = number_value(converted);
        if (std.math.isNan(converted)) {
            byte_offset = number_value(0);
        }
    }
    const obj_length = try property_value(rt, obj, "byteLength");
    const max_length = try numeric_values(rt, .subtract, obj_length, byte_offset);
    if (try compare_values(rt, .less, max_length, number_value(0))) {
        const name = node_shared.text_value(rt, "offset");
        return throw_state_error(rt, state, "ERR_BUFFER_OUT_OF_BOUNDS", &.{name});
    }
    var length = given_length;
    if (length != undefined_value) {
        const converted = try conversions.to_number(rt, length);
        length = number_value(converted);
        if (try compare_values(rt, .greater, length, number_value(0))) {
            if (try compare_values(rt, .greater, length, max_length)) {
                const name = node_shared.text_value(rt, "length");
                return throw_state_error(rt, state, "ERR_BUFFER_OUT_OF_BOUNDS", &.{name});
            }
        } else {
            length = number_value(0);
        }
    }
    return construct_state(rt, state, "FastBuffer", &.{ obj, byte_offset, length });
}

//
// Returns a buffer holding the elements of the array-like `obj`, from the pool when
// its length is below half the pool size and of its own otherwise, and an empty
// buffer for a length of zero or below, as node's fromArrayLike did.
//
pub fn from_array_like(rt: *Runtime, state: Value, obj: Value) Thrown!Value {
    assert(value_module.is_object(state));
    assert(obj != value_module.empty_value);
    const length = try property_value(rt, obj, "length");
    if (try compare_values(rt, .less_equal, length, number_value(0))) {
        return construct_state(rt, state, "FastBuffer", &.{});
    }
    const half = try pool_half_size(rt, state);
    if (try compare_values(rt, .less, length, half)) {
        const made = try make_pool_slice(rt, state, length, false);
        const set = try state_value(rt, state, "TypedArrayPrototypeSet");
        _ = try function.call(rt, set, undefined_value, &.{ made, obj, number_value(0) });
        try advance_pool(rt, state, length);
        return made;
    }
    return construct_state(rt, state, "FastBuffer", &.{obj});
}

//
// Returns a buffer holding `obj` when it is array-like or the { type: 'Buffer', data }
// form Buffer's toJSON gives, an empty buffer when its length is not a number, and
// undefined when it is neither, as node's fromObject did.
//
pub fn from_object(rt: *Runtime, state: Value, obj: Value) Thrown!Value {
    assert(value_module.is_object(state));
    assert(obj != value_module.empty_value);
    const length = try property_value(rt, obj, "length");
    var array_like = length != undefined_value;
    if (!array_like) {
        const buffer = try property_value(rt, obj, "buffer");
        const is_any = try call_state(rt, state, "isAnyArrayBuffer", undefined_value, &.{buffer});
        array_like = conversions.to_boolean(is_any);
    }
    if (array_like) {
        const given_length = try property_value(rt, obj, "length");
        if (!value_module.is_number(given_length)) {
            return construct_state(rt, state, "FastBuffer", &.{});
        }
        return from_array_like(rt, state, obj);
    }
    const type_value = try property_value(rt, obj, "type");
    if (equals_text(rt, type_value, "Buffer")) {
        const data = try property_value(rt, obj, "data");
        const is_array = try call_state(rt, state, "ArrayIsArray", undefined_value, &.{data});
        if (conversions.to_boolean(is_array)) {
            return from_array_like(rt, state, data);
        }
    }
    return undefined_value;
}

//
// Buffer(arg, encodingOrOffset, length): throws a TypeError, because node deprecates
// calling Buffer() and new Buffer() (DEP0005) and jsn leaves them out. Buffer stays
// the constructor whose prototype every Buffer has.
//
pub fn buffer_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    assert(value_module.is_object(state));
    assert(argument(call, 0) != value_module.empty_value);
    const message = "Buffer() and new Buffer() are deprecated in node (DEP0005) and jsn " ++
        "leaves them out. Use Buffer.alloc(), Buffer.allocUnsafe() or " ++
        "Buffer.from() instead.";
    return errors.throw_type_error(rt, message);
}

//
// Returns FastBuffer, as the Symbol.species getter on Buffer does, so a Buffer method
// that makes a new buffer through the species makes a FastBuffer.
//
pub fn species_getter_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    assert(value_module.is_object(state));
    assert(call.this != value_module.empty_value);
    const fast_buffer = try state_value(rt, state, "FastBuffer");
    assert(value_module.is_object(fast_buffer));
    return fast_buffer;
}

//
// Buffer.from(value, encodingOrOffset, length): a buffer holding a string in an
// encoding, a copy of an array, a typed array or an array-like object, or a view of
// an ArrayBuffer, as node's Buffer.from makes one.
//
pub fn from_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const value = argument(call, 0);
    const result = try from_value(rt, state, value, argument(call, 1), argument(call, 2));
    assert(value_module.is_object(result));
    return node_shared.finish_construct(made, result);
}

//
// Returns a buffer from `value` for Buffer.from, following node's order: a string, an
// ArrayBuffer, the value of valueOf when it gives a different string or object, an
// array-like object, and a string from Symbol.toPrimitive.
//
pub fn from_value(
    rt: *Runtime,
    state: Value,
    value: Value,
    encoding_or_offset: Value,
    length: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(value != value_module.empty_value);
    if (value_module.is_string(value)) {
        return from_string(rt, state, value, encoding_or_offset);
    }
    if (node_shared.has_object_type(value)) {
        const is_any = try call_state(rt, state, "isAnyArrayBuffer", undefined_value, &.{value});
        if (conversions.to_boolean(is_any)) {
            return from_array_buffer(rt, state, value, encoding_or_offset, length);
        }
        const value_of = try property_value(rt, value, "valueOf");
        if (conversions.to_boolean(value_of)) {
            const converted = try function.call(rt, value_of, value, &.{});
            if (!value_module.is_nullish(converted)) {
                if (!strictly_equal(rt, converted, value)) {
                    var recursed = value_module.is_string(converted);
                    if (!recursed) {
                        recursed = node_shared.has_object_type(converted);
                    }
                    if (recursed) {
                        return from_value(rt, state, converted, encoding_or_offset, length);
                    }
                }
            }
        }
        const made = try from_object(rt, state, value);
        if (conversions.to_boolean(made)) {
            return made;
        }
        const to_primitive_symbol = try state_value(rt, state, "SymbolToPrimitive");
        const method = try property_key_value(rt, value, to_primitive_symbol);
        if (object.is_callable(method)) {
            const hint = node_shared.text_value(rt, "string");
            const primitive = try function.call(rt, method, value, &.{hint});
            if (value_module.is_string(primitive)) {
                return from_string(rt, state, primitive, encoding_or_offset);
            }
        }
    }
    const name = node_shared.text_value(rt, "first argument");
    const expected = [_][]const u8{
        "string", "Buffer", "ArrayBuffer", "Array", "Array-like Object",
    };
    return throw_invalid_arg_type(rt, state, name, &expected, value);
}

//
// Buffer.copyBytesFrom(view, offset, length): a copy of the bytes of a typed array
// from `offset` elements for `length` elements, throwing ERR_INVALID_ARG_TYPE for a
// value that is not a typed array and giving an empty buffer when the range is
// empty, as node's Buffer.copyBytesFrom does.
//
pub fn copy_bytes_from_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const result = try copy_bytes_from_value(
        rt,
        state,
        argument(call, 0),
        argument(call, 1),
        argument(call, 2),
    );
    assert(value_module.is_object(result));
    return node_shared.finish_construct(made, result);
}

//
// Returns a copy of the bytes of `view` for Buffer.copyBytesFrom.
//
pub fn copy_bytes_from_value(
    rt: *Runtime,
    state: Value,
    view: Value,
    offset: Value,
    length: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(view != value_module.empty_value);
    const is_typed = try call_state(rt, state, "isTypedArray", undefined_value, &.{view});
    if (!conversions.to_boolean(is_typed)) {
        const name = node_shared.text_value(rt, "view");
        return throw_invalid_arg_type(rt, state, name, &.{"TypedArray"}, view);
    }
    const get_length = try state_value(rt, state, "TypedArrayPrototypeGetLength");
    const view_length = try function.call(rt, get_length, undefined_value, &.{view});
    if (strictly_equal(rt, view_length, number_value(0))) {
        return construct_state(rt, state, "FastBuffer", &.{});
    }
    var start = number_value(0);
    var end = view_length;
    if (offset != undefined_value) {
        try validate_integer_value(rt, state, offset, "offset", number_value(0), undefined_value);
        if (try compare_values(rt, .greater_equal, offset, view_length)) {
            return construct_state(rt, state, "FastBuffer", &.{});
        }
        start = offset;
    }
    if (length != undefined_value) {
        try validate_integer_value(rt, state, length, "length", number_value(0), undefined_value);
        const wanted_end = try add_values(rt, start, length);
        const math_min = try state_value(rt, state, "MathMin");
        end = try function.call(rt, math_min, undefined_value, &.{ wanted_end, view_length });
    }
    if (try compare_values(rt, .less_equal, end, start)) {
        return construct_state(rt, state, "FastBuffer", &.{});
    }
    const get_byte_length = try state_value(rt, state, "TypedArrayPrototypeGetByteLength");
    const view_byte_length = try function.call(rt, get_byte_length, undefined_value, &.{view});
    const element_size = try numeric_values(rt, .divide, view_byte_length, view_length);
    const get_byte_offset = try state_value(rt, state, "TypedArrayPrototypeGetByteOffset");
    const view_byte_offset = try function.call(rt, get_byte_offset, undefined_value, &.{view});
    const start_bytes = try numeric_values(rt, .multiply, start, element_size);
    const source_offset = try add_values(rt, view_byte_offset, start_bytes);
    const count = try numeric_values(rt, .subtract, end, start);
    const source_length = try numeric_values(rt, .multiply, count, element_size);
    const get_buffer = try state_value(rt, state, "TypedArrayPrototypeGetBuffer");
    const backing = try function.call(rt, get_buffer, undefined_value, &.{view});
    const byte_arguments = [_]Value{ backing, source_offset, source_length };
    const bytes = try construct_state(rt, state, "Uint8Array", &byte_arguments);
    return from_array_like(rt, state, bytes);
}

//
// Checks `value` as an integer named `name` between `min` and `max` by
// validateInteger from node:internal/errors, passing `max` as it was given, as the
// JavaScript module called it with no maximum in places.
//
pub fn validate_integer_value(
    rt: *Runtime,
    state: Value,
    value: Value,
    name: []const u8,
    min: Value,
    max: Value,
) Thrown!void {
    assert(name.len > 0);
    assert(value_module.is_object(state));
    const arguments = [_]Value{ value, node_shared.text_value(rt, name), min, max };
    _ = try call_state(rt, state, "validateInteger", undefined_value, &arguments);
}

//
// Buffer.of(...items): a buffer holding the items as bytes, as %TypedArray%.of does
// without the deprecated Buffer constructor. It is an arrow function, so it has no
// prototype and cannot be constructed.
//
pub fn of_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    assert(value_module.is_object(state));
    const length = number_value(@floatFromInt(call.arguments.len));
    const made = try construct_state(rt, state, "FastBuffer", &.{length});
    for (call.arguments, 0..) |item, position| {
        const index = number_value(@floatFromInt(position));
        try assign_element(rt, made, index, item);
    }
    assert(value_module.is_object(made));
    return made;
}

//
// Buffer.alloc(size, fill, encoding): a new filled buffer of `size` bytes, zero
// filled when no fill is given or the fill is 0, as node's Buffer.alloc makes one.
//
pub fn alloc_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const size = argument(call, 0);
    const fill = argument(call, 1);
    const encoding = argument(call, 2);
    const max_length = try state_value(rt, state, "kMaxLength");
    try validate_number_value(rt, state, size, "size", number_value(0), max_length);
    var result = undefined_value;
    var filled = fill != undefined_value;
    if (filled) {
        filled = !strictly_equal(rt, fill, number_value(0));
    }
    if (filled) {
        filled = try compare_values(rt, .greater, size, number_value(0));
    }
    if (filled) {
        const buf = try call_state(rt, state, "createUnsafeBuffer", undefined_value, &.{size});
        const buf_length = try property_value(rt, buf, "length");
        result = try fill_buffer(rt, state, buf, fill, number_value(0), buf_length, encoding);
    } else {
        result = try construct_state(rt, state, "FastBuffer", &.{size});
    }
    assert(value_module.is_object(result));
    return node_shared.finish_construct(made, result);
}

//
// Checks `value` as a number named `name` between `min` and `max` by validateNumber
// from node:internal/errors, as the JavaScript module checked sizes and
// INSPECT_MAX_BYTES.
//
pub fn validate_number_value(
    rt: *Runtime,
    state: Value,
    value: Value,
    name: []const u8,
    min: Value,
    max: Value,
) Thrown!void {
    assert(name.len > 0);
    assert(value_module.is_object(state));
    const arguments = [_]Value{ value, node_shared.text_value(rt, name), min, max };
    _ = try call_state(rt, state, "validateNumber", undefined_value, &arguments);
}

//
// Buffer.allocUnsafe(size, alignment): a buffer of `size` bytes from the pool, or
// aligned to `alignment` when one is given, as node's Buffer.allocUnsafe makes one.
// The bytes are cleared in jsn, where node's are not.
//
pub fn alloc_unsafe_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const size = argument(call, 0);
    const alignment = argument(call, 1);
    const max = try state_value(rt, state, "kMaxLength");
    try validate_number_value(rt, state, size, "size", number_value(0), max);
    var result = undefined_value;
    if (alignment == undefined_value) {
        result = try allocate(rt, state, size);
    } else {
        try validate_alignment(rt, state, size, alignment);
        result = try allocate_aligned(rt, state, size, alignment);
    }
    assert(value_module.is_object(result));
    return node_shared.finish_construct(made, result);
}

//
// Buffer.allocUnsafeSlow(size, alignment): a buffer of `size` bytes of its own, not
// from the pool, aligned to `alignment` when one is given, as node's
// Buffer.allocUnsafeSlow makes one.
//
pub fn alloc_unsafe_slow_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const size = argument(call, 0);
    const alignment = argument(call, 1);
    const max = try state_value(rt, state, "kMaxLength");
    try validate_number_value(rt, state, size, "size", number_value(0), max);
    var result = undefined_value;
    if (alignment == undefined_value) {
        result = try call_state(rt, state, "createUnsafeBuffer", undefined_value, &.{size});
    } else {
        try validate_alignment(rt, state, size, alignment);
        const arguments = [_]Value{ size, alignment };
        const create_name = "createUnsafeAlignedBuffer";
        result = try call_state(rt, state, create_name, undefined_value, &arguments);
    }
    assert(value_module.is_object(result));
    return node_shared.finish_construct(made, result);
}

//
// Checks `alignment` for a buffer of `size` bytes: an integer from 1 to 2 to the 30
// and a power of two, with room for its padding within the maximum length, throwing
// node's errors when it is not, as node's validateAlignment did.
//
pub fn validate_alignment(rt: *Runtime, state: Value, size: Value, alignment: Value) Thrown!void {
    assert(value_module.is_object(state));
    assert(size != value_module.empty_value);
    const highest = number_value(1073741824);
    try validate_integer_value(rt, state, alignment, "alignment", number_value(1), highest);
    const lowered = try numeric_values(rt, .subtract, alignment, number_value(1));
    const masked = try numeric_values(rt, .bitwise_and, alignment, lowered);
    if (!strictly_equal(rt, masked, number_value(0))) {
        const name = node_shared.text_value(rt, "alignment");
        const reason = node_shared.text_value(rt, "must be a power of two");
        return throw_state_error(rt, state, "ERR_INVALID_ARG_VALUE", &.{ name, alignment, reason });
    }
    const padding = try call_state(rt, state, "alignmentPadding", undefined_value, &.{alignment});
    const max_length = try state_value(rt, state, "kMaxLength");
    const limit = try numeric_values(rt, .subtract, max_length, padding);
    if (try compare_values(rt, .greater, size, limit)) {
        const range = try join_text(rt, &.{
            node_shared.text_value(rt, "<= "),
            try to_text(rt, limit),
        });
        const name = node_shared.text_value(rt, "size");
        return throw_state_error(rt, state, "ERR_OUT_OF_RANGE", &.{ name, range, size });
    }
    assert(padding != value_module.empty_value);
}

//
// Buffer.isBuffer(b): whether `b` is a Buffer, as `b instanceof Buffer` gives it.
//
pub fn is_buffer_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const result = try is_buffer_value(rt, state, argument(call, 0));
    assert(value_module.is_object(state));
    return node_shared.finish_construct(made, value_module.from_boolean(result));
}

//
// Buffer.compare(buf1, buf2): -1, 0 or 1 as the bytes of `buf1` sort before, the same
// as or after the bytes of `buf2`, throwing ERR_INVALID_ARG_TYPE for a value that is
// not a Buffer or Uint8Array.
//
pub fn compare_static_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const first = argument(call, 0);
    const second = argument(call, 1);
    if (!try is_uint8_array_value(rt, state, first)) {
        const name = node_shared.text_value(rt, "buf1");
        return throw_invalid_arg_type(rt, state, name, &.{ "Buffer", "Uint8Array" }, first);
    }
    if (!try is_uint8_array_value(rt, state, second)) {
        const name = node_shared.text_value(rt, "buf2");
        return throw_invalid_arg_type(rt, state, name, &.{ "Buffer", "Uint8Array" }, second);
    }
    var result = number_value(0);
    if (!strictly_equal(rt, first, second)) {
        result = try call_state(rt, state, "bindingCompare", undefined_value, &.{ first, second });
    }
    assert(value_module.is_number(result));
    return node_shared.finish_construct(made, result);
}

//
// Buffer.isEncoding(encoding): whether `encoding` is a non-empty string naming an
// encoding node knows, by normalizeEncoding from node:internal/buffer-binding.
//
pub fn is_encoding_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const encoding = argument(call, 0);
    var result = false;
    if (value_module.is_string(encoding)) {
        if (string.length_of(encoding) != 0) {
            const normalize_name = "normalizeEncoding";
            const arguments = [_]Value{encoding};
            const normalized = try call_state(
                rt,
                state,
                normalize_name,
                undefined_value,
                &arguments,
            );
            result = normalized != undefined_value;
        }
    }
    assert(value_module.is_object(state));
    return node_shared.finish_construct(made, value_module.from_boolean(result));
}

//
// Buffer.concat(list, length): one buffer holding the buffers and Uint8Arrays in
// `list` one after another, of `length` bytes when a length is given and of their
// total length when it is not, as node's Buffer.concat makes one.
//
pub fn concat_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const result = try concat_value(rt, state, argument(call, 0), argument(call, 1));
    assert(value_module.is_object(result));
    return node_shared.finish_construct(made, result);
}

//
// Returns one buffer holding the entries of `list` for Buffer.concat.
//
pub fn concat_value(rt: *Runtime, state: Value, list: Value, given_length: Value) Thrown!Value {
    assert(value_module.is_object(state));
    assert(list != value_module.empty_value);
    const validate_name = "validateArray";
    const validate_arguments = [_]Value{ list, node_shared.text_value(rt, "list") };
    _ = try call_state(rt, state, validate_name, undefined_value, &validate_arguments);
    const list_length = try property_value(rt, list, "length");
    if (strictly_equal(rt, list_length, number_value(0))) {
        return construct_state(rt, state, "FastBuffer", &.{});
    }
    var length = given_length;
    if (length == undefined_value) {
        length = number_value(0);
        var index: f64 = 0;
        while (try list_has_index(rt, list, index)) : (index += 1) {
            const item = try element_value(rt, list, number_value(index));
            if (!try is_uint8_array_value(rt, state, item)) {
                const name = try list_entry_name(rt, index);
                return throw_invalid_arg_type(rt, state, name, &.{ "Buffer", "Uint8Array" }, item);
            }
            const get_byte_length = try state_value(rt, state, "TypedArrayPrototypeGetByteLength");
            const item_length = try function.call(rt, get_byte_length, undefined_value, &.{item});
            length = try add_values(rt, length, item_length);
        }
    } else {
        try validate_offset(rt, state, length, "length", undefined_value);
        var index: f64 = 0;
        while (try list_has_index(rt, list, index)) : (index += 1) {
            const item = try element_value(rt, list, number_value(index));
            if (!try is_uint8_array_value(rt, state, item)) {
                const name = try list_entry_name(rt, index);
                return throw_invalid_arg_type(rt, state, name, &.{ "Buffer", "Uint8Array" }, item);
            }
        }
    }
    const buf = try allocate(rt, state, length);
    var position = number_value(0);
    var index: f64 = 0;
    while (try list_has_index(rt, list, index)) : (index += 1) {
        const item = try element_value(rt, list, number_value(index));
        const get_byte_length = try state_value(rt, state, "TypedArrayPrototypeGetByteLength");
        const item_length = try function.call(rt, get_byte_length, undefined_value, &.{item});
        const end = try add_values(rt, position, item_length);
        if (try compare_values(rt, .greater, end, length)) {
            const remaining = try numeric_values(rt, .subtract, length, position);
            const subarray = try state_value(rt, state, "TypedArrayPrototypeSubarray");
            const arguments = [_]Value{ item, number_value(0), remaining };
            const part = try function.call(rt, subarray, undefined_value, &arguments);
            const set = try state_value(rt, state, "TypedArrayPrototypeSet");
            _ = try function.call(rt, set, undefined_value, &.{ buf, part, position });
            position = length;
            break;
        }
        const set = try state_value(rt, state, "TypedArrayPrototypeSet");
        _ = try function.call(rt, set, undefined_value, &.{ buf, item, position });
        position = end;
        if (strictly_equal(rt, position, length)) {
            break;
        }
    }
    if (try compare_values(rt, .less, position, length)) {
        const fill = try state_value(rt, state, "TypedArrayPrototypeFill");
        const arguments = [_]Value{ buf, number_value(0), position, length };
        _ = try function.call(rt, fill, undefined_value, &arguments);
    }
    assert(value_module.is_object(buf));
    return buf;
}

//
// Returns whether `index` is below the length of `list`, reading the length each
// time as the for loop in node's Buffer.concat read it.
//
pub fn list_has_index(rt: *Runtime, list: Value, index: f64) Thrown!bool {
    assert(index >= 0);
    assert(list != value_module.empty_value);
    const length = try property_value(rt, list, "length");
    return compare_values(rt, .less, number_value(index), length);
}

//
// Returns the name Buffer.concat gives entry `index` of its list in an error, which
// is the list name with the index in brackets after it.
//
pub fn list_entry_name(rt: *Runtime, index: f64) Thrown!Value {
    assert(index >= 0);
    const name = try join_text(rt, &.{
        node_shared.text_value(rt, "list["),
        try to_text(rt, number_value(index)),
        node_shared.text_value(rt, "]"),
    });
    assert(value_module.is_string(name));
    return name;
}

//
// Buffer.byteLength(string, encoding): how many bytes `string` takes in `encoding`,
// or the byte length of a buffer, typed array or ArrayBuffer, as node's
// Buffer.byteLength gives it. An unknown encoding counts as utf8 here.
//
pub fn byte_length_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const text = argument(call, 0);
    const encoding = argument(call, 1);
    var result = undefined_value;
    if (!value_module.is_string(text)) {
        var view = try call_state(rt, state, "isArrayBufferView", undefined_value, &.{text});
        var known = conversions.to_boolean(view);
        if (!known) {
            view = try call_state(rt, state, "isAnyArrayBuffer", undefined_value, &.{text});
            known = conversions.to_boolean(view);
        }
        if (known) {
            result = try property_value(rt, text, "byteLength");
        } else {
            const name = node_shared.text_value(rt, "string");
            const expected = [_][]const u8{ "string", "Buffer", "ArrayBuffer" };
            return throw_invalid_arg_type(rt, state, name, &expected, text);
        }
    } else {
        result = try byte_length_of_string(rt, state, text, encoding);
    }
    assert(result != value_module.empty_value);
    return node_shared.finish_construct(made, result);
}

//
// Returns how many bytes the string `text` takes in `encoding` for Buffer.byteLength.
//
pub fn byte_length_of_string(
    rt: *Runtime,
    state: Value,
    text: Value,
    encoding: Value,
) Thrown!Value {
    assert(value_module.is_string(text));
    assert(value_module.is_object(state));
    const length = try property_value(rt, text, "length");
    if (strictly_equal(rt, length, number_value(0))) {
        return number_value(0);
    }
    var utf8 = !conversions.to_boolean(encoding);
    if (!utf8) {
        utf8 = equals_text(rt, encoding, "utf8");
    }
    if (utf8) {
        return byte_length_utf8_value(rt, state, text);
    }
    if (equals_text(rt, encoding, "ascii")) {
        return length;
    }
    const found = try get_encoding_ops(rt, state, encoding);
    if (found) |ops| {
        return ops_byte_length(rt, state, ops, text);
    }
    return byte_length_utf8_value(rt, state, text);
}

//
// Buffer.stringLength(input, encoding): how many characters `input` makes in
// `encoding`, which defaults to utf8, throwing ERR_INVALID_ARG_TYPE for a value that
// is not a buffer, typed array or ArrayBuffer and ERR_UNKNOWN_ENCODING for an
// encoding node does not know, as node's Buffer.stringLength gives it.
//
pub fn string_length_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const input = argument(call, 0);
    var encoding = argument(call, 1);
    if (encoding == undefined_value) {
        encoding = node_shared.text_value(rt, "utf8");
    }
    var known = try call_state(rt, state, "isTypedArray", undefined_value, &.{input});
    var accepted = conversions.to_boolean(known);
    if (!accepted) {
        known = try call_state(rt, state, "isAnyArrayBuffer", undefined_value, &.{input});
        accepted = conversions.to_boolean(known);
    }
    if (!accepted) {
        const name = node_shared.text_value(rt, "input");
        const expected = [_][]const u8{ "ArrayBuffer", "Buffer", "TypedArray" };
        return throw_invalid_arg_type(rt, state, name, &expected, input);
    }
    const validate_name = "validateString";
    const validate_arguments = [_]Value{ encoding, node_shared.text_value(rt, "encoding") };
    _ = try call_state(rt, state, validate_name, undefined_value, &validate_arguments);
    const found = try get_encoding_ops(rt, state, encoding);
    if (found == null) {
        return throw_state_error(rt, state, "ERR_UNKNOWN_ENCODING", &.{encoding});
    }
    const ops = found.?;
    const length = try property_value(rt, input, "byteLength");
    const encoding_value = try ops_encoding_value(rt, state, ops);
    const result = try string_length_for_encoding(rt, state, input, length, encoding_value);
    assert(result != value_module.empty_value);
    return node_shared.finish_construct(made, result);
}

//
// Returns how many characters an input of `length` bytes makes in the encoding
// `encoding_value` names, by the switch on the encoding number node's
// Buffer.stringLength had, reading encodingsMap at call time for each case.
//
pub fn string_length_for_encoding(
    rt: *Runtime,
    state: Value,
    input: Value,
    length: Value,
    encoding_value: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(length != value_module.empty_value);
    const encodings_map = try state_value(rt, state, "encodingsMap");
    const utf8 = try property_value(rt, encodings_map, "utf8");
    if (strictly_equal(rt, encoding_value, utf8)) {
        if (strictly_equal(rt, length, number_value(0))) {
            return number_value(0);
        }
        const name = "bindingStringLengthUtf8";
        return call_state(rt, state, name, undefined_value, &.{input});
    }
    const utf16le = try property_value(rt, encodings_map, "utf16le");
    if (strictly_equal(rt, encoding_value, utf16le)) {
        const half = try numeric_values(rt, .divide, length, number_value(2));
        return call_state(rt, state, "MathFloor", undefined_value, &.{half});
    }
    const hex = try property_value(rt, encodings_map, "hex");
    if (strictly_equal(rt, encoding_value, hex)) {
        return numeric_values(rt, .multiply, length, number_value(2));
    }
    const base64 = try property_value(rt, encodings_map, "base64");
    if (strictly_equal(rt, encoding_value, base64)) {
        const third = try numeric_values(rt, .divide, length, number_value(3));
        const groups = try call_state(rt, state, "MathCeil", undefined_value, &.{third});
        return numeric_values(rt, .multiply, groups, number_value(4));
    }
    const base64url = try property_value(rt, encodings_map, "base64url");
    if (strictly_equal(rt, encoding_value, base64url)) {
        const scaled = try numeric_values(rt, .multiply, length, number_value(4));
        const third = try numeric_values(rt, .divide, scaled, number_value(3));
        return call_state(rt, state, "MathCeil", undefined_value, &.{third});
    }
    assert(length != value_module.empty_value);
    return length;
}

//
// Returns the ArrayBuffer behind this buffer, or undefined when this is not a Buffer,
// as the parent getter on Buffer.prototype does.
//
pub fn parent_getter_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    assert(value_module.is_object(state));
    assert(call.this != value_module.empty_value);
    if (!try is_buffer_value(rt, state, call.this)) {
        return undefined_value;
    }
    const parent = try property_value(rt, call.this, "buffer");
    assert(parent != value_module.empty_value);
    return parent;
}

//
// Returns the byte offset of this buffer in its ArrayBuffer, or undefined when this
// is not a Buffer, as the offset getter on Buffer.prototype does.
//
pub fn offset_getter_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    assert(value_module.is_object(state));
    assert(call.this != value_module.empty_value);
    if (!try is_buffer_value(rt, state, call.this)) {
        return undefined_value;
    }
    const offset = try property_value(rt, call.this, "byteOffset");
    assert(offset != value_module.empty_value);
    return offset;
}

//
// Returns the NumberIsInteger primordial's answer for `value` as a value, as node's
// code asked it.
//
pub fn is_integer_value(rt: *Runtime, state: Value, value: Value) Thrown!Value {
    assert(value_module.is_object(state));
    assert(value != value_module.empty_value);
    const result = try call_state(rt, state, "NumberIsInteger", undefined_value, &.{value});
    assert(result != value_module.empty_value);
    return result;
}

//
// Returns the ArrayBufferIsView primordial's answer for `value` as a value, as node's
// code asked it.
//
pub fn is_view_value(rt: *Runtime, state: Value, value: Value) Thrown!Value {
    assert(value_module.is_object(state));
    assert(value != value_module.empty_value);
    const result = try call_state(rt, state, "ArrayBufferIsView", undefined_value, &.{value});
    assert(result != value_module.empty_value);
    return result;
}

//
// Throws ERR_OUT_OF_RANGE naming `name`, the `range` it had to be in and `value`, as
// node's code threw it, and never returns.
//
pub fn throw_out_of_range(
    rt: *Runtime,
    state: Value,
    name: Value,
    range: Value,
    value: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(name != value_module.empty_value);
    return throw_state_error(rt, state, "ERR_OUT_OF_RANGE", &.{ name, range, value });
}

//
// Returns `value` as an integer when it converts to a finite number inside the safe
// integer range, and `default_value` when it does not, as node's toInteger did with
// the Number and Math primordials.
//
pub fn to_integer(rt: *Runtime, state: Value, value: Value, default_value: Value) Thrown!Value {
    assert(value_module.is_object(state));
    assert(value != value_module.empty_value);
    const converted = try conversions.to_number(rt, value);
    const number = number_value(converted);
    const is_nan = try call_state(rt, state, "NumberIsNaN", undefined_value, &.{number});
    if (!conversions.to_boolean(is_nan)) {
        const lowest = try state_value(rt, state, "NumberMIN_SAFE_INTEGER");
        const highest = try state_value(rt, state, "NumberMAX_SAFE_INTEGER");
        var inside = try compare_values(rt, .greater_equal, number, lowest);
        if (inside) {
            inside = try compare_values(rt, .less_equal, number, highest);
        }
        if (inside) {
            const is_integer = try is_integer_value(rt, state, number);
            if (conversions.to_boolean(is_integer)) {
                return number;
            }
            return call_state(rt, state, "MathFloor", undefined_value, &.{number});
        }
    }
    assert(default_value != value_module.empty_value);
    return default_value;
}

//
// copyImpl(source, target, targetStart, sourceStart, sourceEnd) of lib/buffer.js:
// checks both are views and the offsets are in range with node's errors, then copies
// with _copyActual and returns how many bytes it copied. sourceStart is checked against
// source.byteLength here, before anything is copied.
//
pub fn copy_impl(
    rt: *Runtime,
    state: Value,
    source: Value,
    target: Value,
    given_target_start: Value,
    given_source_start: Value,
    given_source_end: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(source != value_module.empty_value);
    const source_is_view = try is_view_value(rt, state, source);
    if (!conversions.to_boolean(source_is_view)) {
        const name = node_shared.text_value(rt, "source");
        return throw_invalid_arg_type(rt, state, name, &.{ "Buffer", "Uint8Array" }, source);
    }
    const target_is_view = try is_view_value(rt, state, target);
    if (!conversions.to_boolean(target_is_view)) {
        const name = node_shared.text_value(rt, "target");
        return throw_invalid_arg_type(rt, state, name, &.{ "Buffer", "Uint8Array" }, target);
    }
    var target_start = given_target_start;
    if (target_start == undefined_value) {
        target_start = number_value(0);
    } else {
        const is_integer = try is_integer_value(rt, state, target_start);
        if (!conversions.to_boolean(is_integer)) {
            target_start = try to_integer(rt, state, target_start, number_value(0));
        }
        if (try compare_values(rt, .less, target_start, number_value(0))) {
            const name = node_shared.text_value(rt, "targetStart");
            const range = node_shared.text_value(rt, ">= 0");
            return throw_out_of_range(rt, state, name, range, target_start);
        }
    }
    var source_start = given_source_start;
    if (source_start == undefined_value) {
        source_start = number_value(0);
    } else {
        const is_integer = try is_integer_value(rt, state, source_start);
        if (!conversions.to_boolean(is_integer)) {
            source_start = try to_integer(rt, state, source_start, number_value(0));
        }
        var outside = try compare_values(rt, .less, source_start, number_value(0));
        if (!outside) {
            outside = try compare_values(rt, .greater, source_start, try property_value(rt, source, "byteLength"));
        }
        if (outside) {
            const name = node_shared.text_value(rt, "sourceStart");
            const range = try join_text(rt, &.{
                node_shared.text_value(rt, ">= 0 && <= "),
                try to_text(rt, try property_value(rt, source, "byteLength")),
            });
            return throw_out_of_range(rt, state, name, range, source_start);
        }
    }
    var source_end = given_source_end;
    if (source_end == undefined_value) {
        source_end = try property_value(rt, source, "byteLength");
    } else {
        const is_integer = try is_integer_value(rt, state, source_end);
        if (!conversions.to_boolean(is_integer)) {
            source_end = try to_integer(rt, state, source_end, number_value(0));
        }
        if (try compare_values(rt, .less, source_end, number_value(0))) {
            const name = node_shared.text_value(rt, "sourceEnd");
            const range = node_shared.text_value(rt, ">= 0");
            return throw_out_of_range(rt, state, name, range, source_end);
        }
    }
    var empty = try compare_values(rt, .greater_equal, target_start, try property_value(rt, target, "byteLength"));
    if (!empty) {
        empty = try compare_values(rt, .greater_equal, source_start, source_end);
    }
    if (empty) {
        return number_value(0);
    }
    return copy_actual(rt, state, source, target, target_start, source_start, source_end);
}

//
// _copyActual(source, target, targetStart, sourceStart, sourceEnd) of lib/buffer.js:
// shortens the range to what fits in the target and what the source holds from
// sourceStart, gives 0 when that leaves nothing, and otherwise copies with the
// binding's _copy, which gives how many bytes it copied: nb, or 0 when the target's
// buffer is detached.
//
pub fn copy_actual(
    rt: *Runtime,
    state: Value,
    source: Value,
    target: Value,
    target_start: Value,
    source_start: Value,
    given_source_end: Value,
) Thrown!Value {
    var source_end = given_source_end;
    const wanted = try numeric_values(rt, .subtract, source_end, source_start);
    const room = try numeric_values(rt, .subtract, try property_value(rt, target, "byteLength"), target_start);
    if (try compare_values(rt, .greater, wanted, room)) {
        const end = try add_values(rt, source_start, try property_value(rt, target, "byteLength"));
        source_end = try numeric_values(rt, .subtract, end, target_start);
    }
    var nb = try numeric_values(rt, .subtract, source_end, source_start);
    const source_length = try numeric_values(rt, .subtract, try property_value(rt, source, "byteLength"), source_start);
    if (try compare_values(rt, .greater, nb, source_length)) {
        nb = source_length;
    }
    if (try compare_values(rt, .less_equal, nb, number_value(0))) {
        return number_value(0);
    }
    const arguments = [_]Value{ source, target, target_start, source_start, nb };
    const result = try call_state(rt, state, "bindingCopy", undefined_value, &arguments);
    assert(result != value_module.empty_value);
    return result;
}

//
// Buffer.prototype.copy(target, targetStart, sourceStart, sourceEnd): copies bytes of
// this buffer into `target` and returns how many it copied.
//
pub fn copy_prototype_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const result = try copy_impl(
        rt,
        state,
        call.this,
        argument(call, 0),
        argument(call, 1),
        argument(call, 2),
        argument(call, 3),
    );
    assert(result != value_module.empty_value);
    return node_shared.finish_construct(made, result);
}

//
// Buffer.prototype.toString(encoding, start, end): the string of the bytes from
// `start` to `end` in `encoding`, utf8 when no encoding is given, throwing
// ERR_UNKNOWN_ENCODING for an encoding node does not know, as node's
// Buffer.prototype.toString gives it. With no arguments the whole buffer is utf8.
//
pub fn to_string_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    var result = undefined_value;
    if (call.arguments.len == 0) {
        const length = try property_value(rt, call.this, "length");
        const arguments = [_]Value{ call.this, number_value(0), length };
        result = try call_state(rt, state, "utf8Slice", undefined_value, &arguments);
        return node_shared.finish_construct(made, result);
    }
    const get_length = try state_value(rt, state, "TypedArrayPrototypeGetLength");
    const buffer_length = try function.call(rt, get_length, undefined_value, &.{call.this});
    var start = argument(call, 1);
    var end = argument(call, 2);
    if (start == undefined_value) {
        start = number_value(0);
    } else if (try compare_values(rt, .less, start, number_value(0))) {
        start = number_value(0);
    } else {
        start = try clamp_index(rt, state, start, buffer_length);
    }
    if (end == undefined_value) {
        end = buffer_length;
    } else if (try compare_values(rt, .less, end, number_value(0))) {
        end = number_value(0);
    } else {
        end = try clamp_index(rt, state, end, buffer_length);
    }
    if (try compare_values(rt, .less_equal, end, start)) {
        return node_shared.finish_construct(made, node_shared.text_value(rt, ""));
    }
    const encoding = argument(call, 0);
    if (encoding == undefined_value) {
        const arguments = [_]Value{ call.this, start, end };
        result = try call_state(rt, state, "utf8Slice", undefined_value, &arguments);
        return node_shared.finish_construct(made, result);
    }
    const found = try get_encoding_ops(rt, state, encoding);
    if (found == null) {
        return throw_state_error(rt, state, "ERR_UNKNOWN_ENCODING", &.{encoding});
    }
    result = try ops_slice(rt, state, found.?, call.this, start, end);
    assert(value_module.is_string(result));
    return node_shared.finish_construct(made, result);
}

//
// Returns `index` truncated and held to `length`, as Buffer.prototype.toString held
// its start and end to the buffer length with MathTrunc and MathMin.
//
pub fn clamp_index(rt: *Runtime, state: Value, index: Value, length: Value) Thrown!Value {
    assert(value_module.is_object(state));
    assert(index != value_module.empty_value);
    const truncated = try call_state(rt, state, "MathTrunc", undefined_value, &.{index});
    const math_min = try state_value(rt, state, "MathMin");
    const result = try function.call(rt, math_min, undefined_value, &.{ truncated, length });
    assert(result != value_module.empty_value);
    return result;
}

//
// Buffer.prototype.equals(otherBuffer): whether this buffer and `otherBuffer` hold
// the same bytes, throwing ERR_INVALID_ARG_TYPE for a value that is not a Buffer or
// Uint8Array.
//
pub fn equals_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const other = argument(call, 0);
    if (!try is_uint8_array_value(rt, state, other)) {
        const name = node_shared.text_value(rt, "otherBuffer");
        return throw_invalid_arg_type(rt, state, name, &.{ "Buffer", "Uint8Array" }, other);
    }
    var result = false;
    if (strictly_equal(rt, call.this, other)) {
        result = true;
    } else {
        const get_byte_length = try state_value(rt, state, "TypedArrayPrototypeGetByteLength");
        const own_length = try function.call(rt, get_byte_length, undefined_value, &.{call.this});
        const other_length = try function.call(rt, get_byte_length, undefined_value, &.{other});
        if (strictly_equal(rt, own_length, other_length)) {
            if (strictly_equal(rt, own_length, number_value(0))) {
                result = true;
            } else {
                const compared = try call_state(
                    rt,
                    state,
                    "bindingCompare",
                    undefined_value,
                    &.{ call.this, other },
                );
                result = strictly_equal(rt, compared, number_value(0));
            }
        }
    }
    assert(value_module.is_object(state));
    return node_shared.finish_construct(made, value_module.from_boolean(result));
}

//
// Buffer.prototype.inspect(depth, ctx): the string node's util.inspect shows for a
// buffer, the first INSPECT_MAX_BYTES bytes in hex pairs inside angle brackets with
// the constructor name, the count of bytes left out, and any properties of its own
// that are not indexes when a context is given.
//
pub fn inspect_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const result = try inspect_buffer(rt, state, call.this, argument(call, 1));
    assert(value_module.is_string(result));
    return node_shared.finish_construct(made, result);
}

//
// Returns the inspect string of `buf` in the context `ctx` for
// Buffer.prototype.inspect.
//
pub fn inspect_buffer(rt: *Runtime, state: Value, buf: Value, ctx: Value) Thrown!Value {
    assert(value_module.is_object(state));
    assert(buf != value_module.empty_value);
    const max = try state_value(rt, state, "INSPECT_MAX_BYTES");
    const math_min = try state_value(rt, state, "MathMin");
    const length = try property_value(rt, buf, "length");
    const actual_max = try function.call(rt, math_min, undefined_value, &.{ max, length });
    const length_again = try property_value(rt, buf, "length");
    const remaining = try numeric_values(rt, .subtract, length_again, max);
    const hex_arguments = [_]Value{ buf, number_value(0), actual_max };
    const hex = try call_state(rt, state, "hexSlice", undefined_value, &hex_arguments);
    var text = try spaced_hex(rt, state, hex);
    if (try compare_values(rt, .greater, remaining, number_value(0))) {
        var suffix = try join_text(rt, &.{
            node_shared.text_value(rt, " ... "),
            try to_text(rt, remaining),
            node_shared.text_value(rt, " more byte"),
        });
        if (try compare_values(rt, .greater, remaining, number_value(1))) {
            suffix = try join_text(rt, &.{ suffix, node_shared.text_value(rt, "s") });
        }
        text = try join_text(rt, &.{ text, suffix });
    }
    if (conversions.to_boolean(ctx)) {
        text = try inspect_extras(rt, state, buf, ctx, text);
    }
    const constructor_name = try inspect_constructor_name(rt, state, buf);
    const result = try join_text(rt, &.{
        node_shared.text_value(rt, "<"),
        try to_text(rt, constructor_name),
        node_shared.text_value(rt, " "),
        text,
        node_shared.text_value(rt, ">"),
    });
    assert(value_module.is_string(result));
    return result;
}

//
// Returns the hex string `hex` with a space after each pair of digits and the ends
// trimmed, as node's inspect made it with a replace and a trim by the
// StringPrototypeTrim primordial.
//
pub fn spaced_hex(rt: *Runtime, state: Value, hex: Value) Thrown!Value {
    assert(value_module.is_object(state));
    assert(value_module.is_string(hex));
    var spaced = node_shared.text_value(rt, "");
    const length = string.length_of(hex);
    var index: usize = 0;
    while (index < length) : (index += 2) {
        const pair = string_slice_value(rt, hex, index, @min(index + 2, length));
        spaced = try join_text(rt, &.{ spaced, pair, node_shared.text_value(rt, " ") });
    }
    const trimmed = try call_state(rt, state, "StringPrototypeTrim", undefined_value, &.{spaced});
    assert(value_module.is_string(trimmed));
    return trimmed;
}

//
// Returns the part of the string `text` from code unit `start` to code unit `end`,
// as a string value.
//
pub fn string_slice_value(rt: *Runtime, text: Value, start: usize, end: usize) Value {
    assert(value_module.is_string(text));
    assert(start <= end);
    const result = string.substring(rt, text, @intCast(start), @intCast(end));
    assert(value_module.is_string(result));
    return result;
}

//
// Returns the inspect text of `buf` with its own non-index properties added from the
// context `ctx`, as node's inspect did: each such property is copied to a plain
// object with no prototype and inspected with the context's options, and the inside
// of that inspect string is added after a comma when the buffer has bytes.
//
pub fn inspect_extras(
    rt: *Runtime,
    state: Value,
    buf: Value,
    ctx: Value,
    given_text: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(buf != value_module.empty_value);
    var text = given_text;
    const show_hidden = try property_value(rt, ctx, "showHidden");
    var filter = try state_value(rt, state, "ONLY_ENUMERABLE");
    if (conversions.to_boolean(show_hidden)) {
        filter = try state_value(rt, state, "ALL_PROPERTIES");
    }
    const obj = object.create_object(rt, value_module.null_value);
    const held = object.create_object(rt, value_module.null_value);
    node_shared.define_data(rt, held, "buffer", buf, attribute.default_data);
    node_shared.define_data(rt, held, "obj", obj, attribute.default_data);
    const no_extras = value_module.from_boolean(false);
    node_shared.define_data(rt, held, "extras", no_extras, attribute.default_data);
    const callback = make_closure(rt, inspect_extra_body, "", 1, held);
    const keys_arguments = [_]Value{ buf, filter };
    const keys_name = "getOwnNonIndexProperties";
    const keys = try call_state(rt, state, keys_name, undefined_value, &keys_arguments);
    const for_each = try state_value(rt, state, "ArrayPrototypeForEach");
    _ = try function.call(rt, for_each, undefined_value, &.{ keys, callback });
    const extras = try property_value(rt, held, "extras");
    if (conversions.to_boolean(extras)) {
        const length = try property_value(rt, buf, "length");
        if (!strictly_equal(rt, length, number_value(0))) {
            text = try join_text(rt, &.{ text, node_shared.text_value(rt, ", ") });
        }
        const options = try spread_options(rt, ctx);
        const inspect_arguments = [_]Value{ obj, options };
        const inspected = try call_state(
            rt,
            state,
            "utilInspect",
            undefined_value,
            &inspect_arguments,
        );
        const slice_arguments = [_]Value{ inspected, number_value(27), number_value(-2) };
        const slice_name = "StringPrototypeSlice";
        const inside = try call_state(rt, state, slice_name, undefined_value, &slice_arguments);
        text = try join_text(rt, &.{ text, inside });
    }
    assert(value_module.is_string(text));
    return text;
}

//
// Copies one own non-index property of the buffer being inspected onto the plain
// object the inspect text is made from, and marks that there was one, as the callback
// node's inspect gave ArrayPrototypeForEach did.
//
pub fn inspect_extra_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = node_shared.state_of(call);
    assert(value_module.is_object(held));
    const key = argument(call, 0);
    assert(key != value_module.empty_value);
    const buf = try property_value(rt, held, "buffer");
    const obj = try property_value(rt, held, "obj");
    try assign_value(rt, held, define.key_of(rt, "extras"), value_module.from_boolean(true));
    const value = try property_key_value(rt, buf, key);
    try assign_value(rt, obj, key, value);
    return undefined_value;
}

//
// Returns a plain object holding the own enumerable properties of `ctx` with
// breakLength Infinity and compact true set after them, as node's inspect spread the
// context into the options it gave util.inspect.
//
pub fn spread_options(rt: *Runtime, ctx: Value) Thrown!Value {
    assert(ctx != value_module.empty_value);
    const options = object.create_plain_object(rt);
    const key_list = try object.own_property_keys(rt, ctx);
    for (object.keys_of(key_list)) |key| {
        var descriptor: object.PropertyDescriptor = .{};
        const found = try object.get_own_property(rt, ctx, key, &descriptor);
        if (found) {
            if (descriptor.fields & object.descriptor_field.enumerable != 0) {
                const value = try property_key_value(rt, ctx, key);
                try assign_value(rt, options, key, value);
            }
        }
    }
    try assign_named(rt, options, "breakLength", number_value(std.math.inf(f64)));
    try assign_named(rt, options, "compact", value_module.from_boolean(true));
    assert(value_module.is_object(options));
    return options;
}

//
// Returns the name node's inspect puts in front of a buffer's bytes: the name of its
// constructor when that is a function with a name of its own, and Buffer otherwise,
// with any error reading it caught as node's code caught it.
//
pub fn inspect_constructor_name(rt: *Runtime, state: Value, buf: Value) Thrown!Value {
    assert(value_module.is_object(state));
    assert(buf != value_module.empty_value);
    var name = node_shared.text_value(rt, "Buffer");
    const found = read_constructor_name(rt, state, buf) catch {
        rt.pending_exception = undefined_value;
        return name;
    };
    if (found != undefined_value) {
        name = found;
    }
    assert(name != value_module.empty_value);
    return name;
}

//
// Returns the name of the constructor of `buf` when it is a function with a name of
// its own, and undefined when it is not, for node's inspect.
//
pub fn read_constructor_name(rt: *Runtime, state: Value, buf: Value) Thrown!Value {
    assert(value_module.is_object(state));
    assert(buf != value_module.empty_value);
    const constructor = try property_value(rt, buf, "constructor");
    if (object.is_callable(constructor)) {
        const has_own = try state_value(rt, state, "ObjectPrototypeHasOwnProperty");
        const name_key = node_shared.text_value(rt, "name");
        const own = try function.call(rt, has_own, undefined_value, &.{ constructor, name_key });
        if (conversions.to_boolean(own)) {
            return property_value(rt, constructor, "name");
        }
    }
    return undefined_value;
}

//
// Buffer.prototype.compare(target, targetStart, targetEnd, sourceStart, sourceEnd):
// -1, 0 or 1 as the bytes of this buffer in the source range sort before, the same
// as or after the bytes of `target` in the target range, throwing
// ERR_INVALID_ARG_TYPE for a target that is not a Buffer or Uint8Array.
//
pub fn compare_prototype_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const target = argument(call, 0);
    if (!try is_uint8_array_value(rt, state, target)) {
        const name = node_shared.text_value(rt, "target");
        return throw_invalid_arg_type(rt, state, name, &.{ "Buffer", "Uint8Array" }, target);
    }
    if (call.arguments.len == 1) {
        const arguments = [_]Value{ call.this, target };
        const result = try call_state(rt, state, "bindingCompare", undefined_value, &arguments);
        return node_shared.finish_construct(made, result);
    }
    var target_start = argument(call, 1);
    var target_end = argument(call, 2);
    var source_start = argument(call, 3);
    var source_end = argument(call, 4);
    if (target_start == undefined_value) {
        target_start = number_value(0);
    } else {
        try validate_offset(rt, state, target_start, "targetStart", undefined_value);
    }
    if (target_end == undefined_value) {
        target_end = try property_value(rt, target, "length");
    } else {
        const target_length = try property_value(rt, target, "length");
        try validate_offset(rt, state, target_end, "targetEnd", target_length);
    }
    if (source_start == undefined_value) {
        source_start = number_value(0);
    } else {
        try validate_offset(rt, state, source_start, "sourceStart", undefined_value);
    }
    if (source_end == undefined_value) {
        source_end = try property_value(rt, call.this, "length");
    } else {
        const source_length = try property_value(rt, call.this, "length");
        try validate_offset(rt, state, source_end, "sourceEnd", source_length);
    }
    const source_empty = try compare_values(rt, .greater_equal, source_start, source_end);
    const target_empty = try compare_values(rt, .greater_equal, target_start, target_end);
    if (source_empty and target_empty) {
        return node_shared.finish_construct(made, number_value(0));
    }
    if (source_empty) {
        return node_shared.finish_construct(made, number_value(-1));
    }
    if (target_empty) {
        return node_shared.finish_construct(made, number_value(1));
    }
    const arguments = [_]Value{
        call.this, target, target_start, source_start, target_end, source_end,
    };
    const result = try call_state(rt, state, "compareOffset", undefined_value, &arguments);
    assert(value_module.is_number(result));
    return node_shared.finish_construct(made, result);
}

//
// Returns where `value` is in `buffer` from `given_offset` on, or last is at or
// before it when `dir` is false, looking only in the first `end` bytes, in
// `given_encoding`, as node's bidirectionalIndexOf did for indexOf, lastIndexOf and
// includes.
//
pub fn bidirectional_index_of(
    rt: *Runtime,
    state: Value,
    buffer: Value,
    value: Value,
    given_offset: Value,
    end: Value,
    given_encoding: Value,
    dir: bool,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(buffer != value_module.empty_value);
    _ = try call_state(rt, state, "validateBuffer", undefined_value, &.{buffer});
    var byte_offset = given_offset;
    var encoding = given_encoding;
    if (value_module.is_string(byte_offset)) {
        encoding = byte_offset;
        byte_offset = undefined_value;
    } else if (try compare_values(rt, .greater, byte_offset, number_value(2147483647))) {
        byte_offset = number_value(2147483647);
    } else if (try compare_values(rt, .less, byte_offset, number_value(-2147483648))) {
        byte_offset = number_value(-2147483648);
    }
    const converted = try conversions.to_number(rt, byte_offset);
    byte_offset = number_value(converted);
    if (std.math.isNan(converted)) {
        if (dir) {
            byte_offset = number_value(0);
        } else {
            const length = try property_value(rt, buffer, "length");
            if (conversions.to_boolean(length)) {
                byte_offset = length;
            } else {
                byte_offset = try property_value(rt, buffer, "byteLength");
            }
        }
    }
    const direction = value_module.from_boolean(dir);
    if (value_module.is_number(value)) {
        const byte = try numeric_values(rt, .shift_right_unsigned, value, number_value(0));
        const arguments = [_]Value{ buffer, byte, byte_offset, direction, end };
        return call_state(rt, state, "indexOfNumber", undefined_value, &arguments);
    }
    var ops: ?EncodingOps = .utf8;
    if (encoding != undefined_value) {
        ops = try get_encoding_ops(rt, state, encoding);
    }
    if (value_module.is_string(value)) {
        if (ops == null) {
            return throw_state_error(rt, state, "ERR_UNKNOWN_ENCODING", &.{encoding});
        }
        return ops_index_of(rt, state, ops.?, buffer, value, byte_offset, direction, end);
    }
    if (try is_uint8_array_value(rt, state, value)) {
        var encoding_value = undefined_value;
        if (ops) |entry| {
            encoding_value = try ops_encoding_value(rt, state, entry);
        } else {
            const encodings_map = try state_value(rt, state, "encodingsMap");
            encoding_value = try property_value(rt, encodings_map, "utf8");
        }
        const arguments = [_]Value{ buffer, value, byte_offset, encoding_value, direction, end };
        return call_state(rt, state, "indexOfBuffer", undefined_value, &arguments);
    }
    const name = node_shared.text_value(rt, "value");
    const expected = [_][]const u8{ "number", "string", "Buffer", "Uint8Array" };
    return throw_invalid_arg_type(rt, state, name, &expected, value);
}

//
// Returns the indexOf arguments of a call with the end and encoding settled as
// node's indexOf, lastIndexOf and includes settled them: a string end is the
// encoding and the end is the buffer length, and a missing end is the buffer length.
//
pub fn index_arguments(
    rt: *Runtime,
    call: *const NativeCall,
    end: *Value,
    encoding: *Value,
) Thrown!void {
    assert(call.this != value_module.empty_value);
    assert(end.* != value_module.empty_value);
    if (value_module.is_string(end.*)) {
        encoding.* = end.*;
        end.* = try property_value(rt, call.this, "length");
    } else if (end.* == undefined_value) {
        end.* = try property_value(rt, call.this, "length");
    }
    assert(encoding.* != value_module.empty_value);
}

//
// Buffer.prototype.indexOf(value, byteOffset, end, encoding): where `value` first is
// in this buffer from `byteOffset` on, or -1 when it is not there.
//
pub fn index_of_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    var end = argument(call, 2);
    var encoding = argument(call, 3);
    try index_arguments(rt, call, &end, &encoding);
    const result = try bidirectional_index_of(
        rt,
        state,
        call.this,
        argument(call, 0),
        argument(call, 1),
        end,
        encoding,
        true,
    );
    assert(value_module.is_number(result));
    return node_shared.finish_construct(made, result);
}

//
// Buffer.prototype.lastIndexOf(value, byteOffset, end, encoding): where `value` last
// is in this buffer at or before `byteOffset`, or -1 when it is not there.
//
pub fn last_index_of_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    var end = argument(call, 2);
    var encoding = argument(call, 3);
    try index_arguments(rt, call, &end, &encoding);
    const result = try bidirectional_index_of(
        rt,
        state,
        call.this,
        argument(call, 0),
        argument(call, 1),
        end,
        encoding,
        false,
    );
    assert(value_module.is_number(result));
    return node_shared.finish_construct(made, result);
}

//
// Buffer.prototype.includes(value, byteOffset, end, encoding): whether `value` is in
// this buffer from `byteOffset` on.
//
pub fn includes_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    var end = argument(call, 2);
    var encoding = argument(call, 3);
    try index_arguments(rt, call, &end, &encoding);
    const found = try bidirectional_index_of(
        rt,
        state,
        call.this,
        argument(call, 0),
        argument(call, 1),
        end,
        encoding,
        true,
    );
    const result = !strictly_equal(rt, found, number_value(-1));
    assert(value_module.is_object(state));
    return node_shared.finish_construct(made, value_module.from_boolean(result));
}

//
// Buffer.prototype.fill(value, offset, end, encoding): fills this buffer from
// `offset` to `end` with `value` and returns this buffer.
//
pub fn fill_prototype_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const result = try fill_buffer(
        rt,
        state,
        call.this,
        argument(call, 0),
        argument(call, 1),
        argument(call, 2),
        argument(call, 3),
    );
    assert(result != value_module.empty_value);
    return node_shared.finish_construct(made, result);
}

//
// Fills `buf` from `given_offset` to `given_end` with `value` in `given_encoding`
// and returns `buf`, as node's _fill did for Buffer.alloc and Buffer.prototype.fill:
// a string value is normalized to an encoding, a one character string that fits in a
// byte becomes that byte, a number fills by TypedArrayPrototypeFill, and anything
// else goes to fill from node:internal/buffer-binding.
//
pub fn fill_buffer(
    rt: *Runtime,
    state: Value,
    buf: Value,
    given_value: Value,
    given_offset: Value,
    given_end: Value,
    given_encoding: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(buf != value_module.empty_value);
    var value = given_value;
    var offset = given_offset;
    var end = given_end;
    var encoding = given_encoding;
    if (value_module.is_string(value)) {
        if (offset == undefined_value or value_module.is_string(offset)) {
            encoding = offset;
            offset = number_value(0);
            end = try property_value(rt, buf, "length");
        } else if (value_module.is_string(end)) {
            encoding = end;
            end = try property_value(rt, buf, "length");
        }
        const normalize_name = "normalizeEncoding";
        const normalized = try call_state(rt, state, normalize_name, undefined_value, &.{encoding});
        if (normalized == undefined_value) {
            const validate_arguments = [_]Value{ encoding, node_shared.text_value(rt, "encoding") };
            _ = try call_state(rt, state, "validateString", undefined_value, &validate_arguments);
            return throw_state_error(rt, state, "ERR_UNKNOWN_ENCODING", &.{encoding});
        }
        encoding = normalized;
        if (string.length_of(value) == 0) {
            value = number_value(0);
        } else if (string.length_of(value) == 1) {
            value = try fill_byte_value(rt, state, value, encoding);
        }
    } else {
        encoding = undefined_value;
    }
    if (offset == undefined_value) {
        offset = number_value(0);
        end = try property_value(rt, buf, "length");
    } else {
        try validate_offset(rt, state, offset, "offset", undefined_value);
        if (end == undefined_value) {
            end = try property_value(rt, buf, "length");
        } else {
            const buf_length = try property_value(rt, buf, "length");
            try validate_offset(rt, state, end, "end", buf_length);
        }
        if (try compare_values(rt, .greater_equal, offset, end)) {
            return buf;
        }
    }
    if (value_module.is_number(value)) {
        const get_byte_length = try state_value(rt, state, "TypedArrayPrototypeGetByteLength");
        const byte_length = try function.call(rt, get_byte_length, undefined_value, &.{buf});
        var outside = try compare_values(rt, .greater, offset, end);
        if (!outside) {
            const span = try numeric_values(rt, .subtract, end, offset);
            const reach = try add_values(rt, span, offset);
            outside = try compare_values(rt, .greater, reach, byte_length);
        }
        if (outside) {
            return throw_state_error(rt, state, "ERR_BUFFER_OUT_OF_BOUNDS", &.{});
        }
        const fill = try state_value(rt, state, "TypedArrayPrototypeFill");
        const arguments = [_]Value{ buf, value, offset, end };
        _ = try function.call(rt, fill, undefined_value, &arguments);
    } else {
        const arguments = [_]Value{ buf, value, offset, end, encoding };
        const result = try call_state(rt, state, "bindingFill", undefined_value, &arguments);
        if (strictly_equal(rt, result, number_value(-1))) {
            const name = node_shared.text_value(rt, "value");
            return throw_state_error(rt, state, "ERR_INVALID_ARG_VALUE", &.{ name, value });
        }
        if (try compare_values(rt, .less, result, number_value(0))) {
            return throw_state_error(rt, state, "ERR_BUFFER_OUT_OF_BOUNDS", &.{});
        }
    }
    assert(value_module.is_object(buf));
    return buf;
}

//
// Returns the byte a one character string fills with in `encoding` when it fits in
// one byte, and the string itself when it does not, as node's _fill worked it out
// with StringPrototypeCharCodeAt.
//
pub fn fill_byte_value(rt: *Runtime, state: Value, value: Value, encoding: Value) Thrown!Value {
    assert(value_module.is_string(value));
    assert(value_module.is_object(state));
    const code = try char_code_at(rt, state, value, number_value(0));
    var utf8 = encoding == undefined_value;
    if (!utf8) {
        utf8 = equals_text(rt, encoding, "utf8");
    }
    if (utf8) {
        if (try compare_values(rt, .less, code, number_value(128))) {
            return code;
        }
        return value;
    }
    if (equals_text(rt, encoding, "latin1")) {
        return code;
    }
    if (equals_text(rt, encoding, "ascii")) {
        if (try compare_values(rt, .less, code, number_value(128))) {
            return code;
        }
    }
    assert(value != value_module.empty_value);
    return value;
}

//
// Buffer.prototype.write(string, offset, length, encoding): writes `string` into
// this buffer from `offset` for at most `length` bytes in `encoding` and returns how
// many bytes it wrote, as node's Buffer.prototype.write does.
//
pub fn write_prototype_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const text = argument(call, 0);
    var offset = argument(call, 1);
    var length = argument(call, 2);
    var encoding = argument(call, 3);
    const get_length = try state_value(rt, state, "TypedArrayPrototypeGetLength");
    const buffer_length = try function.call(rt, get_length, undefined_value, &.{call.this});
    if (offset == undefined_value) {
        const arguments = [_]Value{ call.this, text, number_value(0), buffer_length };
        const result = try call_state(rt, state, "utf8Write", undefined_value, &arguments);
        return node_shared.finish_construct(made, result);
    }
    if (length == undefined_value and value_module.is_string(offset)) {
        encoding = offset;
        length = buffer_length;
        offset = number_value(0);
    } else {
        try validate_offset(rt, state, offset, "offset", buffer_length);
        const remaining = try numeric_values(rt, .subtract, buffer_length, offset);
        if (length == undefined_value) {
            length = remaining;
        } else if (value_module.is_string(length)) {
            encoding = length;
            length = remaining;
        } else {
            try validate_offset(rt, state, length, "length", undefined_value);
            if (try compare_values(rt, .greater, length, remaining)) {
                length = remaining;
            }
        }
    }
    var utf8 = !conversions.to_boolean(encoding);
    if (!utf8) {
        utf8 = equals_text(rt, encoding, "utf8");
    }
    if (utf8) {
        const arguments = [_]Value{ call.this, text, offset, length };
        const result = try call_state(rt, state, "utf8Write", undefined_value, &arguments);
        return node_shared.finish_construct(made, result);
    }
    if (equals_text(rt, encoding, "ascii")) {
        const arguments = [_]Value{ call.this, text, offset, length };
        const result = try call_state(rt, state, "asciiWrite", undefined_value, &arguments);
        return node_shared.finish_construct(made, result);
    }
    const found = try get_encoding_ops(rt, state, encoding);
    if (found == null) {
        return throw_state_error(rt, state, "ERR_UNKNOWN_ENCODING", &.{encoding});
    }
    const result = try ops_write(rt, state, found.?, call.this, text, offset, length);
    assert(value_module.is_number(result));
    return node_shared.finish_construct(made, result);
}

//
// Buffer.prototype.toJSON(): the { type: 'Buffer', data: [...] } form of this
// buffer's bytes, as node's Buffer.prototype.toJSON gives it.
//
pub fn to_json_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const get_length = try state_value(rt, state, "TypedArrayPrototypeGetLength");
    const length = try function.call(rt, get_length, undefined_value, &.{call.this});
    var data = try construct_state(rt, state, "Array", &.{});
    if (try compare_values(rt, .greater, length, number_value(0))) {
        data = try construct_state(rt, state, "Array", &.{length});
        var index: f64 = 0;
        while (index < value_module.to_number_unchecked(length)) : (index += 1) {
            const item = try element_value(rt, call.this, number_value(index));
            try assign_element(rt, data, number_value(index), item);
        }
    }
    const result = object.create_plain_object(rt);
    const type_value = node_shared.text_value(rt, "Buffer");
    node_shared.define_data(rt, result, "type", type_value, attribute.default_data);
    node_shared.define_data(rt, result, "data", data, attribute.default_data);
    assert(value_module.is_object(result));
    return node_shared.finish_construct(made, result);
}

//
// Returns `offset` held inside a buffer of `length` bytes as node's adjustOffset did
// for subarray: truncated, counted from the end when negative, and 0 for NaN.
//
pub fn adjust_offset(rt: *Runtime, state: Value, given_offset: Value, length: Value) Thrown!Value {
    assert(value_module.is_object(state));
    assert(given_offset != value_module.empty_value);
    const offset = try call_state(rt, state, "MathTrunc", undefined_value, &.{given_offset});
    if (try compare_values(rt, .less, offset, number_value(0))) {
        const from_end = try add_values(rt, offset, length);
        if (try compare_values(rt, .less, from_end, number_value(0))) {
            return number_value(0);
        }
        const math_min = try state_value(rt, state, "MathMin");
        return function.call(rt, math_min, undefined_value, &.{ from_end, length });
    }
    if (try compare_values(rt, .greater, offset, length)) {
        return length;
    }
    const is_nan = try call_state(rt, state, "NumberIsNaN", undefined_value, &.{offset});
    if (conversions.to_boolean(is_nan)) {
        return number_value(0);
    }
    assert(offset != value_module.empty_value);
    return offset;
}

//
// Buffer.prototype.subarray(start, end): a buffer over the same ArrayBuffer holding
// the bytes from `start` to `end`, counted from the end when negative, as node's
// Buffer.prototype.subarray gives it.
//
pub fn subarray_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const get_length = try state_value(rt, state, "TypedArrayPrototypeGetLength");
    const source_length = try function.call(rt, get_length, undefined_value, &.{call.this});
    const start = try adjust_offset(rt, state, argument(call, 0), source_length);
    var end = argument(call, 1);
    if (end == undefined_value) {
        end = source_length;
    } else {
        end = try adjust_offset(rt, state, end, source_length);
    }
    const new_length = try numeric_values(rt, .subtract, end, start);
    const backing = try property_value(rt, call.this, "buffer");
    const byte_offset = try property_value(rt, call.this, "byteOffset");
    const view_offset = try add_values(rt, byte_offset, start);
    const arguments = [_]Value{ backing, view_offset, new_length };
    const result = try construct_state(rt, state, "FastBuffer", &arguments);
    assert(value_module.is_object(result));
    return node_shared.finish_construct(made, result);
}

//
// Returns this buffer with its bytes swapped in groups of `size`, throwing
// ERR_INVALID_BUFFER_SIZE naming `bits` when its length is not a multiple of the
// group size, swapping in place here for a short buffer and by the swap function
// from node:internal/buffer-binding for a longer one, as node's swap methods did.
//
pub fn swap_buffer(
    rt: *Runtime,
    state: Value,
    buf: Value,
    size: usize,
    bits: []const u8,
    limit: f64,
    binding_name: []const u8,
) Thrown!Value {
    assert(bits.len > 0);
    assert(size > 1);
    const get_length = try state_value(rt, state, "TypedArrayPrototypeGetLength");
    const length = try function.call(rt, get_length, undefined_value, &.{buf});
    const remainder = try numeric_values(rt, .remainder, length, number_value(@floatFromInt(size)));
    if (!strictly_equal(rt, remainder, number_value(0))) {
        const name = node_shared.text_value(rt, bits);
        return throw_state_error(rt, state, "ERR_INVALID_BUFFER_SIZE", &.{name});
    }
    const short = try compare_values(rt, .less_equal, length, number_value(limit));
    if (short) {
        const count = value_module.to_number_unchecked(length);
        var index: usize = 0;
        while (@as(f64, @floatFromInt(index)) < count) : (index += size) {
            var held: [8]Value = undefined;
            for (0..size) |position| {
                const at = number_value(@floatFromInt(index + position));
                held[position] = try element_value(rt, buf, at);
            }
            for (0..size) |position| {
                const at = number_value(@floatFromInt(index + size - 1 - position));
                try assign_element(rt, buf, at, held[position]);
            }
        }
        return buf;
    }
    _ = try call_state(rt, state, binding_name, undefined_value, &.{buf});
    assert(value_module.is_object(buf));
    return buf;
}

//
// Buffer.prototype.swap16(): this buffer with each pair of bytes swapped.
//
pub fn swap16_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const result = try swap_buffer(rt, state, call.this, 2, "16-bits", 32, "bindingSwap16");
    assert(result != value_module.empty_value);
    return node_shared.finish_construct(made, result);
}

//
// Buffer.prototype.swap32(): this buffer with each group of four bytes reversed.
//
pub fn swap32_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const result = try swap_buffer(rt, state, call.this, 4, "32-bits", 32, "bindingSwap32");
    assert(result != value_module.empty_value);
    return node_shared.finish_construct(made, result);
}

//
// Buffer.prototype.swap64(): this buffer with each group of eight bytes reversed.
//
pub fn swap64_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const result = try swap_buffer(rt, state, call.this, 8, "64-bits", 47, "bindingSwap64");
    assert(result != value_module.empty_value);
    return node_shared.finish_construct(made, result);
}

//
// isUtf8(input): whether the bytes of a buffer, typed array or ArrayBuffer are valid
// UTF-8, throwing ERR_INVALID_ARG_TYPE for anything else.
//
pub fn is_utf8_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const result = try check_bytes(rt, state, argument(call, 0), "bindingIsUtf8");
    assert(value_module.is_object(state));
    return node_shared.finish_construct(made, result);
}

//
// isAscii(input): whether the bytes of a buffer, typed array or ArrayBuffer are all
// ASCII, throwing ERR_INVALID_ARG_TYPE for anything else.
//
pub fn is_ascii_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const result = try check_bytes(rt, state, argument(call, 0), "bindingIsAscii");
    assert(value_module.is_object(state));
    return node_shared.finish_construct(made, result);
}

//
// Returns the answer of the byte check the shared state holds under `name` for
// `input`, throwing ERR_INVALID_ARG_TYPE when `input` is not a typed array or an
// ArrayBuffer, as node's isUtf8 and isAscii did.
//
pub fn check_bytes(rt: *Runtime, state: Value, input: Value, name: []const u8) Thrown!Value {
    assert(name.len > 0);
    assert(value_module.is_object(state));
    var known = try call_state(rt, state, "isTypedArray", undefined_value, &.{input});
    var accepted = conversions.to_boolean(known);
    if (!accepted) {
        known = try call_state(rt, state, "isAnyArrayBuffer", undefined_value, &.{input});
        accepted = conversions.to_boolean(known);
    }
    if (!accepted) {
        const arg_name = node_shared.text_value(rt, "input");
        const expected = [_][]const u8{ "ArrayBuffer", "Buffer", "TypedArray" };
        return throw_invalid_arg_type(rt, state, arg_name, &expected, input);
    }
    const result = try call_state(rt, state, name, undefined_value, &.{input});
    assert(result != value_module.empty_value);
    return result;
}

//
// isLatin1(input): whether every character of the string `input` is in Latin-1,
// throwing ERR_INVALID_ARG_TYPE for a value that is not a string.
//
pub fn is_latin1_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const input = argument(call, 0);
    const validate_arguments = [_]Value{ input, node_shared.text_value(rt, "input") };
    _ = try call_state(rt, state, "validateString", undefined_value, &validate_arguments);
    const result = try call_state(rt, state, "bindingIsLatin1", undefined_value, &.{input});
    assert(result != value_module.empty_value);
    return node_shared.finish_construct(made, result);
}

//
// transcode(source, fromEncoding, toEncoding): source's bytes re-encoded from one of node's
// encodings to another, as a new buffer, following lib/buffer.js. A source that is not a
// Uint8Array throws ERR_INVALID_ARG_TYPE, an empty one gives an empty buffer, and each
// encoding is normalized when normalizeEncoding knows it. Node's ICU binding does the work
// there; node_buffer.transcode gives its results here, read with ParseEncoding's names, and
// a failure throws genericNodeError("Unable to transcode Buffer [<ICU name>]") with the ICU
// name as code and its number as errno, as node's icuErrName names it.
//
pub fn transcode_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const source = argument(call, 0);
    if (!try is_uint8_array_value(rt, state, source)) {
        const expected = [_][]const u8{ "Buffer", "Uint8Array" };
        const name = node_shared.text_value(rt, "source");
        return throw_invalid_arg_type(rt, state, name, &expected, source);
    }
    const length = try property_value(rt, source, "length");
    if (value_module.is_number(length) and value_module.to_number_unchecked(length) == 0) {
        const empty = try construct_state(rt, state, "FastBuffer", &.{});
        return node_shared.finish_construct(made, empty);
    }
    const from = try normalized_or_given(rt, state, argument(call, 1));
    const to = try normalized_or_given(rt, state, argument(call, 2));
    const gpa = runtime_state.system_allocator(rt);
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    const bytes = try node_buffer.bytes_argument(rt, source);
    const from_encoding = parse_transcode_encoding(rt, from);
    const to_encoding = parse_transcode_encoding(rt, to);
    const failure = node_buffer.transcode(gpa, bytes, from_encoding, to_encoding, &out) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    if (failure) |status| {
        const code = node_shared.text_value(rt, icu_error_name(status));
        const message = try join_text(rt, &.{
            node_shared.text_value(rt, "Unable to transcode Buffer ["),
            code,
            node_shared.text_value(rt, "]"),
        });
        const properties = object.create_plain_object(rt);
        try assign_named(rt, properties, "code", code);
        try assign_named(rt, properties, "errno", number_value(@floatFromInt(status)));
        const arguments = [_]Value{ message, properties };
        const error_value = try call_state(rt, state, "genericNodeError", undefined_value, &arguments);
        return runtime_state.throw_value(rt, error_value);
    }
    const size = number_value(@floatFromInt(out.items.len));
    const result = try construct_state(rt, state, "FastBuffer", &.{size});
    const target = try node_buffer.bytes_argument(rt, result);
    assert(target.len == out.items.len);
    @memcpy(target, out.items);
    return node_shared.finish_construct(made, result);
}

//
// Returns normalizeEncoding(encoding) || encoding, as transcode reads each encoding.
//
pub fn normalized_or_given(rt: *Runtime, state: Value, encoding: Value) Thrown!Value {
    const normalized = try call_state(rt, state, "normalizeEncoding", undefined_value, &.{encoding});
    if (conversions.to_boolean(normalized)) {
        return normalized;
    }
    return encoding;
}

//
// The encoding node's ParseEncoding(isolate, value, BUFFER) finds in `value` for
// transcode, or null for BUFFER: anything that is not a string or a string that names no
// encoding, which node_buffer.transcode refuses, as node's transcode refuses an encoding
// it does not take.
//
pub fn parse_transcode_encoding(rt: *Runtime, value: Value) ?node_buffer.Encoding {
    const encoding = node_string_bytes.parse_encoding(rt, value, .buffer);
    if (encoding == .buffer) {
        return null;
    }
    return encoding;
}

//
// The name ICU's u_errorName gives the two statuses node_buffer.transcode returns.
//
pub fn icu_error_name(status: i32) []const u8 {
    return switch (status) {
        1 => "U_ILLEGAL_ARGUMENT_ERROR",
        10 => "U_INVALID_CHAR_FOUND",
        else => unreachable,
    };
}

//
// Whether the string `value` equals the lowercase ASCII `name` with ASCII letters in either
// case, as node's ParseEncoding compares encoding names.
//
pub fn equals_text_ignoring_case(rt: *Runtime, value: Value, name: []const u8) bool {
    if (string.length_of(value) != name.len) {
        return false;
    }
    const units = string.units_of(rt, value);
    for (name, 0..) |byte, index| {
        const unit = string.unit_at(units, index);
        if (unit > 0x7F or std.ascii.toLower(@intCast(unit)) != byte) {
            return false;
        }
    }
    return true;
}

//
// Returns INSPECT_MAX_BYTES, as the getter on the default export does.
//
pub fn inspect_max_bytes_getter_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    assert(value_module.is_object(state));
    assert(call.this != value_module.empty_value);
    const value = try state_value(rt, state, "INSPECT_MAX_BYTES");
    assert(value != value_module.empty_value);
    return value;
}

//
// Sets INSPECT_MAX_BYTES to `value` after checking it is a number of at least 0 by
// validateNumber, as the setter on the default export does.
//
pub fn inspect_max_bytes_setter_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    assert(value_module.is_object(state));
    const value = argument(call, 0);
    const name = "INSPECT_MAX_BYTES";
    try validate_number_value(rt, state, value, name, number_value(0), undefined_value);
    set_state_value(rt, state, "INSPECT_MAX_BYTES", value);
    assert(value != value_module.empty_value);
    return undefined_value;
}

test {
    _ = @import("node-buffer-module.test.zig");
}
