//
// Tests the parts of node-esm-resolve.zig that work on text alone: the segments a target may not
// hold, the order of the patterns in a package's maps and the match one gives. The program
// examples/module-formats/computed-packages checks the resolution itself against node.
//

const std = @import("std");
const esm_resolve = @import("node-esm-resolve.zig");

const testing = std.testing;

test "check_segments finds what node's two segment expressions match" {
    const cases = [_]struct { []const u8, bool, bool }{
        .{ "lib/index.js", false, false },
        .{ "lib//index.js", true, false },
        .{ "lib/../index.js", true, true },
        .{ "lib\\.\\index.js", true, true },
        .{ "lib/%2e%2E/index.js", true, true },
        .{ "a/Node_Modules/b", true, true },
        .{ "a/%6eode_modules/b", true, true },
        .{ "a/node_modules_kept/b", false, false },
        .{ "a/%2/b", false, false },
        .{ "a/...", false, false },
    };
    for (cases) |case| {
        const found = esm_resolve.check_segments(case[0]);
        try testing.expectEqual(case[1], found.is_invalid);
        try testing.expectEqual(case[2], found.is_named);
    }
}

test "is_array_index takes the keys an array would" {
    for ([_][]const u8{ "0", "7", "42", "4294967294" }) |key| {
        try testing.expect(esm_resolve.is_array_index(key));
    }
    for ([_][]const u8{ "", "01", "-1", "1.5", "a", "4294967295", "99999999999999999999999" }) |key| {
        try testing.expect(!esm_resolve.is_array_index(key));
    }
}

test "pattern_key_compare puts the more specific pattern first" {
    try testing.expectEqual(-1, esm_resolve.pattern_key_compare("./lib/inner/*", "./lib/*"));
    try testing.expectEqual(1, esm_resolve.pattern_key_compare("./lib/*", "./lib/inner/*"));
    try testing.expectEqual(-1, esm_resolve.pattern_key_compare("./lib/*.js", "./lib/*"));
    try testing.expectEqual(1, esm_resolve.pattern_key_compare("./lib/*", "./lib/*.js"));
    try testing.expectEqual(0, esm_resolve.pattern_key_compare("./lib/*.js", "./src/*.js"));
    try testing.expectEqual(1, esm_resolve.pattern_key_compare("./lib/", "./lib*/"));
}

test "best_match finds the most specific pattern and what its star stands for" {
    const names = [_][]const u8{ "./plain", "./*", "./lib/*", "./lib/*.js", "./two/*/*" };
    const cases = [_]struct { []const u8, []const u8, []const u8 }{
        .{ "./a", "./*", "a" },
        .{ "./lib/a", "./lib/*", "a" },
        .{ "./lib/a/b.js", "./lib/*.js", "a/b" },
        .{ "./two/a/b", "./*", "two/a/b" },
    };
    for (cases) |case| {
        const best = esm_resolve.best_match(&names, case[0]).?;
        try testing.expectEqualStrings(case[1], best.key);
        try testing.expectEqualStrings(case[2], best.subpath);
    }
    try testing.expectEqual(null, esm_resolve.best_match(&names, "#other"));
    try testing.expectEqual(null, esm_resolve.best_match(names[0..1], "./plain"));
}
