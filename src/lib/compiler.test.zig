//
// Tests compile and its helpers: that it loads every module through the file opener it is given,
// once each and with several workers at once, puts the modules in load order whatever order they
// finish in, builds the executable the code generator gives, reports the first error in load order
// with the module's path, line and column, and leaks no memory when an allocation fails. The file
// opener here serves files from memory in small chunks, so no test touches the disk.
//

const std = @import("std");
const runtime_libraries = @import("runtime_libraries");
const chunked_reader_module = @import("chunked-reader.zig");
const compiler = @import("compiler.zig");
const commonjs = @import("commonjs.zig");
const diagnostic_module = @import("diagnostic.zig");
const executable_module = @import("executable.zig");
const linker = @import("linker.zig");
const module_resolver = @import("module-resolver.zig");
const runtime_image_module = @import("runtime-image.zig");
const runtime_pack = @import("runtime-pack.zig");
const stage_clock_module = @import("stage-clock.zig");
const syntax_tree = @import("syntax-tree.zig");
const target_module = @import("target.zig");

const assert = std.debug.assert;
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
// The runtime image of the processor the tests run on, with the bytes of the library built into
// the compiler that it borrows. Each test that compiles opens one with open_test_runtime and closes it before it
// ends, so the debug allocator's leak check after each test finds both freed.
//
const TestRuntime = struct {
    //
    // The library's bytes, which `image` borrows.
    //
    bytes: []const u8,

    //
    // The runtime package read from `bytes`.
    //
    pack: runtime_pack.RuntimePack,

    //
    // The image that holds the package, as the compiler makes it.
    //
    image: runtime_image_module.RuntimeImage,
};

//
// The test runtime the running test opened, which test_runtime returns, or null between tests.
//
var open_runtime: ?*TestRuntime = null;

//
// Reads the runtime library built into the compiler for the processor the tests run on into
// `holder`, as the compiler reads it, and makes it the one test_runtime returns.
//
fn open_test_runtime(holder: *TestRuntime) !void {
    assert(open_runtime == null);
    holder.bytes = runtime_libraries.x86_64;
    if (target_module.target_processor(target_module.host_target) == .aarch64) {
        holder.bytes = runtime_libraries.aarch64;
    }
    try runtime_pack.read_runtime_pack(holder.bytes, &holder.pack);
    holder.image = runtime_image_module.from_pack(&holder.pack);
    open_runtime = holder;
}

//
// Frees what open_test_runtime read into `holder`.
//
fn close_test_runtime(holder: *TestRuntime) void {
    assert(open_runtime == holder);
    runtime_image_module.free_runtime_image(std.testing.allocator, &holder.image);
    open_runtime = null;
}

//
// Returns the runtime image the running test opened with open_test_runtime.
//
fn test_runtime() *const runtime_image_module.RuntimeImage {
    const holder = open_runtime orelse @panic("this test compiles, so it opens the test runtime first");
    return &holder.image;
}

//
// Returns the worker settings that open files from `memory_files` and use the test runtime.
//
fn memory_worker_settings(memory_files: *const MemoryFiles) compiler.WorkerSettings {
    return .{
        .file_opener = memory_file_opener(memory_files),
        .runtime = test_runtime(),
    };
}

//
// Counts the executables compile hands over, without writing them anywhere.
//
fn count_executable(
    context: *anyopaque,
    executable: *const executable_module.Executable,
) compiler.OutputError!void {
    _ = executable;
    const count: *u32 = @ptrCast(@alignCast(context));
    count.* += 1;
}

//
// Returns an ExecutableOutput that counts the executables in `count`.
//
fn counting_output(count: *u32) compiler.ExecutableOutput {
    return .{
        .context = count,
        .write_executable = count_executable,
    };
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
    var output_count: u32 = 0;
    const result = compiler.compile(
        gpa,
        std.testing.io,
        entry_path,
        memory_file_opener(&memory_files),
        .{
            .parallel = parallel,
            .runtime = test_runtime(),
        },
        counting_output(&output_count),
        &error_report,
    );
    try expectError(expected_error, result);
    defer compiler.free_error_report(gpa, &error_report);
    try expectEqualStrings(expected_report.module_path, error_report.module_path);
    try expectEqual(expected_report.line, error_report.location.line);
    try expectEqual(expected_report.column, error_report.location.column);
    try expectEqualStrings(expected_report.message, error_report.message);
}

//
// Compiles the program at `entry_path` in `files` with `parallel` workers through `io`, expecting
// every module to load and the compile to stop at the stage that is still missing, and returns
// how many times a file was opened.
//
fn expect_compile_loads(
    io: std.Io,
    entry_path: []const u8,
    files: []const MemoryFile,
    parallel: u32,
) !u32 {
    const gpa = std.testing.allocator;
    var open_count: std.atomic.Value(u32) = .init(0);
    const memory_files: MemoryFiles = .{
        .files = files,
        .open_count = &open_count,
    };
    var error_report: compiler.ErrorReport = undefined;
    var output_count: u32 = 0;
    const result = compiler.compile(
        gpa,
        io,
        entry_path,
        memory_file_opener(&memory_files),
        .{
            .parallel = parallel,
            .runtime = test_runtime(),
        },
        counting_output(&output_count),
        &error_report,
    );
    try result;
    try expectEqual(1, output_count);
    return open_count.load(.monotonic);
}

//
// Checks compile marks its stages done on the clock in its options: moving the clock's last mark
// back a second puts that second in the load stage, which compile marks first, the linker marks
// the resolve, layout and generate stages, and compile leaves the free and write stages to its
// caller.
//
test "compile marks its stages done on the stage clock" {
    var runtime_holder: TestRuntime = undefined;
    try open_test_runtime(&runtime_holder);
    defer close_test_runtime(&runtime_holder);
    const gpa = std.testing.allocator;
    var open_count: std.atomic.Value(u32) = .init(0);
    const memory_files: MemoryFiles = .{
        .files = &imports_files,
        .open_count = &open_count,
    };
    var clock: stage_clock_module.StageClock = undefined;
    stage_clock_module.init_stage_clock(&clock, std.testing.io);
    clock.last_mark.nanoseconds -= std.time.ns_per_s;
    var error_report: compiler.ErrorReport = undefined;
    var output_count: u32 = 0;
    try compiler.compile(
        gpa,
        std.testing.io,
        "imports/main.js",
        memory_file_opener(&memory_files),
        .{
            .parallel = 2,
            .runtime = test_runtime(),
            .stage_clock = &clock,
        },
        counting_output(&output_count),
        &error_report,
    );
    try expectEqual(1, output_count);
    const Stage = stage_clock_module.Stage;
    try expect(clock.stage_nanoseconds[@intFromEnum(Stage.load)] >= std.time.ns_per_s);
    try expectEqual(@as(u64, 0), clock.stage_nanoseconds[@intFromEnum(Stage.free)]);
    try expectEqual(@as(u64, 0), clock.stage_nanoseconds[@intFromEnum(Stage.write)]);
}

//
// Checks compile opens each module once, through paths relative to the module that imports it,
// for every worker count.
//
test "compile loads a program from imported modules" {
    var runtime_holder: TestRuntime = undefined;
    try open_test_runtime(&runtime_holder);
    defer close_test_runtime(&runtime_holder);
    const parallel_counts = [_]u32{ 1, 2, 10, compiler.parallel_max };
    for (parallel_counts) |parallel| {
        const count = try expect_compile_loads(
            std.testing.io,
            "imports/main.js",
            &imports_files,
            parallel,
        );
        try expectEqual(3, count);
    }
}

//
// Checks compile still writes the executable, with every worker count, when it leaves the modules'
// memory to the caller with frees_modules off, as main.zig does. It leaves the memory in `kept`,
// which the test frees, so the debug allocator still finds every block freed.
//
test "compile writes the executable when it keeps the modules' memory" {
    var runtime_holder: TestRuntime = undefined;
    try open_test_runtime(&runtime_holder);
    defer close_test_runtime(&runtime_holder);
    const parallel_counts = [_]u32{ 1, 2, compiler.parallel_max };
    for (parallel_counts) |parallel| {
        var kept: compiler.KeptModules = .{ .allocator = std.testing.allocator };
        defer compiler.free_kept_modules(&kept);
        var open_count: std.atomic.Value(u32) = .init(0);
        const memory_files: MemoryFiles = .{
            .files = &imports_files,
            .open_count = &open_count,
        };
        var error_report: compiler.ErrorReport = undefined;
        var output_count: u32 = 0;
        try compiler.compile(
            std.testing.allocator,
            std.testing.io,
            "imports/main.js",
            memory_file_opener(&memory_files),
            .{
                .parallel = parallel,
                .runtime = test_runtime(),
                .frees_modules = false,
                .kept = &kept,
            },
            counting_output(&output_count),
            &error_report,
        );
        try expectEqual(1, output_count);
        try expectEqual(3, open_count.load(.monotonic));
        // Every worker that ran, and the calling thread, left its memory in `kept`.
        try expect(kept.workers.items.len >= 1);
        try expect(kept.main_allocator != null);
        try expectEqual(3, kept.load_state.files.items.len);
    }
}

//
// Checks compile loads a JSON file as a module whose default export is its value.
//
test "compile loads a JSON module" {
    var runtime_holder: TestRuntime = undefined;
    try open_test_runtime(&runtime_holder);
    defer close_test_runtime(&runtime_holder);
    const json_files = [_]MemoryFile{
        .{
            .path = "json/main.js",
            .source =
            \\import data from "./data.json" with { type: "json" }
            \\console.log(data.name)
            ,
        },
        .{
            .path = "json/data.json",
            .source =
            \\{ "name": "jsn", "list": [1, 2.5, true, null] }
            ,
        },
    };
    const count = try expect_compile_loads(std.testing.io, "json/main.js", &json_files, 1);
    try expectEqual(2, count);
}

//
// Checks json_text_error finds where text stops being JSON, as JSON.parse reads it, even text
// that is a JavaScript expression.
//
test "json_text_error accepts JSON and places the first error in other text" {
    const gpa = std.testing.allocator;
    try std.testing.expectEqual(null, try compiler.json_text_error(gpa, " { \"a\": [1, 2.5, true, null] }\n"));
    try std.testing.expectEqual(null, try compiler.json_text_error(gpa, "\xef\xbb\xbf\"text\""));
    const unquoted = (try compiler.json_text_error(gpa, "{\n  notJson: 0\n}\n")).?;
    try expectEqual(2, unquoted.line);
    try expectEqual(3, unquoted.column);
    try std.testing.expect(try compiler.json_text_error(gpa, "[1,]") != null);
    try std.testing.expect(try compiler.json_text_error(gpa, "1 2") != null);
    try std.testing.expect(try compiler.json_text_error(gpa, "") != null);
}

//
// Checks json_module_bracket_proto_keys brackets each object key whose value is "__proto__",
// escaped or not, and leaves alone a "__proto__" value, an array element and other keys, and that
// it hands back the source itself when no key needs it.
//
test "json_module_bracket_proto_keys makes each __proto__ key a computed key" {
    const gpa = std.testing.allocator;
    const plain = "(" ++ "{\"a\": \"__proto__\", \"b\": [\"__proto__\", {}]}" ++ ")";
    const unchanged = try compiler.json_module_bracket_proto_keys(gpa, plain, 1, plain.len - 1);
    try std.testing.expectEqual(plain.ptr, unchanged.ptr);
    const nested = "(" ++ "{\"__proto__\": {\"x\": [1, {\"\\u005f_proto__\" : null}]}, \"y\": 2}" ++ ")";
    const bracketed = try compiler.json_module_bracket_proto_keys(gpa, nested, 1, nested.len - 1);
    defer gpa.free(bracketed);
    try std.testing.expectEqualStrings("({[\"__proto__\"]: {\"x\": [1, {[\"\\u005f_proto__\"] : null}]}, \"y\": 2})", bracketed);
    const with_mark = "(" ++ "\xef\xbb\xbf{\"__proto__\":1}" ++ ")";
    const marked = try compiler.json_module_bracket_proto_keys(gpa, with_mark, 1, with_mark.len - 1);
    defer gpa.free(marked);
    try std.testing.expectEqualStrings("(\xef\xbb\xbf{[\"__proto__\"]:1})", marked);
    const broken = "(" ++ "{\"a\" 1}" ++ ")";
    try std.testing.expectEqual(broken.ptr, (try compiler.json_module_bracket_proto_keys(gpa, broken, 1, broken.len - 1)).ptr);
}

//
// Checks compile opens each module of an import cycle once, including a module that imports the
// entry module, and normalizes the entry path.
//
test "compile loads each module of an import cycle once" {
    var runtime_holder: TestRuntime = undefined;
    try open_test_runtime(&runtime_holder);
    defer close_test_runtime(&runtime_holder);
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
    try expectEqual(2, try expect_compile_loads(std.testing.io, "./main.js", &files, 10));
}

//
// Checks compile loads two files at once: the entry module imports a.js and b.js, and the first
// read of a.js waits until b.js has been opened, so the compile loads a.js only when a second
// worker opens b.js while the first is still reading a.js.
//
test "compile loads files in parallel" {
    var runtime_holder: TestRuntime = undefined;
    try open_test_runtime(&runtime_holder);
    defer close_test_runtime(&runtime_holder);
    // Compile starts no more workers than the machine has CPUs, so a machine that lets the
    // tests run on one CPU cannot load two files at once.
    if (compiler.__compile_worker_limit(2) < 2) {
        return error.SkipZigTest;
    }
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
    try expectEqual(3, try expect_compile_loads(std.testing.io, "main.js", &files, 2));
}

