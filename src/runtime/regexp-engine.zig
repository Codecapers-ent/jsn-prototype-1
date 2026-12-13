//
// The regular expression engine (ECMA-262 22.2): a parser from pattern text (UTF-16 code units)
// to a node tree, and a backtracking matcher over it in continuation-passing style. It has no
// runtime dependency: callers give it the pattern, the flags, the input and an allocator.
//

const std = @import("std");

const assert = std.debug.assert;

const Allocator = std.mem.Allocator;

//
// The flags of a RegExp.
//
pub const Flags = struct {
    has_indices: bool = false,
    global: bool = false,
    ignore_case: bool = false,
    multiline: bool = false,
    dot_all: bool = false,
    unicode: bool = false,
    unicode_sets: bool = false,
    sticky: bool = false,
};

//
// Parses flag letters; null for an unknown or repeated letter.
//
pub fn parse_flags(letters: []const u16) ?Flags {
    var flags: Flags = .{};
    var seen: [8]bool = @splat(false);
    for (letters) |letter| {
        const index = std.mem.indexOfScalar(u8, "dgimsuvy", if (letter < 0x80) @truncate(letter) else 0);
        if (letter >= 0x80 or index == null or seen[index.?]) {
            return null;
        }
        seen[index.?] = true;
    }
    flags.has_indices = seen[0];
    flags.global = seen[1];
    flags.ignore_case = seen[2];
    flags.multiline = seen[3];
    flags.dot_all = seen[4];
    flags.unicode = seen[5];
    flags.unicode_sets = seen[6];
    flags.sticky = seen[7];
    if (flags.unicode and flags.unicode_sets) {
        return null;
    }
    return flags;
}

//
// An inclusive range of characters.
//
pub const Range = struct {
    low: u21,
    high: u21,
};

//
// A slice of a list: its first index and its count.
//
pub const Span = struct {
    first: u32,
    count: u32,
};

pub const infinity: u32 = std.math.maxInt(u32);

//
// One node of a compiled pattern.
//
pub const Node = union(enum) {
    empty,
    char: u21,
    any,
    class: struct { ranges: Span, negate: bool },
    line_start,
    line_end,
    word_boundary: bool,
    group: struct { index: u32, child: u32 },
    sequence: Span,
    alternation: Span,
    repeat: struct { child: u32, min: u32, max: u32, greedy: bool, captures: Span },
    backref: u32,
    named_backref: Span,
    look: struct { child: u32, behind: bool, negate: bool },
};

//
// A group name and its capture index.
//
pub const GroupName = struct {
    name: []const u16,
    index: u32,
};

//
// A compiled pattern. Owns its lists; free with deinit.
//
pub const Program = struct {
    nodes: std.ArrayList(Node) = .empty,
    children: std.ArrayList(u32) = .empty,
    ranges: std.ArrayList(Range) = .empty,
    names: std.ArrayList(GroupName) = .empty,
    root: u32 = 0,
    capture_count: u32 = 1,
    flags: Flags = .{},

    pub fn deinit(program: *Program, gpa: Allocator) void {
        program.nodes.deinit(gpa);
        program.children.deinit(gpa);
        program.ranges.deinit(gpa);
        program.names.deinit(gpa);
    }
};

pub const Error = error{ Syntax, OutOfMemory };

//
// The parser's state: the pattern, the position and the program being built. On a syntax
// error, message names the problem.
//
pub const Parser = struct {
    gpa: Allocator,
    pattern: []const u16,
    position: usize = 0,
    program: *Program,
    group_total: u32 = 0,
    has_names: bool = false,
    message: []const u8 = "",

    pub fn fail(parser: *Parser, message: []const u8) Error {
        parser.message = message;
        return error.Syntax;
    }

    pub fn peek(parser: *const Parser) ?u16 {
        if (parser.position < parser.pattern.len) {
            return parser.pattern[parser.position];
        }
        return null;
    }

    pub fn peek_at(parser: *const Parser, offset: usize) ?u16 {
        if (parser.position + offset < parser.pattern.len) {
            return parser.pattern[parser.position + offset];
        }
        return null;
    }

    pub fn eat(parser: *Parser, unit: u16) bool {
        if (parser.peek() == unit) {
            parser.position += 1;
            return true;
        }
        return false;
    }

    pub fn add(parser: *Parser, node: Node) Error!u32 {
        try parser.program.nodes.append(parser.gpa, node);
        return @intCast(parser.program.nodes.items.len - 1);
    }

    pub fn unicode_mode(parser: *const Parser) bool {
        return parser.program.flags.unicode or parser.program.flags.unicode_sets;
    }
};

