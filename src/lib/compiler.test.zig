//
// Tests compile and its helpers: that it loads every module through the file reader it is given,
// once each, builds the executable the code generator gives, reports each kind of error with the
// module's path, line and column, and leaks no memory when an allocation fails. The file reader
// here serves files from memory, so no test touches the disk.
//

const std = @import("std");
const ast = @import("ast.zig");
const code_generator = @import("code-generator.zig");
const compiler = @import("compiler.zig");
const diagnostic_module = @import("diagnostic.zig");
const resolver = @import("resolver.zig");

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualSlices = std.testing.expectEqualSlices;
const expectEqualStrings = std.testing.expectEqualStrings;
const expectError = std.testing.expectError;
const Allocator = std.mem.Allocator;
const LoadedModules = compiler.LoadedModules;
const ModuleDiagnostic = diagnostic_module.ModuleDiagnostic;

//
// The example program from examples/hello.js.
//
const hello_source =
    \\function main() {
    \\  console.log("Hello, world!")
    \\}
    \\
    \\main()
    \\
;

//
// The entry module of examples/imports, read from imports/main.js.
//
const imports_main_source =
    \\import { greet } from "./greetings.js"
    \\import { farewell, signOff } from "./parting/farewells.js"
    \\
    \\function main() {
    \\  greet()
    \\  farewell()
    \\  signOff()
    \\}
    \\
    \\main()
    \\
;

//
// The files examples/imports/main.js imports, at the paths the compiler asks for them.
//
const imports_files = [_]MemoryFile{
    .{
        .path = "imports/greetings.js",
        .source =
        \\export function greet() {
        \\  console.log("Hello from greetings.js")
        \\  smile()
        \\}
        \\
        \\function smile() {
        \\  console.log(":)")
        \\}
        \\
        ,
    },
    .{
        .path = "imports/parting/farewells.js",
        .source =
        \\import { greet } from "../greetings.js"
        \\
        \\export function farewell() {
        \\  console.log("Goodbye from parting/farewells.js")
        \\}
        \\
        \\export function signOff() {
        \\  greet()
        \\  console.log("Signing off")
        \\}
        \\
        ,
    },
};

//
// One file the memory file reader serves: its bytes, or the error reading it gives.
//
const MemoryFile = struct {
    //
    // The path the compiler asks for, relative to the directory of the entry path.
    //
    path: []const u8,

    //
    // The bytes of the file.
    //
    source: []const u8 = "",

    //
    // The error reading the file gives in place of its bytes, if any.
    //
    read_error: ?compiler.ReadFileError = null,
};

//
// The files a memory file reader serves, and how many times it was asked for a file.
//
const MemoryFiles = struct {
    //
    // The files to serve.
    //
    files: []const MemoryFile,

    //
    // Counts each call to read_memory_file, so a test can check each module is read once.
    //
    read_count: *u32,
};

//
// Reads a file for the compiler from the MemoryFiles `context` points at, counting the call. A
// path it does not have gives error.FileNotFound.
//
fn read_memory_file(
    context: *const anyopaque,
    gpa: Allocator,
    path: []const u8,
) compiler.ReadFileError![]u8 {
    const memory_files: *const MemoryFiles = @ptrCast(@alignCast(context));
    memory_files.read_count.* += 1;
    for (memory_files.files) |file| {
        if (std.mem.eql(u8, file.path, path)) {
            if (file.read_error) |read_error| {
                return read_error;
            }
            return gpa.dupe(u8, file.source);
        }
    }
    return error.FileNotFound;
}

//
// Returns a file reader that serves `memory_files`.
//
fn memory_file_reader(memory_files: *const MemoryFiles) compiler.FileReader {
    return .{
        .context = memory_files,
        .read_file = read_memory_file,
    };
}

