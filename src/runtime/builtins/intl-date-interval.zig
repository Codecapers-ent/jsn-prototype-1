//
// Date ranges for Intl.DateTimeFormat's formatRange and formatRangeToParts: a port of ICU's
// DateIntervalFormat and DateIntervalInfo for English, as node 26 uses them. A range is written
// with the interval pattern for the largest calendar field that differs between its two dates
// ("Jan 5 – 7, 2020" when only the day differs), or two whole dates joined by " – " where no
// pattern fits. The fields of the two dates are marked as belonging to the start or the end of
// the range (ICU's spans), so formatRangeToParts can give each part its source. See docs/intl.md.
//

const std = @import("std");
const date_format = @import("intl-date-format.zig");
const date_pattern = @import("intl-date-pattern.zig");
const table = @import("intl-date-table.zig");
const time_zone = @import("intl-time-zone.zig");

const Text = date_pattern.Text;
const Output = date_format.Output;
const CalendarSystem = date_pattern.CalendarSystem;
const Calendar = date_format.Calendar;

//
// The calendar fields a range can differ in, largest first (ICU's interval pattern indexes),
// with the pattern letter and level of each.
//
pub const Unit = enum(u4) { era, year, month, date, am_pm, hour, minute, second, millisecond };
const unit_letters = "GyMdahmsS";
const unit_levels = [9]i32{ 0, 10, 20, 30, 40, 50, 60, 70, 80 };

//
// The level of a pattern letter: the larger, the smaller the unit (SimpleDateFormat's
// getLevelFromChar).
//
fn level_of(letter: u8) i32 {
    return switch (letter) {
        'G', 'O', 'V', 'X', 'Z', 'g', 'l', 'v', 'x', 'z' => 0,
        'U', 'Y', 'r', 'u', 'y' => 10,
        'D', 'L', 'M', 'Q', 'q', 'w' => 20,
        'E', 'F', 'W', 'c', 'd', 'e' => 30,
        'A', 'a' => 40,
        'H', 'K', 'h', 'k' => 50,
        'm' => 60,
        's' => 70,
        'S' => 80,
        else => -1,
    };
}

//
// Whether a pattern shows nothing as small as unit (SimpleDateFormat::isFieldUnitIgnored), so
// that two dates differing only in it look the same.
//
fn is_unit_ignored(pattern: []const u8, unit: Unit) bool {
    const unit_level = unit_levels[@intFromEnum(unit)];
    var quoted = false;
    var previous: u8 = 0;
    var count: usize = 0;
    var i: usize = 0;
    while (i < pattern.len) : (i += 1) {
        const letter = pattern[i];
        if (letter != previous and count > 0) {
            if (unit_level <= level_of(previous)) return false;
            count = 0;
        }
        if (letter == '\'') {
            if (i + 1 < pattern.len and pattern[i + 1] == '\'') {
                i += 1;
            } else {
                quoted = !quoted;
            }
        } else if (!quoted and date_pattern.is_letter(letter)) {
            previous = letter;
            count += 1;
        }
    }
    if (count > 0 and unit_level <= level_of(previous)) return false;
    return true;
}

//
// DateIntervalInfo.
//

const Widths = [58]i32;

fn widths_of(skeleton: []const u8) Widths {
    var widths = [_]i32{0} ** 58;
    for (skeleton) |letter| {
        if (letter >= 'A' and letter <= 'z') widths[letter - 'A'] += 1;
    }
    return widths;
}

fn interval_patterns_of(skeleton: []const u8, system: CalendarSystem) ?*const [9]?[]const u8 {
    for (system.data().intervals) |*entry| {
        if (std.mem.eql(u8, entry.skeleton, skeleton)) return &entry.patterns;
    }
    return null;
}

fn interval_pattern(skeleton: []const u8, unit: Unit, system: CalendarSystem) ?[]const u8 {
    const patterns = interval_patterns_of(skeleton, system) orelse return null;
    return patterns[@intFromEnum(unit)];
}