//
// Compiles a pattern. On error.Syntax, message_out holds the reason.
//
pub fn compile(gpa: Allocator, pattern: []const u16, flags: Flags, message_out: *[]const u8) Error!Program {
    var program: Program = .{ .flags = flags };
    errdefer program.deinit(gpa);
    var parser: Parser = .{ .gpa = gpa, .pattern = pattern, .program = &program };
    count_groups(&parser);
    program.root = parse_disjunction(&parser) catch |failure| {
        message_out.* = parser.message;
        return failure;
    };
    if (parser.position != pattern.len) {
        message_out.* = "Unmatched ')'";
        return error.Syntax;
    }
    for (program.nodes.items) |*node| {
        if (node.* == .named_backref) {
            const name = pattern[node.named_backref.first..][0..node.named_backref.count];
            const index = group_index(&program, name) orelse {
                message_out.* = "Invalid named capture referenced";
                return error.Syntax;
            };
            node.* = .{ .backref = index };
        }
    }
    return program;
}

//
// Returns the capture index of a group name.
//
pub fn group_index(program: *const Program, name: []const u16) ?u32 {
    for (program.names.items) |entry| {
        if (std.mem.eql(u16, entry.name, name)) {
            return entry.index;
        }
    }
    return null;
}

//
// Counts the capturing groups ahead of parsing, so decimal escapes know whether they are
// backreferences, and notes whether any group is named.
//
pub fn count_groups(parser: *Parser) void {
    const pattern = parser.pattern;
    var index: usize = 0;
    var in_class = false;
    while (index < pattern.len) : (index += 1) {
        const unit = pattern[index];
        if (unit == '\\') {
            index += 1;
        } else if (unit == '[') {
            in_class = true;
        } else if (unit == ']') {
            in_class = false;
        } else if (unit == '(' and !in_class) {
            if (index + 1 < pattern.len and pattern[index + 1] == '?') {
                if (index + 2 < pattern.len and pattern[index + 2] == '<' and index + 3 < pattern.len and
                    pattern[index + 3] != '=' and pattern[index + 3] != '!')
                {
                    parser.group_total += 1;
                    parser.has_names = true;
                }
            } else {
                parser.group_total += 1;
            }
        }
    }
}

pub fn parse_disjunction(parser: *Parser) Error!u32 {
    var alternatives: std.ArrayList(u32) = .empty;
    defer alternatives.deinit(parser.gpa);
    try alternatives.append(parser.gpa, try parse_alternative(parser));
    while (parser.eat('|')) {
        try alternatives.append(parser.gpa, try parse_alternative(parser));
    }
    if (alternatives.items.len == 1) {
        return alternatives.items[0];
    }
    const first: u32 = @intCast(parser.program.children.items.len);
    try parser.program.children.appendSlice(parser.gpa, alternatives.items);
    return parser.add(.{ .alternation = .{ .first = first, .count = @intCast(alternatives.items.len) } });
}

pub fn parse_alternative(parser: *Parser) Error!u32 {
    var terms: std.ArrayList(u32) = .empty;
    defer terms.deinit(parser.gpa);
    while (parser.peek()) |unit| {
        if (unit == '|' or unit == ')') {
            break;
        }
        try terms.append(parser.gpa, try parse_term(parser));
    }
    if (terms.items.len == 1) {
        return terms.items[0];
    }
    const first: u32 = @intCast(parser.program.children.items.len);
    try parser.program.children.appendSlice(parser.gpa, terms.items);
    return parser.add(.{ .sequence = .{ .first = first, .count = @intCast(terms.items.len) } });
}

pub fn parse_term(parser: *Parser) Error!u32 {
    const unit = parser.peek().?;
    const captures_before = parser.program.capture_count;
    var quantifiable = true;
    var atom: u32 = undefined;
    switch (unit) {
        '^' => {
            parser.position += 1;
            return parser.add(.line_start);
        },
        '$' => {
            parser.position += 1;
            return parser.add(.line_end);
        },
        '\\' => {
            if (parser.peek_at(1) == 'b' or parser.peek_at(1) == 'B') {
                const word = parser.peek_at(1) == 'b';
                parser.position += 2;
                return parser.add(.{ .word_boundary = word });
            }
            atom = try parse_atom(parser);
        },
        '(' => {
            if (parser.peek_at(1) == '?') {
                const kind = parser.peek_at(2);
                const behind = kind == '<' and (parser.peek_at(3) == '=' or parser.peek_at(3) == '!');
                if (kind == '=' or kind == '!' or behind) {
                    var negate = kind == '!';
                    parser.position += 3;
                    if (behind) {
                        negate = parser.peek() == '!';
                        parser.position += 1;
                    }
                    const child = try parse_disjunction(parser);
                    if (!parser.eat(')')) {
                        return parser.fail("Unterminated group");
                    }
                    atom = try parser.add(.{ .look = .{ .child = child, .behind = behind, .negate = negate } });
                    quantifiable = !behind and !parser.unicode_mode();
                } else {
                    atom = try parse_atom(parser);
                }
            } else {
                atom = try parse_atom(parser);
            }
        },
        '*', '+', '?' => return parser.fail("Nothing to repeat"),
        '{' => {
            if (parser.unicode_mode()) {
                return parser.fail("Nothing to repeat");
            }
            const saved = parser.position;
            if (try parse_braces(parser) != null) {
                parser.position = saved;
                return parser.fail("Nothing to repeat");
            }
            atom = try parse_atom(parser);
        },
        else => atom = try parse_atom(parser),
    }
    var min: u32 = 0;
    var max: u32 = 0;
    const start = parser.position;
    switch (parser.peek() orelse 0) {
        '*' => {
            parser.position += 1;
            max = infinity;
        },
        '+' => {
            parser.position += 1;
            min = 1;
            max = infinity;
        },
        '?' => {
            parser.position += 1;
            max = 1;
        },
        '{' => {
            const bounds = try parse_braces(parser) orelse return atom;
            min = bounds.low;
            max = bounds.high;
            if (min > max) {
                return parser.fail("numbers out of order in {} quantifier");
            }
        },
        else => return atom,
    }
    if (!quantifiable) {
        parser.position = start;
        return parser.fail("Invalid quantifier");
    }
    const greedy = !parser.eat('?');
    const captures: Span = .{ .first = captures_before, .count = parser.program.capture_count - captures_before };
    return parser.add(.{ .repeat = .{ .child = atom, .min = min, .max = max, .greedy = greedy, .captures = captures } });
}

