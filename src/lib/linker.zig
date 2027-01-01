//
// Links a program into an executable. A load worker calls compile_module_code once per module,
// in parallel with the other workers: it runs the target's backend on each of the module's IR
// functions, finds each runtime function its code calls in the runtime image, and gathers the
// module's data blobs into one read-only and one writable buffer. Once every module is loaded,
// link_program runs on the calling thread: it links the modules to one another, lays the
// executable out, patches every reference in the code and data, writes the ProgramInfo record the
// runtime starts from and the startup stub, and makes the executable's parts, which borrow the
// module buffers and the runtime image's bytes wherever they need no change.
//
// Every executable has the same layout, from its base address, whatever the format:
//
//   text     The format's headers, the linker's read-only data (paths, export names, requested
//            module lists), each module's read-only data, the startup stub, each module's code in
//            load order, and then, on the next page, the runtime image's read-only and executable
//            segments at the distance from each other the image gives them. With the code last,
//            only code lies between a call and the runtime function it reaches on aarch64.
//   runtime  The runtime image's writable segments, with their relocated slots patched for the
//            address the image lands at.
//   data     The import table of the format (__got on macOS, the import data and the table the
//            stub copies the import address tables into on Windows), the ProgramInfo record with
//            its module and export records, the relocation table on macOS, each module's
//            writable data, and the program's global cells, which take no room in the file.
//
// A file offset in the three segments is the same as the distance from the base address, so the
// file reads like memory.
//

