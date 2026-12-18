//
// Date patterns for Intl.DateTimeFormat: a port of ICU's DateTimePatternGenerator for English.
// It turns a skeleton (the fields wanted, such as "yMMMd" or "jmm") into the pattern node 26
// formats with ("MMM d, y", "h:mm a"), by finding the nearest entry in English's table of
// patterns, adjusting the widths of its fields to the ones asked for, and joining a date and a
// time pattern, or appending a missing field, the way ICU does. Also here: the skeleton of a
// pattern (ICU's staticGetSkeleton) and V8's hour-cycle rewrites. See docs/intl.md.
//

const std = @import("std");
const table = @import("intl-date-table.zig");

//
// A calendar Intl.DateTimeFormat supports, and the pattern data English formats it with: the
// Gregorian calendar's own, or root's ISO 8601 data, which English has none of its own for.
// Both calendars count days and months the same way; they differ only in their patterns.
//
pub const CalendarSystem = enum {
    gregory,
    iso8601,

    //
    // The calendar named by a supported calendar identifier, the Gregorian one for any other.
    //
    pub fn of_name(name: []const u8) CalendarSystem {
        std.debug.assert(name.len < 1024);
        if (std.mem.eql(u8, name, "iso8601")) {
            return .iso8601;
        }
        return .gregory;
    }

    pub fn data(system: CalendarSystem) *const CalendarData {
        std.debug.assert(@intFromEnum(system) < calendar_data.len);
        return &calendar_data[@intFromEnum(system)];
    }
};

//
// One calendar's patterns: the standard time and date patterns, the skeleton table, the append
// items and the interval patterns. The glue between a date and a time is always English's
// Gregorian glue, as ICU gives it.
//
pub const CalendarData = struct {
    patterns: *const [8][]const u8,
    available_formats: []const [2][]const u8,
    append_items: *const [16]?[]const u8,
    intervals: []const table.Interval,
    interval_fallback: []const u8,
};

const calendar_data = [2]CalendarData{
    .{
        .patterns = &table.patterns,
        .available_formats = &table.available_formats,
        .append_items = &table.append_items,
        .intervals = &table.intervals,
        .interval_fallback = table.interval_fallback,
    },
    .{
        .patterns = &table.iso8601_patterns,
        .available_formats = &table.iso8601_available_formats,
        .append_items = &table.iso8601_append_items,
        .intervals = &table.iso8601_intervals,
        .interval_fallback = table.iso8601_interval_fallback,
    },
};

//
// A short string with its storage inline. Patterns are short, so a fixed capacity is enough;
// anything past it is cut off.
//
pub const Text = struct {
    pub const capacity = 320;

    bytes: [capacity]u8 = undefined,
    len: usize = 0,

    pub fn of(text: []const u8) Text {
        var result: Text = .{};
        result.append(text);
        return result;
    }

    pub fn slice(text: *const Text) []const u8 {
        return text.bytes[0..text.len];
    }

    pub fn append(text: *Text, more: []const u8) void {
        const count = @min(more.len, capacity - text.len);
        @memcpy(text.bytes[text.len..][0..count], more[0..count]);
        text.len += count;
    }

    pub fn append_byte(text: *Text, byte: u8) void {
        if (text.len < capacity) {
            text.bytes[text.len] = byte;
            text.len += 1;
        }
    }

    pub fn append_repeated(text: *Text, byte: u8, count: usize) void {
        for (0..count) |_| text.append_byte(byte);
    }
};

//
// The generator's fields, in ICU's order.
//
pub const field = struct {
    pub const era = 0;
    pub const year = 1;
    pub const quarter = 2;
    pub const month = 3;
    pub const week_of_year = 4;
    pub const week_of_month = 5;
    pub const weekday = 6;
    pub const day_of_year = 7;
    pub const day_of_week_in_month = 8;
    pub const day = 9;
    pub const day_period = 10;
    pub const hour = 11;
    pub const minute = 12;
    pub const second = 13;
    pub const fractional_second = 14;
    pub const zone = 15;
    pub const count = 16;
};

const date_mask: u32 = (1 << field.day_period) - 1;
const time_mask: u32 = (1 << field.count) - 1 - date_mask;
const second_and_fraction_mask: u32 = (1 << field.second) | (1 << field.fractional_second);
const fraction_mask: u32 = 1 << field.fractional_second;

const numeric: i16 = 0x100;
const delta: i16 = 0x10;
const narrow: i16 = -0x101;
const shorter: i16 = -0x102;
const short: i16 = -0x103;
const long: i16 = -0x104;
const extra_field = 0x10000;
const missing_field = 0x1000;

