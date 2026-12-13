//
// The iterator prototypes: %IteratorPrototype% and %AsyncIteratorPrototype% (whose
// [Symbol.iterator] and [Symbol.asyncIterator] return `this`), %ArrayIteratorPrototype% with
// next, and the prototypes of generators, async generators and async functions with their
// next/return/throw methods.
//

const std = @import("std");
const array = @import("../array.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const generator = @import("../generator.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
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
    _ = define.define_symbol_method(rt, iterator_prototype, .iterator, return_this, 0, writable_configurable);
    const async_iterator_prototype = object.create_object(rt, object_prototype);
    define.set_intrinsic(rt, .async_iterator_prototype, async_iterator_prototype);
    _ = define.define_symbol_method(rt, async_iterator_prototype, .async_iterator, return_this, 0, writable_configurable);

    const array_iterator_prototype = object.create_object(rt, iterator_prototype);
    define.set_intrinsic(rt, .array_iterator_prototype, array_iterator_prototype);
    const next = define.define_method(rt, array_iterator_prototype, "next", array_iterator_next, 0);
    define.set_intrinsic(rt, .array_iterator_prototype_next, next);
    define.define_string_tag(rt, array_iterator_prototype, "Array Iterator");

    const generator_prototype = object.create_object(rt, iterator_prototype);
    define.set_intrinsic(rt, .generator_prototype, generator_prototype);
    _ = define.define_method(rt, generator_prototype, "next", generator_next, 1);
    _ = define.define_method(rt, generator_prototype, "return", generator_return, 1);
    _ = define.define_method(rt, generator_prototype, "throw", generator_throw, 1);
    define.define_string_tag(rt, generator_prototype, "Generator");
    const generator_function_prototype = object.create_object(rt, function_prototype);
    define.set_intrinsic(rt, .generator_function_prototype, generator_function_prototype);
    link_function_prototype(rt, generator_function_prototype, generator_prototype, "GeneratorFunction");

    const async_generator_prototype = object.create_object(rt, async_iterator_prototype);
    define.set_intrinsic(rt, .async_generator_prototype, async_generator_prototype);
    _ = define.define_method(rt, async_generator_prototype, "next", async_generator_next, 1);
    _ = define.define_method(rt, async_generator_prototype, "return", async_generator_return, 1);
    _ = define.define_method(rt, async_generator_prototype, "throw", async_generator_throw, 1);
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
        errors.append_text(rt, &message, "Method Array Iterator.prototype.next called on incompatible receiver ");
        errors.append_value(rt, &message, this);
        return errors.throw_built(rt, .type_error, &message);
    }
    const layout = object_layout.layout_of(ArrayIteratorObject, this);
    const iterated = layout.iterated;
    if (iterated == undefined_value) {
        return generator.create_iter_result(rt, undefined_value, true);
    }
    var length: f64 = 0;
    if (object_layout.class_of(iterated) == .array) {
        length = @floatFromInt(array.length_of(iterated));
    } else {
        length = try conversions.length_of_array_like(rt, iterated);
    }
    const index = layout.index;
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

test {
    _ = @import("iterator.test.zig");
}
