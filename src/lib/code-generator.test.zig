//
// Tests the code generator: that the executable for each target has the layout code-generator.zig
// describes, with the right headers, machine code and strings, and that each helper picks the
// sizes, limits, places and file formats of its target. x86-64-code.test.zig and
// aarch64-code.test.zig check each piece of machine code against an assembler.
//

const std = @import("std");
const ast = @import("ast.zig");
const aarch64_code = @import("aarch64-code.zig");
const code_generator = @import("code-generator.zig");
const code_place = @import("code-place.zig");
const elf_header = @import("elf-header.zig");
const diagnostic_module = @import("diagnostic.zig");
const macho_file = @import("macho-file.zig");
const pe_file = @import("pe-file.zig");
const resolver = @import("resolver.zig");
const stage_clock_module = @import("stage-clock.zig");
const target_module = @import("target.zig");
const x86_64_code = @import("x86-64-code.zig");

const elf = std.elf;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualSlices = std.testing.expectEqualSlices;
const expectEqualStrings = std.testing.expectEqualStrings;
const expectError = std.testing.expectError;
const Allocator = std.mem.Allocator;
const ModuleDiagnostic = diagnostic_module.ModuleDiagnostic;
const Target = target_module.Target;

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
                .location = .{
                    .line = 1,
                    .column = 10,
                },
                .is_exported = false,
                .body = &.{
                    .{
                        .log_call = .{
                            .message = "Hi",
                            .location = .{
                                .line = 1,
                                .column = 19,
                            },
                        },
                    },
                    .{
                        .function_call = .{
                            .function_name = "farewell",
                            .location = .{
                                .line = 1,
                                .column = 41,
                            },
                        },
                    },
                },
            },
        },
        .entry_call = .{
            .function_name = "main",
            .location = .{
                .line = 1,
                .column = 61,
            },
        },
    },
    .{
        .imports = &.{},
        .functions = &.{
            .{
                .name = "farewell",
                .location = .{
                    .line = 1,
                    .column = 17,
                },
                .is_exported = true,
                .body = &.{
                    .{
                        .log_call = .{
                            .message = "",
                            .location = .{
                                .line = 1,
                                .column = 19,
                            },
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
// The machine code of two_module_program for x86_64 Linux, which starts at the code address and
// whose strings start at `string_address`. It is the code the compiler wrote before it had other
// targets, byte for byte, so Linux executables have not changed.
//
fn two_module_linux_code(comptime string_address: u64) []const u8 {
    return comptime exit_code_bytes(1) ++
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
}

//
// The size of two_module_linux_code: two exits, two calls, two writes and two rets.
//
const two_module_linux_code_size = 2 * 12 + 2 * 5 + 2 * 39 + 2;

//
// Checks the whole x86_64 Linux executable for a two-module program, byte for byte after the
// headers.
//
test "generate_executable lays out headers, code and strings" {
    const gpa = std.testing.allocator;
    var module_diagnostic: ModuleDiagnostic = undefined;
    const executable = try code_generator.generate_executable(
        gpa,
        std.testing.io,
        &two_module_program,
        &two_module_resolution,
        .x86_64_linux,
        null,
        &module_diagnostic,
    );
    defer gpa.free(executable);

    const headers_size = elf_header.headers_size;
    const code_size = two_module_linux_code_size;
    try expectEqual(headers_size + code_size + "Hi\n\n".len, executable.len);

    var reader: std.Io.Reader = .fixed(executable);
    const header = try elf.Header.read(&reader);
    const code_address = elf_header.base_address + headers_size;
    try expectEqual(elf.EM.X86_64, header.machine);
    try expectEqual(code_address + 12, header.entry);

    const code = executable[headers_size..][0..code_size];
    try expectEqualSlices(u8, two_module_linux_code(code_address + code_size), code);
    try expectEqualStrings("Hi\n\n", executable[headers_size + code_size ..]);
}

//
// Checks generate_executable marks the layout and generate stages done on its clock: moving the
// clock's last mark back a second puts that second in the layout stage, the first it marks.
//
test "generate_executable marks the layout and generate stages done" {
    const gpa = std.testing.allocator;
    var clock: stage_clock_module.StageClock = undefined;
    stage_clock_module.init_stage_clock(&clock, std.testing.io);
    clock.last_mark.nanoseconds -= std.time.ns_per_s;
    const before_generate = std.Io.Clock.awake.now(std.testing.io);
    var module_diagnostic: ModuleDiagnostic = undefined;
    const executable = try code_generator.generate_executable(
        gpa,
        std.testing.io,
        &two_module_program,
        &two_module_resolution,
        .x86_64_linux,
        &clock,
        &module_diagnostic,
    );
    defer gpa.free(executable);
    const Stage = stage_clock_module.Stage;
    try expect(clock.stage_nanoseconds[@intFromEnum(Stage.layout)] >= std.time.ns_per_s);
    try expect(clock.stage_nanoseconds[@intFromEnum(Stage.generate)] < std.time.ns_per_s);
    try expect(clock.last_mark.nanoseconds >= before_generate.nanoseconds);
    try expectEqual(@as(u64, 0), clock.stage_nanoseconds[@intFromEnum(Stage.resolve)]);
}

//
// Checks the executable for every target has its file format and processor in its headers, the
// size its layout gives and the strings at the end of its code region.
//
test "generate_executable writes the file format of every target" {
    const gpa = std.testing.allocator;
    for (std.enums.values(Target)) |target| {
        var module_diagnostic: ModuleDiagnostic = undefined;
        const executable = try code_generator.generate_executable(
            gpa,
            std.testing.io,
            &two_module_program,
            &two_module_resolution,
            target,
            null,
            &module_diagnostic,
        );
        defer gpa.free(executable);

        const layout = try code_generator.__generate_executable_layout(
            gpa,
            &two_module_program,
            layout_options(target),
            &module_diagnostic,
        );
        defer gpa.free(layout.function_offsets);
        var file_layout: code_generator.FileLayout = undefined;
        code_generator.__generate_executable_file_layout(target, layout.region_end, &file_layout);
        try expectEqual(
            code_generator.__generate_executable_file_size(&file_layout),
            executable.len,
        );
        try expectEqualStrings("Hi\n\n", executable[layout.strings_offset..layout.region_end]);
        try expect_file_format(executable, target);
    }
}

//
// Checks `executable` starts with the magic number of the file format of `target` and names its
// processor: the ELF machine, the Mach-O CPU type or the PE machine.
//
fn expect_file_format(executable: []const u8, target: Target) !void {
    const processor = target_module.target_processor(target);
    switch (target_module.target_operating_system(target)) {
        .linux => {
            var reader: std.Io.Reader = .fixed(executable);
            const header = try elf.Header.read(&reader);
            var machine: elf.EM = .X86_64;
            if (processor == .aarch64) {
                machine = .AARCH64;
            }
            try expectEqual(machine, header.machine);
        },
        .macos => {
            try expectEqual(std.macho.MH_MAGIC_64, std.mem.readInt(u32, executable[0..4], .little));
            var cpu_type: std.macho.cpu_type_t = std.macho.CPU_TYPE_X86_64;
            if (processor == .aarch64) {
                cpu_type = std.macho.CPU_TYPE_ARM64;
            }
            try expectEqual(cpu_type, std.mem.readInt(i32, executable[4..8], .little));
        },
        .windows => {
            try expectEqualStrings("MZ", executable[0..2]);
            const pe_offset = std.mem.readInt(u32, executable[0x3c..0x40], .little);
            try expectEqualStrings("PE\x00\x00", executable[pe_offset..][0..4]);
            var machine: u16 = 0x8664;
            if (processor == .aarch64) {
                machine = 0xaa64;
            }
            const pe_machine = executable[pe_offset + 4 ..][0..2];
            try expectEqual(machine, std.mem.readInt(u16, pe_machine, .little));
        },
    }
}

//
// Returns the LayoutOptions generate_executable uses for `target`.
//
fn layout_options(target: Target) code_generator.LayoutOptions {
    return .{
        .code_sizes = code_generator.executable_code_sizes(target),
        .headers_size = code_generator.executable_headers_size(
            target_module.target_operating_system(target),
        ),
        .size_limit = size_limit_of(target),
    };
}

//
// Returns a pointer to the size limit constant of `target`, which lives as long as the program,
// so a LayoutOptions can point at it.
//
fn size_limit_of(target: Target) *const code_generator.SizeLimit {
    switch (target) {
        .x86_64_linux => {
            return &code_generator.x86_64_linux_size_limit;
        },
        .x86_64_macos, .x86_64_windows => {
            return &code_generator.x86_64_library_size_limit;
        },
        .aarch64_linux, .aarch64_macos, .aarch64_windows => {
            return &code_generator.aarch64_size_limit;
        },
    }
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
                    .location = .{
                        .line = 1,
                        .column = 10,
                    },
                    .is_exported = false,
                    .body = &.{},
                },
            },
            .entry_call = .{
                .function_name = "main",
                .location = .{
                    .line = 1,
                    .column = 20,
                },
            },
        },
    };
    const resolution: resolver.Resolution = .{
        .call_targets = &.{},
        .entry_function_index = 0,
    };
    var module_diagnostic: ModuleDiagnostic = undefined;
    const executable = try code_generator.generate_executable(
        gpa,
        std.testing.io,
        &modules,
        &resolution,
        .x86_64_linux,
        null,
        &module_diagnostic,
    );
    defer gpa.free(executable);

    const expected_code = comptime exit_code_bytes(1) ++ "\xe8\x0c\x00\x00\x00" ++
        exit_code_bytes(0) ++ "\xc3";
    try expectEqualSlices(u8, expected_code, executable[elf_header.headers_size..]);
}

//
// Calls generate_executable for every target with the allocator checkAllAllocationFailures gives,
// freeing each result.
//
fn generate_example(gpa: Allocator) !void {
    for (std.enums.values(Target)) |target| {
        var module_diagnostic: ModuleDiagnostic = undefined;
        const executable = try code_generator.generate_executable(
            gpa,
            std.testing.io,
            &two_module_program,
            &two_module_resolution,
            target,
            null,
            &module_diagnostic,
        );
        gpa.free(executable);
    }
}

//
// Checks generate_executable leaks no memory when its allocation fails.
//
test "generate_executable frees everything when an allocation fails" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, generate_example, .{});
}

