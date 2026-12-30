//
// Error, the native error types (TypeError, RangeError, ReferenceError, SyntaxError, EvalError,
// URIError), AggregateError and SuppressedError: constructors with the `cause` option, Error.prototype.toString,
// the prototypes' name and message, V8's Error.captureStackTrace and the lazy `stack` accessor
// every error starts with.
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
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const ErrorKind = errors.ErrorKind;
const NativeCall = define.NativeCall;
const NativeBody = define.NativeBody;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const attribute = property_table.attribute;
const undefined_value = value_module.undefined_value;

//
// One native error type: its kind, its name and its constructor body.
//
pub const NativeErrorType = struct {
    kind: ErrorKind,
    name: []const u8,
    body: NativeBody,
};

//
// The native error types besides Error and AggregateError, which inherit from Error.
//
pub const native_error_types = [_]NativeErrorType{
    .{
        .kind = .type_error,
        .name = "TypeError",
        .body = native_error_body(.type_error),
    },
    .{
        .kind = .range_error,
        .name = "RangeError",
        .body = native_error_body(.range_error),
    },
    .{
        .kind = .reference_error,
        .name = "ReferenceError",
        .body = native_error_body(.reference_error),
    },
    .{
        .kind = .syntax_error,
        .name = "SyntaxError",
        .body = native_error_body(.syntax_error),
    },
    .{
        .kind = .eval_error,
        .name = "EvalError",
        .body = native_error_body(.eval_error),
    },
    .{
        .kind = .uri_error,
        .name = "URIError",
        .body = native_error_body(.uri_error),
    },
};

//
// Installs the error constructors and prototypes and the stack accessor functions.
//
pub fn install(rt: *Runtime) void {
    const empty_name = runtime_state.name_value(rt, .empty);
    const getter = define.create_function(rt, stack_getter, empty_name, 0);
    define.set_intrinsic(rt, .error_stack_getter, getter);
    const header_getter = define.create_function(rt, stack_header_getter, empty_name, 0);
    define.set_intrinsic(rt, .error_stack_header_getter, header_getter);
    const setter = define.create_function(rt, stack_setter, empty_name, 1);
    define.set_intrinsic(rt, .error_stack_setter, setter);
    const error_prototype = object.create_object(rt, runtime_state.intrinsic(rt, .object_prototype));
    const error_constructor = define.create_constructor(rt, error_constructor_body, "Error", 1, error_prototype, 0);
    define_name_and_message(rt, error_prototype, "Error");
    define.set_intrinsic(rt, .error_prototype, error_prototype);
    define.set_intrinsic(rt, .error_constructor, error_constructor);
    define.method(rt, error_prototype, "toString", to_string, 0, @src());
    define.method(rt, error_constructor, "captureStackTrace", capture_stack_trace, 2, @src());
    define.method(rt, error_constructor, "isError", is_error, 1, @src());
    define.named_value(rt, error_constructor, "stackTraceLimit", value_module.from_number(10), attribute.default_data);
    inline for (native_error_types) |error_type| {
        const prototype = object.create_object(rt, error_prototype);
        const constructor = define.create_constructor(rt, error_type.body, error_type.name, 1, prototype, error_constructor);
        define_name_and_message(rt, prototype, error_type.name);
        define.set_intrinsic(rt, errors.prototype_of_kind(error_type.kind), prototype);
        define.set_intrinsic(rt, constructor_of_kind(error_type.kind), constructor);
    }
    const suppressed_prototype = object.create_object(rt, error_prototype);
    const suppressed_constructor = define.create_constructor(
        rt,
        suppressed_error_body,
        "SuppressedError",
        3,
        suppressed_prototype,
        error_constructor,
    );
    define_name_and_message(rt, suppressed_prototype, "SuppressedError");
    define.set_intrinsic(rt, .suppressed_error_prototype, suppressed_prototype);
    define.set_intrinsic(rt, .suppressed_error_constructor, suppressed_constructor);
}

