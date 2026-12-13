//
// Writes the x86_64 machine code for each piece of an executable: the exit code, the entry code, a
// call and a write block, for Linux, macOS and Windows. The code generator works out where every
// piece goes from code_sizes, then calls these to append each piece at its place in the file.
//
// Linux makes the write and exit_group system calls itself, as Zig's start code does. macOS calls
// write and exit in libSystem through their __got entries, with the System V calling convention.
// Windows calls GetStdHandle, WriteFile and ExitProcess in kernel32.dll through their import
// address table entries, with the Microsoft x64 calling convention. Both calling conventions want
// the stack 16-byte aligned at a call, and each call between the program's own functions moves it
// by 8 bytes, so the code aligns the stack before each library call.
//

const std = @import("std");
const code_place = @import("code-place.zig");
const encoder = @import("x86-64-encoder.zig");
const target = @import("target.zig");

const assert = std.debug.assert;
const CodePlace = code_place.CodePlace;
const CodeSizes = code_place.CodeSizes;
const OperatingSystem = target.OperatingSystem;
const WriteSequence = code_place.WriteSequence;
const code_place_is_valid = code_place.code_place_is_valid;
const linux_system_call = std.os.linux.syscalls.X64;

//
// The file descriptor of standard output, where console.log writes on Linux and macOS.
//
const standard_output = 1;

//
// The alignment both calling conventions want for the stack pointer at a call. `and rsp` with its
// negative rounds the stack pointer down to it.
//
const stack_alignment = 16;

//
// The space the Microsoft x64 convention has the caller reserve on the stack just above the
// return address, where the called function may keep its four register arguments.
//
const windows_shadow_space_size = 32;

//
// Where a Windows write block keeps the count WriteFile writes: the stack slot after the shadow
// space and the fifth argument.
//
const windows_written_count_offset = windows_shadow_space_size + 8;

//
// The code at the start of every function block. It is empty, because `call` pushes the return
// address on the stack and `ret` pops it, so a function block keeps its return address with no
// code of its own.
//
pub const function_start: []const u8 = &.{};

//
// The code at the end of every function block: `ret`, which returns to the statement after the
// call.
//
pub const function_return: []const u8 = &encoder.ret;

//
// Returns the size of each piece of code for `operating_system`, so the code generator can work
// out every address before it writes any code. Each sum lists the sizes of the instructions in
// that piece, in order.
//
pub fn code_sizes(operating_system: OperatingSystem) CodeSizes {
    const sizes: CodeSizes = switch (operating_system) {
        //
        // exit: mov eax, mov edi, syscall. write: mov eax, mov edi, mov rsi, mov edx, syscall,
        // cmp rax, jne.
        //
        .linux => .{
            .exit = 5 + 5 + 2,
            .entry = 5,
            .write = 5 + 5 + 10 + 5 + 2 + 6 + 6,
            .call = 5,
            .function_start = function_start.len,
            .function_return = function_return.len,
        },
        //
        // exit: and rsp, mov edi, call. write: mov rbx, and rsp, mov edi, lea rsi, mov edx, call,
        // mov rsp, cmp rax, jne.
        //
        .macos => .{
            .exit = 4 + 5 + 6,
            .entry = 5,
            .write = 3 + 4 + 5 + 7 + 5 + 6 + 3 + 6 + 6,
            .call = 5,
            .function_start = function_start.len,
            .function_return = function_return.len,
        },
        //
        // exit: and rsp, sub rsp, mov ecx, call. entry: sub rsp, mov ecx, call, mov r12, add rsp,
        // call. write: mov rbx, and rsp, sub rsp, mov rcx, lea rdx, mov r8d, lea r9, mov qword,
        // call, mov ecx, mov rsp, test, je, cmp ecx, jne.
        //
        .windows => .{
            .exit = 4 + 4 + 5 + 6,
            .entry = 4 + 5 + 6 + 3 + 4 + 5,
            .write = 3 + 4 + 4 + 3 + 7 + 6 + 5 + 9 + 6 + 4 + 3 + 2 + 6 + 6 + 6,
            .call = 5,
            .function_start = function_start.len,
            .function_return = function_return.len,
        },
    };
    assert(sizes.entry >= sizes.call);
    assert(sizes.write > sizes.exit);
    return sizes;
}

