//
// Implements node:module's SourceMap class, node's lib/internal/source_map/source_map.js from
// v26.15.0 rewritten in Zig: a source map payload's mappings decoded from their base64 VLQ
// text, sorted by generated position, and looked up by findEntry and findOrigin. Property
// reads, comparisons and arithmetic go through the runtime's JavaScript operations, so a
// payload of any shape gives node's results and errors.
//

const std = @import("std");
const array = @import("../array.zig");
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
const symbol = @import("../symbol.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const NativeCall = define.NativeCall;
const attribute = property_table.attribute;
const undefined_value = value_module.undefined_value;
const argument = define.argument;

//
// Makes the SourceMap class: its constructor and a prototype holding the payload and
// lineLengths accessors, findEntry and findOrigin, and the accessor under the module's
// kMappings symbol, in node's order. `validate_object` is node:internal/errors'
// validateObject, which the payload is checked with. The instances' private fields are
// kept in a WeakMap in the class's shared state, and the Array and String methods node's
// module captured as primordials are captured here too.
//
pub fn make_source_map_class(rt: *Runtime, validate_object: Value) Thrown!Value {
    const state = node_shared.make_state(rt);
    node_shared.state_set(rt, state, "instances", try node_shared.make_weak_map(rt));
    node_shared.state_set(rt, state, "validateObject", validate_object);
    const array_prototype = try node_shared.property(rt, try node_shared.read_global(rt, "Array"), "prototype");
    node_shared.state_set(rt, state, "slice", try node_shared.property(rt, array_prototype, "slice"));
    node_shared.state_set(rt, state, "sort", try node_shared.property(rt, array_prototype, "sort"));
    const string_prototype = try node_shared.property(rt, try node_shared.read_global(rt, "String"), "prototype");
    node_shared.state_set(rt, state, "charAt", try node_shared.property(rt, string_prototype, "charAt"));
    const compare = node_shared.make_plain_function(rt, compare_entries, "compareSourceMapEntry", 2, state);
    node_shared.state_set(rt, state, "compare", compare);
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    const prototype = object.create_object(rt, object_prototype);
    const constructor = node_shared.create_class(rt, construct, "SourceMap", 1, prototype, 0, state);
    node_shared.define_accessor_on(rt, prototype, "payload", payload_getter, null, state, false);
    node_shared.define_accessor_on(rt, prototype, "lineLengths", line_lengths_getter, null, state, false);
    node_shared.define_kept_method(rt, prototype, "findEntry", find_entry, 2, state, false, @src());
    node_shared.define_kept_method(rt, prototype, "findOrigin", find_origin, 2, state, false, @src());
    const mappings_symbol = symbol.create_symbol(rt, node_shared.text_value(rt, "kMappings"));
    const getter = define.create_function(
        rt,
        mappings_getter,
        define.accessor_name(rt, mappings_symbol, "get "),
        0,
    );
    define.slots_of(getter)[0] = state;
    object.define_accessor_with_attributes(
        rt,
        prototype,
        mappings_symbol,
        getter,
        undefined_value,
        attribute.configurable,
    );
    assert(value_module.is_object(constructor));
    return constructor;
}

//
// new SourceMap(payload, { lineLengths } = { __proto__: null }): clones the payload as
// cloneSourceMapV3 does, decodes its mappings, of each section in turn where it has
// sections, sorts them by generated line and column, and keeps lineLengths when it is a
// non-empty array.
//
pub fn construct(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "SourceMap");
    const state = node_shared.state_of(call);
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    const prototype = try node_shared.prototype_from_new_target(rt, call, object_prototype);
    const made = object.create_object(rt, prototype);
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "payload", undefined_value);
    const mappings = array.create_array(rt, 0);
    node_shared.state_set(rt, held, "mappings", mappings);
    node_shared.state_set(rt, held, "lineLengths", undefined_value);
    const instances = try node_shared.state_get(rt, state, "instances");
    _ = try node_shared.call_weak_map(rt, instances, "set", &.{ made, held });
    const options = argument(call, 1);
    var line_lengths: Value = undefined_value;
    if (options == value_module.null_value) {
        return errors.throw_type_error(
            rt,
            "Cannot destructure property 'lineLengths' of '(intermediate value)" ++
                "(intermediate value)(intermediate value)' as it is null.",
        );
    }
    if (options != undefined_value) {
        line_lengths = try read(rt, options, "lineLengths");
    }
    const payload = try clone_payload(rt, state, argument(call, 0));
    node_shared.state_set(rt, held, "payload", payload);
    const sections = try read(rt, payload, "sections");
    if (conversions.to_boolean(sections)) {
        var index: f64 = 0;
        while (true) : (index += 1) {
            const count = try read(rt, sections, "length");
            if (!try operators.compare(rt, .less, value_module.from_number(index), count)) {
                break;
            }
            const section = try read_index(rt, sections, index);
            const map = try read(rt, section, "map");
            const offset = try read(rt, section, "offset");
            const line = try read(rt, offset, "line");
            const column = try read(rt, try read(rt, section, "offset"), "column");
            try parse_map(rt, state, mappings, map, line, column);
        }
    } else {
        try parse_map(rt, state, mappings, payload, value_module.from_number(0), value_module.from_number(0));
    }
    const sort = try node_shared.state_get(rt, state, "sort");
    const compare = try node_shared.state_get(rt, state, "compare");
    _ = try function.call(rt, sort, mappings, &.{compare});
    if (object.is_array(line_lengths)) {
        if (conversions.to_boolean(try read(rt, line_lengths, "length"))) {
            node_shared.state_set(rt, held, "lineLengths", line_lengths);
        }
    }
    return made;
}

