//
// The jsn command: compiles a JavaScript program, from its entry module and the modules it
// imports, into an executable for the platform it runs on or the one --target names, or prints
// the syntax tree of one module with --parse, reporting each problem on standard error with a
// nonzero exit code. With --timings it also prints how long each stage of the compile took.
//

const std = @import("std");
const builtin = @import("builtin");
const aarch64_backend = @import("lib/aarch64-backend.zig");
const aarch64_encoder = @import("lib/aarch64-encoder.zig");
const chunked_reader = @import("lib/chunked-reader.zig");
const compiler = @import("lib/compiler.zig");
const diagnostic_module = @import("lib/diagnostic.zig");
const elf_header = @import("lib/elf-header.zig");
const executable_module = @import("lib/executable.zig");
const ir = @import("lib/ir.zig");
const linker = @import("lib/linker.zig");
const lower_builder = @import("lib/lower-builder.zig");
const lower_classes = @import("lib/lower-classes.zig");
const lower_context = @import("lib/lower-context.zig");
const lower_expressions = @import("lib/lower-expressions.zig");
const lower_functions = @import("lib/lower-functions.zig");
const lower_iteration = @import("lib/lower-iteration.zig");
const lower_module = @import("lib/lower-module.zig");
const lower_patterns = @import("lib/lower-patterns.zig");
const lower_references = @import("lib/lower-references.zig");
const lower_statements = @import("lib/lower-statements.zig");
const machine_code = @import("lib/machine-code.zig");
const macho_code_signature = @import("lib/macho-code-signature.zig");
const macho_file = @import("lib/macho-file.zig");
const measure = @import("measure.zig");
const module_linker = @import("lib/module-linker.zig");
const node_modules = @import("lib/node-modules.zig");
const os_imports = @import("lib/os-imports.zig");
const parse_classes = @import("lib/parse-classes.zig");
const parse_control_flow = @import("lib/parse-control-flow.zig");
const parse_functions = @import("lib/parse-functions.zig");
const parse_member_call = @import("lib/parse-member-call.zig");
const parse_modules = @import("lib/parse-modules.zig");
const parse_operators = @import("lib/parse-operators.zig");
const parse_patterns = @import("lib/parse-patterns.zig");
const parse_primary = @import("lib/parse-primary.zig");
const parse_scopes = @import("lib/parse-scopes.zig");
const parse_statements = @import("lib/parse-statements.zig");
const parser = @import("lib/parser.zig");
const pe_file = @import("lib/pe-file.zig");
const runtime_image = @import("lib/runtime-image.zig");
const scope_analysis = @import("lib/scope-analysis.zig");
const stage_clock_module = @import("lib/stage-clock.zig");
const startup_stub = @import("lib/startup-stub.zig");
const syntax_tree = @import("lib/syntax-tree.zig");
const syntax_tree_printer = @import("lib/syntax-tree-printer.zig");
const target_module = @import("lib/target.zig");
const tokenizer = @import("lib/tokenizer.zig");
const ts_build_nodes = @import("lib/ts-build-nodes.zig");
const ts_parse_ambient = @import("lib/ts-parse-ambient.zig");
const ts_parse_auto_accessors = @import("lib/ts-parse-auto-accessors.zig");
const ts_parse_classes = @import("lib/ts-parse-classes.zig");
const ts_parse_control_flow = @import("lib/ts-parse-control-flow.zig");
const ts_parse_enums = @import("lib/ts-parse-enums.zig");
const ts_parse_functions = @import("lib/ts-parse-functions.zig");
const ts_parse_member_call = @import("lib/ts-parse-member-call.zig");
const ts_parse_modules = @import("lib/ts-parse-modules.zig");
const ts_parse_namespaces = @import("lib/ts-parse-namespaces.zig");
const ts_parse_parameter_properties = @import("lib/ts-parse-parameter-properties.zig");
const ts_parse_operators = @import("lib/ts-parse-operators.zig");
const ts_parse_patterns = @import("lib/ts-parse-patterns.zig");
const ts_parse_primary = @import("lib/ts-parse-primary.zig");
const ts_parse_scopes = @import("lib/ts-parse-scopes.zig");
const ts_parse_statements = @import("lib/ts-parse-statements.zig");
const ts_parse_type_declarations = @import("lib/ts-parse-type-declarations.zig");
const ts_parse_type_arguments = @import("lib/ts-parse-type-arguments.zig");
const ts_parse_import_aliases = @import("lib/ts-parse-import-aliases.zig");
const ts_parse_decorators = @import("lib/ts-parse-decorators.zig");
const ts_parse_jsx = @import("lib/ts-parse-jsx.zig");
const ts_parse_types = @import("lib/ts-parse-types.zig");
const ts_parser = @import("lib/ts-parser.zig");
const worker_allocator = @import("lib/worker-allocator.zig");
const x86_64_backend = @import("lib/x86-64-backend.zig");
const x86_64_encoder = @import("lib/x86-64-encoder.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const Executable = executable_module.Executable;
const RuntimeImage = runtime_image.RuntimeImage;

//
// Where run reads the runtime library files from: the standard library and runtime are their
// own library file per processor, linked into a generated binary, and are never built into the
// compiler (see CLAUDE.md). A null path reads the file from the lib folder beside the bin
// folder the compiler executable is in, which is where zig build installs it, so jsn works
// from any working directory. The unit tests give run the paths build.zig built the library
// files at.
//
pub const RuntimeLibraryPaths = struct {
    //
    // The path of the x86_64 library file, for x86_64-linux, x86_64-macos and x86_64-windows,
    // or null to read jsn-runtime-x86_64 from the lib folder beside the compiler.
    //
    x86_64: ?[]const u8,

    //
    // The path of the aarch64 library file, for aarch64-linux and aarch64-macos, or null to
    // read jsn-runtime-aarch64 from the lib folder beside the compiler.
    //
    aarch64: ?[]const u8,
};

//
// Runs the jsn command with the process's arguments in the current directory, then exits with the
// code run returns. All the work is in run, so the unit tests can call it. Standard output has a
// large buffer, because --parse writes a line for every node of the syntax tree.
//
pub fn main(init: std.process.Init) !void {
    const arguments = try init.minimal.args.toSlice(init.arena.allocator());
    var stderr_buffer: [1024]u8 = undefined;
    var stderr_writer = std.Io.File.stderr().writer(init.io, &stderr_buffer);
    var stdout_buffer: [64 * 1024]u8 = undefined;
    var stdout_writer = std.Io.File.stdout().writer(init.io, &stdout_buffer);
    const runtime_library_paths: RuntimeLibraryPaths = .{
        .x86_64 = null,
        .aarch64 = null,
    };
    const exit_code = run(
        init.io,
        init.gpa,
        std.Io.Dir.cwd(),
        &runtime_library_paths,
        arguments,
        &stdout_writer.interface,
        &stderr_writer.interface,
    ) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.WriteFailed => {
            stderr_writer.interface.writeAll("jsn: Cannot write the output.\n") catch {};
            stderr_writer.interface.flush() catch {};
            std.process.exit(1);
        },
    };
    stdout_writer.interface.flush() catch {
        stderr_writer.interface.writeAll("jsn: Cannot write the output.\n") catch {};
        stderr_writer.interface.flush() catch {};
        std.process.exit(1);
    };
    try stderr_writer.interface.flush();
    std.process.exit(exit_code);
}

