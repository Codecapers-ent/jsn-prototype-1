//
// Tests for regexp-engine.zig.
//

const std = @import("std");
const engine = @import("regexp-engine.zig");
const unicode_properties = @import("unicode-properties.zig");

const testing = std.testing;

fn units(comptime text: []const u8) []const u16 {
    return std.unicode.utf8ToUtf16LeStringLiteral(text);
}

fn first_match(comptime pattern: []const u8, comptime input: []const u8, expected: []const i64) !void {
    var message: []const u8 = "";
    var program = try engine.compile(testing.allocator, units(pattern), .{}, &message);
    defer program.deinit(testing.allocator);
    const captures = try testing.allocator.alloc(i64, program.capture_count * 2);
    defer testing.allocator.free(captures);
    var position: usize = 0;
    while (position <= units(input).len) : (position += 1) {
        if (try engine.match_at(&program, units(input), position, captures)) {
            try testing.expectEqualSlices(i64, expected, captures);
            return;
        }
    }
    return error.NoMatch;
}

test "match_at finds groups, lookarounds, lazy repeats and backreferences" {
    try first_match("a(b+)c", "xabbbc", &.{ 1, 6, 2, 5 });
    try first_match("(?<y>\\d{4})-(\\d\\d)", "on 2024-05", &.{ 3, 10, 3, 7, 8, 10 });
    try first_match("(?<=\\$)\\d+", "cost $42", &.{ 6, 8 });
    try first_match("^(a+)+$", "aaaa", &.{ 0, 4, 0, 4 });
    try first_match("(a)|b", "b", &.{ 0, 1, -1, -1 });
    try first_match("x*?y", "xxy", &.{ 0, 3 });
    try first_match("(\\w)\\1", "hello", &.{ 2, 4, 2, 3 });
    try first_match("[^a-c]+", "abcxyz", &.{ 3, 6 });
    try first_match("(?!foo)\\w+", "foobar", &.{ 1, 6 });
}

test "compile reports syntax errors" {
    var message: []const u8 = "";
    try testing.expectError(error.Syntax, engine.compile(testing.allocator, units("(a"), .{}, &message));
    try testing.expectError(error.Syntax, engine.compile(testing.allocator, units("*"), .{}, &message));
}

fn unicode_match(comptime pattern: []const u8, comptime input: []const u8, flags: engine.Flags) !bool {
    var message: []const u8 = "";
    var program = try engine.compile(testing.allocator, units(pattern), flags, &message);
    defer program.deinit(testing.allocator);
    const captures = try testing.allocator.alloc(i64, program.capture_count * 2);
    defer testing.allocator.free(captures);
    var position: usize = 0;
    while (position <= units(input).len) : (position += 1) {
        if (try engine.match_at(&program, units(input), position, captures)) {
            return true;
        }
    }
    return false;
}

test "property escapes match General_Category, Script, Script_Extensions and binary properties" {
    const u: engine.Flags = .{ .unicode = true };
    try testing.expect(try unicode_match("^\\p{L}$", "é", u));
    try testing.expect(try unicode_match("^\\p{Letter}$", "Ж", u));
    try testing.expect(!try unicode_match("^\\p{gc=Lu}$", "a", u));
    try testing.expect(try unicode_match("^\\p{General_Category=Lowercase_Letter}$", "a", u));
    try testing.expect(try unicode_match("^\\p{Script=Greek}+$", "αβγ", u));
    try testing.expect(try unicode_match("^\\p{sc=Grek}$", "Ω", u));
    try testing.expect(try unicode_match("^\\p{scx=Grek}$", "Ω", u));
    try testing.expect(try unicode_match("^\\p{Script_Extensions=Latin}$", "a", u));
    try testing.expect(try unicode_match("^\\p{Emoji_Presentation}$", "😀", u));
    try testing.expect(try unicode_match("^\\P{L}$", "-", u));
    try testing.expect(!try unicode_match("^\\P{L}$", "a", u));
    try testing.expect(try unicode_match("^\\P{Any}$|x", "x", u));
    try testing.expect(try unicode_match("^[\\p{Nd}]+$", "1٣", u));
    try testing.expect(try unicode_match("^\\p{L}$", "p", .{}) == false);
    try testing.expect(try unicode_match("^\\p{L}$", "p{L}", .{}));
}

