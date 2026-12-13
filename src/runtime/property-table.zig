//
// Stores an object's own properties in insertion order, in one heap cell: the counts, then one
// entry of four words per property (key, value or getter, setter, attributes), then, once there
// are more than linear_search_max entries, an open-addressing index from key hash to entry. Keys
// are normalized property keys (an interned string, a symbol or a number that is an array
// index), so two keys are the same key exactly when their words are equal. A deleted entry keeps
// its place with the empty marker as its key until the table is rebuilt.
//

const std = @import("std");
const heap_module = @import("heap.zig");
const runtime_state = @import("runtime-state.zig");
const string = @import("string.zig");
const symbol = @import("symbol.zig");
const value_module = @import("value.zig");

const assert = std.debug.assert;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;

//
// The attribute bits of an entry.
//
pub const attribute = struct {
    pub const writable: u64 = 1 << 0;
    pub const enumerable: u64 = 1 << 1;
    pub const configurable: u64 = 1 << 2;
    pub const accessor: u64 = 1 << 3;

    //
    // The attributes of a property made by assignment or CreateDataProperty.
    //
    pub const default_data: u64 = writable | enumerable | configurable;
};

//
// The most entries a table searches one by one before it keeps an index.
//
pub const linear_search_max: u32 = 8;

//
// The table's counts and capacities, the first words of the cell.
//
pub const TableHeader = extern struct {
    header: heap_module.CellHeader,

    //
    // How many entries are used, deleted ones included.
    //
    used: u32,

    //
    // How many entries hold a property.
    //
    live: u32,

    //
    // How many entries fit.
    //
    capacity: u32,

    //
    // How many slots the index has: 0 or a power of two at least twice the capacity.
    //
    index_capacity: u32,
};

//
// One property.
//
pub const Entry = extern struct {
    //
    // The property key, or the empty marker for a deleted entry.
    //
    key: Value,

    //
    // A data property's value, or an accessor's getter (undefined for none).
    //
    value: Value,

    //
    // An accessor's setter (undefined for none); unused for a data property.
    //
    setter: Value,

    //
    // The attribute bits.
    //
    attributes: u64,
};

comptime {
    assert(@sizeOf(TableHeader) == 24);
    assert(@sizeOf(Entry) == 32);
}

//
// Returns the header of a table cell.
//
pub fn header_of(table: u64) *TableHeader {
    assert(table != 0);
    const header: *TableHeader = @ptrFromInt(table);
    assert(header.header.kind == .property_table);
    return header;
}

//
// Returns the entries of a table cell, used ones and the rest.
//
pub fn entries_of(table: u64) []Entry {
    const header = header_of(table);
    const entries: [*]Entry = @ptrFromInt(table + @sizeOf(TableHeader));
    return entries[0..header.capacity];
}

//
// Returns the index slots of a table cell.
//
pub fn index_of(table: u64) []u32 {
    const header = header_of(table);
    const slots: [*]u32 = @ptrFromInt(table + @sizeOf(TableHeader) + @as(u64, header.capacity) * @sizeOf(Entry));
    return slots[0..header.index_capacity];
}

//
// Allocates an empty table with room for `capacity` entries.
//
pub fn allocate_table(rt: *Runtime, capacity: u32) u64 {
    assert(capacity > 0);
    var index_capacity: u32 = 0;
    if (capacity > linear_search_max) {
        index_capacity = std.math.ceilPowerOfTwoAssert(u32, capacity * 2);
    }
    const size = @sizeOf(TableHeader) + @as(u64, capacity) * @sizeOf(Entry) + @as(u64, index_capacity) * 4;
    const table = heap_module.allocate_cell(rt, size, .property_table);
    const header = header_of(table);
    header.capacity = capacity;
    header.index_capacity = index_capacity;
    assert(header.used == 0);
    return table;
}

