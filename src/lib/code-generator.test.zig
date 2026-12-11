//
// Tests the code generator: that the executable has the layout code-generator.zig describes, with
// the right headers, machine code and strings, and that each helper writes the exact instruction
// bytes, compared against the encoding an assembler gives, written beside them.
//

const std = @import("std");
const ast = @import("ast.zig");
const code_generator = @import("code-generator.zig");
const elf_header = @import("elf-header.zig");

const elf = std.elf;
const expectEqual = std.testing.expectEqual;
const expectEqualSlices = std.testing.expectEqualSlices;
const expectEqualStrings = std.testing.expectEqualStrings;
const Allocator = std.mem.Allocator;

//
// A program with two console.log calls, so the test covers the address of a second string.
//
const two_call_program: ast.Program = .{
    .function = .{
        .name = "main",
        .body = &.{
            .{
                .message = "Hi",
            },
            .{
                .message = "",
            },
        },
    },
    .entry_call = .{
        .function_name = "main",
    },
};

//
// The exit_group code: mov eax, 231 / mov edi, <exit code> / syscall.
//
fn exit_code_bytes(comptime exit_code: u8) []const u8 {
    return "\xb8\xe7\x00\x00\x00" ++ "\xbf" ++ [_]u8{exit_code} ++ "\x00\x00\x00" ++ "\x0f\x05";
}

//
// Checks the whole executable for a two-call program, byte for byte after the headers.
//
test "generate_executable lays out headers, code and strings" {
    const gpa = std.testing.allocator;
    const executable = try code_generator.generate_executable(gpa, &two_call_program);
    defer gpa.free(executable);

    const headers_size = elf_header.headers_size;
    const code_size = 2 * code_generator.exit_sequence_size +
        2 * code_generator.write_sequence_size;
    try expectEqual(headers_size + code_size + "Hi\n\n".len, executable.len);

    var reader: std.Io.Reader = .fixed(executable);
    const header = try elf.Header.read(&reader);
    const code_address = elf_header.base_address + headers_size;
    try expectEqual(code_address + code_generator.exit_sequence_size, header.entry);

    const string_address = code_address + code_size;
    const code = executable[headers_size..][0..code_size];
    const expected_code = comptime exit_code_bytes(1) ++
        // mov eax, 1 / mov edi, 1 / movabs rsi, <first string> / mov edx, 3 / syscall
        "\xb8\x01\x00\x00\x00" ++ "\xbf\x01\x00\x00\x00" ++ "\x48\xbe" ++
        std.mem.toBytes(@as(u64, string_address)) ++ "\xba\x03\x00\x00\x00" ++ "\x0f\x05" ++
        // cmp rax, 3 / jne <failure>, 51 bytes back from the end of the jne
        "\x48\x3d\x03\x00\x00\x00" ++ "\x0f\x85" ++ std.mem.toBytes(@as(i32, -51)) ++
        // mov eax, 1 / mov edi, 1 / movabs rsi, <second string> / mov edx, 1 / syscall
        "\xb8\x01\x00\x00\x00" ++ "\xbf\x01\x00\x00\x00" ++ "\x48\xbe" ++
        std.mem.toBytes(@as(u64, string_address + 3)) ++ "\xba\x01\x00\x00\x00" ++ "\x0f\x05" ++
        // cmp rax, 1 / jne <failure>, 90 bytes back from the end of the jne
        "\x48\x3d\x01\x00\x00\x00" ++ "\x0f\x85" ++ std.mem.toBytes(@as(i32, -90)) ++
        exit_code_bytes(0);
    try expectEqualSlices(u8, expected_code, code);
    try expectEqualStrings("Hi\n\n", executable[headers_size + code_size ..]);
}

//
// Checks a program with an empty body gets the failure code and the success code, and starts at
// the success code.
//
test "generate_executable handles an empty body" {
    const gpa = std.testing.allocator;
    const program: ast.Program = .{
        .function = .{
            .name = "main",
            .body = &.{},
        },
        .entry_call = .{
            .function_name = "main",
        },
    };
    const executable = try code_generator.generate_executable(gpa, &program);
    defer gpa.free(executable);

    const headers_size = elf_header.headers_size;
    try expectEqual(headers_size + 2 * code_generator.exit_sequence_size, executable.len);
    const expected_code = comptime exit_code_bytes(1) ++ exit_code_bytes(0);
    try expectEqualSlices(u8, expected_code, executable[headers_size..]);
}

//
// Calls generate_executable with the allocator checkAllAllocationFailures gives, freeing the
// result.
//
fn generate_example(gpa: Allocator) !void {
    const executable = try code_generator.generate_executable(gpa, &two_call_program);
    gpa.free(executable);
}

//
// Checks generate_executable leaks no memory when its allocation fails.
//
test "generate_executable frees everything when an allocation fails" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, generate_example, .{});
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
