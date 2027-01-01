//
// Built-in area: regexp. RegExp.prototype's matching methods (ECMA-262 22.2.6): exec, test,
// [Symbol.match], [Symbol.search], [Symbol.replace], [Symbol.split] and [Symbol.matchAll] with
// %RegExpStringIteratorPrototype%, over the engine in
// regexp-engine.zig; the constructor, RegExp.escape, get [Symbol.species], the flag getters,
// source and toString. regexp-legacy.zig adds the legacy static accessors such as
// RegExp.lastMatch.
//

const std = @import("std");
const array = @import("../array.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const engine = @import("../regexp-engine.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const generator = @import("../generator.zig");
const intern = @import("../intern.zig");
const iterator_builtins = @import("iterator.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const promise_builtins = @import("promise.zig");
const regexp_legacy = @import("regexp-legacy.zig");
const property_table = @import("../property-table.zig");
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
const attribute = property_table.attribute;
const null_value = value_module.null_value;
const undefined_value = value_module.undefined_value;

//
// Installs this area's built-ins on the realm.
//
pub fn install(rt: *Runtime) void {
    const prototype = object.create_object(rt, runtime_state.intrinsic(rt, .object_prototype));
    define.set_intrinsic(rt, .regexp_prototype, prototype);
    const constructor = define.create_constructor(rt, regexp_constructor, "RegExp", 2, prototype, 0);
    define.set_intrinsic(rt, .regexp_constructor, constructor);
    define.define_getter(rt, constructor, runtime_state.well_known_symbol(rt, .species), species_getter, null);
    regexp_legacy.install(rt, constructor);
    define.method(rt, constructor, "escape", regexp_escape, 1, @src());
    define.accessor(rt, prototype, "flags", regexp_flags, null, @src());
    define.accessor(rt, prototype, "source", regexp_source, null, @src());
    inline for (flag_getters) |entry| {
        define.define_getter(rt, prototype, define.key_of(rt, entry.name), entry.body, null);
    }
    define.method(rt, prototype, "toString", regexp_to_string, 0, @src());
    const configurable_writable = attribute.writable | attribute.configurable;
    define.set_intrinsic(rt, .regexp_prototype_exec, define.define_method(rt, prototype, "exec", exec, 1));
    define.method(rt, prototype, "test", test_method, 1, @src());
    define.method(rt, prototype, "compile", regexp_compile, 2, @src());
    define.symbol_method(rt, prototype, .match, symbol_match, 1, configurable_writable, @src());
    define.symbol_method(rt, prototype, .search, symbol_search, 1, configurable_writable, @src());
    define.symbol_method(rt, prototype, .replace, symbol_replace, 2, configurable_writable, @src());
    define.symbol_method(rt, prototype, .split, symbol_split, 2, configurable_writable, @src());
    define.symbol_method(rt, prototype, .match_all, symbol_match_all, 1, configurable_writable, @src());
    const iterator_prototype = object.create_object(rt, runtime_state.intrinsic(rt, .iterator_prototype));
    define.set_intrinsic(rt, .regexp_string_iterator_prototype, iterator_prototype);
    define.method(rt, iterator_prototype, "next", regexp_string_iterator_next, 0, @src());
    define.define_string_tag(rt, iterator_prototype, "RegExp String Iterator");
}

//
// An object of %RegExpStringIteratorPrototype% (22.2.9): what [Symbol.matchAll] returns. It
// matches lazily, one match for each call of next.
//
pub const RegExpStringIteratorObject = extern struct {
    object: object_layout.Object,

    //
    // The RegExp that matches, a copy of the one [Symbol.matchAll] was called on.
    //
    matcher: Value,

    //
    // The string matched against.
    //
    input: Value,

    //
    // regexp_string_iterator_flag bits: global, unicode and done.
    //
    flags: u64,
};

//
// The bits of a RegExpStringIteratorObject's flags.
//
pub const regexp_string_iterator_flag = struct {
    pub const global: u64 = 1 << 0;
    pub const unicode: u64 = 1 << 1;
    pub const done: u64 = 1 << 2;
};

//
// One flag getter: its property name and flag letter, in the order get flags reads them.
//
pub const FlagGetter = struct {
    name: []const u8,
    letter: u8,
    body: define.NativeBody,
};

pub const flag_getters = [_]FlagGetter{
    .{ .name = "hasIndices", .letter = 'd', .body = regexp_flag_getter('d') },
    .{ .name = "global", .letter = 'g', .body = regexp_flag_getter('g') },
    .{ .name = "ignoreCase", .letter = 'i', .body = regexp_flag_getter('i') },
    .{ .name = "multiline", .letter = 'm', .body = regexp_flag_getter('m') },
    .{ .name = "dotAll", .letter = 's', .body = regexp_flag_getter('s') },
    .{ .name = "unicode", .letter = 'u', .body = regexp_flag_getter('u') },
    .{ .name = "unicodeSets", .letter = 'v', .body = regexp_flag_getter('v') },
    .{ .name = "sticky", .letter = 'y', .body = regexp_flag_getter('y') },
};

//
// Makes a RegExp object of a pattern and flags (both strings) with lastIndex 0, compiling the
// pattern so an invalid pattern or flags throw SyntaxError here.
//
pub fn create_regexp(rt: *Runtime, prototype: Value, source: Value, flags: Value) Thrown!Value {
    assert(value_module.is_string(source) and value_module.is_string(flags));
    var program = try compile_regexp(rt, source, flags);
    free_program(runtime_state.system_allocator(rt), &program);
    const made = object.allocate_object(rt, object_layout.RegExpObject, .regexp, prototype);
    made.source = source;
    made.flags = flags;
    const regexp = object_layout.value_of_object(&made.object);
    const last_index_key = define.key_of(rt, "lastIndex");
    object.define_property_with_attributes(rt, regexp, last_index_key, value_module.from_number(0), attribute.writable);
    return regexp;
}

//
// RegExp(pattern, flags) (22.2.4.1): a new RegExp of a pattern string or another RegExp's source.
//
pub fn regexp_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const pattern = argument(call, 0);
    const flags_argument = argument(call, 1);
    const pattern_is_regexp = try is_regexp(rt, pattern);
    var new_target = call.new_target;
    if (new_target == undefined_value) {
        new_target = call.callee;
        if (pattern_is_regexp and flags_argument == undefined_value) {
            const pattern_constructor = try object.get_property(rt, pattern, define.key_of(rt, "constructor"));
            if (pattern_constructor == new_target) {
                return pattern;
            }
        }
    }
    var source = undefined_value;
    var flags = flags_argument;
    if (value_module.is_object(pattern) and object_layout.class_of(pattern) == .regexp) {
        source = object_layout.layout_of(object_layout.RegExpObject, pattern).source;
        if (flags == undefined_value) {
            flags = object_layout.layout_of(object_layout.RegExpObject, pattern).flags;
        }
    } else if (pattern_is_regexp) {
        source = try object.get_property(rt, pattern, define.key_of(rt, "source"));
        if (flags == undefined_value) {
            flags = try object.get_property(rt, pattern, define.key_of(rt, "flags"));
        }
    } else {
        source = pattern;
    }
    const prototype = try function.prototype_from_constructor(rt, new_target, .regexp_prototype);
    var source_text = string.string_from_latin1(rt, "");
    if (source != undefined_value) {
        source_text = try conversions.to_string(rt, source);
    }
    var flags_text = runtime_state.name_value(rt, .empty);
    if (flags != undefined_value) {
        flags_text = try conversions.to_string(rt, flags);
    }
    return create_regexp(rt, prototype, source_text, flags_text);
}

//
// RegExp.prototype.compile(pattern, flags) (B.2.4.1): RegExpInitialize on `this` again, with
// another RegExp's source and flags or a pattern and flags; lastIndex becomes 0.
//
pub fn regexp_compile(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = try this_regexp(rt, call.this, "compile");
    var pattern = argument(call, 0);
    var flags = argument(call, 1);
    if (value_module.is_object(pattern) and object_layout.class_of(pattern) == .regexp) {
        if (flags != undefined_value) {
            return errors.throw_type_error(rt, "Cannot supply flags when constructing one RegExp from another");
        }
        const other = object_layout.layout_of(object_layout.RegExpObject, pattern);
        flags = other.flags;
        pattern = other.source;
    }
    var source_text = string.string_from_latin1(rt, "");
    if (pattern != undefined_value) {
        source_text = try conversions.to_string(rt, pattern);
    }
    var flags_text = runtime_state.name_value(rt, .empty);
    if (flags != undefined_value) {
        flags_text = try conversions.to_string(rt, flags);
    }
    var program = try compile_regexp(rt, source_text, flags_text);
    free_program(runtime_state.system_allocator(rt), &program);
    const layout = object_layout.layout_of(object_layout.RegExpObject, call.this);
    layout.source = source_text;
    layout.flags = flags_text;
    try object.set_property(rt, call.this, define.key_of(rt, "lastIndex"), value_module.from_number(0));
    return call.this;
}

//
// IsRegExp (7.2.8): an object whose [Symbol.match] is not undefined, or a RegExp object.
//
pub fn is_regexp(rt: *Runtime, candidate: Value) Thrown!bool {
    if (!value_module.is_object(candidate)) {
        return false;
    }
    const matcher = try object.get_property(rt, candidate, runtime_state.well_known_symbol(rt, .match));
    if (matcher != undefined_value) {
        return conversions.to_boolean(matcher);
    }
    return object_layout.class_of(candidate) == .regexp;
}

//
// get RegExp[Symbol.species]: `this`.
//
pub fn species_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    return call.this;
}