test "property escapes reject unknown names" {
    const u: engine.Flags = .{ .unicode = true };
    const bad = [_][]const u8{ "\\p{NotAProperty}", "\\p{L", "\\pL", "\\p{gc=Nope}", "\\p{Foo=L}", "\\p{sc=Grek}x\\p{a-b}", "\\p{Script=}" };
    inline for (bad) |pattern| {
        var message: []const u8 = "";
        try testing.expectError(error.Syntax, engine.compile(testing.allocator, units(pattern), u, &message));
    }
}

test "v-flag classes support nesting, subtraction, intersection and string literals" {
    const v: engine.Flags = .{ .unicode_sets = true };
    try testing.expect(!try unicode_match("[\\p{L}--[a-z]]", "a", v));
    try testing.expect(try unicode_match("[\\p{L}--[a-z]]", "Q", v));
    try testing.expect(try unicode_match("^[\\w&&\\d]+$", "123", v));
    try testing.expect(!try unicode_match("[\\w&&\\d]", "abc", v));
    try testing.expect(!try unicode_match("[[a-z]--[y]]", "y", v));
    try testing.expect(try unicode_match("^[[a-z]--[y]--[q]]$", "x", v));
    try testing.expect(try unicode_match("^[\\q{abc|d}]$", "abc", v));
    try testing.expect(try unicode_match("^[\\q{abc|d}x]$", "x", v));
    try testing.expect(try unicode_match("^[\\q{abc|}]$", "", v));
    try testing.expect(try unicode_match("^[\\q{ab}&&[\\q{ab|cd}]]$", "ab", v));
    try testing.expect(!try unicode_match("^[\\q{ab|cd}--\\q{ab}]$", "ab", v));
    try testing.expect(try unicode_match("^[\\q{\\x41b}]$", "Ab", v));
    try testing.expect(try unicode_match("^[^[a-c]]$", "d", v));
    try testing.expect(!try unicode_match("^[^a-c]$", "b", v));
    try testing.expect(try unicode_match("^[]$|z", "z", v));
    try testing.expect(try unicode_match("^[[^a][a]]$", "a", v));
    try testing.expect(try unicode_match("^[😀-😂]$", "😁", v));
    try testing.expect(try unicode_match("^[\\d--[5-9]--0]+$", "1234", v));
    const bad = [_][]const u8{ "[a&&b--c]", "[a--b&&c]", "[ab--c]", "[^\\q{ab}]", "[a-\\d]", "[z-a]", "[(]", "[a", "[\\q{a", "[\\qa]", "[a&&", "[\\q{\\", "[\\q{a\\" };
    inline for (bad) |pattern| {
        var message: []const u8 = "";
        try testing.expectError(error.Syntax, engine.compile(testing.allocator, units(pattern), v, &message));
    }
}

test "modifier groups turn ignoreCase, multiline and dotAll on or off inside the group" {
    try testing.expect(try unicode_match("a(?i:b)c", "aBc", .{}));
    try testing.expect(!try unicode_match("a(?i:b)c", "aBC", .{}));
    try testing.expect(try unicode_match("(?-i:a)b", "aB", .{ .ignore_case = true }));
    try testing.expect(!try unicode_match("(?-i:a)b", "AB", .{ .ignore_case = true }));
    try testing.expect(try unicode_match("^(?m:x$)", "x\ny", .{}));
    try testing.expect(!try unicode_match("^x$", "x\ny", .{}));
    try testing.expect(try unicode_match("(?s:.)", "\n", .{}));
    try testing.expect(!try unicode_match("(?s-i:.y)", "x\nY", .{ .ignore_case = true }));
    try testing.expect(try unicode_match("(?s-i:.y)", "x\ny", .{ .ignore_case = true }));
    try testing.expect(!try unicode_match("(?i:([a-c]))\\1", "Bb", .{}));
    try testing.expect(try unicode_match("(?i:([a-c])\\1)", "Bb", .{}));
    try testing.expect(!try unicode_match("(?i:x)y|(?i-s:z).", "z\n", .{}));
    try testing.expect(try unicode_match("(?i:(?-i:a)|b)c", "Bc", .{}));
}

test "modifier groups reject bad flag lists" {
    var message: []const u8 = "";
    const bad = [_][]const u8{ "(?ii:a)", "(?-:a)", "(?x:a)", "(?i-m-s:a)", "(?i", "(?i:a" };
    inline for (bad) |pattern| {
        try testing.expectError(error.Syntax, engine.compile(testing.allocator, units(pattern), .{}, &message));
    }
}

