//
// Tests machine-code.zig.
//

const std = @import("std");
const machine_code = @import("machine-code.zig");

const expectEqual = std.testing.expectEqual;

//
// Checks free_machine_function frees the code and the relocations of a function that has both, so
// the testing allocator finds no leak.
//
test "free_machine_function frees the code and the relocations" {
    const gpa = std.testing.allocator;
    const code = try gpa.dupe(u8, "\xe8\x00\x00\x00\x00\xc3");
    errdefer gpa.free(code);
    const relocations = try gpa.alloc(machine_code.Relocation, 1);
    relocations[0] = .{
        .offset = 1,
        .kind = .x86_64_pc_relative_32,
        .target = .{ .runtime_symbol = "jsn_add" },
    };
    var function = machine_code.MachineFunction{
        .id = 7,
        .code = code,
        .relocations = relocations,
    };
    try expectEqual(1, function.relocations[0].offset);
    machine_code.free_machine_function(std.testing.allocator, &function);
}

//
// Checks free_machine_function frees a function with code and no relocations.
//
test "free_machine_function frees a function with no relocations" {
    const gpa = std.testing.allocator;
    var function = machine_code.MachineFunction{
        .id = 0,
        .code = try gpa.dupe(u8, "\xc3"),
        .relocations = &.{},
    };
    machine_code.free_machine_function(gpa, &function);
}
