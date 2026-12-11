//
// Turns a Program into the bytes of a Linux x86_64 executable. Like Zig's own x86_64 backend and
// ELF linker, it encodes the machine code and writes the executable file itself.
//
// The file has the ELF headers, then the code, then the strings the code writes:
//
//   headers   The ELF file header and one program header that maps the whole file.
//   failure   Exits with code 1. It comes first, so each failure check jumps backwards to an
//             address already known and no jump needs patching later.
//   writes    One sequence per console.log call: the write system call, then a jump to the
//             failure code when it wrote fewer bytes than asked or failed.
//   success   Exits with code 0. The entry point is the first write, or this when there is none.
//   strings   Each message followed by a line feed, in call order.
//

const std = @import("std");
const ast = @import("ast.zig");
const elf_header = @import("elf-header.zig");
const encoder = @import("x86-64-encoder.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const linux_system_call = std.os.linux.syscalls.X64;

//
// The size of the code __generate_executable_append_exit writes: mov eax, mov edi and syscall.
//
pub const exit_sequence_size: u32 = 5 + 5 + 2;

//
// The size of the code __generate_executable_append_write writes: mov eax, mov edi, mov rsi,
// mov edx, syscall, cmp rax and jne.
//
pub const write_sequence_size: u32 = 5 + 5 + 10 + 5 + 2 + 6 + 6;

//
// The file descriptor of standard output, where console.log writes.
//
const standard_output = 1;

//
// Builds the executable for `program`, so the compiler can write it to a file. Returns the bytes
// of the whole file, owned by the caller.
//
pub fn generate_executable(gpa: Allocator, program: *const ast.Program) Allocator.Error![]u8 {
    const body = program.function.body;
    const code_size: u32 = exit_sequence_size +
        @as(u32, @intCast(body.len)) * write_sequence_size +
        exit_sequence_size;
    var strings_size: u32 = 0;
    for (body) |log_call| {
        strings_size += @intCast(log_call.message.len + 1);
    }
    const file_size = elf_header.headers_size + code_size + strings_size;

    const buffer = try gpa.alloc(u8, file_size);
    errdefer gpa.free(buffer);

    var bytes: std.ArrayList(u8) = .initBuffer(buffer);
    const code_address = elf_header.base_address + elf_header.headers_size;
    const entry_address = code_address + exit_sequence_size;
    bytes.appendSliceAssumeCapacity(&elf_header.encode_headers(file_size, entry_address));
    __generate_executable_append_exit(&bytes, 1);

    var string_address = code_address + code_size;
    for (body) |log_call| {
        const byte_count: u32 = @intCast(log_call.message.len + 1);
        __generate_executable_append_write(&bytes, .{
            .string_address = string_address,
            .byte_count = byte_count,
            .failure_address = code_address,
        });
        string_address += byte_count;
    }
    __generate_executable_append_exit(&bytes, 0);
    assert(bytes.items.len == elf_header.headers_size + code_size);

    for (body) |log_call| {
        bytes.appendSliceAssumeCapacity(log_call.message);
        bytes.appendAssumeCapacity('\n');
    }
    assert(bytes.items.len == file_size);
    assert(bytes.items.ptr == buffer.ptr);
    return buffer;
}

//
// Appends the code that ends the process with `exit_code`, using exit_group as Zig's start code
// does, so the executable can end in failure or success.
//
pub fn __generate_executable_append_exit(bytes: *std.ArrayList(u8), exit_code: u8) void {
    const start = bytes.items.len;
    bytes.appendSliceAssumeCapacity(&encoder.encode_mov_register32_immediate32(
        .rax,
        @intFromEnum(linux_system_call.exit_group),
    ));
    bytes.appendSliceAssumeCapacity(&encoder.encode_mov_register32_immediate32(.rdi, exit_code));
    bytes.appendSliceAssumeCapacity(&encoder.syscall);
    assert(bytes.items.len - start == exit_sequence_size);
}

//
// Where __generate_executable_append_write writes from, how much and where it jumps when the
// write fails. All three are numbers, so they are named to keep them apart at the call site.
//
pub const WriteSequence = struct {
    //
    // The address of the first byte to write.
    //
    string_address: u64,

    //
    // How many bytes to write.
    //
    byte_count: u32,

    //
    // The address of the code to run when the write fails or writes fewer bytes.
    //
    failure_address: u64,
};

//
// Appends the code for one console.log call: the write system call to standard output, then a
// jump to the failure code unless the call returned the full byte count. A failed write returns a
// negative error number, so the one comparison catches both an error and a short write.
//
pub fn __generate_executable_append_write(
    bytes: *std.ArrayList(u8),
    write_sequence: WriteSequence,
) void {
    assert(write_sequence.byte_count >= 1);
    assert(write_sequence.byte_count <= std.math.maxInt(i32));

    const start = bytes.items.len;
    bytes.appendSliceAssumeCapacity(&encoder.encode_mov_register32_immediate32(
        .rax,
        @intFromEnum(linux_system_call.write),
    ));
    bytes.appendSliceAssumeCapacity(&encoder.encode_mov_register32_immediate32(
        .rdi,
        standard_output,
    ));
    bytes.appendSliceAssumeCapacity(&encoder.encode_mov_register64_immediate64(
        .rsi,
        write_sequence.string_address,
    ));
    bytes.appendSliceAssumeCapacity(&encoder.encode_mov_register32_immediate32(
        .rdx,
        write_sequence.byte_count,
    ));
    bytes.appendSliceAssumeCapacity(&encoder.syscall);
    bytes.appendSliceAssumeCapacity(&encoder.encode_cmp_rax_immediate32(
        @intCast(write_sequence.byte_count),
    ));

    //
    // The jump counts from the end of its own 6 bytes, and a file offset maps to base_address plus
    // that offset.
    //
    const next_instruction_address = elf_header.base_address + bytes.items.len + 6;
    const displacement = @as(i64, @intCast(write_sequence.failure_address)) -
        @as(i64, @intCast(next_instruction_address));
    bytes.appendSliceAssumeCapacity(&encoder.encode_jne_relative32(@intCast(displacement)));
    assert(bytes.items.len - start == write_sequence_size);
}

test {
    _ = @import("code-generator.test.zig");
}
