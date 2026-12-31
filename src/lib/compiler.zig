//
// Runs the compiler's stages in order on a JavaScript program: load every module, then link the
// executable. Loading works from a queue of files seeded with the entry file, which only the
// calling thread touches. It sends each file to one of up to `parallel` workers as a message, and
// each worker opens the file through a file opener the caller gives, streams it through the
// tokenizer and the parser with an allocator of its own, lowers the module to IR, makes the
// machine code of its functions and sends back a message with the code and the paths of the files
// it imports, which join the back of the queue. The workers share no memory with each other and
// take no locks. When loading is over, the modules are put in load order, breadth first from the
// entry module, and linked in that order on the calling thread, so the executable is the same
// whatever order the workers finished in. main.zig handles the files on disk and the messages;
// this file handles only streams and the paths it asks the file opener for.
//

const std = @import("std");
const cjs_lexer = @import("cjs-lexer.zig");
const builtin = @import("builtin");
const commonjs = @import("commonjs.zig");
const framed_reader = @import("framed-reader.zig");
const diagnostic_module = @import("diagnostic.zig");
const executable_module = @import("executable.zig");
const linker = @import("linker.zig");
const lower_module = @import("lower-module.zig");
const module_linker = @import("module-linker.zig");
const module_resolver = @import("module-resolver.zig");
const native_module = @import("native-module.zig");
const node_modules = @import("node-modules.zig");
const parser_module = @import("parser.zig");
const runtime_image = @import("runtime-image.zig");
const stack_guard = @import("stack-guard.zig");
const stage_clock_module = @import("stage-clock.zig");
const syntax_tree = @import("syntax-tree.zig");
const target_module = @import("target.zig");
const tokenizer_module = @import("tokenizer.zig");
const ts_parser_module = @import("ts-parser.zig");
const ts_parse_decorators = @import("ts-parse-decorators.zig");
const ts_parse_elision = @import("ts-parse-elision.zig");
const worker_allocator_module = @import("worker-allocator.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const Diagnostic = diagnostic_module.Diagnostic;
const Executable = executable_module.Executable;
const ModuleCode = linker.ModuleCode;
const ModuleDiagnostic = diagnostic_module.ModuleDiagnostic;
const RuntimeImage = runtime_image.RuntimeImage;
const SourceLocation = diagnostic_module.SourceLocation;

//
// How many files compile loads at once when the caller does not say.
//
pub const parallel_default: u32 = 10;

//
// The most files compile loads at once. Each worker has a read buffer and an open file, so the
// limit keeps both small whatever the command line asks for.
//
pub const parallel_max: u32 = 256;

//
// The size of each worker's read buffer. The tokenizer reads every file through one, so this is
// the most of any file in memory at once. It is large enough that a file takes few reads, and
// small enough that the buffer on each worker's stack, whose pages the stack probing of a large
// frame touches, adds little to the compiler's peak memory for each worker.
//
pub const read_buffer_size: u32 = 16 * 1024;

comptime {
    assert(parallel_default >= 1);
    assert(parallel_default <= parallel_max);
    assert(read_buffer_size >= 1);
}

//
// The errors compile returns for a program it cannot compile, after filling in the ErrorReport.
//
pub const CompileError = diagnostic_module.SyntaxError || diagnostic_module.ProgramError;

//
// The errors compile returns when the entry file itself cannot be loaded. There is no import to
// point at, so compile fills in no ErrorReport, and main.zig reports these with the entry path.
//
pub const EntryFileError = error{
    //
    // No file exists at the entry path.
    //
    EntryFileNotFound,

    //
    // The entry file exists but cannot be opened or read to the end.
    //
    EntryFileUnreadable,
};

//
// The errors a file opener returns when it cannot open a file, so the compiler can tell the person
// what went wrong with the module path.
//
pub const OpenFileError = Allocator.Error || error{
    //
    // No file exists at the path.
    //
    FileNotFound,

    //
    // The file exists but cannot be opened, for example because a part of the path is not a
    // directory.
    //
    FileUnreadable,
};

//
// Opens the files of the program for the compiler, as streams. main.zig gives one that opens
// files on disk, and the unit tests give one that serves files from memory, so the compiler is
// tested without touching the disk. Its functions are called from several workers at once.
//
pub const FileOpener = struct {
    //
    // The state the functions need, such as the directory to open files in, passed back to them
    // on every call.
    //
    context: *const anyopaque,

    //
    // Opens the file at `path` and returns a stream of its bytes that reads through `buffer`, or
    // returns why it cannot. A read from the stream that fails returns error.ReadFailed. `path`
    // is relative to the directory the entry path is relative to. The stream stays open until
    // close_file.
    //
    open_file: *const fn (
        context: *const anyopaque,
        gpa: Allocator,
        path: []const u8,
        buffer: []u8,
    ) OpenFileError!*std.Io.Reader,

    //
    // Closes a stream open_file returned and frees what open_file allocated for it.
    //
    close_file: *const fn (
        context: *const anyopaque,
        gpa: Allocator,
        reader: *std.Io.Reader,
    ) void,

    //
    // Returns the path of the file the symbolic links in `path` lead to, in the same form as
    // `path`, so a file reached through a link and through its own path is one module, as in
    // node. Returns null when `path` goes through no link or nothing is there. The caller owns
    // the result. Null for an opener whose files have no links.
    //
    real_path: ?*const fn (
        context: *const anyopaque,
        gpa: Allocator,
        path: []const u8,
    ) Allocator.Error!?[]u8 = null,
};

//
// A compile error ready to print, filled in by compile when it returns a CompileError, so
// main.zig can print `<file>:<line>:<column>: <message>`.
//
pub const ErrorReport = struct {
    //
    // The path of the module the error is in. compile allocates it with the allocator it was given
    // and the caller owns it.
    //
    module_path: []u8,

    //
    // The line and column of the error in the module.
    //
    location: SourceLocation,

    //
    // What is wrong, as a sentence for the person who wrote the program. compile allocates it
    // with the allocator it was given and the caller owns it.
    //
    message: []u8,
};

//
// Frees the path and the message of `error_report`, which compile allocated with `gpa`.
//
pub fn free_error_report(gpa: Allocator, error_report: *ErrorReport) void {
    assert(error_report.module_path.len > 0);
    assert(error_report.message.len > 0);

    gpa.free(error_report.module_path);
    gpa.free(error_report.message);
    error_report.* = undefined;
}

//
// The error compile returns when the ExecutableOutput cannot take the executable.
//
pub const OutputError = error{
    //
    // The output failed. The ExecutableOutput keeps the reason for its caller.
    //
    OutputFailed,
};

//
// Takes the finished executable from compile, so main.zig can stream its parts to a file while
// they still point into the module buffers the workers own, which compile frees when it returns.
//
pub const ExecutableOutput = struct {
    //
    // The state write_executable needs, such as the path to write, passed back to it.
    //
    context: *anyopaque,

    //
    // Writes `executable` out, or returns error.OutputFailed and keeps the reason in `context`.
    //
    write_executable: *const fn (
        context: *anyopaque,
        executable: *const Executable,
    ) OutputError!void,
};

//
// How compile loads and links the program.
//
pub const CompileOptions = struct {
    //
    // The most files to load at once, from 1 to parallel_max.
    //
    parallel: u32 = parallel_default,

    //
    // The platform to write the executable for. The default is the platform the compiler runs on.
    //
    target: target_module.Target = target_module.host_target,

    //
    // The runtime image for the target's processor, which every worker reads to find the runtime
    // functions the generated code calls and the linker places in the executable.
    //
    runtime: *const RuntimeImage,

    //
    // How compile tells a module's format. main.zig asks for Node.js's rules, and the unit tests
    // keep the default.
    //
    module_rules: ModuleRules = .plain,

    //
    // The absolute path of the folder the entry path and every module path are relative to, in
    // the form of a POSIX path, or null when it is not known. With it the resolver looks for
    // node_modules folders and package.json files above that folder too, and the executable gives
    // each module its absolute path, for `import.meta.filename`, `__filename` and the like.
    //
    base_directory: ?[]const u8 = null,

    //
    // The stack of each thread `io` runs concurrent tasks on, which the workers are, in bytes. It
    // bounds how deeply a source file may nest (stack-guard.zig). The default is the size
    // std.Io.Threaded gives a thread by default.
    //
    stack_size: usize = std.Thread.SpawnConfig.default_stack_size,

    //
    // The clock to mark each stage done on, when the caller times the compile. compile marks the
    // load stage (loading, parsing, lowering and making the machine code of every module), and
    // the linker marks the resolve, layout and generate stages. The caller marks the rest.
    //
    stage_clock: ?*stage_clock_module.StageClock = null,

    //
    // Where the linker writes the listing of the runtime parts the executable holds and why each
    // is there, for `jsn --runtime-parts`, or null for none.
    //
    runtime_parts: ?*std.Io.Writer = null,

    //
    // Whether compile gives back the memory of the loaded modules, their code and data, once the
    // executable is written. main.zig turns it off, because the process exits right after and the
    // operating system takes the memory back at once, while giving it back first costs thousands
    // of munmap calls made by every worker at the same time, each waiting for the other
    // processors to flush their address caches: from 0.07 s to over 1 s on a shared CI runner.
    // The unit tests keep it on, so they still find every leak, or give `kept`.
    //
    frees_modules: bool = true,

    //
    // Where compile leaves the modules' memory when frees_modules is off, so the caller can free
    // it later with free_kept_modules; null leaves it to the operating system, as main.zig does.
    // The unit tests give one, so a test of frees_modules off still checks every block is freed.
    //
    kept: ?*KeptModules = null,
};

//
// The modules' memory compile leaves when CompileOptions.frees_modules is off: what the calling
// thread made, and what each worker made with the worker allocator that made it.
//
pub const KeptModules = struct {
    //
    // The allocator the workers' entries are kept with, which the workers use one at a time
    // under `mutex`, from their own threads.
    //
    allocator: Allocator,

    //
    // Held while a worker adds its entry to `workers`.
    //
    mutex: std.Io.Mutex = .init,

    //
    // The allocator the calling thread gave compile, which made `own_results` and `load_state`.
    //
    main_allocator: ?Allocator = null,

    //
    // The LoadResults the calling thread made.
    //
    own_results: std.ArrayList(*LoadResult) = .empty,

    //
    // The queue of files the calling thread kept.
    //
    load_state: LoadState = .empty,

    //
    // What each worker made, with the worker allocator that holds it.
    //
    workers: std.ArrayList(KeptWorker) = .empty,
};

//
// What one worker made, kept in KeptModules: its LoadResults and the worker allocator that holds
// them, moved out of the worker when it stopped.
//
pub const KeptWorker = struct {
    //
    // The worker's allocator, which made every block of `load_results`.
    //
    worker_allocator: worker_allocator_module.WorkerAllocator,

    //
    // The LoadResults the worker made.
    //
    load_results: std.ArrayList(*LoadResult),
};

//
// Frees everything compile left in `kept`: each worker's LoadResults, with the worker allocator
// that made them, which then gives its memory back, and the calling thread's LoadResults and
// queue of files.
//
pub fn free_kept_modules(kept: *KeptModules) void {
    for (kept.workers.items) |*kept_worker| {
        const worker_gpa = worker_allocator_module.allocator_of(&kept_worker.worker_allocator);
        __compile_free_load_results(worker_gpa, &kept_worker.load_results);
        const check = worker_allocator_module.deinit_worker_allocator(&kept_worker.worker_allocator);
        assert(check == .ok);
    }
    kept.workers.deinit(kept.allocator);
    if (kept.main_allocator) |main_allocator| {
        __compile_free_load_results(main_allocator, &kept.own_results);
        __compile_free_load_state(main_allocator, &kept.load_state);
    }
    kept.* = .{ .allocator = kept.allocator };
}

//
// How compile tells a module's format.
//
pub const ModuleRules = enum {
    //
    // The extension alone: `.cjs` is CommonJS, `.json` is JSON and every other file is an ES
    // module. No package.json is read for it.
    //
    plain,

    //
    // Node.js's rules: the extension, then the "type" of the nearest package.json, then, for a
    // `.js` file with neither, its syntax. It is an ES module when it has an import or export
    // declaration or `import.meta`, or when it is not valid as CommonJS, and CommonJS otherwise.
    //
    node,
};

//
// Returns how many folders the absolute POSIX path `directory` has below the root, so the
// resolver can look in each folder above the one the paths are relative to.
//
pub fn __compile_parent_depth(directory: ?[]const u8) u32 {
    const path = directory orelse return 0;
    const root = module_resolver.root_length(module_resolver.on_windows, path);
    var depth: u32 = 0;
    var parts = std.mem.tokenizeScalar(u8, path[root..], '/');
    while (parts.next()) |_| {
        depth += 1;
    }
    return depth;
}

//
// Returns how many workers compile starts for a request of `parallel` workers on a machine
// with `cpu_count` CPUs: `parallel`, cut to the CPU count, because loading a module is work
// for a CPU and a worker past the CPU count only adds its stack, its allocator and its read
// buffer to the compiler's peak memory while it waits for a CPU. A `cpu_count` of 0, which
// __compile_worker_limit gives when the system cannot report a count, leaves `parallel` as
// it is.
//
pub fn __compile_worker_count(parallel: u32, cpu_count: usize) u32 {
    assert(parallel >= 1);
    assert(parallel <= parallel_max);

    if (cpu_count == 0) {
        return parallel;
    }
    if (cpu_count >= parallel) {
        return parallel;
    }
    const count: u32 = @intCast(cpu_count);
    assert(count >= 1);
    assert(count < parallel);
    return count;
}

//
// Returns how many workers compile starts for a request of `parallel` workers on this
// machine, from __compile_worker_count and the CPU count the system reports.
//
pub fn __compile_worker_limit(parallel: u32) u32 {
    assert(parallel >= 1);
    assert(parallel <= parallel_max);

    const cpu_count = std.Thread.getCpuCount() catch 0;
    const count = __compile_worker_count(parallel, cpu_count);
    assert(count >= 1);
    assert(count <= parallel);
    return count;
}

//
// Compiles the program whose entry module is at `entry_path` into an executable for
// `options.target` and gives it to `output`. It opens every file with `file_opener`, up to
// `options.parallel` at once and no more than the machine has CPUs, using `io` to run the
// workers. Only the calling thread uses `gpa`; each worker makes its own allocator. When
// the program has an error, it fills in `error_report`, which the caller then frees with
// free_error_report, and returns error.InvalidSyntax or error.InvalidProgram. When the
// entry file cannot be loaded, it returns an EntryFileError, and when `output` fails,
// error.OutputFailed.
//
pub fn compile(
    gpa: Allocator,
    io: std.Io,
    entry_path: []const u8,
    file_opener: FileOpener,
    options: CompileOptions,
    output: ExecutableOutput,
    error_report: *ErrorReport,
) (Allocator.Error || CompileError || EntryFileError || OutputError)!void {
    assert(entry_path.len > 0);
    assert(options.parallel >= 1);
    assert(options.parallel <= parallel_max);
    assert(options.runtime.processor == target_module.target_processor(options.target));

    const worker_limit = __compile_worker_limit(options.parallel);
    const job_buffer = try gpa.alloc(LoadJob, worker_limit);
    defer gpa.free(job_buffer);
    const report_buffer = try gpa.alloc(LoadReport, worker_limit);
    defer gpa.free(report_buffer);

    var channels: LoadChannels = .{
        .jobs = .init(job_buffer),
        .reports = .init(report_buffer),
    };
    const worker_settings: WorkerSettings = .{
        .file_opener = file_opener,
        .runtime = options.runtime,
        .module_rules = options.module_rules,
        .parent_depth = __compile_parent_depth(options.base_directory),
        .base_directory = options.base_directory,
        .relative_to = if (module_resolver.root_length(module_resolver.on_windows, entry_path) == 0)
            options.base_directory
        else
            null,
        .stack_size = options.stack_size,
        .frees_modules = options.frees_modules,
        .kept = options.kept,
    };
    var group: std.Io.Group = .init;
    const worker_count = __compile_start_workers(
        io,
        &group,
        &channels,
        &worker_settings,
        worker_limit,
    );
    defer __compile_stop_workers(io, &group, &channels);

    var own_results: std.ArrayList(*LoadResult) = .empty;
    defer if (options.frees_modules) {
        __compile_free_load_results(gpa, &own_results);
    } else if (options.kept) |kept| {
        kept.main_allocator = gpa;
        kept.own_results = own_results;
    };

    var load_state: LoadState = .empty;
    defer if (options.frees_modules) {
        __compile_free_load_state(gpa, &load_state);
    } else if (options.kept) |kept| {
        kept.load_state = load_state;
    };

    try __compile_load_files(
        gpa,
        io,
        &load_state,
        &channels,
        worker_count,
        &own_results,
        entry_path,
        &worker_settings,
    );
    const files = load_state.files.items;
    switch (files[0].outcome) {
        .not_found => return error.EntryFileNotFound,
        .unreadable => return error.EntryFileUnreadable,
        else => {},
    }

    var module_diagnostic: ModuleDiagnostic = undefined;
    var plan = __compile_load_order(gpa, files, &module_diagnostic) catch |err| {
        switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidSyntax, error.InvalidProgram => |compile_error| {
                const path = files[module_diagnostic.module_index].path;
                try __compile_fill_error_report(gpa, path, &module_diagnostic, error_report);
                return compile_error;
            },
        }
    };
    defer free_load_plan(gpa, &plan);
    __compile_link_failures(gpa, &load_state, &plan, &module_diagnostic) catch |err| {
        switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidSyntax, error.InvalidProgram => |compile_error| {
                const path = files[module_diagnostic.module_index].path;
                try __compile_fill_error_report(gpa, path, &module_diagnostic, error_report);
                return compile_error;
            },
        }
    };

    stage_clock_module.mark_stage_done(options.stage_clock, .load);

    var executable: Executable = undefined;
    const link_result = __compile_link(
        gpa,
        io,
        &load_state,
        &plan,
        options,
        &executable,
        &module_diagnostic,
    );
    link_result catch |err| {
        switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidProgram => {
                const path = files[plan.order[module_diagnostic.module_index]].path;
                try __compile_fill_error_report(gpa, path, &module_diagnostic, error_report);
                return error.InvalidProgram;
            },
        }
    };
    defer executable_module.free_executable(gpa, &executable);

    try output.write_executable(output.context, &executable);
}

