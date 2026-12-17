//
// Implements node:querystring in Zig: node's parser and writer of URL query strings,
// following lib/querystring.js and lib/internal/querystring.js from v26.15.0 as the
// JavaScript module in src/node/querystring.js wrote them, with node's primordials as
// ordinary reads: the QueryString object's escape, unescape and unescapeBuffer are read
// at call time where the JavaScript read them, and the globals String, URIError,
// decodeURIComponent, Object, Array, Number and Math are read at call time too, so a
// program that replaces one changes this module as it changed the JavaScript.
// node-modules.zig evaluates the module by calling evaluate_querystring here.
// docs/node-modules.md explains how built-in modules work.
//

const std = @import("std");
const array = @import("../array.zig");
const bigint = @import("../bigint.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const operators = @import("../operators.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const attribute = property_table.attribute;
const undefined_value = value_module.undefined_value;

//
// Fills node:querystring's exports: the QueryString object as the default export and
// unescapeBuffer, unescape, escape, stringify, encode, parse and decode as named
// exports, encode the same function as stringify and decode the same as parse. The
// module's one dependency is node:buffer, for the Buffer the JavaScript module
// imported.
//
pub fn evaluate_querystring(rt: *Runtime, index: u64) Thrown!void {
    const node_modules = @import("node-modules.zig");
    const buffer = try node_modules.dependency_export(rt, index, 0, "Buffer");
    assert(value_module.is_object(buffer));
    const state = node_shared.make_state(rt);
    node_shared.state_set(rt, state, "Buffer", buffer);
    const query_string = create_querystring(rt, state);
    assert(value_module.is_object(query_string));
    try node_modules.set_export(rt, index, "default", query_string);
    const names = [_][]const u8{
        "unescapeBuffer", "unescape", "escape", "stringify", "encode", "parse", "decode",
    };
    for (names) |name| {
        const value = try node_shared.property(rt, query_string, name);
        assert(value_module.is_object(value));
        try node_modules.set_export(rt, index, name, value);
    }
}

//
// Makes the QueryString object with unescapeBuffer, unescape, escape, stringify,
// encode, parse and decode on it in that order, writable, enumerable and configurable
// as the object literal in the JavaScript module made them, and keeps the object and
// the original qsEscape and qsUnescape functions in the shared state, where the
// identity checks in stringify and parse read them. Returns the object.
//
pub fn create_querystring(rt: *Runtime, state: Value) Value {
    assert(value_module.is_object(state));
    const unescape_buffer = node_shared.make_plain_function(
        rt,
        unescape_buffer_body,
        "unescapeBuffer",
        2,
        state,
    );
    const qs_unescape = node_shared.make_plain_function(
        rt,
        qs_unescape_body,
        "qsUnescape",
        2,
        state,
    );
    const qs_escape = node_shared.make_plain_function(rt, qs_escape_body, "qsEscape", 1, state);
    const stringify = node_shared.make_plain_function(rt, stringify_body, "stringify", 4, state);
    const parse = node_shared.make_plain_function(rt, parse_body, "parse", 4, state);
    assert(object.is_callable(unescape_buffer));
    assert(object.is_callable(stringify));
    assert(object.is_callable(parse));
    const query_string = object.create_plain_object(rt);
    node_shared.state_set(rt, state, "QueryString", query_string);
    node_shared.state_set(rt, state, "qsEscape", qs_escape);
    node_shared.state_set(rt, state, "qsUnescape", qs_unescape);
    const data_attributes = attribute.default_data;
    node_shared.define_data(rt, query_string, "unescapeBuffer", unescape_buffer, data_attributes);
    node_shared.define_data(rt, query_string, "unescape", qs_unescape, data_attributes);
    node_shared.define_data(rt, query_string, "escape", qs_escape, data_attributes);
    node_shared.define_data(rt, query_string, "stringify", stringify, data_attributes);
    node_shared.define_data(rt, query_string, "encode", stringify, data_attributes);
    node_shared.define_data(rt, query_string, "parse", parse, data_attributes);
    node_shared.define_data(rt, query_string, "decode", parse, data_attributes);
    assert(value_module.is_object(query_string));
    return query_string;
}

//
// Returns the Buffer constructor the module imported, from the shared state.
//
pub fn buffer_of(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const buffer = try node_shared.state_get(rt, state, "Buffer");
    assert(value_module.is_object(buffer));
    return buffer;
}

//
// Returns the QueryString object from the shared state, the object the JavaScript
// module read escape, unescape and unescapeBuffer from at call time.
//
pub fn query_string_of(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const query_string = try node_shared.state_get(rt, state, "QueryString");
    assert(value_module.is_object(query_string));
    return query_string;
}

//
// Returns the original qsEscape function from the shared state, which stringify
// compares the encode function it read against to choose how it converts values.
//
pub fn original_escape(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const escape_function = try node_shared.state_get(rt, state, "qsEscape");
    assert(value_module.is_object(escape_function));
    return escape_function;
}

//
// Returns the original qsUnescape function from the shared state, which parse
// compares the unescape function it read against and its fast path decodes with.
//
pub fn original_unescape(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const unescape_function = try node_shared.state_get(rt, state, "qsUnescape");
    assert(value_module.is_object(unescape_function));
    return unescape_function;
}

//
// Assigns `value` to property `key` of `target` as an assignment in strict code does,
// throwing a TypeError when the assignment fails, for a target of any type: a
// primitive target is wrapped for the assignment and stays the receiver, so a setter
// on its prototype runs with the primitive as `this` and a read-only property throws.
//
pub fn assign_value(rt: *Runtime, target: Value, key: Value, value: Value) Thrown!void {
    assert(object.is_property_key(key));
    assert(target != value_module.empty_value);
    assert(value != value_module.empty_value);
    if (value_module.is_nullish(target)) {
        return errors.throw_property_of_nullish(rt, target, key, "set");
    }
    if (value_module.is_object(target)) {
        try object.set_property(rt, target, key, value);
        return;
    }
    const wrapper = conversions.create_wrapper(rt, target);
    assert(value_module.is_object(wrapper));
    if (!try object.set(rt, wrapper, key, value, target)) {
        return errors.throw_read_only_assignment(rt, key, target);
    }
}

//
// Assigns `value` to element `index` of `target`, as an assignment in JavaScript
// does, the index counting from zero.
//
pub fn assign_index(rt: *Runtime, target: Value, index: usize, value: Value) Thrown!void {
    assert(index <= 4294967294);
    assert(target != value_module.empty_value);
    try assign_value(rt, target, object.index_key(@intCast(index)), value);
}

//
// Assigns `value` to the element of `target` at the number `index`, as an assignment
// in JavaScript does when the index came from a length a program supplied.
//
pub fn assign_index_number(rt: *Runtime, target: Value, index: f64, value: Value) Thrown!void {
    assert(!std.math.isNan(index));
    assert(index >= 0);
    const key = try conversions.to_property_key(rt, value_module.from_number(index));
    try assign_value(rt, target, key, value);
}

//
// Returns element `index` of `target`, as reading it in JavaScript does, the index
// counting from zero as a number a program supplied.
//
pub fn element_at(rt: *Runtime, target: Value, index: f64) Thrown!Value {
    assert(!std.math.isNan(index));
    assert(index >= 0);
    const key = try conversions.to_property_key(rt, value_module.from_number(index));
    return conversions.get_value_property(rt, target, key);
}

//
// Throws the URIError encodeStr throws for a surrogate with no unit after it, made as
// the JavaScript made it: the global URIError read at call time, constructed with
// "URI malformed", with code assigned "ERR_INVALID_URI" as an own enumerable
// property.
//
pub fn throw_invalid_uri(rt: *Runtime) Thrown {
    const uri_error = try node_shared.read_global(rt, "URIError");
    assert(uri_error != value_module.empty_value);
    const message = node_shared.text_value(rt, "URI malformed");
    const made = try function.construct(rt, uri_error, &.{message}, uri_error);
    assert(value_module.is_object(made));
    const code = node_shared.text_value(rt, "ERR_INVALID_URI");
    assert(value_module.is_string(code));
    try node_shared.set_property(rt, made, "code", code);
    return runtime_state.throw_value(rt, made);
}

//
// Returns whether the ASCII code unit needs no escaping in a query string, by node's
// noEscape table: letters, digits and ! ' ( ) * - . _ ~ stay as they are.
//
pub fn no_escape_unit(code_unit: u16) bool {
    assert(code_unit < 0x80);
    if (code_unit >= '0' and code_unit <= '9') {
        return true;
    }
    if (code_unit >= 'A' and code_unit <= 'Z') {
        return true;
    }
    if (code_unit >= 'a' and code_unit <= 'z') {
        return true;
    }
    const kept = "!'()*-._~";
    for (kept) |character| {
        if (code_unit == character) {
            return true;
        }
    }
    return false;
}

//
// Returns whether the code unit is a hex digit, by node's isHexTable, which holds no
// entry at or above 256 and a zero entry from 128 to 255, so those units are not hex
// digits here either.
//
pub fn is_hex_unit(code_unit: u16) bool {
    var hex = false;
    if (code_unit >= '0' and code_unit <= '9') {
        hex = true;
    }
    if (code_unit >= 'A' and code_unit <= 'F') {
        hex = true;
    }
    if (code_unit >= 'a' and code_unit <= 'f') {
        hex = true;
    }
    if (hex) {
        assert(code_unit < 0x80);
    }
    if (code_unit >= 0x80) {
        assert(!hex);
    }
    return hex;
}

//
// Returns the value of the code unit as a hex digit, or null when it is not one, by
// node's unhexTable, whose entries at and above 256 the JavaScript read as undefined
// and treated as no hex digit, as a unit at or above 128 is treated here.
//
pub fn unhex_unit(code_unit: u16) ?u8 {
    var digit: ?u8 = null;
    if (code_unit >= '0' and code_unit <= '9') {
        digit = @intCast(code_unit - '0');
    }
    if (code_unit >= 'A' and code_unit <= 'F') {
        digit = @intCast(code_unit - 'A' + 10);
    }
    if (code_unit >= 'a' and code_unit <= 'f') {
        digit = @intCast(code_unit - 'a' + 10);
    }
    if (digit) |value| {
        assert(value < 16);
        assert(is_hex_unit(code_unit));
    }
    return digit;
}

//
// The hex digits a percent escape writes, uppercase as node's hexTable writes them.
//
pub const hex_digits = "0123456789ABCDEF";

//
// Appends the percent escape of `byte`, such as %2F, to `output`, throwing the
// RangeError a string concatenation past the longest string throws when the output
// grows past it. The output is owned by the caller.
//
pub fn append_hex_byte(
    rt: *Runtime,
    output: *std.ArrayList(u8),
    gpa: std.mem.Allocator,
    byte: u8,
) Thrown!void {
    assert(output.items.len <= string.length_max);
    output.append(gpa, '%') catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    output.append(gpa, hex_digits[byte >> 4]) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    output.append(gpa, hex_digits[byte & 15]) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    if (output.items.len > string.length_max) {
        return errors.throw_range_error(rt, "Invalid string length");
    }
    assert(output.items.len >= 3);
}

//
// Appends the ASCII code units of `units` from `start` to `end` to `output` as
// bytes, the run of unescaped characters encodeStr copies from its input. The output
// is owned by the caller.
//
pub fn append_ascii_units(
    rt: *Runtime,
    output: *std.ArrayList(u8),
    gpa: std.mem.Allocator,
    units: string.Units,
    start: usize,
    end: usize,
) Thrown!void {
    assert(start <= end);
    assert(end <= string.units_length(units));
    var position = start;
    while (position < end) : (position += 1) {
        const code_unit = string.unit_at(units, position);
        assert(code_unit < 0x80);
        output.append(gpa, @intCast(code_unit)) catch {
            runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
        };
    }
    if (output.items.len > string.length_max) {
        return errors.throw_range_error(rt, "Invalid string length");
    }
}

//
// Encodes the string `text` as node's encodeStr does with the noEscape and hex
// tables: ASCII units in the table stay, other ASCII units and the UTF-8 bytes of
// each wider unit become percent escapes. A unit from 0xD800 to 0xDFFF takes the unit
// after it as the second half of a pair whatever that unit is, masking both to ten
// bits, and throws the ERR_INVALID_URI URIError when no unit follows it, so a lone
// low surrogate at the end throws and one before another unit encodes as a pair does.
// A string needing no escape is returned as it is.
//
pub fn encode_str(rt: *Runtime, text: Value) Thrown!Value {
    assert(value_module.is_string(text));
    const length: usize = string.length_of(text);
    if (length == 0) {
        return node_shared.text_value(rt, "");
    }
    const units = string.units_of(rt, text);
    assert(string.units_length(units) == length);
    const gpa = runtime_state.system_allocator(rt);
    var output: std.ArrayList(u8) = .empty;
    defer output.deinit(gpa);

    var last_position: usize = 0;
    var position: usize = 0;
    outer: while (position < length) {
        var code_unit = string.unit_at(units, position);
        while (code_unit < 0x80) {
            if (!no_escape_unit(code_unit)) {
                if (last_position < position) {
                    try append_ascii_units(rt, &output, gpa, units, last_position, position);
                }
                last_position = position + 1;
                try append_hex_byte(rt, &output, gpa, @intCast(code_unit));
            }
            position += 1;
            if (position == length) {
                break :outer;
            }
            code_unit = string.unit_at(units, position);
        }
        if (last_position < position) {
            try append_ascii_units(rt, &output, gpa, units, last_position, position);
        }
        if (code_unit < 0x800) {
            last_position = position + 1;
            try append_hex_byte(rt, &output, gpa, @intCast(0xC0 | (code_unit >> 6)));
            try append_hex_byte(rt, &output, gpa, @intCast(0x80 | (code_unit & 0x3F)));
            position += 1;
            continue;
        }
        if (code_unit < 0xD800 or code_unit >= 0xE000) {
            last_position = position + 1;
            try append_hex_byte(rt, &output, gpa, @intCast(0xE0 | (code_unit >> 12)));
            try append_hex_byte(rt, &output, gpa, @intCast(0x80 | ((code_unit >> 6) & 0x3F)));
            try append_hex_byte(rt, &output, gpa, @intCast(0x80 | (code_unit & 0x3F)));
            position += 1;
            continue;
        }
        position += 1;
        if (position >= length) {
            return throw_invalid_uri(rt);
        }
        const second = string.unit_at(units, position) & 0x3FF;
        last_position = position + 1;
        const code_point: u32 = 0x10000 + (((@as(u32, code_unit) & 0x3FF) << 10) | second);
        assert(code_point >= 0x10000);
        assert(code_point <= 0x10FFFF);
        try append_hex_byte(rt, &output, gpa, @intCast(0xF0 | (code_point >> 18)));
        try append_hex_byte(rt, &output, gpa, @intCast(0x80 | ((code_point >> 12) & 0x3F)));
        try append_hex_byte(rt, &output, gpa, @intCast(0x80 | ((code_point >> 6) & 0x3F)));
        try append_hex_byte(rt, &output, gpa, @intCast(0x80 | (code_point & 0x3F)));
        position += 1;
    }
    if (last_position == 0) {
        return text;
    }
    if (last_position < length) {
        try append_ascii_units(rt, &output, gpa, units, last_position, length);
    }
    const made = string.string_from_latin1(rt, output.items);
    assert(value_module.is_string(made));
    return made;
}

//
// Returns what unescapeBuffer gives for its output buffer: the buffer sliced to the
// bytes written when a hex escape was decoded, by calling its slice method as the
// JavaScript did, and the whole buffer at its allocated length when none was, so
// bytes past the ones written stay as Buffer.allocUnsafe left them.
//
pub fn finish_unescape_buffer(
    rt: *Runtime,
    output: Value,
    written: f64,
    has_hex: bool,
) Thrown!Value {
    assert(written >= 0);
    assert(output != value_module.empty_value);
    if (!has_hex) {
        return output;
    }
    const start = value_module.from_number(0);
    const end = value_module.from_number(written);
    return node_shared.call_method(rt, output, "slice", &.{ start, end });
}

//
// Decodes the string `text` into a Buffer as unescapeBuffer does once its indexOf
// checks have sent it past the Latin-1 copy: percent escapes become their byte, a
// plus becomes a space when `decode_spaces` is truthy, a percent with no two hex
// digits after it stays a percent and the units after it are read again from the
// first of them, and every other unit is assigned to the buffer as its number, which
// a Buffer keeps as its low byte. The buffer is Buffer.allocUnsafe of the string's
// length, read from the Buffer the module imported.
//
pub fn unescape_buffer_string(
    rt: *Runtime,
    state: Value,
    text: Value,
    decode_spaces: Value,
) Thrown!Value {
    assert(value_module.is_string(text));
    assert(value_module.is_object(state));
    const length: usize = string.length_of(text);
    const units = string.units_of(rt, text);
    assert(string.units_length(units) == length);
    const buffer = try buffer_of(rt, state);
    const size = value_module.from_number(@floatFromInt(length));
    const output = try node_shared.call_method(rt, buffer, "allocUnsafe", &.{size});
    var position: usize = 0;
    var written: usize = 0;
    var has_hex = false;
    while (position < length) {
        var code_unit = string.unit_at(units, position);
        if (code_unit == 43 and conversions.to_boolean(decode_spaces)) {
            try assign_index(rt, output, written, value_module.from_number(32));
            written += 1;
            position += 1;
            continue;
        }
        if (code_unit == 37 and position + 2 < length) {
            position += 1;
            code_unit = string.unit_at(units, position);
            const hex_high = unhex_unit(code_unit);
            if (hex_high == null) {
                try assign_index(rt, output, written, value_module.from_number(37));
                written += 1;
                continue;
            }
            position += 1;
            const next_unit = string.unit_at(units, position);
            const hex_low = unhex_unit(next_unit);
            if (hex_low == null) {
                try assign_index(rt, output, written, value_module.from_number(37));
                written += 1;
                position -= 1;
            } else {
                has_hex = true;
                code_unit = @as(u16, hex_high.?) * 16 + hex_low.?;
            }
        }
        const assigned = value_module.from_number(@floatFromInt(code_unit));
        try assign_index(rt, output, written, assigned);
        written += 1;
        position += 1;
    }
    assert(written <= length);
    assert(position == length);
    return finish_unescape_buffer(rt, output, @floatFromInt(written), has_hex);
}

//
// Returns node's unhexTable read at `current`, the value charCodeAt gave for a
// non-string input: the hex value or -1 for an index below 256, 256 for the key
// "length" the table itself answers, and undefined for every other key, which the
// comparisons against zero in the JavaScript treat as no hex digit.
//
pub fn unhex_table_value(rt: *Runtime, current: Value) Thrown!Value {
    assert(current != value_module.empty_value);
    const key = try conversions.to_property_key(rt, current);
    assert(object.is_property_key(key));
    if (object.index_of_key(key)) |index| {
        if (index >= 256) {
            return undefined_value;
        }
        if (unhex_unit(@intCast(index))) |digit| {
            return value_module.from_number(@floatFromInt(digit));
        }
        return value_module.from_number(-1);
    }
    if (value_module.is_string(key) and string.equals_latin1(rt, key, "length")) {
        return value_module.from_number(256);
    }
    return undefined_value;
}

//
// Decodes a non-string `input` as unescapeBuffer does once its indexOf checks have
// sent it past the Latin-1 copy, reading length and calling charCodeAt as the
// JavaScript did on each step, so a String object and an object with indexOf, length
// and charCodeAt of its own decode as they did there. Assignments to the output and
// the slice at the end go through the values Buffer.allocUnsafe gave, as there.
//
pub fn unescape_buffer_generic(
    rt: *Runtime,
    state: Value,
    input: Value,
    decode_spaces: Value,
) Thrown!Value {
    assert(!value_module.is_string(input));
    assert(value_module.is_object(state));
    const buffer = try buffer_of(rt, state);
    const length_value = try node_shared.property(rt, input, "length");
    const output = try node_shared.call_method(rt, buffer, "allocUnsafe", &.{length_value});
    const two = value_module.from_number(2);
    const max_length = try operators.numeric(rt, .subtract, length_value, two);
    var position: f64 = 0;
    var written: f64 = 0;
    var has_hex = false;
    while (true) {
        const current_length = try node_shared.property(rt, input, "length");
        const inside = try operators.compare(
            rt,
            .less,
            value_module.from_number(position),
            current_length,
        );
        if (!inside) {
            break;
        }
        var current = try node_shared.call_method(
            rt,
            input,
            "charCodeAt",
            &.{value_module.from_number(position)},
        );
        if (operators.strictly_equal(rt, current, value_module.from_number(43))) {
            if (conversions.to_boolean(decode_spaces)) {
                try assign_index_number(rt, output, written, value_module.from_number(32));
                written += 1;
                position += 1;
                continue;
            }
        }
        if (operators.strictly_equal(rt, current, value_module.from_number(37))) {
            const before_end = try operators.compare(
                rt,
                .less,
                value_module.from_number(position),
                max_length,
            );
            if (before_end) {
                position += 1;
                current = try node_shared.call_method(
                    rt,
                    input,
                    "charCodeAt",
                    &.{value_module.from_number(position)},
                );
                const hex_high = try unhex_table_value(rt, current);
                const high_ok = try operators.compare(
                    rt,
                    .greater_equal,
                    hex_high,
                    value_module.from_number(0),
                );
                if (!high_ok) {
                    try assign_index_number(rt, output, written, value_module.from_number(37));
                    written += 1;
                    continue;
                }
                position += 1;
                const next = try node_shared.call_method(
                    rt,
                    input,
                    "charCodeAt",
                    &.{value_module.from_number(position)},
                );
                const hex_low = try unhex_table_value(rt, next);
                const low_ok = try operators.compare(
                    rt,
                    .greater_equal,
                    hex_low,
                    value_module.from_number(0),
                );
                if (!low_ok) {
                    try assign_index_number(rt, output, written, value_module.from_number(37));
                    written += 1;
                    position -= 1;
                } else {
                    has_hex = true;
                    const high_number = try conversions.to_number(rt, hex_high);
                    const low_number = try conversions.to_number(rt, hex_low);
                    current = value_module.from_number(high_number * 16 + low_number);
                }
            }
        }
        try assign_index_number(rt, output, written, current);
        written += 1;
        position += 1;
    }
    assert(written >= 0);
    assert(position >= 0);
    return finish_unescape_buffer(rt, output, written, has_hex);
}

//
// unescapeBuffer(s, decodeSpaces): a Buffer of the decoded bytes. With no percent in
// the input, and no plus to turn into a space, it is Buffer.from(s, 'latin1') by the
// indexOf calls the JavaScript made on the input itself, so a non-string input throws
// or copies as those calls did there; otherwise the decoding loop runs over the
// input's code units.
//
pub fn unescape_buffer_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    assert(value_module.is_object(state));
    const input = argument(call, 0);
    assert(input != value_module.empty_value);
    const decode_spaces = argument(call, 1);
    const percent = node_shared.text_value(rt, "%");
    const percent_at = try node_shared.call_method(rt, input, "indexOf", &.{percent});
    if (operators.strictly_equal(rt, percent_at, value_module.from_number(-1))) {
        var copy_latin1 = !conversions.to_boolean(decode_spaces);
        if (!copy_latin1) {
            const plus = node_shared.text_value(rt, "+");
            const plus_at = try node_shared.call_method(rt, input, "indexOf", &.{plus});
            copy_latin1 = operators.strictly_equal(rt, plus_at, value_module.from_number(-1));
        }
        if (copy_latin1) {
            const buffer = try buffer_of(rt, state);
            const latin1 = node_shared.text_value(rt, "latin1");
            return node_shared.call_method(rt, buffer, "from", &.{ input, latin1 });
        }
    }
    if (value_module.is_string(input)) {
        return unescape_buffer_string(rt, state, input, decode_spaces);
    }
    return unescape_buffer_generic(rt, state, input, decode_spaces);
}

