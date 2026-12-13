//
// Tests compile and its helpers: that it loads every module through the file opener it is given,
// once each and with several workers at once, puts the modules in load order whatever order they
// finish in, builds the executable the code generator gives, reports the first error in load order
// with the module's path, line and column, and leaks no memory when an allocation fails. The file
// opener here serves files from memory in small chunks, so no test touches the disk.
//

const std = @import("std");
const ast = @import("ast.zig");
const chunked_reader_module = @import("chunked-reader.zig");
const code_generator = @import("code-generator.zig");
const compiler = @import("compiler.zig");
const diagnostic_module = @import("diagnostic.zig");
const parser = @import("parser.zig");
const resolver = @import("resolver.zig");

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualSlices = std.testing.expectEqualSlices;
const expectEqualStrings = std.testing.expectEqualStrings;
const expectError = std.testing.expectError;
const Allocator = std.mem.Allocator;
const ChunkedReader = chunked_reader_module.ChunkedReader;
const LoadState = compiler.LoadState;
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
// The modules of examples/imports, at the paths the compiler asks for them.
//
const imports_files = [_]MemoryFile{
    .{
        .path = "imports/main.js",
        .source =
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
        ,
    },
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
// The entry module of a program whose three imported modules each import one more module that
// they all share. Its load order is main.js, one.js, two.js, three.js, shared.js.
//
const shared_main_source =
    \\import { one } from "./one.js"
    \\import { two } from "./two.js"
    \\import { three } from "./three.js"
    \\
    \\function main() {
    \\  one()
    \\  two()
    \\  three()
    \\}
    \\
    \\main()
    \\
;

//
// The source of one of the three modules shared_main_source imports, naming its function `name`.
//
fn shared_part_source(comptime name: []const u8) []const u8 {
    return "import { shared } from \"./shared.js\"\n" ++
        "export function " ++ name ++ "() {\n" ++
        "  console.log(\"" ++ name ++ "\")\n" ++
        "  shared()\n" ++
        "}\n";
}

//
// The module every part of the shared program imports.
//
const shared_source = "export function shared() {\n  console.log(\"shared\")\n}\n";

//
// The strings the shared program's executable ends with, in load order.
//
const shared_strings = "one\ntwo\nthree\nshared\n";

//
// How long a file waits for an event in a test where the wait should run out, in milliseconds.
//
const short_wait: u32 = 50;

//
// How long a file waits for an event in a test where another worker should set it, in
// milliseconds. It runs out only when the test fails.
//
const long_wait: u32 = 10_000;

//
// The entry module of the tests that import a module that cannot be loaded: the module path
// "./b.js" starts at line 1, column 19.
//
const import_b_source = "import { b } from \"./b.js\"\nfunction main() { b() }\nmain()\n";

//
// One file the memory file opener serves: its bytes, or the error opening it gives, and how
// reading it behaves.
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
    // The error opening the file gives in place of a stream, if any.
    //
    open_error: ?compiler.OpenFileError = null,

    //
    // The position at which a read of the file fails, if any.
    //
    failure_position: ?u32 = null,

    //
    // The event the first read of the file waits for, if any, so a test can hold the file back
    // until another file is opened.
    //
    waits_for: ?*std.Io.Event = null,

    //
    // The event opening the file sets, if any.
    //
    sets_on_open: ?*std.Io.Event = null,
};

//
// The files a memory file opener serves, and how many times it was asked to open a file.
//
const MemoryFiles = struct {
    //
    // The files to serve.
    //
    files: []const MemoryFile,

    //
    // Counts each call to open_memory_file, from any worker, so a test can check each module is
    // opened once.
    //
    open_count: *std.atomic.Value(u32),

    //
    // The most bytes each read of a stream gives, so every file is read in several pieces.
    //
    chunk_size: u32 = 5,

    //
    // How long a file that waits for an event waits before its read fails.
    //
    timeout_milliseconds: u32 = long_wait,
};

//
// One file open_memory_file opened.
//
const MemoryOpenFile = struct {
    //
    // The stream of the file's bytes.
    //
    chunked_reader: ChunkedReader,
};

//
// Opens a file for the compiler from the MemoryFiles `context` points at, counting the call. A
// path it does not have gives error.FileNotFound.
//
fn open_memory_file(
    context: *const anyopaque,
    gpa: Allocator,
    path: []const u8,
    buffer: []u8,
) compiler.OpenFileError!*std.Io.Reader {
    const memory_files: *const MemoryFiles = @ptrCast(@alignCast(context));
    _ = memory_files.open_count.fetchAdd(1, .monotonic);
    for (memory_files.files) |file| {
        if (!std.mem.eql(u8, file.path, path)) {
            continue;
        }
        if (file.sets_on_open) |event| {
            event.set(std.testing.io);
        }
        if (file.open_error) |open_error| {
            return open_error;
        }
        const open_file = try gpa.create(MemoryOpenFile);
        var options: chunked_reader_module.ChunkedReaderOptions = .{
            .chunk_size = memory_files.chunk_size,
            .failure_position = file.failure_position,
        };
        if (file.waits_for) |event| {
            options.gate = .{
                .io = std.testing.io,
                .event = event,
                .timeout_milliseconds = memory_files.timeout_milliseconds,
            };
        }
        chunked_reader_module.init_chunked_reader(
            &open_file.chunked_reader,
            file.source,
            buffer,
            options,
        );
        return &open_file.chunked_reader.interface;
    }
    return error.FileNotFound;
}

//
// Closes a file open_memory_file opened.
//
fn close_memory_file(context: *const anyopaque, gpa: Allocator, reader: *std.Io.Reader) void {
    _ = context;
    const chunked_reader: *ChunkedReader = @fieldParentPtr("interface", reader);
    const open_file: *MemoryOpenFile = @fieldParentPtr("chunked_reader", chunked_reader);
    gpa.destroy(open_file);
}

//
// Returns a file opener that serves `memory_files`.
//
fn memory_file_opener(memory_files: *const MemoryFiles) compiler.FileOpener {
    return .{
        .context = memory_files,
        .open_file = open_memory_file,
        .close_file = close_memory_file,
    };
}

//
// Compiles the program at `entry_path` in `files` with `parallel` workers through std.testing.io,
// expecting it to succeed, and returns the executable, owned by the caller.
//
fn compile_files(
    gpa: Allocator,
    entry_path: []const u8,
    files: []const MemoryFile,
    parallel: u32,
) ![]u8 {
    var open_count: std.atomic.Value(u32) = .init(0);
    const memory_files: MemoryFiles = .{
        .files = files,
        .open_count = &open_count,
    };
    var error_report: compiler.ErrorReport = undefined;
    return compiler.compile(
        gpa,
        std.testing.io,
        entry_path,
        memory_file_opener(&memory_files),
        .{
            .parallel = parallel,
        },
        &error_report,
    );
}

