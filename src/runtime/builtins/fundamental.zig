//
// Makes the objects every other built-in hangs from, before any of them: Object.prototype (no
// prototype), Function.prototype (a function that returns undefined, inheriting from
// Object.prototype), the global object and %ThrowTypeError%.
//

const std = @import("std");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const intern = @import("../intern.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;

//
// Makes Object.prototype, Function.prototype, the global object and %ThrowTypeError%.
//
pub fn install(rt: *Runtime) void {
    const object_prototype = object.create_object(rt, value_module.null_value);
    define.set_intrinsic(rt, .object_prototype, object_prototype);
    const function_prototype_layout = function.allocate_function(
        rt,
        object_prototype,
        @intFromPtr(define.native_code(function_prototype_call)),
        object_layout.object_flag.native,
    );
    const function_prototype = object_layout.value_of_object(&function_prototype_layout.object);
    define.set_intrinsic(rt, .function_prototype, function_prototype);
    function.define_length_and_name(rt, function_prototype, 0, runtime_state.name_value(rt, .empty));
    const global = object.create_object(rt, object_prototype);
    define.set_intrinsic(rt, .global_object, global);
    const thrower = define.create_function(rt, throw_type_error, runtime_state.name_value(rt, .empty), 0);
    _ = object.set_integrity_level(rt, thrower, true) catch unreachable;
    define.set_intrinsic(rt, .throw_type_error, thrower);
    assert(object.is_callable(function_prototype));
}

//
// AddRestrictedFunctionProperties (10.2.4): `caller` and `arguments` accessors, configurable and
// not enumerable. The specification uses %ThrowTypeError% for all four, but V8 14 (node 26)
// gives each its own function, named `get caller`, `set caller`, `get arguments` and
// `set arguments`, that is neither frozen nor shared. Every jsn function is strict, so all four
// throw %ThrowTypeError%'s TypeError.
//
pub fn add_restricted_function_properties(rt: *Runtime, target: Value) void {
    const configurable = property_table.attribute.configurable;
    for ([_][]const u8{ "arguments", "caller" }) |name| {
        const getter = define.create_function(rt, throw_type_error, define.key_of(rt, if (name[0] == 'c') "get caller" else "get arguments"), 0);
        const setter = define.create_function(rt, throw_type_error, define.key_of(rt, if (name[0] == 'c') "set caller" else "set arguments"), 1);
        object.define_accessor_with_attributes(rt, target, intern.intern_latin1(rt, name), getter, setter, configurable);
    }
}

//
// Makes an object non-extensible while the realm is set up, which cannot fail for an ordinary
// function.
//
pub fn try_prevent_extensions(rt: *Runtime, target: Value) bool {
    return object.prevent_extensions(rt, target) catch unreachable;
}

//
// Function.prototype itself: accepts any arguments and returns undefined.
//
pub fn function_prototype_call(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    _ = call;
    return value_module.undefined_value;
}

//
// %ThrowTypeError%: the getter of an arguments object's `callee` in strict code.
//
pub fn throw_type_error(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = call;
    return errors.throw_type_error(
        rt,
        "'caller', 'callee', and 'arguments' properties may not be accessed on strict mode " ++
            "functions or the arguments objects for calls to them",
    );
}

test {
    _ = @import("fundamental.test.zig");
}