//
// Checks executable_size_limit gives each target the limit of its processor and, on x86_64, of
// its file format, with a message that names the limit and why.
//
test "executable_size_limit gives the limit of each target" {
    const linux = code_generator.executable_size_limit(.x86_64_linux);
    try expectEqual(2147483647, linux.size_max);
    try expectEqualStrings(
        "The executable would grow past its limit of 2147483647 bytes here, because its calls " ++
            "and jumps are 32-bit.",
        linux.message,
    );
    for ([_]Target{ .x86_64_macos, .x86_64_windows }) |target| {
        const limit = code_generator.executable_size_limit(target);
        try expectEqual(2147418111, limit.size_max);
        try expectEqualStrings(
            "The executable would grow past its limit of 2147418111 bytes here, because its " ++
                "calls and jumps are 32-bit.",
            limit.message,
        );
    }
    for ([_]Target{ .aarch64_linux, .aarch64_macos, .aarch64_windows }) |target| {
        const limit = code_generator.executable_size_limit(target);
        try expectEqual(134217727, limit.size_max);
        try expectEqualStrings(
            "The executable would grow past its limit of 134217727 bytes here, because its " ++
                "calls and jumps reach 128 MiB.",
            limit.message,
        );
    }
}

//
// Checks executable_headers_size gives the size of each file format's headers.
//
test "executable_headers_size gives the headers of each file format" {
    try expectEqual(120, code_generator.executable_headers_size(.linux));
    try expectEqual(896, code_generator.executable_headers_size(.macos));
    try expectEqual(512, code_generator.executable_headers_size(.windows));
}

