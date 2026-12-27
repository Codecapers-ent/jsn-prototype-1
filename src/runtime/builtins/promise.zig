//
// The Promise constructor and prototype: then, catch and finally; Promise.resolve, reject,
// withResolvers and try; and the combinators all, allSettled, race and any. The promise
// machinery itself (capabilities, reactions, jobs) is promise.zig's.
//

const std = @import("std");
const array = @import("../array.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const iteration = @import("../iteration.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const promise = @import("../promise.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const Capability = promise.Capability;
const NativeCall = define.NativeCall;
const NativeBody = define.NativeBody;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const attribute = property_table.attribute;
const undefined_value = value_module.undefined_value;

//
// Installs Promise and Promise.prototype.
//
pub fn install(rt: *Runtime) void {
    const prototype = object.create_object(rt, runtime_state.intrinsic(rt, .object_prototype));
    define.set_intrinsic(rt, .promise_prototype, prototype);
    const constructor = define.create_constructor(rt, promise_constructor, "Promise", 1, prototype, 0);
    define.set_intrinsic(rt, .promise_constructor, constructor);
    _ = define.define_method(rt, constructor, "all", promise_all, 1);
    _ = define.define_method(rt, constructor, "allSettled", promise_all_settled, 1);
    _ = define.define_method(rt, constructor, "any", promise_any, 1);
    _ = define.define_method(rt, constructor, "race", promise_race, 1);
    _ = define.define_method(rt, constructor, "reject", promise_reject, 1);
    _ = define.define_method(rt, constructor, "resolve", promise_resolve, 1);
    _ = define.define_method(rt, constructor, "try", promise_try, 1);
    _ = define.define_method(rt, constructor, "withResolvers", with_resolvers, 0);
    define.define_getter(rt, constructor, runtime_state.well_known_symbol(rt, .species), species_getter, null);
    _ = define.define_method(rt, prototype, "catch", promise_catch, 1);
    _ = define.define_method(rt, prototype, "finally", promise_finally, 1);
    _ = define.define_method(rt, prototype, "then", promise_then, 2);
    define.define_string_tag(rt, prototype, "Promise");
}

//
// new Promise(executor).
//
pub fn promise_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (call.new_target == undefined_value) {
        return errors.throw_type_error(rt, "Promise constructor cannot be invoked without 'new'");
    }
    const executor = argument(call, 0);
    if (!object.is_callable(executor)) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, "Promise resolver ");
        errors.append_value(rt, &message, executor);
        errors.append_text(rt, &message, " is not a function");
        return errors.throw_built(rt, .type_error, &message);
    }
    const prototype = try function.prototype_from_constructor(rt, call.new_target, .promise_prototype);
    const made = promise.create_promise(rt, prototype);
    const resolving = promise.create_resolving_functions(rt, made);
    _ = function.call(rt, executor, undefined_value, &resolving) catch {
        const thrown = promise.take_exception(rt);
        _ = try function.call(rt, resolving[1], undefined_value, &.{thrown});
    };
    return made;
}

//
// get Promise[Symbol.species]: `this`.
//
pub fn species_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    return call.this;
}

//
// SpeciesConstructor(O, default).
//
pub fn species_constructor(rt: *Runtime, target: Value, comptime default: runtime_state.Intrinsic) Thrown!Value {
    return species_constructor_in(rt, target, comptime runtime_state.area_of(default), default);
}

//
// SpeciesConstructor(O, default) for a default picked at run time from the intrinsics of `area`.
//
pub fn species_constructor_in(rt: *Runtime, target: Value, comptime area: runtime_state.Area, default: runtime_state.Intrinsic) Thrown!Value {
    const constructor = try object.get_named(rt, target, .constructor);
    if (constructor == undefined_value) {
        return runtime_state.intrinsic_in(rt, area, default);
    }
    if (!value_module.is_object(constructor)) {
        return errors.throw_type_error(rt, "The .constructor property is not an object");
    }
    const species = try object.get(rt, constructor, runtime_state.well_known_symbol(rt, .species), constructor);
    if (value_module.is_nullish(species)) {
        return runtime_state.intrinsic_in(rt, area, default);
    }
    if (object.is_constructor(species)) {
        return species;
    }
    return errors.throw_type_error(rt, "object.constructor[Symbol.species] is not a constructor");
}

