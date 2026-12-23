//
// Built-in area: Intl.NumberFormat (ECMA-402 15) and the toLocaleString of Number and BigInt.
//
// The constructor reads the options the way V8 does and keeps what it resolved in the object's
// fields. Formatting turns the argument into an exact decimal (intl-decimal.zig), then
// intl-number-pattern.zig rounds it and writes it in English. jsn has English data only
// (intl.zig), so every locale formats as en-US, and the only numbering system is latn.
//

const std = @import("std");
const array = @import("../array.zig");
const bigint = @import("../bigint.zig");
const collator = @import("intl-collator.zig");
const conversions = @import("../conversions.zig");
const decimal = @import("intl-decimal.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const intl = @import("intl.zig");
const number_format = @import("../number-format.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const operators = @import("../operators.zig");
const pattern = @import("intl-number-pattern.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const symbol = @import("../symbol.zig");
const value_module = @import("../value.zig");

const Allocator = std.mem.Allocator;
const Decimal = decimal.Decimal;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const undefined_value = value_module.undefined_value;

const owner = "Intl.NumberFormat";

//
// The fields of a NumberFormat: the locale and numbering system as strings, the currency code
// as a string, and the rest of pattern.Settings as numbers.
//
pub const field = struct {
    pub const locale = 0;
    pub const numbering_system = 1;
    pub const currency = 2;
    pub const style = 3;
    pub const currency_display = 4;
    pub const currency_sign = 5;
    pub const unit = 6;
    pub const per_unit = 7;
    pub const unit_display = 8;
    pub const notation = 9;
    pub const compact_display = 10;
    pub const grouping = 11;
    pub const sign_display = 12;
    pub const digits = 13; // the ten fields of Digits, in its order
    pub const bound_format = 23;
    pub const count = 24;
};

const rounding_increments = [_]u16{ 1, 2, 5, 10, 20, 25, 50, 100, 200, 250, 500, 1000, 2000, 2500, 5000 };

pub fn install(rt: *Runtime) Value {
    const prototype = object.create_object(rt, runtime_state.intrinsic(rt, .object_prototype));
    const constructor = define.create_constructor(rt, construct, "NumberFormat", 0, prototype, 0);
    _ = define.define_method(rt, constructor, "supportedLocalesOf", supported_locales_of, 1);
    _ = define.define_method(rt, prototype, "resolvedOptions", resolved_options, 0);
    _ = define.define_method(rt, prototype, "formatToParts", format_to_parts, 1);
    define.define_getter(rt, prototype, define.key_of(rt, "format"), format_getter, null);
    _ = define.define_method(rt, prototype, "formatRange", format_range, 2);
    _ = define.define_method(rt, prototype, "formatRangeToParts", format_range_to_parts, 2);
    define.define_string_tag(rt, prototype, "Intl.NumberFormat");
    define.set_intrinsic(rt, .intl_number_format_prototype, prototype);
    define.set_intrinsic(rt, .intl_number_format_constructor, constructor);
    // %Intl%.[[FallbackSymbol]], kept in a slot of the constructor.
    define.slots_of(constructor)[0] = symbol.create_symbol(rt, string.string_from_latin1(rt, "IntlLegacyConstructedSymbol"));
    return constructor;
}

//
// %Intl%.[[FallbackSymbol]]: the symbol an old-style constructor call keeps its service under.
//
pub fn fallback_symbol(rt: *Runtime) Value {
    return define.slots_of(runtime_state.intrinsic(rt, .intl_number_format_constructor))[0];
}

fn out_of_memory(rt: *Runtime) noreturn {
    runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
}

//
// Intl.NumberFormat(locales, options), with or without new.
//
pub fn construct(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try create(rt, call.new_target, argument(call, 0), argument(call, 1));
    if (call.new_target == undefined_value and value_module.is_object(call.this)) {
        // ChainNumberFormat: an old-style call on an object made from the prototype keeps the
        // NumberFormat under the fallback symbol, where UnwrapNumberFormat finds it.
        const constructor = runtime_state.intrinsic(rt, .intl_number_format_constructor);
        if (try operators.ordinary_has_instance(rt, constructor, call.this)) {
            const descriptor = object.data_descriptor(made, 0);
            try object.define_property_or_throw(rt, call.this, fallback_symbol(rt), &descriptor);
            return call.this;
        }
    }
    return made;
}

//
// UnwrapNumberFormat(nf), which resolvedOptions and the format getter use: a NumberFormat, or
// the one an old-style call kept on an object made from the prototype.
//
fn unwrap(rt: *Runtime, receiver: Value, comptime method: []const u8) Thrown!Value {
    if (object_layout.is_class(receiver, .intl_number_format)) return receiver;
    if (!value_module.is_object(receiver)) return intl.require_service(rt, receiver, .intl_number_format, method);
    var fallback = undefined_value;
    const constructor = runtime_state.intrinsic(rt, .intl_number_format_constructor);
    if (try operators.ordinary_has_instance(rt, constructor, receiver)) {
        fallback = try object.get(rt, receiver, fallback_symbol(rt), receiver);
        if (object_layout.is_class(fallback, .intl_number_format)) return fallback;
    }
    return intl.require_service(rt, fallback, .intl_number_format, "UnwrapNumberFormat");
}

//
// A new NumberFormat for locales and options.
//
pub fn create(rt: *Runtime, new_target: Value, locales: Value, options: Value) Thrown!Value {
    const made = try intl.create_service_object(rt, .intl_number_format, new_target, .intl_number_format_prototype, field.count);
    try initialize(rt, made, locales, options);
    return made;
}

fn throw_out_of_range(rt: *Runtime, comptime name: []const u8) Thrown {
    return errors.throw_range_error(rt, name ++ " value is out of range.");
}

//
// DefaultNumberOption: undefined as `fallback`, else a number from minimum to maximum, floored.
//
pub fn default_number_option(rt: *Runtime, value: Value, minimum: u32, maximum: u32, fallback: ?u32, comptime name: []const u8) Thrown!?u32 {
    if (value == undefined_value) return fallback;
    const number = try conversions.to_number(rt, value);
    if (std.math.isNan(number) or number < @as(f64, @floatFromInt(minimum)) or number > @as(f64, @floatFromInt(maximum))) {
        return throw_out_of_range(rt, name);
    }
    return @intFromFloat(@floor(number));
}

fn get_value(rt: *Runtime, options: Value, comptime name: []const u8) Thrown!Value {
    return object.get(rt, options, define.key_of(rt, name), options);
}

//
// SetNumberFormatDigitOptions(options, mnfdDefault, mxfdDefault, notation), which
// Intl.PluralRules shares. V8 does not take the maximum fraction digits default from the minimum
// when roundingIncrement is not 1, so an increment needs both given.
//
pub fn set_digit_options(
    rt: *Runtime,
    options: Value,
    minimum_fraction_default: u32,
    maximum_fraction_default: u32,
    notation: pattern.Notation,
    comptime service: []const u8,
) Thrown!pattern.Digits {
    var digits: pattern.Digits = .{};
    digits.minimum_integer = @intCast((try default_number_option(rt, try get_value(rt, options, "minimumIntegerDigits"), 1, 21, 1, "minimumIntegerDigits")).?);
    const minimum_fraction = try get_value(rt, options, "minimumFractionDigits");
    const maximum_fraction = try get_value(rt, options, "maximumFractionDigits");
    const minimum_significant = try get_value(rt, options, "minimumSignificantDigits");
    const maximum_significant = try get_value(rt, options, "maximumSignificantDigits");
    const increment = (try default_number_option(rt, try get_value(rt, options, "roundingIncrement"), 1, 5000, 1, "roundingIncrement")).?;
    if (std.mem.indexOfScalar(u16, &rounding_increments, @intCast(increment)) == null) {
        return throw_out_of_range(rt, "roundingIncrement");
    }
    digits.increment = @intCast(increment);
    digits.mode = @enumFromInt(try intl.get_string_option(rt, options, "roundingMode", &decimal.rounding_mode_names, service) orelse 6);
    const priority: pattern.RoundingPriority = @enumFromInt(try intl.get_string_option(rt, options, "roundingPriority", &pattern.rounding_priority_names, service) orelse 0);
    digits.priority = priority;
    digits.trailing_zero = @enumFromInt(try intl.get_string_option(rt, options, "trailingZeroDisplay", &pattern.trailing_zero_display_names, service) orelse 0);
    const has_significant = minimum_significant != undefined_value or maximum_significant != undefined_value;
    const has_fraction = minimum_fraction != undefined_value or maximum_fraction != undefined_value;
    var need_significant = true;
    var need_fraction = true;
    if (priority == .auto) {
        need_significant = has_significant;
        if (need_significant or (!has_fraction and notation == .compact)) need_fraction = false;
    }
    if (need_significant) {
        if (has_significant) {
            const minimum = (try default_number_option(rt, minimum_significant, 1, 21, 1, "minimumSignificantDigits")).?;
            const maximum = (try default_number_option(rt, maximum_significant, minimum, 21, 21, "maximumSignificantDigits")).?;
            digits.minimum_significant = @intCast(minimum);
            digits.maximum_significant = @intCast(maximum);
        }
    }
    if (need_fraction) {
        if (has_fraction) {
            var minimum = try default_number_option(rt, minimum_fraction, 0, 100, null, "minimumFractionDigits");
            var maximum = try default_number_option(rt, maximum_fraction, 0, 100, null, "maximumFractionDigits");
            if (minimum == null) {
                minimum = @min(minimum_fraction_default, maximum.?);
            } else if (maximum == null) {
                maximum = @max(maximum_fraction_default, minimum.?);
            } else if (minimum.? > maximum.?) {
                return throw_out_of_range(rt, "maximumFractionDigits");
            }
            digits.minimum_fraction = @intCast(minimum.?);
            digits.maximum_fraction = @intCast(maximum.?);
        } else {
            digits.minimum_fraction = @intCast(minimum_fraction_default);
            digits.maximum_fraction = @intCast(maximum_fraction_default);
        }
    }
    if (!need_significant and !need_fraction) {
        digits.minimum_fraction = 0;
        digits.maximum_fraction = 0;
        digits.minimum_significant = 1;
        digits.maximum_significant = 2;
        digits.rounding_type = .more_precision;
        digits.priority = .more_precision;
    } else if (priority == .auto) {
        digits.rounding_type = if (has_significant) .significant_digits else .fraction_digits;
    } else {
        digits.rounding_type = if (priority == .more_precision) .more_precision else .less_precision;
    }
    if (digits.increment != 1) {
        if (digits.rounding_type != .fraction_digits) return errors.throw_type_error(rt, "RoundingType is not fractionDigits");
        if (digits.maximum_fraction != digits.minimum_fraction) return throw_out_of_range(rt, "maximumFractionDigits");
    }
    return digits;
}

fn is_well_formed_currency(rt: *Runtime, text: Value) bool {
    const units = string.units_of(rt, text);
    if (string.units_length(units) != 3) return false;
    for (0..3) |index| {
        const unit = string.unit_at(units, index);
        if (unit >= 0x80 or !std.ascii.isAlphabetic(@intCast(unit))) return false;
    }
    return true;
}

fn throw_invalid_unit(rt: *Runtime, kind: errors.ErrorKind, unit: Value) Thrown {
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, "Invalid unit argument for Intl.NumberFormat() '");
    if (unit != undefined_value) errors.append_string(rt, &message, unit);
    errors.append_text(rt, &message, "'");
    return errors.throw_built(rt, kind, &message);
}

//
// The numberingSystem option: V8's RangeError for a value that is not a Unicode type sequence,
// and "latn", the one system jsn has, as the option ResolveLocale takes; any other is ignored.
//
pub fn read_numbering_system(rt: *Runtime, options: Value) Thrown!?[]const u8 {
    const numbering_system = try intl.get_text_option(rt, options, "numberingSystem");
    if (numbering_system == undefined_value) return null;
    if (!collator.is_type_sequence(rt, numbering_system)) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, "Invalid numberingSystem : ");
        errors.append_string(rt, &message, numbering_system);
        return errors.throw_built(rt, .range_error, &message);
    }
    return if (string.equals_latin1(rt, numbering_system, "latn")) "latn" else null;
}

