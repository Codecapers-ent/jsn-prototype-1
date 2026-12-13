//
// Tests run, the measure command without the process around it, and its helpers. Each test that
// writes a measurement works in its own temporary directory, so tests can run in parallel, and
// reads what run wrote to standard error from a fixed buffer. The commands the tests run are the
// shell each platform has, so the same tests run on Linux, macOS and Windows.
//

const std = @import("std");
const builtin = @import("builtin");
const measure = @import("measure.zig");

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const expectError = std.testing.expectError;

//
// A command that exits with code 3 at once, on the platform the tests run on.
//
const exit_three_command: []const [:0]const u8 = switch (builtin.os.tag) {
    .windows => &.{
        "cmd.exe",
        "/c",
        "exit",
        "3",
    },
    else => &.{
        "sh",
        "-c",
        "exit 3",
    },
};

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
    result.exit_code = try measure.run(std.testing.io, directory, arguments, &stderr);
    result.stderr_length = @intCast(stderr.end);
    return result;
}

//
// Returns `arguments` for run: the program name, the output file `out.txt`, then `command`.
// Writes them into `buffer`, which must have room for them all.
//
fn measure_arguments(
    buffer: [][:0]const u8,
    command: []const [:0]const u8,
) []const [:0]const u8 {
    buffer[0] = "measure";
    buffer[1] = "out.txt";
    @memcpy(buffer[2..][0..command.len], command);
    return buffer[0 .. command.len + 2];
}

//
// Checks that `line` is one measurement line: seconds with two decimals, a space, a whole number
// of KiB above zero and a line feed.
//
fn expect_measurement_line(line: []const u8) !void {
    try expect(std.mem.endsWith(u8, line, "\n"));
    var fields = std.mem.splitScalar(u8, line[0 .. line.len - 1], ' ');
    const seconds = fields.next().?;
    const peak_kib = fields.next().?;
    try expectEqual(null, fields.next());

    const point = std.mem.indexOfScalar(u8, seconds, '.').?;
    try expectEqual(seconds.len - 3, point);
    _ = try std.fmt.parseInt(u64, seconds[0..point], 10);
    _ = try std.fmt.parseInt(u64, seconds[point + 1 ..], 10);
    try expect(try std.fmt.parseInt(u64, peak_kib, 10) > 0);
}

//
// Checks run passes on the command's exit code and writes one measurement line to the output file.
//
test "run writes the measurement and exits with the command's exit code" {
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();

    var buffer: [8][:0]const u8 = undefined;
    const result = try run_in(temporary.dir, measure_arguments(&buffer, exit_three_command));
    try expectEqual(3, result.exit_code);
    try expectEqualStrings("", stderr_text(&result));

    var line_buffer: [64]u8 = undefined;
    const line = try temporary.dir.readFile(std.testing.io, "out.txt", &line_buffer);
    try expect_measurement_line(line);
}

//
// Checks run exits with code 1 when a signal ends the command, and still writes the measurement.
// Windows has no signals, so the test runs only where there are.
//
test "run exits with code 1 when a signal ends the command" {
    if (builtin.os.tag == .windows) {
        return error.SkipZigTest;
    }
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();

    var buffer: [8][:0]const u8 = undefined;
    const command: []const [:0]const u8 = &.{
        "sh",
        "-c",
        "kill -KILL $$",
    };
    const result = try run_in(temporary.dir, measure_arguments(&buffer, command));
    try expectEqual(1, result.exit_code);
    try expectEqualStrings("", stderr_text(&result));

    var line_buffer: [64]u8 = undefined;
    const line = try temporary.dir.readFile(std.testing.io, "out.txt", &line_buffer);
    try expect_measurement_line(line);
}

//
// Checks run exits with code 1, reports the command and writes no output file when the command
// cannot run.
//
test "run reports a command that cannot run" {
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();

    var buffer: [8][:0]const u8 = undefined;
    const command: []const [:0]const u8 = &.{
        "measure-test-command-that-does-not-exist",
    };
    const result = try run_in(temporary.dir, measure_arguments(&buffer, command));
    try expectEqual(1, result.exit_code);
    try expectEqualStrings(
        "measure: Cannot run 'measure-test-command-that-does-not-exist': FileNotFound. " ++
            "Check that the command exists.\n",
        stderr_text(&result),
    );
    try expectError(error.FileNotFound, temporary.dir.statFile(std.testing.io, "out.txt", .{}));
}

//
// Checks run exits with code 1 and reports the path when the output file cannot be written,
// because its directory does not exist.
//
test "run reports an output file it cannot write" {
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();

    var stderr_buffer: [512]u8 = undefined;
    var stderr: std.Io.Writer = .fixed(&stderr_buffer);
    var arguments: [8][:0]const u8 = undefined;
    arguments[0] = "measure";
    arguments[1] = "missing/out.txt";
    @memcpy(arguments[2..][0..exit_three_command.len], exit_three_command);
    const exit_code = try measure.run(
        std.testing.io,
        temporary.dir,
        arguments[0 .. exit_three_command.len + 2],
        &stderr,
    );
    try expectEqual(1, exit_code);
    try expectEqualStrings(
        "measure: Cannot write 'missing/out.txt': FileNotFound. " ++
            "Check that its directory exists and can be written.\n",
        stderr.buffered(),
    );
}

