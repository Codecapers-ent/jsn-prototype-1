//
// Implements node:crypto's prime functions, generatePrime, generatePrimeSync,
// checkPrime and checkPrimeSync, as a translation of node's
// lib/internal/crypto/random.js (createRandomPrimeJob, generatePrime,
// generatePrimeSync, arrayBufferToUnsignedBigInt, unsignedBigIntToBuffer,
// checkPrime and checkPrimeSync) and of what its C++ RandomPrimeJob and
// CheckPrimeJob do in src/crypto/crypto_random.cc. The numbers themselves are
// worked out by node-crypto-bignum.zig. The asynchronous forms run the job
// after the current turn and call back as node's CryptoJob does, with
// undefined as the error on success. docs/crypto.md explains it.
//

const std = @import("std");
const bigint = @import("../bigint.zig");
const bignum = @import("node-crypto-bignum.zig");
const crypto = @import("node-crypto.zig");
const define = @import("define.zig");
const node_shared = @import("node-shared.zig");
const object_layout = @import("../object-layout.zig");
const runtime_state = @import("../runtime-state.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const false_value = value_module.false_value;
const true_value = value_module.true_value;
const undefined_value = value_module.undefined_value;

//
// The largest value node's validateInt32 allows by default, 2^31 - 1.
//
pub const int32_maximum: f64 = 2147483647;

//
// Fills `buffer` with random bytes for node-crypto-bignum.zig, through the
// runtime crypto.random_source_runtime holds while a prime job runs.
//
pub fn fill_from_runtime(buffer: []u8) void {
    const rt = crypto.random_source_runtime.?;
    crypto.fill_random(rt, buffer);
}

//
// Returns whether `value` is an ArrayBuffer, a SharedArrayBuffer, a
// TypedArray or a DataView, as node's isAnyArrayBuffer(value) ||
// isArrayBufferView(value) is.
//
pub fn is_buffer_source(value: Value) bool {
    if (!value_module.is_object(value)) {
        return false;
    }
    const class = object_layout.class_of(value);
    return class == .array_buffer or class == .typed_array or class == .data_view;
}

//
// The list of types node's prime functions name in ERR_INVALID_ARG_TYPE for
// a number argument.
//
pub fn number_types(rt: *Runtime) Thrown!Value {
    const list = node_shared.make_array(rt);
    for ([_][]const u8{ "ArrayBuffer", "TypedArray", "Buffer", "DataView", "bigint" }) |name| {
        _ = try node_shared.array_push(rt, list, crypto.text(rt, name));
    }
    return list;
}

//
// Throws node's validateInt32 errors for `value` under `name`, which must be
// a whole number from `minimum` to 2^31 - 1, and returns it with -0 made 0.
//
pub fn validate_int32(
    rt: *Runtime,
    state: Value,
    value: Value,
    name: []const u8,
    minimum: f64,
) Thrown!f64 {
    assert(name.len > 0);
    if (!value_module.is_number(value)) {
        return crypto.throw_invalid_arg_type(rt, state, name, crypto.text(rt, "number"), value);
    }
    const number = value_module.to_number_unchecked(value);
    if (number != @trunc(number)) {
        return crypto.throw_out_of_range(rt, state, name, "an integer", value);
    }
    if (number < minimum or number > int32_maximum) {
        var buffer: [64]u8 = undefined;
        const range = std.fmt.bufPrint(
            &buffer,
            ">= {d} && <= {d}",
            .{ @as(i64, @intFromFloat(minimum)), @as(i64, @intFromFloat(int32_maximum)) },
        ) catch unreachable;
        return crypto.throw_out_of_range(rt, state, name, range, value);
    }
    return number + 0;
}

//
// Throws node's validateObject error for `value` under `name` unless it is an
// object that is not null and not an array.
//
pub fn validate_object(rt: *Runtime, state: Value, value: Value, name: []const u8) Thrown!void {
    assert(name.len > 0);
    const is_plain = value_module.is_object(value) and !crypto.is_function(value) and
        object_layout.class_of(value) != .array;
    if (!is_plain) {
        return crypto.throw_invalid_arg_type(rt, state, name, crypto.text(rt, "Object"), value);
    }
}

//
// Throws node's validateBoolean error for `value` under `name` unless it is a
// boolean.
//
pub fn validate_boolean(rt: *Runtime, state: Value, value: Value, name: []const u8) Thrown!void {
    assert(name.len > 0);
    if (!value_module.is_boolean(value)) {
        return crypto.throw_invalid_arg_type(rt, state, name, crypto.text(rt, "boolean"), value);
    }
}

//
// Returns property `name` of `options`, or `fallback` when it is undefined,
// as a destructuring default does.
//
pub fn option_or(rt: *Runtime, options: Value, name: []const u8, fallback: Value) Thrown!Value {
    const given = try node_shared.property(rt, options, name);
    if (given == undefined_value) {
        return fallback;
    }
    return given;
}

//
// node's unsignedBigIntToBuffer(bigint, name): the bytes of a non-negative
// BigInt, big-endian, at least one byte (0n gives one zero byte, as its hex
// "0" padded to "00" does), or ERR_OUT_OF_RANGE for a negative one. The
// caller frees the list.
//
pub fn unsigned_bigint_bytes(
    rt: *Runtime,
    state: Value,
    value: Value,
    name: []const u8,
) Thrown!std.ArrayList(u8) {
    assert(value_module.is_bigint(value));
    const number = bigint.const_of(value);
    if (!number.positive and !number.eqlZero()) {
        return crypto.throw_out_of_range(rt, state, name, ">= 0", value);
    }
    const gpa = runtime_state.system_allocator(rt);
    const length = @max(1, (number.bitCountAbs() + 7) / 8);
    var bytes: std.ArrayList(u8) = .empty;
    bytes.appendNTimes(gpa, 0, length) catch crypto.out_of_memory(rt);
    number.writeTwosComplement(bytes.items, .big);
    return bytes;
}

//
// node's arrayBufferToUnsignedBigInt(buf): the BigInt the unsigned big-endian
// `bytes` spell.
//
pub fn unsigned_bigint_from_bytes(rt: *Runtime, bytes: []const u8) Value {
    const gpa = runtime_state.system_allocator(rt);
    var number = bignum.from_bytes(gpa, bytes) catch crypto.out_of_memory(rt);
    defer number.deinit();
    const made = bigint.create_from_const(rt, number.toConst());
    assert(value_module.is_bigint(made));
    return made;
}

//
// Returns the bytes of a number option or argument: a BigInt through
// unsigned_bigint_bytes, or the bytes of a buffer source, or node's
// ERR_INVALID_ARG_TYPE. The caller frees the list.
//
pub fn number_bytes(
    rt: *Runtime,
    state: Value,
    value: Value,
    name: []const u8,
) Thrown!std.ArrayList(u8) {
    if (value_module.is_bigint(value)) {
        return unsigned_bigint_bytes(rt, state, value, name);
    }
    if (!is_buffer_source(value)) {
        return crypto.throw_invalid_arg_type(rt, state, name, try number_types(rt), value);
    }
    return crypto.copy_view_bytes(rt, value).?;
}

//
// Makes the error OpenSSL's error queue gives node for a bignum failure, as
// node's ThrowCryptoError does: an Error whose message is OpenSSL's
// "error:<code>:bignum routines::<reason>", with the library, reason and
// code properties in that order.
//
pub fn make_bignum_error(rt: *Runtime, failure: bignum.Error) Thrown!Value {
    const message: []const u8 = switch (failure) {
        error.BitsTooSmall => "error:01800076:bignum routines::bits too small",
        error.DivByZero => "error:01800067:bignum routines::div by zero",
        error.OutOfMemory => crypto.out_of_memory(rt),
    };
    const reason: []const u8 = switch (failure) {
        error.BitsTooSmall => "bits too small",
        error.DivByZero => "div by zero",
        error.OutOfMemory => unreachable,
    };
    const code: []const u8 = switch (failure) {
        error.BitsTooSmall => "ERR_OSSL_BN_BITS_TOO_SMALL",
        error.DivByZero => "ERR_OSSL_BN_DIV_BY_ZERO",
        error.OutOfMemory => unreachable,
    };
    const made = try crypto.make_coded_error(rt, "Error", "", message);
    try crypto.set_property(rt, made, "library", crypto.text(rt, "bignum routines"));
    try crypto.set_property(rt, made, "reason", crypto.text(rt, reason));
    try crypto.set_property(rt, made, "code", crypto.text(rt, code));
    return made;
}

//
// node's createRandomPrimeJob(type, size, options), with the checks the C++
// RandomPrimeTraits::AdditionalConfig makes when the job is made: a task
// record holding the size, whether the prime is safe, the add and rem bytes
// when given and whether the result is a BigInt.
//
pub fn create_random_prime_job(rt: *Runtime, state: Value, size: f64, options: Value) Thrown!Value {
    try validate_object(rt, state, options, "options");
    const safe = try option_or(rt, options, "safe", false_value);
    const as_bigint = try option_or(rt, options, "bigint", false_value);
    const add = try node_shared.property(rt, options, "add");
    const rem = try node_shared.property(rt, options, "rem");
    try validate_boolean(rt, state, safe, "options.safe");
    try validate_boolean(rt, state, as_bigint, "options.bigint");
    const task = crypto.make_record(rt);
    crypto.set_field(rt, task, "op", crypto.text(rt, "prime"));
    crypto.set_field_number(rt, task, "size", size);
    crypto.set_field(rt, task, "safe", safe);
    crypto.set_field(rt, task, "bigint", as_bigint);
    const gpa = runtime_state.system_allocator(rt);
    var add_bytes: ?std.ArrayList(u8) = null;
    defer if (add_bytes) |*held| held.deinit(gpa);
    if (add != undefined_value) {
        add_bytes = try number_bytes(rt, state, add, "options.add");
    }
    var rem_bytes: ?std.ArrayList(u8) = null;
    defer if (rem_bytes) |*held| held.deinit(gpa);
    if (rem != undefined_value) {
        rem_bytes = try number_bytes(rt, state, rem, "options.rem");
    }
    if (add_bytes) |held| {
        var add_number = bignum.from_bytes(gpa, held.items) catch crypto.out_of_memory(rt);
        defer add_number.deinit();
        if (add_number.bitCountAbs() > @as(usize, @intFromFloat(size))) {
            return crypto.throw_coded_error(rt, "RangeError", "ERR_OUT_OF_RANGE", "invalid options.add");
        }
        if (rem_bytes) |rem_held| {
            var rem_number = bignum.from_bytes(gpa, rem_held.items) catch crypto.out_of_memory(rt);
            defer rem_number.deinit();
            if (add_number.order(rem_number) != .gt) {
                return crypto.throw_coded_error(rt, "RangeError", "ERR_OUT_OF_RANGE", "invalid options.rem");
            }
        }
        crypto.set_field(rt, task, "add", try crypto.buffer_from_bytes(rt, state, held.items));
    }
    if (rem_bytes) |held| {
        crypto.set_field(rt, task, "rem", try crypto.buffer_from_bytes(rt, state, held.items));
    }
    return task;
}

//
// Runs a prime job's task record, the job's DeriveBits and EncodeOutput, and
// returns the prime as an ArrayBuffer, or a BigInt when the job asked for
// one, as job.result gives it; a failure throws OpenSSL's error.
//
pub fn run_prime_task(rt: *Runtime, task: Value) Thrown!Value {
    const gpa = runtime_state.system_allocator(rt);
    var add: ?std.ArrayList(u8) = null;
    defer if (add) |*held| held.deinit(gpa);
    if (crypto.field(rt, task, "add") != undefined_value) {
        add = crypto.copy_view_bytes(rt, crypto.field(rt, task, "add")).?;
    }
    var rem: ?std.ArrayList(u8) = null;
    defer if (rem) |*held| held.deinit(gpa);
    if (crypto.field(rt, task, "rem") != undefined_value) {
        rem = crypto.copy_view_bytes(rt, crypto.field(rt, task, "rem")).?;
    }
    crypto.random_source_runtime = rt;
    defer crypto.random_source_runtime = null;
    const made = bignum.generate_prime(
        gpa,
        @intFromFloat(crypto.field_number(rt, task, "size")),
        crypto.field_bool(rt, task, "safe"),
        if (add) |held| held.items else null,
        if (rem) |held| held.items else null,
        fill_from_runtime,
    ) catch |failure| {
        return runtime_state.throw_value(rt, try make_bignum_error(rt, failure));
    };
    defer gpa.free(made);
    if (crypto.field_bool(rt, task, "bigint")) {
        return unsigned_bigint_from_bytes(rt, made);
    }
    return crypto.array_buffer_from_bytes(rt, made);
}

//
// Runs a check job's task record and returns whether its candidate is prime.
//
pub fn run_check_prime_task(rt: *Runtime, task: Value) Thrown!Value {
    const gpa = runtime_state.system_allocator(rt);
    var candidate = crypto.copy_view_bytes(rt, crypto.field(rt, task, "candidate")).?;
    defer candidate.deinit(gpa);
    crypto.random_source_runtime = rt;
    defer crypto.random_source_runtime = null;
    const checks: u32 = @intFromFloat(crypto.field_number(rt, task, "checks"));
    const prime = bignum.check_prime(gpa, candidate.items, checks, fill_from_runtime) catch {
        crypto.out_of_memory(rt);
    };
    return if (prime) true_value else false_value;
}

//
// Runs the job a queued prime task holds, for run_derive_task.
//
pub fn run_task(rt: *Runtime, task: Value) Thrown!Value {
    if (crypto.field_is_text(rt, task, "op", "prime")) {
        return run_prime_task(rt, task);
    }
    assert(crypto.field_is_text(rt, task, "op", "check_prime"));
    return run_check_prime_task(rt, task);
}

//
// crypto.generatePrime(size, options, callback): validates as node does,
// then calls back after the current turn with undefined and the prime, or
// with the error alone.
//
pub fn generate_prime_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = crypto.state_of(call);
    const size = try validate_int32(rt, state, argument(call, 0), "size", 1);
    var options = argument(call, 1);
    var callback = argument(call, 2);
    if (crypto.is_function(options)) {
        callback = options;
        options = crypto.make_record(rt);
    }
    if (!crypto.is_function(callback)) {
        return crypto.throw_invalid_arg_type(rt, state, "callback", crypto.text(rt, "function"), callback);
    }
    const task = try create_random_prime_job(rt, state, size, options);
    crypto.set_field(rt, task, "action", crypto.text(rt, "prime_job"));
    crypto.set_field(rt, task, "callback", callback);
    try crypto.queue_task(rt, state, task);
    return undefined_value;
}

