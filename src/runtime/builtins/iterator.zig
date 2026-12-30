//
// The iterator prototypes and the Iterator constructor with its ES2025 helpers: %IteratorPrototype% and %AsyncIteratorPrototype% (whose
// [Symbol.iterator] and [Symbol.asyncIterator] return `this`), %ArrayIteratorPrototype% with
// next, and the prototypes of generators, async generators and async functions with their
// next/return/throw methods.
//

const std = @import("std");
const array = @import("../array.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const generator = @import("../generator.zig");
const iteration = @import("../iteration.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const primitive = @import("primitive.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const typed_array_object = @import("../typed-array-object.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const ArrayIteratorObject = object_layout.ArrayIteratorObject;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const attribute = property_table.attribute;
const iteration_kind = object_layout.iteration_kind;
const transfer_kind = object_layout.transfer_kind;
const empty_value = value_module.empty_value;
const undefined_value = value_module.undefined_value;

//
// Installs the iterator, generator and async function prototypes.
//
pub fn install(rt: *Runtime) void {
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    const function_prototype = runtime_state.intrinsic(rt, .function_prototype);
    const writable_configurable = attribute.writable | attribute.configurable;
    const iterator_prototype = object.create_object(rt, object_prototype);
    define.set_intrinsic(rt, .iterator_prototype, iterator_prototype);
    define.symbol_method(rt, iterator_prototype, .iterator, return_this, 0, writable_configurable, @src());
    const async_iterator_prototype = object.create_object(rt, object_prototype);
    define.set_intrinsic(rt, .async_iterator_prototype, async_iterator_prototype);
    define.symbol_method(rt, async_iterator_prototype, .async_iterator, return_this, 0, writable_configurable, @src());

    const array_iterator_prototype = object.create_object(rt, iterator_prototype);
    define.set_intrinsic(rt, .array_iterator_prototype, array_iterator_prototype);
    const next = define.define_method(rt, array_iterator_prototype, "next", array_iterator_next, 0);
    define.set_intrinsic(rt, .array_iterator_prototype_next, next);
    define.define_string_tag(rt, array_iterator_prototype, "Array Iterator");

    // %StringIteratorPrototype%, the prototype of the iterators String.prototype[Symbol.iterator]
    // makes. It is made here, not with String.prototype, so the String built-ins, which every
    // property lookup on a primitive keeps, keep no iterator built-ins: the method's code, kept
    // only when something names Symbol.iterator, keeps them through this intrinsic
    // (docs/tree-shaking.md).
    const string_iterator_prototype = object.create_object(rt, iterator_prototype);
    define.set_intrinsic(rt, .string_iterator_prototype, string_iterator_prototype);
    define.method(rt, string_iterator_prototype, "next", primitive.string_iterator_next, 0, @src());
    define.define_string_tag(rt, string_iterator_prototype, "String Iterator");

    const generator_prototype = object.create_object(rt, iterator_prototype);
    define.set_intrinsic(rt, .generator_prototype, generator_prototype);
    define.method(rt, generator_prototype, "next", generator_next, 1, @src());
    define.method(rt, generator_prototype, "return", generator_return, 1, @src());
    define.method(rt, generator_prototype, "throw", generator_throw, 1, @src());
    define.define_string_tag(rt, generator_prototype, "Generator");
    const generator_function_prototype = object.create_object(rt, function_prototype);
    define.set_intrinsic(rt, .generator_function_prototype, generator_function_prototype);
    link_function_prototype(rt, generator_function_prototype, generator_prototype, "GeneratorFunction");

    const async_generator_prototype = object.create_object(rt, async_iterator_prototype);
    define.set_intrinsic(rt, .async_generator_prototype, async_generator_prototype);
    define.method(rt, async_generator_prototype, "next", async_generator_next, 1, @src());
    define.method(rt, async_generator_prototype, "return", async_generator_return, 1, @src());
    define.method(rt, async_generator_prototype, "throw", async_generator_throw, 1, @src());
    define.define_string_tag(rt, async_generator_prototype, "AsyncGenerator");
    const async_generator_function_prototype = object.create_object(rt, function_prototype);
    define.set_intrinsic(rt, .async_generator_function_prototype, async_generator_function_prototype);
    link_function_prototype(
        rt,
        async_generator_function_prototype,
        async_generator_prototype,
        "AsyncGeneratorFunction",
    );

    const async_function_prototype = object.create_object(rt, function_prototype);
    define.set_intrinsic(rt, .async_function_prototype, async_function_prototype);
    define.define_string_tag(rt, async_function_prototype, "AsyncFunction");
    install_function_constructor(
        rt,
        generator_function_constructor,
        "GeneratorFunction",
        generator_function_prototype,
    );
    install_function_constructor(
        rt,
        async_generator_function_constructor,
        "AsyncGeneratorFunction",
        async_generator_function_prototype,
    );
    install_function_constructor(rt, async_function_constructor, "AsyncFunction", async_function_prototype);
    install_iterator_constructor(rt, iterator_prototype);
}

//
// Installs one of %GeneratorFunction%, %AsyncGeneratorFunction% and %AsyncFunction% (ECMA-262
// 27.3.1, 27.4.1, 27.7.1): a constructor of length 1 whose [[Prototype]] is %Function%, whose
// `prototype` is fixed, and whose prototype's `constructor` is non-writable and configurable.
//
pub fn install_function_constructor(
    rt: *Runtime,
    comptime body: define.NativeBody,
    name: []const u8,
    prototype: Value,
) void {
    const parent = runtime_state.intrinsic(rt, .function_constructor);
    const code = define.native_code(body);
    const constructor = function.create_native_function(rt, code, define.key_of(rt, name), 1, .{
        .constructor = true,
        .prototype = parent,
    });
    const prototype_key = runtime_state.name_value(rt, .prototype);
    object.define_property_with_attributes(rt, constructor, prototype_key, prototype, 0);
    const constructor_key = runtime_state.name_value(rt, .constructor);
    const configurable = attribute.configurable;
    object.define_property_with_attributes(rt, prototype, constructor_key, constructor, configurable);
}

//
// GeneratorFunction(...parameters, body), AsyncGeneratorFunction(...) and AsyncFunction(...):
// CreateDynamicFunction compiles source text at run time. jsn compiles programs ahead of time
// and does not support that, as it does not support eval, so each throws an EvalError naming the
// constructor.
//
pub fn generator_function_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = call;
    return errors.throw_error(
        rt,
        .eval_error,
        "GeneratorFunction is not supported: jsn compiles programs ahead of time",
    );
}

pub fn async_generator_function_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = call;
    return errors.throw_error(
        rt,
        .eval_error,
        "AsyncGeneratorFunction is not supported: jsn compiles programs ahead of time",
    );
}

pub fn async_function_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = call;
    return errors.throw_error(
        rt,
        .eval_error,
        "AsyncFunction is not supported: jsn compiles programs ahead of time",
    );
}

