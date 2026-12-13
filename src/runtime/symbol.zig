//
// Makes symbols: unique values with an optional description, used as property keys. Each symbol
// cell holds its description and a hash code fixed when it is made, so property tables can
// index symbol keys.
//

const std = @import("std");
const heap_module = @import("heap.zig");
const runtime_state = @import("runtime-state.zig");
const value_module = @import("value.zig");

const assert = std.debug.assert;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;

//
// A symbol cell.
//
pub const SymbolCell = extern struct {
    header: heap_module.CellHeader,

    //
    // The description: a string, or undefined.
    //
    description: Value,

    //
    // The hash code.
    //
    hash: u64,
};

//
// Makes a symbol with a description (a string or undefined).
//
pub fn create_symbol(rt: *Runtime, description: Value) Value {
    assert(description == value_module.undefined_value or value_module.is_string(description));
    const cell = heap_module.allocate_cell(rt, @sizeOf(SymbolCell), .symbol);
    const made: *SymbolCell = @ptrFromInt(cell);
    made.description = description;
    rt.symbol_hash_seed = rt.symbol_hash_seed *% 6364136223846793005 +% 1442695040888963407;
    made.hash = rt.symbol_hash_seed >> 16;
    return value_module.from_pointer(value_module.tag_symbol, cell);
}

//
// The bit of a symbol's hash word that marks a private name (#x), which property keys lists
// and proxies never show.
//
pub const private_bit: u64 = 1 << 63;

//
// Makes a private name: a symbol with the private bit, described by its source text "#x".
//
pub fn create_private_name(rt: *Runtime, description: Value) Value {
    const made = create_symbol(rt, description);
    const cell: *SymbolCell = @ptrFromInt(value_module.pointer_of(made));
    cell.hash |= private_bit;
    return made;
}

//
// Returns whether a symbol is a private name.
//
pub fn is_private(value: Value) bool {
    assert(value_module.is_symbol(value));
    const cell: *const SymbolCell = @ptrFromInt(value_module.pointer_of(value));
    return cell.hash & private_bit != 0;
}

//
// Returns a symbol's description.
//
pub fn description_of(value: Value) Value {
    const cell: *const SymbolCell = @ptrFromInt(value_module.pointer_of(value));
    assert(value_module.is_symbol(value));
    return cell.description;
}

//
// Returns a symbol's hash code.
//
pub fn hash_of(value: Value) u32 {
    assert(value_module.is_symbol(value));
    const cell: *const SymbolCell = @ptrFromInt(value_module.pointer_of(value));
    return @truncate(cell.hash);
}

test {
    _ = @import("symbol.test.zig");
}