//
// Checks executable_code_sizes gives the sizes of the code writer of each target's processor.
//
test "executable_code_sizes gives the sizes of each target's code writer" {
    for (std.enums.values(Target)) |target| {
        const operating_system = target_module.target_operating_system(target);
        var expected = x86_64_code.code_sizes(operating_system);
        if (target_module.target_processor(target) == .aarch64) {
            expected = aarch64_code.code_sizes(operating_system);
        }
        try expectEqual(expected, code_generator.executable_code_sizes(target));
    }
}

//
// Checks __generate_executable_layout places each function after the entry code and the strings
// after the last function, on both processors.
//
test "__generate_executable_layout works out every offset" {
    const gpa = std.testing.allocator;
    var module_diagnostic: ModuleDiagnostic = undefined;
    const layout = try code_generator.__generate_executable_layout(
        gpa,
        &two_module_program,
        layout_options(.x86_64_linux),
        &module_diagnostic,
    );
    defer gpa.free(layout.function_offsets);

    //
    // Headers 120, failure 12, entry call 5 and success 12 put main at 149. Main's write, call and
    // ret take 45 bytes, and farewell's write and ret take 40.
    //
    try expectEqualSlices(u32, &.{ 149, 194 }, layout.function_offsets);
    try expectEqual(234, layout.strings_offset);
    try expectEqual(238, layout.region_end);

    const aarch64_layout = try code_generator.__generate_executable_layout(
        gpa,
        &two_module_program,
        layout_options(.aarch64_linux),
        &module_diagnostic,
    );
    defer gpa.free(aarch64_layout.function_offsets);

    //
    // Headers 120, failure 12, entry `bl` 4 and success 12 put main at 148. Main's `stp`, write,
    // `bl`, `ldp` and `ret` take 56 bytes, and farewell's `stp`, write, `ldp` and `ret` take 52.
    //
    try expectEqualSlices(u32, &.{ 148, 204 }, aarch64_layout.function_offsets);
    try expectEqual(256, aarch64_layout.strings_offset);
    try expectEqual(260, aarch64_layout.region_end);
}

