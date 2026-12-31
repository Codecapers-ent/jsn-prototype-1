//
// Checks a regular expression literal's pattern and flags for the early errors of ECMA-262 2025
// clause 22.2.1, in the `u` and `v` modes and, without them, in the grammar of Annex B.1.2 that
// web hosts use: quantifiers with nothing to repeat or numbers out of order, class ranges out of
// order, bad escapes, group names that are invalid, repeated where both groups might take part,
// or referenced but never defined, modifiers, and property escapes with unknown names or values.
// The pattern is read as code points in the Unicode modes and as UTF-16 code units outside them.
//

const std = @import("std");
const stack_guard = @import("stack-guard.zig");
const unicode_identifiers = @import("unicode-identifiers.zig");

const Allocator = std.mem.Allocator;
const assert = std.debug.assert;

//
// Why a pattern is invalid.
//
pub const Problem = struct {
    message: []const u8,
};

//
// What a class operand in the `v` mode can hold: nothing read, single characters, or strings.
//
pub const SetResult = enum { none, characters, strings };

//
// One choice taken on the way to a group: the disjunction, by number, and its alternative.
//
pub const Branch = struct {
    disjunction: u32,
    alternative: u32,
};

//
// A named capturing group: its name, as code points, and the branches that lead to it.
//
pub const GroupName = struct {
    name: []const u21,
    branches: []const Branch,
};

//
// The state of one pass over a pattern.
//
pub const Validator = struct {
    arena: Allocator,
    units: []const u21,
    position: usize = 0,
    unicode_mode: bool,
    sets_mode: bool,
    named_groups_mode: bool,
    capturing_groups: u32 = 0,
    largest_back_reference: u64 = 0,
    group_names: std.ArrayList(GroupName) = .empty,
    referenced_names: std.ArrayList([]const u21) = .empty,
    branches: std.ArrayList(Branch) = .empty,
    disjunctions: u32 = 0,
    last_value: i64 = 0,
    problem: ?[]const u8 = null,
};

pub const Failure = error{ Invalid, OutOfMemory };

//
// Checks the regular expression literal `literal`, from its opening `/` through its flags, and
// returns why it is invalid, or null when it is valid. `gpa` holds the work space while it runs.
//
pub fn check_literal(gpa: Allocator, literal: []const u8) Allocator.Error!?Problem {
    assert(literal.len >= 2 and literal[0] == '/');
    const end = std.mem.lastIndexOfScalar(u8, literal, '/').?;
    assert(end >= 1);
    return check(gpa, literal[1..end], literal[end + 1 ..]);
}

//
// Checks `pattern`, in UTF-8, with the flags `flags`, and returns why it is invalid, or null.
//
pub fn check(gpa: Allocator, pattern: []const u8, flags: []const u8) Allocator.Error!?Problem {
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const unicode_mode = std.mem.indexOfAny(u8, flags, "uv") != null;
    const sets_mode = std.mem.indexOfScalar(u8, flags, 'v') != null;
    var units: std.ArrayList(u21) = .empty;
    const view = std.unicode.Utf8View.init(pattern) catch {
        return .{ .message = "This regular expression is not valid UTF-8." };
    };
    var iterator = view.iterator();
    while (iterator.nextCodepoint()) |code_point| {
        if (code_point > 0xFFFF and !unicode_mode) {
            const offset = code_point - 0x10000;
            try units.append(arena, @intCast(0xD800 + (offset >> 10)));
            try units.append(arena, @intCast(0xDC00 + (offset & 0x3FF)));
        } else {
            try units.append(arena, code_point);
        }
    }
    var first: Validator = .{
        .arena = arena,
        .units = units.items,
        .unicode_mode = unicode_mode,
        .sets_mode = sets_mode,
        .named_groups_mode = unicode_mode,
    };
    if (try run(&first)) |message| {
        return .{ .message = message };
    }
    if (first.named_groups_mode or first.group_names.items.len == 0) {
        return null;
    }
    var second: Validator = .{
        .arena = arena,
        .units = units.items,
        .unicode_mode = unicode_mode,
        .sets_mode = sets_mode,
        .named_groups_mode = true,
    };
    if (try run(&second)) |message| {
        return .{ .message = message };
    }
    return null;
}

//
// Runs one pass of `validator` over its pattern and returns the error message, or null.
//
pub fn run(validator: *Validator) Allocator.Error!?[]const u8 {
    parse_pattern(validator) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Invalid => return validator.problem.?,
    };
    return null;
}

pub fn fail(validator: *Validator, message: []const u8) Failure {
    validator.problem = message;
    return error.Invalid;
}

pub fn current(validator: *const Validator) ?u21 {
    if (validator.position >= validator.units.len) {
        return null;
    }
    return validator.units[validator.position];
}

pub fn peek_at(validator: *const Validator, offset: usize) ?u21 {
    if (validator.position + offset >= validator.units.len) {
        return null;
    }
    return validator.units[validator.position + offset];
}

