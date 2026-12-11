//
// Builds the jsn compiler and its unit tests.
//
//   zig build          builds the compiler into zig-out/bin/jsn
//   zig build test     runs every unit test
//
// Both binaries are built with the LLVM backend, because kcov reads the line tables LLVM writes;
// the line tables of Zig's own backend give kcov no lines to count. scripts/test-coverage.sh runs
// both binaries under kcov.
//

const std = @import("std");

//
// Registers the install step for the compiler and the test step for its unit tests.
//
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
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
