//
// Writes the aarch64 machine code of each piece of an executable: the exit code, the entry code,
// a write block, a call and the start and end of a function block, for Linux, macOS and Windows.
// The code generator works out where everything goes and passes it in a CodePlace, so this file
// only turns addresses into instructions.
//
// Each piece has a fixed size for its operating system, which code_sizes gives, so the code
// generator can work out every address before it writes any code. Every instruction is 4 bytes,
// and the code reaches strings and imports relative to its own address with adrp, so the same code
// runs in a file the loader may place anywhere.
//

const std = @import("std");
const code_place = @import("code-place.zig");
const encoder = @import("aarch64-encoder.zig");
const target = @import("target.zig");

const assert = std.debug.assert;
const CodePlace = code_place.CodePlace;
const CodeSizes = code_place.CodeSizes;
const OperatingSystem = target.OperatingSystem;
const WriteSequence = code_place.WriteSequence;
const code_place_is_valid = code_place.code_place_is_valid;
const linux_system_call = std.os.linux.syscalls.Arm64;

//
// The size of every aarch64 instruction, so each size below is a count of instructions times this.
//
const instruction_size = 4;

//
// The file descriptor of standard output, where console.log writes on Linux and macOS.
//
const standard_output = 1;

//
// The code at the start of every function block: `stp x29, x30, [sp, #-16]!`. A function's calls
// overwrite x30 with their own return address, so the function saves its own first, and the
// 16-byte pair keeps the stack pointer 16-byte aligned at every library call it makes.
//
pub const function_start: []const u8 = &encoder.push_frame;

//
// The code at the end of every function block: `ldp x29, x30, [sp], #16` and `ret`, which restore
// what function_start saved and return to the instruction after the call.
//
pub const function_return: []const u8 = &(encoder.pop_frame ++ encoder.ret);

//
// Returns the size of each piece of code for `operating_system`, so the code generator can lay out
// the file before it writes any code. Each append function asserts it wrote exactly this size.
//
pub fn code_sizes(operating_system: OperatingSystem) CodeSizes {
    const sizes: CodeSizes = switch (operating_system) {
        .linux => .{
            .exit = 3 * instruction_size,
            .entry = 1 * instruction_size,
            .write = 10 * instruction_size,
            .call = 1 * instruction_size,
            .function_start = 1 * instruction_size,
            .function_return = 2 * instruction_size,
        },
        .macos => .{
            .exit = 4 * instruction_size,
            .entry = 1 * instruction_size,
            .write = 13 * instruction_size,
            .call = 1 * instruction_size,
            .function_start = 1 * instruction_size,
            .function_return = 2 * instruction_size,
        },
        .windows => .{
            .exit = 4 * instruction_size,
            .entry = 6 * instruction_size,
            .write = 20 * instruction_size,
            .call = 1 * instruction_size,
            .function_start = 1 * instruction_size,
            .function_return = 2 * instruction_size,
        },
    };
    assert(sizes.function_start == function_start.len);
    assert(sizes.function_return == function_return.len);
    return sizes;
}

//
// Appends the code that ends the process with `exit_code` at the file offset `bytes` has reached,
// for the failure code and the success code. Linux makes the exit_group system call, as Zig's
// start code does. macOS calls libSystem's exit and Windows calls ExitProcess, through their
// import entries, and neither returns.
//
pub fn append_exit(bytes: *std.ArrayList(u8), place: *const CodePlace, exit_code: u8) void {
    assert(code_place_is_valid(place));
    assert(__append_address(bytes, place) % instruction_size == 0);

    const start = bytes.items.len;
    bytes.appendSliceAssumeCapacity(&encoder.encode_movz(.x0, exit_code, 0));
    switch (place.operating_system) {
        .linux => {
            bytes.appendSliceAssumeCapacity(&encoder.encode_movz(
                .x8,
                @intFromEnum(linux_system_call.exit_group),
                0,
            ));
            bytes.appendSliceAssumeCapacity(&encoder.svc_zero);
        },
        .macos, .windows => {
            __append_library_call(bytes, place, place.exit_address);
        },
    }
    assert(bytes.items.len - start == code_sizes(place.operating_system).exit);
}

