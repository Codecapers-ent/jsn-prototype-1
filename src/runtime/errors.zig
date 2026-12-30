//
// Makes and throws the runtime's own errors: TypeError, RangeError, ReferenceError and the other
// native error types, with V8's messages where the runtime knows enough to give them. An error
// object has an own, non-enumerable `message` and a `stack` string: the error's name and message
// and one frame line, which is what console.log and the uncaught error report print.
//

const std = @import("std");
const call_sites = @import("builtins/call-sites.zig");
const conversions = @import("conversions.zig");
const define = @import("builtins/define.zig");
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
    suppressed_error,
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
        .suppressed_error => {
            return .suppressed_error_prototype;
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
    try install_stack(rt, error_value);
    if (message != value_module.undefined_value) {
        assert(value_module.is_string(message));
        object.define_builtin_property(rt, error_value, runtime_state.name_value(rt, .message), message);
    }
    return error_value;
}

//
// What V8 captures for an error made now, as Error.stackTraceLimit says: no stack at all when
// the Error constructor's own stackTraceLimit is missing, an accessor or not a number, the
// header alone when it is below 1 (NaN and fractions below 1 included), and the header with
// the runtime's one frame line otherwise. V8 reads the property without calling user code,
// as ordinary_get_own_property does here.
//
pub const StackCapture = enum {
    //
    // The stack is undefined.
    //
    absent,

    //
    // The stack is the header alone.
    //
    header_only,

    //
    // The stack is the header and the frame line.
    //
    with_frame,
};

//
// Reads Error.stackTraceLimit as V8 does when it captures a stack.
//
pub fn stack_capture(rt: *Runtime) StackCapture {
    const constructor = runtime_state.intrinsic(rt, .error_constructor);
    if (!value_module.is_object(constructor)) {
        // Errors made while the runtime installs its builtins, before Error exists, keep
        // V8's default limit of 10.
        return .with_frame;
    }
    var descriptor: object.PropertyDescriptor = .{};
    const key = object.key_from_bytes(rt, "stackTraceLimit");
    if (!object.ordinary_get_own_property(rt, constructor, key, &descriptor)) {
        return .absent;
    }
    if (!object.is_data_descriptor(&descriptor) or !value_module.is_number(descriptor.value)) {
        return .absent;
    }
    const limit = value_module.to_number_unchecked(descriptor.value);
    if (!(limit >= 1)) {
        return .header_only;
    }
    return .with_frame;
}

//
// Defines an error's `stack` as V8 keeps it: an own accessor that builds the text on first read
// (Error.prototype.toString's text at that moment, then the frame line when Error.stackTraceLimit
// allowed frames as the error was made) and keeps it as a data property from then on; assigning
// replaces it. With no limit to read, the stack is an own undefined data property.
//
pub fn install_stack(rt: *Runtime, error_value: Value) Thrown!void {
    return install_stack_skipping(rt, error_value, value_module.undefined_value);
}

//
// Defines an error's `stack` as install_stack does, and keeps the call sites of the frames running
// now for Error.prepareStackTrace, skipping those above the topmost call of `skip_to` when it is
// a function, as Error.captureStackTrace(target, fn) does.
//
pub fn install_stack_skipping(rt: *Runtime, error_value: Value, skip_to: Value) Thrown!void {
    if (stack_capture(rt) != .absent) {
        // The capture of the call sites, when the executable holds it (builtins/call-sites.zig).
        const Capture = define.member("prepareStackTrace", call_sites.capture_body, @src());
        if (define.member_code(Capture)) |code| {
            const arguments = [1]Value{skip_to};
            const result = code(rt, value_module.undefined_value, error_value, 1, &arguments, value_module.undefined_value);
            if (result == value_module.exception_value) {
                return error.Thrown;
            }
        }
    }
    const key = runtime_state.name_value(rt, .stack);
    var descriptor: object.PropertyDescriptor = .{};
    // An object that has a `stack` already, as Error.captureStackTrace finds on an error,
    // keeps it in its place among its keys, as V8 redefines it there.
    const existing = object.ordinary_get_own_property(rt, error_value, key, &descriptor);
    const getter = switch (stack_capture(rt)) {
        .absent => {
            if (existing) {
                var replaced = object.data_descriptor(value_module.undefined_value, attribute.writable | attribute.configurable);
                try object.define_property_or_throw(rt, error_value, key, &replaced);
                return;
            }
            object.define_builtin_property(rt, error_value, key, value_module.undefined_value);
            return;
        },
        .header_only => runtime_state.intrinsic(rt, .error_stack_header_getter),
        .with_frame => runtime_state.intrinsic(rt, .error_stack_getter),
    };
    const setter = runtime_state.intrinsic(rt, .error_stack_setter);
    if (existing) {
        var replaced: object.PropertyDescriptor = .{
            .getter = getter,
            .setter = setter,
            .fields = object.descriptor_field.has_get | object.descriptor_field.has_set |
                object.descriptor_field.has_enumerable | object.descriptor_field.has_configurable |
                object.descriptor_field.configurable,
        };
        try object.define_property_or_throw(rt, error_value, key, &replaced);
        return;
    }
    object.define_accessor_with_attributes(rt, error_value, key, getter, setter, attribute.configurable);
}

