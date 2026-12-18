//
// The address and BlockList rule logic node:net runs, over address values
// alone: parsing and formatting IPv4 and IPv6 text as node v26.15.0 does
// in net.isIP, net.isIPv4, net.isIPv6, socket address text and BlockList,
// plus the comparisons a BlockList check makes. This file imports only
// the standard library, so its tests run without the runtime. The caller
// in node:net owns argument checks, error codes and messages, sockets and
// the list of rules; this file owns what an address is and whether a rule
// matches it.
//
// Three node behaviours run through the code below and are worth naming
// in one place. First, an IPv6 zone identifier such as the eth0 in
// fe80::1%eth0 is accepted when parsing and then dropped, because the
// address value carries no zone, matching node, where a BlockList rule
// added with a zone prints without one and matches the address with any
// zone or none. Second, an IPv4 address and its IPv4-mapped IPv6 form,
// such as 127.0.0.1 and ::ffff:127.0.0.1, count as the same address for
// equality and subnet checks, so a subnet rule in either family can
// match an address in the other. Third, a range rule is narrower: node
// matches an IPv4 address against an IPv6 range only when both ends of
// the range are IPv4-mapped, and an IPv6 address against an IPv4 range
// only when the address is IPv4-mapped, even where the mapped form of
// the address falls inside a wider IPv6 range. rule_matches keeps that
// difference; address_in_range alone does not.
//

const std = @import("std");

//
// The assertion function every function below uses to check its inputs
// and its result, so a failed check stops the program at the fault.
//

const assert = std.debug.assert;

//
// The address family, with the number net.isIP returns for it and the
// number a socket address carries, so the caller converts with a cast
// rather than a table.
//

pub const Family = enum(u32) {
    //
    // An IPv4 address, four bytes in dotted decimal text.
    //

    ipv4 = 4,

    //
    // An IPv6 address, sixteen bytes in colon separated hex text.
    //

    ipv6 = 6,
};

//
// One IP address as bytes, with its family, so node:net can pass an
// address between parsing, formatting, socket calls and BlockList checks
// without carrying text. An IPv4 address holds its four bytes in
// bytes[0..4] and zeroes after them when it comes from parse_address;
// the functions below read only the bytes the family uses, so bytes
// after the fourth in an IPv4 value a caller built never change a
// result. An IPv6 address uses all sixteen bytes, most significant
// first, as they appear on the wire.
//

pub const Address = struct {
    //
    // Which family the address belongs to, deciding how many of the
    // bytes count and how the text form reads.
    //

    family: Family,

    //
    // The address bytes, most significant first: four used bytes for
    // IPv4, sixteen for IPv6.
    //

    bytes: [16]u8,
};

//
// The kind of one BlockList rule, matching the three ways node adds a
// rule: one address, a range of addresses, or a subnet.
//

pub const RuleKind = enum(u32) {
    //
    // One address, held in the rule's first bytes.
    //

    address,

    //
    // Every address from the rule's first bytes to its second bytes,
    // both ends included.
    //

    range,

    //
    // Every address sharing the first prefix bits of the rule's first
    // bytes, where prefix is the rule's prefix count.
    //

    subnet,
};

//
// One BlockList rule as data the caller stores in its list, in the order
// rules were added. first holds the address, the range start or the
// subnet network, in the same byte layout Address uses. second holds
// the range end and is unused by the other kinds. prefix holds the
// subnet prefix length in bits and is unused by the other kinds. The
// network bytes keep any host bits the caller gave, as node keeps them
// in the rule text, so 10.1.2.3/8 prints as given and still matches the
// whole /8.
//

pub const Rule = struct {
    //
    // Which of the three rule kinds this rule is, deciding how the
    // remaining fields read.
    //

    kind: RuleKind,

    //
    // The family the rule was added in, deciding how its bytes read
    // and which label its text carries.
    //

    family: Family,

    //
    // The address, range start or subnet network bytes, most
    // significant first, four used bytes for IPv4 and sixteen for
    // IPv6.
    //

    first: [16]u8,

    //
    // The range end bytes in the same layout, unused unless the kind
    // is range.
    //

    second: [16]u8,

    //
    // The subnet prefix length in bits, from 0 to 32 for IPv4 and 0
    // to 128 for IPv6, unused unless the kind is subnet.
    //

    prefix: u32,
};

//
// The longest run of zero groups in an IPv6 address, as a start group
// and a group count, so the formatter can write the run as :: once and
// the tests can check the choice directly. A count below two means no
// run is written as ::, matching node, where a single zero group stays
// a 0 in the text.
//

pub const ZeroRun = struct {
    //
    // The first group of the run, from 0 to 7.
    //

    start: u32,

    //
    // How many zero groups the run covers, from 0 to 8.
    //

    length: u32,
};

//
// The eight groups of one side of an IPv6 address while parsing, with
// how many are filled, so each side of a :: is read on its own before
// the two sides are joined. An embedded IPv4 tail fills two groups.
//

pub const GroupList = struct {
    //
    // The groups read so far, each from 0 to 0xffff, in text order.
    //

    groups: [8]u32,

    //
    // How many groups are filled, from 0 to 8.
    //

    count: u32,
};

//
// A writer over a caller owned buffer that tracks how much text it
// holds, so the formatters build text in a fixed stack buffer and then
// copy it to the caller's buffer in one step. Writing past the end of
// the buffer is a fault in the caller and asserts, because every text
// form here has a known longest length.
//

