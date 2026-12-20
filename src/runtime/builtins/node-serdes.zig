//
// Turns a structured-clone value into bytes and back, for the messages a Worker and its
// parent exchange over their process boundary and for child_process's 'advanced'
// serialization, where node uses V8's ValueSerializer. The format is jsn's own, modelled
// on V8's wire format: the same one-byte tags for each kind of value, varint lengths and
// back references to objects already written, so cycles and shared references survive. It
// is not V8's format byte for byte (a BigInt is written as its hexadecimal digits, a
// two-byte string has no padding, and keys are always strings), so a node process cannot
// read it; both ends of a jsn channel are jsn programs. The caller clones the value first
// with node-clone.zig's clone_for_message, which throws node's DataCloneError for what
// cannot be cloned and moves the transferred ArrayBuffers, so serialize only meets the
// kinds of value a clone holds. docs/worker-threads.md explains where it is used.
//

const std = @import("std");
const bigint = @import("../bigint.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const function = @import("../function.zig");
const iteration = @import("../iteration.zig");
const node_clone = @import("node-clone.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const attribute = property_table.attribute;
const null_value = value_module.null_value;
const undefined_value = value_module.undefined_value;

//
// The first two bytes of every serialized value: V8's version tag and jsn's version.
//
pub const version_tag: u8 = 0xFF;
pub const version: u8 = 15;

//
// The tags, V8's letters for the same kinds of value.
//
pub const Tag = struct {
    pub const padding: u8 = 0;
    pub const hole: u8 = '-';
    pub const undefined_tag: u8 = '_';
    pub const null_tag: u8 = '0';
    pub const true_tag: u8 = 'T';
    pub const false_tag: u8 = 'F';
    pub const int32: u8 = 'I';
    pub const double: u8 = 'N';
    pub const big_int: u8 = 'Z';
    pub const one_byte_string: u8 = '"';
    pub const two_byte_string: u8 = 'c';
    pub const reference: u8 = '^';
    pub const begin_object: u8 = 'o';
    pub const end_object: u8 = '{';
    pub const begin_dense_array: u8 = 'A';
    pub const end_dense_array: u8 = '$';
    pub const date: u8 = 'D';
    pub const true_object: u8 = 'y';
    pub const false_object: u8 = 'x';
    pub const number_object: u8 = 'n';
    pub const big_int_object: u8 = 'z';
    pub const string_object: u8 = 's';
    pub const reg_exp: u8 = 'R';
    pub const begin_map: u8 = ';';
    pub const end_map: u8 = ':';
    pub const begin_set: u8 = '\'';
    pub const end_set: u8 = ',';
    pub const array_buffer: u8 = 'B';
    pub const array_buffer_view: u8 = 'V';
    pub const error_tag: u8 = 'r';
};

//
// The subtags of an array buffer view, V8's, with the global constructor each names.
//
pub const view_kinds = [_]struct { tag: u8, name: []const u8 }{
    .{ .tag = 'b', .name = "Int8Array" },
    .{ .tag = 'B', .name = "Uint8Array" },
    .{ .tag = 'C', .name = "Uint8ClampedArray" },
    .{ .tag = 'w', .name = "Int16Array" },
    .{ .tag = 'W', .name = "Uint16Array" },
    .{ .tag = 'd', .name = "Int32Array" },
    .{ .tag = 'D', .name = "Uint32Array" },
    .{ .tag = 'h', .name = "Float16Array" },
    .{ .tag = 'f', .name = "Float32Array" },
    .{ .tag = 'F', .name = "Float64Array" },
    .{ .tag = 'q', .name = "BigInt64Array" },
    .{ .tag = 'Q', .name = "BigUint64Array" },
    .{ .tag = '?', .name = "DataView" },
};

//
// The subtags of an error's prototype, V8's, with the constructor each names. Any other
// error is an Error.
//
pub const error_kinds = [_]struct { tag: u8, name: []const u8 }{
    .{ .tag = 'E', .name = "EvalError" },
    .{ .tag = 'R', .name = "RangeError" },
    .{ .tag = 'F', .name = "ReferenceError" },
    .{ .tag = 'S', .name = "SyntaxError" },
    .{ .tag = 'T', .name = "TypeError" },
    .{ .tag = 'U', .name = "URIError" },
};

//
// The RegExp flags, V8's bits, in the order a flags string lists them.
//
pub const reg_exp_flags = [_]struct { letter: u8, bit: u32 }{
    .{ .letter = 'd', .bit = 128 },
    .{ .letter = 'g', .bit = 1 },
    .{ .letter = 'i', .bit = 2 },
    .{ .letter = 'm', .bit = 4 },
    .{ .letter = 's', .bit = 32 },
    .{ .letter = 'u', .bit = 16 },
    .{ .letter = 'v', .bit = 256 },
    .{ .letter = 'y', .bit = 8 },
};

//
// What serialize writes into, with the objects already written in a Map from object to id,
// kept as a JavaScript Map so the collector sees what it holds.
//
pub const Writer = struct {
    rt: *Runtime,
    bytes: *std.ArrayList(u8),
    ids: Value,
    next_id: u32 = 0,

    fn byte(self: *Writer, value: u8) void {
        self.bytes.append(runtime_state.system_allocator(self.rt), value) catch out_of_memory(self.rt);
    }

    fn slice(self: *Writer, values: []const u8) void {
        self.bytes.appendSlice(runtime_state.system_allocator(self.rt), values) catch out_of_memory(self.rt);
    }

    fn varint(self: *Writer, number: u64) void {
        var rest = number;
        while (rest >= 0x80) {
            self.byte(@as(u8, @truncate(rest)) | 0x80);
            rest >>= 7;
        }
        self.byte(@truncate(rest));
    }

    fn double(self: *Writer, number: f64) void {
        var raw: [8]u8 = undefined;
        std.mem.writeInt(u64, &raw, @bitCast(number), .little);
        self.slice(&raw);
    }
};

//
// Appends the serialized form of `value`, a clone made for a message, to `bytes`.
//
pub fn serialize(rt: *Runtime, value: Value, bytes: *std.ArrayList(u8)) Thrown!void {
    var writer: Writer = .{ .rt = rt, .bytes = bytes, .ids = try node_shared.make_map(rt) };
    writer.byte(version_tag);
    writer.byte(version);
    try write_value(&writer, value);
}

//
// Writes one value.
//
pub fn write_value(writer: *Writer, value: Value) Thrown!void {
    const rt = writer.rt;
    if (value == undefined_value) {
        return writer.byte(Tag.undefined_tag);
    }
    if (value == null_value) {
        return writer.byte(Tag.null_tag);
    }
    if (value == value_module.true_value) {
        return writer.byte(Tag.true_tag);
    }
    if (value == value_module.false_value) {
        return writer.byte(Tag.false_tag);
    }
    if (value_module.is_number(value)) {
        return write_number(writer, value_module.to_number_unchecked(value));
    }
    if (value_module.is_bigint(value)) {
        writer.byte(Tag.big_int);
        return write_big_int(writer, value);
    }
    if (value_module.is_string(value)) {
        return write_string(writer, value);
    }
    if (!value_module.is_object(value)) {
        // A symbol, which the clone already refused.
        return writer.byte(Tag.undefined_tag);
    }
    const seen = try node_shared.call_map(rt, writer.ids, "get", &.{value});
    if (seen != undefined_value) {
        writer.byte(Tag.reference);
        writer.varint(@intFromFloat(value_module.to_number_unchecked(seen)));
        return;
    }
    try write_object(writer, value);
}

//
// Writes a number: an int32 as a zigzag varint, anything else as a double.
//
pub fn write_number(writer: *Writer, number: f64) void {
    const is_int32 = number == @trunc(number) and number >= -2147483648 and
        number <= 2147483647 and !(number == 0 and std.math.signbit(number));
    if (is_int32) {
        const integer: i32 = @intFromFloat(number);
        writer.byte(Tag.int32);
        const zigzag: u32 = @bitCast((integer << 1) ^ (integer >> 31));
        writer.varint(zigzag);
        return;
    }
    writer.byte(Tag.double);
    writer.double(number);
}

//
// Writes a BigInt's body: its sign, then its magnitude as hexadecimal digits.
//
pub fn write_big_int(writer: *Writer, value: Value) Thrown!void {
    const rt = writer.rt;
    const negative = bigint.compare_with_number(value, 0) == .lt;
    var magnitude = value;
    if (negative) {
        magnitude = bigint.negate(rt, value);
    }
    const digits = bigint.to_string(rt, magnitude, 16);
    writer.varint(@intFromBool(negative));
    try write_string(writer, digits);
}

//
// Writes a string: one byte a unit when every unit fits, otherwise two bytes a unit,
// little-endian.
//
pub fn write_string(writer: *Writer, value: Value) Thrown!void {
    const units = string.units_of(writer.rt, value);
    if (units.latin1) |bytes| {
        writer.byte(Tag.one_byte_string);
        writer.varint(bytes.len);
        writer.slice(bytes);
        return;
    }
    const wide = units.utf16.?;
    writer.byte(Tag.two_byte_string);
    writer.varint(wide.len * 2);
    for (wide) |unit| {
        writer.byte(@truncate(unit));
        writer.byte(@truncate(unit >> 8));
    }
}

//
// Gives `value` the next object id.
//
pub fn assign_id(writer: *Writer, value: Value) Thrown!void {
    const id = value_module.from_number(@floatFromInt(writer.next_id));
    writer.next_id += 1;
    _ = try node_shared.call_map(writer.rt, writer.ids, "set", &.{ value, id });
}

//
// Writes an object not written before, by its kind, giving it its id first as V8 does,
// except that a view's buffer is written, with its own id, before the view's id.
//
pub fn write_object(writer: *Writer, value: Value) Thrown!void {
    const rt = writer.rt;
    if (try view_kind_of(rt, value)) |subtag| {
        // As V8 does: the buffer first, or a reference to it, then the view's id.
        try write_value(writer, try node_shared.property(rt, value, "buffer"));
        try assign_id(writer, value);
        writer.byte(Tag.array_buffer_view);
        writer.byte(subtag);
        writer.varint(@intFromFloat(try number_property(rt, value, "byteOffset")));
        writer.varint(@intFromFloat(try number_property(rt, value, "byteLength")));
        writer.varint(0);
        return;
    }
    try assign_id(writer, value);
    const get_time = try node_clone.prototype_method(rt, "Date", "getTime");
    if (node_clone.has_slots(rt, get_time, value)) {
        writer.byte(Tag.date);
        const time = try function.call(rt, get_time, value, &.{});
        writer.double(value_module.to_number_unchecked(time));
        return;
    }
    const source_getter = try getter_of(rt, "RegExp", "source");
    if (node_clone.has_slots(rt, source_getter, value)) {
        writer.byte(Tag.reg_exp);
        try write_string(writer, try function.call(rt, source_getter, value, &.{}));
        const flags = try function.call(rt, try getter_of(rt, "RegExp", "flags"), value, &.{});
        var bits: u32 = 0;
        const flag_units = string.units_of(rt, flags).latin1 orelse &.{};
        for (flag_units) |letter| {
            for (reg_exp_flags) |entry| {
                if (entry.letter == letter) {
                    bits |= entry.bit;
                }
            }
        }
        writer.varint(bits);
        return;
    }
    if (try write_wrapped_primitive(writer, value)) {
        return;
    }
    const byte_length = try getter_of(rt, "ArrayBuffer", "byteLength");
    if (node_clone.has_slots(rt, byte_length, value)) {
        writer.byte(Tag.array_buffer);
        const view = try make_uint8_view(rt, value);
        const bytes = try view_bytes(rt, view);
        writer.varint(bytes.len);
        writer.slice(bytes);
        return;
    }
    const map_has = try node_clone.prototype_method(rt, "Map", "has");
    if (node_clone.has_slots(rt, map_has, value)) {
        writer.byte(Tag.begin_map);
        const entries = try node_clone.prototype_method(rt, "Map", "entries");
        const record = try iteration.get_iterator(rt, try function.call(rt, entries, value, &.{}), false);
        var count: u64 = 0;
        while (true) {
            const pair = try iteration.step(rt, record);
            if (pair == value_module.empty_value) {
                break;
            }
            try write_value(writer, try node_shared.array_at(rt, pair, 0));
            try write_value(writer, try node_shared.array_at(rt, pair, 1));
            count += 2;
        }
        writer.byte(Tag.end_map);
        writer.varint(count);
        return;
    }
    const set_has = try node_clone.prototype_method(rt, "Set", "has");
    if (node_clone.has_slots(rt, set_has, value)) {
        writer.byte(Tag.begin_set);
        const values = try node_clone.prototype_method(rt, "Set", "values");
        const record = try iteration.get_iterator(rt, try function.call(rt, values, value, &.{}), false);
        var count: u64 = 0;
        while (true) {
            const entry = try iteration.step(rt, record);
            if (entry == value_module.empty_value) {
                break;
            }
            try write_value(writer, entry);
            count += 1;
        }
        writer.byte(Tag.end_set);
        writer.varint(count);
        return;
    }
    const error_constructor = try node_shared.read_global(rt, "Error");
    const is_error = try node_shared.call_method(rt, error_constructor, "isError", &.{value});
    if (conversions.to_boolean(is_error)) {
        return write_error(writer, value);
    }
    if (try node_clone.is_array_value(rt, value)) {
        return write_array(writer, value);
    }
    writer.byte(Tag.begin_object);
    const count = try write_properties(writer, value, false);
    writer.byte(Tag.end_object);
    writer.varint(count);
}

//
// Writes a Boolean, Number, String or BigInt object, and returns whether `value` was one.
//
pub fn write_wrapped_primitive(writer: *Writer, value: Value) Thrown!bool {
    const rt = writer.rt;
    const boolean_value_of = try node_clone.prototype_method(rt, "Boolean", "valueOf");
    if (node_clone.has_slots(rt, boolean_value_of, value)) {
        const primitive = try function.call(rt, boolean_value_of, value, &.{});
        writer.byte(if (primitive == value_module.true_value) Tag.true_object else Tag.false_object);
        return true;
    }
    const number_value_of = try node_clone.prototype_method(rt, "Number", "valueOf");
    if (node_clone.has_slots(rt, number_value_of, value)) {
        writer.byte(Tag.number_object);
        writer.double(value_module.to_number_unchecked(try function.call(rt, number_value_of, value, &.{})));
        return true;
    }
    const string_value_of = try node_clone.prototype_method(rt, "String", "valueOf");
    if (node_clone.has_slots(rt, string_value_of, value)) {
        writer.byte(Tag.string_object);
        try write_string(writer, try function.call(rt, string_value_of, value, &.{}));
        return true;
    }
    const big_int_value_of = try node_clone.prototype_method(rt, "BigInt", "valueOf");
    if (node_clone.has_slots(rt, big_int_value_of, value)) {
        writer.byte(Tag.big_int_object);
        try write_big_int(writer, try function.call(rt, big_int_value_of, value, &.{}));
        return true;
    }
    return false;
}

//
// Writes an error: its prototype's subtag, its message, its stack and its cause, as V8
// writes them.
//
pub fn write_error(writer: *Writer, value: Value) Thrown!void {
    const rt = writer.rt;
    writer.byte(Tag.error_tag);
    const name = try node_shared.property(rt, value, "name");
    for (error_kinds) |entry| {
        if (value_module.is_string(name) and string.equals_latin1(rt, name, entry.name)) {
            writer.byte(entry.tag);
        }
    }
    const message = try node_clone.own_message(rt, value);
    if (message != undefined_value) {
        writer.byte('m');
        try write_string(writer, try node_shared.to_string_value(rt, message));
    }
    const stack = try node_shared.property(rt, value, "stack");
    if (value_module.is_string(stack)) {
        writer.byte('s');
        try write_string(writer, stack);
    }
    const object_constructor = try node_shared.read_global(rt, "Object");
    const has_cause = try node_shared.call_method(rt, object_constructor, "hasOwn", &.{ value, node_shared.text_value(rt, "cause") });
    if (conversions.to_boolean(has_cause)) {
        writer.byte('c');
        try write_value(writer, try node_shared.property(rt, value, "cause"));
    }
    writer.byte('.');
}

//
// Writes an array as V8 writes a dense one: its length, each element, a hole as the hole
// tag, then its other own enumerable properties.
//
pub fn write_array(writer: *Writer, value: Value) Thrown!void {
    const rt = writer.rt;
    const length = try node_shared.array_length(rt, value);
    writer.byte(Tag.begin_dense_array);
    writer.varint(length);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const key = object.index_key(@intCast(index));
        if (try object.has_property(rt, value, key)) {
            try write_value(writer, try object.get_property(rt, value, key));
        } else {
            writer.byte(Tag.hole);
        }
    }
    const count = try write_properties(writer, value, true);
    writer.byte(Tag.end_dense_array);
    writer.varint(count);
    writer.varint(length);
}

//
// Writes the own enumerable string-keyed properties of `value` as key and value pairs,
// skipping array indexes when `skip_indexes` is set, and returns how many it wrote.
//
pub fn write_properties(writer: *Writer, value: Value, skip_indexes: bool) Thrown!u64 {
    const rt = writer.rt;
    const object_constructor = try node_shared.read_global(rt, "Object");
    const keys = try node_shared.call_method(rt, object_constructor, "keys", &.{value});
    const length = try node_shared.array_length(rt, keys);
    var count: u64 = 0;
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const key = try node_shared.array_at(rt, keys, index);
        if (skip_indexes and is_index_text(rt, key)) {
            continue;
        }
        try write_string(writer, key);
        try write_value(writer, try object.get_property(rt, value, try conversions.to_property_key(rt, key)));
        count += 1;
    }
    return count;
}