test "apply_modifiers adds then removes flags" {
    const inner = engine.apply_modifiers(.{ .multiline = true }, .{ .ignore_case = true }, .{ .multiline = true });
    try testing.expect(inner.ignore_case and !inner.multiline and !inner.dot_all);
}

test "duplicate group names are allowed only in different alternatives" {
    var message: []const u8 = "";
    var program = try engine.compile(testing.allocator, units("(?<y>a)-(?<m>b)|(?<m>c)/(?<y>d)"), .{}, &message);
    defer program.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 4), program.names.items.len);
    try testing.expect(engine.is_first_name(&program, 0));
    try testing.expect(engine.is_first_name(&program, 1));
    try testing.expect(!engine.is_first_name(&program, 2));
    try testing.expect(!engine.is_first_name(&program, 3));
    const second = [_]i64{ 0, 3, -1, -1, -1, -1, 0, 1, 2, 3 };
    try testing.expectEqual(@as(u32, 4), engine.matched_group_index(&program, units("y"), &second));
    try testing.expectEqual(@as(u32, 3), engine.matched_group_index(&program, units("m"), &second));
    const none = [_]i64{-1} ** 10;
    try testing.expectEqual(@as(u32, 1), engine.matched_group_index(&program, units("y"), &none));
    try testing.expectEqual(@as(?u32, null), engine.visible_group_index(&program, units("z")));
    try testing.expectError(error.Syntax, engine.compile(testing.allocator, units("(?<a>x)(?<a>y)"), .{}, &message));
    try testing.expectError(error.Syntax, engine.compile(testing.allocator, units("(?<a>x)(?:(?<a>y)|z)"), .{}, &message));
    var nested = try engine.compile(testing.allocator, units("(?:(?<a>x)|(?<a>y))|(?<a>z)"), .{}, &message);
    nested.deinit(testing.allocator);
}

test "v-flag properties of strings match emoji sequences" {
    const v: engine.Flags = .{ .unicode_sets = true };
    try testing.expect(try unicode_match("^\\p{RGI_Emoji}$", "👍🏽", v));
    try testing.expect(try unicode_match("^\\p{RGI_Emoji}$", "😀", v));
    try testing.expect(!try unicode_match("^\\p{RGI_Emoji}$", "a", v));
    try testing.expect(try unicode_match("^[\\p{Emoji_Keycap_Sequence}a]$", "1\u{FE0F}\u{20E3}", v));
    try testing.expect(try unicode_match("^\\p{RGI_Emoji_Flag_Sequence}$", "🇫🇷", v));
    try testing.expect(try unicode_match("^\\p{L}$", "a", v));
    var message: []const u8 = "";
    try testing.expectError(error.Syntax, engine.compile(testing.allocator, units("\\p{RGI_Emoji}"), .{ .unicode = true }, &message));
    try testing.expectError(error.Syntax, engine.compile(testing.allocator, units("\\P{RGI_Emoji}"), v, &message));
    try testing.expectError(error.Syntax, engine.compile(testing.allocator, units("[^\\p{RGI_Emoji}]"), v, &message));
}

fn rejects(comptime pattern: []const u8, flags: engine.Flags) !void {
    var message: []const u8 = "";
    try testing.expectError(error.Syntax, engine.compile(testing.allocator, units(pattern), flags, &message));
}

test "parse_flags reads every letter and rejects repeats, unknown letters and u with v" {
    const all = engine.parse_flags(units("dgimsy")).?;
    try testing.expect(all.has_indices and all.global and all.ignore_case and all.multiline and all.dot_all and all.sticky);
    try testing.expect(engine.parse_flags(units("u")).?.unicode);
    try testing.expect(engine.parse_flags(units("v")).?.unicode_sets);
    try testing.expect(engine.parse_flags(units("gg")) == null);
    try testing.expect(engine.parse_flags(units("x")) == null);
    try testing.expect(engine.parse_flags(units("é")) == null);
    try testing.expect(engine.parse_flags(units("uv")) == null);
}

