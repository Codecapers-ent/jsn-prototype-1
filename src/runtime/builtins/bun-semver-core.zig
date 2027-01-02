//
// Parses versions and ranges and compares them, for Bun.semver: a port of Bun 1.4.5's
// src/semver/Version.rs, SemverRange.rs and SemverQuery.rs. Tags are slices of the text parsed.
//

const std = @import("std");

const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;
const Order = std.math.Order;

//
// The largest number of a version.
//
pub const number_max = std.math.maxInt(u64);

//
// The bytes around a version that are trimmed.
//
pub const whitespace = " \t\n\r\x0b\x0c";

//
// The prerelease and the build of a version.
//
pub const Tag = struct {
    pre: []const u8 = "",
    build: []const u8 = "",
};

//
// `-0`, the lowest prerelease.
//
pub const zero_pre: Tag = .{ .pre = "0" };

//
// A version.
//
pub const Version = struct {
    major: u64 = 0,
    minor: u64 = 0,
    patch: u64 = 0,
    tag: Tag = .{},
};

//
// The first part of a version that is a wildcard or missing.
//
pub const Wildcard = enum {
    none,
    major,
    minor,
    patch,
};

//
// What parsing a version found: its numbers, absent ones null, and where it stopped.
//
pub const Parsed = struct {
    wildcard: Wildcard = .none,
    valid: bool = true,
    overflow: bool = false,
    numbers: [3]?u64 = .{ null, null, null },
    tag: Tag = .{},
    length: usize = 0,

    //
    // The version with `missing` for the absent numbers.
    //
    pub fn version(self: *const Parsed, missing: u64) Version {
        return .{
            .major = self.numbers[0] orelse missing,
            .minor = self.numbers[1] orelse missing,
            .patch = self.numbers[2] orelse missing,
            .tag = self.tag,
        };
    }
};

//
// A comparison with a version.
//
pub const Comparator = struct {
    op: Op = .unset,
    version: Version = .{},
};

//
// The operators of a comparison.
//
pub const Op = enum {
    unset,
    eql,
    lt,
    lte,
    gt,
    gte,
};

//
// One or two comparisons that must both hold.
//
pub const Range = struct {
    left: Comparator = .{},
    right: Comparator = .{},
};

//
// The operators before a version in a range.
//
pub const Token = enum {
    none,
    gt,
    gte,
    lt,
    lte,
    version,
    tilda,
    caret,
};

//
// A range of a group, and whether it begins an alternative.
//
pub const Entry = struct {
    range: Range,
    is_or: bool,
};

//
// The alternatives of a range expression, in order.
//
pub const Group = struct {
    entries: ArrayList(Entry) = .empty,

    //
    // Frees the entries.
    //
    pub fn deinit(self: *Group, allocator: Allocator) void {
        self.entries.deinit(allocator);
    }

    //
    // and_range and or_range: adds a range to the last alternative or as a new one. The first
    // range, and one after only empty ranges, takes the place of the empty one.
    //
    pub fn add(self: *Group, allocator: Allocator, range: Range, is_or: bool) Allocator.Error!void {
        const items = self.entries.items;
        if (items.len > 0) {
            const last = &items[items.len - 1];
            const is_alternative_empty = last.is_or and last.range.left.op == .unset and
                last.range.right.op == .unset;
            if (is_alternative_empty and (!is_or or items.len == 1)) {
                last.range = range;
                return;
            }
        }
        const entry: Entry = .{ .range = range, .is_or = is_or or items.len == 0 };
        try self.entries.append(allocator, entry);
    }
};

//
// What comparing two texts as versions gives: their order, or the one that is no version.
//
pub const Compared = union(enum) {
    order: Order,
    invalid: []const u8,
};

//
// Bun.semver.order: compares two versions, or gives the one that is invalid.
//
pub fn order(left: []const u8, right: []const u8) Compared {
    if (!is_ascii(left) or !is_ascii(right)) {
        return .{ .order = .eq };
    }
    const left_parsed = parse_version(left);
    const right_parsed = parse_version(right);
    if (!left_parsed.valid) {
        return .{ .invalid = left };
    }
    if (!right_parsed.valid) {
        return .{ .invalid = right };
    }
    const left_version = left_parsed.version(number_max);
    return .{ .order = compare(left_version, right_parsed.version(number_max)) };
}

