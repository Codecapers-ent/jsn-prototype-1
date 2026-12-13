//
// Runs the compiler's stages in order on a jsn program: load every module, then resolve every
// call, then generate the executable. Loading works from a queue of files seeded with the entry
// file: up to `parallel` workers take files from the front of the queue, open each through a file
// opener the caller gives and stream it through the tokenizer and the parser, adding each file an
// import names to the back of the queue as soon as the parser has read the import. When loading is
// over, the modules are put in load order, breadth first from the entry module, so the result is
// the same whatever order the workers finished in. main.zig handles the files on disk and the
// messages; this file handles only streams and the paths it asks the file opener for.
//

const std = @import("std");
const ast = @import("ast.zig");
const code_generator = @import("code-generator.zig");
const diagnostic_module = @import("diagnostic.zig");
const parser = @import("parser.zig");
const resolver = @import("resolver.zig");
const tokenizer_module = @import("tokenizer.zig");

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
// the most of any file in memory at once.
//
pub const read_buffer_size: u32 = 4096;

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
};

//
// Compiles the program whose entry module is at `entry_path` into the bytes of a Linux x86_64
// executable for main.zig to write to a file. It opens every file with `file_opener`, up to
// `options.parallel` at once, using `io` to run the workers. `gpa` must be safe to use from
// several threads, because every worker parses with it. Returns the bytes, owned by the caller.
// When the program has an error, it fills in `error_report`, whose module path the caller then
// owns, and returns error.InvalidSyntax or error.InvalidProgram. When the entry file cannot be
// loaded, it returns an EntryFileError.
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

    var load_state: LoadState = .empty;
    defer __compile_free_load_state(gpa, &load_state);

    try __compile_load_files(gpa, io, &load_state, entry_path, file_opener, options);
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

    const executable = __compile_generate(gpa, &ordered_modules, &module_diagnostic) catch |err| {
        switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidProgram => {
                const path = files[load_order[module_diagnostic.module_index]].path;
                try __compile_fill_error_report(gpa, path, &module_diagnostic, error_report);
                return error.InvalidProgram;
            },
        }
    };
    assert(std.mem.startsWith(u8, executable, std.elf.MAGIC));
    return executable;
}

