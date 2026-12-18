//
// Tests for node-net-core.zig: address parsing and formatting against
// the values node v26.15.0 gives in net.isIP, net.isIPv4, net.isIPv6,
// socket address text and BlockList, plus BlockList rule matching
// across families, rule text and CIDR parsing. The expected values in
// the tables below come from probing that node version, including the
// zone identifier set, the mapped address text, the subnet and range
// cross family differences and the CIDR prefix form.
//

const std = @import("std");
const core = @import("node-net-core.zig");

const testing = std.testing;
const assert = std.debug.assert;

//
// Parses address text a test expects to hold an address, stopping the
// test where the text does not parse, so test bodies read as the
// addresses they compare.
//

pub fn must_parse(text: []const u8) core.Address {
    assert(text.len > 0);
    const parsed = core.parse_address(text);
    assert(parsed != null);
    const address = parsed.?;
    assert(address.family == .ipv4 or address.family == .ipv6);
    return address;
}

//
// Checks that address text formats to the expected canonical text and
// that the canonical text parses back to the same address, for the
// formatting tables below.
//

pub fn expect_format(text: []const u8, expected: []const u8) !void {
    assert(text.len > 0);
    assert(expected.len > 0);
    const address = must_parse(text);
    var buffer: [64]u8 = [_]u8{0} ** 64;
    const written = core.format_address(address, &buffer);
    try testing.expectEqualStrings(expected, written);
    const reparsed = must_parse(written);
    assert(reparsed.family == address.family);
    try testing.expectEqualSlices(u8, &address.bytes, &reparsed.bytes);
}

//
// Builds an address rule from address text, in the family the text
// parses to, for the rule matching tests.
//

pub fn address_rule(text: []const u8) core.Rule {
    assert(text.len > 0);
    const address = must_parse(text);
    const rule = core.Rule{
        .kind = .address,
        .family = address.family,
        .first = address.bytes,
        .second = [_]u8{0} ** 16,
        .prefix = 0,
    };
    assert(rule.kind == .address);
    assert(rule.family == address.family);
    return rule;
}

//
// Builds a range rule from its two end texts, which a test gives in
// one family, for the rule matching tests.
//

pub fn range_rule(start_text: []const u8, end_text: []const u8) core.Rule {
    assert(start_text.len > 0);
    assert(end_text.len > 0);
    const start = must_parse(start_text);
    const end = must_parse(end_text);
    assert(start.family == end.family);
    const rule = core.Rule{
        .kind = .range,
        .family = start.family,
        .first = start.bytes,
        .second = end.bytes,
        .prefix = 0,
    };
    assert(rule.kind == .range);
    return rule;
}

//
// Builds a subnet rule from network text and a prefix length, for
// the rule matching tests.
//

pub fn subnet_rule(text: []const u8, prefix: u32) core.Rule {
    assert(text.len > 0);
    const network = must_parse(text);
    assert(prefix <= core.prefix_limit(network.family));
    const rule = core.Rule{
        .kind = .subnet,
        .family = network.family,
        .first = network.bytes,
        .second = [_]u8{0} ** 16,
        .prefix = prefix,
    };
    assert(rule.kind == .subnet);
    assert(rule.prefix == prefix);
    return rule;
}

//
// Checks that a rule prints as the expected BlockList rule text.
//

pub fn expect_rule_text(rule: core.Rule, expected: []const u8) !void {
    assert(expected.len > 0);
    assert(rule.family == .ipv4 or rule.family == .ipv6);
    var buffer: [128]u8 = [_]u8{0} ** 128;
    const written = core.rule_text(rule, &buffer);
    assert(written.len == expected.len);
    try testing.expectEqualStrings(expected, written);
}

//
// Checks whether a rule matches address text, for the cross family
// tables below, where each row is one node BlockList check.
//

pub fn expect_matches(rule: core.Rule, text: []const u8, expected: bool) !void {
    assert(text.len > 0);
    const address = must_parse(text);
    const matched = core.rule_matches(rule, address);
    assert(matched == expected or matched != expected);
    try testing.expectEqual(expected, matched);
}

//
// Checks the numeric comparison of two address texts, for the
// comparison table below.
//

pub fn expect_compare(first_text: []const u8, second_text: []const u8, expected: i32) !void {
    assert(first_text.len > 0);
    assert(second_text.len > 0);
    assert(expected == -1 or expected == 0 or expected == 1);
    const compared = core.compare_address(must_parse(first_text), must_parse(second_text));
    assert(compared == -1 or compared == 0 or compared == 1);
    try testing.expectEqual(expected, compared);
}

//
// Checks whether address text falls in a subnet given as network text
// and a prefix length, for the subnet tables below.
//

pub fn expect_in_subnet(
    text: []const u8,
    network_text: []const u8,
    prefix: u32,
    expected: bool,
) !void {
    assert(text.len > 0);
    assert(network_text.len > 0);
    const network = must_parse(network_text);
    assert(prefix <= core.prefix_limit(network.family));
    const inside = core.address_in_subnet(must_parse(text), network, prefix);
    try testing.expectEqual(expected, inside);
}

