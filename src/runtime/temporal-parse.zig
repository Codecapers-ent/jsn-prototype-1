//
// Temporal's ISO 8601 / RFC 9557 string grammar (ECMA-262 Temporal, 13.33), ported from the
// parsers node 26 runs: the ixdtf crate and the checks temporal_rs adds on top of it. Both are
// followed step by step, because which error a malformed string reports depends on the order
// they read it in. The parser works on bytes; a string with characters outside ASCII is read as
// UTF-8, as V8 does, so those characters only ever fail to match. It holds no runtime values.
// docs/temporal.md describes how the built-ins use it.
//

const std = @import("std");

//
// Every way a string can fail, ixdtf's errors first and temporal_rs's after. message() gives
// the text that follows "Temporal error: ".
//
pub const Error = error{
    AbruptEnd,
    InvalidEnd,
    InvalidMonthRange,
    InvalidDayRange,
    DateYear,
    DateExtendedYear,
    DateMonth,
    DateDay,
    TimeHour,
    TimeMinuteSecond,
    TimeSecond,
    FractionPart,
    DateSeparator,
    TimeSeparator,
    AnnotationClose,
    AnnotationKeyValueSeparator,
    AnnotationKeyLeadingChar,
    AnnotationKeyChar,
    AnnotationValueCharPostHyphen,
    AnnotationValueChar,
    InvalidMinutePrecisionOffset,
    UnrecognizedCritical,
    TzLeadingChar,
    IanaCharPostSeparator,
    IanaChar,
    UtcTimeSeparator,
    MonthDayHyphen,
    AmbiguousTimeMonthDay,
    AmbiguousTimeYearMonth,
    InvalidMonthDay,
    AnnotationOpen,
    AnnotationChar,
    OffsetNeedsSign,
    ImplAssert,
    CriticalDuplicateCalendar,
    // temporal_rs
    FractionalTimeMoreThanNineDigits,
    CalendarNotIso,
    DuplicateCriticalCalendar,
    MissingDate,
    InvalidIsoDate,
    UtcDesignatorInDateTime,
    UtcDesignatorInPlain,
    TimeZoneAnnotationRequired,
    InstantFieldsMissing,
    TimeRequired,
};

pub fn message(err: Error) []const u8 {
    return switch (err) {
        error.AbruptEnd => "Parsing ended abruptly.",
        error.InvalidEnd => "Unexpected character found after parsing was completed.",
        error.InvalidMonthRange => "Parsed month value not in a valid range.",
        error.InvalidDayRange => "Parsed day value not in a valid range.",
        error.DateYear => "Invalid character while parsing year value.",
        error.DateExtendedYear => "Invalid character while parsing extended year value.",
        error.DateMonth => "Invalid character while parsing month value.",
        error.DateDay => "Invalid character while parsing day value.",
        error.TimeHour => "Invalid character while parsing hour value.",
        error.TimeMinuteSecond => "Invalid character while parsing minute/second value in (0, 59] range.",
        error.TimeSecond => "Invalid character while parsing second value in (0, 60] range.",
        error.FractionPart => "Invalid character while parsing fraction part value.",
        error.DateSeparator => "Invalid character while parsing date separator.",
        error.TimeSeparator => "Invalid character while parsing time separator.",
        error.AnnotationClose => "Invalid annotation close character.",
        error.AnnotationKeyValueSeparator => "Invalid annotation key-value separator character.",
        error.AnnotationKeyLeadingChar => "Invalid annotation key leading character.",
        error.AnnotationKeyChar => "Invalid annotation key character.",
        error.AnnotationValueCharPostHyphen => "Expected annotation value character must exist after hyphen.",
        error.AnnotationValueChar => "Invalid annotation value character.",
        error.InvalidMinutePrecisionOffset => "Offset must be minute precision",
        error.UnrecognizedCritical => "Unrecognized annoation is marked as critical.",
        error.TzLeadingChar => "Invalid time zone leading character.",
        error.IanaCharPostSeparator => "Expected time zone character after '/'.",
        error.IanaChar => "Invalid IANA time zone character after '/'.",
        error.UtcTimeSeparator => "Invalid time zone character after '/'.",
        error.MonthDayHyphen => "MonthDay must begin with a month or '--'",
        error.AmbiguousTimeMonthDay => "Time is ambiguous with MonthDay",
        error.AmbiguousTimeYearMonth => "Time is ambiguous with YearMonth",
        error.InvalidMonthDay => "MonthDay was not valid.",
        error.AnnotationOpen => "Invalid annotation open character.",
        error.AnnotationChar => "Invalid annotation character.",
        error.OffsetNeedsSign => "UTC offset needs a sign",
        error.ImplAssert => "Implementation error: this error must not throw.",
        error.CriticalDuplicateCalendar => "Duplicate calendars cannot be provided when one is critical.",
        error.FractionalTimeMoreThanNineDigits => "Fractional time exceeds nine digits.",
        error.CalendarNotIso => "YearMonth/MonthDay formats only allowed for ISO calendar.",
        error.DuplicateCriticalCalendar => "Duplicate calendar value with critical flag found.",
        error.MissingDate => "DateTime strings must contain a Date value.",
        error.InvalidIsoDate => "DateTime strings must contain a valid ISO date.",
        error.UtcDesignatorInDateTime => "UTC designator is not valid for DateTime parsing.",
        error.UtcDesignatorInPlain => "UTC designator is not valid for plain date/time parsing.",
        error.TimeZoneAnnotationRequired => "Time zone annotation is required for parsing a zoned date time.",
        error.InstantFieldsMissing => "Required fields missing from Instant string.",
        error.TimeRequired => "PlainTime can only be parsed from strings with a time component.",
    };
}