//
// Throws the TypeError of a Promise.prototype method called on something that is not a promise.
//
pub fn throw_incompatible(rt: *Runtime, method: []const u8, receiver: Value) Thrown {
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, "Method Promise.prototype.");
    errors.append_text(rt, &message, method);
    errors.append_text(rt, &message, " called on incompatible receiver ");
    errors.append_plain_value(rt, &message, receiver);
    return errors.throw_built(rt, .type_error, &message);
}

//
// Promise.prototype.then(onFulfilled, onRejected).
//
pub fn promise_then(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (!promise.is_promise(call.this)) {
        return throw_incompatible(rt, "then", call.this);
    }
    const constructor = try species_constructor(rt, call.this, .promise_constructor);
    rt.async_promise_trigger = promise.promise_of(call.this).async_id;
    rt.promise_hook_parent = call.this;
    const capability = promise.new_capability(rt, constructor) catch |err| {
        rt.async_promise_trigger = 0;
        rt.promise_hook_parent = value_module.undefined_value;
        return err;
    };
    rt.async_promise_trigger = 0;
    rt.promise_hook_parent = value_module.undefined_value;
    promise.perform_then(rt, call.this, argument(call, 0), argument(call, 1), capability, undefined_value);
    return capability.promise;
}

//
// Promise.prototype.catch(onRejected): this.then(undefined, onRejected).
//
pub fn promise_catch(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const then_key = runtime_state.name_value(rt, .then);
    return function.invoke(rt, call.this, then_key, &.{ undefined_value, argument(call, 0) });
}

//
// The slots of the closures finally makes: the onFinally callback and the constructor.
//
pub const finally_slot = struct {
    pub const callback: usize = 0;
    pub const constructor: usize = 1;
    pub const value: usize = 2;
};

//
// Promise.prototype.finally(onFinally): calls onFinally on either outcome, then passes the value
// or reason through once onFinally's result settles.
//
pub fn promise_finally(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (!value_module.is_object(call.this)) {
        return throw_incompatible(rt, "finally", call.this);
    }
    const constructor = try species_constructor(rt, call.this, .promise_constructor);
    const on_finally = argument(call, 0);
    var then_finally = on_finally;
    var catch_finally = on_finally;
    if (object.is_callable(on_finally)) {
        then_finally = make_closure(rt, then_finally_body, 1, on_finally, constructor);
        catch_finally = make_closure(rt, catch_finally_body, 1, on_finally, constructor);
    }
    const then_key = runtime_state.name_value(rt, .then);
    return function.invoke(rt, call.this, then_key, &.{ then_finally, catch_finally });
}

//
// Makes an anonymous native closure with two captured values.
//
pub fn make_closure(rt: *Runtime, comptime body: NativeBody, length: u32, first: Value, second: Value) Value {
    const made = define.create_function(rt, body, runtime_state.name_value(rt, .empty), length);
    const slots = define.slots_of(made);
    slots[0] = first;
    slots[1] = second;
    return made;
}

//
// The settling part of finally: calls onFinally, then returns PromiseResolve(C, result).then of
// a closure that returns or throws the original outcome.
//
pub fn finish_finally(rt: *Runtime, call: *const NativeCall, comptime pass: NativeBody) Thrown!Value {
    const slots = define.slots_of(call.callee);
    const result = try function.call(rt, slots[finally_slot.callback], undefined_value, &.{});
    const settled = try promise.promise_resolve(rt, slots[finally_slot.constructor], result);
    const passer = define.create_function(rt, pass, runtime_state.name_value(rt, .empty), 0);
    define.slots_of(passer)[finally_slot.value] = argument(call, 0);
    const then_key = runtime_state.name_value(rt, .then);
    return function.invoke(rt, settled, then_key, &.{passer});
}