//
// The module path, line, column and message an error report should have.
//
const ExpectedReport = struct {
    module_path: []const u8,
    line: u64,
    column: u64,
    message: []const u8,
};

//
// Compiles the program at `entry_path` in `files` with `parallel` workers, where a file that waits
// for an event waits `timeout_milliseconds`, expects `expected_error` and checks the error report
// against `expected_report`.
//
fn expect_compile_error(
    entry_path: []const u8,
    files: []const MemoryFile,
    parallel: u32,
    timeout_milliseconds: u32,
    expected_error: anyerror,
    expected_report: ExpectedReport,
) !void {
    const gpa = std.testing.allocator;
    var open_count: std.atomic.Value(u32) = .init(0);
    const memory_files: MemoryFiles = .{
        .files = files,
        .open_count = &open_count,
        .timeout_milliseconds = timeout_milliseconds,
    };
    var error_report: compiler.ErrorReport = undefined;
    const result = compiler.compile(
        gpa,
        std.testing.io,
        entry_path,
        memory_file_opener(&memory_files),
        .{
            .parallel = parallel,
        },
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
    const files = [_]MemoryFile{
        .{
            .path = "hello.js",
            .source = hello_source,
        },
    };
    const executable = try compile_files(gpa, "hello.js", &files, 1);
    defer gpa.free(executable);

    const body = [_]ast.Statement{
        .{
            .log_call = .{
                .message = "Hello, world!",
                .location = .{
                    .line = 2,
                    .column = 3,
                },
            },
        },
    };
    const functions = [_]ast.FunctionDeclaration{
        .{
            .name = "main",
            .location = .{
                .line = 1,
                .column = 10,
            },
            .is_exported = false,
            .body = &body,
        },
    };
    const modules = [_]ast.Module{
        .{
            .imports = &.{},
            .functions = &functions,
            .entry_call = .{
                .function_name = "main",
                .location = .{
                    .line = 5,
                    .column = 1,
                },
            },
        },
    };
    const resolution: resolver.Resolution = .{
        .call_targets = &.{},
        .entry_function_index = 0,
    };
    var module_diagnostic: ModuleDiagnostic = undefined;
    const expected = try code_generator.generate_executable(
        gpa,
        &modules,
        &resolution,
        &module_diagnostic,
    );
    defer gpa.free(expected);
    try expectEqualSlices(u8, expected, executable);
}

//
// Checks compile opens each module once, through paths relative to the module that imports it,
// and puts the strings of every module in the executable in load order.
//
test "compile builds a program from imported modules" {
    const gpa = std.testing.allocator;
    var open_count: std.atomic.Value(u32) = .init(0);
    const memory_files: MemoryFiles = .{
        .files = &imports_files,
        .open_count = &open_count,
    };
    var error_report: compiler.ErrorReport = undefined;
    const executable = try compiler.compile(
        gpa,
        std.testing.io,
        "imports/main.js",
        memory_file_opener(&memory_files),
        .{},
        &error_report,
    );
    defer gpa.free(executable);

    try expect(std.mem.endsWith(
        u8,
        executable,
        "Hello from greetings.js\n:)\nGoodbye from parting/farewells.js\nSigning off\n",
    ));
    try expectEqual(3, open_count.load(.monotonic));
}

//
// Checks compile opens each module of an import cycle once, including a module that imports the
// entry module, and normalizes the entry path.
//
test "compile loads each module of an import cycle once" {
    const gpa = std.testing.allocator;
    var open_count: std.atomic.Value(u32) = .init(0);
    const files = [_]MemoryFile{
        .{
            .path = "main.js",
            .source = "import { a } from \"./a.js\"\nexport function main() { a() }\nmain()\n",
        },
        .{
            .path = "a.js",
            .source = "import { main } from \"./main.js\"\nexport function a() {}\n",
        },
    };
    const memory_files: MemoryFiles = .{
        .files = &files,
        .open_count = &open_count,
    };
    var error_report: compiler.ErrorReport = undefined;
    const executable = try compiler.compile(
        gpa,
        std.testing.io,
        "./main.js",
        memory_file_opener(&memory_files),
        .{},
        &error_report,
    );
    defer gpa.free(executable);
    try expectEqual(2, open_count.load(.monotonic));
}

//
// Checks compile loads two files at once: the entry module imports a.js and b.js, and the first
// read of a.js waits until b.js has been opened, so the compile succeeds only when a second worker
// opens b.js while the first is still reading a.js.
//
test "compile loads files in parallel" {
    const gpa = std.testing.allocator;
    var b_opened: std.Io.Event = .unset;
    const files = [_]MemoryFile{
        .{
            .path = "main.js",
            .source = "import { a } from \"./a.js\"\nimport { b } from \"./b.js\"\n" ++
                "function main() {\n  a()\n  b()\n}\nmain()\n",
        },
        .{
            .path = "a.js",
            .source = "export function a() {\n  console.log(\"a\")\n}\n",
            .waits_for = &b_opened,
        },
        .{
            .path = "b.js",
            .source = "export function b() {\n  console.log(\"b\")\n}\n",
            .sets_on_open = &b_opened,
        },
    };
    const executable = try compile_files(gpa, "main.js", &files, 2);
    defer gpa.free(executable);
    try expect(std.mem.endsWith(u8, executable, "a\nb\n"));
}

//
// Checks compile with one worker loads one file at a time: a.js waits for b.js to be opened, which
// only the same worker could do after it, so the read of a.js fails once its wait runs out.
//
test "compile with one worker loads one file at a time" {
    var b_opened: std.Io.Event = .unset;
    const files = [_]MemoryFile{
        .{
            .path = "main.js",
            .source = "import { a } from \"./a.js\"\nimport { b } from \"./b.js\"\n" ++
                "function main() {}\nmain()\n",
        },
        .{
            .path = "a.js",
            .source = "export function a() {}\n",
            .waits_for = &b_opened,
        },
        .{
            .path = "b.js",
            .source = "export function b() {}\n",
            .sets_on_open = &b_opened,
        },
    };
    try expect_compile_error("main.js", &files, 1, short_wait, error.InvalidProgram, .{
        .module_path = "main.js",
        .line = 1,
        .column = 19,
        .message = compiler.file_unreadable_message,
    });
}

//
// The files of the shared program, with each part and the shared module as `parts` gives them.
//
fn shared_files(parts: [4]MemoryFile) [5]MemoryFile {
    return .{
        .{
            .path = "main.js",
            .source = shared_main_source,
        },
        parts[0],
        parts[1],
        parts[2],
        parts[3],
    };
}

//
// Checks compile gives the same executable for every worker count and whatever order the files
// finish in: here one.js, the first file the entry module imports, waits until three.js, the
// last, has been opened.
//
test "compile gives the same executable whatever the worker count and finish order" {
    const gpa = std.testing.allocator;
    const in_order = shared_files(.{
        .{
            .path = "one.js",
            .source = shared_part_source("one"),
        },
        .{
            .path = "two.js",
            .source = shared_part_source("two"),
        },
        .{
            .path = "three.js",
            .source = shared_part_source("three"),
        },
        .{
            .path = "shared.js",
            .source = shared_source,
        },
    });
    const expected = try compile_files(gpa, "main.js", &in_order, 1);
    defer gpa.free(expected);
    try expect(std.mem.endsWith(u8, expected, shared_strings));

    const parallel_counts = [_]u32{ 2, 3, 10, compiler.parallel_max };
    for (parallel_counts) |parallel| {
        const executable = try compile_files(gpa, "main.js", &in_order, parallel);
        defer gpa.free(executable);
        try expectEqualSlices(u8, expected, executable);
    }

    var three_opened: std.Io.Event = .unset;
    const reversed = shared_files(.{
        .{
            .path = "one.js",
            .source = shared_part_source("one"),
            .waits_for = &three_opened,
        },
        .{
            .path = "two.js",
            .source = shared_part_source("two"),
        },
        .{
            .path = "three.js",
            .source = shared_part_source("three"),
            .sets_on_open = &three_opened,
        },
        .{
            .path = "shared.js",
            .source = shared_source,
        },
    });
    const executable = try compile_files(gpa, "main.js", &reversed, 4);
    defer gpa.free(executable);
    try expectEqualSlices(u8, expected, executable);
}

//
// Checks compile carries on with the one worker it runs itself when the system can start no task,
// and gives the same executable.
//
test "compile runs with fewer workers when the system cannot start them" {
    const gpa = std.testing.allocator;
    var threaded: std.Io.Threaded = .init(gpa, .{
        .concurrent_limit = .nothing,
    });
    defer threaded.deinit();

    var open_count: std.atomic.Value(u32) = .init(0);
    const memory_files: MemoryFiles = .{
        .files = &imports_files,
        .open_count = &open_count,
    };
    var error_report: compiler.ErrorReport = undefined;
    const executable = try compiler.compile(
        gpa,
        threaded.io(),
        "imports/main.js",
        memory_file_opener(&memory_files),
        .{
            .parallel = 10,
        },
        &error_report,
    );
    defer gpa.free(executable);

    const expected = try compile_files(gpa, "imports/main.js", &imports_files, 1);
    defer gpa.free(expected);
    try expectEqualSlices(u8, expected, executable);
}

//
// Checks compile reports a tokenizer error in the entry module at its path, line and column.
//
test "compile reports a tokenizer error" {
    const files = [_]MemoryFile{
        .{
            .path = "main.js",
            .source = "function main() {}\nmain();\n",
        },
    };
    try expect_compile_error("main.js", &files, 1, long_wait, error.InvalidSyntax, .{
        .module_path = "main.js",
        .line = 2,
        .column = 7,
        .message = "This character starts no token of the language.",
    });
}

//
// Checks compile reports a parser error in an imported module at that module's path, line and
// column.
//
test "compile reports a parser error in an imported module" {
    const files = [_]MemoryFile{
        .{
            .path = "dir/main.js",
            .source = import_b_source,
        },
        .{
            .path = "dir/b.js",
            .source = "export function b() {\n  console.log(\"b\")\n}\nb()\n",
        },
    };
    try expect_compile_error("dir/main.js", &files, 3, long_wait, error.InvalidSyntax, .{
        .module_path = "dir/b.js",
        .line = 4,
        .column = 1,
        .message = "Expected an import or a function. " ++
            "Only the entry module has a call outside a function.",
    });
}

//
// Checks compile reports a call the resolver cannot resolve, in the module it is in.
//
test "compile reports a resolver error" {
    const files = [_]MemoryFile{
        .{
            .path = "main.js",
            .source = import_b_source,
        },
        .{
            .path = "b.js",
            .source = "export function b() { missing() }\n",
        },
    };
    try expect_compile_error("main.js", &files, 2, long_wait, error.InvalidProgram, .{
        .module_path = "b.js",
        .line = 1,
        .column = 23,
        .message = "This call names no function that this module declares or imports.",
    });
}

//
// Checks compile reports an imported module with no file at the module path in the import.
//
test "compile reports a missing imported file" {
    const files = [_]MemoryFile{
        .{
            .path = "main.js",
            .source = import_b_source,
        },
    };
    try expect_compile_error("main.js", &files, 2, long_wait, error.InvalidProgram, .{
        .module_path = "main.js",
        .line = 1,
        .column = 19,
        .message = compiler.file_not_found_message,
    });
}

//
// Checks compile reports an imported file that cannot be opened, or that fails partway through a
// read, at the module path in the import.
//
test "compile reports an imported file it cannot read" {
    const cannot_open = [_]MemoryFile{
        .{
            .path = "main.js",
            .source = import_b_source,
        },
        .{
            .path = "b.js",
            .open_error = error.FileUnreadable,
        },
    };
    const expected_report: ExpectedReport = .{
        .module_path = "main.js",
        .line = 1,
        .column = 19,
        .message = compiler.file_unreadable_message,
    };
    try expect_compile_error(
        "main.js",
        &cannot_open,
        2,
        long_wait,
        error.InvalidProgram,
        expected_report,
    );

    const fails_partway = [_]MemoryFile{
        .{
            .path = "main.js",
            .source = import_b_source,
        },
        .{
            .path = "b.js",
            .source = "export function b() {}\n",
            .failure_position = 10,
        },
    };
    try expect_compile_error(
        "main.js",
        &fails_partway,
        2,
        long_wait,
        error.InvalidProgram,
        expected_report,
    );
}

//
// Checks compile reports the first error in load order, whichever error the workers find first:
// a.js imports a missing file and b.js breaks the grammar, and a.js waits for b.js to be opened,
// so b.js finishes first when there are several workers.
//
test "compile reports the first error in load order" {
    var b_opened: std.Io.Event = .unset;
    const files = [_]MemoryFile{
        .{
            .path = "main.js",
            .source = "import { a } from \"./a.js\"\nimport { b } from \"./b.js\"\n" ++
                "function main() {}\nmain()\n",
        },
        .{
            .path = "a.js",
            .source = "import { c } from \"./c.js\"\nexport function a() {}\n",
            .waits_for = &b_opened,
        },
        .{
            .path = "b.js",
            .source = "export function b() {\n",
            .sets_on_open = &b_opened,
        },
    };
    try expect_compile_error("main.js", &files, 3, long_wait, error.InvalidProgram, .{
        .module_path = "a.js",
        .line = 1,
        .column = 19,
        .message = compiler.file_not_found_message,
    });
}

//
// Checks compile reports an import of a missing file before a syntax error later in the same
// module, because the import comes first in the file.
//
test "compile reports a module's imports before its own syntax error" {
    const files = [_]MemoryFile{
        .{
            .path = "main.js",
            .source = "import { b } from \"./b.js\"\nfunction main() { @ }\nmain()\n",
        },
    };
    try expect_compile_error("main.js", &files, 2, long_wait, error.InvalidProgram, .{
        .module_path = "main.js",
        .line = 1,
        .column = 19,
        .message = compiler.file_not_found_message,
    });
}

//
// Checks compile returns the EntryFileError for an entry file that does not exist, cannot be
// opened or fails partway through a read, and fills in no error report.
//
test "compile reports an entry file it cannot load" {
    const gpa = std.testing.allocator;
    var open_count: std.atomic.Value(u32) = .init(0);
    var error_report: compiler.ErrorReport = undefined;

    const missing: MemoryFiles = .{
        .files = &.{},
        .open_count = &open_count,
    };
    try expectError(error.EntryFileNotFound, compiler.compile(
        gpa,
        std.testing.io,
        "main.js",
        memory_file_opener(&missing),
        .{},
        &error_report,
    ));

    const cannot_open: MemoryFiles = .{
        .files = &.{
            .{
                .path = "main.js",
                .open_error = error.FileUnreadable,
            },
        },
        .open_count = &open_count,
    };
    try expectError(error.EntryFileUnreadable, compiler.compile(
        gpa,
        std.testing.io,
        "main.js",
        memory_file_opener(&cannot_open),
        .{},
        &error_report,
    ));

    const fails_partway: MemoryFiles = .{
        .files = &.{
            .{
                .path = "main.js",
                .source = hello_source,
                .failure_position = 20,
            },
        },
        .open_count = &open_count,
    };
    try expectError(error.EntryFileUnreadable, compiler.compile(
        gpa,
        std.testing.io,
        "main.js",
        memory_file_opener(&fails_partway),
        .{},
        &error_report,
    ));
    try expectEqual(3, open_count.load(.monotonic));
}

//
// Calls compile on examples/imports with one worker and the allocator checkAllAllocationFailures
// gives, freeing the result. One worker runs no task, because the allocator it gives is not safe
// to share between threads.
//
fn compile_example(gpa: Allocator) !void {
    const executable = compile_files(gpa, "imports/main.js", &imports_files, 1) catch |err| {
        switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => unreachable,
        }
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
// Calls compile on a program with an error with one worker and the allocator
// checkAllAllocationFailures gives, freeing the error report.
//
fn compile_error_example(gpa: Allocator, files: []const MemoryFile) !void {
    var open_count: std.atomic.Value(u32) = .init(0);
    const memory_files: MemoryFiles = .{
        .files = files,
        .open_count = &open_count,
    };
    var error_report: compiler.ErrorReport = undefined;
    _ = compiler.compile(
        gpa,
        std.testing.io,
        "main.js",
        memory_file_opener(&memory_files),
        .{
            .parallel = 1,
        },
        &error_report,
    ) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidSyntax, error.InvalidProgram => {
            gpa.free(error_report.module_path);
            return;
        },
        error.EntryFileNotFound, error.EntryFileUnreadable => unreachable,
    };
    unreachable;
}

//
// Checks compile leaks no memory when an allocation fails on the way to an error report: a
// resolver error in an imported module, an imported file that does not exist and a syntax error.
//
test "compile frees everything when an allocation fails while reporting an error" {
    const gpa = std.testing.allocator;
    const resolver_error = [_]MemoryFile{
        .{
            .path = "main.js",
            .source = import_b_source,
        },
        .{
            .path = "b.js",
            .source = "export function b() { c() }\n",
        },
    };
    try std.testing.checkAllAllocationFailures(gpa, compile_error_example, .{&resolver_error});
    const missing_file = [_]MemoryFile{
        .{
            .path = "main.js",
            .source = import_b_source,
        },
    };
    try std.testing.checkAllAllocationFailures(gpa, compile_error_example, .{&missing_file});
    const syntax_error = [_]MemoryFile{
        .{
            .path = "main.js",
            .source = "function main() { @ }\nmain()\n",
        },
    };
    try std.testing.checkAllAllocationFailures(gpa, compile_error_example, .{&syntax_error});
}

//
// Loads the program at `entry_path` in `files` into `load_state` with one worker.
//
fn load_files(
    gpa: Allocator,
    load_state: *LoadState,
    entry_path: []const u8,
    files: []const MemoryFile,
) Allocator.Error!void {
    var open_count: std.atomic.Value(u32) = .init(0);
    const memory_files: MemoryFiles = .{
        .files = files,
        .open_count = &open_count,
        .timeout_milliseconds = short_wait,
    };
    try compiler.__compile_load_files(
        gpa,
        std.testing.io,
        load_state,
        entry_path,
        memory_file_opener(&memory_files),
        .{
            .parallel = 1,
        },
    );
}

//
// Checks __compile_free_load_state frees every kind of file: parsed, broken and missing.
//
test "__compile_free_load_state frees every file" {
    const gpa = std.testing.allocator;
    var load_state: LoadState = .empty;
    const files = [_]MemoryFile{
        .{
            .path = "main.js",
            .source = "import { a } from \"./a.js\"\nimport { b } from \"./b.js\"\n" ++
                "function main() {}\nmain()\n",
        },
        .{
            .path = "a.js",
            .source = "export function a() {\n",
        },
    };
    try load_files(gpa, &load_state, "main.js", &files);
    try expectEqual(3, load_state.files.items.len);
    compiler.__compile_free_load_state(gpa, &load_state);

    var empty_state: LoadState = .empty;
    compiler.__compile_free_load_state(gpa, &empty_state);
}

//
// Checks __compile_load_files loads every file the entry file reaches, in the order they joined
// the queue, with the outcome of each and the imports each read.
//
test "__compile_load_files loads every file into the queue" {
    const gpa = std.testing.allocator;
    var load_state: LoadState = .empty;
    defer compiler.__compile_free_load_state(gpa, &load_state);
    try load_files(gpa, &load_state, "imports/./main.js", &imports_files);

    const files = load_state.files.items;
    try expectEqual(3, files.len);
    try expectEqualStrings("imports/main.js", files[0].path);
    try expectEqualStrings("imports/greetings.js", files[1].path);
    try expectEqualStrings("imports/parting/farewells.js", files[2].path);
    try expectEqual(.entry, files[0].module_kind);
    try expectEqual(.imported, files[1].module_kind);
    for (files) |file| {
        try expectEqual(.parsed, file.outcome);
    }
    try expectEqual(2, files[0].imports.items.len);
    try expectEqual(1, files[0].imports.items[0].file_index);
    try expectEqual(2, files[0].imports.items[1].file_index);
    try expectEqual(1, files[2].imports.items[0].file_index);
    try expectEqual(1, files[2].imports.items[0].location.line);
    try expectEqual(23, files[2].imports.items[0].location.column);
    try expectEqual(3, load_state.next_file_index);
    try expectEqual(0, load_state.busy_worker_count);
}

//
// Calls __compile_load_files on examples/imports with the allocator checkAllAllocationFailures
// gives.
//
fn load_files_example(gpa: Allocator) !void {
    var load_state: LoadState = .empty;
    defer compiler.__compile_free_load_state(gpa, &load_state);
    try load_files(gpa, &load_state, "imports/main.js", &imports_files);
}

//
// Checks __compile_load_files returns OutOfMemory and leaks nothing when any allocation fails,
// whether the queue, the opener or the parser runs out.
//
test "__compile_load_files frees everything when an allocation fails" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, load_files_example, .{});
}