test "ipv4 text parses to its four bytes" {
    const loopback = must_parse("127.0.0.1");
    try testing.expectEqual(core.Family.ipv4, loopback.family);
    try testing.expectEqualSlices(u8, &[_]u8{ 127, 0, 0, 1 }, loopback.bytes[0..4]);
    try testing.expectEqualSlices(u8, &([_]u8{0} ** 12), loopback.bytes[4..16]);
    const zero = must_parse("0.0.0.0");
    try testing.expectEqualSlices(u8, &[_]u8{ 0, 0, 0, 0 }, zero.bytes[0..4]);
    const broadcast = must_parse("255.255.255.255");
    try testing.expectEqualSlices(u8, &[_]u8{ 255, 255, 255, 255 }, broadcast.bytes[0..4]);
    const mixed = must_parse("192.168.0.254");
    try testing.expectEqualSlices(u8, &[_]u8{ 192, 168, 0, 254 }, mixed.bytes[0..4]);
    try testing.expectEqual(@as(u32, 4), core.is_ip("10.20.30.40"));
    try testing.expectEqual(@as(u32, 4), @intFromEnum(core.Family.ipv4));
}

test "ipv4 text node refuses does not parse" {
    const refused = [_][]const u8{
        "",
        "01.2.3.4",
        "00.0.0.0",
        "0.0.0.00",
        "1.02.3.4",
        "0177.0.0.1",
        "0001.2.3.4",
        "1.2.3",
        "1.2.3.4.5",
        "256.0.0.1",
        "999.0.0.1",
        "1.2.3.4000",
        " 1.2.3.4",
        "1.2.3.4 ",
        "1.2.3.4\n",
        "+1.2.3.4",
        "-1.2.3.4",
        "1..2.3",
        ".1.2.3",
        "1.2.3.",
        "1.2.3.4/8",
        "0x7f.0.0.1",
        "1.2.3.4%eth0",
        "1234",
        "1.2.3.4a",
        "a1.2.3.4",
        "1.2.3.4\x00",
    };
    for (refused) |text| {
        try testing.expectEqual(@as(?core.Address, null), core.parse_address(text));
        try testing.expectEqual(@as(u32, 0), core.is_ip(text));
    }
}

test "ipv6 text parses to its sixteen bytes" {
    const loopback = must_parse("::1");
    try testing.expectEqual(core.Family.ipv6, loopback.family);
    try testing.expectEqualSlices(u8, &([_]u8{0} ** 15), loopback.bytes[0..15]);
    try testing.expectEqual(@as(u8, 1), loopback.bytes[15]);
    const unspecified = must_parse("::");
    try testing.expectEqualSlices(u8, &([_]u8{0} ** 16), &unspecified.bytes);
    const full = must_parse("2001:0db8:0000:0000:0000:ff00:0042:8329");
    try testing.expectEqual(@as(u32, 0x2001), core.group_at(full.bytes, 0));
    try testing.expectEqual(@as(u32, 0x0db8), core.group_at(full.bytes, 1));
    try testing.expectEqual(@as(u32, 0xff00), core.group_at(full.bytes, 5));
    try testing.expectEqual(@as(u32, 0x8329), core.group_at(full.bytes, 7));
    const upper = must_parse("FFFF::AbCd");
    try testing.expectEqual(@as(u32, 0xffff), core.group_at(upper.bytes, 0));
    try testing.expectEqual(@as(u32, 0xabcd), core.group_at(upper.bytes, 7));
    const mapped = must_parse("::ffff:127.0.0.1");
    try testing.expectEqualSlices(u8, &[_]u8{ 0xff, 0xff, 127, 0, 0, 1 }, mapped.bytes[10..16]);
    const mapped_hex = must_parse("::ffff:7f00:1");
    try testing.expectEqualSlices(u8, &mapped.bytes, &mapped_hex.bytes);
    const embedded = must_parse("1:2:3:4:5:6:127.0.0.1");
    try testing.expectEqualSlices(u8, &[_]u8{ 127, 0, 0, 1 }, embedded.bytes[12..16]);
    try testing.expectEqual(@as(u32, 6), core.is_ip("fe80::1"));
    try testing.expectEqual(@as(u32, 6), @intFromEnum(core.Family.ipv6));
}

test "ipv6 forms with a double colon parse at the bounds" {
    const accepted = [_][]const u8{
        "1::",
        "1::1",
        "1:2:3:4:5:6:7::",
        "1:2:3:4:5:6::8",
        "::1:2:3:4:5:6:7",
        "1::2:3:4:5:6:7",
        "1:2:3:4:5::1.2.3.4",
        "ffff::ffff:1.2.3.4",
        "::127.0.0.1",
        "0:0:0:0:0:ffff:127.0.0.1",
        "abcd:ef01:2345:6789:abcd:ef01:2345:6789",
    };
    for (accepted) |text| {
        try testing.expectEqual(@as(u32, 6), core.is_ip(text));
    }
    const compressed = must_parse("1:2:3:4:5:6:7::");
    try testing.expectEqual(@as(u32, 7), core.group_at(compressed.bytes, 6));
    try testing.expectEqual(@as(u32, 0), core.group_at(compressed.bytes, 7));
    const tail = must_parse("1:2:3:4:5::1.2.3.4");
    try testing.expectEqual(@as(u32, 0), core.group_at(tail.bytes, 5));
    try testing.expectEqualSlices(u8, &[_]u8{ 1, 2, 3, 4 }, tail.bytes[12..16]);
}

