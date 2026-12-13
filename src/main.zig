//
// The jsn command: compiles a jsn program, from its entry file and the files it imports, into an
// executable for the platform it runs on or the one --target names, reporting each problem on
// standard error with a nonzero exit code. With --timings it also prints how long each stage of
// the compile took.
//

const std = @import("std");
const aarch64_code = @import("lib/aarch64-code.zig");
const aarch64_encoder = @import("lib/aarch64-encoder.zig");
const ast = @import("lib/ast.zig");
const code_generator = @import("lib/code-generator.zig");
const code_place = @import("lib/code-place.zig");
const compiler = @import("lib/compiler.zig");
const diagnostic_module = @import("lib/diagnostic.zig");
const elf_header = @import("lib/elf-header.zig");
const macho_code_signature = @import("lib/macho-code-signature.zig");
const macho_file = @import("lib/macho-file.zig");
const measure = @import("measure.zig");
const parser = @import("lib/parser.zig");
const pe_file = @import("lib/pe-file.zig");
const resolver = @import("lib/resolver.zig");
const stage_clock_module = @import("lib/stage-clock.zig");
const target_module = @import("lib/target.zig");
const tokenizer = @import("lib/tokenizer.zig");
const x86_64_code = @import("lib/x86-64-code.zig");
const x86_64_encoder = @import("lib/x86-64-encoder.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;

//
// Runs the jsn command with the process's arguments in the current directory, then exits with the
// code run returns. All the work is in run, so the unit tests can call it.
//
pub fn main(init: std.process.Init) !void {
    const arguments = try init.minimal.args.toSlice(init.arena.allocator());
    var stderr_buffer: [1024]u8 = undefined;
    var stderr_writer = std.Io.File.stderr().writer(init.io, &stderr_buffer);
    const exit_code = try run(
        init.io,
        init.gpa,
        std.Io.Dir.cwd(),
        arguments,
        &stderr_writer.interface,
    );
    try stderr_writer.interface.flush();
    std.process.exit(exit_code);
}

//
// The text run prints when the arguments are wrong.
//
pub const usage_text =
    \\Usage: jsn [--parallel <count>] [--target <target>] [--timings] <source.js> <executable>
    \\Compiles the jsn program <source.js> into the executable <executable>.
    \\<target> is the platform to write it for: x86_64-linux, aarch64-linux, x86_64-macos,
    \\aarch64-macos or x86_64-windows. The default is the platform jsn runs on.
    \\--timings prints how long each stage of the compile took on standard error.
    \\
;

//
// Compiles the program whose entry file the arguments name into the executable they name, both
// relative to `directory`, reading the files it imports from `directory` too. When they ask for
// timings, it prints the time of each stage on `stderr` after writing the executable. `gpa` must
// be safe to use from several threads, because the compiler loads files in parallel. Returns the
// exit code for the process: 0 on success, 1 when a file cannot be read or written or the program
// has an error, and 2 when the arguments are wrong. Each problem is reported on `stderr`.
//
pub fn run(
    io: std.Io,
    gpa: Allocator,
    directory: std.Io.Dir,
    arguments: []const [:0]const u8,
    stderr: *std.Io.Writer,
) (Allocator.Error || std.Io.Writer.Error)!u8 {
    var run_arguments: RunArguments = undefined;
    __run_parse_arguments(arguments, &run_arguments) catch |err| {
        switch (err) {
            error.WrongArgumentCount => {},
            error.InvalidParallelCount => {
                try stderr.print("jsn: '--parallel' takes a whole number from 1 to {d}.\n", .{
                    compiler.parallel_max,
                });
            },
            error.InvalidTarget => {
                try stderr.writeAll("jsn: '--target' takes one of the targets below.\n");
            },
        }
        try stderr.writeAll(usage_text);
        return 2;
    };

    const disk_file_opener: RunDiskFileOpener = .{
        .io = io,
        .directory = directory,
    };
    //
    // The clock starts after the arguments are read, so the load stage covers the compile from its
    // first step.
    //
    var stage_clock: stage_clock_module.StageClock = undefined;
    stage_clock_module.init_stage_clock(&stage_clock, io);
    const used_stage_clock: ?*stage_clock_module.StageClock = if (run_arguments.timings)
        &stage_clock
    else
        null;

    var error_report: compiler.ErrorReport = undefined;
    const executable = compiler.compile(
        gpa,
        io,
        run_arguments.source_path,
        .{
            .context = &disk_file_opener,
            .open_file = __run_open_file_callback,
            .close_file = __run_close_file_callback,
        },
        .{
            .parallel = run_arguments.parallel,
            .target = run_arguments.target,
            .stage_clock = used_stage_clock,
        },
        &error_report,
    ) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.EntryFileNotFound => {
            try __run_report_entry_file(stderr, run_arguments.source_path, "FileNotFound");
            return 1;
        },
        error.EntryFileUnreadable => {
            try __run_report_entry_file(stderr, run_arguments.source_path, "FileUnreadable");
            return 1;
        },
        error.InvalidSyntax, error.InvalidProgram => {
            defer gpa.free(error_report.module_path);
            try stderr.print("{s}:{d}:{d}: {s}\n", .{
                error_report.module_path,
                error_report.location.line,
                error_report.location.column,
                error_report.message,
            });
            return 1;
        },
    };
    defer gpa.free(executable);
    stage_clock_module.mark_stage_done(used_stage_clock, .free);

    __run_write_executable(
        io,
        directory,
        run_arguments.executable_path,
        executable,
        executable_write_chunk_length,
    ) catch |err| {
        try stderr.print(
            "jsn: Cannot write '{s}': {t}. Check that its directory exists and can be written.\n",
            .{
                run_arguments.executable_path,
                err,
            },
        );
        return 1;
    };
    assert(executable.len > 0);
    stage_clock_module.mark_stage_done(used_stage_clock, .write);
    if (run_arguments.timings) {
        try stage_clock_module.write_stage_timings(&stage_clock, run_arguments.target, stderr);
    }
    return 0;
}

