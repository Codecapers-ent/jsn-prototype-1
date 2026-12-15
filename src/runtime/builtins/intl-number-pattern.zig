//
// How Intl.NumberFormat writes a number in English (ECMA-402 15.5), without the runtime: the
// settings a NumberFormat resolved, the rounding of FormatNumericToString, the exponent of
// ComputeExponent, and the parts of PartitionNumberPattern and PartitionNumberRangePattern. The
// English patterns, the affixes and how a range shares them follow ICU as node 26 has it.
//
// A formatted number is five runs of parts, the way ICU builds it. From the inside out: the
// number itself, the exponent of scientific notation (inner), the sign, currency symbol or code,
// percent sign and compact suffix of the decimal pattern (middle), and the long name of a unit
// or currency (outer). A range shares the outer run, and the middle run when it is the same on
// both sides and longer than one character, and puts a dash between the rest.
//

const std = @import("std");
const currency_table = @import("intl-currency-table.zig");
const decimal = @import("intl-decimal.zig");
const unit_table = @import("intl-unit-table.zig");

const Allocator = std.mem.Allocator;
const Decimal = decimal.Decimal;
const RoundingMode = decimal.RoundingMode;

pub const Style = enum(u8) { decimal, percent, currency, unit };
pub const style_names = [_][]const u8{ "decimal", "percent", "currency", "unit" };

pub const CurrencyDisplay = enum(u8) { code, symbol, narrow_symbol, name };
pub const currency_display_names = [_][]const u8{ "code", "symbol", "narrowSymbol", "name" };

pub const CurrencySign = enum(u8) { standard, accounting };
pub const currency_sign_names = [_][]const u8{ "standard", "accounting" };

pub const UnitDisplay = enum(u8) { short, narrow, long };
pub const unit_display_names = [_][]const u8{ "short", "narrow", "long" };

pub const Notation = enum(u8) { standard, scientific, engineering, compact };
pub const notation_names = [_][]const u8{ "standard", "scientific", "engineering", "compact" };

pub const CompactDisplay = enum(u8) { short, long };
pub const compact_display_names = [_][]const u8{ "short", "long" };

//
// useGrouping: off is false; the others are the strings resolvedOptions reports.
//
pub const Grouping = enum(u8) { off, min2, auto, always };
pub const grouping_names = [_][]const u8{ "false", "min2", "auto", "always" };

pub const SignDisplay = enum(u8) { auto, never, always, except_zero, negative };
pub const sign_display_names = [_][]const u8{ "auto", "never", "always", "exceptZero", "negative" };

pub const RoundingType = enum(u8) { fraction_digits, significant_digits, more_precision, less_precision };

pub const RoundingPriority = enum(u8) { auto, more_precision, less_precision };
pub const rounding_priority_names = [_][]const u8{ "auto", "morePrecision", "lessPrecision" };

pub const TrailingZeroDisplay = enum(u8) { auto, strip_if_integer };
pub const trailing_zero_display_names = [_][]const u8{ "auto", "stripIfInteger" };

//
// The digit options of SetNumberFormatDigitOptions, which Intl.PluralRules shares.
//
pub const Digits = struct {
    minimum_integer: u8 = 1,
    minimum_fraction: u8 = 0,
    maximum_fraction: u8 = 3,
    minimum_significant: u8 = 1,
    maximum_significant: u8 = 21,
    rounding_type: RoundingType = .fraction_digits,
    priority: RoundingPriority = .auto,
    increment: u16 = 1,
    mode: RoundingMode = .half_expand,
    trailing_zero: TrailingZeroDisplay = .auto,
};

//
// A unit with no denominator.
//
pub const no_unit: u8 = 255;

//
// Everything a NumberFormat resolved that changes what it writes.
//
pub const Settings = struct {
    style: Style = .decimal,
    currency: [3]u8 = "USD".*,
    currency_display: CurrencyDisplay = .symbol,
    currency_sign: CurrencySign = .standard,
    unit: u8 = 0,
    per_unit: u8 = no_unit,
    unit_display: UnitDisplay = .short,
    notation: Notation = .standard,
    compact_display: CompactDisplay = .short,
    grouping: Grouping = .auto,
    sign_display: SignDisplay = .auto,
    digits: Digits = .{},
};

