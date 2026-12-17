//
// Tests node-url-pattern.zig: compiling one URL component pattern into a regular
// expression source and capture group names, the default pattern of each
// component, canonicalisation of fixed text in each component, named, unnamed
// and wildcard groups with their modifiers, group prefixes and suffixes, escaped
// code points, and the pattern and regular expression syntax errors Node v26
// refuses. Each compile case checks the exact source, the group names in order
// and the custom regular expression flag, with the testing allocator so a leak
// fails the test.
//

const std = @import("std");
const node_url_pattern = @import("node-url-pattern.zig");

const testing = std.testing;
const Component = node_url_pattern.Component;

//
// Compiles one pattern and checks its regular expression source, its group names
// in capture order and its custom regular expression flag against the expected
// values.
//
fn expect_compiled(
    component: Component,
    pattern: []const u8,
    expected_source: []const u8,
    expected_names: []const []const u8,
    expected_has_regexp_groups: bool,
) !void {
    var compiled = (try node_url_pattern.compile_component(
        testing.allocator,
        component,
        pattern,
    )) orelse {
        return error.TestUnexpectedResult;
    };
    defer compiled.deinit(testing.allocator);
    try testing.expectEqualStrings(expected_source, compiled.regex_source);
    try testing.expectEqual(expected_names.len, compiled.group_names.len);
    for (expected_names, compiled.group_names) |expected_name, group_name| {
        try testing.expectEqualStrings(expected_name, group_name);
    }
    try testing.expectEqual(expected_has_regexp_groups, compiled.has_regexp_groups);
}

//
// Checks that one pattern refuses to compile, as a pattern syntax error, fixed
// text that cannot canonicalise, or a custom regular expression Node refuses.
//
fn expect_refused(component: Component, pattern: []const u8) !void {
    const compiled = try node_url_pattern.compile_component(
        testing.allocator,
        component,
        pattern,
    );
    try testing.expect(compiled == null);
}

test "default pattern is the full wildcard for every component" {
    const components = [_]Component{
        .protocol,
        .username,
        .password,
        .hostname,
        .port,
        .pathname,
        .search,
        .hash,
    };
    for (components) |component| {
        try testing.expectEqualStrings("*", node_url_pattern.default_pattern(component));
    }
}

test "empty pattern matches empty text in every component" {
    const components = [_]Component{
        .protocol,
        .username,
        .password,
        .hostname,
        .port,
        .pathname,
        .search,
        .hash,
    };
    for (components) |component| {
        try expect_compiled(component, "", "^(?:)$", &.{}, false);
    }
}

test "full wildcard captures every code point as group zero" {
    try expect_compiled(.pathname, "*", "^(?:(.*))$", &.{"0"}, false);
    try expect_compiled(.port, "*", "^(?:(.*))$", &.{"0"}, false);
    try expect_compiled(.protocol, "*", "^(?:(.*))$", &.{"0"}, false);
}

test "named group default regular expression follows the component" {
    try expect_compiled(.pathname, ":id", "^(?:([^\\/]+?))$", &.{"id"}, false);
    try expect_compiled(.hostname, ":sub", "^(?:([^.]+?))$", &.{"sub"}, false);
    try expect_compiled(.protocol, ":scheme", "^(?:(.+?))$", &.{"scheme"}, false);
    try expect_compiled(.username, ":user", "^(?:(.+?))$", &.{"user"}, false);
    try expect_compiled(.password, ":secret", "^(?:(.+?))$", &.{"secret"}, false);
    try expect_compiled(.port, ":number", "^(?:(.+?))$", &.{"number"}, false);
    try expect_compiled(.search, ":query", "^(?:(.+?))$", &.{"query"}, false);
    try expect_compiled(.hash, ":fragment", "^(?:(.+?))$", &.{"fragment"}, false);
}