//
// The text run prints when the arguments are wrong.
//
pub const usage_text =
    \\Usage: jsn [--parallel <count>] [--target <target>] [--timings] <source.js> <executable>
    \\       jsn --parse <source.js>
    \\Compiles the JavaScript program whose entry module is <source.js> into the executable
    \\<executable>, or with --parse prints the syntax tree of <source.js>.
    \\<target> is the platform to write it for: x86_64-linux, aarch64-linux, x86_64-macos,
    \\aarch64-macos or x86_64-windows. The default is the platform jsn runs on.
    \\--timings prints how long each stage of the compile took on standard error.
    \\
;

//
// Compiles the program whose entry file the arguments name into the executable they name, both
// relative to `directory`, reading the files it imports from `directory` too and linking in the
// runtime library file for the target's processor, which `runtime_library_paths` locates, or
// with --parse prints the syntax tree of the file they name to `stdout`. When they ask for
// timings, it prints the time of each stage on `stderr` after writing the executable. `gpa`
// must be safe to use from several threads, because the compiler loads files in parallel.
// Returns the exit code for the process: 0 on success, 1 when a file cannot be read or written
// or the program has an error, and 2 when the arguments are wrong. Each problem is reported on
// `stderr`.
//
pub fn run(
    io: std.Io,
    gpa: Allocator,
    directory: std.Io.Dir,
    runtime_library_paths: *const RuntimeLibraryPaths,
    arguments: []const [:0]const u8,
    stdout: *std.Io.Writer,
    stderr: *std.Io.Writer,
) (Allocator.Error || std.Io.Writer.Error)!u8 {
    var run_arguments: RunArguments = undefined;
    __run_parse_arguments(arguments, &run_arguments) catch |err| {
        switch (err) {
            error.WrongArgumentCount => {},
            error.InvalidParallelCount => {
                try stderr.print("jsn: '--parallel' takes a whole number from 1 to {d}.\n", .{
                    compiler.parallel_max,
                });
            },
            error.InvalidTarget => {
                try stderr.writeAll("jsn: '--target' takes one of the targets below.\n");
            },
        }
        try stderr.writeAll(usage_text);
        return 2;
    };

    const disk_file_opener: RunDiskFileOpener = .{
        .io = io,
        .directory = directory,
    };
    if (run_arguments.is_parse) {
        const source_path = run_arguments.source_path;
        return __run_print_syntax_tree(gpa, &disk_file_opener, source_path, stdout, stderr);
    }

    //
    // The clock starts after the arguments are read, so the load stage covers the compile from its
    // first step, reading the runtime library file included.
    //
    var stage_clock: stage_clock_module.StageClock = undefined;
    stage_clock_module.init_stage_clock(&stage_clock, io);
    const used_stage_clock: ?*stage_clock_module.StageClock = if (run_arguments.timings)
        &stage_clock
    else
        null;

    //
    // Only the target processor's runtime library is read and linked into the generated binary.
    // The compiler holds no runtime of its own, so a library file that cannot be read ends the
    // compile with the path it looked for.
    //
    const processor = target_module.target_processor(run_arguments.target);
    var explicit_library_path: ?[]const u8 = runtime_library_paths.x86_64;
    if (processor == .aarch64) {
        explicit_library_path = runtime_library_paths.aarch64;
    }
    const library_path = __run_runtime_library_path(
        gpa,
        io,
        explicit_library_path,
        processor,
    ) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.ExecutablePathUnknown => {
            try stderr.writeAll(
                "jsn: Cannot find the folder jsn is in, so it cannot find its runtime " ++
                    "library. Run the jsn zig build installed in its bin folder, with the " ++
                    "runtime library files in the lib folder beside it.\n",
            );
            return 1;
        },
    };
    defer gpa.free(library_path);
    const library_bytes = __run_read_runtime_library(gpa, io, library_path) catch |err| {
        switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {
                try __run_report_runtime_library_unreadable(stderr, library_path, @errorName(err));
                return 1;
            },
        }
    };
    defer gpa.free(library_bytes);
    var image: RuntimeImage = undefined;
    runtime_image.read_runtime_image(gpa, library_bytes, &image) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidRuntimeImage => {
            try __run_report_runtime_library_invalid(stderr, library_path, processor);
            return 1;
        },
    };
    defer runtime_image.free_runtime_image(gpa, &image);
    if (image.processor != processor) {
        try __run_report_runtime_library_invalid(stderr, library_path, processor);
        return 1;
    }
    const library_file = std.Io.Dir.cwd().openFile(io, library_path, .{}) catch |err| {
        try __run_report_runtime_library_unreadable(stderr, library_path, @errorName(err));
        return 1;
    };
    defer library_file.close(io);
    var library_source_context: RuntimeLibrarySource = .{ .io = io, .file = library_file };
    var library_source: executable_module.Source = .{
        .base = library_bytes.ptr,
        .context = &library_source_context,
        .read_at = __run_read_library_at,
    };
    image.source = &library_source;

    var base_buffer: [std.fs.max_path_bytes]u8 = undefined;
    const base_directory = base_directory_of(io, directory, &base_buffer);

    var executable_file: RunExecutableFile = .{
        .io = io,
        .directory = directory,
        .path = run_arguments.executable_path,
        .stage_clock = used_stage_clock,
        .failure = null,
    };
    var error_report: compiler.ErrorReport = undefined;
    compiler.compile(
        gpa,
        io,
        run_arguments.source_path,
        .{
            .context = &disk_file_opener,
            .open_file = __run_open_file_callback,
            .close_file = __run_close_file_callback,
        },
        .{
            .parallel = run_arguments.parallel,
            .target = run_arguments.target,
            .runtime = &image,
            .stage_clock = used_stage_clock,
            .module_rules = .node,
            //
            // The process exits once run returns, so it leaves the modules' memory to the
            // operating system. The unit tests call run too and free it, to find leaks.
            //
            .frees_modules = builtin.is_test,
            .base_directory = base_directory,
        },
        .{
            .context = &executable_file,
            .write_executable = __run_write_executable_callback,
        },
        &error_report,
    ) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.EntryFileNotFound => {
            try __run_report_entry_file(stderr, run_arguments.source_path, "FileNotFound");
            return 1;
        },
        error.EntryFileUnreadable => {
            try __run_report_entry_file(stderr, run_arguments.source_path, "FileUnreadable");
            return 1;
        },
        error.InvalidSyntax, error.InvalidProgram => {
            defer compiler.free_error_report(gpa, &error_report);
            try stderr.print("{s}:{d}:{d}: {s}\n", .{
                error_report.module_path,
                error_report.location.line,
                error_report.location.column,
                error_report.message,
            });
            return 1;
        },
        error.OutputFailed => {
            const failure = executable_file.failure orelse unreachable;
            try stderr.print(
                "jsn: Cannot write '{s}': {s}. Check that its directory exists and can be " ++
                    "written.\n",
                .{
                    run_arguments.executable_path,
                    @errorName(failure),
                },
            );
            return 1;
        },
    };
    //
    // compile writes the executable through __run_write_executable_callback before it frees the
    // modules and stops the workers, so the free stage takes the rest of its time.
    //
    stage_clock_module.mark_stage_done(used_stage_clock, .free);
    if (run_arguments.timings) {
        try stage_clock_module.write_stage_timings(&stage_clock, run_arguments.target, stderr);
    }
    return 0;
}