//
// The parts of a parsed string. Slices point into the source.
//
pub const Date = struct { year: i32, month: u8, day: u8 };

//
// The digits after a decimal separator: how many there were (counted up to 255) and the value
// of the first eighteen.
//
pub const Fraction = struct {
    digits: u8,
    value: u64,

    //
    // The fraction in nanoseconds, or null when it has more than nine digits.
    //
    pub fn nanoseconds(fraction: Fraction) ?u32 {
        if (fraction.digits > 9) return null;
        return std.math.pow(u32, 10, 9 - @as(u32, fraction.digits)) * @as(u32, @intCast(fraction.value));
    }
};

pub const Time = struct { hour: u8, minute: u8, second: u8, fraction: ?Fraction };

pub const MinuteOffset = struct {
    negative: bool,
    hour: u8,
    minute: u8,

    pub fn minutes(offset: MinuteOffset) i32 {
        const total = @as(i32, offset.hour) * 60 + offset.minute;
        return if (offset.negative) -total else total;
    }
};

//
// A UTC offset; `second` is null for one written to the minute.
//
pub const Offset = struct {
    minute: MinuteOffset,
    second: ?u8,
    fraction: ?Fraction,

    //
    // The offset in nanoseconds, its seconds and fraction taking the sign of its minutes.
    //
    pub fn nanoseconds(offset: Offset) i64 {
        const fraction: i64 = if (offset.fraction) |found| found.nanoseconds() orelse 0 else 0;
        const seconds = @as(i64, @abs(offset.minute.minutes())) * 60 + (offset.second orelse 0);
        const total = seconds * 1_000_000_000 + fraction;
        return if (offset.minute.negative) -total else total;
    }
};

pub const OffsetOrZ = union(enum) { z, offset: Offset };

pub const Zone = union(enum) { name: []const u8, offset: MinuteOffset };

pub const ZoneAnnotation = struct { critical: bool, zone: Zone };

pub const Record = struct {
    date: ?Date = null,
    time: ?Time = null,
    offset: ?OffsetOrZ = null,
    zone: ?ZoneAnnotation = null,
    calendar: ?[]const u8 = null,
};