//
// thenFinally(value).
//
pub fn then_finally_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return finish_finally(rt, call, return_value_body);
}

//
// catchFinally(reason).
//
pub fn catch_finally_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return finish_finally(rt, call, throw_reason_body);
}

//
// Returns the value finally kept.
//
pub fn return_value_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    return define.slots_of(call.callee)[finally_slot.value];
}

//
// Throws the reason finally kept.
//
pub fn throw_reason_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return runtime_state.throw_value(rt, define.slots_of(call.callee)[finally_slot.value]);
}

//
// Throws when a static Promise function's `this` is not an object.
//
pub fn require_object_this(rt: *Runtime, call: *const NativeCall, name: []const u8) Thrown!void {
    if (!value_module.is_object(call.this)) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, name);
        errors.append_text(rt, &message, " called on non-object");
        return errors.throw_built(rt, .type_error, &message);
    }
}

//
// Promise.resolve(value).
//
pub fn promise_resolve(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try require_object_this(rt, call, "PromiseResolve");
    return promise.promise_resolve(rt, call.this, argument(call, 0));
}

//
// Promise.reject(reason).
//
pub fn promise_reject(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try require_object_this(rt, call, "PromiseReject");
    const capability = try promise.new_capability(rt, call.this);
    try promise.reject_capability(rt, capability, argument(call, 0));
    return capability.promise;
}

//
// Gives a capability of the intrinsic promise real resolve and reject functions, for code that
// passes them to user code.
//
pub fn with_functions(rt: *Runtime, capability: Capability) Capability {
    if (capability.resolve != undefined_value) {
        return capability;
    }
    const resolving = promise.create_resolving_functions(rt, capability.promise);
    return .{
        .promise = capability.promise,
        .resolve = resolving[0],
        .reject = resolving[1],
    };
}

//
// Promise.withResolvers(): { promise, resolve, reject }.
//
pub fn with_resolvers(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try require_object_this(rt, call, "Promise.withResolvers");
    const capability = with_functions(rt, try promise.new_capability(rt, call.this));
    const result = object.create_plain_object(rt);
    _ = try object.create_data_property(rt, result, define.key_of(rt, "promise"), capability.promise);
    _ = try object.create_data_property(rt, result, runtime_state.name_value(rt, .resolve), capability.resolve);
    _ = try object.create_data_property(rt, result, runtime_state.name_value(rt, .reject), capability.reject);
    return result;
}

//
// Promise.try(callback, ...arguments): a promise of the callback's result or throw.
//
pub fn promise_try(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try require_object_this(rt, call, "Promise.try");
    const capability = try promise.new_capability(rt, call.this);
    var arguments: []const Value = &.{};
    if (call.arguments.len > 1) {
        arguments = call.arguments[1..];
    }
    const result = function.call(rt, argument(call, 0), undefined_value, arguments) catch {
        try promise.reject_capability(rt, capability, promise.take_exception(rt));
        return capability.promise;
    };
    try promise.resolve_capability(rt, capability, result);
    return capability.promise;
}

//
// Which combinator runs.
//
pub const Combinator = enum {
    all,
    all_settled,
    any,
    race,
};

//
// The positions of a combinator's shared record, an internal array: the values (or errors)
// array, the count of elements still pending, and the capability.
//
pub const record_position = struct {
    pub const values: usize = 0;
    pub const remaining: usize = 1;
    pub const promise: usize = 2;
    pub const resolve: usize = 3;
    pub const reject: usize = 4;
};

//
// The slots of an element function: the record, the element's index and whether it ran.
//
pub const element_slot = struct {
    pub const record: usize = 0;
    pub const index: usize = 1;
    pub const already_called: usize = 2;
};

//
// Promise.all(iterable).
//
pub fn promise_all(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return run_combinator(rt, call, .all);
}

//
// Promise.allSettled(iterable).
//
pub fn promise_all_settled(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return run_combinator(rt, call, .all_settled);
}

//
// Promise.any(iterable).
//
pub fn promise_any(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return run_combinator(rt, call, .any);
}