test "fixed text and a named group in a pathname" {
    try expect_compiled(
        .pathname,
        "/books/:id",
        "^(?:/books/([^\\/]+?))$",
        &.{"id"},
        false,
    );
    try expect_compiled(
        .pathname,
        "/books/:id.json",
        "^(?:/books/([^\\/]+?)\\.json)$",
        &.{"id"},
        false,
    );
    try expect_compiled(
        .hostname,
        ":sub.example.com",
        "^(?:([^.]+?)\\.example\\.com)$",
        &.{"sub"},
        false,
    );
}

test "unnamed groups take decimal names in order beside named groups" {
    try expect_compiled(
        .pathname,
        "/:first/*/:second",
        "^(?:/([^\\/]+?)/(.*)/([^\\/]+?))$",
        &.{ "first", "0", "second" },
        false,
    );
    try expect_compiled(
        .pathname,
        "/(a)/*/(b)",
        "^(?:/(a)/(.*)/(b))$",
        &.{ "0", "1", "2" },
        true,
    );
}

test "custom regular expression groups set the flag" {
    try expect_compiled(
        .pathname,
        "/books/(\\d+)",
        "^(?:/books/(\\d+))$",
        &.{"0"},
        true,
    );
    try expect_compiled(
        .pathname,
        "/books/:id(\\d+)",
        "^(?:/books/(\\d+))$",
        &.{"id"},
        true,
    );
    try expect_compiled(
        .pathname,
        "/:word([a-z]+)",
        "^(?:/([a-z]+))$",
        &.{"word"},
        true,
    );
}

test "optional named group takes its pathname slash with it" {
    try expect_compiled(
        .pathname,
        "/a/:id?",
        "^(?:/a(?:/([^\\/]+?))?)$",
        &.{"id"},
        false,
    );
    try expect_compiled(
        .pathname,
        "/a\\/:id?",
        "^(?:/a/([^\\/]+?)?)$",
        &.{"id"},
        false,
    );
    try expect_compiled(
        .hostname,
        "example.:sub?",
        "^(?:example\\.([^.]+?)?)$",
        &.{"sub"},
        false,
    );
}

test "repeating named group captures its segments joined" {
    try expect_compiled(
        .pathname,
        "/a/:path*",
        "^(?:/a(?:/((?:[^\\/]+?)(?:/(?:[^\\/]+?))*))*)$",
        &.{"path"},
        false,
    );
    try expect_compiled(
        .pathname,
        "/a/:path+",
        "^(?:/a(?:/((?:[^\\/]+?)(?:/(?:[^\\/]+?))*))+)$",
        &.{"path"},
        false,
    );
    try expect_compiled(
        .pathname,
        ":path*",
        "^(?:((?:[^\\/]+?)*))$",
        &.{"path"},
        false,
    );
    try expect_compiled(
        .search,
        ":query*",
        "^(?:((?:.+?)*))$",
        &.{"query"},
        false,
    );
}

test "modifiers on unnamed and wildcard groups" {
    try expect_compiled(
        .pathname,
        "/a/(\\d+)?",
        "^(?:/a(?:/(\\d+))?)$",
        &.{"0"},
        true,
    );
    try expect_compiled(
        .pathname,
        "/a/(\\d+)*",
        "^(?:/a(?:/((?:\\d+)(?:/(?:\\d+))*))*)$",
        &.{"0"},
        true,
    );
    try expect_compiled(
        .pathname,
        "/a/*?",
        "^(?:/a(?:/(.*))?)$",
        &.{"0"},
        false,
    );
    try expect_compiled(
        .pathname,
        "/a/*+",
        "^(?:/a(?:/((?:.*)(?:/(?:.*))*))+)$",
        &.{"0"},
        false,
    );
    try expect_compiled(
        .pathname,
        "/a/**",
        "^(?:/a(?:/((?:.*)(?:/(?:.*))*))*)$",
        &.{"0"},
        false,
    );
    try expect_compiled(.pathname, "**", "^(?:((?:.*)*))$", &.{"0"}, false);
}

