//
// The runtime ABI functions compiled code calls (docs: runtime-abi.md). Each one is a thin
// export that converts between the C calling convention (NaN-boxed values, raw pointers and
// lengths, the EXCEPTION marker) and the runtime's internal functions.
//

const std = @import("std");
const array = @import("array.zig");
const async_function = @import("async-function.zig");
const generator = @import("generator.zig");
const iteration = @import("iteration.zig");
const conversions = @import("conversions.zig");
const errors = @import("errors.zig");
const function = @import("function.zig");
const function_info = @import("function-info.zig");
const heap = @import("heap.zig");
const intern = @import("intern.zig");
const module_records = @import("module-records.zig");
const console_builtins = @import("builtins/console.zig");
const disposable_stack = @import("builtins/disposable-stack.zig");
const node_modules = @import("builtins/node-modules.zig");
const object = @import("object.zig");
const object_layout = @import("object-layout.zig");
const operators = @import("operators.zig");
const promise = @import("promise.zig");
const runtime_state = @import("runtime-state.zig");
const string = @import("string.zig");
const value_module = @import("value.zig");

const assert = std.debug.assert;

const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;

const result_of = runtime_state.result_of;
const exception_value = value_module.exception_value;
const undefined_value = value_module.undefined_value;

//
// Returns the bytes of a (pointer, length) argument pair.
//
pub fn bytes_of(bytes: u64, length: u64) []const u8 {
    if (length == 0) {
        return &.{};
    }
    const pointer: [*]const u8 = @ptrFromInt(bytes);
    return pointer[0..length];
}

//
// Returns the values of a (count, pointer) argument pair.
//
pub fn values_of(count: u64, values: u64) []const Value {
    if (count == 0) {
        return &.{};
    }
    const pointer: [*]const Value = @ptrFromInt(values);
    return pointer[0..count];
}

//
// Constants.
//

//
// Keeps the primitive and Symbol areas, whose prototypes a property lookup on a primitive reads
// (conversions.prototype_of_primitive), and JSON.stringify's code for the console's %j
// (console.json_stringify_slot). It is never called: the linker keeps it, as
// linker.program_lookups_symbol names it, for every program that is not plain console output,
// and the references it holds keep the rest (docs/tree-shaking.md).
//
pub export fn jsn_keep_program_lookups() callconv(.c) void {
    runtime_state.keep_area(.primitive);
    runtime_state.keep_area(.symbol);
    std.mem.doNotOptimizeAway(&console_builtins.kept_json_stringify);
}

pub export fn jsn_string_constant(rt: *Runtime, cell: u64, bytes: u64, length: u64) callconv(.c) Value {
    const slot: *Value = @ptrFromInt(cell);
    if (slot.* == 0) {
        slot.* = intern.intern_wtf8(rt, bytes_of(bytes, length));
    }
    return slot.*;
}

//
// Binary operators.
//

pub export fn jsn_add(rt: *Runtime, a: Value, b: Value) callconv(.c) Value {
    return result_of(operators.add(rt, a, b));
}

pub fn numeric_export(rt: *Runtime, operator: operators.NumericOperator, a: Value, b: Value) Value {
    return result_of(operators.numeric(rt, operator, a, b));
}

pub export fn jsn_subtract(rt: *Runtime, a: Value, b: Value) callconv(.c) Value {
    return numeric_export(rt, .subtract, a, b);
}

pub export fn jsn_multiply(rt: *Runtime, a: Value, b: Value) callconv(.c) Value {
    return numeric_export(rt, .multiply, a, b);
}

pub export fn jsn_divide(rt: *Runtime, a: Value, b: Value) callconv(.c) Value {
    return numeric_export(rt, .divide, a, b);
}

pub export fn jsn_remainder(rt: *Runtime, a: Value, b: Value) callconv(.c) Value {
    return numeric_export(rt, .remainder, a, b);
}

pub export fn jsn_exponent(rt: *Runtime, a: Value, b: Value) callconv(.c) Value {
    return numeric_export(rt, .exponent, a, b);
}

pub export fn jsn_shift_left(rt: *Runtime, a: Value, b: Value) callconv(.c) Value {
    return numeric_export(rt, .shift_left, a, b);
}

pub export fn jsn_shift_right(rt: *Runtime, a: Value, b: Value) callconv(.c) Value {
    return numeric_export(rt, .shift_right, a, b);
}

pub export fn jsn_shift_right_unsigned(rt: *Runtime, a: Value, b: Value) callconv(.c) Value {
    return numeric_export(rt, .shift_right_unsigned, a, b);
}

pub export fn jsn_bitwise_and(rt: *Runtime, a: Value, b: Value) callconv(.c) Value {
    return numeric_export(rt, .bitwise_and, a, b);
}

pub export fn jsn_bitwise_or(rt: *Runtime, a: Value, b: Value) callconv(.c) Value {
    return numeric_export(rt, .bitwise_or, a, b);
}

pub export fn jsn_bitwise_xor(rt: *Runtime, a: Value, b: Value) callconv(.c) Value {
    return numeric_export(rt, .bitwise_xor, a, b);
}

//
// Returns TRUE/FALSE for a boolean result, or EXCEPTION.
//
pub fn boolean_result(result: Thrown!bool) Value {
    const condition = result catch {
        return exception_value;
    };
    return value_module.from_boolean(condition);
}

