//
// Built-in area: disposable stacks (ECMA-262 2026, explicit resource management).
// DisposableStack and AsyncDisposableStack with their prototypes (use, adopt, defer, move, the
// disposed getter, and dispose or disposeAsync, which is also [Symbol.dispose] or
// [Symbol.asyncDispose]), Iterator.prototype[Symbol.dispose] and
// AsyncIterator.prototype[Symbol.asyncDispose].
//
// A stack holds its resources in an internal array, three values each: what kind of resource it
// is, the value and the function that disposes of it. Disposing calls them last first and joins
// the errors they throw into SuppressedErrors, the newest error outermost. An async stack awaits
// what each call returns before it goes on to the next one.
//

const std = @import("std");
const array = @import("../array.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const error_builtins = @import("error.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const global_object = @import("global-object.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const promise = @import("../promise.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeBody = define.NativeBody;
const NativeCall = define.NativeCall;
const ObjectClass = object_layout.ObjectClass;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const attribute = property_table.attribute;
const empty_value = value_module.empty_value;
const undefined_value = value_module.undefined_value;

//
// A DisposableStack or an AsyncDisposableStack: its resources and whether it has been disposed.
//
pub const DisposableStackObject = extern struct {
    object: object_layout.Object,

    //
    // An internal array of resources, three values each: a resource_kind, the value and the
    // function that disposes of it, in the order they were added.
    //
    resources: Value,

    //
    // 0 while pending, 1 once disposed.
    //
    disposed: u64,
};

//
// How disposing calls a resource's function, the kinds use, adopt and defer add.
//
pub const resource_kind = struct {
    //
    // use(value): calls the value's dispose method with the value as `this`. On an async stack
    // the method is undefined for a null or undefined value, which only makes disposing await.
    //
    pub const method: f64 = 0;

    //
    // adopt(value, onDispose): calls onDispose(value).
    //
    pub const adopted: f64 = 1;

    //
    // defer(onDispose): calls onDispose().
    //
    pub const deferred: f64 = 2;

    //
    // use(value) on an async stack when the value has only [Symbol.dispose]: calls it with the
    // value as `this` and awaits a promise of undefined, or of its error when it throws, as the
    // closure GetDisposeMethod makes does.
    //
    pub const sync_method: f64 = 3;
};

//
// What differs between the two kinds of stack.
//
pub const Flavor = struct {
    //
    // The object class of the stacks.
    //
    class: ObjectClass,

    //
    // The constructor's name, which the messages use.
    //
    name: []const u8,

    //
    // The intrinsic prototype, which `move` gives the new stack.
    //
    prototype: runtime_state.Intrinsic,

    //
    // Whether the stack awaits its resources: AsyncDisposableStack.
    //
    is_async: bool,
};

pub const sync_flavor: Flavor = .{
    .class = .disposable_stack,
    .name = "DisposableStack",
    .prototype = .disposable_stack_prototype,
    .is_async = false,
};

pub const async_flavor: Flavor = .{
    .class = .async_disposable_stack,
    .name = "AsyncDisposableStack",
    .prototype = .async_disposable_stack_prototype,
    .is_async = true,
};

//
// Installs DisposableStack, AsyncDisposableStack, Iterator.prototype[Symbol.dispose] and
// AsyncIterator.prototype[Symbol.asyncDispose].
//
pub fn install(rt: *Runtime) void {
    const writable_configurable = attribute.writable | attribute.configurable;
    install_stack(rt, sync_flavor, .disposable_stack_constructor, "dispose", stack_dispose, .dispose);
    install_stack(rt, async_flavor, .async_disposable_stack_constructor, "disposeAsync", stack_dispose_async, .async_dispose);
    const iterator_prototype = runtime_state.intrinsic(rt, .iterator_prototype);
    _ = define.define_symbol_method(rt, iterator_prototype, .dispose, iterator_dispose, 0, writable_configurable);
    const async_iterator_prototype = runtime_state.intrinsic(rt, .async_iterator_prototype);
    _ = define.define_symbol_method(rt, async_iterator_prototype, .async_dispose, async_iterator_dispose, 0, writable_configurable);
}

//
// Installs one kind of stack: its constructor and prototype, in node's key order.
//
pub fn install_stack(
    rt: *Runtime,
    comptime flavor: Flavor,
    constructor_intrinsic: runtime_state.Intrinsic,
    dispose_name: []const u8,
    comptime dispose_body: NativeBody,
    dispose_symbol: runtime_state.WellKnownSymbol,
) void {
    const writable_configurable = attribute.writable | attribute.configurable;
    const prototype = object.create_object(rt, runtime_state.intrinsic(rt, .object_prototype));
    define.set_intrinsic(rt, flavor.prototype, prototype);
    const constructor = define.create_constructor(rt, constructor_body(flavor), flavor.name, 0, prototype, 0);
    define.set_intrinsic(rt, constructor_intrinsic, constructor);
    _ = define.define_method(rt, prototype, "use", use_body(flavor), 1);
    const dispose = define.define_method(rt, prototype, dispose_name, dispose_body, 0);
    _ = define.define_method(rt, prototype, "adopt", adopt_body(flavor), 2);
    _ = define.define_method(rt, prototype, "defer", defer_body(flavor), 1);
    _ = define.define_method(rt, prototype, "move", move_body(flavor), 0);
    define.define_getter(rt, prototype, define.key_of(rt, "disposed"), disposed_body(flavor), null);
    const dispose_key = runtime_state.well_known_symbol(rt, dispose_symbol);
    object.define_property_with_attributes(rt, prototype, dispose_key, dispose, writable_configurable);
    define.define_string_tag(rt, prototype, flavor.name);
    global_object.define_global(rt, flavor.name, constructor);
}

//
// Makes an empty, pending stack of a class with a prototype.
//
pub fn create_stack(rt: *Runtime, class: ObjectClass, prototype: Value) Value {
    const made = object.allocate_object(rt, DisposableStackObject, class, prototype);
    made.resources = array.create_array(rt, 0);
    made.disposed = 0;
    return object_layout.value_of_object(&made.object);
}

//
// The constructor: a new pending stack, from new.target's prototype.
//
pub fn constructor_body(comptime flavor: Flavor) NativeBody {
    return struct {
        fn body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
            if (call.new_target == undefined_value) {
                return errors.throw_type_error(rt, "Constructor " ++ flavor.name ++ " requires 'new'");
            }
            const prototype = try function.prototype_from_constructor(rt, call.new_target, flavor.prototype);
            return create_stack(rt, flavor.class, prototype);
        }
    }.body;
}

//
// Returns `this` as a stack of a class, else V8's TypeError naming the method.
//
pub fn this_stack(rt: *Runtime, this: Value, class: ObjectClass, method: []const u8) Thrown!*DisposableStackObject {
    if (object_layout.is_class(this, class)) {
        return object_layout.layout_of(DisposableStackObject, this);
    }
    var message: errors.MessageText = .empty;
    errors.append_text(rt, &message, "Method ");
    errors.append_text(rt, &message, method);
    errors.append_text(rt, &message, " called on incompatible receiver ");
    errors.append_plain_value(rt, &message, this);
    return errors.throw_built(rt, .type_error, &message);
}

//
// Returns `this` as a pending stack of a flavor: a TypeError for another value, V8's
// ReferenceError for a disposed stack (which says DisposableStack for both kinds, as V8 does).
//
pub fn pending_stack(rt: *Runtime, this: Value, comptime flavor: Flavor, comptime method: []const u8) Thrown!*DisposableStackObject {
    const full_name = flavor.name ++ ".prototype." ++ method;
    const stack = try this_stack(rt, this, flavor.class, full_name);
    if (stack.disposed != 0) {
        return errors.throw_reference_error(rt, "Cannot call " ++ full_name ++ " on an already-disposed DisposableStack");
    }
    return stack;
}

//
// Adds a resource of a kind to a stack.
//
pub fn add_resource(rt: *Runtime, stack: *DisposableStackObject, kind: f64, value: Value, method: Value) void {
    array.append(rt, stack.resources, value_module.from_number(kind));
    array.append(rt, stack.resources, value);
    array.append(rt, stack.resources, method);
}

//
// Throws V8's TypeError for a value that is not callable: "x is not a function", with the value
// written as V8's NoSideEffectsToString writes it (a string without quotes, {} as #<Object>).
//
pub fn require_callable(rt: *Runtime, value: Value) Thrown!void {
    if (!object.is_callable(value)) {
        var message: errors.MessageText = .empty;
        errors.append_plain_value(rt, &message, value);
        errors.append_text(rt, &message, " is not a function");
        return errors.throw_built(rt, .type_error, &message);
    }
}

//
// get disposed.
//
pub fn disposed_body(comptime flavor: Flavor) NativeBody {
    return struct {
        fn body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
            const stack = try this_stack(rt, call.this, flavor.class, "get " ++ flavor.name ++ ".prototype.disposed");
            return value_module.from_boolean(stack.disposed != 0);
        }
    }.body;
}