//
// Compiles `entry_source` at `entry_path` with `files`, expects `expected_error` and checks the
// error report has the module path, line, column and message of `expected_report`.
//
fn expect_compile_error(
    entry_path: []const u8,
    entry_source: []const u8,
    files: []const MemoryFile,
    expected_error: anyerror,
    expected_report: struct {
        module_path: []const u8,
        line: u32,
        column: u32,
        message: []const u8,
    },
) !void {
    const gpa = std.testing.allocator;
    var read_count: u32 = 0;
    const memory_files: MemoryFiles = .{
        .files = files,
        .read_count = &read_count,
    };
    var error_report: compiler.ErrorReport = undefined;
    const result = compiler.compile(
        gpa,
        entry_path,
        entry_source,
        memory_file_reader(&memory_files),
        &error_report,
    );
    try expectError(expected_error, result);
    defer gpa.free(error_report.module_path);
    try expectEqualStrings(expected_report.module_path, error_report.module_path);
    try expectEqual(expected_report.line, error_report.location.line);
    try expectEqual(expected_report.column, error_report.location.column);
    try expectEqualStrings(expected_report.message, error_report.message);
}

//
// Checks compile gives the executable the code generator builds for the example's tree.
//
test "compile builds the executable of the example program" {
    const gpa = std.testing.allocator;
    var read_count: u32 = 0;
    const memory_files: MemoryFiles = .{
        .files = &.{},
        .read_count = &read_count,
    };
    var error_report: compiler.ErrorReport = undefined;
    const executable = try compiler.compile(
        gpa,
        "hello.js",
        hello_source,
        memory_file_reader(&memory_files),
        &error_report,
    );
    defer gpa.free(executable);

    const modules = [1]ast.Module{
        .{
            .imports = &.{},
            .functions = &.{
                .{
                    .name = "main",
                    .offset = 9,
                    .is_exported = false,
                    .body = &.{
                        .{
                            .log_call = .{
                                .message = "Hello, world!",
                            },
                        },
                    },
                },
            },
            .entry_call = .{
                .function_name = "main",
                .offset = 52,
            },
        },
    };
    const resolution: resolver.Resolution = .{
        .call_targets = &.{},
        .entry_function_index = 0,
    };
    const expected = try code_generator.generate_executable(gpa, &modules, &resolution);
    defer gpa.free(expected);
    try expectEqualSlices(u8, expected, executable);
    try expectEqual(0, read_count);
}

//
// Checks compile reads each imported module once, through paths relative to the module that
// imports it, and puts the strings of every module in the executable in load order.
//
test "compile builds a program from imported modules" {
    const gpa = std.testing.allocator;
    var read_count: u32 = 0;
    const memory_files: MemoryFiles = .{
        .files = &imports_files,
        .read_count = &read_count,
    };
    var error_report: compiler.ErrorReport = undefined;
    const executable = try compiler.compile(
        gpa,
        "imports/main.js",
        imports_main_source,
        memory_file_reader(&memory_files),
        &error_report,
    );
    defer gpa.free(executable);

    try expect(std.mem.endsWith(
        u8,
        executable,
        "Hello from greetings.js\n:)\nGoodbye from parting/farewells.js\nSigning off\n",
    ));
    try expectEqual(2, read_count);
}

//
// Checks compile loads each module of an import cycle once, including a module that imports the
// entry module.
//
test "compile loads each module of an import cycle once" {
    const gpa = std.testing.allocator;
    var read_count: u32 = 0;
    const memory_files: MemoryFiles = .{
        .files = &.{
            .{
                .path = "a.js",
                .source = "import { main } from \"./main.js\"\nexport function a() {}\n",
            },
        },
        .read_count = &read_count,
    };
    var error_report: compiler.ErrorReport = undefined;
    const executable = try compiler.compile(
        gpa,
        "./main.js",
        "import { a } from \"./a.js\"\nexport function main() { a() }\nmain()\n",
        memory_file_reader(&memory_files),
        &error_report,
    );
    defer gpa.free(executable);
    try expectEqual(1, read_count);
}

//
// Checks compile reports a tokenizer error in the entry module at its path, line and column.
//
test "compile reports a tokenizer error" {
    try expect_compile_error(
        "main.js",
        "function main() {}\nmain();\n",
        &.{},
        error.InvalidSyntax,
        .{
            .module_path = "main.js",
            .line = 2,
            .column = 7,
            .message = "This character starts no token of the language.",
        },
    );
}