//
// What every worker needs besides its messages: the file opener it opens files with, and the
// runtime image it finds the runtime functions in. The calling thread keeps it until the workers
// stop, and the workers only read it.
//
pub const WorkerSettings = struct {
    //
    // Opens the files of the program.
    //
    file_opener: FileOpener,

    //
    // The runtime image of the target's processor, whose processor is the one the workers make
    // machine code for.
    //
    runtime: *const RuntimeImage,

    //
    // How the workers tell a module's format, from CompileOptions.
    //
    module_rules: ModuleRules = .plain,

    //
    // How many folders above the folder the paths are relative to the resolver may look in.
    //
    parent_depth: u32 = 0,

    //
    // The absolute path of the folder the compiler runs in, from CompileOptions.
    //
    base_directory: ?[]const u8 = null,

    //
    // The absolute path of the folder the paths are relative to, or null when the entry file's path is
    // absolute, so every path is, and when the folder's path is not known.
    //
    relative_to: ?[]const u8 = null,

    //
    // The stack of each worker, from CompileOptions.
    //
    stack_size: usize = std.Thread.SpawnConfig.default_stack_size,

    //
    // Whether each worker gives back its memory when it stops, from CompileOptions.frees_modules.
    //
    frees_modules: bool = true,

    //
    // Where each worker leaves its memory when frees_modules is off, from CompileOptions.kept.
    //
    kept: ?*KeptModules = null,
};

//
// Links the compiled modules of `load_state`, in the order `plan` gives, into `executable` for
// `options.target`, which the caller frees with executable_module.free_executable, with the
// modules of the plan that cannot run after them. It works out the module each request of each
// module names, by resolving its specifier against the module's path, the way the workers found
// the files. On an error it points `module_diagnostic` at it, with the module's index in load
// order, and returns error.InvalidProgram.
//
pub fn __compile_link(
    gpa: Allocator,
    io: std.Io,
    load_state: *const LoadState,
    plan: *const LoadPlan,
    options: CompileOptions,
    executable: *Executable,
    module_diagnostic: *ModuleDiagnostic,
) (Allocator.Error || diagnostic_module.ProgramError)!void {
    const load_order = plan.order;
    assert(load_order.len >= 1);
    assert(load_order.len <= load_state.files.items.len);

    const files = load_state.files.items;
    const positions = try __compile_positions(gpa, files.len, plan);
    defer gpa.free(positions);

    var request_modules: std.ArrayList(u32) = .empty;
    defer request_modules.deinit(gpa);

    for (load_order) |file_index| {
        const file = files[file_index];
        const module_code = file.module_code orelse unreachable;
        assert(file.request_paths.len == module_code.lowered.requested_modules.len);
        for (file.request_paths) |request_path| {
            const position = __compile_link_request(load_state, positions, request_path);
            try request_modules.append(gpa, position);
        }
    }

    var absolute_paths: std.ArrayList([]u8) = .empty;
    defer {
        for (absolute_paths.items) |path| {
            gpa.free(path);
        }
        absolute_paths.deinit(gpa);
    }

    const link_modules = try gpa.alloc(linker.LinkModule, load_order.len);
    defer gpa.free(link_modules);
    var condition_count: usize = 0;
    defer for (link_modules[0..condition_count]) |link_module| {
        gpa.free(link_module.conditions);
    };

    var request_start: usize = 0;
    for (load_order, link_modules) |file_index, *link_module| {
        const file = files[file_index];
        const module_code = file.module_code orelse unreachable;
        const request_count = module_code.lowered.requested_modules.len;
        link_module.* = .{
            .path = try __compile_link_path(gpa, options.base_directory, file.path, &absolute_paths),
            .module_code = module_code,
            .request_modules = request_modules.items[request_start..][0..request_count],
            .instance = file.instance,
            .conditions = try __compile_module_conditions(gpa, files, file, positions, options.base_directory),
        };
        condition_count += 1;
        request_start += request_count;
    }
    assert(request_start == request_modules.items.len);

    const failures = try gpa.alloc(linker.LinkFailure, plan.failures.len);
    defer gpa.free(failures);
    var failure_count: usize = 0;
    defer for (failures[0..failure_count]) |failure| {
        gpa.free(failure.message);
        gpa.free(failure.loaded_modules);
        gpa.free(failure.conditions);
    };
    for (plan.failures, failures) |load_failure, *failure| {
        const file = files[load_failure.file_index];
        const link_path = try __compile_link_path(gpa, options.base_directory, file.path, &absolute_paths);
        const message = if (load_failure.refusal) |refusal| blk: {
            const refused_path = files[load_failure.refused_file_index].path;
            const url_path = try __compile_link_path(gpa, options.base_directory, refused_path, &absolute_paths);
            break :blk try __compile_refusal_message(gpa, url_path, refusal.attributes);
        } else if (load_failure.kind == .resolution) blk: {
            const importer = files[load_failure.error_file_index];
            const importer_path = try __compile_link_path(gpa, options.base_directory, importer.path, &absolute_paths);
            const specifier = __compile_specifier_at(importer, load_failure.diagnostic.location);
            break :blk try __compile_refusal_message(gpa, importer_path, specifier);
        } else try std.fmt.allocPrint(gpa, "{s}:{d}:{d}: {s}", .{
            files[load_failure.error_file_index].path,
            load_failure.diagnostic.location.line,
            load_failure.diagnostic.location.column,
            load_failure.diagnostic.message,
        });
        errdefer gpa.free(message);
        var conditions: std.ArrayList(LoadCondition) = .empty;
        defer conditions.deinit(gpa);
        const loaded_modules = try __compile_loaded_modules(gpa, files, load_failure.file_index, positions, &conditions);
        errdefer gpa.free(loaded_modules);
        failure.* = .{
            .path = link_path,
            .kind = load_failure.kind,
            .is_import = load_failure.error_file_index != load_failure.file_index,
            .message = message,
            .loaded_modules = loaded_modules,
            .instance = file.instance,
            .conditions = try __compile_encode_conditions(gpa, files, conditions.items, positions, options.base_directory),
        };
        failure_count += 1;
    }

    try linker.link_program(
        gpa,
        link_modules,
        .{
            .target = options.target,
            .runtime = options.runtime,
            .io = io,
            .stage_clock = options.stage_clock,
            .failures = failures,
            .runtime_parts = options.runtime_parts,
        },
        executable,
        module_diagnostic,
    );
}

//
// Returns the specifier of the import at `location` of the compiled module `file`.
//
pub fn __compile_specifier_at(file: *const LoadedFile, location: SourceLocation) []const u8 {
    for (file.module_code.?.lowered.requested_modules) |request| {
        if (request.location.line == location.line and request.location.column == location.column) {
            return request.specifier;
        }
    }
    unreachable;
}

//
// Returns the conditions of the static imports of `file`, in the form the runtime reads: for each
// import whose attributes node refuses for a module it has not loaded, which of the module's static
// requests it is and what __compile_encode_conditions writes. The caller owns the result.
//
pub fn __compile_module_conditions(
    gpa: Allocator,
    files: []const *LoadedFile,
    file: *const LoadedFile,
    positions: []const u32,
    base_directory: ?[]const u8,
) Allocator.Error![]u8 {
    var conditions: std.ArrayList(LoadCondition) = .empty;
    defer conditions.deinit(gpa);
    var position: u32 = 0;
    for (file.module_code.?.lowered.requested_modules) |request| {
        if (!request.is_static) {
            continue;
        }
        for (file.imports.items) |import| {
            const refusal = import.refusal orelse continue;
            if (import.location.line == request.location.line and import.location.column == request.location.column) {
                assert(refusal.has_right_type);
                try conditions.append(gpa, .{
                    .position = position,
                    .file_index = import.file_index,
                    .refusal = refusal,
                });
                break;
            }
        }
        position += 1;
    }
    return __compile_encode_conditions(gpa, files, conditions.items, positions, base_directory);
}

//
// Returns `conditions` as program-info.zig's LoadConditions reads them: for each its position, the
// index in the program of the module it names, or 0xFFFFFFFF for one the program does not hold, and
// the failure message for its attributes, whose length comes first. The caller owns the result.
//
pub fn __compile_encode_conditions(
    gpa: Allocator,
    files: []const *LoadedFile,
    conditions: []const LoadCondition,
    positions: []const u32,
    base_directory: ?[]const u8,
) Allocator.Error![]u8 {
    var encoded: std.ArrayList(u8) = .empty;
    errdefer encoded.deinit(gpa);
    for (conditions) |condition| {
        var absolute_paths: std.ArrayList([]u8) = .empty;
        defer {
            for (absolute_paths.items) |path| {
                gpa.free(path);
            }
            absolute_paths.deinit(gpa);
        }
        const path = try __compile_link_path(gpa, base_directory, files[condition.file_index].path, &absolute_paths);
        const message = try __compile_refusal_message(gpa, path, condition.refusal.attributes);
        defer gpa.free(message);
        for ([_]u32{ condition.position, positions[condition.file_index], @intCast(message.len) }) |word| {
            var bytes: [4]u8 = undefined;
            std.mem.writeInt(u32, &bytes, word, .little);
            try encoded.appendSlice(gpa, &bytes);
        }
        try encoded.appendSlice(gpa, message);
    }
    return encoded.toOwnedSlice(gpa);
}

//
// Returns the path the executable holds for the module at `path`: its absolute path below
// `base_directory`, which it adds to `absolute_paths` for the caller to free, or `path` itself for
// a built-in module or when the folder the paths are relative to is not known.
//
pub fn __compile_link_path(
    gpa: Allocator,
    base_directory: ?[]const u8,
    path: []const u8,
    absolute_paths: *std.ArrayList([]u8),
) Allocator.Error![]const u8 {
    const base = base_directory orelse return path;
    if (node_modules.is_builtin_path(path) or module_resolver.is_url_path(path)) {
        return path;
    }
    try absolute_paths.ensureUnusedCapacity(gpa, 1);
    const absolute = try module_resolver.resolve_path(gpa, module_resolver.on_windows, base, path);
    absolute_paths.appendAssumeCapacity(absolute);
    return absolute;
}

//
// Returns the failure message of a module that imports the module at `path` with the import
// attributes `attributes`, as AttributeRefusal holds them: the path, as a length and its bytes,
// then the attributes. The runtime makes node's error from it. The caller owns the result.
//
pub fn __compile_refusal_message(gpa: Allocator, path: []const u8, attributes: []const u8) Allocator.Error![]u8 {
    var length: [4]u8 = undefined;
    std.mem.writeInt(u32, &length, @intCast(path.len), .little);
    return std.mem.concat(gpa, u8, &.{ &length, path, attributes });
}

//
// Returns the load order index of the module whose key is `request_path`, what a worker resolved
// one request of a module to, or linker.missing_module when that file is not part of the program: a
// file only `import()` or `require` names that could not be loaded, whose request fails when it
// runs. `positions` holds the load order index of each file in `load_state`.
//
pub fn __compile_link_request(
    load_state: *const LoadState,
    positions: []const u32,
    request_path: []const u8,
) u32 {
    assert(request_path.len > 0);
    assert(positions.len == load_state.files.items.len);

    const file_index = load_state.file_indexes.get(request_path) orelse return linker.missing_module;
    return positions[file_index];
}

//
// Returns the key of the module `specifier` names when the module at `importer_path` asks for it
// the way `kind` says, before __compile_module_key adds a type to it: the path of the file
// module_resolver.resolve finds, reading the files with the settings' file opener, and, after a zero
// byte, which no path holds, the query and the fragment of the URL of an import that has either. A module the compiler wrote around CommonJS code (`allows_internal`) and
// a built-in module may name the internal built-in modules. The caller owns the result.
//
pub fn __compile_resolve_request(
    gpa: Allocator,
    worker_settings: *const WorkerSettings,
    importer_path: []const u8,
    specifier: []const u8,
    kind: module_resolver.RequestKind,
    allows_internal: bool,
) Allocator.Error![]u8 {
    assert(importer_path.len > 0);

    var url_suffix: std.ArrayList(u8) = .empty;
    defer url_suffix.deinit(gpa);
    const file_system = __compile_file_system(&worker_settings.file_opener);
    const found = try module_resolver.resolve(
        gpa,
        file_system,
        importer_path,
        specifier,
        kind,
        .{
            .parent_depth = worker_settings.parent_depth,
            .allows_internal = allows_internal or node_modules.is_builtin_path(importer_path),
            .base_directory = worker_settings.base_directory,
            .url_suffix = &url_suffix,
        },
    );
    const path = try __compile_real_path(gpa, worker_settings, found);
    if (kind == .require or node_modules.is_builtin_path(path) or module_resolver.is_url_path(path)) {
        return path;
    }
    if (module_resolver.has_unknown_extension(path)) {
        errdefer gpa.free(path);
        // A file that is not there is not found, whatever its extension.
        if (try file_system.is_file(file_system.context, gpa, path)) {
            const refused = try std.mem.concat(gpa, u8, &.{ module_resolver.unknown_extension_prefix, path });
            gpa.free(path);
            return refused;
        }
    }
    if (url_suffix.items.len == 0) {
        return path;
    }
    defer gpa.free(path);
    return std.mem.concat(gpa, u8, &.{ path, "\x00", url_suffix.items });
}

//
// Returns the path of the file the symbolic links in `path`, which it takes, lead to, as node's
// resolver ends with fs.realpathSync (finalizeResolution in lib/internal/modules/esm/resolve.js
// and toRealPath in lib/internal/modules/cjs/loader.js), or `path` itself when it goes through no
// link, names nothing or is a built-in module's. An absolute path becomes a relative one when the
// program's paths are relative, so a file is one module whichever way it is named. The caller owns
// the result.
//
pub fn __compile_real_path(gpa: Allocator, worker_settings: *const WorkerSettings, path: []u8) Allocator.Error![]u8 {
    if (node_modules.is_builtin_path(path) or module_resolver.is_url_path(path)) {
        return path;
    }
    const real = try __compile_follow_links(gpa, &worker_settings.file_opener, path);
    const base = worker_settings.relative_to orelse return real;
    const relative = try module_resolver.relative_path(gpa, module_resolver.on_windows, base, real) orelse return real;
    defer gpa.free(real);
    return module_resolver.protect_path(gpa, relative);
}

//
// Returns the path of the file the symbolic links in `path`, which it takes, lead to, or `path` when
// it goes through no link. The caller owns the result.
//
pub fn __compile_follow_links(gpa: Allocator, file_opener: *const FileOpener, path: []u8) Allocator.Error![]u8 {
    const real_path = file_opener.real_path orelse return path;
    const found = real_path(file_opener.context, gpa, path) catch |err| {
        gpa.free(path);
        return err;
    };
    const real = found orelse return path;
    gpa.free(path);
    return module_resolver.protect_path(gpa, real);
}

//
// Returns whether a request of the kind `kind`, whose specifier is at `location`, may name an
// internal built-in module: only the loader's import the compiler writes at the start of a
// module it wrote source around (`is_wrapped`), so the module's own code cannot.
//
pub fn __compile_allows_internal(is_wrapped: bool, kind: module_resolver.RequestKind, location: SourceLocation) bool {
    return is_wrapped and kind == .import and commonjs.is_loader_import(location);
}

//
// Returns whether the module at `importer_path` may import `specifier` though it names an
// internal built-in module: only a TypeScript module, importing the decorator helpers that the
// TypeScript parser imports for a decorated class. The TypeScript parser refuses every
// `node:internal/` specifier the module's own code names, so only its own import gets here.
//
pub fn __compile_allows_typescript_import(importer_path: []const u8, specifier: []const u8) bool {
    assert(importer_path.len > 0);

    return module_resolver.is_typescript_path(importer_path) and
        std.mem.eql(u8, specifier, ts_parse_decorators.helpers_specifier);
}

//
// Returns the FileSystem the resolver reads files through: `file_opener`, which must outlive it.
//
pub fn __compile_file_system(file_opener: *const FileOpener) module_resolver.FileSystem {
    return .{
        .context = file_opener,
        .read_file = __compile_read_whole_file,
        .is_file = __compile_is_file,
    };
}

//
// Reads the whole file at `path` with the FileOpener `context` for the resolver. Returns null
// when it does not open or read. The caller owns the result.
//
pub fn __compile_read_whole_file(
    context: *const anyopaque,
    gpa: Allocator,
    path: []const u8,
) Allocator.Error!?[]u8 {
    const file_opener: *const FileOpener = @ptrCast(@alignCast(context));
    var buffer: [4096]u8 = undefined;
    const reader = open_module(file_opener.*, gpa, path, &buffer) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.FileNotFound, error.FileUnreadable => return null,
    };
    defer close_module(file_opener.*, gpa, path, reader);
    return reader.allocRemaining(gpa, .unlimited) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return null,
    };
}

//
// Returns whether a file that can be read, not a folder, is at `path`, opening it with the
// FileOpener `context` for the resolver.
//
pub fn __compile_is_file(
    context: *const anyopaque,
    gpa: Allocator,
    path: []const u8,
) Allocator.Error!bool {
    const file_opener: *const FileOpener = @ptrCast(@alignCast(context));
    if (node_modules.is_builtin_path(path)) {
        return false;
    }
    var buffer: [64]u8 = undefined;
    const reader = file_opener.open_file(file_opener.context, gpa, path, &buffer) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.FileNotFound, error.FileUnreadable => return false,
    };
    defer file_opener.close_file(file_opener.context, gpa, reader);
    _ = reader.peekByte() catch |err| switch (err) {
        error.EndOfStream => return true,
        error.ReadFailed => return false,
    };
    return true;
}

