//
// node:internal/fixed_queue, node v26.15.0's lib/internal/fixed_queue.js translated to Zig:
// FixedCircularBuffer, a ring of kSize slots whose `top` and `bottom` wrap with kMask, and
// FixedQueue, a linked list of such buffers that recycles up to 64 emptied ones in its
// static #pool. The module's default export is FixedQueue; node:events' `on` keeps its
// unconsumed events and promises in two of them. The fields are ordinary properties, as
// node's are, and the static #pool is the array in the module state.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const function = @import("../function.zig");
const node_modules = @import("node-modules.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const operators = @import("../operators.zig");
const runtime_state = @import("../runtime-state.zig");
const value_module = @import("../value.zig");

const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const undefined_value = value_module.undefined_value;
const null_value = value_module.null_value;

//
// const kSize = 2048: the slots of one FixedCircularBuffer.
//
pub const k_size: f64 = 2048;

//
// const kMask = kSize - 1: wraps an index to the buffer.
//
pub const k_mask: i32 = 2047;

//
// Runs the module: makes the two classes and exports FixedQueue as the default export.
//
pub fn evaluate_fixed_queue(rt: *Runtime, index: u64) Thrown!void {
    const state = try create_classes(rt);
    try node_modules.set_export(rt, index, "default", try node_shared.state_get(rt, state, "FixedQueue"));
}

//
// Makes FixedCircularBuffer and FixedQueue, with FixedQueue's static #pool, keeping each
// in the returned state.
//
pub fn create_classes(rt: *Runtime) Thrown!Value {
    const state = node_shared.make_state(rt);
    const buffer_prototype = object.create_plain_object(rt);
    const buffer = node_shared.create_class(rt, construct_buffer, "FixedCircularBuffer", 0, buffer_prototype, 0, state);
    node_shared.define_kept_method(rt, buffer_prototype, "isEmpty", buffer_is_empty, 0, state, false, @src());
    node_shared.define_kept_method(rt, buffer_prototype, "isFull", buffer_is_full, 0, state, false, @src());
    node_shared.define_kept_method(rt, buffer_prototype, "push", buffer_push, 1, state, false, @src());
    node_shared.define_kept_method(rt, buffer_prototype, "shift", buffer_shift, 0, state, false, @src());
    node_shared.state_set(rt, state, "FixedCircularBuffer", buffer);
    const queue_prototype = object.create_plain_object(rt);
    const queue = node_shared.create_class(rt, construct_queue, "FixedQueue", 0, queue_prototype, 0, state);
    node_shared.define_kept_method(rt, queue_prototype, "isEmpty", queue_is_empty, 0, state, false, @src());
    node_shared.define_kept_method(rt, queue_prototype, "push", queue_push, 1, state, false, @src());
    node_shared.define_kept_method(rt, queue_prototype, "shift", queue_shift, 0, state, false, @src());
    node_shared.state_set(rt, state, "FixedQueue", queue);
    // static #pool = [];
    node_shared.state_set(rt, state, "pool", node_shared.make_array(rt));
    return state;
}

//
// this.field, read as JavaScript reads it.
//
fn get(rt: *Runtime, target: Value, name: []const u8) Thrown!Value {
    return node_shared.property(rt, target, name);
}

//
// this.field = value.
//
fn put(rt: *Runtime, target: Value, name: []const u8, value: Value) Thrown!void {
    try node_shared.set_property(rt, target, name, value);
}

//
// (value + 1) & kMask, with + and & as JavaScript's operators.
//
fn wrap_next(rt: *Runtime, value: Value) Thrown!Value {
    const next = try operators.add(rt, value, value_module.from_number(1));
    return operators.numeric(rt, .bitwise_and, next, value_module.from_number(@floatFromInt(k_mask)));
}

//
// new FixedCircularBuffer(): bottom and top 0, a list of kSize undefined slots made with
// ArrayPrototypeFill(new Array(kSize), undefined), and no next buffer.
//
pub fn construct_buffer(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "FixedCircularBuffer");
    const array_builtins = @import("array.zig");
    const state = node_shared.state_of(call);
    const class = try node_shared.state_get(rt, state, "FixedCircularBuffer");
    const made = object.create_object(rt, try node_shared.prototype_from_new_target(rt, call, try get(rt, class, "prototype")));
    try put(rt, made, "bottom", value_module.from_number(0));
    try put(rt, made, "top", value_module.from_number(0));
    const array_class = runtime_state.intrinsic(rt, .array_constructor);
    const list = try function.construct(rt, array_class, &.{value_module.from_number(k_size)}, array_class);
    try put(rt, made, "list", try node_shared.call_primordial(rt, array_builtins.fill, list, &.{undefined_value}));
    try put(rt, made, "next", null_value);
    return made;
}

