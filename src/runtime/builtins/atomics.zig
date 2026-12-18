//
// The Atomics object of ECMA-262 2025 clause 25.4. A jsn program runs on one agent, so every
// operation is an ordinary read-modify-write of the typed array's buffer; wait can never be woken by
// another agent, and notify wakes only the waitAsync waiters of this agent.
//

const std = @import("std");
const buffer_module = @import("../typed-array-buffer.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const elements = @import("../typed-array-elements.zig");
const errors = @import("../errors.zig");
const event_loop = @import("../event-loop.zig");
const function = @import("../function.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const promise = @import("../promise.zig");
const property_table = @import("../property-table.zig");
const array_module = @import("../array.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const typed_array_module = @import("../typed-array-object.zig");
const value_module = @import("../value.zig");

const ElementType = elements.ElementType;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const TypedArrayObject = typed_array_module.TypedArrayObject;
const Value = value_module.Value;
const assert = std.debug.assert;
const argument = define.argument;
const attribute = property_table.attribute;
const undefined_value = value_module.undefined_value;

//
// The read-modify-write operations of 25.4.3, 25.4.4, 25.4.6, 25.4.11, 25.4.13 and 25.4.14.
//
pub const Operation = enum { add, and_bits, exchange, or_bits, sub, xor_bits };

//
// Installs the Atomics object on the global object.
//
pub fn install(rt: *Runtime) void {
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    const atomics = object.create_object(rt, object_prototype);
    _ = define.define_method(rt, atomics, "add", read_modify_write(.add), 3);
    _ = define.define_method(rt, atomics, "and", read_modify_write(.and_bits), 3);
    _ = define.define_method(rt, atomics, "compareExchange", compare_exchange, 4);
    _ = define.define_method(rt, atomics, "exchange", read_modify_write(.exchange), 3);
    _ = define.define_method(rt, atomics, "isLockFree", is_lock_free, 1);
    _ = define.define_method(rt, atomics, "load", load, 2);
    _ = define.define_method(rt, atomics, "or", read_modify_write(.or_bits), 3);
    _ = define.define_method(rt, atomics, "store", store, 3);
    _ = define.define_method(rt, atomics, "sub", read_modify_write(.sub), 3);
    _ = define.define_method(rt, atomics, "wait", wait, 4);
    _ = define.define_method(rt, atomics, "xor", read_modify_write(.xor_bits), 3);
    _ = define.define_method(rt, atomics, "waitAsync", wait_async, 4);
    _ = define.define_method(rt, atomics, "notify", notify, 3);
    _ = define.define_method(rt, atomics, "pause", pause, 0);
    define.define_string_tag(rt, atomics, "Atomics");
    define.set_intrinsic(rt, .atomics_waiter_list, array_module.create_array(rt, 0));
    const global = runtime_state.intrinsic(rt, .global_object);
    define.define_value(rt, global, "Atomics", atomics, attribute.writable | attribute.configurable);
}

//
// Returns the mask of the low bits an element of `element_type` occupies.
//
pub fn element_mask(element_type: ElementType) u64 {
    const size = elements.element_size(element_type);
    if (size == 8) {
        return std.math.maxInt(u64);
    }
    return (@as(u64, 1) << @intCast(8 * size)) - 1;
}

//
// Returns whether `element_type` is one Atomics accepts: an integer type other than Uint8Clamped,
// or only Int32 and BigInt64 when `waitable`.
//
pub fn is_atomic_type(element_type: ElementType, waitable: bool) bool {
    if (waitable) {
        return element_type == .int32 or element_type == .big_int64;
    }
    switch (element_type) {
        .int8, .uint8, .int16, .uint16, .int32, .uint32, .big_int64, .big_uint64 => return true,
        else => return false,
    }
}

//
// ValidateIntegerTypedArray (25.4.3.1): the TypedArray of `value`, which must be in bounds and of
// an atomic element type.
//
pub fn validate_integer_typed_array(rt: *Runtime, value: Value, waitable: bool) Thrown!*TypedArrayObject {
    if (!value_module.is_object(value) or object_layout.class_of(value) != .typed_array) {
        return errors.throw_type_error(rt, "Argument is not a typed array");
    }
    const typed_array = typed_array_module.typed_array_of(value);
    if (typed_array_module.is_out_of_bounds(typed_array)) {
        return errors.throw_type_error(rt, "Typed array is detached or out of bounds");
    }
    if (!is_atomic_type(typed_array_module.element_type_of(typed_array), waitable)) {
        if (waitable) {
            return errors.throw_type_error(rt, "[object Array] is not an int32 or BigInt64 typed array.");
        }
        return errors.throw_type_error(rt, "[object Array] is not an integer shared typed array.");
    }
    return typed_array;
}

//
// ValidateAtomicAccess (25.4.3.2): ToIndex(`request`), which must be below the array's length.
//
pub fn validate_atomic_access(rt: *Runtime, typed_array: *const TypedArrayObject, request: Value) Thrown!u64 {
    var index: f64 = 0;
    if (request != undefined_value) {
        index = try conversions.to_integer_or_infinity(rt, request);
    }
    if (index < 0 or index > 9007199254740991.0) {
        return errors.throw_range_error(rt, "Invalid atomic access index");
    }
    const position: u64 = @intFromFloat(index);
    if (position >= typed_array_module.length_of(typed_array)) {
        return errors.throw_range_error(rt, "Invalid atomic access index");
    }
    return position;
}

//
// Throws a TypeError when the buffer was detached or the view went out of bounds during a
// conversion (RevalidateAtomicAccess, 25.4.3.4).
//
pub fn revalidate(rt: *Runtime, typed_array: *const TypedArrayObject, index: u64) Thrown!void {
    if (typed_array_module.is_out_of_bounds(typed_array)) {
        return errors.throw_type_error(rt, "Typed array is detached or out of bounds");
    }
    if (index >= typed_array_module.length_of(typed_array)) {
        return errors.throw_range_error(rt, "Invalid atomic access index");
    }
}

//
// Applies `operation` to the element bits `old` and the operand bits `operand`, masked to `mask`.
//
pub fn apply(operation: Operation, old: u64, operand: u64, mask: u64) u64 {
    const result = switch (operation) {
        .add => old +% operand,
        .and_bits => old & operand,
        .exchange => operand,
        .or_bits => old | operand,
        .sub => old -% operand,
        .xor_bits => old ^ operand,
    };
    return result & mask;
}

//
// AtomicReadModifyWrite (25.4.3.17) for `operation`: returns the element's old value.
//
pub fn read_modify_write(comptime operation: Operation) define.NativeBody {
    return struct {
        pub fn body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
            const typed_array = try validate_integer_typed_array(rt, argument(call, 0), false);
            const index = try validate_atomic_access(rt, typed_array, argument(call, 1));
            const operand = try typed_array_module.convert_element(rt, typed_array, argument(call, 2));
            try revalidate(rt, typed_array, index);
            const old = typed_array_module.get_element(rt, typed_array, @floatFromInt(index));
            const mask = element_mask(typed_array_module.element_type_of(typed_array));
            const bits = typed_array_module.load_element_bits(typed_array, index);
            typed_array_module.store_element_bits(typed_array, index, apply(operation, bits, operand, mask));
            return old;
        }
    }.body;
}

//
// Atomics.compareExchange(typedArray, index, expectedValue, replacementValue) (25.4.5).
//
pub fn compare_exchange(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const typed_array = try validate_integer_typed_array(rt, argument(call, 0), false);
    const index = try validate_atomic_access(rt, typed_array, argument(call, 1));
    const expected = try typed_array_module.convert_element(rt, typed_array, argument(call, 2));
    const replacement = try typed_array_module.convert_element(rt, typed_array, argument(call, 3));
    try revalidate(rt, typed_array, index);
    const mask = element_mask(typed_array_module.element_type_of(typed_array));
    const old = typed_array_module.get_element(rt, typed_array, @floatFromInt(index));
    if (typed_array_module.load_element_bits(typed_array, index) & mask == expected & mask) {
        typed_array_module.store_element_bits(typed_array, index, replacement & mask);
    }
    return old;
}

//
// Atomics.isLockFree(size) (25.4.7): true for 1, 2, 4 and 8 bytes.
//
pub fn is_lock_free(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const size = try conversions.to_integer_or_infinity(rt, argument(call, 0));
    const lock_free = size == 1 or size == 2 or size == 4 or size == 8;
    return value_module.from_boolean(lock_free);
}

//
// Atomics.load(typedArray, index) (25.4.8).
//
pub fn load(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const typed_array = try validate_integer_typed_array(rt, argument(call, 0), false);
    const index = try validate_atomic_access(rt, typed_array, argument(call, 1));
    try revalidate(rt, typed_array, index);
    return typed_array_module.get_element(rt, typed_array, @floatFromInt(index));
}

//
// Atomics.store(typedArray, index, value) (25.4.12): returns ToIntegerOrInfinity(value) or the
// BigInt.
//
pub fn store(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const typed_array = try validate_integer_typed_array(rt, argument(call, 0), false);
    const index = try validate_atomic_access(rt, typed_array, argument(call, 1));
    var result = argument(call, 2);
    var bits: u64 = 0;
    if (elements.is_bigint_type(typed_array_module.element_type_of(typed_array))) {
        result = try @import("primitive.zig").to_bigint(rt, result);
        bits = try typed_array_module.convert_element(rt, typed_array, result);
    } else {
        const integer = try conversions.to_integer_or_infinity(rt, result);
        result = value_module.from_number(integer + 0.0);
        bits = elements.number_to_bits(typed_array_module.element_type_of(typed_array), integer);
    }
    try revalidate(rt, typed_array, index);
    typed_array_module.store_element_bits(typed_array, index, bits);
    return result;
}

//
// The shared steps of wait and waitAsync (DoWait, 25.4.3.14) up to the comparison: returns the
// validated array and index, whether the value matched and the timeout in milliseconds.
//
pub const WaitSetup = struct {
    equal: bool,
    timeout: f64,
    // The buffer and the byte index waited on, which identify the waiter list (WaiterList).
    buffer: Value,
    byte_index: u64,
};

//
// Runs DoWait's validation and comparison for `call`.
//
pub fn wait_setup(rt: *Runtime, call: *const NativeCall) Thrown!WaitSetup {
    const typed_array = try validate_integer_typed_array(rt, argument(call, 0), true);
    if (!buffer_module.is_shared(typed_array_module.viewed_buffer(typed_array))) {
        return errors.throw_type_error(rt, "[object Array] is not a shared typed array.");
    }
    const index = try validate_atomic_access(rt, typed_array, argument(call, 1));
    var expected: u64 = 0;
    if (typed_array_module.element_type_of(typed_array) == .big_int64) {
        expected = try typed_array_module.convert_element(rt, typed_array, argument(call, 2));
    } else {
        const integer = try conversions.to_integer_or_infinity(rt, argument(call, 2));
        expected = elements.number_to_bits(.int32, integer);
    }
    var timeout = std.math.inf(f64);
    if (argument(call, 3) != undefined_value) {
        const number = try conversions.to_number(rt, argument(call, 3));
        if (!std.math.isNan(number)) {
            timeout = @max(number, 0);
        }
    }
    const mask = element_mask(typed_array_module.element_type_of(typed_array));
    const current = typed_array_module.load_element_bits(typed_array, index) & mask;
    const byte_index = typed_array_module.byte_offset_of(typed_array) + index * elements.element_size(typed_array_module.element_type_of(typed_array));
    return .{ .equal = current == expected & mask, .timeout = timeout, .buffer = typed_array.buffer, .byte_index = byte_index };
}

//
// Atomics.wait(typedArray, index, value, timeout) (25.4.15): "not-equal" when the element differs,
// else "timed-out", since no other agent can notify this one.
//
pub fn wait(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const setup = try wait_setup(rt, call);
    if (!setup.equal) {
        return string.string_from_latin1(rt, "not-equal");
    }
    return string.string_from_latin1(rt, "timed-out");
}

//
// Atomics.waitAsync(typedArray, index, value, timeout) (25.4.16): { async, value }. A wait that
// would block gets a promise and joins the waiter list of its buffer and byte index, pending until
// Atomics.notify wakes it with "ok". A finite timeout also starts a timer that fulfills it with
// "timed-out" when no notify came first.
//
pub fn wait_async(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const setup = try wait_setup(rt, call);
    const result = object.create_object(rt, runtime_state.intrinsic(rt, .object_prototype));
    var is_async = false;
    var value = string.string_from_latin1(rt, "not-equal");
    if (setup.equal) {
        value = string.string_from_latin1(rt, "timed-out");
        if (setup.timeout > 0) {
            is_async = true;
            const pending = promise.create_intrinsic_promise(rt);
            var timer = undefined_value;
            if (std.math.isFinite(setup.timeout)) {
                timer = start_wait_timer(rt, pending, setup.timeout);
            }
            add_waiter(rt, setup.buffer, setup.byte_index, pending, timer);
            value = pending;
        }
    }
    try object.create_data_property_or_throw(rt, result, define.key_of(rt, "async"), value_module.from_boolean(is_async));
    try object.create_data_property_or_throw(rt, result, define.key_of(rt, "value"), value);
    return result;
}

//
// Starts the timer of a waitAsync with a finite timeout, which calls wait_timed_out with the
// pending promise. A timeout beyond what a timer can wait waits that long. The timer does not keep
// the program running.
//
pub fn start_wait_timer(rt: *Runtime, pending: Value, timeout: f64) Value {
    assert(timeout > 0);
    assert(std.math.isFinite(timeout));
    const callback = function.create_native_function(rt, &wait_timed_out, function.native_name(rt, ""), 1, .{});
    const arguments = array_module.create_array(rt, 0);
    array_module.append(rt, arguments, pending);
    const delay = event_loop.clamp_delay(@min(@max(timeout, 1), event_loop.delay_max));
    const timer = event_loop.start_timer(rt, callback, delay, arguments, false);
    // As in node, a pending wait does not keep the program running.
    event_loop.set_timer_referenced(rt, timer, false);
    return timer;
}

//
// The timer callback of a waitAsync: fulfills the pending promise with "timed-out" when it is
// still on the waiter list, and takes it off.
//
pub fn wait_timed_out(rt: *Runtime, callee: Value, this: Value, argument_count: u64, arguments: [*]const Value, new_target: Value) callconv(.c) Value {
    _ = callee;
    _ = this;
    _ = new_target;
    const pending = function.argument_at(function.arguments_slice(argument_count, arguments), 0);
    const list = runtime_state.intrinsic(rt, .atomics_waiter_list);
    const waiters = array_module.dense_elements_of(list);
    var position: usize = 0;
    while (position + waiter_words <= waiters.len) : (position += waiter_words) {
        if (waiters[position + 2] == pending) {
            const tail = waiters.len - position - waiter_words;
            std.mem.copyForwards(Value, waiters[position..][0..tail], waiters[position + waiter_words ..][0..tail]);
            _ = array_module.truncate(rt, list, waiters.len - waiter_words);
            promise.fulfill_promise(rt, pending, string.string_from_latin1(rt, "timed-out"));
            break;
        }
    }
    return undefined_value;
}

//
// The elements of one waiter on the agent's waiter list: the buffer, the byte index, the pending
// promise and its timeout timer (undefined when it waits forever).
//
pub const waiter_words = 4;

//
// Appends a waitAsync waiter to the agent's waiter list.
//
pub fn add_waiter(rt: *Runtime, buffer: Value, byte_index: u64, pending: Value, timer: Value) void {
    const list = runtime_state.intrinsic(rt, .atomics_waiter_list);
    array_module.append(rt, list, buffer);
    array_module.append(rt, list, value_module.from_number(@floatFromInt(byte_index)));
    array_module.append(rt, list, pending);
    array_module.append(rt, list, timer);
}

//
// Wakes up to `count` waiters on `buffer` at `byte_index`, oldest first, fulfilling each one's
// promise with "ok", stopping its timer, and removes them from the list. Returns how many it woke.
//
pub fn wake_waiters(rt: *Runtime, buffer: Value, byte_index: u64, count: f64) u64 {
    const list = runtime_state.intrinsic(rt, .atomics_waiter_list);
    const waiters = array_module.dense_elements_of(list);
    const index_value = value_module.from_number(@floatFromInt(byte_index));
    var woken: u64 = 0;
    var kept: usize = 0;
    var position: usize = 0;
    while (position + waiter_words <= waiters.len) : (position += waiter_words) {
        const matches = waiters[position] == buffer and waiters[position + 1] == index_value;
        if (matches and @as(f64, @floatFromInt(woken)) < count) {
            woken += 1;
            if (waiters[position + 3] != undefined_value) {
                event_loop.clear_timer(rt, waiters[position + 3]);
            }
            promise.fulfill_promise(rt, waiters[position + 2], string.string_from_latin1(rt, "ok"));
            continue;
        }
        std.mem.copyForwards(Value, waiters[kept..][0..waiter_words], waiters[position..][0..waiter_words]);
        kept += waiter_words;
    }
    _ = array_module.truncate(rt, list, kept);
    return woken;
}

//
// Atomics.notify(typedArray, index, count) (25.4.10): wakes up to count waitAsync waiters on the
// element (all of them when count is undefined); a buffer that is not shared has none.
//
pub fn notify(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const typed_array = try validate_integer_typed_array(rt, argument(call, 0), true);
    const index = try validate_atomic_access(rt, typed_array, argument(call, 1));
    var count = std.math.inf(f64);
    if (argument(call, 2) != undefined_value) {
        count = @max(try conversions.to_integer_or_infinity(rt, argument(call, 2)), 0);
    }
    if (!buffer_module.is_shared(typed_array_module.viewed_buffer(typed_array))) {
        return value_module.from_number(0);
    }
    const byte_index = typed_array_module.byte_offset_of(typed_array) + index * elements.element_size(typed_array_module.element_type_of(typed_array));
    return value_module.from_number(@floatFromInt(wake_waiters(rt, typed_array.buffer, byte_index, count)));
}

//
// Atomics.pause(N) (25.4.9): N must be undefined or an integral Number.
//
pub fn pause(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const count = argument(call, 0);
    if (count == undefined_value) {
        return undefined_value;
    }
    if (!value_module.is_number(count)) {
        return errors.throw_type_error(rt, "Atomics.pause argument must be undefined or an integer");
    }
    const number = value_module.to_number_unchecked(count);
    if (!std.math.isFinite(number) or @trunc(number) != number) {
        return errors.throw_type_error(rt, "Atomics.pause argument must be undefined or an integer");
    }
    return undefined_value;
}

test {
    _ = @import("atomics.test.zig");
}