test "ipv6 text node refuses does not parse" {
    const refused = [_][]const u8{
        "1:2:3:4:5:6:7:8:9",
        "1:2:3:4:5:6:7",
        "gggg::",
        "12345::",
        "1:2:3:4:5:6:7:127.0.0.1",
        "1:2:3:4:5:127.0.0.1",
        "1:2:3:4:5:6::1.2.3.4",
        "::ffff:01.2.3.4",
        "::ffff:256.0.0.1",
        "::ffff:1.2.3",
        "::ffff:1.2.3.4.5",
        "1.2.3.4::",
        ":::",
        "::::",
        ":",
        "1::2::3",
        "1:2::3:4::",
        "1:::2",
        ":1:2:3:4:5:6:7:8",
        "1:2:3:4:5:6:7:8:",
        "1::2:",
        "::1:",
        "1:2:3:4:5:6:7::8",
        "1:2:3:4:5:6:7:8::",
        "::1:2:3:4:5:6:7:8",
        "1::2:3:4:5:6:7:8",
        "  ::1",
        "::1 ",
        "[::1]",
        "abcd:ef01:2345:6789:abcd:ef01:2345:67890",
        "%::1",
        "::%",
        "fe80::1%",
    };
    for (refused) |text| {
        try testing.expectEqual(@as(?core.Address, null), core.parse_address(text));
        try testing.expectEqual(@as(u32, 0), core.is_ip(text));
    }
}

test "a zone identifier parses and drops" {
    const zoned = must_parse("fe80::1%eth0");
    const unzoned = must_parse("fe80::1");
    try testing.expectEqualSlices(u8, &unzoned.bytes, &zoned.bytes);
    try testing.expectEqual(@as(u32, 6), core.is_ip("fe80::1%1"));
    try testing.expectEqual(@as(u32, 6), core.is_ip("::1%lo"));
    try testing.expectEqual(@as(u32, 6), core.is_ip("::%lo"));
    try testing.expectEqual(@as(u32, 6), core.is_ip("fe80::1%25eth0"));
    try testing.expectEqual(@as(u32, 6), core.is_ip("fe80::1%a:b:c"));
    try testing.expectEqual(@as(u32, 6), core.is_ip("fe80::1%a-b.c"));
    try testing.expectEqual(@as(u32, 6), core.is_ip("::ffff:127.0.0.1%eth0"));
    try testing.expectEqual(@as(u32, 6), core.is_ip("1:2:3:4:5:6:7::%lo"));
    const long_zone = "fe80::1%" ++ ("0" ** 100);
    try testing.expectEqual(@as(u32, 6), core.is_ip(long_zone));
    try expect_format("fe80::1%eth0", "fe80::1");
}

test "a zone identifier outside the node set refuses" {
    const refused = [_][]const u8{
        "fe80::1%eth0%other",
        "fe80::1%%",
        "fe80::1%a b",
        "fe80::1%a/b",
        "fe80::1%a\\b",
        "fe80::1%a_b",
        "fe80::1%a~b",
        "fe80::1%a!b",
        "fe80::1%a@b",
        "fe80::1%a#b",
        "fe80::1%a$b",
        "fe80::1%a^b",
        "fe80::1%a&b",
        "fe80::1%a*b",
        "fe80::1%a+b",
        "fe80::1%a=b",
        "fe80::1%a,b",
        "fe80::1%a;b",
        "fe80::1%a?b",
        "fe80::1%a[b",
        "fe80::1%a]b",
        "fe80::1%\xc3\xa9",
        "fe80::1%a\tb",
    };
    for (refused) |text| {
        try testing.expectEqual(@as(u32, 0), core.is_ip(text));
    }
    try testing.expect(core.is_valid_zone("eth0"));
    try testing.expect(core.is_valid_zone("a:b-c.d"));
    try testing.expect(!core.is_valid_zone(""));
    try testing.expect(!core.is_valid_zone("a_b"));
    try testing.expect(core.is_zone_byte('-'));
    try testing.expect(!core.is_zone_byte('_'));
}

test "ipv4 formatting is dotted decimal" {
    try expect_format("127.0.0.1", "127.0.0.1");
    try expect_format("0.0.0.0", "0.0.0.0");
    try expect_format("255.255.255.255", "255.255.255.255");
    try expect_format("192.168.0.254", "192.168.0.254");
    var buffer: [15]u8 = [_]u8{0} ** 15;
    const written = core.format_address(must_parse("255.255.255.255"), &buffer);
    try testing.expectEqualStrings("255.255.255.255", written);
}

test "ipv6 formatting compresses the longest zero run" {
    try expect_format("::", "::");
    try expect_format("::0", "::");
    try expect_format("::1", "::1");
    try expect_format("1::", "1::");
    try expect_format("1::1", "1::1");
    try expect_format("2001:0db8:0000:0000:0000:ff00:0042:8329", "2001:db8::ff00:42:8329");
    try expect_format("1:0:0:2:0:0:0:3", "1:0:0:2::3");
    try expect_format("1:0:0:2:0:0:3:4", "1::2:0:0:3:4");
    try expect_format("0:0:1:0:0:0:2:3", "0:0:1::2:3");
    try expect_format("1:0:0:1:1:0:0:1", "1::1:1:0:0:1");
    try expect_format("1:1:0:0:1:0:0:0", "1:1:0:0:1::");
    try expect_format("0:0:0:1:0:0:0:1", "::1:0:0:0:1");
    try expect_format("abcd:0:0:0:0:0:0:ef01", "abcd::ef01");
    try expect_format("ff00:0:0:0:0:0:0:1", "ff00::1");
    try expect_format("FE80:0000:0000:0000:0000:0000:0000:0001", "fe80::1");
}