//
// Links a generator function prototype and the prototype of its generators: each names the
// other (prototype and constructor, both non-writable and configurable), and the function
// prototype gets its tag.
//
pub fn link_function_prototype(rt: *Runtime, function_prototype: Value, instance_prototype: Value, tag: []const u8) void {
    const prototype_key = runtime_state.name_value(rt, .prototype);
    object.define_property_with_attributes(rt, function_prototype, prototype_key, instance_prototype, attribute.configurable);
    const constructor_key = runtime_state.name_value(rt, .constructor);
    object.define_property_with_attributes(rt, instance_prototype, constructor_key, function_prototype, attribute.configurable);
    define.define_string_tag(rt, function_prototype, tag);
}

//
// [Symbol.iterator]() and [Symbol.asyncIterator](): `this`.
//
pub fn return_this(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    return call.this;
}

//
// CreateArrayIterator: an iterator over an array-like's keys, values or entries.
//
pub fn create_array_iterator(rt: *Runtime, iterated: Value, kind: u64) Value {
    assert(kind <= iteration_kind.entries);
    const prototype = runtime_state.intrinsic(rt, .array_iterator_prototype);
    const made = object.allocate_object(rt, ArrayIteratorObject, .array_iterator, prototype);
    made.iterated = iterated;
    made.index = 0;
    made.kind = kind;
    return object_layout.value_of_object(&made.object);
}

//
// %ArrayIteratorPrototype%.next(): the next key, value or [key, value] pair of the array-like,
// done once the index reaches its length.
//
pub fn array_iterator_next(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const this = call.this;
    if (!value_module.is_object(this) or object_layout.class_of(this) != .array_iterator) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, "Method Array Iterator.prototype.next called on incompatible receiver ");
        errors.append_plain_value(rt, &message, this);
        return errors.throw_built(rt, .type_error, &message);
    }
    const layout = object_layout.layout_of(ArrayIteratorObject, this);
    const iterated = layout.iterated;
    if (iterated == undefined_value) {
        return generator.create_iter_result(rt, undefined_value, true);
    }
    // The index is read before the length, as a length getter may call next itself.
    const index = layout.index;
    var length: f64 = 0;
    const class = object_layout.class_of(iterated);
    if (class == .array) {
        length = @floatFromInt(array.length_of(iterated));
    } else if (class == .typed_array) {
        const typed_array = typed_array_object.typed_array_of(iterated);
        if (typed_array_object.is_out_of_bounds(typed_array)) {
            return errors.throw_type_error(rt, "Cannot iterate a typed array whose buffer is detached or too small");
        }
        length = @floatFromInt(typed_array_object.length_of(typed_array));
    } else {
        length = try conversions.length_of_array_like(rt, iterated);
    }
    if (@as(f64, @floatFromInt(index)) >= length) {
        layout.iterated = undefined_value;
        return generator.create_iter_result(rt, undefined_value, true);
    }
    layout.index = index + 1;
    const key = value_module.from_number(@floatFromInt(index));
    if (layout.kind == iteration_kind.keys) {
        return generator.create_iter_result(rt, key, false);
    }
    const element = try object.get_property(rt, iterated, try conversions.to_property_key(rt, key));
    if (layout.kind == iteration_kind.values) {
        return generator.create_iter_result(rt, element, false);
    }
    const pair = array.create_array_from(rt, &.{ key, element });
    return generator.create_iter_result(rt, pair, false);
}