pub const TextWriter = struct {
    //
    // The buffer the text is written into, borrowed from the caller
    // for the life of the writer.
    //

    buffer: []u8,

    //
    // How many bytes of text the buffer holds so far.
    //

    length: u32 = 0,

    //
    // Appends one byte to the text, for the separators and digits the
    // formatters write one at a time.
    //

    pub fn append_byte(writer: *TextWriter, byte: u8) void {
        assert(writer.length <= writer.buffer.len);
        assert(byte != 0);
        if (writer.length < writer.buffer.len) {
            writer.buffer[writer.length] = byte;
        }
        writer.length += 1;
        assert(writer.length <= writer.buffer.len);
    }

    //
    // Appends a run of text to the writer, for the fixed words a rule
    // text starts with.
    //

    pub fn append_text(writer: *TextWriter, text: []const u8) void {
        assert(writer.length <= writer.buffer.len);
        assert(text.len <= writer.buffer.len);
        var index: u32 = 0;
        while (index < text.len) {
            writer.append_byte(text[index]);
            index += 1;
        }
        assert(index == text.len);
        assert(writer.length <= writer.buffer.len);
    }

    //
    // Appends a value in decimal with no leading zeroes, for IPv4
    // bytes and subnet prefix lengths. The values written here stay
    // below 10000, so four digit places always hold the text.
    //

    pub fn append_decimal(writer: *TextWriter, value: u32) void {
        assert(value < 10000);
        assert(writer.length <= writer.buffer.len);
        var digits: [4]u8 = [_]u8{0} ** 4;
        var count: u32 = 0;
        var rest = value;
        while (true) {
            digits[count] = @intCast('0' + (rest % 10));
            count += 1;
            rest = @divFloor(rest, 10);
            if (rest == 0) {
                break;
            }
        }
        assert(count >= 1);
        assert(count <= 4);
        while (count > 0) {
            count -= 1;
            writer.append_byte(digits[count]);
        }
    }

    //
    // Appends one IPv6 group in lowercase hex with no leading zeroes,
    // as node prints socket addresses and BlockList rules.
    //

    pub fn append_hex_group(writer: *TextWriter, value: u32) void {
        assert(value <= 0xffff);
        assert(writer.length <= writer.buffer.len);
        const hex_digits = "0123456789abcdef";
        var digits: [4]u8 = [_]u8{0} ** 4;
        var count: u32 = 0;
        var rest = value;
        while (true) {
            digits[count] = hex_digits[rest % 16];
            count += 1;
            rest = @divFloor(rest, 16);
            if (rest == 0) {
                break;
            }
        }
        assert(count >= 1);
        assert(count <= 4);
        while (count > 0) {
            count -= 1;
            writer.append_byte(digits[count]);
        }
    }
};

//
// Parses address text into an Address, or returns null where the text
// is not an address node accepts. Text with a colon reads as IPv6 and
// text without one reads as IPv4, so an IPv4 address with a zone, such
// as 1.2.3.4%eth0, fails, matching net.isIP. An IPv6 zone identifier is
// accepted and dropped, as the file header describes.
//

pub fn parse_address(text: []const u8) ?Address {
    var colon_count: u32 = 0;
    for (text) |byte| {
        if (byte == ':') {
            colon_count += 1;
        }
    }
    assert(colon_count <= text.len);
    if (colon_count > 0) {
        const parsed = parse_ipv6_address(text);
        if (parsed) |address| {
            assert(address.family == .ipv6);
        }
        return parsed;
    }
    const parsed = parse_ipv4_address(text);
    if (parsed) |address| {
        assert(address.family == .ipv4);
        assert(address.bytes[4] == 0);
        assert(address.bytes[15] == 0);
    }
    return parsed;
}

//
// Returns 4 where the text is an IPv4 address, 6 where it is an IPv6
// address and 0 where it is neither, matching net.isIP, so the caller
// returns this number to JavaScript unchanged.
//

pub fn is_ip(text: []const u8) u32 {
    const parsed = parse_address(text);
    if (parsed) |address| {
        const family_number = @intFromEnum(address.family);
        assert(family_number == 4 or family_number == 6);
        assert(text.len > 0);
        return family_number;
    }
    assert(parsed == null);
    return 0;
}

//
// Parses dotted decimal IPv4 text into an Address, or returns null.
// Each of the four parts is one to three decimal digits, at most 255,
// with no leading zero unless the part is a single 0, because node
// refuses forms such as 01.2.3.4 and 00.0.0.0. Spaces, signs and any
// other character refuse the whole text.
//

pub fn parse_ipv4_address(text: []const u8) ?Address {
    const maybe_bytes = parse_ipv4_bytes(text);
    if (maybe_bytes == null) {
        assert(text.len >= 0);
        return null;
    }
    const four_bytes = maybe_bytes.?;
    var address = Address{
        .family = .ipv4,
        .bytes = [_]u8{0} ** 16,
    };
    var index: u32 = 0;
    while (index < 4) {
        address.bytes[index] = four_bytes[index];
        index += 1;
    }
    assert(index == 4);
    assert(address.bytes[4] == 0);
    assert(address.bytes[15] == 0);
    return address;
}

//
// Parses dotted decimal IPv4 text into its four bytes, or returns
// null, under the same rules parse_ipv4_address describes. The IPv6
// parser uses this for an embedded IPv4 tail, so the tail follows the
// same leading zero rule, and node refuses ::ffff:01.2.3.4.
//

