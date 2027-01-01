//
// Map, Set, WeakMap, WeakSet, WeakRef and FinalizationRegistry (ECMA-262 clauses 24 and 26):
// the constructors, their prototypes, the Map and Set iterators, Map.groupBy and the ES2025 Set
// methods. The entries live in collection-table.zig. The weak kinds hold their keys and targets
// strongly for now: the collector has no ephemeron pass yet.
//

const std = @import("std");
const array = @import("../array.zig");
const collection_table = @import("../collection-table.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const generator = @import("../generator.zig");
const iteration = @import("../iteration.zig");
const iterator_builtins = @import("iterator.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const value_array = @import("../value-array.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const ObjectClass = object_layout.ObjectClass;
const Runtime = runtime_state.Runtime;
const TableObject = collection_table.TableObject;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const attribute = property_table.attribute;
const empty_value = value_module.empty_value;
const iteration_kind = object_layout.iteration_kind;
const undefined_value = value_module.undefined_value;

//
// A Map or Set iterator: the collection (undefined once done), the next entry position and
// what it yields.
//
pub const CollectionIteratorObject = extern struct {
    object: object_layout.Object,

    //
    // The Map or Set iterated, or undefined once the iterator is done.
    //
    collection: Value,

    //
    // The position of the next entry to look at.
    //
    position: u64,

    //
    // iteration_kind: keys, values or entries.
    //
    kind: u64,
};

//
// A WeakRef: its target.
//
pub const WeakRefObject = extern struct {
    object: object_layout.Object,

    //
    // The object or symbol referred to.
    //
    target: Value,
};

//
// A FinalizationRegistry: its cleanup callback and its cells as (target, held value, token)
// triples in a value array (token EMPTY when none was given; a removed cell's target EMPTY).
//
pub const RegistryObject = extern struct {
    object: object_layout.Object,

    //
    // The cleanup callback.
    //
    cleanup: Value,

    //
    // The value array of cell triples, or 0.
    //
    cells: u64,

    //
    // The number of triples written.
    //
    count: u64,
};

//
// Installs Map, Set, WeakMap, WeakSet, WeakRef and FinalizationRegistry.
//
pub fn install(rt: *Runtime) void {
    install_map(rt);
    install_set(rt);
    install_weak_map(rt);
    install_weak_set(rt);
    install_weak_ref(rt);
    install_finalization_registry(rt);
}

//
// Makes a prototype object inheriting from Object.prototype.
//
pub fn __new_prototype(rt: *Runtime) Value {
    return object.create_object(rt, runtime_state.intrinsic(rt, .object_prototype));
}

//
// Puts a constructor on the global object as a writable, configurable data property.
//
pub fn __define_global(rt: *Runtime, name: []const u8, constructor: Value) void {
    const global = runtime_state.intrinsic(rt, .global_object);
    object.define_builtin_property(rt, global, define.key_of(rt, name), constructor);
}

//
// Defines get [Symbol.species] returning `this` on a constructor.
//
pub fn __define_species(rt: *Runtime, constructor: Value) void {
    const key = runtime_state.well_known_symbol(rt, .species);
    define.define_getter(rt, constructor, key, iterator_builtins.return_this, null);
}

//
// Makes the iterator prototype of Map or Set with its next method and tag.
//
pub fn __iterator_prototype(rt: *Runtime, comptime next: define.NativeBody, tag: []const u8) Value {
    const prototype = object.create_object(rt, runtime_state.intrinsic(rt, .iterator_prototype));
    define.method(rt, prototype, "next", next, 0, @src());
    define.define_string_tag(rt, prototype, tag);
    return prototype;
}

//
// Installs Map, Map.prototype and %MapIteratorPrototype%.
//
pub fn install_map(rt: *Runtime) void {
    const prototype = __new_prototype(rt);
    define.set_intrinsic(rt, .map_prototype, prototype);
    const constructor = define.create_constructor(rt, map_constructor, "Map", 0, prototype, 0);
    define.set_intrinsic(rt, .map_constructor, constructor);
    define.method(rt, constructor, "groupBy", map_group_by, 2, @src());
    __define_species(rt, constructor);
    define.method(rt, prototype, "get", map_get, 1, @src());
    define.method(rt, prototype, "set", map_set, 2, @src());
    define.method(rt, prototype, "has", map_has, 1, @src());
    define.method(rt, prototype, "delete", map_delete, 1, @src());
    define.method(rt, prototype, "clear", map_clear, 0, @src());
    const entries = define.define_method(rt, prototype, "entries", map_entries, 0);
    define.method(rt, prototype, "forEach", map_for_each, 1, @src());
    define.method(rt, prototype, "keys", map_keys, 0, @src());
    define.accessor(rt, prototype, "size", map_size, null, @src());
    define.method(rt, prototype, "values", map_values, 0, @src());
    define.method(rt, prototype, "getOrInsert", map_get_or_insert, 2, @src());
    define.method(rt, prototype, "getOrInsertComputed", map_get_or_insert_computed, 2, @src());
    const iterator_key = runtime_state.well_known_symbol(rt, .iterator);
    object.define_builtin_property(rt, prototype, iterator_key, entries);
    define.define_string_tag(rt, prototype, "Map");
    const iterator_prototype = __iterator_prototype(rt, map_iterator_next, "Map Iterator");
    define.set_intrinsic(rt, .map_iterator_prototype, iterator_prototype);
    __define_global(rt, "Map", constructor);
}

//
// Installs Set, Set.prototype and %SetIteratorPrototype%.
//
pub fn install_set(rt: *Runtime) void {
    const prototype = __new_prototype(rt);
    define.set_intrinsic(rt, .set_prototype, prototype);
    const constructor = define.create_constructor(rt, set_constructor, "Set", 0, prototype, 0);
    define.set_intrinsic(rt, .set_constructor, constructor);
    __define_species(rt, constructor);
    define.method(rt, prototype, "add", set_add, 1, @src());
    define.method(rt, prototype, "clear", set_clear, 0, @src());
    define.method(rt, prototype, "delete", set_delete, 1, @src());
    define.method(rt, prototype, "difference", set_difference, 1, @src());
    define.method(rt, prototype, "entries", set_entries, 0, @src());
    define.method(rt, prototype, "forEach", set_for_each, 1, @src());
    define.method(rt, prototype, "has", set_has, 1, @src());
    define.method(rt, prototype, "intersection", set_intersection, 1, @src());
    define.method(rt, prototype, "isDisjointFrom", set_is_disjoint_from, 1, @src());
    define.method(rt, prototype, "isSubsetOf", set_is_subset_of, 1, @src());
    define.method(rt, prototype, "isSupersetOf", set_is_superset_of, 1, @src());
    define.accessor(rt, prototype, "size", set_size, null, @src());
    define.method(rt, prototype, "symmetricDifference", set_symmetric_difference, 1, @src());
    define.method(rt, prototype, "union", set_union, 1, @src());
    const values = define.define_method(rt, prototype, "values", set_values, 0);
    object.define_builtin_property(rt, prototype, define.key_of(rt, "keys"), values);
    const iterator_key = runtime_state.well_known_symbol(rt, .iterator);
    object.define_builtin_property(rt, prototype, iterator_key, values);
    define.define_string_tag(rt, prototype, "Set");
    const iterator_prototype = __iterator_prototype(rt, set_iterator_next, "Set Iterator");
    define.set_intrinsic(rt, .set_iterator_prototype, iterator_prototype);
    __define_global(rt, "Set", constructor);
}

//
// Installs WeakMap and WeakMap.prototype.
//
pub fn install_weak_map(rt: *Runtime) void {
    const prototype = __new_prototype(rt);
    define.set_intrinsic(rt, .weak_map_prototype, prototype);
    const constructor = define.create_constructor(rt, weak_map_constructor, "WeakMap", 0, prototype, 0);
    define.set_intrinsic(rt, .weak_map_constructor, constructor);
    define.method(rt, prototype, "delete", weak_map_delete, 1, @src());
    define.method(rt, prototype, "get", weak_map_get, 1, @src());
    define.method(rt, prototype, "set", weak_map_set, 2, @src());
    define.method(rt, prototype, "has", weak_map_has, 1, @src());
    define.method(rt, prototype, "getOrInsert", weak_map_get_or_insert, 2, @src());
    define.method(rt, prototype, "getOrInsertComputed", weak_map_get_or_insert_computed, 2, @src());
    define.define_string_tag(rt, prototype, "WeakMap");
    __define_global(rt, "WeakMap", constructor);
}

//
// Installs WeakSet and WeakSet.prototype.
//
pub fn install_weak_set(rt: *Runtime) void {
    const prototype = __new_prototype(rt);
    define.set_intrinsic(rt, .weak_set_prototype, prototype);
    const constructor = define.create_constructor(rt, weak_set_constructor, "WeakSet", 0, prototype, 0);
    define.set_intrinsic(rt, .weak_set_constructor, constructor);
    define.method(rt, prototype, "add", weak_set_add, 1, @src());
    define.method(rt, prototype, "delete", weak_set_delete, 1, @src());
    define.method(rt, prototype, "has", weak_set_has, 1, @src());
    define.define_string_tag(rt, prototype, "WeakSet");
    __define_global(rt, "WeakSet", constructor);
}

//
// Installs WeakRef and WeakRef.prototype.
//
pub fn install_weak_ref(rt: *Runtime) void {
    const prototype = __new_prototype(rt);
    define.set_intrinsic(rt, .weak_ref_prototype, prototype);
    const constructor = define.create_constructor(rt, weak_ref_constructor, "WeakRef", 1, prototype, 0);
    define.set_intrinsic(rt, .weak_ref_constructor, constructor);
    define.method(rt, prototype, "deref", weak_ref_deref, 0, @src());
    define.define_string_tag(rt, prototype, "WeakRef");
    __define_global(rt, "WeakRef", constructor);
}

//
// Installs FinalizationRegistry and its prototype.
//
pub fn install_finalization_registry(rt: *Runtime) void {
    const prototype = __new_prototype(rt);
    define.set_intrinsic(rt, .finalization_registry_prototype, prototype);
    const constructor = define.create_constructor(rt, registry_constructor, "FinalizationRegistry", 1, prototype, 0);
    define.set_intrinsic(rt, .finalization_registry_constructor, constructor);
    define.method(rt, prototype, "register", registry_register, 2, @src());
    define.method(rt, prototype, "unregister", registry_unregister, 1, @src());
    define.define_string_tag(rt, prototype, "FinalizationRegistry");
    __define_global(rt, "FinalizationRegistry", constructor);
}

//
// Throws the TypeError of a constructor called without `new`.
//
pub fn throw_requires_new(rt: *Runtime, name: []const u8) Thrown {
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, "Constructor ");
    errors.append_text(rt, &message, name);
    errors.append_text(rt, &message, " requires 'new'");
    return errors.throw_built(rt, .type_error, &message);
}

//
// Allocates an empty Map, Set, WeakMap or WeakSet of a class and prototype.
//
pub fn create_table(rt: *Runtime, class: ObjectClass, prototype: Value) Value {
    const made = object.allocate_object(rt, TableObject, class, prototype);
    return object_layout.value_of_object(&made.collection.object);
}

//
// Returns `this` as a collection of a class, else the TypeError naming the method.
//
pub fn this_table(rt: *Runtime, this: Value, class: ObjectClass, method: []const u8) Thrown!*TableObject {
    if (object_layout.is_class(this, class)) {
        return collection_table.table_of(this);
    }
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, "Method ");
    errors.append_text(rt, &message, method);
    errors.append_text(rt, &message, " called on incompatible receiver ");
    errors.append_plain_value(rt, &message, this);
    return errors.throw_built(rt, .type_error, &message);
}