//
// The kinds of part formatToParts reports, by their names.
//
pub const PartKind = enum {
    literal,
    nan,
    infinity,
    integer,
    group,
    decimal,
    fraction,
    minus_sign,
    plus_sign,
    percent_sign,
    currency,
    unit,
    compact,
    exponent_separator,
    exponent_minus_sign,
    exponent_integer,
    approximately_sign,

    pub fn name(kind: PartKind) []const u8 {
        return switch (kind) {
            .literal => "literal",
            .nan => "nan",
            .infinity => "infinity",
            .integer => "integer",
            .group => "group",
            .decimal => "decimal",
            .fraction => "fraction",
            .minus_sign => "minusSign",
            .plus_sign => "plusSign",
            .percent_sign => "percentSign",
            .currency => "currency",
            .unit => "unit",
            .compact => "compact",
            .exponent_separator => "exponentSeparator",
            .exponent_minus_sign => "exponentMinusSign",
            .exponent_integer => "exponentInteger",
            .approximately_sign => "approximatelySign",
        };
    }
};

//
// Where a part of a range comes from.
//
pub const Source = enum {
    start_range,
    end_range,
    shared,

    pub fn name(source: Source) []const u8 {
        return switch (source) {
            .start_range => "startRange",
            .end_range => "endRange",
            .shared => "shared",
        };
    }
};

pub const Part = struct {
    kind: PartKind,
    text: []const u8,
    source: Source = .shared,
    // The no-break space ICU puts between a currency and the digits, which is not part of the
    // currency's affix when a range shares it.
    spacing: bool = false,
};

pub const Parts = std.ArrayList(Part);

//
// A number written as its runs of parts, and what a range compares.
//
pub const Formatted = struct {
    number: Parts = .empty,
    inner: Parts = .empty,
    prefix: Parts = .empty,
    suffix: Parts = .empty,
    outer: Parts = .empty,
    // The outer run with the plural category of a range, other.
    outer_other: Parts = .empty,
    kind: Decimal.Kind = .finite,
    negative: bool = false,
    // The rounded value is 0.digits times ten to `exponent`, notation included.
    digits: []const u8 = "",
    exponent: i64 = 0,
    // The plural category of the formatted number: one or other in English.
    one: bool = false,
};

const no_break_space = "\u{00A0}";

//
// A currency's data: the table's entry, or the code itself with two digits.
//
pub const CurrencyFacts = struct {
    digits: u8,
    symbol: []const u8,
    narrow: []const u8,
    one: []const u8,
    other: []const u8,
    spaced: u8,
};

pub fn currency_facts(code: *const [3]u8) CurrencyFacts {
    for ([_][]const currency_table.Currency{ &currency_table.currencies, &currency_table.other_currencies }) |table| {
        for (table) |*entry| {
            if (std.mem.eql(u8, &entry.code, code)) {
                return .{
                    .digits = entry.digits,
                    .symbol = currency_table.text_of(entry.symbol),
                    .narrow = currency_table.text_of(entry.narrow),
                    .one = currency_table.text_of(entry.one),
                    .other = currency_table.text_of(entry.other),
                    .spaced = entry.spaced,
                };
            }
        }
    }
    return .{ .digits = 2, .symbol = code, .narrow = code, .one = code, .other = code, .spaced = 3 };
}

//
// The index of a sanctioned unit, or null.
//
pub fn unit_index(name: []const u8) ?u8 {
    for (unit_table.units, 0..) |unit, index| {
        if (std.mem.eql(u8, unit, name)) return @intCast(index);
    }
    return null;
}

//
// IsWellFormedUnitIdentifier: a sanctioned unit, or two joined by "-per-". Returns the unit and
// the denominator (no_unit for none).
//
pub fn parse_unit(name: []const u8) ?[2]u8 {
    if (unit_index(name)) |index| return .{ index, no_unit };
    const separator = "-per-";
    const at = std.mem.indexOf(u8, name, separator) orelse return null;
    const numerator = unit_index(name[0..at]) orelse return null;
    const denominator = unit_index(name[at + separator.len ..]) orelse return null;
    return .{ numerator, denominator };
}

