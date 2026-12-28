//
// Defines the intermediate representation between lowering and the machine code backends: each
// compiled JavaScript function is a list of simple instructions over 8-byte frame slots, which
// either backend turns into machine code one instruction at a time. Every JavaScript operation
// is a call to a runtime function, so the instructions only move 64-bit words, branch and call.
//

const std = @import("std");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;

//
// A frame slot: 8 bytes of the function's stack frame. Slots 0 to 5 hold the function's six
// parameters, in the order of parameter_slots.
//
pub const Slot = u32;

//
// A place in a function's instructions that jumps and branches go to, numbered from 0 within the
// function.
//
pub const Label = u32;

//
// A compiled function anywhere in the program, numbered by the linker's program-wide list.
//
pub const FunctionId = u32;

//
// A blob of read-only data, numbered by the linker's program-wide list.
//
pub const DataId = u32;

//
// An 8-byte writable cell of the program, zero when the program starts, numbered by the linker's
// program-wide list.
//
pub const GlobalId = u32;

//
// The slots the backend's prologue stores the six parameters of a compiled function in: the
// runtime state, the function called, `this`, the argument count, the pointer to the arguments
// and `new.target`.
//
pub const parameter_slots = struct {
    pub const runtime: Slot = 0;
    pub const callee: Slot = 1;
    pub const this: Slot = 2;
    pub const argument_count: Slot = 3;
    pub const arguments: Slot = 4;
    pub const new_target: Slot = 5;
};

//
// How many parameter slots every function has, so its own slots start after them.
//
pub const parameter_slot_count: u32 = 6;

//
// The most arguments a runtime function takes, all in registers in either calling convention.
//
pub const runtime_argument_max: u32 = 6;

//
// The NaN-boxed values the instructions compare and load, so lowering and the runtime agree on
// them.
//
pub const values = struct {
    pub const undefined_value: u64 = 0xFFFA_0000_0000_0000;
    pub const null_value: u64 = 0xFFFA_0000_0000_0001;
    pub const false_value: u64 = 0xFFFA_0000_0000_0002;
    pub const true_value: u64 = 0xFFFA_0000_0000_0003;
    pub const empty_value: u64 = 0xFFFA_0000_0000_0004;
    pub const exception_value: u64 = 0xFFFA_0000_0000_0005;
};

//
// A place in a module's source text: its line and column, both counted from 1, the column in
// UTF-16 code units as V8 counts it.
//
pub const SourcePosition = struct {
    //
    // The line, from 1.
    //
    line: u32,

    //
    // The column, from 1.
    //
    column: u32,
};

//
// One instruction.
//
pub const Instruction = union(enum) {
    //
    // Marks the place of a label.
    //
    label: Label,

    //
    // Goes to a label.
    //
    jump: Label,

    //
    // Puts a 64-bit constant in a slot.
    //
    load_constant: LoadConstant,

    //
    // Copies one slot to another.
    //
    move: Move,

    //
    // Loads the 64-bit word at the pointer in `base` plus `offset`.
    //
    load_field: LoadField,

    //
    // Stores a slot at the pointer in `base` plus `offset`.
    //
    store_field: StoreField,

    //
    // Puts the address of a slot in a slot, so consecutive slots can be passed as an array.
    //
    address_of_slot: AddressOfSlot,

    //
    // Puts the code address of a compiled function in a slot.
    //
    load_function_address: LoadFunctionAddress,

    //
    // Puts the address of a read-only data blob in a slot.
    //
    load_data_address: LoadDataAddress,

    //
    // Puts the address of a writable program cell in a slot.
    //
    load_global_address: LoadGlobalAddress,

    //
    // Calls a runtime function.
    //
    call_runtime: CallRuntime,

    //
    // Goes to a label when a slot holds a constant.
    //
    branch_if_equal: Branch,

    //
    // Goes to a label when a slot does not hold a constant.
    //
    branch_if_not_equal: Branch,

    //
    // Returns a slot's value from the function.
    //
    return_value: Slot,

    //
    // Marks where in the module's source text the code that follows comes from, as V8's call
    // sites report it: the place of the call that the next runtime calls make. It emits no
    // code; the backends note the code offset it falls at, which the linker turns into the
    // program's table of call positions (docs/call-sites.md).
    //
    source_position: SourcePosition,
};

//
// The fields of load_constant.
//
pub const LoadConstant = struct {
    //
    // The slot to write.
    //
    destination: Slot,

    //
    // The 64-bit value.
    //
    value: u64,
};

//
// The fields of move.
//
pub const Move = struct {
    //
    // The slot to write.
    //
    destination: Slot,

    //
    // The slot to read.
    //
    source: Slot,
};

//
// The fields of load_field.
//
pub const LoadField = struct {
    //
    // The slot to write.
    //
    destination: Slot,

    //
    // The slot holding the raw pointer.
    //
    base: Slot,

    //
    // The byte offset from the pointer, a multiple of 8.
    //
    offset: u32,
};

//
// The fields of store_field.
//
pub const StoreField = struct {
    //
    // The slot holding the raw pointer.
    //
    base: Slot,

    //
    // The byte offset from the pointer, a multiple of 8.
    //
    offset: u32,

    //
    // The slot to store.
    //
    source: Slot,
};

//
// The fields of address_of_slot.
//
pub const AddressOfSlot = struct {
    //
    // The slot to write the address to.
    //
    destination: Slot,

    //
    // The slot whose address is taken.
    //
    slot: Slot,
};