pub export fn jsn_equal(rt: *Runtime, a: Value, b: Value) callconv(.c) Value {
    return boolean_result(operators.loosely_equal(rt, a, b));
}

pub export fn jsn_not_equal(rt: *Runtime, a: Value, b: Value) callconv(.c) Value {
    const equal = operators.loosely_equal(rt, a, b) catch {
        return exception_value;
    };
    return value_module.from_boolean(!equal);
}

pub export fn jsn_strict_equal(rt: *Runtime, a: Value, b: Value) callconv(.c) Value {
    return value_module.from_boolean(operators.strictly_equal(rt, a, b));
}

pub export fn jsn_strict_not_equal(rt: *Runtime, a: Value, b: Value) callconv(.c) Value {
    return value_module.from_boolean(!operators.strictly_equal(rt, a, b));
}

pub export fn jsn_less(rt: *Runtime, a: Value, b: Value) callconv(.c) Value {
    return boolean_result(operators.compare(rt, .less, a, b));
}

pub export fn jsn_less_equal(rt: *Runtime, a: Value, b: Value) callconv(.c) Value {
    return boolean_result(operators.compare(rt, .less_equal, a, b));
}

pub export fn jsn_greater(rt: *Runtime, a: Value, b: Value) callconv(.c) Value {
    return boolean_result(operators.compare(rt, .greater, a, b));
}

pub export fn jsn_greater_equal(rt: *Runtime, a: Value, b: Value) callconv(.c) Value {
    return boolean_result(operators.compare(rt, .greater_equal, a, b));
}

pub export fn jsn_instanceof(rt: *Runtime, a: Value, b: Value) callconv(.c) Value {
    return boolean_result(operators.instance_of(rt, a, b));
}

pub export fn jsn_in(rt: *Runtime, a: Value, b: Value) callconv(.c) Value {
    return boolean_result(operators.has_property_operator(rt, a, b));
}

//
// Unary operators and conversions.
//

pub export fn jsn_negate(rt: *Runtime, a: Value) callconv(.c) Value {
    return result_of(operators.negate(rt, a));
}

pub export fn jsn_bitwise_not(rt: *Runtime, a: Value) callconv(.c) Value {
    return result_of(operators.bitwise_not(rt, a));
}

pub export fn jsn_typeof(rt: *Runtime, a: Value) callconv(.c) Value {
    return operators.type_of(rt, a);
}

pub export fn jsn_logical_not(rt: *Runtime, a: Value) callconv(.c) Value {
    _ = rt;
    return value_module.from_boolean(!conversions.to_boolean(a));
}

pub export fn jsn_to_boolean(rt: *Runtime, a: Value) callconv(.c) Value {
    _ = rt;
    return value_module.from_boolean(conversions.to_boolean(a));
}

pub export fn jsn_to_number(rt: *Runtime, a: Value) callconv(.c) Value {
    const number = conversions.to_number(rt, a) catch {
        return exception_value;
    };
    return value_module.from_number(number);
}

pub export fn jsn_to_numeric(rt: *Runtime, a: Value) callconv(.c) Value {
    return result_of(conversions.to_numeric(rt, a));
}

pub export fn jsn_increment(rt: *Runtime, a: Value) callconv(.c) Value {
    return result_of(operators.step_numeric(rt, a, 1));
}

pub export fn jsn_decrement(rt: *Runtime, a: Value) callconv(.c) Value {
    return result_of(operators.step_numeric(rt, a, -1));
}

pub export fn jsn_to_property_key(rt: *Runtime, a: Value) callconv(.c) Value {
    return result_of(conversions.to_property_key(rt, a));
}

pub export fn jsn_to_string(rt: *Runtime, a: Value) callconv(.c) Value {
    return result_of(conversions.to_string(rt, a));
}

pub export fn jsn_to_object(rt: *Runtime, a: Value) callconv(.c) Value {
    return result_of(conversions.to_object(rt, a));
}

pub export fn jsn_require_object_coercible(rt: *Runtime, a: Value) callconv(.c) Value {
    if (value_module.is_nullish(a)) {
        return result_of(errors.throw_type_error(rt, "Cannot destructure 'undefined' as it is undefined."));
    }
    return a;
}

//
// Properties.
//

pub export fn jsn_get_property(rt: *Runtime, target: Value, key: Value) callconv(.c) Value {
    return result_of(__get_property(rt, target, key));
}

//
// GetValue of a property reference: the base is checked for undefined and null before the key is
// converted with ToPropertyKey, so a key's toString does not run for a read that throws.
//
pub fn __get_property(rt: *Runtime, target: Value, key: Value) Thrown!Value {
    if (value_module.is_nullish(target)) {
        return errors.throw_property_of_nullish(rt, target, key, "read");
    }
    const property_key = try conversions.to_property_key(rt, key);
    return conversions.get_value_property(rt, target, property_key);
}

pub export fn jsn_set_property(rt: *Runtime, target: Value, key: Value, value: Value) callconv(.c) Value {
    return result_of(__set_property(rt, target, key, value));
}