//
// Opens the module at `path` as open_file does. A built-in Node.js module is native, so it
// has no file to open and its path gives FileNotFound here; the load worker builds its
// lowered module from its description instead. The module at a data: URL is read from the URL. Close
// the stream with close_module.
//
pub fn open_module(
    file_opener: FileOpener,
    gpa: Allocator,
    path: []const u8,
    buffer: []u8,
) OpenFileError!*std.Io.Reader {
    assert(path.len > 0);
    assert(buffer.len > 0);

    if (node_modules.is_builtin_path(path)) {
        return error.FileNotFound;
    }
    if (module_resolver.is_url_path(path)) {
        const body = try module_resolver.url_module_text(gpa, path) orelse return error.FileNotFound;
        defer gpa.free(body);
        const text = try gpa.alloc(u8, @max(body.len, tokenizer_module.minimum_buffer_length));
        errdefer gpa.free(text);
        @memcpy(text[0..body.len], body);
        const url_text = try gpa.create(UrlText);
        url_text.* = .{
            .text = text,
            .reader = .fixed(text),
        };
        url_text.reader.end = body.len;
        return &url_text.reader;
    }
    return file_opener.open_file(file_opener.context, gpa, path, buffer);
}

//
// The text of the module at a data: URL, with the reader open_module gives of it. A shorter text than
// the tokenizer's reader has room for has unused bytes after it.
//
pub const UrlText = struct {
    text: []u8,
    reader: std.Io.Reader,
};

//
// Closes a stream open_module returned for the module at `path`.
//
pub fn close_module(
    file_opener: FileOpener,
    gpa: Allocator,
    path: []const u8,
    reader: *std.Io.Reader,
) void {
    assert(path.len > 0);
    assert(!node_modules.is_builtin_path(path));
    if (module_resolver.is_url_path(path)) {
        const url_text: *UrlText = @fieldParentPtr("reader", reader);
        gpa.free(url_text.text);
        gpa.destroy(url_text);
        return;
    }
    file_opener.close_file(file_opener.context, gpa, reader);
}

//
// What became of a file in the queue.
//
pub const FileOutcome = enum {
    //
    // The file has not been loaded yet.
    //
    waiting,

    //
    // The file was parsed, lowered and turned into machine code, and the module is ready to link.
    //
    compiled,

    //
    // The file breaks the grammar, and the Diagnostic says where.
    //
    invalid_syntax,

    //
    // The module's code calls a runtime function the runtime image does not have, and the
    // LoadResult's message names it.
    //
    missing_runtime_function,

    //
    // No file exists at the path.
    //
    not_found,

    //
    // The file cannot be opened or read to the end.
    //
    unreadable,
};

//
// One import a worker found in a file: the resolved path of the file it names and where its module
// path is.
//
pub const FoundImport = struct {
    //
    // The key of the imported module, as __compile_module_key makes it: the path of the file,
    // resolved against the directory of the importing file and normalized, so two paths to the
    // same file are equal. The worker's allocator owns it.
    //
    path: []u8,

    //
    // The location of the module path in the importing file.
    //
    location: SourceLocation,

    //
    // Whether only `import()` names the file, so it is compiled in for the import to load, and
    // a file that cannot be loaded makes the import reject when it runs instead of being an error.
    //
    is_dynamic: bool,

    //
    // Why node refuses the import attributes of a static import, or null when it takes them. The
    // worker's allocator owns its attributes.
    //
    refusal: ?AttributeRefusal = null,
};

//
// Import attributes node's loader refuses, with ERR_IMPORT_ATTRIBUTE_MISSING,
// ERR_IMPORT_ATTRIBUTE_UNSUPPORTED or ERR_IMPORT_ATTRIBUTE_TYPE_INCOMPATIBLE.
//
pub const AttributeRefusal = struct {
    //
    // The compile error of an import with them that runs when the program starts.
    //
    message: []const u8,

    //
    // Whether their `type` is the one the module's format takes, so node takes them after all
    // once its loader has the module, and refuses only another attribute beside it.
    //
    has_right_type: bool,

    //
    // The key and value of each attribute, in the order of their keys, each string a
    // little-endian u32 length and its bytes, for the runtime to make node's error from.
    //
    attributes: []u8,
};

//
// What a worker made of one file. The worker allocates it, and everything in it, with its own
// allocator, and frees it with the same allocator once compiling is over. The calling thread only
// reads it.
//
pub const LoadResult = struct {
    //
    // What loading the file gave.
    //
    outcome: FileOutcome,

    //
    // The syntax error, when the outcome is invalid_syntax.
    //
    diagnostic: Diagnostic,

    //
    // Each module request the parser read, in order, even when a later part of the file broke
    // the grammar, then each file only `import()` names, in the order the module requests them.
    //
    imports: std.ArrayList(FoundImport),

    //
    // The module's machine code and data, when the outcome is compiled.
    //
    module_code: ModuleCode,

    //
    // The message naming the missing runtime function, when the outcome is
    // missing_runtime_function.
    //
    message: []u8,

    //
    // The key of the module each request of the compiled module names, in the order of its
    // LoweredModule's requested_modules, so the linker gives each the module the worker found.
    // Each key is owned.
    //
    request_paths: std.ArrayList([]u8) = .empty,

    //
    // Whether the module only gives the exports of the CommonJS module at its path, for the query,
    // the fragment or the `type` attribute it is imported with, as native-module.zig's
    // lower_alias_module makes it.
    //
    is_alias: bool = false,
};

//
// A message from the calling thread to a worker: load this file.
//
pub const LoadJob = struct {
    //
    // The index of the file in LoadState.files, which the worker sends back in its LoadReport.
    //
    file_index: u32,

    //
    // The path of the file. The calling thread owns it and keeps it until compiling is over.
    //
    path: []const u8,

    //
    // What tells this instance of the module from the others of its file, or null, as LoadedFile's
    // `instance` holds it. The calling thread owns it as it does the path.
    //
    instance: ?[]const u8 = null,
};

//
// A message from a worker to the calling thread: this file is loaded.
//
pub const LoadReport = struct {
    //
    // The index of the file in LoadState.files, from its LoadJob.
    //
    file_index: u32,

    //
    // What the worker made of the file, or null when the worker ran out of memory.
    //
    result: ?*const LoadResult,
};

//
// The two queues the calling thread and the workers talk through. The calling thread puts jobs and
// takes reports, and each worker takes jobs and puts reports. They share nothing else while
// loading. Each queue holds at most one message for each worker.
//
pub const LoadChannels = struct {
    //
    // The files waiting for a worker. Closed once compiling is over, which tells every worker to
    // free what it made and stop.
    //
    jobs: std.Io.Queue(LoadJob),

    //
    // The files the workers have loaded.
    //
    reports: std.Io.Queue(LoadReport),
};

//
// One import of a loaded file: the file it names and where its module path is, so the compiler
// can follow the imports in load order and point an error at the import.
//
pub const LoadedImport = struct {
    //
    // The index of the imported file in LoadState.files.
    //
    file_index: u32,

    //
    // The location of the module path in the importing file.
    //
    location: SourceLocation,

    //
    // Whether only `import()` names the file.
    //
    is_dynamic: bool,

    //
    // Why node refuses the import attributes of a static import, or null, borrowed from the
    // worker's LoadResult.
    //
    refusal: ?AttributeRefusal = null,
};

//
// One file in the queue and what loading it gave, kept by the calling thread.
//
pub const LoadedFile = struct {
    //
    // The module's key, as __compile_module_key makes it. Owned.
    //
    key: []u8,

    //
    // The path, normalized so two paths to the same file are equal: the start of the key.
    //
    path: []const u8,

    //
    // What tells this instance of the module from the others of its file, the key after its first
    // zero byte, or null: the query and the fragment it is imported with, then, for a TypeScript
    // module imported with a `type` attribute, a zero byte and the type.
    //
    instance: ?[]const u8,

    //
    // What loading the file gave.
    //
    outcome: FileOutcome,

    //
    // The syntax error, when the outcome is invalid_syntax.
    //
    diagnostic: Diagnostic,

    //
    // Each import the worker found, in order, even when a later part of the file broke the
    // grammar. Owned.
    //
    imports: std.ArrayList(LoadedImport),

    //
    // The module's machine code and data when the outcome is compiled, borrowed from the
    // worker's LoadResult, which outlives linking.
    //
    module_code: ?*const ModuleCode,

    //
    // The resolved path of each request of the compiled module, borrowed from the worker's
    // LoadResult, in the order of its requested_modules.
    //
    request_paths: []const []u8 = &.{},
};

//
// The queue of files. Only the calling thread reads or changes it, so it needs no lock.
//
pub const LoadState = struct {
    //
    // Every file the queue has ever held, in the order they joined it. The files from index
    // next_file_index on are waiting for a worker. Owned.
    //
    files: std.ArrayList(*LoadedFile),

    //
    // The index in `files` of the file with each key, which the files own.
    //
    file_indexes: std.StringHashMapUnmanaged(u32),

    //
    // The index in `files` of the next file to send to a worker.
    //
    next_file_index: u32,

    //
    // No files.
    //
    pub const empty: LoadState = .{
        .files = .empty,
        .file_indexes = .empty,
        .next_file_index = 0,
    };
};

//
// Frees everything `load_state` owns: each file's path and imports, and the queue. What the
// workers made of each file belongs to their LoadResults and is freed with them.
//
pub fn __compile_free_load_state(gpa: Allocator, load_state: *LoadState) void {
    assert(load_state.next_file_index <= load_state.files.items.len);

    for (load_state.files.items) |file| {
        file.imports.deinit(gpa);
        gpa.free(file.key);
        gpa.destroy(file);
    }
    load_state.files.deinit(gpa);
    load_state.file_indexes.deinit(gpa);
}

//
// Frees each LoadResult in `load_results` and everything in it, then the list, with `gpa`, the
// allocator that made them.
//
pub fn __compile_free_load_results(
    gpa: Allocator,
    load_results: *std.ArrayList(*LoadResult),
) void {
    assert(load_results.items.len <= load_results.capacity);

    for (load_results.items) |load_result| {
        __compile_free_load_result(gpa, load_result);
        gpa.destroy(load_result);
    }
    load_results.deinit(gpa);
}

//
// Frees everything `load_result` holds, but not `load_result` itself: its imports, the paths of
// its requests and, by its outcome, its compiled code or message.
//
pub fn __compile_free_load_result(gpa: Allocator, load_result: *LoadResult) void {
    __compile_free_imports(gpa, load_result);
    for (load_result.request_paths.items) |request_path| {
        gpa.free(request_path);
    }
    load_result.request_paths.deinit(gpa);
    load_result.request_paths = .empty;
    switch (load_result.outcome) {
        .compiled => {
            linker.free_module_code(gpa, &load_result.module_code);
        },
        .missing_runtime_function => {
            gpa.free(load_result.message);
        },
        else => {},
    }
}

//
// Frees the imports `load_result` holds and empties the list.
//
pub fn __compile_free_imports(gpa: Allocator, load_result: *LoadResult) void {
    for (load_result.imports.items) |found_import| {
        __compile_free_import(gpa, found_import);
    }
    load_result.imports.deinit(gpa);
    load_result.imports = .empty;
}

//
// Frees what `found_import` holds.
//
pub fn __compile_free_import(gpa: Allocator, found_import: FoundImport) void {
    gpa.free(found_import.path);
    if (found_import.refusal) |refusal| {
        gpa.free(refusal.attributes);
    }
}

//
// Starts up to `parallel` workers as tasks of `group`, each taking jobs from and putting reports
// to `channels` and reading `worker_settings`. Returns how many it started, which is fewer when
// the system cannot start as many tasks as asked, and can be 0.
//
pub fn __compile_start_workers(
    io: std.Io,
    group: *std.Io.Group,
    channels: *LoadChannels,
    worker_settings: *const WorkerSettings,
    parallel: u32,
) u32 {
    assert(parallel >= 1);

    var worker_count: u32 = 0;
    while (worker_count < parallel) {
        const arguments = .{ io, channels, worker_settings };
        group.concurrent(io, __compile_load_worker, arguments) catch break;
        worker_count += 1;
    }
    assert(worker_count <= parallel);
    return worker_count;
}

//
// Closes the queue of jobs, which tells every worker to free what it made and stop, and waits for
// them all.
//
pub fn __compile_stop_workers(
    io: std.Io,
    group: *std.Io.Group,
    channels: *LoadChannels,
) void {
    channels.jobs.close(io);

    //
    // Nothing a worker does waits on a cancelation point, so a cancel only reaches the await, once
    // every worker is done. The cancel is passed on to the caller's next cancelation point.
    //
    group.await(io) catch io.recancel();
}

//
// One worker. It makes its own allocator, then takes jobs from `channels` and loads each file,
// until the queue of jobs is closed. Then, when `worker_settings.frees_modules` is set, it frees
// everything it made, with the allocator that made it, on its own thread.
//
pub fn __compile_load_worker(
    io: std.Io,
    channels: *LoadChannels,
    worker_settings: *const WorkerSettings,
) void {
    stack_guard.begin(worker_settings.stack_size);
    defer stack_guard.end();

    var worker_allocator: worker_allocator_module.WorkerAllocator = undefined;
    if (builtin.is_test) {
        // The unit tests check the workers' memory for leaks as they check their own.
        worker_allocator_module.init_worker_allocator(&worker_allocator, std.testing.allocator);
        worker_allocator_module.check_with_debug_allocator(&worker_allocator);
    } else {
        worker_allocator_module.init_worker_allocator(&worker_allocator, std.heap.page_allocator);
    }
    defer if (worker_settings.frees_modules) {
        const check = worker_allocator_module.deinit_worker_allocator(&worker_allocator);
        assert(check == .ok);
    };
    const worker_gpa = worker_allocator_module.allocator_of(&worker_allocator);

    var load_results: std.ArrayList(*LoadResult) = .empty;
    defer if (worker_settings.frees_modules) {
        __compile_free_load_results(worker_gpa, &load_results);
    } else if (worker_settings.kept) |kept| {
        __compile_keep_worker(io, kept, &worker_allocator, &load_results);
    };

    var buffer: [read_buffer_size]u8 = undefined;
    while (true) {
        __compile_trim_when_idle(io, channels, &worker_allocator);
        const loaded = __compile_load_next_job(
            worker_gpa,
            io,
            channels,
            &load_results,
            worker_settings,
            &buffer,
        );
        if (!loaded) {
            break;
        }
    }
}

//
// Moves a stopping worker's allocator and LoadResults into `kept`, for free_kept_modules. When
// `kept` has no room and its allocator no memory, the worker's memory stays with the operating
// system, as it does with no `kept`.
//
pub fn __compile_keep_worker(
    io: std.Io,
    kept: *KeptModules,
    worker_allocator: *worker_allocator_module.WorkerAllocator,
    load_results: *std.ArrayList(*LoadResult),
) void {
    kept.mutex.lockUncancelable(io);
    defer kept.mutex.unlock(io);
    kept.workers.append(kept.allocator, .{
        .worker_allocator = worker_allocator.*,
        .load_results = load_results.*,
    }) catch return;
}

//
// Gives the freed memory `worker_allocator` keeps for reuse back to the system when no job is
// waiting in `channels`, so a worker that has run out of work, as every worker has while the
// executable is linked, does not hold it. It waits for nothing.
//
pub fn __compile_trim_when_idle(
    io: std.Io,
    channels: *LoadChannels,
    worker_allocator: *worker_allocator_module.WorkerAllocator,
) void {
    const jobs = &channels.jobs.type_erased;
    jobs.mutex.lockUncancelable(io);
    const idle = jobs.len == 0 and jobs.putters.first == null;
    jobs.mutex.unlock(io);
    if (idle) {
        worker_allocator_module.trim_worker_allocator(worker_allocator);
    }
}

//
// Takes one job from `channels`, loads its file with `gpa`, keeping the LoadResult in
// `load_results`, and puts the report back. Returns false, having done nothing, when the queue of
// jobs is closed and empty.
//
pub fn __compile_load_next_job(
    gpa: Allocator,
    io: std.Io,
    channels: *LoadChannels,
    load_results: *std.ArrayList(*LoadResult),
    worker_settings: *const WorkerSettings,
    buffer: []u8,
) bool {
    assert(buffer.len > 0);

    const load_job = channels.jobs.getOneUncancelable(io) catch |err| {
        switch (err) {
            error.Closed => return false,
        }
    };
    const load_report = __compile_load_job(gpa, load_results, load_job, worker_settings, buffer);

    //
    // Only the jobs queue is ever closed, so putting a report cannot fail.
    //
    channels.reports.putOneUncancelable(io, load_report) catch unreachable;
    return true;
}

//
// Loads the file `load_job` names into a new LoadResult, allocated with `gpa` and added to
// `load_results` so it is freed later, and returns the report for the calling thread. The report
// has no result when memory ran out. A file nested too deeply for the thread's stack has an error
// in its source, where stack_guard found the stack used up.
//
pub fn __compile_load_job(
    gpa: Allocator,
    load_results: *std.ArrayList(*LoadResult),
    load_job: LoadJob,
    worker_settings: *const WorkerSettings,
    buffer: []u8,
) LoadReport {
    assert(load_job.path.len > 0);

    const no_memory_report: LoadReport = .{
        .file_index = load_job.file_index,
        .result = null,
    };
    load_results.ensureUnusedCapacity(gpa, 1) catch return no_memory_report;
    const load_result = gpa.create(LoadResult) catch return no_memory_report;
    load_result.* = .{
        .outcome = .waiting,
        .diagnostic = undefined,
        .imports = .empty,
        .module_code = undefined,
        .message = &.{},
    };
    load_results.appendAssumeCapacity(load_result);

    __compile_load_file(gpa, load_result, load_job, worker_settings, buffer) catch {
        const location = stack_guard.take_exhausted() orelse return no_memory_report;
        load_result.outcome = .invalid_syntax;
        load_result.diagnostic = .{ .location = location, .message = stack_guard.message };
    };
    assert(load_result.outcome != .waiting);
    return .{
        .file_index = load_job.file_index,
        .result = load_result,
    };
}