//
// Reads property `name` of `target` as JavaScript's `target.name` does, with V8's error for
// undefined and null.
//
pub fn read(rt: *Runtime, target: Value, name: []const u8) Thrown!Value {
    return conversions.get_value_property(rt, target, define.key_of(rt, name));
}

//
// Reads element `index` of `target` as JavaScript's `target[index]` does.
//
pub fn read_index(rt: *Runtime, target: Value, index: f64) Thrown!Value {
    const key = try conversions.to_property_key(rt, value_module.from_number(index));
    return conversions.get_value_property(rt, target, key);
}

//
// cloneSourceMapV3: validates the payload as an object and gives a shallow copy of its own
// enumerable properties with each array property copied through Array.prototype.slice.
//
pub fn clone_payload(rt: *Runtime, state: Value, payload: Value) Thrown!Value {
    const validate = try node_shared.state_get(rt, state, "validateObject");
    _ = try function.call(rt, validate, undefined_value, &.{ payload, node_shared.text_value(rt, "payload") });
    const copy = object.create_plain_object(rt);
    const keys = try object.own_property_keys(rt, payload);
    for (object.keys_of(keys)) |key| {
        var descriptor: object.PropertyDescriptor = .{};
        if (!try object.get_own_property(rt, payload, key, &descriptor)) {
            continue;
        }
        if (descriptor.fields & object.descriptor_field.enumerable == 0) {
            continue;
        }
        const value = try object.get(rt, payload, key, payload);
        try object.create_data_property_or_throw(rt, copy, key, value);
    }
    const slice = try node_shared.state_get(rt, state, "slice");
    const copied_keys = try object.own_property_keys(rt, copy);
    for (object.keys_of(copied_keys)) |key| {
        if (!value_module.is_string(key)) {
            continue;
        }
        const value = try object.get(rt, copy, key, copy);
        if (object.is_array(value)) {
            try object.set_property(rt, copy, key, try function.call(rt, slice, value, &.{}));
        }
    }
    return copy;
}

//
// StringCharIterator over `text`: next and peek give String.prototype.charAt of the
// position, and has_next compares the position with the text's length, as node's class
// reads them, so a mappings value that is no string is converted, or refused, as there.
//
pub const CharIterator = struct {
    text: Value,
    position: f64 = 0,
    char_at: Value,

    pub fn peek(self: *const CharIterator, rt: *Runtime) Thrown!Value {
        if (value_module.is_string(self.text)) {
            return char_of(rt, self.text, self.position);
        }
        return function.call(rt, self.char_at, self.text, &.{value_module.from_number(self.position)});
    }

    pub fn next(self: *CharIterator, rt: *Runtime) Thrown!Value {
        const result = try self.peek(rt);
        self.position += 1;
        return result;
    }

    pub fn has_next(self: *const CharIterator, rt: *Runtime) Thrown!bool {
        const length = try read(rt, self.text, "length");
        return operators.compare(rt, .less, value_module.from_number(self.position), length);
    }
};

