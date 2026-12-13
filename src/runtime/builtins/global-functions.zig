//
// Built-in area: global-functions. parseInt, parseFloat, isNaN, isFinite, the URI encoding and
// decoding functions, escape and unescape, on the global object. parseInt and parseFloat are the
// same function objects as Number.parseInt and Number.parseFloat, which number-methods.zig makes
// first.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const global_object = @import("global-object.zig");
const number_format = @import("../number-format.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;

//
// Installs this area's built-ins on the realm.
//
pub fn install(rt: *Runtime) void {
    const global = runtime_state.intrinsic(rt, .global_object);
    const number = runtime_state.intrinsic(rt, .number_constructor);
    assert(value_module.is_object(global));
    assert(value_module.is_object(number));
    for ([_][]const u8{ "parseFloat", "parseInt" }) |name| {
        const function = conversions.get_value_property(rt, number, define.key_of(rt, name)) catch {
            unreachable;
        };
        assert(value_module.is_object(function));
        global_object.define_global(rt, name, function);
    }
    _ = define.define_method(rt, global, "isNaN", is_nan, 1);
    _ = define.define_method(rt, global, "isFinite", is_finite, 1);
    _ = define.define_method(rt, global, "encodeURI", encode_uri, 1);
    _ = define.define_method(rt, global, "encodeURIComponent", encode_uri_component, 1);
    _ = define.define_method(rt, global, "decodeURI", decode_uri, 1);
    _ = define.define_method(rt, global, "decodeURIComponent", decode_uri_component, 1);
    _ = define.define_method(rt, global, "escape", escape, 1);
    _ = define.define_method(rt, global, "unescape", unescape, 1);
}

//
// The UTF-16 code units of ToString(argument 0), copied into memory the caller frees.
//
pub fn argument_units(rt: *Runtime, call: *const NativeCall) Thrown![]u16 {
    const text = try conversions.to_string(rt, argument(call, 0));
    const units = string.units_of(rt, text);
    const length = string.units_length(units);
    const gpa = runtime_state.system_allocator(rt);
    const copy = gpa.alloc(u16, length) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    for (0..length) |index| {
        copy[index] = string.unit_at(units, index);
    }
    return copy;
}

//
// Returns the index of the first unit of `units` that is not white space or a line terminator.
//
pub fn skip_white_space(units: []const u16) usize {
    var index: usize = 0;
    while (index < units.len and number_format.is_white_space(units[index])) {
        index += 1;
    }
    return index;
}

//
// parseInt(string, radix).
//
pub fn parse_int(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const units = try argument_units(rt, call);
    const gpa = runtime_state.system_allocator(rt);
    defer gpa.free(units);

    const radix = try conversions.to_int32(rt, argument(call, 1));
    return value_module.from_number(parse_int_units(gpa, units, radix));
}

//
// The number parseInt reads from `units` in `radix` (0 for the default), or NaN.
//
pub fn parse_int_units(gpa: Allocator, units: []const u16, radix_argument: i32) f64 {
    var position = skip_white_space(units);
    var negative = false;
    if (position < units.len and (units[position] == '-' or units[position] == '+')) {
        negative = units[position] == '-';
        position += 1;
    }
    var radix: u8 = 10;
    var strip_prefix = true;
    if (radix_argument != 0) {
        if (radix_argument < 2 or radix_argument > 36) {
            return std.math.nan(f64);
        }
        radix = @intCast(radix_argument);
        if (radix != 16) {
            strip_prefix = false;
        }
    }
    if (strip_prefix and position + 1 < units.len and units[position] == '0' and
        (units[position + 1] == 'x' or units[position + 1] == 'X'))
    {
        position += 2;
        radix = 16;
    }
    const start = position;
    while (position < units.len and units[position] < 0x80) {
        _ = std.fmt.charToDigit(@intCast(units[position]), radix) catch break;
        position += 1;
    }
    if (position == start) {
        return std.math.nan(f64);
    }
    const digits = gpa.alloc(u8, position - start) catch {
        return std.math.nan(f64);
    };
    defer gpa.free(digits);

    for (start..position) |index| {
        digits[index - start] = @intCast(units[index]);
    }
    var number: f64 = 0;
    if (radix == 10) {
        number = std.fmt.parseFloat(f64, digits) catch unreachable;
    } else if (std.math.isPowerOfTwo(radix)) {
        number = number_format.parse_integer_digits(digits, radix);
    } else {
        for (digits) |character| {
            const digit = std.fmt.charToDigit(character, radix) catch unreachable;
            number = number * @as(f64, @floatFromInt(radix)) + @as(f64, @floatFromInt(digit));
        }
    }
    if (negative) {
        return -number;
    }
    return number;
}

//
// parseFloat(string).
//
pub fn parse_float(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const units = try argument_units(rt, call);
    const gpa = runtime_state.system_allocator(rt);
    defer gpa.free(units);

    return value_module.from_number(parse_float_units(gpa, units));
}

//
// The number the longest StrDecimalLiteral prefix of `units` after white space reads as, or NaN.
//
pub fn parse_float_units(gpa: Allocator, units: []const u16) f64 {
    var position = skip_white_space(units);
    const start = position;
    var negative = false;
    if (position < units.len and (units[position] == '-' or units[position] == '+')) {
        negative = units[position] == '-';
        position += 1;
    }
    const infinity = std.unicode.utf8ToUtf16LeStringLiteral("Infinity");
    if (std.mem.startsWith(u16, units[position..], infinity)) {
        if (negative) {
            return -std.math.inf(f64);
        }
        return std.math.inf(f64);
    }
    var digit_count: usize = 0;
    while (position < units.len and is_digit(units[position])) {
        position += 1;
        digit_count += 1;
    }
    if (position < units.len and units[position] == '.') {
        position += 1;
        while (position < units.len and is_digit(units[position])) {
            position += 1;
            digit_count += 1;
        }
    }
    if (digit_count == 0) {
        return std.math.nan(f64);
    }
    if (position < units.len and (units[position] == 'e' or units[position] == 'E')) {
        var exponent_end = position + 1;
        if (exponent_end < units.len and (units[exponent_end] == '-' or units[exponent_end] == '+')) {
            exponent_end += 1;
        }
        const exponent_digits = exponent_end;
        while (exponent_end < units.len and is_digit(units[exponent_end])) {
            exponent_end += 1;
        }
        if (exponent_end > exponent_digits) {
            position = exponent_end;
        }
    }
    var ascii: [512]u8 = undefined;
    if (position - start <= ascii.len) {
        for (start..position) |index| {
            ascii[index - start] = @intCast(units[index]);
        }
        return number_format.parse_numeric_literal(ascii[0 .. position - start]);
    }
    return parse_float_long(gpa, units[start..position]);
}

//
// Reads a decimal literal prefix too long for the stack buffer.
//
pub fn parse_float_long(gpa: Allocator, units: []const u16) f64 {
    const buffer = gpa.alloc(u8, units.len) catch {
        return std.math.nan(f64);
    };
    defer gpa.free(buffer);

    for (units, 0..) |unit, index| {
        buffer[index] = @intCast(unit);
    }
    return number_format.parse_numeric_literal(buffer);
}

//
// Whether a code unit is an ASCII decimal digit.
//
pub fn is_digit(unit: u16) bool {
    return unit >= '0' and unit <= '9';
}

//
// isNaN(number).
//
pub fn is_nan(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const number = try conversions.to_number(rt, argument(call, 0));
    return value_module.from_boolean(std.math.isNan(number));
}

//
// isFinite(number).
//
pub fn is_finite(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const number = try conversions.to_number(rt, argument(call, 0));
    return value_module.from_boolean(std.math.isFinite(number));
}

//
// The characters encodeURI leaves as they are besides letters, digits and -_.!~*'().
//
pub const uri_reserved = ";/?:@&=+$,#";

//
// Whether encodeURIComponent leaves a code unit as it is.
//
pub fn is_uri_unreserved(unit: u16) bool {
    if (unit >= 0x80) {
        return false;
    }
    const character: u8 = @intCast(unit);
    return std.ascii.isAlphanumeric(character) or std.mem.indexOfScalar(u8, "-_.!~*'()", character) != null;
}

//
// encodeURI(uri).
//
pub fn encode_uri(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return encode(rt, call, uri_reserved);
}

//
// encodeURIComponent(uriComponent).
//
pub fn encode_uri_component(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return encode(rt, call, "");
}

//
// Encode(string, extraUnescaped): percent-encodes the UTF-8 bytes of every code point outside
// the unreserved set and `extra`; a lone surrogate throws a URIError.
//
pub fn encode(rt: *Runtime, call: *const NativeCall, extra: []const u8) Thrown!Value {
    const units = try argument_units(rt, call);
    const gpa = runtime_state.system_allocator(rt);
    defer gpa.free(units);

    var output: std.ArrayList(u8) = .empty;
    defer output.deinit(gpa);

    const ok = encode_units(gpa, units, extra, &output) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    if (!ok) {
        return errors.throw_error(rt, .uri_error, "URI malformed");
    }
    return string.string_from_latin1(rt, output.items);
}

//
// Appends the encoding of `units` to `output`; returns false on a lone surrogate.
//
pub fn encode_units(gpa: Allocator, units: []const u16, extra: []const u8, output: *std.ArrayList(u8)) Allocator.Error!bool {
    var index: usize = 0;
    while (index < units.len) {
        const unit = units[index];
        if (is_uri_unreserved(unit) or (unit < 0x80 and std.mem.indexOfScalar(u8, extra, @intCast(unit)) != null)) {
            try output.append(gpa, @intCast(unit));
            index += 1;
            continue;
        }
        var code_point: u21 = unit;
        if (unit >= 0xDC00 and unit <= 0xDFFF) {
            return false;
        }
        if (unit >= 0xD800 and unit <= 0xDBFF) {
            if (index + 1 >= units.len or units[index + 1] < 0xDC00 or units[index + 1] > 0xDFFF) {
                return false;
            }
            code_point = 0x10000 + ((@as(u21, unit) - 0xD800) << 10) + (units[index + 1] - 0xDC00);
            index += 1;
        }
        index += 1;
        var bytes: [4]u8 = undefined;
        const length = std.unicode.utf8Encode(code_point, &bytes) catch unreachable;
        for (bytes[0..length]) |byte| {
            try append_percent(gpa, output, byte);
        }
    }
    return true;
}

//
// Appends %XX for a byte, with uppercase hex digits.
//
pub fn append_percent(gpa: Allocator, output: *std.ArrayList(u8), byte: u8) Allocator.Error!void {
    const hex = "0123456789ABCDEF";
    try output.append(gpa, '%');
    try output.append(gpa, hex[byte >> 4]);
    try output.append(gpa, hex[byte & 15]);
}

//
// decodeURI(encodedURI).
//
pub fn decode_uri(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return decode(rt, call, uri_reserved);
}

//
// decodeURIComponent(encodedURIComponent).
//
pub fn decode_uri_component(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return decode(rt, call, "");
}

//
// Decode(string, preserveEscapeSet): replaces each escape sequence with the code point its
// UTF-8 bytes encode, keeping escapes of characters in `preserve`; a malformed one throws a
// URIError.
//
pub fn decode(rt: *Runtime, call: *const NativeCall, preserve: []const u8) Thrown!Value {
    const units = try argument_units(rt, call);
    const gpa = runtime_state.system_allocator(rt);
    defer gpa.free(units);

    var output: std.ArrayList(u16) = .empty;
    defer output.deinit(gpa);

    const ok = decode_units(gpa, units, preserve, &output) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    if (!ok) {
        return errors.throw_error(rt, .uri_error, "URI malformed");
    }
    return string.string_from_utf16(rt, output.items);
}

//
// Returns the byte of the escape %XX at `index`, or null when there is none.
//
pub fn escaped_byte(units: []const u16, index: usize) ?u8 {
    if (index + 2 >= units.len or units[index] != '%') {
        return null;
    }
    const high = hex_digit(units[index + 1]) orelse return null;
    const low = hex_digit(units[index + 2]) orelse return null;
    return high * 16 + low;
}

//
// The value of a hex digit, or null.
//
pub fn hex_digit(unit: u16) ?u8 {
    if (unit >= 0x80) {
        return null;
    }
    return std.fmt.charToDigit(@intCast(unit), 16) catch null;
}

//
// Appends the decoding of `units` to `output`; returns false when an escape is malformed.
//
pub fn decode_units(gpa: Allocator, units: []const u16, preserve: []const u8, output: *std.ArrayList(u16)) Allocator.Error!bool {
    var index: usize = 0;
    while (index < units.len) {
        if (units[index] != '%') {
            try output.append(gpa, units[index]);
            index += 1;
            continue;
        }
        const first = escaped_byte(units, index) orelse return false;
        if (first < 0x80) {
            if (std.mem.indexOfScalar(u8, preserve, first) != null) {
                try output.appendSlice(gpa, units[index .. index + 3]);
            } else {
                try output.append(gpa, first);
            }
            index += 3;
            continue;
        }
        const length = std.unicode.utf8ByteSequenceLength(first) catch return false;
        if (length == 1) {
            return false;
        }
        var bytes: [4]u8 = undefined;
        bytes[0] = first;
        for (1..length) |offset| {
            bytes[offset] = escaped_byte(units, index + offset * 3) orelse return false;
        }
        const code_point = std.unicode.utf8Decode(bytes[0..length]) catch return false;
        if (code_point >= 0x10000) {
            const shifted = code_point - 0x10000;
            try output.append(gpa, @intCast(0xD800 + (shifted >> 10)));
            try output.append(gpa, @intCast(0xDC00 + (shifted & 0x3FF)));
        } else {
            try output.append(gpa, @intCast(code_point));
        }
        index += @as(usize, length) * 3;
    }
    return true;
}

//
// escape(string).
//
pub fn escape(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const units = try argument_units(rt, call);
    const gpa = runtime_state.system_allocator(rt);
    defer gpa.free(units);

    var output: std.ArrayList(u8) = .empty;
    defer output.deinit(gpa);

    escape_units(gpa, units, &output) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    return string.string_from_latin1(rt, output.items);
}

//
// Appends escape's encoding of `units`: %XX below 256, %uXXXX above.
//
pub fn escape_units(gpa: Allocator, units: []const u16, output: *std.ArrayList(u8)) Allocator.Error!void {
    for (units) |unit| {
        if (unit < 0x80 and (std.ascii.isAlphanumeric(@intCast(unit)) or
            std.mem.indexOfScalar(u8, "@*_+-./", @intCast(unit)) != null))
        {
            try output.append(gpa, @intCast(unit));
        } else if (unit < 256) {
            try append_percent(gpa, output, @intCast(unit));
        } else {
            const hex = "0123456789ABCDEF";
            try output.appendSlice(gpa, "%u");
            try output.append(gpa, hex[unit >> 12]);
            try output.append(gpa, hex[(unit >> 8) & 15]);
            try output.append(gpa, hex[(unit >> 4) & 15]);
            try output.append(gpa, hex[unit & 15]);
        }
    }
}

//
// unescape(string).
//
pub fn unescape(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const units = try argument_units(rt, call);
    const gpa = runtime_state.system_allocator(rt);
    defer gpa.free(units);

    var output: std.ArrayList(u16) = .empty;
    defer output.deinit(gpa);

    unescape_units(gpa, units, &output) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    return string.string_from_utf16(rt, output.items);
}

//
// Appends unescape's decoding of `units`: %uXXXX and %XX become their code unit.
//
pub fn unescape_units(gpa: Allocator, units: []const u16, output: *std.ArrayList(u16)) Allocator.Error!void {
    var index: usize = 0;
    while (index < units.len) {
        if (units[index] == '%' and index + 5 < units.len + 0 and units[index + 1] == 'u') {
            if (four_hex(units[index + 2 .. index + 6])) |unit| {
                try output.append(gpa, unit);
                index += 6;
                continue;
            }
        }
        if (escaped_byte(units, index)) |byte| {
            try output.append(gpa, byte);
            index += 3;
            continue;
        }
        try output.append(gpa, units[index]);
        index += 1;
    }
}

//
// The code unit four hex digits spell, or null.
//
pub fn four_hex(units: []const u16) ?u16 {
    assert(units.len == 4);
    var result: u16 = 0;
    for (units) |unit| {
        const digit = hex_digit(unit) orelse return null;
        result = result * 16 + digit;
    }
    return result;
}

test {
    _ = @import("global-functions.test.zig");
}
