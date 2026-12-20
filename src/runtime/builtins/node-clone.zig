//
// Implements node:internal/globals/clone in Zig: the structuredClone global, as node
// gives it, a deep copy of a value through the HTML structured clone algorithm, which
// keeps cycles and shared references and throws a DataCloneError for a value it cannot
// copy, such as a function. Its transfer option moves ArrayBuffers, checked as node's C++
// StructuredClone and Message::Serialize check them, and clone_for_message is the same
// serialization for postMessage. An object marked with markAsUncloneable or
// markAsUntransferable is refused as node refuses it; the marks are the runtime's WeakSets
// (node_shared.marked_objects), standing in for node's private symbols. What kind of
// object a value is is told by calling the prototype methods that read its internal
// slots, as the JavaScript module did. Departure: node transfers a MessagePort and its
// other transferable host objects, which jsn does not have yet, so they are refused as
// any other object is. node-modules.zig evaluates the module by calling evaluate_clone
// here. docs/node-modules.md explains how native modules work.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const function = @import("../function.zig");
const iteration = @import("../iteration.zig");
const node_crypto = @import("node-crypto.zig");
const node_modules = @import("node-modules.zig");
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
// The error constructors whose name a cloned error keeps; any other name clones as Error.
//
const error_constructor_names = [_][]const u8{
    "Error", "EvalError", "RangeError", "ReferenceError",
    "SyntaxError", "TypeError", "URIError",
};

//
// Defines the structuredClone global, writable, enumerable and configurable, as node
// gives it, and fills the module's export. The dependencies are
// node:internal/globals/dom-exception and node:internal/errors, in that order.
//
pub fn evaluate_clone(rt: *Runtime, index: u64) Thrown!void {
    const state = try make_module_state(rt, index);
    const clone_function = node_shared.make_plain_function(
        rt,
        structured_clone,
        "structuredClone",
        1,
        state,
    );
    node_shared.define_global(rt, "structuredClone", clone_function, true);
    try node_modules.set_export(rt, index, "structuredClone", clone_function);
    assert(value_module.is_object(clone_function));
}

//
// Makes the shared state of the module: the DOMException and error constructors from its
// dependencies, the prototype getters the JavaScript module captured at its top level for
// telling what kind of object a value is, and the error constructors a cloned error
// keeps its name from.
//
pub fn make_module_state(rt: *Runtime, index: u64) Thrown!Value {
    const state = node_shared.make_state(rt);
    const dom_exception = try node_modules.dependency_export(rt, index, 0, "DOMException");
    node_shared.state_set(rt, state, "DOMException", dom_exception);
    const error_names = [_][]const u8{ "ERR_INVALID_ARG_TYPE", "ERR_MISSING_ARGS" };
    for (error_names) |name| {
        const constructor = try node_modules.dependency_export(rt, index, 1, name);
        node_shared.state_set(rt, state, name, constructor);
    }
    try capture_slot_getters(rt, state);
    const constructors = object.create_plain_object(rt);
    for (error_constructor_names) |name| {
        const constructor = try node_shared.read_global(rt, name);
        node_shared.define_data(rt, constructors, name, constructor, attribute.default_data);
    }
    node_shared.state_set(rt, state, "errorConstructors", constructors);
    assert(value_module.is_object(state));
    return state;
}

//
// Captures the prototype getters the JavaScript module read at its top level: the typed
// array tag, the byteLength getters of ArrayBuffer, SharedArrayBuffer and DataView, and
// the source and flags getters of RegExp. SharedArrayBuffer's is undefined when there is
// no such global, as the JavaScript left it.
//
pub fn capture_slot_getters(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    const uint8_array = try node_shared.read_global(rt, "Uint8Array");
    const uint8_prototype = try node_shared.property(rt, uint8_array, "prototype");
    const typed_array_prototype = try object.get_prototype_of(rt, uint8_prototype);
    const tag = try getter_of(rt, typed_array_prototype, "Symbol.toStringTag", true);
    node_shared.state_set(rt, state, "typedArrayTag", tag);
    const array_buffer = try node_shared.read_global(rt, "ArrayBuffer");
    const buffer_prototype = try node_shared.property(rt, array_buffer, "prototype");
    const buffer_length = try getter_of(rt, buffer_prototype, "byteLength", false);
    node_shared.state_set(rt, state, "arrayBufferByteLength", buffer_length);
    var shared_length = undefined_value;
    const shared = node_shared.read_global(rt, "SharedArrayBuffer") catch blk: {
        rt.pending_exception = undefined_value;
        break :blk undefined_value;
    };
    if (shared != undefined_value and node_shared.is_function_value(rt, shared)) {
        const shared_prototype = try node_shared.property(rt, shared, "prototype");
        shared_length = try getter_of(rt, shared_prototype, "byteLength", false);
    }
    node_shared.state_set(rt, state, "sharedArrayBufferByteLength", shared_length);
    const data_view = try node_shared.read_global(rt, "DataView");
    const view_prototype = try node_shared.property(rt, data_view, "prototype");
    const view_length = try getter_of(rt, view_prototype, "byteLength", false);
    node_shared.state_set(rt, state, "dataViewByteLength", view_length);
    const reg_exp = try node_shared.read_global(rt, "RegExp");
    const reg_exp_prototype = try node_shared.property(rt, reg_exp, "prototype");
    const source = try getter_of(rt, reg_exp_prototype, "source", false);
    node_shared.state_set(rt, state, "regExpSource", source);
    const flags = try getter_of(rt, reg_exp_prototype, "flags", false);
    node_shared.state_set(rt, state, "regExpFlags", flags);
}

