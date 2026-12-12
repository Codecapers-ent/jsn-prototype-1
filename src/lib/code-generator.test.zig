//
// Tests the code generator: that the executable has the layout code-generator.zig describes, with
// the right headers, machine code and strings, and that each helper writes the exact instruction
// bytes, compared against the encoding an assembler gives, written beside them.
//

const std = @import("std");
const ast = @import("ast.zig");
const code_generator = @import("code-generator.zig");
const elf_header = @import("elf-header.zig");
const resolver = @import("resolver.zig");

const elf = std.elf;
const expectEqual = std.testing.expectEqual;
const expectEqualSlices = std.testing.expectEqualSlices;
const expectEqualStrings = std.testing.expectEqualStrings;
const Allocator = std.mem.Allocator;

//
// Two modules, so the test covers a call into a second module and the address of a second string.
// The entry module's main logs "Hi" and calls farewell, which the second module exports and which
// logs an empty line.
//
const two_module_program = [2]ast.Module{
    .{
        .imports = &.{},
        .functions = &.{
            .{
                .name = "main",
                .offset = 9,
                .is_exported = false,
                .body = &.{
                    .{
                        .log_call = .{
                            .message = "Hi",
                        },
                    },
                    .{
                        .function_call = .{
                            .function_name = "farewell",
                            .offset = 40,
                        },
                    },
                },
            },
        },
        .entry_call = .{
            .function_name = "main",
            .offset = 60,
        },
    },
    .{
        .imports = &.{},
        .functions = &.{
            .{
                .name = "farewell",
                .offset = 16,
                .is_exported = true,
                .body = &.{
                    .{
                        .log_call = .{
                            .message = "",
                        },
                    },
                },
            },
        },
        .entry_call = null,
    },
};

//
// The resolution of two_module_program: main is function 0, farewell is function 1, and main's
// one call goes to farewell.
//
const two_module_resolution: resolver.Resolution = .{
    .call_targets = &.{1},
    .entry_function_index = 0,
};

//
// The exit_group code: mov eax, 231 / mov edi, <exit code> / syscall.
//
fn exit_code_bytes(comptime exit_code: u8) []const u8 {
    return "\xb8\xe7\x00\x00\x00" ++ "\xbf" ++ [_]u8{exit_code} ++ "\x00\x00\x00" ++ "\x0f\x05";
}

//
// Checks the whole executable for a two-module program, byte for byte after the headers.
//
test "generate_executable lays out headers, code and strings" {
    const gpa = std.testing.allocator;
    const executable = try code_generator.generate_executable(
        gpa,
        &two_module_program,
        &two_module_resolution,
    );
    defer gpa.free(executable);

    const headers_size = elf_header.headers_size;
    const code_size = 2 * code_generator.exit_sequence_size +
        2 * code_generator.call_sequence_size + 2 * code_generator.write_sequence_size + 2;
    try expectEqual(headers_size + code_size + "Hi\n\n".len, executable.len);

    var reader: std.Io.Reader = .fixed(executable);
    const header = try elf.Header.read(&reader);
    const code_address = elf_header.base_address + headers_size;
    try expectEqual(code_address + code_generator.exit_sequence_size, header.entry);

    const string_address = code_address + code_size;
    const code = executable[headers_size..][0..code_size];
    const expected_code = comptime exit_code_bytes(1) ++
        // call main, 12 bytes on from the end of the call, past the success code
        "\xe8\x0c\x00\x00\x00" ++
        exit_code_bytes(0) ++
        // main: mov eax, 1 / mov edi, 1 / movabs rsi, <first string> / mov edx, 3 / syscall
        "\xb8\x01\x00\x00\x00" ++ "\xbf\x01\x00\x00\x00" ++ "\x48\xbe" ++
        std.mem.toBytes(@as(u64, string_address)) ++ "\xba\x03\x00\x00\x00" ++ "\x0f\x05" ++
        // cmp rax, 3 / jne <failure>, 68 bytes back from the end of the jne
        "\x48\x3d\x03\x00\x00\x00" ++ "\x0f\x85" ++ std.mem.toBytes(@as(i32, -68)) ++
        // call farewell, 1 byte on from the end of the call, past main's ret / ret
        "\xe8\x01\x00\x00\x00" ++ "\xc3" ++
        // farewell: mov eax, 1 / mov edi, 1 / movabs rsi, <second string> / mov edx, 1 / syscall
        "\xb8\x01\x00\x00\x00" ++ "\xbf\x01\x00\x00\x00" ++ "\x48\xbe" ++
        std.mem.toBytes(@as(u64, string_address + 3)) ++ "\xba\x01\x00\x00\x00" ++ "\x0f\x05" ++
        // cmp rax, 1 / jne <failure>, 113 bytes back from the end of the jne / ret
        "\x48\x3d\x01\x00\x00\x00" ++ "\x0f\x85" ++ std.mem.toBytes(@as(i32, -113)) ++ "\xc3";
    try expectEqualSlices(u8, expected_code, code);
    try expectEqualStrings("Hi\n\n", executable[headers_size + code_size ..]);
}