//
// ixdtf 0.6.5's cursor, the version node 26 links. current() is the byte at the position and
// peek_n(n) the one n further on; next() returns the current byte and moves on even past the
// end. Many loops read a byte with next() and then test the byte after it, so the last byte
// before a closing bracket or "=" is never itself checked; that is node's behaviour too.
//
const Cursor = struct {
    source: []const u8,
    pos: usize = 0,

    fn peek_n(cursor: *const Cursor, n: usize) ?u8 {
        const at = cursor.pos + n;
        return if (at < cursor.source.len) cursor.source[at] else null;
    }

    fn current(cursor: *const Cursor) ?u8 {
        return cursor.peek_n(0);
    }

    //
    // check_or: the test on the current byte, or `default` at the end.
    //
    fn check_or(cursor: *const Cursor, default: bool, comptime matches: fn (u8) bool) bool {
        const ch = cursor.current() orelse return default;
        return matches(ch);
    }

    fn next(cursor: *Cursor) ?u8 {
        const result = cursor.current();
        cursor.pos += 1;
        return result;
    }

    fn next_or_end(cursor: *Cursor) Error!u8 {
        return cursor.next() orelse error.AbruptEnd;
    }

    //
    // The next byte as a digit, null for another byte, and AbruptEnd at the end.
    //
    fn next_digit(cursor: *Cursor) Error!?u8 {
        const ch = try cursor.next_or_end();
        return if (is_digit(ch)) ch - '0' else null;
    }

    fn advance_if(cursor: *Cursor, condition: bool) void {
        if (condition) cursor.pos += 1;
    }

    //
    // The source from `start` to the position, which fails as ixdtf's slice does when the
    // position has run past the end.
    //
    fn slice(cursor: *const Cursor, start: usize) Error![]const u8 {
        if (cursor.pos > cursor.source.len) return error.ImplAssert;
        return cursor.source[start..cursor.pos];
    }

    fn close(cursor: *Cursor) Error!void {
        if (cursor.pos < cursor.source.len) return error.InvalidEnd;
    }
};

fn is_digit(ch: u8) bool {
    return ch >= '0' and ch <= '9';
}
fn is_lower(ch: u8) bool {
    return ch >= 'a' and ch <= 'z';
}
fn is_alpha(ch: u8) bool {
    return is_lower(ch) or (ch >= 'A' and ch <= 'Z');
}
fn is_sign(ch: u8) bool {
    return ch == '+' or ch == '-';
}
fn is_hyphen(ch: u8) bool {
    return ch == '-';
}
fn is_colon(ch: u8) bool {
    return ch == ':';
}
fn is_time_designator(ch: u8) bool {
    return ch == 'T' or ch == 't';
}
fn is_date_time_separator(ch: u8) bool {
    return is_time_designator(ch) or ch == ' ';
}
fn is_utc_designator(ch: u8) bool {
    return ch == 'Z' or ch == 'z';
}
fn is_sign_or_utc(ch: u8) bool {
    return is_sign(ch) or is_utc_designator(ch);
}
fn is_decimal_separator(ch: u8) bool {
    return ch == '.' or ch == ',';
}
fn is_open(ch: u8) bool {
    return ch == '[';
}
fn is_close(ch: u8) bool {
    return ch == ']';
}
fn is_critical(ch: u8) bool {
    return ch == '!';
}
fn is_equals(ch: u8) bool {
    return ch == '=';
}
fn is_key_leading(ch: u8) bool {
    return is_lower(ch) or ch == '_';
}
fn is_key_char(ch: u8) bool {
    return is_key_leading(ch) or is_digit(ch) or ch == '-';
}
fn is_value_component(ch: u8) bool {
    return is_digit(ch) or is_alpha(ch);
}
fn is_tz_leading(ch: u8) bool {
    return is_alpha(ch) or ch == '_' or ch == '.';
}
fn is_tz_char(ch: u8) bool {
    return is_tz_leading(ch) or is_digit(ch) or ch == '-' or ch == '+';
}
fn is_colon_or_digit(ch: u8) bool {
    return is_colon(ch) or is_digit(ch);
}

// ==== Dates ====