//
// Calls the global decodeURIComponent with `input`, reading the global at call time
// as the JavaScript identifier read did, and returns what it returns.
//
pub fn call_decode_uri_component(rt: *Runtime, input: Value) Thrown!Value {
    assert(input != value_module.empty_value);
    const decode = try node_shared.read_global(rt, "decodeURIComponent");
    assert(decode != value_module.empty_value);
    return function.call(rt, decode, undefined_value, &.{input});
}

//
// qsUnescape(s, decodeSpaces), exported as unescape: decodeURIComponent(s), and when
// that throws for any reason the QueryString object's unescapeBuffer read at call
// time, called with the object as `this`, with toString called on what it gives, as
// the catch in the JavaScript did.
//
pub fn qs_unescape_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    assert(value_module.is_object(state));
    const input = argument(call, 0);
    assert(input != value_module.empty_value);
    const decode_spaces = argument(call, 1);
    const decoded = call_decode_uri_component(rt, input) catch {
        rt.pending_exception = undefined_value;
        const query_string = try query_string_of(rt, state);
        const unescape_buffer = try node_shared.property(rt, query_string, "unescapeBuffer");
        const bytes = try function.call(
            rt,
            unescape_buffer,
            query_string,
            &.{ input, decode_spaces },
        );
        return node_shared.call_method(rt, bytes, "toString", &.{});
    };
    return decoded;
}