//
// Returns the RegExp object a getter's `this` is, or throws naming the accessor.
//
pub fn this_regexp_getter(rt: *Runtime, this: Value, name: []const u8) Thrown!*object_layout.RegExpObject {
    if (value_module.is_object(this) and object_layout.class_of(this) == .regexp) {
        return object_layout.layout_of(object_layout.RegExpObject, this);
    }
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, "RegExp.prototype.");
    errors.append_text(rt, &message, name);
    errors.append_text(rt, &message, " getter called on non-RegExp object");
    return errors.throw_built(rt, .type_error, &message);
}

//
// get RegExp.prototype.flags (22.2.6.4): reads each flag getter in "dgimsuvy" order.
//
pub fn regexp_flags(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (!value_module.is_object(call.this)) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, "RegExp.prototype.flags getter called on non-object ");
        errors.append_plain_value(rt, &message, call.this);
        return errors.throw_built(rt, .type_error, &message);
    }
    var letters: [flag_getters.len]u8 = undefined;
    var count: usize = 0;
    inline for (flag_getters) |entry| {
        const flag = try object.get_property(rt, call.this, define.key_of(rt, entry.name));
        if (conversions.to_boolean(flag)) {
            letters[count] = entry.letter;
            count += 1;
        }
    }
    return string.string_from_latin1(rt, letters[0..count]);
}

//
// get RegExp.prototype.source (22.2.6.13): the pattern as EscapeRegExpPattern writes it.
//
pub fn regexp_source(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (call.this == runtime_state.intrinsic(rt, .regexp_prototype)) {
        return string.string_from_latin1(rt, "(?:)");
    }
    const regexp = try this_regexp_getter(rt, call.this, "source");
    return escape_pattern(rt, regexp.source);
}

//
// EscapeRegExpPattern (22.2.6.13.1): "(?:)" for an empty pattern, "/" outside a class as "\/",
// line terminators as escapes.
//
pub fn escape_pattern(rt: *Runtime, source: Value) Value {
    const gpa = runtime_state.system_allocator(rt);
    const units = units_copy(rt, gpa, source);
    defer gpa.free(units);
    if (units.len == 0) {
        return string.string_from_latin1(rt, "(?:)");
    }
    var escaped: std.ArrayList(u16) = .empty;
    defer escaped.deinit(gpa);
    var in_class = false;
    var index: usize = 0;
    while (index < units.len) : (index += 1) {
        const unit = units[index];
        var replacement: ?[]const u8 = null;
        if (unit == '\\' and index + 1 < units.len) {
            append_units(rt, gpa, &escaped, &.{ unit, units[index + 1] });
            index += 1;
            continue;
        }
        if (unit == '[') {
            in_class = true;
        } else if (unit == ']') {
            in_class = false;
        } else if (unit == '/' and !in_class) {
            replacement = "\\/";
        } else if (unit == '\n') {
            replacement = "\\n";
        } else if (unit == '\r') {
            replacement = "\\r";
        } else if (unit == 0x2028) {
            replacement = "\\u2028";
        } else if (unit == 0x2029) {
            replacement = "\\u2029";
        }
        if (replacement) |text| {
            for (text) |byte| {
                append_units(rt, gpa, &escaped, &.{byte});
            }
        } else {
            append_units(rt, gpa, &escaped, &.{unit});
        }
    }
    return string.string_from_utf16(rt, escaped.items);
}