//
// Installs AggregateError and AggregateError.prototype, an area of their own: the AggregateError
// constructor iterates its argument, which needs the iterator and Array built-ins, and every
// program keeps the other errors, which the runtime throws. The constructor and its prototype are
// kept when the program names AggregateError, or runtime code makes one, as Promise.any does
// through the intrinsic (docs/tree-shaking.md). The global is defined with the others, in V8's
// order (global_object.constructor_globals).
//
pub fn install_aggregate_error(rt: *Runtime) void {
    const error_prototype = runtime_state.intrinsic(rt, .error_prototype);
    const error_constructor = runtime_state.intrinsic(rt, .error_constructor);
    const aggregate_prototype = object.create_object(rt, error_prototype);
    const aggregate_constructor = define.create_constructor(
        rt,
        aggregate_error_body,
        "AggregateError",
        2,
        aggregate_prototype,
        error_constructor,
    );
    define_name_and_message(rt, aggregate_prototype, "AggregateError");
    define.set_intrinsic(rt, .aggregate_error_prototype, aggregate_prototype);
    define.set_intrinsic(rt, .aggregate_error_constructor, aggregate_constructor);
}

//
// Defines an error prototype's name and its empty message, after create_constructor has
// defined its constructor, so its own keys come in V8's order: constructor, name, message,
// then Error.prototype's toString.
//
pub fn define_name_and_message(rt: *Runtime, prototype: Value, name: []const u8) void {
    const name_key = runtime_state.name_value(rt, .name);
    object.define_builtin_property(rt, prototype, name_key, string.string_from_latin1(rt, name));
    const message_key = runtime_state.name_value(rt, .message);
    object.define_builtin_property(rt, prototype, message_key, runtime_state.name_value(rt, .empty));
}

//
// Returns the constructor intrinsic of an error kind.
//
pub fn constructor_of_kind(kind: ErrorKind) runtime_state.Intrinsic {
    const prototype = errors.prototype_of_kind(kind);
    return @enumFromInt(@intFromEnum(prototype) + 1);
}

comptime {
    for (std.enums.values(ErrorKind)) |kind| {
        const prototype = errors.prototype_of_kind(kind);
        const constructor: runtime_state.Intrinsic = @enumFromInt(@intFromEnum(prototype) + 1);
        const expected = @tagName(prototype)[0 .. @tagName(prototype).len - "prototype".len];
        assert(std.mem.startsWith(u8, @tagName(constructor), expected));
    }
}

//
// Makes the error object of a constructor call: from new.target's prototype (the active
// function's when called without new), with the message and the cause option.
//
pub fn create_from_call(rt: *Runtime, call: *const NativeCall, comptime kind: ErrorKind, message_index: usize) Thrown!Value {
    var new_target = call.new_target;
    if (new_target == undefined_value) {
        new_target = call.callee;
    }
    // The kind is known when this is compiled, so only its own area is kept: AggregateError is
    // an area apart from the other errors.
    const default = comptime errors.prototype_of_kind(kind);
    const prototype = try function.prototype_from_constructor_in(rt, new_target, comptime runtime_state.area_of(default), default);
    const made = object.allocate_object(rt, object_layout.Object, .@"error", prototype);
    const error_value = object_layout.value_of_object(made);
    try errors.install_stack(rt, error_value);
    const message = argument(call, message_index);
    if (message != undefined_value) {
        const text = try conversions.to_string(rt, message);
        object.define_builtin_property(rt, error_value, runtime_state.name_value(rt, .message), text);
    }
    const options = argument(call, message_index + 1);
    if (value_module.is_object(options)) {
        const cause_key = runtime_state.name_value(rt, .cause);
        if (try object.has_property(rt, options, cause_key)) {
            const cause = try object.get(rt, options, cause_key, options);
            object.define_builtin_property(rt, error_value, cause_key, cause);
        }
    }
    return error_value;
}

//
// Error(message, options).
//
pub fn error_constructor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return create_from_call(rt, call, .@"error", 0);
}

//
// Returns the constructor body of a native error type.
//
pub fn native_error_body(comptime kind: ErrorKind) NativeBody {
    const Body = struct {
        //
        // NativeError(message, options).
        //
        pub fn body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
            return create_from_call(rt, call, kind, 0);
        }
    };
    return Body.body;
}

//
// AggregateError(errors, message, options): also defines `errors`, an array of the iterable's
// values.
//
pub fn aggregate_error_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const error_value = try create_from_call(rt, call, .aggregate_error, 1);
    const list = try iterable_to_array(rt, argument(call, 0));
    object.define_builtin_property(rt, error_value, runtime_state.name_value(rt, .errors), list);
    return error_value;
}