//
// Opens the file `load_job` names with the settings' file opener, streams it through the
// tokenizer and the parser with `buffer`, lowers the module, makes the machine code of its
// functions for the settings' runtime image, and records the outcome in `load_result`.
// Everything it allocates is allocated with `gpa`, and on error.OutOfMemory everything it made
// for the module is freed.
//
pub fn __compile_load_file(
    gpa: Allocator,
    load_result: *LoadResult,
    load_job: LoadJob,
    worker_settings: *const WorkerSettings,
    buffer: []u8,
) Allocator.Error!void {
    assert(load_result.outcome == .waiting);
    assert(buffer.len > 0);

    var lowered: lower_module.LoweredModule = undefined;
    var is_wrapped = false;
    const is_parsed = try __compile_load_file_lower(
        gpa,
        load_result,
        load_job,
        worker_settings,
        buffer,
        &lowered,
        &is_wrapped,
    );
    if (!is_parsed) {
        assert(load_result.outcome != .waiting);
        return;
    }
    var is_lowered_owned = true;
    defer {
        if (is_lowered_owned) {
            lower_module.free_lowered_module(gpa, &lowered);
        }
    }
    try __compile_load_file_requests(
        gpa,
        load_result,
        load_job.path,
        worker_settings,
        &lowered,
        is_wrapped,
    );

    const runtime = worker_settings.runtime;
    var missing_symbol: []const u8 = undefined;
    linker.compile_module_code(
        gpa,
        runtime.processor,
        runtime,
        &lowered,
        &load_result.module_code,
        &missing_symbol,
    ) catch |err| {
        switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.MissingRuntimeSymbol => {
                load_result.message = try std.fmt.allocPrint(
                    gpa,
                    missing_runtime_function_message,
                    .{missing_symbol},
                );
                load_result.outcome = .missing_runtime_function;
                return;
            },
        }
    };
    is_lowered_owned = false;
    load_result.outcome = .compiled;
}

//
// The message of a module whose code calls a runtime function the runtime image does not have,
// with the function's name in place of the {s}.
//
pub const missing_runtime_function_message = "The runtime has no function named {s}, which " ++
    "this module's code calls, so the program cannot be linked.";

//
// Opens and parses the file `load_job` names with the settings' file opener and `buffer`,
// keeping the whole module's syntax tree, and lowers it into `lowered`. A native built-in
// module has no file: native-module.zig builds its lowered module from its description. An ES
// module or a JSON file is streamed through the tokenizer; a CommonJS module, or a file whose
// syntax decides its
// format, is read whole first, and a CommonJS module is compiled as the ES module
// commonjs.wrapper_source writes, with `is_wrapped` set, as is an ES module that makes requires,
// compiled with the require table commonjs.esm_require_source writes. Returns true when `lowered` holds the
// module, which the caller then frees, and false when the file did not load or parse, with the
// outcome recorded in `load_result`. The syntax tree is freed before it returns, so only the
// lowered module stays while the backend runs.
//
pub fn __compile_load_file_lower(
    gpa: Allocator,
    load_result: *LoadResult,
    load_job: LoadJob,
    worker_settings: *const WorkerSettings,
    buffer: []u8,
    lowered: *lower_module.LoweredModule,
    is_wrapped: *bool,
) Allocator.Error!bool {
    assert(load_result.outcome == .waiting);
    assert(load_job.path.len > 0);

    is_wrapped.* = false;
    if (node_modules.native_of(load_job.path)) |native| {
        try native_module.lower_native_module(gpa, native, lowered);
        return true;
    }
    const file_opener = worker_settings.file_opener;
    const format = try __compile_module_format(gpa, worker_settings, load_job.path);
    if (format == .commonjs and load_job.instance != null) {
        return __compile_lower_alias(gpa, load_result, load_job.path, lowered);
    }
    const reader = open_module(file_opener, gpa, load_job.path, buffer) catch |err| {
        switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.FileNotFound => {
                load_result.outcome = .not_found;
            },
            error.FileUnreadable => {
                load_result.outcome = .unreadable;
            },
        }
        return false;
    };
    defer close_module(file_opener, gpa, load_job.path, reader);

    switch (format) {
        .module => return __compile_lower_stream(gpa, load_result, load_job, worker_settings, reader, lowered, is_wrapped),
        .commonjs => {
            is_wrapped.* = true;
            return __compile_lower_commonjs(gpa, load_result, load_job.path, worker_settings, reader, lowered);
        },
        .detect => return __compile_lower_detected(gpa, load_result, load_job, worker_settings, reader, lowered, is_wrapped),
        .json => {},
    }
    // A JSON module (`with { type: "json" }`) is the module `export default (<the JSON text>);`:
    // JSON text is a JavaScript expression with the same value. Text that is not JSON fails to
    // load, as node's JSON.parse of it throws a SyntaxError when it loads the module, even text
    // that is a JavaScript expression, such as `{ a: 0 }`.
    const source = json_module_source(gpa, reader) catch |err| {
        switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => load_result.outcome = .unreadable,
        }
        return false;
    };
    defer gpa.free(source);
    const text = source[json_module_prefix.len .. source.len - json_module_suffix.len];
    if (try json_text_error(gpa, text)) |location| {
        load_result.diagnostic = .{
            .location = location,
            .message = "This JSON module is not valid JSON, so it cannot be imported.",
        };
        load_result.outcome = .invalid_syntax;
        return false;
    }
    // JSON.parse makes a "__proto__" key an own property, where an object literal's
    // `"__proto__": v` sets the object's prototype, so each such key becomes `["__proto__"]`.
    const literal = try json_module_bracket_proto_keys(gpa, source, json_module_prefix.len, source.len - json_module_suffix.len);
    defer if (literal.ptr != source.ptr) gpa.free(literal);
    return __compile_lower_source(gpa, load_result, load_job.path, worker_settings, literal, false, lowered);
}

//
// The format __compile_module_format finds for a file, with `detect` for a file whose syntax
// decides.
//
pub const FileFormat = enum {
    module,
    commonjs,
    json,
    detect,
};

//
// Returns the format of the file at `path`: a built-in module is an ES module, then the file's
// extension decides. With Node.js's rules the "type" of its package.json comes next, and a file
// with neither is left to its syntax; otherwise it is an ES module.
//
pub fn __compile_module_format(
    gpa: Allocator,
    worker_settings: *const WorkerSettings,
    path: []const u8,
) Allocator.Error!FileFormat {
    assert(path.len > 0);

    if (node_modules.is_builtin_path(path)) {
        return .module;
    }
    // A module at a data: URL is never CommonJS.
    if (module_resolver.format_of_extension(path)) |format| {
        return switch (format) {
            .module => .module,
            .commonjs => .commonjs,
            .json => .json,
        };
    }
    if (worker_settings.module_rules == .plain) {
        return .module;
    }
    const package_format = try module_resolver.package_type(
        gpa,
        __compile_file_system(&worker_settings.file_opener),
        path,
        .{ .parent_depth = worker_settings.parent_depth },
    );
    if (package_format) |format| {
        return switch (format) {
            .module => .module,
            .commonjs => .commonjs,
            .json => .json,
        };
    }
    return .detect;
}

//
// Parses the ES module `reader` streams and lowers it into `lowered`, as
// __compile_load_file_lower does for an ES module.
//
pub fn __compile_lower_stream(
    gpa: Allocator,
    load_result: *LoadResult,
    load_job: LoadJob,
    worker_settings: *const WorkerSettings,
    reader: *std.Io.Reader,
    lowered: *lower_module.LoweredModule,
    is_wrapped: *bool,
) Allocator.Error!bool {
    var tree: syntax_tree.Tree = undefined;
    syntax_tree.init_tree(&tree);
    defer syntax_tree.deinit_tree(gpa, &tree);

    var items: std.ArrayList(syntax_tree.NodeIndex) = .empty;
    defer items.deinit(gpa);

    var import_context: ImportContext = .{
        .importer_path = load_job.path,
        .load_result = load_result,
        .worker_settings = worker_settings,
    };
    if (!try __compile_parse_reader(gpa, reader, &tree, &items, &import_context, false)) {
        return false;
    }
    return __compile_lower_module_tree(gpa, load_result, load_job.path, worker_settings, &tree, items.items, lowered, is_wrapped);
}

//
// Lowers the ES module at `path`, parsed into `tree` and `items`, into `lowered`, through
// __compile_lower_with_requires when it makes requires. Top-level awaits print their source line
// when they never settle, and the tokenizer streams the source without keeping it, so a module
// with an await is read a second time.
//
pub fn __compile_lower_module_tree(
    gpa: Allocator,
    load_result: *LoadResult,
    path: []const u8,
    worker_settings: *const WorkerSettings,
    tree: *const syntax_tree.Tree,
    items: []const syntax_tree.NodeIndex,
    lowered: *lower_module.LoweredModule,
    is_wrapped: *bool,
) Allocator.Error!bool {
    const resolves_names = commonjs.resolves_names(tree, false);
    if (try __compile_lower_with_requires(gpa, load_result, path, worker_settings, tree, lowered, is_wrapped)) |is_parsed| {
        if (is_parsed) {
            lowered.resolves_names = resolves_names;
        }
        return is_parsed;
    }
    var source: []u8 = &.{};
    defer gpa.free(source);
    if (__compile_load_file_has_await(tree)) {
        source = try __compile_load_file_read_source(gpa, worker_settings.file_opener, path, "");
    }
    try lower_module.lower_module(gpa, tree, items, source, lowered);
    lowered.resolves_names = resolves_names;
    return true;
}

//
// Parses the module at `path`, streamed from its file between `head` and `tail` with a
// FramedReader, as an ES module the compiler wrote, which may use `import.require` and import
// the internal built-in modules, and lowers it into `lowered`. Returns false with the outcome in
// `load_result` when it does not parse or its file no longer reads.
//
pub fn __compile_lower_framed(
    gpa: Allocator,
    load_result: *LoadResult,
    path: []const u8,
    worker_settings: *const WorkerSettings,
    head: []const u8,
    tail: []const u8,
    commonjs_body: ?SourceLocation,
    lowered: *lower_module.LoweredModule,
) Allocator.Error!bool {
    var tree: syntax_tree.Tree = undefined;
    syntax_tree.init_tree(&tree);
    defer syntax_tree.deinit_tree(gpa, &tree);

    var items: std.ArrayList(syntax_tree.NodeIndex) = .empty;
    defer items.deinit(gpa);

    const buffers = try gpa.alloc(u8, 2 * reread_buffer_size);
    defer gpa.free(buffers);
    const file_opener = worker_settings.file_opener;
    const body = open_module(file_opener, gpa, path, buffers[0..reread_buffer_size]) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.FileNotFound, error.FileUnreadable => {
            load_result.outcome = .unreadable;
            return false;
        },
    };
    defer close_module(file_opener, gpa, path, body);
    var framed: framed_reader.FramedReader = undefined;
    framed_reader.init_framed_reader(&framed, head, body, tail, buffers[reread_buffer_size..]);

    var import_context: ImportContext = .{
        .importer_path = path,
        .load_result = load_result,
        .worker_settings = worker_settings,
        .allows_internal = true,
        .commonjs_body = commonjs_body,
    };
    if (!try __compile_parse_reader(gpa, &framed.interface, &tree, &items, &import_context, true)) {
        return false;
    }
    var source: []u8 = &.{};
    defer gpa.free(source);
    if (__compile_load_file_has_await(&tree)) {
        source = try __compile_load_file_read_source(gpa, file_opener, path, head);
    }
    try lower_module.lower_module(gpa, &tree, items.items, source, lowered);
    return true;
}

//
// The size of the buffer each file the compiler reads again, and each FramedReader, reads
// through.
//
pub const reread_buffer_size = 4096;

//
// Parses the ES module `source`, held in memory, and lowers it into `lowered`. With
// `is_wrapper`, `source` is what the compiler wrote around a CommonJS module, which may use
// `import.require` and import the internal built-in modules. Returns false with the outcome in
// `load_result` when it does not parse.
//
pub fn __compile_lower_source(
    gpa: Allocator,
    load_result: *LoadResult,
    path: []const u8,
    worker_settings: *const WorkerSettings,
    source: []const u8,
    is_wrapper: bool,
    lowered: *lower_module.LoweredModule,
) Allocator.Error!bool {
    var tree: syntax_tree.Tree = undefined;
    syntax_tree.init_tree(&tree);
    defer syntax_tree.deinit_tree(gpa, &tree);

    var items: std.ArrayList(syntax_tree.NodeIndex) = .empty;
    defer items.deinit(gpa);

    var import_context: ImportContext = .{
        .importer_path = path,
        .load_result = load_result,
        .worker_settings = worker_settings,
        .allows_internal = is_wrapper,
    };
    var reader = std.Io.Reader.fixed(source);
    if (!try __compile_parse_reader(gpa, &reader, &tree, &items, &import_context, is_wrapper)) {
        return false;
    }
    try lower_module.lower_module(gpa, &tree, items.items, source, lowered);
    return true;
}

//
// Parses the module `reader` reads into `tree` and `items` with __compile_load_file_parse,
// recording its imports through `import_context`. Returns false with the outcome in the
// LoadResult when it breaks the grammar or cannot be read.
//
pub fn __compile_parse_reader(
    gpa: Allocator,
    reader: *std.Io.Reader,
    tree: *syntax_tree.Tree,
    items: *std.ArrayList(syntax_tree.NodeIndex),
    import_context: *ImportContext,
    allows_internal_syntax: bool,
) Allocator.Error!bool {
    var tokenizer: tokenizer_module.Tokenizer = undefined;
    tokenizer_module.init_tokenizer(&tokenizer, reader);
    defer tokenizer_module.deinit_tokenizer(gpa, &tokenizer);

    const load_result = import_context.load_result;
    __compile_load_file_parse(gpa, &tokenizer, tree, items, import_context, allows_internal_syntax) catch |err| {
        switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidSyntax => {
                load_result.outcome = .invalid_syntax;
            },
            error.ReadFailed => {
                load_result.outcome = .unreadable;
            },
        }
        return false;
    };
    return true;
}

//
// The message for `import.meta` in a CommonJS module.
//
pub const commonjs_import_meta_message = "Cannot use 'import.meta' outside a module. A " ++
    "CommonJS module has no import.meta; use __filename and __dirname instead.";

//
// Checks the CommonJS module `source` inside the function Node.js wraps it in, finds its exports
// and requires, and lowers the ES module commonjs.wrapper_source writes for it into `lowered`.
// Returns false with the outcome in `load_result` when it is not valid CommonJS, its syntax error
// pointing into the module's own text.
//
pub fn __compile_lower_commonjs(
    gpa: Allocator,
    load_result: *LoadResult,
    path: []const u8,
    worker_settings: *const WorkerSettings,
    reader: *std.Io.Reader,
    lowered: *lower_module.LoweredModule,
) Allocator.Error!bool {
    var analysis: commonjs.Analysis = .empty;
    defer commonjs.free_analysis(gpa, &analysis);
    if (!try __compile_check_commonjs(gpa, load_result, path, reader, &analysis)) {
        return false;
    }
    if (analysis.import_meta_location) |location| {
        load_result.diagnostic = .{
            .location = .{
                .line = location.line,
                .column = commonjs.module_column(location.line, location.column),
            },
            .message = commonjs_import_meta_message,
        };
        load_result.outcome = .invalid_syntax;
        return false;
    }
    return __compile_lower_wrapped(gpa, load_result, path, worker_settings, &analysis, lowered);
}

//
// Lowers the ES module commonjs.wrapper_source writes around the CommonJS module at `path`, with
// what `analysis` found in it and the names __compile_find_export_names finds, streaming the module's text from its file again, and marks the
// lowered module as CommonJS, which the linker writes into its ModuleInfo flags.
//
pub fn __compile_lower_wrapped(
    gpa: Allocator,
    load_result: *LoadResult,
    path: []const u8,
    worker_settings: *const WorkerSettings,
    analysis: *commonjs.Analysis,
    lowered: *lower_module.LoweredModule,
) Allocator.Error!bool {
    try __compile_find_export_names(gpa, worker_settings, path, analysis);
    const head = try commonjs.wrapper_head(gpa, analysis);
    defer gpa.free(head);
    const tail = try commonjs.wrapper_tail(gpa, analysis);
    defer gpa.free(tail);
    // The head is one line that ends with the `{` of the module's function.
    assert(std.mem.indexOfScalar(u8, head, '\n') == null);
    assert(std.mem.endsWith(u8, head, "{"));
    const commonjs_body: SourceLocation = .{ .line = 1, .column = head.len };
    const is_lowered = try __compile_lower_framed(
        gpa,
        load_result,
        path,
        worker_settings,
        head,
        tail,
        commonjs_body,
        lowered,
    );
    if (is_lowered) {
        lowered.is_commonjs = true;
        lowered.resolves_names = analysis.resolves_names;
    }
    return is_lowered;
}

//
// Adds to `analysis` the names an ES module can import from the CommonJS module at `path`, as node
// finds them (cjsPreparseModuleExports in lib/internal/modules/esm/translators.js): those its text
// exports, as cjs-lexer.zig finds them with the module's types blanked, and those of each module
// whose exports it exports again, resolved as a require, when that is a CommonJS file. A module
// that is not found or cannot be read adds none.
//
pub fn __compile_find_export_names(
    gpa: Allocator,
    worker_settings: *const WorkerSettings,
    path: []const u8,
    analysis: *commonjs.Analysis,
) Allocator.Error!void {
    // The modules to read, each once, so modules that export each other end.
    var paths: std.ArrayList([]u8) = .empty;
    defer {
        for (paths.items) |known| {
            gpa.free(known);
        }
        paths.deinit(gpa);
    }
    try __compile_add_path(gpa, &paths, try gpa.dupe(u8, path));
    __compile_order_ranges(&analysis.erased_ranges);
    const buffer = try gpa.alloc(u8, reread_buffer_size);
    defer gpa.free(buffer);
    var next: usize = 0;
    while (next < paths.items.len) : (next += 1) {
        const module_path = paths.items[next];
        var source: ModuleSource = .{
            .gpa = gpa,
            .file_opener = worker_settings.file_opener,
            .path = module_path,
            .buffer = buffer,
        };
        const erased = if (next == 0) analysis.erased_ranges.items else &.{};
        var exports = try cjs_lexer.parse_stream(gpa, source.opener(), erased) orelse continue;
        defer cjs_lexer.free_exports(gpa, &exports);
        for (exports.names.items) |name| {
            try commonjs.add_export(gpa, analysis, name);
        }
        for (exports.reexports.items) |specifier| {
            const found = try __compile_resolve_request(gpa, worker_settings, module_path, specifier, .require, false);
            try __compile_add_path(gpa, &paths, found);
        }
    }
}