//
// InitializeNumberFormat(numberFormat, locales, options).
//
pub fn initialize(rt: *Runtime, number_format_object: Value, locales: Value, options_argument: Value) Thrown!void {
    const gpa = runtime_state.system_allocator(rt);
    var requested = try intl.canonicalize_locale_list(rt, locales);
    defer requested.deinit(gpa);
    if (options_argument == value_module.null_value) {
        return errors.throw_type_error(rt, "Intl.NumberFormat called on null or undefined");
    }
    const options = try intl.coerce_options(rt, options_argument);
    try intl.read_locale_matcher(rt, options, owner);
    const numbering_option = try read_numbering_system(rt, options);
    const resolved = intl.resolve_locale(&requested, &.{.{ .key = "nu", .supported = &intl.supported_numbering_systems, .option = numbering_option }});

    // SetNumberFormatUnitOptions.
    const style: pattern.Style = @enumFromInt(try intl.get_string_option(rt, options, "style", &pattern.style_names, owner) orelse 0);
    const currency = try intl.get_text_option(rt, options, "currency");
    if (currency != undefined_value and !is_well_formed_currency(rt, currency)) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, "Invalid currency code : ");
        errors.append_string(rt, &message, currency);
        return errors.throw_built(rt, .range_error, &message);
    }
    const currency_display = try intl.get_string_option(rt, options, "currencyDisplay", &pattern.currency_display_names, owner) orelse 1;
    const currency_sign = try intl.get_string_option(rt, options, "currencySign", &pattern.currency_sign_names, owner) orelse 0;
    const unit = try intl.get_text_option(rt, options, "unit");
    var unit_pair: [2]u8 = .{ 0, pattern.no_unit };
    if (unit != undefined_value) {
        const text = intl.utf8_of(rt, unit);
        defer gpa.free(text);
        unit_pair = pattern.parse_unit(text) orelse return throw_invalid_unit(rt, .range_error, unit);
    }
    const unit_display = try intl.get_string_option(rt, options, "unitDisplay", &pattern.unit_display_names, owner) orelse 0;
    if (style == .currency and currency == undefined_value) {
        return errors.throw_type_error(rt, "Currency code is required with currency style.");
    }
    if (style == .unit and unit == undefined_value) {
        return throw_invalid_unit(rt, .type_error, undefined_value);
    }
    var code: [3]u8 = "USD".*;
    if (currency != undefined_value) {
        const units = string.units_of(rt, currency);
        for (0..3) |index| code[index] = std.ascii.toUpper(@intCast(string.unit_at(units, index)));
    }

    const notation: pattern.Notation = @enumFromInt(try intl.get_string_option(rt, options, "notation", &pattern.notation_names, owner) orelse 0);
    var minimum_fraction_default: u32 = 0;
    var maximum_fraction_default: u32 = if (style == .percent) 0 else 3;
    if (style == .currency and notation == .standard) {
        const digits = pattern.currency_facts(&code).digits;
        minimum_fraction_default = digits;
        maximum_fraction_default = digits;
    }
    const digits = try set_digit_options(rt, options, minimum_fraction_default, maximum_fraction_default, notation, owner);
    const compact_display = try intl.get_string_option(rt, options, "compactDisplay", &pattern.compact_display_names, owner) orelse 0;
    const default_grouping: pattern.Grouping = if (notation == .compact) .min2 else .auto;
    const grouping = try read_grouping(rt, options, default_grouping);
    const sign_display = try intl.get_string_option(rt, options, "signDisplay", &pattern.sign_display_names, owner) orelse 0;

    const fields = intl.fields_of(number_format_object);
    fields[field.locale] = string.string_from_latin1(rt, resolved.locale());
    fields[field.numbering_system] = string.string_from_latin1(rt, resolved.values[0]);
    fields[field.currency] = string.string_from_latin1(rt, &code);
    const numbers = [_]usize{
        @intFromEnum(style),    currency_display, currency_sign,          unit_pair[0], unit_pair[1],
        unit_display,           @intFromEnum(notation), compact_display, @intFromEnum(grouping), sign_display,
    };
    for (numbers, field.style..) |number, index| {
        fields[index] = value_module.from_number(@floatFromInt(number));
    }
    store_digits(fields, field.digits, digits);
}