//
// Promise.race(iterable).
//
pub fn promise_race(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return run_combinator(rt, call, .race);
}

//
// The shared start of the combinators: the capability, C.resolve, the iterator, and the loop;
// an abrupt completion rejects the capability's promise (closing the iterator when the
// completion came from outside it).
//
pub fn run_combinator(rt: *Runtime, call: *const NativeCall, combinator: Combinator) Thrown!Value {
    const constructor = call.this;
    const capability = with_functions(rt, try promise.new_capability(rt, constructor));
    const resolve_function = object.get(rt, constructor, runtime_state.name_value(rt, .resolve), constructor) catch {
        return reject_with_exception(rt, capability);
    };
    if (!object.is_callable(resolve_function)) {
        const reason = errors.create_error(rt, .type_error, "Promise resolve or reject function is not callable");
        try promise.reject_capability(rt, capability, reason);
        return capability.promise;
    }
    const record = iteration.get_iterator(rt, argument(call, 0), false) catch {
        return reject_with_exception(rt, capability);
    };
    combinator_loop(rt, constructor, resolve_function, record, capability, combinator) catch {
        const thrown = promise.take_exception(rt);
        iteration.close_on_throw(rt, record);
        try promise.reject_capability(rt, capability, thrown);
    };
    return capability.promise;
}

//
// Rejects a capability with the pending exception and returns its promise.
//
pub fn reject_with_exception(rt: *Runtime, capability: Capability) Thrown!Value {
    try promise.reject_capability(rt, capability, promise.take_exception(rt));
    return capability.promise;
}

//
// PerformPromiseAll / AllSettled / Any / Race: resolves each value with C.resolve and subscribes
// element functions to it; settles the capability once no element is pending.
//
pub fn combinator_loop(
    rt: *Runtime,
    constructor: Value,
    resolve_function: Value,
    record: Value,
    capability: Capability,
    combinator: Combinator,
) Thrown!void {
    const values = array.create_array(rt, 0);
    const shared = array.create_array_from(rt, &.{
        values,
        value_module.from_number(1),
        capability.promise,
        capability.resolve,
        capability.reject,
    });
    var index: f64 = 0;
    while (true) {
        const next = try iteration.step(rt, record);
        if (next == value_module.empty_value) {
            break;
        }
        if (combinator != .race) {
            array.append(rt, values, undefined_value);
        }
        const next_promise = try function.call(rt, resolve_function, constructor, &.{next});
        var on_fulfilled = capability.resolve;
        var on_rejected = capability.reject;
        switch (combinator) {
            .all => {
                on_fulfilled = element_function(rt, all_resolve_element, shared, index);
            },
            .all_settled => {
                on_fulfilled = element_function(rt, settled_fulfill_element, shared, index);
                on_rejected = element_function(rt, settled_reject_element, shared, index);
                share_called_flag(on_fulfilled, on_rejected);
            },
            .any => {
                on_rejected = element_function(rt, any_reject_element, shared, index);
            },
            .race => {},
        }
        if (combinator != .race) {
            _ = adjust_remaining(shared, 1);
        }
        const then_key = runtime_state.name_value(rt, .then);
        _ = try function.invoke(rt, next_promise, then_key, &.{ on_fulfilled, on_rejected });
        index += 1;
    }
    if (combinator == .race) {
        return;
    }
    if (adjust_remaining(shared, -1) == 0) {
        try settle_combinator(rt, shared, combinator);
    }
}

//
// Makes an element function of a combinator for one index.
//
pub fn element_function(rt: *Runtime, comptime body: NativeBody, shared: Value, index: f64) Value {
    const made = define.create_function(rt, body, runtime_state.name_value(rt, .empty), 1);
    const slots = define.slots_of(made);
    slots[element_slot.record] = shared;
    slots[element_slot.index] = value_module.from_number(index);
    slots[element_slot.already_called] = value_module.false_value;
    return made;
}

