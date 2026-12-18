//
// Formats a time with a date pattern, as node 26's ICU SimpleDateFormat does for English and the
// proleptic Gregorian calendar: each run of a pattern letter becomes a number or a name, quoted
// text is copied, and every field written is recorded with its pattern letter and position, for
// formatToParts and the spans of formatRangeToParts. As V8 does, U+202F (narrow no-break space,
// which English patterns put before AM and PM) becomes an ordinary space. See docs/intl.md.
//

const std = @import("std");
const date = @import("date.zig");
const table = @import("intl-date-table.zig");
const time_zone = @import("intl-time-zone.zig");
const CalendarSystem = @import("intl-date-pattern.zig").CalendarSystem;

//
// The pattern letters in the order ICU numbers its date format fields; a field's id is its
// letter's index here.
//
pub const field_letters = "GyMdkHmsSEDFwWahKzYeugAZvcLQqVUOXxrbB";

pub fn id_of(letter: u8) ?u8 {
    const index = std.mem.indexOfScalar(u8, field_letters, letter) orelse return null;
    return @intCast(index);
}

//
// A field written: its id and where it lies in the output, in bytes.
//
pub const Part = struct { id: u8, begin: usize, end: usize };

//
// Formatted text and the fields in it, in order.
//
pub const Output = struct {
    pub const capacity = 2048;
    pub const max_parts = 96;

    bytes: [capacity]u8 = undefined,
    len: usize = 0,
    parts: [max_parts]Part = undefined,
    part_count: usize = 0,

    pub fn slice(output: *const Output) []const u8 {
        return output.bytes[0..output.len];
    }

    pub fn field_parts(output: *const Output) []const Part {
        return output.parts[0..output.part_count];
    }

    //
    // Appends literal text, with U+202F written as a space.
    //
    pub fn append_literal(output: *Output, text: []const u8) void {
        var i: usize = 0;
        while (i < text.len) {
            if (std.mem.startsWith(u8, text[i..], "\u{202F}")) {
                output.append_byte(' ');
                i += 3;
                continue;
            }
            output.append_byte(text[i]);
            i += 1;
        }
    }

    fn append_byte(output: *Output, byte: u8) void {
        if (output.len < capacity) {
            output.bytes[output.len] = byte;
            output.len += 1;
        }
    }

    fn append(output: *Output, text: []const u8) void {
        for (text) |byte| output.append_byte(byte);
    }

    fn record(output: *Output, id: u8, begin: usize) void {
        if (output.len == begin or output.part_count == max_parts) return;
        output.parts[output.part_count] = .{ .id = id, .begin = begin, .end = output.len };
        output.part_count += 1;
    }
};

//
// The calendar fields of a time in a time zone.
//
pub const Calendar = struct {
    year: i64,
    month: u8,
    day: u8,
    weekday: u8,
    day_of_year: u16,
    hour: u8,
    minute: u8,
    second: u8,
    millisecond: u16,
    millisecond_in_day: u32,
    time: f64,
    zone: time_zone.TimeZone,

    //
    // Whether eras have names. ICU writes an ISO 8601 date's era as nothing, so a pattern's G
    // field adds no text and no part there.
    //
    named_eras: bool = true,

    pub fn of(time: f64, zone: time_zone.TimeZone) Calendar {
        const local = time + time_zone.offsets_at(zone, time).total();
        const fields = date.fields_of(local);
        const year: i64 = @intFromFloat(fields.values[0]);
        const day_number: i64 = @intFromFloat(date.day_of(local));
        const first_of_year = date.days_from_civil(year, 1, 1);
        return .{
            .year = year,
            .month = @intFromFloat(fields.values[1]),
            .day = @intFromFloat(fields.values[2]),
            .weekday = @intFromFloat(fields.weekday),
            .day_of_year = @intCast(day_number - first_of_year + 1),
            .hour = @intFromFloat(fields.values[3]),
            .minute = @intFromFloat(fields.values[4]),
            .second = @intFromFloat(fields.values[5]),
            .millisecond = @intFromFloat(fields.values[6]),
            .millisecond_in_day = @intFromFloat(date.time_within_day(local)),
            .time = time,
            .zone = zone,
        };
    }

    //
    // The year of its era: AD years as they are, and 1 BC for year 0.
    //
    pub fn era_year(calendar: Calendar) i64 {
        return if (calendar.year > 0) calendar.year else 1 - calendar.year;
    }

    pub fn era(calendar: Calendar) u1 {
        return if (calendar.year > 0) 1 else 0;
    }
};