//
// Returns whether the string `key` is an array index, the canonical decimal form of an
// integer below 2^32 - 1.
//
pub fn is_index_text(rt: *Runtime, key: Value) bool {
    const bytes = string.units_of(rt, key).latin1 orelse return false;
    if (bytes.len == 0 or bytes.len > 10) {
        return false;
    }
    if (bytes.len > 1 and bytes[0] == '0') {
        return false;
    }
    var number: u64 = 0;
    for (bytes) |digit| {
        if (digit < '0' or digit > '9') {
            return false;
        }
        number = number * 10 + (digit - '0');
    }
    return number < 4294967295;
}

//
// Returns the subtag of a typed array or DataView, or null for any other object.
//
pub fn view_kind_of(rt: *Runtime, value: Value) Thrown!?u8 {
    const uint8_array = try node_shared.read_global(rt, "Uint8Array");
    const uint8_prototype = try node_shared.property(rt, uint8_array, "prototype");
    const typed_array_prototype = try object.get_prototype_of(rt, uint8_prototype);
    const tag_getter = try node_clone.getter_of(rt, typed_array_prototype, "Symbol.toStringTag", true);
    const tag = try function.call(rt, tag_getter, value, &.{});
    if (value_module.is_string(tag)) {
        for (view_kinds) |entry| {
            if (string.equals_latin1(rt, tag, entry.name)) {
                return entry.tag;
            }
        }
        return null;
    }
    const view_length = try getter_of(rt, "DataView", "byteLength");
    if (node_clone.has_slots(rt, view_length, value)) {
        return '?';
    }
    return null;
}

