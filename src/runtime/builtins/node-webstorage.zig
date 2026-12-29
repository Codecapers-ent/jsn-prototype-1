//
// Implements node:internal/globals/webstorage in Zig: the Storage class and the sessionStorage
// and localStorage globals, node's Web Storage, from lib/internal/webstorage.js, the global
// accessors lib/internal/process/pre_execution.js defines, and src/node_webstorage.cc, which
// holds the items in an SQLite table and gives each Storage V8 property interceptors.
//
// A Storage is an exotic object of class web_storage (object-layout.zig), so the internal
// methods in object.zig call the functions here for it, through `operations`, as V8 calls the interceptors node
// registers: reading a property that the prototype chain does not have reads the item of that
// name, assigning, defining with a value and deleting always store or remove an item, `in`
// and getOwnPropertyDescriptor find the items, and its own keys are the item keys. Symbol
// keys are kept apart in a Map, as node keeps them, and are not items. The object's own
// property table stays empty, and it cannot be made non-extensible, as V8 refuses for an
// object with interceptors.
//
// Node keeps the items in an in-memory SQLite database for sessionStorage. jsn keeps them in
// a sorted list of keys and a Map of values, which gives what node's queries give: keys in
// the order of the table's key index, which compares the UTF-16LE bytes of each key, and the
// same 10 MiB quota over the UTF-16 bytes of every key and value, past which storing throws
// a QuotaExceededError and changes nothing, as node's triggers abort the statement.
// localStorage needs node's --localstorage-file option, which a jsn program has no way to
// give, so it is undefined and warns once when read, as node's is without the option.
// node-modules.zig evaluates the module by calling evaluate_webstorage here.
// docs/node-modules.md explains how native modules work.
//