//
// GetBooleanOrStringNumberFormatOption for useGrouping: true is always, a false value is off,
// "true" and "false" are the default, and the rest must be min2, auto or always.
//
fn read_grouping(rt: *Runtime, options: Value, default_grouping: pattern.Grouping) Thrown!pattern.Grouping {
    const raw = try get_value(rt, options, "useGrouping");
    if (raw == undefined_value) return default_grouping;
    if (raw == value_module.true_value) return .always;
    if (!conversions.to_boolean(raw)) return .off;
    const text = try conversions.to_string(rt, raw);
    if (string.equals_latin1(rt, text, "true") or string.equals_latin1(rt, text, "false")) return default_grouping;
    for ([_]pattern.Grouping{ .min2, .auto, .always }) |grouping| {
        if (string.equals_latin1(rt, text, pattern.grouping_names[@intFromEnum(grouping)])) return grouping;
    }
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, "Value ");
    errors.append_string(rt, &message, text);
    errors.append_text(rt, &message, " out of range for Intl.NumberFormat options property useGrouping");
    return errors.throw_built(rt, .range_error, &message);
}

fn number_at(fields: []const Value, index: usize) u16 {
    return @intFromFloat(value_module.to_number_unchecked(fields[index]));
}

//
// The digit options kept in fields from `first`, in the order of pattern.Digits.
//
pub fn digits_at(fields: []const Value, first: usize) pattern.Digits {
    return .{
        .minimum_integer = @intCast(number_at(fields, first)),
        .minimum_fraction = @intCast(number_at(fields, first + 1)),
        .maximum_fraction = @intCast(number_at(fields, first + 2)),
        .minimum_significant = @intCast(number_at(fields, first + 3)),
        .maximum_significant = @intCast(number_at(fields, first + 4)),
        .rounding_type = @enumFromInt(number_at(fields, first + 5)),
        .priority = @enumFromInt(number_at(fields, first + 6)),
        .increment = number_at(fields, first + 7),
        .mode = @enumFromInt(number_at(fields, first + 8)),
        .trailing_zero = @enumFromInt(number_at(fields, first + 9)),
    };
}