fn unit_text(arena: Allocator, settings: *const Settings, one: bool) Allocator.Error![]const u8 {
    const which: usize = switch (settings.unit_display) {
        .long => 0,
        .short => 1,
        .narrow => 2,
    };
    const plural: usize = if (one) 0 else 1;
    if (settings.per_unit == no_unit) return unit_table.text_of(unit_table.suffixes[settings.unit][which][plural]);
    for (unit_table.exceptions) |exception| {
        if (exception.numerator == settings.unit and exception.denominator == settings.per_unit and exception.display == which) {
            return unit_table.text_of(exception.suffixes[plural]);
        }
    }
    const first = unit_table.text_of(unit_table.suffixes[settings.unit][which][plural]);
    const second = unit_table.text_of(unit_table.per_suffixes[settings.per_unit][which]);
    return std.mem.concat(arena, u8, &.{ first, second });
}

//
// Whether the unit is percent alone in a short or narrow form, which ICU writes with the percent
// pattern: its sign is part of the middle run.
//
fn unit_is_pattern_percent(settings: *const Settings) bool {
    return settings.style == .unit and settings.per_unit == no_unit and settings.unit_display != .long and
        std.mem.eql(u8, unit_table.units[settings.unit], "percent");
}

//
// FormatNumericToString's rounding of a value that is not negative or is: ToRawPrecision,
// ToRawFixed, or the one of them the rounding priority picks, then trailingZeroDisplay.
//
pub fn round_value(arena: Allocator, digits: *const Digits, value: *const Decimal) Allocator.Error!decimal.Raw {
    var raw: decimal.Raw = switch (digits.rounding_type) {
        .significant_digits => try decimal.to_raw_precision(arena, value, digits.minimum_significant, digits.maximum_significant, digits.mode),
        .fraction_digits => try decimal.to_raw_fixed(arena, value, digits.minimum_fraction, digits.maximum_fraction, digits.increment, digits.mode),
        .more_precision, .less_precision => blk: {
            const precision = try decimal.to_raw_precision(arena, value, digits.minimum_significant, digits.maximum_significant, digits.mode);
            const fixed = try decimal.to_raw_fixed(arena, value, digits.minimum_fraction, digits.maximum_fraction, digits.increment, digits.mode);
            const fixed_is_more_precise = fixed.rounding_magnitude < precision.rounding_magnitude;
            const take_fixed = if (digits.rounding_type == .more_precision) fixed_is_more_precise else !fixed_is_more_precise;
            break :blk if (take_fixed) fixed else precision;
        },
    };
    if (digits.trailing_zero == .strip_if_integer and raw.value.is_integer()) raw.fraction_digits = 0;
    return raw;
}

//
// ComputeExponentForMagnitude for English: compact notation has thousands, millions, billions
// and trillions.
//
fn exponent_for_magnitude(notation: Notation, magnitude: i64) i64 {
    return switch (notation) {
        .standard => 0,
        .scientific => magnitude,
        .engineering => @divFloor(magnitude, 3) * 3,
        .compact => if (magnitude < 3) 0 else if (magnitude >= 15) 12 else @divFloor(magnitude, 3) * 3,
    };
}

fn scaled(value: *const Decimal, exponent: i64) Decimal {
    var view = value.*;
    if (view.digits.len > 0) view.exponent -= exponent;
    return view;
}

//
// ComputeExponent and the rounding at that exponent: the exponent and the rounded value scaled
// by it.
//
pub fn round_with_exponent(arena: Allocator, settings: *const Settings, value: *const Decimal) Allocator.Error!struct { raw: decimal.Raw, exponent: i64 } {
    if (settings.notation == .standard or value.digits.len == 0) {
        return .{ .raw = try round_value(arena, &settings.digits, value), .exponent = 0 };
    }
    const magnitude = value.magnitude();
    var exponent = exponent_for_magnitude(settings.notation, magnitude);
    var raw = try round_value(arena, &settings.digits, &scaled(value, exponent));
    if (raw.value.digits.len == 0 or raw.value.magnitude() == magnitude - exponent) {
        return .{ .raw = raw, .exponent = exponent };
    }
    exponent = exponent_for_magnitude(settings.notation, magnitude + 1);
    raw = try round_value(arena, &settings.digits, &scaled(value, exponent));
    return .{ .raw = raw, .exponent = exponent };
}