test "group prefix and suffix travel with the capture" {
    try expect_compiled(
        .pathname,
        "/a{-:id}?",
        "^(?:/a(?:-([^\\/]+?))?)$",
        &.{"id"},
        false,
    );
    try expect_compiled(
        .pathname,
        "/a{-:id}*",
        "^(?:/a(?:-((?:[^\\/]+?)(?:-(?:[^\\/]+?))*))*)$",
        &.{"id"},
        false,
    );
    try expect_compiled(
        .pathname,
        "/a{:id-}?",
        "^(?:/a(?:([^\\/]+?)-)?)$",
        &.{"id"},
        false,
    );
    try expect_compiled(
        .pathname,
        "/a{pre-:id-suf}",
        "^(?:/apre-([^\\/]+?)-suf)$",
        &.{"id"},
        false,
    );
    try expect_compiled(
        .pathname,
        "{/:id}+",
        "^(?:(?:/((?:[^\\/]+?)(?:/(?:[^\\/]+?))*))+)$",
        &.{"id"},
        false,
    );
    try expect_compiled(
        .hostname,
        "example{.:sub}*",
        "^(?:example(?:\\.((?:[^.]+?)(?:\\.(?:[^.]+?))*))*)$",
        &.{"sub"},
        false,
    );
}

test "group with a custom regular expression and fixed text around it" {
    try expect_compiled(
        .pathname,
        "/a{pre-:id(\\d+)-suf}?",
        "^(?:/a(?:pre-(\\d+)-suf)?)$",
        &.{"id"},
        true,
    );
    try expect_compiled(
        .pathname,
        "/a{(\\d+)}",
        "^(?:/a(\\d+))$",
        &.{"0"},
        true,
    );
    try expect_compiled(
        .pathname,
        "/a{/*}?",
        "^(?:/a(?:/(.*))?)$",
        &.{"0"},
        false,
    );
}

test "group with fixed text alone repeats under its modifier" {
    try expect_compiled(.pathname, "/a{/b}", "^(?:/a/b)$", &.{}, false);
    try expect_compiled(.pathname, "/a{/b}?", "^(?:/a(?:/b)?)$", &.{}, false);
    try expect_compiled(.pathname, "/a{/b}*", "^(?:/a(?:/b)*)$", &.{}, false);
    try expect_compiled(.pathname, "/a{/b}+", "^(?:/a(?:/b)+)$", &.{}, false);
    try expect_compiled(.pathname, "/a{}", "^(?:/a)$", &.{}, false);
    try expect_compiled(.pathname, "/a{}?", "^(?:/a)$", &.{}, false);
}

test "escaped code points become fixed text" {
    try expect_compiled(
        .pathname,
        "/a\\:b\\*c",
        "^(?:/a:b\\*c)$",
        &.{},
        false,
    );
    try expect_compiled(
        .search,
        "a\\?b\\{c\\}",
        "^(?:a\\?b\\{c\\})$",
        &.{},
        false,
    );
    try expect_compiled(
        .username,
        "a\\:b",
        "^(?:a%3Ab)$",
        &.{},
        false,
    );
}

test "pathname fixed text percent-encodes with the path set" {
    try expect_compiled(.pathname, "/a b", "^(?:/a%20b)$", &.{}, false);
    try expect_compiled(.pathname, "/café", "^(?:/caf%C3%A9)$", &.{}, false);
    try expect_compiled(.pathname, "/a#b\\?c", "^(?:/a%23b%3Fc)$", &.{}, false);
    try expect_compiled(
        .pathname,
        "/a|b[c]d^e`f",
        "^(?:/a\\|b\\[c\\]d%5Ee%60f)$",
        &.{},
        false,
    );
}

test "search and hash fixed text percent-encode with their sets" {
    try expect_compiled(.search, "a b=c d", "^(?:a%20b=c%20d)$", &.{}, false);
    try expect_compiled(.search, "a#b`c^d", "^(?:a%23b`c\\^d)$", &.{}, false);
    try expect_compiled(.hash, "a b#c`d", "^(?:a%20b#c%60d)$", &.{}, false);
    try expect_compiled(.hash, "a\\?b", "^(?:a\\?b)$", &.{}, false);
}