pub fn eat(validator: *Validator, unit: u21) bool {
    if (current(validator) == unit) {
        validator.position += 1;
        return true;
    }
    return false;
}

pub fn eat_two(validator: *Validator, a: u21, b: u21) bool {
    if (current(validator) == a and peek_at(validator, 1) == b) {
        validator.position += 2;
        return true;
    }
    return false;
}

pub fn is_digit(unit: ?u21) bool {
    const value = unit orelse return false;
    return value >= '0' and value <= '9';
}

pub fn hex_value(unit: ?u21) ?u21 {
    const value = unit orelse return null;
    return switch (value) {
        '0'...'9' => value - '0',
        'a'...'f' => value - 'a' + 10,
        'A'...'F' => value - 'A' + 10,
        else => null,
    };
}

pub fn is_syntax_character(unit: u21) bool {
    return switch (unit) {
        '^', '$', '\\', '.', '*', '+', '?', '(', ')', '[', ']', '{', '}', '|' => true,
        else => false,
    };
}

pub fn parse_pattern(validator: *Validator) Failure!void {
    try parse_disjunction(validator);
    if (current(validator)) |unit| {
        if (unit == ')') {
            return fail(validator, "This regular expression has an unmatched `)`.");
        }
        if (unit == ']' or unit == '}') {
            return fail(validator, "This regular expression has a lone `]` or `}`.");
        }
        return fail(validator, "This regular expression has an unexpected character.");
    }
    if (validator.largest_back_reference > validator.capturing_groups) {
        return fail(validator, "This back reference names a group that does not exist.");
    }
    if (validator.named_groups_mode) {
        for (validator.referenced_names.items) |name| {
            for (validator.group_names.items) |group| {
                if (std.mem.eql(u21, group.name, name)) {
                    break;
                }
            } else {
                return fail(validator, "This named reference names a group that does not exist.");
            }
        }
    }
}

pub fn parse_disjunction(validator: *Validator) Failure!void {
    try stack_guard.check_here();
    const disjunction = validator.disjunctions;
    validator.disjunctions += 1;
    const depth = validator.branches.items.len;
    defer validator.branches.shrinkRetainingCapacity(depth);
    var alternative: u32 = 0;
    while (true) {
        validator.branches.shrinkRetainingCapacity(depth);
        try validator.branches.append(validator.arena, .{
            .disjunction = disjunction,
            .alternative = alternative,
        });
        while (validator.position < validator.units.len and try parse_term(validator)) {}
        if (!eat(validator, '|')) {
            break;
        }
        alternative += 1;
    }
    if (try parse_quantifier(validator, true)) {
        return fail(validator, "This quantifier has nothing to repeat.");
    }
    if (eat(validator, '{')) {
        return fail(validator, "This regular expression has a lone `{`.");
    }
}

pub fn parse_term(validator: *Validator) Failure!bool {
    const start = validator.position;
    if (eat(validator, '^') or eat(validator, '$')) {
        return true;
    }
    if (eat_two(validator, '\\', 'b') or eat_two(validator, '\\', 'B')) {
        return true;
    }
    if (eat_two(validator, '(', '?')) {
        var lookahead = false;
        var lookaround = false;
        if (eat(validator, '=') or eat(validator, '!')) {
            lookahead = true;
            lookaround = true;
        } else if (eat_two(validator, '<', '=') or eat_two(validator, '<', '!')) {
            lookaround = true;
        }
        if (lookaround) {
            try parse_disjunction(validator);
            if (!eat(validator, ')')) {
                return fail(validator, "This group is not closed.");
            }
            if (lookahead and try parse_quantifier(validator, false)) {
                if (validator.unicode_mode) {
                    return fail(validator, "A lookahead cannot be repeated in the Unicode modes.");
                }
            }
            return true;
        }
        validator.position = start;
    }
    if (try parse_atom(validator)) {
        _ = try parse_quantifier(validator, false);
        return true;
    }
    return false;
}

pub fn parse_quantifier(validator: *Validator, no_error: bool) Failure!bool {
    if (eat(validator, '*') or eat(validator, '+') or eat(validator, '?') or
        try parse_braced_quantifier(validator, no_error))
    {
        _ = eat(validator, '?');
        return true;
    }
    return false;
}

pub fn read_digits(validator: *Validator) ?[]const u21 {
    const start = validator.position;
    while (is_digit(current(validator))) {
        validator.position += 1;
    }
    if (validator.position == start) {
        return null;
    }
    var digits = validator.units[start..validator.position];
    while (digits.len > 1 and digits[0] == '0') {
        digits = digits[1..];
    }
    return digits;
}

pub fn digits_less(a: []const u21, b: []const u21) bool {
    if (a.len != b.len) {
        return a.len < b.len;
    }
    return std.mem.order(u21, a, b) == .lt;
}