pub const Bounds = struct { low: u32, high: u32 };

//
// Parses `{n}`, `{n,}` or `{n,m}`; null (position unchanged) when the text is not one, which
// outside unicode mode makes `{` a literal.
//
pub fn parse_braces(parser: *Parser) Error!?Bounds {
    const saved = parser.position;
    assert(parser.peek() == '{');
    parser.position += 1;
    const low = parse_decimal(parser) orelse {
        parser.position = saved;
        if (parser.unicode_mode()) {
            return parser.fail("Incomplete quantifier");
        }
        return null;
    };
    var high = low;
    if (parser.eat(',')) {
        high = parse_decimal(parser) orelse infinity;
    }
    if (!parser.eat('}')) {
        parser.position = saved;
        if (parser.unicode_mode()) {
            return parser.fail("Incomplete quantifier");
        }
        return null;
    }
    return .{ .low = low, .high = high };
}

pub fn parse_decimal(parser: *Parser) ?u32 {
    var total: u64 = 0;
    var digits: usize = 0;
    while (parser.peek()) |unit| {
        if (unit < '0' or unit > '9') {
            break;
        }
        total = @min(total * 10 + (unit - '0'), infinity);
        digits += 1;
        parser.position += 1;
    }
    if (digits == 0) {
        return null;
    }
    return @intCast(total);
}

pub fn parse_atom(parser: *Parser) Error!u32 {
    const unit = parser.peek().?;
    switch (unit) {
        '.' => {
            parser.position += 1;
            return parser.add(.any);
        },
        '(' => return parse_group(parser),
        '[' => return parse_class(parser),
        '\\' => return parse_atom_escape(parser),
        ')' => return parser.fail("Unmatched ')'"),
        ']', '}' => {
            if (parser.unicode_mode()) {
                return parser.fail("Lone quantifier brackets");
            }
            parser.position += 1;
            return parser.add(.{ .char = unit });
        },
        else => return parser.add(.{ .char = read_pattern_char(parser) }),
    }
}

//
// Reads one pattern character, joining a surrogate pair in unicode mode.
//
pub fn read_pattern_char(parser: *Parser) u21 {
    const high = parser.pattern[parser.position];
    parser.position += 1;
    if (parser.unicode_mode() and high >= 0xD800 and high <= 0xDBFF) {
        if (parser.peek()) |low| {
            if (low >= 0xDC00 and low <= 0xDFFF) {
                parser.position += 1;
                return 0x10000 + ((@as(u21, high) - 0xD800) << 10) + (low - 0xDC00);
            }
        }
    }
    return high;
}

pub fn parse_group(parser: *Parser) Error!u32 {
    parser.position += 1;
    var capture = true;
    var name: ?[]const u16 = null;
    if (parser.eat('?')) {
        if (parser.eat(':')) {
            capture = false;
        } else if (parser.eat('<')) {
            const start = parser.position;
            while (parser.peek()) |unit| {
                if (unit == '>') {
                    break;
                }
                if (!is_name_unit(unit, parser.position == start)) {
                    return parser.fail("Invalid capture group name");
                }
                parser.position += 1;
            }
            if (parser.position == start or !parser.eat('>')) {
                return parser.fail("Invalid capture group name");
            }
            name = parser.pattern[start .. parser.position - 1];
            if (group_index(parser.program, name.?) != null) {
                return parser.fail("Duplicate capture group name");
            }
        } else {
            return parser.fail("Invalid group");
        }
    }
    var index: u32 = 0;
    if (capture) {
        index = parser.program.capture_count;
        parser.program.capture_count += 1;
        if (name) |text| {
            try parser.program.names.append(parser.gpa, .{ .name = text, .index = index });
        }
    }
    const child = try parse_disjunction(parser);
    if (!parser.eat(')')) {
        return parser.fail("Unterminated group");
    }
    if (!capture) {
        return child;
    }
    return parser.add(.{ .group = .{ .index = index, .child = child } });
}