//
// Returns the file name of the runtime library for `processor`, as zig build installs it in
// the lib folder beside the compiler: jsn-runtime-x86_64 or jsn-runtime-aarch64.
//
pub fn runtime_library_file_name(processor: target_module.Processor) []const u8 {
    const name: []const u8 = switch (processor) {
        .x86_64 => "jsn-runtime-x86_64",
        .aarch64 => "jsn-runtime-aarch64",
    };
    assert(std.mem.startsWith(u8, name, "jsn-runtime-"));
    assert(std.mem.endsWith(u8, name, @tagName(processor)));
    return name;
}

//
// Why __run_runtime_library_path could not give the path of a runtime library file.
//
pub const RuntimeLibraryPathError = Allocator.Error || error{
    //
    // The folder the compiler executable is in cannot be found, so the lib folder beside it
    // cannot be named either.
    //
    ExecutablePathUnknown,
};

//
// Returns the path of the runtime library file for `processor`, owned by the caller, who frees
// it with `gpa`: `explicit_path` when the caller gives one, as the unit tests do, and otherwise
// the file of that name in the lib folder beside the bin folder this executable is in, so the
// compiler finds its runtime library from any working directory and at any install prefix.
//
pub fn __run_runtime_library_path(
    gpa: Allocator,
    io: std.Io,
    explicit_path: ?[]const u8,
    processor: target_module.Processor,
) RuntimeLibraryPathError![]u8 {
    if (explicit_path) |path| {
        assert(path.len > 0);
        const copy = try gpa.dupe(u8, path);
        assert(copy.len == path.len);
        return copy;
    }
    const executable_directory = std.process.executableDirPathAlloc(io, gpa) catch |err| {
        switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return error.ExecutablePathUnknown,
        }
    };
    defer gpa.free(executable_directory);
    assert(executable_directory.len > 0);
    return __run_runtime_library_path_in(gpa, executable_directory, processor);
}