//
// Returns the displacement from the end of an instruction of `instruction_size` bytes, appended at
// the file offset `bytes` has reached, to `target_address`, for the rel32 and rip-relative fields
// every piece of code has. The instruction at file offset n is at place.base_address + n.
//
pub fn __relative_displacement(
    bytes: *const std.ArrayList(u8),
    place: *const CodePlace,
    instruction_size: u32,
    target_address: u64,
) i32 {
    assert(instruction_size >= 5);
    assert(instruction_size <= 7);

    const next_instruction_address = place.base_address + bytes.items.len + instruction_size;
    const displacement = @as(i64, @intCast(target_address)) -
        @as(i64, @intCast(next_instruction_address));
    assert(displacement >= std.math.minInt(i32));
    assert(displacement <= std.math.maxInt(i32));
    return @intCast(displacement);
}

//
// Appends the code that ends the process with `exit_code`, so the executable can end in failure
// or success. Neither the exit_group system call nor the library functions return.
//
pub fn append_exit(bytes: *std.ArrayList(u8), place: *const CodePlace, exit_code: u8) void {
    assert(code_place_is_valid(place));

    const start = bytes.items.len;
    switch (place.operating_system) {
        .linux => {
            bytes.appendSliceAssumeCapacity(&encoder.encode_mov_register32_immediate32(
                .rax,
                @intFromEnum(linux_system_call.exit_group),
            ));
            bytes.appendSliceAssumeCapacity(&encoder.encode_mov_register32_immediate32(
                .rdi,
                exit_code,
            ));
            bytes.appendSliceAssumeCapacity(&encoder.syscall);
        },
        .macos => {
            //
            // exit takes the exit code in edi, and never returns, so the stack stays as it left
            // it.
            //
            bytes.appendSliceAssumeCapacity(&encoder.encode_and_rsp_immediate8(-stack_alignment));
            bytes.appendSliceAssumeCapacity(&encoder.encode_mov_register32_immediate32(
                .rdi,
                exit_code,
            ));
            bytes.appendSliceAssumeCapacity(&encoder.encode_call_rip_relative32(
                __relative_displacement(bytes, place, 6, place.exit_address),
            ));
        },
        .windows => {
            //
            // ExitProcess takes the exit code in ecx, with the shadow space above the return
            // address.
            //
            bytes.appendSliceAssumeCapacity(&encoder.encode_and_rsp_immediate8(-stack_alignment));
            bytes.appendSliceAssumeCapacity(&encoder.encode_sub_rsp_immediate8(
                windows_shadow_space_size,
            ));
            bytes.appendSliceAssumeCapacity(&encoder.encode_mov_register32_immediate32(
                .rcx,
                exit_code,
            ));
            bytes.appendSliceAssumeCapacity(&encoder.encode_call_rip_relative32(
                __relative_displacement(bytes, place, 6, place.exit_address),
            ));
        },
    }
    assert(bytes.items.len - start == code_sizes(place.operating_system).exit);
}

//
// Appends the entry code, which calls the function whose block starts at `function_address` and
// runs into the success code when it returns. On Windows it first gets the handle of standard
// output, which every write block passes to WriteFile.
//
pub fn append_entry(
    bytes: *std.ArrayList(u8),
    place: *const CodePlace,
    function_address: u64,
) void {
    assert(code_place_is_valid(place));

    const start = bytes.items.len;
    switch (place.operating_system) {
        .linux, .macos => {},
        .windows => {
            //
            // The process starts with the stack 8 bytes past a 16-byte boundary, so the shadow
            // space and 8 bytes more align it for the call. GetStdHandle takes STD_OUTPUT_HANDLE,
            // which is -11, in ecx. r12 keeps the handle it returns in rax, because the Microsoft
            // x64 convention preserves r12 across calls and this is the one place that writes it.
            //
            bytes.appendSliceAssumeCapacity(&encoder.encode_sub_rsp_immediate8(
                windows_shadow_space_size + 8,
            ));
            bytes.appendSliceAssumeCapacity(&encoder.encode_mov_register32_immediate32(
                .rcx,
                @bitCast(@as(i32, -11)),
            ));
            bytes.appendSliceAssumeCapacity(&encoder.encode_call_rip_relative32(
                __relative_displacement(bytes, place, 6, place.get_std_handle_address),
            ));
            bytes.appendSliceAssumeCapacity(&encoder.encode_mov_register64_register64(.r12, .rax));
            bytes.appendSliceAssumeCapacity(&encoder.encode_add_rsp_immediate8(
                windows_shadow_space_size + 8,
            ));
        },
    }
    append_call(bytes, place, function_address);
    assert(bytes.items.len - start == code_sizes(place.operating_system).entry);
}