test "character escapes, control letters, legacy octal and unicode escapes" {
    const u: engine.Flags = .{ .unicode = true };
    try testing.expect(try unicode_match("^\\t\\n\\v\\f\\r$", "\t\n\x0b\x0c\r", .{}));
    try testing.expect(try unicode_match("^[\\b]$", "\x08", .{}));
    try testing.expect(try unicode_match("^[\\-]$", "-", u));
    try testing.expect(try unicode_match("^\\-$", "-", .{}));
    try testing.expect(try unicode_match("^\\cA\\cz$", "\x01\x1a", .{}));
    try testing.expect(try unicode_match("^[\\c1\\c_]+$", "\x11\x1f", .{}));
    try testing.expect(try unicode_match("^\\c$", "\\c", .{}));
    try testing.expect(try unicode_match("^\\101\\0$", "A\x00", .{}));
    try testing.expect(try unicode_match("^\\400$", "\x200", .{}));
    try testing.expect(try unicode_match("^\\u{1F600}$", "😀", u));
    try testing.expect(try unicode_match("^\\uD83D\\uDE00$", "😀", u));
    try testing.expect(try unicode_match("^\\u0041\\x42$", "AB", .{}));
    try testing.expect(try unicode_match("^\\u00$", "u00", .{}));
    try testing.expect(try unicode_match("^[a\\-z]+$", "a-z", .{}));
    try testing.expect(try unicode_match("^[\\w-]+$", "a-b", .{}));
    try rejects("\\-", u);
    try rejects("\\c", u);
    try rejects("\\u{110000}", u);
    try rejects("\\u{}", u);
    try rejects("\\2(a)", u);
    try rejects("[\\w-a]", u);
    try rejects("[z-a]", .{});
}

test "named groups and named backreferences" {
    const u: engine.Flags = .{ .unicode = true };
    try testing.expect(try unicode_match("^(?<x>a)\\k<x>$", "aa", .{}));
    try testing.expect(try unicode_match("^(?<x>a)\\k<x>$", "aa", u));
    try testing.expect(try unicode_match("^\\k<x>(?<x>b)$", "b", .{}));
    try testing.expect(try unicode_match("^\\k$", "k", .{}));
    try testing.expect(try unicode_match("^(?:(?<d>a)|(?<d>b))\\k<d>$", "aa", .{}));
    // Spec: \\k<d> should also match "bb" (the group that took part); the engine resolves a
    // duplicate name to its first group only. Not fixed here (needs a multi-group backref node).
    try rejects("(?<x>a)\\k", .{});
    try rejects("(?<x>a)\\k<x", .{});
    try rejects("(?<x>a)\\k<>", .{});
    try rejects("(?<x>a)\\k<y>", .{});
    try rejects("(?<x>a)(?<x>b)", .{});
    try rejects("\\k<x>", u);
}

test "modifiers, v-flag set operations and string properties" {
    const v: engine.Flags = .{ .unicode_sets = true };
    try testing.expect(try unicode_match("^(?i:a)b$", "Ab", .{}));
    try testing.expect(!try unicode_match("^(?i:a)b$", "AB", .{}));
    try testing.expect(try unicode_match("^(?-i:a)$", "a", .{ .ignore_case = true }));
    try testing.expect(!try unicode_match("^(?-i:a)$", "A", .{ .ignore_case = true }));
    try testing.expect(try unicode_match("^(?s:.)$", "\n", .{}));
    try testing.expect(try unicode_match("(?m:^b)", "a\nb", .{}));
    try rejects("(?ii:a)", .{});
    try rejects("(?i-i:a)", .{});
    try rejects("(?-:a)", .{});
    try rejects("(?x:a)", .{});
    try testing.expect(try unicode_match("^[\\w--\\d]+$", "ab_", v));
    try testing.expect(!try unicode_match("^[\\w--\\d]$", "1", v));
    try testing.expect(try unicode_match("^[\\w&&\\d]$", "7", v));
    try testing.expect(!try unicode_match("^[\\w&&\\d]$", "a", v));
    try testing.expect(try unicode_match("^[[a-z][0-9]]+$", "a1", v));
    try testing.expect(try unicode_match("^[\\q{abc|d}]$", "abc", v));
    try testing.expect(try unicode_match("^[^\\d]$", "x", v));
    try testing.expect(try unicode_match("^\\p{RGI_Emoji}$", "😀", v));
    try testing.expect(try unicode_match("^[\\p{L}--[a-z]]$", "A", v));
    try rejects("[a-z&&\\d--x]", v);
    try rejects("[(]", v);
    try rejects("[^\\q{ab}]", v);
    try rejects("\\p{RGI_Emoji}", .{ .unicode = true });
    try rejects("\\p{Nope}", .{ .unicode = true });
    try rejects("\\p{Script=Nope}", .{ .unicode = true });
    try rejects("\\p{L", .{ .unicode = true });
}

