//
// Makes and throws the runtime's own errors: TypeError, RangeError, ReferenceError and the other
// native error types, with V8's messages where the runtime knows enough to give them. An error
// object has an own, non-enumerable `message` and a `stack` string: the error's name and message
// and one frame line, which is what console.log and the uncaught error report print.
//

const std = @import("std");
const conversions = @import("conversions.zig");
const inspect = @import("inspect.zig");
const object = @import("object.zig");
const object_layout = @import("object-layout.zig");
const property_table = @import("property-table.zig");
const runtime_state = @import("runtime-state.zig");
const string = @import("string.zig");
const value_module = @import("value.zig");

const assert = std.debug.assert;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const attribute = property_table.attribute;

//
// The native error types.
//
pub const ErrorKind = enum {
    @"error",
    type_error,
    range_error,
    reference_error,
    syntax_error,
    eval_error,
    uri_error,
    aggregate_error,
};

//
// The frame line every stack ends with: the runtime keeps no source positions, so it names no
// function or file.
//
pub const stack_frame_line = "\n    at <anonymous>";

//
// Returns the prototype intrinsic of an error kind.
//
pub fn prototype_of_kind(kind: ErrorKind) runtime_state.Intrinsic {
    switch (kind) {
        .@"error" => {
            return .error_prototype;
        },
        .type_error => {
            return .type_error_prototype;
        },
        .range_error => {
            return .range_error_prototype;
        },
        .reference_error => {
            return .reference_error_prototype;
        },
        .syntax_error => {
            return .syntax_error_prototype;
        },
        .eval_error => {
            return .eval_error_prototype;
        },
        .uri_error => {
            return .uri_error_prototype;
        },
        .aggregate_error => {
            return .aggregate_error_prototype;
        },
    }
}

//
// Makes an error object with a prototype and a message (a string, or undefined for none), and
// gives it its stack.
//
pub fn create_error_object(rt: *Runtime, prototype: Value, message: Value) Thrown!Value {
    const made = object.allocate_object(rt, object_layout.Object, .@"error", prototype);
    const error_value = object_layout.value_of_object(made);
    if (message != value_module.undefined_value) {
        assert(value_module.is_string(message));
        object.define_builtin_property(rt, error_value, runtime_state.name_value(rt, .message), message);
    }
    try install_stack(rt, error_value);
    return error_value;
}

//
// Defines an error's `stack`: the text Error.prototype.toString gives it, then the frame line.
//
pub fn install_stack(rt: *Runtime, error_value: Value) Thrown!void {
    const header = try error_header_text(rt, error_value);
    const frame = string.string_from_latin1(rt, stack_frame_line);
    const stack = try string.concat(rt, header, frame);
    const key = runtime_state.name_value(rt, .stack);
    var descriptor: object.PropertyDescriptor = .{};
    if (object.ordinary_get_own_property(rt, error_value, key, &descriptor)) {
        _ = object.ordinary_delete(rt, error_value, key);
    }
    object.define_builtin_property(rt, error_value, key, stack);
}

//
// Returns Error.prototype.toString of an error without calling user code for a missing name or
// message: "Name: message", "Name" or "message".
//
pub fn error_header_text(rt: *Runtime, error_value: Value) Thrown!Value {
    var name = try object.get_named(rt, error_value, .name);
    if (name == value_module.undefined_value) {
        name = runtime_state.name_value(rt, .Error);
    } else {
        name = try conversions.to_string(rt, name);
    }
    var message = try object.get_named(rt, error_value, .message);
    if (message == value_module.undefined_value) {
        message = runtime_state.name_value(rt, .empty);
    } else {
        message = try conversions.to_string(rt, message);
    }
    if (string.length_of(name) == 0) {
        return message;
    }
    if (string.length_of(message) == 0) {
        return name;
    }
    const with_separator = try string.concat(rt, name, string.string_from_latin1(rt, ": "));
    return string.concat(rt, with_separator, message);
}

//
// Makes an error of a native kind with a WTF-8 message.
//
pub fn create_error(rt: *Runtime, kind: ErrorKind, message: []const u8) Value {
    const prototype = runtime_state.intrinsic(rt, prototype_of_kind(kind));
    const text = string.string_from_wtf8(rt, message);
    return create_error_object(rt, prototype, text) catch {
        return rt.pending_exception;
    };
}

//
// Throws an error of a native kind with a WTF-8 message.
//
pub fn throw_error(rt: *Runtime, kind: ErrorKind, message: []const u8) Thrown {
    return runtime_state.throw_value(rt, create_error(rt, kind, message));
}

//
// Throws a TypeError.
//
pub fn throw_type_error(rt: *Runtime, message: []const u8) Thrown {
    return throw_error(rt, .type_error, message);
}