//
// One pattern letter at one width: its field, its kind (numeric kinds are positive and grow with
// the width; text kinds are negative), and the shortest run of the letter it covers. The rows of
// a letter stand together, shortest first, as in ICU's dtTypes.
//
const Row = struct { letter: u8, field: u8, kind: i16, min_length: u8 };

const rows = [_]Row{
    .{ .letter = 'G', .field = field.era, .kind = short, .min_length = 1 },
    .{ .letter = 'G', .field = field.era, .kind = long, .min_length = 4 },
    .{ .letter = 'G', .field = field.era, .kind = narrow, .min_length = 5 },
    .{ .letter = 'y', .field = field.year, .kind = numeric, .min_length = 1 },
    .{ .letter = 'Y', .field = field.year, .kind = numeric + delta, .min_length = 1 },
    .{ .letter = 'u', .field = field.year, .kind = numeric + 2 * delta, .min_length = 1 },
    .{ .letter = 'r', .field = field.year, .kind = numeric + 3 * delta, .min_length = 1 },
    .{ .letter = 'U', .field = field.year, .kind = short, .min_length = 1 },
    .{ .letter = 'U', .field = field.year, .kind = long, .min_length = 4 },
    .{ .letter = 'U', .field = field.year, .kind = narrow, .min_length = 5 },
    .{ .letter = 'Q', .field = field.quarter, .kind = numeric, .min_length = 1 },
    .{ .letter = 'Q', .field = field.quarter, .kind = short, .min_length = 3 },
    .{ .letter = 'Q', .field = field.quarter, .kind = long, .min_length = 4 },
    .{ .letter = 'Q', .field = field.quarter, .kind = narrow, .min_length = 5 },
    .{ .letter = 'q', .field = field.quarter, .kind = numeric + delta, .min_length = 1 },
    .{ .letter = 'q', .field = field.quarter, .kind = short - delta, .min_length = 3 },
    .{ .letter = 'q', .field = field.quarter, .kind = long - delta, .min_length = 4 },
    .{ .letter = 'q', .field = field.quarter, .kind = narrow - delta, .min_length = 5 },
    .{ .letter = 'M', .field = field.month, .kind = numeric, .min_length = 1 },
    .{ .letter = 'M', .field = field.month, .kind = short, .min_length = 3 },
    .{ .letter = 'M', .field = field.month, .kind = long, .min_length = 4 },
    .{ .letter = 'M', .field = field.month, .kind = narrow, .min_length = 5 },
    .{ .letter = 'L', .field = field.month, .kind = numeric + delta, .min_length = 1 },
    .{ .letter = 'L', .field = field.month, .kind = short - delta, .min_length = 3 },
    .{ .letter = 'L', .field = field.month, .kind = long - delta, .min_length = 4 },
    .{ .letter = 'L', .field = field.month, .kind = narrow - delta, .min_length = 5 },
    .{ .letter = 'l', .field = field.month, .kind = numeric + delta, .min_length = 1 },
    .{ .letter = 'w', .field = field.week_of_year, .kind = numeric, .min_length = 1 },
    .{ .letter = 'W', .field = field.week_of_month, .kind = numeric, .min_length = 1 },
    .{ .letter = 'E', .field = field.weekday, .kind = short, .min_length = 1 },
    .{ .letter = 'E', .field = field.weekday, .kind = long, .min_length = 4 },
    .{ .letter = 'E', .field = field.weekday, .kind = narrow, .min_length = 5 },
    .{ .letter = 'E', .field = field.weekday, .kind = shorter, .min_length = 6 },
    .{ .letter = 'c', .field = field.weekday, .kind = numeric + 2 * delta, .min_length = 1 },
    .{ .letter = 'c', .field = field.weekday, .kind = short - 2 * delta, .min_length = 3 },
    .{ .letter = 'c', .field = field.weekday, .kind = long - 2 * delta, .min_length = 4 },
    .{ .letter = 'c', .field = field.weekday, .kind = narrow - 2 * delta, .min_length = 5 },
    .{ .letter = 'c', .field = field.weekday, .kind = shorter - 2 * delta, .min_length = 6 },
    .{ .letter = 'e', .field = field.weekday, .kind = numeric + delta, .min_length = 1 },
    .{ .letter = 'e', .field = field.weekday, .kind = short - delta, .min_length = 3 },
    .{ .letter = 'e', .field = field.weekday, .kind = long - delta, .min_length = 4 },
    .{ .letter = 'e', .field = field.weekday, .kind = narrow - delta, .min_length = 5 },
    .{ .letter = 'e', .field = field.weekday, .kind = shorter - delta, .min_length = 6 },
    .{ .letter = 'd', .field = field.day, .kind = numeric, .min_length = 1 },
    .{ .letter = 'g', .field = field.day, .kind = numeric + delta, .min_length = 1 },
    .{ .letter = 'D', .field = field.day_of_year, .kind = numeric, .min_length = 1 },
    .{ .letter = 'F', .field = field.day_of_week_in_month, .kind = numeric, .min_length = 1 },
    .{ .letter = 'a', .field = field.day_period, .kind = short, .min_length = 1 },
    .{ .letter = 'a', .field = field.day_period, .kind = long, .min_length = 4 },
    .{ .letter = 'a', .field = field.day_period, .kind = narrow, .min_length = 5 },
    .{ .letter = 'b', .field = field.day_period, .kind = short - delta, .min_length = 1 },
    .{ .letter = 'b', .field = field.day_period, .kind = long - delta, .min_length = 4 },
    .{ .letter = 'b', .field = field.day_period, .kind = narrow - delta, .min_length = 5 },
    .{ .letter = 'B', .field = field.day_period, .kind = short - 3 * delta, .min_length = 1 },
    .{ .letter = 'B', .field = field.day_period, .kind = long - 3 * delta, .min_length = 4 },
    .{ .letter = 'B', .field = field.day_period, .kind = narrow - 3 * delta, .min_length = 5 },
    .{ .letter = 'H', .field = field.hour, .kind = numeric + 10 * delta, .min_length = 1 },
    .{ .letter = 'k', .field = field.hour, .kind = numeric + 11 * delta, .min_length = 1 },
    .{ .letter = 'h', .field = field.hour, .kind = numeric, .min_length = 1 },
    .{ .letter = 'K', .field = field.hour, .kind = numeric + delta, .min_length = 1 },
    .{ .letter = 'J', .field = field.hour, .kind = numeric + 5 * delta, .min_length = 1 },
    .{ .letter = 'j', .field = field.hour, .kind = numeric + 6 * delta, .min_length = 1 },
    .{ .letter = 'C', .field = field.hour, .kind = numeric + 7 * delta, .min_length = 1 },
    .{ .letter = 'm', .field = field.minute, .kind = numeric, .min_length = 1 },
    .{ .letter = 's', .field = field.second, .kind = numeric, .min_length = 1 },
    .{ .letter = 'A', .field = field.second, .kind = numeric + delta, .min_length = 1 },
    .{ .letter = 'S', .field = field.fractional_second, .kind = numeric, .min_length = 1 },
    .{ .letter = 'v', .field = field.zone, .kind = short - 2 * delta, .min_length = 1 },
    .{ .letter = 'v', .field = field.zone, .kind = long - 2 * delta, .min_length = 4 },
    .{ .letter = 'z', .field = field.zone, .kind = short, .min_length = 1 },
    .{ .letter = 'z', .field = field.zone, .kind = long, .min_length = 4 },
    .{ .letter = 'Z', .field = field.zone, .kind = narrow - delta, .min_length = 1 },
    .{ .letter = 'Z', .field = field.zone, .kind = long - delta, .min_length = 4 },
    .{ .letter = 'Z', .field = field.zone, .kind = short - delta, .min_length = 5 },
    .{ .letter = 'O', .field = field.zone, .kind = short - delta, .min_length = 1 },
    .{ .letter = 'O', .field = field.zone, .kind = long - delta, .min_length = 4 },
    .{ .letter = 'V', .field = field.zone, .kind = short - delta, .min_length = 1 },
    .{ .letter = 'V', .field = field.zone, .kind = long - delta, .min_length = 2 },
    .{ .letter = 'V', .field = field.zone, .kind = long - 1 - delta, .min_length = 3 },
    .{ .letter = 'V', .field = field.zone, .kind = long - 2 - delta, .min_length = 4 },
    .{ .letter = 'X', .field = field.zone, .kind = narrow - delta, .min_length = 1 },
    .{ .letter = 'X', .field = field.zone, .kind = short - delta, .min_length = 2 },
    .{ .letter = 'X', .field = field.zone, .kind = long - delta, .min_length = 4 },
    .{ .letter = 'x', .field = field.zone, .kind = narrow - delta, .min_length = 1 },
    .{ .letter = 'x', .field = field.zone, .kind = short - delta, .min_length = 2 },
    .{ .letter = 'x', .field = field.zone, .kind = long - delta, .min_length = 4 },
};