pub fn parse_braced_quantifier(validator: *Validator, no_error: bool) Failure!bool {
    const start = validator.position;
    if (eat(validator, '{')) {
        if (read_digits(validator)) |minimum| {
            var maximum: ?[]const u21 = null;
            if (eat(validator, ',')) {
                maximum = read_digits(validator);
            }
            if (eat(validator, '}')) {
                if (maximum) |value| {
                    if (digits_less(value, minimum) and !no_error) {
                        return fail(validator, "The numbers in this `{}` quantifier are out of order.");
                    }
                }
                return true;
            }
        }
        if (validator.unicode_mode and !no_error) {
            return fail(validator, "This `{` quantifier is not complete.");
        }
        validator.position = start;
    }
    return false;
}

pub fn parse_atom(validator: *Validator) Failure!bool {
    const start = validator.position;
    if (eat(validator, '.')) {
        return true;
    }
    if (eat(validator, '\\')) {
        if (try parse_atom_escape(validator)) {
            return true;
        }
        validator.position = start;
    }
    if (current(validator) == '[') {
        try parse_class(validator);
        return true;
    }
    if (eat(validator, '(')) {
        if (eat(validator, '?')) {
            if (current(validator) == '<') {
                validator.position += 1;
                const name = try parse_group_name_body(validator);
                try add_group_name(validator, name);
            } else {
                try parse_modifiers(validator);
                try parse_disjunction(validator);
                if (!eat(validator, ')')) {
                    return fail(validator, "This group is not closed.");
                }
                return true;
            }
        }
        validator.capturing_groups += 1;
        try parse_disjunction(validator);
        if (!eat(validator, ')')) {
            return fail(validator, "This group is not closed.");
        }
        return true;
    }
    if (validator.unicode_mode) {
        const unit = current(validator) orelse return false;
        if (is_syntax_character(unit)) {
            return false;
        }
        validator.position += 1;
        return true;
    }
    if (try parse_braced_quantifier(validator, true)) {
        return fail(validator, "This quantifier has nothing to repeat.");
    }
    const unit = current(validator) orelse return false;
    switch (unit) {
        '$', '(', ')', '*', '+', '.', '?', '[', '^', '|' => return false,
        else => {},
    }
    validator.position += 1;
    return true;
}

pub fn parse_modifiers(validator: *Validator) Failure!void {
    var seen: [3]bool = @splat(false);
    var adding: usize = 0;
    var removing: usize = 0;
    var after_minus = false;
    while (true) {
        const unit = current(validator) orelse {
            return fail(validator, "This group is not valid.");
        };
        const index: ?usize = switch (unit) {
            'i' => 0,
            'm' => 1,
            's' => 2,
            else => null,
        };
        if (index) |value| {
            if (seen[value]) {
                return fail(validator, "This group repeats a modifier.");
            }
            seen[value] = true;
            if (after_minus) {
                removing += 1;
            } else {
                adding += 1;
            }
            validator.position += 1;
            continue;
        }
        if (unit == '-' and !after_minus) {
            after_minus = true;
            validator.position += 1;
            continue;
        }
        if (unit == ':') {
            if (after_minus and adding == 0 and removing == 0) {
                return fail(validator, "This group's modifiers are empty.");
            }
            validator.position += 1;
            return;
        }
        return fail(validator, "This group is not valid.");
    }
}

pub fn add_group_name(validator: *Validator, name: []const u21) Failure!void {
    const branches = try validator.arena.dupe(Branch, validator.branches.items);
    for (validator.group_names.items) |group| {
        if (!std.mem.eql(u21, group.name, name)) {
            continue;
        }
        var exclusive = false;
        for (group.branches) |old| {
            for (branches) |new| {
                if (old.disjunction == new.disjunction and old.alternative != new.alternative) {
                    exclusive = true;
                }
            }
        }
        if (!exclusive) {
            return fail(validator, "This capturing group name is repeated.");
        }
    }
    try validator.group_names.append(validator.arena, .{ .name = name, .branches = branches });
}

//
// Reads a group name after its `<` through its `>`, and returns its code points.
//
pub fn parse_group_name_body(validator: *Validator) Failure![]const u21 {
    var name: std.ArrayList(u21) = .empty;
    while (true) {
        if (eat(validator, '>')) {
            break;
        }
        var unit = current(validator) orelse {
            return fail(validator, "This group name is not valid.");
        };
        if (unit == '\\') {
            validator.position += 1;
            if (!eat(validator, 'u')) {
                return fail(validator, "This group name is not valid.");
            }
            unit = try parse_unicode_escape_body(validator, true) orelse {
                return fail(validator, "This group name is not valid.");
            };
        } else {
            validator.position += 1;
            if (unit >= 0xD800 and unit <= 0xDBFF) {
                if (current(validator)) |next| {
                    if (next >= 0xDC00 and next <= 0xDFFF) {
                        validator.position += 1;
                        unit = 0x10000 + ((unit - 0xD800) << 10) + (next - 0xDC00);
                    }
                }
            }
        }
        const valid = if (name.items.len == 0)
            unit == '$' or unit == '_' or unicode_identifiers.is_id_start(unit) or
                (unit < 0x80 and std.ascii.isAlphabetic(@intCast(unit)))
        else
            unit == '$' or unit == 0x200C or unit == 0x200D or
                unicode_identifiers.is_id_continue(unit) or
                (unit < 0x80 and (std.ascii.isAlphanumeric(@intCast(unit)) or unit == '_'));
        if (!valid) {
            return fail(validator, "This group name is not valid.");
        }
        try name.append(validator.arena, unit);
    }
    if (name.items.len == 0) {
        return fail(validator, "This group name is not valid.");
    }
    return name.items;
}