//
// Appends code units to a growing buffer, failing fatally when memory runs out.
//
pub fn append_units(rt: *Runtime, gpa: Allocator, list: *std.ArrayList(u16), units: []const u16) void {
    list.appendSlice(gpa, units) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
}

//
// Returns the getter of one flag: whether the RegExp's flags hold its letter (undefined on
// RegExp.prototype itself).
//
//
// The property name of a flag's getter, as V8 names it in the getter's TypeError.
//
fn flag_property_name(comptime letter: u8) []const u8 {
    return switch (letter) {
        'd' => "hasIndices",
        'g' => "global",
        'i' => "ignoreCase",
        'm' => "multiline",
        's' => "dotAll",
        'u' => "unicode",
        'v' => "unicodeSets",
        'y' => "sticky",
        else => @compileError("unknown RegExp flag"),
    };
}

pub fn regexp_flag_getter(comptime letter: u8) define.NativeBody {
    const Getter = struct {
        //
        // Reads the flag.
        //
        pub fn body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
            if (call.this == runtime_state.intrinsic(rt, .regexp_prototype)) {
                return undefined_value;
            }
            const regexp = try this_regexp_getter(rt, call.this, comptime flag_property_name(letter));
            const units = string.units_of(rt, regexp.flags);
            for (0..string.units_length(units)) |position| {
                if (string.unit_at(units, position) == letter) {
                    return value_module.true_value;
                }
            }
            return value_module.false_value;
        }
    };
    return Getter.body;
}

//
// RegExp.prototype.toString(): "/source/flags".
//
pub fn regexp_to_string(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (!value_module.is_object(call.this)) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, "Method RegExp.prototype.toString called on incompatible receiver ");
        errors.append_plain_value(rt, &message, call.this);
        return errors.throw_built(rt, .type_error, &message);
    }
    const source = try conversions.to_string(rt, try object.get_property(rt, call.this, define.key_of(rt, "source")));
    const flags = try conversions.to_string(rt, try object.get_property(rt, call.this, define.key_of(rt, "flags")));
    const slash = string.string_from_latin1(rt, "/");
    const opened = try string.concat(rt, slash, source);
    const closed = try string.concat(rt, opened, slash);
    return string.concat(rt, closed, flags);
}

//
// RegExp.prototype[Symbol.matchAll](string) (22.2.6.9): makes a copy of the RegExp (its source,
// flags and lastIndex) and returns a %RegExpStringIteratorPrototype% object that matches the copy
// against the string, one match for each call of next.
//
pub fn symbol_match_all(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try require_object(rt, call.this, "@@matchAll");
    const input = try conversions.to_string(rt, argument(call, 0));
    const constructor = try promise_builtins.species_constructor(rt, call.this, .regexp_constructor);
    const flags = try conversions.to_string(rt, try object.get_property(rt, call.this, define.key_of(rt, "flags")));
    const plain = constructor == runtime_state.intrinsic(rt, .regexp_constructor) and object_layout.class_of(call.this) == .regexp;
    const matcher = if (plain) fast: {
        const source = object_layout.layout_of(object_layout.RegExpObject, call.this).source;
        break :fast try create_regexp(rt, runtime_state.intrinsic(rt, .regexp_prototype), source, flags);
    } else try function.construct(rt, constructor, &.{ call.this, flags }, constructor);
    const last_index_key = define.key_of(rt, "lastIndex");
    const last_index = try conversions.to_length(rt, try object.get_property(rt, call.this, last_index_key));
    try object.set_property(rt, matcher, last_index_key, value_module.from_number(last_index));
    var iterator_flags: u64 = 0;
    if (text_has(rt, flags, 'g')) {
        iterator_flags |= regexp_string_iterator_flag.global;
    }
    if (text_has(rt, flags, 'u') or text_has(rt, flags, 'v')) {
        iterator_flags |= regexp_string_iterator_flag.unicode;
    }
    const prototype = runtime_state.intrinsic(rt, .regexp_string_iterator_prototype);
    const made = object.allocate_object(rt, RegExpStringIteratorObject, .regexp_string_iterator, prototype);
    made.matcher = matcher;
    made.input = input;
    made.flags = iterator_flags;
    return object_layout.value_of_object(&made.object);
}

//
// %RegExpStringIteratorPrototype%.next() (22.2.9.2.1): the next match, or done once there is
// none. Without the g flag it yields the first match alone; with it, an empty match moves
// lastIndex on so the next match starts past it.
//
pub fn regexp_string_iterator_next(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const this = call.this;
    if (!value_module.is_object(this) or object_layout.class_of(this) != .regexp_string_iterator) {
        return iterator_builtins.incompatible_receiver(rt, "%RegExpStringIterator%.prototype.next", this);
    }
    const layout = object_layout.layout_of(RegExpStringIteratorObject, this);
    if (layout.flags & regexp_string_iterator_flag.done != 0) {
        return generator.create_iter_result(rt, undefined_value, true);
    }
    const match = try regexp_exec(rt, layout.matcher, layout.input);
    if (match == null_value) {
        layout.flags |= regexp_string_iterator_flag.done;
        return generator.create_iter_result(rt, undefined_value, true);
    }
    if (layout.flags & regexp_string_iterator_flag.global == 0) {
        layout.flags |= regexp_string_iterator_flag.done;
        return generator.create_iter_result(rt, match, false);
    }
    const matched = try conversions.to_string(rt, try object.get_property(rt, match, define.key_of(rt, "0")));
    if (string.length_of(matched) == 0) {
        const unicode = layout.flags & regexp_string_iterator_flag.unicode != 0;
        try bump_last_index(rt, layout.matcher, layout.input, unicode);
    }
    return generator.create_iter_result(rt, match, false);
}