//
// use(value): adds the value's dispose method, read now, and returns the value. On a
// DisposableStack, null and undefined add nothing; on an AsyncDisposableStack they add a
// resource with no method, which makes disposing await once.
//
pub fn use_body(comptime flavor: Flavor) NativeBody {
    return struct {
        fn body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
            const stack = try pending_stack(rt, call.this, flavor, "use");
            const value = argument(call, 0);
            if (value_module.is_nullish(value)) {
                if (flavor.is_async) {
                    add_resource(rt, stack, resource_kind.method, value, undefined_value);
                }
                return value;
            }
            if (!value_module.is_object(value)) {
                return errors.throw_type_error(rt, "An object is expected with `using` declarations");
            }
            if (flavor.is_async) {
                const async_key = runtime_state.well_known_symbol(rt, .async_dispose);
                const async_method = try dispose_method(rt, value, async_key);
                if (async_method != undefined_value) {
                    add_resource(rt, stack, resource_kind.method, value, async_method);
                    return value;
                }
            }
            const key = runtime_state.well_known_symbol(rt, .dispose);
            const method = try dispose_method(rt, value, key);
            if (method == undefined_value) {
                return errors.throw_not_callable(rt, key, "function");
            }
            const kind = if (flavor.is_async) resource_kind.sync_method else resource_kind.method;
            add_resource(rt, stack, kind, value, method);
            return value;
        }
    }.body;
}