fn match_from(pattern: []const u16, input: []const u16, flags: engine.Flags, position: usize, expected: []const i64) !void {
    var message: []const u8 = "";
    var program = try engine.compile(testing.allocator, pattern, flags, &message);
    defer program.deinit(testing.allocator);
    const captures = try testing.allocator.alloc(i64, program.capture_count * 2);
    defer testing.allocator.free(captures);
    try testing.expect(try engine.match_at(&program, input, position, captures));
    try testing.expectEqualSlices(i64, expected, captures);
}

test "is_single picks the nodes that match one character" {
    try testing.expect(engine.is_single(.{ .char = 'a' }));
    try testing.expect(engine.is_single(.any));
    try testing.expect(engine.is_single(.{ .class = .{ .ranges = .{ .first = 0, .count = 0 }, .negate = true } }));
    try testing.expect(!engine.is_single(.empty));
    try testing.expect(!engine.is_single(.{ .backref = 1 }));
}

test "single-character repeats give back characters, take more lazily and respect bounds" {
    try first_match("a+ab", "aaaab", &.{ 0, 5 });
    try first_match("a{2,3}", "aaaa", &.{ 0, 3 });
    try first_match("a{2,3}?", "aaaa", &.{ 0, 2 });
    try first_match("\\d+?5", "12345", &.{ 0, 5 });
    try first_match("x.*y", "x1y2y3", &.{ 0, 5 });
    try first_match("(?<=a{2})b", "aab", &.{ 2, 3 });
    try first_match("(?<=^.*?)c", "abc", &.{ 2, 3 });
    try testing.expectError(error.NoMatch, first_match("a{3}", "aa", &.{}));
    try testing.expectError(error.NoMatch, first_match("[a-c]+d", "abc", &.{}));
}

test "single-character repeats match very long input without running out of stack" {
    const length = 1_000_000;
    const input = try testing.allocator.alloc(u16, length);
    defer testing.allocator.free(input);
    @memset(input, 'a');
    try match_from(units("^\\p{L}+$"), input, .{ .unicode = true }, 0, &.{ 0, length });
    try match_from(units("^.*?$"), input, .{}, 0, &.{ 0, length });
    try match_from(units("(?<=^a*)$"), input, .{}, length, &.{ length, length });
}

test "single-character repeats give back a surrogate pair as one character" {
    // "\u{1F600}x" in the unicode mode: . takes the pair and gives it back whole.
    const input = [_]u16{ 0xD83D, 0xDE00, 'x' };
    try match_from(units("^.+x"), &input, .{ .unicode = true }, 0, &.{ 0, 3 });
    try match_from(units("^(.*)x"), &input, .{ .unicode = true }, 0, &.{ 0, 3, 0, 2 });
    // Starting inside the pair, the lone low surrogate is one character and never goes back
    // past the start.
    try match_from(units(".*x"), &input, .{ .unicode = true }, 1, &.{ 1, 3 });
    try match_from(units(".*$"), &input, .{ .unicode = true }, 1, &.{ 1, 3 });
}

fn first_match_flags(comptime pattern: []const u8, comptime input: []const u8, flags: engine.Flags, expected: []const i64) !void {
    try match_from(units(pattern), units(input), flags, 0, expected);
}

test "group names decode \\u escapes in every mode and reject characters names may not hold" {
    // \u0061 is a, \u{62} is b, and \uD835\uDC9C is the surrogate pair of U+1D49C.
    try first_match("(?<\\u0061>x)\\k<a>", "xx", &.{ 0, 2, 0, 1 });
    try first_match_flags("(?<\\u{62}c>x)\\k<bc>", "xx", .{ .unicode = true }, &.{ 0, 2, 0, 1 });
    try first_match("(?<\\uD835\\uDC9C>x)\\k<\\u{1D49C}>", "xx", &.{ 0, 2, 0, 1 });
    try first_match("(?<$_\\u200C>x)", "x", &.{ 0, 1, 0, 1 });
    try rejects("(?<1a>x)", .{});
    try rejects("(?<a-b>x)", .{});
    try rejects("(?<\\u0031>x)", .{});
    try rejects("(?<a>x)\\k<b>", .{});
}