//
// Checks compile reports a parser error in an imported module at that module's path, line and
// column.
//
test "compile reports a parser error in an imported module" {
    const files = [_]MemoryFile{
        .{
            .path = "dir/b.js",
            .source = "export function b() {\n  console.log(\"b\")\n}\nb()\n",
        },
    };
    try expect_compile_error(
        "dir/main.js",
        "import { b } from \"./b.js\"\nfunction main() { b() }\nmain()\n",
        &files,
        error.InvalidSyntax,
        .{
            .module_path = "dir/b.js",
            .line = 4,
            .column = 1,
            .message = "Expected an import or a function. " ++
                "Only the entry module has a call outside a function.",
        },
    );
}

//
// Checks compile reports a call the resolver cannot resolve.
//
test "compile reports a resolver error" {
    try expect_compile_error(
        "main.js",
        "function main() { missing() }\nmain()\n",
        &.{},
        error.InvalidProgram,
        .{
            .module_path = "main.js",
            .line = 1,
            .column = 19,
            .message = "This call names no function that this module declares or imports.",
        },
    );
}

//
// The entry module of the tests that read an imported module that cannot be read: the module
// path "./b.js" starts at line 1, column 19.
//
const import_b_source = "import { b } from \"./b.js\"\nfunction main() { b() }\nmain()\n";

//
// Checks compile reports an imported module with no file at the module path in the import.
//
test "compile reports a missing imported file" {
    try expect_compile_error("main.js", import_b_source, &.{}, error.InvalidProgram, .{
        .module_path = "main.js",
        .line = 1,
        .column = 19,
        .message = "No file exists at this module path. " ++
            "Check the path against the files beside this module.",
    });
}

//
// Checks compile reports an imported file over source_size_max at the module path in the import.
//
test "compile reports an imported file that is too large" {
    const files = [_]MemoryFile{
        .{
            .path = "b.js",
            .read_error = error.FileTooLarge,
        },
    };
    try expect_compile_error("main.js", import_b_source, &files, error.InvalidProgram, .{
        .module_path = "main.js",
        .line = 1,
        .column = 19,
        .message = "The file at this module path is larger than the limit of 1048576 bytes.",
    });
}

//
// Checks compile reports an imported file that cannot be read at the module path in the import.
//
test "compile reports an imported file it cannot read" {
    const files = [_]MemoryFile{
        .{
            .path = "b.js",
            .read_error = error.FileUnreadable,
        },
    };
    try expect_compile_error("main.js", import_b_source, &files, error.InvalidProgram, .{
        .module_path = "main.js",
        .line = 1,
        .column = 19,
        .message = "The file at this module path cannot be read. " ++
            "Check that it is a file and can be read.",
    });
}

//
// Calls compile on examples/imports with the allocator checkAllAllocationFailures gives, freeing
// the result.
//
fn compile_example(gpa: Allocator) !void {
    var read_count: u32 = 0;
    const memory_files: MemoryFiles = .{
        .files = &imports_files,
        .read_count = &read_count,
    };
    var error_report: compiler.ErrorReport = undefined;
    const executable = compiler.compile(
        gpa,
        "imports/main.js",
        imports_main_source,
        memory_file_reader(&memory_files),
        &error_report,
    ) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidSyntax, error.InvalidProgram => unreachable,
    };
    gpa.free(executable);
}

//
// Checks compile leaks no memory when any allocation in any stage fails.
//
test "compile frees everything when an allocation fails" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, compile_example, .{});
}

//
// Calls compile on a program with an error in an imported module with the allocator
// checkAllAllocationFailures gives, freeing the error report.
//
fn compile_error_example(gpa: Allocator, entry_source: []const u8) !void {
    var read_count: u32 = 0;
    const memory_files: MemoryFiles = .{
        .files = &.{
            .{
                .path = "b.js",
                .source = "export function b() { c() }\n",
            },
        },
        .read_count = &read_count,
    };
    var error_report: compiler.ErrorReport = undefined;
    _ = compiler.compile(
        gpa,
        "main.js",
        entry_source,
        memory_file_reader(&memory_files),
        &error_report,
    ) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidSyntax => unreachable,
        error.InvalidProgram => {
            gpa.free(error_report.module_path);
            return;
        },
    };
    unreachable;
}

