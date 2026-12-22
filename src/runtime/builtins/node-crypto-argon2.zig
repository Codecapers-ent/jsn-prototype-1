//
// Implements node:crypto's argon2 and argon2Sync, as a translation of node's
// lib/internal/crypto/argon2.js (argon2, argon2Sync and check) and of what its C++ Argon2Job
// does in src/crypto/crypto_argon2.cc. The tag itself comes from node-crypto-core.zig's argon2,
// over std.crypto. argon2 runs the job after the current turn and calls back as node's job does.
// One departure: node calls the callback with the job object as `this`; jsn has no job object,
// so the callback gets undefined as `this`. docs/crypto.md explains it.
//

const std = @import("std");
const core = @import("node-crypto-core.zig");
const crypto = @import("node-crypto.zig");
const crypto_prime = @import("node-crypto-prime.zig");
const define = @import("define.zig");
const node_shared = @import("node-shared.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const null_value = value_module.null_value;
const undefined_value = value_module.undefined_value;

//
// 2^32 - 1, the largest size node's check allows, MAX_POSITIVE_UINT_32 there.
//
pub const max_uint32: f64 = 4294967295;

//
// node's validateInteger(value, name, min, max): ERR_INVALID_ARG_TYPE for a non-number,
// ERR_OUT_OF_RANGE for a fraction or a number outside min to max.
//
pub fn validate_integer(rt: *Runtime, state: Value, value: Value, name: []const u8, minimum: f64, maximum: f64) Thrown!f64 {
    assert(name.len > 0);
    if (!value_module.is_number(value)) {
        return crypto.throw_invalid_arg_type(rt, state, name, crypto.text(rt, "number"), value);
    }
    const number = value_module.to_number_unchecked(value);
    if (number != @trunc(number) or std.math.isInf(number)) {
        return crypto.throw_out_of_range(rt, state, name, "an integer", value);
    }
    if (number < minimum or number > maximum) {
        var buffer: [96]u8 = undefined;
        const range = std.fmt.bufPrint(
            &buffer,
            ">= {d} && <= {d}",
            .{ @as(i64, @intFromFloat(minimum)), @as(i64, @intFromFloat(maximum)) },
        ) catch unreachable;
        return crypto.throw_out_of_range(rt, state, name, range, value);
    }
    return number;
}

//
// node's getArrayBufferOrView(buffer, name): the bytes of an ArrayBuffer or ArrayBufferView, or
// of a string as utf8, which the caller frees, or ERR_INVALID_ARG_TYPE naming the argument.
//
pub fn array_buffer_or_view(rt: *Runtime, state: Value, value: Value, name: []const u8) Thrown!std.ArrayList(u8) {
    if (crypto_prime.is_buffer_source(value)) {
        return crypto.copy_view_bytes(rt, value).?;
    }
    if (value_module.is_string(value)) {
        return crypto.string_in_encoding(rt, state, value, crypto.text(rt, "utf8"));
    }
    const expected = node_shared.make_array(rt);
    for ([_][]const u8{ "string", "ArrayBuffer", "Buffer", "TypedArray", "DataView" }) |type_name| {
        _ = try node_shared.array_push(rt, expected, crypto.text(rt, type_name));
    }
    return crypto.throw_invalid_arg_type(rt, state, name, expected, value);
}

//
// node's check(algorithm, parameters): validates every argument in node's order and returns the
// job's inputs as a task record, with the byte inputs as Buffers.
//
pub fn check(rt: *Runtime, state: Value, algorithm: Value, parameters: Value) Thrown!Value {
    if (!value_module.is_string(algorithm)) {
        return crypto.throw_invalid_arg_type(rt, state, "algorithm", crypto.text(rt, "string"), algorithm);
    }
    var variant: core.Argon2Type = undefined;
    if (string.equals_latin1(rt, algorithm, "argon2d")) {
        variant = .argon2d;
    } else if (string.equals_latin1(rt, algorithm, "argon2i")) {
        variant = .argon2i;
    } else if (string.equals_latin1(rt, algorithm, "argon2id")) {
        variant = .argon2id;
    } else {
        const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_VALUE");
        return node_shared.throw_node_error(rt, constructor, &.{
            crypto.text(rt, "algorithm"),
            algorithm,
            crypto.text(rt, "must be one of: 'argon2d', 'argon2i', 'argon2id'"),
        });
    }
    try crypto_prime.validate_object(rt, state, parameters, "parameters");
    const parallelism = try node_shared.property(rt, parameters, "parallelism");
    const tag_length = try node_shared.property(rt, parameters, "tagLength");
    const memory = try node_shared.property(rt, parameters, "memory");
    const passes = try node_shared.property(rt, parameters, "passes");
    const gpa = runtime_state.system_allocator(rt);
    var message = try array_buffer_or_view(rt, state, try node_shared.property(rt, parameters, "message"), "parameters.message");
    defer message.deinit(gpa);
    _ = try validate_integer(rt, state, value_module.from_number(@floatFromInt(message.items.len)), "parameters.message.byteLength", 0, max_uint32);
    var nonce = try array_buffer_or_view(rt, state, try node_shared.property(rt, parameters, "nonce"), "parameters.nonce");
    defer nonce.deinit(gpa);
    _ = try validate_integer(rt, state, value_module.from_number(@floatFromInt(nonce.items.len)), "parameters.nonce.byteLength", 8, max_uint32);
    const lanes = try validate_integer(rt, state, parallelism, "parameters.parallelism", 1, 16777215);
    const tag = try validate_integer(rt, state, tag_length, "parameters.tagLength", 4, max_uint32);
    const memory_cost = try validate_integer(rt, state, memory, "parameters.memory", 8 * lanes, max_uint32);
    const pass_count = try validate_integer(rt, state, passes, "parameters.passes", 1, max_uint32);
    // node reads `secret` and `associatedData` twice, once to see whether they are undefined and
    // once to take their bytes, so a getter runs twice here too.
    var secret: std.ArrayList(u8) = .empty;
    defer secret.deinit(gpa);
    if (try node_shared.property(rt, parameters, "secret") != undefined_value) {
        secret = try array_buffer_or_view(rt, state, try node_shared.property(rt, parameters, "secret"), "parameters.secret");
    }
    var associated: std.ArrayList(u8) = .empty;
    defer associated.deinit(gpa);
    if (try node_shared.property(rt, parameters, "associatedData") != undefined_value) {
        associated = try array_buffer_or_view(rt, state, try node_shared.property(rt, parameters, "associatedData"), "parameters.associatedData");
    }
    const task = crypto.make_record(rt);
    crypto.set_field(rt, task, "op", crypto.text(rt, "argon2"));
    crypto.set_field(rt, task, "message", try crypto.buffer_from_bytes(rt, state, message.items));
    crypto.set_field(rt, task, "nonce", try crypto.buffer_from_bytes(rt, state, nonce.items));
    crypto.set_field(rt, task, "secret", try crypto.buffer_from_bytes(rt, state, secret.items));
    crypto.set_field(rt, task, "associatedData", try crypto.buffer_from_bytes(rt, state, associated.items));
    crypto.set_field_number(rt, task, "parallelism", lanes);
    crypto.set_field_number(rt, task, "tagLength", tag);
    crypto.set_field_number(rt, task, "memory", memory_cost);
    crypto.set_field_number(rt, task, "passes", pass_count);
    crypto.set_field_number(rt, task, "type", @floatFromInt(@intFromEnum(variant)));
    return task;
}

//
// Runs the job a task record holds, Argon2Job's DeriveBits, and returns the tag as a Buffer. A
// failure throws node's ERR_CRYPTO_OPERATION_FAILED, as its ARGON2_FAILED error is.
//
pub fn run_task(rt: *Runtime, state: Value, task: Value) Thrown!Value {
    const gpa = runtime_state.system_allocator(rt);
    var message = crypto.copy_view_bytes(rt, crypto.field(rt, task, "message")).?;
    defer message.deinit(gpa);
    var nonce = crypto.copy_view_bytes(rt, crypto.field(rt, task, "nonce")).?;
    defer nonce.deinit(gpa);
    var secret = crypto.copy_view_bytes(rt, crypto.field(rt, task, "secret")).?;
    defer secret.deinit(gpa);
    var associated = crypto.copy_view_bytes(rt, crypto.field(rt, task, "associatedData")).?;
    defer associated.deinit(gpa);
    const tag_length: usize = @intFromFloat(crypto.field_number(rt, task, "tagLength"));
    const out = gpa.alloc(u8, tag_length) catch crypto.out_of_memory(rt);
    defer gpa.free(out);
    const variant: core.Argon2Type = @enumFromInt(@as(u8, @intFromFloat(crypto.field_number(rt, task, "type"))));
    core.argon2(
        gpa,
        out,
        message.items,
        nonce.items,
        @intFromFloat(crypto.field_number(rt, task, "parallelism")),
        @intFromFloat(crypto.field_number(rt, task, "memory")),
        @intFromFloat(crypto.field_number(rt, task, "passes")),
        secret.items,
        associated.items,
        variant,
    ) catch |err| switch (err) {
        error.OutOfMemory => crypto.out_of_memory(rt),
        else => return crypto.throw_coded_error(rt, "Error", "ERR_CRYPTO_OPERATION_FAILED", "Argon2 derivation failed"),
    };
    return crypto.buffer_from_bytes(rt, state, out);
}

//
// crypto.argon2Sync(algorithm, parameters): the tag as a Buffer.
//
pub fn argon2_sync_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = crypto.state_of(call);
    const task = try check(rt, state, argument(call, 0), argument(call, 1));
    return run_task(rt, state, task);
}

//
// crypto.argon2(algorithm, parameters, callback): calls back after the current turn with null
// and the tag as a Buffer, or with the error alone.
//
pub fn argon2_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = crypto.state_of(call);
    const task = try check(rt, state, argument(call, 0), argument(call, 1));
    const callback = argument(call, 2);
    if (!crypto.is_function(callback)) {
        return crypto.throw_invalid_arg_type(rt, state, "callback", crypto.text(rt, "function"), callback);
    }
    crypto.set_field(rt, task, "action", crypto.text(rt, "derive"));
    crypto.set_field(rt, task, "callback", callback);
    try crypto.queue_task(rt, state, task);
    return undefined_value;
}

test {
    _ = @import("node-crypto-argon2.test.zig");
}