//
// Converts the qsEscape argument to the string encodeStr encodes, as the JavaScript
// did: a string as it is, a value whose type is object through the global String read
// at call time, and every other value by adding the empty string to it, which throws
// for a symbol and writes a function, a number, a boolean, undefined and a BigInt as
// their text.
//
pub fn escape_input_text(rt: *Runtime, input: Value) Thrown!Value {
    assert(input != value_module.empty_value);
    assert(input != value_module.exception_value);
    if (value_module.is_string(input)) {
        return input;
    }
    if (node_shared.has_object_type(input) or input == value_module.null_value) {
        const string_global = try node_shared.read_global(rt, "String");
        const converted = try function.call(rt, string_global, undefined_value, &.{input});
        if (value_module.is_string(converted)) {
            return converted;
        }
        const text = try conversions.to_string(rt, converted);
        assert(value_module.is_string(text));
        return text;
    }
    const empty = node_shared.text_value(rt, "");
    const text = try operators.add(rt, input, empty);
    assert(value_module.is_string(text));
    return text;
}

//
// qsEscape(str), exported as escape: the query string encoding of the argument
// converted to a string as escape_input_text converts it.
//
pub fn qs_escape_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    assert(value_module.is_object(state));
    const text = try escape_input_text(rt, argument(call, 0));
    assert(value_module.is_string(text));
    return encode_str(rt, text);
}

