//
// Defines what a backend makes of one IR function: its machine code and the places in it that
// refer to something the linker places later, so the backends and the linker agree on one format
// whichever architecture the code is for.
//

const std = @import("std");
const ir = @import("ir.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;

//
// What a reference in the machine code points at.
//
pub const Target = union(enum) {
    //
    // A compiled function's code.
    //
    function: ir.FunctionId,

    //
    // A read-only data blob.
    //
    data: ir.DataId,

    //
    // A writable program cell.
    //
    global: ir.GlobalId,

    //
    // A runtime function, by its symbol name, which borrows the IR.
    //
    runtime_symbol: []const u8,
};

//
// How the linker writes the address of a target into the code. Each kind names the instruction
// field it patches, relative to the address of the field or instruction.
//
pub const RelocationKind = enum {
    //
    // x86_64: a 32-bit displacement relative to the end of the 4-byte field, as in `call rel32` and
    // `lea reg, [rip + disp32]`.
    //
    x86_64_pc_relative_32,

    //
    // aarch64: the 26-bit word offset of a `bl` instruction.
    //
    aarch64_branch_26,

    //
    // aarch64: the page offset of an `adrp` instruction, the 21-bit difference between the 4 KiB
    // pages of the instruction and the target.
    //
    aarch64_page_21,

    //
    // aarch64: the low 12 bits of the target in the `add` instruction after an `adrp`.
    //
    aarch64_page_offset_12,
};

//
// One place in a function's code that the linker patches.
//
pub const Relocation = struct {
    //
    // The byte offset of the field or instruction in the function's code.
    //
    offset: u32,

    //
    // How to patch it.
    //
    kind: RelocationKind,

    //
    // What it points at.
    //
    target: Target,
};

//
// The machine code of one function. The caller owns `code` and `relocations` and frees them with
// free_machine_function.
//
pub const MachineFunction = struct {
    //
    // The IR function's id.
    //
    id: ir.FunctionId,

    //
    // The machine code, which starts at the function's entry.
    //
    code: []u8,

    //
    // The places in `code` the linker patches.
    //
    relocations: []Relocation,
};

//
// The place in the source a run of a function's code comes from, at the code offset of the
// source_position instruction that marked it.
//
pub const CodePosition = struct {
    //
    // The offset in the code buffer where the run starts.
    //
    offset: u32,

    //
    // The line in the module's source, from 1.
    //
    line: u32,

    //
    // The column in the module's source, from 1.
    //
    column: u32,
};

//
// Frees the code and relocations of `function`.
//
pub fn free_machine_function(gpa: Allocator, function: *MachineFunction) void {
    assert(function.code.len > 0);

    gpa.free(function.code);
    gpa.free(function.relocations);
    function.* = undefined;
}

test {
    _ = @import("machine-code.test.zig");
}
