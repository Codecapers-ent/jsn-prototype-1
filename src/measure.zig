//
// The measure command: runs a command, waits for it and writes its wall time and peak memory to a
// file, so the performance tests and the large-file smoke test measure a compile the same way on
// every platform.
//

const std = @import("std");

const assert = std.debug.assert;

//
// Runs the measure command with the process's arguments in the current directory, then exits with
// the code run returns. All the work is in run, so the unit tests can call it.
//
pub fn main(init: std.process.Init) !void {
    const arguments = try init.minimal.args.toSlice(init.arena.allocator());
    var stderr_buffer: [1024]u8 = undefined;
    var stderr_writer = std.Io.File.stderr().writer(init.io, &stderr_buffer);
    const exit_code = try run(init.io, std.Io.Dir.cwd(), arguments, &stderr_writer.interface);
    try stderr_writer.interface.flush();
    std.process.exit(exit_code);
}

//
// The text run prints when the arguments are wrong.
//
pub const usage_text =
    \\Usage: measure <output-file> <command> [<argument>...]
    \\Runs <command> and writes its wall time in seconds and peak memory in KiB to <output-file>.
    \\
;

//
// Runs the command the arguments name, with the standard input, output and error of this process,
// and writes one line to the output file they name, relative to `directory`: the wall time in
// seconds with two decimals and the peak memory in KiB, such as `0.42 10240`. Returns the exit
// code for the process: the command's own exit code, 1 when the command could not run, a signal
// ended it or the output file cannot be written, and 2 when the arguments are wrong. Each problem
// is reported on `stderr`.
//
pub fn run(
    io: std.Io,
    directory: std.Io.Dir,
    arguments: []const [:0]const u8,
    stderr: *std.Io.Writer,
) (std.Io.Writer.Error || std.process.Child.WaitError)!u8 {
    var run_arguments: RunArguments = undefined;
    if (!__run_parse_arguments(arguments, &run_arguments)) {
        try stderr.writeAll(usage_text);
        return 2;
    }

    //
    // The clock starts before the spawn and stops after the wait, so the time covers the whole
    // life of the command, the way GNU time's %e does.
    //
    const started: std.Io.Clock.Timestamp = .now(io, .awake);
    var child = std.process.spawn(io, .{
        .argv = run_arguments.command,
        .cwd = .inherit,
        .expand_arg0 = .no_expand,
        .stdin = .inherit,
        .stdout = .inherit,
        .stderr = .inherit,
        .request_resource_usage_statistics = true,
    }) catch |err| {
        try stderr.print("measure: Cannot run '{s}': {t}. Check that the command exists.\n", .{
            run_arguments.command[0],
            err,
        });
        return 1;
    };
    const term = try child.wait(io);
    const elapsed_nanoseconds = started.untilNow(io).raw.nanoseconds;
    assert(elapsed_nanoseconds >= 0);

    //
    // Linux, macOS and Windows each report the peak memory of a child that has ended: the peak
    // resident set size from wait4 on Linux and macOS and the peak working set on Windows.
    //
    const peak_bytes = child.resource_usage_statistics.getMaxRss().?;

    //
    // The longest line, both numbers at the largest a u64 holds, is 33 bytes, so the buffer always
    // has room and the write cannot fail.
    //
    var line_buffer: [64]u8 = undefined;
    var line_writer: std.Io.Writer = .fixed(&line_buffer);
    const elapsed: u64 = @intCast(elapsed_nanoseconds);
    __run_write_measurement(&line_writer, elapsed, peak_bytes) catch unreachable;
    assert(line_writer.end > 0);
    directory.writeFile(io, .{
        .sub_path = run_arguments.output_path,
        .data = line_writer.buffered(),
        .flags = .{},
    }) catch |err| {
        try stderr.print(
            "measure: Cannot write '{s}': {t}. " ++
                "Check that its directory exists and can be written.\n",
            .{
                run_arguments.output_path,
                err,
            },
        );
        return 1;
    };
    return __run_exit_code(term);
}

//
// What the command line asks run to do.
//
pub const RunArguments = struct {
    //
    // The path of the file to write the measurement to.
    //
    output_path: []const u8,

    //
    // The command to run, its program first, then its arguments.
    //
    command: []const [:0]const u8,
};

//
// Reads `arguments`, the program name then `<output-file> <command> [<argument>...]`, into
// `run_arguments`, so run knows what to run and where to write. Returns false when there is no
// output file or no command.
//
pub fn __run_parse_arguments(
    arguments: []const [:0]const u8,
    run_arguments: *RunArguments,
) bool {
    if (arguments.len < 3) {
        return false;
    }
    run_arguments.* = .{
        .output_path = arguments[1],
        .command = arguments[2..],
    };
    assert(run_arguments.command.len >= 1);
    assert(run_arguments.command.len + 2 == arguments.len);
    return true;
}

//
// Writes the line run puts in the output file to `writer`: `elapsed_nanoseconds` as seconds with
// two decimals, cut off rather than rounded as GNU time's %e does, then `peak_bytes` as KiB,
// rounded up so a peak is never reported below what the command used, then a line feed.
//
pub fn __run_write_measurement(
    writer: *std.Io.Writer,
    elapsed_nanoseconds: u64,
    peak_bytes: u64,
) std.Io.Writer.Error!void {
    //
    // The time is written in hundredths of a second, the precision of GNU time's %e.
    //
    const nanoseconds_per_hundredth = @divExact(std.time.ns_per_s, 100);
    const elapsed_hundredths = @divFloor(elapsed_nanoseconds, nanoseconds_per_hundredth);
    const peak_kib = std.math.divCeil(u64, peak_bytes, 1024) catch unreachable;
    assert(peak_kib >= @divFloor(peak_bytes, 1024));
    assert(peak_kib <= @divFloor(peak_bytes, 1024) + 1);
    assert(elapsed_hundredths * nanoseconds_per_hundredth <= elapsed_nanoseconds);

    try writer.print("{d}.{d:0>2} {d}\n", .{
        @divFloor(elapsed_hundredths, 100),
        elapsed_hundredths % 100,
        peak_kib,
    });
}

//
// Returns the exit code run passes on for a command that ended with `term`: the command's own
// exit code when it exited, and 1 when a signal or anything else ended it, so a crash is never
// reported as a success.
//
pub fn __run_exit_code(term: std.process.Child.Term) u8 {
    switch (term) {
        .exited => |exit_code| {
            return exit_code;
        },
        .signal, .stopped, .unknown => {
            return 1;
        },
    }
}

test {
    _ = @import("measure.test.zig");
}