fn parse_year(cursor: *Cursor) Error!i32 {
    if (cursor.check_or(false, is_sign)) {
        const negative = cursor.next().? == '-';
        var value: i32 = 0;
        for (0..6) |_| {
            const digit = try cursor.next_digit() orelse return error.DateExtendedYear;
            value = value * 10 + digit;
        }
        if (negative and value == 0) return error.DateExtendedYear;
        return if (negative) -value else value;
    }
    var value: i32 = 0;
    for (0..4) |_| {
        const digit = try cursor.next_digit() orelse return error.DateYear;
        value = value * 10 + digit;
    }
    return value;
}

fn parse_two(cursor: *Cursor, failure: Error) Error!u8 {
    const first = try cursor.next_digit() orelse return failure;
    const second = try cursor.next_digit() orelse return failure;
    return first * 10 + second;
}

fn parse_month(cursor: *Cursor) Error!u8 {
    const month = try parse_two(cursor, error.DateMonth);
    if (month < 1 or month > 12) return error.InvalidMonthRange;
    return month;
}

pub fn is_leap_year(year: i64) bool {
    return @mod(year, 4) == 0 and (@mod(year, 100) != 0 or @mod(year, 400) == 0);
}

pub fn days_in_month(year: i64, month: u8) u8 {
    return switch (month) {
        1, 3, 5, 7, 8, 10, 12 => 31,
        4, 6, 9, 11 => 30,
        else => if (is_leap_year(year)) 29 else 28,
    };
}

pub fn is_valid_date(year: i64, month: u8, day: u8) bool {
    return month >= 1 and month <= 12 and day >= 1 and day <= days_in_month(year, month);
}

fn parse_date(cursor: *Cursor) Error!Date {
    const year = try parse_year(cursor);
    const ch = cursor.current() orelse return error.AbruptEnd;
    const hyphenated = is_hyphen(ch);
    cursor.advance_if(hyphenated);
    const month = try parse_month(cursor);
    const second_hyphen = cursor.check_or(false, is_hyphen);
    if (hyphenated != second_hyphen) return error.DateSeparator;
    cursor.advance_if(second_hyphen);
    const day = try parse_two(cursor, error.DateDay);
    if (day < 1 or day > days_in_month(year, month)) return error.InvalidDayRange;
    return .{ .year = year, .month = month, .day = day };
}

fn parse_year_month(cursor: *Cursor) Error!Date {
    const year = try parse_year(cursor);
    cursor.advance_if(cursor.check_or(false, is_hyphen));
    const month = try parse_month(cursor);
    return .{ .year = year, .month = month, .day = 1 };
}

fn parse_month_day(cursor: *Cursor) Error!Date {
    const first = cursor.current() orelse return error.AbruptEnd;
    const hyphenated = is_hyphen(first);
    cursor.advance_if(hyphenated);
    var balanced = false;
    if (hyphenated) {
        const second = cursor.current() orelse return error.AbruptEnd;
        balanced = is_hyphen(second);
    }
    cursor.advance_if(balanced);
    if (hyphenated and !balanced) return error.MonthDayHyphen;
    const month = try parse_month(cursor);
    cursor.advance_if(cursor.check_or(false, is_hyphen));
    const day = try parse_two(cursor, error.DateDay);
    const valid = switch (month) {
        2, 4, 6, 9, 11 => day < 31 and !(month == 2 and day == 30),
        else => day <= 31,
    };
    if (!valid) return error.InvalidMonthDay;
    return .{ .year = 0, .month = month, .day = day };
}

// ==== Times ====

fn parse_hour(cursor: *Cursor) Error!u8 {
    const hour = try parse_two(cursor, error.TimeHour);
    if (hour > 23) return error.TimeHour;
    return hour;
}

//
// A minute, or a second when `leap` allows 60.
//
fn parse_minute_second(cursor: *Cursor, leap: bool) Error!u8 {
    const failure: Error = if (leap) error.TimeSecond else error.TimeMinuteSecond;
    const value = try parse_two(cursor, failure);
    if (value > @as(u8, if (leap) 60 else 59)) return failure;
    return value;
}

