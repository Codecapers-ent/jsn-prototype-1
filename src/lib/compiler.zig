//
// Runs the compiler's stages in order on a jsn program: load every module, then resolve every
// call, then generate the executable. Loading works from a queue of files seeded with the entry
// file, which only the calling thread touches. It sends each file to one of up to `parallel`
// workers as a message, and each worker opens the file through a file opener the caller gives,
// streams it through the tokenizer and the parser with an allocator of its own and sends back a
// message with the module and the paths of the files it imports, which join the back of the
// queue. The workers share no memory with each other and take no locks. When loading is over, the
// modules are put in load order, breadth first from the entry module, so the result is the same
// whatever order the workers finished in. main.zig handles the files on disk and the messages;
// this file handles only streams and the paths it asks the file opener for.
//

const std = @import("std");
const ast = @import("ast.zig");
const code_generator = @import("code-generator.zig");
const diagnostic_module = @import("diagnostic.zig");
const parser = @import("parser.zig");
const resolver = @import("resolver.zig");
const stage_clock_module = @import("stage-clock.zig");
const target_module = @import("target.zig");
const tokenizer_module = @import("tokenizer.zig");
const worker_allocator_module = @import("worker-allocator.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const Diagnostic = diagnostic_module.Diagnostic;
const ModuleDiagnostic = diagnostic_module.ModuleDiagnostic;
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
    // What is wrong, as a sentence for the person who wrote the program.
    //
    message: []const u8,
};

//
// How compile loads the program.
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
    // The clock to mark each stage done on, when the caller times the compile. compile marks the
    // load, resolve, layout and generate stages, and the caller marks the rest.
    //
    stage_clock: ?*stage_clock_module.StageClock = null,
};

//
// Compiles the program whose entry module is at `entry_path` into the bytes of an executable for
// `options.target` for main.zig to write to a file. It opens every file with `file_opener`, up to
// `options.parallel` at once, using `io` to run the workers. Only the calling thread uses `gpa`;
// each worker makes its own allocator. Returns the bytes, owned by the caller. When the program
// has an error, it fills in `error_report`, whose module path the caller then owns, and returns
// error.InvalidSyntax or error.InvalidProgram. When the entry file cannot be loaded, it returns an
// EntryFileError.
//
pub fn compile(
    gpa: Allocator,
    io: std.Io,
    entry_path: []const u8,
    file_opener: FileOpener,
    options: CompileOptions,
    error_report: *ErrorReport,
) (Allocator.Error || CompileError || EntryFileError)![]u8 {
    assert(entry_path.len > 0);
    assert(options.parallel >= 1);
    assert(options.parallel <= parallel_max);

    const job_buffer = try gpa.alloc(LoadJob, options.parallel);
    defer gpa.free(job_buffer);
    const report_buffer = try gpa.alloc(LoadReport, options.parallel);
    defer gpa.free(report_buffer);

    var channels: LoadChannels = .{
        .jobs = .init(job_buffer),
        .reports = .init(report_buffer),
    };
    var group: std.Io.Group = .init;
    const worker_count = __compile_start_workers(io, &group, &channels, file_opener, options);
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
        file_opener,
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

    const ordered_modules = try __compile_order_modules(gpa, files, load_order);
    defer __compile_free_ordered_modules(gpa, &ordered_modules);
    stage_clock_module.mark_stage_done(options.stage_clock, .load);

    const executable = __compile_generate(
        gpa,
        io,
        &ordered_modules,
        options.target,
        options.stage_clock,
        &module_diagnostic,
    ) catch |err| {
        switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidProgram => {
                const path = files[load_order[module_diagnostic.module_index]].path;
                try __compile_fill_error_report(gpa, path, &module_diagnostic, error_report);
                return error.InvalidProgram;
            },
        }
    };
    assert(executable.len > code_generator.executable_headers_size(
        target_module.target_operating_system(options.target),
    ));
    return executable;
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
    // The file was parsed, and the module is ready.
    //
    parsed,

    //
    // The file breaks the grammar, and the Diagnostic says where.
    //
    invalid_syntax,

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
    // The module, when the outcome is parsed.
    //
    module: ast.Module,

    //
    // The syntax error, when the outcome is invalid_syntax.
    //
    diagnostic: Diagnostic,

    //
    // Each import the parser read, in order, even when a later part of the file broke the
    // grammar.
    //
    imports: std.ArrayList(FoundImport),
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
    // The grammar rule to parse the file with.
    //
    module_kind: parser.ModuleKind,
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
    // The grammar rule the file is parsed with: entry for the entry file, imported for the rest.
    //
    module_kind: parser.ModuleKind,

    //
    // What loading the file gave.
    //
    outcome: FileOutcome,

    //
    // The module, when the outcome is parsed. The LoadResult the worker made owns it.
    //
    module: ast.Module,

    //
    // The syntax error, when the outcome is invalid_syntax.
    //
    diagnostic: Diagnostic,

    //
    // Each import the parser read, in order, even when a later part of the file broke the
    // grammar. Owned.
    //
    imports: std.ArrayList(LoadedImport),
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
// Frees everything `load_state` owns: each file's path and imports, and the queue. The modules
// belong to the workers' LoadResults and are freed with them.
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
        if (load_result.outcome == .parsed) {
            ast.free_module(gpa, &load_result.module);
        }
        for (load_result.imports.items) |found_import| {
            gpa.free(found_import.path);
        }
        load_result.imports.deinit(gpa);
        gpa.destroy(load_result);
    }
    load_results.deinit(gpa);
}