//
// Returns whether the number `value` is finite through the global Number read at
// call time and its isFinite property, as the JavaScript read Number.isFinite on each
// number it converted.
//
pub fn number_is_finite(rt: *Runtime, value: Value) Thrown!bool {
    assert(value_module.is_number(value));
    const number_global = try node_shared.read_global(rt, "Number");
    assert(number_global != value_module.empty_value);
    const finite = try node_shared.call_method(rt, number_global, "isFinite", &.{value});
    return conversions.to_boolean(finite);
}

//
// Converts a value to its primitive text for a custom encode function, as node's
// stringifyPrimitive does: a string as it is, a finite number and a BigInt as their
// text, a boolean as "true" or "false", and every other value as the empty string.
//
pub fn stringify_primitive(rt: *Runtime, value: Value) Thrown!Value {
    assert(value != value_module.empty_value);
    assert(value != value_module.exception_value);
    if (value_module.is_string(value)) {
        return value;
    }
    if (value_module.is_number(value)) {
        if (try number_is_finite(rt, value)) {
            return conversions.to_string(rt, value);
        }
        return node_shared.text_value(rt, "");
    }
    if (value_module.is_bigint(value)) {
        return conversions.to_string(rt, value);
    }
    if (value == value_module.true_value) {
        return node_shared.text_value(rt, "true");
    }
    if (value == value_module.false_value) {
        return node_shared.text_value(rt, "false");
    }
    return node_shared.text_value(rt, "");
}