test "is_name_char allows ID_Start first, ID_Continue after, and $, _, ZWNJ and ZWJ" {
    try testing.expect(engine.is_name_char('a', true));
    try testing.expect(engine.is_name_char('$', true));
    try testing.expect(engine.is_name_char('_', true));
    try testing.expect(!engine.is_name_char('1', true));
    try testing.expect(engine.is_name_char('1', false));
    try testing.expect(!engine.is_name_char(0x200C, true));
    try testing.expect(engine.is_name_char(0x200D, false));
    try testing.expect(engine.is_name_char(0x1D49C, true));
    try testing.expect(!engine.is_name_char('-', false));
}

test "ranges_contain finds a code point in sorted ranges by binary search" {
    const ranges = [_]unicode_properties.Range{
        .{ .low = 10, .high = 20 },
        .{ .low = 30, .high = 30 },
        .{ .low = 0x10000, .high = 0x10FFFF },
    };
    try testing.expect(engine.ranges_contain(&ranges, 10));
    try testing.expect(engine.ranges_contain(&ranges, 20));
    try testing.expect(engine.ranges_contain(&ranges, 30));
    try testing.expect(engine.ranges_contain(&ranges, 0x10FFFF));
    try testing.expect(!engine.ranges_contain(&ranges, 9));
    try testing.expect(!engine.ranges_contain(&ranges, 25));
    try testing.expect(!engine.ranges_contain(&ranges, 0xFFFF));
    try testing.expect(!engine.ranges_contain(&.{}, 5));
}

test "encode_utf16 gives one unit below U+10000 and a surrogate pair above" {
    var buffer: [2]u16 = undefined;
    try testing.expectEqualSlices(u16, &.{'a'}, engine.encode_utf16('a', &buffer));
    try testing.expectEqualSlices(u16, &.{0xFFFF}, engine.encode_utf16(0xFFFF, &buffer));
    try testing.expectEqualSlices(u16, &.{ 0xD800, 0xDC00 }, engine.encode_utf16(0x10000, &buffer));
    try testing.expectEqualSlices(u16, &.{ 0xD835, 0xDC9C }, engine.encode_utf16(0x1D49C, &buffer));
    try testing.expectEqualSlices(u16, &.{ 0xDBFF, 0xDFFF }, engine.encode_utf16(0x10FFFF, &buffer));
}

test "name_count counts the groups that share a name" {
    var message: []const u8 = "";
    var program = try engine.compile(testing.allocator, units("(?<x>a)|(?<x>b)|(?<y>c)"), .{}, &message);
    defer program.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 2), engine.name_count(&program, units("x")));
    try testing.expectEqual(@as(usize, 1), engine.name_count(&program, units("y")));
    try testing.expectEqual(@as(usize, 0), engine.name_count(&program, units("z")));
}

test "a backreference to a duplicate name matches the group of that name that took part" {
    try first_match("(?:(?<x>a)|(?<x>b))\\k<x>", "bb", &.{ 0, 2, -1, -1, 0, 1 });
    try first_match("(?:(?<x>a)|(?<x>b))\\k<x>", "ab aa", &.{ 3, 5, 3, 4, -1, -1 });
    try first_match("(?:(?:(?<x>a)|(?<x>b))\\k<x>){2}", "aabb", &.{ 0, 4, -1, -1, 2, 3 });
    // No group of the name took part, so the reference matches the empty string.
    try first_match("(?:(?<x>a)|(?<x>b)|c)\\k<x>d", "cd", &.{ 0, 2, -1, -1, -1, -1 });
}

test "long repeats without groups backtrack and keep their bounds" {
    const length = 200_000;
    const input = try testing.allocator.alloc(u16, length + 1);
    defer testing.allocator.free(input);
    @memset(input[0..length], 'a');
    input[length] = 'c';
    // Each iteration may end after "a" or "aa": greedy takes "aa", lazy takes "a".
    try match_from(units("^(?:aa|a)*c"), input, .{}, 0, &.{ 0, length + 1 });
    try match_from(units("^(?:a|aa)*?c"), input, .{}, 0, &.{ 0, length + 1 });
    // "ab" never matches, so the repeat gives back every iteration before failing.
    try testing.expectError(error.NoMatch, first_match("^(?:aa|a)*b", "aaaa", &.{}));
    // A greedy repeat gives back one iteration so the rest can match.
    var odd: [301]u16 = undefined;
    @memset(&odd, 'a');
    try match_from(units("^(?:aa)*a$"), &odd, .{}, 0, &.{ 0, 301 });
    try match_from(units("^(?:aa)*?a$"), &odd, .{}, 0, &.{ 0, 301 });
    // Bounds still hold over many iterations.
    var pairs: [600]u16 = undefined;
    for (0..300) |index| {
        pairs[index * 2] = 'a';
        pairs[index * 2 + 1] = 'b';
    }
    try match_from(units("(?:ab){200,250}"), &pairs, .{}, 0, &.{ 0, 500 });
    try match_from(units("(?:ab){200,250}?"), &pairs, .{}, 0, &.{ 0, 400 });
    // An empty iteration past the minimum is refused, so (?:a?)* ends.
    try match_from(units("^(?:a?)*$"), input[0..length], .{}, 0, &.{ 0, length });
}