pub fn parse_ipv4_bytes(text: []const u8) ?[4]u8 {
    var result: [4]u8 = [_]u8{0} ** 4;
    var part_count: u32 = 0;
    var start: u32 = 0;
    var finished = false;
    while (!finished) {
        assert(start <= text.len);
        assert(part_count <= 4);
        var end = start;
        while (end < text.len) {
            if (text[end] == '.') {
                break;
            }
            end += 1;
        }
        const part = text[start..end];
        const maybe_value = parse_ipv4_part(part);
        if (maybe_value == null) {
            return null;
        }
        if (part_count >= 4) {
            return null;
        }
        result[part_count] = maybe_value.?;
        part_count += 1;
        if (end == text.len) {
            finished = true;
        } else {
            start = end + 1;
            if (start > text.len) {
                return null;
            }
        }
    }
    assert(part_count <= 4);
    if (part_count != 4) {
        return null;
    }
    assert(start <= text.len);
    return result;
}

//
// Parses one dotted decimal part into a byte, or returns null where
// the part is empty, longer than three digits, holds a character
// other than a digit, has a leading zero on a longer part, or names a
// value above 255.
//

pub fn parse_ipv4_part(part: []const u8) ?u8 {
    if (part.len == 0) {
        return null;
    }
    if (part.len > 3) {
        return null;
    }
    if (part.len > 1) {
        if (part[0] == '0') {
            return null;
        }
    }
    var value: u32 = 0;
    var index: u32 = 0;
    while (index < part.len) {
        const byte = part[index];
        if (byte < '0' or byte > '9') {
            return null;
        }
        value = (value * 10) + (byte - '0');
        index += 1;
    }
    assert(index == part.len);
    assert(value <= 999);
    if (value > 255) {
        return null;
    }
    const byte_value: u8 = @intCast(value);
    assert(byte_value <= 255);
    return byte_value;
}

//
// Parses IPv6 text into an Address, or returns null. The grammar is
// the one node accepts: eight groups of one to four hex digits, or a
// single :: standing for one or more zero groups, with an embedded
// dotted decimal IPv4 tail allowed as the last two groups. A zone
// identifier after a % is accepted and dropped where it holds only
// letters, digits, dots, hyphens and colons and is not empty, which
// is the set node accepts, so fe80::1%eth0 and fe80::1%a:b parse and
// fe80::1%, fe80::1%a_b and fe80::1%a/b do not. Brackets, spaces and
// a second :: refuse the text.
//

pub fn parse_ipv6_address(text: []const u8) ?Address {
    var address_text = text;
    const percent_index = std.mem.indexOfScalar(u8, text, '%');
    if (percent_index) |found| {
        const zone = text[found + 1 ..];
        if (!is_valid_zone(zone)) {
            return null;
        }
        address_text = text[0..found];
        assert(address_text.len < text.len);
    }
    if (address_text.len == 0) {
        return null;
    }
    if (std.mem.indexOfScalar(u8, address_text, ':') == null) {
        return null;
    }
    if (std.mem.indexOf(u8, address_text, ":::") != null) {
        return null;
    }
    const double_index = std.mem.indexOf(u8, address_text, "::");
    var groups: [8]u32 = [_]u32{0} ** 8;
    if (double_index) |found| {
        const rest = address_text[found + 2 ..];
        if (std.mem.indexOf(u8, rest, "::") != null) {
            return null;
        }
        const head_text = address_text[0..found];
        const tail_text = rest;
        const maybe_head = parse_ipv6_side(head_text, false);
        if (maybe_head == null) {
            return null;
        }
        const maybe_tail = parse_ipv6_side(tail_text, true);
        if (maybe_tail == null) {
            return null;
        }
        const head = maybe_head.?;
        const tail = maybe_tail.?;
        assert(head.count <= 8);
        assert(tail.count <= 8);
        if (head.count + tail.count > 7) {
            return null;
        }
        var head_index: u32 = 0;
        while (head_index < head.count) {
            groups[head_index] = head.groups[head_index];
            head_index += 1;
        }
        var tail_index: u32 = 0;
        while (tail_index < tail.count) {
            const place = 8 - tail.count + tail_index;
            groups[place] = tail.groups[tail_index];
            tail_index += 1;
        }
        assert(head_index == head.count);
        assert(tail_index == tail.count);
    } else {
        const maybe_whole = parse_ipv6_side(address_text, true);
        if (maybe_whole == null) {
            return null;
        }
        const whole = maybe_whole.?;
        assert(whole.count <= 8);
        if (whole.count != 8) {
            return null;
        }
        var index: u32 = 0;
        while (index < 8) {
            groups[index] = whole.groups[index];
            index += 1;
        }
        assert(index == 8);
    }
    var address = Address{
        .family = .ipv6,
        .bytes = [_]u8{0} ** 16,
    };
    var group_index: u32 = 0;
    while (group_index < 8) {
        const group = groups[group_index];
        assert(group <= 0xffff);
        address.bytes[group_index * 2] = @intCast(@divFloor(group, 256));
        address.bytes[group_index * 2 + 1] = @intCast(group % 256);
        group_index += 1;
    }
    assert(group_index == 8);
    assert(address.family == .ipv6);
    return address;
}

//
// Returns whether a zone identifier is one node accepts after the %
// in IPv6 text: not empty, and every character a letter, a digit, a
// dot, a hyphen or a colon. A second % fails here, because % is not
// in the set, so fe80::1%eth0%other refuses.
//

pub fn is_valid_zone(zone: []const u8) bool {
    if (zone.len == 0) {
        assert(zone.len == 0);
        return false;
    }
    var checked: u32 = 0;
    var valid = true;
    while (checked < zone.len) {
        const byte = zone[checked];
        if (!is_zone_byte(byte)) {
            valid = false;
        }
        checked += 1;
    }
    assert(checked == zone.len);
    assert(checked > 0);
    return valid;
}