//
// Turns -0 into +0, as Map.prototype.set and Set.prototype.add store keys.
//
pub fn canonical_key(key: Value) Value {
    if (value_module.is_number(key) and value_module.to_number_unchecked(key) == 0) {
        return value_module.from_number(0);
    }
    return key;
}

//
// CanBeHeldWeakly: an object, or a symbol not in the global symbol registry.
//
pub fn can_be_held_weakly(rt: *Runtime, value: Value) bool {
    if (value_module.is_object(value)) {
        return true;
    }
    if (!value_module.is_symbol(value)) {
        return false;
    }
    const registry = rt.symbol_registry.items;
    var position: usize = 1;
    while (position < registry.len) : (position += 2) {
        if (registry[position] == value) {
            return false;
        }
    }
    return true;
}

//
// Throws "Invalid value used as weak map key" and its kin.
//
pub fn throw_invalid_weak(rt: *Runtime, what: []const u8) Thrown {
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, "Invalid value used ");
    errors.append_text(rt, &message, what);
    return errors.throw_built(rt, .type_error, &message);
}

//
// Runs AddEntriesFromIterable (pairs, for Map and WeakMap) or the Set constructor's loop
// (values): calls the adder on the new collection for each item, closing the iterator when a
// step throws.
//
pub fn add_from_iterable(rt: *Runtime, target: Value, iterable: Value, adder_name: []const u8, pairs: bool) Thrown!void {
    const adder = try object.get_property(rt, target, define.key_of(rt, adder_name));
    if (!object.is_callable(adder)) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, "'");
        errors.append_value(rt, &message, adder);
        errors.append_text(rt, &message, "' returned for property '");
        errors.append_text(rt, &message, adder_name);
        errors.append_text(rt, &message, "' of object '");
        errors.append_value(rt, &message, target);
        errors.append_text(rt, &message, "' is not a function");
        return errors.throw_built(rt, .type_error, &message);
    }
    const record = try iteration.get_iterator(rt, iterable, false);
    while (true) {
        const item = try iteration.step(rt, record);
        if (item == empty_value) {
            return;
        }
        __add_item(rt, target, adder, item, pairs) catch |failure| {
            iteration.close_on_throw(rt, record);
            return failure;
        };
    }
}

