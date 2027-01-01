//
// The regular expression engine (ECMA-262 22.2): a parser from pattern text (UTF-16 code units)
// to a node tree, and a backtracking matcher over it whose stack is on the heap. It has no
// runtime dependency: callers give it the pattern, the flags, the input and an allocator.
//

const std = @import("std");
const unicode_case = @import("unicode-case.zig");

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
    // A character class: its ranges, whether it is negated, and whether its ranges are in order
    // and apart, which lets class_contains search them by halves, as the property escape tables'
    // ranges are.
    class: struct { ranges: Span, negate: bool, sorted: bool = false },
    line_start,
    line_end,
    word_boundary: bool,
    group: struct { index: u32, child: u32 },
    sequence: Span,
    alternation: Span,
    repeat: struct { child: u32, min: u32, max: u32, greedy: bool, captures: Span },
    backref: u32,
    // A \k<name> reference: the index of its name in Program.owned_names. compile turns it
    // into a backref when one group has the name; a name that groups in different
    // alternatives share stays, and matches the group of that name that took part.
    named_backref: u32,
    look: struct { child: u32, behind: bool, negate: bool },
    modifiers: struct { child: u32, add: Modifiers, remove: Modifiers },
};

//
// The flags a modifier group (?ims-ims:...) turns on or off.
//
pub const Modifiers = packed struct(u8) {
    ignore_case: bool = false,
    multiline: bool = false,
    dot_all: bool = false,
    padding: u5 = 0,
};

//
// A group name and its capture index.
//
pub const GroupName = struct {
    name: []const u16,
    index: u32,
    // False while the group sits in an earlier alternative of a disjunction being parsed, where
    // a later alternative may reuse the name.
    visible: bool = true,
};

