//
// The jsn command: compiles a jsn program, from its entry file and the files it imports, into a
// Linux x86_64 executable, reporting each problem on standard error with a nonzero exit code.
//

const std = @import("std");
const ast = @import("lib/ast.zig");
const code_generator = @import("lib/code-generator.zig");
const compiler = @import("lib/compiler.zig");
const diagnostic_module = @import("lib/diagnostic.zig");
const elf_header = @import("lib/elf-header.zig");
const parser = @import("lib/parser.zig");
const resolver = @import("lib/resolver.zig");
const tokenizer = @import("lib/tokenizer.zig");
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
    \\Usage: jsn [--parallel <count>] <source.js> <executable>
    \\Compiles the jsn program <source.js> into the Linux x86_64 executable <executable>.
    \\
;

//
// Compiles the program whose entry file the arguments name into the executable they name, both
// relative to `directory`, reading the files it imports from `directory` too. `gpa` must be safe
// to use from several threads, because the compiler loads files in parallel. Returns the exit
// code for the process: 0 on success, 1 when a file cannot be read or written or the program has
// an error, and 2 when the arguments are wrong. Each problem is reported on `stderr`.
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
        }
        try stderr.writeAll(usage_text);
        return 2;
    };

    const disk_file_opener: RunDiskFileOpener = .{
        .io = io,
        .directory = directory,
    };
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

    directory.writeFile(io, .{
        .sub_path = run_arguments.executable_path,
        .data = executable,
        .flags = .{
            .permissions = .executable_file,
        },
    }) catch |err| {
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
    return 0;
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
};

//
// Why __run_parse_arguments could not make sense of the command line.
//
pub const ArgumentError = error{
    //
    // The command line has neither two paths nor `--parallel <count>` and two paths.
    //
    WrongArgumentCount,

    //
    // The count after `--parallel` is not a whole number from 1 to compiler.parallel_max.
    //
    InvalidParallelCount,
};

//
// Reads `arguments`, the program name then `[--parallel <count>] <source.js> <executable>`, into
// `run_arguments`, so run knows what to compile, or returns why the command line is wrong.
//
pub fn __run_parse_arguments(
    arguments: []const [:0]const u8,
    run_arguments: *RunArguments,
) ArgumentError!void {
    if (arguments.len == 3) {
        run_arguments.* = .{
            .source_path = arguments[1],
            .executable_path = arguments[2],
            .parallel = compiler.parallel_default,
        };
        return;
    }
    if (arguments.len != 5) {
        return error.WrongArgumentCount;
    }
    if (!std.mem.eql(u8, arguments[1], "--parallel")) {
        return error.WrongArgumentCount;
    }
    const parallel = __run_parse_arguments_count(arguments[2]) orelse {
        return error.InvalidParallelCount;
    };
    run_arguments.* = .{
        .source_path = arguments[3],
        .executable_path = arguments[4],
        .parallel = parallel,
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
    _ = ast;
    _ = code_generator;
    _ = compiler;
    _ = diagnostic_module;
    _ = elf_header;
    _ = parser;
    _ = resolver;
    _ = tokenizer;
    _ = x86_64_encoder;
}