//
// Checks __compile_queue_file adds a new file once, returns the index of a file the queue already
// holds and frees the path it was given then.
//
test "__compile_queue_file adds a file once" {
    const gpa = std.testing.allocator;
    var load_state: LoadState = .empty;
    defer compiler.__compile_free_load_state(gpa, &load_state);

    const entry_index = try compiler.__compile_queue_file(
        gpa,
        std.testing.io,
        &load_state,
        try gpa.dupe(u8, "main.js"),
        .entry,
    );
    const a_index = try compiler.__compile_queue_file(
        gpa,
        std.testing.io,
        &load_state,
        try gpa.dupe(u8, "a.js"),
        .imported,
    );
    const again_index = try compiler.__compile_queue_file(
        gpa,
        std.testing.io,
        &load_state,
        try gpa.dupe(u8, "a.js"),
        .imported,
    );
    try expectEqual(0, entry_index);
    try expectEqual(1, a_index);
    try expectEqual(1, again_index);
    try expectEqual(2, load_state.files.items.len);
    try expectEqual(.waiting, load_state.files.items[1].outcome);
    try expectEqual(.imported, load_state.files.items[1].module_kind);
    try expectEqual(0, load_state.next_file_index);

    //
    // Loading never ran, so the files are marked missing for the free to skip their modules.
    //
    for (load_state.files.items) |file| {
        file.outcome = .not_found;
    }
}