//
// Checks compile leaks no memory when an allocation fails on the way to an error report, both for
// a resolver error in an imported module and for an imported file that does not exist.
//
test "compile frees everything when an allocation fails while reporting an error" {
    const gpa = std.testing.allocator;
    try std.testing.checkAllAllocationFailures(gpa, compile_error_example, .{import_b_source});
    try std.testing.checkAllAllocationFailures(
        gpa,
        compile_error_example,
        .{"import { a } from \"./a.js\"\nfunction main() {}\nmain()\n"},
    );
}

//
// Loads the modules of examples/imports into `loaded_modules`, for the tests of the helpers.
//
fn load_imports_example(gpa: Allocator, loaded_modules: *LoadedModules) !void {
    var read_count: u32 = 0;
    const memory_files: MemoryFiles = .{
        .files = &imports_files,
        .read_count = &read_count,
    };
    var module_diagnostic: ModuleDiagnostic = undefined;
    try compiler.__compile_load_modules(
        gpa,
        loaded_modules,
        "./imports/main.js",
        imports_main_source,
        memory_file_reader(&memory_files),
        &module_diagnostic,
    );
}

//
// Checks __compile_free_loaded_modules frees an empty LoadedModules and a full one.
//
test "__compile_free_loaded_modules frees every module" {
    const gpa = std.testing.allocator;
    var empty: LoadedModules = .empty;
    compiler.__compile_free_loaded_modules(gpa, &empty);

    var loaded_modules: LoadedModules = .empty;
    try load_imports_example(gpa, &loaded_modules);
    compiler.__compile_free_loaded_modules(gpa, &loaded_modules);
}

//
// Checks __compile_load_modules loads every module once, in the order the imports name them,
// with normalized paths and the index each import names.
//
test "__compile_load_modules loads every module in order" {
    const gpa = std.testing.allocator;
    var loaded_modules: LoadedModules = .empty;
    defer compiler.__compile_free_loaded_modules(gpa, &loaded_modules);
    try load_imports_example(gpa, &loaded_modules);

    try expectEqual(3, loaded_modules.paths.items.len);
    try expectEqualStrings("imports/main.js", loaded_modules.paths.items[0]);
    try expectEqualStrings("imports/greetings.js", loaded_modules.paths.items[1]);
    try expectEqualStrings("imports/parting/farewells.js", loaded_modules.paths.items[2]);
    try expectEqual(3, loaded_modules.modules.items.len);
    try expectEqualSlices(u32, &.{ 1, 2 }, loaded_modules.import_targets.items[0]);
    try expectEqualSlices(u32, &.{}, loaded_modules.import_targets.items[1]);
    try expectEqualSlices(u32, &.{1}, loaded_modules.import_targets.items[2]);
    try expectEqual(2, loaded_modules.module_indexes.get("imports/parting/farewells.js").?);

    var total_size: u32 = @intCast(imports_main_source.len);
    for (imports_files) |file| {
        total_size += @intCast(file.source.len);
    }
    try expectEqual(total_size, loaded_modules.total_size);
}

//
// Calls load_imports_example with the allocator checkAllAllocationFailures gives.
//
fn load_modules_example(gpa: Allocator) !void {
    var loaded_modules: LoadedModules = .empty;
    defer compiler.__compile_free_loaded_modules(gpa, &loaded_modules);
    load_imports_example(gpa, &loaded_modules) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidSyntax, error.InvalidProgram => unreachable,
    };
}

//
// Checks __compile_load_modules leaves nothing __compile_free_loaded_modules cannot free when an
// allocation fails.
//
test "__compile_load_modules frees everything when an allocation fails" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, load_modules_example, .{});
}