//
// One letter per field, the generator's simplest entries (ICU's canonical items).
//
const canonical_items = "GyQMwWEDFdaHmsSv";

//
// What the generator appends after a field it had to add, by field: the field's English name.
//
const field_names = [field.count][]const u8{
    "era",           "year",        "quarter", "month",                "week",   "week of month",
    "day of the week", "day of year", "weekday of the month", "day", "AM/PM",  "hour",
    "minute",        "second",      "",        "time zone",
};

pub fn is_letter(byte: u8) bool {
    return (byte >= 'A' and byte <= 'Z') or (byte >= 'a' and byte <= 'z');
}

//
// A pattern split into tokens, as ICU's FormatParser does: a run of one letter is a token, and
// any other character (all of its UTF-8 bytes) is a token by itself. ICU keeps 50 at most.
//
pub const Tokens = struct {
    pub const capacity = 50;

    items: [capacity][]const u8 = undefined,
    count: usize = 0,

    pub fn of(pattern: []const u8) Tokens {
        var tokens: Tokens = .{};
        var position: usize = 0;
        while (position < pattern.len and tokens.count < capacity) {
            const first = pattern[position];
            var end = position + 1;
            if (is_letter(first)) {
                while (end < pattern.len and pattern[end] == first) end += 1;
            } else if (first >= 0x80) {
                while (end < pattern.len and pattern[end] & 0xC0 == 0x80) end += 1;
            }
            tokens.items[tokens.count] = pattern[position..end];
            tokens.count += 1;
            position = end;
        }
        return tokens;
    }

    //
    // The quoted text that starts at token index, through its closing quote, with doubled quotes
    // inside it kept as they are. Moves index to the closing quote.
    //
    fn quote_literal(tokens: *const Tokens, index: *usize) []const u8 {
        var i = index.*;
        const start = tokens.items[i].ptr;
        var end = tokens.items[i].ptr + tokens.items[i].len;
        if (tokens.items[i][0] == '\'') i += 1;
        while (i < tokens.count) {
            const token = tokens.items[i];
            if (token[0] == '\'') {
                if (i + 1 < tokens.count and tokens.items[i + 1][0] == '\'') {
                    end = tokens.items[i + 1].ptr + tokens.items[i + 1].len;
                    i += 2;
                    continue;
                }
                end = token.ptr + token.len;
                break;
            }
            end = token.ptr + token.len;
            i += 1;
        }
        index.* = i;
        return start[0 .. end - start];
    }

    //
    // Whether token is punctuation that separates fields. (ICU's check reads its "." case from
    // the token list's first token rather than this one; this keeps that.)
    //
    fn is_separator(tokens: *const Tokens, token: []const u8) bool {
        for (token, 0..) |byte, i| {
            switch (byte) {
                '\'', '\\', ' ', ':', '"', ',', '-' => continue,
                else => {
                    if (i < tokens.count and tokens.items[i][0] == '.') continue;
                    return false;
                },
            }
        }
        return true;
    }
};