const BestSkeleton = struct { skeleton: []const u8, difference: i8 };

//
// DateIntervalInfo::getBestSkeleton: the interval skeleton nearest a skeleton, and how they
// differ: 0 for the same fields at the same widths, 1 for the same fields at other widths, 2 when
// the skeleton's z, k, K, a or b had to be swapped for v, H, h or dropped, and -1 for fields that
// differ.
//
fn best_skeleton(skeleton: []const u8, system: CalendarSystem) ?BestSkeleton {
    var copy: Text = .{};
    var replaced = false;
    for (skeleton) |letter| {
        switch (letter) {
            'z' => copy.append_byte('v'),
            'k' => copy.append_byte('H'),
            'K' => copy.append_byte('h'),
            'a', 'b' => {},
            else => {
                copy.append_byte(letter);
                continue;
            },
        }
        replaced = true;
    }
    const input = if (replaced) copy.slice() else skeleton;
    const input_widths = widths_of(input);
    var best: ?[]const u8 = null;
    var best_distance: i32 = std.math.maxInt(i32);
    var difference: i8 = 0;
    for (system.data().intervals) |*entry| {
        const widths = widths_of(entry.skeleton);
        var distance: i32 = 0;
        var field_difference: i8 = 1;
        for (0..widths.len) |i| {
            const input_width = input_widths[i];
            const width = widths[i];
            if (input_width == width) continue;
            if (input_width == 0 or width == 0) {
                field_difference = -1;
                distance += 0x1000;
            } else if (i == 'M' - 'A' and ((input_width <= 2 and width > 2) or (input_width > 2 and width <= 2))) {
                distance += 0x100;
            } else {
                distance += @intCast(@abs(input_width - width));
            }
        }
        if (distance < best_distance) {
            best = entry.skeleton;
            best_distance = distance;
            difference = field_difference;
        }
        if (distance == 0) {
            difference = 0;
            break;
        }
    }
    const found = best orelse return null;
    if (replaced and difference != -1) difference = 2;
    return .{ .skeleton = found, .difference = difference };
}

//
// The two halves of an interval pattern: the first is written with one date, the second with
// the other.
//
const PatternInfo = struct {
    first: Text = .{},
    second: Text = .{},
    later_first: bool = false,

    fn is_empty(info: *const PatternInfo) bool {
        return info.first.len == 0 and info.second.len == 0;
    }
};

//
// DateIntervalFormat::splitPatternInto2Part: where the second half starts, at the first letter
// that repeats one seen before.
//
fn split_point(pattern: []const u8) usize {
    var quoted = false;
    var previous: u8 = 0;
    var count: usize = 0;
    var repeated = [_]bool{false} ** 58;
    var found_repetition = false;
    var i: usize = 0;
    while (i < pattern.len) : (i += 1) {
        const letter = pattern[i];
        if (letter != previous and count > 0) {
            if (!repeated[previous - 'A']) {
                repeated[previous - 'A'] = true;
            } else {
                found_repetition = true;
                break;
            }
            count = 0;
        }
        if (letter == '\'') {
            if (i + 1 < pattern.len and pattern[i + 1] == '\'') {
                i += 1;
            } else {
                quoted = !quoted;
            }
        } else if (!quoted and date_pattern.is_letter(letter)) {
            previous = letter;
            count += 1;
        }
    }
    if (count > 0 and !found_repetition and !repeated[previous - 'A']) count = 0;
    return i - count;
}

//
// DateIntervalFormat::findReplaceInPattern: replaces text outside quotes.
//
fn replace_unquoted(pattern: *Text, from: []const u8, to: []const u8) void {
    var result: Text = .{};
    const source = pattern.slice();
    var i: usize = 0;
    var quoted = false;
    while (i < source.len) {
        if (source[i] == '\'') {
            quoted = !quoted;
            result.append_byte('\'');
            i += 1;
            continue;
        }
        if (!quoted and std.mem.startsWith(u8, source[i..], from)) {
            result.append(to);
            i += from.len;
            continue;
        }
        result.append_byte(source[i]);
        i += 1;
    }
    pattern.* = result;
}