//
// The fields of load_function_address.
//
pub const LoadFunctionAddress = struct {
    //
    // The slot to write.
    //
    destination: Slot,

    //
    // The function.
    //
    function: FunctionId,
};

//
// The fields of load_data_address.
//
pub const LoadDataAddress = struct {
    //
    // The slot to write.
    //
    destination: Slot,

    //
    // The data blob.
    //
    data: DataId,
};

//
// The fields of load_global_address.
//
pub const LoadGlobalAddress = struct {
    //
    // The slot to write.
    //
    destination: Slot,

    //
    // The cell.
    //
    global: GlobalId,
};

//
// The fields of call_runtime.
//
pub const CallRuntime = struct {
    //
    // The slot to write the result to, or null to drop it.
    //
    destination: ?Slot,

    //
    // The runtime function's symbol name, such as "jsn_add".
    //
    function: []const u8,

    //
    // The slots passed as the arguments, in order, at most runtime_argument_max.
    //
    arguments: []const Slot,

    //
    // Where to go when the result is the exception value, or null when the function cannot throw.
    //
    on_exception: ?Label,
};

//
// The fields of branch_if_equal and branch_if_not_equal.
//
pub const Branch = struct {
    //
    // The slot compared.
    //
    slot: Slot,

    //
    // The constant it is compared with.
    //
    value: u64,

    //
    // Where to go.
    //
    target: Label,
};

//
// One compiled function: its instructions and how many slots and labels they use.
//
pub const Function = struct {
    //
    // The program-wide id of the function.
    //
    id: FunctionId,

    //
    // The number of slots, the parameter slots included.
    //
    slot_count: u32,

    //
    // The number of labels.
    //
    label_count: u32,

    //
    // The instructions, in order.
    //
    instructions: []const Instruction,

    //
    // The read-only data blob of the function's FunctionInfo record, or null for a function
    // with none, so the linker can list each function's record in the program's table of
    // functions for call sites.
    //
    info: ?DataId = null,
};


//
// A place in a data blob that holds the 64-bit address of a compiled function, which the linker
// writes once it knows where the function is.
//
pub const FunctionReference = struct {
    //
    // The byte offset in the blob, a multiple of 8.
    //
    offset: u32,

    //
    // The function.
    //
    function: FunctionId,
};

//
// A place in a data blob that holds the 64-bit address of another data blob.
//
pub const DataReference = struct {
    //
    // The byte offset in the blob, a multiple of 8.
    //
    offset: u32,

    //
    // The data blob.
    //
    data: DataId,
};

//
// A blob of read-only data: string bytes, a function info record or a template record, with the
// addresses in it that the linker fills in.
//
pub const DataBlob = struct {
    //
    // The program-wide id of the blob.
    //
    id: DataId,

    //
    // The bytes. Where a reference goes, they are zero.
    //
    bytes: []const u8,

    //
    // The alignment the blob needs, a power of two from 1 to 8.
    //
    alignment: u32,

    //
    // The function addresses in the blob.
    //
    function_references: []const FunctionReference,

    //
    // The data addresses in the blob.
    //
    data_references: []const DataReference,
};

//
// Checks that `function`'s instructions use only its slots and labels and that each runtime call
// has at most runtime_argument_max arguments, so a lowering bug shows up before the backend.
// Returns whether it is valid.
//
pub fn is_valid_function(function: *const Function) bool {
    assert(function.slot_count >= parameter_slot_count);

    for (function.instructions) |instruction| {
        const is_valid = switch (instruction) {
            .label, .jump => |label| label < function.label_count,
            .load_constant => |fields| fields.destination < function.slot_count,
            .move => |fields| fields.destination < function.slot_count and
                fields.source < function.slot_count,
            .load_field => |fields| fields.destination < function.slot_count and
                fields.base < function.slot_count and fields.offset % 8 == 0,
            .store_field => |fields| fields.source < function.slot_count and
                fields.base < function.slot_count and fields.offset % 8 == 0,
            .address_of_slot => |fields| fields.destination < function.slot_count and
                fields.slot < function.slot_count,
            .load_function_address => |fields| fields.destination < function.slot_count,
            .load_data_address => |fields| fields.destination < function.slot_count,
            .load_global_address => |fields| fields.destination < function.slot_count,
            .call_runtime => |fields| __is_valid_function_call(function, fields),
            .branch_if_equal, .branch_if_not_equal => |fields| fields.slot < function.slot_count and
                fields.target < function.label_count,
            .return_value => |slot| slot < function.slot_count,
            .source_position => |position| position.line >= 1 and position.column >= 1,
        };
        if (!is_valid) {
            return false;
        }
    }
    return true;
}

//
// Returns whether the call_runtime `call` uses only `function`'s slots and labels.
//
pub fn __is_valid_function_call(function: *const Function, call: CallRuntime) bool {
    assert(call.function.len > 0);

    if (call.arguments.len > runtime_argument_max) {
        return false;
    }
    if (call.destination) |destination| {
        if (destination >= function.slot_count) {
            return false;
        }
    }
    if (call.on_exception) |label| {
        if (label >= function.label_count) {
            return false;
        }
    }
    for (call.arguments) |argument| {
        if (argument >= function.slot_count) {
            return false;
        }
    }
    return true;
}

test {
    _ = @import("ir.test.zig");
}