//
// Throws a RangeError.
//
pub fn throw_range_error(rt: *Runtime, message: []const u8) Thrown {
    return throw_error(rt, .range_error, message);
}

//
// Throws a ReferenceError.
//
pub fn throw_reference_error(rt: *Runtime, message: []const u8) Thrown {
    return throw_error(rt, .reference_error, message);
}

//
// Throws a SyntaxError.
//
pub fn throw_syntax_error(rt: *Runtime, message: []const u8) Thrown {
    return throw_error(rt, .syntax_error, message);
}

//
// The text of a message being built, in the runtime's memory.
//
pub const MessageText = std.ArrayList(u8);

//
// Appends WTF-8 bytes to a message.
//
pub fn append_text(rt: *Runtime, message: *MessageText, bytes: []const u8) void {
    message.appendSlice(runtime_state.system_allocator(rt), bytes) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
}

//
// Appends a string value's units to a message as WTF-8.
//
pub fn append_string(rt: *Runtime, message: *MessageText, text: Value) void {
    string.append_utf8(rt, message, runtime_state.system_allocator(rt), text, false) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
}

//
// Appends a property key to a message: a string as it is, an index as its digits, a symbol as
// Symbol(description).
//
pub fn append_key(rt: *Runtime, message: *MessageText, key: Value) void {
    if (value_module.is_symbol(key)) {
        inspect.append_symbol(rt, message, key);
        return;
    }
    append_string(rt, message, object.key_to_value(rt, key));
}

//
// Appends a short description of a value to a message, as V8 names values in its messages: the
// value printed for a primitive, `#<Name>` for an object, the function's name for a function.
//
pub fn append_value(rt: *Runtime, message: *MessageText, value: Value) void {
    inspect.append_message_value(rt, message, value);
}

//
// Throws an error whose message is built by the caller, then frees the text.
//
pub fn throw_built(rt: *Runtime, kind: ErrorKind, message: *MessageText) Thrown {
    const gpa = runtime_state.system_allocator(rt);
    const thrown = create_error(rt, kind, message.items);
    message.deinit(gpa);
    return runtime_state.throw_value(rt, thrown);
}

//
// Throws a TypeError of a prefix, a property key and a suffix.
//
pub fn throw_type_error_key(rt: *Runtime, prefix: []const u8, key: Value, suffix: []const u8) Thrown {
    var message: MessageText = .empty;
    append_text(rt, &message, prefix);
    append_key(rt, &message, key);
    append_text(rt, &message, suffix);
    return throw_built(rt, .type_error, &message);
}

//
// Throws V8's TypeError for a failed assignment in strict code.
//
pub fn throw_read_only_assignment(rt: *Runtime, key: Value, target: Value) Thrown {
    var message: MessageText = .empty;
    append_text(rt, &message, "Cannot assign to read only property '");
    append_key(rt, &message, key);
    append_text(rt, &message, "' of ");
    if (value_module.is_object(target)) {
        append_text(rt, &message, "object '");
        append_value(rt, &message, target);
        append_text(rt, &message, "'");
    } else {
        append_value(rt, &message, target);
    }
    return throw_built(rt, .type_error, &message);
}

//
// Throws V8's TypeError for reading a property of undefined or null.
//
pub fn throw_property_of_nullish(rt: *Runtime, target: Value, key: Value, verb: []const u8) Thrown {
    var message: MessageText = .empty;
    append_text(rt, &message, "Cannot ");
    append_text(rt, &message, verb);
    append_text(rt, &message, " properties of ");
    append_value(rt, &message, target);
    append_text(rt, &message, " (");
    append_text(rt, &message, verb);
    append_text(rt, &message, "ing '");
    append_key(rt, &message, key);
    append_text(rt, &message, "')");
    return throw_built(rt, .type_error, &message);
}

//
// Throws V8's TypeError for calling or constructing something that cannot be: "x is not a
// function" or "x is not a constructor".
//
pub fn throw_not_callable(rt: *Runtime, callee: Value, what: []const u8) Thrown {
    var message: MessageText = .empty;
    append_value(rt, &message, callee);
    append_text(rt, &message, " is not a ");
    append_text(rt, &message, what);
    return throw_built(rt, .type_error, &message);
}

//
// Throws a ReferenceError of a name and a suffix, such as "x is not defined".
//
pub fn throw_reference_error_name(rt: *Runtime, prefix: []const u8, name: []const u8, suffix: []const u8) Thrown {
    var message: MessageText = .empty;
    append_text(rt, &message, prefix);
    append_text(rt, &message, name);
    append_text(rt, &message, suffix);
    return throw_built(rt, .reference_error, &message);
}

//
// Returns whether a value is an error object: one made by a native error constructor or the
// runtime, whatever its prototype became.
//
pub fn is_error(value: Value) bool {
    return object_layout.is_class(value, .@"error");
}

test {
    _ = @import("errors.test.zig");
}