//
// Generator.prototype.next(value).
//
pub fn generator_next(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const method = "[Generator].prototype.next";
    return generator.generator_resume(rt, call.this, transfer_kind.normal, argument(call, 0), method);
}

//
// Generator.prototype.return(value).
//
pub fn generator_return(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const method = "[Generator].prototype.return";
    return generator.generator_resume(rt, call.this, transfer_kind.@"return", argument(call, 0), method);
}

//
// Generator.prototype.throw(exception).
//
pub fn generator_throw(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const method = "[Generator].prototype.throw";
    return generator.generator_resume(rt, call.this, transfer_kind.throw, argument(call, 0), method);
}

//
// AsyncGenerator.prototype.next(value): a promise of the next iterator result.
//
pub fn async_generator_next(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return generator.async_generator_enqueue(rt, call.this, transfer_kind.normal, argument(call, 0));
}

//
// AsyncGenerator.prototype.return(value).
//
pub fn async_generator_return(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return generator.async_generator_enqueue(rt, call.this, transfer_kind.@"return", argument(call, 0));
}

//
// AsyncGenerator.prototype.throw(exception).
//
pub fn async_generator_throw(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return generator.async_generator_enqueue(rt, call.this, transfer_kind.throw, argument(call, 0));
}

//
// An object of %IteratorHelperPrototype%: the closure state of map, filter, take, drop or
// flatMap over the iterator it was called on.
//
pub const IteratorHelperObject = extern struct {
    object: object_layout.Object,

    //
    // The iterator record of the iterator the helper was called on.
    //
    underlying: Value,

    //
    // The mapper or predicate, or undefined for take and drop. For concat, an array of each
    // iterable's iterator method followed by the iterable.
    //
    callback: Value,

    //
    // flatMap's or concat's current inner iterator record, or undefined.
    //
    inner: Value,

    //
    // take's and drop's remaining count, a number (possibly +Infinity).
    //
    remaining: Value,

    //
    // The index passed to the callback, or concat's next iterable.
    //
    counter: u64,

    //
    // helper_kind: which helper this is.
    //
    kind: u64,

    //
    // helper_state: where the helper's closure stands.
    //
    state: u64,
};

//
// The helpers an IteratorHelperObject runs.
//
pub const helper_kind = struct {
    pub const map: u64 = 0;
    pub const filter: u64 = 1;
    pub const take: u64 = 2;
    pub const drop: u64 = 3;
    pub const flat_map: u64 = 4;
    pub const concat: u64 = 5;
};

//
// The [[GeneratorState]] of an iterator helper.
//
pub const helper_state = struct {
    pub const suspended_start: u64 = 0;
    pub const suspended_yield: u64 = 1;
    pub const executing: u64 = 2;
    pub const completed: u64 = 3;
};

//
// An object of %WrapForValidIteratorPrototype%: what Iterator.from returns for an iterator that
// does not inherit from %Iterator.prototype%.
//
pub const WrapForValidIteratorObject = extern struct {
    object: object_layout.Object,

    //
    // The iterator record of the wrapped iterator.
    //
    iterated: Value,
};

//
// Installs the Iterator constructor, the helper methods on %Iterator.prototype%,
// %IteratorHelperPrototype% and %WrapForValidIteratorPrototype%.
//
pub fn install_iterator_constructor(rt: *Runtime, iterator_prototype: Value) void {
    const constructor = define.create_constructor(rt, iterator_constructor, "Iterator", 0, iterator_prototype, 0);
    define.set_intrinsic(rt, .iterator_constructor, constructor);
    define.method(rt, constructor, "from", iterator_from, 1, @src());
    define.method(rt, constructor, "concat", iterator_concat, 0, @src());
    //
    // create_constructor linked prototype.constructor as a data property; the spec makes it an
    // accessor, so the data property goes before the getter is defined.
    //
    const removed = object.delete(rt, iterator_prototype, runtime_state.name_value(rt, .constructor)) catch false;
    assert(removed);
    define.define_getter(rt, iterator_prototype, runtime_state.name_value(rt, .constructor), constructor_getter, constructor_setter);
    define.define_getter(rt, iterator_prototype, runtime_state.well_known_symbol(rt, .to_string_tag), string_tag_getter, string_tag_setter);
    define.method(rt, iterator_prototype, "map", iterator_map, 1, @src());
    define.method(rt, iterator_prototype, "filter", iterator_filter, 1, @src());
    define.method(rt, iterator_prototype, "take", iterator_take, 1, @src());
    define.method(rt, iterator_prototype, "drop", iterator_drop, 1, @src());
    define.method(rt, iterator_prototype, "flatMap", iterator_flat_map, 1, @src());
    define.method(rt, iterator_prototype, "reduce", iterator_reduce, 1, @src());
    define.method(rt, iterator_prototype, "toArray", iterator_to_array, 0, @src());
    define.method(rt, iterator_prototype, "forEach", iterator_for_each, 1, @src());
    define.method(rt, iterator_prototype, "some", iterator_some, 1, @src());
    define.method(rt, iterator_prototype, "every", iterator_every, 1, @src());
    define.method(rt, iterator_prototype, "find", iterator_find, 1, @src());

    const helper_prototype = object.create_object(rt, iterator_prototype);
    define.set_intrinsic(rt, .iterator_helper_prototype, helper_prototype);
    define.method(rt, helper_prototype, "next", helper_next, 0, @src());
    define.method(rt, helper_prototype, "return", helper_return, 0, @src());
    define.define_string_tag(rt, helper_prototype, "Iterator Helper");

    const wrap_prototype = object.create_object(rt, iterator_prototype);
    define.set_intrinsic(rt, .wrap_for_valid_iterator_prototype, wrap_prototype);
    define.method(rt, wrap_prototype, "next", wrap_next, 0, @src());
    define.method(rt, wrap_prototype, "return", wrap_return, 0, @src());

    const global = runtime_state.intrinsic(rt, .global_object);
    const global_attributes = attribute.writable | attribute.configurable;
    define.named_value(rt, global, "Iterator", constructor, global_attributes);
}

