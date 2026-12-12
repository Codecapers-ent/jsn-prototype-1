//
// Tests run, the jsn command without the process around it. Each test works in its own temporary
// directory, so tests can run in parallel, and reads what run wrote to standard error from a
// fixed buffer.
//

const std = @import("std");
const main_module = @import("main.zig");
const compiler = @import("lib/compiler.zig");

const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const expectEqualSlices = std.testing.expectEqualSlices;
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

    const written = try temporary.dir.readFileAlloc(
        std.testing.io,
        "hello",
        std.testing.allocator,
        .unlimited,
    );
    defer std.testing.allocator.free(written);
    const disk_file_reader: main_module.RunDiskFileReader = .{
        .io = std.testing.io,
        .directory = temporary.dir,
    };
    var error_report: compiler.ErrorReport = undefined;
    const expected = try compiler.compile(std.testing.allocator, "hello.js", hello_source, .{
        .context = &disk_file_reader,
        .read_file = main_module.__run_read_file_callback,
    }, &error_report);
    defer std.testing.allocator.free(expected);
    try expectEqualSlices(u8, expected, written);

    const stat = try temporary.dir.statFile(std.testing.io, "hello", .{});
    const owner_execute = 0o100;
    try expectEqual(owner_execute, stat.permissions.toMode() & owner_execute);
}

//
// Writes a program of two modules into `directory`: app/main.js imports greet from
// app/lib/greet.js, so run has to read an imported file from a subdirectory.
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
// Checks run reads the modules the entry file imports from disk and writes the executable.
//
test "run compiles a program with an imported module" {
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try write_imports_program(temporary.dir);

    const result = try run_in(temporary.dir, &.{ "jsn", "app/main.js", "greet" });
    try expectEqual(0, result.exit_code);
    try expectEqualStrings("", stderr_text(&result));

    const written = try temporary.dir.readFileAlloc(
        std.testing.io,
        "greet",
        std.testing.allocator,
        .unlimited,
    );
    defer std.testing.allocator.free(written);
    try std.testing.expect(std.mem.startsWith(u8, written, std.elf.MAGIC));
    try std.testing.expect(std.mem.endsWith(u8, written, "Hello\n"));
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
// Checks run prints the usage and returns 2 for too few or too many arguments.
//
test "run prints the usage for the wrong number of arguments" {
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();

    const too_few = try run_in(temporary.dir, &.{"jsn"});
    try expectEqual(2, too_few.exit_code);
    try expectEqualStrings(
        "Usage: jsn <source.js> <executable>\n" ++
            "Compiles the jsn program <source.js> into the Linux x86_64 executable <executable>.\n",
        stderr_text(&too_few),
    );

    const too_many = try run_in(temporary.dir, &.{ "jsn", "a", "b", "c" });
    try expectEqual(2, too_many.exit_code);
}

//
// Checks run reports a source file that does not exist.
//
test "run reports a source file it cannot read" {
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();

    const result = try run_in(temporary.dir, &.{ "jsn", "missing.js", "out" });
    try expectEqual(1, result.exit_code);
    try expectEqualStrings(
        "jsn: Cannot read 'missing.js': FileNotFound. " ++
            "Check that the file exists and can be read.\n",
        stderr_text(&result),
    );
}

//
// Checks run reports a source file over the size limit.
//
test "run reports a source file over the size limit" {
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const large = try std.testing.allocator.alloc(u8, compiler.source_size_max + 1);
    defer std.testing.allocator.free(large);
    @memset(large, ' ');
    try temporary.dir.writeFile(std.testing.io, .{
        .sub_path = "large.js",
        .data = large,
    });

    const result = try run_in(temporary.dir, &.{ "jsn", "large.js", "out" });
    try expectEqual(1, result.exit_code);
    try expectEqualStrings(
        "jsn: 'large.js' is larger than the limit of 1048576 bytes.\n",
        stderr_text(&result),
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
    try std.testing.expectError(
        error.FileNotFound,
        temporary.dir.statFile(std.testing.io, "out", .{}),
    );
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
// Calls run on the program in app/main.js with the allocator checkAllAllocationFailures gives.
//
fn run_example(gpa: Allocator, directory: std.Io.Dir) !void {
    var stderr_buffer: [512]u8 = undefined;
    var stderr: std.Io.Writer = .fixed(&stderr_buffer);
    const exit_code = try main_module.run(
        std.testing.io,
        gpa,
        directory,
        &.{ "jsn", "app/main.js", "greet" },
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
// Calls __run_read_file_callback for `path` in `directory`.
//
fn read_file_in(
    gpa: Allocator,
    directory: std.Io.Dir,
    path: []const u8,
) compiler.ReadFileError![]u8 {
    const disk_file_reader: main_module.RunDiskFileReader = .{
        .io = std.testing.io,
        .directory = directory,
    };
    return main_module.__run_read_file_callback(&disk_file_reader, gpa, path);
}

//
// Checks __run_read_file_callback returns the bytes of a file in the directory.
//
test "__run_read_file_callback reads a file" {
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try write_imports_program(temporary.dir);

    const bytes = try read_file_in(std.testing.allocator, temporary.dir, "app/lib/greet.js");
    defer std.testing.allocator.free(bytes);
    try expectEqualStrings("export function greet() {\n  console.log(\"Hello\")\n}\n", bytes);
}

//
// Checks __run_read_file_callback turns each failure into the compiler.ReadFileError for it: a
// missing file, a file over the limit, and a path it cannot read because part of it is a file.
//
test "__run_read_file_callback reports each failure" {
    const gpa = std.testing.allocator;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try write_imports_program(temporary.dir);
    const large = try gpa.alloc(u8, compiler.source_size_max + 1);
    defer gpa.free(large);
    @memset(large, ' ');
    try temporary.dir.writeFile(std.testing.io, .{
        .sub_path = "large.js",
        .data = large,
    });

    try std.testing.expectError(error.FileNotFound, read_file_in(gpa, temporary.dir, "x.js"));
    try std.testing.expectError(
        error.FileTooLarge,
        read_file_in(gpa, temporary.dir, "large.js"),
    );
    try std.testing.expectError(
        error.FileUnreadable,
        read_file_in(gpa, temporary.dir, "app/main.js/x.js"),
    );
}

//
// Calls __run_read_file_callback with the allocator checkAllAllocationFailures gives, freeing the
// result.
//
fn read_file_example(gpa: Allocator, directory: std.Io.Dir) !void {
    const bytes = try read_file_in(gpa, directory, "app/lib/greet.js");
    gpa.free(bytes);
}

//
// Checks __run_read_file_callback returns OutOfMemory and leaks nothing when its allocation fails.
//
test "__run_read_file_callback frees everything when an allocation fails" {
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try write_imports_program(temporary.dir);
    try std.testing.checkAllAllocationFailures(
        std.testing.allocator,
        read_file_example,
        .{temporary.dir},
    );
}
