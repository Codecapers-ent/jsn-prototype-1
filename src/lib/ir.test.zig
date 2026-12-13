//
// Tests ir.zig: that is_valid_function accepts a function whose instructions stay inside its
// slots and labels and rejects each kind of instruction that reaches past them, and that
// __is_valid_function_call checks every field of a runtime call.
//

const std = @import("std");
const ir = @import("ir.zig");

const expect = std.testing.expect;

//
// The slot and label counts of every function the tests build: the six parameter slots and two of
// its own, and two labels.
//
const test_slot_count: u32 = ir.parameter_slot_count + 2;
const test_label_count: u32 = 2;

//
// Builds a function with test_slot_count slots and test_label_count labels holding
// `instructions`, so each test sets only the instructions it checks.
//
fn function_with_instructions(instructions: []const ir.Instruction) ir.Function {
    return .{
        .id = 0,
        .slot_count = test_slot_count,
        .label_count = test_label_count,
        .instructions = instructions,
    };
}

//
// Returns whether is_valid_function accepts a function holding only `instruction`.
//
fn is_valid_instruction(instruction: ir.Instruction) bool {
    const instructions = [_]ir.Instruction{instruction};
    const function = function_with_instructions(&instructions);
    return ir.is_valid_function(&function);
}

//
// Checks that a function with no instructions, and one using every kind of instruction inside its
// slots and labels, is valid.
//
test "is_valid_function accepts every instruction inside the function's slots and labels" {
    const empty = function_with_instructions(&.{});
    try expect(ir.is_valid_function(&empty));

    const last_slot = test_slot_count - 1;
    const last_label = test_label_count - 1;
    const arguments = [_]ir.Slot{ 0, last_slot };
    const instructions = [_]ir.Instruction{
        .{ .label = last_label },
        .{ .jump = last_label },
        .{ .load_constant = .{ .destination = last_slot, .value = ir.values.undefined_value } },
        .{ .move = .{ .destination = last_slot, .source = 0 } },
        .{ .load_field = .{ .destination = last_slot, .base = 0, .offset = 16 } },
        .{ .store_field = .{ .base = 0, .offset = 8, .source = last_slot } },
        .{ .address_of_slot = .{ .destination = last_slot, .slot = 0 } },
        .{ .load_function_address = .{ .destination = last_slot, .function = 99 } },
        .{ .load_data_address = .{ .destination = last_slot, .data = 99 } },
        .{ .load_global_address = .{ .destination = last_slot, .global = 99 } },
        .{ .call_runtime = .{
            .destination = last_slot,
            .function = "js_add",
            .arguments = &arguments,
            .on_exception = last_label,
        } },
        .{ .branch_if_equal = .{ .slot = last_slot, .value = 1, .target = last_label } },
        .{ .branch_if_not_equal = .{ .slot = last_slot, .value = 1, .target = last_label } },
        .{ .return_value = last_slot },
    };
    const function = function_with_instructions(&instructions);
    try expect(ir.is_valid_function(&function));
}

