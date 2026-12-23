//
// Implements the DOMException global in Zig for node:internal/globals/dom-exception: an Error
// whose name, message and code are read through getters, with the legacy code of each name
// and the constants that name those codes. The name and message of each DOMException are kept
// in a WeakMap only this file reaches, through the slots of the constructor and the getters,
// so a getter on another object throws node's ERR_INVALID_THIS. docs/node-modules.md explains
// how native modules work, and docs/builtin-internals.md how a built-in function works.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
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
// One legacy code: the error name that carries it and the code itself.
//
const LegacyCode = struct {
    name: []const u8,
    code: u32,
};

//
// The legacy code of each name that has one; any other name has the code 0.
//
const legacy_codes = [_]LegacyCode{
    .{ .name = "IndexSizeError", .code = 1 },
    .{ .name = "HierarchyRequestError", .code = 3 },
    .{ .name = "WrongDocumentError", .code = 4 },
    .{ .name = "InvalidCharacterError", .code = 5 },
    .{ .name = "NoModificationAllowedError", .code = 7 },
    .{ .name = "NotFoundError", .code = 8 },
    .{ .name = "NotSupportedError", .code = 9 },
    .{ .name = "InvalidStateError", .code = 11 },
    .{ .name = "SyntaxError", .code = 12 },
    .{ .name = "InvalidModificationError", .code = 13 },
    .{ .name = "NamespaceError", .code = 14 },
    .{ .name = "InvalidAccessError", .code = 15 },
    .{ .name = "TypeMismatchError", .code = 17 },
    .{ .name = "SecurityError", .code = 18 },
    .{ .name = "NetworkError", .code = 19 },
    .{ .name = "AbortError", .code = 20 },
    .{ .name = "URLMismatchError", .code = 21 },
    .{ .name = "QuotaExceededError", .code = 22 },
    .{ .name = "TimeoutError", .code = 23 },
    .{ .name = "InvalidNodeTypeError", .code = 24 },
    .{ .name = "DataCloneError", .code = 25 },
};

//
// The constants on DOMException and its prototype, each naming a legacy code, in code order
// from 1.
//
const constants = [_][]const u8{
    "INDEX_SIZE_ERR",          "DOMSTRING_SIZE_ERR",    "HIERARCHY_REQUEST_ERR",
    "WRONG_DOCUMENT_ERR",      "INVALID_CHARACTER_ERR", "NO_DATA_ALLOWED_ERR",
    "NO_MODIFICATION_ALLOWED_ERR", "NOT_FOUND_ERR",     "NOT_SUPPORTED_ERR",
    "INUSE_ATTRIBUTE_ERR",     "INVALID_STATE_ERR",     "SYNTAX_ERR",
    "INVALID_MODIFICATION_ERR", "NAMESPACE_ERR",        "INVALID_ACCESS_ERR",
    "VALIDATION_ERR",          "TYPE_MISMATCH_ERR",     "SECURITY_ERR",
    "NETWORK_ERR",             "ABORT_ERR",             "URL_MISMATCH_ERR",
    "QUOTA_EXCEEDED_ERR",      "TIMEOUT_ERR",           "INVALID_NODE_TYPE_ERR",
    "DATA_CLONE_ERR",
};

//
// Defines the DOMException and QuotaExceededError globals, writable, not enumerable and
// configurable, as node gives them. The module exports DOMException as its default export and
// as a named one, as the JavaScript module did, for the modules that import it, and
// QuotaExceededError by name.
//
pub fn evaluate_dom_exception(rt: *Runtime, index: u64) Thrown!void {
    const node_modules = @import("node-modules.zig");
    const constructor = try create_dom_exception(rt);
    assert(value_module.is_object(constructor));
    const quota = try create_quota_exceeded_error(rt, constructor);
    const global = runtime_state.intrinsic(rt, .global_object);
    assert(value_module.is_object(global));
    define.define_value(
        rt,
        global,
        "DOMException",
        constructor,
        attribute.writable | attribute.configurable,
    );
    define.define_value(
        rt,
        global,
        "QuotaExceededError",
        quota,
        attribute.writable | attribute.configurable,
    );
    try node_modules.set_export(rt, index, "default", constructor);
    try node_modules.set_export(rt, index, "DOMException", constructor);
    try node_modules.set_export(rt, index, "QuotaExceededError", quota);
}