const std = @import("std");
const aarch64_backend = @import("aarch64-backend.zig");
const diagnostic_module = @import("diagnostic.zig");
const elf_header = @import("elf-header.zig");
const executable_module = @import("executable.zig");
const ir = @import("ir.zig");
const lower_module = @import("lower-module.zig");
const machine_code = @import("machine-code.zig");
const node_modules = @import("node-modules.zig");
const macho_code_signature = @import("macho-code-signature.zig");
const macho_file = @import("macho-file.zig");
const module_linker = @import("module-linker.zig");
const os_imports = @import("os-imports.zig");
const pe_file = @import("pe-file.zig");
const runtime_image = @import("runtime-image.zig");
const runtime_pack = @import("runtime-pack.zig");
const runtime_report = @import("runtime-report.zig");
const runtime_shake = @import("runtime-shake.zig");
const startup_stub = @import("startup-stub.zig");
const stage_clock_module = @import("stage-clock.zig");
const target_module = @import("target.zig");
const x86_64_backend = @import("x86-64-backend.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const Executable = executable_module.Executable;
const LoweredModule = lower_module.LoweredModule;
const ModuleDiagnostic = diagnostic_module.ModuleDiagnostic;
const ModuleLink = module_linker.ModuleLink;
const OperatingSystem = target_module.OperatingSystem;
const Processor = target_module.Processor;
const RelocationKind = machine_code.RelocationKind;
const RuntimeImage = runtime_image.RuntimeImage;
const Segment = executable_module.Segment;
const Target = target_module.Target;
const StageClock = stage_clock_module.StageClock;

//
// The name of the runtime function the startup stub calls.
//
pub const runtime_start_symbol = "jsn_runtime_start";

//
// The runtime symbol that keeps the prototypes of the primitives and the JSON the console's %j
// writes (jsn_keep_program_lookups in src/runtime/exports.zig), which the linker keeps unless
// every module of the program is plain console output.
//
pub const program_lookups_symbol = "jsn_keep_program_lookups";

//
// The runtime symbol that keeps the code that makes node's error for an import that names nothing
// (jsn_keep_module_resolution in src/runtime/exports-elements.zig), which the linker keeps when a
// module failed for one.
//
pub const module_resolution_symbol = "jsn_keep_module_resolution";

//
// The Node.js modules a plain CommonJS program loads, the loader and node:path, whose runtime
// code looks no property up on a primitive and gives the console no format string, so a program
// whose own modules are plain console output still goes without what program_lookups_symbol
// keeps. The test version of the runtime stops a program where that proves wrong
// (conversions.prototype_of_primitive), as the smoke tests' plain CommonJS example would show.
//
pub const plain_native_modules = [_][]const u8{ "node:internal/commonjs", "node:path" };

//
// Whether the module at `path` is one of plain_native_modules.
//
pub fn is_plain_native_module(path: []const u8) bool {
    for (plain_native_modules) |name| {
        if (std.mem.eql(u8, name, path)) return true;
    }
    return false;
}

//
// The size of the ProgramInfo record before its module records, as src/runtime/program-info.zig
// reads it.
//
pub const program_info_size: u32 = 10 * 8;

//
// The size of one ModuleInfo record.
//
pub const module_info_size: u32 = 14 * 8;

//
// The size of one ExportInfo record.
//
pub const export_info_size: u32 = 5 * 8;

//
// The load order index of a module a request names that is not part of the program: a file only
// `import()` names that could not be loaded. The linker writes it as missing_module_word.
//
pub const missing_module: u32 = std.math.maxInt(u32);

//
// The module index word the runtime reads for a module that is not part of the program, so the
// `import()` that names it rejects.
//
pub const missing_module_word: u64 = std.math.maxInt(u64);

//
// The ExportInfo kind of a name whose value is in a program global cell, which the record's slot
// field gives as an index into the globals.
//
pub const export_kind_global: u64 = 2;

//
// The ExportInfo kind of a name that holds the namespace object of the module the record's module
// field gives.
//
pub const export_kind_namespace: u64 = 1;

//
// The ModuleInfo flag of a module with top-level await.
//
pub const module_flag_async: u64 = 1 << 0;

//
// The ModuleInfo flag of a module that defines globals, which the runtime runs before the entry
// module.
//
pub const module_flag_globals: u64 = 1 << 1;

//
// The ModuleInfo flag of a module that could not be loaded because a file it imports statically,
// or the module itself, does not exist or cannot be read. The runtime rejects an `import()` of it,
// or throws from a `require` of it, with a TypeError of its failure message.
//
pub const module_flag_failed_resolution: u64 = 1 << 2;

//
// The ModuleInfo flag of a module that could not be loaded because it, or a module it imports
// statically, breaks the grammar. The runtime rejects with a SyntaxError of its failure message.
//
pub const module_flag_failed_syntax: u64 = 1 << 3;

//
// The ModuleInfo flag of a module that loaded but could not be linked, because a name it or a
// module it imports statically imports or re-exports does not resolve. The runtime rejects with
// a SyntaxError of its failure message.
//
pub const module_flag_failed_link: u64 = 1 << 4;

//
// The ModuleInfo flag of a module the compiler compiled from a CommonJS file. node runs such a
// module with its CommonJS loader, so the runtime gives it no ES module loader job when it is the
// entry module or a `require` reaches it.
//
pub const module_flag_commonjs: u64 = 1 << 5;

//
// The ModuleInfo flag of a module that could not be loaded because it, or a module it imports
// statically, imports a module with import attributes node refuses. The runtime rejects with
// node's error for them, which it makes from its failure message.
//
pub const module_flag_failed_attributes: u64 = 1 << 6;

//
// The ModuleInfo flag of a module with static imports whose attributes node refuses unless its
// loader has the module they name. Its failure message starts with these conditions.
//
pub const module_flag_conditions: u64 = 1 << 7;

//
// The ModuleInfo flag of a module that failed for the syntax error of a module it imports.
//
pub const module_flag_failed_import: u64 = 1 << 8;

//
// Why a module that only `import()` or `require` reaches cannot run, which decides the error the
// runtime gives for it.
//
pub const FailureKind = enum {
    //
    // A file it imports statically, or the module itself, does not exist or cannot be read.
    //
    resolution,

    //
    // It, or a module it imports statically, breaks the grammar.
    //
    syntax,

    //
    // A name it or a module it imports statically imports or re-exports does not resolve.
    //
    link,

    //
    // It, or a module it imports statically, imports a module with import attributes node refuses.
    //
    attributes,
};

//
// A module that only `import()` or `require` reaches and that cannot run. It takes a module index
// after the modules that run, and gets a ModuleInfo record with no code, its failure flag and the
// message the runtime gives, so the `import()` that names it rejects as node's does, instead of
// the program failing to compile.
//
pub const LinkFailure = struct {
    //
    // The module's path, which its ModuleInfo record holds, so the runtime finds it by path too.
    //
    path: []const u8,

    //
    // Why it cannot run.
    //
    kind: FailureKind,

    //
    // Whether the failure is that of a module it imports, whose own import, text or attributes are at
    // fault.
    //
    is_import: bool = false,

    //
    // The message of the error the runtime gives: the compile error, after the path, line and
    // column of the place it is in. For refused import attributes, the strings the runtime makes
    // node's error from, as program-info.zig's FailedAttributes reads them. For an import that names
    // nothing, what module-resolution.zig's throw_failed_resolution reads.
    //
    message: []const u8,

    //
    // The load order indexes of the modules of the program that node's loader has loaded by the
    // time the module fails, whose jobs stay in its cache.
    //
    loaded_modules: []const u32 = &.{},

    //
    // What tells this instance of the module from the others of its file, as program-info.zig's
    // ModuleInfo describes it, or null for the one without any.
    //
    instance: ?[]const u8 = null,

    //
    // The conditions of the static imports on the way to the failure, as program-info.zig's
    // LoadConditions reads them, or "" for none.
    //
    conditions: []const u8 = "",
};

//
// Returns the ModuleInfo flag of a module that failed for `kind`.
//
pub fn failure_flag(kind: FailureKind) u64 {
    return switch (kind) {
        .resolution => module_flag_failed_resolution,
        .syntax => module_flag_failed_syntax,
        .link => module_flag_failed_link,
        .attributes => module_flag_failed_attributes,
    };
}

//
// Returns the ModuleInfo flags of the module at `path`: module_flag_async when it has top-level
// await, module_flag_commonjs when it was compiled from a CommonJS file, module_flag_globals when
// it is one that defines globals.
//
pub fn module_flags(has_top_level_await: bool, is_commonjs: bool, path: []const u8) u64 {
    var flags: u64 = 0;
    if (has_top_level_await) {
        flags |= module_flag_async;
    }
    if (is_commonjs) {
        flags |= module_flag_commonjs;
    }
    if (node_modules.defines_globals(path)) {
        flags |= module_flag_globals;
    }
    return flags;
}

//
// How the startup stub and each module's code and data are aligned.
//
pub const block_alignment: u64 = 16;

//
// The size limit of an x86_64 executable: every call and every reference is a 32-bit signed
// displacement, so the whole image must fit in an i32.
//
pub const x86_64_size_limit: u64 = std.math.maxInt(i32);

//
// The message of a program past x86_64_size_limit.
//
pub const x86_64_size_message = std.fmt.comptimePrint(
    "The executable would grow past its limit of {d} bytes here, because its calls and jumps " ++
        "are 32-bit.",
    .{x86_64_size_limit},
);

//
// The size limit of the code of an aarch64 executable: `bl` reaches 128 MiB either way, so the
// code from the startup stub to the end of the runtime's code must fit in 128 MiB. The read-only
// data comes before the stub, outside that span.
//
pub const aarch64_code_size_limit: u64 = (1 << 27) - 1;

//
// The message of a program past aarch64_code_size_limit.
//
pub const aarch64_code_size_message = std.fmt.comptimePrint(
    "The executable would grow past its limit of {d} bytes here, because its calls and jumps " ++
        "reach 128 MiB.",
    .{aarch64_code_size_limit},
);

//
// The size limit of a whole aarch64 executable: `adrp` reaches 4 GiB either way.
//
pub const aarch64_size_limit: u64 = std.math.maxInt(u32);

//
// The message of a program past aarch64_size_limit.
//
pub const aarch64_size_message = std.fmt.comptimePrint(
    "The executable would grow past its limit of {d} bytes here, because its addresses reach " ++
        "4 GiB.",
    .{aarch64_size_limit},
);

//
// The message when the runtime image has no jsn_runtime_start.
//
pub const missing_start_message = "The runtime has no function named " ++ runtime_start_symbol ++
    ", so the program cannot start.";

//
// What a reference in a module's code points at.
//
pub const CodeTargetKind = enum(u2) {
    //
    // A module-local function, by its id.
    //
    function,

    //
    // A module-local data blob, by its id.
    //
    data,

    //
    // A module-local global id.
    //
    global,

    //
    // A runtime function: its address in the runtime image, counted from the image's base, or,
    // when the image is a runtime package, the index of its symbol in the package.
    //
    runtime,
};

//
// The largest id or runtime image address a CodeRelocation holds: 28 bits, so a relocation takes
// 8 bytes. A module's code holds a few relocations per statement and every module's code stays
// in memory until the executable is written, so their size bounds the compiler's peak memory.
//
pub const code_target_max: u32 = (1 << 28) - 1;

//
// One place in a module's code the linker patches, packed into 8 bytes.
//
pub const CodeRelocation = packed struct(u64) {
    //
    // The byte offset of the field or instruction in the module's code.
    //
    offset: u32,

    //
    // The module-local id, or the runtime image address, that target_kind says it is.
    //
    target: u28,

    //
    // What `target` is.
    //
    target_kind: CodeTargetKind,

    //
    // How to patch it: a machine_code.RelocationKind.
    //
    kind: u2,
};

comptime {
    assert(@typeInfo(RelocationKind).@"enum".fields.len <= 4);
}

//
// What a 64-bit address in a module's writable data points at.
//
pub const DataTarget = union(enum) {
    //
    // A module-local function.
    //
    function: ir.FunctionId,

    //
    // A module-local data blob.
    //
    data: ir.DataId,
};

//
// One 64-bit slot in a module's writable data that holds an address.
//
pub const DataRelocation = struct {
    //
    // The byte offset of the slot in the module's writable data.
    //
    offset: u32,

    //
    // What it points at.
    //
    target: DataTarget,
};

//
// Where a data blob went: the module's read-only data or its writable data. A blob that holds an
// address is writable, so the runtime can slide it on macOS.
//
pub const BlobPlace = struct {
    //
    // Whether the blob is in the writable data.
    //
    is_writable: bool,

    //
    // Its offset there.
    //
    offset: u32,
};

//
// Everything compile_module_code makes of one module. free_module_code frees it.
//
pub const ModuleCode = struct {
    //
    // The lowered module, whose functions and data blobs are freed, since `code` and the data
    // buffers hold all of them.
    //
    lowered: LoweredModule,

    //
    // The machine code of every function, one after another.
    //
    code: []u8,

    //
    // The offset of each function in `code`, by module-local id.
    //
    function_offsets: []u32,

    //
    // The size of each function's frame, by module-local id, for the table of functions that
    // call sites read (docs/call-sites.md).
    //
    frame_sizes: []u32,

    //
    // The source positions the functions' code marks, with offsets in `code`, in order.
    //
    positions: []machine_code.CodePosition,

    //
    // The read-only data blob of each function's FunctionInfo record, by module-local id, or
    // no_function_info, kept here because the lowered functions are freed once their code is
    // made.
    //
    function_infos: []u32,

    //
    // The places in `code` the linker patches.
    //
    code_relocations: []CodeRelocation,

    //
    // The blobs that hold no address.
    //
    rodata: []u8,

    //
    // The blobs that hold an address.
    //
    data: []u8,

    //
    // Where each blob went, by module-local id.
    //
    blob_places: []BlobPlace,

    //
    // The slots in `data` that hold an address.
    //
    data_relocations: []DataRelocation,
};

//
// The errors of compile_module_code beyond running out of memory.
//
pub const CodeError = error{
    //
    // The module's code calls a function the runtime image does not export.
    //
    MissingRuntimeSymbol,
};

//
// Makes `module_code` from `lowered`, for `processor`, on a load worker. It takes `lowered` over
// on success, freeing its IR and its data blobs. When the code calls a function
// `runtime` does not export, it sets `missing_symbol` to the name, which borrows the IR, and
// returns error.MissingRuntimeSymbol, leaving `lowered` with the caller.
//
pub fn compile_module_code(
    gpa: Allocator,
    processor: Processor,
    runtime: *const RuntimeImage,
    lowered: *LoweredModule,
    module_code: *ModuleCode,
    missing_symbol: *[]const u8,
) (Allocator.Error || CodeError)!void {
    assert(runtime.processor == processor);
    assert(lowered.functions.len > 0);

    module_code.* = .{
        .lowered = undefined,
        .code = &.{},
        .function_offsets = &.{},
        .frame_sizes = &.{},
        .positions = &.{},
        .function_infos = &.{},
        .code_relocations = &.{},
        .rodata = &.{},
        .data = &.{},
        .blob_places = &.{},
        .data_relocations = &.{},
    };
    errdefer __compile_module_code_free_buffers(gpa, module_code);

    switch (processor) {
        .x86_64 => {
            try __compile_module_code_functions(
                x86_64_backend,
                gpa,
                runtime,
                lowered,
                module_code,
                missing_symbol,
            );
        },
        .aarch64 => {
            try __compile_module_code_functions(
                aarch64_backend,
                gpa,
                runtime,
                lowered,
                module_code,
                missing_symbol,
            );
        },
    }
    try __compile_module_code_blobs(gpa, lowered, module_code);
    lower_module.free_lowered_functions(gpa, lowered);
    for (lowered.data_blobs) |blob| {
        gpa.free(blob.bytes);
        gpa.free(blob.function_references);
        gpa.free(blob.data_references);
    }
    gpa.free(lowered.data_blobs);
    lowered.data_blobs = &.{};
    module_code.lowered = lowered.*;
    lowered.* = undefined;
}

//
// Frees what compile_module_code made, the lowered module included.
//
pub fn free_module_code(gpa: Allocator, module_code: *ModuleCode) void {
    assert(module_code.function_offsets.len == module_code.lowered.functions.len or
        module_code.lowered.functions.len == 0);

    lower_module.free_lowered_module(gpa, &module_code.lowered);
    __compile_module_code_free_buffers(gpa, module_code);
    module_code.* = undefined;
}

//
// Frees the buffers of `module_code`, but not its lowered module.
//
pub fn __compile_module_code_free_buffers(gpa: Allocator, module_code: *ModuleCode) void {
    assert(module_code.blob_places.len <= std.math.maxInt(u32));

    gpa.free(module_code.code);
    gpa.free(module_code.function_offsets);
    gpa.free(module_code.frame_sizes);
    gpa.free(module_code.positions);
    gpa.free(module_code.function_infos);
    gpa.free(module_code.code_relocations);
    gpa.free(module_code.rodata);
    gpa.free(module_code.data);
    gpa.free(module_code.blob_places);
    gpa.free(module_code.data_relocations);
}

//
// Runs `backend` on each function of `lowered`, one after another in one buffer, and records
// each function's offset and every relocation, with each runtime symbol found in `runtime`.
//
pub fn __compile_module_code_functions(
    comptime backend: type,
    gpa: Allocator,
    runtime: *const RuntimeImage,
    lowered: *const LoweredModule,
    module_code: *ModuleCode,
    missing_symbol: *[]const u8,
) (Allocator.Error || CodeError)!void {
    assert(module_code.code.len == 0);

    var buffers: backend.CodeBuffers = .{};
    defer backend.free_code_buffers(gpa, &buffers);

    const function_offsets = try gpa.alloc(u32, lowered.functions.len);
    module_code.function_offsets = function_offsets;
    const frame_sizes = try gpa.alloc(u32, lowered.functions.len);
    module_code.frame_sizes = frame_sizes;
    const function_infos = try gpa.alloc(u32, lowered.functions.len);
    module_code.function_infos = function_infos;
    for (lowered.functions, 0..) |*lowered_function, index| {
        assert(lowered_function.function.id == index);
        if (backend == x86_64_backend) {
            //
            // `int3` pads each x86_64 function to 16 bytes, where the processor fetches it best.
            //
            const padding = std.mem.alignForward(usize, buffers.code.items.len, 16) -
                buffers.code.items.len;
            try buffers.code.appendNTimes(gpa, 0xCC, padding);
        }
        function_offsets[index] = @intCast(buffers.code.items.len);
        frame_sizes[index] = backend.frame_size(lowered_function.function.slot_count);
        function_infos[index] = lowered_function.function.info orelse no_function_info;
        try backend.append_function(gpa, &buffers, &lowered_function.function);
    }
    module_code.positions = try buffers.positions.toOwnedSlice(gpa);
    assert(buffers.code.items.len < std.math.maxInt(u32));

    const relocations = try gpa.alloc(CodeRelocation, buffers.relocations.items.len);
    module_code.code_relocations = relocations;
    for (buffers.relocations.items, relocations) |relocation, *converted| {
        var target_kind: CodeTargetKind = undefined;
        var target: u64 = 0;
        switch (relocation.target) {
            .function => |id| {
                target_kind = .function;
                target = id;
            },
            .data => |id| {
                target_kind = .data;
                target = id;
            },
            .global => |id| {
                target_kind = .global;
                target = id;
            },
            .runtime_symbol => |name| {
                target_kind = .runtime;
                if (runtime.pack) |pack| {
                    // Against a runtime package, the target is the symbol's index, which
                    // link_program turns into an address once it has shaken the package.
                    target = runtime_pack.find_symbol(pack, name) orelse {
                        missing_symbol.* = name;
                        return error.MissingRuntimeSymbol;
                    };
                } else {
                    target = runtime_image.find_symbol(runtime, name) orelse {
                        missing_symbol.* = name;
                        return error.MissingRuntimeSymbol;
                    };
                }
            },
        }
        assert(target <= code_target_max);
        converted.* = .{
            .offset = relocation.offset,
            .target = @intCast(target),
            .target_kind = target_kind,
            .kind = @intFromEnum(relocation.kind),
        };
    }
    module_code.code = try buffers.code.toOwnedSlice(gpa);
}

//
// Copies each data blob of `lowered` into the module's read-only or writable data, aligned as
// the blob asks, and records where each went and each address slot in the writable data.
//
pub fn __compile_module_code_blobs(
    gpa: Allocator,
    lowered: *const LoweredModule,
    module_code: *ModuleCode,
) Allocator.Error!void {
    assert(module_code.rodata.len == 0);

    const places = try gpa.alloc(BlobPlace, lowered.data_blobs.len);
    module_code.blob_places = places;
    var rodata_size: u64 = 0;
    var data_size: u64 = 0;
    var relocation_count: usize = 0;
    for (lowered.data_blobs, places, 0..) |blob, *place, index| {
        assert(blob.id == index);
        assert(std.math.isPowerOfTwo(blob.alignment) and blob.alignment <= block_alignment);
        const reference_count = blob.function_references.len + blob.data_references.len;
        if (reference_count > 0) {
            data_size = std.mem.alignForward(u64, data_size, blob.alignment);
            place.* = .{
                .is_writable = true,
                .offset = @intCast(data_size),
            };
            data_size += blob.bytes.len;
            relocation_count += reference_count;
        } else {
            rodata_size = std.mem.alignForward(u64, rodata_size, blob.alignment);
            place.* = .{
                .is_writable = false,
                .offset = @intCast(rodata_size),
            };
            rodata_size += blob.bytes.len;
        }
    }
    module_code.rodata = try gpa.alloc(u8, rodata_size);
    @memset(module_code.rodata, 0);
    module_code.data = try gpa.alloc(u8, data_size);
    @memset(module_code.data, 0);
    const relocations = try gpa.alloc(DataRelocation, relocation_count);
    module_code.data_relocations = relocations;
    var relocation_index: usize = 0;
    for (lowered.data_blobs, places) |blob, place| {
        var buffer = module_code.rodata;
        if (place.is_writable) {
            buffer = module_code.data;
        }
        @memcpy(buffer[place.offset..][0..blob.bytes.len], blob.bytes);
        for (blob.function_references) |reference| {
            assert(reference.offset % 8 == 0 and reference.offset + 8 <= blob.bytes.len);
            relocations[relocation_index] = .{
                .offset = place.offset + reference.offset,
                .target = .{ .function = reference.function },
            };
            relocation_index += 1;
        }
        for (blob.data_references) |reference| {
            assert(reference.offset % 8 == 0 and reference.offset + 8 <= blob.bytes.len);
            relocations[relocation_index] = .{
                .offset = place.offset + reference.offset,
                .target = .{ .data = reference.data },
            };
            relocation_index += 1;
        }
    }
    assert(relocation_index == relocation_count);
}

//
// One module as link_program reads it, in load order with the entry module first.
//
pub const LinkModule = struct {
    //
    // The module's path, for ProgramInfo and for errors.
    //
    path: []const u8,

    //
    // What compile_module_code made of it. link_program patches its buffers in place, and the
    // executable borrows them.
    //
    module_code: *const ModuleCode,

    //
    // The index in load order of the module each of its requests names.
    //
    request_modules: []const u32,

    //
    // What tells this instance of the module from the others of its file, as program-info.zig's
    // ModuleInfo describes it, or null for the one without any.
    //
    instance: ?[]const u8 = null,

    //
    // The conditions of the module's static imports, as program-info.zig's LoadConditions reads
    // them, or "" for none.
    //
    conditions: []const u8 = "",
};

//
// What link_program links for.
//
pub const LinkOptions = struct {
    //
    // The platform the executable runs on.
    //
    target: Target,

    //
    // The runtime image for the target's processor.
    //
    runtime: *const RuntimeImage,

    //
    // Runs the tasks that hash the code signature on macOS.
    //
    io: std.Io,

    //
    // The clock to mark the resolve, layout and generate stages done on, when the caller times
    // the compile with --timings.
    //
    stage_clock: ?*StageClock = null,

    //
    // Where to write the listing of the runtime parts the executable holds and why each is there,
    // for `jsn --runtime-parts`, or null for none (runtime-report.zig).
    //
    runtime_parts: ?*std.Io.Writer = null,

    //
    // The modules only `import()` or `require` reaches that cannot run, which take the module
    // indexes after `modules`, in this order.
    //
    failures: []const LinkFailure = &.{},
};

//
// Where everything goes, as distances from the base address, which are also file offsets in the
// text, runtime and data segments.
//
pub const Layout = struct {
    //
    // The operating system the executable runs on.
    //
    operating_system: OperatingSystem,

    //
    // The processor the executable runs on.
    //
    processor: Processor,

    //
    // The base address the executable loads at.
    //
    base: u64,

    //
    // The page size the segments start on.
    //
    page_size: u64,

    //
    // The size of the format's headers at the start of the file.
    //
    headers_size: u64,

    //
    // How many of the text, runtime and data segments there are: two when the runtime image has
    // no writable segment.
    //
    segment_count: u32,

    //
    // The startup stub.
    //
    stub_offset: u64,

    //
    // The start of each module's code.
    //
    code_offsets: []u64,

    //
    // The linker's read-only data.
    //
    rodata_offset: u64,

    //
    // The start of each module's read-only data.
    //
    module_rodata_offsets: []u64,

    //
    // The end of the last module's code, the last of what the linker generates before the
    // runtime image.
    //
    generated_end: u64,

    //
    // Where the runtime image starts.
    //
    runtime_offset: u64,

    //
    // The end of the runtime image's last segment that is not writable.
    //
    runtime_code_end: u64,

    //
    // The end of the text segment, on a page.
    //
    text_end: u64,

    //
    // The start of the runtime's writable segment, on a page.
    //
    runtime_data_offset: u64,

    //
    // The end of the runtime's writable segment's file bytes.
    //
    runtime_data_file_end: u64,

    //
    // The start of the data segment, on a page after the runtime image.
    //
    data_offset: u64,

    //
    // The size of the linker's writable data at the start of the data segment.
    //
    linker_data_size: u64,

    //
    // The import table the stub passes, from the start of the linker's data.
    //
    imports_table_offset: u64,

    //
    // The ProgramInfo record, from the start of the linker's data.
    //
    program_info_offset: u64,

    //
    // The relocation table, from the start of the linker's data.
    //
    relocation_table_offset: u64,

    //
    // How many relocations the table lists: none but on macOS.
    //
    relocation_count: u64,

    //
    // The start of each module's writable data.
    //
    module_data_offsets: []u64,

    //
    // The end of the data segment's file bytes.
    //
    data_file_end: u64,

    //
    // The program's global cells.
    //
    globals_offset: u64,

    //
    // The end of the global cells, the end of the image in memory.
    //
    image_end: u64,

    //
    // How many modules that cannot run follow the modules in the ModuleInfo records, from
    // LinkOptions.failures.
    //
    failure_count: u64 = 0,

    //
    // How many of them have a `type` import attribute, whose address is a relocation.
    //
    failure_type_count: u64 = 0,

    //
    // How many modules that run have conditions, whose failure message's address is a relocation.
    //
    condition_count: u64 = 0,
};

//
// Links `modules` into `executable` for `options.target`, which the caller frees with
// executable_module.free_executable. The executable borrows the module buffers, which
// link_program patches, and the runtime image's bytes. On an import that does not resolve or a
// program past the size limit, it points `module_diagnostic` at the error and returns
// error.InvalidProgram.
//
pub fn link_program(
    gpa: Allocator,
    modules: []const LinkModule,
    given_options: LinkOptions,
    executable: *Executable,
    module_diagnostic: *ModuleDiagnostic,
) (Allocator.Error || diagnostic_module.ProgramError)!void {
    assert(modules.len >= 1);
    assert(given_options.runtime.processor == target_module.target_processor(given_options.target));

    // A runtime package is shaken to the nodes this program reaches before anything is placed.
    var options = given_options;
    var shaken: RuntimeImage = undefined;
    const is_shaken = runtime_image.is_unshaken_pack(given_options.runtime);
    if (is_shaken) {
        try shake_for_program(gpa, modules, given_options, &shaken);
        options.runtime = &shaken;
    }
    defer if (is_shaken) runtime_shake.free_shaken_image(gpa, &shaken);

    const inputs = try gpa.alloc(module_linker.ModuleInput, modules.len);
    defer gpa.free(inputs);
    for (modules, inputs) |module, *input| {
        input.* = .{
            .lowered = &module.module_code.lowered,
            .request_modules = module.request_modules,
        };
    }
    var link: ModuleLink = undefined;
    try module_linker.link_modules(gpa, inputs, &link, module_diagnostic);
    defer module_linker.free_module_link(gpa, &link);
    stage_clock_module.mark_stage_done(options.stage_clock, .resolve);

    const runtime_start = runtime_image.find_symbol(options.runtime, runtime_start_symbol) orelse {
        module_diagnostic.* = .{
            .module_index = 0,
            .diagnostic = .{
                .location = .{
                    .line = 1,
                    .column = 1,
                },
                .message = missing_start_message,
            },
        };
        return error.InvalidProgram;
    };

    var layout: Layout = undefined;
    try plan_layout(gpa, modules, &link, options, &layout);
    defer free_layout(gpa, &layout);
    try check_size_limits(modules, &link, &layout, module_diagnostic);
    stage_clock_module.mark_stage_done(options.stage_clock, .layout);

    executable.* = .{};
    errdefer executable_module.free_executable(gpa, executable);
    var writer: LinkWriter = .{
        .gpa = gpa,
        .modules = modules,
        .link = &link,
        .options = options,
        .layout = &layout,
        .executable = executable,
        .runtime_start = runtime_start,
    };
    try write_program(&writer);
    stage_clock_module.mark_stage_done(options.stage_clock, .generate);
}

//
// Shakes the runtime package `pack` for `modules` into `image`: it keeps the nodes reached from
// jsn_runtime_start and from each runtime function the modules' code calls, whose relocations
// hold the index of its symbol in the package (docs/tree-shaking.md).
//
pub fn shake_for_program(
    gpa: Allocator,
    modules: []const LinkModule,
    options: LinkOptions,
    image: *RuntimeImage,
) (Allocator.Error || diagnostic_module.ProgramError)!void {
    const pack = options.runtime.pack.?;
    // The module whose code first calls each runtime symbol, or none_module for a symbol no
    // module calls: the index past the last module stands for the startup code.
    const none_module: u32 = std.math.maxInt(u32);
    const caller = try gpa.alloc(u32, pack.symbols.len);
    defer gpa.free(caller);
    @memset(caller, none_module);
    // The offset in the caller's code of that first call, for the listing's file and line.
    const call_offset = try gpa.alloc(u32, pack.symbols.len);
    defer gpa.free(call_offset);
    @memset(call_offset, 0);
    const startup_module: u32 = @intCast(modules.len);
    if (runtime_pack.find_symbol(pack, runtime_start_symbol)) |start| {
        caller[start] = startup_module;
    }
    for (modules, 0..) |module, module_index| {
        for (module.module_code.code_relocations) |relocation| {
            if (relocation.target_kind != .runtime) continue;
            if (caller[relocation.target] == none_module) {
                caller[relocation.target] = @intCast(module_index);
                call_offset[relocation.target] = relocation.offset;
            }
        }
    }
    var roots: std.ArrayList(u32) = .empty;
    defer roots.deinit(gpa);
    var report_roots: std.ArrayList(runtime_report.Root) = .empty;
    defer report_roots.deinit(gpa);
    for (caller, 0..) |module_index, symbol| {
        if (module_index == none_module) continue;
        const node = pack.symbols[symbol].node;
        try roots.append(gpa, node);
        var line: u32 = 0;
        var column: u32 = 0;
        if (module_index != startup_module) {
            if (position_at(modules[module_index].module_code.positions, call_offset[symbol])) |position| {
                line = position.line;
                column = position.column;
            }
        }
        try report_roots.append(gpa, .{
            .node = node,
            .symbol = runtime_pack.name_at(pack, pack.symbols[symbol].name),
            .module_path = if (module_index == startup_module) null else modules[module_index].path,
            .line = line,
            .column = column,
        });
    }
    // The built-in areas that make the globals each module names, or every area for a module
    // that can reach the global object other than by a global's name.
    var name_buffer: [256]u8 = undefined;
    for (modules) |module| {
        const lowered = &module.module_code.lowered;
        if (lowered.uses_global_object) {
            try root_runtime_symbol(gpa, pack, all_areas_symbol, module.path, &roots, &report_roots);
        }
        for (lowered.global_names) |name| {
            if (is_global_object_name(name)) {
                try root_runtime_symbol(gpa, pack, all_areas_symbol, module.path, &roots, &report_roots);
                continue;
            }
            if (global_symbol_prefix.len + name.len > name_buffer.len) continue;
            const symbol_name = std.fmt.bufPrint(&name_buffer, "{s}{s}", .{ global_symbol_prefix, name }) catch unreachable;
            try root_runtime_symbol(gpa, pack, symbol_name, module.path, &roots, &report_roots);
        }
    }
    // The prototypes of the primitives and the console's %j, which only a program whose every
    // module is plain console output (LoweredModule.plain_console_output) can do without, since
    // such a program looks no property up on a primitive and gives the console no format string.
    for (modules) |module| {
        if (module.module_code.lowered.plain_console_output or is_plain_native_module(module.path)) continue;
        try root_runtime_symbol(gpa, pack, program_lookups_symbol, module.path, &roots, &report_roots);
        break;
    }
    for (options.failures) |failure| {
        if (failure.kind != .resolution) continue;
        try root_runtime_symbol(gpa, pack, module_resolution_symbol, failure.path, &roots, &report_roots);
        break;
    }
    for (modules) |module| {
        if (!module.module_code.lowered.resolves_names) continue;
        try root_runtime_symbol(gpa, pack, module_resolution_symbol, module.path, &roots, &report_roots);
        break;
    }
    // The property names each module's string constants hold, which keep the built-in methods of
    // those names, or every name for a module that names properties by keys worked out as it
    // runs or names a method that looks up keys it is given.
    var names: runtime_shake.ProgramNames = .{};
    var name_list: std.ArrayList([]const u8) = .empty;
    defer name_list.deinit(gpa);
    for (modules) |module| {
        const lowered = &module.module_code.lowered;
        if (lowered.uses_computed_keys) names.all = true;
        for (lowered.global_names) |name| {
            if (is_wildcard_member_name(name)) names.all = true;
        }
        for (lowered.string_names) |name| {
            if (is_wildcard_member_name(name)) names.all = true;
            try name_list.append(gpa, name);
        }
        try append_module_function_names(gpa, lowered, &name_list);
    }
    names.names = name_list.items;
    var prefix_list: std.ArrayList([]const u8) = .empty;
    defer prefix_list.deinit(gpa);
    var holder_list: std.ArrayList([]const u8) = .empty;
    defer holder_list.deinit(gpa);
    try gather_key_narrowings(gpa, modules, &names, &prefix_list, &holder_list);
    const parents: ?[]u32 = if (options.runtime_parts != null) try gpa.alloc(u32, pack.node_size.len) else null;
    defer if (parents) |list| gpa.free(list);
    runtime_shake.shake_runtime_with_names(gpa, pack, roots.items, names, target_page_size(options.target), image, parents) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidRuntimePack => return error.InvalidProgram,
    };
    if (options.runtime_parts) |writer| {
        runtime_report.write_runtime_report(
            gpa,
            image,
            parents.?,
            report_roots.items,
            target_module.target_name(options.target),
            writer,
        ) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            // The listing goes to standard output, where a failed write leaves only the listing
            // short; the executable is still written.
            error.WriteFailed => {},
        };
    }
}