fn parse_fraction(cursor: *Cursor) Error!?Fraction {
    if (!cursor.check_or(false, is_decimal_separator)) return null;
    cursor.pos += 1;
    var value: u64 = 0;
    var digits: u8 = 0;
    while (cursor.check_or(false, is_digit)) {
        const ch = cursor.next().?;
        if (digits < 18) value = value * 10 + (ch - '0');
        digits +|= 1;
    }
    if (digits == 0) return error.FractionPart;
    return .{ .digits = digits, .value = value };
}

fn parse_time(cursor: *Cursor) Error!Time {
    const hour = try parse_hour(cursor);
    if (!cursor.check_or(false, is_colon_or_digit)) return .{ .hour = hour, .minute = 0, .second = 0, .fraction = null };
    const separated = cursor.check_or(false, is_colon);
    cursor.advance_if(separated);
    const minute = try parse_minute_second(cursor, false);
    if (!cursor.check_or(false, is_colon_or_digit)) return .{ .hour = hour, .minute = minute, .second = 0, .fraction = null };
    const second_separated = cursor.check_or(false, is_colon);
    if (separated != second_separated) return error.TimeSeparator;
    cursor.advance_if(second_separated);
    const second = try parse_minute_second(cursor, true);
    return .{ .hour = hour, .minute = minute, .second = second, .fraction = try parse_fraction(cursor) };
}

// ==== Offsets and time zones ====

const MinuteOffsetParse = struct { offset: MinuteOffset, separated: bool };

fn parse_minute_offset(cursor: *Cursor) Error!MinuteOffsetParse {
    const sign = try cursor.next_or_end();
    if (!is_sign(sign)) return error.OffsetNeedsSign;
    const hour = try parse_hour(cursor);
    if (!cursor.check_or(false, is_colon_or_digit)) {
        return .{ .offset = .{ .negative = sign == '-', .hour = hour, .minute = 0 }, .separated = false };
    }
    const separated = cursor.check_or(false, is_colon);
    cursor.advance_if(separated);
    const minute = try parse_minute_second(cursor, false);
    return .{ .offset = .{ .negative = sign == '-', .hour = hour, .minute = minute }, .separated = separated };
}

fn parse_offset(cursor: *Cursor) Error!Offset {
    const found = try parse_minute_offset(cursor);
    if (!cursor.check_or(false, is_colon_or_digit)) return .{ .minute = found.offset, .second = null, .fraction = null };
    if (found.separated != is_colon(cursor.current().?)) return error.UtcTimeSeparator;
    cursor.advance_if(cursor.check_or(false, is_colon));
    const second = try parse_minute_second(cursor, false);
    return .{ .minute = found.offset, .second = second, .fraction = try parse_fraction(cursor) };
}

fn parse_minute_offset_strict(cursor: *Cursor) Error!MinuteOffset {
    const found = try parse_minute_offset(cursor);
    if (cursor.check_or(false, is_colon_or_digit)) return error.InvalidMinutePrecisionOffset;
    return found.offset;
}

fn parse_date_time_offset(cursor: *Cursor) Error!OffsetOrZ {
    if (cursor.check_or(false, is_utc_designator)) {
        cursor.pos += 1;
        return .z;
    }
    return .{ .offset = try parse_offset(cursor) };
}

fn parse_iana_name(cursor: *Cursor) Error![]const u8 {
    if (!cursor.check_or(false, is_tz_leading)) return error.TzLeadingChar;
    const start = cursor.pos;
    while (cursor.next()) |ch| {
        if (cursor.check_or(true, is_close)) break;
        if (ch == '/') {
            if (!cursor.check_or(false, is_tz_char)) return error.IanaCharPostSeparator;
            continue;
        }
        if (!is_tz_char(ch)) return error.IanaChar;
    }
    return cursor.slice(start);
}

fn parse_zone(cursor: *Cursor) Error!Zone {
    const ch = cursor.current() orelse return error.AbruptEnd;
    if (is_tz_leading(ch)) return .{ .name = try parse_iana_name(cursor) };
    if (is_sign(ch)) return .{ .offset = try parse_minute_offset_strict(cursor) };
    return error.TzLeadingChar;
}

