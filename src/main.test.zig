//
// Tests run, the jsn command without the process around it, and its helpers. Each test works in
// its own temporary directory, so tests can run in parallel, and reads what run wrote to standard
// error from a fixed buffer.
//

const std = @import("std");
const builtin = @import("builtin");
const build_options = @import("build_options");
const main_module = @import("main.zig");
const compiler = @import("lib/compiler.zig");
const executable_module = @import("lib/executable.zig");
const runtime_image = @import("lib/runtime-image.zig");
const target_module = @import("lib/target.zig");

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const expectEqualSlices = std.testing.expectEqualSlices;
const expectError = std.testing.expectError;
const Allocator = std.mem.Allocator;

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
// What one call to run gave: its exit code and what it wrote to standard output and standard
// error.
//
const RunResult = struct {
    exit_code: u8,
    stdout_buffer: [1024]u8,
    stdout_length: u32,
    stderr_buffer: [1024]u8,
    stderr_length: u32,
};

//
// Returns the part of the buffer run wrote to standard output.
//
fn stdout_text(run_result: *const RunResult) []const u8 {
    return run_result.stdout_buffer[0..run_result.stdout_length];
}

//
// Returns the part of the buffer run wrote to standard error.
//
fn stderr_text(run_result: *const RunResult) []const u8 {
    return run_result.stderr_buffer[0..run_result.stderr_length];
}

//
// The runtime library files build.zig built, at the paths it gives the tests, which run reads
// as the compiler reads the files beside it.
//
const runtime_library_paths: main_module.RuntimeLibraryPaths = .{
    .x86_64 = build_options.runtime_library_x86_64_path,
    .aarch64 = build_options.runtime_library_aarch64_path,
};

//
// Calls run with `arguments` in `directory`, capturing standard output and standard error.
//
fn run_in(directory: std.Io.Dir, arguments: []const [:0]const u8) !RunResult {
    return run_with_runtime_library_paths(directory, &runtime_library_paths, arguments);
}

//
// Calls run with `arguments` in `directory` and the runtime library files at
// `library_paths`, capturing standard output and standard error.
//
fn run_with_runtime_library_paths(
    directory: std.Io.Dir,
    library_paths: *const main_module.RuntimeLibraryPaths,
    arguments: []const [:0]const u8,
) !RunResult {
    var result: RunResult = undefined;
    var stdout: std.Io.Writer = .fixed(&result.stdout_buffer);
    var stderr: std.Io.Writer = .fixed(&result.stderr_buffer);
    result.exit_code = try main_module.run(
        std.testing.io,
        std.testing.allocator,
        directory,
        library_paths,
        arguments,
        &stdout,
        &stderr,
    );
    result.stdout_length = @intCast(stdout.end);
    result.stderr_length = @intCast(stderr.end);
    return result;
}

//
// Returns the file opener run gives the compiler, opening files through `disk_file_opener`.
//
fn disk_file_opener_of(disk_file_opener: *const main_module.RunDiskFileOpener) compiler.FileOpener {
    return .{
        .context = disk_file_opener,
        .open_file = main_module.__run_open_file_callback,
        .close_file = main_module.__run_close_file_callback,
    };
}

//
// Reads the file at `path` in `directory`, owned by the caller.
//
fn read_file(directory: std.Io.Dir, path: []const u8) ![]u8 {
    return directory.readFileAlloc(std.testing.io, path, std.testing.allocator, .unlimited);
}

//
// Writes `executable` into the Allocating writer `context` points at, as the ExecutableOutput of
// a compile whose bytes a test compares.
//
fn write_to_memory(
    context: *anyopaque,
    executable: *const executable_module.Executable,
) compiler.OutputError!void {
    const memory: *std.Io.Writer.Allocating = @ptrCast(@alignCast(context));
    executable_module.write_executable(executable, &memory.writer) catch {
        return error.OutputFailed;
    };
}

//
// Checks run compiles the example into an executable file with the bytes compile gives.
//
test "run writes the executable" {
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.writeFile(std.testing.io, .{
        .sub_path = "hello.js",
        .data = hello_source,
    });

    const result = try run_in(temporary.dir, &.{ "jsn", "hello.js", "hello" });
    try expectEqual(0, result.exit_code);
    try expectEqualStrings("", stderr_text(&result));

    const written = try read_file(temporary.dir, "hello");
    defer std.testing.allocator.free(written);
    const disk_file_opener: main_module.RunDiskFileOpener = .{
        .io = std.testing.io,
        .directory = temporary.dir,
    };
    var image: runtime_image.RuntimeImage = undefined;
    var library_path: []const u8 = build_options.runtime_library_x86_64_path;
    if (target_module.target_processor(target_module.host_target) == .aarch64) {
        library_path = build_options.runtime_library_aarch64_path;
    }
    const image_bytes = try std.Io.Dir.cwd().readFileAlloc(
        std.testing.io,
        library_path,
        std.testing.allocator,
        .unlimited,
    );
    defer std.testing.allocator.free(image_bytes);
    try runtime_image.read_runtime_image(std.testing.allocator, image_bytes, &image);
    defer runtime_image.free_runtime_image(std.testing.allocator, &image);
    var expected: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer expected.deinit();
    var base_buffer: [std.fs.max_path_bytes]u8 = undefined;
    var error_report: compiler.ErrorReport = undefined;
    try compiler.compile(
        std.testing.allocator,
        std.testing.io,
        "hello.js",
        disk_file_opener_of(&disk_file_opener),
        .{
            .runtime = &image,
            .module_rules = .node,
            .base_directory = main_module.base_directory_of(std.testing.io, temporary.dir, &base_buffer),
        },
        .{
            .context = &expected,
            .write_executable = write_to_memory,
        },
        &error_report,
    );
    try expectEqualSlices(u8, expected.written(), written);

    //
    // Windows has no permission to execute a file: it runs a file by its name.
    //
    if (builtin.os.tag != .windows) {
        const stat = try temporary.dir.statFile(std.testing.io, "hello", .{});
        const owner_execute = 0o100;
        try expectEqual(owner_execute, stat.permissions.toMode() & owner_execute);
    }
}

