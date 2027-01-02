//
// Tests bun-semver-core.zig: versions against ranges, and the order of versions, with the results
// Bun 1.4.5 gives.
//

const std = @import("std");
const semver = @import("bun-semver-core.zig");

const testing = std.testing;

test "satisfies gives Bun's results" {
    const Case = struct { version: []const u8, range: []const u8, expected: bool };
    const cases = [_]Case{
        .{ .version = "1.2.3", .range = "^1.0.0", .expected = true },
        .{ .version = "2.0.0", .range = "~1.2", .expected = false },
        .{ .version = "1.0.0-beta.1", .range = "^1.0.0", .expected = false },
        .{ .version = "3.1.4", .range = ">=3 <4", .expected = true },
        .{ .version = "1.5.0", .range = "1.x || 2.x", .expected = true },
        .{ .version = "1.0.0", .range = "*", .expected = true },
        .{ .version = "1.5.0", .range = "1.0.0 - 2.x", .expected = true },
        .{ .version = "1.0.0-beta.2", .range = ">=1.0.0-beta.1", .expected = true },
    };
    for (cases) |case| {
        const result = try semver.satisfies(testing.allocator, case.version, case.range);
        try testing.expectEqual(case.expected, result);
    }
}

test "order puts a prerelease before its version" {
    try testing.expectEqual(.lt, semver.order("1.0.0-alpha", "1.0.0").order);
    try testing.expectEqual(.gt, semver.order("1.10.0", "1.2.0").order);
    try testing.expectEqualStrings("nope", semver.order("nope", "1.2.0").invalid);
}
