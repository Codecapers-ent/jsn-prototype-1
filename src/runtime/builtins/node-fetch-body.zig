//
// undici's lib/web/fetch/body.js, as node v26.15.0 bundles it, with the parts of
// lib/web/fetch/util.js it calls (fullyReadBody, readAllBytes, readableStreamClose): body
// extraction from each kind of BodyInit, cloning by tee, the body mixin (arrayBuffer,
// blob, bytes, formData, json, text, textStream) and consuming a body. A body is a plain
// object with undici's fields: stream, source and length. The ReadableStream undici makes
// for a string, bytes or FormData has native start, pull and cancel functions here, each
// holding the body's context in a slot, where undici's are closures. docs/fetch.md
// explains the design.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const data_url = @import("node-fetch-data-url.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const node_fetch_formdata = @import("node-fetch-formdata.zig");
const node_fetch_headers = @import("node-fetch-headers.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");
const webidl = @import("node-webidl.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const NativeBody = define.NativeBody;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const undefined_value = value_module.undefined_value;
const null_value = value_module.null_value;
const true_value = value_module.true_value;
const false_value = value_module.false_value;

//
// A native function holding the module state in slot 0 and a context in slot 1, as
// undici's closures hold what they captured.
//
pub fn closure(rt: *Runtime, comptime body: NativeBody, name: []const u8, length: u32, state: Value, context: Value) Value {
    const made = define.create_function(rt, body, node_shared.text_value(rt, if (name.len == 0) "" else name), length);
    define.slots_of(made)[0] = state;
    define.slots_of(made)[1] = context;
    return made;
}

//
// The context slot of a closure.
//
pub fn context_of(call: *const NativeCall) Value {
    return define.slots_of(call.callee)[1];
}

//
// A global or module value the fetch module keeps in its state.
//
pub fn held(rt: *Runtime, state: Value, name: []const u8) Thrown!Value {
    return node_shared.state_get(rt, state, name);
}

//
// webidl.is.ReadableStream: ReadableStream[Symbol.hasInstance], read off Function.prototype.
//
pub fn is_readable_stream(rt: *Runtime, state: Value, value: Value) Thrown!bool {
    return node_fetch_formdata.is_instance(rt, state, "ReadableStream", value);
}

//
// webidl.is.URLSearchParams.
//
pub fn is_url_search_params(rt: *Runtime, state: Value, value: Value) Thrown!bool {
    return node_fetch_formdata.is_instance(rt, state, "URLSearchParams", value);
}

//
// webidl.is.BufferSource: an ArrayBuffer, or a view of one.
//
pub fn is_buffer_source(rt: *Runtime, state: Value, value: Value) Thrown!bool {
    const types = try held(rt, state, "types");
    if (conversions.to_boolean(try node_shared.call_method(rt, types, "isArrayBuffer", &.{value}))) {
        return true;
    }
    const array_buffer = try node_shared.read_global(rt, "ArrayBuffer");
    if (!conversions.to_boolean(try node_shared.call_method(rt, array_buffer, "isView", &.{value}))) {
        return false;
    }
    return conversions.to_boolean(try node_shared.call_method(rt, types, "isArrayBuffer", &.{try node_shared.property(rt, value, "buffer")}));
}

//
// util.isDisturbed and stream.isErrored, from node:stream.
//
pub fn is_disturbed(rt: *Runtime, state: Value, stream: Value) Thrown!bool {
    return conversions.to_boolean(try function.call(rt, try held(rt, state, "isDisturbed"), undefined_value, &.{stream}));
}

pub fn is_errored(rt: *Runtime, state: Value, stream: Value) Thrown!bool {
    return conversions.to_boolean(try function.call(rt, try held(rt, state, "isErrored"), undefined_value, &.{stream}));
}

//
// webidl.util.getCopyOfBytesHeldByBufferSource: a new Uint8Array with the bytes, empty
// when the buffer is detached.
//
pub fn copy_of_buffer_source(rt: *Runtime, state: Value, source: Value) Thrown!Value {
    const types = try held(rt, state, "types");
    var buffer = source;
    var offset = value_module.from_number(0);
    var length: Value = undefined;
    if (conversions.to_boolean(try node_shared.call_method(rt, types, "isTypedArray", &.{source})) or
        conversions.to_boolean(try node_shared.call_method(rt, types, "isDataView", &.{source})))
    {
        buffer = try node_shared.property(rt, source, "buffer");
        offset = try node_shared.property(rt, source, "byteOffset");
        length = try node_shared.property(rt, source, "byteLength");
    } else {
        length = try node_shared.property(rt, source, "byteLength");
    }
    const uint8 = try node_shared.read_global(rt, "Uint8Array");
    if (conversions.to_boolean(try node_shared.property(rt, buffer, "detached"))) {
        return function.construct(rt, uint8, &.{value_module.from_number(0)}, uint8);
    }
    const bytes = try function.construct(rt, uint8, &.{length}, uint8);
    const view = try function.construct(rt, uint8, &.{ buffer, offset, length }, uint8);
    _ = try node_shared.call_method(rt, bytes, "set", &.{view});
    return bytes;
}

//
// The text/plain encoding of a string, TextEncoder's encode.
//
pub fn encode_text(rt: *Runtime, state: Value, text: Value) Thrown!Value {
    return node_shared.call_method(rt, try held(rt, state, "textEncoder"), "encode", &.{text});
}

//
// A { stream, source, length } body.
//
pub fn make_body(rt: *Runtime, stream: Value, source: Value, length: Value) Thrown!Value {
    const body = object.create_plain_object(rt);
    try node_shared.set_property(rt, body, "stream", stream);
    try node_shared.set_property(rt, body, "source", source);
    try node_shared.set_property(rt, body, "length", length);
    return body;
}

//
// The result of extractBody: the body and its type, null when it has none.
//
pub const Extracted = struct { body: Value, type: Value };

//
// extractBody: makes the stream for the object (the stream itself, a Blob's stream, or a
// byte stream over its source), then the source, length and type of each kind of body.
//
pub fn extract_body(rt: *Runtime, state: Value, given: Value, keepalive: bool) Thrown!Extracted {
    var stream = null_value;
    const context = object.create_plain_object(rt);
    try node_shared.set_property(rt, context, "action", null_value);
    if (try is_readable_stream(rt, state, given)) {
        stream = given;
    } else if (try node_fetch_formdata.is_instance(rt, state, "Blob", given)) {
        stream = try node_shared.call_method(rt, given, "stream", &.{});
    } else {
        const readable = try held(rt, state, "ReadableStream");
        const source_object = object.create_plain_object(rt);
        try node_shared.set_property(rt, source_object, "start", closure(rt, body_start, "start", 0, state, context));
        try node_shared.set_property(rt, source_object, "pull", closure(rt, body_pull, "pull", 1, state, context));
        try node_shared.set_property(rt, source_object, "cancel", closure(rt, body_cancel, "cancel", 1, state, context));
        try node_shared.set_property(rt, source_object, "type", node_shared.text_value(rt, "bytes"));
        stream = try function.construct(rt, readable, &.{source_object}, readable);
    }
    try node_shared.set_property(rt, context, "stream", stream);
    assert(try is_readable_stream(rt, state, stream));
    var source = null_value;
    var length = null_value;
    var kind = null_value;
    if (value_module.is_string(given)) {
        source = given;
        kind = node_shared.text_value(rt, "text/plain;charset=UTF-8");
    } else if (try is_url_search_params(rt, state, given)) {
        source = try conversions.to_string(rt, given);
        kind = node_shared.text_value(rt, "application/x-www-form-urlencoded;charset=UTF-8");
    } else if (try is_buffer_source(rt, state, given)) {
        source = try copy_of_buffer_source(rt, state, given);
    } else if (try node_fetch_formdata.is_form_data(rt, state, given)) {
        const parts = try form_data_parts(rt, state, given);
        length = try node_shared.property(rt, parts, "length");
        source = given;
        try node_shared.set_property(rt, context, "action", node_shared.text_value(rt, "parts"));
        try node_shared.set_property(rt, context, "parts", try node_shared.property(rt, parts, "parts"));
        try node_shared.set_property(rt, context, "partIndex", value_module.from_number(0));
        try node_shared.set_property(rt, context, "reader", null_value);
        const boundary = try node_fetch_formdata.get_boundary(rt, state, given);
        kind = try string.concat(rt, node_shared.text_value(rt, "multipart/form-data; boundary="), boundary);
    } else if (try node_fetch_formdata.is_instance(rt, state, "Blob", given)) {
        source = given;
        length = try node_shared.property(rt, given, "size");
        const blob_type = try node_shared.property(rt, given, "type");
        if (conversions.to_boolean(blob_type)) {
            kind = blob_type;
        }
    } else if (value_module.is_object(given) and node_shared.is_function_value(rt, try object.get_property(rt, given, runtime_state.well_known_symbol(rt, .async_iterator)))) {
        if (keepalive) {
            return errors.throw_type_error(rt, "keepalive");
        }
        if (try is_disturbed(rt, state, given) or conversions.to_boolean(try node_shared.property(rt, given, "locked"))) {
            return errors.throw_type_error(rt, "Response body object should not be disturbed or locked");
        }
        if (try is_readable_stream(rt, state, given)) {
            stream = given;
        } else {
            stream = try stream_from_async_iterable(rt, state, given);
        }
    }
    const types = try held(rt, state, "types");
    if (value_module.is_string(source) or conversions.to_boolean(try node_shared.call_method(rt, types, "isUint8Array", &.{source}))) {
        try node_shared.set_property(rt, context, "action", node_shared.text_value(rt, "source"));
        try node_shared.set_property(rt, context, "source", source);
        if (value_module.is_string(source)) {
            const buffer = try held(rt, state, "Buffer");
            length = try node_shared.call_method(rt, buffer, "byteLength", &.{source});
        } else {
            length = try node_shared.property(rt, source, "length");
        }
    }
    return .{ .body = try make_body(rt, stream, source, length), .type = kind };
}

//
// The multipart/form-data parts of a FormData, as extractBody builds blobParts: each
// string entry encoded whole, each file entry as its header, the file and CRLF, and the
// closing boundary, with the total length, or null when a part's size is unknown.
//
pub fn form_data_parts(rt: *Runtime, state: Value, form: Value) Thrown!Value {
    const gpa = runtime_state.system_allocator(rt);
    const boundary = try node_fetch_formdata.get_boundary(rt, state, form);
    const parts = node_shared.make_array(rt);
    var length: f64 = 0;
    var unknown_size = false;
    const uint8 = try node_shared.read_global(rt, "Uint8Array");
    const crlf_values = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, crlf_values, value_module.from_number(13));
    _ = try node_shared.array_push(rt, crlf_values, value_module.from_number(10));
    const crlf = try function.construct(rt, uint8, &.{crlf_values}, uint8);
    const entries = try node_fetch_formdata.get_state(rt, state, form);
    const count = try node_shared.array_length(rt, entries);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const entry = try node_shared.array_at(rt, entries, index);
        const name = try node_shared.property(rt, entry, "name");
        const value = try node_shared.property(rt, entry, "value");
        var text: data_url.Units = .empty;
        defer text.deinit(gpa);
        data_url.push_ascii(rt, &text, "--");
        try push_value(rt, &text, boundary);
        data_url.push_ascii(rt, &text, "\r\nContent-Disposition: form-data; name=\"");
        try push_escaped(rt, &text, name, true);
        data_url.push_ascii(rt, &text, "\"");
        if (value_module.is_string(value)) {
            data_url.push_ascii(rt, &text, "\r\n\r\n");
            try push_normalized(rt, &text, value);
            data_url.push_ascii(rt, &text, "\r\n");
            const chunk = try encode_text(rt, state, data_url.string_of(rt, text.items));
            _ = try node_shared.array_push(rt, parts, chunk);
            length += value_module.to_number_unchecked(try node_shared.property(rt, chunk, "byteLength"));
        } else {
            const file_name = try node_shared.property(rt, value, "name");
            if (conversions.to_boolean(file_name)) {
                data_url.push_ascii(rt, &text, "; filename=\"");
                try push_escaped(rt, &text, try conversions.to_string(rt, file_name), false);
                data_url.push_ascii(rt, &text, "\"");
            }
            data_url.push_ascii(rt, &text, "\r\nContent-Type: ");
            const file_type = try node_shared.property(rt, value, "type");
            if (conversions.to_boolean(file_type)) {
                try push_value(rt, &text, try conversions.to_string(rt, file_type));
            } else {
                data_url.push_ascii(rt, &text, "application/octet-stream");
            }
            data_url.push_ascii(rt, &text, "\r\n\r\n");
            const chunk = try encode_text(rt, state, data_url.string_of(rt, text.items));
            _ = try node_shared.array_push(rt, parts, chunk);
            _ = try node_shared.array_push(rt, parts, value);
            _ = try node_shared.array_push(rt, parts, crlf);
            const size = try node_shared.property(rt, value, "size");
            if (value_module.is_number(size)) {
                length += value_module.to_number_unchecked(try node_shared.property(rt, chunk, "byteLength")) + value_module.to_number_unchecked(size) + 2;
            } else {
                unknown_size = true;
            }
        }
    }
    var closing: data_url.Units = .empty;
    defer closing.deinit(gpa);
    data_url.push_ascii(rt, &closing, "--");
    try push_value(rt, &closing, boundary);
    data_url.push_ascii(rt, &closing, "--\r\n");
    const chunk = try encode_text(rt, state, data_url.string_of(rt, closing.items));
    _ = try node_shared.array_push(rt, parts, chunk);
    length += value_module.to_number_unchecked(try node_shared.property(rt, chunk, "byteLength"));
    const result = object.create_plain_object(rt);
    try node_shared.set_property(rt, result, "parts", parts);
    try node_shared.set_property(rt, result, "length", if (unknown_size) null_value else value_module.from_number(length));
    return result;
}