//
// Writes digit options into fields from `first`.
//
pub fn store_digits(fields: []Value, first: usize, digits: pattern.Digits) void {
    const numbers = [_]usize{
        digits.minimum_integer,             digits.minimum_fraction,           digits.maximum_fraction,
        digits.minimum_significant,         digits.maximum_significant,        @intFromEnum(digits.rounding_type),
        @intFromEnum(digits.priority),      digits.increment,                  @intFromEnum(digits.mode),
        @intFromEnum(digits.trailing_zero),
    };
    for (numbers, first..) |number, index| {
        fields[index] = value_module.from_number(@floatFromInt(number));
    }
}

//
// The settings a NumberFormat formats with.
//
pub fn settings_of(rt: *Runtime, number_format_object: Value) pattern.Settings {
    const fields = intl.fields_of(number_format_object);
    var settings: pattern.Settings = .{
        .style = @enumFromInt(number_at(fields, field.style)),
        .currency_display = @enumFromInt(number_at(fields, field.currency_display)),
        .currency_sign = @enumFromInt(number_at(fields, field.currency_sign)),
        .unit = @intCast(number_at(fields, field.unit)),
        .per_unit = @intCast(number_at(fields, field.per_unit)),
        .unit_display = @enumFromInt(number_at(fields, field.unit_display)),
        .notation = @enumFromInt(number_at(fields, field.notation)),
        .compact_display = @enumFromInt(number_at(fields, field.compact_display)),
        .grouping = @enumFromInt(number_at(fields, field.grouping)),
        .sign_display = @enumFromInt(number_at(fields, field.sign_display)),
        .digits = digits_at(fields, field.digits),
    };
    const code = string.latin1_units_of(string.flat_of(rt, fields[field.currency]));
    @memcpy(&settings.currency, code[0..3]);
    return settings;
}