test "a long repeat in a lookbehind tries every end of an iteration" {
    // Repeated in the backward direction inside a lookbehind, too.
    var input: [401]u16 = undefined;
    @memset(input[0..400], 'a');
    input[400] = 'b';
    try match_from(units("(?<=^(?:a|aa)*)b"), &input, .{}, 400, &.{ 400, 401 });
}

test "a repeat with a group inside it takes no native stack" {
    const pairs = 1_000_000;
    const input = try testing.allocator.alloc(u16, pairs * 2);
    defer testing.allocator.free(input);
    for (input, 0..) |*unit, index| {
        unit.* = if (index % 2 == 0) 'a' else 'b';
    }
    const length: i64 = @intCast(input.len);
    try match_from(units("^(ab)*$"), input, .{}, 0, &.{ 0, length, length - 2, length });
    try match_from(units("^(?:(a)|(b))*?$"), input, .{}, 0, &.{ 0, length, -1, -1, length - 1, length });
    try match_from(units("(?=(?:(a)|b)*$)a"), input, .{}, 0, &.{ 0, 1, -1, -1 });
}

test "a match that needs more than the backtracking stack may hold is a StackOverflow" {
    const pairs = 100_000;
    const input = try testing.allocator.alloc(u16, pairs * 2);
    defer testing.allocator.free(input);
    for (input, 0..) |*unit, index| {
        unit.* = if (index % 2 == 0) 'a' else 'b';
    }
    var message: []const u8 = "";
    var program = try engine.compile(testing.allocator, units("(ab)*"), .{}, &message);
    defer program.deinit(testing.allocator);
    program.match_stack.largest = 1 << 20;
    var captures: [4]i64 = undefined;
    try testing.expectError(error.StackOverflow, engine.match_at(&program, input, 0, &captures));
}

test "a pattern that backtracks for more than 50 million steps still gives the right answer" {
    // (a+)+b tries every way to split the letters, and the last alternative matches them.
    try first_match("^(?:(a+)+b|a{23}c)", "aaaaaaaaaaaaaaaaaaaaaaac", &.{ 0, 24, -1, -1 });
}

test "a repeat and a lookaround put back every group inside them" {
    // 70 groups that each match an "a", then a last iteration that fails after all of them.
    const groups = "(a)" ** 70;
    const row = "a" ** 70;
    var expected: [142]i64 = undefined;
    expected[0] = 0;
    expected[1] = 140;
    for (1..71) |index| {
        expected[index * 2] = @intCast(70 + index - 1);
        expected[index * 2 + 1] = @intCast(70 + index);
    }
    try first_match("(?:" ++ groups ++ "){2}", row ++ row, &expected);
    expected[1] = 71;
    for (1..71) |index| {
        expected[index * 2] = @intCast(index - 1);
        expected[index * 2 + 1] = @intCast(index);
    }
    try first_match("(?:" ++ groups ++ "b)*", row ++ "b" ++ row, &expected);
    expected[1] = 70;
    @memset(expected[2..], -1);
    try first_match("(?:(?!" ++ groups ++ "b)a)*" ++ "|x", row, &expected);
    // A lookahead that matched and is then given up for the other alternative.
    expected[1] = 1;
    try first_match("(?=" ++ groups ++ ")b|a", row, &expected);
}

test "a class whose ranges are in order is searched by halves, and others one by one, alike" {
    const u: engine.Flags = .{ .unicode = true };
    // \p{L} comes from a sorted table, and its complement too; [z-za-b] is out of order.
    try testing.expect(try unicode_match("^\\p{L}+$", "aZéЖ中", u));
    try testing.expect(!try unicode_match("^\\p{L}+$", "ab1", u));
    try testing.expect(try unicode_match("^\\P{L}+$", "1-😀", u));
    try testing.expect(try unicode_match("^[z-za-b]+$", "abz", .{}));
    try testing.expect(!try unicode_match("^[z-za-b]+$", "abc", .{}));
    try testing.expect(try unicode_match("^[a-cx-z]+$", "acxz", .{}));
    try testing.expect(!try unicode_match("^[a-cx-z]+$", "d", .{}));
    try testing.expect(try unicode_match("^[^a-cx-z]+$", "dw", .{}));
}