//
// Returns whether one byte may appear in a zone identifier, under the
// set is_valid_zone describes.
//

pub fn is_zone_byte(byte: u8) bool {
    assert(byte <= 255);
    if (byte >= 'a' and byte <= 'z') {
        return true;
    }
    if (byte >= 'A' and byte <= 'Z') {
        return true;
    }
    if (byte >= '0' and byte <= '9') {
        return true;
    }
    if (byte == '.') {
        return true;
    }
    if (byte == '-') {
        return true;
    }
    if (byte == ':') {
        assert(byte == ':');
        return true;
    }
    assert(byte != '.');
    return false;
}

//
// Parses one side of an IPv6 address, the text before or after a ::
// or the whole text where there is no ::, into its groups, or returns
// null. Each group is one to four hex digits. Where ipv4_tail_allowed
// holds, the last group may instead be dotted decimal IPv4 text
// filling two groups, as in ::ffff:127.0.0.1; a dotted part anywhere
// else refuses. An empty side gives zero groups, for the sides of a
// :: at either end, and an empty group inside a side refuses, which
// covers a leading or trailing single colon.
//

pub fn parse_ipv6_side(text: []const u8, ipv4_tail_allowed: bool) ?GroupList {
    var result = GroupList{
        .groups = [_]u32{0} ** 8,
        .count = 0,
    };
    if (text.len == 0) {
        assert(result.count == 0);
        return result;
    }
    var start: u32 = 0;
    var finished = false;
    while (!finished) {
        assert(start <= text.len);
        assert(result.count <= 8);
        var end = start;
        while (end < text.len) {
            if (text[end] == ':') {
                break;
            }
            end += 1;
        }
        const token = text[start..end];
        const is_last = end == text.len;
        if (token.len == 0) {
            return null;
        }
        const has_dot = std.mem.indexOfScalar(u8, token, '.') != null;
        if (has_dot) {
            if (!ipv4_tail_allowed) {
                return null;
            }
            if (!is_last) {
                return null;
            }
            const maybe_bytes = parse_ipv4_bytes(token);
            if (maybe_bytes == null) {
                return null;
            }
            const four_bytes = maybe_bytes.?;
            if (result.count + 2 > 8) {
                return null;
            }
            const high_group = (@as(u32, four_bytes[0]) * 256) + four_bytes[1];
            const low_group = (@as(u32, four_bytes[2]) * 256) + four_bytes[3];
            result.groups[result.count] = high_group;
            result.count += 1;
            result.groups[result.count] = low_group;
            result.count += 1;
            assert(high_group <= 0xffff);
            assert(low_group <= 0xffff);
        } else {
            const maybe_group = parse_hex_group(token);
            if (maybe_group == null) {
                return null;
            }
            if (result.count >= 8) {
                return null;
            }
            result.groups[result.count] = maybe_group.?;
            result.count += 1;
            assert(result.groups[result.count - 1] <= 0xffff);
        }
        if (is_last) {
            finished = true;
        } else {
            start = end + 1;
        }
    }
    assert(result.count <= 8);
    assert(result.count > 0);
    return result;
}

//
// Parses one IPv6 group of one to four hex digits, in either case,
// into its value, or returns null where the group is empty, longer
// than four digits, or holds a character other than a hex digit.
//

pub fn parse_hex_group(token: []const u8) ?u32 {
    if (token.len == 0) {
        assert(token.len == 0);
        return null;
    }
    if (token.len > 4) {
        return null;
    }
    var value: u32 = 0;
    var index: u32 = 0;
    while (index < token.len) {
        const maybe_digit = hex_digit_value(token[index]);
        if (maybe_digit == null) {
            return null;
        }
        value = (value * 16) + maybe_digit.?;
        index += 1;
    }
    assert(index == token.len);
    assert(value <= 0xffff);
    return value;
}

//
// Returns the value of one hex digit byte, from 0 to 15, or null
// where the byte is not a hex digit in either case.
//

pub fn hex_digit_value(byte: u8) ?u32 {
    assert(byte <= 255);
    if (byte >= '0' and byte <= '9') {
        const value: u32 = byte - '0';
        assert(value <= 9);
        return value;
    }
    if (byte >= 'a' and byte <= 'f') {
        const value: u32 = 10 + (byte - 'a');
        assert(value >= 10);
        assert(value <= 15);
        return value;
    }
    if (byte >= 'A' and byte <= 'F') {
        const value: u32 = 10 + (byte - 'A');
        assert(value >= 10);
        assert(value <= 15);
        return value;
    }
    assert(byte != '0');
    return null;
}

//
// Writes the canonical text of an address into buffer and returns the
// written slice, as node prints a socket address, a remoteAddress and
// a BlockList rule. IPv4 text is dotted decimal. IPv6 text is
// lowercase hex groups with the longest run of two or more zero
// groups written as ::, the first such run where runs tie, and a
// single zero group left as 0. Two families of IPv6 address print
// their last four bytes in dotted decimal, matching the text node
// gives for a mapped remoteAddress on a dual stack socket: the
// IPv4-mapped form prints as ::ffff:127.0.0.1, and the form with the
// first six groups zero and a nonzero seventh group prints as
// ::127.0.0.1. The all zero address prints as :: and the loopback
// address as ::1, never in dotted form. The longest text is 39 bytes,
// so a buffer of 39 bytes or more always holds the result; a shorter
// buffer asserts where the text does not fit.
//