//
// String.prototype.charAt of a string at a whole position: its one code unit there, or the
// empty string past its end.
//
pub fn char_of(rt: *Runtime, text: Value, position: f64) Value {
    assert(value_module.is_string(text));
    const length: f64 = @floatFromInt(string.length_of(text));
    if (position < 0 or position >= length) {
        return string.string_from_latin1(rt, "");
    }
    const units = string.units_of(rt, text);
    const unit = string.unit_at(units, @intFromFloat(position));
    if (unit < 0x100) {
        const byte = [1]u8{@intCast(unit)};
        return string.string_from_latin1(rt, &byte);
    }
    var buffer: [4]u8 = undefined;
    const size = std.unicode.wtf8Encode(unit, &buffer) catch unreachable;
    return string.string_from_wtf8(rt, buffer[0..size]);
}

//
// The base64 digit a one-character string stands for, or null where it stands for none, as
// node's base64Map gives undefined.
//
pub fn base64_digit(rt: *Runtime, character: Value) ?u8 {
    if (!value_module.is_string(character) or string.length_of(character) != 1) {
        return null;
    }
    const unit = string.unit_at(string.units_of(rt, character), 0);
    return switch (unit) {
        'A'...'Z' => @intCast(unit - 'A'),
        'a'...'z' => @intCast(unit - 'a' + 26),
        '0'...'9' => @intCast(unit - '0' + 52),
        '+' => 62,
        '/' => 63,
        else => null,
    };
}

//
// ToInt32 of a number, as JavaScript's bitwise operators take their operands.
//
pub fn to_int32(number: f64) i32 {
    if (std.math.isNan(number) or std.math.isInf(number)) {
        return 0;
    }
    const truncated = @trunc(number);
    const modulo = @mod(truncated, 4294967296.0);
    const unsigned: u32 = @intFromFloat(modulo);
    return @bitCast(unsigned);
}

//
// decodeVLQ: one base64 VLQ number from the iterator, with JavaScript's 32-bit arithmetic:
// a character that is no base64 digit counts as zero and ends the number.
//
pub fn decode_vlq(rt: *Runtime, iterator: *CharIterator) Thrown!f64 {
    var result: f64 = 0;
    var shift: u32 = 0;
    while (true) {
        const digit: i32 = base64_digit(rt, try iterator.next(rt)) orelse 0;
        const part: i32 = (digit & 31) << @intCast(shift & 31);
        result += @floatFromInt(part);
        shift += 5;
        if (digit & 32 == 0) {
            break;
        }
    }
    const negative = to_int32(result) & 1;
    const unsigned: u32 = @bitCast(to_int32(result));
    const halved: f64 = @floatFromInt(unsigned >> 1);
    if (negative == 0) {
        return halved;
    }
    const negated = to_int32(-halved);
    return @floatFromInt(negated | std.math.minInt(i32));
}

//
// Whether a character is one of the mapping separators, a comma or a semicolon.
//
pub fn is_separator(rt: *Runtime, character: Value) bool {
    if (!value_module.is_string(character) or string.length_of(character) != 1) {
        return false;
    }
    const unit = string.unit_at(string.units_of(rt, character), 0);
    return unit == ',' or unit == ';';
}