const compact_short = [_][]const u8{ "K", "M", "B", "T" };
const compact_long = [_][]const u8{ "thousand", "million", "billion", "trillion" };

fn append(arena: Allocator, parts: *Parts, kind: PartKind, text: []const u8) Allocator.Error!void {
    try parts.append(arena, .{ .kind = kind, .text = text });
}

//
// Appends the integer digits, grouped, and the fraction.
//
fn append_digits(arena: Allocator, parts: *Parts, settings: *const Settings, raw: *const decimal.Raw) Allocator.Error!void {
    var integer: std.ArrayList(u8) = .empty;
    try decimal.write_integer(&raw.value, settings.digits.minimum_integer, &integer, arena);
    const digits = integer.items;
    const group = switch (settings.grouping) {
        .off => false,
        .min2 => digits.len >= 5,
        .auto, .always => digits.len >= 4,
    };
    if (group) {
        var start: usize = 0;
        var first = digits.len % 3;
        if (first == 0) first = 3;
        var end = first;
        while (start < digits.len) {
            if (start > 0) try append(arena, parts, .group, ",");
            try append(arena, parts, .integer, digits[start..end]);
            start = end;
            end += 3;
        }
    } else {
        try append(arena, parts, .integer, digits);
    }
    if (raw.fraction_digits > 0) {
        var fraction: std.ArrayList(u8) = .empty;
        try decimal.write_fraction(&raw.value, raw.fraction_digits, &fraction, arena);
        try append(arena, parts, .decimal, ".");
        try append(arena, parts, .fraction, fraction.items);
    }
}

const SignKind = enum { none, minus, plus };

fn sign_of(display: SignDisplay, kind: Decimal.Kind, negative: bool, zero: bool) SignKind {
    const nan = kind == .nan;
    return switch (display) {
        .auto => if (negative and !nan) .minus else .none,
        .never => .none,
        .always => if (negative and !nan) .minus else .plus,
        .except_zero => if (nan or zero) .none else if (negative) .minus else .plus,
        .negative => if (negative and !zero and !nan) .minus else .none,
    };
}

//
// Whether the last character of a symbol needs a space before digits: from the table's bit.
//
fn currency_text(settings: *const Settings, facts: *const CurrencyFacts) struct { text: []const u8, spaced: bool } {
    return switch (settings.currency_display) {
        .code => .{ .text = &settings.currency, .spaced = true },
        .symbol => .{ .text = facts.symbol, .spaced = facts.spaced & 1 != 0 },
        .narrow_symbol => .{ .text = facts.narrow, .spaced = facts.spaced & 2 != 0 },
        .name => unreachable,
    };
}