//
// Adds `path`, which it takes, to `paths`, unless it is there or is no CommonJS file: a built-in
// module, a JSON file, a native addon or a TypeScript file, which node's loader does not read here.
//
pub fn __compile_add_path(gpa: Allocator, paths: *std.ArrayList([]u8), path: []u8) Allocator.Error!void {
    errdefer gpa.free(path);
    const is_first = paths.items.len == 0;
    const is_other = node_modules.is_builtin_path(path) or module_resolver.is_typescript_path(path) or
        std.mem.endsWith(u8, path, ".json") or std.mem.endsWith(u8, path, ".node");
    var is_known = false;
    for (paths.items) |known| {
        is_known = is_known or std.mem.eql(u8, known, path);
    }
    if (is_known or (is_other and !is_first)) {
        gpa.free(path);
        return;
    }
    try paths.append(gpa, path);
}

//
// Puts `ranges` in order and joins those that overlap.
//
pub fn __compile_order_ranges(ranges: *std.ArrayList(diagnostic_module.SourceRange)) void {
    std.mem.sort(diagnostic_module.SourceRange, ranges.items, {}, __compile_starts_first);
    var length: usize = 0;
    for (ranges.items) |range| {
        if (length > 0 and range.start <= ranges.items[length - 1].end) {
            const last = &ranges.items[length - 1];
            last.end = @max(last.end, range.end);
        } else {
            ranges.items[length] = range;
            length += 1;
        }
    }
    ranges.shrinkRetainingCapacity(length);
}

//
// Returns whether `left` starts before `right`.
//
pub fn __compile_starts_first(_: void, left: diagnostic_module.SourceRange, right: diagnostic_module.SourceRange) bool {
    return left.start < right.start;
}

//
// The module at `path` as cjs-lexer.zig reads it, through `buffer`.
//
pub const ModuleSource = struct {
    gpa: Allocator,
    file_opener: FileOpener,
    path: []const u8,
    buffer: []u8,

    //
    // Returns the opener that reads this module.
    //
    pub fn opener(self: *ModuleSource) cjs_lexer.Opener {
        return .{ .context = self, .open = open, .close = close };
    }

    //
    // Opens the module, or returns null when it cannot be read.
    //
    pub fn open(context: *anyopaque) Allocator.Error!?*std.Io.Reader {
        const self: *ModuleSource = @ptrCast(@alignCast(context));
        return open_module(self.file_opener, self.gpa, self.path, self.buffer) catch |err| switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            error.FileNotFound, error.FileUnreadable => null,
        };
    }

    //
    // Closes the reader open gave.
    //
    pub fn close(context: *anyopaque, reader: *std.Io.Reader) void {
        const self: *ModuleSource = @ptrCast(@alignCast(context));
        close_module(self.file_opener, self.gpa, self.path, reader);
    }
};

//
// Parses the CommonJS module at `path`, which `body` reads, inside the function Node.js wraps it
// in and fills `analysis` from its tree. A module whose file is TypeScript, by its extension,
// goes to the TypeScript parser, which erases its types, as in __compile_load_file_parse, so the
// check reads the same code that __compile_lower_wrapped compiles. Returns false with a syntax
// error in `load_result`, at its place in the module's own text, when it does not parse, or with
// the outcome unreadable when it does not read.
//
pub fn __compile_check_commonjs(
    gpa: Allocator,
    load_result: *LoadResult,
    path: []const u8,
    body: *std.Io.Reader,
    analysis: *commonjs.Analysis,
) Allocator.Error!bool {
    const buffer = try gpa.alloc(u8, reread_buffer_size);
    defer gpa.free(buffer);
    var framed: framed_reader.FramedReader = undefined;
    framed_reader.init_framed_reader(&framed, commonjs.check_prefix, body, commonjs.check_suffix, buffer);

    var tree: syntax_tree.Tree = undefined;
    syntax_tree.init_tree(&tree);
    defer syntax_tree.deinit_tree(gpa, &tree);

    var items: std.ArrayList(syntax_tree.NodeIndex) = .empty;
    defer items.deinit(gpa);

    var tokenizer: tokenizer_module.Tokenizer = undefined;
    tokenizer_module.init_tokenizer(&tokenizer, &framed.interface);
    defer tokenizer_module.deinit_tokenizer(gpa, &tokenizer);

    var diagnostic: Diagnostic = undefined;
    const parsed = if (module_resolver.is_typescript_path(path))
        __compile_parse_all_typescript(gpa, path, &tokenizer, &tree, &items, &diagnostic, .{
            .context = load_result,
            .on_module_request = __compile_ignore_request,
        }, &analysis.erased_ranges)
    else checked: {
        var parser: parser_module.Parser = undefined;
        break :checked __compile_parse_all(gpa, &parser, &tokenizer, &tree, &items, &diagnostic, .{
            .context = load_result,
            .on_module_request = __compile_ignore_request,
        });
    };
    parsed catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.ReadFailed => {
            load_result.outcome = .unreadable;
            return false;
        },
        error.InvalidSyntax => {
            load_result.diagnostic = .{
                .location = .{
                    .line = diagnostic.location.line,
                    .column = commonjs.module_column(diagnostic.location.line, diagnostic.location.column),
                },
                .message = diagnostic.message,
            };
            load_result.outcome = .invalid_syntax;
            return false;
        },
    };
    try commonjs.analyse_tree(gpa, &tree, analysis);
    try commonjs.worker_specifiers(gpa, &tree, &analysis.worker_specifiers);
    return true;
}

//
// Parses every item `tokenizer` reads into `tree` and `items` with a new parser, filling in
// `diagnostic` on a syntax error. The source is a CommonJS module inside check_prefix, so the
// parser reads the body of check_prefix's function as non-strict code, as node runs it.
//
pub fn __compile_parse_all(
    gpa: Allocator,
    parser: *parser_module.Parser,
    tokenizer: *tokenizer_module.Tokenizer,
    tree: *syntax_tree.Tree,
    items: *std.ArrayList(syntax_tree.NodeIndex),
    diagnostic: *Diagnostic,
    listener: parser_module.ModuleRequestListener,
) parser_module.ParseError!void {
    try parser_module.init_parser(gpa, parser, tokenizer, tree, diagnostic, listener);
    defer parser_module.deinit_parser(gpa, parser);
    // check_prefix ends with the `{` of the function the module's code is the body of.
    comptime assert(std.mem.endsWith(u8, commonjs.check_prefix, "{"));
    parser.commonjs_body = .{ .line = 1, .column = commonjs.check_prefix.len };
    while (try parser_module.parse_module_item(gpa, parser)) |item| {
        try items.append(gpa, item);
    }
}

//
// Parses a TypeScript CommonJS module for __compile_check_commonjs, the same way as
// __compile_parse_all but with the TypeScript parser in ts-parser.zig, so the tree holds only
// the JavaScript that runs. `path` is the module's, whose extension says whether it holds JSX.
//
pub fn __compile_parse_all_typescript(
    gpa: Allocator,
    path: []const u8,
    tokenizer: *tokenizer_module.Tokenizer,
    tree: *syntax_tree.Tree,
    items: *std.ArrayList(syntax_tree.NodeIndex),
    diagnostic: *Diagnostic,
    listener: ts_parser_module.ModuleRequestListener,
    erased_ranges: *std.ArrayList(diagnostic_module.SourceRange),
) ts_parser_module.ParseError!void {
    assert(module_resolver.is_typescript_path(path));
    assert(tree.nodes.items.len == 0);

    tokenizer.reads_jsx = std.mem.endsWith(u8, path, ".tsx");
    var parser: ts_parser_module.Parser = undefined;
    try ts_parser_module.init_parser(gpa, &parser, tokenizer, tree, diagnostic, listener);
    defer ts_parser_module.deinit_parser(gpa, &parser);
    // check_prefix ends with the `{` of the function the module's code is the body of.
    parser.commonjs_body = .{ .line = 1, .column = commonjs.check_prefix.len };
    while (try ts_parser_module.parse_module_item(gpa, &parser)) |item| {
        try items.append(gpa, item);
    }
    _ = try ts_parser_module.finish_module(gpa, &parser);
    for (parser.erased_ranges.items) |range| {
        if (range.start >= commonjs.check_prefix.len) {
            try erased_ranges.append(gpa, .{
                .start = range.start - @as(u32, commonjs.check_prefix.len),
                .end = range.end - @as(u32, commonjs.check_prefix.len),
            });
        }
    }
}

//
// A ModuleRequestListener that records nothing, for the parse that checks a CommonJS module,
// which can make no module request.
//
pub fn __compile_ignore_request(
    context: *anyopaque,
    gpa: Allocator,
    specifier: []const u8,
    attributes: []const syntax_tree.RequestAttribute,
    location: SourceLocation,
) Allocator.Error!void {
    _ = context;
    _ = gpa;
    _ = specifier;
    _ = attributes;
    _ = location;
}

//
// Lowers the module `source`, whose syntax decides its format as Node.js decides: it is an ES
// module when it parses as one and has an import or export declaration or `import.meta`, or
// when it is not valid CommonJS; otherwise it is a CommonJS module, with `is_wrapped` set.
// When it is valid as neither, the syntax error is the one the ES module parse found.
//
pub fn __compile_lower_detected(
    gpa: Allocator,
    load_result: *LoadResult,
    load_job: LoadJob,
    worker_settings: *const WorkerSettings,
    reader: *std.Io.Reader,
    lowered: *lower_module.LoweredModule,
    is_wrapped: *bool,
) Allocator.Error!bool {
    const path = load_job.path;
    var tree: syntax_tree.Tree = undefined;
    syntax_tree.init_tree(&tree);
    defer syntax_tree.deinit_tree(gpa, &tree);

    var items: std.ArrayList(syntax_tree.NodeIndex) = .empty;
    defer items.deinit(gpa);

    var import_context: ImportContext = .{
        .importer_path = path,
        .load_result = load_result,
        .worker_settings = worker_settings,
    };
    const is_module_valid = try __compile_parse_reader(gpa, reader, &tree, &items, &import_context, false);
    if (is_module_valid and commonjs.has_module_syntax(&tree)) {
        return __compile_lower_module_tree(gpa, load_result, path, worker_settings, &tree, items.items, lowered, is_wrapped);
    }
    if (load_result.outcome == .unreadable) {
        return false;
    }
    const module_outcome = load_result.outcome;
    const module_diagnostic = load_result.diagnostic;
    load_result.outcome = .waiting;

    // The file is read again, as CommonJS.
    var analysis: commonjs.Analysis = .empty;
    defer commonjs.free_analysis(gpa, &analysis);
    const buffer = try gpa.alloc(u8, reread_buffer_size);
    defer gpa.free(buffer);
    const file_opener = worker_settings.file_opener;
    const body = open_module(file_opener, gpa, path, buffer) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.FileNotFound, error.FileUnreadable => {
            load_result.outcome = .unreadable;
            return false;
        },
    };
    const is_commonjs_valid = __compile_check_commonjs(gpa, load_result, path, body, &analysis);
    close_module(file_opener, gpa, path, body);
    if (!try is_commonjs_valid or analysis.import_meta_location != null) {
        if (load_result.outcome == .unreadable) {
            return false;
        }
        if (is_module_valid) {
            load_result.outcome = .waiting;
            return __compile_lower_module_tree(gpa, load_result, path, worker_settings, &tree, items.items, lowered, is_wrapped);
        }
        load_result.outcome = module_outcome;
        load_result.diagnostic = module_diagnostic;
        return false;
    }
    __compile_free_imports(gpa, load_result);
    if (load_job.instance != null) {
        return __compile_lower_alias(gpa, load_result, path, lowered);
    }
    is_wrapped.* = true;
    return __compile_lower_wrapped(gpa, load_result, path, worker_settings, &analysis, lowered);
}

//
// Lowers the CommonJS module at `path`, imported with a query, a fragment or a `type` attribute,
// into `lowered`: node's CommonJS loader runs such a module once, whichever URL or type asks for it,
// and each has a namespace around its exports, so this is a module that imports the one with none of
// them and gives its exports.
//
pub fn __compile_lower_alias(
    gpa: Allocator,
    load_result: *LoadResult,
    path: []const u8,
    lowered: *lower_module.LoweredModule,
) Allocator.Error!bool {
    try native_module.lower_alias_module(gpa, path, lowered);
    load_result.is_alias = true;
    return true;
}

//
// Under Node.js module rules, an ES module that makes requires with node:module's createRequire
// finds at run time only what the compiler compiled in. When the ES module at `path`, whose tree
// is `tree`, has `require("...")` calls with a string literal, this compiles it as the source
// commonjs.esm_require_source writes, which gives the CommonJS loader the module each specifier
// names, resolved as a require, and sets `is_wrapped`, streaming the module's text from its file
// again. It returns whether that source parsed, or null when the module needs no require table,
// so the caller lowers `tree` itself.
//
pub fn __compile_lower_with_requires(
    gpa: Allocator,
    load_result: *LoadResult,
    path: []const u8,
    worker_settings: *const WorkerSettings,
    tree: *const syntax_tree.Tree,
    lowered: *lower_module.LoweredModule,
    is_wrapped: *bool,
) Allocator.Error!?bool {
    if (worker_settings.module_rules != .node or node_modules.is_builtin_path(path)) {
        return null;
    }
    var specifiers: std.ArrayList([]u8) = .empty;
    defer {
        for (specifiers.items) |specifier| {
            gpa.free(specifier);
        }
        specifiers.deinit(gpa);
    }
    try commonjs.required_specifiers(gpa, tree, &specifiers);
    var workers: std.ArrayList([]u8) = .empty;
    defer {
        for (workers.items) |specifier| {
            gpa.free(specifier);
        }
        workers.deinit(gpa);
    }
    try commonjs.worker_specifiers(gpa, tree, &workers);
    if (specifiers.items.len == 0 and workers.items.len == 0) {
        return null;
    }
    const head = try commonjs.esm_require_head(gpa, specifiers.items, workers.items);
    defer gpa.free(head);
    __compile_free_imports(gpa, load_result);
    is_wrapped.* = true;
    return try __compile_lower_framed(gpa, load_result, path, worker_settings, head, "", null, lowered);
}

//
// Returns whether `tree` has an `await` expression anywhere, so __compile_load_file_lower reads
// the source again only for a module that may have a top-level await.
//
pub fn __compile_load_file_has_await(tree: *const syntax_tree.Tree) bool {
    for (tree.nodes.items) |node| {
        if (node.data == .await_expression) {
            return true;
        }
    }
    return false;
}

//
// Reads the whole file at `path` with `file_opener` and returns `head` and its bytes, owned by
// the caller, for the source lines of top-level awaits. Returns an empty slice when the file no
// longer opens or reads, since the lines only add to a warning.
//
pub fn __compile_load_file_read_source(
    gpa: Allocator,
    file_opener: FileOpener,
    path: []const u8,
    head: []const u8,
) Allocator.Error![]u8 {
    const buffer = try gpa.alloc(u8, 2 * reread_buffer_size);
    defer gpa.free(buffer);

    const reader = open_module(file_opener, gpa, path, buffer[0..reread_buffer_size]) catch |err| {
        switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return &.{},
        }
    };
    defer close_module(file_opener, gpa, path, reader);

    var framed: framed_reader.FramedReader = undefined;
    framed_reader.init_framed_reader(&framed, head, reader, "", buffer[reread_buffer_size..]);
    return framed.interface.allocRemaining(gpa, .unlimited) catch |err| {
        switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return &.{},
        }
    };
}

//
// Reads a JSON file's text and returns the source of the module whose default export is its
// value, owned by the caller.
//
fn json_module_source(gpa: Allocator, reader: *std.Io.Reader) (Allocator.Error || error{ReadFailed})![]u8 {
    var source: std.Io.Writer.Allocating = .init(gpa);
    errdefer source.deinit();
    source.writer.writeAll(json_module_prefix) catch return error.OutOfMemory;
    _ = reader.streamRemaining(&source.writer) catch |err| switch (err) {
        error.ReadFailed => return error.ReadFailed,
        error.WriteFailed => return error.OutOfMemory,
    };
    source.writer.writeAll(json_module_suffix) catch return error.OutOfMemory;
    return source.toOwnedSlice();
}

//
// The text json_module_source writes before a JSON file's text.
//
pub const json_module_prefix = "export default (";

//
// The text json_module_source writes after a JSON file's text.
//
pub const json_module_suffix = "\n);\n";