//
// Calls the adder for one item: with the item, or with item[0] and item[1].
//
pub fn __add_item(rt: *Runtime, target: Value, adder: Value, item: Value, pairs: bool) Thrown!void {
    if (!pairs) {
        _ = try function.call(rt, adder, target, &.{item});
        return;
    }
    if (!value_module.is_object(item)) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, "Iterator value ");
        errors.append_value(rt, &message, item);
        errors.append_text(rt, &message, " is not an entry object");
        return errors.throw_built(rt, .type_error, &message);
    }
    const key = try object.get_property(rt, item, object.key_from_number(rt, 0));
    const value = try object.get_property(rt, item, object.key_from_number(rt, 1));
    _ = try function.call(rt, adder, target, &.{ key, value });
}

//
// The shared body of the four constructors: checks `new`, makes the collection with the
// prototype new.target names and fills it from the iterable.
//
pub fn construct_table(
    rt: *Runtime,
    call: *const NativeCall,
    name: []const u8,
    class: ObjectClass,
    default: runtime_state.Intrinsic,
    adder_name: []const u8,
    pairs: bool,
) Thrown!Value {
    if (call.new_target == undefined_value) {
        return throw_requires_new(rt, name);
    }
    const prototype = try function.prototype_from_constructor_in(rt, call.new_target, .collections, default);
    const made = create_table(rt, class, prototype);
    const iterable = argument(call, 0);
    if (!value_module.is_nullish(iterable)) {
        try add_from_iterable(rt, made, iterable, adder_name, pairs);
    }
    return made;
}

//
// new Map(iterable).
//
pub fn map_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return construct_table(rt, call, "Map", .map, .map_prototype, "set", true);
}

//
// new Set(iterable).
//
pub fn set_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return construct_table(rt, call, "Set", .set, .set_prototype, "add", false);
}

//
// new WeakMap(iterable).
//
pub fn weak_map_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return construct_table(rt, call, "WeakMap", .weak_map, .weak_map_prototype, "set", true);
}

//
// new WeakSet(iterable).
//
pub fn weak_set_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return construct_table(rt, call, "WeakSet", .weak_set, .weak_set_prototype, "add", false);
}

//
// Map.prototype.get(key).
//
pub fn map_get(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const table = try this_table(rt, call.this, .map, "Map.prototype.get");
    return collection_table.get(rt, table, argument(call, 0)) orelse undefined_value;
}

//
// Map.prototype.set(key, value): returns the map.
//
pub fn map_set(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = try this_table(rt, call.this, .map, "Map.prototype.set");
    collection_table.put(rt, call.this, canonical_key(argument(call, 0)), argument(call, 1));
    return call.this;
}