pub fn format_address(address: Address, buffer: []u8) []const u8 {
    assert(buffer.len > 0);
    var storage: [64]u8 = [_]u8{0} ** 64;
    var writer = TextWriter{
        .buffer = &storage,
        .length = 0,
    };
    if (address.family == .ipv4) {
        write_ipv4_bytes(&writer, address.bytes[0..4]);
    } else {
        write_ipv6_bytes(&writer, address.bytes);
    }
    assert(writer.length > 0);
    assert(writer.length <= 39);
    const written = copy_text_to_buffer(storage[0..writer.length], buffer);
    assert(written.len == writer.length);
    return written;
}

//
// Writes four bytes as dotted decimal text to the writer, for an IPv4
// address and for the dotted tail of the IPv6 forms that print one.
//

pub fn write_ipv4_bytes(writer: *TextWriter, four_bytes: []const u8) void {
    assert(four_bytes.len == 4);
    assert(writer.length <= writer.buffer.len);
    var index: u32 = 0;
    while (index < 4) {
        if (index > 0) {
            writer.append_byte('.');
        }
        writer.append_decimal(four_bytes[index]);
        index += 1;
    }
    assert(index == 4);
    assert(writer.length <= writer.buffer.len);
}

//
// Writes sixteen bytes as canonical IPv6 text to the writer, under
// the rules format_address describes, including the dotted tail forms
// and the :: and ::1 cases.
//

pub fn write_ipv6_bytes(writer: *TextWriter, bytes: [16]u8) void {
    assert(writer.length <= writer.buffer.len);
    var groups: [8]u32 = [_]u32{0} ** 8;
    var group_index: u32 = 0;
    while (group_index < 8) {
        groups[group_index] = group_at(bytes, group_index);
        group_index += 1;
    }
    assert(group_index == 8);
    const head_is_zero = groups[0] == 0 and groups[1] == 0 and
        groups[2] == 0 and groups[3] == 0 and groups[4] == 0;
    if (head_is_zero) {
        if (groups[5] == 0xffff) {
            writer.append_text("::ffff:");
            write_ipv4_bytes(writer, bytes[12..16]);
            assert(writer.length <= writer.buffer.len);
            return;
        }
        if (groups[5] == 0) {
            if (groups[6] == 0) {
                writer.append_text("::");
                if (groups[7] != 0) {
                    writer.append_hex_group(groups[7]);
                }
                assert(writer.length <= writer.buffer.len);
                return;
            }
            writer.append_text("::");
            write_ipv4_bytes(writer, bytes[12..16]);
            assert(writer.length <= writer.buffer.len);
            return;
        }
    }
    const run = longest_zero_run(groups);
    assert(run.start <= 7);
    assert(run.length <= 8);
    var index: u32 = 0;
    var needs_separator = false;
    while (index < 8) {
        if (run.length >= 2 and index == run.start) {
            writer.append_text("::");
            index += run.length;
            needs_separator = false;
            continue;
        }
        if (needs_separator) {
            writer.append_byte(':');
        }
        writer.append_hex_group(groups[index]);
        needs_separator = true;
        index += 1;
    }
    assert(index >= 8);
    assert(writer.length <= writer.buffer.len);
}

//
// Returns the group at one place in sixteen address bytes, from 0 to
// 0xffff, where place 0 is the most significant group.
//

pub fn group_at(bytes: [16]u8, place: u32) u32 {
    assert(place < 8);
    const high: u32 = bytes[place * 2];
    const low: u32 = bytes[place * 2 + 1];
    const group = (high * 256) + low;
    assert(group <= 0xffff);
    assert(place * 2 + 1 < 16);
    return group;
}

//
// Returns the longest run of zero groups in eight IPv6 groups, the
// first where runs tie, so the formatter compresses the run node
// compresses. A run of one is returned as length one and the
// formatter leaves it written out.
//

pub fn longest_zero_run(groups: [8]u32) ZeroRun {
    var best = ZeroRun{
        .start = 0,
        .length = 0,
    };
    var index: u32 = 0;
    while (index < 8) {
        assert(groups[index] <= 0xffff);
        if (groups[index] == 0) {
            var run_length: u32 = 0;
            while (index + run_length < 8) {
                if (groups[index + run_length] != 0) {
                    break;
                }
                run_length += 1;
            }
            assert(run_length >= 1);
            assert(index + run_length <= 8);
            if (run_length > best.length) {
                best = ZeroRun{
                    .start = index,
                    .length = run_length,
                };
            }
            index += run_length;
        } else {
            index += 1;
        }
    }
    assert(best.length <= 8);
    assert(best.start <= 7 or best.length == 0);
    return best;
}

//
// Copies text into the caller's buffer and returns the written slice,
// asserting the buffer holds the whole text, so a caller that gives
// too small a buffer faults here rather than receiving cut text.
//

pub fn copy_text_to_buffer(text: []const u8, buffer: []u8) []const u8 {
    assert(text.len > 0);
    assert(text.len <= buffer.len);
    const count = @min(text.len, buffer.len);
    @memcpy(buffer[0..count], text[0..count]);
    const written = buffer[0..count];
    assert(written.len == count);
    assert(std.mem.eql(u8, written, text[0..count]));
    return written;
}

//
// Returns whether an address is the IPv4-mapped IPv6 form of an IPv4
// address: family IPv6, the first ten bytes zero and the next two
// bytes 0xff. The compatible form with those two bytes zero, such as
// ::127.0.0.1, is not mapped and does not count as the IPv4 address
// anywhere below.
//

