//
// The 'advanced' serialization of child_process's IPC channel, as node v26.15.0's
// internalBinding('ipc_serdes') gives it in src/node_ipc_serdes.cc, which
// lib/internal/child_process/serialization.js calls: V8's ValueSerializer and
// ValueDeserializer, node-v8-serdes.zig's Serializer and Deserializer, with node's IPC
// delegate. The wire format is V8's, byte for byte: a 4-byte big-endian payload length,
// the V8 header and the value, with every ArrayBufferView written as a host object tagged
// kArrayBufferViewTag, its lib/v8.js type index (10 for a Buffer), its byte length and its
// bytes, so a Buffer comes back as a Buffer. A node process on the other end of the
// channel reads what jsn writes and the other way round. A Worker, a forked child and a
// cluster worker all exchange their messages this way, as docs/worker-threads.md explains.
//

const std = @import("std");
const buffer_module = @import("../typed-array-buffer.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const node_shared = @import("node-shared.zig");
const node_v8_serdes = @import("node-v8-serdes.zig");
const object = @import("../object.zig");
const operators = @import("../operators.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const undefined_value = value_module.undefined_value;

//
// The tags written before each host object, as node_ipc_serdes.cc defines them.
//
pub const array_buffer_view_tag: f64 = 0;
pub const not_array_buffer_view_tag: f64 = 1;

//
// The host object type index of a Buffer, as lib/v8.js's arrayBufferViewTypeToIndex gives
// it; the other views have the index of their class tag below.
//
pub const buffer_index: f64 = 10;

//
// The class tags of the views GetViewTypeIndex knows, with their type index and the bytes
// each element takes, which MakeView divides the byte length by.
//
pub const view_types = [_]struct { tag: []const u8, index: f64, element_size: f64 }{
    .{ .tag = "[object Int8Array]", .index = 0, .element_size = 1 },
    .{ .tag = "[object Uint8Array]", .index = 1, .element_size = 1 },
    .{ .tag = "[object Uint8ClampedArray]", .index = 2, .element_size = 1 },
    .{ .tag = "[object Int16Array]", .index = 3, .element_size = 2 },
    .{ .tag = "[object Uint16Array]", .index = 4, .element_size = 2 },
    .{ .tag = "[object Int32Array]", .index = 5, .element_size = 4 },
    .{ .tag = "[object Uint32Array]", .index = 6, .element_size = 4 },
    .{ .tag = "[object Float32Array]", .index = 7, .element_size = 4 },
    .{ .tag = "[object Float64Array]", .index = 8, .element_size = 8 },
    .{ .tag = "[object DataView]", .index = 9, .element_size = 1 },
    .{ .tag = "[object BigInt64Array]", .index = 11, .element_size = 8 },
    .{ .tag = "[object BigUint64Array]", .index = 12, .element_size = 8 },
    .{ .tag = "[object Float16Array]", .index = 13, .element_size = 2 },
};

//
// The global constructor name of each view type index, for MakeView.
//
pub const view_constructors = [_]struct { index: f64, name: []const u8 }{
    .{ .index = 0, .name = "Int8Array" },      .{ .index = 1, .name = "Uint8Array" },
    .{ .index = 2, .name = "Uint8ClampedArray" }, .{ .index = 3, .name = "Int16Array" },
    .{ .index = 4, .name = "Uint16Array" },    .{ .index = 5, .name = "Int32Array" },
    .{ .index = 6, .name = "Uint32Array" },    .{ .index = 7, .name = "Float32Array" },
    .{ .index = 8, .name = "Float64Array" },   .{ .index = 9, .name = "DataView" },
    .{ .index = 11, .name = "BigInt64Array" }, .{ .index = 12, .name = "BigUint64Array" },
    .{ .index = 13, .name = "Float16Array" },
};

//
// Makes the codec's state: the Serializer and Deserializer constructors node-v8-serdes.zig
// makes over it, with Uint8Array as the class releaseBuffer makes its result with, since the
// result is only written to the channel, and the ERR_INVALID_STATE constructor the delegate
// throws.
//
pub fn make_state(rt: *Runtime, invalid_state: Value) Thrown!Value {
    const state = node_shared.make_state(rt);
    node_shared.state_set(rt, state, "FastBuffer", try node_shared.read_global(rt, "Uint8Array"));
    node_shared.state_set(rt, state, "ERR_INVALID_STATE", invalid_state);
    node_shared.state_set(rt, state, "Serializer", try node_v8_serdes.make_serializer_class(rt, state));
    node_shared.state_set(rt, state, "Deserializer", try node_v8_serdes.make_deserializer_class(rt, state));
    assert(value_module.is_object(state));
    return state;
}

//
// Serialize(message, Buffer): the 4-byte length placeholder, V8's header and the value, with
// the payload length written into the placeholder, appended to `out`.
//
pub fn serialize(rt: *Runtime, state: Value, message: Value, out: *std.ArrayList(u8)) Thrown!void {
    const gpa = runtime_state.system_allocator(rt);
    const constructor = try node_shared.state_get(rt, state, "Serializer");
    const serializer = try function.construct(rt, constructor, &.{}, constructor);
    const write_host = node_shared.make_plain_function(rt, write_host_object, "_writeHostObject", 1, state);
    try node_shared.set_property(rt, serializer, "_writeHostObject", write_host);
    const clone_error = node_shared.make_plain_function(rt, get_data_clone_error, "_getDataCloneError", 1, state);
    try node_shared.set_property(rt, serializer, "_getDataCloneError", clone_error);
    _ = try node_shared.call_method(rt, serializer, "_setTreatArrayBufferViewsAsHostObjects", &.{value_module.true_value});
    const uint8_array = try node_shared.read_global(rt, "Uint8Array");
    const placeholder = try function.construct(rt, uint8_array, &.{value_module.from_number(4)}, uint8_array);
    _ = try node_shared.call_method(rt, serializer, "writeRawBytes", &.{placeholder});
    _ = try node_shared.call_method(rt, serializer, "writeHeader", &.{});
    _ = try node_shared.call_method(rt, serializer, "writeValue", &.{message});
    const released = try node_shared.call_method(rt, serializer, "releaseBuffer", &.{});
    const bytes = view_bytes(released);
    assert(bytes.len >= 4);
    const start = out.items.len;
    out.appendSlice(gpa, bytes) catch return errors.throw_type_error(rt, "Out of memory");
    std.mem.writeInt(u32, out.items[start..][0..4], @intCast(bytes.len - 4), .big);
}

//
// Deserialize(view): V8's header and the value read from `bytes`, a message's payload
// without its length, through a Deserializer over a copy of the bytes, so the views a
// message holds stay valid after the read buffer moves on.
//
pub fn deserialize(rt: *Runtime, state: Value, bytes: []const u8) Thrown!Value {
    const prototype = runtime_state.intrinsic(rt, .array_buffer_prototype);
    const memory = try buffer_module.create_buffer(rt, prototype, bytes.len, bytes.len, 0);
    @memcpy(buffer_module.bytes_of(buffer_module.buffer_of(memory))[0..bytes.len], bytes);
    const uint8_array = try node_shared.read_global(rt, "Uint8Array");
    const view = try function.construct(rt, uint8_array, &.{memory}, uint8_array);
    const constructor = try node_shared.state_get(rt, state, "Deserializer");
    const deserializer = try function.construct(rt, constructor, &.{view}, constructor);
    const read_host = node_shared.make_plain_function(rt, read_host_object, "_readHostObject", 0, state);
    try node_shared.set_property(rt, deserializer, "_readHostObject", read_host);
    _ = try node_shared.call_method(rt, deserializer, "readHeader", &.{});
    return node_shared.call_method(rt, deserializer, "readValue", &.{});
}

//
// The bytes a Uint8Array covers.
//
pub fn view_bytes(view: Value) []const u8 {
    const typed = @import("../typed-array-object.zig");
    const record = typed.typed_array_of(view);
    const all = buffer_module.bytes_of(buffer_module.buffer_of(record.buffer));
    // A Uint8Array's elements are bytes, so its length is its byte length.
    return all[record.byte_offset..][0..record.array_length];
}

//
// ThrowDataCloneError: IPCSerializerDelegate throws a plain Error with the message.
//
pub fn get_data_clone_error(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const error_constructor = try node_shared.read_global(rt, "Error");
    return function.construct(rt, error_constructor, &.{argument(call, 0)}, error_constructor);
}

//
// IPCSerializerDelegate::WriteHostObject: a view is written with kArrayBufferViewTag, its
// type index (a Buffer is told by `view.constructor === Buffer`), its byte length and its
// bytes, and a view of no known type throws ERR_INVALID_STATE "Unserializable host object".
// Any other host object is written with kNotArrayBufferViewTag and a copy of its own
// enumerable properties, as `writeValue({ ...object })` wrote it.
//
pub fn write_host_object(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const host = argument(call, 0);
    const this = call.this;
    const array_buffer = try node_shared.read_global(rt, "ArrayBuffer");
    const is_view = try node_shared.call_method(rt, array_buffer, "isView", &.{host});
    if (is_view != value_module.true_value) {
        _ = try node_shared.call_method(rt, this, "writeUint32", &.{value_module.from_number(not_array_buffer_view_tag)});
        // GetOwnPropertyNames with V8's default filter: the own enumerable string keys.
        const object_constructor = try node_shared.read_global(rt, "Object");
        const keys = try node_shared.call_method(rt, object_constructor, "keys", &.{host});
        const copy = object.create_plain_object(rt);
        var position: u64 = 0;
        while (position < try node_shared.array_length(rt, keys)) : (position += 1) {
            const key = try node_shared.array_at(rt, keys, position);
            const value = try object.get_property(rt, host, key);
            try object.create_data_property_or_throw(rt, copy, key, value);
        }
        _ = try node_shared.call_method(rt, this, "writeValue", &.{copy});
        return undefined_value;
    }
    _ = try node_shared.call_method(rt, this, "writeUint32", &.{value_module.from_number(array_buffer_view_tag)});
    var type_index: ?f64 = null;
    const buffer = try node_shared.read_global(rt, "Buffer");
    if (try node_shared.property(rt, host, "constructor") == buffer) {
        type_index = buffer_index;
    } else {
        const to_string = runtime_state.intrinsic(rt, .object_prototype_to_string);
        const tag = try function.call(rt, to_string, host, &.{});
        for (view_types) |entry| {
            if (value_module.is_string(tag) and string.equals_latin1(rt, tag, entry.tag)) {
                type_index = entry.index;
            }
        }
    }
    const index = type_index orelse {
        const invalid = try node_shared.state_get(rt, state, "ERR_INVALID_STATE");
        return node_shared.throw_node_error(rt, invalid, &.{node_shared.text_value(rt, "Unserializable host object")});
    };
    const byte_length = try node_shared.property(rt, host, "byteLength");
    _ = try node_shared.call_method(rt, this, "writeUint32", &.{value_module.from_number(index)});
    _ = try node_shared.call_method(rt, this, "writeUint32", &.{byte_length});
    const uint8_array = try node_shared.read_global(rt, "Uint8Array");
    const bytes = try function.construct(rt, uint8_array, &.{
        try node_shared.property(rt, host, "buffer"),
        try node_shared.property(rt, host, "byteOffset"),
        byte_length,
    }, uint8_array);
    _ = try node_shared.call_method(rt, this, "writeRawBytes", &.{bytes});
    return undefined_value;
}

//
// IPCDeserializerDelegate::ReadHostObject: kNotArrayBufferViewTag reads the value, which
// must be an object, and kArrayBufferViewTag reads the type index, the byte length and the
// bytes, and gives a view of the type over the deserializer's memory when the offset suits
// the element size, or over an aligned copy. Any other tag, or a type index no view has,
// throws ERR_INVALID_STATE.
//
pub fn read_host_object(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const this = call.this;
    const invalid = try node_shared.state_get(rt, state, "ERR_INVALID_STATE");
    const tag = try node_shared.call_method(rt, this, "readUint32", &.{});
    const tag_number = if (value_module.is_number(tag)) value_module.to_number_unchecked(tag) else -1;
    if (tag_number == not_array_buffer_view_tag) {
        const value = try node_shared.call_method(rt, this, "readValue", &.{});
        if (!value_module.is_object(value)) {
            return node_shared.throw_node_error(rt, invalid, &.{node_shared.text_value(rt, "Host object must be an object")});
        }
        return value;
    }
    if (tag_number != array_buffer_view_tag) {
        return node_shared.throw_node_error(rt, invalid, &.{node_shared.text_value(rt, "Invalid host object tag")});
    }
    const type_index = try node_shared.call_method(rt, this, "readUint32", &.{});
    const byte_length = try node_shared.call_method(rt, this, "readUint32", &.{});
    const offset = try node_shared.call_method(rt, this, "_readRawBytes", &.{byte_length});
    const index = value_module.to_number_unchecked(type_index);
    var element_size: f64 = 1;
    for (view_types) |entry| {
        if (entry.index == index) {
            element_size = entry.element_size;
        }
    }
    const source = try node_shared.property(rt, this, "buffer");
    const memory = try node_shared.property(rt, source, "buffer");
    const start = try operators.add(rt, try node_shared.property(rt, source, "byteOffset"), offset);
    const length = value_module.to_number_unchecked(byte_length);
    if (@mod(value_module.to_number_unchecked(start), element_size) == 0) {
        return make_view(rt, invalid, index, memory, start, length, element_size);
    }
    const prototype = runtime_state.intrinsic(rt, .array_buffer_prototype);
    const size: usize = @intFromFloat(length);
    const copy = try buffer_module.create_buffer(rt, prototype, size, size, 0);
    const from: usize = @intFromFloat(value_module.to_number_unchecked(start));
    const all = buffer_module.bytes_of(buffer_module.buffer_of(memory));
    @memcpy(buffer_module.bytes_of(buffer_module.buffer_of(copy))[0..size], all[from..][0..size]);
    return make_view(rt, invalid, index, copy, value_module.from_number(0), length, element_size);
}

//
// MakeView: the view of type index `index` over `memory` from `start`, holding `length`
// bytes; a Buffer for index 10, and ERR_INVALID_STATE for an index no view has.
//
pub fn make_view(
    rt: *Runtime,
    invalid: Value,
    index: f64,
    memory: Value,
    start: Value,
    length: f64,
    element_size: f64,
) Thrown!Value {
    if (index == buffer_index) {
        const buffer = try node_shared.read_global(rt, "Buffer");
        return node_shared.call_method(rt, buffer, "from", &.{ memory, start, value_module.from_number(length) });
    }
    for (view_constructors) |entry| {
        if (entry.index != index) {
            continue;
        }
        const constructor = try node_shared.read_global(rt, entry.name);
        var count = @floor(length / element_size);
        if (index == 9) {
            count = length;
        }
        return function.construct(rt, constructor, &.{ memory, start, value_module.from_number(count) }, constructor);
    }
    return node_shared.throw_node_error(rt, invalid, &.{node_shared.text_value(rt, "Invalid host object type index")});
}