//
// Returns the getter of property `name` of `prototype`, by its own property descriptor,
// as the JavaScript read it with Object.getOwnPropertyDescriptor. The typed array tag is
// keyed by Symbol.toStringTag, which `symbol_key` says.
//
pub fn getter_of(
    rt: *Runtime,
    prototype: Value,
    name: []const u8,
    symbol_key: bool,
) Thrown!Value {
    assert(name.len > 0);
    assert(value_module.is_object(prototype));
    var key = define.key_of(rt, name);
    if (symbol_key) {
        key = runtime_state.well_known_symbol(rt, .to_string_tag);
    }
    var descriptor: object.PropertyDescriptor = undefined;
    const found = try object.get_own_property(rt, prototype, key, &descriptor);
    assert(found);
    assert(object.is_accessor_descriptor(&descriptor));
    return descriptor.getter;
}

//
// Returns whether calling `method` on `value` works, which tells whether `value` has the
// internal slots the method reads, such as a Map's.
//
pub fn has_slots(rt: *Runtime, method: Value, value: Value) bool {
    assert(value_module.is_object(method));
    _ = function.call(rt, method, value, &.{}) catch {
        rt.pending_exception = undefined_value;
        return false;
    };
    return true;
}

//
// Returns the prototype method `name` of the global constructor `constructor_name`, read
// as the JavaScript read it at call time, such as Map.prototype.has.
//
pub fn prototype_method(
    rt: *Runtime,
    constructor_name: []const u8,
    name: []const u8,
) Thrown!Value {
    assert(constructor_name.len > 0);
    assert(name.len > 0);
    const constructor = try node_shared.read_global(rt, constructor_name);
    const prototype = try node_shared.property(rt, constructor, "prototype");
    return node_shared.property(rt, prototype, name);
}

//
// Makes the DataCloneError structuredClone throws for a value it cannot copy, with the
// text the JavaScript put before "could not be cloned.".
//
pub fn cannot_clone_error(rt: *Runtime, state: Value, text: Value) Thrown!Value {
    assert(value_module.is_string(text));
    const dom_exception = try node_shared.state_get(rt, state, "DOMException");
    const tail = node_shared.text_value(rt, " could not be cloned.");
    const message = try string.concat(rt, text, tail);
    const name = node_shared.text_value(rt, "DataCloneError");
    return node_shared.make_node_error(rt, dom_exception, &.{ message, name });
}

//
// Throws the DataCloneError for a value structuredClone cannot copy, named by `text`.
//
pub fn throw_cannot_clone(rt: *Runtime, state: Value, text: Value) Thrown {
    const error_value = try cannot_clone_error(rt, state, text);
    assert(value_module.is_object(error_value));
    return runtime_state.throw_value(rt, error_value);
}

//
// Throws the DataCloneError node's serializer delegate throws for an object marked with
// markAsUncloneable, whose transfer mode has lost kCloneable: "Cannot clone object of
// unsupported type.", node's clone_unsupported_type_str. V8 asks the delegate about a
// plain object (one made by a class or Object.create included) and an error before it
// reads any of their properties, and never about an array, a Date, a RegExp, a wrapped
// primitive, a buffer or view, a Map or a Set, which clone as ever when marked, as node
// v26 shows; clone_value and clone_object call this just before cloning one of the two.
//
pub fn check_cloneable(rt: *Runtime, state: Value, value: Value) Thrown!void {
    assert(value_module.is_object(value));
    if (!try node_shared.is_marked(rt, .uncloneable, value)) {
        return;
    }
    const text = node_shared.text_value(rt, "Cannot clone object of unsupported type.");
    return throw_data_clone(rt, state, text);
}

