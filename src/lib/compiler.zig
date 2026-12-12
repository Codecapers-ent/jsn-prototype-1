//
// Runs the compiler's stages in order on a jsn program: load every module (tokenize and parse the
// entry module, then each module it imports, through a file reader the caller gives), resolve
// every call, then generate the executable. main.zig handles the files on disk and the messages;
// this file handles only bytes and the paths it asks the file reader for.
//

const std = @import("std");
const ast = @import("ast.zig");
const code_generator = @import("code-generator.zig");
const diagnostic_module = @import("diagnostic.zig");
const parser = @import("parser.zig");
const resolver = @import("resolver.zig");
const tokenizer = @import("tokenizer.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const Diagnostic = diagnostic_module.Diagnostic;
const ModuleDiagnostic = diagnostic_module.ModuleDiagnostic;
const SourceLocation = diagnostic_module.SourceLocation;

//
// The largest file the compiler accepts, 1 MiB, for the entry module and each imported module.
// A real jsn module is far smaller. The limit keeps every offset in a module in a u32 and every
// message length in the signed 32-bit immediate of `cmp rax`.
//
pub const source_size_max = 1 << 20;

//
// The largest total size of all the modules of a program, 64 MiB. A program can import any number
// of files, and this limit keeps the executable, which is under 3 bytes per byte of source, below
// 2 GiB, so every call and jump in it fits the 32-bit displacement of its instruction.
//
pub const program_size_max = 64 << 20;

comptime {
    assert(source_size_max <= program_size_max);
    assert(3 * program_size_max < std.math.maxInt(i32));
}

//
// The errors compile returns for a program it cannot compile, after filling in the ErrorReport.
//
pub const CompileError = diagnostic_module.SyntaxError || diagnostic_module.ProgramError;

//
// The errors a file reader returns when it cannot give the bytes of a file, so the compiler can
// tell the person what went wrong with the module path.
//
pub const ReadFileError = Allocator.Error || error{
    //
    // No file exists at the path.
    //
    FileNotFound,

    //
    // The file is larger than source_size_max.
    //
    FileTooLarge,

    //
    // The file exists but cannot be read, for example because a part of the path is not a
    // directory or the file is a directory.
    //
    FileUnreadable,
};

//
// Reads the files of imported modules for the compiler. main.zig gives one that reads from disk,
// and the unit tests give one that serves files from memory, so the compiler is tested without
// touching the disk.
//
pub const FileReader = struct {
    //
    // The state read_file needs, such as the directory to read from, passed back to it on every
    // call.
    //
    context: *const anyopaque,

    //
    // Reads the file at `path` and returns its bytes, allocated with `gpa` and owned by the
    // caller, or returns why it cannot. `path` is relative to the directory the entry path is
    // relative to.
    //
    read_file: *const fn (
        context: *const anyopaque,
        gpa: Allocator,
        path: []const u8,
    ) ReadFileError![]u8,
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
// Compiles the program whose entry module is `entry_source`, read from `entry_path`, into the
// bytes of a Linux x86_64 executable for main.zig to write to a file. It reads each imported
// module with `file_reader`. Returns the bytes, owned by the caller. When the program has an
// error, it fills in `error_report`, whose module path the caller then owns, and returns
// error.InvalidSyntax or error.InvalidProgram.
//
pub fn compile(
    gpa: Allocator,
    entry_path: []const u8,
    entry_source: []const u8,
    file_reader: FileReader,
    error_report: *ErrorReport,
) (Allocator.Error || CompileError)![]u8 {
    assert(entry_path.len > 0);
    assert(entry_source.len <= source_size_max);

    var loaded_modules: LoadedModules = .empty;
    defer __compile_free_loaded_modules(gpa, &loaded_modules);

    var module_diagnostic: ModuleDiagnostic = undefined;
    __compile_load_modules(
        gpa,
        &loaded_modules,
        entry_path,
        entry_source,
        file_reader,
        &module_diagnostic,
    ) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidSyntax, error.InvalidProgram => |compile_error| {
            try __compile_fill_error_report(gpa, &loaded_modules, &module_diagnostic, error_report);
            return compile_error;
        },
    };

    const resolution = resolver.resolve(
        gpa,
        loaded_modules.modules.items,
        loaded_modules.import_targets.items,
        &module_diagnostic,
    ) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidProgram => {
            try __compile_fill_error_report(gpa, &loaded_modules, &module_diagnostic, error_report);
            return error.InvalidProgram;
        },
    };
    defer gpa.free(resolution.call_targets);

    const executable = try code_generator.generate_executable(
        gpa,
        loaded_modules.modules.items,
        &resolution,
    );
    assert(std.mem.startsWith(u8, executable, std.elf.MAGIC));
    return executable;
}