//
// Bun.semver.satisfies: whether a version is in a range.
//
pub fn satisfies(
    allocator: Allocator,
    version_text: []const u8,
    range_text: []const u8,
) Allocator.Error!bool {
    if (!is_ascii(version_text) or !is_ascii(range_text)) {
        return false;
    }
    const trimmed = std.mem.trim(u8, version_text, whitespace);
    const parsed = parse_version(trimmed);
    if (!parsed.valid or parsed.wildcard != .none or parsed.length != trimmed.len) {
        return false;
    }
    const version = parsed.version(0);
    var group = try parse_range(allocator, range_text);
    defer group.deinit(allocator);
    return group_satisfies(&group, version);
}

//
// Group::satisfies: whether a version is in one of the alternatives. A prerelease must also have
// the numbers of a prerelease the alternative names.
//
pub fn group_satisfies(group: *const Group, version: Version) bool {
    const entries = group.entries.items;
    if (entries.len == 0) {
        return version.tag.pre.len == 0;
    }
    const only = entries[0].range;
    if (entries.len == 1 and only.left.op == .eql and only.right.op == .unset) {
        return are_numbers_equal(version, only.left.version) and
            std.mem.eql(u8, version.tag.pre, only.left.version.tag.pre);
    }
    const has_pre = version.tag.pre.len > 0;
    var index: usize = 0;
    while (index < entries.len) {
        var holds = true;
        var is_pre_matched = !has_pre;
        var position = index;
        while (position < entries.len) : (position += 1) {
            if (position > index and entries[position].is_or) {
                break;
            }
            const range = entries[position].range;
            if (!holds or range.left.op == .unset) {
                continue;
            }
            is_pre_matched = is_pre_matched or names_prerelease(range.left, version) or
                (range.right.op != .unset and names_prerelease(range.right, version));
            holds = comparator_satisfies(range.left, version) and
                (range.right.op == .unset or comparator_satisfies(range.right, version));
        }
        if (holds and is_pre_matched) {
            return true;
        }
        index = position;
    }
    return false;
}

//
// Returns whether a comparison names a prerelease of the numbers of `version`.
//
pub fn names_prerelease(comparator: Comparator, version: Version) bool {
    return comparator.version.tag.pre.len > 0 and are_numbers_equal(comparator.version, version);
}

//
// Returns whether two versions have the same numbers.
//
pub fn are_numbers_equal(left: Version, right: Version) bool {
    return left.major == right.major and left.minor == right.minor and left.patch == right.patch;
}

//
// Comparator::satisfies. `>=0.0.0` matches every version, as in node-semver.
//
pub fn comparator_satisfies(comparator: Comparator, version: Version) bool {
    const op = comparator.op;
    return switch (compare(version, comparator.version)) {
        .eq => op == .lte or op == .gte or op == .eql,
        .gt => op == .gt or op == .gte,
        .lt => {
            if (op == .gte) {
                return are_numbers_equal(comparator.version, .{}) and
                    comparator.version.tag.pre.len == 0;
            }
            return op == .lt or op == .lte;
        },
    };
}

//
// order_without_build: compares two versions, their builds aside.
//
pub fn compare(left: Version, right: Version) Order {
    const pairs = [_][2]u64{
        .{ left.major, right.major },
        .{ left.minor, right.minor },
        .{ left.patch, right.patch },
    };
    for (pairs) |pair| {
        if (pair[0] != pair[1]) {
            return std.math.order(pair[0], pair[1]);
        }
    }
    if (left.tag.pre.len == 0 or right.tag.pre.len == 0) {
        return std.math.order(right.tag.pre.len, left.tag.pre.len);
    }
    return compare_prereleases(left.tag.pre, right.tag.pre);
}

//
// Tag::order_pre: compares two prereleases part by part, numbers below words.
//
pub fn compare_prereleases(left: []const u8, right: []const u8) Order {
    var left_parts = std.mem.splitScalar(u8, left, '.');
    var right_parts = std.mem.splitScalar(u8, right, '.');
    while (left_parts.next()) |left_part| {
        const right_part = right_parts.next() orelse {
            return .gt;
        };
        const left_number = parse_number(left_part);
        const right_number = parse_number(right_part);
        var found: Order = .eq;
        if (left_number != null and right_number != null) {
            found = std.math.order(left_number.?, right_number.?);
        } else if (left_number != null) {
            found = .lt;
        } else if (right_number != null) {
            found = .gt;
        } else {
            found = std.mem.order(u8, left_part, right_part);
        }
        if (found != .eq) {
            return found;
        }
    }
    if (right_parts.next() != null) {
        return .lt;
    }
    return .eq;
}