pub fn is_ipv4_mapped(address: Address) bool {
    assert(address.family == .ipv4 or address.family == .ipv6);
    if (address.family != .ipv6) {
        return false;
    }
    const mapped = has_mapped_bytes(address.bytes);
    assert(!mapped or address.bytes[10] == 0xff);
    assert(!mapped or address.bytes[11] == 0xff);
    return mapped;
}

//
// Returns whether sixteen bytes hold the IPv4-mapped form, for rule
// ends, which are stored as bytes with the family beside them.
//

pub fn has_mapped_bytes(bytes: [16]u8) bool {
    var index: u32 = 0;
    var head_is_zero = true;
    while (index < 10) {
        if (bytes[index] != 0) {
            head_is_zero = false;
        }
        index += 1;
    }
    assert(index == 10);
    const mapped = head_is_zero and bytes[10] == 0xff and bytes[11] == 0xff;
    assert(!mapped or head_is_zero);
    assert(!mapped or bytes[10] == 0xff);
    return mapped;
}

//
// Returns the sixteen bytes an address compares by: its own bytes for
// IPv6, and the IPv4-mapped form for IPv4, so an IPv4 address and its
// mapped form hold the same bytes and every comparison below treats
// them as one address, as a BlockList check does.
//

pub fn normalized_bytes(address: Address) [16]u8 {
    assert(address.family == .ipv4 or address.family == .ipv6);
    if (address.family == .ipv6) {
        assert(address.bytes.len == 16);
        return address.bytes;
    }
    var bytes: [16]u8 = [_]u8{0} ** 16;
    bytes[10] = 0xff;
    bytes[11] = 0xff;
    var index: u32 = 0;
    while (index < 4) {
        bytes[12 + index] = address.bytes[index];
        index += 1;
    }
    assert(index == 4);
    assert(has_mapped_bytes(bytes));
    return bytes;
}

//
// Returns whether two addresses are the same address, with an IPv4
// address equal to its IPv4-mapped IPv6 form, as a BlockList address
// rule matches across families. The compatible form ::127.0.0.1 is
// not equal to 127.0.0.1.
//

pub fn address_equal(first: Address, second: Address) bool {
    const first_bytes = normalized_bytes(first);
    const second_bytes = normalized_bytes(second);
    const equal = std.mem.eql(u8, &first_bytes, &second_bytes);
    assert(!equal or compare_address(first, second) == 0);
    assert(equal or compare_address(first, second) != 0);
    return equal;
}

//
// Compares two addresses by number and returns -1 where the first is
// below the second, 0 where they are the same address and 1 where
// the first is above the second. Within a family this is the numeric
// order of the bytes. Across families the IPv4 address compares by
// its mapped form, so 127.0.0.1 equals ::ffff:127.0.0.1, sits above
// ::1 and ::127.0.0.1, and sits below 1::.
//

pub fn compare_address(first: Address, second: Address) i32 {
    const first_bytes = normalized_bytes(first);
    const second_bytes = normalized_bytes(second);
    const compared = compare_bytes(first_bytes, second_bytes);
    assert(compared == -1 or compared == 0 or compared == 1);
    assert(compared != 0 or std.mem.eql(u8, &first_bytes, &second_bytes));
    return compared;
}

//
// Compares sixteen bytes against sixteen bytes in byte order and
// returns -1, 0 or 1, for the address comparisons above.
//

pub fn compare_bytes(first: [16]u8, second: [16]u8) i32 {
    assert(first.len == 16);
    assert(second.len == 16);
    var index: u32 = 0;
    while (index < 16) {
        if (first[index] < second[index]) {
            assert(index < 16);
            return -1;
        }
        if (first[index] > second[index]) {
            assert(index < 16);
            return 1;
        }
        index += 1;
    }
    assert(index == 16);
    return 0;
}

//
// Returns the longest prefix length a family allows in bits: 32 for
// IPv4 and 128 for IPv6, the bound node checks a subnet prefix
// against.
//

pub fn prefix_limit(family: Family) u32 {
    assert(family == .ipv4 or family == .ipv6);
    if (family == .ipv4) {
        assert(@intFromEnum(family) == 4);
        return 32;
    }
    assert(@intFromEnum(family) == 6);
    return 128;
}

//
// Returns the mask bytes for a prefix length in a family: the first
// prefix bits set and the rest clear. An IPv4 mask holds its bits in
// bytes[0..4] with zeroes after them, in the same layout as an IPv4
// address, and an IPv6 mask uses all sixteen bytes. A prefix above
// the family limit is a fault in the caller, which node refuses when
// the rule is added, and asserts here.
//

pub fn prefix_mask(family: Family, prefix: u32) [16]u8 {
    assert(prefix <= prefix_limit(family));
    var mask: [16]u8 = [_]u8{0} ** 16;
    const bit_limit = prefix_limit(family);
    var bit: u32 = 0;
    while (bit < bit_limit) {
        if (bit < prefix) {
            const byte_index = @divFloor(bit, 8);
            const bit_in_byte = 7 - (bit % 8);
            const bit_value: u8 = @intCast(@as(u32, 1) << @intCast(bit_in_byte));
            mask[byte_index] |= bit_value;
        }
        bit += 1;
    }
    assert(bit == bit_limit);
    if (family == .ipv4) {
        assert(mask[4] == 0);
        assert(mask[15] == 0);
    }
    return mask;
}

