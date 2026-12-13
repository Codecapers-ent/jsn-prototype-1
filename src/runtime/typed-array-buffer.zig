//
// ArrayBuffer and SharedArrayBuffer storage (ECMA-262 2025 clauses 25.1 and 25.2): the object
// layout, allocation of the zeroed data block, detaching, resizing within maxByteLength and
// copying a byte range. A resizable buffer allocates maxByteLength bytes at creation so views keep
// one data address; byte_length says how many are in use. Agents are single-threaded, so a shared
// buffer is a buffer that is never detached and only grows.
//

const std = @import("std");
const errors = @import("errors.zig");
const heap_module = @import("heap.zig");
const object = @import("object.zig");
const object_layout = @import("object-layout.zig");
const runtime_state = @import("runtime-state.zig");
const value_module = @import("value.zig");

const assert = std.debug.assert;
const Object = object_layout.Object;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;

//
// The largest byte length a buffer may have: 2^53 - 1 by the spec, capped where allocation fails.
//
pub const byte_length_max: u64 = 1 << 32;

//
// The bits of an ArrayBufferObject's flags.
//
pub const buffer_flag = struct {
    //
    // The buffer was created with maxByteLength.
    //
    pub const resizable: u64 = 1 << 0;

    //
    // The buffer was detached (transferred); its data is gone.
    //
    pub const detached: u64 = 1 << 1;

    //
    // The buffer is a SharedArrayBuffer.
    //
    pub const shared: u64 = 1 << 2;
};

//
// An ArrayBuffer or SharedArrayBuffer object.
//
pub const ArrayBufferObject = extern struct {
    object: Object,

    //
    // The byte array cell of the data block, or 0 when the buffer holds no bytes or is detached.
    //
    data: u64,

    //
    // [[ArrayBufferByteLength]]: the bytes in use.
    //
    byte_length: u64,

    //
    // [[ArrayBufferMaxByteLength]] of a resizable buffer, else equal to byte_length.
    //
    max_byte_length: u64,

    //
    // The buffer_flag bits.
    //
    flags: u64,
};

//
// The bytes before a data block's first byte in its byte array cell: the cell header.
//
pub const data_offset: u64 = 8;

//
// Returns the buffer object of a value whose class is array_buffer.
//
pub fn buffer_of(buffer: Value) *ArrayBufferObject {
    assert(object_layout.class_of(buffer) == .array_buffer);
    return @ptrCast(@alignCast(object_layout.object_of(buffer)));
}

//
// Allocates a buffer object with `byte_length` zero bytes, room for `max_byte_length` (at least
// byte_length), and the given flags; throws RangeError when a length is above byte_length_max.
//
pub fn create_buffer(
    rt: *Runtime,
    prototype: Value,
    byte_length: u64,
    max_byte_length: u64,
    flags: u64,
) Thrown!Value {
    assert(max_byte_length >= byte_length);
    if (max_byte_length > byte_length_max) {
        return errors.throw_range_error(rt, "Array buffer allocation failed");
    }
    var data: u64 = 0;
    if (max_byte_length > 0) {
        data = heap_module.allocate_cell(rt, @max(data_offset + max_byte_length, 16), .byte_array);
        const block: [*]u8 = @ptrFromInt(data + data_offset);
        @memset(block[0..max_byte_length], 0);
    }
    const buffer = object.allocate_object(rt, ArrayBufferObject, .array_buffer, prototype);
    buffer.data = data;
    buffer.byte_length = byte_length;
    buffer.max_byte_length = max_byte_length;
    buffer.flags = flags;
    return value_module.from_pointer(value_module.tag_object, @intFromPtr(buffer));
}

//
// Returns the bytes in use of a buffer; empty when it is detached.
//
pub fn bytes_of(buffer: *const ArrayBufferObject) []u8 {
    if (buffer.data == 0) {
        return &.{};
    }
    const block: [*]u8 = @ptrFromInt(buffer.data + data_offset);
    return block[0..buffer.byte_length];
}

//
// Returns whether a buffer is detached (IsDetachedBuffer).
//
pub fn is_detached(buffer: *const ArrayBufferObject) bool {
    return buffer.flags & buffer_flag.detached != 0;
}

//
// Returns whether a buffer is resizable (not IsFixedLengthArrayBuffer).
//
pub fn is_resizable(buffer: *const ArrayBufferObject) bool {
    return buffer.flags & buffer_flag.resizable != 0;
}

//
// Returns whether a buffer is a SharedArrayBuffer.
//
pub fn is_shared(buffer: *const ArrayBufferObject) bool {
    return buffer.flags & buffer_flag.shared != 0;
}

//
// DetachArrayBuffer: drops the data block and sets both lengths to 0.
//
pub fn detach(buffer: *ArrayBufferObject) void {
    assert(!is_shared(buffer));
    buffer.data = 0;
    buffer.byte_length = 0;
    buffer.max_byte_length = 0;
    buffer.flags |= buffer_flag.detached;
}

//
// Sets the length in use of a resizable buffer (ArrayBuffer.prototype.resize after its checks):
// growing zeroes the new bytes, shrinking zeroes the dropped ones so a later grow reads zeros.
//
pub fn set_byte_length(buffer: *ArrayBufferObject, new_length: u64) void {
    assert(is_resizable(buffer));
    assert(new_length <= buffer.max_byte_length);
    if (buffer.data != 0) {
        const block: [*]u8 = @ptrFromInt(buffer.data + data_offset);
        if (new_length < buffer.byte_length) {
            @memset(block[new_length..buffer.byte_length], 0);
        }
    }
    buffer.byte_length = new_length;
}

test {
    _ = @import("typed-array-buffer.test.zig");
}
