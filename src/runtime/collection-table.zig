//
// The table behind Map, Set, WeakMap and WeakSet: entries in insertion order as key and value
// pairs in a value array (a deleted entry's key is EMPTY, so iterators running over the array
// skip it), and an open-addressing hash index in a byte array cell that maps a key's hash to
// the entry's position. Keys compare with SameValueZero. The entries are compacted (deleted
// pairs dropped) only while no iterator or forEach is running over the collection.
//

const std = @import("std");
const bigint = @import("bigint.zig");
const conversions = @import("conversions.zig");
const heap_module = @import("heap.zig");
const object_layout = @import("object-layout.zig");
const runtime_state = @import("runtime-state.zig");
const string = @import("string.zig");
const value_array = @import("value-array.zig");
const value_module = @import("value.zig");

const assert = std.debug.assert;
const CollectionObject = object_layout.CollectionObject;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const empty_value = value_module.empty_value;

//
// A Map, Set, WeakMap or WeakSet: the layout inspect reads, then the number of iterators and
// forEach loops running over it, which forbids compacting the entries.
//
pub const TableObject = extern struct {
    collection: CollectionObject,

    //
    // Iterators not yet finished and forEach loops running.
    //
    active_iterators: u64,
};

//
// The smallest hash index, in slots.
//
pub const index_capacity_min: u64 = 8;

//
// Returns the slots of a hash index cell: word 1 is the slot count, then u32 slots holding an
// entry position + 1, or 0 for a free slot.
//
pub fn index_slots(cell: u64) []u32 {
    assert(cell != 0);
    const words: [*]u64 = @ptrFromInt(cell);
    const slots: [*]u32 = @ptrFromInt(cell + 16);
    return slots[0..words[1]];
}

//
// Allocates a hash index of `capacity` free slots (a power of two).
//
pub fn allocate_index(rt: *Runtime, capacity: u64) u64 {
    assert(std.math.isPowerOfTwo(capacity));
    const cell = heap_module.allocate_cell(rt, 16 + capacity * 4, .byte_array);
    const words: [*]u64 = @ptrFromInt(cell);
    words[1] = capacity;
    @memset(index_slots(cell), 0);
    return cell;
}

//
// Mixes 64 bits into a 32-bit hash.
//
pub fn mix(bits: u64) u32 {
    var x = bits;
    x ^= x >> 33;
    x *%= 0xff51afd7ed558ccd;
    x ^= x >> 33;
    return @truncate(x);
}

//
// The hash of a key, equal for keys SameValueZero calls equal: numbers by value (every NaN one
// hash, -0 with +0), strings by their units, BigInts by their number value, the rest by
// identity.
//
pub fn hash_of(rt: *Runtime, key: Value) u32 {
    if (value_module.is_number(key)) {
        const number = value_module.to_number_unchecked(key);
        if (std.math.isNan(number)) {
            return 0x7FF8_0001;
        }
        if (number == 0) {
            return 0;
        }
        return mix(@bitCast(number));
    }
    if (value_module.is_string(key)) {
        return string.hash_of(rt, key);
    }
    if (value_module.is_bigint(key)) {
        return mix(@bitCast(bigint.to_number(key)));
    }
    return mix(key);
}

//
// Returns a collection's table.
//
pub fn table_of(value: Value) *TableObject {
    return object_layout.layout_of(TableObject, value);
}

//
// Returns the entry pairs written so far, deleted ones included.
//
pub fn pairs_of(table: *const TableObject) []Value {
    const collection = &table.collection;
    if (collection.entries == 0) {
        return &.{};
    }
    return value_array.values_of(collection.entries)[0 .. collection.used * 2];
}

//
// Returns the position of the live entry whose key is SameValueZero to `key`, or null.
//
pub fn find(rt: *Runtime, table: *const TableObject, key: Value) ?u64 {
    const collection = &table.collection;
    if (collection.index == 0) {
        return null;
    }
    const slots = index_slots(collection.index);
    const pairs = pairs_of(table);
    const mask = slots.len - 1;
    var slot = hash_of(rt, key) & mask;
    while (slots[slot] != 0) {
        const position = slots[slot] - 1;
        const stored = pairs[position * 2];
        if (stored != empty_value and conversions.same_value_zero(rt, stored, key)) {
            return position;
        }
        slot = (slot + 1) & mask;
    }
    return null;
}

//
// Returns the value stored for `key`, or null when absent.
//
pub fn get(rt: *Runtime, table: *const TableObject, key: Value) ?Value {
    const position = find(rt, table, key) orelse return null;
    return pairs_of(table)[position * 2 + 1];
}