pub fn is_name_unit(unit: u16, first: bool) bool {
    if (unit == '$' or unit == '_' or (unit >= 'a' and unit <= 'z') or (unit >= 'A' and unit <= 'Z')) {
        return true;
    }
    if (unit >= 0x80) {
        return true;
    }
    return !first and unit >= '0' and unit <= '9';
}

pub fn parse_atom_escape(parser: *Parser) Error!u32 {
    parser.position += 1;
    const unit = parser.peek() orelse return parser.fail("\\ at end of pattern");
    if (unit >= '1' and unit <= '9') {
        const saved = parser.position;
        const number = parse_decimal(parser).?;
        if (number <= parser.group_total) {
            return parser.add(.{ .backref = number });
        }
        if (parser.unicode_mode()) {
            return parser.fail("Invalid escape");
        }
        parser.position = saved;
    }
    if (unit == 'k' and (parser.unicode_mode() or parser.has_names)) {
        parser.position += 1;
        if (!parser.eat('<')) {
            return parser.fail("Invalid named reference");
        }
        const start = parser.position;
        while (parser.peek()) |name_unit| {
            if (name_unit == '>') {
                break;
            }
            parser.position += 1;
        }
        if (!parser.eat('>') or parser.position - 1 == start) {
            return parser.fail("Invalid named reference");
        }
        const span: Span = .{ .first = @intCast(start), .count = @intCast(parser.position - 1 - start) };
        return parser.add(.{ .named_backref = span });
    }
    const first: u32 = @intCast(parser.program.ranges.items.len);
    if (try parse_class_escape(parser, false)) |single| {
        return parser.add(.{ .char = single });
    }
    const count: u32 = @intCast(parser.program.ranges.items.len - first);
    return parser.add(.{ .class = .{ .ranges = .{ .first = first, .count = count }, .negate = false } });
}

const digit_ranges = [_]Range{.{ .low = '0', .high = '9' }};
const word_ranges = [_]Range{
    .{ .low = '0', .high = '9' }, .{ .low = 'A', .high = 'Z' }, .{ .low = '_', .high = '_' },
    .{ .low = 'a', .high = 'z' },
};
const space_ranges = [_]Range{
    .{ .low = 9, .high = 13 },           .{ .low = 0x20, .high = 0x20 },     .{ .low = 0xA0, .high = 0xA0 },
    .{ .low = 0x1680, .high = 0x1680 },  .{ .low = 0x2000, .high = 0x200A }, .{ .low = 0x2028, .high = 0x2029 },
    .{ .low = 0x202F, .high = 0x202F },  .{ .low = 0x205F, .high = 0x205F }, .{ .low = 0x3000, .high = 0x3000 },
    .{ .low = 0xFEFF, .high = 0xFEFF },
};

//
// Appends a set of ranges, or its complement when negate is set (the ranges are sorted).
//
pub fn append_set(parser: *Parser, set: []const Range, negate: bool) Error!void {
    if (!negate) {
        try parser.program.ranges.appendSlice(parser.gpa, set);
        return;
    }
    var next: u21 = 0;
    for (set) |range| {
        if (range.low > next) {
            try parser.program.ranges.append(parser.gpa, .{ .low = next, .high = range.low - 1 });
        }
        next = range.high + 1;
    }
    try parser.program.ranges.append(parser.gpa, .{ .low = next, .high = 0x10FFFF });
}

//
// Parses the escape after a backslash (position at the letter). Returns the single character
// it stands for, or null after appending the ranges of a class escape (\d \D \w \W \s \S).
//
pub fn parse_class_escape(parser: *Parser, in_class: bool) Error!?u21 {
    const unit = parser.peek() orelse return parser.fail("\\ at end of pattern");
    parser.position += 1;
    switch (unit) {
        'd', 'D' => try append_set(parser, &digit_ranges, unit == 'D'),
        'w', 'W' => try append_set(parser, &word_ranges, unit == 'W'),
        's', 'S' => try append_set(parser, &space_ranges, unit == 'S'),
        'p', 'P' => return parser.fail("Unicode property escapes are not supported yet"),
        else => return try parse_character_escape(parser, unit, in_class),
    }
    return null;
}