//
// Checks the x86_64 runtime library file holds Zig's stack probe routine, the code a
// function with a frame of a page or more calls to touch each page of its frame in
// order as it reserves it. Windows commits a stack one guard page at a time, so a
// runtime frame reserved in one subtraction and first touched near its bottom, as the
// 64 KiB copy buffers of node:fs and node:zlib are, would jump over the guard page
// and fault instead of growing the stack. build.zig builds the x86_64 image with
// stack checking, which is what puts the routine in it; the bytes are the routine's
// instructions, from compiler_rt's stack_probe.zig.
//
test "the x86_64 runtime library probes large stack frames" {
    const image_bytes = try std.Io.Dir.cwd().readFileAlloc(
        std.testing.io,
        build_options.runtime_library_x86_64_path,
        std.testing.allocator,
        .unlimited,
    );
    defer std.testing.allocator.free(image_bytes);
    const probe_routine = "\x51\x48\x89\xc1\x48\x81\xf9\x00\x10\x00\x00\x72\x1c" ++
        "\x48\x81\xec\x00\x10\x00\x00\x83\x4c\x24\x10\x00" ++
        "\x48\x81\xe9\x00\x10\x00\x00\x48\x81\xf9\x00\x10\x00\x00\x77\xe4" ++
        "\x48\x29\xcc\x83\x4c\x24\x10\x00\x48\x01\xc4\x59\xc3";
    try expect(std.mem.indexOf(u8, image_bytes, probe_routine) != null);
}

//
// Checks run with --timings writes the executable, then prints the time of every stage and the
// total on standard error.
//
test "run prints the time of each stage with --timings" {
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.writeFile(std.testing.io, .{
        .sub_path = "hello.js",
        .data = hello_source,
    });

    const result = try run_in(temporary.dir, &.{ "jsn", "--timings", "hello.js", "hello" });
    try expectEqual(0, result.exit_code);
    const written = try read_file(temporary.dir, "hello");
    defer std.testing.allocator.free(written);
    try expect(written.len > 0);

    var lines = std.mem.splitScalar(u8, stderr_text(&result), '\n');
    const first_line = try std.fmt.allocPrint(
        std.testing.allocator,
        "Timings in seconds, compiling for {s}:",
        .{target_module.target_name(target_module.host_target)},
    );
    defer std.testing.allocator.free(first_line);
    try expectEqualStrings(first_line, lines.next().?);
    const names = [_][]const u8{
        "load",
        "resolve",
        "layout",
        "generate",
        "free",
        "write",
        "total",
    };
    for (names) |name| {
        const line = lines.next().?;
        var words = std.mem.splitScalar(u8, line, ' ');
        try expectEqualStrings(name, words.next().?);
        const seconds = try std.fmt.parseFloat(f64, words.next().?);
        try expect(seconds >= 0);
        try expectEqual(null, words.next());
    }
    try expectEqualStrings("", lines.next().?);
    try expectEqual(null, lines.next());
}

//
// Writes a program of two modules into `directory`: app/main.js imports greet from
// app/lib/greet.js, so run has to open an imported file from a subdirectory.
//
fn write_imports_program(directory: std.Io.Dir) !void {
    try directory.createDirPath(std.testing.io, "app/lib");
    try directory.writeFile(std.testing.io, .{
        .sub_path = "app/main.js",
        .data = "import { greet } from \"./lib/greet.js\"\nfunction main() { greet() }\nmain()\n",
    });
    try directory.writeFile(std.testing.io, .{
        .sub_path = "app/lib/greet.js",
        .data = "export function greet() {\n  console.log(\"Hello\")\n}\n",
    });
}

//
// Checks run opens the modules the entry file imports from disk and writes the same executable
// whatever `--parallel` count it is given.
//
test "run compiles a program with an imported module" {
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try write_imports_program(temporary.dir);

    const result = try run_in(temporary.dir, &.{ "jsn", "app/main.js", "greet" });
    try expectEqual(0, result.exit_code);
    try expectEqualStrings("", stderr_text(&result));
    const written = try read_file(temporary.dir, "greet");
    defer std.testing.allocator.free(written);
    try expect(std.mem.indexOf(u8, written, "Hello") != null);

    const counts = [_][:0]const u8{ "1", "256" };
    for (counts) |count| {
        const parallel_result = try run_in(
            temporary.dir,
            &.{ "jsn", "--parallel", count, "app/main.js", "parallel" },
        );
        try expectEqual(0, parallel_result.exit_code);
        const parallel_written = try read_file(temporary.dir, "parallel");
        defer std.testing.allocator.free(parallel_written);
        try expectEqualSlices(u8, written, parallel_written);
    }
}

//
// Checks run compiles a source file many times larger than the compiler's read buffer, which it
// streams a buffer at a time.
//
test "run compiles a source file larger than its read buffer" {
    const gpa = std.testing.allocator;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const padding_size = 16 * compiler.read_buffer_size;
    const source = try gpa.alloc(u8, padding_size + hello_source.len);
    defer gpa.free(source);
    @memset(source[0..padding_size], '\n');
    @memcpy(source[padding_size..], hello_source);
    try temporary.dir.writeFile(std.testing.io, .{
        .sub_path = "large.js",
        .data = source,
    });

    const result = try run_in(temporary.dir, &.{ "jsn", "large.js", "large" });
    try expectEqual(0, result.exit_code);
    const written = try read_file(temporary.dir, "large");
    defer gpa.free(written);
    try expect(std.mem.indexOf(u8, written, "Hello, world!") != null);
}

//
// Checks run reports an error in an imported module with that module's path, line and column.
//
test "run reports an error in an imported module" {
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.createDirPath(std.testing.io, "app");
    try temporary.dir.writeFile(std.testing.io, .{
        .sub_path = "app/main.js",
        .data = "import { b } from \"./b.js\"\nfunction main() { b() }\nmain()\n",
    });
    try temporary.dir.writeFile(std.testing.io, .{
        .sub_path = "app/b.js",
        .data = "function b() {}\n",
    });

    const result = try run_in(temporary.dir, &.{ "jsn", "app/main.js", "out" });
    try expectEqual(1, result.exit_code);
    try expectEqualStrings(
        "app/main.js:1:10: The requested module does not provide an export with this name.\n",
        stderr_text(&result),
    );
}