//
// #parseMap: decodes `map`'s mappings into `mappings`, starting at generated line
// `start_line` and column `start_column`, each entry [line, column] or [line, column,
// source, original line, original column, name], reading map.sources, sourcesContent and
// names as node does.
//
pub fn parse_map(
    rt: *Runtime,
    state: Value,
    mappings: Value,
    map: Value,
    start_line: Value,
    start_column: Value,
) Thrown!void {
    var line = start_line;
    var column = start_column;
    var source_index: f64 = 0;
    var source_line: f64 = 0;
    var source_column: f64 = 0;
    var name_index: f64 = 0;
    const sources = array.create_array(rt, 0);
    var index: f64 = 0;
    while (true) : (index += 1) {
        const count = try read(rt, try read(rt, map, "sources"), "length");
        if (!try operators.compare(rt, .less, value_module.from_number(index), count)) {
            break;
        }
        const url = try read_index(rt, try read(rt, map, "sources"), index);
        _ = try conversions.to_property_key(rt, url);
        array.append(rt, sources, url);
        _ = try conversions.to_property_key(rt, url);
        const contents = try read(rt, map, "sourcesContent");
        if (!value_module.is_nullish(contents)) {
            if (conversions.to_boolean(try read_index(rt, contents, index))) {
                _ = try conversions.to_property_key(rt, url);
                _ = try read_index(rt, try read(rt, map, "sourcesContent"), index);
            }
        }
    }
    const char_at = try node_shared.state_get(rt, state, "charAt");
    var iterator: CharIterator = .{ .text = try read(rt, map, "mappings"), .char_at = char_at };
    var source_url = try source_at(rt, sources, source_index);
    while (true) {
        if (try is_character(rt, try iterator.peek(rt), ',')) {
            _ = try iterator.next(rt);
        } else {
            while (try is_character(rt, try iterator.peek(rt), ';')) {
                line = try operators.add(rt, line, value_module.from_number(1));
                column = value_module.from_number(0);
                _ = try iterator.next(rt);
            }
            if (!try iterator.has_next(rt)) {
                break;
            }
        }
        column = try operators.add(rt, column, value_module.from_number(try decode_vlq(rt, &iterator)));
        if (is_separator(rt, try iterator.peek(rt))) {
            const entry = array.create_array(rt, 2);
            array.append(rt, entry, line);
            array.append(rt, entry, column);
            array.append(rt, mappings, entry);
            continue;
        }
        const source_delta = try decode_vlq(rt, &iterator);
        if (source_delta != 0) {
            source_index += source_delta;
            source_url = try source_at(rt, sources, source_index);
        }
        source_line += try decode_vlq(rt, &iterator);
        source_column += try decode_vlq(rt, &iterator);
        var name: Value = undefined_value;
        if (!is_separator(rt, try iterator.peek(rt))) {
            name_index += try decode_vlq(rt, &iterator);
            const names = try read(rt, map, "names");
            if (!value_module.is_nullish(names)) {
                name = try read_index(rt, names, name_index);
            }
        }
        const entry = array.create_array(rt, 6);
        array.append(rt, entry, line);
        array.append(rt, entry, column);
        array.append(rt, entry, source_url);
        array.append(rt, entry, value_module.from_number(source_line));
        array.append(rt, entry, value_module.from_number(source_column));
        array.append(rt, entry, name);
        array.append(rt, mappings, entry);
    }
}

//
// Whether `value` is the one-character string `character`, as `char === ','` tests it.
//
pub fn is_character(rt: *Runtime, value: Value, character: u8) Thrown!bool {
    if (!value_module.is_string(value) or string.length_of(value) != 1) {
        return false;
    }
    return string.unit_at(string.units_of(rt, value), 0) == character;
}

//
// The source URL at `index` of the sources list, or undefined past its ends, as reading
// sources[index] gives.
//
pub fn source_at(rt: *Runtime, sources: Value, index: f64) Thrown!Value {
    return read_index(rt, sources, index);
}

//
// compareSourceMapEntry: orders two entries by generated line, then generated column, as
// the difference of the numbers.
//
pub fn compare_entries(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const first = argument(call, 0);
    const second = argument(call, 1);
    const first_line = try read_index(rt, first, 0);
    const first_column = try read_index(rt, first, 1);
    const second_line = try read_index(rt, second, 0);
    const second_column = try read_index(rt, second, 1);
    if (!operators.strictly_equal(rt, first_line, second_line)) {
        return operators.numeric(rt, .subtract, first_line, second_line);
    }
    return operators.numeric(rt, .subtract, first_column, second_column);
}

//
// The private fields of `this`, or V8's TypeError for a private member `field` read from
// an object the class did not make.
//
pub fn fields_of(rt: *Runtime, call: *const NativeCall, field: []const u8) Thrown!Value {
    const state = node_shared.state_of(call);
    if (value_module.is_object(call.this)) {
        const instances = try node_shared.state_get(rt, state, "instances");
        const held = try node_shared.call_weak_map(rt, instances, "get", &.{call.this});
        if (held != undefined_value) {
            return held;
        }
    }
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, "Cannot read private member #");
    errors.append_text(rt, &message, field);
    errors.append_text(rt, &message, " from an object whose class did not declare it");
    return errors.throw_built(rt, .type_error, &message);
}

//
// The payload getter: a fresh clone of the kept payload.
//
pub fn payload_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = try fields_of(rt, call, "payload");
    const state = node_shared.state_of(call);
    return clone_payload(rt, state, try node_shared.state_get(rt, held, "payload"));
}

//
// The lineLengths getter: a copy of the kept line lengths, or undefined when none were kept.
//
pub fn line_lengths_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = try fields_of(rt, call, "lineLengths");
    const line_lengths = try node_shared.state_get(rt, held, "lineLengths");
    if (!conversions.to_boolean(line_lengths)) {
        return undefined_value;
    }
    const slice = try node_shared.state_get(rt, node_shared.state_of(call), "slice");
    return function.call(rt, slice, line_lengths, &.{});
}