test "a single zero group stays written out" {
    try expect_format("2001:db8:0:1:1:1:1:1", "2001:db8:0:1:1:1:1:1");
    try expect_format("1:0:1:0:1:0:1:0", "1:0:1:0:1:0:1:0");
    try expect_format("0:1:0:1:0:1:0:1", "0:1:0:1:0:1:0:1");
    try expect_format("1:2:3:4:5:6:7:8", "1:2:3:4:5:6:7:8");
    const full = "ffff:ffff:ffff:ffff:ffff:ffff:ffff:ffff";
    try expect_format(full, full);
    var buffer: [39]u8 = [_]u8{0} ** 39;
    const written = core.format_address(must_parse(full), &buffer);
    try testing.expectEqualStrings(full, written);
}

test "mapped and compatible ipv6 forms print a dotted tail" {
    try expect_format("::ffff:127.0.0.1", "::ffff:127.0.0.1");
    try expect_format("::ffff:7f00:1", "::ffff:127.0.0.1");
    try expect_format("0:0:0:0:0:ffff:127.0.0.1", "::ffff:127.0.0.1");
    try expect_format("::ffff:0:0", "::ffff:0.0.0.0");
    try expect_format("::ffff:0:1", "::ffff:0.0.0.1");
    try expect_format("::ffff:ffff:ffff", "::ffff:255.255.255.255");
    try expect_format("::127.0.0.1", "::127.0.0.1");
    try expect_format("::7f00:1", "::127.0.0.1");
    try expect_format("::0.1.0.0", "::0.1.0.0");
    try expect_format("::1.0.0.0", "::1.0.0.0");
    try expect_format("::ffff:ffff", "::255.255.255.255");
    try expect_format("::0.0.0.2", "::2");
    try expect_format("::0.0.1.0", "::100");
    try expect_format("0:0:0:0:0:0:0:ffff", "::ffff");
    try expect_format("64:ff9b::127.0.0.1", "64:ff9b::7f00:1");
    try expect_format("0:0:0:0:1:ffff:127.0.0.1", "::1:ffff:7f00:1");
    try expect_format("0:0:0:0:0:fffe:127.0.0.1", "::fffe:7f00:1");
    try expect_format("0:0:0:0:0:1:127.0.0.1", "::1:7f00:1");
}

test "equality counts a mapped address as its ipv4 address" {
    try testing.expect(core.address_equal(must_parse("127.0.0.1"), must_parse("127.0.0.1")));
    try testing.expect(core.address_equal(must_parse("127.0.0.1"), must_parse("::ffff:127.0.0.1")));
    try testing.expect(core.address_equal(must_parse("::ffff:7f00:1"), must_parse("127.0.0.1")));
    try testing.expect(core.address_equal(must_parse("::1"), must_parse("0:0:0:0:0:0:0:1")));
    try testing.expect(!core.address_equal(must_parse("127.0.0.1"), must_parse("127.0.0.2")));
    try testing.expect(!core.address_equal(must_parse("127.0.0.1"), must_parse("::127.0.0.1")));
    try testing.expect(!core.address_equal(
        must_parse("127.0.0.1"),
        must_parse("::ffff:0:127.0.0.1"),
    ));
    try testing.expect(!core.address_equal(
        must_parse("127.0.0.1"),
        must_parse("64:ff9b::127.0.0.1"),
    ));
    try testing.expect(!core.address_equal(must_parse("::1"), must_parse("0.0.0.1")));
    try testing.expect(core.is_ipv4_mapped(must_parse("::ffff:127.0.0.1")));
    try testing.expect(!core.is_ipv4_mapped(must_parse("::127.0.0.1")));
    try testing.expect(!core.is_ipv4_mapped(must_parse("127.0.0.1")));
    const normalized = core.normalized_bytes(must_parse("127.0.0.1"));
    try testing.expectEqualSlices(u8, &must_parse("::ffff:127.0.0.1").bytes, &normalized);
    try testing.expect(core.has_mapped_bytes(normalized));
}

test "comparison is numeric with ipv4 at its mapped place" {
    try expect_compare("10.0.0.1", "10.0.0.2", -1);
    try expect_compare("10.0.0.2", "10.0.0.1", 1);
    try expect_compare("10.0.0.1", "::ffff:10.0.0.1", 0);
    try expect_compare("9.255.255.255", "10.0.0.0", -1);
    try expect_compare("::1", "::2", -1);
    try expect_compare("ffff::", "::ffff:255.255.255.255", 1);
    try expect_compare("127.0.0.1", "::1", 1);
    try expect_compare("127.0.0.1", "::127.0.0.1", 1);
    try expect_compare("127.0.0.1", "1::", -1);
    try expect_compare("::", "0.0.0.0", -1);
}