//
// ToIntlMathematicalValue(value): a BigInt exactly, a string as the exact decimal it spells (NaN
// when it is not a numeric literal), anything else as its Number.
//
pub fn to_intl_value(rt: *Runtime, arena: Allocator, value: Value, increment: u16) Thrown!Decimal {
    const primitive = try conversions.to_primitive(rt, value, .number);
    if (value_module.is_bigint(primitive)) {
        return decimal.from_big_integer(arena, bigint.const_of(primitive), false) catch out_of_memory(rt);
    }
    if (value_module.is_string(primitive)) {
        const number = number_format.string_to_number(rt, primitive);
        if (std.math.isNan(number)) return .{ .kind = .nan };
        const units = string.units_of(rt, primitive);
        const length = string.units_length(units);
        var start: usize = 0;
        var end = length;
        while (start < end and number_format.is_white_space(string.unit_at(units, start))) start += 1;
        while (end > start and number_format.is_white_space(string.unit_at(units, end - 1))) end -= 1;
        // A numeric literal is ASCII, so the trimmed text copies unit by unit.
        const text = arena.alloc(u8, end - start) catch out_of_memory(rt);
        for (text, start..) |*byte, index| byte.* = @truncate(string.unit_at(units, index));
        return decimal.from_text(arena, text, number) catch out_of_memory(rt);
    }
    const number = try conversions.to_number(rt, primitive);
    return number_value(rt, arena, number, increment);
}

//
// A Number as the decimal NumberFormat rounds: its shortest digits, except that ICU rounds to an
// increment other than 1 or 5 (by dividing by it) from the digits of its fast conversion.
//
pub fn number_value(rt: *Runtime, arena: Allocator, number: f64, increment: u16) Decimal {
    const exact = switch (increment) {
        1, 5 => true,
        else => false,
    };
    const made = if (exact) decimal.from_number(arena, number) else decimal.from_number_approximate(arena, number);
    return made catch out_of_memory(rt);
}

fn string_of_parts(rt: *Runtime, arena: Allocator, parts: []const pattern.Part) Value {
    const text = pattern.text_of(arena, parts) catch out_of_memory(rt);
    return string.string_from_wtf8(rt, text);
}