//
// Adds to `names` what the keys the modules work out as they run, narrowed by the compiler, can
// name (docs/tree-shaking.md, "Wildcard references"): the fixed starts of keys, as "get" in
// `value["get" + part]`, into `prefixes`, and the holders whose every member a module's own
// objects can reach, as Object.prototype's for `key in table`, into `holders`, both of which
// `names` borrows. When a narrowing holds only while the program leaves a built-in as it is
// (narrowings_need_all_members), every member is kept instead.
//
pub fn gather_key_narrowings(
    gpa: Allocator,
    modules: []const LinkModule,
    names: *runtime_shake.ProgramNames,
    prefixes: *std.ArrayList([]const u8),
    holders: *std.ArrayList([]const u8),
) Allocator.Error!void {
    for (modules) |module| {
        const lowered = &module.module_code.lowered;
        try prefixes.appendSlice(gpa, lowered.key_prefixes);
        if (lowered.prototype_members.object) try holders.append(gpa, "object_prototype");
        if (lowered.prototype_members.array) try holders.append(gpa, "array_prototype");
    }
    if (narrowings_need_all_members(modules)) names.all = true;
    names.prefixes = prefixes.items;
    names.holders = holders.items;
}

//
// Whether a narrowing the compiler made of the modules' keys can name a method that looks up,
// defines or lists keys it is given (wildcard_member_names), or holds only while the program
// leaves a built-in as it is, and the program can change it, so every member must be kept. A key a
// module takes from the iteration of an array literal of strings, as in
// `for (const name of ["log", "warn"])`, holds one of those strings only while
// %ArrayIteratorPrototype%.next is the built-in one, and `key in list` on an array of the
// program's own reaches only Array.prototype's and Object.prototype's members only while
// Array.prototype's prototype is Object.prototype. A program can change either only by naming
// `next`, `setPrototypeOf` or `__proto__` (names_property), or in ways that keep every member
// anyway: by a key the compiler cannot narrow, or a method that defines keys it is given.
//
pub fn narrowings_need_all_members(modules: []const LinkModule) bool {
    var keys_from_iteration = false;
    var keys_on_arrays = false;
    for (modules) |module| {
        const lowered = &module.module_code.lowered;
        if (lowered.keys_from_array_iteration) keys_from_iteration = true;
        if (lowered.prototype_members.array) keys_on_arrays = true;
    }
    // A key with a fixed start that begins the name of a method that looks up, defines or lists
    // keys it is given can name that method, as the name itself would.
    for (wildcard_member_names) |name| {
        if (names_property(modules, name)) return true;
    }
    if (keys_from_iteration and names_property(modules, "next")) return true;
    if (keys_on_arrays and (names_property(modules, "setPrototypeOf") or names_property(modules, "__proto__"))) return true;
    return false;
}