test "prefix masks hold the first prefix bits" {
    const zero_v4 = core.prefix_mask(.ipv4, 0);
    try testing.expectEqualSlices(u8, &([_]u8{0} ** 16), &zero_v4);
    const eight_v4 = core.prefix_mask(.ipv4, 8);
    try testing.expectEqualSlices(u8, &[_]u8{ 255, 0, 0, 0 }, eight_v4[0..4]);
    try testing.expectEqualSlices(u8, &([_]u8{0} ** 12), eight_v4[4..16]);
    const nine_v4 = core.prefix_mask(.ipv4, 9);
    try testing.expectEqualSlices(u8, &[_]u8{ 255, 128, 0, 0 }, nine_v4[0..4]);
    const full_v4 = core.prefix_mask(.ipv4, 32);
    try testing.expectEqualSlices(u8, &[_]u8{ 255, 255, 255, 255 }, full_v4[0..4]);
    const one_v6 = core.prefix_mask(.ipv6, 1);
    try testing.expectEqual(@as(u8, 128), one_v6[0]);
    try testing.expectEqual(@as(u8, 0), one_v6[1]);
    const ninety_seven_v6 = core.prefix_mask(.ipv6, 97);
    try testing.expectEqualSlices(u8, &([_]u8{255} ** 12), ninety_seven_v6[0..12]);
    try testing.expectEqual(@as(u8, 128), ninety_seven_v6[12]);
    const full_v6 = core.prefix_mask(.ipv6, 128);
    try testing.expectEqualSlices(u8, &([_]u8{255} ** 16), &full_v6);
    try testing.expectEqual(@as(u32, 32), core.prefix_limit(.ipv4));
    try testing.expectEqual(@as(u32, 128), core.prefix_limit(.ipv6));
}

test "subnet membership within a family" {
    try testing.expect(core.address_in_subnet(must_parse("10.1.2.3"), must_parse("10.0.0.0"), 8));
    try testing.expect(!core.address_in_subnet(must_parse("11.0.0.1"), must_parse("10.0.0.0"), 8));
    try testing.expect(core.address_in_subnet(must_parse("10.1.2.3"), must_parse("10.1.2.3"), 8));
    try expect_in_subnet("192.168.1.1", "192.168.0.0", 16, true);
    try expect_in_subnet("192.169.1.1", "192.168.0.0", 16, false);
    try testing.expect(core.address_in_subnet(must_parse("10.0.0.1"), must_parse("10.0.0.0"), 31));
    try testing.expect(!core.address_in_subnet(must_parse("10.0.0.2"), must_parse("10.0.0.0"), 31));
    try testing.expect(core.address_in_subnet(must_parse("10.0.0.1"), must_parse("10.0.0.1"), 32));
    try testing.expect(!core.address_in_subnet(must_parse("10.0.0.2"), must_parse("10.0.0.1"), 32));
    try testing.expect(core.address_in_subnet(must_parse("1.2.3.4"), must_parse("0.0.0.0"), 0));
    try expect_in_subnet("2001:db8::1", "2001:db8::", 32, true);
    try expect_in_subnet("2001:db9::1", "2001:db8::", 32, false);
    try testing.expect(core.address_in_subnet(must_parse("fe80::1"), must_parse("fe80::"), 10));
    try testing.expect(!core.address_in_subnet(must_parse("fec0::1"), must_parse("fe80::"), 10));
    try testing.expect(core.address_in_subnet(must_parse("::1"), must_parse("::1"), 128));
    try testing.expect(!core.address_in_subnet(must_parse("::2"), must_parse("::1"), 128));
    try testing.expect(core.address_in_subnet(must_parse("ffff::1"), must_parse("::"), 0));
}

test "subnet membership across families follows the mapped form" {
    try expect_in_subnet("::ffff:10.1.2.3", "10.0.0.0", 8, true);
    try expect_in_subnet("::ffff:11.0.0.1", "10.0.0.0", 8, false);
    try testing.expect(!core.address_in_subnet(must_parse("::1"), must_parse("0.0.0.0"), 0));
    try expect_in_subnet("::ffff:1.2.3.4", "0.0.0.0", 0, true);
    try testing.expect(core.address_in_subnet(must_parse("1.2.3.4"), must_parse("::"), 0));
    try testing.expect(core.address_in_subnet(must_parse("1.2.3.4"), must_parse("::"), 1));
    try testing.expect(!core.address_in_subnet(must_parse("1.2.3.4"), must_parse("8000::"), 1));
    try testing.expect(!core.address_in_subnet(must_parse("1.2.3.4"), must_parse("::"), 95));
    try testing.expect(!core.address_in_subnet(must_parse("1.2.3.4"), must_parse("::"), 96));
    try testing.expect(core.address_in_subnet(must_parse("1.2.3.4"), must_parse("::fffe:0:0"), 95));
    try expect_in_subnet("10.1.2.3", "::ffff:10.0.0.0", 104, true);
    try expect_in_subnet("11.0.0.1", "::ffff:10.0.0.0", 104, false);
    try expect_in_subnet("10.1.2.3", "::ffff:10.0.0.0", 80, true);
    try expect_in_subnet("10.1.2.3", "::ffff:10.0.0.0", 120, false);
    try expect_in_subnet("1.2.3.4", "::1.0.0.0", 104, false);
}

test "range membership includes both ends" {
    const start = must_parse("10.0.0.1");
    const end = must_parse("10.0.0.9");
    try testing.expect(core.address_in_range(must_parse("10.0.0.1"), start, end));
    try testing.expect(core.address_in_range(must_parse("10.0.0.5"), start, end));
    try testing.expect(core.address_in_range(must_parse("10.0.0.9"), start, end));
    try testing.expect(!core.address_in_range(must_parse("10.0.0.0"), start, end));
    try testing.expect(!core.address_in_range(must_parse("10.0.0.10"), start, end));
    try testing.expect(core.address_in_range(must_parse("::ffff:10.0.0.5"), start, end));
    try testing.expect(core.address_in_range(
        must_parse("10.0.0.5"),
        must_parse("::ffff:10.0.0.1"),
        must_parse("::ffff:10.0.0.9"),
    ));
    try testing.expect(!core.address_in_range(must_parse("10.0.0.5"), end, start));
    try testing.expect(core.address_in_range(
        must_parse("::1"),
        must_parse("::1"),
        must_parse("::1"),
    ));
    try testing.expect(!core.address_in_range(
        must_parse("::2"),
        must_parse("::1"),
        must_parse("::1"),
    ));
}