//
// Makes the DOMException constructor, its prototype and the WeakMap that holds each
// instance's name and message, and returns the constructor. The constructor's own prototype
// is Error, as a class extending Error has, and its prototype's is Error.prototype.
//
pub fn create_dom_exception(rt: *Runtime) Thrown!Value {
    const weak_map_constructor = runtime_state.intrinsic(rt, .weak_map_constructor);
    assert(value_module.is_object(weak_map_constructor));
    const internals = try function.construct(rt, weak_map_constructor, &.{}, weak_map_constructor);
    assert(value_module.is_object(internals));
    const error_prototype = runtime_state.intrinsic(rt, .error_prototype);
    const prototype = object.create_object(rt, error_prototype);
    assert(value_module.is_object(prototype));
    const error_constructor = runtime_state.intrinsic(rt, .error_constructor);
    const constructor = define.create_constructor(
        rt,
        dom_exception_constructor,
        "DOMException",
        0,
        prototype,
        error_constructor,
    );
    define.slots_of(constructor)[0] = internals;
    define_getter(rt, prototype, "name", name_getter, internals);
    define_getter(rt, prototype, "message", message_getter, internals);
    define_getter(rt, prototype, "code", code_getter, internals);
    define.define_string_tag(rt, prototype, "DOMException");
    for (constants, 1..) |name, code| {
        const value = value_module.from_number(@floatFromInt(code));
        define.define_value(rt, constructor, name, value, attribute.enumerable);
        define.define_value(rt, prototype, name, value, attribute.enumerable);
    }
    return constructor;
}

//
// Defines an enumerable getter named `name` on the DOMException prototype, holding the
// internals WeakMap in its slots so the getter can read an instance's fields.
//
pub fn define_getter(
    rt: *Runtime,
    prototype: Value,
    name: []const u8,
    comptime getter: define.NativeBody,
    internals: Value,
) void {
    assert(name.len > 0);
    assert(value_module.is_object(internals));
    const key = define.key_of(rt, name);
    const made = define.create_function(
        rt,
        getter,
        define.accessor_name(rt, key, "get "),
        0,
    );
    define.slots_of(made)[0] = internals;
    object.define_accessor_with_attributes(
        rt,
        prototype,
        key,
        made,
        undefined_value,
        attribute.enumerable | attribute.configurable,
    );
}

//
// Makes a DOMException: new DOMException(message, options), where options is a name or an
// object with name and cause. Called without new it throws, as a class constructor does.
//
pub fn dom_exception_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (call.new_target == undefined_value) {
        return errors.throw_type_error(
            rt,
            "Class constructor DOMException cannot be invoked without 'new'",
        );
    }
    const internals = define.slots_of(call.callee)[0];
    assert(value_module.is_object(internals));
    const prototype = try function.prototype_from_constructor(
        rt,
        call.new_target,
        .error_prototype,
    );
    const made = object.allocate_object(rt, object_layout.Object, .@"error", prototype);
    const error_value = object_layout.value_of_object(made);
    try errors.install_stack(rt, error_value);
    var message = argument(call, 0);
    if (message == undefined_value) {
        message = runtime_state.name_value(rt, .empty);
    } else {
        message = try conversions.to_string(rt, message);
    }
    assert(value_module.is_string(message));
    const name = try read_name_and_cause(rt, error_value, argument(call, 1));
    assert(value_module.is_string(name));
    const fields = object.create_plain_object(rt);
    define.define_value(rt, fields, "name", name, attribute.default_data);
    define.define_value(rt, fields, "message", message, attribute.default_data);
    _ = try call_weak_map(rt, internals, "set", &.{ error_value, fields });
    try write_stack(rt, error_value, name, message);
    return error_value;
}