//
// Checks __compile_load_modules fills in the module diagnostic for a syntax error, with the
// index of the module it is in.
//
test "__compile_load_modules reports the module of a syntax error" {
    const gpa = std.testing.allocator;
    var read_count: u32 = 0;
    const memory_files: MemoryFiles = .{
        .files = &.{
            .{
                .path = "b.js",
                .source = "export function b() {\n",
            },
        },
        .read_count = &read_count,
    };
    var loaded_modules: LoadedModules = .empty;
    defer compiler.__compile_free_loaded_modules(gpa, &loaded_modules);
    var module_diagnostic: ModuleDiagnostic = undefined;
    const result = compiler.__compile_load_modules(
        gpa,
        &loaded_modules,
        "main.js",
        import_b_source,
        memory_file_reader(&memory_files),
        &module_diagnostic,
    );
    try expectError(error.InvalidSyntax, result);
    try expectEqual(1, module_diagnostic.module_index);
    try expectEqual(22, module_diagnostic.diagnostic.offset);
}

//
// Starts a LoadedModules with the entry module "main.js" and `entry_source`, as
// __compile_load_modules does before its first pass.
//
fn start_loaded_modules(gpa: Allocator, entry_source: []const u8) !LoadedModules {
    var loaded_modules: LoadedModules = .empty;
    errdefer compiler.__compile_free_loaded_modules(gpa, &loaded_modules);
    try loaded_modules.paths.ensureUnusedCapacity(gpa, 1);
    try loaded_modules.sources.ensureUnusedCapacity(gpa, 1);
    try loaded_modules.module_indexes.ensureUnusedCapacity(gpa, 1);
    const path = try gpa.dupe(u8, "main.js");
    loaded_modules.paths.appendAssumeCapacity(path);
    loaded_modules.sources.appendAssumeCapacity(entry_source);
    loaded_modules.module_indexes.putAssumeCapacityNoClobber(path, 0);
    loaded_modules.total_size = @intCast(entry_source.len);
    return loaded_modules;
}

//
// Checks __compile_load_module parses the module and adds the modules its imports name, with
// their import targets, without parsing those yet.
//
test "__compile_load_module parses one module and adds its imports" {
    const gpa = std.testing.allocator;
    var loaded_modules = try start_loaded_modules(gpa, import_b_source);
    defer compiler.__compile_free_loaded_modules(gpa, &loaded_modules);
    var read_count: u32 = 0;
    const memory_files: MemoryFiles = .{
        .files = &.{
            .{
                .path = "b.js",
                .source = "export function b() {}\n",
            },
        },
        .read_count = &read_count,
    };
    var module_diagnostic: ModuleDiagnostic = undefined;
    try compiler.__compile_load_module(
        gpa,
        &loaded_modules,
        0,
        memory_file_reader(&memory_files),
        &module_diagnostic,
    );

    try expectEqual(1, loaded_modules.modules.items.len);
    try expectEqual(2, loaded_modules.paths.items.len);
    try expectEqualStrings("b.js", loaded_modules.paths.items[1]);
    try expectEqualSlices(u32, &.{1}, loaded_modules.import_targets.items[0]);
    try expectEqual(1, read_count);
}

//
// Checks __compile_load_module fills in the module diagnostic with the module's index for a
// tokenizer error and for an import it cannot load.
//
test "__compile_load_module reports errors in its module" {
    const gpa = std.testing.allocator;
    var read_count: u32 = 0;
    const memory_files: MemoryFiles = .{
        .files = &.{},
        .read_count = &read_count,
    };
    var module_diagnostic: ModuleDiagnostic = undefined;

    var bad_token = try start_loaded_modules(gpa, "main();");
    defer compiler.__compile_free_loaded_modules(gpa, &bad_token);
    const token_result = compiler.__compile_load_module(
        gpa,
        &bad_token,
        0,
        memory_file_reader(&memory_files),
        &module_diagnostic,
    );
    try expectError(error.InvalidSyntax, token_result);
    try expectEqual(0, module_diagnostic.module_index);
    try expectEqual(6, module_diagnostic.diagnostic.offset);

    var missing_import = try start_loaded_modules(gpa, import_b_source);
    defer compiler.__compile_free_loaded_modules(gpa, &missing_import);
    const import_result = compiler.__compile_load_module(
        gpa,
        &missing_import,
        0,
        memory_file_reader(&memory_files),
        &module_diagnostic,
    );
    try expectError(error.InvalidProgram, import_result);
    try expectEqual(0, module_diagnostic.module_index);
    try expectEqual(18, module_diagnostic.diagnostic.offset);
    try expectEqual(1, missing_import.modules.items.len);
    try expectEqual(0, missing_import.import_targets.items.len);
}