//
// Throws a DataCloneError DOMException with node's whole message `message`, as node's
// ThrowDataCloneException makes one.
//
pub fn throw_data_clone(rt: *Runtime, state: Value, message: Value) Thrown {
    assert(value_module.is_string(message));
    const dom_exception = try node_shared.state_get(rt, state, "DOMException");
    const name = node_shared.text_value(rt, "DataCloneError");
    return node_shared.throw_node_error(rt, dom_exception, &.{ message, name });
}

//
// Returns the name V8 gives an object it cannot clone: #<Name>, from its constructor, or
// #<Object> when the constructor has no usable name or reading it throws.
//
pub fn object_name(rt: *Runtime, value: Value) Thrown!Value {
    assert(value_module.is_object(value));
    var name = node_shared.text_value(rt, "Object");
    const constructor = node_shared.property(rt, value, "constructor") catch blk: {
        rt.pending_exception = undefined_value;
        break :blk undefined_value;
    };
    if (node_shared.is_function_value(rt, constructor)) {
        const given = node_shared.property(rt, constructor, "name") catch blk: {
            rt.pending_exception = undefined_value;
            break :blk undefined_value;
        };
        if (value_module.is_string(given) and string.length_of(given) > 0) {
            name = given;
        }
    }
    const head = node_shared.text_value(rt, "#<");
    const joined = try string.concat(rt, head, name);
    const full = try string.concat(rt, joined, node_shared.text_value(rt, ">"));
    assert(value_module.is_string(full));
    return full;
}

//
// Copies the own enumerable string-keyed properties of `source` onto `target`, each
// cloned, in the order Object.keys gives them.
//
pub fn copy_properties(
    rt: *Runtime,
    state: Value,
    source: Value,
    target: Value,
    memory: Value,
) Thrown!void {
    assert(value_module.is_object(source));
    assert(value_module.is_object(target));
    const object_constructor = try node_shared.read_global(rt, "Object");
    const keys = try node_shared.call_method(rt, object_constructor, "keys", &.{source});
    const length = try node_shared.array_length(rt, keys);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const key = try node_shared.array_at(rt, keys, index);
        const held = try object.get(rt, source, object.key_from_string(rt, key), source);
        const cloned = try clone_value(rt, state, held, memory);
        try object.set_property(rt, target, object.key_from_string(rt, key), cloned);
    }
}

//
// Clones `value` through the structured clone algorithm, remembering each object cloned
// in `memory` so cycles and shared references stay shared, and throws a DataCloneError
// for a value it cannot copy.
//
pub fn clone_value(rt: *Runtime, state: Value, value: Value, memory: Value) Thrown!Value {
    assert(value_module.is_object(state));
    assert(value_module.is_object(memory));
    if (value_module.is_symbol(value)) {
        return throw_cannot_clone(rt, state, try string_of_value(rt, value));
    }
    if (node_shared.is_function_value(rt, value)) {
        const to_string = try prototype_method(rt, "Function", "toString");
        const text = try function.call(rt, to_string, value, &.{});
        return throw_cannot_clone(rt, state, text);
    }
    if (!value_module.is_object(value)) {
        return value;
    }
    const seen = try node_shared.call_map(rt, memory, "get", &.{value});
    if (seen != undefined_value) {
        return seen;
    }
    if (try is_array_value(rt, value)) {
        return clone_array(rt, state, value, memory);
    }
    const copy = try clone_object(rt, state, value, memory);
    if (copy == undefined_value) {
        try check_cloneable(rt, state, value);
        return clone_plain_object(rt, state, value, memory);
    }
    _ = try node_shared.call_map(rt, memory, "set", &.{ value, copy });
    return copy;
}

//
// Returns whether `value` is an array, through Array.isArray read from the global Array,
// as the JavaScript called it.
//
pub fn is_array_value(rt: *Runtime, value: Value) Thrown!bool {
    const array_constructor = try node_shared.read_global(rt, "Array");
    const result = try node_shared.call_method(rt, array_constructor, "isArray", &.{value});
    return conversions.to_boolean(result);
}

//
// Returns the string String(value) gives, through the global String, for naming a symbol
// or a value in a DataCloneError.
//
pub fn string_of_value(rt: *Runtime, value: Value) Thrown!Value {
    const string_constructor = try node_shared.read_global(rt, "String");
    const text = try function.call(rt, string_constructor, undefined_value, &.{value});
    assert(value_module.is_string(text));
    return text;
}