//
// GetMethod(value, key) for a dispose method, with V8's message naming the symbol, as in
// "Symbol(Symbol.dispose) is not a function", when the method is not callable.
//
pub fn dispose_method(rt: *Runtime, value: Value, key: Value) Thrown!Value {
    const method = try object.get_property(rt, value, key);
    if (value_module.is_nullish(method)) {
        return undefined_value;
    }
    if (!object.is_callable(method)) {
        return errors.throw_not_callable(rt, key, "function");
    }
    return method;
}

//
// adopt(value, onDispose): adds a call of onDispose(value) and returns the value.
//
pub fn adopt_body(comptime flavor: Flavor) NativeBody {
    return struct {
        fn body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
            const stack = try pending_stack(rt, call.this, flavor, "adopt");
            const on_dispose = argument(call, 1);
            try require_callable(rt, on_dispose);
            add_resource(rt, stack, resource_kind.adopted, argument(call, 0), on_dispose);
            return argument(call, 0);
        }
    }.body;
}

//
// defer(onDispose): adds a call of onDispose().
//
pub fn defer_body(comptime flavor: Flavor) NativeBody {
    return struct {
        fn body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
            const stack = try pending_stack(rt, call.this, flavor, "defer");
            const on_dispose = argument(call, 0);
            try require_callable(rt, on_dispose);
            add_resource(rt, stack, resource_kind.deferred, undefined_value, on_dispose);
            return undefined_value;
        }
    }.body;
}