//
// Iterator(): an abstract class, constructible only from a subclass.
//
pub fn iterator_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (call.new_target == undefined_value or call.new_target == call.callee) {
        return errors.throw_type_error(rt, "Abstract class Iterator not directly constructable");
    }
    const prototype = try function.prototype_from_constructor(rt, call.new_target, .iterator_prototype);
    return object.create_object(rt, prototype);
}

//
// get Iterator.prototype.constructor: %Iterator%.
//
pub fn constructor_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = call;
    return runtime_state.intrinsic(rt, .iterator_constructor);
}

//
// set Iterator.prototype.constructor.
//
pub fn constructor_setter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const key = runtime_state.name_value(rt, .constructor);
    try setter_ignoring_prototype(rt, call.this, key, argument(call, 0));
    return undefined_value;
}

//
// get Iterator.prototype[Symbol.toStringTag]: "Iterator".
//
pub fn string_tag_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = call;
    return define.key_of(rt, "Iterator");
}

//
// set Iterator.prototype[Symbol.toStringTag].
//
pub fn string_tag_setter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const key = runtime_state.well_known_symbol(rt, .to_string_tag);
    try setter_ignoring_prototype(rt, call.this, key, argument(call, 0));
    return undefined_value;
}

//
// SetterThatIgnoresPrototypeProperties with %Iterator.prototype% as the home object.
//
pub fn setter_ignoring_prototype(rt: *Runtime, this: Value, key: Value, value: Value) Thrown!void {
    if (!value_module.is_object(this)) {
        return errors.throw_type_error(rt, "Iterator.prototype setter called on a non-object");
    }
    if (this == runtime_state.intrinsic(rt, .iterator_prototype)) {
        return errors.throw_type_error(rt, "Cannot assign to read only property of Iterator.prototype");
    }
    var descriptor: object.PropertyDescriptor = .{};
    if (!try object.get_own_property(rt, this, key, &descriptor)) {
        return object.create_data_property_or_throw(rt, this, key, value);
    }
    return object.set_property(rt, this, key, value);
}

//
// GetIteratorDirect: a record of an object and its next method.
//
pub fn get_iterator_direct(rt: *Runtime, iterator: Value) Thrown!Value {
    assert(value_module.is_object(iterator));
    const next_method = try object.get_named(rt, iterator, .next);
    return iteration.create_record(rt, iterator, next_method, iteration.record_sync);
}

//
// GetIteratorFlattenable: an iterator record for an iterable or an iterator; strings are
// iterated only when `accept_strings`.
//
pub fn get_iterator_flattenable(rt: *Runtime, value: Value, accept_strings: bool) Thrown!Value {
    if (!value_module.is_object(value)) {
        if (!accept_strings or !value_module.is_string(value)) {
            var message: errors.MessageText = .empty;
            defer message.deinit(runtime_state.system_allocator(rt));
            errors.append_value(rt, &message, value);
            errors.append_text(rt, &message, " is not an object");
            return errors.throw_built(rt, .type_error, &message);
        }
    }
    const method = try conversions.get_method(rt, value, runtime_state.well_known_symbol(rt, .iterator));
    var iterator = value;
    if (method != undefined_value) {
        iterator = try function.call(rt, method, value, &.{});
    }
    if (!value_module.is_object(iterator)) {
        return errors.throw_type_error(rt, "Result of the Symbol.iterator method is not an object");
    }
    return get_iterator_direct(rt, iterator);
}