//
// Calls __generate_executable_layout with the allocator checkAllAllocationFailures gives, freeing
// the result.
//
fn layout_example(gpa: Allocator) !void {
    var module_diagnostic: ModuleDiagnostic = undefined;
    const layout = try code_generator.__generate_executable_layout(
        gpa,
        &two_module_program,
        layout_options(.x86_64_linux),
        &module_diagnostic,
    );
    gpa.free(layout.function_offsets);
}

//
// Checks __generate_executable_layout leaks no memory when its allocation fails.
//
test "__generate_executable_layout frees everything when an allocation fails" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, layout_example, .{});
}

//
// Returns a message of `length` bytes that only __generate_executable_layout reads, and reads only
// its length, so a test can reach the size limit of the executable without allocating 2 GiB.
//
fn message_of_length(byte: *const u8, length: u64) []const u8 {
    const bytes: [*]const u8 = @ptrCast(byte);
    return bytes[0..length];
}

//
// Builds a module whose one function logs a message of `length` bytes and then runs `tail`, for
// the tests of the size limit. The function's name is at line 2, column 10, the log call at line
// 3, column 3 and the tail at line 4, column 3.
//
fn sized_module(byte: *const u8, length: u64, tail: []const ast.Statement) !ast.Module {
    const gpa = std.testing.allocator;
    const body = try gpa.alloc(ast.Statement, 1 + tail.len);
    body[0] = .{
        .log_call = .{
            .message = message_of_length(byte, length),
            .location = .{
                .line = 3,
                .column = 3,
            },
        },
    };
    @memcpy(body[1..], tail);
    const functions = try gpa.alloc(ast.FunctionDeclaration, 1);
    functions[0] = .{
        .name = "main",
        .location = .{
            .line = 2,
            .column = 10,
        },
        .is_exported = false,
        .body = body,
    };
    return .{
        .imports = &.{},
        .functions = functions,
        .entry_call = null,
    };
}

//
// Frees what sized_module allocated.
//
fn free_sized_module(module: *const ast.Module) void {
    const gpa = std.testing.allocator;
    gpa.free(module.functions[0].body);
    gpa.free(module.functions);
}

