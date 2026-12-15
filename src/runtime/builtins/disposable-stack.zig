//
// Built-in area: disposable stacks (ECMA-262 2026, explicit resource management).
// DisposableStack and its prototype: use, adopt, defer, move, dispose (also its
// [Symbol.dispose]) and the disposed getter, and Iterator.prototype[Symbol.dispose].
//
// A stack holds its resources in an internal array, three values each: what kind of resource it
// is, the value and the function that disposes of it. Disposing calls them last first and joins
// the errors they throw into SuppressedErrors, the newest error outermost.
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
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const ObjectClass = object_layout.ObjectClass;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const attribute = property_table.attribute;
const undefined_value = value_module.undefined_value;

//
// A DisposableStack: its resources and whether it has been disposed.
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
    // use(value): calls the value's dispose method with the value as `this`.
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
};

//
// Installs DisposableStack, its prototype and Iterator.prototype[Symbol.dispose].
//
pub fn install(rt: *Runtime) void {
    const writable_configurable = attribute.writable | attribute.configurable;
    const prototype = object.create_object(rt, runtime_state.intrinsic(rt, .object_prototype));
    define.set_intrinsic(rt, .disposable_stack_prototype, prototype);
    const constructor = define.create_constructor(rt, disposable_stack_constructor, "DisposableStack", 0, prototype, 0);
    define.set_intrinsic(rt, .disposable_stack_constructor, constructor);
    _ = define.define_method(rt, prototype, "use", stack_use, 1);
    const dispose = define.define_method(rt, prototype, "dispose", stack_dispose, 0);
    _ = define.define_method(rt, prototype, "adopt", stack_adopt, 2);
    _ = define.define_method(rt, prototype, "defer", stack_defer, 1);
    _ = define.define_method(rt, prototype, "move", stack_move, 0);
    define.define_getter(rt, prototype, define.key_of(rt, "disposed"), disposed_getter, null);
    const dispose_key = runtime_state.well_known_symbol(rt, .dispose);
    object.define_property_with_attributes(rt, prototype, dispose_key, dispose, writable_configurable);
    define.define_string_tag(rt, prototype, "DisposableStack");
    global_object.define_global(rt, "DisposableStack", constructor);

    const iterator_prototype = runtime_state.intrinsic(rt, .iterator_prototype);
    _ = define.define_symbol_method(rt, iterator_prototype, .dispose, iterator_dispose, 0, writable_configurable);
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
// DisposableStack(): a new pending stack, from new.target's prototype.
//
pub fn disposable_stack_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (call.new_target == undefined_value) {
        return errors.throw_type_error(rt, "Constructor DisposableStack requires 'new'");
    }
    const prototype = try function.prototype_from_constructor(rt, call.new_target, .disposable_stack_prototype);
    return create_stack(rt, .disposable_stack, prototype);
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
    errors.append_value(rt, &message, this);
    return errors.throw_built(rt, .type_error, &message);
}