//
// Reads the name and cause of a DOMException from its options argument, defining cause on
// the error when the options object holds one, and returns the name as a string: "Error"
// unless the options give another.
//
pub fn read_name_and_cause(rt: *Runtime, error_value: Value, options: Value) Thrown!Value {
    assert(value_module.is_object(error_value));
    var name = string.string_from_latin1(rt, "Error");
    if (value_module.is_object(options)) {
        const cause_key = runtime_state.name_value(rt, .cause);
        if (try object.has_property(rt, options, cause_key)) {
            const cause = try object.get(rt, options, cause_key, options);
            object.define_builtin_property(rt, error_value, cause_key, cause);
        }
        const name_key = runtime_state.name_value(rt, .name);
        if (try object.has_property(rt, options, name_key)) {
            const given = try object.get(rt, options, name_key, options);
            name = try conversions.to_string(rt, given);
        }
    } else if (options != undefined_value) {
        name = try conversions.to_string(rt, options);
    }
    assert(value_module.is_string(name));
    return name;
}

//
// Writes the error's stack as node gives it: the name and message as its first line, then
// the frames the lazy stack accessor would have written.
//
pub fn write_stack(rt: *Runtime, error_value: Value, name: Value, message: Value) Thrown!void {
    assert(value_module.is_string(name));
    assert(value_module.is_string(message));
    const stack_key = runtime_state.name_value(rt, .stack);
    const stack = try object.get(rt, error_value, stack_key, error_value);
    if (!value_module.is_string(stack)) {
        return;
    }
    const frames = frames_of(rt, stack);
    var header = name;
    if (string.length_of(message) > 0) {
        const with_separator = try string.concat(
            rt,
            name,
            string.string_from_latin1(rt, ": "),
        );
        header = try string.concat(rt, with_separator, message);
    }
    const text = try string.concat(rt, header, frames);
    errors.set_stack_value(rt, error_value, text);
}

//
// Returns the part of a stack text from its first newline on, or the empty string when it
// holds none.
//
pub fn frames_of(rt: *Runtime, stack: Value) Value {
    assert(value_module.is_string(stack));
    const units = string.units_of(rt, stack);
    const length = string.units_length(units);
    var index: usize = 0;
    while (index < length) : (index += 1) {
        if (string.unit_at(units, index) == '\n') {
            return string.substring(rt, stack, @intCast(index), @intCast(length));
        }
    }
    return runtime_state.name_value(rt, .empty);
}

//
// Returns the fields object of the DOMException `this` of a getter call, or throws node's
// ERR_INVALID_THIS TypeError when `this` is not a DOMException this module made.
//
pub fn internals_of(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const internals = define.slots_of(call.callee)[0];
    assert(value_module.is_object(internals));
    if (!value_module.is_object(call.this)) {
        return throw_invalid_this(rt);
    }
    const fields = try call_weak_map(rt, internals, "get", &.{call.this});
    if (fields == undefined_value) {
        return throw_invalid_this(rt);
    }
    assert(value_module.is_object(fields));
    return fields;
}

//
// Throws the TypeError a DOMException getter throws on another object, with node's code.
//
pub fn throw_invalid_this(rt: *Runtime) Thrown {
    return throw_invalid_this_of(rt, "Value of \"this\" must be of DOMException");
}