//
// move(): a new stack of the intrinsic prototype (never a subclass's) that takes over the
// resources, leaving this one disposed without disposing of anything.
//
pub fn move_body(comptime flavor: Flavor) NativeBody {
    return struct {
        fn body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
            const stack = try pending_stack(rt, call.this, flavor, "move");
            const moved = create_stack(rt, flavor.class, runtime_state.intrinsic(rt, flavor.prototype));
            object_layout.layout_of(DisposableStackObject, moved).resources = stack.resources;
            stack.resources = array.create_array(rt, 0);
            stack.disposed = 1;
            return moved;
        }
    }.body;
}

//
// Marks a stack disposed and takes its resources.
//
pub fn take_resources(rt: *Runtime, stack: *DisposableStackObject) Value {
    stack.disposed = 1;
    const resources = stack.resources;
    stack.resources = array.create_array(rt, 0);
    return resources;
}

//
// DisposableStack.prototype.dispose() and [Symbol.dispose](): marks the stack disposed and
// disposes of its resources, last first. Does nothing when already disposed.
//
pub fn stack_dispose(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const stack = try this_stack(rt, call.this, .disposable_stack, "DisposableStack.prototype.dispose");
    if (stack.disposed != 0) {
        return undefined_value;
    }
    const resources = take_resources(rt, stack);
    var thrown: ?Value = null;
    var index = array.length_of(resources) / 3;
    while (index > 0) {
        index -= 1;
        const triple = array.dense_elements_of(resources)[index * 3 ..][0..3];
        _ = call_resource(rt, triple[0], triple[1], triple[2]) catch {
            thrown = combine_errors(rt, thrown, take_thrown(rt));
        };
    }
    if (thrown) |error_value| {
        return runtime_state.throw_value(rt, error_value);
    }
    return undefined_value;
}

//
// Calls a resource's function the way its kind says and returns what it returned. A
// sync_method resource returns a promise of undefined, rejected with what the method threw.
//
pub fn call_resource(rt: *Runtime, kind: Value, value: Value, method: Value) Thrown!Value {
    const kind_number = value_module.to_number_unchecked(kind);
    if (kind_number == resource_kind.method) {
        return function.call(rt, method, value, &.{});
    }
    if (kind_number == resource_kind.adopted) {
        return function.call(rt, method, undefined_value, &.{value});
    }
    if (kind_number == resource_kind.deferred) {
        return function.call(rt, method, undefined_value, &.{});
    }
    assert(kind_number == resource_kind.sync_method);
    const made = promise.create_intrinsic_promise(rt);
    _ = function.call(rt, method, value, &.{}) catch {
        promise.reject_promise(rt, made, take_thrown(rt));
        return made;
    };
    promise.fulfill_promise(rt, made, undefined_value);
    return made;
}

//
// Takes the pending exception after a call threw.
//
pub fn take_thrown(rt: *Runtime) Value {
    return promise.take_exception(rt);
}

//
// The error disposing has thrown so far, after a resource threw `error_value`: that error, or a
// SuppressedError of it over the earlier one.
//
pub fn combine_errors(rt: *Runtime, earlier: ?Value, error_value: Value) Value {
    if (earlier) |suppressed| {
        return error_builtins.create_suppressed_error(rt, error_value, suppressed);
    }
    return error_value;
}

//
// Where an async disposal keeps its progress, in an internal array that its continuations hold.
//
pub const async_state = struct {
    //
    // The promise disposeAsync returned.
    //
    pub const promise_value: usize = 0;

    //
    // The resources taken from the stack.
    //
    pub const resources: usize = 1;

    //
    // How many resources are left to dispose of, from the end.
    //
    pub const remaining: usize = 2;

    //
    // The error thrown so far, or EMPTY when none.
    //
    pub const thrown: usize = 3;

    //
    // Whether a resource without a method asked for an await (DisposeResources' needsAwait).
    //
    pub const needs_await: usize = 4;

    //
    // Whether disposing has awaited (hasAwaited).
    //
    pub const has_awaited: usize = 5;

    pub const count: usize = 6;
};