fn append_number(output: *Output, value: i64, min_digits: usize) void {
    var buffer: [24]u8 = undefined;
    const magnitude: u64 = @abs(value);
    const digits = std.fmt.bufPrint(&buffer, "{d}", .{magnitude}) catch unreachable;
    if (value < 0) output.append_byte('-');
    if (digits.len < min_digits) {
        for (0..min_digits - digits.len) |_| output.append_byte('0');
    }
    output.append(digits);
}

//
// Which of three widths a count of letters asks for, as most text fields read it: 4 wide,
// 5 narrow, any other abbreviated.
//
fn width_of(count: usize) usize {
    return switch (count) {
        4 => 1,
        5 => 2,
        else => 0,
    };
}

//
// Whether a pattern has a letter outside quotes (SimpleDateFormat's fHasMinute and fHasSecond).
//
fn has_letter(pattern: []const u8, letter: u8) bool {
    var quoted = false;
    for (pattern) |byte| {
        if (byte == '\'') {
            quoted = !quoted;
        } else if (!quoted and byte == letter) {
            return true;
        }
    }
    return false;
}

const Context = struct {
    has_minute: bool,
    has_second: bool,
};

//
// Writes one field: count copies of letter. id is the field id to record, which differs from the
// letter's when b or B falls back to a.
//
fn write_field(output: *Output, letter: u8, count: usize, id: u8, calendar: Calendar, context: Context) void {
    const begin = output.len;
    switch (letter) {
        'G' => {
            const width: usize = if (count == 5) 2 else if (count == 4) 1 else 0;
            if (calendar.named_eras) {
                output.append(table.era_names[width][calendar.era()]);
            }
        },
        'y' => {
            const year = calendar.era_year();
            if (count == 2) append_number(output, @mod(year, 100), 2) else append_number(output, year, count);
        },
        'Y' => {
            const year = calendar.era_year();
            if (count == 2) append_number(output, @mod(year, 100), 2) else append_number(output, year, count);
        },
        'u' => append_number(output, calendar.year, count),
        'r', 'U' => append_number(output, calendar.year, count),
        'M', 'L' => {
            const context_index: usize = if (letter == 'L') 1 else 0;
            if (count >= 3) {
                const width: usize = if (count == 5) 2 else if (count == 4) 1 else 0;
                output.append(table.month_names[context_index][width][calendar.month]);
            } else {
                append_number(output, calendar.month + 1, count);
            }
        },
        'd' => append_number(output, calendar.day, count),
        'D' => append_number(output, calendar.day_of_year, count),
        'F' => append_number(output, @divFloor(@as(i64, calendar.day) - 1, 7) + 1, count),
        'E', 'c', 'e' => {
            if (letter != 'E' and count < 3) {
                append_number(output, calendar.weekday + 1, count);
            } else {
                const context_index: usize = if (letter == 'c') 1 else 0;
                const width: usize = switch (count) {
                    4 => 1,
                    5 => 2,
                    6 => 3,
                    else => 0,
                };
                output.append(table.day_names[context_index][width][calendar.weekday]);
            }
        },
        'Q', 'q' => append_number(output, @divFloor(calendar.month, 3) + 1, count),
        'a' => {
            const width = width_of(count);
            output.append(table.am_pm[width][if (calendar.hour < 12) 0 else 1]);
        },
        'b' => {
            if (calendar.hour == 12 and (!context.has_minute or calendar.minute == 0) and
                (!context.has_second or calendar.second == 0))
            {
                output.append(table.day_periods[day_period_width(count)][1].?);
            } else {
                return write_field(output, 'a', count, id, calendar, context);
            }
        },
        'B' => {
            const minute: u8 = if (context.has_minute) calendar.minute else 0;
            const second: u8 = if (context.has_second) calendar.second else 0;
            var period: usize = table.period_of_hour[calendar.hour];
            if (calendar.hour == 12 and minute == 0 and second == 0 and table.has_noon) period = 1;
            const name = table.day_periods[day_period_width(count)][period] orelse
                return write_field(output, 'a', count, id, calendar, context);
            output.append(name);
        },
        'h' => append_number(output, if (calendar.hour % 12 == 0) 12 else calendar.hour % 12, count),
        'H' => append_number(output, calendar.hour, count),
        'K' => append_number(output, calendar.hour % 12, count),
        'k' => append_number(output, if (calendar.hour == 0) 24 else calendar.hour, count),
        'm' => append_number(output, calendar.minute, count),
        's' => append_number(output, calendar.second, count),
        'S' => {
            var value: i64 = calendar.millisecond;
            if (count == 1) value = @divFloor(value, 100) else if (count == 2) value = @divFloor(value, 10);
            append_number(output, value, @min(count, 3));
            if (count > 3) {
                for (0..count - 3) |_| output.append_byte('0');
            }
        },
        'A' => append_number(output, calendar.millisecond_in_day, count),
        'w', 'W', 'g' => append_number(output, 0, count),
        'z', 'O', 'v', 'V', 'Z', 'X', 'x' => {
            const style: time_zone.NameStyle = switch (letter) {
                'z' => if (count >= 4) .long else .short,
                'v' => if (count >= 4) .long_generic else .short_generic,
                else => if (count >= 4) .long_offset else .short_offset,
            };
            var writer = std.Io.Writer.fixed(output.bytes[output.len..]);
            time_zone.write_name(&writer, calendar.zone, style, calendar.time) catch {};
            output.len += writer.end;
        },
        else => {},
    }
    output.record(id, begin);
}