pub fn parse_character_escape(parser: *Parser, unit: u16, in_class: bool) Error!u21 {
    switch (unit) {
        't' => return 9,
        'n' => return 10,
        'v' => return 11,
        'f' => return 12,
        'r' => return 13,
        'b' => {
            assert(in_class);
            return 8;
        },
        '-' => {
            if (parser.unicode_mode() and !in_class) {
                return parser.fail("Invalid escape");
            }
            return '-';
        },
        'c' => {
            if (parser.peek()) |letter| {
                if ((letter >= 'a' and letter <= 'z') or (letter >= 'A' and letter <= 'Z')) {
                    parser.position += 1;
                    return letter % 32;
                }
                if (in_class and !parser.unicode_mode() and ((letter >= '0' and letter <= '9') or letter == '_')) {
                    parser.position += 1;
                    return letter % 32;
                }
            }
            if (parser.unicode_mode()) {
                return parser.fail("Invalid unicode escape");
            }
            parser.position -= 1;
            return '\\';
        },
        '0' => {
            const next = parser.peek();
            if (next == null or next.? < '0' or next.? > '9') {
                return 0;
            }
            if (parser.unicode_mode()) {
                return parser.fail("Invalid decimal escape");
            }
            return parse_legacy_octal(parser, 0);
        },
        '1'...'7' => {
            if (parser.unicode_mode()) {
                return parser.fail("Invalid escape");
            }
            return parse_legacy_octal(parser, unit - '0');
        },
        'x' => {
            if (read_hex(parser, 2)) |value| {
                return value;
            }
            if (parser.unicode_mode()) {
                return parser.fail("Invalid escape");
            }
            return 'x';
        },
        'u' => {
            if (try parse_unicode_escape(parser)) |value| {
                return value;
            }
            if (parser.unicode_mode()) {
                return parser.fail("Invalid Unicode escape");
            }
            return 'u';
        },
        else => {
            if (parser.unicode_mode()) {
                if (std.mem.indexOfScalar(u16, &[_]u16{ '^', '$', '\\', '.', '*', '+', '?', '(', ')', '[', ']', '{', '}', '|', '/' }, unit) == null) {
                    return parser.fail("Invalid escape");
                }
                return unit;
            }
            if (unit == 'k' and parser.has_names) {
                return parser.fail("Invalid named reference");
            }
            parser.position -= 1;
            return read_pattern_char(parser);
        },
    }
}

pub fn parse_legacy_octal(parser: *Parser, first: u21) u21 {
    var value = first;
    var digits: usize = 1;
    while (digits < 3) : (digits += 1) {
        const next = parser.peek() orelse break;
        if (next < '0' or next > '7' or value * 8 + (next - '0') > 0xFF) {
            break;
        }
        value = value * 8 + (next - '0');
        parser.position += 1;
    }
    return value;
}

pub fn read_hex(parser: *Parser, count: usize) ?u21 {
    if (parser.position + count > parser.pattern.len) {
        return null;
    }
    var value: u21 = 0;
    for (parser.pattern[parser.position..][0..count]) |digit| {
        const nibble = hex_value(digit) orelse return null;
        value = value * 16 + nibble;
    }
    parser.position += count;
    return value;
}

pub fn hex_value(unit: u16) ?u21 {
    return switch (unit) {
        '0'...'9' => unit - '0',
        'a'...'f' => unit - 'a' + 10,
        'A'...'F' => unit - 'A' + 10,
        else => null,
    };
}

//
// Parses the rest of `\u` (position after the u): four hex digits, a surrogate pair of two
// `\u` escapes or `\u{...}` in unicode mode. Null (position unchanged) when it is neither.
//
pub fn parse_unicode_escape(parser: *Parser) Error!?u21 {
    if (parser.unicode_mode() and parser.peek() == '{') {
        const saved = parser.position;
        parser.position += 1;
        var value: u32 = 0;
        var digits: usize = 0;
        while (parser.peek()) |digit| {
            const nibble = hex_value(digit) orelse break;
            value = value * 16 + nibble;
            if (value > 0x10FFFF) {
                return parser.fail("Invalid Unicode escape");
            }
            digits += 1;
            parser.position += 1;
        }
        if (digits == 0 or !parser.eat('}')) {
            parser.position = saved;
            return null;
        }
        return @intCast(value);
    }
    const high = read_hex(parser, 4) orelse return null;
    if (parser.unicode_mode() and high >= 0xD800 and high <= 0xDBFF and parser.peek() == '\\' and parser.peek_at(1) == 'u') {
        const saved = parser.position;
        parser.position += 2;
        if (read_hex(parser, 4)) |low| {
            if (low >= 0xDC00 and low <= 0xDFFF) {
                return 0x10000 + ((high - 0xD800) << 10) + (low - 0xDC00);
            }
        }
        parser.position = saved;
    }
    return high;
}