//
// Is the most bytes of the executable that one write to its file carries. A single write of a
// whole 100 MiB executable takes about 0.66 s on the Windows runner, while the same bytes written
// 8 MiB at a time take about 0.03 s, and the smaller writes cost nothing on the other platforms.
//
pub const executable_write_chunk_length: usize = 8 * 1024 * 1024;

//
// Writes `executable` to a new executable file at `sub_path` in `directory`, replacing any file
// there, `chunk_length` bytes at a time, so no single write is large enough to be slow.
//
pub fn __run_write_executable(
    io: std.Io,
    directory: std.Io.Dir,
    sub_path: []const u8,
    executable: []const u8,
    chunk_length: usize,
) !void {
    assert(chunk_length > 0);
    var file = try directory.createFile(io, sub_path, .{
        .permissions = .executable_file,
    });
    defer file.close(io);
    var written: usize = 0;
    while (written < executable.len) {
        const chunk_end = @min(written + chunk_length, executable.len);
        try file.writeStreamingAll(io, executable[written..chunk_end]);
        written = chunk_end;
    }
}

//
// Prints on `stderr` that the entry file at `source_path` cannot be loaded, and why, so run
// reports both ways an entry file fails in the same words.
//
pub fn __run_report_entry_file(
    stderr: *std.Io.Writer,
    source_path: []const u8,
    reason: []const u8,
) std.Io.Writer.Error!void {
    assert(source_path.len > 0);
    assert(reason.len > 0);

    try stderr.print(
        "jsn: Cannot read '{s}': {s}. Check that the file exists and can be read.\n",
        .{
            source_path,
            reason,
        },
    );
}

//
// What the command line asks run to do.
//
pub const RunArguments = struct {
    //
    // The path of the entry file.
    //
    source_path: []const u8,

    //
    // The path to write the executable to.
    //
    executable_path: []const u8,

    //
    // The most files to load at once.
    //
    parallel: u32,

    //
    // The platform to write the executable for.
    //
    target: target_module.Target,

    //
    // Whether to print the time of each stage of the compile.
    //
    timings: bool,
};

//
// Why __run_parse_arguments could not make sense of the command line.
//
pub const ArgumentError = error{
    //
    // The command line is not its options, each at most once, followed by two paths.
    //
    WrongArgumentCount,

    //
    // The count after `--parallel` is not a whole number from 1 to compiler.parallel_max.
    //
    InvalidParallelCount,

    //
    // The name after `--target` is not the name of a target.
    //
    InvalidTarget,
};