//
// FormatNumeric(numberFormat, x): the formatted string.
//
pub fn format_value(rt: *Runtime, number_format_object: Value, value: Value) Thrown!Value {
    var arena_state = std.heap.ArenaAllocator.init(runtime_state.system_allocator(rt));
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const settings = settings_of(rt, number_format_object);
    const number = try to_intl_value(rt, arena, value, settings.digits.increment);
    const formatted = pattern.format(arena, &settings, &number) catch out_of_memory(rt);
    const parts = pattern.parts_of(arena, &formatted) catch out_of_memory(rt);
    return string_of_parts(rt, arena, parts.items);
}

pub fn make_part(rt: *Runtime, part: pattern.Part, with_source: bool) Thrown!Value {
    const made = object.create_plain_object(rt);
    try put(rt, made, "type", string.string_from_latin1(rt, part.kind.name()));
    try put(rt, made, "value", string.string_from_wtf8(rt, part.text));
    if (with_source) try put(rt, made, "source", string.string_from_latin1(rt, part.source.name()));
    return made;
}

fn array_of_parts(rt: *Runtime, parts: []const pattern.Part, with_source: bool) Thrown!Value {
    const result = array.create_array(rt, parts.len);
    for (parts) |part| array.append(rt, result, try make_part(rt, part, with_source));
    return result;
}

//
// Intl.NumberFormat.prototype.formatToParts(value).
//
pub fn format_to_parts(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const number_format_object = try intl.require_service(rt, call.this, .intl_number_format, "Intl.NumberFormat.prototype.formatToParts");
    var arena_state = std.heap.ArenaAllocator.init(runtime_state.system_allocator(rt));
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const settings = settings_of(rt, number_format_object);
    const number = try to_intl_value(rt, arena, argument(call, 0), settings.digits.increment);
    const formatted = pattern.format(arena, &settings, &number) catch out_of_memory(rt);
    const parts = pattern.parts_of(arena, &formatted) catch out_of_memory(rt);
    return array_of_parts(rt, parts.items, false);
}

fn throw_invalid_bound(rt: *Runtime, kind: errors.ErrorKind, comptime which: []const u8, value: Value) Thrown {
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, "Invalid " ++ which ++ " : ");
    errors.append_plain_value(rt, &message, value);
    return errors.throw_built(rt, kind, &message);
}

//
// The parts of PartitionNumberRangePattern(numberFormat, start, end), after its checks: neither
// may be undefined (a TypeError) or NaN (a RangeError).
//
fn range_parts_of(rt: *Runtime, arena: Allocator, number_format_object: Value, call: *const NativeCall) Thrown!pattern.Parts {
    const start = argument(call, 0);
    const end = argument(call, 1);
    if (start == undefined_value) return throw_invalid_bound(rt, .type_error, "start", start);
    if (end == undefined_value) return throw_invalid_bound(rt, .type_error, "end", end);
    const settings = settings_of(rt, number_format_object);
    // ICU takes a range's Numbers exactly, so the fast digits of a single format do not apply.
    const start_primitive = try conversions.to_primitive(rt, start, .number);
    const first = try to_intl_value(rt, arena, start_primitive, 1);
    const end_primitive = try conversions.to_primitive(rt, end, .number);
    const second = try to_intl_value(rt, arena, end_primitive, 1);
    if (first.kind == .nan) return throw_invalid_bound(rt, .range_error, "start", start);
    if (second.kind == .nan) return throw_invalid_bound(rt, .range_error, "end", end);
    const left = pattern.format(arena, &settings, &first) catch out_of_memory(rt);
    const right = pattern.format(arena, &settings, &second) catch out_of_memory(rt);
    const equal = before_rounding(rt, start_primitive, &first).equals(before_rounding(rt, end_primitive, &second));
    return pattern.range_parts(arena, &left, &right, equal) catch out_of_memory(rt);
}

//
// A range bound as V8 hands it to ICU, an icu::Formattable: a Number as a double; a string or
// BigInt as a decimal, which ICU holds as an integer when it fits 64 bits and as the nearest
// double otherwise. ICU calls the bounds equal before rounding when these compare equal, so 0 and
// -0, or "1e-400" and "2e-400", format as one approximate value.
//
const BeforeRounding = union(enum) {
    double: f64,
    integer: i128,

    fn equals(left: BeforeRounding, right: BeforeRounding) bool {
        return switch (left) {
            .double => |a| switch (right) {
                .double => |b| a == b,
                .integer => false,
            },
            .integer => |a| switch (right) {
                .integer => |b| a == b,
                .double => false,
            },
        };
    }
};