//
// Iterator.from(value): the iterator of an iterable (or an iterator itself), wrapped when it does
// not inherit from %Iterator.prototype%.
//
pub fn iterator_from(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record_value = try get_iterator_flattenable(rt, argument(call, 0), true);
    const record = object_layout.layout_of(object_layout.IteratorRecordObject, record_value);
    const iterator_prototype = runtime_state.intrinsic(rt, .iterator_prototype);
    var current = try object.get_prototype_of(rt, record.iterator);
    while (value_module.is_object(current)) {
        if (current == iterator_prototype) {
            return record.iterator;
        }
        current = try object.get_prototype_of(rt, current);
    }
    const prototype = runtime_state.intrinsic(rt, .wrap_for_valid_iterator_prototype);
    const made = object.allocate_object(rt, WrapForValidIteratorObject, .wrap_for_valid_iterator, prototype);
    made.iterated = record_value;
    return object_layout.value_of_object(&made.object);
}

//
// Returns the record of a %WrapForValidIteratorPrototype% object, or throws.
//
pub fn wrapped_record(rt: *Runtime, this: Value, method: []const u8) Thrown!Value {
    if (!value_module.is_object(this) or object_layout.class_of(this) != .wrap_for_valid_iterator) {
        return incompatible_receiver(rt, method, this);
    }
    return object_layout.layout_of(WrapForValidIteratorObject, this).iterated;
}

//
// %WrapForValidIteratorPrototype%.next(): calls the wrapped iterator's next.
//
pub fn wrap_next(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record_value = try wrapped_record(rt, call.this, "%WrapForValidIteratorPrototype%.next");
    const record = object_layout.layout_of(object_layout.IteratorRecordObject, record_value);
    return function.call(rt, record.next_method, record.iterator, &.{});
}

//
// %WrapForValidIteratorPrototype%.return(): calls the wrapped iterator's return, if any.
//
pub fn wrap_return(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record_value = try wrapped_record(rt, call.this, "%WrapForValidIteratorPrototype%.return");
    const iterator = object_layout.layout_of(object_layout.IteratorRecordObject, record_value).iterator;
    const return_method = try conversions.get_method(rt, iterator, runtime_state.name_value(rt, .@"return"));
    if (return_method == undefined_value) {
        return generator.create_iter_result(rt, undefined_value, true);
    }
    return function.call(rt, return_method, iterator, &.{});
}

//
// Throws "<method> called on incompatible receiver <value>".
//
pub fn incompatible_receiver(rt: *Runtime, method: []const u8, this: Value) Thrown {
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, "Method ");
    errors.append_text(rt, &message, method);
    errors.append_text(rt, &message, " called on incompatible receiver ");
    errors.append_plain_value(rt, &message, this);
    return errors.throw_built(rt, .type_error, &message);
}

//
// The `this` of an Iterator.prototype method, which must be an object.
//
pub fn require_object_this(rt: *Runtime, this: Value, method: []const u8) Thrown!Value {
    if (!value_module.is_object(this)) {
        return incompatible_receiver(rt, method, this);
    }
    return this;
}

//
// Closes `iterator` (whose next method is not read yet) and throws a TypeError: the argument
// check of a helper failed.
//
pub fn close_and_throw_type_error(rt: *Runtime, iterator: Value, message: []const u8) Thrown {
    errors.throw_type_error(rt, message) catch {};
    iteration.close_on_throw(rt, iteration.create_record(rt, iterator, undefined_value, iteration.record_sync));
    return error.Thrown;
}

//
// Checks a callback argument, closing the iterator when it is not callable.
//
pub fn require_callable(rt: *Runtime, iterator: Value, callback: Value) Thrown!void {
    if (!object.is_callable(callback)) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_value(rt, &message, callback);
        errors.append_text(rt, &message, " is not a function");
        errors.throw_built(rt, .type_error, &message) catch {};
        iteration.close_on_throw(rt, iteration.create_record(rt, iterator, undefined_value, iteration.record_sync));
        return error.Thrown;
    }
}

//
// Makes an iterator helper object over `this`.
//
pub fn create_helper(rt: *Runtime, this: Value, kind: u64, callback: Value, remaining: Value) Thrown!Value {
    const record = try get_iterator_direct(rt, this);
    const prototype = runtime_state.intrinsic(rt, .iterator_helper_prototype);
    const made = object.allocate_object(rt, IteratorHelperObject, .iterator_helper, prototype);
    made.underlying = record;
    made.callback = callback;
    made.inner = undefined_value;
    made.remaining = remaining;
    made.counter = 0;
    made.kind = kind;
    made.state = helper_state.suspended_start;
    return object_layout.value_of_object(&made.object);
}

//
// Iterator.prototype.map(mapper).
//
pub fn iterator_map(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const this = try require_object_this(rt, call.this, "Iterator.prototype.map");
    try require_callable(rt, this, argument(call, 0));
    return create_helper(rt, this, helper_kind.map, argument(call, 0), undefined_value);
}

//
// Iterator.prototype.filter(predicate).
//
pub fn iterator_filter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const this = try require_object_this(rt, call.this, "Iterator.prototype.filter");
    try require_callable(rt, this, argument(call, 0));
    return create_helper(rt, this, helper_kind.filter, argument(call, 0), undefined_value);
}

//
// Iterator.prototype.flatMap(mapper).
//
pub fn iterator_flat_map(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const this = try require_object_this(rt, call.this, "Iterator.prototype.flatMap");
    try require_callable(rt, this, argument(call, 0));
    return create_helper(rt, this, helper_kind.flat_map, argument(call, 0), undefined_value);
}

