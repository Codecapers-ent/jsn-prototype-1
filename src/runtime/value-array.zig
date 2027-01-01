//
// Makes value arrays: heap cells that hold a capacity and that many values, for an array's dense
// elements, a function's bound arguments, a promise's reactions and the key lists of the object
// model. Their owner keeps the count of values in use; the collector traces every value up to the
// capacity, so unused values are kept as undefined.
//

const std = @import("std");
const heap_module = @import("heap.zig");
const runtime_state = @import("runtime-state.zig");
const value_module = @import("value.zig");

const assert = std.debug.assert;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;

//
// The most values a value array holds, so its size fits the heap's 48-bit addresses with room
// to spare.
//
pub const capacity_max: u64 = 1 << 32;

//
// The kind bit of a value array whose owner holds its values weakly: the entries of a WeakMap or a
// WeakSet and the cells of a FinalizationRegistry. The collector leaves the values alone when it
// reaches such an array by any other way than its owner, as by a word left on the stack.
//
pub const kind_bit_weak: u6 = 1;

//
// Allocates a value array of `capacity` values, each undefined.
//
pub fn allocate_value_array(rt: *Runtime, capacity: u64) u64 {
    assert(capacity <= capacity_max);
    const cell = heap_module.allocate_cell(rt, 16 + @max(capacity, 1) * 8, .value_array);
    const words: [*]u64 = @ptrFromInt(cell);
    words[1] = capacity;
    @memset(words[2 .. 2 + capacity], value_module.undefined_value);
    return cell;
}

//
// Returns the values of a value array, up to its capacity.
//
pub fn values_of(cell: u64) []Value {
    assert(cell != 0);
    const words: [*]u64 = @ptrFromInt(cell);
    const header: *const heap_module.CellHeader = @ptrFromInt(cell);
    assert(header.kind == .value_array);
    return words[2 .. 2 + words[1]];
}

//
// Returns a value array's capacity, 0 for no array.
//
pub fn capacity_of(cell: u64) u64 {
    if (cell == 0) {
        return 0;
    }
    return values_of(cell).len;
}

//
// Returns a value array with room for at least `needed` values that starts with the first
// `count` values of `cell` (which may be 0 for none): `cell` itself when it has room, else a new
// one, at least twice as large.
//
pub fn grow_value_array(rt: *Runtime, cell: u64, count: u64, needed: u64) u64 {
    assert(count <= needed);
    const capacity = capacity_of(cell);
    if (needed <= capacity) {
        return cell;
    }
    var new_capacity = @max(needed, capacity * 2, 4);
    if (new_capacity > capacity_max) {
        new_capacity = @max(needed, capacity_max);
    }
    const grown = allocate_value_array(rt, new_capacity);
    if (count > 0) {
        @memcpy(values_of(grown)[0..count], values_of(cell)[0..count]);
    }
    return grown;
}

//
// Marks a value array as one whose owner holds its values weakly.
//
pub fn set_weak(cell: u64) void {
    assert(cell != 0);
    const header: *heap_module.CellHeader = @ptrFromInt(cell);
    assert(header.kind == .value_array);
    header.kind_bits |= kind_bit_weak;
}

//
// Makes a value array holding a copy of `values`.
//
pub fn value_array_from(rt: *Runtime, values: []const Value) u64 {
    const cell = allocate_value_array(rt, values.len);
    @memcpy(values_of(cell), values);
    return cell;
}

test {
    _ = @import("value-array.test.zig");
}