const std = @import("std");
const builtin = @import("builtin");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const node_crypto = @import("node-crypto.zig");
const node_modules = @import("node-modules.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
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
const null_value = value_module.null_value;

//
// The most bytes the keys and values of one Storage may hold, node's max_size of 10 MiB.
//
pub const max_size: f64 = 10485760;

//
// The location node opens sessionStorage's database at, an in-memory database.
//
pub const in_memory_path = ":memory:";

//
// A Storage: an object of class web_storage holding the store its items are kept in.
//
pub const StorageObject = extern struct {
    object: object_layout.Object,

    //
    // A null-prototype object holding the sorted keys, the Map of values, the Map of symbol
    // keys, the total size and the module state, which the garbage collector reaches through
    // this field as it scans the object's words.
    //
    store: Value,
};

//
// Defines the Storage global, writable, not enumerable and configurable, sessionStorage as
// an enumerable accessor that a program can replace, and localStorage as a non-enumerable
// accessor, as node defines them, and fills the module's export. The dependencies are
// node:internal/globals/dom-exception.
//
pub fn evaluate_webstorage(rt: *Runtime, index: u64) Thrown!void {
    const state = node_shared.make_state(rt);
    const quota = try node_modules.dependency_export(rt, index, 0, "QuotaExceededError");
    node_shared.state_set(rt, state, "QuotaExceededError", quota);
    const symbol_constructor = try node_shared.read_global(rt, "Symbol");
    const description = node_shared.text_value(rt, "kConstructorKey");
    const key = try function.call(rt, symbol_constructor, undefined_value, &.{description});
    node_shared.state_set(rt, state, "kConstructorKey", key);
    node_shared.state_set(rt, state, "localStorageWarned", value_module.false_value);
    const storage = try create_storage_class(rt, state);
    node_shared.state_set(rt, state, "Storage", storage);
    node_shared.define_global(rt, "Storage", storage, false);
    const global = runtime_state.intrinsic(rt, .global_object);
    define_global_accessor(rt, global, "localStorage", "get", "set", local_storage_getter, local_storage_setter, state, false);
    define_global_accessor(
        rt,
        global,
        "sessionStorage",
        "get sessionStorage",
        "set sessionStorage",
        session_storage_getter,
        session_storage_setter,
        state,
        true,
    );
    try node_modules.set_export(rt, index, "Storage", storage);
}

//
// Defines an accessor on the global object, configurable and enumerable when `enumerable`
// is set, whose getter and setter are named `getter_name` and `setter_name` and hold the
// module state in their first slot.
//
pub fn define_global_accessor(
    rt: *Runtime,
    global: Value,
    name: []const u8,
    getter_name: []const u8,
    setter_name: []const u8,
    comptime getter: define.NativeBody,
    comptime setter: define.NativeBody,
    state: Value,
    enumerable: bool,
) void {
    assert(value_module.is_object(global));
    const get_function = define.create_function(rt, getter, node_shared.text_value(rt, getter_name), 0);
    define.slots_of(get_function)[0] = state;
    const set_function = define.create_function(rt, setter, node_shared.text_value(rt, setter_name), 1);
    define.slots_of(set_function)[0] = state;
    var attributes = attribute.configurable;
    if (enumerable) {
        attributes |= attribute.enumerable;
    }
    object.define_accessor_with_attributes(rt, global, define.key_of(rt, name), get_function, set_function, attributes);
}

//
// Makes the Storage class as node's C++ template makes it: a constructor of length 0 whose
// prototype has the enumerable length getter, which is anonymous and not configurable, and
// the enumerable clear, getItem, key, removeItem and setItem methods of length 0, with the
// prototype's constructor after them and no Symbol.toStringTag.
//
pub fn create_storage_class(rt: *Runtime, state: Value) Thrown!Value {
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    const prototype = object.create_object(rt, object_prototype);
    const constructor = node_shared.create_class(rt, construct_storage, "Storage", 0, prototype, 0, state);
    const constructor_key = runtime_state.name_value(rt, .constructor);
    _ = try object.delete(rt, prototype, constructor_key);
    const length = define.create_function(rt, length_getter, node_shared.text_value(rt, ""), 0);
    object.define_accessor_with_attributes(
        rt,
        prototype,
        define.key_of(rt, "length"),
        length,
        undefined_value,
        attribute.enumerable,
    );
    node_shared.define_kept_method(rt, prototype, "clear", clear_body, 0, state, true, @src());
    node_shared.define_kept_method(rt, prototype, "getItem", get_item_body, 0, state, true, @src());
    node_shared.define_kept_method(rt, prototype, "key", key_body, 0, state, true, @src());
    node_shared.define_kept_method(rt, prototype, "removeItem", remove_item_body, 0, state, true, @src());
    node_shared.define_kept_method(rt, prototype, "setItem", set_item_body, 0, state, true, @src());
    object.define_builtin_property(rt, prototype, constructor_key, constructor);
    return constructor;
}

//
// new Storage(key, location): node's Storage::New. Only the module's own constructor key
// makes one; anything else throws node's ERR_ILLEGAL_CONSTRUCTOR, with or without new.
//
pub fn construct_storage(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const key = try node_shared.state_get(rt, state, "kConstructorKey");
    if (argument(call, 0) != key) {
        return node_crypto.throw_coded_error(rt, "Error", "ERR_ILLEGAL_CONSTRUCTOR", "Illegal constructor");
    }
    assert(call.new_target != undefined_value);
    assert(value_module.is_string(argument(call, 1)));
    const constructor = try node_shared.state_get(rt, state, "Storage");
    const fallback = try node_shared.property(rt, constructor, "prototype");
    const prototype = try node_shared.prototype_from_new_target(rt, call, fallback);
    return create_storage(rt, state, prototype);
}

//
// Makes a Storage with `prototype` and an empty store.
//
pub fn create_storage(rt: *Runtime, state: Value, prototype: Value) Thrown!Value {
    const store = node_shared.make_state(rt);
    node_shared.state_set(rt, store, "keys", node_shared.make_array(rt));
    node_shared.state_set(rt, store, "values", try node_shared.make_map(rt));
    node_shared.state_set(rt, store, "symbols", try node_shared.make_map(rt));
    node_shared.state_set(rt, store, "size", value_module.from_number(0));
    node_shared.state_set(rt, store, "state", state);
    // Keeps the internal methods wherever the linker keeps create_storage.
    std.mem.doNotOptimizeAway(&kept_operations);
    const made = object.allocate_object(rt, StorageObject, .web_storage, prototype);
    made.store = store;
    return object_layout.value_of_object(&made.object);
}

//
// A Storage's internal methods, which the object operations in object.zig call through
// `operations` when they meet a Storage.
//
pub const Operations = struct {
    get_own_property: @TypeOf(&get_own_property),
    define_own_property: @TypeOf(&define_own_property),
    has_property: @TypeOf(&has_property),
    get: @TypeOf(&get),
    set: @TypeOf(&set),
    delete: @TypeOf(&delete),
    own_property_keys: @TypeOf(&own_property_keys),
};

//
// The internal methods, which create_storage keeps: an executable makes a Storage only when it
// holds create_storage, which a program that reads Storage, sessionStorage or localStorage
// reaches through this module, and only then holds these methods and what they read, such as
// the store's Map and the string conversion of a key. Before, every property lookup reached
// them, which put about 32 KB in hello world (docs/tree-shaking.md).
//
const kept_operations: Operations = .{
    .get_own_property = &get_own_property,
    .define_own_property = &define_own_property,
    .has_property = &has_property,
    .get = &get,
    .set = &set,
    .delete = &delete,
    .own_property_keys = &own_property_keys,
};

//
// The internal methods, for the object operations to call, in a section whose references keep
// nothing in the runtime package, so the slot is null when the executable holds no
// create_storage, and then no Storage exists. A var, so the compiler cannot read the value it
// starts with in its place.
//
pub var operations: ?*const Operations linksection(operations_section) = &kept_operations;

//
// The section of `operations`, one whose name the runtime packer reads as holding references
// that keep nothing (docs/tree-shaking.md).
//
const operations_section = if (builtin.os.tag == .freestanding) ".data.rel.ro.jsn_weak.web_storage" else switch (builtin.object_format) {
    .macho => "__DATA,__data",
    .coff => ".data",
    else => ".data",
};

//
// The internal methods, which exist whenever a Storage does.
//
pub fn ops() *const Operations {
    // Read through a volatile pointer, so the optimizer cannot put the value the slot starts
    // with in its place.
    const slot: *const volatile ?*const Operations = &operations;
    return slot.*.?;
}

//
// Returns whether `value` is a Storage.
//
pub fn is_storage(value: Value) bool {
    return value_module.is_object(value) and object_layout.class_of(value) == .web_storage;
}

//
// Returns the store of the Storage `holder`.
//
pub fn store_of(holder: Value) Value {
    assert(is_storage(holder));
    const made = object_layout.layout_of(StorageObject, holder);
    assert(value_module.is_object(made.store));
    return made.store;
}

//
// Returns the Storage `this` of a method call, or throws V8's "Illegal invocation" TypeError
// when it is not one, as the signature node gives each method checks.
//
pub fn holder_of_call(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (!is_storage(call.this)) {
        return errors.throw_type_error(rt, "Illegal invocation");
    }
    return call.this;
}

//
// Throws node's ERR_MISSING_ARGS for a Storage method called with too few arguments.
//
pub fn throw_missing(rt: *Runtime, message: []const u8) Thrown {
    return node_crypto.throw_coded_error(rt, "TypeError", "ERR_MISSING_ARGS", message);
}

//
// Returns how many items the Storage `holder` holds.
//
pub fn item_count(rt: *Runtime, holder: Value) Thrown!u64 {
    const keys = try node_shared.state_get(rt, store_of(holder), "keys");
    return node_shared.array_length(rt, keys);
}

//
// Returns the string a property key names an item by: the key itself, or an array index's
// decimal string, as node's indexed interceptors turn the index into a name.
//
pub fn item_name(rt: *Runtime, key: Value) Thrown!Value {
    assert(!value_module.is_symbol(key));
    if (value_module.is_string(key)) {
        return key;
    }
    return conversions.to_string(rt, key);
}

//
// Compares two keys as SQLite compares their UTF-16LE bytes: unit by unit, each by its low
// byte then its high byte, and a shorter key first when one is the other's start.
//
pub fn compare_keys(rt: *Runtime, left: Value, right: Value) std.math.Order {
    const left_units = string.units_of(rt, left);
    const right_units = string.units_of(rt, right);
    const left_length = string.units_length(left_units);
    const right_length = string.units_length(right_units);
    var index: usize = 0;
    while (index < left_length and index < right_length) : (index += 1) {
        const left_unit = string.unit_at(left_units, index);
        const right_unit = string.unit_at(right_units, index);
        const low = std.math.order(left_unit & 0xff, right_unit & 0xff);
        if (low != .eq) {
            return low;
        }
        const high = std.math.order(left_unit >> 8, right_unit >> 8);
        if (high != .eq) {
            return high;
        }
    }
    return std.math.order(left_length, right_length);
}

//
// Returns the position at which `name` is in the sorted keys of `store`, or would be added.
//
pub fn key_position(rt: *Runtime, keys: Value, name: Value) Thrown!u64 {
    var low: u64 = 0;
    var high = try node_shared.array_length(rt, keys);
    while (low < high) {
        const middle = low + (high - low) / 2;
        const held = try node_shared.array_at(rt, keys, middle);
        if (compare_keys(rt, held, name) == .lt) {
            low = middle + 1;
        } else {
            high = middle;
        }
    }
    return low;
}

//
// Storage::Load: the value of the item `key` names, or null when there is none; a symbol
// key gives the value its Map holds, or undefined.
//
pub fn load(rt: *Runtime, holder: Value, key: Value) Thrown!Value {
    const store = store_of(holder);
    if (value_module.is_symbol(key)) {
        const symbols = try node_shared.state_get(rt, store, "symbols");
        return node_shared.call_map(rt, symbols, "get", &.{key});
    }
    const values = try node_shared.state_get(rt, store, "values");
    const name = try item_name(rt, key);
    const found = try node_shared.call_map(rt, values, "get", &.{name});
    if (found == undefined_value) {
        return null_value;
    }
    return found;
}

//
// Storage::LoadKey: the key at `position` in the table's key order, or null past the end.
//
pub fn load_key(rt: *Runtime, holder: Value, position: u64) Thrown!Value {
    const keys = try node_shared.state_get(rt, store_of(holder), "keys");
    if (position >= try node_shared.array_length(rt, keys)) {
        return null_value;
    }
    return node_shared.array_at(rt, keys, position);
}

//
// Storage::Store: sets item `key` to `value` converted to a string, or keeps a symbol key's
// value in its Map. A store that would take the keys and values past the quota throws a
// QuotaExceededError and changes nothing.
//
pub fn store_item(rt: *Runtime, holder: Value, key: Value, value: Value) Thrown!void {
    const store = store_of(holder);
    if (value_module.is_symbol(key)) {
        const symbols = try node_shared.state_get(rt, store, "symbols");
        _ = try node_shared.call_map(rt, symbols, "set", &.{ key, value });
        return;
    }
    const text = try conversions.to_string(rt, value);
    const name = try item_name(rt, key);
    const values = try node_shared.state_get(rt, store, "values");
    const held = try node_shared.call_map(rt, values, "get", &.{name});
    const size = value_module.to_number_unchecked(try node_shared.state_get(rt, store, "size"));
    const name_bytes: f64 = @floatFromInt(2 * @as(u64, string.length_of(name)));
    const value_bytes: f64 = @floatFromInt(2 * @as(u64, string.length_of(text)));
    var new_size = size + name_bytes + value_bytes;
    if (held != undefined_value) {
        new_size -= name_bytes + @as(f64, @floatFromInt(2 * @as(u64, string.length_of(held))));
    }
    if (new_size > max_size) {
        const state = try node_shared.state_get(rt, store, "state");
        const quota = try node_shared.state_get(rt, state, "QuotaExceededError");
        const message = node_shared.text_value(rt, "Setting the value exceeded the quota");
        return node_shared.throw_node_error(rt, quota, &.{message});
    }
    if (held == undefined_value) {
        const keys = try node_shared.state_get(rt, store, "keys");
        const position = try key_position(rt, keys, name);
        try insert_at(rt, keys, position, name);
    }
    _ = try node_shared.call_map(rt, values, "set", &.{ name, text });
    node_shared.state_set(rt, store, "size", value_module.from_number(new_size));
}

//
// Inserts `value` into the array `list` at `position`, moving the elements after it up one.
//
pub fn insert_at(rt: *Runtime, list: Value, position: u64, value: Value) Thrown!void {
    var at = try node_shared.array_length(rt, list);
    while (at > position) : (at -= 1) {
        try node_shared.array_set(rt, list, at, try node_shared.array_at(rt, list, at - 1));
    }
    try node_shared.array_set(rt, list, position, value);
}

//
// Storage::Remove: removes item `key`, or a symbol key's value, when there is one.
//
pub fn remove(rt: *Runtime, holder: Value, key: Value) Thrown!void {
    const store = store_of(holder);
    if (value_module.is_symbol(key)) {
        const symbols = try node_shared.state_get(rt, store, "symbols");
        _ = try node_shared.call_map(rt, symbols, "delete", &.{key});
        return;
    }
    const name = try item_name(rt, key);
    const values = try node_shared.state_get(rt, store, "values");
    const held = try node_shared.call_map(rt, values, "get", &.{name});
    if (held == undefined_value) {
        return;
    }
    _ = try node_shared.call_map(rt, values, "delete", &.{name});
    const keys = try node_shared.state_get(rt, store, "keys");
    _ = try node_shared.array_remove_at(rt, keys, try key_position(rt, keys, name));
    const size = value_module.to_number_unchecked(try node_shared.state_get(rt, store, "size"));
    const bytes: f64 = @floatFromInt(2 * (@as(u64, string.length_of(name)) + string.length_of(held)));
    node_shared.state_set(rt, store, "size", value_module.from_number(size - bytes));
}

//
// Storage::Clear: removes every item. Symbol keys stay, as node's DELETE leaves them.
//
pub fn clear_items(rt: *Runtime, holder: Value) Thrown!void {
    const store = store_of(holder);
    node_shared.state_set(rt, store, "keys", node_shared.make_array(rt));
    _ = try node_shared.call_map(rt, try node_shared.state_get(rt, store, "values"), "clear", &.{});
    node_shared.state_set(rt, store, "size", value_module.from_number(0));
}

//
// ShouldIntercept: whether the interceptors answer for `key`, which they do unless the
// Storage's prototype chain has a property of that name.
//
pub fn should_intercept(rt: *Runtime, holder: Value, key: Value) Thrown!bool {
    const prototype = try object.get_prototype_of(rt, holder);
    if (!value_module.is_object(prototype)) {
        return true;
    }
    return !try object.has_property(rt, prototype, key);
}

//
// [[GetOwnProperty]] of a Storage, as V8 answers it through the query and getter
// interceptors: an item, or a symbol key, is a writable, enumerable, configurable data
// property unless the prototype chain has the name; there is no other own property.
//
pub fn get_own_property(rt: *Runtime, holder: Value, key: Value, descriptor: *object.PropertyDescriptor) Thrown!bool {
    if (!try should_intercept(rt, holder, key)) {
        return false;
    }
    const value = try load(rt, holder, key);
    if (value == null_value) {
        return false;
    }
    descriptor.* = object.data_descriptor(value, attribute.default_data);
    return true;
}

//
// [[DefineOwnProperty]] of a Storage, node's StorageDefiner: a descriptor with a value
// stores it as the item, and any other descriptor is taken without a change.
//
pub fn define_own_property(rt: *Runtime, holder: Value, key: Value, descriptor: *const object.PropertyDescriptor) Thrown!bool {
    if (descriptor.fields & object.descriptor_field.has_value != 0) {
        try store_item(rt, holder, key, descriptor.value);
    }
    return true;
}

//
// [[HasProperty]] of a Storage: the prototype chain's property, or else an item, or any
// symbol key, which the query interceptor answers for.
//
pub fn has_property(rt: *Runtime, holder: Value, key: Value) Thrown!bool {
    if (!try should_intercept(rt, holder, key)) {
        return true;
    }
    return try load(rt, holder, key) != null_value;
}

//
// [[Get]] of a Storage, node's StorageGetter: the prototype chain's property when it has
// the name, and otherwise the item's value, or undefined when there is no such item.
//
pub fn get(rt: *Runtime, holder: Value, key: Value, receiver: Value) Thrown!Value {
    if (!try should_intercept(rt, holder, key)) {
        const prototype = try object.get_prototype_of(rt, holder);
        return object.get(rt, prototype, key, receiver);
    }
    const value = try load(rt, holder, key);
    if (value == null_value) {
        return undefined_value;
    }
    return value;
}

//
// [[Set]] of a Storage, node's StorageSetter, which answers whatever the prototype chain
// holds: assigning to the Storage itself stores the item. Returns null for an assignment
// whose receiver is another object, which object.zig carries on with from the Storage's
// prototype, as V8 does past an interceptor that is not the receiver's.
//
pub fn set(rt: *Runtime, holder: Value, key: Value, value: Value, receiver: Value) Thrown!?bool {
    if (receiver != holder) {
        return null;
    }
    try store_item(rt, holder, key, value);
    return true;
}

//
// [[Delete]] of a Storage, node's StorageDeleter: removes the item and succeeds.
//
pub fn delete(rt: *Runtime, holder: Value, key: Value) Thrown!bool {
    try remove(rt, holder, key);
    return true;
}

//
// [[OwnPropertyKeys]] of a Storage, node's StorageEnumerator: the item keys in the table's
// order, without the symbol keys. A key the prototype chain also has is listed, and its
// [[GetOwnProperty]] then finds nothing, so Object.keys leaves it out, as V8 does.
//
pub fn own_property_keys(rt: *Runtime, holder: Value) Thrown!object.KeyList {
    var list: object.KeyList = .{ .cell = 0, .count = 0 };
    const keys = try node_shared.state_get(rt, store_of(holder), "keys");
    const length = try node_shared.array_length(rt, keys);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const name = try node_shared.array_at(rt, keys, index);
        object.append_key(rt, &list, object.key_from_string(rt, name));
    }
    return list;
}

