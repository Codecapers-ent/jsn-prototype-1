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
const diagnostic_module = @import("diagnostic.zig");
const executable_module = @import("executable.zig");
const linker = @import("linker.zig");
const lower_module = @import("lower-module.zig");
const node_modules = @import("node-modules.zig");
const parser_module = @import("parser.zig");
const runtime_image = @import("runtime-image.zig");
const stage_clock_module = @import("stage-clock.zig");
const syntax_tree = @import("syntax-tree.zig");
const target_module = @import("target.zig");
const tokenizer_module = @import("tokenizer.zig");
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
// the most of any file in memory at once. It is large enough that a file takes few reads.
//
pub const read_buffer_size: u32 = 64 * 1024;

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
    // The clock to mark each stage done on, when the caller times the compile. compile marks the
    // load stage (loading, parsing, lowering and making the machine code of every module), and
    // the linker marks the resolve, layout and generate stages. The caller marks the rest.
    //
    stage_clock: ?*stage_clock_module.StageClock = null,
};

//
// Compiles the program whose entry module is at `entry_path` into an executable for
// `options.target` and gives it to `output`. It opens every file with `file_opener`, up to
// `options.parallel` at once, using `io` to run the workers. Only the calling thread uses `gpa`;
// each worker makes its own allocator. When the program has an error, it fills in
// `error_report`, which the caller then frees with free_error_report, and returns
// error.InvalidSyntax or error.InvalidProgram. When the entry file cannot be loaded, it returns an
// EntryFileError, and when `output` fails, error.OutputFailed.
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

    const job_buffer = try gpa.alloc(LoadJob, options.parallel);
    defer gpa.free(job_buffer);
    const report_buffer = try gpa.alloc(LoadReport, options.parallel);
    defer gpa.free(report_buffer);

    var channels: LoadChannels = .{
        .jobs = .init(job_buffer),
        .reports = .init(report_buffer),
    };
    const worker_settings: WorkerSettings = .{
        .file_opener = file_opener,
        .runtime = options.runtime,
    };
    var group: std.Io.Group = .init;
    const worker_count = __compile_start_workers(
        io,
        &group,
        &channels,
        &worker_settings,
        options.parallel,
    );
    defer __compile_stop_workers(io, &group, &channels);

    var own_results: std.ArrayList(*LoadResult) = .empty;
    defer __compile_free_load_results(gpa, &own_results);

    var load_state: LoadState = .empty;
    defer __compile_free_load_state(gpa, &load_state);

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
    const load_order = __compile_load_order(gpa, files, &module_diagnostic) catch |err| {
        switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidSyntax, error.InvalidProgram => |compile_error| {
                const path = files[module_diagnostic.module_index].path;
                try __compile_fill_error_report(gpa, path, &module_diagnostic, error_report);
                return compile_error;
            },
        }
    };
    defer gpa.free(load_order);

    stage_clock_module.mark_stage_done(options.stage_clock, .load);

    var executable: Executable = undefined;
    const link_result = __compile_link(
        gpa,
        io,
        &load_state,
        load_order,
        options,
        &executable,
        &module_diagnostic,
    );
    link_result catch |err| {
        switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidProgram => {
                const path = files[load_order[module_diagnostic.module_index]].path;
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
};

//
// Links the compiled modules of `load_state`, in the order `load_order` gives, into `executable`
// for `options.target`, which the caller frees with executable_module.free_executable. It works
// out the module each request of each module names, by resolving its specifier against the
// module's path, the way the workers found the files. On an error it points `module_diagnostic`
// at it, with the module's index in load order, and returns error.InvalidProgram.
//
pub fn __compile_link(
    gpa: Allocator,
    io: std.Io,
    load_state: *const LoadState,
    load_order: []const u32,
    options: CompileOptions,
    executable: *Executable,
    module_diagnostic: *ModuleDiagnostic,
) (Allocator.Error || diagnostic_module.ProgramError)!void {
    assert(load_order.len >= 1);
    assert(load_order.len <= load_state.files.items.len);

    const files = load_state.files.items;
    const positions = try gpa.alloc(u32, files.len);
    defer gpa.free(positions);

    @memset(positions, linker.missing_module);
    for (load_order, 0..) |file_index, position| {
        positions[file_index] = @intCast(position);
    }

    var request_modules: std.ArrayList(u32) = .empty;
    defer request_modules.deinit(gpa);

    for (load_order) |file_index| {
        const module_code = files[file_index].module_code orelse unreachable;
        for (module_code.lowered.requested_modules) |request| {
            const position = try __compile_link_request(
                gpa,
                load_state,
                positions,
                files[file_index].path,
                request.specifier,
            );
            try request_modules.append(gpa, position);
        }
    }

    const link_modules = try gpa.alloc(linker.LinkModule, load_order.len);
    defer gpa.free(link_modules);

    var request_start: usize = 0;
    for (load_order, link_modules) |file_index, *link_module| {
        const file = files[file_index];
        const module_code = file.module_code orelse unreachable;
        const request_count = module_code.lowered.requested_modules.len;
        link_module.* = .{
            .path = file.path,
            .module_code = module_code,
            .request_modules = request_modules.items[request_start..][0..request_count],
        };
        request_start += request_count;
    }
    assert(request_start == request_modules.items.len);

    try linker.link_program(
        gpa,
        link_modules,
        .{
            .target = options.target,
            .runtime = options.runtime,
            .io = io,
            .stage_clock = options.stage_clock,
        },
        executable,
        module_diagnostic,
    );
}

//
// Returns the load order index of the module that `specifier`, requested by the module at
// `importer_path`, names, or linker.missing_module when that file is not part of the program: a
// file only `import()` names that could not be loaded, whose import rejects when it runs.
// `positions` holds the load order index of each file in `load_state`.
//
pub fn __compile_link_request(
    gpa: Allocator,
    load_state: *const LoadState,
    positions: []const u32,
    importer_path: []const u8,
    specifier: []const u8,
) Allocator.Error!u32 {
    assert(importer_path.len > 0);
    assert(positions.len == load_state.files.items.len);

    const path = try __compile_resolve_specifier(gpa, importer_path, specifier);
    defer gpa.free(path);

    const file_index = load_state.file_indexes.get(path) orelse return linker.missing_module;
    return positions[file_index];
}

//
// Returns the path of the file `specifier` names when the module at `importer_path` requests it:
// resolved against the directory of the importer and normalized, so two paths to the same file
// are equal. A path with no directory part is in the directory the entry path is relative to.
// A specifier that names a built-in Node.js module, such as `node:path` or `path`, gives the
// module path `node:<name>`, which open_module serves from the compiler itself. A file whose
// resolved path would start with `node:` keeps a leading `./`, so it is never read as one. The
// caller owns the result.
//
pub fn __compile_resolve_specifier(
    gpa: Allocator,
    importer_path: []const u8,
    specifier: []const u8,
) Allocator.Error![]u8 {
    assert(importer_path.len > 0);

    if (node_modules.module_path(specifier)) |builtin_path| {
        return gpa.dupe(u8, builtin_path);
    }
    const directory = if (node_modules.is_builtin_path(importer_path))
        ""
    else
        std.fs.path.dirnamePosix(importer_path) orelse "";
    const path = try std.fs.path.resolvePosix(gpa, &.{ directory, specifier });
    assert(path.len > 0);
    if (node_modules.is_builtin_path(path)) {
        defer gpa.free(path);
        return std.mem.concat(gpa, u8, &.{ "./", path });
    }
    return path;
}

//
// Opens the module at `path` as open_file does: a built-in Node.js module from the compiler's
// own copy of its source, and any other path with `file_opener`. Close the stream with
// close_module.
//
pub fn open_module(
    file_opener: FileOpener,
    gpa: Allocator,
    path: []const u8,
    buffer: []u8,
) OpenFileError!*std.Io.Reader {
    assert(path.len > 0);

    if (node_modules.is_builtin_path(path)) {
        const source = node_modules.source_of(path) orelse return error.FileNotFound;
        const reader = try gpa.create(std.Io.Reader);
        reader.* = std.Io.Reader.fixed(source);
        return reader;
    }
    return file_opener.open_file(file_opener.context, gpa, path, buffer);
}

//
// Closes a stream open_module returned for the module at `path`.
//
pub fn close_module(
    file_opener: FileOpener,
    gpa: Allocator,
    path: []const u8,
    reader: *std.Io.Reader,
) void {
    if (node_modules.is_builtin_path(path)) {
        gpa.destroy(reader);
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
    // The path of the imported file, resolved against the directory of the importing file and
    // normalized, so two paths to the same file are equal. The worker's allocator owns it.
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
};

//
// One file in the queue and what loading it gave, kept by the calling thread.
//
pub const LoadedFile = struct {
    //
    // The path, normalized so two paths to the same file are equal. Owned.
    //
    path: []u8,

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
    // The index in `files` of the file at each path. Its keys are the paths of the files.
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
        gpa.free(file.path);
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
        for (load_result.imports.items) |found_import| {
            gpa.free(found_import.path);
        }
        load_result.imports.deinit(gpa);
        switch (load_result.outcome) {
            .compiled => {
                linker.free_module_code(gpa, &load_result.module_code);
            },
            .missing_runtime_function => {
                gpa.free(load_result.message);
            },
            else => {},
        }
        gpa.destroy(load_result);
    }
    load_results.deinit(gpa);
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
// until the queue of jobs is closed. Then it frees everything it made, with the allocator that made
// it, on its own thread.
//
pub fn __compile_load_worker(
    io: std.Io,
    channels: *LoadChannels,
    worker_settings: *const WorkerSettings,
) void {
    var worker_allocator: worker_allocator_module.WorkerAllocator = undefined;
    worker_allocator_module.init_worker_allocator(&worker_allocator, std.heap.page_allocator);
    defer {
        const check = worker_allocator_module.deinit_worker_allocator(&worker_allocator);
        assert(check == .ok);
    }
    const worker_gpa = worker_allocator_module.allocator_of(&worker_allocator);

    var load_results: std.ArrayList(*LoadResult) = .empty;
    defer __compile_free_load_results(worker_gpa, &load_results);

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
// has no result when memory ran out.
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
        return no_memory_report;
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
    const is_parsed = try __compile_load_file_lower(
        gpa,
        load_result,
        load_job,
        worker_settings.file_opener,
        buffer,
        &lowered,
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
    try __compile_load_file_dynamic_imports(gpa, load_result, load_job.path, &lowered);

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
// Opens and parses the file `load_job` names with `file_opener` and `buffer`, keeping the whole
// module's syntax tree, and lowers it into `lowered`. Returns true when `lowered` holds the
// module, which the caller then frees, and false when the file did not load or parse, with the
// outcome recorded in `load_result`. The syntax tree is freed before it returns, so only the
// lowered module stays while the backend runs.
//
pub fn __compile_load_file_lower(
    gpa: Allocator,
    load_result: *LoadResult,
    load_job: LoadJob,
    file_opener: FileOpener,
    buffer: []u8,
    lowered: *lower_module.LoweredModule,
) Allocator.Error!bool {
    assert(load_result.outcome == .waiting);
    assert(load_job.path.len > 0);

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

    // A JSON module (`with { type: "json" }`) is the module `export default (<the JSON text>);`:
    // JSON text is a JavaScript expression with the same value.
    var json_source: ?[]u8 = null;
    defer if (json_source) |source| gpa.free(source);
    var json_reader: std.Io.Reader = undefined;
    var source_reader = reader;
    if (std.mem.endsWith(u8, load_job.path, ".json")) {
        json_source = json_module_source(gpa, reader) catch |err| {
            switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.ReadFailed => load_result.outcome = .unreadable,
            }
            return false;
        };
        json_reader = std.Io.Reader.fixed(json_source.?);
        source_reader = &json_reader;
    }

    var tokenizer: tokenizer_module.Tokenizer = undefined;
    tokenizer_module.init_tokenizer(&tokenizer, source_reader);
    defer tokenizer_module.deinit_tokenizer(gpa, &tokenizer);

    var tree: syntax_tree.Tree = undefined;
    syntax_tree.init_tree(&tree);
    defer syntax_tree.deinit_tree(gpa, &tree);

    var items: std.ArrayList(syntax_tree.NodeIndex) = .empty;
    defer items.deinit(gpa);

    var import_context: ImportContext = .{
        .importer_path = load_job.path,
        .load_result = load_result,
    };
    __compile_load_file_parse(gpa, &tokenizer, &tree, &items, &import_context) catch |err| {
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
    // Top-level awaits print their source line when they never settle, and the tokenizer streams
    // the source without keeping it, so a module with an await is read a second time.
    var source: []u8 = &.{};
    defer gpa.free(source);
    if (__compile_load_file_has_await(&tree)) {
        source = try __compile_load_file_read_source(gpa, file_opener, load_job.path);
    }
    try lower_module.lower_module(gpa, &tree, items.items, source, lowered);
    return true;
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
// Reads the whole file at `path` with `file_opener` and returns its bytes, owned by the caller,
// for the source lines of top-level awaits. Returns an empty slice when the file no longer opens
// or reads, since the lines only add to a warning.
//
pub fn __compile_load_file_read_source(
    gpa: Allocator,
    file_opener: FileOpener,
    path: []const u8,
) Allocator.Error![]u8 {
    const buffer = try gpa.alloc(u8, 4096);
    defer gpa.free(buffer);

    const reader = open_module(file_opener, gpa, path, buffer) catch |err| {
        switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return &.{},
        }
    };
    defer close_module(file_opener, gpa, path, reader);

    return reader.allocRemaining(gpa, .unlimited) catch |err| {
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
    source.writer.writeAll("export default (") catch return error.OutOfMemory;
    _ = reader.streamRemaining(&source.writer) catch |err| switch (err) {
        error.ReadFailed => return error.ReadFailed,
        error.WriteFailed => return error.OutOfMemory,
    };
    source.writer.writeAll("\n);\n") catch return error.OutOfMemory;
    return source.toOwnedSlice();
}

//
// Parses the module `tokenizer` reads, one top-level item at a time into `tree`, keeping every
// item and adding each one's node to `items`, because lowering needs the whole module. It passes
// each module request to __compile_load_file_on_import with `import_context`, and fills in the
// LoadResult's diagnostic on a syntax error.
//
pub fn __compile_load_file_parse(
    gpa: Allocator,
    tokenizer: *tokenizer_module.Tokenizer,
    tree: *syntax_tree.Tree,
    items: *std.ArrayList(syntax_tree.NodeIndex),
    import_context: *ImportContext,
) parser_module.ParseError!void {
    assert(tree.nodes.items.len == 0);
    assert(items.items.len == 0);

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

    while (try parser_module.parse_module_item(gpa, &parser)) |item| {
        assert(item < tree.nodes.items.len);
        try items.append(gpa, item);
    }
}

//
// Adds each file that only `import("...")` with a string literal names in `lowered`, the module
// at `importer_path`, to the imports of `load_result`, so it is loaded and compiled in for the
// import to find when it runs.
//
pub fn __compile_load_file_dynamic_imports(
    gpa: Allocator,
    load_result: *LoadResult,
    importer_path: []const u8,
    lowered: *const lower_module.LoweredModule,
) Allocator.Error!void {
    assert(importer_path.len > 0);

    for (lowered.requested_modules) |request| {
        if (request.is_static) {
            continue;
        }
        try load_result.imports.ensureUnusedCapacity(gpa, 1);
        const path = try __compile_resolve_specifier(gpa, importer_path, request.specifier);
        load_result.imports.appendAssumeCapacity(.{
            .path = path,
            .location = request.location,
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
};

//
// Resolves `specifier`, the module specifier of an import or export at `location`, against the
// directory of the file the ImportContext `context` names, and records the import in its
// LoadResult, as the ModuleRequestListener __compile_load_file_parse gives the parser.
//
pub fn __compile_load_file_on_import(
    context: *anyopaque,
    gpa: Allocator,
    specifier: []const u8,
    location: SourceLocation,
) Allocator.Error!void {
    assert(location.line >= 1);

    const import_context: *ImportContext = @ptrCast(@alignCast(context));
    const imports = &import_context.load_result.imports;
    try imports.ensureUnusedCapacity(gpa, 1);

    const path = try __compile_resolve_specifier(gpa, import_context.importer_path, specifier);
    imports.appendAssumeCapacity(.{
        .path = path,
        .location = location,
        .is_dynamic = false,
    });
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

    const path = try std.fs.path.resolvePosix(gpa, &.{entry_path});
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
        });
    }
    file.outcome = load_result.outcome;
    switch (load_result.outcome) {
        .compiled => {
            file.module_code = &load_result.module_code;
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
// Adds the file at `path` to the back of the queue unless the queue has held it before, and
// returns its index in `load_state.files`, so each file is loaded once however many imports name
// it. It keeps a copy of `path` for a new file.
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
    const owned_path = try gpa.dupe(u8, path);
    errdefer gpa.free(owned_path);
    const file = try gpa.create(LoadedFile);
    file.* = .{
        .path = owned_path,
        .outcome = .waiting,
        .diagnostic = undefined,
        .imports = .empty,
        .module_code = null,
    };
    const file_index: u32 = @intCast(load_state.files.items.len);
    load_state.files.appendAssumeCapacity(file);
    load_state.file_indexes.putAssumeCapacityNoClobber(owned_path, file_index);
    assert(load_state.files.items[file_index] == file);
    return file_index;
}

//
// The message for an import of a file that does not exist.
//
pub const file_not_found_message = "No file exists at this module path. Check the path " ++
    "against the files beside this module.";

//
// The message for an import of a file that cannot be opened or read.
//
pub const file_unreadable_message = "The file at this module path cannot be read. Check that " ++
    "it is a file and can be read.";

//
// Puts the loaded files in load order: the entry file first, then breadth first through the
// imports, in the order each file declares them, with the static imports of a file before the
// files its `import()` calls name. Returns
// the index in `files` of each file in load order, owned by the caller. A file only `import()`
// names that could not be opened or read is left out, because its import rejects when it runs.
// On the way it reports the first error in load order, pointing `module_diagnostic` at it with
// the module's index in `files`: an import of a file that could not be opened or read, or a call
// of a runtime function the runtime image does not have, in error.InvalidProgram, or a syntax
// error, in error.InvalidSyntax. Within a file, each import it read comes before its syntax error,
// so the imports are checked first.
//
pub fn __compile_load_order(
    gpa: Allocator,
    files: []const *LoadedFile,
    module_diagnostic: *ModuleDiagnostic,
) (Allocator.Error || CompileError)![]u32 {
    assert(files.len >= 1);

    const is_ordered = try gpa.alloc(bool, files.len);
    defer gpa.free(is_ordered);

    @memset(is_ordered, false);
    var load_order: std.ArrayList(u32) = try .initCapacity(gpa, files.len);
    errdefer load_order.deinit(gpa);

    load_order.appendAssumeCapacity(0);
    is_ordered[0] = true;
    var position: u32 = 0;
    while (position < load_order.items.len) {
        const file_index = load_order.items[position];
        const file = files[file_index];
        for (file.imports.items) |import| {
            const imported_file = files[import.file_index];
            var message: ?[]const u8 = null;
            if (imported_file.outcome == .not_found) {
                message = file_not_found_message;
            }
            if (imported_file.outcome == .unreadable) {
                message = file_unreadable_message;
            }
            if (message) |import_message| {
                if (import.is_dynamic) {
                    continue;
                }
                __compile_load_order_report(module_diagnostic, file_index, .{
                    .location = import.location,
                    .message = import_message,
                });
                return error.InvalidProgram;
            }
            if (!is_ordered[import.file_index]) {
                is_ordered[import.file_index] = true;
                load_order.appendAssumeCapacity(import.file_index);
            }
        }
        switch (file.outcome) {
            .invalid_syntax => {
                __compile_load_order_report(module_diagnostic, file_index, file.diagnostic);
                return error.InvalidSyntax;
            },
            .missing_runtime_function => {
                __compile_load_order_report(module_diagnostic, file_index, file.diagnostic);
                return error.InvalidProgram;
            },
            else => {},
        }
        assert(file.outcome == .compiled);
        position += 1;
    }
    assert(load_order.items.len <= files.len);
    return load_order.toOwnedSlice(gpa);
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