//
// Checks run reports an imported file that does not exist at the module path in the import.
//
test "run reports a missing imported file" {
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.writeFile(std.testing.io, .{
        .sub_path = "main.js",
        .data = "import { b } from \"./b.js\"\nfunction main() { b() }\nmain()\n",
    });

    const result = try run_in(temporary.dir, &.{ "jsn", "main.js", "out" });
    try expectEqual(1, result.exit_code);
    try expectEqualStrings(
        "main.js:1:19: No file exists at this module path. " ++
            "Check the path against the files beside this module.\n",
        stderr_text(&result),
    );
}

//
// Checks run prints the usage and returns 2 for a command line it cannot read.
//
test "run prints the usage for the wrong arguments" {
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();

    const too_few = try run_in(temporary.dir, &.{"jsn"});
    try expectEqual(2, too_few.exit_code);
    try expectEqualStrings(
        "Usage: jsn [--parallel <count>] [--target <target>] [--timings] <source.js> " ++
            "<executable>\n" ++
            "       jsn --parse <source.js>\n" ++
            "Compiles the JavaScript program whose entry module is <source.js> into the " ++
            "executable\n<executable>, or with --parse prints the syntax tree of " ++
            "<source.js>.\n" ++
            "<target> is the platform to write it for: x86_64-linux, aarch64-linux, " ++
            "x86_64-macos,\naarch64-macos or x86_64-windows. The default is " ++
            "the platform jsn runs on.\n" ++
            "--timings prints how long each stage of the compile took on standard error.\n",
        stderr_text(&too_few),
    );
    try expectEqualStrings("", stdout_text(&too_few));

    const parse_with_options = try run_in(
        temporary.dir,
        &.{ "jsn", "--parse", "a.js", "--parallel", "2" },
    );
    try expectEqual(2, parse_with_options.exit_code);

    const too_many = try run_in(temporary.dir, &.{ "jsn", "a", "b", "c" });
    try expectEqual(2, too_many.exit_code);
    try expectEqualStrings(main_module.usage_text, stderr_text(&too_many));
}

//
// Checks run reports a `--parallel` count that is not a whole number from 1 to the limit, then
// prints the usage and returns 2.
//
test "run reports a wrong --parallel count" {
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();

    const result = try run_in(temporary.dir, &.{ "jsn", "--parallel", "0", "a.js", "a" });
    try expectEqual(2, result.exit_code);
    try expectEqualStrings(
        "jsn: '--parallel' takes a whole number from 1 to 256.\n" ++ main_module.usage_text,
        stderr_text(&result),
    );
}

//
// Checks run reports a `--target` it does not know, then prints the usage and returns 2.
//
test "run reports a wrong --target" {
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();

    const result = try run_in(temporary.dir, &.{ "jsn", "--target", "x86_64-plan9", "a.js", "a" });
    try expectEqual(2, result.exit_code);
    try expectEqualStrings(
        "jsn: '--target' takes one of the targets below.\n" ++ main_module.usage_text,
        stderr_text(&result),
    );
}

//
// Checks run writes the executable for the platform `--target` names, whatever platform it runs
// on.
//
test "run writes the executable for the --target platform" {
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.writeFile(std.testing.io, .{
        .sub_path = "hello.js",
        .data = hello_source,
    });

    const result = try run_in(
        temporary.dir,
        &.{ "jsn", "--target", "aarch64-linux", "--parallel", "2", "hello.js", "hello" },
    );
    try expectEqual(0, result.exit_code);
    try expectEqualStrings("", stderr_text(&result));
    const written = try read_file(temporary.dir, "hello");
    defer std.testing.allocator.free(written);
    try expect(std.mem.startsWith(u8, written, std.elf.MAGIC));
    const machine = std.mem.readInt(u16, written[18..20], .little);
    try expectEqual(@intFromEnum(std.elf.EM.AARCH64), machine);
}

//
// Checks run reports an entry file that does not exist and one it cannot read, a directory.
//
test "run reports an entry file it cannot read" {
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.createDirPath(std.testing.io, "folder.js");

    const missing = try run_in(temporary.dir, &.{ "jsn", "missing.js", "out" });
    try expectEqual(1, missing.exit_code);
    try expectEqualStrings(
        "jsn: Cannot read 'missing.js': FileNotFound. " ++
            "Check that the file exists and can be read.\n",
        stderr_text(&missing),
    );

    const folder = try run_in(temporary.dir, &.{ "jsn", "folder.js", "out" });
    try expectEqual(1, folder.exit_code);
    try expectEqualStrings(
        "jsn: Cannot read 'folder.js': FileUnreadable. " ++
            "Check that the file exists and can be read.\n",
        stderr_text(&folder),
    );
}

//
// Checks run reports a syntax error with the file, line and column, and writes no executable.
//
test "run reports a syntax error with its line and column" {
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.writeFile(std.testing.io, .{
        .sub_path = "bad.js",
        .data = "function main() {\n  console.log(@)\n}\nmain()\n",
    });

    const result = try run_in(temporary.dir, &.{ "jsn", "bad.js", "out" });
    try expectEqual(1, result.exit_code);
    try expectEqualStrings(
        "bad.js:2:15: This character starts no token of the language.\n",
        stderr_text(&result),
    );
    try expectError(error.FileNotFound, temporary.dir.statFile(std.testing.io, "out", .{}));
}

//
// Checks run reports an executable path in a directory that does not exist.
//
test "run reports an executable it cannot write" {
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.writeFile(std.testing.io, .{
        .sub_path = "hello.js",
        .data = hello_source,
    });

    const result = try run_in(temporary.dir, &.{ "jsn", "hello.js", "missing/hello" });
    try expectEqual(1, result.exit_code);
    try expectEqualStrings(
        "jsn: Cannot write 'missing/hello': FileNotFound. " ++
            "Check that its directory exists and can be written.\n",
        stderr_text(&result),
    );
}

