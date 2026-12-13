//
// Tests the names, processors and operating systems of the targets, and that the host target is
// the platform the tests run on.
//

const std = @import("std");
const builtin = @import("builtin");
const target_module = @import("target.zig");

const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const Target = target_module.Target;

//
// Checks every target's name, processor and operating system against a table written out by hand
// from Zig's target names.
//
test "target_name, target_processor and target_operating_system for every target" {
    const Expected = struct {
        target: Target,
        name: []const u8,
        processor: target_module.Processor,
        operating_system: target_module.OperatingSystem,
    };
    const table = [_]Expected{
        .{
            .target = .x86_64_linux,
            .name = "x86_64-linux",
            .processor = .x86_64,
            .operating_system = .linux,
        },
        .{
            .target = .aarch64_linux,
            .name = "aarch64-linux",
            .processor = .aarch64,
            .operating_system = .linux,
        },
        .{
            .target = .x86_64_macos,
            .name = "x86_64-macos",
            .processor = .x86_64,
            .operating_system = .macos,
        },
        .{
            .target = .aarch64_macos,
            .name = "aarch64-macos",
            .processor = .aarch64,
            .operating_system = .macos,
        },
        .{
            .target = .x86_64_windows,
            .name = "x86_64-windows",
            .processor = .x86_64,
            .operating_system = .windows,
        },
        .{
            .target = .aarch64_windows,
            .name = "aarch64-windows",
            .processor = .aarch64,
            .operating_system = .windows,
        },
    };
    try expectEqual(std.enums.values(Target).len, table.len);
    for (table) |expected| {
        try expectEqualStrings(expected.name, target_module.target_name(expected.target));
        try expectEqual(expected.processor, target_module.target_processor(expected.target));
        try expectEqual(
            expected.operating_system,
            target_module.target_operating_system(expected.target),
        );
    }
}

//
// Checks parse_target_name reads every name target_name gives back to its target, and refuses
// names that are close to a target's name but not one.
//
test "parse_target_name reads each target's name and refuses others" {
    for (std.enums.values(Target)) |target| {
        try expectEqual(target, target_module.parse_target_name(target_module.target_name(target)));
    }
    try expectEqual(null, target_module.parse_target_name(""));
    try expectEqual(null, target_module.parse_target_name("x86_64_linux"));
    try expectEqual(null, target_module.parse_target_name("x86_64-linux-gnu"));
    try expectEqual(null, target_module.parse_target_name("arm64-macos"));
    try expectEqual(null, target_module.parse_target_name("X86_64-LINUX"));
}

//
// Checks the host target matches the processor and operating system the test binary was built
// for.
//
test "host_target is the platform the tests run on" {
    const host = target_module.host_target;
    try expectEqualStrings(
        @tagName(builtin.cpu.arch),
        @tagName(target_module.target_processor(host)),
    );
    try expectEqualStrings(
        @tagName(builtin.os.tag),
        @tagName(target_module.target_operating_system(host)),
    );
}
