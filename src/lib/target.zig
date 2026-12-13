//
// Names the platforms jsn writes executables for, so every stage that differs between them, the
// machine code, the file format and the way a program writes and exits, can switch on one value.
// The names are the ones Zig's own -target option uses.
//

const std = @import("std");
const builtin = @import("builtin");

const assert = std.debug.assert;

//
// A platform jsn writes executables for: one operating system on one processor.
//
pub const Target = enum {
    x86_64_linux,
    aarch64_linux,
    x86_64_macos,
    aarch64_macos,
    x86_64_windows,
    aarch64_windows,
};

//
// The processor a target runs on, which decides the machine code.
//
pub const Processor = enum {
    x86_64,
    aarch64,
};

//
// The operating system a target runs on, which decides the file format and how the program
// writes and exits.
//
pub const OperatingSystem = enum {
    linux,
    macos,
    windows,
};

//
// The target jsn writes executables for when the command line names none: the platform the
// compiler itself was built for, so an executable it writes runs where it ran. Building the
// compiler for any other platform is a compile error, because it could write no executable that
// runs there.
//
pub const host_target: Target = switch (builtin.os.tag) {
    .linux => switch (builtin.cpu.arch) {
        .x86_64 => .x86_64_linux,
        .aarch64 => .aarch64_linux,
        else => @compileError("jsn runs on x86_64 and aarch64 only."),
    },
    .macos => switch (builtin.cpu.arch) {
        .x86_64 => .x86_64_macos,
        .aarch64 => .aarch64_macos,
        else => @compileError("jsn runs on x86_64 and aarch64 only."),
    },
    .windows => switch (builtin.cpu.arch) {
        .x86_64 => .x86_64_windows,
        .aarch64 => .aarch64_windows,
        else => @compileError("jsn runs on x86_64 and aarch64 only."),
    },
    else => @compileError("jsn runs on Linux, macOS and Windows only."),
};

//
// Returns the processor `target` runs on, so the code generator picks its machine code.
//
pub fn target_processor(target: Target) Processor {
    const processor: Processor = switch (target) {
        .x86_64_linux, .x86_64_macos, .x86_64_windows => .x86_64,
        .aarch64_linux, .aarch64_macos, .aarch64_windows => .aarch64,
    };
    assert(std.mem.startsWith(u8, target_name(target), @tagName(processor)));
    return processor;
}

//
// Returns the operating system `target` runs on, so the code generator picks its file format and
// the way the program writes and exits.
//
pub fn target_operating_system(target: Target) OperatingSystem {
    const operating_system: OperatingSystem = switch (target) {
        .x86_64_linux, .aarch64_linux => .linux,
        .x86_64_macos, .aarch64_macos => .macos,
        .x86_64_windows, .aarch64_windows => .windows,
    };
    assert(std.mem.endsWith(u8, target_name(target), @tagName(operating_system)));
    return operating_system;
}

//
// Returns the name of `target` as Zig's -target option and jsn's --target option spell it, such
// as "aarch64-macos", for the usage text and the error that names an unknown target.
//
pub fn target_name(target: Target) []const u8 {
    const name = switch (target) {
        .x86_64_linux => "x86_64-linux",
        .aarch64_linux => "aarch64-linux",
        .x86_64_macos => "x86_64-macos",
        .aarch64_macos => "aarch64-macos",
        .x86_64_windows => "x86_64-windows",
        .aarch64_windows => "aarch64-windows",
    };
    assert(std.mem.indexOfScalar(u8, name, '-') != null);
    assert(name.len == @tagName(target).len);
    return name;
}

//
// Returns the target `name` names, as target_name spells it, or null when it names none, so the
// command line can read --target.
//
pub fn parse_target_name(name: []const u8) ?Target {
    for (std.enums.values(Target)) |target| {
        if (std.mem.eql(u8, name, target_name(target))) {
            assert(name.len > 0);
            return target;
        }
    }
    return null;
}

test {
    _ = @import("target.test.zig");
}