//
// The length getter: how many items the Storage holds.
//
pub fn length_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try holder_of_call(rt, call);
    return value_module.from_number(@floatFromInt(try item_count(rt, holder)));
}

//
// clear(): removes every item.
//
pub fn clear_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try holder_of_call(rt, call);
    try clear_items(rt, holder);
    return undefined_value;
}

//
// getItem(key): the value of the item named by `key` converted to a string, or null.
//
pub fn get_item_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try holder_of_call(rt, call);
    if (call.arguments.len < 1) {
        return throw_missing(rt, "Failed to execute 'getItem' on 'Storage': 1 argument required");
    }
    const name = try conversions.to_string(rt, call.arguments[0]);
    return load(rt, holder, name);
}

//
// key(index): the key at `index` converted to a 32-bit integer, or null when it is negative
// or past the last key.
//
pub fn key_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try holder_of_call(rt, call);
    if (call.arguments.len < 1) {
        return throw_missing(rt, "Failed to execute 'key' on 'Storage': 1 argument required");
    }
    const position = try conversions.to_int32(rt, call.arguments[0]);
    if (position < 0) {
        return null_value;
    }
    return load_key(rt, holder, @intCast(position));
}

//
// removeItem(key): removes the item named by `key` converted to a string.
//
pub fn remove_item_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try holder_of_call(rt, call);
    if (call.arguments.len < 1) {
        return throw_missing(rt, "Failed to execute 'removeItem' on 'Storage': 1 argument required");
    }
    const name = try conversions.to_string(rt, call.arguments[0]);
    try remove(rt, holder, name);
    return undefined_value;
}