//
// Reads a `\u` escape after its `u`: four hex digits, a pair of surrogate escapes, or, in the
// Unicode modes or when `force_unicode`, a code point in braces. Returns null when none is there.
//
pub fn parse_unicode_escape_body(validator: *Validator, force_unicode: bool) Failure!?u21 {
    const unicode = force_unicode or validator.unicode_mode;
    const start = validator.position;
    if (read_four_hex(validator)) |lead| {
        if (unicode and lead >= 0xD800 and lead <= 0xDBFF) {
            const after_lead = validator.position;
            if (eat_two(validator, '\\', 'u')) {
                if (read_four_hex(validator)) |trail| {
                    if (trail >= 0xDC00 and trail <= 0xDFFF) {
                        return 0x10000 + ((lead - 0xD800) << 10) + (trail - 0xDC00);
                    }
                }
            }
            validator.position = after_lead;
        }
        return lead;
    }
    if (unicode and eat(validator, '{')) {
        var value: u32 = 0;
        var count: usize = 0;
        while (hex_value(current(validator))) |digit| {
            value = value * 16 + digit;
            if (value > 0x10FFFF) {
                return fail(validator, "This `\\u{}` escape is above U+10FFFF.");
            }
            count += 1;
            validator.position += 1;
        }
        if (count > 0 and eat(validator, '}')) {
            return @intCast(value);
        }
    }
    validator.position = start;
    return null;
}

pub fn read_four_hex(validator: *Validator) ?u21 {
    var value: u21 = 0;
    for (0..4) |offset| {
        const digit = hex_value(peek_at(validator, offset)) orelse return null;
        value = value * 16 + digit;
    }
    validator.position += 4;
    return value;
}

//
// Reads an escape after a `\` outside a class. Returns false when none fits outside the
// Unicode modes, where the `\` then stands for itself.
//
pub fn parse_atom_escape(validator: *Validator) Failure!bool {
    if (current(validator) != '0' and is_digit(current(validator))) {
        const start = validator.position;
        const digits = read_digits(validator).?;
        var value: u64 = 0;
        for (digits) |digit| {
            value = std.math.mul(u64, value, 10) catch std.math.maxInt(u64);
            value = std.math.add(u64, value, digit - '0') catch std.math.maxInt(u64);
        }
        if (validator.unicode_mode) {
            validator.largest_back_reference = @max(validator.largest_back_reference, value);
            return true;
        }
        validator.position = start;
    }
    if (try parse_class_escape_property(validator) != .none) {
        return true;
    }
    if (try parse_character_escape(validator)) {
        return true;
    }
    if (validator.named_groups_mode and eat(validator, 'k')) {
        if (!eat(validator, '<')) {
            return fail(validator, "This named reference is not valid.");
        }
        const name = try parse_group_name_body(validator);
        try validator.referenced_names.append(validator.arena, name);
        return true;
    }
    if (validator.unicode_mode) {
        return fail(validator, "This escape is not valid in the Unicode modes.");
    }
    return false;
}

//
// Reads `d`, `D`, `s`, `S`, `w`, `W`, or in the Unicode modes a `p{…}` or `P{…}` property escape.
//
pub fn parse_class_escape_property(validator: *Validator) Failure!SetResult {
    const unit = current(validator) orelse return .none;
    switch (unit) {
        'd', 'D', 's', 'S', 'w', 'W' => {
            validator.position += 1;
            validator.last_value = -1;
            return .characters;
        },
        'p', 'P' => {
            if (!validator.unicode_mode) {
                return .none;
            }
            validator.position += 1;
            validator.last_value = -1;
            if (!eat(validator, '{')) {
                return fail(validator, "This property escape is not valid.");
            }
            const result = try parse_property_expression(validator, unit == 'P');
            if (!eat(validator, '}')) {
                return fail(validator, "This property escape is not valid.");
            }
            return result;
        },
        else => return .none,
    }
}

pub fn read_property_word(validator: *Validator, allow_digits: bool) []const u8 {
    var word: std.ArrayList(u8) = .empty;
    while (current(validator)) |unit| {
        const valid = (unit >= 'a' and unit <= 'z') or (unit >= 'A' and unit <= 'Z') or
            unit == '_' or (allow_digits and unit >= '0' and unit <= '9');
        if (!valid) {
            break;
        }
        word.append(validator.arena, @intCast(unit)) catch return "";
        validator.position += 1;
    }
    return word.items;
}