//
// Returns whether an address falls in a subnet: the address and the
// network agree on the first prefix bits of the network family. Host
// bits in the network bytes do not narrow the subnet, so a network
// of 10.1.2.3 with prefix 8 covers the whole 10.0.0.0/8, as node
// matches it. Across families the comparison runs on mapped bytes,
// so an IPv4 address can fall in an IPv6 subnet whose prefix covers
// the mapped form, such as ::/0 or ::ffff:10.0.0.0/104, and a mapped
// IPv6 address can fall in an IPv4 subnet, while ::1 falls in no IPv4
// subnet, not even 0.0.0.0/0. A prefix above the network family
// limit asserts, as in prefix_mask.
//

pub fn address_in_subnet(address: Address, network: Address, prefix: u32) bool {
    assert(prefix <= prefix_limit(network.family));
    var effective_prefix = prefix;
    if (network.family == .ipv4) {
        effective_prefix = prefix + 96;
    }
    assert(effective_prefix <= 128);
    const mask = prefix_mask(.ipv6, effective_prefix);
    const address_bytes = normalized_bytes(address);
    const network_bytes = normalized_bytes(network);
    var index: u32 = 0;
    var inside = true;
    while (index < 16) {
        if ((address_bytes[index] & mask[index]) != (network_bytes[index] & mask[index])) {
            inside = false;
        }
        index += 1;
    }
    assert(index == 16);
    assert(!inside or effective_prefix <= 128);
    return inside;
}

//
// Returns whether an address falls from a range start to a range end
// with both ends included, in the numeric order compare_address
// gives, so an IPv4 address compares by its mapped form here. A
// BlockList range rule is narrower across families than this order
// alone, and rule_matches adds that guard; this function is the
// order check on its own, for a caller that has settled the families
// itself. A start above the end holds no address.
//

pub fn address_in_range(address: Address, start: Address, end: Address) bool {
    const against_start = compare_address(address, start);
    const against_end = compare_address(address, end);
    assert(against_start == -1 or against_start == 0 or against_start == 1);
    assert(against_end == -1 or against_end == 0 or against_end == 1);
    const inside = against_start >= 0 and against_end <= 0;
    assert(!inside or against_start >= 0);
    assert(!inside or against_end <= 0);
    return inside;
}

//
// Returns the address a rule's first bytes hold, in the rule family:
// the address, range start or subnet network as an Address value.
//

pub fn rule_first_address(rule: Rule) Address {
    assert(rule.family == .ipv4 or rule.family == .ipv6);
    const address = Address{
        .family = rule.family,
        .bytes = rule.first,
    };
    assert(address.family == rule.family);
    assert(address.bytes[0] == rule.first[0]);
    return address;
}

//
// Returns the address a rule's second bytes hold, in the rule family:
// the range end as an Address value.
//

pub fn rule_second_address(rule: Rule) Address {
    assert(rule.family == .ipv4 or rule.family == .ipv6);
    const address = Address{
        .family = rule.family,
        .bytes = rule.second,
    };
    assert(address.family == rule.family);
    assert(address.bytes[0] == rule.second[0]);
    return address;
}

//
// Returns whether one BlockList rule matches an address, with the
// cross family behaviour node gives each kind. An address rule
// matches the same address in either family through the mapped form.
// A subnet rule matches through the mapped form as address_in_subnet
// describes, so ::/0 matches an IPv4 address and 0.0.0.0/0 matches a
// mapped IPv6 address but not ::1. A range rule matches across
// families only through the mapped form on the IPv6 side: an IPv4
// address matches an IPv6 range only where both range ends are
// mapped, so 1.2.3.4 does not match the range :: to ffff:: even
// though its mapped form falls inside, and an IPv6 address matches
// an IPv4 range only where the address is mapped. The caller checks
// each rule in its list and the address is blocked where any rule
// matches, as BlockList.check does.
//

pub fn rule_matches(rule: Rule, address: Address) bool {
    assert(rule.family == .ipv4 or rule.family == .ipv6);
    assert(address.family == .ipv4 or address.family == .ipv6);
    if (rule.kind == .address) {
        const matched = address_equal(address, rule_first_address(rule));
        assert(!matched or address_equal(rule_first_address(rule), address));
        return matched;
    }
    if (rule.kind == .subnet) {
        const matched = address_in_subnet(address, rule_first_address(rule), rule.prefix);
        assert(rule.prefix <= prefix_limit(rule.family));
        return matched;
    }
    assert(rule.kind == .range);
    if (rule.family != address.family) {
        if (rule.family == .ipv6) {
            const ends_are_mapped = has_mapped_bytes(rule.first) and
                has_mapped_bytes(rule.second);
            if (!ends_are_mapped) {
                assert(address.family == .ipv4);
                return false;
            }
        } else {
            if (!is_ipv4_mapped(address)) {
                assert(rule.family == .ipv4);
                return false;
            }
        }
    }
    const matched = address_in_range(
        address,
        rule_first_address(rule),
        rule_second_address(rule),
    );
    assert(!matched or compare_address(address, rule_first_address(rule)) >= 0);
    assert(!matched or compare_address(address, rule_second_address(rule)) <= 0);
    return matched;
}

//
// Returns the family label a BlockList rule text carries: IPv4 or
// IPv6, with that capitalisation, as node prints it.
//

pub fn family_label(family: Family) []const u8 {
    assert(family == .ipv4 or family == .ipv6);
    if (family == .ipv4) {
        assert(@intFromEnum(family) == 4);
        return "IPv4";
    }
    assert(@intFromEnum(family) == 6);
    return "IPv6";
}