fn push_value(rt: *Runtime, out: *data_url.Units, text: Value) Thrown!void {
    const units = data_url.units_copy(rt, text);
    defer runtime_state.system_allocator(rt).free(units);
    data_url.push(rt, out, units);
}

//
// normalizeLinefeeds: CRLF, a lone CR and a lone LF all become CRLF.
//
fn push_normalized(rt: *Runtime, out: *data_url.Units, text: Value) Thrown!void {
    const units = data_url.units_copy(rt, text);
    defer runtime_state.system_allocator(rt).free(units);
    var index: usize = 0;
    while (index < units.len) : (index += 1) {
        const unit = units[index];
        if (unit == '\r') {
            if (index + 1 < units.len and units[index + 1] == '\n') index += 1;
            data_url.push_ascii(rt, out, "\r\n");
        } else if (unit == '\n') {
            data_url.push_ascii(rt, out, "\r\n");
        } else {
            data_url.push_unit(rt, out, unit);
        }
    }
}

//
// formdataEscape, of normalizeLinefeeds(name) for a name and of the value for a filename:
// LF as %0A, CR as %0D and a double quote as %22.
//
fn push_escaped(rt: *Runtime, out: *data_url.Units, text: Value, normalize: bool) Thrown!void {
    var normalized: data_url.Units = .empty;
    defer normalized.deinit(runtime_state.system_allocator(rt));
    if (normalize) {
        try push_normalized(rt, &normalized, text);
    } else {
        try push_value(rt, &normalized, text);
    }
    for (normalized.items) |unit| {
        switch (unit) {
            '\n' => data_url.push_ascii(rt, out, "%0A"),
            '\r' => data_url.push_ascii(rt, out, "%0D"),
            '"' => data_url.push_ascii(rt, out, "%22"),
            else => data_url.push_unit(rt, out, unit),
        }
    }
}