//
// Returns the path of the runtime library file for `processor` in the lib folder beside
// `executable_directory`, the bin folder the compiler is in, owned by the caller, who frees it
// with `gpa`.
//
pub fn __run_runtime_library_path_in(
    gpa: Allocator,
    executable_directory: []const u8,
    processor: target_module.Processor,
) Allocator.Error![]u8 {
    assert(executable_directory.len > 0);
    const name = runtime_library_file_name(processor);
    assert(name.len > 0);
    const path = try std.fs.path.join(gpa, &.{
        executable_directory,
        "..",
        "lib",
        name,
    });
    assert(std.mem.endsWith(u8, path, name));
    assert(path.len > executable_directory.len);
    return path;
}

//
// The most bytes __run_read_runtime_library reads for a runtime library file: far above the
// few mebibytes a library file holds, so a file that is not a runtime library is refused
// before it fills memory.
//
pub const runtime_library_size_max: u32 = 256 * 1024 * 1024;

//
// Reads the runtime library file at `path`, an absolute path or one relative to the working
// directory, and returns a buffer of its size, owned by the caller, who frees it with `gpa`. The
// image read from the bytes borrows them, so they stay alive until the compile has linked the
// library into the generated binary. The bytes of the machine code segments are left unread,
// because the linker copies them from the file as it writes the executable, so the compiler's
// memory does not grow with the runtime library's code; a file that is not an ELF image is read
// whole.
//
pub fn __run_read_runtime_library(
    gpa: Allocator,
    io: std.Io,
    path: []const u8,
) (std.Io.File.OpenError || std.Io.File.ReadPositionalError || std.Io.File.LengthError || error{ OutOfMemory, FileTooBig, EndOfStream })![]u8 {
    assert(path.len > 0);
    assert(runtime_library_size_max > 0);
    const file = try std.Io.Dir.cwd().openFile(io, path, .{});
    defer file.close(io);
    const size = try file.length(io);
    if (size > runtime_library_size_max) {
        return error.FileTooBig;
    }
    const bytes = try gpa.alloc(u8, @intCast(size));
    errdefer gpa.free(bytes);
    var skipped: [8]Range = undefined;
    const skip_count = try __run_machine_code_ranges(io, file, bytes, &skipped);
    var offset: u64 = 0;
    for (skipped[0..skip_count]) |range| {
        try __run_read_range(io, file, bytes, offset, range.start);
        offset = @max(offset, range.end);
    }
    try __run_read_range(io, file, bytes, offset, bytes.len);
    assert(bytes.len <= runtime_library_size_max);
    return bytes;
}

//
// A span of file offsets, from `start` up to `end`.
//
pub const Range = struct { start: u64, end: u64 };

