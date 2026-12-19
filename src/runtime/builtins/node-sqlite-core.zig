//
// A SQLite database engine in pure Zig over the standard library alone: SQL parsing and
// execution plus reading and writing genuine SQLite database file images, so the node:sqlite
// module layer needs no linked SQLite library. The Database type holds tables, indexes and
// views in memory; serialize writes a file image other SQLite readers open, and deserialize
// loads one. The supported SQL and file-format scope is the subset the module layer exposes.
//

const std = @import("std");
const platform_module = @import("../platform.zig");

const assert = std.debug.assert;

//
// The error set every fallible operation here returns: SqliteError for a database error whose
// code and message take_error then gives, and OutOfMemory for an allocation failure.
//
pub const Error = error{
    SqliteError,
    OutOfMemory,
};

//
// One SQLite value. Text and blob slices are owned by the value and allocated with the
// database allocator, so value_deinit frees them with that same allocator.
//
pub const Value = union(enum) {
    null,
    integer: i64,
    real: f64,
    text: []u8,
    blob: []u8,
};

//
// Frees the owned slice a text or blob value holds, with the allocator that made it.
//
pub fn value_deinit(allocator: std.mem.Allocator, value: Value) void {
    assert(@intFromEnum(std.meta.activeTag(value)) <= 4);
    assert(value != .real or !std.math.isNan(value.real));
    switch (value) {
        .text => |bytes| allocator.free(bytes),
        .blob => |bytes| allocator.free(bytes),
        else => {},
    }
}

//
// Returns an owned copy of a value, duplicating any text or blob slice with the allocator
// given, so the copy outlives the original.
//
pub fn value_clone(allocator: std.mem.Allocator, value: Value) Error!Value {
    assert(@intFromEnum(std.meta.activeTag(value)) <= 4);
    assert(value != .real or !std.math.isNan(value.real));
    switch (value) {
        .null => return .null,
        .integer => |number| return .{ .integer = number },
        .real => |number| return .{ .real = number },
        .text => |bytes| return .{ .text = try allocator.dupe(u8, bytes) },
        .blob => |bytes| return .{ .blob = try allocator.dupe(u8, bytes) },
    }
}

//
// The description of one result column a statement gives: its result name and, when it comes
// straight from a table column, that column, table, database and declared type.
//
pub const ColumnInfo = struct {
    name: []const u8,
    column: ?[]const u8,
    table: ?[]const u8,
    database: ?[]const u8,
    type: ?[]const u8,
};

//
// One database error: the SQLite result code and an owned message slice the caller frees
// with the database allocator.
//
pub const ErrorInfo = struct {
    code: i32,
    message: []u8,
};

//
// A scalar function the module layer registers: its name, its argument count (-1 for any
// count), an opaque context and the call itself. Argument values are borrowed for the call;
// the returned value is owned and allocated with the database allocator.
//
pub const UserFunction = struct {
    name: []const u8,
    arg_count: i32,
    context: ?*anyopaque,
    call: *const fn (context: ?*anyopaque, args: []const Value) anyerror!Value,
};

//
// An aggregate function the module layer registers. The accumulator value passes by value:
// start returns an owned accumulator, step takes ownership of the accumulator it is given and
// returns the next owned one, and result takes ownership and returns the owned final value.
// Argument values in step are borrowed for the call.
//
pub const AggregateFunction = struct {
    name: []const u8,
    arg_count: i32,
    context: ?*anyopaque,
    start: *const fn (context: ?*anyopaque) anyerror!Value,
    step: *const fn (context: ?*anyopaque, accumulator: Value, args: []const Value) anyerror!Value,
    result: *const fn (context: ?*anyopaque, accumulator: Value) anyerror!Value,
};

//
// The type affinity of a column or expression, which decides the conversions SQLite applies
// when a value is stored or compared. The blob affinity means no affinity at all.
//
pub const Affinity = enum {
    blob,
    text,
    numeric,
    integer,
    real,
};

//
// Returns the affinity a declared type name gives a column, by the substring rules SQLite
// defines: INT first, then CHAR, CLOB or TEXT, then BLOB or an empty name, then REAL, FLOA
// or DOUB, and numeric for the rest.
//
pub fn affinity_of_type(type_name: ?[]const u8) Affinity {
    assert(type_name == null or type_name.?.len < 10000);
    assert(@intFromEnum(Affinity.real) == 4);
    const name = type_name orelse return .blob;
    if (contains_ignore_case(name, "INT")) {
        return .integer;
    }
    if (contains_ignore_case(name, "CHAR")) {
        return .text;
    }
    if (contains_ignore_case(name, "CLOB")) {
        return .text;
    }
    if (contains_ignore_case(name, "TEXT")) {
        return .text;
    }
    if (name.len == 0) {
        return .blob;
    }
    if (contains_ignore_case(name, "BLOB")) {
        return .blob;
    }
    if (contains_ignore_case(name, "REAL")) {
        return .real;
    }
    if (contains_ignore_case(name, "FLOA")) {
        return .real;
    }
    if (contains_ignore_case(name, "DOUB")) {
        return .real;
    }
    return .numeric;
}

//
// Returns whether a text holds a needle substring with ASCII letters compared without case,
// which the affinity and keyword checks use.
//
pub fn contains_ignore_case(text: []const u8, needle: []const u8) bool {
    assert(needle.len > 0);
    assert(text.len < 1000000);
    if (needle.len > text.len) {
        return false;
    }
    var start: usize = 0;
    while (start + needle.len <= text.len) : (start += 1) {
        if (std.ascii.eqlIgnoreCase(text[start .. start + needle.len], needle)) {
            return true;
        }
    }
    return false;
}

//
// Returns the storage class rank of a value for ordering: null first, then numbers, then
// text, then blobs, as SQLite orders mixed values.
//
pub fn value_rank(value: Value) u32 {
    assert(@intFromEnum(std.meta.activeTag(value)) <= 4);
    assert(value != .real or !std.math.isNan(value.real));
    switch (value) {
        .null => return 0,
        .integer => return 1,
        .real => return 1,
        .text => return 2,
        .blob => return 3,
    }
}

//
// Returns the name of the storage class of a value, as the typeof function gives it.
//
pub fn value_type_name(value: Value) []const u8 {
    assert(@intFromEnum(std.meta.activeTag(value)) <= 4);
    assert(value_rank(value) <= 3);
    switch (value) {
        .null => return "null",
        .integer => return "integer",
        .real => return "real",
        .text => return "text",
        .blob => return "blob",
    }
}

//
// Compares two byte slices under a named collation and returns -1, 0 or 1: BINARY is byte
// order, NOCASE folds ASCII letters, and RTRIM ignores trailing spaces. An unknown collation
// name compares as BINARY here; the parser rejects unknown names before this runs.
//
pub fn compare_text(left: []const u8, right: []const u8, collation: []const u8) i32 {
    assert(collation.len > 0);
    assert(left.len < 100000000);
    var left_bytes = left;
    var right_bytes = right;
    if (std.ascii.eqlIgnoreCase(collation, "RTRIM")) {
        left_bytes = std.mem.trimEnd(u8, left_bytes, " ");
        right_bytes = std.mem.trimEnd(u8, right_bytes, " ");
    }
    const shared = @min(left_bytes.len, right_bytes.len);
    var index: usize = 0;
    while (index < shared) : (index += 1) {
        var left_byte = left_bytes[index];
        var right_byte = right_bytes[index];
        if (std.ascii.eqlIgnoreCase(collation, "NOCASE")) {
            left_byte = std.ascii.toUpper(left_byte);
            right_byte = std.ascii.toUpper(right_byte);
        }
        if (left_byte < right_byte) {
            return -1;
        }
        if (left_byte > right_byte) {
            return 1;
        }
    }
    if (left_bytes.len < right_bytes.len) {
        return -1;
    }
    if (left_bytes.len > right_bytes.len) {
        return 1;
    }
    return 0;
}

//
// Compares an integer with a real number exactly, without the rounding a conversion of the
// integer to a real would add, and returns -1, 0 or 1.
//
pub fn compare_integer_real(integer: i64, real: f64) i32 {
    assert(!std.math.isNan(real));
    assert(real != std.math.inf(f64) or integer < std.math.maxInt(i64));
    if (real >= 9223372036854775808.0) {
        return -1;
    }
    if (real < -9223372036854775808.0) {
        return 1;
    }
    const truncated: i64 = @intFromFloat(real);
    if (integer < truncated) {
        return -1;
    }
    if (integer > truncated) {
        return 1;
    }
    const fraction = real - @as(f64, @floatFromInt(truncated));
    if (fraction > 0) {
        return -1;
    }
    if (fraction < 0) {
        return 1;
    }
    return 0;
}

//
// Compares two values in SQLite order under a collation and returns -1, 0 or 1. Null sorts
// before every other value and equals only null here, which grouping and distinct tests use;
// the comparison operators handle null separately.
//
pub fn compare_values(left: Value, right: Value, collation: []const u8) i32 {
    assert(collation.len > 0);
    assert(left != .real or !std.math.isNan(left.real));
    const left_rank = value_rank(left);
    const right_rank = value_rank(right);
    if (left_rank < right_rank) {
        return -1;
    }
    if (left_rank > right_rank) {
        return 1;
    }
    switch (left) {
        .null => return 0,
        .integer => |left_number| {
            switch (right) {
                .integer => |right_number| {
                    if (left_number < right_number) {
                        return -1;
                    }
                    if (left_number > right_number) {
                        return 1;
                    }
                    return 0;
                },
                .real => |right_number| return compare_integer_real(left_number, right_number),
                else => unreachable,
            }
        },
        .real => |left_number| {
            switch (right) {
                .integer => |right_number| {
                    return -compare_integer_real(right_number, left_number);
                },
                .real => |right_number| {
                    if (left_number < right_number) {
                        return -1;
                    }
                    if (left_number > right_number) {
                        return 1;
                    }
                    return 0;
                },
                else => unreachable,
            }
        },
        .text => |left_bytes| return compare_text(left_bytes, right.text, collation),
        .blob => |left_bytes| return compare_text(left_bytes, right.blob, "BINARY"),
    }
}

//
// A number read from the start of a text: an integer when the text is a whole number that
// fits, otherwise a real, plus the count of bytes the number took.
//
pub const ParsedNumber = struct {
    integer: ?i64,
    real: f64,
    consumed: usize,
};

//
// Reads a number from the start of a text the way SQLite converts text to a number: leading
// spaces are skipped, then an optional sign, digits with an optional fraction and exponent.
// The result is null when no digits stand at the start. A whole number that overflows an
// integer becomes a real.
//
pub fn parse_number_prefix(text: []const u8) ?ParsedNumber {
    assert(text.len < 100000000);
    assert(@sizeOf(ParsedNumber) >= 16);
    var index: usize = 0;
    while (index < text.len and is_space_byte(text[index])) : (index += 1) {}
    const start = index;
    if (index < text.len and (text[index] == '+' or text[index] == '-')) {
        index += 1;
    }
    var digits: usize = 0;
    while (index < text.len and std.ascii.isDigit(text[index])) : (index += 1) {
        digits += 1;
    }
    var is_real = false;
    if (index < text.len and text[index] == '.') {
        var look = index + 1;
        var fraction_digits: usize = 0;
        while (look < text.len and std.ascii.isDigit(text[look])) : (look += 1) {
            fraction_digits += 1;
        }
        if (digits > 0 or fraction_digits > 0) {
            is_real = true;
            digits += fraction_digits;
            index = look;
        }
    }
    if (digits == 0) {
        return null;
    }
    if (index < text.len and (text[index] == 'e' or text[index] == 'E')) {
        var look = index + 1;
        if (look < text.len and (text[look] == '+' or text[look] == '-')) {
            look += 1;
        }
        var exponent_digits: usize = 0;
        while (look < text.len and std.ascii.isDigit(text[look])) : (look += 1) {
            exponent_digits += 1;
        }
        if (exponent_digits > 0) {
            is_real = true;
            index = look;
        }
    }
    const slice = text[start..index];
    const real = std.fmt.parseFloat(f64, slice) catch return null;
    var integer: ?i64 = null;
    if (!is_real) {
        integer = std.fmt.parseInt(i64, slice, 10) catch null;
    }
    return .{
        .integer = integer,
        .real = real,
        .consumed = index,
    };
}

//
// Returns whether a byte is one of the space characters SQLite skips around a number or a
// token.
//
pub fn is_space_byte(byte: u8) bool {
    assert(byte <= 255);
    assert(@intFromBool(byte == ' ') <= 1);
    return byte == ' ' or byte == '\t' or byte == '\n' or byte == '\r' or
        byte == 0x0b or byte == 0x0c;
}

//
// Returns whether a whole text is a well-formed number literal with only spaces around it,
// which is the test affinity conversion applies before it turns text into a number.
//
pub fn is_well_formed_number(text: []const u8) bool {
    assert(text.len < 100000000);
    assert(@intFromBool(text.len == 0) <= 1);
    const parsed = parse_number_prefix(text) orelse return false;
    var index = parsed.consumed;
    while (index < text.len and is_space_byte(text[index])) : (index += 1) {}
    return index == text.len;
}

//
// Returns the integer a value converts to, or null for a null value. Text and blob bytes
// convert by the number at their start, with zero when there is none, and a real truncates
// toward zero with saturation at the integer ends, as a cast does.
//
pub fn value_to_integer(value: Value) ?i64 {
    assert(@intFromEnum(std.meta.activeTag(value)) <= 4);
    assert(value != .real or !std.math.isNan(value.real));
    switch (value) {
        .null => return null,
        .integer => |number| return number,
        .real => |number| return real_to_integer(number),
        .text => |bytes| return text_to_integer(bytes),
        .blob => |bytes| return text_to_integer(bytes),
    }
}

//
// Returns the integer a real number truncates to, saturating at the largest and smallest
// integers for values beyond them, including infinities.
//
pub fn real_to_integer(number: f64) i64 {
    assert(!std.math.isNan(number));
    assert(number != 0 or real_to_integer_zero_is_zero());
    if (number >= 9223372036854775808.0) {
        return std.math.maxInt(i64);
    }
    if (number <= -9223372036854775809.0) {
        return std.math.minInt(i64);
    }
    return @intFromFloat(number);
}

//
// Returns whether zero converts to the integer zero, a fixed point the saturation bounds in
// real_to_integer rely on.
//
pub fn real_to_integer_zero_is_zero() bool {
    assert(@as(i64, 0) == 0);
    assert(9223372036854775808.0 > 0);
    return true;
}

//
// Returns the integer the number at the start of a text truncates to, or zero when the text
// holds no number at its start.
//
pub fn text_to_integer(text: []const u8) i64 {
    assert(text.len < 100000000);
    assert(@intFromBool(text.len == 0) <= 1);
    const parsed = parse_number_prefix(text) orelse return 0;
    if (parsed.integer) |integer| {
        return integer;
    }
    return real_to_integer(parsed.real);
}

//
// Returns the real number a value converts to, or null for a null value. Text and blob
// bytes convert by the number at their start, with zero when there is none.
//
pub fn value_to_real(value: Value) ?f64 {
    assert(@intFromEnum(std.meta.activeTag(value)) <= 4);
    assert(value != .real or !std.math.isNan(value.real));
    switch (value) {
        .null => return null,
        .integer => |number| return @floatFromInt(number),
        .real => |number| return number,
        .text => |bytes| return text_to_real(bytes),
        .blob => |bytes| return text_to_real(bytes),
    }
}

//
// Returns the real number at the start of a text, or zero when the text holds no number at
// its start.
//
pub fn text_to_real(text: []const u8) f64 {
    assert(text.len < 100000000);
    assert(@intFromBool(text.len == 0) <= 1);
    const parsed = parse_number_prefix(text) orelse return 0;
    return parsed.real;
}

//
// Returns whether a value is true, false or unknown under SQL logic: null is unknown, a
// number is true when it is not zero, and text or blob bytes first convert to a number.
//
pub fn value_truth(value: Value) ?bool {
    assert(@intFromEnum(std.meta.activeTag(value)) <= 4);
    assert(value != .real or !std.math.isNan(value.real));
    switch (value) {
        .null => return null,
        .integer => |number| return number != 0,
        .real => |number| return number != 0,
        .text => |bytes| return text_to_real(bytes) != 0,
        .blob => |bytes| return text_to_real(bytes) != 0,
    }
}

//
// Renders a real number as the text SQLite gives it: the shortest decimal that reads back
// to the same number, with a decimal point always present, in exponent form when the
// exponent is at least 17 or below -4. The caller frees the returned slice.
//
pub fn real_to_text(allocator: std.mem.Allocator, number: f64) Error![]u8 {
    assert(!std.math.isNan(number));
    assert(number == number);
    if (std.math.isInf(number)) {
        if (number > 0) {
            return allocator.dupe(u8, "Inf");
        }
        return allocator.dupe(u8, "-Inf");
    }
    if (number == 0) {
        return allocator.dupe(u8, "0.0");
    }
    var precision: usize = 1;
    var scientific: []u8 = &.{};
    while (precision <= 17) : (precision += 1) {
        allocator.free(scientific);
        scientific = try render_scientific(allocator, number, precision - 1);
        const back = std.fmt.parseFloat(f64, scientific) catch 0;
        if (back == number) {
            break;
        }
    }
    defer allocator.free(scientific);
    return scientific_to_sqlite_text(allocator, scientific);
}

//
// Renders a real number in scientific form with a given count of digits after the decimal
// point, which real_to_text tries at growing precisions until the text reads back exactly.
// The caller frees the returned slice.
//
pub fn render_scientific(
    allocator: std.mem.Allocator,
    number: f64,
    fraction_digits: usize,
) Error![]u8 {
    assert(!std.math.isNan(number));
    assert(fraction_digits <= 16);
    switch (fraction_digits) {
        0 => return std.fmt.allocPrint(allocator, "{e:.0}", .{number}),
        1 => return std.fmt.allocPrint(allocator, "{e:.1}", .{number}),
        2 => return std.fmt.allocPrint(allocator, "{e:.2}", .{number}),
        3 => return std.fmt.allocPrint(allocator, "{e:.3}", .{number}),
        4 => return std.fmt.allocPrint(allocator, "{e:.4}", .{number}),
        5 => return std.fmt.allocPrint(allocator, "{e:.5}", .{number}),
        6 => return std.fmt.allocPrint(allocator, "{e:.6}", .{number}),
        7 => return std.fmt.allocPrint(allocator, "{e:.7}", .{number}),
        8 => return std.fmt.allocPrint(allocator, "{e:.8}", .{number}),
        9 => return std.fmt.allocPrint(allocator, "{e:.9}", .{number}),
        10 => return std.fmt.allocPrint(allocator, "{e:.10}", .{number}),
        11 => return std.fmt.allocPrint(allocator, "{e:.11}", .{number}),
        12 => return std.fmt.allocPrint(allocator, "{e:.12}", .{number}),
        13 => return std.fmt.allocPrint(allocator, "{e:.13}", .{number}),
        14 => return std.fmt.allocPrint(allocator, "{e:.14}", .{number}),
        15 => return std.fmt.allocPrint(allocator, "{e:.15}", .{number}),
        else => return std.fmt.allocPrint(allocator, "{e:.16}", .{number}),
    }
}

//
// Turns scientific text such as -1.25e3 into the decimal or exponent text SQLite writes for
// a real number, keeping a decimal point in both forms. The caller frees the result.
//
pub fn scientific_to_sqlite_text(allocator: std.mem.Allocator, scientific: []const u8) Error![]u8 {
    assert(scientific.len >= 3);
    assert(std.mem.indexOfScalar(u8, scientific, 'e') != null);
    const split = std.mem.indexOfScalar(u8, scientific, 'e').?;
    const mantissa = scientific[0..split];
    const exponent = std.fmt.parseInt(i32, scientific[split + 1 ..], 10) catch 0;
    var digits: std.ArrayList(u8) = .empty;
    defer digits.deinit(allocator);
    var negative = false;
    for (mantissa) |byte| {
        if (byte == '-') {
            negative = true;
        } else {
            if (byte != '.') {
                try digits.append(allocator, byte);
            }
        }
    }
    while (digits.items.len > 1 and digits.items[digits.items.len - 1] == '0') {
        _ = digits.pop();
    }
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    if (negative) {
        try out.append(allocator, '-');
    }
    if (exponent < -4 or exponent >= 17) {
        try out.append(allocator, digits.items[0]);
        try out.append(allocator, '.');
        if (digits.items.len > 1) {
            try out.appendSlice(allocator, digits.items[1..]);
        } else {
            try out.append(allocator, '0');
        }
        try out.append(allocator, 'e');
        if (exponent < 0) {
            try out.append(allocator, '-');
        } else {
            try out.append(allocator, '+');
        }
        const magnitude: u32 = @intCast(@abs(exponent));
        if (magnitude < 10) {
            try out.append(allocator, '0');
        }
        const exponent_text = try std.fmt.allocPrint(allocator, "{d}", .{magnitude});
        defer allocator.free(exponent_text);
        try out.appendSlice(allocator, exponent_text);
        return out.toOwnedSlice(allocator);
    }
    if (exponent >= 0) {
        const whole_count: usize = @intCast(exponent + 1);
        var index: usize = 0;
        while (index < whole_count) : (index += 1) {
            if (index < digits.items.len) {
                try out.append(allocator, digits.items[index]);
            } else {
                try out.append(allocator, '0');
            }
        }
        try out.append(allocator, '.');
        if (digits.items.len > whole_count) {
            try out.appendSlice(allocator, digits.items[whole_count..]);
        } else {
            try out.append(allocator, '0');
        }
        return out.toOwnedSlice(allocator);
    }
    try out.appendSlice(allocator, "0.");
    var zeros: i32 = -exponent - 1;
    while (zeros > 0) : (zeros -= 1) {
        try out.append(allocator, '0');
    }
    try out.appendSlice(allocator, digits.items);
    return out.toOwnedSlice(allocator);
}

//
// Returns the text a value converts to as an owned slice, or null for a null value. Numbers
// render as SQLite renders them and blob bytes pass through unchanged.
//
pub fn value_to_text(allocator: std.mem.Allocator, value: Value) Error!?[]u8 {
    assert(@intFromEnum(std.meta.activeTag(value)) <= 4);
    assert(value != .real or !std.math.isNan(value.real));
    switch (value) {
        .null => return null,
        .integer => |number| {
            return try std.fmt.allocPrint(allocator, "{d}", .{number});
        },
        .real => |number| return try real_to_text(allocator, number),
        .text => |bytes| return try allocator.dupe(u8, bytes),
        .blob => |bytes| return try allocator.dupe(u8, bytes),
    }
}

//
// Applies an affinity to an owned value and returns the converted owned value, freeing the
// input slice when the conversion replaces it. Text affinity turns numbers into text,
// numeric and integer affinity turn well-formed number text into a number and a whole real
// into an integer, and real affinity turns an integer into a real.
//
pub fn apply_affinity(allocator: std.mem.Allocator, value: Value, affinity: Affinity) Error!Value {
    assert(@intFromEnum(std.meta.activeTag(value)) <= 4);
    assert(value != .real or !std.math.isNan(value.real));
    switch (affinity) {
        .blob => return value,
        .text => {
            switch (value) {
                .integer => |number| {
                    const text = try std.fmt.allocPrint(allocator, "{d}", .{number});
                    return .{ .text = text };
                },
                .real => |number| {
                    const text = try real_to_text(allocator, number);
                    return .{ .text = text };
                },
                else => return value,
            }
        },
        .real => {
            switch (value) {
                .integer => |number| return .{ .real = @floatFromInt(number) },
                .text => |bytes| {
                    if (is_well_formed_number(bytes)) {
                        const number = text_to_real(bytes);
                        allocator.free(bytes);
                        return .{ .real = number };
                    }
                    return value;
                },
                else => return value,
            }
        },
        .numeric, .integer => {
            switch (value) {
                .text => |bytes| {
                    if (is_well_formed_number(bytes)) {
                        const parsed = parse_number_prefix(bytes).?;
                        allocator.free(bytes);
                        if (parsed.integer) |integer| {
                            return .{ .integer = integer };
                        }
                        return real_maybe_integer(parsed.real);
                    }
                    return value;
                },
                .real => |number| return real_maybe_integer(number),
                else => return value,
            }
        },
    }
}

//
// Returns a real number as an integer value when it is a whole number inside the integer
// range, and as a real value otherwise, which numeric affinity storage uses.
//
pub fn real_maybe_integer(number: f64) Value {
    assert(!std.math.isNan(number));
    assert(number == number);
    if (number >= -9223372036854775808.0 and number < 9223372036854775808.0) {
        const integer: i64 = @intFromFloat(number);
        if (@as(f64, @floatFromInt(integer)) == number) {
            return .{ .integer = integer };
        }
    }
    return .{ .real = number };
}

//
// Casts an owned value to a named type and returns the owned result, freeing the input slice
// when the cast replaces it. A cast to a blob type name keeps the bytes, a cast to text
// renders numbers, and numeric casts read the number at the start of text or blob bytes.
//
// Returns the integer a CAST to INTEGER reads from text: an optional sign and the digit run
// after any leading spaces, saturating past the integer range, with the fraction and
// exponent parts of a longer number left unread as SQLite leaves them there.
//
pub fn cast_text_to_integer(text: []const u8) i64 {
    assert(text.len < 100000000);
    assert(@sizeOf(i64) == 8);
    var index: usize = 0;
    while (index < text.len and is_space_byte(text[index])) : (index += 1) {}
    var negative = false;
    if (index < text.len and (text[index] == '+' or text[index] == '-')) {
        negative = text[index] == '-';
        index += 1;
    }
    var magnitude: u64 = 0;
    var saturated = false;
    while (index < text.len and std.ascii.isDigit(text[index])) : (index += 1) {
        const digit: u64 = text[index] - '0';
        if (magnitude > (9223372036854775808 - digit) / 10) {
            saturated = true;
        } else {
            if (!saturated) {
                magnitude = magnitude * 10 + digit;
            }
        }
    }
    if (saturated or magnitude > 9223372036854775808) {
        if (negative) {
            return std.math.minInt(i64);
        }
        return std.math.maxInt(i64);
    }
    if (negative) {
        if (magnitude == 9223372036854775808) {
            return std.math.minInt(i64);
        }
        return -@as(i64, @intCast(magnitude));
    }
    if (magnitude == 9223372036854775808) {
        return std.math.maxInt(i64);
    }
    return @intCast(magnitude);
}

//
pub fn cast_value(allocator: std.mem.Allocator, value: Value, type_name: []const u8) Error!Value {
    assert(type_name.len > 0);
    assert(@intFromEnum(std.meta.activeTag(value)) <= 4);
    if (value == .null) {
        return .null;
    }
    const affinity = affinity_of_type(type_name);
    switch (affinity) {
        .blob => {
            switch (value) {
                .text => |bytes| return .{ .blob = bytes },
                .integer => |number| {
                    const text = try std.fmt.allocPrint(allocator, "{d}", .{number});
                    return .{ .blob = text };
                },
                .real => |number| {
                    const text = try real_to_text(allocator, number);
                    return .{ .blob = text };
                },
                else => return value,
            }
        },
        .text => {
            switch (value) {
                .blob => |bytes| return .{ .text = bytes },
                .integer => |number| {
                    const text = try std.fmt.allocPrint(allocator, "{d}", .{number});
                    return .{ .text = text };
                },
                .real => |number| {
                    const text = try real_to_text(allocator, number);
                    return .{ .text = text };
                },
                else => return value,
            }
        },
        .integer => {
            var integer: i64 = 0;
            switch (value) {
                .text => |bytes| integer = cast_text_to_integer(bytes),
                .blob => |bytes| integer = cast_text_to_integer(bytes),
                else => integer = value_to_integer(value).?,
            }
            value_deinit(allocator, value);
            return .{ .integer = integer };
        },
        .real => {
            const number = value_to_real(value).?;
            value_deinit(allocator, value);
            return .{ .real = number };
        },
        .numeric => {
            switch (value) {
                .text => |bytes| {
                    const parsed = parse_number_prefix(bytes);
                    allocator.free(bytes);
                    if (parsed) |number| {
                        if (number.integer) |integer| {
                            return .{ .integer = integer };
                        }
                        return real_maybe_integer(number.real);
                    }
                    return .{ .integer = 0 };
                },
                .blob => |bytes| {
                    const parsed = parse_number_prefix(bytes);
                    allocator.free(bytes);
                    if (parsed) |number| {
                        if (number.integer) |integer| {
                            return .{ .integer = integer };
                        }
                        return real_maybe_integer(number.real);
                    }
                    return .{ .integer = 0 };
                },
                .real => |number| return real_maybe_integer(number),
                else => return value,
            }
        },
    }
}

//
// The unary operators an expression can carry: negation, identity, bitwise not, logical
// not and the null tests that follow an expression.
//
pub const UnaryOp = enum {
    negate,
    identity,
    bit_not,
    not_op,
    is_null,
    is_not_null,
};

//
// The binary operators an expression can carry, from arithmetic through comparison to the
// logical operators. The is and is_not operators compare with null treated as a value.
//
pub const BinaryOp = enum {
    add,
    subtract,
    multiply,
    divide,
    remainder,
    concat,
    bit_and,
    bit_or,
    shift_left,
    shift_right,
    equal,
    not_equal,
    less,
    less_equal,
    greater,
    greater_equal,
    is_op,
    is_not_op,
    and_op,
    or_op,
};

//
// A column reference in an expression: an optional table qualifier and the column name, both
// owned slices the expression frees with itself.
//
pub const ColumnRef = struct {
    table: ?[]u8,
    name: []u8,
};

//
// A function call in an expression: the name, argument expressions, whether the arguments
// carry DISTINCT or a star, the ORDER BY terms an aggregate takes its rows in, an optional
// FILTER condition and whether an OVER clause stood after the call, which execution rejects
// as an unsupported window function.
//
pub const FunctionCall = struct {
    name: []u8,
    args: []*Expr,
    order_by: []OrderTerm,
    distinct: bool,
    star: bool,
    filter: ?*Expr,
    over: bool,
};

//
// One WHEN arm of a case expression: the condition or compared value and the result.
//
pub const CaseArm = struct {
    when_expr: *Expr,
    then_expr: *Expr,
};

//
// A case expression: an optional base expression compared with each arm, the arms and an
// optional else expression.
//
pub const CaseExpr = struct {
    base: ?*Expr,
    arms: []CaseArm,
    else_expr: ?*Expr,
};

//
// A between expression: the tested expression, the two bounds and whether NOT stood before
// BETWEEN.
//
pub const BetweenExpr = struct {
    value: *Expr,
    low: *Expr,
    high: *Expr,
    negated: bool,
};

//
// A like or glob expression: the tested expression, the pattern, an optional escape
// expression, whether NOT stood before the operator and which of the two operators it is.
//
pub const LikeExpr = struct {
    value: *Expr,
    pattern: *Expr,
    escape: ?*Expr,
    negated: bool,
    glob: bool,
};

//
// An in-list expression: the tested expression, the list expressions and whether NOT stood
// before IN.
//
pub const InListExpr = struct {
    value: *Expr,
    items: []*Expr,
    negated: bool,
};

//
// An in-select expression: the tested expression, the subquery and whether NOT stood before
// IN.
//
pub const InSelectExpr = struct {
    value: *Expr,
    select: *Select,
    negated: bool,
};

//
// One expression node. Every slice and child node inside is owned by the node and freed by
// expr_deinit with the database allocator.
//
pub const Expr = union(enum) {
    literal: Value,
    parameter: usize,
    column: ColumnRef,
    star: ?[]u8,
    unary: struct {
        op: UnaryOp,
        operand: *Expr,
    },
    binary: struct {
        op: BinaryOp,
        left: *Expr,
        right: *Expr,
    },
    function: FunctionCall,
    case_expr: CaseExpr,
    cast: struct {
        operand: *Expr,
        type_name: []u8,
    },
    collate: struct {
        operand: *Expr,
        collation: []u8,
    },
    between: BetweenExpr,
    like: LikeExpr,
    in_list: InListExpr,
    in_select: InSelectExpr,
    exists: *Select,
    subquery: *Select,
};

//
// One result column of a select or returning clause: the expression, an optional alias and
// the source text of the expression, which names the column when there is no alias.
//
pub const ResultColumn = struct {
    expr: *Expr,
    alias: ?[]u8,
    source_text: []u8,
};

//
// One ORDER BY term: the expression, whether it sorts descending and whether NULLS FIRST or
// NULLS LAST stood with it, with null here meaning the default placement for the direction.
//
pub const OrderTerm = struct {
    expr: *Expr,
    descending: bool,
    nulls_first: ?bool,
};

//
// The kind of a join between two from-clause sources.
//
pub const JoinKind = enum {
    cross,
    inner,
    left,
    right,
    full,
};

//
// A table named in a from clause: an optional schema, the name, an optional alias and, for a
// table-valued pragma call, its argument expressions.
//
pub const FromTable = struct {
    schema: ?[]u8,
    name: []u8,
    alias: ?[]u8,
    args: ?[]*Expr,
};

//
// A join in a from clause: the two sources, the join kind, an optional ON condition and an
// optional USING column list, which is empty for a natural join.
//
pub const JoinNode = struct {
    left: *FromNode,
    right: *FromNode,
    kind: JoinKind,
    on_expr: ?*Expr,
    using: ?[][]u8,
    natural: bool,
};

//
// One source in a from clause: a table, a subquery with an optional alias, or a join of two
// sources.
//
pub const FromNode = union(enum) {
    table: FromTable,
    subquery: struct {
        select: *Select,
        alias: ?[]u8,
    },
    join: *JoinNode,
};

//
// One core of a select statement, before compound operators combine cores: either result
// columns over a from clause with filtering and grouping, or rows of value expressions.
//
pub const SelectCore = struct {
    distinct: bool,
    items: []ResultColumn,
    from: ?*FromNode,
    where_expr: ?*Expr,
    group_by: []*Expr,
    having: ?*Expr,
    values_rows: ?[][]*Expr,
};

//
// The operator combining two select cores in a compound select.
//
pub const CompoundOp = enum {
    union_op,
    union_all,
    intersect_op,
    intersect_all,
    except_op,
    except_all,
};

//
// One common table expression: its name, optional column names and the select that fills it.
//
pub const Cte = struct {
    name: []u8,
    columns: ?[][]u8,
    select: *Select,
};

//
// A whole select statement: common table expressions, one or more cores joined by compound
// operators, ordering terms and limit and offset expressions.
//
pub const Select = struct {
    ctes: []Cte,
    recursive: bool,
    cores: []SelectCore,
    compound_ops: []CompoundOp,
    order_by: []OrderTerm,
    limit: ?*Expr,
    offset: ?*Expr,
};

//
// How an insert, update or replace statement resolves a constraint conflict, from the OR
// clause or the statement keyword itself.
//
pub const ConflictMode = enum {
    abort,
    fail,
    ignore,
    replace,
    rollback,
};

//
// One SET assignment of an update or upsert: the column name and the value expression.
//
pub const SetClause = struct {
    column: []u8,
    expr: *Expr,
};

//
// The ON CONFLICT clause of an insert: the arbiter columns and condition when given, and
// either DO NOTHING or DO UPDATE with its assignments and condition.
//
pub const Upsert = struct {
    target: ?[][]u8,
    target_where: ?*Expr,
    update: bool,
    sets: []SetClause,
    where_expr: ?*Expr,
};

//
// Where an insert takes its rows from: value rows, a select statement, or the defaults of
// every column.
//
pub const InsertSource = union(enum) {
    values: [][]*Expr,
    select: *Select,
    default_values,
};

//
// An insert or replace statement with its conflict mode, target table, optional column list,
// row source, optional upsert clause and optional returning columns.
//
pub const InsertStmt = struct {
    ctes: []Cte,
    recursive: bool,
    conflict: ConflictMode,
    schema: ?[]u8,
    name: []u8,
    alias: ?[]u8,
    columns: ?[][]u8,
    source: InsertSource,
    upsert: ?Upsert,
    returning: ?[]ResultColumn,
};

//
// An update statement with its conflict mode, target table and alias, assignments, optional
// from clause, condition, returning columns, ordering and limit.
//
pub const UpdateStmt = struct {
    ctes: []Cte,
    recursive: bool,
    conflict: ConflictMode,
    schema: ?[]u8,
    name: []u8,
    alias: ?[]u8,
    sets: []SetClause,
    from: ?*FromNode,
    where_expr: ?*Expr,
    returning: ?[]ResultColumn,
    order_by: []OrderTerm,
    limit: ?*Expr,
    offset: ?*Expr,
};

//
// A delete statement with its target table and alias, condition, returning columns, ordering
// and limit.
//
pub const DeleteStmt = struct {
    ctes: []Cte,
    recursive: bool,
    schema: ?[]u8,
    name: []u8,
    alias: ?[]u8,
    where_expr: ?*Expr,
    returning: ?[]ResultColumn,
    order_by: []OrderTerm,
    limit: ?*Expr,
    offset: ?*Expr,
};

//
// One column of a table definition: its name, declared type, affinity, constraints, default
// expression with its source text, collation, generated expression and position in the
// primary key, where zero means the column stands outside the key.
//
pub const Column = struct {
    name: []u8,
    type_name: ?[]u8,
    affinity: Affinity,
    not_null: bool,
    unique: bool,
    primary_key: u32,
    autoincrement: bool,
    default_expr: ?*Expr,
    default_text: ?[]u8,
    // Whether the default stood in parentheses, which table_info leaves out, as SQLite
    // keeps the text inside them as the column's default value.
    default_parenthesized: bool = false,
    collation: []u8,
    generated_expr: ?*Expr,
    generated_stored: bool,
    hidden: bool,
};

//
// One check constraint of a table: an optional constraint name, the expression and its source
// text, which the failure message carries when there is no name.
//
pub const Check = struct {
    name: ?[]u8,
    expr: *Expr,
    text: []u8,
};

//
// The action a foreign key takes when the parent row changes or goes away.
//
pub const ForeignAction = enum {
    no_action,
    restrict,
    cascade,
    set_null,
    set_default,
};

//
// One foreign key of a table: the child columns, the parent table and its columns, and the
// actions on parent delete and update. An empty parent column list means the parent primary
// key.
//
pub const ForeignKey = struct {
    columns: [][]u8,
    ref_table: []u8,
    ref_columns: [][]u8,
    on_delete: ForeignAction,
    on_update: ForeignAction,
};

//
// One stored row of a table: its rowid, which a WITHOUT ROWID table leaves unused, and one
// owned value per column in definition order.
//
pub const Row = struct {
    rowid: i64,
    values: []Value,
};

//
// A table or view in the schema: its name and schema, the SQL text the schema record holds,
// its columns, checks and foreign keys, its rows, and the root page the last file image gave
// it. A view holds no rows; its select text stands in view_select.
//
pub const Table = struct {
    name: []u8,
    schema_name: []u8,
    sql: ?[]u8,
    columns: []Column,
    checks: []Check,
    foreign_keys: []ForeignKey,
    rows: std.ArrayList(Row),
    without_rowid: bool,
    strict: bool,
    is_view: bool,
    view_select: ?[]u8,
    root_page: u32,
    max_rowid: i64,
};

//
// One indexed column or expression of an index, with its sort direction and collation. A
// null name means the entry is an expression.
//
pub const IndexColumn = struct {
    name: ?[]u8,
    expr: ?*Expr,
    descending: bool,
    collation: []u8,
};

//
// An index in the schema: its name, table, SQL text, uniqueness, indexed entries, optional
// partial condition and the root page the last file image gave it. Indexes a constraint
// creates on its own are not stored here; they are derived from the table definition.
//
pub const Index = struct {
    name: []u8,
    table_name: []u8,
    sql: ?[]u8,
    unique: bool,
    columns: []IndexColumn,
    where_expr: ?*Expr,
    root_page: u32,
};

//
// A trigger record read from a file image, kept so the schema round-trips. Creating a
// trigger through SQL is rejected, and a stored trigger does not run.
//
pub const Trigger = struct {
    name: []u8,
    table_name: []u8,
    sql: ?[]u8,
};

//
// A create table statement: the table definition the parser built, whether IF NOT EXISTS
// stood with it, and an optional select whose rows fill a table created as a select.
//
pub const CreateTableStmt = struct {
    table: Table,
    if_not_exists: bool,
    as_select: ?*Select,
};

//
// A create index statement: the index definition and whether IF NOT EXISTS stood with it.
//
pub const CreateIndexStmt = struct {
    index: Index,
    if_not_exists: bool,
};

//
// A create view statement: the name, schema, optional column names, the select text and the
// parsed select, with whether IF NOT EXISTS stood with it.
//
pub const CreateViewStmt = struct {
    sql: []u8,
    schema_name: []u8,
    name: []u8,
    columns: ?[][]u8,
    select_text: []u8,
    select: *Select,
    if_not_exists: bool,
};

//
// The kind of schema object a drop statement removes.
//
pub const DropKind = enum {
    table,
    index,
    view,
    trigger,
};

//
// A drop statement: what it removes, the name and schema, and whether IF EXISTS stood with
// it.
//
pub const DropStmt = struct {
    kind: DropKind,
    schema: ?[]u8,
    name: []u8,
    if_exists: bool,
};

//
// An alter table statement: adding a column, renaming the table or a column, or dropping a
// column.
//
pub const AlterStmt = union(enum) {
    add_column: struct {
        schema: ?[]u8,
        name: []u8,
        column: Column,
    },
    rename_table: struct {
        schema: ?[]u8,
        name: []u8,
        new_name: []u8,
    },
    rename_column: struct {
        schema: ?[]u8,
        name: []u8,
        old_name: []u8,
        new_name: []u8,
    },
    drop_column: struct {
        schema: ?[]u8,
        name: []u8,
        column: []u8,
    },
};

//
// A pragma statement: the pragma name, an optional schema, and either a parenthesised
// argument expression or an assigned value expression, with neither for a plain read.
//
pub const PragmaStmt = struct {
    schema: ?[]u8,
    name: []u8,
    argument: ?*Expr,
    value: ?*Expr,
};

//
// One parsed statement with everything its execution needs. The kinds cover the supported
// SQL; attach, detach and trigger creation parse far enough to give a clear error.
//
pub const StmtKind = union(enum) {
    empty,
    select: *Select,
    insert: InsertStmt,
    update: UpdateStmt,
    delete: DeleteStmt,
    create_table: CreateTableStmt,
    create_index: CreateIndexStmt,
    create_view: CreateViewStmt,
    drop: DropStmt,
    alter: AlterStmt,
    pragma: PragmaStmt,
    begin,
    commit,
    rollback: ?[]u8,
    savepoint: []u8,
    release: []u8,
    vacuum,
    analyze,
    reindex: ?[]u8,
    explain: struct {
        query_plan: bool,
        inner: *ParsedStatement,
    },
    attach,
    detach,
    create_trigger,
    create_virtual_table: []u8,
};

//
// Where one parameter stands in the source SQL of a statement, for expanded SQL rendering:
// its one-based index and the byte span it occupies.
//
pub const ParamOccurrence = struct {
    index: usize,
    start: usize,
    end: usize,
};

//
// A parsed statement with its source text, parameter names by one-based position and the
// source span of every parameter occurrence.
//
pub const ParsedStatement = struct {
    kind: StmtKind,
    source: []u8,
    param_names: []?[]u8,
    param_occurrences: []ParamOccurrence,
};

//
// A scalar function registration the database owns: the name is duplicated so the caller
// keeps no lifetime duty, and the call and context pass through as registered.
//
pub const RegisteredFunction = struct {
    name: []u8,
    arg_count: i32,
    context: ?*anyopaque,
    call: *const fn (context: ?*anyopaque, args: []const Value) anyerror!Value,
};

//
// An aggregate function registration the database owns, with the name duplicated as a scalar
// registration duplicates it.
//
pub const RegisteredAggregate = struct {
    name: []u8,
    arg_count: i32,
    context: ?*anyopaque,
    start: *const fn (context: ?*anyopaque) anyerror!Value,
    step: *const fn (context: ?*anyopaque, accumulator: Value, args: []const Value) anyerror!Value,
    result: *const fn (context: ?*anyopaque, accumulator: Value) anyerror!Value,
};

//
// A snapshot of the whole database content, taken at a transaction or savepoint boundary and
// before a statement that can change many rows, so a rollback restores it exactly. Function
// registrations and change counters stand outside the snapshot.
//
pub const State = struct {
    tables: std.ArrayList(Table),
    indexes: std.ArrayList(Index),
    triggers: std.ArrayList(Trigger),
    user_version: i32,
    application_id: i32,
    schema_cookie: u32,
    page_size: u32,
    journal_mode: []u8,
    foreign_keys: bool,
    dirty: bool,
    last_rowid: i64,
};

//
// One savepoint on the transaction stack: its name, with null for the transaction itself,
// and the snapshot taken when it was set.
//
pub const Savepoint = struct {
    name: ?[]u8,
    state: State,
};

//
// One pragma value the database remembers between statements, for the settings that have no
// dedicated field. The name and value are owned.
//
pub const StoredPragma = struct {
    name: []u8,
    value: Value,
};

//
// One open database: its tables, indexes, triggers, registered functions, transaction
// snapshots and the header values a file image carries. The allocator is stored because the
// interface methods take no allocator argument and every owned value uses the one create
// received.
//
pub const Database = struct {
    allocator: std.mem.Allocator,
    tables: std.ArrayList(Table),
    indexes: std.ArrayList(Index),
    triggers: std.ArrayList(Trigger),
    functions: std.ArrayList(RegisteredFunction),
    aggregates: std.ArrayList(RegisteredAggregate),
    savepoints: std.ArrayList(Savepoint),
    last_error: ?ErrorInfo,
    user_version_value: i32,
    application_id_value: i32,
    schema_cookie: u32,
    change_counter: u32,
    page_size: u32,
    journal_mode: []u8,
    foreign_keys: bool,
    dirty: bool,
    in_transaction: bool,
    implicit_transaction: bool,
    changes_last: i64,
    changes_sql: i64,
    total_changes_count: i64,
    last_rowid: i64,
    random_state: u64,
    next_root_page: u32,
    case_sensitive_like: bool,
    pragma_store: std.ArrayList(StoredPragma),

    //
    // Creates an empty in-memory database on the allocator given, which then owns every
    // allocation the database makes. The caller frees it with destroy.
    //
    pub fn create(allocator: std.mem.Allocator) Error!*Database {
        assert(@sizeOf(Database) > 0);
        assert(@alignOf(Database) >= @alignOf(usize));
        const database = try allocator.create(Database);
        errdefer allocator.destroy(database);
        const journal_mode = try allocator.dupe(u8, "delete");
        database.* = .{
            .allocator = allocator,
            .tables = .empty,
            .indexes = .empty,
            .triggers = .empty,
            .functions = .empty,
            .aggregates = .empty,
            .savepoints = .empty,
            .last_error = null,
            .user_version_value = 0,
            .application_id_value = 0,
            .schema_cookie = 0,
            .change_counter = 0,
            .page_size = 4096,
            .journal_mode = journal_mode,
            .foreign_keys = true,
            .dirty = false,
            .in_transaction = false,
            .implicit_transaction = false,
            .changes_last = 0,
            .changes_sql = 0,
            .total_changes_count = 0,
            .last_rowid = 0,
            .random_state = random_seed(),
            .next_root_page = 2,
            .case_sensitive_like = false,
            .pragma_store = .empty,
        };
        assert(database.page_size == 4096);
        assert(database.tables.items.len == 0);
        return database;
    }

    //
    // Frees the database and everything it owns. Statements prepared from it must already be
    // destroyed.
    //
    pub fn destroy(self: *Database) void {
        assert(self.page_size >= 512);
        assert(self.journal_mode.len > 0);
        database_clear_content(self);
        for (self.functions.items) |function| {
            self.allocator.free(function.name);
        }
        self.functions.deinit(self.allocator);
        for (self.aggregates.items) |aggregate| {
            self.allocator.free(aggregate.name);
        }
        self.aggregates.deinit(self.allocator);
        if (self.last_error) |info| {
            self.allocator.free(info.message);
        }
        for (self.pragma_store.items) |stored| {
            self.allocator.free(stored.name);
            value_deinit(self.allocator, stored.value);
        }
        self.pragma_store.deinit(self.allocator);
        self.allocator.free(self.journal_mode);
        const allocator = self.allocator;
        allocator.destroy(self);
    }

    //
    // Loads a SQLite file image into the database, replacing its content. A bad image gives
    // an error and leaves the previous content in place.
    //
    pub fn deserialize(self: *Database, image: []const u8) Error!void {
        assert(self.page_size >= 512);
        assert(image.len < 1000000000);
        return database_deserialize(self, image);
    }

    //
    // Writes the database as a valid SQLite file image on the allocator given. The caller
    // frees the returned slice with that allocator.
    //
    pub fn serialize(self: *Database, allocator: std.mem.Allocator) Error![]u8 {
        assert(self.page_size >= 512);
        assert(self.journal_mode.len > 0);
        return database_serialize(self, allocator);
    }

    //
    // Runs every statement in the SQL text in order, discarding result rows, and stops at the
    // first error.
    //
    pub fn exec(self: *Database, sql: []const u8) Error!void {
        assert(self.page_size >= 512);
        assert(sql.len < 100000000);
        return database_exec(self, sql);
    }

    //
    // Parses the first statement in the SQL text and returns it ready to bind and step. The
    // rest of the text is ignored. The caller frees the statement with destroy.
    //
    pub fn prepare(self: *Database, sql: []const u8) Error!*Statement {
        assert(self.page_size >= 512);
        assert(sql.len < 100000000);
        return database_prepare(self, sql);
    }

    //
    // Returns whether a transaction stands open, through BEGIN or a savepoint.
    //
    pub fn is_transaction(self: *const Database) bool {
        assert(self.page_size >= 512);
        assert(self.in_transaction or self.savepoints.items.len == 0);
        return self.in_transaction;
    }

    //
    // Returns how many rows the last statement inserted, updated or deleted.
    //
    pub fn changes(self: *const Database) i64 {
        assert(self.changes_last >= 0);
        assert(self.total_changes_count >= 0);
        return self.changes_last;
    }

    //
    // Returns how many rows every statement on this database has inserted, updated or
    // deleted since it was created or loaded.
    //
    pub fn total_changes(self: *const Database) i64 {
        assert(self.total_changes_count >= 0);
        assert(self.changes_last >= 0);
        return self.total_changes_count;
    }

    //
    // Returns the rowid of the last row an insert added to a rowid table, or zero when no
    // insert has run.
    //
    pub fn last_insert_rowid(self: *const Database) i64 {
        assert(self.page_size >= 512);
        assert(self.total_changes_count >= 0);
        return self.last_rowid;
    }

    //
    // Returns whether the content has changed since it was loaded or the dirty flag was last
    // cleared, which tells the caller a fresh file image is worth writing.
    //
    pub fn is_dirty(self: *const Database) bool {
        assert(self.page_size >= 512);
        assert(self.journal_mode.len > 0);
        return self.dirty;
    }

    //
    // Clears the dirty flag after the caller has written a file image out.
    //
    pub fn clear_dirty(self: *Database) void {
        assert(self.page_size >= 512);
        assert(self.journal_mode.len > 0);
        self.dirty = false;
        assert(!self.dirty);
    }

    //
    // Registers a scalar function under its name, replacing an earlier registration of the
    // same name and argument count.
    //
    pub fn register_function(self: *Database, function: UserFunction) Error!void {
        assert(function.name.len > 0);
        assert(function.arg_count >= -1);
        return database_register_function(self, function);
    }

    //
    // Registers an aggregate function under its name, replacing an earlier registration of
    // the same name and argument count.
    //
    pub fn register_aggregate(self: *Database, function: AggregateFunction) Error!void {
        assert(function.name.len > 0);
        assert(function.arg_count >= -1);
        return database_register_aggregate(self, function);
    }

    //
    // Takes the last error the database recorded, if any, and clears it. The caller owns the
    // message slice and frees it with the database allocator.
    //
    pub fn take_error(self: *Database) ?ErrorInfo {
        assert(self.page_size >= 512);
        assert(self.journal_mode.len > 0);
        const info = self.last_error;
        self.last_error = null;
        assert(self.last_error == null);
        return info;
    }

    //
    // Returns the user version stored in the database header.
    //
    pub fn user_version(self: *const Database) i32 {
        assert(self.page_size >= 512);
        assert(self.journal_mode.len > 0);
        return self.user_version_value;
    }

    //
    // Sets the user version stored in the database header and marks the database dirty.
    //
    pub fn set_user_version(self: *Database, version: i32) void {
        assert(self.page_size >= 512);
        assert(self.journal_mode.len > 0);
        self.user_version_value = version;
        mark_dirty(self);
        assert(self.user_version_value == version);
    }

    //
    // Returns the application identifier stored in the database header.
    //
    pub fn application_id(self: *const Database) i32 {
        assert(self.page_size >= 512);
        assert(self.journal_mode.len > 0);
        return self.application_id_value;
    }

    //
    // Sets the application identifier stored in the database header and marks the database
    // dirty.
    //
    pub fn set_application_id(self: *Database, identifier: i32) void {
        assert(self.page_size >= 512);
        assert(self.journal_mode.len > 0);
        self.application_id_value = identifier;
        mark_dirty(self);
        assert(self.application_id_value == identifier);
    }
};

//
// One prepared statement: its parsed form, bound parameter values, result column descriptions
// and the materialised result rows stepping walks through. Execution runs whole on the first
// step, which is what makes writes atomic and result rows stable while stepping.
//
pub const Statement = struct {
    database: *Database,
    parsed: *ParsedStatement,
    bindings: []Value,
    bound: []bool,
    columns_info: []ColumnInfo,
    result_rows: std.ArrayList([]Value),
    result_index: usize,
    executed: bool,
    readonly_flag: bool,

    //
    // Frees the statement, its bindings and its result rows. The database stays open.
    //
    pub fn destroy(self: *Statement) void {
        assert(self.database.page_size >= 512);
        assert(self.bindings.len == self.bound.len);
        statement_clear_results(self);
        self.result_rows.deinit(self.database.allocator);
        for (self.bindings) |binding| {
            value_deinit(self.database.allocator, binding);
        }
        self.database.allocator.free(self.bindings);
        self.database.allocator.free(self.bound);
        for (self.columns_info) |info| {
            free_column_info(self.database.allocator, info);
        }
        self.database.allocator.free(self.columns_info);
        parsed_statement_deinit(self.database.allocator, self.parsed);
        const allocator = self.database.allocator;
        allocator.destroy(self);
    }

    //
    // Returns how many result columns the statement gives.
    //
    pub fn column_count(self: *const Statement) usize {
        assert(self.database.page_size >= 512);
        assert(self.bindings.len == self.bound.len);
        return self.columns_info.len;
    }

    //
    // Returns the result column descriptions, borrowed until the statement is destroyed.
    //
    pub fn columns(self: *const Statement) []const ColumnInfo {
        assert(self.database.page_size >= 512);
        assert(self.bindings.len == self.bound.len);
        return self.columns_info;
    }

    //
    // Returns how many parameters the statement takes.
    //
    pub fn parameter_count(self: *const Statement) usize {
        assert(self.database.page_size >= 512);
        assert(self.bindings.len == self.bound.len);
        return self.bindings.len;
    }

    //
    // Returns the name of the parameter at a one-based index as written in the SQL, with its
    // prefix, or null for an unnamed parameter or an index outside the parameter count.
    //
    pub fn parameter_name(self: *const Statement, index: usize) ?[]const u8 {
        assert(self.database.page_size >= 512);
        assert(self.bindings.len == self.bound.len);
        if (index == 0 or index > self.parsed.param_names.len) {
            return null;
        }
        return self.parsed.param_names[index - 1];
    }

    //
    // Binds a value to the parameter at a one-based index, taking ownership of the value. An
    // index outside the parameter count gives an error and frees the value.
    //
    pub fn bind(self: *Statement, index: usize, value: Value) Error!void {
        assert(self.database.page_size >= 512);
        assert(self.bindings.len == self.bound.len);
        return statement_bind(self, index, value);
    }

    //
    // Advances the statement: the first step executes it, and each step returns whether a
    // result row stands ready for column_value.
    //
    pub fn step(self: *Statement) Error!bool {
        assert(self.database.page_size >= 512);
        assert(self.bindings.len == self.bound.len);
        return statement_step(self);
    }

    //
    // Returns the borrowed value of a result column of the current row by zero-based index,
    // valid until the next step or reset. An index outside the row gives null.
    //
    pub fn column_value(self: *Statement, index: usize) Value {
        assert(self.database.page_size >= 512);
        assert(self.bindings.len == self.bound.len);
        if (!self.executed or self.result_index == 0) {
            return .null;
        }
        const row = self.result_rows.items[self.result_index - 1];
        if (index >= row.len) {
            return .null;
        }
        return row[index];
    }

    //
    // Resets the statement so the next step executes it again, keeping its bindings.
    //
    pub fn reset(self: *Statement) void {
        assert(self.database.page_size >= 512);
        assert(self.bindings.len == self.bound.len);
        statement_clear_results(self);
        self.executed = false;
        self.result_index = 0;
        assert(!self.executed);
    }

    //
    // Clears every binding back to null.
    //
    pub fn clear_bindings(self: *Statement) void {
        assert(self.database.page_size >= 512);
        assert(self.bindings.len == self.bound.len);
        for (self.bindings, 0..) |binding, index| {
            value_deinit(self.database.allocator, binding);
            self.bindings[index] = .null;
            self.bound[index] = false;
        }
        assert(self.bindings.len == self.bound.len);
    }

    //
    // Returns whether the statement only reads, as a select, a pragma read or an explain
    // does.
    //
    pub fn is_readonly(self: *const Statement) bool {
        assert(self.database.page_size >= 512);
        assert(self.bindings.len == self.bound.len);
        return self.readonly_flag;
    }

    //
    // Renders the source SQL with bound values inlined as literals, the way expanded SQL
    // reads. The caller frees the returned slice with the allocator given.
    //
    pub fn expanded_sql(self: *Statement, allocator: std.mem.Allocator) Error![]u8 {
        assert(self.database.page_size >= 512);
        assert(self.bindings.len == self.bound.len);
        return statement_expanded_sql(self, allocator);
    }

    //
    // Returns the source SQL of the statement as prepared, borrowed until destroy.
    //
    pub fn source_sql(self: *const Statement) []const u8 {
        assert(self.database.page_size >= 512);
        assert(self.bindings.len == self.bound.len);
        return self.parsed.source;
    }
};

//
// Records an error on the database with an owned message, freeing any error recorded before
// it, so take_error gives the latest one.
//
pub fn set_error(database: *Database, code: i32, message: []u8) void {
    assert(code != 0);
    assert(message.len > 0);
    if (database.last_error) |info| {
        database.allocator.free(info.message);
    }
    database.last_error = .{
        .code = code,
        .message = message,
    };
    assert(database.last_error != null);
}

//
// Records a formatted error on the database and returns the SqliteError the caller returns
// on, which keeps error sites to one line with the SQLite code and message together.
//
pub fn fail(database: *Database, code: i32, comptime format: []const u8, args: anytype) Error {
    assert(code != 0);
    assert(format.len > 0);
    const message = std.fmt.allocPrint(database.allocator, format, args) catch {
        return error.OutOfMemory;
    };
    set_error(database, code, message);
    return error.SqliteError;
}

//
// Marks the database content changed and advances the file change counter, so the next
// serialized image differs from the one before it.
//
pub fn mark_dirty(database: *Database) void {
    assert(database.page_size >= 512);
    assert(database.journal_mode.len > 0);
    database.dirty = true;
    database.change_counter +%= 1;
    assert(database.dirty);
}

//
// Returns a seed for the random functions from the wall clock, so separate databases give
// separate sequences.
//
pub fn random_seed() u64 {
    const milliseconds = current_epoch_ms();
    assert(milliseconds >= 0);
    assert(@sizeOf(u64) == 8);
    var seed: u64 = @bitCast(milliseconds);
    seed ^= seed << 13;
    seed ^= seed >> 7;
    if (seed == 0) {
        seed = 0x9e3779b97f4a7c15;
    }
    return seed;
}

//
// Returns the next random 64-bit number from the database sequence and advances it, which
// the random and randomblob functions draw on.
//
pub fn next_random(database: *Database) u64 {
    assert(database.random_state != 0);
    assert(database.page_size >= 512);
    var state = database.random_state;
    state ^= state << 13;
    state ^= state >> 7;
    state ^= state << 17;
    database.random_state = state;
    assert(database.random_state != 0);
    return state;
}

//
// Frees a list of owned strings and the list itself.
//
pub fn string_list_deinit(allocator: std.mem.Allocator, list: [][]u8) void {
    assert(@sizeOf([]u8) > 0);
    assert(list.len < 1000000);
    for (list) |item| {
        allocator.free(item);
    }
    allocator.free(list);
}

//
// Returns an owned copy of a list of strings, duplicating every string. The caller frees it
// with string_list_deinit.
//
pub fn string_list_clone(
    allocator: std.mem.Allocator,
    list: []const []const u8,
) Error![][]u8 {
    assert(list.len < 1000000);
    assert(@sizeOf([]u8) > 0);
    const copy = try allocator.alloc([]u8, list.len);
    var filled: usize = 0;
    errdefer {
        for (copy[0..filled]) |item| {
            allocator.free(item);
        }
        allocator.free(copy);
    }
    for (list) |item| {
        copy[filled] = try allocator.dupe(u8, item);
        filled += 1;
    }
    assert(filled == list.len);
    return copy;
}

//
// Returns an owned copy of an optional string, or null when the input is null.
//
pub fn dupe_optional(allocator: std.mem.Allocator, text: ?[]const u8) Error!?[]u8 {
    assert(@sizeOf(?[]u8) > 0);
    assert(text == null or text.?.len < 100000000);
    if (text) |bytes| {
        return try allocator.dupe(u8, bytes);
    }
    return null;
}

//
// Frees an expression tree and everything it owns.
//
pub fn expr_deinit(allocator: std.mem.Allocator, expr: *Expr) void {
    assert(@sizeOf(Expr) > 0);
    assert(@alignOf(Expr) >= 1);
    switch (expr.*) {
        .literal => |value| value_deinit(allocator, value),
        .parameter => {},
        .column => |ref| {
            if (ref.table) |table| {
                allocator.free(table);
            }
            allocator.free(ref.name);
        },
        .star => |table| {
            if (table) |name| {
                allocator.free(name);
            }
        },
        .unary => |node| expr_deinit(allocator, node.operand),
        .binary => |node| {
            expr_deinit(allocator, node.left);
            expr_deinit(allocator, node.right);
        },
        .function => |call| {
            allocator.free(call.name);
            expr_list_deinit(allocator, call.args);
            order_terms_deinit(allocator, call.order_by);
            if (call.filter) |filter| {
                expr_deinit(allocator, filter);
            }
        },
        .case_expr => |case_node| {
            if (case_node.base) |base| {
                expr_deinit(allocator, base);
            }
            for (case_node.arms) |arm| {
                expr_deinit(allocator, arm.when_expr);
                expr_deinit(allocator, arm.then_expr);
            }
            allocator.free(case_node.arms);
            if (case_node.else_expr) |else_expr| {
                expr_deinit(allocator, else_expr);
            }
        },
        .cast => |node| {
            expr_deinit(allocator, node.operand);
            allocator.free(node.type_name);
        },
        .collate => |node| {
            expr_deinit(allocator, node.operand);
            allocator.free(node.collation);
        },
        .between => |node| {
            expr_deinit(allocator, node.value);
            expr_deinit(allocator, node.low);
            expr_deinit(allocator, node.high);
        },
        .like => |node| {
            expr_deinit(allocator, node.value);
            expr_deinit(allocator, node.pattern);
            if (node.escape) |escape| {
                expr_deinit(allocator, escape);
            }
        },
        .in_list => |node| {
            expr_deinit(allocator, node.value);
            expr_list_deinit(allocator, node.items);
        },
        .in_select => |node| {
            expr_deinit(allocator, node.value);
            select_deinit(allocator, node.select);
        },
        .exists => |select| select_deinit(allocator, select),
        .subquery => |select| select_deinit(allocator, select),
    }
    allocator.destroy(expr);
}

//
// Frees a list of expression trees and the list itself.
//
pub fn expr_list_deinit(allocator: std.mem.Allocator, list: []*Expr) void {
    assert(list.len < 1000000);
    assert(@sizeOf(*Expr) > 0);
    for (list) |expr| {
        expr_deinit(allocator, expr);
    }
    allocator.free(list);
}

//
// Returns an owned deep copy of an expression tree. The caller frees it with expr_deinit.
//
pub fn expr_clone(allocator: std.mem.Allocator, expr: *const Expr) Error!*Expr {
    assert(@sizeOf(Expr) > 0);
    assert(@alignOf(Expr) >= 1);
    const copy = try allocator.create(Expr);
    errdefer allocator.destroy(copy);
    switch (expr.*) {
        .literal => |value| copy.* = .{ .literal = try value_clone(allocator, value) },
        .parameter => |index| copy.* = .{ .parameter = index },
        .column => |ref| {
            const table = try dupe_optional(allocator, ref.table);
            errdefer if (table) |name| allocator.free(name);
            copy.* = .{
                .column = .{
                    .table = table,
                    .name = try allocator.dupe(u8, ref.name),
                },
            };
        },
        .star => |table| copy.* = .{ .star = try dupe_optional(allocator, table) },
        .unary => |node| {
            copy.* = .{
                .unary = .{
                    .op = node.op,
                    .operand = try expr_clone(allocator, node.operand),
                },
            };
        },
        .binary => |node| {
            const left = try expr_clone(allocator, node.left);
            errdefer expr_deinit(allocator, left);
            copy.* = .{
                .binary = .{
                    .op = node.op,
                    .left = left,
                    .right = try expr_clone(allocator, node.right),
                },
            };
        },
        .function => |call| {
            const name = try allocator.dupe(u8, call.name);
            errdefer allocator.free(name);
            const args = try expr_list_clone(allocator, call.args);
            errdefer expr_list_deinit(allocator, args);
            const order_by = try order_terms_clone(allocator, call.order_by);
            errdefer order_terms_deinit(allocator, order_by);
            var filter: ?*Expr = null;
            if (call.filter) |filter_expr| {
                filter = try expr_clone(allocator, filter_expr);
            }
            copy.* = .{
                .function = .{
                    .name = name,
                    .args = args,
                    .order_by = order_by,
                    .distinct = call.distinct,
                    .star = call.star,
                    .filter = filter,
                    .over = call.over,
                },
            };
        },
        .case_expr => |case_node| {
            var base: ?*Expr = null;
            if (case_node.base) |base_expr| {
                base = try expr_clone(allocator, base_expr);
            }
            errdefer if (base) |base_expr| expr_deinit(allocator, base_expr);
            const arms = try allocator.alloc(CaseArm, case_node.arms.len);
            var filled: usize = 0;
            errdefer {
                for (arms[0..filled]) |arm| {
                    expr_deinit(allocator, arm.when_expr);
                    expr_deinit(allocator, arm.then_expr);
                }
                allocator.free(arms);
            }
            for (case_node.arms) |arm| {
                const when_expr = try expr_clone(allocator, arm.when_expr);
                errdefer expr_deinit(allocator, when_expr);
                arms[filled] = .{
                    .when_expr = when_expr,
                    .then_expr = try expr_clone(allocator, arm.then_expr),
                };
                filled += 1;
            }
            var else_expr: ?*Expr = null;
            if (case_node.else_expr) |else_node| {
                else_expr = try expr_clone(allocator, else_node);
            }
            copy.* = .{
                .case_expr = .{
                    .base = base,
                    .arms = arms,
                    .else_expr = else_expr,
                },
            };
        },
        .cast => |node| {
            const operand = try expr_clone(allocator, node.operand);
            errdefer expr_deinit(allocator, operand);
            copy.* = .{
                .cast = .{
                    .operand = operand,
                    .type_name = try allocator.dupe(u8, node.type_name),
                },
            };
        },
        .collate => |node| {
            const operand = try expr_clone(allocator, node.operand);
            errdefer expr_deinit(allocator, operand);
            copy.* = .{
                .collate = .{
                    .operand = operand,
                    .collation = try allocator.dupe(u8, node.collation),
                },
            };
        },
        .between => |node| {
            const value = try expr_clone(allocator, node.value);
            errdefer expr_deinit(allocator, value);
            const low = try expr_clone(allocator, node.low);
            errdefer expr_deinit(allocator, low);
            copy.* = .{
                .between = .{
                    .value = value,
                    .low = low,
                    .high = try expr_clone(allocator, node.high),
                    .negated = node.negated,
                },
            };
        },
        .like => |node| {
            const value = try expr_clone(allocator, node.value);
            errdefer expr_deinit(allocator, value);
            const pattern = try expr_clone(allocator, node.pattern);
            errdefer expr_deinit(allocator, pattern);
            var escape: ?*Expr = null;
            if (node.escape) |escape_expr| {
                escape = try expr_clone(allocator, escape_expr);
            }
            copy.* = .{
                .like = .{
                    .value = value,
                    .pattern = pattern,
                    .escape = escape,
                    .negated = node.negated,
                    .glob = node.glob,
                },
            };
        },
        .in_list => |node| {
            const value = try expr_clone(allocator, node.value);
            errdefer expr_deinit(allocator, value);
            copy.* = .{
                .in_list = .{
                    .value = value,
                    .items = try expr_list_clone(allocator, node.items),
                    .negated = node.negated,
                },
            };
        },
        .in_select => |node| {
            const value = try expr_clone(allocator, node.value);
            errdefer expr_deinit(allocator, value);
            copy.* = .{
                .in_select = .{
                    .value = value,
                    .select = try select_clone(allocator, node.select),
                    .negated = node.negated,
                },
            };
        },
        .exists => |select| copy.* = .{ .exists = try select_clone(allocator, select) },
        .subquery => |select| copy.* = .{ .subquery = try select_clone(allocator, select) },
    }
    return copy;
}

//
// Returns an owned deep copy of a list of expression trees.
//
pub fn expr_list_clone(allocator: std.mem.Allocator, list: []const *Expr) Error![]*Expr {
    assert(list.len < 1000000);
    assert(@sizeOf(*Expr) > 0);
    const copy = try allocator.alloc(*Expr, list.len);
    var filled: usize = 0;
    errdefer {
        for (copy[0..filled]) |expr| {
            expr_deinit(allocator, expr);
        }
        allocator.free(copy);
    }
    for (list) |expr| {
        copy[filled] = try expr_clone(allocator, expr);
        filled += 1;
    }
    assert(filled == list.len);
    return copy;
}

//
// Frees result columns and everything they own.
//
pub fn result_columns_deinit(allocator: std.mem.Allocator, columns: []ResultColumn) void {
    assert(columns.len < 1000000);
    assert(@sizeOf(ResultColumn) > 0);
    for (columns) |column| {
        expr_deinit(allocator, column.expr);
        if (column.alias) |alias| {
            allocator.free(alias);
        }
        allocator.free(column.source_text);
    }
    allocator.free(columns);
}

//
// Returns an owned deep copy of result columns.
//
pub fn result_columns_clone(
    allocator: std.mem.Allocator,
    columns: []const ResultColumn,
) Error![]ResultColumn {
    assert(columns.len < 1000000);
    assert(@sizeOf(ResultColumn) > 0);
    const copy = try allocator.alloc(ResultColumn, columns.len);
    var filled: usize = 0;
    errdefer {
        for (copy[0..filled]) |column| {
            expr_deinit(allocator, column.expr);
            if (column.alias) |alias| {
                allocator.free(alias);
            }
            allocator.free(column.source_text);
        }
        allocator.free(copy);
    }
    for (columns) |column| {
        const expr = try expr_clone(allocator, column.expr);
        errdefer expr_deinit(allocator, expr);
        const alias = try dupe_optional(allocator, column.alias);
        errdefer if (alias) |name| allocator.free(name);
        copy[filled] = .{
            .expr = expr,
            .alias = alias,
            .source_text = try allocator.dupe(u8, column.source_text),
        };
        filled += 1;
    }
    return copy;
}

//
// Frees order terms and their expressions.
//
pub fn order_terms_deinit(allocator: std.mem.Allocator, terms: []OrderTerm) void {
    assert(terms.len < 1000000);
    assert(@sizeOf(OrderTerm) > 0);
    for (terms) |term| {
        expr_deinit(allocator, term.expr);
    }
    allocator.free(terms);
}

//
// Returns an owned deep copy of order terms.
//
pub fn order_terms_clone(
    allocator: std.mem.Allocator,
    terms: []const OrderTerm,
) Error![]OrderTerm {
    assert(terms.len < 1000000);
    assert(@sizeOf(OrderTerm) > 0);
    const copy = try allocator.alloc(OrderTerm, terms.len);
    var filled: usize = 0;
    errdefer {
        for (copy[0..filled]) |term| {
            expr_deinit(allocator, term.expr);
        }
        allocator.free(copy);
    }
    for (terms) |term| {
        copy[filled] = .{
            .expr = try expr_clone(allocator, term.expr),
            .descending = term.descending,
            .nulls_first = term.nulls_first,
        };
        filled += 1;
    }
    return copy;
}

//
// Frees a from-clause source tree and everything it owns.
//
pub fn from_deinit(allocator: std.mem.Allocator, node: *FromNode) void {
    assert(@sizeOf(FromNode) > 0);
    assert(@alignOf(FromNode) >= 1);
    switch (node.*) {
        .table => |table| {
            if (table.schema) |schema| {
                allocator.free(schema);
            }
            allocator.free(table.name);
            if (table.alias) |alias| {
                allocator.free(alias);
            }
            if (table.args) |args| {
                expr_list_deinit(allocator, args);
            }
        },
        .subquery => |subquery| {
            select_deinit(allocator, subquery.select);
            if (subquery.alias) |alias| {
                allocator.free(alias);
            }
        },
        .join => |join| {
            from_deinit(allocator, join.left);
            from_deinit(allocator, join.right);
            if (join.on_expr) |on_expr| {
                expr_deinit(allocator, on_expr);
            }
            if (join.using) |using| {
                string_list_deinit(allocator, using);
            }
            allocator.destroy(join);
        },
    }
    allocator.destroy(node);
}

//
// Returns an owned deep copy of a from-clause source tree.
//
pub fn from_clone(allocator: std.mem.Allocator, node: *const FromNode) Error!*FromNode {
    assert(@sizeOf(FromNode) > 0);
    assert(@alignOf(FromNode) >= 1);
    const copy = try allocator.create(FromNode);
    errdefer allocator.destroy(copy);
    switch (node.*) {
        .table => |table| {
            const schema = try dupe_optional(allocator, table.schema);
            errdefer if (schema) |name| allocator.free(name);
            const name = try allocator.dupe(u8, table.name);
            errdefer allocator.free(name);
            const alias = try dupe_optional(allocator, table.alias);
            errdefer if (alias) |text| allocator.free(text);
            var args: ?[]*Expr = null;
            if (table.args) |arg_list| {
                args = try expr_list_clone(allocator, arg_list);
            }
            copy.* = .{
                .table = .{
                    .schema = schema,
                    .name = name,
                    .alias = alias,
                    .args = args,
                },
            };
        },
        .subquery => |subquery| {
            const select = try select_clone(allocator, subquery.select);
            errdefer select_deinit(allocator, select);
            copy.* = .{
                .subquery = .{
                    .select = select,
                    .alias = try dupe_optional(allocator, subquery.alias),
                },
            };
        },
        .join => |join| {
            const join_copy = try allocator.create(JoinNode);
            errdefer allocator.destroy(join_copy);
            const left = try from_clone(allocator, join.left);
            errdefer from_deinit(allocator, left);
            const right = try from_clone(allocator, join.right);
            errdefer from_deinit(allocator, right);
            var on_expr: ?*Expr = null;
            if (join.on_expr) |expr| {
                on_expr = try expr_clone(allocator, expr);
            }
            errdefer if (on_expr) |expr| expr_deinit(allocator, expr);
            var using: ?[][]u8 = null;
            if (join.using) |using_list| {
                using = try string_list_clone(allocator, using_list);
            }
            join_copy.* = .{
                .left = left,
                .right = right,
                .kind = join.kind,
                .on_expr = on_expr,
                .using = using,
                .natural = join.natural,
            };
            copy.* = .{ .join = join_copy };
        },
    }
    return copy;
}

//
// Frees rows of value expressions, as a VALUES clause holds, and the outer list.
//
pub fn expr_rows_deinit(allocator: std.mem.Allocator, rows: [][]*Expr) void {
    assert(rows.len < 1000000);
    assert(@sizeOf([]*Expr) > 0);
    for (rows) |row| {
        expr_list_deinit(allocator, row);
    }
    allocator.free(rows);
}

//
// Returns an owned deep copy of rows of value expressions.
//
pub fn expr_rows_clone(allocator: std.mem.Allocator, rows: []const []*Expr) Error![][]*Expr {
    assert(rows.len < 1000000);
    assert(@sizeOf([]*Expr) > 0);
    const copy = try allocator.alloc([]*Expr, rows.len);
    var filled: usize = 0;
    errdefer {
        for (copy[0..filled]) |row| {
            expr_list_deinit(allocator, row);
        }
        allocator.free(copy);
    }
    for (rows) |row| {
        copy[filled] = try expr_list_clone(allocator, row);
        filled += 1;
    }
    return copy;
}

//
// Frees one select core and everything it owns.
//
pub fn select_core_deinit(allocator: std.mem.Allocator, core: *SelectCore) void {
    assert(@sizeOf(SelectCore) > 0);
    assert(core.items.len < 1000000);
    result_columns_deinit(allocator, core.items);
    if (core.from) |from| {
        from_deinit(allocator, from);
    }
    if (core.where_expr) |where_expr| {
        expr_deinit(allocator, where_expr);
    }
    expr_list_deinit(allocator, core.group_by);
    if (core.having) |having| {
        expr_deinit(allocator, having);
    }
    if (core.values_rows) |rows| {
        expr_rows_deinit(allocator, rows);
    }
}

//
// Returns an owned deep copy of one select core by value.
//
pub fn select_core_clone(
    allocator: std.mem.Allocator,
    core: *const SelectCore,
) Error!SelectCore {
    assert(@sizeOf(SelectCore) > 0);
    assert(core.items.len < 1000000);
    const items = try result_columns_clone(allocator, core.items);
    errdefer result_columns_deinit(allocator, items);
    var from: ?*FromNode = null;
    if (core.from) |from_node| {
        from = try from_clone(allocator, from_node);
    }
    errdefer if (from) |from_node| from_deinit(allocator, from_node);
    var where_expr: ?*Expr = null;
    if (core.where_expr) |expr| {
        where_expr = try expr_clone(allocator, expr);
    }
    errdefer if (where_expr) |expr| expr_deinit(allocator, expr);
    const group_by = try expr_list_clone(allocator, core.group_by);
    errdefer expr_list_deinit(allocator, group_by);
    var having: ?*Expr = null;
    if (core.having) |expr| {
        having = try expr_clone(allocator, expr);
    }
    errdefer if (having) |expr| expr_deinit(allocator, expr);
    var values_rows: ?[][]*Expr = null;
    if (core.values_rows) |rows| {
        values_rows = try expr_rows_clone(allocator, rows);
    }
    return .{
        .distinct = core.distinct,
        .items = items,
        .from = from,
        .where_expr = where_expr,
        .group_by = group_by,
        .having = having,
        .values_rows = values_rows,
    };
}

//
// Frees a select statement and everything it owns.
//
pub fn select_deinit(allocator: std.mem.Allocator, select: *Select) void {
    assert(@sizeOf(Select) > 0);
    assert(select.cores.len >= 1);
    ctes_deinit(allocator, select.ctes);
    for (select.cores) |*core| {
        select_core_deinit(allocator, core);
    }
    allocator.free(select.cores);
    allocator.free(select.compound_ops);
    order_terms_deinit(allocator, select.order_by);
    if (select.limit) |limit| {
        expr_deinit(allocator, limit);
    }
    if (select.offset) |offset| {
        expr_deinit(allocator, offset);
    }
    allocator.destroy(select);
}

//
// Returns an owned deep copy of a select statement.
//
pub fn select_clone(allocator: std.mem.Allocator, select: *const Select) Error!*Select {
    assert(@sizeOf(Select) > 0);
    assert(select.cores.len >= 1);
    const copy = try allocator.create(Select);
    errdefer allocator.destroy(copy);
    const ctes = try allocator.alloc(Cte, select.ctes.len);
    var ctes_filled: usize = 0;
    errdefer {
        for (ctes[0..ctes_filled]) |cte| {
            allocator.free(cte.name);
            if (cte.columns) |columns| {
                string_list_deinit(allocator, columns);
            }
            select_deinit(allocator, cte.select);
        }
        allocator.free(ctes);
    }
    for (select.ctes) |cte| {
        const name = try allocator.dupe(u8, cte.name);
        errdefer allocator.free(name);
        var columns: ?[][]u8 = null;
        if (cte.columns) |column_list| {
            columns = try string_list_clone(allocator, column_list);
        }
        errdefer if (columns) |column_list| string_list_deinit(allocator, column_list);
        ctes[ctes_filled] = .{
            .name = name,
            .columns = columns,
            .select = try select_clone(allocator, cte.select),
        };
        ctes_filled += 1;
    }
    const cores = try allocator.alloc(SelectCore, select.cores.len);
    var cores_filled: usize = 0;
    errdefer {
        for (cores[0..cores_filled]) |*core| {
            select_core_deinit(allocator, core);
        }
        allocator.free(cores);
    }
    for (select.cores) |*core| {
        cores[cores_filled] = try select_core_clone(allocator, core);
        cores_filled += 1;
    }
    const compound_ops = try allocator.dupe(CompoundOp, select.compound_ops);
    errdefer allocator.free(compound_ops);
    const order_by = try order_terms_clone(allocator, select.order_by);
    errdefer order_terms_deinit(allocator, order_by);
    var limit: ?*Expr = null;
    if (select.limit) |expr| {
        limit = try expr_clone(allocator, expr);
    }
    errdefer if (limit) |expr| expr_deinit(allocator, expr);
    var offset: ?*Expr = null;
    if (select.offset) |expr| {
        offset = try expr_clone(allocator, expr);
    }
    copy.* = .{
        .ctes = ctes,
        .recursive = select.recursive,
        .cores = cores,
        .compound_ops = compound_ops,
        .order_by = order_by,
        .limit = limit,
        .offset = offset,
    };
    return copy;
}

//
// Frees one column definition and everything it owns.
//
pub fn column_deinit(allocator: std.mem.Allocator, column: *Column) void {
    assert(column.name.len > 0);
    assert(column.collation.len > 0);
    allocator.free(column.name);
    if (column.type_name) |type_name| {
        allocator.free(type_name);
    }
    if (column.default_expr) |expr| {
        expr_deinit(allocator, expr);
    }
    if (column.default_text) |text| {
        allocator.free(text);
    }
    allocator.free(column.collation);
    if (column.generated_expr) |expr| {
        expr_deinit(allocator, expr);
    }
}

//
// Returns an owned deep copy of one column definition by value.
//
pub fn column_clone(allocator: std.mem.Allocator, column: *const Column) Error!Column {
    assert(column.name.len > 0);
    assert(column.collation.len > 0);
    const name = try allocator.dupe(u8, column.name);
    errdefer allocator.free(name);
    const type_name = try dupe_optional(allocator, column.type_name);
    errdefer if (type_name) |text| allocator.free(text);
    var default_expr: ?*Expr = null;
    if (column.default_expr) |expr| {
        default_expr = try expr_clone(allocator, expr);
    }
    errdefer if (default_expr) |expr| expr_deinit(allocator, expr);
    const default_text = try dupe_optional(allocator, column.default_text);
    errdefer if (default_text) |text| allocator.free(text);
    const collation = try allocator.dupe(u8, column.collation);
    errdefer allocator.free(collation);
    var generated_expr: ?*Expr = null;
    if (column.generated_expr) |expr| {
        generated_expr = try expr_clone(allocator, expr);
    }
    return .{
        .name = name,
        .type_name = type_name,
        .affinity = column.affinity,
        .not_null = column.not_null,
        .unique = column.unique,
        .primary_key = column.primary_key,
        .autoincrement = column.autoincrement,
        .default_expr = default_expr,
        .default_text = default_text,
        .default_parenthesized = column.default_parenthesized,
        .collation = collation,
        .generated_expr = generated_expr,
        .generated_stored = column.generated_stored,
        .hidden = column.hidden,
    };
}

//
// Frees a row and its owned values.
//
pub fn row_deinit(allocator: std.mem.Allocator, row: *Row) void {
    assert(row.values.len < 1000000);
    assert(@sizeOf(Row) > 0);
    for (row.values) |value| {
        value_deinit(allocator, value);
    }
    allocator.free(row.values);
}

//
// Returns an owned copy of a list of values, duplicating text and blob slices. The caller
// frees it with values_deinit.
//
pub fn values_clone(allocator: std.mem.Allocator, values: []const Value) Error![]Value {
    assert(values.len < 1000000);
    assert(@sizeOf(Value) > 0);
    const copy = try allocator.alloc(Value, values.len);
    var filled: usize = 0;
    errdefer {
        for (copy[0..filled]) |value| {
            value_deinit(allocator, value);
        }
        allocator.free(copy);
    }
    for (values) |value| {
        copy[filled] = try value_clone(allocator, value);
        filled += 1;
    }
    assert(filled == values.len);
    return copy;
}

//
// Frees a list of owned values and the list itself.
//
pub fn values_deinit(allocator: std.mem.Allocator, values: []Value) void {
    assert(values.len < 1000000);
    assert(@sizeOf(Value) > 0);
    for (values) |value| {
        value_deinit(allocator, value);
    }
    allocator.free(values);
}

//
// Frees a table or view definition, its rows and everything else it owns.
//
pub fn table_deinit(allocator: std.mem.Allocator, table: *Table) void {
    assert(table.name.len > 0);
    assert(table.schema_name.len > 0);
    allocator.free(table.name);
    allocator.free(table.schema_name);
    if (table.sql) |sql| {
        allocator.free(sql);
    }
    for (table.columns) |*column| {
        column_deinit(allocator, column);
    }
    allocator.free(table.columns);
    for (table.checks) |check| {
        if (check.name) |name| {
            allocator.free(name);
        }
        expr_deinit(allocator, check.expr);
        allocator.free(check.text);
    }
    allocator.free(table.checks);
    for (table.foreign_keys) |foreign_key| {
        string_list_deinit(allocator, foreign_key.columns);
        allocator.free(foreign_key.ref_table);
        string_list_deinit(allocator, foreign_key.ref_columns);
    }
    allocator.free(table.foreign_keys);
    for (table.rows.items) |*row| {
        row_deinit(allocator, row);
    }
    table.rows.deinit(allocator);
    if (table.view_select) |view_select| {
        allocator.free(view_select);
    }
}

//
// Returns an owned deep copy of a table or view, rows included, by value.
//
pub fn table_clone(allocator: std.mem.Allocator, table: *const Table) Error!Table {
    assert(table.name.len > 0);
    assert(table.schema_name.len > 0);
    const name = try allocator.dupe(u8, table.name);
    errdefer allocator.free(name);
    const schema_name = try allocator.dupe(u8, table.schema_name);
    errdefer allocator.free(schema_name);
    const sql = try dupe_optional(allocator, table.sql);
    errdefer if (sql) |text| allocator.free(text);
    const columns = try allocator.alloc(Column, table.columns.len);
    var columns_filled: usize = 0;
    errdefer {
        for (columns[0..columns_filled]) |*column| {
            column_deinit(allocator, column);
        }
        allocator.free(columns);
    }
    for (table.columns) |*column| {
        columns[columns_filled] = try column_clone(allocator, column);
        columns_filled += 1;
    }
    const checks = try allocator.alloc(Check, table.checks.len);
    var checks_filled: usize = 0;
    errdefer {
        for (checks[0..checks_filled]) |check| {
            if (check.name) |check_name| {
                allocator.free(check_name);
            }
            expr_deinit(allocator, check.expr);
            allocator.free(check.text);
        }
        allocator.free(checks);
    }
    for (table.checks) |check| {
        const check_name = try dupe_optional(allocator, check.name);
        errdefer if (check_name) |text| allocator.free(text);
        const expr = try expr_clone(allocator, check.expr);
        errdefer expr_deinit(allocator, expr);
        checks[checks_filled] = .{
            .name = check_name,
            .expr = expr,
            .text = try allocator.dupe(u8, check.text),
        };
        checks_filled += 1;
    }
    const foreign_keys = try allocator.alloc(ForeignKey, table.foreign_keys.len);
    var keys_filled: usize = 0;
    errdefer {
        for (foreign_keys[0..keys_filled]) |foreign_key| {
            string_list_deinit(allocator, foreign_key.columns);
            allocator.free(foreign_key.ref_table);
            string_list_deinit(allocator, foreign_key.ref_columns);
        }
        allocator.free(foreign_keys);
    }
    for (table.foreign_keys) |foreign_key| {
        const key_columns = try string_list_clone(allocator, foreign_key.columns);
        errdefer string_list_deinit(allocator, key_columns);
        const ref_table = try allocator.dupe(u8, foreign_key.ref_table);
        errdefer allocator.free(ref_table);
        foreign_keys[keys_filled] = .{
            .columns = key_columns,
            .ref_table = ref_table,
            .ref_columns = try string_list_clone(allocator, foreign_key.ref_columns),
            .on_delete = foreign_key.on_delete,
            .on_update = foreign_key.on_update,
        };
        keys_filled += 1;
    }
    var rows: std.ArrayList(Row) = .empty;
    errdefer {
        for (rows.items) |*row| {
            row_deinit(allocator, row);
        }
        rows.deinit(allocator);
    }
    try rows.ensureTotalCapacity(allocator, table.rows.items.len);
    for (table.rows.items) |row| {
        const values = try values_clone(allocator, row.values);
        rows.appendAssumeCapacity(.{
            .rowid = row.rowid,
            .values = values,
        });
    }
    const view_select = try dupe_optional(allocator, table.view_select);
    return .{
        .name = name,
        .schema_name = schema_name,
        .sql = sql,
        .columns = columns,
        .checks = checks,
        .foreign_keys = foreign_keys,
        .rows = rows,
        .without_rowid = table.without_rowid,
        .strict = table.strict,
        .is_view = table.is_view,
        .view_select = view_select,
        .root_page = table.root_page,
        .max_rowid = table.max_rowid,
    };
}

//
// Frees an index definition and everything it owns.
//
pub fn index_deinit(allocator: std.mem.Allocator, index: *Index) void {
    assert(index.name.len > 0);
    assert(index.table_name.len > 0);
    allocator.free(index.name);
    allocator.free(index.table_name);
    if (index.sql) |sql| {
        allocator.free(sql);
    }
    for (index.columns) |column| {
        if (column.name) |name| {
            allocator.free(name);
        }
        if (column.expr) |expr| {
            expr_deinit(allocator, expr);
        }
        allocator.free(column.collation);
    }
    allocator.free(index.columns);
    if (index.where_expr) |where_expr| {
        expr_deinit(allocator, where_expr);
    }
}

//
// Returns an owned deep copy of an index definition by value.
//
pub fn index_clone(allocator: std.mem.Allocator, index: *const Index) Error!Index {
    assert(index.name.len > 0);
    assert(index.table_name.len > 0);
    const name = try allocator.dupe(u8, index.name);
    errdefer allocator.free(name);
    const table_name = try allocator.dupe(u8, index.table_name);
    errdefer allocator.free(table_name);
    const sql = try dupe_optional(allocator, index.sql);
    errdefer if (sql) |text| allocator.free(text);
    const columns = try allocator.alloc(IndexColumn, index.columns.len);
    var filled: usize = 0;
    errdefer {
        for (columns[0..filled]) |column| {
            if (column.name) |column_name| {
                allocator.free(column_name);
            }
            if (column.expr) |expr| {
                expr_deinit(allocator, expr);
            }
            allocator.free(column.collation);
        }
        allocator.free(columns);
    }
    for (index.columns) |column| {
        const column_name = try dupe_optional(allocator, column.name);
        errdefer if (column_name) |text| allocator.free(text);
        var expr: ?*Expr = null;
        if (column.expr) |column_expr| {
            expr = try expr_clone(allocator, column_expr);
        }
        errdefer if (expr) |column_expr| expr_deinit(allocator, column_expr);
        columns[filled] = .{
            .name = column_name,
            .expr = expr,
            .descending = column.descending,
            .collation = try allocator.dupe(u8, column.collation),
        };
        filled += 1;
    }
    var where_expr: ?*Expr = null;
    if (index.where_expr) |expr| {
        where_expr = try expr_clone(allocator, expr);
    }
    return .{
        .name = name,
        .table_name = table_name,
        .sql = sql,
        .unique = index.unique,
        .columns = columns,
        .where_expr = where_expr,
        .root_page = index.root_page,
    };
}

//
// Frees a stored trigger record.
//
pub fn trigger_deinit(allocator: std.mem.Allocator, trigger: *Trigger) void {
    assert(trigger.name.len > 0);
    assert(trigger.table_name.len > 0);
    allocator.free(trigger.name);
    allocator.free(trigger.table_name);
    if (trigger.sql) |sql| {
        allocator.free(sql);
    }
}

//
// Returns an owned deep copy of a stored trigger record by value.
//
pub fn trigger_clone(allocator: std.mem.Allocator, trigger: *const Trigger) Error!Trigger {
    assert(trigger.name.len > 0);
    assert(trigger.table_name.len > 0);
    const name = try allocator.dupe(u8, trigger.name);
    errdefer allocator.free(name);
    const table_name = try allocator.dupe(u8, trigger.table_name);
    errdefer allocator.free(table_name);
    return .{
        .name = name,
        .table_name = table_name,
        .sql = try dupe_optional(allocator, trigger.sql),
    };
}

//
// Frees the tables, indexes and triggers of the database and empties the lists, keeping
// registrations, savepoints and header values.
//
pub fn database_clear_schema(database: *Database) void {
    assert(database.page_size >= 512);
    assert(database.journal_mode.len > 0);
    for (database.tables.items) |*table| {
        table_deinit(database.allocator, table);
    }
    database.tables.deinit(database.allocator);
    database.tables = .empty;
    for (database.indexes.items) |*index| {
        index_deinit(database.allocator, index);
    }
    database.indexes.deinit(database.allocator);
    database.indexes = .empty;
    for (database.triggers.items) |*trigger| {
        trigger_deinit(database.allocator, trigger);
    }
    database.triggers.deinit(database.allocator);
    database.triggers = .empty;
    assert(database.tables.items.len == 0);
}

//
// Frees a snapshot and everything it owns.
//
pub fn state_deinit(allocator: std.mem.Allocator, state: *State) void {
    assert(state.page_size >= 512);
    assert(state.journal_mode.len > 0);
    for (state.tables.items) |*table| {
        table_deinit(allocator, table);
    }
    state.tables.deinit(allocator);
    for (state.indexes.items) |*index| {
        index_deinit(allocator, index);
    }
    state.indexes.deinit(allocator);
    for (state.triggers.items) |*trigger| {
        trigger_deinit(allocator, trigger);
    }
    state.triggers.deinit(allocator);
    allocator.free(state.journal_mode);
}

//
// Frees the whole content of the database, savepoint snapshots included, which destroy and
// deserialize use before the database goes away or takes new content.
//
pub fn database_clear_content(database: *Database) void {
    assert(database.page_size >= 512);
    assert(database.journal_mode.len > 0);
    database_clear_schema(database);
    for (database.savepoints.items) |*savepoint| {
        if (savepoint.name) |name| {
            database.allocator.free(name);
        }
        state_deinit(database.allocator, &savepoint.state);
    }
    database.savepoints.deinit(database.allocator);
    database.savepoints = .empty;
    database.in_transaction = false;
    database.implicit_transaction = false;
    assert(database.savepoints.items.len == 0);
}

//
// Returns a deep snapshot of the current database content. The caller frees it with
// state_deinit or hands it to state_restore.
//
pub fn state_clone(database: *Database) Error!State {
    assert(database.page_size >= 512);
    assert(database.journal_mode.len > 0);
    const allocator = database.allocator;
    var tables: std.ArrayList(Table) = .empty;
    errdefer {
        for (tables.items) |*table| {
            table_deinit(allocator, table);
        }
        tables.deinit(allocator);
    }
    try tables.ensureTotalCapacity(allocator, database.tables.items.len);
    for (database.tables.items) |*table| {
        tables.appendAssumeCapacity(try table_clone(allocator, table));
    }
    var indexes: std.ArrayList(Index) = .empty;
    errdefer {
        for (indexes.items) |*index| {
            index_deinit(allocator, index);
        }
        indexes.deinit(allocator);
    }
    try indexes.ensureTotalCapacity(allocator, database.indexes.items.len);
    for (database.indexes.items) |*index| {
        indexes.appendAssumeCapacity(try index_clone(allocator, index));
    }
    var triggers: std.ArrayList(Trigger) = .empty;
    errdefer {
        for (triggers.items) |*trigger| {
            trigger_deinit(allocator, trigger);
        }
        triggers.deinit(allocator);
    }
    try triggers.ensureTotalCapacity(allocator, database.triggers.items.len);
    for (database.triggers.items) |*trigger| {
        triggers.appendAssumeCapacity(try trigger_clone(allocator, trigger));
    }
    const journal_mode = try allocator.dupe(u8, database.journal_mode);
    return .{
        .tables = tables,
        .indexes = indexes,
        .triggers = triggers,
        .user_version = database.user_version_value,
        .application_id = database.application_id_value,
        .schema_cookie = database.schema_cookie,
        .page_size = database.page_size,
        .journal_mode = journal_mode,
        .foreign_keys = database.foreign_keys,
        .dirty = database.dirty,
        .last_rowid = database.last_rowid,
    };
}

//
// Restores a snapshot into the database, taking ownership of it and freeing the content it
// replaces. Savepoints and registrations stand outside the snapshot and stay.
//
pub fn state_restore(database: *Database, state: State) void {
    assert(state.page_size >= 512);
    assert(state.journal_mode.len > 0);
    database_clear_schema(database);
    database.allocator.free(database.journal_mode);
    database.tables = state.tables;
    database.indexes = state.indexes;
    database.triggers = state.triggers;
    database.user_version_value = state.user_version;
    database.application_id_value = state.application_id;
    database.schema_cookie = state.schema_cookie;
    database.page_size = state.page_size;
    database.journal_mode = state.journal_mode;
    database.foreign_keys = state.foreign_keys;
    database.dirty = state.dirty;
    database.last_rowid = state.last_rowid;
    assert(database.journal_mode.len > 0);
}

//
// Registers a scalar function, replacing a registration of the same name and argument count
// so the latest registration wins as it does in SQLite.
//
pub fn database_register_function(database: *Database, function: UserFunction) Error!void {
    assert(function.name.len > 0);
    assert(function.arg_count >= -1);
    for (database.functions.items) |*registered| {
        if (registered.arg_count == function.arg_count and
            std.ascii.eqlIgnoreCase(registered.name, function.name))
        {
            registered.context = function.context;
            registered.call = function.call;
            return;
        }
    }
    const name = try database.allocator.dupe(u8, function.name);
    errdefer database.allocator.free(name);
    try database.functions.append(database.allocator, .{
        .name = name,
        .arg_count = function.arg_count,
        .context = function.context,
        .call = function.call,
    });
    assert(database.functions.items.len > 0);
}

//
// Registers an aggregate function, replacing a registration of the same name and argument
// count.
//
pub fn database_register_aggregate(database: *Database, function: AggregateFunction) Error!void {
    assert(function.name.len > 0);
    assert(function.arg_count >= -1);
    for (database.aggregates.items) |*registered| {
        if (registered.arg_count == function.arg_count and
            std.ascii.eqlIgnoreCase(registered.name, function.name))
        {
            registered.context = function.context;
            registered.start = function.start;
            registered.step = function.step;
            registered.result = function.result;
            return;
        }
    }
    const name = try database.allocator.dupe(u8, function.name);
    errdefer database.allocator.free(name);
    try database.aggregates.append(database.allocator, .{
        .name = name,
        .arg_count = function.arg_count,
        .context = function.context,
        .start = function.start,
        .step = function.step,
        .result = function.result,
    });
    assert(database.aggregates.items.len > 0);
}

//
// Frees the owned strings of one result column description.
//
pub fn free_column_info(allocator: std.mem.Allocator, info: ColumnInfo) void {
    assert(info.name.len > 0);
    assert(@sizeOf(ColumnInfo) > 0);
    allocator.free(@constCast(info.name));
    if (info.column) |column| {
        allocator.free(@constCast(column));
    }
    if (info.table) |table| {
        allocator.free(@constCast(table));
    }
    if (info.database) |database_name| {
        allocator.free(@constCast(database_name));
    }
    if (info.type) |type_name| {
        allocator.free(@constCast(type_name));
    }
}

//
// Frees the result rows a statement materialised and empties the list.
//
pub fn statement_clear_results(statement: *Statement) void {
    assert(statement.database.page_size >= 512);
    assert(statement.bindings.len == statement.bound.len);
    for (statement.result_rows.items) |row| {
        values_deinit(statement.database.allocator, row);
    }
    statement.result_rows.clearRetainingCapacity();
    assert(statement.result_rows.items.len == 0);
}

//
// Binds a value to a parameter, taking ownership in every case: an index outside the
// parameter count frees the value and gives a range error.
//
pub fn statement_bind(statement: *Statement, index: usize, value: Value) Error!void {
    assert(statement.database.page_size >= 512);
    assert(statement.bindings.len == statement.bound.len);
    if (index == 0 or index > statement.bindings.len) {
        value_deinit(statement.database.allocator, value);
        return fail(statement.database, 25, "column index out of range", .{});
    }
    var stored = value;
    if (stored == .real and std.math.isNan(stored.real)) {
        stored = .null;
    }
    value_deinit(statement.database.allocator, statement.bindings[index - 1]);
    statement.bindings[index - 1] = stored;
    statement.bound[index - 1] = true;
    assert(statement.bound[index - 1]);
}

//
// Advances a statement one row, executing it whole on the first step after preparation or
// reset.
//
pub fn statement_step(statement: *Statement) Error!bool {
    assert(statement.database.page_size >= 512);
    assert(statement.bindings.len == statement.bound.len);
    if (!statement.executed) {
        try statement_execute(statement);
        statement.executed = true;
        statement.result_index = 0;
    }
    if (statement.result_index < statement.result_rows.items.len) {
        statement.result_index += 1;
        return true;
    }
    return false;
}

//
// Renders a value as the SQL literal expanded SQL inlines: quoted text with doubled quotes,
// a blob as a hex literal, numbers as SQLite renders them and null as NULL. The caller frees
// the returned slice.
//
pub fn value_literal_text(allocator: std.mem.Allocator, value: Value) Error![]u8 {
    assert(@intFromEnum(std.meta.activeTag(value)) <= 4);
    assert(value != .real or !std.math.isNan(value.real));
    switch (value) {
        .null => return allocator.dupe(u8, "NULL"),
        .integer => |number| return std.fmt.allocPrint(allocator, "{d}", .{number}),
        .real => |number| {
            if (std.math.isInf(number)) {
                if (number > 0) {
                    return allocator.dupe(u8, "9.0e+999");
                }
                return allocator.dupe(u8, "-9.0e+999");
            }
            return real_to_text(allocator, number);
        },
        .text => |bytes| {
            var out: std.ArrayList(u8) = .empty;
            errdefer out.deinit(allocator);
            try out.append(allocator, '\'');
            for (bytes) |byte| {
                if (byte == '\'') {
                    try out.append(allocator, '\'');
                }
                try out.append(allocator, byte);
            }
            try out.append(allocator, '\'');
            return out.toOwnedSlice(allocator);
        },
        .blob => |bytes| {
            const hex = try hex_encode(allocator, bytes);
            defer allocator.free(hex);
            return std.fmt.allocPrint(allocator, "X'{s}'", .{hex});
        },
    }
}

//
// Encodes bytes as lowercase hexadecimal text. The caller frees the returned slice.
//
pub fn hex_encode(allocator: std.mem.Allocator, bytes: []const u8) Error![]u8 {
    assert(bytes.len < 100000000);
    assert(@sizeOf(u8) == 1);
    const digits = "0123456789abcdef";
    const out = try allocator.alloc(u8, bytes.len * 2);
    for (bytes, 0..) |byte, index| {
        out[index * 2] = digits[byte >> 4];
        out[index * 2 + 1] = digits[byte & 0x0f];
    }
    assert(out.len == bytes.len * 2);
    return out;
}

//
// Renders the source SQL of a statement with each parameter occurrence replaced by its bound
// literal, or NULL when unbound. The caller frees the returned slice.
//
pub fn statement_expanded_sql(statement: *Statement, allocator: std.mem.Allocator) Error![]u8 {
    assert(statement.database.page_size >= 512);
    assert(statement.bindings.len == statement.bound.len);
    const source = statement.parsed.source;
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    var cursor: usize = 0;
    for (statement.parsed.param_occurrences) |occurrence| {
        assert(occurrence.start >= cursor);
        assert(occurrence.end <= source.len);
        try out.appendSlice(allocator, source[cursor..occurrence.start]);
        var value: Value = .null;
        if (occurrence.index >= 1 and occurrence.index <= statement.bindings.len) {
            value = statement.bindings[occurrence.index - 1];
        }
        const literal = try value_literal_text(allocator, value);
        defer allocator.free(literal);
        try out.appendSlice(allocator, literal);
        cursor = occurrence.end;
    }
    try out.appendSlice(allocator, source[cursor..]);
    return out.toOwnedSlice(allocator);
}

//
// Frees SET assignments and everything they own.
//
pub fn set_clauses_deinit(allocator: std.mem.Allocator, sets: []SetClause) void {
    assert(sets.len < 1000000);
    assert(@sizeOf(SetClause) > 0);
    for (sets) |set_clause| {
        allocator.free(set_clause.column);
        expr_deinit(allocator, set_clause.expr);
    }
    allocator.free(sets);
}

//
// Frees an upsert clause and everything it owns.
//
pub fn upsert_deinit(allocator: std.mem.Allocator, upsert: *Upsert) void {
    assert(@sizeOf(Upsert) > 0);
    assert(@alignOf(Upsert) >= 1);
    if (upsert.target) |target| {
        string_list_deinit(allocator, target);
    }
    if (upsert.target_where) |where_expr| {
        expr_deinit(allocator, where_expr);
    }
    set_clauses_deinit(allocator, upsert.sets);
    if (upsert.where_expr) |where_expr| {
        expr_deinit(allocator, where_expr);
    }
}

//
// Frees one parsed statement kind and everything it owns.
//
pub fn stmt_kind_deinit(allocator: std.mem.Allocator, kind: *StmtKind) void {
    assert(@sizeOf(StmtKind) > 0);
    assert(@alignOf(StmtKind) >= 1);
    switch (kind.*) {
        .empty, .begin, .commit, .vacuum, .analyze, .attach, .detach => {},
        .reindex => |name| {
            if (name) |owned| {
                allocator.free(owned);
            }
        },
        .create_trigger => {},
        .select => |select| select_deinit(allocator, select),
        .insert => |*insert| {
            ctes_deinit(allocator, insert.ctes);
            if (insert.schema) |schema| {
                allocator.free(schema);
            }
            allocator.free(insert.name);
            if (insert.alias) |alias| {
                allocator.free(alias);
            }
            if (insert.columns) |columns| {
                string_list_deinit(allocator, columns);
            }
            switch (insert.source) {
                .values => |rows| expr_rows_deinit(allocator, rows),
                .select => |select| select_deinit(allocator, select),
                .default_values => {},
            }
            if (insert.upsert) |*upsert| {
                upsert_deinit(allocator, upsert);
            }
            if (insert.returning) |returning| {
                result_columns_deinit(allocator, returning);
            }
        },
        .update => |*update| {
            ctes_deinit(allocator, update.ctes);
            if (update.schema) |schema| {
                allocator.free(schema);
            }
            allocator.free(update.name);
            if (update.alias) |alias| {
                allocator.free(alias);
            }
            set_clauses_deinit(allocator, update.sets);
            if (update.from) |from| {
                from_deinit(allocator, from);
            }
            if (update.where_expr) |where_expr| {
                expr_deinit(allocator, where_expr);
            }
            if (update.returning) |returning| {
                result_columns_deinit(allocator, returning);
            }
            order_terms_deinit(allocator, update.order_by);
            if (update.limit) |limit| {
                expr_deinit(allocator, limit);
            }
            if (update.offset) |offset| {
                expr_deinit(allocator, offset);
            }
        },
        .delete => |*delete| {
            ctes_deinit(allocator, delete.ctes);
            if (delete.schema) |schema| {
                allocator.free(schema);
            }
            allocator.free(delete.name);
            if (delete.alias) |alias| {
                allocator.free(alias);
            }
            if (delete.where_expr) |where_expr| {
                expr_deinit(allocator, where_expr);
            }
            if (delete.returning) |returning| {
                result_columns_deinit(allocator, returning);
            }
            order_terms_deinit(allocator, delete.order_by);
            if (delete.limit) |limit| {
                expr_deinit(allocator, limit);
            }
            if (delete.offset) |offset| {
                expr_deinit(allocator, offset);
            }
        },
        .create_table => |*create| {
            table_deinit(allocator, &create.table);
            if (create.as_select) |select| {
                select_deinit(allocator, select);
            }
        },
        .create_index => |*create| index_deinit(allocator, &create.index),
        .create_view => |*create| {
            allocator.free(create.sql);
            allocator.free(create.schema_name);
            allocator.free(create.name);
            if (create.columns) |columns| {
                string_list_deinit(allocator, columns);
            }
            allocator.free(create.select_text);
            select_deinit(allocator, create.select);
        },
        .drop => |drop| {
            if (drop.schema) |schema| {
                allocator.free(schema);
            }
            allocator.free(drop.name);
        },
        .alter => |*alter| {
            switch (alter.*) {
                .add_column => |*add| {
                    if (add.schema) |schema| {
                        allocator.free(schema);
                    }
                    allocator.free(add.name);
                    column_deinit(allocator, &add.column);
                },
                .rename_table => |rename| {
                    if (rename.schema) |schema| {
                        allocator.free(schema);
                    }
                    allocator.free(rename.name);
                    allocator.free(rename.new_name);
                },
                .rename_column => |rename| {
                    if (rename.schema) |schema| {
                        allocator.free(schema);
                    }
                    allocator.free(rename.name);
                    allocator.free(rename.old_name);
                    allocator.free(rename.new_name);
                },
                .drop_column => |drop| {
                    if (drop.schema) |schema| {
                        allocator.free(schema);
                    }
                    allocator.free(drop.name);
                    allocator.free(drop.column);
                },
            }
        },
        .pragma => |pragma| {
            if (pragma.schema) |schema| {
                allocator.free(schema);
            }
            allocator.free(pragma.name);
            if (pragma.argument) |argument| {
                expr_deinit(allocator, argument);
            }
            if (pragma.value) |value| {
                expr_deinit(allocator, value);
            }
        },
        .rollback => |name| {
            if (name) |savepoint_name| {
                allocator.free(savepoint_name);
            }
        },
        .savepoint => |name| allocator.free(name),
        .release => |name| allocator.free(name),
        .explain => |explain| parsed_statement_deinit(allocator, explain.inner),
        .create_virtual_table => |module_name| allocator.free(module_name),
    }
}

//
// Frees a parsed statement, its source text and its parameter records.
//
pub fn parsed_statement_deinit(allocator: std.mem.Allocator, parsed: *ParsedStatement) void {
    assert(parsed.source.len < 100000000);
    assert(parsed.param_names.len < 1000000);
    stmt_kind_deinit(allocator, &parsed.kind);
    allocator.free(parsed.source);
    for (parsed.param_names) |name| {
        if (name) |param_name| {
            allocator.free(param_name);
        }
    }
    allocator.free(parsed.param_names);
    allocator.free(parsed.param_occurrences);
    allocator.destroy(parsed);
}

//
// The kind of one SQL token: an identifier, a string, blob or number literal, a parameter, a
// symbol, or the end of the input.
//
pub const TokenKind = enum {
    ident,
    string,
    blob,
    number,
    parameter,
    symbol,
    end,
};

//
// One SQL token with its decoded text owned by the token list, the byte span it occupies in
// the input and whether an identifier stood quoted, which keeps it from reading as a keyword.
//
pub const Token = struct {
    kind: TokenKind,
    text: []u8,
    start: usize,
    end: usize,
    quoted: bool,
};

//
// Frees a token list and the decoded text of every token.
//
pub fn tokens_deinit(allocator: std.mem.Allocator, tokens: []Token) void {
    assert(tokens.len < 10000000);
    assert(@sizeOf(Token) > 0);
    for (tokens) |token| {
        allocator.free(token.text);
    }
    allocator.free(tokens);
}

//
// Returns whether a byte can stand inside an identifier after its first byte: a letter, a
// digit, an underscore, a dollar sign or a non-ASCII byte of a UTF-8 sequence.
//
pub fn is_name_byte(byte: u8) bool {
    assert(byte <= 255);
    assert(@intFromBool(byte == '_') <= 1);
    return std.ascii.isAlphanumeric(byte) or byte == '_' or byte == '$' or byte >= 128;
}

//
// Returns whether a byte can start an identifier.
//
pub fn is_name_start_byte(byte: u8) bool {
    assert(byte <= 255);
    assert(@intFromBool(byte == '_') <= 1);
    return std.ascii.isAlphabetic(byte) or byte == '_' or byte >= 128;
}

//
// Splits SQL text into tokens with decoded literal and identifier text, skipping spaces and
// both comment forms. The caller frees the list with tokens_deinit. An unterminated string,
// quoted identifier or comment gives a syntax error naming its start.

//
// Appends one token to the token list, taking ownership of its text in every case so an
// allocation failure in the append frees the text instead of leaking it.
//
pub fn append_token(
    allocator: std.mem.Allocator,
    tokens: *std.ArrayList(Token),
    kind: TokenKind,
    text: []u8,
    start: usize,
    end: usize,
    quoted: bool,
) Error!void {
    assert(start <= end);
    assert(@sizeOf(Token) > 0);
    errdefer allocator.free(text);
    try tokens.append(allocator, .{
        .kind = kind,
        .text = text,
        .start = start,
        .end = end,
        .quoted = quoted,
    });
}
//
pub fn tokenize(database: *Database, sql: []const u8) Error![]Token {
    assert(sql.len < 100000000);
    assert(database.page_size >= 512);
    const allocator = database.allocator;
    var tokens: std.ArrayList(Token) = .empty;
    errdefer {
        for (tokens.items) |token| {
            allocator.free(token.text);
        }
        tokens.deinit(allocator);
    }
    var index: usize = 0;
    while (index < sql.len) {
        const byte = sql[index];
        if (is_space_byte(byte)) {
            index += 1;
            continue;
        }
        if (byte == '-' and index + 1 < sql.len and sql[index + 1] == '-') {
            while (index < sql.len and sql[index] != '\n') : (index += 1) {}
            continue;
        }
        if (byte == '/' and index + 1 < sql.len and sql[index + 1] == '*') {
            const comment_start = index;
            index += 2;
            var closed = false;
            while (index + 1 < sql.len) : (index += 1) {
                if (sql[index] == '*' and sql[index + 1] == '/') {
                    index += 2;
                    closed = true;
                    break;
                }
            }
            if (!closed) {
                return fail(database, 1, "near \"{s}\": syntax error", .{
                    sql[comment_start..@min(sql.len, comment_start + 10)],
                });
            }
            continue;
        }
        const start = index;
        if (byte == '\'') {
            index += 1;
            var text: std.ArrayList(u8) = .empty;
            errdefer text.deinit(allocator);
            var closed = false;
            while (index < sql.len) {
                if (sql[index] == '\'') {
                    if (index + 1 < sql.len and sql[index + 1] == '\'') {
                        try text.append(allocator, '\'');
                        index += 2;
                    } else {
                        index += 1;
                        closed = true;
                        break;
                    }
                } else {
                    try text.append(allocator, sql[index]);
                    index += 1;
                }
            }
            if (!closed) {
                text.deinit(allocator);
                return fail(database, 1, "unrecognized token: \"{s}\"", .{sql[start..]});
            }
            try append_token(
                allocator,
                &tokens,
                .string,
                try text.toOwnedSlice(allocator),
                start,
                index,
                false,
            );
            continue;
        }
        if ((byte == 'x' or byte == 'X') and index + 1 < sql.len and sql[index + 1] == '\'') {
            index += 2;
            const hex_start = index;
            while (index < sql.len and sql[index] != '\'') : (index += 1) {}
            if (index >= sql.len) {
                return fail(database, 1, "unrecognized token: \"{s}\"", .{sql[start..]});
            }
            const hex_text = sql[hex_start..index];
            index += 1;
            const bytes = hex_decode(allocator, hex_text) catch |err| {
                if (err == error.OutOfMemory) {
                    return error.OutOfMemory;
                }
                return fail(database, 1, "unrecognized token: \"{s}\"", .{sql[start..index]});
            };
            try append_token(
                allocator,
                &tokens,
                .blob,
                bytes,
                start,
                index,
                false,
            );
            continue;
        }
        if (byte == '"' or byte == '`' or byte == '[') {
            var close_byte: u8 = byte;
            if (byte == '[') {
                close_byte = ']';
            }
            index += 1;
            var text: std.ArrayList(u8) = .empty;
            errdefer text.deinit(allocator);
            var closed = false;
            while (index < sql.len) {
                if (sql[index] == close_byte) {
                    if (byte != '[' and index + 1 < sql.len and sql[index + 1] == close_byte) {
                        try text.append(allocator, close_byte);
                        index += 2;
                    } else {
                        index += 1;
                        closed = true;
                        break;
                    }
                } else {
                    try text.append(allocator, sql[index]);
                    index += 1;
                }
            }
            if (!closed) {
                text.deinit(allocator);
                return fail(database, 1, "unrecognized token: \"{s}\"", .{sql[start..]});
            }
            try append_token(
                allocator,
                &tokens,
                .ident,
                try text.toOwnedSlice(allocator),
                start,
                index,
                true,
            );
            continue;
        }
        if (std.ascii.isDigit(byte) or
            (byte == '.' and index + 1 < sql.len and std.ascii.isDigit(sql[index + 1])))
        {
            if (byte == '0' and index + 1 < sql.len and
                (sql[index + 1] == 'x' or sql[index + 1] == 'X'))
            {
                index += 2;
                while (index < sql.len and
                    (std.ascii.isHex(sql[index]) or sql[index] == '_')) : (index += 1)
                {}
            } else {
                while (index < sql.len and
                    (std.ascii.isDigit(sql[index]) or sql[index] == '_')) : (index += 1)
                {}
                if (index < sql.len and sql[index] == '.') {
                    index += 1;
                    while (index < sql.len and
                        (std.ascii.isDigit(sql[index]) or sql[index] == '_')) : (index += 1)
                    {}
                }
                if (index < sql.len and (sql[index] == 'e' or sql[index] == 'E')) {
                    var look = index + 1;
                    if (look < sql.len and (sql[look] == '+' or sql[look] == '-')) {
                        look += 1;
                    }
                    if (look < sql.len and std.ascii.isDigit(sql[look])) {
                        index = look;
                        while (index < sql.len and
                            (std.ascii.isDigit(sql[index]) or sql[index] == '_')) : (index += 1)
                        {}
                    }
                }
            }
            try append_token(
                allocator,
                &tokens,
                .number,
                try allocator.dupe(u8, sql[start..index]),
                start,
                index,
                false,
            );
            continue;
        }
        if (byte == '?' or byte == ':' or byte == '@' or byte == '$') {
            index += 1;
            if (byte == '?') {
                while (index < sql.len and std.ascii.isDigit(sql[index])) : (index += 1) {}
            } else {
                if (index < sql.len and is_name_start_byte(sql[index])) {
                    while (index < sql.len and is_name_byte(sql[index])) : (index += 1) {}
                } else {
                    return fail(database, 1, "unrecognized token: \"{c}\"", .{byte});
                }
            }
            try append_token(
                allocator,
                &tokens,
                .parameter,
                try allocator.dupe(u8, sql[start..index]),
                start,
                index,
                false,
            );
            continue;
        }
        if (is_name_start_byte(byte)) {
            while (index < sql.len and is_name_byte(sql[index])) : (index += 1) {}
            try append_token(
                allocator,
                &tokens,
                .ident,
                try allocator.dupe(u8, sql[start..index]),
                start,
                index,
                false,
            );
            continue;
        }
        const two = sql[index..@min(sql.len, index + 2)];
        const three = sql[index..@min(sql.len, index + 3)];
        if (std.mem.eql(u8, three, "->>")) {
            index += 3;
        } else {
            if (std.mem.eql(u8, two, "||") or std.mem.eql(u8, two, "<<") or
                std.mem.eql(u8, two, ">>") or std.mem.eql(u8, two, "<=") or
                std.mem.eql(u8, two, ">=") or std.mem.eql(u8, two, "==") or
                std.mem.eql(u8, two, "!=") or std.mem.eql(u8, two, "<>") or
                std.mem.eql(u8, two, "->"))
            {
                index += 2;
            } else {
                if (std.mem.indexOfScalar(u8, "(),;.+*/%=<>&|~-", byte) != null) {
                    index += 1;
                } else {
                    return fail(database, 1, "unrecognized token: \"{c}\"", .{byte});
                }
            }
        }
        try append_token(
            allocator,
            &tokens,
            .symbol,
            try allocator.dupe(u8, sql[start..index]),
            start,
            index,
            false,
        );
    }
    try append_token(
        allocator,
        &tokens,
        .end,
        try allocator.dupe(u8, ""),
        sql.len,
        sql.len,
        false,
    );
    return tokens.toOwnedSlice(allocator);
}

//
// Decodes hexadecimal text into bytes. An odd length or a byte outside the hexadecimal
// digits gives a SqliteError the tokenizer turns into its token message.
//
pub fn hex_decode(allocator: std.mem.Allocator, text: []const u8) Error![]u8 {
    assert(text.len < 100000000);
    assert(@sizeOf(u8) == 1);
    if (text.len % 2 != 0) {
        return error.SqliteError;
    }
    const out = try allocator.alloc(u8, text.len / 2);
    errdefer allocator.free(out);
    var index: usize = 0;
    while (index < out.len) : (index += 1) {
        const high = hex_digit_value(text[index * 2]) orelse return error.SqliteError;
        const low = hex_digit_value(text[index * 2 + 1]) orelse return error.SqliteError;
        out[index] = high * 16 + low;
    }
    assert(out.len * 2 == text.len);
    return out;
}

//
// Returns the value of one hexadecimal digit, or null when the byte is not one.
//
pub fn hex_digit_value(byte: u8) ?u8 {
    assert(byte <= 255);
    assert(@intFromBool(byte == '0') <= 1);
    if (byte >= '0' and byte <= '9') {
        return byte - '0';
    }
    if (byte >= 'a' and byte <= 'f') {
        return byte - 'a' + 10;
    }
    if (byte >= 'A' and byte <= 'F') {
        return byte - 'A' + 10;
    }
    return null;
}

//
// The parser state for one input text: the tokens, the position among them, the parameters
// met so far with their names and source spans, and the database errors record on.
//
pub const Parser = struct {
    database: *Database,
    sql: []const u8,
    tokens: []Token,
    position: usize,
    param_names: std.ArrayList(?[]u8),
    param_occurrences: std.ArrayList(ParamOccurrence),
    statement_start: usize,
};

//
// Returns the token the parser stands on without consuming it.
//
pub fn parser_peek(parser: *Parser) *Token {
    assert(parser.position < parser.tokens.len);
    assert(parser.tokens.len > 0);
    return &parser.tokens[parser.position];
}

//
// Returns the token a given distance ahead of the parser, or the end token past the input.
//
pub fn parser_peek_ahead(parser: *Parser, distance: usize) *Token {
    assert(parser.position < parser.tokens.len);
    assert(distance < 1000);
    const index = @min(parser.position + distance, parser.tokens.len - 1);
    return &parser.tokens[index];
}

//
// Consumes the token the parser stands on and returns it, staying on the end token when the
// input runs out.
//
pub fn parser_advance(parser: *Parser) *Token {
    assert(parser.position < parser.tokens.len);
    assert(parser.tokens.len > 0);
    const token = &parser.tokens[parser.position];
    if (token.kind != .end) {
        parser.position += 1;
    }
    return token;
}

//
// Returns whether the token the parser stands on is the given bare keyword, compared without
// case. A quoted identifier never reads as a keyword.
//
pub fn parser_at_keyword(parser: *Parser, keyword: []const u8) bool {
    assert(keyword.len > 0);
    assert(parser.position < parser.tokens.len);
    const token = parser_peek(parser);
    if (token.kind != .ident or token.quoted) {
        return false;
    }
    return std.ascii.eqlIgnoreCase(token.text, keyword);
}

//
// Returns whether a token a given distance ahead is the given bare keyword.
//
pub fn parser_ahead_keyword(parser: *Parser, distance: usize, keyword: []const u8) bool {
    assert(keyword.len > 0);
    assert(distance < 1000);
    const token = parser_peek_ahead(parser, distance);
    if (token.kind != .ident or token.quoted) {
        return false;
    }
    return std.ascii.eqlIgnoreCase(token.text, keyword);
}

//
// Consumes the given keyword when the parser stands on it and returns whether it did.
//
pub fn parser_eat_keyword(parser: *Parser, keyword: []const u8) bool {
    assert(keyword.len > 0);
    assert(parser.position < parser.tokens.len);
    if (parser_at_keyword(parser, keyword)) {
        _ = parser_advance(parser);
        return true;
    }
    return false;
}

//
// Returns whether the parser stands on the given symbol.
//
pub fn parser_at_symbol(parser: *Parser, symbol: []const u8) bool {
    assert(symbol.len > 0);
    assert(parser.position < parser.tokens.len);
    const token = parser_peek(parser);
    return token.kind == .symbol and std.mem.eql(u8, token.text, symbol);
}

//
// Consumes the given symbol when the parser stands on it and returns whether it did.
//
pub fn parser_eat_symbol(parser: *Parser, symbol: []const u8) bool {
    assert(symbol.len > 0);
    assert(parser.position < parser.tokens.len);
    if (parser_at_symbol(parser, symbol)) {
        _ = parser_advance(parser);
        return true;
    }
    return false;
}

//
// Gives the syntax error for the token the parser stands on, naming its source text the way
// SQLite names it, or incomplete input at the end of the text.
//
pub fn parser_syntax_error(parser: *Parser) Error {
    assert(parser.position < parser.tokens.len);
    assert(parser.sql.len < 100000000);
    const token = parser_peek(parser);
    if (token.kind == .end) {
        return fail(parser.database, 1, "incomplete input", .{});
    }
    return fail(parser.database, 1, "near \"{s}\": syntax error", .{
        parser.sql[token.start..token.end],
    });
}

//
// Consumes the given keyword or gives a syntax error at the token standing there instead.
//
pub fn parser_expect_keyword(parser: *Parser, keyword: []const u8) Error!void {
    assert(keyword.len > 0);
    assert(parser.position < parser.tokens.len);
    if (!parser_eat_keyword(parser, keyword)) {
        return parser_syntax_error(parser);
    }
}

//
// Consumes the given symbol or gives a syntax error at the token standing there instead.
//
pub fn parser_expect_symbol(parser: *Parser, symbol: []const u8) Error!void {
    assert(symbol.len > 0);
    assert(parser.position < parser.tokens.len);
    if (!parser_eat_symbol(parser, symbol)) {
        return parser_syntax_error(parser);
    }
}

//
// Returns whether a bare word is reserved enough that it cannot stand as an unquoted name in
// the places this parser reads names. Words SQLite lets through as names, such as value or
// name, are absent from the list.
//
pub fn is_reserved_word(text: []const u8) bool {
    assert(text.len > 0);
    assert(text.len < 100);
    const words = [_][]const u8{
        "select",    "from",     "where",   "group",    "order",    "limit",
        "offset",    "union",    "intersect", "except", "values",   "insert",
        "update",    "delete",   "create",  "drop",     "alter",    "table",
        "index",     "view",     "trigger", "begin",    "commit",   "rollback",
        "savepoint", "release",  "pragma",  "explain",  "vacuum",   "analyze",
        "reindex",   "attach",   "detach",  "replace",  "into",     "set",
        "returning", "on",       "conflict", "do",      "nothing",  "join",
        "inner",     "left",     "right",   "full",     "cross",    "natural",
        "using",     "having",   "distinct", "all",     "as",       "case",
        "when",      "then",     "else",    "end",      "and",      "or",
        "not",       "null",     "is",      "in",       "like",     "glob",
        "between",   "exists",   "cast",    "collate",  "primary",  "unique",
        "check",     "default",  "foreign", "constraint", "without", "strict",
        "temp",      "temporary", "if",     "window",   "filter",   "over",
        "materialized", "recursive", "with", "escape",  "isnull",   "notnull",
        "current_date", "current_time", "current_timestamp", "true", "false",
        "generated", "always",   "stored",  "virtual",  "references",
        "autoincrement", "asc", "desc",    "nulls",    "first",    "last",
    };
    for (words) |word| {
        if (std.ascii.eqlIgnoreCase(text, word)) {
            return true;
        }
    }
    return false;
}

//
// Returns whether the token the parser stands on can stand as a name: the temp schema before
// a dot, a quoted identifier, or a bare word outside the reserved list. A string token also
// names a column in SQLite in a few places, which the alias reader allows separately.
//
pub fn parser_at_name(parser: *Parser) bool {
    assert(parser.position < parser.tokens.len);
    assert(parser.tokens.len > 0);
    const token = parser_peek(parser);
    if (token.kind != .ident) {
        return false;
    }
    if (token.quoted) {
        return true;
    }
    if (std.ascii.eqlIgnoreCase(token.text, "temp") and parser.position + 1 < parser.tokens.len) {
        const next = parser.tokens[parser.position + 1];
        if (next.kind == .symbol and std.mem.eql(u8, next.text, ".")) {
            return true;
        }
    }
    return !is_reserved_word(token.text);
}

//
// Reads a name and returns an owned copy, or gives a syntax error where no name stands.
//
pub fn parser_parse_name(parser: *Parser) Error![]u8 {
    assert(parser.position < parser.tokens.len);
    assert(parser.tokens.len > 0);
    if (!parser_at_name(parser)) {
        return parser_syntax_error(parser);
    }
    const token = parser_advance(parser);
    return parser.database.allocator.dupe(u8, token.text);
}

//
// Reads a name that may also be a keyword, for the places SQLite takes any identifier, such
// as a pragma name or a function name. The caller frees the returned copy.
//
pub fn parser_parse_any_name(parser: *Parser) Error![]u8 {
    assert(parser.position < parser.tokens.len);
    assert(parser.tokens.len > 0);
    const token = parser_peek(parser);
    if (token.kind != .ident) {
        return parser_syntax_error(parser);
    }
    _ = parser_advance(parser);
    return parser.database.allocator.dupe(u8, token.text);
}

//
// Reads an optional alias after AS or standing alone, returning null when the next token
// cannot be an alias. A string token counts as an alias, as SQLite allows.
//
pub fn parser_parse_alias(parser: *Parser) Error!?[]u8 {
    assert(parser.position < parser.tokens.len);
    assert(parser.tokens.len > 0);
    if (parser_eat_keyword(parser, "AS")) {
        const token = parser_peek(parser);
        if (token.kind == .string or token.kind == .ident) {
            _ = parser_advance(parser);
            return try parser.database.allocator.dupe(u8, token.text);
        }
        return parser_syntax_error(parser);
    }
    if (parser_at_name(parser)) {
        const token = parser_advance(parser);
        return try parser.database.allocator.dupe(u8, token.text);
    }
    const token = parser_peek(parser);
    if (token.kind == .string) {
        _ = parser_advance(parser);
        return try parser.database.allocator.dupe(u8, token.text);
    }
    return null;
}

//
// Registers a parameter token and returns its one-based index: a numbered parameter takes
// its number, a named parameter reuses the index of its first use, and a bare question mark
// takes the next free index. The occurrence span records where it stands for expanded SQL.
//
pub fn parser_register_parameter(parser: *Parser, token: *Token) Error!usize {
    assert(token.kind == .parameter);
    assert(token.text.len >= 1);
    const allocator = parser.database.allocator;
    const text = token.text;
    var index: usize = 0;
    if (text[0] == '?') {
        if (text.len > 1) {
            index = std.fmt.parseInt(usize, text[1..], 10) catch {
                return fail(parser.database, 1, "near \"{s}\": syntax error", .{text});
            };
            if (index == 0 or index > 32766) {
                return fail(parser.database, 1, "too many SQL variables", .{});
            }
        } else {
            index = parser.param_names.items.len + 1;
        }
    } else {
        for (parser.param_names.items, 0..) |name, position| {
            if (name) |param_name| {
                if (std.mem.eql(u8, param_name, text)) {
                    index = position + 1;
                    break;
                }
            }
        }
        if (index == 0) {
            index = parser.param_names.items.len + 1;
        }
    }
    while (parser.param_names.items.len < index) {
        try parser.param_names.append(allocator, null);
    }
    if (text[0] != '?' or text.len > 1) {
        if (parser.param_names.items[index - 1] == null) {
            parser.param_names.items[index - 1] = try allocator.dupe(u8, text);
        }
    }
    try parser.param_occurrences.append(allocator, .{
        .index = index,
        .start = token.start - parser.statement_start,
        .end = token.end - parser.statement_start,
    });
    assert(index >= 1);
    return index;
}

//
// Allocates an expression node holding the given kind, which the caller then owns.
//
pub fn expr_new(allocator: std.mem.Allocator, kind: Expr) Error!*Expr {
    assert(@sizeOf(Expr) > 0);
    assert(@alignOf(Expr) >= 1);
    const expr = try allocator.create(Expr);
    expr.* = kind;
    return expr;
}

//
// Reads a number token into a value: a hexadecimal literal is an integer, a whole number
// that fits is an integer, and the rest is a real. Underscores between digits are dropped.
//
pub fn number_token_value(allocator: std.mem.Allocator, text: []const u8) Error!Value {
    assert(text.len > 0);
    assert(text.len < 1000);
    var cleaned: std.ArrayList(u8) = .empty;
    defer cleaned.deinit(allocator);
    for (text) |byte| {
        if (byte != '_') {
            try cleaned.append(allocator, byte);
        }
    }
    const slice = cleaned.items;
    if (slice.len > 2 and slice[0] == '0' and (slice[1] == 'x' or slice[1] == 'X')) {
        const magnitude = std.fmt.parseInt(u64, slice[2..], 16) catch {
            const real = std.fmt.parseFloat(f64, slice) catch 0;
            return .{ .real = real };
        };
        return .{ .integer = @bitCast(magnitude) };
    }
    var is_real = false;
    for (slice) |byte| {
        if (byte == '.' or byte == 'e' or byte == 'E') {
            is_real = true;
        }
    }
    if (!is_real) {
        if (std.fmt.parseInt(i64, slice, 10)) |integer| {
            return .{ .integer = integer };
        } else |_| {}
    }
    const real = std.fmt.parseFloat(f64, slice) catch 0;
    return .{ .real = real };
}

//
// Reads a whole expression, which is an or-expression at the top of the precedence ladder.
//
pub fn parse_expr(parser: *Parser) Error!*Expr {
    assert(parser.position < parser.tokens.len);
    assert(parser.tokens.len > 0);
    return parse_or_expr(parser);
}

//
// Reads an or-expression: and-expressions joined by OR.
//
pub fn parse_or_expr(parser: *Parser) Error!*Expr {
    assert(parser.position < parser.tokens.len);
    assert(parser.tokens.len > 0);
    var left = try parse_and_expr(parser);
    errdefer expr_deinit(parser.database.allocator, left);
    while (parser_eat_keyword(parser, "OR")) {
        const right = try parse_and_expr(parser);
        errdefer expr_deinit(parser.database.allocator, right);
        left = try expr_new(parser.database.allocator, .{
            .binary = .{
                .op = .or_op,
                .left = left,
                .right = right,
            },
        });
    }
    return left;
}

//
// Reads an and-expression: not-expressions joined by AND.
//
pub fn parse_and_expr(parser: *Parser) Error!*Expr {
    assert(parser.position < parser.tokens.len);
    assert(parser.tokens.len > 0);
    var left = try parse_not_expr(parser);
    errdefer expr_deinit(parser.database.allocator, left);
    while (parser_eat_keyword(parser, "AND")) {
        const right = try parse_not_expr(parser);
        errdefer expr_deinit(parser.database.allocator, right);
        left = try expr_new(parser.database.allocator, .{
            .binary = .{
                .op = .and_op,
                .left = left,
                .right = right,
            },
        });
    }
    return left;
}

//
// Reads a not-expression: an optional NOT before a comparison expression, nesting for
// repeated NOT.
//
pub fn parse_not_expr(parser: *Parser) Error!*Expr {
    assert(parser.position < parser.tokens.len);
    assert(parser.tokens.len > 0);
    if (parser_eat_keyword(parser, "NOT")) {
        const operand = try parse_not_expr(parser);
        errdefer expr_deinit(parser.database.allocator, operand);
        return expr_new(parser.database.allocator, .{
            .unary = .{
                .op = .not_op,
                .operand = operand,
            },
        });
    }
    return parse_comparison_expr(parser);
}

//
// Reads a comparison expression: a bitwise expression with an optional comparison, IS, IN,
// BETWEEN, LIKE, GLOB or null-test tail. The tails do not chain, as in SQLite.
//
pub fn parse_comparison_expr(parser: *Parser) Error!*Expr {
    assert(parser.position < parser.tokens.len);
    assert(parser.tokens.len > 0);
    const allocator = parser.database.allocator;
    const left = try parse_bitwise_expr(parser);
    errdefer expr_deinit(allocator, left);
    if (parser_eat_keyword(parser, "ISNULL")) {
        return expr_new(allocator, .{
            .unary = .{
                .op = .is_null,
                .operand = left,
            },
        });
    }
    if (parser_eat_keyword(parser, "NOTNULL")) {
        return expr_new(allocator, .{
            .unary = .{
                .op = .is_not_null,
                .operand = left,
            },
        });
    }
    if (parser_at_keyword(parser, "NOT") and parser_ahead_keyword(parser, 1, "NULL")) {
        _ = parser_advance(parser);
        _ = parser_advance(parser);
        return expr_new(allocator, .{
            .unary = .{
                .op = .is_not_null,
                .operand = left,
            },
        });
    }
    if (parser_eat_keyword(parser, "IS")) {
        var negated = false;
        if (parser_eat_keyword(parser, "NOT")) {
            negated = true;
        }
        var distinct = false;
        if (parser_eat_keyword(parser, "DISTINCT")) {
            try parser_expect_keyword(parser, "FROM");
            distinct = true;
        }
        const right = try parse_bitwise_expr(parser);
        errdefer expr_deinit(allocator, right);
        var op = BinaryOp.is_op;
        if (negated != distinct) {
            op = .is_not_op;
        }
        return expr_new(allocator, .{
            .binary = .{
                .op = op,
                .left = left,
                .right = right,
            },
        });
    }
    var negated = false;
    if (parser_at_keyword(parser, "NOT")) {
        if (parser_ahead_keyword(parser, 1, "BETWEEN") or
            parser_ahead_keyword(parser, 1, "IN") or
            parser_ahead_keyword(parser, 1, "LIKE") or
            parser_ahead_keyword(parser, 1, "GLOB"))
        {
            _ = parser_advance(parser);
            negated = true;
        }
    }
    if (parser_eat_keyword(parser, "BETWEEN")) {
        const low = try parse_bitwise_expr(parser);
        errdefer expr_deinit(allocator, low);
        try parser_expect_keyword(parser, "AND");
        const high = try parse_bitwise_expr(parser);
        errdefer expr_deinit(allocator, high);
        return expr_new(allocator, .{
            .between = .{
                .value = left,
                .low = low,
                .high = high,
                .negated = negated,
            },
        });
    }
    if (parser_eat_keyword(parser, "IN")) {
        return parse_in_tail(parser, left, negated);
    }
    if (parser_at_keyword(parser, "LIKE") or parser_at_keyword(parser, "GLOB")) {
        const glob = parser_at_keyword(parser, "GLOB");
        _ = parser_advance(parser);
        const pattern = try parse_bitwise_expr(parser);
        errdefer expr_deinit(allocator, pattern);
        var escape: ?*Expr = null;
        if (parser_eat_keyword(parser, "ESCAPE")) {
            escape = try parse_bitwise_expr(parser);
        }
        errdefer if (escape) |escape_expr| expr_deinit(allocator, escape_expr);
        return expr_new(allocator, .{
            .like = .{
                .value = left,
                .pattern = pattern,
                .escape = escape,
                .negated = negated,
                .glob = glob,
            },
        });
    }
    if (negated) {
        return parser_syntax_error(parser);
    }
    const symbols = [_]struct {
        text: []const u8,
        op: BinaryOp,
    }{
        .{ .text = "=", .op = .equal },
        .{ .text = "==", .op = .equal },
        .{ .text = "!=", .op = .not_equal },
        .{ .text = "<>", .op = .not_equal },
        .{ .text = "<=", .op = .less_equal },
        .{ .text = ">=", .op = .greater_equal },
        .{ .text = "<", .op = .less },
        .{ .text = ">", .op = .greater },
    };
    for (symbols) |symbol| {
        if (parser_eat_symbol(parser, symbol.text)) {
            const right = try parse_bitwise_expr(parser);
            errdefer expr_deinit(allocator, right);
            return expr_new(allocator, .{
                .binary = .{
                    .op = symbol.op,
                    .left = left,
                    .right = right,
                },
            });
        }
    }
    return left;
}

//
// Reads the parenthesised tail of an IN expression after the keyword: a subquery, a table
// name standing for its rows, or a list of expressions that may be empty.
//
pub fn parse_in_tail(parser: *Parser, left: *Expr, negated: bool) Error!*Expr {
    assert(parser.position < parser.tokens.len);
    assert(parser.tokens.len > 0);
    const allocator = parser.database.allocator;
    errdefer expr_deinit(allocator, left);
    try parser_expect_symbol(parser, "(");
    if (parser_eat_symbol(parser, ")")) {
        const items = try allocator.alloc(*Expr, 0);
        return expr_new(allocator, .{
            .in_list = .{
                .value = left,
                .items = items,
                .negated = negated,
            },
        });
    }
    if (parser_at_keyword(parser, "SELECT") or parser_at_keyword(parser, "WITH") or
        parser_at_keyword(parser, "VALUES"))
    {
        const select = try parse_select(parser);
        errdefer select_deinit(allocator, select);
        try parser_expect_symbol(parser, ")");
        return expr_new(allocator, .{
            .in_select = .{
                .value = left,
                .select = select,
                .negated = negated,
            },
        });
    }
    if (parser_at_name(parser)) {
        const ahead = parser_peek_ahead(parser, 1);
        if (ahead.kind == .symbol and std.mem.eql(u8, ahead.text, ")")) {
            const name = try parser_parse_name(parser);
            defer allocator.free(name);
            _ = parser_advance(parser);
            const select = try select_star_from_table(allocator, name);
            errdefer select_deinit(allocator, select);
            return expr_new(allocator, .{
                .in_select = .{
                    .value = left,
                    .select = select,
                    .negated = negated,
                },
            });
        }
    }
    var items: std.ArrayList(*Expr) = .empty;
    errdefer {
        for (items.items) |item| {
            expr_deinit(allocator, item);
        }
        items.deinit(allocator);
    }
    while (true) {
        const item = try parse_expr(parser);
        errdefer expr_deinit(allocator, item);
        try items.append(allocator, item);
        if (!parser_eat_symbol(parser, ",")) {
            break;
        }
    }
    try parser_expect_symbol(parser, ")");
    return expr_new(allocator, .{
        .in_list = .{
            .value = left,
            .items = try items.toOwnedSlice(allocator),
            .negated = negated,
        },
    });
}

//
// Builds a select of every column from one named table, which the IN table form and a few
// internal reads use. The caller frees it with select_deinit.
//
pub fn select_star_from_table(allocator: std.mem.Allocator, name: []const u8) Error!*Select {
    assert(name.len > 0);
    assert(@sizeOf(Select) > 0);
    const from = try allocator.create(FromNode);
    errdefer allocator.destroy(from);
    from.* = .{
        .table = .{
            .schema = null,
            .name = try allocator.dupe(u8, name),
            .alias = null,
            .args = null,
        },
    };
    errdefer from_deinit(allocator, from);
    const items = try allocator.alloc(ResultColumn, 1);
    errdefer allocator.free(items);
    items[0] = .{
        .expr = try expr_new(allocator, .{ .star = null }),
        .alias = null,
        .source_text = try allocator.dupe(u8, "*"),
    };
    errdefer result_columns_deinit(allocator, items);
    const cores = try allocator.alloc(SelectCore, 1);
    errdefer allocator.free(cores);
    cores[0] = .{
        .distinct = false,
        .items = items,
        .from = from,
        .where_expr = null,
        .group_by = try allocator.alloc(*Expr, 0),
        .having = null,
        .values_rows = null,
    };
    const select = try allocator.create(Select);
    select.* = .{
        .ctes = try allocator.alloc(Cte, 0),
        .recursive = false,
        .cores = cores,
        .compound_ops = try allocator.alloc(CompoundOp, 0),
        .order_by = try allocator.alloc(OrderTerm, 0),
        .limit = null,
        .offset = null,
    };
    return select;
}

//
// Reads a bitwise expression: additive expressions joined by shifts and bitwise operators.
//
pub fn parse_bitwise_expr(parser: *Parser) Error!*Expr {
    assert(parser.position < parser.tokens.len);
    assert(parser.tokens.len > 0);
    var left = try parse_additive_expr(parser);
    errdefer expr_deinit(parser.database.allocator, left);
    while (true) {
        var op: ?BinaryOp = null;
        if (parser_eat_symbol(parser, "<<")) {
            op = .shift_left;
        } else {
            if (parser_eat_symbol(parser, ">>")) {
                op = .shift_right;
            } else {
                if (parser_eat_symbol(parser, "&")) {
                    op = .bit_and;
                } else {
                    if (parser_eat_symbol(parser, "|")) {
                        op = .bit_or;
                    }
                }
            }
        }
        const chosen = op orelse break;
        const right = try parse_additive_expr(parser);
        errdefer expr_deinit(parser.database.allocator, right);
        left = try expr_new(parser.database.allocator, .{
            .binary = .{
                .op = chosen,
                .left = left,
                .right = right,
            },
        });
    }
    return left;
}

//
// Reads an additive expression: multiplicative expressions joined by plus and minus.
//
pub fn parse_additive_expr(parser: *Parser) Error!*Expr {
    assert(parser.position < parser.tokens.len);
    assert(parser.tokens.len > 0);
    var left = try parse_multiplicative_expr(parser);
    errdefer expr_deinit(parser.database.allocator, left);
    while (true) {
        var op: ?BinaryOp = null;
        if (parser_eat_symbol(parser, "+")) {
            op = .add;
        } else {
            if (parser_eat_symbol(parser, "-")) {
                op = .subtract;
            }
        }
        const chosen = op orelse break;
        const right = try parse_multiplicative_expr(parser);
        errdefer expr_deinit(parser.database.allocator, right);
        left = try expr_new(parser.database.allocator, .{
            .binary = .{
                .op = chosen,
                .left = left,
                .right = right,
            },
        });
    }
    return left;
}

//
// Reads a multiplicative expression: concat expressions joined by star, slash and percent.
// Concatenation binds tighter than multiplication in SQLite, which this order gives.
//
pub fn parse_multiplicative_expr(parser: *Parser) Error!*Expr {
    assert(parser.position < parser.tokens.len);
    assert(parser.tokens.len > 0);
    var left = try parse_concat_expr(parser);
    errdefer expr_deinit(parser.database.allocator, left);
    while (true) {
        var op: ?BinaryOp = null;
        if (parser_eat_symbol(parser, "*")) {
            op = .multiply;
        } else {
            if (parser_eat_symbol(parser, "/")) {
                op = .divide;
            } else {
                if (parser_eat_symbol(parser, "%")) {
                    op = .remainder;
                }
            }
        }
        const chosen = op orelse break;
        const right = try parse_concat_expr(parser);
        errdefer expr_deinit(parser.database.allocator, right);
        left = try expr_new(parser.database.allocator, .{
            .binary = .{
                .op = chosen,
                .left = left,
                .right = right,
            },
        });
    }
    return left;
}

//
// Reads a concatenation expression: unary expressions joined by the double-bar operator.
//
pub fn parse_concat_expr(parser: *Parser) Error!*Expr {
    assert(parser.position < parser.tokens.len);
    assert(parser.tokens.len > 0);
    var left = try parse_unary_expr(parser);
    errdefer expr_deinit(parser.database.allocator, left);
    while (parser_eat_symbol(parser, "||")) {
        const right = try parse_unary_expr(parser);
        errdefer expr_deinit(parser.database.allocator, right);
        left = try expr_new(parser.database.allocator, .{
            .binary = .{
                .op = .concat,
                .left = left,
                .right = right,
            },
        });
    }
    return left;
}

//
// Reads a unary expression: an optional minus, plus or tilde before another unary
// expression, or a primary expression with its collate tails.
//
pub fn parse_unary_expr(parser: *Parser) Error!*Expr {
    assert(parser.position < parser.tokens.len);
    assert(parser.tokens.len > 0);
    var op: ?UnaryOp = null;
    if (parser_eat_symbol(parser, "-")) {
        op = .negate;
    } else {
        if (parser_eat_symbol(parser, "+")) {
            op = .identity;
        } else {
            if (parser_eat_symbol(parser, "~")) {
                op = .bit_not;
            }
        }
    }
    if (op) |chosen| {
        const operand = try parse_unary_expr(parser);
        errdefer expr_deinit(parser.database.allocator, operand);
        if (chosen == .negate and operand.* == .literal and operand.literal == .integer) {
            const number = operand.literal.integer;
            if (number != std.math.minInt(i64)) {
                operand.literal = .{ .integer = -number };
                return operand;
            }
        }
        return expr_new(parser.database.allocator, .{
            .unary = .{
                .op = chosen,
                .operand = operand,
            },
        });
    }
    var expr = try parse_primary_expr(parser);
    errdefer expr_deinit(parser.database.allocator, expr);
    while (parser_eat_keyword(parser, "COLLATE")) {
        const collation = try parser_parse_any_name(parser);
        errdefer parser.database.allocator.free(collation);
        expr = try expr_new(parser.database.allocator, .{
            .collate = .{
                .operand = expr,
                .collation = collation,
            },
        });
    }
    return expr;
}

//
// Reads a type name after CAST or in a column definition: one or more name words with an
// optional parenthesised size, returned as the words joined by single spaces with the size
// attached. Reading stops at a word that cannot stand in a type name in context, which the
// stop list names. The caller frees the returned text, which is empty when no type stands
// there.
//
pub fn parse_type_name(parser: *Parser) Error![]u8 {
    assert(parser.position < parser.tokens.len);
    assert(parser.tokens.len > 0);
    const allocator = parser.database.allocator;
    var text: std.ArrayList(u8) = .empty;
    errdefer text.deinit(allocator);
    const stop_words = [_][]const u8{
        "primary", "not",     "null",    "unique",  "check",   "default",
        "collate", "references", "constraint", "generated", "as", "autoincrement",
        "on",      "conflict", "stored", "virtual", "hidden",
    };
    while (true) {
        const token = parser_peek(parser);
        if (token.kind != .ident) {
            break;
        }
        var stop = false;
        if (!token.quoted) {
            for (stop_words) |word| {
                if (std.ascii.eqlIgnoreCase(token.text, word)) {
                    stop = true;
                }
            }
            if (is_reserved_word(token.text) and !is_type_word(token.text)) {
                stop = true;
            }
        }
        if (stop) {
            break;
        }
        _ = parser_advance(parser);
        if (text.items.len > 0) {
            try text.append(allocator, ' ');
        }
        try text.appendSlice(allocator, token.text);
        if (parser_at_symbol(parser, "(")) {
            const ahead = parser_peek_ahead(parser, 1);
            if (ahead.kind == .number) {
                try text.append(allocator, '(');
                _ = parser_advance(parser);
                const size = parser_advance(parser);
                try text.appendSlice(allocator, size.text);
                if (parser_eat_symbol(parser, ",")) {
                    try text.append(allocator, ',');
                    const second = parser_peek(parser);
                    if (second.kind == .number) {
                        _ = parser_advance(parser);
                        try text.appendSlice(allocator, second.text);
                    }
                }
                try parser_expect_symbol(parser, ")");
                try text.append(allocator, ')');
                break;
            }
        }
    }
    return text.toOwnedSlice(allocator);
}

//
// Returns whether a reserved word can still stand inside a type name, such as the DOUBLE of
// DOUBLE PRECISION written with words the name reader would refuse on their own.
//
pub fn is_type_word(text: []const u8) bool {
    assert(text.len > 0);
    assert(text.len < 100);
    const words = [_][]const u8{
        "double", "precision", "unsigned", "varying", "native", "character",
    };
    for (words) |word| {
        if (std.ascii.eqlIgnoreCase(text, word)) {
            return true;
        }
    }
    return false;
}

//
// Reads a primary expression: a literal, a parameter, a column reference, a function call, a
// case or cast expression, a parenthesised expression or subquery, or an exists test.
//
pub fn parse_primary_expr(parser: *Parser) Error!*Expr {
    assert(parser.position < parser.tokens.len);
    assert(parser.tokens.len > 0);
    const allocator = parser.database.allocator;
    const token = parser_peek(parser);
    switch (token.kind) {
        .number => {
            _ = parser_advance(parser);
            const value = try number_token_value(allocator, token.text);
            return expr_new(allocator, .{ .literal = value });
        },
        .string => {
            _ = parser_advance(parser);
            const text = try allocator.dupe(u8, token.text);
            errdefer allocator.free(text);
            return expr_new(allocator, .{ .literal = .{ .text = text } });
        },
        .blob => {
            _ = parser_advance(parser);
            const bytes = try allocator.dupe(u8, token.text);
            errdefer allocator.free(bytes);
            return expr_new(allocator, .{ .literal = .{ .blob = bytes } });
        },
        .parameter => {
            _ = parser_advance(parser);
            const index = try parser_register_parameter(parser, token);
            return expr_new(allocator, .{ .parameter = index });
        },
        .symbol => {
            if (parser_eat_symbol(parser, "*")) {
                return expr_new(allocator, .{ .star = null });
            }
            if (parser_eat_symbol(parser, "(")) {
                if (parser_at_keyword(parser, "SELECT") or parser_at_keyword(parser, "WITH") or
                    parser_at_keyword(parser, "VALUES"))
                {
                    const select = try parse_select(parser);
                    errdefer select_deinit(allocator, select);
                    try parser_expect_symbol(parser, ")");
                    return expr_new(allocator, .{ .subquery = select });
                }
                const inner = try parse_expr(parser);
                errdefer expr_deinit(allocator, inner);
                if (parser_at_symbol(parser, ",")) {
                    return fail(parser.database, 1, "row value misused", .{});
                }
                try parser_expect_symbol(parser, ")");
                return inner;
            }
            return parser_syntax_error(parser);
        },
        .ident => {
            if (!token.quoted) {
                if (parser_eat_keyword(parser, "NULL")) {
                    return expr_new(allocator, .{ .literal = .null });
                }
                if (parser_eat_keyword(parser, "TRUE")) {
                    return expr_new(allocator, .{ .literal = .{ .integer = 1 } });
                }
                if (parser_eat_keyword(parser, "FALSE")) {
                    return expr_new(allocator, .{ .literal = .{ .integer = 0 } });
                }
                if (parser_at_keyword(parser, "CASE")) {
                    return parse_case_expr(parser);
                }
                if (parser_at_keyword(parser, "CAST")) {
                    return parse_cast_expr(parser);
                }
                if (parser_eat_keyword(parser, "EXISTS")) {
                    try parser_expect_symbol(parser, "(");
                    const select = try parse_select(parser);
                    errdefer select_deinit(allocator, select);
                    try parser_expect_symbol(parser, ")");
                    return expr_new(allocator, .{ .exists = select });
                }
                if (parser_at_keyword(parser, "CURRENT_DATE") or
                    parser_at_keyword(parser, "CURRENT_TIME") or
                    parser_at_keyword(parser, "CURRENT_TIMESTAMP"))
                {
                    const name_token = parser_advance(parser);
                    var lowered: std.ArrayList(u8) = .empty;
                    errdefer lowered.deinit(allocator);
                    for (name_token.text) |byte| {
                        try lowered.append(allocator, std.ascii.toLower(byte));
                    }
                    const name = try lowered.toOwnedSlice(allocator);
                    errdefer allocator.free(name);
                    return expr_new(allocator, .{
                        .function = .{
                            .name = name,
                            .args = try allocator.alloc(*Expr, 0),
                            .order_by = try allocator.alloc(OrderTerm, 0),
                            .distinct = false,
                            .star = false,
                            .filter = null,
                            .over = false,
                        },
                    });
                }
            }
            return parse_column_or_function(parser);
        },
        .end => return parser_syntax_error(parser),
    }
}

//
// Reads a case expression after the CASE keyword the parser stands on.
//
pub fn parse_case_expr(parser: *Parser) Error!*Expr {
    assert(parser_at_keyword(parser, "CASE"));
    assert(parser.tokens.len > 0);
    const allocator = parser.database.allocator;
    _ = parser_advance(parser);
    var base: ?*Expr = null;
    if (!parser_at_keyword(parser, "WHEN")) {
        base = try parse_expr(parser);
    }
    errdefer if (base) |base_expr| expr_deinit(allocator, base_expr);
    var arms: std.ArrayList(CaseArm) = .empty;
    errdefer {
        for (arms.items) |arm| {
            expr_deinit(allocator, arm.when_expr);
            expr_deinit(allocator, arm.then_expr);
        }
        arms.deinit(allocator);
    }
    while (parser_eat_keyword(parser, "WHEN")) {
        const when_expr = try parse_expr(parser);
        errdefer expr_deinit(allocator, when_expr);
        try parser_expect_keyword(parser, "THEN");
        const then_expr = try parse_expr(parser);
        errdefer expr_deinit(allocator, then_expr);
        try arms.append(allocator, .{
            .when_expr = when_expr,
            .then_expr = then_expr,
        });
    }
    if (arms.items.len == 0) {
        return parser_syntax_error(parser);
    }
    var else_expr: ?*Expr = null;
    if (parser_eat_keyword(parser, "ELSE")) {
        else_expr = try parse_expr(parser);
    }
    errdefer if (else_expr) |expr| expr_deinit(allocator, expr);
    try parser_expect_keyword(parser, "END");
    return expr_new(allocator, .{
        .case_expr = .{
            .base = base,
            .arms = try arms.toOwnedSlice(allocator),
            .else_expr = else_expr,
        },
    });
}

//
// Reads a cast expression after the CAST keyword the parser stands on.
//
pub fn parse_cast_expr(parser: *Parser) Error!*Expr {
    assert(parser_at_keyword(parser, "CAST"));
    assert(parser.tokens.len > 0);
    const allocator = parser.database.allocator;
    _ = parser_advance(parser);
    try parser_expect_symbol(parser, "(");
    const operand = try parse_expr(parser);
    errdefer expr_deinit(allocator, operand);
    try parser_expect_keyword(parser, "AS");
    const type_name = try parse_type_name(parser);
    errdefer allocator.free(type_name);
    if (type_name.len == 0) {
        return parser_syntax_error(parser);
    }
    try parser_expect_symbol(parser, ")");
    return expr_new(allocator, .{
        .cast = .{
            .operand = operand,
            .type_name = type_name,
        },
    });
}

//
// Reads a column reference, a table star or a function call, which all start with a name.
// A name followed by an opening parenthesis is a function; names joined by dots qualify a
// column, with a schema name before the table name allowed and dropped.
//
pub fn parse_column_or_function(parser: *Parser) Error!*Expr {
    assert(parser.position < parser.tokens.len);
    assert(parser.tokens.len > 0);
    const allocator = parser.database.allocator;
    const first = parser_peek(parser);
    if (first.kind != .ident) {
        return parser_syntax_error(parser);
    }
    const ahead = parser_peek_ahead(parser, 1);
    if (ahead.kind == .symbol and std.mem.eql(u8, ahead.text, "(")) {
        return parse_function_call(parser);
    }
    if (!parser_at_name(parser)) {
        const token = parser_peek(parser);
        if (token.kind == .ident and !token.quoted and
            std.ascii.eqlIgnoreCase(token.text, "rowid"))
        {
            _ = parser_advance(parser);
            return expr_new(allocator, .{
                .column = .{
                    .table = null,
                    .name = try allocator.dupe(u8, "rowid"),
                },
            });
        }
        return parser_syntax_error(parser);
    }
    const first_name = try parser_parse_name(parser);
    errdefer allocator.free(first_name);
    if (parser_eat_symbol(parser, ".")) {
        if (parser_eat_symbol(parser, "*")) {
            return expr_new(allocator, .{ .star = first_name });
        }
        const second_name = try parser_parse_name(parser);
        errdefer allocator.free(second_name);
        if (parser_eat_symbol(parser, ".")) {
            if (parser_eat_symbol(parser, "*")) {
                allocator.free(first_name);
                return expr_new(allocator, .{ .star = second_name });
            }
            const third_name = try parser_parse_name(parser);
            allocator.free(first_name);
            return expr_new(allocator, .{
                .column = .{
                    .table = second_name,
                    .name = third_name,
                },
            });
        }
        return expr_new(allocator, .{
            .column = .{
                .table = first_name,
                .name = second_name,
            },
        });
    }
    return expr_new(allocator, .{
        .column = .{
            .table = null,
            .name = first_name,
        },
    });
}

//
// Reads a function call: the name, its arguments with optional DISTINCT or a star, an
// optional FILTER condition and an optional OVER clause, which is consumed and marked so
// execution can reject the window function.
//
pub fn parse_function_call(parser: *Parser) Error!*Expr {
    assert(parser.position < parser.tokens.len);
    assert(parser.tokens.len > 0);
    const allocator = parser.database.allocator;
    const name = try parser_parse_any_name(parser);
    errdefer allocator.free(name);
    try parser_expect_symbol(parser, "(");
    var distinct = false;
    var star = false;
    var args: std.ArrayList(*Expr) = .empty;
    errdefer {
        for (args.items) |arg| {
            expr_deinit(allocator, arg);
        }
        args.deinit(allocator);
    }
    if (parser_eat_keyword(parser, "DISTINCT")) {
        distinct = true;
    } else {
        _ = parser_eat_keyword(parser, "ALL");
    }
    if (parser_eat_symbol(parser, "*")) {
        star = true;
    } else {
        if (!parser_at_symbol(parser, ")")) {
            while (true) {
                const arg = try parse_expr(parser);
                errdefer expr_deinit(allocator, arg);
                try args.append(allocator, arg);
                if (!parser_eat_symbol(parser, ",")) {
                    break;
                }
            }
        }
    }
    var order_by = try allocator.alloc(OrderTerm, 0);
    errdefer order_terms_deinit(allocator, order_by);
    if (parser_eat_keyword(parser, "ORDER")) {
        try parser_expect_keyword(parser, "BY");
        allocator.free(order_by);
        order_by = try parse_order_terms(parser);
    }
    try parser_expect_symbol(parser, ")");
    var filter: ?*Expr = null;
    if (parser_eat_keyword(parser, "FILTER")) {
        try parser_expect_symbol(parser, "(");
        try parser_expect_keyword(parser, "WHERE");
        filter = try parse_expr(parser);
        try parser_expect_symbol(parser, ")");
    }
    errdefer if (filter) |filter_expr| expr_deinit(allocator, filter_expr);
    var over = false;
    if (parser_eat_keyword(parser, "OVER")) {
        over = true;
        if (parser_eat_symbol(parser, "(")) {
            var depth: usize = 1;
            while (depth > 0) {
                const token = parser_advance(parser);
                if (token.kind == .end) {
                    return parser_syntax_error(parser);
                }
                if (token.kind == .symbol and std.mem.eql(u8, token.text, "(")) {
                    depth += 1;
                }
                if (token.kind == .symbol and std.mem.eql(u8, token.text, ")")) {
                    depth -= 1;
                }
            }
        } else {
            _ = try parser_parse_any_name(parser);
        }
    }
    return expr_new(allocator, .{
        .function = .{
            .name = name,
            .args = try args.toOwnedSlice(allocator),
            .order_by = order_by,
            .distinct = distinct,
            .star = star,
            .filter = filter,
            .over = over,
        },
    });
}

//
// Reads ORDER BY terms after the BY keyword: expressions with optional direction and null
// placement. The caller frees the terms with order_terms_deinit.
//
pub fn parse_order_terms(parser: *Parser) Error![]OrderTerm {
    assert(parser.position < parser.tokens.len);
    assert(parser.tokens.len > 0);
    const allocator = parser.database.allocator;
    var terms: std.ArrayList(OrderTerm) = .empty;
    errdefer {
        for (terms.items) |term| {
            expr_deinit(allocator, term.expr);
        }
        terms.deinit(allocator);
    }
    while (true) {
        const expr = try parse_expr(parser);
        errdefer expr_deinit(allocator, expr);
        var descending = false;
        if (parser_eat_keyword(parser, "DESC")) {
            descending = true;
        } else {
            _ = parser_eat_keyword(parser, "ASC");
        }
        var nulls_first: ?bool = null;
        if (parser_eat_keyword(parser, "NULLS")) {
            if (parser_eat_keyword(parser, "FIRST")) {
                nulls_first = true;
            } else {
                try parser_expect_keyword(parser, "LAST");
                nulls_first = false;
            }
        }
        try terms.append(allocator, .{
            .expr = expr,
            .descending = descending,
            .nulls_first = nulls_first,
        });
        if (!parser_eat_symbol(parser, ",")) {
            break;
        }
    }
    return terms.toOwnedSlice(allocator);
}

//
// Reads a whole select statement: optional common table expressions, cores joined by compound
// operators, then ordering and limit clauses that apply to the whole result.
//
pub fn parse_select(parser: *Parser) Error!*Select {
    assert(parser.position < parser.tokens.len);
    assert(parser.tokens.len > 0);
    const allocator = parser.database.allocator;
    var ctes: std.ArrayList(Cte) = .empty;
    errdefer {
        for (ctes.items) |cte| {
            allocator.free(cte.name);
            if (cte.columns) |columns| {
                string_list_deinit(allocator, columns);
            }
            select_deinit(allocator, cte.select);
        }
        ctes.deinit(allocator);
    }
    var recursive = false;
    if (parser_eat_keyword(parser, "WITH")) {
        recursive = parser_eat_keyword(parser, "RECURSIVE");
        while (true) {
            const name = try parser_parse_name(parser);
            errdefer allocator.free(name);
            var columns: ?[][]u8 = null;
            if (parser_eat_symbol(parser, "(")) {
                columns = try parse_name_list(parser);
                try parser_expect_symbol(parser, ")");
            }
            errdefer if (columns) |column_list| string_list_deinit(allocator, column_list);
            try parser_expect_keyword(parser, "AS");
            _ = parser_eat_keyword(parser, "NOT");
            _ = parser_eat_keyword(parser, "MATERIALIZED");
            try parser_expect_symbol(parser, "(");
            const inner = try parse_select(parser);
            errdefer select_deinit(allocator, inner);
            try parser_expect_symbol(parser, ")");
            try ctes.append(allocator, .{
                .name = name,
                .columns = columns,
                .select = inner,
            });
            if (!parser_eat_symbol(parser, ",")) {
                break;
            }
        }
    }
    var cores: std.ArrayList(SelectCore) = .empty;
    errdefer {
        for (cores.items) |*core| {
            select_core_deinit(allocator, core);
        }
        cores.deinit(allocator);
    }
    var compound_ops: std.ArrayList(CompoundOp) = .empty;
    errdefer compound_ops.deinit(allocator);
    var first_core = try parse_select_core(parser);
    var first_core_owned = true;
    errdefer if (first_core_owned) select_core_deinit(allocator, &first_core);
    try cores.append(allocator, first_core);
    first_core_owned = false;
    while (true) {
        var op: ?CompoundOp = null;
        if (parser_eat_keyword(parser, "UNION")) {
            if (parser_eat_keyword(parser, "ALL")) {
                op = .union_all;
            } else {
                op = .union_op;
            }
        } else {
            if (parser_eat_keyword(parser, "INTERSECT")) {
                if (parser_eat_keyword(parser, "ALL")) {
                    op = .intersect_all;
                } else {
                    op = .intersect_op;
                }
            } else {
                if (parser_eat_keyword(parser, "EXCEPT")) {
                    if (parser_eat_keyword(parser, "ALL")) {
                        op = .except_all;
                    } else {
                        op = .except_op;
                    }
                }
            }
        }
        const chosen = op orelse break;
        try compound_ops.append(allocator, chosen);
        var core = try parse_select_core(parser);
        errdefer select_core_deinit(allocator, &core);
        try cores.append(allocator, core);
    }
    var order_by: []OrderTerm = try allocator.alloc(OrderTerm, 0);
    errdefer order_terms_deinit(allocator, order_by);
    if (parser_eat_keyword(parser, "ORDER")) {
        try parser_expect_keyword(parser, "BY");
        allocator.free(order_by);
        order_by = try parse_order_terms(parser);
    }
    var limit: ?*Expr = null;
    var offset: ?*Expr = null;
    if (parser_eat_keyword(parser, "LIMIT")) {
        limit = try parse_expr(parser);
        if (parser_eat_keyword(parser, "OFFSET")) {
            offset = try parse_expr(parser);
        } else {
            if (parser_eat_symbol(parser, ",")) {
                offset = limit;
                limit = try parse_expr(parser);
            }
        }
    }
    errdefer if (limit) |expr| expr_deinit(allocator, expr);
    errdefer if (offset) |expr| expr_deinit(allocator, expr);
    const owned_ctes = try ctes.toOwnedSlice(allocator);
    errdefer ctes_deinit(allocator, owned_ctes);
    const owned_cores = try cores.toOwnedSlice(allocator);
    errdefer {
        for (owned_cores) |*core| {
            select_core_deinit(allocator, core);
        }
        allocator.free(owned_cores);
    }
    const owned_ops = try compound_ops.toOwnedSlice(allocator);
    errdefer allocator.free(owned_ops);
    const select = try allocator.create(Select);
    select.* = .{
        .ctes = owned_ctes,
        .recursive = recursive,
        .cores = owned_cores,
        .compound_ops = owned_ops,
        .order_by = order_by,
        .limit = limit,
        .offset = offset,
    };
    return select;
}

//
// Reads a parenthesised name list body after the opening parenthesis: names joined by commas,
// returned as an owned list the caller frees with string_list_deinit.
//
pub fn parse_name_list(parser: *Parser) Error![][]u8 {
    assert(parser.position < parser.tokens.len);
    assert(parser.tokens.len > 0);
    const allocator = parser.database.allocator;
    var names: std.ArrayList([]u8) = .empty;
    errdefer {
        for (names.items) |name| {
            allocator.free(name);
        }
        names.deinit(allocator);
    }
    while (true) {
        const name = try parser_parse_name(parser);
        errdefer allocator.free(name);
        try names.append(allocator, name);
        if (!parser_eat_symbol(parser, ",")) {
            break;
        }
    }
    return names.toOwnedSlice(allocator);
}

//
// Reads one select core: a SELECT with its clauses, or a VALUES clause of expression rows.
//
pub fn parse_select_core(parser: *Parser) Error!SelectCore {
    assert(parser.position < parser.tokens.len);
    assert(parser.tokens.len > 0);
    const allocator = parser.database.allocator;
    if (parser_eat_keyword(parser, "VALUES")) {
        var rows: std.ArrayList([]*Expr) = .empty;
        errdefer {
            for (rows.items) |row| {
                expr_list_deinit(allocator, row);
            }
            rows.deinit(allocator);
        }
        while (true) {
            try parser_expect_symbol(parser, "(");
            var row: std.ArrayList(*Expr) = .empty;
            errdefer {
                for (row.items) |expr| {
                    expr_deinit(allocator, expr);
                }
                row.deinit(allocator);
            }
            while (true) {
                const expr = try parse_expr(parser);
                errdefer expr_deinit(allocator, expr);
                try row.append(allocator, expr);
                if (!parser_eat_symbol(parser, ",")) {
                    break;
                }
            }
            try parser_expect_symbol(parser, ")");
            const owned_row = try row.toOwnedSlice(allocator);
            errdefer expr_list_deinit(allocator, owned_row);
            try rows.append(allocator, owned_row);
            if (!parser_eat_symbol(parser, ",")) {
                break;
            }
        }
        return .{
            .distinct = false,
            .items = try allocator.alloc(ResultColumn, 0),
            .from = null,
            .where_expr = null,
            .group_by = try allocator.alloc(*Expr, 0),
            .having = null,
            .values_rows = try rows.toOwnedSlice(allocator),
        };
    }
    try parser_expect_keyword(parser, "SELECT");
    var distinct = false;
    if (parser_eat_keyword(parser, "DISTINCT")) {
        distinct = true;
    } else {
        _ = parser_eat_keyword(parser, "ALL");
    }
    const items = try parse_result_columns(parser);
    errdefer result_columns_deinit(allocator, items);
    var from: ?*FromNode = null;
    if (parser_eat_keyword(parser, "FROM")) {
        from = try parse_from(parser);
    }
    errdefer if (from) |node| from_deinit(allocator, node);
    var where_expr: ?*Expr = null;
    if (parser_eat_keyword(parser, "WHERE")) {
        where_expr = try parse_expr(parser);
    }
    errdefer if (where_expr) |expr| expr_deinit(allocator, expr);
    var group_by: []*Expr = try allocator.alloc(*Expr, 0);
    errdefer expr_list_deinit(allocator, group_by);
    if (parser_eat_keyword(parser, "GROUP")) {
        try parser_expect_keyword(parser, "BY");
        allocator.free(group_by);
        group_by = try parse_expr_list(parser);
    }
    var having: ?*Expr = null;
    if (parser_eat_keyword(parser, "HAVING")) {
        having = try parse_expr(parser);
    }
    errdefer if (having) |expr| expr_deinit(allocator, expr);
    if (parser_eat_keyword(parser, "WINDOW")) {
        return fail(parser.database, 1, "window functions are not supported", .{});
    }
    return .{
        .distinct = distinct,
        .items = items,
        .from = from,
        .where_expr = where_expr,
        .group_by = group_by,
        .having = having,
        .values_rows = null,
    };
}

//
// Reads a comma-joined list of expressions. The caller frees it with expr_list_deinit.
//
pub fn parse_expr_list(parser: *Parser) Error![]*Expr {
    assert(parser.position < parser.tokens.len);
    assert(parser.tokens.len > 0);
    const allocator = parser.database.allocator;
    var list: std.ArrayList(*Expr) = .empty;
    errdefer {
        for (list.items) |expr| {
            expr_deinit(allocator, expr);
        }
        list.deinit(allocator);
    }
    while (true) {
        const expr = try parse_expr(parser);
        errdefer expr_deinit(allocator, expr);
        try list.append(allocator, expr);
        if (!parser_eat_symbol(parser, ",")) {
            break;
        }
    }
    return list.toOwnedSlice(allocator);
}

//
// Reads result columns for a select or returning clause: expressions with optional aliases,
// keeping the source text of each expression to name its column. The caller frees the list
// with result_columns_deinit.
//
pub fn parse_result_columns(parser: *Parser) Error![]ResultColumn {
    assert(parser.position < parser.tokens.len);
    assert(parser.tokens.len > 0);
    const allocator = parser.database.allocator;
    var columns: std.ArrayList(ResultColumn) = .empty;
    errdefer {
        for (columns.items) |column| {
            expr_deinit(allocator, column.expr);
            if (column.alias) |alias| {
                allocator.free(alias);
            }
            allocator.free(column.source_text);
        }
        columns.deinit(allocator);
    }
    while (true) {
        const start_token = parser_peek(parser);
        const start = start_token.start;
        const expr = try parse_expr(parser);
        errdefer expr_deinit(allocator, expr);
        const end = parser.tokens[parser.position - 1].end;
        const source_text = try allocator.dupe(u8, parser.sql[start..end]);
        errdefer allocator.free(source_text);
        var alias: ?[]u8 = null;
        if (expr.* != .star) {
            alias = try parser_parse_alias(parser);
        }
        errdefer if (alias) |alias_text| allocator.free(alias_text);
        try columns.append(allocator, .{
            .expr = expr,
            .alias = alias,
            .source_text = source_text,
        });
        if (!parser_eat_symbol(parser, ",")) {
            break;
        }
    }
    return columns.toOwnedSlice(allocator);
}

//
// Reads a from clause: join chains joined by commas, where a comma binds looser than JOIN as
// it does in SQLite.
//
pub fn parse_from(parser: *Parser) Error!*FromNode {
    assert(parser.position < parser.tokens.len);
    assert(parser.tokens.len > 0);
    const allocator = parser.database.allocator;
    var left = try parse_join_chain(parser);
    errdefer from_deinit(allocator, left);
    while (parser_eat_symbol(parser, ",")) {
        const right = try parse_join_chain(parser);
        errdefer from_deinit(allocator, right);
        left = try make_join(allocator, left, right, .cross, null, null, false);
    }
    return left;
}

//
// Builds a join node over two from sources, taking ownership of both.
//
pub fn make_join(
    allocator: std.mem.Allocator,
    left: *FromNode,
    right: *FromNode,
    kind: JoinKind,
    on_expr: ?*Expr,
    using: ?[][]u8,
    natural: bool,
) Error!*FromNode {
    assert(@sizeOf(JoinNode) > 0);
    assert(@sizeOf(FromNode) > 0);
    const join = try allocator.create(JoinNode);
    errdefer allocator.destroy(join);
    join.* = .{
        .left = left,
        .right = right,
        .kind = kind,
        .on_expr = on_expr,
        .using = using,
        .natural = natural,
    };
    const node = try allocator.create(FromNode);
    node.* = .{ .join = join };
    return node;
}

//
// Reads a chain of joined sources: one source, then any number of join operators with their
// right source and ON or USING tail.
//
pub fn parse_join_chain(parser: *Parser) Error!*FromNode {
    assert(parser.position < parser.tokens.len);
    assert(parser.tokens.len > 0);
    const allocator = parser.database.allocator;
    var left = try parse_from_primary(parser);
    errdefer from_deinit(allocator, left);
    while (true) {
        var kind: ?JoinKind = null;
        var natural = false;
        if (parser_eat_keyword(parser, "NATURAL")) {
            natural = true;
            kind = .inner;
            if (parser_eat_keyword(parser, "LEFT")) {
                _ = parser_eat_keyword(parser, "OUTER");
                kind = .left;
            } else {
                if (parser_eat_keyword(parser, "RIGHT")) {
                    _ = parser_eat_keyword(parser, "OUTER");
                    kind = .right;
                } else {
                    if (parser_eat_keyword(parser, "FULL")) {
                        _ = parser_eat_keyword(parser, "OUTER");
                        kind = .full;
                    }
                }
            }
            try parser_expect_keyword(parser, "JOIN");
        } else {
            if (parser_eat_keyword(parser, "JOIN")) {
                kind = .inner;
            } else {
                if (parser_eat_keyword(parser, "INNER")) {
                    try parser_expect_keyword(parser, "JOIN");
                    kind = .inner;
                } else {
                    if (parser_eat_keyword(parser, "CROSS")) {
                        try parser_expect_keyword(parser, "JOIN");
                        kind = .cross;
                    } else {
                        if (parser_eat_keyword(parser, "LEFT")) {
                            _ = parser_eat_keyword(parser, "OUTER");
                            try parser_expect_keyword(parser, "JOIN");
                            kind = .left;
                        } else {
                            if (parser_eat_keyword(parser, "RIGHT")) {
                                _ = parser_eat_keyword(parser, "OUTER");
                                try parser_expect_keyword(parser, "JOIN");
                                kind = .right;
                            } else {
                                if (parser_eat_keyword(parser, "FULL")) {
                                    _ = parser_eat_keyword(parser, "OUTER");
                                    try parser_expect_keyword(parser, "JOIN");
                                    kind = .full;
                                }
                            }
                        }
                    }
                }
            }
        }
        const chosen = kind orelse break;
        const right = try parse_from_primary(parser);
        errdefer from_deinit(allocator, right);
        var on_expr: ?*Expr = null;
        var using: ?[][]u8 = null;
        if (parser_eat_keyword(parser, "ON")) {
            on_expr = try parse_expr(parser);
        } else {
            if (parser_eat_keyword(parser, "USING")) {
                try parser_expect_symbol(parser, "(");
                using = try parse_name_list(parser);
                try parser_expect_symbol(parser, ")");
            }
        }
        errdefer if (on_expr) |expr| expr_deinit(allocator, expr);
        errdefer if (using) |list| string_list_deinit(allocator, list);
        left = try make_join(allocator, left, right, chosen, on_expr, using, natural);
    }
    return left;
}

//
// Reads one from-clause source: a parenthesised select or from clause, a table with an
// optional schema and alias, or a table-valued call with argument expressions.
//
pub fn parse_from_primary(parser: *Parser) Error!*FromNode {
    assert(parser.position < parser.tokens.len);
    assert(parser.tokens.len > 0);
    const allocator = parser.database.allocator;
    if (parser_eat_symbol(parser, "(")) {
        if (parser_at_keyword(parser, "SELECT") or parser_at_keyword(parser, "WITH") or
            parser_at_keyword(parser, "VALUES"))
        {
            const select = try parse_select(parser);
            errdefer select_deinit(allocator, select);
            try parser_expect_symbol(parser, ")");
            const alias = try parser_parse_alias(parser);
            errdefer if (alias) |name| allocator.free(name);
            const node = try allocator.create(FromNode);
            node.* = .{
                .subquery = .{
                    .select = select,
                    .alias = alias,
                },
            };
            return node;
        }
        const inner = try parse_from(parser);
        errdefer from_deinit(allocator, inner);
        try parser_expect_symbol(parser, ")");
        return inner;
    }
    var schema: ?[]u8 = null;
    var name = try parser_parse_name(parser);
    errdefer allocator.free(name);
    if (parser_eat_symbol(parser, ".")) {
        schema = name;
        name = try parser_parse_name(parser);
    }
    errdefer if (schema) |schema_name| allocator.free(schema_name);
    var args: ?[]*Expr = null;
    if (parser_eat_symbol(parser, "(")) {
        if (parser_eat_symbol(parser, ")")) {
            args = try allocator.alloc(*Expr, 0);
        } else {
            args = try parse_expr_list(parser);
            try parser_expect_symbol(parser, ")");
        }
    }
    errdefer if (args) |arg_list| expr_list_deinit(allocator, arg_list);
    const alias = try parser_parse_alias(parser);
    errdefer if (alias) |alias_name| allocator.free(alias_name);
    const node = try allocator.create(FromNode);
    node.* = .{
        .table = .{
            .schema = schema,
            .name = name,
            .alias = alias,
            .args = args,
        },
    };
    return node;
}

//
// Frees common table expressions and everything they own.
//
pub fn ctes_deinit(allocator: std.mem.Allocator, ctes: []Cte) void {
    assert(ctes.len < 1000000);
    assert(@sizeOf(Cte) > 0);
    for (ctes) |cte| {
        allocator.free(cte.name);
        if (cte.columns) |columns| {
            string_list_deinit(allocator, columns);
        }
        select_deinit(allocator, cte.select);
    }
    allocator.free(ctes);
}

//
// A qualified object name: an optional schema and the object name, both owned.
//
pub const QualifiedName = struct {
    schema: ?[]u8,
    name: []u8,
};

//
// Reads a possibly schema-qualified name and returns both parts owned.
//
pub fn parse_qualified_name(parser: *Parser) Error!QualifiedName {
    assert(parser.position < parser.tokens.len);
    assert(parser.tokens.len > 0);
    var schema: ?[]u8 = null;
    var name = try parser_parse_name(parser);
    errdefer parser.database.allocator.free(name);
    if (parser_eat_symbol(parser, ".")) {
        schema = name;
        name = try parser_parse_name(parser);
    }
    errdefer if (schema) |schema_name| parser.database.allocator.free(schema_name);
    return .{
        .schema = schema,
        .name = name,
    };
}

//
// Reads the WITH clause that stands before a statement kind other than select, by scanning
// the clause tokens once to find where it ends and then parsing the clause through a select
// built around it. The returned expressions are owned by the caller.
//
pub fn parse_leading_ctes(parser: *Parser, recursive_out: *bool) Error![]Cte {
    assert(parser.position < parser.tokens.len);
    assert(parser.tokens.len > 0);
    const allocator = parser.database.allocator;
    recursive_out.* = false;
    if (!parser_at_keyword(parser, "WITH")) {
        return allocator.alloc(Cte, 0);
    }
    var depth: usize = 0;
    var scan = parser.position;
    var clause_end: usize = 0;
    while (scan < parser.tokens.len) : (scan += 1) {
        const token = &parser.tokens[scan];
        if (token.kind == .end) {
            break;
        }
        if (token.kind == .symbol and std.mem.eql(u8, token.text, "(")) {
            depth += 1;
        }
        if (token.kind == .symbol and std.mem.eql(u8, token.text, ")")) {
            depth -= 1;
            if (depth == 0) {
                const next = &parser.tokens[@min(scan + 1, parser.tokens.len - 1)];
                if (!(next.kind == .symbol and std.mem.eql(u8, next.text, ","))) {
                    clause_end = scan + 1;
                    break;
                }
            }
        }
    }
    if (clause_end == 0) {
        return parser_syntax_error(parser);
    }
    const saved_position = parser.position;
    const clause_sql_start = parser.tokens[saved_position].start;
    const clause_sql_end = parser.tokens[clause_end - 1].end;
    const wrapped = try std.fmt.allocPrint(allocator, "{s} SELECT 1", .{
        parser.sql[clause_sql_start..clause_sql_end],
    });
    defer allocator.free(wrapped);
    const wrapped_tokens = try tokenize(parser.database, wrapped);
    defer tokens_deinit(allocator, wrapped_tokens);
    var sub_parser = Parser{
        .database = parser.database,
        .sql = wrapped,
        .tokens = wrapped_tokens,
        .position = 0,
        .param_names = .empty,
        .param_occurrences = .empty,
        .statement_start = 0,
    };
    const select = parse_select(&sub_parser) catch |err| {
        free_parser_params(&sub_parser);
        return err;
    };
    free_parser_params(&sub_parser);
    recursive_out.* = select.recursive;
    const ctes = select.ctes;
    select.ctes = try allocator.alloc(Cte, 0);
    select_deinit(allocator, select);
    parser.position = clause_end;
    return ctes;
}

//
// Frees the parameter records a parser collected without a statement taking them, which the
// wrapped WITH clause parse and error paths use.
//
pub fn free_parser_params(parser: *Parser) void {
    assert(parser.position <= parser.tokens.len);
    assert(parser.tokens.len > 0);
    for (parser.param_names.items) |name| {
        if (name) |param_name| {
            parser.database.allocator.free(param_name);
        }
    }
    parser.param_names.deinit(parser.database.allocator);
    parser.param_occurrences.deinit(parser.database.allocator);
    parser.param_names = .empty;
    parser.param_occurrences = .empty;
}

//
// Reads an optional OR conflict clause after INSERT or UPDATE and returns the mode, with the
// given default when no clause stands there.
//
pub fn parse_conflict_mode(parser: *Parser, default_mode: ConflictMode) Error!ConflictMode {
    assert(parser.position < parser.tokens.len);
    assert(parser.tokens.len > 0);
    if (!parser_eat_keyword(parser, "OR")) {
        return default_mode;
    }
    if (parser_eat_keyword(parser, "ABORT")) {
        return .abort;
    }
    if (parser_eat_keyword(parser, "FAIL")) {
        return .fail;
    }
    if (parser_eat_keyword(parser, "IGNORE")) {
        return .ignore;
    }
    if (parser_eat_keyword(parser, "REPLACE")) {
        return .replace;
    }
    if (parser_eat_keyword(parser, "ROLLBACK")) {
        return .rollback;
    }
    return parser_syntax_error(parser);
}

//
// Reads SET assignments for an update or upsert: column names with value expressions joined
// by commas. The caller frees them with set_clauses_deinit.
//
pub fn parse_set_clauses(parser: *Parser) Error![]SetClause {
    assert(parser.position < parser.tokens.len);
    assert(parser.tokens.len > 0);
    const allocator = parser.database.allocator;
    var sets: std.ArrayList(SetClause) = .empty;
    errdefer {
        for (sets.items) |set_clause| {
            allocator.free(set_clause.column);
            expr_deinit(allocator, set_clause.expr);
        }
        sets.deinit(allocator);
    }
    while (true) {
        if (parser_at_symbol(parser, "(")) {
            return fail(parser.database, 1, "row value misused", .{});
        }
        const column = try parser_parse_name(parser);
        errdefer allocator.free(column);
        try parser_expect_symbol(parser, "=");
        const expr = try parse_expr(parser);
        errdefer expr_deinit(allocator, expr);
        try sets.append(allocator, .{
            .column = column,
            .expr = expr,
        });
        if (!parser_eat_symbol(parser, ",")) {
            break;
        }
    }
    return sets.toOwnedSlice(allocator);
}

//
// Reads an optional RETURNING clause and returns its columns, or null when there is none.
//
pub fn parse_returning(parser: *Parser) Error!?[]ResultColumn {
    assert(parser.position < parser.tokens.len);
    assert(parser.tokens.len > 0);
    if (!parser_eat_keyword(parser, "RETURNING")) {
        return null;
    }
    return try parse_result_columns(parser);
}

//
// Reads an optional ORDER BY and LIMIT tail for an update or delete into the out parameters.
//
pub fn parse_order_limit_tail(
    parser: *Parser,
    order_by_out: *[]OrderTerm,
    limit_out: *?*Expr,
    offset_out: *?*Expr,
) Error!void {
    assert(parser.position < parser.tokens.len);
    assert(parser.tokens.len > 0);
    const allocator = parser.database.allocator;
    order_by_out.* = try allocator.alloc(OrderTerm, 0);
    limit_out.* = null;
    offset_out.* = null;
    if (parser_eat_keyword(parser, "ORDER")) {
        try parser_expect_keyword(parser, "BY");
        allocator.free(order_by_out.*);
        order_by_out.* = try parse_order_terms(parser);
    }
    if (parser_eat_keyword(parser, "LIMIT")) {
        limit_out.* = try parse_expr(parser);
        if (parser_eat_keyword(parser, "OFFSET")) {
            offset_out.* = try parse_expr(parser);
        } else {
            if (parser_eat_symbol(parser, ",")) {
                offset_out.* = limit_out.*;
                limit_out.* = try parse_expr(parser);
            }
        }
    }
}

//
// Reads an insert or replace statement after its keyword, with the conflict mode the keyword
// and any OR clause give.
//
pub fn parse_insert_statement(
    parser: *Parser,
    ctes: []Cte,
    recursive: bool,
    replace_keyword: bool,
) Error!StmtKind {
    assert(parser.position < parser.tokens.len);
    assert(parser.tokens.len > 0);
    const allocator = parser.database.allocator;
    errdefer ctes_deinit(allocator, ctes);
    var default_mode = ConflictMode.abort;
    if (replace_keyword) {
        default_mode = .replace;
    }
    const conflict = try parse_conflict_mode(parser, default_mode);
    _ = parser_eat_keyword(parser, "INTO");
    const qualified = try parse_qualified_name(parser);
    errdefer allocator.free(qualified.name);
    errdefer if (qualified.schema) |schema| allocator.free(schema);
    var alias: ?[]u8 = null;
    if (parser_at_keyword(parser, "AS")) {
        alias = try parser_parse_alias(parser);
    }
    errdefer if (alias) |name| allocator.free(name);
    var columns: ?[][]u8 = null;
    if (parser_eat_symbol(parser, "(")) {
        columns = try parse_name_list(parser);
        try parser_expect_symbol(parser, ")");
    }
    errdefer if (columns) |list| string_list_deinit(allocator, list);
    var source: InsertSource = undefined;
    if (parser_eat_keyword(parser, "DEFAULT")) {
        try parser_expect_keyword(parser, "VALUES");
        source = .default_values;
    } else {
        if (parser_at_keyword(parser, "VALUES")) {
            const core = try parse_select_core(parser);
            var core_copy = core;
            defer {
                result_columns_deinit(allocator, core_copy.items);
                expr_list_deinit(allocator, core_copy.group_by);
            }
            source = .{ .values = core_copy.values_rows.? };
            core_copy.values_rows = null;
        } else {
            source = .{ .select = try parse_select(parser) };
        }
    }
    errdefer switch (source) {
        .values => |rows| expr_rows_deinit(allocator, rows),
        .select => |select| select_deinit(allocator, select),
        .default_values => {},
    };
    var upsert: ?Upsert = null;
    if (parser_eat_keyword(parser, "ON")) {
        try parser_expect_keyword(parser, "CONFLICT");
        var target: ?[][]u8 = null;
        var target_where: ?*Expr = null;
        if (parser_eat_symbol(parser, "(")) {
            target = try parse_indexed_column_names(parser);
            try parser_expect_symbol(parser, ")");
            if (parser_eat_keyword(parser, "WHERE")) {
                target_where = try parse_expr(parser);
            }
        }
        errdefer if (target) |list| string_list_deinit(allocator, list);
        errdefer if (target_where) |expr| expr_deinit(allocator, expr);
        try parser_expect_keyword(parser, "DO");
        if (parser_eat_keyword(parser, "NOTHING")) {
            upsert = .{
                .target = target,
                .target_where = target_where,
                .update = false,
                .sets = try allocator.alloc(SetClause, 0),
                .where_expr = null,
            };
        } else {
            try parser_expect_keyword(parser, "UPDATE");
            try parser_expect_keyword(parser, "SET");
            const sets = try parse_set_clauses(parser);
            errdefer set_clauses_deinit(allocator, sets);
            var where_expr: ?*Expr = null;
            if (parser_eat_keyword(parser, "WHERE")) {
                where_expr = try parse_expr(parser);
            }
            upsert = .{
                .target = target,
                .target_where = target_where,
                .update = true,
                .sets = sets,
                .where_expr = where_expr,
            };
        }
    }
    errdefer if (upsert) |*clause| upsert_deinit(allocator, clause);
    const returning = try parse_returning(parser);
    errdefer if (returning) |columns_list| result_columns_deinit(allocator, columns_list);
    return .{
        .insert = .{
            .ctes = ctes,
            .recursive = recursive,
            .conflict = conflict,
            .schema = qualified.schema,
            .name = qualified.name,
            .alias = alias,
            .columns = columns,
            .source = source,
            .upsert = upsert,
            .returning = returning,
        },
    };
}

//
// Reads the column names inside an upsert conflict target, dropping any collation or
// direction words, which the arbiter match does not need beyond the names.
//
pub fn parse_indexed_column_names(parser: *Parser) Error![][]u8 {
    assert(parser.position < parser.tokens.len);
    assert(parser.tokens.len > 0);
    const allocator = parser.database.allocator;
    var names: std.ArrayList([]u8) = .empty;
    errdefer {
        for (names.items) |name| {
            allocator.free(name);
        }
        names.deinit(allocator);
    }
    while (true) {
        const expr = try parse_expr(parser);
        defer expr_deinit(allocator, expr);
        var name: []u8 = undefined;
        if (expr.* == .column) {
            name = try allocator.dupe(u8, expr.column.name);
        } else {
            if (expr.* == .collate and expr.collate.operand.* == .column) {
                name = try allocator.dupe(u8, expr.collate.operand.column.name);
            } else {
                return fail(parser.database, 1, "unsupported ON CONFLICT clause", .{});
            }
        }
        errdefer allocator.free(name);
        try names.append(allocator, name);
        _ = parser_eat_keyword(parser, "ASC");
        _ = parser_eat_keyword(parser, "DESC");
        if (!parser_eat_symbol(parser, ",")) {
            break;
        }
    }
    return names.toOwnedSlice(allocator);
}

//
// Reads an update statement after its keyword.
//
pub fn parse_update_statement(
    parser: *Parser,
    ctes: []Cte,
    recursive: bool,
) Error!StmtKind {
    assert(parser.position < parser.tokens.len);
    assert(parser.tokens.len > 0);
    const allocator = parser.database.allocator;
    errdefer ctes_deinit(allocator, ctes);
    const conflict = try parse_conflict_mode(parser, .abort);
    const qualified = try parse_qualified_name(parser);
    errdefer allocator.free(qualified.name);
    errdefer if (qualified.schema) |schema| allocator.free(schema);
    const alias = try parser_parse_alias(parser);
    errdefer if (alias) |name| allocator.free(name);
    try parser_expect_keyword(parser, "SET");
    const sets = try parse_set_clauses(parser);
    errdefer set_clauses_deinit(allocator, sets);
    var from: ?*FromNode = null;
    if (parser_eat_keyword(parser, "FROM")) {
        from = try parse_from(parser);
    }
    errdefer if (from) |node| from_deinit(allocator, node);
    var where_expr: ?*Expr = null;
    if (parser_eat_keyword(parser, "WHERE")) {
        where_expr = try parse_expr(parser);
    }
    errdefer if (where_expr) |expr| expr_deinit(allocator, expr);
    const returning = try parse_returning(parser);
    errdefer if (returning) |columns| result_columns_deinit(allocator, columns);
    var order_by: []OrderTerm = undefined;
    var limit: ?*Expr = null;
    var offset: ?*Expr = null;
    try parse_order_limit_tail(parser, &order_by, &limit, &offset);
    errdefer order_terms_deinit(allocator, order_by);
    errdefer if (limit) |expr| expr_deinit(allocator, expr);
    errdefer if (offset) |expr| expr_deinit(allocator, expr);
    return .{
        .update = .{
            .ctes = ctes,
            .recursive = recursive,
            .conflict = conflict,
            .schema = qualified.schema,
            .name = qualified.name,
            .alias = alias,
            .sets = sets,
            .from = from,
            .where_expr = where_expr,
            .returning = returning,
            .order_by = order_by,
            .limit = limit,
            .offset = offset,
        },
    };
}

//
// Reads a delete statement after its keyword.
//
pub fn parse_delete_statement(
    parser: *Parser,
    ctes: []Cte,
    recursive: bool,
) Error!StmtKind {
    assert(parser.position < parser.tokens.len);
    assert(parser.tokens.len > 0);
    const allocator = parser.database.allocator;
    errdefer ctes_deinit(allocator, ctes);
    _ = parser_eat_keyword(parser, "FROM");
    const qualified = try parse_qualified_name(parser);
    errdefer allocator.free(qualified.name);
    errdefer if (qualified.schema) |schema| allocator.free(schema);
    const alias = try parser_parse_alias(parser);
    errdefer if (alias) |name| allocator.free(name);
    var where_expr: ?*Expr = null;
    if (parser_eat_keyword(parser, "WHERE")) {
        where_expr = try parse_expr(parser);
    }
    errdefer if (where_expr) |expr| expr_deinit(allocator, expr);
    const returning = try parse_returning(parser);
    errdefer if (returning) |columns| result_columns_deinit(allocator, columns);
    var order_by: []OrderTerm = undefined;
    var limit: ?*Expr = null;
    var offset: ?*Expr = null;
    try parse_order_limit_tail(parser, &order_by, &limit, &offset);
    errdefer order_terms_deinit(allocator, order_by);
    errdefer if (limit) |expr| expr_deinit(allocator, expr);
    errdefer if (offset) |expr| expr_deinit(allocator, expr);
    return .{
        .delete = .{
            .ctes = ctes,
            .recursive = recursive,
            .schema = qualified.schema,
            .name = qualified.name,
            .alias = alias,
            .where_expr = where_expr,
            .returning = returning,
            .order_by = order_by,
            .limit = limit,
            .offset = offset,
        },
    };
}

//
// Builds the schema SQL text for a create statement from its source span, removing the spans
// SQLite drops when it stores the statement, such as IF NOT EXISTS and a schema qualifier,
// and collapsing the gap each removal leaves to one space. The caller frees the result.
//
pub fn normalized_create_sql(
    parser: *Parser,
    start: usize,
    end: usize,
    removals: []const [2]usize,
) Error![]u8 {
    assert(start < end);
    assert(end <= parser.sql.len);
    const allocator = parser.database.allocator;
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    var cursor = start;
    for (removals) |removal| {
        if (removal[0] < cursor or removal[1] > end) {
            continue;
        }
        try out.appendSlice(allocator, parser.sql[cursor..removal[0]]);
        cursor = removal[1];
        while (cursor < end and is_space_byte(parser.sql[cursor])) {
            cursor += 1;
        }
        if (out.items.len > 0 and cursor < end) {
            if (out.items[out.items.len - 1] != ' ' and parser.sql[cursor] != '(' and
                parser.sql[cursor] != ',')
            {
                try out.append(allocator, ' ');
            }
        }
    }
    try out.appendSlice(allocator, parser.sql[cursor..end]);
    const trimmed = std.mem.trim(u8, out.items, " \t\r\n");
    const result = try allocator.dupe(u8, trimmed);
    out.deinit(allocator);
    return result;
}

//
// Reads a foreign key action after ON DELETE or ON UPDATE.
//
pub fn parse_foreign_action(parser: *Parser) Error!ForeignAction {
    assert(parser.position < parser.tokens.len);
    assert(parser.tokens.len > 0);
    if (parser_eat_keyword(parser, "CASCADE")) {
        return .cascade;
    }
    if (parser_eat_keyword(parser, "RESTRICT")) {
        return .restrict;
    }
    if (parser_eat_keyword(parser, "SET")) {
        if (parser_eat_keyword(parser, "NULL")) {
            return .set_null;
        }
        try parser_expect_keyword(parser, "DEFAULT");
        return .set_default;
    }
    try parser_expect_keyword(parser, "NO");
    try parser_expect_keyword(parser, "ACTION");
    return .no_action;
}

//
// Reads the tail of a REFERENCES clause after the keyword, given the child columns, and
// returns the foreign key it describes with owned names.
//
pub fn parse_references_tail(
    parser: *Parser,
    columns: [][]u8,
) Error!ForeignKey {
    assert(parser.position < parser.tokens.len);
    assert(parser.tokens.len > 0);
    const allocator = parser.database.allocator;
    errdefer string_list_deinit(allocator, columns);
    const ref_table = try parser_parse_name(parser);
    errdefer allocator.free(ref_table);
    var ref_columns: [][]u8 = try allocator.alloc([]u8, 0);
    if (parser_eat_symbol(parser, "(")) {
        allocator.free(ref_columns);
        ref_columns = try parse_name_list(parser);
        try parser_expect_symbol(parser, ")");
    }
    errdefer string_list_deinit(allocator, ref_columns);
    var on_delete = ForeignAction.no_action;
    var on_update = ForeignAction.no_action;
    while (true) {
        if (parser_eat_keyword(parser, "ON")) {
            if (parser_eat_keyword(parser, "DELETE")) {
                on_delete = try parse_foreign_action(parser);
            } else {
                try parser_expect_keyword(parser, "UPDATE");
                on_update = try parse_foreign_action(parser);
            }
            continue;
        }
        if (parser_eat_keyword(parser, "MATCH")) {
            const match_name = try parser_parse_any_name(parser);
            allocator.free(match_name);
            continue;
        }
        if (parser_eat_keyword(parser, "DEFERRABLE")) {
            if (parser_eat_keyword(parser, "INITIALLY")) {
                if (!parser_eat_keyword(parser, "DEFERRED")) {
                    try parser_expect_keyword(parser, "IMMEDIATE");
                }
            }
            continue;
        }
        if (parser_eat_keyword(parser, "NOT")) {
            try parser_expect_keyword(parser, "DEFERRABLE");
            if (parser_eat_keyword(parser, "INITIALLY")) {
                if (!parser_eat_keyword(parser, "DEFERRED")) {
                    try parser_expect_keyword(parser, "IMMEDIATE");
                }
            }
            continue;
        }
        break;
    }
    return .{
        .columns = columns,
        .ref_table = ref_table,
        .ref_columns = ref_columns,
        .on_delete = on_delete,
        .on_update = on_update,
    };
}

//
// The pieces a column definition parse gathers beyond the column itself: check constraints
// and foreign keys that belong to the table, which the caller appends to its lists.
//
pub const ColumnExtras = struct {
    checks: std.ArrayList(Check),
    foreign_keys: std.ArrayList(ForeignKey),
};

//
// Frees the check and foreign key lists a column parse gathered, for error paths.
//
pub fn column_extras_deinit(allocator: std.mem.Allocator, extras: *ColumnExtras) void {
    assert(@sizeOf(ColumnExtras) > 0);
    assert(extras.checks.items.len < 1000000);
    for (extras.checks.items) |check| {
        if (check.name) |name| {
            allocator.free(name);
        }
        expr_deinit(allocator, check.expr);
        allocator.free(check.text);
    }
    extras.checks.deinit(allocator);
    for (extras.foreign_keys.items) |foreign_key| {
        string_list_deinit(allocator, foreign_key.columns);
        allocator.free(foreign_key.ref_table);
        string_list_deinit(allocator, foreign_key.ref_columns);
    }
    extras.foreign_keys.deinit(allocator);
}

//
// Reads one column definition: the name, the declared type and the constraint tail. Check
// and reference constraints go to the extras lists; the rest land on the column returned.
//
pub fn parse_column_definition(parser: *Parser, extras: *ColumnExtras) Error!Column {
    assert(parser.position < parser.tokens.len);
    assert(parser.tokens.len > 0);
    const allocator = parser.database.allocator;
    const name = try parser_parse_name(parser);
    errdefer allocator.free(name);
    const type_text = try parse_type_name(parser);
    defer allocator.free(type_text);
    var type_name: ?[]u8 = null;
    if (type_text.len > 0) {
        type_name = try allocator.dupe(u8, type_text);
    }
    errdefer if (type_name) |text| allocator.free(text);
    var column = Column{
        .name = name,
        .type_name = type_name,
        .affinity = affinity_of_type(type_name),
        .not_null = false,
        .unique = false,
        .primary_key = 0,
        .autoincrement = false,
        .default_expr = null,
        .default_text = null,
        .collation = try allocator.dupe(u8, "BINARY"),
        .generated_expr = null,
        .generated_stored = false,
        .hidden = false,
    };
    errdefer {
        if (column.default_expr) |expr| {
            expr_deinit(allocator, expr);
        }
        if (column.default_text) |text| {
            allocator.free(text);
        }
        allocator.free(column.collation);
        if (column.generated_expr) |expr| {
            expr_deinit(allocator, expr);
        }
    }
    var constraint_name: ?[]u8 = null;
    defer if (constraint_name) |text| allocator.free(text);
    while (true) {
        if (parser_eat_keyword(parser, "CONSTRAINT")) {
            if (constraint_name) |text| {
                allocator.free(text);
            }
            constraint_name = try parser_parse_name(parser);
            continue;
        }
        if (parser_eat_keyword(parser, "PRIMARY")) {
            try parser_expect_keyword(parser, "KEY");
            column.primary_key = 1;
            _ = parser_eat_keyword(parser, "ASC");
            _ = parser_eat_keyword(parser, "DESC");
            try parse_on_conflict_tail(parser);
            if (parser_eat_keyword(parser, "AUTOINCREMENT")) {
                column.autoincrement = true;
            }
            continue;
        }
        if (parser_eat_keyword(parser, "NOT")) {
            try parser_expect_keyword(parser, "NULL");
            column.not_null = true;
            try parse_on_conflict_tail(parser);
            continue;
        }
        if (parser_eat_keyword(parser, "NULL")) {
            try parse_on_conflict_tail(parser);
            continue;
        }
        if (parser_eat_keyword(parser, "UNIQUE")) {
            column.unique = true;
            try parse_on_conflict_tail(parser);
            continue;
        }
        if (parser_eat_keyword(parser, "CHECK")) {
            const start = parser_peek(parser).start;
            try parser_expect_symbol(parser, "(");
            const expr = try parse_expr(parser);
            errdefer expr_deinit(allocator, expr);
            const end = parser.tokens[parser.position - 1].end;
            try parser_expect_symbol(parser, ")");
            const text = try allocator.dupe(u8, parser.sql[start + 1 .. end]);
            errdefer allocator.free(text);
            var check_name: ?[]u8 = null;
            if (constraint_name) |text_name| {
                check_name = try allocator.dupe(u8, text_name);
            }
            try extras.checks.append(allocator, .{
                .name = check_name,
                .expr = expr,
                .text = text,
            });
            try parse_on_conflict_tail(parser);
            continue;
        }
        if (parser_eat_keyword(parser, "DEFAULT")) {
            try parse_default_tail(parser, &column);
            continue;
        }
        if (parser_eat_keyword(parser, "COLLATE")) {
            const collation = try parser_parse_any_name(parser);
            allocator.free(column.collation);
            column.collation = collation;
            continue;
        }
        if (parser_eat_keyword(parser, "REFERENCES")) {
            const columns = try allocator.alloc([]u8, 1);
            columns[0] = try allocator.dupe(u8, column.name);
            const foreign_key = try parse_references_tail(parser, columns);
            try extras.foreign_keys.append(allocator, foreign_key);
            continue;
        }
        if (parser_eat_keyword(parser, "GENERATED")) {
            _ = parser_eat_keyword(parser, "ALWAYS");
            try parser_expect_keyword(parser, "AS");
            try parse_generated_tail(parser, &column);
            continue;
        }
        if (parser_at_keyword(parser, "AS")) {
            _ = parser_advance(parser);
            try parse_generated_tail(parser, &column);
            continue;
        }
        if (parser_eat_keyword(parser, "HIDDEN")) {
            column.hidden = true;
            continue;
        }
        break;
    }
    return column;
}

//
// Reads an optional ON CONFLICT clause after a constraint, discarding the mode, which the
// constraint checks here do not apply per constraint.
//
pub fn parse_on_conflict_tail(parser: *Parser) Error!void {
    assert(parser.position < parser.tokens.len);
    assert(parser.tokens.len > 0);
    if (parser_eat_keyword(parser, "ON")) {
        try parser_expect_keyword(parser, "CONFLICT");
        _ = try parse_conflict_mode_word(parser);
    }
}

//
// Reads one conflict mode word and returns it.
//
pub fn parse_conflict_mode_word(parser: *Parser) Error!ConflictMode {
    assert(parser.position < parser.tokens.len);
    assert(parser.tokens.len > 0);
    if (parser_eat_keyword(parser, "ABORT")) {
        return .abort;
    }
    if (parser_eat_keyword(parser, "FAIL")) {
        return .fail;
    }
    if (parser_eat_keyword(parser, "IGNORE")) {
        return .ignore;
    }
    if (parser_eat_keyword(parser, "REPLACE")) {
        return .replace;
    }
    if (parser_eat_keyword(parser, "ROLLBACK")) {
        return .rollback;
    }
    return parser_syntax_error(parser);
}

//
// Reads a DEFAULT tail after the keyword into the column: a parenthesised expression, a
// signed number, a literal or a current date or time keyword, keeping the source text for
// table_info.
//
pub fn parse_default_tail(parser: *Parser, column: *Column) Error!void {
    assert(parser.position < parser.tokens.len);
    assert(parser.tokens.len > 0);
    const allocator = parser.database.allocator;
    const start = parser_peek(parser).start;
    var expr: *Expr = undefined;
    if (parser_at_symbol(parser, "(")) {
        _ = parser_advance(parser);
        expr = try parse_expr(parser);
        errdefer expr_deinit(allocator, expr);
        try parser_expect_symbol(parser, ")");
    } else {
        if (parser_at_symbol(parser, "-") or parser_at_symbol(parser, "+")) {
            expr = try parse_unary_expr(parser);
        } else {
            expr = try parse_primary_expr(parser);
        }
    }
    errdefer expr_deinit(allocator, expr);
    const end = parser.tokens[parser.position - 1].end;
    if (column.default_expr) |old| {
        expr_deinit(allocator, old);
    }
    if (column.default_text) |old| {
        allocator.free(old);
    }
    column.default_expr = expr;
    column.default_text = try allocator.dupe(u8, parser.sql[start..end]);
    column.default_parenthesized = parser.sql[start] == '(';
}

//
// Returns a column's default text as table_info gives it: the text inside the parentheses
// of a parenthesised default, as SQLite keeps it, and the whole text otherwise.
//
pub fn table_info_default_text(column: *const Column) ?[]const u8 {
    const text = column.default_text orelse return null;
    if (column.default_parenthesized and text.len >= 2 and text[0] == '(' and
        text[text.len - 1] == ')')
    {
        return std.mem.trim(u8, text[1 .. text.len - 1], " \t\n\r");
    }
    return text;
}

//
// Reads a generated column tail after AS: the parenthesised expression and an optional
// STORED or VIRTUAL word, with virtual the default.
//
pub fn parse_generated_tail(parser: *Parser, column: *Column) Error!void {
    assert(parser.position < parser.tokens.len);
    assert(parser.tokens.len > 0);
    const allocator = parser.database.allocator;
    try parser_expect_symbol(parser, "(");
    const expr = try parse_expr(parser);
    errdefer expr_deinit(allocator, expr);
    try parser_expect_symbol(parser, ")");
    if (column.generated_expr) |old| {
        expr_deinit(allocator, old);
    }
    column.generated_expr = expr;
    column.generated_stored = false;
    if (parser_eat_keyword(parser, "STORED")) {
        column.generated_stored = true;
    } else {
        _ = parser_eat_keyword(parser, "VIRTUAL");
    }
}

//
// Reads the indexed columns of a primary key, unique constraint or index body inside its
// parentheses: names or expressions with optional collation and direction. For a table
// constraint the caller takes the names; expressions give a syntax error there through the
// names-only flag.
//
pub fn parse_indexed_columns(
    parser: *Parser,
    names_only: bool,
) Error![]IndexColumn {
    assert(parser.position < parser.tokens.len);
    assert(parser.tokens.len > 0);
    const allocator = parser.database.allocator;
    var columns: std.ArrayList(IndexColumn) = .empty;
    errdefer {
        for (columns.items) |column| {
            if (column.name) |name| {
                allocator.free(name);
            }
            if (column.expr) |expr| {
                expr_deinit(allocator, expr);
            }
            allocator.free(column.collation);
        }
        columns.deinit(allocator);
    }
    while (true) {
        const expr = try parse_expr(parser);
        var name: ?[]u8 = null;
        var stored_expr: ?*Expr = expr;
        var collation: []u8 = try allocator.dupe(u8, "BINARY");
        errdefer allocator.free(collation);
        if (expr.* == .collate) {
            allocator.free(collation);
            collation = try allocator.dupe(u8, expr.collate.collation);
        }
        const inner = unwrap_collate(expr);
        if (inner.* == .column and inner.column.table == null) {
            name = try allocator.dupe(u8, inner.column.name);
            expr_deinit(allocator, expr);
            stored_expr = null;
        } else {
            if (names_only) {
                expr_deinit(allocator, expr);
                return parser_syntax_error(parser);
            }
        }
        errdefer if (name) |column_name| allocator.free(column_name);
        errdefer if (stored_expr) |column_expr| expr_deinit(allocator, column_expr);
        var descending = false;
        if (parser_eat_keyword(parser, "DESC")) {
            descending = true;
        } else {
            _ = parser_eat_keyword(parser, "ASC");
        }
        _ = parser_eat_keyword(parser, "NULLS");
        _ = parser_eat_keyword(parser, "FIRST");
        _ = parser_eat_keyword(parser, "LAST");
        try columns.append(allocator, .{
            .name = name,
            .expr = stored_expr,
            .descending = descending,
            .collation = collation,
        });
        if (!parser_eat_symbol(parser, ",")) {
            break;
        }
    }
    return columns.toOwnedSlice(allocator);
}

//
// Returns the expression inside any collate wrappers, for reading the column a collated
// indexed entry names.
//
pub fn unwrap_collate(expr: *Expr) *Expr {
    assert(@sizeOf(Expr) > 0);
    assert(@alignOf(Expr) >= 1);
    var current = expr;
    while (current.* == .collate) {
        current = current.collate.operand;
    }
    return current;
}

//
// Frees indexed columns and everything they own.
//
pub fn index_columns_deinit(allocator: std.mem.Allocator, columns: []IndexColumn) void {
    assert(columns.len < 1000000);
    assert(@sizeOf(IndexColumn) > 0);
    for (columns) |column| {
        if (column.name) |name| {
            allocator.free(name);
        }
        if (column.expr) |expr| {
            expr_deinit(allocator, expr);
        }
        allocator.free(column.collation);
    }
    allocator.free(columns);
}

//
// Reads a create table statement after CREATE and any TEMP word, building the table
// definition with its schema SQL text. A table created as a select carries the select for
// execution to fill rows from.
//
pub fn parse_create_table(
    parser: *Parser,
    start: usize,
    temp: bool,
) Error!StmtKind {
    assert(parser.position < parser.tokens.len);
    assert(parser.tokens.len > 0);
    const allocator = parser.database.allocator;
    try parser_expect_keyword(parser, "TABLE");
    var removals: std.ArrayList([2]usize) = .empty;
    defer removals.deinit(allocator);
    var if_not_exists = false;
    if (parser_at_keyword(parser, "IF")) {
        const removal_start = parser_peek(parser).start;
        _ = parser_advance(parser);
        try parser_expect_keyword(parser, "NOT");
        try parser_expect_keyword(parser, "EXISTS");
        const removal_end = parser.tokens[parser.position - 1].end;
        try removals.append(allocator, .{ removal_start, removal_end });
        if_not_exists = true;
    }
    const name_start = parser_peek(parser).start;
    const qualified = try parse_qualified_name(parser);
    var qualified_name_owned = true;
    errdefer if (qualified_name_owned) allocator.free(qualified.name);
    var qualified_schema_owned = true;
    errdefer if (qualified_schema_owned) {
        if (qualified.schema) |schema| allocator.free(schema);
    };
    if (qualified.schema != null) {
        try removals.append(allocator, .{ name_start, name_start + qualified.schema.?.len + 1 });
    }
    var schema_name: []u8 = undefined;
    if (temp) {
        schema_name = try allocator.dupe(u8, "temp");
    } else {
        if (qualified.schema) |schema| {
            schema_name = try allocator.dupe(u8, schema);
        } else {
            schema_name = try allocator.dupe(u8, "main");
        }
    }
    var schema_name_owned = true;
    errdefer if (schema_name_owned) allocator.free(schema_name);
    const empty_columns = try allocator.alloc(Column, 0);
    var empty_owned = true;
    errdefer if (empty_owned) allocator.free(empty_columns);
    const empty_checks = try allocator.alloc(Check, 0);
    errdefer if (empty_owned) allocator.free(empty_checks);
    const empty_foreign_keys = try allocator.alloc(ForeignKey, 0);
    errdefer if (empty_owned) allocator.free(empty_foreign_keys);
    var table = Table{
        .name = qualified.name,
        .schema_name = schema_name,
        .sql = null,
        .columns = empty_columns,
        .checks = empty_checks,
        .foreign_keys = empty_foreign_keys,
        .rows = .empty,
        .without_rowid = false,
        .strict = false,
        .is_view = false,
        .view_select = null,
        .root_page = 0,
        .max_rowid = 0,
    };
    qualified_name_owned = false;
    schema_name_owned = false;
    empty_owned = false;
    errdefer table_deinit(allocator, &table);
    var as_select: ?*Select = null;
    errdefer if (as_select) |select| select_deinit(allocator, select);
    if (parser_eat_keyword(parser, "AS")) {
        as_select = try parse_select(parser);
    } else {
        try parser_expect_symbol(parser, "(");
        var columns: std.ArrayList(Column) = .empty;
        errdefer {
            for (columns.items) |*column| {
                column_deinit(allocator, column);
            }
            columns.deinit(allocator);
        }
        var extras = ColumnExtras{
            .checks = .empty,
            .foreign_keys = .empty,
        };
        errdefer column_extras_deinit(allocator, &extras);
        var primary_key_columns: ?[][]u8 = null;
        errdefer if (primary_key_columns) |list| string_list_deinit(allocator, list);
        var unique_sets: std.ArrayList([][]u8) = .empty;
        errdefer {
            for (unique_sets.items) |set| {
                string_list_deinit(allocator, set);
            }
            unique_sets.deinit(allocator);
        }
        while (true) {
            var constraint_name: ?[]u8 = null;
            defer if (constraint_name) |text| allocator.free(text);
            if (parser_eat_keyword(parser, "CONSTRAINT")) {
                constraint_name = try parser_parse_name(parser);
            }
            if (parser_at_keyword(parser, "PRIMARY") or parser_at_keyword(parser, "UNIQUE") or
                parser_at_keyword(parser, "CHECK") or parser_at_keyword(parser, "FOREIGN"))
            {
                if (parser_eat_keyword(parser, "PRIMARY")) {
                    try parser_expect_keyword(parser, "KEY");
                    try parser_expect_symbol(parser, "(");
                    const indexed = try parse_indexed_columns(parser, true);
                    defer index_columns_deinit(allocator, indexed);
                    try parser_expect_symbol(parser, ")");
                    try parse_on_conflict_tail(parser);
                    if (primary_key_columns != null) {
                        return fail(
                            parser.database,
                            1,
                            "table \"{s}\" has more than one primary key",
                            .{table.name},
                        );
                    }
                    primary_key_columns = try index_column_names(allocator, indexed);
                } else {
                    if (parser_eat_keyword(parser, "UNIQUE")) {
                        try parser_expect_symbol(parser, "(");
                        const indexed = try parse_indexed_columns(parser, true);
                        defer index_columns_deinit(allocator, indexed);
                        try parser_expect_symbol(parser, ")");
                        try parse_on_conflict_tail(parser);
                        try unique_sets.append(
                            allocator,
                            try index_column_names(allocator, indexed),
                        );
                    } else {
                        if (parser_eat_keyword(parser, "CHECK")) {
                            const check_start = parser_peek(parser).start;
                            try parser_expect_symbol(parser, "(");
                            const expr = try parse_expr(parser);
                            errdefer expr_deinit(allocator, expr);
                            const check_end = parser.tokens[parser.position - 1].end;
                            try parser_expect_symbol(parser, ")");
                            const text = try allocator.dupe(
                                u8,
                                parser.sql[check_start + 1 .. check_end],
                            );
                            errdefer allocator.free(text);
                            var check_name: ?[]u8 = null;
                            if (constraint_name) |text_name| {
                                check_name = try allocator.dupe(u8, text_name);
                            }
                            try extras.checks.append(allocator, .{
                                .name = check_name,
                                .expr = expr,
                                .text = text,
                            });
                            try parse_on_conflict_tail(parser);
                        } else {
                            try parser_expect_keyword(parser, "FOREIGN");
                            try parser_expect_keyword(parser, "KEY");
                            try parser_expect_symbol(parser, "(");
                            const key_columns = try parse_name_list(parser);
                            try parser_expect_symbol(parser, ")");
                            try parser_expect_keyword(parser, "REFERENCES");
                            const foreign_key = try parse_references_tail(parser, key_columns);
                            try extras.foreign_keys.append(allocator, foreign_key);
                        }
                    }
                }
            } else {
                if (constraint_name != null) {
                    return parser_syntax_error(parser);
                }
                var column = try parse_column_definition(parser, &extras);
                var column_owned = true;
                errdefer if (column_owned) column_deinit(allocator, &column);
                try columns.append(allocator, column);
                column_owned = false;
            }
            if (!parser_eat_symbol(parser, ",")) {
                break;
            }
        }
        try parser_expect_symbol(parser, ")");
        while (true) {
            if (parser_eat_keyword(parser, "WITHOUT")) {
                try parser_expect_keyword(parser, "ROWID");
                table.without_rowid = true;
            } else {
                if (parser_eat_keyword(parser, "STRICT")) {
                    table.strict = true;
                } else {
                    break;
                }
            }
            if (!parser_eat_symbol(parser, ",")) {
                break;
            }
        }
        if (primary_key_columns) |key_columns| {
            for (key_columns, 0..) |key_name, position| {
                var found = false;
                for (columns.items) |*column| {
                    if (std.ascii.eqlIgnoreCase(column.name, key_name)) {
                        column.primary_key = @intCast(position + 1);
                        found = true;
                    }
                }
                if (!found) {
                    return fail(parser.database, 1, "no such column: {s}", .{key_name});
                }
            }
            string_list_deinit(allocator, key_columns);
            primary_key_columns = null;
        }
        for (unique_sets.items) |set| {
            if (set.len == 1) {
                for (columns.items) |*column| {
                    if (std.ascii.eqlIgnoreCase(column.name, set[0])) {
                        column.unique = true;
                    }
                }
            } else {
                try extras.checks.append(allocator, try unique_set_check(
                    allocator,
                    table.name,
                    set,
                ));
            }
        }
        for (unique_sets.items) |set| {
            string_list_deinit(allocator, set);
        }
        unique_sets.deinit(allocator);
        unique_sets = .empty;
        allocator.free(table.columns);
        table.columns = try columns.toOwnedSlice(allocator);
        allocator.free(table.checks);
        table.checks = try extras.checks.toOwnedSlice(allocator);
        allocator.free(table.foreign_keys);
        table.foreign_keys = try extras.foreign_keys.toOwnedSlice(allocator);
    }
    const end = parser.tokens[parser.position - 1].end;
    table.sql = try normalized_create_sql(parser, start, end, removals.items);
    if (qualified.schema) |schema| {
        allocator.free(schema);
    }
    qualified_schema_owned = false;
    return .{
        .create_table = .{
            .table = table,
            .if_not_exists = if_not_exists,
            .as_select = as_select,
        },
    };
}

//
// Returns the names of indexed columns as an owned list, for a primary key or unique
// constraint written at table level.
//
pub fn index_column_names(
    allocator: std.mem.Allocator,
    columns: []const IndexColumn,
) Error![][]u8 {
    assert(columns.len > 0);
    assert(@sizeOf(IndexColumn) > 0);
    const names = try allocator.alloc([]u8, columns.len);
    var filled: usize = 0;
    errdefer {
        for (names[0..filled]) |name| {
            allocator.free(name);
        }
        allocator.free(names);
    }
    for (columns) |column| {
        names[filled] = try allocator.dupe(u8, column.name.?);
        filled += 1;
    }
    return names;
}

//
// Builds a marker check constraint that carries a multi-column unique set, since the table
// definition holds single-column uniqueness on the column itself. The marker expression is a
// literal and its text starts with the marker word the unique-set reader looks for, followed
// by the column names joined by commas.
//
pub fn unique_set_check(
    allocator: std.mem.Allocator,
    table_name: []const u8,
    set: []const []const u8,
) Error!Check {
    assert(set.len > 1);
    assert(table_name.len > 0);
    var text: std.ArrayList(u8) = .empty;
    errdefer text.deinit(allocator);
    try text.appendSlice(allocator, "\x01unique:");
    for (set, 0..) |name, index| {
        if (index > 0) {
            try text.append(allocator, ',');
        }
        try text.appendSlice(allocator, name);
    }
    const expr = try expr_new(allocator, .{ .literal = .{ .integer = 1 } });
    errdefer expr_deinit(allocator, expr);
    return .{
        .name = null,
        .expr = expr,
        .text = try text.toOwnedSlice(allocator),
    };
}

//
// Returns the unique column sets of a table beyond single columns, read from the marker
// checks a multi-column unique constraint leaves. Each set is a list of column indexes the
// caller frees, along with the outer list.
//
pub fn table_unique_sets(
    allocator: std.mem.Allocator,
    table: *const Table,
) Error![][]usize {
    assert(table.name.len > 0);
    assert(@sizeOf(Table) > 0);
    var sets: std.ArrayList([]usize) = .empty;
    errdefer {
        for (sets.items) |set| {
            allocator.free(set);
        }
        sets.deinit(allocator);
    }
    for (table.checks) |check| {
        if (!std.mem.startsWith(u8, check.text, "\x01unique:")) {
            continue;
        }
        const body = check.text["\x01unique:".len..];
        var indexes: std.ArrayList(usize) = .empty;
        errdefer indexes.deinit(allocator);
        var parts = std.mem.splitScalar(u8, body, ',');
        while (parts.next()) |part| {
            if (table_column_index(table, part)) |index| {
                try indexes.append(allocator, index);
            }
        }
        try sets.append(allocator, try indexes.toOwnedSlice(allocator));
    }
    return sets.toOwnedSlice(allocator);
}

//
// Returns the index of a column of a table by name without case, or null when the table has
// no such column.
//
pub fn table_column_index(table: *const Table, name: []const u8) ?usize {
    assert(table.name.len > 0);
    assert(name.len > 0);
    for (table.columns, 0..) |column, index| {
        if (std.ascii.eqlIgnoreCase(column.name, name)) {
            return index;
        }
    }
    return null;
}

//
// Reads a create index statement after CREATE and an optional UNIQUE word the caller read.
//
pub fn parse_create_index(
    parser: *Parser,
    start: usize,
    unique: bool,
) Error!StmtKind {
    assert(parser.position < parser.tokens.len);
    assert(parser.tokens.len > 0);
    const allocator = parser.database.allocator;
    try parser_expect_keyword(parser, "INDEX");
    var removals: std.ArrayList([2]usize) = .empty;
    defer removals.deinit(allocator);
    var if_not_exists = false;
    if (parser_at_keyword(parser, "IF")) {
        const removal_start = parser_peek(parser).start;
        _ = parser_advance(parser);
        try parser_expect_keyword(parser, "NOT");
        try parser_expect_keyword(parser, "EXISTS");
        try removals.append(allocator, .{
            removal_start,
            parser.tokens[parser.position - 1].end,
        });
        if_not_exists = true;
    }
    const name_start = parser_peek(parser).start;
    const qualified = try parse_qualified_name(parser);
    errdefer allocator.free(qualified.name);
    errdefer if (qualified.schema) |schema| allocator.free(schema);
    if (qualified.schema != null) {
        try removals.append(allocator, .{ name_start, name_start + qualified.schema.?.len + 1 });
    }
    try parser_expect_keyword(parser, "ON");
    const table_name = try parser_parse_name(parser);
    errdefer allocator.free(table_name);
    try parser_expect_symbol(parser, "(");
    const columns = try parse_indexed_columns(parser, false);
    errdefer index_columns_deinit(allocator, columns);
    try parser_expect_symbol(parser, ")");
    var where_expr: ?*Expr = null;
    if (parser_eat_keyword(parser, "WHERE")) {
        where_expr = try parse_expr(parser);
    }
    errdefer if (where_expr) |expr| expr_deinit(allocator, expr);
    const end = parser.tokens[parser.position - 1].end;
    const sql = try normalized_create_sql(parser, start, end, removals.items);
    errdefer allocator.free(sql);
    if (qualified.schema) |schema| {
        allocator.free(schema);
    }
    return .{
        .create_index = .{
            .index = .{
                .name = qualified.name,
                .table_name = table_name,
                .sql = sql,
                .unique = unique,
                .columns = columns,
                .where_expr = where_expr,
                .root_page = 0,
            },
            .if_not_exists = if_not_exists,
        },
    };
}

//
// Reads a create view statement after CREATE and any TEMP word.
//
pub fn parse_create_view(
    parser: *Parser,
    start: usize,
    temp: bool,
) Error!StmtKind {
    assert(parser.position < parser.tokens.len);
    assert(parser.tokens.len > 0);
    const allocator = parser.database.allocator;
    try parser_expect_keyword(parser, "VIEW");
    var removals: std.ArrayList([2]usize) = .empty;
    defer removals.deinit(allocator);
    var if_not_exists = false;
    if (parser_at_keyword(parser, "IF")) {
        const removal_start = parser_peek(parser).start;
        _ = parser_advance(parser);
        try parser_expect_keyword(parser, "NOT");
        try parser_expect_keyword(parser, "EXISTS");
        try removals.append(allocator, .{
            removal_start,
            parser.tokens[parser.position - 1].end,
        });
        if_not_exists = true;
    }
    const name_start = parser_peek(parser).start;
    const qualified = try parse_qualified_name(parser);
    errdefer allocator.free(qualified.name);
    errdefer if (qualified.schema) |schema| allocator.free(schema);
    if (qualified.schema != null) {
        try removals.append(allocator, .{ name_start, name_start + qualified.schema.?.len + 1 });
    }
    var schema_name: []u8 = undefined;
    if (temp) {
        schema_name = try allocator.dupe(u8, "temp");
    } else {
        if (qualified.schema) |schema| {
            schema_name = try allocator.dupe(u8, schema);
        } else {
            schema_name = try allocator.dupe(u8, "main");
        }
    }
    errdefer allocator.free(schema_name);
    var columns: ?[][]u8 = null;
    if (parser_eat_symbol(parser, "(")) {
        columns = try parse_name_list(parser);
        try parser_expect_symbol(parser, ")");
    }
    errdefer if (columns) |list| string_list_deinit(allocator, list);
    try parser_expect_keyword(parser, "AS");
    const select_start = parser_peek(parser).start;
    const select = try parse_select(parser);
    errdefer select_deinit(allocator, select);
    const end = parser.tokens[parser.position - 1].end;
    const select_text = try allocator.dupe(u8, parser.sql[select_start..end]);
    errdefer allocator.free(select_text);
    const sql = try normalized_create_sql(parser, start, end, removals.items);
    errdefer allocator.free(sql);
    if (qualified.schema) |schema| {
        allocator.free(schema);
    }
    return .{
        .create_view = .{
            .sql = sql,
            .schema_name = schema_name,
            .name = qualified.name,
            .columns = columns,
            .select_text = select_text,
            .select = select,
            .if_not_exists = if_not_exists,
        },
    };
}

//
// Reads one statement of any supported kind from the parser position. The caller checks the
// statement ends where it should and owns the result.
//
pub fn parse_statement(parser: *Parser) Error!StmtKind {
    assert(parser.position < parser.tokens.len);
    assert(parser.tokens.len > 0);
    const allocator = parser.database.allocator;
    const start = parser_peek(parser).start;
    if (parser_at_keyword(parser, "WITH")) {
        const ahead_select = with_clause_leads_to_select(parser);
        if (ahead_select) {
            return .{ .select = try parse_select(parser) };
        }
        var recursive = false;
        const ctes = try parse_leading_ctes(parser, &recursive);
        errdefer ctes_deinit(allocator, ctes);
        if (parser_eat_keyword(parser, "INSERT")) {
            return parse_insert_statement(parser, ctes, recursive, false);
        }
        if (parser_eat_keyword(parser, "REPLACE")) {
            return parse_insert_statement(parser, ctes, recursive, true);
        }
        if (parser_eat_keyword(parser, "UPDATE")) {
            return parse_update_statement(parser, ctes, recursive);
        }
        if (parser_eat_keyword(parser, "DELETE")) {
            return parse_delete_statement(parser, ctes, recursive);
        }
        return parser_syntax_error(parser);
    }
    if (parser_at_keyword(parser, "SELECT") or parser_at_keyword(parser, "VALUES")) {
        return .{ .select = try parse_select(parser) };
    }
    if (parser_eat_keyword(parser, "INSERT")) {
        const ctes = try allocator.alloc(Cte, 0);
        return parse_insert_statement(parser, ctes, false, false);
    }
    if (parser_eat_keyword(parser, "REPLACE")) {
        const ctes = try allocator.alloc(Cte, 0);
        return parse_insert_statement(parser, ctes, false, true);
    }
    if (parser_eat_keyword(parser, "UPDATE")) {
        const ctes = try allocator.alloc(Cte, 0);
        return parse_update_statement(parser, ctes, false);
    }
    if (parser_eat_keyword(parser, "DELETE")) {
        const ctes = try allocator.alloc(Cte, 0);
        return parse_delete_statement(parser, ctes, false);
    }
    if (parser_eat_keyword(parser, "CREATE")) {
        var temp = false;
        if (parser_eat_keyword(parser, "TEMP") or parser_eat_keyword(parser, "TEMPORARY")) {
            temp = true;
        }
        if (parser_at_keyword(parser, "TABLE")) {
            return parse_create_table(parser, start, temp);
        }
        if (parser_at_keyword(parser, "VIEW")) {
            return parse_create_view(parser, start, temp);
        }
        if (parser_eat_keyword(parser, "UNIQUE")) {
            return parse_create_index(parser, start, true);
        }
        if (parser_at_keyword(parser, "INDEX")) {
            return parse_create_index(parser, start, false);
        }
        if (parser_at_keyword(parser, "TRIGGER")) {
            try consume_trigger(parser);
            return .create_trigger;
        }
        if (parser_eat_keyword(parser, "VIRTUAL")) {
            try parser_expect_keyword(parser, "TABLE");
            if (parser_at_keyword(parser, "IF")) {
                _ = parser_advance(parser);
                try parser_expect_keyword(parser, "NOT");
                try parser_expect_keyword(parser, "EXISTS");
            }
            const qualified = try parse_qualified_name(parser);
            allocator.free(qualified.name);
            if (qualified.schema) |schema| {
                allocator.free(schema);
            }
            try parser_expect_keyword(parser, "USING");
            const module_name = try parser_parse_any_name(parser);
            errdefer allocator.free(module_name);
            if (parser_eat_symbol(parser, "(")) {
                var depth: usize = 1;
                while (depth > 0) {
                    const token = parser_advance(parser);
                    if (token.kind == .end) {
                        return parser_syntax_error(parser);
                    }
                    if (token.kind == .symbol and std.mem.eql(u8, token.text, "(")) {
                        depth += 1;
                    }
                    if (token.kind == .symbol and std.mem.eql(u8, token.text, ")")) {
                        depth -= 1;
                    }
                }
            }
            return .{ .create_virtual_table = module_name };
        }
        return parser_syntax_error(parser);
    }
    if (parser_eat_keyword(parser, "DROP")) {
        var kind = DropKind.table;
        if (parser_eat_keyword(parser, "TABLE")) {
            kind = .table;
        } else {
            if (parser_eat_keyword(parser, "INDEX")) {
                kind = .index;
            } else {
                if (parser_eat_keyword(parser, "VIEW")) {
                    kind = .view;
                } else {
                    if (parser_eat_keyword(parser, "TRIGGER")) {
                        kind = .trigger;
                    } else {
                        return parser_syntax_error(parser);
                    }
                }
            }
        }
        var if_exists = false;
        if (parser_at_keyword(parser, "IF")) {
            _ = parser_advance(parser);
            try parser_expect_keyword(parser, "EXISTS");
            if_exists = true;
        }
        const qualified = try parse_qualified_name(parser);
        return .{
            .drop = .{
                .kind = kind,
                .schema = qualified.schema,
                .name = qualified.name,
                .if_exists = if_exists,
            },
        };
    }
    if (parser_eat_keyword(parser, "ALTER")) {
        return parse_alter_statement(parser);
    }
    if (parser_eat_keyword(parser, "PRAGMA")) {
        return parse_pragma_statement(parser);
    }
    if (parser_eat_keyword(parser, "BEGIN")) {
        if (!parser_eat_keyword(parser, "DEFERRED")) {
            if (!parser_eat_keyword(parser, "IMMEDIATE")) {
                _ = parser_eat_keyword(parser, "EXCLUSIVE");
            }
        }
        _ = parser_eat_keyword(parser, "TRANSACTION");
        return .begin;
    }
    if (parser_eat_keyword(parser, "COMMIT") or parser_eat_keyword(parser, "END")) {
        _ = parser_eat_keyword(parser, "TRANSACTION");
        return .commit;
    }
    if (parser_eat_keyword(parser, "ROLLBACK")) {
        _ = parser_eat_keyword(parser, "TRANSACTION");
        if (parser_eat_keyword(parser, "TO")) {
            _ = parser_eat_keyword(parser, "SAVEPOINT");
            const name = try parser_parse_name(parser);
            return .{ .rollback = name };
        }
        return .{ .rollback = null };
    }
    if (parser_eat_keyword(parser, "SAVEPOINT")) {
        const name = try parser_parse_name(parser);
        return .{ .savepoint = name };
    }
    if (parser_eat_keyword(parser, "RELEASE")) {
        _ = parser_eat_keyword(parser, "SAVEPOINT");
        const name = try parser_parse_name(parser);
        return .{ .release = name };
    }
    if (parser_eat_keyword(parser, "VACUUM")) {
        if (parser_at_name(parser)) {
            const name = try parser_parse_name(parser);
            allocator.free(name);
        }
        if (parser_eat_keyword(parser, "INTO")) {
            const expr = try parse_expr(parser);
            expr_deinit(allocator, expr);
            return fail(parser.database, 1, "VACUUM INTO is not supported", .{});
        }
        return .vacuum;
    }
    if (parser_eat_keyword(parser, "ANALYZE")) {
        if (parser_at_name(parser)) {
            const qualified = try parse_qualified_name(parser);
            allocator.free(qualified.name);
            if (qualified.schema) |schema| {
                allocator.free(schema);
            }
        }
        return .analyze;
    }
    if (parser_eat_keyword(parser, "REINDEX")) {
        if (parser_at_name(parser)) {
            const qualified = try parse_qualified_name(parser);
            if (qualified.schema) |schema| {
                allocator.free(schema);
            }
            return .{ .reindex = qualified.name };
        }
        return .{ .reindex = null };
    }
    if (parser_eat_keyword(parser, "EXPLAIN")) {
        var query_plan = false;
        if (parser_eat_keyword(parser, "QUERY")) {
            try parser_expect_keyword(parser, "PLAN");
            query_plan = true;
        }
        const inner_kind = try parse_statement(parser);
        errdefer {
            var kind_copy = inner_kind;
            stmt_kind_deinit(allocator, &kind_copy);
        }
        const inner = try allocator.create(ParsedStatement);
        inner.* = .{
            .kind = inner_kind,
            .source = try allocator.dupe(
                u8,
                parser.sql[start..parser.tokens[parser.position - 1].end],
            ),
            .param_names = try allocator.alloc(?[]u8, 0),
            .param_occurrences = try allocator.alloc(ParamOccurrence, 0),
        };
        return .{
            .explain = .{
                .query_plan = query_plan,
                .inner = inner,
            },
        };
    }
    if (parser_eat_keyword(parser, "ATTACH")) {
        _ = parser_eat_keyword(parser, "DATABASE");
        const expr = try parse_expr(parser);
        expr_deinit(allocator, expr);
        try parser_expect_keyword(parser, "AS");
        const name = try parser_parse_name(parser);
        allocator.free(name);
        if (parser_eat_keyword(parser, "KEY")) {
            const key_expr = try parse_expr(parser);
            expr_deinit(allocator, key_expr);
        }
        return .attach;
    }
    if (parser_eat_keyword(parser, "DETACH")) {
        _ = parser_eat_keyword(parser, "DATABASE");
        const expr = try parse_expr(parser);
        expr_deinit(allocator, expr);
        return .detach;
    }
    return parser_syntax_error(parser);
}

//
// Returns whether the WITH clause at the parser position leads to a select rather than an
// insert, update or delete, by scanning past the clause to the keyword after it.
//
pub fn with_clause_leads_to_select(parser: *Parser) bool {
    assert(parser_at_keyword(parser, "WITH"));
    assert(parser.tokens.len > 0);
    var depth: usize = 0;
    var scan = parser.position;
    while (scan < parser.tokens.len) : (scan += 1) {
        const token = &parser.tokens[scan];
        if (token.kind == .end) {
            return true;
        }
        if (token.kind == .symbol and std.mem.eql(u8, token.text, "(")) {
            depth += 1;
        }
        if (token.kind == .symbol and std.mem.eql(u8, token.text, ")")) {
            depth -= 1;
            if (depth == 0) {
                const next = &parser.tokens[@min(scan + 1, parser.tokens.len - 1)];
                if (next.kind == .symbol and std.mem.eql(u8, next.text, ",")) {
                    continue;
                }
                if (next.kind == .ident and !next.quoted) {
                    if (std.ascii.eqlIgnoreCase(next.text, "INSERT") or
                        std.ascii.eqlIgnoreCase(next.text, "UPDATE") or
                        std.ascii.eqlIgnoreCase(next.text, "DELETE") or
                        std.ascii.eqlIgnoreCase(next.text, "REPLACE"))
                    {
                        return false;
                    }
                }
                return true;
            }
        }
    }
    return true;
}

//
// Consumes a create trigger statement through its body so the statement boundary is found,
// counting BEGIN and CASE against END. Execution then rejects the trigger.
//
pub fn consume_trigger(parser: *Parser) Error!void {
    assert(parser_at_keyword(parser, "TRIGGER"));
    assert(parser.tokens.len > 0);
    var depth: usize = 0;
    var seen_begin = false;
    while (true) {
        const token = parser_advance(parser);
        if (token.kind == .end) {
            return parser_syntax_error(parser);
        }
        if (token.kind == .ident and !token.quoted) {
            if (std.ascii.eqlIgnoreCase(token.text, "BEGIN") or
                std.ascii.eqlIgnoreCase(token.text, "CASE"))
            {
                depth += 1;
                seen_begin = true;
            }
            if (std.ascii.eqlIgnoreCase(token.text, "END")) {
                depth -= 1;
                if (seen_begin and depth == 0) {
                    return;
                }
            }
        }
    }
}

//
// Reads an alter table statement after ALTER.
//
pub fn parse_alter_statement(parser: *Parser) Error!StmtKind {
    assert(parser.position < parser.tokens.len);
    assert(parser.tokens.len > 0);
    const allocator = parser.database.allocator;
    try parser_expect_keyword(parser, "TABLE");
    const qualified = try parse_qualified_name(parser);
    errdefer allocator.free(qualified.name);
    errdefer if (qualified.schema) |schema| allocator.free(schema);
    if (parser_eat_keyword(parser, "RENAME")) {
        if (parser_eat_keyword(parser, "TO")) {
            const new_name = try parser_parse_name(parser);
            return .{
                .alter = .{
                    .rename_table = .{
                        .schema = qualified.schema,
                        .name = qualified.name,
                        .new_name = new_name,
                    },
                },
            };
        }
        _ = parser_eat_keyword(parser, "COLUMN");
        const old_name = try parser_parse_name(parser);
        errdefer allocator.free(old_name);
        try parser_expect_keyword(parser, "TO");
        const new_name = try parser_parse_name(parser);
        return .{
            .alter = .{
                .rename_column = .{
                    .schema = qualified.schema,
                    .name = qualified.name,
                    .old_name = old_name,
                    .new_name = new_name,
                },
            },
        };
    }
    if (parser_eat_keyword(parser, "ADD")) {
        _ = parser_eat_keyword(parser, "COLUMN");
        var extras = ColumnExtras{
            .checks = .empty,
            .foreign_keys = .empty,
        };
        defer column_extras_deinit(allocator, &extras);
        const column = try parse_column_definition(parser, &extras);
        return .{
            .alter = .{
                .add_column = .{
                    .schema = qualified.schema,
                    .name = qualified.name,
                    .column = column,
                },
            },
        };
    }
    if (parser_eat_keyword(parser, "DROP")) {
        _ = parser_eat_keyword(parser, "COLUMN");
        const column = try parser_parse_name(parser);
        return .{
            .alter = .{
                .drop_column = .{
                    .schema = qualified.schema,
                    .name = qualified.name,
                    .column = column,
                },
            },
        };
    }
    return parser_syntax_error(parser);
}

//
// Reads a pragma statement after PRAGMA: an optional schema, the pragma name, and a
// parenthesised argument or an assigned value. A bare name argument reads as its text.
//
pub fn parse_pragma_statement(parser: *Parser) Error!StmtKind {
    assert(parser.position < parser.tokens.len);
    assert(parser.tokens.len > 0);
    const allocator = parser.database.allocator;
    var schema: ?[]u8 = null;
    var name = try parser_parse_any_name(parser);
    errdefer allocator.free(name);
    if (parser_eat_symbol(parser, ".")) {
        schema = name;
        name = try parser_parse_any_name(parser);
    }
    errdefer if (schema) |schema_name| allocator.free(schema_name);
    var argument: ?*Expr = null;
    var value: ?*Expr = null;
    if (parser_eat_symbol(parser, "(")) {
        argument = try parse_pragma_argument(parser);
        try parser_expect_symbol(parser, ")");
    } else {
        if (parser_eat_symbol(parser, "=")) {
            value = try parse_pragma_argument(parser);
        }
    }
    errdefer if (argument) |expr| expr_deinit(allocator, expr);
    errdefer if (value) |expr| expr_deinit(allocator, expr);
    return .{
        .pragma = .{
            .schema = schema,
            .name = name,
            .argument = argument,
            .value = value,
        },
    };
}

//
// Reads one pragma argument as an expression: a signed number, a string, a bare name as its
// text, or a general expression in parentheses.
//
pub fn parse_pragma_argument(parser: *Parser) Error!*Expr {
    assert(parser.position < parser.tokens.len);
    assert(parser.tokens.len > 0);
    const allocator = parser.database.allocator;
    const token = parser_peek(parser);
    if (token.kind == .ident and !token.quoted) {
        const ahead = parser_peek_ahead(parser, 1);
        if (!(ahead.kind == .symbol and std.mem.eql(u8, ahead.text, "("))) {
            _ = parser_advance(parser);
            const text = try allocator.dupe(u8, token.text);
            return expr_new(allocator, .{ .literal = .{ .text = text } });
        }
    }
    return parse_expr(parser);
}

//
// Parses the next statement from the parser, skipping empty statements between semicolons,
// and returns it with its source text and parameter records. Null means the input holds no
// further statement.
//
pub fn parse_next_statement(parser: *Parser) Error!?*ParsedStatement {
    assert(parser.position <= parser.tokens.len);
    assert(parser.tokens.len > 0);
    const allocator = parser.database.allocator;
    while (parser_eat_symbol(parser, ";")) {}
    if (parser_peek(parser).kind == .end) {
        return null;
    }
    free_parser_params(parser);
    const start_token = parser_peek(parser);
    parser.statement_start = start_token.start;
    const kind = try parse_statement(parser);
    errdefer {
        var kind_copy = kind;
        stmt_kind_deinit(allocator, &kind_copy);
    }
    var end = parser.tokens[parser.position - 1].end;
    if (parser_at_symbol(parser, ";")) {
        end = parser_peek(parser).end;
        _ = parser_advance(parser);
    } else {
        if (parser_peek(parser).kind != .end) {
            return parser_syntax_error(parser);
        }
    }
    const parsed = try allocator.create(ParsedStatement);
    errdefer allocator.destroy(parsed);
    parsed.* = .{
        .kind = kind,
        .source = try allocator.dupe(u8, parser.sql[start_token.start..end]),
        .param_names = try parser.param_names.toOwnedSlice(allocator),
        .param_occurrences = try parser.param_occurrences.toOwnedSlice(allocator),
    };
    parser.param_names = .empty;
    parser.param_occurrences = .empty;
    return parsed;
}

//
// One column of a relation being evaluated: the qualifier it answers to, its name, where it
// came from for result descriptions, its affinity and collation, and whether it is the
// hidden rowid column a star expansion skips.
//
pub const RelCol = struct {
    qualifier: []u8,
    name: []u8,
    table_name: ?[]u8,
    column_name: ?[]u8,
    database_name: ?[]u8,
    type_name: ?[]u8,
    affinity: Affinity,
    collation: []u8,
    hidden: bool,
    // Whether only a qualified name finds the column, as an upsert's excluded columns are
    // found only as excluded.name in SQLite, so a bare name means the target table's.
    qualified_only: bool = false,
};

//
// A materialised relation: column descriptions and rows of owned values. Select execution,
// joins, subqueries and common table expressions all pass relations around, which keeps
// ownership in one place at the cost of copying values.
//
pub const Relation = struct {
    cols: []RelCol,
    rows: std.ArrayList([]Value),
};

//
// Frees a relation, its column descriptions and every row value.
//
pub fn relation_deinit(allocator: std.mem.Allocator, relation: *Relation) void {
    assert(@sizeOf(Relation) > 0);
    assert(relation.cols.len < 1000000);
    for (relation.cols) |column| {
        allocator.free(column.qualifier);
        allocator.free(column.name);
        if (column.table_name) |name| {
            allocator.free(name);
        }
        if (column.column_name) |name| {
            allocator.free(name);
        }
        if (column.database_name) |name| {
            allocator.free(name);
        }
        if (column.type_name) |name| {
            allocator.free(name);
        }
        allocator.free(column.collation);
    }
    allocator.free(relation.cols);
    for (relation.rows.items) |row| {
        values_deinit(allocator, row);
    }
    relation.rows.deinit(allocator);
}

//
// Frees the owned strings of one relation column description.
//
pub fn rel_col_deinit(allocator: std.mem.Allocator, column: *const RelCol) void {
    assert(column.name.len > 0);
    assert(column.collation.len > 0);
    allocator.free(column.qualifier);
    allocator.free(column.name);
    if (column.table_name) |name| {
        allocator.free(name);
    }
    if (column.column_name) |name| {
        allocator.free(name);
    }
    if (column.database_name) |name| {
        allocator.free(name);
    }
    if (column.type_name) |name| {
        allocator.free(name);
    }
    allocator.free(column.collation);
}

//
// Frees the first filled descriptions of a column list under construction and the whole
// list allocation, which a partial relation free cannot do because the filled part is a
// sub-slice of the allocation.
//
pub fn rel_cols_partial_deinit(
    allocator: std.mem.Allocator,
    cols: []RelCol,
    filled: usize,
) void {
    assert(filled <= cols.len);
    assert(@sizeOf(RelCol) > 0);
    for (cols[0..filled]) |*column| {
        rel_col_deinit(allocator, column);
    }
    allocator.free(cols);
}

//
// Frees every description in a growing column list and the list buffer itself, whose
// capacity may exceed its length.
//
pub fn rel_cols_list_deinit(
    allocator: std.mem.Allocator,
    cols: *std.ArrayList(RelCol),
) void {
    assert(@sizeOf(RelCol) > 0);
    assert(cols.items.len < 1000000);
    for (cols.items) |*column| {
        rel_col_deinit(allocator, column);
    }
    cols.deinit(allocator);
    cols.* = .empty;
}

//
// Returns an owned deep copy of relation column descriptions.
//
pub fn rel_cols_clone(allocator: std.mem.Allocator, cols: []const RelCol) Error![]RelCol {
    assert(cols.len < 1000000);
    assert(@sizeOf(RelCol) > 0);
    const copy = try allocator.alloc(RelCol, cols.len);
    var filled: usize = 0;
    errdefer {
        rel_cols_partial_deinit(allocator, copy, filled);
    }
    for (cols) |column| {
        copy[filled] = try rel_col_clone(allocator, &column);
        filled += 1;
    }
    return copy;
}

//
// Returns an owned deep copy of one relation column description.
//
pub fn rel_col_clone(allocator: std.mem.Allocator, column: *const RelCol) Error!RelCol {
    assert(column.name.len > 0);
    assert(column.collation.len > 0);
    return rel_col_build(
        allocator,
        column.qualifier,
        column.name,
        column.table_name,
        column.column_name,
        column.database_name,
        column.type_name,
        column.affinity,
        column.collation,
        column.hidden,
    );
}

//
// One row being evaluated against: the column descriptions it answers to, borrowed values
// and the enclosing row a correlated subquery can still name.
//
pub const RowContext = struct {
    cols: []const RelCol,
    values: []const Value,
    outer: ?*const RowContext,
};

//
// One common table expression result available to a select, by name.
//
pub const CteEntry = struct {
    name: []const u8,
    relation: *Relation,
};

//
// The common table expressions in scope for a select, chained to the enclosing scope.
//
pub const CteEnv = struct {
    entries: []CteEntry,
    outer: ?*const CteEnv,
};

//
// What expression evaluation needs beyond the row: the database, the bound parameter values
// and the common table expressions in scope.
//
pub const EvalEnv = struct {
    database: *Database,
    bindings: []const Value,
    ctes: ?*const CteEnv,
};

//
// Finds a table or view by schema and name. Without a schema, a temp table shadows a main
// table of the same name, as in SQLite. Returns its index in the tables list.
//
pub fn find_table(
    database: *Database,
    schema: ?[]const u8,
    name: []const u8,
) ?usize {
    assert(name.len > 0);
    assert(database.page_size >= 512);
    if (schema) |schema_name| {
        for (database.tables.items, 0..) |table, index| {
            if (std.ascii.eqlIgnoreCase(table.schema_name, schema_name) and
                std.ascii.eqlIgnoreCase(table.name, name))
            {
                return index;
            }
        }
        return null;
    }
    for (database.tables.items, 0..) |table, index| {
        if (std.ascii.eqlIgnoreCase(table.schema_name, "temp") and
            std.ascii.eqlIgnoreCase(table.name, name))
        {
            return index;
        }
    }
    for (database.tables.items, 0..) |table, index| {
        if (std.ascii.eqlIgnoreCase(table.name, name)) {
            return index;
        }
    }
    return null;
}

//
// Finds an index by name across the schema and returns its index in the indexes list.
//
pub fn find_index(database: *Database, name: []const u8) ?usize {
    assert(name.len > 0);
    assert(database.page_size >= 512);
    for (database.indexes.items, 0..) |index, position| {
        if (std.ascii.eqlIgnoreCase(index.name, name)) {
            return position;
        }
    }
    return null;
}

//
// Returns whether a name is one of the rowid aliases SQLite answers for a rowid table.
//
pub fn is_rowid_name(name: []const u8) bool {
    assert(name.len > 0);
    assert(name.len < 100);
    return std.ascii.eqlIgnoreCase(name, "rowid") or
        std.ascii.eqlIgnoreCase(name, "_rowid_") or
        std.ascii.eqlIgnoreCase(name, "oid");
}

//
// Resolves a column reference against relation columns and returns its index. A qualifier
// must match the column qualifier; without one, more than one match is ambiguous. The rowid
// aliases resolve to the hidden rowid column when no real column carries the name. Errors
// carry the SQLite messages for a missing or ambiguous column.
//
pub fn resolve_column(
    database: *Database,
    cols: []const RelCol,
    qualifier: ?[]const u8,
    name: []const u8,
) Error!usize {
    assert(name.len > 0);
    assert(cols.len < 1000000);
    var found: ?usize = null;
    for (cols, 0..) |column, index| {
        if (column.hidden) {
            continue;
        }
        if (column.qualified_only and qualifier == null) {
            continue;
        }
        if (qualifier) |qualifier_name| {
            if (!std.ascii.eqlIgnoreCase(column.qualifier, qualifier_name)) {
                continue;
            }
        }
        if (std.ascii.eqlIgnoreCase(column.name, name)) {
            if (found != null) {
                return fail(database, 1, "ambiguous column name: {s}", .{name});
            }
            found = index;
        }
    }
    if (found) |index| {
        return index;
    }
    if (is_rowid_name(name)) {
        for (cols, 0..) |column, index| {
            if (!column.hidden) {
                continue;
            }
            if (column.qualified_only and qualifier == null) {
                continue;
            }
            if (qualifier) |qualifier_name| {
                if (!std.ascii.eqlIgnoreCase(column.qualifier, qualifier_name)) {
                    continue;
                }
            }
            if (found != null) {
                return fail(database, 1, "ambiguous column name: {s}", .{name});
            }
            found = index;
        }
        if (found) |index| {
            return index;
        }
    }
    if (qualifier) |qualifier_name| {
        var qualifier_seen = false;
        for (cols) |column| {
            if (std.ascii.eqlIgnoreCase(column.qualifier, qualifier_name)) {
                qualifier_seen = true;
            }
        }
        if (!qualifier_seen) {
            return fail(database, 1, "no such column: {s}.{s}", .{ qualifier_name, name });
        }
        return fail(database, 1, "no such column: {s}.{s}", .{ qualifier_name, name });
    }
    if (std.ascii.eqlIgnoreCase(name, "rowid") or is_rowid_name(name)) {
        return fail(database, 1, "no such column: {s}", .{name});
    }
    return fail(database, 1, "no such column: {s}", .{name});
}

//
// Returns whether a column reference resolves against relation columns, without recording an
// error, which the order-by alias check uses.
//
pub fn column_resolves(
    cols: []const RelCol,
    qualifier: ?[]const u8,
    name: []const u8,
) bool {
    assert(name.len > 0);
    assert(cols.len < 1000000);
    var matches: usize = 0;
    for (cols) |column| {
        if (column.hidden) {
            continue;
        }
        if (qualifier) |qualifier_name| {
            if (!std.ascii.eqlIgnoreCase(column.qualifier, qualifier_name)) {
                continue;
            }
        }
        if (std.ascii.eqlIgnoreCase(column.name, name)) {
            matches += 1;
        }
    }
    if (matches == 1) {
        return true;
    }
    if (matches > 1) {
        return false;
    }
    if (is_rowid_name(name)) {
        for (cols) |column| {
            if (column.hidden) {
                if (qualifier) |qualifier_name| {
                    if (!std.ascii.eqlIgnoreCase(column.qualifier, qualifier_name)) {
                        continue;
                    }
                }
                return true;
            }
        }
    }
    return false;
}

//
// Returns the index of the integer primary key column of a table, the rowid alias, or null
// when the table has none. Only a single primary key column declared exactly INTEGER in a
// rowid table aliases the rowid.
//
pub fn table_ipk_index(table: *const Table) ?usize {
    assert(table.name.len > 0);
    assert(@sizeOf(Table) > 0);
    if (table.without_rowid or table.is_view) {
        return null;
    }
    var key_count: usize = 0;
    var key_index: ?usize = null;
    for (table.columns, 0..) |column, index| {
        if (column.primary_key > 0) {
            key_count += 1;
            key_index = index;
        }
    }
    if (key_count != 1) {
        return null;
    }
    const column = &table.columns[key_index.?];
    if (column.type_name) |type_name| {
        if (std.ascii.eqlIgnoreCase(std.mem.trim(u8, type_name, " "), "INTEGER")) {
            return key_index;
        }
    }
    return null;
}

//
// Returns the primary key column indexes of a table in key order. The caller frees the list.
//
pub fn table_pk_indexes(allocator: std.mem.Allocator, table: *const Table) Error![]usize {
    assert(table.name.len > 0);
    assert(@sizeOf(Table) > 0);
    var count: usize = 0;
    for (table.columns) |column| {
        if (column.primary_key > 0) {
            count += 1;
        }
    }
    const indexes = try allocator.alloc(usize, count);
    for (table.columns, 0..) |column, index| {
        if (column.primary_key > 0) {
            indexes[column.primary_key - 1] = index;
        }
    }
    assert(indexes.len == count);
    return indexes;
}

//
// One index a constraint creates on its own: its generated name, whether it is unique, the
// column indexes it covers, its origin word for index_list and the collations and directions
// of its columns, which follow the table columns for a constraint index.
//
pub const AutoIndex = struct {
    name: []u8,
    unique: bool,
    columns: []usize,
    origin: []const u8,
};

//
// Frees a list of derived constraint indexes.
//
pub fn auto_indexes_deinit(allocator: std.mem.Allocator, list: []AutoIndex) void {
    assert(list.len < 1000000);
    assert(@sizeOf(AutoIndex) > 0);
    for (list) |auto_index| {
        allocator.free(auto_index.name);
        allocator.free(auto_index.columns);
    }
    allocator.free(list);
}

//
// Derives the constraint indexes of a table in the order SQLite numbers them: the primary
// key when it is not the rowid alias, single-column unique constraints and multi-column
// unique sets. A WITHOUT ROWID primary key also appears, as index_list shows it, although
// the table btree itself carries it. The caller frees the list with auto_indexes_deinit.
//
pub fn table_auto_indexes(
    allocator: std.mem.Allocator,
    table: *const Table,
) Error![]AutoIndex {
    assert(table.name.len > 0);
    assert(@sizeOf(Table) > 0);
    var list: std.ArrayList(AutoIndex) = .empty;
    errdefer {
        for (list.items) |auto_index| {
            allocator.free(auto_index.name);
            allocator.free(auto_index.columns);
        }
        list.deinit(allocator);
    }
    var number: usize = 1;
    for (table.columns, 0..) |column, index| {
        if (column.unique) {
            const columns = try allocator.alloc(usize, 1);
            columns[0] = index;
            try list.append(allocator, .{
                .name = try std.fmt.allocPrint(
                    allocator,
                    "sqlite_autoindex_{s}_{d}",
                    .{ table.name, number },
                ),
                .unique = true,
                .columns = columns,
                .origin = "u",
            });
            number += 1;
        }
    }
    const unique_sets = try table_unique_sets(allocator, table);
    defer {
        for (unique_sets) |set| {
            allocator.free(set);
        }
        allocator.free(unique_sets);
    }
    for (unique_sets) |set| {
        try list.append(allocator, .{
            .name = try std.fmt.allocPrint(
                allocator,
                "sqlite_autoindex_{s}_{d}",
                .{ table.name, number },
            ),
            .unique = true,
            .columns = try allocator.dupe(usize, set),
            .origin = "u",
        });
        number += 1;
    }
    const pk_indexes = try table_pk_indexes(allocator, table);
    defer allocator.free(pk_indexes);
    if (pk_indexes.len > 0 and table_ipk_index(table) == null) {
        try list.append(allocator, .{
            .name = try std.fmt.allocPrint(
                allocator,
                "sqlite_autoindex_{s}_{d}",
                .{ table.name, number },
            ),
            .unique = true,
            .columns = try allocator.dupe(usize, pk_indexes),
            .origin = "pk",
        });
        number += 1;
    }
    return list.toOwnedSlice(allocator);
}

//
// Builds the relation columns of a table or view under a qualifier: one per column with its
// declared type, affinity and collation, plus the hidden rowid column for a rowid table.
// The caller frees the list as part of a relation.

//
// Builds one relation column from its parts, duplicating every string. The caller frees it
// with rel_col_deinit.
//
pub fn rel_col_build(
    allocator: std.mem.Allocator,
    qualifier: []const u8,
    name: []const u8,
    table_name: ?[]const u8,
    column_name: ?[]const u8,
    database_name: ?[]const u8,
    type_name: ?[]const u8,
    affinity: Affinity,
    collation: []const u8,
    hidden: bool,
) Error!RelCol {
    assert(name.len > 0);
    assert(collation.len > 0);
    const owned_qualifier = try allocator.dupe(u8, qualifier);
    errdefer allocator.free(owned_qualifier);
    const owned_name = try allocator.dupe(u8, name);
    errdefer allocator.free(owned_name);
    const owned_table = try dupe_optional(allocator, table_name);
    errdefer if (owned_table) |text| allocator.free(text);
    const owned_column = try dupe_optional(allocator, column_name);
    errdefer if (owned_column) |text| allocator.free(text);
    const owned_database = try dupe_optional(allocator, database_name);
    errdefer if (owned_database) |text| allocator.free(text);
    const owned_type = try dupe_optional(allocator, type_name);
    errdefer if (owned_type) |text| allocator.free(text);
    const owned_collation = try allocator.dupe(u8, collation);
    return .{
        .qualifier = owned_qualifier,
        .name = owned_name,
        .table_name = owned_table,
        .column_name = owned_column,
        .database_name = owned_database,
        .type_name = owned_type,
        .affinity = affinity,
        .collation = owned_collation,
        .hidden = hidden,
    };
}
//
pub fn table_rel_cols(
    allocator: std.mem.Allocator,
    table: *const Table,
    qualifier: []const u8,
) Error![]RelCol {
    assert(table.name.len > 0);
    assert(qualifier.len > 0);
    var count = table.columns.len;
    if (!table.without_rowid and !table.is_view) {
        count += 1;
    }
    const cols = try allocator.alloc(RelCol, count);
    var filled: usize = 0;
    errdefer {
        rel_cols_partial_deinit(allocator, cols, filled);
    }
    for (table.columns) |column| {
        cols[filled] = try rel_col_build(
            allocator,
            qualifier,
            column.name,
            table.name,
            column.name,
            table.schema_name,
            column.type_name,
            column.affinity,
            column.collation,
            false,
        );
        filled += 1;
    }
    if (count > table.columns.len) {
        cols[filled] = try rel_col_build(
            allocator,
            qualifier,
            "rowid",
            table.name,
            "rowid",
            table.schema_name,
            null,
            .integer,
            "BINARY",
            true,
        );
        filled += 1;
    }
    assert(filled == count);
    return cols;
}

//
// Computes the generated column values of a row in place: each generated expression reads
// the row through its relation columns, and its result takes the column affinity. The row
// values and columns must line up, with any hidden rowid value last.
//
pub fn compute_generated_columns(
    env: *const EvalEnv,
    table: *const Table,
    cols: []const RelCol,
    values: []Value,
) Error!void {
    assert(table.name.len > 0);
    assert(values.len >= table.columns.len);
    var any = false;
    for (table.columns) |column| {
        if (column.generated_expr != null) {
            any = true;
        }
    }
    if (!any) {
        return;
    }
    var pass: usize = 0;
    while (pass < table.columns.len + 1) : (pass += 1) {
        for (table.columns, 0..) |column, index| {
            if (column.generated_expr) |expr| {
                const context = RowContext{
                    .cols = cols,
                    .values = values,
                    .outer = null,
                };
                var value = try eval_expr(env, &context, expr);
                value = try apply_affinity(env.database.allocator, value, column.affinity);
                value_deinit(env.database.allocator, values[index]);
                values[index] = value;
            }
        }
    }
}

//
// Returns the stored row indexes of a table in the order a scan visits them: stored order
// for a rowid table and primary key order for a WITHOUT ROWID table. The caller frees the
// list.
//
pub fn table_row_order(allocator: std.mem.Allocator, table: *const Table) Error![]usize {
    assert(table.name.len > 0);
    assert(table.rows.items.len < std.math.maxInt(u32));
    const order = try allocator.alloc(usize, table.rows.items.len);
    errdefer allocator.free(order);
    for (order, 0..) |*slot, index| {
        slot.* = index;
    }
    if (table.without_rowid) {
        const pk_indexes = try table_pk_indexes(allocator, table);
        defer allocator.free(pk_indexes);
        const context = RowSortContext{
            .table = table,
            .pk_indexes = pk_indexes,
        };
        std.sort.block(usize, order, context, row_order_less);
    }
    return order;
}

//
// Builds a relation over a table: its columns under the qualifier and, when rows are wanted,
// a copy of every row with generated values computed and the rowid appended for a rowid
// table. The caller frees the relation with relation_deinit.
//
pub fn build_table_relation(
    env: *const EvalEnv,
    table: *const Table,
    qualifier: []const u8,
    include_rows: bool,
) Error!Relation {
    assert(table.name.len > 0);
    assert(qualifier.len > 0);
    const allocator = env.database.allocator;
    const cols = try table_rel_cols(allocator, table, qualifier);
    var relation = Relation{
        .cols = cols,
        .rows = .empty,
    };
    errdefer relation_deinit(allocator, &relation);
    if (!include_rows) {
        return relation;
    }
    try relation.rows.ensureTotalCapacity(allocator, table.rows.items.len);
    const order = try table_row_order(allocator, table);
    defer allocator.free(order);
    for (order) |row_index| {
        const row = table.rows.items[row_index];
        const values = try allocator.alloc(Value, cols.len);
        var filled: usize = 0;
        errdefer {
            for (values[0..filled]) |value| {
                value_deinit(allocator, value);
            }
            allocator.free(values);
        }
        for (row.values) |value| {
            values[filled] = try value_clone(allocator, value);
            filled += 1;
        }
        while (filled < table.columns.len) {
            values[filled] = .null;
            filled += 1;
        }
        if (cols.len > table.columns.len) {
            values[filled] = .{ .integer = row.rowid };
            filled += 1;
        }
        try compute_generated_columns(env, table, cols, values);
        relation.rows.appendAssumeCapacity(values);
    }
    return relation;
}

//
// Builds the schema relation behind sqlite_master and sqlite_temp_master: one row per table,
// view, index, constraint index and trigger of the named schema. Root pages are the ones
// the last serialization assigned, or the eager values creation gave.
//
pub fn build_schema_relation(
    env: *const EvalEnv,
    schema_name: []const u8,
    qualifier: []const u8,
    include_rows: bool,
) Error!Relation {
    assert(schema_name.len > 0);
    assert(qualifier.len > 0);
    const allocator = env.database.allocator;
    const names = [_][]const u8{ "type", "name", "tbl_name", "rootpage", "sql" };
    const cols = try allocator.alloc(RelCol, names.len);
    var filled: usize = 0;
    errdefer {
        rel_cols_partial_deinit(allocator, cols, filled);
    }
    for (names) |name| {
        var affinity = Affinity.text;
        if (std.mem.eql(u8, name, "rootpage")) {
            affinity = .integer;
        }
        cols[filled] = .{
            .qualifier = try allocator.dupe(u8, qualifier),
            .name = try allocator.dupe(u8, name),
            .table_name = try allocator.dupe(u8, "sqlite_master"),
            .column_name = try allocator.dupe(u8, name),
            .database_name = try allocator.dupe(u8, schema_name),
            .type_name = null,
            .affinity = affinity,
            .collation = try allocator.dupe(u8, "BINARY"),
            .hidden = false,
        };
        filled += 1;
    }
    var relation = Relation{
        .cols = cols,
        .rows = .empty,
    };
    errdefer relation_deinit(allocator, &relation);
    if (!include_rows) {
        return relation;
    }
    const database = env.database;
    for (database.tables.items) |*table| {
        if (!std.ascii.eqlIgnoreCase(table.schema_name, schema_name)) {
            continue;
        }
        var kind: []const u8 = "table";
        if (table.is_view) {
            kind = "view";
        }
        try append_schema_row(
            allocator,
            &relation,
            kind,
            table.name,
            table.name,
            table.root_page,
            table.sql,
        );
        if (!table.is_view) {
            const auto_indexes = try table_auto_indexes(allocator, table);
            defer auto_indexes_deinit(allocator, auto_indexes);
            for (auto_indexes) |auto_index| {
                var root_page: u32 = 0;
                if (std.mem.eql(u8, auto_index.origin, "pk") and table.without_rowid) {
                    root_page = table.root_page;
                }
                try append_schema_row(
                    allocator,
                    &relation,
                    "index",
                    auto_index.name,
                    table.name,
                    root_page,
                    null,
                );
            }
        }
    }
    for (database.indexes.items) |*index| {
        const table_position = find_table(database, schema_name, index.table_name);
        if (table_position == null) {
            continue;
        }
        try append_schema_row(
            allocator,
            &relation,
            "index",
            index.name,
            index.table_name,
            index.root_page,
            index.sql,
        );
    }
    for (database.triggers.items) |*trigger| {
        if (!std.ascii.eqlIgnoreCase(schema_name, "main")) {
            continue;
        }
        try append_schema_row(
            allocator,
            &relation,
            "trigger",
            trigger.name,
            trigger.table_name,
            0,
            trigger.sql,
        );
    }
    return relation;
}

//
// Appends one schema row of type, name, table name, root page and SQL text to a schema
// relation.
//
pub fn append_schema_row(
    allocator: std.mem.Allocator,
    relation: *Relation,
    kind: []const u8,
    name: []const u8,
    table_name: []const u8,
    root_page: u32,
    sql: ?[]const u8,
) Error!void {
    assert(kind.len > 0);
    assert(name.len > 0);
    const values = try allocator.alloc(Value, 5);
    var filled: usize = 0;
    errdefer {
        for (values[0..filled]) |value| {
            value_deinit(allocator, value);
        }
        allocator.free(values);
    }
    values[0] = .{ .text = try allocator.dupe(u8, kind) };
    filled = 1;
    values[1] = .{ .text = try allocator.dupe(u8, name) };
    filled = 2;
    values[2] = .{ .text = try allocator.dupe(u8, table_name) };
    filled = 3;
    values[3] = .{ .integer = @intCast(root_page) };
    filled = 4;
    if (sql) |text| {
        values[4] = .{ .text = try allocator.dupe(u8, text) };
    } else {
        values[4] = .null;
    }
    filled = 5;
    try relation.rows.append(allocator, values);
}

//
// Returns whether a table name names the schema table of a schema, in either of its two
// spellings, and gives the schema it belongs to through the out parameter.
//
pub fn schema_table_schema(
    schema: ?[]const u8,
    name: []const u8,
    schema_out: *[]const u8,
) bool {
    assert(name.len > 0);
    assert(@sizeOf([]const u8) > 0);
    if (std.ascii.eqlIgnoreCase(name, "sqlite_master") or
        std.ascii.eqlIgnoreCase(name, "sqlite_schema"))
    {
        if (schema) |schema_name| {
            schema_out.* = schema_name;
        } else {
            schema_out.* = "main";
        }
        return true;
    }
    if (std.ascii.eqlIgnoreCase(name, "sqlite_temp_master") or
        std.ascii.eqlIgnoreCase(name, "sqlite_temp_schema"))
    {
        schema_out.* = "temp";
        return true;
    }
    return false;
}

//
// Reads a value as a number for SQLite's math functions, which take integers and reals and
// text that reads whole as a number, and give null for anything else.
//
pub fn math_operand(value: Value) ?NumericOperand {
    assert(@sizeOf(NumericOperand) > 0);
    assert(@sizeOf(Value) > 0);
    switch (value) {
        .integer, .real => return numeric_operand(value),
        .text => |bytes| {
            if (!is_well_formed_number(bytes)) {
                return null;
            }
            return numeric_operand(value);
        },
        else => return null,
    }
}

//
// Gives a real result as SQLite does, where a result that is not a number reads as null.
//
pub fn math_real(number: f64) Value {
    assert(@sizeOf(Value) > 0);
    assert(@sizeOf(f64) == 8);
    if (std.math.isNan(number)) {
        return .null;
    }
    return .{ .real = number };
}

//
// Evaluates one of SQLite's math functions, or returns null when the name is none of them.
// The rounding functions keep an integer argument as it is, the logarithms give null for
// arguments at or below zero and for a base at or below one, and every other result is a
// real, with null where the argument is no number or the result is not a number.
//
pub fn eval_math_function(name: []const u8, args: []const Value) ?Value {
    assert(name.len > 0);
    assert(args.len < 1000);
    if (std.ascii.eqlIgnoreCase(name, "pi")) {
        return .{ .real = std.math.pi };
    }
    const rounding = [_][]const u8{ "ceil", "ceiling", "floor", "trunc" };
    for (rounding) |rounding_name| {
        if (!std.ascii.eqlIgnoreCase(name, rounding_name)) {
            continue;
        }
        const operand = math_operand(args[0]) orelse return Value.null;
        if (operand.integer) |integer| {
            return .{ .integer = integer };
        }
        if (rounding_name[0] == 'c') {
            return .{ .real = @ceil(operand.real) };
        }
        if (rounding_name[0] == 'f') {
            return .{ .real = @floor(operand.real) };
        }
        return .{ .real = @trunc(operand.real) };
    }
    if (std.ascii.eqlIgnoreCase(name, "log") or std.ascii.eqlIgnoreCase(name, "ln") or
        std.ascii.eqlIgnoreCase(name, "log10") or std.ascii.eqlIgnoreCase(name, "log2"))
    {
        const first = math_operand(args[0]) orelse return Value.null;
        if (first.real <= 0) {
            return Value.null;
        }
        if (args.len == 2) {
            const base = @log(first.real);
            if (base <= 0) {
                return Value.null;
            }
            const second = math_operand(args[1]) orelse return Value.null;
            if (second.real <= 0) {
                return Value.null;
            }
            return math_real(@log(second.real) / base);
        }
        if (std.ascii.eqlIgnoreCase(name, "ln")) {
            return math_real(@log(first.real));
        }
        if (std.ascii.eqlIgnoreCase(name, "log2")) {
            return math_real(@log2(first.real));
        }
        return math_real(@log10(first.real));
    }
    const binary = [_][]const u8{ "mod", "pow", "power", "atan2" };
    for (binary) |binary_name| {
        if (!std.ascii.eqlIgnoreCase(name, binary_name)) {
            continue;
        }
        const left = math_operand(args[0]) orelse return Value.null;
        const right = math_operand(args[1]) orelse return Value.null;
        if (binary_name[0] == 'm') {
            return math_real(@rem(left.real, right.real));
        }
        if (binary_name[0] == 'a') {
            return math_real(std.math.atan2(left.real, right.real));
        }
        return math_real(std.math.pow(f64, left.real, right.real));
    }
    const unary = [_][]const u8{
        "acos", "acosh", "asin", "asinh", "atan", "atanh", "cos",     "cosh",
        "sin",  "sinh",  "tan",  "tanh",  "exp",  "sqrt",  "degrees", "radians",
    };
    for (unary, 0..) |unary_name, index| {
        if (!std.ascii.eqlIgnoreCase(name, unary_name)) {
            continue;
        }
        const operand = math_operand(args[0]) orelse return Value.null;
        const x = operand.real;
        const result: f64 = switch (index) {
            0 => std.math.acos(x),
            1 => std.math.acosh(x),
            2 => std.math.asin(x),
            3 => std.math.asinh(x),
            4 => std.math.atan(x),
            5 => std.math.atanh(x),
            6 => @cos(x),
            7 => std.math.cosh(x),
            8 => @sin(x),
            9 => std.math.sinh(x),
            10 => @tan(x),
            11 => std.math.tanh(x),
            12 => @exp(x),
            13 => @sqrt(x),
            14 => x * (180.0 / std.math.pi),
            else => x * (std.math.pi / 180.0),
        };
        return math_real(result);
    }
    return null;
}

//
// Returns the argument count range of a built-in scalar function as a minimum and maximum
// pair with -1 for no maximum, or null when the name is no built-in scalar function.
//
pub fn builtin_scalar_range(name: []const u8) ?[2]i32 {
    assert(name.len > 0);
    assert(name.len < 100);
    const entries = [_]struct {
        name: []const u8,
        minimum: i32,
        maximum: i32,
    }{
        .{ .name = "abs", .minimum = 1, .maximum = 1 },
        .{ .name = "coalesce", .minimum = 2, .maximum = -1 },
        .{ .name = "ifnull", .minimum = 2, .maximum = 2 },
        .{ .name = "nullif", .minimum = 2, .maximum = 2 },
        .{ .name = "iif", .minimum = 2, .maximum = 3 },
        .{ .name = "length", .minimum = 1, .maximum = 1 },
        .{ .name = "octet_length", .minimum = 1, .maximum = 1 },
        .{ .name = "lower", .minimum = 1, .maximum = 1 },
        .{ .name = "upper", .minimum = 1, .maximum = 1 },
        .{ .name = "trim", .minimum = 1, .maximum = 2 },
        .{ .name = "ltrim", .minimum = 1, .maximum = 2 },
        .{ .name = "rtrim", .minimum = 1, .maximum = 2 },
        .{ .name = "substr", .minimum = 2, .maximum = 3 },
        .{ .name = "substring", .minimum = 2, .maximum = 3 },
        .{ .name = "replace", .minimum = 3, .maximum = 3 },
        .{ .name = "instr", .minimum = 2, .maximum = 2 },
        .{ .name = "round", .minimum = 1, .maximum = 2 },
        .{ .name = "typeof", .minimum = 1, .maximum = 1 },
        .{ .name = "hex", .minimum = 1, .maximum = 1 },
        .{ .name = "unhex", .minimum = 1, .maximum = 2 },
        .{ .name = "quote", .minimum = 1, .maximum = 1 },
        .{ .name = "randomblob", .minimum = 1, .maximum = 1 },
        .{ .name = "zeroblob", .minimum = 1, .maximum = 1 },
        .{ .name = "sign", .minimum = 1, .maximum = 1 },
        .{ .name = "char", .minimum = 0, .maximum = -1 },
        .{ .name = "unicode", .minimum = 1, .maximum = 1 },
        .{ .name = "printf", .minimum = 1, .maximum = -1 },
        .{ .name = "format", .minimum = 1, .maximum = -1 },
        .{ .name = "date", .minimum = 1, .maximum = -1 },
        .{ .name = "time", .minimum = 1, .maximum = -1 },
        .{ .name = "datetime", .minimum = 1, .maximum = -1 },
        .{ .name = "julianday", .minimum = 1, .maximum = -1 },
        .{ .name = "unixepoch", .minimum = 0, .maximum = -1 },
        .{ .name = "strftime", .minimum = 2, .maximum = -1 },
        .{ .name = "timediff", .minimum = 2, .maximum = 2 },
        .{ .name = "likely", .minimum = 1, .maximum = 1 },
        .{ .name = "unlikely", .minimum = 1, .maximum = 1 },
        .{ .name = "likelihood", .minimum = 2, .maximum = 2 },
        .{ .name = "glob", .minimum = 2, .maximum = 2 },
        .{ .name = "like", .minimum = 2, .maximum = 3 },
        .{ .name = "random", .minimum = 0, .maximum = 0 },
        .{ .name = "sqlite_version", .minimum = 0, .maximum = 0 },
        .{ .name = "sqlite_source_id", .minimum = 0, .maximum = 0 },
        .{ .name = "changes", .minimum = 0, .maximum = 0 },
        .{ .name = "total_changes", .minimum = 0, .maximum = 0 },
        .{ .name = "last_insert_rowid", .minimum = 0, .maximum = 0 },
        .{ .name = "current_date", .minimum = 0, .maximum = 0 },
        .{ .name = "current_time", .minimum = 0, .maximum = 0 },
        .{ .name = "current_timestamp", .minimum = 0, .maximum = 0 },
        .{ .name = "acos", .minimum = 1, .maximum = 1 },
        .{ .name = "acosh", .minimum = 1, .maximum = 1 },
        .{ .name = "asin", .minimum = 1, .maximum = 1 },
        .{ .name = "asinh", .minimum = 1, .maximum = 1 },
        .{ .name = "atan", .minimum = 1, .maximum = 1 },
        .{ .name = "atanh", .minimum = 1, .maximum = 1 },
        .{ .name = "cos", .minimum = 1, .maximum = 1 },
        .{ .name = "cosh", .minimum = 1, .maximum = 1 },
        .{ .name = "sin", .minimum = 1, .maximum = 1 },
        .{ .name = "sinh", .minimum = 1, .maximum = 1 },
        .{ .name = "tan", .minimum = 1, .maximum = 1 },
        .{ .name = "tanh", .minimum = 1, .maximum = 1 },
        .{ .name = "exp", .minimum = 1, .maximum = 1 },
        .{ .name = "ln", .minimum = 1, .maximum = 1 },
        .{ .name = "log10", .minimum = 1, .maximum = 1 },
        .{ .name = "log2", .minimum = 1, .maximum = 1 },
        .{ .name = "sqrt", .minimum = 1, .maximum = 1 },
        .{ .name = "degrees", .minimum = 1, .maximum = 1 },
        .{ .name = "radians", .minimum = 1, .maximum = 1 },
        .{ .name = "ceil", .minimum = 1, .maximum = 1 },
        .{ .name = "ceiling", .minimum = 1, .maximum = 1 },
        .{ .name = "floor", .minimum = 1, .maximum = 1 },
        .{ .name = "trunc", .minimum = 1, .maximum = 1 },
        .{ .name = "log", .minimum = 1, .maximum = 2 },
        .{ .name = "mod", .minimum = 2, .maximum = 2 },
        .{ .name = "pow", .minimum = 2, .maximum = 2 },
        .{ .name = "power", .minimum = 2, .maximum = 2 },
        .{ .name = "atan2", .minimum = 2, .maximum = 2 },
        .{ .name = "pi", .minimum = 0, .maximum = 0 },
    };
    for (entries) |entry| {
        if (std.ascii.eqlIgnoreCase(name, entry.name)) {
            return .{ entry.minimum, entry.maximum };
        }
    }
    return null;
}

//
// Returns the argument count range of a built-in aggregate function, or null when the name
// is no built-in aggregate. The min and max names read as aggregates with one argument and
// as scalar functions with more, which the callers decide by count.
//
pub fn builtin_aggregate_range(name: []const u8) ?[2]i32 {
    assert(name.len > 0);
    assert(name.len < 100);
    const entries = [_]struct {
        name: []const u8,
        minimum: i32,
        maximum: i32,
    }{
        .{ .name = "count", .minimum = 0, .maximum = 1 },
        .{ .name = "sum", .minimum = 1, .maximum = 1 },
        .{ .name = "total", .minimum = 1, .maximum = 1 },
        .{ .name = "avg", .minimum = 1, .maximum = 1 },
        .{ .name = "min", .minimum = 1, .maximum = 1 },
        .{ .name = "max", .minimum = 1, .maximum = 1 },
        .{ .name = "group_concat", .minimum = 1, .maximum = 2 },
        .{ .name = "string_agg", .minimum = 2, .maximum = 2 },
        .{ .name = "median", .minimum = 1, .maximum = 1 },
        .{ .name = "percentile", .minimum = 2, .maximum = 2 },
        .{ .name = "percentile_cont", .minimum = 2, .maximum = 2 },
        .{ .name = "percentile_disc", .minimum = 2, .maximum = 2 },
    };
    for (entries) |entry| {
        if (std.ascii.eqlIgnoreCase(name, entry.name)) {
            return .{ entry.minimum, entry.maximum };
        }
    }
    return null;
}

//
// Finds a registered scalar function by name and argument count, where a registration count
// of -1 matches any count. Returns its index in the registrations list.
//
pub fn find_user_function(database: *Database, name: []const u8, arg_count: usize) ?usize {
    assert(name.len > 0);
    assert(database.page_size >= 512);
    var fallback: ?usize = null;
    for (database.functions.items, 0..) |function, index| {
        if (!std.ascii.eqlIgnoreCase(function.name, name)) {
            continue;
        }
        if (function.arg_count == @as(i32, @intCast(arg_count))) {
            return index;
        }
        if (function.arg_count == -1) {
            fallback = index;
        }
    }
    return fallback;
}

//
// Finds a registered aggregate function by name and argument count, with -1 matching any
// count as a scalar registration does.
//
pub fn find_user_aggregate(database: *Database, name: []const u8, arg_count: usize) ?usize {
    assert(name.len > 0);
    assert(database.page_size >= 512);
    var fallback: ?usize = null;
    for (database.aggregates.items, 0..) |aggregate, index| {
        if (!std.ascii.eqlIgnoreCase(aggregate.name, name)) {
            continue;
        }
        if (aggregate.arg_count == @as(i32, @intCast(arg_count))) {
            return index;
        }
        if (aggregate.arg_count == -1) {
            fallback = index;
        }
    }
    return fallback;
}

//
// Returns whether a function call is an aggregate call in context: a built-in or registered
// aggregate name whose argument count fits the aggregate form. The min and max names with
// more than one argument are scalar.
//
pub fn is_aggregate_call(database: *Database, call: *const FunctionCall) bool {
    assert(call.name.len > 0);
    assert(database.page_size >= 512);
    if (find_user_aggregate(database, call.name, call.args.len) != null) {
        if (find_user_function(database, call.name, call.args.len) == null) {
            return true;
        }
    }
    if (builtin_aggregate_range(call.name)) |range| {
        const count: i32 = @intCast(call.args.len);
        if (call.star) {
            return std.ascii.eqlIgnoreCase(call.name, "count");
        }
        return count >= range[0] and count <= range[1];
    }
    return false;
}

//
// Returns whether an expression contains an aggregate call outside any subquery, which
// decides whether a select core groups its rows.
//
pub fn expr_contains_aggregate(database: *Database, expr: *const Expr) bool {
    assert(@sizeOf(Expr) > 0);
    assert(database.page_size >= 512);
    switch (expr.*) {
        .literal, .parameter, .column, .star => return false,
        .unary => |node| return expr_contains_aggregate(database, node.operand),
        .binary => |node| {
            if (expr_contains_aggregate(database, node.left)) {
                return true;
            }
            return expr_contains_aggregate(database, node.right);
        },
        .function => |*call| {
            if (is_aggregate_call(database, call)) {
                return true;
            }
            for (call.args) |arg| {
                if (expr_contains_aggregate(database, arg)) {
                    return true;
                }
            }
            if (call.filter) |filter| {
                return expr_contains_aggregate(database, filter);
            }
            return false;
        },
        .case_expr => |case_node| {
            if (case_node.base) |base| {
                if (expr_contains_aggregate(database, base)) {
                    return true;
                }
            }
            for (case_node.arms) |arm| {
                if (expr_contains_aggregate(database, arm.when_expr)) {
                    return true;
                }
                if (expr_contains_aggregate(database, arm.then_expr)) {
                    return true;
                }
            }
            if (case_node.else_expr) |else_expr| {
                return expr_contains_aggregate(database, else_expr);
            }
            return false;
        },
        .cast => |node| return expr_contains_aggregate(database, node.operand),
        .collate => |node| return expr_contains_aggregate(database, node.operand),
        .between => |node| {
            if (expr_contains_aggregate(database, node.value)) {
                return true;
            }
            if (expr_contains_aggregate(database, node.low)) {
                return true;
            }
            return expr_contains_aggregate(database, node.high);
        },
        .like => |node| {
            if (expr_contains_aggregate(database, node.value)) {
                return true;
            }
            return expr_contains_aggregate(database, node.pattern);
        },
        .in_list => |node| {
            if (expr_contains_aggregate(database, node.value)) {
                return true;
            }
            for (node.items) |item| {
                if (expr_contains_aggregate(database, item)) {
                    return true;
                }
            }
            return false;
        },
        .in_select => |node| return expr_contains_aggregate(database, node.value),
        .exists, .subquery => return false,
    }
}

//
// Resolves a column reference against relation columns without recording an error, giving
// the index or null and reporting ambiguity through the out parameter. Correlated lookup
// walks enclosing rows with this before it gives up.
//
pub fn resolve_column_quiet(
    cols: []const RelCol,
    qualifier: ?[]const u8,
    name: []const u8,
    ambiguous_out: *bool,
) ?usize {
    assert(name.len > 0);
    assert(cols.len < 1000000);
    ambiguous_out.* = false;
    var found: ?usize = null;
    for (cols, 0..) |column, index| {
        if (column.hidden) {
            continue;
        }
        if (column.qualified_only and qualifier == null) {
            continue;
        }
        if (qualifier) |qualifier_name| {
            if (!std.ascii.eqlIgnoreCase(column.qualifier, qualifier_name)) {
                continue;
            }
        }
        if (std.ascii.eqlIgnoreCase(column.name, name)) {
            if (found != null) {
                ambiguous_out.* = true;
                return null;
            }
            found = index;
        }
    }
    if (found) |index| {
        return index;
    }
    if (is_rowid_name(name)) {
        for (cols, 0..) |column, index| {
            if (!column.hidden) {
                continue;
            }
            if (column.qualified_only and qualifier == null) {
                continue;
            }
            if (qualifier) |qualifier_name| {
                if (!std.ascii.eqlIgnoreCase(column.qualifier, qualifier_name)) {
                    continue;
                }
            }
            if (found != null) {
                ambiguous_out.* = true;
                return null;
            }
            found = index;
        }
    }
    return found;
}

//
// Validates an expression against relation columns and the enclosing row chain: column
// references resolve, functions exist with fitting argument counts, aggregates stand only
// where allowed and window functions are rejected. Preparation and execution both run it, so
// errors surface at prepare time as they do in SQLite.
//
pub fn validate_expr(
    env: *const EvalEnv,
    cols: []const RelCol,
    outer: ?*const RowContext,
    expr: *const Expr,
    allow_aggregates: bool,
) Error!void {
    assert(@sizeOf(Expr) > 0);
    assert(env.database.page_size >= 512);
    const database = env.database;
    switch (expr.*) {
        .literal, .parameter => {},
        .star => {
            return fail(database, 1, "near \"*\": syntax error", .{});
        },
        .column => |ref| {
            var ambiguous = false;
            if (resolve_column_quiet(cols, ref.table, ref.name, &ambiguous) != null) {
                return;
            }
            if (ambiguous) {
                return fail(database, 1, "ambiguous column name: {s}", .{ref.name});
            }
            var level = outer;
            while (level) |context| {
                var outer_ambiguous = false;
                if (resolve_column_quiet(
                    context.cols,
                    ref.table,
                    ref.name,
                    &outer_ambiguous,
                ) != null) {
                    return;
                }
                if (outer_ambiguous) {
                    return fail(database, 1, "ambiguous column name: {s}", .{ref.name});
                }
                level = context.outer;
            }
            if (ref.table) |qualifier| {
                return fail(database, 1, "no such column: {s}.{s}", .{ qualifier, ref.name });
            }
            return fail(database, 1, "no such column: {s}", .{ref.name});
        },
        .unary => |node| {
            try validate_expr(env, cols, outer, node.operand, allow_aggregates);
        },
        .binary => |node| {
            try validate_expr(env, cols, outer, node.left, allow_aggregates);
            try validate_expr(env, cols, outer, node.right, allow_aggregates);
        },
        .function => |*call| {
            if (call.over) {
                return fail(database, 1, "window functions are not supported", .{});
            }
            const aggregate = is_aggregate_call(database, call);
            if (aggregate and !allow_aggregates) {
                return fail(database, 1, "misuse of aggregate: {s}()", .{call.name});
            }
            if (call.star and !std.ascii.eqlIgnoreCase(call.name, "count")) {
                return fail(
                    database,
                    1,
                    "wrong number of arguments to function {s}()",
                    .{call.name},
                );
            }
            if (call.distinct and !aggregate) {
                return fail(database, 1, "DISTINCT aggregates must have exactly one argument", .{});
            }
            const known = aggregate or
                find_user_function(database, call.name, call.args.len) != null or
                builtin_scalar_range(call.name) != null or
                std.ascii.eqlIgnoreCase(call.name, "min") or
                std.ascii.eqlIgnoreCase(call.name, "max");
            if (!known) {
                var any_count = false;
                for (database.functions.items) |function| {
                    if (std.ascii.eqlIgnoreCase(function.name, call.name)) {
                        any_count = true;
                    }
                }
                for (database.aggregates.items) |registered| {
                    if (std.ascii.eqlIgnoreCase(registered.name, call.name)) {
                        any_count = true;
                    }
                }
                if (any_count or builtin_scalar_range(call.name) != null or
                    builtin_aggregate_range(call.name) != null)
                {
                    return fail(
                        database,
                        1,
                        "wrong number of arguments to function {s}()",
                        .{call.name},
                    );
                }
                return fail(database, 1, "no such function: {s}", .{call.name});
            }
            if (!aggregate and find_user_function(database, call.name, call.args.len) == null) {
                if (builtin_scalar_range(call.name)) |range| {
                    const count: i32 = @intCast(call.args.len);
                    if (count < range[0] or (range[1] >= 0 and count > range[1])) {
                        return fail(
                            database,
                            1,
                            "wrong number of arguments to function {s}()",
                            .{call.name},
                        );
                    }
                }
            }
            // An aggregate's arguments hold no aggregate, while a scalar function's may
            // wherever the call itself may stand, as coalesce(min(x), 0) in a grouped select.
            for (call.args) |arg| {
                try validate_expr(env, cols, outer, arg, allow_aggregates and !aggregate);
            }
            if (call.filter) |filter| {
                if (!aggregate) {
                    return fail(database, 1, "FILTER clause on non-aggregate {s}()", .{call.name});
                }
                try validate_expr(env, cols, outer, filter, false);
            }
            if (call.order_by.len > 0 and !aggregate) {
                return fail(
                    database,
                    1,
                    "ORDER BY may not be used with non-aggregate {s}()",
                    .{call.name},
                );
            }
            for (call.order_by) |term| {
                try validate_expr(env, cols, outer, term.expr, false);
            }
        },
        .case_expr => |case_node| {
            if (case_node.base) |base| {
                try validate_expr(env, cols, outer, base, allow_aggregates);
            }
            for (case_node.arms) |arm| {
                try validate_expr(env, cols, outer, arm.when_expr, allow_aggregates);
                try validate_expr(env, cols, outer, arm.then_expr, allow_aggregates);
            }
            if (case_node.else_expr) |else_expr| {
                try validate_expr(env, cols, outer, else_expr, allow_aggregates);
            }
        },
        .cast => |node| try validate_expr(env, cols, outer, node.operand, allow_aggregates),
        .collate => |node| {
            if (!is_known_collation(node.collation)) {
                return fail(database, 1, "no such collation sequence: {s}", .{node.collation});
            }
            try validate_expr(env, cols, outer, node.operand, allow_aggregates);
        },
        .between => |node| {
            try validate_expr(env, cols, outer, node.value, allow_aggregates);
            try validate_expr(env, cols, outer, node.low, allow_aggregates);
            try validate_expr(env, cols, outer, node.high, allow_aggregates);
        },
        .like => |node| {
            try validate_expr(env, cols, outer, node.value, allow_aggregates);
            try validate_expr(env, cols, outer, node.pattern, allow_aggregates);
            if (node.escape) |escape| {
                try validate_expr(env, cols, outer, escape, allow_aggregates);
            }
        },
        .in_list => |node| {
            try validate_expr(env, cols, outer, node.value, allow_aggregates);
            for (node.items) |item| {
                try validate_expr(env, cols, outer, item, allow_aggregates);
            }
        },
        .in_select => |node| {
            try validate_expr(env, cols, outer, node.value, allow_aggregates);
            const outer_context = RowContext{
                .cols = cols,
                .values = &.{},
                .outer = outer,
            };
            const described = try describe_select(env, node.select, &outer_context);
            var relation = described;
            relation_deinit(database.allocator, &relation);
        },
        .exists => |select| {
            const outer_context = RowContext{
                .cols = cols,
                .values = &.{},
                .outer = outer,
            };
            const described = try describe_select(env, select, &outer_context);
            var relation = described;
            relation_deinit(database.allocator, &relation);
        },
        .subquery => |select| {
            const outer_context = RowContext{
                .cols = cols,
                .values = &.{},
                .outer = outer,
            };
            const described = try describe_select(env, select, &outer_context);
            var relation = described;
            relation_deinit(database.allocator, &relation);
        },
    }
}

//
// Returns whether a collation name is one of the three built-in sequences.
//
pub fn is_known_collation(name: []const u8) bool {
    assert(name.len > 0);
    assert(name.len < 100);
    return std.ascii.eqlIgnoreCase(name, "BINARY") or
        std.ascii.eqlIgnoreCase(name, "NOCASE") or
        std.ascii.eqlIgnoreCase(name, "RTRIM");
}

//
// Returns the affinity an expression carries into a comparison: a column gives its column
// affinity, a cast gives its type affinity, and most other expressions give none.
//
pub fn expr_affinity(cols: []const RelCol, outer: ?*const RowContext, expr: *const Expr) Affinity {
    assert(@sizeOf(Expr) > 0);
    assert(cols.len < 1000000);
    switch (expr.*) {
        .column => |ref| {
            var ambiguous = false;
            if (resolve_column_quiet(cols, ref.table, ref.name, &ambiguous)) |index| {
                return cols[index].affinity;
            }
            var level = outer;
            while (level) |context| {
                var outer_ambiguous = false;
                if (resolve_column_quiet(
                    context.cols,
                    ref.table,
                    ref.name,
                    &outer_ambiguous,
                )) |index| {
                    return context.cols[index].affinity;
                }
                level = context.outer;
            }
            return .blob;
        },
        .cast => |node| return affinity_of_type(node.type_name),
        .collate => |node| return expr_affinity(cols, outer, node.operand),
        else => return .blob,
    }
}

//
// Returns the collation an expression carries into a comparison or ordering: an explicit
// COLLATE first, then a column collation, then BINARY.
//
pub fn expr_collation(
    cols: []const RelCol,
    outer: ?*const RowContext,
    expr: *const Expr,
) []const u8 {
    assert(@sizeOf(Expr) > 0);
    assert(cols.len < 1000000);
    switch (expr.*) {
        .collate => |node| return node.collation,
        .column => |ref| {
            var ambiguous = false;
            if (resolve_column_quiet(cols, ref.table, ref.name, &ambiguous)) |index| {
                return cols[index].collation;
            }
            var level = outer;
            while (level) |context| {
                var outer_ambiguous = false;
                if (resolve_column_quiet(
                    context.cols,
                    ref.table,
                    ref.name,
                    &outer_ambiguous,
                )) |index| {
                    return context.cols[index].collation;
                }
                level = context.outer;
            }
            return "BINARY";
        },
        .cast => |node| return expr_collation(cols, outer, node.operand),
        else => return "BINARY",
    }
}

//
// Returns whether an expression carries an explicit COLLATE, which outranks a column
// collation from the other side of a comparison.
//
pub fn expr_has_explicit_collation(expr: *const Expr) bool {
    assert(@sizeOf(Expr) > 0);
    assert(@alignOf(Expr) >= 1);
    return expr.* == .collate;
}

//
// Evaluates an expression against a row and returns an owned value. The row may be null for
// expressions that name no column, and its outer chain serves correlated subqueries.
//
pub fn eval_expr(env: *const EvalEnv, row: ?*const RowContext, expr: *const Expr) Error!Value {
    assert(@sizeOf(Expr) > 0);
    assert(env.database.page_size >= 512);
    const allocator = env.database.allocator;
    switch (expr.*) {
        .literal => |value| return value_clone(allocator, value),
        .parameter => |index| {
            if (index >= 1 and index <= env.bindings.len) {
                return value_clone(allocator, env.bindings[index - 1]);
            }
            return .null;
        },
        .column => |ref| {
            var level = row;
            while (level) |context| {
                var ambiguous = false;
                if (resolve_column_quiet(context.cols, ref.table, ref.name, &ambiguous)) |index| {
                    if (index < context.values.len) {
                        return value_clone(allocator, context.values[index]);
                    }
                    return .null;
                }
                if (ambiguous) {
                    return fail(
                        env.database,
                        1,
                        "ambiguous column name: {s}",
                        .{ref.name},
                    );
                }
                level = context.outer;
            }
            if (ref.table) |qualifier| {
                return fail(env.database, 1, "no such column: {s}.{s}", .{ qualifier, ref.name });
            }
            return fail(env.database, 1, "no such column: {s}", .{ref.name});
        },
        .star => {
            return fail(env.database, 1, "near \"*\": syntax error", .{});
        },
        .unary => |node| {
            const operand = try eval_expr(env, row, node.operand);
            return eval_unary(env, node.op, operand);
        },
        .binary => |node| return eval_binary(env, row, node.op, node.left, node.right),
        .function => |*call| return eval_scalar_function(env, row, call),
        .case_expr => |case_node| {
            if (case_node.base) |base| {
                const base_value = try eval_expr(env, row, base);
                defer value_deinit(allocator, base_value);
                for (case_node.arms) |arm| {
                    const when_value = try eval_expr(env, row, arm.when_expr);
                    defer value_deinit(allocator, when_value);
                    const compared = try compare_for_equality(
                        env,
                        row,
                        base,
                        arm.when_expr,
                        base_value,
                        when_value,
                    );
                    if (compared) |equal| {
                        if (equal) {
                            return eval_expr(env, row, arm.then_expr);
                        }
                    }
                }
            } else {
                for (case_node.arms) |arm| {
                    const when_value = try eval_expr(env, row, arm.when_expr);
                    const truth = value_truth(when_value);
                    value_deinit(allocator, when_value);
                    if (truth) |is_true| {
                        if (is_true) {
                            return eval_expr(env, row, arm.then_expr);
                        }
                    }
                }
            }
            if (case_node.else_expr) |else_expr| {
                return eval_expr(env, row, else_expr);
            }
            return .null;
        },
        .cast => |node| {
            const operand = try eval_expr(env, row, node.operand);
            return cast_value(allocator, operand, node.type_name);
        },
        .collate => |node| return eval_expr(env, row, node.operand),
        .between => |node| {
            const value = try eval_expr(env, row, node.value);
            defer value_deinit(allocator, value);
            const low = try eval_expr(env, row, node.low);
            defer value_deinit(allocator, low);
            const high = try eval_expr(env, row, node.high);
            defer value_deinit(allocator, high);
            const above_low = try compare_values_affinity(
                env,
                row,
                node.value,
                node.low,
                value,
                low,
            );
            const below_high = try compare_values_affinity(
                env,
                row,
                node.value,
                node.high,
                value,
                high,
            );
            var result: ?bool = null;
            if (above_low) |low_order| {
                if (below_high) |high_order| {
                    result = low_order >= 0 and high_order <= 0;
                } else {
                    if (low_order < 0) {
                        result = false;
                    }
                }
            } else {
                if (below_high) |high_order| {
                    if (high_order > 0) {
                        result = false;
                    }
                }
            }
            if (node.negated) {
                if (result) |known| {
                    result = !known;
                }
            }
            return bool_value(result);
        },
        .like => |node| {
            const value = try eval_expr(env, row, node.value);
            defer value_deinit(allocator, value);
            const pattern = try eval_expr(env, row, node.pattern);
            defer value_deinit(allocator, pattern);
            var escape_byte: ?u8 = null;
            if (node.escape) |escape| {
                const escape_value = try eval_expr(env, row, escape);
                defer value_deinit(allocator, escape_value);
                const escape_text = try value_to_text(allocator, escape_value);
                if (escape_text) |text| {
                    defer allocator.free(text);
                    if (text.len != 1) {
                        return fail(
                            env.database,
                            1,
                            "ESCAPE expression must be a single character",
                            .{},
                        );
                    }
                    escape_byte = text[0];
                } else {
                    return .null;
                }
            }
            if (value == .null or pattern == .null) {
                return .null;
            }
            const value_text = (try value_to_text(allocator, value)).?;
            defer allocator.free(value_text);
            const pattern_text = (try value_to_text(allocator, pattern)).?;
            defer allocator.free(pattern_text);
            var matched = false;
            if (node.glob) {
                matched = glob_match(pattern_text, value_text);
            } else {
                matched = like_match(pattern_text, value_text, escape_byte);
            }
            if (node.negated) {
                matched = !matched;
            }
            return bool_value(matched);
        },
        .in_list => |node| {
            const value = try eval_expr(env, row, node.value);
            defer value_deinit(allocator, value);
            var saw_unknown = value == .null;
            for (node.items) |item| {
                const item_value = try eval_expr(env, row, item);
                defer value_deinit(allocator, item_value);
                const compared = try compare_for_equality(
                    env,
                    row,
                    node.value,
                    item,
                    value,
                    item_value,
                );
                if (compared) |equal| {
                    if (equal) {
                        return bool_value(!node.negated);
                    }
                } else {
                    saw_unknown = true;
                }
            }
            if (saw_unknown) {
                return .null;
            }
            return bool_value(node.negated);
        },
        .in_select => |node| {
            const value = try eval_expr(env, row, node.value);
            defer value_deinit(allocator, value);
            var relation = try execute_select(env, node.select, row);
            defer relation_deinit(allocator, &relation);
            var saw_unknown = value == .null;
            for (relation.rows.items) |relation_row| {
                if (relation_row.len == 0) {
                    continue;
                }
                const compared = try compare_for_equality(
                    env,
                    row,
                    node.value,
                    node.value,
                    value,
                    relation_row[0],
                );
                if (compared) |equal| {
                    if (equal) {
                        return bool_value(!node.negated);
                    }
                } else {
                    saw_unknown = true;
                }
            }
            if (saw_unknown) {
                return .null;
            }
            return bool_value(node.negated);
        },
        .exists => |select| {
            var relation = try execute_select(env, select, row);
            defer relation_deinit(allocator, &relation);
            return bool_value(relation.rows.items.len > 0);
        },
        .subquery => |select| {
            var relation = try execute_select(env, select, row);
            defer relation_deinit(allocator, &relation);
            if (relation.rows.items.len == 0) {
                return .null;
            }
            if (relation.rows.items[0].len == 0) {
                return .null;
            }
            return value_clone(allocator, relation.rows.items[0][0]);
        },
    }
}

//
// Returns the integer value of a truth result: one, zero or null for unknown.
//
pub fn bool_value(truth: ?bool) Value {
    assert(@intFromBool(truth != null) <= 1);
    assert(@sizeOf(Value) > 0);
    if (truth) |known| {
        if (known) {
            return .{ .integer = 1 };
        }
        return .{ .integer = 0 };
    }
    return .null;
}

//
// Applies a unary operator to an owned operand and returns the owned result, freeing the
// operand slice when the result replaces it.
//
pub fn eval_unary(env: *const EvalEnv, op: UnaryOp, operand: Value) Error!Value {
    assert(env.database.page_size >= 512);
    assert(@intFromEnum(op) <= 5);
    const allocator = env.database.allocator;
    switch (op) {
        .identity => return operand,
        .is_null => {
            const result = operand == .null;
            value_deinit(allocator, operand);
            return bool_value(result);
        },
        .is_not_null => {
            const result = operand != .null;
            value_deinit(allocator, operand);
            return bool_value(result);
        },
        .not_op => {
            const truth = value_truth(operand);
            value_deinit(allocator, operand);
            if (truth) |known| {
                return bool_value(!known);
            }
            return .null;
        },
        .bit_not => {
            const integer = value_to_integer(operand);
            value_deinit(allocator, operand);
            if (integer) |number| {
                return .{ .integer = ~number };
            }
            return .null;
        },
        .negate => {
            switch (operand) {
                .null => return .null,
                .integer => |number| {
                    if (number == std.math.minInt(i64)) {
                        return .{ .real = 9223372036854775808.0 };
                    }
                    return .{ .integer = -number };
                },
                .real => |number| return .{ .real = -number },
                .text, .blob => {
                    const bytes = switch (operand) {
                        .text => |text| text,
                        .blob => |blob| blob,
                        else => unreachable,
                    };
                    const parsed = parse_number_prefix(bytes);
                    value_deinit(allocator, operand);
                    if (parsed) |number| {
                        if (number.integer) |integer| {
                            if (integer == std.math.minInt(i64)) {
                                return .{ .real = 9223372036854775808.0 };
                            }
                            return .{ .integer = -integer };
                        }
                        return .{ .real = -number.real };
                    }
                    return .{ .integer = 0 };
                },
            }
        },
    }
}

//
// Evaluates a binary expression: the logical operators short-circuit through three-valued
// logic, comparisons apply affinity and collation, and the rest convert their operands as
// arithmetic, concatenation or bitwise operators do.
//
pub fn eval_binary(
    env: *const EvalEnv,
    row: ?*const RowContext,
    op: BinaryOp,
    left_expr: *const Expr,
    right_expr: *const Expr,
) Error!Value {
    assert(env.database.page_size >= 512);
    assert(@intFromEnum(op) <= 19);
    const allocator = env.database.allocator;
    if (op == .and_op or op == .or_op) {
        const left = try eval_expr(env, row, left_expr);
        const left_truth = value_truth(left);
        value_deinit(allocator, left);
        if (op == .and_op and left_truth != null and !left_truth.?) {
            return bool_value(false);
        }
        if (op == .or_op and left_truth != null and left_truth.?) {
            return bool_value(true);
        }
        const right = try eval_expr(env, row, right_expr);
        const right_truth = value_truth(right);
        value_deinit(allocator, right);
        if (op == .and_op) {
            if (right_truth != null and !right_truth.?) {
                return bool_value(false);
            }
            if (left_truth != null and right_truth != null) {
                return bool_value(true);
            }
            return .null;
        }
        if (right_truth != null and right_truth.?) {
            return bool_value(true);
        }
        if (left_truth != null and right_truth != null) {
            return bool_value(false);
        }
        return .null;
    }
    const left = try eval_expr(env, row, left_expr);
    errdefer value_deinit(allocator, left);
    const right = try eval_expr(env, row, right_expr);
    errdefer value_deinit(allocator, right);
    switch (op) {
        .equal, .not_equal, .less, .less_equal, .greater, .greater_equal => {
            const order = try compare_values_affinity(
                env,
                row,
                left_expr,
                right_expr,
                left,
                right,
            );
            value_deinit(allocator, left);
            value_deinit(allocator, right);
            if (order) |compared| {
                switch (op) {
                    .equal => return bool_value(compared == 0),
                    .not_equal => return bool_value(compared != 0),
                    .less => return bool_value(compared < 0),
                    .less_equal => return bool_value(compared <= 0),
                    .greater => return bool_value(compared > 0),
                    .greater_equal => return bool_value(compared >= 0),
                    else => unreachable,
                }
            }
            return .null;
        },
        .is_op, .is_not_op => {
            var equal = false;
            if (left == .null or right == .null) {
                equal = left == .null and right == .null;
            } else {
                const order = try compare_values_affinity(
                    env,
                    row,
                    left_expr,
                    right_expr,
                    left,
                    right,
                );
                equal = order != null and order.? == 0;
            }
            value_deinit(allocator, left);
            value_deinit(allocator, right);
            if (op == .is_op) {
                return bool_value(equal);
            }
            return bool_value(!equal);
        },
        .concat => {
            if (left == .null or right == .null) {
                value_deinit(allocator, left);
                value_deinit(allocator, right);
                return .null;
            }
            const left_text = (try value_to_text(allocator, left)).?;
            defer allocator.free(left_text);
            const right_text = (try value_to_text(allocator, right)).?;
            defer allocator.free(right_text);
            value_deinit(allocator, left);
            value_deinit(allocator, right);
            const joined = try std.mem.concat(allocator, u8, &.{ left_text, right_text });
            return .{ .text = joined };
        },
        .add, .subtract, .multiply, .divide, .remainder => {
            return arithmetic_values(env, op, left, right);
        },
        .bit_and, .bit_or, .shift_left, .shift_right => {
            const left_integer = value_to_integer(left);
            const right_integer = value_to_integer(right);
            value_deinit(allocator, left);
            value_deinit(allocator, right);
            if (left_integer == null or right_integer == null) {
                return .null;
            }
            const left_number = left_integer.?;
            const right_number = right_integer.?;
            switch (op) {
                .bit_and => return .{ .integer = left_number & right_number },
                .bit_or => return .{ .integer = left_number | right_number },
                .shift_left => return .{ .integer = shift_left_value(left_number, right_number) },
                .shift_right => {
                    return .{ .integer = shift_right_value(left_number, right_number) };
                },
                else => unreachable,
            }
        },
        .and_op, .or_op => unreachable,
    }
}

//
// Shifts an integer left by a count the way SQLite does: a negative count shifts right, and
// a count of 64 or more gives zero.
//
pub fn shift_left_value(value: i64, count: i64) i64 {
    assert(@sizeOf(i64) == 8);
    assert(@intFromBool(count < 0) <= 1);
    if (count < 0) {
        return shift_right_value(value, -count);
    }
    if (count >= 64) {
        return 0;
    }
    const shift: u6 = @intCast(count);
    return value << shift;
}

//
// Shifts an integer right arithmetically by a count: a negative count shifts left, and a
// count of 64 or more gives the sign extended to every bit.
//
pub fn shift_right_value(value: i64, count: i64) i64 {
    assert(@sizeOf(i64) == 8);
    assert(@intFromBool(count < 0) <= 1);
    if (count < 0) {
        if (count == std.math.minInt(i64)) {
            return 0;
        }
        return shift_left_value(value, -count);
    }
    if (count >= 64) {
        if (value < 0) {
            return -1;
        }
        return 0;
    }
    const shift: u6 = @intCast(count);
    return value >> shift;
}

//
// Compares two borrowed values after the affinity conversion their expressions call for and
// returns the order, or null when either value is null. Copies carry the conversion so the
// borrowed values stay untouched.
//
pub fn compare_values_affinity(
    env: *const EvalEnv,
    row: ?*const RowContext,
    left_expr: *const Expr,
    right_expr: *const Expr,
    left: Value,
    right: Value,
) Error!?i32 {
    assert(env.database.page_size >= 512);
    assert(@sizeOf(Expr) > 0);
    if (left == .null or right == .null) {
        return null;
    }
    const allocator = env.database.allocator;
    var left_cols: []const RelCol = &.{};
    var left_outer: ?*const RowContext = null;
    if (row) |context| {
        left_cols = context.cols;
        left_outer = context.outer;
    }
    const left_affinity = expr_affinity(left_cols, left_outer, left_expr);
    const right_affinity = expr_affinity(left_cols, left_outer, right_expr);
    var left_value = try value_clone(allocator, left);
    errdefer value_deinit(allocator, left_value);
    var right_value = try value_clone(allocator, right);
    errdefer value_deinit(allocator, right_value);
    const left_numeric = left_affinity == .numeric or left_affinity == .integer or
        left_affinity == .real;
    const right_numeric = right_affinity == .numeric or right_affinity == .integer or
        right_affinity == .real;
    if (left_numeric and !right_numeric) {
        right_value = try apply_affinity(allocator, right_value, .numeric);
    } else {
        if (right_numeric and !left_numeric) {
            left_value = try apply_affinity(allocator, left_value, .numeric);
        } else {
            if (left_affinity == .text and right_affinity == .blob) {
                right_value = try apply_affinity(allocator, right_value, .text);
            } else {
                if (right_affinity == .text and left_affinity == .blob) {
                    left_value = try apply_affinity(allocator, left_value, .text);
                }
            }
        }
    }
    var collation = expr_collation(left_cols, left_outer, left_expr);
    if (expr_has_explicit_collation(right_expr) and
        !expr_has_explicit_collation(left_expr))
    {
        collation = expr_collation(left_cols, left_outer, right_expr);
    } else {
        if (std.mem.eql(u8, collation, "BINARY")) {
            const right_collation = expr_collation(left_cols, left_outer, right_expr);
            if (!std.mem.eql(u8, right_collation, "BINARY")) {
                collation = right_collation;
            }
        }
    }
    const order = compare_values(left_value, right_value, collation);
    value_deinit(allocator, left_value);
    value_deinit(allocator, right_value);
    return order;
}

//
// Compares two borrowed values for equality with affinity applied, giving null when either
// side is null, which case, in-list and join conditions share.
//
pub fn compare_for_equality(
    env: *const EvalEnv,
    row: ?*const RowContext,
    left_expr: *const Expr,
    right_expr: *const Expr,
    left: Value,
    right: Value,
) Error!?bool {
    assert(env.database.page_size >= 512);
    assert(@sizeOf(Expr) > 0);
    const order = try compare_values_affinity(env, row, left_expr, right_expr, left, right);
    if (order) |compared| {
        return compared == 0;
    }
    return null;
}

//
// Applies an arithmetic operator to two owned values and returns the owned result. Integer
// arithmetic that overflows becomes real, division and remainder by zero give null, and
// text operands convert by the number at their start.
//
pub fn arithmetic_values(
    env: *const EvalEnv,
    op: BinaryOp,
    left: Value,
    right: Value,
) Error!Value {
    assert(env.database.page_size >= 512);
    assert(@intFromEnum(op) <= 19);
    const allocator = env.database.allocator;
    defer value_deinit(allocator, left);
    defer value_deinit(allocator, right);
    if (left == .null or right == .null) {
        return .null;
    }
    const left_number = numeric_operand(left);
    const right_number = numeric_operand(right);
    if (left_number.integer != null and right_number.integer != null) {
        const left_integer = left_number.integer.?;
        const right_integer = right_number.integer.?;
        switch (op) {
            .add => {
                const wide: i128 = @as(i128, left_integer) + @as(i128, right_integer);
                return wide_integer_value(wide);
            },
            .subtract => {
                const wide: i128 = @as(i128, left_integer) - @as(i128, right_integer);
                return wide_integer_value(wide);
            },
            .multiply => {
                const wide: i128 = @as(i128, left_integer) * @as(i128, right_integer);
                return wide_integer_value(wide);
            },
            .divide => {
                if (right_integer == 0) {
                    return .null;
                }
                if (left_integer == std.math.minInt(i64) and right_integer == -1) {
                    return .{ .real = 9223372036854775808.0 };
                }
                return .{ .integer = @divTrunc(left_integer, right_integer) };
            },
            .remainder => {
                if (right_integer == 0) {
                    return .null;
                }
                if (right_integer == -1) {
                    return .{ .integer = 0 };
                }
                return .{ .integer = @rem(left_integer, right_integer) };
            },
            else => unreachable,
        }
    }
    const left_real = left_number.real;
    const right_real = right_number.real;
    switch (op) {
        .add => return real_value(left_real + right_real),
        .subtract => return real_value(left_real - right_real),
        .multiply => return real_value(left_real * right_real),
        .divide => {
            if (right_real == 0) {
                return .null;
            }
            return real_value(left_real / right_real);
        },
        .remainder => {
            if (right_integer_value(right_number) == 0) {
                return .null;
            }
            const left_truncated = real_to_integer(left_real);
            const right_truncated = right_integer_value(right_number);
            if (right_truncated == -1) {
                return .{ .integer = 0 };
            }
            return .{ .integer = @rem(left_truncated, right_truncated) };
        },
        else => unreachable,
    }
}

//
// A numeric operand read from a value: the integer when the value is whole, and the real
// form either way.
//
pub const NumericOperand = struct {
    integer: ?i64,
    real: f64,
};

//
// Reads a value as a numeric operand for arithmetic: numbers pass through and text or blob
// bytes convert by the number at their start, with zero when there is none.
//
pub fn numeric_operand(value: Value) NumericOperand {
    assert(value != .null);
    assert(value != .real or !std.math.isNan(value.real));
    switch (value) {
        .integer => |number| return .{
            .integer = number,
            .real = @floatFromInt(number),
        },
        .real => |number| return .{
            .integer = null,
            .real = number,
        },
        .text => |bytes| return text_numeric_operand(bytes),
        .blob => |bytes| return text_numeric_operand(bytes),
        .null => unreachable,
    }
}

//
// Reads text as a numeric operand by the number at its start.
//
pub fn text_numeric_operand(text: []const u8) NumericOperand {
    assert(text.len < 100000000);
    assert(@sizeOf(NumericOperand) > 0);
    const parsed = parse_number_prefix(text) orelse return .{
        .integer = 0,
        .real = 0,
    };
    return .{
        .integer = parsed.integer,
        .real = parsed.real,
    };
}

//
// Returns the integer truncation of a numeric operand, for the remainder operator whose
// operands SQLite truncates before dividing.
//
pub fn right_integer_value(operand: NumericOperand) i64 {
    assert(!std.math.isNan(operand.real));
    assert(@sizeOf(NumericOperand) > 0);
    if (operand.integer) |integer| {
        return integer;
    }
    return real_to_integer(operand.real);
}

//
// Returns a wide integer result as an integer value when it fits and as a real value when
// arithmetic overflowed the integer range.
//
pub fn wide_integer_value(wide: i128) Value {
    assert(@sizeOf(i128) == 16);
    assert(@intFromBool(wide == 0) <= 1);
    if (wide >= std.math.minInt(i64) and wide <= std.math.maxInt(i64)) {
        return .{ .integer = @intCast(wide) };
    }
    return .{ .real = @floatFromInt(wide) };
}

//
// Returns a real result as a value, turning a not-a-number result into null as SQLite does.
//
pub fn real_value(number: f64) Value {
    assert(@sizeOf(f64) == 8);
    assert(@intFromBool(number == 0) <= 1);
    if (std.math.isNan(number)) {
        return .null;
    }
    return .{ .real = number };
}

//
// Matches text against a LIKE pattern where percent matches any run, underscore matches one
// character and ASCII letters compare without case. An escape byte makes the next pattern
// byte literal.
//
pub fn like_match(pattern: []const u8, text: []const u8, escape: ?u8) bool {
    assert(pattern.len < 100000000);
    assert(text.len < 100000000);
    return like_match_at(pattern, 0, text, 0, escape);
}

//
// Matches a LIKE pattern from given positions, recursing at each percent to try every split
// of the remaining text.
//
pub fn like_match_at(
    pattern: []const u8,
    pattern_index: usize,
    text: []const u8,
    text_index: usize,
    escape: ?u8,
) bool {
    assert(pattern_index <= pattern.len);
    assert(text_index <= text.len);
    var pattern_pos = pattern_index;
    var text_pos = text_index;
    while (pattern_pos < pattern.len) {
        const pattern_byte = pattern[pattern_pos];
        if (escape != null and pattern_byte == escape.?) {
            if (pattern_pos + 1 >= pattern.len) {
                return false;
            }
            if (text_pos >= text.len) {
                return false;
            }
            if (std.ascii.toUpper(pattern[pattern_pos + 1]) !=
                std.ascii.toUpper(text[text_pos]))
            {
                return false;
            }
            pattern_pos += 2;
            text_pos += 1;
            continue;
        }
        if (pattern_byte == '%') {
            var skip = text_pos;
            while (skip <= text.len) : (skip += 1) {
                if (like_match_at(pattern, pattern_pos + 1, text, skip, escape)) {
                    return true;
                }
            }
            return false;
        }
        if (text_pos >= text.len) {
            return false;
        }
        if (pattern_byte == '_') {
            text_pos += utf8_sequence_length(text, text_pos);
            pattern_pos += 1;
            continue;
        }
        if (std.ascii.toUpper(pattern_byte) != std.ascii.toUpper(text[text_pos])) {
            return false;
        }
        pattern_pos += 1;
        text_pos += 1;
    }
    return text_pos == text.len;
}

//
// Returns the byte length of the UTF-8 sequence starting at a position, or one for a byte
// that starts no valid sequence.
//
pub fn utf8_sequence_length(text: []const u8, index: usize) usize {
    assert(index < text.len);
    assert(text.len < 100000000);
    const length = std.unicode.utf8ByteSequenceLength(text[index]) catch return 1;
    if (index + length > text.len) {
        return 1;
    }
    _ = std.unicode.utf8Decode(text[index .. index + length]) catch return 1;
    return length;
}

//
// Matches text against a GLOB pattern where star matches any run, question mark matches one
// character and bracket groups match one character from a set or range, with case kept.
//
pub fn glob_match(pattern: []const u8, text: []const u8) bool {
    assert(pattern.len < 100000000);
    assert(text.len < 100000000);
    return glob_match_at(pattern, 0, text, 0);
}

//
// Matches a GLOB pattern from given positions, recursing at each star.
//
pub fn glob_match_at(
    pattern: []const u8,
    pattern_index: usize,
    text: []const u8,
    text_index: usize,
) bool {
    assert(pattern_index <= pattern.len);
    assert(text_index <= text.len);
    var pattern_pos = pattern_index;
    var text_pos = text_index;
    while (pattern_pos < pattern.len) {
        const pattern_byte = pattern[pattern_pos];
        if (pattern_byte == '*') {
            var skip = text_pos;
            while (skip <= text.len) : (skip += 1) {
                if (glob_match_at(pattern, pattern_pos + 1, text, skip)) {
                    return true;
                }
            }
            return false;
        }
        if (text_pos >= text.len) {
            return false;
        }
        if (pattern_byte == '?') {
            text_pos += utf8_sequence_length(text, text_pos);
            pattern_pos += 1;
            continue;
        }
        if (pattern_byte == '[') {
            const class = glob_class_match(pattern, pattern_pos, text[text_pos]);
            if (class.end == pattern_pos) {
                if (text[text_pos] != '[') {
                    return false;
                }
                pattern_pos += 1;
                text_pos += 1;
                continue;
            }
            if (!class.matched) {
                return false;
            }
            pattern_pos = class.end;
            text_pos += 1;
            continue;
        }
        if (pattern_byte != text[text_pos]) {
            return false;
        }
        pattern_pos += 1;
        text_pos += 1;
    }
    return text_pos == text.len;
}

//
// The outcome of reading a GLOB bracket group: where the group ends in the pattern and
// whether the byte matched it. An end equal to the group start means no well-formed group
// stood there.
//
pub const GlobClass = struct {
    end: usize,
    matched: bool,
};

//
// Reads a GLOB bracket group at a pattern position and tests a byte against its set, ranges
// and optional negation.
//
pub fn glob_class_match(pattern: []const u8, start: usize, byte: u8) GlobClass {
    assert(start < pattern.len);
    assert(pattern[start] == '[');
    var index = start + 1;
    var negated = false;
    if (index < pattern.len and pattern[index] == '^') {
        negated = true;
        index += 1;
    }
    var matched = false;
    var first = true;
    while (index < pattern.len) {
        if (pattern[index] == ']' and !first) {
            if (negated) {
                matched = !matched;
            }
            return .{
                .end = index + 1,
                .matched = matched,
            };
        }
        first = false;
        if (index + 2 < pattern.len and pattern[index + 1] == '-' and pattern[index + 2] != ']') {
            if (byte >= pattern[index] and byte <= pattern[index + 2]) {
                matched = true;
            }
            index += 3;
            continue;
        }
        if (pattern[index] == byte) {
            matched = true;
        }
        index += 1;
    }
    return .{
        .end = start,
        .matched = false,
    };
}

//
// Evaluates a scalar function call and returns an owned value. The short-circuit functions
// evaluate only the arguments they need; a registered function wins over a built-in of the
// same name; an aggregate name here is a misuse error.
//
pub fn eval_scalar_function(
    env: *const EvalEnv,
    row: ?*const RowContext,
    call: *const FunctionCall,
) Error!Value {
    assert(call.name.len > 0);
    assert(env.database.page_size >= 512);
    const database = env.database;
    const allocator = database.allocator;
    if (call.over) {
        return fail(database, 1, "window functions are not supported", .{});
    }
    if (is_aggregate_call(database, call)) {
        return fail(database, 1, "misuse of aggregate: {s}()", .{call.name});
    }
    if (std.ascii.eqlIgnoreCase(call.name, "coalesce") or
        std.ascii.eqlIgnoreCase(call.name, "ifnull"))
    {
        for (call.args) |arg| {
            const value = try eval_expr(env, row, arg);
            if (value != .null) {
                return value;
            }
        }
        return .null;
    }
    if (std.ascii.eqlIgnoreCase(call.name, "iif")) {
        if (call.args.len < 2) {
            return fail(database, 1, "wrong number of arguments to function iif()", .{});
        }
        const condition = try eval_expr(env, row, call.args[0]);
        const truth = value_truth(condition);
        value_deinit(allocator, condition);
        if (truth != null and truth.?) {
            return eval_expr(env, row, call.args[1]);
        }
        if (call.args.len > 2) {
            return eval_expr(env, row, call.args[2]);
        }
        return .null;
    }
    if (std.ascii.eqlIgnoreCase(call.name, "nullif")) {
        if (call.args.len != 2) {
            return fail(database, 1, "wrong number of arguments to function nullif()", .{});
        }
        const first = try eval_expr(env, row, call.args[0]);
        errdefer value_deinit(allocator, first);
        const second = try eval_expr(env, row, call.args[1]);
        defer value_deinit(allocator, second);
        const compared = try compare_for_equality(
            env,
            row,
            call.args[0],
            call.args[1],
            first,
            second,
        );
        if (compared != null and compared.?) {
            value_deinit(allocator, first);
            return .null;
        }
        return first;
    }
    var args: std.ArrayList(Value) = .empty;
    defer {
        for (args.items) |arg| {
            value_deinit(allocator, arg);
        }
        args.deinit(allocator);
    }
    for (call.args) |arg| {
        const value = try eval_expr(env, row, arg);
        try args.append(allocator, value);
    }
    if (find_user_function(database, call.name, call.args.len)) |index| {
        const function = database.functions.items[index];
        const result = function.call(function.context, args.items) catch |err| {
            if (err == error.OutOfMemory) {
                return error.OutOfMemory;
            }
            if (database.last_error == null) {
                return fail(database, 1, "user-defined function raised exception", .{});
            }
            return error.SqliteError;
        };
        if (result == .real and std.math.isNan(result.real)) {
            return .null;
        }
        return result;
    }
    return eval_builtin_scalar(env, call.name, args.items);
}

//
// Evaluates a built-in scalar function over evaluated borrowed arguments and returns an
// owned value. An unknown name or a wrong argument count gives the SQLite error for it.
//
pub fn eval_builtin_scalar(
    env: *const EvalEnv,
    name: []const u8,
    args: []const Value,
) Error!Value {
    assert(name.len > 0);
    assert(env.database.page_size >= 512);
    const database = env.database;
    const allocator = database.allocator;
    if (std.ascii.eqlIgnoreCase(name, "min") or std.ascii.eqlIgnoreCase(name, "max")) {
        if (args.len == 0) {
            return fail(database, 1, "wrong number of arguments to function {s}()", .{name});
        }
        for (args) |arg| {
            if (arg == .null) {
                return .null;
            }
        }
        var best = args[0];
        for (args[1..]) |arg| {
            const order = compare_values(arg, best, "BINARY");
            if (std.ascii.eqlIgnoreCase(name, "min") and order < 0) {
                best = arg;
            }
            if (std.ascii.eqlIgnoreCase(name, "max") and order > 0) {
                best = arg;
            }
        }
        return value_clone(allocator, best);
    }
    if (builtin_scalar_range(name)) |range| {
        const count: i32 = @intCast(args.len);
        if (count < range[0] or (range[1] >= 0 and count > range[1])) {
            return fail(database, 1, "wrong number of arguments to function {s}()", .{name});
        }
    } else {
        return fail(database, 1, "no such function: {s}", .{name});
    }
    if (is_date_function_name(name)) {
        return eval_date_function(env, name, args);
    }
    if (eval_math_function(name, args)) |result| {
        return result;
    }
    if (std.ascii.eqlIgnoreCase(name, "abs")) {
        if (args[0] == .null) {
            return .null;
        }
        const operand = numeric_operand(args[0]);
        if (operand.integer) |integer| {
            if (integer == std.math.minInt(i64)) {
                return fail(database, 1, "integer overflow", .{});
            }
            if (integer < 0) {
                return .{ .integer = -integer };
            }
            return .{ .integer = integer };
        }
        return .{ .real = @abs(operand.real) };
    }
    if (std.ascii.eqlIgnoreCase(name, "sign")) {
        if (args[0] == .null) {
            return .null;
        }
        switch (args[0]) {
            .text => |bytes| {
                if (!is_well_formed_number(bytes)) {
                    return .null;
                }
            },
            .blob => |bytes| {
                if (!is_well_formed_number(bytes)) {
                    return .null;
                }
            },
            else => {},
        }
        const operand = numeric_operand(args[0]);
        if (operand.real > 0) {
            return .{ .integer = 1 };
        }
        if (operand.real < 0) {
            return .{ .integer = -1 };
        }
        return .{ .integer = 0 };
    }
    if (std.ascii.eqlIgnoreCase(name, "length")) {
        if (args[0] == .null) {
            return .null;
        }
        if (args[0] == .blob) {
            return .{ .integer = @intCast(args[0].blob.len) };
        }
        const text = (try value_to_text(allocator, args[0])).?;
        defer allocator.free(text);
        return .{ .integer = @intCast(utf8_char_count(text)) };
    }
    if (std.ascii.eqlIgnoreCase(name, "octet_length")) {
        if (args[0] == .null) {
            return .null;
        }
        const text = (try value_to_text(allocator, args[0])).?;
        defer allocator.free(text);
        return .{ .integer = @intCast(text.len) };
    }
    if (std.ascii.eqlIgnoreCase(name, "lower") or std.ascii.eqlIgnoreCase(name, "upper")) {
        if (args[0] == .null) {
            return .null;
        }
        const text = (try value_to_text(allocator, args[0])).?;
        for (text) |*byte| {
            if (std.ascii.eqlIgnoreCase(name, "lower")) {
                byte.* = std.ascii.toLower(byte.*);
            } else {
                byte.* = std.ascii.toUpper(byte.*);
            }
        }
        if (args[0] == .blob) {
            return .{ .blob = text };
        }
        return .{ .text = text };
    }
    if (std.ascii.eqlIgnoreCase(name, "trim") or std.ascii.eqlIgnoreCase(name, "ltrim") or
        std.ascii.eqlIgnoreCase(name, "rtrim"))
    {
        if (args[0] == .null) {
            return .null;
        }
        var characters: []const u8 = " ";
        var owned_characters: ?[]u8 = null;
        defer if (owned_characters) |text| allocator.free(text);
        if (args.len > 1) {
            if (args[1] == .null) {
                return .null;
            }
            owned_characters = try value_to_text(allocator, args[1]);
            characters = owned_characters.?;
        }
        const text = (try value_to_text(allocator, args[0])).?;
        defer allocator.free(text);
        var trimmed: []const u8 = text;
        if (!std.ascii.eqlIgnoreCase(name, "rtrim")) {
            trimmed = std.mem.trimStart(u8, trimmed, characters);
        }
        if (!std.ascii.eqlIgnoreCase(name, "ltrim")) {
            trimmed = std.mem.trimEnd(u8, trimmed, characters);
        }
        const result = try allocator.dupe(u8, trimmed);
        if (args[0] == .blob) {
            return .{ .blob = result };
        }
        return .{ .text = result };
    }
    if (std.ascii.eqlIgnoreCase(name, "substr") or std.ascii.eqlIgnoreCase(name, "substring")) {
        return eval_substr(env, args);
    }
    if (std.ascii.eqlIgnoreCase(name, "replace")) {
        for (args) |arg| {
            if (arg == .null) {
                return .null;
            }
        }
        const text = (try value_to_text(allocator, args[0])).?;
        defer allocator.free(text);
        const pattern = (try value_to_text(allocator, args[1])).?;
        defer allocator.free(pattern);
        const replacement = (try value_to_text(allocator, args[2])).?;
        defer allocator.free(replacement);
        if (pattern.len == 0) {
            const result = try allocator.dupe(u8, text);
            if (args[0] == .blob) {
                return .{ .blob = result };
            }
            return .{ .text = result };
        }
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(allocator);
        var index: usize = 0;
        while (index < text.len) {
            if (index + pattern.len <= text.len and
                std.mem.eql(u8, text[index .. index + pattern.len], pattern))
            {
                try out.appendSlice(allocator, replacement);
                index += pattern.len;
            } else {
                try out.append(allocator, text[index]);
                index += 1;
            }
        }
        const result = try out.toOwnedSlice(allocator);
        if (args[0] == .blob) {
            return .{ .blob = result };
        }
        return .{ .text = result };
    }
    if (std.ascii.eqlIgnoreCase(name, "instr")) {
        if (args[0] == .null or args[1] == .null) {
            return .null;
        }
        const text = (try value_to_text(allocator, args[0])).?;
        defer allocator.free(text);
        const pattern = (try value_to_text(allocator, args[1])).?;
        defer allocator.free(pattern);
        if (pattern.len == 0) {
            return .{ .integer = 1 };
        }
        const found = std.mem.indexOf(u8, text, pattern) orelse {
            return .{ .integer = 0 };
        };
        if (args[0] == .blob) {
            return .{ .integer = @intCast(found + 1) };
        }
        return .{ .integer = @intCast(utf8_char_count(text[0..found]) + 1) };
    }
    if (std.ascii.eqlIgnoreCase(name, "round")) {
        if (args[0] == .null) {
            return .null;
        }
        var digits: i64 = 0;
        if (args.len > 1) {
            if (args[1] == .null) {
                return .null;
            }
            digits = value_to_integer(args[1]).?;
        }
        const number = value_to_real(args[0]).?;
        return .{ .real = round_half_away(number, digits) };
    }
    if (std.ascii.eqlIgnoreCase(name, "typeof")) {
        const text = try allocator.dupe(u8, value_type_name(args[0]));
        return .{ .text = text };
    }
    if (std.ascii.eqlIgnoreCase(name, "hex")) {
        if (args[0] == .null) {
            return .null;
        }
        const text = (try value_to_text(allocator, args[0])).?;
        defer allocator.free(text);
        const encoded = try hex_encode(allocator, text);
        for (encoded) |*byte| {
            byte.* = std.ascii.toUpper(byte.*);
        }
        return .{ .text = encoded };
    }
    if (std.ascii.eqlIgnoreCase(name, "unhex")) {
        if (args[0] == .null) {
            return .null;
        }
        const text = (try value_to_text(allocator, args[0])).?;
        defer allocator.free(text);
        var ignore: []const u8 = "";
        var owned_ignore: ?[]u8 = null;
        defer if (owned_ignore) |bytes| allocator.free(bytes);
        if (args.len > 1) {
            if (args[1] == .null) {
                return .null;
            }
            owned_ignore = try value_to_text(allocator, args[1]);
            ignore = owned_ignore.?;
        }
        var cleaned: std.ArrayList(u8) = .empty;
        defer cleaned.deinit(allocator);
        for (text) |byte| {
            if (std.mem.indexOfScalar(u8, ignore, byte) == null) {
                try cleaned.append(allocator, byte);
            }
        }
        const decoded = hex_decode(allocator, cleaned.items) catch |err| {
            if (err == error.OutOfMemory) {
                return error.OutOfMemory;
            }
            return .null;
        };
        return .{ .blob = decoded };
    }
    if (std.ascii.eqlIgnoreCase(name, "quote")) {
        const text = try value_literal_text(allocator, args[0]);
        return .{ .text = text };
    }
    if (std.ascii.eqlIgnoreCase(name, "randomblob") or
        std.ascii.eqlIgnoreCase(name, "zeroblob"))
    {
        if (args[0] == .null) {
            return .null;
        }
        var count = value_to_integer(args[0]).?;
        if (std.ascii.eqlIgnoreCase(name, "randomblob") and count < 1) {
            count = 1;
        }
        if (count < 0) {
            count = 0;
        }
        if (count > 1000000000) {
            return fail(database, 18, "string or blob too big", .{});
        }
        const bytes = try allocator.alloc(u8, @intCast(count));
        if (std.ascii.eqlIgnoreCase(name, "zeroblob")) {
            @memset(bytes, 0);
        } else {
            var index: usize = 0;
            while (index < bytes.len) {
                var random = next_random(database);
                var byte_count: usize = 0;
                while (byte_count < 8 and index < bytes.len) : (byte_count += 1) {
                    bytes[index] = @truncate(random);
                    random >>= 8;
                    index += 1;
                }
            }
        }
        return .{ .blob = bytes };
    }
    if (std.ascii.eqlIgnoreCase(name, "char")) {
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(allocator);
        for (args) |arg| {
            if (arg == .null) {
                continue;
            }
            const code = value_to_integer(arg).?;
            if (code < 0 or code > 0x10ffff) {
                continue;
            }
            var buffer: [4]u8 = undefined;
            const length = std.unicode.utf8Encode(@intCast(code), &buffer) catch continue;
            try out.appendSlice(allocator, buffer[0..length]);
        }
        return .{ .text = try out.toOwnedSlice(allocator) };
    }
    if (std.ascii.eqlIgnoreCase(name, "unicode")) {
        if (args[0] == .null) {
            return .null;
        }
        const text = (try value_to_text(allocator, args[0])).?;
        defer allocator.free(text);
        if (text.len == 0) {
            return .null;
        }
        const length = utf8_sequence_length(text, 0);
        const code = std.unicode.utf8Decode(text[0..length]) catch text[0];
        return .{ .integer = @intCast(code) };
    }
    if (std.ascii.eqlIgnoreCase(name, "printf") or std.ascii.eqlIgnoreCase(name, "format")) {
        if (args[0] == .null) {
            return .null;
        }
        const format_text = (try value_to_text(allocator, args[0])).?;
        defer allocator.free(format_text);
        const result = try printf_format(env, format_text, args[1..]);
        return .{ .text = result };
    }
    if (std.ascii.eqlIgnoreCase(name, "likely") or std.ascii.eqlIgnoreCase(name, "unlikely") or
        std.ascii.eqlIgnoreCase(name, "likelihood"))
    {
        return value_clone(allocator, args[0]);
    }
    if (std.ascii.eqlIgnoreCase(name, "glob")) {
        if (args[0] == .null or args[1] == .null) {
            return .null;
        }
        const pattern = (try value_to_text(allocator, args[0])).?;
        defer allocator.free(pattern);
        const text = (try value_to_text(allocator, args[1])).?;
        defer allocator.free(text);
        return bool_value(glob_match(pattern, text));
    }
    if (std.ascii.eqlIgnoreCase(name, "like")) {
        if (args[0] == .null or args[1] == .null) {
            return .null;
        }
        const pattern = (try value_to_text(allocator, args[0])).?;
        defer allocator.free(pattern);
        const text = (try value_to_text(allocator, args[1])).?;
        defer allocator.free(text);
        var escape: ?u8 = null;
        if (args.len > 2) {
            if (args[2] == .null) {
                return .null;
            }
            const escape_text = (try value_to_text(allocator, args[2])).?;
            defer allocator.free(escape_text);
            if (escape_text.len != 1) {
                return fail(database, 1, "ESCAPE expression must be a single character", .{});
            }
            escape = escape_text[0];
        }
        return bool_value(like_match(pattern, text, escape));
    }
    if (std.ascii.eqlIgnoreCase(name, "random")) {
        const bits = next_random(database);
        return .{ .integer = @bitCast(bits) };
    }
    if (std.ascii.eqlIgnoreCase(name, "sqlite_version")) {
        return .{ .text = try allocator.dupe(u8, "3.54.1") };
    }
    if (std.ascii.eqlIgnoreCase(name, "sqlite_source_id")) {
        return .{ .text = try allocator.dupe(u8, "2026-10-16 14:45:20 " ++
            "555e07ef33f69a0957d24d8e555b702464a131d6f1607f4c3c1e4551e8e6ca76") };
    }
    if (std.ascii.eqlIgnoreCase(name, "changes")) {
        return .{ .integer = database.changes_sql };
    }
    if (std.ascii.eqlIgnoreCase(name, "total_changes")) {
        return .{ .integer = database.total_changes_count };
    }
    if (std.ascii.eqlIgnoreCase(name, "last_insert_rowid")) {
        return .{ .integer = database.last_rowid };
    }
    return fail(database, 1, "no such function: {s}", .{name});
}

//
// Returns the count of Unicode characters in a text, counting each invalid byte as one.
//
pub fn utf8_char_count(text: []const u8) usize {
    assert(text.len < 100000000);
    assert(@sizeOf(u8) == 1);
    var count: usize = 0;
    var index: usize = 0;
    while (index < text.len) {
        index += utf8_sequence_length(text, index);
        count += 1;
    }
    return count;
}

//
// Returns the byte index of a character position in a text, clamped to the text length.
//
pub fn utf8_byte_index(text: []const u8, char_index: usize) usize {
    assert(text.len < 100000000);
    assert(char_index < 100000000);
    var count: usize = 0;
    var index: usize = 0;
    while (index < text.len and count < char_index) {
        index += utf8_sequence_length(text, index);
        count += 1;
    }
    return index;
}

//
// Evaluates substr over borrowed arguments: character positions for text, byte positions for
// a blob, with a negative start counting from the end and a negative length reading backward
// from the start position, as SQLite defines.
//
pub fn eval_substr(env: *const EvalEnv, args: []const Value) Error!Value {
    assert(args.len >= 2);
    assert(env.database.page_size >= 512);
    const allocator = env.database.allocator;
    if (args[0] == .null or args[1] == .null) {
        return .null;
    }
    if (args.len > 2 and args[2] == .null) {
        return .null;
    }
    const text = (try value_to_text(allocator, args[0])).?;
    defer allocator.free(text);
    const is_blob = args[0] == .blob;
    var total: i64 = undefined;
    if (is_blob) {
        total = @intCast(text.len);
    } else {
        total = @intCast(utf8_char_count(text));
    }
    var start = value_to_integer(args[1]).?;
    var length: i64 = total;
    if (args.len > 2) {
        length = value_to_integer(args[2]).?;
    }
    if (start < 0) {
        start = total + start + 1;
        if (start < 1) {
            length += start - 1;
            start = 1;
        }
    } else {
        if (start == 0) {
            start = 1;
            length -= 1;
        }
    }
    if (length < 0) {
        start += length;
        length = -length;
        if (start < 1) {
            length += start - 1;
            start = 1;
        }
    }
    if (length <= 0 or start > total) {
        const empty = try allocator.dupe(u8, "");
        if (is_blob) {
            return .{ .blob = empty };
        }
        return .{ .text = empty };
    }
    const from: usize = @intCast(start - 1);
    const take: usize = @intCast(@min(length, total - start + 1));
    var byte_from: usize = from;
    var byte_to: usize = from + take;
    if (!is_blob) {
        byte_from = utf8_byte_index(text, from);
        byte_to = utf8_byte_index(text, from + take);
    }
    const result = try allocator.dupe(u8, text[byte_from..byte_to]);
    if (is_blob) {
        return .{ .blob = result };
    }
    return .{ .text = result };
}

//
// Rounds a number half away from zero at a digit count, which may be negative to round
// before the decimal point.
//
pub fn round_half_away(number: f64, digits: i64) f64 {
    assert(!std.math.isNan(number));
    assert(@sizeOf(f64) == 8);
    if (std.math.isInf(number)) {
        return number;
    }
    var factor: f64 = 1;
    var remaining = digits;
    while (remaining > 0) : (remaining -= 1) {
        factor *= 10;
        if (factor > 1e300) {
            break;
        }
    }
    while (remaining < 0) : (remaining += 1) {
        factor /= 10;
        if (factor < 1e-300) {
            break;
        }
    }
    const scaled = number * factor;
    var rounded = @floor(@abs(scaled) + 0.5);
    if (scaled < 0) {
        rounded = -rounded;
    }
    return rounded / factor;
}

//
// One printf conversion specification read from a format text: its flags, width, precision
// and conversion letter, with -1 width or precision meaning the specification gave none.
//
pub const PrintfSpec = struct {
    left_align: bool,
    zero_pad: bool,
    plus_sign: bool,
    space_sign: bool,
    alternate: bool,
    width: i64,
    precision: i64,
    conversion: u8,
    // The ',' flag, which groups a decimal integer's digits in threes.
    comma: bool = false,
    // The '!' flag, which keeps a ".0" where a g conversion's point would go.
    altform2: bool = false,
};

//
// Formats values into a printf format text the way SQLite printf does for the common
// conversions, with width, precision and flags. The caller frees the returned text.
//
pub fn printf_format(
    env: *const EvalEnv,
    format_text: []const u8,
    args: []const Value,
) Error![]u8 {
    assert(format_text.len < 1000000);
    assert(env.database.page_size >= 512);
    const allocator = env.database.allocator;
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    var arg_index: usize = 0;
    var index: usize = 0;
    while (index < format_text.len) {
        if (format_text[index] != '%') {
            try out.append(allocator, format_text[index]);
            index += 1;
            continue;
        }
        index += 1;
        if (index >= format_text.len) {
            try out.append(allocator, '%');
            break;
        }
        var spec = PrintfSpec{
            .left_align = false,
            .zero_pad = false,
            .plus_sign = false,
            .space_sign = false,
            .alternate = false,
            .width = -1,
            .precision = -1,
            .conversion = 0,
        };
        while (index < format_text.len) {
            const flag = format_text[index];
            if (flag == '-') {
                spec.left_align = true;
            } else {
                if (flag == '0') {
                    spec.zero_pad = true;
                } else {
                    if (flag == '+') {
                        spec.plus_sign = true;
                    } else {
                        if (flag == ' ') {
                            spec.space_sign = true;
                        } else {
                            if (flag == '#') {
                                spec.alternate = true;
                            } else {
                                if (flag == ',') {
                                    spec.comma = true;
                                } else if (flag == '!') {
                                    spec.altform2 = true;
                                } else if (flag == '\'') {
                                    // Thousands grouping is accepted and not applied.
                                } else {
                                    break;
                                }
                            }
                        }
                    }
                }
            }
            index += 1;
        }
        if (index < format_text.len and format_text[index] == '*') {
            index += 1;
            if (arg_index < args.len) {
                spec.width = value_to_integer(args[arg_index]) orelse 0;
                arg_index += 1;
            }
            if (spec.width < 0) {
                spec.left_align = true;
                spec.width = -spec.width;
            }
        } else {
            var width: i64 = -1;
            while (index < format_text.len and std.ascii.isDigit(format_text[index])) {
                if (width < 0) {
                    width = 0;
                }
                width = width * 10 + (format_text[index] - '0');
                index += 1;
            }
            spec.width = width;
        }
        if (index < format_text.len and format_text[index] == '.') {
            index += 1;
            if (index < format_text.len and format_text[index] == '*') {
                index += 1;
                spec.precision = 0;
                if (arg_index < args.len) {
                    spec.precision = value_to_integer(args[arg_index]) orelse 0;
                    arg_index += 1;
                }
                if (spec.precision < 0) {
                    spec.precision = -1;
                }
            } else {
                var precision: i64 = 0;
                while (index < format_text.len and std.ascii.isDigit(format_text[index])) {
                    precision = precision * 10 + (format_text[index] - '0');
                    index += 1;
                }
                spec.precision = precision;
            }
        }
        while (index < format_text.len and
            (format_text[index] == 'l' or format_text[index] == 'h' or
                format_text[index] == 'L'))
        {
            index += 1;
        }
        if (index >= format_text.len) {
            break;
        }
        spec.conversion = format_text[index];
        index += 1;
        if (spec.conversion == '%') {
            try append_printf_piece(allocator, &out, spec, "%", false);
            continue;
        }
        var value: Value = .null;
        if (arg_index < args.len) {
            value = args[arg_index];
            arg_index += 1;
        }
        const piece = try printf_piece(env, spec, value);
        defer allocator.free(piece);
        const numeric = std.mem.indexOfScalar(u8, "diouxXeEfFgG", spec.conversion) != null;
        try append_printf_piece(allocator, &out, spec, piece, numeric);
    }
    return out.toOwnedSlice(allocator);
}

//
// Appends one formatted piece to printf output with its width padding: zeros after any sign
// for a numeric piece, spaces elsewhere, on the side the alignment flag chooses.
//
pub fn append_printf_piece(
    allocator: std.mem.Allocator,
    out: *std.ArrayList(u8),
    spec: PrintfSpec,
    piece: []const u8,
    numeric: bool,
) Error!void {
    assert(@sizeOf(PrintfSpec) > 0);
    assert(piece.len < 100000000);
    var padding: usize = 0;
    if (spec.width > @as(i64, @intCast(piece.len))) {
        padding = @intCast(spec.width - @as(i64, @intCast(piece.len)));
    }
    if (spec.left_align) {
        try out.appendSlice(allocator, piece);
        try out.appendNTimes(allocator, ' ', padding);
        return;
    }
    // SQLite pads with zeros after the sign whatever the precision, as %08.3f gives -003.142.
    if (spec.zero_pad and numeric) {
        var sign_length: usize = 0;
        if (piece.len > 0 and (piece[0] == '-' or piece[0] == '+' or piece[0] == ' ')) {
            sign_length = 1;
        }
        if (piece.len > sign_length + 1 and piece[sign_length] == '0' and
            (piece[sign_length + 1] == 'x' or piece[sign_length + 1] == 'X'))
        {
            sign_length += 2;
        }
        try out.appendSlice(allocator, piece[0..sign_length]);
        try out.appendNTimes(allocator, '0', padding);
        try out.appendSlice(allocator, piece[sign_length..]);
        return;
    }
    try out.appendNTimes(allocator, ' ', padding);
    try out.appendSlice(allocator, piece);
}

//
// Formats one value for one printf conversion, without width padding. The caller frees the
// returned text.
//
pub fn printf_piece(env: *const EvalEnv, spec: PrintfSpec, value: Value) Error![]u8 {
    assert(spec.conversion != 0);
    assert(env.database.page_size >= 512);
    const allocator = env.database.allocator;
    switch (spec.conversion) {
        'd', 'i', 'u', 'x', 'X', 'o' => {
            var integer: i64 = 0;
            if (value != .null) {
                integer = value_to_integer(value).?;
            }
            var digits: []u8 = undefined;
            var negative = false;
            if (spec.conversion == 'd' or spec.conversion == 'i') {
                if (integer < 0) {
                    negative = true;
                    const magnitude: u64 = @intCast(-(integer + 1));
                    digits = try std.fmt.allocPrint(allocator, "{d}", .{magnitude + 1});
                } else {
                    digits = try std.fmt.allocPrint(allocator, "{d}", .{integer});
                }
            } else {
                const magnitude: u64 = @bitCast(integer);
                if (spec.conversion == 'u') {
                    digits = try std.fmt.allocPrint(allocator, "{d}", .{magnitude});
                } else {
                    if (spec.conversion == 'x') {
                        digits = try std.fmt.allocPrint(allocator, "{x}", .{magnitude});
                    } else {
                        if (spec.conversion == 'X') {
                            digits = try std.fmt.allocPrint(allocator, "{X}", .{magnitude});
                        } else {
                            digits = try std.fmt.allocPrint(allocator, "{o}", .{magnitude});
                        }
                    }
                }
            }
            defer allocator.free(digits);
            var body: std.ArrayList(u8) = .empty;
            errdefer body.deinit(allocator);
            if (spec.precision == 0 and integer == 0) {
                digits[0] = 0;
                try body.appendSlice(allocator, digits[0..0]);
            } else {
                if (spec.precision > @as(i64, @intCast(digits.len))) {
                    const zeros: usize = @intCast(spec.precision - @as(i64, @intCast(digits.len)));
                    try body.appendNTimes(allocator, '0', zeros);
                }
                try body.appendSlice(allocator, digits);
            }
            const decimal = spec.conversion == 'd' or spec.conversion == 'i' or
                spec.conversion == 'u';
            if (spec.comma and decimal and body.items.len > 3) {
                // SQLite puts a comma before each group of three digits from the right.
                var grouped: std.ArrayList(u8) = .empty;
                errdefer grouped.deinit(allocator);
                for (body.items, 0..) |digit, position| {
                    const left = body.items.len - position;
                    if (position > 0 and left % 3 == 0) {
                        try grouped.append(allocator, ',');
                    }
                    try grouped.append(allocator, digit);
                }
                body.deinit(allocator);
                body = grouped;
            }
            var prefix: []const u8 = "";
            if (negative) {
                prefix = "-";
            } else {
                if (spec.plus_sign and (spec.conversion == 'd' or spec.conversion == 'i')) {
                    prefix = "+";
                } else {
                    if (spec.space_sign and
                        (spec.conversion == 'd' or spec.conversion == 'i'))
                    {
                        prefix = " ";
                    }
                }
            }
            var alternate_prefix: []const u8 = "";
            if (spec.alternate and integer != 0) {
                if (spec.conversion == 'x') {
                    alternate_prefix = "0x";
                }
                if (spec.conversion == 'X') {
                    alternate_prefix = "0X";
                }
                if (spec.conversion == 'o') {
                    alternate_prefix = "0";
                }
            }
            const body_text = try body.toOwnedSlice(allocator);
            defer allocator.free(body_text);
            return std.fmt.allocPrint(allocator, "{s}{s}{s}", .{
                prefix,
                alternate_prefix,
                body_text,
            });
        },
        'f', 'F', 'e', 'E', 'g', 'G' => {
            var number: f64 = 0;
            if (value != .null) {
                number = value_to_real(value).?;
            }
            return printf_float_piece(allocator, spec, number);
        },
        // %z is %s in SQL, where SQLite's C callers use it for text the printf frees.
        's', 'z' => {
            if (value == .null) {
                return allocator.dupe(u8, "");
            }
            const text = (try value_to_text(allocator, value)).?;
            defer allocator.free(text);
            var slice = text;
            if (spec.precision >= 0 and slice.len > @as(usize, @intCast(spec.precision))) {
                slice = slice[0..@intCast(spec.precision)];
            }
            return allocator.dupe(u8, slice);
        },
        'c' => {
            var code: i64 = 0;
            if (value != .null) {
                if (value == .text or value == .blob) {
                    const text = (try value_to_text(allocator, value)).?;
                    defer allocator.free(text);
                    if (text.len > 0) {
                        return allocator.dupe(u8, text[0..1]);
                    }
                    return allocator.dupe(u8, "");
                }
                code = value_to_integer(value).?;
            }
            const byte: u8 = @truncate(@as(u64, @bitCast(code)));
            return allocator.dupe(u8, &.{byte});
        },
        'q' => {
            const text = (try value_to_text(allocator, value)) orelse
                return allocator.dupe(u8, "");
            defer allocator.free(text);
            var out: std.ArrayList(u8) = .empty;
            errdefer out.deinit(allocator);
            for (text) |byte| {
                if (byte == '\'') {
                    try out.append(allocator, '\'');
                }
                try out.append(allocator, byte);
            }
            return out.toOwnedSlice(allocator);
        },
        'Q' => {
            if (value == .null) {
                return allocator.dupe(u8, "NULL");
            }
            return value_literal_text(allocator, value);
        },
        'w' => {
            const text = (try value_to_text(allocator, value)) orelse
                return allocator.dupe(u8, "");
            defer allocator.free(text);
            var out: std.ArrayList(u8) = .empty;
            errdefer out.deinit(allocator);
            for (text) |byte| {
                if (byte == '"') {
                    try out.append(allocator, '"');
                }
                try out.append(allocator, byte);
            }
            return out.toOwnedSlice(allocator);
        },
        else => {
            return allocator.dupe(u8, &.{ '%', spec.conversion });
        },
    }
}

//
// Formats a real number for a printf float conversion with its precision and sign flags.
// The caller frees the returned text.
//
pub fn printf_float_piece(
    allocator: std.mem.Allocator,
    spec: PrintfSpec,
    number: f64,
) Error![]u8 {
    assert(spec.conversion != 0);
    assert(!std.math.isNan(number));
    var precision = spec.precision;
    if (precision < 0) {
        precision = 6;
    }
    if (precision > 100) {
        precision = 100;
    }
    var body: []u8 = undefined;
    if (spec.conversion == 'f' or spec.conversion == 'F') {
        body = try render_fixed(allocator, number, @intCast(precision));
    } else {
        if (spec.conversion == 'e' or spec.conversion == 'E') {
            body = try render_scientific(allocator, number, @intCast(@min(precision, 16)));
            if (precision > 16) {
                const extended = try extend_fraction_zeros(
                    allocator,
                    body,
                    @intCast(precision - 16),
                );
                allocator.free(body);
                body = extended;
            }
            const fixed_exponent = try fix_exponent_text(allocator, body);
            allocator.free(body);
            body = fixed_exponent;
        } else {
            body = try printf_g_piece(allocator, spec, number, precision);
        }
    }
    defer allocator.free(body);
    var upper = body;
    if (spec.conversion == 'E' or spec.conversion == 'F' or spec.conversion == 'G') {
        upper = try allocator.dupe(u8, body);
        for (upper) |*byte| {
            byte.* = std.ascii.toUpper(byte.*);
        }
    }
    defer if (upper.ptr != body.ptr) allocator.free(upper);
    if (upper.len > 0 and upper[0] == '-') {
        return allocator.dupe(u8, upper);
    }
    if (spec.plus_sign) {
        return std.fmt.allocPrint(allocator, "+{s}", .{upper});
    }
    if (spec.space_sign) {
        return std.fmt.allocPrint(allocator, " {s}", .{upper});
    }
    return allocator.dupe(u8, upper);
}

//
// Renders a real number in fixed form with a given count of fraction digits, through the
// scientific rendering so large and small values keep their digits. The caller frees the
// result.
//
pub fn render_fixed(allocator: std.mem.Allocator, number: f64, fraction_digits: usize) Error![]u8 {
    assert(!std.math.isNan(number));
    assert(fraction_digits <= 100);
    if (std.math.isInf(number)) {
        if (number > 0) {
            return allocator.dupe(u8, "inf");
        }
        return allocator.dupe(u8, "-inf");
    }
    switch (fraction_digits) {
        0 => return std.fmt.allocPrint(allocator, "{d:.0}", .{number}),
        1 => return std.fmt.allocPrint(allocator, "{d:.1}", .{number}),
        2 => return std.fmt.allocPrint(allocator, "{d:.2}", .{number}),
        3 => return std.fmt.allocPrint(allocator, "{d:.3}", .{number}),
        4 => return std.fmt.allocPrint(allocator, "{d:.4}", .{number}),
        5 => return std.fmt.allocPrint(allocator, "{d:.5}", .{number}),
        6 => return std.fmt.allocPrint(allocator, "{d:.6}", .{number}),
        7 => return std.fmt.allocPrint(allocator, "{d:.7}", .{number}),
        8 => return std.fmt.allocPrint(allocator, "{d:.8}", .{number}),
        9 => return std.fmt.allocPrint(allocator, "{d:.9}", .{number}),
        10 => return std.fmt.allocPrint(allocator, "{d:.10}", .{number}),
        11 => return std.fmt.allocPrint(allocator, "{d:.11}", .{number}),
        12 => return std.fmt.allocPrint(allocator, "{d:.12}", .{number}),
        13 => return std.fmt.allocPrint(allocator, "{d:.13}", .{number}),
        14 => return std.fmt.allocPrint(allocator, "{d:.14}", .{number}),
        15 => return std.fmt.allocPrint(allocator, "{d:.15}", .{number}),
        16 => return std.fmt.allocPrint(allocator, "{d:.16}", .{number}),
        17 => return std.fmt.allocPrint(allocator, "{d:.17}", .{number}),
        18 => return std.fmt.allocPrint(allocator, "{d:.18}", .{number}),
        19 => return std.fmt.allocPrint(allocator, "{d:.19}", .{number}),
        20 => return std.fmt.allocPrint(allocator, "{d:.20}", .{number}),
        else => {
            const base = try std.fmt.allocPrint(allocator, "{d:.20}", .{number});
            defer allocator.free(base);
            return extend_fraction_zeros(allocator, base, fraction_digits - 20);
        },
    }
}

//
// Appends zeros to the fraction of a rendered number, for a printf precision beyond the
// digits the renderer gives directly. The caller frees the result.
//
pub fn extend_fraction_zeros(
    allocator: std.mem.Allocator,
    text: []const u8,
    zeros: usize,
) Error![]u8 {
    assert(text.len > 0);
    assert(zeros <= 100);
    const exponent_at = std.mem.indexOfScalar(u8, text, 'e');
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    if (exponent_at) |position| {
        try out.appendSlice(allocator, text[0..position]);
        try out.appendNTimes(allocator, '0', zeros);
        try out.appendSlice(allocator, text[position..]);
    } else {
        try out.appendSlice(allocator, text);
        if (std.mem.indexOfScalar(u8, text, '.') == null) {
            try out.append(allocator, '.');
        }
        try out.appendNTimes(allocator, '0', zeros);
    }
    return out.toOwnedSlice(allocator);
}

//
// Rewrites the exponent of scientific text to the signed two-digit form printf gives. The
// caller frees the result.
//
pub fn fix_exponent_text(allocator: std.mem.Allocator, text: []const u8) Error![]u8 {
    assert(text.len > 0);
    assert(@sizeOf(u8) == 1);
    const position = std.mem.indexOfScalar(u8, text, 'e') orelse {
        return allocator.dupe(u8, text);
    };
    const exponent = std.fmt.parseInt(i32, text[position + 1 ..], 10) catch 0;
    var sign: u8 = '+';
    if (exponent < 0) {
        sign = '-';
    }
    const magnitude: u32 = @intCast(@abs(exponent));
    if (magnitude < 10) {
        return std.fmt.allocPrint(allocator, "{s}e{c}0{d}", .{
            text[0..position],
            sign,
            magnitude,
        });
    }
    return std.fmt.allocPrint(allocator, "{s}e{c}{d}", .{
        text[0..position],
        sign,
        magnitude,
    });
}

//
// Formats a real number for a printf g conversion: significant digits with trailing zeros
// removed, in exponent form outside the range the precision allows. The caller frees the
// result.
//
pub fn printf_g_piece(
    allocator: std.mem.Allocator,
    spec: PrintfSpec,
    number: f64,
    precision_in: i64,
) Error![]u8 {
    assert(spec.conversion == 'g' or spec.conversion == 'G');
    assert(!std.math.isNan(number));
    var precision = precision_in;
    if (precision == 0) {
        precision = 1;
    }
    if (std.math.isInf(number)) {
        if (number > 0) {
            return allocator.dupe(u8, "inf");
        }
        return allocator.dupe(u8, "-inf");
    }
    if (number == 0) {
        if (spec.alternate) {
            var out: std.ArrayList(u8) = .empty;
            errdefer out.deinit(allocator);
            try out.appendSlice(allocator, "0.");
            if (precision > 1) {
                try out.appendNTimes(allocator, '0', @intCast(precision - 1));
            }
            return out.toOwnedSlice(allocator);
        }
        return allocator.dupe(u8, "0");
    }
    const scientific = try render_scientific(
        allocator,
        number,
        @intCast(@min(precision - 1, 16)),
    );
    defer allocator.free(scientific);
    const split = std.mem.indexOfScalar(u8, scientific, 'e').?;
    const exponent = std.fmt.parseInt(i32, scientific[split + 1 ..], 10) catch 0;
    if (exponent < -4 or exponent >= precision) {
        var mantissa: []const u8 = scientific[0..split];
        var point_zero: []const u8 = "";
        if (!spec.alternate) {
            mantissa = std.mem.trimEnd(u8, mantissa, "0");
            mantissa = std.mem.trimEnd(u8, mantissa, ".");
            if (spec.altform2 and std.mem.indexOfScalar(u8, mantissa, '.') == null) {
                point_zero = ".0";
            }
        }
        const with_exponent = try std.fmt.allocPrint(allocator, "{s}{s}e{d}", .{
            mantissa,
            point_zero,
            exponent,
        });
        defer allocator.free(with_exponent);
        return fix_exponent_text(allocator, with_exponent);
    }
    const fraction_digits: usize = @intCast(precision - 1 - exponent);
    const fixed = try render_fixed(allocator, number, fraction_digits);
    defer allocator.free(fixed);
    if (spec.alternate) {
        return allocator.dupe(u8, fixed);
    }
    var trimmed: []const u8 = fixed;
    if (std.mem.indexOfScalar(u8, trimmed, '.') != null) {
        trimmed = std.mem.trimEnd(u8, trimmed, "0");
        trimmed = std.mem.trimEnd(u8, trimmed, ".");
    }
    if (spec.altform2 and std.mem.indexOfScalar(u8, trimmed, '.') == null) {
        return std.fmt.allocPrint(allocator, "{s}.0", .{trimmed});
    }
    return allocator.dupe(u8, trimmed);
}

//
// Returns whether a function name is one of the date and time functions, which share the
// time-value parsing and modifier handling.
//
pub fn is_date_function_name(name: []const u8) bool {
    assert(name.len > 0);
    assert(name.len < 100);
    const names = [_][]const u8{
        "date",          "time",     "datetime", "julianday",
        "unixepoch",     "strftime", "timediff", "current_date",
        "current_time",  "current_timestamp",
    };
    for (names) |candidate| {
        if (std.ascii.eqlIgnoreCase(name, candidate)) {
            return true;
        }
    }
    return false;
}

//
// One broken-down UTC date and time with millisecond precision, the form the date functions
// convert to and from epoch milliseconds.
//
pub const DateTime = struct {
    year: i64,
    month: i64,
    day: i64,
    hour: i64,
    minute: i64,
    second: i64,
    millisecond: i64,
};

//
// Returns the count of days from 1970-01-01 to a civil date, negative before the epoch, by
// the standard era arithmetic that keeps every division exact in range.
//
pub fn days_from_civil(year_in: i64, month: i64, day: i64) i64 {
    assert(month >= 1 and month <= 12);
    assert(day >= 1 and day <= 31);
    var year = year_in;
    if (month <= 2) {
        year -= 1;
    }
    const era = @divFloor(year, 400);
    const year_of_era = year - era * 400;
    var month_prime = month;
    if (month > 2) {
        month_prime = month - 3;
    } else {
        month_prime = month + 9;
    }
    const day_of_year = @divFloor(153 * month_prime + 2, 5) + day - 1;
    const day_of_era = year_of_era * 365 + @divFloor(year_of_era, 4) -
        @divFloor(year_of_era, 100) + day_of_year;
    return era * 146097 + day_of_era - 719468;
}

//
// Returns the civil date a day count from 1970-01-01 lands on, as year, month and day in
// the fields of a date-time at midnight.
//
pub fn civil_from_days(days_in: i64) DateTime {
    assert(days_in > -100000000);
    assert(days_in < 100000000);
    const shifted = days_in + 719468;
    const era = @divFloor(shifted, 146097);
    const day_of_era = shifted - era * 146097;
    const year_of_era = @divFloor(
        day_of_era - @divFloor(day_of_era, 1460) + @divFloor(day_of_era, 36524) -
            @divFloor(day_of_era, 146096),
        365,
    );
    var year = year_of_era + era * 400;
    const day_of_year = day_of_era - (365 * year_of_era + @divFloor(year_of_era, 4) -
        @divFloor(year_of_era, 100));
    const month_prime = @divFloor(5 * day_of_year + 2, 153);
    const day = day_of_year - @divFloor(153 * month_prime + 2, 5) + 1;
    var month = month_prime + 3;
    if (month_prime >= 10) {
        month = month_prime - 9;
    }
    if (month <= 2) {
        year += 1;
    }
    return .{
        .year = year,
        .month = month,
        .day = day,
        .hour = 0,
        .minute = 0,
        .second = 0,
        .millisecond = 0,
    };
}

//
// Converts a broken-down date-time to epoch milliseconds.
//
pub fn datetime_to_epoch_ms(moment: DateTime) i64 {
    assert(moment.month >= 1 and moment.month <= 12);
    assert(moment.day >= 1 and moment.day <= 31);
    const days = days_from_civil(moment.year, moment.month, moment.day);
    var total = days * 86400000;
    total += moment.hour * 3600000;
    total += moment.minute * 60000;
    total += moment.second * 1000;
    total += moment.millisecond;
    return total;
}

//
// Converts epoch milliseconds to a broken-down UTC date-time.
//
pub fn epoch_ms_to_datetime(epoch_ms: i64) DateTime {
    assert(epoch_ms > -100000000000000);
    assert(epoch_ms < 100000000000000);
    const days = @divFloor(epoch_ms, 86400000);
    var rest = epoch_ms - days * 86400000;
    var moment = civil_from_days(days);
    moment.hour = @divFloor(rest, 3600000);
    rest -= moment.hour * 3600000;
    moment.minute = @divFloor(rest, 60000);
    rest -= moment.minute * 60000;
    moment.second = @divFloor(rest, 1000);
    moment.millisecond = rest - moment.second * 1000;
    return moment;
}

//
// The platform whose wall clock the date functions read, set when the runtime opens a
// database, so now reads the clock on macOS and Windows as well as on Linux. It is a copy, so
// it outlives the runtime that set it.
//
pub var clock_platform: ?platform_module.Platform = null;

//
// Returns the current time in epoch milliseconds from the platform's wall clock, which the
// date functions read for now and the current date and time keywords. Without a platform it
// reads Linux's clock directly and gives 0 elsewhere.
//
pub fn current_epoch_ms() i64 {
    assert(@sizeOf(i64) == 8);
    assert(@alignOf(i64) >= 1);
    if (clock_platform) |platform| {
        const nanoseconds = platform_module.wall_clock_nanoseconds(&platform);
        return @intCast(nanoseconds / 1000000);
    }
    const builtin = @import("builtin");
    if (builtin.os.tag == .linux) {
        var time: std.os.linux.timespec = undefined;
        const result = std.os.linux.clock_gettime(.REALTIME, &time);
        if (result == 0) {
            return @as(i64, @intCast(time.sec)) * 1000 +
                @divTrunc(@as(i64, @intCast(time.nsec)), 1000000);
        }
    }
    return 0;
}

//
// Reads a run of decimal digits from a text at a position into a number, advancing the
// position past them. Null means no digit stood there.
//
pub fn read_digits(text: []const u8, position: *usize) ?i64 {
    assert(position.* <= text.len);
    assert(text.len < 1000000);
    var value: i64 = 0;
    var count: usize = 0;
    while (position.* < text.len and std.ascii.isDigit(text[position.*])) {
        value = value * 10 + (text[position.*] - '0');
        position.* += 1;
        count += 1;
        if (count > 15) {
            return null;
        }
    }
    if (count == 0) {
        return null;
    }
    return value;
}

//
// Parses a time value text into epoch milliseconds: a date, a time, both together with a
// space or T between, fractional seconds and a trailing zone offset. Null means the text is
// no time value SQLite recognises.
//
pub fn parse_time_text(text: []const u8) ?i64 {
    assert(text.len < 1000000);
    assert(@sizeOf(DateTime) > 0);
    const trimmed = std.mem.trim(u8, text, " \t");
    if (std.ascii.eqlIgnoreCase(trimmed, "now")) {
        return current_epoch_ms();
    }
    var position: usize = 0;
    var moment = DateTime{
        .year = 2000,
        .month = 1,
        .day = 1,
        .hour = 0,
        .minute = 0,
        .second = 0,
        .millisecond = 0,
    };
    const first = read_digits(trimmed, &position) orelse return null;
    if (position < trimmed.len and trimmed[position] == '-') {
        position += 1;
        const month = read_digits(trimmed, &position) orelse return null;
        if (position >= trimmed.len or trimmed[position] != '-') {
            return null;
        }
        position += 1;
        const day = read_digits(trimmed, &position) orelse return null;
        if (month < 1 or month > 12 or day < 1 or day > 31) {
            return null;
        }
        moment.year = first;
        moment.month = month;
        moment.day = day;
        if (position < trimmed.len and (trimmed[position] == ' ' or trimmed[position] == 'T')) {
            position += 1;
            if (!parse_time_of_day(trimmed, &position, &moment)) {
                return null;
            }
        }
    } else {
        if (position < trimmed.len and trimmed[position] == ':') {
            position = 0;
            if (!parse_time_of_day(trimmed, &position, &moment)) {
                return null;
            }
        } else {
            return null;
        }
    }
    var offset_ms: i64 = 0;
    if (position < trimmed.len) {
        if (trimmed[position] == 'Z' or trimmed[position] == 'z') {
            position += 1;
        } else {
            if (trimmed[position] == '+' or trimmed[position] == '-') {
                var sign: i64 = 1;
                if (trimmed[position] == '-') {
                    sign = -1;
                }
                position += 1;
                const hours = read_digits(trimmed, &position) orelse return null;
                var minutes: i64 = 0;
                if (position < trimmed.len and trimmed[position] == ':') {
                    position += 1;
                    minutes = read_digits(trimmed, &position) orelse return null;
                }
                offset_ms = sign * (hours * 3600000 + minutes * 60000);
            }
        }
    }
    if (position != trimmed.len) {
        return null;
    }
    return datetime_to_epoch_ms(moment) - offset_ms;
}

//
// Parses a time of day at a position into the hour, minute, second and millisecond fields of
// a date-time, returning whether a well-formed time stood there.
//
pub fn parse_time_of_day(text: []const u8, position: *usize, moment: *DateTime) bool {
    assert(position.* <= text.len);
    assert(text.len < 1000000);
    const hour = read_digits(text, position) orelse return false;
    if (position.* >= text.len or text[position.*] != ':') {
        return false;
    }
    position.* += 1;
    const minute = read_digits(text, position) orelse return false;
    var second: i64 = 0;
    var millisecond: i64 = 0;
    if (position.* < text.len and text[position.*] == ':') {
        position.* += 1;
        second = read_digits(text, position) orelse return false;
        if (position.* < text.len and text[position.*] == '.') {
            position.* += 1;
            var digits: usize = 0;
            var fraction: i64 = 0;
            while (position.* < text.len and std.ascii.isDigit(text[position.*])) {
                if (digits < 3) {
                    fraction = fraction * 10 + (text[position.*] - '0');
                }
                digits += 1;
                position.* += 1;
            }
            if (digits == 0) {
                return false;
            }
            while (digits < 3) : (digits += 1) {
                fraction *= 10;
            }
            millisecond = fraction;
        }
    }
    if (hour > 24 or minute > 59 or second > 60) {
        return false;
    }
    moment.hour = hour;
    moment.minute = minute;
    moment.second = second;
    moment.millisecond = millisecond;
    return true;
}

//
// The result of applying date modifiers: the epoch milliseconds and whether a subsec
// modifier asked for fractional seconds in the output.
//
pub const ModifiedTime = struct {
    epoch_ms: i64,
    subsec: bool,
};

//
// Reads HH:MM, HH:MM:SS or HH:MM:SS.FFF, each field two digits, with nothing after it but
// spaces, into milliseconds, as SQLite's parseHhMmSs reads a time modifier. Null means
// the text has another form.
//
pub fn parse_hh_mm_ss_ms(text: []const u8) ?i64 {
    const trimmed = std.mem.trimEnd(u8, text, " \t");
    if (trimmed.len < 5 or trimmed[2] != ':') {
        return null;
    }
    const hours = std.fmt.parseInt(i64, trimmed[0..2], 10) catch return null;
    const minutes = std.fmt.parseInt(i64, trimmed[3..5], 10) catch return null;
    if (!std.ascii.isDigit(trimmed[0]) or !std.ascii.isDigit(trimmed[3])) {
        return null;
    }
    if (hours > 24 or minutes > 59) {
        return null;
    }
    var milliseconds: f64 = 0;
    if (trimmed.len > 5) {
        if (trimmed[5] != ':' or trimmed.len < 8) {
            return null;
        }
        if (!std.ascii.isDigit(trimmed[6]) or !std.ascii.isDigit(trimmed[7])) {
            return null;
        }
        const seconds_text = trimmed[6..];
        for (seconds_text, 0..) |byte, index| {
            if (!std.ascii.isDigit(byte) and !(byte == '.' and index == 2)) {
                return null;
            }
        }
        if (seconds_text.len > 2 and seconds_text.len == 3) {
            return null;
        }
        const seconds = std.fmt.parseFloat(f64, seconds_text) catch return null;
        if (seconds >= 60) {
            return null;
        }
        milliseconds = seconds * 1000;
    }
    const whole: f64 = @floatFromInt((hours * 60 + minutes) * 60000);
    return @intFromFloat(@round(whole + milliseconds));
}

//
// Applies one date modifier text to epoch milliseconds and returns the new time, or null
// when the modifier is one SQLite does not recognise. The localtime and utc modifiers leave
// the time unchanged here, since the engine holds no time zone database; times read as UTC.
//
pub fn apply_date_modifier(epoch_ms: i64, modifier: []const u8, subsec: *bool) ?i64 {
    assert(modifier.len < 1000);
    assert(@sizeOf(ModifiedTime) > 0);
    const text = std.mem.trim(u8, modifier, " \t");
    if (std.ascii.eqlIgnoreCase(text, "start of day")) {
        const moment = epoch_ms_to_datetime(epoch_ms);
        return datetime_to_epoch_ms(.{
            .year = moment.year,
            .month = moment.month,
            .day = moment.day,
            .hour = 0,
            .minute = 0,
            .second = 0,
            .millisecond = 0,
        });
    }
    if (std.ascii.eqlIgnoreCase(text, "start of month")) {
        const moment = epoch_ms_to_datetime(epoch_ms);
        return datetime_to_epoch_ms(.{
            .year = moment.year,
            .month = moment.month,
            .day = 1,
            .hour = 0,
            .minute = 0,
            .second = 0,
            .millisecond = 0,
        });
    }
    if (std.ascii.eqlIgnoreCase(text, "start of year")) {
        const moment = epoch_ms_to_datetime(epoch_ms);
        return datetime_to_epoch_ms(.{
            .year = moment.year,
            .month = 1,
            .day = 1,
            .hour = 0,
            .minute = 0,
            .second = 0,
            .millisecond = 0,
        });
    }
    if (std.ascii.eqlIgnoreCase(text, "localtime") or std.ascii.eqlIgnoreCase(text, "utc")) {
        return epoch_ms;
    }
    if (std.ascii.eqlIgnoreCase(text, "subsec")) {
        subsec.* = true;
        return epoch_ms;
    }
    if (std.ascii.eqlIgnoreCase(text, "unixepoch")) {
        return epoch_ms;
    }
    if (std.ascii.eqlIgnoreCase(text, "julianday")) {
        return epoch_ms;
    }
    if (std.ascii.eqlIgnoreCase(text, "auto")) {
        return epoch_ms;
    }
    if (starts_with_ignore_case(text, "weekday")) {
        const rest = std.mem.trim(u8, text["weekday".len..], " \t");
        const wanted = std.fmt.parseInt(i64, rest, 10) catch return null;
        if (wanted < 0 or wanted > 6) {
            return null;
        }
        const days = @divFloor(epoch_ms, 86400000);
        const current = weekday_of_days(days);
        var advance = wanted - current;
        if (advance <= 0) {
            advance += 7;
        }
        const moment = epoch_ms_to_datetime(epoch_ms);
        const start = datetime_to_epoch_ms(.{
            .year = moment.year,
            .month = moment.month,
            .day = moment.day,
            .hour = 0,
            .minute = 0,
            .second = 0,
            .millisecond = 0,
        });
        return start + advance * 86400000;
    }
    if (text.len > 0 and (text[0] == '+' or text[0] == '-')) {
        const body = std.mem.trim(u8, text[1..], " \t");
        var position: usize = 0;
        const amount = read_number_amount(body, &position) orelse return null;
        const unit = std.mem.trim(u8, body[position..], " \t");
        var sign: f64 = 1;
        if (text[0] == '-') {
            sign = -1;
        }
        const signed = sign * amount;
        if (std.mem.startsWith(u8, unit, ":")) {
            // SQLite reads (+|-)HH:MM[:SS[.FFF]] with two digits to each of the hour,
            // minute and second fields, as its time values, and refuses any other form.
            const offset_ms = parse_hh_mm_ss_ms(body) orelse return null;
            if (text[0] == '-') {
                return epoch_ms - offset_ms;
            }
            return epoch_ms + offset_ms;
        }
        if (unit.len == 0) {
            return null;
        }
        if (std.ascii.eqlIgnoreCase(unit, "day") or std.ascii.eqlIgnoreCase(unit, "days")) {
            return epoch_ms + @as(i64, @intFromFloat(@round(signed * 86400000)));
        }
        if (std.ascii.eqlIgnoreCase(unit, "hour") or std.ascii.eqlIgnoreCase(unit, "hours")) {
            return epoch_ms + @as(i64, @intFromFloat(@round(signed * 3600000)));
        }
        if (std.ascii.eqlIgnoreCase(unit, "minute") or
            std.ascii.eqlIgnoreCase(unit, "minutes"))
        {
            return epoch_ms + @as(i64, @intFromFloat(@round(signed * 60000)));
        }
        if (std.ascii.eqlIgnoreCase(unit, "second") or
            std.ascii.eqlIgnoreCase(unit, "seconds"))
        {
            return epoch_ms + @as(i64, @intFromFloat(@round(signed * 1000)));
        }
        if (std.ascii.eqlIgnoreCase(unit, "month") or std.ascii.eqlIgnoreCase(unit, "months")) {
            return add_months(epoch_ms, @intFromFloat(@round(signed)));
        }
        if (std.ascii.eqlIgnoreCase(unit, "year") or std.ascii.eqlIgnoreCase(unit, "years")) {
            return add_months(epoch_ms, @as(i64, @intFromFloat(@round(signed))) * 12);
        }
        return null;
    }
    return null;
}

//
// Returns whether a text starts with a prefix compared without case.
//
pub fn starts_with_ignore_case(text: []const u8, prefix: []const u8) bool {
    assert(prefix.len > 0);
    assert(text.len < 1000000);
    if (text.len < prefix.len) {
        return false;
    }
    return std.ascii.eqlIgnoreCase(text[0..prefix.len], prefix);
}

//
// Reads a decimal amount, whole or fractional, from a text at a position for a date
// modifier, advancing past it. Null means no amount stood there.
//
pub fn read_number_amount(text: []const u8, position: *usize) ?f64 {
    assert(position.* <= text.len);
    assert(text.len < 1000);
    const start = position.*;
    var digits: usize = 0;
    while (position.* < text.len and
        (std.ascii.isDigit(text[position.*]) or text[position.*] == '.'))
    {
        if (std.ascii.isDigit(text[position.*])) {
            digits += 1;
        }
        position.* += 1;
    }
    if (digits == 0) {
        position.* = start;
        return null;
    }
    return std.fmt.parseFloat(f64, text[start..position.*]) catch null;
}

//
// Returns the weekday of a day count from the epoch, with Sunday as zero. The epoch itself
// was a Thursday.
//
pub fn weekday_of_days(days: i64) i64 {
    assert(days > -100000000);
    assert(days < 100000000);
    return @mod(days + 4, 7);
}

//
// Adds a count of months to a time, keeping the day of the month where the target month has
// it and rolling into the next month where it does not, as SQLite month arithmetic does.
//
pub fn add_months(epoch_ms: i64, months: i64) i64 {
    assert(months > -1000000);
    assert(months < 1000000);
    const moment = epoch_ms_to_datetime(epoch_ms);
    const total_months = moment.year * 12 + (moment.month - 1) + months;
    const year = @divFloor(total_months, 12);
    const month = total_months - year * 12 + 1;
    return datetime_to_epoch_ms(.{
        .year = year,
        .month = month,
        .day = moment.day,
        .hour = moment.hour,
        .minute = moment.minute,
        .second = moment.second,
        .millisecond = moment.millisecond,
    });
}

//
// Reads a time value and its modifiers from function arguments and returns the modified
// time, or null when the value or a modifier is not one SQLite recognises. A numeric value
// reads as a Julian day unless a unixepoch or auto modifier stands first.
//
pub fn read_time_arguments(
    env: *const EvalEnv,
    args: []const Value,
) Error!?ModifiedTime {
    assert(args.len >= 1);
    assert(env.database.page_size >= 512);
    const allocator = env.database.allocator;
    if (args[0] == .null) {
        return null;
    }
    var epoch_ms: i64 = undefined;
    var first_modifier: usize = 1;
    switch (args[0]) {
        .integer, .real => {
            const number = value_to_real(args[0]).?;
            var as_unix = false;
            if (args.len > 1 and args[1] == .text) {
                if (std.ascii.eqlIgnoreCase(
                    std.mem.trim(u8, args[1].text, " \t"),
                    "unixepoch",
                )) {
                    as_unix = true;
                    first_modifier = 2;
                } else {
                    if (std.ascii.eqlIgnoreCase(
                        std.mem.trim(u8, args[1].text, " \t"),
                        "auto",
                    )) {
                        first_modifier = 2;
                        if (number >= 0 and number <= 5373484.5) {
                            as_unix = false;
                        } else {
                            as_unix = true;
                        }
                    }
                }
            }
            if (as_unix) {
                epoch_ms = @intFromFloat(@round(number * 1000));
            } else {
                epoch_ms = @intFromFloat(@round((number - 2440587.5) * 86400000));
            }
        },
        .text, .blob => {
            const text = (try value_to_text(allocator, args[0])).?;
            defer allocator.free(text);
            epoch_ms = parse_time_text(text) orelse return null;
        },
        .null => unreachable,
    }
    var subsec = false;
    var index = first_modifier;
    while (index < args.len) : (index += 1) {
        if (args[index] == .null) {
            return null;
        }
        const modifier = (try value_to_text(allocator, args[index])).?;
        defer allocator.free(modifier);
        epoch_ms = apply_date_modifier(epoch_ms, modifier, &subsec) orelse return null;
    }
    return .{
        .epoch_ms = epoch_ms,
        .subsec = subsec,
    };
}

//
// Formats a date-time as YYYY-MM-DD with the year padded to four digits. The caller frees
// the result.
//
pub fn format_date_text(allocator: std.mem.Allocator, moment: DateTime) Error![]u8 {
    assert(moment.month >= 1 and moment.month <= 12);
    assert(moment.day >= 1 and moment.day <= 31);
    return std.fmt.allocPrint(allocator, "{d:0>4}-{d:0>2}-{d:0>2}", .{
        @as(u64, @intCast(@max(moment.year, 0))),
        @as(u64, @intCast(moment.month)),
        @as(u64, @intCast(moment.day)),
    });
}

//
// Formats a date-time as HH:MM:SS, with fractional seconds when subsec stands. The caller
// frees the result.
//
pub fn format_time_text(
    allocator: std.mem.Allocator,
    moment: DateTime,
    subsec: bool,
) Error![]u8 {
    assert(moment.hour >= 0 and moment.hour <= 24);
    assert(moment.minute >= 0 and moment.minute <= 59);
    if (subsec) {
        return std.fmt.allocPrint(allocator, "{d:0>2}:{d:0>2}:{d:0>2}.{d:0>3}", .{
            @as(u64, @intCast(moment.hour)),
            @as(u64, @intCast(moment.minute)),
            @as(u64, @intCast(moment.second)),
            @as(u64, @intCast(moment.millisecond)),
        });
    }
    return std.fmt.allocPrint(allocator, "{d:0>2}:{d:0>2}:{d:0>2}", .{
        @as(u64, @intCast(moment.hour)),
        @as(u64, @intCast(moment.minute)),
        @as(u64, @intCast(moment.second)),
    });
}

//
// Evaluates a date or time function over borrowed arguments and returns an owned value, with
// null for a time value or modifier SQLite does not recognise.
//
pub fn eval_date_function(
    env: *const EvalEnv,
    name: []const u8,
    args: []const Value,
) Error!Value {
    assert(name.len > 0);
    assert(env.database.page_size >= 512);
    const allocator = env.database.allocator;
    if (std.ascii.eqlIgnoreCase(name, "current_date") or
        std.ascii.eqlIgnoreCase(name, "current_time") or
        std.ascii.eqlIgnoreCase(name, "current_timestamp"))
    {
        const moment = epoch_ms_to_datetime(current_epoch_ms());
        if (std.ascii.eqlIgnoreCase(name, "current_date")) {
            return .{ .text = try format_date_text(allocator, moment) };
        }
        if (std.ascii.eqlIgnoreCase(name, "current_time")) {
            return .{ .text = try format_time_text(allocator, moment, false) };
        }
        const date_text = try format_date_text(allocator, moment);
        defer allocator.free(date_text);
        const time_text = try format_time_text(allocator, moment, false);
        defer allocator.free(time_text);
        return .{
            .text = try std.fmt.allocPrint(allocator, "{s} {s}", .{ date_text, time_text }),
        };
    }
    if (std.ascii.eqlIgnoreCase(name, "timediff")) {
        if (args.len != 2) {
            return fail(env.database, 1, "wrong number of arguments to function timediff()", .{});
        }
        const first = (try read_time_arguments(env, args[0..1])) orelse return .null;
        const second = (try read_time_arguments(env, args[1..2])) orelse return .null;
        return .{ .text = try format_timediff(allocator, first.epoch_ms - second.epoch_ms) };
    }
    if (std.ascii.eqlIgnoreCase(name, "strftime")) {
        if (args.len < 2) {
            return fail(env.database, 1, "wrong number of arguments to function strftime()", .{});
        }
        if (args[0] == .null) {
            return .null;
        }
        const format_text = (try value_to_text(allocator, args[0])).?;
        defer allocator.free(format_text);
        const modified = (try read_time_arguments(env, args[1..])) orelse return .null;
        const result = try strftime_format(allocator, format_text, modified);
        if (result) |text| {
            return .{ .text = text };
        }
        return .null;
    }
    if (std.ascii.eqlIgnoreCase(name, "unixepoch") and args.len == 0) {
        return .{ .integer = @divFloor(current_epoch_ms(), 1000) };
    }
    if (args.len == 0) {
        return fail(env.database, 1, "wrong number of arguments to function {s}()", .{name});
    }
    const modified = (try read_time_arguments(env, args)) orelse return .null;
    const moment = epoch_ms_to_datetime(modified.epoch_ms);
    if (std.ascii.eqlIgnoreCase(name, "date")) {
        return .{ .text = try format_date_text(allocator, moment) };
    }
    if (std.ascii.eqlIgnoreCase(name, "time")) {
        return .{ .text = try format_time_text(allocator, moment, modified.subsec) };
    }
    if (std.ascii.eqlIgnoreCase(name, "datetime")) {
        const date_text = try format_date_text(allocator, moment);
        defer allocator.free(date_text);
        const time_text = try format_time_text(allocator, moment, modified.subsec);
        defer allocator.free(time_text);
        return .{
            .text = try std.fmt.allocPrint(allocator, "{s} {s}", .{ date_text, time_text }),
        };
    }
    if (std.ascii.eqlIgnoreCase(name, "julianday")) {
        const julian = @as(f64, @floatFromInt(modified.epoch_ms)) / 86400000.0 + 2440587.5;
        return .{ .real = julian };
    }
    if (std.ascii.eqlIgnoreCase(name, "unixepoch")) {
        if (modified.subsec) {
            return .{ .real = @as(f64, @floatFromInt(modified.epoch_ms)) / 1000.0 };
        }
        return .{ .integer = @divFloor(modified.epoch_ms, 1000) };
    }
    return fail(env.database, 1, "no such function: {s}", .{name});
}

//
// Formats a millisecond difference as the signed interval text timediff gives, in years,
// months and days of the calendar span it covers. The caller frees the result.
//
pub fn format_timediff(allocator: std.mem.Allocator, difference_ms: i64) Error![]u8 {
    assert(difference_ms > -100000000000000);
    assert(difference_ms < 100000000000000);
    var sign: u8 = '+';
    var rest = difference_ms;
    if (rest < 0) {
        sign = '-';
        rest = -rest;
    }
    const days = @divFloor(rest, 86400000);
    rest -= days * 86400000;
    const years = @divFloor(days, 365);
    const months = @divFloor(days - years * 365, 30);
    const day_rest = days - years * 365 - months * 30;
    const hours = @divFloor(rest, 3600000);
    rest -= hours * 3600000;
    const minutes = @divFloor(rest, 60000);
    rest -= minutes * 60000;
    const seconds = @divFloor(rest, 1000);
    const milliseconds = rest - seconds * 1000;
    return std.fmt.allocPrint(
        allocator,
        "{c}{d:0>4}-{d:0>2}-{d:0>2} {d:0>2}:{d:0>2}:{d:0>2}.{d:0>3}",
        .{
            sign,
            @as(u64, @intCast(years)),
            @as(u64, @intCast(months)),
            @as(u64, @intCast(day_rest)),
            @as(u64, @intCast(hours)),
            @as(u64, @intCast(minutes)),
            @as(u64, @intCast(seconds)),
            @as(u64, @intCast(milliseconds)),
        },
    );
}

//
// Formats a time through a strftime format text, or null when the format holds a conversion
// SQLite does not recognise. The caller frees the result.
//
pub fn strftime_format(
    allocator: std.mem.Allocator,
    format_text: []const u8,
    modified: ModifiedTime,
) Error!?[]u8 {
    assert(format_text.len < 1000000);
    assert(@sizeOf(ModifiedTime) > 0);
    const moment = epoch_ms_to_datetime(modified.epoch_ms);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    var index: usize = 0;
    while (index < format_text.len) {
        if (format_text[index] != '%') {
            try out.append(allocator, format_text[index]);
            index += 1;
            continue;
        }
        index += 1;
        if (index >= format_text.len) {
            out.deinit(allocator);
            return null;
        }
        const conversion = format_text[index];
        index += 1;
        const days = days_from_civil(moment.year, moment.month, moment.day);
        switch (conversion) {
            '%' => try out.append(allocator, '%'),
            'd' => try append_padded_number(allocator, &out, moment.day, 2),
            'e' => try append_space_padded_number(allocator, &out, moment.day, 2),
            'f' => {
                try append_padded_number(allocator, &out, moment.second, 2);
                try out.append(allocator, '.');
                try append_padded_number(allocator, &out, moment.millisecond, 3);
            },
            'H' => try append_padded_number(allocator, &out, moment.hour, 2),
            'I' => {
                var hour = @mod(moment.hour, 12);
                if (hour == 0) {
                    hour = 12;
                }
                try append_padded_number(allocator, &out, hour, 2);
            },
            'j' => {
                const year_start = days_from_civil(moment.year, 1, 1);
                try append_padded_number(allocator, &out, days - year_start + 1, 3);
            },
            'J' => {
                // SQLite prints the julian day number with %.16g, from its milliseconds
                // since the julian epoch.
                const julian_ms = modified.epoch_ms + 210866760000000;
                const julian = @as(f64, @floatFromInt(julian_ms)) / 86400000.0;
                const spec = PrintfSpec{
                    .left_align = false,
                    .zero_pad = false,
                    .plus_sign = false,
                    .space_sign = false,
                    .alternate = false,
                    .width = 0,
                    .precision = 16,
                    .conversion = 'g',
                };
                const text = try printf_g_piece(allocator, spec, julian, 16);
                defer allocator.free(text);
                try out.appendSlice(allocator, text);
            },
            'k' => try append_space_padded_number(allocator, &out, moment.hour, 2),
            'l' => {
                var hour = @mod(moment.hour, 12);
                if (hour == 0) {
                    hour = 12;
                }
                try append_space_padded_number(allocator, &out, hour, 2);
            },
            'm' => try append_padded_number(allocator, &out, moment.month, 2),
            'M' => try append_padded_number(allocator, &out, moment.minute, 2),
            'p' => {
                if (moment.hour < 12) {
                    try out.appendSlice(allocator, "AM");
                } else {
                    try out.appendSlice(allocator, "PM");
                }
            },
            'P' => {
                if (moment.hour < 12) {
                    try out.appendSlice(allocator, "am");
                } else {
                    try out.appendSlice(allocator, "pm");
                }
            },
            's' => {
                const text = try std.fmt.allocPrint(allocator, "{d}", .{
                    @divFloor(modified.epoch_ms, 1000),
                });
                defer allocator.free(text);
                try out.appendSlice(allocator, text);
            },
            'S' => try append_padded_number(allocator, &out, moment.second, 2),
            'w' => try append_padded_number(allocator, &out, weekday_of_days(days), 1),
            'u' => {
                var weekday = weekday_of_days(days);
                if (weekday == 0) {
                    weekday = 7;
                }
                try append_padded_number(allocator, &out, weekday, 1);
            },
            'W' => {
                // SQLite's (days after January 1 - days after Monday + 7) / 7, so week 01
                // starts on the year's first Monday.
                const day_of_year = days - days_from_civil(moment.year, 1, 1);
                const after_monday = @mod(weekday_of_days(days) + 6, 7);
                const week = @divFloor(day_of_year - after_monday + 7, 7);
                try append_padded_number(allocator, &out, week, 2);
            },
            'U' => {
                // SQLite's (days after January 1 - days after Sunday + 7) / 7, so week 01
                // starts on the year's first Sunday.
                const day_of_year = days - days_from_civil(moment.year, 1, 1);
                const after_sunday = weekday_of_days(days);
                const week = @divFloor(day_of_year - after_sunday + 7, 7);
                try append_padded_number(allocator, &out, week, 2);
            },
            'Y' => try append_padded_number(allocator, &out, moment.year, 4),
            'G', 'g', 'V' => {
                // The ISO 8601 week-numbering year and week, as SQLite reads them from the
                // Thursday of the date's Monday-based week.
                const after_monday = @mod(weekday_of_days(days) + 6, 7);
                const thursday_days = days + 3 - after_monday;
                const thursday = civil_from_days(thursday_days);
                if (conversion == 'V') {
                    const thursday_of_year =
                        thursday_days - days_from_civil(thursday.year, 1, 1);
                    try append_padded_number(
                        allocator,
                        &out,
                        @divFloor(thursday_of_year, 7) + 1,
                        2,
                    );
                } else if (conversion == 'g') {
                    try append_padded_number(allocator, &out, @mod(thursday.year, 100), 2);
                } else {
                    try append_padded_number(allocator, &out, thursday.year, 4);
                }
            },
            'F' => {
                const text = try format_date_text(allocator, moment);
                defer allocator.free(text);
                try out.appendSlice(allocator, text);
            },
            'R' => {
                try append_padded_number(allocator, &out, moment.hour, 2);
                try out.append(allocator, ':');
                try append_padded_number(allocator, &out, moment.minute, 2);
            },
            'T' => {
                const text = try format_time_text(allocator, moment, false);
                defer allocator.free(text);
                try out.appendSlice(allocator, text);
            },
            else => {
                out.deinit(allocator);
                return null;
            },
        }
    }
    return try out.toOwnedSlice(allocator);
}

//
// Appends a number padded with leading zeros to a width, for date and time fields.
//
pub fn append_padded_number(
    allocator: std.mem.Allocator,
    out: *std.ArrayList(u8),
    number: i64,
    width: usize,
) Error!void {
    assert(width >= 1 and width <= 10);
    assert(out.items.len < 1000000);
    const text = try std.fmt.allocPrint(allocator, "{d}", .{number});
    defer allocator.free(text);
    if (text.len < width) {
        try out.appendNTimes(allocator, '0', width - text.len);
    }
    try out.appendSlice(allocator, text);
}

//
// Appends a number padded with leading spaces to a width, for the space-padded date fields.
//
pub fn append_space_padded_number(
    allocator: std.mem.Allocator,
    out: *std.ArrayList(u8),
    number: i64,
    width: usize,
) Error!void {
    assert(width >= 1 and width <= 10);
    assert(out.items.len < 1000000);
    const text = try std.fmt.allocPrint(allocator, "{d}", .{number});
    defer allocator.free(text);
    if (text.len < width) {
        try out.appendNTimes(allocator, ' ', width - text.len);
    }
    try out.appendSlice(allocator, text);
}

//
// Finds a common table expression result by name in the environment chain.
//
pub fn find_cte(env: *const EvalEnv, name: []const u8) ?*Relation {
    assert(name.len > 0);
    assert(env.database.page_size >= 512);
    var level = env.ctes;
    while (level) |scope| {
        for (scope.entries) |entry| {
            if (std.ascii.eqlIgnoreCase(entry.name, name)) {
                return entry.relation;
            }
        }
        level = scope.outer;
    }
    return null;
}

//
// Returns an owned copy of a relation under a new qualifier, which a common table expression
// or subquery reference gives its result. Rows copy only when wanted.
//
pub fn relation_requalify(
    allocator: std.mem.Allocator,
    source: *const Relation,
    qualifier: []const u8,
    include_rows: bool,
) Error!Relation {
    assert(qualifier.len > 0);
    assert(source.cols.len < 1000000);
    const cols = try rel_cols_clone(allocator, source.cols);
    var relation = Relation{
        .cols = cols,
        .rows = .empty,
    };
    errdefer relation_deinit(allocator, &relation);
    for (relation.cols) |*column| {
        allocator.free(column.qualifier);
        column.qualifier = try allocator.dupe(u8, qualifier);
    }
    if (include_rows) {
        try relation.rows.ensureTotalCapacity(allocator, source.rows.items.len);
        for (source.rows.items) |row| {
            relation.rows.appendAssumeCapacity(try values_clone(allocator, row));
        }
    }
    return relation;
}

//
// Builds the relation a from-clause source gives: a table, view, schema table, common table
// expression, table-valued pragma, subquery or join. With rows unwanted it describes the
// columns alone, which preparation and validation use. The outer row serves correlated
// subqueries.
//
pub fn build_from_relation(
    env: *const EvalEnv,
    node: *const FromNode,
    outer: ?*const RowContext,
    include_rows: bool,
) Error!Relation {
    assert(@sizeOf(FromNode) > 0);
    assert(env.database.page_size >= 512);
    const allocator = env.database.allocator;
    switch (node.*) {
        .table => |table_ref| {
            var qualifier: []const u8 = table_ref.name;
            if (table_ref.alias) |alias| {
                qualifier = alias;
            }
            if (table_ref.args) |args| {
                return build_pragma_relation(env, table_ref.name, args, qualifier, include_rows);
            }
            if (starts_with_ignore_case(table_ref.name, "pragma_")) {
                return build_pragma_relation(
                    env,
                    table_ref.name,
                    &.{},
                    qualifier,
                    include_rows,
                );
            }
            if (table_ref.schema == null) {
                if (find_cte(env, table_ref.name)) |cte_relation| {
                    return relation_requalify(allocator, cte_relation, qualifier, include_rows);
                }
            }
            var schema_name: []const u8 = "main";
            if (schema_table_schema(table_ref.schema, table_ref.name, &schema_name)) {
                return build_schema_relation(env, schema_name, qualifier, include_rows);
            }
            const position = find_table(env.database, table_ref.schema, table_ref.name) orelse {
                if (table_ref.schema) |schema| {
                    return fail(env.database, 1, "no such table: {s}.{s}", .{
                        schema,
                        table_ref.name,
                    });
                }
                return fail(env.database, 1, "no such table: {s}", .{table_ref.name});
            };
            const table = &env.database.tables.items[position];
            if (table.is_view) {
                return build_view_relation(env, table, qualifier, outer, include_rows);
            }
            return build_table_relation(env, table, qualifier, include_rows);
        },
        .subquery => |subquery| {
            var qualifier: []const u8 = "";
            if (subquery.alias) |alias| {
                qualifier = alias;
            }
            if (include_rows) {
                var relation = try execute_select(env, subquery.select, outer);
                errdefer relation_deinit(allocator, &relation);
                for (relation.cols) |*column| {
                    allocator.free(column.qualifier);
                    column.qualifier = try allocator.dupe(u8, qualifier);
                }
                return relation;
            }
            var relation = try describe_select(env, subquery.select, outer);
            errdefer relation_deinit(allocator, &relation);
            for (relation.cols) |*column| {
                allocator.free(column.qualifier);
                column.qualifier = try allocator.dupe(u8, qualifier);
            }
            return relation;
        },
        .join => |join| {
            return build_join_relation(env, join, outer, include_rows);
        },
    }
}

//
// Builds the relation a view gives by running or describing its select, then naming the
// columns from the view definition where it gives names.
//
pub fn build_view_relation(
    env: *const EvalEnv,
    table: *const Table,
    qualifier: []const u8,
    outer: ?*const RowContext,
    include_rows: bool,
) Error!Relation {
    assert(table.is_view);
    assert(qualifier.len > 0);
    const allocator = env.database.allocator;
    const select_text = table.view_select orelse {
        return fail(env.database, 1, "view {s} has no select", .{table.name});
    };
    const tokens = try tokenize(env.database, select_text);
    defer tokens_deinit(allocator, tokens);
    var parser = Parser{
        .database = env.database,
        .sql = select_text,
        .tokens = tokens,
        .position = 0,
        .param_names = .empty,
        .param_occurrences = .empty,
        .statement_start = 0,
    };
    defer free_parser_params(&parser);
    const select = try parse_select(&parser);
    defer select_deinit(allocator, select);
    var relation: Relation = undefined;
    if (include_rows) {
        relation = try execute_select(env, select, outer);
    } else {
        relation = try describe_select(env, select, outer);
    }
    errdefer relation_deinit(allocator, &relation);
    for (relation.cols, 0..) |*column, index| {
        allocator.free(column.qualifier);
        column.qualifier = try allocator.dupe(u8, qualifier);
        if (index < table.columns.len) {
            allocator.free(column.name);
            column.name = try allocator.dupe(u8, table.columns[index].name);
            if (column.table_name) |old| {
                allocator.free(old);
            }
            column.table_name = try allocator.dupe(u8, table.name);
            if (column.column_name) |old| {
                allocator.free(old);
            }
            column.column_name = try allocator.dupe(u8, table.columns[index].name);
            if (column.database_name) |old| {
                allocator.free(old);
            }
            column.database_name = try allocator.dupe(u8, table.schema_name);
            if (table.columns[index].type_name) |type_name| {
                if (column.type_name) |old| {
                    allocator.free(old);
                }
                column.type_name = try allocator.dupe(u8, type_name);
            }
        }
    }
    return relation;
}

//
// Builds the relation a join gives: the merged columns and, when rows are wanted, the
// nested-loop combination of both sides under the join kind and condition. USING and
// NATURAL joins merge their common columns to the front, coalesced across the sides.
//
pub fn build_join_relation(
    env: *const EvalEnv,
    join: *const JoinNode,
    outer: ?*const RowContext,
    include_rows: bool,
) Error!Relation {
    assert(@sizeOf(JoinNode) > 0);
    assert(env.database.page_size >= 512);
    const allocator = env.database.allocator;
    var left = try build_from_relation(env, join.left, outer, include_rows);
    defer relation_deinit(allocator, &left);
    var right = try build_from_relation(env, join.right, outer, include_rows);
    defer relation_deinit(allocator, &right);
    var using_names: std.ArrayList([]const u8) = .empty;
    defer using_names.deinit(allocator);
    if (join.using) |using| {
        for (using) |name| {
            try using_names.append(allocator, name);
        }
    } else {
        if (join.natural) {
            for (left.cols) |left_column| {
                if (left_column.hidden) {
                    continue;
                }
                for (right.cols) |right_column| {
                    if (right_column.hidden) {
                        continue;
                    }
                    if (std.ascii.eqlIgnoreCase(left_column.name, right_column.name)) {
                        var already = false;
                        for (using_names.items) |name| {
                            if (std.ascii.eqlIgnoreCase(name, left_column.name)) {
                                already = true;
                            }
                        }
                        if (!already) {
                            try using_names.append(allocator, left_column.name);
                        }
                    }
                }
            }
        }
    }
    var left_using = try allocator.alloc(?usize, using_names.items.len);
    defer allocator.free(left_using);
    var right_using = try allocator.alloc(?usize, using_names.items.len);
    defer allocator.free(right_using);
    for (using_names.items, 0..) |name, index| {
        var ambiguous = false;
        left_using[index] = resolve_column_quiet(left.cols, null, name, &ambiguous);
        right_using[index] = resolve_column_quiet(right.cols, null, name, &ambiguous);
        if (left_using[index] == null or right_using[index] == null) {
            return fail(
                env.database,
                1,
                "cannot join using column {s} - column not present in both tables",
                .{name},
            );
        }
    }
    var cols: std.ArrayList(RelCol) = .empty;
    errdefer {
        rel_cols_list_deinit(allocator, &cols);
    }
    var sources: std.ArrayList(JoinSource) = .empty;
    defer sources.deinit(allocator);
    for (using_names.items, 0..) |name, index| {
        _ = name;
        try cols.append(allocator, try rel_col_clone(allocator, &left.cols[left_using[index].?]));
        try sources.append(allocator, .{
            .side = .both,
            .left_index = left_using[index].?,
            .right_index = right_using[index].?,
        });
    }
    for (left.cols, 0..) |column, index| {
        if (index_in_optional_list(left_using, index) and using_names.items.len > 0) {
            continue;
        }
        try cols.append(allocator, try rel_col_clone(allocator, &column));
        try sources.append(allocator, .{
            .side = .left,
            .left_index = index,
            .right_index = 0,
        });
    }
    for (right.cols, 0..) |column, index| {
        if (index_in_optional_list(right_using, index) and using_names.items.len > 0) {
            continue;
        }
        try cols.append(allocator, try rel_col_clone(allocator, &column));
        try sources.append(allocator, .{
            .side = .right,
            .left_index = 0,
            .right_index = index,
        });
    }
    var relation = Relation{
        .cols = try cols.toOwnedSlice(allocator),
        .rows = .empty,
    };
    cols = .empty;
    errdefer relation_deinit(allocator, &relation);
    if (join.on_expr) |on_expr| {
        try validate_expr(env, relation.cols, outer, on_expr, false);
    }
    if (!include_rows) {
        return relation;
    }
    const right_matched = try allocator.alloc(bool, right.rows.items.len);
    defer allocator.free(right_matched);
    @memset(right_matched, false);
    for (left.rows.items) |left_row| {
        var matched = false;
        for (right.rows.items, 0..) |right_row, right_index| {
            const combined = try join_combined_row(
                allocator,
                sources.items,
                left_row,
                right_row,
            );
            var keep = true;
            if (join.on_expr) |on_expr| {
                const context = RowContext{
                    .cols = relation.cols,
                    .values = combined,
                    .outer = outer,
                };
                const condition = try eval_expr(env, &context, on_expr);
                const truth = value_truth(condition);
                value_deinit(allocator, condition);
                keep = truth != null and truth.?;
            }
            if (using_names.items.len > 0) {
                for (left_using, right_using) |left_index, right_column_index| {
                    const left_value = left_row[left_index.?];
                    const right_value = right_row[right_column_index.?];
                    if (left_value == .null or right_value == .null) {
                        keep = false;
                    } else {
                        const collation = left.cols[left_index.?].collation;
                        if (compare_values(left_value, right_value, collation) != 0) {
                            keep = false;
                        }
                    }
                }
            }
            if (keep) {
                matched = true;
                right_matched[right_index] = true;
                try relation.rows.append(allocator, combined);
            } else {
                values_deinit(allocator, combined);
            }
        }
        if (!matched and (join.kind == .left or join.kind == .full)) {
            const combined = try join_combined_row(allocator, sources.items, left_row, null);
            try relation.rows.append(allocator, combined);
        }
    }
    if (join.kind == .right or join.kind == .full) {
        for (right.rows.items, 0..) |right_row, right_index| {
            if (!right_matched[right_index]) {
                const combined = try join_combined_row(
                    allocator,
                    sources.items,
                    null,
                    right_row,
                );
                try relation.rows.append(allocator, combined);
            }
        }
    }
    return relation;
}

//
// Where one joined column takes its value from: the left row, the right row, or both
// coalesced for a USING or NATURAL common column.
//
pub const JoinSource = struct {
    side: enum {
        left,
        right,
        both,
    },
    left_index: usize,
    right_index: usize,
};

//
// Returns whether an index stands in a list of optional indexes, which marks the merged
// columns of a USING join.
//
pub fn index_in_optional_list(list: []const ?usize, index: usize) bool {
    assert(list.len < 1000000);
    assert(index < 1000000);
    for (list) |entry| {
        if (entry != null and entry.? == index) {
            return true;
        }
    }
    return false;
}

//
// Builds one joined row from a left row, a right row or either alone with the other side
// null, following the column sources. The caller owns the row values.
//
pub fn join_combined_row(
    allocator: std.mem.Allocator,
    sources: []const JoinSource,
    left_row: ?[]const Value,
    right_row: ?[]const Value,
) Error![]Value {
    assert(sources.len < 1000000);
    assert(@sizeOf(JoinSource) > 0);
    const values = try allocator.alloc(Value, sources.len);
    var filled: usize = 0;
    errdefer {
        for (values[0..filled]) |value| {
            value_deinit(allocator, value);
        }
        allocator.free(values);
    }
    for (sources) |source| {
        var value: Value = .null;
        switch (source.side) {
            .left => {
                if (left_row) |row| {
                    value = try value_clone(allocator, row[source.left_index]);
                }
            },
            .right => {
                if (right_row) |row| {
                    value = try value_clone(allocator, row[source.right_index]);
                }
            },
            .both => {
                var taken = false;
                if (left_row) |row| {
                    if (row[source.left_index] != .null) {
                        value = try value_clone(allocator, row[source.left_index]);
                        taken = true;
                    }
                }
                if (!taken) {
                    if (right_row) |row| {
                        value = try value_clone(allocator, row[source.right_index]);
                    }
                }
            },
        }
        values[filled] = value;
        filled += 1;
    }
    return values;
}

//
// Encodes a row of values as a hash key where equal values under the given collations encode
// alike: numbers compare across integer and real, text folds by its collation and null equals
// null. Grouping, distinct and compound selects key on this. The caller frees the key.
//
pub fn encode_values_key(
    allocator: std.mem.Allocator,
    values: []const Value,
    collations: []const []const u8,
) Error![]u8 {
    assert(values.len < 1000000);
    assert(collations.len == values.len or collations.len == 0);
    var key: std.ArrayList(u8) = .empty;
    errdefer key.deinit(allocator);
    for (values, 0..) |value, index| {
        var collation: []const u8 = "BINARY";
        if (index < collations.len) {
            collation = collations[index];
        }
        switch (value) {
            .null => try key.append(allocator, 'n'),
            .integer => |number| {
                try key.append(allocator, 'i');
                var bytes: [8]u8 = undefined;
                std.mem.writeInt(i64, &bytes, number, .big);
                try key.appendSlice(allocator, &bytes);
            },
            .real => |number| {
                const as_integer = real_maybe_integer(number);
                if (as_integer == .integer) {
                    try key.append(allocator, 'i');
                    var bytes: [8]u8 = undefined;
                    std.mem.writeInt(i64, &bytes, as_integer.integer, .big);
                    try key.appendSlice(allocator, &bytes);
                } else {
                    try key.append(allocator, 'r');
                    var bytes: [8]u8 = undefined;
                    std.mem.writeInt(u64, &bytes, @bitCast(number), .big);
                    try key.appendSlice(allocator, &bytes);
                }
            },
            .text => |text| {
                try key.append(allocator, 't');
                var slice: []const u8 = text;
                if (std.ascii.eqlIgnoreCase(collation, "RTRIM")) {
                    slice = std.mem.trimEnd(u8, slice, " ");
                }
                var length_bytes: [8]u8 = undefined;
                std.mem.writeInt(u64, &length_bytes, slice.len, .big);
                try key.appendSlice(allocator, &length_bytes);
                if (std.ascii.eqlIgnoreCase(collation, "NOCASE")) {
                    for (slice) |byte| {
                        try key.append(allocator, std.ascii.toUpper(byte));
                    }
                } else {
                    try key.appendSlice(allocator, slice);
                }
            },
            .blob => |bytes| {
                try key.append(allocator, 'b');
                var length_bytes: [8]u8 = undefined;
                std.mem.writeInt(u64, &length_bytes, bytes.len, .big);
                try key.appendSlice(allocator, &length_bytes);
                try key.appendSlice(allocator, bytes);
            },
        }
    }
    return key.toOwnedSlice(allocator);
}

//
// One expanded result item: either a column taken straight from the input relation or an
// expression to evaluate, with the alias and source text naming its output column.
//
pub const ExpandedItem = struct {
    expr: ?*const Expr,
    column_index: ?usize,
    alias: ?[]const u8,
    source_text: []const u8,
};

//
// Expands result columns against input columns, turning each star into the columns it
// covers. The caller frees the returned list; the expressions and texts stay borrowed.
//
pub fn expand_result_items(
    env: *const EvalEnv,
    cols: []const RelCol,
    items: []const ResultColumn,
) Error![]ExpandedItem {
    assert(items.len > 0);
    assert(env.database.page_size >= 512);
    const allocator = env.database.allocator;
    var expanded: std.ArrayList(ExpandedItem) = .empty;
    errdefer expanded.deinit(allocator);
    for (items) |*item| {
        if (item.expr.* == .star) {
            const qualifier = item.expr.star;
            var matched: usize = 0;
            for (cols, 0..) |column, index| {
                if (column.hidden) {
                    continue;
                }
                if (qualifier) |qualifier_name| {
                    if (!std.ascii.eqlIgnoreCase(column.qualifier, qualifier_name)) {
                        continue;
                    }
                }
                matched += 1;
                try expanded.append(allocator, .{
                    .expr = null,
                    .column_index = index,
                    .alias = null,
                    .source_text = item.source_text,
                });
            }
            if (qualifier != null and matched == 0) {
                return fail(env.database, 1, "no such table: {s}", .{qualifier.?});
            }
            if (matched == 0) {
                return fail(env.database, 1, "near \"*\": syntax error", .{});
            }
            continue;
        }
        try expanded.append(allocator, .{
            .expr = item.expr,
            .column_index = null,
            .alias = item.alias,
            .source_text = item.source_text,
        });
    }
    return expanded.toOwnedSlice(allocator);
}

//
// Builds the output column descriptions for expanded result items: a straight column keeps
// its origin, an expression takes its alias, its column name or its source text, and a plain
// column expression keeps the origin of the column it names. The caller frees the list as
// part of a relation.
//
pub fn expanded_output_cols(
    env: *const EvalEnv,
    cols: []const RelCol,
    outer: ?*const RowContext,
    expanded: []const ExpandedItem,
) Error![]RelCol {
    assert(expanded.len > 0);
    assert(env.database.page_size >= 512);
    const allocator = env.database.allocator;
    const output = try allocator.alloc(RelCol, expanded.len);
    var filled: usize = 0;
    errdefer {
        rel_cols_partial_deinit(allocator, output, filled);
    }
    for (expanded) |item| {
        if (item.column_index) |index| {
            const source = &cols[index];
            output[filled] = try rel_col_build(
                allocator,
                "",
                source.name,
                source.table_name,
                source.column_name,
                source.database_name,
                source.type_name,
                source.affinity,
                source.collation,
                source.hidden,
            );
            filled += 1;
            continue;
        }
        const expr = item.expr.?;
        var name: []const u8 = item.source_text;
        if (item.alias) |alias| {
            name = alias;
        } else {
            if (expr.* == .column) {
                name = expr.column.name;
            }
        }
        var table_name: ?[]const u8 = null;
        var column_name: ?[]const u8 = null;
        var database_name: ?[]const u8 = null;
        var type_name: ?[]const u8 = null;
        if (expr.* == .column) {
            var ambiguous = false;
            var source_cols = cols;
            var index = resolve_column_quiet(
                cols,
                expr.column.table,
                expr.column.name,
                &ambiguous,
            );
            if (index == null) {
                var level = outer;
                while (level) |context| {
                    var outer_ambiguous = false;
                    index = resolve_column_quiet(
                        context.cols,
                        expr.column.table,
                        expr.column.name,
                        &outer_ambiguous,
                    );
                    if (index != null) {
                        source_cols = context.cols;
                        break;
                    }
                    level = context.outer;
                }
            }
            if (index) |column_index| {
                const source = &source_cols[column_index];
                table_name = source.table_name;
                column_name = source.column_name;
                database_name = source.database_name;
                type_name = source.type_name;
            }
        }
        output[filled] = try rel_col_build(
            allocator,
            "",
            name,
            table_name,
            column_name,
            database_name,
            type_name,
            expr_affinity(cols, outer, expr),
            expr_collation(cols, outer, expr),
            false,
        );
        filled += 1;
    }
    return output;
}

//
// Describes a select statement: its output columns with no rows, validating the tables,
// columns and functions it names. Common table expressions describe in order so later ones
// can name earlier ones.
//
pub fn describe_select(
    env: *const EvalEnv,
    select: *const Select,
    outer: ?*const RowContext,
) Error!Relation {
    assert(select.cores.len >= 1);
    assert(env.database.page_size >= 512);
    const allocator = env.database.allocator;
    var cte_relations: std.ArrayList(Relation) = .empty;
    defer {
        for (cte_relations.items) |*relation| {
            relation_deinit(allocator, relation);
        }
        cte_relations.deinit(allocator);
    }
    var entries: std.ArrayList(CteEntry) = .empty;
    defer entries.deinit(allocator);
    var scope = CteEnv{
        .entries = &.{},
        .outer = env.ctes,
    };
    var inner_env = EvalEnv{
        .database = env.database,
        .bindings = env.bindings,
        .ctes = &scope,
    };
    for (select.ctes) |*cte| {
        scope.entries = entries.items;
        var described: Relation = undefined;
        if (select.recursive and cte.select.cores.len > 1) {
            described = try describe_select_core(&inner_env, &cte.select.cores[0], outer);
        } else {
            described = try describe_select(&inner_env, cte.select, outer);
        }
        try apply_cte_column_names(allocator, &described, cte);
        try cte_relations.append(allocator, described);
        try entries.append(allocator, .{
            .name = cte.name,
            .relation = &cte_relations.items[cte_relations.items.len - 1],
        });
    }
    scope.entries = entries.items;
    var result = try describe_select_core(&inner_env, &select.cores[0], outer);
    errdefer relation_deinit(allocator, &result);
    for (select.cores[1..], 0..) |*core, index| {
        var described = try describe_select_core(&inner_env, core, outer);
        defer relation_deinit(allocator, &described);
        if (described.cols.len != result.cols.len) {
            return compound_column_count_error(env, select.compound_ops[index]);
        }
    }
    if (select.order_by.len > 0 and select.cores.len == 1) {
        try validate_order_terms(&inner_env, select, &result, outer);
    }
    if (select.limit) |limit| {
        try validate_expr(&inner_env, &.{}, outer, limit, false);
    }
    if (select.offset) |offset| {
        try validate_expr(&inner_env, &.{}, outer, offset, false);
    }
    return result;
}

//
// Renames the columns of a common table expression result from its column name list when it
// gives one, checking the counts match.
//
pub fn apply_cte_column_names(
    allocator: std.mem.Allocator,
    relation: *Relation,
    cte: *const Cte,
) Error!void {
    assert(cte.name.len > 0);
    assert(@sizeOf(Relation) > 0);
    if (cte.columns) |columns| {
        if (columns.len != relation.cols.len) {
            return error.SqliteError;
        }
        for (relation.cols, 0..) |*column, index| {
            allocator.free(column.name);
            column.name = try allocator.dupe(u8, columns[index]);
        }
    }
}

//
// Gives the error for compound select cores whose column counts differ, naming the operator
// between them as SQLite does.
//
pub fn compound_column_count_error(env: *const EvalEnv, op: CompoundOp) Error {
    assert(env.database.page_size >= 512);
    assert(@intFromEnum(op) <= 5);
    var word: []const u8 = "UNION";
    if (op == .intersect_op or op == .intersect_all) {
        word = "INTERSECT";
    }
    if (op == .except_op or op == .except_all) {
        word = "EXCEPT";
    }
    return fail(
        env.database,
        1,
        "all SELECTs to the left and right of {s} do not have the same number of result columns",
        .{word},
    );
}

//
// Validates ORDER BY terms of a single-core select against its input and output columns,
// allowing ordinals and output names.
//
pub fn validate_order_terms(
    env: *const EvalEnv,
    select: *const Select,
    output: *const Relation,
    outer: ?*const RowContext,
) Error!void {
    assert(select.cores.len == 1);
    assert(env.database.page_size >= 512);
    const core = &select.cores[0];
    if (core.values_rows != null) {
        for (select.order_by) |term| {
            try validate_order_term_output(env, output, term.expr);
        }
        return;
    }
    var input = try core_input_relation(env, core, outer, false);
    defer relation_deinit(env.database.allocator, &input);
    for (select.order_by, 0..) |term, index| {
        if (order_term_ordinal(term.expr)) |ordinal| {
            if (ordinal < 1 or ordinal > @as(i64, @intCast(output.cols.len))) {
                return fail(
                    env.database,
                    1,
                    "{s} ORDER BY term out of range - should be between 1 and {d}",
                    .{ ordinal_word(index + 1), output.cols.len },
                );
            }
            continue;
        }
        if (term.expr.* == .column and term.expr.column.table == null) {
            var output_match = false;
            for (output.cols) |column| {
                if (std.ascii.eqlIgnoreCase(column.name, term.expr.column.name)) {
                    output_match = true;
                }
            }
            if (output_match) {
                continue;
            }
        }
        try validate_expr(env, input.cols, outer, term.expr, true);
    }
}

//
// Validates an ORDER BY term against output columns alone, for compound and VALUES selects
// where no input relation stands behind the ordering.
//
pub fn validate_order_term_output(
    env: *const EvalEnv,
    output: *const Relation,
    expr: *const Expr,
) Error!void {
    assert(env.database.page_size >= 512);
    assert(@sizeOf(Expr) > 0);
    if (order_term_ordinal(expr)) |ordinal| {
        if (ordinal < 1 or ordinal > @as(i64, @intCast(output.cols.len))) {
            return fail(
                env.database,
                1,
                "1st ORDER BY term out of range - should be between 1 and {d}",
                .{
                output.cols.len,
            });
        }
        return;
    }
    try validate_expr(env, output.cols, null, expr, false);
}

//
// Returns the ordinal an ORDER BY term names when it is a whole-number literal, or null when
// it is any other expression.
//
pub fn order_term_ordinal(expr: *const Expr) ?i64 {
    assert(@sizeOf(Expr) > 0);
    assert(@alignOf(Expr) >= 1);
    if (expr.* == .literal and expr.literal == .integer) {
        return expr.literal.integer;
    }
    return null;
}

//
// Returns the ordinal word for a position in an error message: 1st, 2nd, 3rd and so on.
//
pub fn ordinal_word(position: usize) []const u8 {
    assert(position >= 1);
    assert(position < 1000);
    switch (position) {
        1 => return "1st",
        2 => return "2nd",
        3 => return "3rd",
        4 => return "4th",
        5 => return "5th",
        6 => return "6th",
        7 => return "7th",
        8 => return "8th",
        9 => return "9th",
        10 => return "10th",
        else => return "11th",
    }
}

//
// Builds the input relation of a select core: its from relation, or one empty row of no
// columns when it has no from clause. Rows copy only when wanted.
//
pub fn core_input_relation(
    env: *const EvalEnv,
    core: *const SelectCore,
    outer: ?*const RowContext,
    include_rows: bool,
) Error!Relation {
    assert(@sizeOf(SelectCore) > 0);
    assert(env.database.page_size >= 512);
    if (core.from) |from| {
        return build_from_relation(env, from, outer, include_rows);
    }
    var relation = Relation{
        .cols = try env.database.allocator.alloc(RelCol, 0),
        .rows = .empty,
    };
    errdefer relation_deinit(env.database.allocator, &relation);
    if (include_rows) {
        const row = try env.database.allocator.alloc(Value, 0);
        try relation.rows.append(env.database.allocator, row);
    }
    return relation;
}

//
// Describes one select core: its output columns, validating its clauses against the input
// columns.
//
pub fn describe_select_core(
    env: *const EvalEnv,
    core: *const SelectCore,
    outer: ?*const RowContext,
) Error!Relation {
    assert(@sizeOf(SelectCore) > 0);
    assert(env.database.page_size >= 512);
    const allocator = env.database.allocator;
    if (core.values_rows) |rows| {
        const width = rows[0].len;
        for (rows) |row| {
            if (row.len != width) {
                return fail(env.database, 1, "all VALUES must have the same number of terms", .{});
            }
            for (row) |expr| {
                try validate_expr(env, &.{}, outer, expr, false);
            }
        }
        const cols = try allocator.alloc(RelCol, width);
        var filled: usize = 0;
        errdefer {
            rel_cols_partial_deinit(allocator, cols, filled);
        }
        while (filled < width) : (filled += 1) {
            cols[filled] = .{
                .qualifier = try allocator.dupe(u8, ""),
                .name = try std.fmt.allocPrint(allocator, "column{d}", .{filled + 1}),
                .table_name = null,
                .column_name = null,
                .database_name = null,
                .type_name = null,
                .affinity = .blob,
                .collation = try allocator.dupe(u8, "BINARY"),
                .hidden = false,
            };
        }
        return .{
            .cols = cols,
            .rows = .empty,
        };
    }
    var input = try core_input_relation(env, core, outer, false);
    defer relation_deinit(allocator, &input);
    if (core.where_expr) |where_expr| {
        try validate_expr(env, input.cols, outer, where_expr, false);
    }
    if (core.having) |having| {
        try validate_expr(env, input.cols, outer, having, true);
    }
    const expanded = try expand_result_items(env, input.cols, core.items);
    defer allocator.free(expanded);
    for (core.group_by, 0..) |group_expr, position| {
        switch (try group_term(env, expanded, group_expr, position)) {
            .expr => |expr| try validate_expr(env, input.cols, outer, expr, false),
            .column => {},
        }
    }
    for (expanded) |item| {
        if (item.expr) |expr| {
            try validate_expr(env, input.cols, outer, expr, true);
        }
    }
    const cols = try expanded_output_cols(env, input.cols, outer, expanded);
    return .{
        .cols = cols,
        .rows = .empty,
    };
}

//
// One projected row with its ORDER BY key values, carried through distinct, sorting and
// limiting before the keys are dropped.
//
pub const ProjectedRow = struct {
    values: []Value,
    keys: []Value,
};

//
// Frees projected rows and their key values.
//
pub fn projected_rows_deinit(allocator: std.mem.Allocator, rows: []ProjectedRow) void {
    assert(rows.len < 10000000);
    assert(@sizeOf(ProjectedRow) > 0);
    for (rows) |row| {
        values_deinit(allocator, row.values);
        values_deinit(allocator, row.keys);
    }
    allocator.free(rows);
}

//
// The comparison context for sorting projected rows: the order terms and the collation each
// term sorts under.
//
pub const SortContext = struct {
    terms: []const OrderTerm,
    collations: []const []const u8,
};

//
// Returns whether one projected row sorts before another under the order terms, with null
// placement following each term direction unless the term states it.
//
pub fn projected_row_less(context: SortContext, left: ProjectedRow, right: ProjectedRow) bool {
    assert(context.terms.len == context.collations.len);
    assert(left.keys.len == context.terms.len);
    for (context.terms, 0..) |term, index| {
        const left_value = left.keys[index];
        const right_value = right.keys[index];
        if (left_value == .null and right_value == .null) {
            continue;
        }
        var nulls_first = !term.descending;
        if (term.nulls_first) |stated| {
            nulls_first = stated;
        }
        if (left_value == .null) {
            return nulls_first;
        }
        if (right_value == .null) {
            return !nulls_first;
        }
        var order = compare_values(left_value, right_value, context.collations[index]);
        if (term.descending) {
            order = -order;
        }
        if (order < 0) {
            return true;
        }
        if (order > 0) {
            return false;
        }
    }
    return false;
}

//
// Sorts projected rows by their keys under the order terms and collations given.
//
pub fn sort_projected_rows(
    rows: []ProjectedRow,
    terms: []const OrderTerm,
    collations: []const []const u8,
) void {
    assert(terms.len == collations.len);
    assert(rows.len < 10000000);
    if (terms.len == 0 or rows.len < 2) {
        return;
    }
    std.sort.block(ProjectedRow, rows, SortContext{
        .terms = terms,
        .collations = collations,
    }, projected_row_less);
}

//
// Removes duplicate projected rows keeping the first of each, comparing output values under
// the output collations. The list shrinks in place and the caller keeps ownership.
//
pub fn dedup_projected_rows(
    allocator: std.mem.Allocator,
    rows: *std.ArrayList(ProjectedRow),
    collations: []const []const u8,
) Error!void {
    assert(rows.items.len < 10000000);
    assert(@sizeOf(ProjectedRow) > 0);
    var seen = std.StringHashMap(void).init(allocator);
    defer seen.deinit();
    var keys: std.ArrayList([]u8) = .empty;
    defer {
        for (keys.items) |key| {
            allocator.free(key);
        }
        keys.deinit(allocator);
    }
    var kept: std.ArrayList(ProjectedRow) = .empty;
    errdefer kept.deinit(allocator);
    for (rows.items) |row| {
        const key = try encode_values_key(allocator, row.values, collations);
        if (seen.contains(key)) {
            allocator.free(key);
            values_deinit(allocator, row.values);
            values_deinit(allocator, row.keys);
            continue;
        }
        try seen.put(key, {});
        try keys.append(allocator, key);
        try kept.append(allocator, row);
    }
    rows.deinit(allocator);
    rows.* = kept;
}

//
// Evaluates a limit or offset expression to a count, with null reading as no limit for a
// limit and zero for an offset, which the caller decides from the sign it keeps.
//
pub fn eval_limit_value(
    env: *const EvalEnv,
    outer: ?*const RowContext,
    expr: ?*const Expr,
) Error!?i64 {
    assert(env.database.page_size >= 512);
    assert(@sizeOf(Expr) > 0);
    if (expr == null) {
        return null;
    }
    const value = try eval_expr(env, outer, expr.?);
    defer value_deinit(env.database.allocator, value);
    if (value == .null) {
        return null;
    }
    return value_to_integer(value);
}

//
// Executes a select statement and returns its relation of output columns and rows. Common
// table expressions materialise first, recursive ones by iteration, then cores combine under
// their compound operators before ordering and limiting apply.
//
pub fn execute_select(
    env: *const EvalEnv,
    select: *const Select,
    outer: ?*const RowContext,
) Error!Relation {
    assert(select.cores.len >= 1);
    assert(env.database.page_size >= 512);
    const allocator = env.database.allocator;
    var cte_relations: std.ArrayList(Relation) = .empty;
    defer {
        for (cte_relations.items) |*relation| {
            relation_deinit(allocator, relation);
        }
        cte_relations.deinit(allocator);
    }
    var entries: std.ArrayList(CteEntry) = .empty;
    defer entries.deinit(allocator);
    var scope = CteEnv{
        .entries = &.{},
        .outer = env.ctes,
    };
    var inner_env = EvalEnv{
        .database = env.database,
        .bindings = env.bindings,
        .ctes = &scope,
    };
    try cte_relations.ensureTotalCapacity(allocator, select.ctes.len);
    try entries.ensureTotalCapacity(allocator, select.ctes.len);
    for (select.ctes) |*cte| {
        scope.entries = entries.items;
        var relation = try execute_cte(&inner_env, select.recursive, cte, outer, &scope);
        errdefer relation_deinit(allocator, &relation);
        try apply_cte_column_names(allocator, &relation, cte);
        cte_relations.appendAssumeCapacity(relation);
        entries.appendAssumeCapacity(.{
            .name = cte.name,
            .relation = &cte_relations.items[cte_relations.items.len - 1],
        });
    }
    scope.entries = entries.items;
    if (select.cores.len == 1) {
        return execute_single_core(
            &inner_env,
            &select.cores[0],
            select.order_by,
            select.limit,
            select.offset,
            outer,
        );
    }
    var relations: std.ArrayList(Relation) = .empty;
    defer {
        for (relations.items) |*relation| {
            relation_deinit(allocator, relation);
        }
        relations.deinit(allocator);
    }
    for (select.cores) |*core| {
        const relation = try execute_single_core(&inner_env, core, &.{}, null, null, outer);
        try relations.append(allocator, relation);
    }
    var ops: std.ArrayList(CompoundOp) = .empty;
    defer ops.deinit(allocator);
    try ops.appendSlice(allocator, select.compound_ops);
    while (ops.items.len > 0) {
        var combine_at: usize = 0;
        for (ops.items, 0..) |op, index| {
            if (op == .intersect_op or op == .intersect_all) {
                combine_at = index;
                break;
            }
        }
        const combined = try combine_relations(
            &inner_env,
            &relations.items[combine_at],
            &relations.items[combine_at + 1],
            ops.items[combine_at],
        );
        relation_deinit(allocator, &relations.items[combine_at]);
        relation_deinit(allocator, &relations.items[combine_at + 1]);
        relations.items[combine_at] = combined;
        _ = relations.orderedRemove(combine_at + 1);
        _ = ops.orderedRemove(combine_at);
    }
    var result = relations.items[0];
    relations.items[0] = .{
        .cols = try allocator.alloc(RelCol, 0),
        .rows = .empty,
    };
    errdefer relation_deinit(allocator, &result);
    try order_relation_rows(&inner_env, &result, select.order_by);
    try limit_relation_rows(&inner_env, &result, select.limit, select.offset, outer);
    return result;
}

//
// Executes one common table expression. A recursive one runs its first core for the seed
// rows, then its second core against the rows each round produced until a round adds none,
// with UNION dropping rows already seen.
//
pub fn execute_cte(
    env: *const EvalEnv,
    recursive: bool,
    cte: *const Cte,
    outer: ?*const RowContext,
    scope: *CteEnv,
) Error!Relation {
    assert(cte.name.len > 0);
    assert(env.database.page_size >= 512);
    const allocator = env.database.allocator;
    if (!recursive or cte.select.cores.len < 2) {
        return execute_select(env, cte.select, outer);
    }
    const inner = cte.select;
    var accumulated = try execute_single_core(env, &inner.cores[0], &.{}, null, null, outer);
    errdefer relation_deinit(allocator, &accumulated);
    try apply_cte_column_names(allocator, &accumulated, cte);
    const union_all = inner.compound_ops[0] == .union_all;
    if (!union_all) {
        try dedup_relation_rows(allocator, &accumulated);
    }
    var batch = try relation_requalify(allocator, &accumulated, cte.name, true);
    defer relation_deinit(allocator, &batch);
    var rounds: usize = 0;
    while (batch.rows.items.len > 0) {
        rounds += 1;
        if (rounds > 100000 or accumulated.rows.items.len > 1000000) {
            return fail(env.database, 1, "recursive common table expression is too large", .{});
        }
        var entries: std.ArrayList(CteEntry) = .empty;
        defer entries.deinit(allocator);
        try entries.appendSlice(allocator, scope.entries);
        try entries.append(allocator, .{
            .name = cte.name,
            .relation = &batch,
        });
        var round_scope = CteEnv{
            .entries = entries.items,
            .outer = scope.outer,
        };
        var round_env = EvalEnv{
            .database = env.database,
            .bindings = env.bindings,
            .ctes = &round_scope,
        };
        var produced = try execute_single_core(
            &round_env,
            &inner.cores[1],
            &.{},
            null,
            null,
            outer,
        );
        defer relation_deinit(allocator, &produced);
        var next_batch = Relation{
            .cols = try rel_cols_clone(allocator, accumulated.cols),
            .rows = .empty,
        };
        errdefer relation_deinit(allocator, &next_batch);
        for (produced.rows.items) |row| {
            if (row.len != accumulated.cols.len) {
                return compound_column_count_error(env, inner.compound_ops[0]);
            }
            if (!union_all and relation_contains_row(&accumulated, row)) {
                continue;
            }
            try accumulated.rows.append(allocator, try values_clone(allocator, row));
            try next_batch.rows.append(allocator, try values_clone(allocator, row));
        }
        relation_deinit(allocator, &batch);
        batch = next_batch;
        next_batch = .{
            .cols = try allocator.alloc(RelCol, 0),
            .rows = .empty,
        };
        relation_deinit(allocator, &next_batch);
    }
    return accumulated;
}

//
// Returns whether a relation already holds a row equal to the given values under binary
// collation, which recursive UNION and compound operators test.
//
pub fn relation_contains_row(relation: *const Relation, values: []const Value) bool {
    assert(relation.cols.len == values.len);
    assert(@sizeOf(Relation) > 0);
    for (relation.rows.items) |row| {
        var equal = true;
        for (row, values) |left, right| {
            if (compare_values(left, right, "BINARY") != 0) {
                equal = false;
                break;
            }
        }
        if (equal) {
            return true;
        }
    }
    return false;
}

//
// Removes duplicate rows from a relation in place, keeping the first of each.
//
pub fn dedup_relation_rows(allocator: std.mem.Allocator, relation: *Relation) Error!void {
    assert(@sizeOf(Relation) > 0);
    assert(relation.rows.items.len < 10000000);
    var projected: std.ArrayList(ProjectedRow) = .empty;
    defer projected.deinit(allocator);
    for (relation.rows.items) |row| {
        try projected.append(allocator, .{
            .values = row,
            .keys = try allocator.alloc(Value, 0),
        });
    }
    relation.rows.clearRetainingCapacity();
    const collations = try relation_collations(allocator, relation);
    defer allocator.free(collations);
    try dedup_projected_rows(allocator, &projected, collations);
    for (projected.items) |row| {
        allocator.free(row.keys);
        try relation.rows.append(allocator, row.values);
    }
}

//
// Returns the collation name of each relation column as a borrowed list. The caller frees
// the list alone.
//
pub fn relation_collations(
    allocator: std.mem.Allocator,
    relation: *const Relation,
) Error![][]const u8 {
    assert(@sizeOf(Relation) > 0);
    assert(relation.cols.len < 1000000);
    const collations = try allocator.alloc([]const u8, relation.cols.len);
    for (relation.cols, 0..) |column, index| {
        collations[index] = column.collation;
    }
    return collations;
}

//
// Combines two relations under a compound operator into a new relation with the left
// columns. UNION, INTERSECT and EXCEPT drop duplicates; their ALL forms keep counts.
//
pub fn combine_relations(
    env: *const EvalEnv,
    left: *Relation,
    right: *Relation,
    op: CompoundOp,
) Error!Relation {
    assert(@sizeOf(Relation) > 0);
    assert(env.database.page_size >= 512);
    const allocator = env.database.allocator;
    if (left.cols.len != right.cols.len) {
        return compound_column_count_error(env, op);
    }
    var result = Relation{
        .cols = try rel_cols_clone(allocator, left.cols),
        .rows = .empty,
    };
    errdefer relation_deinit(allocator, &result);
    const collations = try relation_collations(allocator, left);
    defer allocator.free(collations);
    switch (op) {
        .union_all => {
            for (left.rows.items) |row| {
                try result.rows.append(allocator, try values_clone(allocator, row));
            }
            for (right.rows.items) |row| {
                try result.rows.append(allocator, try values_clone(allocator, row));
            }
        },
        .union_op => {
            for (left.rows.items) |row| {
                try result.rows.append(allocator, try values_clone(allocator, row));
            }
            for (right.rows.items) |row| {
                try result.rows.append(allocator, try values_clone(allocator, row));
            }
            try dedup_relation_rows(allocator, &result);
        },
        .intersect_op, .intersect_all, .except_op, .except_all => {
            var right_counts = std.StringHashMap(usize).init(allocator);
            defer right_counts.deinit();
            var keys: std.ArrayList([]u8) = .empty;
            defer {
                for (keys.items) |key| {
                    allocator.free(key);
                }
                keys.deinit(allocator);
            }
            for (right.rows.items) |row| {
                const key = try encode_values_key(allocator, row, collations);
                const entry = try right_counts.getOrPut(key);
                if (entry.found_existing) {
                    allocator.free(key);
                    entry.value_ptr.* += 1;
                } else {
                    entry.value_ptr.* = 1;
                    try keys.append(allocator, key);
                }
            }
            var left_seen = std.StringHashMap(void).init(allocator);
            defer left_seen.deinit();
            for (left.rows.items) |row| {
                const key = try encode_values_key(allocator, row, collations);
                defer allocator.free(key);
                const in_right = right_counts.get(key) orelse 0;
                var keep = false;
                if (op == .intersect_op) {
                    keep = in_right > 0 and !left_seen.contains(key);
                }
                if (op == .intersect_all) {
                    keep = in_right > 0;
                    if (keep) {
                        right_counts.put(key, in_right - 1) catch {};
                    }
                }
                if (op == .except_op) {
                    keep = in_right == 0 and !left_seen.contains(key);
                }
                if (op == .except_all) {
                    keep = in_right == 0;
                    if (!keep) {
                        right_counts.put(key, in_right - 1) catch {};
                    }
                }
                if (!left_seen.contains(key)) {
                    const owned_key = try allocator.dupe(u8, key);
                    try left_seen.put(owned_key, {});
                    try keys.append(allocator, owned_key);
                }
                if (keep) {
                    try result.rows.append(allocator, try values_clone(allocator, row));
                }
            }
        },
    }
    return result;
}

//
// Orders the rows of a relation by ORDER BY terms read against its output columns, for
// compound selects where no input relation stands behind the ordering.
//
pub fn order_relation_rows(
    env: *const EvalEnv,
    relation: *Relation,
    order_by: []const OrderTerm,
) Error!void {
    assert(@sizeOf(Relation) > 0);
    assert(env.database.page_size >= 512);
    if (order_by.len == 0) {
        return;
    }
    const allocator = env.database.allocator;
    var projected: std.ArrayList(ProjectedRow) = .empty;
    defer projected.deinit(allocator);
    errdefer {
        for (projected.items) |row| {
            values_deinit(allocator, row.values);
            values_deinit(allocator, row.keys);
        }
    }
    for (relation.rows.items) |row| {
        const keys = try allocator.alloc(Value, order_by.len);
        var filled: usize = 0;
        errdefer {
            for (keys[0..filled]) |key| {
                value_deinit(allocator, key);
            }
            allocator.free(keys);
        }
        const context = RowContext{
            .cols = relation.cols,
            .values = row,
            .outer = null,
        };
        for (order_by) |term| {
            keys[filled] = try eval_order_key_output(env, relation, row, &context, term.expr);
            filled += 1;
        }
        try projected.append(allocator, .{
            .values = row,
            .keys = keys,
        });
    }
    relation.rows.clearRetainingCapacity();
    const collations = try order_term_collations(allocator, relation.cols, null, order_by);
    defer allocator.free(collations);
    sort_projected_rows(projected.items, order_by, collations);
    for (projected.items) |row| {
        values_deinit(allocator, row.keys);
        try relation.rows.append(allocator, row.values);
    }
}

//
// Evaluates an ORDER BY term against an output row: an ordinal or output name takes the
// output value, and any other expression evaluates over the output columns.
//
pub fn eval_order_key_output(
    env: *const EvalEnv,
    relation: *const Relation,
    row: []const Value,
    context: *const RowContext,
    expr: *const Expr,
) Error!Value {
    assert(@sizeOf(Relation) > 0);
    assert(env.database.page_size >= 512);
    _ = relation;
    if (order_term_ordinal(expr)) |ordinal| {
        if (ordinal < 1 or ordinal > @as(i64, @intCast(row.len))) {
            return fail(
                env.database,
                1,
                "1st ORDER BY term out of range - should be between 1 and {d}",
                .{
                row.len,
            });
        }
        return value_clone(env.database.allocator, row[@intCast(ordinal - 1)]);
    }
    return eval_expr(env, context, expr);
}

//
// Returns the collation each ORDER BY term sorts under, from the term expression against the
// given columns. The caller frees the list alone; the names stay borrowed.
//
pub fn order_term_collations(
    allocator: std.mem.Allocator,
    cols: []const RelCol,
    outer: ?*const RowContext,
    order_by: []const OrderTerm,
) Error![][]const u8 {
    assert(order_by.len < 1000000);
    assert(cols.len < 1000000);
    const collations = try allocator.alloc([]const u8, order_by.len);
    for (order_by, 0..) |term, index| {
        collations[index] = expr_collation(cols, outer, term.expr);
    }
    return collations;
}

//
// Applies LIMIT and OFFSET to a relation in place, dropping the rows outside the window.
//
pub fn limit_relation_rows(
    env: *const EvalEnv,
    relation: *Relation,
    limit: ?*const Expr,
    offset: ?*const Expr,
    outer: ?*const RowContext,
) Error!void {
    assert(@sizeOf(Relation) > 0);
    assert(env.database.page_size >= 512);
    const allocator = env.database.allocator;
    var skip: usize = 0;
    if (try eval_limit_value(env, outer, offset)) |offset_value| {
        if (offset_value > 0) {
            skip = @intCast(offset_value);
        }
    }
    var take: ?usize = null;
    if (try eval_limit_value(env, outer, limit)) |limit_value| {
        if (limit_value >= 0) {
            take = @intCast(limit_value);
        }
    }
    var kept: std.ArrayList([]Value) = .empty;
    errdefer kept.deinit(allocator);
    for (relation.rows.items, 0..) |row, index| {
        var keep = index >= skip;
        if (take) |count| {
            keep = keep and index < skip + count;
        }
        if (keep) {
            try kept.append(allocator, row);
        } else {
            values_deinit(allocator, row);
        }
    }
    relation.rows.deinit(allocator);
    relation.rows = kept;
}

//
// Executes one select core with its ordering and limiting: values rows, or a from relation
// filtered, grouped when aggregates or GROUP BY stand there, projected, deduplicated for
// DISTINCT, sorted and windowed.
//
pub fn execute_single_core(
    env: *const EvalEnv,
    core: *const SelectCore,
    order_by: []const OrderTerm,
    limit: ?*const Expr,
    offset: ?*const Expr,
    outer: ?*const RowContext,
) Error!Relation {
    assert(@sizeOf(SelectCore) > 0);
    assert(env.database.page_size >= 512);
    const allocator = env.database.allocator;
    if (core.values_rows) |rows| {
        var described = try describe_select_core(env, core, outer);
        errdefer relation_deinit(allocator, &described);
        for (rows) |row_exprs| {
            const values = try allocator.alloc(Value, row_exprs.len);
            var filled: usize = 0;
            errdefer {
                for (values[0..filled]) |value| {
                    value_deinit(allocator, value);
                }
                allocator.free(values);
            }
            for (row_exprs) |expr| {
                values[filled] = try eval_expr(env, outer, expr);
                filled += 1;
            }
            try described.rows.append(allocator, values);
        }
        try order_relation_rows(env, &described, order_by);
        try limit_relation_rows(env, &described, limit, offset, outer);
        return described;
    }
    var input = try core_input_relation(env, core, outer, true);
    defer relation_deinit(allocator, &input);
    if (core.where_expr) |where_expr| {
        try validate_expr(env, input.cols, outer, where_expr, false);
        var kept: std.ArrayList([]Value) = .empty;
        errdefer kept.deinit(allocator);
        for (input.rows.items) |row| {
            const context = RowContext{
                .cols = input.cols,
                .values = row,
                .outer = outer,
            };
            const condition = try eval_expr(env, &context, where_expr);
            const truth = value_truth(condition);
            value_deinit(allocator, condition);
            if (truth != null and truth.?) {
                try kept.append(allocator, row);
            } else {
                values_deinit(allocator, row);
            }
        }
        input.rows.deinit(allocator);
        input.rows = kept;
    }
    const expanded = try expand_result_items(env, input.cols, core.items);
    defer allocator.free(expanded);
    for (expanded) |item| {
        if (item.expr) |expr| {
            try validate_expr(env, input.cols, outer, expr, true);
        }
    }
    for (core.group_by, 0..) |group_expr, position| {
        switch (try group_term(env, expanded, group_expr, position)) {
            .expr => |expr| try validate_expr(env, input.cols, outer, expr, false),
            .column => {},
        }
    }
    if (core.having) |having| {
        try validate_expr(env, input.cols, outer, having, true);
    }
    const output_cols = try expanded_output_cols(env, input.cols, outer, expanded);
    var result = Relation{
        .cols = output_cols,
        .rows = .empty,
    };
    errdefer relation_deinit(allocator, &result);
    var grouping = core.group_by.len > 0 or core.having != null;
    if (!grouping) {
        for (expanded) |item| {
            if (item.expr) |expr| {
                if (expr_contains_aggregate(env.database, expr)) {
                    grouping = true;
                }
            }
        }
        for (order_by) |term| {
            if (expr_contains_aggregate(env.database, term.expr)) {
                grouping = true;
            }
        }
        if (core.having) |having| {
            if (expr_contains_aggregate(env.database, having)) {
                grouping = true;
            }
        }
    }
    var projected: std.ArrayList(ProjectedRow) = .empty;
    defer projected.deinit(allocator);
    errdefer {
        for (projected.items) |row| {
            values_deinit(allocator, row.values);
            values_deinit(allocator, row.keys);
        }
    }
    if (grouping) {
        try project_grouped_rows(
            env,
            core,
            &input,
            expanded,
            order_by,
            &result,
            outer,
            &projected,
        );
    } else {
        for (input.rows.items) |row| {
            const context = RowContext{
                .cols = input.cols,
                .values = row,
                .outer = outer,
            };
            const values = try project_row_values(env, expanded, &context, row);
            errdefer values_deinit(allocator, values);
            const keys = try eval_order_keys(
                env,
                &input,
                &result,
                values,
                order_by,
                &context,
                null,
                outer,
            );
            errdefer values_deinit(allocator, keys);
            try projected.append(allocator, .{
                .values = values,
                .keys = keys,
            });
        }
    }
    if (core.distinct) {
        const collations = try relation_collations(allocator, &result);
        defer allocator.free(collations);
        try dedup_projected_rows(allocator, &projected, collations);
    }
    const collations = try order_term_collations(allocator, input.cols, outer, order_by);
    defer allocator.free(collations);
    sort_projected_rows(projected.items, order_by, collations);
    try result.rows.ensureTotalCapacity(allocator, projected.items.len);
    for (projected.items) |row| {
        values_deinit(allocator, row.keys);
        result.rows.appendAssumeCapacity(row.values);
    }
    projected.clearRetainingCapacity();
    try limit_relation_rows(env, &result, limit, offset, outer);
    return result;
}

//
// Projects one input row through expanded items into owned output values.
//
pub fn project_row_values(
    env: *const EvalEnv,
    expanded: []const ExpandedItem,
    context: *const RowContext,
    row: []const Value,
) Error![]Value {
    assert(expanded.len > 0);
    assert(env.database.page_size >= 512);
    const allocator = env.database.allocator;
    const values = try allocator.alloc(Value, expanded.len);
    var filled: usize = 0;
    errdefer {
        for (values[0..filled]) |value| {
            value_deinit(allocator, value);
        }
        allocator.free(values);
    }
    for (expanded) |item| {
        if (item.column_index) |index| {
            values[filled] = try value_clone(allocator, row[index]);
        } else {
            values[filled] = try eval_expr(env, context, item.expr.?);
        }
        filled += 1;
    }
    return values;
}

//
// Evaluates ORDER BY keys for one projected row: an ordinal or an output column name takes
// the output value, and any other term evaluates against the input row or group. A group
// stands in through its rows when grouping, with the row context of its first row.
//
pub fn eval_order_keys(
    env: *const EvalEnv,
    input: *const Relation,
    output: *const Relation,
    output_values: []const Value,
    order_by: []const OrderTerm,
    context: *const RowContext,
    group_rows: ?[]const []Value,
    outer: ?*const RowContext,
) Error![]Value {
    assert(@sizeOf(Relation) > 0);
    assert(env.database.page_size >= 512);
    const allocator = env.database.allocator;
    const keys = try allocator.alloc(Value, order_by.len);
    var filled: usize = 0;
    errdefer {
        for (keys[0..filled]) |key| {
            value_deinit(allocator, key);
        }
        allocator.free(keys);
    }
    for (order_by, 0..) |term, index| {
        if (order_term_ordinal(term.expr)) |ordinal| {
            if (ordinal < 1 or ordinal > @as(i64, @intCast(output_values.len))) {
                return fail(
                    env.database,
                    1,
                    "{s} ORDER BY term out of range - should be between 1 and {d}",
                    .{ ordinal_word(index + 1), output_values.len },
                );
            }
            keys[filled] = try value_clone(allocator, output_values[@intCast(ordinal - 1)]);
            filled += 1;
            continue;
        }
        if (term.expr.* == .column and term.expr.column.table == null) {
            var output_index: ?usize = null;
            for (output.cols, 0..) |column, column_index| {
                if (std.ascii.eqlIgnoreCase(column.name, term.expr.column.name)) {
                    output_index = column_index;
                    break;
                }
            }
            if (output_index) |column_index| {
                keys[filled] = try value_clone(allocator, output_values[column_index]);
                filled += 1;
                continue;
            }
        }
        try validate_expr(env, input.cols, outer, term.expr, group_rows != null);
        if (group_rows) |rows| {
            keys[filled] = try eval_group_expr(env, input.cols, rows, outer, term.expr);
        } else {
            keys[filled] = try eval_expr(env, context, term.expr);
        }
        filled += 1;
    }
    return keys;
}

//
// What one GROUP BY term groups by: an expression, or for a whole-number term, which SQLite
// reads as a result column's position, that result column, as an expression or as the input
// column a star gave it.
//
pub const GroupTerm = union(enum) {
    expr: *const Expr,
    column: usize,
};

//
// Returns what a GROUP BY term groups by over the expanded result columns, failing with
// SQLite's message for a position past them.
//
pub fn group_term(
    env: *const EvalEnv,
    expanded: []const ExpandedItem,
    group_expr: *const Expr,
    position: usize,
) Error!GroupTerm {
    assert(position < 1000);
    const ordinal = order_term_ordinal(group_expr) orelse return .{ .expr = group_expr };
    if (ordinal < 1 or ordinal > expanded.len) {
        return fail(
            env.database,
            1,
            "{s} GROUP BY term out of range - should be between 1 and {d}",
            .{ ordinal_word(position + 1), expanded.len },
        );
    }
    const item = expanded[@intCast(ordinal - 1)];
    if (item.expr) |expr| {
        return .{ .expr = expr };
    }
    return .{ .column = item.column_index.? };
}

//
// One group of input rows sharing group-by key values, with the row indexes it holds.
//
pub const RowGroup = struct {
    keys: []Value,
    row_indexes: std.ArrayList(usize),
};

//
// Groups input rows and projects one output row per group that passes HAVING, appending to
// the projected list with order keys evaluated per group.
//
pub fn project_grouped_rows(
    env: *const EvalEnv,
    core: *const SelectCore,
    input: *Relation,
    expanded: []const ExpandedItem,
    order_by: []const OrderTerm,
    output: *Relation,
    outer: ?*const RowContext,
    projected: *std.ArrayList(ProjectedRow),
) Error!void {
    assert(@sizeOf(SelectCore) > 0);
    assert(env.database.page_size >= 512);
    const allocator = env.database.allocator;
    var groups: std.ArrayList(RowGroup) = .empty;
    defer {
        for (groups.items) |*group| {
            values_deinit(allocator, group.keys);
            group.row_indexes.deinit(allocator);
        }
        groups.deinit(allocator);
    }
    if (core.group_by.len == 0) {
        var group = RowGroup{
            .keys = try allocator.alloc(Value, 0),
            .row_indexes = .empty,
        };
        errdefer group.row_indexes.deinit(allocator);
        for (input.rows.items, 0..) |_, index| {
            try group.row_indexes.append(allocator, index);
        }
        try groups.append(allocator, group);
    } else {
        var group_collations: std.ArrayList([]const u8) = .empty;
        defer group_collations.deinit(allocator);
        const terms = try allocator.alloc(GroupTerm, core.group_by.len);
        defer allocator.free(terms);
        for (core.group_by, 0..) |group_expr, position| {
            terms[position] = try group_term(env, expanded, group_expr, position);
            const collation = switch (terms[position]) {
                .expr => |expr| expr_collation(input.cols, outer, expr),
                .column => |column| input.cols[column].collation,
            };
            try group_collations.append(allocator, collation);
        }
        var seen = std.StringHashMap(usize).init(allocator);
        defer seen.deinit();
        var keys: std.ArrayList([]u8) = .empty;
        defer {
            for (keys.items) |key| {
                allocator.free(key);
            }
            keys.deinit(allocator);
        }
        for (input.rows.items, 0..) |row, row_index| {
            const context = RowContext{
                .cols = input.cols,
                .values = row,
                .outer = outer,
            };
            const key_values = try allocator.alloc(Value, core.group_by.len);
            var filled: usize = 0;
            errdefer {
                for (key_values[0..filled]) |value| {
                    value_deinit(allocator, value);
                }
                allocator.free(key_values);
            }
            for (terms) |term| {
                const value = switch (term) {
                    .expr => |expr| try eval_expr(env, &context, expr),
                    .column => |column| try value_clone(allocator, row[column]),
                };
                key_values[filled] = value;
                filled += 1;
            }
            const key = try encode_values_key(allocator, key_values, group_collations.items);
            if (seen.get(key)) |group_index| {
                allocator.free(key);
                values_deinit(allocator, key_values);
                try groups.items[group_index].row_indexes.append(allocator, row_index);
            } else {
                try seen.put(key, groups.items.len);
                try keys.append(allocator, key);
                var group = RowGroup{
                    .keys = key_values,
                    .row_indexes = .empty,
                };
                errdefer group.row_indexes.deinit(allocator);
                try group.row_indexes.append(allocator, row_index);
                try groups.append(allocator, group);
            }
        }
    }
    for (groups.items) |*group| {
        const group_rows = try allocator.alloc([]Value, group.row_indexes.items.len);
        defer allocator.free(group_rows);
        for (group.row_indexes.items, 0..) |row_index, index| {
            group_rows[index] = input.rows.items[row_index];
        }
        if (core.having) |having| {
            const condition = try eval_group_expr(env, input.cols, group_rows, outer, having);
            const truth = value_truth(condition);
            value_deinit(allocator, condition);
            if (truth == null or !truth.?) {
                continue;
            }
        }
        const values = try allocator.alloc(Value, expanded.len);
        var filled: usize = 0;
        errdefer {
            for (values[0..filled]) |value| {
                value_deinit(allocator, value);
            }
            allocator.free(values);
        }
        for (expanded) |item| {
            if (item.column_index) |index| {
                if (group_rows.len > 0) {
                    values[filled] = try value_clone(allocator, group_rows[0][index]);
                } else {
                    values[filled] = .null;
                }
            } else {
                values[filled] = try eval_group_expr(
                    env,
                    input.cols,
                    group_rows,
                    outer,
                    item.expr.?,
                );
            }
            filled += 1;
        }
        errdefer values_deinit(allocator, values);
        var first_context = RowContext{
            .cols = input.cols,
            .values = &.{},
            .outer = outer,
        };
        if (group_rows.len > 0) {
            first_context.values = group_rows[0];
        }
        const keys = try eval_order_keys(
            env,
            input,
            output,
            values,
            order_by,
            &first_context,
            group_rows,
            outer,
        );
        try projected.append(allocator, .{
            .values = values,
            .keys = keys,
        });
    }
}

//
// Evaluates an expression over a group of rows: aggregate calls compute over the group and
// every other part reads the first row, which substitution of aggregate results as literals
// gives directly.
//
pub fn eval_group_expr(
    env: *const EvalEnv,
    cols: []const RelCol,
    group_rows: []const []Value,
    outer: ?*const RowContext,
    expr: *const Expr,
) Error!Value {
    assert(@sizeOf(Expr) > 0);
    assert(env.database.page_size >= 512);
    const allocator = env.database.allocator;
    if (!expr_contains_aggregate(env.database, expr)) {
        var context = RowContext{
            .cols = cols,
            .values = &.{},
            .outer = outer,
        };
        if (group_rows.len > 0) {
            context.values = group_rows[0];
        }
        if (group_rows.len == 0 and expr.* == .column) {
            return .null;
        }
        return eval_expr(env, &context, expr);
    }
    const substituted = try expr_clone(allocator, expr);
    defer expr_deinit(allocator, substituted);
    try substitute_aggregates(env, cols, group_rows, outer, expr, substituted);
    var context = RowContext{
        .cols = cols,
        .values = &.{},
        .outer = outer,
    };
    if (group_rows.len > 0) {
        context.values = group_rows[0];
    }
    return eval_expr(env, &context, substituted);
}

//
// Walks an original expression and its clone together, replacing each aggregate call in the
// clone with the literal value it computes over the group. Subquery interiors belong to the
// subquery and stay as they are.
//
pub fn substitute_aggregates(
    env: *const EvalEnv,
    cols: []const RelCol,
    group_rows: []const []Value,
    outer: ?*const RowContext,
    original: *const Expr,
    cloned: *Expr,
) Error!void {
    assert(@sizeOf(Expr) > 0);
    assert(env.database.page_size >= 512);
    const allocator = env.database.allocator;
    if (original.* == .function and is_aggregate_call(env.database, &original.function)) {
        const value = try eval_aggregate(env, cols, group_rows, outer, &original.function);
        const holder = try expr_new(allocator, cloned.*);
        cloned.* = .{ .literal = value };
        expr_deinit(allocator, holder);
        return;
    }
    switch (original.*) {
        .unary => |node| {
            try substitute_aggregates(
                env,
                cols,
                group_rows,
                outer,
                node.operand,
                cloned.unary.operand,
            );
        },
        .binary => |node| {
            try substitute_aggregates(env, cols, group_rows, outer, node.left, cloned.binary.left);
            try substitute_aggregates(
                env,
                cols,
                group_rows,
                outer,
                node.right,
                cloned.binary.right,
            );
        },
        .function => |*call| {
            for (call.args, 0..) |arg, index| {
                try substitute_aggregates(
                    env,
                    cols,
                    group_rows,
                    outer,
                    arg,
                    cloned.function.args[index],
                );
            }
            if (call.filter) |filter| {
                try substitute_aggregates(
                    env,
                    cols,
                    group_rows,
                    outer,
                    filter,
                    cloned.function.filter.?,
                );
            }
        },
        .case_expr => |case_node| {
            if (case_node.base) |base| {
                try substitute_aggregates(
                    env,
                    cols,
                    group_rows,
                    outer,
                    base,
                    cloned.case_expr.base.?,
                );
            }
            for (case_node.arms, 0..) |arm, index| {
                try substitute_aggregates(
                    env,
                    cols,
                    group_rows,
                    outer,
                    arm.when_expr,
                    cloned.case_expr.arms[index].when_expr,
                );
                try substitute_aggregates(
                    env,
                    cols,
                    group_rows,
                    outer,
                    arm.then_expr,
                    cloned.case_expr.arms[index].then_expr,
                );
            }
            if (case_node.else_expr) |else_expr| {
                try substitute_aggregates(
                    env,
                    cols,
                    group_rows,
                    outer,
                    else_expr,
                    cloned.case_expr.else_expr.?,
                );
            }
        },
        .cast => |node| {
            try substitute_aggregates(
                env,
                cols,
                group_rows,
                outer,
                node.operand,
                cloned.cast.operand,
            );
        },
        .collate => |node| {
            try substitute_aggregates(
                env,
                cols,
                group_rows,
                outer,
                node.operand,
                cloned.collate.operand,
            );
        },
        .between => |node| {
            try substitute_aggregates(
                env,
                cols,
                group_rows,
                outer,
                node.value,
                cloned.between.value,
            );
            try substitute_aggregates(env, cols, group_rows, outer, node.low, cloned.between.low);
            try substitute_aggregates(env, cols, group_rows, outer, node.high, cloned.between.high);
        },
        .like => |node| {
            try substitute_aggregates(env, cols, group_rows, outer, node.value, cloned.like.value);
            try substitute_aggregates(
                env,
                cols,
                group_rows,
                outer,
                node.pattern,
                cloned.like.pattern,
            );
            if (node.escape) |escape| {
                try substitute_aggregates(
                    env,
                    cols,
                    group_rows,
                    outer,
                    escape,
                    cloned.like.escape.?,
                );
            }
        },
        .in_list => |node| {
            try substitute_aggregates(
                env,
                cols,
                group_rows,
                outer,
                node.value,
                cloned.in_list.value,
            );
            for (node.items, 0..) |item, index| {
                try substitute_aggregates(
                    env,
                    cols,
                    group_rows,
                    outer,
                    item,
                    cloned.in_list.items[index],
                );
            }
        },
        .in_select => |node| {
            try substitute_aggregates(
                env,
                cols,
                group_rows,
                outer,
                node.value,
                cloned.in_select.value,
            );
        },
        else => {},
    }
}

//
// Evaluates one aggregate call over a group of rows and returns an owned value. FILTER
// narrows the rows first, ORDER BY sorts them and DISTINCT drops repeated argument tuples
// before the aggregate itself runs, built-in or registered.
//
pub fn eval_aggregate(
    env: *const EvalEnv,
    cols: []const RelCol,
    group_rows: []const []Value,
    outer: ?*const RowContext,
    call: *const FunctionCall,
) Error!Value {
    assert(call.name.len > 0);
    assert(env.database.page_size >= 512);
    const allocator = env.database.allocator;
    var arg_rows: std.ArrayList([]Value) = .empty;
    defer {
        for (arg_rows.items) |row| {
            values_deinit(allocator, row);
        }
        arg_rows.deinit(allocator);
    }
    var ordered: std.ArrayList(ProjectedRow) = .empty;
    defer {
        for (ordered.items) |row| {
            values_deinit(allocator, row.keys);
        }
        ordered.deinit(allocator);
    }
    for (group_rows) |row| {
        const context = RowContext{
            .cols = cols,
            .values = row,
            .outer = outer,
        };
        if (call.filter) |filter| {
            const condition = try eval_expr(env, &context, filter);
            const truth = value_truth(condition);
            value_deinit(allocator, condition);
            if (truth == null or !truth.?) {
                continue;
            }
        }
        const values = try allocator.alloc(Value, call.args.len);
        var filled: usize = 0;
        errdefer {
            for (values[0..filled]) |value| {
                value_deinit(allocator, value);
            }
            allocator.free(values);
        }
        for (call.args) |arg| {
            values[filled] = try eval_expr(env, &context, arg);
            filled += 1;
        }
        try arg_rows.append(allocator, values);
        if (call.order_by.len > 0) {
            const keys = try allocator.alloc(Value, call.order_by.len);
            var keys_filled: usize = 0;
            errdefer {
                for (keys[0..keys_filled]) |value| {
                    value_deinit(allocator, value);
                }
                allocator.free(keys);
            }
            for (call.order_by) |term| {
                keys[keys_filled] = try eval_expr(env, &context, term.expr);
                keys_filled += 1;
            }
            try ordered.append(allocator, .{
                .values = values,
                .keys = keys,
            });
        }
    }
    if (call.order_by.len > 0) {
        const collations = try order_term_collations(allocator, cols, outer, call.order_by);
        defer allocator.free(collations);
        sort_projected_rows(ordered.items, call.order_by, collations);
        for (ordered.items, 0..) |row, index| {
            arg_rows.items[index] = row.values;
        }
    }
    if (call.distinct) {
        var seen = std.StringHashMap(void).init(allocator);
        defer seen.deinit();
        var keys: std.ArrayList([]u8) = .empty;
        defer {
            for (keys.items) |key| {
                allocator.free(key);
            }
            keys.deinit(allocator);
        }
        var kept: std.ArrayList([]Value) = .empty;
        errdefer kept.deinit(allocator);
        for (arg_rows.items) |row| {
            const key = try encode_values_key(allocator, row, &.{});
            if (seen.contains(key)) {
                allocator.free(key);
                values_deinit(allocator, row);
                continue;
            }
            try seen.put(key, {});
            try keys.append(allocator, key);
            try kept.append(allocator, row);
        }
        arg_rows.deinit(allocator);
        arg_rows = kept;
    }
    if (find_user_aggregate(env.database, call.name, call.args.len)) |index| {
        if (find_user_function(env.database, call.name, call.args.len) == null or
            builtin_aggregate_range(call.name) == null)
        {
            const aggregate = env.database.aggregates.items[index];
            var accumulator = aggregate.start(aggregate.context) catch |err| {
                return user_function_error(env.database, err);
            };
            for (arg_rows.items) |row| {
                accumulator = aggregate.step(aggregate.context, accumulator, row) catch |err| {
                    return user_function_error(env.database, err);
                };
            }
            const result = aggregate.result(aggregate.context, accumulator) catch |err| {
                return user_function_error(env.database, err);
            };
            if (result == .real and std.math.isNan(result.real)) {
                return .null;
            }
            return result;
        }
    }
    return eval_builtin_aggregate(env, cols, outer, call, arg_rows.items);
}

//
// Turns an error a registered function raised into the database error the caller returns:
// allocation failure passes through, and the rest records the generic user function message
// unless the callback already recorded one.
//
pub fn user_function_error(database: *Database, err: anyerror) Error {
    assert(database.page_size >= 512);
    assert(@sizeOf(anyerror) > 0);
    if (err == error.OutOfMemory) {
        return error.OutOfMemory;
    }
    if (database.last_error == null) {
        return fail(database, 1, "user-defined function raised exception", .{});
    }
    return error.SqliteError;
}

//
// Evaluates median, percentile, percentile_cont or percentile_disc over the argument rows as
// SQLite's percentile functions do: the fraction must be a number in range and the same on
// every row, null inputs drop out, other inputs must be finite numbers, and the result is
// a real, interpolated between neighbours except for percentile_disc, or null for no input.
//
pub fn eval_percentile_aggregate(
    env: *const EvalEnv,
    name: []const u8,
    arg_rows: []const []Value,
) Error!Value {
    assert(name.len > 0);
    assert(env.database.page_size >= 512);
    const allocator = env.database.allocator;
    const median = std.ascii.eqlIgnoreCase(name, "median");
    const discrete = std.ascii.eqlIgnoreCase(name, "percentile_disc");
    var most: f64 = 1;
    if (std.ascii.eqlIgnoreCase(name, "percentile")) {
        most = 100;
    }
    var fraction: ?f64 = null;
    var inputs: std.ArrayList(f64) = .empty;
    defer inputs.deinit(allocator);
    for (arg_rows) |row| {
        var row_fraction: f64 = 0.5;
        if (!median) {
            const operand = math_operand(row[1]);
            var in_range = false;
            if (operand) |number| {
                row_fraction = number.real / most;
                in_range = row_fraction >= 0 and row_fraction <= 1;
            }
            if (!in_range) {
                return fail(
                    env.database,
                    1,
                    "the fraction argument to {s}() is not between 0.0 and {d:.1}",
                    .{ name, most },
                );
            }
        }
        if (fraction) |first| {
            if (first - row_fraction > 0.001 or row_fraction - first > 0.001) {
                return fail(
                    env.database,
                    1,
                    "the fraction argument to {s}() is not the same for all input rows",
                    .{name},
                );
            }
        } else {
            fraction = row_fraction;
        }
        const input = switch (row[0]) {
            .null => continue,
            .integer => |integer| @as(f64, @floatFromInt(integer)),
            .real => |real| real,
            else => return fail(env.database, 1, "input to {s}() is not numeric", .{name}),
        };
        if (std.math.isInf(input)) {
            return fail(env.database, 1, "Inf input to {s}()", .{name});
        }
        try inputs.append(allocator, input);
    }
    if (inputs.items.len == 0) {
        return .null;
    }
    std.sort.block(f64, inputs.items, {}, std.sort.asc(f64));
    const position = fraction.? * @as(f64, @floatFromInt(inputs.items.len - 1));
    const lower: usize = @intFromFloat(position);
    if (discrete) {
        return .{ .real = inputs.items[lower] };
    }
    var upper = lower + 1;
    if (position == @as(f64, @floatFromInt(lower)) or lower == inputs.items.len - 1) {
        upper = lower;
    }
    const low = inputs.items[lower];
    const high = inputs.items[upper];
    return .{ .real = low + (high - low) * (position - @as(f64, @floatFromInt(lower))) };
}

//
// Evaluates a built-in aggregate over evaluated argument rows and returns an owned value.
//
pub fn eval_builtin_aggregate(
    env: *const EvalEnv,
    cols: []const RelCol,
    outer: ?*const RowContext,
    call: *const FunctionCall,
    arg_rows: []const []Value,
) Error!Value {
    assert(call.name.len > 0);
    assert(env.database.page_size >= 512);
    const allocator = env.database.allocator;
    if (std.ascii.eqlIgnoreCase(call.name, "median") or
        std.ascii.eqlIgnoreCase(call.name, "percentile") or
        std.ascii.eqlIgnoreCase(call.name, "percentile_cont") or
        std.ascii.eqlIgnoreCase(call.name, "percentile_disc"))
    {
        return eval_percentile_aggregate(env, call.name, arg_rows);
    }
    if (std.ascii.eqlIgnoreCase(call.name, "count")) {
        if (call.star or call.args.len == 0) {
            return .{ .integer = @intCast(arg_rows.len) };
        }
        var count: i64 = 0;
        for (arg_rows) |row| {
            if (row[0] != .null) {
                count += 1;
            }
        }
        return .{ .integer = count };
    }
    if (std.ascii.eqlIgnoreCase(call.name, "sum") or
        std.ascii.eqlIgnoreCase(call.name, "total") or
        std.ascii.eqlIgnoreCase(call.name, "avg"))
    {
        var integer_total: i128 = 0;
        var real_total: f64 = 0;
        var saw_real = false;
        var count: i64 = 0;
        for (arg_rows) |row| {
            if (row[0] == .null) {
                continue;
            }
            count += 1;
            const operand = numeric_operand(row[0]);
            if (operand.integer) |integer| {
                integer_total += integer;
                real_total += @floatFromInt(integer);
            } else {
                saw_real = true;
                real_total += operand.real;
            }
        }
        if (std.ascii.eqlIgnoreCase(call.name, "avg")) {
            if (count == 0) {
                return .null;
            }
            return .{ .real = real_total / @as(f64, @floatFromInt(count)) };
        }
        if (std.ascii.eqlIgnoreCase(call.name, "total")) {
            return .{ .real = real_total };
        }
        if (count == 0) {
            return .null;
        }
        if (saw_real) {
            return real_value(real_total);
        }
        if (integer_total > std.math.maxInt(i64) or integer_total < std.math.minInt(i64)) {
            return fail(env.database, 1, "integer overflow", .{});
        }
        return .{ .integer = @intCast(integer_total) };
    }
    if (std.ascii.eqlIgnoreCase(call.name, "min") or
        std.ascii.eqlIgnoreCase(call.name, "max"))
    {
        const collation = expr_collation(cols, outer, call.args[0]);
        var best: ?Value = null;
        for (arg_rows) |row| {
            if (row[0] == .null) {
                continue;
            }
            if (best == null) {
                best = row[0];
                continue;
            }
            const order = compare_values(row[0], best.?, collation);
            if (std.ascii.eqlIgnoreCase(call.name, "min") and order < 0) {
                best = row[0];
            }
            if (std.ascii.eqlIgnoreCase(call.name, "max") and order > 0) {
                best = row[0];
            }
        }
        if (best) |value| {
            return value_clone(allocator, value);
        }
        return .null;
    }
    if (std.ascii.eqlIgnoreCase(call.name, "group_concat") or
        std.ascii.eqlIgnoreCase(call.name, "string_agg"))
    {
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(allocator);
        var wrote = false;
        for (arg_rows) |row| {
            if (row[0] == .null) {
                continue;
            }
            var separator: []const u8 = ",";
            var owned_separator: ?[]u8 = null;
            defer if (owned_separator) |text| allocator.free(text);
            if (row.len > 1) {
                if (row[1] == .null) {
                    out.deinit(allocator);
                    return .null;
                }
                owned_separator = try value_to_text(allocator, row[1]);
                separator = owned_separator.?;
            }
            if (wrote) {
                try out.appendSlice(allocator, separator);
            }
            const text = (try value_to_text(allocator, row[0])).?;
            defer allocator.free(text);
            try out.appendSlice(allocator, text);
            wrote = true;
        }
        if (!wrote) {
            out.deinit(allocator);
            return .null;
        }
        return .{ .text = try out.toOwnedSlice(allocator) };
    }
    return fail(env.database, 1, "no such function: {s}", .{call.name});
}

//
// Builds a relation with the given column names and no rows yet, which pragma results fill.
// The caller frees it with relation_deinit.
//
pub fn relation_with_columns(
    allocator: std.mem.Allocator,
    qualifier: []const u8,
    names: []const []const u8,
) Error!Relation {
    assert(names.len < 1000000);
    assert(@sizeOf(Relation) > 0);
    const cols = try allocator.alloc(RelCol, names.len);
    var filled: usize = 0;
    errdefer {
        rel_cols_partial_deinit(allocator, cols, filled);
    }
    for (names) |name| {
        cols[filled] = .{
            .qualifier = try allocator.dupe(u8, qualifier),
            .name = try allocator.dupe(u8, name),
            .table_name = null,
            .column_name = null,
            .database_name = null,
            .type_name = null,
            .affinity = .blob,
            .collation = try allocator.dupe(u8, "BINARY"),
            .hidden = false,
        };
        filled += 1;
    }
    return .{
        .cols = cols,
        .rows = .empty,
    };
}

//
// Appends a row of owned values to a relation, taking ownership of the list.
//
pub fn relation_append_row(
    allocator: std.mem.Allocator,
    relation: *Relation,
    values: []Value,
) Error!void {
    assert(@sizeOf(Relation) > 0);
    assert(values.len == relation.cols.len);
    try relation.rows.append(allocator, values);
}

//
// Builds a one-column, one-row pragma result holding a value, which most pragma reads give.
// The caller frees the relation.
//
pub fn pragma_single_value(
    allocator: std.mem.Allocator,
    qualifier: []const u8,
    name: []const u8,
    value: Value,
) Error!Relation {
    assert(name.len > 0);
    assert(@sizeOf(Relation) > 0);
    var relation = try relation_with_columns(allocator, qualifier, &.{name});
    errdefer relation_deinit(allocator, &relation);
    const values = try allocator.alloc(Value, 1);
    values[0] = value;
    try relation.rows.append(allocator, values);
    return relation;
}

//
// Returns a remembered pragma value by name, or null when none was stored.
//
pub fn stored_pragma_value(database: *Database, name: []const u8) ?Value {
    assert(name.len > 0);
    assert(database.page_size >= 512);
    for (database.pragma_store.items) |stored| {
        if (std.ascii.eqlIgnoreCase(stored.name, name)) {
            return stored.value;
        }
    }
    return null;
}

//
// Remembers a pragma value under its name, taking ownership and replacing any earlier one.
//
pub fn store_pragma_value(database: *Database, name: []const u8, value: Value) Error!void {
    assert(name.len > 0);
    assert(database.page_size >= 512);
    for (database.pragma_store.items) |*stored| {
        if (std.ascii.eqlIgnoreCase(stored.name, name)) {
            value_deinit(database.allocator, stored.value);
            stored.value = value;
            return;
        }
    }
    const owned_name = try database.allocator.dupe(u8, name);
    errdefer database.allocator.free(owned_name);
    try database.pragma_store.append(database.allocator, .{
        .name = owned_name,
        .value = value,
    });
}

//
// Returns whether a pragma name is one of the settings that reads and writes a single value
// through the remembered store, with the default it reads before any write beside it in the
// second field through the out parameter.
//
pub fn stored_pragma_default(name: []const u8, default_out: *Value) bool {
    assert(name.len > 0);
    assert(name.len < 100);
    const entries = [_]struct {
        name: []const u8,
        value: Value,
    }{
        .{ .name = "synchronous", .value = .{ .integer = 2 } },
        .{ .name = "temp_store", .value = .{ .integer = 0 } },
        .{ .name = "cache_size", .value = .{ .integer = -2000 } },
        .{ .name = "mmap_size", .value = .{ .integer = 0 } },
        .{ .name = "busy_timeout", .value = .{ .integer = 0 } },
        .{ .name = "wal_autocheckpoint", .value = .{ .integer = 1000 } },
        .{ .name = "journal_size_limit", .value = .{ .integer = -1 } },
        .{ .name = "max_page_count", .value = .{ .integer = 4294967294 } },
        .{ .name = "analysis_limit", .value = .{ .integer = 0 } },
        .{ .name = "auto_vacuum", .value = .{ .integer = 0 } },
        .{ .name = "secure_delete", .value = .{ .integer = 0 } },
        .{ .name = "recursive_triggers", .value = .{ .integer = 0 } },
        .{ .name = "defer_foreign_keys", .value = .{ .integer = 0 } },
        .{ .name = "ignore_check_constraints", .value = .{ .integer = 0 } },
        .{ .name = "query_only", .value = .{ .integer = 0 } },
        .{ .name = "read_uncommitted", .value = .{ .integer = 0 } },
        .{ .name = "reverse_unordered_selects", .value = .{ .integer = 0 } },
        .{ .name = "automatic_index", .value = .{ .integer = 1 } },
        .{ .name = "trusted_schema", .value = .{ .integer = 1 } },
        .{ .name = "cell_size_check", .value = .{ .integer = 0 } },
        .{ .name = "checkpoint_fullfsync", .value = .{ .integer = 0 } },
        .{ .name = "fullfsync", .value = .{ .integer = 0 } },
        .{ .name = "data_version", .value = .{ .integer = 1 } },
        .{ .name = "freelist_count", .value = .{ .integer = 0 } },
        .{ .name = "locking_mode", .value = .{ .text = @constCast("normal") } },
        .{ .name = "temp_store_directory", .value = .{ .text = @constCast("") } },
    };
    for (entries) |entry| {
        if (std.ascii.eqlIgnoreCase(name, entry.name)) {
            default_out.* = entry.value;
            return true;
        }
    }
    return false;
}

//
// Builds the relation a table-valued pragma call in a from clause gives, evaluating its
// argument first. A name without the pragma prefix is no table-valued function here.
//
pub fn build_pragma_relation(
    env: *const EvalEnv,
    name: []const u8,
    args: []const *Expr,
    qualifier: []const u8,
    include_rows: bool,
) Error!Relation {
    assert(name.len > 0);
    assert(env.database.page_size >= 512);
    if (!starts_with_ignore_case(name, "pragma_")) {
        return fail(env.database, 1, "no such table: {s}", .{name});
    }
    const pragma_name = name["pragma_".len..];
    var argument: ?Value = null;
    defer if (argument) |value| value_deinit(env.database.allocator, value);
    if (args.len > 0) {
        argument = try eval_expr(env, null, args[0]);
    }
    var relation = try pragma_rows(env, pragma_name, argument, false, qualifier);
    errdefer relation_deinit(env.database.allocator, &relation);
    if (!include_rows) {
        for (relation.rows.items) |row| {
            values_deinit(env.database.allocator, row);
        }
        relation.rows.clearRetainingCapacity();
    }
    return relation;
}

//
// Runs a pragma and returns its result relation. An assignment value writes the setting;
// a parenthesised argument reads the named object for the inspection pragmas and writes the
// setting for the value pragmas, as SQLite treats the two forms alike there. An unknown
// pragma gives no columns and no rows.
//
pub fn pragma_rows(
    env: *const EvalEnv,
    name: []const u8,
    argument: ?Value,
    assignment: bool,
    qualifier: []const u8,
) Error!Relation {
    assert(name.len > 0);
    assert(env.database.page_size >= 512);
    const database = env.database;
    const allocator = database.allocator;
    const lower_name = name;
    if (std.ascii.eqlIgnoreCase(lower_name, "table_info") or
        std.ascii.eqlIgnoreCase(lower_name, "table_xinfo"))
    {
        const extended = std.ascii.eqlIgnoreCase(lower_name, "table_xinfo");
        return pragma_table_info(env, argument, qualifier, extended);
    }
    if (std.ascii.eqlIgnoreCase(lower_name, "index_list")) {
        return pragma_index_list(env, argument, qualifier);
    }
    if (std.ascii.eqlIgnoreCase(lower_name, "index_info") or
        std.ascii.eqlIgnoreCase(lower_name, "index_xinfo"))
    {
        return pragma_index_info(
            env,
            argument,
            qualifier,
            std.ascii.eqlIgnoreCase(lower_name, "index_xinfo"),
        );
    }
    if (std.ascii.eqlIgnoreCase(lower_name, "foreign_key_list")) {
        return pragma_foreign_key_list(env, argument, qualifier);
    }
    if (std.ascii.eqlIgnoreCase(lower_name, "foreign_key_check")) {
        return pragma_foreign_key_check(env, argument, qualifier);
    }
    if (std.ascii.eqlIgnoreCase(lower_name, "integrity_check") or
        std.ascii.eqlIgnoreCase(lower_name, "quick_check"))
    {
        return pragma_integrity_check(env, name, qualifier);
    }
    if (std.ascii.eqlIgnoreCase(lower_name, "database_list")) {
        var relation = try relation_with_columns(allocator, qualifier, &.{ "seq", "name", "file" });
        errdefer relation_deinit(allocator, &relation);
        const main_row = try allocator.alloc(Value, 3);
        main_row[0] = .{ .integer = 0 };
        main_row[1] = .{ .text = try allocator.dupe(u8, "main") };
        main_row[2] = .{ .text = try allocator.dupe(u8, "") };
        try relation.rows.append(allocator, main_row);
        const temp_row = try allocator.alloc(Value, 3);
        temp_row[0] = .{ .integer = 1 };
        temp_row[1] = .{ .text = try allocator.dupe(u8, "temp") };
        temp_row[2] = .{ .text = try allocator.dupe(u8, "") };
        try relation.rows.append(allocator, temp_row);
        return relation;
    }
    if (std.ascii.eqlIgnoreCase(lower_name, "table_list")) {
        return pragma_table_list(env, argument, qualifier);
    }
    if (std.ascii.eqlIgnoreCase(lower_name, "collation_list")) {
        var relation = try relation_with_columns(allocator, qualifier, &.{ "seq", "name" });
        errdefer relation_deinit(allocator, &relation);
        const names = [_][]const u8{ "BINARY", "NOCASE", "RTRIM" };
        for (names, 0..) |collation_name, index| {
            const row = try allocator.alloc(Value, 2);
            row[0] = .{ .integer = @intCast(index) };
            row[1] = .{ .text = try allocator.dupe(u8, collation_name) };
            try relation.rows.append(allocator, row);
        }
        return relation;
    }
    if (std.ascii.eqlIgnoreCase(lower_name, "compile_options")) {
        var relation = try relation_with_columns(allocator, qualifier, &.{"compile_option"});
        errdefer relation_deinit(allocator, &relation);
        const options = [_][]const u8{
            "THREADSAFE=1",
            "ENABLE_MATH_FUNCTIONS",
            "ENABLE_FTS5",
            "TEMP_STORE=1",
        };
        for (options) |option| {
            const row = try allocator.alloc(Value, 1);
            row[0] = .{ .text = try allocator.dupe(u8, option) };
            try relation.rows.append(allocator, row);
        }
        return relation;
    }
    if (std.ascii.eqlIgnoreCase(lower_name, "function_list")) {
        return pragma_function_list(env, qualifier);
    }
    if (std.ascii.eqlIgnoreCase(lower_name, "module_list")) {
        return relation_with_columns(allocator, qualifier, &.{"name"});
    }
    if (std.ascii.eqlIgnoreCase(lower_name, "pragma_list")) {
        return pragma_pragma_list(env, qualifier);
    }
    if (std.ascii.eqlIgnoreCase(lower_name, "wal_checkpoint")) {
        var relation = try relation_with_columns(
            allocator,
            qualifier,
            &.{ "busy", "log", "checkpointed" },
        );
        errdefer relation_deinit(allocator, &relation);
        const row = try allocator.alloc(Value, 3);
        row[0] = .{ .integer = 0 };
        row[1] = .{ .integer = 0 };
        row[2] = .{ .integer = 0 };
        try relation.rows.append(allocator, row);
        return relation;
    }
    if (std.ascii.eqlIgnoreCase(lower_name, "optimize") or
        std.ascii.eqlIgnoreCase(lower_name, "shrink_memory") or
        std.ascii.eqlIgnoreCase(lower_name, "incremental_vacuum"))
    {
        return relation_with_columns(allocator, qualifier, &.{});
    }
    if (std.ascii.eqlIgnoreCase(lower_name, "user_version") or
        std.ascii.eqlIgnoreCase(lower_name, "application_id") or
        std.ascii.eqlIgnoreCase(lower_name, "schema_version"))
    {
        if (argument) |value| {
            const number: i32 = @intCast(value_to_integer(value) orelse 0);
            if (std.ascii.eqlIgnoreCase(lower_name, "user_version")) {
                database.user_version_value = number;
            } else {
                if (std.ascii.eqlIgnoreCase(lower_name, "application_id")) {
                    database.application_id_value = number;
                } else {
                    database.schema_cookie = @bitCast(number);
                }
            }
            mark_dirty(database);
            return relation_with_columns(allocator, qualifier, &.{});
        }
        var current: i64 = database.user_version_value;
        if (std.ascii.eqlIgnoreCase(lower_name, "application_id")) {
            current = database.application_id_value;
        }
        if (std.ascii.eqlIgnoreCase(lower_name, "schema_version")) {
            current = @intCast(database.schema_cookie);
        }
        return pragma_single_value(allocator, qualifier, name, .{ .integer = current });
    }
    if (std.ascii.eqlIgnoreCase(lower_name, "page_size")) {
        if (argument) |value| {
            const size = value_to_integer(value) orelse 0;
            if (database.tables.items.len == 0 and is_valid_page_size(size)) {
                database.page_size = @intCast(size);
                mark_dirty(database);
            }
            return relation_with_columns(allocator, qualifier, &.{});
        }
        return pragma_single_value(
            allocator,
            qualifier,
            name,
            .{ .integer = @intCast(database.page_size) },
        );
    }
    if (std.ascii.eqlIgnoreCase(lower_name, "page_count")) {
        var count: i64 = 0;
        if (database.tables.items.len > 0 or database.change_counter > 0) {
            const image = try database_serialize(database, allocator);
            defer allocator.free(image);
            count = @intCast(@divExact(image.len, database.page_size));
        }
        return pragma_single_value(allocator, qualifier, name, .{ .integer = count });
    }
    if (std.ascii.eqlIgnoreCase(lower_name, "encoding")) {
        if (argument) |value| {
            const text = try value_to_text(allocator, value);
            if (text) |encoding_name| {
                defer allocator.free(encoding_name);
                if (!std.ascii.eqlIgnoreCase(encoding_name, "UTF-8") and
                    database.tables.items.len > 0)
                {
                    // The encoding of a database with content stands; the write is ignored
                    // as SQLite ignores it there.
                }
            }
            return relation_with_columns(allocator, qualifier, &.{});
        }
        return pragma_single_value(
            allocator,
            qualifier,
            name,
            .{ .text = try allocator.dupe(u8, "UTF-8") },
        );
    }
    if (std.ascii.eqlIgnoreCase(lower_name, "journal_mode")) {
        if (argument) |value| {
            const text = try value_to_text(allocator, value);
            if (text) |mode| {
                defer allocator.free(mode);
                const lowered = try lower_dup(allocator, mode);
                if (is_journal_mode(lowered)) {
                    allocator.free(database.journal_mode);
                    database.journal_mode = lowered;
                    mark_dirty(database);
                } else {
                    allocator.free(lowered);
                }
            }
        }
        return pragma_single_value(
            allocator,
            qualifier,
            name,
            .{ .text = try allocator.dupe(u8, database.journal_mode) },
        );
    }
    if (std.ascii.eqlIgnoreCase(lower_name, "foreign_keys")) {
        if (argument) |value| {
            database.foreign_keys = pragma_truth(value);
            return relation_with_columns(allocator, qualifier, &.{});
        }
        var current: i64 = 0;
        if (database.foreign_keys) {
            current = 1;
        }
        return pragma_single_value(allocator, qualifier, name, .{ .integer = current });
    }
    if (std.ascii.eqlIgnoreCase(lower_name, "case_sensitive_like")) {
        if (argument) |value| {
            database.case_sensitive_like = pragma_truth(value);
            return relation_with_columns(allocator, qualifier, &.{});
        }
        var current: i64 = 0;
        if (database.case_sensitive_like) {
            current = 1;
        }
        return pragma_single_value(allocator, qualifier, name, .{ .integer = current });
    }
    var default_value: Value = .null;
    if (stored_pragma_default(lower_name, &default_value)) {
        if (argument) |value| {
            if (std.ascii.eqlIgnoreCase(lower_name, "locking_mode")) {
                const text = try value_to_text(allocator, value);
                if (text) |mode| {
                    const lowered = try lower_dup(allocator, mode);
                    allocator.free(mode);
                    try store_pragma_value(database, lower_name, .{ .text = lowered });
                    return pragma_single_value(
                        allocator,
                        qualifier,
                        name,
                        .{ .text = try allocator.dupe(u8, lowered) },
                    );
                }
                return relation_with_columns(allocator, qualifier, &.{});
            }
            try store_pragma_value(database, lower_name, try value_clone(allocator, value));
            return relation_with_columns(allocator, qualifier, &.{});
        }
        if (stored_pragma_value(database, lower_name)) |stored| {
            return pragma_single_value(
                allocator,
                qualifier,
                name,
                try value_clone(allocator, stored),
            );
        }
        return pragma_single_value(
            allocator,
            qualifier,
            name,
            try value_clone(allocator, default_value),
        );
    }
    _ = assignment;
    return relation_with_columns(allocator, qualifier, &.{});
}

//
// Returns whether a page size is one SQLite accepts: a power of two from 512 to 65536.
//
pub fn is_valid_page_size(size: i64) bool {
    assert(size < 1000000000);
    assert(@sizeOf(i64) == 8);
    if (size < 512 or size > 65536) {
        return false;
    }
    const unsigned: u64 = @intCast(size);
    return unsigned & (unsigned - 1) == 0;
}

//
// Returns whether a journal mode name is one SQLite knows.
//
pub fn is_journal_mode(name: []const u8) bool {
    assert(name.len > 0);
    assert(name.len < 100);
    const modes = [_][]const u8{ "delete", "truncate", "persist", "memory", "wal", "off" };
    for (modes) |mode| {
        if (std.ascii.eqlIgnoreCase(name, mode)) {
            return true;
        }
    }
    return false;
}

//
// Returns an owned lowercase copy of a text. The caller frees it.
//
pub fn lower_dup(allocator: std.mem.Allocator, text: []const u8) Error![]u8 {
    assert(text.len < 100000000);
    assert(@sizeOf(u8) == 1);
    const copy = try allocator.dupe(u8, text);
    for (copy) |*byte| {
        byte.* = std.ascii.toLower(byte.*);
    }
    return copy;
}

//
// Returns the truth of a pragma argument value, where the words on, yes and true also count
// as true beside a nonzero number.
//
pub fn pragma_truth(value: Value) bool {
    assert(@intFromEnum(std.meta.activeTag(value)) <= 4);
    assert(value != .real or !std.math.isNan(value.real));
    switch (value) {
        .text => |text| {
            if (std.ascii.eqlIgnoreCase(text, "on") or
                std.ascii.eqlIgnoreCase(text, "yes") or
                std.ascii.eqlIgnoreCase(text, "true"))
            {
                return true;
            }
            if (std.ascii.eqlIgnoreCase(text, "off") or
                std.ascii.eqlIgnoreCase(text, "no") or
                std.ascii.eqlIgnoreCase(text, "false"))
            {
                return false;
            }
            return text_to_real(text) != 0;
        },
        else => {
            const truth = value_truth(value);
            return truth != null and truth.?;
        },
    }
}

//
// Returns the text of a pragma argument naming an object, or null when the argument is
// absent or null. The caller frees the text.
//
pub fn pragma_argument_text(
    allocator: std.mem.Allocator,
    argument: ?Value,
) Error!?[]u8 {
    assert(@sizeOf(Value) > 0);
    assert(@alignOf(Value) >= 1);
    if (argument) |value| {
        return value_to_text(allocator, value);
    }
    return null;
}

//
// Builds the table_info or table_xinfo result for a named table or view: one row per column
// with its type, nullability, default text and primary key position, plus the hidden flag
// for xinfo. A missing table gives no rows.
//
pub fn pragma_table_info(
    env: *const EvalEnv,
    argument: ?Value,
    qualifier: []const u8,
    extended: bool,
) Error!Relation {
    assert(env.database.page_size >= 512);
    assert(@sizeOf(Relation) > 0);
    const allocator = env.database.allocator;
    var names = [_][]const u8{ "cid", "name", "type", "notnull", "dflt_value", "pk" };
    var relation: Relation = undefined;
    if (extended) {
        relation = try relation_with_columns(
            allocator,
            qualifier,
            &.{ "cid", "name", "type", "notnull", "dflt_value", "pk", "hidden" },
        );
    } else {
        relation = try relation_with_columns(allocator, qualifier, &names);
    }
    errdefer relation_deinit(allocator, &relation);
    const table_name = (try pragma_argument_text(allocator, argument)) orelse return relation;
    defer allocator.free(table_name);
    var schema_name: []const u8 = "main";
    if (schema_table_schema(null, table_name, &schema_name)) {
        const schema_columns = [_][]const u8{ "type", "name", "tbl_name", "rootpage", "sql" };
        const schema_types = [_][]const u8{ "TEXT", "TEXT", "TEXT", "INT", "TEXT" };
        for (schema_columns, 0..) |column_name, index| {
            try append_table_info_row(
                allocator,
                &relation,
                index,
                column_name,
                schema_types[index],
                false,
                null,
                0,
                0,
                extended,
            );
        }
        return relation;
    }
    const position = find_table(env.database, null, table_name) orelse return relation;
    const table = &env.database.tables.items[position];
    for (table.columns, 0..) |column, index| {
        if (!extended and column.hidden) {
            continue;
        }
        var hidden: i64 = 0;
        if (column.generated_expr != null) {
            if (column.generated_stored) {
                hidden = 3;
            } else {
                hidden = 2;
            }
        }
        if (column.hidden) {
            hidden = 1;
        }
        try append_table_info_row(
            allocator,
            &relation,
            index,
            column.name,
            column.type_name orelse "",
            column.not_null or (table.without_rowid and column.primary_key > 0),
            table_info_default_text(&column),
            column.primary_key,
            hidden,
            extended,
        );
    }
    return relation;
}

//
// Appends one table_info row to a pragma result.
//
pub fn append_table_info_row(
    allocator: std.mem.Allocator,
    relation: *Relation,
    cid: usize,
    name: []const u8,
    type_name: []const u8,
    not_null: bool,
    default_text: ?[]const u8,
    primary_key: u32,
    hidden: i64,
    extended: bool,
) Error!void {
    assert(name.len > 0);
    assert(@sizeOf(Relation) > 0);
    var width: usize = 6;
    if (extended) {
        width = 7;
    }
    const row = try allocator.alloc(Value, width);
    var filled: usize = 0;
    errdefer {
        for (row[0..filled]) |value| {
            value_deinit(allocator, value);
        }
        allocator.free(row);
    }
    row[0] = .{ .integer = @intCast(cid) };
    filled = 1;
    row[1] = .{ .text = try allocator.dupe(u8, name) };
    filled = 2;
    row[2] = .{ .text = try allocator.dupe(u8, type_name) };
    filled = 3;
    var not_null_value: i64 = 0;
    if (not_null) {
        not_null_value = 1;
    }
    row[3] = .{ .integer = not_null_value };
    filled = 4;
    if (default_text) |text| {
        row[4] = .{ .text = try allocator.dupe(u8, text) };
    } else {
        row[4] = .null;
    }
    filled = 5;
    row[5] = .{ .integer = @intCast(primary_key) };
    filled = 6;
    if (extended) {
        row[6] = .{ .integer = hidden };
        filled = 7;
    }
    try relation.rows.append(allocator, row);
}

//
// Builds the index_list result for a named table: explicit indexes newest first, then
// constraint indexes newest first, each with uniqueness, origin and partial flags.
//
pub fn pragma_index_list(
    env: *const EvalEnv,
    argument: ?Value,
    qualifier: []const u8,
) Error!Relation {
    assert(env.database.page_size >= 512);
    assert(@sizeOf(Relation) > 0);
    const allocator = env.database.allocator;
    var relation = try relation_with_columns(
        allocator,
        qualifier,
        &.{ "seq", "name", "unique", "origin", "partial" },
    );
    errdefer relation_deinit(allocator, &relation);
    const table_name = (try pragma_argument_text(allocator, argument)) orelse return relation;
    defer allocator.free(table_name);
    const position = find_table(env.database, null, table_name) orelse return relation;
    const table = &env.database.tables.items[position];
    var sequence: i64 = 0;
    var index_position = env.database.indexes.items.len;
    while (index_position > 0) {
        index_position -= 1;
        const index = &env.database.indexes.items[index_position];
        if (!std.ascii.eqlIgnoreCase(index.table_name, table.name)) {
            continue;
        }
        var unique_value: i64 = 0;
        if (index.unique) {
            unique_value = 1;
        }
        var partial_value: i64 = 0;
        if (index.where_expr != null) {
            partial_value = 1;
        }
        try append_index_list_row(
            allocator,
            &relation,
            sequence,
            index.name,
            unique_value,
            "c",
            partial_value,
        );
        sequence += 1;
    }
    const auto_indexes = try table_auto_indexes(allocator, table);
    defer auto_indexes_deinit(allocator, auto_indexes);
    var auto_position = auto_indexes.len;
    while (auto_position > 0) {
        auto_position -= 1;
        const auto_index = auto_indexes[auto_position];
        try append_index_list_row(
            allocator,
            &relation,
            sequence,
            auto_index.name,
            1,
            auto_index.origin,
            0,
        );
        sequence += 1;
    }
    return relation;
}

//
// Appends one index_list row to a pragma result.
//
pub fn append_index_list_row(
    allocator: std.mem.Allocator,
    relation: *Relation,
    sequence: i64,
    name: []const u8,
    unique: i64,
    origin: []const u8,
    partial: i64,
) Error!void {
    assert(name.len > 0);
    assert(origin.len > 0);
    const row = try allocator.alloc(Value, 5);
    var filled: usize = 0;
    errdefer {
        for (row[0..filled]) |value| {
            value_deinit(allocator, value);
        }
        allocator.free(row);
    }
    row[0] = .{ .integer = sequence };
    filled = 1;
    row[1] = .{ .text = try allocator.dupe(u8, name) };
    filled = 2;
    row[2] = .{ .integer = unique };
    filled = 3;
    row[3] = .{ .text = try allocator.dupe(u8, origin) };
    filled = 4;
    row[4] = .{ .integer = partial };
    filled = 5;
    try relation.rows.append(allocator, row);
}

//
// Builds the index_info or index_xinfo result for a named index, explicit or constraint:
// one row per indexed column with its table column id, where an expression gives -2 and the
// rowid entry of an index gives -1 in xinfo.
//
pub fn pragma_index_info(
    env: *const EvalEnv,
    argument: ?Value,
    qualifier: []const u8,
    extended: bool,
) Error!Relation {
    assert(env.database.page_size >= 512);
    assert(@sizeOf(Relation) > 0);
    const allocator = env.database.allocator;
    var relation: Relation = undefined;
    if (extended) {
        relation = try relation_with_columns(
            allocator,
            qualifier,
            &.{ "seqno", "cid", "name", "desc", "coll", "key" },
        );
    } else {
        relation = try relation_with_columns(
            allocator,
            qualifier,
            &.{ "seqno", "cid", "name" },
        );
    }
    errdefer relation_deinit(allocator, &relation);
    const index_name = (try pragma_argument_text(allocator, argument)) orelse return relation;
    defer allocator.free(index_name);
    if (find_index(env.database, index_name)) |position| {
        const index = &env.database.indexes.items[position];
        const table_position = find_table(env.database, null, index.table_name) orelse {
            return relation;
        };
        const table = &env.database.tables.items[table_position];
        for (index.columns, 0..) |column, sequence| {
            var cid: i64 = -2;
            var column_name: ?[]const u8 = null;
            if (column.name) |name| {
                column_name = name;
                if (table_column_index(table, name)) |column_index| {
                    cid = @intCast(column_index);
                } else {
                    if (is_rowid_name(name)) {
                        cid = -1;
                    }
                }
            }
            try append_index_info_row(
                allocator,
                &relation,
                sequence,
                cid,
                column_name,
                column.descending,
                column.collation,
                1,
                extended,
            );
        }
        if (extended and !table.without_rowid) {
            try append_index_info_row(
                allocator,
                &relation,
                index.columns.len,
                -1,
                null,
                false,
                "BINARY",
                0,
                extended,
            );
        }
        return relation;
    }
    for (env.database.tables.items) |*table| {
        const auto_indexes = try table_auto_indexes(allocator, table);
        defer auto_indexes_deinit(allocator, auto_indexes);
        for (auto_indexes) |auto_index| {
            if (!std.ascii.eqlIgnoreCase(auto_index.name, index_name)) {
                continue;
            }
            for (auto_index.columns, 0..) |column_index, sequence| {
                const column = &table.columns[column_index];
                try append_index_info_row(
                    allocator,
                    &relation,
                    sequence,
                    @intCast(column_index),
                    column.name,
                    false,
                    column.collation,
                    1,
                    extended,
                );
            }
            if (extended and !table.without_rowid) {
                try append_index_info_row(
                    allocator,
                    &relation,
                    auto_index.columns.len,
                    -1,
                    null,
                    false,
                    "BINARY",
                    0,
                    extended,
                );
            }
            return relation;
        }
    }
    return relation;
}

//
// Appends one index_info row to a pragma result, with the extra xinfo fields when extended.
//
pub fn append_index_info_row(
    allocator: std.mem.Allocator,
    relation: *Relation,
    sequence: usize,
    cid: i64,
    name: ?[]const u8,
    descending: bool,
    collation: []const u8,
    key: i64,
    extended: bool,
) Error!void {
    assert(collation.len > 0);
    assert(@sizeOf(Relation) > 0);
    var width: usize = 3;
    if (extended) {
        width = 6;
    }
    const row = try allocator.alloc(Value, width);
    var filled: usize = 0;
    errdefer {
        for (row[0..filled]) |value| {
            value_deinit(allocator, value);
        }
        allocator.free(row);
    }
    row[0] = .{ .integer = @intCast(sequence) };
    filled = 1;
    row[1] = .{ .integer = cid };
    filled = 2;
    if (name) |column_name| {
        row[2] = .{ .text = try allocator.dupe(u8, column_name) };
    } else {
        row[2] = .null;
    }
    filled = 3;
    if (extended) {
        var descending_value: i64 = 0;
        if (descending) {
            descending_value = 1;
        }
        row[3] = .{ .integer = descending_value };
        filled = 4;
        row[4] = .{ .text = try allocator.dupe(u8, collation) };
        filled = 5;
        row[5] = .{ .integer = key };
        filled = 6;
    }
    try relation.rows.append(allocator, row);
}

//
// Builds the foreign_key_list result for a named table: one row per foreign key column with
// the parent table and column and the actions on update and delete.
//
pub fn pragma_foreign_key_list(
    env: *const EvalEnv,
    argument: ?Value,
    qualifier: []const u8,
) Error!Relation {
    assert(env.database.page_size >= 512);
    assert(@sizeOf(Relation) > 0);
    const allocator = env.database.allocator;
    var relation = try relation_with_columns(
        allocator,
        qualifier,
        &.{ "id", "seq", "table", "from", "to", "on_update", "on_delete", "match" },
    );
    errdefer relation_deinit(allocator, &relation);
    const table_name = (try pragma_argument_text(allocator, argument)) orelse return relation;
    defer allocator.free(table_name);
    const position = find_table(env.database, null, table_name) orelse return relation;
    const table = &env.database.tables.items[position];
    var key_index = table.foreign_keys.len;
    var identifier: i64 = 0;
    while (key_index > 0) {
        key_index -= 1;
        const foreign_key = &table.foreign_keys[key_index];
        for (foreign_key.columns, 0..) |column_name, sequence| {
            const row = try allocator.alloc(Value, 8);
            var filled: usize = 0;
            errdefer {
                for (row[0..filled]) |value| {
                    value_deinit(allocator, value);
                }
                allocator.free(row);
            }
            row[0] = .{ .integer = identifier };
            filled = 1;
            row[1] = .{ .integer = @intCast(sequence) };
            filled = 2;
            row[2] = .{ .text = try allocator.dupe(u8, foreign_key.ref_table) };
            filled = 3;
            row[3] = .{ .text = try allocator.dupe(u8, column_name) };
            filled = 4;
            if (sequence < foreign_key.ref_columns.len) {
                row[4] = .{ .text = try allocator.dupe(u8, foreign_key.ref_columns[sequence]) };
            } else {
                row[4] = .null;
            }
            filled = 5;
            const update_action = foreign_action_name(foreign_key.on_update);
            row[5] = .{ .text = try allocator.dupe(u8, update_action) };
            filled = 6;
            const delete_action = foreign_action_name(foreign_key.on_delete);
            row[6] = .{ .text = try allocator.dupe(u8, delete_action) };
            filled = 7;
            row[7] = .{ .text = try allocator.dupe(u8, "NONE") };
            filled = 8;
            try relation.rows.append(allocator, row);
        }
        identifier += 1;
    }
    return relation;
}

//
// Returns the SQL name of a foreign key action, as foreign_key_list gives it.
//
pub fn foreign_action_name(action: ForeignAction) []const u8 {
    assert(@intFromEnum(action) <= 4);
    assert(@sizeOf(ForeignAction) > 0);
    switch (action) {
        .no_action => return "NO ACTION",
        .restrict => return "RESTRICT",
        .cascade => return "CASCADE",
        .set_null => return "SET NULL",
        .set_default => return "SET DEFAULT",
    }
}

//
// Builds the table_list result: the schema table and every table and view, or one named
// table when an argument names it, with column counts and the without-rowid and strict
// flags.
//
pub fn pragma_table_list(
    env: *const EvalEnv,
    argument: ?Value,
    qualifier: []const u8,
) Error!Relation {
    assert(env.database.page_size >= 512);
    assert(@sizeOf(Relation) > 0);
    const allocator = env.database.allocator;
    var relation = try relation_with_columns(
        allocator,
        qualifier,
        &.{ "schema", "name", "type", "ncol", "wr", "strict" },
    );
    errdefer relation_deinit(allocator, &relation);
    const wanted = try pragma_argument_text(allocator, argument);
    defer if (wanted) |text| allocator.free(text);
    const schemas = [_][2][]const u8{
        .{ "main", "sqlite_schema" },
        .{ "temp", "sqlite_temp_schema" },
    };
    for (schemas) |schema| {
        for (env.database.tables.items) |*table| {
            if (!std.ascii.eqlIgnoreCase(table.schema_name, schema[0])) {
                continue;
            }
            if (wanted) |name| {
                if (!std.ascii.eqlIgnoreCase(table.name, name)) {
                    continue;
                }
            }
            var kind: []const u8 = "table";
            if (table.is_view) {
                kind = "view";
            }
            var without_rowid: i64 = 0;
            if (table.without_rowid) {
                without_rowid = 1;
            }
            var strict: i64 = 0;
            if (table.strict) {
                strict = 1;
            }
            try append_table_list_row(
                allocator,
                &relation,
                table.schema_name,
                table.name,
                kind,
                @intCast(table.columns.len),
                without_rowid,
                strict,
            );
        }
        if (wanted == null or std.ascii.eqlIgnoreCase(wanted.?, schema[1])) {
            try append_table_list_row(allocator, &relation, schema[0], schema[1], "table", 5, 0, 0);
        }
    }
    return relation;
}

//
// Appends one table_list row to a pragma result.
//
pub fn append_table_list_row(
    allocator: std.mem.Allocator,
    relation: *Relation,
    schema: []const u8,
    name: []const u8,
    kind: []const u8,
    column_count: i64,
    without_rowid: i64,
    strict: i64,
) Error!void {
    assert(name.len > 0);
    assert(schema.len > 0);
    const row = try allocator.alloc(Value, 6);
    var filled: usize = 0;
    errdefer {
        for (row[0..filled]) |value| {
            value_deinit(allocator, value);
        }
        allocator.free(row);
    }
    row[0] = .{ .text = try allocator.dupe(u8, schema) };
    filled = 1;
    row[1] = .{ .text = try allocator.dupe(u8, name) };
    filled = 2;
    row[2] = .{ .text = try allocator.dupe(u8, kind) };
    filled = 3;
    row[3] = .{ .integer = column_count };
    filled = 4;
    row[4] = .{ .integer = without_rowid };
    filled = 5;
    row[5] = .{ .integer = strict };
    filled = 6;
    try relation.rows.append(allocator, row);
}

//
// Builds the function_list result: the built-in scalar and aggregate functions and the
// registered ones, with their kinds and argument counts.
//
pub fn pragma_function_list(env: *const EvalEnv, qualifier: []const u8) Error!Relation {
    assert(env.database.page_size >= 512);
    assert(@sizeOf(Relation) > 0);
    const allocator = env.database.allocator;
    var relation = try relation_with_columns(
        allocator,
        qualifier,
        &.{ "name", "builtin", "type", "enc", "narg", "flags" },
    );
    errdefer relation_deinit(allocator, &relation);
    const scalar_names = [_][]const u8{
        "abs", "coalesce", "ifnull", "nullif", "iif", "length", "octet_length",
        "lower", "upper", "trim", "ltrim", "rtrim", "substr", "substring",
        "replace", "instr", "round", "typeof", "hex", "unhex", "quote",
        "randomblob", "zeroblob", "sign", "char", "unicode", "printf", "format",
        "date", "time", "datetime", "julianday", "unixepoch", "strftime",
        "likely", "unlikely", "likelihood", "glob", "like", "random",
        "sqlite_version", "sqlite_source_id", "changes", "total_changes",
        "last_insert_rowid", "min", "max", "acos", "acosh", "asin", "asinh",
        "atan", "atanh", "atan2", "ceil", "ceiling", "cos", "cosh", "degrees",
        "exp", "floor", "ln", "log", "log10", "log2", "mod", "pi", "pow",
        "power", "radians", "sin", "sinh", "sqrt", "tan", "tanh", "trunc",
    };
    for (scalar_names) |name| {
        var arg_count: i64 = -1;
        if (builtin_scalar_range(name)) |range| {
            arg_count = range[0];
            if (range[1] != range[0]) {
                arg_count = -1;
            }
        }
        try append_function_list_row(allocator, &relation, name, 1, "s", arg_count);
    }
    const aggregate_names = [_][]const u8{
        "count", "sum", "total", "avg", "min", "max", "group_concat", "string_agg",
        "median", "percentile", "percentile_cont", "percentile_disc",
    };
    for (aggregate_names) |name| {
        var arg_count: i64 = 1;
        if (builtin_aggregate_range(name)) |range| {
            arg_count = range[0];
            if (range[1] != range[0]) {
                arg_count = -1;
            }
        }
        try append_function_list_row(allocator, &relation, name, 1, "a", arg_count);
    }
    for (env.database.functions.items) |function| {
        try append_function_list_row(
            allocator,
            &relation,
            function.name,
            0,
            "s",
            function.arg_count,
        );
    }
    for (env.database.aggregates.items) |aggregate| {
        try append_function_list_row(
            allocator,
            &relation,
            aggregate.name,
            0,
            "a",
            aggregate.arg_count,
        );
    }
    return relation;
}

//
// Appends one function_list row to a pragma result.
//
pub fn append_function_list_row(
    allocator: std.mem.Allocator,
    relation: *Relation,
    name: []const u8,
    builtin: i64,
    kind: []const u8,
    arg_count: i64,
) Error!void {
    assert(name.len > 0);
    assert(kind.len > 0);
    const row = try allocator.alloc(Value, 6);
    var filled: usize = 0;
    errdefer {
        for (row[0..filled]) |value| {
            value_deinit(allocator, value);
        }
        allocator.free(row);
    }
    row[0] = .{ .text = try allocator.dupe(u8, name) };
    filled = 1;
    row[1] = .{ .integer = builtin };
    filled = 2;
    row[2] = .{ .text = try allocator.dupe(u8, kind) };
    filled = 3;
    row[3] = .{ .text = try allocator.dupe(u8, "utf8") };
    filled = 4;
    row[4] = .{ .integer = arg_count };
    filled = 5;
    row[5] = .{ .integer = 0 };
    filled = 6;
    try relation.rows.append(allocator, row);
}

//
// Builds the pragma_list result naming the pragmas this engine answers.
//
pub fn pragma_pragma_list(env: *const EvalEnv, qualifier: []const u8) Error!Relation {
    assert(env.database.page_size >= 512);
    assert(@sizeOf(Relation) > 0);
    const allocator = env.database.allocator;
    var relation = try relation_with_columns(allocator, qualifier, &.{"name"});
    errdefer relation_deinit(allocator, &relation);
    const names = [_][]const u8{
        "application_id", "auto_vacuum", "automatic_index", "busy_timeout",
        "cache_size", "case_sensitive_like", "cell_size_check", "checkpoint_fullfsync",
        "collation_list", "compile_options", "data_version", "database_list",
        "defer_foreign_keys", "encoding", "foreign_key_check", "foreign_key_list",
        "foreign_keys", "freelist_count", "fullfsync", "function_list",
        "ignore_check_constraints", "incremental_vacuum", "index_info", "index_list",
        "index_xinfo", "integrity_check", "journal_mode", "journal_size_limit",
        "locking_mode", "max_page_count", "mmap_size", "module_list", "optimize",
        "page_count", "page_size", "pragma_list", "query_only", "quick_check",
        "read_uncommitted", "recursive_triggers", "reverse_unordered_selects",
        "schema_version", "secure_delete", "shrink_memory", "synchronous",
        "table_info", "table_list", "table_xinfo", "temp_store", "trusted_schema",
        "user_version", "wal_autocheckpoint", "wal_checkpoint",
    };
    for (names) |name| {
        const row = try allocator.alloc(Value, 1);
        row[0] = .{ .text = try allocator.dupe(u8, name) };
        try relation.rows.append(allocator, row);
    }
    return relation;
}

//
// Builds the integrity_check or quick_check result: ok when the stored rows pass the
// constraint checks, and a row per violation otherwise.
//
pub fn pragma_integrity_check(
    env: *const EvalEnv,
    name: []const u8,
    qualifier: []const u8,
) Error!Relation {
    assert(name.len > 0);
    assert(env.database.page_size >= 512);
    const allocator = env.database.allocator;
    var relation = try relation_with_columns(allocator, qualifier, &.{name});
    errdefer relation_deinit(allocator, &relation);
    var violations: std.ArrayList([]u8) = .empty;
    defer {
        for (violations.items) |violation| {
            allocator.free(violation);
        }
        violations.deinit(allocator);
    }
    for (env.database.tables.items) |*table| {
        if (table.is_view) {
            continue;
        }
        try check_table_integrity(env, table, &violations);
    }
    if (violations.items.len == 0) {
        const row = try allocator.alloc(Value, 1);
        row[0] = .{ .text = try allocator.dupe(u8, "ok") };
        try relation.rows.append(allocator, row);
        return relation;
    }
    for (violations.items) |violation| {
        const row = try allocator.alloc(Value, 1);
        row[0] = .{ .text = try allocator.dupe(u8, violation) };
        try relation.rows.append(allocator, row);
    }
    return relation;
}

//
// Checks one table for integrity violations: duplicate rowids, nulls in not-null columns and
// duplicate unique keys, appending a message per violation found.
//
pub fn check_table_integrity(
    env: *const EvalEnv,
    table: *const Table,
    violations: *std.ArrayList([]u8),
) Error!void {
    assert(table.name.len > 0);
    assert(env.database.page_size >= 512);
    const allocator = env.database.allocator;
    var rowids = std.AutoHashMap(i64, void).init(allocator);
    defer rowids.deinit();
    for (table.rows.items) |row| {
        if (!table.without_rowid) {
            if (rowids.contains(row.rowid)) {
                try violations.append(allocator, try std.fmt.allocPrint(
                    allocator,
                    "duplicate rowid {d} in table {s}",
                    .{ row.rowid, table.name },
                ));
            }
            try rowids.put(row.rowid, {});
        }
        for (table.columns, 0..) |column, index| {
            if (column.not_null and index < row.values.len and row.values[index] == .null) {
                try violations.append(allocator, try std.fmt.allocPrint(
                    allocator,
                    "NULL value in {s}.{s}",
                    .{ table.name, column.name },
                ));
            }
        }
    }
    const auto_indexes = try table_auto_indexes(allocator, table);
    defer auto_indexes_deinit(allocator, auto_indexes);
    for (auto_indexes) |auto_index| {
        var seen = std.StringHashMap(void).init(allocator);
        defer seen.deinit();
        var keys: std.ArrayList([]u8) = .empty;
        defer {
            for (keys.items) |key| {
                allocator.free(key);
            }
            keys.deinit(allocator);
        }
        for (table.rows.items) |row| {
            const values = try allocator.alloc(Value, auto_index.columns.len);
            defer allocator.free(values);
            var has_null = false;
            for (auto_index.columns, 0..) |column_index, position| {
                values[position] = row.values[column_index];
                if (values[position] == .null) {
                    has_null = true;
                }
            }
            if (has_null) {
                continue;
            }
            const key = try encode_values_key(allocator, values, &.{});
            if (seen.contains(key)) {
                allocator.free(key);
                try violations.append(allocator, try std.fmt.allocPrint(
                    allocator,
                    "non-unique values in index {s}",
                    .{auto_index.name},
                ));
                continue;
            }
            try seen.put(key, {});
            try keys.append(allocator, key);
        }
    }
}

//
// Builds the foreign_key_check result: one row per child row whose parent row is missing,
// for the named table or every table.
//
pub fn pragma_foreign_key_check(
    env: *const EvalEnv,
    argument: ?Value,
    qualifier: []const u8,
) Error!Relation {
    assert(env.database.page_size >= 512);
    assert(@sizeOf(Relation) > 0);
    const allocator = env.database.allocator;
    var relation = try relation_with_columns(
        allocator,
        qualifier,
        &.{ "table", "rowid", "parent", "fkid" },
    );
    errdefer relation_deinit(allocator, &relation);
    const wanted = try pragma_argument_text(allocator, argument);
    defer if (wanted) |text| allocator.free(text);
    for (env.database.tables.items) |*table| {
        if (table.is_view) {
            continue;
        }
        if (wanted) |name| {
            if (!std.ascii.eqlIgnoreCase(table.name, name)) {
                continue;
            }
        }
        for (table.foreign_keys, 0..) |*foreign_key, key_index| {
            for (table.rows.items) |row| {
                if (try foreign_key_violated(env, table, foreign_key, row.values)) {
                    const values = try allocator.alloc(Value, 4);
                    var filled: usize = 0;
                    errdefer {
                        for (values[0..filled]) |value| {
                            value_deinit(allocator, value);
                        }
                        allocator.free(values);
                    }
                    values[0] = .{ .text = try allocator.dupe(u8, table.name) };
                    filled = 1;
                    if (table.without_rowid) {
                        values[1] = .null;
                    } else {
                        values[1] = .{ .integer = row.rowid };
                    }
                    filled = 2;
                    values[2] = .{ .text = try allocator.dupe(u8, foreign_key.ref_table) };
                    filled = 3;
                    values[3] = .{ .integer = @intCast(key_index) };
                    filled = 4;
                    try relation.rows.append(allocator, values);
                }
            }
        }
    }
    return relation;
}

//
// One unique constraint to enforce on a table: the column indexes it covers for a constraint
// index, or the explicit unique index it came from for expression and partial indexes.
//
pub const UniqueConstraint = struct {
    columns: []usize,
    index: ?*const Index,
    auto_name: ?[]u8,
};

//
// Frees a list of unique constraints built for a statement.
//
pub fn unique_constraints_deinit(
    allocator: std.mem.Allocator,
    constraints: []UniqueConstraint,
) void {
    assert(constraints.len < 1000000);
    assert(@sizeOf(UniqueConstraint) > 0);
    for (constraints) |constraint| {
        allocator.free(constraint.columns);
        if (constraint.auto_name) |name| {
            allocator.free(name);
        }
    }
    allocator.free(constraints);
}

//
// Builds every unique constraint of a table: constraint indexes from the definition and
// explicit unique indexes. The caller frees the list with unique_constraints_deinit.
//
pub fn table_unique_constraints(
    env: *const EvalEnv,
    table: *const Table,
) Error![]UniqueConstraint {
    assert(table.name.len > 0);
    assert(env.database.page_size >= 512);
    const allocator = env.database.allocator;
    var constraints: std.ArrayList(UniqueConstraint) = .empty;
    errdefer {
        for (constraints.items) |constraint| {
            allocator.free(constraint.columns);
            if (constraint.auto_name) |name| {
                allocator.free(name);
            }
        }
        constraints.deinit(allocator);
    }
    const auto_indexes = try table_auto_indexes(allocator, table);
    defer auto_indexes_deinit(allocator, auto_indexes);
    for (auto_indexes) |auto_index| {
        try constraints.append(allocator, .{
            .columns = try allocator.dupe(usize, auto_index.columns),
            .index = null,
            .auto_name = try allocator.dupe(u8, auto_index.name),
        });
    }
    for (env.database.indexes.items) |*index| {
        if (!index.unique) {
            continue;
        }
        if (!std.ascii.eqlIgnoreCase(index.table_name, table.name)) {
            continue;
        }
        try constraints.append(allocator, .{
            .columns = try allocator.alloc(usize, 0),
            .index = index,
            .auto_name = null,
        });
    }
    return constraints.toOwnedSlice(allocator);
}

//
// Evaluates the key values of a unique constraint for one row: column values for a
// constraint index, or indexed column and expression values for an explicit index, with
// null when a partial index condition excludes the row. The caller frees the values.
//
pub fn unique_key_values(
    env: *const EvalEnv,
    table: *const Table,
    cols: []const RelCol,
    constraint: *const UniqueConstraint,
    values: []const Value,
    rowid: i64,
) Error!?[]Value {
    assert(table.name.len > 0);
    assert(env.database.page_size >= 512);
    const allocator = env.database.allocator;
    if (constraint.index) |index| {
        var row_values = try allocator.alloc(Value, cols.len);
        defer allocator.free(row_values);
        for (values, 0..) |value, position| {
            row_values[position] = value;
        }
        if (cols.len > values.len) {
            row_values[values.len] = .{ .integer = rowid };
        }
        const context = RowContext{
            .cols = cols,
            .values = row_values,
            .outer = null,
        };
        if (index.where_expr) |where_expr| {
            const condition = try eval_expr(env, &context, where_expr);
            const truth = value_truth(condition);
            value_deinit(allocator, condition);
            if (truth == null or !truth.?) {
                return null;
            }
        }
        const key = try allocator.alloc(Value, index.columns.len);
        var filled: usize = 0;
        errdefer {
            for (key[0..filled]) |value| {
                value_deinit(allocator, value);
            }
            allocator.free(key);
        }
        for (index.columns) |index_column| {
            if (index_column.name) |name| {
                if (table_column_index(table, name)) |column_index| {
                    key[filled] = try value_clone(allocator, values[column_index]);
                } else {
                    key[filled] = .{ .integer = rowid };
                }
            } else {
                key[filled] = try eval_expr(env, &context, index_column.expr.?);
            }
            filled += 1;
        }
        return key;
    }
    const key = try allocator.alloc(Value, constraint.columns.len);
    var filled: usize = 0;
    errdefer {
        for (key[0..filled]) |value| {
            value_deinit(allocator, value);
        }
        allocator.free(key);
    }
    for (constraint.columns) |column_index| {
        key[filled] = try value_clone(allocator, values[column_index]);
        filled += 1;
    }
    return key;
}

//
// Returns the collations a unique constraint compares its key values under, borrowed from
// the table or index definition. The caller frees the list alone.
//
pub fn unique_key_collations(
    allocator: std.mem.Allocator,
    table: *const Table,
    constraint: *const UniqueConstraint,
) Error![][]const u8 {
    assert(table.name.len > 0);
    assert(@sizeOf(UniqueConstraint) > 0);
    if (constraint.index) |index| {
        const collations = try allocator.alloc([]const u8, index.columns.len);
        for (index.columns, 0..) |column, position| {
            collations[position] = column.collation;
            if (column.name) |name| {
                if (table_column_index(table, name)) |column_index| {
                    if (std.mem.eql(u8, column.collation, "BINARY")) {
                        collations[position] = table.columns[column_index].collation;
                    }
                }
            }
        }
        return collations;
    }
    const collations = try allocator.alloc([]const u8, constraint.columns.len);
    for (constraint.columns, 0..) |column_index, position| {
        collations[position] = table.columns[column_index].collation;
    }
    return collations;
}

//
// Finds a stored row whose unique key equals a candidate key, skipping one row index when
// an update checks against the rest. A key holding null conflicts with no row, as SQLite
// treats nulls as distinct in unique indexes.
//
pub fn find_unique_conflict(
    env: *const EvalEnv,
    table: *const Table,
    cols: []const RelCol,
    constraint: *const UniqueConstraint,
    candidate_key: []const Value,
    exclude_index: ?usize,
) Error!?usize {
    assert(table.name.len > 0);
    assert(env.database.page_size >= 512);
    const allocator = env.database.allocator;
    for (candidate_key) |value| {
        if (value == .null) {
            return null;
        }
    }
    const collations = try unique_key_collations(allocator, table, constraint);
    defer allocator.free(collations);
    for (table.rows.items, 0..) |row, row_index| {
        if (exclude_index != null and exclude_index.? == row_index) {
            continue;
        }
        const key = (try unique_key_values(
            env,
            table,
            cols,
            constraint,
            row.values,
            row.rowid,
        )) orelse continue;
        defer values_deinit(allocator, key);
        var equal = true;
        for (key, candidate_key, 0..) |left, right, position| {
            if (left == .null or right == .null) {
                equal = false;
                break;
            }
            if (compare_values(left, right, collations[position]) != 0) {
                equal = false;
                break;
            }
        }
        if (equal) {
            return row_index;
        }
    }
    return null;
}

//
// Gives the unique constraint error for a constraint, naming the table columns it covers or
// the expression index it came from.
//
pub fn unique_conflict_error(
    env: *const EvalEnv,
    table: *const Table,
    constraint: *const UniqueConstraint,
) Error {
    assert(table.name.len > 0);
    assert(env.database.page_size >= 512);
    const allocator = env.database.allocator;
    if (constraint.index) |index| {
        var has_expression = false;
        for (index.columns) |column| {
            if (column.name == null) {
                has_expression = true;
            }
        }
        if (has_expression) {
            return fail(env.database, 2067, "UNIQUE constraint failed: index '{s}'", .{index.name});
        }
        var message: std.ArrayList(u8) = .empty;
        defer message.deinit(allocator);
        message.appendSlice(allocator, "UNIQUE constraint failed: ") catch {
            return error.OutOfMemory;
        };
        for (index.columns, 0..) |column, position| {
            if (position > 0) {
                message.appendSlice(allocator, ", ") catch return error.OutOfMemory;
            }
            const part = std.fmt.allocPrint(allocator, "{s}.{s}", .{
                table.name,
                column.name.?,
            }) catch return error.OutOfMemory;
            defer allocator.free(part);
            message.appendSlice(allocator, part) catch return error.OutOfMemory;
        }
        const owned = message.toOwnedSlice(allocator) catch return error.OutOfMemory;
        var code: i32 = 2067;
        if (std.mem.startsWith(u8, index.name, "sqlite_autoindex_")) {
            code = unique_conflict_code(table, constraint.columns);
        }
        set_error(env.database, code, owned);
        return error.SqliteError;
    }
    var message: std.ArrayList(u8) = .empty;
    defer message.deinit(allocator);
    message.appendSlice(allocator, "UNIQUE constraint failed: ") catch {
        return error.OutOfMemory;
    };
    for (constraint.columns, 0..) |column_index, position| {
        if (position > 0) {
            message.appendSlice(allocator, ", ") catch return error.OutOfMemory;
        }
        const part = std.fmt.allocPrint(allocator, "{s}.{s}", .{
            table.name,
            table.columns[column_index].name,
        }) catch return error.OutOfMemory;
        defer allocator.free(part);
        message.appendSlice(allocator, part) catch return error.OutOfMemory;
    }
    const owned = message.toOwnedSlice(allocator) catch return error.OutOfMemory;
    set_error(env.database, unique_conflict_code(table, constraint.columns), owned);
    return error.SqliteError;
}

//
// Returns the extended code of a unique conflict on the given columns:
// SQLITE_CONSTRAINT_PRIMARYKEY when they are exactly the primary key
// columns, and SQLITE_CONSTRAINT_UNIQUE otherwise, as SQLite reports.
//
pub fn unique_conflict_code(table: *const Table, columns: []const usize) i32 {
    assert(table.name.len > 0);
    assert(columns.len > 0);
    var primary_key_count: usize = 0;
    for (table.columns) |column| {
        if (column.primary_key > 0) {
            primary_key_count += 1;
        }
    }
    if (primary_key_count == 0 or primary_key_count != columns.len) {
        return 2067;
    }
    for (columns) |column_index| {
        if (table.columns[column_index].primary_key == 0) {
            return 2067;
        }
    }
    return 1555;
}

//
// Checks the not-null constraints of a candidate row: declared NOT NULL columns and the
// primary key columns of a WITHOUT ROWID table, which never hold null.
//
pub fn check_not_null(
    env: *const EvalEnv,
    table: *const Table,
    values: []const Value,
) Error!void {
    assert(table.name.len > 0);
    assert(values.len == table.columns.len);
    for (table.columns, 0..) |column, index| {
        var required = column.not_null;
        if (table.without_rowid and column.primary_key > 0) {
            required = true;
        }
        if (required and values[index] == .null) {
            return fail(env.database, 1299, "NOT NULL constraint failed: {s}.{s}", .{
                table.name,
                column.name,
            });
        }
    }
}

//
// Checks the check constraints of a candidate row, skipping the marker entries that carry
// multi-column unique sets. A check that reads false fails; null passes.
//
pub fn check_check_constraints(
    env: *const EvalEnv,
    table: *const Table,
    cols: []const RelCol,
    values: []const Value,
    rowid: i64,
) Error!void {
    assert(table.name.len > 0);
    assert(env.database.page_size >= 512);
    const allocator = env.database.allocator;
    var row_values = try allocator.alloc(Value, cols.len);
    defer allocator.free(row_values);
    for (values, 0..) |value, position| {
        row_values[position] = value;
    }
    if (cols.len > values.len) {
        row_values[values.len] = .{ .integer = rowid };
    }
    const context = RowContext{
        .cols = cols,
        .values = row_values,
        .outer = null,
    };
    for (table.checks) |check| {
        if (std.mem.startsWith(u8, check.text, "\x01unique:")) {
            continue;
        }
        const result = try eval_expr(env, &context, check.expr);
        const truth = value_truth(result);
        value_deinit(allocator, result);
        if (truth != null and !truth.?) {
            if (check.name) |name| {
                return fail(env.database, 275, "CHECK constraint failed: {s}", .{name});
            }
            return fail(env.database, 275, "CHECK constraint failed: {s}", .{check.text});
        }
    }
}

//
// Checks a candidate row against the strict types of its table when the table is STRICT:
// each value must hold the storage class its declared type names, with an integer accepted
// for a real column and a whole real for an integer column.
//
pub fn check_strict_types(
    env: *const EvalEnv,
    table: *const Table,
    values: []Value,
) Error!void {
    assert(table.name.len > 0);
    assert(values.len == table.columns.len);
    if (!table.strict) {
        return;
    }
    for (table.columns, 0..) |column, index| {
        const type_name = column.type_name orelse continue;
        const value = values[index];
        if (value == .null) {
            continue;
        }
        var accepted = true;
        if (std.ascii.eqlIgnoreCase(type_name, "INT") or
            std.ascii.eqlIgnoreCase(type_name, "INTEGER"))
        {
            accepted = value == .integer or
                (value == .real and real_maybe_integer(value.real) == .integer);
            if (value == .real and accepted) {
                values[index] = real_maybe_integer(value.real);
            }
        } else {
            if (std.ascii.eqlIgnoreCase(type_name, "REAL")) {
                accepted = value == .real or value == .integer;
                if (value == .integer) {
                    values[index] = .{ .real = @floatFromInt(value.integer) };
                }
            } else {
                if (std.ascii.eqlIgnoreCase(type_name, "TEXT")) {
                    accepted = value == .text;
                } else {
                    if (std.ascii.eqlIgnoreCase(type_name, "BLOB")) {
                        accepted = value == .blob;
                    } else {
                        accepted = std.ascii.eqlIgnoreCase(type_name, "ANY");
                    }
                }
            }
        }
        if (!accepted) {
            var class_name: []const u8 = "TEXT";
            switch (value) {
                .integer => class_name = "INTEGER",
                .real => class_name = "REAL",
                .text => class_name = "TEXT",
                .blob => class_name = "BLOB",
                .null => class_name = "NULL",
            }
            return fail(
                env.database,
                3091,
                "cannot store {s} value in {s} column {s}.{s}",
                .{ class_name, type_name, table.name, column.name },
            );
        }
    }
}

//
// Returns whether a child row breaks a foreign key: some key column holds a value and no
// parent row matches the whole key. A null in any key column passes.
//
pub fn foreign_key_violated(
    env: *const EvalEnv,
    child_table: *const Table,
    foreign_key: *const ForeignKey,
    child_values: []const Value,
) Error!bool {
    assert(child_table.name.len > 0);
    assert(env.database.page_size >= 512);
    const allocator = env.database.allocator;
    var child_key: std.ArrayList(Value) = .empty;
    defer child_key.deinit(allocator);
    for (foreign_key.columns) |column_name| {
        const index = table_column_index(child_table, column_name) orelse return true;
        if (child_values[index] == .null) {
            return false;
        }
        try child_key.append(allocator, child_values[index]);
    }
    const parent_position = find_table(env.database, null, foreign_key.ref_table) orelse {
        return true;
    };
    const parent = &env.database.tables.items[parent_position];
    const parent_columns = try foreign_key_parent_columns(allocator, parent, foreign_key);
    defer allocator.free(parent_columns);
    if (parent_columns.len != child_key.items.len) {
        return true;
    }
    for (parent.rows.items) |row| {
        var equal = true;
        for (parent_columns, 0..) |column_index, position| {
            const parent_value = row.values[column_index];
            if (parent_value == .null) {
                equal = false;
                break;
            }
            var child_value = try value_clone(allocator, child_key.items[position]);
            child_value = try apply_affinity(
                allocator,
                child_value,
                parent.columns[column_index].affinity,
            );
            const order = compare_values(
                child_value,
                parent_value,
                parent.columns[column_index].collation,
            );
            value_deinit(allocator, child_value);
            if (order != 0) {
                equal = false;
                break;
            }
        }
        if (equal) {
            return false;
        }
    }
    return true;
}

//
// Returns the parent column indexes a foreign key points at: the named columns, or the
// parent primary key when the reference names none. The caller frees the list.
//
pub fn foreign_key_parent_columns(
    allocator: std.mem.Allocator,
    parent: *const Table,
    foreign_key: *const ForeignKey,
) Error![]usize {
    assert(parent.name.len > 0);
    assert(foreign_key.ref_table.len > 0);
    if (foreign_key.ref_columns.len == 0) {
        return table_pk_indexes(allocator, parent);
    }
    const indexes = try allocator.alloc(usize, foreign_key.ref_columns.len);
    for (foreign_key.ref_columns, 0..) |name, position| {
        indexes[position] = table_column_index(parent, name) orelse {
            allocator.free(indexes);
            return allocator.alloc(usize, 0);
        };
    }
    return indexes;
}

//
// Checks every foreign key of a candidate child row when enforcement stands on, giving the
// foreign key error for the first violation. A reference to a missing parent table is its
// own error, as SQLite gives at write time.
//
pub fn check_foreign_keys(
    env: *const EvalEnv,
    table: *const Table,
    values: []const Value,
) Error!void {
    assert(table.name.len > 0);
    assert(env.database.page_size >= 512);
    if (!env.database.foreign_keys) {
        return;
    }
    for (table.foreign_keys) |*foreign_key| {
        if (find_table(env.database, null, foreign_key.ref_table) == null) {
            return fail(env.database, 1, "no such table: {s}", .{foreign_key.ref_table});
        }
        if (try foreign_key_violated(env, table, foreign_key, values)) {
            return fail(env.database, 787, "FOREIGN KEY constraint failed", .{});
        }
    }
}

//
// Returns the child row indexes of a table whose foreign key matches a parent key value
// list. The caller frees the list.
//
pub fn foreign_key_child_rows(
    env: *const EvalEnv,
    child_table: *const Table,
    foreign_key: *const ForeignKey,
    parent_key: []const Value,
) Error![]usize {
    assert(child_table.name.len > 0);
    assert(env.database.page_size >= 512);
    const allocator = env.database.allocator;
    var indexes: std.ArrayList(usize) = .empty;
    errdefer indexes.deinit(allocator);
    for (child_table.rows.items, 0..) |row, row_index| {
        var equal = true;
        for (foreign_key.columns, 0..) |column_name, position| {
            const column_index = table_column_index(child_table, column_name) orelse {
                equal = false;
                break;
            };
            const child_value = row.values[column_index];
            if (child_value == .null or position >= parent_key.len) {
                equal = false;
                break;
            }
            if (compare_values(child_value, parent_key[position], "BINARY") != 0) {
                equal = false;
                break;
            }
        }
        if (equal) {
            try indexes.append(allocator, row_index);
        }
    }
    return indexes.toOwnedSlice(allocator);
}

//
// Reads the parent key values of a row for one foreign key pointing at its table. The caller
// frees the values.
//
pub fn parent_key_values(
    allocator: std.mem.Allocator,
    parent: *const Table,
    foreign_key: *const ForeignKey,
    values: []const Value,
) Error![]Value {
    assert(parent.name.len > 0);
    assert(values.len == parent.columns.len);
    const columns = try foreign_key_parent_columns(allocator, parent, foreign_key);
    defer allocator.free(columns);
    const key = try allocator.alloc(Value, columns.len);
    var filled: usize = 0;
    errdefer {
        for (key[0..filled]) |value| {
            value_deinit(allocator, value);
        }
        allocator.free(key);
    }
    for (columns) |column_index| {
        key[filled] = try value_clone(allocator, values[column_index]);
        filled += 1;
    }
    return key;
}

//
// Applies the foreign key actions a parent row deletion calls for when enforcement stands
// on: cascade deletes child rows, set null and set default rewrite their key columns, and
// restrict or no action refuses the deletion while a child row stands. The parent row
// itself is the caller's to remove. Depth bounds cascade recursion.
//
pub fn foreign_key_parent_delete(
    env: *const EvalEnv,
    parent: *const Table,
    parent_values: []const Value,
    depth: usize,
) Error!void {
    assert(parent.name.len > 0);
    assert(env.database.page_size >= 512);
    if (!env.database.foreign_keys or depth > 100) {
        return;
    }
    const allocator = env.database.allocator;
    var child_position: usize = 0;
    while (child_position < env.database.tables.items.len) : (child_position += 1) {
        const child = &env.database.tables.items[child_position];
        if (child.is_view) {
            continue;
        }
        for (child.foreign_keys) |*foreign_key| {
            if (!std.ascii.eqlIgnoreCase(foreign_key.ref_table, parent.name)) {
                continue;
            }
            const key = try parent_key_values(allocator, parent, foreign_key, parent_values);
            defer values_deinit(allocator, key);
            const child_rows = try foreign_key_child_rows(env, child, foreign_key, key);
            defer allocator.free(child_rows);
            if (child_rows.len == 0) {
                continue;
            }
            switch (foreign_key.on_delete) {
                .restrict, .no_action => {
                    return fail(env.database, 787, "FOREIGN KEY constraint failed", .{});
                },
                .cascade => {
                    var remove_at = child_rows.len;
                    while (remove_at > 0) {
                        remove_at -= 1;
                        const row_index = child_rows[remove_at];
                        const child_values = try values_clone(
                            allocator,
                            child.rows.items[row_index].values,
                        );
                        defer values_deinit(allocator, child_values);
                        try foreign_key_parent_delete(env, child, child_values, depth + 1);
                        var removed = child.rows.orderedRemove(row_index);
                        row_deinit(allocator, &removed);
                    }
                },
                .set_null, .set_default => {
                    for (child_rows) |row_index| {
                        for (foreign_key.columns) |column_name| {
                            const column_index = table_column_index(child, column_name) orelse {
                                continue;
                            };
                            value_deinit(
                                allocator,
                                child.rows.items[row_index].values[column_index],
                            );
                            if (foreign_key.on_delete == .set_null) {
                                child.rows.items[row_index].values[column_index] = .null;
                            } else {
                                child.rows.items[row_index].values[column_index] =
                                    try column_default_value(
                                        env,
                                        &child.columns[column_index],
                                    );
                            }
                        }
                    }
                },
            }
        }
    }
}

//
// Applies the foreign key actions a parent key change calls for, mirroring the delete
// actions with the new key values for cascade.
//
pub fn foreign_key_parent_update(
    env: *const EvalEnv,
    parent: *const Table,
    old_values: []const Value,
    new_values: []const Value,
    depth: usize,
) Error!void {
    assert(parent.name.len > 0);
    assert(env.database.page_size >= 512);
    if (!env.database.foreign_keys or depth > 100) {
        return;
    }
    const allocator = env.database.allocator;
    var child_position: usize = 0;
    while (child_position < env.database.tables.items.len) : (child_position += 1) {
        const child = &env.database.tables.items[child_position];
        if (child.is_view) {
            continue;
        }
        for (child.foreign_keys) |*foreign_key| {
            if (!std.ascii.eqlIgnoreCase(foreign_key.ref_table, parent.name)) {
                continue;
            }
            const old_key = try parent_key_values(allocator, parent, foreign_key, old_values);
            defer values_deinit(allocator, old_key);
            const new_key = try parent_key_values(allocator, parent, foreign_key, new_values);
            defer values_deinit(allocator, new_key);
            var changed = false;
            for (old_key, new_key) |old_value, new_value| {
                if (compare_values(old_value, new_value, "BINARY") != 0) {
                    changed = true;
                }
            }
            if (!changed) {
                continue;
            }
            const child_rows = try foreign_key_child_rows(env, child, foreign_key, old_key);
            defer allocator.free(child_rows);
            if (child_rows.len == 0) {
                continue;
            }
            switch (foreign_key.on_update) {
                .restrict, .no_action => {
                    return fail(env.database, 787, "FOREIGN KEY constraint failed", .{});
                },
                .cascade => {
                    for (child_rows) |row_index| {
                        for (foreign_key.columns, 0..) |column_name, position| {
                            const column_index = table_column_index(child, column_name) orelse {
                                continue;
                            };
                            value_deinit(
                                allocator,
                                child.rows.items[row_index].values[column_index],
                            );
                            child.rows.items[row_index].values[column_index] =
                                try value_clone(allocator, new_key[position]);
                        }
                    }
                },
                .set_null, .set_default => {
                    for (child_rows) |row_index| {
                        for (foreign_key.columns) |column_name| {
                            const column_index = table_column_index(child, column_name) orelse {
                                continue;
                            };
                            value_deinit(
                                allocator,
                                child.rows.items[row_index].values[column_index],
                            );
                            if (foreign_key.on_update == .set_null) {
                                child.rows.items[row_index].values[column_index] = .null;
                            } else {
                                child.rows.items[row_index].values[column_index] =
                                    try column_default_value(
                                        env,
                                        &child.columns[column_index],
                                    );
                            }
                        }
                    }
                },
            }
        }
    }
}

//
// Returns the default value of a column as an owned value: its default expression evaluated,
// or null when it has none. The column affinity applies to the result.
//
pub fn column_default_value(env: *const EvalEnv, column: *const Column) Error!Value {
    assert(column.name.len > 0);
    assert(env.database.page_size >= 512);
    if (column.default_expr) |expr| {
        const value = try eval_expr(env, null, expr);
        return apply_affinity(env.database.allocator, value, column.affinity);
    }
    return .null;
}

//
// One provided value for a candidate row: missing when the statement named no value for the
// column, so the default stands, or a borrowed value to copy in.
//
pub const ProvidedValue = union(enum) {
    missing,
    value: Value,
};

//
// Builds a candidate row for insertion from provided values: defaults fill the missing
// columns, affinity converts each value and generated columns compute. The rowid stands at
// zero until the caller assigns it, and the integer primary key column follows it there.
// The caller owns the returned values.
//
pub fn build_candidate_row(
    env: *const EvalEnv,
    table: *const Table,
    cols: []const RelCol,
    provided: []const ProvidedValue,
) Error![]Value {
    assert(table.name.len > 0);
    assert(provided.len == table.columns.len);
    const allocator = env.database.allocator;
    const values = try allocator.alloc(Value, table.columns.len);
    var filled: usize = 0;
    errdefer {
        for (values[0..filled]) |value| {
            value_deinit(allocator, value);
        }
        allocator.free(values);
    }
    for (table.columns, 0..) |*column, index| {
        switch (provided[index]) {
            .missing => {
                values[filled] = try column_default_value(env, column);
            },
            .value => |value| {
                const copy = try value_clone(allocator, value);
                values[filled] = try apply_affinity(allocator, copy, column.affinity);
            },
        }
        filled += 1;
    }
    var row_values = try allocator.alloc(Value, cols.len);
    defer allocator.free(row_values);
    for (values, 0..) |value, position| {
        row_values[position] = value;
    }
    if (cols.len > values.len) {
        row_values[values.len] = .{ .integer = 0 };
    }
    try compute_generated_columns(env, table, cols, row_values);
    for (values, 0..) |_, position| {
        values[position] = row_values[position];
    }
    return values;
}

//
// Returns the next rowid for a table: one past the largest standing rowid, or past the
// remembered sequence for an AUTOINCREMENT table so deleted rowids stay retired.
//
pub fn next_rowid_for_table(env: *const EvalEnv, table: *const Table) Error!i64 {
    assert(table.name.len > 0);
    assert(env.database.page_size >= 512);
    var candidate = table.max_rowid;
    var autoincrement = false;
    for (table.columns) |column| {
        if (column.autoincrement) {
            autoincrement = true;
        }
    }
    if (autoincrement) {
        if (find_table(env.database, "main", "sqlite_sequence")) |position| {
            const sequence_table = &env.database.tables.items[position];
            for (sequence_table.rows.items) |row| {
                if (row.values.len >= 2 and row.values[0] == .text and
                    std.ascii.eqlIgnoreCase(row.values[0].text, table.name))
                {
                    const remembered = value_to_integer(row.values[1]) orelse 0;
                    if (remembered > candidate) {
                        candidate = remembered;
                    }
                }
            }
        }
    }
    if (candidate >= std.math.maxInt(i64)) {
        return fail(env.database, 13, "database or disk is full", .{});
    }
    return candidate + 1;
}

//
// Records a rowid in sqlite_sequence for an AUTOINCREMENT table, creating the sequence table
// when it stands absent, so the largest rowid ever used is remembered.
//
pub fn record_sequence_rowid(env: *const EvalEnv, table: *const Table, rowid: i64) Error!void {
    assert(table.name.len > 0);
    assert(env.database.page_size >= 512);
    var autoincrement = false;
    for (table.columns) |column| {
        if (column.autoincrement) {
            autoincrement = true;
        }
    }
    if (!autoincrement) {
        return;
    }
    const allocator = env.database.allocator;
    if (find_table(env.database, "main", "sqlite_sequence") == null) {
        try create_sequence_table(env.database);
    }
    const position = find_table(env.database, "main", "sqlite_sequence").?;
    const sequence_table = &env.database.tables.items[position];
    for (sequence_table.rows.items) |*row| {
        if (row.values.len >= 2 and row.values[0] == .text and
            std.ascii.eqlIgnoreCase(row.values[0].text, table.name))
        {
            const remembered = value_to_integer(row.values[1]) orelse 0;
            if (rowid > remembered) {
                value_deinit(allocator, row.values[1]);
                row.values[1] = .{ .integer = rowid };
            }
            return;
        }
    }
    const values = try allocator.alloc(Value, 2);
    values[0] = .{ .text = try allocator.dupe(u8, table.name) };
    values[1] = .{ .integer = rowid };
    const new_rowid = sequence_table.max_rowid + 1;
    try sequence_table.rows.append(allocator, .{
        .rowid = new_rowid,
        .values = values,
    });
    sequence_table.max_rowid = new_rowid;
}

//
// Creates the sqlite_sequence table an AUTOINCREMENT column needs, with the definition
// SQLite itself gives it.
//
pub fn create_sequence_table(database: *Database) Error!void {
    assert(database.page_size >= 512);
    assert(find_table(database, "main", "sqlite_sequence") == null);
    const allocator = database.allocator;
    const columns = try allocator.alloc(Column, 2);
    var filled: usize = 0;
    errdefer {
        for (columns[0..filled]) |*column| {
            column_deinit(allocator, column);
        }
        allocator.free(columns);
    }
    const names = [_][]const u8{ "name", "seq" };
    for (names) |name| {
        columns[filled] = .{
            .name = try allocator.dupe(u8, name),
            .type_name = null,
            .affinity = .blob,
            .not_null = false,
            .unique = false,
            .primary_key = 0,
            .autoincrement = false,
            .default_expr = null,
            .default_text = null,
            .collation = try allocator.dupe(u8, "BINARY"),
            .generated_expr = null,
            .generated_stored = false,
            .hidden = false,
        };
        filled += 1;
    }
    var table = Table{
        .name = try allocator.dupe(u8, "sqlite_sequence"),
        .schema_name = try allocator.dupe(u8, "main"),
        .sql = try allocator.dupe(u8, "CREATE TABLE sqlite_sequence(name,seq)"),
        .columns = columns,
        .checks = try allocator.alloc(Check, 0),
        .foreign_keys = try allocator.alloc(ForeignKey, 0),
        .rows = .empty,
        .without_rowid = false,
        .strict = false,
        .is_view = false,
        .view_select = null,
        .root_page = database.next_root_page,
        .max_rowid = 0,
    };
    database.next_root_page += 1;
    errdefer table_deinit(allocator, &table);
    try database.tables.append(allocator, table);
}

//
// The outcome of a data-changing statement: its returning relation, empty when it has no
// returning clause, and how many rows it changed.
//
pub const DmlOutcome = struct {
    relation: Relation,
    changes: i64,
};

//
// Resolves the target table of a data-changing statement to its index, giving the missing
// table error or the view error SQLite gives there.
//
pub fn resolve_target_table(
    env: *const EvalEnv,
    schema: ?[]const u8,
    name: []const u8,
) Error!usize {
    assert(name.len > 0);
    assert(env.database.page_size >= 512);
    const position = find_table(env.database, schema, name) orelse {
        if (schema) |schema_name| {
            return fail(env.database, 1, "no such table: {s}.{s}", .{ schema_name, name });
        }
        return fail(env.database, 1, "no such table: {s}", .{name});
    };
    const table = &env.database.tables.items[position];
    if (table.is_view) {
        return fail(
            env.database,
            1,
            "cannot modify {s} because it is a view",
            .{name},
        );
    }
    return position;
}

//
// Describes the returning columns of a data-changing statement against its target table,
// validating the expressions. Without a returning clause the relation has no columns.
//
pub fn describe_returning(
    env: *const EvalEnv,
    table: *const Table,
    qualifier: []const u8,
    returning: ?[]const ResultColumn,
) Error!Relation {
    assert(table.name.len > 0);
    assert(env.database.page_size >= 512);
    const allocator = env.database.allocator;
    if (returning == null) {
        return .{
            .cols = try allocator.alloc(RelCol, 0),
            .rows = .empty,
        };
    }
    const cols = try table_rel_cols(allocator, table, qualifier);
    var input = Relation{
        .cols = cols,
        .rows = .empty,
    };
    defer relation_deinit(allocator, &input);
    const expanded = try expand_result_items(env, input.cols, returning.?);
    defer allocator.free(expanded);
    for (expanded) |item| {
        if (item.expr) |expr| {
            try validate_expr(env, input.cols, null, expr, false);
        }
    }
    const output_cols = try expanded_output_cols(env, input.cols, null, expanded);
    return .{
        .cols = output_cols,
        .rows = .empty,
    };
}

//
// Evaluates returning columns for one changed row and returns the owned output values.
//
pub fn eval_returning_row(
    env: *const EvalEnv,
    table: *const Table,
    cols: []const RelCol,
    returning: []const ResultColumn,
    values: []const Value,
    rowid: i64,
) Error![]Value {
    assert(table.name.len > 0);
    assert(env.database.page_size >= 512);
    const allocator = env.database.allocator;
    const expanded = try expand_result_items(env, cols, returning);
    defer allocator.free(expanded);
    var row_values = try allocator.alloc(Value, cols.len);
    defer allocator.free(row_values);
    for (values, 0..) |value, position| {
        row_values[position] = value;
    }
    if (cols.len > values.len) {
        row_values[values.len] = .{ .integer = rowid };
    }
    const context = RowContext{
        .cols = cols,
        .values = row_values,
        .outer = null,
    };
    return project_row_values(env, expanded, &context, row_values);
}

//
// Maps the column list of an insert to table column indexes, with null for the rowid
// pseudo-column. Without a list the mapping is every non-generated column in order. The
// caller frees the list.
//
pub fn insert_column_mapping(
    env: *const EvalEnv,
    table: *const Table,
    insert: *const InsertStmt,
) Error![]?usize {
    assert(table.name.len > 0);
    assert(env.database.page_size >= 512);
    const allocator = env.database.allocator;
    if (insert.columns == null) {
        var mapping: std.ArrayList(?usize) = .empty;
        errdefer mapping.deinit(allocator);
        for (table.columns, 0..) |column, index| {
            if (column.generated_expr != null) {
                continue;
            }
            try mapping.append(allocator, index);
        }
        return mapping.toOwnedSlice(allocator);
    }
    const names = insert.columns.?;
    const mapping = try allocator.alloc(?usize, names.len);
    errdefer allocator.free(mapping);
    for (names, 0..) |name, position| {
        for (names[0..position]) |earlier| {
            if (std.ascii.eqlIgnoreCase(earlier, name)) {
                return fail(env.database, 1, "duplicate column name: {s}", .{name});
            }
        }
        if (table_column_index(table, name)) |index| {
            if (table.columns[index].generated_expr != null) {
                return fail(
                    env.database,
                    1,
                    "cannot INSERT into generated column \"{s}\"",
                    .{name},
                );
            }
            mapping[position] = index;
            continue;
        }
        if (is_rowid_name(name) and !table.without_rowid) {
            mapping[position] = null;
            continue;
        }
        return fail(env.database, 1, "table {s} has no column named {s}", .{
            table.name,
            name,
        });
    }
    return mapping;
}

//
// Validates an insert statement for preparation: the table, column list, source width and
// returning columns, without running it.
//
pub fn describe_insert(env: *const EvalEnv, insert: *const InsertStmt) Error!Relation {
    assert(insert.name.len > 0);
    assert(env.database.page_size >= 512);
    const allocator = env.database.allocator;
    const position = try resolve_target_table(env, insert.schema, insert.name);
    const table = &env.database.tables.items[position];
    const mapping = try insert_column_mapping(env, table, insert);
    defer allocator.free(mapping);
    switch (insert.source) {
        .values => |rows| {
            for (rows) |row| {
                if (row.len != mapping.len) {
                    return insert_width_error(env, table, mapping.len, row.len);
                }
                for (row) |expr| {
                    try validate_expr(env, &.{}, null, expr, false);
                }
            }
        },
        .select => |select| {
            var described = try describe_select(env, select, null);
            defer relation_deinit(allocator, &described);
            if (described.cols.len != mapping.len) {
                return insert_width_error(env, table, mapping.len, described.cols.len);
            }
        },
        .default_values => {},
    }
    var qualifier: []const u8 = table.name;
    if (insert.alias) |alias| {
        qualifier = alias;
    }
    return describe_returning(env, table, qualifier, insert.returning);
}

//
// Gives the error for an insert whose source width differs from its column count, in the
// words SQLite uses for both directions.
//
pub fn insert_width_error(
    env: *const EvalEnv,
    table: *const Table,
    column_count: usize,
    value_count: usize,
) Error {
    assert(table.name.len > 0);
    assert(env.database.page_size >= 512);
    return fail(
        env.database,
        1,
        "table {s} has {d} columns but {d} values were supplied",
        .{ table.name, column_count, value_count },
    );
}

//
// Executes an insert or replace statement: source rows materialise, each candidate row
// takes defaults, affinity and generated values, conflicts resolve by the statement mode or
// upsert clause, and returning rows collect. Foreign keys check after every row lands, so a
// row may reference itself or a later row of the same statement.
//
pub fn execute_insert(env: *const EvalEnv, insert: *const InsertStmt) Error!DmlOutcome {
    assert(insert.name.len > 0);
    assert(env.database.page_size >= 512);
    const allocator = env.database.allocator;
    const position = try resolve_target_table(env, insert.schema, insert.name);
    const mapping = try insert_column_mapping(env, &env.database.tables.items[position], insert);
    defer allocator.free(mapping);
    var source_rows: std.ArrayList([]Value) = .empty;
    defer {
        for (source_rows.items) |row| {
            values_deinit(allocator, row);
        }
        source_rows.deinit(allocator);
    }
    switch (insert.source) {
        .values => |rows| {
            for (rows) |row_exprs| {
                if (row_exprs.len != mapping.len) {
                    const table = &env.database.tables.items[position];
                    return insert_width_error(env, table, mapping.len, row_exprs.len);
                }
                const values = try allocator.alloc(Value, row_exprs.len);
                var filled: usize = 0;
                errdefer {
                    for (values[0..filled]) |value| {
                        value_deinit(allocator, value);
                    }
                    allocator.free(values);
                }
                for (row_exprs) |expr| {
                    try validate_expr(env, &.{}, null, expr, false);
                    values[filled] = try eval_expr(env, null, expr);
                    filled += 1;
                }
                try source_rows.append(allocator, values);
            }
        },
        .select => |select| {
            var relation = try execute_select(env, select, null);
            defer relation_deinit(allocator, &relation);
            if (relation.cols.len != mapping.len) {
                const table = &env.database.tables.items[position];
                return insert_width_error(env, table, mapping.len, relation.cols.len);
            }
            for (relation.rows.items) |row| {
                try source_rows.append(allocator, try values_clone(allocator, row));
            }
        },
        .default_values => {
            const values = try allocator.alloc(Value, 0);
            try source_rows.append(allocator, values);
        },
    }
    const table = &env.database.tables.items[position];
    var qualifier: []const u8 = table.name;
    if (insert.alias) |alias| {
        qualifier = alias;
    }
    const cols = try table_rel_cols(allocator, table, qualifier);
    var cols_relation = Relation{
        .cols = cols,
        .rows = .empty,
    };
    defer relation_deinit(allocator, &cols_relation);
    var outcome = DmlOutcome{
        .relation = try describe_returning(env, table, qualifier, insert.returning),
        .changes = 0,
    };
    errdefer relation_deinit(allocator, &outcome.relation);
    const constraints = try table_unique_constraints(env, table);
    defer unique_constraints_deinit(allocator, constraints);
    var inserted_rowids: std.ArrayList(i64) = .empty;
    defer inserted_rowids.deinit(allocator);
    for (source_rows.items) |source_row| {
        const changed = try insert_one_row(
            env,
            position,
            insert,
            mapping,
            source_row,
            cols,
            constraints,
            &outcome,
        );
        if (changed) |rowid| {
            try inserted_rowids.append(allocator, rowid);
            outcome.changes += 1;
        }
    }
    const final_table = &env.database.tables.items[position];
    for (final_table.rows.items) |row| {
        var inserted = false;
        for (inserted_rowids.items) |rowid| {
            if (row.rowid == rowid) {
                inserted = true;
            }
        }
        if (inserted or final_table.without_rowid) {
            if (final_table.without_rowid and inserted_rowids.items.len == 0) {
                continue;
            }
            try check_foreign_keys(env, final_table, row.values);
        }
    }
    return outcome;
}

//
// Inserts one source row under an insert statement and returns its rowid when a row landed
// or an upsert updated one, and null when the row was ignored or left unchanged. Returning
// rows append to the outcome.
//
pub fn insert_one_row(
    env: *const EvalEnv,
    table_position: usize,
    insert: *const InsertStmt,
    mapping: []const ?usize,
    source_row: []const Value,
    cols: []const RelCol,
    constraints: []const UniqueConstraint,
    outcome: *DmlOutcome,
) Error!?i64 {
    assert(insert.name.len > 0);
    assert(env.database.page_size >= 512);
    const allocator = env.database.allocator;
    const table = &env.database.tables.items[table_position];
    const provided = try allocator.alloc(ProvidedValue, table.columns.len);
    defer allocator.free(provided);
    for (provided) |*entry| {
        entry.* = .missing;
    }
    var rowid_provided: ?Value = null;
    for (mapping, 0..) |column_index, source_index| {
        if (source_index >= source_row.len) {
            continue;
        }
        if (column_index) |index| {
            provided[index] = .{ .value = source_row[source_index] };
        } else {
            rowid_provided = source_row[source_index];
        }
    }
    const values = try build_candidate_row(env, table, cols, provided);
    errdefer values_deinit(allocator, values);
    var rowid: i64 = 0;
    const ipk_index = table_ipk_index(table);
    if (!table.without_rowid) {
        var wanted: ?Value = rowid_provided;
        if (ipk_index) |index| {
            if (values[index] != .null) {
                wanted = values[index];
            }
        }
        if (wanted) |wanted_value| {
            if (wanted_value == .null) {
                rowid = try next_rowid_for_table(env, table);
            } else {
                const converted = try apply_affinity(
                    allocator,
                    try value_clone(allocator, wanted_value),
                    .integer,
                );
                defer value_deinit(allocator, converted);
                if (converted != .integer) {
                    return fail(env.database, 20, "datatype mismatch", .{});
                }
                rowid = converted.integer;
            }
        } else {
            rowid = try next_rowid_for_table(env, table);
        }
        if (ipk_index) |index| {
            value_deinit(allocator, values[index]);
            values[index] = .{ .integer = rowid };
        }
    }
    try check_strict_types(env, table, values);
    try check_not_null(env, table, values);
    try check_check_constraints(env, table, cols, values, rowid);
    var conflicts: std.ArrayList(ConflictHit) = .empty;
    defer conflicts.deinit(allocator);
    if (!table.without_rowid) {
        for (table.rows.items, 0..) |row, row_index| {
            if (row.rowid == rowid) {
                try conflicts.append(allocator, .{
                    .constraint_index = null,
                    .row_index = row_index,
                });
                break;
            }
        }
    }
    for (constraints, 0..) |*constraint, constraint_index| {
        const key = (try unique_key_values(
            env,
            table,
            cols,
            constraint,
            values,
            rowid,
        )) orelse continue;
        defer values_deinit(allocator, key);
        if (try find_unique_conflict(env, table, cols, constraint, key, null)) |row_index| {
            try conflicts.append(allocator, .{
                .constraint_index = constraint_index,
                .row_index = row_index,
            });
        }
    }
    if (conflicts.items.len > 0) {
        if (insert.upsert) |*upsert| {
            const handled = try handle_upsert_conflict(
                env,
                table_position,
                insert,
                upsert,
                cols,
                constraints,
                conflicts.items,
                values,
                rowid,
                outcome,
            );
            values_deinit(allocator, values);
            return handled;
        }
        switch (insert.conflict) {
            .ignore => {
                values_deinit(allocator, values);
                return null;
            },
            .replace => {
                var removed_indexes: std.ArrayList(usize) = .empty;
                defer removed_indexes.deinit(allocator);
                for (conflicts.items) |hit| {
                    var already = false;
                    for (removed_indexes.items) |removed| {
                        if (removed == hit.row_index) {
                            already = true;
                        }
                    }
                    if (!already) {
                        try removed_indexes.append(allocator, hit.row_index);
                    }
                }
                std.mem.sort(usize, removed_indexes.items, {}, std.sort.desc(usize));
                for (removed_indexes.items) |row_index| {
                    const old_values = try values_clone(
                        allocator,
                        table.rows.items[row_index].values,
                    );
                    defer values_deinit(allocator, old_values);
                    try foreign_key_parent_delete(env, table, old_values, 0);
                    var removed = table.rows.orderedRemove(row_index);
                    row_deinit(allocator, &removed);
                }
            },
            .abort, .fail, .rollback => {
                const hit = conflicts.items[0];
                if (hit.constraint_index) |constraint_index| {
                    return unique_conflict_error(env, table, &constraints[constraint_index]);
                }
                if (ipk_index) |index| {
                    return fail(env.database, 1555, "UNIQUE constraint failed: {s}.{s}", .{
                        table.name,
                        table.columns[index].name,
                    });
                }
                return fail(env.database, 2579, "UNIQUE constraint failed: {s}.rowid", .{
                    table.name,
                });
            },
        }
    }
    try table.rows.append(allocator, .{
        .rowid = rowid,
        .values = values,
    });
    if (rowid > table.max_rowid) {
        table.max_rowid = rowid;
    }
    if (!table.without_rowid) {
        env.database.last_rowid = rowid;
        try record_sequence_rowid(env, table, rowid);
    }
    if (insert.returning) |returning| {
        const row = try eval_returning_row(env, table, cols, returning, values, rowid);
        try outcome.relation.rows.append(allocator, row);
    }
    return rowid;
}

//
// One unique conflict a candidate row hit: the constraint it broke, with null for the rowid
// itself, and the stored row it collided with.
//
pub const ConflictHit = struct {
    constraint_index: ?usize,
    row_index: usize,
};

//
// Handles an insert conflict under an upsert clause: DO NOTHING skips the row and DO UPDATE
// rewrites the conflicting row from the assignments, reading the candidate through the
// excluded qualifier. A conflict outside the arbiter target is the usual unique error.
//
pub fn handle_upsert_conflict(
    env: *const EvalEnv,
    table_position: usize,
    insert: *const InsertStmt,
    upsert: *const Upsert,
    cols: []const RelCol,
    constraints: []const UniqueConstraint,
    conflicts: []const ConflictHit,
    candidate_values: []const Value,
    candidate_rowid: i64,
    outcome: *DmlOutcome,
) Error!?i64 {
    assert(insert.name.len > 0);
    assert(env.database.page_size >= 512);
    const allocator = env.database.allocator;
    const table = &env.database.tables.items[table_position];
    var arbiter_hit: ?ConflictHit = null;
    if (upsert.target) |target| {
        for (conflicts) |hit| {
            if (hit.constraint_index) |constraint_index| {
                if (constraint_matches_target(table, &constraints[constraint_index], target)) {
                    arbiter_hit = hit;
                }
            } else {
                if (target.len == 1 and is_rowid_name(target[0])) {
                    arbiter_hit = hit;
                }
                if (table_ipk_index(table)) |ipk_index| {
                    if (target.len == 1 and
                        std.ascii.eqlIgnoreCase(target[0], table.columns[ipk_index].name))
                    {
                        arbiter_hit = hit;
                    }
                }
            }
        }
        if (arbiter_hit == null) {
            var any_match = false;
            for (constraints) |*constraint| {
                if (constraint_matches_target(table, constraint, target)) {
                    any_match = true;
                }
            }
            if (!any_match) {
                return fail(
                    env.database,
                    1,
                    "ON CONFLICT clause does not match any PRIMARY KEY or index",
                    .{},
                );
            }
            const hit = conflicts[0];
            if (hit.constraint_index) |constraint_index| {
                return unique_conflict_error(env, table, &constraints[constraint_index]);
            }
            return fail(env.database, 2579, "UNIQUE constraint failed: {s}.rowid", .{table.name});
        }
    } else {
        if (upsert.update) {
            return fail(env.database, 1, "ON CONFLICT DO UPDATE requires a conflict target", .{});
        }
        return null;
    }
    const hit = arbiter_hit.?;
    if (!upsert.update) {
        return null;
    }
    const row_index = hit.row_index;
    const old_rowid = table.rows.items[row_index].rowid;
    const new_values = try values_clone(allocator, table.rows.items[row_index].values);
    errdefer values_deinit(allocator, new_values);
    var combined_cols: std.ArrayList(RelCol) = .empty;
    defer {
        rel_cols_list_deinit(allocator, &combined_cols);
    }
    for (cols) |column| {
        try combined_cols.append(allocator, try rel_col_clone(allocator, &column));
    }
    for (table.columns) |column| {
        try combined_cols.append(allocator, .{
            .qualifier = try allocator.dupe(u8, "excluded"),
            .name = try allocator.dupe(u8, column.name),
            .table_name = try allocator.dupe(u8, table.name),
            .column_name = try allocator.dupe(u8, column.name),
            .database_name = try allocator.dupe(u8, table.schema_name),
            .type_name = try dupe_optional(allocator, column.type_name),
            .affinity = column.affinity,
            .collation = try allocator.dupe(u8, column.collation),
            .hidden = false,
            .qualified_only = true,
        });
    }
    if (!table.without_rowid) {
        try combined_cols.append(allocator, .{
            .qualifier = try allocator.dupe(u8, "excluded"),
            .name = try allocator.dupe(u8, "rowid"),
            .table_name = try allocator.dupe(u8, table.name),
            .column_name = try allocator.dupe(u8, "rowid"),
            .database_name = try allocator.dupe(u8, table.schema_name),
            .type_name = null,
            .affinity = .integer,
            .collation = try allocator.dupe(u8, "BINARY"),
            .hidden = true,
            .qualified_only = true,
        });
    }
    const combined_values = try allocator.alloc(Value, combined_cols.items.len);
    defer allocator.free(combined_values);
    var position: usize = 0;
    for (table.rows.items[row_index].values) |value| {
        combined_values[position] = value;
        position += 1;
    }
    if (cols.len > table.columns.len) {
        combined_values[position] = .{ .integer = old_rowid };
        position += 1;
    }
    for (candidate_values) |value| {
        combined_values[position] = value;
        position += 1;
    }
    if (!table.without_rowid) {
        combined_values[position] = .{ .integer = candidate_rowid };
        position += 1;
    }
    const context = RowContext{
        .cols = combined_cols.items,
        .values = combined_values,
        .outer = null,
    };
    if (upsert.where_expr) |where_expr| {
        try validate_expr(env, combined_cols.items, null, where_expr, false);
        const condition = try eval_expr(env, &context, where_expr);
        const truth = value_truth(condition);
        value_deinit(allocator, condition);
        if (truth == null or !truth.?) {
            values_deinit(allocator, new_values);
            return null;
        }
    }
    for (upsert.sets) |set_clause| {
        try validate_expr(env, combined_cols.items, null, set_clause.expr, false);
        const value = try eval_expr(env, &context, set_clause.expr);
        if (table_column_index(table, set_clause.column)) |column_index| {
            if (table.columns[column_index].generated_expr != null) {
                value_deinit(allocator, value);
                return fail(
                    env.database,
                    1,
                    "cannot UPDATE generated column \"{s}\"",
                    .{set_clause.column},
                );
            }
            const converted = try apply_affinity(
                allocator,
                value,
                table.columns[column_index].affinity,
            );
            value_deinit(allocator, new_values[column_index]);
            new_values[column_index] = converted;
        } else {
            value_deinit(allocator, value);
            return fail(env.database, 1, "no such column: {s}", .{set_clause.column});
        }
    }
    var row_values = try allocator.alloc(Value, cols.len);
    defer allocator.free(row_values);
    for (new_values, 0..) |value, value_position| {
        row_values[value_position] = value;
    }
    if (cols.len > new_values.len) {
        row_values[new_values.len] = .{ .integer = old_rowid };
    }
    try compute_generated_columns(env, table, cols, row_values);
    for (new_values, 0..) |_, value_position| {
        new_values[value_position] = row_values[value_position];
    }
    try check_strict_types(env, table, new_values);
    try check_not_null(env, table, new_values);
    try check_check_constraints(env, table, cols, new_values, old_rowid);
    for (constraints) |*constraint| {
        const key = (try unique_key_values(
            env,
            table,
            cols,
            constraint,
            new_values,
            old_rowid,
        )) orelse continue;
        defer values_deinit(allocator, key);
        if (try find_unique_conflict(env, table, cols, constraint, key, row_index)) |_| {
            return unique_conflict_error(env, table, constraint);
        }
    }
    const old_values = try values_clone(allocator, table.rows.items[row_index].values);
    defer values_deinit(allocator, old_values);
    values_deinit(allocator, table.rows.items[row_index].values);
    table.rows.items[row_index].values = new_values;
    try check_foreign_keys(env, table, new_values);
    try foreign_key_parent_update(env, table, old_values, new_values, 0);
    if (insert.returning) |returning| {
        const row = try eval_returning_row(env, table, cols, returning, new_values, old_rowid);
        try outcome.relation.rows.append(allocator, row);
    }
    return old_rowid;
}

//
// Returns whether a unique constraint covers exactly the columns an upsert target names.
//
pub fn constraint_matches_target(
    table: *const Table,
    constraint: *const UniqueConstraint,
    target: []const []const u8,
) bool {
    assert(table.name.len > 0);
    assert(target.len > 0);
    if (constraint.index) |index| {
        if (index.columns.len != target.len) {
            return false;
        }
        for (index.columns, 0..) |column, position| {
            if (column.name == null) {
                return false;
            }
            if (!std.ascii.eqlIgnoreCase(column.name.?, target[position])) {
                return false;
            }
        }
        return true;
    }
    if (constraint.columns.len != target.len) {
        return false;
    }
    for (constraint.columns, 0..) |column_index, position| {
        if (!std.ascii.eqlIgnoreCase(table.columns[column_index].name, target[position])) {
            return false;
        }
    }
    return true;
}

//
// Validates an update statement for preparation and describes its returning columns.
//
pub fn describe_update(env: *const EvalEnv, update: *const UpdateStmt) Error!Relation {
    assert(update.name.len > 0);
    assert(env.database.page_size >= 512);
    const allocator = env.database.allocator;
    const position = try resolve_target_table(env, update.schema, update.name);
    const table = &env.database.tables.items[position];
    var qualifier: []const u8 = table.name;
    if (update.alias) |alias| {
        qualifier = alias;
    }
    const cols = try table_rel_cols(allocator, table, qualifier);
    var input = Relation{
        .cols = cols,
        .rows = .empty,
    };
    defer relation_deinit(allocator, &input);
    if (update.from) |from| {
        var from_relation = try build_from_relation(env, from, null, false);
        defer relation_deinit(allocator, &from_relation);
        var combined_cols: std.ArrayList(RelCol) = .empty;
        defer {
            rel_cols_list_deinit(allocator, &combined_cols);
        }
        for (input.cols) |column| {
            try combined_cols.append(allocator, try rel_col_clone(allocator, &column));
        }
        for (from_relation.cols) |column| {
            try combined_cols.append(allocator, try rel_col_clone(allocator, &column));
        }
        try validate_update_parts(env, table, combined_cols.items, update);
    } else {
        try validate_update_parts(env, table, input.cols, update);
    }
    return describe_returning(env, table, qualifier, update.returning);
}

//
// Validates the assignments, condition and ordering of an update against the columns they
// read, and the assignment targets against the table.
//
pub fn validate_update_parts(
    env: *const EvalEnv,
    table: *const Table,
    cols: []const RelCol,
    update: *const UpdateStmt,
) Error!void {
    assert(table.name.len > 0);
    assert(env.database.page_size >= 512);
    for (update.sets) |set_clause| {
        if (table_column_index(table, set_clause.column)) |index| {
            if (table.columns[index].generated_expr != null) {
                return fail(
                    env.database,
                    1,
                    "cannot UPDATE generated column \"{s}\"",
                    .{set_clause.column},
                );
            }
        } else {
            if (!is_rowid_name(set_clause.column) or table.without_rowid) {
                return fail(env.database, 1, "no such column: {s}", .{set_clause.column});
            }
        }
        try validate_expr(env, cols, null, set_clause.expr, false);
    }
    if (update.where_expr) |where_expr| {
        try validate_expr(env, cols, null, where_expr, false);
    }
    for (update.order_by) |term| {
        try validate_expr(env, cols, null, term.expr, false);
    }
    if (update.limit) |limit| {
        try validate_expr(env, &.{}, null, limit, false);
    }
    if (update.offset) |offset| {
        try validate_expr(env, &.{}, null, offset, false);
    }
}

//
// One update or delete candidate: the target row index and the combined row values its
// expressions read, with order keys beside them.
//
pub const DmlCandidate = struct {
    row_index: usize,
    values: []Value,
    keys: []Value,
};

//
// Frees data-changing candidates and their values.
//
pub fn dml_candidates_deinit(allocator: std.mem.Allocator, candidates: []DmlCandidate) void {
    assert(candidates.len < 10000000);
    assert(@sizeOf(DmlCandidate) > 0);
    for (candidates) |candidate| {
        values_deinit(allocator, candidate.values);
        values_deinit(allocator, candidate.keys);
    }
    allocator.free(candidates);
}

//
// Executes an update statement: candidate rows gather through the optional from clause and
// condition, order and limit narrow them, and each assignment set applies with constraint
// checks under the conflict mode.
//
pub fn execute_update(env: *const EvalEnv, update: *const UpdateStmt) Error!DmlOutcome {
    assert(update.name.len > 0);
    assert(env.database.page_size >= 512);
    const allocator = env.database.allocator;
    const position = try resolve_target_table(env, update.schema, update.name);
    const table = &env.database.tables.items[position];
    var qualifier: []const u8 = table.name;
    if (update.alias) |alias| {
        qualifier = alias;
    }
    var input = try build_table_relation(env, table, qualifier, true);
    defer relation_deinit(allocator, &input);
    var combined_cols: std.ArrayList(RelCol) = .empty;
    defer {
        rel_cols_list_deinit(allocator, &combined_cols);
    }
    for (input.cols) |column| {
        try combined_cols.append(allocator, try rel_col_clone(allocator, &column));
    }
    var from_relation: ?Relation = null;
    defer if (from_relation) |*relation| relation_deinit(allocator, relation);
    if (update.from) |from| {
        from_relation = try build_from_relation(env, from, null, true);
        for (from_relation.?.cols) |column| {
            try combined_cols.append(allocator, try rel_col_clone(allocator, &column));
        }
    }
    try validate_update_parts(env, table, combined_cols.items, update);
    var candidates: std.ArrayList(DmlCandidate) = .empty;
    defer {
        for (candidates.items) |candidate| {
            values_deinit(allocator, candidate.values);
            values_deinit(allocator, candidate.keys);
        }
        candidates.deinit(allocator);
    }
    const stored_order = try table_row_order(allocator, table);
    defer allocator.free(stored_order);
    for (input.rows.items, stored_order) |row, row_index| {
        if (from_relation) |relation| {
            for (relation.rows.items) |from_row| {
                const combined = try allocator.alloc(Value, combined_cols.items.len);
                var filled: usize = 0;
                errdefer {
                    for (combined[0..filled]) |value| {
                        value_deinit(allocator, value);
                    }
                    allocator.free(combined);
                }
                for (row) |value| {
                    combined[filled] = try value_clone(allocator, value);
                    filled += 1;
                }
                for (from_row) |value| {
                    combined[filled] = try value_clone(allocator, value);
                    filled += 1;
                }
                try append_dml_candidate(
                    env,
                    combined_cols.items,
                    update.where_expr,
                    update.order_by,
                    row_index,
                    combined,
                    &candidates,
                );
            }
        } else {
            const combined = try values_clone(allocator, row);
            try append_dml_candidate(
                env,
                combined_cols.items,
                update.where_expr,
                update.order_by,
                row_index,
                combined,
                &candidates,
            );
        }
    }
    try order_dml_candidates(env, combined_cols.items, update.order_by, &candidates);
    try limit_dml_candidates(env, update.limit, update.offset, &candidates);
    var outcome = DmlOutcome{
        .relation = try describe_returning(env, table, qualifier, update.returning),
        .changes = 0,
    };
    errdefer relation_deinit(allocator, &outcome.relation);
    const table_cols = try table_rel_cols(allocator, table, qualifier);
    var table_cols_relation = Relation{
        .cols = table_cols,
        .rows = .empty,
    };
    defer relation_deinit(allocator, &table_cols_relation);
    const constraints = try table_unique_constraints(env, table);
    defer unique_constraints_deinit(allocator, constraints);
    for (candidates.items) |candidate| {
        const changed = try update_one_row(
            env,
            position,
            update,
            combined_cols.items,
            table_cols,
            constraints,
            candidate,
            &outcome,
        );
        if (changed) {
            outcome.changes += 1;
        }
    }
    return outcome;
}

//
// Appends a candidate row when the condition holds for it, evaluating its order keys. The
// combined values pass to the candidate or free here when the condition fails.
//
pub fn append_dml_candidate(
    env: *const EvalEnv,
    cols: []const RelCol,
    where_expr: ?*const Expr,
    order_by: []const OrderTerm,
    row_index: usize,
    combined: []Value,
    candidates: *std.ArrayList(DmlCandidate),
) Error!void {
    assert(env.database.page_size >= 512);
    assert(combined.len == cols.len);
    const allocator = env.database.allocator;
    errdefer values_deinit(allocator, combined);
    const context = RowContext{
        .cols = cols,
        .values = combined,
        .outer = null,
    };
    if (where_expr) |condition_expr| {
        const condition = try eval_expr(env, &context, condition_expr);
        const truth = value_truth(condition);
        value_deinit(allocator, condition);
        if (truth == null or !truth.?) {
            values_deinit(allocator, combined);
            return;
        }
    }
    const keys = try allocator.alloc(Value, order_by.len);
    var filled: usize = 0;
    errdefer {
        for (keys[0..filled]) |key| {
            value_deinit(allocator, key);
        }
        allocator.free(keys);
    }
    for (order_by) |term| {
        keys[filled] = try eval_expr(env, &context, term.expr);
        filled += 1;
    }
    try candidates.append(allocator, .{
        .row_index = row_index,
        .values = combined,
        .keys = keys,
    });
}

//
// Orders data-changing candidates by their keys under the order terms.
//
pub fn order_dml_candidates(
    env: *const EvalEnv,
    cols: []const RelCol,
    order_by: []const OrderTerm,
    candidates: *std.ArrayList(DmlCandidate),
) Error!void {
    assert(env.database.page_size >= 512);
    assert(@sizeOf(DmlCandidate) > 0);
    if (order_by.len == 0 or candidates.items.len < 2) {
        return;
    }
    const allocator = env.database.allocator;
    const collations = try order_term_collations(allocator, cols, null, order_by);
    defer allocator.free(collations);
    var projected: std.ArrayList(ProjectedRow) = .empty;
    defer projected.deinit(allocator);
    for (candidates.items) |candidate| {
        try projected.append(allocator, .{
            .values = candidate.values,
            .keys = candidate.keys,
        });
    }
    sort_projected_rows(projected.items, order_by, collations);
    const order = try allocator.alloc(usize, candidates.items.len);
    defer allocator.free(order);
    for (projected.items, 0..) |row, position| {
        for (candidates.items, 0..) |candidate, index| {
            if (candidate.values.ptr == row.values.ptr) {
                order[position] = index;
            }
        }
    }
    const sorted = try allocator.alloc(DmlCandidate, candidates.items.len);
    defer allocator.free(sorted);
    for (order, 0..) |source_index, position| {
        sorted[position] = candidates.items[source_index];
    }
    @memcpy(candidates.items, sorted);
}

//
// Applies limit and offset to data-changing candidates in place.
//
pub fn limit_dml_candidates(
    env: *const EvalEnv,
    limit: ?*const Expr,
    offset: ?*const Expr,
    candidates: *std.ArrayList(DmlCandidate),
) Error!void {
    assert(env.database.page_size >= 512);
    assert(@sizeOf(DmlCandidate) > 0);
    const allocator = env.database.allocator;
    var skip: usize = 0;
    if (try eval_limit_value(env, null, offset)) |offset_value| {
        if (offset_value > 0) {
            skip = @intCast(offset_value);
        }
    }
    var take: ?usize = null;
    if (try eval_limit_value(env, null, limit)) |limit_value| {
        if (limit_value >= 0) {
            take = @intCast(limit_value);
        }
    }
    var kept: std.ArrayList(DmlCandidate) = .empty;
    errdefer kept.deinit(allocator);
    for (candidates.items, 0..) |candidate, index| {
        var keep = index >= skip;
        if (take) |count| {
            keep = keep and index < skip + count;
        }
        if (keep) {
            try kept.append(allocator, candidate);
        } else {
            values_deinit(allocator, candidate.values);
            values_deinit(allocator, candidate.keys);
        }
    }
    candidates.deinit(allocator);
    candidates.* = kept;
}

//
// Applies an update to one candidate row and returns whether it changed. Assignments read
// the combined candidate row; the stored row rewrites only after every constraint passes
// under the conflict mode.
//
pub fn update_one_row(
    env: *const EvalEnv,
    table_position: usize,
    update: *const UpdateStmt,
    combined_cols: []const RelCol,
    table_cols: []const RelCol,
    constraints: []const UniqueConstraint,
    candidate: DmlCandidate,
    outcome: *DmlOutcome,
) Error!bool {
    assert(update.name.len > 0);
    assert(env.database.page_size >= 512);
    const allocator = env.database.allocator;
    const table = &env.database.tables.items[table_position];
    if (candidate.row_index >= table.rows.items.len) {
        return false;
    }
    const context = RowContext{
        .cols = combined_cols,
        .values = candidate.values,
        .outer = null,
    };
    const new_values = try values_clone(allocator, table.rows.items[candidate.row_index].values);
    errdefer values_deinit(allocator, new_values);
    var new_rowid = table.rows.items[candidate.row_index].rowid;
    for (update.sets) |set_clause| {
        const value = try eval_expr(env, &context, set_clause.expr);
        if (table_column_index(table, set_clause.column)) |column_index| {
            const converted = try apply_affinity(
                allocator,
                value,
                table.columns[column_index].affinity,
            );
            value_deinit(allocator, new_values[column_index]);
            new_values[column_index] = converted;
            if (table_ipk_index(table)) |ipk_index| {
                if (ipk_index == column_index) {
                    if (converted == .null) {
                        return fail(env.database, 20, "datatype mismatch", .{});
                    }
                    const rowid_value = try apply_affinity(
                        allocator,
                        try value_clone(allocator, converted),
                        .integer,
                    );
                    defer value_deinit(allocator, rowid_value);
                    if (rowid_value != .integer) {
                        return fail(env.database, 20, "datatype mismatch", .{});
                    }
                    new_rowid = rowid_value.integer;
                    value_deinit(allocator, new_values[column_index]);
                    new_values[column_index] = .{ .integer = new_rowid };
                }
            }
        } else {
            const converted = try apply_affinity(allocator, value, .integer);
            defer value_deinit(allocator, converted);
            if (converted != .integer) {
                return fail(env.database, 20, "datatype mismatch", .{});
            }
            new_rowid = converted.integer;
            if (table_ipk_index(table)) |ipk_index| {
                value_deinit(allocator, new_values[ipk_index]);
                new_values[ipk_index] = .{ .integer = new_rowid };
            }
        }
    }
    var row_values = try allocator.alloc(Value, table_cols.len);
    defer allocator.free(row_values);
    for (new_values, 0..) |value, position| {
        row_values[position] = value;
    }
    if (table_cols.len > new_values.len) {
        row_values[new_values.len] = .{ .integer = new_rowid };
    }
    try compute_generated_columns(env, table, table_cols, row_values);
    for (new_values, 0..) |_, position| {
        new_values[position] = row_values[position];
    }
    try check_strict_types(env, table, new_values);
    const not_null_result = check_not_null(env, table, new_values);
    if (not_null_result) |_| {} else |err| {
        if (update.conflict == .ignore) {
            values_deinit(allocator, new_values);
            return false;
        }
        return err;
    }
    const check_result = check_check_constraints(env, table, table_cols, new_values, new_rowid);
    if (check_result) |_| {} else |err| {
        if (update.conflict == .ignore) {
            values_deinit(allocator, new_values);
            return false;
        }
        return err;
    }
    var conflict_rows: std.ArrayList(usize) = .empty;
    defer conflict_rows.deinit(allocator);
    var first_constraint: ?usize = null;
    if (!table.without_rowid and new_rowid != table.rows.items[candidate.row_index].rowid) {
        for (table.rows.items, 0..) |row, row_index| {
            if (row_index != candidate.row_index and row.rowid == new_rowid) {
                try conflict_rows.append(allocator, row_index);
            }
        }
    }
    for (constraints, 0..) |*constraint, constraint_index| {
        const key = (try unique_key_values(
            env,
            table,
            table_cols,
            constraint,
            new_values,
            new_rowid,
        )) orelse continue;
        defer values_deinit(allocator, key);
        if (try find_unique_conflict(
            env,
            table,
            table_cols,
            constraint,
            key,
            candidate.row_index,
        )) |row_index| {
            if (first_constraint == null) {
                first_constraint = constraint_index;
            }
            var already = false;
            for (conflict_rows.items) |existing| {
                if (existing == row_index) {
                    already = true;
                }
            }
            if (!already) {
                try conflict_rows.append(allocator, row_index);
            }
        }
    }
    if (conflict_rows.items.len > 0) {
        switch (update.conflict) {
            .ignore => {
                values_deinit(allocator, new_values);
                return false;
            },
            .replace => {
                std.mem.sort(usize, conflict_rows.items, {}, std.sort.desc(usize));
                for (conflict_rows.items) |row_index| {
                    const old_values = try values_clone(
                        allocator,
                        table.rows.items[row_index].values,
                    );
                    defer values_deinit(allocator, old_values);
                    try foreign_key_parent_delete(env, table, old_values, 0);
                    var removed = table.rows.orderedRemove(row_index);
                    row_deinit(allocator, &removed);
                }
            },
            .abort, .fail, .rollback => {
                if (first_constraint) |constraint_index| {
                    return unique_conflict_error(env, table, &constraints[constraint_index]);
                }
                return fail(env.database, 2579, "UNIQUE constraint failed: {s}.rowid", .{
                    table.name,
                });
            },
        }
    }
    var target_index = candidate.row_index;
    if (update.conflict == .replace) {
        for (conflict_rows.items) |row_index| {
            if (row_index < target_index) {
                target_index -= 1;
            }
        }
    }
    const old_values = try values_clone(allocator, table.rows.items[target_index].values);
    defer values_deinit(allocator, old_values);
    values_deinit(allocator, table.rows.items[target_index].values);
    table.rows.items[target_index].values = new_values;
    table.rows.items[target_index].rowid = new_rowid;
    if (new_rowid > table.max_rowid) {
        table.max_rowid = new_rowid;
    }
    try check_foreign_keys(env, table, new_values);
    try foreign_key_parent_update(env, table, old_values, new_values, 0);
    if (update.returning) |returning| {
        const row = try eval_returning_row(
            env,
            table,
            table_cols,
            returning,
            new_values,
            new_rowid,
        );
        try outcome.relation.rows.append(allocator, row);
    }
    return true;
}

//
// Validates a delete statement for preparation and describes its returning columns.
//
pub fn describe_delete(env: *const EvalEnv, delete: *const DeleteStmt) Error!Relation {
    assert(delete.name.len > 0);
    assert(env.database.page_size >= 512);
    const allocator = env.database.allocator;
    const position = try resolve_target_table(env, delete.schema, delete.name);
    const table = &env.database.tables.items[position];
    var qualifier: []const u8 = table.name;
    if (delete.alias) |alias| {
        qualifier = alias;
    }
    const cols = try table_rel_cols(allocator, table, qualifier);
    var input = Relation{
        .cols = cols,
        .rows = .empty,
    };
    defer relation_deinit(allocator, &input);
    if (delete.where_expr) |where_expr| {
        try validate_expr(env, input.cols, null, where_expr, false);
    }
    for (delete.order_by) |term| {
        try validate_expr(env, input.cols, null, term.expr, false);
    }
    if (delete.limit) |limit| {
        try validate_expr(env, &.{}, null, limit, false);
    }
    if (delete.offset) |offset| {
        try validate_expr(env, &.{}, null, offset, false);
    }
    return describe_returning(env, table, qualifier, delete.returning);
}

//
// Executes a delete statement: matching rows gather, returning rows read from them, foreign
// key actions run, and the rows remove from the table.
//
pub fn execute_delete(env: *const EvalEnv, delete: *const DeleteStmt) Error!DmlOutcome {
    assert(delete.name.len > 0);
    assert(env.database.page_size >= 512);
    const allocator = env.database.allocator;
    const position = try resolve_target_table(env, delete.schema, delete.name);
    const table = &env.database.tables.items[position];
    var qualifier: []const u8 = table.name;
    if (delete.alias) |alias| {
        qualifier = alias;
    }
    var input = try build_table_relation(env, table, qualifier, true);
    defer relation_deinit(allocator, &input);
    if (delete.where_expr) |where_expr| {
        try validate_expr(env, input.cols, null, where_expr, false);
    }
    for (delete.order_by) |term| {
        try validate_expr(env, input.cols, null, term.expr, false);
    }
    var candidates: std.ArrayList(DmlCandidate) = .empty;
    defer {
        for (candidates.items) |candidate| {
            values_deinit(allocator, candidate.values);
            values_deinit(allocator, candidate.keys);
        }
        candidates.deinit(allocator);
    }
    const stored_order = try table_row_order(allocator, table);
    defer allocator.free(stored_order);
    for (input.rows.items, stored_order) |row, row_index| {
        const combined = try values_clone(allocator, row);
        try append_dml_candidate(
            env,
            input.cols,
            delete.where_expr,
            delete.order_by,
            row_index,
            combined,
            &candidates,
        );
    }
    try order_dml_candidates(env, input.cols, delete.order_by, &candidates);
    try limit_dml_candidates(env, delete.limit, delete.offset, &candidates);
    var outcome = DmlOutcome{
        .relation = try describe_returning(env, table, qualifier, delete.returning),
        .changes = 0,
    };
    errdefer relation_deinit(allocator, &outcome.relation);
    const table_cols = try table_rel_cols(allocator, table, qualifier);
    var table_cols_relation = Relation{
        .cols = table_cols,
        .rows = .empty,
    };
    defer relation_deinit(allocator, &table_cols_relation);
    for (candidates.items) |candidate| {
        if (delete.returning) |returning| {
            const stored = &table.rows.items[candidate.row_index];
            const row = try eval_returning_row(
                env,
                table,
                table_cols,
                returning,
                stored.values,
                stored.rowid,
            );
            try outcome.relation.rows.append(allocator, row);
        }
    }
    var remove_indexes: std.ArrayList(usize) = .empty;
    defer remove_indexes.deinit(allocator);
    for (candidates.items) |candidate| {
        try remove_indexes.append(allocator, candidate.row_index);
    }
    std.mem.sort(usize, remove_indexes.items, {}, std.sort.desc(usize));
    for (remove_indexes.items) |row_index| {
        if (row_index >= table.rows.items.len) {
            continue;
        }
        const old_values = try values_clone(allocator, table.rows.items[row_index].values);
        defer values_deinit(allocator, old_values);
        try foreign_key_parent_delete(env, table, old_values, 0);
        var removed = table.rows.orderedRemove(row_index);
        row_deinit(allocator, &removed);
        outcome.changes += 1;
    }
    if (table.rows.items.len == 0) {
        table.max_rowid = 0;
    }
    return outcome;
}

//
// Validates a table definition before it enters the schema: duplicate columns, reserved
// names, primary key sanity, autoincrement placement, WITHOUT ROWID and STRICT rules and
// constant defaults. The internal sequence table bypasses this by construction.
//
pub fn validate_create_table(env: *const EvalEnv, table: *const Table) Error!void {
    assert(table.name.len > 0);
    assert(env.database.page_size >= 512);
    const database = env.database;
    if (starts_with_ignore_case(table.name, "sqlite_")) {
        return fail(database, 1, "object name reserved for internal use: {s}", .{table.name});
    }
    if (table.columns.len == 0) {
        return fail(database, 1, "near \")\": syntax error", .{});
    }
    for (table.columns, 0..) |column, index| {
        for (table.columns[0..index]) |earlier| {
            if (std.ascii.eqlIgnoreCase(earlier.name, column.name)) {
                return fail(database, 1, "duplicate column name: {s}", .{column.name});
            }
        }
        if (!is_known_collation(column.collation)) {
            return fail(database, 1, "no such collation sequence: {s}", .{column.collation});
        }
        if (column.autoincrement) {
            const ipk = table_ipk_index(table);
            if (ipk == null or ipk.? != index) {
                return fail(
                    database,
                    1,
                    "AUTOINCREMENT is only allowed on an INTEGER PRIMARY KEY",
                    .{},
                );
            }
        }
        if (column.generated_expr != null and column.primary_key > 0) {
            return fail(database, 1, "generated column cannot be part of the primary key", .{});
        }
        if (table.strict) {
            const type_name = column.type_name orelse {
                return fail(database, 1, "missing datatype for {s}.{s}", .{
                    table.name,
                    column.name,
                });
            };
            const allowed = [_][]const u8{ "INT", "INTEGER", "REAL", "TEXT", "BLOB", "ANY" };
            var known = false;
            for (allowed) |candidate| {
                if (std.ascii.eqlIgnoreCase(type_name, candidate)) {
                    known = true;
                }
            }
            if (!known) {
                return fail(database, 1, "unknown datatype for {s}.{s}: \"{s}\"", .{
                    table.name,
                    column.name,
                    type_name,
                });
            }
        }
        if (column.default_expr) |expr| {
            if (expr_contains_parameter(expr)) {
                return fail(database, 1, "parameters are not allowed in a DEFAULT clause", .{});
            }
        }
        if (column.generated_expr) |expr| {
            if (expr_contains_parameter(expr)) {
                return fail(database, 1, "parameters are not allowed in a generated column", .{});
            }
        }
    }
    var key_count: usize = 0;
    for (table.columns) |column| {
        if (column.primary_key > 0) {
            key_count += 1;
        }
    }
    if (table.without_rowid and key_count == 0) {
        return fail(database, 1, "PRIMARY KEY missing on table {s}", .{table.name});
    }
    for (table.checks) |check| {
        if (expr_contains_parameter(check.expr)) {
            return fail(database, 1, "parameters are not allowed in a CHECK clause", .{});
        }
    }
}

//
// Returns whether an expression contains a parameter anywhere outside a subquery, which
// schema definitions forbid.
//
pub fn expr_contains_parameter(expr: *const Expr) bool {
    assert(@sizeOf(Expr) > 0);
    assert(@alignOf(Expr) >= 1);
    switch (expr.*) {
        .parameter => return true,
        .literal, .column, .star, .exists, .subquery => return false,
        .unary => |node| return expr_contains_parameter(node.operand),
        .binary => |node| {
            return expr_contains_parameter(node.left) or
                expr_contains_parameter(node.right);
        },
        .function => |*call| {
            for (call.args) |arg| {
                if (expr_contains_parameter(arg)) {
                    return true;
                }
            }
            if (call.filter) |filter| {
                return expr_contains_parameter(filter);
            }
            return false;
        },
        .case_expr => |case_node| {
            if (case_node.base) |base| {
                if (expr_contains_parameter(base)) {
                    return true;
                }
            }
            for (case_node.arms) |arm| {
                if (expr_contains_parameter(arm.when_expr)) {
                    return true;
                }
                if (expr_contains_parameter(arm.then_expr)) {
                    return true;
                }
            }
            if (case_node.else_expr) |else_expr| {
                return expr_contains_parameter(else_expr);
            }
            return false;
        },
        .cast => |node| return expr_contains_parameter(node.operand),
        .collate => |node| return expr_contains_parameter(node.operand),
        .between => |node| {
            return expr_contains_parameter(node.value) or
                expr_contains_parameter(node.low) or
                expr_contains_parameter(node.high);
        },
        .like => |node| {
            return expr_contains_parameter(node.value) or
                expr_contains_parameter(node.pattern);
        },
        .in_list => |node| {
            if (expr_contains_parameter(node.value)) {
                return true;
            }
            for (node.items) |item| {
                if (expr_contains_parameter(item)) {
                    return true;
                }
            }
            return false;
        },
        .in_select => |node| return expr_contains_parameter(node.value),
    }
}

//
// Returns whether a schema object name is taken in a schema by a table, view, index or
// trigger, which creation checks before adding another.
//
pub fn schema_name_taken(database: *Database, schema: []const u8, name: []const u8) bool {
    assert(name.len > 0);
    assert(database.page_size >= 512);
    for (database.tables.items) |table| {
        if (std.ascii.eqlIgnoreCase(table.schema_name, schema) and
            std.ascii.eqlIgnoreCase(table.name, name))
        {
            return true;
        }
    }
    for (database.indexes.items) |index| {
        if (std.ascii.eqlIgnoreCase(index.name, name)) {
            if (find_table(database, schema, index.table_name) != null) {
                return true;
            }
        }
    }
    for (database.triggers.items) |trigger| {
        if (std.ascii.eqlIgnoreCase(trigger.name, name)) {
            return true;
        }
    }
    return false;
}

//
// Executes a create table statement, taking ownership of the definition in the statement by
// cloning it into the schema so the statement keeps its own copy for reset. A table created
// as a select fills its columns and rows from the select result.
//
pub fn execute_create_table(env: *const EvalEnv, create: *const CreateTableStmt) Error!void {
    assert(create.table.name.len > 0);
    assert(env.database.page_size >= 512);
    const database = env.database;
    const allocator = database.allocator;
    if (schema_name_taken(database, create.table.schema_name, create.table.name)) {
        if (create.if_not_exists) {
            return;
        }
        return fail(database, 1, "table {s} already exists", .{create.table.name});
    }
    if (create.as_select == null) {
        try validate_create_table(env, &create.table);
    }
    var table = try table_clone(allocator, &create.table);
    errdefer table_deinit(allocator, &table);
    if (create.as_select) |select| {
        var relation = try execute_select(env, select, null);
        defer relation_deinit(allocator, &relation);
        const columns = try allocator.alloc(Column, relation.cols.len);
        var filled: usize = 0;
        errdefer {
            for (columns[0..filled]) |*column| {
                column_deinit(allocator, column);
            }
            allocator.free(columns);
        }
        for (relation.cols) |column| {
            columns[filled] = .{
                .name = try allocator.dupe(u8, column.name),
                .type_name = try dupe_optional(allocator, affinity_type_word(column.affinity)),
                .affinity = column.affinity,
                .not_null = false,
                .unique = false,
                .primary_key = 0,
                .autoincrement = false,
                .default_expr = null,
                .default_text = null,
                .collation = try allocator.dupe(u8, column.collation),
                .generated_expr = null,
                .generated_stored = false,
                .hidden = false,
            };
            filled += 1;
        }
        allocator.free(table.columns);
        table.columns = columns;
        const sql = try create_table_as_sql(allocator, table.name, table.columns);
        if (table.sql) |old_sql| {
            allocator.free(old_sql);
        }
        table.sql = sql;
        for (relation.rows.items) |row| {
            const values = try values_clone(allocator, row);
            errdefer values_deinit(allocator, values);
            const rowid = table.max_rowid + 1;
            try table.rows.append(allocator, .{
                .rowid = rowid,
                .values = values,
            });
            table.max_rowid = rowid;
        }
    }
    table.root_page = database.next_root_page;
    database.next_root_page += 1;
    var needs_sequence = false;
    for (table.columns) |column| {
        if (column.autoincrement) {
            needs_sequence = true;
        }
    }
    try database.tables.append(allocator, table);
    if (needs_sequence and find_table(database, "main", "sqlite_sequence") == null) {
        try create_sequence_table(database);
    }
    database.schema_cookie += 1;
    mark_dirty(database);
}

//
// Executes a create index statement: the table and indexed columns must stand, a unique
// index must fit the rows already there, and the definition clones into the schema.
//
pub fn execute_create_index(env: *const EvalEnv, create: *const CreateIndexStmt) Error!void {
    assert(create.index.name.len > 0);
    assert(env.database.page_size >= 512);
    const database = env.database;
    const allocator = database.allocator;
    if (schema_name_taken(database, "main", create.index.name) or
        schema_name_taken(database, "temp", create.index.name))
    {
        if (create.if_not_exists) {
            return;
        }
        return fail(database, 1, "index {s} already exists", .{create.index.name});
    }
    if (starts_with_ignore_case(create.index.name, "sqlite_")) {
        return fail(database, 1, "object name reserved for internal use: {s}", .{
            create.index.name,
        });
    }
    const position = find_table(database, null, create.index.table_name) orelse {
        return fail(database, 1, "no such table: {s}", .{create.index.table_name});
    };
    const table = &database.tables.items[position];
    if (table.is_view) {
        return fail(database, 1, "cannot index view {s}", .{table.name});
    }
    const cols = try table_rel_cols(allocator, table, table.name);
    var cols_relation = Relation{
        .cols = cols,
        .rows = .empty,
    };
    defer relation_deinit(allocator, &cols_relation);
    for (create.index.columns) |column| {
        if (column.name) |name| {
            if (table_column_index(table, name) == null and !is_rowid_name(name)) {
                return fail(database, 1, "no such column: {s}", .{name});
            }
        }
        if (column.expr) |expr| {
            try validate_expr(env, cols, null, expr, false);
        }
        if (!is_known_collation(column.collation)) {
            return fail(database, 1, "no such collation sequence: {s}", .{column.collation});
        }
    }
    if (create.index.where_expr) |where_expr| {
        try validate_expr(env, cols, null, where_expr, false);
    }
    var index = try index_clone(allocator, &create.index);
    errdefer index_deinit(allocator, &index);
    if (index.unique) {
        const constraint = UniqueConstraint{
            .columns = try allocator.alloc(usize, 0),
            .index = &index,
            .auto_name = null,
        };
        defer allocator.free(constraint.columns);
        for (table.rows.items, 0..) |row, row_index| {
            const key = (try unique_key_values(
                env,
                table,
                cols,
                &constraint,
                row.values,
                row.rowid,
            )) orelse continue;
            defer values_deinit(allocator, key);
            var has_null = false;
            for (key) |value| {
                if (value == .null) {
                    has_null = true;
                }
            }
            if (has_null) {
                continue;
            }
            for (table.rows.items[0..row_index]) |earlier| {
                const earlier_key = (try unique_key_values(
                    env,
                    table,
                    cols,
                    &constraint,
                    earlier.values,
                    earlier.rowid,
                )) orelse continue;
                defer values_deinit(allocator, earlier_key);
                var equal = true;
                for (key, earlier_key) |left, right| {
                    if (left == .null or right == .null or
                        compare_values(left, right, "BINARY") != 0)
                    {
                        equal = false;
                    }
                }
                if (equal) {
                    return unique_conflict_error(env, table, &constraint);
                }
            }
        }
    }
    index.root_page = database.next_root_page;
    database.next_root_page += 1;
    try database.indexes.append(allocator, index);
    database.schema_cookie += 1;
    mark_dirty(database);
}

//
// Executes a create view statement: the select must describe cleanly, and the view enters
// the schema with the column names it gives or the select gives.
//
pub fn execute_create_view(env: *const EvalEnv, create: *const CreateViewStmt) Error!void {
    assert(create.name.len > 0);
    assert(env.database.page_size >= 512);
    const database = env.database;
    const allocator = database.allocator;
    if (schema_name_taken(database, create.schema_name, create.name)) {
        if (create.if_not_exists) {
            return;
        }
        return fail(database, 1, "table {s} already exists", .{create.name});
    }
    if (starts_with_ignore_case(create.name, "sqlite_")) {
        return fail(database, 1, "object name reserved for internal use: {s}", .{create.name});
    }
    var described = try describe_select(env, create.select, null);
    defer relation_deinit(allocator, &described);
    if (create.columns) |names| {
        if (names.len != described.cols.len) {
            return fail(
                database,
                1,
                "expected {d} columns for {s} but got {d}",
                .{ described.cols.len, create.name, names.len },
            );
        }
    }
    const columns = try allocator.alloc(Column, described.cols.len);
    var filled: usize = 0;
    errdefer {
        for (columns[0..filled]) |*column| {
            column_deinit(allocator, column);
        }
        allocator.free(columns);
    }
    for (described.cols, 0..) |column, index| {
        var name: []const u8 = column.name;
        if (create.columns) |names| {
            name = names[index];
        }
        columns[filled] = .{
            .name = try allocator.dupe(u8, name),
            .type_name = try dupe_optional(allocator, column.type_name),
            .affinity = column.affinity,
            .not_null = false,
            .unique = false,
            .primary_key = 0,
            .autoincrement = false,
            .default_expr = null,
            .default_text = null,
            .collation = try allocator.dupe(u8, column.collation),
            .generated_expr = null,
            .generated_stored = false,
            .hidden = false,
        };
        filled += 1;
    }
    var table = Table{
        .name = try allocator.dupe(u8, create.name),
        .schema_name = try allocator.dupe(u8, create.schema_name),
        .sql = try allocator.dupe(u8, create.sql),
        .columns = columns,
        .checks = try allocator.alloc(Check, 0),
        .foreign_keys = try allocator.alloc(ForeignKey, 0),
        .rows = .empty,
        .without_rowid = false,
        .strict = false,
        .is_view = true,
        .view_select = try allocator.dupe(u8, create.select_text),
        .root_page = 0,
        .max_rowid = 0,
    };
    errdefer table_deinit(allocator, &table);
    try database.tables.append(allocator, table);
    database.schema_cookie += 1;
    mark_dirty(database);
}

//
// Executes a drop statement, removing the object and, for a table, its indexes and triggers
// with it.
//
pub fn execute_drop(env: *const EvalEnv, drop: *const DropStmt) Error!void {
    assert(drop.name.len > 0);
    assert(env.database.page_size >= 512);
    const database = env.database;
    const allocator = database.allocator;
    switch (drop.kind) {
        .table, .view => {
            const position = find_table(database, drop.schema, drop.name) orelse {
                if (drop.if_exists) {
                    return;
                }
                var kind_word: []const u8 = "table";
                if (drop.kind == .view) {
                    kind_word = "view";
                }
                return fail(database, 1, "no such {s}: {s}", .{ kind_word, drop.name });
            };
            const table = &database.tables.items[position];
            if (drop.kind == .table and table.is_view) {
                return fail(
                    database,
                    1,
                    "use DROP VIEW to delete view {s}",
                    .{drop.name},
                );
            }
            if (drop.kind == .view and !table.is_view) {
                return fail(
                    database,
                    1,
                    "use DROP TABLE to delete table {s}",
                    .{drop.name},
                );
            }
            if (std.ascii.eqlIgnoreCase(table.name, "sqlite_sequence") or
                starts_with_ignore_case(table.name, "sqlite_"))
            {
                return fail(database, 1, "table {s} may not be dropped", .{drop.name});
            }
            const table_name = try allocator.dupe(u8, table.name);
            defer allocator.free(table_name);
            var removed = database.tables.orderedRemove(position);
            table_deinit(allocator, &removed);
            var index_position = database.indexes.items.len;
            while (index_position > 0) {
                index_position -= 1;
                if (std.ascii.eqlIgnoreCase(
                    database.indexes.items[index_position].table_name,
                    table_name,
                )) {
                    var removed_index = database.indexes.orderedRemove(index_position);
                    index_deinit(allocator, &removed_index);
                }
            }
            var trigger_position = database.triggers.items.len;
            while (trigger_position > 0) {
                trigger_position -= 1;
                if (std.ascii.eqlIgnoreCase(
                    database.triggers.items[trigger_position].table_name,
                    table_name,
                )) {
                    var removed_trigger = database.triggers.orderedRemove(trigger_position);
                    trigger_deinit(allocator, &removed_trigger);
                }
            }
            if (find_table(database, "main", "sqlite_sequence")) |sequence_position| {
                const sequence_table = &database.tables.items[sequence_position];
                var row_position = sequence_table.rows.items.len;
                while (row_position > 0) {
                    row_position -= 1;
                    const row = sequence_table.rows.items[row_position];
                    if (row.values.len >= 1 and row.values[0] == .text and
                        std.ascii.eqlIgnoreCase(row.values[0].text, table_name))
                    {
                        var removed_row = sequence_table.rows.orderedRemove(row_position);
                        row_deinit(allocator, &removed_row);
                    }
                }
            }
        },
        .index => {
            const position = find_index(database, drop.name) orelse {
                if (drop.if_exists) {
                    return;
                }
                return fail(database, 1, "no such index: {s}", .{drop.name});
            };
            var removed = database.indexes.orderedRemove(position);
            index_deinit(allocator, &removed);
        },
        .trigger => {
            var found: ?usize = null;
            for (database.triggers.items, 0..) |trigger, index| {
                if (std.ascii.eqlIgnoreCase(trigger.name, drop.name)) {
                    found = index;
                }
            }
            if (found == null) {
                if (drop.if_exists) {
                    return;
                }
                return fail(database, 1, "no such trigger: {s}", .{drop.name});
            }
            var removed = database.triggers.orderedRemove(found.?);
            trigger_deinit(allocator, &removed);
        },
    }
    database.schema_cookie += 1;
    mark_dirty(database);
}

//
// Returns whether a name stands as a bare identifier without quoting in SQL text.
//
pub fn is_bare_identifier(name: []const u8) bool {
    assert(name.len > 0);
    assert(name.len < 1000);
    if (!is_name_start_byte(name[0])) {
        return false;
    }
    for (name) |byte| {
        if (!is_name_byte(byte) or byte == '$') {
            return false;
        }
    }
    return !is_reserved_word(name);
}

//
// Returns a name as SQL text, quoted with double quotes when it cannot stand bare. The
// caller frees the result.
//
pub fn quote_identifier(allocator: std.mem.Allocator, name: []const u8) Error![]u8 {
    assert(name.len > 0);
    assert(name.len < 1000000);
    if (is_bare_identifier(name)) {
        return allocator.dupe(u8, name);
    }
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.append(allocator, '"');
    for (name) |byte| {
        if (byte == '"') {
            try out.append(allocator, '"');
        }
        try out.append(allocator, byte);
    }
    try out.append(allocator, '"');
    return out.toOwnedSlice(allocator);
}

//
// Returns the type word SQLite gives a column made by CREATE TABLE AS for its affinity, or
// null for a column with no affinity.
//
pub fn affinity_type_word(affinity: Affinity) ?[]const u8 {
    assert(@sizeOf(Affinity) > 0);
    assert(@typeInfo(Affinity).@"enum".fields.len == 5);
    return switch (affinity) {
        .blob => null,
        .text => "TEXT",
        .numeric => "NUM",
        .integer => "INT",
        .real => "REAL",
    };
}

//
// Builds the CREATE TABLE text SQLite records for a table made by CREATE TABLE AS: each
// column with the type word of its affinity, on one line when the names are short and one
// column a line otherwise. The caller frees the result.
//
pub fn create_table_as_sql(
    allocator: std.mem.Allocator,
    name: []const u8,
    columns: []const Column,
) Error![]u8 {
    assert(name.len > 0);
    assert(columns.len < 100000);
    var length: usize = identifier_length(name);
    for (columns) |column| {
        length += identifier_length(column.name) + 5;
    }
    var separator: []const u8 = "";
    var between: []const u8 = ",";
    var ending: []const u8 = ")";
    if (length >= 50) {
        separator = "\n  ";
        between = ",\n  ";
        ending = "\n)";
    }
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.appendSlice(allocator, "CREATE TABLE ");
    const quoted_name = try quote_identifier(allocator, name);
    defer allocator.free(quoted_name);
    try out.appendSlice(allocator, quoted_name);
    try out.append(allocator, '(');
    for (columns) |column| {
        try out.appendSlice(allocator, separator);
        separator = between;
        const quoted_column = try quote_identifier(allocator, column.name);
        defer allocator.free(quoted_column);
        try out.appendSlice(allocator, quoted_column);
        if (column.type_name) |type_name| {
            try out.append(allocator, ' ');
            try out.appendSlice(allocator, type_name);
        }
    }
    try out.appendSlice(allocator, ending);
    return out.toOwnedSlice(allocator);
}

//
// Returns the length SQLite counts for a name when it sizes CREATE TABLE AS text: its bytes,
// one more for each double quote and two for the quotes around it.
//
pub fn identifier_length(name: []const u8) usize {
    assert(name.len < 1000000);
    assert(@sizeOf(usize) >= 4);
    var length: usize = name.len + 2;
    for (name) |byte| {
        if (byte == '"') {
            length += 1;
        }
    }
    return length;
}

//
// Rebuilds the CREATE TABLE text of a table from its definition, for the schema record after
// a change the stored text cannot follow, such as dropping a column. The caller frees the
// result.
//
pub fn build_create_table_sql(allocator: std.mem.Allocator, table: *const Table) Error![]u8 {
    assert(table.name.len > 0);
    assert(@sizeOf(Table) > 0);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.appendSlice(allocator, "CREATE TABLE ");
    const quoted_name = try quote_identifier(allocator, table.name);
    defer allocator.free(quoted_name);
    try out.appendSlice(allocator, quoted_name);
    try out.append(allocator, '(');
    var first = true;
    for (table.columns) |*column| {
        if (!first) {
            try out.appendSlice(allocator, ", ");
        }
        first = false;
        const definition = try column_definition_text(allocator, column);
        defer allocator.free(definition);
        try out.appendSlice(allocator, definition);
    }
    const pk_indexes = try table_pk_indexes(allocator, table);
    defer allocator.free(pk_indexes);
    if (pk_indexes.len > 1 or (pk_indexes.len == 1 and table.without_rowid)) {
        try out.appendSlice(allocator, ", PRIMARY KEY(");
        for (pk_indexes, 0..) |column_index, position| {
            if (position > 0) {
                try out.appendSlice(allocator, ", ");
            }
            const quoted = try quote_identifier(allocator, table.columns[column_index].name);
            defer allocator.free(quoted);
            try out.appendSlice(allocator, quoted);
        }
        try out.append(allocator, ')');
    }
    const unique_sets = try table_unique_sets(allocator, table);
    defer {
        for (unique_sets) |set| {
            allocator.free(set);
        }
        allocator.free(unique_sets);
    }
    for (unique_sets) |set| {
        try out.appendSlice(allocator, ", UNIQUE(");
        for (set, 0..) |column_index, position| {
            if (position > 0) {
                try out.appendSlice(allocator, ", ");
            }
            const quoted = try quote_identifier(allocator, table.columns[column_index].name);
            defer allocator.free(quoted);
            try out.appendSlice(allocator, quoted);
        }
        try out.append(allocator, ')');
    }
    for (table.checks) |check| {
        if (std.mem.startsWith(u8, check.text, "\x01unique:")) {
            continue;
        }
        try out.appendSlice(allocator, ", ");
        if (check.name) |name| {
            const quoted = try quote_identifier(allocator, name);
            defer allocator.free(quoted);
            try out.appendSlice(allocator, "CONSTRAINT ");
            try out.appendSlice(allocator, quoted);
            try out.append(allocator, ' ');
        }
        try out.appendSlice(allocator, "CHECK(");
        try out.appendSlice(allocator, check.text);
        try out.append(allocator, ')');
    }
    for (table.foreign_keys) |foreign_key| {
        try out.appendSlice(allocator, ", FOREIGN KEY(");
        for (foreign_key.columns, 0..) |column_name, position| {
            if (position > 0) {
                try out.appendSlice(allocator, ", ");
            }
            const quoted = try quote_identifier(allocator, column_name);
            defer allocator.free(quoted);
            try out.appendSlice(allocator, quoted);
        }
        try out.appendSlice(allocator, ") REFERENCES ");
        const quoted_table = try quote_identifier(allocator, foreign_key.ref_table);
        defer allocator.free(quoted_table);
        try out.appendSlice(allocator, quoted_table);
        if (foreign_key.ref_columns.len > 0) {
            try out.append(allocator, '(');
            for (foreign_key.ref_columns, 0..) |column_name, position| {
                if (position > 0) {
                    try out.appendSlice(allocator, ", ");
                }
                const quoted = try quote_identifier(allocator, column_name);
                defer allocator.free(quoted);
                try out.appendSlice(allocator, quoted);
            }
            try out.append(allocator, ')');
        }
        if (foreign_key.on_delete != .no_action) {
            try out.appendSlice(allocator, " ON DELETE ");
            try out.appendSlice(allocator, foreign_action_name(foreign_key.on_delete));
        }
        if (foreign_key.on_update != .no_action) {
            try out.appendSlice(allocator, " ON UPDATE ");
            try out.appendSlice(allocator, foreign_action_name(foreign_key.on_update));
        }
    }
    try out.append(allocator, ')');
    if (table.without_rowid) {
        try out.appendSlice(allocator, " WITHOUT ROWID");
    }
    if (table.strict) {
        if (table.without_rowid) {
            try out.appendSlice(allocator, ", STRICT");
        } else {
            try out.appendSlice(allocator, " STRICT");
        }
    }
    return out.toOwnedSlice(allocator);
}

//
// Renders one column definition as SQL text from its stored parts. The caller frees the
// result.
//
pub fn column_definition_text(allocator: std.mem.Allocator, column: *const Column) Error![]u8 {
    assert(column.name.len > 0);
    assert(column.collation.len > 0);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    const quoted = try quote_identifier(allocator, column.name);
    defer allocator.free(quoted);
    try out.appendSlice(allocator, quoted);
    if (column.type_name) |type_name| {
        try out.append(allocator, ' ');
        try out.appendSlice(allocator, type_name);
    }
    if (column.primary_key > 0) {
        try out.appendSlice(allocator, " PRIMARY KEY");
        if (column.autoincrement) {
            try out.appendSlice(allocator, " AUTOINCREMENT");
        }
    }
    if (column.not_null) {
        try out.appendSlice(allocator, " NOT NULL");
    }
    if (column.unique) {
        try out.appendSlice(allocator, " UNIQUE");
    }
    if (column.default_text) |default_text| {
        try out.appendSlice(allocator, " DEFAULT ");
        try out.appendSlice(allocator, default_text);
    }
    if (!std.ascii.eqlIgnoreCase(column.collation, "BINARY")) {
        try out.appendSlice(allocator, " COLLATE ");
        try out.appendSlice(allocator, column.collation);
    }
    if (column.generated_expr) |expr| {
        const expr_text = try expr_to_sql(allocator, expr);
        defer allocator.free(expr_text);
        try out.appendSlice(allocator, " GENERATED ALWAYS AS (");
        try out.appendSlice(allocator, expr_text);
        try out.append(allocator, ')');
        if (column.generated_stored) {
            try out.appendSlice(allocator, " STORED");
        }
    }
    return out.toOwnedSlice(allocator);
}

//
// Renders an expression back to SQL text well enough for a schema record: literals through
// the literal renderer, names quoted, and operators parenthesised. The caller frees the
// result.
//
pub fn expr_to_sql(allocator: std.mem.Allocator, expr: *const Expr) Error![]u8 {
    assert(@sizeOf(Expr) > 0);
    assert(@alignOf(Expr) >= 1);
    switch (expr.*) {
        .literal => |value| return value_literal_text(allocator, value),
        .parameter => return allocator.dupe(u8, "?"),
        .column => |ref| {
            if (ref.table) |table| {
                const quoted_table = try quote_identifier(allocator, table);
                defer allocator.free(quoted_table);
                const quoted_name = try quote_identifier(allocator, ref.name);
                defer allocator.free(quoted_name);
                return std.fmt.allocPrint(allocator, "{s}.{s}", .{ quoted_table, quoted_name });
            }
            return quote_identifier(allocator, ref.name);
        },
        .star => return allocator.dupe(u8, "*"),
        .unary => |node| {
            const operand = try expr_to_sql(allocator, node.operand);
            defer allocator.free(operand);
            switch (node.op) {
                .negate => return std.fmt.allocPrint(allocator, "-({s})", .{operand}),
                .identity => return std.fmt.allocPrint(allocator, "+({s})", .{operand}),
                .bit_not => return std.fmt.allocPrint(allocator, "~({s})", .{operand}),
                .not_op => return std.fmt.allocPrint(allocator, "NOT ({s})", .{operand}),
                .is_null => return std.fmt.allocPrint(allocator, "({s}) IS NULL", .{operand}),
                .is_not_null => {
                    return std.fmt.allocPrint(allocator, "({s}) IS NOT NULL", .{operand});
                },
            }
        },
        .binary => |node| {
            const left = try expr_to_sql(allocator, node.left);
            defer allocator.free(left);
            const right = try expr_to_sql(allocator, node.right);
            defer allocator.free(right);
            const symbol = binary_op_sql(node.op);
            return std.fmt.allocPrint(allocator, "({s} {s} {s})", .{ left, symbol, right });
        },
        .function => |*call| {
            var out: std.ArrayList(u8) = .empty;
            errdefer out.deinit(allocator);
            try out.appendSlice(allocator, call.name);
            try out.append(allocator, '(');
            if (call.star) {
                try out.append(allocator, '*');
            }
            for (call.args, 0..) |arg, index| {
                if (index > 0) {
                    try out.appendSlice(allocator, ", ");
                }
                const arg_text = try expr_to_sql(allocator, arg);
                defer allocator.free(arg_text);
                try out.appendSlice(allocator, arg_text);
            }
            for (call.order_by, 0..) |term, index| {
                if (index == 0) {
                    try out.appendSlice(allocator, " ORDER BY ");
                } else {
                    try out.appendSlice(allocator, ", ");
                }
                const term_text = try expr_to_sql(allocator, term.expr);
                defer allocator.free(term_text);
                try out.appendSlice(allocator, term_text);
                if (term.descending) {
                    try out.appendSlice(allocator, " DESC");
                }
            }
            try out.append(allocator, ')');
            return out.toOwnedSlice(allocator);
        },
        .case_expr => |case_node| {
            var out: std.ArrayList(u8) = .empty;
            errdefer out.deinit(allocator);
            try out.appendSlice(allocator, "CASE");
            if (case_node.base) |base| {
                const base_text = try expr_to_sql(allocator, base);
                defer allocator.free(base_text);
                try out.append(allocator, ' ');
                try out.appendSlice(allocator, base_text);
            }
            for (case_node.arms) |arm| {
                const when_text = try expr_to_sql(allocator, arm.when_expr);
                defer allocator.free(when_text);
                const then_text = try expr_to_sql(allocator, arm.then_expr);
                defer allocator.free(then_text);
                try out.appendSlice(allocator, " WHEN ");
                try out.appendSlice(allocator, when_text);
                try out.appendSlice(allocator, " THEN ");
                try out.appendSlice(allocator, then_text);
            }
            if (case_node.else_expr) |else_expr| {
                const else_text = try expr_to_sql(allocator, else_expr);
                defer allocator.free(else_text);
                try out.appendSlice(allocator, " ELSE ");
                try out.appendSlice(allocator, else_text);
            }
            try out.appendSlice(allocator, " END");
            return out.toOwnedSlice(allocator);
        },
        .cast => |node| {
            const operand = try expr_to_sql(allocator, node.operand);
            defer allocator.free(operand);
            return std.fmt.allocPrint(allocator, "CAST({s} AS {s})", .{
                operand,
                node.type_name,
            });
        },
        .collate => |node| {
            const operand = try expr_to_sql(allocator, node.operand);
            defer allocator.free(operand);
            return std.fmt.allocPrint(allocator, "({s}) COLLATE {s}", .{
                operand,
                node.collation,
            });
        },
        .between => |node| {
            const value = try expr_to_sql(allocator, node.value);
            defer allocator.free(value);
            const low = try expr_to_sql(allocator, node.low);
            defer allocator.free(low);
            const high = try expr_to_sql(allocator, node.high);
            defer allocator.free(high);
            var negated: []const u8 = "";
            if (node.negated) {
                negated = "NOT ";
            }
            return std.fmt.allocPrint(allocator, "({s} {s}BETWEEN {s} AND {s})", .{
                value,
                negated,
                low,
                high,
            });
        },
        .like => |node| {
            const value = try expr_to_sql(allocator, node.value);
            defer allocator.free(value);
            const pattern = try expr_to_sql(allocator, node.pattern);
            defer allocator.free(pattern);
            var operator: []const u8 = "LIKE";
            if (node.glob) {
                operator = "GLOB";
            }
            var negated: []const u8 = "";
            if (node.negated) {
                negated = "NOT ";
            }
            return std.fmt.allocPrint(allocator, "({s} {s}{s} {s})", .{
                value,
                negated,
                operator,
                pattern,
            });
        },
        .in_list => |node| {
            const value = try expr_to_sql(allocator, node.value);
            defer allocator.free(value);
            var out: std.ArrayList(u8) = .empty;
            errdefer out.deinit(allocator);
            try out.append(allocator, '(');
            try out.appendSlice(allocator, value);
            if (node.negated) {
                try out.appendSlice(allocator, " NOT IN (");
            } else {
                try out.appendSlice(allocator, " IN (");
            }
            for (node.items, 0..) |item, index| {
                if (index > 0) {
                    try out.appendSlice(allocator, ", ");
                }
                const item_text = try expr_to_sql(allocator, item);
                defer allocator.free(item_text);
                try out.appendSlice(allocator, item_text);
            }
            try out.appendSlice(allocator, "))");
            return out.toOwnedSlice(allocator);
        },
        .in_select, .exists, .subquery => {
            return allocator.dupe(u8, "(SELECT NULL)");
        },
    }
}

//
// Returns the SQL symbol of a binary operator for schema text rendering.
//
pub fn binary_op_sql(op: BinaryOp) []const u8 {
    assert(@intFromEnum(op) <= 19);
    assert(@sizeOf(BinaryOp) > 0);
    switch (op) {
        .add => return "+",
        .subtract => return "-",
        .multiply => return "*",
        .divide => return "/",
        .remainder => return "%",
        .concat => return "||",
        .bit_and => return "&",
        .bit_or => return "|",
        .shift_left => return "<<",
        .shift_right => return ">>",
        .equal => return "=",
        .not_equal => return "<>",
        .less => return "<",
        .less_equal => return "<=",
        .greater => return ">",
        .greater_equal => return ">=",
        .is_op => return "IS",
        .is_not_op => return "IS NOT",
        .and_op => return "AND",
        .or_op => return "OR",
    }
}

//
// Replaces whole-word occurrences of a name in SQL text outside string literals, which table
// and column renames apply to the stored schema text. The caller frees the result.
//
pub fn replace_name_in_sql(
    allocator: std.mem.Allocator,
    sql: []const u8,
    old_name: []const u8,
    new_name: []const u8,
) Error![]u8 {
    assert(old_name.len > 0);
    assert(new_name.len > 0);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    var index: usize = 0;
    while (index < sql.len) {
        if (sql[index] == '\'') {
            try out.append(allocator, sql[index]);
            index += 1;
            while (index < sql.len) {
                try out.append(allocator, sql[index]);
                if (sql[index] == '\'') {
                    index += 1;
                    if (index < sql.len and sql[index] == '\'') {
                        try out.append(allocator, sql[index]);
                        index += 1;
                        continue;
                    }
                    break;
                }
                index += 1;
            }
            continue;
        }
        if (is_name_start_byte(sql[index])) {
            const start = index;
            while (index < sql.len and is_name_byte(sql[index])) : (index += 1) {}
            const word = sql[start..index];
            if (std.ascii.eqlIgnoreCase(word, old_name)) {
                const quoted = try quote_identifier(allocator, new_name);
                defer allocator.free(quoted);
                try out.appendSlice(allocator, quoted);
            } else {
                try out.appendSlice(allocator, word);
            }
            continue;
        }
        try out.append(allocator, sql[index]);
        index += 1;
    }
    return out.toOwnedSlice(allocator);
}

//
// Renames a column reference throughout an expression tree, for ALTER TABLE RENAME COLUMN,
// duplicating the new name into each reference it changes.
//
pub fn rename_column_in_expr(
    allocator: std.mem.Allocator,
    expr: *Expr,
    old_name: []const u8,
    new_name: []const u8,
) Error!void {
    assert(old_name.len > 0);
    assert(new_name.len > 0);
    switch (expr.*) {
        .column => |*ref| {
            if (std.ascii.eqlIgnoreCase(ref.name, old_name)) {
                const renamed = try allocator.dupe(u8, new_name);
                allocator.free(ref.name);
                ref.name = renamed;
            }
        },
        .unary => |node| try rename_column_in_expr(allocator, node.operand, old_name, new_name),
        .binary => |node| {
            try rename_column_in_expr(allocator, node.left, old_name, new_name);
            try rename_column_in_expr(allocator, node.right, old_name, new_name);
        },
        .function => |*call| {
            for (call.args) |arg| {
                try rename_column_in_expr(allocator, arg, old_name, new_name);
            }
            if (call.filter) |filter| {
                try rename_column_in_expr(allocator, filter, old_name, new_name);
            }
        },
        .case_expr => |case_node| {
            if (case_node.base) |base| {
                try rename_column_in_expr(allocator, base, old_name, new_name);
            }
            for (case_node.arms) |arm| {
                try rename_column_in_expr(allocator, arm.when_expr, old_name, new_name);
                try rename_column_in_expr(allocator, arm.then_expr, old_name, new_name);
            }
            if (case_node.else_expr) |else_expr| {
                try rename_column_in_expr(allocator, else_expr, old_name, new_name);
            }
        },
        .cast => |node| try rename_column_in_expr(allocator, node.operand, old_name, new_name),
        .collate => |node| {
            try rename_column_in_expr(allocator, node.operand, old_name, new_name);
        },
        .between => |node| {
            try rename_column_in_expr(allocator, node.value, old_name, new_name);
            try rename_column_in_expr(allocator, node.low, old_name, new_name);
            try rename_column_in_expr(allocator, node.high, old_name, new_name);
        },
        .like => |node| {
            try rename_column_in_expr(allocator, node.value, old_name, new_name);
            try rename_column_in_expr(allocator, node.pattern, old_name, new_name);
            if (node.escape) |escape| {
                try rename_column_in_expr(allocator, escape, old_name, new_name);
            }
        },
        .in_list => |node| {
            try rename_column_in_expr(allocator, node.value, old_name, new_name);
            for (node.items) |item| {
                try rename_column_in_expr(allocator, item, old_name, new_name);
            }
        },
        .in_select => |node| {
            try rename_column_in_expr(allocator, node.value, old_name, new_name);
        },
        else => {},
    }
}

//
// Executes an alter table statement: adding a column with its defaults filled into standing
// rows, renaming the table or a column through every reference, or dropping a column the
// schema can spare.
//
pub fn execute_alter(env: *const EvalEnv, alter: *const AlterStmt) Error!void {
    assert(env.database.page_size >= 512);
    assert(@sizeOf(AlterStmt) > 0);
    const database = env.database;
    const allocator = database.allocator;
    switch (alter.*) {
        .add_column => |*add| {
            const position = find_table(database, add.schema, add.name) orelse {
                return fail(database, 1, "no such table: {s}", .{add.name});
            };
            const table = &database.tables.items[position];
            if (table.is_view) {
                return fail(database, 1, "cannot alter view {s}", .{add.name});
            }
            if (table_column_index(table, add.column.name) != null) {
                return fail(database, 1, "duplicate column name: {s}", .{add.column.name});
            }
            if (add.column.primary_key > 0) {
                return fail(database, 1, "Cannot add a PRIMARY KEY column", .{});
            }
            if (add.column.unique) {
                return fail(database, 1, "Cannot add a UNIQUE column", .{});
            }
            if (add.column.generated_expr == null and add.column.default_expr != null) {
                if (!expr_is_constant(add.column.default_expr.?)) {
                    if (table.rows.items.len > 0) {
                        return fail(
                            database,
                            1,
                            "Cannot add a column with non-constant default",
                            .{},
                        );
                    }
                }
            }
            if (add.column.not_null and table.rows.items.len > 0) {
                const default_value = try column_default_value(env, &add.column);
                const is_null = default_value == .null;
                value_deinit(allocator, default_value);
                if (is_null) {
                    return fail(
                        database,
                        1,
                        "Cannot add a NOT NULL column with default value NULL",
                        .{},
                    );
                }
            }
            const column = try column_clone(allocator, &add.column);
            errdefer {
                var copy = column;
                column_deinit(allocator, &copy);
            }
            const new_columns = try allocator.alloc(Column, table.columns.len + 1);
            @memcpy(new_columns[0..table.columns.len], table.columns);
            new_columns[table.columns.len] = column;
            allocator.free(table.columns);
            table.columns = new_columns;
            for (table.rows.items) |*row| {
                const new_values = try allocator.alloc(Value, row.values.len + 1);
                @memcpy(new_values[0..row.values.len], row.values);
                new_values[row.values.len] = try column_default_value(
                    env,
                    &table.columns[table.columns.len - 1],
                );
                allocator.free(row.values);
                row.values = new_values;
            }
            const cols = try table_rel_cols(allocator, table, table.name);
            var cols_relation = Relation{
                .cols = cols,
                .rows = .empty,
            };
            defer relation_deinit(allocator, &cols_relation);
            for (table.rows.items) |*row| {
                var row_values = try allocator.alloc(Value, cols.len);
                defer allocator.free(row_values);
                for (row.values, 0..) |value, value_position| {
                    row_values[value_position] = value;
                }
                if (cols.len > row.values.len) {
                    row_values[row.values.len] = .{ .integer = row.rowid };
                }
                try compute_generated_columns(env, table, cols, row_values);
                for (row.values, 0..) |_, value_position| {
                    row.values[value_position] = row_values[value_position];
                }
            }
            if (table.sql) |sql| {
                const definition = try column_definition_text(
                    allocator,
                    &table.columns[table.columns.len - 1],
                );
                defer allocator.free(definition);
                const updated = try insert_column_into_sql(
                    database,
                    sql,
                    table.columns.len - 1,
                    definition,
                );
                allocator.free(sql);
                table.sql = updated;
            }
        },
        .rename_table => |rename| {
            const position = find_table(database, rename.schema, rename.name) orelse {
                return fail(database, 1, "no such table: {s}", .{rename.name});
            };
            const table = &database.tables.items[position];
            if (schema_name_taken(database, table.schema_name, rename.new_name)) {
                return fail(
                    database,
                    1,
                    "there is already another table or index with this name: {s}",
                    .{rename.new_name},
                );
            }
            const old_name = try allocator.dupe(u8, table.name);
            defer allocator.free(old_name);
            const owned_new_name = try allocator.dupe(u8, rename.new_name);
            allocator.free(table.name);
            table.name = owned_new_name;
            if (table.sql) |sql| {
                const updated = try replace_name_in_sql(
                    allocator,
                    sql,
                    old_name,
                    rename.new_name,
                );
                allocator.free(sql);
                table.sql = updated;
            }
            for (database.indexes.items) |*index| {
                if (std.ascii.eqlIgnoreCase(index.table_name, old_name)) {
                    allocator.free(index.table_name);
                    index.table_name = try allocator.dupe(u8, rename.new_name);
                }
            }
            for (database.triggers.items) |*trigger| {
                if (std.ascii.eqlIgnoreCase(trigger.table_name, old_name)) {
                    allocator.free(trigger.table_name);
                    trigger.table_name = try allocator.dupe(u8, rename.new_name);
                }
            }
            for (database.tables.items) |*other| {
                for (other.foreign_keys) |*foreign_key| {
                    if (std.ascii.eqlIgnoreCase(foreign_key.ref_table, old_name)) {
                        allocator.free(foreign_key.ref_table);
                        foreign_key.ref_table = try allocator.dupe(u8, rename.new_name);
                    }
                }
            }
            if (find_table(database, "main", "sqlite_sequence")) |sequence_position| {
                const sequence_table = &database.tables.items[sequence_position];
                for (sequence_table.rows.items) |*row| {
                    if (row.values.len >= 1 and row.values[0] == .text and
                        std.ascii.eqlIgnoreCase(row.values[0].text, old_name))
                    {
                        allocator.free(row.values[0].text);
                        row.values[0] = .{ .text = try allocator.dupe(u8, rename.new_name) };
                    }
                }
            }
        },
        .rename_column => |rename| {
            const position = find_table(database, rename.schema, rename.name) orelse {
                return fail(database, 1, "no such table: {s}", .{rename.name});
            };
            const table = &database.tables.items[position];
            const column_index = table_column_index(table, rename.old_name) orelse {
                return fail(database, 1, "no such column: \"{s}\"", .{rename.old_name});
            };
            if (table_column_index(table, rename.new_name) != null) {
                return fail(database, 1, "duplicate column name: {s}", .{rename.new_name});
            }
            allocator.free(table.columns[column_index].name);
            table.columns[column_index].name = try allocator.dupe(u8, rename.new_name);
            if (table.sql) |sql| {
                const updated = try replace_name_in_sql(
                    allocator,
                    sql,
                    rename.old_name,
                    rename.new_name,
                );
                allocator.free(sql);
                table.sql = updated;
            }
            for (table.checks) |*check| {
                try rename_column_in_expr(allocator, check.expr, rename.old_name, rename.new_name);
                const updated_text = try replace_name_in_sql(
                    allocator,
                    check.text,
                    rename.old_name,
                    rename.new_name,
                );
                allocator.free(check.text);
                check.text = updated_text;
            }
            for (table.columns) |*column| {
                if (column.generated_expr) |expr| {
                    try rename_column_in_expr(allocator, expr, rename.old_name, rename.new_name);
                }
                if (column.default_expr) |expr| {
                    try rename_column_in_expr(allocator, expr, rename.old_name, rename.new_name);
                }
            }
            for (table.foreign_keys) |*foreign_key| {
                for (foreign_key.columns) |*column_name| {
                    if (std.ascii.eqlIgnoreCase(column_name.*, rename.old_name)) {
                        allocator.free(column_name.*);
                        column_name.* = try allocator.dupe(u8, rename.new_name);
                    }
                }
            }
            for (database.tables.items) |*other| {
                for (other.foreign_keys) |*foreign_key| {
                    if (!std.ascii.eqlIgnoreCase(foreign_key.ref_table, table.name)) {
                        continue;
                    }
                    for (foreign_key.ref_columns) |*column_name| {
                        if (std.ascii.eqlIgnoreCase(column_name.*, rename.old_name)) {
                            allocator.free(column_name.*);
                            column_name.* = try allocator.dupe(u8, rename.new_name);
                        }
                    }
                }
            }
            for (database.indexes.items) |*index| {
                if (!std.ascii.eqlIgnoreCase(index.table_name, table.name)) {
                    continue;
                }
                for (index.columns) |*index_column| {
                    if (index_column.name) |name| {
                        if (std.ascii.eqlIgnoreCase(name, rename.old_name)) {
                            allocator.free(name);
                            index_column.name = try allocator.dupe(u8, rename.new_name);
                        }
                    }
                    if (index_column.expr) |expr| {
                        try rename_column_in_expr(
                            allocator,
                            expr,
                            rename.old_name,
                            rename.new_name,
                        );
                    }
                }
                if (index.where_expr) |where_expr| {
                    try rename_column_in_expr(
                        allocator,
                        where_expr,
                        rename.old_name,
                        rename.new_name,
                    );
                }
                if (index.sql) |sql| {
                    const updated = try replace_name_in_sql(
                        allocator,
                        sql,
                        rename.old_name,
                        rename.new_name,
                    );
                    allocator.free(sql);
                    index.sql = updated;
                }
            }
        },
        .drop_column => |drop| {
            const position = find_table(database, drop.schema, drop.name) orelse {
                return fail(database, 1, "no such table: {s}", .{drop.name});
            };
            const table = &database.tables.items[position];
            if (table.is_view) {
                return fail(database, 1, "cannot alter view {s}", .{drop.name});
            }
            const column_index = table_column_index(table, drop.column) orelse {
                return fail(database, 1, "no such column: \"{s}\"", .{drop.column});
            };
            if (table.columns.len <= 1) {
                return fail(database, 1, "cannot drop column \"{s}\": no other columns exist", .{
                    drop.column,
                });
            }
            if (table.columns[column_index].primary_key > 0) {
                return fail(database, 1, "cannot drop column \"{s}\": primary key", .{
                    drop.column,
                });
            }
            if (table.columns[column_index].unique) {
                return fail(database, 1, "cannot drop column \"{s}\": unique constraint", .{
                    drop.column,
                });
            }
            for (database.indexes.items) |*index| {
                if (!std.ascii.eqlIgnoreCase(index.table_name, table.name)) {
                    continue;
                }
                for (index.columns) |index_column| {
                    if (index_column.name) |name| {
                        if (std.ascii.eqlIgnoreCase(name, drop.column)) {
                            return fail(
                                database,
                                1,
                                "error in index {s} after drop column: no such column: {s}",
                                .{ index.name, drop.column },
                            );
                        }
                    }
                }
            }
            var edited_sql: ?[]u8 = null;
            errdefer if (edited_sql) |held| allocator.free(held);
            if (table.sql) |sql| {
                edited_sql = try remove_column_from_sql(
                    database,
                    sql,
                    table.columns.len,
                    column_index,
                );
            }
            var removed_column = table.columns[column_index];
            const new_columns = try allocator.alloc(Column, table.columns.len - 1);
            @memcpy(new_columns[0..column_index], table.columns[0..column_index]);
            @memcpy(
                new_columns[column_index..],
                table.columns[column_index + 1 ..],
            );
            allocator.free(table.columns);
            table.columns = new_columns;
            column_deinit(allocator, &removed_column);
            for (table.rows.items) |*row| {
                value_deinit(allocator, row.values[column_index]);
                const new_values = try allocator.alloc(Value, row.values.len - 1);
                @memcpy(new_values[0..column_index], row.values[0..column_index]);
                @memcpy(new_values[column_index..], row.values[column_index + 1 ..]);
                allocator.free(row.values);
                row.values = new_values;
            }
            if (edited_sql) |edited| {
                // The column's own CHECK constraints go with it, as SQLite's reparse of the
                // edited text drops them, so the checks are read again from the new text.
                const parsed = try parse_schema_sql(database, edited);
                defer parsed_statement_deinit(allocator, parsed);
                switch (parsed.kind) {
                    .create_table => |*create| {
                        for (table.checks) |check| {
                            if (check.name) |check_name| {
                                allocator.free(check_name);
                            }
                            expr_deinit(allocator, check.expr);
                            allocator.free(check.text);
                        }
                        allocator.free(table.checks);
                        table.checks = create.table.checks;
                        create.table.checks = try allocator.alloc(Check, 0);
                    },
                    else => {},
                }
                edited_sql = null;
                if (table.sql) |sql| {
                    allocator.free(sql);
                }
                table.sql = edited;
            } else {
                const rebuilt = try build_create_table_sql(allocator, table);
                if (table.sql) |sql| {
                    allocator.free(sql);
                }
                table.sql = rebuilt;
            }
        },
    }
    database.schema_cookie += 1;
    mark_dirty(database);
}

//
// Returns whether an expression is constant for a column default: literals and operators
// over them, with no column, parameter or function call but the current time keywords count
// as non-constant there.
//
pub fn expr_is_constant(expr: *const Expr) bool {
    assert(@sizeOf(Expr) > 0);
    assert(@alignOf(Expr) >= 1);
    switch (expr.*) {
        .literal => return true,
        .unary => |node| return expr_is_constant(node.operand),
        .binary => |node| {
            return expr_is_constant(node.left) and expr_is_constant(node.right);
        },
        .cast => |node| return expr_is_constant(node.operand),
        .collate => |node| return expr_is_constant(node.operand),
        else => return false,
    }
}

//
// Where the column definitions of CREATE TABLE text stand, as SQLite's ALTER TABLE reads
// them: the offset each of the first `column_count` definitions starts at, and the offset a
// new column goes at, which is the comma before the table constraints, or the closing
// parenthesis of the list when there are none. Null means the text has no column list. The
// caller frees starts.
//
pub const ColumnListLayout = struct {
    starts: []usize,
    add_offset: usize,
};

//
// Reads the layout of CREATE TABLE text's column list from its tokens, so a parenthesis or
// comma inside a string, a quoted name or a nested expression is not taken for the list's.
//
pub fn column_list_layout(
    database: *Database,
    sql: []const u8,
    column_count: usize,
) Error!?ColumnListLayout {
    assert(sql.len > 0);
    assert(column_count < 1000000);
    const allocator = database.allocator;
    const tokens = try tokenize(database, sql);
    defer tokens_deinit(allocator, tokens);
    var starts: std.ArrayList(usize) = .empty;
    errdefer starts.deinit(allocator);
    var depth: usize = 0;
    var item_starts_next = false;
    var constraint_comma: ?usize = null;
    var items: usize = 0;
    for (tokens) |token| {
        if (token.kind == .end) {
            break;
        }
        const is_symbol = token.kind == .symbol;
        if (is_symbol and std.mem.eql(u8, token.text, "(")) {
            depth += 1;
            if (depth == 1) {
                item_starts_next = true;
                continue;
            }
        }
        if (is_symbol and std.mem.eql(u8, token.text, ")")) {
            if (depth == 1) {
                const add_offset = constraint_comma orelse token.start;
                if (starts.items.len < column_count) {
                    starts.deinit(allocator);
                    return null;
                }
                return .{ .starts = try starts.toOwnedSlice(allocator), .add_offset = add_offset };
            }
            depth -|= 1;
            continue;
        }
        if (depth != 1) {
            continue;
        }
        if (is_symbol and std.mem.eql(u8, token.text, ",")) {
            if (items == column_count and constraint_comma == null) {
                constraint_comma = token.start;
            }
            item_starts_next = true;
            continue;
        }
        if (item_starts_next) {
            item_starts_next = false;
            if (items < column_count) {
                try starts.append(allocator, token.start);
            }
            items += 1;
        }
    }
    starts.deinit(allocator);
    return null;
}

//
// Inserts a column definition into CREATE TABLE text where SQLite's ADD COLUMN puts it:
// after the last of the table's `column_count` columns, before any table constraint. The
// caller frees the result.
//
pub fn insert_column_into_sql(
    database: *Database,
    sql: []const u8,
    column_count: usize,
    definition: []const u8,
) Error![]u8 {
    assert(sql.len > 0);
    assert(definition.len > 0);
    const allocator = database.allocator;
    const layout = (try column_list_layout(database, sql, column_count)) orelse {
        return allocator.dupe(u8, sql);
    };
    defer allocator.free(layout.starts);
    return std.fmt.allocPrint(allocator, "{s}, {s}{s}", .{
        sql[0..layout.add_offset],
        definition,
        sql[layout.add_offset..],
    });
}

//
// Removes column `column_index` of `column_count` from CREATE TABLE text as SQLite's DROP
// COLUMN does: a column before the last goes up to where the next one starts, and the last
// goes from the comma before it up to where a new column would go, so the table constraints
// stay. Null means the text has no column list to edit. The caller frees the result.
//
pub fn remove_column_from_sql(
    database: *Database,
    sql: []const u8,
    column_count: usize,
    column_index: usize,
) Error!?[]u8 {
    assert(column_index < column_count);
    const allocator = database.allocator;
    const layout = (try column_list_layout(database, sql, column_count)) orelse return null;
    defer allocator.free(layout.starts);
    if (column_index + 1 < column_count) {
        return try std.fmt.allocPrint(allocator, "{s}{s}", .{
            sql[0..layout.starts[column_index]],
            sql[layout.starts[column_index + 1]..],
        });
    }
    var start = layout.starts[column_index];
    while (start > 0 and sql[start] != ',') {
        start -= 1;
    }
    return try std.fmt.allocPrint(allocator, "{s}{s}", .{
        sql[0..start],
        sql[layout.add_offset..],
    });
}

//
// Describes a statement kind: the result columns it gives, validating what preparation
// validates in SQLite. Data-changing statements describe their returning columns and schema
// statements describe none.
//
pub fn describe_statement_kind(
    env: *const EvalEnv,
    kind: *const StmtKind,
) Error!Relation {
    assert(@sizeOf(StmtKind) > 0);
    assert(env.database.page_size >= 512);
    const allocator = env.database.allocator;
    switch (kind.*) {
        .select => |select| return describe_select(env, select, null),
        .insert => |*insert| {
            var cte_env = try cte_describe_env(env, insert.ctes, insert.recursive);
            cte_env.env.ctes = &cte_env.scope;
            cte_env.scope.entries = cte_env.entries.items;
            defer cte_env.deinit(allocator);
            return describe_insert(&cte_env.env, insert);
        },
        .update => |*update| {
            var cte_env = try cte_describe_env(env, update.ctes, update.recursive);
            cte_env.env.ctes = &cte_env.scope;
            cte_env.scope.entries = cte_env.entries.items;
            defer cte_env.deinit(allocator);
            return describe_update(&cte_env.env, update);
        },
        .delete => |*delete| {
            var cte_env = try cte_describe_env(env, delete.ctes, delete.recursive);
            cte_env.env.ctes = &cte_env.scope;
            cte_env.scope.entries = cte_env.entries.items;
            defer cte_env.deinit(allocator);
            return describe_delete(&cte_env.env, delete);
        },
        .pragma => |*pragma| {
            return describe_pragma(env, pragma);
        },
        .explain => |explain| {
            var described = try describe_statement_kind(env, &explain.inner.kind);
            relation_deinit(allocator, &described);
            if (explain.query_plan) {
                return relation_with_columns(
                    allocator,
                    "",
                    &.{ "id", "parent", "notused", "detail" },
                );
            }
            return relation_with_columns(
                allocator,
                "",
                &.{ "addr", "opcode", "p1", "p2", "p3", "p4", "p5", "comment" },
            );
        },
        .create_table => |*create| {
            if (create.as_select) |select| {
                var described = try describe_select(env, select, null);
                relation_deinit(allocator, &described);
            } else {
                if (!create.if_not_exists or
                    !schema_name_taken(
                        env.database,
                        create.table.schema_name,
                        create.table.name,
                    ))
                {
                    try validate_create_table(env, &create.table);
                }
            }
            return relation_with_columns(allocator, "", &.{});
        },
        .create_index => |*create| {
            if (find_table(env.database, null, create.index.table_name) == null) {
                if (!create.if_not_exists) {
                    return fail(env.database, 1, "no such table: {s}", .{
                        create.index.table_name,
                    });
                }
            }
            return relation_with_columns(allocator, "", &.{});
        },
        .create_view => |*create| {
            var described = try describe_select(env, create.select, null);
            relation_deinit(allocator, &described);
            return relation_with_columns(allocator, "", &.{});
        },
        else => return relation_with_columns(allocator, "", &.{}),
    }
}

//
// An evaluation environment carrying described common table expressions for a data-changing
// statement, with the relations it owns freed together.
//
pub const CteDescribeEnv = struct {
    env: EvalEnv,
    scope: CteEnv,
    entries: std.ArrayList(CteEntry),
    relations: std.ArrayList(Relation),

    //
    // Frees the described relations and lists this environment owns.
    //
    pub fn deinit(self: *CteDescribeEnv, allocator: std.mem.Allocator) void {
        assert(@sizeOf(CteDescribeEnv) > 0);
        assert(self.entries.items.len == self.relations.items.len);
        for (self.relations.items) |*relation| {
            relation_deinit(allocator, relation);
        }
        self.relations.deinit(allocator);
        self.entries.deinit(allocator);
    }
};

//
// Builds an environment where the common table expressions of a statement describe in order,
// so its clauses can name them during validation.
//
pub fn cte_describe_env(
    env: *const EvalEnv,
    ctes: []const Cte,
    recursive: bool,
) Error!CteDescribeEnv {
    assert(env.database.page_size >= 512);
    assert(ctes.len < 1000000);
    const allocator = env.database.allocator;
    var result = CteDescribeEnv{
        .env = .{
            .database = env.database,
            .bindings = env.bindings,
            .ctes = null,
        },
        .scope = .{
            .entries = &.{},
            .outer = env.ctes,
        },
        .entries = .empty,
        .relations = .empty,
    };
    errdefer result.deinit(allocator);
    try result.entries.ensureTotalCapacity(allocator, ctes.len);
    try result.relations.ensureTotalCapacity(allocator, ctes.len);
    result.env.ctes = &result.scope;
    for (ctes) |*cte| {
        result.scope.entries = result.entries.items;
        var described: Relation = undefined;
        if (recursive and cte.select.cores.len > 1) {
            described = try describe_select_core(&result.env, &cte.select.cores[0], null);
        } else {
            described = try describe_select(&result.env, cte.select, null);
        }
        errdefer relation_deinit(allocator, &described);
        try apply_cte_column_names(allocator, &described, cte);
        try result.relations.append(allocator, described);
        try result.entries.append(allocator, .{
            .name = cte.name,
            .relation = &result.relations.items[result.relations.items.len - 1],
        });
    }
    result.scope.entries = result.entries.items;
    return result;
}

//
// An evaluation environment carrying materialised common table expressions for a
// data-changing statement execution, freed together after it.
//
pub const CteExecuteEnv = struct {
    env: EvalEnv,
    scope: CteEnv,
    entries: std.ArrayList(CteEntry),
    relations: std.ArrayList(Relation),

    //
    // Frees the materialised relations and lists this environment owns.
    //
    pub fn deinit(self: *CteExecuteEnv, allocator: std.mem.Allocator) void {
        assert(@sizeOf(CteExecuteEnv) > 0);
        assert(self.entries.items.len == self.relations.items.len);
        for (self.relations.items) |*relation| {
            relation_deinit(allocator, relation);
        }
        self.relations.deinit(allocator);
        self.entries.deinit(allocator);
    }
};

//
// Builds an environment where the common table expressions of a statement materialise in
// order for its execution.
//
pub fn cte_execute_env(
    env: *const EvalEnv,
    ctes: []const Cte,
    recursive: bool,
) Error!CteExecuteEnv {
    assert(env.database.page_size >= 512);
    assert(ctes.len < 1000000);
    const allocator = env.database.allocator;
    var result = CteExecuteEnv{
        .env = .{
            .database = env.database,
            .bindings = env.bindings,
            .ctes = null,
        },
        .scope = .{
            .entries = &.{},
            .outer = env.ctes,
        },
        .entries = .empty,
        .relations = .empty,
    };
    errdefer result.deinit(allocator);
    try result.entries.ensureTotalCapacity(allocator, ctes.len);
    try result.relations.ensureTotalCapacity(allocator, ctes.len);
    result.env.ctes = &result.scope;
    for (ctes) |*cte| {
        result.scope.entries = result.entries.items;
        var relation = try execute_cte(&result.env, recursive, cte, null, &result.scope);
        errdefer relation_deinit(allocator, &relation);
        try apply_cte_column_names(allocator, &relation, cte);
        try result.relations.append(allocator, relation);
        try result.entries.append(allocator, .{
            .name = cte.name,
            .relation = &result.relations.items[result.relations.items.len - 1],
        });
    }
    result.scope.entries = result.entries.items;
    return result;
}

//
// Describes a pragma statement result columns without running it, so preparing a pragma
// that writes a setting changes no state until it steps.
//
pub fn describe_pragma(env: *const EvalEnv, pragma: *const PragmaStmt) Error!Relation {
    assert(pragma.name.len > 0);
    assert(env.database.page_size >= 512);
    const allocator = env.database.allocator;
    const name = pragma.name;
    const inspection = [_]struct {
        name: []const u8,
        columns: []const []const u8,
    }{
        .{
            .name = "table_info",
            .columns = &.{ "cid", "name", "type", "notnull", "dflt_value", "pk" },
        },
        .{
            .name = "table_xinfo",
            .columns = &.{
                "cid", "name", "type", "notnull", "dflt_value", "pk", "hidden",
            },
        },
        .{ .name = "index_list", .columns = &.{ "seq", "name", "unique", "origin", "partial" } },
        .{ .name = "index_info", .columns = &.{ "seqno", "cid", "name" } },
        .{ .name = "index_xinfo", .columns = &.{ "seqno", "cid", "name", "desc", "coll", "key" } },
        .{
            .name = "foreign_key_list",
            .columns = &.{
                "id", "seq", "table", "from", "to", "on_update", "on_delete", "match",
            },
        },
        .{ .name = "foreign_key_check", .columns = &.{ "table", "rowid", "parent", "fkid" } },
        .{ .name = "database_list", .columns = &.{ "seq", "name", "file" } },
        .{
            .name = "table_list",
            .columns = &.{ "schema", "name", "type", "ncol", "wr", "strict" },
        },
        .{ .name = "collation_list", .columns = &.{ "seq", "name" } },
        .{ .name = "compile_options", .columns = &.{"compile_option"} },
        .{
            .name = "function_list",
            .columns = &.{ "name", "builtin", "type", "enc", "narg", "flags" },
        },
        .{ .name = "module_list", .columns = &.{"name"} },
        .{ .name = "pragma_list", .columns = &.{"name"} },
        .{ .name = "wal_checkpoint", .columns = &.{ "busy", "log", "checkpointed" } },
    };
    for (inspection) |entry| {
        if (std.ascii.eqlIgnoreCase(name, entry.name)) {
            return relation_with_columns(allocator, "", entry.columns);
        }
    }
    if (std.ascii.eqlIgnoreCase(name, "integrity_check") or
        std.ascii.eqlIgnoreCase(name, "quick_check"))
    {
        return relation_with_columns(allocator, "", &.{name});
    }
    if (pragma.value != null) {
        if (std.ascii.eqlIgnoreCase(name, "journal_mode") or
            std.ascii.eqlIgnoreCase(name, "locking_mode"))
        {
            return relation_with_columns(allocator, "", &.{name});
        }
        return relation_with_columns(allocator, "", &.{});
    }
    const single_value = [_][]const u8{
        "user_version", "application_id", "schema_version", "page_size", "page_count",
        "encoding", "journal_mode", "foreign_keys", "case_sensitive_like",
    };
    for (single_value) |candidate| {
        if (std.ascii.eqlIgnoreCase(name, candidate)) {
            if (pragma.argument != null and
                !std.ascii.eqlIgnoreCase(name, "journal_mode"))
            {
                return relation_with_columns(allocator, "", &.{});
            }
            return relation_with_columns(allocator, "", &.{name});
        }
    }
    var default_value: Value = .null;
    if (stored_pragma_default(name, &default_value)) {
        if (pragma.argument != null and !std.ascii.eqlIgnoreCase(name, "locking_mode")) {
            return relation_with_columns(allocator, "", &.{});
        }
        return relation_with_columns(allocator, "", &.{name});
    }
    return relation_with_columns(allocator, "", &.{});
}

//
// Returns whether a statement kind only reads, for the readonly flag preparation records.
//
pub fn statement_kind_readonly(kind: *const StmtKind) bool {
    assert(@sizeOf(StmtKind) > 0);
    assert(@alignOf(StmtKind) >= 1);
    switch (kind.*) {
        .select, .explain, .empty => return true,
        .pragma => |*pragma| {
            if (pragma.value != null) {
                return false;
            }
            if (pragma.argument != null) {
                const setters = [_][]const u8{
                    "user_version", "application_id", "schema_version", "page_size",
                    "encoding", "journal_mode", "foreign_keys", "case_sensitive_like",
                    "synchronous", "temp_store", "cache_size", "busy_timeout",
                };
                for (setters) |setter| {
                    if (std.ascii.eqlIgnoreCase(pragma.name, setter)) {
                        return false;
                    }
                }
            }
            return true;
        },
        else => return false,
    }
}

//
// Builds a prepared statement from a parsed one: result columns describe and validate here,
// bindings start null and the readonly flag records. The statement owns the parsed form.

//
// Builds one public column description from a relation column, duplicating every string.
// The caller frees it with free_column_info.
//
pub fn column_info_build(allocator: std.mem.Allocator, column: *const RelCol) Error!ColumnInfo {
    assert(column.name.len > 0);
    assert(@sizeOf(ColumnInfo) > 0);
    const name = try allocator.dupe(u8, column.name);
    errdefer allocator.free(name);
    const column_name = try dupe_optional(allocator, column.column_name);
    errdefer if (column_name) |text| allocator.free(text);
    const table_name = try dupe_optional(allocator, column.table_name);
    errdefer if (table_name) |text| allocator.free(text);
    const database_name = try dupe_optional(allocator, column.database_name);
    errdefer if (database_name) |text| allocator.free(text);
    const type_name = try dupe_optional(allocator, column.type_name);
    return .{
        .name = name,
        .column = column_name,
        .table = table_name,
        .database = database_name,
        .type = type_name,
    };
}
//
pub fn make_statement(database: *Database, parsed: *ParsedStatement) Error!*Statement {
    assert(database.page_size >= 512);
    assert(parsed.source.len > 0);
    const allocator = database.allocator;
    errdefer parsed_statement_deinit(allocator, parsed);
    const bindings = try allocator.alloc(Value, parsed.param_names.len);
    for (bindings) |*binding| {
        binding.* = .null;
    }
    errdefer allocator.free(bindings);
    const bound = try allocator.alloc(bool, parsed.param_names.len);
    @memset(bound, false);
    errdefer allocator.free(bound);
    const env = EvalEnv{
        .database = database,
        .bindings = bindings,
        .ctes = null,
    };
    var described = try describe_statement_kind(&env, &parsed.kind);
    defer relation_deinit(allocator, &described);
    const columns_info = try allocator.alloc(ColumnInfo, described.cols.len);
    var filled: usize = 0;
    errdefer {
        for (columns_info[0..filled]) |info| {
            free_column_info(allocator, info);
        }
        allocator.free(columns_info);
    }
    for (described.cols) |*column| {
        columns_info[filled] = try column_info_build(allocator, column);
        filled += 1;
    }
    const statement = try allocator.create(Statement);
    statement.* = .{
        .database = database,
        .parsed = parsed,
        .bindings = bindings,
        .bound = bound,
        .columns_info = columns_info,
        .result_rows = .empty,
        .result_index = 0,
        .executed = false,
        .readonly_flag = statement_kind_readonly(&parsed.kind),
    };
    return statement;
}

//
// Prepares the first statement in a SQL text. Text holding no statement gives the error the
// module layer surfaces for an empty prepare.
//
pub fn database_prepare(database: *Database, sql: []const u8) Error!*Statement {
    assert(database.page_size >= 512);
    assert(sql.len < 100000000);
    const allocator = database.allocator;
    const tokens = try tokenize(database, sql);
    defer tokens_deinit(allocator, tokens);
    var parser = Parser{
        .database = database,
        .sql = sql,
        .tokens = tokens,
        .position = 0,
        .param_names = .empty,
        .param_occurrences = .empty,
        .statement_start = 0,
    };
    defer free_parser_params(&parser);
    const parsed = (try parse_next_statement(&parser)) orelse {
        return fail(database, 1, "The SQL query contains no statements.", .{});
    };
    return make_statement(database, parsed);
}

//
// Runs every statement in a SQL text in order, discarding rows and stopping at the first
// error. Empty text runs cleanly.
//
pub fn database_exec(database: *Database, sql: []const u8) Error!void {
    assert(database.page_size >= 512);
    assert(sql.len < 100000000);
    const allocator = database.allocator;
    const tokens = try tokenize(database, sql);
    defer tokens_deinit(allocator, tokens);
    var parser = Parser{
        .database = database,
        .sql = sql,
        .tokens = tokens,
        .position = 0,
        .param_names = .empty,
        .param_occurrences = .empty,
        .statement_start = 0,
    };
    defer free_parser_params(&parser);
    while (try parse_next_statement(&parser)) |parsed| {
        const statement = try make_statement(database, parsed);
        defer statement.destroy();
        while (try statement.step()) {}
    }
}

//
// Runs one statement kind, returning its result relation. A statement that changes rows
// counts them here unless a data-changing statement counted its own, and schema changes
// reset the changes count to zero as SQLite reports it.
//
pub fn execute_statement_kind(
    env: *const EvalEnv,
    kind: *const StmtKind,
    changes_out: *i64,
) Error!Relation {
    assert(@sizeOf(StmtKind) > 0);
    assert(env.database.page_size >= 512);
    const allocator = env.database.allocator;
    const database = env.database;
    switch (kind.*) {
        .empty => return relation_with_columns(allocator, "", &.{}),
        .select => |select| return execute_select(env, select, null),
        .insert => |*insert| {
            var cte_env = try cte_execute_env(env, insert.ctes, insert.recursive);
            cte_env.env.ctes = &cte_env.scope;
            cte_env.scope.entries = cte_env.entries.items;
            defer cte_env.deinit(allocator);
            const outcome = try execute_insert(&cte_env.env, insert);
            changes_out.* = outcome.changes;
            return outcome.relation;
        },
        .update => |*update| {
            var cte_env = try cte_execute_env(env, update.ctes, update.recursive);
            cte_env.env.ctes = &cte_env.scope;
            cte_env.scope.entries = cte_env.entries.items;
            defer cte_env.deinit(allocator);
            const outcome = try execute_update(&cte_env.env, update);
            changes_out.* = outcome.changes;
            return outcome.relation;
        },
        .delete => |*delete| {
            var cte_env = try cte_execute_env(env, delete.ctes, delete.recursive);
            cte_env.env.ctes = &cte_env.scope;
            cte_env.scope.entries = cte_env.entries.items;
            defer cte_env.deinit(allocator);
            const outcome = try execute_delete(&cte_env.env, delete);
            changes_out.* = outcome.changes;
            return outcome.relation;
        },
        .create_table => |*create| {
            try execute_create_table(env, create);
            return relation_with_columns(allocator, "", &.{});
        },
        .create_index => |*create| {
            try execute_create_index(env, create);
            return relation_with_columns(allocator, "", &.{});
        },
        .create_view => |*create| {
            try execute_create_view(env, create);
            return relation_with_columns(allocator, "", &.{});
        },
        .drop => |*drop| {
            try execute_drop(env, drop);
            return relation_with_columns(allocator, "", &.{});
        },
        .alter => |*alter| {
            try execute_alter(env, alter);
            return relation_with_columns(allocator, "", &.{});
        },
        .pragma => |*pragma| return execute_pragma(env, pragma),
        .begin => {
            try execute_begin(database);
            return relation_with_columns(allocator, "", &.{});
        },
        .commit => {
            try execute_commit(database);
            return relation_with_columns(allocator, "", &.{});
        },
        .rollback => |name| {
            try execute_rollback(database, name);
            return relation_with_columns(allocator, "", &.{});
        },
        .savepoint => |name| {
            try execute_savepoint(database, name);
            return relation_with_columns(allocator, "", &.{});
        },
        .release => |name| {
            try execute_release(database, name);
            return relation_with_columns(allocator, "", &.{});
        },
        .vacuum => {
            try execute_vacuum(env);
            return relation_with_columns(allocator, "", &.{});
        },
        .analyze => {
            try execute_analyze(env);
            return relation_with_columns(allocator, "", &.{});
        },
        .reindex => |name| {
            try execute_reindex(env, name);
            return relation_with_columns(allocator, "", &.{});
        },
        .explain => |explain| {
            return execute_explain(env, explain.inner, explain.query_plan);
        },
        .attach => {
            return fail(database, 1, "attached databases are not supported", .{});
        },
        .detach => {
            return fail(database, 1, "attached databases are not supported", .{});
        },
        .create_trigger => {
            return fail(database, 1, "triggers are not supported", .{});
        },
        .create_virtual_table => |module_name| {
            return fail(database, 1, "no such module: {s}", .{module_name});
        },
    }
}

//
// Returns an owned deep copy of a snapshot, which rollback to a savepoint restores while the
// savepoint itself stays on the stack for a later release or further rollback. The caller
// frees it with state_deinit or hands it to state_restore.
//
pub fn state_clone_of(allocator: std.mem.Allocator, state: *const State) Error!State {
    assert(state.page_size >= 512);
    assert(state.journal_mode.len > 0);
    var tables: std.ArrayList(Table) = .empty;
    errdefer {
        for (tables.items) |*table| {
            table_deinit(allocator, table);
        }
        tables.deinit(allocator);
    }
    try tables.ensureTotalCapacity(allocator, state.tables.items.len);
    for (state.tables.items) |*table| {
        tables.appendAssumeCapacity(try table_clone(allocator, table));
    }
    var indexes: std.ArrayList(Index) = .empty;
    errdefer {
        for (indexes.items) |*index| {
            index_deinit(allocator, index);
        }
        indexes.deinit(allocator);
    }
    try indexes.ensureTotalCapacity(allocator, state.indexes.items.len);
    for (state.indexes.items) |*index| {
        indexes.appendAssumeCapacity(try index_clone(allocator, index));
    }
    var triggers: std.ArrayList(Trigger) = .empty;
    errdefer {
        for (triggers.items) |*trigger| {
            trigger_deinit(allocator, trigger);
        }
        triggers.deinit(allocator);
    }
    try triggers.ensureTotalCapacity(allocator, state.triggers.items.len);
    for (state.triggers.items) |*trigger| {
        triggers.appendAssumeCapacity(try trigger_clone(allocator, trigger));
    }
    const journal_mode = try allocator.dupe(u8, state.journal_mode);
    return .{
        .tables = tables,
        .indexes = indexes,
        .triggers = triggers,
        .user_version = state.user_version,
        .application_id = state.application_id,
        .schema_cookie = state.schema_cookie,
        .page_size = state.page_size,
        .journal_mode = journal_mode,
        .foreign_keys = state.foreign_keys,
        .dirty = state.dirty,
        .last_rowid = state.last_rowid,
    };
}

//
// Frees one savepoint entry, its optional name and its snapshot.
//
pub fn savepoint_deinit(allocator: std.mem.Allocator, savepoint: *Savepoint) void {
    assert(savepoint.state.page_size >= 512);
    assert(savepoint.state.journal_mode.len > 0);
    if (savepoint.name) |name| {
        allocator.free(name);
    }
    state_deinit(allocator, &savepoint.state);
}

//
// Finds the innermost savepoint with a name and returns its stack position, or null when no
// savepoint carries the name. The unnamed transaction entry at the bottom never matches.
//
pub fn find_savepoint(database: *Database, name: []const u8) ?usize {
    assert(name.len > 0);
    assert(database.page_size >= 512);
    var index = database.savepoints.items.len;
    while (index > 0) {
        index -= 1;
        if (database.savepoints.items[index].name) |savepoint_name| {
            if (std.ascii.eqlIgnoreCase(savepoint_name, name)) {
                return index;
            }
        }
    }
    return null;
}

//
// Opens a transaction, pushing the unnamed snapshot a rollback restores. Beginning inside a
// transaction is the error SQLite reports.
//
pub fn execute_begin(database: *Database) Error!void {
    assert(database.page_size >= 512);
    assert(database.schema_cookie >= 0);
    if (database.in_transaction) {
        return fail(database, 1, "cannot start a transaction within a transaction", .{});
    }
    const snapshot = try state_clone(database);
    errdefer {
        var copy = snapshot;
        state_deinit(database.allocator, &copy);
    }
    try database.savepoints.append(database.allocator, .{
        .name = null,
        .state = snapshot,
    });
    database.in_transaction = true;
    database.implicit_transaction = false;
}

//
// Commits the open transaction, dropping its snapshot and every savepoint inside it.
//
pub fn execute_commit(database: *Database) Error!void {
    assert(database.page_size >= 512);
    assert(database.schema_cookie >= 0);
    if (!database.in_transaction) {
        return fail(database, 1, "cannot commit - no transaction is active", .{});
    }
    clear_transaction_state(database);
}

//
// Rolls back the whole transaction, or to a named savepoint keeping it open for a later
// release or further work. Savepoints opened after the named one go away, as SQLite leaves
// them, and the named one stays.
//
pub fn execute_rollback(database: *Database, savepoint_name: ?[]const u8) Error!void {
    assert(database.page_size >= 512);
    assert(database.schema_cookie >= 0);
    const allocator = database.allocator;
    if (savepoint_name) |name| {
        const position = find_savepoint(database, name) orelse {
            return fail(database, 1, "no such savepoint: {s}", .{name});
        };
        const snapshot = try state_clone_of(
            allocator,
            &database.savepoints.items[position].state,
        );
        while (database.savepoints.items.len > position + 1) {
            var savepoint = database.savepoints.pop().?;
            savepoint_deinit(allocator, &savepoint);
        }
        state_restore(database, snapshot);
        return;
    }
    if (!database.in_transaction) {
        return fail(database, 1, "cannot rollback - no transaction is active", .{});
    }
    if (database.savepoints.items.len > 0) {
        const snapshot = try state_clone_of(
            allocator,
            &database.savepoints.items[0].state,
        );
        clear_transaction_state(database);
        state_restore(database, snapshot);
        return;
    }
    clear_transaction_state(database);
}

//
// Opens a savepoint, starting an implicit transaction when none is open, as SQLite does. A
// savepoint may reuse a name already on the stack; the innermost one answers to it.
//
pub fn execute_savepoint(database: *Database, name: []const u8) Error!void {
    assert(name.len > 0);
    assert(database.page_size >= 512);
    const allocator = database.allocator;
    if (!database.in_transaction) {
        const snapshot = try state_clone(database);
        errdefer {
            var copy = snapshot;
            state_deinit(allocator, &copy);
        }
        try database.savepoints.append(allocator, .{
            .name = null,
            .state = snapshot,
        });
        database.in_transaction = true;
        database.implicit_transaction = true;
    }
    const owned_name = try allocator.dupe(u8, name);
    errdefer allocator.free(owned_name);
    const snapshot = try state_clone(database);
    errdefer {
        var copy = snapshot;
        state_deinit(allocator, &copy);
    }
    try database.savepoints.append(allocator, .{
        .name = owned_name,
        .state = snapshot,
    });
}

//
// Releases a savepoint and every savepoint opened after it. Releasing the outermost
// savepoint of an implicit transaction commits it; inside an explicit transaction the
// transaction itself stays open.
//
pub fn execute_release(database: *Database, name: []const u8) Error!void {
    assert(name.len > 0);
    assert(database.page_size >= 512);
    const allocator = database.allocator;
    const position = find_savepoint(database, name) orelse {
        return fail(database, 1, "no such savepoint: {s}", .{name});
    };
    while (database.savepoints.items.len > position) {
        var savepoint = database.savepoints.pop().?;
        savepoint_deinit(allocator, &savepoint);
    }
    if (database.implicit_transaction and database.savepoints.items.len <= 1) {
        clear_transaction_state(database);
    }
}

//
// Drops every transaction snapshot and savepoint, closing any open transaction.
//
pub fn clear_transaction_state(database: *Database) void {
    assert(database.page_size >= 512);
    assert(database.schema_cookie >= 0);
    const allocator = database.allocator;
    for (database.savepoints.items) |*savepoint| {
        savepoint_deinit(allocator, savepoint);
    }
    database.savepoints.clearRetainingCapacity();
    database.in_transaction = false;
    database.implicit_transaction = false;
}

//
// Runs a vacuum: an in-memory rewrite that keeps the content and counts as a schema-cookie
// change, refusing inside a transaction as SQLite does.
//
pub fn execute_vacuum(env: *const EvalEnv) Error!void {
    assert(env.database.page_size >= 512);
    assert(env.database.schema_cookie >= 0);
    const database = env.database;
    if (database.in_transaction) {
        return fail(database, 1, "cannot VACUUM from within a transaction", .{});
    }
    for (database.tables.items) |*table| {
        if (std.mem.startsWith(u8, table.name, "sqlite_stat")) {
            for (table.rows.items) |*row| {
                row_deinit(database.allocator, row);
            }
            table.rows.clearRetainingCapacity();
            table.max_rowid = 0;
        }
    }
    database.schema_cookie += 1;
    mark_dirty(database);
}

//
// Runs an analyze: statistics tables are created empty, which is all a reader of them needs
// from this engine.
//
pub fn execute_analyze(env: *const EvalEnv) Error!void {
    assert(env.database.page_size >= 512);
    assert(env.database.schema_cookie >= 0);
    const database = env.database;
    if (find_table(database, "main", "sqlite_stat1") == null) {
        try database.tables.append(database.allocator, try make_stat_table(database));
        database.schema_cookie += 1;
        mark_dirty(database);
    }
}

//
// Builds the sqlite_stat1 table analyze creates, with its schema text and no rows.
//
pub fn make_stat_table(database: *Database) Error!Table {
    assert(database.page_size >= 512);
    assert(database.schema_cookie >= 0);
    const allocator = database.allocator;
    const columns = try allocator.alloc(Column, 3);
    var filled: usize = 0;
    errdefer {
        for (columns[0..filled]) |*column| {
            column_deinit(allocator, column);
        }
        allocator.free(columns);
    }
    const names = [_][]const u8{ "tbl", "idx", "stat" };
    for (names) |name| {
        columns[filled] = .{
            .name = try allocator.dupe(u8, name),
            .type_name = null,
            .affinity = .blob,
            .not_null = false,
            .primary_key = 0,
            .unique = false,
            .autoincrement = false,
            .default_expr = null,
            .default_text = null,
            .generated_expr = null,
            .generated_stored = false,
            .collation = try allocator.dupe(u8, "BINARY"),
            .hidden = false,
        };
        filled += 1;
    }
    return .{
        .schema_name = try allocator.dupe(u8, "main"),
        .name = try allocator.dupe(u8, "sqlite_stat1"),
        .columns = columns,
        .checks = &.{},
        .foreign_keys = &.{},
        .rows = .empty,
        .root_page = database.next_root_page,
        .without_rowid = false,
        .strict = false,
        .is_view = false,
        .view_select = null,
        .sql = try allocator.dupe(
            u8,
            "CREATE TABLE sqlite_stat1(tbl,idx,stat)",
        ),
        .max_rowid = 0,
    };
}

//
// Runs a reindex, which rebuilds no structure in memory because indexes derive from rows. A named
// target must stand in the schema.
//
pub fn execute_reindex(env: *const EvalEnv, name: ?[]const u8) Error!void {
    assert(env.database.page_size >= 512);
    assert(env.database.schema_cookie >= 0);
    const database = env.database;
    if (name) |target| {
        const table_found = find_table(database, null, target) != null;
        const index_found = find_index(database, target) != null;
        if (!table_found and !index_found) {
            return fail(database, 1, "unable to identify the object to be reindexed", .{});
        }
    }
    mark_dirty(database);
}

//
// Answers an explain statement with plausible plan rows naming the tables the inner
// statement reads, with id, parent, notused and detail columns, or opcode columns for a plain
// explain.
//
pub fn execute_explain(
    env: *const EvalEnv,
    inner: *ParsedStatement,
    query_plan: bool,
) Error!Relation {
    assert(@sizeOf(ParsedStatement) > 0);
    assert(env.database.page_size >= 512);
    const allocator = env.database.allocator;
    var described = try describe_statement_kind(env, &inner.kind);
    relation_deinit(allocator, &described);
    if (!query_plan) {
        var relation = try relation_with_columns(
            allocator,
            "",
            &.{ "addr", "opcode", "p1", "p2", "p3", "p4", "p5", "comment" },
        );
        errdefer relation_deinit(allocator, &relation);
        const opcodes = [_][]const u8{
            "Init", "OpenRead", "Rewind", "Column", "ResultRow", "Next", "Halt",
        };
        for (opcodes, 0..) |opcode, index| {
            const values = try allocator.alloc(Value, 8);
            errdefer values_deinit(allocator, values);
            values[0] = .{ .integer = @intCast(index) };
            values[1] = .{ .text = try allocator.dupe(u8, opcode) };
            values[2] = .{ .integer = 0 };
            values[3] = .{ .integer = 0 };
            values[4] = .{ .integer = 0 };
            values[5] = .null;
            values[6] = .{ .integer = 0 };
            values[7] = .{ .text = try allocator.dupe(u8, "") };
            try relation.rows.append(allocator, values);
        }
        return relation;
    }
    var relation = try relation_with_columns(
        allocator,
        "",
        &.{ "id", "parent", "notused", "detail" },
    );
    errdefer relation_deinit(allocator, &relation);
    var tables: std.ArrayList([]const u8) = .empty;
    defer tables.deinit(allocator);
    try collect_statement_tables(&inner.kind, &tables, allocator);
    if (tables.items.len == 0) {
        const values = try allocator.alloc(Value, 4);
        errdefer values_deinit(allocator, values);
        values[0] = .{ .integer = 2 };
        values[1] = .{ .integer = 0 };
        values[2] = .{ .integer = 0 };
        values[3] = .{ .text = try allocator.dupe(u8, "SCAN CONSTANT ROW") };
        try relation.rows.append(allocator, values);
        return relation;
    }
    for (tables.items, 0..) |table_name, index| {
        const values = try allocator.alloc(Value, 4);
        errdefer values_deinit(allocator, values);
        values[0] = .{ .integer = @intCast(index + 2) };
        values[1] = .{ .integer = 0 };
        values[2] = .{ .integer = 0 };
        values[3] = .{ .text = try std.fmt.allocPrint(allocator, "SCAN {s}", .{table_name}) };
        try relation.rows.append(allocator, values);
    }
    return relation;
}

//
// Collects the table names a statement reads or writes, for explain plan rows.
//
pub fn collect_statement_tables(
    kind: *const StmtKind,
    tables: *std.ArrayList([]const u8),
    allocator: std.mem.Allocator,
) Error!void {
    assert(@sizeOf(StmtKind) > 0);
    assert(tables.items.len < 1000000);
    switch (kind.*) {
        .select => |select| try collect_select_tables(select, tables, allocator),
        .insert => |*insert| try tables.append(allocator, insert.name),
        .update => |*update| try tables.append(allocator, update.name),
        .delete => |*delete| try tables.append(allocator, delete.name),
        else => {},
    }
}

//
// Collects the table names a select reads, through its cores and subqueries in the from
// clause.
//
pub fn collect_select_tables(
    select: *const Select,
    tables: *std.ArrayList([]const u8),
    allocator: std.mem.Allocator,
) Error!void {
    assert(@sizeOf(Select) > 0);
    assert(select.cores.len < 1000000);
    for (select.ctes) |*cte| {
        try collect_select_tables(cte.select, tables, allocator);
    }
    for (select.cores) |*core| {
        if (core.from) |from| {
            try collect_from_tables(from, tables, allocator);
        }
    }
}

//
// Collects the table names one from node reads, through joins and subqueries.
//
pub fn collect_from_tables(
    node: *const FromNode,
    tables: *std.ArrayList([]const u8),
    allocator: std.mem.Allocator,
) Error!void {
    assert(@sizeOf(FromNode) > 0);
    assert(tables.items.len < 1000000);
    switch (node.*) {
        .table => |table| try tables.append(allocator, table.name),
        .subquery => |subquery| try collect_select_tables(subquery.select, tables, allocator),
        .join => |join| {
            try collect_from_tables(join.left, tables, allocator);
            try collect_from_tables(join.right, tables, allocator);
        },
    }
}

//
// Runs a prepared statement whole on its first step and keeps the rows for stepping. A
// failure of a statement that changed rows part way restores the snapshot taken before it
// ran, so the statement stays atomic inside or outside a transaction. The changes counts
// follow the statement kind, as SQLite reports them.
//
pub fn statement_execute(statement: *Statement) Error!void {
    assert(statement.database.page_size >= 512);
    assert(statement.bindings.len == statement.bound.len);
    const database = statement.database;
    const allocator = database.allocator;
    statement_clear_results(statement);
    statement.result_index = 0;
    const kind = &statement.parsed.kind;
    const transactional = switch (kind.*) {
        .begin, .commit, .rollback, .savepoint, .release => false,
        else => true,
    };
    var snapshot: ?State = null;
    if (transactional and !statement_kind_readonly(kind)) {
        snapshot = try state_clone(database);
    }
    defer {
        if (snapshot) |*taken| {
            state_deinit(allocator, taken);
        }
    }
    const env = EvalEnv{
        .database = database,
        .bindings = statement.bindings,
        .ctes = null,
    };
    var changes: i64 = 0;
    const relation = execute_statement_kind(&env, kind, &changes) catch |err| {
        if (snapshot) |taken| {
            snapshot = null;
            state_restore(database, taken);
        }
        return err;
    };
    var result = relation;
    defer relation_deinit(allocator, &result);
    statement.result_rows.deinit(allocator);
    statement.result_rows = result.rows;
    result.rows = .empty;
    statement.result_index = 0;
    switch (kind.*) {
        .insert, .update, .delete => {
            mark_dirty(database);
            database.changes_last = changes;
            database.changes_sql = changes;
            database.total_changes_count += changes;
        },
        .create_table, .create_index, .create_view, .drop, .alter => {
            database.changes_last = 0;
            database.changes_sql = 0;
        },
        else => {},
    }
}


//
// Returns the value of a pragma argument or assigned value: a bare or
// quoted name stands for itself as text, as SQLite reads PRAGMA
// table_info(t) and PRAGMA journal_mode=WAL, and any other expression
// evaluates as usual.
//
pub fn pragma_argument_value(env: *const EvalEnv, expr: *const Expr) Error!Value {
    assert(env.database.page_size >= 512);
    assert(@intFromEnum(std.meta.activeTag(expr.*)) < 32);
    if (expr.* == .column and expr.column.table == null) {
        const name = expr.column.name;
        const owned = try env.database.allocator.dupe(u8, name);
        return .{ .text = owned };
    }
    return eval_expr(env, null, expr);
}

//
// Runs a pragma statement: its argument or assigned value evaluates first, then the pragma
// rows builder reads or writes the setting it names.
//
pub fn execute_pragma(env: *const EvalEnv, pragma: *const PragmaStmt) Error!Relation {
    assert(pragma.name.len > 0);
    assert(env.database.page_size >= 512);
    const allocator = env.database.allocator;
    var argument: ?Value = null;
    defer if (argument) |value| value_deinit(allocator, value);
    var assignment = false;
    if (pragma.value) |expr| {
        argument = try pragma_argument_value(env, expr);
        assignment = true;
    } else {
        if (pragma.argument) |expr| {
            argument = try pragma_argument_value(env, expr);
        }
    }
    return pragma_rows(env, pragma.name, argument, assignment, "");
}

//
// Returns how many bytes a SQLite varint of a value takes, from one to nine.
//
pub fn varint_len(value: u64) usize {
    assert(@sizeOf(u64) == 8);
    assert(@alignOf(u64) >= 1);
    if (value < 0x80) {
        return 1;
    }
    if (value < 0x4000) {
        return 2;
    }
    if (value < 0x200000) {
        return 3;
    }
    if (value < 0x10000000) {
        return 4;
    }
    if (value < 0x800000000) {
        return 5;
    }
    if (value < 0x40000000000) {
        return 6;
    }
    if (value < 0x2000000000000) {
        return 7;
    }
    if (value < 0x100000000000000) {
        return 8;
    }
    return 9;
}

//
// Appends a SQLite varint to a byte list: seven bits a byte with the high bit marking every
// byte but the last, and a ninth byte holding eight bits when the value needs it.
//
pub fn append_varint(
    allocator: std.mem.Allocator,
    out: *std.ArrayList(u8),
    value: u64,
) Error!void {
    assert(@sizeOf(u64) == 8);
    assert(out.items.len < 100000000);
    const length = varint_len(value);
    if (length == 9) {
        var rest = value >> 8;
        var bytes: [9]u8 = undefined;
        bytes[8] = @truncate(value);
        var index: usize = 8;
        while (index > 0) {
            index -= 1;
            bytes[index] = @as(u8, @truncate(rest & 0x7f)) | 0x80;
            rest >>= 7;
        }
        try out.appendSlice(allocator, &bytes);
        return;
    }
    var shift: u6 = @intCast((length - 1) * 7);
    var remaining = length;
    while (remaining > 0) {
        remaining -= 1;
        var byte: u8 = @truncate((value >> shift) & 0x7f);
        if (remaining > 0) {
            byte |= 0x80;
        }
        try out.append(allocator, byte);
        if (shift >= 7) {
            shift -= 7;
        }
    }
}

//
// One varint read from a file image: its value and the bytes it occupied.
//
pub const VarintRead = struct {
    value: u64,
    length: usize,
};

//
// Reads a SQLite varint at an offset, or returns null when the bytes run out before it ends.
//
pub fn read_varint(bytes: []const u8, offset: usize) ?VarintRead {
    assert(offset <= bytes.len);
    assert(@sizeOf(u64) == 8);
    var value: u64 = 0;
    var index: usize = 0;
    while (index < 9) : (index += 1) {
        if (offset + index >= bytes.len) {
            return null;
        }
        const byte = bytes[offset + index];
        if (index == 8) {
            value = (value << 8) | byte;
            return .{
                .value = value,
                .length = 9,
            };
        }
        value = (value << 7) | (byte & 0x7f);
        if (byte & 0x80 == 0) {
            return .{
                .value = value,
                .length = index + 1,
            };
        }
    }
    return null;
}

//
// Returns the serial type a value takes in a record: the narrowest integer width that holds
// it, the special zero and one types, real, or a length-coded text or blob type.
//
pub fn serial_type(value: Value) u64 {
    assert(@intFromEnum(std.meta.activeTag(value)) <= 4);
    assert(value != .real or !std.math.isNan(value.real));
    switch (value) {
        .null => return 0,
        .integer => |number| {
            if (number == 0) {
                return 8;
            }
            if (number == 1) {
                return 9;
            }
            if (number >= -128 and number <= 127) {
                return 1;
            }
            if (number >= -32768 and number <= 32767) {
                return 2;
            }
            if (number >= -8388608 and number <= 8388607) {
                return 3;
            }
            if (number >= -2147483648 and number <= 2147483647) {
                return 4;
            }
            if (number >= -140737488355328 and number <= 140737488355327) {
                return 5;
            }
            return 6;
        },
        .real => return 7,
        .text => |text| return 13 + 2 * @as(u64, @intCast(text.len)),
        .blob => |blob| return 12 + 2 * @as(u64, @intCast(blob.len)),
    }
}

//
// Encodes values as a SQLite record: a header of serial types followed by the value bytes.
// The caller frees the result.
//
pub fn encode_record(allocator: std.mem.Allocator, values: []const Value) Error![]u8 {
    assert(values.len < 1000000);
    assert(@sizeOf(Value) > 0);
    var serial_bytes: usize = 0;
    for (values) |value| {
        serial_bytes += varint_len(serial_type(value));
    }
    var header_len = serial_bytes + 1;
    while (varint_len(@intCast(header_len)) + serial_bytes != header_len) {
        header_len = varint_len(@intCast(header_len)) + serial_bytes;
    }
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try append_varint(allocator, &out, @intCast(header_len));
    for (values) |value| {
        try append_varint(allocator, &out, serial_type(value));
    }
    for (values) |value| {
        switch (value) {
            .null => {},
            .integer => |number| {
                const kind = serial_type(value);
                if (kind >= 1 and kind <= 6) {
                    const widths = [_]usize{ 1, 2, 3, 4, 6, 8 };
                    const width = widths[kind - 1];
                    const bits: u64 = @bitCast(number);
                    var index = width;
                    while (index > 0) {
                        index -= 1;
                        const shift: u6 = @intCast(index * 8);
                        try out.append(allocator, @truncate(bits >> shift));
                    }
                }
            },
            .real => |number| {
                var bytes: [8]u8 = undefined;
                std.mem.writeInt(u64, &bytes, @bitCast(number), .big);
                try out.appendSlice(allocator, &bytes);
            },
            .text => |text| try out.appendSlice(allocator, text),
            .blob => |blob| try out.appendSlice(allocator, blob),
        }
    }
    return out.toOwnedSlice(allocator);
}

//
// Returns the error a malformed file image gives, with the corrupt result code.
//
pub fn corrupt_error(database: *Database) Error {
    assert(database.page_size >= 512);
    assert(database.journal_mode.len > 0);
    return fail(database, 11, "database disk image is malformed", .{});
}

//
// A file image being read: the bytes, the page size and count its header states and the
// reserved bytes at the end of each page.
//
pub const FileImage = struct {
    database: *Database,
    image: []const u8,
    page_size: u32,
    page_count: u32,
    reserved: u32,
};

//
// Returns the usable bytes of a page, before any reserved space at its end.
//
pub fn file_usable_size(image: *const FileImage) u32 {
    assert(image.page_size >= 512);
    assert(image.reserved < image.page_size);
    return image.page_size - image.reserved;
}

//
// Returns the bytes of one page by its one-based number, or the corrupt error when the
// number stands outside the image.
//
pub fn file_page(image: *const FileImage, page: u32) Error![]const u8 {
    assert(image.page_size >= 512);
    assert(image.page_count >= 1);
    if (page == 0 or page > image.page_count) {
        return corrupt_error(image.database);
    }
    const start = @as(usize, page - 1) * image.page_size;
    return image.image[start .. start + image.page_size];
}

//
// Reads a big-endian sixteen-bit number at an offset the caller has bounds-checked.
//
pub fn read_u16(bytes: []const u8, offset: usize) u16 {
    assert(offset + 2 <= bytes.len);
    assert(@sizeOf(u16) == 2);
    return std.mem.readInt(u16, bytes[offset..][0..2], .big);
}

//
// Reads a big-endian thirty-two-bit number at an offset the caller has bounds-checked.
//
pub fn read_u32(bytes: []const u8, offset: usize) u32 {
    assert(offset + 4 <= bytes.len);
    assert(@sizeOf(u32) == 4);
    return std.mem.readInt(u32, bytes[offset..][0..4], .big);
}

//
// Returns how many payload bytes stand on the btree page itself, by the local payload rules
// that differ between table leaves and index pages. The rest stands on overflow pages.
//
pub fn local_payload_len(usable: u32, payload_len: usize, index_btree: bool) usize {
    assert(usable >= 480);
    assert(payload_len < 1000000000);
    var max_local: usize = usable - 35;
    if (index_btree) {
        max_local = ((usable - 12) * 64 / 255) - 23;
    }
    if (payload_len <= max_local) {
        return payload_len;
    }
    const min_local = ((usable - 12) * 32 / 255) - 23;
    var local = min_local + (payload_len - min_local) % (usable - 4);
    if (local > max_local) {
        local = min_local;
    }
    return local;
}

//
// Reads a whole cell payload from a page, following its overflow chain when the payload
// spills. The caller frees the result.
//
pub fn read_cell_payload(
    image: *const FileImage,
    page: []const u8,
    offset: usize,
    payload_len: usize,
    index_btree: bool,
) Error![]u8 {
    assert(image.page_size >= 512);
    assert(payload_len < 1000000000);
    const allocator = image.database.allocator;
    const usable = file_usable_size(image);
    const local = local_payload_len(usable, payload_len, index_btree);
    if (offset + local > usable) {
        return corrupt_error(image.database);
    }
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.appendSlice(allocator, page[offset .. offset + local]);
    if (payload_len == local) {
        return out.toOwnedSlice(allocator);
    }
    if (offset + local + 4 > usable) {
        return corrupt_error(image.database);
    }
    var overflow_page = read_u32(page, offset + local);
    var remaining = payload_len - local;
    var guard: u32 = 0;
    while (remaining > 0) {
        guard += 1;
        if (guard > image.page_count + 1 or overflow_page == 0) {
            return corrupt_error(image.database);
        }
        const overflow = try file_page(image, overflow_page);
        const next = read_u32(overflow, 0);
        const take = @min(remaining, usable - 4);
        try out.appendSlice(allocator, overflow[4 .. 4 + take]);
        remaining -= take;
        overflow_page = next;
    }
    return out.toOwnedSlice(allocator);
}

//
// Decodes a record payload into owned values by its serial types. The caller frees the list
// with values_deinit.
//
pub fn decode_record(image: *const FileImage, payload: []const u8) Error![]Value {
    assert(image.page_size >= 512);
    assert(payload.len < 1000000000);
    const allocator = image.database.allocator;
    const header = read_varint(payload, 0) orelse {
        return corrupt_error(image.database);
    };
    if (header.value < header.length or header.value > payload.len) {
        return corrupt_error(image.database);
    }
    const header_len: usize = @intCast(header.value);
    var types: std.ArrayList(u64) = .empty;
    defer types.deinit(allocator);
    var position = header.length;
    while (position < header_len) {
        const entry = read_varint(payload, position) orelse {
            return corrupt_error(image.database);
        };
        if (position + entry.length > header_len) {
            return corrupt_error(image.database);
        }
        try types.append(allocator, entry.value);
        position += entry.length;
    }
    const values = try allocator.alloc(Value, types.items.len);
    var filled: usize = 0;
    errdefer {
        for (values[0..filled]) |value| {
            value_deinit(allocator, value);
        }
        allocator.free(values);
    }
    var offset = header_len;
    for (types.items) |kind| {
        if (kind == 0) {
            values[filled] = .null;
        } else {
            if (kind >= 1 and kind <= 6) {
                const widths = [_]usize{ 1, 2, 3, 4, 6, 8 };
                const width = widths[kind - 1];
                if (offset + width > payload.len) {
                    return corrupt_error(image.database);
                }
                var bits: u64 = 0;
                for (payload[offset .. offset + width]) |byte| {
                    bits = (bits << 8) | byte;
                }
                offset += width;
                const shift: u6 = @intCast(64 - width * 8);
                const signed: i64 = @bitCast(bits << shift);
                values[filled] = .{ .integer = signed >> shift };
            } else {
                if (kind == 7) {
                    if (offset + 8 > payload.len) {
                        return corrupt_error(image.database);
                    }
                    const bits = std.mem.readInt(u64, payload[offset..][0..8], .big);
                    offset += 8;
                    values[filled] = .{ .real = @bitCast(bits) };
                } else {
                    if (kind == 8) {
                        values[filled] = .{ .integer = 0 };
                    } else {
                        if (kind == 9) {
                            values[filled] = .{ .integer = 1 };
                        } else {
                            if (kind == 10 or kind == 11) {
                                return corrupt_error(image.database);
                            }
                            const is_text = kind % 2 == 1;
                            var length: usize = 0;
                            if (is_text) {
                                length = @intCast((kind - 13) / 2);
                            } else {
                                length = @intCast((kind - 12) / 2);
                            }
                            if (offset + length > payload.len) {
                                return corrupt_error(image.database);
                            }
                            const bytes = payload[offset .. offset + length];
                            offset += length;
                            if (is_text) {
                                if (!std.unicode.utf8ValidateSlice(bytes)) {
                                    return corrupt_error(image.database);
                                }
                                values[filled] = .{ .text = try allocator.dupe(u8, bytes) };
                            } else {
                                values[filled] = .{ .blob = try allocator.dupe(u8, bytes) };
                            }
                        }
                    }
                }
            }
        }
        filled += 1;
    }
    return values;
}

//
// One row read from a table btree: its rowid and decoded record values.
//
pub const FileRow = struct {
    rowid: i64,
    values: []Value,
};

//
// The header facts of one btree page the reader needs: its type byte, where the header
// stands, how many cells it holds and the rightmost child of an interior page.
//
pub const BtreeHeader = struct {
    page_type: u8,
    header_offset: usize,
    header_size: usize,
    cell_count: usize,
    rightmost: u32,
};

//
// Reads and bounds-checks the header of a btree page, where the first page carries its
// header after the hundred-byte database header.
//
pub fn read_btree_header(
    image: *const FileImage,
    page_number: u32,
    page: []const u8,
) Error!BtreeHeader {
    assert(image.page_size >= 512);
    assert(page.len == image.page_size);
    var header_offset: usize = 0;
    if (page_number == 1) {
        header_offset = 100;
    }
    const usable = file_usable_size(image);
    if (header_offset + 8 > usable) {
        return corrupt_error(image.database);
    }
    const page_type = page[header_offset];
    var header_size: usize = 8;
    if (page_type == 2 or page_type == 5) {
        header_size = 12;
    }
    if (page_type != 2 and page_type != 5 and page_type != 10 and page_type != 13) {
        return corrupt_error(image.database);
    }
    if (header_offset + header_size > usable) {
        return corrupt_error(image.database);
    }
    const cell_count = read_u16(page, header_offset + 3);
    if (header_offset + header_size + 2 * @as(usize, cell_count) > usable) {
        return corrupt_error(image.database);
    }
    var rightmost: u32 = 0;
    if (header_size == 12) {
        rightmost = read_u32(page, header_offset + 8);
    }
    return .{
        .page_type = page_type,
        .header_offset = header_offset,
        .header_size = header_size,
        .cell_count = cell_count,
        .rightmost = rightmost,
    };
}

//
// Returns the offset of one cell of a btree page from its cell pointer array, bounds-checked
// against the usable page area.
//
pub fn btree_cell_offset(
    image: *const FileImage,
    page: []const u8,
    header: BtreeHeader,
    index: usize,
) Error!usize {
    assert(index < header.cell_count);
    assert(image.page_size >= 512);
    const pointer_at = header.header_offset + header.header_size + 2 * index;
    const offset = read_u16(page, pointer_at);
    if (offset >= file_usable_size(image)) {
        return corrupt_error(image.database);
    }
    return offset;
}

//
// Walks a table btree in rowid order, appending every row it holds. Interior pages recurse
// into their children in cell order and then the rightmost child.
//
pub fn read_table_btree(
    image: *const FileImage,
    page_number: u32,
    rows: *std.ArrayList(FileRow),
    depth: usize,
) Error!void {
    assert(image.page_size >= 512);
    assert(depth < 1000);
    const allocator = image.database.allocator;
    if (depth > 100) {
        return corrupt_error(image.database);
    }
    const page = try file_page(image, page_number);
    const header = try read_btree_header(image, page_number, page);
    if (header.page_type == 5) {
        for (0..header.cell_count) |index| {
            const offset = try btree_cell_offset(image, page, header, index);
            if (offset + 4 > file_usable_size(image)) {
                return corrupt_error(image.database);
            }
            const child = read_u32(page, offset);
            try read_table_btree(image, child, rows, depth + 1);
        }
        try read_table_btree(image, header.rightmost, rows, depth + 1);
        return;
    }
    if (header.page_type != 13) {
        return corrupt_error(image.database);
    }
    for (0..header.cell_count) |index| {
        const offset = try btree_cell_offset(image, page, header, index);
        const usable = file_usable_size(image);
        const payload_head = read_varint(page[0..usable], offset) orelse {
            return corrupt_error(image.database);
        };
        const rowid_head = read_varint(
            page[0..usable],
            offset + payload_head.length,
        ) orelse {
            return corrupt_error(image.database);
        };
        const payload_at = offset + payload_head.length + rowid_head.length;
        if (payload_head.value > 1000000000) {
            return corrupt_error(image.database);
        }
        const payload = try read_cell_payload(
            image,
            page,
            payload_at,
            @intCast(payload_head.value),
            false,
        );
        defer allocator.free(payload);
        const values = try decode_record(image, payload);
        errdefer values_deinit(allocator, values);
        try rows.append(allocator, .{
            .rowid = @bitCast(rowid_head.value),
            .values = values,
        });
    }
}

//
// Walks an index btree in key order, appending the record of every cell. An interior
// divider record is an entry of the index in its own right and appends after its left
// child, as a WITHOUT ROWID table row stored there must not be lost.
//
pub fn read_index_btree(
    image: *const FileImage,
    page_number: u32,
    rows: *std.ArrayList([]Value),
    depth: usize,
) Error!void {
    assert(image.page_size >= 512);
    assert(depth < 1000);
    const allocator = image.database.allocator;
    if (depth > 100) {
        return corrupt_error(image.database);
    }
    const page = try file_page(image, page_number);
    const header = try read_btree_header(image, page_number, page);
    if (header.page_type == 2) {
        for (0..header.cell_count) |index| {
            const offset = try btree_cell_offset(image, page, header, index);
            if (offset + 4 > file_usable_size(image)) {
                return corrupt_error(image.database);
            }
            const child = read_u32(page, offset);
            try read_index_btree(image, child, rows, depth + 1);
            const usable = file_usable_size(image);
            const payload_head = read_varint(page[0..usable], offset + 4) orelse {
                return corrupt_error(image.database);
            };
            if (payload_head.value > 1000000000) {
                return corrupt_error(image.database);
            }
            const payload = try read_cell_payload(
                image,
                page,
                offset + 4 + payload_head.length,
                @intCast(payload_head.value),
                true,
            );
            defer allocator.free(payload);
            const values = try decode_record(image, payload);
            errdefer values_deinit(allocator, values);
            try rows.append(allocator, values);
        }
        try read_index_btree(image, header.rightmost, rows, depth + 1);
        return;
    }
    if (header.page_type != 10) {
        return corrupt_error(image.database);
    }
    for (0..header.cell_count) |index| {
        const offset = try btree_cell_offset(image, page, header, index);
        const usable = file_usable_size(image);
        const payload_head = read_varint(page[0..usable], offset) orelse {
            return corrupt_error(image.database);
        };
        if (payload_head.value > 1000000000) {
            return corrupt_error(image.database);
        }
        const payload = try read_cell_payload(
            image,
            page,
            offset + payload_head.length,
            @intCast(payload_head.value),
            true,
        );
        defer allocator.free(payload);
        const values = try decode_record(image, payload);
        errdefer values_deinit(allocator, values);
        try rows.append(allocator, values);
    }
}

//
// Parses the SQL text of one schema record into a statement the loader reads its definition
// from. The caller frees it with parsed_statement_deinit.
//
pub fn parse_schema_sql(database: *Database, sql: []const u8) Error!*ParsedStatement {
    assert(sql.len > 0);
    assert(database.page_size >= 512);
    const allocator = database.allocator;
    const tokens = try tokenize(database, sql);
    defer tokens_deinit(allocator, tokens);
    var parser = Parser{
        .database = database,
        .sql = sql,
        .tokens = tokens,
        .position = 0,
        .param_names = .empty,
        .param_occurrences = .empty,
        .statement_start = 0,
    };
    defer free_parser_params(&parser);
    const parsed = (try parse_next_statement(&parser)) orelse {
        return corrupt_error(database);
    };
    return parsed;
}

//
// Returns the column indexes a table record carries, in record order: every column but a
// virtual generated one for a rowid table, and for a WITHOUT ROWID table the primary key
// columns in key order first and then the rest in definition order. The caller frees the
// list.
//
pub fn table_record_columns(allocator: std.mem.Allocator, table: *const Table) Error![]usize {
    assert(table.name.len > 0);
    assert(table.columns.len < 1000000);
    var list: std.ArrayList(usize) = .empty;
    errdefer list.deinit(allocator);
    if (table.without_rowid) {
        const pk_indexes = try table_pk_indexes(allocator, table);
        defer allocator.free(pk_indexes);
        for (pk_indexes) |column_index| {
            try list.append(allocator, column_index);
        }
        for (table.columns, 0..) |column, index| {
            if (column.primary_key > 0) {
                continue;
            }
            if (column.generated_expr != null and !column.generated_stored) {
                continue;
            }
            try list.append(allocator, index);
        }
        return list.toOwnedSlice(allocator);
    }
    for (table.columns, 0..) |column, index| {
        if (column.generated_expr != null and !column.generated_stored) {
            continue;
        }
        try list.append(allocator, index);
    }
    return list.toOwnedSlice(allocator);
}

//
// Frees a list of tables, indexes and triggers the loader built, for the failure path where
// the standing content stays in place.
//
pub fn schema_lists_deinit(
    allocator: std.mem.Allocator,
    tables: *std.ArrayList(Table),
    indexes: *std.ArrayList(Index),
    triggers: *std.ArrayList(Trigger),
) void {
    assert(@sizeOf(Table) > 0);
    assert(@sizeOf(Index) > 0);
    for (tables.items) |*table| {
        table_deinit(allocator, table);
    }
    tables.deinit(allocator);
    for (indexes.items) |*index| {
        index_deinit(allocator, index);
    }
    indexes.deinit(allocator);
    for (triggers.items) |*trigger| {
        trigger_deinit(allocator, trigger);
    }
    triggers.deinit(allocator);
}

//
// Loads one table definition from its schema record and fills its rows from the btree its
// root page names. The table appends to the loader list only once it stands whole.
//
pub fn load_table_from_schema(
    image: *const FileImage,
    tables: *std.ArrayList(Table),
    name: []const u8,
    root_page: u32,
    sql: []const u8,
) Error!void {
    assert(name.len > 0);
    assert(sql.len > 0);
    const database = image.database;
    const allocator = database.allocator;
    const parsed = try parse_schema_sql(database, sql);
    defer parsed_statement_deinit(allocator, parsed);
    switch (parsed.kind) {
        .create_table => |*create| {
            if (create.as_select != null) {
                return corrupt_error(database);
            }
            var table = try table_clone(allocator, &create.table);
            errdefer table_deinit(allocator, &table);
            const owned_name = try allocator.dupe(u8, name);
            allocator.free(table.name);
            table.name = owned_name;
            const owned_schema = try allocator.dupe(u8, "main");
            allocator.free(table.schema_name);
            table.schema_name = owned_schema;
            const owned_sql = try allocator.dupe(u8, sql);
            if (table.sql) |old_sql| {
                allocator.free(old_sql);
            }
            table.sql = owned_sql;
            table.root_page = root_page;
            table.is_view = false;
            if (table.view_select) |view_select| {
                allocator.free(view_select);
                table.view_select = null;
            }
            try load_table_rows(image, &table);
            try tables.append(allocator, table);
        },
        .create_virtual_table => |module_name| {
            return fail(database, 1, "no such module: {s}", .{module_name});
        },
        else => return corrupt_error(database),
    }
}

//
// Fills the rows of a loaded table from its btree, mapping record values onto columns,
// filling defaults for columns the record predates, setting the integer primary key from
// the rowid and computing generated values.
//
pub fn load_table_rows(image: *const FileImage, table: *Table) Error!void {
    assert(table.name.len > 0);
    assert(image.page_size >= 512);
    const database = image.database;
    const allocator = database.allocator;
    const env = EvalEnv{
        .database = database,
        .bindings = &.{},
        .ctes = null,
    };
    const record_columns = try table_record_columns(allocator, table);
    defer allocator.free(record_columns);
    if (table.root_page == 0) {
        return corrupt_error(database);
    }
    if (table.without_rowid) {
        var records: std.ArrayList([]Value) = .empty;
        defer {
            for (records.items) |record| {
                values_deinit(allocator, record);
            }
            records.deinit(allocator);
        }
        try read_index_btree(image, table.root_page, &records, 0);
        for (records.items) |record| {
            const values = try record_to_row_values(&env, table, record_columns, record);
            errdefer values_deinit(allocator, values);
            try table.rows.append(allocator, .{
                .rowid = 0,
                .values = values,
            });
        }
    } else {
        var file_rows: std.ArrayList(FileRow) = .empty;
        defer {
            for (file_rows.items) |file_row| {
                values_deinit(allocator, file_row.values);
            }
            file_rows.deinit(allocator);
        }
        try read_table_btree(image, table.root_page, &file_rows, 0);
        for (file_rows.items) |file_row| {
            const values = try record_to_row_values(
                &env,
                table,
                record_columns,
                file_row.values,
            );
            errdefer values_deinit(allocator, values);
            if (table_ipk_index(table)) |ipk_index| {
                value_deinit(allocator, values[ipk_index]);
                values[ipk_index] = .{ .integer = file_row.rowid };
            }
            try table.rows.append(allocator, .{
                .rowid = file_row.rowid,
                .values = values,
            });
            if (file_row.rowid > table.max_rowid) {
                table.max_rowid = file_row.rowid;
            }
        }
    }
    const cols = try table_rel_cols(allocator, table, table.name);
    var cols_relation = Relation{
        .cols = cols,
        .rows = .empty,
    };
    defer relation_deinit(allocator, &cols_relation);
    for (table.rows.items) |*row| {
        const values = try allocator.alloc(Value, cols.len);
        defer allocator.free(values);
        for (row.values, 0..) |value, index| {
            values[index] = value;
        }
        if (cols.len > row.values.len) {
            values[row.values.len] = .{ .integer = row.rowid };
        }
        try compute_generated_columns(&env, table, cols, values);
        for (row.values, 0..) |_, index| {
            row.values[index] = values[index];
        }
    }
}

//
// Maps one decoded record onto a full row of column values, taking ownership of no value: the
// record values clone into place and columns past the record take their defaults. The
// caller frees the row values with values_deinit.
//
pub fn record_to_row_values(
    env: *const EvalEnv,
    table: *const Table,
    record_columns: []const usize,
    record: []const Value,
) Error![]Value {
    assert(table.name.len > 0);
    assert(record_columns.len <= table.columns.len);
    const allocator = env.database.allocator;
    const values = try allocator.alloc(Value, table.columns.len);
    var filled: usize = 0;
    errdefer {
        for (values[0..filled]) |value| {
            value_deinit(allocator, value);
        }
        allocator.free(values);
    }
    for (values) |*value| {
        value.* = .null;
    }
    filled = values.len;
    for (record_columns, 0..) |column_index, position| {
        if (position < record.len) {
            values[column_index] = try value_clone(allocator, record[position]);
        } else {
            var default_value = try column_default_value(env, &table.columns[column_index]);
            default_value = try apply_affinity(
                allocator,
                default_value,
                table.columns[column_index].affinity,
            );
            values[column_index] = default_value;
        }
    }
    return values;
}

//
// Loads one view definition from its schema record, with placeholder columns the caller
// fills from the view select once every table stands.
//
pub fn load_view_from_schema(
    image: *const FileImage,
    tables: *std.ArrayList(Table),
    name: []const u8,
    sql: []const u8,
) Error!void {
    assert(name.len > 0);
    assert(sql.len > 0);
    const database = image.database;
    const allocator = database.allocator;
    const parsed = try parse_schema_sql(database, sql);
    defer parsed_statement_deinit(allocator, parsed);
    switch (parsed.kind) {
        .create_view => |*create| {
            var column_count: usize = 0;
            if (create.columns) |columns| {
                column_count = columns.len;
            }
            const columns = try allocator.alloc(Column, column_count);
            var filled: usize = 0;
            errdefer {
                for (columns[0..filled]) |*column| {
                    column_deinit(allocator, column);
                }
                allocator.free(columns);
            }
            if (create.columns) |names| {
                for (names) |column_name| {
                    columns[filled] = .{
                        .name = try allocator.dupe(u8, column_name),
                        .type_name = null,
                        .affinity = .blob,
                        .not_null = false,
                        .unique = false,
                        .primary_key = 0,
                        .autoincrement = false,
                        .default_expr = null,
                        .default_text = null,
                        .collation = try allocator.dupe(u8, "BINARY"),
                        .generated_expr = null,
                        .generated_stored = false,
                        .hidden = false,
                    };
                    filled += 1;
                }
            }
            var table = Table{
                .name = try allocator.dupe(u8, name),
                .schema_name = try allocator.dupe(u8, "main"),
                .sql = try allocator.dupe(u8, sql),
                .columns = columns,
                .checks = try allocator.alloc(Check, 0),
                .foreign_keys = try allocator.alloc(ForeignKey, 0),
                .rows = .empty,
                .without_rowid = false,
                .strict = false,
                .is_view = true,
                .view_select = try allocator.dupe(u8, create.select_text),
                .root_page = 0,
                .max_rowid = 0,
            };
            errdefer table_deinit(allocator, &table);
            try tables.append(allocator, table);
        },
        else => return corrupt_error(database),
    }
}

//
// Loads one explicit index definition from its schema record. Constraint indexes carry no
// SQL text and never reach here; they derive from the table definition.
//
pub fn load_index_from_schema(
    image: *const FileImage,
    indexes: *std.ArrayList(Index),
    name: []const u8,
    table_name: []const u8,
    root_page: u32,
    sql: []const u8,
) Error!void {
    assert(name.len > 0);
    assert(sql.len > 0);
    const database = image.database;
    const allocator = database.allocator;
    const parsed = try parse_schema_sql(database, sql);
    defer parsed_statement_deinit(allocator, parsed);
    switch (parsed.kind) {
        .create_index => |*create| {
            var index = try index_clone(allocator, &create.index);
            errdefer index_deinit(allocator, &index);
            allocator.free(index.name);
            index.name = try allocator.dupe(u8, name);
            allocator.free(index.table_name);
            index.table_name = try allocator.dupe(u8, table_name);
            if (index.sql) |old_sql| {
                allocator.free(old_sql);
            }
            index.sql = try allocator.dupe(u8, sql);
            index.root_page = root_page;
            try indexes.append(allocator, index);
        },
        else => return corrupt_error(database),
    }
}

//
// Fills the column descriptions of every loaded view by describing its select against the
// loaded schema, keeping any column names the view definition gave.
//
pub fn fill_view_columns(database: *Database) Error!void {
    assert(database.page_size >= 512);
    assert(database.journal_mode.len > 0);
    const allocator = database.allocator;
    const env = EvalEnv{
        .database = database,
        .bindings = &.{},
        .ctes = null,
    };
    for (database.tables.items) |*table| {
        if (!table.is_view) {
            continue;
        }
        const select_text = table.view_select orelse continue;
        const tokens = try tokenize(database, select_text);
        defer tokens_deinit(allocator, tokens);
        var parser = Parser{
            .database = database,
            .sql = select_text,
            .tokens = tokens,
            .position = 0,
            .param_names = .empty,
            .param_occurrences = .empty,
            .statement_start = 0,
        };
        defer free_parser_params(&parser);
        const select = try parse_select(&parser);
        defer select_deinit(allocator, select);
        var described = try describe_select(&env, select, null);
        defer relation_deinit(allocator, &described);
        const columns = try allocator.alloc(Column, described.cols.len);
        var filled: usize = 0;
        errdefer {
            for (columns[0..filled]) |*column| {
                column_deinit(allocator, column);
            }
            allocator.free(columns);
        }
        for (described.cols, 0..) |column, index| {
            var column_name: []const u8 = column.name;
            if (index < table.columns.len) {
                column_name = table.columns[index].name;
            }
            columns[filled] = .{
                .name = try allocator.dupe(u8, column_name),
                .type_name = try dupe_optional(allocator, column.type_name),
                .affinity = column.affinity,
                .not_null = false,
                .unique = false,
                .primary_key = 0,
                .autoincrement = false,
                .default_expr = null,
                .default_text = null,
                .collation = try allocator.dupe(u8, column.collation),
                .generated_expr = null,
                .generated_stored = false,
                .hidden = false,
            };
            filled += 1;
        }
        for (table.columns) |*column| {
            column_deinit(allocator, column);
        }
        allocator.free(table.columns);
        table.columns = columns;
    }
}

//
// Returns the text of one schema record field, or null when the field is not text.
//
pub fn schema_field_text(values: []const Value, index: usize) ?[]const u8 {
    assert(index < 100);
    assert(@sizeOf(Value) > 0);
    if (index >= values.len) {
        return null;
    }
    if (values[index] == .text) {
        return values[index].text;
    }
    return null;
}

//
// Resets the database to an empty content with default header values, which loading an
// empty image gives. Registrations and remembered pragmas stay.
//
pub fn database_reset_empty(database: *Database) Error!void {
    assert(database.page_size >= 512);
    assert(database.journal_mode.len > 0);
    const allocator = database.allocator;
    database_clear_content(database);
    const journal_mode = try allocator.dupe(u8, "delete");
    allocator.free(database.journal_mode);
    database.journal_mode = journal_mode;
    database.user_version_value = 0;
    database.application_id_value = 0;
    database.schema_cookie = 0;
    database.change_counter = 0;
    database.page_size = 4096;
    database.foreign_keys = true;
    database.dirty = false;
    database.changes_last = 0;
    database.changes_sql = 0;
    database.total_changes_count = 0;
    database.last_rowid = 0;
    database.next_root_page = 2;
    database.case_sensitive_like = false;
}

//
// Loads a SQLite file image, replacing the database content only once the whole image has
// read cleanly, so a bad image leaves the standing content in place. A WAL-mode or UTF-16
// image gives a clear error naming what stands unsupported.
//
pub fn database_deserialize(database: *Database, image: []const u8) Error!void {
    assert(database.page_size >= 512);
    assert(image.len < 1000000000);
    const allocator = database.allocator;
    if (image.len == 0) {
        try database_reset_empty(database);
        return;
    }
    if (image.len < 100) {
        return corrupt_error(database);
    }
    if (!std.mem.eql(u8, image[0..16], "SQLite format 3\x00")) {
        return corrupt_error(database);
    }
    const page_size_field = read_u16(image, 16);
    var page_size: u32 = page_size_field;
    if (page_size_field == 1) {
        page_size = 65536;
    }
    if (!is_valid_page_size(page_size)) {
        return corrupt_error(database);
    }
    if (image.len < page_size) {
        return corrupt_error(database);
    }
    const write_version = image[18];
    const read_version = image[19];
    if (write_version == 2 or read_version == 2) {
        return fail(database, 1, "WAL-mode database images are not supported", .{});
    }
    if (write_version != 1 or read_version != 1) {
        return corrupt_error(database);
    }
    const reserved = image[20];
    if (reserved >= page_size - 480) {
        return corrupt_error(database);
    }
    const encoding = read_u32(image, 56);
    if (encoding == 2 or encoding == 3) {
        return fail(database, 1, "UTF-16 database encoding is not supported", .{});
    }
    if (encoding != 1) {
        return corrupt_error(database);
    }
    var page_count = read_u32(image, 28);
    if (page_count == 0) {
        page_count = @intCast(image.len / page_size);
    }
    if (page_count == 0 or @as(u64, page_count) * page_size > image.len) {
        return corrupt_error(database);
    }
    const file = FileImage{
        .database = database,
        .image = image,
        .page_size = page_size,
        .page_count = page_count,
        .reserved = reserved,
    };
    var schema_rows: std.ArrayList(FileRow) = .empty;
    defer {
        for (schema_rows.items) |row| {
            values_deinit(allocator, row.values);
        }
        schema_rows.deinit(allocator);
    }
    try read_table_btree(&file, 1, &schema_rows, 0);
    var tables: std.ArrayList(Table) = .empty;
    var indexes: std.ArrayList(Index) = .empty;
    var triggers: std.ArrayList(Trigger) = .empty;
    errdefer schema_lists_deinit(allocator, &tables, &indexes, &triggers);
    var max_root_page: u32 = 1;
    for (schema_rows.items) |row| {
        const kind = schema_field_text(row.values, 0) orelse {
            return corrupt_error(database);
        };
        const name = schema_field_text(row.values, 1) orelse {
            return corrupt_error(database);
        };
        const table_name = schema_field_text(row.values, 2) orelse name;
        var root_page: u32 = 0;
        if (row.values.len > 3 and row.values[3] == .integer) {
            if (row.values[3].integer < 0 or row.values[3].integer > page_count) {
                return corrupt_error(database);
            }
            root_page = @intCast(row.values[3].integer);
        }
        if (root_page > max_root_page) {
            max_root_page = root_page;
        }
        const sql = schema_field_text(row.values, 4);
        if (std.ascii.eqlIgnoreCase(kind, "table")) {
            const sql_text = sql orelse {
                return corrupt_error(database);
            };
            try load_table_from_schema(&file, &tables, name, root_page, sql_text);
        } else {
            if (std.ascii.eqlIgnoreCase(kind, "view")) {
                const sql_text = sql orelse {
                    return corrupt_error(database);
                };
                try load_view_from_schema(&file, &tables, name, sql_text);
            } else {
                if (std.ascii.eqlIgnoreCase(kind, "index")) {
                    if (sql) |sql_text| {
                        try load_index_from_schema(
                            &file,
                            &indexes,
                            name,
                            table_name,
                            root_page,
                            sql_text,
                        );
                    }
                } else {
                    if (std.ascii.eqlIgnoreCase(kind, "trigger")) {
                        var trigger = Trigger{
                            .name = try allocator.dupe(u8, name),
                            .table_name = try allocator.dupe(u8, table_name),
                            .sql = try dupe_optional(allocator, sql),
                        };
                        errdefer trigger_deinit(allocator, &trigger);
                        try triggers.append(allocator, trigger);
                    } else {
                        return corrupt_error(database);
                    }
                }
            }
        }
    }
    var old_tables = database.tables;
    var old_indexes = database.indexes;
    var old_triggers = database.triggers;
    var old_savepoints = database.savepoints;
    database.tables = tables;
    database.indexes = indexes;
    database.triggers = triggers;
    database.savepoints = .empty;
    tables = .empty;
    indexes = .empty;
    triggers = .empty;
    fill_view_columns(database) catch |err| {
        var new_tables = database.tables;
        var new_indexes = database.indexes;
        var new_triggers = database.triggers;
        schema_lists_deinit(allocator, &new_tables, &new_indexes, &new_triggers);
        database.tables = old_tables;
        database.indexes = old_indexes;
        database.triggers = old_triggers;
        database.savepoints = old_savepoints;
        return err;
    };
    schema_lists_deinit(allocator, &old_tables, &old_indexes, &old_triggers);
    for (old_savepoints.items) |*savepoint| {
        savepoint_deinit(allocator, savepoint);
    }
    old_savepoints.deinit(allocator);
    database.in_transaction = false;
    database.implicit_transaction = false;
    database.page_size = page_size;
    database.change_counter = read_u32(image, 24);
    database.schema_cookie = read_u32(image, 40);
    database.user_version_value = @bitCast(read_u32(image, 60));
    database.application_id_value = @bitCast(read_u32(image, 68));
    const journal_mode = try allocator.dupe(u8, "delete");
    allocator.free(database.journal_mode);
    database.journal_mode = journal_mode;
    database.foreign_keys = true;
    database.dirty = false;
    database.changes_last = 0;
    database.changes_sql = 0;
    database.total_changes_count = 0;
    database.last_rowid = 0;
    database.next_root_page = max_root_page + 1;
    database.case_sensitive_like = false;
}

//
// Builds the pages of a file image: each page is a page-sized zeroed buffer in the list, and
// its one-based number is its position there. Overflow and interior pages allocate as the
// btrees are built.
//
pub const PageBuilder = struct {
    allocator: std.mem.Allocator,
    page_size: u32,
    pages: std.ArrayList([]u8),

    //
    // Frees every page buffer the builder holds.
    //
    pub fn deinit(self: *PageBuilder) void {
        assert(self.page_size >= 512);
        assert(@sizeOf(PageBuilder) > 0);
        for (self.pages.items) |page| {
            self.allocator.free(page);
        }
        self.pages.deinit(self.allocator);
    }

    //
    // Allocates a fresh zeroed page and returns its one-based number.
    //
    pub fn alloc_page(self: *PageBuilder) Error!u32 {
        assert(self.page_size >= 512);
        assert(self.pages.items.len < 100000000);
        const page = try self.allocator.alloc(u8, self.page_size);
        errdefer self.allocator.free(page);
        @memset(page, 0);
        try self.pages.append(self.allocator, page);
        return @intCast(self.pages.items.len);
    }
};

//
// One cell waiting to stand in a btree: its record payload, and the rowid a table leaf cell
// carries beside it. The payload is owned by the cell list.
//
pub const BtreeCell = struct {
    payload: []u8,
    rowid: i64,
};

//
// Frees a list of btree cells and their payloads.
//
pub fn btree_cells_deinit(allocator: std.mem.Allocator, cells: []BtreeCell) void {
    assert(cells.len < 10000000);
    assert(@sizeOf(BtreeCell) > 0);
    for (cells) |cell| {
        allocator.free(cell.payload);
    }
    allocator.free(cells);
}

//
// One node of a btree under construction: the page it stands on, the first record payload
// under it for an index divider, and the greatest rowid under it for a table divider. The
// payload is borrowed from the cell list.
//
pub const BtreeNode = struct {
    page: u32,
    first_payload: ?[]const u8,
    max_rowid: i64,
};

//
// Writes an overflow chain for the part of a payload that does not stand on its btree page,
// and returns the first overflow page number.
//
pub fn write_overflow_chain(
    builder: *PageBuilder,
    payload: []const u8,
) Error!u32 {
    assert(builder.page_size >= 512);
    assert(payload.len > 0);
    var first_page: u32 = 0;
    var previous_page: u32 = 0;
    var offset: usize = 0;
    const capacity = builder.page_size - 4;
    while (offset < payload.len) {
        const page_number = try builder.alloc_page();
        if (first_page == 0) {
            first_page = page_number;
        }
        if (previous_page != 0) {
            const previous = builder.pages.items[previous_page - 1];
            std.mem.writeInt(u32, previous[0..4], page_number, .big);
        }
        const take = @min(payload.len - offset, capacity);
        const page = builder.pages.items[page_number - 1];
        @memcpy(page[4 .. 4 + take], payload[offset .. offset + take]);
        offset += take;
        previous_page = page_number;
    }
    return first_page;
}

//
// Encodes one payload cell as it stands on a page: the payload length, the rowid for a table
// leaf, the local payload bytes and the overflow page number when it spills. An index cell
// carries no rowid. The caller frees the result.
//
pub fn encode_payload_cell(
    builder: *PageBuilder,
    payload: []const u8,
    rowid: ?i64,
    index_btree: bool,
) Error![]u8 {
    assert(builder.page_size >= 512);
    assert(payload.len < 1000000000);
    const allocator = builder.allocator;
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try append_varint(allocator, &out, @intCast(payload.len));
    if (rowid) |value| {
        try append_varint(allocator, &out, @bitCast(value));
    }
    const local = local_payload_len(builder.page_size, payload.len, index_btree);
    try out.appendSlice(allocator, payload[0..local]);
    if (payload.len > local) {
        const overflow_page = try write_overflow_chain(builder, payload[local..]);
        var bytes: [4]u8 = undefined;
        std.mem.writeInt(u32, &bytes, overflow_page, .big);
        try out.appendSlice(allocator, &bytes);
    }
    return out.toOwnedSlice(allocator);
}

//
// Returns the encoded size of a payload cell without writing it, for page grouping.
//
pub fn payload_cell_size(page_size: u32, payload_len: usize, rowid: ?i64, index_btree: bool) usize {
    assert(page_size >= 512);
    assert(payload_len < 1000000000);
    var size = varint_len(@intCast(payload_len));
    if (rowid) |value| {
        size += varint_len(@bitCast(value));
    }
    const local = local_payload_len(page_size, payload_len, index_btree);
    size += local;
    if (payload_len > local) {
        size += 4;
    }
    return size;
}

//
// Writes one btree page: its header at the given offset, the cell pointer array after it and
// the encoded cells from the end of the usable area. The encoded cells stay owned by the
// caller.
//
pub fn write_btree_page(
    builder: *PageBuilder,
    page_number: u32,
    header_offset: usize,
    page_type: u8,
    cells: []const []u8,
    rightmost: u32,
) void {
    assert(page_number >= 1);
    assert(page_number <= builder.pages.items.len);
    const page = builder.pages.items[page_number - 1];
    var header_size: usize = 8;
    if (page_type == 2 or page_type == 5) {
        header_size = 12;
    }
    var content_start: usize = builder.page_size;
    for (cells) |cell| {
        content_start -= cell.len;
    }
    page[header_offset] = page_type;
    std.mem.writeInt(u16, page[header_offset + 1 ..][0..2], 0, .big);
    std.mem.writeInt(u16, page[header_offset + 3 ..][0..2], @intCast(cells.len), .big);
    var content_field: u16 = @intCast(content_start);
    if (content_start == 65536) {
        content_field = 0;
    }
    std.mem.writeInt(u16, page[header_offset + 5 ..][0..2], content_field, .big);
    page[header_offset + 7] = 0;
    if (header_size == 12) {
        std.mem.writeInt(u32, page[header_offset + 8 ..][0..4], rightmost, .big);
    }
    var offset = content_start;
    for (cells, 0..) |cell, index| {
        const pointer_at = header_offset + header_size + 2 * index;
        std.mem.writeInt(u16, page[pointer_at..][0..2], @intCast(offset), .big);
        @memcpy(page[offset .. offset + cell.len], cell);
        offset += cell.len;
    }
}

//
// Returns whether encoded cells of the given sizes fit one page with the header at the given
// offset, counting the cell pointer array beside the cells themselves.
//
pub fn cells_fit_page(
    page_size: u32,
    header_offset: usize,
    header_size: usize,
    sizes: []const usize,
) bool {
    assert(page_size >= 512);
    assert(sizes.len < 1000000);
    var used = header_offset + header_size + 2 * sizes.len;
    for (sizes) |size| {
        used += size;
    }
    return used <= page_size;
}

//
// Builds a whole btree from sorted cells and returns its root page number. The root page
// reserves first, so root pages stand in the order objects build, and leaves and interior
// pages allocate after it. A root page of one carries its header after the database header.
// The cells stay owned by the caller.
//
pub fn build_btree(
    builder: *PageBuilder,
    cells: []const BtreeCell,
    index_btree: bool,
    forced_root: ?u32,
) Error!u32 {
    assert(builder.page_size >= 512);
    assert(cells.len < 10000000);
    const allocator = builder.allocator;
    var root_page: u32 = 0;
    if (forced_root) |forced| {
        root_page = forced;
    } else {
        root_page = try builder.alloc_page();
    }
    var root_header_offset: usize = 0;
    if (root_page == 1) {
        root_header_offset = 100;
    }
    var leaf_type: u8 = 13;
    var interior_type: u8 = 5;
    if (index_btree) {
        leaf_type = 10;
        interior_type = 2;
    }
    const leaf_sizes = try allocator.alloc(usize, cells.len);
    defer allocator.free(leaf_sizes);
    for (cells, 0..) |cell, index| {
        var rowid: ?i64 = cell.rowid;
        if (index_btree) {
            rowid = null;
        }
        leaf_sizes[index] = payload_cell_size(
            builder.page_size,
            cell.payload.len,
            rowid,
            index_btree,
        );
    }
    if (cells_fit_page(builder.page_size, root_header_offset, 8, leaf_sizes)) {
        const encoded = try encode_leaf_cells(builder, cells, 0, cells.len, index_btree);
        defer {
            for (encoded) |cell| {
                allocator.free(cell);
            }
            allocator.free(encoded);
        }
        write_btree_page(builder, root_page, root_header_offset, leaf_type, encoded, 0);
        return root_page;
    }
    var nodes: std.ArrayList(BtreeNode) = .empty;
    defer nodes.deinit(allocator);
    var leaf_capacity: usize = builder.page_size;
    if (root_header_offset > 0 and
        cells_fit_page(builder.page_size, 0, 8, leaf_sizes))
    {
        leaf_capacity -= root_header_offset;
    }
    var start: usize = 0;
    while (start < cells.len) {
        var end = start;
        var used: usize = 8;
        while (end < cells.len) {
            const cost = leaf_sizes[end] + 2;
            if (end > start and used + cost > leaf_capacity) {
                break;
            }
            used += cost;
            end += 1;
        }
        const page_number = try builder.alloc_page();
        var leaf_start = start;
        if (index_btree and start > 0) {
            leaf_start = start + 1;
        }
        const encoded = try encode_leaf_cells(builder, cells, leaf_start, end, index_btree);
        defer {
            for (encoded) |cell| {
                allocator.free(cell);
            }
            allocator.free(encoded);
        }
        write_btree_page(builder, page_number, 0, leaf_type, encoded, 0);
        var first_payload: ?[]const u8 = null;
        if (end > start) {
            first_payload = cells[start].payload;
        }
        var max_rowid: i64 = 0;
        if (end > start) {
            max_rowid = cells[end - 1].rowid;
        }
        try nodes.append(allocator, .{
            .page = page_number,
            .first_payload = first_payload,
            .max_rowid = max_rowid,
        });
        start = end;
    }
    while (nodes.items.len > 1) {
        const divider_sizes = try interior_divider_sizes(builder, nodes.items, index_btree);
        defer allocator.free(divider_sizes);
        if (cells_fit_page(builder.page_size, root_header_offset, 12, divider_sizes)) {
            const encoded = try encode_interior_cells(
                builder,
                nodes.items,
                index_btree,
            );
            defer {
                for (encoded) |cell| {
                    allocator.free(cell);
                }
                allocator.free(encoded);
            }
            write_btree_page(
                builder,
                root_page,
                root_header_offset,
                interior_type,
                encoded,
                nodes.items[nodes.items.len - 1].page,
            );
            return root_page;
        }
        var group_capacity: usize = builder.page_size;
        if (root_header_offset > 0 and
            cells_fit_page(builder.page_size, 0, 12, divider_sizes))
        {
            group_capacity -= root_header_offset;
        }
        var parents: std.ArrayList(BtreeNode) = .empty;
        errdefer parents.deinit(allocator);
        var group_start: usize = 0;
        while (group_start < nodes.items.len) {
            var group_end = group_start + 1;
            var used: usize = 12;
            while (group_end < nodes.items.len) {
                const cost = divider_sizes[group_end - 1] + 2;
                if (group_end > group_start + 1 and used + cost > group_capacity) {
                    break;
                }
                used += cost;
                group_end += 1;
            }
            if (group_end == nodes.items.len - 1 and group_end - group_start > 2) {
                group_end -= 1;
            }
            const page_number = try builder.alloc_page();
            const encoded = try encode_interior_cells(
                builder,
                nodes.items[group_start..group_end],
                index_btree,
            );
            defer {
                for (encoded) |cell| {
                    allocator.free(cell);
                }
                allocator.free(encoded);
            }
            write_btree_page(
                builder,
                page_number,
                0,
                interior_type,
                encoded,
                nodes.items[group_end - 1].page,
            );
            try parents.append(allocator, .{
                .page = page_number,
                .first_payload = nodes.items[group_start].first_payload,
                .max_rowid = nodes.items[group_end - 1].max_rowid,
            });
            group_start = group_end;
        }
        nodes.deinit(allocator);
        nodes = parents;
    }
    return root_page;
}

//
// Encodes a run of leaf cells for one page. The caller frees every encoded cell and the
// list.
//
pub fn encode_leaf_cells(
    builder: *PageBuilder,
    cells: []const BtreeCell,
    start: usize,
    end: usize,
    index_btree: bool,
) Error![][]u8 {
    assert(start <= end);
    assert(end <= cells.len);
    const allocator = builder.allocator;
    const encoded = try allocator.alloc([]u8, end - start);
    var filled: usize = 0;
    errdefer {
        for (encoded[0..filled]) |cell| {
            allocator.free(cell);
        }
        allocator.free(encoded);
    }
    for (cells[start..end]) |cell| {
        var rowid: ?i64 = cell.rowid;
        if (index_btree) {
            rowid = null;
        }
        encoded[filled] = try encode_payload_cell(
            builder,
            cell.payload,
            rowid,
            index_btree,
        );
        filled += 1;
    }
    return encoded;
}

//
// Returns the encoded divider cell sizes between the nodes of one btree level, one size per
// node but the last. The caller frees the list.
//
pub fn interior_divider_sizes(
    builder: *PageBuilder,
    nodes: []const BtreeNode,
    index_btree: bool,
) Error![]usize {
    assert(nodes.len >= 1);
    assert(builder.page_size >= 512);
    const allocator = builder.allocator;
    const sizes = try allocator.alloc(usize, nodes.len - 1);
    for (sizes, 0..) |*size, index| {
        if (index_btree) {
            const payload = nodes[index + 1].first_payload orelse "";
            size.* = 4 + payload_cell_size(builder.page_size, payload.len, null, true);
        } else {
            size.* = 4 + varint_len(@bitCast(nodes[index].max_rowid));
        }
    }
    return sizes;
}

//
// Encodes the divider cells of one interior page from its child nodes: every child but the
// last gives a cell naming it and carrying the divider key, and the last child stands as
// the rightmost pointer the caller writes. The caller frees every cell and the list.
//
pub fn encode_interior_cells(
    builder: *PageBuilder,
    nodes: []const BtreeNode,
    index_btree: bool,
) Error![][]u8 {
    assert(nodes.len >= 2);
    assert(builder.page_size >= 512);
    const allocator = builder.allocator;
    const encoded = try allocator.alloc([]u8, nodes.len - 1);
    var filled: usize = 0;
    errdefer {
        for (encoded[0..filled]) |cell| {
            allocator.free(cell);
        }
        allocator.free(encoded);
    }
    for (nodes[0 .. nodes.len - 1], 0..) |node, index| {
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(allocator);
        var page_bytes: [4]u8 = undefined;
        std.mem.writeInt(u32, &page_bytes, node.page, .big);
        try out.appendSlice(allocator, &page_bytes);
        if (index_btree) {
            const payload = nodes[index + 1].first_payload orelse "";
            const cell = try encode_payload_cell(builder, payload, null, true);
            defer allocator.free(cell);
            try out.appendSlice(allocator, cell);
        } else {
            try append_varint(allocator, &out, @bitCast(node.max_rowid));
        }
        encoded[filled] = try out.toOwnedSlice(allocator);
        filled += 1;
    }
    return encoded;
}

//
// The sort context for index keys: the collation and direction of every key position, which
// the appended rowid or primary key positions take as binary ascending.
//
pub const KeySortContext = struct {
    collations: []const []const u8,
    descending: []const bool,
};

//
// Compares two index key value lists position by position under their collations and
// directions, with null standing smallest before any direction applies.
//
pub fn compare_key_values(
    context: KeySortContext,
    left: []const Value,
    right: []const Value,
) std.math.Order {
    assert(left.len == right.len);
    assert(context.collations.len == left.len);
    for (left, right, 0..) |left_value, right_value, index| {
        var result = compare_values(left_value, right_value, context.collations[index]);
        if (context.descending[index]) {
            result = -result;
        }
        if (result < 0) {
            return .lt;
        }
        if (result > 0) {
            return .gt;
        }
    }
    return .eq;
}

//
// One index entry under construction: its key values for sorting and, once sorted, its
// record payload for the btree.
//
pub const IndexEntry = struct {
    keys: []Value,
    payload: []u8,
};

//
// Builds the sorted btree cells of one index over a table: the indexed values of every row
// the partial condition admits, with the rowid or the primary key values appended as SQLite
// appends them. The caller frees the cells with btree_cells_deinit.
//
pub fn build_index_cells(
    env: *const EvalEnv,
    table: *const Table,
    index_columns: []const IndexColumn,
    where_expr: ?*Expr,
) Error![]BtreeCell {
    assert(table.name.len > 0);
    assert(index_columns.len > 0);
    const allocator = env.database.allocator;
    const cols = try table_rel_cols(allocator, table, table.name);
    var cols_relation = Relation{
        .cols = cols,
        .rows = .empty,
    };
    defer relation_deinit(allocator, &cols_relation);
    const pk_indexes = try table_pk_indexes(allocator, table);
    defer allocator.free(pk_indexes);
    var appended: std.ArrayList(usize) = .empty;
    defer appended.deinit(allocator);
    if (table.without_rowid) {
        for (pk_indexes) |pk_index| {
            var covered = false;
            for (index_columns) |column| {
                if (column.name) |name| {
                    if (std.ascii.eqlIgnoreCase(name, table.columns[pk_index].name)) {
                        covered = true;
                    }
                }
            }
            if (!covered) {
                try appended.append(allocator, pk_index);
            }
        }
    }
    const key_count = index_columns.len + appended.items.len + @intFromBool(!table.without_rowid);
    const collations = try allocator.alloc([]const u8, key_count);
    defer allocator.free(collations);
    const descending = try allocator.alloc(bool, key_count);
    defer allocator.free(descending);
    for (index_columns, 0..) |column, index| {
        collations[index] = column.collation;
        descending[index] = column.descending;
    }
    for (index_columns.len..key_count) |index| {
        collations[index] = "BINARY";
        descending[index] = false;
    }
    var entries: std.ArrayList(IndexEntry) = .empty;
    errdefer {
        for (entries.items) |entry| {
            values_deinit(allocator, entry.keys);
            allocator.free(entry.payload);
        }
        entries.deinit(allocator);
    }
    for (table.rows.items) |row| {
        const row_values = try allocator.alloc(Value, cols.len);
        defer allocator.free(row_values);
        for (row.values, 0..) |value, index| {
            row_values[index] = value;
        }
        if (cols.len > row.values.len) {
            row_values[row.values.len] = .{ .integer = row.rowid };
        }
        const context = RowContext{
            .cols = cols,
            .values = row_values,
            .outer = null,
        };
        if (where_expr) |expr| {
            const verdict = try eval_expr(env, &context, expr);
            const truth = value_truth(verdict);
            value_deinit(allocator, verdict);
            if (truth == null or !truth.?) {
                continue;
            }
        }
        const keys = try allocator.alloc(Value, key_count);
        var filled: usize = 0;
        errdefer {
            for (keys[0..filled]) |value| {
                value_deinit(allocator, value);
            }
            allocator.free(keys);
        }
        for (index_columns) |column| {
            if (column.expr) |expr| {
                keys[filled] = try eval_expr(env, &context, expr);
            } else {
                const name = column.name orelse "";
                if (table_column_index(table, name)) |column_index| {
                    keys[filled] = try value_clone(allocator, row.values[column_index]);
                } else {
                    keys[filled] = .{ .integer = row.rowid };
                }
            }
            filled += 1;
        }
        for (appended.items) |column_index| {
            keys[filled] = try value_clone(allocator, row.values[column_index]);
            filled += 1;
        }
        if (!table.without_rowid) {
            keys[filled] = .{ .integer = row.rowid };
            filled += 1;
        }
        const payload = try encode_record(allocator, keys);
        errdefer allocator.free(payload);
        try entries.append(allocator, .{
            .keys = keys,
            .payload = payload,
        });
    }
    const sort_context = KeySortContext{
        .collations = collations,
        .descending = descending,
    };
    std.sort.block(IndexEntry, entries.items, sort_context, index_entry_less);
    const cells = try allocator.alloc(BtreeCell, entries.items.len);
    for (entries.items, 0..) |entry, index| {
        cells[index] = .{
            .payload = entry.payload,
            .rowid = 0,
        };
        values_deinit(allocator, entry.keys);
    }
    entries.deinit(allocator);
    return cells;
}

//
// Returns whether one index entry sorts before another under the key context, for the sort
// that orders index cells.
//
pub fn index_entry_less(
    context: KeySortContext,
    left: IndexEntry,
    right: IndexEntry,
) bool {
    assert(left.keys.len == right.keys.len);
    assert(context.collations.len == left.keys.len);
    return compare_key_values(context, left.keys, right.keys) == .lt;
}

//
// Builds the sorted btree cells of a table: rowid order with the integer primary key stored
// as null for a rowid table, and primary key order with the key columns first in the record
// for a WITHOUT ROWID table. The caller frees the cells with btree_cells_deinit.
//
pub fn build_table_cells(
    allocator: std.mem.Allocator,
    table: *const Table,
) Error![]BtreeCell {
    assert(table.name.len > 0);
    assert(table.columns.len < 1000000);
    const record_columns = try table_record_columns(allocator, table);
    defer allocator.free(record_columns);
    const order = try allocator.alloc(usize, table.rows.items.len);
    defer allocator.free(order);
    for (order, 0..) |*slot, index| {
        slot.* = index;
    }
    if (table.without_rowid) {
        const pk_indexes = try table_pk_indexes(allocator, table);
        defer allocator.free(pk_indexes);
        const context = RowSortContext{
            .table = table,
            .pk_indexes = pk_indexes,
        };
        std.sort.block(usize, order, context, row_order_less);
    } else {
        const context = RowSortContext{
            .table = table,
            .pk_indexes = &.{},
        };
        std.sort.block(usize, order, context, row_order_less);
    }
    const cells = try allocator.alloc(BtreeCell, order.len);
    var filled: usize = 0;
    errdefer {
        for (cells[0..filled]) |cell| {
            allocator.free(cell.payload);
        }
        allocator.free(cells);
    }
    const ipk_index = table_ipk_index(table);
    for (order) |row_index| {
        const row = &table.rows.items[row_index];
        const record_values = try allocator.alloc(Value, record_columns.len);
        defer allocator.free(record_values);
        for (record_columns, 0..) |column_index, position| {
            if (ipk_index != null and ipk_index.? == column_index) {
                record_values[position] = .null;
            } else {
                record_values[position] = row.values[column_index];
            }
        }
        cells[filled] = .{
            .payload = try encode_record(allocator, record_values),
            .rowid = row.rowid,
        };
        filled += 1;
    }
    return cells;
}

//
// The sort context for table rows: the table and its primary key column indexes, empty for a
// rowid table where the rowid itself orders the rows.
//
pub const RowSortContext = struct {
    table: *const Table,
    pk_indexes: []const usize,
};

//
// Returns whether one row of a table sorts before another: by primary key values under their
// collations for a WITHOUT ROWID table, and by rowid otherwise.
//
pub fn row_order_less(context: RowSortContext, left: usize, right: usize) bool {
    assert(left < context.table.rows.items.len);
    assert(right < context.table.rows.items.len);
    const left_row = &context.table.rows.items[left];
    const right_row = &context.table.rows.items[right];
    if (context.pk_indexes.len == 0) {
        return left_row.rowid < right_row.rowid;
    }
    for (context.pk_indexes) |column_index| {
        const result = compare_values(
            left_row.values[column_index],
            right_row.values[column_index],
            context.table.columns[column_index].collation,
        );
        if (result != 0) {
            return result < 0;
        }
    }
    return left < right;
}

//
// One schema record under construction for a file image: its kind, name, table name, root
// page and SQL text, with the name and SQL owned where the entry built them.
//
pub const SchemaEntryBuild = struct {
    kind: []const u8,
    name: []const u8,
    table_name: []const u8,
    root_page: u32,
    sql: ?[]const u8,
    owned_name: ?[]u8,
    owned_sql: ?[]u8,
};

//
// Frees a list of schema entries under construction and the text they own.
//
pub fn schema_entries_deinit(
    allocator: std.mem.Allocator,
    entries: *std.ArrayList(SchemaEntryBuild),
) void {
    assert(@sizeOf(SchemaEntryBuild) > 0);
    assert(entries.items.len < 1000000);
    for (entries.items) |entry| {
        if (entry.owned_name) |name| {
            allocator.free(name);
        }
        if (entry.owned_sql) |sql| {
            allocator.free(sql);
        }
    }
    entries.deinit(allocator);
}

//
// Returns the SQL text a table schema record carries, rebuilding it from the definition when
// the table holds none, as a table created as a select may. The second field tells whether
// the caller owns the text.
//
pub fn table_schema_sql(
    allocator: std.mem.Allocator,
    table: *const Table,
) Error!struct { sql: []const u8, owned: ?[]u8 } {
    assert(table.name.len > 0);
    assert(@sizeOf(Table) > 0);
    if (table.sql) |sql| {
        return .{
            .sql = sql,
            .owned = null,
        };
    }
    const built = try build_create_table_sql(allocator, table);
    return .{
        .sql = built,
        .owned = built,
    };
}

//
// Builds the btree of one constraint index of a table and returns its root page, or zero for
// the primary key of a WITHOUT ROWID table, whose btree is the table itself and which takes
// no schema record.
//
pub fn build_auto_index(
    env: *const EvalEnv,
    builder: *PageBuilder,
    table: *const Table,
    auto_index: *const AutoIndex,
) Error!u32 {
    assert(table.name.len > 0);
    assert(auto_index.columns.len > 0);
    const allocator = env.database.allocator;
    if (table.without_rowid and std.mem.eql(u8, auto_index.origin, "pk")) {
        return 0;
    }
    const columns = try allocator.alloc(IndexColumn, auto_index.columns.len);
    var filled: usize = 0;
    errdefer {
        for (columns[0..filled]) |column| {
            if (column.name) |name| {
                allocator.free(name);
            }
            allocator.free(column.collation);
        }
        allocator.free(columns);
    }
    for (auto_index.columns) |column_index| {
        columns[filled] = .{
            .name = try allocator.dupe(u8, table.columns[column_index].name),
            .expr = null,
            .descending = false,
            .collation = try allocator.dupe(u8, table.columns[column_index].collation),
        };
        filled += 1;
    }
    defer {
        for (columns) |column| {
            if (column.name) |name| {
                allocator.free(name);
            }
            allocator.free(column.collation);
        }
        allocator.free(columns);
    }
    const cells = try build_index_cells(env, table, columns, null);
    defer btree_cells_deinit(allocator, cells);
    return build_btree(builder, cells, true, null);
}

//
// Writes the database as a genuine SQLite file image: every main-schema table, constraint
// index and explicit index rebuilds its btree, the schema records stand on page one with the
// original SQL text, and the header carries the counters and versions the database holds.
// Temp objects stay out of the image. The caller frees the result with the allocator given,
// which need not be the database allocator.
//
pub fn database_serialize(database: *Database, allocator: std.mem.Allocator) Error![]u8 {
    assert(database.page_size >= 512);
    assert(database.journal_mode.len > 0);
    if (!is_valid_page_size(database.page_size)) {
        return fail(database, 1, "invalid page size: {d}", .{database.page_size});
    }
    const env = EvalEnv{
        .database = database,
        .bindings = &.{},
        .ctes = null,
    };
    var builder = PageBuilder{
        .allocator = allocator,
        .page_size = database.page_size,
        .pages = .empty,
    };
    defer builder.deinit();
    _ = try builder.alloc_page();
    var entries: std.ArrayList(SchemaEntryBuild) = .empty;
    defer schema_entries_deinit(allocator, &entries);
    for (database.tables.items) |*table| {
        if (!std.ascii.eqlIgnoreCase(table.schema_name, "main")) {
            continue;
        }
        const sql_text = try table_schema_sql(allocator, table);
        errdefer if (sql_text.owned) |owned| allocator.free(owned);
        var kind: []const u8 = "table";
        var root_page: u32 = 0;
        if (table.is_view) {
            kind = "view";
        } else {
            const cells = try build_table_cells(allocator, table);
            defer btree_cells_deinit(allocator, cells);
            root_page = try build_btree(&builder, cells, table.without_rowid, null);
            table.root_page = root_page;
        }
        try entries.append(allocator, .{
            .kind = kind,
            .name = table.name,
            .table_name = table.name,
            .root_page = root_page,
            .sql = sql_text.sql,
            .owned_name = null,
            .owned_sql = sql_text.owned,
        });
        if (!table.is_view) {
            const auto_indexes = try table_auto_indexes(allocator, table);
            defer auto_indexes_deinit(allocator, auto_indexes);
            for (auto_indexes) |*auto_index| {
                const auto_root = try build_auto_index(&env, &builder, table, auto_index);
                if (auto_root == 0) {
                    continue;
                }
                const owned_name = try allocator.dupe(u8, auto_index.name);
                errdefer allocator.free(owned_name);
                try entries.append(allocator, .{
                    .kind = "index",
                    .name = owned_name,
                    .table_name = table.name,
                    .root_page = auto_root,
                    .sql = null,
                    .owned_name = owned_name,
                    .owned_sql = null,
                });
            }
        }
    }
    for (database.indexes.items) |*index| {
        const table_position = find_table(database, "main", index.table_name) orelse continue;
        const table = &database.tables.items[table_position];
        const cells = try build_index_cells(&env, table, index.columns, index.where_expr);
        defer btree_cells_deinit(allocator, cells);
        const root_page = try build_btree(&builder, cells, true, null);
        index.root_page = root_page;
        var owned_sql: ?[]u8 = null;
        var sql_text: ?[]const u8 = index.sql;
        if (sql_text == null) {
            owned_sql = try build_create_index_sql(allocator, index);
            sql_text = owned_sql;
        }
        errdefer if (owned_sql) |owned| allocator.free(owned);
        try entries.append(allocator, .{
            .kind = "index",
            .name = index.name,
            .table_name = index.table_name,
            .root_page = root_page,
            .sql = sql_text,
            .owned_name = null,
            .owned_sql = owned_sql,
        });
    }
    for (database.triggers.items) |*trigger| {
        try entries.append(allocator, .{
            .kind = "trigger",
            .name = trigger.name,
            .table_name = trigger.table_name,
            .root_page = 0,
            .sql = trigger.sql,
            .owned_name = null,
            .owned_sql = null,
        });
    }
    const schema_cells = try allocator.alloc(BtreeCell, entries.items.len);
    var schema_filled: usize = 0;
    defer {
        for (schema_cells[0..schema_filled]) |cell| {
            allocator.free(cell.payload);
        }
        allocator.free(schema_cells);
    }
    for (entries.items, 0..) |entry, index| {
        var sql_value: Value = .null;
        if (entry.sql) |sql| {
            sql_value = .{ .text = @constCast(sql) };
        }
        const values = [_]Value{
            .{ .text = @constCast(entry.kind) },
            .{ .text = @constCast(entry.name) },
            .{ .text = @constCast(entry.table_name) },
            .{ .integer = @intCast(entry.root_page) },
            sql_value,
        };
        schema_cells[schema_filled] = .{
            .payload = try encode_record(allocator, &values),
            .rowid = @intCast(index + 1),
        };
        schema_filled += 1;
    }
    _ = try build_btree(&builder, schema_cells, false, 1);
    var change_counter = database.change_counter;
    if (change_counter == 0) {
        change_counter = 1;
    }
    database.change_counter = change_counter;
    const page_count: u32 = @intCast(builder.pages.items.len);
    write_database_header(database, builder.pages.items[0], page_count, change_counter);
    database.next_root_page = page_count + 1;
    const image = try allocator.alloc(u8, @as(usize, page_count) * database.page_size);
    errdefer allocator.free(image);
    for (builder.pages.items, 0..) |page, index| {
        const start = index * database.page_size;
        @memcpy(image[start .. start + database.page_size], page);
    }
    return image;
}

//
// Rebuilds the CREATE INDEX text of an index that holds none, for its schema record. The
// caller frees the result.
//
pub fn build_create_index_sql(allocator: std.mem.Allocator, index: *const Index) Error![]u8 {
    assert(index.name.len > 0);
    assert(index.columns.len > 0);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    if (index.unique) {
        try out.appendSlice(allocator, "CREATE UNIQUE INDEX ");
    } else {
        try out.appendSlice(allocator, "CREATE INDEX ");
    }
    const quoted_name = try quote_identifier(allocator, index.name);
    defer allocator.free(quoted_name);
    try out.appendSlice(allocator, quoted_name);
    try out.appendSlice(allocator, " ON ");
    const quoted_table = try quote_identifier(allocator, index.table_name);
    defer allocator.free(quoted_table);
    try out.appendSlice(allocator, quoted_table);
    try out.append(allocator, '(');
    for (index.columns, 0..) |column, position| {
        if (position > 0) {
            try out.appendSlice(allocator, ", ");
        }
        if (column.expr) |expr| {
            const expr_text = try expr_to_sql(allocator, expr);
            defer allocator.free(expr_text);
            try out.appendSlice(allocator, expr_text);
        } else {
            const quoted = try quote_identifier(allocator, column.name orelse "");
            defer allocator.free(quoted);
            try out.appendSlice(allocator, quoted);
        }
        if (!std.ascii.eqlIgnoreCase(column.collation, "BINARY")) {
            try out.appendSlice(allocator, " COLLATE ");
            try out.appendSlice(allocator, column.collation);
        }
        if (column.descending) {
            try out.appendSlice(allocator, " DESC");
        }
    }
    try out.append(allocator, ')');
    if (index.where_expr) |where_expr| {
        const expr_text = try expr_to_sql(allocator, where_expr);
        defer allocator.free(expr_text);
        try out.appendSlice(allocator, " WHERE ");
        try out.appendSlice(allocator, expr_text);
    }
    return out.toOwnedSlice(allocator);
}

//
// Writes the hundred-byte database header onto the first page: the magic, page size, format
// versions, payload fractions, change counter, page count, schema cookie, encoding, user
// version, application identifier and the version fields a reader checks.
//
pub fn write_database_header(
    database: *Database,
    page: []u8,
    page_count: u32,
    change_counter: u32,
) void {
    assert(page.len >= 512);
    assert(page_count >= 1);
    @memcpy(page[0..16], "SQLite format 3\x00");
    var page_size_field: u16 = @intCast(database.page_size);
    if (database.page_size == 65536) {
        page_size_field = 1;
    }
    std.mem.writeInt(u16, page[16..18], page_size_field, .big);
    var format_version: u8 = 1;
    if (std.ascii.eqlIgnoreCase(database.journal_mode, "wal")) {
        format_version = 2;
    }
    page[18] = format_version;
    page[19] = format_version;
    page[20] = 0;
    page[21] = 64;
    page[22] = 32;
    page[23] = 32;
    std.mem.writeInt(u32, page[24..28], change_counter, .big);
    std.mem.writeInt(u32, page[28..32], page_count, .big);
    std.mem.writeInt(u32, page[32..36], 0, .big);
    std.mem.writeInt(u32, page[36..40], 0, .big);
    std.mem.writeInt(u32, page[40..44], database.schema_cookie, .big);
    std.mem.writeInt(u32, page[44..48], 4, .big);
    std.mem.writeInt(u32, page[48..52], 0, .big);
    std.mem.writeInt(u32, page[52..56], 0, .big);
    std.mem.writeInt(u32, page[56..60], 1, .big);
    std.mem.writeInt(u32, page[60..64], @bitCast(database.user_version_value), .big);
    std.mem.writeInt(u32, page[64..68], 0, .big);
    std.mem.writeInt(u32, page[68..72], @bitCast(database.application_id_value), .big);
    @memset(page[72..92], 0);
    std.mem.writeInt(u32, page[92..96], change_counter, .big);
    std.mem.writeInt(u32, page[96..100], 3054001, .big);
}

test {
    _ = @import("node-sqlite-core.test.zig");
}