//
// Checks compile with one worker loads one file at a time: a.js waits for b.js to be opened, which
// only the same worker could do after it, so the read of a.js fails once its wait runs out.
//
test "compile with one worker loads one file at a time" {
    var runtime_holder: TestRuntime = undefined;
    try open_test_runtime(&runtime_holder);
    defer close_test_runtime(&runtime_holder);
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
// Checks compile carries on with the one worker it runs itself when the system can start no task.
//
test "compile runs with fewer workers when the system cannot start them" {
    var runtime_holder: TestRuntime = undefined;
    try open_test_runtime(&runtime_holder);
    defer close_test_runtime(&runtime_holder);
    var threaded: std.Io.Threaded = .init(std.testing.allocator, .{
        .concurrent_limit = .nothing,
    });
    defer threaded.deinit();
    const count = try expect_compile_loads(threaded.io(), "imports/main.js", &imports_files, 10);
    try expectEqual(3, count);
}

//
// Checks the worker count compile starts is the count asked for, cut to the CPU count, and
// that an unreported CPU count of 0 leaves the count asked for as it is.
//
test "compile worker count is cut to the CPU count" {
    try expectEqual(@as(u32, 10), compiler.__compile_worker_count(10, 0));
    try expectEqual(@as(u32, 10), compiler.__compile_worker_count(10, 10));
    try expectEqual(@as(u32, 10), compiler.__compile_worker_count(10, 16));
    try expectEqual(@as(u32, 4), compiler.__compile_worker_count(10, 4));
    try expectEqual(@as(u32, 1), compiler.__compile_worker_count(10, 1));
    try expectEqual(@as(u32, 1), compiler.__compile_worker_count(1, 4));
    const limit = compiler.__compile_worker_limit(10);
    try expect(limit >= 1);
    try expect(limit <= 10);
}

//
// Checks compile reports a tokenizer error in the entry module at its path, line and column.
//
test "compile reports a tokenizer error" {
    var runtime_holder: TestRuntime = undefined;
    try open_test_runtime(&runtime_holder);
    defer close_test_runtime(&runtime_holder);
    const files = [_]MemoryFile{
        .{
            .path = "main.js",
            .source = "function main() {}\nmain(@)\n",
        },
    };
    try expect_compile_error("main.js", &files, 1, long_wait, error.InvalidSyntax, .{
        .module_path = "main.js",
        .line = 2,
        .column = 6,
        .message = "This character starts no token of the language.",
    });
}

//
// Checks compile reports source nested too deeply for a worker's stack as an error in the
// source, whichever of the parser, the scope analysis and the lowering meets it, and goes on with
// the next compile. Each case repeats `open` and `close` around a middle.
//
test "compile reports code nested too deeply" {
    var runtime_holder: TestRuntime = undefined;
    try open_test_runtime(&runtime_holder);
    defer close_test_runtime(&runtime_holder);
    const gpa = std.testing.allocator;
    const cases = [_]struct { path: []const u8, open: []const u8, middle: []const u8, close: []const u8 }{
        .{ .path = "main.js", .open = "(", .middle = "1", .close = ")" },
        .{ .path = "main.js", .open = "[", .middle = "", .close = "]" },
        .{ .path = "main.js", .open = "{", .middle = "", .close = "}" },
        .{ .path = "main.js", .open = "a => ", .middle = "1", .close = "" },
        .{ .path = "main.js", .open = "if (1) { ", .middle = "", .close = "}" },
        .{ .path = "main.js", .open = "!", .middle = "1", .close = "" },
        .{ .path = "main.js", .open = "", .middle = "o", .close = ".o" },
        .{ .path = "main.ts", .open = "(", .middle = "1", .close = ")" },
        .{ .path = "main.ts", .open = "", .middle = "o", .close = ".o" },
        .{ .path = "main.ts", .open = "type A = ", .middle = "1;", .close = "" },
    };
    for (cases) |case| {
        var source: std.ArrayList(u8) = .empty;
        defer source.deinit(gpa);
        // The last case nests in a type, after one start of the alias.
        const is_type = std.mem.startsWith(u8, case.open, "type");
        if (is_type) try source.appendSlice(gpa, case.open);
        for (0..nested_levels) |_| try source.appendSlice(gpa, if (is_type) "(" else case.open);
        try source.appendSlice(gpa, if (is_type) "1" else case.middle);
        for (0..nested_levels) |_| try source.appendSlice(gpa, if (is_type) ")" else case.close);
        const files = [_]MemoryFile{.{ .path = case.path, .source = source.items }};
        var error_report: compiler.ErrorReport = undefined;
        try expectError(error.InvalidSyntax, compile_one_file(&files, &error_report));
        defer compiler.free_error_report(gpa, &error_report);
        try expectEqualStrings(case.path, error_report.module_path);
        try expectEqualStrings("The code is nested too deeply here.", error_report.message);
        try expectEqual(1, error_report.location.line);
    }
    const files = [_]MemoryFile{.{ .path = "main.js", .source = "((1));" }};
    var error_report: compiler.ErrorReport = undefined;
    try compile_one_file(&files, &error_report);
}

//
// Deeper than any case of the test above can go on a worker's stack.
//
const nested_levels = 100_000;

//
// Checks compile takes a chain of operators far longer than a worker's stack could be deep, as
// node does.
//
test "compile takes long chains of operators" {
    var runtime_holder: TestRuntime = undefined;
    try open_test_runtime(&runtime_holder);
    defer close_test_runtime(&runtime_holder);
    const gpa = std.testing.allocator;
    const cases = [_]struct { path: []const u8, start: []const u8, link: []const u8, end: []const u8 }{
        .{ .path = "main.js", .start = "let a = 1; ", .link = "a + ", .end = "1;" },
        .{ .path = "main.js", .start = "let a = 1; ", .link = "a || ", .end = "1;" },
        .{ .path = "main.js", .start = "let a = 1; if (", .link = "a && ", .end = "1) a;" },
        .{ .path = "main.js", .start = "let a = 1; if (", .link = "a || ", .end = "1) a;" },
        .{ .path = "main.js", .start = "let a = 1; ", .link = "a ? 1 : ", .end = "2;" },
        .{ .path = "main.js", .start = "let a = {}; a[", .link = "'b' + ", .end = "1];" },
        .{ .path = "main.ts", .start = "let a = 1; ", .link = "a ? 1 : ", .end = "2;" },
        .{ .path = "main.ts", .start = "enum E { A = ", .link = "'b' + ", .end = "'c' }" },
    };
    for (cases) |case| {
        var source: std.ArrayList(u8) = .empty;
        defer source.deinit(gpa);
        try source.appendSlice(gpa, case.start);
        for (0..20_000) |_| try source.appendSlice(gpa, case.link);
        try source.appendSlice(gpa, case.end);
        const files = [_]MemoryFile{.{ .path = case.path, .source = source.items }};
        var error_report: compiler.ErrorReport = undefined;
        try compile_one_file(&files, &error_report);
    }
}

//
// Compiles the program whose one file is `files[0]` with one worker.
//
fn compile_one_file(files: []const MemoryFile, error_report: *compiler.ErrorReport) !void {
    var open_count: std.atomic.Value(u32) = .init(0);
    const memory_files: MemoryFiles = .{ .files = files, .open_count = &open_count };
    var output_count: u32 = 0;
    try compiler.compile(
        std.testing.allocator,
        std.testing.io,
        files[0].path,
        memory_file_opener(&memory_files),
        .{ .parallel = 1, .runtime = test_runtime() },
        counting_output(&output_count),
        error_report,
    );
    try expectEqual(1, output_count);
}

//
// Checks compile reports a parser error in an imported module at that module's path, line and
// column.
//
test "compile reports a parser error in an imported module" {
    var runtime_holder: TestRuntime = undefined;
    try open_test_runtime(&runtime_holder);
    defer close_test_runtime(&runtime_holder);
    const files = [_]MemoryFile{
        .{
            .path = "dir/main.js",
            .source = import_b_source,
        },
        .{
            .path = "dir/b.js",
            .source = "export function b() {\n  console.log(\"b\")\n}\nb(\n",
        },
    };
    try expect_compile_error("dir/main.js", &files, 3, long_wait, error.InvalidSyntax, .{
        .module_path = "dir/b.js",
        .line = 5,
        .column = 1,
        .message = "Expected an expression here.",
    });
}

//
// Checks compile reports an imported module with no file at the module path in the import.
//
test "compile reports a missing imported file" {
    var runtime_holder: TestRuntime = undefined;
    try open_test_runtime(&runtime_holder);
    defer close_test_runtime(&runtime_holder);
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
    var runtime_holder: TestRuntime = undefined;
    try open_test_runtime(&runtime_holder);
    defer close_test_runtime(&runtime_holder);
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
    var runtime_holder: TestRuntime = undefined;
    try open_test_runtime(&runtime_holder);
    defer close_test_runtime(&runtime_holder);
    // b.js finishes first only when a second worker loads it, and compile starts no more
    // workers than the machine has CPUs.
    if (compiler.__compile_worker_limit(3) < 2) {
        return error.SkipZigTest;
    }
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
    var runtime_holder: TestRuntime = undefined;
    try open_test_runtime(&runtime_holder);
    defer close_test_runtime(&runtime_holder);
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
    var runtime_holder: TestRuntime = undefined;
    try open_test_runtime(&runtime_holder);
    defer close_test_runtime(&runtime_holder);
    const gpa = std.testing.allocator;
    var open_count: std.atomic.Value(u32) = .init(0);
    var error_report: compiler.ErrorReport = undefined;
    var output_count: u32 = 0;

    const missing: MemoryFiles = .{
        .files = &.{},
        .open_count = &open_count,
    };
    try expectError(error.EntryFileNotFound, compiler.compile(
        gpa,
        std.testing.io,
        "main.js",
        memory_file_opener(&missing),
        .{
            .runtime = test_runtime(),
        },
        counting_output(&output_count),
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
        .{
            .runtime = test_runtime(),
        },
        counting_output(&output_count),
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
        .{
            .runtime = test_runtime(),
        },
        counting_output(&output_count),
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
    var open_count: std.atomic.Value(u32) = .init(0);
    const memory_files: MemoryFiles = .{
        .files = &imports_files,
        .open_count = &open_count,
    };
    var error_report: compiler.ErrorReport = undefined;
    var output_count: u32 = 0;
    _ = compiler.compile(
        gpa,
        std.testing.io,
        "imports/main.js",
        memory_file_opener(&memory_files),
        .{
            .parallel = 1,
            .runtime = test_runtime(),
        },
        counting_output(&output_count),
        &error_report,
    ) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidProgram => {
            compiler.free_error_report(gpa, &error_report);
            return;
        },
        else => unreachable,
    };
}

//
// Checks compile leaks no memory when any allocation in any stage fails.
//
test "compile frees everything when an allocation fails" {
    var runtime_holder: TestRuntime = undefined;
    try open_test_runtime(&runtime_holder);
    defer close_test_runtime(&runtime_holder);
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
    var output_count: u32 = 0;
    _ = compiler.compile(
        gpa,
        std.testing.io,
        "main.js",
        memory_file_opener(&memory_files),
        .{
            .parallel = 1,
            .runtime = test_runtime(),
        },
        counting_output(&output_count),
        &error_report,
    ) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidSyntax, error.InvalidProgram => {
            compiler.free_error_report(gpa, &error_report);
            return;
        },
        error.EntryFileNotFound, error.EntryFileUnreadable, error.OutputFailed => unreachable,
    };
}

//
// Checks compile leaks no memory when an allocation fails on the way to an error report: an
// imported file that does not exist and a syntax error.
//
test "compile frees everything when an allocation fails while reporting an error" {
    var runtime_holder: TestRuntime = undefined;
    try open_test_runtime(&runtime_holder);
    defer close_test_runtime(&runtime_holder);
    const gpa = std.testing.allocator;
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
// What a test loads with __compile_load_files on the calling thread alone: the queue of files and
// the LoadResults that hold their modules.
//
const TestLoad = struct {
    //
    // The queue of files.
    //
    load_state: LoadState,

    //
    // The LoadResults, allocated with the test's allocator.
    //
    own_results: std.ArrayList(*compiler.LoadResult),

    //
    // Nothing loaded.
    //
    const empty: TestLoad = .{
        .load_state = .empty,
        .own_results = .empty,
    };
};

//
// Frees everything in `test_load`.
//
fn free_test_load(gpa: Allocator, test_load: *TestLoad) void {
    compiler.__compile_free_load_state(gpa, &test_load.load_state);
    compiler.__compile_free_load_results(gpa, &test_load.own_results);
}

//
// Loads the program at `entry_path` in `files` into `test_load` with no workers, so the calling
// thread loads each file itself with `gpa`.
//
fn load_files(
    gpa: Allocator,
    test_load: *TestLoad,
    entry_path: []const u8,
    files: []const MemoryFile,
) Allocator.Error!void {
    return load_files_by_rules(gpa, test_load, entry_path, files, .plain);
}

//
// Loads the program at `entry_path` in `files` into `test_load` as load_files does, with node's
// rules for the format of each file.
//
fn load_node_files(
    gpa: Allocator,
    test_load: *TestLoad,
    entry_path: []const u8,
    files: []const MemoryFile,
) Allocator.Error!void {
    return load_files_by_rules(gpa, test_load, entry_path, files, .node);
}

//
// Loads the program at `entry_path` in `files` into `test_load` under `module_rules`.
//
fn load_files_by_rules(
    gpa: Allocator,
    test_load: *TestLoad,
    entry_path: []const u8,
    files: []const MemoryFile,
    module_rules: compiler.ModuleRules,
) Allocator.Error!void {
    var open_count: std.atomic.Value(u32) = .init(0);
    const memory_files: MemoryFiles = .{
        .files = files,
        .open_count = &open_count,
        .timeout_milliseconds = short_wait,
    };
    var worker_settings = memory_worker_settings(&memory_files);
    worker_settings.module_rules = module_rules;
    var job_buffer: [1]compiler.LoadJob = undefined;
    var report_buffer: [1]compiler.LoadReport = undefined;
    var channels: compiler.LoadChannels = .{
        .jobs = .init(&job_buffer),
        .reports = .init(&report_buffer),
    };
    try compiler.__compile_load_files(
        gpa,
        std.testing.io,
        &test_load.load_state,
        &channels,
        0,
        &test_load.own_results,
        entry_path,
        &worker_settings,
    );
}

//
// Checks __compile_free_load_state frees every kind of file: parsed, broken, missing and never
// loaded.
//
test "__compile_free_load_state frees every file" {
    var runtime_holder: TestRuntime = undefined;
    try open_test_runtime(&runtime_holder);
    defer close_test_runtime(&runtime_holder);
    const gpa = std.testing.allocator;
    var test_load: TestLoad = .empty;
    defer compiler.__compile_free_load_results(gpa, &test_load.own_results);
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
    try load_files(gpa, &test_load, "main.js", &files);
    try expectEqual(3, test_load.load_state.files.items.len);
    _ = try compiler.__compile_queue_file(gpa, &test_load.load_state, "never.js");
    compiler.__compile_free_load_state(gpa, &test_load.load_state);

    var empty_state: LoadState = .empty;
    compiler.__compile_free_load_state(gpa, &empty_state);
}

//
// Returns a job to load the file at `path` as file 0.
//
fn job_for(path: []const u8) compiler.LoadJob {
    return .{
        .file_index = 0,
        .path = path,
    };
}

//
// Checks __compile_free_load_results frees every kind of LoadResult: parsed, broken with imports
// and missing, and an empty list.
//
test "__compile_free_load_results frees every result" {
    var runtime_holder: TestRuntime = undefined;
    try open_test_runtime(&runtime_holder);
    defer close_test_runtime(&runtime_holder);
    const gpa = std.testing.allocator;
    var load_results: std.ArrayList(*compiler.LoadResult) = .empty;
    const files = [_]MemoryFile{
        .{
            .path = "bad.js",
            .source = "import { c } from \"./c.js\";\n@",
        },
    };
    var open_count: std.atomic.Value(u32) = .init(0);
    const memory_files: MemoryFiles = .{
        .files = &files,
        .open_count = &open_count,
    };
    const worker_settings = memory_worker_settings(&memory_files);
    var buffer: [8]u8 = undefined;
    const jobs = [_]compiler.LoadJob{
        job_for("bad.js"),
        job_for("missing.js"),
    };
    for (jobs) |load_job| {
        _ = compiler.__compile_load_job(gpa, &load_results, load_job, &worker_settings, &buffer);
    }
    const imports_settings = memory_worker_settings(&.{
        .files = &imports_files,
        .open_count = &open_count,
    });
    const main_job = job_for("imports/main.js");
    _ = compiler.__compile_load_job(gpa, &load_results, main_job, &imports_settings, &buffer);
    try expectEqual(3, load_results.items.len);
    try expectEqual(.invalid_syntax, load_results.items[0].outcome);
    try expectEqual(.not_found, load_results.items[1].outcome);
    try expectEqual(.compiled, load_results.items[2].outcome);
    compiler.__compile_free_load_results(gpa, &load_results);

    var empty_results: std.ArrayList(*compiler.LoadResult) = .empty;
    compiler.__compile_free_load_results(gpa, &empty_results);
}

//
// Channels with room for `count` messages each, in buffers the test owns.
//
const TestChannels = struct {
    job_buffer: [4]compiler.LoadJob,
    report_buffer: [4]compiler.LoadReport,
    channels: compiler.LoadChannels,
};

//
// Makes the channels of `test_channels` with room for `count` messages each, at most 4.
//
fn init_test_channels(test_channels: *TestChannels, count: u32) void {
    test_channels.channels = .{
        .jobs = .init(test_channels.job_buffer[0..count]),
        .reports = .init(test_channels.report_buffer[0..count]),
    };
}

//
// Checks __compile_start_workers starts as many workers as asked, which load the jobs they are
// given, and starts none when the system can start no task.
//
test "__compile_start_workers starts the workers" {
    var runtime_holder: TestRuntime = undefined;
    try open_test_runtime(&runtime_holder);
    defer close_test_runtime(&runtime_holder);
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var open_count: std.atomic.Value(u32) = .init(0);
    const memory_files: MemoryFiles = .{
        .files = &imports_files,
        .open_count = &open_count,
    };
    const worker_settings = memory_worker_settings(&memory_files);

    var test_channels: TestChannels = undefined;
    init_test_channels(&test_channels, 3);
    var group: std.Io.Group = .init;
    const count = compiler.__compile_start_workers(
        io,
        &group,
        &test_channels.channels,
        &worker_settings,
        3,
    );
    try expectEqual(3, count);
    try test_channels.channels.jobs.putOne(io, job_for("imports/greetings.js"));
    const load_report = try test_channels.channels.reports.getOne(io);
    try expectEqual(.compiled, load_report.result.?.outcome);
    compiler.__compile_stop_workers(io, &group, &test_channels.channels);

    var threaded: std.Io.Threaded = .init(gpa, .{
        .concurrent_limit = .nothing,
    });
    defer threaded.deinit();
    var limited_channels: TestChannels = undefined;
    init_test_channels(&limited_channels, 3);
    var limited_group: std.Io.Group = .init;
    const limited_count = compiler.__compile_start_workers(
        threaded.io(),
        &limited_group,
        &limited_channels.channels,
        &worker_settings,
        3,
    );
    try expectEqual(0, limited_count);
    compiler.__compile_stop_workers(threaded.io(), &limited_group, &limited_channels.channels);
}

//
// Checks __compile_stop_workers closes the queue of jobs and waits for each worker to stop, even
// one that never got a job.
//
test "__compile_stop_workers stops every worker" {
    var runtime_holder: TestRuntime = undefined;
    try open_test_runtime(&runtime_holder);
    defer close_test_runtime(&runtime_holder);
    const io = std.testing.io;
    var open_count: std.atomic.Value(u32) = .init(0);
    const memory_files: MemoryFiles = .{
        .files = &imports_files,
        .open_count = &open_count,
    };
    var test_channels: TestChannels = undefined;
    init_test_channels(&test_channels, 2);
    var group: std.Io.Group = .init;
    const count = compiler.__compile_start_workers(
        io,
        &group,
        &test_channels.channels,
        &memory_worker_settings(&memory_files),
        2,
    );
    try expectEqual(2, count);
    compiler.__compile_stop_workers(io, &group, &test_channels.channels);
    try expectError(error.Closed, test_channels.channels.jobs.putOne(io, job_for("a.js")));
    try expectEqual(0, open_count.load(.monotonic));
}

//
// Runs __compile_load_worker, so a test can run it as a task.
//
fn worker_task(
    channels: *compiler.LoadChannels,
    worker_settings: *const compiler.WorkerSettings,
) void {
    compiler.__compile_load_worker(std.testing.io, channels, worker_settings);
}

//
// Checks __compile_load_worker loads each job it takes with its own allocator and reports it,
// until the queue of jobs is closed.
//
test "__compile_load_worker loads jobs until the queue closes" {
    var runtime_holder: TestRuntime = undefined;
    try open_test_runtime(&runtime_holder);
    defer close_test_runtime(&runtime_holder);
    const io = std.testing.io;
    var open_count: std.atomic.Value(u32) = .init(0);
    const memory_files: MemoryFiles = .{
        .files = &imports_files,
        .open_count = &open_count,
    };
    var test_channels: TestChannels = undefined;
    init_test_channels(&test_channels, 2);
    const channels = &test_channels.channels;
    const worker_settings = memory_worker_settings(&memory_files);
    var worker_future = try io.concurrent(worker_task, .{
        channels,
        &worker_settings,
    });

    try channels.jobs.putOne(io, job_for("imports/main.js"));
    const main_report = try channels.reports.getOne(io);
    try expectEqual(.compiled, main_report.result.?.outcome);
    try expectEqual(2, main_report.result.?.imports.items.len);
    try channels.jobs.putOne(io, job_for("imports/missing.js"));
    const missing_report = try channels.reports.getOne(io);
    try expectEqual(.not_found, missing_report.result.?.outcome);

    channels.jobs.close(io);
    worker_future.await(io);
    try expectEqual(2, open_count.load(.monotonic));
}

//
// Checks __compile_load_next_job takes one job, loads it and puts its report, and returns false
// once the queue of jobs is closed and empty.
//
test "__compile_load_next_job loads one job" {
    var runtime_holder: TestRuntime = undefined;
    try open_test_runtime(&runtime_holder);
    defer close_test_runtime(&runtime_holder);
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var load_results: std.ArrayList(*compiler.LoadResult) = .empty;
    defer compiler.__compile_free_load_results(gpa, &load_results);
    var open_count: std.atomic.Value(u32) = .init(0);
    const memory_files: MemoryFiles = .{
        .files = &imports_files,
        .open_count = &open_count,
    };
    const worker_settings = memory_worker_settings(&memory_files);
    var test_channels: TestChannels = undefined;
    init_test_channels(&test_channels, 1);
    const channels = &test_channels.channels;
    var buffer: [8]u8 = undefined;

    var load_job = job_for("imports/greetings.js");
    load_job.file_index = 7;
    try channels.jobs.putOne(io, load_job);
    try expect(compiler.__compile_load_next_job(
        gpa,
        io,
        channels,
        &load_results,
        &worker_settings,
        &buffer,
    ));
    const load_report = try channels.reports.getOne(io);
    try expectEqual(7, load_report.file_index);
    try expectEqual(load_results.items[0], load_report.result.?);
    try expectEqual(.compiled, load_report.result.?.outcome);

    channels.jobs.close(io);
    try expect(!compiler.__compile_load_next_job(
        gpa,
        io,
        channels,
        &load_results,
        &worker_settings,
        &buffer,
    ));
    try expectEqual(1, load_results.items.len);
}

//
// Checks __compile_load_job keeps the LoadResult it makes in the list and reports it with the
// job's file index.
//
test "__compile_load_job reports the file it loaded" {
    var runtime_holder: TestRuntime = undefined;
    try open_test_runtime(&runtime_holder);
    defer close_test_runtime(&runtime_holder);
    const gpa = std.testing.allocator;
    var load_results: std.ArrayList(*compiler.LoadResult) = .empty;
    defer compiler.__compile_free_load_results(gpa, &load_results);
    var open_count: std.atomic.Value(u32) = .init(0);
    const memory_files: MemoryFiles = .{
        .files = &imports_files,
        .open_count = &open_count,
    };
    var buffer: [8]u8 = undefined;
    var load_job = job_for("imports/parting/farewells.js");
    load_job.file_index = 2;
    const load_report = compiler.__compile_load_job(
        gpa,
        &load_results,
        load_job,
        &memory_worker_settings(&memory_files),
        &buffer,
    );
    try expectEqual(2, load_report.file_index);
    try expectEqual(1, load_results.items.len);
    try expectEqual(load_results.items[0], load_report.result.?);
    try expectEqual(.compiled, load_report.result.?.outcome);
    try expectEqualStrings("imports/greetings.js", load_report.result.?.imports.items[0].path);
}

//
// Calls __compile_load_job on a file with imports with the allocator checkAllAllocationFailures
// gives, returning OutOfMemory when the report has no result.
//
fn load_job_example(gpa: Allocator) !void {
    var load_results: std.ArrayList(*compiler.LoadResult) = .empty;
    defer compiler.__compile_free_load_results(gpa, &load_results);
    var open_count: std.atomic.Value(u32) = .init(0);
    const memory_files: MemoryFiles = .{
        .files = &imports_files,
        .open_count = &open_count,
    };
    var buffer: [8]u8 = undefined;
    const load_report = compiler.__compile_load_job(
        gpa,
        &load_results,
        job_for("imports/main.js"),
        &memory_worker_settings(&memory_files),
        &buffer,
    );
    if (load_report.result == null) {
        return error.OutOfMemory;
    }
}

//
// Checks __compile_load_job reports running out of memory, wherever it happens, and leaks
// nothing.
//
test "__compile_load_job reports an allocation that fails" {
    var runtime_holder: TestRuntime = undefined;
    try open_test_runtime(&runtime_holder);
    defer close_test_runtime(&runtime_holder);
    try std.testing.checkAllAllocationFailures(std.testing.allocator, load_job_example, .{});
}

//
// Loads the file at `path` from `files` into `load_result` with __compile_load_file.
//
fn load_one_file(
    gpa: Allocator,
    load_result: *compiler.LoadResult,
    path: []const u8,
    files: []const MemoryFile,
) Allocator.Error!void {
    load_result.* = .{
        .outcome = .waiting,
        .diagnostic = undefined,
        .imports = .empty,
        .module_code = undefined,
        .message = &.{},
    };
    var open_count: std.atomic.Value(u32) = .init(0);
    const memory_files: MemoryFiles = .{
        .files = files,
        .open_count = &open_count,
    };
    var buffer: [8]u8 = undefined;
    try compiler.__compile_load_file(
        gpa,
        load_result,
        job_for(path),
        &memory_worker_settings(&memory_files),
        &buffer,
    );
}

//
// Frees what load_one_file loaded into `load_result`.
//
fn free_one_file(gpa: Allocator, load_result: *compiler.LoadResult) void {
    compiler.__compile_free_load_result(gpa, load_result);
}

//
// Checks __compile_load_file parses a file and records each import with its resolved path.
//
test "__compile_load_file parses a file and records its imports" {
    var runtime_holder: TestRuntime = undefined;
    try open_test_runtime(&runtime_holder);
    defer close_test_runtime(&runtime_holder);
    const gpa = std.testing.allocator;
    var load_result: compiler.LoadResult = undefined;
    try load_one_file(gpa, &load_result, "imports/main.js", &imports_files);
    defer free_one_file(gpa, &load_result);
    try expectEqual(.compiled, load_result.outcome);
    try expectEqual(2, load_result.imports.items.len);
    try expectEqualStrings("imports/greetings.js", load_result.imports.items[0].path);
    try expectEqualStrings("imports/parting/farewells.js", load_result.imports.items[1].path);
    try expectEqual(2, load_result.imports.items[1].location.line);
}

//
// Checks __compile_load_file records each outcome a file can have: missing, unreadable when it
// cannot be opened or a read fails, and invalid syntax with the Diagnostic, keeping the imports
// it read before the error.
//
test "__compile_load_file records why a file did not load" {
    var runtime_holder: TestRuntime = undefined;
    try open_test_runtime(&runtime_holder);
    defer close_test_runtime(&runtime_holder);
    const gpa = std.testing.allocator;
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
            .source = "import { c } from \"./c.js\";\n@",
        },
    };

    var missing: compiler.LoadResult = undefined;
    try load_one_file(gpa, &missing, "missing.js", &files);
    defer free_one_file(gpa, &missing);
    try expectEqual(.not_found, missing.outcome);

    var closed: compiler.LoadResult = undefined;
    try load_one_file(gpa, &closed, "closed.js", &files);
    defer free_one_file(gpa, &closed);
    try expectEqual(.unreadable, closed.outcome);

    var broken: compiler.LoadResult = undefined;
    try load_one_file(gpa, &broken, "broken.js", &files);
    defer free_one_file(gpa, &broken);
    try expectEqual(.unreadable, broken.outcome);

    var bad: compiler.LoadResult = undefined;
    try load_one_file(gpa, &bad, "bad.js", &files);
    defer free_one_file(gpa, &bad);
    try expectEqual(.invalid_syntax, bad.outcome);
    try expectEqual(2, bad.diagnostic.location.line);
    try expectEqual(1, bad.diagnostic.location.column);
    try expectEqual(1, bad.imports.items.len);
    try expectEqualStrings("c.js", bad.imports.items[0].path);
}