//
// The byte stream's start(): nothing.
//
pub fn body_start(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    _ = call;
    return undefined_value;
}

//
// The byte stream's pull(controller): for a string or bytes, enqueues them once, unless
// they are empty or the stream errored, and closes in a microtask; for FormData, reads the
// next part, a chunk or a Blob's next chunk, closing after the last.
//
pub fn body_pull(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const context = context_of(call);
    const controller = argument(call, 0);
    const action = try node_shared.property(rt, context, "action");
    if (value_module.is_string(action) and string.equals_latin1(rt, action, "parts")) {
        return pull_part(rt, state, context, controller);
    }
    const result = if (action == null_value) undefined_value else try node_shared.property(rt, context, "source");
    if (result != undefined_value and result != null_value) {
        const length = try node_shared.property(rt, result, "length");
        const stream = try node_shared.property(rt, context, "stream");
        if (conversions.to_boolean(length) and !try is_errored(rt, state, stream)) {
            var chunk: Value = undefined;
            if (value_module.is_string(result)) {
                chunk = try encode_text(rt, state, result);
            } else {
                const uint8 = try node_shared.read_global(rt, "Uint8Array");
                chunk = try function.construct(rt, uint8, &.{result}, uint8);
            }
            _ = try node_shared.call_method(rt, controller, "enqueue", &.{chunk});
        }
    }
    try queue_close(rt, state, controller);
    return resolved(rt, undefined_value);
}