//
// Makes allSettled's two element functions of an index share one already-called flag: the flag
// slot of the first holds the second function, whose own slot holds the flag.
//
pub fn share_called_flag(first: Value, second: Value) void {
    define.slots_of(first)[element_slot.already_called] = second;
}

//
// Marks an element function as called; returns false when it (or its allSettled partner) ran.
//
pub fn claim_element(callee: Value) bool {
    var flag_holder = callee;
    const own = define.slots_of(callee)[element_slot.already_called];
    if (value_module.is_object(own)) {
        flag_holder = own;
    }
    const slots = define.slots_of(flag_holder);
    if (slots[element_slot.already_called] == value_module.true_value) {
        return false;
    }
    slots[element_slot.already_called] = value_module.true_value;
    return true;
}

//
// Adds to the remaining-elements count of a record and returns the new count.
//
pub fn adjust_remaining(shared: Value, delta: f64) f64 {
    const items = array.dense_elements_of(shared);
    const count = value_module.to_number_unchecked(items[record_position.remaining]) + delta;
    items[record_position.remaining] = value_module.from_number(count);
    return count;
}

//
// Settles a combinator's capability once every element settled: resolves with the values, or
// for any, rejects with an AggregateError of the errors.
//
pub fn settle_combinator(rt: *Runtime, shared: Value, combinator: Combinator) Thrown!void {
    const items = array.dense_elements_of(shared);
    const capability: Capability = .{
        .promise = items[record_position.promise],
        .resolve = items[record_position.resolve],
        .reject = items[record_position.reject],
    };
    const values = items[record_position.values];
    if (combinator == .any) {
        const prototype = runtime_state.intrinsic(rt, .aggregate_error_prototype);
        const message = string.string_from_latin1(rt, "All promises were rejected");
        const aggregate = try errors.create_error_object(rt, prototype, message);
        object.define_builtin_property(rt, aggregate, runtime_state.name_value(rt, .errors), values);
        _ = try function.call(rt, capability.reject, undefined_value, &.{aggregate});
        return;
    }
    _ = try function.call(rt, capability.resolve, undefined_value, &.{values});
}

//
// Stores an element's result and settles the combinator when it was the last one pending.
//
pub fn store_element(rt: *Runtime, call: *const NativeCall, result: Value, combinator: Combinator) Thrown!Value {
    if (!claim_element(call.callee)) {
        return undefined_value;
    }
    const slots = define.slots_of(call.callee);
    const shared = slots[element_slot.record];
    const index: usize = @intFromFloat(value_module.to_number_unchecked(slots[element_slot.index]));
    const values = array.dense_elements_of(shared)[record_position.values];
    array.dense_elements_of(values)[index] = result;
    if (adjust_remaining(shared, -1) == 0) {
        try settle_combinator(rt, shared, combinator);
    }
    return undefined_value;
}

//
// Promise.all's resolve element function.
//
pub fn all_resolve_element(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return store_element(rt, call, argument(call, 0), .all);
}

//
// Makes an allSettled result object: { status, value } or { status, reason }.
//
pub fn settled_result(rt: *Runtime, status: runtime_state.Name, key: runtime_state.Name, value: Value) Thrown!Value {
    const result = object.create_plain_object(rt);
    const status_key = runtime_state.name_value(rt, .status);
    _ = try object.create_data_property(rt, result, status_key, runtime_state.name_value(rt, status));
    _ = try object.create_data_property(rt, result, runtime_state.name_value(rt, key), value);
    return result;
}

//
// Promise.allSettled's fulfill element function.
//
pub fn settled_fulfill_element(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const result = try settled_result(rt, .fulfilled, .value, argument(call, 0));
    return store_element(rt, call, result, .all_settled);
}

//
// Promise.allSettled's reject element function.
//
pub fn settled_reject_element(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const result = try settled_result(rt, .rejected, .reason, argument(call, 0));
    return store_element(rt, call, result, .all_settled);
}

//
// Promise.any's reject element function.
//
pub fn any_reject_element(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return store_element(rt, call, argument(call, 0), .any);
}

test {
    _ = @import("promise.test.zig");
}