pub fn parse_class(parser: *Parser) Error!u32 {
    parser.position += 1;
    const negate = parser.eat('^');
    const first: u32 = @intCast(parser.program.ranges.items.len);
    while (true) {
        const unit = parser.peek() orelse return parser.fail("Unterminated character class");
        if (unit == ']') {
            parser.position += 1;
            break;
        }
        const low = try parse_class_atom(parser);
        if (parser.peek() == '-' and parser.peek_at(1) != null and parser.peek_at(1) != ']') {
            parser.position += 1;
            const high = try parse_class_atom(parser);
            if (low == null or high == null) {
                if (parser.unicode_mode()) {
                    return parser.fail("Invalid character class");
                }
                if (low) |single| {
                    try parser.program.ranges.append(parser.gpa, .{ .low = single, .high = single });
                }
                try parser.program.ranges.append(parser.gpa, .{ .low = '-', .high = '-' });
                if (high) |single| {
                    try parser.program.ranges.append(parser.gpa, .{ .low = single, .high = single });
                }
                continue;
            }
            if (low.? > high.?) {
                return parser.fail("Range out of order in character class");
            }
            try parser.program.ranges.append(parser.gpa, .{ .low = low.?, .high = high.? });
            continue;
        }
        if (low) |single| {
            try parser.program.ranges.append(parser.gpa, .{ .low = single, .high = single });
        }
    }
    const count: u32 = @intCast(parser.program.ranges.items.len - first);
    return parser.add(.{ .class = .{ .ranges = .{ .first = first, .count = count }, .negate = negate } });
}

//
// Parses one class atom: its character, or null after appending a class escape's ranges.
//
pub fn parse_class_atom(parser: *Parser) Error!?u21 {
    if (parser.peek() == '\\') {
        parser.position += 1;
        return parse_class_escape(parser, true);
    }
    return read_pattern_char(parser);
}

//
// The matcher's continuation: what to match after the current node succeeds.
//
pub const Continuation = struct {
    kind: union(enum) {
        done,
        sequence: struct { node: u32, index: u32, backward: bool },
        close: struct { index: u32, start: usize, backward: bool },
        repeat: struct { node: u32, count: u32, start: usize, backward: bool },
    },
    next: ?*const Continuation = null,
};

//
// The matcher's state for one attempt.
//
pub const Matcher = struct {
    program: *const Program,
    input: []const u16,
    captures: []i64,
    end: usize = 0,
    budget: u64 = 50_000_000,

    pub fn unicode(matcher: *const Matcher) bool {
        return matcher.program.flags.unicode or matcher.program.flags.unicode_sets;
    }
};

//
// Matches the program at one position. captures has 2 * capture_count slots; on success they
// hold the match (slot 0 and 1 the whole match), and the result is true.
//
pub fn match_at(program: *const Program, input: []const u16, position: usize, captures: []i64) bool {
    assert(captures.len == program.capture_count * 2);
    @memset(captures, -1);
    var matcher: Matcher = .{ .program = program, .input = input, .captures = captures };
    const done: Continuation = .{ .kind = .done };
    if (!match_node(&matcher, program.root, position, false, &done)) {
        return false;
    }
    if (position <= matcher.end) {
        captures[0] = @intCast(position);
        captures[1] = @intCast(matcher.end);
    } else {
        captures[0] = @intCast(matcher.end);
        captures[1] = @intCast(position);
    }
    return true;
}

pub fn run_continuation(matcher: *Matcher, continuation: *const Continuation, position: usize) bool {
    switch (continuation.kind) {
        .done => {
            matcher.end = position;
            return true;
        },
        .sequence => |state| {
            const span = matcher.program.nodes.items[state.node].sequence;
            if (state.index == span.count) {
                return run_continuation(matcher, continuation.next.?, position);
            }
            var child_index = state.index;
            if (state.backward) {
                child_index = span.count - 1 - state.index;
            }
            const child = matcher.program.children.items[span.first + child_index];
            const after: Continuation = .{
                .kind = .{ .sequence = .{ .node = state.node, .index = state.index + 1, .backward = state.backward } },
                .next = continuation.next,
            };
            return match_node(matcher, child, position, state.backward, &after);
        },
        .close => |state| {
            const slot = state.index * 2;
            const old_start = matcher.captures[slot];
            const old_end = matcher.captures[slot + 1];
            if (state.backward) {
                matcher.captures[slot] = @intCast(position);
                matcher.captures[slot + 1] = @intCast(state.start);
            } else {
                matcher.captures[slot] = @intCast(state.start);
                matcher.captures[slot + 1] = @intCast(position);
            }
            if (run_continuation(matcher, continuation.next.?, position)) {
                return true;
            }
            matcher.captures[slot] = old_start;
            matcher.captures[slot + 1] = old_end;
            return false;
        },
        .repeat => |state| {
            const repeat = matcher.program.nodes.items[state.node].repeat;
            if (position == state.start and state.count > repeat.min) {
                return false;
            }
            return repeat_step(matcher, state.node, state.count, position, state.backward, continuation.next.?);
        },
    }
}