//
// Sets the value of `key`: replaces it when present, else appends a new entry. The caller has
// turned -0 into +0.
//
pub fn put(rt: *Runtime, table_value: Value, key: Value, value: Value) void {
    assert(key != empty_value);
    var table = table_of(table_value);
    if (find(rt, table, key)) |position| {
        pairs_of(table)[position * 2 + 1] = value;
        return;
    }
    __reserve(rt, table_value);
    table = table_of(table_value);
    const collection = &table.collection;
    const position = collection.used;
    const values = value_array.values_of(collection.entries);
    values[position * 2] = key;
    values[position * 2 + 1] = value;
    collection.used += 1;
    collection.size += 1;
    __insert_slot(rt, collection.index, key, position);
}

//
// Makes room for one more entry: grows the entries and, when the index would be over half
// full, compacts (when no iterator runs) and rebuilds the index.
//
pub fn __reserve(rt: *Runtime, table_value: Value) void {
    const table = table_of(table_value);
    const collection = &table.collection;
    const needed = (collection.used + 1) * 2;
    var compacted = false;
    if (needed > value_array.capacity_of(collection.entries)) {
        if (table.active_iterators == 0 and collection.used > collection.size * 2) {
            compact(table);
            compacted = true;
        }
        const grown = value_array.grow_value_array(rt, collection.entries, collection.used * 2, (collection.used + 1) * 2);
        const class: object_layout.ObjectClass = @enumFromInt(table.collection.object.header.class);
        if (class == .weak_map or class == .weak_set) {
            value_array.set_weak(grown);
        }
        table_of(table_value).collection.entries = grown;
    }
    const current = &table_of(table_value).collection;
    var capacity: u64 = 0;
    if (current.index != 0) {
        capacity = index_slots(current.index).len;
    }
    if (compacted or (current.used + 1) * 2 > capacity) {
        rebuild_index(rt, table_value);
    }
}

//
// Drops deleted pairs from the entries, keeping insertion order. Only while no iterator runs.
//
pub fn compact(table: *TableObject) void {
    assert(table.active_iterators == 0);
    const collection = &table.collection;
    const pairs = pairs_of(table);
    var kept: u64 = 0;
    var position: u64 = 0;
    while (position < collection.used) : (position += 1) {
        if (pairs[position * 2] == empty_value) {
            continue;
        }
        pairs[kept * 2] = pairs[position * 2];
        pairs[kept * 2 + 1] = pairs[position * 2 + 1];
        kept += 1;
    }
    @memset(pairs[kept * 2 ..], value_module.undefined_value);
    collection.used = kept;
    assert(kept == collection.size);
}

//
// Makes a new index for the entries, sized for twice the room they need.
//
pub fn rebuild_index(rt: *Runtime, table_value: Value) void {
    const used = table_of(table_value).collection.used;
    const capacity = @max(index_capacity_min, std.math.ceilPowerOfTwoAssert(u64, (used + 1) * 4));
    const index = allocate_index(rt, capacity);
    const table = table_of(table_value);
    const pairs = pairs_of(table);
    var position: u64 = 0;
    while (position < table.collection.used) : (position += 1) {
        if (pairs[position * 2] != empty_value) {
            __insert_slot(rt, index, pairs[position * 2], position);
        }
    }
    table.collection.index = index;
}

//
// Puts an entry's position in the first free slot of its key's probe sequence.
//
pub fn __insert_slot(rt: *Runtime, index: u64, key: Value, position: u64) void {
    const slots = index_slots(index);
    const mask = slots.len - 1;
    var slot = hash_of(rt, key) & mask;
    while (slots[slot] != 0) {
        slot = (slot + 1) & mask;
    }
    slots[slot] = @intCast(position + 1);
}

//
// Deletes the entry of `key`: its key becomes EMPTY (its index slot stays as a marker that
// probing walks past). Returns whether it was present.
//
pub fn remove(rt: *Runtime, table: *TableObject, key: Value) bool {
    const position = find(rt, table, key) orelse return false;
    const pairs = pairs_of(table);
    pairs[position * 2] = empty_value;
    pairs[position * 2 + 1] = value_module.undefined_value;
    table.collection.size -= 1;
    return true;
}

//
// Deletes every entry. Running iterators keep their position and see entries added later.
//
pub fn clear(table: *TableObject) void {
    const pairs = pairs_of(table);
    var position: u64 = 0;
    while (position < table.collection.used) : (position += 1) {
        pairs[position * 2] = empty_value;
        pairs[position * 2 + 1] = value_module.undefined_value;
    }
    table.collection.size = 0;
    if (table.active_iterators == 0) {
        table.collection.used = 0;
        if (table.collection.index != 0) {
            @memset(index_slots(table.collection.index), 0);
        }
    }
}

test {
    _ = @import("collection-table.test.zig");
}