test "username and password fixed text percent-encode with the userinfo set" {
    try expect_compiled(.username, "a b@c", "^(?:a%20b%40c)$", &.{}, false);
    try expect_compiled(.password, "a b@c", "^(?:a%20b%40c)$", &.{}, false);
    try expect_compiled(
        .username,
        "a;b=c/d",
        "^(?:a%3Bb%3Dc%2Fd)$",
        &.{},
        false,
    );
}

test "protocol fixed text lowercases and checks the scheme form" {
    try expect_compiled(.protocol, "HTTP", "^(?:http)$", &.{}, false);
    try expect_compiled(.protocol, "a\\+b-c.d", "^(?:a\\+b-c\\.d)$", &.{}, false);
    try expect_compiled(.protocol, "ht", "^(?:ht)$", &.{}, false);
    try expect_refused(.protocol, "1http");
    try expect_refused(.protocol, "a_b");
    try expect_refused(.protocol, "-a");
    try expect_refused(.protocol, "a b");
    try expect_refused(.protocol, "{:scheme}1");
    try expect_refused(.protocol, "{:scheme}-p");
}

test "port fixed text reads its leading digits" {
    try expect_compiled(.port, "8080", "^(?:8080)$", &.{}, false);
    try expect_compiled(.port, "080", "^(?:80)$", &.{}, false);
    try expect_compiled(.port, "000", "^(?:0)$", &.{}, false);
    try expect_compiled(.port, "80a", "^(?:80)$", &.{}, false);
    try expect_compiled(.port, "08*", "^(?:8(.*))$", &.{"0"}, false);
    try expect_refused(.port, "65536");
    try expect_refused(.port, "a80");
    try expect_refused(.port, " 80");
    try expect_refused(.port, "{:number}-0");
}

test "hostname fixed text lowercases and punycodes labels" {
    try expect_compiled(
        .hostname,
        "EXAMPLE.COM",
        "^(?:example\\.com)$",
        &.{},
        false,
    );
    try expect_compiled(
        .hostname,
        "münchen.de",
        "^(?:xn--mnchen-3ya\\.de)$",
        &.{},
        false,
    );
    try expect_compiled(
        .hostname,
        "bücher.example",
        "^(?:xn--bcher-kva\\.example)$",
        &.{},
        false,
    );
    try expect_compiled(.hostname, "ß.de", "^(?:xn--zca\\.de)$", &.{}, false);
    try expect_compiled(
        .hostname,
        "münchen.*",
        "^(?:xn--mnchen-3ya\\.(.*))$",
        &.{"0"},
        false,
    );
    try expect_compiled(
        .hostname,
        "{WWW.:sub}",
        "^(?:www\\.([^.]+?))$",
        &.{"sub"},
        false,
    );
}

test "hostname fixed text ends at a hash or slash and refuses forbidden text" {
    try expect_compiled(.hostname, "a#b", "^(?:a)$", &.{}, false);
    try expect_compiled(.hostname, "a/b", "^(?:a)$", &.{}, false);
    try expect_refused(.hostname, "a b.example");
    try expect_refused(.hostname, "a@b.example");
    try expect_refused(.hostname, "a|b.example");
    try expect_refused(.hostname, "#a");
}

test "tab and newline code points come out of fixed text" {
    try expect_compiled(.search, "a\tb\nc", "^(?:abc)$", &.{}, false);
    try expect_compiled(.pathname, "/a\tb", "^(?:/ab)$", &.{}, false);
    try expect_compiled(.hostname, "exa\tmple.com", "^(?:example\\.com)$", &.{}, false);
}

test "group names accept identifier code points" {
    try expect_compiled(.pathname, "/:_id", "^(?:/([^\\/]+?))$", &.{"_id"}, false);
    try expect_compiled(.pathname, "/:$id", "^(?:/([^\\/]+?))$", &.{"$id"}, false);
    try expect_compiled(.pathname, "/:id1", "^(?:/([^\\/]+?))$", &.{"id1"}, false);
    try expect_compiled(.pathname, "/:é", "^(?:/([^\\/]+?))$", &.{"é"}, false);
    try expect_compiled(
        .pathname,
        "/:id²",
        "^(?:/([^\\/]+?)%C2%B2)$",
        &.{"id"},
        false,
    );
}