//
// Reads `arguments`, the program name then `[--parallel <count>] [--target <target>] [--timings]
// <source.js> <executable>`, with the options in any order, into `run_arguments`, so run knows
// what to compile, or returns why the command line is wrong.
//
pub fn __run_parse_arguments(
    arguments: []const [:0]const u8,
    run_arguments: *RunArguments,
) ArgumentError!void {
    var parallel: ?u32 = null;
    var target: ?target_module.Target = null;
    var timings = false;

    //
    // There are three options, each at most once, so the loop runs at most three times and stops
    // with two arguments left for the paths. --timings takes one argument and the others take two.
    //
    var index: u32 = 1;
    while (arguments.len - index > 2) {
        assert(index <= 5);
        const option = arguments[index];
        if (std.mem.eql(u8, option, "--timings") and !timings) {
            timings = true;
            index += 1;
            continue;
        }
        const value = arguments[index + 1];
        if (std.mem.eql(u8, option, "--parallel") and parallel == null) {
            parallel = __run_parse_arguments_count(value) orelse {
                return error.InvalidParallelCount;
            };
        } else {
            if (std.mem.eql(u8, option, "--target") and target == null) {
                target = target_module.parse_target_name(value) orelse {
                    return error.InvalidTarget;
                };
            } else {
                return error.WrongArgumentCount;
            }
        }
        index += 2;
    }
    if (arguments.len - index != 2) {
        return error.WrongArgumentCount;
    }
    run_arguments.* = .{
        .source_path = arguments[index],
        .executable_path = arguments[index + 1],
        .parallel = parallel orelse compiler.parallel_default,
        .target = target orelse target_module.host_target,
        .timings = timings,
    };
    assert(run_arguments.parallel >= 1);
    assert(run_arguments.parallel <= compiler.parallel_max);
}

//
// Reads `text` as a count for `--parallel`: decimal digits only, from 1 to compiler.parallel_max.
// Returns null for anything else, so a sign, a space or an underscore is an error.
//
pub fn __run_parse_arguments_count(text: []const u8) ?u32 {
    if (text.len == 0) {
        return null;
    }
    var count: u32 = 0;
    for (text) |byte| {
        if (!std.ascii.isDigit(byte)) {
            return null;
        }
        count = count * 10 + (byte - '0');
        if (count > compiler.parallel_max) {
            return null;
        }
    }
    if (count == 0) {
        return null;
    }
    assert(count <= compiler.parallel_max);
    return count;
}

//
// Where __run_open_file_callback opens files: the directory run works in, with the Io to read it.
//
pub const RunDiskFileOpener = struct {
    //
    // The Io run was given, which every file access needs.
    //
    io: std.Io,

    //
    // The directory the paths are relative to.
    //
    directory: std.Io.Dir,
};

//
// One file __run_open_file_callback opened, with the reader the compiler streams it through.
//
pub const RunOpenFile = struct {
    //
    // The open file, closed by __run_close_file_callback.
    //
    file: std.Io.File,

    //
    // Reads the file through the buffer the compiler gave.
    //
    reader: std.Io.File.Reader,
};

//
// Opens the file at `path` for the compiler, through the RunDiskFileOpener `context` points at,
// so run can give the compiler a file opener that opens files on disk. Returns the stream of the
// file, reading through `buffer`, or the compiler.OpenFileError that tells the person what is
// wrong with the path.
//
pub fn __run_open_file_callback(
    context: *const anyopaque,
    gpa: Allocator,
    path: []const u8,
    buffer: []u8,
) compiler.OpenFileError!*std.Io.Reader {
    assert(path.len > 0);
    assert(buffer.len > 0);

    const disk_file_opener: *const RunDiskFileOpener = @ptrCast(@alignCast(context));
    const io = disk_file_opener.io;
    const open_file = try gpa.create(RunOpenFile);
    errdefer gpa.destroy(open_file);
    open_file.file = disk_file_opener.directory.openFile(io, path, .{}) catch |err| {
        switch (err) {
            error.FileNotFound => return error.FileNotFound,
            else => return error.FileUnreadable,
        }
    };
    open_file.reader = open_file.file.reader(io, buffer);
    return &open_file.reader.interface;
}

//
// Closes a file __run_open_file_callback opened and frees its RunOpenFile.
//
pub fn __run_close_file_callback(
    context: *const anyopaque,
    gpa: Allocator,
    reader: *std.Io.Reader,
) void {
    const disk_file_opener: *const RunDiskFileOpener = @ptrCast(@alignCast(context));
    const file_reader: *std.Io.File.Reader = @fieldParentPtr("interface", reader);
    const open_file: *RunOpenFile = @fieldParentPtr("reader", file_reader);
    assert(open_file.reader.file.handle == open_file.file.handle);
    open_file.file.close(disk_file_opener.io);
    gpa.destroy(open_file);
}

test {
    _ = @import("main.test.zig");

    //
    // Zig runs only the tests of files the test binary refers to, so this block refers to every
    // module of the compiler.
    //
    _ = aarch64_code;
    _ = aarch64_encoder;
    _ = ast;
    _ = code_generator;
    _ = code_place;
    _ = compiler;
    _ = diagnostic_module;
    _ = elf_header;
    _ = macho_code_signature;
    _ = macho_file;
    _ = measure;
    _ = parser;
    _ = pe_file;
    _ = resolver;
    _ = stage_clock_module;
    _ = target_module;
    _ = tokenizer;
    _ = x86_64_code;
    _ = x86_64_encoder;
}