//
// queueMicrotask(() => readableStreamClose(controller)).
//
pub fn queue_close(rt: *Runtime, state: Value, controller: Value) Thrown!void {
    const queue = try node_shared.read_global(rt, "queueMicrotask");
    _ = try function.call(rt, queue, undefined_value, &.{closure(rt, close_controller, "", 0, state, controller)});
}

pub fn close_controller(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try readable_stream_close(rt, context_of(call));
    return undefined_value;
}

//
// readableStreamClose: closes the controller and responds 0 to its BYOB request, ignoring
// the errors of a stream already closed.
//
pub fn readable_stream_close(rt: *Runtime, controller: Value) Thrown!void {
    _ = node_shared.call_method(rt, controller, "close", &.{}) catch {
        return ignore_closed(rt);
    };
    const request = node_shared.property(rt, controller, "byobRequest") catch return ignore_closed(rt);
    if (request != undefined_value and request != null_value) {
        _ = node_shared.call_method(rt, request, "respond", &.{value_module.from_number(0)}) catch return ignore_closed(rt);
    }
}

fn ignore_closed(rt: *Runtime) Thrown!void {
    const thrown = rt.pending_exception;
    const message = node_shared.property(rt, thrown, "message") catch return error.Thrown;
    rt.pending_exception = thrown;
    if (value_module.is_string(message)) {
        const includes_a = try node_shared.call_method(rt, message, "includes", &.{node_shared.text_value(rt, "Controller is already closed")});
        const includes_b = try node_shared.call_method(rt, message, "includes", &.{node_shared.text_value(rt, "ReadableStream is already closed")});
        if (conversions.to_boolean(includes_a) or conversions.to_boolean(includes_b)) {
            rt.pending_exception = undefined_value;
            return;
        }
    }
    rt.pending_exception = thrown;
    return error.Thrown;
}

//
// A promise resolved with the value.
//
pub fn resolved(rt: *Runtime, value: Value) Thrown!Value {
    const promise_constructor = try node_shared.read_global(rt, "Promise");
    return node_shared.call_method(rt, promise_constructor, "resolve", &.{value});
}

//
// A promise rejected with the value.
//
pub fn rejected(rt: *Runtime, value: Value) Thrown!Value {
    const promise_constructor = try node_shared.read_global(rt, "Promise");
    return node_shared.call_method(rt, promise_constructor, "reject", &.{value});
}

//
// The FormData stream's pull: the async generator of extractBody, which yields each chunk
// part and every chunk of each Blob part's stream; a pull ends once it enqueues a chunk
// that is not empty.
//
pub fn pull_part(rt: *Runtime, state: Value, context: Value, controller: Value) Thrown!Value {
    const promise_constructor = try node_shared.read_global(rt, "Promise");
    const resolvers = try node_shared.call_method(rt, promise_constructor, "withResolvers", &.{});
    const pending = object.create_plain_object(rt);
    try node_shared.set_property(rt, pending, "context", context);
    try node_shared.set_property(rt, pending, "controller", controller);
    try node_shared.set_property(rt, pending, "resolve", try node_shared.property(rt, resolvers, "resolve"));
    try node_shared.set_property(rt, pending, "reject", try node_shared.property(rt, resolvers, "reject"));
    try advance_parts(rt, state, pending);
    return node_shared.property(rt, resolvers, "promise");
}

//
// Moves the FormData pull on: reads the next chunk of the current Blob part, or takes the
// next part, until it can enqueue a chunk or the parts run out.
//
pub fn advance_parts(rt: *Runtime, state: Value, pending: Value) Thrown!void {
    const context = try node_shared.property(rt, pending, "context");
    const controller = try node_shared.property(rt, pending, "controller");
    while (true) {
        const reader = try node_shared.property(rt, context, "reader");
        if (reader != null_value) {
            const read = try node_shared.call_method(rt, reader, "read", &.{});
            _ = try node_shared.call_method(rt, read, "then", &.{
                closure(rt, part_read, "", 1, state, pending),
                closure(rt, part_failed, "", 1, state, pending),
            });
            return;
        }
        const parts = try node_shared.property(rt, context, "parts");
        const index: u64 = @intFromFloat(value_module.to_number_unchecked(try node_shared.property(rt, context, "partIndex")));
        if (index >= try node_shared.array_length(rt, parts)) {
            try queue_close(rt, state, controller);
            _ = try function.call(rt, try node_shared.property(rt, pending, "resolve"), undefined_value, &.{});
            return;
        }
        try node_shared.set_property(rt, context, "partIndex", value_module.from_number(@floatFromInt(index + 1)));
        const part = try node_shared.array_at(rt, parts, index);
        if (conversions.to_boolean(try node_shared.property(rt, part, "stream"))) {
            const part_stream = try node_shared.call_method(rt, part, "stream", &.{});
            try node_shared.set_property(rt, context, "reader", try node_shared.call_method(rt, part_stream, "getReader", &.{}));
            continue;
        }
        if (try enqueue_part(rt, state, context, controller, part)) {
            _ = try function.call(rt, try node_shared.property(rt, pending, "resolve"), undefined_value, &.{});
            return;
        }
    }
}

//
// Enqueues a chunk unless it is empty or the stream errored, as the pull's loop does, and
// returns whether the pull is done.
//
fn enqueue_part(rt: *Runtime, state: Value, context: Value, controller: Value, chunk: Value) Thrown!bool {
    const length = try node_shared.property(rt, chunk, "length");
    const stream = try node_shared.property(rt, context, "stream");
    if (conversions.to_boolean(length) and !try is_errored(rt, state, stream)) {
        const uint8 = try node_shared.read_global(rt, "Uint8Array");
        _ = try node_shared.call_method(rt, controller, "enqueue", &.{try function.construct(rt, uint8, &.{chunk}, uint8)});
        return true;
    }
    return false;
}