fn parse_zone_annotation_body(cursor: *Cursor) Error!ZoneAnnotation {
    if (!is_open(try cursor.next_or_end())) return error.AnnotationOpen;
    const critical = cursor.check_or(false, is_critical);
    cursor.advance_if(critical);
    const zone = try parse_zone(cursor);
    if (!is_close(try cursor.next_or_end())) return error.AnnotationClose;
    return .{ .critical = critical, .zone = zone };
}

//
// The first bracket, called with the cursor on "[": a time zone, or null when it is a key and
// value. A lowercase start is shared with annotation keys, so the bracket is scanned for "="
// before it closes.
//
fn parse_zone_annotation(cursor: *Cursor) Error!?ZoneAnnotation {
    var at: usize = 1;
    const flag = cursor.peek_n(at) orelse return error.AbruptEnd;
    if (is_critical(flag)) at += 1;
    const leading = cursor.peek_n(at) orelse return error.AbruptEnd;
    if (!is_key_leading(leading)) return try parse_zone_annotation_body(cursor);
    at += 1;
    while (cursor.peek_n(at)) |ch| : (at += 1) {
        if (is_equals(ch)) return null;
        if (is_close(ch)) return try parse_zone_annotation_body(cursor);
    }
    return error.AbruptEnd;
}

//
// What temporal_rs's annotation handler keeps: the first calendar, and whether a later one
// came where either was marked critical.
//
const Annotations = struct {
    calendar: ?[]const u8 = null,
    calendar_critical: bool = false,
    critical_duplicate: bool = false,
    // Set for ixdtf's own handler, which temporal_rs uses unchanged in one place: there two
    // different calendars fail at once when either is critical.
    raw: bool = false,
};

fn parse_key(cursor: *Cursor) Error![]const u8 {
    const start = cursor.pos;
    const leading = cursor.next() orelse return error.AnnotationKeyLeadingChar;
    if (!is_key_leading(leading)) return error.AnnotationKeyLeadingChar;
    while (cursor.next()) |ch| {
        if (cursor.check_or(false, is_equals)) return cursor.slice(start);
        if (!is_key_char(ch)) return error.AnnotationKeyChar;
    }
    return error.AnnotationChar;
}

fn parse_value(cursor: *Cursor) Error![]const u8 {
    const start = cursor.pos;
    cursor.pos += 1;
    while (cursor.next()) |ch| {
        if (cursor.check_or(false, is_close)) return cursor.slice(start);
        if (is_hyphen(ch)) {
            const after = cursor.current() orelse return error.AnnotationValueCharPostHyphen;
            if (!is_value_component(after)) return error.AnnotationValueCharPostHyphen;
            cursor.pos += 1;
            continue;
        }
        if (!is_value_component(ch)) return error.AnnotationValueChar;
    }
    return error.AnnotationValueChar;
}

fn parse_key_value(cursor: *Cursor, annotations: *Annotations) Error!void {
    if (!is_open(try cursor.next_or_end())) return error.AnnotationOpen;
    const critical = cursor.check_or(false, is_critical);
    cursor.advance_if(critical);
    const key = try parse_key(cursor);
    if (!is_equals(try cursor.next_or_end())) return error.AnnotationKeyValueSeparator;
    const value = try parse_value(cursor);
    if (!is_close(try cursor.next_or_end())) return error.AnnotationClose;

    if (std.mem.eql(u8, key, "u-ca")) {
        if (annotations.calendar == null) {
            annotations.calendar = value;
            annotations.calendar_critical = critical;
        } else if (annotations.raw) {
            if (!std.mem.eql(u8, annotations.calendar.?, value) and (annotations.calendar_critical or critical)) {
                return error.CriticalDuplicateCalendar;
            }
        } else if (annotations.calendar_critical or critical) {
            annotations.critical_duplicate = true;
        }
    } else if (critical) {
        return error.UnrecognizedCritical;
    }
}