//
// Starts up to `options.parallel` workers as tasks of `group`, each taking jobs from and putting
// reports to `channels`. Returns how many it started, which is fewer when the system cannot start
// as many tasks as asked, and can be 0.
//
pub fn __compile_start_workers(
    io: std.Io,
    group: *std.Io.Group,
    channels: *LoadChannels,
    file_opener: FileOpener,
    options: CompileOptions,
) u32 {
    assert(options.parallel >= 1);

    var worker_count: u32 = 0;
    while (worker_count < options.parallel) {
        const arguments = .{ io, channels, file_opener };
        group.concurrent(io, __compile_load_worker, arguments) catch break;
        worker_count += 1;
    }
    assert(worker_count <= options.parallel);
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
    file_opener: FileOpener,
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
    while (__compile_load_next_job(
        worker_gpa,
        io,
        channels,
        &load_results,
        file_opener,
        &buffer,
    )) {}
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
    file_opener: FileOpener,
    buffer: []u8,
) bool {
    assert(buffer.len > 0);

    const load_job = channels.jobs.getOneUncancelable(io) catch |err| {
        switch (err) {
            error.Closed => return false,
        }
    };
    const load_report = __compile_load_job(gpa, load_results, load_job, file_opener, buffer);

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
    file_opener: FileOpener,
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
        .module = undefined,
        .diagnostic = undefined,
        .imports = .empty,
    };
    load_results.appendAssumeCapacity(load_result);

    __compile_load_file(gpa, load_result, load_job, file_opener, buffer) catch {
        return no_memory_report;
    };
    assert(load_result.outcome != .waiting);
    return .{
        .file_index = load_job.file_index,
        .result = load_result,
    };
}

//
// Opens the file `load_job` names with `file_opener`, streams it through the tokenizer and the
// parser with `buffer` and records the outcome in `load_result`. Everything it allocates is
// allocated with `gpa`.
//
pub fn __compile_load_file(
    gpa: Allocator,
    load_result: *LoadResult,
    load_job: LoadJob,
    file_opener: FileOpener,
    buffer: []u8,
) Allocator.Error!void {
    assert(load_result.outcome == .waiting);
    assert(buffer.len > 0);

    const context = file_opener.context;
    const reader = file_opener.open_file(context, gpa, load_job.path, buffer) catch |err| {
        switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.FileNotFound => {
                load_result.outcome = .not_found;
            },
            error.FileUnreadable => {
                load_result.outcome = .unreadable;
            },
        }
        return;
    };
    defer file_opener.close_file(context, gpa, reader);

    var tokenizer: tokenizer_module.Tokenizer = undefined;
    tokenizer_module.init_tokenizer(&tokenizer, reader);
    defer tokenizer_module.deinit_tokenizer(gpa, &tokenizer);

    var import_context: ImportContext = .{
        .importer_path = load_job.path,
        .load_result = load_result,
    };
    const module_kind = load_job.module_kind;
    const diagnostic = &load_result.diagnostic;
    load_result.module = parser.parse(gpa, &tokenizer, module_kind, diagnostic, .{
        .context = &import_context,
        .on_import = __compile_load_file_on_import,
    }) catch |err| {
        switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidSyntax => {
                load_result.outcome = .invalid_syntax;
            },
            error.ReadFailed => {
                load_result.outcome = .unreadable;
            },
        }
        return;
    };
    load_result.outcome = .parsed;
    assert(load_result.module.imports.len == load_result.imports.items.len);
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
// Resolves the module path of `import` against the directory of the file the ImportContext
// `context` names, and records the import in its LoadResult, as the ImportListener
// __compile_load_file gives the parser.
//
pub fn __compile_load_file_on_import(
    context: *anyopaque,
    gpa: Allocator,
    import: *const ast.ImportDeclaration,
) Allocator.Error!void {
    assert(import.module_path.len > 0);

    const import_context: *ImportContext = @ptrCast(@alignCast(context));
    const imports = &import_context.load_result.imports;
    try imports.ensureUnusedCapacity(gpa, 1);

    //
    // A path with no directory part is in the directory the entry path is relative to.
    //
    const directory = std.fs.path.dirnamePosix(import_context.importer_path) orelse "";
    const path = try std.fs.path.resolvePosix(gpa, &.{ directory, import.module_path });
    imports.appendAssumeCapacity(.{
        .path = path,
        .location = import.module_path_location,
    });
}

