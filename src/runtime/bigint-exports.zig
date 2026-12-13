//
// The runtime ABI exports for BigInt literals.
//

const std = @import("std");
const bigint = @import("bigint.zig");
const runtime_state = @import("runtime-state.zig");
const value_module = @import("value.zig");

const Runtime = runtime_state.Runtime;
const Value = value_module.Value;

//
// The BigInt a literal's source text (with its prefix and n) stands for, cached in the program
// global `cell` (0 until first use). Never throws.
//
pub export fn jsn_bigint_constant(rt: *Runtime, cell: u64, bytes: u64, length: u64) callconv(.c) Value {
    const slot: *Value = @ptrFromInt(cell);
    if (slot.* == 0) {
        const text: [*]const u8 = @ptrFromInt(bytes);
        slot.* = bigint.from_literal(rt, text[0..length]);
    }
    return slot.*;
}

test {
    _ = @import("bigint-exports.test.zig");
}