pub fn in_list(list: []const []const u8, word: []const u8) bool {
    for (list) |entry| {
        if (std.mem.eql(u8, entry, word)) {
            return true;
        }
    }
    return false;
}

pub fn parse_property_expression(validator: *Validator, negated: bool) Failure!SetResult {
    const name = read_property_word(validator, false);
    if (eat(validator, '=')) {
        const value = read_property_word(validator, true);
        const valid = if (in_list(&.{ "General_Category", "gc" }, name))
            in_list(&general_category_values, value)
        else if (in_list(&.{ "Script", "sc", "Script_Extensions", "scx" }, name))
            in_list(&script_values, value)
        else
            false;
        if (!valid) {
            return fail(validator, "This property escape names an unknown property or value.");
        }
        return .characters;
    }
    if (in_list(&general_category_values, name) or in_list(&binary_property_names, name)) {
        return .characters;
    }
    if (validator.sets_mode and !negated and in_list(&string_property_names, name)) {
        return .strings;
    }
    return fail(validator, "This property escape names an unknown property or value.");
}

//
// Reads a character escape after a `\` and sets `last_value` to the character it stands for.
//
pub fn parse_character_escape(validator: *Validator) Failure!bool {
    const unit = current(validator) orelse return false;
    const start = validator.position;
    switch (unit) {
        'f', 'n', 'r', 't', 'v' => {
            validator.position += 1;
            validator.last_value = switch (unit) {
                'f' => 0x0C,
                'n' => 0x0A,
                'r' => 0x0D,
                't' => 0x09,
                else => 0x0B,
            };
            return true;
        },
        'c' => {
            if (peek_at(validator, 1)) |letter| {
                if (letter < 0x80 and std.ascii.isAlphabetic(@intCast(letter))) {
                    validator.position += 2;
                    validator.last_value = letter % 32;
                    return true;
                }
            }
            return false;
        },
        'x' => {
            validator.position += 1;
            const high = hex_value(current(validator));
            const low = hex_value(peek_at(validator, 1));
            if (high != null and low != null) {
                validator.position += 2;
                validator.last_value = high.? * 16 + low.?;
                return true;
            }
            if (validator.unicode_mode) {
                return fail(validator, "This `\\x` escape is not valid.");
            }
            validator.position = start;
        },
        'u' => {
            validator.position += 1;
            if (try parse_unicode_escape_body(validator, false)) |value| {
                validator.last_value = value;
                return true;
            }
            if (validator.unicode_mode) {
                return fail(validator, "This `\\u` escape is not valid.");
            }
            validator.position = start;
        },
        '0'...'9' => {
            if (unit == '0' and !is_digit(peek_at(validator, 1))) {
                validator.position += 1;
                validator.last_value = 0;
                return true;
            }
            if (validator.unicode_mode) {
                return false;
            }
            if (unit <= '7') {
                var value: i64 = 0;
                var count: usize = 0;
                while (count < 3) : (count += 1) {
                    const digit = current(validator) orelse break;
                    if (digit < '0' or digit > '7') {
                        break;
                    }
                    const next = value * 8 + (digit - '0');
                    if (next > 0xFF) {
                        break;
                    }
                    value = next;
                    validator.position += 1;
                }
                validator.last_value = value;
                return true;
            }
        },
        else => {},
    }
    if (validator.unicode_mode) {
        if (is_syntax_character(unit) or unit == '/') {
            validator.position += 1;
            validator.last_value = unit;
            return true;
        }
        return false;
    }
    if (unit == 'c' or (validator.named_groups_mode and unit == 'k')) {
        return false;
    }
    validator.position += 1;
    validator.last_value = unit;
    return true;
}

pub fn parse_class(validator: *Validator) Failure!void {
    assert(current(validator) == '[');
    validator.position += 1;
    const negated = eat(validator, '^');
    const result = try parse_class_contents(validator);
    if (!eat(validator, ']')) {
        return fail(validator, "This character class is not closed.");
    }
    if (negated and result == .strings) {
        return fail(validator, "A negated character class cannot hold strings.");
    }
}

pub fn parse_class_contents(validator: *Validator) Failure!SetResult {
    try stack_guard.check_here();
    if (current(validator) == ']') {
        return .characters;
    }
    if (validator.sets_mode) {
        return parse_class_set_expression(validator);
    }
    while (try parse_class_atom(validator)) {
        const left = validator.last_value;
        if (current(validator) == '-' and peek_at(validator, 1) != null and
            peek_at(validator, 1) != ']')
        {
            validator.position += 1;
            if (!try parse_class_atom(validator)) {
                break;
            }
            const right = validator.last_value;
            if (validator.unicode_mode and (left == -1 or right == -1)) {
                return fail(validator, "A class range cannot use a class escape.");
            }
            if (left != -1 and right != -1 and left > right) {
                return fail(validator, "This class range is out of order.");
            }
        }
    }
    return .characters;
}