//
// RegExp.escape(S): S with every character that could change a pattern's meaning escaped.
//
pub fn regexp_escape(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const text = argument(call, 0);
    if (!value_module.is_string(text)) {
        return errors.throw_type_error(rt, "RegExp.escape requires a string argument");
    }
    const gpa = runtime_state.system_allocator(rt);
    const units = units_copy(rt, gpa, text);
    defer gpa.free(units);
    var escaped: std.ArrayList(u16) = .empty;
    defer escaped.deinit(gpa);
    var index: usize = 0;
    while (index < units.len) {
        var width: usize = 1;
        var code_point: u21 = units[index];
        const high = units[index] >= 0xD800 and units[index] <= 0xDBFF;
        if (high and index + 1 < units.len and units[index + 1] >= 0xDC00 and units[index + 1] <= 0xDFFF) {
            code_point = 0x10000 + ((@as(u21, units[index]) - 0xD800) << 10) + (units[index + 1] - 0xDC00);
            width = 2;
        }
        const leading_alphanumeric = index == 0 and code_point < 0x80 and std.ascii.isAlphanumeric(@intCast(code_point));
        if (leading_alphanumeric) {
            append_hex(rt, gpa, &escaped, "\\x", code_point, 2);
        } else {
            encode_for_escape(rt, gpa, &escaped, code_point, units[index .. index + width]);
        }
        index += width;
    }
    return string.string_from_utf16(rt, escaped.items);
}

//
// EncodeForRegExpEscape: one code point of RegExp.escape's output.
//
pub fn encode_for_escape(rt: *Runtime, gpa: Allocator, list: *std.ArrayList(u16), code_point: u21, units: []const u16) void {
    if (code_point < 0x80 and std.mem.indexOfScalar(u8, "^$\\.*+?()[]{}|/", @intCast(code_point)) != null) {
        append_units(rt, gpa, list, &.{ '\\', @intCast(code_point) });
        return;
    }
    const control: u16 = switch (code_point) {
        '\t' => 't',
        '\n' => 'n',
        0x0B => 'v',
        0x0C => 'f',
        '\r' => 'r',
        else => 0,
    };
    if (control != 0) {
        append_units(rt, gpa, list, &.{ '\\', control });
        return;
    }
    const punctuator = code_point < 0x80 and std.mem.indexOfScalar(u8, ",-=<>#&!%:;@~'`\"", @intCast(code_point)) != null;
    const surrogate = code_point >= 0xD800 and code_point <= 0xDFFF;
    if (punctuator or surrogate or is_white_space_or_line_terminator(code_point)) {
        if (code_point <= 0xFF) {
            append_hex(rt, gpa, list, "\\x", code_point, 2);
        } else {
            for (units) |unit| {
                append_hex(rt, gpa, list, "\\u", unit, 4);
            }
        }
        return;
    }
    append_units(rt, gpa, list, units);
}

//
// Whether a code point is WhiteSpace or LineTerminator (12.2, 12.3).
//
pub fn is_white_space_or_line_terminator(code_point: u21) bool {
    return switch (code_point) {
        0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x20, 0xA0, 0x1680, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF => true,
        0x2000...0x200A => true,
        else => false,
    };
}

//
// Appends a prefix and a value as `digits` lowercase hexadecimal digits.
//
pub fn append_hex(rt: *Runtime, gpa: Allocator, list: *std.ArrayList(u16), prefix: []const u8, value: u21, comptime digits: usize) void {
    for (prefix) |byte| {
        append_units(rt, gpa, list, &.{byte});
    }
    var position: usize = digits;
    while (position > 0) {
        position -= 1;
        const nibble: u8 = @intCast((value >> @intCast(position * 4)) & 0xF);
        append_units(rt, gpa, list, &.{"0123456789abcdef"[nibble]});
    }
}

//
// Copies a string's code units into a new UTF-16 buffer the caller frees.
//
pub fn units_copy(rt: *Runtime, gpa: Allocator, text: Value) []u16 {
    const units = string.units_of(rt, text);
    const length = string.units_length(units);
    const copy = gpa.alloc(u16, length) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    for (copy, 0..) |*unit, index| {
        unit.* = string.unit_at(units, index);
    }
    return copy;
}

//
// Compiles a RegExp object's pattern, throwing SyntaxError for an invalid one.
//
pub fn compile_regexp(rt: *Runtime, source: Value, flags: Value) Thrown!engine.Program {
    const gpa = runtime_state.system_allocator(rt);
    const pattern = units_copy(rt, gpa, source);
    defer gpa.free(pattern);
    const letters = units_copy(rt, gpa, flags);
    defer gpa.free(letters);
    var reason: []const u8 = "";
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    const parsed = engine.parse_flags(letters) orelse {
        errors.append_text(rt, &message, "Invalid flags supplied to RegExp constructor '");
        errors.append_string(rt, &message, flags);
        errors.append_text(rt, &message, "'");
        return errors.throw_built(rt, .syntax_error, &message);
    };
    const program = engine.compile(gpa, pattern, parsed, &reason) catch |failure| switch (failure) {
        error.OutOfMemory => runtime_state.fatal(rt, "Fatal: the runtime ran out of memory."),
        error.Syntax => {
            errors.append_text(rt, &message, "Invalid regular expression: /");
            errors.append_string(rt, &message, source);
            errors.append_text(rt, &message, "/");
            errors.append_string(rt, &message, flags);
            errors.append_text(rt, &message, ": ");
            errors.append_text(rt, &message, reason);
            return errors.throw_built(rt, .syntax_error, &message);
        },
    };
    // The names point into the pattern copy, freed on return: copy them out.
    for (program.names.items) |*entry| {
        entry.name = gpa.dupe(u16, entry.name) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    }
    return program;
}

pub fn free_program(gpa: Allocator, program: *engine.Program) void {
    for (program.names.items) |entry| {
        gpa.free(entry.name);
    }
    program.deinit(gpa);
}