pub fn __set_property(rt: *Runtime, target: Value, key: Value, value: Value) Thrown!Value {
    if (value_module.is_nullish(target)) {
        return errors.throw_property_of_nullish(rt, target, key, "set");
    }
    const property_key = try conversions.to_property_key(rt, key);
    if (value_module.is_object(target)) {
        try object.set_property(rt, target, property_key, value);
        return value;
    }
    const wrapper = try conversions.to_object(rt, target);
    const succeeded = try object.set(rt, wrapper, property_key, value, target);
    if (!succeeded) {
        return errors.throw_read_only_assignment(rt, property_key, target);
    }
    return value;
}

//
// PutValue of a property reference in non-strict code: as __set_property, except that a write the
// object refuses, such as to a read-only property, is ignored rather than thrown.
//
pub export fn jsn_set_property_non_strict(rt: *Runtime, target: Value, key: Value, value: Value) callconv(.c) Value {
    return result_of(__set_property_non_strict(rt, target, key, value));
}

pub fn __set_property_non_strict(rt: *Runtime, target: Value, key: Value, value: Value) Thrown!Value {
    if (value_module.is_nullish(target)) {
        return errors.throw_property_of_nullish(rt, target, key, "set");
    }
    const property_key = try conversions.to_property_key(rt, key);
    const receiver_object = if (value_module.is_object(target)) target else try conversions.to_object(rt, target);
    _ = try object.set(rt, receiver_object, property_key, value, target);
    return value;
}

//
// The delete operator on a property reference in non-strict code: true when the property is
// gone, false when it cannot be deleted, where strict mode code throws.
//
pub export fn jsn_delete_property_non_strict(rt: *Runtime, target: Value, key: Value) callconv(.c) Value {
    return result_of(__delete_property_non_strict(rt, target, key));
}

pub fn __delete_property_non_strict(rt: *Runtime, target: Value, key: Value) Thrown!Value {
    const wrapper = try conversions.to_object(rt, target);
    const property_key = try conversions.to_property_key(rt, key);
    const deleted = try object.delete(rt, wrapper, property_key);
    return value_module.from_boolean(deleted);
}

pub export fn jsn_delete_property(rt: *Runtime, target: Value, key: Value) callconv(.c) Value {
    return result_of(__delete_property(rt, target, key));
}

pub fn __delete_property(rt: *Runtime, target: Value, key: Value) Thrown!Value {
    const wrapper = try conversions.to_object(rt, target);
    const property_key = try conversions.to_property_key(rt, key);
    const deleted = try object.delete(rt, wrapper, property_key);
    if (!deleted) {
        return errors.throw_delete_failure(rt, property_key, target);
    }
    return value_module.true_value;
}

pub export fn jsn_define_data_property(rt: *Runtime, target: Value, key: Value, value: Value) callconv(.c) Value {
    return result_of(__define_data_property(rt, target, key, value));
}

pub fn __define_data_property(rt: *Runtime, target: Value, key: Value, value: Value) Thrown!Value {
    const property_key = try conversions.to_property_key(rt, key);
    try object.create_data_property_or_throw(rt, target, property_key, value);
    return value;
}

//
// Objects and arrays.
//

pub export fn jsn_object_create(rt: *Runtime) callconv(.c) Value {
    return object.create_plain_object(rt);
}

pub export fn jsn_object_set_prototype(rt: *Runtime, target: Value, prototype: Value) callconv(.c) Value {
    if (value_module.is_object(prototype) or prototype == value_module.null_value) {
        _ = object.set_prototype_of(rt, target, prototype) catch {
            return exception_value;
        };
    }
    return target;
}

pub export fn jsn_array_create(rt: *Runtime) callconv(.c) Value {
    return array.create_array(rt, 0);
}

pub export fn jsn_array_append(rt: *Runtime, target: Value, value: Value) callconv(.c) Value {
    array.append(rt, target, value);
    return target;
}

pub export fn jsn_array_from_arguments(rt: *Runtime, count: u64, values: u64) callconv(.c) Value {
    return array.create_array_from(rt, values_of(count, values));
}

pub export fn jsn_rest_array(rt: *Runtime, count: u64, values: u64, start: u64) callconv(.c) Value {
    const all = values_of(count, values);
    if (start >= all.len) {
        return array.create_array(rt, 0);
    }
    return array.create_array_from(rt, all[start..]);
}

//
// Functions and calls.
//

pub export fn jsn_function_create(rt: *Runtime, info: u64, environment: u64, home_object: Value) callconv(.c) Value {
    const record: *const function_info.FunctionInfo = @ptrFromInt(info);
    return function.create_closure(rt, record, environment, home_object, .plain);
}

pub export fn jsn_async_function_create(rt: *Runtime, info: u64, environment: u64, home_object: Value) callconv(.c) Value {
    const record: *const function_info.FunctionInfo = @ptrFromInt(info);
    return function.create_closure(rt, record, environment, home_object, .async_function);
}

pub export fn jsn_generator_function_create(rt: *Runtime, info: u64, environment: u64, home_object: Value) callconv(.c) Value {
    const record: *const function_info.FunctionInfo = @ptrFromInt(info);
    return function.create_closure(rt, record, environment, home_object, .generator);
}

pub export fn jsn_async_generator_function_create(rt: *Runtime, info: u64, environment: u64, home_object: Value) callconv(.c) Value {
    const record: *const function_info.FunctionInfo = @ptrFromInt(info);
    return function.create_closure(rt, record, environment, home_object, .async_generator);
}