//
// Calls __compile_load_module on a module with two imports with the allocator
// checkAllAllocationFailures gives.
//
fn load_module_example(gpa: Allocator) !void {
    var loaded_modules = try start_loaded_modules(gpa, imports_main_source);
    defer compiler.__compile_free_loaded_modules(gpa, &loaded_modules);
    var read_count: u32 = 0;
    const memory_files: MemoryFiles = .{
        .files = &.{
            .{
                .path = "greetings.js",
            },
            .{
                .path = "parting/farewells.js",
            },
        },
        .read_count = &read_count,
    };
    var module_diagnostic: ModuleDiagnostic = undefined;
    compiler.__compile_load_module(
        gpa,
        &loaded_modules,
        0,
        memory_file_reader(&memory_files),
        &module_diagnostic,
    ) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidSyntax, error.InvalidProgram => unreachable,
    };
}

//
// Checks __compile_load_module leaves nothing __compile_free_loaded_modules cannot free when an
// allocation fails.
//
test "__compile_load_module frees everything when an allocation fails" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, load_module_example, .{});
}

//
// An import of "./b.js" whose module path starts at offset 18, for the tests of
// __compile_add_import.
//
const import_b: ast.ImportDeclaration = .{
    .names = &.{},
    .module_path = "./b.js",
    .module_path_offset = 18,
};

//
// Checks __compile_add_import reads a new module once and gives the same index for a second
// import of it, resolving the path against the importer's directory.
//
test "__compile_add_import adds a module once" {
    const gpa = std.testing.allocator;
    var loaded_modules = try start_loaded_modules(gpa, "");
    defer compiler.__compile_free_loaded_modules(gpa, &loaded_modules);
    var read_count: u32 = 0;
    const memory_files: MemoryFiles = .{
        .files = &.{
            .{
                .path = "b.js",
                .source = "export function b() {}\n",
            },
        },
        .read_count = &read_count,
    };
    var module_diagnostic: ModuleDiagnostic = undefined;
    const file_reader = memory_file_reader(&memory_files);

    const first = try compiler.__compile_add_import(
        gpa,
        &loaded_modules,
        0,
        &import_b,
        file_reader,
        &module_diagnostic,
    );
    const second = try compiler.__compile_add_import(
        gpa,
        &loaded_modules,
        0,
        &import_b,
        file_reader,
        &module_diagnostic,
    );
    try expectEqual(1, first);
    try expectEqual(1, second);
    try expectEqual(1, read_count);
    try expectEqualStrings("b.js", loaded_modules.paths.items[1]);
    try expectEqualStrings("export function b() {}\n", loaded_modules.sources.items[1]);
    try expectEqual(23, loaded_modules.total_size);
}

//
// Checks __compile_add_import resolves "../" against the directory of an importer in a
// subdirectory, back to a module already loaded.
//
test "__compile_add_import resolves a path from a subdirectory" {
    const gpa = std.testing.allocator;
    var loaded_modules = try start_loaded_modules(gpa, "");
    defer compiler.__compile_free_loaded_modules(gpa, &loaded_modules);
    var read_count: u32 = 0;
    const memory_files: MemoryFiles = .{
        .files = &.{
            .{
                .path = "sub/c.js",
            },
        },
        .read_count = &read_count,
    };
    var module_diagnostic: ModuleDiagnostic = undefined;
    const file_reader = memory_file_reader(&memory_files);
    const import_c: ast.ImportDeclaration = .{
        .names = &.{},
        .module_path = "./sub/c.js",
        .module_path_offset = 0,
    };
    const import_main: ast.ImportDeclaration = .{
        .names = &.{},
        .module_path = "../main.js",
        .module_path_offset = 0,
    };

    const c_index = try compiler.__compile_add_import(
        gpa,
        &loaded_modules,
        0,
        &import_c,
        file_reader,
        &module_diagnostic,
    );
    const main_index = try compiler.__compile_add_import(
        gpa,
        &loaded_modules,
        c_index,
        &import_main,
        file_reader,
        &module_diagnostic,
    );
    try expectEqual(1, c_index);
    try expectEqual(0, main_index);
    try expectEqual(1, read_count);
}