//
// setItem(key, value): sets the item named by `key` converted to a string to `value`
// converted to a string.
//
pub fn set_item_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try holder_of_call(rt, call);
    if (call.arguments.len < 2) {
        return throw_missing(rt, "Failed to execute 'setItem' on 'Storage': 2 arguments required");
    }
    const name = try conversions.to_string(rt, call.arguments[0]);
    try store_item(rt, holder, name, call.arguments[1]);
    return undefined_value;
}

//
// The sessionStorage getter, defineReplaceableLazyAttribute's: the value a program assigned,
// once it assigned one, and otherwise the module's sessionStorage, made the first time it
// is read as a Storage over an in-memory database.
//
pub fn session_storage_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const assigned = try node_shared.state_get(rt, state, "sessionStorageAssigned");
    if (assigned == value_module.true_value) {
        return node_shared.state_get(rt, state, "sessionStorageValue");
    }
    var value = try node_shared.state_get(rt, state, "sessionStorageValue");
    if (value_module.is_nullish(value)) {
        value = try node_shared.state_get(rt, state, "lazySessionStorage");
        if (value == undefined_value) {
            const storage = try node_shared.state_get(rt, state, "Storage");
            const key = try node_shared.state_get(rt, state, "kConstructorKey");
            const location = node_shared.text_value(rt, in_memory_path);
            value = try function.construct(rt, storage, &.{ key, location }, storage);
            node_shared.state_set(rt, state, "lazySessionStorage", value);
        }
        node_shared.state_set(rt, state, "sessionStorageValue", value);
    }
    return value;
}

