//
// Tests for the WHATWG URL parser in node-url-parser.zig: parsing and serialising,
// relative resolution, hosts, setters and the query pair forms, against the
// behaviour node v26 gives.
//

const std = @import("std");
const idna = @import("node-idna.zig");
const parser = @import("node-url-parser.zig");

const testing = std.testing;

//
// Parses `input` and returns its serialisation, owned by the caller, or null.
//
fn href_of(input: []const u8) !?[]u8 {
    const parsed = try parser.parse(testing.allocator, input, null);
    if (parsed == null) {
        return null;
    }
    var url = parsed.?;
    defer url.deinit(testing.allocator);
    return try parser.serialize(testing.allocator, &url, false);
}

//
// Checks that `input` parses to `expected`.
//
fn expect_href(input: []const u8, expected: []const u8) !void {
    const href = (try href_of(input)) orelse return error.TestExpectedEqual;
    defer testing.allocator.free(href);
    try testing.expectEqualStrings(expected, href);
}

//
// Checks that `input` does not parse.
//
fn expect_failure(input: []const u8) !void {
    const href = try href_of(input);
    try testing.expect(href == null);
}

test "parse and serialise special schemes" {
    try expect_href("https://EXAMPLE.com:443/a/../b?x#y", "https://example.com/b?x#y");
    try expect_href("https:example.com", "https://example.com/");
    try expect_href("https:/example.com", "https://example.com/");
    try expect_href("https:\\\\example.com\\a", "https://example.com/a");
    try expect_href("ws://h:80/", "ws://h/");
    try expect_href("ftp://h:21/a", "ftp://h/a");
    try expect_href(
        "https://user:pw@h:8080/a/b?x=1#frag",
        "https://user:pw@h:8080/a/b?x=1#frag",
    );
    try expect_href("https://:pass@h/", "https://:pass@h/");
    try expect_href("  https://h/a\tb\n", "https://h/ab");
    try expect_failure("https://user@:80/");
    try expect_failure("https://h:99999/");
    try expect_failure("::");
    try expect_failure("/relative");
}

test "parse file URLs" {
    try expect_href("file:///c:/a", "file:///c:/a");
    try expect_href("file:c:/a", "file:///c:/a");
    try expect_href("file://host/a", "file://host/a");
    try expect_href("file://localhost/a", "file:///a");
    try expect_href("file:///a/b/../c", "file:///a/c");
    try expect_href("file:c|/a", "file:///c:/a");
}

test "parse non-special schemes" {
    try expect_href("nonsp:/a", "nonsp:/a");
    try expect_href("nonsp:a", "nonsp:a");
    try expect_href("nonsp://h/a", "nonsp://h/a");
    try expect_href("nonsp://h", "nonsp://h");
    try expect_href("data:text/plain,hi", "data:text/plain,hi");
    try expect_href("mailto:a@b", "mailto:a@b");
    try expect_href("about:blank", "about:blank");
    try expect_href("blob:https://example.com/id", "blob:https://example.com/id");
}

test "relative resolution" {
    const base_parsed = (try parser.parse(testing.allocator, "https://h/a/b/c?x#y", null)).?;
    var base = base_parsed;
    defer base.deinit(testing.allocator);
    const cases = [_][2][]const u8{
        .{ "../d", "https://h/a/d" },
        .{ "./d", "https://h/a/b/d" },
        .{ "/d", "https://h/d" },
        .{ "//other/d", "https://other/d" },
        .{ "?z", "https://h/a/b/c?z" },
        .{ "#z", "https://h/a/b/c?x#z" },
        .{ "", "https://h/a/b/c?x" },
        .{ "d?e#f", "https://h/a/b/d?e#f" },
    };
    for (cases) |case| {
        const parsed = (try parser.parse(testing.allocator, case[0], &base)).?;
        var url = parsed;
        defer url.deinit(testing.allocator);
        const href = try parser.serialize(testing.allocator, &url, false);
        defer testing.allocator.free(href);
        try testing.expectEqualStrings(case[1], href);
    }
}

test "hosts: ipv4, ipv6 and domains" {
    try expect_href("http://0x7f.1/", "http://127.0.0.1/");
    try expect_href("http://0177.0.0.1/", "http://127.0.0.1/");
    try expect_href("http://[::ffff:1.2.3.4]/", "http://[::ffff:102:304]/");
    try expect_href("http://[0:0:0:0:0:0:0:1]/", "http://[::1]/");
    try expect_href("http://münchen.de/", "http://xn--mnchen-3ya.de/");
    try expect_href("http://faß.de/", "http://xn--fa-hia.de/");
    try expect_href("http://ＡＢＣ.com/", "http://abc.com/");
    try expect_href("http://a..b/", "http://a..b/");
    try expect_failure("http://256.256.256.256/");
    try expect_failure("http://[::1/");
    try expect_failure("http://exa mple.com/");
}

test "percent encoding in parts" {
    try expect_href("https://h/a b", "https://h/a%20b");
    try expect_href("https://h/?a=b c", "https://h/?a=b%20c");
    try expect_href("https://h/#a b", "https://h/#a%20b");
    try expect_href("https://h/%2e%2e/a", "https://h/a");
    try expect_href("https://h/a/%2E/b", "https://h/a/b");
    try expect_href("https://h/\u{1f600}", "https://h/%F0%9F%98%80");
}