//
// The limit of take and drop: ToNumber, then a RangeError for NaN or a negative integer; the
// iterator is closed when the check fails.
//
pub fn count_argument(rt: *Runtime, iterator: Value, limit: Value) Thrown!Value {
    const number = conversions.to_number(rt, limit) catch {
        iteration.close_on_throw(rt, iteration.create_record(rt, iterator, undefined_value, iteration.record_sync));
        return error.Thrown;
    };
    if (std.math.isNan(number)) {
        errors.throw_range_error(rt, "undefined must be positive") catch {};
        iteration.close_on_throw(rt, iteration.create_record(rt, iterator, undefined_value, iteration.record_sync));
        return error.Thrown;
    }
    const integer = try conversions.to_integer_or_infinity(rt, value_module.from_number(number));
    if (integer < 0) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_value(rt, &message, limit);
        errors.append_text(rt, &message, " must be positive");
        errors.throw_built(rt, .range_error, &message) catch {};
        iteration.close_on_throw(rt, iteration.create_record(rt, iterator, undefined_value, iteration.record_sync));
        return error.Thrown;
    }
    return value_module.from_number(integer);
}

//
// Iterator.prototype.take(limit).
//
pub fn iterator_take(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const this = try require_object_this(rt, call.this, "Iterator.prototype.take");
    const remaining = try count_argument(rt, this, argument(call, 0));
    return create_helper(rt, this, helper_kind.take, undefined_value, remaining);
}

//
// Iterator.prototype.drop(limit).
//
pub fn iterator_drop(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const this = try require_object_this(rt, call.this, "Iterator.prototype.drop");
    const remaining = try count_argument(rt, this, argument(call, 0));
    return create_helper(rt, this, helper_kind.drop, undefined_value, remaining);
}

//
// Returns the helper object `this`, or throws.
//
pub fn helper_of(rt: *Runtime, this: Value, method: []const u8) Thrown!*IteratorHelperObject {
    if (!value_module.is_object(this) or object_layout.class_of(this) != .iterator_helper) {
        return incompatible_receiver(rt, method, this);
    }
    const helper = object_layout.layout_of(IteratorHelperObject, this);
    if (helper.state == helper_state.executing) {
        return errors.throw_type_error(rt, "Generator is already running");
    }
    return helper;
}

//
// %IteratorHelperPrototype%.next(): runs the helper's closure to its next value.
//
pub fn helper_next(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const helper = try helper_of(rt, call.this, "Iterator Helper.prototype.next");
    if (helper.state == helper_state.completed) {
        return generator.create_iter_result(rt, undefined_value, true);
    }
    helper.state = helper_state.executing;
    const produced = helper_step(rt, helper) catch {
        helper.state = helper_state.completed;
        return error.Thrown;
    };
    if (produced == empty_value) {
        helper.state = helper_state.completed;
        return generator.create_iter_result(rt, undefined_value, true);
    }
    helper.state = helper_state.suspended_yield;
    return generator.create_iter_result(rt, produced, false);
}

//
// %IteratorHelperPrototype%.return(): closes the inner iterator of flatMap, then the underlying
// iterator, unless the helper is already done.
//
pub fn helper_return(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const helper = try helper_of(rt, call.this, "Iterator Helper.prototype.return");
    if (helper.state == helper_state.completed) {
        return generator.create_iter_result(rt, undefined_value, true);
    }
    // A helper that never started is completed before its iterator closes; one suspended at a
    // yield stays executing while it closes, so a next() or return() from inside throws.
    const started = helper.state != helper_state.suspended_start;
    helper.state = if (started) helper_state.executing else helper_state.completed;
    if (helper.inner != undefined_value) {
        const inner = helper.inner;
        helper.inner = undefined_value;
        close_helper_iterator(rt, inner) catch {
            if (helper.underlying != undefined_value) iteration.close_on_throw(rt, helper.underlying);
            helper.state = helper_state.completed;
            return error.Thrown;
        };
    }
    // concat has no underlying iterator, only the inner one.
    defer helper.state = helper_state.completed;
    if (helper.underlying != undefined_value) try close_helper_iterator(rt, helper.underlying);
    return generator.create_iter_result(rt, undefined_value, true);
}

//
// IteratorClose from a helper's return(): V8 names the method when `return` gives a non-object.
//
fn close_helper_iterator(rt: *Runtime, record_value: Value) Thrown!void {
    const record = object_layout.layout_of(object_layout.IteratorRecordObject, record_value);
    if (record.done != 0 or record.fast_array != 0) {
        record.done = 1;
        return;
    }
    record.done = 1;
    const method = try conversions.get_method(rt, record.iterator, runtime_state.name_value(rt, .@"return"));
    if (method == undefined_value) return;
    const result = try function.call(rt, method, record.iterator, &.{});
    if (!value_module.is_object(result)) {
        return errors.throw_type_error(rt, "return called on non-object");
    }
}