//
// PartitionNumberPattern: the runs of parts for an Intl mathematical value. The texts live in
// `arena` or in the tables.
//
pub fn format(arena: Allocator, settings: *const Settings, value: *const Decimal) Allocator.Error!Formatted {
    var result: Formatted = .{ .kind = value.kind };
    var zero = false;
    var exponent: i64 = 0;
    switch (value.kind) {
        .nan => try append(arena, &result.number, .nan, "NaN"),
        .infinity => {
            result.negative = value.negative;
            try append(arena, &result.number, .infinity, "\u{221E}");
        },
        .finite => {
            var view = value.*;
            if (settings.style == .percent and view.digits.len > 0) view.exponent += 2;
            const rounded = try round_with_exponent(arena, settings, &view);
            exponent = rounded.exponent;
            const raw = rounded.raw;
            zero = raw.value.digits.len == 0;
            result.negative = value.negative;
            result.digits = raw.value.digits;
            result.exponent = raw.value.exponent + exponent;
            result.one = !zero and std.mem.eql(u8, raw.value.digits, "1") and result.exponent == 1 and raw.fraction_digits == 0;
            try append_digits(arena, &result.number, settings, &raw);
            if (settings.notation == .scientific or settings.notation == .engineering) {
                try append(arena, &result.inner, .exponent_separator, "E");
                if (exponent < 0) try append(arena, &result.inner, .exponent_minus_sign, "-");
                try append(arena, &result.inner, .exponent_integer, try std.fmt.allocPrint(arena, "{d}", .{@abs(exponent)}));
            }
        },
    }
    const sign = sign_of(settings.sign_display, value.kind, result.negative, zero);
    const is_currency = settings.style == .currency;
    // English compact patterns have no accounting form, so a compact number with a suffix takes
    // a minus sign.
    const accounting = is_currency and settings.currency_sign == .accounting and
        settings.currency_display != .name and !(settings.notation == .compact and exponent > 0) and sign == .minus;
    if (accounting) {
        try append(arena, &result.prefix, .literal, "(");
    } else if (sign == .minus) {
        try append(arena, &result.prefix, .minus_sign, "-");
    } else if (sign == .plus) {
        try append(arena, &result.prefix, .plus_sign, "+");
    }
    const facts = if (is_currency) currency_facts(&settings.currency) else undefined;
    if (is_currency and settings.currency_display != .name) {
        const shown = currency_text(settings, &facts);
        // The code may live in the caller's settings, so the part keeps its own copy.
        try append(arena, &result.prefix, .currency, try arena.dupe(u8, shown.text));
        if (shown.spaced and value.kind == .finite) {
            try result.prefix.append(arena, .{ .kind = .literal, .text = no_break_space, .spacing = true });
        }
    }
    const compact = settings.notation == .compact;
    if (compact and exponent > 0) {
        const index: usize = @intCast(@divExact(exponent, 3) - 1);
        // A currency symbol or code takes the short compact forms; a currency name the long ones.
        if (settings.compact_display == .long and (!is_currency or settings.currency_display == .name)) {
            try append(arena, &result.suffix, .literal, " ");
            try append(arena, &result.suffix, .compact, compact_long[index]);
        } else {
            try append(arena, &result.suffix, .compact, compact_short[index]);
        }
    }
    // A percent sign belongs to the decimal pattern, except in compact notation, where ICU
    // writes it as a unit after the number.
    const pattern_percent = settings.style == .percent or unit_is_pattern_percent(settings);
    if (pattern_percent and !compact) {
        try append(arena, &result.suffix, if (settings.style == .percent) .percent_sign else .unit, "%");
    }
    if (accounting) try append(arena, &result.suffix, .literal, ")");
    for ([_]bool{ result.one, false }, [_]*Parts{ &result.outer, &result.outer_other }) |one, outer| {
        if (pattern_percent and compact) {
            try append(arena, outer, .unit, "%");
        } else if (is_currency and settings.currency_display == .name) {
            try append(arena, outer, .literal, " ");
            try append(arena, outer, .currency, try arena.dupe(u8, if (one) facts.one else facts.other));
        } else if (settings.style == .unit and !pattern_percent) {
            try append_unit(arena, outer, try unit_text(arena, settings, one));
        }
    }
    return result;
}

fn append_unit(arena: Allocator, parts: *Parts, text: []const u8) Allocator.Error!void {
    if (text.len > 0 and text[0] == ' ') {
        try append(arena, parts, .literal, " ");
        try append(arena, parts, .unit, text[1..]);
    } else {
        try append(arena, parts, .unit, text);
    }
}

//
// A run of parts as one piece of a formatted string, before adjacent literals are merged.
//
const Pieces = std.ArrayList(Part);

fn utf16_length(text: []const u8) usize {
    var count: usize = 0;
    var view = std.unicode.Utf8View.initUnchecked(text);
    var iterator = view.iterator();
    while (iterator.nextCodepoint()) |code_point| count += if (code_point >= 0x10000) 2 else 1;
    return count;
}

fn pieces_length(pieces: []const Part) usize {
    var count: usize = 0;
    for (pieces) |piece| count += utf16_length(piece.text);
    return count;
}

