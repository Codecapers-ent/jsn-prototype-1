//
// Implements node:internal/primordials in Zig: node's primordials, JavaScript's built-ins
// under names of their own, such as ArrayPrototypePush(array, value) for
// Array.prototype.push, taken when the module first runs. Node's own modules reach every
// built-in through these, so a program that changes Array.prototype.push cannot change how
// they work. jsn's copies of node's modules destructure them from this module's default
// export, as node's code does from its `primordials` object, which lets them keep node's
// code as it is. It follows node's lib/internal/per_context/primordials.js: a constructor's
// own properties get its name in front, its prototype's get `<Name>Prototype` in front with
// `this` moved to the first argument, accessors become `<Name>PrototypeGet<Key>` functions,
// and symbol keys are named `Symbol<Name>`. The Safe classes node keeps beside them are the
// ordinary classes here. node-modules.zig evaluates the module by calling
// evaluate_primordials here. docs/node-modules.md explains how built-in modules work.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const node_modules = @import("node-modules.zig");
const object = @import("../object.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const symbol = @import("../symbol.zig");
const unicode_case = @import("../unicode-case.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const attribute = property_table.attribute;
const undefined_value = value_module.undefined_value;

//
// What copying properties needs: the primordials object being filled and the two bound bind
// functions that move `this` to the first argument, uncurryThis for a call and applyBind for
// an apply.
//
pub const CopyContext = struct {
    //
    // The primordials object the copied properties are assigned on.
    //
    primordials: Value,

    //
    // Function.prototype.bind bound to Function.prototype.call, so calling it with a
    // function returns that function with `this` moved to the first argument.
    //
    uncurry_this: Value,

    //
    // Function.prototype.bind bound to Function.prototype.apply, so calling it with a
    // function returns that function taking `this` and an argument list.
    //
    apply_bind: Value,
};

//
// How a constructor's value is read when the module evaluates: as an identifier, which
// throws a ReferenceError when the global object has no such property, as a property of
// globalThis, which gives undefined, or as TypedArray, the prototype of Uint8Array.
//
pub const ConstructorRead = enum {
    identifier,
    global_property,
    typed_array,
};

//
// One constructor the primordials copy: its name in the primordials object and how its
// value is read.
//
pub const ConstructorEntry = struct {
    //
    // The constructor's name, which prefixes the names of its copied properties.
    //
    name: []const u8,

    //
    // How the constructor's value is read.
    //
    read: ConstructorRead,
};

//
// The constructors the primordials copy, in the order their properties are copied, which is
// the order of the object literal they came from. Float16Array is read from globalThis
// because a runtime may not have it, and TypedArray is the prototype of Uint8Array.
//
pub const constructor_entries = [_]ConstructorEntry{
    .{ .name = "AggregateError", .read = .identifier },
    .{ .name = "Array", .read = .identifier },
    .{ .name = "ArrayBuffer", .read = .identifier },
    .{ .name = "BigInt", .read = .identifier },
    .{ .name = "BigInt64Array", .read = .identifier },
    .{ .name = "BigUint64Array", .read = .identifier },
    .{ .name = "Boolean", .read = .identifier },
    .{ .name = "DataView", .read = .identifier },
    .{ .name = "Date", .read = .identifier },
    .{ .name = "Error", .read = .identifier },
    .{ .name = "EvalError", .read = .identifier },
    .{ .name = "FinalizationRegistry", .read = .identifier },
    .{ .name = "Float16Array", .read = .global_property },
    .{ .name = "Float32Array", .read = .identifier },
    .{ .name = "Float64Array", .read = .identifier },
    .{ .name = "Function", .read = .identifier },
    .{ .name = "Int16Array", .read = .identifier },
    .{ .name = "Int32Array", .read = .identifier },
    .{ .name = "Int8Array", .read = .identifier },
    .{ .name = "Map", .read = .identifier },
    .{ .name = "Number", .read = .identifier },
    .{ .name = "Object", .read = .identifier },
    .{ .name = "Promise", .read = .identifier },
    .{ .name = "RangeError", .read = .identifier },
    .{ .name = "ReferenceError", .read = .identifier },
    .{ .name = "RegExp", .read = .identifier },
    .{ .name = "Set", .read = .identifier },
    .{ .name = "String", .read = .identifier },
    .{ .name = "Symbol", .read = .identifier },
    .{ .name = "SyntaxError", .read = .identifier },
    .{ .name = "TypedArray", .read = .typed_array },
    .{ .name = "TypeError", .read = .identifier },
    .{ .name = "URIError", .read = .identifier },
    .{ .name = "Uint16Array", .read = .identifier },
    .{ .name = "Uint32Array", .read = .identifier },
    .{ .name = "Uint8Array", .read = .identifier },
    .{ .name = "Uint8ClampedArray", .read = .identifier },
    .{ .name = "WeakMap", .read = .identifier },
    .{ .name = "WeakRef", .read = .identifier },
    .{ .name = "WeakSet", .read = .identifier },
};

//
// Fills node:internal/primordials' default export with the frozen primordials object, after
// making it, so a throw while making it leaves the export unfilled as the JavaScript module
// left it in its temporal dead zone.
//
pub fn evaluate_primordials(rt: *Runtime, index: u64) Thrown!void {
    const primordials = try __make_primordials(rt);
    assert(value_module.is_object(primordials));
    assert(primordials != undefined_value);
    try node_modules.set_export(rt, index, "default", primordials);
}

//
// Makes the primordials object: copies every constructor and namespace, the globals, the
// Safe classes and functions and Promise's bound static methods onto a null-prototype
// object in the order the JavaScript assigned them, freezes it and returns it. Every value
// is the one the global object holds when this runs.
//
pub fn __make_primordials(rt: *Runtime) Thrown!Value {
    const uncurry_this = try __make_uncurry_this(rt);
    const apply_bind = try __make_apply_bind(rt);
    assert(object.is_callable(uncurry_this));
    assert(object.is_callable(apply_bind));
    const primordials = object.create_object(rt, value_module.null_value);
    const context: CopyContext = .{
        .primordials = primordials,
        .uncurry_this = uncurry_this,
        .apply_bind = apply_bind,
    };
    const typed_array = try __read_typed_array(rt);
    var constructors: [constructor_entries.len]Value = undefined;
    for (constructor_entries, 0..) |entry, position| {
        constructors[position] = try __read_constructor(rt, entry, typed_array);
    }
    for (constructor_entries, 0..) |entry, position| {
        if (constructors[position] == undefined_value) {
            continue;
        }
        try __copy_constructor(rt, &context, entry.name, constructors[position]);
    }
    const namespace_names = [_][]const u8{ "JSON", "Math", "Reflect", "Atomics" };
    var namespaces: [namespace_names.len]Value = undefined;
    for (namespace_names, 0..) |name, position| {
        if (std.mem.eql(u8, name, "Atomics")) {
            namespaces[position] = try __read_global_property(rt, name);
        } else {
            namespaces[position] = try __read_global(rt, name);
        }
    }
    for (namespace_names, 0..) |name, position| {
        if (namespaces[position] == undefined_value) {
            continue;
        }
        try __assign_named(rt, primordials, name, namespaces[position]);
        const prefix = string.string_from_latin1(rt, name);
        try __copy_properties(rt, &context, namespaces[position], prefix, false);
    }
    const global_names = [_][]const u8{
        "decodeURI", "decodeURIComponent", "encodeURI", "encodeURIComponent", "globalThis",
        "isFinite", "isNaN", "parseFloat", "parseInt",
    };
    for (global_names) |name| {
        try __assign_named(rt, primordials, name, try __read_global_property(rt, name));
    }
    try __assign_named(rt, primordials, "uncurryThis", uncurry_this);
    try __assign_named(rt, primordials, "applyBind", apply_bind);
    const has_instance = try __read_symbol_property(rt, "Function", .has_instance);
    try __assign_named(
        rt,
        primordials,
        "FunctionPrototypeSymbolHasInstance",
        try __uncurried(rt, &context, has_instance),
    );
    const safe_names = [_][]const u8{
        "SafeMap", "SafeSet", "SafeWeakMap", "SafeWeakSet", "SafeWeakRef",
        "SafeFinalizationRegistry",
    };
    const safe_constructors = [_][]const u8{
        "Map", "Set", "WeakMap", "WeakSet", "WeakRef", "FinalizationRegistry",
    };
    for (safe_names, safe_constructors) |name, constructor_name| {
        try __assign_named(rt, primordials, name, try __read_global(rt, constructor_name));
    }
    const safe_finally = __make_arrow(rt, __safe_promise_finally, 2);
    try __assign_named(rt, primordials, "SafePromisePrototypeFinally", safe_finally);
    const safe_all = __make_arrow(rt, __safe_promise_all, 1);
    try __assign_named(rt, primordials, "SafePromiseAll", safe_all);
    const safe_all_void = __make_arrow(rt, __safe_promise_all_return_void, 1);
    try __assign_named(rt, primordials, "SafePromiseAllReturnVoid", safe_all_void);
    const safe_array_iterator = __make_named_function(
        rt,
        __safe_array_iterator,
        "SafeArrayIterator",
        1,
    );
    try __assign_named(rt, primordials, "SafeArrayIterator", safe_array_iterator);
    const safe_string_iterator = __make_named_function(
        rt,
        __safe_string_iterator,
        "SafeStringIterator",
        1,
    );
    try __assign_named(rt, primordials, "SafeStringIterator", safe_string_iterator);
    const array_iterator = try __read_symbol_property(rt, "Array", .iterator);
    try __assign_named(
        rt,
        primordials,
        "ArrayPrototypeSymbolIterator",
        try __uncurried(rt, &context, array_iterator),
    );
    const harden = __make_arrow(rt, __harden_regexp, 1);
    try __assign_named(rt, primordials, "hardenRegExp", harden);
    try __bind_promise_statics(rt, primordials);
    const frozen = try object.set_integrity_level(rt, primordials, true);
    assert(frozen);
    assert(value_module.is_object(primordials));
    return primordials;
}

//
// Returns Function.prototype.bind bound to Function.prototype.call, reading Function, its
// prototype and bind and call from the global object as the JavaScript read them, so
// calling the result with a function moves that function's `this` to the first argument.
//
pub fn __make_uncurry_this(rt: *Runtime) Thrown!Value {
    const bind = try __read_function_prototype_property(rt, "bind");
    const call = try __read_function_prototype_property(rt, "call");
    const bind_method = try conversions.get_value_property(rt, bind, define.key_of(rt, "bind"));
    const made = try function.call(rt, bind_method, bind, &.{call});
    assert(object.is_callable(made));
    assert(value_module.is_object(made));
    return made;
}

//
// Returns Function.prototype.bind bound to Function.prototype.apply, reading Function, its
// prototype and bind and apply from the global object as the JavaScript read them, so
// calling the result with a function gives that function taking `this` and an argument
// list.
//
pub fn __make_apply_bind(rt: *Runtime) Thrown!Value {
    const bind = try __read_function_prototype_property(rt, "bind");
    const apply = try __read_function_prototype_property(rt, "apply");
    const bind_method = try conversions.get_value_property(rt, bind, define.key_of(rt, "bind"));
    const made = try function.call(rt, bind_method, bind, &.{apply});
    assert(object.is_callable(made));
    assert(value_module.is_object(made));
    return made;
}

//
// Returns a property of Function.prototype, reading the Function global and its prototype
// each time as the JavaScript member expressions did.
//
pub fn __read_function_prototype_property(rt: *Runtime, name: []const u8) Thrown!Value {
    assert(name.len > 0);
    const constructor = try __read_global(rt, "Function");
    const prototype_key = define.key_of(rt, "prototype");
    const prototype = try conversions.get_value_property(rt, constructor, prototype_key);
    return conversions.get_value_property(rt, prototype, define.key_of(rt, name));
}

//
// Returns TypedArray, the prototype of Uint8Array, by calling Object.getPrototypeOf with
// Object as `this`, reading both globals as the JavaScript read them.
//
pub fn __read_typed_array(rt: *Runtime) Thrown!Value {
    const object_constructor = try __read_global(rt, "Object");
    const get_prototype_of = try conversions.get_value_property(
        rt,
        object_constructor,
        define.key_of(rt, "getPrototypeOf"),
    );
    const uint8_array = try __read_global(rt, "Uint8Array");
    const typed_array = try function.call(
        rt,
        get_prototype_of,
        object_constructor,
        &.{uint8_array},
    );
    assert(typed_array != undefined_value);
    return typed_array;
}

//
// Returns one constructor's value, read the way its entry says: an identifier read, a
// globalThis property read, or the TypedArray value read before the list.
//
pub fn __read_constructor(rt: *Runtime, entry: ConstructorEntry, typed_array: Value) Thrown!Value {
    assert(entry.name.len > 0);
    switch (entry.read) {
        .identifier => {
            return __read_global(rt, entry.name);
        },
        .global_property => {
            return __read_global_property(rt, entry.name);
        },
        .typed_array => {
            assert(typed_array != undefined_value);
            return typed_array;
        },
    }
}

//
// Copies one constructor onto the primordials object: the constructor under its name, its
// own properties under its name and, when its prototype is truthy, the prototype's own
// properties under `<Name>Prototype` with `this` moved to the first argument.
//
pub fn __copy_constructor(
    rt: *Runtime,
    context: *const CopyContext,
    name: []const u8,
    constructor: Value,
) Thrown!void {
    assert(name.len > 0);
    assert(constructor != undefined_value);
    try __assign_named(rt, context.primordials, name, constructor);
    const prefix = string.string_from_latin1(rt, name);
    try __copy_properties(rt, context, constructor, prefix, false);
    const prototype_key = define.key_of(rt, "prototype");
    const prototype = try conversions.get_value_property(rt, constructor, prototype_key);
    if (conversions.to_boolean(prototype)) {
        const prototype_word = string.string_from_latin1(rt, "Prototype");
        const prototype_prefix = try string.concat(rt, prefix, prototype_word);
        try __copy_properties(rt, context, prototype, prototype_prefix, true);
    }
}

//
// Copies the own properties of `source` onto the primordials object in Reflect.ownKeys
// order, each under `prefix` and the key's name, skipping constructor, prototype, caller
// and arguments and symbols whose description does not start with "Symbol.". An accessor
// becomes a Get or Set function for each of its halves that is truthy. A function value
// copied with `uncurry` also gets an Apply variant taking an argument list. Assigning a
// name the object already holds replaces its value and keeps its place, as the JavaScript
// assignments did.
//
pub fn __copy_properties(
    rt: *Runtime,
    context: *const CopyContext,
    source: Value,
    prefix: Value,
    uncurry: bool,
) Thrown!void {
    assert(value_module.is_string(prefix));
    assert(value_module.is_object(context.primordials));
    if (!value_module.is_object(source)) {
        return errors.throw_type_error(rt, "Reflect.ownKeys called on non-object");
    }
    const keys = try object.own_property_keys(rt, source);
    for (object.keys_of(keys)) |key| {
        if (__is_skipped_key(rt, key)) {
            continue;
        }
        const key_name = try __key_name(rt, key);
        var descriptor: object.PropertyDescriptor = .{};
        if (!try object.get_own_property(rt, source, key, &descriptor)) {
            return errors.throw_type_error(
                rt,
                "Cannot use 'in' operator to search for 'get' in undefined",
            );
        }
        if (object.is_accessor_descriptor(&descriptor)) {
            try __copy_accessor(rt, context, prefix, key_name, &descriptor, uncurry);
        } else {
            try __copy_data(rt, context, prefix, key_name, descriptor.value, uncurry);
        }
    }
}

//
// Copies one accessor property: a Get function when its getter is truthy and a Set function
// when its setter is, each uncurried when the copy uncurries, under the prefix, Get or Set
// and the key's name.
//
pub fn __copy_accessor(
    rt: *Runtime,
    context: *const CopyContext,
    prefix: Value,
    key_name: Value,
    descriptor: *const object.PropertyDescriptor,
    uncurry: bool,
) Thrown!void {
    assert(value_module.is_string(prefix));
    assert(value_module.is_string(key_name));
    if (conversions.to_boolean(descriptor.getter)) {
        var getter = descriptor.getter;
        if (uncurry) {
            getter = try __uncurried(rt, context, getter);
        }
        const name = try __joined_name(rt, prefix, "Get", key_name);
        try __assign(rt, context.primordials, name, getter);
    }
    if (conversions.to_boolean(descriptor.setter)) {
        var setter = descriptor.setter;
        if (uncurry) {
            setter = try __uncurried(rt, context, setter);
        }
        const name = try __joined_name(rt, prefix, "Set", key_name);
        try __assign(rt, context.primordials, name, setter);
    }
}

//
// Copies one data property under the prefix and the key's name: uncurried, with an Apply
// variant after it, when the copy uncurries and the value is a function, and as it is
// otherwise.
//
pub fn __copy_data(
    rt: *Runtime,
    context: *const CopyContext,
    prefix: Value,
    key_name: Value,
    value: Value,
    uncurry: bool,
) Thrown!void {
    assert(value_module.is_string(prefix));
    assert(value_module.is_string(key_name));
    const name = try __joined_name(rt, prefix, "", key_name);
    if (uncurry) {
        if (object.is_callable(value)) {
            try __assign(rt, context.primordials, name, try __uncurried(rt, context, value));
            const apply_name = try string.concat(rt, name, string.string_from_latin1(rt, "Apply"));
            const apply_value = try __apply_bound(rt, context, value);
            try __assign(rt, context.primordials, apply_name, apply_value);
            return;
        }
    }
    try __assign(rt, context.primordials, name, value);
}

//
// Returns whether a key is left out of the copy: the string keys constructor, prototype,
// caller and arguments, and a symbol whose description is missing or does not start with
// "Symbol.", which leaves out every symbol but the well-known ones and any made with such a
// description.
//
pub fn __is_skipped_key(rt: *Runtime, key: Value) bool {
    assert(key != undefined_value);
    assert(key != value_module.null_value);
    if (value_module.is_symbol(key)) {
        const description = symbol.description_of(key);
        if (!value_module.is_string(description)) {
            return true;
        }
        return !__starts_with(rt, description, "Symbol.");
    }
    if (value_module.is_string(key)) {
        const skipped = [_][]const u8{ "constructor", "prototype", "caller", "arguments" };
        for (skipped) |name| {
            if (string.equals_latin1(rt, key, name)) {
                return true;
            }
        }
    }
    return false;
}

//
// Returns whether a string starts with the given ASCII text, unit by unit.
//
pub fn __starts_with(rt: *Runtime, text: Value, prefix: []const u8) bool {
    assert(value_module.is_string(text));
    assert(prefix.len > 0);
    if (string.length_of(text) < prefix.len) {
        return false;
    }
    const units = string.units_of(rt, text);
    for (prefix, 0..) |byte, position| {
        if (string.unit_at(units, position) != byte) {
            return false;
        }
    }
    return true;
}

//
// Returns the name a key contributes to a copied property's name: for a symbol, "Symbol"
// and the capitalised rest of its description after "Symbol.", and for a string or index
// key, the capitalised key text.
//
pub fn __key_name(rt: *Runtime, key: Value) Thrown!Value {
    if (value_module.is_symbol(key)) {
        const description = symbol.description_of(key);
        assert(value_module.is_string(description));
        assert(__starts_with(rt, description, "Symbol."));
        const rest = string.substring(rt, description, 7, string.length_of(description));
        const capitalised = try __capitalised(rt, rest);
        return string.concat(rt, string.string_from_latin1(rt, "Symbol"), capitalised);
    }
    const text = object.key_to_value(rt, key);
    assert(value_module.is_string(text));
    return __capitalised(rt, text);
}

//
// Returns a string with its first code unit upper-cased and the rest unchanged, as
// `key[0].toUpperCase() + key.slice(1)` gives: the first unit alone is mapped, so a lone
// surrogate stays and a letter with a longer upper case, such as ß, grows. An empty string
// throws, as reading toUpperCase of undefined did.
//
pub fn __capitalised(rt: *Runtime, text: Value) Thrown!Value {
    assert(value_module.is_string(text));
    const length = string.length_of(text);
    if (length == 0) {
        return errors.throw_type_error(
            rt,
            "Cannot read properties of undefined (reading 'toUpperCase')",
        );
    }
    const units = string.units_of(rt, text);
    const first = string.unit_at(units, 0);
    var head = string.substring(rt, text, 0, 1);
    if (first < 0xD800) {
        head = __upper_cased_unit(rt, first);
    } else {
        if (first > 0xDFFF) {
            head = __upper_cased_unit(rt, first);
        }
    }
    assert(value_module.is_string(head));
    const rest = string.substring(rt, text, 1, length);
    return string.concat(rt, head, rest);
}

//
// Returns the full upper case of one code unit that is not a surrogate, as a string of one
// to three code points encoded in UTF-16 units.
//
pub fn __upper_cased_unit(rt: *Runtime, unit: u16) Value {
    assert(unit < 0xD800 or unit > 0xDFFF);
    const mapping = unicode_case.to_upper(unit);
    assert(mapping.length >= 1);
    assert(mapping.length <= 3);
    var units: [6]u16 = undefined;
    var count: usize = 0;
    for (mapping.slice()) |code_point| {
        if (code_point < 0x10000) {
            units[count] = @intCast(code_point);
            count += 1;
        } else {
            const shifted = code_point - 0x10000;
            units[count] = @intCast(0xD800 + (shifted >> 10));
            units[count + 1] = @intCast(0xDC00 + (shifted & 0x3FF));
            count += 2;
        }
    }
    assert(count >= 1);
    return string.string_from_utf16(rt, units[0..count]);
}

//
// Returns a copied property's name: the prefix, a middle word such as Get or Set or the
// empty string, and the key's name, joined as strings.
//
pub fn __joined_name(
    rt: *Runtime,
    prefix: Value,
    middle: []const u8,
    key_name: Value,
) Thrown!Value {
    assert(value_module.is_string(prefix));
    assert(value_module.is_string(key_name));
    var name = prefix;
    if (middle.len > 0) {
        name = try string.concat(rt, name, string.string_from_latin1(rt, middle));
    }
    return string.concat(rt, name, key_name);
}

//
// Assigns a value on the primordials object under a string name, as an assignment does, so
// the property is writable, enumerable and configurable when it is new and keeps its place
// when it replaces one already there.
//
pub fn __assign(rt: *Runtime, primordials: Value, name: Value, value: Value) Thrown!void {
    assert(value_module.is_object(primordials));
    assert(value_module.is_string(name));
    try object.set_property(rt, primordials, object.key_from_string(rt, name), value);
}

//
// Assigns a value on the primordials object under an ASCII name, as an assignment does.
//
pub fn __assign_named(
    rt: *Runtime,
    primordials: Value,
    name: []const u8,
    value: Value,
) Thrown!void {
    assert(name.len > 0);
    assert(value_module.is_object(primordials));
    try __assign(rt, primordials, string.string_from_latin1(rt, name), value);
}

//
// Returns a function with `this` moved to the first argument, by calling uncurryThis with
// it, which makes a bound call function named "bound call" of length 1.
//
pub fn __uncurried(rt: *Runtime, context: *const CopyContext, target: Value) Thrown!Value {
    assert(object.is_callable(context.uncurry_this));
    const made = try function.call(rt, context.uncurry_this, undefined_value, &.{target});
    assert(object.is_callable(made));
    return made;
}

//
// Returns a function taking `this` and an argument list, by calling applyBind with it,
// which makes a bound apply function named "bound apply" of length 2.
//
pub fn __apply_bound(rt: *Runtime, context: *const CopyContext, target: Value) Thrown!Value {
    assert(object.is_callable(context.apply_bind));
    const made = try function.call(rt, context.apply_bind, undefined_value, &.{target});
    assert(object.is_callable(made));
    return made;
}

//
// Reads a global by name as an identifier read does: the global object's property, or a
// ReferenceError when the global object has no such property.
//
pub fn __read_global(rt: *Runtime, name: []const u8) Thrown!Value {
    assert(name.len > 0);
    const global = runtime_state.intrinsic(rt, .global_object);
    assert(value_module.is_object(global));
    const key = define.key_of(rt, name);
    if (!try object.has_property(rt, global, key)) {
        return errors.throw_reference_error_name(rt, "", name, " is not defined");
    }
    return object.get_property(rt, global, key);
}

//
// Reads a property of globalThis by name, giving undefined when the global object has no
// such property, as globalThis.Float16Array and globalThis.Atomics were read.
//
pub fn __read_global_property(rt: *Runtime, name: []const u8) Thrown!Value {
    assert(name.len > 0);
    const global = runtime_state.intrinsic(rt, .global_object);
    assert(value_module.is_object(global));
    return object.get_property(rt, global, define.key_of(rt, name));
}

//
// Returns a constructor's prototype's property under a well-known symbol, reading the
// constructor and Symbol from the global object as the JavaScript read them, for
// Function.prototype[Symbol.hasInstance] and Array.prototype[Symbol.iterator].
//
pub fn __read_symbol_property(
    rt: *Runtime,
    constructor_name: []const u8,
    which: runtime_state.WellKnownSymbol,
) Thrown!Value {
    assert(constructor_name.len > 0);
    const constructor = try __read_global(rt, constructor_name);
    const prototype_key = define.key_of(rt, "prototype");
    const prototype = try conversions.get_value_property(rt, constructor, prototype_key);
    const symbol_constructor = try __read_global(rt, "Symbol");
    const symbol_name: []const u8 = switch (which) {
        .has_instance => "hasInstance",
        .iterator => "iterator",
        else => unreachable,
    };
    const symbol_key = define.key_of(rt, symbol_name);
    const key = try conversions.get_value_property(rt, symbol_constructor, symbol_key);
    assert(value_module.is_symbol(key));
    return conversions.get_value_property(rt, prototype, key);
}

//
// Binds Promise's own function properties to Promise and assigns each under `Promise` and
// its capitalised name, replacing the unbound copies, so a built-in module can call
// PromiseResolve(value) on its own. The names are Promise's own string keys in own-keys
// order, and an accessor or a value that is not a function is left as it was copied.
//
pub fn __bind_promise_statics(rt: *Runtime, primordials: Value) Thrown!void {
    assert(value_module.is_object(primordials));
    const promise_constructor = try __read_global(rt, "Promise");
    const named = try conversions.to_object(rt, promise_constructor);
    const keys = try object.own_property_keys(rt, named);
    for (object.keys_of(keys)) |key| {
        if (value_module.is_symbol(key)) {
            continue;
        }
        const key_text = object.key_to_value(rt, key);
        assert(value_module.is_string(key_text));
        if (!value_module.is_object(promise_constructor)) {
            return errors.throw_type_error(
                rt,
                "Reflect.getOwnPropertyDescriptor called on non-object",
            );
        }
        var descriptor: object.PropertyDescriptor = .{};
        if (!try object.get_own_property(rt, promise_constructor, key, &descriptor)) {
            return errors.throw_type_error(
                rt,
                "Cannot destructure property 'value' of 'undefined' as it is undefined.",
            );
        }
        if (object.is_accessor_descriptor(&descriptor)) {
            continue;
        }
        if (!object.is_callable(descriptor.value)) {
            continue;
        }
        const capitalised = try __capitalised(rt, key_text);
        const name = try string.concat(rt, string.string_from_latin1(rt, "Promise"), capitalised);
        const bind_key = define.key_of(rt, "bind");
        const bind = try conversions.get_value_property(rt, descriptor.value, bind_key);
        const bound = try function.call(rt, bind, descriptor.value, &.{promise_constructor});
        assert(object.is_callable(bound));
        try __assign(rt, primordials, name, bound);
    }
}

//
// Makes an anonymous native function of the given length with no prototype, as an arrow
// function is, for the Safe promise functions and hardenRegExp.
//
pub fn __make_arrow(rt: *Runtime, comptime body: define.NativeBody, length: u32) Value {
    assert(length <= 2);
    const made = define.create_function(rt, body, string.string_from_latin1(rt, ""), length);
    assert(object.is_callable(made));
    assert(!object.is_constructor(made));
    return made;
}

//
// Makes a named constructible native function with a prototype object, as a named function
// expression is, for SafeArrayIterator and SafeStringIterator.
//
pub fn __make_named_function(
    rt: *Runtime,
    comptime body: define.NativeBody,
    name: []const u8,
    length: u32,
) Value {
    assert(name.len > 0);
    assert(length == 1);
    const made = function.create_native_function(
        rt,
        define.native_code(body),
        define.key_of(rt, name),
        length,
        .{
            .constructor = true,
        },
    );
    const prototype = object.create_plain_object(rt);
    object.define_property_with_attributes(
        rt,
        made,
        runtime_state.name_value(rt, .prototype),
        prototype,
        attribute.writable,
    );
    object.define_builtin_property(rt, prototype, runtime_state.name_value(rt, .constructor), made);
    assert(object.is_constructor(made));
    return made;
}

//
// Makes the object a `new` call of a Safe iterator function returns when its body returns
// no object, reading new.target's prototype before the body runs as
// OrdinaryCreateFromConstructor does, or returns undefined for a plain call.
//
pub fn __begin_construct(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (call.new_target == undefined_value) {
        return undefined_value;
    }
    assert(value_module.is_object(call.new_target));
    const prototype = try function.prototype_from_constructor(
        rt,
        call.new_target,
        .object_prototype,
    );
    assert(value_module.is_object(prototype));
    return object.create_object(rt, prototype);
}

//
// Returns what a Safe iterator call returns: the iterator for a plain call and for a `new`
// call whose body returned an object, and the object made before the body ran otherwise.
//
pub fn __finish_construct(made: Value, result: Value) Value {
    assert(result != value_module.empty_value);
    assert(result != value_module.exception_value);
    if (made == undefined_value) {
        return result;
    }
    assert(value_module.is_object(made));
    if (value_module.is_object(result)) {
        return result;
    }
    return made;
}

//
// Calls Promise.all with Promise as `this` and the promises as its argument, reading Promise
// and its all property from the global object at call time as the arrow functions did, and
// returns its result.
//
pub fn __call_promise_all(rt: *Runtime, promises: Value) Thrown!Value {
    assert(promises != value_module.empty_value);
    const promise_constructor = try __read_global(rt, "Promise");
    const all_key = define.key_of(rt, "all");
    const all = try conversions.get_value_property(rt, promise_constructor, all_key);
    const result = try function.call(rt, all, promise_constructor, &.{promises});
    assert(result != value_module.empty_value);
    return result;
}

//
// SafePromisePrototypeFinally(promise, onFinally): Promise.prototype.finally called with
// the promise as `this`, reading Promise, its prototype, finally and finally's call
// property from the global object at call time as the arrow function did.
//
pub fn __safe_promise_finally(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(call.new_target == undefined_value);
    assert(value_module.is_object(call.callee));
    const promise = define.argument(call, 0);
    const on_finally = define.argument(call, 1);
    const promise_constructor = try __read_global(rt, "Promise");
    const prototype = try conversions.get_value_property(
        rt,
        promise_constructor,
        define.key_of(rt, "prototype"),
    );
    const finally_key = define.key_of(rt, "finally");
    const finally_function = try conversions.get_value_property(rt, prototype, finally_key);
    const call_key = define.key_of(rt, "call");
    const call_function = try conversions.get_value_property(rt, finally_function, call_key);
    return function.call(rt, call_function, finally_function, &.{ promise, on_finally });
}

//
// SafePromiseAll(promises): Promise.all(promises), reading Promise at call time.
//
pub fn __safe_promise_all(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(call.new_target == undefined_value);
    assert(value_module.is_object(call.callee));
    return __call_promise_all(rt, define.argument(call, 0));
}

//
// Returns undefined: the callback SafePromiseAllReturnVoid passes to then, an anonymous
// function of length 0.
//
pub fn __return_undefined(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    assert(call.new_target == undefined_value);
    assert(value_module.is_object(call.callee));
    return undefined_value;
}

//
// SafePromiseAllReturnVoid(promises): Promise.all(promises).then(() => undefined), reading
// Promise at call time and the then property of its result, and returns the then call's
// result.
//
pub fn __safe_promise_all_return_void(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(call.new_target == undefined_value);
    assert(value_module.is_object(call.callee));
    const all_result = try __call_promise_all(rt, define.argument(call, 0));
    const then_key = define.key_of(rt, "then");
    const then_function = try conversions.get_value_property(rt, all_result, then_key);
    const callback = __make_arrow(rt, __return_undefined, 0);
    return function.call(rt, then_function, all_result, &.{callback});
}

//
// Returns value[Symbol.iterator] called with value as `this` and no arguments, reading the
// method from the value as the Safe iterator functions did, so a missing or uncallable
// method throws and a primitive's prototype supplies the method.
//
pub fn __iterator_of(rt: *Runtime, value: Value) Thrown!Value {
    const key = runtime_state.well_known_symbol(rt, .iterator);
    assert(value_module.is_symbol(key));
    const method = try conversions.get_value_property(rt, value, key);
    assert(method != value_module.empty_value);
    const iterator = try function.call(rt, method, value, &.{});
    assert(iterator != value_module.empty_value);
    return iterator;
}

//
// SafeArrayIterator(array): array[Symbol.iterator](), or the new object for a `new` call
// whose iterator is no object.
//
pub fn __safe_array_iterator(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const made = try __begin_construct(rt, call);
    const iterator = try __iterator_of(rt, define.argument(call, 0));
    assert(iterator != value_module.empty_value);
    return __finish_construct(made, iterator);
}

//
// SafeStringIterator(text): text[Symbol.iterator](), or the new object for a `new` call
// whose iterator is no object.
//
pub fn __safe_string_iterator(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const made = try __begin_construct(rt, call);
    const iterator = try __iterator_of(rt, define.argument(call, 0));
    assert(iterator != value_module.empty_value);
    return __finish_construct(made, iterator);
}

//
// hardenRegExp(regexp): the regexp itself, unchanged.
//
pub fn __harden_regexp(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    assert(call.new_target == undefined_value);
    assert(value_module.is_object(call.callee));
    return define.argument(call, 0);
}

test {
    _ = @import("node-primordials.test.zig");
}