pub fn part_read(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const pending = context_of(call);
    const context = try node_shared.property(rt, pending, "context");
    const result = argument(call, 0);
    if (conversions.to_boolean(try node_shared.property(rt, result, "done"))) {
        try node_shared.set_property(rt, context, "reader", null_value);
        try advance_parts(rt, state, pending);
        return undefined_value;
    }
    const controller = try node_shared.property(rt, pending, "controller");
    if (try enqueue_part(rt, state, context, controller, try node_shared.property(rt, result, "value"))) {
        _ = try function.call(rt, try node_shared.property(rt, pending, "resolve"), undefined_value, &.{});
        return undefined_value;
    }
    try advance_parts(rt, state, pending);
    return undefined_value;
}

pub fn part_failed(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const pending = context_of(call);
    _ = try function.call(rt, try node_shared.property(rt, pending, "reject"), undefined_value, &.{argument(call, 0)});
    return undefined_value;
}

//
// The byte stream's cancel(reason): action()[Symbol.asyncIterator]?.().return(reason),
// which for FormData's generator ends it, and for a string or bytes is nothing.
//
pub fn body_cancel(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const context = context_of(call);
    const action = try node_shared.property(rt, context, "action");
    if (value_module.is_string(action) and string.equals_latin1(rt, action, "parts")) {
        const parts = try node_shared.property(rt, context, "parts");
        try node_shared.set_property(rt, context, "partIndex", value_module.from_number(@floatFromInt(try node_shared.array_length(rt, parts))));
        const reader = try node_shared.property(rt, context, "reader");
        try node_shared.set_property(rt, context, "reader", null_value);
        if (reader != null_value) {
            _ = try node_shared.call_method(rt, reader, "cancel", &.{argument(call, 0)});
        }
        const done = object.create_plain_object(rt);
        try node_shared.set_property(rt, done, "value", argument(call, 0));
        try node_shared.set_property(rt, done, "done", true_value);
        return resolved(rt, done);
    }
    if (action == null_value) {
        return errors.throw_type_error(rt, "action is not a function");
    }
    return undefined_value;
}

//
// The stream extractBody makes over an async iterable that is not a ReadableStream:
// ReadableStream.from(object)'s reader, pulled until a chunk that is not empty, each chunk
// a Uint8Array or Buffer.from of it, with a high water mark of 0.
//
pub fn stream_from_async_iterable(rt: *Runtime, state: Value, given: Value) Thrown!Value {
    const readable = try held(rt, state, "ReadableStream");
    const from = try node_shared.call_method(rt, readable, "from", &.{given});
    const context = object.create_plain_object(rt);
    try node_shared.set_property(rt, context, "reader", try node_shared.call_method(rt, from, "getReader", &.{}));
    try node_shared.set_property(rt, context, "cancelled", false_value);
    const source_object = object.create_plain_object(rt);
    try node_shared.set_property(rt, source_object, "pull", closure(rt, iterable_pull, "pull", 1, state, context));
    try node_shared.set_property(rt, source_object, "cancel", closure(rt, iterable_cancel, "cancel", 1, state, context));
    const strategy = object.create_plain_object(rt);
    try node_shared.set_property(rt, strategy, "highWaterMark", value_module.from_number(0));
    return function.construct(rt, readable, &.{ source_object, strategy }, readable);
}

pub fn iterable_pull(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const promise_constructor = try node_shared.read_global(rt, "Promise");
    const resolvers = try node_shared.call_method(rt, promise_constructor, "withResolvers", &.{});
    const pending = object.create_plain_object(rt);
    try node_shared.set_property(rt, pending, "context", context_of(call));
    try node_shared.set_property(rt, pending, "controller", argument(call, 0));
    try node_shared.set_property(rt, pending, "resolve", try node_shared.property(rt, resolvers, "resolve"));
    try node_shared.set_property(rt, pending, "reject", try node_shared.property(rt, resolvers, "reject"));
    try iterable_read(rt, state, pending);
    return node_shared.property(rt, resolvers, "promise");
}

fn iterable_read(rt: *Runtime, state: Value, pending: Value) Thrown!void {
    const context = try node_shared.property(rt, pending, "context");
    const reader = try node_shared.property(rt, context, "reader");
    const read = try node_shared.call_method(rt, reader, "read", &.{});
    _ = try node_shared.call_method(rt, read, "then", &.{
        closure(rt, iterable_chunk, "", 1, state, pending),
        closure(rt, part_failed, "", 1, state, pending),
    });
}

pub fn iterable_chunk(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const pending = context_of(call);
    const context = try node_shared.property(rt, pending, "context");
    const resolve = try node_shared.property(rt, pending, "resolve");
    const result = argument(call, 0);
    if (conversions.to_boolean(try node_shared.property(rt, context, "cancelled"))) {
        _ = try function.call(rt, resolve, undefined_value, &.{});
        return undefined_value;
    }
    const controller = try node_shared.property(rt, pending, "controller");
    if (conversions.to_boolean(try node_shared.property(rt, result, "done"))) {
        _ = try node_shared.call_method(rt, controller, "close", &.{});
        _ = try function.call(rt, resolve, undefined_value, &.{});
        return undefined_value;
    }
    const value = try node_shared.property(rt, result, "value");
    const types = try held(rt, state, "types");
    var bytes = value;
    if (!conversions.to_boolean(try node_shared.call_method(rt, types, "isUint8Array", &.{value}))) {
        bytes = try node_shared.call_method(rt, try held(rt, state, "Buffer"), "from", &.{value});
    }
    if (conversions.to_boolean(try node_shared.property(rt, bytes, "byteLength"))) {
        _ = try node_shared.call_method(rt, controller, "enqueue", &.{bytes});
        _ = try function.call(rt, resolve, undefined_value, &.{});
        return undefined_value;
    }
    try iterable_read(rt, state, pending);
    return undefined_value;
}