//
// Adds `import_b` to a LoadedModules served by `files`, with `total_size` already loaded, and
// checks it fails with `message` at the module path in the import.
//
fn expect_add_import_error(files: []const MemoryFile, total_size: u32, message: []const u8) !void {
    const gpa = std.testing.allocator;
    var loaded_modules = try start_loaded_modules(gpa, "");
    defer compiler.__compile_free_loaded_modules(gpa, &loaded_modules);
    loaded_modules.total_size = total_size;
    var read_count: u32 = 0;
    const memory_files: MemoryFiles = .{
        .files = files,
        .read_count = &read_count,
    };
    var module_diagnostic: ModuleDiagnostic = undefined;
    const result = compiler.__compile_add_import(
        gpa,
        &loaded_modules,
        0,
        &import_b,
        memory_file_reader(&memory_files),
        &module_diagnostic,
    );
    try expectError(error.InvalidProgram, result);
    try expectEqual(0, module_diagnostic.module_index);
    try expectEqual(18, module_diagnostic.diagnostic.offset);
    try expectEqualStrings(message, module_diagnostic.diagnostic.message);
    try expectEqual(1, loaded_modules.paths.items.len);
    try expectEqual(total_size, loaded_modules.total_size);
}

//
// Checks __compile_add_import reports each error the file reader gives, and a file that takes
// the program over program_size_max, at the module path in the import.
//
test "__compile_add_import reports a module it cannot load" {
    try expect_add_import_error(&.{}, 0, "No file exists at this module path. " ++
        "Check the path against the files beside this module.");
    try expect_add_import_error(&.{
        .{
            .path = "b.js",
            .read_error = error.FileTooLarge,
        },
    }, 0, "The file at this module path is larger than the limit of 1048576 bytes.");
    try expect_add_import_error(&.{
        .{
            .path = "b.js",
            .read_error = error.FileUnreadable,
        },
    }, 0, "The file at this module path cannot be read. " ++
        "Check that it is a file and can be read.");
    try expect_add_import_error(&.{
        .{
            .path = "b.js",
            .source = "export function b() {}\n",
        },
    }, compiler.program_size_max - 22, "Loading the file at this module path takes the " ++
        "program over the limit of 67108864 bytes for all its modules together.");
}

//
// Checks __compile_add_import accepts a file that brings the program to exactly
// program_size_max.
//
test "__compile_add_import accepts a program at the size limit" {
    const gpa = std.testing.allocator;
    var loaded_modules = try start_loaded_modules(gpa, "");
    defer compiler.__compile_free_loaded_modules(gpa, &loaded_modules);
    loaded_modules.total_size = compiler.program_size_max - 23;
    var read_count: u32 = 0;
    const memory_files: MemoryFiles = .{
        .files = &.{
            .{
                .path = "b.js",
                .source = "export function b() {}\n",
            },
        },
        .read_count = &read_count,
    };
    var module_diagnostic: ModuleDiagnostic = undefined;
    const index = try compiler.__compile_add_import(
        gpa,
        &loaded_modules,
        0,
        &import_b,
        memory_file_reader(&memory_files),
        &module_diagnostic,
    );
    try expectEqual(1, index);
    try expectEqual(compiler.program_size_max, loaded_modules.total_size);
}

//
// Calls __compile_add_import for a new module and for one already loaded with the allocator
// checkAllAllocationFailures gives.
//
fn add_import_example(gpa: Allocator) !void {
    var loaded_modules = try start_loaded_modules(gpa, "");
    defer compiler.__compile_free_loaded_modules(gpa, &loaded_modules);
    var read_count: u32 = 0;
    const memory_files: MemoryFiles = .{
        .files = &.{
            .{
                .path = "b.js",
            },
        },
        .read_count = &read_count,
    };
    var module_diagnostic: ModuleDiagnostic = undefined;
    for (0..2) |_| {
        _ = compiler.__compile_add_import(
            gpa,
            &loaded_modules,
            0,
            &import_b,
            memory_file_reader(&memory_files),
            &module_diagnostic,
        ) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidSyntax, error.InvalidProgram => unreachable,
        };
    }
}