//
// The row a run of one letter falls in, or null if the token is not such a run or its letter is
// not a pattern letter.
//
fn row_of(token: []const u8) ?usize {
    if (token.len == 0 or !is_letter(token[0])) return null;
    const letter = token[0];
    for (token[1..]) |byte| if (byte != letter) return null;
    var i: usize = 0;
    while (i < rows.len) : (i += 1) {
        if (rows[i].letter != letter) continue;
        if (i + 1 >= rows.len or rows[i + 1].letter != letter) return i;
        if (rows[i + 1].min_length <= token.len) continue;
        return i;
    }
    return null;
}

//
// A letter and a length for each field, as in a skeleton.
//
const Fields = struct {
    letters: [field.count]u8 = [_]u8{0} ** field.count,
    lengths: [field.count]u8 = [_]u8{0} ** field.count,

    fn put(fields: *Fields, index: usize, letter: u8, length: usize) void {
        fields.letters[index] = letter;
        fields.lengths[index] = @intCast(@min(length, 255));
    }

    fn is_empty(fields: *const Fields, index: usize) bool {
        return fields.lengths[index] == 0;
    }

    fn append_to(fields: *const Fields, text: *Text) void {
        for (0..field.count) |index| text.append_repeated(fields.letters[index], fields.lengths[index]);
    }

    fn first_letter(fields: *const Fields) u8 {
        for (0..field.count) |index| if (fields.lengths[index] != 0) return fields.letters[index];
        return 0;
    }

    fn eql(a: *const Fields, b: *const Fields) bool {
        return std.mem.eql(u8, &a.letters, &b.letters) and std.mem.eql(u8, &a.lengths, &b.lengths);
    }
};