pub fn iterable_cancel(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const context = context_of(call);
    try node_shared.set_property(rt, context, "cancelled", true_value);
    return node_shared.call_method(rt, try node_shared.property(rt, context, "reader"), "cancel", &.{argument(call, 0)});
}

//
// safelyExtractBody: a stream must be neither disturbed nor locked.
//
pub fn safely_extract_body(rt: *Runtime, state: Value, given: Value, keepalive: bool) Thrown!Extracted {
    if (try is_readable_stream(rt, state, given)) {
        const assert_function = try held(rt, state, "assert");
        const fresh = !try is_disturbed(rt, state, given);
        _ = try function.call(rt, assert_function, undefined_value, &.{ if (fresh) true_value else false_value, node_shared.text_value(rt, "The body has already been consumed.") });
        const unlocked = !conversions.to_boolean(try node_shared.property(rt, given, "locked"));
        _ = try function.call(rt, assert_function, undefined_value, &.{ if (unlocked) true_value else false_value, node_shared.text_value(rt, "The stream is locked.") });
    }
    return extract_body(rt, state, given, keepalive);
}

//
// cloneBody: tees the stream with ReadableStreamTee(stream, true), keeps one branch and
// gives a body of the other.
//
pub fn clone_body(rt: *Runtime, state: Value, body: Value) Thrown!Value {
    const tee = try held(rt, state, "ReadableStreamTee");
    const branches = try function.call(rt, tee, undefined_value, &.{ try node_shared.property(rt, body, "stream"), true_value });
    try node_shared.set_property(rt, body, "stream", try node_shared.array_at(rt, branches, 0));
    return make_body(rt, try node_shared.array_at(rt, branches, 1), try node_shared.property(rt, body, "source"), try node_shared.property(rt, body, "length"));
}

//
// bodyUnusable: a body whose stream is locked or disturbed.
//
pub fn body_unusable(rt: *Runtime, state: Value, inner: Value) Thrown!bool {
    const body = try node_shared.property(rt, inner, "body");
    if (body == null_value or body == undefined_value) return false;
    const stream = try node_shared.property(rt, body, "stream");
    return conversions.to_boolean(try node_shared.property(rt, stream, "locked")) or try is_disturbed(rt, state, stream);
}

//
// bodyMimeType: the extracted MIME type of the Content-Type header, or null.
//
pub fn body_mime_type(rt: *Runtime, inner: Value) Thrown!?Value {
    const list = try node_shared.property(rt, inner, "headersList");
    return data_url.extract_mime_type(rt, try node_fetch_headers.list_get_text(rt, list, "content-type"));
}

//
// The classes the body mixin serves, each reading its internal state from its own record.
//
pub const BodyOwner = enum(u8) { request, response };

//
// The ways consumeBody converts the bytes it read.
//
pub const Conversion = enum(u8) { blob, array_buffer, text, json, form_data, bytes };

//
// The internal state of a Request or Response, or null when the value is neither of the
// owner's kind; the getter lives in the owner's file and is kept in the state.
//
pub fn internal_state(rt: *Runtime, state: Value, owner: BodyOwner, target: Value) Thrown!?Value {
    const getter = try held(rt, state, if (owner == .request) "getRequestState" else "getResponseState");
    const inner = try function.call(rt, getter, undefined_value, &.{target});
    if (!value_module.is_object(inner)) return null;
    return inner;
}

//
// mixinBody: arrayBuffer, blob, bytes, formData, json, text and textStream on the
// prototype, writable, enumerable and configurable, as Object.assign puts them there.
//
pub fn mixin_body(rt: *Runtime, state: Value, prototype: Value, comptime owner: BodyOwner) void {
    const bodies = MixinBodies(owner);
    node_shared.define_kept_method(rt, prototype, "blob", bodies.blob, 0, state, true, @src());
    node_shared.define_kept_method(rt, prototype, "arrayBuffer", bodies.array_buffer, 0, state, true, @src());
    node_shared.define_kept_method(rt, prototype, "text", bodies.text, 0, state, true, @src());
    node_shared.define_kept_method(rt, prototype, "json", bodies.json, 0, state, true, @src());
    node_shared.define_kept_method(rt, prototype, "formData", bodies.form_data, 0, state, true, @src());
    node_shared.define_kept_method(rt, prototype, "bytes", bodies.bytes, 0, state, true, @src());
    node_shared.define_kept_method(rt, prototype, "textStream", bodies.text_stream, 0, state, true, @src());
}