//
// crypto.generatePrimeSync(size, options): the prime as an ArrayBuffer, or a
// BigInt with options.bigint.
//
pub fn generate_prime_sync_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = crypto.state_of(call);
    const size = try validate_int32(rt, state, argument(call, 0), "size", 1);
    var options = argument(call, 1);
    if (options == undefined_value) {
        options = crypto.make_record(rt);
    }
    const task = try create_random_prime_job(rt, state, size, options);
    return run_prime_task(rt, task);
}

//
// Reads checkPrime's candidate and options, after the callback when
// `callback` is given, into a task record, as node's checkPrime and
// checkPrimeSync do in their order.
//
pub fn create_check_prime_job(
    rt: *Runtime,
    state: Value,
    candidate_value: Value,
    options_value: Value,
    callback: ?*Value,
) Thrown!Value {
    const gpa = runtime_state.system_allocator(rt);
    var candidate: std.ArrayList(u8) = .empty;
    defer candidate.deinit(gpa);
    if (value_module.is_bigint(candidate_value)) {
        candidate = try unsigned_bigint_bytes(rt, state, candidate_value, "candidate");
    } else if (is_buffer_source(candidate_value)) {
        candidate = crypto.copy_view_bytes(rt, candidate_value).?;
    } else {
        return crypto.throw_invalid_arg_type(rt, state, "candidate", try number_types(rt), candidate_value);
    }
    var options = options_value;
    if (options == undefined_value) {
        options = crypto.make_record(rt);
    }
    if (callback) |held| {
        if (crypto.is_function(options)) {
            held.* = options;
            options = crypto.make_record(rt);
        }
        if (!crypto.is_function(held.*)) {
            return crypto.throw_invalid_arg_type(rt, state, "callback", crypto.text(rt, "function"), held.*);
        }
    }
    try validate_object(rt, state, options, "options");
    const checks_value = try option_or(rt, options, "checks", value_module.from_number(0));
    const checks = try validate_int32(rt, state, checks_value, "options.checks", 0);
    const task = crypto.make_record(rt);
    crypto.set_field(rt, task, "op", crypto.text(rt, "check_prime"));
    crypto.set_field(rt, task, "candidate", try crypto.buffer_from_bytes(rt, state, candidate.items));
    crypto.set_field_number(rt, task, "checks", checks);
    return task;
}

//
// crypto.checkPrime(candidate, options, callback): calls back after the
// current turn with undefined and whether the candidate is prime.
//
pub fn check_prime_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = crypto.state_of(call);
    var callback = argument(call, 2);
    const task = try create_check_prime_job(rt, state, argument(call, 0), argument(call, 1), &callback);
    crypto.set_field(rt, task, "action", crypto.text(rt, "prime_job"));
    crypto.set_field(rt, task, "callback", callback);
    try crypto.queue_task(rt, state, task);
    return undefined_value;
}

//
// crypto.checkPrimeSync(candidate, options): whether the candidate is prime.
//
pub fn check_prime_sync_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = crypto.state_of(call);
    const task = try create_check_prime_job(rt, state, argument(call, 0), argument(call, 1), null);
    return run_check_prime_task(rt, task);
}

test {
    _ = @import("node-crypto-prime.test.zig");
}