test "ranges_sorted is true only for ranges in order that do not overlap" {
    var message: []const u8 = "";
    var program = try engine.compile(testing.allocator, units("[a-cx-z][z-za-b][a-dc-e][]"), .{}, &message);
    defer program.deinit(testing.allocator);
    var sorted_count: usize = 0;
    var unsorted_count: usize = 0;
    for (program.nodes.items) |node| {
        switch (node) {
            .class => |class| {
                try testing.expectEqual(class.sorted, engine.ranges_sorted(&program, class.ranges));
                if (class.sorted) sorted_count += 1 else unsorted_count += 1;
            },
            else => {},
        }
    }
    // [a-cx-z] and the empty class are in order; [z-za-b] and [a-dc-e] are not.
    try testing.expectEqual(@as(usize, 2), sorted_count);
    try testing.expectEqual(@as(usize, 2), unsorted_count);
}

test "the i flag reaches a class range of any width" {
    const i: engine.Flags = .{ .ignore_case = true };
    const iu: engine.Flags = .{ .ignore_case = true, .unicode = true };
    try testing.expect(try unicode_match("^[a-\u{ffff}]$", "A", i));
    try testing.expect(!try unicode_match("^[^a-\u{ffff}]$", "A", i));
    try testing.expect(try unicode_match("^[\u{100}-\u{ffff}]$", "\u{ff}", i));
    try testing.expect(!try unicode_match("^[\u{100}-\u{ffff}]$", "k", i));
    try testing.expect(try unicode_match("^[\u{100}-\u{ffff}]$", "k", iu));
    try testing.expect(!try unicode_match("^[a-\u{ffff}]$", "1", i));
}

test "a position no match can start at is given up without running the pattern" {
    const input = try testing.allocator.alloc(u16, 200_001);
    defer testing.allocator.free(input);
    @memset(input, 'x');
    input[200_000] = 'y';
    var message: []const u8 = "";
    var program = try engine.compile(testing.allocator, units("(?<=^x*)(?:y|[z-z])"), .{}, &message);
    defer program.deinit(testing.allocator);
    var captures: [2]i64 = undefined;
    for (0..200_000) |position| {
        try testing.expect(!try engine.match_at(&program, input, position, &captures));
        try testing.expectEqual(@as(usize, 0), program.match_stack.entries.items.len);
    }
    try testing.expect(try engine.match_at(&program, input, 200_000, &captures));
    // A part that can take nothing leaves the next part to start the match.
    try first_match("a?(?:)b*c", "xxc", &.{ 2, 3 });
    try first_match("(?i:A)b", "xab", &.{ 1, 3 });
    try first_match("(a)?\\1", "", &.{ 0, 0, -1, -1 });
}

test "first_position is near the end for a pattern that can only match there" {
    const Case = struct { []const u16, engine.Flags, usize };
    for ([_]Case{
        .{ units("$"), .{}, 100 },
        .{ units("(?<=^x*)ab?$"), .{}, 98 },
        .{ units("(?:a$|bcd$)"), .{}, 97 },
        .{ units("a$(?=b)"), .{}, 99 },
        .{ units("a{3}$"), .{ .unicode = true }, 94 },
        .{ units("(?-m:a$)"), .{ .multiline = true }, 99 },
        .{ units("a$"), .{ .multiline = true }, 7 },
        .{ units("a$"), .{ .sticky = true }, 7 },
        .{ units("a*$"), .{}, 7 },
        .{ units("(?:a$|b)"), .{}, 7 },
        .{ units("(a)\\1$"), .{}, 7 },
        .{ units("a$b"), .{}, 7 },
    }) |case| {
        const pattern, const flags, const expected = case;
        var message: []const u8 = "";
        var program = try engine.compile(testing.allocator, pattern, flags, &message);
        defer program.deinit(testing.allocator);
        const input: [100]u16 = @splat('a');
        try testing.expectEqual(expected, engine.first_position(&program, &input, 7));
    }
}