//
// isEmpty(): this.top === this.bottom.
//
pub fn buffer_is_empty(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return value_module.from_boolean(operators.strictly_equal(rt, try get(rt, call.this, "top"), try get(rt, call.this, "bottom")));
}

//
// isFull(): ((this.top + 1) & kMask) === this.bottom.
//
pub fn buffer_is_full(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return value_module.from_boolean(operators.strictly_equal(rt, try wrap_next(rt, try get(rt, call.this, "top")), try get(rt, call.this, "bottom")));
}

//
// push(data): this.list[this.top] = data; this.top = (this.top + 1) & kMask.
//
pub fn buffer_push(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const list = try get(rt, call.this, "list");
    const top = try get(rt, call.this, "top");
    try object.set_property(rt, list, try conversions.to_property_key(rt, top), argument(call, 0));
    try put(rt, call.this, "top", try wrap_next(rt, try get(rt, call.this, "top")));
    return undefined_value;
}

//
// shift(): the item at bottom, emptied and bottom moved on, or null when that slot holds
// undefined.
//
pub fn buffer_shift(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const list = try get(rt, call.this, "list");
    const next_item = try object.get_property(rt, list, try conversions.to_property_key(rt, try get(rt, call.this, "bottom")));
    if (next_item == undefined_value) {
        return null_value;
    }
    const again = try get(rt, call.this, "list");
    try object.set_property(rt, again, try conversions.to_property_key(rt, try get(rt, call.this, "bottom")), undefined_value);
    try put(rt, call.this, "bottom", try wrap_next(rt, try get(rt, call.this, "bottom")));
    return next_item;
}

//
// FixedQueue.#pool.pop() ?? new FixedCircularBuffer().
//
fn pooled_or_new_buffer(rt: *Runtime, state: Value) Thrown!Value {
    const pooled = try node_shared.call_method(rt, try node_shared.state_get(rt, state, "pool"), "pop", &.{});
    if (!value_module.is_nullish(pooled)) {
        return pooled;
    }
    const class = try node_shared.state_get(rt, state, "FixedCircularBuffer");
    return function.construct(rt, class, &.{}, class);
}

//
// new FixedQueue(): this.head = this.tail = a buffer from the pool or a new one.
//
pub fn construct_queue(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "FixedQueue");
    const state = node_shared.state_of(call);
    const class = try node_shared.state_get(rt, state, "FixedQueue");
    const made = object.create_object(rt, try node_shared.prototype_from_new_target(rt, call, try get(rt, class, "prototype")));
    const buffer = try pooled_or_new_buffer(rt, state);
    try put(rt, made, "tail", buffer);
    try put(rt, made, "head", buffer);
    return made;
}

//
// isEmpty(): this.head.isEmpty().
//
pub fn queue_is_empty(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return node_shared.call_method(rt, try get(rt, call.this, "head"), "isEmpty", &.{});
}

//
// push(data): a full head gets a new buffer (from the pool or new) as its next and as the
// head, then the head takes the data.
//
pub fn queue_push(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    if (conversions.to_boolean(try node_shared.call_method(rt, try get(rt, call.this, "head"), "isFull", &.{}))) {
        const buffer = try pooled_or_new_buffer(rt, state);
        try put(rt, try get(rt, call.this, "head"), "next", buffer);
        try put(rt, call.this, "head", buffer);
    }
    _ = try node_shared.call_method(rt, try get(rt, call.this, "head"), "push", &.{argument(call, 0)});
    return undefined_value;
}

//
// shift(): the tail's next item; a tail left empty with a next buffer gives way to it, is
// reset and goes back to the pool while the pool holds fewer than 64.
//
pub fn queue_shift(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const tail = try get(rt, call.this, "tail");
    const next = try node_shared.call_method(rt, tail, "shift", &.{});
    if (conversions.to_boolean(try node_shared.call_method(rt, tail, "isEmpty", &.{})) and (try get(rt, tail, "next")) != null_value) {
        try put(rt, call.this, "tail", try get(rt, tail, "next"));
        try put(rt, tail, "next", null_value);
        try put(rt, tail, "bottom", value_module.from_number(0));
        try put(rt, tail, "top", value_module.from_number(0));
        const pool = try node_shared.state_get(rt, state, "pool");
        if (try operators.compare(rt, .less, try get(rt, pool, "length"), value_module.from_number(64))) {
            _ = try node_shared.call_method(rt, pool, "push", &.{tail});
        }
    }
    return next;
}

test {
    _ = @import("node-internal-fixed-queue.test.zig");
}