//
// Clones an array: a new array of the same length holding its own enumerable properties
// cloned, holes kept as holes, remembered in `memory` before its elements are cloned so
// a cycle through it stays a cycle.
//
pub fn clone_array(
    rt: *Runtime,
    state: Value,
    value: Value,
    memory: Value,
) Thrown!Value {
    assert(value_module.is_object(value));
    const array_constructor = try node_shared.read_global(rt, "Array");
    const length = try node_shared.property(rt, value, "length");
    const copy = try function.construct(rt, array_constructor, &.{length}, array_constructor);
    _ = try node_shared.call_map(rt, memory, "set", &.{ value, copy });
    try copy_properties(rt, state, value, copy, memory);
    assert(value_module.is_object(copy));
    return copy;
}

//
// Clones a plain object: a new object with Object.prototype holding its own enumerable
// properties cloned, remembered in `memory` before they are cloned.
//
pub fn clone_plain_object(
    rt: *Runtime,
    state: Value,
    value: Value,
    memory: Value,
) Thrown!Value {
    assert(value_module.is_object(value));
    const copy = object.create_plain_object(rt);
    _ = try node_shared.call_map(rt, memory, "set", &.{ value, copy });
    try copy_properties(rt, state, value, copy, memory);
    assert(value_module.is_object(copy));
    return copy;
}

//
// Clones an object of a kind the algorithm copies as itself: a Date, RegExp, wrapped
// primitive, ArrayBuffer, SharedArrayBuffer, typed array, DataView, Map, Set or Error.
// Returns the copy, or undefined when `value` is none of those and the caller clones it
// as a plain object. Throws a DataCloneError for a WeakMap, WeakSet, WeakRef, Promise or
// wrapped symbol. Map, Set and Error copies are remembered in `memory` here, before
// their contents are cloned; the caller remembers the rest.
//
pub fn clone_object(
    rt: *Runtime,
    state: Value,
    value: Value,
    memory: Value,
) Thrown!Value {
    assert(value_module.is_object(value));
    const date_time = try prototype_method(rt, "Date", "getTime");
    if (has_slots(rt, date_time, value)) {
        const time = try function.call(rt, date_time, value, &.{});
        const date = try node_shared.read_global(rt, "Date");
        return function.construct(rt, date, &.{time}, date);
    }
    if (try is_reg_exp(rt, state, value)) {
        return clone_reg_exp(rt, state, value);
    }
    const wrapped = try clone_wrapped_primitive(rt, state, value);
    if (wrapped != undefined_value) {
        return wrapped;
    }
    const buffer = try clone_buffer(rt, state, value, memory);
    if (buffer != undefined_value) {
        return buffer;
    }
    const map_has = try prototype_method(rt, "Map", "has");
    if (has_slots(rt, map_has, value)) {
        return clone_map(rt, state, value, memory);
    }
    const set_has = try prototype_method(rt, "Set", "has");
    if (has_slots(rt, set_has, value)) {
        return clone_set(rt, state, value, memory);
    }
    const error_constructor = try node_shared.read_global(rt, "Error");
    const is_error = try node_shared.call_method(rt, error_constructor, "isError", &.{value});
    if (conversions.to_boolean(is_error)) {
        try check_cloneable(rt, state, value);
        return clone_error(rt, state, value, memory);
    }
    if (try cannot_clone_object(rt, value)) {
        return throw_cannot_clone(rt, state, try object_name(rt, value));
    }
    return undefined_value;
}

//
// Returns whether `value` is a RegExp the algorithm copies: it has the RegExp slots and
// is not RegExp.prototype itself, as the JavaScript checked.
//
pub fn is_reg_exp(rt: *Runtime, state: Value, value: Value) Thrown!bool {
    assert(value_module.is_object(value));
    const reg_exp = try node_shared.read_global(rt, "RegExp");
    const prototype = try node_shared.property(rt, reg_exp, "prototype");
    if (value == prototype) {
        return false;
    }
    const source = try node_shared.state_get(rt, state, "regExpSource");
    return has_slots(rt, source, value);
}

//
// Clones a RegExp from its source and flags, read through the captured getters.
//
pub fn clone_reg_exp(rt: *Runtime, state: Value, value: Value) Thrown!Value {
    assert(value_module.is_object(value));
    const source_getter = try node_shared.state_get(rt, state, "regExpSource");
    const source = try function.call(rt, source_getter, value, &.{});
    const flags_getter = try node_shared.state_get(rt, state, "regExpFlags");
    const flags = try function.call(rt, flags_getter, value, &.{});
    const reg_exp = try node_shared.read_global(rt, "RegExp");
    const copy = try function.construct(rt, reg_exp, &.{ source, flags }, reg_exp);
    assert(value_module.is_object(copy));
    return copy;
}