//
// Throws the TypeError node's throwInvalidThisError throws, with `message` and the code
// ERR_INVALID_THIS, for a getter of DOMException or QuotaExceededError on another object.
//
pub fn throw_invalid_this_of(rt: *Runtime, message: []const u8) Thrown {
    assert(message.len > 0);
    const error_value = errors.create_error(
        rt,
        .type_error,
        message,
    );
    assert(value_module.is_object(error_value));
    define.define_value(
        rt,
        error_value,
        "code",
        string.string_from_latin1(rt, "ERR_INVALID_THIS"),
        attribute.default_data,
    );
    return runtime_state.throw_value(rt, error_value);
}

//
// Calls a WeakMap prototype method on the internals map, as the JavaScript module called
// the map it held, and returns what it returns.
//
pub fn call_weak_map(
    rt: *Runtime,
    internals: Value,
    name: []const u8,
    arguments: []const Value,
) Thrown!Value {
    assert(name.len > 0);
    assert(value_module.is_object(internals));
    const prototype = runtime_state.intrinsic(rt, .weak_map_prototype);
    const method = try object.get_property(rt, prototype, define.key_of(rt, name));
    assert(value_module.is_object(method));
    return function.call(rt, method, internals, arguments);
}

//
// Returns the name of the DOMException `this` is.
//
pub fn name_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const fields = try internals_of(rt, call);
    const name = try object.get_property(rt, fields, define.key_of(rt, "name"));
    assert(value_module.is_string(name));
    return name;
}

//
// Returns the message of the DOMException `this` is.
//
pub fn message_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const fields = try internals_of(rt, call);
    const message = try object.get_property(rt, fields, define.key_of(rt, "message"));
    assert(value_module.is_string(message));
    return message;
}

//
// Returns the legacy code of the name of the DOMException `this` is, or 0 for a name that
// has none.
//
pub fn code_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const fields = try internals_of(rt, call);
    const name = try object.get_property(rt, fields, define.key_of(rt, "name"));
    assert(value_module.is_string(name));
    return value_module.from_number(@floatFromInt(legacy_code_of(rt, name)));
}

//
// Returns the legacy code of the error name `name`, or 0 when it has none.
//
pub fn legacy_code_of(rt: *Runtime, name: Value) u32 {
    assert(value_module.is_string(name));
    for (legacy_codes) |legacy| {
        if (string.equals_latin1(rt, name, legacy.name)) {
            assert(legacy.code > 0);
            return legacy.code;
        }
    }
    return 0;
}

//
// Makes the QuotaExceededError class, which extends DOMException as node's
// lib/internal/per_context/domexception.js declares it: its constructor's own prototype is
// DOMException and its prototype's is DOMException.prototype, with the enumerable quota and
// requested getters and its Symbol.toStringTag. Each error's quota and requested, node's
// private fields, are kept in a WeakMap only this file reaches, through the slots of the
// constructor and the getters.
//
pub fn create_quota_exceeded_error(rt: *Runtime, dom_exception: Value) Thrown!Value {
    assert(value_module.is_object(dom_exception));
    const weak_map_constructor = runtime_state.intrinsic(rt, .weak_map_constructor);
    const fields = try function.construct(rt, weak_map_constructor, &.{}, weak_map_constructor);
    assert(value_module.is_object(fields));
    const parent_prototype = try object.get_property(
        rt,
        dom_exception,
        runtime_state.name_value(rt, .prototype),
    );
    const prototype = object.create_object(rt, parent_prototype);
    const constructor = define.create_constructor(
        rt,
        quota_exceeded_error_constructor,
        "QuotaExceededError",
        0,
        prototype,
        dom_exception,
    );
    define.slots_of(constructor)[0] = fields;
    define.slots_of(constructor)[1] = dom_exception;
    define_getter(rt, prototype, "quota", quota_getter, fields);
    define_getter(rt, prototype, "requested", requested_getter, fields);
    define.define_string_tag(rt, prototype, "QuotaExceededError");
    return constructor;
}