//
// Checks run with --parse prints the syntax tree of the file to standard output, prints a syntax
// error with its file, line and column, and reports a file it cannot find.
//
test "run prints the syntax tree with --parse" {
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.writeFile(std.testing.io, .{
        .sub_path = "a.js",
        .data = "let a = 1;\n",
    });
    try temporary.dir.writeFile(std.testing.io, .{
        .sub_path = "bad.js",
        .data = "let a = 1;\nlet = ;\n",
    });

    const result = try run_in(temporary.dir, &.{ "jsn", "--parse", "a.js" });
    try expectEqual(0, result.exit_code);
    try expectEqualStrings(a_tree, stdout_text(&result));
    try expectEqualStrings("", stderr_text(&result));

    const bad = try run_in(temporary.dir, &.{ "jsn", "--parse", "bad.js" });
    try expectEqual(1, bad.exit_code);
    try expectEqualStrings(bad_error, stderr_text(&bad));

    const missing = try run_in(temporary.dir, &.{ "jsn", "--parse", "missing.js" });
    try expectEqual(1, missing.exit_code);
    try expectEqualStrings(
        "jsn: Cannot read 'missing.js': FileNotFound. " ++
            "Check that the file exists and can be read.\n",
        stderr_text(&missing),
    );
}

//
// The tree jsn --parse prints for `let a = 1;`, in the format acorn's tree gives too.
//
const a_tree =
    \\Program
    \\  body:
    \\    VariableDeclaration kind=let
    \\      declarations:
    \\        VariableDeclarator
    \\          id: Identifier a
    \\          init: Literal 1
    \\
;

//
// The error jsn --parse prints for bad.js, whose second line breaks the grammar.
//
const bad_error = "bad.js:2:5: Expected a name here.\n";

//
// Calls __run_print_syntax_tree on `path` in `directory`, writing the tree to `stdout`, and
// returns its exit code and what it wrote to standard error in `stderr_buffer`.
//
fn print_syntax_tree(
    gpa: Allocator,
    directory: std.Io.Dir,
    path: []const u8,
    stdout: *std.Io.Writer,
    stderr: *std.Io.Writer,
) !u8 {
    const disk_file_opener: main_module.RunDiskFileOpener = .{
        .io = std.testing.io,
        .directory = directory,
    };
    return main_module.__run_print_syntax_tree(gpa, &disk_file_opener, path, stdout, stderr);
}

//
// Checks __run_print_syntax_tree prints the tree, reports each way the file can fail to open or
// read, reports a syntax error, and returns error.WriteFailed when standard output fails.
//
test "__run_print_syntax_tree prints the tree or reports why it cannot" {
    const gpa = std.testing.allocator;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.writeFile(std.testing.io, .{
        .sub_path = "a.js",
        .data = "let a = 1;\n",
    });
    try temporary.dir.writeFile(std.testing.io, .{
        .sub_path = "bad.js",
        .data = "let a = 1;\nlet = ;\n",
    });

    var stdout_buffer: [1024]u8 = undefined;
    var stdout: std.Io.Writer = .fixed(&stdout_buffer);
    var stderr_buffer: [512]u8 = undefined;
    var stderr: std.Io.Writer = .fixed(&stderr_buffer);
    try expectEqual(0, try print_syntax_tree(gpa, temporary.dir, "a.js", &stdout, &stderr));
    try expectEqualStrings(a_tree, stdout.buffered());

    stdout = .fixed(&stdout_buffer);
    try expectEqual(1, try print_syntax_tree(gpa, temporary.dir, "bad.js", &stdout, &stderr));
    try expectEqualStrings(bad_error, stderr.buffered());

    stderr = .fixed(&stderr_buffer);
    try expectEqual(1, try print_syntax_tree(gpa, temporary.dir, "x\x00.js", &stdout, &stderr));
    try expectEqualStrings(
        "jsn: Cannot read 'x\x00.js': FileUnreadable. " ++
            "Check that the file exists and can be read.\n",
        stderr.buffered(),
    );

    //
    // Linux opens /proc/self/mem, and its first page is never mapped, so the first read fails.
    //
    if (builtin.os.tag == .linux) {
        stderr = .fixed(&stderr_buffer);
        const path = "/proc/self/mem";
        try expectEqual(1, try print_syntax_tree(gpa, temporary.dir, path, &stdout, &stderr));
        try expectEqualStrings(
            "jsn: Cannot read '/proc/self/mem': FileUnreadable. " ++
                "Check that the file exists and can be read.\n",
            stderr.buffered(),
        );
    }

    var small_buffer: [4]u8 = undefined;
    var small_stdout: std.Io.Writer = .fixed(&small_buffer);
    try expectError(
        error.WriteFailed,
        print_syntax_tree(gpa, temporary.dir, "a.js", &small_stdout, &stderr),
    );
}

//
// Calls __run_print_syntax_tree on a.js in `directory` with the allocator
// checkAllAllocationFailures gives.
//
fn print_syntax_tree_example(gpa: Allocator, directory: std.Io.Dir) !void {
    var stdout_buffer: [1024]u8 = undefined;
    var stdout: std.Io.Writer = .fixed(&stdout_buffer);
    var stderr_buffer: [512]u8 = undefined;
    var stderr: std.Io.Writer = .fixed(&stderr_buffer);
    const exit_code = try print_syntax_tree(gpa, directory, "a.js", &stdout, &stderr);
    try expectEqual(0, exit_code);
}

//
// Checks __run_print_syntax_tree returns OutOfMemory and leaks nothing when an allocation fails.
//
test "__run_print_syntax_tree frees everything when an allocation fails" {
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.writeFile(std.testing.io, .{
        .sub_path = "a.js",
        .data = "let a = [1, 2];\n",
    });
    try std.testing.checkAllAllocationFailures(
        std.testing.allocator,
        print_syntax_tree_example,
        .{temporary.dir},
    );
}