//
// Calls __compile_queue_file for two paths with the allocator checkAllAllocationFailures gives.
//
fn queue_file_example(gpa: Allocator) !void {
    var load_state: LoadState = .empty;
    defer compiler.__compile_free_load_state(gpa, &load_state);
    _ = try compiler.__compile_queue_file(
        gpa,
        std.testing.io,
        &load_state,
        try gpa.dupe(u8, "main.js"),
        .entry,
    );
    _ = try compiler.__compile_queue_file(
        gpa,
        std.testing.io,
        &load_state,
        try gpa.dupe(u8, "a.js"),
        .imported,
    );
    for (load_state.files.items) |file| {
        file.outcome = .not_found;
    }
}

//
// Checks __compile_queue_file frees the path and leaks nothing when an allocation fails.
//
test "__compile_queue_file frees everything when an allocation fails" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, queue_file_example, .{});
}

//
// Checks __compile_load_worker loads the queue's files, and the files they add, until the queue
// is empty.
//
test "__compile_load_worker loads every file in the queue" {
    const gpa = std.testing.allocator;
    var load_state: LoadState = .empty;
    defer compiler.__compile_free_load_state(gpa, &load_state);
    _ = try compiler.__compile_queue_file(
        gpa,
        std.testing.io,
        &load_state,
        try gpa.dupe(u8, "imports/main.js"),
        .entry,
    );

    var open_count: std.atomic.Value(u32) = .init(0);
    const memory_files: MemoryFiles = .{
        .files = &imports_files,
        .open_count = &open_count,
    };
    compiler.__compile_load_worker(
        gpa,
        std.testing.io,
        &load_state,
        memory_file_opener(&memory_files),
    );
    try expectEqual(3, load_state.files.items.len);
    try expectEqual(3, load_state.next_file_index);
    try expectEqual(3, open_count.load(.monotonic));
    for (load_state.files.items) |file| {
        try expectEqual(.parsed, file.outcome);
    }
}

