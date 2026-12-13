//
// Turns the modules of a resolved program into the bytes of an executable for one target. Like
// Zig's own backends and linkers, it encodes the machine code and writes the executable file
// itself: x86-64-code.zig and aarch64-code.zig write the code for each processor, and
// elf-header.zig, macho-file.zig and pe-file.zig write the file format of each operating system
// around it.
//
// The file has the headers of its format, then the code region, then on macOS and Windows the
// import tables and on macOS the code signature:
//
//   headers    The ELF, Mach-O or PE headers.
//   failure    Exits with code 1. It comes first, so each failure check jumps backwards to an
//              address already known and no jump needs patching later.
//   entry      Calls the function the entry call names, after getting the handle of standard
//              output on Windows. The entry address is the start of this.
//   success    Exits with code 0. The entry code runs into it when the call returns.
//   functions  One block per function of every module, in load order and then declaration order.
//              Each block has the function start, one piece of code per statement, then the
//              return. A console.log statement is a write block, which jumps to the failure code
//              when the write fails or writes fewer bytes than asked. A function call statement is
//              a call.
//   strings    Each message followed by a line feed, in the order of the console.log statements
//              in the function code.
//

const std = @import("std");
const aarch64_code = @import("aarch64-code.zig");
const ast = @import("ast.zig");
const code_place = @import("code-place.zig");
const diagnostic_module = @import("diagnostic.zig");
const elf_header = @import("elf-header.zig");
const macho_file = @import("macho-file.zig");
const pe_file = @import("pe-file.zig");
const resolver = @import("resolver.zig");
const stage_clock_module = @import("stage-clock.zig");
const target_module = @import("target.zig");
const x86_64_code = @import("x86-64-code.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const CodePlace = code_place.CodePlace;
const CodeSizes = code_place.CodeSizes;
const ModuleDiagnostic = diagnostic_module.ModuleDiagnostic;
const ProgramError = diagnostic_module.ProgramError;
const SourceLocation = diagnostic_module.SourceLocation;
const StageClock = stage_clock_module.StageClock;
const OperatingSystem = target_module.OperatingSystem;
const Processor = target_module.Processor;
const Target = target_module.Target;

//
// The largest the code region of an executable may be, which is the headers, the code and the
// strings, and the message for the statement that would take it past. Each target has one,
// because each processor's calls and jumps reach a different distance.
//
pub const SizeLimit = struct {
    //
    // The largest code region, in bytes.
    //
    size_max: u64,

    //
    // The message for the statement, or the function's return, that would take the code region
    // past size_max.
    //
    message: []const u8,
};

//
// The limit on x86_64 Linux, just under 2 GiB. Every call and every jump to the failure code is a
// 32-bit signed displacement within the file, and every message length is the signed 32-bit
// immediate of `cmp rax`, so the whole file must fit in an i32.
//
pub const x86_64_linux_size_limit: SizeLimit = .{
    .size_max = std.math.maxInt(i32),
    .message = std.fmt.comptimePrint(
        "The executable would grow past its limit of {d} bytes here, because its calls and " ++
            "jumps are 32-bit.",
        .{std.math.maxInt(i32)},
    ),
};

//
// The limit on x86_64 macOS and Windows: 64 KiB less than on Linux, because the code also reaches
// the __got or the import address table, which comes after the code region on the next page or
// two, with a 32-bit displacement.
//
pub const x86_64_library_size_limit: SizeLimit = .{
    .size_max = std.math.maxInt(i32) - 0x10000,
    .message = std.fmt.comptimePrint(
        "The executable would grow past its limit of {d} bytes here, because its calls and " ++
            "jumps are 32-bit.",
        .{std.math.maxInt(i32) - 0x10000},
    ),
};

//
// The limit on aarch64, just under 128 MiB: `bl` and `b` reach 128 MiB either way, and every call
// and every jump to the failure code stays within the code region. `adrp` reaches 4 GiB, so the
// strings and the imports are well within its reach.
//
pub const aarch64_size_limit: SizeLimit = .{
    .size_max = (1 << 27) - 1,
    .message = std.fmt.comptimePrint(
        "The executable would grow past its limit of {d} bytes here, because its calls and " ++
            "jumps reach 128 MiB.",
        .{(1 << 27) - 1},
    ),
};

comptime {
    assert(x86_64_library_size_limit.size_max < x86_64_linux_size_limit.size_max);
    assert(aarch64_size_limit.size_max < x86_64_library_size_limit.size_max);
    assert(macho_file.macho_headers_size < aarch64_size_limit.size_max);
    assert(pe_file.pe_headers_size < aarch64_size_limit.size_max);
}

//
// Returns the size limit of the code region for `target`, so the layout and its error message
// agree with the reach of the target's calls and jumps.
//
pub fn executable_size_limit(target: Target) SizeLimit {
    switch (target) {
        .x86_64_linux => {
            return x86_64_linux_size_limit;
        },
        .x86_64_macos, .x86_64_windows => {
            return x86_64_library_size_limit;
        },
        .aarch64_linux, .aarch64_macos, .aarch64_windows => {
            assert(target_module.target_processor(target) == .aarch64);
            return aarch64_size_limit;
        },
    }
}

//
// Returns the size of the headers at the start of a file for `operating_system`, where the code
// region starts.
//
pub fn executable_headers_size(operating_system: OperatingSystem) u32 {
    switch (operating_system) {
        .linux => {
            return elf_header.headers_size;
        },
        .macos => {
            return macho_file.macho_headers_size;
        },
        .windows => {
            assert(pe_file.pe_headers_size % 4 == 0);
            return pe_file.pe_headers_size;
        },
    }
}

//
// Returns the size of each piece of code the code writer for `target` writes.
//
pub fn executable_code_sizes(target: Target) CodeSizes {
    const operating_system = target_module.target_operating_system(target);
    switch (target_module.target_processor(target)) {
        .x86_64 => {
            return x86_64_code.code_sizes(operating_system);
        },
        .aarch64 => {
            return aarch64_code.code_sizes(operating_system);
        },
    }
}

//
// Builds the executable for `target` from `modules`, in load order, whose calls `resolution`
// resolves, so the compiler can write it to a file. Marks the layout and generate stages done on
// `stage_clock` when there is one. Returns the bytes of the whole file, owned by the caller. When
// the code region would be larger than the target's size limit, it points `module_diagnostic` at
// the statement that takes it past and returns error.InvalidProgram. `io` runs the tasks that hash
// the pages of a macOS executable's code signature.
//
pub fn generate_executable(
    gpa: Allocator,
    io: std.Io,
    modules: []const ast.Module,
    resolution: *const resolver.Resolution,
    target: Target,
    stage_clock: ?*StageClock,
    module_diagnostic: *ModuleDiagnostic,
) (Allocator.Error || ProgramError)![]u8 {
    assert(modules.len >= 1);

    const operating_system = target_module.target_operating_system(target);
    const headers_size = executable_headers_size(operating_system);
    const size_limit = executable_size_limit(target);
    const layout = try __generate_executable_layout(gpa, modules, .{
        .code_sizes = executable_code_sizes(target),
        .headers_size = headers_size,
        .size_limit = &size_limit,
    }, module_diagnostic);
    defer gpa.free(layout.function_offsets);
    assert(resolution.entry_function_index < layout.function_offsets.len);

    var file_layout: FileLayout = undefined;
    __generate_executable_file_layout(target, layout.region_end, &file_layout);
    const buffer = try gpa.alloc(u8, __generate_executable_file_size(&file_layout));
    stage_clock_module.mark_stage_done(stage_clock, .layout);

    //
    // The headers are written last, once the code is there to hash or point at, so the code
    // region starts after zeroed room for them.
    //
    var bytes: std.ArrayList(u8) = .initBuffer(buffer[0..layout.region_end]);
    bytes.appendNTimesAssumeCapacity(0, headers_size);
    var place: CodePlace = undefined;
    __generate_executable_code_place(&file_layout, &place);
    switch (target_module.target_processor(target)) {
        .x86_64 => {
            __generate_executable_append_code(
                x86_64_code,
                &bytes,
                &place,
                modules,
                resolution,
                &layout,
            );
        },
        .aarch64 => {
            __generate_executable_append_code(
                aarch64_code,
                &bytes,
                &place,
                modules,
                resolution,
                &layout,
            );
        },
    }
    __generate_executable_append_strings(&bytes, modules);
    assert(bytes.items.len == layout.region_end);
    assert(bytes.items.ptr == buffer.ptr);

    const exit_size = executable_code_sizes(target).exit;
    __generate_executable_write_file(io, buffer, &file_layout, .{
        .processor = target_module.target_processor(target),
        .entry_offset = headers_size + exit_size,
        .strings_offset = layout.strings_offset,
    });
    stage_clock_module.mark_stage_done(stage_clock, .generate);
    return buffer;
}

//
// Where each part of the code region goes, worked out before any code is written so every call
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
    // The file offset just after the last string: the end of the code region.
    //
    region_end: u32,
};