//
// Reads the ELF header and program headers of the runtime library into `bytes` and lists the
// file spans of its machine code segments in `ranges`, in file order, returning how many. A
// file that is not a 64-bit ELF image, or holds more such segments than `ranges` holds, lists
// none, so it is read whole.
//
pub fn __run_machine_code_ranges(
    io: std.Io,
    file: std.Io.File,
    bytes: []u8,
    ranges: []Range,
) (std.Io.File.ReadPositionalError || error{EndOfStream})!usize {
    const header_size = @sizeOf(std.elf.Elf64.Ehdr);
    if (bytes.len < header_size) {
        return 0;
    }
    try __run_read_range(io, file, bytes, 0, header_size);
    if (!std.mem.eql(u8, bytes[0..4], std.elf.MAGIC) or bytes[std.elf.EI.CLASS] != std.elf.ELFCLASS64) {
        return 0;
    }
    const header = std.mem.bytesToValue(std.elf.Elf64.Ehdr, bytes[0..header_size]);
    const entry_size: u64 = @sizeOf(std.elf.Elf64.Phdr);
    const table_end = header.phoff + entry_size * header.phnum;
    if (header.phentsize != entry_size or table_end > bytes.len) {
        return 0;
    }
    try __run_read_range(io, file, bytes, header.phoff, table_end);
    var count: usize = 0;
    var index: u64 = 0;
    while (index < header.phnum) : (index += 1) {
        const at = header.phoff + index * entry_size;
        const program = std.mem.bytesToValue(std.elf.Elf64.Phdr, bytes[at..][0..entry_size]);
        const is_code = program.type == .LOAD and program.flags.X;
        if (!is_code or program.filesz == 0) {
            continue;
        }
        const end = program.offset + program.filesz;
        // Code that overlaps the headers, or a span out of order or out of the file, is read.
        if (program.offset < table_end or end > bytes.len or count == ranges.len) {
            return 0;
        }
        if (count > 0 and program.offset < ranges[count - 1].end) {
            return 0;
        }
        ranges[count] = .{ .start = program.offset, .end = end };
        count += 1;
    }
    return count;
}

//
// Reads the file's bytes from `start` up to `end` into the same span of `bytes`.
//
pub fn __run_read_range(
    io: std.Io,
    file: std.Io.File,
    bytes: []u8,
    start: u64,
    end: u64,
) (std.Io.File.ReadPositionalError || error{EndOfStream})!void {
    if (end <= start) {
        return;
    }
    const target = bytes[@intCast(start)..@intCast(end)];
    const read = try file.readPositionalAll(io, target, start);
    if (read != target.len) {
        return error.EndOfStream;
    }
}

//
// The runtime library file the linker copies machine code from as it writes the executable:
// the file, open for reading, and the io it is read through.
//
pub const RuntimeLibrarySource = struct {
    io: std.Io,
    file: std.Io.File,
};

//
// Reads `buffer.len` bytes of the runtime library from `offset`, for executable.Source; false
// when the file gives fewer.
//
pub fn __run_read_library_at(context: *anyopaque, offset: u64, buffer: []u8) bool {
    const library: *RuntimeLibrarySource = @ptrCast(@alignCast(context));
    const read = library.file.readPositionalAll(library.io, buffer, offset) catch return false;
    return read == buffer.len;
}

//
// Prints on `stderr` that the runtime library file at `path` cannot be read, and why, naming
// where the file belongs so the person can put it back or rebuild jsn.
//
pub fn __run_report_runtime_library_unreadable(
    stderr: *std.Io.Writer,
    path: []const u8,
    reason: []const u8,
) std.Io.Writer.Error!void {
    assert(path.len > 0);
    assert(reason.len > 0);
    try stderr.print(
        "jsn: Cannot read the runtime library '{s}': {s}. The runtime library files belong " ++
            "in the lib folder beside the bin folder jsn is in; check that the file exists " ++
            "and can be read, or rebuild jsn with zig build.\n",
        .{
            path,
            reason,
        },
    );
}

//
// Prints on `stderr` that the file at `path` is not a runtime library for `processor`, which
// only a file put there by something other than zig build gives.
//
pub fn __run_report_runtime_library_invalid(
    stderr: *std.Io.Writer,
    path: []const u8,
    processor: target_module.Processor,
) std.Io.Writer.Error!void {
    assert(path.len > 0);
    assert(runtime_library_file_name(processor).len > 0);
    try stderr.print(
        "jsn: The runtime library '{s}' is not a runtime library for {s}. Rebuild jsn with " ++
            "zig build, which writes the runtime library files beside the compiler.\n",
        .{
            path,
            @tagName(processor),
        },
    );
}