//
// Calls __compile_load_worker_claim, so a test can run it as a task while another busy worker
// holds the queue.
//
fn claim_task(load_state: *LoadState) ?*compiler.LoadedFile {
    return compiler.__compile_load_worker_claim(std.testing.io, load_state);
}

//
// Checks __compile_load_worker_claim takes the front of the queue, returns null when the queue is
// empty and no worker is busy or memory has run out, and waits while another worker is busy until
// a file joins the queue.
//
test "__compile_load_worker_claim takes files and waits for busy workers" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var load_state: LoadState = .empty;
    defer compiler.__compile_free_load_state(gpa, &load_state);
    defer {
        for (load_state.files.items) |file| {
            file.outcome = .not_found;
        }
    }

    try expectEqual(null, compiler.__compile_load_worker_claim(io, &load_state));

    _ = try compiler.__compile_queue_file(gpa, io, &load_state, try gpa.dupe(u8, "a.js"), .entry);
    const a_file = compiler.__compile_load_worker_claim(io, &load_state).?;
    try expectEqualStrings("a.js", a_file.path);
    try expectEqual(1, load_state.busy_worker_count);
    try expectEqual(1, load_state.next_file_index);

    var claim_future = try io.concurrent(claim_task, .{&load_state});
    _ = try compiler.__compile_queue_file(
        gpa,
        io,
        &load_state,
        try gpa.dupe(u8, "b.js"),
        .imported,
    );
    const b_file = claim_future.await(io).?;
    try expectEqualStrings("b.js", b_file.path);
    try expectEqual(2, load_state.busy_worker_count);

    compiler.__compile_load_worker_finish(io, &load_state);
    compiler.__compile_load_worker_finish(io, &load_state);
    _ = try compiler.__compile_queue_file(
        gpa,
        io,
        &load_state,
        try gpa.dupe(u8, "c.js"),
        .imported,
    );
    load_state.out_of_memory = true;
    try expectEqual(null, compiler.__compile_load_worker_claim(io, &load_state));
}

//
// Checks __compile_load_worker_finish counts the worker as no longer busy.
//
test "__compile_load_worker_finish counts the worker out" {
    var load_state: LoadState = .empty;
    load_state.busy_worker_count = 2;
    compiler.__compile_load_worker_finish(std.testing.io, &load_state);
    try expectEqual(1, load_state.busy_worker_count);
    compiler.__compile_load_worker_finish(std.testing.io, &load_state);
    try expectEqual(0, load_state.busy_worker_count);
}