//
// What __generate_executable_layout needs to know about the target.
//
pub const LayoutOptions = struct {
    //
    // The size of each piece of code the target's code writer writes.
    //
    code_sizes: CodeSizes,

    //
    // The size of the headers before the code region.
    //
    headers_size: u32,

    //
    // The largest the code region may be, and the message when it would be larger.
    //
    size_limit: *const SizeLimit,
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
// Works out the Layout of the code region for `modules`, so generate_executable can make one
// allocation of the exact file size and write every address in one pass. The caller owns the
// returned function offsets. It adds up the size of the code region statement by statement, and
// when a statement, or a function's return, takes it past options.size_limit, it points
// `module_diagnostic` at that statement, or at the function's name, and returns
// error.InvalidProgram.
//
pub fn __generate_executable_layout(
    gpa: Allocator,
    modules: []const ast.Module,
    options: LayoutOptions,
    module_diagnostic: *ModuleDiagnostic,
) (Allocator.Error || ProgramError)!Layout {
    assert(options.headers_size > 0);
    assert(options.code_sizes.call > 0);

    var function_count: u32 = 0;
    for (modules) |module| {
        function_count += @intCast(module.functions.len);
    }
    const function_offsets = try gpa.alloc(u32, function_count);
    errdefer gpa.free(function_offsets);

    //
    // Both sizes are 64-bit, so adding a statement can go past the limit without overflowing.
    //
    const sizes = options.code_sizes;
    const size_max = options.size_limit.size_max;
    var code_size: u64 = options.headers_size + sizes.exit + sizes.entry + sizes.exit;
    var strings_size: u64 = 0;
    var function_index: u32 = 0;
    for (modules, 0..) |module, module_index| {
        for (module.functions) |function| {
            function_offsets[function_index] = @intCast(code_size);
            function_index += 1;
            code_size += sizes.function_start;
            for (function.body) |statement| {
                var location: SourceLocation = undefined;
                switch (statement) {
                    .log_call => |log_call| {
                        code_size += sizes.write;
                        strings_size += log_call.message.len + 1;
                        location = log_call.location;
                    },
                    .function_call => |function_call| {
                        code_size += sizes.call;
                        location = function_call.location;
                    },
                }
                if (code_size + strings_size > size_max) {
                    __generate_executable_layout_report(module_diagnostic, .{
                        .module_index = @intCast(module_index),
                        .location = location,
                    }, options.size_limit.message);
                    return error.InvalidProgram;
                }
            }
            code_size += sizes.function_return;
            if (code_size + strings_size > size_max) {
                __generate_executable_layout_report(module_diagnostic, .{
                    .module_index = @intCast(module_index),
                    .location = function.location,
                }, options.size_limit.message);
                return error.InvalidProgram;
            }
        }
    }
    assert(function_index == function_count);
    assert(code_size + strings_size <= size_max);
    return .{
        .function_offsets = function_offsets,
        .strings_offset = @intCast(code_size),
        .region_end = @intCast(code_size + strings_size),
    };
}

//
// Points `module_diagnostic` at `place` with `message`, so both checks of
// __generate_executable_layout report the same way.
//
pub fn __generate_executable_layout_report(
    module_diagnostic: *ModuleDiagnostic,
    place: SizeErrorPlace,
    message: []const u8,
) void {
    assert(place.location.line >= 1);
    assert(message.len > 0);

    module_diagnostic.* = .{
        .module_index = place.module_index,
        .diagnostic = .{
            .location = place.location,
            .message = message,
        },
    };
    assert(module_diagnostic.diagnostic.message.len > 0);
}

//
// Where every part of the file goes, for the file format of the target's operating system. The
// ELF file is the code region alone, so its layout is the size of the file.
//
pub const FileLayout = union(OperatingSystem) {
    //
    // The size of the ELF file, which ends with the code region.
    //
    linux: u64,

    //
    // The Mach-O layout around the code region.
    //
    macos: macho_file.MachoLayout,

    //
    // The PE layout around the code region.
    //
    windows: pe_file.PeLayout,
};

//
// Works out into `file_layout` where every part of the file for `target` goes when its code region
// ends at file offset `region_end`.
//
pub fn __generate_executable_file_layout(
    target: Target,
    region_end: u64,
    file_layout: *FileLayout,
) void {
    const operating_system = target_module.target_operating_system(target);
    assert(region_end > executable_headers_size(operating_system));

    switch (operating_system) {
        .linux => {
            file_layout.* = .{
                .linux = region_end,
            };
        },
        .macos => {
            const processor = target_module.target_processor(target);
            file_layout.* = .{
                .macos = macho_file.macho_layout(processor, region_end),
            };
        },
        .windows => {
            file_layout.* = .{
                .windows = pe_file.pe_layout(region_end),
            };
        },
    }
    assert(__generate_executable_file_size(file_layout) >= region_end);
}

//
// Returns the size of the whole file `file_layout` describes, so generate_executable can allocate
// it.
//
pub fn __generate_executable_file_size(file_layout: *const FileLayout) u64 {
    switch (file_layout.*) {
        .linux => |file_size| {
            assert(file_size > elf_header.headers_size);
            return file_size;
        },
        .macos => |*macho_layout| {
            assert(macho_layout.file_size > macho_layout.region_end);
            return macho_layout.file_size;
        },
        .windows => |*pe_layout| {
            assert(pe_layout.file_size > pe_layout.region_end);
            return pe_layout.file_size;
        },
    }
}

//
// Fills in `place` from `file_layout`: where the code region is in memory, and where the import
// entries the code calls through are, so the code writers can work out every distance.
//
pub fn __generate_executable_code_place(file_layout: *const FileLayout, place: *CodePlace) void {
    switch (file_layout.*) {
        .linux => {
            place.* = .{
                .operating_system = .linux,
                .base_address = elf_header.base_address,
                .exit_address = 0,
                .write_address = 0,
                .get_std_handle_address = 0,
            };
        },
        .macos => |*macho_layout| {
            place.* = .{
                .operating_system = .macos,
                .base_address = macho_file.macho_text_address,
                .exit_address = macho_file.macho_import_address(macho_layout, .exit),
                .write_address = macho_file.macho_import_address(macho_layout, .write),
                .get_std_handle_address = 0,
            };
        },
        .windows => |*pe_layout| {
            const headers_size = pe_file.pe_headers_size;
            place.* = .{
                .operating_system = .windows,
                .base_address = pe_file.pe_code_address(pe_layout, headers_size) - headers_size,
                .exit_address = pe_file.pe_import_address(pe_layout, .exit_process),
                .write_address = pe_file.pe_import_address(pe_layout, .write_file),
                .get_std_handle_address = pe_file.pe_import_address(pe_layout, .get_std_handle),
            };
        },
    }
    assert(code_place.code_place_is_valid(place));
    assert(place.operating_system == std.meta.activeTag(file_layout.*));
}

//
// Appends the code of the executable to `bytes`, which holds the zeroed room for the headers, with
// the code writer `Code` for the target's processor: the failure code, the entry code, the
// success code and every function's block, at the offsets `layout` gives.
//
pub fn __generate_executable_append_code(
    comptime Code: type,
    bytes: *std.ArrayList(u8),
    place: *const CodePlace,
    modules: []const ast.Module,
    resolution: *const resolver.Resolution,
    layout: *const Layout,
) void {
    assert(layout.function_offsets.len >= 1);
    assert(resolution.entry_function_index < layout.function_offsets.len);

    const failure_address = place.base_address + bytes.items.len;
    Code.append_exit(bytes, place, 1);
    Code.append_entry(
        bytes,
        place,
        place.base_address + layout.function_offsets[resolution.entry_function_index],
    );
    Code.append_exit(bytes, place, 0);

    var string_address = place.base_address + layout.strings_offset;
    var call_index: u32 = 0;
    var function_index: u32 = 0;
    for (modules) |module| {
        for (module.functions) |function| {
            assert(bytes.items.len == layout.function_offsets[function_index]);
            bytes.appendSliceAssumeCapacity(Code.function_start);
            for (function.body) |statement| {
                switch (statement) {
                    .log_call => |log_call| {
                        const byte_count: u32 = @intCast(log_call.message.len + 1);
                        Code.append_write(bytes, place, .{
                            .string_address = string_address,
                            .byte_count = byte_count,
                            .failure_address = failure_address,
                        });
                        string_address += byte_count;
                    },
                    .function_call => {
                        const target_index = resolution.call_targets[call_index];
                        Code.append_call(
                            bytes,
                            place,
                            place.base_address + layout.function_offsets[target_index],
                        );
                        call_index += 1;
                    },
                }
            }
            bytes.appendSliceAssumeCapacity(Code.function_return);
            function_index += 1;
        }
    }
    assert(call_index == resolution.call_targets.len);
    assert(function_index == layout.function_offsets.len);
    assert(bytes.items.len == layout.strings_offset);
    assert(string_address == place.base_address + layout.region_end);
}

//
// Appends every message and its line feed to `bytes`, in the order of the console.log statements
// in the function code, so each write block's string address points at its own message.
//
pub fn __generate_executable_append_strings(
    bytes: *std.ArrayList(u8),
    modules: []const ast.Module,
) void {
    assert(modules.len >= 1);

    const start = bytes.items.len;
    var string_count: u32 = 0;
    for (modules) |module| {
        for (module.functions) |function| {
            for (function.body) |statement| {
                switch (statement) {
                    .log_call => |log_call| {
                        bytes.appendSliceAssumeCapacity(log_call.message);
                        bytes.appendAssumeCapacity('\n');
                        string_count += 1;
                    },
                    .function_call => {},
                }
            }
        }
    }
    assert(bytes.items.len - start >= string_count);
}

//
// The parts of the code region __generate_executable_write_file needs to describe it in the
// headers.
//
pub const FileWriteOptions = struct {
    //
    // The processor the executable runs on.
    //
    processor: Processor,

    //
    // The file offset of the entry code, where the program starts.
    //
    entry_offset: u64,

    //
    // The file offset where the machine code ends and the strings start.
    //
    strings_offset: u64,
};

//
// Writes the file format around the code region in `buffer`, the whole file, whose code region is
// already filled in: the headers before it, and on macOS and Windows the import tables after it
// and on macOS the code signature last, whose pages tasks of `io` hash.
//
pub fn __generate_executable_write_file(
    io: std.Io,
    buffer: []u8,
    file_layout: *const FileLayout,
    options: FileWriteOptions,
) void {
    assert(buffer.len == __generate_executable_file_size(file_layout));
    assert(options.entry_offset < options.strings_offset);

    switch (file_layout.*) {
        .linux => |file_size| {
            const headers = elf_header.encode_headers(
                options.processor,
                file_size,
                elf_header.base_address + options.entry_offset,
            );
            @memcpy(buffer[0..headers.len], &headers);
        },
        .macos => |*macho_layout| {
            assert(macho_layout.processor == options.processor);
            macho_file.write_macho_file(io, buffer, macho_layout, .{
                .entry_offset = options.entry_offset,
                .strings_offset = options.strings_offset,
            });
        },
        .windows => |*pe_layout| {
            pe_file.write_pe_file(buffer, pe_layout, .{
                .processor = options.processor,
                .entry_offset = options.entry_offset,
            });
        },
    }
    assert(buffer[0] != 0);
}

test {
    _ = @import("code-generator.test.zig");
}