//
// Checks __compile_add_import leaks no memory when an allocation fails.
//
test "__compile_add_import frees everything when an allocation fails" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, add_import_example, .{});
}

//
// Calls __compile_add_import for a file that takes the program over program_size_max with the
// allocator checkAllAllocationFailures gives, so the file's bytes are freed on that path too.
//
fn add_import_too_large_example(gpa: Allocator) !void {
    var loaded_modules = try start_loaded_modules(gpa, "");
    defer compiler.__compile_free_loaded_modules(gpa, &loaded_modules);
    loaded_modules.total_size = compiler.program_size_max;
    var read_count: u32 = 0;
    const memory_files: MemoryFiles = .{
        .files = &.{
            .{
                .path = "b.js",
                .source = "x",
            },
        },
        .read_count = &read_count,
    };
    var module_diagnostic: ModuleDiagnostic = undefined;
    _ = compiler.__compile_add_import(
        gpa,
        &loaded_modules,
        0,
        &import_b,
        memory_file_reader(&memory_files),
        &module_diagnostic,
    ) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidSyntax => unreachable,
        error.InvalidProgram => return,
    };
    unreachable;
}

//
// Checks __compile_add_import frees the file's bytes and the path when the file takes the
// program over the limit, whichever allocation fails.
//
test "__compile_add_import frees everything over the program size limit" {
    try std.testing.checkAllAllocationFailures(
        std.testing.allocator,
        add_import_too_large_example,
        .{},
    );
}

//
// Checks __compile_report_import points the module diagnostic at the import's module path in
// the importer.
//
test "__compile_report_import points at the module path" {
    var module_diagnostic: ModuleDiagnostic = undefined;
    compiler.__compile_report_import(&module_diagnostic, 3, &import_b, "message");
    try expectEqual(3, module_diagnostic.module_index);
    try expectEqual(18, module_diagnostic.diagnostic.offset);
    try expectEqualStrings("message", module_diagnostic.diagnostic.message);
}

//
// Checks __compile_fill_error_report copies the module's path and turns the offset into a line
// and column of the module's source.
//
test "__compile_fill_error_report fills in the path, line and column" {
    const gpa = std.testing.allocator;
    var loaded_modules = try start_loaded_modules(gpa, "a\nbc\n");
    defer compiler.__compile_free_loaded_modules(gpa, &loaded_modules);
    const module_diagnostic: ModuleDiagnostic = .{
        .module_index = 0,
        .diagnostic = .{
            .offset = 3,
            .message = "message",
        },
    };
    var error_report: compiler.ErrorReport = undefined;
    try compiler.__compile_fill_error_report(
        gpa,
        &loaded_modules,
        &module_diagnostic,
        &error_report,
    );
    defer gpa.free(error_report.module_path);
    try expectEqualStrings("main.js", error_report.module_path);
    try expect(error_report.module_path.ptr != loaded_modules.paths.items[0].ptr);
    try expectEqual(2, error_report.location.line);
    try expectEqual(2, error_report.location.column);
    try expectEqualStrings("message", error_report.message);
}

//
// Checks __compile_fill_error_report fails cleanly when copying the path fails.
//
test "__compile_fill_error_report returns OutOfMemory when the copy fails" {
    const gpa = std.testing.allocator;
    var loaded_modules = try start_loaded_modules(gpa, "a");
    defer compiler.__compile_free_loaded_modules(gpa, &loaded_modules);
    const module_diagnostic: ModuleDiagnostic = .{
        .module_index = 0,
        .diagnostic = .{
            .offset = 0,
            .message = "message",
        },
    };
    var failing: std.testing.FailingAllocator = .init(gpa, .{
        .fail_index = 0,
    });
    var error_report: compiler.ErrorReport = undefined;
    try expectError(error.OutOfMemory, compiler.__compile_fill_error_report(
        failing.allocator(),
        &loaded_modules,
        &module_diagnostic,
        &error_report,
    ));
}