//
// DateIntervalFormat::adjustFieldWidth: widens the fields of an interval pattern to the widths
// the skeleton asked for, where the best interval skeleton had them narrower.
//
fn adjust_field_width(input_skeleton: []const u8, best: []const u8, pattern: []const u8, difference: i8, suppress_day_period: bool) Text {
    var adjusted = Text.of(pattern);
    const input_widths = widths_of(input_skeleton);
    var best_widths = widths_of(best);
    if (suppress_day_period) {
        replace_unquoted(&adjusted, "\u{00A0}a", "");
        replace_unquoted(&adjusted, "\u{202F}a", "");
        replace_unquoted(&adjusted, "a\u{00A0}", "");
        replace_unquoted(&adjusted, "a\u{202F}", "");
        replace_unquoted(&adjusted, "a", "");
        replace_unquoted(&adjusted, "  ", " ");
        const trimmed = std.mem.trim(u8, adjusted.slice(), " ");
        adjusted = Text.of(trimmed);
    }
    if (difference == 2) {
        if (std.mem.indexOfScalar(u8, input_skeleton, 'z') != null) replace_unquoted(&adjusted, "v", "z");
        if (std.mem.indexOfScalar(u8, input_skeleton, 'K') != null) replace_unquoted(&adjusted, "h", "K");
        if (std.mem.indexOfScalar(u8, input_skeleton, 'k') != null) replace_unquoted(&adjusted, "H", "k");
        if (std.mem.indexOfScalar(u8, input_skeleton, 'b') != null) replace_unquoted(&adjusted, "a", "b");
    }
    if (std.mem.indexOfScalar(u8, adjusted.slice(), 'a') != null and best_widths['a' - 'A'] == 0) best_widths['a' - 'A'] = 1;
    if (std.mem.indexOfScalar(u8, adjusted.slice(), 'b') != null and best_widths['b' - 'A'] == 0) best_widths['b' - 'A'] = 1;

    var result: Text = .{};
    const source = adjusted.slice();
    var quoted = false;
    var previous: u8 = 0;
    var count: usize = 0;
    var i: usize = 0;
    while (i < source.len) : (i += 1) {
        const letter = source[i];
        if (letter != previous and count > 0) {
            widen(&result, previous, count, &best_widths, &input_widths);
            count = 0;
        }
        result.append_byte(letter);
        if (letter == '\'') {
            if (i + 1 < source.len and source[i + 1] == '\'') {
                i += 1;
                result.append_byte('\'');
            } else {
                quoted = !quoted;
            }
        } else if (!quoted and date_pattern.is_letter(letter)) {
            previous = letter;
            count += 1;
        }
    }
    if (count > 0) widen(&result, previous, count, &best_widths, &input_widths);
    return result;
}

//
// Adds copies of a letter whose run just ended, where the best skeleton had it at count and the
// input wider. The byte that ended the run hasn't been written yet, so the copies go at the end.
//
fn widen(result: *Text, letter: u8, count: usize, best_widths: *const Widths, input_widths: *const Widths) void {
    const skeleton_letter = if (letter == 'L') 'M' else letter;
    const field_count = best_widths[skeleton_letter - 'A'];
    const input_count = input_widths[skeleton_letter - 'A'];
    if (field_count != count or input_count <= field_count) return;
    result.append_repeated(letter, @intCast(input_count - field_count));
}