//
// Map.prototype.getOrInsert(key, value): the key's value, after setting it to `value` if the
// map does not have the key.
//
pub fn map_get_or_insert(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const table = try this_table(rt, call.this, .map, "Map.prototype.getOrInsert");
    const key = canonical_key(argument(call, 0));
    if (collection_table.get(rt, table, key)) |found| return found;
    collection_table.put(rt, call.this, key, argument(call, 1));
    return argument(call, 1);
}

//
// Map.prototype.getOrInsertComputed(key, callback): the key's value, or else callback(key),
// which is then set as the key's value even if the callback set it meanwhile.
//
pub fn map_get_or_insert_computed(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const table = try this_table(rt, call.this, .map, "Map.prototype.getOrInsertComputed");
    const callback = argument(call, 1);
    if (!object.is_callable(callback)) {
        return errors.throw_type_error(rt, "Map.prototype.getOrInsertComputed is not a function");
    }
    const key = canonical_key(argument(call, 0));
    if (collection_table.get(rt, table, key)) |found| return found;
    const value = try function.call(rt, callback, undefined_value, &.{key});
    collection_table.put(rt, call.this, key, value);
    return value;
}

//
// Map.prototype.has(key).
//
pub fn map_has(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const table = try this_table(rt, call.this, .map, "Map.prototype.has");
    return value_module.from_boolean(collection_table.find(rt, table, argument(call, 0)) != null);
}

//
// Map.prototype.delete(key).
//
pub fn map_delete(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const table = try this_table(rt, call.this, .map, "Map.prototype.delete");
    return value_module.from_boolean(collection_table.remove(rt, table, argument(call, 0)));
}

//
// Map.prototype.clear().
//
pub fn map_clear(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    collection_table.clear(try this_table(rt, call.this, .map, "Map.prototype.clear"));
    return undefined_value;
}

//
// get Map.prototype.size.
//
pub fn map_size(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const table = try this_table(rt, call.this, .map, "get Map.prototype.size");
    return value_module.from_number(@floatFromInt(table.collection.size));
}

//
// Map.prototype.forEach(callback, thisArg) and Set.prototype.forEach: calls back for each live
// entry in order, including entries added during the loop.
//
pub fn for_each(rt: *Runtime, call: *const NativeCall, class: ObjectClass, method: []const u8) Thrown!Value {
    _ = try this_table(rt, call.this, class, method);
    const callback = argument(call, 0);
    if (!object.is_callable(callback)) {
        return errors.throw_not_callable(rt, callback, "callback");
    }
    const this_argument = argument(call, 1);
    collection_table.table_of(call.this).active_iterators += 1;
    defer collection_table.table_of(call.this).active_iterators -= 1;
    var position: u64 = 0;
    while (position < collection_table.table_of(call.this).collection.used) : (position += 1) {
        const pairs = collection_table.pairs_of(collection_table.table_of(call.this));
        const key = pairs[position * 2];
        if (key == empty_value) {
            continue;
        }
        var value = pairs[position * 2 + 1];
        if (class == .set) {
            value = key;
        }
        _ = try function.call(rt, callback, this_argument, &.{ value, key, call.this });
    }
    return undefined_value;
}

//
// Map.prototype.forEach(callback, thisArg).
//
pub fn map_for_each(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return for_each(rt, call, .map, "Map.prototype.forEach");
}

//
// Makes a Map or Set iterator, which keeps the collection from compacting until it finishes.
//
pub fn create_iterator(rt: *Runtime, collection: Value, kind: u64) Value {
    var class: ObjectClass = .set_iterator;
    var prototype = runtime_state.intrinsic(rt, .set_iterator_prototype);
    if (object_layout.class_of(collection) == .map) {
        class = .map_iterator;
        prototype = runtime_state.intrinsic(rt, .map_iterator_prototype);
    }
    const made = object.allocate_object(rt, CollectionIteratorObject, class, prototype);
    made.collection = collection;
    made.position = 0;
    made.kind = kind;
    collection_table.table_of(collection).active_iterators += 1;
    return object_layout.value_of_object(&made.object);
}

//
// Map.prototype.entries().
//
pub fn map_entries(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = try this_table(rt, call.this, .map, "Map.prototype.entries");
    return create_iterator(rt, call.this, iteration_kind.entries);
}

//
// Map.prototype.keys().
//
pub fn map_keys(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = try this_table(rt, call.this, .map, "Map.prototype.keys");
    return create_iterator(rt, call.this, iteration_kind.keys);
}

//
// Map.prototype.values().
//
pub fn map_values(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = try this_table(rt, call.this, .map, "Map.prototype.values");
    return create_iterator(rt, call.this, iteration_kind.values);
}

//
// The next method of both iterator prototypes: the next live entry's key, value or [key,
// value], done once the position passes the last entry.
//
pub fn iterator_next(rt: *Runtime, call: *const NativeCall, class: ObjectClass, name: []const u8) Thrown!Value {
    const this = call.this;
    if (!object_layout.is_class(this, class)) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, "Method ");
        errors.append_text(rt, &message, name);
        errors.append_text(rt, &message, ".prototype.next called on incompatible receiver ");
        errors.append_plain_value(rt, &message, this);
        return errors.throw_built(rt, .type_error, &message);
    }
    const layout = object_layout.layout_of(CollectionIteratorObject, this);
    const collection = layout.collection;
    if (collection == undefined_value) {
        return generator.create_iter_result(rt, undefined_value, true);
    }
    const table = collection_table.table_of(collection);
    const pairs = collection_table.pairs_of(table);
    while (layout.position < table.collection.used) {
        const position = layout.position;
        layout.position += 1;
        const key = pairs[position * 2];
        if (key == empty_value) {
            continue;
        }
        var value = pairs[position * 2 + 1];
        if (class == .set_iterator) {
            value = key;
        }
        if (layout.kind == iteration_kind.keys) {
            return generator.create_iter_result(rt, key, false);
        }
        if (layout.kind == iteration_kind.values) {
            return generator.create_iter_result(rt, value, false);
        }
        const pair = array.create_array_from(rt, &.{ key, value });
        return generator.create_iter_result(rt, pair, false);
    }
    layout.collection = undefined_value;
    table.active_iterators -= 1;
    return generator.create_iter_result(rt, undefined_value, true);
}