//
// Calls run on the program in app/main.js with one worker and the allocator
// checkAllAllocationFailures gives. One worker runs no task, because that allocator is not safe
// to share between threads.
//
fn run_example(gpa: Allocator, directory: std.Io.Dir) !void {
    var stdout_buffer: [16]u8 = undefined;
    var stdout: std.Io.Writer = .fixed(&stdout_buffer);
    var stderr_buffer: [512]u8 = undefined;
    var stderr: std.Io.Writer = .fixed(&stderr_buffer);
    const exit_code = try main_module.run(
        std.testing.io,
        gpa,
        directory,
        &runtime_library_paths,
        &.{ "jsn", "--parallel", "1", "app/main.js", "greet" },
        &stdout,
        &stderr,
    );
    try expectEqual(0, exit_code);
}

//
// Checks run leaks no memory when any of its allocations fails.
//
test "run frees everything when an allocation fails" {
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try write_imports_program(temporary.dir);

    try std.testing.checkAllAllocationFailures(
        std.testing.allocator,
        run_example,
        .{temporary.dir},
    );
}

//
// Checks __run_report_entry_file prints the path and the reason.
//
test "__run_report_entry_file prints the path and the reason" {
    var buffer: [256]u8 = undefined;
    var stderr: std.Io.Writer = .fixed(&buffer);
    try main_module.__run_report_entry_file(&stderr, "a.js", "FileNotFound");
    try expectEqualStrings(
        "jsn: Cannot read 'a.js': FileNotFound. Check that the file exists and can be read.\n",
        stderr.buffered(),
    );
}

//
// Returns the absolute path of `name` in `directory`, owned by the caller, so a test can give
// run a runtime library path on disk.
//
fn temporary_file_path(directory: std.Io.Dir, name: []const u8) ![]u8 {
    var buffer: [std.fs.max_path_bytes]u8 = undefined;
    const length = try directory.realPath(std.testing.io, &buffer);
    return std.fs.path.join(std.testing.allocator, &.{
        buffer[0..length],
        name,
    });
}

//
// Checks runtime_library_file_name names each processor's library file as zig build installs
// it.
//
test "runtime_library_file_name names each processor's library file" {
    try expectEqualStrings("jsn-runtime-x86_64", main_module.runtime_library_file_name(.x86_64));
    try expectEqualStrings(
        "jsn-runtime-aarch64",
        main_module.runtime_library_file_name(.aarch64),
    );
}

//
// Checks __run_runtime_library_path_in puts the library file in the lib folder beside the bin
// folder the compiler is in.
//
test "__run_runtime_library_path_in names the lib folder beside the compiler" {
    const path = try main_module.__run_runtime_library_path_in(
        std.testing.allocator,
        "/opt/jsn/bin",
        .aarch64,
    );
    defer std.testing.allocator.free(path);
    try expect(std.mem.startsWith(u8, path, "/opt/jsn/bin"));
    try expect(std.mem.endsWith(u8, path, "jsn-runtime-aarch64"));
    try expect(std.mem.indexOf(u8, path, "lib") != null);
    try expect(std.mem.indexOf(u8, path, "..") != null);
}

//
// Calls __run_runtime_library_path_in with the allocator checkAllAllocationFailures gives.
//
fn runtime_library_path_in_example(gpa: Allocator) !void {
    const path = try main_module.__run_runtime_library_path_in(gpa, "/opt/jsn/bin", .x86_64);
    defer gpa.free(path);
    try expect(std.mem.endsWith(u8, path, "jsn-runtime-x86_64"));
}

//
// Checks __run_runtime_library_path_in leaks no memory when an allocation fails.
//
test "__run_runtime_library_path_in frees everything when an allocation fails" {
    try std.testing.checkAllAllocationFailures(
        std.testing.allocator,
        runtime_library_path_in_example,
        .{},
    );
}

//
// Checks __run_runtime_library_path gives back a copy of an explicit path, and resolves a null
// path to the lib folder beside this executable, whatever the working directory is.
//
test "__run_runtime_library_path copies an explicit path and resolves a null path" {
    const explicit = try main_module.__run_runtime_library_path(
        std.testing.allocator,
        std.testing.io,
        "elsewhere/jsn-runtime-x86_64",
        .x86_64,
    );
    defer std.testing.allocator.free(explicit);
    try expectEqualStrings("elsewhere/jsn-runtime-x86_64", explicit);

    const resolved = try main_module.__run_runtime_library_path(
        std.testing.allocator,
        std.testing.io,
        null,
        .aarch64,
    );
    defer std.testing.allocator.free(resolved);
    try expect(std.fs.path.isAbsolute(resolved));
    try expect(std.mem.endsWith(u8, resolved, "jsn-runtime-aarch64"));
    try expect(std.mem.indexOf(u8, resolved, "lib") != null);
}

//
// Checks __run_read_runtime_library reads a file's bytes and reports a missing file.
//
test "__run_read_runtime_library reads the file and reports a missing one" {
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.writeFile(std.testing.io, .{
        .sub_path = "jsn-runtime-x86_64",
        .data = "library bytes",
    });
    const path = try temporary_file_path(temporary.dir, "jsn-runtime-x86_64");
    defer std.testing.allocator.free(path);
    const bytes = try main_module.__run_read_runtime_library(
        std.testing.allocator,
        std.testing.io,
        path,
    );
    defer std.testing.allocator.free(bytes);
    try expectEqualStrings("library bytes", bytes);

    const missing_path = try temporary_file_path(temporary.dir, "jsn-runtime-aarch64");
    defer std.testing.allocator.free(missing_path);
    try expectError(
        error.FileNotFound,
        main_module.__run_read_runtime_library(std.testing.allocator, std.testing.io, missing_path),
    );
}