//
// Converts and encodes a value with the original qsEscape, as node's
// encodeStringified does: a string through encode unless it is empty, a finite
// number as its text with encode applied only from 1e21 up, where its text gains a
// plus in scientific notation, a BigInt as its text, a boolean as "true" or "false",
// and every other value as the empty string. Math.abs is read from the global Math
// at call time, as the JavaScript read it.
//
pub fn encode_stringified(rt: *Runtime, value: Value, encode: Value) Thrown!Value {
    assert(value_module.is_object(encode));
    assert(object.is_callable(encode));
    assert(value != value_module.empty_value);
    if (value_module.is_string(value)) {
        if (string.length_of(value) > 0) {
            return function.call(rt, encode, undefined_value, &.{value});
        }
        return node_shared.text_value(rt, "");
    }
    if (value_module.is_number(value)) {
        if (!try number_is_finite(rt, value)) {
            return node_shared.text_value(rt, "");
        }
        const text = try conversions.to_string(rt, value);
        const math = try node_shared.read_global(rt, "Math");
        const absolute = try node_shared.call_method(rt, math, "abs", &.{value});
        const limit = value_module.from_number(1e21);
        if (try operators.compare(rt, .less, absolute, limit)) {
            return text;
        }
        return function.call(rt, encode, undefined_value, &.{text});
    }
    if (value_module.is_bigint(value)) {
        return conversions.to_string(rt, value);
    }
    if (value == value_module.true_value) {
        return node_shared.text_value(rt, "true");
    }
    if (value == value_module.false_value) {
        return node_shared.text_value(rt, "false");
    }
    return node_shared.text_value(rt, "");
}

//
// Converts and encodes a value with a custom encode function, as node's
// encodeStringifiedCustom does: encode called on the primitive text of the value,
// empty text included.
//
pub fn encode_stringified_custom(rt: *Runtime, value: Value, encode: Value) Thrown!Value {
    assert(encode != value_module.empty_value);
    assert(value != value_module.empty_value);
    const primitive = try stringify_primitive(rt, value);
    assert(value_module.is_string(primitive));
    return function.call(rt, encode, undefined_value, &.{primitive});
}

//
// Converts and encodes a key or value for stringify, with the custom conversion when
// `custom` is set and the original qsEscape conversion when it is not, the choice
// stringify made by comparing the encode function it read with qsEscape itself.
//
pub fn convert_stringified(
    rt: *Runtime,
    value: Value,
    encode: Value,
    custom: bool,
) Thrown!Value {
    assert(encode != value_module.empty_value);
    assert(value != value_module.empty_value);
    if (custom) {
        return encode_stringified_custom(rt, value, encode);
    }
    return encode_stringified(rt, value, encode);
}

//
// Returns the keys of `target` through the global Object read at call time and its
// keys property, as the JavaScript read Object.keys on each stringify of an object.
//
pub fn object_keys(rt: *Runtime, target: Value) Thrown!Value {
    assert(value_module.is_object(target));
    const object_global = try node_shared.read_global(rt, "Object");
    assert(object_global != value_module.empty_value);
    return node_shared.call_method(rt, object_global, "keys", &.{target});
}

//
// Returns whether `value` is an array through the global Array read at call time and
// its isArray property, as the JavaScript read Array.isArray for each value
// stringify writes.
//
pub fn array_is_array(rt: *Runtime, value: Value) Thrown!bool {
    assert(value != value_module.empty_value);
    const array_global = try node_shared.read_global(rt, "Array");
    assert(array_global != value_module.empty_value);
    const checked = try node_shared.call_method(rt, array_global, "isArray", &.{value});
    return conversions.to_boolean(checked);
}

//
// stringify(obj, sep, eq, options), also exported as encode: the query string of an
// object's own enumerable string keys and their values, an array value written once
// per element and an empty array value left out with its key. A falsy sep becomes
// "&" and a falsy eq "=". The encode function is the QueryString object's escape
// read at call time, replaced by options.encodeURIComponent when that is a function,
// read a second time to take it, and the conversion is the custom one unless the
// encode function is the original qsEscape itself. A value whose type is not object,
// a function included, gives the empty string, after sep, eq and the encode function
// have been read as the JavaScript read them. The fields are joined by adding sep,
// the encoded key with eq added to it, and each encoded value, as the JavaScript
// added them, so a separator or an encode result of another type converts as adding
// it there converted it.
//
pub fn stringify_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    assert(value_module.is_object(state));
    const target = argument(call, 0);
    assert(target != value_module.empty_value);
    var separator = argument(call, 1);
    var equals = argument(call, 2);
    const options = argument(call, 3);
    if (!conversions.to_boolean(separator)) {
        separator = node_shared.text_value(rt, "&");
    }
    if (!conversions.to_boolean(equals)) {
        equals = node_shared.text_value(rt, "=");
    }
    const query_string = try query_string_of(rt, state);
    var encode = try node_shared.property(rt, query_string, "escape");
    if (conversions.to_boolean(options)) {
        const candidate = try node_shared.property(rt, options, "encodeURIComponent");
        if (object.is_callable(candidate)) {
            encode = try node_shared.property(rt, options, "encodeURIComponent");
        }
    }
    const custom = encode != try original_escape(rt, state);
    if (!node_shared.has_object_type(target)) {
        return node_shared.text_value(rt, "");
    }
    const keys = try object_keys(rt, target);
    const length = try node_shared.property(rt, keys, "length");
    var fields = node_shared.text_value(rt, "");
    var position: f64 = 0;
    while (try operators.compare(rt, .less, value_module.from_number(position), length)) {
        const key = try element_at(rt, keys, position);
        const value = try conversions.get_value_property(
            rt,
            target,
            try conversions.to_property_key(rt, key),
        );
        const converted_key = try convert_stringified(rt, key, encode, custom);
        const key_with_equals = try operators.add(rt, converted_key, equals);
        if (try array_is_array(rt, value)) {
            const value_length = try node_shared.property(rt, value, "length");
            if (!operators.strictly_equal(rt, value_length, value_module.from_number(0))) {
                if (conversions.to_boolean(fields)) {
                    fields = try operators.add(rt, fields, separator);
                }
                var element_position: f64 = 0;
                const element_limit = value_length;
                while (try operators.compare(
                    rt,
                    .less,
                    value_module.from_number(element_position),
                    element_limit,
                )) {
                    if (element_position != 0) {
                        fields = try operators.add(rt, fields, separator);
                    }
                    fields = try operators.add(rt, fields, key_with_equals);
                    const element = try element_at(rt, value, element_position);
                    const converted = try convert_stringified(rt, element, encode, custom);
                    fields = try operators.add(rt, fields, converted);
                    element_position += 1;
                }
            }
        } else {
            if (conversions.to_boolean(fields)) {
                fields = try operators.add(rt, fields, separator);
            }
            fields = try operators.add(rt, fields, key_with_equals);
            const converted = try convert_stringified(rt, value, encode, custom);
            fields = try operators.add(rt, fields, converted);
        }
        assert(value_module.is_string(fields));
        position += 1;
    }
    return fields;
}