//
// %MapIteratorPrototype%.next().
//
pub fn map_iterator_next(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return iterator_next(rt, call, .map_iterator, "Map Iterator");
}

//
// %SetIteratorPrototype%.next().
//
pub fn set_iterator_next(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return iterator_next(rt, call, .set_iterator, "Set Iterator");
}

//
// Map.groupBy(items, callback): a Map from each callback result (-0 as +0) to the array of
// items that gave it, in first-seen order.
//
pub fn map_group_by(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const items = argument(call, 0);
    const callback = argument(call, 1);
    if (value_module.is_nullish(items)) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_value(rt, &message, items);
        errors.append_text(rt, &message, " is not iterable");
        return errors.throw_built(rt, .type_error, &message);
    }
    if (!object.is_callable(callback)) {
        return errors.throw_not_callable(rt, callback, "callback");
    }
    const groups = create_table(rt, .map, runtime_state.intrinsic(rt, .map_prototype));
    const record = try iteration.get_iterator(rt, items, false);
    var counter: f64 = 0;
    while (true) {
        const item = try iteration.step(rt, record);
        if (item == empty_value) {
            return groups;
        }
        const index = value_module.from_number(counter);
        counter += 1;
        const key = function.call(rt, callback, undefined_value, &.{ item, index }) catch |failure| {
            iteration.close_on_throw(rt, record);
            return failure;
        };
        const canonical = canonical_key(key);
        const table = collection_table.table_of(groups);
        if (collection_table.get(rt, table, canonical)) |group| {
            array.append(rt, group, item);
        } else {
            const group = array.create_array_from(rt, &.{item});
            collection_table.put(rt, groups, canonical, group);
        }
    }
}

//
// Set.prototype.add(value): returns the set.
//
pub fn set_add(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = try this_table(rt, call.this, .set, "Set.prototype.add");
    const key = canonical_key(argument(call, 0));
    collection_table.put(rt, call.this, key, key);
    return call.this;
}

//
// Set.prototype.clear().
//
pub fn set_clear(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    collection_table.clear(try this_table(rt, call.this, .set, "Set.prototype.clear"));
    return undefined_value;
}

//
// Set.prototype.delete(value).
//
pub fn set_delete(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const table = try this_table(rt, call.this, .set, "Set.prototype.delete");
    return value_module.from_boolean(collection_table.remove(rt, table, argument(call, 0)));
}

//
// Set.prototype.has(value).
//
pub fn set_has(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const table = try this_table(rt, call.this, .set, "Set.prototype.has");
    return value_module.from_boolean(collection_table.find(rt, table, argument(call, 0)) != null);
}

//
// get Set.prototype.size.
//
pub fn set_size(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const table = try this_table(rt, call.this, .set, "get Set.prototype.size");
    return value_module.from_number(@floatFromInt(table.collection.size));
}

//
// Set.prototype.forEach(callback, thisArg).
//
pub fn set_for_each(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return for_each(rt, call, .set, "Set.prototype.forEach");
}

//
// Set.prototype.entries().
//
pub fn set_entries(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = try this_table(rt, call.this, .set, "Set.prototype.entries");
    return create_iterator(rt, call.this, iteration_kind.entries);
}

//
// Set.prototype.values(), also keys and [Symbol.iterator].
//
pub fn set_values(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = try this_table(rt, call.this, .set, "Set.prototype.values");
    return create_iterator(rt, call.this, iteration_kind.values);
}

//
// A Set Record: the set-like argument of the Set methods with its size, has and keys.
//
pub const SetRecord = struct {
    set: Value,
    size: f64,
    has: Value,
    keys: Value,
};

//
// GetSetRecord(obj): reads size (a number, not NaN, not negative), has and keys (callable).
//
pub fn get_set_record(rt: *Runtime, other: Value) Thrown!SetRecord {
    if (!value_module.is_object(other)) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_value(rt, &message, other);
        errors.append_text(rt, &message, " is not an object");
        return errors.throw_built(rt, .type_error, &message);
    }
    const raw_size = try object.get_property(rt, other, define.key_of(rt, "size"));
    const number = try conversions.to_number(rt, raw_size);
    if (std.math.isNan(number)) {
        return errors.throw_type_error(rt, "The 'size' property must be a number");
    }
    const size = conversions.integer_or_infinity(number);
    if (size < 0) {
        return errors.throw_range_error(rt, "'size' must be a non-negative number");
    }
    const has = try object.get_property(rt, other, define.key_of(rt, "has"));
    if (!object.is_callable(has)) {
        return errors.throw_type_error(rt, "The 'has' property must be a function");
    }
    const keys = try object.get_property(rt, other, define.key_of(rt, "keys"));
    if (!object.is_callable(keys)) {
        return errors.throw_type_error(rt, "The 'keys' property must be a function");
    }
    return .{ .set = other, .size = size, .has = has, .keys = keys };
}