//
// Checks __compile_record_out_of_memory sets the flag that stops every worker.
//
test "__compile_record_out_of_memory stops the workers" {
    var load_state: LoadState = .empty;
    compiler.__compile_record_out_of_memory(std.testing.io, &load_state);
    try expect(load_state.out_of_memory);
    try expectEqual(null, compiler.__compile_load_worker_claim(std.testing.io, &load_state));
}

//
// Queues the file at `path` as the only file of `load_state` and loads it from `files` with
// __compile_load_file, returning the file.
//
fn load_one_file(
    gpa: Allocator,
    load_state: *LoadState,
    path: []const u8,
    module_kind: parser.ModuleKind,
    files: []const MemoryFile,
) !*compiler.LoadedFile {
    const file_index = try compiler.__compile_queue_file(
        gpa,
        std.testing.io,
        load_state,
        try gpa.dupe(u8, path),
        module_kind,
    );
    const file = load_state.files.items[file_index];
    var open_count: std.atomic.Value(u32) = .init(0);
    const memory_files: MemoryFiles = .{
        .files = files,
        .open_count = &open_count,
    };
    var buffer: [8]u8 = undefined;
    compiler.__compile_load_file(
        gpa,
        std.testing.io,
        load_state,
        file,
        memory_file_opener(&memory_files),
        &buffer,
    );
    load_state.next_file_index = @intCast(load_state.files.items.len);
    return file;
}

//
// Marks every file of `load_state` that loading never reached as missing, so the free skips their
// modules.
//
fn mark_waiting_files(load_state: *LoadState) void {
    for (load_state.files.items) |file| {
        if (file.outcome == .waiting) {
            file.outcome = .not_found;
        }
    }
}

//
// Checks __compile_load_file parses a file, queues each file it imports and records the imports.
//
test "__compile_load_file parses a file and queues its imports" {
    const gpa = std.testing.allocator;
    var load_state: LoadState = .empty;
    defer compiler.__compile_free_load_state(gpa, &load_state);
    defer mark_waiting_files(&load_state);

    const file = try load_one_file(gpa, &load_state, "imports/main.js", .entry, &imports_files);
    try expectEqual(.parsed, file.outcome);
    try expectEqual(2, file.module.imports.len);
    try expectEqual(1, file.module.functions.len);
    try expectEqual(3, load_state.files.items.len);
    try expectEqualStrings("imports/parting/farewells.js", load_state.files.items[2].path);
    try expectEqual(2, file.imports.items.len);
    try expectEqual(2, file.imports.items[1].location.line);
}

//
// Checks __compile_load_file records each outcome a file can have: missing, unreadable when it
// cannot be opened or a read fails, and invalid syntax with the Diagnostic, keeping the imports
// it read before the error.
//
test "__compile_load_file records why a file did not load" {
    const gpa = std.testing.allocator;
    var load_state: LoadState = .empty;
    defer compiler.__compile_free_load_state(gpa, &load_state);
    defer mark_waiting_files(&load_state);
    const files = [_]MemoryFile{
        .{
            .path = "closed.js",
            .open_error = error.FileUnreadable,
        },
        .{
            .path = "broken.js",
            .source = "export function b() {}\n",
            .failure_position = 12,
        },
        .{
            .path = "bad.js",
            .source = "import { c } from \"./c.js\"\n@",
        },
    };

    const missing = try load_one_file(gpa, &load_state, "missing.js", .imported, &files);
    try expectEqual(.not_found, missing.outcome);
    const closed = try load_one_file(gpa, &load_state, "closed.js", .imported, &files);
    try expectEqual(.unreadable, closed.outcome);
    const broken = try load_one_file(gpa, &load_state, "broken.js", .imported, &files);
    try expectEqual(.unreadable, broken.outcome);
    const bad = try load_one_file(gpa, &load_state, "bad.js", .imported, &files);
    try expectEqual(.invalid_syntax, bad.outcome);
    try expectEqual(2, bad.diagnostic.location.line);
    try expectEqual(1, bad.diagnostic.location.column);
    try expectEqual(1, bad.imports.items.len);
    try expectEqualStrings("c.js", load_state.files.items[bad.imports.items[0].file_index].path);
}

//
// Calls __compile_load_file on a file with an import with the allocator
// checkAllAllocationFailures gives, returning OutOfMemory when a worker recorded it.
//
fn load_file_example(gpa: Allocator) !void {
    var load_state: LoadState = .empty;
    defer compiler.__compile_free_load_state(gpa, &load_state);
    defer mark_waiting_files(&load_state);
    _ = try load_one_file(gpa, &load_state, "imports/main.js", .entry, &imports_files);
    if (load_state.out_of_memory) {
        return error.OutOfMemory;
    }
}

//
// Checks __compile_load_file records running out of memory, in the opener or the parser, and
// leaks nothing.
//
test "__compile_load_file records an allocation that fails" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, load_file_example, .{});
}

//
// Calls __compile_load_file_on_import for `module_path` from the file at `importer_path`.
//
fn on_import(
    gpa: Allocator,
    load_state: *LoadState,
    importer: *compiler.LoadedFile,
    module_path: []const u8,
) !void {
    var import_context: compiler.ImportContext = .{
        .io = std.testing.io,
        .load_state = load_state,
        .file = importer,
    };
    const import: ast.ImportDeclaration = .{
        .names = &.{},
        .module_path = module_path,
        .module_path_location = .{
            .line = 3,
            .column = 19,
        },
    };
    try compiler.__compile_load_file_on_import(&import_context, gpa, &import);
}

//
// Checks __compile_load_file_on_import resolves a module path against the importing file's
// directory, or the entry path's directory for a file with none, and adds each file once.
//
test "__compile_load_file_on_import queues the imported file" {
    const gpa = std.testing.allocator;
    var load_state: LoadState = .empty;
    defer compiler.__compile_free_load_state(gpa, &load_state);
    defer mark_waiting_files(&load_state);

    const io = std.testing.io;
    const main_index = try compiler.__compile_queue_file(
        gpa,
        io,
        &load_state,
        try gpa.dupe(u8, "main.js"),
        .entry,
    );
    const nested_index = try compiler.__compile_queue_file(
        gpa,
        io,
        &load_state,
        try gpa.dupe(u8, "app/lib/nested.js"),
        .imported,
    );
    const main_file = load_state.files.items[main_index];
    const nested_file = load_state.files.items[nested_index];

    try on_import(gpa, &load_state, main_file, "./app/a.js");
    try on_import(gpa, &load_state, nested_file, "../a.js");
    try on_import(gpa, &load_state, nested_file, "./b.js");

    try expectEqual(4, load_state.files.items.len);
    try expectEqualStrings("app/a.js", load_state.files.items[2].path);
    try expectEqualStrings("app/lib/b.js", load_state.files.items[3].path);
    try expectEqual(1, main_file.imports.items.len);
    try expectEqual(2, main_file.imports.items[0].file_index);
    try expectEqual(2, nested_file.imports.items.len);
    try expectEqual(2, nested_file.imports.items[0].file_index);
    try expectEqual(3, nested_file.imports.items[1].file_index);
    try expectEqual(3, nested_file.imports.items[1].location.line);
    try expectEqual(19, nested_file.imports.items[1].location.column);
}

