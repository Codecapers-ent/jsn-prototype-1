//
// Makes Bun.ArrayBufferSink, the class that joins text and bytes written in parts into one
// buffer: a port of src/runtime/webcore/ArrayBufferSink.rs of Bun 1.4.5 and of the methods
// src/codegen/generate-jssink.ts writes for it. bun-global.zig calls define_sink.
//

const std = @import("std");
const bun_program = @import("bun-program.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const node_buffer = @import("node-buffer.zig");
const node_shared = @import("node-shared.zig");
const node_url = @import("node-url.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const undefined_value = value_module.undefined_value;

//
// What write() says of a chunk that is neither text nor bytes.
//
pub const chunk_message = "write() expects a string, ArrayBufferView, or ArrayBuffer";

//
// What every method says once close() has let go of the sink.
//
pub const closed_message = "This ArrayBufferSink has already been closed. " ++
    "A \"direct\" ReadableStream terminates its underlying socket once `async pull()` returns.";

//
// Defines Bun.ArrayBufferSink. The state holds a WeakMap from each sink to what it has: its
// chunks, as Uint8Arrays in an array, and its flags.
//
pub fn define_sink(rt: *Runtime, bun: Value, state: Value) Thrown!void {
    node_shared.state_set(rt, state, "sinks", try node_shared.make_weak_map(rt));
    const prototype = object.create_object(rt, runtime_state.intrinsic(rt, .object_prototype));
    const constructor = node_shared.create_class(rt, construct_sink, "ArrayBufferSink", 0, prototype, 0, state);
    node_shared.state_set(rt, state, "sinkPrototype", prototype);
    _ = node_shared.define_method_on(rt, prototype, "close", close_body, 0, state, true);
    _ = node_shared.define_method_on(rt, prototype, "flush", flush_body, 1, state, true);
    _ = node_shared.define_method_on(rt, prototype, "end", end_body, 0, state, true);
    _ = node_shared.define_method_on(rt, prototype, "start", start_body, 1, state, true);
    _ = node_shared.define_method_on(rt, prototype, "write", write_body, 1, state, true);
    _ = node_shared.define_method_on(rt, prototype, "ref", reference_body, 0, state, true);
    _ = node_shared.define_method_on(rt, prototype, "unref", reference_body, 0, state, true);
    node_shared.define_tag(rt, prototype, "ArrayBufferSink");
    bun_program.define_open(rt, bun, "ArrayBufferSink", constructor);
}

//
// Makes an empty sink, with new or without it, as Bun does.
//
pub fn construct_sink(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const fallback = try node_shared.state_get(rt, state, "sinkPrototype");
    var prototype = fallback;
    if (call.new_target != undefined_value) {
        prototype = try node_shared.prototype_from_new_target(rt, call, fallback);
    }
    const made = object.create_object(rt, prototype);
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "chunks", node_shared.make_array(rt));
    for ([_][]const u8{ "done", "streaming", "asUint8Array", "closed" }) |name| {
        node_shared.state_set(rt, held, name, value_module.false_value);
    }
    const sinks = try node_shared.state_get(rt, state, "sinks");
    _ = try node_shared.call_weak_map(rt, sinks, "set", &.{ made, held });
    return made;
}

//
// Returns what the sink `this` holds, or throws when it is no sink or is closed.
//
pub fn held_by(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    var held = undefined_value;
    if (value_module.is_object(call.this)) {
        const sinks = try node_shared.state_get(rt, node_shared.state_of(call), "sinks");
        held = try node_shared.call_weak_map(rt, sinks, "get", &.{call.this});
    }
    if (held == undefined_value) {
        return bun_program.throw_with_code(rt, .type_error, "ERR_INVALID_THIS", "Expected ArrayBufferSink");
    }
    if (try flag(rt, held, "closed")) {
        return errors.throw_error(rt, .@"error", closed_message);
    }
    return held;
}

//
// Reads one of a sink's flags.
//
pub fn flag(rt: *Runtime, held: Value, name: []const u8) Thrown!bool {
    return conversions.to_boolean(try node_shared.state_get(rt, held, name));
}

//
// Returns everything the sink holds as a Uint8Array or an ArrayBuffer, and empties it.
//
pub fn take_bytes(rt: *Runtime, held: Value) Thrown!Value {
    const allocator = node_url.allocator_of(rt);
    const chunks = try node_shared.state_get(rt, held, "chunks");
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(allocator);
    const count = try node_shared.array_length(rt, chunks);
    for (0..count) |index| {
        const chunk = try node_shared.array_at(rt, chunks, index);
        const part = try node_buffer.bytes_argument(rt, chunk);
        bytes.appendSlice(allocator, part) catch node_url.out_of_memory(rt);
    }
    node_shared.state_set(rt, held, "chunks", node_shared.make_array(rt));
    const made = try bun_program.make_uint8_array_of(rt, bytes.items);
    if (try flag(rt, held, "asUint8Array")) {
        return made;
    }
    return node_shared.property(rt, made, "buffer");
}

//
// start(options): empties the sink and opens it again, with the kind of buffer it gives and
// whether flush() gives what has been written so far.
//
pub fn start_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = try held_by(rt, call);
    const options = argument(call, 0);
    if (node_shared.has_object_type(options)) {
        for ([_][2][]const u8{ .{ "asUint8Array", "asUint8Array" }, .{ "stream", "streaming" } }) |pair| {
            const given = conversions.to_boolean(try node_shared.property(rt, options, pair[0]));
            node_shared.state_set(rt, held, pair[1], value_module.from_boolean(given));
        }
    }
    node_shared.state_set(rt, held, "chunks", node_shared.make_array(rt));
    node_shared.state_set(rt, held, "done", value_module.false_value);
    return undefined_value;
}

