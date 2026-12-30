//
// Implements node's internalBinding('serdes') in Zig: the Serializer and Deserializer
// classes node:v8 exports, translated from node v26.15.0's src/node_serdes.cc, with V8's
// ValueSerializer and ValueDeserializer (deps/v8/src/objects/value-serializer.cc), which
// those classes wrap, done natively over jsn's values. The bytes are V8's wire format,
// version 15, byte for byte: a value node serializes reads back in jsn and the other way
// round. The delegate calls node's SerializerContext and DeserializerContext make, to
// _getDataCloneError, _writeHostObject, _getSharedArrayBufferId and _readHostObject on the
// instance, are made at the same points with the same arguments.
//
// Each instance's state is a null-prototype context object held in a WeakMap of the module
// state, standing in for node's BaseObject and V8's serializer fields: the output bytes in
// an ArrayBuffer that grows as V8's buffer does, the object identity map and the transfer
// map for the serializer, and the input view, the position and the object table for the
// deserializer. node-v8.zig evaluates the module and calls make_serializer_class and
// make_deserializer_class here. docs/v8.md explains how V8's distinctions that jsn's
// values do not keep, such as small integers and holey arrays, are told apart.
//

const std = @import("std");
const array = @import("../array.zig");
const bigint = @import("../bigint.zig");
const buffer_module = @import("../typed-array-buffer.zig");
const collection_table = @import("../collection-table.zig");
const collections = @import("collections.zig");
const conversions = @import("../conversions.zig");
const data_view = @import("data-view.zig");
const date = @import("date.zig");
const define = @import("define.zig");
const elements = @import("../typed-array-elements.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const node_crypto = @import("node-crypto.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const property_table = @import("../property-table.zig");
const regexp = @import("regexp.zig");
const runtime_state = @import("../runtime-state.zig");
const stack_limit = @import("../stack-limit.zig");
const string = @import("../string.zig");
const typed_array_object = @import("../typed-array-object.zig");
const value_array = @import("../value-array.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const ElementType = elements.ElementType;
const argument = define.argument;
const attribute = property_table.attribute;
const undefined_value = value_module.undefined_value;

//
// V8's kLatestVersion: the wire format version writeHeader writes and the newest
// readHeader accepts.
//
pub const latest_version: u32 = 15;

//
// v8::ValueDeserializer::ReadHeader's kMinimumNonLegacyVersion: an older version, or data
// without a version, is refused, as node never calls SetSupportsLegacyWireFormat.
//
pub const minimum_non_legacy_version: u64 = 13;

//
// V8's SerializationTag: the byte that starts each value on the wire.
//
pub const tag = struct {
    pub const version: u8 = 0xFF;
    pub const padding: u8 = 0;
    pub const verify_object_count: u8 = '?';
    pub const the_hole: u8 = '-';
    pub const undefined_value: u8 = '_';
    pub const null_value: u8 = '0';
    pub const true_value: u8 = 'T';
    pub const false_value: u8 = 'F';
    pub const int32: u8 = 'I';
    pub const uint32: u8 = 'U';
    pub const double: u8 = 'N';
    pub const bigint_value: u8 = 'Z';
    pub const utf8_string: u8 = 'S';
    pub const one_byte_string: u8 = '"';
    pub const two_byte_string: u8 = 'c';
    pub const object_reference: u8 = '^';
    pub const begin_js_object: u8 = 'o';
    pub const end_js_object: u8 = '{';
    pub const begin_sparse_js_array: u8 = 'a';
    pub const end_sparse_js_array: u8 = '@';
    pub const begin_dense_js_array: u8 = 'A';
    pub const end_dense_js_array: u8 = '$';
    pub const date_value: u8 = 'D';
    pub const true_object: u8 = 'y';
    pub const false_object: u8 = 'x';
    pub const number_object: u8 = 'n';
    pub const bigint_object: u8 = 'z';
    pub const string_object: u8 = 's';
    pub const regexp_value: u8 = 'R';
    pub const begin_js_map: u8 = ';';
    pub const end_js_map: u8 = ':';
    pub const begin_js_set: u8 = '\'';
    pub const end_js_set: u8 = ',';
    pub const array_buffer: u8 = 'B';
    pub const immutable_array_buffer: u8 = 'C';
    pub const resizable_array_buffer: u8 = '~';
    pub const array_buffer_transfer: u8 = 't';
    pub const array_buffer_view: u8 = 'V';
    pub const shared_array_buffer: u8 = 'u';
    pub const shared_object: u8 = 'p';
    pub const host_object: u8 = '\\';
    pub const error_value: u8 = 'r';
};

//
// V8's ErrorTag: the sub-tags of a serialized error.
//
pub const error_tag = struct {
    pub const eval_error: u8 = 'E';
    pub const range_error: u8 = 'R';
    pub const reference_error: u8 = 'F';
    pub const syntax_error: u8 = 'S';
    pub const type_error: u8 = 'T';
    pub const uri_error: u8 = 'U';
    pub const message: u8 = 'm';
    pub const cause: u8 = 'c';
    pub const stack: u8 = 's';
    pub const end: u8 = '.';
};

//
// V8's ArrayBufferViewTag for each of jsn's element types, in ElementType's order.
//
pub const view_tags = [_]u8{ 'b', 'B', 'C', 'w', 'W', 'd', 'D', 'h', 'f', 'F', 'q', 'Q' };

//
// V8's ArrayBufferViewTag of a DataView.
//
pub const data_view_tag: u8 = '?';

comptime {
    assert(view_tags.len == @typeInfo(ElementType).@"enum".fields.len);
}

//
// The bits of V8's JSRegExp::Flags, which a serialized RegExp carries as one number, and
// the flag letters they stand for. kLinear (64) has no letter jsn gives.
//
pub const regexp_flag_bits = [_]struct { letter: u8, bit: u32 }{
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
// JSRegExp::kFlagCount: the bits above it are no flag.
//
pub const regexp_flag_count: u5 = 9;

//
// JSRegExp::kLinear, refused as V8 refuses it without --enable-experimental-regexp-engine.
//
pub const regexp_linear_bit: u32 = 64;

//
// The WeakMap names of the module state that hold each instance's context.
//
pub const serializer_contexts = "serializerContexts";
pub const deserializer_contexts = "deserializerContexts";

//
// Makes the Serializer constructor, as node_serdes.cc's Initialize makes it from a
// FunctionTemplate: a function, not a class, of length 0 whose prototype property is read
// only, with its methods enumerable on the prototype in node's order. The caller adds
// Serializer.prototype._getDataCloneError, as lib/v8.js does.
//
pub fn make_serializer_class(rt: *Runtime, state: Value) Thrown!Value {
    node_shared.state_set(rt, state, serializer_contexts, try node_shared.make_weak_map(rt));
    const constructor = make_template_function(rt, serializer_new, "Serializer", 0, state);
    const prototype = try node_shared.property(rt, constructor, "prototype");
    const methods = [_]struct { name: []const u8, body: define.NativeBody }{
        .{ .name = "writeHeader", .body = write_header },
        .{ .name = "writeValue", .body = write_value },
        .{ .name = "releaseBuffer", .body = release_buffer },
        .{ .name = "transferArrayBuffer", .body = serializer_transfer_array_buffer },
        .{ .name = "writeUint32", .body = write_uint32 },
        .{ .name = "writeUint64", .body = write_uint64 },
        .{ .name = "writeDouble", .body = write_double },
        .{ .name = "writeRawBytes", .body = write_raw_bytes },
        .{ .name = "_setTreatArrayBufferViewsAsHostObjects", .body = set_treat_array_buffer_views_as_host_objects },
    };
    inline for (methods) |method| {
        _ = node_shared.define_method_on(rt, prototype, method.name, method.body, 0, state, true);
    }
    move_constructor_last(rt, prototype, constructor);
    return constructor;
}

//
// Makes the Deserializer constructor, as node_serdes.cc makes it: a function of length 1
// with a read-only prototype property and its methods enumerable on the prototype in
// node's order. The caller adds Deserializer.prototype.readRawBytes, as lib/v8.js does.
//
pub fn make_deserializer_class(rt: *Runtime, state: Value) Thrown!Value {
    node_shared.state_set(rt, state, deserializer_contexts, try node_shared.make_weak_map(rt));
    const constructor = make_template_function(rt, deserializer_new, "Deserializer", 1, state);
    const prototype = try node_shared.property(rt, constructor, "prototype");
    const methods = [_]struct { name: []const u8, body: define.NativeBody }{
        .{ .name = "readHeader", .body = read_header },
        .{ .name = "readValue", .body = read_value },
        .{ .name = "getWireFormatVersion", .body = get_wire_format_version },
        .{ .name = "transferArrayBuffer", .body = deserializer_transfer_array_buffer },
        .{ .name = "readUint32", .body = read_uint32 },
        .{ .name = "readUint64", .body = read_uint64 },
        .{ .name = "readDouble", .body = read_double },
        .{ .name = "_readRawBytes", .body = read_raw_bytes },
    };
    inline for (methods) |method| {
        _ = node_shared.define_method_on(rt, prototype, method.name, method.body, 0, state, true);
    }
    move_constructor_last(rt, prototype, constructor);
    return constructor;
}

//
// Makes a constructor as a FunctionTemplate with ReadOnlyPrototype makes one: a plain
// constructible function whose prototype property is neither writable, enumerable nor
// configurable, and whose prototype's constructor is the function.
//
pub fn make_template_function(
    rt: *Runtime,
    comptime body: define.NativeBody,
    name: []const u8,
    length: u32,
    state: Value,
) Value {
    const made = node_shared.make_plain_function(rt, body, name, length, state);
    const key = runtime_state.name_value(rt, .prototype);
    const read_only: object.PropertyDescriptor = .{ .fields = object.descriptor_field.has_writable };
    _ = object.define_own_property(rt, made, key, &read_only) catch unreachable;
    return made;
}

//
// Defines the prototype's constructor again after its methods, where a FunctionTemplate's
// instantiated prototype has it.
//
pub fn move_constructor_last(rt: *Runtime, prototype: Value, constructor: Value) void {
    const key = runtime_state.name_value(rt, .constructor);
    _ = object.ordinary_delete(rt, prototype, key);
    object.define_builtin_property(rt, prototype, key, constructor);
}

//
// Returns the context `this` holds in the WeakMap named `map_name`, or null when `this` is
// no instance, where node's ASSIGN_OR_RETURN_UNWRAP returns without a result.
//
pub fn context_of(rt: *Runtime, state: Value, map_name: []const u8, this: Value) Thrown!?Value {
    if (!value_module.is_object(this)) {
        return null;
    }
    const map = try node_shared.state_get(rt, state, map_name);
    const held = try node_shared.call_weak_map(rt, map, "get", &.{this});
    if (held == undefined_value) {
        return null;
    }
    return held;
}

//
// Throws the TypeError with code ERR_CONSTRUCT_CALL_REQUIRED node's THROW_ERR_CONSTRUCT_CALL_REQUIRED
// throws for a constructor called without new.
//
pub fn throw_construct_call_required(rt: *Runtime, name: []const u8) Thrown {
    var buffer: [96]u8 = undefined;
    const message = std.fmt.bufPrint(&buffer, "Class constructor {s} cannot be invoked without 'new'", .{name}) catch unreachable;
    return node_crypto.throw_coded_error(rt, "TypeError", "ERR_CONSTRUCT_CALL_REQUIRED", message);
}

//
// Throws the TypeError with code ERR_INVALID_ARG_TYPE and node's own `message`, as
// THROW_ERR_INVALID_ARG_TYPE(env, message) throws it from C++.
//
pub fn throw_invalid_arg_type(rt: *Runtime, message: []const u8) Thrown {
    return node_crypto.throw_coded_error(rt, "TypeError", "ERR_INVALID_ARG_TYPE", message);
}

//
// Throws a plain Error with `message`, as env->ThrowError and V8's NewError throw one.
//
pub fn throw_plain_error(rt: *Runtime, message: []const u8) Thrown {
    return errors.throw_error(rt, .@"error", message);
}

//
// Returns a number value.
//
pub fn number_value(number: f64) Value {
    return value_module.from_number(number);
}

//
// Returns the number a context holds under `name`.
//
pub fn context_number(rt: *Runtime, context: Value, name: []const u8) u64 {
    const held = node_shared.state_get(rt, context, name) catch unreachable;
    assert(value_module.is_number(held));
    return @intFromFloat(value_module.to_number_unchecked(held));
}

//
// Stores a number in a context under `name`.
//
pub fn set_context_number(rt: *Runtime, context: Value, name: []const u8, number: u64) void {
    node_shared.state_set(rt, context, name, number_value(@floatFromInt(number)));
}

//
// Returns the value a context holds under `name`.
//
pub fn context_value(rt: *Runtime, context: Value, name: []const u8) Value {
    return node_shared.state_get(rt, context, name) catch unreachable;
}

//
// Makes a Map for a context's identity or transfer table.
//
pub fn make_table(rt: *Runtime) Value {
    return collections.create_table(rt, .map, runtime_state.intrinsic(rt, .map_prototype));
}

//
// Returns what a context's Map holds for `key`, or null.
//
pub fn table_get(rt: *Runtime, table: Value, key: Value) ?Value {
    return collection_table.get(rt, collection_table.table_of(table), collections.canonical_key(key));
}

//
// Stores `value` for `key` in a context's Map.
//
pub fn table_put(rt: *Runtime, table: Value, key: Value, value: Value) void {
    collection_table.put(rt, table, collections.canonical_key(key), value);
}

//
// Returns whether a value is an ArrayBufferView: a TypedArray or a DataView.
//
pub fn is_array_buffer_view(value: Value) bool {
    if (!value_module.is_object(value)) {
        return false;
    }
    const class = object_layout.class_of(value);
    return class == .typed_array or class == .data_view;
}

//
// Returns whether a value is an ArrayBuffer that is not shared, as V8's IsArrayBuffer.
//
pub fn is_array_buffer(value: Value) bool {
    if (!value_module.is_object(value) or object_layout.class_of(value) != .array_buffer) {
        return false;
    }
    return !buffer_module.is_shared(buffer_module.buffer_of(value));
}

//
// Returns whether a value is a SharedArrayBuffer.
//
pub fn is_shared_array_buffer(value: Value) bool {
    if (!value_module.is_object(value) or object_layout.class_of(value) != .array_buffer) {
        return false;
    }
    return buffer_module.is_shared(buffer_module.buffer_of(value));
}

//
// The parts of an ArrayBufferView V8 reads: its buffer, byte offset and byte length, the
// length 0 when the view is out of bounds, as ArrayBufferViewContents reads them.
//
pub const ViewParts = struct {
    buffer: Value,
    byte_offset: u64,
    byte_length: u64,
    out_of_bounds: bool,
    length_tracking: bool,
};

//
// Returns the parts of a TypedArray or DataView.
//
pub fn view_parts(value: Value) ViewParts {
    assert(is_array_buffer_view(value));
    if (object_layout.class_of(value) == .typed_array) {
        const view = typed_array_object.typed_array_of(value);
        const out_of_bounds = typed_array_object.is_out_of_bounds(view);
        return .{
            .buffer = view.buffer,
            .byte_offset = if (out_of_bounds) 0 else typed_array_object.byte_offset_of(view),
            .byte_length = if (out_of_bounds) 0 else typed_array_object.byte_length_of(view),
            .out_of_bounds = out_of_bounds,
            .length_tracking = typed_array_object.is_length_tracking(view),
        };
    }
    const view = data_view.data_view_of(value);
    const out_of_bounds = data_view.is_out_of_bounds(view);
    return .{
        .buffer = view.buffer,
        .byte_offset = if (out_of_bounds) 0 else view.byte_offset,
        .byte_length = if (out_of_bounds) 0 else data_view.view_byte_length(view),
        .out_of_bounds = out_of_bounds,
        .length_tracking = data_view.is_length_tracking(view),
    };
}

//
// Returns the bytes an ArrayBufferView sees.
//
pub fn view_bytes(value: Value) []u8 {
    const parts = view_parts(value);
    const all = buffer_module.bytes_of(buffer_module.buffer_of(parts.buffer));
    if (parts.byte_length == 0) {
        return &.{};
    }
    return all[parts.byte_offset .. parts.byte_offset + parts.byte_length];
}

//
// Returns whether a number is one V8 keeps as a Smi, which it writes with the int32 tag: an
// integer that fits 32 signed bits and is not -0, as node's 64-bit builds without pointer
// compression keep them. Any other number is a HeapNumber, written as a double.
//
pub fn is_small_integer(number: f64) bool {
    if (number != @trunc(number)) {
        return false;
    }
    if (number < -2147483648.0 or number > 2147483647.0) {
        return false;
    }
    return !(number == 0 and std.math.signbit(number));
}

// --------------------------------------------------------------------------------------
// Serializer
// --------------------------------------------------------------------------------------

//
// new Serializer(): node's SerializerContext::New. Throws ERR_CONSTRUCT_CALL_REQUIRED for a
// call without new, as node does, and otherwise makes the instance's context: no output
// bytes yet, views not treated as host objects, an empty identity map with the next id 0,
// and an empty transfer map.
//
pub fn serializer_new(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (call.new_target == undefined_value) {
        return throw_construct_call_required(rt, "Serializer");
    }
    const state = node_shared.state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    const context = node_shared.make_state(rt);
    node_shared.state_set(rt, context, "bytes", undefined_value);
    set_context_number(rt, context, "size", 0);
    node_shared.state_set(rt, context, "treatViews", value_module.false_value);
    node_shared.state_set(rt, context, "ids", make_table(rt));
    set_context_number(rt, context, "nextId", 0);
    node_shared.state_set(rt, context, "transfers", make_table(rt));
    const map = try node_shared.state_get(rt, state, serializer_contexts);
    _ = try node_shared.call_weak_map(rt, map, "set", &.{ made, context });
    return node_shared.finish_construct(made, undefined_value);
}

//
// The serializer of one call of a Serializer method: the runtime, the module state, the
// instance (whose delegate methods V8 calls through node's SerializerContext) and its
// context.
//
pub const Writer = struct {
    rt: *Runtime,
    state: Value,
    this: Value,
    context: Value,

    //
    // Makes room for `count` more bytes, growing the buffer as V8's ExpandBuffer does, to
    // the larger of what is needed and twice what it holds, plus 64, and returns them.
    //
    pub fn reserve(self: Writer, count: usize) []u8 {
        const rt = self.rt;
        const used = context_number(rt, self.context, "size");
        var bytes = context_value(rt, self.context, "bytes");
        var capacity: u64 = 0;
        if (bytes != undefined_value) {
            capacity = buffer_module.buffer_of(bytes).byte_length;
        }
        const needed = used + count;
        if (needed > capacity) {
            const requested = @max(needed, capacity * 2) + 64;
            const grown = buffer_module.create_buffer(
                rt,
                runtime_state.intrinsic(rt, .array_buffer_prototype),
                requested,
                requested,
                0,
            ) catch runtime_state.fatal(rt, "Fatal: the serializer ran out of memory.");
            if (used > 0) {
                const old = buffer_module.bytes_of(buffer_module.buffer_of(bytes));
                @memcpy(buffer_module.bytes_of(buffer_module.buffer_of(grown))[0..used], old[0..used]);
            }
            node_shared.state_set(rt, self.context, "bytes", grown);
            bytes = grown;
        }
        set_context_number(rt, self.context, "size", needed);
        const all = buffer_module.bytes_of(buffer_module.buffer_of(bytes));
        return all[used..needed];
    }

    //
    // Returns how many bytes have been written.
    //
    pub fn size(self: Writer) u64 {
        return context_number(self.rt, self.context, "size");
    }

    //
    // WriteRawBytes: appends `source`.
    //
    pub fn write_raw(self: Writer, source: []const u8) void {
        const target = self.reserve(source.len);
        @memcpy(target, source);
    }

    //
    // WriteTag and WriteByte: appends one byte.
    //
    pub fn write_byte(self: Writer, byte: u8) void {
        self.reserve(1)[0] = byte;
    }

    //
    // WriteVarint: an unsigned integer seven bits at a time from the least significant,
    // each byte but the last with its top bit set.
    //
    pub fn write_varint(self: Writer, number: u64) void {
        var buffer: [10]u8 = undefined;
        var count: usize = 0;
        var rest = number;
        while (true) {
            buffer[count] = @as(u8, @truncate(rest & 0x7F)) | 0x80;
            count += 1;
            rest >>= 7;
            if (rest == 0) {
                break;
            }
        }
        buffer[count - 1] &= 0x7F;
        self.write_raw(buffer[0..count]);
    }

    //
    // WriteZigZag<int32_t>: 0 as 0, -1 as 1, 1 as 2 and so on, as a varint.
    //
    pub fn write_zig_zag(self: Writer, number: i32) void {
        const unsigned: u32 = @bitCast(number);
        const encoded = (unsigned << 1) ^ @as(u32, @bitCast(number >> 31));
        self.write_varint(encoded);
    }

    //
    // WriteDouble: the eight bytes of the double in the host's byte order.
    //
    pub fn write_double(self: Writer, number: f64) void {
        const bytes: [8]u8 = @bitCast(number);
        self.write_raw(&bytes);
    }

    //
    // WriteBigIntContents: the bitfield, the sign in bit 0 and the byte length of the
    // 64-bit digits above it, then the digits little-endian, as BigInt's
    // GetBitfieldForSerialization and SerializeDigits give them. Zero has no digits.
    //
    pub fn write_bigint_contents(self: Writer, value: Value) void {
        const number = bigint.const_of(value);
        var limbs = number.limbs;
        while (limbs.len > 0 and limbs[limbs.len - 1] == 0) {
            limbs = limbs[0 .. limbs.len - 1];
        }
        const byte_length: u64 = limbs.len * 8;
        const negative: u64 = @intFromBool(!number.positive and limbs.len > 0);
        self.write_varint(negative | (byte_length << 1));
        for (limbs) |limb| {
            const bytes: [8]u8 = @bitCast(std.mem.nativeToLittle(u64, limb));
            self.write_raw(&bytes);
        }
    }

    //
    // WriteString: a flat string's units, one byte each with the one-byte tag, or two bytes
    // each with the two-byte tag, after a padding byte when the units would otherwise start
    // at an odd offset, as V8's reader expects them aligned.
    //
    pub fn write_string(self: Writer, text: Value) void {
        const units = string.units_of(self.rt, text);
        if (units.latin1) |bytes| {
            self.write_byte(tag.one_byte_string);
            self.write_varint(bytes.len);
            self.write_raw(bytes);
            return;
        }
        const wide = units.utf16.?;
        const byte_length: u64 = wide.len * 2;
        if ((self.size() + 1 + varint_length(byte_length)) & 1 != 0) {
            self.write_byte(tag.padding);
        }
        self.write_byte(tag.two_byte_string);
        self.write_varint(byte_length);
        const target = self.reserve(byte_length);
        // Re-read the units: reserving may have allocated.
        const again = string.units_of(self.rt, text).utf16.?;
        for (again, 0..) |unit, index| {
            const bytes: [2]u8 = @bitCast(unit);
            target[index * 2] = bytes[0];
            target[index * 2 + 1] = bytes[1];
        }
    }

    //
    // ThrowDataCloneError through node's delegate: calls this._getDataCloneError(message)
    // with the instance as this and throws what it returns, or what reading or calling it
    // throws.
    //
    pub fn throw_data_clone(self: Writer, message: Value) Thrown {
        const rt = self.rt;
        const make = try node_shared.property(rt, self.this, "_getDataCloneError");
        const made = try function.call(rt, make, self.this, &.{message});
        return runtime_state.throw_value(rt, made);
    }

    //
    // ThrowDataCloneError(kDataCloneError, value): "<value> could not be cloned.", the
    // value as V8's NoSideEffectsToString writes it.
    //
    pub fn throw_could_not_clone(self: Writer, value: Value) Thrown {
        return self.throw_data_clone(could_not_clone_message(self.rt, value));
    }

    //
    // WriteObject: a value of any type.
    //
    pub fn write_object(self: Writer, value: Value) Thrown!void {
        const rt = self.rt;
        if (value_module.is_number(value)) {
            const number = value_module.to_number_unchecked(value);
            if (is_small_integer(number)) {
                self.write_byte(tag.int32);
                self.write_zig_zag(@intFromFloat(number));
            } else {
                self.write_byte(tag.double);
                self.write_double(number);
            }
            return;
        }
        if (value == undefined_value) {
            self.write_byte(tag.undefined_value);
            return;
        }
        if (value == value_module.null_value) {
            self.write_byte(tag.null_value);
            return;
        }
        if (value == value_module.true_value) {
            self.write_byte(tag.true_value);
            return;
        }
        if (value == value_module.false_value) {
            self.write_byte(tag.false_value);
            return;
        }
        if (value_module.is_bigint(value)) {
            self.write_byte(tag.bigint_value);
            self.write_bigint_contents(value);
            return;
        }
        if (value_module.is_string(value)) {
            self.write_string(value);
            return;
        }
        if (!value_module.is_object(value)) {
            return self.throw_could_not_clone(value);
        }
        if (is_array_buffer_view(value)) {
            // Despite being receivers, views have their buffer written first, before the
            // view gets an id, unless they are written as host objects.
            const ids = context_value(rt, self.context, "ids");
            const treat = context_value(rt, self.context, "treatViews") == value_module.true_value;
            if (table_get(rt, ids, value) == null and !treat) {
                try self.write_receiver(view_parts(value).buffer);
            }
        }
        return self.write_receiver(value);
    }

    //
    // WriteJSReceiver: an object written before as a reference to its id, and otherwise
    // given the next id and written by its kind. A callable or exotic object, and any kind
    // V8 does not write, throws DataCloneError.
    //
    pub fn write_receiver(self: Writer, value: Value) Thrown!void {
        const rt = self.rt;
        const ids = context_value(rt, self.context, "ids");
        if (table_get(rt, ids, value)) |entry| {
            self.write_byte(tag.object_reference);
            self.write_varint(@as(u64, @intFromFloat(value_module.to_number_unchecked(entry))) - 1);
            return;
        }
        const id = context_number(rt, self.context, "nextId");
        set_context_number(rt, self.context, "nextId", id + 1);
        table_put(rt, ids, value, number_value(@floatFromInt(id + 1)));
        if (object.is_callable(value)) {
            return self.throw_could_not_clone(value);
        }
        if (value == runtime_state.intrinsic(rt, .global_object)) {
            return self.throw_could_not_clone(value);
        }
        try stack_limit.check_stack(rt);
        switch (object_layout.class_of(value)) {
            .array => return self.write_array(value),
            .ordinary => return self.write_plain_object(value),
            .date => {
                self.write_byte(tag.date_value);
                self.write_double(value_module.to_number_unchecked(object_layout.layout_of(object_layout.WrapperObject, value).primitive));
                return;
            },
            .boolean_wrapper, .number_wrapper, .string_wrapper, .bigint_wrapper, .symbol_wrapper => {
                return self.write_primitive_wrapper(value);
            },
            .regexp => {
                const layout = object_layout.layout_of(object_layout.RegExpObject, value);
                self.write_byte(tag.regexp_value);
                self.write_string(layout.source);
                self.write_varint(regexp_flag_number(rt, layout.flags));
                return;
            },
            .map => return self.write_collection(value, true),
            .set => return self.write_collection(value, false),
            .array_buffer => return self.write_array_buffer(value),
            .typed_array, .data_view => return self.write_view(value),
            .@"error" => return self.write_error(value),
            else => return self.throw_could_not_clone(value),
        }
    }

    //
    // Writes the own enumerable string-keyed properties in `keys` as key and value pairs,
    // as WriteJSObjectPropertiesSlow does, skipping one a getter has deleted, and returns how
    // many it wrote. An array index key is written as a number, as V8 keeps it.
    //
    pub fn write_properties(self: Writer, target: Value, keys: Value) Thrown!u64 {
        const rt = self.rt;
        var written: u64 = 0;
        const count = array.length_of(keys);
        for (0..count) |index| {
            const key = array.dense_elements_of(keys)[index];
            const value = try object.get_property(rt, target, key);
            var descriptor: object.PropertyDescriptor = .{};
            if (!try object.get_own_property(rt, target, key, &descriptor)) {
                continue;
            }
            // An index key is its number, which V8 keeps it as; any other key is its string.
            try self.write_object(key);
            try self.write_object(value);
            written += 1;
        }
        return written;
    }

    //
    // WriteJSObject: the begin tag, the properties, then the end tag and their count.
    //
    pub fn write_plain_object(self: Writer, value: Value) Thrown!void {
        self.write_byte(tag.begin_js_object);
        const keys = try enumerable_string_keys(self.rt, value, false);
        const written = try self.write_properties(value, keys);
        self.write_byte(tag.end_js_object);
        self.write_varint(written);
    }

    //
    // WriteJSArray: a packed array densely, its elements in order then its other
    // properties, and any other array sparsely, as key and value pairs. V8 decides by the
    // array's elements kind: jsn takes an array whose elements are all present as packed,
    // and an array of numbers that are not all small integers as packed doubles, each
    // element written as a double.
    //
    pub fn write_array(self: Writer, value: Value) Thrown!void {
        const rt = self.rt;
        const length = array.length_of(value);
        if (is_packed(value)) {
            self.write_byte(tag.begin_dense_js_array);
            self.write_varint(length);
            var index: u64 = 0;
            if (all_numbers_not_small(value)) {
                while (index < length) : (index += 1) {
                    self.write_byte(tag.double);
                    self.write_double(value_module.to_number_unchecked(array.dense_elements_of(value)[index]));
                }
            }
            while (index < length) : (index += 1) {
                const key = object.index_key(@intCast(index));
                var descriptor: object.PropertyDescriptor = .{};
                if (!try object.get_own_property(rt, value, key, &descriptor)) {
                    // The array lost the element while it was written: too late to write
                    // it sparsely, so the element is marked absent.
                    self.write_byte(tag.the_hole);
                    continue;
                }
                const element = try object.get_property(rt, value, key);
                try self.write_object(element);
            }
            const keys = try enumerable_string_keys(rt, value, true);
            const written = try self.write_properties(value, keys);
            self.write_byte(tag.end_dense_js_array);
            self.write_varint(written);
            self.write_varint(length);
            return;
        }
        self.write_byte(tag.begin_sparse_js_array);
        self.write_varint(length);
        const keys = try enumerable_string_keys(rt, value, false);
        const written = try self.write_properties(value, keys);
        self.write_byte(tag.end_sparse_js_array);
        self.write_varint(written);
        self.write_varint(length);
    }

    //
    // WriteJSPrimitiveWrapper: a Boolean, Number, BigInt or String object with its value;
    // a Symbol object throws DataCloneError.
    //
    pub fn write_primitive_wrapper(self: Writer, value: Value) Thrown!void {
        const inner = object_layout.layout_of(object_layout.WrapperObject, value).primitive;
        if (inner == value_module.true_value) {
            self.write_byte(tag.true_object);
        } else if (inner == value_module.false_value) {
            self.write_byte(tag.false_object);
        } else if (value_module.is_number(inner)) {
            self.write_byte(tag.number_object);
            self.write_double(value_module.to_number_unchecked(inner));
        } else if (value_module.is_bigint(inner)) {
            self.write_byte(tag.bigint_object);
            self.write_bigint_contents(inner);
        } else if (value_module.is_string(inner)) {
            self.write_byte(tag.string_object);
            self.write_string(inner);
        } else {
            return self.throw_could_not_clone(value);
        }
    }

    //
    // WriteJSMap and WriteJSSet: the entries copied first, since writing them can run
    // getters that change the collection, then written between the begin and end tags,
    // with how many values were written.
    //
    pub fn write_collection(self: Writer, value: Value, is_map: bool) Thrown!void {
        const rt = self.rt;
        const gpa = runtime_state.system_allocator(rt);
        var entries: std.ArrayList(Value) = .empty;
        defer entries.deinit(gpa);
        const pairs = collection_table.pairs_of(collection_table.table_of(value));
        var position: usize = 0;
        while (position + 1 < pairs.len) : (position += 2) {
            if (pairs[position] == value_module.empty_value) {
                continue;
            }
            entries.append(gpa, pairs[position]) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
            if (is_map) {
                entries.append(gpa, pairs[position + 1]) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
            }
        }
        // The copy lives in Zig memory, which the collector does not scan, so keep it
        // reachable from an array too.
        const held = array.create_array_from(rt, entries.items);
        self.write_byte(if (is_map) tag.begin_js_map else tag.begin_js_set);
        const count = entries.items.len;
        for (0..count) |index| {
            try self.write_object(array.dense_elements_of(held)[index]);
        }
        self.write_byte(if (is_map) tag.end_js_map else tag.end_js_set);
        self.write_varint(count);
    }

    //
    // WriteJSArrayBuffer: a SharedArrayBuffer as the id the delegate's
    // _getSharedArrayBufferId gives, a transferred buffer as its transfer id, a detached
    // one as DataCloneError, and any other as its bytes, with its maximum length when it is
    // resizable.
    //
    pub fn write_array_buffer(self: Writer, value: Value) Thrown!void {
        const rt = self.rt;
        const buffer = buffer_module.buffer_of(value);
        if (buffer_module.is_shared(buffer)) {
            const get_id = try node_shared.property(rt, self.this, "_getSharedArrayBufferId");
            if (!object.is_callable(get_id)) {
                // The default delegate throws V8's DataCloneError itself, not through
                // _getDataCloneError.
                var message: errors.MessageText = .empty;
                defer message.deinit(runtime_state.system_allocator(rt));
                errors.append_plain_value(rt, &message, value);
                errors.append_text(rt, &message, " could not be cloned.");
                return errors.throw_built(rt, .@"error", &message);
            }
            const id = try function.call(rt, get_id, self.this, &.{value});
            const number = try conversions.to_uint32(rt, id);
            self.write_byte(tag.shared_array_buffer);
            self.write_varint(number);
            return;
        }
        const transfers = context_value(rt, self.context, "transfers");
        if (table_get(rt, transfers, value)) |id| {
            self.write_byte(tag.array_buffer_transfer);
            self.write_varint(@intFromFloat(value_module.to_number_unchecked(id)));
            return;
        }
        if (buffer_module.is_detached(buffer)) {
            return self.throw_data_clone(node_shared.text_value(rt, "An ArrayBuffer is detached and could not be cloned."));
        }
        const byte_length = buffer.byte_length;
        if (byte_length > std.math.maxInt(u32)) {
            return self.throw_could_not_clone(value);
        }
        if (buffer_module.is_resizable(buffer)) {
            self.write_byte(tag.resizable_array_buffer);
            self.write_varint(byte_length);
            self.write_varint(buffer.max_byte_length);
        } else {
            self.write_byte(tag.array_buffer);
            self.write_varint(byte_length);
        }
        const target = self.reserve(byte_length);
        @memcpy(target, buffer_module.bytes_of(buffer_module.buffer_of(value))[0..byte_length]);
    }

    //
    // WriteJSArrayBufferView: a host object when views are treated as host objects, and
    // otherwise the view's tag, byte offset, byte length and flags, after the buffer
    // write_object wrote before it. A view out of bounds throws DataCloneError.
    //
    pub fn write_view(self: Writer, value: Value) Thrown!void {
        const rt = self.rt;
        if (context_value(rt, self.context, "treatViews") == value_module.true_value) {
            return self.write_host_object(value);
        }
        const parts = view_parts(value);
        if (parts.out_of_bounds) {
            return self.throw_could_not_clone(value);
        }
        self.write_byte(tag.array_buffer_view);
        var view_tag = data_view_tag;
        if (object_layout.class_of(value) == .typed_array) {
            view_tag = view_tags[@intFromEnum(typed_array_object.element_type_of(typed_array_object.typed_array_of(value)))];
        }
        self.write_varint(view_tag);
        self.write_varint(parts.byte_offset);
        self.write_varint(parts.byte_length);
        const buffer = buffer_module.buffer_of(parts.buffer);
        const backed_by_resizable = buffer_module.is_resizable(buffer) and !buffer_module.is_shared(buffer);
        const flags: u64 = @as(u64, @intFromBool(parts.length_tracking)) | (@as(u64, @intFromBool(backed_by_resizable)) << 1);
        self.write_varint(flags);
    }

    //
    // WriteJSError: the error tag, the prototype's sub-tag from the error's name, its own
    // message as a string, its stack when that is a string, its own cause, and the end
    // sub-tag. A message or cause that is an accessor is left out.
    //
    pub fn write_error(self: Writer, value: Value) Thrown!void {
        const rt = self.rt;
        var message_descriptor: object.PropertyDescriptor = .{};
        const message_found = try object.get_own_property(rt, value, runtime_state.name_value(rt, .message), &message_descriptor);
        var cause_descriptor: object.PropertyDescriptor = .{};
        const cause_found = try object.get_own_property(rt, value, define.key_of(rt, "cause"), &cause_descriptor);
        self.write_byte(tag.error_value);
        const name = try conversions.to_string(rt, try node_shared.property(rt, value, "name"));
        const prototype_tags = [_]struct { name: []const u8, sub_tag: u8 }{
            .{ .name = "EvalError", .sub_tag = error_tag.eval_error },
            .{ .name = "RangeError", .sub_tag = error_tag.range_error },
            .{ .name = "ReferenceError", .sub_tag = error_tag.reference_error },
            .{ .name = "SyntaxError", .sub_tag = error_tag.syntax_error },
            .{ .name = "TypeError", .sub_tag = error_tag.type_error },
            .{ .name = "URIError", .sub_tag = error_tag.uri_error },
        };
        for (prototype_tags) |entry| {
            if (string.equals_latin1(rt, name, entry.name)) {
                self.write_varint(entry.sub_tag);
                break;
            }
        }
        if (message_found and object.is_data_descriptor(&message_descriptor)) {
            const message = try conversions.to_string(rt, message_descriptor.value);
            self.write_varint(error_tag.message);
            self.write_string(message);
        }
        const stack = try node_shared.property(rt, value, "stack");
        if (value_module.is_string(stack)) {
            self.write_varint(error_tag.stack);
            self.write_string(stack);
        }
        if (cause_found and object.is_data_descriptor(&cause_descriptor)) {
            self.write_varint(error_tag.cause);
            try self.write_object(cause_descriptor.value);
        }
        self.write_varint(error_tag.end);
    }

    //
    // WriteHostObject: the host object tag, then whatever the delegate writes: node calls
    // this._writeHostObject(object) when it is a function, and otherwise V8's default
    // delegate throws DataCloneError as a plain Error.
    //
    pub fn write_host_object(self: Writer, value: Value) Thrown!void {
        const rt = self.rt;
        self.write_byte(tag.host_object);
        const write = try node_shared.property(rt, self.this, "_writeHostObject");
        if (!object.is_callable(write)) {
            var message: errors.MessageText = .empty;
            defer message.deinit(runtime_state.system_allocator(rt));
            errors.append_plain_value(rt, &message, value);
            errors.append_text(rt, &message, " could not be cloned.");
            return errors.throw_built(rt, .@"error", &message);
        }
        _ = try function.call(rt, write, self.this, &.{value});
    }
};

//
// Returns how many bytes WriteVarint writes for `number`.
//
pub fn varint_length(number: u64) u64 {
    var count: u64 = 0;
    var rest = number;
    while (true) {
        count += 1;
        rest >>= 7;
        if (rest == 0) {
            return count;
        }
    }
}

//
// Returns V8's message for a value it cannot clone: "<value> could not be cloned.".
//
pub fn could_not_clone_message(rt: *Runtime, value: Value) Value {
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    if (value_module.is_object(value) and object_layout.class_of(value) == .proxy) {
        // V8 names a proxy by the constructor of an ordinary object, without running a trap.
        errors.append_text(rt, &message, "#<Object>");
    } else {
        errors.append_plain_value(rt, &message, value);
    }
    errors.append_text(rt, &message, " could not be cloned.");
    const made = string.string_from_wtf8(rt, message.items);
    return made;
}

//
// Returns the number of V8's JSRegExp::Flags for a RegExp's flag letters.
//
pub fn regexp_flag_number(rt: *Runtime, flags: Value) u32 {
    const units = string.units_of(rt, flags);
    var number: u32 = 0;
    for (0..string.units_length(units)) |index| {
        const unit = string.unit_at(units, index);
        for (regexp_flag_bits) |entry| {
            if (unit == entry.letter) {
                number |= entry.bit;
            }
        }
    }
    return number;
}

//
// Returns whether an array is packed, as V8's fast and not holey elements kinds: its
// elements are dense and none is missing.
//
pub fn is_packed(value: Value) bool {
    if (!array.is_dense(value)) {
        return false;
    }
    const length = array.length_of(value);
    if (length == 0) {
        return true;
    }
    const layout = object_layout.layout_of(object_layout.ArrayObject, value);
    if (layout.object.elements == 0) {
        return false;
    }
    if (value_array.values_of(layout.object.elements).len < length) {
        return false;
    }
    for (array.dense_elements_of(value)) |element| {
        if (element == value_module.empty_value) {
            return false;
        }
    }
    return true;
}

//
// Returns whether a packed array has V8's PACKED_DOUBLE_ELEMENTS kind: every element a
// number and at least one of them not a small integer.
//
pub fn all_numbers_not_small(value: Value) bool {
    var any_double = false;
    for (array.dense_elements_of(value)) |element| {
        if (!value_module.is_number(element)) {
            return false;
        }
        if (!is_small_integer(value_module.to_number_unchecked(element))) {
            any_double = true;
        }
    }
    return any_double;
}

//
// Returns the own enumerable string keys of an object in [[OwnPropertyKeys]] order, as
// V8's KeyAccumulator with ENUMERABLE_STRINGS gives them, leaving out array indexes when
// `skip_indexes` is set, in an array, so the collector keeps them while getters run.
//
pub fn enumerable_string_keys(rt: *Runtime, target: Value, skip_indexes: bool) Thrown!Value {
    const list = try object.own_property_keys(rt, target);
    const all = array.create_array_from(rt, object.keys_of(list));
    const kept = array.create_array(rt, 0);
    for (0..array.length_of(all)) |index| {
        const key = array.dense_elements_of(all)[index];
        if (value_module.is_symbol(key)) {
            continue;
        }
        if (skip_indexes and object.index_of_key(key) != null) {
            continue;
        }
        var descriptor: object.PropertyDescriptor = .{};
        if (!try object.get_own_property(rt, target, key, &descriptor)) {
            continue;
        }
        if (descriptor.fields & object.descriptor_field.enumerable == 0) {
            continue;
        }
        array.append(rt, kept, key);
    }
    return kept;
}

//
// Returns the Writer of a Serializer method call, or null when `this` is no Serializer.
//
pub fn writer_of(rt: *Runtime, call: *const NativeCall) Thrown!?Writer {
    const state = node_shared.state_of(call);
    const context = try context_of(rt, state, serializer_contexts, call.this) orelse return null;
    return .{ .rt = rt, .state = state, .this = call.this, .context = context };
}

//
// serializer.writeHeader(): writes the version tag and V8's latest format version.
//
pub fn write_header(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const writer = try writer_of(rt, call) orelse return undefined_value;
    writer.write_byte(tag.version);
    writer.write_varint(latest_version);
    return undefined_value;
}

//
// serializer.writeValue(value): writes a value and returns true, or throws what writing it
// throws, as SerializerContext::WriteValue.
//
pub fn write_value(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const writer = try writer_of(rt, call) orelse return undefined_value;
    try writer.write_object(argument(call, 0));
    return value_module.true_value;
}

//
// serializer._setTreatArrayBufferViewsAsHostObjects(flag): whether views are written as
// host objects, the argument converted as BooleanValue converts it.
//
pub fn set_treat_array_buffer_views_as_host_objects(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const writer = try writer_of(rt, call) orelse return undefined_value;
    const flag = conversions.to_boolean(argument(call, 0));
    node_shared.state_set(rt, writer.context, "treatViews", value_module.from_boolean(flag));
    return undefined_value;
}

//
// serializer.releaseBuffer(): a Buffer of the bytes written, which the serializer gives up,
// so a second call gives an empty Buffer, as V8's Release and node's Buffer::New do.
//
pub fn release_buffer(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const writer = try writer_of(rt, call) orelse return undefined_value;
    const size = writer.size();
    const released = try buffer_module.create_buffer(rt, runtime_state.intrinsic(rt, .array_buffer_prototype), size, size, 0);
    if (size > 0) {
        const bytes = context_value(rt, writer.context, "bytes");
        @memcpy(
            buffer_module.bytes_of(buffer_module.buffer_of(released)),
            buffer_module.bytes_of(buffer_module.buffer_of(bytes))[0..size],
        );
    }
    node_shared.state_set(rt, writer.context, "bytes", undefined_value);
    set_context_number(rt, writer.context, "size", 0);
    const fast_buffer = try node_shared.state_get(rt, writer.state, "FastBuffer");
    return function.construct(rt, fast_buffer, &.{ released, number_value(0), number_value(@floatFromInt(size)) }, fast_buffer);
}

//
// serializer.transferArrayBuffer(id, arrayBuffer): marks an ArrayBuffer as transferred
// with `id`, so writing it writes the id; the id is converted with Uint32Value first, then
// anything but an ArrayBuffer throws ERR_INVALID_ARG_TYPE, as node checks them.
//
pub fn serializer_transfer_array_buffer(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const writer = try writer_of(rt, call) orelse return undefined_value;
    const id = try conversions.to_uint32(rt, argument(call, 0));
    const buffer = argument(call, 1);
    if (!is_array_buffer(buffer)) {
        return throw_invalid_arg_type(rt, "arrayBuffer must be an ArrayBuffer");
    }
    table_put(rt, context_value(rt, writer.context, "transfers"), buffer, number_value(@floatFromInt(id)));
    return undefined_value;
}

//
// serializer.writeUint32(value): the value converted with Uint32Value, as a varint.
//
pub fn write_uint32(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const writer = try writer_of(rt, call) orelse return undefined_value;
    const number = try conversions.to_uint32(rt, argument(call, 0));
    writer.write_varint(number);
    return undefined_value;
}

//
// serializer.writeUint64(hi, lo): the 64-bit number of the two 32-bit halves, each
// converted with Uint32Value, as a varint.
//
pub fn write_uint64(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const writer = try writer_of(rt, call) orelse return undefined_value;
    const high = try conversions.to_uint32(rt, argument(call, 0));
    const low = try conversions.to_uint32(rt, argument(call, 1));
    writer.write_varint((@as(u64, high) << 32) | low);
    return undefined_value;
}

//
// serializer.writeDouble(value): the value converted with NumberValue, as eight bytes.
//
pub fn write_double(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const writer = try writer_of(rt, call) orelse return undefined_value;
    const number = try conversions.to_number(rt, argument(call, 0));
    writer.write_double(number);
    return undefined_value;
}

//
// serializer.writeRawBytes(source): the bytes a TypedArray or DataView sees, as they are;
// anything else throws ERR_INVALID_ARG_TYPE.
//
pub fn write_raw_bytes(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const writer = try writer_of(rt, call) orelse return undefined_value;
    const source = argument(call, 0);
    if (!is_array_buffer_view(source)) {
        return throw_invalid_arg_type(rt, "source must be a TypedArray or a DataView");
    }
    const length = view_bytes(source).len;
    const target = writer.reserve(length);
    @memcpy(target, view_bytes(source));
    return undefined_value;
}

// --------------------------------------------------------------------------------------
// Deserializer
// --------------------------------------------------------------------------------------

//
// new Deserializer(buffer): node's DeserializerContext::New. Throws
// ERR_CONSTRUCT_CALL_REQUIRED without new and ERR_INVALID_ARG_TYPE for anything but a
// TypedArray or DataView, then keeps the bytes the view sees, as node keeps Buffer::Data
// and Buffer::Length, and sets this.buffer to the view, as node does.
//
pub fn deserializer_new(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (call.new_target == undefined_value) {
        return throw_construct_call_required(rt, "Deserializer");
    }
    const source = argument(call, 0);
    if (!is_array_buffer_view(source)) {
        return throw_invalid_arg_type(rt, "buffer must be a TypedArray or a DataView");
    }
    const state = node_shared.state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    const parts = view_parts(source);
    const context = node_shared.make_state(rt);
    node_shared.state_set(rt, context, "data", parts.buffer);
    set_context_number(rt, context, "start", parts.byte_offset);
    set_context_number(rt, context, "length", parts.byte_length);
    set_context_number(rt, context, "position", 0);
    set_context_number(rt, context, "version", 0);
    set_context_number(rt, context, "nextId", 0);
    node_shared.state_set(rt, context, "ids", make_table(rt));
    node_shared.state_set(rt, context, "transfers", make_table(rt));
    node_shared.state_set(rt, context, "broken13", value_module.false_value);
    try node_shared.set_property(rt, made, "buffer", source);
    const map = try node_shared.state_get(rt, state, deserializer_contexts);
    _ = try node_shared.call_weak_map(rt, map, "set", &.{ made, context });
    return node_shared.finish_construct(made, undefined_value);
}

//
// The deserializer of one call of a Deserializer method: the runtime, the module state, the
// instance and its context, with the position read from and written back to the context.
//
pub const Reader = struct {
    rt: *Runtime,
    state: Value,
    this: Value,
    context: Value,

    //
    // Returns the input bytes, all of them, as the view saw them when the deserializer was
    // made; none when its buffer has been detached since.
    //
    pub fn data(self: Reader) []const u8 {
        const rt = self.rt;
        const buffer = buffer_module.buffer_of(context_value(rt, self.context, "data"));
        const all = buffer_module.bytes_of(buffer);
        const start = context_number(rt, self.context, "start");
        const length = context_number(rt, self.context, "length");
        if (start + length > all.len) {
            return &.{};
        }
        return all[start .. start + length];
    }

    pub fn position(self: Reader) u64 {
        return context_number(self.rt, self.context, "position");
    }

    pub fn set_position(self: Reader, at: u64) void {
        set_context_number(self.rt, self.context, "position", at);
    }

    pub fn version(self: Reader) u64 {
        return context_number(self.rt, self.context, "version");
    }

    //
    // Returns how many bytes are left.
    //
    pub fn remaining(self: Reader) u64 {
        const length = self.data().len;
        const at = self.position();
        if (at >= length) {
            return 0;
        }
        return length - at;
    }

    //
    // ReadTag: the next byte that is not padding, or null at the end.
    //
    pub fn read_tag(self: Reader) ?u8 {
        const bytes = self.data();
        var at = self.position();
        while (true) {
            if (at >= bytes.len) {
                self.set_position(at);
                return null;
            }
            const byte = bytes[at];
            at += 1;
            if (byte != tag.padding) {
                self.set_position(at);
                return byte;
            }
        }
    }

    //
    // PeekTag: the next byte that is not padding, without moving past it.
    //
    pub fn peek_tag(self: Reader) ?u8 {
        const bytes = self.data();
        var at = self.position();
        while (at < bytes.len) : (at += 1) {
            if (bytes[at] != tag.padding) {
                return bytes[at];
            }
        }
        return null;
    }

    //
    // ReadVarintLoop<T>: a varint into an unsigned integer of `bits` bits; bits past the
    // type are dropped, and reading stops after the byte that holds its last bits, as V8's
    // loop and its unrolled fast path both do.
    //
    pub fn read_varint(self: Reader, comptime bits: u7) ?u64 {
        const bytes = self.data();
        var at = self.position();
        var number: u64 = 0;
        var shift: u7 = 0;
        while (true) {
            if (at >= bytes.len) {
                return null;
            }
            const byte = bytes[at];
            const has_another = byte & 0x80 != 0;
            if (shift < bits) {
                number |= @as(u64, byte & 0x7F) << @intCast(shift);
                shift += 7;
            } else {
                self.set_position(at);
                return truncate(number, bits);
            }
            at += 1;
            if (!has_another) {
                break;
            }
        }
        self.set_position(at);
        return truncate(number, bits);
    }

    //
    // ReadZigZag<int32_t>.
    //
    pub fn read_zig_zag(self: Reader) ?i32 {
        const unsigned: u32 = @intCast(self.read_varint(32) orelse return null);
        const magnitude: i32 = @bitCast(unsigned >> 1);
        const sign: i32 = -@as(i32, @intCast(unsigned & 1));
        return magnitude ^ sign;
    }

    //
    // ReadDouble: eight bytes in the host's byte order; any NaN reads as the quiet NaN.
    //
    pub fn read_double(self: Reader) ?f64 {
        const bytes = self.read_raw(8) orelse return null;
        var copy: [8]u8 = undefined;
        @memcpy(&copy, bytes);
        const number: f64 = @bitCast(copy);
        if (std.math.isNan(number)) {
            return std.math.nan(f64);
        }
        return number;
    }

    //
    // ReadRawBytes: the next `count` bytes, or null when fewer are left.
    //
    pub fn read_raw(self: Reader, count: u64) ?[]const u8 {
        const bytes = self.data();
        const at = self.position();
        if (at > bytes.len or count > bytes.len - at) {
            return null;
        }
        self.set_position(at + count);
        return bytes[at .. at + count];
    }

    //
    // Gives the next object id and moves the counter on.
    //
    pub fn next_id(self: Reader) u64 {
        const id = context_number(self.rt, self.context, "nextId");
        set_context_number(self.rt, self.context, "nextId", id + 1);
        return id;
    }

    //
    // AddObjectWithID.
    //
    pub fn add_object(self: Reader, id: u64, value: Value) void {
        table_put(self.rt, context_value(self.rt, self.context, "ids"), number_value(@floatFromInt(id)), value);
    }

    //
    // ReadObjectWrapper: reads a value, retrying in V8's broken version 13 mode when
    // reading version 13 data fails without an exception, and throws "Unable to
    // deserialize cloned data." when it fails without one.
    //
    pub fn read_object_wrapper(self: Reader) Thrown!Value {
        const start = self.position();
        if (try self.read_object()) |result| {
            return result;
        }
        if (self.version() == 13) {
            node_shared.state_set(self.rt, self.context, "broken13", value_module.true_value);
            self.set_position(start);
            if (try self.read_object()) |result| {
                return result;
            }
        }
        return throw_plain_error(self.rt, "Unable to deserialize cloned data.");
    }

    //
    // ReadObject: a value, and when it is an ArrayBuffer followed by the view tag, the view
    // over it that follows. Null means the data is not valid.
    //
    pub fn read_object(self: Reader) Thrown!?Value {
        try stack_limit.check_stack(self.rt);
        const result = try self.read_object_internal() orelse return null;
        if (value_module.is_object(result) and object_layout.class_of(result) == .array_buffer) {
            if (self.peek_tag() == tag.array_buffer_view) {
                _ = self.read_tag();
                return self.read_view(result);
            }
        }
        return result;
    }

    //
    // ReadObjectInternal: one value by its tag.
    //
    pub fn read_object_internal(self: Reader) Thrown!?Value {
        const rt = self.rt;
        const read = self.read_tag() orelse return null;
        switch (read) {
            tag.verify_object_count => {
                _ = self.read_varint(32) orelse return null;
                return self.read_object();
            },
            tag.undefined_value => return undefined_value,
            tag.null_value => return value_module.null_value,
            tag.true_value => return value_module.true_value,
            tag.false_value => return value_module.false_value,
            tag.int32 => {
                const number = self.read_zig_zag() orelse return null;
                return number_value(@floatFromInt(number));
            },
            tag.uint32 => {
                const number = self.read_varint(32) orelse return null;
                return number_value(@floatFromInt(number));
            },
            tag.double => {
                const number = self.read_double() orelse return null;
                return number_value(number);
            },
            tag.bigint_value => return self.read_bigint(),
            tag.utf8_string => return self.read_utf8_string(),
            tag.one_byte_string => return self.read_one_byte_string(),
            tag.two_byte_string => return self.read_two_byte_string(),
            tag.object_reference => {
                const id = self.read_varint(32) orelse return null;
                return table_get(rt, context_value(rt, self.context, "ids"), number_value(@floatFromInt(id)));
            },
            tag.begin_js_object => return self.read_js_object(),
            tag.begin_sparse_js_array => return self.read_sparse_array(),
            tag.begin_dense_js_array => return self.read_dense_array(),
            tag.date_value => {
                const time = self.read_double() orelse return null;
                const id = self.next_id();
                const made = date.create_date(rt, runtime_state.intrinsic(rt, .date_prototype), date.time_clip(time));
                self.add_object(id, made);
                return made;
            },
            tag.true_object, tag.false_object, tag.number_object, tag.bigint_object, tag.string_object => {
                return self.read_primitive_wrapper(read);
            },
            tag.regexp_value => return self.read_regexp(),
            tag.begin_js_map => return self.read_collection(true),
            tag.begin_js_set => return self.read_collection(false),
            tag.array_buffer => return self.read_array_buffer(false),
            tag.resizable_array_buffer => return self.read_array_buffer(true),
            // jsn has no immutable ArrayBuffers, so an immutable one reads as an ordinary one.
            tag.immutable_array_buffer => return self.read_array_buffer(false),
            tag.array_buffer_transfer => {
                const id = self.next_id();
                const transfer_id = self.read_varint(32) orelse return null;
                const found = table_get(rt, context_value(rt, self.context, "transfers"), number_value(@floatFromInt(transfer_id))) orelse return null;
                self.add_object(id, found);
                return found;
            },
            tag.shared_array_buffer => {
                // node's delegate gives no SharedArrayBuffer for an id, so V8's default throws.
                _ = self.next_id();
                _ = self.read_varint(32) orelse return null;
                return throw_plain_error(rt, "Unable to deserialize cloned data.");
            },
            tag.error_value => return self.read_error(),
            tag.host_object => return self.read_host_object(),
            tag.shared_object => {
                if (self.version() >= 15) {
                    _ = self.read_varint(32) orelse return null;
                    // node's delegate has no shared value conveyor, so V8's default throws.
                    return throw_plain_error(rt, "Unable to deserialize cloned data.");
                }
                return self.read_unknown();
            },
            else => return self.read_unknown(),
        }
    }

    //
    // An unknown tag: before version 13 every unknown tag went to the host, and from 13 on
    // it is not valid data.
    //
    pub fn read_unknown(self: Reader) Thrown!?Value {
        if (self.version() < 13) {
            self.set_position(self.position() - 1);
            return self.read_host_object();
        }
        return null;
    }

    //
    // ReadString: before version 12 a UTF-8 string, and after it any string value.
    //
    pub fn read_string(self: Reader) Thrown!?Value {
        if (self.version() < 12) {
            return self.read_utf8_string();
        }
        const read = try self.read_object() orelse return null;
        if (!value_module.is_string(read)) {
            return null;
        }
        return read;
    }

    //
    // ReadBigInt: the bitfield and the digits, as BigInt::FromSerializedDigits reads them.
    //
    pub fn read_bigint(self: Reader) ?Value {
        const rt = self.rt;
        const bitfield = self.read_varint(32) orelse return null;
        const byte_length = (bitfield >> 1) & ((1 << 30) - 1);
        const digits = self.read_raw(byte_length) orelse return null;
        const limb_count = (byte_length + 7) / 8;
        const gpa = runtime_state.system_allocator(rt);
        const limbs = gpa.alloc(std.math.big.Limb, @max(limb_count, 1)) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
        defer gpa.free(limbs);
        @memset(limbs, 0);
        for (digits, 0..) |byte, index| {
            limbs[index / 8] |= @as(u64, byte) << @intCast((index % 8) * 8);
        }
        var used = limbs.len;
        while (used > 1 and limbs[used - 1] == 0) {
            used -= 1;
        }
        const negative = bitfield & 1 != 0;
        const number: std.math.big.int.Const = .{ .limbs = limbs[0..used], .positive = !negative };
        return bigint.create_from_const(rt, number);
    }

    //
    // ReadUtf8String: a byte length and the UTF-8 bytes.
    //
    pub fn read_utf8_string(self: Reader) ?Value {
        const length = self.read_varint(32) orelse return null;
        const bytes = self.read_raw(length) orelse return null;
        return string.string_from_wtf8(self.rt, bytes);
    }

    //
    // ReadOneByteString: a length and the Latin-1 units.
    //
    pub fn read_one_byte_string(self: Reader) ?Value {
        const length = self.read_varint(32) orelse return null;
        const bytes = self.read_raw(length) orelse return null;
        return string.string_from_latin1(self.rt, bytes);
    }

    //
    // ReadTwoByteString: a byte length, which must be even, and the units in the host's
    // byte order.
    //
    pub fn read_two_byte_string(self: Reader) ?Value {
        const rt = self.rt;
        const byte_length = self.read_varint(32) orelse return null;
        if (byte_length % 2 != 0) {
            return null;
        }
        const bytes = self.read_raw(byte_length) orelse return null;
        if (byte_length == 0) {
            return string.string_from_latin1(rt, "");
        }
        const cell = string.allocate_string(rt, @intCast(byte_length / 2), true);
        const units = string.utf16_units_of(cell);
        for (units, 0..) |*unit, index| {
            unit.* = @bitCast([2]u8{ bytes[index * 2], bytes[index * 2 + 1] });
        }
        return string.value_of_string(cell);
    }

    //
    // ReadJSObjectProperties: key and value pairs until `end_tag`, each defined as a
    // writable, enumerable and configurable own property, and gives how many there were.
    // A key that is no number or string, or one the object already has, is not valid.
    //
    pub fn read_properties(self: Reader, target: Value, end_tag: u8) Thrown!?u64 {
        const rt = self.rt;
        var count: u64 = 0;
        while (true) : (count += 1) {
            const next = self.peek_tag() orelse return null;
            if (next == end_tag) {
                _ = self.read_tag();
                return count;
            }
            const key_value = try self.read_object() orelse return null;
            if (!value_module.is_number(key_value) and !value_module.is_string(key_value) and !value_module.is_symbol(key_value)) {
                return null;
            }
            const value = try self.read_object() orelse return null;
            const key = try conversions.to_property_key(rt, key_value);
            var descriptor: object.PropertyDescriptor = .{};
            if (try object.get_own_property(rt, target, key, &descriptor)) {
                return null;
            }
            const defined: object.PropertyDescriptor = .{ .value = value, .fields = object.descriptor_field.default_data };
            if (!try object.define_own_property(rt, target, key, &defined)) {
                return null;
            }
        }
    }

    //
    // ReadJSObject: a plain object with its properties, which must number what the end
    // tag says.
    //
    pub fn read_js_object(self: Reader) Thrown!?Value {
        try stack_limit.check_stack(self.rt);
        const id = self.next_id();
        const made = object.create_plain_object(self.rt);
        self.add_object(id, made);
        const count = try self.read_properties(made, tag.end_js_object) orelse return null;
        const expected = self.read_varint(32) orelse return null;
        if (count != expected) {
            return null;
        }
        return made;
    }

    //
    // ReadSparseJSArray: an array of the length given, with its elements and properties as
    // key and value pairs.
    //
    pub fn read_sparse_array(self: Reader) Thrown!?Value {
        const rt = self.rt;
        try stack_limit.check_stack(rt);
        const length = self.read_varint(32) orelse return null;
        const id = self.next_id();
        const made = array.create_array(rt, 0);
        try object.set_property(rt, made, runtime_state.name_value(rt, .length), number_value(@floatFromInt(length)));
        self.add_object(id, made);
        const count = try self.read_properties(made, tag.end_sparse_js_array) orelse return null;
        const expected = self.read_varint(32) orelse return null;
        const expected_length = self.read_varint(32) orelse return null;
        if (count != expected or length != expected_length) {
            return null;
        }
        return made;
    }

    //
    // ReadDenseJSArray: an array of the length given, every element missing until read,
    // the hole tag leaving one missing, then its other properties.
    //
    pub fn read_dense_array(self: Reader) Thrown!?Value {
        const rt = self.rt;
        try stack_limit.check_stack(rt);
        const length = self.read_varint(32) orelse return null;
        if (length > value_array.capacity_max or length > self.remaining()) {
            return null;
        }
        const id = self.next_id();
        const made = array.create_array(rt, length);
        const layout = object_layout.layout_of(object_layout.ArrayObject, made);
        layout.length = length;
        if (length > 0) {
            @memset(value_array.values_of(layout.object.elements)[0..length], value_module.empty_value);
        }
        self.add_object(id, made);
        var index: u64 = 0;
        while (index < length) : (index += 1) {
            if (self.peek_tag() == tag.the_hole) {
                _ = self.read_tag();
                continue;
            }
            const element = try self.read_object() orelse return null;
            if (self.version() < 11 and element == undefined_value) {
                continue;
            }
            if (!array.is_dense(made) or array.length_of(made) <= index) {
                return null;
            }
            array.dense_elements_of(made)[index] = element;
        }
        const count = try self.read_properties(made, tag.end_dense_js_array) orelse return null;
        const expected = self.read_varint(32) orelse return null;
        const expected_length = self.read_varint(32) orelse return null;
        if (count != expected or length != expected_length) {
            return null;
        }
        return made;
    }

    //
    // ReadJSPrimitiveWrapper: a Boolean, Number, BigInt or String object.
    //
    pub fn read_primitive_wrapper(self: Reader, read: u8) Thrown!?Value {
        const rt = self.rt;
        const id = self.next_id();
        var inner: Value = undefined_value;
        switch (read) {
            tag.true_object => inner = value_module.true_value,
            tag.false_object => inner = value_module.false_value,
            tag.number_object => inner = number_value(self.read_double() orelse return null),
            tag.bigint_object => inner = self.read_bigint() orelse return null,
            tag.string_object => inner = try self.read_string() orelse return null,
            else => unreachable,
        }
        const made = conversions.create_wrapper(rt, inner);
        self.add_object(id, made);
        return made;
    }

    //
    // ReadJSRegExp: the pattern and V8's flag number, which must hold only known flags, not
    // the linear flag and not both u and v; a pattern that does not compile throws its
    // SyntaxError, as JSRegExp::New does.
    //
    pub fn read_regexp(self: Reader) Thrown!?Value {
        const rt = self.rt;
        const id = self.next_id();
        const pattern = try self.read_string() orelse return null;
        const raw_flags = self.read_varint(32) orelse return null;
        const bad_flags_mask: u64 = ((~@as(u64, 0)) << regexp_flag_count) | regexp_linear_bit;
        if (raw_flags & bad_flags_mask != 0) {
            return null;
        }
        if (raw_flags & 16 != 0 and raw_flags & 256 != 0) {
            return null;
        }
        var letters: [8]u8 = undefined;
        var count: usize = 0;
        for (regexp_flag_bits) |entry| {
            if (raw_flags & entry.bit != 0) {
                letters[count] = entry.letter;
                count += 1;
            }
        }
        const flags = string.string_from_latin1(rt, letters[0..count]);
        const made = try regexp.create_regexp(rt, runtime_state.intrinsic(rt, .regexp_prototype), pattern, flags);
        self.add_object(id, made);
        return made;
    }

    //
    // ReadJSMap and ReadJSSet: entries added with Map.prototype.set or Set.prototype.add
    // until the end tag, then how many values were read, which must match.
    //
    pub fn read_collection(self: Reader, is_map: bool) Thrown!?Value {
        const rt = self.rt;
        try stack_limit.check_stack(rt);
        const id = self.next_id();
        const prototype = runtime_state.intrinsic_in(rt, .collections, if (is_map) .map_prototype else .set_prototype);
        const made = collections.create_table(rt, if (is_map) .map else .set, prototype);
        self.add_object(id, made);
        const end_tag = if (is_map) tag.end_js_map else tag.end_js_set;
        var length: u64 = 0;
        while (true) {
            const next = self.peek_tag() orelse return null;
            if (next == end_tag) {
                _ = self.read_tag();
                break;
            }
            const key = try self.read_object() orelse return null;
            var value = key;
            if (is_map) {
                value = try self.read_object() orelse return null;
                length += 2;
            } else {
                length += 1;
            }
            table_put(rt, made, key, value);
        }
        const expected = self.read_varint(32) orelse return null;
        if (length != expected) {
            return null;
        }
        return made;
    }

    //
    // ReadJSArrayBuffer: a byte length, the maximum length of a resizable buffer, which
    // must not be below it, and the bytes.
    //
    pub fn read_array_buffer(self: Reader, resizable: bool) Thrown!?Value {
        const rt = self.rt;
        const id = self.next_id();
        const byte_length = self.read_varint(32) orelse return null;
        var max_byte_length = byte_length;
        if (resizable) {
            max_byte_length = self.read_varint(32) orelse return null;
            if (byte_length > max_byte_length) {
                return null;
            }
        }
        if (byte_length > self.remaining()) {
            return null;
        }
        const flags: u64 = if (resizable) buffer_module.buffer_flag.resizable else 0;
        const made = try buffer_module.create_buffer(rt, runtime_state.intrinsic(rt, .array_buffer_prototype), byte_length, max_byte_length, flags);
        const bytes = self.read_raw(byte_length).?;
        @memcpy(buffer_module.bytes_of(buffer_module.buffer_of(made))[0..byte_length], bytes);
        self.add_object(id, made);
        return made;
    }

    //
    // ReadJSArrayBufferView: the view tag, byte offset and byte length, which must lie in
    // the buffer, then from version 14 the flags, which must fit the buffer; a TypedArray's
    // offset and length must be whole elements.
    //
    pub fn read_view(self: Reader, buffer_value: Value) Thrown!?Value {
        const rt = self.rt;
        const buffer = buffer_module.buffer_of(buffer_value);
        const buffer_byte_length: u64 = buffer.byte_length;
        const view_tag = self.read_varint(8) orelse return null;
        const byte_offset = self.read_varint(32) orelse return null;
        const byte_length = self.read_varint(32) orelse return null;
        if (byte_offset > buffer_byte_length or byte_length > buffer_byte_length - byte_offset) {
            return null;
        }
        var flags: u64 = 0;
        const read_flags = self.version() >= 14 or context_value(rt, self.context, "broken13") == value_module.true_value;
        if (read_flags) {
            flags = self.read_varint(32) orelse return null;
        }
        const id = self.next_id();
        const length_tracking = flags & 1 != 0;
        const backed_by_resizable = flags & 2 != 0;
        const resizable = buffer_module.is_resizable(buffer);
        const shared = buffer_module.is_shared(buffer);
        if (backed_by_resizable or length_tracking) {
            if (!resizable) {
                return null;
            }
            if (backed_by_resizable and shared) {
                return null;
            }
        }
        if (resizable and !shared and !backed_by_resizable) {
            return null;
        }
        if (view_tag == data_view_tag) {
            const made = data_view.create_data_view(rt, runtime_state.intrinsic(rt, .data_view_prototype), buffer_value, byte_offset, byte_length, length_tracking);
            self.add_object(id, made);
            return made;
        }
        const element_type = element_type_of_tag(@intCast(view_tag)) orelse return null;
        const size = elements.element_size(element_type);
        if (byte_offset % size != 0 or byte_length % size != 0) {
            return null;
        }
        const prototype = runtime_state.intrinsic_in(rt, .typed_arrays, typed_array_prototype_of(element_type));
        const made = typed_array_object.create_typed_array(rt, prototype, element_type, buffer_value, byte_offset, byte_length / size, length_tracking);
        self.add_object(id, made);
        return made;
    }

    //
    // ReadJSError: the prototype's sub-tag, the message, the stack and the cause, each
    // optional, then the end sub-tag. The error is made without a stack of its own, its
    // stack set to the one read, and the cause defined as a non-enumerable property.
    //
    pub fn read_error(self: Reader) Thrown!?Value {
        const rt = self.rt;
        const id = self.next_id();
        var sub_tag: u8 = @intCast(self.read_varint(8) orelse return null);
        var prototype = runtime_state.intrinsic(rt, .error_prototype);
        const kinds = [_]struct { sub_tag: u8, prototype: runtime_state.Intrinsic }{
            .{ .sub_tag = error_tag.eval_error, .prototype = .eval_error_prototype },
            .{ .sub_tag = error_tag.range_error, .prototype = .range_error_prototype },
            .{ .sub_tag = error_tag.reference_error, .prototype = .reference_error_prototype },
            .{ .sub_tag = error_tag.syntax_error, .prototype = .syntax_error_prototype },
            .{ .sub_tag = error_tag.type_error, .prototype = .type_error_prototype },
            .{ .sub_tag = error_tag.uri_error, .prototype = .uri_error_prototype },
        };
        // Unrolled, so each prototype is named at compile time and keeps only its own area
        // (runtime_state.intrinsic), where intrinsic_of would keep every built-in area.
        inline for (kinds) |kind| {
            if (sub_tag == kind.sub_tag) {
                prototype = runtime_state.intrinsic(rt, kind.prototype);
                sub_tag = @intCast(self.read_varint(8) orelse return null);
                break;
            }
        }
        var message = undefined_value;
        if (sub_tag == error_tag.message) {
            message = try self.read_string() orelse return null;
            sub_tag = @intCast(self.read_varint(8) orelse return null);
        }
        var stack = undefined_value;
        if (sub_tag == error_tag.stack) {
            stack = try self.read_string() orelse return null;
            sub_tag = @intCast(self.read_varint(8) orelse return null);
        }
        const made = try errors.create_error_object(rt, prototype, message);
        errors.set_stack_value(rt, made, stack);
        self.add_object(id, made);
        if (sub_tag == error_tag.cause) {
            const cause = try self.read_object() orelse return null;
            object.define_property_with_attributes(rt, made, define.key_of(rt, "cause"), cause, attribute.writable | attribute.configurable);
            sub_tag = @intCast(self.read_varint(8) orelse return null);
        }
        if (sub_tag != error_tag.end) {
            return null;
        }
        return made;
    }

    //
    // ReadHostObject: whatever the delegate reads: node calls this._readHostObject() when it
    // is a function, which must give an object, and otherwise V8's default delegate throws.
    //
    pub fn read_host_object(self: Reader) Thrown!?Value {
        const rt = self.rt;
        try stack_limit.check_stack(rt);
        const id = self.next_id();
        const read = try node_shared.property(rt, self.this, "_readHostObject");
        if (!object.is_callable(read)) {
            return throw_plain_error(rt, "Unable to deserialize cloned data.");
        }
        const made = try function.call(rt, read, self.this, &.{});
        if (!value_module.is_object(made)) {
            return errors.throw_type_error(rt, "readHostObject must return an object");
        }
        self.add_object(id, made);
        return made;
    }
};

//
// Keeps the low `bits` bits of a varint read into a type of that size.
//
pub fn truncate(number: u64, comptime bits: u7) u64 {
    if (bits >= 64) {
        return number;
    }
    return number & ((@as(u64, 1) << @intCast(bits)) - 1);
}

//
// Returns the element type of V8's ArrayBufferViewTag `view_tag`, or null.
//
pub fn element_type_of_tag(view_tag: u8) ?ElementType {
    for (view_tags, 0..) |known, index| {
        if (known == view_tag) {
            return @enumFromInt(index);
        }
    }
    return null;
}

//
// Returns the prototype intrinsic of a TypedArray of `element_type`.
//
pub fn typed_array_prototype_of(element_type: ElementType) runtime_state.Intrinsic {
    return switch (element_type) {
        .int8 => .int8_array_prototype,
        .uint8 => .uint8_array_prototype,
        .uint8_clamped => .uint8_clamped_array_prototype,
        .int16 => .int16_array_prototype,
        .uint16 => .uint16_array_prototype,
        .int32 => .int32_array_prototype,
        .uint32 => .uint32_array_prototype,
        .float16 => .float16_array_prototype,
        .float32 => .float32_array_prototype,
        .float64 => .float64_array_prototype,
        .big_int64 => .big_int64_array_prototype,
        .big_uint64 => .big_uint64_array_prototype,
    };
}

//
// Returns the Reader of a Deserializer method call, or null when `this` is no Deserializer.
//
pub fn reader_of(rt: *Runtime, call: *const NativeCall) Thrown!?Reader {
    const state = node_shared.state_of(call);
    const context = try context_of(rt, state, deserializer_contexts, call.this) orelse return null;
    return .{ .rt = rt, .state = state, .this = call.this, .context = context };
}

//
// deserializer.readHeader(): reads the version tag and version when the data starts with
// them, and throws when the version is above V8's latest; returns true.
//
pub fn read_header(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const reader = try reader_of(rt, call) orelse return undefined_value;
    const bytes = reader.data();
    const at = reader.position();
    if (at < bytes.len and bytes[at] == tag.version) {
        _ = reader.read_tag();
        const version = reader.read_varint(32);
        if (version == null or version.? > latest_version) {
            return throw_plain_error(rt, "Unable to deserialize cloned data due to invalid or unsupported version.");
        }
        set_context_number(rt, reader.context, "version", version.?);
    }
    // V8's API refuses the legacy formats before version 13, data without a header
    // included, unless the embedder allows them, which node does not.
    if (reader.version() < minimum_non_legacy_version) {
        return throw_plain_error(rt, "Unable to deserialize cloned data due to invalid or unsupported version.");
    }
    return value_module.true_value;
}

//
// deserializer.readValue(): the next value.
//
pub fn read_value(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const reader = try reader_of(rt, call) orelse return undefined_value;
    return reader.read_object_wrapper();
}

//
// deserializer.getWireFormatVersion(): the version readHeader read, or 0.
//
pub fn get_wire_format_version(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const reader = try reader_of(rt, call) orelse return undefined_value;
    return number_value(@floatFromInt(reader.version()));
}

//
// deserializer.transferArrayBuffer(id, arrayBuffer): gives the ArrayBuffer or
// SharedArrayBuffer a transferred buffer with `id` reads as; the id is converted with
// Uint32Value first, then anything else throws ERR_INVALID_ARG_TYPE.
//
pub fn deserializer_transfer_array_buffer(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const reader = try reader_of(rt, call) orelse return undefined_value;
    const id = try conversions.to_uint32(rt, argument(call, 0));
    const buffer = argument(call, 1);
    if (!is_array_buffer(buffer) and !is_shared_array_buffer(buffer)) {
        return throw_invalid_arg_type(rt, "arrayBuffer must be an ArrayBuffer or SharedArrayBuffer");
    }
    table_put(rt, context_value(rt, reader.context, "transfers"), number_value(@floatFromInt(id)), buffer);
    return undefined_value;
}

//
// deserializer.readUint32(): a varint, or Error "ReadUint32() failed".
//
pub fn read_uint32(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const reader = try reader_of(rt, call) orelse return undefined_value;
    const number = reader.read_varint(32) orelse return throw_plain_error(rt, "ReadUint32() failed");
    return number_value(@floatFromInt(number));
}

//
// deserializer.readUint64(): a 64-bit varint as an array of its high and low 32 bits, or
// Error "ReadUint64() failed".
//
pub fn read_uint64(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const reader = try reader_of(rt, call) orelse return undefined_value;
    const number = reader.read_varint(64) orelse return throw_plain_error(rt, "ReadUint64() failed");
    const high: u32 = @intCast(number >> 32);
    const low: u32 = @truncate(number);
    return array.create_array_from(rt, &.{ number_value(@floatFromInt(high)), number_value(@floatFromInt(low)) });
}

//
// deserializer.readDouble(): eight bytes as a double, or Error "ReadDouble() failed".
//
pub fn read_double(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const reader = try reader_of(rt, call) orelse return undefined_value;
    const number = reader.read_double() orelse return throw_plain_error(rt, "ReadDouble() failed");
    return number_value(number);
}

//
// deserializer._readRawBytes(length): moves past `length` bytes, converted with
// IntegerValue, and gives their offset from the start of the data, or throws Error
// "ReadRawBytes() failed" when fewer are left; a negative length is a huge one to node.
//
pub fn read_raw_bytes(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const reader = try reader_of(rt, call) orelse return undefined_value;
    const integer = try conversions.to_integer_or_infinity(rt, argument(call, 0));
    var length: u64 = std.math.maxInt(u64);
    if (integer >= 0 and integer < 18446744073709549568.0) {
        length = @intFromFloat(integer);
    }
    const at = reader.position();
    _ = reader.read_raw(length) orelse return throw_plain_error(rt, "ReadRawBytes() failed");
    return number_value(@floatFromInt(@as(u32, @truncate(at))));
}

test {
    _ = @import("node-v8-serdes.test.zig");
}