//
// Returns the getter of property `name` of the global constructor `constructor_name`'s
// prototype.
//
pub fn getter_of(rt: *Runtime, constructor_name: []const u8, name: []const u8) Thrown!Value {
    const constructor = try node_shared.read_global(rt, constructor_name);
    const prototype = try node_shared.property(rt, constructor, "prototype");
    return node_clone.getter_of(rt, prototype, name, false);
}

//
// Returns a number property of `value`.
//
pub fn number_property(rt: *Runtime, value: Value, name: []const u8) Thrown!f64 {
    return conversions.to_number(rt, try node_shared.property(rt, value, name));
}

//
// Makes a Uint8Array over the whole of an ArrayBuffer.
//
pub fn make_uint8_view(rt: *Runtime, buffer: Value) Thrown!Value {
    const uint8_array = try node_shared.read_global(rt, "Uint8Array");
    return function.construct(rt, uint8_array, &.{buffer}, uint8_array);
}

//
// Returns the bytes a Uint8Array views.
//
pub fn view_bytes(rt: *Runtime, view: Value) Thrown![]u8 {
    const node_buffer = @import("node-buffer.zig");
    return node_buffer.bytes_argument(rt, view);
}

// ---------------------------------------------------------------------------------------
// Reading
// ---------------------------------------------------------------------------------------