//
// Writes the text of one BlockList rule into buffer and returns the
// written slice, in the form the BlockList rules list holds: an
// address rule as Address: IPv4 127.0.0.1, a range rule as Range:
// IPv4 10.0.0.1-10.0.0.9 with no spaces around the hyphen, and a
// subnet rule as Subnet: IPv4 10.0.0.0/8, with IPv6 in the label and
// canonical IPv6 text for an IPv6 rule, so a mapped address rule
// reads Address: IPv6 ::ffff:127.0.0.1. Subnet network bytes print as
// stored, host bits included. The longest text is 91 bytes, a range
// of two full IPv6 addresses, so a buffer of 91 bytes or more always
// holds the result; a shorter buffer asserts where the text does not
// fit.
//

pub fn rule_text(rule: Rule, buffer: []u8) []const u8 {
    assert(buffer.len > 0);
    assert(rule.family == .ipv4 or rule.family == .ipv6);
    var storage: [128]u8 = [_]u8{0} ** 128;
    var writer = TextWriter{
        .buffer = &storage,
        .length = 0,
    };
    if (rule.kind == .address) {
        writer.append_text("Address: ");
    } else {
        if (rule.kind == .range) {
            writer.append_text("Range: ");
        } else {
            assert(rule.kind == .subnet);
            writer.append_text("Subnet: ");
        }
    }
    writer.append_text(family_label(rule.family));
    writer.append_byte(' ');
    write_rule_address(&writer, rule.family, rule.first);
    if (rule.kind == .range) {
        writer.append_byte('-');
        write_rule_address(&writer, rule.family, rule.second);
    }
    if (rule.kind == .subnet) {
        writer.append_byte('/');
        writer.append_decimal(rule.prefix);
    }
    assert(writer.length > 0);
    assert(writer.length <= 91);
    const written = copy_text_to_buffer(storage[0..writer.length], buffer);
    assert(written.len == writer.length);
    return written;
}

//
// Writes rule address bytes as canonical text to the writer, reading
// four bytes for an IPv4 rule and sixteen for an IPv6 rule, so a rule
// text and a socket address text agree.
//

pub fn write_rule_address(writer: *TextWriter, family: Family, bytes: [16]u8) void {
    assert(writer.length <= writer.buffer.len);
    assert(family == .ipv4 or family == .ipv6);
    if (family == .ipv4) {
        write_ipv4_bytes(writer, bytes[0..4]);
    } else {
        write_ipv6_bytes(writer, bytes);
    }
    assert(writer.length <= writer.buffer.len);
}

//
// Parses CIDR text such as 10.0.0.0/8 or 2001:db8::/32 into a subnet
// rule, or returns null where node refuses the text in addCIDR. The
// address part follows parse_address, zone included and dropped, and
// keeps its host bits. The prefix part is a decimal integer in the
// form node accepts: digits only, no sign, no leading zero unless
// the prefix is a single 0, and at most 32 for IPv4 or 128 for IPv6,
// so 10.0.0.0/08, 10.0.0.0/+8, 10.0.0.0/-1, 10.0.0.0/33 and a missing
// prefix all return null. The second bytes of the rule are zero, as
// they are for a subnet rule the caller builds itself. The caller
// separates the refusal reasons from the text itself where it needs
// node's separate error codes, since this function returns only the
// rule or null.
//

pub fn parse_cidr(text: []const u8) ?Rule {
    const slash_index = std.mem.lastIndexOfScalar(u8, text, '/');
    if (slash_index == null) {
        assert(std.mem.indexOfScalar(u8, text, '/') == null);
        return null;
    }
    const found = slash_index.?;
    const address_text = text[0..found];
    const prefix_text = text[found + 1 ..];
    const maybe_prefix = parse_cidr_prefix(prefix_text);
    if (maybe_prefix == null) {
        return null;
    }
    const maybe_address = parse_address(address_text);
    if (maybe_address == null) {
        return null;
    }
    const address = maybe_address.?;
    const prefix = maybe_prefix.?;
    assert(address.family == .ipv4 or address.family == .ipv6);
    if (prefix > prefix_limit(address.family)) {
        return null;
    }
    assert(prefix <= prefix_limit(address.family));
    const rule = Rule{
        .kind = .subnet,
        .family = address.family,
        .first = address.bytes,
        .second = [_]u8{0} ** 16,
        .prefix = prefix,
    };
    assert(rule.kind == .subnet);
    assert(rule.prefix == prefix);
    return rule;
}

//
// Parses the prefix part of CIDR text into its value, or returns
// null where the part is empty, holds a character other than a
// digit, or has a leading zero on a longer part, matching the
// integer form node accepts there. The family bound is checked by
// parse_cidr, which knows the address family; a value above 128
// returns here and refuses there for either family.
//

pub fn parse_cidr_prefix(prefix_text: []const u8) ?u32 {
    if (prefix_text.len == 0) {
        assert(prefix_text.len == 0);
        return null;
    }
    if (prefix_text.len > 1) {
        if (prefix_text[0] == '0') {
            return null;
        }
    }
    var value: u32 = 0;
    var index: u32 = 0;
    while (index < prefix_text.len) {
        const byte = prefix_text[index];
        if (byte < '0' or byte > '9') {
            return null;
        }
        value = (value * 10) + (byte - '0');
        if (value > 100000) {
            return null;
        }
        index += 1;
    }
    assert(index == prefix_text.len);
    assert(value <= 100000);
    return value;
}

//
// The unit tests for this file, imported here so they run with the
// runtime tests and with a standalone test of this file.
//

test {
    _ = @import("node-net-core.test.zig");
}