pub export fn jsn_function_set_name(rt: *Runtime, target: Value, key: Value, prefix: u64) callconv(.c) Value {
    function.set_function_name(rt, target, key, prefix) catch {
        return exception_value;
    };
    return target;
}

pub export fn jsn_call(rt: *Runtime, callee: Value, this: Value, count: u64, values: u64) callconv(.c) Value {
    return result_of(function.call(rt, callee, this, values_of(count, values)));
}

pub export fn jsn_construct(rt: *Runtime, callee: Value, count: u64, values: u64, new_target: Value) callconv(.c) Value {
    return result_of(function.construct(rt, callee, values_of(count, values), new_target));
}

pub export fn jsn_super_call(rt: *Runtime, active: Value, new_target: Value, count: u64, values: u64) callconv(.c) Value {
    return result_of(function.super_construct(rt, active, new_target, values_of(count, values)));
}

//
// The last step of `super(...)`: once `this` is bound to the object the parent constructor made,
// runs the class's field initializers on it, as InitializeInstanceElements does.
//
pub export fn jsn_initialize_fields(rt: *Runtime, active: Value, this: Value) callconv(.c) Value {
    function.initialize_fields(rt, active, this) catch {
        return exception_value;
    };
    return undefined_value;
}

pub export fn jsn_class_create(rt: *Runtime, info: u64, parent: Value, constructor_info: u64, environment: u64) callconv(.c) Value {
    const class_record: *const function_info.FunctionInfo = @ptrFromInt(info);
    var constructor_record: ?*const function_info.FunctionInfo = null;
    if (constructor_info != 0) {
        constructor_record = @ptrFromInt(constructor_info);
    }
    return result_of(function.create_class(rt, class_record, parent, constructor_record, environment));
}

pub export fn jsn_class_set_field_initializer(rt: *Runtime, constructor: Value, initializer: Value) callconv(.c) Value {
    _ = rt;
    function.function_of(constructor).field_initializer = initializer;
    return constructor;
}

pub export fn jsn_check_this_initialized(rt: *Runtime, this: Value) callconv(.c) Value {
    if (this == value_module.empty_value) {
        return result_of(errors.throw_reference_error(rt, "Must call super constructor in derived class before accessing 'this' or returning from derived constructor"));
    }
    return this;
}

//
// Returns the elements of the array a spread call built (lowering always passes a dense array of
// its own).
//
pub fn __spread_values(arguments_array: Value) []const Value {
    if (array.is_dense(arguments_array)) {
        return array.dense_elements_of(arguments_array)[0..array.length_of(arguments_array)];
    }
    return &.{};
}

pub export fn jsn_call_spread(rt: *Runtime, callee: Value, this: Value, arguments_array: Value) callconv(.c) Value {
    return result_of(function.call(rt, callee, this, __spread_values(arguments_array)));
}

pub export fn jsn_construct_spread(rt: *Runtime, callee: Value, arguments_array: Value, new_target: Value) callconv(.c) Value {
    return result_of(function.construct(rt, callee, __spread_values(arguments_array), new_target));
}

pub export fn jsn_super_call_spread(rt: *Runtime, active: Value, new_target: Value, arguments_array: Value) callconv(.c) Value {
    return result_of(function.super_construct(rt, active, new_target, __spread_values(arguments_array)));
}

pub export fn jsn_copy_data_properties(rt: *Runtime, target: Value, source: Value) callconv(.c) Value {
    return result_of(__copy_data_properties(rt, target, source, &.{}));
}

pub export fn jsn_object_rest(rt: *Runtime, source: Value, excluded_keys: Value) callconv(.c) Value {
    const target = object.create_plain_object(rt);
    return result_of(__copy_data_properties(rt, target, source, __spread_values(excluded_keys)));
}

//
// CopyDataProperties: copies source's own enumerable properties, except the excluded keys, to
// target.
//
pub fn __copy_data_properties(rt: *Runtime, target: Value, source: Value, excluded: []const Value) Thrown!Value {
    if (value_module.is_nullish(source)) {
        return target;
    }
    const from = try conversions.to_object(rt, source);
    const keys = try object.own_property_keys(rt, from);
    for (object.keys_of(keys)) |key| {
        var skip = false;
        for (excluded) |excluded_key| {
            const property_key = try conversions.to_property_key(rt, excluded_key);
            if (operators.strictly_equal(rt, property_key, key)) {
                skip = true;
            }
        }
        if (skip) {
            continue;
        }
        var descriptor: object.PropertyDescriptor = .{};
        const present = try object.get_own_property(rt, from, key, &descriptor);
        if (!present or descriptor.fields & object.descriptor_field.enumerable == 0) {
            continue;
        }
        const value = try object.get(rt, from, key, from);
        try object.create_data_property_or_throw(rt, target, key, value);
    }
    return target;
}

//
// Control.
//

pub export fn jsn_throw(rt: *Runtime, value: Value) callconv(.c) Value {
    return result_of(runtime_state.throw_value(rt, value));
}

//
// Re-raises what jsn_catch or jsn_catch_completion took: a thrown value, or a generator's
// return completion saved in a ReturnCompletion object.
//
pub export fn jsn_rethrow(rt: *Runtime, value: Value) callconv(.c) Value {
    if (value_module.is_object(value) and object_layout.class_of(value) == .return_completion) {
        const saved = object_layout.layout_of(object_layout.ReturnCompletionObject, value);
        _ = runtime_state.throw_value(rt, saved.value) catch {};
        rt.pending_is_return = 1;
        return exception_value;
    }
    return result_of(runtime_state.throw_value(rt, value));
}