//
// The annotations, called with the cursor on "[".
//
fn parse_annotation_set(cursor: *Cursor, record: *Record, annotations: *Annotations) Error!void {
    record.zone = try parse_zone_annotation(cursor);
    while (cursor.check_or(false, is_open)) try parse_key_value(cursor, annotations);
}

// ==== The four productions ====

pub const Variant = enum { date_time, time, year_month, month_day };

//
// ixdtf's four entry points. A year-month or month-day with annotations is not checked for
// bytes after them, as in ixdtf 0.6.5.
//
fn parse_variant(source: []const u8, variant: Variant, annotations: *Annotations) Error!Record {
    var cursor = Cursor{ .source = source };
    var record = Record{};
    switch (variant) {
        .date_time => {
            record.date = try parse_date(&cursor);
            if (cursor.check_or(false, is_date_time_separator)) {
                cursor.pos += 1;
                record.time = try parse_time(&cursor);
                if (cursor.check_or(false, is_sign_or_utc)) record.offset = try parse_date_time_offset(&cursor);
            }
            if (!cursor.check_or(false, is_open)) {
                try cursor.close();
                return record;
            }
            try parse_annotation_set(&cursor, &record, annotations);
            try cursor.close();
        },
        .year_month, .month_day => {
            record.date = if (variant == .year_month) try parse_year_month(&cursor) else try parse_month_day(&cursor);
            if (!cursor.check_or(false, is_open)) {
                try cursor.close();
                return record;
            }
            try parse_annotation_set(&cursor, &record, annotations);
        },
        .time => {
            cursor.advance_if(cursor.check_or(false, is_time_designator));
            record.time = try parse_time(&cursor);
            if (cursor.check_or(false, is_sign_or_utc)) record.offset = try parse_date_time_offset(&cursor);
            if (!cursor.check_or(false, is_open)) {
                try cursor.close();
                try check_time_ambiguity(source);
                return record;
            }
            try check_time_ambiguity(source);
            try parse_annotation_set(&cursor, &record, annotations);
            try cursor.close();
        },
    }
    return record;
}

//
// A time must not also read as a month-day or a year-month from the string's start, however
// much of the string that reading takes.
//
fn check_time_ambiguity(source: []const u8) Error!void {
    var as_month_day = Cursor{ .source = source };
    if (parse_month_day(&as_month_day)) |_| return error.AmbiguousTimeMonthDay else |_| {}
    var as_year_month = Cursor{ .source = source };
    if (parse_year_month(&as_year_month)) |_| return error.AmbiguousTimeYearMonth else |_| {}
}

//
// temporal_rs's parse_ixdtf: one production and the checks Temporal adds to it, a time or
// an offset with more than nine fraction digits among them.
//
pub fn parse_ixdtf(source: []const u8, variant: Variant) Error!Record {
    var annotations = Annotations{};
    var record = try parse_variant(source, variant, &annotations);
    if (record.time) |time| {
        if (time.fraction) |fraction| {
            if (fraction.nanoseconds() == null) return error.FractionalTimeMoreThanNineDigits;
        }
    }
    if (record.offset) |offset| switch (offset) {
        .offset => |found| if (found.fraction) |fraction| {
            if (fraction.nanoseconds() == null) return error.FractionalTimeMoreThanNineDigits;
        },
        .z => {},
    };
    record.calendar = annotations.calendar;
    if (variant == .year_month or variant == .month_day) {
        if (annotations.calendar) |calendar| {
            if (!std.ascii.eqlIgnoreCase(calendar, "iso8601")) return error.CalendarNotIso;
        }
    }
    if (annotations.critical_duplicate) return error.DuplicateCriticalCalendar;
    if (variant != .time and record.date == null) return error.MissingDate;
    if (record.date) |date| {
        const year: i64 = if (variant == .month_day) 1972 else date.year;
        const day: u8 = if (variant == .year_month) 1 else date.day;
        if (!is_valid_date(year, date.month, day)) return error.InvalidIsoDate;
    }
    return record;
}