//
// The engine's match_at, whose StackOverflow is the RangeError V8 throws for it.
//
fn match_at(rt: *Runtime, program: *engine.Program, units: []const u16, position: usize, captures: []i64) Thrown!bool {
    return engine.match_at(program, units, position, captures) catch {
        return errors.throw_range_error(rt, "Maximum call stack size exceeded");
    };
}

//
// Returns the RegExp object `this` is, or throws TypeError naming the method.
//
pub fn this_regexp(rt: *Runtime, this: Value, name: []const u8) Thrown!*object_layout.RegExpObject {
    if (value_module.is_object(this) and object_layout.class_of(this) == .regexp) {
        return object_layout.layout_of(object_layout.RegExpObject, this);
    }
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, "Method RegExp.prototype.");
    errors.append_text(rt, &message, name);
    errors.append_text(rt, &message, " called on incompatible receiver ");
    errors.append_plain_value(rt, &message, this);
    return errors.throw_built(rt, .type_error, &message);
}

//
// AdvanceStringIndex (22.2.7.3).
//
pub fn advance_string_index(input: []const u16, index: usize, unicode: bool) usize {
    if (!unicode or index + 1 >= input.len) {
        return index + 1;
    }
    if (input[index] >= 0xD800 and input[index] <= 0xDBFF and input[index + 1] >= 0xDC00 and input[index + 1] <= 0xDFFF) {
        return index + 2;
    }
    return index + 1;
}

//
// In the u and v modes a lastIndex between the two halves of a surrogate pair reads the pair as
// one character, so matching starts at the pair's high surrogate.
//
pub fn pair_start(units: []const u16, index: usize) usize {
    if (index == 0 or index >= units.len) {
        return index;
    }
    const low = units[index] >= 0xDC00 and units[index] <= 0xDFFF;
    const high = units[index - 1] >= 0xD800 and units[index - 1] <= 0xDBFF;
    if (low and high) {
        return index - 1;
    }
    return index;
}

//
// RegExpBuiltinExec (22.2.7.2): the match array, or null.
//
pub fn builtin_exec(rt: *Runtime, regexp: Value, input: Value) Thrown!Value {
    const layout = object_layout.layout_of(object_layout.RegExpObject, regexp);
    const gpa = runtime_state.system_allocator(rt);
    const last_index_key = define.key_of(rt, "lastIndex");
    const length_value = try conversions.to_length(rt, try object.get_property(rt, regexp, last_index_key));
    var program = try compile_regexp(rt, layout.source, layout.flags);
    defer free_program(gpa, &program);
    const flags = program.flags;
    const units = units_copy(rt, gpa, input);
    defer gpa.free(units);
    const captures = gpa.alloc(i64, program.capture_count * 2) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    defer gpa.free(captures);
    const global_or_sticky = flags.global or flags.sticky;
    var last_index: usize = 0;
    if (global_or_sticky) {
        last_index = @intFromFloat(@min(length_value, @as(f64, @floatFromInt(units.len + 1))));
    }
    const unicode = flags.unicode or flags.unicode_sets;
    if (unicode) {
        last_index = pair_start(units, last_index);
    }
    const first = engine.first_position(&program, units, last_index);
    last_index = if (unicode) pair_start(units, first) else first;
    while (true) {
        if (last_index > units.len) {
            if (global_or_sticky) {
                try object.set_property(rt, regexp, last_index_key, value_module.from_number(0));
            }
            return null_value;
        }
        if (try match_at(rt, &program, units, last_index, captures)) {
            break;
        }
        if (flags.sticky) {
            try object.set_property(rt, regexp, last_index_key, value_module.from_number(0));
            return null_value;
        }
        last_index = advance_string_index(units, last_index, unicode);
    }
    if (global_or_sticky) {
        try object.set_property(rt, regexp, last_index_key, value_module.from_number(@floatFromInt(captures[1])));
    }
    regexp_legacy.record_match(rt, input, captures, program.capture_count);
    return build_match(rt, &program, input, captures);
}

//
// Makes the match array of a successful match: the captures, index, input, groups and, with
// the d flag, indices.
//
pub fn build_match(rt: *Runtime, program: *const engine.Program, input: Value, captures: []const i64) Thrown!Value {
    const result = array.create_array(rt, program.capture_count);
    for (0..program.capture_count) |index| {
        array.append(rt, result, capture_value(rt, input, captures, index));
    }
    try object.create_data_property_or_throw(rt, result, define.key_of(rt, "index"), value_module.from_number(@floatFromInt(captures[0])));
    try object.create_data_property_or_throw(rt, result, define.key_of(rt, "input"), input);
    var groups = undefined_value;
    if (program.names.items.len != 0) {
        groups = object.create_object(rt, null_value);
        for (program.names.items, 0..) |entry, position| {
            // Duplicate names (in different alternatives) give one property: the group that took
            // part.
            if (!engine.is_first_name(program, position)) {
                continue;
            }
            const key = name_key(rt, entry.name);
            const index = engine.matched_group_index(program, entry.name, captures);
            try object.create_data_property_or_throw(rt, groups, key, capture_value(rt, input, captures, index));
        }
    }
    try object.create_data_property_or_throw(rt, result, define.key_of(rt, "groups"), groups);
    if (program.flags.has_indices) {
        const indices = array.create_array(rt, program.capture_count);
        var index_groups = undefined_value;
        if (program.names.items.len != 0) {
            index_groups = object.create_object(rt, null_value);
        }
        for (0..program.capture_count) |index| {
            array.append(rt, indices, index_pair(rt, captures, index));
        }
        // The groups of indices follow source order, one property for a duplicate name, as the
        // groups of the match do.
        for (program.names.items, 0..) |entry, position| {
            if (!engine.is_first_name(program, position)) {
                continue;
            }
            const index = engine.matched_group_index(program, entry.name, captures);
            try object.create_data_property_or_throw(rt, index_groups, name_key(rt, entry.name), index_pair(rt, captures, index));
        }
        try object.create_data_property_or_throw(rt, indices, define.key_of(rt, "groups"), index_groups);
        try object.create_data_property_or_throw(rt, result, define.key_of(rt, "indices"), indices);
    }
    return result;
}