//
// A DateIntervalFormat: what it formats ranges with.
//
pub const IntervalFormat = struct {
    skeleton: Text,
    hour_letter: u8,
    calendar: CalendarSystem,
    date_format: Text,
    date_pattern: ?Text = null,
    time_pattern: ?Text = null,
    date_time_format: ?[]const u8 = null,
    infos: [9]PatternInfo = [_]PatternInfo{.{}} ** 9,

    fn best_pattern(format: *const IntervalFormat, skeleton: []const u8) Text {
        return date_pattern.best_pattern(skeleton, format.hour_letter, .{ .calendar = format.calendar });
    }

    fn set_pattern_info(format: *IntervalFormat, unit: Unit, first: ?[]const u8, second: ?[]const u8, later_first: bool) void {
        const info = &format.infos[@intFromEnum(unit)];
        if (first) |text| info.first = Text.of(text);
        if (second) |text| info.second = Text.of(text);
        info.later_first = later_first;
    }

    fn set_whole_pattern(format: *IntervalFormat, unit: Unit, pattern: []const u8) void {
        var later_first = false;
        var body = pattern;
        if (std.mem.startsWith(u8, pattern, "latestFirst:")) {
            later_first = true;
            body = pattern["latestFirst:".len..];
        } else if (std.mem.startsWith(u8, pattern, "earliestFirst:")) {
            body = pattern["earliestFirst:".len..];
        }
        const split = split_point(body);
        format.set_pattern_info(unit, body[0..split], body[split..], later_first);
    }

    //
    // DateIntervalFormat::setIntervalPattern for one unit from the interval data. Returns whether
    // the skeleton was extended with the unit's letter.
    //
    fn set_from_data(format: *IntervalFormat, unit: Unit, skeleton_in: []const u8, best_in: []const u8, difference_in: i8, extended: ?*Text, extended_best: ?*Text) bool {
        var skeleton = skeleton_in;
        var best = best_in;
        var difference = difference_in;
        var pattern = interval_pattern(best, unit, format.calendar);
        if (pattern == null) {
            if (is_unit_ignored(best, unit)) return false;
            if (unit == .am_pm) {
                if (interval_pattern(best, .hour, format.calendar)) |hour_pattern| {
                    const suppress = std.mem.indexOfScalar(u8, format.skeleton.slice(), 'J') != null;
                    const adjusted = adjust_field_width(skeleton, best, hour_pattern, difference, suppress);
                    format.set_whole_pattern(unit, adjusted.slice());
                }
                return false;
            }
            if (extended) |extended_skeleton| {
                const letter = unit_letters[@intFromEnum(unit)];
                prepend(extended_skeleton, letter);
                prepend(extended_best.?, letter);
                skeleton = extended_skeleton.slice();
                best = extended_best.?.slice();
                pattern = interval_pattern(best, unit, format.calendar);
                if (pattern == null and difference == 0) {
                    if (best_skeleton(best, format.calendar)) |found| {
                        difference = found.difference;
                        if (found.difference != -1) {
                            pattern = interval_pattern(found.skeleton, unit, format.calendar);
                            best = found.skeleton;
                        }
                    } else {
                        difference = 0;
                    }
                }
            }
        }
        if (pattern) |text| {
            const suppress = std.mem.indexOfScalar(u8, format.skeleton.slice(), 'J') != null;
            if (difference != 0 or suppress) {
                const adjusted = adjust_field_width(skeleton, best, text, difference, suppress);
                format.set_whole_pattern(unit, adjusted.slice());
            } else {
                format.set_whole_pattern(unit, text);
            }
            if (extended) |extended_skeleton| {
                if (extended_skeleton.len > 0) return true;
            }
        }
        return false;
    }

    fn set_separate_date_time(format: *IntervalFormat, date_skeleton: []const u8, time_skeleton: []const u8) bool {
        const skeleton = if (time_skeleton.len != 0) time_skeleton else date_skeleton;
        const found = best_skeleton(skeleton, format.calendar) orelse return false;
        if (date_skeleton.len != 0) format.date_pattern = format.best_pattern(date_skeleton);
        if (time_skeleton.len != 0) format.time_pattern = format.best_pattern(time_skeleton);
        if (found.difference == -1) return false;
        if (time_skeleton.len == 0) {
            var extended: Text = .{};
            var extended_best: Text = .{};
            _ = format.set_from_data(.date, skeleton, found.skeleton, found.difference, &extended, &extended_best);
            var current_skeleton = Text.of(skeleton);
            var current_best = Text.of(found.skeleton);
            if (format.set_from_data(.month, current_skeleton.slice(), current_best.slice(), found.difference, &extended, &extended_best)) {
                current_skeleton = extended;
                current_best = extended_best;
            }
            _ = format.set_from_data(.year, current_skeleton.slice(), current_best.slice(), found.difference, &extended, &extended_best);
            _ = format.set_from_data(.era, current_skeleton.slice(), current_best.slice(), found.difference, &extended, &extended_best);
        } else {
            _ = format.set_from_data(.minute, skeleton, found.skeleton, found.difference, null, null);
            _ = format.set_from_data(.hour, skeleton, found.skeleton, found.difference, null, null);
            _ = format.set_from_data(.am_pm, skeleton, found.skeleton, found.difference, null, null);
        }
        return true;
    }

    fn set_fallback_pattern(format: *IntervalFormat, unit: Unit, skeleton: []const u8) void {
        const pattern = format.best_pattern(skeleton);
        format.set_pattern_info(unit, null, pattern.slice(), false);
    }

    //
    // DateIntervalFormat::concatSingleDate2TimeInterval: writes the date once before a time
    // range.
    //
    fn concat_date_to_time(format: *IntervalFormat, date_time: []const u8, date: []const u8, unit: Unit) void {
        const info = &format.infos[@intFromEnum(unit)];
        if (info.first.len == 0) return;
        var time_interval: Text = .{};
        time_interval.append(info.first.slice());
        time_interval.append(info.second.slice());
        const combined = date_pattern.format(date_time, &.{ time_interval.slice(), date });
        format.set_whole_pattern(unit, combined.slice());
    }

    //
    // DateIntervalFormat::createInstance(skeleton, locale) for English in a calendar, whose hour
    // cycle gives the hour letter.
    //
    pub fn init(skeleton: []const u8, hour_letter: u8, calendar: CalendarSystem) IntervalFormat {
        var format: IntervalFormat = .{
            .skeleton = Text.of(skeleton),
            .hour_letter = hour_letter,
            .calendar = calendar,
            .date_format = date_pattern.best_pattern(skeleton, hour_letter, .{ .calendar = calendar }),
        };
        const converted = format.normalize_hour_metacharacters(skeleton);
        const parts = split_skeleton(converted.slice());
        if (parts.time.len > 0 and parts.date.len > 0) format.date_time_format = table.date_time_patterns[8];
        const found = format.set_separate_date_time(parts.normalized_date.slice(), parts.normalized_time.slice());
        if (!found) {
            if (parts.time.len != 0 and parts.date.len == 0) format.set_time_only_fallbacks(parts.time.slice());
            return format;
        }
        if (parts.time.len == 0) return format;
        if (parts.date.len == 0) {
            format.set_time_only_fallbacks(parts.time.slice());
            return format;
        }
        var fallback_skeleton = Text.of(skeleton);
        const date_skeleton = parts.date.slice();
        const fallbacks = [_]struct { unit: Unit, letter: u8 }{
            .{ .unit = .date, .letter = 'd' },
            .{ .unit = .month, .letter = 'M' },
            .{ .unit = .year, .letter = 'y' },
            .{ .unit = .era, .letter = 'G' },
        };
        for (fallbacks) |entry| {
            if (std.mem.indexOfScalar(u8, date_skeleton, entry.letter) == null) {
                prepend(&fallback_skeleton, entry.letter);
                format.set_fallback_pattern(entry.unit, fallback_skeleton.slice());
            }
        }
        const date_time = format.date_time_format orelse return format;
        const date = format.best_pattern(date_skeleton);
        format.concat_date_to_time(date_time, date.slice(), .am_pm);
        format.concat_date_to_time(date_time, date.slice(), .hour);
        format.concat_date_to_time(date_time, date.slice(), .minute);
        return format;
    }

    fn set_time_only_fallbacks(format: *IntervalFormat, time_skeleton: []const u8) void {
        var skeleton: Text = .{};
        skeleton.append("yMd");
        skeleton.append(time_skeleton);
        const pattern = format.best_pattern(skeleton.slice());
        format.set_pattern_info(.date, null, pattern.slice(), false);
        format.set_pattern_info(.month, null, pattern.slice(), false);
        format.set_pattern_info(.year, null, pattern.slice(), false);
        prepend(&skeleton, 'G');
        const era_pattern = format.best_pattern(skeleton.slice());
        format.set_pattern_info(.era, null, era_pattern.slice(), false);
    }

    //
    // DateIntervalFormat::normalizeHourMetacharacters: the skeleton's hour field becomes the
    // locale's hour letter, with its day period after it for a 12-hour cycle.
    //
    fn normalize_hour_metacharacters(format: *const IntervalFormat, skeleton: []const u8) Text {
        var hour_metachar: u8 = 0;
        var day_period_letter: u8 = 0;
        var hour_start: usize = 0;
        var hour_length: usize = 0;
        var day_period_start: usize = 0;
        var day_period_length: usize = 0;
        for (skeleton, 0..) |letter, i| {
            switch (letter) {
                'j', 'J', 'C', 'h', 'H', 'k', 'K' => {
                    if (hour_metachar == 0) {
                        hour_metachar = letter;
                        hour_start = i;
                    }
                    hour_length += 1;
                },
                'a', 'b', 'B' => {
                    if (day_period_letter == 0) {
                        day_period_letter = letter;
                        day_period_start = i;
                    }
                    day_period_length += 1;
                },
                else => if (hour_metachar != 0 and day_period_letter != 0) break,
            }
        }
        if (hour_metachar == 0) return Text.of(skeleton);
        const converted_full = format.best_pattern(&.{hour_metachar});
        var converted: Text = .{};
        var quoted = false;
        for (converted_full.slice()) |byte| {
            if (byte == '\'') {
                quoted = !quoted;
                continue;
            }
            if (!quoted) converted.append_byte(byte);
        }
        const text = converted.slice();
        var hour_letter: u8 = 'H';
        if (std.mem.indexOfScalar(u8, text, 'h') != null) {
            hour_letter = 'h';
        } else if (std.mem.indexOfScalar(u8, text, 'K') != null) {
            hour_letter = 'K';
        } else if (std.mem.indexOfScalar(u8, text, 'k') != null) {
            hour_letter = 'k';
        }
        if (std.mem.indexOfScalar(u8, text, 'b') != null) {
            day_period_letter = 'b';
        } else if (std.mem.indexOfScalar(u8, text, 'B') != null) {
            day_period_letter = 'B';
        } else if (day_period_letter == 0) {
            day_period_letter = 'a';
        }
        var replacement: Text = .{};
        replacement.append_byte(hour_letter);
        if (hour_letter != 'H' and hour_letter != 'k') {
            const length: usize = if (day_period_length >= 5 or hour_length >= 5) 5 else if (day_period_length >= 3 or hour_length >= 3) 3 else 1;
            replacement.append_repeated(day_period_letter, length);
        }
        var result: Text = .{};
        result.append(skeleton[0..hour_start]);
        result.append(replacement.slice());
        result.append(skeleton[hour_start + hour_length ..]);
        if (day_period_start > hour_start) day_period_start = day_period_start + replacement.len - hour_length;
        if (day_period_length > 0) {
            const bytes = result.slice();
            var removed: Text = .{};
            removed.append(bytes[0..day_period_start]);
            removed.append(bytes[day_period_start + day_period_length ..]);
            result = removed;
        }
        return result;
    }

    //
    // Formats a range. first_index is 0 when the start date is written first, 1 when the end
    // date is, and -1 when the range is written as one date.
    //
    pub fn format_range(format: *const IntervalFormat, output: *Output, from: Calendar, to: Calendar) i8 {
        output.* = .{};
        const unit: ?Unit = if (from.era() != to.era())
            .era
        else if (from.era_year() != to.era_year())
            .year
        else if (from.month != to.month)
            .month
        else if (from.day != to.day)
            .date
        else if ((from.hour < 12) != (to.hour < 12))
            .am_pm
        else if (from.hour % 12 != to.hour % 12)
            .hour
        else if (from.minute != to.minute)
            .minute
        else if (from.second != to.second)
            .second
        else if (from.millisecond != to.millisecond)
            .millisecond
        else
            null;
        const differing = unit orelse {
            date_format.append(output, format.date_format.slice(), from);
            return -1;
        };
        const same_day = @intFromEnum(differing) >= @intFromEnum(Unit.am_pm);
        const info = &format.infos[@intFromEnum(differing)];
        if (info.is_empty()) {
            if (is_unit_ignored(format.date_format.slice(), differing)) {
                date_format.append(output, format.date_format.slice(), from);
                return -1;
            }
            return format.fallback(output, from, to, same_day, format.date_format.slice());
        }
        if (info.first.len == 0) return format.fallback(output, from, to, same_day, info.second.slice());
        const first = if (info.later_first) to else from;
        const second = if (info.later_first) from else to;
        date_format.append(output, info.first.slice(), first);
        if (info.second.len > 0) date_format.append(output, info.second.slice(), second);
        return if (info.later_first) 1 else 0;
    }

    fn fallback(format: *const IntervalFormat, output: *Output, from: Calendar, to: Calendar, same_day: bool, pattern: []const u8) i8 {
        if (same_day and format.date_pattern != null and format.time_pattern != null) {
            // "{1}, {0}": the date, then the time range.
            const date_time = format.date_time_format orelse table.date_time_patterns[8];
            const zero = std.mem.indexOf(u8, date_time, "{0}").?;
            const one = std.mem.indexOf(u8, date_time, "{1}").?;
            var first_index: i8 = 0;
            if (zero < one) {
                output.append_literal(date_time[0..zero]);
                first_index = fallback_range(output, from, to, format.time_pattern.?.slice(), format.calendar.data().interval_fallback);
                output.append_literal(date_time[zero + 3 .. one]);
                date_format.append(output, format.date_pattern.?.slice(), from);
                output.append_literal(date_time[one + 3 ..]);
            } else {
                output.append_literal(date_time[0..one]);
                date_format.append(output, format.date_pattern.?.slice(), from);
                output.append_literal(date_time[one + 3 .. zero]);
                first_index = fallback_range(output, from, to, format.time_pattern.?.slice(), format.calendar.data().interval_fallback);
                output.append_literal(date_time[zero + 3 ..]);
            }
            return first_index;
        }
        return fallback_range(output, from, to, pattern, format.calendar.data().interval_fallback);
    }
};