//
// What deserialize reads from: the bytes, where it is, and the objects read so far by id,
// kept in a JavaScript array so the collector sees them.
//
pub const Reader = struct {
    rt: *Runtime,
    bytes: []const u8,
    position: usize = 0,
    objects: Value,

    fn byte(self: *Reader) Thrown!u8 {
        if (self.position >= self.bytes.len) {
            return fail(self.rt);
        }
        const value = self.bytes[self.position];
        self.position += 1;
        return value;
    }

    fn take(self: *Reader, count: u64) Thrown![]const u8 {
        if (count > self.bytes.len - self.position) {
            return fail(self.rt);
        }
        const start = self.position;
        self.position += @intCast(count);
        return self.bytes[start..self.position];
    }

    fn varint(self: *Reader) Thrown!u64 {
        var result: u64 = 0;
        var shift: u6 = 0;
        while (true) {
            const next = try self.byte();
            result |= @as(u64, next & 0x7F) << shift;
            if (next & 0x80 == 0) {
                return result;
            }
            if (shift >= 56) {
                return fail(self.rt);
            }
            shift += 7;
        }
    }

    fn double(self: *Reader) Thrown!f64 {
        const raw = try self.take(8);
        return @bitCast(std.mem.readInt(u64, raw[0..8], .little));
    }
};