fn is_decimal_literal(rt: *Runtime, text: Value) bool {
    const units = string.units_of(rt, text);
    const length = string.units_length(units);
    var start: usize = 0;
    while (start < length and number_format.is_white_space(string.unit_at(units, start))) start += 1;
    if (start == length) return false;
    if (start + 1 < length and string.unit_at(units, start) == '0') {
        switch (string.unit_at(units, start + 1)) {
            'x', 'X', 'o', 'O', 'b', 'B' => return false,
            else => {},
        }
    }
    return true;
}

fn before_rounding(rt: *Runtime, primitive: Value, value: *const Decimal) BeforeRounding {
    if (value_module.is_number(primitive)) return .{ .double = value_module.to_number_unchecked(primitive) };
    // V8 hands an empty string and a hex, octal or binary literal to ICU as their Number.
    if (value_module.is_string(primitive) and !is_decimal_literal(rt, primitive)) {
        return .{ .double = number_format.string_to_number(rt, primitive) };
    }
    if (value.kind == .infinity) return .{ .double = if (value.negative) -std.math.inf(f64) else std.math.inf(f64) };
    if (value.is_integer() and value.exponent <= 18) {
        var integer: i128 = 0;
        var power: i64 = value.exponent - 1;
        while (power >= 0) : (power -= 1) integer = integer * 10 + value.digit_at(power);
        return .{ .integer = if (value.negative) -integer else integer };
    }
    if (value_module.is_string(primitive)) return .{ .double = number_format.string_to_number(rt, primitive) };
    // A BigInt too large for 64 bits.
    var buffer: [64]u8 = undefined;
    const digits = value.digits[0..@min(value.digits.len, 40)];
    const text = std.fmt.bufPrint(&buffer, "{s}0.{s}e{d}", .{ if (value.negative) "-" else "", digits, value.exponent }) catch unreachable;
    return .{ .double = std.fmt.parseFloat(f64, text) catch unreachable };
}

//
// Intl.NumberFormat.prototype.formatRange(start, end).
//
pub fn format_range(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const number_format_object = try intl.require_service(rt, call.this, .intl_number_format, "Intl.NumberFormat.prototype.formatRange");
    var arena_state = std.heap.ArenaAllocator.init(runtime_state.system_allocator(rt));
    defer arena_state.deinit();
    const parts = try range_parts_of(rt, arena_state.allocator(), number_format_object, call);
    return string_of_parts(rt, arena_state.allocator(), parts.items);
}

//
// Intl.NumberFormat.prototype.formatRangeToParts(start, end).
//
pub fn format_range_to_parts(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const number_format_object = try intl.require_service(rt, call.this, .intl_number_format, "Intl.NumberFormat.prototype.formatRangeToParts");
    var arena_state = std.heap.ArenaAllocator.init(runtime_state.system_allocator(rt));
    defer arena_state.deinit();
    const parts = try range_parts_of(rt, arena_state.allocator(), number_format_object, call);
    return array_of_parts(rt, parts.items, true);
}

//
// get Intl.NumberFormat.prototype.format: a function bound to the NumberFormat, made once.
//
pub fn format_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const number_format_object = try unwrap(rt, call.this, "get Intl.NumberFormat.prototype.format");
    const fields = intl.fields_of(number_format_object);
    if (fields[field.bound_format] == undefined_value) {
        const bound = define.create_function(rt, bound_format, string.string_from_latin1(rt, ""), 1);
        define.slots_of(bound)[0] = number_format_object;
        intl.fields_of(number_format_object)[field.bound_format] = bound;
    }
    return intl.fields_of(number_format_object)[field.bound_format];
}

fn bound_format(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return format_value(rt, define.slots_of(call.callee)[0], argument(call, 0));
}

//
// Intl.NumberFormat.supportedLocalesOf(locales, options).
//
pub fn supported_locales_of(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return intl.supported_locales_of(rt, call, "Intl.NumberFormat.supportedLocalesOf");
}

fn put(rt: *Runtime, target: Value, name: []const u8, value: Value) Thrown!void {
    try object.create_data_property_or_throw(rt, target, define.key_of(rt, name), value);
}

fn put_text(rt: *Runtime, target: Value, name: []const u8, text: []const u8) Thrown!void {
    try put(rt, target, name, string.string_from_latin1(rt, text));
}

fn put_number(rt: *Runtime, target: Value, name: []const u8, number: u32) Thrown!void {
    try put(rt, target, name, value_module.from_number(@floatFromInt(number)));
}