//
// Returns the JSON module source `source`, whose JSON text runs from `text_start` to `text_end`
// and is valid JSON, with every object key whose value is "__proto__", however it is escaped, written as the
// computed key `["__proto__"]`. JSON.parse gives such a key an own property, as node does for a
// JSON module, but in an object literal `"__proto__": v` sets the prototype, which ECMA-262's
// __proto__ setter rule decides by the key's value, not its spelling. Returns `source` itself when
// no key needs it, or new memory the caller owns.
//
pub fn json_module_bracket_proto_keys(gpa: Allocator, source: []const u8, text_start: usize, text_end: usize) Allocator.Error![]const u8 {
    var start = text_start;
    if (std.mem.startsWith(u8, source[start..text_end], "\xef\xbb\xbf")) {
        start += 3;
    }
    const text = source[start..text_end];
    var keys: std.ArrayList(usize) = .empty;
    defer keys.deinit(gpa);
    var states: std.ArrayList(JsonPlace) = .empty;
    defer states.deinit(gpa);
    var scanner = std.json.Scanner.initCompleteInput(gpa, text);
    defer scanner.deinit();
    while (true) {
        const before = scanner.cursor;
        const token = scanner.nextAlloc(gpa, .alloc_if_needed) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return source,
        };
        switch (token) {
            .end_of_document => break,
            .object_begin => try states.append(gpa, .key),
            .array_begin => try states.append(gpa, .element),
            .object_end, .array_end => {
                _ = states.pop();
                json_value_done(states.items);
            },
            .string, .allocated_string => |value| {
                defer if (token == .allocated_string) gpa.free(value);
                if (states.items.len > 0 and states.items[states.items.len - 1] == .key) {
                    states.items[states.items.len - 1] = .value;
                    if (std.mem.eql(u8, value, "__proto__")) {
                        const quote = std.mem.indexOfScalarPos(u8, text, before, '"') orelse return source;
                        try keys.append(gpa, start + quote);
                        try keys.append(gpa, start + scanner.cursor);
                    }
                } else {
                    json_value_done(states.items);
                }
            },
            else => json_value_done(states.items),
        }
    }
    if (keys.items.len == 0) {
        return source;
    }
    var result: std.ArrayList(u8) = .empty;
    errdefer result.deinit(gpa);
    try result.ensureTotalCapacity(gpa, source.len + keys.items.len);
    var copied: usize = 0;
    for (keys.items, 0..) |offset, index| {
        result.appendSliceAssumeCapacity(source[copied..offset]);
        result.appendAssumeCapacity(if (index % 2 == 0) '[' else ']');
        copied = offset;
    }
    result.appendSliceAssumeCapacity(source[copied..]);
    return result.toOwnedSlice(gpa);
}

//
// Where json_module_bracket_proto_keys is inside one object or array: before a key, before the
// key's value, or among an array's elements. It needs to know which strings are keys.
//
const JsonPlace = enum { key, value, element };

//
// Marks that a value has ended inside the innermost of `states`, so an object next expects a key.
//
fn json_value_done(states: []JsonPlace) void {
    if (states.len > 0 and states[states.len - 1] == .value) {
        states[states.len - 1] = .key;
    }
}

//
// Returns where JSON text `text` stops being JSON, as JSON.parse reads it (a byte order mark at
// the start is skipped, as node strips one from a JSON module), or null when it is one JSON value
// with only whitespace around it. Lines and columns count from 1.
//
pub fn json_text_error(gpa: Allocator, text: []const u8) Allocator.Error!?diagnostic_module.SourceLocation {
    var start: usize = 0;
    if (std.mem.startsWith(u8, text, "\xef\xbb\xbf")) {
        start = 3;
    }
    var scanner = std.json.Scanner.initCompleteInput(gpa, text[start..]);
    defer scanner.deinit();
    while (true) {
        const token = scanner.next() catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => break,
        };
        if (token == .end_of_document) {
            return null;
        }
    }
    const offset = @min(start + scanner.cursor, text.len);
    var line: u32 = 1;
    var column: u32 = 1;
    for (text[0..offset]) |byte| {
        if (byte == '\n') {
            line += 1;
            column = 1;
        } else {
            column += 1;
        }
    }
    return .{ .line = line, .column = column };
}

//
// Parses the module `tokenizer` reads, one top-level item at a time into `tree`, keeping every
// item and adding each one's node to `items`, because lowering needs the whole module. It passes
// each module request to __compile_load_file_on_import with `import_context`, and fills in the
// LoadResult's diagnostic on a syntax error. With `allows_internal_syntax` the module may use
// `import.require`, which only the source the compiler writes around a CommonJS module does. A
// module whose file is TypeScript, by its extension, goes to the TypeScript parser in
// ts-parser.zig with __compile_load_file_parse_typescript, and every other one to parser.zig.
//
pub fn __compile_load_file_parse(
    gpa: Allocator,
    tokenizer: *tokenizer_module.Tokenizer,
    tree: *syntax_tree.Tree,
    items: *std.ArrayList(syntax_tree.NodeIndex),
    import_context: *ImportContext,
    allows_internal_syntax: bool,
) parser_module.ParseError!void {
    assert(tree.nodes.items.len == 0);
    assert(items.items.len == 0);

    if (module_resolver.is_typescript_path(import_context.importer_path)) {
        return __compile_load_file_parse_typescript(
            gpa,
            tokenizer,
            tree,
            items,
            import_context,
            allows_internal_syntax,
        );
    }
    var parser: parser_module.Parser = undefined;
    try parser_module.init_parser(
        gpa,
        &parser,
        tokenizer,
        tree,
        &import_context.load_result.diagnostic,
        .{
            .context = import_context,
            .on_module_request = __compile_load_file_on_import,
        },
    );
    defer parser_module.deinit_parser(gpa, &parser);
    parser.allows_internal_syntax = allows_internal_syntax;
    parser.commonjs_body = import_context.commonjs_body;

    while (try parser_module.parse_module_item(gpa, &parser)) |item| {
        assert(item < tree.nodes.items.len);
        try items.append(gpa, item);
    }
}

//
// Parses a TypeScript module for __compile_load_file_parse, the same way but with the
// TypeScript parser in ts-parser.zig, which reads TypeScript's types and erases them, so the
// tree holds only the JavaScript that runs.
//
pub fn __compile_load_file_parse_typescript(
    gpa: Allocator,
    tokenizer: *tokenizer_module.Tokenizer,
    tree: *syntax_tree.Tree,
    items: *std.ArrayList(syntax_tree.NodeIndex),
    import_context: *ImportContext,
    allows_internal_syntax: bool,
) ts_parser_module.ParseError!void {
    assert(tree.nodes.items.len == 0);
    assert(module_resolver.is_typescript_path(import_context.importer_path));

    tokenizer.reads_jsx = std.mem.endsWith(u8, import_context.importer_path, ".tsx");
    var parser: ts_parser_module.Parser = undefined;
    try ts_parser_module.init_parser(
        gpa,
        &parser,
        tokenizer,
        tree,
        &import_context.load_result.diagnostic,
        .{
            .context = import_context,
            .on_module_request = __compile_load_file_on_import,
        },
    );
    defer ts_parser_module.deinit_parser(gpa, &parser);
    parser.allows_internal_syntax = allows_internal_syntax;
    parser.commonjs_body = import_context.commonjs_body;

    while (try ts_parser_module.parse_module_item(gpa, &parser)) |item| {
        assert(item < tree.nodes.items.len);
        try items.append(gpa, item);
    }
    const erasable = try ts_parser_module.finish_module(gpa, &parser);
    try __compile_erase_missing_imports(gpa, tree, import_context, erasable);
}

//
// Leaves out each import declaration of `erasable`, none of whose bindings the TypeScript module
// reads as a value, when the module it names does not exist: it turns the declaration into an
// empty statement in `tree` and drops its module request from the imports of the load result.
// The TypeScript compiler leaves such an import out of its JavaScript whether the module exists
// or not, but node runs a TypeScript file's imports as written, and loads a module that exists
// for its side effects, so jsn keeps those and leaves out only the ones node would fail on, as
// docs/language.md explains.
//
pub fn __compile_erase_missing_imports(
    gpa: Allocator,
    tree: *syntax_tree.Tree,
    import_context: *ImportContext,
    erasable: []const ts_parse_elision.ErasableImport,
) Allocator.Error!void {
    const imports = &import_context.load_result.imports;
    for (erasable) |declaration| {
        assert(declaration.node < tree.nodes.items.len);
        var index: usize = 0;
        while (index < imports.items.len) : (index += 1) {
            const found = imports.items[index];
            const location = found.location;
            if (found.is_dynamic or location.line != declaration.specifier_location.line or
                location.column != declaration.specifier_location.column)
            {
                continue;
            }
            if (try __compile_module_exists(gpa, import_context.worker_settings, __compile_key_path(found.path))) {
                break;
            }
            tree.nodes.items[declaration.node].data = .empty_statement;
            __compile_free_import(gpa, found);
            _ = imports.orderedRemove(index);
            break;
        }
    }
}

//
// Returns whether the module at `path`, as the resolver gave it, exists: a built-in module, or a
// file that opens, readable or not.
//
pub fn __compile_module_exists(
    gpa: Allocator,
    worker_settings: *const WorkerSettings,
    path: []const u8,
) Allocator.Error!bool {
    assert(path.len > 0);
    if (node_modules.native_of(path) != null or node_modules.is_builtin_path(path)) {
        return true;
    }
    const file_opener = worker_settings.file_opener;
    var buffer: [64]u8 = undefined;
    const reader = open_module(file_opener, gpa, path, &buffer) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.FileNotFound => return false,
        error.FileUnreadable => return true,
    };
    close_module(file_opener, gpa, path, reader);
    return true;
}

//
// Resolves every request of `lowered`, the module at `importer_path`, into the request paths of
// `load_result`, in order, the way each request asks: `require` for an `import.require` of a
// module the compiler wrote source around (`is_wrapped`), which may also import the internal
// built-in modules, `import` for the rest. It adds each file only
// `import()` or `require` names to the imports of `load_result`, so it is loaded and compiled in
// for the request to find when it runs. A native built-in module and an alias have no parse to record their
// dependencies as imports, so its static requests are added to the imports here, as the parser
// records a JavaScript module's.
//
pub fn __compile_load_file_requests(
    gpa: Allocator,
    load_result: *LoadResult,
    importer_path: []const u8,
    worker_settings: *const WorkerSettings,
    lowered: *const lower_module.LoweredModule,
    is_wrapped: bool,
) Allocator.Error!void {
    assert(importer_path.len > 0);
    assert(load_result.request_paths.items.len == 0);

    try load_result.request_paths.ensureTotalCapacity(gpa, lowered.requested_modules.len);
    for (lowered.requested_modules) |request| {
        const kind: module_resolver.RequestKind = if (request.is_require) .require else .import;
        const path = if (load_result.is_alias) try gpa.dupe(u8, importer_path) else try __compile_resolve_request(
            gpa,
            worker_settings,
            importer_path,
            request.specifier,
            kind,
            __compile_allows_internal(is_wrapped, kind, request.location) or
                (request.is_static and
                    __compile_allows_typescript_import(importer_path, request.specifier)),
        );
        const key = try __compile_module_key(gpa, path, request.attributes);
        load_result.request_paths.appendAssumeCapacity(key);
        const is_native_dependency = request.is_static and
            (load_result.is_alias or node_modules.native_of(importer_path) != null);
        if (request.is_static and !is_native_dependency) {
            continue;
        }
        try load_result.imports.ensureUnusedCapacity(gpa, 1);
        const import_path = try gpa.dupe(u8, key);
        load_result.imports.appendAssumeCapacity(.{
            .path = import_path,
            .location = request.location,
            .is_dynamic = !is_native_dependency,
        });
    }
    try __compile_load_global_modules(gpa, load_result, importer_path, lowered.global_modules);
    if (lowered.uses_dynamic_import or lowered.resolves_names) {
        try __compile_load_import_errors(gpa, load_result);
    }
}

//
// Adds node:internal/errors to the imports of `load_result`, a module whose code holds an
// `import()` or `import.source()` call or may resolve a name as it runs, as a dynamic import, so the
// module is compiled into the program. The runtime's import attribute checks and its resolver make
// their errors with its classes, as node's loader makes ERR_IMPORT_ATTRIBUTE_MISSING and the others
// with lib/internal/errors.js. The program runs the module only when one of them needs it.
//
pub fn __compile_load_import_errors(gpa: Allocator, load_result: *LoadResult) Allocator.Error!void {
    try load_result.imports.ensureUnusedCapacity(gpa, 1);
    const import_path = try gpa.dupe(u8, node_modules.internal_errors_path);
    load_result.imports.appendAssumeCapacity(.{
        .path = import_path,
        .location = .{ .line = 1, .column = 1 },
        .is_dynamic = true,
    });
}

//
// Adds to the imports of `load_result`, the module at `importer_path`, each module in the mask
// `global_modules` over node_modules.global_modules, the modules that define the globals its code
// names, as a dynamic import, so the module is compiled into the program, which runs it before
// its entry module. A module that defines globals adds none: it reaches the global object through
// globalThis, which names every global, and imports what it needs from another such module.
//
pub fn __compile_load_global_modules(
    gpa: Allocator,
    load_result: *LoadResult,
    importer_path: []const u8,
    global_modules: u64,
) Allocator.Error!void {
    assert(global_modules & ~node_modules.all_global_modules == 0);

    if (node_modules.defines_globals(importer_path)) {
        return;
    }
    var mask = global_modules;
    while (mask != 0) : (mask &= mask - 1) {
        const path = node_modules.global_module_path(@ctz(mask));
        try load_result.imports.ensureUnusedCapacity(gpa, 1);
        const import_path = try gpa.dupe(u8, path);
        load_result.imports.appendAssumeCapacity(.{
            .path = import_path,
            .location = .{ .line = 1, .column = 1 },
            .is_dynamic = true,
        });
    }
}

//
// Where an import found by __compile_load_file goes: the path of the file the import is in, and
// the LoadResult to record it in.
//
pub const ImportContext = struct {
    //
    // The path of the file the parser is reading.
    //
    importer_path: []const u8,

    //
    // The LoadResult of that file.
    //
    load_result: *LoadResult,

    //
    // The settings the worker resolves the import with.
    //
    worker_settings: *const WorkerSettings,

    //
    // Whether the file is what the compiler wrote around a CommonJS module, which may import the
    // internal built-in modules.
    //
    allows_internal: bool = false,

    //
    // Where the `{` that opens the function the compiler wraps a CommonJS module in stands in
    // the file, or null for any other file. The parser reads that function's body as non-strict mode
    // code, as node runs a CommonJS module.
    //
    commonjs_body: ?SourceLocation = null,
};

//
// Resolves `specifier`, the module specifier of an import or export at `location`, against the
// directory of the file the ImportContext `context` names, and records the import in its
// LoadResult, with why node refuses its import attributes `attributes` when it does, as the
// ModuleRequestListener __compile_load_file_parse gives the parser. The program then holds
// node:internal/errors, which node's error for them comes from.
//
pub fn __compile_load_file_on_import(
    context: *anyopaque,
    gpa: Allocator,
    specifier: []const u8,
    attributes: []const syntax_tree.RequestAttribute,
    location: SourceLocation,
) Allocator.Error!void {
    assert(location.line >= 1);

    const import_context: *ImportContext = @ptrCast(@alignCast(context));
    const imports = &import_context.load_result.imports;
    try imports.ensureUnusedCapacity(gpa, 1);

    const path = try __compile_resolve_request(
        gpa,
        import_context.worker_settings,
        import_context.importer_path,
        specifier,
        .import,
        __compile_allows_internal(import_context.allows_internal, .import, location) or
            __compile_allows_typescript_import(import_context.importer_path, specifier),
    );
    const key = try __compile_module_key(gpa, path, attributes);
    const refusal = __compile_check_attributes(gpa, __compile_key_path(key), attributes) catch |err| {
        gpa.free(key);
        return err;
    };
    imports.appendAssumeCapacity(.{
        .path = key,
        .location = location,
        .is_dynamic = false,
        .refusal = refusal,
    });
    if (refusal != null) {
        try __compile_load_import_errors(gpa, import_context.load_result);
    }
}

//
// Returns whether the module at `path` runs once for each `type` import attribute it is imported
// with: a TypeScript file, whose formats node's formatTypeMap leaves out, so node takes any type
// for one and its loader keeps a module for each.
//
pub fn __compile_takes_any_type(path: []const u8) bool {
    if (node_modules.is_builtin_path(path) or module_resolver.is_url_path(path)) {
        return false;
    }
    return std.mem.endsWith(u8, path, ".ts") or std.mem.endsWith(u8, path, ".mts") or
        std.mem.endsWith(u8, path, ".cts");
}

//
// Returns the key the module has in the program that `path`, which it takes and which
// __compile_resolve_request gave, names when it is imported with `attributes`, as node's loader keys
// its cache by the URL and the `type` attribute: `path` itself, or, for a TypeScript file imported
// with a type, the path, a zero byte, the query and the fragment, another zero byte and the type. The
// caller owns the result.
//
pub fn __compile_module_key(
    gpa: Allocator,
    path: []u8,
    attributes: []const syntax_tree.RequestAttribute,
) Allocator.Error![]u8 {
    const import_type = syntax_tree.type_attribute(attributes) orelse return path;
    const file_path = __compile_key_path(path);
    if (!__compile_takes_any_type(file_path)) {
        return path;
    }
    defer gpa.free(path);
    const no_suffix: []const u8 = if (file_path.len == path.len) "\x00" else "";
    return std.mem.concat(gpa, u8, &.{ path, no_suffix, "\x00", import_type });
}

//
// Returns the path in the module key `key`.
//
pub fn __compile_key_path(key: []const u8) []const u8 {
    const end = std.mem.indexOfScalar(u8, key, 0) orelse return key;
    return key[0..end];
}

//
// The compile errors of a static import whose attributes node refuses.
//
pub const attribute_unsupported_message = "The only import attribute is `type`.";
pub const attribute_missing_message = "An import of a JSON file needs `with { type: \"json\" }` " ++
    "after the file's path.";
pub const attribute_type_unsupported_message = "The only import type is \"json\".";
pub const attribute_type_incompatible_message = "Only a JSON file is imported with the type " ++
    "\"json\".";