//
// Checks __run_read_runtime_library leaves an ELF image's machine code unread and reads the rest:
// a header, one program header for a code segment at 128 to 160, and bytes around it.
//
test "__run_read_runtime_library leaves the machine code to be copied from the file" {
    var file_bytes: [192]u8 = @splat(0x11);
    var header = std.mem.zeroes(std.elf.Elf64.Ehdr);
    @memcpy(header.ident[0..4], std.elf.MAGIC);
    header.ident[std.elf.EI.CLASS] = std.elf.ELFCLASS64;
    header.phoff = 64;
    header.phentsize = @sizeOf(std.elf.Elf64.Phdr);
    header.phnum = 1;
    @memcpy(file_bytes[0..64], std.mem.asBytes(&header));
    var program = std.mem.zeroes(std.elf.Elf64.Phdr);
    program.type = .LOAD;
    program.flags.X = true;
    program.offset = 128;
    program.filesz = 32;
    @memcpy(file_bytes[64..][0..@sizeOf(std.elf.Elf64.Phdr)], std.mem.asBytes(&program));
    @memset(file_bytes[128..160], 0x22);

    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.writeFile(std.testing.io, .{ .sub_path = "jsn-runtime-x86_64", .data = &file_bytes });
    const path = try temporary_file_path(temporary.dir, "jsn-runtime-x86_64");
    defer std.testing.allocator.free(path);
    const bytes = try main_module.__run_read_runtime_library(std.testing.allocator, std.testing.io, path);
    defer std.testing.allocator.free(bytes);
    try expectEqual(@as(usize, 192), bytes.len);
    try expectEqualSlices(u8, file_bytes[0..128], bytes[0..128]);
    try expectEqualSlices(u8, file_bytes[160..], bytes[160..]);
    try expect(std.mem.indexOfScalar(u8, bytes[128..160], 0x22) == null or bytes[128] != 0x22);

    // The source reads the code from the file, and a read past its end fails.
    const file = try std.Io.Dir.cwd().openFile(std.testing.io, path, .{});
    defer file.close(std.testing.io);
    var library: main_module.RuntimeLibrarySource = .{ .io = std.testing.io, .file = file };
    var code: [32]u8 = undefined;
    try expect(main_module.__run_read_library_at(&library, 128, &code));
    try expectEqualSlices(u8, file_bytes[128..160], &code);
    try expect(!main_module.__run_read_library_at(&library, 180, &code));
}

//
// Calls __run_read_runtime_library on the file at `path` with the allocator
// checkAllAllocationFailures gives.
//
fn read_runtime_library_example(gpa: Allocator, path: []const u8) !void {
    const bytes = try main_module.__run_read_runtime_library(gpa, std.testing.io, path);
    defer gpa.free(bytes);
    try expectEqualStrings("library bytes", bytes);
}

//
// Checks __run_read_runtime_library leaks no memory when an allocation fails.
//
test "__run_read_runtime_library frees everything when an allocation fails" {
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.writeFile(std.testing.io, .{
        .sub_path = "jsn-runtime-x86_64",
        .data = "library bytes",
    });
    const path = try temporary_file_path(temporary.dir, "jsn-runtime-x86_64");
    defer std.testing.allocator.free(path);
    try std.testing.checkAllAllocationFailures(
        std.testing.allocator,
        read_runtime_library_example,
        .{path},
    );
}

//
// Checks __run_report_runtime_library_unreadable prints the path, the reason and where the
// file belongs.
//
test "__run_report_runtime_library_unreadable prints the path and the remedy" {
    var buffer: [512]u8 = undefined;
    var stderr: std.Io.Writer = .fixed(&buffer);
    try main_module.__run_report_runtime_library_unreadable(
        &stderr,
        "/opt/jsn/lib/jsn-runtime-x86_64",
        "FileNotFound",
    );
    try expectEqualStrings(
        "jsn: Cannot read the runtime library '/opt/jsn/lib/jsn-runtime-x86_64': " ++
            "FileNotFound. The runtime library files belong in the lib folder beside the " ++
            "bin folder jsn is in; check that the file exists and can be read, or rebuild " ++
            "jsn with zig build.\n",
        stderr.buffered(),
    );
}

//
// Checks __run_report_runtime_library_invalid prints the path and the processor it must be a
// library for.
//
test "__run_report_runtime_library_invalid prints the path and the processor" {
    var buffer: [512]u8 = undefined;
    var stderr: std.Io.Writer = .fixed(&buffer);
    try main_module.__run_report_runtime_library_invalid(
        &stderr,
        "/opt/jsn/lib/jsn-runtime-aarch64",
        .aarch64,
    );
    try expectEqualStrings(
        "jsn: The runtime library '/opt/jsn/lib/jsn-runtime-aarch64' is not a runtime " ++
            "library for aarch64. Rebuild jsn with zig build, which writes the runtime " ++
            "library files beside the compiler.\n",
        stderr.buffered(),
    );
}

//
// Checks run stops with a clear error naming the path when the runtime library file for the
// target processor is missing, and writes no executable: the compiler holds no runtime to
// fall back to.
//
test "run reports a missing runtime library file" {
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.writeFile(std.testing.io, .{
        .sub_path = "hello.js",
        .data = hello_source,
    });
    const missing_paths: main_module.RuntimeLibraryPaths = .{
        .x86_64 = "no-such-lib/jsn-runtime-x86_64",
        .aarch64 = "no-such-lib/jsn-runtime-aarch64",
    };
    const result = try run_with_runtime_library_paths(
        temporary.dir,
        &missing_paths,
        &.{ "jsn", "hello.js", "hello" },
    );
    try expectEqual(1, result.exit_code);
    const processor = target_module.target_processor(target_module.host_target);
    const expected = try std.fmt.allocPrint(
        std.testing.allocator,
        "jsn: Cannot read the runtime library 'no-such-lib/jsn-runtime-{s}': FileNotFound. " ++
            "The runtime library files belong in the lib folder beside the bin folder jsn " ++
            "is in; check that the file exists and can be read, or rebuild jsn with " ++
            "zig build.\n",
        .{@tagName(processor)},
    );
    defer std.testing.allocator.free(expected);
    try expectEqualStrings(expected, stderr_text(&result));
    try expectEqualStrings("", stdout_text(&result));
    try expectError(
        error.FileNotFound,
        temporary.dir.statFile(std.testing.io, "hello", .{}),
    );
}