//
// Whether a module can name the property `name` by a key the compiler narrowed: one of its
// string constants, or a key with a fixed start that begins `name`.
//
pub fn names_property(modules: []const LinkModule, name: []const u8) bool {
    for (modules) |module| {
        const lowered = &module.module_code.lowered;
        for (lowered.string_names) |text| {
            if (std.mem.eql(u8, text, name)) return true;
        }
        for (lowered.key_prefixes) |prefix| {
            if (std.mem.startsWith(u8, name, prefix)) return true;
        }
    }
    return false;
}

//
// Adds to `names` the names through which `lowered`'s code reaches a Node.js module's functions
// other than by its string constants, which keep the functions of those names
// (define.kept_code, docs/tree-shaking.md): each global it names, as `CompressionStream`, whose
// value a Node.js module may make, each name it imports, each name it exports from another
// module, as `export { existsSync as exists } from "node:fs"` does, and
// listed_functions_name when it names `values` or `entries`, through which Object.values and
// Object.entries hand it a module's functions without naming any.
//
pub fn append_module_function_names(
    gpa: Allocator,
    lowered: *const lower_module.LoweredModule,
    names: *std.ArrayList([]const u8),
) Allocator.Error!void {
    for (lowered.global_names) |name| try names.append(gpa, name);
    for (lowered.import_bindings) |binding| {
        if (binding.import_name) |name| try names.append(gpa, name);
    }
    for (lowered.indirect_exports) |entry| {
        if (entry.import_name) |name| try names.append(gpa, name);
    }
    for (lowered.string_names) |name| {
        if (is_listing_values_name(name)) {
            try names.append(gpa, listed_functions_name);
            break;
        }
    }
}

//
// The name under which every Node.js module function kept by name is also kept, for a program
// that can call a module's functions without naming them: the runtime's
// define.listed_functions_name, which holds the same text.
//
pub const listed_functions_name = "jsn-listed-functions";

//
// Whether `name` is the name of a method that hands out an object's values, Object.values or
// Object.entries, through which a program can call a module's functions without naming them.
// Array.prototype.values and Map.prototype.entries share these names, so a program that names
// them keeps every module function too, which costs only size.
//
pub fn is_listing_values_name(name: []const u8) bool {
    return std.mem.eql(u8, name, "values") or std.mem.eql(u8, name, "entries");
}

//
// The page size of `target`'s executable format, which the shaken runtime's segments are laid
// out on: 64 KiB for ELF on aarch64, whose kernels may use pages that large, 16 KiB for Mach-O
// on aarch64 and 4 KiB elsewhere. The runtime package's own page size is the largest of these
// for its processor.
//
pub fn target_page_size(target: Target) u64 {
    const processor = target_module.target_processor(target);
    return switch (target_module.target_operating_system(target)) {
        .linux => elf_header.page_size(processor),
        .macos => macho_file.page_size(processor),
        .windows => pe_file.page_size,
    };
}

//
// The runtime symbol that refers to every built-in area, which a program that can reach the
// global object other than by a global's name keeps (src/runtime/builtins/registry.zig).
//
pub const all_areas_symbol = runtime_report.all_areas_symbol;

//
// The prefix of the runtime symbols that name the built-in area making each global's value,
// jsn_global_ and the global's name (src/runtime/builtins/registry.zig).
//
pub const global_symbol_prefix = runtime_report.global_symbol_prefix;

//
// Whether the global `name` holds the global object itself, through which code can read any
// global, so a program that names it keeps every built-in area.
//
pub fn is_global_object_name(name: []const u8) bool {
    return std.mem.eql(u8, name, "globalThis") or std.mem.eql(u8, name, "global");
}

//
// The names of the built-in methods that look up, define or list keys they are given, which can
// name any built-in method: a program that names one keeps every method. Reflect's, whose names
// such as get are common, keep every method through the Reflect area instead
// (src/runtime/builtins/proxy-reflect.zig). Runtime code that calls one passes keys it names.
//
pub const wildcard_member_names = [_][]const u8{
    "__defineGetter__",
    "__defineSetter__",
    "__lookupGetter__",
    "__lookupSetter__",
    "assign",
    "defineProperties",
    "defineProperty",
    "getOwnPropertyDescriptor",
    "getOwnPropertyDescriptors",
    "getOwnPropertyNames",
    "getOwnPropertySymbols",
    "hasOwn",
    "hasOwnProperty",
    "propertyIsEnumerable",
    // Reflect's methods look up, define and list keys they are given.
    "Reflect",
    // util.inspect and console.dir list every own key, enumerable or not, with this option.
    "showHidden",
};

//
// Whether `name` is one of wildcard_member_names.
//
pub fn is_wildcard_member_name(name: []const u8) bool {
    for (wildcard_member_names) |wildcard| {
        if (std.mem.eql(u8, wildcard, name)) return true;
    }
    return false;
}