//
// The executable file run writes, which __run_write_executable_callback creates once the program
// has compiled, so a failed compile leaves no file behind.
//
pub const RunExecutableFile = struct {
    //
    // The Io run was given, which every file access needs.
    //
    io: std.Io,

    //
    // The directory the path is relative to.
    //
    directory: std.Io.Dir,

    //
    // The path of the executable.
    //
    path: []const u8,

    //
    // The clock to mark the free and write stages done on, when run times the compile.
    //
    stage_clock: ?*stage_clock_module.StageClock,

    //
    // Why the file could not be written, once __run_write_executable_callback has failed.
    //
    failure: ?anyerror,
};

//
// The size of the buffer __run_write_executable_callback streams the executable through: large
// enough that writing the file takes few system calls.
//
pub const write_buffer_size: u32 = 64 * 1024;

//
// Creates the file the RunExecutableFile `context` points at, executable by its owner and the
// others who may read it, deleting any file already there first, and streams the parts of
// `executable` into it, as the ExecutableOutput run gives the compiler. write_executable hands the
// writer at most executable_module.write_chunk_length bytes at once, so no single write to the file
// is large enough to be slow on Windows. Marks the free and write stages done on the file's stage
// clock when run times the compile. On a failure it records the reason in the RunExecutableFile and
// returns error.OutputFailed.
//
pub fn __run_write_executable_callback(
    context: *anyopaque,
    executable: *const Executable,
) compiler.OutputError!void {
    assert(executable.size > 0);

    const executable_file: *RunExecutableFile = @ptrCast(@alignCast(context));
    const io = executable_file.io;
    assert(executable_file.failure == null);
    //
    // The time since the generate stage ended went on freeing the linker's lists.
    //
    stage_clock_module.mark_stage_done(executable_file.stage_clock, .free);
    //
    // An executable already at the path is deleted, not truncated, so the new one is a new file.
    // ext4 writes a truncated file's new data to disk when it is closed, which made the close of
    // a 100 MiB executable take from 0.03 s to over 1 s on the CI runners, and macOS keeps the
    // code signature of a file it has run, so a signed executable rewritten in place can be killed
    // when it starts. When the delete fails, for a missing file or any other reason, creating the
    // file below still truncates it or reports why it cannot.
    //
    executable_file.directory.deleteFile(io, executable_file.path) catch {};
    const file = executable_file.directory.createFile(io, executable_file.path, .{
        .permissions = .executable_file,
    }) catch |err| {
        executable_file.failure = err;
        return error.OutputFailed;
    };
    defer file.close(io);

    var buffer: [write_buffer_size]u8 = undefined;
    var file_writer = file.writer(io, &buffer);
    executable_module.write_executable(executable, &file_writer.interface) catch {
        executable_file.failure = file_writer.err orelse error.WriteFailed;
        return error.OutputFailed;
    };
    file_writer.interface.flush() catch {
        executable_file.failure = file_writer.err orelse error.WriteFailed;
        return error.OutputFailed;
    };
    stage_clock_module.mark_stage_done(executable_file.stage_clock, .write);
}

//
// Prints on `stderr` that the entry file at `source_path` cannot be loaded, and why, so run
// reports both ways an entry file fails in the same words.
//
pub fn __run_report_entry_file(
    stderr: *std.Io.Writer,
    source_path: []const u8,
    reason: []const u8,
) std.Io.Writer.Error!void {
    assert(source_path.len > 0);
    assert(reason.len > 0);

    try stderr.print(
        "jsn: Cannot read '{s}': {s}. Check that the file exists and can be read.\n",
        .{
            source_path,
            reason,
        },
    );
}

//
// Prints the syntax tree of the file at `source_path` to `stdout`, opening it through
// `disk_file_opener`, for `jsn --parse`. Returns the exit code: 0 when the file parses, and 1
// when it cannot be read or breaks the grammar, which it reports on `stderr` as
// `<file>:<line>:<column>: <message>`.
//
pub fn __run_print_syntax_tree(
    gpa: Allocator,
    disk_file_opener: *const RunDiskFileOpener,
    source_path: []const u8,
    stdout: *std.Io.Writer,
    stderr: *std.Io.Writer,
) (Allocator.Error || std.Io.Writer.Error)!u8 {
    assert(source_path.len > 0);

    var buffer: [compiler.read_buffer_size]u8 = undefined;
    const context: *const anyopaque = disk_file_opener;
    const reader = __run_open_file_callback(context, gpa, source_path, &buffer) catch |err| {
        switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.FileNotFound => {
                try __run_report_entry_file(stderr, source_path, "FileNotFound");
            },
            error.FileUnreadable => {
                try __run_report_entry_file(stderr, source_path, "FileUnreadable");
            },
        }
        return 1;
    };
    defer __run_close_file_callback(disk_file_opener, gpa, reader);

    var diagnostic: diagnostic_module.Diagnostic = undefined;
    syntax_tree_printer.print_module(gpa, reader, stdout, &diagnostic) catch |err| {
        switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.WriteFailed => return error.WriteFailed,
            error.ReadFailed => {
                try __run_report_entry_file(stderr, source_path, "FileUnreadable");
            },
            error.InvalidSyntax => {
                try stderr.print("{s}:{d}:{d}: {s}\n", .{
                    source_path,
                    diagnostic.location.line,
                    diagnostic.location.column,
                    diagnostic.message,
                });
            },
        }
        return 1;
    };
    return 0;
}

