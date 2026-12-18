//
// Iterator records for for-of, spread, destructuring and yield*: GetIterator (with a fast path
// for arrays whose iteration is unmodified), async iterators (async ones, and sync ones whose
// values are awaited as an async-from-sync iterator would), stepping, closing, and for-in key
// enumeration.
//

const std = @import("std");
const array = @import("array.zig");
const async_function = @import("async-function.zig");
const conversions = @import("conversions.zig");
const errors = @import("errors.zig");
const function = @import("function.zig");
const object = @import("object.zig");
const object_layout = @import("object-layout.zig");
const runtime_state = @import("runtime-state.zig");
const value_array = @import("value-array.zig");
const value_module = @import("value.zig");

const assert = std.debug.assert;
const IteratorRecordObject = object_layout.IteratorRecordObject;
const ForInIteratorObject = object_layout.ForInIteratorObject;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const empty_value = value_module.empty_value;
const undefined_value = value_module.undefined_value;

//
// The values of IteratorRecordObject.is_async: a sync iterator, an async iterator whose results
// are awaited, or a sync iterator used by for-await whose values are awaited.
//
pub const record_sync: u64 = 0;
pub const record_async: u64 = 1;
pub const record_sync_as_async: u64 = 2;

//
// Makes an iterator record object.
//
pub fn create_record(rt: *Runtime, iterator: Value, next_method: Value, is_async: u64) Value {
    const made = object.allocate_object(rt, IteratorRecordObject, .iterator_record, value_module.null_value);
    made.iterator = iterator;
    made.next_method = next_method;
    made.done = 0;
    made.fast_array = 0;
    made.index = 0;
    made.is_async = is_async;
    return object_layout.value_of_object(&made.object);
}

//
// Returns whether iterating an array would run the built-in array iterator unchanged: its
// Symbol.iterator is the original Array.prototype.values and %ArrayIteratorPrototype%.next is
// the original.
//
pub fn is_plain_array_iteration(rt: *Runtime, value: Value) Thrown!bool {
    if (!value_module.is_object(value) or object_layout.class_of(value) != .array) {
        return false;
    }
    const key = runtime_state.well_known_symbol(rt, .iterator);
    const method = try object.get(rt, value, key, value);
    if (method != runtime_state.intrinsic(rt, .array_prototype_values)) {
        return false;
    }
    const prototype = runtime_state.intrinsic(rt, .array_iterator_prototype);
    const next = try object.get_named(rt, prototype, .next);
    return next == runtime_state.intrinsic(rt, .array_iterator_prototype_next);
}

//
// GetIterator(value, sync or async): the record of value[Symbol.iterator]() (or
// Symbol.asyncIterator, falling back to a sync iterator whose values are awaited).
//
pub fn get_iterator(rt: *Runtime, value: Value, is_async: bool) Thrown!Value {
    if (!is_async and try is_plain_array_iteration(rt, value)) {
        const record = create_record(rt, value, undefined_value, record_sync);
        object_layout.layout_of(IteratorRecordObject, record).fast_array = 1;
        return record;
    }
    return get_iterator_from_method(rt, value, is_async);
}

//
// GetIterator without the plain-array shortcut: the record always holds the iterator object
// and its next method (yield* calls next, throw and return on it directly).
//
pub fn get_iterator_from_method(rt: *Runtime, value: Value, is_async: bool) Thrown!Value {
    var kind = record_sync;
    var method = undefined_value;
    if (is_async) {
        method = try __get_iterator_method(rt, value, .async_iterator);
        kind = record_async;
    }
    if (method == undefined_value) {
        method = try __get_iterator_method(rt, value, .iterator);
        if (is_async) {
            kind = record_sync_as_async;
        }
    }
    if (!object.is_callable(method)) {
        var message: errors.MessageText = .empty;
        errors.append_value(rt, &message, value);
        if (is_async) {
            errors.append_text(rt, &message, " is not async iterable");
        } else {
            errors.append_text(rt, &message, " is not iterable");
        }
        return errors.throw_built(rt, .type_error, &message);
    }
    const iterator = try function.call(rt, method, value, &.{});
    if (!value_module.is_object(iterator)) {
        return errors.throw_type_error(rt, "Result of the Symbol.iterator method is not an object");
    }
    const next_method = try object.get_named(rt, iterator, .next);
    return create_record(rt, iterator, next_method, kind);
}

