//
// The JSON object (ECMA-262 25.5): JSON.parse with its reviver, JSON.stringify with its
// replacer function or property list, its indent and toJSON, JSON.rawJSON and JSON.isRawJSON
// (ES2026), and JSON[Symbol.toStringTag].
//

const std = @import("std");
const array = @import("../array.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const global_object = @import("global-object.zig");
const number_format = @import("../number-format.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const PropertyDescriptor = object.PropertyDescriptor;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const descriptor_field = object.descriptor_field;
const undefined_value = value_module.undefined_value;

//
// Installs the JSON object on the global object.
//
pub fn install(rt: *Runtime) void {
    const json = object.create_object(rt, runtime_state.intrinsic(rt, .object_prototype));
    define.method(rt, json, "parse", parse, 2, @src());
    define.method(rt, json, "stringify", stringify, 3, @src());
    define.method(rt, json, "rawJSON", raw_json, 1, @src());
    define.method(rt, json, "isRawJSON", is_raw_json, 1, @src());
    define.define_string_tag(rt, json, "JSON");
    global_object.define_global(rt, "JSON", json);
}

//
// Stops the runtime when the system allocator runs out of memory.
//
pub fn out_of_memory(rt: *Runtime) noreturn {
    runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
}

//
// The text JSON.parse reads and where it is.
//
pub const Parser = struct {
    rt: *Runtime,
    units: string.Units,
    length: usize,
    position: usize,
    buffer: std.ArrayList(u16),

    //
    // The text parsed, which a parse record's source is cut from.
    //
    text: Value = undefined_value,

    //
    // Whether to make a JSON Parse Record for each value, as JSON.parse does with a reviver.
    //
    recording: bool = false,

    //
    // The parse record of the value parsed last, when recording.
    //
    last_record: Value = undefined_value,
};

//
// The elements of a JSON Parse Record, kept as an array so the collector sees them: the value
// parsed, the source text of a primitive (else undefined), the records of an array's elements
// (else undefined) and, for an object, a null-prototype object from each member's name to its
// record, the last member of a name winning (else undefined).
//
pub const parse_record = struct {
    pub const value: f64 = 0;
    pub const source: f64 = 1;
    pub const elements: f64 = 2;
    pub const entries: f64 = 3;
};

//
// Makes a JSON Parse Record (CreateJSONParseRecord) from its parts.
//
pub fn create_parse_record(rt: *Runtime, value: Value, source: Value, elements: Value, entries: Value) Value {
    assert(source == undefined_value or !value_module.is_object(value));
    const record = array.create_array(rt, 0);
    array.append(rt, record, value);
    array.append(rt, record, source);
    array.append(rt, record, elements);
    array.append(rt, record, entries);
    assert(array.length_of(record) == 4);
    return record;
}

//
// Reads one part of a parse record.
//
pub fn record_part(rt: *Runtime, record: Value, part: f64) Value {
    assert(value_module.is_object(record));
    assert(part >= parse_record.value and part <= parse_record.entries);
    return object.get_property(rt, record, object.key_from_number(rt, part)) catch unreachable;
}

//
// Reads the parse record of the element at `index` from a record's list of element records, an
// array of any length, which record_part, made for a record's four parts, must not read: its
// check of the part's number stopped a debug build at an array's fifth element.
//
pub fn element_record_at(rt: *Runtime, elements: Value, index: f64) Value {
    assert(value_module.is_object(elements));
    assert(index >= 0 and index < @as(f64, @floatFromInt(array.length_of(elements))));
    return object.get_property(rt, elements, object.key_from_number(rt, index)) catch unreachable;
}

//
// JSON.parse(text, reviver): parses the text and, with a callable reviver, walks the result
// through InternalizeJSONProperty.
//
pub fn parse(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const text = try conversions.to_string(rt, argument(call, 0));
    const reviver = argument(call, 1);
    const units = string.units_of(rt, text);
    var parser: Parser = .{
        .rt = rt,
        .units = units,
        .length = string.units_length(units),
        .position = 0,
        .buffer = .empty,
        .text = text,
        .recording = object.is_callable(reviver),
    };
    defer parser.buffer.deinit(runtime_state.system_allocator(rt));
    skip_white_space(&parser);
    const result = try parse_value(&parser);
    skip_white_space(&parser);
    if (parser.position < parser.length) {
        return unexpected(&parser);
    }
    if (!object.is_callable(reviver)) {
        return result;
    }
    const root = object.create_plain_object(rt);
    const empty = string.string_from_latin1(rt, "");
    try object.create_data_property_or_throw(rt, root, object.key_from_string(rt, empty), result);
    return internalize(rt, root, object.key_from_string(rt, empty), reviver, parser.last_record);
}

//
// JSON.rawJSON(text): a frozen null-prototype object with [[IsRawJSON]] and one property,
// `rawJSON`, the text. The text must be one JSON primitive (a number, string, boolean or null)
// with no white space before or after it; JSON.stringify writes it as it is.
//
pub fn raw_json(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const text = try conversions.to_string(rt, argument(call, 0));
    const units = string.units_of(rt, text);
    const length = string.units_length(units);
    if (length == 0 or is_json_white_space(string.unit_at(units, 0)) or is_json_white_space(string.unit_at(units, length - 1))) {
        return errors.throw_syntax_error(rt, "Invalid value for JSON.rawJSON");
    }
    const first = string.unit_at(units, 0);
    if (first == '{' or first == '[') {
        return errors.throw_syntax_error(rt, "Invalid value for JSON.rawJSON");
    }
    var parser: Parser = .{
        .rt = rt,
        .units = units,
        .length = length,
        .position = 0,
        .buffer = .empty,
    };
    defer parser.buffer.deinit(runtime_state.system_allocator(rt));
    _ = try parse_value(&parser);
    if (parser.position < parser.length) {
        return errors.throw_syntax_error(rt, "Invalid value for JSON.rawJSON");
    }
    const made = object.allocate_object(rt, object_layout.Object, .raw_json, value_module.null_value);
    const result = object_layout.value_of_object(made);
    try object.create_data_property_or_throw(rt, result, define.key_of(rt, "rawJSON"), text);
    _ = try object.set_integrity_level(rt, result, true);
    return result;
}

//
// JSON.isRawJSON(value): whether the value is an object JSON.rawJSON made.
//
pub fn is_raw_json(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    return value_module.from_boolean(object_layout.is_class(argument(call, 0), .raw_json));
}

//
// Returns whether a unit is JSON white space: tab, line feed, carriage return or space.
//
pub fn is_json_white_space(unit: u16) bool {
    return unit == ' ' or unit == '\t' or unit == '\n' or unit == '\r';
}

//
// Throws the SyntaxError for the unit at the parser's position, or for the end of the text.
//
pub fn unexpected(parser: *Parser) Thrown {
    if (parser.position >= parser.length) {
        return errors.throw_syntax_error(parser.rt, "Unexpected end of JSON input");
    }
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(parser.rt));
    var digits: [24]u8 = undefined;
    const position = std.fmt.bufPrint(&digits, "{d}", .{parser.position}) catch unreachable;
    errors.append_text(parser.rt, &message, "Unexpected token in JSON at position ");
    errors.append_text(parser.rt, &message, position);
    return errors.throw_built(parser.rt, .syntax_error, &message);
}

//
// Returns the unit at the parser's position, or 0 past the end.
//
pub fn peek(parser: *const Parser) u16 {
    if (parser.position >= parser.length) {
        return 0;
    }
    return string.unit_at(parser.units, parser.position);
}

//
// Skips JSON white space: tab, line feed, carriage return and space.
//
pub fn skip_white_space(parser: *Parser) void {
    while (parser.position < parser.length) {
        const unit = peek(parser);
        if (unit != ' ' and unit != '\t' and unit != '\n' and unit != '\r') {
            return;
        }
        parser.position += 1;
    }
}

//
// Consumes an ASCII word such as "true", or throws.
//
pub fn expect_word(parser: *Parser, word: []const u8) Thrown!void {
    for (word) |letter| {
        if (peek(parser) != letter or parser.position >= parser.length) {
            return unexpected(parser);
        }
        parser.position += 1;
    }
}

//
// Parses one JSON value at the parser's position.
//
pub fn parse_value(parser: *Parser) Thrown!Value {
    const rt = parser.rt;
    try object.enter_native(rt);
    defer object.leave_native(rt);
    if (parser.position >= parser.length) {
        return unexpected(parser);
    }
    const unit = peek(parser);
    if (unit == '{') {
        return parse_object(parser);
    }
    if (unit == '[') {
        return parse_array(parser);
    }
    const start = parser.position;
    const value = try parse_primitive(parser, unit);
    if (parser.recording) {
        const source = string.substring(rt, parser.text, @intCast(start), @intCast(parser.position));
        parser.last_record = create_parse_record(rt, value, source, undefined_value, undefined_value);
    }
    return value;
}

//
// Parses a JSON string, number, boolean or null starting with `unit`.
//
pub fn parse_primitive(parser: *Parser, unit: u16) Thrown!Value {
    assert(unit != '{' and unit != '[');
    switch (unit) {
        '"' => {
            return parse_string(parser);
        },
        't' => {
            try expect_word(parser, "true");
            return value_module.true_value;
        },
        'f' => {
            try expect_word(parser, "false");
            return value_module.false_value;
        },
        'n' => {
            try expect_word(parser, "null");
            return value_module.null_value;
        },
        else => {
            return parse_number(parser);
        },
    }
}

//
// Parses a JSON object into an ordinary object, each member added with CreateDataProperty.
//
pub fn parse_object(parser: *Parser) Thrown!Value {
    const rt = parser.rt;
    const result = object.create_plain_object(rt);
    var entries = undefined_value;
    if (parser.recording) {
        entries = object.create_object(rt, value_module.null_value);
        parser.last_record = create_parse_record(rt, result, undefined_value, undefined_value, entries);
    }
    const record = parser.last_record;
    parser.position += 1;
    skip_white_space(parser);
    if (peek(parser) == '}' and parser.position < parser.length) {
        parser.position += 1;
        return result;
    }
    while (true) {
        skip_white_space(parser);
        if (peek(parser) != '"' or parser.position >= parser.length) {
            return unexpected(parser);
        }
        const name = try parse_string(parser);
        skip_white_space(parser);
        if (peek(parser) != ':' or parser.position >= parser.length) {
            return unexpected(parser);
        }
        parser.position += 1;
        skip_white_space(parser);
        const member = try parse_value(parser);
        try object.create_data_property_or_throw(rt, result, object.key_from_string(rt, name), member);
        if (parser.recording) {
            try object.create_data_property_or_throw(rt, entries, object.key_from_string(rt, name), parser.last_record);
            parser.last_record = record;
        }
        skip_white_space(parser);
        if (parser.position >= parser.length) {
            return unexpected(parser);
        }
        const unit = peek(parser);
        parser.position += 1;
        if (unit == '}') {
            return result;
        }
        if (unit != ',') {
            parser.position -= 1;
            return unexpected(parser);
        }
    }
}

//
// Parses a JSON array into an Array.
//
pub fn parse_array(parser: *Parser) Thrown!Value {
    const rt = parser.rt;
    const result = array.create_array(rt, 0);
    var elements = undefined_value;
    if (parser.recording) {
        elements = array.create_array(rt, 0);
        parser.last_record = create_parse_record(rt, result, undefined_value, elements, undefined_value);
    }
    const record = parser.last_record;
    parser.position += 1;
    skip_white_space(parser);
    if (peek(parser) == ']' and parser.position < parser.length) {
        parser.position += 1;
        return result;
    }
    while (true) {
        skip_white_space(parser);
        const element = try parse_value(parser);
        array.append(rt, result, element);
        if (parser.recording) {
            array.append(rt, elements, parser.last_record);
            parser.last_record = record;
        }
        skip_white_space(parser);
        if (parser.position >= parser.length) {
            return unexpected(parser);
        }
        const unit = peek(parser);
        parser.position += 1;
        if (unit == ']') {
            return result;
        }
        if (unit != ',') {
            parser.position -= 1;
            return unexpected(parser);
        }
    }
}

//
// Returns the value of a hexadecimal digit, or null.
//
pub fn hex_value(unit: u16) ?u16 {
    if (unit >= '0' and unit <= '9') {
        return unit - '0';
    }
    if (unit >= 'a' and unit <= 'f') {
        return unit - 'a' + 10;
    }
    if (unit >= 'A' and unit <= 'F') {
        return unit - 'A' + 10;
    }
    return null;
}

//
// Parses a JSON string: no unescaped controls below U+0020, and the escapes JSON allows.
//
pub fn parse_string(parser: *Parser) Thrown!Value {
    const rt = parser.rt;
    const gpa = runtime_state.system_allocator(rt);
    parser.buffer.clearRetainingCapacity();
    parser.position += 1;
    while (true) {
        if (parser.position >= parser.length) {
            return unexpected(parser);
        }
        const unit = peek(parser);
        if (unit == '"') {
            parser.position += 1;
            return string.string_from_utf16(rt, parser.buffer.items);
        }
        if (unit < 0x20) {
            return unexpected(parser);
        }
        parser.position += 1;
        var decoded = unit;
        if (unit == '\\') {
            if (parser.position >= parser.length) {
                return unexpected(parser);
            }
            const escape = peek(parser);
            parser.position += 1;
            switch (escape) {
                '"', '\\', '/' => {
                    decoded = escape;
                },
                'b' => {
                    decoded = 0x08;
                },
                'f' => {
                    decoded = 0x0C;
                },
                'n' => {
                    decoded = '\n';
                },
                'r' => {
                    decoded = '\r';
                },
                't' => {
                    decoded = '\t';
                },
                'u' => {
                    decoded = 0;
                    for (0..4) |_| {
                        const digit = hex_value(peek(parser));
                        if (digit == null or parser.position >= parser.length) {
                            return unexpected(parser);
                        }
                        decoded = decoded * 16 + digit.?;
                        parser.position += 1;
                    }
                },
                else => {
                    parser.position -= 1;
                    return unexpected(parser);
                },
            }
        }
        parser.buffer.append(gpa, decoded) catch {
            out_of_memory(rt);
        };
    }
}

//
// Returns whether a unit is an ASCII digit.
//
pub fn is_digit(unit: u16) bool {
    return unit >= '0' and unit <= '9';
}

//
// Consumes one or more digits, or throws.
//
pub fn expect_digits(parser: *Parser) Thrown!void {
    if (!is_digit(peek(parser)) or parser.position >= parser.length) {
        return unexpected(parser);
    }
    while (parser.position < parser.length and is_digit(peek(parser))) {
        parser.position += 1;
    }
}

//
// Parses a JSON number: an optional minus, an integer without leading zeros, an optional
// fraction and an optional exponent, rounded to the nearest double.
//
pub fn parse_number(parser: *Parser) Thrown!Value {
    const start = parser.position;
    if (peek(parser) == '-') {
        parser.position += 1;
    }
    if (peek(parser) == '0' and parser.position < parser.length) {
        parser.position += 1;
    } else {
        try expect_digits(parser);
    }
    if (peek(parser) == '.' and parser.position < parser.length) {
        parser.position += 1;
        try expect_digits(parser);
    }
    if ((peek(parser) == 'e' or peek(parser) == 'E') and parser.position < parser.length) {
        parser.position += 1;
        if (peek(parser) == '+' or peek(parser) == '-') {
            parser.position += 1;
        }
        try expect_digits(parser);
    }
    const gpa = runtime_state.system_allocator(parser.rt);
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(gpa);
    for (start..parser.position) |index| {
        bytes.append(gpa, @intCast(string.unit_at(parser.units, index))) catch {
            out_of_memory(parser.rt);
        };
    }
    const number = std.fmt.parseFloat(f64, bytes.items) catch unreachable;
    return value_module.from_number(number);
}

//
// InternalizeJSONProperty(holder, name, reviver, parseRecord): revives the children of the value
// first, then calls the reviver with the holder as `this` and a context object. When the value is
// still the one parsed, the context of a primitive has its source text, and each child gets its
// own parse record; a value the reviver replaced gets none. `record` is undefined for none.
//
pub fn internalize(rt: *Runtime, holder: Value, name: Value, reviver: Value, record: Value) Thrown!Value {
    assert(object.is_callable(reviver));
    assert(record == undefined_value or value_module.is_object(record));
    try object.enter_native(rt);
    defer object.leave_native(rt);
    const current = try object.get_property(rt, holder, name);
    const context = object.create_plain_object(rt);
    var elements = undefined_value;
    var entries = undefined_value;
    if (record != undefined_value and conversions.same_value(rt, record_part(rt, record, parse_record.value), current)) {
        if (!value_module.is_object(current)) {
            const source = record_part(rt, record, parse_record.source);
            try object.create_data_property_or_throw(rt, context, define.key_of(rt, "source"), source);
        }
        elements = record_part(rt, record, parse_record.elements);
        entries = record_part(rt, record, parse_record.entries);
    }
    if (value_module.is_object(current)) {
        if (try object.is_array_or_throw(rt, current)) {
            const length = try conversions.length_of_array_like(rt, current);
            var element_count: f64 = 0;
            if (elements != undefined_value) {
                element_count = @floatFromInt(array.length_of(elements));
            }
            var index: f64 = 0;
            while (index < length) : (index += 1) {
                const key = object.key_from_number(rt, index);
                var element_record = undefined_value;
                if (index < element_count) {
                    element_record = element_record_at(rt, elements, index);
                }
                try internalize_element(rt, current, key, reviver, element_record);
            }
        } else {
            const keys = try object.own_property_keys(rt, current);
            const listed = try enumerable_string_keys(rt, current, object.keys_of(keys));
            defer runtime_state.system_allocator(rt).free(listed);
            for (object.keys_of(keys), listed) |key, enumerable| {
                if (enumerable) {
                    var entry_record = undefined_value;
                    if (entries != undefined_value) {
                        entry_record = try object.get_property(rt, entries, key);
                    }
                    try internalize_element(rt, current, key, reviver, entry_record);
                }
            }
        }
    }
    const arguments = [_]Value{ object.key_to_value(rt, name), current, context };
    return function.call(rt, reviver, holder, &arguments);
}

//
// Revives one property of an object or array: deletes it when the reviver returned undefined,
// otherwise sets it with CreateDataProperty.
//
pub fn internalize_element(rt: *Runtime, target: Value, key: Value, reviver: Value, record: Value) Thrown!void {
    const revived = try internalize(rt, target, key, reviver, record);
    if (revived == undefined_value) {
        _ = try object.delete(rt, target, key);
    } else {
        _ = try object.create_data_property(rt, target, key, revived);
    }
}

//
// EnumerableOwnProperties(target, key) on keys read from it: marks each string key that is an
// own enumerable property now, before any reviver, getter or replacer runs, so one that is
// deleted later is still visited. The caller frees the marks.
//
pub fn enumerable_string_keys(rt: *Runtime, target: Value, keys: []const Value) Thrown![]bool {
    std.debug.assert(value_module.is_object(target));
    const marks = runtime_state.system_allocator(rt).alloc(bool, keys.len) catch {
        out_of_memory(rt);
    };
    errdefer runtime_state.system_allocator(rt).free(marks);
    for (keys, marks) |key, *mark| {
        mark.* = !value_module.is_symbol(key) and try is_enumerable_own(rt, target, key);
    }
    std.debug.assert(marks.len == keys.len);
    return marks;
}

//
// Returns whether an object has an own enumerable property with the key.
//
pub fn is_enumerable_own(rt: *Runtime, target: Value, key: Value) Thrown!bool {
    var descriptor: PropertyDescriptor = .{};
    if (!try object.get_own_property(rt, target, key, &descriptor)) {
        return false;
    }
    return descriptor.fields & descriptor_field.enumerable != 0;
}

//
// The state of one JSON.stringify call (ECMA-262's JSON Serialization Record).
//
pub const Serializer = struct {
    rt: *Runtime,

    //
    // The replacer function, or undefined.
    //
    replacer: Value,

    //
    // The property list from an array replacer (an Array of keys), or undefined.
    //
    property_list: Value,

    //
    // The objects being serialized, to find cycles.
    //
    stack: std.ArrayList(Value),

    //
    // The indent of each level, at most ten units.
    //
    gap: std.ArrayList(u16),

    //
    // The current indent.
    //
    indent: std.ArrayList(u16),

    //
    // The text written so far.
    //
    output: std.ArrayList(u16),
};

//
// JSON.stringify(value, replacer, space).
//
pub fn stringify(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const gpa = runtime_state.system_allocator(rt);
    var serializer: Serializer = .{
        .rt = rt,
        .replacer = undefined_value,
        .property_list = undefined_value,
        .stack = .empty,
        .gap = .empty,
        .indent = .empty,
        .output = .empty,
    };
    defer {
        serializer.stack.deinit(gpa);
        serializer.gap.deinit(gpa);
        serializer.indent.deinit(gpa);
        serializer.output.deinit(gpa);
    }
    runtime_state.root_values(rt, &serializer.stack.items);
    defer runtime_state.unroot_values(rt, &serializer.stack.items);
    const replacer = argument(call, 1);
    if (object.is_callable(replacer)) {
        serializer.replacer = replacer;
    } else if (try object.is_array_or_throw(rt, replacer)) {
        serializer.property_list = try property_list_of(rt, replacer);
    }
    try read_gap(&serializer, argument(call, 2));
    const wrapper = object.create_plain_object(rt);
    const empty = object.key_from_string(rt, string.string_from_latin1(rt, ""));
    try object.create_data_property_or_throw(rt, wrapper, empty, argument(call, 0));
    if (!try serialize_property(&serializer, empty, wrapper)) {
        return undefined_value;
    }
    return string.string_from_utf16(rt, serializer.output.items);
}

//
// Builds the property list of an array replacer: strings, numbers and String or Number objects,
// each as a key, once.
//
pub fn property_list_of(rt: *Runtime, replacer: Value) Thrown!Value {
    // The list is the serializer's own and never reaches the program, so it needs no
    // Array.prototype (array.create_internal_array).
    const list = array.create_internal_array(rt);
    const length = try conversions.length_of_array_like(rt, replacer);
    var index: f64 = 0;
    while (index < length) : (index += 1) {
        const element = try object.get_property(rt, replacer, object.key_from_number(rt, index));
        var item = undefined_value;
        if (value_module.is_string(element)) {
            item = element;
        } else if (value_module.is_number(element)) {
            item = try conversions.to_string(rt, element);
        } else if (object_layout.is_class(element, .string_wrapper) or
            object_layout.is_class(element, .number_wrapper))
        {
            item = try conversions.to_string(rt, element);
        }
        if (item == undefined_value) {
            continue;
        }
        const key = object.key_from_string(rt, item);
        var seen = false;
        for (array.dense_elements_of(list)) |existing| {
            if (existing == key) {
                seen = true;
            }
        }
        if (!seen) {
            array.append(rt, list, key);
        }
    }
    return list;
}

//
// Reads the space argument into the gap: up to ten spaces for a number, the first ten units of
// a string.
//
pub fn read_gap(serializer: *Serializer, argument_space: Value) Thrown!void {
    const rt = serializer.rt;
    const gpa = runtime_state.system_allocator(rt);
    var space = argument_space;
    if (object_layout.is_class(space, .number_wrapper)) {
        space = value_module.from_number(try conversions.to_number(rt, space));
    } else if (object_layout.is_class(space, .string_wrapper)) {
        space = try conversions.to_string(rt, space);
    }
    if (value_module.is_number(space)) {
        const count = @min(10, conversions.integer_or_infinity(value_module.to_number_unchecked(space)));
        var written: f64 = 0;
        while (written < count) : (written += 1) {
            serializer.gap.append(gpa, ' ') catch {
                out_of_memory(rt);
            };
        }
    } else if (value_module.is_string(space)) {
        const units = string.units_of(rt, space);
        const length = @min(10, string.units_length(units));
        for (0..length) |index| {
            serializer.gap.append(gpa, string.unit_at(units, index)) catch {
                out_of_memory(rt);
            };
        }
    }
}

//
// Appends ASCII text to the output.
//
pub fn write_ascii(serializer: *Serializer, text: []const u8) void {
    const gpa = runtime_state.system_allocator(serializer.rt);
    for (text) |byte| {
        serializer.output.append(gpa, byte) catch {
            out_of_memory(serializer.rt);
        };
    }
}

//
// Appends units to the output.
//
pub fn write_units(serializer: *Serializer, units: []const u16) void {
    const gpa = runtime_state.system_allocator(serializer.rt);
    serializer.output.appendSlice(gpa, units) catch {
        out_of_memory(serializer.rt);
    };
}

//
// SerializeJSONProperty(state, key, holder): writes the value of holder[key] and returns true,
// or writes nothing and returns false when the value has no JSON form.
//
pub fn serialize_property(serializer: *Serializer, key: Value, holder: Value) Thrown!bool {
    const rt = serializer.rt;
    var value = try object.get_property(rt, holder, key);
    if (value_module.is_object(value) or value_module.is_bigint(value)) {
        const to_json = try conversions.get_value_property(rt, value, define.key_of(rt, "toJSON"));
        if (object.is_callable(to_json)) {
            const arguments = [_]Value{object.key_to_value(rt, key)};
            value = try function.call(rt, to_json, value, &arguments);
        }
    }
    if (serializer.replacer != undefined_value) {
        const arguments = [_]Value{ object.key_to_value(rt, key), value };
        value = try function.call(rt, serializer.replacer, holder, &arguments);
    }
    if (value_module.is_object(value)) {
        switch (object_layout.class_of(value)) {
            .number_wrapper => {
                value = value_module.from_number(try conversions.to_number(rt, value));
            },
            .string_wrapper => {
                value = try conversions.to_string(rt, value);
            },
            .boolean_wrapper, .bigint_wrapper => {
                value = object_layout.layout_of(object_layout.WrapperObject, value).primitive;
            },
            .raw_json => {
                // The object is frozen, so rawJSON is still the string JSON.rawJSON checked.
                const raw = try object.get_property(rt, value, define.key_of(rt, "rawJSON"));
                const units = string.units_of(rt, raw);
                for (0..string.units_length(units)) |index| {
                    write_units(serializer, &.{string.unit_at(units, index)});
                }
                return true;
            },
            else => {},
        }
    }
    if (value == value_module.null_value) {
        write_ascii(serializer, "null");
        return true;
    }
    if (value == value_module.true_value) {
        write_ascii(serializer, "true");
        return true;
    }
    if (value == value_module.false_value) {
        write_ascii(serializer, "false");
        return true;
    }
    if (value_module.is_string(value)) {
        quote(serializer, value);
        return true;
    }
    if (value_module.is_number(value)) {
        const number = value_module.to_number_unchecked(value);
        if (std.math.isFinite(number)) {
            var buffer: [number_format.decimal_buffer_length]u8 = undefined;
            write_ascii(serializer, number_format.format_number(&buffer, number));
        } else {
            write_ascii(serializer, "null");
        }
        return true;
    }
    if (value_module.is_bigint(value)) {
        return errors.throw_type_error(rt, "Do not know how to serialize a BigInt");
    }
    if (value_module.is_object(value) and !object.is_callable(value)) {
        try object.enter_native(rt);
        defer object.leave_native(rt);
        try push_stack(serializer, value);
        defer _ = serializer.stack.pop();
        if (try object.is_array_or_throw(serializer.rt, value)) {
            try serialize_array(serializer, value);
        } else {
            try serialize_object(serializer, value);
        }
        return true;
    }
    return false;
}

//
// Adds an object to the stack of objects being serialized, throwing a TypeError on a cycle.
//
pub fn push_stack(serializer: *Serializer, value: Value) Thrown!void {
    for (serializer.stack.items) |entry| {
        if (entry == value) {
            return errors.throw_type_error(serializer.rt, "Converting circular structure to JSON");
        }
    }
    serializer.stack.append(runtime_state.system_allocator(serializer.rt), value) catch {
        out_of_memory(serializer.rt);
    };
}

//
// QuoteJSONString: the string in double quotes, with the escapes JSON needs and lone
// surrogates written as \u escapes.
//
pub fn quote(serializer: *Serializer, text: Value) void {
    const units = string.units_of(serializer.rt, text);
    const length = string.units_length(units);
    write_ascii(serializer, "\"");
    var index: usize = 0;
    while (index < length) : (index += 1) {
        const unit = string.unit_at(units, index);
        switch (unit) {
            0x08 => write_ascii(serializer, "\\b"),
            '\t' => write_ascii(serializer, "\\t"),
            '\n' => write_ascii(serializer, "\\n"),
            0x0C => write_ascii(serializer, "\\f"),
            '\r' => write_ascii(serializer, "\\r"),
            '"' => write_ascii(serializer, "\\\""),
            '\\' => write_ascii(serializer, "\\\\"),
            else => {
                if (unit < 0x20) {
                    write_unicode_escape(serializer, unit);
                } else if (unit >= 0xD800 and unit <= 0xDBFF and index + 1 < length and
                    string.unit_at(units, index + 1) >= 0xDC00 and string.unit_at(units, index + 1) <= 0xDFFF)
                {
                    write_units(serializer, &.{ unit, string.unit_at(units, index + 1) });
                    index += 1;
                } else if (unit >= 0xD800 and unit <= 0xDFFF) {
                    write_unicode_escape(serializer, unit);
                } else {
                    write_units(serializer, &.{unit});
                }
            },
        }
    }
    write_ascii(serializer, "\"");
}

//
// Writes a \uXXXX escape with lowercase hexadecimal digits.
//
pub fn write_unicode_escape(serializer: *Serializer, unit: u16) void {
    var buffer: [6]u8 = undefined;
    const text = std.fmt.bufPrint(&buffer, "\\u{x:0>4}", .{unit}) catch unreachable;
    write_ascii(serializer, text);
}

//
// Writes the line break and indent before a member when there is a gap.
//
pub fn write_break(serializer: *Serializer, indent: []const u16) void {
    write_ascii(serializer, "\n");
    write_units(serializer, indent);
}

//
// SerializeJSONObject: the members whose values have a JSON form, from the property list or the
// object's own enumerable string keys.
//
pub fn serialize_object(serializer: *Serializer, value: Value) Thrown!void {
    const rt = serializer.rt;
    const gpa = runtime_state.system_allocator(rt);
    const stepback = serializer.indent.items.len;
    serializer.indent.appendSlice(gpa, serializer.gap.items) catch {
        out_of_memory(rt);
    };
    defer serializer.indent.shrinkRetainingCapacity(stepback);
    var keys: []const Value = &.{};
    var key_list: object.KeyList = .{ .cell = 0, .count = 0 };
    var listed: []bool = &.{};
    defer gpa.free(listed);
    if (serializer.property_list != undefined_value) {
        keys = array.dense_elements_of(serializer.property_list);
    } else {
        key_list = try object.own_property_keys(rt, value);
        keys = object.keys_of(key_list);
        listed = try enumerable_string_keys(rt, value, keys);
    }
    write_ascii(serializer, "{");
    var members: usize = 0;
    for (keys, 0..) |key, position| {
        if (serializer.property_list == undefined_value and !listed[position]) {
            continue;
        }
        const mark = serializer.output.items.len;
        if (members > 0) {
            write_ascii(serializer, ",");
        }
        if (serializer.gap.items.len > 0) {
            write_break(serializer, serializer.indent.items);
        }
        quote(serializer, object.key_to_value(rt, key));
        write_ascii(serializer, ":");
        if (serializer.gap.items.len > 0) {
            write_ascii(serializer, " ");
        }
        if (try serialize_property(serializer, key, value)) {
            members += 1;
        } else {
            serializer.output.shrinkRetainingCapacity(mark);
        }
    }
    if (members > 0 and serializer.gap.items.len > 0) {
        write_break(serializer, serializer.indent.items[0..stepback]);
    }
    write_ascii(serializer, "}");
}

//
// SerializeJSONArray: every element, with null for elements that have no JSON form.
//
pub fn serialize_array(serializer: *Serializer, value: Value) Thrown!void {
    const rt = serializer.rt;
    const gpa = runtime_state.system_allocator(rt);
    const stepback = serializer.indent.items.len;
    serializer.indent.appendSlice(gpa, serializer.gap.items) catch {
        out_of_memory(rt);
    };
    defer serializer.indent.shrinkRetainingCapacity(stepback);
    const length = try conversions.length_of_array_like(rt, value);
    write_ascii(serializer, "[");
    var index: f64 = 0;
    while (index < length) : (index += 1) {
        if (index > 0) {
            write_ascii(serializer, ",");
        }
        if (serializer.gap.items.len > 0) {
            write_break(serializer, serializer.indent.items);
        }
        if (!try serialize_property(serializer, object.key_from_number(rt, index), value)) {
            write_ascii(serializer, "null");
        }
    }
    if (length > 0 and serializer.gap.items.len > 0) {
        write_break(serializer, serializer.indent.items[0..stepback]);
    }
    write_ascii(serializer, "]");
}

test {
    _ = @import("json.test.zig");
}