//
// Clones a wrapped primitive, a Boolean, Number, String or BigInt object, as Object of
// its primitive, and throws a DataCloneError for a wrapped symbol. Returns undefined when
// `value` wraps no primitive.
//
pub fn clone_wrapped_primitive(rt: *Runtime, state: Value, value: Value) Thrown!Value {
    assert(value_module.is_object(value));
    const names = [_][]const u8{ "Boolean", "Number", "String", "BigInt" };
    for (names) |name| {
        const value_of = try prototype_method(rt, name, "valueOf");
        if (has_slots(rt, value_of, value)) {
            const primitive = try function.call(rt, value_of, value, &.{});
            const object_constructor = try node_shared.read_global(rt, "Object");
            const copy = try function.call(
                rt,
                object_constructor,
                undefined_value,
                &.{primitive},
            );
            assert(value_module.is_object(copy));
            return copy;
        }
    }
    const symbol_value_of = try prototype_method(rt, "Symbol", "valueOf");
    if (has_slots(rt, symbol_value_of, value)) {
        const primitive = try function.call(rt, symbol_value_of, value, &.{});
        return throw_cannot_clone(rt, state, try string_of_value(rt, primitive));
    }
    return undefined_value;
}

//
// Clones an ArrayBuffer by slicing it, a SharedArrayBuffer as itself, a typed array or
// DataView over a cloned buffer, so views that shared a buffer share the copy. Returns
// undefined when `value` is none of those.
//
pub fn clone_buffer(
    rt: *Runtime,
    state: Value,
    value: Value,
    memory: Value,
) Thrown!Value {
    assert(value_module.is_object(value));
    const buffer_length = try node_shared.state_get(rt, state, "arrayBufferByteLength");
    if (has_slots(rt, buffer_length, value)) {
        const zero = value_module.from_number(0);
        return node_shared.call_method(rt, value, "slice", &.{zero});
    }
    const shared_length = try node_shared.state_get(rt, state, "sharedArrayBufferByteLength");
    if (shared_length != undefined_value and has_slots(rt, shared_length, value)) {
        return value;
    }
    const tag_getter = try node_shared.state_get(rt, state, "typedArrayTag");
    const tag = try function.call(rt, tag_getter, value, &.{});
    if (tag != undefined_value) {
        return clone_typed_array(rt, state, value, memory, tag);
    }
    const view_length = try node_shared.state_get(rt, state, "dataViewByteLength");
    if (has_slots(rt, view_length, value)) {
        const held_buffer = try node_shared.property(rt, value, "buffer");
        const buffer = try clone_value(rt, state, held_buffer, memory);
        const offset = try node_shared.property(rt, value, "byteOffset");
        const length = try node_shared.property(rt, value, "byteLength");
        const data_view = try node_shared.read_global(rt, "DataView");
        const copy = try function.construct(
            rt,
            data_view,
            &.{ buffer, offset, length },
            data_view,
        );
        assert(value_module.is_object(copy));
        return copy;
    }
    return undefined_value;
}

//
// Clones a typed array whose tag names its constructor on the global object, over a
// cloned buffer at the same offset and length, as the JavaScript made it.
//
pub fn clone_typed_array(
    rt: *Runtime,
    state: Value,
    value: Value,
    memory: Value,
    tag: Value,
) Thrown!Value {
    assert(value_module.is_object(value));
    assert(value_module.is_string(tag));
    const global = runtime_state.intrinsic(rt, .global_object);
    const constructor = try object.get(rt, global, object.key_from_string(rt, tag), global);
    const held_buffer = try node_shared.property(rt, value, "buffer");
    const buffer = try clone_value(rt, state, held_buffer, memory);
    const offset = try node_shared.property(rt, value, "byteOffset");
    const length = try node_shared.property(rt, value, "length");
    const copy = try function.construct(
        rt,
        constructor,
        &.{ buffer, offset, length },
        constructor,
    );
    assert(value_module.is_object(copy));
    return copy;
}