test "an address rule matches across families through the mapped form" {
    const v4_rule = address_rule("127.0.0.1");
    try expect_matches(v4_rule, "127.0.0.1", true);
    try expect_matches(v4_rule, "::ffff:127.0.0.1", true);
    try expect_matches(v4_rule, "::ffff:7f00:1", true);
    try expect_matches(v4_rule, "::127.0.0.1", false);
    try expect_matches(v4_rule, "127.0.0.2", false);
    const mapped_rule = address_rule("::ffff:127.0.0.1");
    try expect_matches(mapped_rule, "127.0.0.1", true);
    try expect_matches(mapped_rule, "::ffff:127.0.0.1", true);
    const v6_rule = address_rule("::1");
    try expect_matches(v6_rule, "::1", true);
    try expect_matches(v6_rule, "127.0.0.1", false);
    try expect_matches(v6_rule, "0.0.0.1", false);
    const zoned_rule = address_rule("fe80::1%eth0");
    try expect_matches(zoned_rule, "fe80::1", true);
    try expect_matches(zoned_rule, "fe80::1%eth0", true);
    try expect_matches(zoned_rule, "fe80::1%other", true);
    try expect_matches(zoned_rule, "fe80::2", false);
}

test "a subnet rule matches across families through the mapped form" {
    const v4_rule = subnet_rule("10.0.0.0", 8);
    try expect_matches(v4_rule, "10.1.2.3", true);
    try expect_matches(v4_rule, "::ffff:10.1.2.3", true);
    try expect_matches(v4_rule, "11.0.0.1", false);
    try expect_matches(v4_rule, "::ffff:11.0.0.1", false);
    const mapped_rule = subnet_rule("::ffff:10.0.0.0", 104);
    try expect_matches(mapped_rule, "10.1.2.3", true);
    try expect_matches(mapped_rule, "::ffff:10.1.2.3", true);
    try expect_matches(mapped_rule, "11.0.0.1", false);
    const all_v4 = subnet_rule("0.0.0.0", 0);
    try expect_matches(all_v4, "1.2.3.4", true);
    try expect_matches(all_v4, "::1", false);
    try expect_matches(all_v4, "::ffff:1.2.3.4", true);
    try expect_matches(all_v4, "::1.2.3.4", false);
    const all_v6 = subnet_rule("::", 0);
    try expect_matches(all_v6, "1.2.3.4", true);
    try expect_matches(all_v6, "::1", true);
    try expect_matches(all_v6, "::ffff:1.2.3.4", true);
    const host_bits = subnet_rule("10.1.2.3", 8);
    try expect_matches(host_bits, "10.9.9.9", true);
    const v6_rule = subnet_rule("2001:db8::", 32);
    try expect_matches(v6_rule, "2001:db8::1", true);
    try expect_matches(v6_rule, "2001:db9::1", false);
    try expect_matches(v6_rule, "10.0.0.1", false);
}

test "a range rule matches across families only through mapped ends" {
    const v4_rule = range_rule("10.0.0.1", "10.0.0.9");
    try expect_matches(v4_rule, "10.0.0.1", true);
    try expect_matches(v4_rule, "10.0.0.9", true);
    try expect_matches(v4_rule, "10.0.0.0", false);
    try expect_matches(v4_rule, "::ffff:10.0.0.5", true);
    try expect_matches(v4_rule, "::10.0.0.5", false);
    const mapped_rule = range_rule("::ffff:10.0.0.1", "::ffff:10.0.0.9");
    try expect_matches(mapped_rule, "10.0.0.5", true);
    try expect_matches(mapped_rule, "::ffff:10.0.0.5", true);
    try expect_matches(mapped_rule, "::ffff:10.0.0.10", false);
    const wide_rule = range_rule("::", "ffff::");
    try expect_matches(wide_rule, "::ffff:1.2.3.4", true);
    try expect_matches(wide_rule, "::1", true);
    try expect_matches(wide_rule, "1.2.3.4", false);
    const mapped_end_rule = range_rule("::", "::ffff:2.0.0.0");
    try expect_matches(mapped_end_rule, "::ffff:1.2.3.4", true);
    try expect_matches(mapped_end_rule, "1.2.3.4", false);
    const mapped_start_rule = range_rule("::ffff:1.0.0.0", "1::");
    try expect_matches(mapped_start_rule, "::ffff:1.2.3.4", true);
    try expect_matches(mapped_start_rule, "1.2.3.4", false);
    const all_v4 = range_rule("0.0.0.0", "255.255.255.255");
    try expect_matches(all_v4, "::ffff:1.2.3.4", true);
    try expect_matches(all_v4, "::1", false);
    try expect_matches(all_v4, "::1.2.3.4", false);
    const same_ends = range_rule("10.0.0.1", "10.0.0.1");
    try expect_matches(same_ends, "10.0.0.1", true);
    try expect_matches(same_ends, "10.0.0.2", false);
}