//
// What became of a file in the queue.
//
pub const FileOutcome = enum {
    //
    // No worker has finished the file yet.
    //
    waiting,

    //
    // The file was parsed, and its LoadedFile holds the module.
    //
    parsed,

    //
    // The file breaks the grammar, and its LoadedFile holds the Diagnostic.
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
// One file in the queue and what loading it gave. Each is allocated on its own, so a worker can
// fill it in while another worker adds files to the queue.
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
    // The module, owned, when the outcome is parsed.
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
// The queue of files and everything the workers share, behind one lock.
//
pub const LoadState = struct {
    //
    // The lock every worker takes to read or change the fields below.
    //
    mutex: std.Io.Mutex,

    //
    // Signalled when a file joins the queue, a worker finishes a file or memory runs out, so a
    // worker waiting for work wakes up.
    //
    condition: std.Io.Condition,

    //
    // Every file the queue has ever held, in the order they joined it. The files from index
    // next_file_index on are the queue. Owned.
    //
    files: std.ArrayList(*LoadedFile),

    //
    // The index in `files` of the file at each path. Its keys are the paths of the files.
    //
    file_indexes: std.StringHashMapUnmanaged(u32),

    //
    // The index in `files` of the front of the queue.
    //
    next_file_index: u32,

    //
    // How many workers are loading a file. Only such a worker can add to the queue, so loading is
    // over when the queue is empty and this is 0.
    //
    busy_worker_count: u32,

    //
    // Whether a worker ran out of memory, which stops every worker.
    //
    out_of_memory: bool,

    //
    // No files.
    //
    pub const empty: LoadState = .{
        .mutex = .init,
        .condition = .init,
        .files = .empty,
        .file_indexes = .empty,
        .next_file_index = 0,
        .busy_worker_count = 0,
        .out_of_memory = false,
    };
};

//
// Frees everything `load_state` owns: each file's path, module and imports, and the queue.
//
pub fn __compile_free_load_state(gpa: Allocator, load_state: *LoadState) void {
    assert(load_state.busy_worker_count == 0);
    assert(load_state.next_file_index <= load_state.files.items.len);

    for (load_state.files.items) |file| {
        if (file.outcome == .parsed) {
            ast.free_module(gpa, &file.module);
        }
        file.imports.deinit(gpa);
        gpa.free(file.path);
        gpa.destroy(file);
    }
    load_state.files.deinit(gpa);
    load_state.file_indexes.deinit(gpa);
}

//
// Loads the entry file and every file it imports, directly or through other imports, into
// `load_state`. It starts up to `options.parallel` - 1 workers as tasks of a group, runs one more
// itself and waits for them all. When the system cannot start as many tasks as asked, it runs with
// those it could start. Returns error.OutOfMemory when any worker ran out of memory.
//
pub fn __compile_load_files(
    gpa: Allocator,
    io: std.Io,
    load_state: *LoadState,
    entry_path: []const u8,
    file_opener: FileOpener,
    options: CompileOptions,
) Allocator.Error!void {
    assert(load_state.files.items.len == 0);

    const path = try std.fs.path.resolvePosix(gpa, &.{entry_path});
    const entry_index = try __compile_queue_file(gpa, io, load_state, path, .entry);
    assert(entry_index == 0);

    var group: std.Io.Group = .init;
    var worker_count: u32 = 1;
    while (worker_count < options.parallel) {
        const arguments = .{ gpa, io, load_state, file_opener };
        group.concurrent(io, __compile_load_worker, arguments) catch break;
        worker_count += 1;
    }
    __compile_load_worker(gpa, io, load_state, file_opener);

    //
    // Nothing in loading waits on a cancelation point, so a cancel only reaches the await, once
    // every worker is done. The cancel is passed on to the caller's next cancelation point.
    //
    group.await(io) catch io.recancel();
    assert(load_state.busy_worker_count == 0);
    if (load_state.out_of_memory) {
        return error.OutOfMemory;
    }
    assert(load_state.next_file_index == load_state.files.items.len);
}

//
// Adds the file at `path` to the back of the queue unless the queue has held it before, and
// returns its index in `load_state.files`, so each file is loaded once however many imports name
// it. It takes ownership of `path`, which it keeps for a new file and frees otherwise.
//
pub fn __compile_queue_file(
    gpa: Allocator,
    io: std.Io,
    load_state: *LoadState,
    path: []u8,
    module_kind: parser.ModuleKind,
) Allocator.Error!u32 {
    assert(path.len > 0);

    errdefer gpa.free(path);
    load_state.mutex.lockUncancelable(io);
    defer load_state.mutex.unlock(io);

    if (load_state.file_indexes.get(path)) |file_index| {
        gpa.free(path);
        return file_index;
    }
    try load_state.files.ensureUnusedCapacity(gpa, 1);
    try load_state.file_indexes.ensureUnusedCapacity(gpa, 1);
    const file = try gpa.create(LoadedFile);
    file.* = .{
        .path = path,
        .module_kind = module_kind,
        .outcome = .waiting,
        .module = undefined,
        .diagnostic = undefined,
        .imports = .empty,
    };
    const file_index: u32 = @intCast(load_state.files.items.len);
    load_state.files.appendAssumeCapacity(file);
    load_state.file_indexes.putAssumeCapacityNoClobber(path, file_index);
    load_state.condition.broadcast(io);
    assert(load_state.files.items[file_index] == file);
    return file_index;
}

//
// One worker: takes files from the front of the queue and loads each, until loading is over, so
// __compile_load_files can run several at once. Each worker reads through a buffer of its own.
//
pub fn __compile_load_worker(
    gpa: Allocator,
    io: std.Io,
    load_state: *LoadState,
    file_opener: FileOpener,
) void {
    var buffer: [read_buffer_size]u8 = undefined;
    while (__compile_load_worker_claim(io, load_state)) |file| {
        __compile_load_file(gpa, io, load_state, file, file_opener, &buffer);
        __compile_load_worker_finish(io, load_state);
    }
}

//
// Takes the file at the front of the queue for a worker and counts the worker as busy. When the
// queue is empty but another worker is busy, it waits, because that worker may still add a file.
// Returns null when loading is over or memory has run out.
//
pub fn __compile_load_worker_claim(io: std.Io, load_state: *LoadState) ?*LoadedFile {
    load_state.mutex.lockUncancelable(io);
    defer load_state.mutex.unlock(io);

    while (true) {
        if (load_state.out_of_memory) {
            return null;
        }
        if (load_state.next_file_index < load_state.files.items.len) {
            const file = load_state.files.items[load_state.next_file_index];
            load_state.next_file_index += 1;
            load_state.busy_worker_count += 1;
            return file;
        }
        if (load_state.busy_worker_count == 0) {
            return null;
        }
        load_state.condition.waitUncancelable(io, &load_state.mutex);
    }
}

//
// Counts a worker as no longer busy and wakes the waiting workers, because the file it finished
// may have been the last one that could add to the queue.
//
pub fn __compile_load_worker_finish(io: std.Io, load_state: *LoadState) void {
    load_state.mutex.lockUncancelable(io);
    defer load_state.mutex.unlock(io);

    assert(load_state.busy_worker_count > 0);
    load_state.busy_worker_count -= 1;
    load_state.condition.broadcast(io);
}

//
// Notes that a worker ran out of memory and wakes the waiting workers, so every worker stops and
// __compile_load_files returns error.OutOfMemory.
//
pub fn __compile_record_out_of_memory(io: std.Io, load_state: *LoadState) void {
    load_state.mutex.lockUncancelable(io);
    defer load_state.mutex.unlock(io);

    load_state.out_of_memory = true;
    load_state.condition.broadcast(io);
}

//
// Where an import found by __compile_load_file goes: the file the import is in, and the queue to
// add the imported file to.
//
pub const ImportContext = struct {
    //
    // The Io the lock of the queue needs.
    //
    io: std.Io,

    //
    // The queue.
    //
    load_state: *LoadState,

    //
    // The file the parser is reading.
    //
    file: *LoadedFile,
};

//
// Opens `file` with `file_opener`, streams it through the tokenizer and the parser with `buffer`
// and records the outcome in `file`. Each import the parser reads joins the queue at once, so
// other workers can load it while this one carries on.
//
pub fn __compile_load_file(
    gpa: Allocator,
    io: std.Io,
    load_state: *LoadState,
    file: *LoadedFile,
    file_opener: FileOpener,
    buffer: []u8,
) void {
    assert(file.outcome == .waiting);
    assert(buffer.len > 0);

    const reader = file_opener.open_file(file_opener.context, gpa, file.path, buffer) catch |err| {
        switch (err) {
            error.OutOfMemory => {
                __compile_record_out_of_memory(io, load_state);
            },
            error.FileNotFound => {
                file.outcome = .not_found;
            },
            error.FileUnreadable => {
                file.outcome = .unreadable;
            },
        }
        return;
    };
    defer file_opener.close_file(file_opener.context, gpa, reader);

    var tokenizer: tokenizer_module.Tokenizer = undefined;
    tokenizer_module.init_tokenizer(&tokenizer, reader);
    defer tokenizer_module.deinit_tokenizer(gpa, &tokenizer);

    var import_context: ImportContext = .{
        .io = io,
        .load_state = load_state,
        .file = file,
    };
    file.module = parser.parse(gpa, &tokenizer, file.module_kind, &file.diagnostic, .{
        .context = &import_context,
        .on_import = __compile_load_file_on_import,
    }) catch |err| {
        switch (err) {
            error.OutOfMemory => {
                __compile_record_out_of_memory(io, load_state);
            },
            error.InvalidSyntax => {
                file.outcome = .invalid_syntax;
            },
            error.ReadFailed => {
                file.outcome = .unreadable;
            },
        }
        return;
    };
    file.outcome = .parsed;
    assert(file.module.imports.len == file.imports.items.len);
}

//
// Resolves the module path of `import` against the directory of the file the ImportContext
// `context` points at, adds the file to the queue and records the import in the file, as the
// ImportListener __compile_load_file gives the parser.
//
pub fn __compile_load_file_on_import(
    context: *anyopaque,
    gpa: Allocator,
    import: *const ast.ImportDeclaration,
) Allocator.Error!void {
    assert(import.module_path.len > 0);

    const import_context: *ImportContext = @ptrCast(@alignCast(context));
    const file = import_context.file;
    try file.imports.ensureUnusedCapacity(gpa, 1);

    //
    // A path with no directory part is in the directory the entry path is relative to.
    //
    const directory = std.fs.path.dirnamePosix(file.path) orelse "";
    const path = try std.fs.path.resolvePosix(gpa, &.{ directory, import.module_path });
    const file_index = try __compile_queue_file(
        gpa,
        import_context.io,
        import_context.load_state,
        path,
        .imported,
    );
    file.imports.appendAssumeCapacity(.{
        .file_index = file_index,
        .location = import.module_path_location,
    });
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
// Resolves every call of `ordered_modules` and builds the executable, so compile has one place to
// report an error from either stage. Returns the bytes, owned by the caller. When the program
// breaks a rule of either stage, it points `module_diagnostic` at the error, with the module's
// position in load order, and returns error.InvalidProgram.
//
pub fn __compile_generate(
    gpa: Allocator,
    ordered_modules: *const OrderedModules,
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

    return code_generator.generate_executable(
        gpa,
        ordered_modules.modules,
        &resolution,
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