//
// SuppressedError(error, suppressed, message): an error that reports `error`, thrown while
// `suppressed` was already being thrown, as `error` and `suppressed` properties. It has no
// options argument, so no `cause`.
//
pub fn suppressed_error_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    var new_target = call.new_target;
    if (new_target == undefined_value) {
        new_target = call.callee;
    }
    const prototype = try function.prototype_from_constructor(rt, new_target, .suppressed_error_prototype);
    var message = argument(call, 2);
    if (message != undefined_value) {
        message = try conversions.to_string(rt, message);
    }
    const error_value = try errors.create_error_object(rt, prototype, message);
    define_suppressed_parts(rt, error_value, argument(call, 0), argument(call, 1));
    return error_value;
}

//
// Defines a SuppressedError's `error` and `suppressed`, non-enumerable like its message.
//
pub fn define_suppressed_parts(rt: *Runtime, error_value: Value, error_part: Value, suppressed: Value) void {
    object.define_builtin_property(rt, error_value, define.key_of(rt, "error"), error_part);
    object.define_builtin_property(rt, error_value, define.key_of(rt, "suppressed"), suppressed);
}

//
// Makes the SuppressedError that disposing throws when a dispose step throws `error` while
// `suppressed` was already thrown, with V8's message.
//
pub fn create_suppressed_error(rt: *Runtime, error_part: Value, suppressed: Value) Value {
    const made = errors.create_error(rt, .suppressed_error, "An error was suppressed during disposal");
    define_suppressed_parts(rt, made, error_part, suppressed);
    return made;
}

//
// IteratorToList of an iterable, as an array.
//
pub fn iterable_to_array(rt: *Runtime, iterable: Value) Thrown!Value {
    const record = try iteration.get_iterator(rt, iterable, false);
    const result = array.create_array(rt, 0);
    while (true) {
        const next = try iteration.step(rt, record);
        if (next == value_module.empty_value) {
            return result;
        }
        array.append(rt, result, next);
    }
}

//
// Error.prototype.toString(): "name: message" with the defaults "Error" and "".
//
pub fn to_string(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (!value_module.is_object(call.this)) {
        return errors.throw_type_error(rt, "Error.prototype.toString requires that 'this' be an Object");
    }
    return errors.error_header_text(rt, call.this);
}

//
// Error.captureStackTrace(target): gives an object a `stack` the way errors have one.
//
pub fn capture_stack_trace(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const target = argument(call, 0);
    if (!value_module.is_object(target)) {
        return errors.throw_invalid_argument_type(rt, "targetObject", "object", target);
    }
    try errors.install_stack_skipping(rt, target, argument(call, 1));
    return undefined_value;
}

//
// Error.isError(value): whether the value is an object with [[ErrorData]], one made by an error
// constructor or the runtime, whatever its prototype. A proxy of an error is not one.
//
pub fn is_error(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    return value_module.from_boolean(errors.is_error(argument(call, 0)));
}

//
// The getter of an error's `stack`: builds the text and keeps it as a data property.
//
pub fn stack_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (!value_module.is_object(call.this)) {
        return undefined_value;
    }
    if (try errors.prepared_stack(rt, call.this)) |prepared| {
        errors.set_stack_value(rt, call.this, prepared);
        return prepared;
    }
    const stack = try errors.stack_text(rt, call.this);
    errors.set_stack_value(rt, call.this, stack);
    return stack;
}

//
// The getter of the stack of an error made while Error.stackTraceLimit was below 1: builds the
// header alone, with no frame line, and keeps it as a data property.
//
pub fn stack_header_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (!value_module.is_object(call.this)) {
        return undefined_value;
    }
    if (try errors.prepared_stack(rt, call.this)) |prepared| {
        errors.set_stack_value(rt, call.this, prepared);
        return prepared;
    }
    const stack = try errors.stack_header_text(rt, call.this);
    errors.set_stack_value(rt, call.this, stack);
    return stack;
}

//
// The setter of an error's `stack`: keeps the value assigned as a data property.
//
pub fn stack_setter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (value_module.is_object(call.this)) {
        errors.set_stack_value(rt, call.this, argument(call, 0));
    }
    return undefined_value;
}

test {
    _ = @import("error.test.zig");
}