//
// Reads the value serialize wrote into `bytes`. Bytes it cannot read throw a
// DataCloneError-like Error with node's message for a message it could not deserialize.
//
pub fn deserialize(rt: *Runtime, bytes: []const u8) Thrown!Value {
    var reader: Reader = .{ .rt = rt, .bytes = bytes, .objects = node_shared.make_array(rt) };
    if (try reader.byte() != version_tag or try reader.byte() != version) {
        return fail(rt);
    }
    return read_value(&reader);
}

//
// Throws the error for bytes that are not a serialized value.
//
pub fn fail(rt: *Runtime) Thrown {
    const constructor = try node_shared.read_global(rt, "Error");
    const made = try function.construct(rt, constructor, &.{node_shared.text_value(rt, "Unable to deserialize cloned data.")}, constructor);
    return runtime_state.throw_value(rt, made);
}

//
// Records an object read under the next id.
//
pub fn remember(reader: *Reader, value: Value) Thrown!void {
    _ = try node_shared.array_push(reader.rt, reader.objects, value);
}

//
// Reads one value.
//
pub fn read_value(reader: *Reader) Thrown!Value {
    const rt = reader.rt;
    var tag = try reader.byte();
    while (tag == Tag.padding) {
        tag = try reader.byte();
    }
    switch (tag) {
        Tag.undefined_tag => return undefined_value,
        Tag.null_tag => return null_value,
        Tag.true_tag => return value_module.true_value,
        Tag.false_tag => return value_module.false_value,
        Tag.int32 => {
            const zigzag: u32 = @truncate(try reader.varint());
            const integer: i32 = @bitCast((zigzag >> 1) ^ (0 -% (zigzag & 1)));
            return value_module.from_number(@floatFromInt(integer));
        },
        Tag.double => return value_module.from_number(try reader.double()),
        Tag.big_int => return read_big_int(reader),
        Tag.one_byte_string, Tag.two_byte_string => return read_string_body(reader, tag),
        Tag.reference => {
            const id = try reader.varint();
            if (id >= try node_shared.array_length(rt, reader.objects)) {
                return fail(rt);
            }
            const held = try node_shared.array_at(rt, reader.objects, id);
            if (reader.position < reader.bytes.len and reader.bytes[reader.position] == Tag.array_buffer_view) {
                reader.position += 1;
                return read_view(reader, held);
            }
            return held;
        },
        Tag.begin_object => {
            const made = object.create_plain_object(rt);
            try remember(reader, made);
            try read_properties(reader, made, Tag.end_object);
            _ = try reader.varint();
            return made;
        },
        Tag.begin_dense_array => {
            const length = try reader.varint();
            const array_global = try node_shared.read_global(rt, "Array");
            const made = try function.construct(rt, array_global, &.{value_module.from_number(@floatFromInt(length))}, array_global);
            try remember(reader, made);
            var index: u64 = 0;
            while (index < length) : (index += 1) {
                if (reader.position < reader.bytes.len and reader.bytes[reader.position] == Tag.hole) {
                    reader.position += 1;
                    continue;
                }
                const element = try read_value(reader);
                try object.set_property(rt, made, object.index_key(@intCast(index)), element);
            }
            try read_properties(reader, made, Tag.end_dense_array);
            _ = try reader.varint();
            _ = try reader.varint();
            return made;
        },
        Tag.date => {
            const date = try node_shared.read_global(rt, "Date");
            const made = try function.construct(rt, date, &.{value_module.from_number(try reader.double())}, date);
            try remember(reader, made);
            return made;
        },
        Tag.true_object, Tag.false_object => {
            const primitive = if (tag == Tag.true_object) value_module.true_value else value_module.false_value;
            return remember_wrapped(reader, primitive);
        },
        Tag.number_object => return remember_wrapped(reader, value_module.from_number(try reader.double())),
        Tag.string_object => {
            const string_tag = try reader.byte();
            return remember_wrapped(reader, try read_string_body(reader, string_tag));
        },
        Tag.big_int_object => return remember_wrapped(reader, try read_big_int(reader)),
        Tag.reg_exp => {
            const string_tag = try reader.byte();
            const source = try read_string_body(reader, string_tag);
            const bits = try reader.varint();
            var flags: [8]u8 = undefined;
            var count: usize = 0;
            for (reg_exp_flags) |entry| {
                if (bits & entry.bit != 0) {
                    flags[count] = entry.letter;
                    count += 1;
                }
            }
            const reg_exp = try node_shared.read_global(rt, "RegExp");
            const made = try function.construct(rt, reg_exp, &.{ source, node_shared.text_value(rt, flags[0..count]) }, reg_exp);
            try remember(reader, made);
            return made;
        },
        Tag.begin_map => {
            const map_global = try node_shared.read_global(rt, "Map");
            const made = try function.construct(rt, map_global, &.{}, map_global);
            try remember(reader, made);
            while (reader.position < reader.bytes.len and reader.bytes[reader.position] != Tag.end_map) {
                const key = try read_value(reader);
                const entry = try read_value(reader);
                _ = try node_shared.call_map(rt, made, "set", &.{ key, entry });
            }
            _ = try reader.byte();
            _ = try reader.varint();
            return made;
        },
        Tag.begin_set => {
            const set_global = try node_shared.read_global(rt, "Set");
            const made = try function.construct(rt, set_global, &.{}, set_global);
            try remember(reader, made);
            while (reader.position < reader.bytes.len and reader.bytes[reader.position] != Tag.end_set) {
                const entry = try read_value(reader);
                _ = try node_shared.call_method(rt, made, "add", &.{entry});
            }
            _ = try reader.byte();
            _ = try reader.varint();
            return made;
        },
        Tag.array_buffer => {
            const length = try reader.varint();
            const content = try reader.take(length);
            const array_buffer = try node_shared.read_global(rt, "ArrayBuffer");
            const made = try function.construct(rt, array_buffer, &.{value_module.from_number(@floatFromInt(length))}, array_buffer);
            const view = try make_uint8_view(rt, made);
            @memcpy(try view_bytes(rt, view), content);
            try remember(reader, made);
            if (reader.position < reader.bytes.len and reader.bytes[reader.position] == Tag.array_buffer_view) {
                reader.position += 1;
                return read_view(reader, made);
            }
            return made;
        },
        Tag.error_tag => return read_error(reader),
        else => return fail(rt),
    }
}