//
// `using` and `await using` declarations. A block that holds one keeps a stack of its values,
// which jsn_using_stack makes, jsn_using_add fills and jsn_using_dispose disposes of when the
// block ends, however it ends.
//

//
// A new stack for a block's values, async when `is_async` is true.
//
pub export fn jsn_using_stack(rt: *Runtime, is_async: Value) callconv(.c) Value {
    return disposable_stack.create_using_stack(rt, is_async == value_module.true_value);
}

//
// Adds a declaration's value to the block's stack, awaited when `is_await` is true.
//
pub export fn jsn_using_add(rt: *Runtime, stack: Value, value: Value, is_await: Value) callconv(.c) Value {
    disposable_stack.add_using_value(rt, stack, value, is_await == value_module.true_value) catch {
        return exception_value;
    };
    return undefined_value;
}

//
// Disposes of the block's stack once it ends. `thrown` is what the block threw, as
// jsn_catch_completion took it, or EMPTY when it ended another way; a generator's return
// completion counts as no error. A sync stack throws when a dispose method threw and returns
// undefined otherwise; an async stack returns the promise for the block to await.
//
pub export fn jsn_using_dispose(rt: *Runtime, stack: Value, thrown: Value) callconv(.c) Value {
    var earlier: ?Value = thrown;
    if (thrown == value_module.empty_value) {
        earlier = null;
    } else if (value_module.is_object(thrown) and object_layout.class_of(thrown) == .return_completion) {
        earlier = null;
    }
    if (object_layout.is_class(stack, .async_disposable_stack)) {
        return result_of(disposable_stack.dispose_using_stack_async(rt, stack, earlier));
    }
    disposable_stack.dispose_using_stack(rt, stack, earlier) catch {
        return exception_value;
    };
    return undefined_value;
}

//
// Takes any pending completion for a finally block: the thrown value, or a ReturnCompletion
// object holding a generator's return value.
//
pub export fn jsn_catch_completion(rt: *Runtime) callconv(.c) Value {
    if (rt.pending_is_return == 0) {
        return promise.take_exception(rt);
    }
    const returned = promise.take_exception(rt);
    const saved = object.allocate_object(rt, object_layout.ReturnCompletionObject, .return_completion, value_module.null_value);
    saved.value = returned;
    return object_layout.value_of_object(&saved.object);
}

pub export fn jsn_catch(rt: *Runtime) callconv(.c) Value {
    if (rt.pending_is_return != 0) {
        return exception_value;
    }
    return promise.take_exception(rt);
}

pub export fn jsn_throw_type_error(rt: *Runtime, message: u64, length: u64) callconv(.c) Value {
    return result_of(errors.throw_error(rt, .type_error, bytes_of(message, length)));
}

pub export fn jsn_throw_reference_error(rt: *Runtime, message: u64, length: u64) callconv(.c) Value {
    return result_of(errors.throw_error(rt, .reference_error, bytes_of(message, length)));
}

pub export fn jsn_throw_syntax_error(rt: *Runtime, message: u64, length: u64) callconv(.c) Value {
    return result_of(errors.throw_error(rt, .syntax_error, bytes_of(message, length)));
}

pub export fn jsn_throw_range_error(rt: *Runtime, message: u64, length: u64) callconv(.c) Value {
    return result_of(errors.throw_error(rt, .range_error, bytes_of(message, length)));
}

pub export fn jsn_throw_uninitialized(rt: *Runtime, name: u64, length: u64) callconv(.c) Value {
    return result_of(errors.throw_reference_error_name(rt, "Cannot access '", bytes_of(name, length), "' before initialization"));
}

pub export fn jsn_throw_const_assignment(rt: *Runtime, name: u64, length: u64) callconv(.c) Value {
    _ = name;
    _ = length;
    return result_of(errors.throw_type_error(rt, "Assignment to constant variable."));
}

//
// Bindings.
//

pub export fn jsn_get_global(rt: *Runtime, name: Value) callconv(.c) Value {
    return result_of(__get_global(rt, name));
}

pub fn __get_global(rt: *Runtime, name: Value) Thrown!Value {
    const global = runtime_state.intrinsic(rt, .global_object);
    const present = try object.has_property(rt, global, name);
    if (!present) {
        return __throw_not_defined(rt, name);
    }
    return object.get(rt, global, name, global);
}

pub fn __throw_not_defined(rt: *Runtime, name: Value) Thrown {
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_key(rt, &message, name);
    errors.append_text(rt, &message, " is not defined");
    return errors.throw_built(rt, .reference_error, &message);
}

//
// The `with` statement: lowering keeps its object in a binding and looks every name in its body up
// in that object first, through these functions, as ECMA-262's object environment records do.
// strict-mode.md explains how a `with` statement is built.
//

//
// The object of a `with` statement: its value converted with ToObject, which throws a TypeError
// for undefined and null.
//
pub export fn jsn_with_object(rt: *Runtime, value: Value) callconv(.c) Value {
    return result_of(conversions.to_object(rt, value));
}