//
// Lays out `modules` for `target`, expecting the size limit to stop it, and checks the Diagnostic
// points at `expected_line` and `expected_column` of module 1 with the target's message.
//
fn expect_size_error(
    target: Target,
    modules: []const ast.Module,
    expected_line: u64,
    expected_column: u64,
) !void {
    var module_diagnostic: ModuleDiagnostic = undefined;
    try expectError(error.InvalidProgram, code_generator.__generate_executable_layout(
        std.testing.allocator,
        modules,
        layout_options(target),
        &module_diagnostic,
    ));
    try expectEqual(1, module_diagnostic.module_index);
    try expectEqual(expected_line, module_diagnostic.diagnostic.location.line);
    try expectEqual(expected_column, module_diagnostic.diagnostic.location.column);
    try expectEqualStrings(
        code_generator.executable_size_limit(target).message,
        module_diagnostic.diagnostic.message,
    );
}

//
// Returns the longest message of a function that logs it and returns, in a code region for
// `target` that is exactly its size limit: the code before the first function, the function start,
// the write, the message's line feed and the return take the rest.
//
fn largest_message(target: Target) u64 {
    const options = layout_options(target);
    const sizes = options.code_sizes;
    const code_start = options.headers_size + sizes.exit + sizes.entry + sizes.exit;
    return options.size_limit.size_max - code_start - sizes.function_start - sizes.write - 1 -
        sizes.function_return;
}

//
// An empty module, which comes first in the tests of the size limit so the error is in module 1.
//
const empty_module: ast.Module = .{
    .imports = &.{},
    .functions = &.{},
    .entry_call = null,
};

//
// Checks __generate_executable_layout, for `target`, reports a log call whose message takes the
// code region past its limit, at the log call, a function call that does, at the call, and a
// return that does, at the function's name, and accepts a code region of exactly the limit.
//
fn expect_size_limit(target: Target) !void {
    const byte: u8 = 'x';
    const largest = largest_message(target);
    const sizes = code_generator.executable_code_sizes(target);

    const log_module = try sized_module(&byte, largest + sizes.function_return + 1, &.{});
    defer free_sized_module(&log_module);
    try expect_size_error(target, &.{ empty_module, log_module }, 3, 3);

    //
    // The call replaces the return at the end of the size, so the message is longer by the return
    // and shorter by the call, and one more byte takes it past.
    //
    const call_module = try sized_module(
        &byte,
        largest + sizes.function_return + 1 - sizes.call,
        &.{
            .{
                .function_call = .{
                    .function_name = "main",
                    .location = .{
                        .line = 4,
                        .column = 3,
                    },
                },
            },
        },
    );
    defer free_sized_module(&call_module);
    try expect_size_error(target, &.{ empty_module, call_module }, 4, 3);

    const return_module = try sized_module(&byte, largest + 1, &.{});
    defer free_sized_module(&return_module);
    try expect_size_error(target, &.{ empty_module, return_module }, 2, 10);

    const fitting_module = try sized_module(&byte, largest, &.{});
    defer free_sized_module(&fitting_module);
    var module_diagnostic: ModuleDiagnostic = undefined;
    const layout = try code_generator.__generate_executable_layout(
        std.testing.allocator,
        &.{fitting_module},
        layout_options(target),
        &module_diagnostic,
    );
    defer std.testing.allocator.free(layout.function_offsets);
    try expectEqual(code_generator.executable_size_limit(target).size_max, layout.region_end);
}

//
// Checks the size limit of every target: a log call, a call and a return past it, and a code
// region exactly at it.
//
test "__generate_executable_layout reports a statement past the size limit of each target" {
    for (std.enums.values(Target)) |target| {
        try expect_size_limit(target);
    }
}

//
// Checks generate_executable passes on the size error of the layout and frees what it made.
//
test "generate_executable reports an executable past the size limit" {
    const byte: u8 = 'x';
    const module = try sized_module(&byte, 1 << 31, &.{});
    defer free_sized_module(&module);
    for ([_]Target{ .x86_64_linux, .aarch64_windows }) |target| {
        var module_diagnostic: ModuleDiagnostic = undefined;
        try expectError(error.InvalidProgram, code_generator.generate_executable(
            std.testing.allocator,
            std.testing.io,
            &.{module},
            &.{
                .call_targets = &.{},
                .entry_function_index = 0,
            },
            target,
            null,
            &module_diagnostic,
        ));
        try expectEqual(0, module_diagnostic.module_index);
        try expectEqual(3, module_diagnostic.diagnostic.location.line);
        try expectEqualStrings(
            code_generator.executable_size_limit(target).message,
            module_diagnostic.diagnostic.message,
        );
    }
}

