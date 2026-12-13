//
// Keeps one string cell for each distinct property name, so property tables compare keys by
// address. The intern table is an open-addressing set of string cell addresses in the runtime's
// own memory, keyed by the string's hash. It holds its strings weakly: the collector removes
// the ones nothing else reaches.
//

const std = @import("std");
const heap_module = @import("heap.zig");
const runtime_state = @import("runtime-state.zig");
const string = @import("string.zig");
const value_module = @import("value.zig");

const assert = std.debug.assert;
const CellHeader = heap_module.CellHeader;
const Runtime = runtime_state.Runtime;
const StringCell = string.StringCell;
const Value = value_module.Value;

//
// The entry of an empty slot and of a removed one.
//
pub const empty_entry: u64 = 0;
pub const removed_entry: u64 = 1;

//
// The capacity of the first table.
//
pub const initial_capacity: u64 = 1024;

//
// Returns the interned string with the units of a string value, interning its flat cell when
// none is interned yet.
//
pub fn intern_string(rt: *Runtime, value: Value) Value {
    const flat = string.flat_of(rt, value);
    if (flat.header.kind_bits & string.kind_bit_interned != 0) {
        return string.value_of_string(flat);
    }
    const flat_value = string.value_of_string(flat);
    const hash = string.hash_of(rt, flat_value);
    if (__find(rt, hash, flat_value, null)) |found| {
        return found;
    }
    __insert(rt, flat);
    return flat_value;
}

//
// Returns the interned string of Latin-1 bytes, making it when none is interned yet.
//
pub fn intern_latin1(rt: *Runtime, bytes: []const u8) Value {
    const hash = string.hash_of_latin1(bytes);
    if (__find(rt, hash, 0, bytes)) |found| {
        return found;
    }
    const made = string.string_from_latin1(rt, bytes);
    const flat = string.flat_of(rt, made);
    flat.hash = hash;
    __insert(rt, flat);
    return made;
}

//
// Returns the interned string of WTF-8 bytes.
//
pub fn intern_wtf8(rt: *Runtime, bytes: []const u8) Value {
    for (bytes) |byte| {
        if (byte >= 0x80) {
            return intern_string(rt, string.string_from_wtf8(rt, bytes));
        }
    }
    return intern_latin1(rt, bytes);
}

//
// Returns whether a string value is an interned string.
//
pub fn is_interned(value: Value) bool {
    assert(value_module.is_string(value));
    const header: *const CellHeader = @ptrFromInt(value_module.pointer_of(value));
    if (header.kind != .string) {
        return false;
    }
    return header.kind_bits & string.kind_bit_interned != 0;
}

//
// Looks up a string by hash and either a string value (when `bytes` is null) or Latin-1 bytes.
// Returns the interned string or null.
//
pub fn __find(rt: *Runtime, hash: u32, value: Value, bytes: ?[]const u8) ?Value {
    if (rt.intern_table.len == 0) {
        return null;
    }
    const mask = rt.intern_table.len - 1;
    var index: u64 = hash & mask;
    var probes: u64 = 0;
    while (probes < rt.intern_table.len) {
        const entry = rt.intern_table[index];
        if (entry == empty_entry) {
            return null;
        }
        if (entry != removed_entry) {
            const candidate: *StringCell = @ptrFromInt(entry);
            if (candidate.hash == hash) {
                const candidate_value = string.value_of_string(candidate);
                if (bytes) |latin1| {
                    if (string.equals_latin1(rt, candidate_value, latin1)) {
                        return candidate_value;
                    }
                } else {
                    if (string.compare(rt, candidate_value, value) == .eq) {
                        return candidate_value;
                    }
                }
            }
        }
        index = (index + 1) & mask;
        probes += 1;
    }
    return null;
}

//
// Adds a flat string cell to the table and sets its interned bit, growing the table first when
// it is half full.
//
pub fn __insert(rt: *Runtime, flat: *StringCell) void {
    assert(flat.hash != 0);
    if ((rt.intern_count + rt.intern_removed_count + 1) * 2 > rt.intern_table.len) {
        __insert_grow(rt);
    }
    const mask = rt.intern_table.len - 1;
    var index: u64 = flat.hash & mask;
    while (rt.intern_table[index] > removed_entry) {
        index = (index + 1) & mask;
    }
    if (rt.intern_table[index] == removed_entry) {
        rt.intern_removed_count -= 1;
    }
    rt.intern_table[index] = @intFromPtr(flat);
    rt.intern_count += 1;
    flat.header.kind_bits |= string.kind_bit_interned;
}

//
// Moves the table into one twice as large, or as large when most entries are removed ones.
//
pub fn __insert_grow(rt: *Runtime) void {
    const gpa = runtime_state.system_allocator(rt);
    var capacity: u64 = initial_capacity;
    if (rt.intern_table.len > 0) {
        capacity = rt.intern_table.len;
        if (rt.intern_count * 4 >= rt.intern_table.len) {
            capacity = rt.intern_table.len * 2;
        }
    }
    const table = gpa.alloc(u64, capacity) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    @memset(table, empty_entry);
    const old = rt.intern_table;
    rt.intern_table = table;
    rt.intern_count = 0;
    rt.intern_removed_count = 0;
    for (old) |entry| {
        if (entry > removed_entry) {
            const flat: *StringCell = @ptrFromInt(entry);
            const mask = capacity - 1;
            var index: u64 = flat.hash & mask;
            while (table[index] != empty_entry) {
                index = (index + 1) & mask;
            }
            table[index] = entry;
            rt.intern_count += 1;
        }
    }
    if (old.len > 0) {
        gpa.free(old);
    }
    assert(std.math.isPowerOfTwo(rt.intern_table.len));
}

//
// Removes every interned string the collector left unmarked, before the sweep frees it.
//
pub fn remove_unmarked_strings(rt: *Runtime) void {
    for (rt.intern_table) |*entry| {
        if (entry.* <= removed_entry) {
            continue;
        }
        const header: *const CellHeader = @ptrFromInt(entry.*);
        if (!header.marked) {
            entry.* = removed_entry;
            rt.intern_count -= 1;
            rt.intern_removed_count += 1;
        }
    }
}

//
// Frees the table, when a test's runtime ends.
//
pub fn deinit_intern_table(rt: *Runtime) void {
    if (rt.intern_table.len > 0) {
        runtime_state.system_allocator(rt).free(rt.intern_table);
    }
    rt.intern_table = &.{};
    rt.intern_count = 0;
    rt.intern_removed_count = 0;
}

test {
    _ = @import("intern.test.zig");
}