//
// Checks the import attributes `attributes` of a static import of the module at `path` as node's
// validateAttributes does (lib/internal/modules/esm/assert.js): an attribute other than `type` is
// refused; then a TypeScript file takes any type, a JSON file needs the type json, and any other
// module takes none. Returns null when node takes them, or why it refuses them, whose attributes
// the caller owns.
//
pub fn __compile_check_attributes(
    gpa: Allocator,
    path: []const u8,
    attributes: []const syntax_tree.RequestAttribute,
) Allocator.Error!?AttributeRefusal {
    const import_type = syntax_tree.type_attribute(attributes);
    const is_json = !node_modules.is_builtin_path(path) and module_resolver.format_of_extension(path) == .json;
    var has_right_type = import_type == null;
    if (__compile_takes_any_type(path)) {
        has_right_type = true;
    } else if (is_json) {
        has_right_type = import_type != null and std.mem.eql(u8, import_type.?, "json");
    }
    const has_other = attributes.len > @intFromBool(import_type != null);
    if (has_right_type and !has_other) {
        return null;
    }
    var message: []const u8 = attribute_type_incompatible_message;
    if (has_other) {
        message = attribute_unsupported_message;
    } else if (import_type == null) {
        message = attribute_missing_message;
    } else if (!std.mem.eql(u8, import_type.?, "json")) {
        message = attribute_type_unsupported_message;
    }
    var encoded: std.ArrayList(u8) = .empty;
    errdefer encoded.deinit(gpa);
    for (attributes) |attribute| {
        for ([_][]const u8{ attribute.key, attribute.value }) |text| {
            var length: [4]u8 = undefined;
            std.mem.writeInt(u32, &length, @intCast(text.len), .little);
            try encoded.appendSlice(gpa, &length);
            try encoded.appendSlice(gpa, text);
        }
    }
    return .{
        .message = message,
        .has_right_type = has_right_type,
        .attributes = try encoded.toOwnedSlice(gpa),
    };
}

//
// Loads the entry file and every file it imports, directly or through other imports, into
// `load_state`. It sends each file in the queue to the `worker_count` workers through `channels`,
// one job for each worker at a time, and adds the files each report names to the queue. When
// there are no workers, it loads each file itself with `gpa` and `worker_settings`, keeping the
// LoadResults in `own_results`. It returns once every file is loaded and no job is left with a
// worker. Returns error.OutOfMemory when it or any worker ran out of memory.
//
pub fn __compile_load_files(
    gpa: Allocator,
    io: std.Io,
    load_state: *LoadState,
    channels: *LoadChannels,
    worker_count: u32,
    own_results: *std.ArrayList(*LoadResult),
    entry_path: []const u8,
    worker_settings: *const WorkerSettings,
) Allocator.Error!void {
    assert(load_state.files.items.len == 0);
    assert(channels.jobs.capacity() >= @max(worker_count, 1));

    const slashed_path = try module_resolver.slash_path(gpa, module_resolver.on_windows, entry_path);
    defer gpa.free(slashed_path);
    const typed_path = try module_resolver.resolve_path(gpa, module_resolver.on_windows, "", slashed_path);
    const path = try __compile_real_path(gpa, worker_settings, typed_path);
    defer gpa.free(path);
    const entry_index = try __compile_queue_file(gpa, load_state, path);
    assert(entry_index == 0);

    var buffer: [read_buffer_size]u8 = undefined;
    const job_limit = @max(worker_count, 1);
    var job_count: u32 = 0;
    var out_of_memory = false;
    while (true) {
        while (!out_of_memory and job_count < job_limit and
            load_state.next_file_index < load_state.files.items.len)
        {
            const load_job = __compile_next_job(load_state);
            channels.jobs.putOneUncancelable(io, load_job) catch unreachable;
            job_count += 1;
        }
        if (job_count == 0) {
            if (!out_of_memory and try __compile_queue_package_files(gpa, load_state, worker_settings)) {
                continue;
            }
            break;
        }
        if (worker_count == 0) {
            const loaded = __compile_load_next_job(
                gpa,
                io,
                channels,
                own_results,
                worker_settings,
                &buffer,
            );
            assert(loaded);
        }
        const load_report = channels.reports.getOneUncancelable(io) catch unreachable;
        job_count -= 1;
        __compile_record_report(gpa, load_state, load_report) catch {
            out_of_memory = true;
        };
    }
    if (out_of_memory) {
        return error.OutOfMemory;
    }
    assert(load_state.next_file_index == load_state.files.items.len);
}

//
// Adds to the queue the package.json files of the modules loaded, as JSON modules that only the entry
// module may load, when the program may resolve a name as it runs, since node's resolver reads them
// and the program may run where the files are not. Returns whether it added any. A package.json that
// is no JSON, or that no module's path leads to, is read from the disk when the program runs.
//
pub fn __compile_queue_package_files(
    gpa: Allocator,
    load_state: *LoadState,
    worker_settings: *const WorkerSettings,
) Allocator.Error!bool {
    var paths: std.ArrayList([]u8) = .empty;
    defer {
        for (paths.items) |path| {
            gpa.free(path);
        }
        paths.deinit(gpa);
    }
    var resolves_names = false;
    for (load_state.files.items) |file| {
        const module_code = file.module_code orelse continue;
        resolves_names = resolves_names or module_code.lowered.resolves_names;
    }
    if (!resolves_names) {
        return false;
    }
    const file_system = __compile_file_system(&worker_settings.file_opener);
    for (load_state.files.items) |file| {
        if (node_modules.is_builtin_path(file.path) or module_resolver.is_url_path(file.path)) {
            continue;
        }
        try module_resolver.find_package_files(gpa, file_system, file.path, .{
            .parent_depth = worker_settings.parent_depth,
        }, &paths);
    }
    // The workers finish in any order, and the program's modules are in the order of its imports.
    std.sort.heap([]u8, paths.items, {}, __compile_path_less);
    const file_count = load_state.files.items.len;
    for (paths.items) |path| {
        if (load_state.file_indexes.contains(path)) {
            continue;
        }
        const entry = load_state.files.items[0];
        try entry.imports.ensureUnusedCapacity(gpa, 1);
        const file_index = try __compile_queue_file(gpa, load_state, path);
        entry.imports.appendAssumeCapacity(.{
            .file_index = file_index,
            .location = .{ .line = 1, .column = 1 },
            .is_dynamic = true,
        });
    }
    return load_state.files.items.len > file_count;
}

//
// Returns whether the path `left` sorts before `right`.
//
pub fn __compile_path_less(_: void, left: []u8, right: []u8) bool {
    return std.mem.lessThan(u8, left, right);
}

//
// Takes the next file waiting in `load_state` and returns the job that tells a worker to load it.
//
pub fn __compile_next_job(load_state: *LoadState) LoadJob {
    assert(load_state.next_file_index < load_state.files.items.len);

    const file_index = load_state.next_file_index;
    const file = load_state.files.items[file_index];
    load_state.next_file_index += 1;
    return .{
        .file_index = file_index,
        .path = file.path,
        .instance = file.instance,
    };
}

//
// Records what a worker made of a file in `load_state`: the outcome, the module or the syntax
// error, and each import, adding each imported file to the queue. Returns error.OutOfMemory when
// the report has no result or recording it runs out of memory.
//
pub fn __compile_record_report(
    gpa: Allocator,
    load_state: *LoadState,
    load_report: LoadReport,
) Allocator.Error!void {
    assert(load_report.file_index < load_state.files.items.len);

    const load_result = load_report.result orelse return error.OutOfMemory;
    const file = load_state.files.items[load_report.file_index];
    assert(file.outcome == .waiting);
    try file.imports.ensureTotalCapacity(gpa, load_result.imports.items.len);
    for (load_result.imports.items) |found_import| {
        const file_index = try __compile_queue_file(gpa, load_state, found_import.path);
        file.imports.appendAssumeCapacity(.{
            .file_index = file_index,
            .location = found_import.location,
            .is_dynamic = found_import.is_dynamic,
            .refusal = found_import.refusal,
        });
    }
    file.outcome = load_result.outcome;
    switch (load_result.outcome) {
        .compiled => {
            file.module_code = &load_result.module_code;
            file.request_paths = load_result.request_paths.items;
        },
        .invalid_syntax => {
            file.diagnostic = load_result.diagnostic;
        },
        .missing_runtime_function => {
            file.diagnostic = .{
                .location = .{
                    .line = 1,
                    .column = 1,
                },
                .message = load_result.message,
            };
        },
        else => {},
    }
}

//
// Adds the module with the key `path`, as __compile_module_key makes it, to the back of the queue
// unless the queue has held it before, and returns its index in `load_state.files`, so each module
// is loaded once however many imports name it. It keeps a copy of the key for a new file.
//
pub fn __compile_queue_file(
    gpa: Allocator,
    load_state: *LoadState,
    path: []const u8,
) Allocator.Error!u32 {
    assert(path.len > 0);

    if (load_state.file_indexes.get(path)) |file_index| {
        return file_index;
    }
    try load_state.files.ensureUnusedCapacity(gpa, 1);
    try load_state.file_indexes.ensureUnusedCapacity(gpa, 1);
    const owned_key = try gpa.dupe(u8, path);
    errdefer gpa.free(owned_key);
    const file = try gpa.create(LoadedFile);
    const file_path = __compile_key_path(owned_key);
    file.* = .{
        .key = owned_key,
        .path = file_path,
        .instance = if (file_path.len == owned_key.len) null else owned_key[file_path.len + 1 ..],
        .outcome = .waiting,
        .diagnostic = undefined,
        .imports = .empty,
        .module_code = null,
    };
    const file_index: u32 = @intCast(load_state.files.items.len);
    load_state.files.appendAssumeCapacity(file);
    load_state.file_indexes.putAssumeCapacityNoClobber(owned_key, file_index);
    assert(load_state.files.items[file_index] == file);
    return file_index;
}

//
// The message for an import of a file that does not exist.
//
pub const file_not_found_message = "No file exists at this module path. Check the path " ++
    "against the files beside this module.";

//
// The message for an import of a file whose extension node's loader knows no format for.
//
pub const unknown_extension_message = "Node.js knows no module format for this file's extension. " ++
    "Import a .js, .mjs, .cjs, .json, .ts, .mts or .cts file.";

//
// Returns the message for an import that names `path`, which there is no module at.
//
pub fn __compile_not_found_message(path: []const u8) []const u8 {
    const is_unknown = std.mem.startsWith(u8, path, module_resolver.unknown_extension_prefix);
    return if (is_unknown) unknown_extension_message else file_not_found_message;
}

//
// The message for an import of a file that cannot be opened or read.
//
pub const file_unreadable_message = "The file at this module path cannot be read. Check that " ++
    "it is a file and can be read.";

//
// A module only `import()` or `require` reaches that cannot run, because it or a module it
// imports statically could not be loaded or linked. Node rejects the `import()` of such a module
// when it runs, so the program still compiles: the module takes a module index after the modules
// that run, with no code, and the runtime rejects with the error described here.
//
pub const LoadFailure = struct {
    //
    // The index in LoadState.files of the module that cannot run, the one a request names.
    //
    file_index: u32,

    //
    // The index in LoadState.files of the file the error is in: the module itself, or a module
    // it imports statically, directly or through others.
    //
    error_file_index: u32,

    //
    // The error and where it is in that file.
    //
    diagnostic: Diagnostic,

    //
    // Why the module cannot run, which decides the error the runtime gives.
    //
    kind: linker.FailureKind,

    //
    // For import attributes node refuses, what they are, and the index in LoadState.files of the
    // module they are for.
    //
    refusal: ?AttributeRefusal = null,
    refused_file_index: u32 = 0,
};

//
// The modules of the program as __compile_load_order and __compile_plan work them out: the
// modules that run, in load order, and the modules only `import()` or `require` reaches that
// cannot run, which take the module indexes after them. free_load_plan frees both lists.
//
pub const LoadPlan = struct {
    //
    // The index in LoadState.files of each module that runs, in load order, the entry file first.
    //
    order: []u32,

    //
    // The modules that cannot run, in the order the walk first reached them.
    //
    failures: []LoadFailure,
};

//
// Frees the lists of `plan`.
//
pub fn free_load_plan(gpa: Allocator, plan: *LoadPlan) void {
    gpa.free(plan.order);
    gpa.free(plan.failures);
    plan.* = undefined;
}

//
// The first error __compile_first_load_error finds in the files a module imports statically.
//
pub const LoadError = struct {
    //
    // The index in `files` of the file the error is in.
    //
    file_index: u32,

    //
    // The error and where it is.
    //
    diagnostic: Diagnostic,

    //
    // What kind of error it is.
    //
    kind: LoadErrorKind,

    //
    // For import attributes node refuses, what they are, and the index in `files` of the module
    // they are for.
    //
    refusal: ?AttributeRefusal = null,
    refused_file_index: u32 = 0,
};

//
// A static import whose attributes node refuses unless its loader has a job for the module under
// their type, which an earlier import() may have made. The runtime checks it as it loads the
// importing module (mark_job in import-attributes.zig).
//
pub const LoadCondition = struct {
    //
    // How many modules have loaded when node's loader comes to the import.
    //
    position: u32,

    //
    // The index in `files` of the module the import names.
    //
    file_index: u32,

    //
    // What node refuses, when it does.
    //
    refusal: AttributeRefusal,
};

//
// What kind of error stops a file from loading.
//
pub const LoadErrorKind = enum {
    //
    // A static import names a file that does not exist or cannot be read.
    //
    resolution,

    //
    // The file breaks the grammar.
    //
    syntax,

    //
    // The file's code calls a runtime function the runtime image does not have, which is a fault
    // of the compiler, so it fails the compile wherever the file is.
    //
    missing_runtime_function,

    //
    // A static import has import attributes node refuses.
    //
    attributes,
};

//
// Returns the first error in the files the file at `root` imports statically, directly or through
// other files, itself included, or null when every one of them loaded: breadth first from the
// root, in the order each file declares its imports, and within a file each import it read before
// the file's own syntax error, because the parser read those imports before it reached the error.
// `is_queued` is scratch space of one flag for each file, which it leaves all false.
//
pub fn __compile_first_load_error(
    gpa: Allocator,
    files: []const *LoadedFile,
    root: u32,
    is_queued: []bool,
) Allocator.Error!?LoadError {
    assert(root < files.len);
    assert(is_queued.len == files.len);

    var queue: std.ArrayList(u32) = .empty;
    defer {
        for (queue.items) |file_index| {
            is_queued[file_index] = false;
        }
        queue.deinit(gpa);
    }
    try queue.append(gpa, root);
    is_queued[root] = true;
    var position: usize = 0;
    while (position < queue.items.len) : (position += 1) {
        const file_index = queue.items[position];
        const file = files[file_index];
        for (file.imports.items) |import| {
            if (import.is_dynamic) {
                continue;
            }
            const imported_file = files[import.file_index];
            var message: ?[]const u8 = null;
            if (imported_file.outcome == .not_found) {
                message = __compile_not_found_message(imported_file.path);
            }
            if (imported_file.outcome == .unreadable) {
                message = file_unreadable_message;
            }
            if (message) |import_message| {
                return .{
                    .file_index = file_index,
                    .diagnostic = .{
                        .location = import.location,
                        .message = import_message,
                    },
                    .kind = .resolution,
                };
            }
            if (!is_queued[import.file_index]) {
                is_queued[import.file_index] = true;
                try queue.append(gpa, import.file_index);
            }
        }
        switch (file.outcome) {
            .invalid_syntax => {
                return .{
                    .file_index = file_index,
                    .diagnostic = file.diagnostic,
                    .kind = .syntax,
                };
            },
            .missing_runtime_function => {
                return .{
                    .file_index = file_index,
                    .diagnostic = file.diagnostic,
                    .kind = .missing_runtime_function,
                };
            },
            else => {},
        }
        assert(file.outcome == .compiled);
    }
    return null;
}

//
// Returns the error the file `file` itself gives, at `file_index`, which its imports have no part
// in: a syntax error, or a call of a runtime function the runtime image does not have.
//
pub fn __compile_own_load_error(file: *const LoadedFile, file_index: u32) ?LoadError {
    const kind: LoadErrorKind = switch (file.outcome) {
        .invalid_syntax => .syntax,
        .missing_runtime_function => .missing_runtime_function,
        else => return null,
    };
    return .{
        .file_index = file_index,
        .diagnostic = file.diagnostic,
        .kind = kind,
    };
}

//
// Loads the file at `root` and what it imports statically as node's ModuleJobSync does (syncLink
// in lib/internal/modules/esm/module_job.js): a file whose source compiles joins the loader's
// cache, then each of its imports is resolved, found in the cache under its type or checked
// against its import attributes, and loaded with what it imports before the next one. `is_loaded`
// is the cache, a flag for each file, and gets the files loaded here. Adds each file to `loaded`
// once all it imports is loaded. Returns the first error, which stops the walk and takes the files
// still loading out of the cache again, or null.
//
pub fn __compile_walk_load(
    gpa: Allocator,
    files: []const *LoadedFile,
    root: u32,
    is_loaded: []bool,
    loaded: *std.ArrayList(u32),
    conditions: *std.ArrayList(LoadCondition),
) Allocator.Error!?LoadError {
    assert(root < files.len);
    assert(is_loaded.len == files.len);

    //
    // A file that is loading, and the index of its next import.
    //
    const Frame = struct {
        file: u32,
        next_import: usize,
    };
    if (is_loaded[root]) {
        return null;
    }
    if (__compile_own_load_error(files[root], root)) |load_error| {
        return load_error;
    }
    var stack: std.ArrayList(Frame) = .empty;
    defer {
        for (stack.items) |frame| {
            is_loaded[frame.file] = false;
        }
        stack.deinit(gpa);
    }
    try stack.append(gpa, .{
        .file = root,
        .next_import = 0,
    });
    is_loaded[root] = true;
    while (stack.items.len > 0) {
        const frame = &stack.items[stack.items.len - 1];
        const file_index = frame.file;
        const file = files[file_index];
        assert(file.outcome == .compiled);
        if (frame.next_import == file.imports.items.len) {
            try loaded.append(gpa, file_index);
            _ = stack.pop();
            continue;
        }
        const import = file.imports.items[frame.next_import];
        frame.next_import += 1;
        if (import.is_dynamic) {
            continue;
        }
        const target = import.file_index;
        const imported_file = files[target];
        const missing_message: ?[]const u8 = switch (imported_file.outcome) {
            .not_found => __compile_not_found_message(files[target].path),
            .unreadable => file_unreadable_message,
            else => null,
        };
        if (missing_message) |message| {
            return .{
                .file_index = file_index,
                .diagnostic = .{
                    .location = import.location,
                    .message = message,
                },
                .kind = .resolution,
            };
        }
        if (import.refusal) |refusal| {
            // Another import() may have loaded the module by the time this one runs, and node then
            // checks nothing, so the runtime decides.
            if (!is_loaded[target] and refusal.has_right_type and root != 0) {
                try conditions.append(gpa, .{
                    .position = @intCast(loaded.items.len),
                    .file_index = target,
                    .refusal = refusal,
                });
            } else if (!is_loaded[target] or !refusal.has_right_type) {
                return .{
                    .file_index = file_index,
                    .diagnostic = .{
                        .location = import.location,
                        .message = refusal.message,
                    },
                    .kind = .attributes,
                    .refusal = refusal,
                    .refused_file_index = target,
                };
            }
        }
        if (is_loaded[target]) {
            continue;
        }
        if (__compile_own_load_error(imported_file, target)) |load_error| {
            return load_error;
        }
        is_loaded[target] = true;
        try stack.append(gpa, .{
            .file = target,
            .next_import = 0,
        });
    }
    return null;
}