//
// Returns the [start, end] array of capture `index` for the d flag's indices, or undefined
// when the capture took no part in the match.
//
pub fn index_pair(rt: *Runtime, captures: []const i64, index: usize) Value {
    assert(index * 2 + 1 < captures.len);
    if (captures[index * 2] < 0) {
        return undefined_value;
    }
    const bounds = [_]Value{
        value_module.from_number(@floatFromInt(captures[index * 2])),
        value_module.from_number(@floatFromInt(captures[index * 2 + 1])),
    };
    const pair = array.create_array_from(rt, &bounds);
    assert(value_module.is_object(pair));
    return pair;
}

pub fn capture_value(rt: *Runtime, input: Value, captures: []const i64, index: usize) Value {
    const start = captures[index * 2];
    const end = captures[index * 2 + 1];
    if (start < 0 or end < 0) {
        return undefined_value;
    }
    return string.substring(rt, input, @intCast(start), @intCast(end));
}

//
// RegExpExec (22.2.7.1): calls a user `exec` when there is one, else the built-in.
//
pub fn regexp_exec(rt: *Runtime, regexp: Value, input: Value) Thrown!Value {
    const exec_function = try object.get_property(rt, regexp, define.key_of(rt, "exec"));
    if (object.is_callable(exec_function)) {
        const arguments = [_]Value{input};
        const result = try function.call(rt, exec_function, regexp, &arguments);
        if (!value_module.is_object(result) and result != null_value) {
            return errors.throw_type_error(rt, "exec result must be an object or null");
        }
        return result;
    }
    _ = try this_regexp(rt, regexp, "exec");
    return builtin_exec(rt, regexp, input);
}

//
// RegExp.prototype.exec(string).
//
pub fn exec(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = try this_regexp(rt, call.this, "exec");
    const input = try conversions.to_string(rt, argument(call, 0));
    return builtin_exec(rt, call.this, input);
}

//
// RegExp.prototype.test(string).
//
pub fn test_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try require_object(rt, call.this, "test");
    const input = try conversions.to_string(rt, argument(call, 0));
    const result = try regexp_exec(rt, call.this, input);
    return value_module.from_boolean(result != null_value);
}

pub fn require_object(rt: *Runtime, this: Value, name: []const u8) Thrown!void {
    if (value_module.is_object(this)) {
        return;
    }
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, "Method RegExp.prototype.");
    errors.append_text(rt, &message, name);
    errors.append_text(rt, &message, " called on incompatible receiver ");
    errors.append_plain_value(rt, &message, this);
    return errors.throw_built(rt, .type_error, &message);
}

//
// ToString(Get(regexp, "flags")), which the Symbol methods read once and test for each flag.
//
pub fn flags_of(rt: *Runtime, regexp: Value) Thrown!Value {
    return conversions.to_string(rt, try object.get_property(rt, regexp, define.key_of(rt, "flags")));
}

//
// Whether the string `text` holds the code unit `letter`.
//
pub fn text_has(rt: *Runtime, text: Value, letter: u8) bool {
    const units = string.units_of(rt, text);
    for (0..string.units_length(units)) |index| {
        if (string.unit_at(units, index) == letter) {
            return true;
        }
    }
    return false;
}

//
// RegExp.prototype[Symbol.match](string).
//
pub fn symbol_match(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try require_object(rt, call.this, "@@match");
    const input = try conversions.to_string(rt, argument(call, 0));
    const flags = try flags_of(rt, call.this);
    if (!text_has(rt, flags, 'g')) {
        return regexp_exec(rt, call.this, input);
    }
    const unicode = text_has(rt, flags, 'u') or text_has(rt, flags, 'v');
    const last_index_key = define.key_of(rt, "lastIndex");
    try object.set_property(rt, call.this, last_index_key, value_module.from_number(0));
    const result = array.create_array(rt, 0);
    var found: usize = 0;
    while (true) {
        const match = try regexp_exec(rt, call.this, input);
        if (match == null_value) {
            break;
        }
        const matched = try conversions.to_string(rt, try object.get_property(rt, match, define.key_of(rt, "0")));
        array.append(rt, result, matched);
        found += 1;
        if (string.length_of(matched) == 0) {
            try bump_last_index(rt, call.this, input, unicode);
        }
    }
    if (found == 0) {
        return null_value;
    }
    return result;
}

pub fn bump_last_index(rt: *Runtime, regexp: Value, input: Value, unicode: bool) Thrown!void {
    const last_index_key = define.key_of(rt, "lastIndex");
    const current = try conversions.to_length(rt, try object.get_property(rt, regexp, last_index_key));
    const gpa = runtime_state.system_allocator(rt);
    const units = units_copy(rt, gpa, input);
    defer gpa.free(units);
    const next = advance_string_index(units, @intFromFloat(current), unicode);
    try object.set_property(rt, regexp, last_index_key, value_module.from_number(@floatFromInt(next)));
}

//
// RegExp.prototype[Symbol.search](string).
//
pub fn symbol_search(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try require_object(rt, call.this, "@@search");
    const input = try conversions.to_string(rt, argument(call, 0));
    const last_index_key = define.key_of(rt, "lastIndex");
    const previous = try object.get_property(rt, call.this, last_index_key);
    const zero = value_module.from_number(0);
    if (!conversions.same_value(rt, previous, zero)) {
        try object.set_property(rt, call.this, last_index_key, zero);
    }
    const result = try regexp_exec(rt, call.this, input);
    const current = try object.get_property(rt, call.this, last_index_key);
    if (!conversions.same_value(rt, current, previous)) {
        try object.set_property(rt, call.this, last_index_key, previous);
    }
    if (result == null_value) {
        return value_module.from_number(-1);
    }
    return object.get_property(rt, result, define.key_of(rt, "index"));
}

