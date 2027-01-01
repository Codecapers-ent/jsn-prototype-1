//
// Tests node-idna.zig: names mapped, normalized and encoded, xn-- labels checked and decoded, and
// the rules for joiners and bidirectional names. The domains example compares many more with node.
//

const std = @import("std");
const idna = @import("node-idna.zig");

const testing = std.testing;

fn expect_ascii(domain: []const u8, expected: ?[]const u8) !void {
    const given = try idna.to_ascii(testing.allocator, domain);
    defer if (given) |text| testing.allocator.free(text);
    if (expected) |text| {
        try testing.expectEqualStrings(text, given orelse return error.TestUnexpectedResult);
    } else {
        try testing.expectEqual(null, given);
    }
}

fn expect_unicode(domain: []const u8, expected: []const u8) !void {
    const given = try idna.to_unicode(testing.allocator, domain);
    defer testing.allocator.free(given);
    try testing.expectEqualStrings(expected, given);
}

test "to_ascii maps, normalizes and encodes" {
    try expect_ascii("ABC.De", "abc.de");
    try expect_ascii("xn--a.de", "xn--a.de");
    try expect_ascii("M\u{dc}NCHEN.de", "xn--mnchen-3ya.de");
    try expect_ascii("\u{fb01}sh.com", "fish.com");
    try expect_ascii("\u{2167}.com", "viii.com");
    try expect_ascii("fa\u{df}.de", "xn--fa-hia.de");
    try expect_ascii("\u{65e5}\u{672c}\u{3002}jp", "xn--wgv71a.jp");
    try expect_ascii("a\u{30a}.de", "xn--5ca.de");
    try expect_ascii("a\u{ad}b\u{e0100}.de", "ab.de");
    try expect_ascii("\u{1f600}.com", "xn--e28h.com");
    try expect_ascii("..\u{fc}..", "..xn--tda..");
    try expect_ascii("\u{fc}" ** 70, "xn--tda" ++ "a" ** 69);
    try expect_ascii("\u{fc}" ** 8193, null);
}

test "to_ascii refuses what isn't allowed" {
    try expect_ascii("\u{e000}\u{fc}", null);
    try expect_ascii("\u{fffd}", null);
    try expect_ascii("\u{40000}", null);
    try expect_ascii("\u{301}\u{fc}.de", null);
    try expect_ascii("\xff", null);
}

test "xn-- labels beside international ones are checked" {
    try expect_ascii("\u{fc}.xn--mnchen-3ya", "xn--tda.xn--mnchen-3ya");
    try expect_ascii("\u{fc}.xn--mnchen-3yaa", "xn--tda.xn--mnchen-3yaa");
    for ([_][]const u8{ "xn--a", "xn--a-", "xn--", "xn--xn---epa", "xn--\u{fc}", "xn--99999999", "xn--a-\u{21}", "xn--mnchen-" }) |label| {
        const domain = try std.mem.concat(testing.allocator, u8, &.{ "\u{fc}.", label });
        defer testing.allocator.free(domain);
        try expect_ascii(domain, null);
    }
}

test "joiners and bidirectional names" {
    // A joiner after a virama, between joining letters, and elsewhere.
    try expect_ascii("\u{915}\u{94d}\u{200d}\u{937}", "xn--11b2ezcw70k");
    try expect_ascii("\u{915}\u{94d}\u{200c}\u{937}", "xn--11b2ezcs70k");
    try expect_ascii("\u{646}\u{627}\u{645}\u{647}\u{200c}\u{627}\u{6cc}", "xn--mgba3gch31f060k");
    try expect_ascii("\u{fc}\u{200d}", null);
    try expect_ascii("\u{fc}\u{200c}", null);
    try expect_ascii("a\u{200c}\u{fc}", null);
    // Right to left with a digit, with both kinds of digits, and with a letter of the other kind.
    try expect_ascii("\u{5d0}1\u{5d1}", "xn--1-zhce");
    try expect_ascii("\u{5d0}1\u{663}", null);
    try expect_ascii("\u{663}\u{5d0}", null);
    try expect_ascii("a\u{5d0}", null);
    try expect_ascii("\u{5d0}a", null);
    try expect_ascii("\u{5d0}-", null);
}

test "to_unicode decodes the labels that are valid" {
    try expect_unicode("xn--mnchen-3ya.de", "m\u{fc}nchen.de");
    try expect_unicode("xn--a.xn--tda.x", "xn--a.\u{fc}.x");
    try expect_unicode("xn--mnchen-.de", "xn--mnchen-.de");
    try expect_unicode("XN--TDA", "XN--TDA");
    try expect_unicode("", "");
    try expect_unicode("xn--tda" ++ "." ** 16384, "xn--tda" ++ "." ** 16384);
}