//
// Returns the code units of `text` as number values in memory the caller frees, as
// node's charCodes gives them for a separator or an equals sign: no units for the
// empty string, one for a single unit, and each unit in order for a longer string,
// lone surrogates included as their units.
//
pub fn char_codes(rt: *Runtime, text: Value) Thrown![]Value {
    var value = text;
    if (!value_module.is_string(value)) {
        value = try conversions.to_string(rt, value);
    }
    assert(value_module.is_string(value));
    const units = string.units_of(rt, value);
    const length = string.units_length(units);
    const gpa = runtime_state.system_allocator(rt);
    const codes = gpa.alloc(Value, length) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    for (0..length) |position| {
        const code_unit = string.unit_at(units, position);
        codes[position] = value_module.from_number(@floatFromInt(code_unit));
    }
    assert(codes.len == length);
    return codes;
}

//
// Returns the code units parse matches a separator or equals sign by, in memory the
// caller frees: the single default unit when `given` is falsy, and the units of
// String(given) through the global String read at call time when it is not, so a
// separator of another type converts as the JavaScript converted it and one
// converting to the empty string matches no unit at all.
//
pub fn separator_codes(rt: *Runtime, given: Value, default_code: u16) Thrown![]Value {
    assert(default_code == 38 or default_code == 61);
    assert(given != value_module.empty_value);
    const gpa = runtime_state.system_allocator(rt);
    if (!conversions.to_boolean(given)) {
        const codes = gpa.alloc(Value, 1) catch {
            runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
        };
        codes[0] = value_module.from_number(@floatFromInt(default_code));
        assert(codes.len == 1);
        return codes;
    }
    const string_global = try node_shared.read_global(rt, "String");
    const converted = try function.call(rt, string_global, undefined_value, &.{given});
    return char_codes(rt, converted);
}

//
// Decodes `text` with `decoder` called with no `this`, and when that throws for any
// reason with the QueryString object's unescape read at call time, called with the
// object as `this` and true for decodeSpaces, as node's decodeStr does.
//
pub fn decode_str(rt: *Runtime, state: Value, text: Value, decoder: Value) Thrown!Value {
    assert(value_module.is_string(text));
    assert(value_module.is_object(state));
    assert(decoder != value_module.empty_value);
    const decoded = function.call(rt, decoder, undefined_value, &.{text}) catch {
        rt.pending_exception = undefined_value;
        const query_string = try query_string_of(rt, state);
        const unescape = try node_shared.property(rt, query_string, "unescape");
        const decode_spaces = value_module.true_value;
        return function.call(rt, unescape, query_string, &.{ text, decode_spaces });
    };
    return decoded;
}

//
// Adds one key and value to the object parse is building, as node's addKeyVal does:
// a non-empty key or value marked encoded is decoded first, then the value is
// assigned under the key, converted to a property key at each read and assignment as
// the JavaScript converted it, unless a value already sits there, in which case the
// two become an array, or the value is appended at the length of the value already
// there when that value has a truthy pop property, read as the JavaScript read it so
// a decoded value of another type behaves as it did there.
//
pub fn add_key_val(
    rt: *Runtime,
    state: Value,
    target: Value,
    key_given: Value,
    value_given: Value,
    key_encoded: bool,
    value_encoded: bool,
    decoder: Value,
) Thrown!void {
    assert(value_module.is_object(target));
    assert(value_module.is_string(key_given));
    assert(value_module.is_string(value_given));
    var key = key_given;
    var value = value_given;
    if (string.length_of(key) > 0 and key_encoded) {
        key = try decode_str(rt, state, key, decoder);
    }
    if (string.length_of(value) > 0 and value_encoded) {
        value = try decode_str(rt, state, value, decoder);
    }
    const first_key = try conversions.to_property_key(rt, key);
    const existing = try object.get_property(rt, target, first_key);
    if (existing == undefined_value) {
        const assign_key = try conversions.to_property_key(rt, key);
        try assign_value(rt, target, assign_key, value);
        return;
    }
    const read_key = try conversions.to_property_key(rt, key);
    const current = try object.get_property(rt, target, read_key);
    const pop = try node_shared.property(rt, current, "pop");
    if (conversions.to_boolean(pop)) {
        const length = try node_shared.property(rt, current, "length");
        const index_key = try conversions.to_property_key(rt, length);
        try assign_value(rt, current, index_key, value);
        return;
    }
    const pair = array.create_array_from(rt, &.{ current, value });
    assert(value_module.is_object(pair));
    const assign_key = try conversions.to_property_key(rt, key);
    try assign_value(rt, target, assign_key, pair);
}

//
// Decrements the pairs count parse keeps, as the prefix decrement in the JavaScript
// did on the number maxKeys gave, a fractional count included, and returns whether
// the count is now exactly zero, the test parse stops at, so a count that steps over
// zero or never reaches it keeps parsing as it did there.
//
pub fn decrement_pairs(rt: *Runtime, pairs: *Value) Thrown!bool {
    assert(pairs.* != value_module.empty_value);
    const numeric = try conversions.to_numeric(rt, pairs.*);
    assert(value_module.is_number(numeric) or value_module.is_bigint(numeric));
    if (value_module.is_bigint(numeric)) {
        const one = bigint.from_integer(rt, 1);
        pairs.* = try bigint.subtract(rt, numeric, one);
    } else {
        assert(value_module.is_number(numeric));
        const number = value_module.to_number_unchecked(numeric);
        pairs.* = value_module.from_number(number - 1);
    }
    return operators.strictly_equal(rt, pairs.*, value_module.from_number(0));
}