//
// Loads the entry file and every file it imports, directly or through other imports, into
// `load_state`. It sends each file in the queue to the `worker_count` workers through `channels`,
// one job for each worker at a time, and adds the files each report names to the queue. When
// there are no workers, it loads each file itself with `gpa`, keeping the LoadResults in
// `own_results`. It returns once every file is loaded and no job is left with a worker. Returns
// error.OutOfMemory when it or any worker ran out of memory.
//
pub fn __compile_load_files(
    gpa: Allocator,
    io: std.Io,
    load_state: *LoadState,
    channels: *LoadChannels,
    worker_count: u32,
    own_results: *std.ArrayList(*LoadResult),
    entry_path: []const u8,
    file_opener: FileOpener,
) Allocator.Error!void {
    assert(load_state.files.items.len == 0);
    assert(channels.jobs.capacity() >= @max(worker_count, 1));

    const path = try std.fs.path.resolvePosix(gpa, &.{entry_path});
    defer gpa.free(path);
    const entry_index = try __compile_queue_file(gpa, load_state, path, .entry);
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
                file_opener,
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
        .module_kind = file.module_kind,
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
        const file_index = try __compile_queue_file(gpa, load_state, found_import.path, .imported);
        file.imports.appendAssumeCapacity(.{
            .file_index = file_index,
            .location = found_import.location,
        });
    }
    file.outcome = load_result.outcome;
    file.module = load_result.module;
    file.diagnostic = load_result.diagnostic;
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
    module_kind: parser.ModuleKind,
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
        .module_kind = module_kind,
        .outcome = .waiting,
        .module = undefined,
        .diagnostic = undefined,
        .imports = .empty,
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
// imports, in the order each file declares them. Returns the index in `files` of each file in load
// order, owned by the caller. On the way it reports the first error in load order, pointing
// `module_diagnostic` at it with the module's index in `files`: an import of a file that could not
// be opened or read, in error.InvalidProgram, or a syntax error, in error.InvalidSyntax. Within a
// file, each import it read comes before its syntax error, so the imports are checked first.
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
            if (imported_file.outcome == .not_found) {
                __compile_load_order_report(module_diagnostic, file_index, .{
                    .location = import.location,
                    .message = file_not_found_message,
                });
                return error.InvalidProgram;
            }
            if (imported_file.outcome == .unreadable) {
                __compile_load_order_report(module_diagnostic, file_index, .{
                    .location = import.location,
                    .message = file_unreadable_message,
                });
                return error.InvalidProgram;
            }
            if (!is_ordered[import.file_index]) {
                is_ordered[import.file_index] = true;
                load_order.appendAssumeCapacity(import.file_index);
            }
        }
        if (file.outcome == .invalid_syntax) {
            __compile_load_order_report(module_diagnostic, file_index, file.diagnostic);
            return error.InvalidSyntax;
        }
        assert(file.outcome == .parsed);
        position += 1;
    }
    assert(load_order.items.len == files.len);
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
// The modules in load order, as the resolver and the code generator take them.
//
pub const OrderedModules = struct {
    //
    // The module of each file in load order. The slice is owned; the trees in it are borrowed
    // from the LoadedFiles.
    //
    modules: []ast.Module,

    //
    // For each module, the position in load order of the module each of its imports names. Owned.
    //
    import_targets: [][]const u32,
};