//
// Returns `this` as a pending stack of a class: a TypeError for another value, V8's
// ReferenceError for a disposed stack.
//
pub fn pending_stack(rt: *Runtime, this: Value, class: ObjectClass, type_name: []const u8, method: []const u8) Thrown!*DisposableStackObject {
    var name_buffer: [64]u8 = undefined;
    const full_name = std.fmt.bufPrint(&name_buffer, "{s}.prototype.{s}", .{ type_name, method }) catch unreachable;
    const stack = try this_stack(rt, this, class, full_name);
    if (stack.disposed != 0) {
        var message: errors.MessageText = .empty;
        errors.append_text(rt, &message, "Cannot call ");
        errors.append_text(rt, &message, full_name);
        errors.append_text(rt, &message, " on an already-disposed ");
        errors.append_text(rt, &message, type_name);
        return errors.throw_built(rt, .reference_error, &message);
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
// get DisposableStack.prototype.disposed.
//
pub fn disposed_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const stack = try this_stack(rt, call.this, .disposable_stack, "get DisposableStack.prototype.disposed");
    return value_module.from_boolean(stack.disposed != 0);
}

//
// DisposableStack.prototype.use(value): adds the value's [Symbol.dispose] method, read now, and
// returns the value. null and undefined are allowed and add nothing.
//
pub fn stack_use(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const stack = try pending_stack(rt, call.this, .disposable_stack, "DisposableStack", "use");
    const value = argument(call, 0);
    if (value_module.is_nullish(value)) {
        return value;
    }
    const method = try dispose_method(rt, value, .dispose);
    add_resource(rt, stack, resource_kind.method, value, method);
    return value;
}

//
// GetDisposeMethod for `use`: the value's method at a well-known symbol, a TypeError when the
// value is not an object or has no such method.
//
pub fn dispose_method(rt: *Runtime, value: Value, which: runtime_state.WellKnownSymbol) Thrown!Value {
    if (!value_module.is_object(value)) {
        return errors.throw_type_error(rt, "An object is expected with `using` declarations");
    }
    const key = runtime_state.well_known_symbol(rt, which);
    const method = try conversions.get_method(rt, value, key);
    if (method == undefined_value) {
        return errors.throw_not_callable(rt, key, "function");
    }
    return method;
}

//
// DisposableStack.prototype.adopt(value, onDispose): adds a call of onDispose(value) and returns
// the value.
//
pub fn stack_adopt(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const stack = try pending_stack(rt, call.this, .disposable_stack, "DisposableStack", "adopt");
    const on_dispose = argument(call, 1);
    try require_callable(rt, on_dispose);
    add_resource(rt, stack, resource_kind.adopted, argument(call, 0), on_dispose);
    return argument(call, 0);
}

//
// DisposableStack.prototype.defer(onDispose): adds a call of onDispose().
//
pub fn stack_defer(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const stack = try pending_stack(rt, call.this, .disposable_stack, "DisposableStack", "defer");
    const on_dispose = argument(call, 0);
    try require_callable(rt, on_dispose);
    add_resource(rt, stack, resource_kind.deferred, undefined_value, on_dispose);
    return undefined_value;
}

//
// DisposableStack.prototype.move(): a new DisposableStack (never a subclass) that takes over the
// resources, leaving this one disposed without disposing of anything.
//
pub fn stack_move(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const stack = try pending_stack(rt, call.this, .disposable_stack, "DisposableStack", "move");
    return move_resources(rt, stack, .disposable_stack, runtime_state.intrinsic(rt, .disposable_stack_prototype));
}

//
// Moves a stack's resources to a new stack of a class and marks the old one disposed.
//
pub fn move_resources(rt: *Runtime, stack: *DisposableStackObject, class: ObjectClass, prototype: Value) Value {
    const moved = create_stack(rt, class, prototype);
    const layout = object_layout.layout_of(DisposableStackObject, moved);
    layout.resources = stack.resources;
    stack.resources = array.create_array(rt, 0);
    stack.disposed = 1;
    return moved;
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
    stack.disposed = 1;
    const resources = stack.resources;
    stack.resources = array.create_array(rt, 0);
    var thrown: ?Value = null;
    var index = array.length_of(resources) / 3;
    while (index > 0) {
        index -= 1;
        const triple = array.dense_elements_of(resources)[index * 3 ..][0..3];
        _ = call_resource(rt, triple[0], triple[1], triple[2]) catch {
            const error_value = take_thrown(rt);
            thrown = combine_errors(rt, thrown, error_value);
        };
    }
    if (thrown) |error_value| {
        return runtime_state.throw_value(rt, error_value);
    }
    return undefined_value;
}

//
// Calls a resource's function the way its kind says and returns what it returned.
//
pub fn call_resource(rt: *Runtime, kind: Value, value: Value, method: Value) Thrown!Value {
    const kind_number = value_module.to_number_unchecked(kind);
    if (kind_number == resource_kind.method) {
        return function.call(rt, method, value, &.{});
    }
    if (kind_number == resource_kind.adopted) {
        return function.call(rt, method, undefined_value, &.{value});
    }
    assert(kind_number == resource_kind.deferred);
    return function.call(rt, method, undefined_value, &.{});
}

//
// Takes the pending exception after a call threw.
//
pub fn take_thrown(rt: *Runtime) Value {
    const thrown = rt.pending_exception;
    rt.pending_exception = undefined_value;
    rt.pending_is_return = 0;
    return thrown;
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
// Iterator.prototype[Symbol.dispose](): calls the iterator's `return` method, if it has one,
// and returns undefined.
//
pub fn iterator_dispose(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const return_method = try conversions.get_method(rt, call.this, runtime_state.name_value(rt, .@"return"));
    if (return_method != undefined_value) {
        _ = try function.call(rt, return_method, call.this, &.{});
    }
    return undefined_value;
}

test {
    _ = @import("disposable-stack.test.zig");
}