//
// Calls __compile_load_file_on_import with the allocator checkAllAllocationFailures gives.
//
fn on_import_example(gpa: Allocator) !void {
    var load_state: LoadState = .empty;
    defer compiler.__compile_free_load_state(gpa, &load_state);
    defer mark_waiting_files(&load_state);
    const main_index = try compiler.__compile_queue_file(
        gpa,
        std.testing.io,
        &load_state,
        try gpa.dupe(u8, "main.js"),
        .entry,
    );
    try on_import(gpa, &load_state, load_state.files.items[main_index], "./a.js");
}

//
// Checks __compile_load_file_on_import leaks nothing when an allocation fails.
//
test "__compile_load_file_on_import frees everything when an allocation fails" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, on_import_example, .{});
}

//
// Checks __compile_load_order lists the files breadth first from the entry file, in the order each
// file declares its imports, whatever order they joined the queue in.
//
test "__compile_load_order puts the files in load order" {
    const gpa = std.testing.allocator;
    var load_state: LoadState = .empty;
    defer compiler.__compile_free_load_state(gpa, &load_state);
    try load_files(gpa, &load_state, "imports/main.js", &imports_files);

    //
    // The queue order here is the load order, so the test swaps two files' imports to give a
    // file that joined the queue later an earlier place in load order.
    //
    const main_imports = load_state.files.items[0].imports.items;
    std.mem.swap(compiler.LoadedImport, &main_imports[0], &main_imports[1]);

    var module_diagnostic: ModuleDiagnostic = undefined;
    const load_order = try compiler.__compile_load_order(
        gpa,
        load_state.files.items,
        &module_diagnostic,
    );
    defer gpa.free(load_order);
    try expectEqualSlices(u32, &.{ 0, 2, 1 }, load_order);
}

//
// Loads `files` from main.js and expects __compile_load_order to report `expected_error` in the
// file at `module_index` in the queue, at `line` and `column`, with `message`.
//
fn expect_load_order_error(
    files: []const MemoryFile,
    expected_error: anyerror,
    module_index: u32,
    line: u64,
    column: u64,
    message: []const u8,
) !void {
    const gpa = std.testing.allocator;
    var load_state: LoadState = .empty;
    defer compiler.__compile_free_load_state(gpa, &load_state);
    try load_files(gpa, &load_state, "main.js", files);

    var module_diagnostic: ModuleDiagnostic = undefined;
    try expectError(expected_error, compiler.__compile_load_order(
        gpa,
        load_state.files.items,
        &module_diagnostic,
    ));
    try expectEqual(module_index, module_diagnostic.module_index);
    try expectEqual(line, module_diagnostic.diagnostic.location.line);
    try expectEqual(column, module_diagnostic.diagnostic.location.column);
    try expectEqualStrings(message, module_diagnostic.diagnostic.message);
}

//
// Checks __compile_load_order reports an import of a missing file, an import of a file it cannot
// read, and a syntax error, each in the module it is in.
//
test "__compile_load_order reports the first error in load order" {
    try expect_load_order_error(
        &.{
            .{
                .path = "main.js",
                .source = import_b_source,
            },
        },
        error.InvalidProgram,
        0,
        1,
        19,
        compiler.file_not_found_message,
    );
    try expect_load_order_error(
        &.{
            .{
                .path = "main.js",
                .source = import_b_source,
            },
            .{
                .path = "b.js",
                .open_error = error.FileUnreadable,
            },
        },
        error.InvalidProgram,
        0,
        1,
        19,
        compiler.file_unreadable_message,
    );
    try expect_load_order_error(
        &.{
            .{
                .path = "main.js",
                .source = import_b_source,
            },
            .{
                .path = "b.js",
                .source = "export function b() {\n  @\n}\n",
            },
        },
        error.InvalidSyntax,
        1,
        2,
        3,
        "This character starts no token of the language.",
    );
}

//
// Calls __compile_load_order on examples/imports with the allocator checkAllAllocationFailures
// gives.
//
fn load_order_example(gpa: Allocator, files: []const *compiler.LoadedFile) !void {
    var module_diagnostic: ModuleDiagnostic = undefined;
    const load_order = try compiler.__compile_load_order(gpa, files, &module_diagnostic);
    gpa.free(load_order);
}

//
// Checks __compile_load_order leaks nothing when an allocation fails.
//
test "__compile_load_order frees everything when an allocation fails" {
    const gpa = std.testing.allocator;
    var load_state: LoadState = .empty;
    defer compiler.__compile_free_load_state(gpa, &load_state);
    try load_files(gpa, &load_state, "imports/main.js", &imports_files);
    try std.testing.checkAllAllocationFailures(
        gpa,
        load_order_example,
        .{load_state.files.items},
    );
}

//
// Checks __compile_load_order_report points the ModuleDiagnostic at the file and the Diagnostic.
//
test "__compile_load_order_report points at the module" {
    var module_diagnostic: ModuleDiagnostic = undefined;
    compiler.__compile_load_order_report(&module_diagnostic, 4, .{
        .location = .{
            .line = 7,
            .column = 2,
        },
        .message = "message",
    });
    try expectEqual(4, module_diagnostic.module_index);
    try expectEqual(7, module_diagnostic.diagnostic.location.line);
    try expectEqual(2, module_diagnostic.diagnostic.location.column);
    try expectEqualStrings("message", module_diagnostic.diagnostic.message);
}

//
// Checks __compile_order_modules lists the modules in load order and points each import at the
// position in load order of the module it names.
//
test "__compile_order_modules numbers the modules in load order" {
    const gpa = std.testing.allocator;
    var load_state: LoadState = .empty;
    defer compiler.__compile_free_load_state(gpa, &load_state);
    try load_files(gpa, &load_state, "imports/main.js", &imports_files);
    const files = load_state.files.items;

    const ordered_modules = try compiler.__compile_order_modules(gpa, files, &.{ 0, 2, 1 });
    defer compiler.__compile_free_ordered_modules(gpa, &ordered_modules);
    try expectEqual(files[0].module.functions.ptr, ordered_modules.modules[0].functions.ptr);
    try expectEqual(files[2].module.functions.ptr, ordered_modules.modules[1].functions.ptr);
    try expectEqual(files[1].module.functions.ptr, ordered_modules.modules[2].functions.ptr);
    try expectEqualSlices(u32, &.{ 2, 1 }, ordered_modules.import_targets[0]);
    try expectEqualSlices(u32, &.{2}, ordered_modules.import_targets[1]);
    try expectEqualSlices(u32, &.{}, ordered_modules.import_targets[2]);
}