//
// AsyncDisposableStack.prototype.disposeAsync() and [Symbol.asyncDispose](): returns a promise
// that settles once every resource has been disposed of, last first, each result awaited. A
// receiver that is not an AsyncDisposableStack rejects it; a disposed stack resolves it.
//
pub fn stack_dispose_async(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const result = promise.create_intrinsic_promise(rt);
    if (!object_layout.is_class(call.this, .async_disposable_stack)) {
        const reason = errors.create_error(rt, .type_error, "Receiver is not an AsyncDisposableStack");
        promise.reject_promise(rt, result, reason);
        return result;
    }
    const stack = object_layout.layout_of(DisposableStackObject, call.this);
    if (stack.disposed != 0) {
        promise.fulfill_promise(rt, result, undefined_value);
        return result;
    }
    const resources = take_resources(rt, stack);
    var values: [async_state.count]Value = undefined;
    values[async_state.promise_value] = result;
    values[async_state.resources] = resources;
    values[async_state.remaining] = value_module.from_number(@floatFromInt(array.length_of(resources) / 3));
    values[async_state.thrown] = empty_value;
    values[async_state.needs_await] = value_module.false_value;
    values[async_state.has_awaited] = value_module.false_value;
    const state = array.create_array_from(rt, &values);
    try continue_async_dispose(rt, state);
    return result;
}

//
// DisposeResources with the async-dispose hint, from where it left off: disposes of the next
// resources until one returns a value to await, then waits for it; once none are left, awaits
// once more if a resource without a method asked for it, then settles the promise.
//
pub fn continue_async_dispose(rt: *Runtime, state: Value) Thrown!void {
    const resources = array.dense_elements_of(state)[async_state.resources];
    while (true) {
        const fields = array.dense_elements_of(state);
        var remaining: u64 = @intFromFloat(value_module.to_number_unchecked(fields[async_state.remaining]));
        if (remaining == 0) {
            break;
        }
        remaining -= 1;
        fields[async_state.remaining] = value_module.from_number(@floatFromInt(remaining));
        const triple = array.dense_elements_of(resources)[remaining * 3 ..][0..3];
        if (triple[2] == undefined_value) {
            fields[async_state.needs_await] = value_module.true_value;
            continue;
        }
        const result = call_resource(rt, triple[0], triple[1], triple[2]) catch {
            record_async_error(rt, state, take_thrown(rt));
            continue;
        };
        array.dense_elements_of(state)[async_state.has_awaited] = value_module.true_value;
        return await_then_continue(rt, state, result);
    }
    const fields = array.dense_elements_of(state);
    if (fields[async_state.needs_await] == value_module.true_value and fields[async_state.has_awaited] == value_module.false_value) {
        fields[async_state.has_awaited] = value_module.true_value;
        return await_then_continue(rt, state, undefined_value);
    }
    const result = fields[async_state.promise_value];
    if (fields[async_state.thrown] != empty_value) {
        promise.reject_promise(rt, result, fields[async_state.thrown]);
        return;
    }
    promise.fulfill_promise(rt, result, undefined_value);
}

//
// Joins an error a resource threw, or the reason its awaited value rejected with, into the
// error the disposal has thrown so far.
//
pub fn record_async_error(rt: *Runtime, state: Value, error_value: Value) void {
    var earlier: ?Value = null;
    const thrown = array.dense_elements_of(state)[async_state.thrown];
    if (thrown != empty_value) {
        earlier = thrown;
    }
    const combined = combine_errors(rt, earlier, error_value);
    array.dense_elements_of(state)[async_state.thrown] = combined;
}