//
// GetIteratorFromMethod(set, keys) for a Set Record, as an iterator record.
//
pub fn keys_iterator(rt: *Runtime, record: SetRecord) Thrown!Value {
    const iterator = try function.call(rt, record.keys, record.set, &.{});
    if (!value_module.is_object(iterator)) {
        return errors.throw_type_error(rt, "The keys() result must be an object");
    }
    const next_method = try object.get_named(rt, iterator, .next);
    return iteration.create_record(rt, iterator, next_method, iteration.record_sync);
}

//
// Calls the set-like's has(value) and converts the answer to a boolean.
//
pub fn record_has(rt: *Runtime, record: SetRecord, value: Value) Thrown!bool {
    const answer = try function.call(rt, record.has, record.set, &.{value});
    return conversions.to_boolean(answer);
}

//
// Makes a new Set holding a copy of a set's live entries.
//
pub fn copy_set(rt: *Runtime, source: Value) Value {
    const made = create_table(rt, .set, runtime_state.intrinsic(rt, .set_prototype));
    var position: u64 = 0;
    while (position < collection_table.table_of(source).collection.used) : (position += 1) {
        const key = collection_table.pairs_of(collection_table.table_of(source))[position * 2];
        if (key != empty_value) {
            collection_table.put(rt, made, key, key);
        }
    }
    return made;
}

//
// Returns this set's size as a number, for comparing with a Set Record's.
//
pub fn size_of(set: Value) f64 {
    return @floatFromInt(collection_table.table_of(set).collection.size);
}

//
// Returns the live key at a position of a set, or EMPTY.
//
pub fn key_at(set: Value, position: u64) Value {
    return collection_table.pairs_of(collection_table.table_of(set))[position * 2];
}

//
// Returns whether a set has a value (SetDataHas).
//
pub fn set_data_has(rt: *Runtime, set: Value, value: Value) bool {
    return collection_table.find(rt, collection_table.table_of(set), value) != null;
}

//
// Set.prototype.union(other).
//
pub fn set_union(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = try this_table(rt, call.this, .set, "Set.prototype.union");
    const record = try get_set_record(rt, argument(call, 0));
    const iterator = try keys_iterator(rt, record);
    const result = copy_set(rt, call.this);
    while (true) {
        const next = try iteration.step(rt, iterator);
        if (next == empty_value) {
            return result;
        }
        const key = canonical_key(next);
        collection_table.put(rt, result, key, key);
    }
}

//
// Set.prototype.intersection(other).
//
pub fn set_intersection(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = try this_table(rt, call.this, .set, "Set.prototype.intersection");
    const record = try get_set_record(rt, argument(call, 0));
    const result = create_table(rt, .set, runtime_state.intrinsic(rt, .set_prototype));
    if (size_of(call.this) <= record.size) {
        const table = collection_table.table_of(call.this);
        table.active_iterators += 1;
        defer collection_table.table_of(call.this).active_iterators -= 1;
        var position: u64 = 0;
        while (position < collection_table.table_of(call.this).collection.used) : (position += 1) {
            const element = key_at(call.this, position);
            if (element == empty_value) {
                continue;
            }
            if (try record_has(rt, record, element)) {
                collection_table.put(rt, result, element, element);
            }
        }
        return result;
    }
    const iterator = try keys_iterator(rt, record);
    while (true) {
        const next = try iteration.step(rt, iterator);
        if (next == empty_value) {
            return result;
        }
        const key = canonical_key(next);
        if (set_data_has(rt, call.this, key)) {
            collection_table.put(rt, result, key, key);
        }
    }
}

//
// Set.prototype.difference(other).
//
pub fn set_difference(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = try this_table(rt, call.this, .set, "Set.prototype.difference");
    const record = try get_set_record(rt, argument(call, 0));
    const result = copy_set(rt, call.this);
    if (size_of(call.this) <= record.size) {
        collection_table.table_of(call.this).active_iterators += 1;
        defer collection_table.table_of(call.this).active_iterators -= 1;
        var position: u64 = 0;
        while (position < collection_table.table_of(call.this).collection.used) : (position += 1) {
            const element = key_at(call.this, position);
            if (element == empty_value) {
                continue;
            }
            if (try record_has(rt, record, element)) {
                _ = collection_table.remove(rt, collection_table.table_of(result), element);
            }
        }
        return result;
    }
    const iterator = try keys_iterator(rt, record);
    while (true) {
        const next = try iteration.step(rt, iterator);
        if (next == empty_value) {
            return result;
        }
        _ = collection_table.remove(rt, collection_table.table_of(result), canonical_key(next));
    }
}

//
// Set.prototype.symmetricDifference(other).
//
pub fn set_symmetric_difference(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = try this_table(rt, call.this, .set, "Set.prototype.symmetricDifference");
    const record = try get_set_record(rt, argument(call, 0));
    const iterator = try keys_iterator(rt, record);
    const result = copy_set(rt, call.this);
    while (true) {
        const next = try iteration.step(rt, iterator);
        if (next == empty_value) {
            return result;
        }
        const key = canonical_key(next);
        if (set_data_has(rt, call.this, key)) {
            _ = collection_table.remove(rt, collection_table.table_of(result), key);
        } else {
            collection_table.put(rt, result, key, key);
        }
    }
}

//
// Set.prototype.isSubsetOf(other).
//
pub fn set_is_subset_of(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = try this_table(rt, call.this, .set, "Set.prototype.isSubsetOf");
    const record = try get_set_record(rt, argument(call, 0));
    if (size_of(call.this) > record.size) {
        return value_module.from_boolean(false);
    }
    collection_table.table_of(call.this).active_iterators += 1;
    defer collection_table.table_of(call.this).active_iterators -= 1;
    var position: u64 = 0;
    while (position < collection_table.table_of(call.this).collection.used) : (position += 1) {
        const element = key_at(call.this, position);
        if (element == empty_value) {
            continue;
        }
        if (!try record_has(rt, record, element)) {
            return value_module.from_boolean(false);
        }
    }
    return value_module.from_boolean(true);
}

