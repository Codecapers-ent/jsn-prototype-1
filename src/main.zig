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
const module_resolver = @import("lib/module-resolver.zig");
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
const runtime_pack = @import("lib/runtime-pack.zig");
const runtime_libraries = @import("runtime_libraries");
const scope_analysis = @import("lib/scope-analysis.zig");
const stack_guard = @import("lib/stack-guard.zig");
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
// The runtime library of each processor that run links into the executables it writes: the
// bytes of the position-independent ELF image build.zig compiles from src/runtime for that
// processor. The compiler carries both inside itself, in runtime-libraries.zig, so it is one
// self-contained file that compiles for every target with nothing beside it (see CLAUDE.md).
// The unit tests give run the same bytes, or bytes of their own.
//
pub const RuntimeLibraries = struct {
    //
    // The x86_64 library, for x86_64-linux, x86_64-macos and x86_64-windows.
    //
    x86_64: []const u8,

    //
    // The aarch64 library, for aarch64-linux and aarch64-macos.
    //
    aarch64: []const u8,
};

//
// The runtime libraries built into the compiler, which the jsn command links into the
// executables it writes.
//
pub const built_in_runtime_libraries: RuntimeLibraries = .{
    .x86_64 = runtime_libraries.x86_64,
    .aarch64 = runtime_libraries.aarch64,
};