//
// Calls a helper's callback with a value and the counter, closing the underlying iterator when
// it throws.
//
pub fn call_callback(rt: *Runtime, record: Value, callback: Value, arguments: []const Value) Thrown!Value {
    return function.call(rt, callback, undefined_value, arguments) catch {
        iteration.close_on_throw(rt, record);
        return error.Thrown;
    };
}

//
// Runs one resumption of a helper's closure: the next value it yields, or EMPTY when it is done.
//
pub fn helper_step(rt: *Runtime, helper: *IteratorHelperObject) Thrown!Value {
    const record = helper.underlying;
    switch (helper.kind) {
        helper_kind.map => {
            const value = try iteration.step(rt, record);
            if (value == empty_value) {
                return empty_value;
            }
            const counter = value_module.from_number(@floatFromInt(helper.counter));
            const mapped = try call_callback(rt, record, helper.callback, &.{ value, counter });
            helper.counter += 1;
            return mapped;
        },
        helper_kind.filter => {
            while (true) {
                const value = try iteration.step(rt, record);
                if (value == empty_value) {
                    return empty_value;
                }
                const counter = value_module.from_number(@floatFromInt(helper.counter));
                const selected = try call_callback(rt, record, helper.callback, &.{ value, counter });
                helper.counter += 1;
                if (conversions.to_boolean(selected)) {
                    return value;
                }
            }
        },
        helper_kind.take => {
            const remaining = value_module.to_number_unchecked(helper.remaining);
            if (remaining == 0) {
                try iteration.close_iterator(rt, record);
                return empty_value;
            }
            if (remaining != std.math.inf(f64)) {
                helper.remaining = value_module.from_number(remaining - 1);
            }
            return iteration.step(rt, record);
        },
        helper_kind.drop => {
            while (true) {
                const remaining = value_module.to_number_unchecked(helper.remaining);
                if (remaining <= 0) {
                    break;
                }
                if (remaining != std.math.inf(f64)) {
                    helper.remaining = value_module.from_number(remaining - 1);
                }
                if (try iteration.step_skipping_value(rt, record)) {
                    return empty_value;
                }
            }
            return iteration.step(rt, record);
        },
        helper_kind.concat => return concat_step(rt, helper),
        else => {
            assert(helper.kind == helper_kind.flat_map);
            while (true) {
                if (helper.inner != undefined_value) {
                    const inner_value = iteration.step(rt, helper.inner) catch {
                        iteration.close_on_throw(rt, record);
                        return error.Thrown;
                    };
                    if (inner_value != empty_value) {
                        return inner_value;
                    }
                    helper.inner = undefined_value;
                    continue;
                }
                const value = try iteration.step(rt, record);
                if (value == empty_value) {
                    return empty_value;
                }
                const counter = value_module.from_number(@floatFromInt(helper.counter));
                const mapped = try call_callback(rt, record, helper.callback, &.{ value, counter });
                helper.inner = get_iterator_flattenable(rt, mapped, false) catch {
                    iteration.close_on_throw(rt, record);
                    return error.Thrown;
                };
                helper.counter += 1;
            }
        },
    }
}

//
// Iterator.concat(...items): checks that each item is an object with an iterator method, and
// returns a helper that iterates each one in turn, opening it only when it is reached.
//
pub fn iterator_concat(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const items = array.create_array(rt, call.arguments.len * 2);
    for (call.arguments) |item| {
        if (!value_module.is_object(item)) {
            return errors.throw_type_error(rt, "Iterator.concat called on non-object");
        }
        const method = try object.get(rt, item, runtime_state.well_known_symbol(rt, .iterator), item);
        if (!value_module.is_nullish(method) and !object.is_callable(method)) {
            var message: errors.MessageText = .empty;
            defer message.deinit(runtime_state.system_allocator(rt));
            errors.append_text(rt, &message, "'");
            errors.append_plain_value(rt, &message, method);
            errors.append_text(rt, &message, "' returned for property 'Symbol(Symbol.iterator)' of object '");
            errors.append_value(rt, &message, item);
            errors.append_text(rt, &message, "' is not a function");
            return errors.throw_built(rt, .type_error, &message);
        }
        if (value_module.is_nullish(method)) {
            var message: errors.MessageText = .empty;
            defer message.deinit(runtime_state.system_allocator(rt));
            errors.append_value(rt, &message, item);
            errors.append_text(rt, &message, " is not iterable");
            return errors.throw_built(rt, .type_error, &message);
        }
        array.append(rt, items, method);
        array.append(rt, items, item);
    }
    const prototype = runtime_state.intrinsic(rt, .iterator_helper_prototype);
    const made = object.allocate_object(rt, IteratorHelperObject, .iterator_helper, prototype);
    made.underlying = undefined_value;
    made.callback = items;
    made.inner = undefined_value;
    made.remaining = undefined_value;
    made.counter = 0;
    made.kind = helper_kind.concat;
    made.state = helper_state.suspended_start;
    return object_layout.value_of_object(&made.object);
}