//
// What a skeleton or pattern asks for (ICU's PtnSkeleton): the kind of each field, the fields as
// written, and the fields at their base widths.
//
pub const Skeleton = struct {
    kinds: [field.count]i16 = [_]i16{0} ** field.count,
    original: Fields = .{},
    base: Fields = .{},
    added_day_period: bool = false,

    //
    // ICU's DateTimeMatcher::set.
    //
    pub fn of(pattern: []const u8) Skeleton {
        var skeleton: Skeleton = .{};
        const tokens = Tokens.of(pattern);
        var i: usize = 0;
        while (i < tokens.count) : (i += 1) {
            const token = tokens.items[i];
            if (token[0] == '\'') {
                _ = tokens.quote_literal(&i);
                continue;
            }
            const index = row_of(token) orelse continue;
            const row = rows[index];
            skeleton.original.put(row.field, token[0], token.len);
            skeleton.base.put(row.field, row.letter, row.min_length);
            skeleton.kinds[row.field] = if (row.kind > 0) row.kind + @as(i16, @intCast(token.len)) else row.kind;
        }
        if (!skeleton.original.is_empty(field.minute) and !skeleton.original.is_empty(field.fractional_second) and
            skeleton.original.is_empty(field.second))
        {
            skeleton.original.put(field.second, 's', 1);
            skeleton.base.put(field.second, 's', 1);
            skeleton.kinds[field.second] = numeric + 1;
        }
        if (!skeleton.original.is_empty(field.hour)) {
            const hour = skeleton.original.letters[field.hour];
            if (hour == 'h' or hour == 'K') {
                if (skeleton.original.is_empty(field.day_period)) {
                    skeleton.original.put(field.day_period, 'a', 1);
                    skeleton.base.put(field.day_period, 'a', 1);
                    skeleton.kinds[field.day_period] = short;
                    skeleton.added_day_period = true;
                }
            } else if (!skeleton.original.is_empty(field.day_period)) {
                skeleton.original.put(field.day_period, 0, 0);
                skeleton.base.put(field.day_period, 0, 0);
                skeleton.kinds[field.day_period] = 0;
            }
        }
        return skeleton;
    }

    fn field_mask(skeleton: *const Skeleton) u32 {
        var mask: u32 = 0;
        for (0..field.count) |index| {
            if (skeleton.kinds[index] != 0) mask |= @as(u32, 1) << @intCast(index);
        }
        return mask;
    }

    //
    // ICU's getSkeleton: the fields as written, without an "a" the skeleton added itself.
    //
    pub fn text(skeleton: *const Skeleton) Text {
        var result: Text = .{};
        skeleton.original.append_to(&result);
        if (skeleton.added_day_period) {
            if (std.mem.indexOfScalar(u8, result.slice(), 'a')) |position| {
                std.mem.copyForwards(u8, result.bytes[position .. result.len - 1], result.bytes[position + 1 .. result.len]);
                result.len -= 1;
            }
        }
        return result;
    }
};

const Distance = struct { missing: u32 = 0, extra: u32 = 0 };

fn distance_between(request: *const Skeleton, other: *const Skeleton, include_mask: u32, info: *Distance) i32 {
    var result: i32 = 0;
    info.* = .{};
    for (0..field.count) |index| {
        const bit = @as(u32, 1) << @intCast(index);
        const mine: i32 = if (include_mask & bit == 0) 0 else request.kinds[index];
        const theirs: i32 = other.kinds[index];
        if (mine == theirs) continue;
        if (mine == 0) {
            result += extra_field;
            info.extra |= bit;
        } else if (theirs == 0) {
            result += missing_field;
            info.missing |= bit;
        } else {
            result += @intCast(@abs(mine - theirs));
        }
    }
    return result;
}

//
// An entry of the generator's table.
//
const Entry = struct {
    skeleton: Skeleton,
    pattern: []const u8,
    specified: bool,
};

const max_entries = 128;

