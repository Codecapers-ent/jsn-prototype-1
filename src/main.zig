//
// The jsn command: reads a jsn source file, compiles it and writes the Linux x86_64 executable,
// reporting each problem on standard error with a nonzero exit code.
//

const std = @import("std");
const ast = @import("lib/ast.zig");
const code_generator = @import("lib/code-generator.zig");
const compiler = @import("lib/compiler.zig");
const diagnostic_module = @import("lib/diagnostic.zig");
const elf_header = @import("lib/elf-header.zig");
const parser = @import("lib/parser.zig");
const tokenizer = @import("lib/tokenizer.zig");
const x86_64_encoder = @import("lib/x86-64-encoder.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const Diagnostic = diagnostic_module.Diagnostic;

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
// Compiles the source file named by `arguments[1]` to the executable `arguments[2]`, both relative
// to `directory`, and returns the exit code for the process: 0 on success, 1 when a file cannot be
// read or written or the source has a syntax error, and 2 when the arguments are wrong. Each
// problem is reported on `stderr`.
//
pub fn run(
    io: std.Io,
    gpa: Allocator,
    directory: std.Io.Dir,
    arguments: []const [:0]const u8,
    stderr: *std.Io.Writer,
) (Allocator.Error || std.Io.Writer.Error)!u8 {
    if (arguments.len != 3) {
        try stderr.writeAll(
            \\Usage: jsn <source.js> <executable>
            \\Compiles the jsn program <source.js> into the Linux x86_64 executable <executable>.
            \\
        );
        return 2;
    }
    const source_path = arguments[1];
    const executable_path = arguments[2];

    const source = directory.readFileAlloc(
        io,
        source_path,
        gpa,
        .limited(compiler.source_size_max + 1),
    ) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.StreamTooLong => {
            try stderr.print("jsn: '{s}' is larger than the limit of {d} bytes.\n", .{
                source_path,
                compiler.source_size_max,
            });
            return 1;
        },
        else => {
            try stderr.print(
                "jsn: Cannot read '{s}': {t}. Check that the file exists and can be read.\n",
                .{
                    source_path,
                    err,
                },
            );
            return 1;
        },
    };
    defer gpa.free(source);

    assert(source.len <= compiler.source_size_max);

    var diagnostic: Diagnostic = undefined;
    const executable = compiler.compile(gpa, source, &diagnostic) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidSyntax => {
            const location = diagnostic_module.source_location(source, diagnostic.offset);
            try stderr.print("{s}:{d}:{d}: {s}\n", .{
                source_path,
                location.line,
                location.column,
                diagnostic.message,
            });
            return 1;
        },
    };
    defer gpa.free(executable);

    directory.writeFile(io, .{
        .sub_path = executable_path,
        .data = executable,
        .flags = .{
            .permissions = .executable_file,
        },
    }) catch |err| {
        try stderr.print(
            "jsn: Cannot write '{s}': {t}. Check that its directory exists and can be written.\n",
            .{
                executable_path,
                err,
            },
        );
        return 1;
    };
    assert(executable.len > 0);
    return 0;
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
    _ = tokenizer;
    _ = x86_64_encoder;
}