//
// Appends the entry code, which calls the entry function whose block starts at
// `function_address` and runs into the success code when it returns. On Windows it first calls
// GetStdHandle(STD_OUTPUT_HANDLE) and keeps the handle in x19, which the calling convention
// preserves across calls, so every write block can pass it to WriteFile.
//
pub fn append_entry(
    bytes: *std.ArrayList(u8),
    place: *const CodePlace,
    function_address: u64,
) void {
    assert(code_place_is_valid(place));
    assert(__append_address(bytes, place) % instruction_size == 0);

    const start = bytes.items.len;
    switch (place.operating_system) {
        .linux, .macos => {},
        .windows => {
            //
            // movn x0, #10 sets x0 to -11, STD_OUTPUT_HANDLE.
            //
            bytes.appendSliceAssumeCapacity(&encoder.encode_movn(.x0, 10, 0));
            __append_library_call(bytes, place, place.get_std_handle_address);
            bytes.appendSliceAssumeCapacity(&encoder.encode_mov_register(.x19, .x0));
        },
    }
    append_call(bytes, place, function_address);
    assert(bytes.items.len - start == code_sizes(place.operating_system).entry);
}

//
// Appends `bl` to the function whose block starts at `function_address`, for a function call
// statement and for the entry code. The function's block saves x30 itself, so the call is one
// instruction on every operating system.
//
pub fn append_call(bytes: *std.ArrayList(u8), place: *const CodePlace, function_address: u64) void {
    assert(code_place_is_valid(place));
    assert(__append_address(bytes, place) % instruction_size == 0);

    const start = bytes.items.len;
    bytes.appendSliceAssumeCapacity(&encoder.encode_branch_link(
        __append_branch_displacement(bytes, place, function_address),
    ));
    assert(bytes.items.len - start == code_sizes(place.operating_system).call);
}