//
// Appends the units of `query_text` from `start` to `end` to the key or value parse
// is building and returns the joined string, as adding the slice there did.
//
pub fn append_slice(
    rt: *Runtime,
    built: Value,
    query_text: Value,
    start: usize,
    end: usize,
) Thrown!Value {
    assert(value_module.is_string(built));
    assert(value_module.is_string(query_text));
    assert(start < end);
    assert(end <= string.length_of(query_text));
    const piece = string.substring(rt, query_text, @intCast(start), @intCast(end));
    return string.concat(rt, built, piece);
}

//
// Appends the text a plus becomes, a space or %20 for a custom decoder, to the key
// or value parse is building and returns the joined string.
//
pub fn append_plus(rt: *Runtime, built: Value, plus_text: Value) Thrown!Value {
    assert(value_module.is_string(built));
    assert(value_module.is_string(plus_text));
    assert(string.length_of(plus_text) > 0);
    return string.concat(rt, built, plus_text);
}

//
// Parses `query_text` into `target` with the default separator, equals sign and
// decoder, as node's parseAmpEq does: a single scan splitting on & and the first =
// of each pair, a plus becoming a space, and a key or value marked encoded only once
// a percent and two hex digits have been seen in it, by the encode check counting
// the percent and its digits and resetting as the JavaScript reset it, at an equals
// sign and after each pair. Empty pairs count toward the 1000 pairs, a trailing
// separator adds no pair, and each pair is added through add_key_val with the
// original qsUnescape as decoder. Returns the target.
//
pub fn parse_amp_eq(
    rt: *Runtime,
    state: Value,
    query_text: Value,
    target: Value,
) Thrown!Value {
    assert(value_module.is_string(query_text));
    assert(value_module.is_object(target));
    assert(value_module.is_object(state));
    const decoder = try original_unescape(rt, state);
    assert(object.is_callable(decoder));
    const units = string.units_of(rt, query_text);
    const length = string.units_length(units);
    assert(length == string.length_of(query_text));
    const plus_text = node_shared.text_value(rt, " ");
    var pairs = value_module.from_number(1000);
    var last_position: usize = 0;
    var equals_position: i64 = -1;
    var key = node_shared.text_value(rt, "");
    var value = node_shared.text_value(rt, "");
    var key_encoded = false;
    var value_encoded = false;
    var encode_check: u32 = 0;
    var position: usize = 0;
    while (position < length) : (position += 1) {
        const code_unit = string.unit_at(units, position);
        if (code_unit == 38) {
            if (equals_position == -1) {
                if (last_position < position) {
                    key = try append_slice(rt, key, query_text, last_position, position);
                } else if (string.length_of(key) == 0) {
                    if (try decrement_pairs(rt, &pairs)) {
                        return target;
                    }
                    last_position = position + 1;
                    encode_check = 0;
                    continue;
                }
            } else if (last_position < position) {
                value = try append_slice(rt, value, query_text, last_position, position);
            }
            try add_key_val(rt, state, target, key, value, key_encoded, value_encoded, decoder);
            if (try decrement_pairs(rt, &pairs)) {
                return target;
            }
            key_encoded = false;
            value_encoded = false;
            key = node_shared.text_value(rt, "");
            value = node_shared.text_value(rt, "");
            encode_check = 0;
            last_position = position + 1;
            equals_position = -1;
            continue;
        }
        if (equals_position == -1) {
            if (code_unit == 61) {
                if (last_position < position) {
                    key = try append_slice(rt, key, query_text, last_position, position);
                }
                encode_check = 0;
                last_position = position + 1;
                equals_position = @intCast(position);
                continue;
            }
            if (!key_encoded) {
                if (code_unit == 37) {
                    encode_check = 1;
                } else if (encode_check > 0) {
                    if (is_hex_unit(code_unit)) {
                        encode_check += 1;
                        if (encode_check == 3) {
                            key_encoded = true;
                        }
                    } else {
                        encode_check = 0;
                    }
                }
            }
            if (code_unit == 43) {
                if (last_position < position) {
                    key = try append_slice(rt, key, query_text, last_position, position);
                }
                key = try append_plus(rt, key, plus_text);
                last_position = position + 1;
            }
            continue;
        }
        if (code_unit == 43) {
            if (last_position < position) {
                value = try append_slice(rt, value, query_text, last_position, position);
            }
            value = try append_plus(rt, value, plus_text);
            last_position = position + 1;
        } else if (!value_encoded) {
            if (code_unit == 37) {
                encode_check = 1;
            } else if (encode_check > 0) {
                if (is_hex_unit(code_unit)) {
                    encode_check += 1;
                    if (encode_check == 3) {
                        value_encoded = true;
                    }
                } else {
                    encode_check = 0;
                }
            }
        }
    }
    if (last_position < length) {
        if (equals_position == -1) {
            key = try append_slice(rt, key, query_text, last_position, length);
        } else {
            value = try append_slice(rt, value, query_text, last_position, length);
        }
    } else if (equals_position == -1 and string.length_of(key) == 0) {
        return target;
    }
    try add_key_val(rt, state, target, key, value, key_encoded, value_encoded, decoder);
    return target;
}

