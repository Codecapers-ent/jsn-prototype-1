//
// Turns the modules of a resolved program into the bytes of a Linux x86_64 executable. Like Zig's
// own x86_64 backend and ELF linker, it encodes the machine code and writes the executable file
// itself.
//
// The file has the ELF headers, then the code, then the strings the code writes:
//
//   headers    The ELF file header and one program header that maps the whole file.
//   failure    Exits with code 1. It comes first, so each failure check jumps backwards to an
//              address already known and no jump needs patching later.
//   entry      Calls the function the entry call names. The entry address is the start of this.
//   success    Exits with code 0. The entry code runs into it when the call returns.
//   functions  One block per function of every module, in load order and then declaration order.
//              Each block has one piece of code per statement, then a `ret`. A console.log
//              statement is a write: the write system call, then a jump to the failure code when
//              it wrote fewer bytes than asked or failed. A function call statement is a `call`.
//   strings    Each message followed by a line feed, in the order of the console.log statements
//              in the function code.
//

const std = @import("std");
const ast = @import("ast.zig");
const diagnostic_module = @import("diagnostic.zig");
const elf_header = @import("elf-header.zig");
const encoder = @import("x86-64-encoder.zig");
const resolver = @import("resolver.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const ModuleDiagnostic = diagnostic_module.ModuleDiagnostic;
const ProgramError = diagnostic_module.ProgramError;
const SourceLocation = diagnostic_module.SourceLocation;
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
// The size of the code __generate_executable_append_call writes: one `call rel32`.
//
pub const call_sequence_size: u32 = 5;

//
// The file descriptor of standard output, where console.log writes.
//
const standard_output = 1;

//
// The largest executable the code generator writes, just under 2 GiB. Every call and every jump to
// the failure code is a 32-bit signed displacement within the file, and every message length is
// the signed 32-bit immediate of `cmp rax`, so the whole file must fit in an i32.
//
pub const executable_size_max: u64 = std.math.maxInt(i32);

//
// The message for the statement, or the function's `ret`, that would take the executable past
// executable_size_max.
//
pub const executable_size_message = std.fmt.comptimePrint(
    "The executable would grow past its limit of {d} bytes here, because its calls and jumps " ++
        "are 32-bit.",
    .{executable_size_max},
);

comptime {
    assert(elf_header.headers_size + 2 * exit_sequence_size + call_sequence_size <
        executable_size_max);
}

//
// Builds the executable for `modules`, in load order, whose calls `resolution` resolves, so the
// compiler can write it to a file. Returns the bytes of the whole file, owned by the caller. When
// the executable would be larger than executable_size_max, it points `module_diagnostic` at the
// statement that takes it past and returns error.InvalidProgram.
//
pub fn generate_executable(
    gpa: Allocator,
    modules: []const ast.Module,
    resolution: *const resolver.Resolution,
    module_diagnostic: *ModuleDiagnostic,
) (Allocator.Error || ProgramError)![]u8 {
    assert(modules.len >= 1);

    const layout = try __generate_executable_layout(gpa, modules, module_diagnostic);
    defer gpa.free(layout.function_offsets);
    assert(resolution.entry_function_index < layout.function_offsets.len);

    const buffer = try gpa.alloc(u8, layout.file_size);
    errdefer gpa.free(buffer);

    var bytes: std.ArrayList(u8) = .initBuffer(buffer);
    const failure_address = elf_header.base_address + elf_header.headers_size;
    const entry_address = failure_address + exit_sequence_size;
    bytes.appendSliceAssumeCapacity(&elf_header.encode_headers(layout.file_size, entry_address));
    __generate_executable_append_exit(&bytes, 1);
    assert(elf_header.base_address + bytes.items.len == entry_address);
    __generate_executable_append_call(
        &bytes,
        elf_header.base_address + layout.function_offsets[resolution.entry_function_index],
    );
    __generate_executable_append_exit(&bytes, 0);

    var string_address = elf_header.base_address + layout.strings_offset;
    var call_index: u32 = 0;
    var function_index: u32 = 0;
    for (modules) |module| {
        for (module.functions) |function| {
            assert(bytes.items.len == layout.function_offsets[function_index]);
            for (function.body) |statement| {
                switch (statement) {
                    .log_call => |log_call| {
                        const byte_count: u32 = @intCast(log_call.message.len + 1);
                        __generate_executable_append_write(&bytes, .{
                            .string_address = string_address,
                            .byte_count = byte_count,
                            .failure_address = failure_address,
                        });
                        string_address += byte_count;
                    },
                    .function_call => {
                        const target_index = resolution.call_targets[call_index];
                        __generate_executable_append_call(
                            &bytes,
                            elf_header.base_address + layout.function_offsets[target_index],
                        );
                        call_index += 1;
                    },
                }
            }
            bytes.appendSliceAssumeCapacity(&encoder.ret);
            function_index += 1;
        }
    }
    assert(call_index == resolution.call_targets.len);
    assert(function_index == layout.function_offsets.len);
    assert(bytes.items.len == layout.strings_offset);

    for (modules) |module| {
        for (module.functions) |function| {
            for (function.body) |statement| {
                switch (statement) {
                    .log_call => |log_call| {
                        bytes.appendSliceAssumeCapacity(log_call.message);
                        bytes.appendAssumeCapacity('\n');
                    },
                    .function_call => {},
                }
            }
        }
    }
    assert(elf_header.base_address + bytes.items.len == string_address);
    assert(bytes.items.len == layout.file_size);
    assert(bytes.items.ptr == buffer.ptr);
    return buffer;
}

//
// Where each part of the executable goes, worked out before any code is written so every call
// and every string address is known when its code is written.
//
pub const Layout = struct {
    //
    // The file offset of each function's block, in the numbering resolver.Resolution describes.
    // The caller owns this slice.
    //
    function_offsets: []u32,

    //
    // The file offset of the first string, just after the last function's block.
    //
    strings_offset: u32,

    //
    // The size of the whole file.
    //
    file_size: u32,
};

//
// Where an error about the size of the executable points: a module and a place in it.
//
pub const SizeErrorPlace = struct {
    //
    // The index of the module in load order.
    //
    module_index: u32,

    //
    // The statement or function name in that module.
    //
    location: SourceLocation,
};

//
// Works out the Layout of the executable for `modules`, so generate_executable can make one
// allocation of the exact file size and write every address in one pass. The caller owns the
// returned function offsets. It adds up the size of the file statement by statement, and when a
// statement, or a function's `ret`, takes it past executable_size_max, it points
// `module_diagnostic` at that statement, or at the function's name, and returns
// error.InvalidProgram.
//
pub fn __generate_executable_layout(
    gpa: Allocator,
    modules: []const ast.Module,
    module_diagnostic: *ModuleDiagnostic,
) (Allocator.Error || ProgramError)!Layout {
    var function_count: u32 = 0;
    for (modules) |module| {
        function_count += @intCast(module.functions.len);
    }
    const function_offsets = try gpa.alloc(u32, function_count);
    errdefer gpa.free(function_offsets);

    //
    // Both sizes are 64-bit, so adding a statement can go past the limit without overflowing.
    //
    var code_size: u64 = elf_header.headers_size + exit_sequence_size + call_sequence_size +
        exit_sequence_size;
    var strings_size: u64 = 0;
    var function_index: u32 = 0;
    for (modules, 0..) |module, module_index| {
        for (module.functions) |function| {
            function_offsets[function_index] = @intCast(code_size);
            function_index += 1;
            for (function.body) |statement| {
                var location: SourceLocation = undefined;
                switch (statement) {
                    .log_call => |log_call| {
                        code_size += write_sequence_size;
                        strings_size += log_call.message.len + 1;
                        location = log_call.location;
                    },
                    .function_call => |function_call| {
                        code_size += call_sequence_size;
                        location = function_call.location;
                    },
                }
                if (code_size + strings_size > executable_size_max) {
                    __generate_executable_layout_report(module_diagnostic, .{
                        .module_index = @intCast(module_index),
                        .location = location,
                    });
                    return error.InvalidProgram;
                }
            }
            code_size += encoder.ret.len;
            if (code_size + strings_size > executable_size_max) {
                __generate_executable_layout_report(module_diagnostic, .{
                    .module_index = @intCast(module_index),
                    .location = function.location,
                });
                return error.InvalidProgram;
            }
        }
    }
    assert(function_index == function_count);
    assert(code_size + strings_size <= executable_size_max);
    return .{
        .function_offsets = function_offsets,
        .strings_offset = @intCast(code_size),
        .file_size = @intCast(code_size + strings_size),
    };
}

//
// Points `module_diagnostic` at `place` with executable_size_message, so both checks of
// __generate_executable_layout report the same way.
//
pub fn __generate_executable_layout_report(
    module_diagnostic: *ModuleDiagnostic,
    place: SizeErrorPlace,
) void {
    assert(place.location.line >= 1);

    module_diagnostic.* = .{
        .module_index = place.module_index,
        .diagnostic = .{
            .location = place.location,
            .message = executable_size_message,
        },
    };
    assert(module_diagnostic.diagnostic.message.len > 0);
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
// Appends a `call` to the function whose block starts at `target_address`, for a function call
// statement and for the entry code. The bytes are appended at the file offset `bytes` has
// reached, which maps to base_address plus that offset.
//
pub fn __generate_executable_append_call(bytes: *std.ArrayList(u8), target_address: u64) void {
    assert(target_address >= elf_header.base_address + elf_header.headers_size);

    const start = bytes.items.len;

    //
    // The call counts from the end of its own 5 bytes.
    //
    const next_instruction_address = elf_header.base_address + bytes.items.len +
        call_sequence_size;
    const displacement = @as(i64, @intCast(target_address)) -
        @as(i64, @intCast(next_instruction_address));
    bytes.appendSliceAssumeCapacity(&encoder.encode_call_relative32(@intCast(displacement)));
    assert(bytes.items.len - start == call_sequence_size);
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