//
// Adds the node of the runtime symbol `symbol_name`, if the package has it, to `roots`, with the
// module at `module_path` as the reason in `report_roots`. A global no built-in area makes, such
// as one the program defines itself, has no symbol.
//
fn root_runtime_symbol(
    gpa: Allocator,
    pack: *const runtime_pack.RuntimePack,
    symbol_name: []const u8,
    module_path: []const u8,
    roots: *std.ArrayList(u32),
    report_roots: *std.ArrayList(runtime_report.Root),
) Allocator.Error!void {
    const symbol = runtime_pack.find_symbol(pack, symbol_name) orelse return;
    const node = pack.symbols[symbol].node;
    try roots.append(gpa, node);
    try report_roots.append(gpa, .{
        .node = node,
        .symbol = runtime_pack.name_at(pack, pack.symbols[symbol].name),
        .module_path = module_path,
    });
}

//
// Returns the source position of the code at `offset` in a module's code: the last of
// `positions`, which are in order of offset, that starts at or before it, or null when none does.
//
pub fn position_at(positions: []const machine_code.CodePosition, offset: u32) ?machine_code.CodePosition {
    var low: usize = 0;
    var high: usize = positions.len;
    while (low < high) {
        const middle = low + (high - low) / 2;
        if (positions[middle].offset <= offset) {
            low = middle + 1;
        } else {
            high = middle;
        }
    }
    if (low == 0) return null;
    return positions[low - 1];
}

//
// Returns the address in the runtime image, counted from its base, that a code relocation's
// runtime target names: the target itself for an image read from an ELF executable, or the
// address of the package symbol it names for a shaken runtime package.
//
pub fn runtime_target_address(runtime: *const RuntimeImage, target: u64) u64 {
    if (runtime.pack == null) return target;
    return runtime_shake.symbol_address(runtime, @intCast(target));
}

//
// Works out `layout` for `modules`. free_layout frees its lists.
//
pub fn plan_layout(
    gpa: Allocator,
    modules: []const LinkModule,
    link: *const ModuleLink,
    options: LinkOptions,
    layout: *Layout,
) Allocator.Error!void {
    const runtime = options.runtime;
    assert(runtime.segments.len > 0);

    const operating_system = target_module.target_operating_system(options.target);
    const processor = target_module.target_processor(options.target);
    var writable_count: u32 = 0;
    var runtime_code_end: u64 = 0;
    for (runtime.segments) |segment| {
        if (segment.is_writable) {
            writable_count += 1;
        } else {
            assert(writable_count == 0);
            runtime_code_end = segment.address + segment.memory_size;
        }
    }
    layout.* = .{
        .operating_system = operating_system,
        .processor = processor,
        .base = 0,
        .page_size = runtime.page_size,
        .headers_size = 0,
        .segment_count = 2,
        .stub_offset = 0,
        .code_offsets = &.{},
        .rodata_offset = 0,
        .module_rodata_offsets = &.{},
        .generated_end = 0,
        .runtime_offset = 0,
        .runtime_code_end = runtime_code_end,
        .text_end = 0,
        .runtime_data_offset = 0,
        .runtime_data_file_end = 0,
        .data_offset = 0,
        .linker_data_size = 0,
        .imports_table_offset = 0,
        .program_info_offset = 0,
        .relocation_table_offset = 0,
        .relocation_count = 0,
        .module_data_offsets = &.{},
        .data_file_end = 0,
        .globals_offset = 0,
        .image_end = 0,
        .failure_count = options.failures.len,
    };
    for (options.failures) |failure| {
        layout.failure_type_count += @intFromBool(failure.instance != null);
    }
    for (modules) |module| {
        layout.condition_count += @intFromBool(module.conditions.len > 0);
    }
    errdefer free_layout(gpa, layout);
    if (writable_count > 0) {
        layout.segment_count = 3;
    }
    __plan_layout_format(layout);

    layout.code_offsets = try gpa.alloc(u64, modules.len);
    layout.module_rodata_offsets = try gpa.alloc(u64, modules.len);
    layout.module_data_offsets = try gpa.alloc(u64, modules.len);

    //
    // The read-only data goes before the startup stub, so only the stub, the modules' code and
    // the runtime's code sit between the first and the last `bl`: on aarch64 a program's string
    // literals and other constants take nothing from the 128 MiB that `bl` reaches.
    //
    layout.rodata_offset = std.mem.alignForward(u64, layout.headers_size, block_alignment);
    var offset = layout.rodata_offset + linker_rodata_size(modules, link) +
        failures_rodata_size(options.failures);
    for (modules, layout.module_rodata_offsets) |module, *rodata_offset| {
        offset = std.mem.alignForward(u64, offset, block_alignment);
        rodata_offset.* = offset;
        offset += module.module_code.rodata.len;
    }
    const stub = startup_stub.encode_stub(options.target);
    layout.stub_offset = std.mem.alignForward(u64, offset, block_alignment);
    offset = layout.stub_offset + stub.length;
    for (modules, layout.code_offsets) |module, *code_offset| {
        offset = std.mem.alignForward(u64, offset, block_alignment);
        code_offset.* = offset;
        offset += module.module_code.code.len;
    }
    layout.generated_end = offset;
    layout.runtime_offset = std.mem.alignForward(u64, offset, layout.page_size);
    layout.text_end = std.mem.alignForward(
        u64,
        layout.runtime_offset + runtime_code_end,
        layout.page_size,
    );
    layout.runtime_data_offset = layout.text_end;
    layout.runtime_data_file_end = layout.text_end;
    for (runtime.segments) |segment| {
        if (segment.is_writable) {
            if (layout.runtime_data_file_end == layout.text_end) {
                layout.runtime_data_offset = layout.runtime_offset +
                    std.mem.alignBackward(u64, segment.address, layout.page_size);
            }
            layout.runtime_data_file_end = layout.runtime_offset + segment.address +
                segment.file_size;
        }
    }
    assert(layout.runtime_data_offset >= layout.text_end);
    layout.data_offset = std.mem.alignForward(
        u64,
        layout.runtime_offset + runtime.end_address,
        layout.page_size,
    );
    __plan_layout_data(modules, link, runtime.relocations.len, layout);
}

//
// Fills in the base address and the size of the headers of the target's format. The runtime
// image's segments are aligned to at least the format's page size, so the runtime's page size is
// the executable's: its segments keep their pages apart in the executable too.
//
pub fn __plan_layout_format(layout: *Layout) void {
    assert(layout.page_size >= runtime_image.page_size_min);

    var format_page_size: u64 = 0;
    switch (layout.operating_system) {
        .linux => {
            layout.base = elf_header.base_address;
            format_page_size = elf_header.page_size(layout.processor);
            layout.headers_size = elf_header.headers_size(layout.segment_count);
        },
        .macos => {
            layout.base = macho_file.base_address;
            format_page_size = macho_file.page_size(layout.processor);
            layout.headers_size = macho_file.headers_size(layout.segment_count);
        },
        .windows => {
            layout.base = pe_file.base_address;
            format_page_size = pe_file.page_size;
            layout.headers_size = pe_file.page_size;
        },
    }
    assert(layout.page_size >= format_page_size);
    assert(layout.base % layout.page_size == 0);
}

//
// Lays out the data segment: the imports, the ProgramInfo records, the relocation table, each
// module's writable data and the global cells.
//
pub fn __plan_layout_data(
    modules: []const LinkModule,
    link: *const ModuleLink,
    runtime_relocation_count: u64,
    layout: *Layout,
) void {
    assert(layout.data_offset % layout.page_size == 0);

    var offset: u64 = 0;
    switch (layout.operating_system) {
        .linux => {},
        .macos => {
            offset = macho_file.got_size;
        },
        .windows => {
            layout.imports_table_offset = pe_file.imports_size;
            offset = pe_file.imports_size + os_imports.windows_imports.len * 8;
        },
    }
    layout.program_info_offset = std.mem.alignForward(u64, offset, 8);
    const export_count = link.export_starts[modules.len];
    const record_count = modules.len + layout.failure_count;
    offset = layout.program_info_offset + program_info_size + record_count * module_info_size +
        export_count * export_info_size;
    layout.relocation_table_offset = offset;
    if (layout.operating_system == .macos) {
        var count: u64 = 2 + 5 * modules.len + 4 * layout.failure_count + export_count +
            runtime_relocation_count;
        for (modules) |module| {
            count += module.module_code.data_relocations.len;
            count += @intFromBool(module.instance != null);
        }
        layout.relocation_count = count + layout.failure_type_count + layout.condition_count;
    }
    offset += layout.relocation_count * 8;
    layout.linker_data_size = offset;
    offset += layout.data_offset;
    for (modules, layout.module_data_offsets) |module, *data_offset| {
        offset = std.mem.alignForward(u64, offset, block_alignment);
        data_offset.* = offset;
        offset += module.module_code.data.len;
    }
    layout.data_file_end = offset;
    layout.globals_offset = std.mem.alignForward(u64, offset, 8);
    layout.image_end = layout.globals_offset + @as(u64, link.global_bases[modules.len]) * 8;
    assert(layout.image_end >= layout.data_file_end);
}

//
// Frees the lists of `layout`.
//
pub fn free_layout(gpa: Allocator, layout: *Layout) void {
    assert(layout.code_offsets.len == layout.module_rodata_offsets.len or
        layout.module_rodata_offsets.len == 0);

    gpa.free(layout.code_offsets);
    gpa.free(layout.module_rodata_offsets);
    gpa.free(layout.module_data_offsets);
    layout.* = undefined;
}

//
// Returns the size of the linker's read-only data: each module's list of the modules it imports
// statically, 8 bytes an entry, then each module's path, then the name of each module's every
// export.
//
pub fn linker_rodata_size(modules: []const LinkModule, link: *const ModuleLink) u64 {
    assert(link.export_starts.len == modules.len + 1);

    var size: u64 = 0;
    for (modules) |module| {
        for (module.module_code.lowered.requested_modules) |request| {
            if (request.is_static) {
                size += 8;
            }
        }
    }
    for (modules) |module| {
        size += module.path.len + instance_size(module.instance) + conditions_size(module.conditions);
    }
    for (link.exports) |entry| {
        size += entry.name.len;
    }
    return size + call_sites_rodata_size(modules);
}

//
// Returns the bytes `instance` takes in the read-only data.
//
pub fn instance_size(instance: ?[]const u8) u64 {
    const text = instance orelse return 0;
    return text.len;
}

//
// Returns the bytes `conditions` take in the read-only data, their length before them included.
//
pub fn conditions_size(conditions: []const u8) u64 {
    return if (conditions.len == 0) 0 else 4 + conditions.len;
}

//
// The size of one entry of the program's table of functions for call sites: the offset of the
// function's code from the ProgramInfo record, its code size, its frame size and the offset of
// its FunctionInfo record from the ProgramInfo record.
//
pub const call_site_function_size: u64 = 24;

//
// The entry of ModuleCode.function_infos of a function with no FunctionInfo record.
//
pub const no_function_info: u32 = std.math.maxInt(u32);

//
// The size of one entry of the program's table of call positions: the offset of the code from
// the ProgramInfo record, then the line and the column.
//
pub const call_site_position_size: u64 = 16;