//
// Reads a decimal number, or gives null when the text is none or the number is too large.
//
pub fn parse_number(text: []const u8) ?u64 {
    if (text.len == 0) {
        return null;
    }
    var value: u64 = 0;
    for (text) |byte| {
        if (!std.ascii.isDigit(byte)) {
            return null;
        }
        value = std.math.mul(u64, value, 10) catch {
            return null;
        };
        value = std.math.add(u64, value, byte - '0') catch {
            return null;
        };
    }
    return value;
}

//
// Returns whether a text is all ASCII.
//
pub fn is_ascii(text: []const u8) bool {
    for (text) |byte| {
        if (byte >= 0x80) {
            return false;
        }
    }
    return true;
}

//
// Version::parse: reads the version at the start of a text.
//
pub fn parse_version(input: []const u8) Parsed {
    var result: Parsed = .{};
    if (input.len == 0) {
        result.valid = false;
        return result;
    }
    var i = std.mem.indexOfNone(u8, input, whitespace ++ "v=") orelse {
        return .{ .valid = false, .wildcard = .major, .length = input.len };
    };
    var part: usize = 0;
    while (i < input.len) {
        const byte = input[i];
        switch (byte) {
            ' ' => {
                break;
            },
            '|', '^', '#', '&', '%', '!' => {
                i -|= 1;
                break;
            },
            '0'...'9' => {
                const start = i;
                while (i < input.len and std.ascii.isDigit(input[i])) {
                    i += 1;
                }
                if (part < 3) {
                    const number = parse_number(input[start..i]);
                    if (number == null) {
                        result.valid = false;
                        if (result.wildcard == .none) {
                            result.overflow = true;
                            break;
                        }
                    }
                    result.numbers[part] = number;
                    part += 1;
                }
                if (i < input.len and input[i] == '.' and part != 3) {
                    i += 1;
                }
            },
            '.' => {
                result.valid = false;
                break;
            },
            '-', '+' => {
                var fewest_parts: usize = 2;
                if (byte == '+') {
                    fewest_parts = 1;
                }
                if (part < fewest_parts and result.wildcard == .none) {
                    result.valid = false;
                    break;
                }
                i += parse_tag(input[i..], false, &result.tag);
                break;
            },
            'x', '*', 'X' => {
                if (i > 0 and std.ascii.isDigit(input[i - 1])) {
                    result.valid = false;
                }
                while (i < input.len and is_wildcard_byte(input[i])) {
                    i += 1;
                }
                if (i < input.len and input[i] == '.') {
                    i += 1;
                }
                if (result.wildcard == .none and part < 3) {
                    result.wildcard = wildcard_at(part);
                    part += 1;
                }
            },
            else => {
                if (result.wildcard == .none and part >= 2 and std.ascii.isAlphabetic(byte)) {
                    i += parse_tag(input[i..], true, &result.tag);
                    break;
                }
                result.valid = false;
                break;
            },
        }
    }
    if (result.wildcard == .none and part < 3) {
        result.valid = result.valid and part > 0;
        result.wildcard = wildcard_at(part);
    }
    result.length = i;
    return result;
}

//
// Returns whether a byte is a wildcard.
//
pub fn is_wildcard_byte(byte: u8) bool {
    return byte == 'x' or byte == 'X' or byte == '*';
}

//
// The wildcard that stands at a part of a version.
//
pub fn wildcard_at(part: usize) Wildcard {
    return switch (part) {
        0 => .major,
        1 => .minor,
        else => .patch,
    };
}

//
// Tag::parse: reads a prerelease and a build, and returns how many bytes they take. A prerelease
// may begin without its hyphen when `is_bare` is set.
//
pub fn parse_tag(input: []const u8, is_bare: bool, tag: *Tag) usize {
    const State = enum { none, pre, build };
    var state: State = .none;
    var start: usize = 0;
    var i: usize = 0;
    while (i < input.len) : (i += 1) {
        switch (input[i]) {
            '+' => {
                if (state == .pre or (state == .none and is_bare)) {
                    tag.pre = input[start..i];
                }
                if (state != .build) {
                    state = .build;
                    start = i + 1;
                }
            },
            '-' => {
                if (state == .none) {
                    state = .pre;
                    start = i + 1;
                }
            },
            'a'...'z', 'A'...'Z', '0'...'9', '.' => {},
            else => {
                break;
            },
        }
    }
    if (state == .none and is_bare) {
        state = .pre;
        start = 0;
    }
    switch (state) {
        .none => {},
        .pre => {
            tag.pre = input[start..i];
        },
        .build => {
            tag.build = input[start..i];
        },
    }
    return i;
}

//
// `<0.0.0-0`, which no version satisfies.
//
pub const null_set: Comparator = .{ .op = .lt, .version = .{ .tag = zero_pre } };