//
// Builds the text of an error's stack: its header, then the frame line.
//
pub fn stack_text(rt: *Runtime, error_value: Value) Thrown!Value {
    const header = try stack_header_text(rt, error_value);
    const frame = string.string_from_latin1(rt, stack_frame_line);
    return string.concat(rt, header, frame);
}

//
// Returns what Error.prepareStackTrace gives as an error's stack on its first read, or null when
// it is not a function or the executable has no call sites (builtins/call-sites.zig).
//
pub fn prepared_stack(rt: *Runtime, error_value: Value) Thrown!?Value {
    const Format = define.member("prepareStackTrace", call_sites.format_body, @src());
    const code = define.member_code(Format) orelse return null;
    const result = code(rt, value_module.undefined_value, error_value, 0, &[0]Value{}, value_module.undefined_value);
    if (result == value_module.exception_value) {
        return error.Thrown;
    }
    if (result == value_module.empty_value) {
        return null;
    }
    return result;
}

//
// Replaces an object's own `stack` with a writable, configurable, non-enumerable data property.
//
pub fn set_stack_value(rt: *Runtime, target: Value, stack: Value) void {
    const key = runtime_state.name_value(rt, .stack);
    // Redefined in its place among the object's keys, as V8 keeps it, when it can be.
    const replaced = object.data_descriptor(stack, attribute.writable | attribute.configurable);
    if (object.ordinary_define_own_property(rt, target, key, &replaced)) {
        return;
    }
    _ = object.ordinary_delete(rt, target, key);
    object.define_builtin_property(rt, target, key, stack);
}