pub fn parse_date_time(source: []const u8) Error!Record {
    const record = try parse_ixdtf(source, .date_time);
    if (record.offset != null and record.offset.? == .z) return error.UtcDesignatorInDateTime;
    return record;
}

pub fn parse_zoned_date_time(source: []const u8) Error!Record {
    const record = try parse_ixdtf(source, .date_time);
    if (record.zone == null) return error.TimeZoneAnnotationRequired;
    return record;
}

pub const InstantRecord = struct { date: Date, time: Time, offset: OffsetOrZ };

pub fn parse_instant(source: []const u8) Error!InstantRecord {
    const record = try parse_ixdtf(source, .date_time);
    const date = record.date orelse return error.InstantFieldsMissing;
    const time = record.time orelse return error.InstantFieldsMissing;
    const offset = record.offset orelse return error.InstantFieldsMissing;
    return .{ .date = date, .time = time, .offset = offset };
}

fn check_no_z(record: Record) Error!Record {
    if (record.offset != null and record.offset.? == .z) return error.UtcDesignatorInPlain;
    return record;
}

//
// A year-month or month-day string; when that production fails, a date-time string is tried,
// and the first error is the one reported.
//
pub fn parse_year_month_string(source: []const u8) Error!Record {
    return parse_short_date(source, .year_month);
}

pub fn parse_month_day_string(source: []const u8) Error!Record {
    return parse_short_date(source, .month_day);
}

fn parse_short_date(source: []const u8, variant: Variant) Error!Record {
    const record = parse_ixdtf(source, variant) catch |err| {
        const date_time = parse_date_time(source) catch return err;
        return check_no_z(date_time);
    };
    return check_no_z(record);
}

//
// A PlainTime string: the time production, else a date-time with a time in it.
//
pub fn parse_time_string(source: []const u8) Error!Time {
    if (parse_ixdtf(source, .time)) |record| {
        const checked = try check_no_z(record);
        return checked.time orelse error.TimeRequired;
    } else |err| {
        const record = parse_date_time(source) catch return err;
        return record.time orelse error.TimeRequired;
    }
}

//
// TimeZoneParser::parse_identifier: a whole string that is a minute offset or a time zone
// name.
//
pub fn parse_time_zone_identifier(source: []const u8) Error!Zone {
    var cursor = Cursor{ .source = source };
    const zone = try parse_zone(&cursor);
    try cursor.close();
    return zone;
}

//
// UtcOffset::from_utf8: a whole string that is a UTC offset, to the minute or finer, as the
// offset field of a ZonedDateTime property bag gives it.
//
pub fn parse_utc_offset(source: []const u8) Error!Offset {
    var cursor = Cursor{ .source = source };
    const offset = try parse_offset(&cursor);
    try cursor.close();
    if (offset.fraction) |fraction| {
        if (fraction.nanoseconds() == null) return error.FractionalTimeMoreThanNineDigits;
    }
    return offset;
}

//
// What parse_allowed_timezone_formats takes from a full string: its bracketed zone, else Z
// as UTC, else a minute offset. Null when no production matches or none of those is there.
//
pub const ZoneFromString = union(enum) { zone: Zone, utc };

pub fn parse_time_zone_from_string(source: []const u8) ?ZoneFromString {
    // The time production is ixdtf's alone here, without temporal_rs's checks.
    var raw = Annotations{ .raw = true };
    const record = if (parse_ixdtf(source, .date_time)) |found|
        found
    else |_| if (parse_variant(source, .time, &raw)) |found|
        found
    else |_| if (parse_ixdtf(source, .year_month)) |found|
        found
    else |_| if (parse_ixdtf(source, .month_day)) |found|
        found
    else |_|
        return null;
    if (record.zone) |annotation| return .{ .zone = annotation.zone };
    const offset = record.offset orelse return null;
    return switch (offset) {
        .z => .utc,
        .offset => |found| if (found.second == null) .{ .zone = .{ .offset = found.minute } } else null,
    };
}

test {
    _ = @import("temporal-parse.test.zig");
}