test "domain conversion" {
    const ascii = (try idna.to_ascii(testing.allocator, "münchen.de")).?;
    defer testing.allocator.free(ascii);
    try testing.expectEqualStrings("xn--mnchen-3ya.de", ascii);
    const unicode = try idna.to_unicode(testing.allocator, "xn--mnchen-3ya.de");
    defer testing.allocator.free(unicode);
    try testing.expectEqualStrings("münchen.de", unicode);
    const kept = try idna.to_unicode(testing.allocator, "xn--a.com");
    defer testing.allocator.free(kept);
    try testing.expectEqualStrings("xn--a.com", kept);
}

test "punycode round trip" {
    const encoded = (try idna.to_ascii(testing.allocator, "münchen")).?;
    defer testing.allocator.free(encoded);
    try testing.expectEqualStrings("xn--mnchen-3ya", encoded);
    const decoded = try idna.to_unicode(testing.allocator, encoded);
    defer testing.allocator.free(decoded);
    try testing.expectEqualStrings("münchen", decoded);
}

test "setters" {
    const parsed = (try parser.parse(testing.allocator, "https://u:p@h:8/a/b?x#y", null)).?;
    var url = parsed;
    defer url.deinit(testing.allocator);
    try parser.set_protocol(testing.allocator, &url, "http:");
    try parser.set_protocol(testing.allocator, &url, "file:");
    try testing.expectEqualStrings("http", url.scheme);
    try parser.set_host_value(testing.allocator, &url, "h2:99");
    try parser.set_port(testing.allocator, &url, "abc");
    try testing.expectEqual(@as(?u16, 99), url.port);
    try parser.set_port(testing.allocator, &url, "");
    try testing.expectEqual(@as(?u16, null), url.port);
    try parser.set_pathname(testing.allocator, &url, "c d");
    _ = try parser.set_search(testing.allocator, &url, "?a=b c");
    try parser.set_hash(testing.allocator, &url, "#x y");
    const href = try parser.serialize(testing.allocator, &url, false);
    defer testing.allocator.free(href);
    try testing.expectEqualStrings("http://u:p@h2/c%20d?a=b%20c#x%20y", href);
}

test "origin" {
    const cases = [_][2][]const u8{
        .{ "https://h:8/a", "https://h:8" },
        .{ "file:///a", "null" },
        .{ "nonsp://h/a", "null" },
        .{ "blob:https://h/x", "https://h" },
        .{ "blob:bad", "null" },
    };
    for (cases) |case| {
        const parsed = (try parser.parse(testing.allocator, case[0], null)).?;
        var url = parsed;
        defer url.deinit(testing.allocator);
        const origin = try parser.origin_of(testing.allocator, &url);
        defer testing.allocator.free(origin);
        try testing.expectEqualStrings(case[1], origin);
    }
}

test "query pairs" {
    const pairs = try parser.parse_query_pairs(testing.allocator, "a=1&b&a=2&&c=%zz&d=a+b");
    defer {
        for (pairs) |pair| {
            testing.allocator.free(pair.name);
            testing.allocator.free(pair.value);
        }
        testing.allocator.free(pairs);
    }
    try testing.expectEqual(@as(usize, 5), pairs.len);
    const text = try parser.serialize_query_pairs(testing.allocator, pairs);
    defer testing.allocator.free(text);
    try testing.expectEqualStrings("a=1&b=&a=2&c=%25zz&d=a+b", text);
}

//
// Parses, copies and edits a URL of each kind with the allocator under test.
//
fn parse_with(allocator: std.mem.Allocator, input: []const u8, base_text: ?[]const u8) !void {
    var base: ?parser.Url = if (base_text) |text| (try parser.parse(allocator, text, null)).? else null;
    defer if (base) |*held| {
        held.deinit(allocator);
    };
    var url = (try parser.parse(allocator, input, if (base) |*held| held else null)).?;
    defer url.deinit(allocator);
    var copy = try url.clone(allocator);
    defer copy.deinit(allocator);
    _ = try parser.parse_into(allocator, &copy, "ws:", .scheme_start);
}

test "parse, clone and parse_into free everything when an allocation fails" {
    const cases = [_]struct { []const u8, ?[]const u8 }{
        .{ "https://user:pass@host:81/a/b/../c?q#f", null },
        .{ "data:text/javascript,1", null },
        .{ "../x/y?z", "https://user:pass@host:81/a/b/c?q#f" },
        .{ "#f", "https://host/a/b" },
        .{ "", "file:///a/b/c?q" },
        .{ "file:///C:/a/../../b", null },
    };
    for (cases) |case| {
        try testing.checkAllAllocationFailures(testing.allocator, parse_with, .{ case[0], case[1] });
    }
}

test "canonical_hostname gives the hostname a URL takes, or null" {
    for ([_][2][]const u8{ .{ "M\u{fc}nchen.de", "xn--mnchen-3ya.de" }, .{ "a/b", "a" }, .{ "", "" }, .{ "0x7f.1", "127.0.0.1" } }) |pair| {
        const host = (try parser.canonical_hostname(testing.allocator, "ws://x", pair[0])).?;
        defer testing.allocator.free(host);
        try testing.expectEqualStrings(pair[1], host);
    }
    for ([_][]const u8{ "a b", "\u{fc}:80", "xn--\u{fc}", "#a" }) |refused| {
        try testing.expectEqual(null, try parser.canonical_hostname(testing.allocator, "ws://x", refused));
    }
}