//
// Loads the entry file and what it imports statically as __compile_walk_load does, leaving in
// `is_loaded` the files node's ES module loader has before the program's code runs: none when the
// entry file is a CommonJS module, which node's CommonJS loader runs. Returns the first error.
//
pub fn __compile_walk_entry(gpa: Allocator, files: []const *LoadedFile, is_loaded: []bool) Allocator.Error!?LoadError {
    @memset(is_loaded, false);
    var loaded: std.ArrayList(u32) = .empty;
    defer loaded.deinit(gpa);
    var conditions: std.ArrayList(LoadCondition) = .empty;
    defer conditions.deinit(gpa);
    const load_error = try __compile_walk_load(gpa, files, 0, is_loaded, &loaded, &conditions);
    assert(conditions.items.len == 0);
    if (load_error == null and files[0].module_code.?.lowered.is_commonjs) {
        @memset(is_loaded, false);
    }
    return load_error;
}

//
// Returns the load order indexes of the modules of the program node's loader has loaded by the
// time the module at `root`, which cannot run, fails, other than the module itself: the jobs its
// linking makes, which stay in the loader's cache. `positions` holds the load order index of each
// file. The caller owns the list.
//
pub fn __compile_loaded_modules(
    gpa: Allocator,
    files: []const *LoadedFile,
    root: u32,
    positions: []const u32,
    conditions: *std.ArrayList(LoadCondition),
) Allocator.Error![]u32 {
    const is_loaded = try gpa.alloc(bool, files.len);
    defer gpa.free(is_loaded);
    const entry_error = try __compile_walk_entry(gpa, files, is_loaded);
    assert(entry_error == null);
    var loaded: std.ArrayList(u32) = .empty;
    errdefer loaded.deinit(gpa);
    _ = try __compile_walk_load(gpa, files, root, is_loaded, &loaded, conditions);
    var count: usize = 0;
    var condition: usize = 0;
    for (loaded.items, 0..) |file_index, order| {
        while (condition < conditions.items.len and conditions.items[condition].position == order) : (condition += 1) {
            conditions.items[condition].position = @intCast(count);
        }
        const position = positions[file_index];
        if (file_index != root and position != linker.missing_module) {
            loaded.items[count] = position;
            count += 1;
        }
    }
    for (conditions.items[condition..]) |*rest| {
        rest.position = @intCast(count);
    }
    loaded.shrinkRetainingCapacity(count);
    return loaded.toOwnedSlice(gpa);
}

//
// Points `module_diagnostic` at `load_error` and returns the compile error it gives: a syntax
// error in error.InvalidSyntax, any other in error.InvalidProgram.
//
pub fn __compile_report_load_error(
    module_diagnostic: *ModuleDiagnostic,
    load_error: LoadError,
) CompileError {
    __compile_load_order_report(module_diagnostic, load_error.file_index, load_error.diagnostic);
    if (load_error.kind == .syntax) {
        return error.InvalidSyntax;
    }
    return error.InvalidProgram;
}

//
// Works out the modules of the program from the loaded files: the entry file first, then breadth
// first through the imports, in the order each file declares them, with the static imports of a
// file before the files its `import()` calls name. A file only `import()` or `require` names that
// could not be opened or read is left out, because its request fails when it runs. A file only
// they name that cannot run, because it or a file it imports statically could not be loaded,
// becomes a LoadFailure, as node rejects the `import()` when it runs, and the walk does not go
// into it. Returns the plan, which the caller frees with free_load_plan.
//
// What the entry file imports statically must load, so the first error in it, breadth first as
// __compile_first_load_error finds it, fails the compile, pointing `module_diagnostic` at it with
// the module's index in `files`: an import of a file that could not be opened or read, or a call
// of a runtime function the runtime image does not have, in error.InvalidProgram, or a syntax
// error, in error.InvalidSyntax. A call of a missing runtime function fails the compile wherever
// it is.
//
pub fn __compile_load_order(
    gpa: Allocator,
    files: []const *LoadedFile,
    module_diagnostic: *ModuleDiagnostic,
) (Allocator.Error || CompileError)!LoadPlan {
    assert(files.len >= 1);

    const is_queued = try gpa.alloc(bool, files.len);
    defer gpa.free(is_queued);
    @memset(is_queued, false);
    if (try __compile_first_load_error(gpa, files, 0, is_queued)) |load_error| {
        return __compile_report_load_error(module_diagnostic, load_error);
    }
    const failure_of = try gpa.alloc(?LoadFailure, files.len);
    defer gpa.free(failure_of);
    @memset(failure_of, null);
    return __compile_plan(gpa, files, failure_of, module_diagnostic);
}

//
// Walks the imports from the entry file, as __compile_load_order says, and returns the plan.
// `failure_of` holds, for each file the caller already knows cannot run, its LoadFailure, and the
// walk fills in the others it finds: each file a dynamic request reaches is checked once with
// __compile_walk_load. The files the entry file imports statically must already have loaded. An
// import among them whose attributes node refuses fails the compile, in error.InvalidProgram.
//
pub fn __compile_plan(
    gpa: Allocator,
    files: []const *LoadedFile,
    failure_of: []?LoadFailure,
    module_diagnostic: *ModuleDiagnostic,
) (Allocator.Error || CompileError)!LoadPlan {
    assert(files.len >= 1);
    assert(failure_of.len == files.len);
    assert(failure_of[0] == null);

    const is_checked = try gpa.alloc(bool, files.len);
    defer gpa.free(is_checked);
    @memset(is_checked, false);
    const is_ordered = try gpa.alloc(bool, files.len);
    defer gpa.free(is_ordered);
    @memset(is_ordered, false);
    const is_listed = try gpa.alloc(bool, files.len);
    defer gpa.free(is_listed);
    @memset(is_listed, false);

    var load_order: std.ArrayList(u32) = try .initCapacity(gpa, files.len);
    errdefer load_order.deinit(gpa);
    var failures: std.ArrayList(LoadFailure) = .empty;
    errdefer failures.deinit(gpa);

    // The files node's loader has before any import() runs, and a copy each import() starts from.
    const is_loaded_at_start = try gpa.alloc(bool, files.len);
    defer gpa.free(is_loaded_at_start);
    if (try __compile_walk_entry(gpa, files, is_loaded_at_start)) |load_error| {
        assert(load_error.kind == .attributes);
        return __compile_report_load_error(module_diagnostic, load_error);
    }
    const is_loaded = try gpa.alloc(bool, files.len);
    defer gpa.free(is_loaded);
    var loaded: std.ArrayList(u32) = .empty;
    defer loaded.deinit(gpa);
    var conditions: std.ArrayList(LoadCondition) = .empty;
    defer conditions.deinit(gpa);

    load_order.appendAssumeCapacity(0);
    is_ordered[0] = true;
    is_checked[0] = true;
    var position: u32 = 0;
    while (position < load_order.items.len) : (position += 1) {
        const file_index = load_order.items[position];
        const file = files[file_index];
        assert(file.outcome == .compiled);
        for (file.imports.items) |import| {
            const target = import.file_index;
            const imported_file = files[target];
            if (imported_file.outcome == .not_found or imported_file.outcome == .unreadable) {
                assert(import.is_dynamic);
                continue;
            }
            if (import.is_dynamic and !is_checked[target] and !is_ordered[target] and
                failure_of[target] == null)
            {
                is_checked[target] = true;
                @memcpy(is_loaded, is_loaded_at_start);
                loaded.clearRetainingCapacity();
                conditions.clearRetainingCapacity();
                if (try __compile_walk_load(gpa, files, target, is_loaded, &loaded, &conditions)) |load_error| {
                    const kind: linker.FailureKind = switch (load_error.kind) {
                        .resolution => .resolution,
                        .syntax => .syntax,
                        .attributes => .attributes,
                        .missing_runtime_function => {
                            return __compile_report_load_error(module_diagnostic, load_error);
                        },
                    };
                    failure_of[target] = .{
                        .file_index = target,
                        .error_file_index = load_error.file_index,
                        .diagnostic = load_error.diagnostic,
                        .kind = kind,
                        .refusal = load_error.refusal,
                        .refused_file_index = load_error.refused_file_index,
                    };
                }
            }
            if (failure_of[target]) |failure| {
                assert(import.is_dynamic);
                if (!is_listed[target]) {
                    is_listed[target] = true;
                    try failures.append(gpa, failure);
                    if (failure.kind == .attributes) {
                        const errors_index = __compile_errors_file(files);
                        if (!is_ordered[errors_index]) {
                            is_ordered[errors_index] = true;
                            load_order.appendAssumeCapacity(errors_index);
                        }
                    }
                }
                continue;
            }
            if (!is_ordered[target]) {
                is_ordered[target] = true;
                load_order.appendAssumeCapacity(target);
            }
        }
    }
    assert(load_order.items.len <= files.len);
    const order = try load_order.toOwnedSlice(gpa);
    errdefer gpa.free(order);
    return .{
        .order = order,
        .failures = try failures.toOwnedSlice(gpa),
    };
}

//
// Returns the index in `files` of node:internal/errors, which every file with refused import
// attributes loads.
//
pub fn __compile_errors_file(files: []const *LoadedFile) u32 {
    for (files, 0..) |file, index| {
        if (std.mem.eql(u8, file.path, node_modules.internal_errors_path)) {
            return @intCast(index);
        }
    }
    unreachable;
}

//
// Returns, for each file in `files_len` files, its module index in `plan`: its place in load
// order, the place after the modules that run of a module that cannot run, or
// linker.missing_module for a file that is not part of the program. The caller owns the list.
//
pub fn __compile_positions(
    gpa: Allocator,
    files_len: usize,
    plan: *const LoadPlan,
) Allocator.Error![]u32 {
    assert(plan.order.len <= files_len);

    const positions = try gpa.alloc(u32, files_len);
    @memset(positions, linker.missing_module);
    for (plan.order, 0..) |file_index, position| {
        positions[file_index] = @intCast(position);
    }
    for (plan.failures, plan.order.len..) |failure, position| {
        positions[failure.file_index] = @intCast(position);
    }
    return positions;
}

//
// The first link error __compile_first_link_error finds in the modules a module imports
// statically.
//
pub const LinkError = struct {
    //
    // The load order index of the module the error is in.
    //
    module_index: u32,

    //
    // The import or export whose name does not resolve, and the message.
    //
    diagnostic: Diagnostic,
};

//
// Finds the modules of `plan` only `import()` or `require` reaches that cannot be linked, because
// a name one of the modules it imports statically, or the module itself, imports or re-exports
// does not resolve, and makes each a LoadFailure, as node rejects the `import()` of such a module
// when it links it. Then it works out the plan again without them, so the modules only they reach
// are left out too. A link error in what the entry module imports statically is left for
// link_program to report, as a compile error, as before.
//
pub fn __compile_link_failures(
    gpa: Allocator,
    load_state: *const LoadState,
    plan: *LoadPlan,
    module_diagnostic: *ModuleDiagnostic,
) (Allocator.Error || CompileError)!void {
    const files = load_state.files.items;
    const order = plan.order;
    assert(order.len >= 1);

    const positions = try __compile_positions(gpa, files.len, plan);
    defer gpa.free(positions);
    var request_modules: std.ArrayList(u32) = .empty;
    defer request_modules.deinit(gpa);
    for (order) |file_index| {
        for (files[file_index].request_paths) |request_path| {
            try request_modules.append(gpa, __compile_link_request(load_state, positions, request_path));
        }
    }
    const inputs = try gpa.alloc(module_linker.ModuleInput, order.len);
    defer gpa.free(inputs);
    var request_start: usize = 0;
    for (order, inputs) |file_index, *input| {
        const module_code = files[file_index].module_code orelse unreachable;
        const request_count = module_code.lowered.requested_modules.len;
        input.* = .{
            .lowered = &module_code.lowered,
            .request_modules = request_modules.items[request_start..][0..request_count],
        };
        request_start += request_count;
    }
    assert(request_start == request_modules.items.len);

    const link_errors = try gpa.alloc(?Diagnostic, order.len);
    defer gpa.free(link_errors);
    try module_linker.find_link_errors(gpa, inputs, link_errors);
    const is_visited = try gpa.alloc(bool, order.len);
    defer gpa.free(is_visited);
    @memset(is_visited, false);
    if (try __compile_first_link_error(gpa, inputs, link_errors, 0, is_visited) != null) {
        return;
    }

    const failure_of = try gpa.alloc(?LoadFailure, files.len);
    defer gpa.free(failure_of);
    @memset(failure_of, null);
    for (plan.failures) |failure| {
        failure_of[failure.file_index] = failure;
    }
    var has_link_failure = false;
    for (inputs) |input| {
        for (input.lowered.requested_modules, input.request_modules) |request, target| {
            if (request.is_static or target >= order.len or failure_of[order[target]] != null) {
                continue;
            }
            const found = try __compile_first_link_error(gpa, inputs, link_errors, target, is_visited);
            const link_error = found orelse continue;
            failure_of[order[target]] = .{
                .file_index = order[target],
                .error_file_index = order[link_error.module_index],
                .diagnostic = link_error.diagnostic,
                .kind = .link,
            };
            has_link_failure = true;
        }
    }
    if (!has_link_failure) {
        return;
    }
    const new_plan = try __compile_plan(gpa, files, failure_of, module_diagnostic);
    free_load_plan(gpa, plan);
    plan.* = new_plan;
}

//
// Returns the first link error in the modules module `root` imports statically, directly or
// through others, itself included, in the order the specification's InnerModuleLinking initializes
// their environments: depth first through the static requests, each module after the modules it
// requests. `link_errors` holds each module's own first link error. `is_visited` is scratch space
// of one flag for each module, which it leaves all false. Returns null when they all link.
//
pub fn __compile_first_link_error(
    gpa: Allocator,
    inputs: []const module_linker.ModuleInput,
    link_errors: []const ?Diagnostic,
    root: u32,
    is_visited: []bool,
) Allocator.Error!?LinkError {
    assert(root < inputs.len);
    assert(link_errors.len == inputs.len);

    //
    // Each stack entry is a module and the index of the next request to walk.
    //
    const Frame = struct {
        module: u32,
        next_request: u32,
    };
    var visited: std.ArrayList(u32) = .empty;
    defer {
        for (visited.items) |module_index| {
            is_visited[module_index] = false;
        }
        visited.deinit(gpa);
    }
    var stack: std.ArrayList(Frame) = .empty;
    defer stack.deinit(gpa);
    try visited.append(gpa, root);
    is_visited[root] = true;
    try stack.append(gpa, .{
        .module = root,
        .next_request = 0,
    });
    while (stack.items.len > 0) {
        const frame = &stack.items[stack.items.len - 1];
        const input = inputs[frame.module];
        const requests = input.lowered.requested_modules;
        if (frame.next_request == requests.len) {
            if (link_errors[frame.module]) |diagnostic| {
                return .{
                    .module_index = frame.module,
                    .diagnostic = diagnostic,
                };
            }
            _ = stack.pop();
            continue;
        }
        const request = frame.next_request;
        frame.next_request += 1;
        if (!requests[request].is_static) {
            continue;
        }
        const target = input.request_modules[request];
        assert(target < inputs.len);
        if (is_visited[target]) {
            continue;
        }
        try visited.append(gpa, target);
        is_visited[target] = true;
        try stack.append(gpa, .{
            .module = target,
            .next_request = 0,
        });
    }
    return null;
}

//
// Points `module_diagnostic` at `diagnostic` in the file at `file_index`, so every error
// __compile_load_order finds is reported the same way.
//
pub fn __compile_load_order_report(
    module_diagnostic: *ModuleDiagnostic,
    file_index: u32,
    diagnostic: Diagnostic,
) void {
    assert(diagnostic.message.len > 0);

    module_diagnostic.* = .{
        .module_index = file_index,
        .diagnostic = diagnostic,
    };
    assert(module_diagnostic.diagnostic.location.line >= 1);
}

//
// Fills in `error_report` from `module_diagnostic` and `module_path`, the path of the module it is
// in, copying the path and the message, so main.zig can print the error after compile has freed
// the modules.
//
pub fn __compile_fill_error_report(
    gpa: Allocator,
    module_path: []const u8,
    module_diagnostic: *const ModuleDiagnostic,
    error_report: *ErrorReport,
) Allocator.Error!void {
    assert(module_path.len > 0);
    assert(module_diagnostic.diagnostic.message.len > 0);

    const owned_path = try gpa.dupe(u8, module_path);
    errdefer gpa.free(owned_path);
    const owned_message = try gpa.dupe(u8, module_diagnostic.diagnostic.message);
    error_report.* = .{
        .module_path = owned_path,
        .location = module_diagnostic.diagnostic.location,
        .message = owned_message,
    };
}

test {
    _ = @import("compiler.test.zig");
}