//
// The getter under kMappings: the decoded mappings list itself.
//
pub fn mappings_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = try fields_of(rt, call, "mappings");
    return node_shared.state_get(rt, held, "mappings");
}

//
// Whether generated position (`line`, `column`) comes before an entry's, as findEntry
// compares them with JavaScript's < and ===.
//
pub fn before_entry(rt: *Runtime, line: Value, column: Value, entry: Value) Thrown!bool {
    const entry_line = try read_index(rt, entry, 0);
    if (try operators.compare(rt, .less, line, entry_line)) {
        return true;
    }
    if (!operators.strictly_equal(rt, line, entry_line)) {
        return false;
    }
    return operators.compare(rt, .less, column, try read_index(rt, entry, 1));
}

//
// findEntry(lineOffset, columnOffset): the entry at or before the zero-based generated
// position, found by binary search, as an object of its generated and original positions,
// source and name, or an empty object before the first entry or with none.
//
pub fn find_entry(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = try fields_of(rt, call, "mappings");
    const mappings = try node_shared.state_get(rt, held, "mappings");
    const line = argument(call, 0);
    const column = argument(call, 1);
    var first: u64 = 0;
    var count = try node_shared.array_length(rt, mappings);
    while (count > 1) {
        const step = count >> 1;
        const middle = first + step;
        const mapping = try node_shared.array_at(rt, mappings, middle);
        if (try before_entry(rt, line, column, mapping)) {
            count = step;
        } else {
            first = middle;
            count -= step;
        }
    }
    const length = try node_shared.array_length(rt, mappings);
    if (first >= length) {
        return object.create_plain_object(rt);
    }
    const entry = try node_shared.array_at(rt, mappings, first);
    if (first == 0 and try before_entry(rt, line, column, entry)) {
        return object.create_plain_object(rt);
    }
    const result = object.create_plain_object(rt);
    const names = [_][]const u8{
        "generatedLine", "generatedColumn", "originalSource", "originalLine", "originalColumn",
        "name",
    };
    for (names, 0..) |name, position| {
        const value = try read_index(rt, entry, @floatFromInt(position));
        try object.create_data_property_or_throw(rt, result, define.key_of(rt, name), value);
    }
    return result;
}

//
// findOrigin(lineNumber, columnNumber): the original file, one-based position and name of
// a one-based generated position, through this.findEntry, offset from the entry found by
// the distance from it, or an empty object where the entry has no original position.
//
pub fn find_origin(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const line = argument(call, 0);
    const column = argument(call, 1);
    const one = value_module.from_number(1);
    const find = try read(rt, call.this, "findEntry");
    const line_index = try operators.numeric(rt, .subtract, line, one);
    const column_index = try operators.numeric(rt, .subtract, column, one);
    if (!object.is_callable(find)) {
        return errors.throw_not_callable(rt, find, "function");
    }
    const range = try function.call(rt, find, call.this, &.{ line_index, column_index });
    const required = [_][]const u8{
        "originalSource", "originalLine", "originalColumn", "generatedLine", "generatedColumn",
    };
    for (required) |name| {
        if (try read(rt, range, name) == undefined_value) {
            return object.create_plain_object(rt);
        }
    }
    const line_offset = try operators.numeric(rt, .subtract, line, try read(rt, range, "generatedLine"));
    const column_offset = try operators.numeric(rt, .subtract, column, try read(rt, range, "generatedColumn"));
    const result = object.create_plain_object(rt);
    const fields = [_]struct { name: []const u8, value: Value }{
        .{ .name = "name", .value = try read(rt, range, "name") },
        .{ .name = "fileName", .value = try read(rt, range, "originalSource") },
        .{ .name = "lineNumber", .value = try operators.add(rt, try read(rt, range, "originalLine"), line_offset) },
        .{ .name = "columnNumber", .value = try operators.add(rt, try read(rt, range, "originalColumn"), column_offset) },
    };
    for (fields) |entry| {
        try object.create_data_property_or_throw(rt, result, define.key_of(rt, entry.name), entry.value);
    }
    return result;
}

//
// module.findSourceMap(path): the source map of a loaded module. jsn compiles every module
// ahead of time and keeps no source maps, so it gives undefined for every path, as node
// does for a module with no source map.
//
pub fn find_source_map(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    _ = call;
    return undefined_value;
}

test {
    _ = @import("node-source-map.test.zig");
}