//
// RegExp.prototype[Symbol.replace](string, replaceValue).
//
pub fn symbol_replace(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try require_object(rt, call.this, "@@replace");
    const input = try conversions.to_string(rt, argument(call, 0));
    var replace_value = argument(call, 1);
    const functional = object.is_callable(replace_value);
    if (!functional) {
        replace_value = try conversions.to_string(rt, replace_value);
    }
    const flags = try flags_of(rt, call.this);
    const global = text_has(rt, flags, 'g');
    const unicode = text_has(rt, flags, 'u') or text_has(rt, flags, 'v');
    if (global) {
        try object.set_property(rt, call.this, define.key_of(rt, "lastIndex"), value_module.from_number(0));
    }
    var results: std.ArrayList(Value) = .empty;
    const gpa = runtime_state.system_allocator(rt);
    defer results.deinit(gpa);
    // The matches are kept only in this list until they are replaced, so the list is a root.
    runtime_state.root_values(rt, &results.items);
    defer runtime_state.unroot_values(rt, &results.items);
    while (true) {
        const match = try regexp_exec(rt, call.this, input);
        if (match == null_value) {
            break;
        }
        results.append(gpa, match) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
        if (!global) {
            break;
        }
        const matched = try conversions.to_string(rt, try object.get_property(rt, match, define.key_of(rt, "0")));
        if (string.length_of(matched) == 0) {
            try bump_last_index(rt, call.this, input, unicode);
        }
    }
    var output = string.string_from_latin1(rt, "");
    var next_source: u32 = 0;
    const input_length = string.length_of(input);
    for (results.items) |match| {
        const count_value = try conversions.to_length(rt, try object.get_property(rt, match, runtime_state.name_value(rt, .length)));
        const capture_count: usize = @intFromFloat(@max(count_value - 1, 0));
        const matched = try conversions.to_string(rt, try object.get_property(rt, match, define.key_of(rt, "0")));
        const position_number = try conversions.to_integer_or_infinity(rt, try object.get_property(rt, match, define.key_of(rt, "index")));
        const position: u32 = @intFromFloat(@max(@min(position_number, @as(f64, @floatFromInt(input_length))), 0));
        var captures: std.ArrayList(Value) = .empty;
        defer captures.deinit(gpa);
        runtime_state.root_values(rt, &captures.items);
        defer runtime_state.unroot_values(rt, &captures.items);
        for (1..capture_count + 1) |index| {
            var capture = try object.get_property(rt, match, index_key(rt, index));
            if (capture != undefined_value) {
                capture = try conversions.to_string(rt, capture);
            }
            captures.append(gpa, capture) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
        }
        var named = try object.get_property(rt, match, define.key_of(rt, "groups"));
        var replacement: Value = undefined;
        if (functional) {
            var arguments: std.ArrayList(Value) = .empty;
            defer arguments.deinit(gpa);
            runtime_state.root_values(rt, &arguments.items);
            defer runtime_state.unroot_values(rt, &arguments.items);
            arguments.append(gpa, matched) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
            arguments.appendSlice(gpa, captures.items) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
            arguments.append(gpa, value_module.from_number(@floatFromInt(position))) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
            arguments.append(gpa, input) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
            if (named != undefined_value) {
                arguments.append(gpa, named) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
            }
            replacement = try conversions.to_string(rt, try function.call(rt, replace_value, undefined_value, arguments.items));
        } else {
            if (named != undefined_value) {
                named = try conversions.to_object(rt, named);
            }
            replacement = try get_substitution(rt, matched, input, position, captures.items, named, replace_value);
        }
        if (position >= next_source) {
            output = try string.concat(rt, output, string.substring(rt, input, next_source, position));
            output = try string.concat(rt, output, replacement);
            next_source = position + string.length_of(matched);
        }
    }
    if (next_source >= input_length) {
        return output;
    }
    return string.concat(rt, output, string.substring(rt, input, next_source, input_length));
}

//
// Returns the property key of a group name (interned, as property lookups need).
//
pub fn name_key(rt: *Runtime, name: []const u16) Value {
    var buffer: [256]u8 = undefined;
    var length: usize = 0;
    var iterator = std.unicode.Utf16LeIterator.init(name);
    while (iterator.nextCodepoint() catch null) |code_point| {
        if (length + 4 > buffer.len) {
            break;
        }
        length += std.unicode.utf8Encode(code_point, buffer[length..]) catch 0;
    }
    return intern.intern_wtf8(rt, buffer[0..length]);
}

pub fn index_key(rt: *Runtime, index: usize) Value {
    var buffer: [24]u8 = undefined;
    const text = std.fmt.bufPrint(&buffer, "{d}", .{index}) catch unreachable;
    return define.key_of(rt, text);
}

//
// GetSubstitution (22.1.3.19.1): expands $$, $&, $`, $', $n, $nn and $<name>.
//
pub fn get_substitution(
    rt: *Runtime,
    matched: Value,
    input: Value,
    position: u32,
    captures: []const Value,
    named: Value,
    template: Value,
) Thrown!Value {
    const gpa = runtime_state.system_allocator(rt);
    const units = units_copy(rt, gpa, template);
    defer gpa.free(units);
    const input_length = string.length_of(input);
    const tail_start = @min(position + string.length_of(matched), input_length);
    var result = string.string_from_latin1(rt, "");
    var literal_start: usize = 0;
    var index: usize = 0;
    while (index < units.len) {
        if (units[index] != '$' or index + 1 >= units.len) {
            index += 1;
            continue;
        }
        const next = units[index + 1];
        var piece: ?Value = null;
        var consumed: usize = 2;
        switch (next) {
            '$' => piece = string.string_from_latin1(rt, "$"),
            '&' => piece = matched,
            '`' => piece = string.substring(rt, input, 0, position),
            '\'' => piece = string.substring(rt, input, tail_start, input_length),
            '0'...'9' => {
                var number: usize = next - '0';
                if (index + 2 < units.len and units[index + 2] >= '0' and units[index + 2] <= '9') {
                    const two = number * 10 + (units[index + 2] - '0');
                    if (two >= 1 and two <= captures.len) {
                        number = two;
                        consumed = 3;
                    }
                }
                if (number >= 1 and number <= captures.len) {
                    piece = captures[number - 1];
                    if (piece.? == undefined_value) {
                        piece = string.string_from_latin1(rt, "");
                    }
                }
            },
            '<' => {
                if (named != undefined_value) {
                    if (std.mem.indexOfScalarPos(u16, units, index + 2, '>')) |close| {
                        const name = name_key(rt, units[index + 2 .. close]);
                        const capture = try object.get_property(rt, named, name);
                        piece = string.string_from_latin1(rt, "");
                        if (capture != undefined_value) {
                            piece = try conversions.to_string(rt, capture);
                        }
                        consumed = close + 1 - index;
                    }
                }
            },
            else => {},
        }
        if (piece) |text| {
            result = try string.concat(rt, result, string.string_from_utf16(rt, units[literal_start..index]));
            result = try string.concat(rt, result, text);
            index += consumed;
            literal_start = index;
        } else {
            index += 1;
        }
    }
    return string.concat(rt, result, string.string_from_utf16(rt, units[literal_start..]));
}