//
// Appends the write block for one console.log statement: it writes `write_sequence.byte_count`
// bytes from `write_sequence.string_address` to standard output, then jumps to
// `write_sequence.failure_address` unless the write succeeded and wrote every byte.
//
pub fn append_write(
    bytes: *std.ArrayList(u8),
    place: *const CodePlace,
    write_sequence: WriteSequence,
) void {
    assert(code_place_is_valid(place));
    assert(__append_address(bytes, place) % instruction_size == 0);
    assert(write_sequence.byte_count >= 1);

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
// Appends the Linux write block: the write system call, then one compare of the result with the
// byte count. Linux keeps x1 to x8 across `svc`, so x2 still holds the count afterwards, and a
// failed write returns a negative error number, so the one compare catches both an error and a
// short write.
//
pub fn __append_write_linux(
    bytes: *std.ArrayList(u8),
    place: *const CodePlace,
    write_sequence: WriteSequence,
) void {
    assert(place.operating_system == .linux);

    const start = bytes.items.len;
    bytes.appendSliceAssumeCapacity(&encoder.encode_movz(.x0, standard_output, 0));
    __append_page_address(bytes, place, .x1, write_sequence.string_address);
    __append_byte_count(bytes, .x2, write_sequence.byte_count);
    bytes.appendSliceAssumeCapacity(&encoder.encode_movz(
        .x8,
        @intFromEnum(linux_system_call.write),
        0,
    ));
    bytes.appendSliceAssumeCapacity(&encoder.svc_zero);
    bytes.appendSliceAssumeCapacity(&encoder.encode_cmp_register(.x0, .x2));
    __append_failure_check(bytes, place, write_sequence.failure_address);
    assert(bytes.items.len - start == 10 * instruction_size);
}

//
// Appends the macOS write block: a call to libSystem's write through its __got entry, then one
// compare of the result with the byte count. The call may change x0 to x18, so the count is loaded
// again into x9 after it. A failed write returns -1, so the one compare catches both an error and a
// short write.
//
pub fn __append_write_macos(
    bytes: *std.ArrayList(u8),
    place: *const CodePlace,
    write_sequence: WriteSequence,
) void {
    assert(place.operating_system == .macos);

    const start = bytes.items.len;
    bytes.appendSliceAssumeCapacity(&encoder.encode_movz(.x0, standard_output, 0));
    __append_page_address(bytes, place, .x1, write_sequence.string_address);
    __append_byte_count(bytes, .x2, write_sequence.byte_count);
    __append_library_call(bytes, place, place.write_address);
    __append_byte_count(bytes, .x9, write_sequence.byte_count);
    bytes.appendSliceAssumeCapacity(&encoder.encode_cmp_register(.x0, .x9));
    __append_failure_check(bytes, place, write_sequence.failure_address);
    assert(bytes.items.len - start == 13 * instruction_size);
}

//
// Appends the Windows write block: WriteFile(handle, buffer, count, &written, NULL) through its
// import address table entry, with the handle the entry code kept in x19 and `written` in a
// 16-byte stack slot, which keeps the stack pointer 16-byte aligned. WriteFile returns zero when
// it fails and the count it wrote in the slot, so the block checks both. The call may change x0 to
// x18, so the count is loaded again into x10 after it.
//
pub fn __append_write_windows(
    bytes: *std.ArrayList(u8),
    place: *const CodePlace,
    write_sequence: WriteSequence,
) void {
    assert(place.operating_system == .windows);

    const start = bytes.items.len;
    bytes.appendSliceAssumeCapacity(&encoder.encode_sub_immediate(.sp, .sp, 16));
    bytes.appendSliceAssumeCapacity(&encoder.encode_mov_register(.x0, .x19));
    __append_page_address(bytes, place, .x1, write_sequence.string_address);
    __append_byte_count(bytes, .x2, write_sequence.byte_count);
    bytes.appendSliceAssumeCapacity(&encoder.encode_add_immediate(.x3, .sp, 0));
    bytes.appendSliceAssumeCapacity(&encoder.encode_movz(.x4, 0, 0));
    __append_library_call(bytes, place, place.write_address);

    //
    // The count WriteFile wrote is a 32-bit DWORD, so a 32-bit load reads it and zeroes the upper
    // half of x9.
    //
    bytes.appendSliceAssumeCapacity(&encoder.encode_ldr32_unsigned_offset(.x9, .sp, 0));
    bytes.appendSliceAssumeCapacity(&encoder.encode_add_immediate(.sp, .sp, 16));
    bytes.appendSliceAssumeCapacity(&encoder.encode_compare_branch_nonzero32(
        .x0,
        2 * instruction_size,
    ));
    bytes.appendSliceAssumeCapacity(&encoder.encode_branch(
        __append_branch_displacement(bytes, place, write_sequence.failure_address),
    ));
    __append_byte_count(bytes, .x10, write_sequence.byte_count);
    bytes.appendSliceAssumeCapacity(&encoder.encode_cmp_register(.x9, .x10));
    __append_failure_check(bytes, place, write_sequence.failure_address);
    assert(bytes.items.len - start == 20 * instruction_size);
}

//
// Appends `adrp` and `add` that set `register` to `address`, relative to the address of the adrp,
// so a write block can point at its string wherever the loader puts the file. adrp reaches the
// 4 KiB page and add the low 12 bits within it.
//
pub fn __append_page_address(
    bytes: *std.ArrayList(u8),
    place: *const CodePlace,
    register: encoder.Register,
    address: u64,
) void {
    assert(register != .sp);

    const start = bytes.items.len;
    bytes.appendSliceAssumeCapacity(&encoder.encode_adrp(
        register,
        __append_page_displacement(bytes, place, address),
    ));
    bytes.appendSliceAssumeCapacity(&encoder.encode_add_immediate(
        register,
        register,
        @intCast(address & 0xfff),
    ));
    assert(bytes.items.len - start == 2 * instruction_size);
}

//
// Appends the call of the library function whose address the loader put at `entry_address`, an
// entry in the Mach-O __got or the PE import address table: `adrp x16` to its page, `ldr x16` of
// the entry and `blr x16`. x16 is the intra-procedure-call scratch register, which a call may
// change anyway, so loading the address into it keeps every argument register free.
//
pub fn __append_library_call(
    bytes: *std.ArrayList(u8),
    place: *const CodePlace,
    entry_address: u64,
) void {
    assert(place.operating_system != .linux);
    assert(entry_address % 8 == 0);

    const start = bytes.items.len;
    bytes.appendSliceAssumeCapacity(&encoder.encode_adrp(
        .x16,
        __append_page_displacement(bytes, place, entry_address),
    ));
    bytes.appendSliceAssumeCapacity(&encoder.encode_ldr64_unsigned_offset(
        .x16,
        .x16,
        @intCast(entry_address & 0xfff),
    ));
    bytes.appendSliceAssumeCapacity(&encoder.encode_branch_link_register(.x16));
    assert(bytes.items.len - start == 3 * instruction_size);
}

//
// Appends `movz` of the low 16 bits and `movk` of the high 16 bits of `byte_count` into
// `register`, both always, so a write block has the same size whatever the count.
//
pub fn __append_byte_count(
    bytes: *std.ArrayList(u8),
    register: encoder.Register,
    byte_count: u32,
) void {
    assert(register != .sp);

    const start = bytes.items.len;
    bytes.appendSliceAssumeCapacity(&encoder.encode_movz(register, @truncate(byte_count), 0));
    bytes.appendSliceAssumeCapacity(&encoder.encode_movk(register, @intCast(byte_count >> 16), 16));
    assert(bytes.items.len - start == 2 * instruction_size);
}

//
// Appends `b.eq` over the next instruction and `b` to `failure_address`, so after a compare the
// code goes on when the two values are equal and jumps to the failure code when they differ. b.eq
// reaches only 1 MiB and b reaches 128 MiB, so the jump to the failure code is the unconditional
// one.
//
pub fn __append_failure_check(
    bytes: *std.ArrayList(u8),
    place: *const CodePlace,
    failure_address: u64,
) void {
    assert(failure_address % instruction_size == 0);

    const start = bytes.items.len;
    bytes.appendSliceAssumeCapacity(&encoder.encode_branch_equal(2 * instruction_size));
    bytes.appendSliceAssumeCapacity(&encoder.encode_branch(
        __append_branch_displacement(bytes, place, failure_address),
    ));
    assert(bytes.items.len - start == 2 * instruction_size);
}

//
// Returns the address of the next instruction appended to `bytes`, which is at the file offset
// `bytes` has reached, so the append functions can work out distances from it.
//
pub fn __append_address(bytes: *const std.ArrayList(u8), place: *const CodePlace) u64 {
    assert(place.base_address > 0);

    const address = place.base_address + bytes.items.len;
    assert(address >= place.base_address);
    return address;
}

//
// Returns the displacement in bytes from the next instruction appended to `bytes` to
// `target_address`, for a `b` or `bl` there, which reaches 128 MiB either way.
//
pub fn __append_branch_displacement(
    bytes: *const std.ArrayList(u8),
    place: *const CodePlace,
    target_address: u64,
) i28 {
    assert(target_address % instruction_size == 0);

    const displacement = @as(i64, @intCast(target_address)) -
        @as(i64, @intCast(__append_address(bytes, place)));
    assert(displacement >= std.math.minInt(i28));
    assert(displacement <= std.math.maxInt(i28));
    return @intCast(displacement);
}

//
// Returns the displacement in 4 KiB pages from the page of the next instruction appended to
// `bytes` to the page of `target_address`, for an `adrp` there, which reaches 4 GiB either way.
//
pub fn __append_page_displacement(
    bytes: *const std.ArrayList(u8),
    place: *const CodePlace,
    target_address: u64,
) i21 {
    assert(target_address > 0);

    const page_displacement = @as(i64, @intCast(target_address >> 12)) -
        @as(i64, @intCast(__append_address(bytes, place) >> 12));
    assert(page_displacement >= std.math.minInt(i21));
    assert(page_displacement <= std.math.maxInt(i21));
    return @intCast(page_displacement);
}

test {
    _ = @import("aarch64-code.test.zig");
}