//
// GetIteratorFromMethod(value, method): the record of method.call(value), for a caller that
// has already read the method. A plain array whose method is the original
// Array.prototype.values and whose iterator's next is unchanged iterates without an iterator
// object, as get_iterator does.
//
pub fn get_iterator_with_method(rt: *Runtime, value: Value, method: Value) Thrown!Value {
    if (value_module.is_object(value) and object_layout.class_of(value) == .array and
        method == runtime_state.intrinsic(rt, .array_prototype_values))
    {
        const prototype = runtime_state.intrinsic(rt, .array_iterator_prototype);
        const next = try object.get_named(rt, prototype, .next);
        if (next == runtime_state.intrinsic(rt, .array_iterator_prototype_next)) {
            const record = create_record(rt, value, undefined_value, record_sync);
            object_layout.layout_of(IteratorRecordObject, record).fast_array = 1;
            return record;
        }
    }
    if (!object.is_callable(method)) {
        var message: errors.MessageText = .empty;
        errors.append_value(rt, &message, value);
        errors.append_text(rt, &message, " is not iterable");
        return errors.throw_built(rt, .type_error, &message);
    }
    const iterator = try function.call(rt, method, value, &.{});
    if (!value_module.is_object(iterator)) {
        return errors.throw_type_error(rt, "Result of the Symbol.iterator method is not an object");
    }
    const next_method = try object.get_named(rt, iterator, .next);
    return create_record(rt, iterator, next_method, record_sync);
}

//
// Returns value[symbol], or UNDEFINED for undefined and null (so the caller throws "not
// iterable").
//
pub fn __get_iterator_method(rt: *Runtime, value: Value, which: runtime_state.WellKnownSymbol) Thrown!Value {
    if (value_module.is_nullish(value)) {
        return undefined_value;
    }
    const method = try conversions.get_value_property(rt, value, runtime_state.well_known_symbol(rt, which));
    if (value_module.is_nullish(method)) {
        return undefined_value;
    }
    return method;
}

//
// IteratorStep then IteratorValue: the next value, or EMPTY when the iterator is done. For an
// async record the result is awaited; for a sync record used by for-await the value is. A
// failing step marks the record done, so closing it calls nothing.
//
pub fn step(rt: *Runtime, record_value: Value) Thrown!Value {
    const record = object_layout.layout_of(IteratorRecordObject, record_value);
    if (record.done != 0) {
        return empty_value;
    }
    if (record.fast_array != 0) {
        if (record.index >= array.length_of(record.iterator)) {
            record.done = 1;
            return empty_value;
        }
        const key = object.key_from_number(rt, @floatFromInt(record.index));
        record.index += 1;
        return object.get(rt, record.iterator, key, record.iterator);
    }
    record.done = 1;
    var result = try function.call(rt, record.next_method, record.iterator, &.{});
    if (record.is_async == record_async) {
        result = try async_function.await_value(rt, result);
    }
    if (!value_module.is_object(result)) {
        var message: errors.MessageText = .empty;
        errors.append_text(rt, &message, "Iterator result ");
        errors.append_value(rt, &message, result);
        errors.append_text(rt, &message, " is not an object");
        return errors.throw_built(rt, .type_error, &message);
    }
    if (conversions.to_boolean(try object.get_named(rt, result, .done))) {
        return empty_value;
    }
    var value = try object.get_named(rt, result, .value);
    if (record.is_async == record_sync_as_async) {
        value = async_function.await_value(rt, value) catch {
            //
            // AsyncFromSyncIteratorContinuation closes the sync iterator when the value it
            // yielded is a rejected promise, so the record is not done yet for close_on_throw.
            //
            record.done = 0;
            close_on_throw(rt, record_value);
            return error.Thrown;
        };
    }
    record.done = 0;
    return value;
}

//
// IteratorStep alone: advances the iterator and reports whether it is done, without reading the
// result's value. Iterator.prototype.drop skips values this way, so a value getter never runs.
//
pub fn step_skipping_value(rt: *Runtime, record_value: Value) Thrown!bool {
    const record = object_layout.layout_of(IteratorRecordObject, record_value);
    assert(record.is_async != record_async);
    if (record.done != 0) {
        return true;
    }
    if (record.fast_array != 0) {
        if (record.index >= array.length_of(record.iterator)) {
            record.done = 1;
            return true;
        }
        record.index += 1;
        return false;
    }
    record.done = 1;
    const result = try function.call(rt, record.next_method, record.iterator, &.{});
    if (!value_module.is_object(result)) {
        var message: errors.MessageText = .empty;
        errors.append_text(rt, &message, "Iterator result ");
        errors.append_value(rt, &message, result);
        errors.append_text(rt, &message, " is not an object");
        return errors.throw_built(rt, .type_error, &message);
    }
    if (conversions.to_boolean(try object.get_named(rt, result, .done))) {
        return true;
    }
    record.done = 0;
    return false;
}