//
// What the command line asks run to do.
//
pub const RunArguments = struct {
    //
    // The path of the entry file.
    //
    source_path: []const u8,

    //
    // The path to write the executable to.
    //
    executable_path: []const u8,

    //
    // The most files to load at once.
    //
    parallel: u32,

    //
    // The platform to write the executable for.
    //
    target: target_module.Target,

    //
    // Whether the command line is `--parse <source.js>`, which prints the syntax tree of the file
    // instead of compiling it.
    //
    is_parse: bool,

    //
    // Whether to print the time of each stage of the compile.
    //
    timings: bool,
};

//
// Why __run_parse_arguments could not make sense of the command line.
//
pub const ArgumentError = error{
    //
    // The command line is not its options, each at most once, followed by two paths.
    //
    WrongArgumentCount,

    //
    // The count after `--parallel` is not a whole number from 1 to compiler.parallel_max.
    //
    InvalidParallelCount,

    //
    // The name after `--target` is not the name of a target.
    //
    InvalidTarget,
};

//
// Reads `arguments`, the program name then `[--parallel <count>] [--target <target>] [--timings]
// <source.js> <executable>`, with the options in any order, or `--parse <source.js>`, into
// `run_arguments`, so run knows what to do, or returns why the command line is wrong.
//
pub fn __run_parse_arguments(
    arguments: []const [:0]const u8,
    run_arguments: *RunArguments,
) ArgumentError!void {
    assert(arguments.len >= 1);

    if (arguments.len == 3 and std.mem.eql(u8, arguments[1], "--parse")) {
        run_arguments.* = .{
            .source_path = arguments[2],
            .executable_path = "",
            .parallel = 1,
            .target = target_module.host_target,
            .is_parse = true,
            .timings = false,
        };
        return;
    }
    var parallel: ?u32 = null;
    var target: ?target_module.Target = null;
    var timings = false;

    //
    // There are three options, each at most once, so the loop runs at most three times and stops
    // with two arguments left for the paths. --timings takes one argument and the others take two.
    //
    var index: u32 = 1;
    while (arguments.len - index > 2) {
        assert(index <= 5);
        const option = arguments[index];
        if (std.mem.eql(u8, option, "--timings") and !timings) {
            timings = true;
            index += 1;
            continue;
        }
        const value = arguments[index + 1];
        if (std.mem.eql(u8, option, "--parallel") and parallel == null) {
            parallel = __run_parse_arguments_count(value) orelse {
                return error.InvalidParallelCount;
            };
        } else {
            if (std.mem.eql(u8, option, "--target") and target == null) {
                target = target_module.parse_target_name(value) orelse {
                    return error.InvalidTarget;
                };
            } else {
                return error.WrongArgumentCount;
            }
        }
        index += 2;
    }
    if (arguments.len - index != 2) {
        return error.WrongArgumentCount;
    }
    run_arguments.* = .{
        .source_path = arguments[index],
        .executable_path = arguments[index + 1],
        .parallel = parallel orelse compiler.parallel_default,
        .target = target orelse target_module.host_target,
        .is_parse = false,
        .timings = timings,
    };
    assert(run_arguments.parallel >= 1);
    assert(run_arguments.parallel <= compiler.parallel_max);
}

//
// Reads `text` as a count for `--parallel`: decimal digits only, from 1 to compiler.parallel_max.
// Returns null for anything else, so a sign, a space or an underscore is an error.
//
pub fn __run_parse_arguments_count(text: []const u8) ?u32 {
    if (text.len == 0) {
        return null;
    }
    var count: u32 = 0;
    for (text) |byte| {
        if (!std.ascii.isDigit(byte)) {
            return null;
        }
        count = count * 10 + (byte - '0');
        if (count > compiler.parallel_max) {
            return null;
        }
    }
    if (count == 0) {
        return null;
    }
    assert(count <= compiler.parallel_max);
    return count;
}

//
// Where __run_open_file_callback opens files: the directory run works in, with the Io to read it.
//
pub const RunDiskFileOpener = struct {
    //
    // The Io run was given, which every file access needs.
    //
    io: std.Io,

    //
    // The directory the paths are relative to.
    //
    directory: std.Io.Dir,
};

//
// One file __run_open_file_callback opened, with the reader the compiler streams it through.
//
pub const RunOpenFile = struct {
    //
    // The open file, closed by __run_close_file_callback.
    //
    file: std.Io.File,

    //
    // Reads the file through the buffer the compiler gave.
    //
    reader: std.Io.File.Reader,
};