//
// Returns whether the program can read V8's call sites: whether it names prepareStackTrace, or
// names properties by keys worked out as it runs, as the runtime keeps its call-site code
// (docs/call-sites.md).
//
pub fn wants_call_sites(modules: []const LinkModule) bool {
    for (modules) |module| {
        const lowered = &module.module_code.lowered;
        if (lowered.uses_computed_keys) return true;
        for (lowered.global_names) |name| {
            if (is_wildcard_member_name(name)) return true;
        }
        for (lowered.string_names) |name| {
            if (is_wildcard_member_name(name)) return true;
        }
    }
    // A key with a fixed start that begins prepareStackTrace names it too, and a program whose
    // narrowed keys keep every member keeps it, as gather_key_narrowings does.
    return names_property(modules, "prepareStackTrace") or narrowings_need_all_members(modules);
}

//
// Returns the size of the program's tables for call sites, which come last in the linker's
// read-only data: none when the program cannot read call sites.
//
pub fn call_sites_rodata_size(modules: []const LinkModule) u64 {
    if (!wants_call_sites(modules)) {
        return 0;
    }
    var size: u64 = 0;
    for (modules) |module| {
        const lowered = &module.module_code.lowered;
        for (module.module_code.function_infos) |data| {
            if (data != no_function_info and !(lowered.is_commonjs and data == lowered.body_info)) {
                size += call_site_function_size;
            }
        }
        size += module.module_code.positions.len * call_site_position_size;
    }
    return size;
}

//
// Returns the size of the read-only data the records of the modules that cannot run take after
// linker_rodata_size: its list of the modules loaded before it failed, 8 bytes an entry, its path,
// its conditions, its message and its `type` import attribute.
//
pub fn failures_rodata_size(failures: []const LinkFailure) u64 {
    var size: u64 = 0;
    for (failures) |failure| {
        assert(failure.path.len > 0);
        size += failure.loaded_modules.len * 8 + failure.path.len + failure.message.len +
            instance_size(failure.instance) + conditions_size(failure.conditions);
    }
    return size;
}

//
// Checks the program fits the target's size limits, and otherwise points `module_diagnostic` at
// the start of the module that takes it past and returns error.InvalidProgram.
//
pub fn check_size_limits(
    modules: []const LinkModule,
    link: *const ModuleLink,
    layout: *const Layout,
    module_diagnostic: *ModuleDiagnostic,
) diagnostic_module.ProgramError!void {
    assert(layout.image_end >= layout.text_end);

    var limit: u64 = 0;
    var message: []const u8 = "";
    switch (layout.processor) {
        .x86_64 => {
            if (layout.image_end > x86_64_size_limit) {
                limit = x86_64_size_limit;
                message = x86_64_size_message;
            }
        },
        .aarch64 => {
            const code_end = layout.runtime_offset + layout.runtime_code_end;
            assert(code_end > layout.stub_offset);
            if (code_end - layout.stub_offset > aarch64_code_size_limit) {
                limit = layout.stub_offset + aarch64_code_size_limit;
                message = aarch64_code_size_message;
            } else if (layout.image_end > aarch64_size_limit) {
                limit = aarch64_size_limit;
                message = aarch64_size_message;
            }
        },
    }
    if (limit == 0) {
        return;
    }
    module_diagnostic.* = .{
        .module_index = __check_size_limits_module(modules, link, layout, limit),
        .diagnostic = .{
            .location = .{
                .line = 1,
                .column = 1,
            },
            .message = message,
        },
    };
    return error.InvalidProgram;
}

//
// Returns the first module whose read-only data, code, writable data or global cells end past
// `limit`, an offset from the base, in the order the layout places them, or the entry module when only the runtime image
// or the linker's own data go past it.
//
pub fn __check_size_limits_module(
    modules: []const LinkModule,
    link: *const ModuleLink,
    layout: *const Layout,
    limit: u64,
) u32 {
    assert(limit > 0);

    for (modules, layout.module_rodata_offsets, 0..) |module, offset, index| {
        if (offset + module.module_code.rodata.len > limit) {
            return @intCast(index);
        }
    }
    for (modules, layout.code_offsets, 0..) |module, offset, index| {
        if (offset + module.module_code.code.len > limit) {
            return @intCast(index);
        }
    }
    for (modules, layout.module_data_offsets, 0..) |module, offset, index| {
        if (offset + module.module_code.data.len > limit) {
            return @intCast(index);
        }
    }
    for (0..modules.len) |index| {
        if (layout.globals_offset + @as(u64, link.global_bases[index + 1]) * 8 > limit) {
            return @intCast(index);
        }
    }
    return 0;
}

//
// What write_program reads and the buffers it fills.
//
pub const LinkWriter = struct {
    //
    // The allocator of the executable's buffers.
    //
    gpa: Allocator,

    //
    // The modules.
    //
    modules: []const LinkModule,

    //
    // How the modules link to one another.
    //
    link: *const ModuleLink,

    //
    // The target and the runtime image.
    //
    options: LinkOptions,

    //
    // Where everything goes.
    //
    layout: *const Layout,

    //
    // The executable being made.
    //
    executable: *Executable,

    //
    // The address of jsn_runtime_start in the runtime image.
    //
    runtime_start: u64,

    //
    // The linker's writable data at the start of the data segment.
    //
    linker_data: []u8 = &.{},

    //
    // How many relocation table entries are written.
    //
    relocation_cursor: u64 = 0,
};

//
// Makes the executable's parts and fills in everything the layout leaves to the linker.
//
pub fn write_program(writer: *LinkWriter) Allocator.Error!void {
    const gpa = writer.gpa;
    const layout = writer.layout;
    const executable = writer.executable;
    assert(executable.parts.items.len == 0);

    var headers_size = layout.headers_size;
    if (layout.operating_system == .windows) {
        headers_size = pe_file.headers_size;
    }
    const headers = try gpa.alloc(u8, headers_size);
    @memset(headers, 0);
    try executable_module.add_owned_part(gpa, executable, 0, headers);

    const linker_rodata = try gpa.alloc(
        u8,
        linker_rodata_size(writer.modules, writer.link) +
            failures_rodata_size(writer.options.failures),
    );
    try executable_module.add_owned_part(gpa, executable, layout.rodata_offset, linker_rodata);
    for (writer.modules, layout.module_rodata_offsets) |module, offset| {
        try executable_module.add_part(gpa, executable, offset, module.module_code.rodata);
    }
    const stub = startup_stub.encode_stub(writer.options.target);
    const stub_code = try gpa.dupe(u8, stub.code[0..stub.length]);
    try executable_module.add_owned_part(gpa, executable, layout.stub_offset, stub_code);
    for (writer.modules, layout.code_offsets) |module, offset| {
        try executable_module.add_part(gpa, executable, offset, module.module_code.code);
    }
    try __write_program_runtime(writer);
    writer.linker_data = try gpa.alloc(u8, layout.linker_data_size);
    @memset(writer.linker_data, 0);
    try executable_module.add_owned_part(gpa, executable, layout.data_offset, writer.linker_data);
    for (writer.modules, layout.module_data_offsets) |module, offset| {
        try executable_module.add_part(gpa, executable, offset, module.module_code.data);
    }
    executable_module.extend_executable(executable, layout.data_file_end);

    __write_program_program_info(writer, linker_rodata);
    __write_program_runtime_table(writer);
    for (writer.modules, 0..) |module, index| {
        __write_program_module(writer, @intCast(index), module.module_code);
    }
    assert(writer.relocation_cursor == layout.relocation_count);
    __write_program_stub(writer, &stub, stub_code);
    try __write_program_format(writer, headers);
}

//
// Adds the runtime image's segments: the segments that are not writable, and the writable ones
// with no relocated slot, borrowed from the image, and a patched copy of each other one. Where
// the image has a source, its machine code is copied from the source as the file is written.
//
pub fn __write_program_runtime(writer: *LinkWriter) Allocator.Error!void {
    const runtime = writer.options.runtime;
    const layout = writer.layout;
    assert(layout.runtime_offset % runtime.page_size == 0);

    const runtime_base = layout.base + layout.runtime_offset;
    if (runtime.pack) |pack| {
        // A shaken runtime package: each run of kept nodes borrows the package's bytes, patched
        // for the address the runtime lands at as the executable is written.
        const patches = try writer.gpa.alloc(runtime_shake.Patch, runtime.relocation_total);
        try executable_module.own_patches(writer.gpa, writer.executable, patches);
        var used: usize = 0;
        for (runtime.runs) |run| {
            const count = runtime_shake.run_patches(runtime, run, runtime_base, patches[used..]) catch {
                unreachable;
            };
            try executable_module.add_patched_part(
                writer.gpa,
                writer.executable,
                layout.runtime_offset + run.address,
                pack.content[run.content_offset..][0..run.size],
                patches[used..][0..count],
                pack.content,
            );
            used += count;
        }
        // The package's tables are read: let go of their pages.
        executable_module.release_built_in(pack.bytes[0 .. @intFromPtr(pack.content.ptr) - @intFromPtr(pack.bytes.ptr)]);
        return;
    }
    for (runtime.segments) |*segment| {
        const offset = layout.runtime_offset + segment.address;
        if (runtime_image.segment_relocations(runtime, segment).len == 0) {
            const bytes = runtime_image.segment_file_bytes(runtime, segment);
            try executable_module.add_releasable_part(
                writer.gpa,
                writer.executable,
                offset,
                bytes,
            );
        } else {
            const copy = try runtime_image.relocate_segment(
                writer.gpa,
                runtime,
                segment,
                runtime_base,
            );
            try executable_module.add_owned_part(writer.gpa, writer.executable, offset, copy);
        }
    }
}

//
// Lists each relocated slot of the runtime image in the relocation table.
//
pub fn __write_program_runtime_table(writer: *LinkWriter) void {
    const layout = writer.layout;
    assert(writer.relocation_cursor <= layout.relocation_count);

    for (writer.options.runtime.relocations) |relocation| {
        const address = layout.base + layout.runtime_offset + relocation.address;
        __write_program_table_entry(writer, address);
    }
}

//
// Adds `address`, the address of a slot that holds an address, to the relocation table on macOS,
// where the runtime adds the slide to it.
//
pub fn __write_program_table_entry(writer: *LinkWriter, address: u64) void {
    const layout = writer.layout;
    assert(address >= layout.base);

    if (layout.operating_system != .macos) {
        return;
    }
    assert(writer.relocation_cursor < layout.relocation_count);
    const offset = layout.relocation_table_offset + writer.relocation_cursor * 8;
    std.mem.writeInt(u64, writer.linker_data[offset..][0..8], address, .little);
    writer.relocation_cursor += 1;
}

//
// Returns the address of the module-local function `local` of module `module_index`.
//
pub fn function_address(writer: *const LinkWriter, module_index: u32, local: ir.FunctionId) u64 {
    const module_code = writer.modules[module_index].module_code;
    assert(local < module_code.function_offsets.len);
    return writer.layout.base + writer.layout.code_offsets[module_index] +
        module_code.function_offsets[local];
}

//
// Returns the address of the module-local blob `local` of module `module_index`.
//
pub fn data_address(writer: *const LinkWriter, module_index: u32, local: ir.DataId) u64 {
    const place = writer.modules[module_index].module_code.blob_places[local];
    var offset = writer.layout.module_rodata_offsets[module_index];
    if (place.is_writable) {
        offset = writer.layout.module_data_offsets[module_index];
    }
    assert(offset > 0);
    return writer.layout.base + offset + place.offset;
}