//
// Lists the modules of `files` in `load_order`, with each import pointing at the position in load
// order of the module it names, so the resolver and the code generator number modules in load
// order. The caller frees the result with __compile_free_ordered_modules.
//
pub fn __compile_order_modules(
    gpa: Allocator,
    files: []const *LoadedFile,
    load_order: []const u32,
) Allocator.Error!OrderedModules {
    assert(load_order.len == files.len);

    const positions = try gpa.alloc(u32, files.len);
    defer gpa.free(positions);

    for (load_order, 0..) |file_index, position| {
        positions[file_index] = @intCast(position);
    }

    const modules = try gpa.alloc(ast.Module, load_order.len);
    errdefer gpa.free(modules);
    const import_targets = try gpa.alloc([]const u32, load_order.len);
    errdefer gpa.free(import_targets);
    var filled_count: u32 = 0;
    errdefer {
        for (import_targets[0..filled_count]) |module_import_targets| {
            gpa.free(module_import_targets);
        }
    }

    for (load_order, modules, import_targets) |file_index, *module, *module_import_targets| {
        const file = files[file_index];
        assert(file.outcome == .parsed);
        module.* = file.module;
        const targets = try gpa.alloc(u32, file.imports.items.len);
        for (file.imports.items, targets) |import, *target| {
            target.* = positions[import.file_index];
        }
        module_import_targets.* = targets;
        filled_count += 1;
    }
    assert(filled_count == load_order.len);
    return .{
        .modules = modules,
        .import_targets = import_targets,
    };
}

//
// Frees what __compile_order_modules allocated. The trees stay with the LoadedFiles.
//
pub fn __compile_free_ordered_modules(gpa: Allocator, ordered_modules: *const OrderedModules) void {
    assert(ordered_modules.modules.len == ordered_modules.import_targets.len);

    for (ordered_modules.import_targets) |module_import_targets| {
        gpa.free(module_import_targets);
    }
    gpa.free(ordered_modules.import_targets);
    gpa.free(ordered_modules.modules);
}

//
// Resolves every call of `ordered_modules` and builds the executable for `target`, so compile has
// one place to report an error from either stage. Marks the resolve, layout and generate stages
// done on `stage_clock` when there is one. Returns the bytes, owned by the caller. When the
// program breaks a rule of either stage, it points `module_diagnostic` at the error, with the
// module's position in load order, and returns error.InvalidProgram. `io` runs the tasks that
// hash the pages of a macOS executable's code signature.
//
pub fn __compile_generate(
    gpa: Allocator,
    io: std.Io,
    ordered_modules: *const OrderedModules,
    target: target_module.Target,
    stage_clock: ?*stage_clock_module.StageClock,
    module_diagnostic: *ModuleDiagnostic,
) (Allocator.Error || diagnostic_module.ProgramError)![]u8 {
    assert(ordered_modules.modules.len >= 1);
    assert(ordered_modules.modules.len == ordered_modules.import_targets.len);

    const resolution = try resolver.resolve(
        gpa,
        ordered_modules.modules,
        ordered_modules.import_targets,
        module_diagnostic,
    );
    defer gpa.free(resolution.call_targets);
    stage_clock_module.mark_stage_done(stage_clock, .resolve);

    return code_generator.generate_executable(
        gpa,
        io,
        ordered_modules.modules,
        &resolution,
        target,
        stage_clock,
        module_diagnostic,
    );
}

//
// Fills in `error_report` from `module_diagnostic` and `module_path`, the path of the module it is
// in, copying the path, so main.zig can print the error after compile has freed the modules.
//
pub fn __compile_fill_error_report(
    gpa: Allocator,
    module_path: []const u8,
    module_diagnostic: *const ModuleDiagnostic,
    error_report: *ErrorReport,
) Allocator.Error!void {
    assert(module_path.len > 0);
    assert(module_diagnostic.diagnostic.message.len > 0);

    error_report.* = .{
        .module_path = try gpa.dupe(u8, module_path),
        .location = module_diagnostic.diagnostic.location,
        .message = module_diagnostic.diagnostic.message,
    };
}

test {
    _ = @import("compiler.test.zig");
}