//
// Reads a view over `buffer`, the ArrayBuffer read just before it, and records it.
//
pub fn read_view(reader: *Reader, buffer: Value) Thrown!Value {
    const rt = reader.rt;
    const subtag = try reader.byte();
    const offset = try reader.varint();
    const byte_length = try reader.varint();
    _ = try reader.varint();
    for (view_kinds) |entry| {
        if (entry.tag != subtag) {
            continue;
        }
        const constructor = try node_shared.read_global(rt, entry.name);
        var length = byte_length;
        if (subtag != '?') {
            const element_size = try conversions.to_number(rt, try node_shared.property(rt, constructor, "BYTES_PER_ELEMENT"));
            length = byte_length / @as(u64, @intFromFloat(element_size));
        }
        const made = try function.construct(rt, constructor, &.{
            buffer,
            value_module.from_number(@floatFromInt(offset)),
            value_module.from_number(@floatFromInt(length)),
        }, constructor);
        try remember(reader, made);
        return made;
    }
    return fail(rt);
}

//
// Reads a string's body after its tag: one byte a unit, or two bytes a unit little-endian.
//
pub fn read_string_body(reader: *Reader, tag: u8) Thrown!Value {
    const rt = reader.rt;
    const length = try reader.varint();
    const content = try reader.take(length);
    if (tag == Tag.one_byte_string) {
        return string.string_from_latin1(rt, content);
    }
    if (tag != Tag.two_byte_string or content.len % 2 != 0) {
        return fail(rt);
    }
    const gpa = runtime_state.system_allocator(rt);
    const units = gpa.alloc(u16, content.len / 2) catch out_of_memory(rt);
    defer gpa.free(units);
    for (units, 0..) |*unit, index| {
        unit.* = @as(u16, content[index * 2]) | (@as(u16, content[index * 2 + 1]) << 8);
    }
    return string.string_from_utf16(rt, units);
}

