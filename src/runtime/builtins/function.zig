//
// The Function constructor and Function.prototype's methods: call, apply, bind, toString and
// Symbol.hasInstance. Also CreateListFromArrayLike, which apply and Reflect use.
//

const std = @import("std");
const array = @import("../array.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const function_info = @import("../function-info.zig");
const jit_compiler = @import("../jit-compiler.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const operators = @import("../operators.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_array = @import("../value-array.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const attribute = property_table.attribute;
const undefined_value = value_module.undefined_value;

//
// Installs Function and Function.prototype's methods.
//
pub fn install(rt: *Runtime) void {
    const prototype = runtime_state.intrinsic(rt, .function_prototype);
    const constructor = define.create_constructor(rt, function_constructor, "Function", 1, prototype, 0);
    define.set_intrinsic(rt, .function_constructor, constructor);
    _ = define.define_method(rt, prototype, "apply", apply, 2);
    _ = define.define_method(rt, prototype, "bind", bind, 1);
    _ = define.define_method(rt, prototype, "call", call_method, 1);
    _ = define.define_method(rt, prototype, "toString", to_string, 0);
    _ = define.define_symbol_method(rt, prototype, .has_instance, has_instance, 1, 0);
}

//
// Function(...parameters, body): CreateDynamicFunction with kind normal. With no arguments there
// is no source text to compile, and it makes an empty function named "anonymous", as
// CreateDynamicFunction does for an empty body: its [[Prototype]] comes from new.target's
// "prototype" (GetPrototypeFromConstructor), it is a constructor, and its own "prototype" is a
// new object whose "constructor" is the function (MakeConstructor).
//
pub fn function_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (call.arguments.len == 0) {
        var new_target = call.new_target;
        if (new_target == undefined_value) {
            new_target = call.callee;
        }
        if (!value_module.is_object(new_target)) {
            new_target = runtime_state.intrinsic(rt, .function_constructor);
        }
        const prototype = try function.prototype_from_constructor(rt, new_target, .function_prototype);
        const name = string.string_from_latin1(rt, "anonymous");
        const made = function.create_native_function(rt, define.native_code(empty_function), name, 0, .{
            .constructor = true,
            .prototype = prototype,
        });
        const instance_prototype = object.create_object(rt, runtime_state.intrinsic(rt, .object_prototype));
        object.define_property_with_attributes(rt, made, runtime_state.name_value(rt, .prototype), instance_prototype, attribute.writable);
        object.define_builtin_property(rt, instance_prototype, runtime_state.name_value(rt, .constructor), made);
        return made;
    }
    return create_dynamic_function(rt, call, .normal);
}

//
// CreateDynamicFunction (ECMA-262 20.2.1.1.1) for Function, GeneratorFunction, AsyncFunction and
// AsyncGeneratorFunction: builds the source text from the arguments, then compiles it at run time.
// jsn compiles programs ahead of time and does not compile source text at run time, as it does not
// support eval, so after the observable ToString steps this throws an EvalError.
//
pub fn create_dynamic_function(rt: *Runtime, call: *const NativeCall, kind: jit_compiler.DynamicFunctionKind) Thrown!Value {
    const gpa = runtime_state.system_allocator(rt);
    const text = try dynamic_function_text(rt, kind, call.arguments);
    gpa.free(text);
    return errors.throw_error(
        rt,
        .eval_error,
        "Function is not supported: jsn compiles programs ahead of time",
    );
}

//
// CreateDynamicFunction steps 4 to 16: ToString of every parameter in order, then of the body
// (the last argument; "" when there are no arguments), joined into the function's source text,
// `function anonymous(a,b\n) {\nbody\n}`. The text is owned by the caller (system allocator).
//
pub fn dynamic_function_text(rt: *Runtime, kind: jit_compiler.DynamicFunctionKind, arguments: []const Value) Thrown![]u8 {
    const gpa = runtime_state.system_allocator(rt);
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(gpa);
    var ends: std.ArrayList(usize) = .empty;
    defer ends.deinit(gpa);
    for (arguments) |item| {
        const text = try conversions.to_string(rt, item);
        string.append_utf8(rt, &bytes, gpa, text, false) catch out_of_memory(rt);
        ends.append(gpa, bytes.items.len) catch out_of_memory(rt);
    }
    const parameter_count = if (arguments.len == 0) 0 else arguments.len - 1;
    const parameters = gpa.alloc([]const u8, parameter_count) catch out_of_memory(rt);
    defer gpa.free(parameters);
    var start: usize = 0;
    for (parameters, 0..) |*parameter, index| {
        parameter.* = bytes.items[start..ends.items[index]];
        start = ends.items[index];
    }
    const body = bytes.items[start..];
    return jit_compiler.dynamic_function_source(gpa, kind, parameters, body) catch out_of_memory(rt);
}

pub fn out_of_memory(rt: *Runtime) noreturn {
    runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
}

//
// The body of `new Function()`: returns undefined.
//
pub fn empty_function(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (call.new_target == undefined_value) {
        return undefined_value;
    }
    const prototype = try function.prototype_from_constructor(rt, call.new_target, .object_prototype);
    return object.create_object(rt, prototype);
}

//
// Throws "Function.prototype.x called on a non-function" style errors for a this that is not
// callable.
//
pub fn throw_not_function(rt: *Runtime, method: []const u8, this: Value) Thrown {
    var message: errors.MessageText = .empty;
    errors.append_text(rt, &message, method);
    errors.append_text(rt, &message, " was called on ");
    errors.append_value(rt, &message, this);
    errors.append_text(rt, &message, ", which is ");
    if (value_module.is_object(this)) {
        errors.append_text(rt, &message, "an object");
    } else {
        errors.append_text(rt, &message, "a ");
        errors.append_string(rt, &message, operators.type_of(rt, this));
    }
    errors.append_text(rt, &message, " and not a function");
    return errors.throw_built(rt, .type_error, &message);
}

//
// Function.prototype.call(this, ...arguments).
//
pub fn call_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (!object.is_callable(call.this)) {
        return throw_not_function(rt, "Function.prototype.call", call.this);
    }
    var rest: []const Value = &.{};
    if (call.arguments.len > 1) {
        rest = call.arguments[1..];
    }
    return function.call(rt, call.this, argument(call, 0), rest);
}

//
// Function.prototype.apply(this, arguments).
//
pub fn apply(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (!object.is_callable(call.this)) {
        return throw_not_function(rt, "Function.prototype.apply", call.this);
    }
    const list = argument(call, 1);
    if (value_module.is_nullish(list)) {
        return function.call(rt, call.this, argument(call, 0), &.{});
    }
    const values = try create_list_from_array_like(rt, list);
    return function.call(rt, call.this, argument(call, 0), values);
}

//
// CreateListFromArrayLike: the elements 0 to length - 1 of an array-like object, in a value
// array the stack keeps alive while the caller uses the slice.
//
pub fn create_list_from_array_like(rt: *Runtime, list: Value) Thrown![]const Value {
    if (!value_module.is_object(list)) {
        return errors.throw_type_error(rt, "CreateListFromArrayLike called on non-object");
    }
    const length = try conversions.length_of_array_like(rt, list);
    if (length > @as(f64, @floatFromInt(function.argument_count_max))) {
        return errors.throw_range_error(rt, "Maximum call stack size exceeded");
    }
    const count: u64 = @intFromFloat(length);
    if (count == 0) {
        return &.{};
    }
    if (object.is_array(list) and array.is_dense(list)) {
        const elements = array.dense_elements_of(list);
        const copied = value_array.value_array_from(rt, elements);
        const copied_values = value_array.values_of(copied);
        for (copied_values) |*element| {
            if (element.* == value_module.empty_value) {
                element.* = undefined_value;
            }
        }
        return copied_values;
    }
    const cell = value_array.allocate_value_array(rt, count);
    for (0..count) |index| {
        const key = object.index_key(@intCast(index));
        value_array.values_of(cell)[index] = try object.get(rt, list, key, list);
    }
    return value_array.values_of(cell);
}

//
// Function.prototype.bind(this, ...arguments): a bound function named "bound name" whose length
// is the target's length less the bound arguments.
//
pub fn bind(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const target = call.this;
    if (!object.is_callable(target)) {
        return errors.throw_type_error(rt, "Bind must be called on a function");
    }
    var bound_arguments: []const Value = &.{};
    if (call.arguments.len > 1) {
        bound_arguments = call.arguments[1..];
    }
    const bound = try function.create_bound_function(rt, target, argument(call, 0), bound_arguments);
    var length: f64 = 0;
    var descriptor: object.PropertyDescriptor = .{};
    const length_key = runtime_state.name_value(rt, .length);
    if (try object.get_own_property(rt, target, length_key, &descriptor)) {
        const target_length = try object.get(rt, target, length_key, target);
        if (value_module.is_number(target_length)) {
            const number = value_module.to_number_unchecked(target_length);
            if (number == std.math.inf(f64)) {
                length = number;
            } else if (number != -std.math.inf(f64)) {
                const integer = conversions.integer_or_infinity(number);
                length = @max(0, integer - @as(f64, @floatFromInt(bound_arguments.len)));
            }
        }
    }
    var name = try object.get(rt, target, runtime_state.name_value(rt, .name), target);
    if (!value_module.is_string(name)) {
        name = runtime_state.name_value(rt, .empty);
    }
    const prefixed = try string.concat(rt, string.string_from_latin1(rt, "bound "), name);
    object.define_property_with_attributes(rt, bound, length_key, value_module.from_number(length), attribute.configurable);
    object.define_property_with_attributes(rt, bound, runtime_state.name_value(rt, .name), prefixed, attribute.configurable);
    return bound;
}

//
// Function.prototype.toString(): the exact source text of a compiled function or class whose
// FunctionInfo carries it (ECMA-262 20.2.3.5 step 2), else `class Name { }` for a class
// constructor and `function name() { [native code] }` for any other function.
//
pub fn to_string(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const target = call.this;
    if (!object.is_callable(target)) {
        return errors.throw_type_error(rt, "Function.prototype.toString requires that 'this' be a Function");
    }
    var name = runtime_state.name_value(rt, .empty);
    if (object_layout.class_of(target) == .function) {
        if (function.info_of(target)) |info| {
            if (function_info.source_of(info)) |source| {
                return string.string_from_wtf8(rt, source);
            }
        }
        name = try function.name_of(rt, target);
    }
    const flags = object_layout.object_of(target).header.flags;
    if (flags & object_layout.object_flag.class_constructor != 0) {
        const opened = try string.concat(rt, string.string_from_latin1(rt, "class "), name);
        return string.concat(rt, opened, string.string_from_latin1(rt, " { }"));
    }
    const opened = try string.concat(rt, string.string_from_latin1(rt, "function "), name);
    return string.concat(rt, opened, string.string_from_latin1(rt, "() { [native code] }"));
}

//
// Function.prototype[Symbol.hasInstance](value): OrdinaryHasInstance.
//
pub fn has_instance(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return value_module.from_boolean(try operators.ordinary_has_instance(rt, call.this, argument(call, 0)));
}

test {
    _ = @import("function.test.zig");
}