//
// Checks run stops with a clear error when the runtime library file holds no runtime library,
// and when it holds the other processor's library.
//
test "run reports a runtime library file that is not the target processor's" {
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.writeFile(std.testing.io, .{
        .sub_path = "hello.js",
        .data = hello_source,
    });
    try temporary.dir.writeFile(std.testing.io, .{
        .sub_path = "jsn-runtime-library",
        .data = "not a runtime library",
    });
    const invalid_path = try temporary_file_path(temporary.dir, "jsn-runtime-library");
    defer std.testing.allocator.free(invalid_path);
    const invalid_paths: main_module.RuntimeLibraryPaths = .{
        .x86_64 = invalid_path,
        .aarch64 = invalid_path,
    };
    const invalid_result = try run_with_runtime_library_paths(
        temporary.dir,
        &invalid_paths,
        &.{ "jsn", "hello.js", "hello" },
    );
    try expectEqual(1, invalid_result.exit_code);
    const processor = target_module.target_processor(target_module.host_target);
    const expected = try std.fmt.allocPrint(
        std.testing.allocator,
        "jsn: The runtime library '{s}' is not a runtime library for {s}. Rebuild jsn " ++
            "with zig build, which writes the runtime library files beside the compiler.\n",
        .{
            invalid_path,
            @tagName(processor),
        },
    );
    defer std.testing.allocator.free(expected);
    try expectEqualStrings(expected, stderr_text(&invalid_result));

    var other_library_path: []const u8 = build_options.runtime_library_aarch64_path;
    if (processor == .aarch64) {
        other_library_path = build_options.runtime_library_x86_64_path;
    }
    const other_paths: main_module.RuntimeLibraryPaths = .{
        .x86_64 = other_library_path,
        .aarch64 = other_library_path,
    };
    const other_result = try run_with_runtime_library_paths(
        temporary.dir,
        &other_paths,
        &.{ "jsn", "hello.js", "hello" },
    );
    try expectEqual(1, other_result.exit_code);
    const other_expected = try std.fmt.allocPrint(
        std.testing.allocator,
        "jsn: The runtime library '{s}' is not a runtime library for {s}. Rebuild jsn " ++
            "with zig build, which writes the runtime library files beside the compiler.\n",
        .{
            other_library_path,
            @tagName(processor),
        },
    );
    defer std.testing.allocator.free(other_expected);
    try expectEqualStrings(other_expected, stderr_text(&other_result));
}

//
// Calls __run_parse_arguments on `arguments`.
//
fn parse_arguments(
    arguments: []const [:0]const u8,
) main_module.ArgumentError!main_module.RunArguments {
    var run_arguments: main_module.RunArguments = undefined;
    try main_module.__run_parse_arguments(arguments, &run_arguments);
    return run_arguments;
}

//
// Checks __run_parse_arguments reads two paths with the default count, and `--parallel` with a
// count before them.
//
test "__run_parse_arguments reads the paths and the count" {
    const plain = try parse_arguments(&.{ "jsn", "a.js", "a" });
    try expectEqualStrings("a.js", plain.source_path);
    try expectEqualStrings("a", plain.executable_path);
    try expectEqual(compiler.parallel_default, plain.parallel);

    try expectEqual(target_module.host_target, plain.target);

    const parallel = try parse_arguments(&.{ "jsn", "--parallel", "4", "b.js", "b" });
    try expectEqualStrings("b.js", parallel.source_path);
    try expectEqualStrings("b", parallel.executable_path);
    try expectEqual(4, parallel.parallel);
    try expectEqual(target_module.host_target, parallel.target);

    const target = try parse_arguments(&.{ "jsn", "--target", "aarch64-macos", "c.js", "c" });
    try expectEqualStrings("c.js", target.source_path);
    try expectEqualStrings("c", target.executable_path);
    try expectEqual(compiler.parallel_default, target.parallel);
    try expectEqual(.aarch64_macos, target.target);

    const both = try parse_arguments(
        &.{ "jsn", "--target", "x86_64-windows", "--parallel", "3", "d.js", "d" },
    );
    try expectEqualStrings("d.js", both.source_path);
    try expectEqualStrings("d", both.executable_path);
    try expectEqual(3, both.parallel);
    try expectEqual(.x86_64_windows, both.target);
    try expect(!both.is_parse);

    const parse = try parse_arguments(&.{ "jsn", "--parse", "e.js" });
    try expectEqualStrings("e.js", parse.source_path);
    try expect(parse.is_parse);
    try expect(!parse.timings);
    try expect(!both.timings);

    const timings = try parse_arguments(&.{ "jsn", "--timings", "e.js", "e" });
    try expectEqualStrings("e.js", timings.source_path);
    try expectEqualStrings("e", timings.executable_path);
    try expect(timings.timings);
    try expectEqual(compiler.parallel_default, timings.parallel);

    const all = try parse_arguments(&.{
        "jsn",
        "--parallel",
        "5",
        "--timings",
        "--target",
        "aarch64-linux",
        "f.js",
        "f",
    });
    try expectEqualStrings("f.js", all.source_path);
    try expectEqualStrings("f", all.executable_path);
    try expectEqual(5, all.parallel);
    try expectEqual(.aarch64_linux, all.target);
    try expect(all.timings);
}

//
// Checks __run_parse_arguments returns why a command line is wrong: the wrong number of
// arguments, a fourth argument with no `--parallel`, an option given twice, or a count or target
// it cannot read.
//
test "__run_parse_arguments reports a wrong command line" {
    try expectError(error.WrongArgumentCount, parse_arguments(&.{"jsn"}));
    try expectError(error.WrongArgumentCount, parse_arguments(&.{ "jsn", "--parallel", "2", "a" }));
    try expectError(
        error.WrongArgumentCount,
        parse_arguments(&.{ "jsn", "--threads", "2", "a.js", "a" }),
    );
    try expectError(
        error.InvalidParallelCount,
        parse_arguments(&.{ "jsn", "--parallel", "x", "a.js", "a" }),
    );
    try expectError(
        error.InvalidTarget,
        parse_arguments(&.{ "jsn", "--target", "x86_64-plan9", "a.js", "a" }),
    );
    try expectError(
        error.WrongArgumentCount,
        parse_arguments(
            &.{ "jsn", "--target", "x86_64-linux", "--target", "x86_64-linux", "a.js", "a" },
        ),
    );
    try expectError(
        error.WrongArgumentCount,
        parse_arguments(&.{ "jsn", "--parallel", "2", "--parallel", "2", "a.js", "a" }),
    );
    try expectError(
        error.WrongArgumentCount,
        parse_arguments(&.{ "jsn", "--timings", "--timings", "a.js", "a" }),
    );
}