//
// Appends a `call` to the function whose block starts at `function_address`, for a function call
// statement and for the entry code.
//
pub fn append_call(
    bytes: *std.ArrayList(u8),
    place: *const CodePlace,
    function_address: u64,
) void {
    assert(code_place_is_valid(place));
    assert(function_address > place.base_address);

    const start = bytes.items.len;
    bytes.appendSliceAssumeCapacity(&encoder.encode_call_relative32(
        __relative_displacement(bytes, place, 5, function_address),
    ));
    assert(bytes.items.len - start == code_sizes(place.operating_system).call);
}

//
// Appends the code for one console.log statement: it writes `write_sequence.byte_count` bytes from
// `write_sequence.string_address` to standard output, then jumps to
// `write_sequence.failure_address` unless the write succeeded and wrote every byte.
//
pub fn append_write(
    bytes: *std.ArrayList(u8),
    place: *const CodePlace,
    write_sequence: WriteSequence,
) void {
    assert(code_place_is_valid(place));
    assert(write_sequence.byte_count >= 1);
    assert(write_sequence.byte_count <= std.math.maxInt(i32));

    const start = bytes.items.len;
    switch (place.operating_system) {
        .linux => {
            __append_write_linux(bytes, place, write_sequence);
        },
        .macos => {
            __append_write_macos(bytes, place, write_sequence);
        },
        .windows => {
            __append_write_windows(bytes, place, write_sequence);
        },
    }
    assert(bytes.items.len - start == code_sizes(place.operating_system).write);
}

//
// Appends the Linux write block for append_write: the write system call, then a jump to the
// failure code unless it returned the full byte count. A failed write returns a negative error
// number, so the one comparison catches both an error and a short write. The string's address is
// a 64-bit constant, because the ELF file always loads at the same address.
//
pub fn __append_write_linux(
    bytes: *std.ArrayList(u8),
    place: *const CodePlace,
    write_sequence: WriteSequence,
) void {
    assert(place.operating_system == .linux);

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
    bytes.appendSliceAssumeCapacity(&encoder.encode_jne_relative32(
        __relative_displacement(bytes, place, 6, write_sequence.failure_address),
    ));
    assert(bytes.items.len - start == code_sizes(.linux).write);
}

//
// Appends the macOS write block for append_write: a call to libSystem's write through its __got
// entry, then a jump to the failure code unless it returned the full byte count. A failed write
// returns -1, so the one comparison catches both an error and a short write. rbx keeps the stack
// pointer across the call, because the System V convention preserves rbx.
//
pub fn __append_write_macos(
    bytes: *std.ArrayList(u8),
    place: *const CodePlace,
    write_sequence: WriteSequence,
) void {
    assert(place.operating_system == .macos);

    const start = bytes.items.len;
    bytes.appendSliceAssumeCapacity(&encoder.encode_mov_register64_register64(.rbx, .rsp));
    bytes.appendSliceAssumeCapacity(&encoder.encode_and_rsp_immediate8(-stack_alignment));
    bytes.appendSliceAssumeCapacity(&encoder.encode_mov_register32_immediate32(
        .rdi,
        standard_output,
    ));
    bytes.appendSliceAssumeCapacity(&encoder.encode_lea_register64_rip_relative32(
        .rsi,
        __relative_displacement(bytes, place, 7, write_sequence.string_address),
    ));
    bytes.appendSliceAssumeCapacity(&encoder.encode_mov_register32_immediate32(
        .rdx,
        write_sequence.byte_count,
    ));
    bytes.appendSliceAssumeCapacity(&encoder.encode_call_rip_relative32(
        __relative_displacement(bytes, place, 6, place.write_address),
    ));
    bytes.appendSliceAssumeCapacity(&encoder.encode_mov_register64_register64(.rsp, .rbx));
    bytes.appendSliceAssumeCapacity(&encoder.encode_cmp_rax_immediate32(
        @intCast(write_sequence.byte_count),
    ));
    bytes.appendSliceAssumeCapacity(&encoder.encode_jne_relative32(
        __relative_displacement(bytes, place, 6, write_sequence.failure_address),
    ));
    assert(bytes.items.len - start == code_sizes(.macos).write);
}