test "pattern syntax errors refuse to compile" {
    const refused_patterns = [_][]const u8{
        ":",
        ":1abc",
        "::id",
        "\\",
        "a\\",
        "{",
        "}",
        "{a",
        "a}",
        "{{a}}",
        "{a{b}}",
        "(abc",
        "()",
        "?a",
        "+a",
        "a?",
        "a+",
        "a??",
        ":id??",
        "*??",
        "**?",
        "{a}??",
        "/:id/:id",
        "/(a(b)c)",
        "/(?:a)",
        "/:id()",
        "{/:first/:second}",
        "{:first:second}",
        "{:id?}",
        "{:id*}",
        "{*?}",
        "{(a)?}",
        ":id*+",
    };
    for (refused_patterns) |pattern| {
        try expect_refused(.pathname, pattern);
    }
}

test "custom regular expression syntax errors refuse to compile" {
    const refused_patterns = [_][]const u8{
        "/(a**)",
        "/([z-a])",
        "/(a{2,1})",
        "/(a{,3})",
        "/(*a)",
        "/(\\k<name>)",
        "/(\\p{Foo}+)",
        "/(\\a)",
        "/(\\x4)",
        "/(\\u{110000})",
        "/([a-]+)",
        "/([-a]+)",
        "/([\\d-z])",
        "/(a]b)",
        "/(a}b)",
        "/(\\2)",
        "/([|])",
        "/(\\b+)",
        "/(^*)",
    };
    for (refused_patterns) |pattern| {
        try expect_refused(.pathname, pattern);
    }
}

test "custom regular expressions Node accepts compile" {
    try expect_compiled(
        .pathname,
        "/(a|b)+",
        "^(?:(?:/((?:a|b)(?:/(?:a|b))*))+)$",
        &.{"0"},
        true,
    );
    try expect_compiled(
        .pathname,
        "/([\\d&&\\w]+)",
        "^(?:/([\\d&&\\w]+))$",
        &.{"0"},
        true,
    );
    try expect_compiled(
        .pathname,
        "/(\\p{L}+)",
        "^(?:/(\\p{L}+))$",
        &.{"0"},
        true,
    );
    try expect_compiled(
        .pathname,
        "/([\\q{ab}])",
        "^(?:/([\\q{ab}]))$",
        &.{"0"},
        true,
    );
    try expect_compiled(
        .pathname,
        "/(a)(\\2)",
        "^(?:/(a)(\\2))$",
        &.{ "0", "1" },
        true,
    );
    try expect_compiled(
        .pathname,
        "/(a\\/b)",
        "^(?:/(a\\/b))$",
        &.{"0"},
        true,
    );
}

//
// Compiles one pattern with the allocator under test and frees the result, so
// the allocation failure check can fail each allocation in turn.
//
fn compile_and_free(allocator: std.mem.Allocator) !void {
    var compiled = (try node_url_pattern.compile_component(
        allocator,
        .pathname,
        "/books/:id(\\d+){-*}?/a b",
    )) orelse {
        return error.TestUnexpectedResult;
    };
    defer compiled.deinit(allocator);
    try testing.expect(compiled.regex_source.len > 0);
    try testing.expectEqual(@as(usize, 2), compiled.group_names.len);
}

test "allocation failures free every partial result" {
    try testing.checkAllAllocationFailures(testing.allocator, compile_and_free, .{});
}

//
// Compiles one hostname pattern with the allocator under test and frees the
// result, covering the punycode allocations in the allocation failure check.
//
fn compile_hostname_and_free(allocator: std.mem.Allocator) !void {
    var compiled = (try node_url_pattern.compile_component(
        allocator,
        .hostname,
        "münchen.:sub?",
    )) orelse {
        return error.TestUnexpectedResult;
    };
    defer compiled.deinit(allocator);
    try testing.expect(compiled.regex_source.len > 0);
}

test "hostname allocation failures free every partial result" {
    try testing.checkAllAllocationFailures(
        testing.allocator,
        compile_hostname_and_free,
        .{},
    );
}
