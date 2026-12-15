//
// Tests for intl-locale-data.zig: the codes, the aliases, the likely subtags and the facts of
// regions, checked against what node 26 gives.
//

const std = @import("std");
const data = @import("intl-locale-data.zig");

const testing = std.testing;
const Base = data.Base;

fn expect_base(base: Base, expected: []const u8) !void {
    var buffer: [32]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    try base.write(&writer);
    try testing.expectEqualStrings(expected, writer.buffered());
}

test "codes of languages, scripts and regions round trip" {
    var buffer: [3]u8 = undefined;
    try testing.expectEqual(@as(?u16, 0), data.encode_language("und"));
    try testing.expectEqualStrings("fr", data.decode_language(data.encode_language("fr").?, &buffer));
    try testing.expectEqualStrings("yue", data.decode_language(data.encode_language("yue").?, &buffer));
    try testing.expectEqual(@as(?u16, null), data.encode_language("abcd"));
    try testing.expectEqualStrings("AT", data.decode_region(data.encode_region("AT").?, &buffer));
    try testing.expectEqualStrings("419", data.decode_region(data.encode_region("419").?, &buffer));
    try testing.expectEqualStrings("Latn", data.decode_script(data.encode_script("Latn").?));
    try testing.expectEqual(@as(?u8, null), data.encode_script("Abcd"));
}

test "aliases replace deprecated languages, scripts and regions" {
    var buffer: [3]u8 = undefined;
    const sh = data.language_alias("sh").?;
    try testing.expectEqualStrings("sr", data.decode_language(sh.language, &buffer));
    try testing.expectEqualStrings("Latn", data.decode_script(sh.script));
    try testing.expectEqual(@as(?data.LanguageAlias, null), data.language_alias("en"));
    try testing.expectEqualStrings("Zinh", data.script_alias("Qaai").?);
    try testing.expectEqualStrings("DE", data.decode_region(data.region_alias("DD", "de", "").?, &buffer));
    try testing.expectEqualStrings("AM", data.decode_region(data.region_alias("SU", "hy", "").?, &buffer));
    try testing.expectEqualStrings("RU", data.decode_region(data.region_alias("SU", "en", "").?, &buffer));
    try testing.expectEqualStrings("RU", data.decode_region(data.region_alias("SU", "az", "Arab").?, &buffer));
}

test "maximize adds the likely script and region" {
    try expect_base(data.maximize(Base.init("und", "", "")), "en-Latn-US");
    try expect_base(data.maximize(Base.init("en", "Zzzz", "ZZ")), "en-Zzzz-ZZ");
    try expect_base(data.maximize(Base.init("aa", "", "ZZ")), "aa-Latn-ET");
    try expect_base(data.maximize(Base.init("xyz", "", "")), "xyz");
    try expect_base(data.maximize(Base.init("bh", "", "DE")), "bho-Deva-DE");
    try expect_base(data.maximize(Base.init("und", "Latn", "RU")), "krl-Latn-RU");
    try expect_base(data.maximize(Base.init("zh", "", "TW")), "zh-Hant-TW");
}

test "minimize removes the subtags maximize would add" {
    try expect_base(data.minimize(Base.init("zh", "Hant", "TW")), "zh-TW");
    try expect_base(data.minimize(Base.init("zh", "Hans", "HK")), "zh-Hans-HK");
    try expect_base(data.minimize(Base.init("en", "Zzzz", "ZZ")), "en");
    try expect_base(data.minimize(Base.init("und", "", "")), "en");
    try expect_base(data.minimize(Base.init("pa", "Arab", "")), "pa-PK");
    try expect_base(data.minimize(Base.init("xyz", "Hant", "ZZ")), "xyz-Hant-ZZ");
}

test "regions give their week, hour cycles, calendars and time zones" {
    const us = data.region_facts("US");
    try testing.expectEqual(@as(u8, 7), us.first_day);
    try testing.expectEqualStrings("h12", data.text_of(us.hour_cycles));
    const world = data.region_facts("");
    try testing.expectEqual(@as(u8, 1), world.first_day);
    try testing.expectEqualStrings("", data.text_of(data.region_facts("QQ").time_zones));
    try testing.expectEqualStrings("h12", data.hour_cycles("en", "001"));
    try testing.expectEqualStrings("h23", data.hour_cycles("de", "DE"));
}

test "numbering systems, collations and text direction" {
    try testing.expectEqualStrings("latn", data.numbering_systems(Base.init("ar", "Arab", "MA")));
    try testing.expectEqualStrings("latn", data.numbering_systems(Base.init("ar", "", "MA")));
    try testing.expectEqualStrings("arabext", data.numbering_systems(Base.init("pa", "Arab", "IN")));
    try testing.expectEqualStrings("arabext", data.numbering_systems(Base.init("pa", "", "PK")));
    try testing.expectEqualStrings("latn", data.numbering_systems(Base.init("pa", "Guru", "PK")));
    try testing.expectEqualStrings("latn", data.numbering_systems(Base.init("fa", "Zzzz", "PK")));
    try testing.expectEqualStrings("latn", data.numbering_systems(Base.init("en", "", "")));
    try testing.expectEqualStrings("emoji,eor", data.collations(Base.init("en", "", "")));
    try testing.expectEqualStrings("emoji,eor,phonebk", data.collations(Base.init("de", "", "AT")));
    try testing.expectEqualStrings("emoji,eor", data.collations(Base.init("de", "Hans", "BR")));
    try testing.expectEqualStrings("emoji,eor,pinyin,stroke,unihan,zhuyin", data.collations(Base.init("zh", "", "TW")));
    try testing.expect(data.is_right_to_left("Arab"));
    try testing.expect(!data.is_right_to_left("Latn"));
}