//
// One step of looking a name up in the `with` objects around it, from the innermost out: `found`
// when an inner object already holds the name, otherwise `candidate` when it holds the name, as
// its object environment's HasBinding asks, otherwise undefined.
//
pub export fn jsn_with_lookup(rt: *Runtime, found: Value, candidate: Value, name: Value) callconv(.c) Value {
    return result_of(__with_lookup(rt, found, candidate, name));
}

pub fn __with_lookup(rt: *Runtime, found: Value, candidate: Value, name: Value) Thrown!Value {
    if (found != undefined_value) {
        return found;
    }
    if (try with_has_binding(rt, candidate, name)) {
        return candidate;
    }
    return undefined_value;
}

//
// HasBinding of the object environment of a `with` statement: whether `object` has the property
// `name`, and its Symbol.unscopables object, when it has one, does not hide it.
//
pub fn with_has_binding(rt: *Runtime, target: Value, name: Value) Thrown!bool {
    assert(value_module.is_object(target));
    if (!try object.has_property(rt, target, name)) {
        return false;
    }
    const unscopables_key = runtime_state.well_known_symbol(rt, .unscopables);
    const unscopables = try object.get(rt, target, unscopables_key, target);
    if (value_module.is_object(unscopables)) {
        const blocked = try object.get(rt, unscopables, name, unscopables);
        if (conversions.to_boolean(blocked)) {
            return false;
        }
    }
    return true;
}

//
// GetBindingValue of the object environment of a `with` statement for strict mode code: a
// ReferenceError when the property is gone since the lookup, otherwise the property's value.
//
pub export fn jsn_with_get(rt: *Runtime, target: Value, name: Value) callconv(.c) Value {
    return result_of(__with_get(rt, target, name, true));
}

//
// GetBindingValue of the object environment of a `with` statement for non-strict code: undefined
// when the property is gone since the lookup, otherwise the property's value.
//
pub export fn jsn_with_get_non_strict(rt: *Runtime, target: Value, name: Value) callconv(.c) Value {
    return result_of(__with_get(rt, target, name, false));
}

pub fn __with_get(rt: *Runtime, target: Value, name: Value, is_strict: bool) Thrown!Value {
    if (!try object.has_property(rt, target, name)) {
        if (is_strict) {
            return __throw_not_defined(rt, name);
        }
        return undefined_value;
    }
    return object.get(rt, target, name, target);
}

//
// SetMutableBinding of the object environment of a `with` statement for strict mode code: a
// ReferenceError when the property is gone since the lookup, otherwise [[Set]], where a refused
// write throws a TypeError. Returns the value.
//
pub export fn jsn_with_set(rt: *Runtime, target: Value, name: Value, value: Value) callconv(.c) Value {
    return result_of(__with_set(rt, target, name, value, true));
}

//
// SetMutableBinding of the object environment of a `with` statement for non-strict code: [[Set]],
// which makes the property again when it is gone, and a refused write is ignored. Returns the
// value.
//
pub export fn jsn_with_set_non_strict(rt: *Runtime, target: Value, name: Value, value: Value) callconv(.c) Value {
    return result_of(__with_set(rt, target, name, value, false));
}

pub fn __with_set(rt: *Runtime, target: Value, name: Value, value: Value, is_strict: bool) Thrown!Value {
    const still_exists = try object.has_property(rt, target, name);
    if (!still_exists and is_strict) {
        return __throw_not_defined(rt, name);
    }
    if (!try object.set(rt, target, name, value, target) and is_strict) {
        return errors.throw_type_error_key(rt, "Cannot assign to read only property '", name, "' of object");
    }
    return value;
}

pub export fn jsn_set_global(rt: *Runtime, name: Value, value: Value) callconv(.c) Value {
    return result_of(__set_global(rt, name, value));
}

pub fn __set_global(rt: *Runtime, name: Value, value: Value) Thrown!Value {
    const global = runtime_state.intrinsic(rt, .global_object);
    const present = try object.has_property(rt, global, name);
    if (!present) {
        return __throw_not_defined(rt, name);
    }
    try object.set_property(rt, global, name, value);
    return value;
}

//
// PutValue of a name in non-strict code that no scope declares: a property of the global object,
// made when it does not exist, as an unresolvable reference is, and a write the global object
// refuses is ignored.
//
pub export fn jsn_set_global_non_strict(rt: *Runtime, name: Value, value: Value) callconv(.c) Value {
    return result_of(__set_global_non_strict(rt, name, value));
}

pub fn __set_global_non_strict(rt: *Runtime, name: Value, value: Value) Thrown!Value {
    const global = runtime_state.intrinsic(rt, .global_object);
    _ = try object.set(rt, global, name, value, global);
    return value;
}

//
// The delete operator on a name in non-strict code that no scope declares: the property of the
// global object of that name is deleted, giving true when it is gone, also when there was none,
// and false when it cannot be deleted.
//
pub export fn jsn_delete_global(rt: *Runtime, name: Value) callconv(.c) Value {
    const global = runtime_state.intrinsic(rt, .global_object);
    const deleted = object.delete(rt, global, name) catch return exception_value;
    return value_module.from_boolean(deleted);
}