//
// Below the next major version, or up to the largest one when there is none.
//
pub fn below_next_major(major: u64) Comparator {
    if (major == number_max) {
        const largest: Version = .{ .major = major, .minor = number_max, .patch = number_max };
        return .{ .op = .lte, .version = largest };
    }
    return .{ .op = .lt, .version = .{ .major = major + 1, .tag = zero_pre } };
}

//
// Below the next minor version.
//
pub fn below_next_minor(major: u64, minor: u64) Comparator {
    if (minor == number_max) {
        const largest: Version = .{ .major = major, .minor = minor, .patch = number_max };
        return .{ .op = .lte, .version = largest };
    }
    return .{ .op = .lt, .version = .{ .major = major, .minor = minor + 1, .tag = zero_pre } };
}

//
// Below the next patch version of 0.0.
//
pub fn below_next_patch(patch: u64) Comparator {
    if (patch == number_max) {
        return .{ .op = .lte, .version = .{ .patch = patch } };
    }
    return .{ .op = .lt, .version = .{ .patch = patch + 1, .tag = zero_pre } };
}

//
// From the next major version on.
//
pub fn from_next_major(major: u64) Comparator {
    if (major == number_max) {
        return null_set;
    }
    return .{ .op = .gte, .version = .{ .major = major + 1 } };
}

//
// From the next minor version on.
//
pub fn from_next_minor(major: u64, minor: u64) Comparator {
    if (minor == number_max) {
        return from_next_major(major);
    }
    return .{ .op = .gte, .version = .{ .major = major, .minor = minor + 1 } };
}

//
// Range::init_wildcard: the range of a version with a wildcard.
//
pub fn wildcard_range(version: Version, wildcard: Wildcard) Range {
    const major = version.major;
    const minor = version.minor;
    return switch (wildcard) {
        .none => .{ .left = .{ .op = .eql, .version = version } },
        .major => .{ .left = .{ .op = .gte } },
        .minor => .{
            .left = below_next_major(major),
            .right = .{ .op = .gte, .version = .{ .major = major } },
        },
        .patch => .{
            .left = below_next_minor(major, minor),
            .right = .{ .op = .gte, .version = .{ .major = major, .minor = minor } },
        },
    };
}

//
// Token::to_range: the range of a version after an operator.
//
pub fn range_of(token: Token, parsed: *const Parsed) Range {
    const version = parsed.version(0);
    const wildcard = parsed.wildcard;
    if (token == .version) {
        return wildcard_range(version, wildcard);
    }
    const major = version.major;
    const minor = version.minor;
    if (token == .caret or token == .tilda) {
        if (parsed.numbers[0] == null) {
            if (parsed.valid) {
                return wildcard_range(version, .major);
            }
            return .{};
        }
        var lowest: Version = .{ .major = major };
        const has_minor = parsed.numbers[1] != null;
        const has_patch = has_minor and parsed.numbers[2] != null;
        if (has_minor) {
            lowest.minor = minor;
        }
        if (has_patch) {
            lowest.patch = version.patch;
            lowest.tag = version.tag;
        }
        var highest = below_next_major(major);
        if (has_minor and (token == .tilda or major == 0)) {
            highest = below_next_minor(major, minor);
            if (token == .caret and has_patch and minor == 0) {
                highest = below_next_patch(version.patch);
            }
        }
        return .{ .left = .{ .op = .gte, .version = lowest }, .right = highest };
    }
    const op: Op = switch (token) {
        .gt => .gt,
        .gte => .gte,
        .lt => .lt,
        else => .lte,
    };
    if (wildcard == .none) {
        return .{ .left = .{ .op = op, .version = version } };
    }
    if (wildcard == .major) {
        if (parsed.valid and (op == .gt or op == .lt)) {
            return .{ .left = null_set };
        }
        return wildcard_range(version, .major);
    }
    var first: Version = .{ .major = major, .minor = minor };
    if (op == .lt) {
        first.tag = zero_pre;
    }
    if (op == .gte or op == .lt) {
        return .{ .left = .{ .op = op, .version = first } };
    }
    if (op == .gt) {
        if (wildcard == .minor) {
            return .{ .left = from_next_major(major) };
        }
        return .{ .left = from_next_minor(major, minor) };
    }
    if (wildcard == .minor) {
        return .{ .left = below_next_major(major) };
    }
    return .{ .left = below_next_minor(major, minor) };
}

//
// Returns the position after the spaces at `start`.
//
pub fn skip_spaces(input: []const u8, start: usize) usize {
    return std.mem.indexOfNonePos(u8, input, start, " ") orelse input.len;
}