//
// Clones a Map: a new Map holding each key and entry cloned, remembered in `memory`
// before its entries are cloned so a cycle through it stays a cycle.
//
pub fn clone_map(rt: *Runtime, state: Value, value: Value, memory: Value) Thrown!Value {
    assert(value_module.is_object(value));
    const map_constructor = try node_shared.read_global(rt, "Map");
    const copy = try function.construct(rt, map_constructor, &.{}, map_constructor);
    _ = try node_shared.call_map(rt, memory, "set", &.{ value, copy });
    const entries = try prototype_method(rt, "Map", "entries");
    const iterator = try function.call(rt, entries, value, &.{});
    const record = try iteration.get_iterator(rt, iterator, false);
    while (true) {
        const pair = try iteration.step(rt, record);
        if (pair == value_module.empty_value) {
            break;
        }
        const key = try clone_value(rt, state, try node_shared.array_at(rt, pair, 0), memory);
        const entry = try clone_value(rt, state, try node_shared.array_at(rt, pair, 1), memory);
        _ = try node_shared.call_map(rt, copy, "set", &.{ key, entry });
    }
    assert(value_module.is_object(copy));
    return copy;
}

//
// Clones a Set: a new Set holding each entry cloned, remembered in `memory` before its
// entries are cloned.
//
pub fn clone_set(rt: *Runtime, state: Value, value: Value, memory: Value) Thrown!Value {
    assert(value_module.is_object(value));
    const set_constructor = try node_shared.read_global(rt, "Set");
    const copy = try function.construct(rt, set_constructor, &.{}, set_constructor);
    _ = try node_shared.call_map(rt, memory, "set", &.{ value, copy });
    const values = try prototype_method(rt, "Set", "values");
    const iterator = try function.call(rt, values, value, &.{});
    const record = try iteration.get_iterator(rt, iterator, false);
    while (true) {
        const entry = try iteration.step(rt, record);
        if (entry == value_module.empty_value) {
            break;
        }
        const cloned = try clone_value(rt, state, entry, memory);
        _ = try node_shared.call_method(rt, copy, "add", &.{cloned});
    }
    assert(value_module.is_object(copy));
    return copy;
}

//
// Returns whether `value` is an object the algorithm cannot copy: a WeakMap, WeakSet,
// WeakRef or Promise, told by their prototype methods and Object.prototype.toString as
// the JavaScript told them.
//
pub fn cannot_clone_object(rt: *Runtime, value: Value) Thrown!bool {
    assert(value_module.is_object(value));
    const weak_map_has = try prototype_method(rt, "WeakMap", "has");
    if (has_slots(rt, weak_map_has, value)) {
        return true;
    }
    const weak_set_has = try prototype_method(rt, "WeakSet", "has");
    if (has_slots(rt, weak_set_has, value)) {
        return true;
    }
    const deref = try prototype_method(rt, "WeakRef", "deref");
    if (has_slots(rt, deref, value)) {
        return true;
    }
    const to_string = try prototype_method(rt, "Object", "toString");
    const tag = try function.call(rt, to_string, value, &.{});
    return string.equals_latin1(rt, tag, "[object Promise]");
}

//
// Clones an error: its name when it is a built-in error's, its own message, its stack and
// its cause, remembered in `memory` before the cause is cloned.
//
pub fn clone_error(rt: *Runtime, state: Value, value: Value, memory: Value) Thrown!Value {
    assert(value_module.is_object(value));
    const name = try node_shared.property(rt, value, "name");
    const constructor = try error_constructor_of(rt, state, name);
    const message = try own_message(rt, value);
    var copy: Value = undefined;
    if (message != undefined_value) {
        const text = try node_shared.to_string_value(rt, message);
        copy = try function.construct(rt, constructor, &.{text}, constructor);
    } else {
        copy = try function.construct(rt, constructor, &.{}, constructor);
    }
    _ = try node_shared.call_map(rt, memory, "set", &.{ value, copy });
    const stack = try node_shared.property(rt, value, "stack");
    if (value_module.is_string(stack)) {
        const attributes = attribute.writable | attribute.configurable;
        node_shared.define_data(rt, copy, "stack", stack, attributes);
    }
    const object_constructor = try node_shared.read_global(rt, "Object");
    const cause_name = node_shared.text_value(rt, "cause");
    const has_cause = try node_shared.call_method(
        rt,
        object_constructor,
        "hasOwn",
        &.{ value, cause_name },
    );
    if (conversions.to_boolean(has_cause)) {
        const cause = try node_shared.property(rt, value, "cause");
        const cloned = try clone_value(rt, state, cause, memory);
        const attributes = attribute.writable | attribute.configurable;
        node_shared.define_data(rt, copy, "cause", cloned, attributes);
    }
    assert(value_module.is_object(copy));
    return copy;
}