fn day_period_width(count: usize) usize {
    if (count <= 3) return 0;
    if (count == 5) return 2;
    return 1;
}

//
// Appends a time formatted with a pattern to output.
//
pub fn append(output: *Output, pattern: []const u8, calendar: Calendar) void {
    const context: Context = .{ .has_minute = has_letter(pattern, 'm'), .has_second = has_letter(pattern, 's') };
    var i: usize = 0;
    var quoted = false;
    while (i < pattern.len) {
        const byte = pattern[i];
        if (byte == '\'') {
            if (i + 1 < pattern.len and pattern[i + 1] == '\'') {
                output.append_byte('\'');
                i += 2;
                continue;
            }
            quoted = !quoted;
            i += 1;
            continue;
        }
        if (!quoted and ((byte >= 'A' and byte <= 'Z') or (byte >= 'a' and byte <= 'z'))) {
            var end = i + 1;
            while (end < pattern.len and pattern[end] == byte) end += 1;
            if (id_of(byte)) |id| {
                write_field(output, byte, end - i, id, calendar, context);
            }
            i = end;
            continue;
        }
        var end = i + 1;
        while (end < pattern.len and pattern[end] != '\'' and
            (quoted or !((pattern[end] >= 'A' and pattern[end] <= 'Z') or (pattern[end] >= 'a' and pattern[end] <= 'z'))))
        {
            end += 1;
        }
        output.append_literal(pattern[i..end]);
        i = end;
    }
}

//
// The calendar fields of a time in a time zone, in a calendar system.
//
pub fn calendar_in(time: f64, zone: time_zone.TimeZone, system: CalendarSystem) Calendar {
    var calendar = Calendar.of(time, zone);
    calendar.named_eras = system != .iso8601;
    return calendar;
}

//
// A time formatted with a pattern in a calendar system.
//
pub fn format(output: *Output, pattern: []const u8, time: f64, zone: time_zone.TimeZone, system: CalendarSystem) void {
    std.debug.assert(std.math.isFinite(time));
    output.* = .{};
    append(output, pattern, calendar_in(time, zone, system));
    std.debug.assert(output.len <= Output.capacity);
}

test {
    _ = @import("intl-date-format.test.zig");
}