pub fn parse_class_atom(validator: *Validator) Failure!bool {
    const start = validator.position;
    if (eat(validator, '\\')) {
        if (eat(validator, 'b')) {
            validator.last_value = 0x08;
            return true;
        }
        if (validator.unicode_mode and eat(validator, '-')) {
            validator.last_value = '-';
            return true;
        }
        if (!validator.unicode_mode and current(validator) == 'c') {
            if (peek_at(validator, 1)) |letter| {
                if (is_digit(letter) or letter == '_') {
                    validator.position += 2;
                    validator.last_value = letter % 32;
                    return true;
                }
            }
        }
        if (try parse_class_escape_property(validator) != .none) {
            return true;
        }
        if (try parse_character_escape(validator)) {
            return true;
        }
        if (validator.unicode_mode) {
            return fail(validator, "This class escape is not valid.");
        }
        validator.position = start;
    }
    const unit = current(validator) orelse return false;
    if (unit == ']') {
        return false;
    }
    validator.position += 1;
    validator.last_value = unit;
    return true;
}

pub fn parse_class_set_expression(validator: *Validator) Failure!SetResult {
    var result: SetResult = .characters;
    if (try parse_class_set_range(validator)) {
        // A union follows.
    } else {
        var sub = try parse_class_set_operand(validator);
        if (sub == .none) {
            return fail(validator, "This character class holds an invalid character.");
        }
        if (sub == .strings) {
            result = .strings;
        }
        const start = validator.position;
        while (eat_two(validator, '&', '&')) {
            if (current(validator) != '&') {
                sub = try parse_class_set_operand(validator);
                if (sub != .none) {
                    if (sub != .strings) {
                        result = .characters;
                    }
                    continue;
                }
            }
            return fail(validator, "This character class holds an invalid character.");
        }
        if (start != validator.position) {
            return result;
        }
        while (eat_two(validator, '-', '-')) {
            if (try parse_class_set_operand(validator) != .none) {
                continue;
            }
            return fail(validator, "This character class holds an invalid character.");
        }
        if (start != validator.position) {
            return result;
        }
    }
    while (true) {
        if (try parse_class_set_range(validator)) {
            continue;
        }
        const sub = try parse_class_set_operand(validator);
        if (sub == .none) {
            return result;
        }
        if (sub == .strings) {
            result = .strings;
        }
    }
}

pub fn parse_class_set_range(validator: *Validator) Failure!bool {
    const start = validator.position;
    if (try parse_class_set_character(validator)) {
        const left = validator.last_value;
        if (eat(validator, '-') and try parse_class_set_character(validator)) {
            if (left > validator.last_value) {
                return fail(validator, "This class range is out of order.");
            }
            return true;
        }
    }
    validator.position = start;
    return false;
}

pub fn parse_class_set_operand(validator: *Validator) Failure!SetResult {
    if (try parse_class_set_character(validator)) {
        return .characters;
    }
    const start = validator.position;
    if (eat_two(validator, '\\', 'q')) {
        if (!eat(validator, '{')) {
            return fail(validator, "This `\\q` escape is not valid.");
        }
        var result: SetResult = .characters;
        while (true) {
            var count: usize = 0;
            while (try parse_class_set_character(validator)) {
                count += 1;
            }
            if (count != 1) {
                result = .strings;
            }
            if (!eat(validator, '|')) {
                break;
            }
        }
        if (eat(validator, '}')) {
            return result;
        }
        validator.position = start;
        return .none;
    }
    if (eat(validator, '[')) {
        const negated = eat(validator, '^');
        const result = try parse_class_contents(validator);
        if (eat(validator, ']')) {
            if (negated and result == .strings) {
                return fail(validator, "A negated character class cannot hold strings.");
            }
            return result;
        }
        validator.position = start;
    }
    if (eat(validator, '\\')) {
        const result = try parse_class_escape_property(validator);
        if (result != .none) {
            return result;
        }
        validator.position = start;
    }
    return .none;
}

pub fn parse_class_set_character(validator: *Validator) Failure!bool {
    const start = validator.position;
    if (eat(validator, '\\')) {
        if (try parse_character_escape(validator)) {
            return true;
        }
        if (current(validator)) |unit| {
            switch (unit) {
                '&', '-', '!', '#', '%', ',', ':', ';', '<', '=', '>', '@', '`', '~' => {
                    validator.position += 1;
                    validator.last_value = unit;
                    return true;
                },
                'b' => {
                    validator.position += 1;
                    validator.last_value = 0x08;
                    return true;
                },
                else => {},
            }
        }
        validator.position = start;
        return false;
    }
    const unit = current(validator) orelse return false;
    const doubled = switch (unit) {
        '!', '#', '$', '%', '*', '+', ',', '.', ':', ';', '<', '=', '>', '?', '@', '^', '`', '~',
        '&',
        => peek_at(validator, 1) == unit,
        else => false,
    };
    if (doubled) {
        return false;
    }
    switch (unit) {
        '(', ')', '[', ']', '{', '}', '/', '-', '\\', '|' => return false,
        else => {},
    }
    validator.position += 1;
    validator.last_value = unit;
    return true;
}