//
// RegExp.prototype[Symbol.split](string, limit) (22.2.6.14): makes a sticky splitter with
// SpeciesConstructor(this, %RegExp%) and matches it at each position. When the splitter would be
// a plain RegExp running the built-in exec, it splits with the engine directly, which gives the
// same result without making the splitter.
//
pub fn symbol_split(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try require_object(rt, call.this, "@@split");
    const input = try conversions.to_string(rt, argument(call, 0));
    const constructor = try promise_builtins.species_constructor(rt, call.this, .regexp_constructor);
    const flags = try flags_of(rt, call.this);
    const unicode = text_has(rt, flags, 'u') or text_has(rt, flags, 'v');
    const plain = constructor == runtime_state.intrinsic(rt, .regexp_constructor) and
        object_layout.class_of(call.this) == .regexp and
        try object.get_property(rt, runtime_state.intrinsic(rt, .regexp_prototype), define.key_of(rt, "exec")) ==
            runtime_state.intrinsic(rt, .regexp_prototype_exec);
    if (plain) {
        const layout = object_layout.layout_of(object_layout.RegExpObject, call.this);
        var limit: u32 = std.math.maxInt(u32);
        if (argument(call, 1) != undefined_value) {
            limit = try conversions.to_uint32(rt, argument(call, 1));
        }
        return split_plain(rt, layout.source, flags, input, limit);
    }
    var new_flags = flags;
    if (!text_has(rt, flags, 'y')) {
        new_flags = try string.concat(rt, flags, string.string_from_latin1(rt, "y"));
    }
    const constructor_arguments = [_]Value{ call.this, new_flags };
    const splitter = try function.construct(rt, constructor, &constructor_arguments, constructor);
    const result = array.create_array(rt, 0);
    var limit: u32 = std.math.maxInt(u32);
    if (argument(call, 1) != undefined_value) {
        limit = try conversions.to_uint32(rt, argument(call, 1));
    }
    if (limit == 0) {
        return result;
    }
    const size = string.length_of(input);
    if (size == 0) {
        if (try regexp_exec(rt, splitter, input) == null_value) {
            array.append(rt, result, input);
        }
        return result;
    }
    const gpa = runtime_state.system_allocator(rt);
    const units = units_copy(rt, gpa, input);
    defer gpa.free(units);
    const last_index_key = define.key_of(rt, "lastIndex");
    var last: u32 = 0;
    var position: u32 = 0;
    var count: u32 = 0;
    while (position < size) {
        try object.set_property(rt, splitter, last_index_key, value_module.from_number(@floatFromInt(position)));
        const match = try regexp_exec(rt, splitter, input);
        if (match == null_value) {
            position = @intCast(advance_string_index(units, position, unicode));
            continue;
        }
        const end_number = try conversions.to_length(rt, try object.get_property(rt, splitter, last_index_key));
        const end: u32 = @intFromFloat(@min(end_number, @as(f64, @floatFromInt(size))));
        if (end == last) {
            position = @intCast(advance_string_index(units, position, unicode));
            continue;
        }
        array.append(rt, result, string.substring(rt, input, last, position));
        count += 1;
        if (count == limit) {
            return result;
        }
        last = end;
        const capture_total = try conversions.length_of_array_like(rt, match);
        var index: usize = 1;
        while (@as(f64, @floatFromInt(index)) < capture_total) : (index += 1) {
            array.append(rt, result, try object.get_property(rt, match, index_key(rt, index)));
            count += 1;
            if (count == limit) {
                return result;
            }
        }
        position = last;
    }
    array.append(rt, result, string.substring(rt, input, last, size));
    return result;
}

//
// The split of a plain RegExp, with the engine matching sticky at each position.
//
pub fn split_plain(rt: *Runtime, source: Value, flags: Value, input: Value, limit: u32) Thrown!Value {
    const result = array.create_array(rt, 0);
    if (limit == 0) {
        return result;
    }
    const gpa = runtime_state.system_allocator(rt);
    var program = try compile_regexp(rt, source, flags);
    defer free_program(gpa, &program);
    const units = units_copy(rt, gpa, input);
    defer gpa.free(units);
    const captures = gpa.alloc(i64, program.capture_count * 2) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    defer gpa.free(captures);
    const unicode = program.flags.unicode or program.flags.unicode_sets;
    if (units.len == 0) {
        if (!try match_at(rt, &program, units, 0, captures)) {
            array.append(rt, result, input);
        } else {
            regexp_legacy.record_match(rt, input, captures, program.capture_count);
        }
        return result;
    }
    var last: usize = 0;
    var position: usize = 0;
    var count: u32 = 0;
    while (position < units.len) {
        if (!try match_at(rt, &program, units, position, captures)) {
            position = advance_string_index(units, position, unicode);
            continue;
        }
        // Every successful match is the last match the legacy accessors read, also one split
        // skips because it ends where the last piece did.
        regexp_legacy.record_match(rt, input, captures, program.capture_count);
        if (captures[1] == last or @as(usize, @intCast(captures[1])) > units.len) {
            position = advance_string_index(units, position, unicode);
            continue;
        }
        const end: usize = @intCast(captures[1]);
        array.append(rt, result, string.substring(rt, input, @intCast(last), @intCast(position)));
        count += 1;
        if (count == limit) {
            return result;
        }
        last = end;
        for (1..program.capture_count) |index| {
            array.append(rt, result, capture_value(rt, input, captures, index));
            count += 1;
            if (count == limit) {
                return result;
            }
        }
        position = last;
    }
    array.append(rt, result, string.substring(rt, input, @intCast(last), @intCast(units.len)));
    return result;
}

test {
    _ = @import("regexp.test.zig");
}
