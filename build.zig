//
// Builds the jsn compiler, the measure command the performance tests time compiles with, and their
// unit tests.
//
//   zig build          builds the compiler into zig-out/bin/jsn and measure beside it
//   zig build test     runs every unit test
//
// Every binary is built with the LLVM backend, because kcov reads the line tables LLVM writes;
// the line tables of Zig's own backend give kcov no lines to count. scripts/test-coverage.sh runs
// each binary under kcov.
//
// On Windows on aarch64 the default target is aarch64-windows-gnu, named outright, rather than the
// native one. The aarch64-windows Zig 0.16.0 compiler stops with exit code 5 when it builds for
// the native target on the windows-11-arm runner. Other projects work around this Zig 0.16 crash
// on Windows on aarch64 (Zig issue 31865 on Codeberg, fixed in Zig 0.17) by naming the target, as
// this does. Named outright, the target is the same operating system, processor and ABI, built for
// the baseline aarch64 processor, so it is still a native build that runs where it is built.
//

const std = @import("std");
const builtin = @import("builtin");

//
// Returns the target `zig build` builds for when no -Dtarget is given: aarch64-windows-gnu on
// Windows on aarch64, as the comment at the top explains, and the native target everywhere else.
//
pub fn default_target() std.Target.Query {
    if (builtin.os.tag == .windows and builtin.cpu.arch == .aarch64) {
        return .{ .cpu_arch = .aarch64, .os_tag = .windows, .abi = .gnu };
    }
    return .{};
}

//
// Registers the install steps for the compiler and measure and the test step for their unit tests.
//
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{ .default_target = default_target() });
    const optimize = b.standardOptimizeOption(.{});

    const compiler = b.addExecutable(.{
        .name = "jsn",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
        }),
        .use_llvm = true,
    });
    b.installArtifact(compiler);

    const measure = b.addExecutable(.{
        .name = "measure",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/measure.zig"),
            .target = target,
            .optimize = optimize,
        }),
        .use_llvm = true,
    });
    b.installArtifact(measure);

    const unit_tests = b.addTest(.{
        .name = "jsn-tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
        }),
        .use_llvm = true,
    });
    b.installArtifact(unit_tests);
    const test_step = b.step("test", "Run every unit test.");
    test_step.dependOn(&b.addRunArtifact(unit_tests).step);
}