//
// Reads a BigInt's body: its sign and its hexadecimal digits.
//
pub fn read_big_int(reader: *Reader) Thrown!Value {
    const rt = reader.rt;
    const negative = try reader.varint() != 0;
    const string_tag = try reader.byte();
    const digits = try read_string_body(reader, string_tag);
    const bytes = string.units_of(rt, digits).latin1 orelse return fail(rt);
    const magnitude = bigint.from_digits(rt, bytes, 16, false) orelse return fail(rt);
    if (negative) {
        return bigint.negate(rt, magnitude);
    }
    return magnitude;
}

//
// Makes Object(primitive), a wrapped primitive, and records it.
//
pub fn remember_wrapped(reader: *Reader, primitive: Value) Thrown!Value {
    const object_global = try node_shared.read_global(reader.rt, "Object");
    const made = try function.call(reader.rt, object_global, undefined_value, &.{primitive});
    try remember(reader, made);
    return made;
}

//
// Reads key and value pairs onto `target` until the tag `end`, which it consumes.
//
pub fn read_properties(reader: *Reader, target: Value, end: u8) Thrown!void {
    const rt = reader.rt;
    while (true) {
        if (reader.position >= reader.bytes.len) {
            return fail(rt);
        }
        if (reader.bytes[reader.position] == end) {
            reader.position += 1;
            return;
        }
        const key = try read_value(reader);
        const entry = try read_value(reader);
        const property_key = try conversions.to_property_key(rt, key);
        try object.create_data_property_or_throw(rt, target, property_key, entry);
    }
}