//
// The parts formatToParts reports for pieces: everything between two fields is one literal, and
// a part is from the start or the end of a range when it lies inside that number's span (in
// UTF-16 units, as ICU counts), else shared.
//
fn flatten(arena: Allocator, pieces: []const Part, spans: ?[2][2]usize) Allocator.Error!Parts {
    var parts: Parts = .empty;
    var position: usize = 0;
    var index: usize = 0;
    while (index < pieces.len) {
        const start = position;
        const kind = pieces[index].kind;
        var text = pieces[index].text;
        position += utf16_length(text);
        index += 1;
        if (kind == .literal) {
            while (index < pieces.len and pieces[index].kind == .literal) : (index += 1) {
                text = try std.mem.concat(arena, u8, &.{ text, pieces[index].text });
                position += utf16_length(pieces[index].text);
            }
        }
        var source: Source = .shared;
        if (spans) |both| {
            if (start >= both[0][0] and position <= both[0][1]) {
                source = .start_range;
            } else if (start >= both[1][0] and position <= both[1][1]) {
                source = .end_range;
            }
        }
        try parts.append(arena, .{ .kind = kind, .text = text, .source = source });
    }
    return parts;
}

//
// The parts of one formatted number, in order.
//
pub fn parts_of(arena: Allocator, formatted: *const Formatted) Allocator.Error!Parts {
    var pieces: Pieces = .empty;
    for ([_]*const Parts{ &formatted.prefix, &formatted.number, &formatted.inner, &formatted.suffix, &formatted.outer }) |run| {
        try pieces.appendSlice(arena, run.items);
    }
    return flatten(arena, pieces.items, null);
}

//
// The text of parts.
//
pub fn text_of(arena: Allocator, parts: []const Part) Allocator.Error![]u8 {
    var text: std.ArrayList(u8) = .empty;
    for (parts) |part| try text.appendSlice(arena, part.text);
    return text.items;
}

//
// Whether two affixes are the same, apart from the spacing a currency puts before digits.
//
fn same_parts(left: []const Part, right: []const Part) bool {
    var left_index: usize = 0;
    var right_index: usize = 0;
    while (true) {
        while (left_index < left.len and left[left_index].spacing) left_index += 1;
        while (right_index < right.len and right[right_index].spacing) right_index += 1;
        if (left_index == left.len or right_index == right.len) return left_index == left.len and right_index == right.len;
        const a = left[left_index];
        const b = right[right_index];
        if (a.kind != b.kind or !std.mem.eql(u8, a.text, b.text)) return false;
        left_index += 1;
        right_index += 1;
    }
}

//
// The code points of an affix, without the spacing before a currency's digits.
//
fn affix_code_points(runs: []const []const Part) usize {
    var count: usize = 0;
    for (runs) |run| {
        for (run) |part| {
            if (!part.spacing) count += std.unicode.utf8CountCodepoints(part.text) catch part.text.len;
        }
    }
    return count;
}

fn affix_length(run: []const Part) usize {
    var count: usize = 0;
    for (run) |part| {
        if (!part.spacing) count += utf16_length(part.text);
    }
    return count;
}

//
// Whether two formatted numbers have the same rounded value, which a range writes once, as
// approximately that value.
//
pub fn same_value(left: *const Formatted, right: *const Formatted, equal_before_rounding: bool) bool {
    if (left.kind == .nan or right.kind == .nan) return false;
    // ICU writes a range as one value only when every affix is the same.
    if (!same_parts(left.prefix.items, right.prefix.items) or !same_parts(left.suffix.items, right.suffix.items) or
        !same_parts(left.inner.items, right.inner.items)) return false;
    // Then when the inputs were equal (compared as ICU holds them) or the rounded values are
    // exactly the same, sign included.
    if (equal_before_rounding) return true;
    if (left.kind != right.kind or left.negative != right.negative) return false;
    if (left.kind == .infinity) return true;
    return std.mem.eql(u8, left.digits, right.digits) and (left.digits.len == 0 or left.exponent == right.exponent);
}

//
// FormatApproximately: the number with "~" where its sign goes. An accounting negative, which
// has no sign, gets none.
//
fn approximately(arena: Allocator, formatted: *const Formatted) Allocator.Error!Parts {
    var pieces: Pieces = .empty;
    const accounting = formatted.prefix.items.len > 0 and formatted.prefix.items[0].kind == .literal;
    if (!accounting) try pieces.append(arena, .{ .kind = .approximately_sign, .text = "~" });
    for ([_]*const Parts{ &formatted.prefix, &formatted.number, &formatted.inner, &formatted.suffix, &formatted.outer }) |run| {
        try pieces.appendSlice(arena, run.items);
    }
    return flatten(arena, pieces.items, null);
}