pub fn repeat_step(
    matcher: *Matcher,
    node: u32,
    count: u32,
    position: usize,
    backward: bool,
    continuation: *const Continuation,
) bool {
    const repeat = matcher.program.nodes.items[node].repeat;
    if (count >= repeat.max) {
        return run_continuation(matcher, continuation, position);
    }
    if (count >= repeat.min and !repeat.greedy) {
        if (run_continuation(matcher, continuation, position)) {
            return true;
        }
    }
    var saved: [64]i64 = undefined;
    const slots = repeat.captures.count * 2;
    const first_slot = repeat.captures.first * 2;
    const kept = @min(slots, saved.len);
    @memcpy(saved[0..kept], matcher.captures[first_slot..][0..kept]);
    @memset(matcher.captures[first_slot..][0..slots], -1);
    const after: Continuation = .{
        .kind = .{ .repeat = .{ .node = node, .count = count + 1, .start = position, .backward = backward } },
        .next = continuation,
    };
    if (match_node(matcher, repeat.child, position, backward, &after)) {
        return true;
    }
    @memcpy(matcher.captures[first_slot..][0..kept], saved[0..kept]);
    if (count >= repeat.min and repeat.greedy) {
        return run_continuation(matcher, continuation, position);
    }
    return false;
}

//
// Reads the character after (or before, backward) a position: its value and its length in
// code units; null at the end of the input.
//
pub fn read_char(matcher: *const Matcher, position: usize, backward: bool) ?struct { value: u21, length: usize } {
    const input = matcher.input;
    if (backward) {
        if (position == 0) {
            return null;
        }
        const low = input[position - 1];
        if (matcher.unicode() and low >= 0xDC00 and low <= 0xDFFF and position >= 2) {
            const high = input[position - 2];
            if (high >= 0xD800 and high <= 0xDBFF) {
                return .{ .value = 0x10000 + ((@as(u21, high) - 0xD800) << 10) + (low - 0xDC00), .length = 2 };
            }
        }
        return .{ .value = low, .length = 1 };
    }
    if (position >= input.len) {
        return null;
    }
    const high = input[position];
    if (matcher.unicode() and high >= 0xD800 and high <= 0xDBFF and position + 1 < input.len) {
        const low = input[position + 1];
        if (low >= 0xDC00 and low <= 0xDFFF) {
            return .{ .value = 0x10000 + ((@as(u21, high) - 0xD800) << 10) + (low - 0xDC00), .length = 2 };
        }
    }
    return .{ .value = high, .length = 1 };
}

//
// Canonicalize (22.2.2.7.3) for the ignoreCase flag, covering ASCII, Latin-1, Greek and
// Cyrillic simple case mappings.
//
pub fn canonicalize(matcher: *const Matcher, value: u21) u21 {
    if (!matcher.program.flags.ignore_case) {
        return value;
    }
    return fold_case(value, matcher.unicode());
}

pub fn fold_case(value: u21, unicode: bool) u21 {
    if (unicode) {
        // Simple case folding maps to lowercase.
        if ((value >= 'A' and value <= 'Z') or (value >= 0xC0 and value <= 0xDE and value != 0xD7)) {
            return value + 32;
        }
        if (value >= 0x391 and value <= 0x3AB and value != 0x3A2) {
            return value + 32;
        }
        if (value >= 0x410 and value <= 0x42F) {
            return value + 32;
        }
        if (value >= 0x400 and value <= 0x40F) {
            return value + 80;
        }
        if (value == 0x212A) {
            return 'k';
        }
        if (value == 0x17F) {
            return 's';
        }
        return value;
    }
    if ((value >= 'a' and value <= 'z') or (value >= 0xE0 and value <= 0xFE and value != 0xF7)) {
        return value - 32;
    }
    if (value == 0xB5) {
        return 0x39C;
    }
    if (value == 0xFF) {
        return 0x178;
    }
    if (value >= 0x3B1 and value <= 0x3CB and value != 0x3C2) {
        return value - 32;
    }
    if (value == 0x3C2) {
        return 0x3A3;
    }
    if (value >= 0x430 and value <= 0x44F) {
        return value - 32;
    }
    if (value >= 0x450 and value <= 0x45F) {
        return value - 80;
    }
    return value;
}

pub fn class_contains(matcher: *const Matcher, ranges: Span, value: u21) bool {
    for (matcher.program.ranges.items[ranges.first..][0..ranges.count]) |range| {
        if (value >= range.low and value <= range.high) {
            return true;
        }
    }
    if (!matcher.program.flags.ignore_case) {
        return false;
    }
    const folded = canonicalize(matcher, value);
    for (matcher.program.ranges.items[ranges.first..][0..ranges.count]) |range| {
        if (range.high - range.low > 0x4000) {
            continue;
        }
        var member = range.low;
        while (member <= range.high) : (member += 1) {
            if (canonicalize(matcher, member) == folded) {
                return true;
            }
        }
    }
    return false;
}

pub fn is_line_terminator(unit: u21) bool {
    return unit == 10 or unit == 13 or unit == 0x2028 or unit == 0x2029;
}

pub fn is_word_char(matcher: *const Matcher, position: usize) bool {
    if (position >= matcher.input.len) {
        return false;
    }
    const unit = matcher.input[position];
    if ((unit >= '0' and unit <= '9') or (unit >= 'A' and unit <= 'Z') or (unit >= 'a' and unit <= 'z') or unit == '_') {
        return true;
    }
    return matcher.unicode() and matcher.program.flags.ignore_case and (unit == 0x17F or unit == 0x212A);
}