//
// The table, in the order ICU's PatternMap iterates it: by the first letter of each entry's base
// skeleton (A to Z, then a to z), and within a letter in the order the entries were added.
//
const Map = struct {
    entries: [max_entries]Entry = undefined,
    buckets: [max_entries]u8 = undefined,
    count: usize = 0,

    fn bucket_of(letter: u8) u8 {
        return if (letter >= 'a') 26 + (letter - 'a') else letter - 'A';
    }

    fn find_base(map: *const Map, base: *const Fields) ?usize {
        for (map.entries[0..map.count], 0..) |*entry, i| {
            if (entry.skeleton.base.eql(base)) return i;
        }
        return null;
    }

    fn find_original(map: *const Map, original: *const Fields) ?usize {
        for (map.entries[0..map.count], 0..) |*entry, i| {
            if (entry.skeleton.original.eql(original)) return i;
        }
        return null;
    }

    //
    // ICU's addPatternWithOptionalSkeleton followed by PatternMap::add.
    //
    fn add(map: *Map, pattern: []const u8, skeleton_text: ?[]const u8, override: bool) void {
        const skeleton = Skeleton.of(skeleton_text orelse pattern);
        if (map.find_base(&skeleton.base)) |index| {
            if (!map.entries[index].specified or (skeleton_text != null and !override)) {
                if (!override) return;
            }
        }
        if (map.find_original(&skeleton.original)) |index| {
            if (!override or (skeleton_text != null and map.entries[index].specified)) return;
        }
        for (map.entries[0..map.count]) |*entry| {
            if (entry.skeleton.base.eql(&skeleton.base) and std.mem.eql(i16, &entry.skeleton.kinds, &skeleton.kinds)) {
                entry.pattern = pattern;
                entry.specified = skeleton_text != null;
                return;
            }
        }
        map.entries[map.count] = .{ .skeleton = skeleton, .pattern = pattern, .specified = skeleton_text != null };
        map.buckets[map.count] = bucket_of(skeleton.base.first_letter());
        map.count += 1;
    }

    //
    // Orders the entries the way ICU iterates them. A stable sort by bucket keeps insertion
    // order within a bucket.
    //
    fn order(map: *Map) void {
        var i: usize = 1;
        while (i < map.count) : (i += 1) {
            const entry = map.entries[i];
            const bucket = map.buckets[i];
            var j = i;
            while (j > 0 and map.buckets[j - 1] > bucket) : (j -= 1) {
                map.entries[j] = map.entries[j - 1];
                map.buckets[j] = map.buckets[j - 1];
            }
            map.entries[j] = entry;
            map.buckets[j] = bucket;
        }
    }
};

fn build_map(system: CalendarSystem) Map {
    @setEvalBranchQuota(20_000_000);
    const data = system.data();
    var map: Map = .{};
    for (canonical_items, 0..) |_, i| map.add(canonical_items[i .. i + 1], null, false);
    for (data.patterns) |pattern| map.add(pattern, null, false);
    for (data.available_formats) |entry| map.add(entry[1], entry[0], true);
    map.order();
    return map;
}

//
// Each calendar's table, by CalendarSystem.
//
const pattern_maps = [2]Map{ build_map(.gregory), build_map(.iso8601) };

pub const Options = struct {
    //
    // Keep the hour's width from the skeleton (ICU's UDATPG_MATCH_HOUR_FIELD_LENGTH), as V8 asks
    // for components; otherwise the matched pattern's width is kept.
    //
    match_hour_length: bool = false,

    //
    // The calendar whose skeleton table and append items to use.
    //
    calendar: CalendarSystem = .gregory,
};

const fix_fractional_seconds = 1 << 1;
const skeleton_uses_cap_j = 1 << 2;

