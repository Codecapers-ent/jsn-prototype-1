//
// Tests run, the jsn command without the process around it. Each test works in its own temporary
// directory, so tests can run in parallel, and reads what run wrote to standard error from a
// fixed buffer.
//

const std = @import("std");
const main_module = @import("main.zig");
const compiler = @import("lib/compiler.zig");
const diagnostic_module = @import("lib/diagnostic.zig");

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
    var diagnostic: diagnostic_module.Diagnostic = undefined;
    const expected = try compiler.compile(std.testing.allocator, hello_source, &diagnostic);
    defer std.testing.allocator.free(expected);
    try expectEqualSlices(u8, expected, written);

    const stat = try temporary.dir.statFile(std.testing.io, "hello", .{});
    const owner_execute = 0o100;
    try expectEqual(owner_execute, stat.permissions.toMode() & owner_execute);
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
// Calls run on the example with the allocator checkAllAllocationFailures gives.
//
fn run_example(gpa: Allocator, directory: std.Io.Dir) !void {
    var stderr_buffer: [512]u8 = undefined;
    var stderr: std.Io.Writer = .fixed(&stderr_buffer);
    const exit_code = try main_module.run(
        std.testing.io,
        gpa,
        directory,
        &.{ "jsn", "hello.js", "hello" },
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
    try temporary.dir.writeFile(std.testing.io, .{
        .sub_path = "hello.js",
        .data = hello_source,
    });

    try std.testing.checkAllAllocationFailures(
        std.testing.allocator,
        run_example,
        .{temporary.dir},
    );
}
