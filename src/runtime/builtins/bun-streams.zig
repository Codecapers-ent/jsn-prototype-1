//
// Makes Bun's functions that read a whole ReadableStream: readableStreamToArray,
// readableStreamToArrayBuffer and readableStreamToFormData, after
// src/jsc/bindings/webcore/streams/BunStreamConsumers.cpp of Bun 1.4.5. The stream is read with
// the runtime's own ReadableStream, and a form with its Response. bun-global.zig calls
// define_streams.
//

const std = @import("std");
const bun_program = @import("bun-program.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const node_buffer = @import("node-buffer.zig");
const node_shared = @import("node-shared.zig");
const node_url = @import("node-url.zig");
const object = @import("../object.zig");
const operators = @import("../operators.zig");
const promise = @import("../promise.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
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
// Defines the three functions on the Bun object.
//
pub fn define_streams(rt: *Runtime, bun: Value, state: Value) Thrown!void {
    bun_program.define_function(rt, bun, "readableStreamToArray", to_array_body, 1, state);
    bun_program.define_function(rt, bun, "readableStreamToArrayBuffer", to_array_buffer_body, 1, state);
    bun_program.define_function(rt, bun, "readableStreamToFormData", to_form_data_body, 1, state);
    const array = try node_shared.read_global(rt, "Array");
    node_shared.state_set(rt, state, "Array", array);
    assert(value_module.is_object(array));
}

//
// Checks the first argument is a ReadableStream, which throws at once, and returns it.
//
pub fn stream_argument(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const stream = argument(call, 0);
    const class = try node_shared.state_get(rt, node_shared.state_of(call), "ReadableStream");
    if (try operators.ordinary_has_instance(rt, class, stream)) {
        return stream;
    }
    const received = try bun_program.described_value(rt, stream);
    defer node_url.allocator_of(rt).free(received);
    const format = "The \"stream\" argument must be of type ReadableStream. Received {s}";
    return bun_program.throw_formatted(rt, .type_error, "ERR_INVALID_ARG_TYPE", format, .{received});
}

//
// Starts reading the stream and returns a promise of the array of its chunks, rejected with
// Bun's ERR_INVALID_STATE when the stream is locked or has been read.
//
pub fn read_chunks(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const stream = try stream_argument(rt, call);
    if (try node_shared.property(rt, stream, "locked") == value_module.true_value) {
        const made = promise.create_intrinsic_promise(rt);
        const message = "Invalid state: ReadableStream is locked";
        const refused = errors.create_error(rt, .type_error, message);
        const code = node_shared.text_value(rt, "ERR_INVALID_STATE");
        define.define_value(rt, refused, "code", code, attribute.default_data);
        promise.reject_promise(rt, made, refused);
        return made;
    }
    const array = try node_shared.state_get(rt, node_shared.state_of(call), "Array");
    return node_shared.call_method(rt, array, "fromAsync", &.{stream});
}

//
// Bun.readableStreamToArray: a promise of the stream's chunks.
//
pub fn to_array_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return read_chunks(rt, call);
}

//
// Bun.readableStreamToArrayBuffer: a promise of the stream's text and bytes in one ArrayBuffer.
//
pub fn to_array_buffer_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const chunks = try read_chunks(rt, call);
    const join = node_shared.make_plain_function(rt, join_body, "", 1, node_shared.state_of(call));
    return node_shared.call_method(rt, chunks, "then", &.{join});
}

//
// Joins an array of chunks, text as UTF-8, into one ArrayBuffer.
//
pub fn join_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const allocator = node_url.allocator_of(rt);
    const chunks = argument(call, 0);
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(allocator);
    const count = try node_shared.array_length(rt, chunks);
    for (0..count) |index| {
        const chunk = try node_shared.array_at(rt, chunks, index);
        if (value_module.is_string(chunk)) {
            const text = node_url.utf8_of_string(rt, chunk);
            defer allocator.free(text);
            bytes.appendSlice(allocator, text) catch node_url.out_of_memory(rt);
        } else {
            if (!bun_program.is_bytes(chunk)) {
                const message = "Expected an ArrayBuffer, ArrayBufferView, or string chunk";
                return errors.throw_type_error(rt, message);
            }
            const part = try node_buffer.bytes_argument(rt, chunk);
            bytes.appendSlice(allocator, part) catch node_url.out_of_memory(rt);
        }
    }
    const made = try bun_program.make_uint8_array_of(rt, bytes.items);
    return node_shared.property(rt, made, "buffer");
}

//
// Bun.readableStreamToFormData: a promise of the form the stream holds, URL-encoded, or
// multipart when the second argument is its boundary.
//
pub fn to_form_data_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const chunks = try read_chunks(rt, call);
    const state = node_shared.make_state(rt);
    const shared = node_shared.state_of(call);
    for ([_][]const u8{"Response"}) |name| {
        node_shared.state_set(rt, state, name, try node_shared.state_get(rt, shared, name));
    }
    node_shared.state_set(rt, state, "contentType", try form_content_type(rt, argument(call, 1)));
    const join = node_shared.make_plain_function(rt, join_body, "", 1, shared);
    const parse = node_shared.make_plain_function(rt, parse_form_body, "", 1, state);
    const joined = try node_shared.call_method(rt, chunks, "then", &.{join});
    return node_shared.call_method(rt, joined, "then", &.{parse});
}

//
// Returns the content type of a form: multipart with the boundary given as text or bytes, and
// URL-encoded when none is given.
//
pub fn form_content_type(rt: *Runtime, boundary: Value) Thrown!Value {
    if (value_module.is_nullish(boundary)) {
        return node_shared.text_value(rt, "application/x-www-form-urlencoded");
    }
    const allocator = node_url.allocator_of(rt);
    const text = try bun_program.string_or_bytes(rt, boundary, "boundary");
    defer allocator.free(text);
    const made = std.fmt.allocPrint(allocator, "multipart/form-data; boundary={s}", .{text}) catch
        node_url.out_of_memory(rt);
    defer allocator.free(made);
    return node_url.value_of_utf8(rt, made);
}

//
// Reads the bytes of a form with Response's formData.
//
pub fn parse_form_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const headers = object.create_plain_object(rt);
    const content_type = try node_shared.state_get(rt, state, "contentType");
    define.define_value(rt, headers, "content-type", content_type, attribute.default_data);
    const options = object.create_plain_object(rt);
    define.define_value(rt, options, "headers", headers, attribute.default_data);
    const class = try node_shared.state_get(rt, state, "Response");
    const response = try function.construct(rt, class, &.{ argument(call, 0), options }, class);
    assert(value_module.is_object(response));
    return node_shared.call_method(rt, response, "formData", &.{});
}