//
// Every module of the program, in load order: the entry module first, then each new module in
// the order the imports name them. Index i of each list belongs to module i. A module's path and
// source are added when an import first names it, and its tree and import targets when it is
// parsed, so the last few modules may have no tree yet while loading goes on.
//
pub const LoadedModules = struct {
    //
    // The path of each module, normalized so two paths to the same file are equal. Owned.
    //
    paths: std.ArrayList([]u8),

    //
    // The source of each module. The entry module's source is borrowed from compile's caller and
    // every other one is owned, because the file reader allocated it.
    //
    sources: std.ArrayList([]const u8),

    //
    // The syntax tree of each parsed module. Owned.
    //
    modules: std.ArrayList(ast.Module),

    //
    // For each parsed module, the index of the module each of its import declarations names, in
    // order. Owned.
    //
    import_targets: std.ArrayList([]const u32),

    //
    // The index of the module at each path. Its keys are the slices in `paths`.
    //
    module_indexes: std.StringHashMapUnmanaged(u32),

    //
    // The total size of the sources, kept under program_size_max.
    //
    total_size: u32,

    //
    // No modules loaded.
    //
    pub const empty: LoadedModules = .{
        .paths = .empty,
        .sources = .empty,
        .modules = .empty,
        .import_targets = .empty,
        .module_indexes = .empty,
        .total_size = 0,
    };
};

//
// Frees everything `loaded_modules` owns, so compile can drop it on every path out.
//
pub fn __compile_free_loaded_modules(gpa: Allocator, loaded_modules: *LoadedModules) void {
    assert(loaded_modules.modules.items.len <= loaded_modules.paths.items.len);
    assert(loaded_modules.import_targets.items.len <= loaded_modules.modules.items.len);

    for (loaded_modules.import_targets.items) |module_import_targets| {
        gpa.free(module_import_targets);
    }
    loaded_modules.import_targets.deinit(gpa);
    for (loaded_modules.modules.items) |*module| {
        ast.free_module(gpa, module);
    }
    loaded_modules.modules.deinit(gpa);

    //
    // The first source is the entry module's, which compile's caller owns.
    //
    if (loaded_modules.sources.items.len > 1) {
        for (loaded_modules.sources.items[1..]) |source| {
            gpa.free(source);
        }
    }
    loaded_modules.sources.deinit(gpa);
    loaded_modules.module_indexes.deinit(gpa);
    for (loaded_modules.paths.items) |path| {
        gpa.free(path);
    }
    loaded_modules.paths.deinit(gpa);
}