//
// Returns the constructor a cloned error with name `name` is made with: the built-in
// error constructor of that name, or Error for any other name, as the JavaScript chose
// from its table with Object.hasOwn.
//
pub fn error_constructor_of(rt: *Runtime, state: Value, name: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const constructors = try node_shared.state_get(rt, state, "errorConstructors");
    const object_constructor = try node_shared.read_global(rt, "Object");
    const known = try node_shared.call_method(
        rt,
        object_constructor,
        "hasOwn",
        &.{ constructors, name },
    );
    if (conversions.to_boolean(known)) {
        const key = try conversions.to_property_key(rt, name);
        return object.get(rt, constructors, key, constructors);
    }
    return node_shared.read_global(rt, "Error");
}

//
// Returns the own message value of an error, or undefined when it has no own message
// data property, as the JavaScript read its descriptor.
//
pub fn own_message(rt: *Runtime, value: Value) Thrown!Value {
    assert(value_module.is_object(value));
    const object_constructor = try node_shared.read_global(rt, "Object");
    const name = node_shared.text_value(rt, "message");
    const descriptor = try node_shared.call_method(
        rt,
        object_constructor,
        "getOwnPropertyDescriptor",
        &.{ value, name },
    );
    if (descriptor == undefined_value) {
        return undefined_value;
    }
    const value_name = node_shared.text_value(rt, "value");
    const has_value = try object.has_property(rt, descriptor, define.key_of(rt, "value"));
    _ = value_name;
    if (!has_value) {
        return undefined_value;
    }
    return node_shared.property(rt, descriptor, "value");
}

//
// structuredClone(value, options): a deep copy of `value`, with the ArrayBuffers in
// options.transfer moved rather than copied. No argument throws node's ERR_MISSING_ARGS
// with node's whole message, and options that is not an object throws
// ERR_INVALID_ARG_TYPE.
//
pub fn structured_clone(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    if (call.arguments.len == 0) {
        const constructor = try node_shared.state_get(rt, state, "ERR_MISSING_ARGS");
        const message = node_shared.text_value(rt, "The value argument must be specified");
        return node_shared.throw_node_error(rt, constructor, &.{message});
    }
    const options = argument(call, 1);
    if (options != undefined_value and options != value_module.null_value) {
        if (!node_shared.has_object_type(options)) {
            const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE");
            const name = node_shared.text_value(rt, "options");
            const kind = node_shared.text_value(rt, "Object");
            return node_shared.throw_node_error(rt, constructor, &.{ name, kind, options });
        }
    }
    const map_constructor = try node_shared.read_global(rt, "Map");
    const memory = try function.construct(rt, map_constructor, &.{}, map_constructor);
    var transfer = undefined_value;
    if (options != undefined_value and options != value_module.null_value) {
        transfer = try node_shared.property(rt, options, "transfer");
    }
    if (transfer != undefined_value) {
        const list = try transfer_sequence(rt, state, transfer);
        try move_transferred(rt, state, list, memory);
    }
    const cloned = try clone_value(rt, state, argument(call, 0), memory);
    return node_shared.finish_construct(made, cloned);
}

//
// Converts the transfer option as node's StructuredClone converts it, a WebIDL
// sequence<object>: an array of the values its iterator gives, read before any is checked
// further. A value that is not an object with a Symbol.iterator method throws node's
// ERR_INVALID_ARG_TYPE "Failed to execute 'structuredClone': transfer in Options cannot be
// converted to sequence.", and an entry that is not an object throws "... transfer in
// Options[i] is not an object.", naming its index.
//
pub fn transfer_sequence(rt: *Runtime, state: Value, transfer: Value) Thrown!Value {
    assert(value_module.is_object(state));
    if (!value_module.is_object(transfer)) {
        return throw_transfer_type_error(rt, state, "Failed to execute 'structuredClone': transfer in Options cannot be converted to sequence.");
    }
    const iterator_key = runtime_state.well_known_symbol(rt, .iterator);
    const iterator_method = try object.get(rt, transfer, iterator_key, transfer);
    if (!node_shared.is_function_value(rt, iterator_method)) {
        return throw_transfer_type_error(rt, state, "Failed to execute 'structuredClone': transfer in Options cannot be converted to sequence.");
    }
    const list = node_shared.make_array(rt);
    const record = try iteration.get_iterator(rt, transfer, false);
    while (true) {
        const item = try iteration.step(rt, record);
        if (item == value_module.empty_value) {
            break;
        }
        if (!value_module.is_object(item)) {
            const index = try node_shared.array_length(rt, list);
            var buffer: [128]u8 = undefined;
            const message = std.fmt.bufPrint(&buffer, "Failed to execute 'structuredClone': transfer in Options[{d}] is not an object.", .{index}) catch unreachable;
            return throw_transfer_type_error(rt, state, message);
        }
        _ = try node_shared.array_push(rt, list, item);
    }
    return list;
}