//
// The sessionStorage setter: keeps the value assigned, which the getter returns from then on.
//
pub fn session_storage_setter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    node_shared.state_set(rt, state, "sessionStorageAssigned", value_module.true_value);
    node_shared.state_set(rt, state, "sessionStorageValue", argument(call, 0));
    return undefined_value;
}

//
// The localStorage getter: the value a program assigned when it is not nullish, and
// otherwise the module's localStorage, which is undefined because no --localstorage-file was
// given, after an ExperimentalWarning the first time.
//
pub fn local_storage_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try node_shared.state_get(rt, state, "lazyLocalStorage");
    if (!value_module.is_nullish(held)) {
        return held;
    }
    const warned = try node_shared.state_get(rt, state, "localStorageWarned");
    if (warned != value_module.true_value) {
        node_shared.state_set(rt, state, "localStorageWarned", value_module.true_value);
        const message = node_shared.text_value(
            rt,
            "localStorage is not available because --localstorage-file was not provided.",
        );
        const kind = node_shared.text_value(rt, "ExperimentalWarning");
        const process = try node_shared.read_global(rt, "process");
        _ = try node_shared.call_method(rt, process, "emitWarning", &.{ message, kind });
    }
    node_shared.state_set(rt, state, "lazyLocalStorage", undefined_value);
    return undefined_value;
}

//
// The localStorage setter: keeps the value assigned for the getter.
//
pub fn local_storage_setter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    node_shared.state_set(rt, state, "lazyLocalStorage", argument(call, 0));
    return undefined_value;
}

test {
    _ = @import("node-webstorage.test.zig");
}