//
// Runs the jsn command with the process's arguments in the current directory, then exits with the
// code run returns. All the work is in run, so the unit tests can call it. Standard output has a
// large buffer, because --parse writes a line for every node of the syntax tree.
//
pub fn main(init: std.process.Init) !void {
    stack_guard.begin(stack_guard.compiler_stack_size);

    //
    // init.io gives its threads a smaller stack than the workers need.
    //
    var threaded: std.Io.Threaded = .init(init.gpa, .{
        .stack_size = stack_guard.compiler_stack_size,
        .environ = init.minimal.environ,
    });
    defer threaded.deinit();
    const io = threaded.io();
    const arguments = try init.minimal.args.toSlice(init.arena.allocator());
    var stderr_buffer: [1024]u8 = undefined;
    var stderr_writer = std.Io.File.stderr().writer(io, &stderr_buffer);
    var stdout_buffer: [64 * 1024]u8 = undefined;
    var stdout_writer = std.Io.File.stdout().writer(io, &stdout_buffer);
    const exit_code = run(
        io,
        init.gpa,
        std.Io.Dir.cwd(),
        &built_in_runtime_libraries,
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
    \\Usage: jsn [--parallel <count>] [--target <target>] [--timings] [--runtime-parts] <source.js> <executable>
    \\       jsn --parse <source.js>
    \\Compiles the JavaScript program whose entry module is <source.js> into the executable
    \\<executable>, or with --parse prints the syntax tree of <source.js>.
    \\<target> is the platform to write it for: x86_64-linux, aarch64-linux, x86_64-macos,
    \\aarch64-macos or x86_64-windows. The default is the platform jsn runs on.
    \\--timings prints how long each stage of the compile took on standard error.
    \\--runtime-parts prints each part of the runtime the executable holds, with its size and
    \\why it is there, on standard output.
    \\
;

//
// Compiles the program whose entry file the arguments name into the executable they name, both
// relative to `directory`, reading the files it imports from `directory` too and linking in the
// runtime library of the target's processor from `libraries`, or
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
    libraries: *const RuntimeLibraries,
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
            error.EmptyPath => {
                try stderr.writeAll("jsn: a path on the command line is empty.\n");
            },
        }
        try stderr.writeAll(usage_text);
        return 2;
    };

    var disk_file_opener: RunDiskFileOpener = .{
        .io = io,
        .directory = directory,
    };
    var plain_folders: PlainFolders = .{ .arena = .init(std.heap.page_allocator) };
    defer plain_folders.arena.deinit();
    disk_file_opener.plain_folders = &plain_folders;
    if (run_arguments.is_parse) {
        const source_path = run_arguments.source_path;
        return __run_print_syntax_tree(gpa, &disk_file_opener, source_path, stdout, stderr);
    }

    //
    // The clock starts after the arguments are read, so the load stage covers the compile from its
    // first step, reading the runtime library included.
    //
    var stage_clock: stage_clock_module.StageClock = undefined;
    stage_clock_module.init_stage_clock(&stage_clock, io);
    const used_stage_clock: ?*stage_clock_module.StageClock = if (run_arguments.timings)
        &stage_clock
    else
        null;

    //
    // Only the target processor's runtime library is read and linked into the generated binary.
    // The library is a runtime package in the compiler's own file, which the image borrows; the
    // linker keeps only the parts of it the program reaches and copies their machine code from it
    // as it writes the executable (docs/tree-shaking.md).
    //
    const processor = target_module.target_processor(run_arguments.target);
    const library_bytes = __run_runtime_library_of(libraries, processor);
    var pack: runtime_pack.RuntimePack = undefined;
    runtime_pack.read_runtime_pack(library_bytes, &pack) catch {
        try __run_report_runtime_library_invalid(stderr, processor);
        return 1;
    };
    if (pack.processor != processor) {
        try __run_report_runtime_library_invalid(stderr, processor);
        return 1;
    }
    const image = runtime_image.from_pack(&pack);

    var base_buffer: [std.fs.max_path_bytes]u8 = undefined;
    const base_directory = base_directory_of(io, directory, &base_buffer);
    disk_file_opener.base_directory = base_directory;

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
            .real_path = __run_real_path_callback,
        },
        .{
            .parallel = run_arguments.parallel,
            .target = run_arguments.target,
            .runtime = &image,
            .stage_clock = used_stage_clock,
            .runtime_parts = if (run_arguments.runtime_parts) stdout else null,
            .module_rules = .node,
            //
            // The process exits once run returns, so it leaves the modules' memory to the
            // operating system. The unit tests call run too and free it, to find leaks.
            //
            .frees_modules = builtin.is_test,
            .stack_size = if (builtin.is_test)
                std.Thread.SpawnConfig.default_stack_size
            else
                stack_guard.compiler_stack_size,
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
// Returns the runtime library of `processor` from `libraries`.
//
pub fn __run_runtime_library_of(libraries: *const RuntimeLibraries, processor: target_module.Processor) []const u8 {
    const bytes = switch (processor) {
        .x86_64 => libraries.x86_64,
        .aarch64 => libraries.aarch64,
    };
    assert(bytes.len > 0);
    return bytes;
}

//
// Prints on `stderr` that the runtime library built into jsn for `processor` is not a runtime
// library for it, which only a build of jsn gone wrong gives.
//
pub fn __run_report_runtime_library_invalid(
    stderr: *std.Io.Writer,
    processor: target_module.Processor,
) std.Io.Writer.Error!void {
    try stderr.print(
        "jsn: The runtime library built into jsn for {s} is not a runtime library for {s}. " ++
            "Rebuild jsn with zig build.\n",
        .{
            @tagName(processor),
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
            error.OutOfMemory => {
                const location = stack_guard.take_exhausted() orelse return error.OutOfMemory;
                try stderr.print("{s}:{d}:{d}: {s}\n", .{
                    source_path,
                    location.line,
                    location.column,
                    stack_guard.message,
                });
            },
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

    //
    // Whether to print the runtime parts the executable holds and why each is there.
    //
    runtime_parts: bool = false,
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
    // A source or executable path is empty, which names no file, so it is refused here rather
    // than reaching code that reads or writes a path.
    //
    EmptyPath,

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
        if (arguments[2].len == 0) {
            return error.EmptyPath;
        }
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
    var runtime_parts = false;

    //
    // There are four options, each at most once, so the loop runs at most four times and stops
    // with two arguments left for the paths. --timings and --runtime-parts take one argument and
    // the others take two.
    //
    var index: u32 = 1;
    while (arguments.len - index > 2) {
        assert(index <= 6);
        const option = arguments[index];
        if (std.mem.eql(u8, option, "--timings") and !timings) {
            timings = true;
            index += 1;
            continue;
        }
        if (std.mem.eql(u8, option, "--runtime-parts") and !runtime_parts) {
            runtime_parts = true;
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
    if (arguments[index].len == 0 or arguments[index + 1].len == 0) {
        return error.EmptyPath;
    }
    run_arguments.* = .{
        .source_path = arguments[index],
        .executable_path = arguments[index + 1],
        .parallel = parallel orelse compiler.parallel_default,
        .target = target orelse target_module.host_target,
        .is_parse = false,
        .timings = timings,
        .runtime_parts = runtime_parts,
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

    //
    // The absolute path of the directory, or null when it is not known.
    //
    base_directory: ?[]const u8 = null,

    //
    // The folders found to be no links, or null to look at every folder of every path.
    //
    plain_folders: ?*PlainFolders = null,
};

//
// The folders follow_links has found to be no links, so it asks the system about each one once, as
// node's fs.realpathSync does with the cache its loaders give it. The compiler's workers share it.
//
pub const PlainFolders = struct {
    //
    // Holds the paths and the table.
    //
    arena: std.heap.ArenaAllocator,

    //
    // The absolute path of each folder.
    //
    paths: std.StringHashMapUnmanaged(void) = .empty,

    //
    // Held while the table is read or changed.
    //
    mutex: std.Io.Mutex = .init,
};

//
// Returns whether `folders` holds `path`.
//
pub fn is_plain_folder(io: std.Io, folders: *PlainFolders, path: []const u8) bool {
    folders.mutex.lockUncancelable(io);
    defer folders.mutex.unlock(io);
    return folders.paths.contains(path);
}

//
// Adds `path` to `folders`. When there is no memory for it, the folder is looked at again.
//
pub fn add_plain_folder(io: std.Io, folders: *PlainFolders, path: []const u8) void {
    folders.mutex.lockUncancelable(io);
    defer folders.mutex.unlock(io);
    const gpa = folders.arena.allocator();
    const owned = gpa.dupe(u8, path) catch return;
    folders.paths.put(gpa, owned, {}) catch return;
}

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
// Returns the path of the file the symbolic links in `path` lead to, for the compiler, through the
// RunDiskFileOpener `context` points at: an absolute path for an absolute one, and otherwise a path
// relative to its directory. Returns null when `path` goes through no link, nothing is there, or
// the directory's own path is not known. The caller owns the result.
//
pub fn __run_real_path_callback(
    context: *const anyopaque,
    gpa: Allocator,
    path: []const u8,
) Allocator.Error!?[]u8 {
    assert(path.len > 0);

    const disk_file_opener: *const RunDiskFileOpener = @ptrCast(@alignCast(context));
    const base_directory = disk_file_opener.base_directory orelse return null;
    var buffer: [std.fs.max_path_bytes]u8 = undefined;
    const windows = module_resolver.on_windows;
    const absolute = try module_resolver.resolve_path(gpa, windows, base_directory, path);
    defer gpa.free(absolute);
    const real = if (windows)
        follow_links(disk_file_opener.io, windows, absolute, disk_file_opener.plain_folders, &buffer) orelse return null
    else
        buffer[0 .. disk_file_opener.directory.realPathFile(disk_file_opener.io, path, &buffer) catch return null];
    if (std.mem.eql(u8, absolute, real)) {
        return null;
    }
    const root = module_resolver.root_length(windows, real);
    if (module_resolver.root_length(windows, path) > 0 or
        !std.mem.eql(u8, real[0..root], base_directory[0..module_resolver.root_length(windows, base_directory)]))
    {
        return try gpa.dupe(u8, real);
    }
    return try std.fs.path.relativePosix(gpa, "/", base_directory, real);
}

//
// How many links follow_links follows before it takes the path to go round in a circle, which is
// how many Windows follows.
//
const link_limit = 63;

//
// Returns the path of the file the symbolic links and junctions in the absolute path `path` lead to,
// written into `buffer`, or null when nothing is there. It is the walk of node's fs.realpathSync on
// Windows, which keeps the drive, the short names and the case of `path`, where the system's own
// call does not. It skips the folders `folders` holds, and adds each one it finds to be no link.
//
pub fn follow_links(
    io: std.Io,
    windows: bool,
    path: []const u8,
    folders: ?*PlainFolders,
    buffer: *[std.fs.max_path_bytes]u8,
) ?[]const u8 {
    if (path.len > buffer.len) {
        return null;
    }
    @memcpy(buffer[0..path.len], path);
    var length = path.len;
    var link_count: u32 = 0;
    var position = module_resolver.root_length(windows, path);
    while (position < length) {
        const end = std.mem.indexOfScalarPos(u8, buffer[0..length], position, '/') orelse length;
        const known_folders = if (end < length) folders else null;
        if (known_folders) |known| {
            if (is_plain_folder(io, known, buffer[0..end])) {
                position = end + 1;
                continue;
            }
        }
        var target_buffer: [std.fs.max_path_bytes]u8 = undefined;
        const target_length = std.Io.Dir.cwd().readLink(io, buffer[0..end], &target_buffer) catch |err| switch (err) {
            error.NotLink, error.UnsupportedReparsePointType => {
                if (known_folders) |known| {
                    add_plain_folder(io, known, buffer[0..end]);
                }
                position = end + 1;
                continue;
            },
            else => return null,
        };
        link_count += 1;
        if (link_count > link_limit) {
            return null;
        }
        var memory: [4 * std.fs.max_path_bytes]u8 = undefined;
        var fixed: std.heap.FixedBufferAllocator = .init(&memory);
        const gpa = fixed.allocator();
        const target = module_resolver.slash_path(gpa, windows, target_buffer[0..target_length]) catch return null;
        const directory = module_resolver.dirname(windows, buffer[0..end]) orelse return null;
        const linked = module_resolver.resolve_path(gpa, windows, directory, target) catch return null;
        const rest = if (end == length) "" else buffer[end + 1 .. length];
        const followed = module_resolver.resolve_path(gpa, windows, linked, rest) catch return null;
        if (followed.len > buffer.len) {
            return null;
        }
        @memmove(buffer[0..followed.len], followed);
        length = followed.len;
        position = module_resolver.root_length(windows, followed);
    }
    return buffer[0..length];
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
    _ = runtime_pack;
    _ = @import("lib/runtime-shake.zig");
    _ = @import("lib/runtime-report.zig");
    _ = @import("pack-runtime.zig");
    _ = @import("check-runtime-graph.zig");
    _ = scope_analysis;
    _ = stack_guard;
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
// used. On Windows the path has `/` between its folders, and the path of the current directory is
// the one the process has, since node starts from that one and follows the links in it itself.
// Returns null when neither path is known, and the paths stay relative.
//
pub fn base_directory_of(io: std.Io, directory: std.Io.Dir, buffer: *[std.fs.max_path_bytes]u8) ?[]const u8 {
    if (module_resolver.on_windows) {
        const is_current = directory.handle == std.Io.Dir.cwd().handle;
        const current_length = if (is_current) std.process.currentPath(io, buffer) else directory.realPath(io, buffer);
        const path = buffer[0 .. current_length catch return null];
        std.mem.replaceScalar(u8, path, '\\', '/');
        var typed: [std.fs.max_path_bytes]u8 = undefined;
        @memcpy(typed[0..path.len], path);
        return follow_links(io, true, typed[0..path.len], null, buffer);
    }
    if (directory.realPath(io, buffer)) |length| {
        return buffer[0..length];
    } else |_| {}
    if (std.process.currentPath(io, buffer)) |length| {
        return buffer[0..length];
    } else |_| {}
    return null;
}