//
// Throws node's C++ ERR_INVALID_ARG_TYPE, a TypeError with code ERR_INVALID_ARG_TYPE and
// node's whole message `message`, for a transfer option it cannot read.
//
pub fn throw_transfer_type_error(rt: *Runtime, state: Value, message: []const u8) Thrown {
    assert(value_module.is_object(state));
    assert(message.len > 0);
    return node_crypto.throw_coded_error(rt, "TypeError", "ERR_INVALID_ARG_TYPE", message);
}

//
// Moves the ArrayBuffers of the transfer list `list`, an array, into `memory`, each
// mapped to the buffer its transfer() gives, so the clone holds their bytes and the
// originals are left detached. Every entry is checked first, in order, as node's
// Message::Serialize checks them, so a refused entry leaves every buffer as it was.
//
pub fn move_transferred(
    rt: *Runtime,
    state: Value,
    list: Value,
    memory: Value,
) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(memory));
    const moved = node_shared.make_array(rt);
    const count = try node_shared.array_length(rt, list);
    var at: u64 = 0;
    while (at < count) : (at += 1) {
        const item = try node_shared.array_at(rt, list, at);
        try check_transferred(rt, state, item, moved);
        _ = try node_shared.array_push(rt, moved, item);
    }
    const length = try node_shared.array_length(rt, moved);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const item = try node_shared.array_at(rt, moved, index);
        const transferred = try node_shared.call_method(rt, item, "transfer", &.{});
        _ = try node_shared.call_map(rt, memory, "set", &.{ item, transferred });
    }
}

//
// Checks one entry of a transfer list as node's Message::Serialize does, in its order: a
// value that is not an object, "Found invalid value in transferList." (node's
// ERR_INVALID_TRANSFER_OBJECT, a DataCloneError); an object marked with
// markAsUntransferable, "Cannot transfer object of unsupported type."; for an
// ArrayBuffer, a detached one, the same, and one listed before, "Transfer list contains
// duplicate ArrayBuffer". Any other object is "Found invalid value in transferList.":
// node also transfers a MessagePort and the other transferable host objects, which jsn
// does not have yet, as docs/node-modules.md says.
//
pub fn check_transferred(
    rt: *Runtime,
    state: Value,
    item: Value,
    moved: Value,
) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(moved));
    if (!value_module.is_object(item)) {
        return throw_data_clone(rt, state, node_shared.text_value(rt, "Found invalid value in transferList."));
    }
    if (try node_shared.is_marked(rt, .untransferable, item)) {
        return throw_data_clone(rt, state, node_shared.text_value(rt, "Cannot transfer object of unsupported type."));
    }
    const buffer_length = try node_shared.state_get(rt, state, "arrayBufferByteLength");
    if (!has_slots(rt, buffer_length, item)) {
        return throw_data_clone(rt, state, node_shared.text_value(rt, "Found invalid value in transferList."));
    }
    const array_buffer = try node_shared.read_global(rt, "ArrayBuffer");
    const buffer_prototype = try node_shared.property(rt, array_buffer, "prototype");
    const detached_getter = try getter_of(rt, buffer_prototype, "detached", false);
    const detached = try function.call(rt, detached_getter, item, &.{});
    if (conversions.to_boolean(detached)) {
        return throw_data_clone(rt, state, node_shared.text_value(rt, "Cannot transfer object of unsupported type."));
    }
    const includes = try node_shared.call_method(rt, moved, "includes", &.{item});
    if (conversions.to_boolean(includes)) {
        return throw_data_clone(rt, state, node_shared.text_value(rt, "Transfer list contains duplicate ArrayBuffer"));
    }
}

//
// Clones `value` as node's MessagePort::PostMessage serializes a message: the transfer
// list `list`, an array or undefined, is checked and its ArrayBuffers moved, without the
// sequence conversion structuredClone's option goes through, so an entry that is not an
// object is node's "Found invalid value in transferList.". `clone` is the structuredClone
// function, whose first slot holds this module's state; node:internal/globals/messaging
// calls this for postMessage.
//
pub fn clone_for_message(rt: *Runtime, clone: Value, value: Value, list: Value) Thrown!Value {
    const state = define.slots_of(clone)[0];
    assert(value_module.is_object(state));
    const map_constructor = try node_shared.read_global(rt, "Map");
    const memory = try function.construct(rt, map_constructor, &.{}, map_constructor);
    if (list != undefined_value) {
        try move_transferred(rt, state, list, memory);
    }
    return clone_value(rt, state, value, memory);
}

test {
    _ = @import("node-clone.test.zig");
}