//
// OrdinaryCallBindThis for a non-strict function: undefined and null give the global object, any
// other primitive gives its wrapper object, and an object stays as it is.
//
pub export fn jsn_non_strict_this(rt: *Runtime, this: Value) callconv(.c) Value {
    if (value_module.is_nullish(this)) {
        return runtime_state.intrinsic(rt, .global_object);
    }
    if (value_module.is_object(this)) {
        return this;
    }
    return result_of(conversions.to_object(rt, this));
}

pub export fn jsn_typeof_global(rt: *Runtime, name: Value) callconv(.c) Value {
    const global = runtime_state.intrinsic(rt, .global_object);
    const present = object.has_property(rt, global, name) catch {
        return exception_value;
    };
    if (!present) {
        return operators.type_of(rt, undefined_value);
    }
    const value = object.get(rt, global, name, global) catch {
        return exception_value;
    };
    return operators.type_of(rt, value);
}

pub export fn jsn_this_global(rt: *Runtime) callconv(.c) Value {
    _ = rt;
    return undefined_value;
}

pub export fn jsn_environment_create(rt: *Runtime, parent: u64, slot_count: u64) callconv(.c) u64 {
    return environment_create(rt, parent, slot_count);
}

//
// Allocates an environment cell: the header (its count is the slot count), the parent pointer
// at +8 and the slots from +16, every slot UNDEFINED.
//
pub fn environment_create(rt: *Runtime, parent: u64, slot_count: u64) u64 {
    assert(slot_count <= std.math.maxInt(u32));
    const cell = heap.allocate_cell(rt, @max(16, 16 + 8 * slot_count), .environment);
    const header: *heap.CellHeader = @ptrFromInt(cell);
    header.flags = @intCast(slot_count);
    const words: [*]u64 = @ptrFromInt(cell);
    words[1] = parent;
    @memset(words[2 .. 2 + slot_count], undefined_value);
    return cell;
}

pub export fn jsn_function_environment(rt: *Runtime, target: Value) callconv(.c) u64 {
    _ = rt;
    return function.function_of(target).environment;
}

pub export fn jsn_function_home_object(rt: *Runtime, target: Value) callconv(.c) Value {
    _ = rt;
    return function.function_of(target).home_object;
}

//
// Modules.
//

pub export fn jsn_module_namespace(rt: *Runtime, module_index: u64) callconv(.c) Value {
    return module_records.namespace_of(rt, module_index);
}

//
// Evaluates a native built-in Node.js module: fills its export cells from its Zig
// implementation in builtins/node-modules.zig and returns undefined.
//
pub export fn jsn_native_module_evaluate(rt: *Runtime, module_index: u64) callconv(.c) Value {
    return result_of(node_modules.evaluate_native_module(rt, module_index));
}

//
// One runtime function per native built-in module, jsn_native_module_evaluate: and the module
// path, which evaluates that module alone, so the linker keeps only the implementations of the
// modules a program loads (docs/tree-shaking.md).
//
comptime {
    for (node_modules.native_evaluators) |entry| {
        const Entry = struct {
            fn evaluate(rt: *Runtime, module_index: u64) callconv(.c) Value {
                return result_of(node_modules.evaluate_native_entry(rt, module_index, entry.evaluate));
            }
        };
        @export(&Entry.evaluate, .{ .name = native_module_entry_prefix ++ entry.path });
    }
}

//
// The start of the name of each native built-in module's runtime function, which
// src/lib/node-modules.zig names the same way.
//
pub const native_module_entry_prefix = "jsn_native_module_evaluate:";

pub export fn jsn_import_meta(rt: *Runtime, module_index: u64) callconv(.c) Value {
    return module_records.import_meta_of(rt, module_index);
}

pub export fn jsn_module_await(rt: *Runtime, module_index: u64, value: Value, location: Value) callconv(.c) Value {
    // A module with top-level await is made, evaluated and resumed through the coroutine
    // functions (function.coroutines): every top-level await and `await using` calls this.
    std.mem.doNotOptimizeAway(&function.kept_coroutines);
    return result_of(module_records.module_await(rt, module_index, value, location));
}

pub export fn jsn_module_index_number(rt: *Runtime, module_index: u64) callconv(.c) Value {
    return module_records.module_index_number(rt, module_index);
}

pub export fn jsn_dynamic_import(rt: *Runtime, module_index: u64, specifier: Value, options: Value) callconv(.c) Value {
    return result_of(module_records.dynamic_import(rt, module_index, specifier, options));
}

pub export fn jsn_dynamic_import_source(rt: *Runtime, module_index: u64, specifier: Value, options: Value) callconv(.c) Value {
    _ = options;
    return result_of(module_records.dynamic_import_source(rt, module_index, specifier));
}

//
// Iteration, generators and async functions.
//

pub export fn jsn_get_iterator(rt: *Runtime, value: Value) callconv(.c) Value {
    return result_of(iteration.get_iterator(rt, value, false));
}

pub export fn jsn_get_async_iterator(rt: *Runtime, value: Value) callconv(.c) Value {
    // A `for await`, which at the top level makes a module async, keeps the coroutine functions
    // as jsn_module_await does.
    std.mem.doNotOptimizeAway(&function.kept_coroutines);
    return result_of(iteration.get_iterator(rt, value, true));
}

pub export fn jsn_iterator_step(rt: *Runtime, record: Value) callconv(.c) Value {
    return result_of(iteration.step(rt, record));
}