//
// IteratorClose for a normal completion: calls the iterator's `return` (awaiting it for an async
// record) and throws when it throws or returns a non-object.
//
pub fn close_iterator(rt: *Runtime, record_value: Value) Thrown!void {
    const record = object_layout.layout_of(IteratorRecordObject, record_value);
    if (record.done != 0 or record.fast_array != 0) {
        record.done = 1;
        return;
    }
    record.done = 1;
    const return_key = runtime_state.name_value(rt, .@"return");
    const method = try conversions.get_method(rt, record.iterator, return_key);
    if (method == undefined_value) {
        return;
    }
    var result = try function.call(rt, method, record.iterator, &.{});
    if (record.is_async == record_async) {
        result = try async_function.await_value(rt, result);
    }
    if (!value_module.is_object(result)) {
        return errors.throw_type_error(rt, "Iterator result is not an object");
    }
    if (record.is_async == record_sync_as_async) {
        //
        // The async-from-sync iterator's return awaits the result's value
        // (AsyncFromSyncIteratorContinuation) and AsyncIteratorClose then awaits the promise
        // that settles with it, one more turn.
        //
        _ = try object.get_named(rt, result, .done);
        _ = try async_function.await_value(rt, try object.get_named(rt, result, .value));
        _ = try async_function.await_value(rt, undefined_value);
    }
}

//
// IteratorClose for a throw completion: calls `return` and ignores anything it throws, keeping
// the exception that was pending.
//
pub fn close_on_throw(rt: *Runtime, record_value: Value) void {
    const pending = rt.pending_exception;
    const pending_is_return = rt.pending_is_return;
    close_iterator(rt, record_value) catch {};
    rt.pending_exception = pending;
    rt.pending_is_return = pending_is_return;
}

//
// Starts a for-in loop: the enumerable string keys of the object and its prototypes, each once,
// own keys first, in property order. Undefined and null give no keys.
//
pub fn for_in_create(rt: *Runtime, value: Value) Thrown!Value {
    const made = object.allocate_object(rt, ForInIteratorObject, .for_in_iterator, value_module.null_value);
    made.target = undefined_value;
    made.keys = 0;
    made.key_count = 0;
    made.index = 0;
    const iterator = object_layout.value_of_object(&made.object);
    if (value_module.is_nullish(value)) {
        return iterator;
    }
    const target = try conversions.to_object(rt, value);
    made.target = target;
    var visited: object.KeyList = .{ .cell = 0, .count = 0 };
    var shown: object.KeyList = .{ .cell = 0, .count = 0 };
    var current = target;
    while (value_module.is_object(current)) {
        var keys = try object.own_property_keys(rt, current);
        for (object.keys_of(keys)) |key| {
            if (value_module.is_symbol(key) or __contains(object.keys_of(visited), key)) {
                continue;
            }
            object.append_key(rt, &visited, key);
            var descriptor: object.PropertyDescriptor = .{};
            if (!try object.get_own_property(rt, current, key, &descriptor)) {
                continue;
            }
            if (descriptor.fields & object.descriptor_field.enumerable != 0) {
                object.append_key(rt, &shown, key);
            }
        }
        keys.count = 0;
        current = try object.get_prototype_of(rt, current);
    }
    made.keys = shown.cell;
    made.key_count = shown.count;
    return iterator;
}

//
// Returns whether a key list holds a key.
//
pub fn __contains(keys: []const Value, key: Value) bool {
    for (keys) |known| {
        if (known == key) {
            return true;
        }
    }
    return false;
}

//
// The next for-in key as a string, skipping keys deleted since the loop started, or EMPTY.
//
pub fn for_in_step(rt: *Runtime, iterator: Value) Thrown!Value {
    const state = object_layout.layout_of(ForInIteratorObject, iterator);
    while (state.index < state.key_count) {
        const key = value_array.values_of(state.keys)[state.index];
        state.index += 1;
        if (try object.has_property(rt, state.target, key)) {
            return object.key_to_value(rt, key);
        }
    }
    return empty_value;
}

test {
    _ = @import("iteration.test.zig");
}