//
// PartitionNumberRangePattern for two formatted numbers, the way ICU's range formatter writes
// them in English: the outer run (a unit or currency name) once, with the plural category
// other; the middle run (sign, currency, percent sign and compact suffix) once when it is the
// same on both sides and longer than one character; a dash between the rest, with spaces when
// anything but the digits is repeated.
//
pub fn range_parts(arena: Allocator, start: *const Formatted, end: *const Formatted, equal_before_rounding: bool) Allocator.Error!Parts {
    if (same_value(start, end, equal_before_rounding)) return approximately(arena, start);
    const share_middle = same_parts(start.prefix.items, end.prefix.items) and same_parts(start.suffix.items, end.suffix.items) and
        affix_code_points(&.{ start.prefix.items, start.suffix.items }) > 1;
    const spaced = (!share_middle and affix_code_points(&.{ start.prefix.items, start.suffix.items }) > 0) or start.inner.items.len > 0;
    const infix = if (spaced) " \u{2013} " else "\u{2013}";
    var pieces: Pieces = .empty;
    // ICU counts where each number starts without the spacing a shared currency adds.
    var prefix_length: usize = 0;
    if (share_middle) {
        try pieces.appendSlice(arena, start.prefix.items);
        prefix_length = affix_length(start.prefix.items);
    }
    const first = pieces.items.len;
    if (!share_middle) try pieces.appendSlice(arena, start.prefix.items);
    try pieces.appendSlice(arena, start.number.items);
    try pieces.appendSlice(arena, start.inner.items);
    if (!share_middle) try pieces.appendSlice(arena, start.suffix.items);
    const start_length = pieces_length(pieces.items[first..]);
    try pieces.append(arena, .{ .kind = .literal, .text = infix });
    const second = pieces.items.len;
    if (!share_middle) try pieces.appendSlice(arena, end.prefix.items);
    try pieces.appendSlice(arena, end.number.items);
    try pieces.appendSlice(arena, end.inner.items);
    if (!share_middle) try pieces.appendSlice(arena, end.suffix.items);
    const end_length = pieces_length(pieces.items[second..]);
    if (share_middle) try pieces.appendSlice(arena, end.suffix.items);
    try pieces.appendSlice(arena, end.outer_other.items);
    const end_start = prefix_length + start_length + utf16_length(infix);
    return flatten(arena, pieces.items, .{ .{ prefix_length, prefix_length + start_length }, .{ end_start, end_start + end_length } });
}

//
// English plural rules: cardinal one for exactly 1 with no fraction digits shown, and ordinal
// one, two and few by the last digits of an integer.
//
pub const PluralCategory = enum {
    one,
    two,
    few,
    other,

    pub fn name(category: PluralCategory) []const u8 {
        return @tagName(category);
    }
};

pub fn ordinal_category(formatted: *const Formatted) PluralCategory {
    if (formatted.kind != .finite or formatted.digits.len == 0) return .other;
    // The value is an integer: 0.digits times ten to exponent, exponent at least the digit count.
    if (formatted.exponent < formatted.digits.len) return .other;
    const last = last_two_digits(formatted);
    const ones = last % 10;
    const tens = last % 100;
    if (ones == 1 and tens != 11) return .one;
    if (ones == 2 and tens != 12) return .two;
    if (ones == 3 and tens != 13) return .few;
    return .other;
}

fn last_two_digits(formatted: *const Formatted) u32 {
    var result: u32 = 0;
    var power: i64 = 1;
    while (power >= 0) : (power -= 1) {
        const index = formatted.exponent - 1 - power;
        const digit: u32 = if (index < 0 or index >= formatted.digits.len) 0 else formatted.digits[@intCast(index)] - '0';
        result = result * 10 + digit;
    }
    return result;
}

test {
    _ = @import("intl-number-pattern.test.zig");
}
