//
// Tests run, the jsn command without the process around it, and its helpers. Each test works in
// its own temporary directory, so tests can run in parallel, and reads what run wrote to standard
// error from a fixed buffer.
//

const std = @import("std");
const builtin = @import("builtin");
const main_module = @import("main.zig");
const compiler = @import("lib/compiler.zig");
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
// What one call to run gave: its exit code and what it wrote to standard error.
//
const RunResult = struct {
    exit_code: u8,
    stderr_buffer: [512]u8,
    stderr_length: u32,
};

//
// Returns the part of the buffer run wrote to standard error.
//
fn stderr_text(run_result: *const RunResult) []const u8 {
    return run_result.stderr_buffer[0..run_result.stderr_length];
}

//
// Calls run with `arguments` in `directory`, capturing standard error.
//
fn run_in(directory: std.Io.Dir, arguments: []const [:0]const u8) !RunResult {
    var result: RunResult = undefined;
    var stderr: std.Io.Writer = .fixed(&result.stderr_buffer);
    result.exit_code = try main_module.run(
        std.testing.io,
        std.testing.allocator,
        directory,
        arguments,
        &stderr,
    );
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
    var error_report: compiler.ErrorReport = undefined;
    const expected = try compiler.compile(
        std.testing.allocator,
        std.testing.io,
        "hello.js",
        disk_file_opener_of(&disk_file_opener),
        .{},
        &error_report,
    );
    defer std.testing.allocator.free(expected);
    try expectEqualSlices(u8, expected, written);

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
    try expect(std.mem.indexOf(u8, written, "Hello\n") != null);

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
    try expect(std.mem.indexOf(u8, written, "Hello, world!\n") != null);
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
        "app/main.js:1:10: The imported module declares this function without 'export'. " ++
            "Add 'export' to its declaration to import it.\n",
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
            "Compiles the jsn program <source.js> into the executable <executable>.\n" ++
            "<target> is the platform to write it for: x86_64-linux, aarch64-linux, " ++
            "x86_64-macos,\naarch64-macos or x86_64-windows. The default is " ++
            "the platform jsn runs on.\n" ++
            "--timings prints how long each stage of the compile took on standard error.\n",
        stderr_text(&too_few),
    );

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
        .data = "function main() {\n  console.log('x')\n}\nmain()\n",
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
// Calls run on the program in app/main.js with one worker and the allocator
// checkAllAllocationFailures gives. One worker runs no task, because that allocator is not safe
// to share between threads.
//
fn run_example(gpa: Allocator, directory: std.Io.Dir) !void {
    var stderr_buffer: [512]u8 = undefined;
    var stderr: std.Io.Writer = .fixed(&stderr_buffer);
    const exit_code = try main_module.run(
        std.testing.io,
        gpa,
        directory,
        &.{ "jsn", "--parallel", "1", "app/main.js", "greet" },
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
// Checks __run_write_executable writes every byte when the executable is a whole number of chunks,
// is not, and is shorter than one chunk, and that the file it writes can be executed.
//
test "__run_write_executable writes the executable a chunk at a time" {
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const executable = "0123456789abcdef";
    const chunk_lengths = [_]usize{ 1, 4, 5, 16, 100 };
    for (chunk_lengths) |chunk_length| {
        try main_module.__run_write_executable(
            std.testing.io,
            temporary.dir,
            "program",
            executable,
            chunk_length,
        );
        const written = try read_file(temporary.dir, "program");
        defer std.testing.allocator.free(written);
        try expectEqualStrings(executable, written);
    }

    //
    // Windows has no permission to execute a file: it runs a file by its name.
    //
    if (builtin.os.tag != .windows) {
        const stat = try temporary.dir.statFile(std.testing.io, "program", .{});
        const owner_execute = 0o100;
        try expectEqual(owner_execute, stat.permissions.toMode() & owner_execute);
    }
}

//
// Checks __run_write_executable replaces a longer file that is already there, so none of the old
// file's bytes are left after the executable.
//
test "__run_write_executable replaces the file that is there" {
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.writeFile(std.testing.io, .{
        .sub_path = "program",
        .data = "an older and longer executable",
    });
    try main_module.__run_write_executable(
        std.testing.io,
        temporary.dir,
        "program",
        "new",
        2,
    );
    const written = try read_file(temporary.dir, "program");
    defer std.testing.allocator.free(written);
    try expectEqualStrings("new", written);
}

//
// Checks __run_write_executable reports a file it cannot create, here one in a directory that does
// not exist.
//
test "__run_write_executable reports a file it cannot create" {
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try expectError(error.FileNotFound, main_module.__run_write_executable(
        std.testing.io,
        temporary.dir,
        "missing/program",
        "bytes",
        4,
    ));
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