//
// TypeScript files and a JavaScript file with the same TypeScript source, for the tests of
// __compile_load_file_parse.
//
const typescript_files = [_]MemoryFile{
    .{
        .path = "typed.ts",
        .source = "export function greet(person: string): string {\n  return person\n}\n",
    },
    .{
        .path = "typed.mts",
        .source = "export function greet(person: string): string {\n  return person\n}\n",
    },
    .{
        .path = "typed.js",
        .source = "export function greet(person: string): string {\n  return person\n}\n",
    },
    .{
        .path = "bad.ts",
        .source = "export function f(a: ) {}\n",
    },
};

//
// Checks __compile_load_file_parse reads a file whose extension is TypeScript's with the
// TypeScript parser, which erases its types, and a JavaScript file with the JavaScript parser,
// which refuses them.
//
test "__compile_load_file_parse reads a TypeScript file with the TypeScript parser" {
    var runtime_holder: TestRuntime = undefined;
    try open_test_runtime(&runtime_holder);
    defer close_test_runtime(&runtime_holder);
    const gpa = std.testing.allocator;

    var typed: compiler.LoadResult = undefined;
    try load_one_file(gpa, &typed, "typed.ts", &typescript_files);
    defer free_one_file(gpa, &typed);
    try expectEqual(.compiled, typed.outcome);

    var typed_module: compiler.LoadResult = undefined;
    try load_one_file(gpa, &typed_module, "typed.mts", &typescript_files);
    defer free_one_file(gpa, &typed_module);
    try expectEqual(.compiled, typed_module.outcome);

    var javascript: compiler.LoadResult = undefined;
    try load_one_file(gpa, &javascript, "typed.js", &typescript_files);
    defer free_one_file(gpa, &javascript);
    try expectEqual(.invalid_syntax, javascript.outcome);
    try expectEqual(1, javascript.diagnostic.location.line);
    try expectEqual(29, javascript.diagnostic.location.column);
}

