//
// Tests for data-url.zig. The expected values are what node v26.15.0's loader gives for the same
// URLs.
//

const std = @import("std");
const data_url = @import("data-url.zig");

const testing = std.testing;

test "format_of gives the format of a MIME type" {
    for ([_]struct { []const u8, data_url.Format }{
        .{ "data:text/javascript,1", .module },
        .{ "data:application/javascript;charset=utf-8,1", .module },
        .{ "data:TEXT/JavaScript,1", .module },
        .{ "data:text/javascript;base64,MQ==", .module },
        .{ "data:application/json,1", .json },
        .{ "data:application/wasm,1", .wasm },
        .{ "data:text/plain,1", .unknown },
        .{ "data:,1", .unknown },
        .{ "data:text/javascript", .unknown },
        .{ "data:text/;x,1", .unknown },
    }) |case| {
        try std.testing.expectEqual(case[1], data_url.format_of(case[0]));
    }
    try std.testing.expect(data_url.is_data_url("data:,"));
    try std.testing.expect(!data_url.is_data_url("/data:,"));
}

test "body_of gives the bytes of a data: URL" {
    const gpa = std.testing.allocator;
    for ([_]struct { []const u8, ?[]const u8 }{
        .{ "data:text/javascript,a%20b%2", "a b%2" },
        .{ "data:text/javascript,a%zz%+1#rest", "a%zz%+1" },
        .{ "data:text/javascript,a?b,c", "a?b,c" },
        .{ "data:text/javascript;base64,aGVs%20bG8=", "hello" },
        .{ "data:text/javascript; base64,aGVsbG8", "hello" },
        .{ "data:text/javascript;base64,aGVsbG9", "hello" },
        .{ "data:text/javascript;base64,a", null },
        .{ "data:text/javascript;base64,a*==", null },
        .{ "data:text/javascript;base64,", "" },
        .{ "data:text/javascript", null },
    }) |case| {
        const body = try data_url.body_of(gpa, case[0]);
        defer if (body) |bytes| gpa.free(bytes);
        if (case[1]) |expected| {
            try std.testing.expectEqualStrings(expected, body.?);
        } else {
            try std.testing.expect(body == null);
        }
    }
}

test "unknown_extension finds the extension node's loader refuses" {
    const cases = [_]struct { []const u8, ?[]const u8 }{
        .{ "/work/a.js", null },
        .{ "/work/a.mts", null },
        .{ "/work/a.tsx", null },
        .{ "/work/data.json", null },
        .{ "/work/readme.txt", ".txt" },
        .{ "C:\\work\\readme.md", ".md" },
        .{ "/work/a.b/plain", null },
        .{ "/work/.hidden", null },
        .{ "/work/.hidden.css", ".css" },
        .{ "/work/a.", "." },
        .{ "plain", null },
    };
    for (cases) |case| {
        const found = data_url.unknown_extension(case[0]);
        if (case[1]) |extension| {
            try testing.expectEqualStrings(extension, found.?);
        } else {
            try testing.expectEqual(null, found);
        }
    }
}