//
// One resumption of concat: the next value of the current iterable, opening the next one when it
// is done. Like V8, it closes an iterator whose step throws.
//
fn concat_step(rt: *Runtime, helper: *IteratorHelperObject) Thrown!Value {
    while (true) {
        if (helper.inner != undefined_value) {
            const inner = helper.inner;
            const value = iteration.step(rt, inner) catch {
                object_layout.layout_of(object_layout.IteratorRecordObject, inner).done = 0;
                helper.inner = undefined_value;
                iteration.close_on_throw(rt, inner);
                return error.Thrown;
            };
            if (value != empty_value) return value;
            helper.inner = undefined_value;
            continue;
        }
        const items = array.dense_elements_of(helper.callback);
        if (helper.counter * 2 >= items.len) return empty_value;
        const method = items[helper.counter * 2];
        const iterable = items[helper.counter * 2 + 1];
        helper.counter += 1;
        const iterator = try function.call(rt, method, iterable, &.{});
        if (!value_module.is_object(iterator)) {
            var message: errors.MessageText = .empty;
            defer message.deinit(runtime_state.system_allocator(rt));
            errors.append_value(rt, &message, iterator);
            errors.append_text(rt, &message, " is not iterable");
            return errors.throw_built(rt, .type_error, &message);
        }
        helper.inner = try get_iterator_direct(rt, iterator);
    }
}

//
// Iterator.prototype.reduce(reducer, initialValue).
//
pub fn iterator_reduce(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const this = try require_object_this(rt, call.this, "Iterator.prototype.reduce");
    const reducer = argument(call, 0);
    try require_callable(rt, this, reducer);
    const record = try get_iterator_direct(rt, this);
    var accumulator = argument(call, 1);
    var counter: u64 = 0;
    if (call.arguments.len < 2) {
        accumulator = try iteration.step(rt, record);
        if (accumulator == empty_value) {
            return errors.throw_type_error(rt, "Reduce of empty iterator with no initial value");
        }
        counter = 1;
    }
    while (true) {
        const value = try iteration.step(rt, record);
        if (value == empty_value) {
            return accumulator;
        }
        const index = value_module.from_number(@floatFromInt(counter));
        accumulator = try call_callback(rt, record, reducer, &.{ accumulator, value, index });
        counter += 1;
    }
}

//
// Iterator.prototype.toArray().
//
pub fn iterator_to_array(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const this = try require_object_this(rt, call.this, "Iterator.prototype.toArray");
    const record = try get_iterator_direct(rt, this);
    const items = array.create_array(rt, 0);
    while (true) {
        const value = try iteration.step(rt, record);
        if (value == empty_value) {
            return items;
        }
        array.append(rt, items, value);
    }
}

//
// Iterator.prototype.forEach(procedure).
//
pub fn iterator_for_each(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const this = try require_object_this(rt, call.this, "Iterator.prototype.forEach");
    const procedure = argument(call, 0);
    try require_callable(rt, this, procedure);
    const record = try get_iterator_direct(rt, this);
    var counter: u64 = 0;
    while (true) {
        const value = try iteration.step(rt, record);
        if (value == empty_value) {
            return undefined_value;
        }
        const index = value_module.from_number(@floatFromInt(counter));
        _ = try call_callback(rt, record, procedure, &.{ value, index });
        counter += 1;
    }
}

//
// What some, every and find do with the predicate's verdict.
//
pub const search_kind = struct {
    pub const some: u64 = 0;
    pub const every: u64 = 1;
    pub const find: u64 = 2;
};

//
// Iterator.prototype.some, every and find: runs the predicate until its verdict decides the
// answer, closing the iterator when it stops early.
//
pub fn search(rt: *Runtime, call: *const NativeCall, kind: u64, method: []const u8) Thrown!Value {
    const this = try require_object_this(rt, call.this, method);
    const predicate = argument(call, 0);
    try require_callable(rt, this, predicate);
    const record = try get_iterator_direct(rt, this);
    var counter: u64 = 0;
    while (true) {
        const value = try iteration.step(rt, record);
        if (value == empty_value) {
            if (kind == search_kind.every) {
                return value_module.true_value;
            }
            if (kind == search_kind.some) {
                return value_module.false_value;
            }
            return undefined_value;
        }
        const index = value_module.from_number(@floatFromInt(counter));
        const verdict = conversions.to_boolean(try call_callback(rt, record, predicate, &.{ value, index }));
        counter += 1;
        if (kind == search_kind.every and !verdict) {
            try iteration.close_iterator(rt, record);
            return value_module.false_value;
        }
        if (kind != search_kind.every and verdict) {
            try iteration.close_iterator(rt, record);
            if (kind == search_kind.some) {
                return value_module.true_value;
            }
            return value;
        }
    }
}

//
// Iterator.prototype.some(predicate).
//
pub fn iterator_some(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return search(rt, call, search_kind.some, "Iterator.prototype.some");
}

//
// Iterator.prototype.every(predicate).
//
pub fn iterator_every(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return search(rt, call, search_kind.every, "Iterator.prototype.every");
}

//
// Iterator.prototype.find(predicate).
//
pub fn iterator_find(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return search(rt, call, search_kind.find, "Iterator.prototype.find");
}

test {
    _ = @import("iterator.test.zig");
}