//
// Checks __compile_load_file_parse_typescript reports a syntax error in a TypeScript file with
// the TypeScript parser's message and location.
//
test "__compile_load_file_parse_typescript reports a TypeScript syntax error" {
    var runtime_holder: TestRuntime = undefined;
    try open_test_runtime(&runtime_holder);
    defer close_test_runtime(&runtime_holder);
    const gpa = std.testing.allocator;
    var bad: compiler.LoadResult = undefined;
    try load_one_file(gpa, &bad, "bad.ts", &typescript_files);
    defer free_one_file(gpa, &bad);
    try expectEqual(.invalid_syntax, bad.outcome);
    try expectEqual(1, bad.diagnostic.location.line);
    try expectEqual(22, bad.diagnostic.location.column);
    try expectEqualStrings("Expected a type here.", bad.diagnostic.message);
}

//
// Calls __compile_load_file on a TypeScript file with the allocator checkAllAllocationFailures
// gives.
//
fn load_typescript_file_example(gpa: Allocator) !void {
    var load_result: compiler.LoadResult = undefined;
    defer free_one_file(gpa, &load_result);
    try load_one_file(gpa, &load_result, "typed.ts", &typescript_files);
}

//
// Checks __compile_load_file_parse_typescript returns OutOfMemory when the TypeScript parser
// runs out, and leaks nothing.
//
test "__compile_load_file_parse_typescript returns an allocation that fails" {
    var runtime_holder: TestRuntime = undefined;
    try open_test_runtime(&runtime_holder);
    defer close_test_runtime(&runtime_holder);
    try std.testing.checkAllAllocationFailures(
        std.testing.allocator,
        load_typescript_file_example,
        .{},
    );
}

//
// Calls __compile_load_file on a file with imports with the allocator checkAllAllocationFailures
// gives.
//
fn load_file_example(gpa: Allocator) !void {
    var load_result: compiler.LoadResult = undefined;
    defer free_one_file(gpa, &load_result);
    try load_one_file(gpa, &load_result, "imports/main.js", &imports_files);
}

//
// Checks __compile_load_file returns OutOfMemory when the opener or the parser runs out, and
// leaks nothing.
//
test "__compile_load_file returns an allocation that fails" {
    var runtime_holder: TestRuntime = undefined;
    try open_test_runtime(&runtime_holder);
    defer close_test_runtime(&runtime_holder);
    try std.testing.checkAllAllocationFailures(std.testing.allocator, load_file_example, .{});
}

//
// Calls __compile_load_file_on_import for `module_path`, with `attributes`, from the file at
// `importer_path`,
// recording it in `load_result`.
//
fn on_import(
    gpa: Allocator,
    load_result: *compiler.LoadResult,
    importer_path: []const u8,
    module_path: []const u8,
    attributes: []const syntax_tree.RequestAttribute,
) !void {
    var open_count: std.atomic.Value(u32) = .init(0);
    const memory_files: MemoryFiles = .{ .files = &.{}, .open_count = &open_count };
    const settings = memory_worker_settings(&memory_files);
    var import_context: compiler.ImportContext = .{
        .importer_path = importer_path,
        .load_result = load_result,
        .worker_settings = &settings,
    };
    try compiler.__compile_load_file_on_import(&import_context, gpa, module_path, attributes, .{
        .line = 3,
        .column = 19,
    });
}

//
// Returns a LoadResult with no outcome and no imports yet.
//
fn empty_result() compiler.LoadResult {
    return .{
        .outcome = .waiting,
        .diagnostic = undefined,
        .imports = .empty,
        .module_code = undefined,
        .message = &.{},
    };
}

//
// Checks __compile_load_file_on_import resolves a module path against the importing file's
// directory, or the entry path's directory for a file with none, and records it.
//
test "__compile_load_file_on_import records the resolved path" {
    var runtime_holder: TestRuntime = undefined;
    try open_test_runtime(&runtime_holder);
    defer close_test_runtime(&runtime_holder);
    const gpa = std.testing.allocator;
    var load_result = empty_result();
    defer free_one_file(gpa, &load_result);

    try on_import(gpa, &load_result, "main.js", "./app/a.js", &.{});
    try on_import(gpa, &load_result, "app/lib/nested.js", "../a.js", &.{});
    try on_import(gpa, &load_result, "app/lib/nested.js", "./b.js", &.{});

    const imports = load_result.imports.items;
    try expectEqual(3, imports.len);
    try expectEqualStrings("app/a.js", imports[0].path);
    try expectEqualStrings("app/a.js", imports[1].path);
    try expectEqualStrings("app/lib/b.js", imports[2].path);
    try expectEqual(3, imports[2].location.line);
    try expectEqual(19, imports[2].location.column);
}

//
// Calls __compile_load_file_on_import with the allocator checkAllAllocationFailures gives.
//
fn on_import_example(gpa: Allocator) !void {
    var load_result = empty_result();
    defer free_one_file(gpa, &load_result);
    try on_import(gpa, &load_result, "main.js", "./a.js", &.{});
}

//
// Calls __compile_load_file_on_import for an import node refuses and for one of a TypeScript file
// under a type, with the allocator checkAllAllocationFailures gives.
//
fn attributed_import_example(gpa: Allocator) !void {
    var load_result = empty_result();
    defer free_one_file(gpa, &load_result);
    try on_import(gpa, &load_result, "main.js", "./data.json", &.{.{
        .key = "mode",
        .value = "fast",
    }});
    try on_import(gpa, &load_result, "main.js", "./a.ts", &.{.{
        .key = "type",
        .value = "json",
    }});
}

//
// Checks an import whose attributes node refuses is recorded with why, and brings in
// node:internal/errors for the error, and that a TypeScript file imported with a type has a key of
// its own.
//
test "__compile_load_file_on_import records refused attributes and import types" {
    var runtime_holder: TestRuntime = undefined;
    try open_test_runtime(&runtime_holder);
    defer close_test_runtime(&runtime_holder);
    const gpa = std.testing.allocator;
    var load_result = empty_result();
    defer free_one_file(gpa, &load_result);
    try on_import(gpa, &load_result, "main.js", "./data.json", &.{.{
        .key = "mode",
        .value = "fast",
    }});
    try on_import(gpa, &load_result, "main.js", "./a.ts", &.{.{
        .key = "type",
        .value = "json",
    }});
    const imports = load_result.imports.items;
    try expectEqual(@as(usize, 3), imports.len);
    try expectEqualStrings(compiler.attribute_unsupported_message, imports[0].refusal.?.message);
    try expectEqualStrings("\x04\x00\x00\x00mode\x04\x00\x00\x00fast", imports[0].refusal.?.attributes);
    try expectEqualStrings("node:internal/errors", imports[1].path);
    try expect(imports[1].is_dynamic);
    try expectEqualStrings("a.ts\x00\x00json", imports[2].path);
    try expect(imports[2].refusal == null);
    try expectEqualStrings("a.ts", compiler.__compile_key_path(imports[2].path));
    try std.testing.checkAllAllocationFailures(gpa, attributed_import_example, .{});
}

//
// Checks __compile_check_attributes takes and refuses import attributes as node's
// validateAttributes does for a JSON file, a JavaScript file, a TypeScript file and a built-in
// module.
//
test "__compile_check_attributes follows node's validateAttributes" {
    const gpa = std.testing.allocator;
    const json: syntax_tree.RequestAttribute = .{ .key = "type", .value = "json" };
    const css: syntax_tree.RequestAttribute = .{ .key = "type", .value = "css" };
    const mode: syntax_tree.RequestAttribute = .{ .key = "mode", .value = "fast" };
    const Case = struct {
        path: []const u8,
        attributes: []const syntax_tree.RequestAttribute,
        message: ?[]const u8,
        has_right_type: bool = false,
    };
    const cases = [_]Case{
        .{ .path = "data.json", .attributes = &.{json}, .message = null },
        .{ .path = "data.json", .attributes = &.{}, .message = compiler.attribute_missing_message },
        .{ .path = "data.json", .attributes = &.{css}, .message = compiler.attribute_type_unsupported_message },
        .{ .path = "data.json", .attributes = &.{ mode, json }, .message = compiler.attribute_unsupported_message, .has_right_type = true },
        .{ .path = "main.js", .attributes = &.{}, .message = null },
        .{ .path = "main.js", .attributes = &.{json}, .message = compiler.attribute_type_incompatible_message },
        .{ .path = "main.js", .attributes = &.{mode}, .message = compiler.attribute_unsupported_message, .has_right_type = true },
        .{ .path = "types.mts", .attributes = &.{css}, .message = null },
        .{ .path = "types.ts", .attributes = &.{ mode, css }, .message = compiler.attribute_unsupported_message, .has_right_type = true },
        .{ .path = "node:fs", .attributes = &.{json}, .message = compiler.attribute_type_incompatible_message },
    };
    for (cases) |case| {
        const refusal = try compiler.__compile_check_attributes(gpa, case.path, case.attributes) orelse {
            try expect(case.message == null);
            continue;
        };
        defer gpa.free(refusal.attributes);
        try expectEqualStrings(case.message.?, refusal.message);
        try expectEqual(case.has_right_type, refusal.has_right_type);
    }
}

//
// Checks __compile_load_file_on_import leaks nothing when an allocation fails.
//
test "__compile_load_file_on_import frees everything when an allocation fails" {
    var runtime_holder: TestRuntime = undefined;
    try open_test_runtime(&runtime_holder);
    defer close_test_runtime(&runtime_holder);
    try std.testing.checkAllAllocationFailures(std.testing.allocator, on_import_example, .{});
}