//
// Set.prototype.isSupersetOf(other).
//
pub fn set_is_superset_of(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = try this_table(rt, call.this, .set, "Set.prototype.isSupersetOf");
    const record = try get_set_record(rt, argument(call, 0));
    if (size_of(call.this) < record.size) {
        return value_module.from_boolean(false);
    }
    const iterator = try keys_iterator(rt, record);
    while (true) {
        const next = try iteration.step(rt, iterator);
        if (next == empty_value) {
            return value_module.from_boolean(true);
        }
        if (!set_data_has(rt, call.this, next)) {
            try iteration.close_iterator(rt, iterator);
            return value_module.from_boolean(false);
        }
    }
}

//
// Set.prototype.isDisjointFrom(other).
//
pub fn set_is_disjoint_from(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = try this_table(rt, call.this, .set, "Set.prototype.isDisjointFrom");
    const record = try get_set_record(rt, argument(call, 0));
    if (size_of(call.this) <= record.size) {
        collection_table.table_of(call.this).active_iterators += 1;
        defer collection_table.table_of(call.this).active_iterators -= 1;
        var position: u64 = 0;
        while (position < collection_table.table_of(call.this).collection.used) : (position += 1) {
            const element = key_at(call.this, position);
            if (element == empty_value) {
                continue;
            }
            if (try record_has(rt, record, element)) {
                return value_module.from_boolean(false);
            }
        }
        return value_module.from_boolean(true);
    }
    const iterator = try keys_iterator(rt, record);
    while (true) {
        const next = try iteration.step(rt, iterator);
        if (next == empty_value) {
            return value_module.from_boolean(true);
        }
        if (set_data_has(rt, call.this, next)) {
            try iteration.close_iterator(rt, iterator);
            return value_module.from_boolean(false);
        }
    }
}

//
// WeakMap.prototype.get(key).
//
pub fn weak_map_get(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const table = try this_table(rt, call.this, .weak_map, "WeakMap.prototype.get");
    return collection_table.get(rt, table, argument(call, 0)) orelse undefined_value;
}

//
// WeakMap.prototype.set(key, value): the key must be able to be held weakly.
//
pub fn weak_map_set(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = try this_table(rt, call.this, .weak_map, "WeakMap.prototype.set");
    const key = argument(call, 0);
    if (!can_be_held_weakly(rt, key)) {
        return throw_invalid_weak(rt, "as weak map key");
    }
    collection_table.put(rt, call.this, key, argument(call, 1));
    return call.this;
}

//
// WeakMap.prototype.getOrInsert(key, value): as Map's, for a key that can be held weakly.
//
pub fn weak_map_get_or_insert(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const table = try this_table(rt, call.this, .weak_map, "WeakMap.prototype.getOrInsert");
    const key = argument(call, 0);
    if (!can_be_held_weakly(rt, key)) {
        return throw_invalid_weak(rt, "as weak map key");
    }
    if (collection_table.get(rt, table, key)) |found| return found;
    collection_table.put(rt, call.this, key, argument(call, 1));
    return argument(call, 1);
}

//
// WeakMap.prototype.getOrInsertComputed(key, callback): the key is checked before the callback.
//
pub fn weak_map_get_or_insert_computed(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const table = try this_table(rt, call.this, .weak_map, "WeakMap.prototype.getOrInsertComputed");
    const key = argument(call, 0);
    if (!can_be_held_weakly(rt, key)) {
        return throw_invalid_weak(rt, "as weak map key");
    }
    const callback = argument(call, 1);
    if (!object.is_callable(callback)) {
        return errors.throw_type_error(rt, "WeakMap.prototype.getOrInsertComputed is not a function");
    }
    if (collection_table.get(rt, table, key)) |found| return found;
    const value = try function.call(rt, callback, undefined_value, &.{key});
    collection_table.put(rt, call.this, key, value);
    return value;
}

//
// WeakMap.prototype.has(key).
//
pub fn weak_map_has(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const table = try this_table(rt, call.this, .weak_map, "WeakMap.prototype.has");
    return value_module.from_boolean(collection_table.find(rt, table, argument(call, 0)) != null);
}

//
// WeakMap.prototype.delete(key).
//
pub fn weak_map_delete(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const table = try this_table(rt, call.this, .weak_map, "WeakMap.prototype.delete");
    return value_module.from_boolean(collection_table.remove(rt, table, argument(call, 0)));
}

//
// WeakSet.prototype.add(value): the value must be able to be held weakly.
//
pub fn weak_set_add(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = try this_table(rt, call.this, .weak_set, "WeakSet.prototype.add");
    const key = argument(call, 0);
    if (!can_be_held_weakly(rt, key)) {
        return throw_invalid_weak(rt, "in weak set");
    }
    collection_table.put(rt, call.this, key, key);
    return call.this;
}

//
// WeakSet.prototype.has(value).
//
pub fn weak_set_has(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const table = try this_table(rt, call.this, .weak_set, "WeakSet.prototype.has");
    return value_module.from_boolean(collection_table.find(rt, table, argument(call, 0)) != null);
}

//
// WeakSet.prototype.delete(value).
//
pub fn weak_set_delete(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const table = try this_table(rt, call.this, .weak_set, "WeakSet.prototype.delete");
    return value_module.from_boolean(collection_table.remove(rt, table, argument(call, 0)));
}