//
// Returns the address of the program global cell the module-local id `local` of module
// `module_index` maps to.
//
pub fn global_address(writer: *const LinkWriter, module_index: u32, local: ir.GlobalId) u64 {
    const global = module_linker.program_global(writer.link, module_index, local);
    assert(global < writer.link.global_bases[writer.modules.len]);
    return writer.layout.base + writer.layout.globals_offset + @as(u64, global) * 8;
}

//
// Patches module `module_index`'s code and data: every code relocation, every address slot in its
// writable data, which it lists in the relocation table, and every module index word.
//
pub fn __write_program_module(
    writer: *LinkWriter,
    module_index: u32,
    module_code: *const ModuleCode,
) void {
    const layout = writer.layout;
    assert(module_index < writer.modules.len);

    const code_address = layout.base + layout.code_offsets[module_index];
    for (module_code.code_relocations) |relocation| {
        var target: u64 = 0;
        switch (relocation.target_kind) {
            .function => {
                target = function_address(writer, module_index, relocation.target);
            },
            .data => {
                target = data_address(writer, module_index, relocation.target);
            },
            .global => {
                target = global_address(writer, module_index, relocation.target);
            },
            .runtime => {
                target = layout.base + layout.runtime_offset +
                    runtime_target_address(writer.options.runtime, relocation.target);
            },
        }
        patch_relocation(
            module_code.code,
            relocation.offset,
            @enumFromInt(relocation.kind),
            code_address + relocation.offset,
            target,
        );
    }
    const data_offset = layout.module_data_offsets[module_index];
    for (module_code.data_relocations) |relocation| {
        var target: u64 = 0;
        switch (relocation.target) {
            .function => |local| {
                target = function_address(writer, module_index, local);
            },
            .data => |local| {
                target = data_address(writer, module_index, local);
            },
        }
        std.mem.writeInt(u64, module_code.data[relocation.offset..][0..8], target, .little);
        __write_program_table_entry(writer, layout.base + data_offset + relocation.offset);
    }
    for (module_code.lowered.data_patches) |patch| {
        const place = module_code.blob_places[patch.data];
        var buffer = module_code.rodata;
        if (place.is_writable) {
            buffer = module_code.data;
        }
        const target = __write_program_patch_module(writer, module_index, patch.module);
        std.mem.writeInt(u64, buffer[place.offset + patch.offset ..][0..8], target, .little);
    }
}

//
// Returns the load order index a data patch of module `module_index` writes.
//
pub fn __write_program_patch_module(
    writer: *const LinkWriter,
    module_index: u32,
    patch: lower_module.PatchModule,
) u64 {
    assert(module_index < writer.modules.len);

    switch (patch) {
        .own => {
            return module_index;
        },
        .request => |request| {
            const target = writer.modules[module_index].request_modules[request];
            if (target == missing_module) {
                return missing_module_word;
            }
            assert(target < writer.modules.len + writer.options.failures.len);
            return target;
        },
    }
}

//
// Writes the linker's read-only data into `linker_rodata` and the ProgramInfo record with its
// module and export records into the linker's writable data, listing each address field in the
// relocation table.
//
pub fn __write_program_program_info(writer: *LinkWriter, linker_rodata: []u8) void {
    const layout = writer.layout;
    const modules = writer.modules;
    const link = writer.link;
    const failures = writer.options.failures;
    const base = layout.base;
    assert(linker_rodata.len == linker_rodata_size(modules, link) + failures_rodata_size(failures));
    assert(layout.failure_count == failures.len);

    const info_offset = layout.program_info_offset;
    const info = writer.linker_data[info_offset..];
    const info_address = base + layout.data_offset + info_offset;
    const table_address = base + layout.data_offset + layout.relocation_table_offset;
    const record_count = modules.len + failures.len;
    __write_program_words(info, 0, &.{
        record_count,
        base + layout.globals_offset,
        link.global_bases[modules.len],
        table_address,
        layout.relocation_count,
        base + layout.runtime_offset,
    });
    __write_program_table_entry(writer, info_address + 8);
    __write_program_table_entry(writer, info_address + 24);

    var rodata_cursor: u64 = 0;
    const exports_start = program_info_size + record_count * module_info_size;
    for (modules, 0..) |module, index| {
        const lowered = &module.module_code.lowered;
        const requests_address = base + layout.rodata_offset + rodata_cursor;
        var request_count: u64 = 0;
        for (lowered.requested_modules, module.request_modules) |request, target| {
            if (request.is_static) {
                std.mem.writeInt(u64, linker_rodata[rodata_cursor..][0..8], target, .little);
                rodata_cursor += 8;
                request_count += 1;
            }
        }
        const flags = module_flags(lowered.has_top_level_await, lowered.is_commonjs, module.path) |
            condition_flag(module.conditions);
        const module_index: u32 = @intCast(index);
        const record_offset = program_info_size + index * module_info_size;
        const export_start = link.export_starts[index];
        __write_program_words(info, record_offset, &.{
            data_address(writer, module_index, lowered.instantiate_info),
            data_address(writer, module_index, lowered.body_info),
            flags,
            0,
            module.path.len,
            requests_address,
            request_count,
            0,
            info_address + exports_start + export_start * export_info_size,
            link.export_starts[index + 1] - export_start,
            0,
            0,
            0,
            0,
        });
        for ([_]u64{ 0, 8, 24, 40, 64 }) |field| {
            __write_program_table_entry(writer, info_address + record_offset + field);
        }
    }
    // The lists of the modules loaded before each failure, beside the modules' own lists, where
    // each entry is aligned.
    const loaded_address = base + layout.rodata_offset + rodata_cursor;
    for (failures) |failure| {
        for (failure.loaded_modules) |loaded| {
            std.mem.writeInt(u64, linker_rodata[rodata_cursor..][0..8], loaded, .little);
            rodata_cursor += 8;
        }
    }
    for (modules, 0..) |module, index| {
        const path_address = base + layout.rodata_offset + rodata_cursor;
        @memcpy(linker_rodata[rodata_cursor..][0..module.path.len], module.path);
        rodata_cursor += module.path.len;
        const record_offset = program_info_size + index * module_info_size;
        std.mem.writeInt(u64, info[record_offset + 24 ..][0..8], path_address, .little);
        __write_program_instance(writer, linker_rodata, &rodata_cursor, record_offset, module.instance);
        if (module.conditions.len > 0) {
            const message_address = base + layout.rodata_offset + rodata_cursor;
            __write_program_conditions(linker_rodata, &rodata_cursor, module.conditions);
            __write_program_words(info, record_offset + 80, &.{ message_address, 4 + module.conditions.len });
            __write_program_table_entry(writer, info_address + record_offset + 80);
        }
    }
    __write_program_failures(writer, linker_rodata, &rodata_cursor, loaded_address);
    for (link.exports, 0..) |entry, index| {
        const name_address = base + layout.rodata_offset + rodata_cursor;
        @memcpy(linker_rodata[rodata_cursor..][0..entry.name.len], entry.name);
        rodata_cursor += entry.name.len;
        var kind: u64 = export_kind_global;
        if (entry.kind == .namespace) {
            kind = export_kind_namespace;
        }
        const record_offset = exports_start + index * export_info_size;
        __write_program_words(info, record_offset, &.{
            name_address,
            entry.name.len,
            kind,
            entry.module,
            entry.global,
        });
        __write_program_table_entry(writer, info_address + record_offset);
    }
    __write_program_call_sites(writer, linker_rodata, &rodata_cursor, info_address);
    assert(rodata_cursor == linker_rodata.len);
}

//
// Writes the program's tables for call sites at the end of `linker_rodata`, from `rodata_cursor`,
// which it moves past them, and their places and sizes into the ProgramInfo record: every
// function with a FunctionInfo record, in the order of its code, then every call position, in the
// order of its code. Each address is an offset from the ProgramInfo record at `info_address`, so
// the tables need no relocation.
//
pub fn __write_program_call_sites(
    writer: *LinkWriter,
    linker_rodata: []u8,
    rodata_cursor: *u64,
    info_address: u64,
) void {
    const layout = writer.layout;
    const base = layout.base;
    const info = writer.linker_data[layout.program_info_offset..];
    if (call_sites_rodata_size(writer.modules) == 0) {
        __write_program_words(info, 48, &.{ 0, 0, 0, 0 });
        return;
    }
    const functions_address = base + layout.rodata_offset + rodata_cursor.*;
    var function_count: u64 = 0;
    var last_address: u64 = 0;
    for (writer.modules, 0..) |module, index| {
        const module_code = module.module_code;
        const module_index: u32 = @intCast(index);
        const code_address = base + layout.code_offsets[index];
        for (module_code.function_infos, 0..) |data, local| {
            if (data == no_function_info) continue;
            // A CommonJS module's wrapper runs jsn's loader, as node's own code runs a module,
            // so its frames are not the program's.
            if (module_code.lowered.is_commonjs and data == module_code.lowered.body_info) continue;
            const start = module_code.function_offsets[local];
            var end: u64 = module_code.code.len;
            if (local + 1 < module_code.function_offsets.len) {
                end = module_code.function_offsets[local + 1];
            }
            assert(code_address + start >= last_address);
            last_address = code_address + start;
            const entry = linker_rodata[rodata_cursor.*..][0..call_site_function_size];
            std.mem.writeInt(u64, entry[0..8], code_address + start -% info_address, .little);
            std.mem.writeInt(u32, entry[8..12], @intCast(end - start), .little);
            std.mem.writeInt(u32, entry[12..16], module_code.frame_sizes[local], .little);
            std.mem.writeInt(u64, entry[16..24], data_address(writer, module_index, data) -% info_address, .little);
            rodata_cursor.* += call_site_function_size;
            function_count += 1;
        }
    }
    const positions_address = base + layout.rodata_offset + rodata_cursor.*;
    var position_count: u64 = 0;
    for (writer.modules, 0..) |module, index| {
        const code_address = base + layout.code_offsets[index];
        for (module.module_code.positions) |position| {
            const entry = linker_rodata[rodata_cursor.*..][0..call_site_position_size];
            std.mem.writeInt(u64, entry[0..8], code_address + position.offset -% info_address, .little);
            std.mem.writeInt(u32, entry[8..12], position.line, .little);
            std.mem.writeInt(u32, entry[12..16], position.column, .little);
            rodata_cursor.* += call_site_position_size;
            position_count += 1;
        }
    }
    __write_program_words(info, 48, &.{
        functions_address -% info_address,
        function_count,
        positions_address -% info_address,
        position_count,
    });
}