pub fn MixinBodies(comptime owner: BodyOwner) type {
    return struct {
        pub fn blob(rt: *Runtime, call: *const NativeCall) Thrown!Value {
            return consume_body(rt, node_shared.state_of(call), call.this, owner, .blob);
        }
        pub fn array_buffer(rt: *Runtime, call: *const NativeCall) Thrown!Value {
            return consume_body(rt, node_shared.state_of(call), call.this, owner, .array_buffer);
        }
        pub fn text(rt: *Runtime, call: *const NativeCall) Thrown!Value {
            return consume_body(rt, node_shared.state_of(call), call.this, owner, .text);
        }
        pub fn json(rt: *Runtime, call: *const NativeCall) Thrown!Value {
            return consume_body(rt, node_shared.state_of(call), call.this, owner, .json);
        }
        pub fn form_data(rt: *Runtime, call: *const NativeCall) Thrown!Value {
            return consume_body(rt, node_shared.state_of(call), call.this, owner, .form_data);
        }
        pub fn bytes(rt: *Runtime, call: *const NativeCall) Thrown!Value {
            return consume_body(rt, node_shared.state_of(call), call.this, owner, .bytes);
        }
        pub fn text_stream(rt: *Runtime, call: *const NativeCall) Thrown!Value {
            const state = node_shared.state_of(call);
            const inner = try internal_state(rt, state, owner, call.this) orelse return webidl.throw_illegal_invocation(rt);
            if (try body_unusable(rt, state, inner)) {
                return errors.throw_type_error(rt, "Body is unusable: Body has already been read");
            }
            const body = try node_shared.property(rt, inner, "body");
            const readable = try held(rt, state, "ReadableStream");
            if (body == null_value or body == undefined_value) {
                const holder = object.create_plain_object(rt);
                const source_object = object.create_plain_object(rt);
                try node_shared.set_property(rt, source_object, "start", closure(rt, keep_controller, "start", 1, state, holder));
                try node_shared.set_property(rt, source_object, "pull", closure(rt, resolve_nothing, "pull", 0, state, holder));
                try node_shared.set_property(rt, source_object, "cancel", closure(rt, resolve_nothing, "cancel", 0, state, holder));
                const strategy = object.create_plain_object(rt);
                try node_shared.set_property(rt, strategy, "size", closure(rt, size_one, "size", 0, state, holder));
                const empty = try function.construct(rt, readable, &.{ source_object, strategy }, readable);
                _ = try node_shared.call_method(rt, try node_shared.property(rt, holder, "controller"), "close", &.{});
                return empty;
            }
            const decoder_class = try held(rt, state, "TextDecoderStream");
            const decoder = try function.construct(rt, decoder_class, &.{node_shared.text_value(rt, "UTF-8")}, decoder_class);
            return node_shared.call_method(rt, try node_shared.property(rt, body, "stream"), "pipeThrough", &.{decoder});
        }
    };
}

pub fn keep_controller(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.set_property(rt, context_of(call), "controller", argument(call, 0));
    return undefined_value;
}

pub fn resolve_nothing(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = call;
    return resolved(rt, undefined_value);
}

pub fn size_one(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    _ = call;
    return value_module.from_number(1);
}

//
// consumeBody: brand checks, refuses an unusable body, then reads every byte and converts
// them, resolving the promise with the result or rejecting it with the error.
//
pub fn consume_body(rt: *Runtime, state: Value, target: Value, owner: BodyOwner, conversion: Conversion) Thrown!Value {
    const inner = try internal_state(rt, state, owner, target) orelse {
        return rejected(rt, try webidl.illegal_invocation_error(rt));
    };
    if (try body_unusable(rt, state, inner)) {
        return rejected(rt, errors.create_error(rt, .type_error, "Body is unusable: Body has already been read"));
    }
    const promise_constructor = try node_shared.read_global(rt, "Promise");
    const resolvers = try node_shared.call_method(rt, promise_constructor, "withResolvers", &.{});
    const job = object.create_plain_object(rt);
    try node_shared.set_property(rt, job, "resolve", try node_shared.property(rt, resolvers, "resolve"));
    try node_shared.set_property(rt, job, "reject", try node_shared.property(rt, resolvers, "reject"));
    try node_shared.set_property(rt, job, "inner", inner);
    try node_shared.set_property(rt, job, "conversion", value_module.from_number(@floatFromInt(@intFromEnum(conversion))));
    const body = try node_shared.property(rt, inner, "body");
    if (body == null_value or body == undefined_value) {
        const buffer = try held(rt, state, "Buffer");
        const empty = try node_shared.call_method(rt, buffer, "allocUnsafe", &.{value_module.from_number(0)});
        try success_steps(rt, state, job, empty);
        return node_shared.property(rt, resolvers, "promise");
    }
    try fully_read_body(rt, state, body, job);
    return node_shared.property(rt, resolvers, "promise");
}

//
// consumeBody's successSteps: converts the bytes and resolves, or rejects with what the
// conversion threw.
//
pub fn success_steps(rt: *Runtime, state: Value, job: Value, bytes: Value) Thrown!void {
    const converted = convert_bytes(rt, state, job, bytes) catch {
        const reason = rt.pending_exception;
        rt.pending_exception = undefined_value;
        _ = try function.call(rt, try node_shared.property(rt, job, "reject"), undefined_value, &.{reason});
        return;
    };
    _ = try function.call(rt, try node_shared.property(rt, job, "resolve"), undefined_value, &.{converted});
}

//
// The converters of the body mixin's methods.
//
pub fn convert_bytes(rt: *Runtime, state: Value, job: Value, bytes: Value) Thrown!Value {
    const conversion: Conversion = @enumFromInt(@as(u8, @intFromFloat(value_module.to_number_unchecked(try node_shared.property(rt, job, "conversion")))));
    const inner = try node_shared.property(rt, job, "inner");
    const uint8 = try node_shared.read_global(rt, "Uint8Array");
    switch (conversion) {
        .blob => {
            var mime = node_shared.text_value(rt, "");
            if (try body_mime_type(rt, inner)) |record| {
                mime = try data_url.serialize_mime_type(rt, record);
            }
            const blob_class = try held(rt, state, "Blob");
            const parts = node_shared.make_array(rt);
            _ = try node_shared.array_push(rt, parts, bytes);
            const options = object.create_plain_object(rt);
            try node_shared.set_property(rt, options, "type", mime);
            return function.construct(rt, blob_class, &.{ parts, options }, blob_class);
        },
        .array_buffer => {
            const copy = try function.construct(rt, uint8, &.{bytes}, uint8);
            return node_shared.property(rt, copy, "buffer");
        },
        .text => return utf8_decode_bytes(rt, state, bytes),
        .json => {
            const json = try node_shared.read_global(rt, "JSON");
            return node_shared.call_method(rt, json, "parse", &.{try utf8_decode_bytes(rt, state, bytes)});
        },
        .bytes => return function.construct(rt, uint8, &.{bytes}, uint8),
        .form_data => {
            if (try body_mime_type(rt, inner)) |record| {
                const essence = try node_shared.property(rt, record, "essence");
                if (string.equals_latin1(rt, essence, "multipart/form-data")) {
                    const parser = try held(rt, state, "multipartFormDataParser");
                    const parsed = try function.call(rt, parser, undefined_value, &.{ bytes, record });
                    const form_class = try held(rt, state, "FormData");
                    const form = try function.construct(rt, form_class, &.{}, form_class);
                    try node_fetch_formdata.set_state(rt, state, form, parsed);
                    return form;
                }
                if (string.equals_latin1(rt, essence, "application/x-www-form-urlencoded")) {
                    const params_class = try held(rt, state, "URLSearchParams");
                    const entries = try function.construct(rt, params_class, &.{try conversions.to_string(rt, bytes)}, params_class);
                    const form_class = try held(rt, state, "FormData");
                    const form = try function.construct(rt, form_class, &.{}, form_class);
                    const array_constructor = try node_shared.read_global(rt, "Array");
                    const pairs = try node_shared.call_method(rt, array_constructor, "from", &.{entries});
                    const count = try node_shared.array_length(rt, pairs);
                    var index: u64 = 0;
                    while (index < count) : (index += 1) {
                        const pair = try node_shared.array_at(rt, pairs, index);
                        _ = try node_shared.call_method(rt, form, "append", &.{ try node_shared.array_at(rt, pair, 0), try node_shared.array_at(rt, pair, 1) });
                    }
                    return form;
                }
            }
            return errors.throw_type_error(rt, "Content-Type was not one of \"multipart/form-data\" or \"application/x-www-form-urlencoded\".");
        },
    }
}