pub const binary_property_names = [_][]const u8{
    "AHex", "ASCII", "ASCII_Hex_Digit", "Alpha", "Alphabetic", "Any", "Assigned", "Bidi_C",
    "Bidi_Control", "Bidi_M", "Bidi_Mirrored", "CI", "CWCF", "CWCM", "CWKCF", "CWL", "CWT", "CWU",
    "Case_Ignorable", "Cased", "Changes_When_Casefolded", "Changes_When_Casemapped",
    "Changes_When_Lowercased", "Changes_When_NFKC_Casefolded", "Changes_When_Titlecased",
    "Changes_When_Uppercased", "DI", "Dash", "Default_Ignorable_Code_Point", "Dep", "Deprecated",
    "Dia", "Diacritic", "EBase", "EComp", "EMod", "EPres", "Emoji", "Emoji_Component",
    "Emoji_Modifier", "Emoji_Modifier_Base", "Emoji_Presentation", "Ext", "ExtPict",
    "Extended_Pictographic", "Extender", "Gr_Base", "Gr_Ext", "Grapheme_Base", "Grapheme_Extend",
    "Hex", "Hex_Digit", "IDC", "IDS", "IDSB", "IDST", "IDS_Binary_Operator", "IDS_Trinary_Operator",
    "ID_Continue", "ID_Start", "Ideo", "Ideographic", "Join_C", "Join_Control", "LOE",
    "Logical_Order_Exception", "Lower", "Lowercase", "Math", "NChar", "Noncharacter_Code_Point",
    "Pat_Syn", "Pat_WS", "Pattern_Syntax", "Pattern_White_Space", "QMark", "Quotation_Mark", "RI",
    "Radical", "Regional_Indicator", "SD", "STerm", "Sentence_Terminal", "Soft_Dotted", "Term",
    "Terminal_Punctuation", "UIdeo", "Unified_Ideograph", "Upper", "Uppercase", "VS",
    "Variation_Selector", "White_Space", "XIDC", "XIDS", "XID_Continue", "XID_Start", "space",
};

pub const string_property_names = [_][]const u8{
    "Basic_Emoji", "Emoji_Keycap_Sequence", "RGI_Emoji", "RGI_Emoji_Flag_Sequence",
    "RGI_Emoji_Modifier_Sequence", "RGI_Emoji_Tag_Sequence", "RGI_Emoji_ZWJ_Sequence",
};

pub const general_category_values = [_][]const u8{
    "C", "Cased_Letter", "Cc", "Cf", "Close_Punctuation", "Cn", "Co", "Combining_Mark",
    "Connector_Punctuation", "Control", "Cs", "Currency_Symbol", "Dash_Punctuation",
    "Decimal_Number", "Enclosing_Mark", "Final_Punctuation", "Format", "Initial_Punctuation", "L",
    "LC", "Letter", "Letter_Number", "Line_Separator", "Ll", "Lm", "Lo", "Lowercase_Letter", "Lt",
    "Lu", "M", "Mark", "Math_Symbol", "Mc", "Me", "Mn", "Modifier_Letter", "Modifier_Symbol", "N",
    "Nd", "Nl", "No", "Nonspacing_Mark", "Number", "Open_Punctuation", "Other", "Other_Letter",
    "Other_Number", "Other_Punctuation", "Other_Symbol", "P", "Paragraph_Separator", "Pc", "Pd",
    "Pe", "Pf", "Pi", "Po", "Private_Use", "Ps", "Punctuation", "S", "Sc", "Separator", "Sk", "Sm",
    "So", "Space_Separator", "Spacing_Mark", "Surrogate", "Symbol", "Titlecase_Letter",
    "Unassigned", "Uppercase_Letter", "Z", "Zl", "Zp", "Zs", "cntrl", "digit", "punct",
};