//
// Checks run prints the usage and exits with code 2 when the command line has no output file or
// no command, before it runs anything.
//
test "run prints the usage for wrong arguments" {
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();

    const wrong_argument_lists = [_][]const [:0]const u8{
        &.{"measure"},
        &.{
            "measure",
            "out.txt",
        },
    };
    for (wrong_argument_lists) |arguments| {
        const result = try run_in(temporary.dir, arguments);
        try expectEqual(2, result.exit_code);
        try expectEqualStrings(measure.usage_text, stderr_text(&result));
    }
    try expectError(error.FileNotFound, temporary.dir.statFile(std.testing.io, "out.txt", .{}));
}

//
// Checks the parser takes the output file and every argument after it as the command, and refuses
// a command line without both.
//
test "__run_parse_arguments reads the output file and the command" {
    var run_arguments: measure.RunArguments = undefined;
    try expect(!measure.__run_parse_arguments(&.{}, &run_arguments));
    try expect(!measure.__run_parse_arguments(&.{"measure"}, &run_arguments));
    try expect(!measure.__run_parse_arguments(&.{
        "measure",
        "out.txt",
    }, &run_arguments));

    try expect(measure.__run_parse_arguments(&.{
        "measure",
        "out.txt",
        "jsn",
    }, &run_arguments));
    try expectEqualStrings("out.txt", run_arguments.output_path);
    try expectEqual(1, run_arguments.command.len);
    try expectEqualStrings("jsn", run_arguments.command[0]);

    try expect(measure.__run_parse_arguments(&.{
        "measure",
        "times.txt",
        "jsn",
        "main.js",
        "program",
    }, &run_arguments));
    try expectEqualStrings("times.txt", run_arguments.output_path);
    try expectEqual(3, run_arguments.command.len);
    try expectEqualStrings("jsn", run_arguments.command[0]);
    try expectEqualStrings("main.js", run_arguments.command[1]);
    try expectEqualStrings("program", run_arguments.command[2]);
}

//
// Checks the measurement line for times and sizes at the edges: zero, a time just under the next
// hundredth, which is cut off, a size just over a KiB, which is rounded up, and large values.
//
test "__run_write_measurement writes seconds and KiB" {
    const Case = struct {
        elapsed_nanoseconds: u64,
        peak_bytes: u64,
        expected: []const u8,
    };
    const cases = [_]Case{
        .{
            .elapsed_nanoseconds = 0,
            .peak_bytes = 0,
            .expected = "0.00 0\n",
        },
        .{
            .elapsed_nanoseconds = 420_000_000,
            .peak_bytes = 10 * 1024 * 1024,
            .expected = "0.42 10240\n",
        },
        .{
            .elapsed_nanoseconds = 1_999_999_999,
            .peak_bytes = 1025,
            .expected = "1.99 2\n",
        },
        .{
            .elapsed_nanoseconds = 5_000_000,
            .peak_bytes = 1,
            .expected = "0.00 1\n",
        },
        .{
            .elapsed_nanoseconds = 123_450_000_000,
            .peak_bytes = 1024,
            .expected = "123.45 1\n",
        },
        .{
            .elapsed_nanoseconds = std.math.maxInt(u64),
            .peak_bytes = std.math.maxInt(u64),
            .expected = "18446744073.70 18014398509481984\n",
        },
    };
    for (cases) |case| {
        var buffer: [64]u8 = undefined;
        var writer: std.Io.Writer = .fixed(&buffer);
        try measure.__run_write_measurement(&writer, case.elapsed_nanoseconds, case.peak_bytes);
        try expectEqualStrings(case.expected, writer.buffered());
    }
}

//
// Checks the exit code run passes on for each way a command can end: its own exit code when it
// exited, and 1 for a signal, a stop or an end the operating system could not name. The signals
// are ones every platform's std.posix.SIG names.
//
test "__run_exit_code passes on exit codes and turns every other end into 1" {
    try expectEqual(0, measure.__run_exit_code(.{
        .exited = 0,
    }));
    try expectEqual(3, measure.__run_exit_code(.{
        .exited = 3,
    }));
    try expectEqual(255, measure.__run_exit_code(.{
        .exited = 255,
    }));
    try expectEqual(1, measure.__run_exit_code(.{
        .signal = std.posix.SIG.SEGV,
    }));
    try expectEqual(1, measure.__run_exit_code(.{
        .stopped = std.posix.SIG.TERM,
    }));
    try expectEqual(1, measure.__run_exit_code(.{
        .unknown = 0,
    }));
}
