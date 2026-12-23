//
// The Function constructor and Function.prototype's methods: call, apply, bind, toString, the
// caller and arguments accessors and Symbol.hasInstance. Also CreateListFromArrayLike, which apply and Reflect use.
//

const std = @import("std");
const array = @import("../array.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const function_info = @import("../function-info.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const operators = @import("../operators.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const unicode_properties = @import("../unicode-properties.zig");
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
    @import("fundamental.zig").add_restricted_function_properties(rt, prototype);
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
    return create_dynamic_function(rt, call);
}

//
// CreateDynamicFunction (ECMA-262 20.2.1.1.1) for the Function constructor: runs its observable
// steps, ToString of every argument in order, then throws an EvalError. jsn compiles programs
// ahead of time and never compiles source text at run time (CLAUDE.md), so no source text is
// built and nothing is parsed.
//
pub fn create_dynamic_function(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    for (call.arguments) |item| {
        _ = try conversions.to_string(rt, item);
    }
    return errors.throw_error(
        rt,
        .eval_error,
        "Function is not supported: jsn compiles programs ahead of time",
    );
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
    defer message.deinit(runtime_state.system_allocator(rt));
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
// FunctionInfo carries it (ECMA-262 20.2.3.5 step 2), else `function name() { [native code] }`,
// which a class constructor gets too, since ECMA-262 steps 3 and 4 say that a function without
// source text gives a string with the syntax of a NativeFunction. The name goes in only when it
// reads as NativeFunction's optional `get` or `set` and PropertyName, as
// __native_function_name decides.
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
    if (!__native_function_name(rt, name)) {
        name = runtime_state.name_value(rt, .empty);
    }
    const opened = try string.concat(rt, string.string_from_latin1(rt, "function "), name);
    return string.concat(rt, opened, string.string_from_latin1(rt, "() { [native code] }"));
}

//
// The unicode-properties table of each code point that may start an identifier, ID_Start. pub so
// the tests can name it.
//
pub const id_start_table = __binary_property_table("ID_Start");

//
// The unicode-properties table of each code point that may continue an identifier, ID_Continue.
// pub so the tests can name it.
//
pub const id_continue_table = __binary_property_table("ID_Continue");

//
// Returns the table index of the binary Unicode property `name`, at compile time.
//
fn __binary_property_table(comptime name: []const u8) u16 {
    @setEvalBranchQuota(100000);
    for (unicode_properties.binary_properties) |entry| {
        if (std.mem.eql(u8, entry.name, name)) {
            return entry.table;
        }
    }
    @compileError("no binary property " ++ name);
}

//
// Returns whether the code point `code_point` is in the unicode-properties table `table`, whose
// ranges are sorted.
//
pub fn __in_table(code_point: u21, table: u16) bool {
    const ranges = unicode_properties.tables[table];
    var low: usize = 0;
    var high: usize = ranges.len;
    while (low < high) {
        const middle = low + (high - low) / 2;
        if (code_point < ranges[middle].low) {
            high = middle;
        } else if (code_point > ranges[middle].high) {
            low = middle + 1;
        } else {
            return true;
        }
    }
    return false;
}

//
// Returns whether the units of a name from `start` to `count` are a computed name in brackets
// that a reader of NativeFunction can step over: the `[` at `start` closes only at the last
// unit, and no quote or line break stands between them, as `[Symbol.iterator]` does.
//
pub fn __is_bracketed_name(units: string.Units, start: usize, count: usize) bool {
    assert(start < count);
    var depth: usize = 0;
    var index = start;
    while (index < count) : (index += 1) {
        switch (string.unit_at(units, index)) {
            '[' => depth += 1,
            ']' => {
                depth -= 1;
                if (depth == 0) {
                    return index == count - 1;
                }
            },
            '\'', '"', '`', '\n', '\r', 0x2028, 0x2029 => return false,
            else => {},
        }
    }
    return false;
}

//
// Returns whether the function name `name`, a string, can stand in a NativeFunction after
// `function`: an IdentifierName, a computed name in brackets such as `[Symbol.iterator]`, the
// name a symbol-keyed method gets, or `get ` or `set ` and one of those, the name of an accessor.
// Any other name, such as one a computed key gave that holds spaces, is left out.
//
pub fn __native_function_name(rt: *Runtime, name: Value) bool {
    const units = string.units_of(rt, name);
    const count = string.units_length(units);
    if (count == 0) {
        return true;
    }
    var start: usize = 0;
    if (count > 4 and string.unit_at(units, 3) == ' ') {
        const first = string.unit_at(units, 0);
        const is_accessor = (first == 'g' or first == 's') and string.unit_at(units, 1) == 'e' and
            string.unit_at(units, 2) == 't';
        if (is_accessor) {
            start = 4;
        }
    }
    if (string.unit_at(units, start) == '[') {
        return __is_bracketed_name(units, start, count);
    }
    var index = start;
    while (index < count) {
        var code_point: u21 = string.unit_at(units, index);
        var width: usize = 1;
        const is_high = code_point >= 0xd800 and code_point <= 0xdbff;
        if (is_high and index + 1 < count) {
            const low = string.unit_at(units, index + 1);
            if (low >= 0xdc00 and low <= 0xdfff) {
                code_point = 0x10000 + ((code_point - 0xd800) << 10) + (low - 0xdc00);
                width = 2;
            }
        }
        const is_special = code_point == '$' or code_point == '_';
        const is_part = if (index == start)
            is_special or __in_table(code_point, id_start_table)
        else
            is_special or code_point == 0x200c or code_point == 0x200d or
                __in_table(code_point, id_continue_table);
        if (!is_part) {
            return false;
        }
        index += width;
    }
    return true;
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