//
// Appends the Windows write block for append_write: a call to WriteFile through its import
// address table entry with the handle the entry code kept in r12, then a jump to the failure code
// when it returned 0 or wrote fewer bytes than asked. WriteFile takes the handle, the string's
// address and the byte count in rcx, rdx and r8d, the address of the slot it writes the count to
// in r9, and a null fifth argument on the stack above the shadow space. rbx keeps the stack
// pointer across the call, because the Microsoft x64 convention preserves rbx.
//
pub fn __append_write_windows(
    bytes: *std.ArrayList(u8),
    place: *const CodePlace,
    write_sequence: WriteSequence,
) void {
    assert(place.operating_system == .windows);

    const start = bytes.items.len;
    bytes.appendSliceAssumeCapacity(&encoder.encode_mov_register64_register64(.rbx, .rsp));
    bytes.appendSliceAssumeCapacity(&encoder.encode_and_rsp_immediate8(-stack_alignment));

    //
    // The shadow space, the fifth argument and the count slot, 16 bytes in all after the shadow
    // space, so the stack stays aligned.
    //
    bytes.appendSliceAssumeCapacity(&encoder.encode_sub_rsp_immediate8(
        windows_shadow_space_size + 16,
    ));
    bytes.appendSliceAssumeCapacity(&encoder.encode_mov_register64_register64(.rcx, .r12));
    bytes.appendSliceAssumeCapacity(&encoder.encode_lea_register64_rip_relative32(
        .rdx,
        __relative_displacement(bytes, place, 7, write_sequence.string_address),
    ));
    bytes.appendSliceAssumeCapacity(&encoder.encode_mov_extended_register32_immediate32(
        .r8,
        write_sequence.byte_count,
    ));
    bytes.appendSliceAssumeCapacity(&encoder.encode_lea_register64_rsp_relative8(
        .r9,
        windows_written_count_offset,
    ));
    bytes.appendSliceAssumeCapacity(&encoder.encode_mov_qword_rsp_relative8_zero(
        windows_shadow_space_size,
    ));
    bytes.appendSliceAssumeCapacity(&encoder.encode_call_rip_relative32(
        __relative_displacement(bytes, place, 6, place.write_address),
    ));

    //
    // The count is read before the stack pointer goes back, while its slot is still at the same
    // place.
    //
    bytes.appendSliceAssumeCapacity(&encoder.encode_mov_register32_rsp_relative8(
        .rcx,
        windows_written_count_offset,
    ));
    bytes.appendSliceAssumeCapacity(&encoder.encode_mov_register64_register64(.rsp, .rbx));
    bytes.appendSliceAssumeCapacity(&encoder.test_eax_eax);
    bytes.appendSliceAssumeCapacity(&encoder.encode_je_relative32(
        __relative_displacement(bytes, place, 6, write_sequence.failure_address),
    ));
    bytes.appendSliceAssumeCapacity(&encoder.encode_cmp_register32_immediate32(
        .rcx,
        @intCast(write_sequence.byte_count),
    ));
    bytes.appendSliceAssumeCapacity(&encoder.encode_jne_relative32(
        __relative_displacement(bytes, place, 6, write_sequence.failure_address),
    ));
    assert(bytes.items.len - start == code_sizes(.windows).write);
}

test {
    _ = @import("x86-64-code.test.zig");
}