//
// Checks __compile_load_files loads every file the entry file reaches, in the order they joined
// the queue, with the outcome of each and the imports each read, whether the calling thread loads
// them itself or sends them to workers.
//
test "__compile_load_files loads every file into the queue" {
    var runtime_holder: TestRuntime = undefined;
    try open_test_runtime(&runtime_holder);
    defer close_test_runtime(&runtime_holder);
    const gpa = std.testing.allocator;
    var test_load: TestLoad = .empty;
    defer free_test_load(gpa, &test_load);
    try load_files(gpa, &test_load, "imports/./main.js", &imports_files);

    const files = test_load.load_state.files.items;
    try expectEqual(3, files.len);
    try expectEqualStrings("imports/main.js", files[0].path);
    try expectEqualStrings("imports/greetings.js", files[1].path);
    try expectEqualStrings("imports/parting/farewells.js", files[2].path);
    for (files) |file| {
        try expectEqual(.compiled, file.outcome);
    }
    try expectEqual(2, files[0].imports.items.len);
    try expectEqual(1, files[0].imports.items[0].file_index);
    try expectEqual(2, files[0].imports.items[1].file_index);
    try expectEqual(1, files[2].imports.items[0].file_index);
    try expectEqual(1, files[2].imports.items[0].location.line);
    try expectEqual(23, files[2].imports.items[0].location.column);
    try expectEqual(3, test_load.load_state.next_file_index);
    try expectEqual(3, test_load.own_results.items.len);

    const io = std.testing.io;
    var open_count: std.atomic.Value(u32) = .init(0);
    const memory_files: MemoryFiles = .{
        .files = &imports_files,
        .open_count = &open_count,
    };
    const worker_settings = memory_worker_settings(&memory_files);
    var test_channels: TestChannels = undefined;
    init_test_channels(&test_channels, 2);
    var group: std.Io.Group = .init;
    const count = compiler.__compile_start_workers(
        io,
        &group,
        &test_channels.channels,
        &worker_settings,
        2,
    );
    defer compiler.__compile_stop_workers(io, &group, &test_channels.channels);
    var worker_load: TestLoad = .empty;
    defer free_test_load(gpa, &worker_load);
    try compiler.__compile_load_files(
        gpa,
        io,
        &worker_load.load_state,
        &test_channels.channels,
        count,
        &worker_load.own_results,
        "imports/main.js",
        &worker_settings,
    );
    try expectEqual(3, worker_load.load_state.files.items.len);
    try expectEqual(0, worker_load.own_results.items.len);
    try expectEqual(3, open_count.load(.monotonic));
    for (worker_load.load_state.files.items) |file| {
        try expectEqual(.compiled, file.outcome);
    }
}

//
// Calls __compile_load_files on examples/imports with the allocator checkAllAllocationFailures
// gives.
//
fn load_files_example(gpa: Allocator) !void {
    var test_load: TestLoad = .empty;
    defer free_test_load(gpa, &test_load);
    try load_files(gpa, &test_load, "imports/main.js", &imports_files);
}

//
// Checks __compile_load_files returns OutOfMemory and leaks nothing when any allocation fails,
// whether the queue, the opener or the parser runs out.
//
test "__compile_load_files frees everything when an allocation fails" {
    var runtime_holder: TestRuntime = undefined;
    try open_test_runtime(&runtime_holder);
    defer close_test_runtime(&runtime_holder);
    try std.testing.checkAllAllocationFailures(std.testing.allocator, load_files_example, .{});
}

//
// Checks __compile_next_job takes the files of the queue in order.
//
test "__compile_next_job takes the next file" {
    const gpa = std.testing.allocator;
    var load_state: LoadState = .empty;
    defer compiler.__compile_free_load_state(gpa, &load_state);
    _ = try compiler.__compile_queue_file(gpa, &load_state, "main.js");
    _ = try compiler.__compile_queue_file(gpa, &load_state, "a.js");

    const main_job = compiler.__compile_next_job(&load_state);
    try expectEqual(0, main_job.file_index);
    try expectEqualStrings("main.js", main_job.path);
    const a_job = compiler.__compile_next_job(&load_state);
    try expectEqual(1, a_job.file_index);
    try expectEqual(2, load_state.next_file_index);
}

//
// Checks __compile_record_report copies the outcome and the module into the file, queues each
// imported file once and records the imports, and returns OutOfMemory for a report with no
// result.
//
test "__compile_record_report records a loaded file" {
    var runtime_holder: TestRuntime = undefined;
    try open_test_runtime(&runtime_holder);
    defer close_test_runtime(&runtime_holder);
    const gpa = std.testing.allocator;
    var load_state: LoadState = .empty;
    defer compiler.__compile_free_load_state(gpa, &load_state);
    _ = try compiler.__compile_queue_file(gpa, &load_state, "imports/main.js");
    _ = try compiler.__compile_queue_file(gpa, &load_state, "imports/greetings.js");

    var load_result: compiler.LoadResult = undefined;
    try load_one_file(gpa, &load_result, "imports/main.js", &imports_files);
    defer free_one_file(gpa, &load_result);
    try compiler.__compile_record_report(gpa, &load_state, .{
        .file_index = 0,
        .result = &load_result,
    });

    const files = load_state.files.items;
    try expectEqual(3, files.len);
    try expectEqualStrings("imports/parting/farewells.js", files[2].path);
    try expectEqual(.compiled, files[0].outcome);
    try expectEqual(2, files[0].imports.items.len);
    try expectEqual(1, files[0].imports.items[0].file_index);
    try expectEqual(2, files[0].imports.items[1].file_index);
    try expectEqual(2, files[0].imports.items[1].location.line);

    try expectError(error.OutOfMemory, compiler.__compile_record_report(gpa, &load_state, .{
        .file_index = 1,
        .result = null,
    }));
    try expectEqual(.waiting, files[1].outcome);
}

//
// Calls __compile_record_report for examples/imports/main.js with the allocator
// checkAllAllocationFailures gives for the queue.
//
fn record_report_example(gpa: Allocator, load_result: *const compiler.LoadResult) !void {
    var load_state: LoadState = .empty;
    defer compiler.__compile_free_load_state(gpa, &load_state);
    _ = try compiler.__compile_queue_file(gpa, &load_state, "imports/main.js");
    try compiler.__compile_record_report(gpa, &load_state, .{
        .file_index = 0,
        .result = load_result,
    });
}

//
// Checks __compile_record_report leaks nothing when an allocation fails.
//
test "__compile_record_report frees everything when an allocation fails" {
    var runtime_holder: TestRuntime = undefined;
    try open_test_runtime(&runtime_holder);
    defer close_test_runtime(&runtime_holder);
    const gpa = std.testing.allocator;
    var load_result: compiler.LoadResult = undefined;
    try load_one_file(gpa, &load_result, "imports/main.js", &imports_files);
    defer free_one_file(gpa, &load_result);
    const loaded: *const compiler.LoadResult = &load_result;
    try std.testing.checkAllAllocationFailures(gpa, record_report_example, .{loaded});
}

//
// Checks __compile_queue_file adds a new file once, with its own copy of the path, and returns the
// index of a file the queue already holds.
//
test "__compile_queue_file adds a file once" {
    const gpa = std.testing.allocator;
    var load_state: LoadState = .empty;
    defer compiler.__compile_free_load_state(gpa, &load_state);

    var path_buffer = "a.js".*;
    const entry_index = try compiler.__compile_queue_file(gpa, &load_state, "main.js");
    const a_index = try compiler.__compile_queue_file(gpa, &load_state, &path_buffer);
    path_buffer[0] = 'x';
    const again_index = try compiler.__compile_queue_file(gpa, &load_state, "a.js");
    try expectEqual(0, entry_index);
    try expectEqual(1, a_index);
    try expectEqual(1, again_index);
    try expectEqual(2, load_state.files.items.len);
    try expectEqualStrings("a.js", load_state.files.items[1].path);
    try expectEqual(.waiting, load_state.files.items[1].outcome);
    try expectEqual(0, load_state.next_file_index);
}

//
// Calls __compile_queue_file for two paths with the allocator checkAllAllocationFailures gives.
//
fn queue_file_example(gpa: Allocator) !void {
    var load_state: LoadState = .empty;
    defer compiler.__compile_free_load_state(gpa, &load_state);
    _ = try compiler.__compile_queue_file(gpa, &load_state, "main.js");
    _ = try compiler.__compile_queue_file(gpa, &load_state, "a.js");
}

//
// Checks __compile_queue_file leaks nothing when an allocation fails.
//
test "__compile_queue_file frees everything when an allocation fails" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, queue_file_example, .{});
}

//
// Checks __compile_load_order lists the files breadth first from the entry file, in the order each
// file declares its imports, whatever order they joined the queue in.
//
test "__compile_load_order puts the files in load order" {
    var runtime_holder: TestRuntime = undefined;
    try open_test_runtime(&runtime_holder);
    defer close_test_runtime(&runtime_holder);
    const gpa = std.testing.allocator;
    var test_load: TestLoad = .empty;
    defer free_test_load(gpa, &test_load);
    try load_files(gpa, &test_load, "imports/main.js", &imports_files);
    const load_state = &test_load.load_state;

    //
    // The queue order here is the load order, so the test swaps two files' imports to give a
    // file that joined the queue later an earlier place in load order.
    //
    const main_imports = load_state.files.items[0].imports.items;
    std.mem.swap(compiler.LoadedImport, &main_imports[0], &main_imports[1]);

    var module_diagnostic: ModuleDiagnostic = undefined;
    var plan = try compiler.__compile_load_order(
        gpa,
        load_state.files.items,
        &module_diagnostic,
    );
    defer compiler.free_load_plan(gpa, &plan);
    try expectEqualSlices(u32, &.{ 0, 2, 1 }, plan.order);
    try expectEqual(@as(usize, 0), plan.failures.len);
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
    var test_load: TestLoad = .empty;
    defer free_test_load(gpa, &test_load);
    try load_files(gpa, &test_load, "main.js", files);
    const load_state = &test_load.load_state;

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
    var runtime_holder: TestRuntime = undefined;
    try open_test_runtime(&runtime_holder);
    defer close_test_runtime(&runtime_holder);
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
    var plan = try compiler.__compile_load_order(gpa, files, &module_diagnostic);
    compiler.free_load_plan(gpa, &plan);
}