//
// A copy of the capture slots, restored when a lookaround's outcome is undone (the first 128
// slots: patterns with more than 64 groups keep later ones as they are).
//
pub const SavedCaptures = struct {
    slots: [128]i64,
    count: usize,

    pub fn restore(saved: *const SavedCaptures, matcher: *Matcher) void {
        @memcpy(matcher.captures[0..saved.count], saved.slots[0..saved.count]);
    }
};

pub fn save_captures(matcher: *const Matcher) SavedCaptures {
    var saved: SavedCaptures = .{ .slots = undefined, .count = @min(matcher.captures.len, 128) };
    @memcpy(saved.slots[0..saved.count], matcher.captures[0..saved.count]);
    return saved;
}

pub fn match_node(matcher: *Matcher, node: u32, position: usize, backward: bool, continuation: *const Continuation) bool {
    if (matcher.budget == 0) {
        return false;
    }
    matcher.budget -= 1;
    const program = matcher.program;
    switch (program.nodes.items[node]) {
        .empty => return run_continuation(matcher, continuation, position),
        .char => |expected| {
            const read = read_char(matcher, position, backward) orelse return false;
            if (canonicalize(matcher, read.value) != canonicalize(matcher, expected)) {
                return false;
            }
            return run_continuation(matcher, continuation, advance(position, read.length, backward));
        },
        .any => {
            const read = read_char(matcher, position, backward) orelse return false;
            if (!program.flags.dot_all and is_line_terminator(read.value)) {
                return false;
            }
            return run_continuation(matcher, continuation, advance(position, read.length, backward));
        },
        .class => |class| {
            const read = read_char(matcher, position, backward) orelse return false;
            if (class_contains(matcher, class.ranges, read.value) == class.negate) {
                return false;
            }
            return run_continuation(matcher, continuation, advance(position, read.length, backward));
        },
        .line_start => {
            if (position == 0 or (program.flags.multiline and is_line_terminator(matcher.input[position - 1]))) {
                return run_continuation(matcher, continuation, position);
            }
            return false;
        },
        .line_end => {
            if (position == matcher.input.len or (program.flags.multiline and is_line_terminator(matcher.input[position]))) {
                return run_continuation(matcher, continuation, position);
            }
            return false;
        },
        .word_boundary => |word| {
            const before = position > 0 and is_word_char(matcher, position - 1);
            const after = is_word_char(matcher, position);
            if ((before != after) != word) {
                return false;
            }
            return run_continuation(matcher, continuation, position);
        },
        .group => |group| {
            const close: Continuation = .{
                .kind = .{ .close = .{ .index = group.index, .start = position, .backward = backward } },
                .next = continuation,
            };
            return match_node(matcher, group.child, position, backward, &close);
        },
        .sequence => {
            const start: Continuation = .{
                .kind = .{ .sequence = .{ .node = node, .index = 0, .backward = backward } },
                .next = continuation,
            };
            return run_continuation(matcher, &start, position);
        },
        .alternation => |span| {
            for (program.children.items[span.first..][0..span.count]) |child| {
                if (match_node(matcher, child, position, backward, continuation)) {
                    return true;
                }
            }
            return false;
        },
        .repeat => return repeat_step(matcher, node, 0, position, backward, continuation),
        .backref => |index| {
            const start = matcher.captures[index * 2];
            const end = matcher.captures[index * 2 + 1];
            if (start < 0 or end < 0) {
                return run_continuation(matcher, continuation, position);
            }
            const length: usize = @intCast(end - start);
            const captured = matcher.input[@intCast(start)..@intCast(end)];
            var from = position;
            if (backward) {
                if (position < length) {
                    return false;
                }
                from = position - length;
            } else if (position + length > matcher.input.len) {
                return false;
            }
            for (captured, matcher.input[from..][0..length]) |left, right| {
                if (canonicalize(matcher, left) != canonicalize(matcher, right)) {
                    return false;
                }
            }
            return run_continuation(matcher, continuation, advance(position, length, backward));
        },
        .named_backref => unreachable,
        .look => |look| {
            const saved = save_captures(matcher);
            const done: Continuation = .{ .kind = .done };
            const end = matcher.end;
            const matched = match_node(matcher, look.child, position, look.behind, &done);
            matcher.end = end;
            if (matched == look.negate) {
                saved.restore(matcher);
                return false;
            }
            if (look.negate) {
                saved.restore(matcher);
            }
            if (run_continuation(matcher, continuation, position)) {
                return true;
            }
            saved.restore(matcher);
            return false;
        },
    }
}

pub fn advance(position: usize, length: usize, backward: bool) usize {
    if (backward) {
        return position - length;
    }
    return position + length;
}

test {
    _ = @import("regexp-engine.test.zig");
}