pub export fn jsn_iterator_close(rt: *Runtime, record: Value) callconv(.c) Value {
    iteration.close_iterator(rt, record) catch {
        return exception_value;
    };
    return undefined_value;
}

//
// Closes the iterator in `record` when a destructuring pattern or a for-of loop that uses it ends
// abruptly with `completion`, which jsn_catch_completion took, as IteratorClose(record, completion)
// does: after an exception, what return() throws is ignored; after a generator's return
// completion, what return() throws, or a result that is not an object, is thrown.
//
pub export fn jsn_iterator_close_completion(rt: *Runtime, record: Value, completion: Value) callconv(.c) Value {
    if (value_module.is_object(completion) and object_layout.class_of(completion) == .return_completion) {
        iteration.close_iterator(rt, record) catch {
            return exception_value;
        };
        return undefined_value;
    }
    iteration.close_on_throw(rt, record);
    return undefined_value;
}

pub export fn jsn_for_in_create(rt: *Runtime, value: Value) callconv(.c) Value {
    return result_of(iteration.for_in_create(rt, value));
}

pub export fn jsn_for_in_step(rt: *Runtime, state: Value) callconv(.c) Value {
    return result_of(iteration.for_in_step(rt, state));
}

pub export fn jsn_array_append_hole(rt: *Runtime, target: Value) callconv(.c) Value {
    const length = array.length_of(target);
    const length_key = runtime_state.name_value(rt, .length);
    object.set_property(rt, target, length_key, value_module.from_number(@floatFromInt(length + 1))) catch {
        return exception_value;
    };
    return target;
}

pub export fn jsn_array_append_spread(rt: *Runtime, target: Value, iterable: Value) callconv(.c) Value {
    return result_of(__array_append_spread(rt, target, iterable));
}

pub fn __array_append_spread(rt: *Runtime, target: Value, iterable: Value) Thrown!Value {
    const record = try iteration.get_iterator(rt, iterable, false);
    while (true) {
        const next = try iteration.step(rt, record);
        if (next == value_module.empty_value) {
            return target;
        }
        array.append(rt, target, next);
    }
}

pub export fn jsn_await(rt: *Runtime, value: Value) callconv(.c) Value {
    // An await resumes through the coroutine functions (function.coroutines).
    std.mem.doNotOptimizeAway(&function.kept_coroutines);
    return result_of(async_function.await_value(rt, value));
}

pub export fn jsn_yield(rt: *Runtime, value: Value) callconv(.c) Value {
    return result_of(generator.yield_value(rt, value));
}

pub export fn jsn_yield_delegate(rt: *Runtime, iterable: Value) callconv(.c) Value {
    return result_of(generator.yield_delegate(rt, iterable));
}

pub export fn jsn_generator_start(rt: *Runtime) callconv(.c) Value {
    generator.generator_start(rt);
    return undefined_value;
}

//
// Class elements and accessors.
//

pub export fn jsn_define_method(rt: *Runtime, target: Value, key: Value, method: Value, kind: u64) callconv(.c) Value {
    return result_of(__define_element(rt, target, key, method, kind, false));
}

pub export fn jsn_define_accessor(rt: *Runtime, target: Value, key: Value, method: Value, kind: u64) callconv(.c) Value {
    return result_of(__define_element(rt, target, key, method, kind + 1, true));
}

//
// Defines a method (kind 0), getter (1) or setter (2) on `target`; an accessor keeps the other
// half of an existing accessor property.
//
pub fn __define_element(rt: *Runtime, target: Value, key: Value, method: Value, kind: u64, enumerable: bool) Thrown!Value {
    const fields = object.descriptor_field;
    const property_key = try conversions.to_property_key(rt, key);
    var descriptor: object.PropertyDescriptor = .{};
    descriptor.fields = fields.has_enumerable | fields.has_configurable | fields.configurable;
    if (enumerable) {
        descriptor.fields |= fields.enumerable;
    }
    switch (kind) {
        0 => {
            descriptor.value = method;
            descriptor.fields |= fields.has_value | fields.has_writable | fields.writable;
        },
        1 => {
            descriptor.getter = method;
            descriptor.fields |= fields.has_get;
        },
        else => {
            descriptor.setter = method;
            descriptor.fields |= fields.has_set;
        },
    }
    try object.define_property_or_throw(rt, target, property_key, &descriptor);
    return target;
}

//
// Fast paths.
//

//
// console.log("constant"): writes the line directly while the global console.log is still the
// built-in one, else calls whatever it is now.
//
pub export fn jsn_console_log_string(rt: *Runtime, cell: u64, bytes: u64, length: u64) callconv(.c) Value {
    return result_of(__console_log_string(rt, cell, bytes, length));
}

pub fn __console_log_string(rt: *Runtime, cell: u64, bytes: u64, length: u64) Thrown!Value {
    const global = runtime_state.intrinsic(rt, .global_object);
    const console = try object.get_named(rt, global, .console);
    const text = jsn_string_constant(rt, cell, bytes, length);
    const log = try conversions.get_value_property(rt, console, runtime_state.name_value(rt, .log));
    if (log == runtime_state.intrinsic(rt, .console_log)) {
        const line = [_]Value{text};
        try console_builtins.write_line(rt, .standard_output, &line);
        return undefined_value;
    }
    const line = [_]Value{text};
    return function.call(rt, log, console, &line);
}

test {
    _ = @import("exports.test.zig");
}