//
// Both dates in full, joined by the fallback pattern "{0} – {1}".
//
fn fallback_range(output: *Output, from: Calendar, to: Calendar, pattern: []const u8, template: []const u8) i8 {
    const zero = std.mem.indexOf(u8, template, "{0}").?;
    const one = std.mem.indexOf(u8, template, "{1}").?;
    output.append_literal(template[0..zero]);
    date_format.append(output, pattern, from);
    output.append_literal(template[zero + 3 .. one]);
    date_format.append(output, pattern, to);
    output.append_literal(template[one + 3 ..]);
    return 0;
}

fn prepend(text: *Text, letter: u8) void {
    var result: Text = .{};
    result.append_byte(letter);
    result.append(text.slice());
    text.* = result;
}

//
// DateIntervalFormat::getDateTimeSkeleton: a skeleton's date and time fields, as given and
// normalized.
//
const SkeletonParts = struct {
    date: Text = .{},
    normalized_date: Text = .{},
    time: Text = .{},
    normalized_time: Text = .{},
};

fn split_skeleton(skeleton: []const u8) SkeletonParts {
    var parts: SkeletonParts = .{};
    var e_count: usize = 0;
    var d_count: usize = 0;
    var m_count: usize = 0;
    var y_count: usize = 0;
    var minute_count: usize = 0;
    var v_count: usize = 0;
    var z_count: usize = 0;
    var hour_letter: u8 = 0;
    for (skeleton) |letter| {
        switch (letter) {
            'E' => {
                parts.date.append_byte(letter);
                e_count += 1;
            },
            'd' => {
                parts.date.append_byte(letter);
                d_count += 1;
            },
            'M' => {
                parts.date.append_byte(letter);
                m_count += 1;
            },
            'y' => {
                parts.date.append_byte(letter);
                y_count += 1;
            },
            'G', 'Y', 'u', 'Q', 'q', 'L', 'l', 'W', 'w', 'D', 'F', 'g', 'e', 'c', 'U', 'r' => {
                parts.normalized_date.append_byte(letter);
                parts.date.append_byte(letter);
            },
            'h', 'H', 'k', 'K' => {
                parts.time.append_byte(letter);
                if (hour_letter == 0) hour_letter = letter;
            },
            'm' => {
                parts.time.append_byte(letter);
                minute_count += 1;
            },
            'z' => {
                z_count += 1;
                parts.time.append_byte(letter);
            },
            'v' => {
                v_count += 1;
                parts.time.append_byte(letter);
            },
            'a', 'V', 'Z', 'j', 's', 'S', 'A', 'b', 'B' => {
                parts.time.append_byte(letter);
                parts.normalized_time.append_byte(letter);
            },
            else => {},
        }
    }
    parts.normalized_date.append_repeated('y', y_count);
    if (m_count != 0) parts.normalized_date.append_repeated('M', if (m_count < 3) 1 else @min(m_count, 5));
    if (e_count != 0) parts.normalized_date.append_repeated('E', if (e_count <= 3) 1 else @min(e_count, 5));
    if (d_count != 0) parts.normalized_date.append_byte('d');
    if (hour_letter != 0) parts.normalized_time.append_byte(hour_letter);
    if (minute_count != 0) parts.normalized_time.append_byte('m');
    if (z_count != 0) parts.normalized_time.append_byte('z');
    if (v_count != 0) parts.normalized_time.append_byte('v');
    return parts;
}

//
// Where the start and end dates lie in a formatted range (ICU's addOverlapSpans): the fields
// written twice, the first time and the second. A span's value says which date it is: 0 for the
// start, 1 for the end.
//
pub const Span = struct { value: u1, begin: usize, end: usize };

pub fn spans_of(output: *const Output, first_index: i8) ?[2]Span {
    if (first_index == -1) return null;
    const parts = output.field_parts();
    var s1a: usize = std.math.maxInt(usize);
    var s1b: usize = 0;
    var s2a: usize = std.math.maxInt(usize);
    var s2b: usize = 0;
    for (parts, 0..) |part, i| {
        for (parts[i + 1 ..]) |other| {
            if (other.id != part.id) continue;
            s1a = @min(s1a, part.begin);
            s1b = @max(s1b, part.end);
            s2a = @min(s2a, other.begin);
            s2b = @max(s2b, other.end);
            break;
        }
    }
    if (s1a == std.math.maxInt(usize)) return null;
    const first: u1 = @intCast(first_index);
    return .{
        .{ .value = first, .begin = s1a, .end = s1b },
        .{ .value = 1 - first, .begin = s2a, .end = s2b },
    };
}

test {
    _ = @import("intl-date-interval.test.zig");
}