//
// Opens the file at `path` for the compiler, through the RunDiskFileOpener `context` points at,
// so run can give the compiler a file opener that opens files on disk. Returns the stream of the
// file, reading through `buffer`, or the compiler.OpenFileError that tells the person what is
// wrong with the path.
//
pub fn __run_open_file_callback(
    context: *const anyopaque,
    gpa: Allocator,
    path: []const u8,
    buffer: []u8,
) compiler.OpenFileError!*std.Io.Reader {
    assert(path.len > 0);
    assert(buffer.len > 0);

    const disk_file_opener: *const RunDiskFileOpener = @ptrCast(@alignCast(context));
    const io = disk_file_opener.io;
    const open_file = try gpa.create(RunOpenFile);
    errdefer gpa.destroy(open_file);
    open_file.file = disk_file_opener.directory.openFile(io, path, .{}) catch |err| {
        switch (err) {
            error.FileNotFound => return error.FileNotFound,
            else => return error.FileUnreadable,
        }
    };
    open_file.reader = open_file.file.reader(io, buffer);
    return &open_file.reader.interface;
}

//
// Closes a file __run_open_file_callback opened and frees its RunOpenFile.
//
pub fn __run_close_file_callback(
    context: *const anyopaque,
    gpa: Allocator,
    reader: *std.Io.Reader,
) void {
    const disk_file_opener: *const RunDiskFileOpener = @ptrCast(@alignCast(context));
    const file_reader: *std.Io.File.Reader = @fieldParentPtr("interface", reader);
    const open_file: *RunOpenFile = @fieldParentPtr("reader", file_reader);
    assert(open_file.reader.file.handle == open_file.file.handle);
    open_file.file.close(disk_file_opener.io);
    gpa.destroy(open_file);
}

test {
    _ = @import("main.test.zig");

    //
    // Zig runs only the tests of files the test binary refers to, so this block refers to every
    // module of the compiler.
    //
    _ = aarch64_backend;
    _ = aarch64_encoder;
    _ = chunked_reader;
    _ = compiler;
    _ = diagnostic_module;
    _ = elf_header;
    _ = executable_module;
    _ = ir;
    _ = linker;
    _ = lower_builder;
    _ = lower_classes;
    _ = lower_context;
    _ = lower_expressions;
    _ = lower_functions;
    _ = lower_iteration;
    _ = lower_module;
    _ = lower_patterns;
    _ = lower_references;
    _ = lower_statements;
    _ = machine_code;
    _ = macho_code_signature;
    _ = macho_file;
    _ = measure;
    _ = module_linker;
    _ = node_modules;
    _ = os_imports;
    _ = parse_classes;
    _ = parse_control_flow;
    _ = parse_functions;
    _ = parse_member_call;
    _ = parse_modules;
    _ = parse_operators;
    _ = parse_patterns;
    _ = parse_primary;
    _ = parse_scopes;
    _ = parse_statements;
    _ = parser;
    _ = pe_file;
    _ = runtime_image;
    _ = scope_analysis;
    _ = stage_clock_module;
    _ = startup_stub;
    _ = syntax_tree;
    _ = syntax_tree_printer;
    _ = target_module;
    _ = tokenizer;
    _ = ts_parse_classes;
    _ = ts_parse_control_flow;
    _ = ts_parse_functions;
    _ = ts_parse_member_call;
    _ = ts_parse_modules;
    _ = ts_parse_operators;
    _ = ts_parse_patterns;
    _ = ts_parse_primary;
    _ = ts_parse_scopes;
    _ = ts_parse_statements;
    _ = ts_parse_type_declarations;
    _ = ts_parse_ambient;
    _ = ts_parse_auto_accessors;
    _ = ts_build_nodes;
    _ = ts_parse_enums;
    _ = ts_parse_namespaces;
    _ = ts_parse_parameter_properties;
    _ = ts_parse_type_arguments;
    _ = ts_parse_import_aliases;
    _ = ts_parse_decorators;
    _ = ts_parse_jsx;
    _ = ts_parse_types;
    _ = ts_parser;
    _ = worker_allocator;
    _ = x86_64_backend;
    _ = x86_64_encoder;
}

//
// Returns the absolute path of `directory`, written into `buffer`, which gives each module its
// absolute path in the executable and lets the module resolver look above the directory. The
// current directory has no path of its own to look up, so for it the process's current path is
// used. A Windows path is not a POSIX path, so on Windows, or when neither path is known, it
// returns null and the paths stay relative.
//
pub fn base_directory_of(io: std.Io, directory: std.Io.Dir, buffer: []u8) ?[]const u8 {
    if (builtin.os.tag == .windows) {
        return null;
    }
    if (directory.realPath(io, buffer)) |length| {
        return buffer[0..length];
    } else |_| {}
    if (std.process.currentPath(io, buffer)) |length| {
        return buffer[0..length];
    } else |_| {}
    return null;
}