//
// Loads the entry module and every module it imports, directly or through other imports, into
// `loaded_modules`, parsing each once however many imports name it. When a module breaks the
// grammar or cannot be read, it fills in `module_diagnostic` and returns the error.
//
pub fn __compile_load_modules(
    gpa: Allocator,
    loaded_modules: *LoadedModules,
    entry_path: []const u8,
    entry_source: []const u8,
    file_reader: FileReader,
    module_diagnostic: *ModuleDiagnostic,
) (Allocator.Error || CompileError)!void {
    assert(loaded_modules.paths.items.len == 0);

    try loaded_modules.paths.ensureUnusedCapacity(gpa, 1);
    try loaded_modules.sources.ensureUnusedCapacity(gpa, 1);
    try loaded_modules.module_indexes.ensureUnusedCapacity(gpa, 1);
    const path = try std.fs.path.resolvePosix(gpa, &.{entry_path});
    loaded_modules.paths.appendAssumeCapacity(path);
    loaded_modules.sources.appendAssumeCapacity(entry_source);
    loaded_modules.module_indexes.putAssumeCapacityNoClobber(path, 0);
    loaded_modules.total_size = @intCast(entry_source.len);

    //
    // Each pass parses one module and may add the modules it imports. Every module is a distinct
    // file named by an import in an earlier module, so the passes end, and there are no more
    // modules than bytes of source plus the entry module.
    //
    var module_index: u32 = 0;
    while (module_index < loaded_modules.paths.items.len) {
        assert(loaded_modules.paths.items.len <= loaded_modules.total_size + 1);
        try __compile_load_module(
            gpa,
            loaded_modules,
            module_index,
            file_reader,
            module_diagnostic,
        );
        module_index += 1;
    }
    assert(loaded_modules.modules.items.len == loaded_modules.paths.items.len);
    assert(loaded_modules.import_targets.items.len == loaded_modules.paths.items.len);
}

//
// Tokenizes and parses the module at `module_index`, whose path and source are already loaded,
// and adds every module its imports name that is not loaded yet, so __compile_load_modules can
// parse those in turn. When the module breaks the grammar, or a module it imports cannot be read,
// it fills in `module_diagnostic` and returns the error.
//
pub fn __compile_load_module(
    gpa: Allocator,
    loaded_modules: *LoadedModules,
    module_index: u32,
    file_reader: FileReader,
    module_diagnostic: *ModuleDiagnostic,
) (Allocator.Error || CompileError)!void {
    assert(module_index == loaded_modules.modules.items.len);
    assert(module_index < loaded_modules.paths.items.len);

    const source = loaded_modules.sources.items[module_index];
    module_diagnostic.module_index = module_index;
    const tokens = try tokenizer.tokenize(gpa, source, &module_diagnostic.diagnostic);
    defer gpa.free(tokens);

    var module_kind: parser.ModuleKind = .imported;
    if (module_index == 0) {
        module_kind = .entry;
    }
    try loaded_modules.modules.ensureUnusedCapacity(gpa, 1);
    const module = try parser.parse(
        gpa,
        source,
        tokens,
        module_kind,
        &module_diagnostic.diagnostic,
    );
    loaded_modules.modules.appendAssumeCapacity(module);

    try loaded_modules.import_targets.ensureUnusedCapacity(gpa, 1);
    const module_import_targets = try gpa.alloc(u32, module.imports.len);
    errdefer gpa.free(module_import_targets);
    for (module.imports, module_import_targets) |*import, *import_target| {
        import_target.* = try __compile_add_import(
            gpa,
            loaded_modules,
            module_index,
            import,
            file_reader,
            module_diagnostic,
        );
    }
    loaded_modules.import_targets.appendAssumeCapacity(module_import_targets);
}

