const std = @import("std");
const tag = @import("intl-locale-tag.zig");

const testing = std.testing;

fn expect_canonical(text: []const u8, expected: []const u8) !void {
    const canonical = try tag.canonicalize(testing.allocator, text);
    defer testing.allocator.free(canonical);
    try testing.expectEqualStrings(expected, canonical);
}

test "tags take the case and order of their canonical form" {
    try expect_canonical("EN-us", "en-US");
    try expect_canonical("zh-hant-tw", "zh-Hant-TW");
    try expect_canonical("de-DE-1996-1901", "de-DE-1901-1996");
    try expect_canonical("en-us-u-kn-true-ca-gregory-a-bc-x-priv", "en-US-a-bc-u-ca-gregory-kn-x-priv");
    try expect_canonical("ar-u-nu-arab-ca-islamic", "ar-u-ca-islamic-nu-arab");
    try expect_canonical("EN-t-DE-h0-hybrid", "en-t-de-h0-hybrid");
    try expect_canonical("en-t-h0-hybrid-a1-bcd", "en-t-a1-bcd-h0-hybrid");
    try expect_canonical("en-u-attr2-attr1-attr1", "en-u-attr1-attr2");
    try expect_canonical("de-u-co-phonebk-co-trad", "de-u-co-phonebk");
    try expect_canonical("en-x-a", "en-x-a");
    try expect_canonical("und", "und");
    try expect_canonical("en-12345", "en-12345");
}

test "aliases of languages, regions, variants and keyword types are replaced" {
    try expect_canonical("iw", "he");
    try expect_canonical("tl", "fil");
    try expect_canonical("sh", "sr-Latn");
    try expect_canonical("eng-US", "en-US");
    try expect_canonical("en-BU", "en-MM");
    try expect_canonical("en-840", "en-US");
    try expect_canonical("hy-arevela", "hy");
    try expect_canonical("en-US-POSIX", "en-US-u-va-posix");
    try expect_canonical("art-lojban", "jbo");
    try expect_canonical("en-u-ca-islamicc", "en-u-ca-islamic-civil");
    try expect_canonical("en-u-ks-primary", "en-u-ks-level1");
    try expect_canonical("en-u-kn-yes", "en-u-kn");
    try expect_canonical("en-u-kf", "en-u-kf");
}

test "tags that break the grammar are invalid and others unsupported" {
    const invalid = [_][]const u8{ "en-US-x", "de-DE-1996-1996", "en-u", "en-u-kn-abcdefghi", "en-a-aa-a-bb", "en-x-aaaaaaaaa", "en-t", "en-t-h0", "en-0", "en-", "en-US-" };
    for (invalid) |text| {
        try testing.expectError(error.InvalidTag, tag.canonicalize(testing.allocator, text));
    }
    const unsupported = [_][]const u8{ "", "en--us", "en_US", "  en", "zh-min-nan", "i-klingon", "x-private", "root", "1en", "zh-cmn", "caf\xc3\xa9", "en-Latn-Latn", "en-US-US", "en-1994-US", "en--", "-" };
    for (unsupported) |text| {
        try testing.expectError(error.Unsupported, tag.canonicalize(testing.allocator, text));
    }
}

test "the base name and the Unicode keywords of a canonical tag" {
    try testing.expectEqualStrings("en-Latn-US", tag.base_name("en-Latn-US-u-ca-gregory"));
    try testing.expectEqualStrings("de-DE-1901", tag.base_name("de-DE-1901-x-a"));
    try testing.expectEqualStrings("en", tag.base_name("en"));
    try testing.expectEqualStrings("gregory", tag.unicode_keyword("en-u-ca-gregory-nu-latn", "ca").?);
    try testing.expectEqualStrings("latn", tag.unicode_keyword("en-u-ca-gregory-nu-latn", "nu").?);
    try testing.expectEqualStrings("", tag.unicode_keyword("en-u-kn-nu-latn", "kn").?);
    try testing.expectEqualStrings("islamic-civil", tag.unicode_keyword("en-u-attr-ca-islamic-civil-x-ca-y", "ca").?);
    try testing.expect(tag.unicode_keyword("en-u-ca-gregory", "nu") == null);
    try testing.expect(tag.unicode_keyword("en-x-u-ca", "ca") == null);
}