test "rule text matches the BlockList rules list" {
    try expect_rule_text(address_rule("127.0.0.1"), "Address: IPv4 127.0.0.1");
    try expect_rule_text(address_rule("::1"), "Address: IPv6 ::1");
    try expect_rule_text(address_rule("::ffff:127.0.0.1"), "Address: IPv6 ::ffff:127.0.0.1");
    try expect_rule_text(address_rule("::127.0.0.1"), "Address: IPv6 ::127.0.0.1");
    try expect_rule_text(
        address_rule("FE80:0000:0000:0000:0000:0000:0000:0001"),
        "Address: IPv6 fe80::1",
    );
    try expect_rule_text(address_rule("fe80::1%eth0"), "Address: IPv6 fe80::1");
    try expect_rule_text(range_rule("10.0.0.1", "10.0.0.9"), "Range: IPv4 10.0.0.1-10.0.0.9");
    try expect_rule_text(range_rule("::1", "::ffff"), "Range: IPv6 ::1-::ffff");
    try expect_rule_text(
        range_rule("2001:db8::1", "2001:db8::ffff"),
        "Range: IPv6 2001:db8::1-2001:db8::ffff",
    );
    try expect_rule_text(
        range_rule("::", "::ffff:ffff:ffff"),
        "Range: IPv6 ::-::ffff:255.255.255.255",
    );
    try expect_rule_text(subnet_rule("10.0.0.0", 8), "Subnet: IPv4 10.0.0.0/8");
    try expect_rule_text(subnet_rule("10.1.2.3", 8), "Subnet: IPv4 10.1.2.3/8");
    try expect_rule_text(subnet_rule("0.0.0.0", 0), "Subnet: IPv4 0.0.0.0/0");
    try expect_rule_text(subnet_rule("2001:db8::", 32), "Subnet: IPv6 2001:db8::/32");
    try expect_rule_text(subnet_rule("2001:db8::1", 32), "Subnet: IPv6 2001:db8::1/32");
    try expect_rule_text(subnet_rule("::ffff:127.0.0.0", 120), "Subnet: IPv6 ::ffff:127.0.0.0/120");
    try expect_rule_text(subnet_rule("::", 0), "Subnet: IPv6 ::/0");
    try testing.expectEqualStrings("IPv4", core.family_label(.ipv4));
    try testing.expectEqualStrings("IPv6", core.family_label(.ipv6));
}

test "cidr text parses to a subnet rule" {
    const cases = [_]struct {
        text: []const u8,
        rule_text: []const u8,
    }{
        .{
            .text = "10.0.0.0/8",
            .rule_text = "Subnet: IPv4 10.0.0.0/8",
        },
        .{
            .text = "10.1.2.3/8",
            .rule_text = "Subnet: IPv4 10.1.2.3/8",
        },
        .{
            .text = "0.0.0.0/0",
            .rule_text = "Subnet: IPv4 0.0.0.0/0",
        },
        .{
            .text = "1.2.3.4/32",
            .rule_text = "Subnet: IPv4 1.2.3.4/32",
        },
        .{
            .text = "::/0",
            .rule_text = "Subnet: IPv6 ::/0",
        },
        .{
            .text = "::1/128",
            .rule_text = "Subnet: IPv6 ::1/128",
        },
        .{
            .text = "2001:db8::/32",
            .rule_text = "Subnet: IPv6 2001:db8::/32",
        },
        .{
            .text = "fe80::1%eth0/64",
            .rule_text = "Subnet: IPv6 fe80::1/64",
        },
        .{
            .text = "::ffff:127.0.0.0/120",
            .rule_text = "Subnet: IPv6 ::ffff:127.0.0.0/120",
        },
    };
    for (cases) |case| {
        const parsed = core.parse_cidr(case.text);
        try testing.expect(parsed != null);
        const rule = parsed.?;
        try testing.expectEqual(core.RuleKind.subnet, rule.kind);
        try expect_rule_text(rule, case.rule_text);
    }
    const v4_rule = core.parse_cidr("10.0.0.0/8").?;
    try testing.expectEqual(core.Family.ipv4, v4_rule.family);
    try testing.expectEqual(@as(u32, 8), v4_rule.prefix);
    try expect_matches(v4_rule, "::ffff:10.1.2.3", true);
    const v6_rule = core.parse_cidr("2001:db8::/32").?;
    try testing.expectEqual(core.Family.ipv6, v6_rule.family);
    try testing.expectEqual(@as(u32, 32), v6_rule.prefix);
}

test "cidr text node refuses does not parse" {
    const refused = [_][]const u8{
        "10.0.0.0/33",
        "10.0.0.0/-1",
        "10.0.0.0/+8",
        "10.0.0.0/08",
        "10.0.0.0/008",
        "10.0.0.0/0008",
        "10.0.0.0/+0",
        "10.0.0.0/-0",
        "10.0.0.0/",
        "/8",
        "10.0.0.0",
        "10.0.0.0/8/8",
        " 10.0.0.0/8",
        "10.0.0.0/8 ",
        "10.0.0.0 /8",
        "10.0.0.0/ 8",
        "01.0.0.0/8",
        "256.0.0.0/8",
        "::/129",
        "2001:db8::/032",
        "::1/0128",
        "10.0.0.0/8.0",
        "10.0.0.0/8a",
        "10.0.0.0/a8",
        "10.0.0.0/999999999999999999999",
        "10.0.0.0/1e2",
        "10.0.0.0/0x8",
        "",
        "/",
        "fe80::1%a_b/64",
    };
    for (refused) |text| {
        try testing.expectEqual(@as(?core.Rule, null), core.parse_cidr(text));
    }
    try testing.expectEqual(@as(?u32, 0), core.parse_cidr_prefix("0"));
    try testing.expectEqual(@as(?u32, 128), core.parse_cidr_prefix("128"));
    try testing.expectEqual(@as(?u32, null), core.parse_cidr_prefix("08"));
    try testing.expectEqual(@as(?u32, null), core.parse_cidr_prefix(""));
    try testing.expectEqual(@as(?u32, null), core.parse_cidr_prefix("-1"));
}