//
// Checks __generate_executable_layout_report points the Diagnostic at the place with the message.
//
test "__generate_executable_layout_report fills in the diagnostic" {
    var module_diagnostic: ModuleDiagnostic = undefined;
    code_generator.__generate_executable_layout_report(&module_diagnostic, .{
        .module_index = 5,
        .location = .{
            .line = 7,
            .column = 9,
        },
    }, code_generator.aarch64_size_limit.message);
    try expectEqual(5, module_diagnostic.module_index);
    try expectEqual(7, module_diagnostic.diagnostic.location.line);
    try expectEqual(9, module_diagnostic.diagnostic.location.column);
    try expectEqualStrings(
        code_generator.aarch64_size_limit.message,
        module_diagnostic.diagnostic.message,
    );
}

//
// Checks __generate_executable_file_layout and __generate_executable_file_size give the ELF file
// the code region alone and the Mach-O and PE files the layout of their own writers.
//
test "__generate_executable_file_layout gives each operating system its file format" {
    var file_layout: code_generator.FileLayout = undefined;
    code_generator.__generate_executable_file_layout(.aarch64_linux, 4000, &file_layout);
    try expectEqual(4000, file_layout.linux);
    try expectEqual(4000, code_generator.__generate_executable_file_size(&file_layout));

    code_generator.__generate_executable_file_layout(.aarch64_macos, 4000, &file_layout);
    const macho_layout = macho_file.macho_layout(.aarch64, 4000);
    try expectEqual(macho_layout, file_layout.macos);
    try expectEqual(
        macho_layout.file_size,
        code_generator.__generate_executable_file_size(&file_layout),
    );

    code_generator.__generate_executable_file_layout(.x86_64_macos, 4000, &file_layout);
    try expectEqual(macho_file.macho_layout(.x86_64, 4000), file_layout.macos);

    code_generator.__generate_executable_file_layout(.x86_64_windows, 4000, &file_layout);
    const pe_layout = pe_file.pe_layout(4000);
    try expectEqual(pe_layout, file_layout.windows);
    try expectEqual(
        pe_layout.file_size,
        code_generator.__generate_executable_file_size(&file_layout),
    );
}

//
// Checks __generate_executable_code_place puts each file format's code where its loader maps it
// and points at each import entry the code calls through.
//
test "__generate_executable_code_place gives each file format's addresses" {
    var file_layout: code_generator.FileLayout = undefined;
    var place: code_place.CodePlace = undefined;

    code_generator.__generate_executable_file_layout(.x86_64_linux, 4000, &file_layout);
    code_generator.__generate_executable_code_place(&file_layout, &place);
    try expectEqual(code_place.CodePlace{
        .operating_system = .linux,
        .base_address = 0x400000,
        .exit_address = 0,
        .write_address = 0,
        .get_std_handle_address = 0,
    }, place);

    code_generator.__generate_executable_file_layout(.aarch64_macos, 4000, &file_layout);
    code_generator.__generate_executable_code_place(&file_layout, &place);
    try expectEqual(code_place.CodePlace{
        .operating_system = .macos,
        .base_address = 0x100000000,
        .exit_address = macho_file.macho_import_address(&file_layout.macos, .exit),
        .write_address = macho_file.macho_import_address(&file_layout.macos, .write),
        .get_std_handle_address = 0,
    }, place);

    code_generator.__generate_executable_file_layout(.aarch64_windows, 4000, &file_layout);
    code_generator.__generate_executable_code_place(&file_layout, &place);
    try expectEqual(code_place.CodePlace{
        .operating_system = .windows,
        .base_address = 0x140000e00,
        .exit_address = pe_file.pe_import_address(&file_layout.windows, .exit_process),
        .write_address = pe_file.pe_import_address(&file_layout.windows, .write_file),
        .get_std_handle_address = pe_file.pe_import_address(
            &file_layout.windows,
            .get_std_handle,
        ),
    }, place);
    try expectEqual(
        pe_file.pe_code_address(&file_layout.windows, 0x200),
        place.base_address + 0x200,
    );
}