//
// Checks a program whose one function has an empty body gets the failure code, the call, the
// success code and a lone `ret`.
//
test "generate_executable handles an empty function" {
    const gpa = std.testing.allocator;
    const modules = [1]ast.Module{
        .{
            .imports = &.{},
            .functions = &.{
                .{
                    .name = "main",
                    .offset = 9,
                    .is_exported = false,
                    .body = &.{},
                },
            },
            .entry_call = .{
                .function_name = "main",
                .offset = 19,
            },
        },
    };
    const resolution: resolver.Resolution = .{
        .call_targets = &.{},
        .entry_function_index = 0,
    };
    const executable = try code_generator.generate_executable(gpa, &modules, &resolution);
    defer gpa.free(executable);

    const expected_code = comptime exit_code_bytes(1) ++ "\xe8\x0c\x00\x00\x00" ++
        exit_code_bytes(0) ++ "\xc3";
    try expectEqualSlices(u8, expected_code, executable[elf_header.headers_size..]);
}

//
// Calls generate_executable with the allocator checkAllAllocationFailures gives, freeing the
// result.
//
fn generate_example(gpa: Allocator) !void {
    const executable = try code_generator.generate_executable(
        gpa,
        &two_module_program,
        &two_module_resolution,
    );
    gpa.free(executable);
}

//
// Checks generate_executable leaks no memory when its allocation fails.
//
test "generate_executable frees everything when an allocation fails" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, generate_example, .{});
}

//
// Checks __generate_executable_layout places each function after the entry code and the strings
// after the last function.
//
test "__generate_executable_layout works out every offset" {
    const gpa = std.testing.allocator;
    const layout = try code_generator.__generate_executable_layout(gpa, &two_module_program);
    defer gpa.free(layout.function_offsets);

    //
    // Headers 120, failure 12, entry call 5 and success 12 put main at 149. Main's write, call and
    // ret take 45 bytes, and farewell's write and ret take 40.
    //
    try expectEqualSlices(u32, &.{ 149, 194 }, layout.function_offsets);
    try expectEqual(234, layout.strings_offset);
    try expectEqual(238, layout.file_size);
}

//
// Calls __generate_executable_layout with the allocator checkAllAllocationFailures gives, freeing
// the result.
//
fn layout_example(gpa: Allocator) !void {
    const layout = try code_generator.__generate_executable_layout(gpa, &two_module_program);
    gpa.free(layout.function_offsets);
}

//
// Checks __generate_executable_layout leaks no memory when its allocation fails.
//
test "__generate_executable_layout frees everything when an allocation fails" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, layout_example, .{});
}

//
// Checks __generate_executable_append_call writes a call whose displacement counts from the end
// of the call.
//
test "__generate_executable_append_call writes the displacement to the target" {
    var buffer: [4 + 2 * code_generator.call_sequence_size]u8 = undefined;
    var bytes: std.ArrayList(u8) = .initBuffer(&buffer);
    bytes.appendSliceAssumeCapacity("\x00\x00\x00\x00");
    const code_address = elf_header.base_address + elf_header.headers_size;

    //
    // The first call ends at offset 9, so the code address plus 0x100 is 120 + 256 - 9 = 367
    // (0x16f) bytes on. The second ends at offset 14, so the code address is 120 - 14 = 106
    // (0x6a) bytes on.
    //
    code_generator.__generate_executable_append_call(&bytes, code_address + 0x100);
    code_generator.__generate_executable_append_call(&bytes, code_address);
    try expectEqualSlices(u8, "\xe8\x6f\x01\x00\x00" ++ "\xe8\x6a\x00\x00\x00", bytes.items[4..]);
}


//
// Checks __generate_executable_append_exit writes exit_group with the exit code.
//
test "__generate_executable_append_exit writes the exit code" {
    var buffer: [code_generator.exit_sequence_size]u8 = undefined;
    var bytes: std.ArrayList(u8) = .initBuffer(&buffer);
    code_generator.__generate_executable_append_exit(&bytes, 7);
    try expectEqualSlices(u8, exit_code_bytes(7), bytes.items);
}

//
// Checks __generate_executable_append_write writes the write call and a jump back to the failure
// address, counted from the address the bytes land at.
//
test "__generate_executable_append_write writes the write and the check" {
    var buffer: [4 + code_generator.write_sequence_size]u8 = undefined;
    var bytes: std.ArrayList(u8) = .initBuffer(&buffer);
    bytes.appendSliceAssumeCapacity("\x00\x00\x00\x00");
    code_generator.__generate_executable_append_write(&bytes, .{
        .string_address = 0x400100,
        .byte_count = 14,
        .failure_address = elf_header.base_address,
    });

    const expected =
        // mov eax, 1 / mov edi, 1 / movabs rsi, 0x400100 / mov edx, 14 / syscall
        "\xb8\x01\x00\x00\x00" ++ "\xbf\x01\x00\x00\x00" ++
        "\x48\xbe\x00\x01\x40\x00\x00\x00\x00\x00" ++ "\xba\x0e\x00\x00\x00" ++ "\x0f\x05" ++
        // cmp rax, 14 / jne -43: the jne ends 4 + 39 bytes after base_address
        "\x48\x3d\x0e\x00\x00\x00" ++ "\x0f\x85\xd5\xff\xff\xff";
    try expectEqualSlices(u8, expected, bytes.items[4..]);
}