test "the parsing helpers hold their bounds" {
    try testing.expectEqual(@as(?u8, 0), core.parse_ipv4_part("0"));
    try testing.expectEqual(@as(?u8, 255), core.parse_ipv4_part("255"));
    try testing.expectEqual(@as(?u8, null), core.parse_ipv4_part("00"));
    try testing.expectEqual(@as(?u8, null), core.parse_ipv4_part("256"));
    try testing.expectEqual(@as(?u8, null), core.parse_ipv4_part(""));
    try testing.expectEqual(@as(?u32, 15), core.hex_digit_value('f'));
    try testing.expectEqual(@as(?u32, 15), core.hex_digit_value('F'));
    try testing.expectEqual(@as(?u32, 9), core.hex_digit_value('9'));
    try testing.expectEqual(@as(?u32, null), core.hex_digit_value('g'));
    try testing.expectEqual(@as(?u32, 0xabcd), core.parse_hex_group("AbCd"));
    try testing.expectEqual(@as(?u32, null), core.parse_hex_group("abcde"));
    try testing.expectEqual(@as(?u32, null), core.parse_hex_group(""));
    const side = core.parse_ipv6_side("1:2:127.0.0.1", true).?;
    try testing.expectEqual(@as(u32, 4), side.count);
    try testing.expectEqual(@as(u32, 0x7f00), side.groups[2]);
    try testing.expectEqual(
        @as(?core.GroupList, null),
        core.parse_ipv6_side("1:127.0.0.1:2", true),
    );
    try testing.expectEqual(@as(?core.GroupList, null), core.parse_ipv6_side("127.0.0.1", false));
    const empty_side = core.parse_ipv6_side("", true).?;
    try testing.expectEqual(@as(u32, 0), empty_side.count);
    try testing.expectEqual(@as(?core.Address, null), core.parse_ipv6_address("127.0.0.1"));
    try testing.expectEqual(@as(?core.Address, null), core.parse_ipv4_address("::1"));
}

test "the formatting helpers hold their bounds" {
    const run = core.longest_zero_run([_]u32{ 1, 0, 0, 2, 0, 0, 0, 3 });
    try testing.expectEqual(@as(u32, 4), run.start);
    try testing.expectEqual(@as(u32, 3), run.length);
    const tie = core.longest_zero_run([_]u32{ 1, 0, 0, 2, 0, 0, 3, 4 });
    try testing.expectEqual(@as(u32, 1), tie.start);
    try testing.expectEqual(@as(u32, 2), tie.length);
    const single = core.longest_zero_run([_]u32{ 1, 0, 1, 0, 1, 0, 1, 0 });
    try testing.expectEqual(@as(u32, 1), single.length);
    const none = core.longest_zero_run([_]u32{ 1, 2, 3, 4, 5, 6, 7, 8 });
    try testing.expectEqual(@as(u32, 0), none.length);
    var storage: [32]u8 = [_]u8{0} ** 32;
    var writer = core.TextWriter{
        .buffer = &storage,
        .length = 0,
    };
    writer.append_text("Subnet: ");
    writer.append_decimal(128);
    writer.append_byte('/');
    writer.append_hex_group(0xdb8);
    try testing.expectEqualStrings("Subnet: 128/db8", storage[0..writer.length]);
    var copied: [8]u8 = [_]u8{0} ** 8;
    const written = core.copy_text_to_buffer("::ffff:", &copied);
    try testing.expectEqualStrings("::ffff:", written);
    const rule = range_rule("10.0.0.1", "10.0.0.9");
    try testing.expect(core.address_equal(core.rule_first_address(rule), must_parse("10.0.0.1")));
    try testing.expect(core.address_equal(core.rule_second_address(rule), must_parse("10.0.0.9")));
    try testing.expectEqual(@as(i32, -1), core.compare_bytes([_]u8{0} ** 16, [_]u8{1} ** 16));
    try testing.expectEqual(@as(i32, 0), core.compare_bytes([_]u8{7} ** 16, [_]u8{7} ** 16));
}

test "a caller built ipv4 address reads only its four bytes" {
    var address = must_parse("127.0.0.1");
    address.bytes[4] = 0xaa;
    address.bytes[15] = 0xbb;
    try testing.expect(core.address_equal(address, must_parse("::ffff:127.0.0.1")));
    var buffer: [64]u8 = [_]u8{0} ** 64;
    try testing.expectEqualStrings("127.0.0.1", core.format_address(address, &buffer));
    try testing.expect(core.address_in_subnet(address, must_parse("127.0.0.0"), 8));
    const rule = address_rule("127.0.0.1");
    try testing.expect(core.rule_matches(rule, address));
}