//
// Checks __compile_load_order leaks nothing when an allocation fails.
//
test "__compile_load_order frees everything when an allocation fails" {
    var runtime_holder: TestRuntime = undefined;
    try open_test_runtime(&runtime_holder);
    defer close_test_runtime(&runtime_holder);
    const gpa = std.testing.allocator;
    var test_load: TestLoad = .empty;
    defer free_test_load(gpa, &test_load);
    try load_files(gpa, &test_load, "imports/main.js", &imports_files);
    const load_state = &test_load.load_state;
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
    defer compiler.free_error_report(gpa, &error_report);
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

test "__compile_load_file_has_await finds an await expression among the tree's nodes" {
    //
    // A tree made by hand: a boolean literal alone has no await, and adding an await expression
    // makes the module one whose source is read again.
    //
    const gpa = std.testing.allocator;
    var tree: syntax_tree.Tree = undefined;
    syntax_tree.init_tree(&tree);
    defer syntax_tree.deinit_tree(gpa, &tree);
    const location: diagnostic_module.SourceLocation = .{ .line = 1, .column = 1 };
    try tree.nodes.append(gpa, .{
        .location = location,
        .is_parenthesized = false,
        .data = .{ .boolean_literal = true },
    });
    try expect(!compiler.__compile_load_file_has_await(&tree));
    try tree.nodes.append(gpa, .{
        .location = location,
        .is_parenthesized = false,
        .data = .{ .await_expression = 0 },
    });
    try expect(compiler.__compile_load_file_has_await(&tree));
}

test "__compile_load_file_read_source reads the whole file, or nothing when it fails" {
    //
    // The file is served in five-byte pieces, so the read goes past the first piece; a missing
    // file and one whose read fails give an empty slice, and running out of memory is passed on.
    //
    const gpa = std.testing.allocator;
    var open_count: std.atomic.Value(u32) = .init(0);
    const memory_files: MemoryFiles = .{
        .files = &.{
            .{ .path = "main.js", .source = "await new Promise(() => {})\n" },
            .{ .path = "broken.js", .source = "await 1;\nawait 2;\n", .failure_position = 3 },
        },
        .open_count = &open_count,
    };
    const opener = memory_file_opener(&memory_files);
    const source = try compiler.__compile_load_file_read_source(gpa, opener, "main.js", "");
    defer gpa.free(source);
    try expectEqualStrings("await new Promise(() => {})\n", source);
    const missing = try compiler.__compile_load_file_read_source(gpa, opener, "missing.js", "");
    try expectEqual(@as(usize, 0), missing.len);
    const broken = try compiler.__compile_load_file_read_source(gpa, opener, "broken.js", "");
    try expectEqual(@as(usize, 0), broken.len);
    try std.testing.checkAllAllocationFailures(gpa, __read_source_fails, .{opener});
}

//
// Reads main.js once with the allocator under test and frees it, for checkAllAllocationFailures.
//
fn __read_source_fails(gpa: Allocator, opener: compiler.FileOpener) !void {
    const source = try compiler.__compile_load_file_read_source(gpa, opener, "main.js", "");
    gpa.free(source);
}

//
// Checks __compile_resolve_request gives a built-in module's path for `node:<name>` and the
// bare name from any importer, resolves a relative import of a built-in module against no
// directory, and keeps the `./` of a file whose path would start with `node:`.
//
test "__compile_resolve_request resolves built-in Node.js modules" {
    var runtime_holder: TestRuntime = undefined;
    try open_test_runtime(&runtime_holder);
    defer close_test_runtime(&runtime_holder);
    const gpa = std.testing.allocator;
    var open_count: std.atomic.Value(u32) = .init(0);
    const memory_files: MemoryFiles = .{ .files = &.{}, .open_count = &open_count };
    const settings = memory_worker_settings(&memory_files);
    const cases = [_][3][]const u8{
        .{ "app/main.js", "node:path", "node:path" },
        .{ "app/main.js", "path", "node:path" },
        .{ "main.js", "path/posix", "node:path/posix" },
        .{ "node:path/posix", "node:path", "node:path" },
        .{ "node:path", "./a.js", "data:unresolvable,./a.js" },
        .{ "main.js", "./node:path", "./node:path" },
        .{ "app/main.js", "./lib.js", "app/lib.js" },
    };
    for (cases) |case| {
        const path = try compiler.__compile_resolve_request(gpa, &settings, case[0], case[1], .import, false);
        defer gpa.free(path);
        try expectEqualStrings(case[2], path);
    }
    try std.testing.checkAllAllocationFailures(gpa, __resolve_builtin_fails, .{&settings});
}

//
// Resolves a built-in module's specifier and a file named like one with the allocator under
// test, for checkAllAllocationFailures.
//
fn __resolve_builtin_fails(gpa: Allocator, settings: *const compiler.WorkerSettings) !void {
    const builtin_path = try compiler.__compile_resolve_request(gpa, settings, "main.js", "path", .import, false);
    gpa.free(builtin_path);
    const file_path = try compiler.__compile_resolve_request(gpa, settings, "main.js", "./node:x", .require, false);
    gpa.free(file_path);
}

//
// Checks open_module gives FileNotFound for a built-in module, which is native and has no
// file to open, without asking the file opener, and serves any other path from the file
// opener, which close_module closes.
//
test "open_module and close_module" {
    const gpa = std.testing.allocator;
    var open_count: std.atomic.Value(u32) = .init(0);
    const memory_files: MemoryFiles = .{
        .files = &.{
            .{ .path = "main.js", .source = "import path from \"node:path\"\n" },
        },
        .open_count = &open_count,
    };
    const opener = memory_file_opener(&memory_files);
    var buffer: [64]u8 = undefined;

    try expectError(error.FileNotFound, compiler.open_module(opener, gpa, "node:path", &buffer));
    try expectEqual(@as(u32, 0), open_count.load(.monotonic));

    const file = try compiler.open_module(opener, gpa, "main.js", &buffer);
    compiler.close_module(opener, gpa, "main.js", file);
    try expectEqual(@as(u32, 1), open_count.load(.monotonic));

    try expectError(error.FileNotFound, compiler.open_module(opener, gpa, "node:no-such", &buffer));
    try expectEqual(@as(u32, 1), open_count.load(.monotonic));
}

//
// Checks compile builds node:path and the modules it reaches into a program that imports it by
// both names, opening only the program's own file.
//
test "compile loads a built-in Node.js module" {
    var runtime_holder: TestRuntime = undefined;
    try open_test_runtime(&runtime_holder);
    defer close_test_runtime(&runtime_holder);
    const files = [_]MemoryFile{
        .{
            .path = "main.js",
            .source = "import path from \"node:path\"\nimport { posix } from \"path/posix\"\n" ++
                "console.log(path.join(\"a\", \"b\"), posix.sep)\n",
        },
    };
    const count = try expect_compile_loads(std.testing.io, "main.js", &files, 2);
    try expectEqual(1, count);
}

//
// Compiles the program at `entry_path` in `files` under Node.js module rules, with the paths
// relative to `/project`, on the drive C: on Windows. Returns null when it compiles, or the error
// report, which the caller frees with free_error_report.
//
fn compile_node_program(
    gpa: Allocator,
    entry_path: []const u8,
    files: []const MemoryFile,
) !?compiler.ErrorReport {
    var open_count: std.atomic.Value(u32) = .init(0);
    const memory_files: MemoryFiles = .{
        .files = files,
        .open_count = &open_count,
    };
    var error_report: compiler.ErrorReport = undefined;
    var output_count: u32 = 0;
    compiler.compile(
        gpa,
        std.testing.io,
        entry_path,
        memory_file_opener(&memory_files),
        .{
            .parallel = 2,
            .runtime = test_runtime(),
            .module_rules = .node,
            .base_directory = if (module_resolver.on_windows) "C:/project" else "/project",
        },
        counting_output(&output_count),
        &error_report,
    ) catch |err| switch (err) {
        error.InvalidSyntax, error.InvalidProgram => return error_report,
        else => return err,
    };
    try expectEqual(1, output_count);
    return null;
}

//
// A program that mixes every module format: a `.js` main module with no package.json, read as
// CommonJS from its syntax, that requires a CommonJS module, JSON, a built-in module, an ES
// module and a package; a folder whose package.json makes its `.js` files ES modules, one of
// which imports a CommonJS module's names and makes a require with createRequire; and a folder
// whose package.json makes them CommonJS.
//
const mixed_files = [_]MemoryFile{
    .{
        .path = "main.js",
        .source =
        \\#!/usr/bin/env node
        \\const lib = require("./lib.cjs");
        \\const data = require("./data.json");
        \\const path = require("node:path");
        \\const esm = require("./esm/index.js");
        \\const dep = require("dep");
        \\const old = require("./old");
        \\const tool = require("./tool.mjs");
        \\console.log(lib.a, data.x, path.sep, esm.b, dep, old, tool.f);
        ,
    },
    .{
        .path = "lib.cjs",
        .source = "exports.a = 1; module.exports.c = require(\"./old/index.js\");",
    },
    .{ .path = "data.json", .source = "{ \"x\": 1 }" },
    .{
        .path = "tool.mjs",
        .source =
        \\import { createRequire } from "node:module";
        \\const require = createRequire(import.meta.url);
        \\export const f = require("./data.json").x;
        ,
    },
    .{ .path = "esm/package.json", .source = "{ \"type\": \"module\" }" },
    .{
        .path = "esm/index.js",
        .source =
        \\import { a } from "../lib.cjs";
        \\import { createRequire } from "node:module";
        \\const require = createRequire(import.meta.url);
        \\export const b = a + require("./helper.cjs").d;
        ,
    },
    .{ .path = "esm/helper.cjs", .source = "exports.d = 2;" },
    .{ .path = "old/package.json", .source = "{ \"type\": \"commonjs\" }" },
    .{ .path = "old/index.js", .source = "module.exports = { e: 3 };" },
    .{
        .path = "node_modules/dep/package.json",
        .source = "{ \"exports\": { \"import\": \"./dep.mjs\", \"require\": \"./dep.cjs\" } }",
    },
    .{ .path = "node_modules/dep/dep.cjs", .source = "module.exports = 4;" },
};

//
// Checks compile, under Node.js module rules, compiles a program that mixes ES modules,
// CommonJS, JSON, built-in modules and packages, and ES modules, `.js` and `.mjs`, that require
// with createRequire.
//
test "compile compiles every module format under Node.js module rules" {
    var runtime_holder: TestRuntime = undefined;
    try open_test_runtime(&runtime_holder);
    defer close_test_runtime(&runtime_holder);
    const gpa = std.testing.allocator;
    var report = try compile_node_program(gpa, "main.js", &mixed_files);
    if (report) |*error_report| {
        defer compiler.free_error_report(gpa, error_report);
        std.debug.print("{s}:{d}: {s}\n", .{ error_report.module_path, error_report.location.line, error_report.message });
        return error.TestUnexpectedResult;
    }
}

//
// Checks compile frees everything when an allocation fails while it compiles a program of every
// module format.
//
test "compile frees everything when an allocation fails under Node.js module rules" {
    var runtime_holder: TestRuntime = undefined;
    try open_test_runtime(&runtime_holder);
    defer close_test_runtime(&runtime_holder);
    try std.testing.checkAllAllocationFailures(std.testing.allocator, __compile_node_fails, .{});
}

fn __compile_node_fails(gpa: Allocator) !void {
    var report = try compile_node_program(gpa, "main.js", &mixed_files);
    if (report) |*error_report| {
        compiler.free_error_report(gpa, error_report);
    }
}

//
// Checks the errors a module's format can give: a syntax error in a CommonJS module, at its
// column in the module itself; import.meta in a CommonJS module; and a `.js` module that is
// neither valid ES module nor CommonJS code, which reports the ES module's error.
//
test "compile reports errors in CommonJS and detected modules" {
    var runtime_holder: TestRuntime = undefined;
    try open_test_runtime(&runtime_holder);
    defer close_test_runtime(&runtime_holder);
    const gpa = std.testing.allocator;
    const cases = [_]struct { []const u8, []const u8, u64, u64, []const u8 }{
        .{ "a.cjs", "let x = ;", 1, 9, "" },
        .{ "b.cjs", "const a = 1;\nconsole.log(import.meta);", 2, 13, compiler.commonjs_import_meta_message },
        .{ "c.js", "export const a = 1;\nreturn 1;", 2, 1, "" },
        .{ "e.cjs", "import.meta;", 1, 1, compiler.commonjs_import_meta_message },
        .{ "d.js", "let x = ;", 1, 9, "" },
    };
    for (cases) |case| {
        const files = [_]MemoryFile{.{ .path = case[0], .source = case[1] }};
        var report = (try compile_node_program(gpa, case[0], &files)) orelse return error.TestUnexpectedResult;
        defer compiler.free_error_report(gpa, &report);
        expectEqual(case[2], report.location.line) catch |err| {
            std.debug.print("{s}: {d}:{d} {s}\n", .{ case[0], report.location.line, report.location.column, report.message });
            return err;
        };
        try expectEqual(case[3], report.location.column);
        if (case[4].len > 0) {
            try expectEqualStrings(case[4], report.message);
        }
    }
}

//
// A CommonJS program in TypeScript: a main module with no package.json, read as CommonJS from its
// syntax, that requires a `.cts` module and a folder whose package.json makes its `.ts` files
// CommonJS. The modules hold what node erases from CommonJS code, imports and exports of types
// among it, and the file those name, types.ts, does not exist, as nothing loads it.
//
const typescript_commonjs_files = [_]MemoryFile{
    .{
        .path = "main.ts",
        .source =
        \\import type { Shape } from "./types.ts";
        \\const { area }: { area(shape: Shape): number } = require("./area.cts");
        \\const names = require("./old/names.ts") as string[];
        \\export type Areas = Record<string, number>;
        \\const areas: Areas = { [names[0]!]: area({ width: 2, height: 3 }) };
        \\console.log(areas);
        ,
    },
    .{
        .path = "area.cts",
        .source =
        \\import type { Shape } from "./types.ts";
        \\export interface Sized { size: number }
        \\export declare const unused: Sized;
        \\module.exports.area = (shape: Shape): number => shape.width * shape.height;
        ,
    },
    .{ .path = "old/package.json", .source = "{ \"type\": \"commonjs\" }" },
    .{
        .path = "old/names.ts",
        .source =
        \\enum Kind { Square = "square" }
        \\class Names { constructor(readonly all: string[]) {} }
        \\module.exports = new Names([Kind.Square]).all;
        ,
    },
};

//
// Checks compile reads a CommonJS module in a TypeScript file with the TypeScript parser, whether
// its package.json, its `.cts` extension or its syntax makes it CommonJS.
//
test "compile erases the types of a CommonJS TypeScript module" {
    var runtime_holder: TestRuntime = undefined;
    try open_test_runtime(&runtime_holder);
    defer close_test_runtime(&runtime_holder);
    const gpa = std.testing.allocator;
    if (try compile_node_program(gpa, "main.ts", &typescript_commonjs_files)) |report_value| {
        var report = report_value;
        defer compiler.free_error_report(gpa, &report);
        std.debug.print("{s}:{d}:{d}: {s}\n", .{ report.module_path, report.location.line, report.location.column, report.message });
        return error.TestUnexpectedResult;
    }
}

//
// Checks the parse of a CommonJS TypeScript module frees everything when an allocation fails.
//
test "compile frees everything when an allocation fails in a CommonJS TypeScript module" {
    var runtime_holder: TestRuntime = undefined;
    try open_test_runtime(&runtime_holder);
    defer close_test_runtime(&runtime_holder);
    try std.testing.checkAllAllocationFailures(std.testing.allocator, __compile_typescript_commonjs_fails, .{});
}

fn __compile_typescript_commonjs_fails(gpa: Allocator) !void {
    var report = try compile_node_program(gpa, "main.ts", &typescript_commonjs_files);
    if (report) |*error_report| {
        compiler.free_error_report(gpa, error_report);
    }
}

//
// Checks an error in a CommonJS TypeScript module stands at its place in the module's own text: a
// syntax error after a type, and an export or import of a value, which a `.cts` file cannot have,
// as in node. A `.mts` file is an ES module even in a CommonJS folder, so its export is fine.
//
test "compile reports errors in CommonJS TypeScript modules at their place" {
    var runtime_holder: TestRuntime = undefined;
    try open_test_runtime(&runtime_holder);
    defer close_test_runtime(&runtime_holder);
    const gpa = std.testing.allocator;
    const cases = [_]struct { []const u8, u64, u64 }{
        .{ "const x: number = ;", 1, 19 },
        .{ "const a: number = 1;\nexport const b = a;", 2, 1 },
        .{ "import type { T } from \"./t.ts\";\nimport { v } from \"./v.ts\";", 2, 1 },
    };
    for (cases) |case| {
        const files = [_]MemoryFile{.{ .path = "a.cts", .source = case[0] }};
        var report = (try compile_node_program(gpa, "a.cts", &files)) orelse return error.TestUnexpectedResult;
        defer compiler.free_error_report(gpa, &report);
        errdefer std.debug.print("{s}\n{d}:{d} {s}\n", .{ case[0], report.location.line, report.location.column, report.message });
        try expectEqual(case[1], report.location.line);
        try expectEqual(case[2], report.location.column);
    }
    const module_files = [_]MemoryFile{
        .{ .path = "package.json", .source = "{ \"type\": \"commonjs\" }" },
        .{ .path = "main.mts", .source = "export const b: number = 1;\nconsole.log(b);" },
    };
    if (try compile_node_program(gpa, "main.mts", &module_files)) |report_value| {
        var report = report_value;
        defer compiler.free_error_report(gpa, &report);
        std.debug.print("{s}: {s}\n", .{ report.module_path, report.message });
        return error.TestUnexpectedResult;
    }
}

//
// Checks a `.js` module that has import.meta but no import or export is an ES module, and one
// that only CommonJS can parse, a top-level return, is CommonJS.
//
test "compile detects the format of a .js module from its syntax" {
    var runtime_holder: TestRuntime = undefined;
    try open_test_runtime(&runtime_holder);
    defer close_test_runtime(&runtime_holder);
    const gpa = std.testing.allocator;
    const files = [_]MemoryFile{
        .{ .path = "main.js", .source = "console.log(import.meta.url); await import(\"./b.js\");" },
        .{ .path = "b.js", .source = "if (exports) return; module.exports = 1;" },
    };
    if (try compile_node_program(gpa, "main.js", &files)) |report_value| {
        var report = report_value;
        defer compiler.free_error_report(gpa, &report);
        std.debug.print("{s}: {s}\n", .{ report.module_path, report.message });
        return error.TestUnexpectedResult;
    }
}

//
// Checks CommonJS and detected modules stream from their files: a hashbang stays a comment, a
// CommonJS module and a detected one whose file fails to read partway report the file as
// unreadable, and an ES module with requires and a top-level await compiles.
//
test "compile streams CommonJS and detected modules from their files" {
    var runtime_holder: TestRuntime = undefined;
    try open_test_runtime(&runtime_holder);
    defer close_test_runtime(&runtime_holder);
    const gpa = std.testing.allocator;
    const good = [_]MemoryFile{
        .{ .path = "main.mjs", .source = "import \"./a.cjs\"; import \"./b.js\"; import { createRequire } from \"node:module\";\nconst require = createRequire(import.meta.url);\nrequire(\"./a.cjs\");\nawait 1;\n" },
        .{ .path = "a.cjs", .source = "#!/usr/bin/env node\nmodule.exports = 1;\n" },
        .{ .path = "b.js", .source = "#!/usr/bin/env node\nexports.b = require(\"./a.cjs\");\n" },
    };
    if (try compile_node_program(gpa, "main.mjs", &good)) |report_value| {
        var report = report_value;
        defer compiler.free_error_report(gpa, &report);
        std.debug.print("{s}: {s}\n", .{ report.module_path, report.message });
        return error.TestUnexpectedResult;
    }

    const broken_paths = [_][]const u8{ "broken.cjs", "broken.js" };
    for (broken_paths) |broken_path| {
        var import_text: [64]u8 = undefined;
        const main_source = try std.fmt.bufPrint(&import_text, "import \"./{s}\";", .{broken_path});
        const files = [_]MemoryFile{
            .{ .path = "main.mjs", .source = main_source },
            .{ .path = broken_path, .source = "module.exports = 1;\nexports.a = 2;\n", .failure_position = 10 },
        };
        var report = (try compile_node_program(gpa, "main.mjs", &files)) orelse return error.TestUnexpectedResult;
        defer compiler.free_error_report(gpa, &report);
        try expectEqualStrings(compiler.file_unreadable_message, report.message);
    }
}

//
// Checks only the loader's import in a module the compiler wrote may name an internal module,
// and not a require or the module's own imports.
//
test "__compile_allows_internal allows only the compiler's own loader import" {
    const loader: diagnostic_module.SourceLocation = .{ .line = 1, .column = commonjs.wrapper_import.len + 1 };
    const elsewhere: diagnostic_module.SourceLocation = .{ .line = 1, .column = 300 };
    try expect(compiler.__compile_allows_internal(true, .import, loader));
    try expect(!compiler.__compile_allows_internal(false, .import, loader));
    try expect(!compiler.__compile_allows_internal(true, .require, loader));
    try expect(!compiler.__compile_allows_internal(true, .import, elsewhere));
}

//
// Checks only a TypeScript module may import the decorator helpers, and no other internal
// module.
//
test "__compile_allows_typescript_import allows only a TypeScript module's decorator helpers" {
    const helpers = "node:internal/typescript-decorators";
    try expect(compiler.__compile_allows_typescript_import("/a/b.ts", helpers));
    try expect(compiler.__compile_allows_typescript_import("/a/b.mts", helpers));
    try expect(!compiler.__compile_allows_typescript_import("/a/b.js", helpers));
    try expect(!compiler.__compile_allows_typescript_import("/a/b.ts", "node:internal/errors"));
}

//
// Checks __compile_parent_depth counts the folders of an absolute path.
//
test "__compile_parent_depth counts the folders of a path" {
    try expectEqual(0, compiler.__compile_parent_depth(null));
    try expectEqual(0, compiler.__compile_parent_depth("/"));
    try expectEqual(2, compiler.__compile_parent_depth("/a/b"));
}

//
// Checks the resolver's file system reads whole files and finds files, and that a built-in
// module or a file that fails to read is no file.
//
test "__compile_file_system reads files and finds them" {
    const gpa = std.testing.allocator;
    const files = [_]MemoryFile{
        .{ .path = "a.txt", .source = "hello" },
        .{ .path = "closed.txt", .open_error = error.FileUnreadable },
        .{ .path = "broken.txt", .source = "xy", .failure_position = 0 },
    };
    var open_count: std.atomic.Value(u32) = .init(0);
    const memory_files: MemoryFiles = .{ .files = &files, .open_count = &open_count };
    const opener = memory_file_opener(&memory_files);
    const file_system = compiler.__compile_file_system(&opener);

    const text = (try file_system.read_file(file_system.context, gpa, "a.txt")).?;
    defer gpa.free(text);
    try expectEqualStrings("hello", text);
    try expectEqual(null, try file_system.read_file(file_system.context, gpa, "missing.txt"));
    try expectEqual(null, try file_system.read_file(file_system.context, gpa, "closed.txt"));
    try expectEqual(null, try file_system.read_file(file_system.context, gpa, "broken.txt"));

    try expect(try file_system.is_file(file_system.context, gpa, "a.txt"));
    try expect(!try file_system.is_file(file_system.context, gpa, "missing.txt"));
    try expect(!try file_system.is_file(file_system.context, gpa, "closed.txt"));
    try expect(!try file_system.is_file(file_system.context, gpa, "broken.txt"));
    try expect(!try file_system.is_file(file_system.context, gpa, "node:path"));
}

//
// Checks __compile_load_global_modules adds each module in the mask as a dynamic import, in the
// order of node_modules.global_modules, adds none to a module that defines globals itself, and
// adds nothing for an empty mask, and that it frees what it added when memory runs out.
//
test "__compile_load_global_modules adds the modules that define globals as dynamic imports" {
    const node_modules = @import("node-modules.zig");
    const gpa = std.testing.allocator;
    const abort_mask = node_modules.global_module_mask("AbortController");
    const encoding_mask = node_modules.global_module_mask("atob");
    const abort_path = node_modules.global_module_path(@ctz(abort_mask));
    const encoding_path = node_modules.global_module_path(@ctz(encoding_mask));

    var load_result: compiler.LoadResult = undefined;
    load_result.imports = .empty;
    defer {
        for (load_result.imports.items) |found| {
            gpa.free(found.path);
        }
        load_result.imports.deinit(gpa);
    }
    try compiler.__compile_load_global_modules(gpa, &load_result, "/work/main.js", 0);
    try expectEqual(0, load_result.imports.items.len);
    try compiler.__compile_load_global_modules(gpa, &load_result, "/work/main.js", abort_mask | encoding_mask);
    try expectEqual(2, load_result.imports.items.len);
    const first_path = if (@ctz(abort_mask) < @ctz(encoding_mask)) abort_path else encoding_path;
    try std.testing.expectEqualStrings(first_path, load_result.imports.items[0].path);
    for (load_result.imports.items) |found| {
        try std.testing.expect(found.is_dynamic);
    }
    try compiler.__compile_load_global_modules(gpa, &load_result, abort_path, abort_mask | encoding_mask);
    try expectEqual(2, load_result.imports.items.len);

    try std.testing.checkAllAllocationFailures(gpa, __check_load_global_modules, .{abort_mask | encoding_mask});
}

//
// Adds the modules in `mask` to an empty LoadResult's imports with `gpa` and frees them, for
// checkAllAllocationFailures.
//
fn __check_load_global_modules(gpa: std.mem.Allocator, mask: u64) !void {
    var load_result: compiler.LoadResult = undefined;
    load_result.imports = .empty;
    defer {
        for (load_result.imports.items) |found| {
            gpa.free(found.path);
        }
        load_result.imports.deinit(gpa);
    }
    try compiler.__compile_load_global_modules(gpa, &load_result, "/work/main.js", mask);
}

//
// A program whose entry module loads, with import(), a module with a syntax error, a module that
// imports a missing file statically, a module that imports a name its dependency does not export,
// and a module that loads fine and is only reached through the module that fails to link.
//
const failing_import_files = [_]MemoryFile{
    .{
        .path = "main.js",
        .source = "import(\"./broken.js\")\nimport(\"./missing-dependency.js\")\n" ++
            "import(\"./unlinked.js\")\nimport(\"./fine.js\")\nimport(\"./absent.js\")\n",
    },
    .{
        .path = "broken.js",
        .source = "export function f() {\n  @\n}\n",
    },
    .{
        .path = "missing-dependency.js",
        .source = "import \"./nowhere.js\"\n",
    },
    .{
        .path = "unlinked.js",
        .source = "import { missing } from \"./dependency.js\"\n",
    },
    .{
        .path = "dependency.js",
        .source = "export const present = 1\n",
    },
    .{
        .path = "fine.js",
        .source = "export const value = 2\n",
    },
};

//
// Checks compile still writes the executable when modules that only import() reaches fail to
// load or to link, since such an import() rejects when it runs, as node's does.
//
test "compile writes the executable when a module only import() reaches cannot run" {
    var runtime_holder: TestRuntime = undefined;
    try open_test_runtime(&runtime_holder);
    defer close_test_runtime(&runtime_holder);
    for ([_]u32{ 1, 4 }) |parallel| {
        _ = try expect_compile_loads(std.testing.io, "main.js", &failing_import_files, parallel);
    }
}

//
// Checks compile still refuses a program whose entry module imports statically a module that
// fails to load or to link.
//
test "compile refuses a failing module that the entry module imports statically" {
    var runtime_holder: TestRuntime = undefined;
    try open_test_runtime(&runtime_holder);
    defer close_test_runtime(&runtime_holder);
    try expect_compile_error(
        "main.js",
        &.{
            .{
                .path = "main.js",
                .source = "import \"./broken.js\"\nimport(\"./fine.js\")\n",
            },
            .{
                .path = "broken.js",
                .source = "export function f() {\n  @\n}\n",
            },
            .{
                .path = "fine.js",
                .source = "export const value = 2\n",
            },
        },
        1,
        short_wait,
        error.InvalidSyntax,
        .{
            .module_path = "broken.js",
            .line = 2,
            .column = 3,
            .message = "This character starts no token of the language.",
        },
    );
    try expect_compile_error(
        "main.js",
        &.{
            .{
                .path = "main.js",
                .source = "import { missing } from \"./dependency.js\"\nimport(\"./fine.js\")\n",
            },
            .{
                .path = "dependency.js",
                .source = "export const present = 1\n",
            },
            .{
                .path = "fine.js",
                .source = "export const value = 2\n",
            },
        },
        1,
        short_wait,
        error.InvalidProgram,
        .{
            .module_path = "main.js",
            .line = 1,
            .column = 10,
            .message = "The requested module does not provide an export with this name.",
        },
    );
}

//
// Returns the index in `files` of the file at `path`.
//
fn file_index_of(files: []const *compiler.LoadedFile, path: []const u8) u32 {
    for (files, 0..) |file, index| {
        if (std.mem.eql(u8, file.path, path)) {
            return @intCast(index);
        }
    }
    unreachable;
}

//
// Checks __compile_load_order makes a LoadFailure of each module only import() reaches that cannot
// load, pointing at the error in it or in what it imports statically, leaves out a missing file,
// and keeps the rest in load order. Then __compile_link_failures makes one of the module that
// fails to link and leaves out the module only it reaches.
//
test "__compile_load_order and __compile_link_failures find the modules that cannot run" {
    var runtime_holder: TestRuntime = undefined;
    try open_test_runtime(&runtime_holder);
    defer close_test_runtime(&runtime_holder);
    const gpa = std.testing.allocator;
    var test_load: TestLoad = .empty;
    defer free_test_load(gpa, &test_load);
    try load_files(gpa, &test_load, "main.js", &failing_import_files);
    const files = test_load.load_state.files.items;

    var module_diagnostic: ModuleDiagnostic = undefined;
    var plan = try compiler.__compile_load_order(gpa, files, &module_diagnostic);
    defer compiler.free_load_plan(gpa, &plan);
    try expectEqual(@as(usize, 2), plan.failures.len);
    const broken = plan.failures[0];
    try expectEqual(file_index_of(files, "broken.js"), broken.file_index);
    try expectEqual(broken.file_index, broken.error_file_index);
    try expectEqual(linker.FailureKind.syntax, broken.kind);
    try expectEqual(@as(u64, 2), broken.diagnostic.location.line);
    const missing = plan.failures[1];
    try expectEqual(file_index_of(files, "missing-dependency.js"), missing.file_index);
    try expectEqual(linker.FailureKind.resolution, missing.kind);
    try expectEqualStrings(compiler.file_not_found_message, missing.diagnostic.message);
    // A module that calls import() also loads node:internal/errors, for the errors of its
    // import attributes.
    try expectEqualSlices(u32, &.{
        0,
        file_index_of(files, "unlinked.js"),
        file_index_of(files, "fine.js"),
        file_index_of(files, "node:internal/errors"),
        file_index_of(files, "dependency.js"),
    }, plan.order);

    const positions = try compiler.__compile_positions(gpa, files.len, &plan);
    defer gpa.free(positions);
    try expectEqual(@as(u32, 0), positions[0]);
    try expectEqual(@as(u32, 5), positions[broken.file_index]);
    try expectEqual(@as(u32, 6), positions[missing.file_index]);
    try expectEqual(linker.missing_module, positions[file_index_of(files, "nowhere.js")]);

    try compiler.__compile_link_failures(gpa, &test_load.load_state, &plan, &module_diagnostic);
    try expectEqual(@as(usize, 3), plan.failures.len);
    const unlinked = plan.failures[2];
    try expectEqual(file_index_of(files, "unlinked.js"), unlinked.file_index);
    try expectEqual(unlinked.file_index, unlinked.error_file_index);
    try expectEqual(linker.FailureKind.link, unlinked.kind);
    try expectEqual(@as(u64, 1), unlinked.diagnostic.location.line);
    try expectEqualSlices(u32, &.{
        0,
        file_index_of(files, "fine.js"),
        file_index_of(files, "node:internal/errors"),
    }, plan.order);
    try std.testing.checkAllAllocationFailures(
        gpa,
        link_failures_example,
        .{&test_load.load_state},
    );
}

//
// Works out the plan of `load_state` and its link failures with the allocator
// checkAllAllocationFailures gives.
//
fn link_failures_example(gpa: Allocator, load_state: *const LoadState) !void {
    var module_diagnostic: ModuleDiagnostic = undefined;
    var plan = try compiler.__compile_load_order(gpa, load_state.files.items, &module_diagnostic);
    defer compiler.free_load_plan(gpa, &plan);
    try compiler.__compile_link_failures(gpa, load_state, &plan, &module_diagnostic);
}

//
// Modules whose imports have attributes node refuses, TypeScript modules imported under types, and
// a module that fails to link.
//
const attributed_import_files = [_]MemoryFile{
    .{
        .path = "main.js",
        .source = "import \"./first.js\"\nimport \"./types.ts\" with { type: \"a\" }\n" ++
            "import(\"./refused.js\")\nimport(\"./cached.js\")\nimport(\"./types.ts\")\n" ++
            "import(\"./types.ts\", { with: { type: \"a\" } })\nimport(\"./kept.js\")\n",
    },
    .{
        .path = "first.js",
        .source = "export const first = 1\n",
    },
    .{
        .path = "types.ts",
        .source = "export const typed: number = 1\n",
    },
    .{
        .path = "refused.js",
        .source = "import \"./kept.js\"\nimport \"./data.json\"\nimport \"./gone.js\"\n",
    },
    .{
        .path = "cached.js",
        .source = "import \"./first.js\" with { mode: \"fast\" }\n",
    },
    .{
        .path = "kept.js",
        .source = "export const kept = 1\n",
    },
    .{
        .path = "data.json",
        .source = "{ \"value\": 1 }",
    },
};

//
// Checks a module with an import node refuses the attributes of becomes a LoadFailure, found before
// the missing file after it, with the modules loaded before it, that an attribute beside the right
// type is taken for a module already loaded, that a TypeScript file is a module for each type, and
// that such an import among what the entry file imports statically fails the compile.
//
test "import attributes node refuses fail the import of the module that has them" {
    var runtime_holder: TestRuntime = undefined;
    try open_test_runtime(&runtime_holder);
    defer close_test_runtime(&runtime_holder);
    const gpa = std.testing.allocator;
    var test_load: TestLoad = .empty;
    defer free_test_load(gpa, &test_load);
    try load_files(gpa, &test_load, "main.js", &attributed_import_files);
    const files = test_load.load_state.files.items;

    var module_diagnostic: ModuleDiagnostic = undefined;
    var plan = try compiler.__compile_load_order(gpa, files, &module_diagnostic);
    defer compiler.free_load_plan(gpa, &plan);
    try expectEqual(@as(usize, 1), plan.failures.len);
    const refused = plan.failures[0];
    try expectEqual(file_index_of(files, "refused.js"), refused.file_index);
    try expectEqual(linker.FailureKind.attributes, refused.kind);
    try expectEqual(file_index_of(files, "data.json"), refused.refused_file_index);
    try expectEqualStrings(compiler.attribute_missing_message, refused.diagnostic.message);

    var typed_count: usize = 0;
    for (files) |file| {
        if (std.mem.eql(u8, file.path, "types.ts")) {
            typed_count += 1;
            if (file.instance) |instance| {
                try expectEqualStrings("\x00a", instance);
            }
        }
    }
    try expectEqual(@as(usize, 2), typed_count);

    const positions = try compiler.__compile_positions(gpa, files.len, &plan);
    defer gpa.free(positions);
    var conditions: std.ArrayList(compiler.LoadCondition) = .empty;
    defer conditions.deinit(gpa);
    const loaded = try compiler.__compile_loaded_modules(gpa, files, refused.file_index, positions, &conditions);
    defer gpa.free(loaded);
    try expectEqualSlices(u32, &.{positions[file_index_of(files, "kept.js")]}, loaded);
    const message = try compiler.__compile_refusal_message(gpa, "/d.json", refused.refusal.?.attributes);
    defer gpa.free(message);
    try expectEqualStrings("\x07\x00\x00\x00/d.json", message);
    try std.testing.checkAllAllocationFailures(gpa, link_failures_example, .{&test_load.load_state});

    _ = try expect_compile_loads(std.testing.io, "main.js", &attributed_import_files, 1);
    try expect_compile_error(
        "main.js",
        &.{
            .{
                .path = "main.js",
                .source = "\nimport data from \"./data.json\"\n",
            },
            .{
                .path = "data.json",
                .source = "1",
            },
        },
        1,
        short_wait,
        error.InvalidProgram,
        .{
            .module_path = "main.js",
            .line = 2,
            .column = 18,
            .message = compiler.attribute_missing_message,
        },
    );
}

//
// Checks a CommonJS TypeScript file imported under several types is one module with the file's code,
// since node's CommonJS loader runs it once, and a module for each type that only gives the exports of
// that one, whether it is imported without a type or not.
//
test "a CommonJS TypeScript file is one module with a namespace for each type" {
    var runtime_holder: TestRuntime = undefined;
    try open_test_runtime(&runtime_holder);
    defer close_test_runtime(&runtime_holder);
    const gpa = std.testing.allocator;
    for ([_][]const u8{
        "import \"./c.cts\" with { type: \"a\" }\nimport \"./c.cts\"\n",
        "import \"./c.cts\" with { type: \"a\" }\nimport \"./c.cts\" with { type: \"b\" }\n",
    }, [_]usize{ 1, 2 }) |source, expected_count| {
        var test_load: TestLoad = .empty;
        defer free_test_load(gpa, &test_load);
        try load_node_files(gpa, &test_load, "main.mjs", &.{
            .{
                .path = "main.mjs",
                .source = source,
            },
            .{
                .path = "c.cts",
                .source = "module.exports = 1\n",
            },
        });
        const files = test_load.load_state.files.items;
        const plain = test_load.load_state.file_indexes.get("c.cts").?;
        try expect(files[plain].module_code.?.lowered.is_commonjs);
        var typed_count: usize = 0;
        for (files) |file| {
            if (file.instance == null) {
                continue;
            }
            typed_count += 1;
            try expect(!file.module_code.?.lowered.is_commonjs);
            try expectEqual(@as(usize, 1), file.imports.items.len);
            try expectEqual(plain, file.imports.items[0].file_index);
        }
        try expectEqual(expected_count, typed_count);
    }
}

//
// Checks a file is a module for each query and fragment an import names it by, that a CommonJS file
// among them holds its code once, and that `require` reads neither, and that an import of a file with
// an extension node knows no format for is refused, though `require` takes one.
//
test "a file is a module for each query and fragment" {
    var runtime_holder: TestRuntime = undefined;
    try open_test_runtime(&runtime_holder);
    defer close_test_runtime(&runtime_holder);
    const gpa = std.testing.allocator;
    // A file URL names a drive on Windows.
    const root = if (module_resolver.on_windows) "C:/w" else "/w";
    var test_load: TestLoad = .empty;
    defer free_test_load(gpa, &test_load);
    try load_node_files(gpa, &test_load, root ++ "/main.mjs", &.{
        .{
            .path = root ++ "/main.mjs",
            .source = "import \"./a.mjs\"\nimport \"./a.mjs?b#c\"\nimport \"./a.mjs?b#c\"\nimport \"./c.cjs#d\"\n" ++
                "import \"./t.ts?e\" with { type: \"f\" }\nimport \"./n.txt\"\nimport \"./gone.txt\"\n",
        },
        .{
            .path = root ++ "/a.mjs",
            .source = "export default 1\n",
        },
        .{
            .path = root ++ "/c.cjs",
            .source = "require('./n.txt')\n",
        },
        .{
            .path = root ++ "/t.ts",
            .source = "export default 1\n",
        },
        .{
            .path = root ++ "/n.txt",
            .source = "module.exports = 1\n",
        },
    });
    const indexes = &test_load.load_state.file_indexes;
    for ([_][]const u8{ root ++ "/a.mjs", root ++ "/a.mjs\x00?b#c", root ++ "/t.ts\x00?e\x00f", root ++ "/c.cjs", root ++ "/n.txt", root ++ "/gone.txt" }) |key| {
        try expect(indexes.contains(key));
    }
    const files = test_load.load_state.files.items;
    const alias = files[indexes.get(root ++ "/c.cjs\x00#d").?];
    try expect(!alias.module_code.?.lowered.is_commonjs);
    try expectEqual(indexes.get(root ++ "/c.cjs").?, alias.imports.items[0].file_index);
    const refused = files[indexes.get(module_resolver.unknown_extension_prefix ++ root ++ "/n.txt").?];
    try expectEqual(compiler.FileOutcome.not_found, refused.outcome);
    try expectEqualStrings(compiler.unknown_extension_message, compiler.__compile_not_found_message(refused.path));
    try expectEqualStrings(compiler.file_not_found_message, compiler.__compile_not_found_message(root ++ "/gone.txt"));
}

//
// Checks a program that may resolve a name as it runs holds the package.json files that its modules
// are found through, as modules only the entry may load, and that another program holds none.
//
test "a program that resolves names holds the package.json files of its modules" {
    var runtime_holder: TestRuntime = undefined;
    try open_test_runtime(&runtime_holder);
    defer close_test_runtime(&runtime_holder);
    const gpa = std.testing.allocator;
    const literal = "require('dep')\n";
    for ([_][]const u8{ literal, literal ++ "require.resolve('dep')\n" }, [_]bool{ false, true }) |source, resolves_names| {
        var test_load: TestLoad = .empty;
        defer free_test_load(gpa, &test_load);
        try load_node_files(gpa, &test_load, "/w/main.cjs", &.{
            .{
                .path = "/w/main.cjs",
                .source = source,
            },
            .{
                .path = "/w/package.json",
                .source = "{}",
            },
            .{
                .path = "/w/node_modules/dep/package.json",
                .source = "{ \"main\": \"dist/a.js\" }",
            },
            .{
                .path = "/w/node_modules/dep/dist/package.json",
                .source = "{ \"type\": \"commonjs\" }",
            },
            .{
                .path = "/w/node_modules/dep/dist/a.js",
                .source = "exports.a = 1\n",
            },
        });
        const files = test_load.load_state.files.items;
        try expectEqual(resolves_names, files[0].module_code.?.lowered.resolves_names);
        for ([_][]const u8{
            "/w/package.json",
            "/w/node_modules/dep/package.json",
            "/w/node_modules/dep/dist/package.json",
        }) |path| {
            const file_index = test_load.load_state.file_indexes.get(path) orelse {
                try expect(!resolves_names);
                continue;
            };
            try expect(resolves_names);
            var is_imported = false;
            for (files[0].imports.items) |import| {
                is_imported = is_imported or (import.file_index == file_index and import.is_dynamic);
            }
            try expect(is_imported);
        }
    }
}

//
// Checks __compile_first_load_error finds the first error in what a module imports statically,
// breadth first, the module's imports before its own syntax error, ignores what it only loads
// with import(), and finds nothing in modules that load.
//
test "__compile_first_load_error finds the first error a module imports statically" {
    var runtime_holder: TestRuntime = undefined;
    try open_test_runtime(&runtime_holder);
    defer close_test_runtime(&runtime_holder);
    const gpa = std.testing.allocator;
    var test_load: TestLoad = .empty;
    defer free_test_load(gpa, &test_load);
    try load_files(gpa, &test_load, "main.js", &.{
        .{
            .path = "main.js",
            .source = "import(\"./a.js\")\nimport(\"./c.js\")\n",
        },
        .{
            .path = "a.js",
            .source = "import \"./b.js\"\nimport(\"./broken.js\")\n",
        },
        .{
            .path = "b.js",
            .source = "import \"./gone.js\";\n@\n",
        },
        .{
            .path = "broken.js",
            .source = "@\n",
        },
        .{
            .path = "c.js",
            .source = "export const c = 1\n",
        },
    });
    const files = test_load.load_state.files.items;
    const is_queued = try gpa.alloc(bool, files.len);
    defer gpa.free(is_queued);
    @memset(is_queued, false);
    const found = (try compiler.__compile_first_load_error(gpa, files, 1, is_queued)).?;
    try expectEqual(file_index_of(files, "b.js"), found.file_index);
    try expectEqual(compiler.LoadErrorKind.resolution, found.kind);
    try expectEqual(@as(u64, 1), found.diagnostic.location.line);
    for (is_queued) |queued| {
        try expect(!queued);
    }
    try expect(try compiler.__compile_first_load_error(
        gpa,
        files,
        file_index_of(files, "c.js"),
        is_queued,
    ) == null);
    try expect(try compiler.__compile_first_load_error(gpa, files, 0, is_queued) == null);
    var module_diagnostic: ModuleDiagnostic = undefined;
    const report = compiler.__compile_report_load_error(&module_diagnostic, found);
    try expectEqual(error.InvalidProgram, report);
    try expectEqual(found.file_index, module_diagnostic.module_index);
    const syntax: compiler.LoadError = .{
        .file_index = 0,
        .diagnostic = found.diagnostic,
        .kind = .syntax,
    };
    try expectEqual(error.InvalidSyntax, compiler.__compile_report_load_error(&module_diagnostic, syntax));
}