//
// Await(value) inside DisposeResources: PromiseResolve(%Promise%, value), then go on disposing
// once it settles. When PromiseResolve throws, the error is recorded and disposing goes on now.
//
pub fn await_then_continue(rt: *Runtime, state: Value, value: Value) Thrown!void {
    const constructor = runtime_state.intrinsic(rt, .promise_constructor);
    const awaited = promise.promise_resolve(rt, constructor, value) catch {
        record_async_error(rt, state, take_thrown(rt));
        return continue_async_dispose(rt, state);
    };
    const empty = runtime_state.name_value(rt, .empty);
    const on_fulfilled = define.create_function(rt, async_dispose_fulfilled, empty, 1);
    define.slots_of(on_fulfilled)[0] = state;
    const on_rejected = define.create_function(rt, async_dispose_rejected, empty, 1);
    define.slots_of(on_rejected)[0] = state;
    promise.perform_then(rt, awaited, on_fulfilled, on_rejected, null, undefined_value);
}

//
// The await's fulfillment: goes on disposing.
//
pub fn async_dispose_fulfilled(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try continue_async_dispose(rt, define.slots_of(call.callee)[0]);
    return undefined_value;
}

//
// The await's rejection: records the reason as an error, then goes on disposing.
//
pub fn async_dispose_rejected(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = define.slots_of(call.callee)[0];
    record_async_error(rt, state, argument(call, 0));
    try continue_async_dispose(rt, state);
    return undefined_value;
}

//
// GetMethod(value, "return") for the dispose methods of iterators, with V8's message for a
// `return` that is not callable.
//
pub fn return_method(rt: *Runtime, value: Value) Thrown!Value {
    const method = try conversions.get_value_property(rt, value, runtime_state.name_value(rt, .@"return"));
    if (value_module.is_nullish(method)) {
        return undefined_value;
    }
    if (!object.is_callable(method)) {
        var message: errors.MessageText = .empty;
        errors.append_text(rt, &message, "'");
        errors.append_plain_value(rt, &message, method);
        errors.append_text(rt, &message, "' returned for property 'return' of object '");
        errors.append_plain_value(rt, &message, value);
        errors.append_text(rt, &message, "' is not a function");
        return errors.throw_built(rt, .type_error, &message);
    }
    return method;
}

//
// Iterator.prototype[Symbol.dispose](): calls the iterator's `return` method, if it has one,
// and returns undefined.
//
pub fn iterator_dispose(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const method = try return_method(rt, call.this);
    if (method != undefined_value) {
        _ = try function.call(rt, method, call.this, &.{});
    }
    return undefined_value;
}

//
// AsyncIterator.prototype[Symbol.asyncDispose](): calls the iterator's `return` method, if it
// has one, with one undefined argument, and returns a promise that fulfills with undefined once
// what it returned has settled, or rejects with what it threw or rejected with.
//
pub fn async_iterator_dispose(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const result = promise.create_intrinsic_promise(rt);
    const method = return_method(rt, call.this) catch {
        promise.reject_promise(rt, result, take_thrown(rt));
        return result;
    };
    if (method == undefined_value) {
        promise.fulfill_promise(rt, result, undefined_value);
        return result;
    }
    const returned = function.call(rt, method, call.this, &.{undefined_value}) catch {
        promise.reject_promise(rt, result, take_thrown(rt));
        return result;
    };
    const constructor = runtime_state.intrinsic(rt, .promise_constructor);
    const wrapper = promise.promise_resolve(rt, constructor, returned) catch {
        promise.reject_promise(rt, result, take_thrown(rt));
        return result;
    };
    const unwrap = define.create_function(rt, return_undefined, runtime_state.name_value(rt, .empty), 1);
    promise.perform_then(rt, wrapper, unwrap, undefined_value, .{ .promise = result }, undefined_value);
    return result;
}

//
// Returns undefined, whatever it is called with.
//
pub fn return_undefined(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    _ = call;
    return undefined_value;
}

test {
    _ = @import("disposable-stack.test.zig");
}