//
// Checks that each kind of instruction is rejected when one of its slots or labels is the first
// one past the function's, or when a field offset is not a multiple of 8.
//
test "is_valid_function rejects each instruction that reaches past the function" {
    const slot = test_slot_count;
    const label = test_label_count;

    try expect(!is_valid_instruction(.{ .label = label }));
    try expect(!is_valid_instruction(.{ .jump = label }));
    try expect(!is_valid_instruction(.{ .load_constant = .{ .destination = slot, .value = 0 } }));
    try expect(!is_valid_instruction(.{ .move = .{ .destination = slot, .source = 0 } }));
    try expect(!is_valid_instruction(.{ .move = .{ .destination = 0, .source = slot } }));
    try expect(!is_valid_instruction(
        .{ .load_field = .{ .destination = slot, .base = 0, .offset = 0 } },
    ));
    try expect(!is_valid_instruction(
        .{ .load_field = .{ .destination = 0, .base = slot, .offset = 0 } },
    ));
    try expect(!is_valid_instruction(
        .{ .load_field = .{ .destination = 0, .base = 0, .offset = 4 } },
    ));
    try expect(!is_valid_instruction(
        .{ .store_field = .{ .base = slot, .offset = 0, .source = 0 } },
    ));
    try expect(!is_valid_instruction(
        .{ .store_field = .{ .base = 0, .offset = 0, .source = slot } },
    ));
    try expect(!is_valid_instruction(
        .{ .store_field = .{ .base = 0, .offset = 12, .source = 0 } },
    ));
    try expect(!is_valid_instruction(.{ .address_of_slot = .{ .destination = slot, .slot = 0 } }));
    try expect(!is_valid_instruction(.{ .address_of_slot = .{ .destination = 0, .slot = slot } }));
    try expect(!is_valid_instruction(
        .{ .load_function_address = .{ .destination = slot, .function = 0 } },
    ));
    try expect(!is_valid_instruction(
        .{ .load_data_address = .{ .destination = slot, .data = 0 } },
    ));
    try expect(!is_valid_instruction(
        .{ .load_global_address = .{ .destination = slot, .global = 0 } },
    ));
    try expect(!is_valid_instruction(.{ .call_runtime = .{
        .destination = slot,
        .function = "js_add",
        .arguments = &.{},
        .on_exception = null,
    } }));
    try expect(!is_valid_instruction(
        .{ .branch_if_equal = .{ .slot = slot, .value = 0, .target = 0 } },
    ));
    try expect(!is_valid_instruction(
        .{ .branch_if_equal = .{ .slot = 0, .value = 0, .target = label } },
    ));
    try expect(!is_valid_instruction(
        .{ .branch_if_not_equal = .{ .slot = slot, .value = 0, .target = 0 } },
    ));
    try expect(!is_valid_instruction(
        .{ .branch_if_not_equal = .{ .slot = 0, .value = 0, .target = label } },
    ));
    try expect(!is_valid_instruction(.{ .return_value = slot }));
}

//
// Checks that is_valid_function stops at the first invalid instruction even when valid ones come
// before it.
//
test "is_valid_function rejects a function whose last instruction is invalid" {
    const instructions = [_]ir.Instruction{
        .{ .label = 0 },
        .{ .return_value = 0 },
        .{ .jump = test_label_count },
    };
    const function = function_with_instructions(&instructions);
    try expect(!ir.is_valid_function(&function));
}

//
// Checks __is_valid_function_call on a call with no destination and no exception label, with the
// most arguments allowed, and with each field reaching past the function in turn.
//
test "__is_valid_function_call checks the destination, label and every argument" {
    const function = function_with_instructions(&.{});
    const slot = test_slot_count;

    const no_fields = ir.CallRuntime{
        .destination = null,
        .function = "js_f",
        .arguments = &.{},
        .on_exception = null,
    };
    try expect(ir.__is_valid_function_call(&function, no_fields));

    const most_arguments = [_]ir.Slot{0} ** ir.runtime_argument_max;
    var call = no_fields;
    call.arguments = &most_arguments;
    try expect(ir.__is_valid_function_call(&function, call));

    const too_many_arguments = [_]ir.Slot{0} ** (ir.runtime_argument_max + 1);
    call = no_fields;
    call.arguments = &too_many_arguments;
    try expect(!ir.__is_valid_function_call(&function, call));

    call = no_fields;
    call.destination = slot - 1;
    try expect(ir.__is_valid_function_call(&function, call));
    call.destination = slot;
    try expect(!ir.__is_valid_function_call(&function, call));

    call = no_fields;
    call.on_exception = test_label_count - 1;
    try expect(ir.__is_valid_function_call(&function, call));
    call.on_exception = test_label_count;
    try expect(!ir.__is_valid_function_call(&function, call));

    const outside_argument = [_]ir.Slot{ 0, slot };
    call = no_fields;
    call.arguments = &outside_argument;
    try expect(!ir.__is_valid_function_call(&function, call));
}