//
// Calls __compile_order_modules with the allocator checkAllAllocationFailures gives.
//
fn order_modules_example(gpa: Allocator, files: []const *compiler.LoadedFile) !void {
    const ordered_modules = try compiler.__compile_order_modules(gpa, files, &.{ 0, 1, 2 });
    compiler.__compile_free_ordered_modules(gpa, &ordered_modules);
}

//
// Checks __compile_order_modules leaks nothing when an allocation fails.
//
test "__compile_order_modules frees everything when an allocation fails" {
    const gpa = std.testing.allocator;
    var load_state: LoadState = .empty;
    defer compiler.__compile_free_load_state(gpa, &load_state);
    try load_files(gpa, &load_state, "imports/main.js", &imports_files);
    try std.testing.checkAllAllocationFailures(
        gpa,
        order_modules_example,
        .{load_state.files.items},
    );
}

//
// Checks __compile_free_ordered_modules frees the lists and leaves the trees alone.
//
test "__compile_free_ordered_modules frees the lists" {
    const gpa = std.testing.allocator;
    const modules = try gpa.alloc(ast.Module, 1);
    modules[0] = .{
        .imports = &.{},
        .functions = &.{},
        .entry_call = null,
    };
    const import_targets = try gpa.alloc([]const u32, 1);
    import_targets[0] = try gpa.alloc(u32, 2);
    compiler.__compile_free_ordered_modules(gpa, &.{
        .modules = modules,
        .import_targets = import_targets,
    });
}

//
// Returns a pointer to `length` bytes starting at `byte`, so a test can give the code generator a
// message too large to allocate. The code generator reads only its length before it stops.
//
fn message_of_length(byte: *const u8, length: u64) []const u8 {
    const bytes: [*]const u8 = @ptrCast(byte);
    return bytes[0..length];
}

//
// Checks __compile_generate builds the executable, and reports an error from the resolver and from
// the code generator with the position of the module in load order.
//
test "__compile_generate resolves and generates" {
    const gpa = std.testing.allocator;
    var import_targets_storage = [_][]const u32{&.{}};
    var module_diagnostic: ModuleDiagnostic = undefined;

    const call_body = [_]ast.Statement{
        .{
            .function_call = .{
                .function_name = "missing",
                .location = .{
                    .line = 2,
                    .column = 3,
                },
            },
        },
    };
    const byte: u8 = 'x';
    const log_body = [_]ast.Statement{
        .{
            .log_call = .{
                .message = message_of_length(&byte, 1 << 31),
                .location = .{
                    .line = 2,
                    .column = 3,
                },
            },
        },
    };
    const bodies = [_][]const ast.Statement{ &.{}, &call_body, &log_body };
    for (bodies, 0..) |body, body_index| {
        const functions = [_]ast.FunctionDeclaration{
            .{
                .name = "main",
                .location = .{
                    .line = 1,
                    .column = 10,
                },
                .is_exported = false,
                .body = body,
            },
        };
        var modules = [_]ast.Module{
            .{
                .imports = &.{},
                .functions = &functions,
                .entry_call = .{
                    .function_name = "main",
                    .location = .{
                        .line = 4,
                        .column = 1,
                    },
                },
            },
        };
        const ordered_modules: compiler.OrderedModules = .{
            .modules = &modules,
            .import_targets = &import_targets_storage,
        };
        const result = compiler.__compile_generate(gpa, &ordered_modules, &module_diagnostic);
        if (body_index == 0) {
            const executable = try result;
            defer gpa.free(executable);
            try expect(std.mem.startsWith(u8, executable, std.elf.MAGIC));
            continue;
        }
        try expectError(error.InvalidProgram, result);
        try expectEqual(0, module_diagnostic.module_index);
        try expectEqual(2, module_diagnostic.diagnostic.location.line);
        try expectEqual(3, module_diagnostic.diagnostic.location.column);
    }
    try expectEqualStrings(
        code_generator.executable_size_message,
        module_diagnostic.diagnostic.message,
    );
}

//
// Calls __compile_generate on a one-function program with the allocator
// checkAllAllocationFailures gives.
//
fn generate_example(gpa: Allocator) !void {
    const functions = [_]ast.FunctionDeclaration{
        .{
            .name = "main",
            .location = .{
                .line = 1,
                .column = 10,
            },
            .is_exported = false,
            .body = &.{},
        },
    };
    var modules = [_]ast.Module{
        .{
            .imports = &.{},
            .functions = &functions,
            .entry_call = .{
                .function_name = "main",
                .location = .{
                    .line = 2,
                    .column = 1,
                },
            },
        },
    };
    var import_targets = [_][]const u32{&.{}};
    var module_diagnostic: ModuleDiagnostic = undefined;
    const executable = try compiler.__compile_generate(gpa, &.{
        .modules = &modules,
        .import_targets = &import_targets,
    }, &module_diagnostic);
    gpa.free(executable);
}

//
// Checks __compile_generate leaks nothing when an allocation fails.
//
test "__compile_generate frees everything when an allocation fails" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, generate_example, .{});
}

//
// Checks __compile_fill_error_report copies the module path and fills in the line, column and
// message.
//
test "__compile_fill_error_report fills in the path, line and column" {
    const gpa = std.testing.allocator;
    const module_diagnostic: ModuleDiagnostic = .{
        .module_index = 1,
        .diagnostic = .{
            .location = .{
                .line = 3,
                .column = 5,
            },
            .message = "message",
        },
    };
    var error_report: compiler.ErrorReport = undefined;
    try compiler.__compile_fill_error_report(gpa, "dir/b.js", &module_diagnostic, &error_report);
    defer gpa.free(error_report.module_path);
    try expectEqualStrings("dir/b.js", error_report.module_path);
    try expectEqual(3, error_report.location.line);
    try expectEqual(5, error_report.location.column);
    try expectEqualStrings("message", error_report.message);
}

//
// Checks __compile_fill_error_report returns OutOfMemory when the copy of the path fails.
//
test "__compile_fill_error_report returns OutOfMemory when the copy fails" {
    const module_diagnostic: ModuleDiagnostic = .{
        .module_index = 0,
        .diagnostic = .{
            .location = .{
                .line = 1,
                .column = 1,
            },
            .message = "message",
        },
    };
    var error_report: compiler.ErrorReport = undefined;
    try expectError(error.OutOfMemory, compiler.__compile_fill_error_report(
        std.testing.failing_allocator,
        "main.js",
        &module_diagnostic,
        &error_report,
    ));
}