//
// The state of one getBestPattern call: the request, and the hour letter of the locale's hour
// cycle.
//
const Search = struct {
    request: Skeleton,
    hour_letter: u8,
    flags: u32,
    options: Options,
    info: Distance = .{},

    fn best_raw(search: *Search, include_mask: u32, specified: *?*const Skeleton) []const u8 {
        var best_distance: i32 = std.math.maxInt(i32);
        var best_missing: i64 = -1;
        var best: []const u8 = "";
        var temporary: Distance = .{};
        specified.* = null;
        const pattern_map = &pattern_maps[@intFromEnum(search.options.calendar)];
        for (pattern_map.entries[0..pattern_map.count]) |*trial| {
            const distance = distance_between(&search.request, &trial.skeleton, include_mask, &temporary);
            if (distance < best_distance or (distance == best_distance and best_missing < temporary.missing)) {
                best_distance = distance;
                best_missing = temporary.missing;
                const found = pattern_map.find_original(&trial.skeleton.original).?;
                best = pattern_map.entries[found].pattern;
                specified.* = if (pattern_map.entries[found].specified) &pattern_map.entries[found].skeleton else null;
                search.info = temporary;
                if (distance == 0) break;
            }
        }
        return best;
    }

    //
    // ICU's adjustFieldTypes: rewrites the fields of a matched pattern to the letters and widths
    // asked for.
    //
    fn adjust(search: *const Search, pattern: []const u8, specified: ?*const Skeleton, flags: u32) Text {
        var result: Text = .{};
        const tokens = Tokens.of(pattern);
        var i: usize = 0;
        while (i < tokens.count) : (i += 1) {
            const token = tokens.items[i];
            if (token[0] == '\'') {
                result.append(tokens.quote_literal(&i));
                continue;
            }
            if (tokens.is_separator(token)) {
                result.append(token);
                continue;
            }
            const index = row_of(token) orelse {
                result.append(token);
                continue;
            };
            const row = rows[index];
            const type_value = row.field;
            const request = &search.request;
            if (flags & fix_fractional_seconds != 0 and type_value == field.second) {
                result.append(token);
                result.append(".");
                result.append_repeated(request.original.letters[field.fractional_second], request.original.lengths[field.fractional_second]);
                continue;
            }
            if (request.kinds[type_value] == 0) {
                result.append(token);
                continue;
            }
            const request_letter = request.original.letters[type_value];
            var request_length: usize = request.original.lengths[type_value];
            if (request_letter == 'E' and request_length < 3) request_length = 3;
            var length = request_length;
            if ((type_value == field.hour and !search.options.match_hour_length) or
                type_value == field.minute or type_value == field.second)
            {
                length = token.len;
            } else if (specified) |skeleton| {
                if (request_letter != 'c' and request_letter != 'e') {
                    const skeleton_length = skeleton.original.lengths[type_value];
                    const pattern_numeric = row.kind > 0;
                    const request_numeric = request.kinds[type_value] > 0;
                    if (skeleton_length == request_length or pattern_numeric != request_numeric) length = token.len;
                }
            }
            var letter = if (type_value != field.hour and type_value != field.month and type_value != field.weekday and
                (type_value != field.year or request_letter == 'Y')) request_letter else token[0];
            if (letter == 'E' and length < 3) letter = 'e';
            if (type_value == field.hour and search.hour_letter != 0) {
                const default = search.hour_letter;
                if (flags & skeleton_uses_cap_j != 0 or request_letter == default) {
                    letter = default;
                } else if (request_letter == 'h' and default == 'K') {
                    letter = 'K';
                } else if (request_letter == 'H' and default == 'k') {
                    letter = 'k';
                } else if (request_letter == 'k' and default == 'H') {
                    letter = 'H';
                } else if (request_letter == 'K' and default == 'h') {
                    letter = 'h';
                }
            }
            result.append_repeated(letter, length);
        }
        return result;
    }

    fn best_appending(search: *Search, missing_fields: u32) Text {
        var result: Text = .{};
        if (missing_fields == 0) return result;
        var specified: ?*const Skeleton = null;
        const raw = search.best_raw(missing_fields, &specified);
        result = search.adjust(raw, specified, search.flags);
        var last_missing: u32 = 0;
        while (search.info.missing != 0) {
            if (last_missing == search.info.missing) break;
            if (search.info.missing & second_and_fraction_mask == fraction_mask and
                missing_fields & second_and_fraction_mask == second_and_fraction_mask)
            {
                result = search.adjust(result.slice(), specified, search.flags | fix_fractional_seconds);
                search.info.missing &= ~fraction_mask;
                continue;
            }
            const starting = search.info.missing;
            const raw_more = search.best_raw(search.info.missing, &specified);
            const more = search.adjust(raw_more, specified, search.flags);
            const found = starting & ~search.info.missing;
            const top = top_bit(found);
            // ICU fills a field without an append item with "{0} ├{2}: {1}┤", and a field
            // without a display name with "F" and its number.
            const item = search.options.calendar.data().append_items[top] orelse "{0} \u{251C}{2}: {1}\u{2524}";
            var name: Text = .{};
            name.append("'");
            if (field_names[top].len == 0) {
                name.append_byte('F');
                if (top >= 10) name.append_byte('1');
                name.append_byte('0' + @as(u8, @intCast(top % 10)));
            } else {
                name.append(field_names[top]);
            }
            name.append("'");
            result = format(item, &.{ result.slice(), more.slice(), name.slice() });
            last_missing = search.info.missing;
        }
        return result;
    }
};

fn top_bit(mask: u32) usize {
    if (mask == 0) return 0;
    const top: usize = 31 - @clz(mask);
    return @min(top, field.zone);
}

//
// Fills a template's {0}, {1} and {2} with the given texts (ICU's SimpleFormatter for templates
// without apostrophes before braces).
//
pub fn format(template: []const u8, arguments: []const []const u8) Text {
    var result: Text = .{};
    var i: usize = 0;
    while (i < template.len) {
        if (template[i] == '{' and i + 2 < template.len and template[i + 2] == '}' and
            template[i + 1] >= '0' and template[i + 1] < '0' + arguments.len)
        {
            result.append(arguments[template[i + 1] - '0']);
            i += 3;
            continue;
        }
        result.append_byte(template[i]);
        i += 1;
    }
    return result;
}