//
// parse(qs, sep, eq, options), also exported as decode: an object with no prototype
// holding the pairs of the query string, a repeated key gathering its values into an
// array. A qs that is not a string or is empty gives the empty object. The default
// separator, equals sign and decoder take the single scan in parse_amp_eq, chosen
// when sep is undefined or "&", eq is undefined or "=", the QueryString object's
// unescape read at call time is the original qsUnescape, and options is falsy or
// holds neither maxKeys nor decodeURIComponent, each read in that order as the
// JavaScript read them. Otherwise sep and eq convert through String when truthy and
// match unit by unit with the separator and equals indexes the JavaScript kept, a
// partial match consuming its units and a failed match restarting from the next unit
// rather than the current one; maxKeys is read from options as the JavaScript read
// it, three times when it is a positive number, for the pairs count empty pairs also
// count toward; the decoder is the QueryString object's unescape read at call time,
// replaced by options.decodeURIComponent when that is a function, read a second time
// to take it; and a decoder other than the original qsUnescape marks every key and
// value encoded and turns a plus into %20 for it, where the original marks only a
// key or value holding a percent and two hex digits and turns a plus into a space.
//
pub fn parse_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    assert(value_module.is_object(state));
    const query_text = argument(call, 0);
    assert(query_text != value_module.empty_value);
    const separator = argument(call, 1);
    const equals = argument(call, 2);
    const options = argument(call, 3);
    const target = object.create_object(rt, value_module.null_value);
    assert(value_module.is_object(target));
    if (!value_module.is_string(query_text)) {
        return target;
    }
    if (string.length_of(query_text) == 0) {
        return target;
    }
    const query_string = try query_string_of(rt, state);
    var use_fast = false;
    const separator_default = separator == undefined_value or
        operators.strictly_equal(rt, separator, node_shared.text_value(rt, "&"));
    if (separator_default) {
        const equals_default = equals == undefined_value or
            operators.strictly_equal(rt, equals, node_shared.text_value(rt, "="));
        if (equals_default) {
            const unescape = try node_shared.property(rt, query_string, "unescape");
            if (unescape == try original_unescape(rt, state)) {
                if (!conversions.to_boolean(options)) {
                    use_fast = true;
                } else {
                    const max_keys = try node_shared.property(rt, options, "maxKeys");
                    if (max_keys == undefined_value) {
                        const given = try node_shared.property(rt, options, "decodeURIComponent");
                        if (given == undefined_value) {
                            use_fast = true;
                        }
                    }
                }
            }
        }
    }
    if (use_fast) {
        return parse_amp_eq(rt, state, query_text, target);
    }
    const gpa = runtime_state.system_allocator(rt);
    const separator_code_list = try separator_codes(rt, separator, 38);
    defer gpa.free(separator_code_list);

    const equals_code_list = try separator_codes(rt, equals, 61);
    defer gpa.free(equals_code_list);

    var pairs = value_module.from_number(1000);
    if (conversions.to_boolean(options)) {
        const max_keys = try node_shared.property(rt, options, "maxKeys");
        if (value_module.is_number(max_keys)) {
            const checked = try node_shared.property(rt, options, "maxKeys");
            const positive = try operators.compare(
                rt,
                .greater,
                checked,
                value_module.from_number(0),
            );
            if (positive) {
                pairs = try node_shared.property(rt, options, "maxKeys");
            } else {
                pairs = value_module.from_number(-1);
            }
        }
    }
    var decoder = try node_shared.property(rt, query_string, "unescape");
    if (conversions.to_boolean(options)) {
        const candidate = try node_shared.property(rt, options, "decodeURIComponent");
        if (object.is_callable(candidate)) {
            decoder = try node_shared.property(rt, options, "decodeURIComponent");
        }
    }
    const custom_decode = decoder != try original_unescape(rt, state);
    var plus_text = node_shared.text_value(rt, " ");
    if (custom_decode) {
        plus_text = node_shared.text_value(rt, "%20");
    }
    const units = string.units_of(rt, query_text);
    const length = string.units_length(units);
    assert(length == string.length_of(query_text));
    var last_position: usize = 0;
    var separator_index: usize = 0;
    var equals_index: usize = 0;
    var key = node_shared.text_value(rt, "");
    var value = node_shared.text_value(rt, "");
    var key_encoded = custom_decode;
    var value_encoded = custom_decode;
    var encode_check: u32 = 0;
    var position: usize = 0;
    while (position < length) : (position += 1) {
        const code_unit = string.unit_at(units, position);
        const code_value = value_module.from_number(@floatFromInt(code_unit));
        var separator_code = undefined_value;
        if (separator_index < separator_code_list.len) {
            separator_code = separator_code_list[separator_index];
        }
        if (operators.strictly_equal(rt, code_value, separator_code)) {
            separator_index += 1;
            if (separator_index == separator_code_list.len) {
                const end = position + 1 - separator_index;
                if (equals_index < equals_code_list.len) {
                    if (last_position < end) {
                        key = try append_slice(rt, key, query_text, last_position, end);
                    } else if (string.length_of(key) == 0) {
                        if (try decrement_pairs(rt, &pairs)) {
                            return target;
                        }
                        last_position = position + 1;
                        separator_index = 0;
                        equals_index = 0;
                        continue;
                    }
                } else if (last_position < end) {
                    value = try append_slice(rt, value, query_text, last_position, end);
                }
                try add_key_val(rt, state, target, key, value, key_encoded, value_encoded, decoder);
                if (try decrement_pairs(rt, &pairs)) {
                    return target;
                }
                key_encoded = custom_decode;
                value_encoded = custom_decode;
                key = node_shared.text_value(rt, "");
                value = node_shared.text_value(rt, "");
                encode_check = 0;
                last_position = position + 1;
                separator_index = 0;
                equals_index = 0;
            }
        } else {
            separator_index = 0;
            if (equals_index < equals_code_list.len) {
                const equals_code = equals_code_list[equals_index];
                if (operators.strictly_equal(rt, code_value, equals_code)) {
                    equals_index += 1;
                    if (equals_index == equals_code_list.len) {
                        const end = position + 1 - equals_index;
                        if (last_position < end) {
                            key = try append_slice(rt, key, query_text, last_position, end);
                        }
                        encode_check = 0;
                        last_position = position + 1;
                    }
                    continue;
                }
                equals_index = 0;
                if (!key_encoded) {
                    if (code_unit == 37) {
                        encode_check = 1;
                        continue;
                    }
                    if (encode_check > 0) {
                        if (is_hex_unit(code_unit)) {
                            encode_check += 1;
                            if (encode_check == 3) {
                                key_encoded = true;
                            }
                            continue;
                        }
                        encode_check = 0;
                    }
                }
                if (code_unit == 43) {
                    if (last_position < position) {
                        key = try append_slice(rt, key, query_text, last_position, position);
                    }
                    key = try append_plus(rt, key, plus_text);
                    last_position = position + 1;
                }
                continue;
            }
            if (code_unit == 43) {
                if (last_position < position) {
                    value = try append_slice(rt, value, query_text, last_position, position);
                }
                value = try append_plus(rt, value, plus_text);
                last_position = position + 1;
            } else if (!value_encoded) {
                if (code_unit == 37) {
                    encode_check = 1;
                } else if (encode_check > 0) {
                    if (is_hex_unit(code_unit)) {
                        encode_check += 1;
                        if (encode_check == 3) {
                            value_encoded = true;
                        }
                    } else {
                        encode_check = 0;
                    }
                }
            }
        }
    }
    if (last_position < length) {
        if (equals_index < equals_code_list.len) {
            key = try append_slice(rt, key, query_text, last_position, length);
        } else if (separator_index < separator_code_list.len) {
            value = try append_slice(rt, value, query_text, last_position, length);
        }
    } else if (equals_index == 0 and string.length_of(key) == 0) {
        return target;
    }
    try add_key_val(rt, state, target, key, value, key_encoded, value_encoded, decoder);
    return target;
}

test {
    _ = @import("node-querystring.test.zig");
}