//
// The rounding options resolvedOptions reports at its end, which Intl.PluralRules shares.
//
pub fn put_rounding_options(rt: *Runtime, target: Value, digits: pattern.Digits) Thrown!void {
    try put_number(rt, target, "roundingIncrement", digits.increment);
    try put_text(rt, target, "roundingMode", decimal.rounding_mode_names[@intFromEnum(digits.mode)]);
    // V8 reads the priority back from ICU, which loses it when trailing zeros are stripped.
    const priority = if (digits.trailing_zero == .strip_if_integer) pattern.RoundingPriority.auto else digits.priority;
    try put_text(rt, target, "roundingPriority", pattern.rounding_priority_names[@intFromEnum(priority)]);
    try put_text(rt, target, "trailingZeroDisplay", pattern.trailing_zero_display_names[@intFromEnum(digits.trailing_zero)]);
}

pub fn put_fraction_digits(rt: *Runtime, target: Value, digits: pattern.Digits) Thrown!void {
    try put_number(rt, target, "minimumFractionDigits", digits.minimum_fraction);
    try put_number(rt, target, "maximumFractionDigits", digits.maximum_fraction);
}

pub fn put_significant_digits(rt: *Runtime, target: Value, digits: pattern.Digits) Thrown!void {
    try put_number(rt, target, "minimumSignificantDigits", digits.minimum_significant);
    try put_number(rt, target, "maximumSignificantDigits", digits.maximum_significant);
}

//
// Intl.NumberFormat.prototype.resolvedOptions().
//
pub fn resolved_options(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const number_format_object = try unwrap(rt, call.this, "Intl.NumberFormat.prototype.resolvedOptions");
    const fields = intl.fields_of(number_format_object);
    const settings = settings_of(rt, number_format_object);
    const digits = settings.digits;
    const result = object.create_plain_object(rt);
    try put(rt, result, "locale", fields[field.locale]);
    try put(rt, result, "numberingSystem", fields[field.numbering_system]);
    try put_text(rt, result, "style", pattern.style_names[@intFromEnum(settings.style)]);
    if (settings.style == .currency) {
        try put(rt, result, "currency", fields[field.currency]);
        try put_text(rt, result, "currencyDisplay", pattern.currency_display_names[@intFromEnum(settings.currency_display)]);
        // V8 reads the options back from ICU, which has no accounting form of signDisplay never.
        const sign = if (settings.sign_display == .never) pattern.CurrencySign.standard else settings.currency_sign;
        try put_text(rt, result, "currencySign", pattern.currency_sign_names[@intFromEnum(sign)]);
    }
    if (settings.style == .unit) {
        const unit_table = @import("intl-unit-table.zig");
        var name = unit_table.units[settings.unit];
        var buffer: [64]u8 = undefined;
        if (settings.per_unit != pattern.no_unit) {
            name = std.fmt.bufPrint(&buffer, "{s}-per-{s}", .{ name, unit_table.units[settings.per_unit] }) catch unreachable;
        }
        try put_text(rt, result, "unit", name);
        try put_text(rt, result, "unitDisplay", pattern.unit_display_names[@intFromEnum(settings.unit_display)]);
    }
    try put_number(rt, result, "minimumIntegerDigits", digits.minimum_integer);
    if (digits.rounding_type != .significant_digits) try put_fraction_digits(rt, result, digits);
    if (digits.rounding_type != .fraction_digits) try put_significant_digits(rt, result, digits);
    try put(rt, result, "useGrouping", if (settings.grouping == .off) value_module.false_value else string.string_from_latin1(rt, pattern.grouping_names[@intFromEnum(settings.grouping)]));
    try put_text(rt, result, "notation", pattern.notation_names[@intFromEnum(settings.notation)]);
    if (settings.notation == .compact) {
        try put_text(rt, result, "compactDisplay", pattern.compact_display_names[@intFromEnum(settings.compact_display)]);
    }
    try put_text(rt, result, "signDisplay", pattern.sign_display_names[@intFromEnum(settings.sign_display)]);
    try put_rounding_options(rt, result, digits);
    return result;
}

//
// Number.prototype.toLocaleString and BigInt.prototype.toLocaleString: a new NumberFormat's
// format.
//
pub fn to_locale_string(rt: *Runtime, value: Value, locales: Value, options: Value) Thrown!Value {
    const made = try create(rt, undefined_value, locales, options);
    return format_value(rt, made, value);
}

test {
    _ = @import("intl-number-format.test.zig");
}