//
// Reads an error: its subtag, message, stack and cause, until its end.
//
pub fn read_error(reader: *Reader) Thrown!Value {
    const rt = reader.rt;
    var constructor_name: []const u8 = "Error";
    var message = undefined_value;
    var stack = undefined_value;
    var cause = undefined_value;
    var has_cause = false;
    var made = undefined_value;
    while (true) {
        const tag = try reader.byte();
        switch (tag) {
            'm' => {
                const string_tag = try reader.byte();
                message = try read_string_body(reader, string_tag);
            },
            's' => {
                const string_tag = try reader.byte();
                stack = try read_string_body(reader, string_tag);
            },
            'c' => {
                if (made == undefined_value) {
                    made = try make_error(reader, constructor_name, message);
                }
                has_cause = true;
                cause = try read_value(reader);
            },
            '.' => break,
            else => {
                var known = false;
                for (error_kinds) |entry| {
                    if (entry.tag == tag) {
                        constructor_name = entry.name;
                        known = true;
                    }
                }
                if (!known) {
                    return fail(rt);
                }
            },
        }
    }
    if (made == undefined_value) {
        made = try make_error(reader, constructor_name, message);
    }
    const attributes = attribute.writable | attribute.configurable;
    if (value_module.is_string(stack)) {
        node_shared.define_data(rt, made, "stack", stack, attributes);
    }
    if (has_cause) {
        node_shared.define_data(rt, made, "cause", cause, attributes);
    }
    return made;
}

//
// Makes an error of the global constructor `name` with `message`, or none, and records it.
//
pub fn make_error(reader: *Reader, name: []const u8, message: Value) Thrown!Value {
    const rt = reader.rt;
    const constructor = try node_shared.read_global(rt, name);
    var made: Value = undefined;
    if (message != undefined_value) {
        made = try function.construct(rt, constructor, &.{message}, constructor);
    } else {
        made = try function.construct(rt, constructor, &.{}, constructor);
    }
    try remember(reader, made);
    return made;
}

//
// Stops the program when the runtime runs out of memory.
//
pub fn out_of_memory(rt: *Runtime) noreturn {
    runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
}

test {
    _ = @import("node-serdes.test.zig");
}