//
// Writes the ModuleInfo record of each module that cannot run, after the modules' records, and
// its path and its message into `linker_rodata` from `rodata_cursor`, which it moves past them.
// `loaded_address` is where the lists of the modules loaded before each one start. The record has
// no code: its instantiate and body fields are zero, it requests the modules loaded before it
// failed, and it exports nothing, with its lists' addresses pointing at valid places so the
// runtime can make empty slices of them. Only the export names come after the failures in the
// read-only data.
//
pub fn __write_program_failures(
    writer: *LinkWriter,
    linker_rodata: []u8,
    rodata_cursor: *u64,
    loaded_address: u64,
) void {
    const layout = writer.layout;
    const modules = writer.modules;
    const failures = writer.options.failures;
    const base = layout.base;
    const info = writer.linker_data[layout.program_info_offset..];
    const info_address = base + layout.data_offset + layout.program_info_offset;
    const exports_address = info_address + program_info_size +
        (modules.len + failures.len) * module_info_size;
    var requests_address = loaded_address;
    for (failures, modules.len..) |failure, index| {
        const path_address = base + layout.rodata_offset + rodata_cursor.*;
        @memcpy(linker_rodata[rodata_cursor.*..][0..failure.path.len], failure.path);
        rodata_cursor.* += failure.path.len;
        const message_address = base + layout.rodata_offset + rodata_cursor.*;
        __write_program_conditions(linker_rodata, rodata_cursor, failure.conditions);
        @memcpy(linker_rodata[rodata_cursor.*..][0..failure.message.len], failure.message);
        rodata_cursor.* += failure.message.len;
        const record_offset = program_info_size + index * module_info_size;
        __write_program_words(info, record_offset, &.{
            0,
            0,
            failure_flag(failure.kind) | condition_flag(failure.conditions) |
                (if (failure.is_import) module_flag_failed_import else 0),
            path_address,
            failure.path.len,
            requests_address,
            failure.loaded_modules.len,
            0,
            exports_address,
            0,
            message_address,
            conditions_size(failure.conditions) + failure.message.len,
            0,
            0,
        });
        for ([_]u64{ 24, 40, 64, 80 }) |field| {
            __write_program_table_entry(writer, info_address + record_offset + field);
        }
        requests_address += failure.loaded_modules.len * 8;
        __write_program_instance(writer, linker_rodata, rodata_cursor, record_offset, failure.instance);
    }
}

//
// Returns the ModuleInfo flag of a module with the conditions `conditions`.
//
pub fn condition_flag(conditions: []const u8) u64 {
    return if (conditions.len == 0) 0 else module_flag_conditions;
}

//
// Writes `conditions` after their length into `linker_rodata` from `rodata_cursor`, which it moves
// past them. Writes nothing for a module without any.
//
pub fn __write_program_conditions(linker_rodata: []u8, rodata_cursor: *u64, conditions: []const u8) void {
    if (conditions.len == 0) {
        return;
    }
    std.mem.writeInt(u32, linker_rodata[rodata_cursor.*..][0..4], @intCast(conditions.len), .little);
    @memcpy(linker_rodata[rodata_cursor.* + 4 ..][0..conditions.len], conditions);
    rodata_cursor.* += 4 + conditions.len;
}

//
// Writes `instance`, what tells an instance of a module from the others of its file, into
// `linker_rodata` from `rodata_cursor`, which it moves past it, and its address and length into the
// ModuleInfo record at `record_offset`. Writes nothing for a module without one.
//
pub fn __write_program_instance(
    writer: *LinkWriter,
    linker_rodata: []u8,
    rodata_cursor: *u64,
    record_offset: u64,
    instance: ?[]const u8,
) void {
    const text = instance orelse return;
    const layout = writer.layout;
    const info = writer.linker_data[layout.program_info_offset..];
    @memcpy(linker_rodata[rodata_cursor.*..][0..text.len], text);
    __write_program_words(info, record_offset + 96, &.{
        layout.base + layout.rodata_offset + rodata_cursor.*,
        text.len,
    });
    rodata_cursor.* += text.len;
    const info_address = layout.base + layout.data_offset + layout.program_info_offset;
    __write_program_table_entry(writer, info_address + record_offset + 96);
}

//
// Writes `words` little-endian into `bytes` from `offset`.
//
pub fn __write_program_words(bytes: []u8, offset: u64, words: []const u64) void {
    assert(offset + words.len * 8 <= bytes.len);

    for (words, 0..) |word, index| {
        std.mem.writeInt(u64, bytes[offset + index * 8 ..][0..8], word, .little);
    }
}

//
// Patches the stub's fixups into `stub_code`.
//
pub fn __write_program_stub(
    writer: *const LinkWriter,
    stub: *const startup_stub.Stub,
    stub_code: []u8,
) void {
    const layout = writer.layout;
    assert(stub_code.len == stub.length);

    const data_address_base = layout.base + layout.data_offset;
    for (stub.fixups[0..stub.fixup_count]) |fixup| {
        var target: u64 = 0;
        switch (fixup.target) {
            .runtime_start => {
                target = layout.base + layout.runtime_offset + writer.runtime_start;
            },
            .runtime_base => {
                target = layout.base + layout.runtime_offset;
            },
            .program_info => {
                target = data_address_base + layout.program_info_offset;
            },
            .imports_table => {
                target = data_address_base + layout.imports_table_offset;
            },
            .import_library => |library| {
                target = data_address_base + pe_file.library_address_table_offset(library);
            },
        }
        patch_relocation(
            stub_code,
            fixup.offset,
            fixup.kind,
            layout.base + layout.stub_offset + fixup.offset,
            target,
        );
    }
}

//
// Writes the format's headers into `headers`, and on macOS the link-edit data and the code
// signature after the data segment.
//
pub fn __write_program_format(writer: *LinkWriter, headers: []u8) Allocator.Error!void {
    const layout = writer.layout;
    const executable = writer.executable;
    assert(headers.len > 0);

    var segments: [3]Segment = undefined;
    const segment_list = __write_program_format_segments(layout, &segments);
    switch (layout.operating_system) {
        .linux => {
            elf_header.write_headers(
                headers,
                layout.processor,
                segment_list,
                layout.base + layout.stub_offset,
            );
        },
        .windows => {
            pe_file.write_imports(
                writer.linker_data[0..pe_file.imports_size],
                @intCast(layout.data_offset),
            );
            pe_file.write_headers(headers, segment_list, .{
                .entry_rva = @intCast(layout.stub_offset),
                .imports_rva = @intCast(layout.data_offset),
            });
            executable_module.extend_executable(
                executable,
                layout.data_offset + pe_file.raw_size(layout.data_file_end - layout.data_offset),
            );
        },
        .macos => {
            try __write_program_macho(writer, headers, segment_list);
        },
    }
}

//
// Fills in `segments` with the text, runtime and data segments the format writers describe, and
// returns the ones the layout has.
//
pub fn __write_program_format_segments(layout: *const Layout, segments: *[3]Segment) []Segment {
    assert(layout.segment_count == 2 or layout.segment_count == 3);

    var names = [3][]const u8{ "text", "rtdata", "data" };
    switch (layout.operating_system) {
        .linux => {},
        .macos => {
            names = .{ "__TEXT", "__RTDATA", "__DATA" };
        },
        .windows => {
            names = .{ ".text", ".rtdata", ".data" };
        },
    }
    var count: usize = 0;
    segments[count] = .{
        .name = names[0],
        .file_offset = 0,
        .file_size = layout.text_end,
        .address = layout.base,
        .memory_size = layout.text_end,
        .is_writable = false,
        .is_executable = true,
    };
    count += 1;
    if (layout.segment_count == 3) {
        segments[count] = .{
            .name = names[1],
            .file_offset = layout.runtime_data_offset,
            .file_size = layout.runtime_data_file_end - layout.runtime_data_offset,
            .address = layout.base + layout.runtime_data_offset,
            .memory_size = layout.data_offset - layout.runtime_data_offset,
            .is_writable = true,
            .is_executable = false,
        };
        count += 1;
    }
    segments[count] = .{
        .name = names[2],
        .file_offset = layout.data_offset,
        .file_size = layout.data_file_end - layout.data_offset,
        .address = layout.base + layout.data_offset,
        .memory_size = std.mem.alignForward(u64, layout.image_end, layout.page_size) -
            layout.data_offset,
        .is_writable = true,
        .is_executable = false,
    };
    count += 1;
    assert(count == layout.segment_count);
    return segments[0..count];
}

//
// Writes the Mach-O headers, the link-edit data and the code signature, which hashes every byte
// before it.
//
pub fn __write_program_macho(
    writer: *LinkWriter,
    headers: []u8,
    segments: []const Segment,
) Allocator.Error!void {
    const layout = writer.layout;
    const executable = writer.executable;
    const gpa = writer.gpa;
    assert(layout.operating_system == .macos);

    const uuid = macho_file.compute_uuid(executable);
    const got_segment: u32 = @intCast(segments.len - 1);
    const linkedit_offset = std.mem.alignForward(u64, layout.data_file_end, layout.page_size);
    const linkedit = try gpa.alloc(u8, macho_file.linkedit_size);
    try executable_module.add_owned_part(gpa, executable, linkedit_offset, linkedit);
    macho_file.write_linkedit(linkedit, @intCast(got_segment + 1));
    const signature_offset = linkedit_offset + macho_file.linkedit_size;
    const signature_size = macho_code_signature.code_signature_size(signature_offset);
    macho_file.write_headers(headers, segments, .{
        .processor = layout.processor,
        .entry_offset = layout.stub_offset,
        .code_end = layout.runtime_offset + layout.runtime_code_end,
        .got_segment = got_segment,
        .linkedit_offset = linkedit_offset,
        .linkedit_address = layout.base + std.mem.alignForward(
            u64,
            layout.image_end,
            layout.page_size,
        ),
        .signature_offset = signature_offset,
        .signature_size = signature_size,
        .uuid = uuid,
    });
    const signature = try gpa.alloc(u8, signature_size);
    try executable_module.add_owned_part(gpa, executable, signature_offset, signature);
    macho_code_signature.write_code_signature(
        writer.options.io,
        signature,
        executable,
        signature_offset,
        layout.text_end,
    );
}

//
// Writes the address `target` into the field or instruction at `offset` of `code`, which the
// executable places at `place`, as `kind` encodes it.
//
pub fn patch_relocation(
    code: []u8,
    offset: u32,
    kind: RelocationKind,
    place: u64,
    target: u64,
) void {
    assert(offset + 4 <= code.len);

    const field = code[offset..][0..4];
    const word = std.mem.readInt(u32, field, .little);
    switch (kind) {
        .x86_64_pc_relative_32 => {
            const displacement: i64 = @as(i64, @bitCast(target)) - @as(i64, @bitCast(place + 4));
            std.mem.writeInt(i32, field, @intCast(displacement), .little);
        },
        .aarch64_branch_26 => {
            const displacement: i64 = @as(i64, @bitCast(target)) - @as(i64, @bitCast(place));
            assert(@rem(displacement, 4) == 0);
            const immediate: u32 = @as(u26, @truncate(@as(u64, @bitCast(displacement >> 2))));
            std.mem.writeInt(u32, field, (word & 0xFC00_0000) | immediate, .little);
        },
        .aarch64_page_21 => {
            const pages: i64 = @as(i64, @bitCast(target >> 12)) - @as(i64, @bitCast(place >> 12));
            const immediate: u32 = @as(u21, @truncate(@as(u64, @bitCast(pages))));
            const low = immediate & 0x3;
            const high = immediate >> 2;
            const cleared = word & ~@as(u32, (0x3 << 29) | (0x7FFFF << 5));
            std.mem.writeInt(u32, field, cleared | (low << 29) | (high << 5), .little);
        },
        .aarch64_page_offset_12 => {
            const immediate: u32 = @intCast(target & 0xFFF);
            const cleared = word & ~@as(u32, 0xFFF << 10);
            std.mem.writeInt(u32, field, cleared | (immediate << 10), .little);
        },
    }
}

test {
    _ = @import("linker.test.zig");
}