//
// Checks __generate_executable_append_code writes the x86_64 Linux code of two_module_program
// after the room for the headers.
//
test "__generate_executable_append_code writes every block at its offset" {
    const gpa = std.testing.allocator;
    var module_diagnostic: ModuleDiagnostic = undefined;
    const layout = try code_generator.__generate_executable_layout(
        gpa,
        &two_module_program,
        layout_options(.x86_64_linux),
        &module_diagnostic,
    );
    defer gpa.free(layout.function_offsets);

    var buffer: [elf_header.headers_size + two_module_linux_code_size]u8 = undefined;
    var bytes: std.ArrayList(u8) = .initBuffer(&buffer);
    bytes.appendNTimesAssumeCapacity(0, elf_header.headers_size);
    const place: code_place.CodePlace = .{
        .operating_system = .linux,
        .base_address = elf_header.base_address,
        .exit_address = 0,
        .write_address = 0,
        .get_std_handle_address = 0,
    };
    code_generator.__generate_executable_append_code(
        x86_64_code,
        &bytes,
        &place,
        &two_module_program,
        &two_module_resolution,
        &layout,
    );
    const code_address = elf_header.base_address + elf_header.headers_size;
    try expectEqualSlices(
        u8,
        two_module_linux_code(code_address + two_module_linux_code_size),
        bytes.items[elf_header.headers_size..],
    );
}

//
// Checks __generate_executable_append_strings writes each message with its line feed, in order.
//
test "__generate_executable_append_strings writes every message in order" {
    var buffer: [8]u8 = undefined;
    var bytes: std.ArrayList(u8) = .initBuffer(&buffer);
    bytes.appendSliceAssumeCapacity("ab");
    code_generator.__generate_executable_append_strings(&bytes, &two_module_program);
    try expectEqualStrings("abHi\n\n", bytes.items);
}

//
// Checks __generate_executable_write_file writes the ELF headers with the entry address, and the
// Mach-O and PE writers' headers, around a code region it leaves as it is.
//
test "__generate_executable_write_file writes the headers of each file format" {
    const gpa = std.testing.allocator;
    var buffer: [elf_header.headers_size + 8]u8 = undefined;
    @memset(&buffer, 0xaa);
    var file_layout: code_generator.FileLayout = undefined;
    code_generator.__generate_executable_file_layout(.aarch64_linux, buffer.len, &file_layout);
    code_generator.__generate_executable_write_file(std.testing.io, &buffer, &file_layout, .{
        .processor = .aarch64,
        .entry_offset = elf_header.headers_size + 4,
        .strings_offset = elf_header.headers_size + 8,
    });
    var reader: std.Io.Reader = .fixed(&buffer);
    const header = try elf.Header.read(&reader);
    try expectEqual(elf.EM.AARCH64, header.machine);
    try expectEqual(elf_header.base_address + elf_header.headers_size + 4, header.entry);
    try expectEqualSlices(u8, &([_]u8{0xaa} ** 8), buffer[elf_header.headers_size..]);

    const region_end = 0x400;
    for ([_]Target{ .x86_64_macos, .aarch64_windows }) |target| {
        code_generator.__generate_executable_file_layout(target, region_end, &file_layout);
        const file_size = code_generator.__generate_executable_file_size(&file_layout);

        const file = try gpa.alloc(u8, file_size);
        defer gpa.free(file);

        @memset(file, 0xaa);
        code_generator.__generate_executable_write_file(std.testing.io, file, &file_layout, .{
            .processor = target_module.target_processor(target),
            .entry_offset = 0x380,
            .strings_offset = 0x390,
        });
        try expect_file_format(file, target);
        try expect(std.mem.allEqual(u8, file[0x380..region_end], 0xaa));
    }
}
