const std = @import("std");
const testing = std.testing;
const regexp_validator = @import("regexp-validator.zig");

fn expect_valid(literal: []const u8) !void {
    const problem = try regexp_validator.check_literal(testing.allocator, literal);
    if (problem) |value| {
        std.debug.print("{s}: {s}\n", .{ literal, value.message });
        return error.TestUnexpectedResult;
    }
}

fn expect_invalid(literal: []const u8) !void {
    const problem = try regexp_validator.check_literal(testing.allocator, literal);
    if (problem == null) {
        std.debug.print("{s} was accepted\n", .{literal});
        return error.TestUnexpectedResult;
    }
}

test "check_literal accepts valid patterns in every mode" {
    const valid = [_][]const u8{
        "/a|b*c+?d{1,2}e{3,}f{4}/", "/(?:x)(?=y)(?!z)(?<=w)(?<!v)/", "/^$\\b\\B./",
        "/(?<name>a)\\k<name>/",     "/(?<a>x)|(?<a>y)/",                "/\\1(a)/",
        "/[a-z\\d\\-]/u",            "/\\u{1F600}/u",                     "/\\uD83D\\uDE00/u",
        "/\\p{L}\\P{Script=Greek}/u", "/\\p{RGI_Emoji}/v",                 "/[\\p{L}--[a-z]]/v",
        "/[[a-z]&&[aeiou]]/v",       "/[\\q{abc|d}]/v",                   "/(?i:a)(?-m:b)(?s-i:c)/",
        "/{/",                       "/a{/",                              "/]/",
        "/\\c/",                     "/[\\c_]/",                          "/\\07\\8/",
        "/\\x\\u/",                  "/(?=a)*/",                          "/\\k/",
        "/(?<$\\u0061>.)/",          "/[\\b]\\0/u",                       "/(?<\u{1D400}>.)/",
        "/=a/",                      "/[]/v",                             "/[^\\d]/v",
    };
    for (valid) |literal| {
        try expect_valid(literal);
    }
}

test "check_literal rejects early errors" {
    const invalid = [_][]const u8{
        "/a**/",                "/+/",                  "/a{2,1}/",             "/{1}/",
        "/(/",                  "/)/u",                 "/]/u",                 "/a{/u",
        "/[b-a]/",              "/[\\d-a]/u",           "/\\u{110000}/u",       "/\\p{Unknown}/u",
        "/\\p{Script=Nope}/u",  "/\\P{RGI_Emoji}/v",    "/[^\\p{RGI_Emoji}]/v", "/(?<a>x)(?<a>y)/",
        "/(?<a>.)\\k<b>/",      "/(?<a>.)\\k/",         "/(?<1>.)/",            "/(?=a)*/u",
        "/\\2(a)/u",            "/\\c/u",               "/\\x1/u",              "/\\u12/u",
        "/(?ii:a)/",            "/(?-:a)/",             "/(?x:a)/",             "/[a&&&b]/v",
        "/[(]/v",               "/\\q{a}/v",            "/[\\q{a/v",            "/[a--]/v",
        "/[\u{1F600}-\u{1F601}]/",
    };
    for (invalid) |literal| {
        try expect_invalid(literal);
    }
}

test "check reports invalid UTF-8" {
    const problem = try regexp_validator.check(testing.allocator, "\xFF", "");
    try testing.expect(problem != null);
}

test "check_literal reads every kind of character and class escape" {
    const valid = [_][]const u8{
        "/\\f\\n\\r\\t\\v\\cA\\cz/", "/\\x0A\\xAf\\xFF/",   "/a{01,2}b{1,10}/", "/\\p/",
        "/\\p{gc=Lu}/u",             "/\\/\\.\\$/u",         "/[\\n\\t]/",       "/[\\n]/v",
        "/[\\&\\-\\~]/v",            "/[\\b]/v",             "/[a!]/v",
    };
    for (valid) |literal| {
        try expect_valid(literal);
    }
    const invalid = [_][]const u8{ "/\\00/u", "/[\\z]/u", "/[!!]/v", "/a{10,2}/" };
    for (invalid) |literal| {
        try expect_invalid(literal);
    }
}

fn check_named_groups(gpa: std.mem.Allocator) !void {
    _ = try regexp_validator.check_literal(gpa, "/(?<first>a)|(?<first>b)\\k<first>/u");
}

test "check_literal returns OutOfMemory when an allocation fails" {
    try testing.checkAllAllocationFailures(testing.allocator, check_named_groups, .{});
}