//
// Returns the index of the module `import`, in the module at `importer_index`, names. When the
// module is not loaded yet, it reads the file with `file_reader` and adds its path and source to
// `loaded_modules`. When the file cannot be read or takes the program over program_size_max, it
// points `module_diagnostic` at the module path in the import and returns error.InvalidProgram.
//
pub fn __compile_add_import(
    gpa: Allocator,
    loaded_modules: *LoadedModules,
    importer_index: u32,
    import: *const ast.ImportDeclaration,
    file_reader: FileReader,
    module_diagnostic: *ModuleDiagnostic,
) (Allocator.Error || CompileError)!u32 {
    assert(importer_index < loaded_modules.paths.items.len);
    assert(import.module_path.len > 0);

    //
    // A path with no directory part is in the directory the entry path is relative to.
    //
    const importer_path = loaded_modules.paths.items[importer_index];
    const importer_directory = std.fs.path.dirnamePosix(importer_path) orelse "";
    const path = try std.fs.path.resolvePosix(gpa, &.{ importer_directory, import.module_path });
    errdefer gpa.free(path);
    if (loaded_modules.module_indexes.get(path)) |module_index| {
        gpa.free(path);
        return module_index;
    }

    try loaded_modules.paths.ensureUnusedCapacity(gpa, 1);
    try loaded_modules.sources.ensureUnusedCapacity(gpa, 1);
    try loaded_modules.module_indexes.ensureUnusedCapacity(gpa, 1);
    const source = file_reader.read_file(file_reader.context, gpa, path) catch |err| {
        switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.FileNotFound => {
                __compile_report_import(module_diagnostic, importer_index, import, "No file " ++
                    "exists at this module path. Check the path against the files beside this " ++
                    "module.");
                return error.InvalidProgram;
            },
            error.FileTooLarge => {
                __compile_report_import(
                    module_diagnostic,
                    importer_index,
                    import,
                    std.fmt.comptimePrint(
                        "The file at this module path is larger than the limit of {d} bytes.",
                        .{source_size_max},
                    ),
                );
                return error.InvalidProgram;
            },
            error.FileUnreadable => {
                __compile_report_import(module_diagnostic, importer_index, import, "The file at " ++
                    "this module path cannot be read. Check that it is a file and can be read.");
                return error.InvalidProgram;
            },
        }
    };
    errdefer gpa.free(source);
    assert(source.len <= source_size_max);

    if (loaded_modules.total_size + source.len > program_size_max) {
        __compile_report_import(
            module_diagnostic,
            importer_index,
            import,
            std.fmt.comptimePrint(
                "Loading the file at this module path takes the program over the limit of {d} " ++
                    "bytes for all its modules together.",
                .{program_size_max},
            ),
        );
        return error.InvalidProgram;
    }
    const module_index: u32 = @intCast(loaded_modules.paths.items.len);
    loaded_modules.paths.appendAssumeCapacity(path);
    loaded_modules.sources.appendAssumeCapacity(source);
    loaded_modules.module_indexes.putAssumeCapacityNoClobber(path, module_index);
    loaded_modules.total_size += @intCast(source.len);
    return module_index;
}

//
// Points `module_diagnostic` at the module path of `import`, in the module at `importer_index`,
// with `message`, so every error about loading an imported module points at the import.
//
pub fn __compile_report_import(
    module_diagnostic: *ModuleDiagnostic,
    importer_index: u32,
    import: *const ast.ImportDeclaration,
    message: []const u8,
) void {
    assert(message.len > 0);

    module_diagnostic.* = .{
        .module_index = importer_index,
        .diagnostic = .{
            .offset = import.module_path_offset,
            .message = message,
        },
    };
    assert(module_diagnostic.diagnostic.offset == import.module_path_offset);
}

//
// Fills in `error_report` from `module_diagnostic`: a copy of the module's path, the line and
// column of the offset in the module's source and the message, so main.zig can print the error
// after compile has freed the modules.
//
pub fn __compile_fill_error_report(
    gpa: Allocator,
    loaded_modules: *const LoadedModules,
    module_diagnostic: *const ModuleDiagnostic,
    error_report: *ErrorReport,
) Allocator.Error!void {
    const module_index = module_diagnostic.module_index;
    assert(module_index < loaded_modules.paths.items.len);
    assert(module_diagnostic.diagnostic.message.len > 0);

    const source = loaded_modules.sources.items[module_index];
    error_report.* = .{
        .module_path = try gpa.dupe(u8, loaded_modules.paths.items[module_index]),
        .location = diagnostic_module.source_location(source, module_diagnostic.diagnostic.offset),
        .message = module_diagnostic.diagnostic.message,
    };
}

test {
    _ = @import("compiler.test.zig");
}