//
// new QuotaExceededError(message, options): a DOMException named QuotaExceededError, made
// through DOMException's constructor with new.target kept, as super() makes it, whose quota
// and requested are read from options when it holds them. Each must convert to a finite
// number that is not negative, and requested must not be less than quota when both are
// given; anything else throws node's TypeError or RangeError. Called without new it throws,
// as a class constructor does.
//
pub fn quota_exceeded_error_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (call.new_target == undefined_value) {
        return errors.throw_type_error(
            rt,
            "Class constructor QuotaExceededError cannot be invoked without 'new'",
        );
    }
    const fields = define.slots_of(call.callee)[0];
    const dom_exception = define.slots_of(call.callee)[1];
    assert(value_module.is_object(fields));
    const name = string.string_from_latin1(rt, "QuotaExceededError");
    const made = try function.construct(
        rt,
        dom_exception,
        &.{ argument(call, 0), name },
        call.new_target,
    );
    var quota = value_module.null_value;
    var requested = value_module.null_value;
    const options = argument(call, 1);
    if (!value_module.is_nullish(options)) {
        quota = try read_quota_option(rt, options, "quota");
        requested = try read_quota_option(rt, options, "requested");
    }
    if (quota != value_module.null_value and requested != value_module.null_value) {
        if (value_module.to_number_unchecked(requested) < value_module.to_number_unchecked(quota)) {
            return errors.throw_range_error(
                rt,
                "options.requested must not be less than options.quota",
            );
        }
    }
    const held = object.create_plain_object(rt);
    define.define_value(rt, held, "quota", quota, attribute.default_data);
    define.define_value(rt, held, "requested", requested, attribute.default_data);
    _ = try call_weak_map(rt, fields, "set", &.{ made, held });
    return made;
}

//
// Reads option `name` of a QuotaExceededError's options as the JavaScript did: null when
// `name` in options is false, and otherwise the option converted to a number with unary
// plus, which must be finite and not negative.
//
pub fn read_quota_option(rt: *Runtime, options: Value, name: []const u8) Thrown!Value {
    const operators = @import("../operators.zig");
    assert(name.len > 0);
    const key = define.key_of(rt, name);
    if (!try operators.has_property_operator(rt, key, options)) {
        return value_module.null_value;
    }
    const given = try object.get_property(rt, options, key);
    const number = try conversions.to_number(rt, given);
    if (!std.math.isFinite(number)) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, "Cannot convert options.");
        errors.append_text(rt, &message, name);
        errors.append_text(rt, &message, " to a double: the value is ");
        if (std.math.isNan(number)) {
            errors.append_text(rt, &message, "NaN");
        } else {
            errors.append_text(rt, &message, "Infinity");
        }
        return errors.throw_built(rt, .type_error, &message);
    }
    if (number < 0) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, "options.");
        errors.append_text(rt, &message, name);
        errors.append_text(rt, &message, " must not be negative");
        return errors.throw_built(rt, .range_error, &message);
    }
    return value_module.from_number(number);
}

//
// Returns the fields object of the QuotaExceededError `this` of a getter call, or throws
// node's ERR_INVALID_THIS TypeError when `this` is not one, as the private field checks did.
//
pub fn quota_fields_of(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const fields = define.slots_of(call.callee)[0];
    assert(value_module.is_object(fields));
    if (value_module.is_object(call.this)) {
        const held = try call_weak_map(rt, fields, "get", &.{call.this});
        if (held != undefined_value) {
            return held;
        }
    }
    return throw_invalid_this_of(rt, "Value of \"this\" must be of QuotaExceededError");
}

//
// Returns the quota of the QuotaExceededError `this` is: a number, or null.
//
pub fn quota_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = try quota_fields_of(rt, call);
    return object.get_property(rt, held, define.key_of(rt, "quota"));
}

//
// Returns the requested amount of the QuotaExceededError `this` is: a number, or null.
//
pub fn requested_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = try quota_fields_of(rt, call);
    return object.get_property(rt, held, define.key_of(rt, "requested"));
}

test {
    _ = @import("node-dom-exception.test.zig");
}