//
// Returns the hash of a normalized property key.
//
pub fn key_hash(rt: *Runtime, key: Value) u32 {
    if (value_module.is_string(key)) {
        return string.hash_of(rt, key);
    }
    if (value_module.is_symbol(key)) {
        return symbol.hash_of(key);
    }
    assert(value_module.is_number(key));
    const mixed = key *% 0x9E37_79B9_7F4A_7C15;
    return @truncate(mixed >> 32);
}

//
// Returns the entry index of a key in a table, or null.
//
pub fn find_entry(rt: *Runtime, table: u64, key: Value) ?u32 {
    if (table == 0) {
        return null;
    }
    assert(key != value_module.empty_value);
    const header = header_of(table);
    const entries = entries_of(table);
    if (header.index_capacity == 0) {
        for (entries[0..header.used], 0..) |entry, position| {
            if (entry.key == key) {
                return @intCast(position);
            }
        }
        return null;
    }
    const slots = index_of(table);
    const mask = header.index_capacity - 1;
    var slot = key_hash(rt, key) & mask;
    while (slots[slot] != 0) {
        const position = slots[slot] - 1;
        if (entries[position].key == key) {
            return position;
        }
        slot = (slot + 1) & mask;
    }
    return null;
}

//
// Adds a property that the table does not have, rebuilding the table into a larger cell when
// it is full. Returns the table's address, which changes when it was rebuilt.
//
pub fn add_entry(rt: *Runtime, table: u64, key: Value, value: Value, setter: Value, attributes: u64) u64 {
    assert(key != value_module.empty_value);
    var current = table;
    if (current == 0) {
        current = allocate_table(rt, 4);
    } else {
        const header = header_of(current);
        if (header.used == header.capacity) {
            var capacity = header.live * 2;
            if (capacity < 4) {
                capacity = 4;
            }
            current = rebuild_table(rt, current, capacity);
        }
    }
    const header = header_of(current);
    assert(header.used < header.capacity);
    const position = header.used;
    entries_of(current)[position] = .{
        .key = key,
        .value = value,
        .setter = setter,
        .attributes = attributes,
    };
    header.used += 1;
    header.live += 1;
    if (header.index_capacity > 0) {
        __add_to_index(rt, current, position);
    }
    return current;
}

//
// Puts an entry in a table's index.
//
pub fn __add_to_index(rt: *Runtime, table: u64, position: u32) void {
    const header = header_of(table);
    const slots = index_of(table);
    const mask = header.index_capacity - 1;
    var slot = key_hash(rt, entries_of(table)[position].key) & mask;
    while (slots[slot] != 0) {
        slot = (slot + 1) & mask;
    }
    slots[slot] = position + 1;
}

//
// Copies the live entries of a table, in order, into a new table with room for `capacity`
// entries, dropping deleted ones. Returns the new table.
//
pub fn rebuild_table(rt: *Runtime, table: u64, capacity: u32) u64 {
    const old_header = header_of(table);
    assert(capacity >= old_header.live);
    const rebuilt = allocate_table(rt, capacity);
    const header = header_of(rebuilt);
    const old_entries = entries_of(table)[0..old_header.used];
    const entries = entries_of(rebuilt);
    for (old_entries) |entry| {
        if (entry.key == value_module.empty_value) {
            continue;
        }
        entries[header.used] = entry;
        if (header.index_capacity > 0) {
            header.used += 1;
            __add_to_index(rt, rebuilt, header.used - 1);
        } else {
            header.used += 1;
        }
    }
    header.live = header.used;
    return rebuilt;
}

//
// Deletes an entry, keeping its place so the insertion order of the others holds.
//
pub fn remove_entry(table: u64, position: u32) void {
    const header = header_of(table);
    const entries = entries_of(table);
    assert(position < header.used);
    assert(entries[position].key != value_module.empty_value);
    entries[position].key = value_module.empty_value;
    entries[position].value = value_module.undefined_value;
    entries[position].setter = value_module.undefined_value;
    header.live -= 1;
}

//
// Returns how many properties a table holds.
//
pub fn live_count(table: u64) u32 {
    if (table == 0) {
        return 0;
    }
    return header_of(table).live;
}

test {
    _ = @import("property-table.test.zig");
}