//
// write(chunk): adds text, as UTF-8, or bytes, and returns how many bytes it added.
//
pub fn write_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = try held_by(rt, call);
    if (call.arguments.len == 0) {
        return bun_program.throw_with_code(rt, .type_error, "ERR_MISSING_ARGS", chunk_message);
    }
    const chunk = argument(call, 0);
    if (value_module.is_nullish(chunk)) {
        return bun_program.throw_with_code(rt, .type_error, "ERR_STREAM_NULL_VALUES", chunk_message);
    }
    var copied: Value = undefined;
    if (value_module.is_string(chunk)) {
        const text = node_url.utf8_of_string(rt, chunk);
        defer node_url.allocator_of(rt).free(text);
        copied = try bun_program.make_uint8_array_of(rt, text);
    } else {
        if (!bun_program.is_bytes(chunk)) {
            return bun_program.throw_with_code(rt, .type_error, "ERR_INVALID_ARG_TYPE", chunk_message);
        }
        copied = try bun_program.make_uint8_array_of(rt, try node_buffer.bytes_argument(rt, chunk));
    }
    const chunks = try node_shared.state_get(rt, held, "chunks");
    const count = try node_shared.array_push(rt, chunks, copied);
    assert(count > 0);
    const added = try node_buffer.bytes_argument(rt, copied);
    return value_module.from_number(@floatFromInt(added.len));
}

//
// flush(): gives what has been written since the last flush when the sink streams, and 0 when
// it does not.
//
pub fn flush_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = try held_by(rt, call);
    if (try flag(rt, held, "streaming")) {
        return take_bytes(rt, held);
    }
    return value_module.from_number(0);
}

//
// end(): gives everything written and ends the sink. A sink that has ended gives an empty
// ArrayBuffer until start() opens it again.
//
pub fn end_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = try held_by(rt, call);
    if (try flag(rt, held, "done")) {
        const empty = try bun_program.make_uint8_array_of(rt, "");
        return node_shared.property(rt, empty, "buffer");
    }
    node_shared.state_set(rt, held, "done", value_module.true_value);
    return take_bytes(rt, held);
}

//
// close(): lets go of the sink, so every later call on it throws.
//
pub fn close_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = try held_by(rt, call);
    node_shared.state_set(rt, held, "chunks", node_shared.make_array(rt));
    node_shared.state_set(rt, held, "closed", value_module.true_value);
    return undefined_value;
}

//
// ref() and unref(): a sink in memory keeps no program running, so they only check it.
//
pub fn reference_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = try held_by(rt, call);
    assert(value_module.is_object(held));
    return undefined_value;
}