//
// A compiled pattern. Owns its lists; free with deinit.
//
pub const Program = struct {
    nodes: std.ArrayList(Node) = .empty,
    children: std.ArrayList(u32) = .empty,
    ranges: std.ArrayList(Range) = .empty,
    names: std.ArrayList(GroupName) = .empty,
    // The decoded group names and \k<name> references, which GroupName.name and named_backref
    // point into.
    owned_names: std.ArrayList([]u16) = .empty,
    root: u32 = 0,
    capture_count: u32 = 1,
    flags: Flags = .{},
    // The allocator compile was given, which the matcher uses for its backtracking stack.
    gpa: ?Allocator = null,
    match_stack: MatchStack = .{},

    pub fn deinit(program: *Program, gpa: Allocator) void {
        program.nodes.deinit(gpa);
        program.children.deinit(gpa);
        program.ranges.deinit(gpa);
        program.names.deinit(gpa);
        for (program.owned_names.items) |name| {
            gpa.free(name);
        }
        program.owned_names.deinit(gpa);
        program.match_stack.deinit(gpa);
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
    // Whether ignoreCase is in force where the parser is: the program's flag, changed inside a
    // modifier group. null until a modifier group sets it, when the program's flag holds.
    ignore_case_here: ?bool = null,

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

    pub fn ignore_case(parser: *const Parser) bool {
        return parser.ignore_case_here orelse parser.program.flags.ignore_case;
    }
};

//
// Compiles a pattern. On error.Syntax, message_out holds the reason.
//
pub fn compile(gpa: Allocator, pattern: []const u16, flags: Flags, message_out: *[]const u8) Error!Program {
    var program: Program = .{ .flags = flags, .gpa = gpa };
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
            const name = program.owned_names.items[node.named_backref];
            const index = group_index(&program, name) orelse {
                message_out.* = "Invalid named capture referenced";
                return error.Syntax;
            };
            if (name_count(&program, name) == 1) {
                node.* = .{ .backref = index };
            }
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
// Returns the capture index of a group name the current alternative may not reuse.
//
pub fn visible_group_index(program: *const Program, name: []const u16) ?u32 {
    for (program.names.items) |entry| {
        if (entry.visible and std.mem.eql(u16, entry.name, name)) {
            return entry.index;
        }
    }
    return null;
}

//
// Returns whether names[position] is the first group with its name (duplicate names in
// different alternatives share one property of the groups object).
//
pub fn is_first_name(program: *const Program, position: usize) bool {
    const name = program.names.items[position].name;
    for (program.names.items[0..position]) |entry| {
        if (std.mem.eql(u16, entry.name, name)) {
            return false;
        }
    }
    return true;
}

//
// Returns how many groups have the name `name`: more than one when groups in different
// alternatives share it.
//
pub fn name_count(program: *const Program, name: []const u16) usize {
    assert(name.len > 0);
    var count: usize = 0;
    for (program.names.items) |entry| {
        if (std.mem.eql(u16, entry.name, name)) {
            count += 1;
        }
    }
    assert(count <= program.names.items.len);
    return count;
}

//
// Returns the capture index a group name stands for in a match: the group of that name that
// took part, or the first group of that name when none did.
//
pub fn matched_group_index(program: *const Program, name: []const u16, captures: []const i64) u32 {
    var found: ?u32 = null;
    for (program.names.items) |entry| {
        if (std.mem.eql(u16, entry.name, name)) {
            if (captures[entry.index * 2] >= 0) {
                return entry.index;
            }
            if (found == null) {
                found = entry.index;
            }
        }
    }
    return found.?;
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
    const names_start = parser.program.names.items.len;
    try alternatives.append(parser.gpa, try parse_alternative(parser));
    while (parser.eat('|')) {
        // Names of earlier alternatives may appear again in this one.
        for (parser.program.names.items[names_start..]) |*entry| {
            entry.visible = false;
        }
        try alternatives.append(parser.gpa, try parse_alternative(parser));
    }
    for (parser.program.names.items[names_start..]) |*entry| {
        entry.visible = true;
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
            const owned = try parse_group_name(parser) orelse return parser.fail("Invalid capture group name");
            name = parser.program.owned_names.items[owned];
            if (visible_group_index(parser.program, name.?) != null) {
                return parser.fail("Duplicate capture group name");
            }
        } else {
            return parse_modifier_group(parser);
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

//
// Parses the rest of a modifier group (?ims-ims:...) after "(?" (ES2025 RegularExpression
// Modifiers): no letter twice, at least one letter, and the group's flags apply inside it.
//
pub fn parse_modifier_group(parser: *Parser) Error!u32 {
    var add: Modifiers = .{};
    var remove: Modifiers = .{};
    var seen: u8 = 0;
    var removing = false;
    var count: u32 = 0;
    while (true) {
        const unit = parser.peek() orelse return parser.fail("Invalid group");
        parser.position += 1;
        if (unit == ':') {
            break;
        }
        if (unit == '-') {
            if (removing) {
                return parser.fail("Invalid group");
            }
            removing = true;
            continue;
        }
        const bit: u8 = switch (unit) {
            'i' => 1,
            'm' => 2,
            's' => 4,
            else => return parser.fail("Invalid group"),
        };
        if (seen & bit != 0) {
            return parser.fail("Repeated flag in modifiers");
        }
        seen |= bit;
        count += 1;
        var target = &add;
        if (removing) {
            target = &remove;
        }
        const bits: u8 = @bitCast(target.*);
        target.* = @bitCast(bits | bit);
    }
    if (count == 0) {
        return parser.fail("Invalid group");
    }
    const outer_ignore_case = parser.ignore_case_here;
    parser.ignore_case_here = (parser.ignore_case() or add.ignore_case) and !remove.ignore_case;
    const child = try parse_disjunction(parser);
    parser.ignore_case_here = outer_ignore_case;
    if (!parser.eat(')')) {
        return parser.fail("Unterminated group");
    }
    return parser.add(.{ .modifiers = .{ .child = child, .add = add, .remove = remove } });
}

//
// Reads a group name after its `<` through its `>` (22.2.1 RegExpIdentifierName): identifier
// characters, `\u` escapes (`\u{...}` and surrogate pair escapes in every mode) and surrogate
// pairs. Stores the decoded name, as UTF-16, in Program.owned_names and returns its index; null
// when the name is empty or not an identifier.
//
pub fn parse_group_name(parser: *Parser) Error!?u32 {
    var name: std.ArrayList(u16) = .empty;
    errdefer name.deinit(parser.gpa);
    while (true) {
        const unit = parser.peek() orelse break;
        if (unit == '>') {
            break;
        }
        parser.position += 1;
        var value: u21 = unit;
        if (unit == '\\') {
            if (!parser.eat('u')) {
                name.deinit(parser.gpa);
                return null;
            }
            value = try parse_unicode_escape_in(parser, true) orelse {
                name.deinit(parser.gpa);
                return null;
            };
        } else if (unit >= 0xD800 and unit <= 0xDBFF) {
            if (parser.peek()) |low| {
                if (low >= 0xDC00 and low <= 0xDFFF) {
                    parser.position += 1;
                    value = 0x10000 + ((@as(u21, unit) - 0xD800) << 10) + (low - 0xDC00);
                }
            }
        }
        if (!is_name_char(value, name.items.len == 0)) {
            name.deinit(parser.gpa);
            return null;
        }
        var buffer: [2]u16 = undefined;
        try name.appendSlice(parser.gpa, encode_utf16(value, &buffer));
    }
    if (name.items.len == 0 or !parser.eat('>')) {
        name.deinit(parser.gpa);
        return null;
    }
    const owned = try name.toOwnedSlice(parser.gpa);
    errdefer parser.gpa.free(owned);
    try parser.program.owned_names.append(parser.gpa, owned);
    assert(parser.program.owned_names.items.len > 0);
    return @intCast(parser.program.owned_names.items.len - 1);
}

//
// Whether a code point may start (first) or continue a group name: ID_Start, `$` or `_`, and
// after the first ID_Continue, ZWNJ or ZWJ.
//
pub fn is_name_char(value: u21, first: bool) bool {
    if (value == '$' or value == '_') {
        return true;
    }
    if (!first and (value == 0x200C or value == 0x200D)) {
        return true;
    }
    const property: []const u16 = if (first) std.unicode.utf8ToUtf16LeStringLiteral("ID_Start") else std.unicode.utf8ToUtf16LeStringLiteral("ID_Continue");
    const ranges = property_ranges(property, null).?;
    assert(ranges.len > 0);
    return ranges_contain(ranges, value);
}

//
// Whether a sorted list of property ranges holds a code point.
//
pub fn ranges_contain(ranges: []const unicode_properties.Range, value: u21) bool {
    assert(value <= 0x10FFFF);
    var low: usize = 0;
    var high: usize = ranges.len;
    while (low < high) {
        const middle = low + (high - low) / 2;
        if (ranges[middle].high < value) {
            low = middle + 1;
        } else if (ranges[middle].low > value) {
            high = middle;
        } else {
            return true;
        }
    }
    return false;
}

//
// A code point as one or two UTF-16 code units, written into buffer.
//
pub fn encode_utf16(value: u21, buffer: *[2]u16) []const u16 {
    assert(value <= 0x10FFFF);
    if (value < 0x10000) {
        buffer[0] = @intCast(value);
        return buffer[0..1];
    }
    const offset = value - 0x10000;
    buffer[0] = @intCast(0xD800 + (offset >> 10));
    buffer[1] = @intCast(0xDC00 + (offset & 0x3FF));
    return buffer[0..2];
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
        const owned = try parse_group_name(parser) orelse return parser.fail("Invalid named reference");
        return parser.add(.{ .named_backref = owned });
    }
    if (try parse_string_property_node(parser)) |node| {
        return node;
    }
    const first: u32 = @intCast(parser.program.ranges.items.len);
    if (try parse_class_escape(parser, false)) |single| {
        return parser.add(.{ .char = single });
    }
    const count: u32 = @intCast(parser.program.ranges.items.len - first);
    const span: Span = .{ .first = first, .count = count };
    return parser.add(.{ .class = .{ .ranges = span, .negate = false, .sorted = ranges_sorted(parser.program, span) } });
}

const digit_ranges = [_]Range{.{ .low = '0', .high = '9' }};
const word_ranges = [_]Range{
    .{ .low = '0', .high = '9' }, .{ .low = 'A', .high = 'Z' }, .{ .low = '_', .high = '_' },
    .{ .low = 'a', .high = 'z' },
};
// WordCharacters with the u or v flag and ignoreCase (22.2.2.9.4): also ſ (U+017F) and the
// Kelvin sign (U+212A), which case-fold to s and k, so \W leaves them out.
const folded_word_ranges = [_]Range{
    .{ .low = '0', .high = '9' }, .{ .low = 'A', .high = 'Z' }, .{ .low = '_', .high = '_' },
    .{ .low = 'a', .high = 'z' }, .{ .low = 0x17F, .high = 0x17F }, .{ .low = 0x212A, .high = 0x212A },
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
        'w', 'W' => {
            const set: []const Range = if (parser.unicode_mode() and parser.ignore_case()) &folded_word_ranges else &word_ranges;
            try append_set(parser, set, unit == 'W');
        },
        's', 'S' => try append_set(parser, &space_ranges, unit == 'S'),
        'p', 'P' => {
            if (!parser.unicode_mode()) {
                return try parse_character_escape(parser, unit, in_class);
            }
            try parse_property_escape(parser, unit == 'P');
        },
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
    return parse_unicode_escape_in(parser, parser.unicode_mode());
}

//
// parse_unicode_escape with the unicode mode given: group names read `\u{...}` and surrogate pair
// escapes in every mode.
//
pub fn parse_unicode_escape_in(parser: *Parser, unicode: bool) Error!?u21 {
    if (unicode and parser.peek() == '{') {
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
    if (unicode and high >= 0xD800 and high <= 0xDBFF and parser.peek() == '\\' and parser.peek_at(1) == 'u') {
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
    if (parser.program.flags.unicode_sets) {
        return parse_class_set_node(parser);
    }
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
    const span: Span = .{ .first = first, .count = count };
    return parser.add(.{ .class = .{ .ranges = span, .negate = negate, .sorted = ranges_sorted(parser.program, span) } });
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
// What the matcher still has to match after the current node succeeds: one step, and the index
// of the step after it. Steps are kept in the matcher's list instead of on the native stack, and
// a step never changes once it is there, so several choices can share one.
//
const Step = struct {
    kind: union(enum) {
        done,
        sequence: struct { node: u32, index: u32, backward: bool },
        close: struct { index: u32, start: u32, backward: bool },
        repeat: struct { node: u32, count: u32, start: u32, backward: bool },
        // Leaves a modifier group: the flags outside it.
        restore: Flags,
        // The end of a lookaround, whose entry is at this index of the backtracking stack.
        look: u32,
    },
    next: u32 = 0,
};

//
// An entry of the backtracking stack: something to put back, or a choice to take when what was
// tried last fails. A choice holds the step that follows its node and how many steps there were,
// since the steps added after it belong to what failed.
//
const Entry = union(enum) {
    capture: struct { index: u32, start: i64, end: i64 },
    flags: Flags,
    // Goes on with the steps after a greedy repeat.
    leave: struct { position: u32, next: u32, steps: u32 },
    // Matches one more iteration of a lazy repeat.
    iterate: struct { node: u32, count: u32, position: u32, next: u32, steps: u32, backward: bool },
    alternative: struct { node: u32, index: u32, position: u32, next: u32, steps: u32, backward: bool },
    // A repeat of a single character: how many characters past its minimum it can give back, or
    // how many it took when it is lazy.
    give_back: struct { count: u32, position: u32, start: u32, next: u32, steps: u32, backward: bool },
    take_more: struct { node: u32, count: u32, position: u32, next: u32, steps: u32, backward: bool },
    look: struct { negate: bool, position: u32, next: u32, steps: u32 },
};

pub const MatchError = error{StackOverflow};

//
// The matcher's state for one attempt.
//
pub const Matcher = struct {
    program: *const Program,
    input: []const u16,
    captures: []i64,
    // The flags in force at the node being matched: the program's, changed inside modifier
    // groups.
    flags: Flags,
    gpa: Allocator,
    stack: *MatchStack,

    pub fn unicode(matcher: *const Matcher) bool {
        return matcher.program.flags.unicode or matcher.program.flags.unicode_sets;
    }

    //
    // Adds a step before `next` and returns its index.
    //
    fn add_step(matcher: *Matcher, kind: @FieldType(Step, "kind"), next: u32) MatchError!u32 {
        const index: u32 = @intCast(matcher.stack.steps.items.len);
        try matcher.check_memory();
        matcher.stack.steps.append(matcher.gpa, .{ .kind = kind, .next = next }) catch return error.StackOverflow;
        return index;
    }

    fn push(matcher: *Matcher, entry: Entry) MatchError!void {
        try matcher.check_memory();
        matcher.stack.entries.append(matcher.gpa, entry) catch return error.StackOverflow;
    }

    fn check_memory(matcher: *const Matcher) MatchError!void {
        const stack = matcher.stack;
        if (stack.steps.items.len * @sizeOf(Step) + stack.entries.items.len * @sizeOf(Entry) > stack.largest) {
            return error.StackOverflow;
        }
    }

    fn step_count(matcher: *const Matcher) u32 {
        return @intCast(matcher.stack.steps.items.len);
    }

    //
    // Sets a capture, which backtracking puts back.
    //
    fn set_capture(matcher: *Matcher, index: u32, start: i64, end: i64) MatchError!void {
        const slots = matcher.captures[index * 2 ..][0..2];
        try matcher.push(.{ .capture = .{ .index = index, .start = slots[0], .end = slots[1] } });
        slots.* = .{ start, end };
    }
};

//
// The matcher's two lists, which a program keeps from one attempt to the next.
//
pub const MatchStack = struct {
    steps: std.ArrayList(Step) = .empty,
    entries: std.ArrayList(Entry) = .empty,
    // The most bytes the two lists may hold. V8 stops at 64 MiB of its more compact stack, which
    // is about three million iterations of (ab)*, and these lists take about 600 MiB for as many.
    largest: usize = 1 << 30,

    fn deinit(stack: *MatchStack, gpa: Allocator) void {
        stack.steps.deinit(gpa);
        stack.entries.deinit(gpa);
    }
};

//
// Where the matcher goes next: a node to match, a step to take, or back to the last choice.
//
const Next = union(enum) {
    node: struct { node: u32, position: u32, backward: bool, next: u32 },
    step: struct { step: u32, position: u32 },
    backtrack,
};

//
// Matches the program at one position. captures has 2 * capture_count slots; on success they
// hold the match (slot 0 and 1 the whole match), and the result is true. It takes no native
// stack for what it matches: like V8's, its backtracking stack is on the heap, and a match that
// needs more than that may hold is a StackOverflow.
//
pub fn match_at(program: *Program, input: []const u16, position: usize, captures: []i64) MatchError!bool {
    assert(captures.len == program.capture_count * 2);
    assert(input.len < std.math.maxInt(u32));
    @memset(captures, -1);
    program.match_stack.steps.clearRetainingCapacity();
    program.match_stack.entries.clearRetainingCapacity();
    var matcher: Matcher = .{
        .program = program,
        .input = input,
        .captures = captures,
        .flags = program.flags,
        .gpa = program.gpa.?,
        .stack = &program.match_stack,
    };
    const start = start_of(&matcher, program.root, position);
    if (!start.takes and !start.empty) {
        return false;
    }
    const done = try matcher.add_step(.done, 0);
    var next: Next = .{ .node = .{ .node = program.root, .position = @intCast(position), .backward = false, .next = done } };
    while (true) {
        switch (next) {
            .node => |at| next = try match_node(&matcher, at.node, at.position, at.backward, at.next),
            .step => |at| {
                if (matcher.stack.steps.items[at.step].kind == .done) {
                    captures[0] = @intCast(@min(position, at.position));
                    captures[1] = @intCast(@max(position, at.position));
                    return true;
                }
                next = try take_step(&matcher, at.step, at.position);
            },
            .backtrack => next = try backtrack(&matcher) orelse return false,
        }
    }
}

//
// Whether a node can match at a character, or can match without taking one. A match that starts
// at a position takes the character there or takes none, so match_at gives up at once where the
// pattern can do neither. V8 looks at the characters a match has to start with before it runs
// the pattern too, which keeps a lookbehind that goes back to the start of the text, such as
// (?<=^x*)y, from being tried at every position.
//
const Start = struct { takes: bool, empty: bool };

fn start_of(matcher: *Matcher, node: u32, position: usize) Start {
    const program = matcher.program;
    switch (program.nodes.items[node]) {
        .char, .any, .class => return .{ .takes = match_single(matcher, node, position, false) != null, .empty = false },
        .empty, .line_start, .line_end, .word_boundary, .backref, .named_backref, .look => {
            return .{ .takes = false, .empty = true };
        },
        .group => |group| return start_of(matcher, group.child, position),
        .sequence => |span| {
            for (program.children.items[span.first..][0..span.count]) |child| {
                const start = start_of(matcher, child, position);
                if (start.takes or !start.empty) {
                    return .{ .takes = start.takes, .empty = false };
                }
            }
            return .{ .takes = false, .empty = true };
        },
        .alternation => |span| {
            var any: Start = .{ .takes = false, .empty = false };
            for (program.children.items[span.first..][0..span.count]) |child| {
                const start = start_of(matcher, child, position);
                any.takes = any.takes or start.takes;
                any.empty = any.empty or start.empty;
            }
            return any;
        },
        .repeat => |repeat| {
            const start = start_of(matcher, repeat.child, position);
            return .{ .takes = start.takes, .empty = start.empty or repeat.min == 0 };
        },
        .modifiers => |modifiers| {
            const outer = matcher.flags;
            defer matcher.flags = outer;
            matcher.flags = apply_modifiers(outer, modifiers.add, modifiers.remove);
            return start_of(matcher, modifiers.child, position);
        },
    }
}

//
// The first position a search from `position` has to try. A pattern that can only match at the
// end of the input, and only so many code units of it, is not tried before those, as in V8
// (RegExpTree's IsAnchoredAtEnd and max_match).
//
pub fn first_position(program: *const Program, input: []const u16, position: usize) usize {
    if (program.flags.sticky or !is_anchored_at_end(program, program.root, program.flags)) {
        return position;
    }
    const longest = longest_match(program, program.root);
    if (longest >= largest_back_search or longest >= input.len) {
        return position;
    }
    return @max(position, input.len - longest);
}

const largest_back_search = 1024;

fn is_anchored_at_end(program: *const Program, node: u32, flags: Flags) bool {
    switch (program.nodes.items[node]) {
        .line_end => return !flags.multiline,
        .group => |group| return is_anchored_at_end(program, group.child, flags),
        .modifiers => |modifiers| {
            return is_anchored_at_end(program, modifiers.child, apply_modifiers(flags, modifiers.add, modifiers.remove));
        },
        .sequence => |span| {
            var index = span.count;
            while (index > 0) {
                index -= 1;
                const child = program.children.items[span.first + index];
                if (is_anchored_at_end(program, child, flags)) {
                    return true;
                }
                if (longest_match(program, child) > 0) {
                    return false;
                }
            }
            return false;
        },
        .alternation => |span| {
            for (program.children.items[span.first..][0..span.count]) |child| {
                if (!is_anchored_at_end(program, child, flags)) {
                    return false;
                }
            }
            return true;
        },
        else => return false,
    }
}

//
// The most code units a node can match, or `infinity`.
//
fn longest_match(program: *const Program, node: u32) u32 {
    switch (program.nodes.items[node]) {
        .char, .any, .class => return if (program.flags.unicode or program.flags.unicode_sets) 2 else 1,
        .empty, .line_start, .line_end, .word_boundary, .look => return 0,
        .backref, .named_backref => return infinity,
        .group => |group| return longest_match(program, group.child),
        .modifiers => |modifiers| return longest_match(program, modifiers.child),
        .sequence => |span| {
            var total: u32 = 0;
            for (program.children.items[span.first..][0..span.count]) |child| {
                total +|= longest_match(program, child);
            }
            return total;
        },
        .alternation => |span| {
            var longest: u32 = 0;
            for (program.children.items[span.first..][0..span.count]) |child| {
                longest = @max(longest, longest_match(program, child));
            }
            return longest;
        },
        .repeat => |repeat| return longest_match(program, repeat.child) *| repeat.max,
    }
}

//
// Takes a step at a position, which the node before it reached.
//
fn take_step(matcher: *Matcher, index: u32, position: u32) MatchError!Next {
    const step = matcher.stack.steps.items[index];
    switch (step.kind) {
        .done => unreachable,
        .sequence => |state| return match_sequence(matcher, state.node, state.index, position, state.backward, step.next),
        .close => |state| {
            if (state.backward) {
                try matcher.set_capture(state.index, position, state.start);
            } else {
                try matcher.set_capture(state.index, state.start, position);
            }
        },
        .repeat => |state| {
            const repeat = matcher.program.nodes.items[state.node].repeat;
            if (position == state.start and state.count > repeat.min) {
                return .backtrack;
            }
            return match_repeat(matcher, state.node, state.count, position, state.backward, step.next);
        },
        .restore => |outer| {
            try matcher.push(.{ .flags = matcher.flags });
            matcher.flags = outer;
        },
        .look => |entry_index| return leave_look(matcher, entry_index),
    }
    return .{ .step = .{ .step = step.next, .position = position } };
}

//
// Goes back to the last choice, putting back the captures and flags set since, and takes its
// next way on. Null when no choice is left.
//
fn backtrack(matcher: *Matcher) MatchError!?Next {
    const stack = matcher.stack;
    while (stack.entries.pop()) |entry| {
        switch (entry) {
            .capture => |saved| matcher.captures[saved.index * 2 ..][0..2].* = .{ saved.start, saved.end },
            .flags => |flags| matcher.flags = flags,
            .leave => |choice| {
                stack.steps.shrinkRetainingCapacity(choice.steps);
                return .{ .step = .{ .step = choice.next, .position = choice.position } };
            },
            .iterate => |choice| {
                stack.steps.shrinkRetainingCapacity(choice.steps);
                return try match_iteration(matcher, choice.node, choice.count, choice.position, choice.backward, choice.next);
            },
            .alternative => |choice| {
                stack.steps.shrinkRetainingCapacity(choice.steps);
                return try match_alternative(matcher, choice.node, choice.index, choice.position, choice.backward, choice.next);
            },
            .give_back => |choice| {
                stack.steps.shrinkRetainingCapacity(choice.steps);
                var given = choice;
                given.count -= 1;
                given.position = single_step_back(matcher, choice.position, choice.start, choice.backward);
                if (given.count > 0) {
                    try matcher.push(.{ .give_back = given });
                }
                return .{ .step = .{ .step = choice.next, .position = given.position } };
            },
            .take_more => |choice| {
                stack.steps.shrinkRetainingCapacity(choice.steps);
                const repeat = matcher.program.nodes.items[choice.node].repeat;
                const length = match_single(matcher, repeat.child, choice.position, choice.backward) orelse continue;
                var taken = choice;
                taken.count += 1;
                taken.position = @intCast(advance(choice.position, length, choice.backward));
                if (taken.count < repeat.max) {
                    try matcher.push(.{ .take_more = taken });
                }
                return .{ .step = .{ .step = choice.next, .position = taken.position } };
            },
            .look => |look| {
                // What the lookaround looks for is not there.
                if (look.negate) {
                    stack.steps.shrinkRetainingCapacity(look.steps);
                    return .{ .step = .{ .step = look.next, .position = look.position } };
                }
            },
        }
    }
    return null;
}

//
// Ends a lookaround whose node matched. Its choices are dropped, since a lookaround is not tried
// again, and the captures it set stay, with what puts them back. A negated one fails instead,
// after everything it did is undone.
//
fn leave_look(matcher: *Matcher, entry_index: u32) Next {
    const stack = matcher.stack;
    const look = stack.entries.items[entry_index].look;
    if (look.negate) {
        while (stack.entries.items.len > entry_index) {
            switch (stack.entries.pop().?) {
                .capture => |saved| matcher.captures[saved.index * 2 ..][0..2].* = .{ saved.start, saved.end },
                .flags => |flags| matcher.flags = flags,
                else => {},
            }
        }
        return .backtrack;
    }
    var kept: usize = entry_index;
    for (stack.entries.items[entry_index + 1 ..]) |entry| {
        if (entry == .capture or entry == .flags) {
            stack.entries.items[kept] = entry;
            kept += 1;
        }
    }
    stack.entries.shrinkRetainingCapacity(kept);
    stack.steps.shrinkRetainingCapacity(look.steps);
    return .{ .step = .{ .step = look.next, .position = look.position } };
}

//
// Matches the children of a sequence from `index` on: the last one is followed by what follows
// the sequence.
//
fn match_sequence(matcher: *Matcher, node: u32, index: u32, position: u32, backward: bool, next: u32) MatchError!Next {
    const span = matcher.program.nodes.items[node].sequence;
    if (index == span.count) {
        return .{ .step = .{ .step = next, .position = position } };
    }
    const child = matcher.program.children.items[span.first + if (backward) span.count - 1 - index else index];
    const after = if (index + 1 == span.count)
        next
    else
        try matcher.add_step(.{ .sequence = .{ .node = node, .index = index + 1, .backward = backward } }, next);
    return .{ .node = .{ .node = child, .position = position, .backward = backward, .next = after } };
}

fn match_alternative(matcher: *Matcher, node: u32, index: u32, position: u32, backward: bool, next: u32) MatchError!Next {
    const span = matcher.program.nodes.items[node].alternation;
    if (index + 1 < span.count) {
        try matcher.push(.{ .alternative = .{
            .node = node,
            .index = index + 1,
            .position = position,
            .next = next,
            .steps = matcher.step_count(),
            .backward = backward,
        } });
    }
    return .{ .node = .{
        .node = matcher.program.children.items[span.first + index],
        .position = position,
        .backward = backward,
        .next = next,
    } };
}

//
// Goes on with a repeat after `count` iterations: another one or what follows, whichever it
// prefers, with the other as the choice to come back to.
//
fn match_repeat(matcher: *Matcher, node: u32, count: u32, position: u32, backward: bool, next: u32) MatchError!Next {
    const repeat = matcher.program.nodes.items[node].repeat;
    if (count < repeat.min) {
        return match_iteration(matcher, node, count, position, backward, next);
    }
    if (count >= repeat.max) {
        return .{ .step = .{ .step = next, .position = position } };
    }
    if (repeat.greedy) {
        try matcher.push(.{ .leave = .{ .position = position, .next = next, .steps = matcher.step_count() } });
        return match_iteration(matcher, node, count, position, backward, next);
    }
    try matcher.push(.{ .iterate = .{
        .node = node,
        .count = count,
        .position = position,
        .next = next,
        .steps = matcher.step_count(),
        .backward = backward,
    } });
    return .{ .step = .{ .step = next, .position = position } };
}

//
// Starts an iteration of a repeat, in which none of the groups inside it has matched yet.
//
fn match_iteration(matcher: *Matcher, node: u32, count: u32, position: u32, backward: bool, next: u32) MatchError!Next {
    const repeat = matcher.program.nodes.items[node].repeat;
    for (repeat.captures.first..repeat.captures.first + repeat.captures.count) |index| {
        if (matcher.captures[index * 2] >= 0) {
            try matcher.set_capture(@intCast(index), -1, -1);
        }
    }
    const after = try matcher.add_step(.{ .repeat = .{ .node = node, .count = count + 1, .start = position, .backward = backward } }, next);
    return .{ .node = .{ .node = repeat.child, .position = position, .backward = backward, .next = after } };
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
    if (!matcher.flags.ignore_case) {
        return value;
    }
    return unicode_case.canonicalize(value, matcher.unicode());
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

pub fn class_contains(matcher: *const Matcher, ranges: Span, sorted: bool, value: u21) bool {
    const list = matcher.program.ranges.items[ranges.first..][0..ranges.count];
    if (class_ranges_contain(list, sorted, value)) {
        return true;
    }
    if (!matcher.flags.ignore_case) {
        return false;
    }
    const folded = canonicalize(matcher, value);
    if (folded != value and class_ranges_contain(list, sorted, folded) and canonicalize(matcher, folded) == folded) {
        return true;
    }
    for (unicode_case.variants_of(folded, matcher.unicode()).slice()) |variant| {
        if (class_ranges_contain(list, sorted, variant)) {
            return true;
        }
    }
    return false;
}

fn class_ranges_contain(list: []const Range, sorted: bool, value: u21) bool {
    if (!sorted) {
        for (list) |range| {
            if (value >= range.low and value <= range.high) {
                return true;
            }
        }
        return false;
    }
    // Ranges in order and apart: the last range starting at or below the value is the only one
    // that can hold it.
    var low: usize = 0;
    var high: usize = list.len;
    while (low < high) {
        const middle = low + (high - low) / 2;
        if (list[middle].low <= value) {
            low = middle + 1;
        } else {
            high = middle;
        }
    }
    return low > 0 and value <= list[low - 1].high;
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
    return matcher.unicode() and matcher.flags.ignore_case and (unit == 0x17F or unit == 0x212A);
}

//
// Matches the text capture `index` holds at `position`, as a backreference does: an empty
// match when the capture took no part, else the same text, case-folded under the i flag.
//
fn match_backref(matcher: *Matcher, index: u32, position: u32, backward: bool, next: u32) Next {
    assert(index < matcher.program.capture_count);
    assert(position <= matcher.input.len);
    const start = matcher.captures[index * 2];
    const end = matcher.captures[index * 2 + 1];
    if (start < 0 or end < 0) {
        return .{ .step = .{ .step = next, .position = position } };
    }
    const length: u32 = @intCast(end - start);
    const captured = matcher.input[@intCast(start)..@intCast(end)];
    var from = position;
    if (backward) {
        if (position < length) {
            return .backtrack;
        }
        from = position - length;
    } else if (position + length > matcher.input.len) {
        return .backtrack;
    }
    for (captured, matcher.input[from..][0..length]) |left, right| {
        if (canonicalize(matcher, left) != canonicalize(matcher, right)) {
            return .backtrack;
        }
    }
    return .{ .step = .{ .step = next, .position = @intCast(advance(position, length, backward)) } };
}

//
// Matches a node at a position, with `next` as the step that follows it.
//
fn match_node(matcher: *Matcher, node: u32, position: u32, backward: bool, next: u32) MatchError!Next {
    const program = matcher.program;
    const follow: Next = .{ .step = .{ .step = next, .position = position } };
    switch (program.nodes.items[node]) {
        .empty => return follow,
        .char, .any, .class => {
            const length = match_single(matcher, node, position, backward) orelse return .backtrack;
            return .{ .step = .{ .step = next, .position = @intCast(advance(position, length, backward)) } };
        },
        .line_start => {
            const matched = position == 0 or (matcher.flags.multiline and is_line_terminator(matcher.input[position - 1]));
            return if (matched) follow else .backtrack;
        },
        .line_end => {
            const matched = position == matcher.input.len or
                (matcher.flags.multiline and is_line_terminator(matcher.input[position]));
            return if (matched) follow else .backtrack;
        },
        .word_boundary => |word| {
            const before = position > 0 and is_word_char(matcher, position - 1);
            const after = is_word_char(matcher, position);
            return if ((before != after) == word) follow else .backtrack;
        },
        .group => |group| {
            const close = try matcher.add_step(.{ .close = .{ .index = group.index, .start = position, .backward = backward } }, next);
            return .{ .node = .{ .node = group.child, .position = position, .backward = backward, .next = close } };
        },
        .sequence => return match_sequence(matcher, node, 0, position, backward, next),
        .alternation => |span| {
            if (span.count == 0) {
                return .backtrack;
            }
            return match_alternative(matcher, node, 0, position, backward, next);
        },
        .repeat => |repeat| {
            if (is_single(program.nodes.items[repeat.child])) {
                return repeat_single(matcher, node, position, backward, next);
            }
            return match_repeat(matcher, node, 0, position, backward, next);
        },
        .backref => |index| return match_backref(matcher, index, position, backward, next),
        .named_backref => |owned| {
            const index = matched_group_index(program, program.owned_names.items[owned], matcher.captures);
            return match_backref(matcher, index, position, backward, next);
        },
        .look => |look| {
            const entry_index: u32 = @intCast(matcher.stack.entries.items.len);
            try matcher.push(.{ .look = .{ .negate = look.negate, .position = position, .next = next, .steps = matcher.step_count() } });
            const end = try matcher.add_step(.{ .look = entry_index }, 0);
            return .{ .node = .{ .node = look.child, .position = position, .backward = look.behind, .next = end } };
        },
        .modifiers => |modifiers| {
            const outer = matcher.flags;
            try matcher.push(.{ .flags = outer });
            matcher.flags = apply_modifiers(outer, modifiers.add, modifiers.remove);
            const leave = try matcher.add_step(.{ .restore = outer }, next);
            return .{ .node = .{ .node = modifiers.child, .position = position, .backward = backward, .next = leave } };
        },
    }
}

//
// Whether a node matches exactly one character: a char, any or class node.
//
pub fn is_single(node: Node) bool {
    return switch (node) {
        .char, .any, .class => true,
        else => false,
    };
}

//
// Matches a char, any or class node at a position: the length in code units of the character
// it matched, or null if it doesn't match there.
//
pub fn match_single(matcher: *const Matcher, node: u32, position: usize, backward: bool) ?usize {
    const program = matcher.program;
    assert(node < program.nodes.items.len);
    assert(is_single(program.nodes.items[node]));
    const read = read_char(matcher, position, backward) orelse return null;
    const matched = switch (program.nodes.items[node]) {
        .char => |expected| canonicalize(matcher, read.value) == canonicalize(matcher, expected),
        .any => matcher.flags.dot_all or !is_line_terminator(read.value),
        .class => |class| class_contains(matcher, class.ranges, class.sorted, read.value) != class.negate,
        else => unreachable,
    };
    if (!matched) {
        return null;
    }
    return read.length;
}

//
// A repeat whose child matches one character, such as \p{L}+ or .*: it takes as many characters
// as it may and gives them back one at a time (greedy), or takes one more each time what follows
// fails (lazy). One entry of the backtracking stack holds all of its characters.
//
fn repeat_single(matcher: *Matcher, node: u32, position: u32, backward: bool, next: u32) MatchError!Next {
    const repeat = matcher.program.nodes.items[node].repeat;
    assert(is_single(matcher.program.nodes.items[repeat.child]));
    assert(repeat.min <= repeat.max);
    var count: u32 = 0;
    var current = position;
    while (count < repeat.min or (repeat.greedy and count < repeat.max)) {
        const length = match_single(matcher, repeat.child, current, backward) orelse break;
        current = @intCast(advance(current, length, backward));
        count += 1;
    }
    if (count < repeat.min) {
        return .backtrack;
    }
    if (repeat.greedy and count > repeat.min) {
        try matcher.push(.{ .give_back = .{
            .count = count - repeat.min,
            .position = current,
            .start = position,
            .next = next,
            .steps = matcher.step_count(),
            .backward = backward,
        } });
    } else if (!repeat.greedy and count < repeat.max) {
        try matcher.push(.{ .take_more = .{
            .node = node,
            .count = count,
            .position = current,
            .next = next,
            .steps = matcher.step_count(),
            .backward = backward,
        } });
    }
    return .{ .step = .{ .step = next, .position = current } };
}

//
// Gives back the last character a single-character repeat took. Read in the other direction, a
// lone surrogate taken first could pair with the unit before the start, so the result stops at
// the start.
//
fn single_step_back(matcher: *const Matcher, current: u32, start: u32, backward: bool) u32 {
    assert(current != start);
    const read = read_char(matcher, current, !backward).?;
    const back: u32 = @intCast(advance(current, read.length, !backward));
    assert(read.length <= 2);
    return if (backward) @min(back, start) else @max(back, start);
}

//
// The flags inside a modifier group: the outer flags with add turned on and remove turned off.
//
pub fn apply_modifiers(outer: Flags, add: Modifiers, remove: Modifiers) Flags {
    var inner = outer;
    inner.ignore_case = (outer.ignore_case or add.ignore_case) and !remove.ignore_case;
    inner.multiline = (outer.multiline or add.multiline) and !remove.multiline;
    inner.dot_all = (outer.dot_all or add.dot_all) and !remove.dot_all;
    return inner;
}

pub fn advance(position: usize, length: usize, backward: bool) usize {
    if (backward) {
        return position - length;
    }
    return position + length;
}

//
// Unicode property escapes \p{...} and \P{...} (22.2.2.9 UnicodeMatchProperty and
// UnicodeMatchPropertyValue): the tables come from unicode-properties.zig.
//
const unicode_properties = @import("unicode-properties.zig");

fn find_entry(entries: []const unicode_properties.Entry, name: []const u16) ?[]const unicode_properties.Range {
    outer: for (entries) |entry| {
        if (entry.name.len != name.len) {
            continue;
        }
        for (entry.name, name) |letter, unit| {
            if (letter != unit) {
                continue :outer;
            }
        }
        return unicode_properties.tables[entry.table];
    }
    return null;
}

fn units_equal(units: []const u16, comptime text: []const u8) bool {
    if (units.len != text.len) {
        return false;
    }
    for (units, text) |unit, letter| {
        if (unit != letter) {
            return false;
        }
    }
    return true;
}

//
// The ranges of \p{name} or \p{name=value}, or null when the spec does not allow them.
//
pub fn property_ranges(name: []const u16, value: ?[]const u16) ?[]const unicode_properties.Range {
    if (value) |text| {
        if (units_equal(name, "General_Category") or units_equal(name, "gc")) {
            return find_entry(&unicode_properties.general_categories, text);
        }
        if (units_equal(name, "Script") or units_equal(name, "sc")) {
            return find_entry(&unicode_properties.scripts, text);
        }
        if (units_equal(name, "Script_Extensions") or units_equal(name, "scx")) {
            return find_entry(&unicode_properties.script_extensions, text);
        }
        return null;
    }
    return find_entry(&unicode_properties.general_categories, name) orelse
        find_entry(&unicode_properties.binary_properties, name);
}

//
// Parses {name} or {name=value} after \p or \P and appends the property's ranges.
//
pub fn parse_property_escape(parser: *Parser, negate: bool) Error!void {
    if (!parser.eat('{')) {
        return parser.fail("Invalid property name");
    }
    const start = parser.position;
    var equals: ?usize = null;
    while (parser.peek()) |unit| {
        if (unit == '}') {
            break;
        }
        if (unit == '=' and equals == null) {
            equals = parser.position;
        } else if (!(unit == '_' or (unit >= 'a' and unit <= 'z') or (unit >= 'A' and unit <= 'Z') or (unit >= '0' and unit <= '9'))) {
            return parser.fail("Invalid property name");
        }
        parser.position += 1;
    }
    if (!parser.eat('}')) {
        return parser.fail("Invalid property name");
    }
    const end = parser.position - 1;
    const name = parser.pattern[start .. equals orelse end];
    const value: ?[]const u16 = if (equals) |at| parser.pattern[at + 1 .. end] else null;
    const found = property_ranges(name, value) orelse return parser.fail("Invalid property name");
    var next: u21 = 0;
    for (found) |range| {
        if (!negate) {
            try parser.program.ranges.append(parser.gpa, .{ .low = range.low, .high = range.high });
        } else if (range.low > next) {
            try parser.program.ranges.append(parser.gpa, .{ .low = next, .high = range.low - 1 });
        }
        next = range.high +| 1;
    }
    if (negate and next <= 0x10FFFF) {
        try parser.program.ranges.append(parser.gpa, .{ .low = next, .high = 0x10FFFF });
    }
}

//
// v-flag classes (22.2.2.9 ClassSetExpression): a set of code points and strings, with nested
// classes, union, intersection (&&), subtraction (--) and \q{...} string literals.
//
pub const ClassSet = struct {
    ranges: std.ArrayList(Range) = .empty,
    strings: std.ArrayList([]u21) = .empty,

    pub fn deinit(set: *ClassSet, gpa: Allocator) void {
        set.ranges.deinit(gpa);
        for (set.strings.items) |string| {
            gpa.free(string);
        }
        set.strings.deinit(gpa);
    }

    fn has_string(set: *const ClassSet, string: []const u21) bool {
        for (set.strings.items) |item| {
            if (std.mem.eql(u21, item, string)) {
                return true;
            }
        }
        return false;
    }

    // Adds a string; a one-character string is a code point.
    pub fn add_string(set: *ClassSet, gpa: Allocator, string: []const u21) Error!void {
        if (string.len == 1) {
            try set.ranges.append(gpa, .{ .low = string[0], .high = string[0] });
            return;
        }
        if (set.has_string(string)) {
            return;
        }
        try set.strings.append(gpa, try gpa.dupe(u21, string));
    }
};

fn range_less(_: void, a: Range, b: Range) bool {
    return a.low < b.low;
}

//
// Returns whether the ranges of `span` are in order and apart, each starting after the one
// before it ends, so class_contains may search them by halves.
//
pub fn ranges_sorted(program: *const Program, span: Span) bool {
    const list = program.ranges.items[span.first..][0..span.count];
    var index: usize = 1;
    while (index < list.len) : (index += 1) {
        if (list[index].low <= list[index - 1].high) return false;
    }
    return true;
}

//
// Sorts and merges ranges in place.
//
pub fn normalize_ranges(ranges: *std.ArrayList(Range)) void {
    std.mem.sort(Range, ranges.items, {}, range_less);
    var count: usize = 0;
    for (ranges.items) |range| {
        if (count > 0 and ranges.items[count - 1].high +| 1 >= range.low) {
            ranges.items[count - 1].high = @max(ranges.items[count - 1].high, range.high);
        } else {
            ranges.items[count] = range;
            count += 1;
        }
    }
    ranges.shrinkRetainingCapacity(count);
}

//
// The ranges of a set intersected with other's (both normalized), or with its complement.
//
fn combine_ranges(gpa: Allocator, left: []const Range, right: []const Range, subtract: bool) Error!std.ArrayList(Range) {
    var result: std.ArrayList(Range) = .empty;
    errdefer result.deinit(gpa);
    for (left) |range| {
        var low = range.low;
        for (right) |other| {
            if (other.high < low or other.low > range.high) {
                continue;
            }
            if (subtract) {
                if (other.low > low) {
                    try result.append(gpa, .{ .low = low, .high = other.low - 1 });
                }
                if (other.high >= range.high) {
                    low = range.high;
                    break;
                }
                low = other.high + 1;
            } else {
                try result.append(gpa, .{ .low = @max(low, other.low), .high = @min(range.high, other.high) });
            }
        } else {
            if (subtract) {
                try result.append(gpa, .{ .low = low, .high = range.high });
            }
            continue;
        }
    }
    return result;
}

fn apply_operation(gpa: Allocator, left: *ClassSet, right: *ClassSet, subtract: bool) Error!void {
    normalize_ranges(&left.ranges);
    normalize_ranges(&right.ranges);
    const ranges = try combine_ranges(gpa, left.ranges.items, right.ranges.items, subtract);
    left.ranges.deinit(gpa);
    left.ranges = ranges;
    var kept: usize = 0;
    for (left.strings.items) |string| {
        if (right.has_string(string) != subtract) {
            left.strings.items[kept] = string;
            kept += 1;
        } else {
            gpa.free(string);
        }
    }
    left.strings.shrinkRetainingCapacity(kept);
}

fn complement_ranges(parser: *Parser, set: *ClassSet) Error!void {
    if (set.strings.items.len > 0) {
        return parser.fail("Negated character class may contain strings");
    }
    normalize_ranges(&set.ranges);
    var all: std.ArrayList(Range) = .empty;
    defer all.deinit(parser.gpa);
    try all.append(parser.gpa, .{ .low = 0, .high = 0x10FFFF });
    const result = try combine_ranges(parser.gpa, all.items, set.ranges.items, true);
    set.ranges.deinit(parser.gpa);
    set.ranges = result;
}

//
// Parses a v-flag class at '[' into a node: a class node, or an alternation of its strings
// (longest first) and a class node.
//
pub fn parse_class_set_node(parser: *Parser) Error!u32 {
    var set: ClassSet = .{};
    defer set.deinit(parser.gpa);
    _ = try parse_class_set(parser, &set);
    return class_set_node(parser, &set);
}

//
// \p{name} of a property of strings (v flag only), at the 'p': its node, or null for any
// other escape (the position is then unchanged).
//
pub fn parse_string_property_node(parser: *Parser) Error!?u32 {
    var set: ClassSet = .{};
    defer set.deinit(parser.gpa);
    if (!try parse_string_property(parser, &set)) {
        return null;
    }
    return try class_set_node(parser, &set);
}

//
// Adds \p{name} of a property of strings to set when the pattern at the position (the letter
// after the backslash) is one and the v flag is set; returns whether it did.
//
pub fn parse_string_property(parser: *Parser, set: *ClassSet) Error!bool {
    if (!parser.program.flags.unicode_sets or parser.peek() != 'p' or parser.peek_at(1) != '{') {
        return false;
    }
    const start = parser.position + 2;
    var end = start;
    while (end < parser.pattern.len and parser.pattern[end] != '}') : (end += 1) {}
    const name = parser.pattern[start..end];
    for (unicode_properties.string_properties) |property| {
        if (name.len == property.name.len and ascii_equal(name, property.name)) {
            for (unicode_properties.tables[property.table]) |range| {
                try set.ranges.append(parser.gpa, .{ .low = range.low, .high = range.high });
            }
            for (property.strings) |string| {
                try set.add_string(parser.gpa, string);
            }
            parser.position = end + 1;
            return true;
        }
    }
    return false;
}

fn ascii_equal(units: []const u16, text: []const u8) bool {
    for (units, text) |unit, letter| {
        if (unit != letter) {
            return false;
        }
    }
    return true;
}

//
// The node of a class set: a class node, or an alternation of its strings (longest first),
// the class node and the empty string when it is a member.
//
pub fn class_set_node(parser: *Parser, set: *ClassSet) Error!u32 {
    const negate = false;
    normalize_ranges(&set.ranges);
    const first: u32 = @intCast(parser.program.ranges.items.len);
    try parser.program.ranges.appendSlice(parser.gpa, set.ranges.items);
    const class = try parser.add(.{ .class = .{
        .ranges = .{ .first = first, .count = @intCast(set.ranges.items.len) },
        .negate = negate,
        .sorted = true,
    } });
    if (set.strings.items.len == 0) {
        return class;
    }
    std.mem.sort([]u21, set.strings.items, {}, struct {
        fn longer(_: void, a: []u21, b: []u21) bool {
            return a.len > b.len;
        }
    }.longer);
    var alternatives: std.ArrayList(u32) = .empty;
    defer alternatives.deinit(parser.gpa);
    for (set.strings.items) |string| {
        if (string.len == 0) {
            continue;
        }
        var chars: std.ArrayList(u32) = .empty;
        defer chars.deinit(parser.gpa);
        for (string) |value| {
            try chars.append(parser.gpa, try parser.add(.{ .char = value }));
        }
        const at: u32 = @intCast(parser.program.children.items.len);
        try parser.program.children.appendSlice(parser.gpa, chars.items);
        try alternatives.append(parser.gpa, try parser.add(.{ .sequence = .{ .first = at, .count = @intCast(chars.items.len) } }));
    }
    try alternatives.append(parser.gpa, class);
    for (set.strings.items) |string| {
        if (string.len == 0) {
            try alternatives.append(parser.gpa, try parser.add(.empty));
            break;
        }
    }
    const at: u32 = @intCast(parser.program.children.items.len);
    try parser.program.children.appendSlice(parser.gpa, alternatives.items);
    return parser.add(.{ .alternation = .{ .first = at, .count = @intCast(alternatives.items.len) } });
}

//
// Parses [ClassContents] at '[' into set, complemented when negated; returns false (the class
// node never needs its negate flag).
//
pub fn parse_class_set(parser: *Parser, set: *ClassSet) Error!bool {
    parser.position += 1;
    const negate = parser.eat('^');
    if (parser.eat(']')) {
        return negate;
    }
    try parse_class_set_operand(parser, set, true);
    const operator: ?u16 = blk: {
        const unit = parser.peek() orelse break :blk null;
        if ((unit == '&' or unit == '-') and parser.peek_at(1) == unit) {
            break :blk unit;
        }
        break :blk null;
    };
    while (true) {
        const unit = parser.peek() orelse return parser.fail("Unterminated character class");
        if (unit == ']') {
            parser.position += 1;
            break;
        }
        if (operator) |op| {
            if (unit != op or parser.peek_at(1) != op) {
                return parser.fail("Invalid set operation in character class");
            }
            parser.position += 2;
            var right: ClassSet = .{};
            defer right.deinit(parser.gpa);
            try parse_class_set_operand(parser, &right, false);
            try apply_operation(parser.gpa, set, &right, op == '-');
        } else {
            if ((unit == '&' or unit == '-') and parser.peek_at(1) == unit) {
                return parser.fail("Invalid set operation in character class");
            }
            try parse_class_set_operand(parser, set, true);
        }
    }
    if (negate) {
        try complement_ranges(parser, set);
    }
    return false;
}

//
// Parses one operand (a nested class, \q{...}, an escape, a character or, when ranges is
// set, a range a-b) and adds it to set.
//
fn parse_class_set_operand(parser: *Parser, set: *ClassSet, ranges: bool) Error!void {
    const unit = parser.peek() orelse return parser.fail("Unterminated character class");
    if (unit == '[') {
        var nested: ClassSet = .{};
        defer nested.deinit(parser.gpa);
        _ = try parse_class_set(parser, &nested);
        try set.ranges.appendSlice(parser.gpa, nested.ranges.items);
        for (nested.strings.items) |string| {
            try set.add_string(parser.gpa, string);
        }
        return;
    }
    if (unit == '\\' and parser.peek_at(1) == 'q') {
        parser.position += 2;
        if (!parser.eat('{')) {
            return parser.fail("Invalid escape");
        }
        var string: std.ArrayList(u21) = .empty;
        defer string.deinit(parser.gpa);
        while (true) {
            const next = parser.peek() orelse return parser.fail("Invalid escape");
            if (next == '}' or next == '|') {
                parser.position += 1;
                try set.add_string(parser.gpa, string.items);
                string.clearRetainingCapacity();
                if (next == '}') {
                    break;
                }
                continue;
            }
            if (next == '\\') {
                parser.position += 1;
                const escaped = parser.peek() orelse return parser.fail("Invalid escape");
                parser.position += 1;
                try string.append(parser.gpa, try parse_character_escape(parser, escaped, true));
                continue;
            }
            try string.append(parser.gpa, read_pattern_char(parser));
        }
        return;
    }
    const low = try class_set_atom(parser, set);
    const single = low orelse return;
    if (ranges and parser.peek() == '-' and parser.peek_at(1) != '-') {
        parser.position += 1;
        const high = (try class_set_atom(parser, set)) orelse return parser.fail("Invalid character class");
        if (single > high) {
            return parser.fail("Range out of order in character class");
        }
        try set.ranges.append(parser.gpa, .{ .low = single, .high = high });
        return;
    }
    try set.ranges.append(parser.gpa, .{ .low = single, .high = single });
}

//
// Reads one character, or adds a class escape's ranges to set and returns null.
//
fn class_set_atom(parser: *Parser, set: *ClassSet) Error!?u21 {
    const unit = parser.peek() orelse return parser.fail("Unterminated character class");
    if (unit != '\\') {
        if (unit == '(' or unit == ')' or unit == '{' or unit == '}' or unit == '/' or unit == '|' or unit == '[' or unit == ']' or unit == '-') {
            return parser.fail("Invalid character in character class");
        }
        return read_pattern_char(parser);
    }
    parser.position += 1;
    if (try parse_string_property(parser, set)) {
        return null;
    }
    const mark = parser.program.ranges.items.len;
    const single = try parse_class_escape(parser, true);
    if (single == null) {
        try set.ranges.appendSlice(parser.gpa, parser.program.ranges.items[mark..]);
        parser.program.ranges.shrinkRetainingCapacity(mark);
    }
    return single;
}

test {
    _ = @import("regexp-engine.test.zig");
}