//
// Checks __run_parse_arguments_count reads a count from 1 to the limit and nothing else.
//
test "__run_parse_arguments_count reads only whole numbers in range" {
    try expectEqual(1, main_module.__run_parse_arguments_count("1"));
    try expectEqual(10, main_module.__run_parse_arguments_count("010"));
    try expectEqual(256, main_module.__run_parse_arguments_count("256"));

    const wrong_counts = [_][]const u8{ "", "0", "257", "+1", "-1", "1_0", " 1", "99999999999" };
    for (wrong_counts) |wrong_count| {
        try expectEqual(null, main_module.__run_parse_arguments_count(wrong_count));
    }
}

//
// Opens the file at `path` in `directory` through __run_open_file_callback, reads the whole
// stream into memory for the test, closes it and returns the bytes, owned by the caller.
//
fn open_and_read(gpa: Allocator, directory: std.Io.Dir, path: []const u8) ![]u8 {
    const disk_file_opener: main_module.RunDiskFileOpener = .{
        .io = std.testing.io,
        .directory = directory,
    };
    var buffer: [8]u8 = undefined;
    const reader = try main_module.__run_open_file_callback(&disk_file_opener, gpa, path, &buffer);
    defer main_module.__run_close_file_callback(&disk_file_opener, gpa, reader);
    return reader.allocRemaining(gpa, .unlimited);
}

//
// Checks __run_open_file_callback streams a file through the buffer it is given, and
// __run_close_file_callback closes it and frees what the open allocated.
//
test "__run_open_file_callback streams a file" {
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try write_imports_program(temporary.dir);

    const gpa = std.testing.allocator;
    const bytes = try open_and_read(gpa, temporary.dir, "app/lib/greet.js");
    defer gpa.free(bytes);
    try expectEqualStrings("export function greet() {\n  console.log(\"Hello\")\n}\n", bytes);
}

//
// Checks __run_open_file_callback turns each failure into the compiler.OpenFileError for it: a
// missing file, and a path it cannot open because it holds a zero byte, which Linux, macOS and
// Windows all refuse as a name. A path through a file is refused as not found on Windows, so it
// does not test the second case there.
//
test "__run_open_file_callback reports each failure" {
    const gpa = std.testing.allocator;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try write_imports_program(temporary.dir);

    try expectError(error.FileNotFound, open_and_read(gpa, temporary.dir, "x.js"));
    try expectError(error.FileUnreadable, open_and_read(gpa, temporary.dir, "app/x\x00.js"));
}

//
// Opens and closes a file through the callbacks with the allocator checkAllAllocationFailures
// gives.
//
fn open_file_example(gpa: Allocator, directory: std.Io.Dir) !void {
    const disk_file_opener: main_module.RunDiskFileOpener = .{
        .io = std.testing.io,
        .directory = directory,
    };
    var buffer: [8]u8 = undefined;
    const reader = try main_module.__run_open_file_callback(
        &disk_file_opener,
        gpa,
        "app/lib/greet.js",
        &buffer,
    );
    main_module.__run_close_file_callback(&disk_file_opener, gpa, reader);
}

//
// Checks __run_open_file_callback returns OutOfMemory and leaks nothing when its allocation fails.
//
test "__run_open_file_callback frees everything when an allocation fails" {
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try write_imports_program(temporary.dir);
    try std.testing.checkAllAllocationFailures(
        std.testing.allocator,
        open_file_example,
        .{temporary.dir},
    );
}

//
// Checks __run_close_file_callback closes the file: the descriptor can be used again by the next
// open, and the testing allocator reports no leak of the RunOpenFile.
//
test "__run_close_file_callback closes the file and frees it" {
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try write_imports_program(temporary.dir);
    const gpa = std.testing.allocator;
    const disk_file_opener: main_module.RunDiskFileOpener = .{
        .io = std.testing.io,
        .directory = temporary.dir,
    };
    var buffer: [8]u8 = undefined;
    const first = try main_module.__run_open_file_callback(
        &disk_file_opener,
        gpa,
        "app/main.js",
        &buffer,
    );
    const first_file_reader: *std.Io.File.Reader = @fieldParentPtr("interface", first);
    const first_handle = first_file_reader.file.handle;
    main_module.__run_close_file_callback(&disk_file_opener, gpa, first);

    const second = try main_module.__run_open_file_callback(
        &disk_file_opener,
        gpa,
        "app/main.js",
        &buffer,
    );
    defer main_module.__run_close_file_callback(&disk_file_opener, gpa, second);
    const second_file_reader: *std.Io.File.Reader = @fieldParentPtr("interface", second);
    try expectEqual(first_handle, second_file_reader.file.handle);
}

//
// Checks base_directory_of gives the absolute path of a directory and of the current directory.
//
test "base_directory_of gives the absolute path of a directory" {
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var buffer: [std.fs.max_path_bytes]u8 = undefined;
    const path = main_module.base_directory_of(std.testing.io, temporary.dir, &buffer);
    if (@import("builtin").os.tag == .windows) {
        try expectEqual(null, path);
        return;
    }
    try std.testing.expect(std.mem.startsWith(u8, path.?, "/"));
    try std.testing.expect(std.mem.endsWith(u8, path.?, &temporary.sub_path));
    var current_buffer: [std.fs.max_path_bytes]u8 = undefined;
    const current = main_module.base_directory_of(std.testing.io, std.Io.Dir.cwd(), &current_buffer);
    try std.testing.expect(std.mem.startsWith(u8, current.?, "/"));
}