//
// new WeakRef(target).
//
pub fn weak_ref_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (call.new_target == undefined_value) {
        return throw_requires_new(rt, "WeakRef");
    }
    const target = argument(call, 0);
    if (!can_be_held_weakly(rt, target)) {
        return errors.throw_type_error(rt, "WeakRef: invalid target");
    }
    const prototype = try function.prototype_from_constructor(rt, call.new_target, .weak_ref_prototype);
    const made = object.allocate_object(rt, WeakRefObject, .weak_ref, prototype);
    made.target = target;
    add_to_kept_objects(rt, target);
    return object_layout.value_of_object(&made.object);
}

//
// AddToKeptObjects: a target stays alive until the job that made a WeakRef of it or read it ends,
// so deref() gives the same answer all through a job. run_jobs empties the list, as V8 does when
// the microtask queue is empty.
//
fn add_to_kept_objects(rt: *Runtime, target: Value) void {
    const kept = &rt.kept_objects;
    if (kept.items.len > 0 and kept.items[kept.items.len - 1] == target) {
        return;
    }
    kept.append(runtime_state.system_allocator(rt), target) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
}

//
// WeakRef.prototype.deref().
//
pub fn weak_ref_deref(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (!object_layout.is_class(call.this, .weak_ref)) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, "Method WeakRef.prototype.deref called on incompatible receiver ");
        errors.append_plain_value(rt, &message, call.this);
        return errors.throw_built(rt, .type_error, &message);
    }
    const target = object_layout.layout_of(WeakRefObject, call.this).target;
    if (target != undefined_value) {
        add_to_kept_objects(rt, target);
    }
    return target;
}

//
// new FinalizationRegistry(cleanup).
//
pub fn registry_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (call.new_target == undefined_value) {
        return throw_requires_new(rt, "FinalizationRegistry");
    }
    const cleanup = argument(call, 0);
    if (!object.is_callable(cleanup)) {
        return errors.throw_type_error(rt, "FinalizationRegistry: cleanup must be callable");
    }
    const prototype = try function.prototype_from_constructor(rt, call.new_target, .finalization_registry_prototype);
    const made = object.allocate_object(rt, RegistryObject, .finalization_registry, prototype);
    made.cleanup = cleanup;
    return object_layout.value_of_object(&made.object);
}

//
// Returns `this` as a FinalizationRegistry, else the TypeError naming the method.
//
pub fn this_registry(rt: *Runtime, this: Value, method: []const u8) Thrown!*RegistryObject {
    if (object_layout.is_class(this, .finalization_registry)) {
        return object_layout.layout_of(RegistryObject, this);
    }
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, "Method FinalizationRegistry.prototype.");
    errors.append_text(rt, &message, method);
    errors.append_text(rt, &message, " called on incompatible receiver ");
    errors.append_plain_value(rt, &message, this);
    return errors.throw_built(rt, .type_error, &message);
}

//
// FinalizationRegistry.prototype.register(target, heldValue, unregisterToken).
//
pub fn registry_register(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = try this_registry(rt, call.this, "register");
    const target = argument(call, 0);
    const held = argument(call, 1);
    var token = argument(call, 2);
    if (!can_be_held_weakly(rt, target)) {
        return errors.throw_type_error(rt, "FinalizationRegistry.prototype.register: invalid target");
    }
    if (conversions.same_value(rt, target, held)) {
        return errors.throw_type_error(rt, "FinalizationRegistry.prototype.register: target and holdings must not be same");
    }
    if (!can_be_held_weakly(rt, token)) {
        if (token != undefined_value) {
            return errors.throw_type_error(rt, "FinalizationRegistry.prototype.register: invalid unregister token");
        }
        token = empty_value;
    }
    const registry = object_layout.layout_of(RegistryObject, call.this);
    const grown = value_array.grow_value_array(rt, registry.cells, registry.count * 3, (registry.count + 1) * 3);
    const after = object_layout.layout_of(RegistryObject, call.this);
    value_array.set_weak(grown);
    after.cells = grown;
    const cell = value_array.values_of(grown)[after.count * 3 ..][0..3];
    cell[0] = target;
    cell[1] = held;
    cell[2] = token;
    after.count += 1;
    return undefined_value;
}

//
// FinalizationRegistry.prototype.unregister(unregisterToken): removes every cell with the
// token; returns whether one was removed.
//
pub fn registry_unregister(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const registry = try this_registry(rt, call.this, "unregister");
    const token = argument(call, 0);
    if (!can_be_held_weakly(rt, token)) {
        return errors.throw_type_error(rt, "Invalid unregisterToken");
    }
    if (registry.cells == 0) {
        return value_module.from_boolean(false);
    }
    const cells = value_array.values_of(registry.cells);
    var removed = false;
    var kept: u64 = 0;
    var position: u64 = 0;
    while (position < registry.count) : (position += 1) {
        const cell = cells[position * 3 ..][0..3];
        if (cell[2] != empty_value and conversions.same_value(rt, cell[2], token)) {
            removed = true;
            continue;
        }
        cells[kept * 3] = cell[0];
        cells[kept * 3 + 1] = cell[1];
        cells[kept * 3 + 2] = cell[2];
        kept += 1;
    }
    @memset(cells[kept * 3 .. registry.count * 3], undefined_value);
    registry.count = kept;
    return value_module.from_boolean(removed);
}

comptime {
    assert(@sizeOf(TableObject) % 8 == 0);
}

test {
    _ = @import("collections.test.zig");
}