//
// ICU's mapSkeletonMetacharacters: replaces j and C with the locale's hour and day-period
// letters, and J with H.
//
fn map_metacharacters(skeleton: []const u8, hour_letter: u8, flags: *u32) Text {
    var result: Text = .{};
    var quoted = false;
    var i: usize = 0;
    while (i < skeleton.len) : (i += 1) {
        const letter = skeleton[i];
        if (letter == '\'') {
            quoted = !quoted;
        } else if (!quoted) {
            if (letter == 'j' or letter == 'C') {
                var extra: usize = 0;
                while (i + 1 < skeleton.len and skeleton[i + 1] == letter) {
                    extra += 1;
                    i += 1;
                }
                const hour_length = 1 + (extra & 1);
                var day_period_length: usize = if (extra < 2) 1 else 3 + (extra >> 1);
                // English's preferred hour cycle is h12, with "a" for the day period.
                const hour = if (letter == 'j') hour_letter else 'h';
                if (hour == 'H' or hour == 'k') day_period_length = 0;
                result.append_repeated('a', day_period_length);
                result.append_repeated(hour, hour_length);
            } else if (letter == 'J') {
                result.append_byte('H');
                flags.* |= skeleton_uses_cap_j;
            } else {
                result.append_byte(letter);
            }
        }
    }
    return result;
}

//
// ICU's DateTimePatternGenerator::getBestPattern for English, whose hour cycle gives the hour
// letter: h, H, K or k.
//
pub fn best_pattern(skeleton: []const u8, hour_letter: u8, options: Options) Text {
    var flags: u32 = 0;
    const mapped = map_metacharacters(skeleton, hour_letter, &flags);
    var search: Search = .{
        .request = Skeleton.of(mapped.slice()),
        .hour_letter = hour_letter,
        .flags = flags,
        .options = options,
    };
    var specified: ?*const Skeleton = null;
    const best = search.best_raw(std.math.maxInt(u32), &specified);
    if (search.info.missing == 0 and search.info.extra == 0) return search.adjust(best, specified, flags);
    const needed = search.request.field_mask();
    const date_pattern = search.best_appending(needed & date_mask);
    const time_pattern = search.best_appending(needed & time_mask);
    if (date_pattern.len == 0) return time_pattern;
    if (time_pattern.len == 0) return date_pattern;
    const month_length = search.request.base.lengths[field.month];
    const style: usize = if (month_length == 4)
        (if (search.request.base.lengths[field.weekday] > 0) 0 else 1)
    else if (month_length == 3) 2 else 3;
    return format(table.at_time[style], &.{ time_pattern.slice(), date_pattern.slice() });
}

//
// ICU's staticGetSkeleton: the skeleton a pattern's fields make.
//
pub fn skeleton_of(pattern: []const u8) Text {
    const skeleton = Skeleton.of(pattern);
    return skeleton.text();
}

//
// An hour cycle and its letter.
//
pub const HourCycle = enum {
    h11,
    h12,
    h23,
    h24,

    pub fn letter(cycle: HourCycle) u8 {
        return switch (cycle) {
            .h11 => 'K',
            .h12 => 'h',
            .h23 => 'H',
            .h24 => 'k',
        };
    }

    pub fn of_letter(letter_byte: u8) ?HourCycle {
        return switch (letter_byte) {
            'K' => .h11,
            'h' => .h12,
            'H' => .h23,
            'k' => .h24,
            else => null,
        };
    }
};

//
// V8's ReplaceHourCycleInPattern: every hour letter outside quotes becomes the cycle's, with a
// space put before it where it follows a day.
//
pub fn replace_hour_cycle(pattern: []const u8, cycle: ?HourCycle) Text {
    const replacement = (cycle orelse return Text.of(pattern)).letter();
    var result: Text = .{};
    var replace = true;
    var last: u8 = 0;
    for (pattern) |byte| {
        switch (byte) {
            '\'' => {
                replace = !replace;
                result.append_byte(byte);
            },
            'H', 'h', 'K', 'k' => {
                if (replace and last == 'd') result.append_byte(' ');
                result.append_byte(if (replace) replacement else byte);
            },
            else => result.append_byte(byte),
        }
        last = byte;
    }
    return result;
}

//
// V8's HourCycleFromPattern: the cycle of the first hour letter outside quotes.
//
pub fn hour_cycle_of(pattern: []const u8) ?HourCycle {
    var quoted = false;
    for (pattern) |byte| {
        if (byte == '\'') {
            quoted = !quoted;
        } else if (!quoted) {
            if (HourCycle.of_letter(byte)) |cycle| return cycle;
        }
    }
    return null;
}

//
// V8's ReplaceSkeleton: drops the day period letters and turns every hour letter into the
// cycle's.
//
pub fn replace_skeleton_hour_cycle(skeleton: []const u8, cycle: HourCycle) Text {
    var result: Text = .{};
    for (skeleton) |byte| {
        switch (byte) {
            'a', 'b', 'B' => {},
            'h', 'H', 'K', 'k' => result.append_byte(cycle.letter()),
            else => result.append_byte(byte),
        }
    }
    return result;
}

test {
    _ = @import("intl-date-pattern.test.zig");
}