//
// Returns where the second version of `1 - 2` begins when a hyphen and a version follow `start`,
// or null.
//
pub fn hyphenated_version(input: []const u8, start: usize) ?usize {
    if (start >= input.len or (input[start] != ' ' and input[start] != '-')) {
        return null;
    }
    var i = std.mem.indexOfNonePos(u8, input, start, whitespace) orelse {
        return null;
    };
    if (input[i] != '-') {
        return null;
    }
    i = std.mem.indexOfNonePos(u8, input, i + 1, whitespace) orelse {
        return null;
    };
    if (input[i] == 'v' or input[i] == '=') {
        i += 1;
    }
    i = std.mem.indexOfNonePos(u8, input, i, whitespace) orelse {
        return null;
    };
    if (!std.ascii.isDigit(input[i]) and !is_wildcard_byte(input[i])) {
        return null;
    }
    return i;
}

//
// The range `first - second`.
//
pub fn hyphen_range(first: Version, second: *const Parsed) Range {
    const version = second.version(0);
    const highest: Comparator = switch (second.wildcard) {
        .major => .{},
        .minor => below_next_major(version.major),
        .patch => below_next_minor(version.major, version.minor),
        .none => .{ .op = .lte, .version = version },
    };
    return .{ .left = .{ .op = .gte, .version = first }, .right = highest };
}

//
// Gives the group that no version satisfies in place of `group`.
//
pub fn empty_set(allocator: Allocator, group: *Group) Allocator.Error!Group {
    group.entries.clearRetainingCapacity();
    try group.add(allocator, .{ .left = null_set }, true);
    return group.*;
}

//
// parse_with: parses a range expression. Text that is no comparator is passed over.
//
pub fn parse_range(allocator: Allocator, input: []const u8) Allocator.Error!Group {
    var group: Group = .{};
    errdefer group.deinit(allocator);
    var i: usize = 0;
    var token: Token = .none;
    var is_or = false;
    var is_after_comparator = false;
    while (i < input.len) {
        const byte = input[i];
        var has_no_operator = false;
        switch (byte) {
            '>', '<' => {
                i = skip_spaces(input, i + 1);
                const or_equal = i < input.len and input[i] == '=';
                if (or_equal) {
                    i += 1;
                }
                if (byte == '>') {
                    token = .gt;
                    if (or_equal) {
                        token = .gte;
                    }
                } else {
                    token = .lt;
                    if (or_equal) {
                        token = .lte;
                    }
                }
                i = skip_spaces(input, i);
            },
            '=', 'v' => {
                token = .version;
                has_no_operator = true;
                i = skip_spaces(input, i + 1);
            },
            '~' => {
                token = .tilda;
                i += 1;
                if (i < input.len and input[i] == '>') {
                    i += 1;
                }
                i = skip_spaces(input, i);
            },
            '^' => {
                token = .caret;
                i = skip_spaces(input, i + 1);
            },
            '0'...'9', 'X', 'x', '*' => {
                token = .version;
                has_no_operator = true;
            },
            '|' => {
                while (i < input.len and input[i] == '|') {
                    i += 1;
                }
                i = skip_spaces(input, i);
                is_or = true;
                token = .none;
                continue;
            },
            '-' => {
                i = skip_spaces(input, i + 1);
            },
            ' ' => {
                i = skip_spaces(input, i);
                continue;
            },
            else => {
                token = .none;
                is_after_comparator = false;
                i = std.mem.indexOfAnyPos(u8, input, i + 1, " |") orelse input.len;
                continue;
            },
        }
        const parsed = parse_version(input[i..]);
        if (parsed.overflow) {
            return empty_set(allocator, &group);
        }
        const end = i + parsed.length;
        const second_start = hyphenated_version(input, end);
        i = second_start orelse end + 1;
        const is_valid = parsed.valid and second_start == null;
        if (has_no_operator and !(is_after_comparator and is_valid)) {
            is_or = true;
        }
        var range: Range = undefined;
        if (second_start) |start| {
            const second = parse_version(input[start..]);
            if (second.overflow) {
                return empty_set(allocator, &group);
            }
            i = start + second.length + 1;
            range = hyphen_range(parsed.version(0), &second);
        } else if (token == .none) {
            continue;
        } else {
            range = range_of(token, &parsed);
        }
        try group.add(allocator, range, is_or);
        is_or = false;
        is_after_comparator = is_valid and end < input.len and input[end] == ' ';
    }
    return group;
}

test {
    _ = @import("bun-semver-core.test.zig");
}