//
// Returns the first line of an error's stack as node's defaultPrepareStackTrace writes it:
// `${error.name} [${error.code}]: ${error.message}` when the error has node's kIsNodeError
// (`kIsNodeError in error`), and Error.prototype.toString's text otherwise.
//
pub fn stack_header_text(rt: *Runtime, error_value: Value) Thrown!Value {
    const marker = rt.node_is_node_error;
    if (value_module.is_symbol(marker) and value_module.is_object(error_value)) {
        if (try object.has_property(rt, error_value, marker)) {
            const name = try conversions.to_string(rt, try object.get_property(rt, error_value, runtime_state.name_value(rt, .name)));
            const code = try conversions.to_string(rt, try object.get_property(rt, error_value, object.key_from_bytes(rt, "code")));
            const message = try conversions.to_string(rt, try object.get_property(rt, error_value, runtime_state.name_value(rt, .message)));
            var joined = try string.concat(rt, name, string.string_from_latin1(rt, " ["));
            joined = try string.concat(rt, joined, code);
            joined = try string.concat(rt, joined, string.string_from_latin1(rt, "]: "));
            return string.concat(rt, joined, message);
        }
    }
    return error_header_text(rt, error_value);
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
    const prototype = switch (kind) {
        // AggregateError is an area of its own, which keeping every error kind here would keep
        // in every program: no caller makes one through create_error, and the code that makes
        // one, the AggregateError constructor and Promise.any, keeps the area itself.
        .aggregate_error => runtime_state.intrinsic_value(rt, .aggregate_error_prototype),
        inline else => |known| runtime_state.intrinsic(rt, comptime prototype_of_kind(known)),
    };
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
// Appends a value as V8's NoSideEffectsToString writes it, as some messages quote it.
//
pub fn append_plain_value(rt: *Runtime, message: *MessageText, value: Value) void {
    inspect.append_side_effect_free_string(rt, message, value);
}

//
// Throws an error whose message is built by the caller, who frees the text.
//
pub fn throw_built(rt: *Runtime, kind: ErrorKind, message: *MessageText) Thrown {
    const thrown = create_error(rt, kind, message.items);
    return runtime_state.throw_value(rt, thrown);
}

//
// Throws a TypeError of a prefix, a property key and a suffix.
//
pub fn throw_type_error_key(rt: *Runtime, prefix: []const u8, key: Value, suffix: []const u8) Thrown {
    var message: MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    append_text(rt, &message, prefix);
    append_key(rt, &message, key);
    append_text(rt, &message, suffix);
    return throw_built(rt, .type_error, &message);
}

//
// Throws V8's TypeError for an assignment in strict code that [[Set]] refused, `receiver`
// being the value assigned to: the message V8's Object::SetProperty gives for the reason the
// lookup finds, side-effect free, from receiver (made an object for a primitive) up its
// prototype chain (src/objects/objects.cc):
//
// - a proxy on the way: kProxyTrapReturnedFalsishFor, "'set' on proxy: trap returned
//   falsish for property 'x'";
// - a read-only data property: WriteToReadOnlyProperty's kStrictReadOnlyProperty, "Cannot
//   assign to read only property 'x' of <typeof> '<receiver>'";
// - an accessor with no setter: kNoSetterInCallback, "Cannot set property x of <holder>
//   which has only a getter";
// - a writable data property on the chain or none at all, for a primitive receiver:
//   CannotCreateProperty's kStrictCannotCreateProperty, "Cannot create property 'x' on
//   <typeof> '<receiver>'";
// - none at all on an object that is not extensible: kObjectNotExtensible, "Cannot add
//   property x, object is not extensible".
//
// The receiver and holder are written as NoSideEffectsToString writes them. A refusal none
// of these explains, such as an array's length, gives the read-only message.
//
pub fn throw_read_only_assignment(rt: *Runtime, key: Value, receiver: Value) Thrown {
    const reason = set_failure_reason(rt, key, receiver);
    var message: MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    switch (reason.kind) {
        .proxy => {
            append_text(rt, &message, "'set' on proxy: trap returned falsish for property '");
            append_key(rt, &message, key);
            append_text(rt, &message, "'");
        },
        .no_setter => {
            append_text(rt, &message, "Cannot set property ");
            append_key(rt, &message, key);
            append_text(rt, &message, " of ");
            append_plain_value(rt, &message, reason.holder);
            append_text(rt, &message, " which has only a getter");
        },
        .cannot_create => {
            append_text(rt, &message, "Cannot create property '");
            append_key(rt, &message, key);
            append_text(rt, &message, "' on ");
            append_typeof(rt, &message, receiver);
            append_text(rt, &message, " '");
            append_plain_value(rt, &message, receiver);
            append_text(rt, &message, "'");
        },
        .not_extensible => {
            append_text(rt, &message, "Cannot add property ");
            append_key(rt, &message, key);
            append_text(rt, &message, ", object is not extensible");
        },
        .read_only => {
            append_text(rt, &message, "Cannot assign to read only property '");
            append_key(rt, &message, key);
            append_text(rt, &message, "' of ");
            append_typeof(rt, &message, receiver);
            append_text(rt, &message, " '");
            append_plain_value(rt, &message, receiver);
            append_text(rt, &message, "'");
        },
    }
    return throw_built(rt, .type_error, &message);
}

//
// Why a [[Set]] was refused, as throw_read_only_assignment's lookup finds it, and the object
// that holds the property found.
//
pub const SetFailure = struct {
    //
    // The reason, which picks the message.
    //
    kind: enum { proxy, read_only, no_setter, cannot_create, not_extensible },

    //
    // The object on the chain that holds the property, or undefined.
    //
    holder: Value = value_module.undefined_value,
};

//
// The lookup of throw_read_only_assignment: walks receiver's chain, a primitive's from its
// wrapper, reading own properties without running a getter or a trap, and says why a
// [[Set]] there fails.
//
pub fn set_failure_reason(rt: *Runtime, key: Value, receiver: Value) SetFailure {
    const is_primitive = !value_module.is_object(receiver);
    var current = receiver;
    if (is_primitive) {
        current = conversions.to_object(rt, receiver) catch {
            rt.pending_exception = value_module.undefined_value;
            return .{ .kind = .read_only };
        };
    }
    var steps: u64 = 0;
    while (value_module.is_object(current) and steps < 100000) : (steps += 1) {
        if (object_layout.class_of(current) == .proxy) {
            return .{ .kind = .proxy, .holder = current };
        }
        var descriptor: object.PropertyDescriptor = .{};
        const found = object.get_own_property(rt, current, key, &descriptor) catch {
            rt.pending_exception = value_module.undefined_value;
            return .{ .kind = .read_only };
        };
        if (found) {
            if (object.is_data_descriptor(&descriptor)) {
                if (descriptor.fields & object.descriptor_field.writable == 0) {
                    return .{ .kind = .read_only, .holder = current };
                }
                if (is_primitive) {
                    return .{ .kind = .cannot_create, .holder = current };
                }
                if (current != receiver and !receiver_extensible(rt, receiver)) {
                    return .{ .kind = .not_extensible, .holder = current };
                }
                return .{ .kind = .read_only, .holder = current };
            }
            if (descriptor.setter == value_module.undefined_value) {
                return .{ .kind = .no_setter, .holder = current };
            }
            return .{ .kind = .read_only, .holder = current };
        }
        current = object.get_prototype_of(rt, current) catch {
            rt.pending_exception = value_module.undefined_value;
            return .{ .kind = .read_only };
        };
    }
    if (is_primitive) {
        return .{ .kind = .cannot_create };
    }
    if (!receiver_extensible(rt, receiver)) {
        return .{ .kind = .not_extensible };
    }
    return .{ .kind = .read_only };
}

//
// Whether an object that is not a proxy is extensible, which asks no trap.
//
pub fn receiver_extensible(rt: *Runtime, receiver: Value) bool {
    return object.is_extensible(rt, receiver) catch {
        rt.pending_exception = value_module.undefined_value;
        return true;
    };
}

//
// Appends `typeof value`.
//
pub fn append_typeof(rt: *Runtime, message: *MessageText, value: Value) void {
    append_string(rt, message, @import("operators.zig").type_of(rt, value));
}

//
// Throws V8's kStrictDeleteProperty for a delete in strict code that [[Delete]] refused:
// "Cannot delete property 'x' of <object>", the object, made one from a primitive, written
// as NoSideEffectsToString writes it; a proxy whose trap refused gives
// kProxyTrapReturnedFalsishFor instead.
//
pub fn throw_delete_failure(rt: *Runtime, key: Value, target: Value) Thrown {
    var message: MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    if (value_module.is_object(target) and object_layout.class_of(target) == .proxy) {
        // kProxyTrapReturnedFalsishFor, as JSProxy::DeletePropertyOrElement gives it.
        append_text(rt, &message, "'deleteProperty' on proxy: trap returned falsish for property '");
        append_key(rt, &message, key);
        append_text(rt, &message, "'");
        return throw_built(rt, .type_error, &message);
    }
    append_text(rt, &message, "Cannot delete property '");
    append_key(rt, &message, key);
    append_text(rt, &message, "' of ");
    var shown = target;
    if (!value_module.is_object(target)) {
        shown = conversions.to_object(rt, target) catch target;
    }
    append_plain_value(rt, &message, shown);
    return throw_built(rt, .type_error, &message);
}

//
// Throws V8's TypeError for reading ("read") or setting ("set") a property of undefined or null:
// "Cannot read properties of null (reading 'x')". `key` is a property key, or the value of a
// computed key not yet converted, which is never converted here, as V8 never runs code to write
// the message: it is named as NoSideEffectsToMaybeString names it, and left out, with its
// parentheses, when that gives no text.
//
pub fn throw_property_of_nullish(rt: *Runtime, target: Value, key: Value, verb: []const u8) Thrown {
    assert(std.mem.eql(u8, verb, "read") or std.mem.eql(u8, verb, "set"));
    var message: MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    append_text(rt, &message, "Cannot ");
    append_text(rt, &message, verb);
    append_text(rt, &message, " properties of ");
    append_value(rt, &message, target);
    var named: MessageText = .empty;
    const gpa = runtime_state.system_allocator(rt);
    defer named.deinit(gpa);
    // A property key, a string, a symbol or an array index, names itself the same way.
    if (inspect.append_side_effect_free_maybe_string(rt, &named, key)) {
        append_text(rt, &message, if (std.mem.eql(u8, verb, "set")) " (setting '" else " (reading '");
        append_text(rt, &message, named.items);
        append_text(rt, &message, "')");
    }
    return throw_built(rt, .type_error, &message);
}

//
// Throws V8's TypeError for calling or constructing something that cannot be: "x is not a
// function" or "x is not a constructor".
//
pub fn throw_not_callable(rt: *Runtime, callee: Value, what: []const u8) Thrown {
    var message: MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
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
    defer message.deinit(runtime_state.system_allocator(rt));
    append_text(rt, &message, prefix);
    append_text(rt, &message, name);
    append_text(rt, &message, suffix);
    return throw_built(rt, .reference_error, &message);
}

//
// Throws Node's TypeError [ERR_INVALID_ARG_TYPE] for an argument of the wrong type: "The
// "name" argument must be of type expected. Received ...", with the code as an own property and
// in the stack's first line.
//
pub fn throw_invalid_argument_type(rt: *Runtime, name: []const u8, expected: []const u8, value: Value) Thrown {
    var message: MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    append_text(rt, &message, "The \"");
    append_text(rt, &message, name);
    append_text(rt, &message, "\" argument must be of type ");
    append_text(rt, &message, expected);
    append_text(rt, &message, ". Received ");
    try append_received(rt, &message, value);

    const thrown = create_error(rt, .type_error, message.items);
    const code = string.string_from_latin1(rt, "ERR_INVALID_ARG_TYPE");
    const code_key = object.key_from_bytes(rt, "code");
    object.add_property(rt, thrown, code_key, code, value_module.undefined_value, attribute.default_data);
    var stack: MessageText = .empty;
    defer stack.deinit(runtime_state.system_allocator(rt));

    const capture = stack_capture(rt);
    if (capture != .absent) {
        append_text(rt, &stack, "TypeError [ERR_INVALID_ARG_TYPE]: ");
        append_text(rt, &stack, message.items);
        if (capture == .with_frame) {
            append_text(rt, &stack, stack_frame_line);
        }
        const stack_key = runtime_state.name_value(rt, .stack);
        _ = object.ordinary_delete(rt, thrown, stack_key);
        object.define_builtin_property(rt, thrown, stack_key, string.string_from_wtf8(rt, stack.items));
    }
    return runtime_state.throw_value(rt, thrown);
}

//
// Appends how Node's messages describe a received value: "undefined", "null", "function f",
// "an instance of C", or "type t (inspected)" cut to 25 characters.
//
pub fn append_received(rt: *Runtime, message: *MessageText, value: Value) Thrown!void {
    if (value_module.is_nullish(value)) {
        append_value(rt, message, value);
        return;
    }
    if (value_module.is_object(value)) {
        if (object.is_callable(value)) {
            const name = try object.get_named(rt, value, .name);
            if (value_module.is_string(name) and string.length_of(name) > 0) {
                append_text(rt, message, "function ");
                append_string(rt, message, name);
                return;
            }
        }
        const constructor = try object.get_named(rt, value, .constructor);
        if (value_module.is_object(constructor)) {
            const name = try object.get_named(rt, constructor, .name);
            if (value_module.is_string(name) and string.length_of(name) > 0) {
                append_text(rt, message, "an instance of ");
                append_string(rt, message, name);
                return;
            }
        }
        try inspect.inspect_without_custom(rt, message, value, 0);
        return;
    }
    var inspected: MessageText = .empty;
    const gpa = runtime_state.system_allocator(rt);
    defer inspected.deinit(gpa);

    try inspect.inspect_without_custom(rt, &inspected, value, inspect.default_depth);
    append_text(rt, message, "type ");
    append_text(rt, message, type_name_of(value));
    append_text(rt, message, " (");
    if (inspect.text_length(inspected.items) > 28) {
        append_text(rt, message, prefix_of_characters(inspected.items, 25));
        append_text(rt, message, "...");
    } else {
        append_text(rt, message, inspected.items);
    }
    append_text(rt, message, ")");
}

//
// Returns the typeof text of a primitive that is not undefined or null.
//
pub fn type_name_of(value: Value) []const u8 {
    if (value_module.is_number(value)) {
        return "number";
    }
    if (value_module.is_string(value)) {
        return "string";
    }
    if (value_module.is_symbol(value)) {
        return "symbol";
    }
    if (value_module.is_bigint(value)) {
        return "bigint";
    }
    return "boolean";
}

//
// Returns the bytes of the first `count` characters of UTF-8 text.
//
pub fn prefix_of_characters(bytes: []const u8, count: u64) []const u8 {
    var position: usize = 0;
    var characters: u64 = 0;
    while (position < bytes.len and characters < count) {
        const length = std.unicode.utf8ByteSequenceLength(bytes[position]) catch 1;
        position += @min(length, bytes.len - position);
        characters += 1;
    }
    return bytes[0..position];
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