//
// utf8DecodeBytes: empty for no bytes, otherwise TextDecoder's decode without a leading
// byte order mark.
//
pub fn utf8_decode_bytes(rt: *Runtime, state: Value, bytes: Value) Thrown!Value {
    const length = value_module.to_number_unchecked(try node_shared.property(rt, bytes, "length"));
    if (length == 0) return node_shared.text_value(rt, "");
    var buffer = bytes;
    const first = try object.get_property(rt, bytes, value_module.from_number(0));
    const second = try object.get_property(rt, bytes, value_module.from_number(1));
    const third = try object.get_property(rt, bytes, value_module.from_number(2));
    if (is_number_equal(first, 0xef) and is_number_equal(second, 0xbb) and is_number_equal(third, 0xbf)) {
        buffer = try node_shared.call_method(rt, bytes, "subarray", &.{value_module.from_number(3)});
    }
    return node_shared.call_method(rt, try held(rt, state, "textDecoder"), "decode", &.{buffer});
}

fn is_number_equal(value: Value, expected: f64) bool {
    return value_module.is_number(value) and value_module.to_number_unchecked(value) == expected;
}

//
// fullyReadBody: reads every chunk of the body's stream with readAllBytes, running the
// job's success or error steps.
//
pub fn fully_read_body(rt: *Runtime, state: Value, body: Value, job: Value) Thrown!void {
    const stream = try node_shared.property(rt, body, "stream");
    const reader = node_shared.call_method(rt, stream, "getReader", &.{}) catch {
        const reason = rt.pending_exception;
        rt.pending_exception = undefined_value;
        _ = try function.call(rt, try node_shared.property(rt, job, "reject"), undefined_value, &.{reason});
        return;
    };
    try node_shared.set_property(rt, job, "reader", reader);
    try node_shared.set_property(rt, job, "chunks", node_shared.make_array(rt));
    try node_shared.set_property(rt, job, "byteLength", value_module.from_number(0));
    try read_next(rt, state, job);
}

//
// One turn of readAllBytes' loop: await reader.read().
//
pub fn read_next(rt: *Runtime, state: Value, job: Value) Thrown!void {
    const read = node_shared.call_method(rt, try node_shared.property(rt, job, "reader"), "read", &.{}) catch {
        const reason = rt.pending_exception;
        rt.pending_exception = undefined_value;
        _ = try function.call(rt, try node_shared.property(rt, job, "reject"), undefined_value, &.{reason});
        return;
    };
    _ = try node_shared.call_method(rt, read, "then", &.{
        closure(rt, read_fulfilled, "", 1, state, job),
        closure(rt, read_rejected, "", 1, state, job),
    });
}

pub fn read_fulfilled(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const job = context_of(call);
    const result = argument(call, 0);
    const chunks = try node_shared.property(rt, job, "chunks");
    if (conversions.to_boolean(try node_shared.property(rt, result, "done"))) {
        const buffer = try held(rt, state, "Buffer");
        const whole = try node_shared.call_method(rt, buffer, "concat", &.{ chunks, try node_shared.property(rt, job, "byteLength") });
        try success_steps(rt, state, job, whole);
        return undefined_value;
    }
    const chunk = try node_shared.property(rt, result, "value");
    const types = try held(rt, state, "types");
    if (!conversions.to_boolean(try node_shared.call_method(rt, types, "isUint8Array", &.{chunk}))) {
        const failure = errors.create_error(rt, .type_error, "Received non-Uint8Array chunk");
        _ = try function.call(rt, try node_shared.property(rt, job, "reject"), undefined_value, &.{failure});
        return undefined_value;
    }
    _ = try node_shared.array_push(rt, chunks, chunk);
    const total = value_module.to_number_unchecked(try node_shared.property(rt, job, "byteLength")) + value_module.to_number_unchecked(try node_shared.property(rt, chunk, "length"));
    try node_shared.set_property(rt, job, "byteLength", value_module.from_number(total));
    try read_next(rt, state, job);
    return undefined_value;
}

pub fn read_rejected(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const job = context_of(call);
    _ = try function.call(rt, try node_shared.property(rt, job, "reject"), undefined_value, &.{argument(call, 0)});
    return undefined_value;
}

test {
    _ = @import("node-fetch-body.test.zig");
}