pub const script_values = [_][]const u8{
    "Adlam", "Adlm", "Aghb", "Ahom", "Anatolian_Hieroglyphs", "Arab", "Arabic", "Armenian", "Armi",
    "Armn", "Avestan", "Avst", "Bali", "Balinese", "Bamu", "Bamum", "Bass", "Bassa_Vah", "Batak",
    "Batk", "Beng", "Bengali", "Berf", "Beria_Erfe", "Bhaiksuki", "Bhks", "Bopo", "Bopomofo",
    "Brah", "Brahmi", "Brai", "Braille", "Bugi", "Buginese", "Buhd", "Buhid", "Cakm",
    "Canadian_Aboriginal", "Cans", "Cari", "Carian", "Caucasian_Albanian", "Chakma", "Cham", "Cher",
    "Cherokee", "Chorasmian", "Chrs", "Common", "Copt", "Coptic", "Cpmn", "Cprt", "Cuneiform",
    "Cypriot", "Cypro_Minoan", "Cyrillic", "Cyrl", "Deseret", "Deva", "Devanagari", "Diak",
    "Dives_Akuru", "Dogr", "Dogra", "Dsrt", "Dupl", "Duployan", "Egyp", "Egyptian_Hieroglyphs",
    "Elba", "Elbasan", "Elym", "Elymaic", "Ethi", "Ethiopic", "Gara", "Garay", "Geor", "Georgian",
    "Glag", "Glagolitic", "Gong", "Gonm", "Goth", "Gothic", "Gran", "Grantha", "Greek", "Grek",
    "Gujarati", "Gujr", "Gukh", "Gunjala_Gondi", "Gurmukhi", "Guru", "Gurung_Khema", "Han", "Hang",
    "Hangul", "Hani", "Hanifi_Rohingya", "Hano", "Hanunoo", "Hatr", "Hatran", "Hebr", "Hebrew",
    "Hira", "Hiragana", "Hluw", "Hmng", "Hmnp", "Hrkt", "Hung", "Imperial_Aramaic", "Inherited",
    "Inscriptional_Pahlavi", "Inscriptional_Parthian", "Ital", "Java", "Javanese", "Kaithi", "Kali",
    "Kana", "Kannada", "Katakana", "Katakana_Or_Hiragana", "Kawi", "Kayah_Li", "Khar", "Kharoshthi",
    "Khitan_Small_Script", "Khmer", "Khmr", "Khoj", "Khojki", "Khudawadi", "Kirat_Rai", "Kits",
    "Knda", "Krai", "Kthi", "Lana", "Lao", "Laoo", "Latin", "Latn", "Lepc", "Lepcha", "Limb",
    "Limbu", "Lina", "Linb", "Linear_A", "Linear_B", "Lisu", "Lyci", "Lycian", "Lydi", "Lydian",
    "Mahajani", "Mahj", "Maka", "Makasar", "Malayalam", "Mand", "Mandaic", "Mani", "Manichaean",
    "Marc", "Marchen", "Masaram_Gondi", "Medefaidrin", "Medf", "Meetei_Mayek", "Mend",
    "Mende_Kikakui", "Merc", "Mero", "Meroitic_Cursive", "Meroitic_Hieroglyphs", "Miao", "Mlym",
    "Modi", "Mong", "Mongolian", "Mro", "Mroo", "Mtei", "Mult", "Multani", "Myanmar", "Mymr",
    "Nabataean", "Nag_Mundari", "Nagm", "Nand", "Nandinagari", "Narb", "Nbat", "New_Tai_Lue",
    "Newa", "Nko", "Nkoo", "Nshu", "Nushu", "Nyiakeng_Puachue_Hmong", "Ogam", "Ogham", "Ol_Chiki",
    "Ol_Onal", "Olck", "Old_Hungarian", "Old_Italic", "Old_North_Arabian", "Old_Permic",
    "Old_Persian", "Old_Sogdian", "Old_South_Arabian", "Old_Turkic", "Old_Uyghur", "Onao", "Oriya",
    "Orkh", "Orya", "Osage", "Osge", "Osma", "Osmanya", "Ougr", "Pahawh_Hmong", "Palm", "Palmyrene",
    "Pau_Cin_Hau", "Pauc", "Perm", "Phag", "Phags_Pa", "Phli", "Phlp", "Phnx", "Phoenician", "Plrd",
    "Prti", "Psalter_Pahlavi", "Qaac", "Qaai", "Rejang", "Rjng", "Rohg", "Runic", "Runr",
    "Samaritan", "Samr", "Sarb", "Saur", "Saurashtra", "Sgnw", "Sharada", "Shavian", "Shaw", "Shrd",
    "Sidd", "Siddham", "Sidetic", "Sidt", "SignWriting", "Sind", "Sinh", "Sinhala", "Sogd",
    "Sogdian", "Sogo", "Sora", "Sora_Sompeng", "Soyo", "Soyombo", "Sund", "Sundanese", "Sunu",
    "Sunuwar", "Sylo", "Syloti_Nagri", "Syrc", "Syriac", "Tagalog", "Tagb", "Tagbanwa", "Tai_Le",
    "Tai_Tham", "Tai_Viet", "Tai_Yo", "Takr", "Takri", "Tale", "Talu", "Tamil", "Taml", "Tang",
    "Tangsa", "Tangut", "Tavt", "Tayo", "Telu", "Telugu", "Tfng", "Tglg", "Thaa", "Thaana", "Thai",
    "Tibetan", "Tibt", "Tifinagh", "Tirh", "Tirhuta", "Tnsa", "Todhri", "Todr", "Tolong_Siki",
    "Tols", "Toto", "Tulu_Tigalari", "Tutg", "Ugar", "Ugaritic", "Unknown", "Vai", "Vaii", "Vith",
    "Vithkuqi", "Wancho", "Wara", "Warang_Citi", "Wcho", "Xpeo", "Xsux", "Yezi", "Yezidi", "Yi",
    "Yiii", "Zanabazar_Square", "Zanb", "Zinh", "Zyyy", "Zzzz",
};


test {
    _ = @import("regexp-validator.test.zig");
}
