//
// Implements node:http and node:https in Zig, translated function by function
// from node's lib/http.js, lib/https.js and lib/internal/http/*.js: the
// Server, ServerResponse, ClientRequest, IncomingMessage, OutgoingMessage
// and Agent classes, header validation and rendering, chunked encoding,
// keep-alive and the request and get functions. The HTTP/1.1 parser and
// serializer are in node-http-core.zig, as node's are in llhttp behind
// internalBinding('http_parser'). Sockets are node:net sockets, as node's
// are: the Server class extends net.Server, the agent opens connections
// with net.createConnection, and each socket carries an HTTP holder record
// in this module's WeakMap for its parser and message queue. node:https
// gives node's surface, but TLS is not implemented yet, so its server and
// client throw ERR_NOT_IMPLEMENTED when they would start a TLS handshake,
// as docs/http.md records. docs/http.md explains the module in full.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const core = @import("node-http-core.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const node_crypto = @import("node-crypto.zig");
const node_modules = @import("node-modules.zig");
const node_net = @import("node-net.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const promise = @import("../promise.zig");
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
const false_value = value_module.false_value;
const null_value = value_module.null_value;
const true_value = value_module.true_value;
const undefined_value = value_module.undefined_value;

const make_record = node_crypto.make_record;
const field = node_crypto.field;
const set_field = node_crypto.set_field;
const field_bool = node_crypto.field_bool;
const set_field_bool = node_crypto.set_field_bool;
const field_number = node_crypto.field_number;
const set_field_number = node_crypto.set_field_number;
const field_is_text = node_crypto.field_is_text;
const property = node_crypto.property;
const set_property = node_crypto.set_property;
const call_method = node_crypto.call_method;
const call_value = node_crypto.call_value;
const is_function = node_crypto.is_function;
const make_closure = node_crypto.make_closure;
const held_of = node_crypto.held_of;
const text = node_crypto.text;
const text_bytes = node_crypto.text_bytes;
const buffer_from_bytes = node_crypto.buffer_from_bytes;
const copy_view_bytes = node_crypto.copy_view_bytes;

//
// The names node:http exports besides the default export, in the order the
// default export object holds them, as lib/http.js lists them.
//
pub const export_names = [_][]const u8{
    "_connectionListener", "METHODS",         "STATUS_CODES",
    "Agent",               "ClientRequest",   "IncomingMessage",
    "OutgoingMessage",     "Server",          "ServerResponse",
    "createServer",        "isValidHeaderName", "isValidHeaderValue",
    "validateHeaderName",  "validateHeaderValue", "get",
    "request",             "setMaxIdleHTTPParsers", "setGlobalProxyFromEnv",
    "websocketMask",       "websocketUnmask", "maxHeaderSize",
    "globalAgent",         "WebSocket",       "CloseEvent",
    "MessageEvent",
};

//
// The names node:https exports besides the default export, in the order the
// default export object holds them, as lib/https.js lists them.
//
pub const https_export_names = [_][]const u8{
    "Agent", "globalAgent", "Server", "createServer", "get", "request",
};

//
// Returns the shared state a module function was made with: its first slot
// holds the state itself, or a holder record whose state field holds it.

//
// Whether a value is an array, as Array.isArray answers.
//
pub fn is_array_value(rt: *Runtime, value: Value) bool {
    if (!value_module.is_object(value)) {
        return false;
    }
    const array_constructor = runtime_state.intrinsic(rt, .array_constructor);
    const is_array_key = define.key_of(rt, "isArray");
    const is_array = object.get_property(rt, array_constructor, is_array_key) catch {
        rt.pending_exception = undefined_value;
        return false;
    };
    const result = function.call(rt, is_array, array_constructor, &.{value}) catch {
        rt.pending_exception = undefined_value;
        return false;
    };
    return result == value_module.true_value;
}

//
// Copies the bytes of a buffer or typed array value, or an empty list when
// the value holds no bytes.
//
pub fn view_bytes(rt: *Runtime, value: Value) std.ArrayList(u8) {
    assert(value != value_module.empty_value);
    if (copy_view_bytes(rt, value)) |bytes| {
        return bytes;
    }
    return .empty;
}

//
pub fn state_of(rt: *Runtime, call: *const NativeCall) Value {
    const held = define.slots_of(call.callee)[0];
    assert(value_module.is_object(held));
    const state = object.get_property(
        rt,
        held,
        define.key_of(rt, "state"),
    ) catch unreachable;
    if (value_module.is_object(state)) {
        return state;
    }
    return held;
}

//
// Returns whether `value` is a string, as typeof checks in node's source do.
//
pub fn is_string(value: Value) bool {
    assert(value != value_module.empty_value);
    return value_module.is_string(value);
}

//
// Returns the bytes of a string value as Latin-1 where every code unit fits,
// and as UTF-8 otherwise, which is how header text and paths reach the wire.
// The caller frees the result with the system allocator.
//
pub fn string_bytes(rt: *Runtime, value: Value) Thrown!std.ArrayList(u8) {
    assert(is_string(value));
    const gpa = runtime_state.system_allocator(rt);
    var bytes: std.ArrayList(u8) = .empty;
    errdefer bytes.deinit(gpa);
    const length = string.length_of(value);
    const units = string.units_of(rt, value);
    var index: usize = 0;
    var latin1 = true;
    while (index < length) : (index += 1) {
        if (string.unit_at(units, index) > 0xff) {
            latin1 = false;
            break;
        }
    }
    if (latin1) {
        index = 0;
        while (index < length) : (index += 1) {
            const unit = string.unit_at(units, index);
            bytes.append(gpa, @intCast(unit)) catch {
                return node_crypto.out_of_memory(rt);
            };
        }
        assert(bytes.items.len == length);
        return bytes;
    }
    string.append_utf8(rt, &bytes, gpa, value, false) catch {
        return node_crypto.out_of_memory(rt);
    };
    assert(bytes.items.len >= length);
    return bytes;
}

//
// Returns the text of `value` converted as JavaScript String(value) does,
// or throws what the conversion throws.
//
pub fn to_text(rt: *Runtime, value: Value) Thrown!Value {
    assert(value != value_module.empty_value);
    const made = try conversions.to_string(rt, value);
    assert(is_string(made));
    return made;
}

//
// Returns whether `value` is truthy, as a JavaScript condition reads it.
//
pub fn truthy(value: Value) bool {
    assert(value != value_module.empty_value);
    return conversions.to_boolean(value);
}

//
// Returns property `name` of `target`, or undefined when `target` is
// undefined or null, as an optional chain read does.
//
pub fn optional_property(rt: *Runtime, target: Value, name: []const u8) Thrown!Value {
    assert(name.len > 0);
    if (value_module.is_nullish(target)) {
        return undefined_value;
    }
    return property(rt, target, name);
}

//
// Returns whether `target` holds an own property `name`.
//
pub fn has_own(rt: *Runtime, target: Value, name: []const u8) Thrown!bool {
    assert(name.len > 0);
    assert(value_module.is_object(target));
    var descriptor: object.PropertyDescriptor = undefined;
    return object.get_own_property(rt, target, define.key_of(rt, name), &descriptor);
}

//
// Deletes own property `name` of `target`, as the delete operator does for a
// configurable property.
//
pub fn delete_own(rt: *Runtime, target: Value, name: []const u8) Thrown!void {
    assert(name.len > 0);
    assert(value_module.is_object(target));
    _ = try object.delete(rt, target, define.key_of(rt, name));
}

//
// Makes an error of class `kind` with node's `code` and `message`, as node's
// internal/errors constructors make them: the code is an own enumerable
// property and the message is the error's message.
//
pub fn make_coded_error(
    rt: *Runtime,
    kind: []const u8,
    code: []const u8,
    message: []const u8,
) Thrown!Value {
    assert(kind.len > 0);
    assert(code.len > 0);
    const global = runtime_state.intrinsic(rt, .global_object);
    const constructor = try property(rt, global, kind);
    const made = try function.construct(
        rt,
        constructor,
        &.{text(rt, message)},
        constructor,
    );
    assert(value_module.is_object(made));
    node_shared.define_data(rt, made, "code", text(rt, code), attribute.default_data);
    return made;
}

//
// Throws an error of class `kind` with node's `code` and `message`.
//
pub fn throw_coded_error(
    rt: *Runtime,
    kind: []const u8,
    code: []const u8,
    message: []const u8,
) Thrown {
    assert(kind.len > 0);
    assert(code.len > 0);
    const made = try make_coded_error(rt, kind, code, message);
    assert(value_module.is_object(made));
    return runtime_state.throw_value(rt, made);
}

//
// Throws node's ERR_INVALID_ARG_TYPE for `name` through the constructor
// node:internal/errors gives, with `expected` as the type list and `value`
// as the received value, in node's argument order.
//
pub fn throw_invalid_arg_type(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    expected: Value,
    value: Value,
) Thrown {
    assert(name.len > 0);
    const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE");
    return node_shared.throw_node_error(
        rt,
        constructor,
        &.{ text(rt, name), expected, value },
    );
}

//
// Returns an array of the strings in `names`, as the type list of an
// ERR_INVALID_ARG_TYPE error holds them.
//
pub fn type_list(rt: *Runtime, names: []const []const u8) Value {
    assert(names.len > 0);
    const made = node_shared.make_array(rt);
    for (names) |name| {
        _ = node_shared.array_push(rt, made, text(rt, name)) catch unreachable;
    }
    assert(node_shared.array_length(rt, made) catch unreachable == names.len);
    return made;
}

//
// Queues `callback` with `argument_value` on the process tick queue, as
// process.nextTick(callback, argument) does in node's source.
//
pub fn next_tick(
    rt: *Runtime,
    state: Value,
    callback: Value,
    argument_value: Value,
) Thrown!void {
    assert(is_function(callback));
    const process = try node_shared.state_get(rt, state, "process");
    _ = try call_method(rt, process, "nextTick", &.{ callback, argument_value });
}

//
// Emits event `name` on `target` with `arguments`, as target.emit does, and
// returns whether a listener heard it.
//
pub fn emit(
    rt: *Runtime,
    target: Value,
    name: []const u8,
    arguments: []const Value,
) Thrown!bool {
    assert(name.len > 0);
    assert(value_module.is_object(target));
    var all: [9]Value = undefined;
    assert(arguments.len < all.len);
    all[0] = text(rt, name);
    for (arguments, 0..) |value, index| {
        all[index + 1] = value;
    }
    const heard = try call_method(rt, target, "emit", all[0 .. arguments.len + 1]);
    return truthy(heard);
}

//
// Returns how many listeners `target` holds for event `name`.
//
pub fn listener_count(rt: *Runtime, target: Value, name: []const u8) Thrown!u64 {
    assert(name.len > 0);
    const count = try call_method(rt, target, "listenerCount", &.{text(rt, name)});
    assert(value_module.is_number(count));
    const number = value_module.to_number_unchecked(count);
    if (number <= 0) {
        return 0;
    }
    return @intFromFloat(number);
}

//
// Returns the prototype object of constructor `constructor`.
//
pub fn prototype_of(rt: *Runtime, constructor: Value) Thrown!Value {
    assert(value_module.is_object(constructor));
    const prototype = try property(rt, constructor, "prototype");
    assert(value_module.is_object(prototype));
    return prototype;
}

//
// Makes a prototype object whose prototype is `parent_prototype`, as a class
// extending the parent class gives its instances.
//
pub fn make_prototype(rt: *Runtime, parent_prototype: Value) Value {
    assert(value_module.is_object(parent_prototype));
    const made = object.create_object(rt, parent_prototype);
    assert(value_module.is_object(made));
    return made;
}

//
// Defines a method on a prototype with the shared state in its first slot,
// not enumerable, as a class method is defined. Returns the function.
//
pub fn define_method(
    rt: *Runtime,
    prototype: Value,
    name: []const u8,
    comptime body: define.NativeBody,
    length: u32,
    state: Value,
) Value {
    assert(name.len > 0);
    return node_shared.define_method_on(rt, prototype, name, body, length, state, false);
}

//
// Defines an accessor on a prototype with the shared state in its slots, not
// enumerable, as a class accessor is defined.
//
pub fn define_accessor(
    rt: *Runtime,
    prototype: Value,
    name: []const u8,
    comptime getter: define.NativeBody,
    comptime setter: ?define.NativeBody,
    state: Value,
) void {
    assert(name.len > 0);
    node_shared.define_accessor_on(rt, prototype, name, getter, setter, state, false);
}

//
// Returns the holder record of instance `this` from the WeakMap in the
// shared state, or throws ERR_INVALID_THIS for `class_name`.
//
pub fn holder_of(
    rt: *Runtime,
    state: Value,
    this: Value,
    class_name: []const u8,
) Thrown!Value {
    assert(class_name.len > 0);
    if (!value_module.is_object(this)) {
        return node_shared.throw_invalid_this(rt, state, class_name);
    }
    const holders = try node_shared.state_get(rt, state, "holders");
    const holder = try node_shared.call_weak_map(rt, holders, "get", &.{this});
    if (!value_module.is_object(holder)) {
        return node_shared.throw_invalid_this(rt, state, class_name);
    }
    assert(value_module.is_object(holder));
    return holder;
}

//
// Stores `holder` as the record of instance `instance` in the WeakMap in the
// shared state, and the instance in the holder's self field.
//
pub fn hold(rt: *Runtime, state: Value, instance: Value, holder: Value) Thrown!void {
    assert(value_module.is_object(instance));
    assert(value_module.is_object(holder));
    set_field(rt, holder, "state", state);
    set_field(rt, holder, "self", instance);
    const holders = try node_shared.state_get(rt, state, "holders");
    _ = try node_shared.call_weak_map(rt, holders, "set", &.{ instance, holder });
}

//
// Returns the holder record of instance `instance`, or undefined when the
// WeakMap holds none, for the places node's code checks a socket's message.
//
pub fn holder_or_undefined(rt: *Runtime, state: Value, instance: Value) Thrown!Value {
    assert(value_module.is_object(state));
    if (!value_module.is_object(instance)) {
        return undefined_value;
    }
    const holders = try node_shared.state_get(rt, state, "holders");
    return node_shared.call_weak_map(rt, holders, "get", &.{instance});
}

//
// Returns whether `name` is a valid header name, as isValidHeaderName in
// lib/internal/http/outgoing.js: a string that is an HTTP token.
//
pub fn is_valid_header_name_value(rt: *Runtime, name: Value) bool {
    assert(name != value_module.empty_value);
    if (!is_string(name)) {
        return false;
    }
    var bytes = string_bytes(rt, name) catch {
        _ = promise.take_exception(rt);
        return false;
    };
    defer bytes.deinit(runtime_state.system_allocator(rt));
    return core.check_is_http_token(bytes.items);
}

//
// isValidHeaderName(name): whether the name is a valid HTTP token.
//
pub fn is_valid_header_name_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    assert(value_module.is_object(state));
    if (is_valid_header_name_value(rt, argument(call, 0))) {
        return true_value;
    }
    return false_value;
}

//
// Returns whether header validation is lenient for message holder `holder`,
// as isLenientHeaderValidation in lib/internal/http/outgoing.js: the
// message's httpValidation, then the server's, then insecureHTTPParser.
// The global --insecure-http-parser flag is not read, as jsn takes no such
// option, so the last step gives false.
//
pub fn is_lenient_header_validation(rt: *Runtime, holder: Value) Thrown!bool {
    assert(value_module.is_object(holder));
    const cached = field(rt, holder, "lenientCache");
    if (value_module.is_boolean(cached)) {
        return cached == true_value;
    }
    var lenient = false;
    const validation = field(rt, holder, "httpValidation");
    if (is_string(validation)) {
        lenient = !string.equals_latin1(rt, validation, "strict");
    } else {
        const server = field(rt, holder, "server");
        if (value_module.is_object(server)) {
            const server_holder = try holder_or_undefined(rt, field(rt, holder, "state"), server);
            if (value_module.is_object(server_holder)) {
                const server_validation = field(rt, server_holder, "httpValidation");
                if (is_string(server_validation)) {
                    lenient = !string.equals_latin1(rt, server_validation, "strict");
                }
            }
        }
        if (!lenient) {
            const insecure = field(rt, holder, "insecureHTTPParser");
            if (value_module.is_boolean(insecure)) {
                lenient = insecure == true_value;
            }
        }
    }
    set_field_bool(rt, holder, "lenientCache", lenient);
    return lenient;
}

//
// Throws ERR_INVALID_HTTP_TOKEN when `name` is not a valid header name, as
// validateHeaderName in lib/internal/http/outgoing.js, with `label` naming
// the argument in the message.
//
pub fn validate_header_name(
    rt: *Runtime,
    name: Value,
    label: []const u8,
) Thrown!void {
    assert(label.len > 0);
    if (is_valid_header_name_value(rt, name)) {
        return;
    }
    var message: std.ArrayList(u8) = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    const gpa = runtime_state.system_allocator(rt);
    message.appendSlice(gpa, label) catch {
        return node_crypto.out_of_memory(rt);
    };
    message.appendSlice(gpa, " must be a valid HTTP token [") catch {
        return node_crypto.out_of_memory(rt);
    };
    var bytes = try string_bytes(rt, try to_text(rt, name));
    defer bytes.deinit(gpa);
    message.append(gpa, '"') catch {
        return node_crypto.out_of_memory(rt);
    };
    message.appendSlice(gpa, bytes.items) catch {
        return node_crypto.out_of_memory(rt);
    };
    message.append(gpa, '"') catch {
        return node_crypto.out_of_memory(rt);
    };
    message.append(gpa, ']') catch {
        return node_crypto.out_of_memory(rt);
    };
    return throw_coded_error(rt, "TypeError", "ERR_INVALID_HTTP_TOKEN", message.items);
}

//
// validateHeaderName(name): throws when the name is not a valid HTTP token.
// Its length is 0, as node's assignFunctionName gives it.
//
pub fn validate_header_name_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    assert(value_module.is_object(state));
    try validate_header_name(rt, argument(call, 0), "Header name");
    return undefined_value;
}

//
// Returns whether `value` holds a character a header value must not hold, as
// checkInvalidHeaderChar in lib/internal/http/common.js, converting the
// value to text first as the regular expression test in node's source does.
//
pub fn check_invalid_header_char(
    rt: *Runtime,
    value: Value,
    lenient: bool,
) Thrown!bool {
    assert(value != value_module.empty_value);
    const made = try to_text(rt, value);
    var bytes = try string_bytes(rt, made);
    defer bytes.deinit(runtime_state.system_allocator(rt));
    const wide = string.length_of(made) != bytes.items.len and
        !core.check_invalid_header_char(bytes.items, lenient);
    if (wide) {
        return true;
    }
    return core.check_invalid_header_char(bytes.items, lenient);
}

//
// Throws as validateHeaderValue in lib/internal/http/outgoing.js:
// ERR_HTTP_INVALID_HEADER_VALUE for undefined, ERR_INVALID_CHAR for a value
// with a character a header value must not hold.
//
pub fn validate_header_value(
    rt: *Runtime,
    name: Value,
    value: Value,
    lenient: bool,
) Thrown!void {
    assert(name != value_module.empty_value);
    if (value == undefined_value) {
        var message: std.ArrayList(u8) = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        const gpa = runtime_state.system_allocator(rt);
        message.appendSlice(gpa, "Invalid value \"undefined\" for header \"") catch {
            return node_crypto.out_of_memory(rt);
        };
        if (is_string(name)) {
            var bytes = try string_bytes(rt, name);
            defer bytes.deinit(gpa);
            message.appendSlice(gpa, bytes.items) catch {
                return node_crypto.out_of_memory(rt);
            };
        }
        message.append(gpa, '"') catch {
            return node_crypto.out_of_memory(rt);
        };
        return throw_coded_error(
            rt,
            "TypeError",
            "ERR_HTTP_INVALID_HEADER_VALUE",
            message.items,
        );
    }
    if (try check_invalid_header_char(rt, value, lenient)) {
        var message: std.ArrayList(u8) = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        const gpa = runtime_state.system_allocator(rt);
        message.appendSlice(gpa, "Invalid character in header content [") catch {
            return node_crypto.out_of_memory(rt);
        };
        if (is_string(name)) {
            var bytes = try string_bytes(rt, name);
            defer bytes.deinit(gpa);
            message.append(gpa, '"') catch {
                return node_crypto.out_of_memory(rt);
            };
            message.appendSlice(gpa, bytes.items) catch {
                return node_crypto.out_of_memory(rt);
            };
            message.append(gpa, '"') catch {
                return node_crypto.out_of_memory(rt);
            };
        }
        message.append(gpa, ']') catch {
            return node_crypto.out_of_memory(rt);
        };
        return throw_coded_error(rt, "TypeError", "ERR_INVALID_CHAR", message.items);
    }
}

//
// validateHeaderValue(name, value): throws when the value is not a valid
// header value. Its length is 0, as node's assignFunctionName gives it.
//
pub fn validate_header_value_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    assert(value_module.is_object(state));
    try validate_header_value(rt, argument(call, 0), argument(call, 1), false);
    return undefined_value;
}

//
// isValidHeaderValue(value[, options]): whether the value is a valid header
// value, with options.httpValidation 'relaxed' giving the lenient rules, as
// lib/internal/http/outgoing.js reads them.
//
pub fn is_valid_header_value_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    assert(value_module.is_object(state));
    var lenient = false;
    const options = argument(call, 1);
    if (options != undefined_value) {
        const validate_object = try node_shared.state_get(rt, state, "validateObject");
        _ = try call_value(rt, validate_object, undefined_value, &.{
            options,
            text(rt, "options"),
        });
        const validation = try property(rt, options, "httpValidation");
        if (is_string(validation) and string.equals_latin1(rt, validation, "relaxed")) {
            lenient = true;
        } else if (validation != undefined_value and
            !(is_string(validation) and string.equals_latin1(rt, validation, "strict")))
        {
            const validate_one_of = try node_shared.state_get(rt, state, "validateOneOf");
            const allowed = type_list(rt, &.{ "strict", "relaxed" });
            _ = try call_value(rt, validate_one_of, undefined_value, &.{
                validation,
                text(rt, "options.httpValidation"),
                allowed,
            });
        }
    }
    const value = argument(call, 0);
    if (value == undefined_value or value_module.is_symbol(value)) {
        return false_value;
    }
    if (try check_invalid_header_char(rt, value, lenient)) {
        return false_value;
    }
    return true_value;
}

//
// Makes the holder record of an outgoing message with node's fields at their
// starting values, as the OutgoingMessage constructor in
// lib/internal/http/outgoing.js sets them.
//
pub fn make_outgoing_holder(rt: *Runtime, state: Value, options: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const holder = make_record(rt);
    set_field(rt, holder, "kind", text(rt, "outgoing"));
    set_field(rt, holder, "socket", null_value);
    set_field(rt, holder, "outputData", node_shared.make_array(rt));
    set_field_number(rt, holder, "outputSize", 0);
    set_field_bool(rt, holder, "writable", true);
    set_field_bool(rt, holder, "destroyed", false);
    set_field_bool(rt, holder, "last", false);
    set_field_bool(rt, holder, "chunkedEncoding", false);
    set_field_bool(rt, holder, "shouldKeepAlive", true);
    set_field_bool(rt, holder, "maxRequestsOnConnectionReached", false);
    set_field_bool(rt, holder, "defaultKeepAlive", true);
    set_field_bool(rt, holder, "useChunkedEncodingByDefault", true);
    set_field_bool(rt, holder, "sendDate", false);
    set_field_bool(rt, holder, "removedConnection", false);
    set_field_bool(rt, holder, "removedContLen", false);
    set_field_bool(rt, holder, "removedTE", false);
    set_field_bool(rt, holder, "strictContentLength", false);
    set_field_number(rt, holder, "bytesWritten", 0);
    set_field(rt, holder, "contentLength", null_value);
    set_field_bool(rt, holder, "hasBody", true);
    set_field(rt, holder, "trailer", text(rt, ""));
    set_field_bool(rt, holder, "needDrain", false);
    set_field_bool(rt, holder, "finished", false);
    set_field_bool(rt, holder, "headerSent", false);
    set_field_number(rt, holder, "corked", 0);
    set_field(rt, holder, "chunkedBuffer", node_shared.make_array(rt));
    set_field_number(rt, holder, "chunkedLength", 0);
    set_field_bool(rt, holder, "closed", false);
    set_field(rt, holder, "header", null_value);
    set_field(rt, holder, "outHeaders", null_value);
    set_field_number(rt, holder, "keepAliveTimeout", 0);
    set_field_number(rt, holder, "maxRequestsPerSocket", 0);
    set_field(rt, holder, "errored", null_value);
    set_field_bool(rt, holder, "writableFinished", false);
    set_field(rt, holder, "endCallbacks", null_value);
    set_field(rt, holder, "flushError", null_value);
    set_field(rt, holder, "uniqueHeaders", null_value);
    set_field(rt, holder, "agent", undefined_value);
    set_field(rt, holder, "req", undefined_value);
    set_field(rt, holder, "server", undefined_value);
    set_field(rt, holder, "httpValidation", undefined_value);
    set_field(rt, holder, "insecureHTTPParser", undefined_value);
    set_field(rt, holder, "lenientCache", null_value);
    var high_water: f64 = 65536;
    var reject_writes = false;
    if (value_module.is_object(options)) {
        const given = try property(rt, options, "highWaterMark");
        if (value_module.is_number(given)) {
            high_water = value_module.to_number_unchecked(given);
        }
        const reject = try property(rt, options, "rejectNonStandardBodyWrites");
        if (reject != undefined_value) {
            reject_writes = truthy(reject);
        }
    }
    set_field_number(rt, holder, "highWaterMark", high_water);
    set_field_bool(rt, holder, "rejectNonStandardBodyWrites", reject_writes);
    assert(field_bool(rt, holder, "writable"));
    return holder;
}

//
// Puts node's own properties on an outgoing message instance in node's
// order, reading their starting values from the holder, and keeps the
// holder's fields and the properties in step through sync_outgoing.
//
pub fn define_outgoing_properties(rt: *Runtime, instance: Value, holder: Value) Thrown!void {
    assert(value_module.is_object(instance));
    assert(value_module.is_object(holder));
    try set_property(rt, instance, "outputData", field(rt, holder, "outputData"));
    try set_property(rt, instance, "outputSize", value_module.from_number(0));
    try set_property(rt, instance, "writable", true_value);
    try set_property(rt, instance, "destroyed", false_value);
    try set_property(rt, instance, "_last", false_value);
    try set_property(rt, instance, "chunkedEncoding", false_value);
    try set_property(rt, instance, "shouldKeepAlive", true_value);
    try set_property(rt, instance, "maxRequestsOnConnectionReached", false_value);
    try set_property(rt, instance, "_defaultKeepAlive", true_value);
    try set_property(rt, instance, "useChunkedEncodingByDefault", true_value);
    try set_property(rt, instance, "sendDate", false_value);
    try set_property(rt, instance, "_removedConnection", false_value);
    try set_property(rt, instance, "_removedContLen", false_value);
    try set_property(rt, instance, "_removedTE", false_value);
    try set_property(rt, instance, "strictContentLength", false_value);
    try set_property(rt, instance, "_contentLength", null_value);
    try set_property(rt, instance, "_hasBody", true_value);
    try set_property(rt, instance, "_trailer", text(rt, ""));
    try set_property(rt, instance, "finished", false_value);
    try set_property(rt, instance, "_headerSent", false_value);
    try set_property(rt, instance, "_closed", false_value);
    try set_property(rt, instance, "_header", null_value);
    try set_property(rt, instance, "_keepAliveTimeout", value_module.from_number(0));
    const nop = make_closure(rt, nop_body, "", 0, holder);
    try set_property(rt, instance, "_onPendingData", nop);
    set_field(rt, holder, "onPendingData", nop);
}

//
// The empty function node's outgoing messages hold for _onPendingData until
// a server gives them one.
//
pub fn nop_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    _ = call;
    return undefined_value;
}

//
// Copies the holder's outgoing fields onto the instance's own properties,
// so a program reading res.finished or req._header sees node's values.
//
pub fn sync_outgoing(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    const instance = field(rt, holder, "self");
    if (!value_module.is_object(instance)) {
        return;
    }
    try set_property(rt, instance, "outputSize", value_module.from_number(
        field_number(rt, holder, "outputSize"),
    ));
    try set_property(rt, instance, "writable", bool_value(field_bool(rt, holder, "writable")));
    try set_property(rt, instance, "destroyed", bool_value(field_bool(rt, holder, "destroyed")));
    try set_property(rt, instance, "_last", bool_value(field_bool(rt, holder, "last")));
    try set_property(rt, instance, "chunkedEncoding", bool_value(
        field_bool(rt, holder, "chunkedEncoding"),
    ));
    try set_property(rt, instance, "shouldKeepAlive", bool_value(
        field_bool(rt, holder, "shouldKeepAlive"),
    ));
    try set_property(rt, instance, "maxRequestsOnConnectionReached", bool_value(
        field_bool(rt, holder, "maxRequestsOnConnectionReached"),
    ));
    try set_property(rt, instance, "_defaultKeepAlive", bool_value(
        field_bool(rt, holder, "defaultKeepAlive"),
    ));
    try set_property(rt, instance, "useChunkedEncodingByDefault", bool_value(
        field_bool(rt, holder, "useChunkedEncodingByDefault"),
    ));
    try set_property(rt, instance, "sendDate", bool_value(field_bool(rt, holder, "sendDate")));
    try set_property(rt, instance, "_removedConnection", bool_value(
        field_bool(rt, holder, "removedConnection"),
    ));
    try set_property(rt, instance, "_removedContLen", bool_value(
        field_bool(rt, holder, "removedContLen"),
    ));
    try set_property(rt, instance, "_removedTE", bool_value(
        field_bool(rt, holder, "removedTE"),
    ));
    try set_property(rt, instance, "strictContentLength", bool_value(
        field_bool(rt, holder, "strictContentLength"),
    ));
    try set_property(rt, instance, "_contentLength", field(rt, holder, "contentLength"));
    try set_property(rt, instance, "_hasBody", bool_value(field_bool(rt, holder, "hasBody")));
    try set_property(rt, instance, "_trailer", field(rt, holder, "trailer"));
    try set_property(rt, instance, "finished", bool_value(field_bool(rt, holder, "finished")));
    try set_property(rt, instance, "_headerSent", bool_value(
        field_bool(rt, holder, "headerSent"),
    ));
    try set_property(rt, instance, "_closed", bool_value(field_bool(rt, holder, "closed")));
    try set_property(rt, instance, "_header", field(rt, holder, "header"));
    try set_property(rt, instance, "_keepAliveTimeout", value_module.from_number(
        field_number(rt, holder, "keepAliveTimeout"),
    ));
}

//
// Returns the boolean value of `value`.
//
pub fn bool_value(value: bool) Value {
    if (value) {
        return true_value;
    }
    return false_value;
}

//
// Reads the instance's own outgoing properties back into the holder, so a
// program that set res.shouldKeepAlive or req._hasBody changes what the
// message does, as node's fields are the properties themselves.
//
pub fn read_outgoing(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    const instance = field(rt, holder, "self");
    if (!value_module.is_object(instance)) {
        return;
    }
    set_field_bool(rt, holder, "shouldKeepAlive", truthy(
        try property(rt, instance, "shouldKeepAlive"),
    ));
    set_field_bool(rt, holder, "sendDate", truthy(try property(rt, instance, "sendDate")));
    set_field_bool(rt, holder, "useChunkedEncodingByDefault", truthy(
        try property(rt, instance, "useChunkedEncodingByDefault"),
    ));
    set_field_bool(rt, holder, "strictContentLength", truthy(
        try property(rt, instance, "strictContentLength"),
    ));
    const length = try property(rt, instance, "_contentLength");
    if (value_module.is_number(length) or length == null_value) {
        set_field(rt, holder, "contentLength", length);
    }
    const status_code = try property(rt, instance, "statusCode");
    if (value_module.is_number(status_code)) {
        set_field_number(rt, holder, "statusCode", value_module.to_number_unchecked(status_code));
    }
    const status_message = try property(rt, instance, "statusMessage");
    if (status_message != undefined_value) {
        set_field(rt, holder, "statusMessage", status_message);
    }
}

//
// Makes an outgoing message instance of class `class_name`: a Stream
// instance with the class prototype and node's own properties, holding
// `holder` in the WeakMap.
//
pub fn make_outgoing_instance(
    rt: *Runtime,
    state: Value,
    class_name: []const u8,
    holder: Value,
) Thrown!Value {
    assert(class_name.len > 0);
    const stream_class = try node_shared.state_get(rt, state, "Stream");
    const instance = try function.construct(rt, stream_class, &.{}, stream_class);
    const constructor = try node_shared.state_get(rt, state, class_name);
    const prototype = try prototype_of(rt, constructor);
    _ = object.set_prototype_of(rt, instance, prototype) catch {
        _ = promise.take_exception(rt);
    };
    try hold(rt, state, instance, holder);
    try define_outgoing_properties(rt, instance, holder);
    assert(value_module.is_object(instance));
    return instance;
}

//
// OutgoingMessage(options): a Stream with node's outgoing fields. Called
// with or without new, as node's function constructor allows.
//
pub fn outgoing_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    assert(value_module.is_object(state));
    const holder = try make_outgoing_holder(rt, state, argument(call, 0));
    return make_outgoing_instance(rt, state, "OutgoingMessage", holder);
}

//
// Returns the lower-case form of header name text, as node's store keeps
// names by their lower-case form.
//
pub fn lower_text(rt: *Runtime, name: Value) Thrown!Value {
    assert(is_string(name));
    var bytes = try string_bytes(rt, name);
    defer bytes.deinit(runtime_state.system_allocator(rt));
    for (bytes.items) |*byte| {
        byte.* = core.ascii_lower_byte(byte.*);
    }
    if (bytes.items.len == 0) {
        return text(rt, bytes.items);
    }
    return define.key_of(rt, bytes.items);
}

//
// Returns the headers record of holder `holder`, making it when the message
// has none yet, as node's _outHeaders is made on first use. The record maps
// a lower-case name to a two-element array of the name as given and the
// value.
//
pub fn out_headers(rt: *Runtime, holder: Value) Value {
    assert(value_module.is_object(holder));
    const existing = field(rt, holder, "outHeaders");
    if (value_module.is_object(existing)) {
        return existing;
    }
    const made = object.create_object(rt, null_value);
    set_field(rt, holder, "outHeaders", made);
    assert(value_module.is_object(made));
    return made;
}

//
// Returns the stored [name, value] pair for lower-case name `lower` of
// holder `holder`, or undefined when none is stored.
//
pub fn stored_header(rt: *Runtime, holder: Value, lower: Value) Thrown!Value {
    assert(is_string(lower));
    const headers = field(rt, holder, "outHeaders");
    if (!value_module.is_object(headers)) {
        return undefined_value;
    }
    return object.get_property(rt, headers, lower);
}

//
// Stores `value` under header `name` in holder `holder`, keeping the name as
// given for rendering, as node's _outHeaders assignment does.
//
pub fn store_header(rt: *Runtime, holder: Value, name: Value, value: Value) Thrown!void {
    assert(is_string(name));
    const headers = out_headers(rt, holder);
    const lower = try lower_text(rt, name);
    const pair = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, pair, name);
    _ = try node_shared.array_push(rt, pair, value);
    try object.set_property(rt, headers, lower, pair);
}

//
// Removes the header stored under lower-case name `lower` from holder
// `holder`, as node's delete of the _outHeaders entry does.
//
pub fn remove_stored_header(rt: *Runtime, holder: Value, lower: Value) Thrown!void {
    assert(is_string(lower));
    const headers = field(rt, holder, "outHeaders");
    if (!value_module.is_object(headers)) {
        return;
    }
    _ = try object.delete(rt, headers, lower);
}

//
// Throws ERR_HTTP_HEADERS_SENT when the header of holder `holder` was
// already sent, as node's setHeader and its neighbours check first.
//
pub fn check_headers_not_sent(rt: *Runtime, holder: Value, action: []const u8) Thrown!void {
    assert(action.len > 0);
    if (field(rt, holder, "header") == null_value) {
        return;
    }
    var message: std.ArrayList(u8) = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    const gpa = runtime_state.system_allocator(rt);
    message.appendSlice(gpa, "Cannot ") catch {
        return node_crypto.out_of_memory(rt);
    };
    message.appendSlice(gpa, action) catch {
        return node_crypto.out_of_memory(rt);
    };
    message.appendSlice(gpa, " headers after they are sent to the client") catch {
        return node_crypto.out_of_memory(rt);
    };
    return throw_coded_error(rt, "Error", "ERR_HTTP_HEADERS_SENT", message.items);
}

//
// setHeader(name, value): validates and stores a header, as
// OutgoingMessage.prototype.setHeader in lib/internal/http/outgoing.js,
// including the uniqueHeaders rule and the special names that clear the
// removed flags. Returns the message.
//
pub fn set_header_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of(rt, state, call.this, "OutgoingMessage");
    try check_headers_not_sent(rt, holder, "set");
    const name = argument(call, 0);
    const value = argument(call, 1);
    try validate_header_name(rt, name, "Header name");
    const lenient = try is_lenient_header_validation(rt, holder);
    try validate_header_value(rt, name, value, lenient);
    try store_header(rt, holder, name, value);
    return call.this;
}

//
// Returns whether two strings hold the same code units.
//
pub fn strings_equal(rt: *Runtime, left: Value, right: Value) bool {
    assert(is_string(left));
    assert(is_string(right));
    if (string.length_of(left) != string.length_of(right)) {
        return false;
    }
    const left_units = string.units_of(rt, left);
    const right_units = string.units_of(rt, right);
    var index: usize = 0;
    while (index < string.length_of(left)) : (index += 1) {
        if (string.unit_at(left_units, index) != string.unit_at(right_units, index)) {
            return false;
        }
    }
    return true;
}

//
// Notes a stored or removed special header in holder `holder`, as node's
// setHeader and removeHeader clear and set the _removed flags.
//
pub fn note_special_header(
    rt: *Runtime,
    holder: Value,
    lower: Value,
    removed: bool,
) Thrown!void {
    assert(is_string(lower));
    if (string.equals_latin1(rt, lower, "connection")) {
        set_field_bool(rt, holder, "removedConnection", removed);
    } else if (string.equals_latin1(rt, lower, "content-length")) {
        set_field_bool(rt, holder, "removedContLen", removed);
    } else if (string.equals_latin1(rt, lower, "transfer-encoding")) {
        set_field_bool(rt, holder, "removedTE", removed);
    }
    try sync_outgoing(rt, holder);
}

//
// setHeaders(headers): sets each header from a Headers instance, a Map, an
// array of pairs or a plain object, as OutgoingMessage.prototype.setHeaders
// in lib/internal/http/outgoing.js. Returns the message.
//
pub fn set_headers_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of(rt, state, call.this, "OutgoingMessage");
    try check_headers_not_sent(rt, holder, "set");
    const headers = argument(call, 0);
    var usable = false;
    if (value_module.is_object(headers) and !is_array_value(rt, headers)) {
        const keys_function = try property(rt, headers, "keys");
        const get_function = try property(rt, headers, "get");
        usable = is_function(keys_function) and is_function(get_function);
    }
    if (!usable) {
        return throw_invalid_arg_type(
            rt,
            state,
            "headers",
            type_list(rt, &.{ "Headers", "Map" }),
            headers,
        );
    }
    const symbol = runtime_state.well_known_symbol(rt, .iterator);
    const iterator_function = try object.get_property(rt, headers, symbol);
    const iterator = try call_value(rt, iterator_function, headers, &.{});
    var cookies: Value = null_value;
    while (true) {
        const step = try call_method(rt, iterator, "next", &.{});
        if (truthy(try property(rt, step, "done"))) {
            break;
        }
        const pair = try property(rt, step, "value");
        const name = try node_shared.array_at(rt, pair, 0);
        const value = try node_shared.array_at(rt, pair, 1);
        if (is_string(name) and string.equals_latin1(rt, name, "set-cookie")) {
            if (cookies == null_value) {
                cookies = node_shared.make_array(rt);
            }
            if (is_array_value(rt, value)) {
                const count = try node_shared.array_length(rt, value);
                var index: u64 = 0;
                while (index < count) : (index += 1) {
                    _ = try node_shared.array_push(
                        rt,
                        cookies,
                        try node_shared.array_at(rt, value, index),
                    );
                }
            } else {
                _ = try node_shared.array_push(rt, cookies, value);
            }
            continue;
        }
        _ = try call_method(rt, call.this, "setHeader", &.{ name, value });
    }
    if (cookies != null_value) {
        _ = try call_method(rt, call.this, "setHeader", &.{ text(rt, "set-cookie"), cookies });
    }
    return call.this;
}

//
// Returns whether `value` is a Map instance, as node's isMap check reads it.
//
pub fn is_map_instance(rt: *Runtime, value: Value) Thrown!bool {
    assert(value != value_module.empty_value);
    if (!value_module.is_object(value)) {
        return false;
    }
    const global = runtime_state.intrinsic(rt, .global_object);
    const map_class = try property(rt, global, "Map");
    const prototype = try prototype_of(rt, map_class);
    var current = try object.get_prototype_of(rt, value);
    while (value_module.is_object(current)) {
        if (current == prototype) {
            return true;
        }
        current = try object.get_prototype_of(rt, current);
    }
    return false;
}

//
// Sets headers from an entries iterator of [name, value] pairs, as node's
// setHeaders does for Headers and Map inputs.
//
pub fn set_headers_from_iterator(
    rt: *Runtime,
    state: Value,
    message: Value,
    iterator: Value,
) Thrown!void {
    assert(value_module.is_object(state));
    while (true) {
        const step = try call_method(rt, iterator, "next", &.{});
        if (truthy(try property(rt, step, "done"))) {
            break;
        }
        const pair = try property(rt, step, "value");
        const name = try node_shared.array_at(rt, pair, 0);
        const value = try node_shared.array_at(rt, pair, 1);
        _ = try call_method(rt, message, "setHeader", &.{ name, value });
    }
}

//
// Returns Object.keys(target) as an array.
//
pub fn object_keys(rt: *Runtime, target: Value) Thrown!Value {
    assert(value_module.is_object(target));
    const global = runtime_state.intrinsic(rt, .global_object);
    const object_class = try property(rt, global, "Object");
    const keys = try call_method(rt, object_class, "keys", &.{target});
    assert(is_array_value(rt, keys));
    return keys;
}

//
// appendHeader(name, value): appends to a header, making its value an array
// when it was not, as OutgoingMessage.prototype.appendHeader. Returns the
// message.
//
pub fn append_header_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of(rt, state, call.this, "OutgoingMessage");
    try check_headers_not_sent(rt, holder, "append headers");
    const name = argument(call, 0);
    const value = argument(call, 1);
    try validate_header_name(rt, name, "Header name");
    const lenient = try is_lenient_header_validation(rt, holder);
    try validate_header_value(rt, name, value, lenient);
    const lower = try lower_text(rt, name);
    const existing = try stored_header(rt, holder, lower);
    if (!is_array_value(rt, existing)) {
        _ = try call_method(rt, call.this, "setHeader", &.{ name, value });
        return call.this;
    }
    const existing_value = try node_shared.array_at(rt, existing, 1);
    if (is_array_value(rt, existing_value)) {
        if (is_array_value(rt, value)) {
            const count = try node_shared.array_length(rt, value);
            var index: u64 = 0;
            while (index < count) : (index += 1) {
                _ = try call_method(rt, existing_value, "push", &.{
                    try node_shared.array_at(rt, value, index),
                });
            }
        } else {
            _ = try call_method(rt, existing_value, "push", &.{value});
        }
    } else {
        const made = node_shared.make_array(rt);
        _ = try node_shared.array_push(rt, made, existing_value);
        _ = try node_shared.array_push(rt, made, value);
        const existing_name = try node_shared.array_at(rt, existing, 0);
        try store_header(rt, holder, existing_name, made);
    }
    return call.this;
}

//
// getHeader(name): the stored value, or undefined, as
// OutgoingMessage.prototype.getHeader.
//
pub fn get_header_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of(rt, state, call.this, "OutgoingMessage");
    const name = argument(call, 0);
    try validate_string(rt, state, name, "name");
    const lower = try lower_text(rt, name);
    const existing = try stored_header(rt, holder, lower);
    if (!is_array_value(rt, existing)) {
        return undefined_value;
    }
    return node_shared.array_at(rt, existing, 1);
}

//
// getHeaderNames(): the lower-case names of stored headers, as
// OutgoingMessage.prototype.getHeaderNames.
//
pub fn get_header_names_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of(rt, state, call.this, "OutgoingMessage");
    const headers = field(rt, holder, "outHeaders");
    if (!value_module.is_object(headers)) {
        return node_shared.make_array(rt);
    }
    return object_keys(rt, headers);
}

//
// getRawHeaderNames(): the names of stored headers as given, as
// OutgoingMessage.prototype.getRawHeaderNames.
//
pub fn get_raw_header_names_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of(rt, state, call.this, "OutgoingMessage");
    const made = node_shared.make_array(rt);
    const headers = field(rt, holder, "outHeaders");
    if (!value_module.is_object(headers)) {
        return made;
    }
    const keys = try object_keys(rt, headers);
    const count = try node_shared.array_length(rt, keys);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const key = try node_shared.array_at(rt, keys, index);
        const pair = try object.get_property(rt, headers, key);
        _ = try node_shared.array_push(rt, made, try node_shared.array_at(rt, pair, 0));
    }
    return made;
}

//
// getHeaders(): a null-prototype object of lower-case names to values, as
// OutgoingMessage.prototype.getHeaders.
//
pub fn get_headers_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of(rt, state, call.this, "OutgoingMessage");
    const made = object.create_object(rt, null_value);
    const headers = field(rt, holder, "outHeaders");
    if (!value_module.is_object(headers)) {
        return made;
    }
    const keys = try object_keys(rt, headers);
    const count = try node_shared.array_length(rt, keys);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const key = try node_shared.array_at(rt, keys, index);
        const pair = try object.get_property(rt, headers, key);
        const value = try node_shared.array_at(rt, pair, 1);
        try object.set_property(rt, made, key, value);
    }
    return made;
}

//
// hasHeader(name): whether a header is stored under the name, as
// OutgoingMessage.prototype.hasHeader.
//
pub fn has_header_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of(rt, state, call.this, "OutgoingMessage");
    const name = argument(call, 0);
    try validate_string(rt, state, name, "name");
    const lower = try lower_text(rt, name);
    const existing = try stored_header(rt, holder, lower);
    if (is_array_value(rt, existing)) {
        return true_value;
    }
    return false_value;
}

//
// removeHeader(name): removes a stored header and notes the special names,
// as OutgoingMessage.prototype.removeHeader. Returns the message.
//
pub fn remove_header_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of(rt, state, call.this, "OutgoingMessage");
    const name = argument(call, 0);
    try validate_string(rt, state, name, "name");
    try check_headers_not_sent(rt, holder, "remove");
    const lower = try lower_text(rt, name);
    if (string.equals_latin1(rt, lower, "date")) {
        set_field_bool(rt, holder, "sendDate", false);
    } else {
        try note_special_header(rt, holder, lower, true);
    }
    try remove_stored_header(rt, holder, lower);
    try sync_outgoing(rt, holder);
    return undefined_value;
}

//
// Validates that `value` is a string through node's validateString, naming
// the argument `name`.
//
pub fn validate_string(
    rt: *Runtime,
    state: Value,
    value: Value,
    name: []const u8,
) Thrown!void {
    assert(name.len > 0);
    const validate = try node_shared.state_get(rt, state, "validateString");
    _ = try call_value(rt, validate, undefined_value, &.{ value, text(rt, name) });
}

//
// Returns the byte length of chunk `chunk` with `encoding`, as
// Buffer.byteLength or the view's byteLength gives it.
//
pub fn chunk_byte_length(
    rt: *Runtime,
    state: Value,
    chunk: Value,
    encoding: Value,
) Thrown!f64 {
    assert(chunk != value_module.empty_value);
    if (is_string(chunk)) {
        const buffer_class = try node_shared.state_get(rt, state, "Buffer");
        const made = try call_method(rt, buffer_class, "byteLength", &.{ chunk, encoding });
        assert(value_module.is_number(made));
        return value_module.to_number_unchecked(made);
    }
    const length = try property(rt, chunk, "byteLength");
    assert(value_module.is_number(length));
    return value_module.to_number_unchecked(length);
}

//
// Returns whether `value` is a Uint8Array or Buffer view, as node's
// isUint8Array check reads it.
//
pub fn is_uint8_array(rt: *Runtime, value: Value) Thrown!bool {
    assert(value != value_module.empty_value);
    if (!value_module.is_object(value)) {
        return false;
    }
    const global = runtime_state.intrinsic(rt, .global_object);
    const array_class = try property(rt, global, "Uint8Array");
    const prototype = try prototype_of(rt, array_class);
    var current = try object.get_prototype_of(rt, value);
    while (value_module.is_object(current)) {
        if (current == prototype) {
            return true;
        }
        current = try object.get_prototype_of(rt, current);
    }
    return false;
}

//
// Converts chunk `chunk` with `encoding` to bytes for the socket, as a
// socket write of a string or view does. The caller frees the list.
//
pub fn chunk_bytes(
    rt: *Runtime,
    state: Value,
    chunk: Value,
    encoding: Value,
) Thrown!std.ArrayList(u8) {
    assert(chunk != value_module.empty_value);
    if (is_string(chunk)) {
        const buffer_class = try node_shared.state_get(rt, state, "Buffer");
        const made = try call_method(rt, buffer_class, "from", &.{ chunk, encoding });
        return view_bytes(rt, made);
    }
    return view_bytes(rt, chunk);
}

//
// Queues output entry {data, encoding, callback} on holder `holder`, as
// node's outputData push does, and calls _onPendingData with its length.
//
pub fn queue_output(
    rt: *Runtime,
    holder: Value,
    data: Value,
    encoding: Value,
    callback: Value,
    length: f64,
) Thrown!void {
    assert(value_module.is_object(holder));
    const entry = make_record(rt);
    set_field(rt, entry, "data", data);
    set_field(rt, entry, "encoding", encoding);
    set_field(rt, entry, "callback", callback);
    const output = field(rt, holder, "outputData");
    _ = try node_shared.array_push(rt, output, entry);
    const size = field_number(rt, holder, "outputSize") + length;
    set_field_number(rt, holder, "outputSize", size);
    const on_pending = field(rt, holder, "onPendingData");
    if (is_function(on_pending)) {
        _ = try call_value(rt, on_pending, field(rt, holder, "self"), &.{
            value_module.from_number(length),
        });
    }
    try sync_outgoing(rt, holder);
}

//
// Writes data to the socket or queues it, as _writeRaw in
// lib/internal/http/outgoing.js does. Returns whether more may be written
// without waiting.
//
pub fn write_raw(
    rt: *Runtime,
    state: Value,
    holder: Value,
    data: Value,
    encoding: Value,
    callback: Value,
) Thrown!bool {
    assert(value_module.is_object(holder));
    const socket = field(rt, holder, "socket");
    if (value_module.is_object(socket)) {
        const socket_holder = try holder_or_undefined(rt, state, socket);
        if (value_module.is_object(socket_holder) and
            field_bool(rt, socket_holder, "destroyed"))
        {
            return false;
        }
    }
    var callback_value = callback;
    var encoding_value = encoding;
    if (is_function(encoding_value)) {
        callback_value = encoding_value;
        encoding_value = null_value;
    }
    if (value_module.is_object(socket)) {
        const socket_holder = try holder_or_undefined(rt, state, socket);
        const is_current = value_module.is_object(socket_holder) and
            field(rt, socket_holder, "httpMessage") == field(rt, holder, "self");
        const writable = truthy(try property(rt, socket, "writable"));
        if (is_current and writable) {
            const output = field(rt, holder, "outputData");
            if (try node_shared.array_length(rt, output) > 0) {
                _ = try flush_output(rt, state, holder, socket);
            }
            return socket_write(rt, state, socket, data, encoding_value, callback_value);
        }
    }
    const length = try data_length(rt, state, data, encoding_value);
    try queue_output(rt, holder, data, encoding_value, callback_value, length);
    return field_number(rt, holder, "outputSize") <
        field_number(rt, holder, "highWaterMark");
}

//
// Returns the length node counts for `data`: a string's code units, a view's
// byte length, as data.length in _writeRaw reads it.
//
pub fn data_length(
    rt: *Runtime,
    state: Value,
    data: Value,
    encoding: Value,
) Thrown!f64 {
    assert(data != value_module.empty_value);
    _ = state;
    _ = encoding;
    if (is_string(data)) {
        return @floatFromInt(string.length_of(data));
    }
    if (value_module.is_object(data)) {
        const length = try property(rt, data, "length");
        if (value_module.is_number(length)) {
            return value_module.to_number_unchecked(length);
        }
    }
    return 0;
}

//
// Sends data with the header block in front when it has not gone yet, as
// _send in lib/internal/http/outgoing.js does.
//
pub fn send_data(
    rt: *Runtime,
    state: Value,
    holder: Value,
    data: Value,
    encoding: Value,
    callback: Value,
) Thrown!void {
    assert(value_module.is_object(holder));
    var data_value = data;
    if (!field_bool(rt, holder, "headerSent") and
        field(rt, holder, "header") != null_value)
    {
        const header = field(rt, holder, "header");
        const encoding_ok = encoding == undefined_value or encoding == null_value or
            (is_string(encoding) and
                (string.equals_latin1(rt, encoding, "utf8") or
                    string.equals_latin1(rt, encoding, "latin1")));
        if (is_string(data_value) and encoding_ok) {
            var bytes: std.ArrayList(u8) = .empty;
            defer bytes.deinit(runtime_state.system_allocator(rt));
            const gpa = runtime_state.system_allocator(rt);
            var header_bytes = try string_bytes(rt, header);
            defer header_bytes.deinit(gpa);
            bytes.appendSlice(gpa, header_bytes.items) catch {
                return node_crypto.out_of_memory(rt);
            };
            var data_bytes = try string_bytes(rt, data_value);
            defer data_bytes.deinit(gpa);
            bytes.appendSlice(gpa, data_bytes.items) catch {
                return node_crypto.out_of_memory(rt);
            };
            data_value = text(rt, bytes.items);
        } else {
            const output = field(rt, holder, "outputData");
            const entry = make_record(rt);
            set_field(rt, entry, "data", header);
            set_field(rt, entry, "encoding", text(rt, "latin1"));
            set_field(rt, entry, "callback", null_value);
            _ = try call_method(rt, output, "unshift", &.{entry});
            const header_length: f64 = @floatFromInt(string.length_of(header));
            set_field_number(
                rt,
                holder,
                "outputSize",
                field_number(rt, holder, "outputSize") + header_length,
            );
            const on_pending = field(rt, holder, "onPendingData");
            if (is_function(on_pending)) {
                _ = try call_value(rt, on_pending, field(rt, holder, "self"), &.{
                    value_module.from_number(header_length),
                });
            }
        }
        set_field_bool(rt, holder, "headerSent", true);
        try sync_outgoing(rt, holder);
    }
    _ = try write_raw(rt, state, holder, data_value, encoding, callback);
}

//
// _send(data, encoding, callback): sends data with the header block.
//
pub fn send_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of(rt, state, call.this, "OutgoingMessage");
    try send_data(rt, state, holder, argument(call, 0), argument(call, 1), argument(call, 2));
    return undefined_value;
}

//
// _writeRaw(data, encoding, callback): writes or queues data, returning
// whether more may be written.
//
pub fn write_raw_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of(rt, state, call.this, "OutgoingMessage");
    const more = try write_raw(
        rt,
        state,
        holder,
        argument(call, 0),
        argument(call, 1),
        argument(call, 2),
    );
    return bool_value(more);
}

//
// Writes queued output entries to `socket`, as _flushOutput in
// lib/internal/http/outgoing.js does. Returns the last write's result, or
// undefined when nothing was queued.
//
pub fn flush_output(
    rt: *Runtime,
    state: Value,
    holder: Value,
    socket: Value,
) Thrown!Value {
    assert(value_module.is_object(holder));
    const output = field(rt, holder, "outputData");
    const count = try node_shared.array_length(rt, output);
    if (count == 0) {
        return undefined_value;
    }
    _ = try call_method(rt, socket, "cork", &.{});
    var result: Value = undefined_value;
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const entry = try node_shared.array_at(rt, output, index);
        const data = field(rt, entry, "data");
        const encoding = field(rt, entry, "encoding");
        const callback = field(rt, entry, "callback");
        set_field(rt, entry, "data", null_value);
        const more = try socket_write(rt, state, socket, data, encoding, callback);
        result = bool_value(more);
    }
    _ = try call_method(rt, socket, "uncork", &.{});
    const instance = field(rt, holder, "self");
    const fresh = node_shared.make_array(rt);
    set_field(rt, holder, "outputData", fresh);
    try set_property(rt, instance, "outputData", fresh);
    const size = field_number(rt, holder, "outputSize");
    const on_pending = field(rt, holder, "onPendingData");
    if (is_function(on_pending)) {
        _ = try call_value(rt, on_pending, instance, &.{value_module.from_number(-size)});
    }
    set_field_number(rt, holder, "outputSize", 0);
    try sync_outgoing(rt, holder);
    return result;
}

//
// _flushOutput(socket): writes queued output to the socket.
//
pub fn flush_output_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of(rt, state, call.this, "OutgoingMessage");
    return flush_output(rt, state, holder, argument(call, 0));
}

//
// _flush(): flushes queued output and finishes or drains, as
// OutgoingMessage.prototype._flush does.
//
pub fn flush_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of(rt, state, call.this, "OutgoingMessage");
    try flush_message(rt, state, holder);
    return undefined_value;
}

//
// Flushes holder `holder` as _flush does.
//
pub fn flush_message(rt: *Runtime, state: Value, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    const socket = field(rt, holder, "socket");
    if (!value_module.is_object(socket)) {
        return;
    }
    if (!truthy(try property(rt, socket, "writable"))) {
        return;
    }
    const result = try flush_output(rt, state, holder, socket);
    if (field_bool(rt, holder, "finished")) {
        try finish_message(rt, state, holder);
    } else if (field_bool(rt, holder, "needDrain") and result != false_value) {
        set_field_bool(rt, holder, "needDrain", false);
        _ = try emit(rt, field(rt, holder, "self"), "drain", &.{});
    }
}

//
// _finish(): emits 'prefinish', as OutgoingMessage.prototype._finish does.
// ServerResponse and ClientRequest override it.
//
pub fn finish_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of(rt, state, call.this, "OutgoingMessage");
    try finish_message(rt, state, holder);
    return undefined_value;
}

//
// Finishes holder `holder` through its own _finish method, so the subclass
// override runs, as node's this._finish() call does.
//
pub fn finish_message(rt: *Runtime, state: Value, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    _ = state;
    _ = try call_method(rt, field(rt, holder, "self"), "_finish", &.{});
}

//
// Emits 'prefinish' on the message of holder `holder`.
//
pub fn emit_prefinish(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    _ = try emit(rt, field(rt, holder, "self"), "prefinish", &.{});
}

//
// Returns whether strict content-length checking applies to holder
// `holder`, as strictContentLength in lib/internal/http/outgoing.js reads
// it.
//
pub fn strict_content_length_applies(rt: *Runtime, holder: Value) Thrown!bool {
    assert(value_module.is_object(holder));
    if (!field_bool(rt, holder, "strictContentLength")) {
        return false;
    }
    if (!value_module.is_number(field(rt, holder, "contentLength"))) {
        return false;
    }
    if (!field_bool(rt, holder, "hasBody")) {
        return false;
    }
    if (field_bool(rt, holder, "removedContLen")) {
        return false;
    }
    if (field_bool(rt, holder, "chunkedEncoding")) {
        return false;
    }
    const instance = field(rt, holder, "self");
    const has = try call_method(rt, instance, "hasHeader", &.{text(rt, "transfer-encoding")});
    return !truthy(has);
}

//
// Throws ERR_HTTP_CONTENT_LENGTH_MISMATCH with node's message.
//
pub fn throw_content_length_mismatch(rt: *Runtime, written: f64, expected: f64) Thrown {
    const gpa = runtime_state.system_allocator(rt);
    const message = std.fmt.allocPrint(
        gpa,
        "Response content-length of {d} does not match the number of bytes written ({d})",
        .{ expected, written },
    ) catch {
        return node_crypto.out_of_memory(rt);
    };
    defer gpa.free(message);
    return throw_coded_error(rt, "Error", "ERR_HTTP_CONTENT_LENGTH_MISMATCH", message);
}

//
// Calls the message's _implicitHeader, as node's this._implicitHeader()
// does, so the subclass override runs.
//
pub fn implicit_header(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    _ = try call_method(rt, field(rt, holder, "self"), "_implicitHeader", &.{});
}

//
// _implicitHeader(): the base class throws ERR_METHOD_NOT_IMPLEMENTED, as
// OutgoingMessage.prototype._implicitHeader does.
//
pub fn implicit_header_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    _ = try holder_of(rt, state, call.this, "OutgoingMessage");
    return throw_coded_error(
        rt,
        "Error",
        "ERR_METHOD_NOT_IMPLEMENTED",
        "The _implicitHeader() method is not implemented",
    );
}

//
// Queues an error callback and an 'error' event on the next tick, as onError
// and emitErrorNt in lib/internal/http/outgoing.js do.
//
pub fn message_error(
    rt: *Runtime,
    state: Value,
    holder: Value,
    error_value: Value,
    callback: Value,
) Thrown!void {
    assert(value_module.is_object(holder));
    if (field_bool(rt, holder, "destroyed")) {
        return;
    }
    const record = make_record(rt);
    set_field(rt, record, "state", state);
    set_field(rt, record, "holder", holder);
    set_field(rt, record, "error", error_value);
    set_field(rt, record, "callback", callback);
    const made = make_closure(rt, emit_error_body, "", 0, record);
    try next_tick(rt, state, made, undefined_value);
}

//
// The next-tick body of message_error: the callback, then the event.
//
pub fn emit_error_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = define.slots_of(call.callee)[0];
    const holder = field(rt, record, "holder");
    const callback = field(rt, record, "callback");
    const error_value = field(rt, record, "error");
    if (is_function(callback)) {
        _ = try call_value(rt, callback, undefined_value, &.{error_value});
    }
    if (!field_bool(rt, holder, "destroyed")) {
        _ = try emit(rt, field(rt, holder, "self"), "error", &.{error_value});
    }
    return undefined_value;
}

//
// Writes chunk to the message, as write_ in lib/internal/http/outgoing.js:
// the checks in node's order, the implicit header, chunked framing and the
// corked coalescing. `finish_callback` is node's callback argument, which
// end() replaces with its finish handler. Returns whether more may be
// written without waiting.
//
pub fn write_chunk(
    rt: *Runtime,
    state: Value,
    holder: Value,
    chunk: Value,
    encoding: Value,
    callback: Value,
    from_end: bool,
) Thrown!bool {
    assert(value_module.is_object(holder));
    var callback_value = callback;
    if (!is_function(callback_value)) {
        callback_value = make_closure(rt, nop_body, "", 0, holder);
    }
    if (chunk == null_value) {
        return throw_coded_error(
            rt,
            "TypeError",
            "ERR_STREAM_NULL_VALUES",
            "May not write null values to stream",
        );
    }
    if (!is_string(chunk) and !try is_uint8_array(rt, chunk)) {
        return throw_invalid_arg_type(
            rt,
            state,
            "chunk",
            type_list(rt, &.{ "string", "Buffer", "Uint8Array" }),
            chunk,
        );
    }
    if (field_bool(rt, holder, "finished") or field_bool(rt, holder, "destroyed")) {
        var error_value: Value = undefined;
        if (field_bool(rt, holder, "finished")) {
            error_value = try make_coded_error(
                rt,
                "Error",
                "ERR_STREAM_WRITE_AFTER_END",
                "write after end",
            );
        } else {
            error_value = try make_coded_error(
                rt,
                "Error",
                "ERR_STREAM_DESTROYED",
                "Cannot call write after a stream was destroyed",
            );
        }
        if (!field_bool(rt, holder, "destroyed")) {
            try message_error(rt, state, holder, error_value, callback_value);
        } else {
            try next_tick(rt, state, callback_value, error_value);
        }
        return false;
    }
    var length: f64 = -1;
    if (field_bool(rt, holder, "strictContentLength")) {
        length = try chunk_byte_length(rt, state, chunk, encoding);
        const written = field_number(rt, holder, "bytesWritten");
        if (try strict_content_length_applies(rt, holder)) {
            const expected = field_number(rt, holder, "contentLength");
            var mismatch = written + length > expected;
            if (from_end) {
                mismatch = written + length != expected;
            }
            if (mismatch) {
                return throw_content_length_mismatch(rt, written + length, expected);
            }
        }
        set_field_number(rt, holder, "bytesWritten", written + length);
    }
    if (field(rt, holder, "header") == null_value) {
        if (from_end) {
            if (length < 0) {
                length = try chunk_byte_length(rt, state, chunk, encoding);
            }
            set_field(rt, holder, "contentLength", value_module.from_number(length));
            try sync_outgoing(rt, holder);
        }
        try implicit_header(rt, holder);
    }
    if (!field_bool(rt, holder, "hasBody")) {
        if (field_bool(rt, holder, "rejectNonStandardBodyWrites")) {
            return throw_coded_error(
                rt,
                "Error",
                "ERR_HTTP_BODY_NOT_ALLOWED",
                "Adding content for this request method or response status is not allowed.",
            );
        }
        try next_tick(rt, state, callback_value, undefined_value);
        return true;
    }
    if (field_bool(rt, holder, "chunkedEncoding") and is_string(chunk) and
        is_string(encoding))
    {
        const buffer_class = try node_shared.state_get(rt, state, "Buffer");
        const known = try call_method(rt, buffer_class, "isEncoding", &.{encoding});
        if (!truthy(known)) {
            var message: std.ArrayList(u8) = .empty;
            defer message.deinit(runtime_state.system_allocator(rt));
            const gpa = runtime_state.system_allocator(rt);
            message.appendSlice(gpa, "Unknown encoding: ") catch {
                return node_crypto.out_of_memory(rt);
            };
            var encoding_bytes = try string_bytes(rt, encoding);
            defer encoding_bytes.deinit(gpa);
            message.appendSlice(gpa, encoding_bytes.items) catch {
                return node_crypto.out_of_memory(rt);
            };
            return throw_coded_error(rt, "TypeError", "ERR_UNKNOWN_ENCODING", message.items);
        }
    }
    const socket = field(rt, holder, "socket");
    if (!from_end and value_module.is_object(socket)) {
        const corked = try property(rt, socket, "writableCorked");
        if (!truthy(corked)) {
            try cork_message(rt, state, holder);
            const record = make_record(rt);
            set_field(rt, record, "state", state);
            set_field(rt, record, "holder", holder);
            const made = make_closure(rt, connection_uncork_body, "", 0, record);
            try next_tick(rt, state, made, undefined_value);
        }
    }
    const chunk_length = try data_length(rt, state, chunk, encoding);
    if (field_bool(rt, holder, "chunkedEncoding") and chunk_length != 0) {
        if (length < 0) {
            length = try chunk_byte_length(rt, state, chunk, encoding);
        }
        if (field_number(rt, holder, "corked") != 0) {
            const buffer = field(rt, holder, "chunkedBuffer");
            _ = try node_shared.array_push(rt, buffer, chunk);
            _ = try node_shared.array_push(rt, buffer, encoding);
            _ = try node_shared.array_push(rt, buffer, callback_value);
            set_field_number(
                rt,
                holder,
                "chunkedLength",
                field_number(rt, holder, "chunkedLength") + length,
            );
            const writable = try writable_length(rt, state, holder);
            return writable < field_number(rt, holder, "highWaterMark");
        }
        const gpa = runtime_state.system_allocator(rt);
        const size_text = std.fmt.allocPrint(gpa, "{x}", .{@as(i64, @intFromFloat(length))}) catch {
            return node_crypto.out_of_memory(rt);
        };
        defer gpa.free(size_text);
        try send_data(rt, state, holder, text(rt, size_text), text(rt, "latin1"), null_value);
        try send_data(rt, state, holder, text(rt, "\r\n"), text(rt, "latin1"), null_value);
        try send_data(rt, state, holder, chunk, encoding, null_value);
        try send_data(rt, state, holder, text(rt, "\r\n"), text(rt, "latin1"), callback_value);
        return field_number(rt, holder, "outputSize") <
            field_number(rt, holder, "highWaterMark");
    }
    if (field_bool(rt, holder, "chunkedEncoding") and
        field_number(rt, holder, "corked") != 0 and
        try node_shared.array_length(rt, field(rt, holder, "chunkedBuffer")) != 0)
    {
        const buffer = field(rt, holder, "chunkedBuffer");
        _ = try node_shared.array_push(rt, buffer, chunk);
        _ = try node_shared.array_push(rt, buffer, encoding);
        _ = try node_shared.array_push(rt, buffer, callback_value);
        const writable = try writable_length(rt, state, holder);
        return writable < field_number(rt, holder, "highWaterMark");
    }
    try send_data(rt, state, holder, chunk, encoding, callback_value);
    return field_number(rt, holder, "outputSize") <
        field_number(rt, holder, "highWaterMark");
}

//
// The next-tick uncork of a write, as connectionCorkNT does.
//
pub fn connection_uncork_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = define.slots_of(call.callee)[0];
    const state = field(rt, record, "state");
    const holder = field(rt, record, "holder");
    if (field_number(rt, holder, "corked") != 0) {
        try uncork_message(rt, state, holder);
    }
    return undefined_value;
}

//
// Returns the writable length of the message, as the writableLength getter
// in lib/internal/http/outgoing.js adds the output, chunked and socket
// lengths.
//
pub fn writable_length(rt: *Runtime, state: Value, holder: Value) Thrown!f64 {
    assert(value_module.is_object(holder));
    var length = field_number(rt, holder, "outputSize") +
        field_number(rt, holder, "chunkedLength");
    const socket = field(rt, holder, "socket");
    if (value_module.is_object(socket)) {
        const socket_holder = try holder_or_undefined(rt, state, socket);
        if (value_module.is_object(socket_holder) and
            field(rt, socket_holder, "httpMessage") == field(rt, holder, "self"))
        {
            const socket_length = try property(rt, socket, "writableLength");
            if (value_module.is_number(socket_length)) {
                length += value_module.to_number_unchecked(socket_length);
            }
        }
    }
    return length;
}

//
// write(chunk[, encoding][, callback]): writes a chunk, as
// OutgoingMessage.prototype.write does.
//
pub fn write_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of(rt, state, call.this, "OutgoingMessage");
    var encoding = argument(call, 1);
    var callback = argument(call, 2);
    if (is_function(encoding)) {
        callback = encoding;
        encoding = null_value;
    }
    const more = try write_chunk(
        rt,
        state,
        holder,
        argument(call, 0),
        encoding,
        callback,
        false,
    );
    if (!more) {
        set_field_bool(rt, holder, "needDrain", true);
    }
    return bool_value(more);
}

//
// cork(): holds writes for coalescing, as OutgoingMessage.prototype.cork.
//
pub fn cork_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of(rt, state, call.this, "OutgoingMessage");
    try cork_message(rt, state, holder);
    return undefined_value;
}

//
// Corks holder `holder` and its socket.
//
pub fn cork_message(rt: *Runtime, state: Value, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    _ = state;
    set_field_number(rt, holder, "corked", field_number(rt, holder, "corked") + 1);
    const socket = field(rt, holder, "socket");
    if (value_module.is_object(socket)) {
        _ = try call_method(rt, socket, "cork", &.{});
    }
}

//
// uncork(): releases held writes as one chunk, as
// OutgoingMessage.prototype.uncork does.
//
pub fn uncork_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of(rt, state, call.this, "OutgoingMessage");
    try uncork_message(rt, state, holder);
    return undefined_value;
}

//
// Uncorks holder `holder`, sending the coalesced chunk as node's uncork
// does, with the destroyed-message callback errors.
//
pub fn uncork_message(rt: *Runtime, state: Value, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    set_field_number(rt, holder, "corked", field_number(rt, holder, "corked") - 1);
    const socket = field(rt, holder, "socket");
    const buffer = field(rt, holder, "chunkedBuffer");
    const buffered = try node_shared.array_length(rt, buffer);
    if (field_number(rt, holder, "corked") == 0 and buffered != 0) {
        const length = field_number(rt, holder, "chunkedLength");
        var socket_destroyed = false;
        if (value_module.is_object(socket)) {
            socket_destroyed = truthy(try property(rt, socket, "destroyed"));
        }
        if (field_bool(rt, holder, "destroyed") or socket_destroyed) {
            var error_value = field(rt, holder, "errored");
            if (error_value == null_value) {
                error_value = try make_coded_error(
                    rt,
                    "Error",
                    "ERR_STREAM_DESTROYED",
                    "Cannot call write after a stream was destroyed",
                );
            }
            var index: u64 = 2;
            while (index < buffered) : (index += 3) {
                const callback = try node_shared.array_at(rt, buffer, index);
                if (is_function(callback)) {
                    try next_tick(rt, state, callback, error_value);
                }
            }
            try clear_array(rt, buffer);
            set_field_number(rt, holder, "chunkedLength", 0);
        } else {
            const callbacks = node_shared.make_array(rt);
            const gpa = runtime_state.system_allocator(rt);
            const size_text = std.fmt.allocPrint(
                gpa,
                "{x}",
                .{@as(i64, @intFromFloat(length))},
            ) catch {
                return node_crypto.out_of_memory(rt);
            };
            defer gpa.free(size_text);
            try send_data(rt, state, holder, text(rt, size_text), text(rt, "latin1"), null_value);
            try send_data(rt, state, holder, text(rt, "\r\n"), text(rt, "latin1"), null_value);
            var index: u64 = 0;
            while (index < buffered) : (index += 3) {
                const chunk = try node_shared.array_at(rt, buffer, index);
                const encoding = try node_shared.array_at(rt, buffer, index + 1);
                const callback = try node_shared.array_at(rt, buffer, index + 2);
                try send_data(rt, state, holder, chunk, encoding, null_value);
                _ = try node_shared.array_push(rt, callbacks, callback);
            }
            const record = make_record(rt);
            set_field(rt, record, "state", state);
            set_field(rt, record, "holder", holder);
            set_field(rt, record, "callbacks", callbacks);
            const made = make_closure(rt, uncork_callbacks_body, "", 1, record);
            try send_data(rt, state, holder, text(rt, "\r\n"), text(rt, "latin1"), made);
            try clear_array(rt, buffer);
            set_field_number(rt, holder, "chunkedLength", 0);
        }
    }
    if (value_module.is_object(socket)) {
        _ = try call_method(rt, socket, "uncork", &.{});
    }
    if (field_bool(rt, holder, "needDrain") and
        try writable_length(rt, state, holder) == 0)
    {
        set_field_bool(rt, holder, "needDrain", false);
        _ = try emit(rt, field(rt, holder, "self"), "drain", &.{});
    }
}

//
// The callback of the coalesced chunk's last send: each write callback with
// the error, then a drain when nothing is left, as node's uncork does.
//
pub fn uncork_callbacks_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = define.slots_of(call.callee)[0];
    const state = field(rt, record, "state");
    const holder = field(rt, record, "holder");
    const callbacks = field(rt, record, "callbacks");
    const error_value = argument(call, 0);
    const count = try node_shared.array_length(rt, callbacks);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const callback = try node_shared.array_at(rt, callbacks, index);
        if (is_function(callback)) {
            _ = try call_value(rt, callback, undefined_value, &.{error_value});
        }
    }
    if (error_value == null_value or error_value == undefined_value) {
        if (field_bool(rt, holder, "needDrain") and
            !field_bool(rt, holder, "destroyed") and
            try writable_length(rt, state, holder) == 0)
        {
            set_field_bool(rt, holder, "needDrain", false);
            _ = try emit(rt, field(rt, holder, "self"), "drain", &.{});
        }
    }
    return undefined_value;
}

//
// Empties an array in place, as setting its length to 0 does.
//
pub fn clear_array(rt: *Runtime, array: Value) Thrown!void {
    assert(is_array_value(rt, array));
    try set_property(rt, array, "length", value_module.from_number(0));
}

//
// setTimeout(msecs[, callback]): sets the socket timeout, now or when the
// socket arrives, as OutgoingMessage.prototype.setTimeout does. Returns the
// message.
//
pub fn set_timeout_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of(rt, state, call.this, "OutgoingMessage");
    const callback = argument(call, 1);
    if (truthy(callback)) {
        _ = try call_method(rt, call.this, "on", &.{ text(rt, "timeout"), callback });
    }
    const socket = field(rt, holder, "socket");
    if (!value_module.is_object(socket)) {
        const record = make_record(rt);
        set_field(rt, record, "state", state);
        set_field(rt, record, "msecs", argument(call, 0));
        const made = make_closure(rt, socket_timeout_body, "", 1, record);
        _ = try call_method(rt, call.this, "once", &.{ text(rt, "socket"), made });
    } else {
        _ = try call_method(rt, socket, "setTimeout", &.{argument(call, 0)});
    }
    return call.this;
}

//
// The once('socket') body of setTimeout: sets the timeout on the socket.
//
pub fn socket_timeout_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = define.slots_of(call.callee)[0];
    const socket = argument(call, 0);
    _ = try call_method(rt, socket, "setTimeout", &.{field(rt, record, "msecs")});
    return undefined_value;
}

//
// destroy([error]): destroys the message and its socket, as
// OutgoingMessage.prototype.destroy does. Returns the message.
//
pub fn destroy_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of(rt, state, call.this, "OutgoingMessage");
    try destroy_message(rt, state, holder, argument(call, 0));
    return call.this;
}

//
// Destroys the message of holder `holder` with `error_value`.
//
pub fn destroy_message(
    rt: *Runtime,
    state: Value,
    holder: Value,
    error_value: Value,
) Thrown!void {
    assert(value_module.is_object(holder));
    if (field_bool(rt, holder, "destroyed")) {
        return;
    }
    set_field_bool(rt, holder, "destroyed", true);
    set_field(rt, holder, "errored", error_value);
    try sync_outgoing(rt, holder);
    const buffer = field(rt, holder, "chunkedBuffer");
    if (try node_shared.array_length(rt, buffer) != 0) {
        set_field_number(rt, holder, "corked", 1);
        try uncork_message(rt, state, holder);
    }
    const socket = field(rt, holder, "socket");
    if (value_module.is_object(socket)) {
        _ = try call_method(rt, socket, "destroy", &.{error_value});
    } else {
        const record = make_record(rt);
        set_field(rt, record, "state", state);
        set_field(rt, record, "holder", holder);
        const made = make_closure(rt, emit_destroy_body, "", 0, record);
        try next_tick(rt, state, made, undefined_value);
    }
}

//
// The next-tick close of a destroyed message with no socket, as
// emitDestroyNT does.
//
pub fn emit_destroy_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = define.slots_of(call.callee)[0];
    const holder = field(rt, record, "holder");
    if (!field_bool(rt, holder, "closed")) {
        set_field_bool(rt, holder, "closed", true);
        try sync_outgoing(rt, holder);
        _ = try emit(rt, field(rt, holder, "self"), "close", &.{});
    }
    return undefined_value;
}

//
// addTrailers(headers): renders trailer headers, as
// OutgoingMessage.prototype.addTrailers does.
//
pub fn add_trailers_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of(rt, state, call.this, "OutgoingMessage");
    set_field(rt, holder, "trailer", text(rt, ""));
    try sync_outgoing(rt, holder);
    const headers = argument(call, 0);
    const keys = try object_keys(rt, headers);
    const is_array = is_array_value(rt, headers);
    const count = try node_shared.array_length(rt, keys);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const key = try node_shared.array_at(rt, keys, index);
        var name: Value = undefined;
        var value: Value = undefined;
        if (is_array) {
            const pair = try object.get_property(rt, headers, key);
            name = try node_shared.array_at(rt, pair, 0);
            value = try node_shared.array_at(rt, pair, 1);
        } else {
            name = key;
            value = try object.get_property(rt, headers, key);
        }
        try validate_header_name(rt, name, "Trailer name");
        const lenient = try is_lenient_header_validation(rt, holder);
        const value_is_array = is_array_value(rt, value);
        var value_count: u64 = 0;
        if (value_is_array) {
            value_count = try node_shared.array_length(rt, value);
        }
        var is_unique = false;
        const unique = field(rt, holder, "uniqueHeaders");
        if (is_array_value(rt, unique) and is_string(name)) {
            const lower = try lower_text(rt, name);
            const unique_count = try node_shared.array_length(rt, unique);
            var unique_index: u64 = 0;
            while (unique_index < unique_count) : (unique_index += 1) {
                const item = try node_shared.array_at(rt, unique, unique_index);
                if (is_string(item) and strings_equal(rt, lower, item)) {
                    is_unique = true;
                    break;
                }
            }
        }
        if (value_is_array and value_count > 1 and !is_unique) {
            var value_index: u64 = 0;
            while (value_index < value_count) : (value_index += 1) {
                const item = try node_shared.array_at(rt, value, value_index);
                if (try check_invalid_header_char(rt, item, lenient)) {
                    return throw_trailer_char(rt, name);
                }
                try append_trailer(rt, holder, name, item);
            }
        } else {
            var joined = value;
            if (value_is_array) {
                joined = try call_method(rt, value, "join", &.{text(rt, "; ")});
            }
            if (try check_invalid_header_char(rt, joined, lenient)) {
                return throw_trailer_char(rt, name);
            }
            try append_trailer(rt, holder, name, joined);
        }
    }
    return undefined_value;
}

//
// Throws ERR_INVALID_CHAR for trailer content of header `name`.
//
pub fn throw_trailer_char(rt: *Runtime, name: Value) Thrown {
    assert(name != value_module.empty_value);
    var message: std.ArrayList(u8) = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    const gpa = runtime_state.system_allocator(rt);
    message.appendSlice(gpa, "Invalid character in trailer content [") catch {
        return node_crypto.out_of_memory(rt);
    };
    if (is_string(name)) {
        var bytes = string_bytes(rt, name) catch {
            return node_crypto.out_of_memory(rt);
        };
        defer bytes.deinit(gpa);
        message.append(gpa, '"') catch {
            return node_crypto.out_of_memory(rt);
        };
        message.appendSlice(gpa, bytes.items) catch {
            return node_crypto.out_of_memory(rt);
        };
        message.append(gpa, '"') catch {
            return node_crypto.out_of_memory(rt);
        };
    }
    message.append(gpa, ']') catch {
        return node_crypto.out_of_memory(rt);
    };
    return throw_coded_error(rt, "TypeError", "ERR_INVALID_CHAR", message.items);
}

//
// Appends one trailer line to holder `holder`.
//
pub fn append_trailer(rt: *Runtime, holder: Value, name: Value, value: Value) Thrown!void {
    assert(value_module.is_object(holder));
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(runtime_state.system_allocator(rt));
    const gpa = runtime_state.system_allocator(rt);
    var trailer_bytes = try string_bytes(rt, field(rt, holder, "trailer"));
    defer trailer_bytes.deinit(gpa);
    bytes.appendSlice(gpa, trailer_bytes.items) catch {
        return node_crypto.out_of_memory(rt);
    };
    var name_bytes = try string_bytes(rt, try to_text(rt, name));
    defer name_bytes.deinit(gpa);
    bytes.appendSlice(gpa, name_bytes.items) catch {
        return node_crypto.out_of_memory(rt);
    };
    bytes.appendSlice(gpa, ": ") catch {
        return node_crypto.out_of_memory(rt);
    };
    var value_bytes = try string_bytes(rt, try to_text(rt, value));
    defer value_bytes.deinit(gpa);
    bytes.appendSlice(gpa, value_bytes.items) catch {
        return node_crypto.out_of_memory(rt);
    };
    bytes.appendSlice(gpa, "\r\n") catch {
        return node_crypto.out_of_memory(rt);
    };
    set_field(rt, holder, "trailer", text(rt, bytes.items));
    try sync_outgoing(rt, holder);
}

//
// Queues an end callback, as queueEndCallback in lib/internal/http/outgoing.js
// does, with the already-finished and flush-error cases.
//
pub fn queue_end_callback(
    rt: *Runtime,
    state: Value,
    holder: Value,
    callback: Value,
) Thrown!void {
    assert(is_function(callback));
    if (field_bool(rt, holder, "writableFinished")) {
        const error_value = try make_coded_error(
            rt,
            "Error",
            "ERR_STREAM_ALREADY_FINISHED",
            "Cannot call end after a stream was finished",
        );
        _ = try call_value(rt, callback, undefined_value, &.{error_value});
        return;
    }
    const flush_error = field(rt, holder, "flushError");
    if (flush_error != null_value) {
        try next_tick(rt, state, callback, flush_error);
        return;
    }
    var callbacks = field(rt, holder, "endCallbacks");
    if (!is_array_value(rt, callbacks)) {
        callbacks = node_shared.make_array(rt);
        set_field(rt, holder, "endCallbacks", callbacks);
    }
    _ = try node_shared.array_push(rt, callbacks, callback);
}

//
// Calls the queued end callbacks with `error_value`, as flushEndCallbacks
// does.
//
pub fn flush_end_callbacks(rt: *Runtime, holder: Value, error_value: Value) Thrown!void {
    assert(value_module.is_object(holder));
    const callbacks = field(rt, holder, "endCallbacks");
    if (!is_array_value(rt, callbacks)) {
        return;
    }
    set_field(rt, holder, "endCallbacks", null_value);
    const count = try node_shared.array_length(rt, callbacks);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const callback = try node_shared.array_at(rt, callbacks, index);
        _ = try call_value(rt, callback, undefined_value, &.{error_value});
    }
}

//
// The finish handler of end(), as onFinish in lib/internal/http/outgoing.js:
// the flush error, or writableFinished, the end callbacks and 'finish'.
//
pub fn on_finish(rt: *Runtime, state: Value, holder: Value, error_value: Value) Thrown!void {
    assert(value_module.is_object(holder));
    var failed = error_value != null_value and error_value != undefined_value;
    if (field(rt, holder, "errored") != null_value and
        field(rt, holder, "errored") != undefined_value)
    {
        failed = true;
    }
    const socket = field(rt, holder, "socket");
    if (value_module.is_object(socket)) {
        const socket_error = try property(rt, socket, "errored");
        if (socket_error != null_value and socket_error != undefined_value) {
            failed = true;
        }
    }
    if (failed) {
        var flush_error = error_value;
        if (flush_error == null_value or flush_error == undefined_value) {
            flush_error = field(rt, holder, "errored");
        }
        if (flush_error == null_value or flush_error == undefined_value) {
            if (value_module.is_object(socket)) {
                flush_error = try property(rt, socket, "errored");
            }
        }
        if (flush_error == null_value or flush_error == undefined_value) {
            flush_error = try make_coded_error(
                rt,
                "Error",
                "ERR_STREAM_DESTROYED",
                "Cannot call end after a stream was destroyed",
            );
        }
        set_field(rt, holder, "flushError", flush_error);
        try flush_end_callbacks(rt, holder, flush_error);
        return;
    }
    _ = state;
    set_field_bool(rt, holder, "writableFinished", true);
    try flush_end_callbacks(rt, holder, null_value);
    _ = try emit(rt, field(rt, holder, "self"), "finish", &.{});
}

//
// Makes the finish callback closure end() sends with its last data.
//
pub fn make_finish_callback(rt: *Runtime, state: Value, holder: Value) Value {
    assert(value_module.is_object(holder));
    const record = make_record(rt);
    set_field(rt, record, "state", state);
    set_field(rt, record, "holder", holder);
    return make_closure(rt, finish_callback_body, "", 1, record);
}

//
// The finish callback closure: onFinish with the write error.
//
pub fn finish_callback_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = define.slots_of(call.callee)[0];
    const state = field(rt, record, "state");
    const holder = field(rt, record, "holder");
    try on_finish(rt, state, holder, argument(call, 0));
    return undefined_value;
}

//
// Returns whether the final chunk can go with the finish callback, as
// maybePrepareFinalChunk in lib/internal/http/outgoing.js decides, making
// the implicit header when needed.
//
pub fn maybe_prepare_final_chunk(
    rt: *Runtime,
    state: Value,
    holder: Value,
    chunk: Value,
    encoding: Value,
) Thrown!bool {
    assert(value_module.is_object(holder));
    if (!is_string(chunk) and !try is_uint8_array(rt, chunk)) {
        return false;
    }
    if (field_bool(rt, holder, "destroyed") or
        field_bool(rt, holder, "strictContentLength"))
    {
        return false;
    }
    if (field(rt, holder, "header") == null_value) {
        const length = try chunk_byte_length(rt, state, chunk, encoding);
        set_field(rt, holder, "contentLength", value_module.from_number(length));
        try sync_outgoing(rt, holder);
        try implicit_header(rt, holder);
    }
    return field(rt, holder, "header") != null_value and
        field_bool(rt, holder, "hasBody") and
        !field_bool(rt, holder, "chunkedEncoding");
}

//
// end([chunk[, encoding]][, callback]): ends the message, as
// OutgoingMessage.prototype.end does. Returns the message.
//
pub fn end_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of(rt, state, call.this, "OutgoingMessage");
    var chunk = argument(call, 0);
    var encoding = argument(call, 1);
    var callback = argument(call, 2);
    if (is_function(chunk)) {
        callback = chunk;
        chunk = null_value;
        encoding = null_value;
    } else if (is_function(encoding)) {
        callback = encoding;
        encoding = null_value;
    }
    var finish_callback: Value = null_value;
    const socket = field(rt, holder, "socket");
    if (truthy(chunk)) {
        if (field_bool(rt, holder, "finished")) {
            const error_value = try make_coded_error(
                rt,
                "Error",
                "ERR_STREAM_WRITE_AFTER_END",
                "write after end",
            );
            var error_callback = callback;
            if (!is_function(error_callback)) {
                error_callback = make_closure(rt, nop_body, "", 0, holder);
            }
            try message_error(rt, state, holder, error_value, error_callback);
            return call.this;
        }
        if (value_module.is_object(socket)) {
            _ = try call_method(rt, socket, "cork", &.{});
        }
        if (try maybe_prepare_final_chunk(rt, state, holder, chunk, encoding)) {
            if (is_function(callback)) {
                try queue_end_callback(rt, state, holder, callback);
                callback = undefined_value;
            }
            finish_callback = make_finish_callback(rt, state, holder);
        }
        _ = try write_chunk(rt, state, holder, chunk, encoding, finish_callback, true);
    } else if (field_bool(rt, holder, "finished")) {
        if (is_function(callback)) {
            try queue_end_callback(rt, state, holder, callback);
        }
        return call.this;
    } else if (field(rt, holder, "header") == null_value) {
        if (value_module.is_object(socket)) {
            _ = try call_method(rt, socket, "cork", &.{});
        }
        set_field(rt, holder, "contentLength", value_module.from_number(0));
        try sync_outgoing(rt, holder);
        try implicit_header(rt, holder);
    }
    if (is_function(callback)) {
        try queue_end_callback(rt, state, holder, callback);
    }
    if (try strict_content_length_applies(rt, holder) and
        field_number(rt, holder, "bytesWritten") !=
            field_number(rt, holder, "contentLength"))
    {
        return throw_content_length_mismatch(
            rt,
            field_number(rt, holder, "bytesWritten"),
            field_number(rt, holder, "contentLength"),
        );
    }
    const buffer = field(rt, holder, "chunkedBuffer");
    if (try node_shared.array_length(rt, buffer) != 0) {
        if (value_module.is_object(socket)) {
            _ = try call_method(rt, socket, "cork", &.{});
        }
        set_field_number(rt, holder, "corked", 1);
        try uncork_message(rt, state, holder);
    }
    if (finish_callback == null_value) {
        finish_callback = make_finish_callback(rt, state, holder);
        if (field_bool(rt, holder, "hasBody") and
            field_bool(rt, holder, "chunkedEncoding"))
        {
            var bytes: std.ArrayList(u8) = .empty;
            defer bytes.deinit(runtime_state.system_allocator(rt));
            const gpa = runtime_state.system_allocator(rt);
            bytes.appendSlice(gpa, "0\r\n") catch {
                return node_crypto.out_of_memory(rt);
            };
            var trailer_bytes = try string_bytes(rt, field(rt, holder, "trailer"));
            defer trailer_bytes.deinit(gpa);
            bytes.appendSlice(gpa, trailer_bytes.items) catch {
                return node_crypto.out_of_memory(rt);
            };
            bytes.appendSlice(gpa, "\r\n") catch {
                return node_crypto.out_of_memory(rt);
            };
            try send_data(
                rt,
                state,
                holder,
                text(rt, bytes.items),
                text(rt, "latin1"),
                finish_callback,
            );
        } else if (!field_bool(rt, holder, "headerSent") or
            try writable_length(rt, state, holder) != 0 or truthy(chunk))
        {
            try send_data(rt, state, holder, text(rt, ""), text(rt, "latin1"), finish_callback);
        } else {
            try next_tick(rt, state, finish_callback, undefined_value);
        }
    }
    if (value_module.is_object(socket)) {
        const socket_holder = try holder_or_undefined(rt, state, socket);
        if (value_module.is_object(socket_holder)) {
            set_field_number(rt, socket_holder, "corked", 1);
        }
        _ = try call_method(rt, socket, "uncork", &.{});
    }
    set_field_number(rt, holder, "corked", 1);
    try uncork_message(rt, state, holder);
    set_field_bool(rt, holder, "finished", true);
    try sync_outgoing(rt, holder);
    const output = field(rt, holder, "outputData");
    if (try node_shared.array_length(rt, output) == 0 and
        value_module.is_object(socket))
    {
        const socket_holder = try holder_or_undefined(rt, state, socket);
        if (value_module.is_object(socket_holder) and
            field(rt, socket_holder, "httpMessage") == call.this)
        {
            try finish_message(rt, state, holder);
        }
    }
    return call.this;
}

//
// flushHeaders(): makes the implicit header and sends it, as
// OutgoingMessage.prototype.flushHeaders does.
//
pub fn flush_headers_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of(rt, state, call.this, "OutgoingMessage");
    if (field(rt, holder, "header") == null_value) {
        try implicit_header(rt, holder);
    }
    try send_data(rt, state, holder, text(rt, ""), undefined_value, null_value);
    return undefined_value;
}

//
// pipe(): emits ERR_STREAM_CANNOT_PIPE, as OutgoingMessage.prototype.pipe
// does.
//
pub fn pipe_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    _ = try holder_of(rt, state, call.this, "OutgoingMessage");
    const error_value = try make_coded_error(
        rt,
        "Error",
        "ERR_STREAM_CANNOT_PIPE",
        "Cannot pipe, not readable",
    );
    _ = try emit(rt, call.this, "error", &.{error_value});
    return undefined_value;
}

//
// The headersSent getter: whether the header block was made.
//
pub fn headers_sent_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of(rt, state, call.this, "OutgoingMessage");
    return bool_value(field(rt, holder, "header") != null_value);
}

//
// The writableEnded getter: whether end() was called.
//
pub fn writable_ended_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of(rt, state, call.this, "OutgoingMessage");
    return bool_value(field_bool(rt, holder, "finished"));
}

//
// The writableNeedDrain getter, as node's reads it.
//
pub fn writable_need_drain_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of(rt, state, call.this, "OutgoingMessage");
    return bool_value(!field_bool(rt, holder, "destroyed") and
        !field_bool(rt, holder, "finished") and field_bool(rt, holder, "needDrain"));
}

//
// The writableLength getter.
//
pub fn writable_length_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of(rt, state, call.this, "OutgoingMessage");
    return value_module.from_number(try writable_length(rt, state, holder));
}

//
// The writableHighWaterMark getter.
//
pub fn writable_high_water_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of(rt, state, call.this, "OutgoingMessage");
    return value_module.from_number(field_number(rt, holder, "highWaterMark"));
}

//
// The writableCorked getter.
//
pub fn writable_corked_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of(rt, state, call.this, "OutgoingMessage");
    return value_module.from_number(field_number(rt, holder, "corked"));
}

//
// The writableObjectMode getter: false, as node's gives it.
//
pub fn writable_object_mode_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    _ = try holder_of(rt, state, call.this, "OutgoingMessage");
    return false_value;
}

//
// The writableFinished getter.
//
pub fn writable_finished_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of(rt, state, call.this, "OutgoingMessage");
    return bool_value(field_bool(rt, holder, "writableFinished"));
}

//
// The errored getter.
//
pub fn errored_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of(rt, state, call.this, "OutgoingMessage");
    return field(rt, holder, "errored");
}

//
// The closed getter.
//
pub fn closed_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of(rt, state, call.this, "OutgoingMessage");
    return bool_value(field_bool(rt, holder, "closed"));
}

//
// The socket getter: the socket the message is on, or null.
//
pub fn socket_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of(rt, state, call.this, "OutgoingMessage");
    return field(rt, holder, "socket");
}

//
// The socket setter: stores the socket, as node's kSocket assignment
// through the accessor does.
//
pub fn socket_setter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of(rt, state, call.this, "OutgoingMessage");
    set_field(rt, holder, "socket", argument(call, 0));
    return undefined_value;
}

//
// The connection getter: the socket, as node's deprecated alias reads it.
//
pub fn connection_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of(rt, state, call.this, "OutgoingMessage");
    return field(rt, holder, "socket");
}

//
// _isLenientHeaderValidation(): whether header validation is lenient.
//
pub fn lenient_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of(rt, state, call.this, "OutgoingMessage");
    return bool_value(try is_lenient_header_validation(rt, holder));
}

//
// Makes an IncomingMessage on `socket`, as the constructor in
// lib/internal/http/incoming.js sets its fields in node's order.
//
pub fn make_incoming(rt: *Runtime, state: Value, socket: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const readable_class = try node_shared.state_get(rt, state, "Readable");
    const instance = try function.construct(rt, readable_class, &.{}, readable_class);
    const constructor = try node_shared.state_get(rt, state, "IncomingMessage");
    const prototype = try prototype_of(rt, constructor);
    _ = object.set_prototype_of(rt, instance, prototype) catch {
        _ = promise.take_exception(rt);
    };
    const holder = make_record(rt);
    set_field(rt, holder, "kind", text(rt, "incoming"));
    set_field(rt, holder, "socket", socket);
    set_field(rt, holder, "headers", null_value);
    set_field_number(rt, holder, "headersCount", 0);
    set_field(rt, holder, "headersDistinct", null_value);
    set_field(rt, holder, "trailers", null_value);
    set_field_number(rt, holder, "trailersCount", 0);
    set_field(rt, holder, "trailersDistinct", null_value);
    set_field(rt, holder, "abortController", null_value);
    set_field(rt, holder, "abortSocket", null_value);
    set_field(rt, holder, "abortListener", null_value);
    set_field_bool(rt, holder, "abortDetached", false);
    try hold(rt, state, instance, holder);
    try set_property(rt, instance, "socket", socket);
    try set_property(rt, instance, "httpVersionMajor", null_value);
    try set_property(rt, instance, "httpVersionMinor", null_value);
    try set_property(rt, instance, "httpVersion", null_value);
    try set_property(rt, instance, "complete", false_value);
    try set_property(rt, instance, "rawHeaders", node_shared.make_array(rt));
    try set_property(rt, instance, "rawTrailers", node_shared.make_array(rt));
    try set_property(rt, instance, "joinDuplicateHeaders", undefined_value);
    try set_property(rt, instance, "aborted", false_value);
    try set_property(rt, instance, "upgrade", null_value);
    try set_property(rt, instance, "url", text(rt, ""));
    try set_property(rt, instance, "method", null_value);
    try set_property(rt, instance, "statusCode", null_value);
    try set_property(rt, instance, "statusMessage", null_value);
    try set_property(rt, instance, "client", socket);
    try set_property(rt, instance, "_consuming", false_value);
    try set_property(rt, instance, "_dumped", false_value);
    assert(value_module.is_object(instance));
    return instance;
}

//
// IncomingMessage(socket): a Readable with node's incoming fields.
//
pub fn incoming_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    assert(value_module.is_object(state));
    var socket = argument(call, 0);
    if (socket == undefined_value) {
        socket = null_value;
    }
    return make_incoming(rt, state, socket);
}

//
// Returns the holder of an incoming message, or throws ERR_INVALID_THIS.
//
pub fn holder_of_incoming(rt: *Runtime, state: Value, this: Value) Thrown!Value {
    const holder = try holder_of(rt, state, this, "IncomingMessage");
    if (!string.equals_latin1(rt, field(rt, holder, "kind"), "incoming")) {
        return node_shared.throw_invalid_this(rt, state, "IncomingMessage");
    }
    return holder;
}

//
// The connection getter: the socket.
//
pub fn incoming_connection_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    _ = try holder_of_incoming(rt, state, call.this);
    return property(rt, call.this, "socket");
}

//
// The connection setter: stores the socket.
//
pub fn incoming_connection_setter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    _ = try holder_of_incoming(rt, state, call.this);
    try set_property(rt, call.this, "socket", argument(call, 0));
    return undefined_value;
}

//
// Builds the headers object of holder `holder` from the raw headers, as the
// headers getter in lib/internal/http/incoming.js does, or the trailers
// object when `trailers` is true.
//
pub fn build_headers(rt: *Runtime, holder: Value, trailers: bool) Thrown!Value {
    assert(value_module.is_object(holder));
    const instance = field(rt, holder, "self");
    var cache_name: []const u8 = "headers";
    var raw_name: []const u8 = "rawHeaders";
    var count_name: []const u8 = "headersCount";
    if (trailers) {
        cache_name = "trailers";
        raw_name = "rawTrailers";
        count_name = "trailersCount";
    }
    const cached = field(rt, holder, cache_name);
    if (value_module.is_object(cached)) {
        return cached;
    }
    const made = object.create_plain_object(rt);
    set_field(rt, holder, cache_name, made);
    const raw = try property(rt, instance, raw_name);
    const count: u64 = @intFromFloat(field_number(rt, holder, count_name));
    var index: u64 = 0;
    while (index < count) : (index += 2) {
        const name = try node_shared.array_at(rt, raw, index);
        const value = try node_shared.array_at(rt, raw, index + 1);
        try add_header_line(rt, holder, name, value, made);
    }
    return made;
}

//
// Builds the distinct headers object of holder `holder`, as the
// headersDistinct getter does, or the trailers one when `trailers` is true.
//
pub fn build_headers_distinct(rt: *Runtime, holder: Value, trailers: bool) Thrown!Value {
    assert(value_module.is_object(holder));
    const instance = field(rt, holder, "self");
    var cache_name: []const u8 = "headersDistinct";
    var raw_name: []const u8 = "rawHeaders";
    var count_name: []const u8 = "headersCount";
    if (trailers) {
        cache_name = "trailersDistinct";
        raw_name = "rawTrailers";
        count_name = "trailersCount";
    }
    const cached = field(rt, holder, cache_name);
    if (value_module.is_object(cached)) {
        return cached;
    }
    const made = object.create_object(rt, null_value);
    set_field(rt, holder, cache_name, made);
    const raw = try property(rt, instance, raw_name);
    const count: u64 = @intFromFloat(field_number(rt, holder, count_name));
    var index: u64 = 0;
    while (index < count) : (index += 2) {
        const name = try node_shared.array_at(rt, raw, index);
        const value = try node_shared.array_at(rt, raw, index + 1);
        try add_header_line_distinct(rt, name, value, made);
    }
    return made;
}

//
// The headers getter.
//
pub fn headers_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of_incoming(rt, state, call.this);
    return build_headers(rt, holder, false);
}

//
// The headers setter.
//
pub fn headers_setter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of_incoming(rt, state, call.this);
    set_field(rt, holder, "headers", argument(call, 0));
    return undefined_value;
}

//
// The headersDistinct getter.
//
pub fn headers_distinct_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of_incoming(rt, state, call.this);
    return build_headers_distinct(rt, holder, false);
}

//
// The headersDistinct setter.
//
pub fn headers_distinct_setter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of_incoming(rt, state, call.this);
    set_field(rt, holder, "headersDistinct", argument(call, 0));
    return undefined_value;
}

//
// The trailers getter.
//
pub fn trailers_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of_incoming(rt, state, call.this);
    return build_headers(rt, holder, true);
}

//
// The trailers setter.
//
pub fn trailers_setter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of_incoming(rt, state, call.this);
    set_field(rt, holder, "trailers", argument(call, 0));
    return undefined_value;
}

//
// The trailersDistinct getter.
//
pub fn trailers_distinct_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of_incoming(rt, state, call.this);
    return build_headers_distinct(rt, holder, true);
}

//
// The trailersDistinct setter.
//
pub fn trailers_distinct_setter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of_incoming(rt, state, call.this);
    set_field(rt, holder, "trailersDistinct", argument(call, 0));
    return undefined_value;
}

//
// Adds one header line to `dest`, as _addHeaderLine in
// lib/internal/http/incoming.js merges known fields.
//
pub fn add_header_line(
    rt: *Runtime,
    holder: Value,
    name: Value,
    value: Value,
    dest: Value,
) Thrown!void {
    assert(is_string(name));
    var name_bytes = try string_bytes(rt, name);
    defer name_bytes.deinit(runtime_state.system_allocator(rt));
    const known = core.known_field(name_bytes.items);
    var merge: core.MergeKind = .join_comma;
    var lower_name: []const u8 = name_bytes.items;
    var lowered: std.ArrayList(u8) = .empty;
    defer lowered.deinit(runtime_state.system_allocator(rt));
    const gpa = runtime_state.system_allocator(rt);
    if (known) |field_info| {
        merge = field_info.merge;
        lower_name = field_info.name;
    } else {
        lowered.appendSlice(gpa, name_bytes.items) catch {
            return node_crypto.out_of_memory(rt);
        };
        for (lowered.items) |*byte| {
            byte.* = core.ascii_lower_byte(byte.*);
        }
        lower_name = lowered.items;
    }
    const lower = define.key_of(rt, lower_name);
    const existing = try object.get_property(rt, dest, lower);
    switch (merge) {
        .join_comma, .join_semicolon => {
            if (is_string(existing)) {
                var separator: []const u8 = ", ";
                if (merge == .join_semicolon) {
                    separator = "; ";
                }
                const joined = try join_text(rt, existing, separator, value);
                try object.set_property(rt, dest, lower, joined);
            } else {
                try object.set_property(rt, dest, lower, value);
            }
        },
        .array => {
            if (is_array_value(rt, existing)) {
                _ = try call_method(rt, existing, "push", &.{value});
            } else {
                const made = node_shared.make_array(rt);
                _ = try node_shared.array_push(rt, made, value);
                try object.set_property(rt, dest, lower, made);
            }
        },
        .first_wins => {
            const instance = field(rt, holder, "self");
            const join_duplicates = truthy(try property(rt, instance, "joinDuplicateHeaders"));
            if (join_duplicates) {
                if (existing == undefined_value) {
                    try object.set_property(rt, dest, lower, value);
                } else {
                    const joined = try join_text(rt, existing, ", ", value);
                    try object.set_property(rt, dest, lower, joined);
                }
            } else if (existing == undefined_value) {
                try object.set_property(rt, dest, lower, value);
            }
        },
    }
}

//
// Joins two header values with `separator` into one string.
//
pub fn join_text(
    rt: *Runtime,
    left: Value,
    separator: []const u8,
    right: Value,
) Thrown!Value {
    assert(separator.len > 0);
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(runtime_state.system_allocator(rt));
    const gpa = runtime_state.system_allocator(rt);
    var left_bytes = try string_bytes(rt, try to_text(rt, left));
    defer left_bytes.deinit(gpa);
    bytes.appendSlice(gpa, left_bytes.items) catch {
        return node_crypto.out_of_memory(rt);
    };
    bytes.appendSlice(gpa, separator) catch {
        return node_crypto.out_of_memory(rt);
    };
    var right_bytes = try string_bytes(rt, try to_text(rt, right));
    defer right_bytes.deinit(gpa);
    bytes.appendSlice(gpa, right_bytes.items) catch {
        return node_crypto.out_of_memory(rt);
    };
    return text(rt, bytes.items);
}

//
// Adds one header line to the distinct object `dest`, as
// _addHeaderLineDistinct does.
//
pub fn add_header_line_distinct(
    rt: *Runtime,
    name: Value,
    value: Value,
    dest: Value,
) Thrown!void {
    assert(is_string(name));
    const lower = try lower_text(rt, name);
    const existing = try object.get_property(rt, dest, lower);
    if (is_array_value(rt, existing)) {
        _ = try call_method(rt, existing, "push", &.{value});
    } else {
        const made = node_shared.make_array(rt);
        _ = try node_shared.array_push(rt, made, value);
        try object.set_property(rt, dest, lower, made);
    }
}

//
// _addHeaderLine(field, value, dest): adds one header line.
//
pub fn add_header_line_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of_incoming(rt, state, call.this);
    try add_header_line(rt, holder, argument(call, 0), argument(call, 1), argument(call, 2));
    return undefined_value;
}

//
// _addHeaderLineDistinct(field, value, dest): adds one distinct header line.
//
pub fn add_header_line_distinct_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    _ = try holder_of_incoming(rt, state, call.this);
    try add_header_line_distinct(rt, argument(call, 0), argument(call, 1), argument(call, 2));
    return undefined_value;
}

//
// _addHeaderLines(headers, n): stores raw headers or trailers, as
// IncomingMessage.prototype._addHeaderLines does.
//
pub fn add_header_lines_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of_incoming(rt, state, call.this);
    const headers = argument(call, 0);
    const count_value = argument(call, 1);
    if (is_array_value(rt, headers) and
        try node_shared.array_length(rt, headers) > 0)
    {
        const count: u64 = @intFromFloat(value_module.to_number_unchecked(count_value));
        const complete = truthy(try property(rt, call.this, "complete"));
        if (complete) {
            try set_property(rt, call.this, "rawTrailers", headers);
            set_field_number(rt, holder, "trailersCount", @floatFromInt(count));
            const dest = field(rt, holder, "trailers");
            if (value_module.is_object(dest)) {
                var index: u64 = 0;
                while (index < count) : (index += 2) {
                    const name = try node_shared.array_at(rt, headers, index);
                    const value = try node_shared.array_at(rt, headers, index + 1);
                    try add_header_line(rt, holder, name, value, dest);
                }
            }
        } else {
            try set_property(rt, call.this, "rawHeaders", headers);
            set_field_number(rt, holder, "headersCount", @floatFromInt(count));
            const dest = field(rt, holder, "headers");
            if (value_module.is_object(dest)) {
                var index: u64 = 0;
                while (index < count) : (index += 2) {
                    const name = try node_shared.array_at(rt, headers, index);
                    const value = try node_shared.array_at(rt, headers, index + 1);
                    try add_header_line(rt, holder, name, value, dest);
                }
            }
        }
    }
    return undefined_value;
}

//
// The signal getter: an AbortSignal aborted when the message is destroyed
// before it completes or its socket closes, as node's signal does.
//
pub fn signal_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of_incoming(rt, state, call.this);
    var controller = field(rt, holder, "abortController");
    if (controller == null_value) {
        const global = runtime_state.intrinsic(rt, .global_object);
        const controller_class = try property(rt, global, "AbortController");
        controller = try function.construct(rt, controller_class, &.{}, controller_class);
        set_field(rt, holder, "abortController", controller);
        const destroyed = truthy(try property(rt, call.this, "destroyed"));
        const ended = truthy(try property(rt, call.this, "readableEnded"));
        const complete = truthy(try property(rt, call.this, "complete"));
        if (destroyed and (!ended or !complete)) {
            _ = try call_method(rt, controller, "abort", &.{});
        } else {
            try attach_abort_signal(rt, state, holder);
        }
    }
    return property(rt, controller, "signal");
}

//
// Attaches the socket-close abort listener, as kAttachAbortSignal does.
//
pub fn attach_abort_signal(rt: *Runtime, state: Value, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    const controller = field(rt, holder, "abortController");
    if (controller == null_value) {
        return;
    }
    const signal = try property(rt, controller, "signal");
    if (truthy(try property(rt, signal, "aborted"))) {
        return;
    }
    if (field_bool(rt, holder, "abortDetached")) {
        return;
    }
    if (field(rt, holder, "abortListener") != null_value) {
        return;
    }
    const socket = try property(rt, field(rt, holder, "self"), "socket");
    if (!value_module.is_object(socket)) {
        return;
    }
    if (truthy(try property(rt, socket, "destroyed"))) {
        try abort_incoming(rt, holder);
        return;
    }
    set_field(rt, holder, "abortSocket", socket);
    const record = make_record(rt);
    set_field(rt, record, "state", state);
    set_field(rt, record, "holder", holder);
    const listener = make_closure(rt, abort_listener_body, "", 0, record);
    set_field(rt, holder, "abortListener", listener);
    _ = try call_method(rt, socket, "once", &.{ text(rt, "close"), listener });
}

//
// The socket-close listener that aborts the signal.
//
pub fn abort_listener_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = define.slots_of(call.callee)[0];
    const holder = field(rt, record, "holder");
    try abort_incoming(rt, holder);
    return undefined_value;
}

//
// Detaches the abort listener, as kDetachAbortSignal does.
//
pub fn detach_abort_signal(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    const socket = field(rt, holder, "abortSocket");
    const listener = field(rt, holder, "abortListener");
    set_field_bool(rt, holder, "abortDetached", true);
    set_field(rt, holder, "abortSocket", null_value);
    set_field(rt, holder, "abortListener", null_value);
    if (value_module.is_object(socket) and is_function(listener)) {
        _ = try call_method(rt, socket, "removeListener", &.{ text(rt, "close"), listener });
    }
}

//
// Aborts the message's signal, as abortSignal in incoming.js does.
//
pub fn abort_incoming(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    try detach_abort_signal(rt, holder);
    const controller = field(rt, holder, "abortController");
    if (controller != null_value) {
        _ = try call_method(rt, controller, "abort", &.{});
    }
}

//
// setTimeout(msecs[, callback]): sets the socket timeout, as
// IncomingMessage.prototype.setTimeout does. Returns the message.
//
pub fn incoming_set_timeout_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    _ = try holder_of_incoming(rt, state, call.this);
    const callback = argument(call, 1);
    if (truthy(callback)) {
        _ = try call_method(rt, call.this, "on", &.{ text(rt, "timeout"), callback });
    }
    const socket = try property(rt, call.this, "socket");
    if (value_module.is_object(socket)) {
        _ = try call_method(rt, socket, "setTimeout", &.{argument(call, 0)});
    }
    return call.this;
}

//
// _read(): starts the socket flowing, as IncomingMessage.prototype._read
// does.
//
pub fn incoming_read_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    _ = try holder_of_incoming(rt, state, call.this);
    const consuming = truthy(try property(rt, call.this, "_consuming"));
    if (!consuming) {
        try set_property(rt, call.this, "_consuming", true_value);
    }
    const socket = try property(rt, call.this, "socket");
    if (value_module.is_object(socket) and truthy(try property(rt, socket, "readable"))) {
        try read_start(rt, socket);
    }
    return undefined_value;
}

//
// Resumes a socket that is not paused and is readable, as readStart in
// incoming.js does.
//
pub fn read_start(rt: *Runtime, socket: Value) Thrown!void {
    assert(socket != value_module.empty_value);
    if (!value_module.is_object(socket)) {
        return;
    }
    const paused = truthy(try property(rt, socket, "_paused"));
    const readable = truthy(try property(rt, socket, "readable"));
    if (!paused and readable) {
        _ = try call_method(rt, socket, "resume", &.{});
    }
}

//
// Pauses a socket, as readStop in incoming.js does.
//
pub fn read_stop(rt: *Runtime, socket: Value) Thrown!void {
    assert(socket != value_module.empty_value);
    if (value_module.is_object(socket)) {
        _ = try call_method(rt, socket, "pause", &.{});
    }
}

//
// _destroy(err, cb): the aborted handling of
// IncomingMessage.prototype._destroy.
//
pub fn incoming_destroy_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of_incoming(rt, state, call.this);
    const error_value = argument(call, 0);
    const callback = argument(call, 1);
    const ended = truthy(try property(rt, call.this, "readableEnded"));
    const complete = truthy(try property(rt, call.this, "complete"));
    if (!ended or !complete) {
        try set_property(rt, call.this, "aborted", true_value);
        _ = try emit(rt, call.this, "aborted", &.{});
        try abort_incoming(rt, holder);
    }
    const aborted = truthy(try property(rt, call.this, "aborted"));
    const socket = try property(rt, call.this, "socket");
    var socket_destroyed = true;
    if (value_module.is_object(socket)) {
        socket_destroyed = truthy(try property(rt, socket, "destroyed"));
    }
    if (value_module.is_object(socket) and !socket_destroyed and aborted) {
        _ = try call_method(rt, socket, "destroy", &.{error_value});
        const record = make_record(rt);
        set_field(rt, record, "state", state);
        set_field(rt, record, "holder", holder);
        set_field(rt, record, "error", error_value);
        set_field(rt, record, "callback", callback);
        const made = make_closure(rt, incoming_destroy_finish_body, "", 0, record);
        try next_tick(rt, state, made, undefined_value);
    } else if ((error_value == null_value or error_value == undefined_value) and !aborted) {
        _ = try call_value(rt, callback, undefined_value, &.{});
    } else {
        const record = make_record(rt);
        set_field(rt, record, "state", state);
        set_field(rt, record, "holder", holder);
        set_field(rt, record, "error", error_value);
        set_field(rt, record, "callback", callback);
        const made = make_closure(rt, incoming_destroy_finish_body, "", 0, record);
        try next_tick(rt, state, made, undefined_value);
    }
    return undefined_value;
}

//
// The deferred destroy callback: cb() with no error when nobody listens for
// 'error', else cb(err), as onError in incoming.js does.
//
pub fn incoming_destroy_finish_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = define.slots_of(call.callee)[0];
    const holder = field(rt, record, "holder");
    const callback = field(rt, record, "callback");
    const error_value = field(rt, record, "error");
    const count = try listener_count(rt, field(rt, holder, "self"), "error");
    if (count == 0) {
        _ = try call_value(rt, callback, undefined_value, &.{});
    } else {
        _ = try call_value(rt, callback, undefined_value, &.{error_value});
    }
    return undefined_value;
}

//
// _dumpAndCloseReadable(): marks the message dumped and closed, as node's
// method does through the readable state.
//
pub fn dump_and_close_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    _ = try holder_of_incoming(rt, state, call.this);
    try set_property(rt, call.this, "_dumped", true_value);
    return undefined_value;
}

//
// _dump(): discards the body, as IncomingMessage.prototype._dump does.
//
pub fn dump_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    _ = try holder_of_incoming(rt, state, call.this);
    if (!truthy(try property(rt, call.this, "_dumped"))) {
        try set_property(rt, call.this, "_dumped", true_value);
        _ = try call_method(rt, call.this, "removeAllListeners", &.{text(rt, "data")});
        const complete = truthy(try property(rt, call.this, "complete"));
        const destroyed = truthy(try property(rt, call.this, "destroyed"));
        const length = try property(rt, call.this, "readableLength");
        var empty = false;
        if (value_module.is_number(length)) {
            empty = value_module.to_number_unchecked(length) == 0;
        }
        if (complete and !destroyed and empty) {
            _ = try call_method(rt, call.this, "read", &.{value_module.from_number(0)});
        } else {
            _ = try call_method(rt, call.this, "resume", &.{});
        }
    }
    return undefined_value;
}

//
// Returns the raw header value for lower-case name `lower`, joined with
// ', ' when `join_duplicates`, as getRawHeader in incoming.js does.
//
pub fn get_raw_header(
    rt: *Runtime,
    holder: Value,
    lower: []const u8,
    join_duplicates: bool,
) Thrown!Value {
    assert(lower.len > 0);
    const instance = field(rt, holder, "self");
    const raw = try property(rt, instance, "rawHeaders");
    const count: u64 = @intFromFloat(field_number(rt, holder, "headersCount"));
    var result: Value = undefined_value;
    var index: u64 = 0;
    while (index < count) : (index += 2) {
        const name = try node_shared.array_at(rt, raw, index);
        if (!is_string(name)) {
            continue;
        }
        var name_bytes = try string_bytes(rt, name);
        defer name_bytes.deinit(runtime_state.system_allocator(rt));
        if (!core.ascii_equal_ignore_case(name_bytes.items, lower)) {
            continue;
        }
        const value = try node_shared.array_at(rt, raw, index + 1);
        if (result == undefined_value) {
            result = value;
            if (!join_duplicates) {
                return result;
            }
        } else {
            result = try join_text(rt, result, ", ", value);
        }
    }
    return result;
}

//
// Gives `socket`, a node:net socket or a custom Duplex a createConnection
// returned, its HTTP holder record and the listeners that feed the parser,
// and returns the holder. A socket that already has one keeps it, so a
// pooled socket is set up once. The listeners are node's socketOnData,
// socketOnEnd, socketOnError, socketOnClose and socketOnTimeout in
// lib/internal/http/server.js and client.js, on the net socket's events.
//
pub fn attach_socket(rt: *Runtime, state: Value, socket: Value) Thrown!Value {
    assert(value_module.is_object(socket));
    const existing = try holder_or_undefined(rt, state, socket);
    if (value_module.is_object(existing) and
        string.equals_latin1(rt, field(rt, existing, "kind"), "socket"))
    {
        return existing;
    }
    const holder = make_record(rt);
    set_field(rt, holder, "kind", text(rt, "socket"));
    set_field(rt, holder, "state", state);
    set_field_bool(rt, holder, "connected", false);
    set_field_bool(rt, holder, "destroyed", false);
    set_field_bool(rt, holder, "closed", false);
    set_field_bool(rt, holder, "readableEnded", false);
    set_field_bool(rt, holder, "writableEnded", false);
    set_field_bool(rt, holder, "allowHalfOpen", true);
    set_field_number(rt, holder, "highWaterMark", 65536);
    set_field(rt, holder, "httpMessage", null_value);
    set_field(rt, holder, "server", null_value);
    set_field(rt, holder, "agent", null_value);
    set_field(rt, holder, "parserAddress", value_module.from_number(0));
    set_field(rt, holder, "incoming", null_value);
    set_field(rt, holder, "response", null_value);
    set_field(rt, holder, "outgoingQueue", node_shared.make_array(rt));
    set_field_bool(rt, holder, "upgraded", false);
    set_field_bool(rt, holder, "pendingUpgrade", false);
    set_field_bool(rt, holder, "pendingConnect", false);
    set_field_bool(rt, holder, "incomingComplete", false);
    set_field_bool(rt, holder, "keepAlive", false);
    set_field_bool(rt, holder, "keepAliveTimeoutSet", false);
    set_field_number(rt, holder, "requestsCount", 0);
    set_field_bool(rt, holder, "hadError", false);
    set_field_bool(rt, holder, "errorHandled", false);
    set_field_bool(rt, holder, "reused", false);
    set_field(rt, holder, "requestOptions", null_value);
    set_field(rt, holder, "poolName", null_value);
    set_field(rt, holder, "onConnect", null_value);
    try hold(rt, state, socket, holder);
    const record = make_record(rt);
    set_field(rt, record, "state", state);
    set_field(rt, record, "holder", holder);
    const listeners = [_]struct {
        event: []const u8,
        body: define.NativeBody,
        length: u32,
    }{
        .{ .event = "data", .body = socket_data_body, .length = 1 },
        .{ .event = "end", .body = socket_end_event_body, .length = 0 },
        .{ .event = "error", .body = socket_error_event_body, .length = 1 },
        .{ .event = "close", .body = socket_close_event_body, .length = 1 },
        .{ .event = "timeout", .body = socket_timeout_event_body, .length = 0 },
        .{ .event = "connect", .body = socket_connect_event_body, .length = 0 },
    };
    inline for (listeners) |entry| {
        const listener = make_closure(rt, entry.body, "", entry.length, record);
        _ = try call_method(rt, socket, "on", &.{ text(rt, entry.event), listener });
    }
    try sync_socket(rt, holder);
    assert(value_module.is_object(holder));
    return holder;
}

//
// Makes a node:net socket with `options` and gives it its HTTP holder, as
// the agent and the client make sockets through net.createConnection's
// class. Connecting is the caller's step, through socket.connect.
//
pub fn make_socket(rt: *Runtime, state: Value, options: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const socket_class = try node_shared.state_get(rt, state, "netSocket");
    const instance = try function.construct(rt, socket_class, &.{options}, socket_class);
    _ = try attach_socket(rt, state, instance);
    assert(value_module.is_object(instance));
    return instance;
}

//
// Returns the HTTP holder of `socket`, attaching one when the socket came
// from a program's createConnection or assignSocket call and has none yet.
// A value that is not an object throws ERR_INVALID_THIS.
//
pub fn holder_of_socket(rt: *Runtime, state: Value, socket: Value) Thrown!Value {
    if (!value_module.is_object(socket)) {
        return node_shared.throw_invalid_this(rt, state, "Socket");
    }
    return attach_socket(rt, state, socket);
}

//
// Copies the HTTP fields programs read onto the socket: _httpMessage,
// server and _hadError, as node's connectionListener and onSocket set
// them. The socket's own fields are net.Socket's.
//
pub fn sync_socket(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    const instance = field(rt, holder, "self");
    if (!value_module.is_object(instance)) {
        return;
    }
    try set_property(rt, instance, "_httpMessage", field(rt, holder, "httpMessage"));
    try set_property(rt, instance, "server", field(rt, holder, "server"));
    try set_property(rt, instance, "_server", field(rt, holder, "server"));
    try set_property(rt, instance, "_hadError", bool_value(field_bool(rt, holder, "hadError")));
}

//
// Returns the parser of socket holder `holder`, allocating it with `kind`
// and the limits given when the socket has none yet. The parser is owned
// by the holder and freed when the socket closes.
//
pub fn socket_parser(
    rt: *Runtime,
    holder: Value,
    kind: core.ParserKind,
    max_header_size: u32,
    max_header_pairs: u32,
    lenient: bool,
) *core.Parser {
    assert(value_module.is_object(holder));
    const address = field_number(rt, holder, "parserAddress");
    if (address != 0) {
        const parser: *core.Parser = @ptrFromInt(@as(usize, @intFromFloat(address)));
        return parser;
    }
    const gpa = runtime_state.system_allocator(rt);
    const parser = gpa.create(core.Parser) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    parser.* = core.Parser.init(.{
        .kind = kind,
        .max_header_size = max_header_size,
        .max_header_pairs = max_header_pairs,
        .lenient = lenient,
    });
    set_field_number(
        rt,
        holder,
        "parserAddress",
        @floatFromInt(@intFromPtr(parser)),
    );
    return parser;
}

//
// Frees the parser of socket holder `holder` when it has one.
//
pub fn free_socket_parser(rt: *Runtime, holder: Value) void {
    assert(value_module.is_object(holder));
    const address = field_number(rt, holder, "parserAddress");
    if (address == 0) {
        return;
    }
    const parser: *core.Parser = @ptrFromInt(@as(usize, @intFromFloat(address)));
    const gpa = runtime_state.system_allocator(rt);
    parser.deinit(gpa);
    gpa.destroy(parser);
    set_field_number(rt, holder, "parserAddress", 0);
}

//
// The socket 'data' listener: bytes from the net socket feed the HTTP
// parser, as socketOnData does. Upgraded sockets and sockets with no
// server or agent hand their bytes to the program's own listeners, which
// the net socket has already called, so there is nothing to do for them.
//
pub fn socket_data_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = define.slots_of(call.callee)[0];
    const state = field(rt, record, "state");
    const holder = field(rt, record, "holder");
    if (field_bool(rt, holder, "upgraded") or field_bool(rt, holder, "closed")) {
        return undefined_value;
    }
    if (field(rt, holder, "server") == null_value and
        field(rt, holder, "agent") == null_value)
    {
        return undefined_value;
    }
    const chunk = argument(call, 0);
    var bytes = view_bytes(rt, chunk);
    defer bytes.deinit(runtime_state.system_allocator(rt));
    if (bytes.items.len == 0 and is_string(chunk)) {
        var text_value = try string_bytes(rt, chunk);
        defer text_value.deinit(runtime_state.system_allocator(rt));
        try handle_socket_bytes(rt, state, holder, text_value.items);
        return undefined_value;
    }
    try handle_socket_bytes(rt, state, holder, bytes.items);
    return undefined_value;
}

//
// The socket 'end' listener: the peer ended its side, as socketOnEnd
// does. The net socket emits 'end' to the program's listeners itself.
//
pub fn socket_end_event_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = define.slots_of(call.callee)[0];
    const state = field(rt, record, "state");
    const holder = field(rt, record, "holder");
    if (field_bool(rt, holder, "readableEnded") or field_bool(rt, holder, "upgraded")) {
        return undefined_value;
    }
    try handle_socket_eof(rt, state, holder);
    return undefined_value;
}

//
// The socket 'error' listener: routes the failure to the server's
// 'clientError' or the client request, as socketOnError does. A failure
// the HTTP layer already handled, such as a parse error it destroyed the
// socket with, is not routed twice.
//
pub fn socket_error_event_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = define.slots_of(call.callee)[0];
    const state = field(rt, record, "state");
    const holder = field(rt, record, "holder");
    set_field_bool(rt, holder, "hadError", true);
    try sync_socket(rt, holder);
    if (field_bool(rt, holder, "errorHandled")) {
        return undefined_value;
    }
    if (field(rt, holder, "server") == null_value and
        field(rt, holder, "agent") == null_value)
    {
        return undefined_value;
    }
    try handle_socket_error(rt, state, holder, argument(call, 0));
    return undefined_value;
}

//
// The socket 'close' listener: frees the parser, closes the message the
// socket carried and untracks the socket from its server and agent, as
// socketOnClose does. The net socket emits 'close' itself.
//
pub fn socket_close_event_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = define.slots_of(call.callee)[0];
    const state = field(rt, record, "state");
    const holder = field(rt, record, "holder");
    if (field_bool(rt, holder, "closed")) {
        return undefined_value;
    }
    set_field_bool(rt, holder, "closed", true);
    set_field_bool(rt, holder, "destroyed", true);
    set_field_bool(rt, holder, "connected", false);
    free_socket_parser(rt, holder);
    const socket = field(rt, holder, "self");
    const message = field(rt, holder, "httpMessage");
    if (value_module.is_object(message)) {
        const message_holder = try holder_or_undefined(rt, state, message);
        if (value_module.is_object(message_holder) and
            !field_bool(rt, message_holder, "closed"))
        {
            set_field_bool(rt, message_holder, "closed", true);
            set_field_bool(rt, message_holder, "destroyed", true);
            try sync_outgoing(rt, message_holder);
            _ = try emit(rt, message, "close", &.{});
        }
    }
    const server = field(rt, holder, "server");
    if (value_module.is_object(server)) {
        try server_socket_closed(rt, state, server, socket);
    }
    const agent = field(rt, holder, "agent");
    if (value_module.is_object(agent)) {
        try agent_socket_closed(rt, state, agent, socket);
    }
    return undefined_value;
}

//
// The socket 'timeout' listener: the message and the incoming message
// hear it too, as socketOnTimeout does, and a server socket with no
// unfinished response is destroyed so an idle keep-alive connection does
// not wait for ever. The net socket emits 'timeout' itself.
//
pub fn socket_timeout_event_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = define.slots_of(call.callee)[0];
    const state = field(rt, record, "state");
    const holder = field(rt, record, "holder");
    const message = field(rt, holder, "httpMessage");
    if (value_module.is_object(message)) {
        _ = try emit(rt, message, "timeout", &.{});
    }
    const incoming = field(rt, holder, "incoming");
    if (value_module.is_object(incoming)) {
        _ = try emit(rt, incoming, "timeout", &.{});
    }
    const server = field(rt, holder, "server");
    if (value_module.is_object(server)) {
        const heard = try listener_count(rt, server, "timeout");
        _ = try emit(rt, server, "timeout", &.{field(rt, holder, "self")});
        if (heard == 0) {
            try destroy_socket(rt, state, holder, null_value);
        }
    }
    return undefined_value;
}

//
// The socket 'connect' listener: notes the connection and runs the
// request assignment the agent stored, as tickOnSocket does. The net
// socket emits 'connect' itself.
//
pub fn socket_connect_event_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = define.slots_of(call.callee)[0];
    const state = field(rt, record, "state");
    const holder = field(rt, record, "holder");
    try socket_connected(rt, state, holder);
    return undefined_value;
}

//
// Notes a socket that connected: runs the stored onConnect closure, which
// flushes the client request assigned to the socket.
//
pub fn socket_connected(rt: *Runtime, state: Value, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    _ = state;
    set_field_bool(rt, holder, "connected", true);
    const socket = field(rt, holder, "self");
    const on_connect = field(rt, holder, "onConnect");
    if (is_function(on_connect)) {
        set_field(rt, holder, "onConnect", null_value);
        _ = try call_value(rt, on_connect, undefined_value, &.{socket});
    }
}

//
// Writes data to a socket through net.Socket.write, which queues it
// behind earlier writes and before the connection completes. Returns
// whether more may be written without waiting, as write returns.
//
pub fn socket_write(
    rt: *Runtime,
    state: Value,
    socket: Value,
    data: Value,
    encoding: Value,
    callback: Value,
) Thrown!bool {
    assert(value_module.is_object(socket));
    _ = state;
    var callback_value = callback;
    var encoding_value = encoding;
    if (is_function(encoding_value)) {
        callback_value = encoding_value;
        encoding_value = null_value;
    }
    var result: Value = undefined;
    if (is_function(callback_value)) {
        if (is_string(encoding_value)) {
            result = try call_method(rt, socket, "write", &.{
                data,
                encoding_value,
                callback_value,
            });
        } else {
            result = try call_method(rt, socket, "write", &.{ data, callback_value });
        }
    } else if (is_string(encoding_value)) {
        result = try call_method(rt, socket, "write", &.{ data, encoding_value });
    } else {
        result = try call_method(rt, socket, "write", &.{data});
    }
    return truthy(result);
}

//
// Ends the writable side of a socket through net.Socket.end, calling
// `callback` on finish when given.
//
pub fn socket_end(rt: *Runtime, state: Value, socket: Value, callback: Value) Thrown!void {
    assert(value_module.is_object(socket));
    const holder = try holder_of_socket(rt, state, socket);
    if (field_bool(rt, holder, "writableEnded")) {
        if (is_function(callback)) {
            const record = make_record(rt);
            set_field(rt, record, "state", state);
            set_field(rt, record, "callback", callback);
            const made = make_closure(rt, end_callback_body, "", 0, record);
            try next_tick(rt, state, made, undefined_value);
        }
        return;
    }
    set_field_bool(rt, holder, "writableEnded", true);
    if (is_function(callback)) {
        _ = try call_method(rt, socket, "end", &.{callback});
    } else {
        _ = try call_method(rt, socket, "end", &.{});
    }
}

//
// The deferred end callback for an already-ended socket.
//
pub fn end_callback_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = define.slots_of(call.callee)[0];
    const callback = field(rt, record, "callback");
    _ = try call_value(rt, callback, undefined_value, &.{});
    return undefined_value;
}

//
// Destroys a socket through net.Socket.destroy, with `error_value` when
// given. The socket's 'error' and 'close' events route the failure and
// the cleanup through the listeners attach_socket registered; an error
// the HTTP layer raises itself is marked handled first, so it is routed
// once, here or by the caller, and not again by the event.
//
pub fn destroy_socket(
    rt: *Runtime,
    state: Value,
    holder: Value,
    error_value: Value,
) Thrown!void {
    assert(value_module.is_object(holder));
    _ = state;
    if (field_bool(rt, holder, "destroyed")) {
        return;
    }
    set_field_bool(rt, holder, "destroyed", true);
    const socket = field(rt, holder, "self");
    if (error_value != null_value and error_value != undefined_value) {
        set_field_bool(rt, holder, "hadError", true);
        try sync_socket(rt, holder);
        _ = try call_method(rt, socket, "destroy", &.{error_value});
    } else {
        _ = try call_method(rt, socket, "destroy", &.{});
    }
}

//
// Closes a socket: destroys it, as the HTTP layer does when a connection
// is finished with. The 'close' listener does the cleanup.
//
pub fn close_socket(
    rt: *Runtime,
    state: Value,
    holder: Value,
    error_value: Value,
) Thrown!void {
    assert(value_module.is_object(holder));
    try destroy_socket(rt, state, holder, error_value);
}

//
// Makes a ServerResponse for request `req` with `options`, as the
// constructor in lib/internal/http/server.js sets it up.
//
pub fn make_server_response(
    rt: *Runtime,
    state: Value,
    req: Value,
    options: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    const holder = try make_outgoing_holder(rt, state, options);
    set_field(rt, holder, "kind", text(rt, "response"));
    set_field(rt, holder, "req", req);
    set_field_bool(rt, holder, "sendDate", true);
    set_field_bool(rt, holder, "sent100", false);
    set_field_bool(rt, holder, "expectContinue", false);
    set_field_number(rt, holder, "statusCode", 200);
    set_field(rt, holder, "statusMessage", undefined_value);
    if (value_module.is_object(req)) {
        const method = try property(rt, req, "method");
        if (is_string(method) and string.equals_latin1(rt, method, "HEAD")) {
            set_field_bool(rt, holder, "hasBody", false);
        }
        const major = try property(rt, req, "httpVersionMajor");
        const minor = try property(rt, req, "httpVersionMinor");
        var old_version = false;
        if (value_module.is_number(major) and value_module.to_number_unchecked(major) < 1) {
            old_version = true;
        }
        if (value_module.is_number(minor) and value_module.to_number_unchecked(minor) < 1) {
            old_version = true;
        }
        if (old_version) {
            const req_holder = try holder_or_undefined(rt, state, req);
            var chunked = false;
            if (value_module.is_object(req_holder)) {
                const te = try get_raw_header(rt, req_holder, "te", true);
                if (is_string(te)) {
                    var te_bytes = try string_bytes(rt, te);
                    defer te_bytes.deinit(runtime_state.system_allocator(rt));
                    chunked = core.header_value_has_token(te_bytes.items, "chunked");
                }
            }
            set_field_bool(rt, holder, "useChunkedEncodingByDefault", chunked);
            set_field_bool(rt, holder, "shouldKeepAlive", false);
        }
    }
    const instance = try make_outgoing_instance(rt, state, "ServerResponse", holder);
    try set_property(rt, instance, "req", req);
    try set_property(rt, instance, "_sent100", false_value);
    try set_property(rt, instance, "_expect_continue", false_value);
    try sync_outgoing(rt, holder);
    assert(value_module.is_object(instance));
    return instance;
}

//
// ServerResponse(req[, options]): an OutgoingMessage for a server request.
//
pub fn server_response_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    assert(value_module.is_object(state));
    return make_server_response(rt, state, argument(call, 0), argument(call, 1));
}

//
// Returns the holder of a server response, or throws ERR_INVALID_THIS.
//
pub fn holder_of_response(rt: *Runtime, state: Value, this: Value) Thrown!Value {
    const holder = try holder_of(rt, state, this, "ServerResponse");
    if (!string.equals_latin1(rt, field(rt, holder, "kind"), "response")) {
        return node_shared.throw_invalid_this(rt, state, "ServerResponse");
    }
    return holder;
}

//
// assignSocket(socket): attaches the response to a socket, as
// ServerResponse.prototype.assignSocket does.
//
pub fn assign_socket_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of_response(rt, state, call.this);
    const socket = argument(call, 0);
    const socket_holder = try holder_of_socket(rt, state, socket);
    if (field(rt, socket_holder, "httpMessage") != null_value) {
        return throw_coded_error(
            rt,
            "Error",
            "ERR_HTTP_SOCKET_ASSIGNED",
            "Socket is already assigned",
        );
    }
    set_field(rt, socket_holder, "httpMessage", call.this);
    try sync_socket(rt, socket_holder);
    set_field(rt, holder, "socket", socket);
    _ = try emit(rt, call.this, "socket", &.{socket});
    try flush_message(rt, state, holder);
    return undefined_value;
}

//
// detachSocket(socket): detaches the response from its socket.
//
pub fn detach_socket_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of_response(rt, state, call.this);
    const socket = argument(call, 0);
    const socket_holder = try holder_of_socket(rt, state, socket);
    assert(field(rt, socket_holder, "httpMessage") == call.this);
    set_field(rt, socket_holder, "httpMessage", null_value);
    try sync_socket(rt, socket_holder);
    set_field(rt, holder, "socket", null_value);
    return undefined_value;
}

//
// writeInformation(statusCode[, headers][, callback]): writes a 1xx head,
// as ServerResponse.prototype.writeInformation does. Returns whether more
// may be written.
//
pub fn write_information_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of_response(rt, state, call.this);
    try check_headers_not_sent(rt, holder, "write");
    const status_value = argument(call, 0);
    const validate_integer = try node_shared.state_get(rt, state, "validateInteger");
    _ = try call_value(rt, validate_integer, undefined_value, &.{
        status_value,
        text(rt, "statusCode"),
        value_module.from_number(100),
        value_module.from_number(199),
    });
    const status_code: i64 = @intFromFloat(value_module.to_number_unchecked(status_value));
    if (status_code == 101) {
        return throw_invalid_status_code(rt, status_value);
    }
    var status_message: []const u8 = "unknown";
    if (core.status_text(@intCast(status_code))) |made| {
        status_message = made;
    }
    var head: std.ArrayList(u8) = .empty;
    defer head.deinit(runtime_state.system_allocator(rt));
    const gpa = runtime_state.system_allocator(rt);
    const first = std.fmt.allocPrint(
        gpa,
        "HTTP/1.1 {d} {s}\r\n",
        .{ status_code, status_message },
    ) catch {
        return node_crypto.out_of_memory(rt);
    };
    defer gpa.free(first);
    head.appendSlice(gpa, first) catch {
        return node_crypto.out_of_memory(rt);
    };
    const lenient = try is_lenient_header_validation(rt, holder);
    const headers = argument(call, 1);
    if (headers != undefined_value and headers != null_value) {
        if (is_array_value(rt, headers)) {
            const count = try node_shared.array_length(rt, headers);
            var pairs = false;
            if (count > 0) {
                pairs = is_array_value(rt, try node_shared.array_at(rt, headers, 0));
            }
            if (pairs) {
                var index: u64 = 0;
                while (index < count) : (index += 1) {
                    const pair = try node_shared.array_at(rt, headers, index);
                    const name = try node_shared.array_at(rt, pair, 0);
                    const value = try node_shared.array_at(rt, pair, 1);
                    try append_information_header(rt, &head, name, value, lenient);
                }
            } else {
                if (count % 2 != 0) {
                    return throw_coded_error(
                        rt,
                        "TypeError",
                        "ERR_INVALID_ARG_VALUE",
                        "The argument 'headers' is invalid. Received an array with an " ++
                            "odd number of elements",
                    );
                }
                var index: u64 = 0;
                while (index < count) : (index += 2) {
                    const name = try node_shared.array_at(rt, headers, index);
                    const value = try node_shared.array_at(rt, headers, index + 1);
                    try append_information_header(rt, &head, name, value, lenient);
                }
            }
        } else {
            const validate_object = try node_shared.state_get(rt, state, "validateObject");
            _ = try call_value(rt, validate_object, undefined_value, &.{
                headers,
                text(rt, "headers"),
            });
            const keys = try object_keys(rt, headers);
            const count = try node_shared.array_length(rt, keys);
            var index: u64 = 0;
            while (index < count) : (index += 1) {
                const key = try node_shared.array_at(rt, keys, index);
                const value = try object.get_property(rt, headers, key);
                try append_information_header(rt, &head, key, value, lenient);
            }
        }
    }
    head.appendSlice(gpa, "\r\n") catch {
        return node_crypto.out_of_memory(rt);
    };
    const more = try write_raw(
        rt,
        state,
        holder,
        text(rt, head.items),
        text(rt, "ascii"),
        argument(call, 2),
    );
    return bool_value(more);
}

//
// Appends one validated 1xx header line to `head`.
//
pub fn append_information_header(
    rt: *Runtime,
    head: *std.ArrayList(u8),
    name: Value,
    value: Value,
    lenient: bool,
) Thrown!void {
    assert(head.items.len > 0);
    try validate_header_name(rt, name, "Header name");
    try validate_header_value(rt, name, value, lenient);
    const gpa = runtime_state.system_allocator(rt);
    var name_bytes = try string_bytes(rt, try to_text(rt, name));
    defer name_bytes.deinit(gpa);
    head.appendSlice(gpa, name_bytes.items) catch {
        return node_crypto.out_of_memory(rt);
    };
    head.appendSlice(gpa, ": ") catch {
        return node_crypto.out_of_memory(rt);
    };
    var value_bytes = try string_bytes(rt, try to_text(rt, value));
    defer value_bytes.deinit(gpa);
    head.appendSlice(gpa, value_bytes.items) catch {
        return node_crypto.out_of_memory(rt);
    };
    head.appendSlice(gpa, "\r\n") catch {
        return node_crypto.out_of_memory(rt);
    };
}

//
// Throws ERR_HTTP_INVALID_STATUS_CODE for `value`.
//
pub fn throw_invalid_status_code(rt: *Runtime, value: Value) Thrown {
    assert(value != value_module.empty_value);
    var message: std.ArrayList(u8) = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    const gpa = runtime_state.system_allocator(rt);
    message.appendSlice(gpa, "Invalid status code: ") catch {
        return node_crypto.out_of_memory(rt);
    };
    const made = to_text(rt, value) catch {
        return node_crypto.out_of_memory(rt);
    };
    var bytes = string_bytes(rt, made) catch {
        return node_crypto.out_of_memory(rt);
    };
    defer bytes.deinit(gpa);
    message.appendSlice(gpa, bytes.items) catch {
        return node_crypto.out_of_memory(rt);
    };
    return throw_coded_error(rt, "RangeError", "ERR_HTTP_INVALID_STATUS_CODE", message.items);
}

//
// writeContinue([callback]): writes 100 Continue and notes it sent.
//
pub fn write_continue_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of_response(rt, state, call.this);
    _ = try call_method(rt, call.this, "writeInformation", &.{
        value_module.from_number(100),
        null_value,
        argument(call, 0),
    });
    set_field_bool(rt, holder, "sent100", true);
    try set_property(rt, call.this, "_sent100", true_value);
    return undefined_value;
}

//
// writeProcessing([callback]): writes 102 Processing.
//
pub fn write_processing_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    _ = try holder_of_response(rt, state, call.this);
    _ = try call_method(rt, call.this, "writeInformation", &.{
        value_module.from_number(102),
        null_value,
        argument(call, 0),
    });
    return undefined_value;
}

//
// writeEarlyHints(hints[, callback]): writes 103 Early Hints with the Link
// header, as ServerResponse.prototype.writeEarlyHints does.
//
pub fn write_early_hints_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    _ = try holder_of_response(rt, state, call.this);
    const hints = argument(call, 0);
    const validate_object = try node_shared.state_get(rt, state, "validateObject");
    _ = try call_value(rt, validate_object, undefined_value, &.{ hints, text(rt, "hints") });
    const link = try property(rt, hints, "link");
    if (link == null_value or link == undefined_value) {
        return undefined_value;
    }
    var link_text: Value = undefined;
    if (is_string(link)) {
        link_text = link;
    } else if (is_array_value(rt, link)) {
        link_text = try call_method(rt, link, "join", &.{text(rt, ", ")});
    } else {
        return throw_invalid_arg_type(
            rt,
            state,
            "hints.link",
            type_list(rt, &.{ "string", "Array" }),
            link,
        );
    }
    if (string.length_of(link_text) == 0) {
        return undefined_value;
    }
    if (try check_invalid_header_char(rt, link_text, false)) {
        return throw_coded_error(
            rt,
            "TypeError",
            "ERR_INVALID_CHAR",
            "Invalid character in header content [\"Link\"]",
        );
    }
    const headers = object.create_object(rt, null_value);
    try set_property(rt, headers, "Link", link_text);
    const keys = try object_keys(rt, hints);
    const count = try node_shared.array_length(rt, keys);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const key = try node_shared.array_at(rt, keys, index);
        if (is_string(key) and string.equals_latin1(rt, key, "link")) {
            continue;
        }
        const value = try object.get_property(rt, hints, key);
        try object.set_property(rt, headers, key, value);
    }
    _ = try call_method(rt, call.this, "writeInformation", &.{
        value_module.from_number(103),
        headers,
        argument(call, 1),
    });
    return undefined_value;
}

//
// _implicitHeader(): writeHead(statusCode), as ServerResponse does.
//
pub fn response_implicit_header_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of_response(rt, state, call.this);
    _ = holder;
    _ = try call_method(rt, call.this, "writeHead", &.{
        try property(rt, call.this, "statusCode"),
    });
    return undefined_value;
}

//
// writeHead(statusCode[, reason][, headers]): stores the status line and
// headers, as writeHead in lib/internal/http/server.js does. Returns the
// response.
//
pub fn write_head_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of_response(rt, state, call.this);
    try check_headers_not_sent(rt, holder, "write");
    const original = argument(call, 0);
    const number = try conversions.to_number(rt, original);
    const status_code: i64 = @intFromFloat(number);
    if (status_code < 100 or status_code > 999) {
        return throw_invalid_status_code(rt, original);
    }
    var reason = argument(call, 1);
    var headers_argument = argument(call, 2);
    const existing_message = try property(rt, call.this, "statusMessage");
    if (existing_message != undefined_value) {
        set_field(rt, holder, "statusMessage", existing_message);
    }
    if (is_string(reason)) {
        set_field(rt, holder, "statusMessage", reason);
    } else {
        if (!truthy(field(rt, holder, "statusMessage"))) {
            var message: []const u8 = "unknown";
            if (core.status_text(@intCast(status_code))) |made| {
                message = made;
            }
            set_field(rt, holder, "statusMessage", text(rt, message));
        }
        if (headers_argument == undefined_value or headers_argument == null_value) {
            headers_argument = reason;
        }
        reason = undefined_value;
    }
    set_field_number(rt, holder, "statusCode", @floatFromInt(status_code));
    try set_property(rt, call.this, "statusCode", value_module.from_number(
        @floatFromInt(status_code),
    ));
    try set_property(rt, call.this, "statusMessage", field(rt, holder, "statusMessage"));
    var headers: Value = headers_argument;
    var stored = false;
    const existing = field(rt, holder, "outHeaders");
    if (value_module.is_object(existing)) {
        if (is_array_value(rt, headers_argument)) {
            const count = try node_shared.array_length(rt, headers_argument);
            if (count % 2 != 0) {
                return throw_coded_error(
                    rt,
                    "TypeError",
                    "ERR_INVALID_ARG_VALUE",
                    "The argument 'headers' is invalid. Received an array with an " ++
                        "odd number of elements",
                );
            }
            var index: u64 = 0;
            while (index < count) : (index += 2) {
                const name = try node_shared.array_at(rt, headers_argument, index);
                _ = try call_method(rt, call.this, "removeHeader", &.{name});
            }
            index = 0;
            while (index < count) : (index += 2) {
                const name = try node_shared.array_at(rt, headers_argument, index);
                if (truthy(name)) {
                    const value = try node_shared.array_at(rt, headers_argument, index + 1);
                    _ = try call_method(rt, call.this, "appendHeader", &.{ name, value });
                }
            }
        } else if (truthy(headers_argument)) {
            const keys = try object_keys(rt, headers_argument);
            const count = try node_shared.array_length(rt, keys);
            var index: u64 = 0;
            while (index < count) : (index += 1) {
                const key = try node_shared.array_at(rt, keys, index);
                if (truthy(key)) {
                    const value = try object.get_property(rt, headers_argument, key);
                    _ = try call_method(rt, call.this, "setHeader", &.{ key, value });
                }
            }
        }
        headers = field(rt, holder, "outHeaders");
        stored = true;
    }
    const status_message = field(rt, holder, "statusMessage");
    var default_message: []const u8 = "unknown";
    if (core.status_text(@intCast(status_code))) |made| {
        default_message = made;
    }
    const is_default = is_string(status_message) and
        string.equals_latin1(rt, status_message, default_message);
    if (!is_default) {
        if (try check_invalid_header_char(rt, status_message, false)) {
            return throw_coded_error(
                rt,
                "TypeError",
                "ERR_INVALID_CHAR",
                "Invalid character in statusMessage",
            );
        }
    }
    var status_line: std.ArrayList(u8) = .empty;
    defer status_line.deinit(runtime_state.system_allocator(rt));
    const gpa = runtime_state.system_allocator(rt);
    const head = std.fmt.allocPrint(gpa, "HTTP/1.1 {d} ", .{status_code}) catch {
        return node_crypto.out_of_memory(rt);
    };
    defer gpa.free(head);
    status_line.appendSlice(gpa, head) catch {
        return node_crypto.out_of_memory(rt);
    };
    var message_bytes = try string_bytes(rt, try to_text(rt, status_message));
    defer message_bytes.deinit(gpa);
    status_line.appendSlice(gpa, message_bytes.items) catch {
        return node_crypto.out_of_memory(rt);
    };
    status_line.appendSlice(gpa, "\r\n") catch {
        return node_crypto.out_of_memory(rt);
    };
    if (status_code == 204 or status_code == 304 or
        (status_code >= 100 and status_code <= 199))
    {
        set_field_bool(rt, holder, "hasBody", false);
        try sync_outgoing(rt, holder);
    }
    if (field_bool(rt, holder, "expectContinue") and !field_bool(rt, holder, "sent100")) {
        set_field_bool(rt, holder, "shouldKeepAlive", false);
    }
    try store_header_block(
        rt,
        state,
        holder,
        text(rt, status_line.items),
        headers,
        stored,
    );
    return call.this;
}

//
// _finish() of a server response: 'prefinish', as node's does once the
// performance hooks are past.
//
pub fn response_finish_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of_response(rt, state, call.this);
    try emit_prefinish(rt, holder);
    return undefined_value;
}

//
// Validates one integer server option through node's validateInteger when
// present, returning its value or `fallback`.
//
pub fn integer_option(
    rt: *Runtime,
    state: Value,
    options: Value,
    name: []const u8,
    fallback: f64,
) Thrown!f64 {
    assert(name.len > 0);
    const value = try property(rt, options, name);
    if (value == undefined_value) {
        return fallback;
    }
    const validate_integer = try node_shared.state_get(rt, state, "validateInteger");
    _ = try call_value(rt, validate_integer, undefined_value, &.{
        value,
        text(rt, name),
        value_module.from_number(0),
    });
    return value_module.to_number_unchecked(value);
}

//
// Validates one boolean server option through node's validateBoolean when
// present, returning its value or `fallback`.
//
pub fn boolean_option(
    rt: *Runtime,
    state: Value,
    options: Value,
    name: []const u8,
    label: []const u8,
    fallback: Value,
) Thrown!Value {
    assert(name.len > 0);
    const value = try property(rt, options, name);
    if (value == undefined_value) {
        return fallback;
    }
    const validate_boolean = try node_shared.state_get(rt, state, "validateBoolean");
    _ = try call_value(rt, validate_boolean, undefined_value, &.{
        value,
        text(rt, label),
    });
    return value;
}

//
// Parses the uniqueHeaders option into an array of lower-case names, or
// null, as parseUniqueHeadersOption in outgoing.js does.
//
pub fn parse_unique_headers(rt: *Runtime, value: Value) Thrown!Value {
    assert(value != value_module.empty_value);
    if (!is_array_value(rt, value)) {
        return null_value;
    }
    const made = node_shared.make_array(rt);
    const count = try node_shared.array_length(rt, value);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const item = try node_shared.array_at(rt, value, index);
        const lower = try node_shared.call_method(rt, item, "toLowerCase", &.{});
        _ = try node_shared.array_push(rt, made, lower);
    }
    return made;
}

//
// Makes a server holder from `options`, validating in node's order as
// storeHTTPOptions in lib/internal/http/server.js does.
//
pub fn make_server_holder(
    rt: *Runtime,
    state: Value,
    options: Value,
    tls: bool,
) Thrown!Value {
    assert(value_module.is_object(state));
    const holder = make_record(rt);
    set_field(rt, holder, "kind", text(rt, "server"));
    set_field_bool(rt, holder, "listening", false);
    set_field_bool(rt, holder, "closed", false);
    set_field_bool(rt, holder, "tls", tls);
    set_field(rt, holder, "connections", node_shared.make_array(rt));
    var incoming_class = try property(rt, options, "IncomingMessage");
    if (!truthy(incoming_class)) {
        incoming_class = try node_shared.state_get(rt, state, "IncomingMessage");
    }
    set_field(rt, holder, "incomingClass", incoming_class);
    var response_class = try property(rt, options, "ServerResponse");
    if (!truthy(response_class)) {
        response_class = try node_shared.state_get(rt, state, "ServerResponse");
    }
    set_field(rt, holder, "responseClass", response_class);
    const max_header_size = try property(rt, options, "maxHeaderSize");
    if (max_header_size != undefined_value) {
        const validate_integer = try node_shared.state_get(rt, state, "validateInteger");
        _ = try call_value(rt, validate_integer, undefined_value, &.{
            max_header_size,
            text(rt, "maxHeaderSize"),
            value_module.from_number(0),
        });
    }
    set_field(rt, holder, "maxHeaderSize", max_header_size);
    const optimize = try boolean_option(
        rt,
        state,
        options,
        "optimizeEmptyRequests",
        "options.optimizeEmptyRequests",
        undefined_value,
    );
    set_field_bool(rt, holder, "optimizeEmptyRequests", truthy(optimize));
    const insecure = try boolean_option(
        rt,
        state,
        options,
        "insecureHTTPParser",
        "options.insecureHTTPParser",
        undefined_value,
    );
    set_field(rt, holder, "insecureHTTPParser", insecure);
    const validation = try property(rt, options, "httpValidation");
    if (validation != undefined_value) {
        const validate_one_of = try node_shared.state_get(rt, state, "validateOneOf");
        _ = try call_value(rt, validate_one_of, undefined_value, &.{
            validation,
            text(rt, "options.httpValidation"),
            type_list(rt, &.{ "strict", "relaxed", "insecure" }),
        });
        if (insecure != undefined_value) {
            return throw_coded_error(
                rt,
                "TypeError",
                "ERR_INVALID_ARG_VALUE",
                "The argument 'options.httpValidation' cannot be used together with " ++
                    "options.insecureHTTPParser",
            );
        }
    }
    set_field(rt, holder, "httpValidation", validation);
    const request_timeout = try integer_option(rt, state, options, "requestTimeout", 300000);
    set_field_number(rt, holder, "requestTimeout", request_timeout);
    var headers_fallback: f64 = 60000;
    if (request_timeout < headers_fallback) {
        headers_fallback = request_timeout;
    }
    const headers_timeout = try integer_option(
        rt,
        state,
        options,
        "headersTimeout",
        headers_fallback,
    );
    set_field_number(rt, holder, "headersTimeout", headers_timeout);
    if (request_timeout > 0 and headers_timeout > 0 and headers_timeout > request_timeout) {
        const constructor = try node_shared.state_get(rt, state, "ERR_OUT_OF_RANGE");
        return node_shared.throw_node_error(rt, constructor, &.{
            text(rt, "headersTimeout"),
            text(rt, "<= requestTimeout"),
            value_module.from_number(headers_timeout),
        });
    }
    set_field_number(rt, holder, "keepAliveTimeout", try integer_option(
        rt,
        state,
        options,
        "keepAliveTimeout",
        5000,
    ));
    set_field_number(rt, holder, "keepAliveTimeoutBuffer", try integer_option(
        rt,
        state,
        options,
        "keepAliveTimeoutBuffer",
        1000,
    ));
    set_field_number(rt, holder, "connectionsCheckingInterval", try integer_option(
        rt,
        state,
        options,
        "connectionsCheckingInterval",
        30000,
    ));
    const require_host = try boolean_option(
        rt,
        state,
        options,
        "requireHostHeader",
        "options.requireHostHeader",
        true_value,
    );
    set_field_bool(rt, holder, "requireHostHeader", truthy(require_host));
    const join_duplicates = try boolean_option(
        rt,
        state,
        options,
        "joinDuplicateHeaders",
        "options.joinDuplicateHeaders",
        undefined_value,
    );
    set_field(rt, holder, "joinDuplicateHeaders", join_duplicates);
    const reject_writes = try boolean_option(
        rt,
        state,
        options,
        "rejectNonStandardBodyWrites",
        "options.rejectNonStandardBodyWrites",
        false_value,
    );
    set_field_bool(rt, holder, "rejectNonStandardBodyWrites", truthy(reject_writes));
    var should_upgrade = try property(rt, options, "shouldUpgradeCallback");
    if (should_upgrade != undefined_value) {
        const validate_function = try node_shared.state_get(rt, state, "validateFunction");
        _ = try call_value(rt, validate_function, undefined_value, &.{
            should_upgrade,
            text(rt, "options.shouldUpgradeCallback"),
        });
    } else {
        should_upgrade = make_closure(rt, should_upgrade_body, "", 0, holder);
    }
    set_field(rt, holder, "shouldUpgradeCallback", should_upgrade);
    const no_delay = try property(rt, options, "noDelay");
    var no_delay_value = true;
    if (no_delay != undefined_value and no_delay != null_value) {
        no_delay_value = truthy(no_delay);
    }
    set_field_bool(rt, holder, "noDelay", no_delay_value);
    const keep_alive = try property(rt, options, "keepAlive");
    set_field_bool(rt, holder, "keepAlive", truthy(keep_alive));
    const keep_alive_delay = try property(rt, options, "keepAliveInitialDelay");
    var delay_value: f64 = 0;
    if (value_module.is_number(keep_alive_delay)) {
        delay_value = value_module.to_number_unchecked(keep_alive_delay);
    }
    set_field_number(rt, holder, "keepAliveInitialDelay", delay_value);
    const high_water = try property(rt, options, "highWaterMark");
    var high_water_value: f64 = 65536;
    if (value_module.is_number(high_water)) {
        high_water_value = value_module.to_number_unchecked(high_water);
    }
    set_field_number(rt, holder, "highWaterMark", high_water_value);
    set_field_number(rt, holder, "timeout", 0);
    set_field(rt, holder, "maxHeadersCount", null_value);
    set_field_number(rt, holder, "maxRequestsPerSocket", 0);
    set_field(rt, holder, "uniqueHeaders", try parse_unique_headers(
        rt,
        try property(rt, options, "uniqueHeaders"),
    ));
    assert(field_number(rt, holder, "requestTimeout") >= 0);
    return holder;
}

//
// The default shouldUpgradeCallback: whether 'upgrade' has listeners.
//
pub fn should_upgrade_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = define.slots_of(call.callee)[0];
    const server = field(rt, holder, "self");
    if (!value_module.is_object(server)) {
        return false_value;
    }
    const count = try listener_count(rt, server, "upgrade");
    return bool_value(count > 0);
}

//
// Puts node's own properties on a server instance in node's order.
//
pub fn define_server_properties(rt: *Runtime, instance: Value, holder: Value) Thrown!void {
    assert(value_module.is_object(instance));
    try set_property(rt, instance, "maxHeaderSize", field(rt, holder, "maxHeaderSize"));
    try set_property(rt, instance, "insecureHTTPParser", field(rt, holder, "insecureHTTPParser"));
    try set_property(rt, instance, "httpValidation", field(rt, holder, "httpValidation"));
    try set_property(rt, instance, "requestTimeout", value_module.from_number(
        field_number(rt, holder, "requestTimeout"),
    ));
    try set_property(rt, instance, "headersTimeout", value_module.from_number(
        field_number(rt, holder, "headersTimeout"),
    ));
    try set_property(rt, instance, "keepAliveTimeout", value_module.from_number(
        field_number(rt, holder, "keepAliveTimeout"),
    ));
    try set_property(rt, instance, "keepAliveTimeoutBuffer", value_module.from_number(
        field_number(rt, holder, "keepAliveTimeoutBuffer"),
    ));
    try set_property(rt, instance, "connectionsCheckingInterval", value_module.from_number(
        field_number(rt, holder, "connectionsCheckingInterval"),
    ));
    try set_property(rt, instance, "requireHostHeader", bool_value(
        field_bool(rt, holder, "requireHostHeader"),
    ));
    try set_property(rt, instance, "joinDuplicateHeaders", field(
        rt,
        holder,
        "joinDuplicateHeaders",
    ));
    try set_property(rt, instance, "rejectNonStandardBodyWrites", bool_value(
        field_bool(rt, holder, "rejectNonStandardBodyWrites"),
    ));
    try set_property(rt, instance, "shouldUpgradeCallback", field(
        rt,
        holder,
        "shouldUpgradeCallback",
    ));
}

//
// Puts the TLS option properties node's https Server holds on an https
// server instance, with node's defaults and the options a program gave.
// TLS itself is not implemented yet, as docs/http.md records, so the
// values are stored and listening throws ERR_NOT_IMPLEMENTED; no secure
// context is made from them, where node validates certificate material
// here and throws for material it cannot read.
//
pub fn define_https_server_properties(
    rt: *Runtime,
    state: Value,
    instance: Value,
    options: Value,
) Thrown!void {
    assert(value_module.is_object(instance));
    try set_property(rt, instance, "_contexts", node_shared.make_array(rt));
    const names = [_][]const u8{
        "requestCert",     "rejectUnauthorized", "ALPNCallback", "ALPNProtocols",
        "pfx",             "key",                "passphrase",   "cert",
        "clientCertEngine", "ca",                "minVersion",   "maxVersion",
        "secureProtocol",  "crl",                "sigalgs",      "ciphers",
        "ecdhCurve",       "dhparam",            "honorCipherOrder",
        "secureOptions",   "sessionIdContext",   "privateKeyIdentifier",
        "privateKeyEngine", "certificateCompression",
    };
    for (names) |name| {
        var value = try property(rt, options, name);
        if (value == undefined_value) {
            if (std.mem.eql(u8, name, "requestCert")) {
                value = false_value;
            } else if (std.mem.eql(u8, name, "rejectUnauthorized")) {
                value = true_value;
            } else if (std.mem.eql(u8, name, "honorCipherOrder")) {
                value = true_value;
            } else if (std.mem.eql(u8, name, "ALPNProtocols")) {
                value = try buffer_from_bytes(rt, state, "\x08http/1.1");
            } else if (std.mem.eql(u8, name, "sessionIdContext")) {
                value = try make_session_id_context(rt, state);
            }
        }
        try set_property(rt, instance, name, value);
    }
    try set_property(rt, instance, "_sharedCreds", object.create_plain_object(rt));
}

//
// Returns a session id context text of 32 hex characters, as node's
// https Server generates one per server. The value is a counter the
// module state holds, hashed into hex; it names no session, since TLS
// sessions are not implemented yet.
//
pub fn make_session_id_context(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const count = field_number(rt, state, "sessionIdCount") + 1;
    set_field_number(rt, state, "sessionIdCount", count);
    var seed: u64 = @intFromFloat(count);
    seed = seed *% 0x9e3779b97f4a7c15 +% 0x2545f4914f6cdd1d;
    var buffer: [32]u8 = undefined;
    var index: usize = 0;
    while (index < buffer.len) : (index += 1) {
        seed ^= seed << 13;
        seed ^= seed >> 7;
        seed ^= seed << 17;
        buffer[index] = "0123456789abcdef"[@intCast(seed & 15)];
    }
    return text(rt, &buffer);
}

//
// Makes a server instance of class `class_name` from options and an
// optional request listener, as the Server constructor in
// lib/internal/http/server.js does: the HTTP fields first, then
// net.Server on the same instance with allowHalfOpen and the socket
// options, then httpAllowHalfOpen, timeout, maxHeadersCount and
// maxRequestsPerSocket. The request listener, the connection listener
// and the listening listener register in node's order.
//
pub fn make_server(
    rt: *Runtime,
    state: Value,
    class_name: []const u8,
    options_argument: Value,
    listener_argument: Value,
    tls: bool,
) Thrown!Value {
    assert(class_name.len > 0);
    var options = options_argument;
    var listener = listener_argument;
    if (is_function(options)) {
        listener = options;
        options = object.create_plain_object(rt);
    } else if (options == undefined_value or options == null_value) {
        options = object.create_plain_object(rt);
    } else {
        const validate_object = try node_shared.state_get(rt, state, "validateObject");
        _ = try call_value(rt, validate_object, undefined_value, &.{
            options,
            text(rt, "options"),
        });
    }
    const holder = try make_server_holder(rt, state, options, tls);
    set_field(rt, holder, "options", options);
    const constructor = try node_shared.state_get(rt, state, class_name);
    const prototype = try prototype_of(rt, constructor);
    const instance = object.create_object(rt, prototype);
    try hold(rt, state, instance, holder);
    try define_server_properties(rt, instance, holder);
    if (tls) {
        try define_https_server_properties(rt, state, instance, options);
    }
    const emitter_class = try node_shared.state_get(rt, state, "EventEmitter");
    _ = try call_value(rt, emitter_class, instance, &.{});
    if (truthy(listener)) {
        _ = try call_method(rt, instance, "on", &.{ text(rt, "request"), listener });
    }
    const net_options = object.create_plain_object(rt);
    try set_property(rt, net_options, "allowHalfOpen", true_value);
    try set_property(rt, net_options, "noDelay", bool_value(field_bool(rt, holder, "noDelay")));
    try set_property(rt, net_options, "keepAlive", bool_value(
        field_bool(rt, holder, "keepAlive"),
    ));
    try set_property(rt, net_options, "keepAliveInitialDelay", value_module.from_number(
        field_number(rt, holder, "keepAliveInitialDelay"),
    ));
    try set_property(rt, net_options, "highWaterMark", value_module.from_number(
        field_number(rt, holder, "highWaterMark"),
    ));
    const record = make_record(rt);
    set_field(rt, record, "state", state);
    set_field(rt, record, "holder", holder);
    const connection_listener = make_closure(
        rt,
        connection_listener_body,
        "connectionListener",
        1,
        record,
    );
    set_field(rt, holder, "connectionListener", connection_listener);
    const net_state = try node_shared.state_get(rt, state, "netState");
    try node_net.init_server(rt, net_state, instance, net_options, connection_listener);
    try set_property(rt, instance, "httpAllowHalfOpen", false_value);
    var timeout = try property(rt, options, "timeout");
    if (timeout == undefined_value) {
        timeout = value_module.from_number(0);
    }
    try set_property(rt, instance, "timeout", timeout);
    var max_headers = try property(rt, options, "maxHeadersCount");
    if (max_headers == undefined_value) {
        max_headers = null_value;
    }
    try set_property(rt, instance, "maxHeadersCount", max_headers);
    set_field(rt, holder, "maxHeadersCount", max_headers);
    if (!tls) {
        var max_requests = try property(rt, options, "maxRequestsPerSocket");
        if (max_requests == undefined_value) {
            max_requests = value_module.from_number(0);
        }
        try set_property(rt, instance, "maxRequestsPerSocket", max_requests);
    }
    const listening_listener = make_closure(rt, server_listening_body, "", 0, record);
    _ = try call_method(rt, instance, "on", &.{ text(rt, "listening"), listening_listener });
    assert(value_module.is_object(instance));
    return instance;
}

//
// The 'listening' listener every server holds: node starts its
// connection checking interval here, which cuts off headers and requests
// that take too long. jsn enforces those timeouts through the socket
// timeout set on each connection instead, as docs/http.md records, so
// this records that the server is listening and does no more.
//
pub fn server_listening_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = define.slots_of(call.callee)[0];
    const holder = field(rt, record, "holder");
    set_field_bool(rt, holder, "listening", true);
    return undefined_value;
}

//
// Server([options][, requestListener]): an HTTP server, callable with or
// without new as node's function constructor allows.
//
pub fn server_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    assert(value_module.is_object(state));
    return make_server(rt, state, "Server", argument(call, 0), argument(call, 1), false);
}

//
// createServer([options][, requestListener]): a new Server.
//
pub fn create_server_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    assert(value_module.is_object(state));
    return make_server(rt, state, "Server", argument(call, 0), argument(call, 1), false);
}

//
// Returns the holder of a server, or throws ERR_INVALID_THIS.
//
pub fn holder_of_server(rt: *Runtime, state: Value, this: Value) Thrown!Value {
    const holder = try holder_of(rt, state, this, "Server");
    if (!string.equals_latin1(rt, field(rt, holder, "kind"), "server")) {
        return node_shared.throw_invalid_this(rt, state, "Server");
    }
    return holder;
}

//
// Reads server instance properties a program may have changed back into the
// holder before use, as node's fields are the properties themselves.
//
pub fn read_server(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    const instance = field(rt, holder, "self");
    if (!value_module.is_object(instance)) {
        return;
    }
    const names = [_][]const u8{
        "requestTimeout", "headersTimeout", "keepAliveTimeout",
        "keepAliveTimeoutBuffer", "timeout", "maxRequestsPerSocket",
    };
    for (names) |name| {
        const value = try property(rt, instance, name);
        if (value_module.is_number(value)) {
            set_field_number(rt, holder, name, value_module.to_number_unchecked(value));
        }
    }
    set_field(rt, holder, "maxHeaderSize", try property(rt, instance, "maxHeaderSize"));
    set_field(rt, holder, "maxHeadersCount", try property(rt, instance, "maxHeadersCount"));
    set_field(rt, holder, "insecureHTTPParser", try property(
        rt,
        instance,
        "insecureHTTPParser",
    ));
    set_field(rt, holder, "httpValidation", try property(rt, instance, "httpValidation"));
    set_field_bool(rt, holder, "requireHostHeader", truthy(
        try property(rt, instance, "requireHostHeader"),
    ));
    set_field(rt, holder, "joinDuplicateHeaders", try property(
        rt,
        instance,
        "joinDuplicateHeaders",
    ));
    set_field_bool(rt, holder, "rejectNonStandardBodyWrites", truthy(
        try property(rt, instance, "rejectNonStandardBodyWrites"),
    ));
}

//
// listen(...): an https server cannot listen until TLS lands, so it
// throws ERR_NOT_IMPLEMENTED, as docs/http.md records. An http server
// inherits net.Server.listen and never reaches this body.
//
pub fn https_server_listen_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    _ = try holder_of_server(rt, state, call.this);
    return throw_not_implemented_tls(rt, "https.Server.listen");
}

//
// Throws ERR_NOT_IMPLEMENTED for a TLS operation, as docs/http.md records
// until node:tls lands.
//
pub fn throw_not_implemented_tls(rt: *Runtime, what: []const u8) Thrown {
    assert(what.len > 0);
    var message: std.ArrayList(u8) = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    const gpa = runtime_state.system_allocator(rt);
    message.appendSlice(gpa, what) catch {
        return node_crypto.out_of_memory(rt);
    };
    message.appendSlice(gpa, " is not implemented: TLS is not in jsn yet") catch {
        return node_crypto.out_of_memory(rt);
    };
    return throw_coded_error(rt, "Error", "ERR_NOT_IMPLEMENTED", message.items);
}

//
// close([callback]): destroys idle connections, then net.Server.close
// stops listening and calls back when every connection is gone, as
// Server.prototype.close does. Returns the server.
//
pub fn server_close_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of_server(rt, state, call.this);
    try close_idle_connections(rt, state, holder);
    const net_server = try node_shared.state_get(rt, state, "netServer");
    const net_prototype = try prototype_of(rt, net_server);
    const net_close = try property(rt, net_prototype, "close");
    const callback = argument(call, 0);
    if (is_function(callback)) {
        _ = try call_value(rt, net_close, call.this, &.{callback});
    } else {
        _ = try call_value(rt, net_close, call.this, &.{});
    }
    return call.this;
}

//
// closeAllConnections(): destroys every connection socket.
//
pub fn close_all_connections_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of_server(rt, state, call.this);
    const connections = field(rt, holder, "connections");
    const copy = node_shared.make_array(rt);
    const count = try node_shared.array_length(rt, connections);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        _ = try node_shared.array_push(rt, copy, try node_shared.array_at(rt, connections, index));
    }
    index = 0;
    while (index < count) : (index += 1) {
        const socket = try node_shared.array_at(rt, copy, index);
        _ = try call_method(rt, socket, "destroy", &.{});
    }
    return undefined_value;
}

//
// closeIdleConnections(): destroys connections with no unfinished response.
//
pub fn close_idle_connections_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of_server(rt, state, call.this);
    try close_idle_connections(rt, state, holder);
    return undefined_value;
}

//
// Destroys the idle connections of server holder `holder`.
//
pub fn close_idle_connections(rt: *Runtime, state: Value, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    const connections = field(rt, holder, "connections");
    const copy = node_shared.make_array(rt);
    const count = try node_shared.array_length(rt, connections);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        _ = try node_shared.array_push(rt, copy, try node_shared.array_at(rt, connections, index));
    }
    index = 0;
    while (index < count) : (index += 1) {
        const socket = try node_shared.array_at(rt, copy, index);
        const socket_holder = try holder_or_undefined(rt, state, socket);
        if (!value_module.is_object(socket_holder)) {
            continue;
        }
        const message = field(rt, socket_holder, "httpMessage");
        if (value_module.is_object(message)) {
            const message_holder = try holder_or_undefined(rt, state, message);
            if (value_module.is_object(message_holder) and
                !field_bool(rt, message_holder, "finished"))
            {
                continue;
            }
        }
        _ = try call_method(rt, socket, "destroy", &.{});
    }
}

//
// setTimeout(msecs[, callback]): sets the server socket timeout. Returns
// the server.
//
pub fn server_set_timeout_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of_server(rt, state, call.this);
    const timeout = argument(call, 0);
    if (value_module.is_number(timeout)) {
        set_field_number(rt, holder, "timeout", value_module.to_number_unchecked(timeout));
        try set_property(rt, call.this, "timeout", timeout);
    }
    const callback = argument(call, 1);
    if (truthy(callback)) {
        _ = try call_method(rt, call.this, "on", &.{ text(rt, "timeout"), callback });
    }
    return call.this;
}

//
// The 'connection' listener every server holds: sets the socket up for
// HTTP, as connectionListener in lib/internal/http/server.js does. It is
// also the _connectionListener export, called with the server as this.
//
pub fn connection_listener_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of_server(rt, state, call.this);
    const socket = argument(call, 0);
    try setup_server_socket(rt, state, holder, socket);
    return undefined_value;
}

//
// Sets an accepted socket up for HTTP on server holder `holder`.
//
pub fn setup_server_socket(
    rt: *Runtime,
    state: Value,
    holder: Value,
    socket: Value,
) Thrown!void {
    assert(value_module.is_object(holder));
    try read_server(rt, holder);
    const socket_holder = try holder_of_socket(rt, state, socket);
    set_field(rt, socket_holder, "server", field(rt, holder, "self"));
    set_field_bool(rt, socket_holder, "connected", true);
    set_field_number(rt, socket_holder, "highWaterMark", field_number(rt, holder, "highWaterMark"));
    var timeout = field_number(rt, holder, "timeout");
    if (timeout == 0) {
        timeout = field_number(rt, holder, "headersTimeout");
    }
    if (timeout != 0) {
        _ = try call_method(rt, socket, "setTimeout", &.{value_module.from_number(timeout)});
    }
    const connections = field(rt, holder, "connections");
    _ = try node_shared.array_push(rt, connections, socket);
    try sync_socket(rt, socket_holder);
}

//
// Notes a closed server socket: removes it from the connections and lets a
// closing server finish, as socketOnClose does.
//
pub fn server_socket_closed(
    rt: *Runtime,
    state: Value,
    server: Value,
    socket: Value,
) Thrown!void {
    assert(value_module.is_object(server));
    const holder = try holder_or_undefined(rt, state, server);
    if (!value_module.is_object(holder)) {
        return;
    }
    const connections = field(rt, holder, "connections");
    const count = try node_shared.array_length(rt, connections);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        if (try node_shared.array_at(rt, connections, index) == socket) {
            _ = try call_method(rt, connections, "splice", &.{
                value_module.from_number(@floatFromInt(index)),
                value_module.from_number(1),
            });
            break;
        }
    }
    const socket_holder = try holder_or_undefined(rt, state, socket);
    if (value_module.is_object(socket_holder)) {
        const incoming = field(rt, socket_holder, "incoming");
        if (value_module.is_object(incoming)) {
            const error_value = try make_coded_error(
                rt,
                "Error",
                "ECONNRESET",
                "aborted",
            );
            _ = try call_method(rt, incoming, "destroy", &.{error_value});
        }
        const queue = field(rt, socket_holder, "outgoingQueue");
        const queued = try node_shared.array_length(rt, queue);
        var queue_index: u64 = 0;
        while (queue_index < queued) : (queue_index += 1) {
            const message = try node_shared.array_at(rt, queue, queue_index);
            const error_value = try make_coded_error(rt, "Error", "ECONNRESET", "aborted");
            _ = try call_method(rt, message, "destroy", &.{error_value});
        }
    }
}

//
// Returns whether header validation is lenient for server holder `holder`,
// from httpValidation and insecureHTTPParser, as calculateLenientFlags
// reads them.
//
pub fn server_lenient(rt: *Runtime, holder: Value) bool {
    assert(value_module.is_object(holder));
    const validation = field(rt, holder, "httpValidation");
    if (is_string(validation)) {
        return !string.equals_latin1(rt, validation, "strict");
    }
    const insecure = field(rt, holder, "insecureHTTPParser");
    if (value_module.is_boolean(insecure)) {
        return insecure == true_value;
    }
    return false;
}

//
// Returns the parser limits of server holder `holder`.
//
pub fn server_parser_limits(
    rt: *Runtime,
    holder: Value,
    max_header_size: *u32,
    max_header_pairs: *u32,
) void {
    assert(value_module.is_object(holder));
    max_header_size.* = 0;
    const size = field(rt, holder, "maxHeaderSize");
    if (value_module.is_number(size)) {
        max_header_size.* = @intCast(@as(i64, @intFromFloat(
            value_module.to_number_unchecked(size),
        )));
    }
    max_header_pairs.* = core.max_header_pairs_default;
    const count = field(rt, holder, "maxHeadersCount");
    if (value_module.is_number(count)) {
        const pairs = value_module.to_number_unchecked(count) * 2;
        max_header_pairs.* = @intCast(@as(i64, @intFromFloat(pairs)));
    }
}

//
// Handles bytes read from a socket: feeds the parser and dispatches its
// events to the server or client side, as socketOnData does. Upgraded
// sockets hand bytes to the 'upgrade' listener's socket instead.
//
pub fn handle_socket_bytes(
    rt: *Runtime,
    state: Value,
    holder: Value,
    bytes: []const u8,
) Thrown!void {
    assert(value_module.is_object(holder));
    if (field_bool(rt, holder, "upgraded")) {
        return;
    }
    const server = field(rt, holder, "server");
    const agent = field(rt, holder, "agent");
    var parser: *core.Parser = undefined;
    if (value_module.is_object(server)) {
        const server_holder = try holder_or_undefined(rt, state, server);
        var max_header_size: u32 = 0;
        var max_header_pairs: u32 = 0;
        server_parser_limits(rt, server_holder, &max_header_size, &max_header_pairs);
        parser = socket_parser(
            rt,
            holder,
            .request,
            max_header_size,
            max_header_pairs,
            server_lenient(rt, server_holder),
        );
    } else if (value_module.is_object(agent)) {
        parser = socket_parser(rt, holder, .response, 0, core.max_header_pairs_default, false);
        const message = field(rt, holder, "httpMessage");
        if (value_module.is_object(message)) {
            const message_holder = try holder_or_undefined(rt, state, message);
            if (value_module.is_object(message_holder)) {
                const method = field(rt, message_holder, "method");
                if (is_string(method)) {
                    var method_bytes = try string_bytes(rt, method);
                    defer method_bytes.deinit(runtime_state.system_allocator(rt));
                    parser.expect_response(method_bytes.items);
                }
            }
        }
    } else {
        return;
    }
    const gpa = runtime_state.system_allocator(rt);
    parser.feed(gpa, bytes) catch {
        return node_crypto.out_of_memory(rt);
    };
    try dispatch_parser_events(rt, state, holder, parser);
}

//
// Dispatches parser events until the parser needs more bytes.
//
pub fn dispatch_parser_events(
    rt: *Runtime,
    state: Value,
    holder: Value,
    parser: *core.Parser,
) Thrown!void {
    assert(value_module.is_object(holder));
    const gpa = runtime_state.system_allocator(rt);
    while (true) {
        var event = parser.next_event(gpa) catch {
            return node_crypto.out_of_memory(rt);
        };
        switch (event) {
            .none => {
                core.event_deinit(gpa, &event);
                return;
            },
            .head => |head| {
                const keep_alive = head.keep_alive;
                const upgrade = head.upgrade;
                const expect_continue = head.expect_continue;
                try handle_head(rt, state, holder, &event.head);
                core.event_deinit(gpa, &event);
                _ = keep_alive;
                _ = upgrade;
                _ = expect_continue;
                if (field_bool(rt, holder, "closed")) {
                    return;
                }
            },
            .body => |body| {
                try handle_body(rt, state, holder, body);
                core.event_deinit(gpa, &event);
            },
            .trailers => |trailers| {
                try handle_trailers(rt, state, holder, trailers);
                core.event_deinit(gpa, &event);
            },
            .message_complete => {
                core.event_deinit(gpa, &event);
                try handle_message_complete(rt, state, holder, parser);
                if (field_bool(rt, holder, "closed") or
                    field_bool(rt, holder, "upgraded"))
                {
                    return;
                }
            },
            .parse_error => |failure| {
                const message = core.parse_failure_message(gpa, failure) catch {
                    return node_crypto.out_of_memory(rt);
                };
                defer gpa.free(message);
                const error_value = try make_coded_error(rt, "Error", failure.code, message);
                node_shared.define_data(
                    rt,
                    error_value,
                    "bytesParsed",
                    value_module.from_number(0),
                    attribute.default_data,
                );
                core.event_deinit(gpa, &event);
                try handle_socket_error(rt, state, holder, error_value);
                return;
            },
        }
    }
}

//
// Fills an incoming message from a parser head: version, method or status,
// raw headers and counts, as the parser's onIncoming setup does.
//
pub fn fill_incoming_head(
    rt: *Runtime,
    state: Value,
    incoming: Value,
    head: *const core.Head,
) Thrown!void {
    assert(value_module.is_object(incoming));
    const holder = try holder_or_undefined(rt, state, incoming);
    try set_property(rt, incoming, "httpVersionMajor", value_module.from_number(
        @floatFromInt(head.version_major),
    ));
    try set_property(rt, incoming, "httpVersionMinor", value_module.from_number(
        @floatFromInt(head.version_minor),
    ));
    var version: [8]u8 = undefined;
    const version_text = std.fmt.bufPrint(
        &version,
        "{d}.{d}",
        .{ head.version_major, head.version_minor },
    ) catch unreachable;
    try set_property(rt, incoming, "httpVersion", text(rt, version_text));
    if (head.method) |method| {
        try set_property(rt, incoming, "method", text(rt, method));
    }
    if (head.url) |url| {
        try set_property(rt, incoming, "url", text(rt, url));
    }
    if (head.kind == .response) {
        try set_property(rt, incoming, "statusCode", value_module.from_number(
            @floatFromInt(head.status_code),
        ));
        if (head.status_message) |message| {
            try set_property(rt, incoming, "statusMessage", text(rt, message));
        } else {
            try set_property(rt, incoming, "statusMessage", text(rt, ""));
        }
    }
    const raw = node_shared.make_array(rt);
    for (head.headers) |pair| {
        _ = try node_shared.array_push(rt, raw, text(rt, pair.name));
        _ = try node_shared.array_push(rt, raw, text(rt, pair.value));
    }
    try set_property(rt, incoming, "rawHeaders", raw);
    if (value_module.is_object(holder)) {
        set_field_number(rt, holder, "headersCount", @floatFromInt(head.headers.len * 2));
        set_field(rt, holder, "headers", null_value);
        set_field(rt, holder, "headersDistinct", null_value);
    }
    try set_property(rt, incoming, "upgrade", bool_value(head.upgrade));
}

//
// Handles a parser head on the server or client side.
//
pub fn handle_head(
    rt: *Runtime,
    state: Value,
    holder: Value,
    head: *const core.Head,
) Thrown!void {
    assert(value_module.is_object(holder));
    const server = field(rt, holder, "server");
    if (value_module.is_object(server)) {
        try server_head(rt, state, holder, server, head);
        return;
    }
    try client_head(rt, state, holder, head);
}

//
// Handles a request head: makes req and res, applies the host, request
// limit and expect rules, and emits 'request', 'checkContinue',
// 'checkExpectation', 'upgrade' or 'connect', as parserOnIncoming does.
//
pub fn server_head(
    rt: *Runtime,
    state: Value,
    holder: Value,
    server: Value,
    head: *const core.Head,
) Thrown!void {
    assert(value_module.is_object(server));
    const server_holder = try holder_or_undefined(rt, state, server);
    try read_server(rt, server_holder);
    const socket = field(rt, holder, "self");
    if (field_bool(rt, holder, "destroyed")) {
        return;
    }
    const incoming_class = field(rt, server_holder, "incomingClass");
    var req: Value = undefined;
    if (incoming_class == try node_shared.state_get(rt, state, "IncomingMessage")) {
        req = try make_incoming(rt, state, socket);
    } else {
        req = try function.construct(rt, incoming_class, &.{socket}, incoming_class);
        const req_holder = try holder_or_undefined(rt, state, req);
        if (!value_module.is_object(req_holder)) {
            const made_holder = make_record(rt);
            set_field(rt, made_holder, "kind", text(rt, "incoming"));
            set_field(rt, made_holder, "socket", socket);
            set_field(rt, made_holder, "headers", null_value);
            set_field_number(rt, made_holder, "headersCount", 0);
            set_field(rt, made_holder, "headersDistinct", null_value);
            set_field(rt, made_holder, "trailers", null_value);
            set_field_number(rt, made_holder, "trailersCount", 0);
            set_field(rt, made_holder, "trailersDistinct", null_value);
            set_field(rt, made_holder, "abortController", null_value);
            set_field(rt, made_holder, "abortSocket", null_value);
            set_field(rt, made_holder, "abortListener", null_value);
            set_field_bool(rt, made_holder, "abortDetached", false);
            try hold(rt, state, req, made_holder);
        }
    }
    try fill_incoming_head(rt, state, req, head);
    const join_duplicates = field(rt, server_holder, "joinDuplicateHeaders");
    if (join_duplicates != undefined_value) {
        try set_property(rt, req, "joinDuplicateHeaders", join_duplicates);
    }
    set_field(rt, holder, "incoming", req);
    set_field_bool(rt, holder, "incomingComplete", false);
    set_field_bool(rt, holder, "keepAlive", head.keep_alive);
    var upgrade = head.upgrade;
    if (upgrade) {
        var is_connect = false;
        if (head.method) |method| {
            is_connect = std.mem.eql(u8, method, "CONNECT");
        }
        var should = is_connect;
        if (!should) {
            const callback = field(rt, server_holder, "shouldUpgradeCallback");
            const answer = try call_value(rt, callback, server, &.{req});
            should = truthy(answer);
        }
        upgrade = should;
        try set_property(rt, req, "upgrade", bool_value(upgrade));
        if (upgrade) {
            set_field_bool(rt, holder, "pendingUpgrade", true);
            set_field_bool(rt, holder, "pendingConnect", is_connect);
            return;
        }
    }
    const response_class = field(rt, server_holder, "responseClass");
    const options = object.create_plain_object(rt);
    try set_property(rt, options, "highWaterMark", value_module.from_number(
        field_number(rt, holder, "highWaterMark"),
    ));
    try set_property(rt, options, "rejectNonStandardBodyWrites", bool_value(
        field_bool(rt, server_holder, "rejectNonStandardBodyWrites"),
    ));
    var res: Value = undefined;
    if (response_class == try node_shared.state_get(rt, state, "ServerResponse")) {
        res = try make_server_response(rt, state, req, options);
    } else {
        res = try function.construct(rt, response_class, &.{ req, options }, response_class);
    }
    const res_holder = try holder_or_undefined(rt, state, res);
    if (value_module.is_object(res_holder)) {
        set_field_number(rt, res_holder, "keepAliveTimeout", field_number(
            rt,
            server_holder,
            "keepAliveTimeout",
        ));
        set_field_number(rt, res_holder, "maxRequestsPerSocket", field_number(
            rt,
            server_holder,
            "maxRequestsPerSocket",
        ));
        set_field(rt, res_holder, "uniqueHeaders", field(rt, server_holder, "uniqueHeaders"));
        set_field(rt, res_holder, "server", server);
        set_field_bool(rt, res_holder, "shouldKeepAlive", head.keep_alive);
        if (head.expect_continue) {
            set_field_bool(rt, res_holder, "expectContinue", true);
            try set_property(rt, res, "_expect_continue", true_value);
        }
        try sync_outgoing(rt, res_holder);
    }
    set_field(rt, holder, "response", res);
    if (field(rt, holder, "httpMessage") != null_value) {
        const queue = field(rt, holder, "outgoingQueue");
        _ = try node_shared.array_push(rt, queue, res);
    } else {
        _ = try call_method(rt, res, "assignSocket", &.{socket});
    }
    const record = make_record(rt);
    set_field(rt, record, "state", state);
    set_field(rt, record, "holder", holder);
    set_field(rt, record, "server", server);
    set_field(rt, record, "req", req);
    set_field(rt, record, "res", res);
    const finish_listener = make_closure(rt, response_finish_listener_body, "", 0, record);
    _ = try call_method(rt, res, "on", &.{ text(rt, "finish"), finish_listener });
    var handled = false;
    if (head.version_major == 1 and head.version_minor == 1) {
        const req_holder = try holder_or_undefined(rt, state, req);
        if (field_bool(rt, server_holder, "requireHostHeader")) {
            const host = try get_raw_header(rt, req_holder, "host", false);
            if (host == undefined_value) {
                const headers = node_shared.make_array(rt);
                _ = try node_shared.array_push(rt, headers, text(rt, "Connection"));
                _ = try node_shared.array_push(rt, headers, text(rt, "close"));
                _ = try call_method(rt, res, "writeHead", &.{
                    value_module.from_number(400),
                    headers,
                });
                _ = try call_method(rt, res, "end", &.{});
                return;
            }
        }
        const max_requests = field_number(rt, server_holder, "maxRequestsPerSocket");
        if (max_requests > 0) {
            const requests = field_number(rt, holder, "requestsCount") + 1;
            set_field_number(rt, holder, "requestsCount", requests);
            if (value_module.is_object(res_holder)) {
                set_field_bool(
                    rt,
                    res_holder,
                    "maxRequestsOnConnectionReached",
                    max_requests <= requests,
                );
                try sync_outgoing(rt, res_holder);
            }
            if (max_requests < requests) {
                handled = true;
                _ = try emit(rt, server, "dropRequest", &.{ req, socket });
                _ = try call_method(rt, res, "writeHead", &.{value_module.from_number(503)});
                _ = try call_method(rt, res, "end", &.{});
            }
        }
        if (!handled) {
            const expect = try get_raw_header(rt, req_holder, "expect", true);
            if (expect != undefined_value) {
                handled = true;
                var is_continue = false;
                if (is_string(expect)) {
                    var expect_bytes = try string_bytes(rt, expect);
                    defer expect_bytes.deinit(runtime_state.system_allocator(rt));
                    is_continue = core.ascii_equal_ignore_case(
                        expect_bytes.items,
                        "100-continue",
                    );
                }
                if (is_continue) {
                    if (try listener_count(rt, server, "checkContinue") > 0) {
                        _ = try emit(rt, server, "checkContinue", &.{ req, res });
                    } else {
                        _ = try call_method(rt, res, "writeContinue", &.{});
                        _ = try emit(rt, server, "request", &.{ req, res });
                    }
                } else if (try listener_count(rt, server, "checkExpectation") > 0) {
                    _ = try emit(rt, server, "checkExpectation", &.{ req, res });
                } else {
                    _ = try call_method(rt, res, "writeHead", &.{
                        value_module.from_number(417),
                    });
                    _ = try call_method(rt, res, "end", &.{});
                }
            }
        }
    }
    if (!handled) {
        _ = try emit(rt, server, "request", &.{ req, res });
    }
}

//
// The 'finish' listener of a server response: resOnFinish, moving to the
// next pipelined response or the keep-alive timeout or closing.
//
pub fn response_finish_listener_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = define.slots_of(call.callee)[0];
    const state = field(rt, record, "state");
    const holder = field(rt, record, "holder");
    const server = field(rt, record, "server");
    const req = field(rt, record, "req");
    const res = field(rt, record, "res");
    const req_holder = try holder_or_undefined(rt, state, req);
    if (value_module.is_object(req_holder)) {
        try detach_abort_signal(rt, req_holder);
    }
    if (field(rt, holder, "incoming") == req) {
        set_field(rt, holder, "incoming", null_value);
    }
    const consuming = truthy(try property(rt, req, "_consuming"));
    if (!consuming) {
        _ = try call_method(rt, req, "_dump", &.{});
    }
    const socket = field(rt, holder, "self");
    const res_holder = try holder_or_undefined(rt, state, res);
    if (value_module.is_object(res_holder) and field(rt, res_holder, "socket") == socket) {
        _ = try call_method(rt, res, "detachSocket", &.{socket});
    }
    const close_record = make_record(rt);
    set_field(rt, close_record, "state", state);
    set_field(rt, close_record, "holder", res_holder);
    const made = make_closure(rt, emit_close_body, "", 0, close_record);
    try next_tick(rt, state, made, undefined_value);
    var last = false;
    if (value_module.is_object(res_holder)) {
        last = field_bool(rt, res_holder, "last");
    }
    if (last) {
        try socket_end(rt, state, socket, null_value);
        return undefined_value;
    }
    const queue = field(rt, holder, "outgoingQueue");
    if (try node_shared.array_length(rt, queue) == 0) {
        const server_holder = try holder_or_undefined(rt, state, server);
        if (value_module.is_object(server_holder)) {
            const keep_alive_timeout = field_number(rt, server_holder, "keepAliveTimeout");
            const buffer = field_number(rt, server_holder, "keepAliveTimeoutBuffer");
            if (keep_alive_timeout > 0) {
                _ = try call_method(rt, socket, "setTimeout", &.{
                    value_module.from_number(keep_alive_timeout + buffer),
                });
                set_field_bool(rt, holder, "keepAliveTimeoutSet", true);
            }
        }
    } else {
        const next = try call_method(rt, queue, "shift", &.{});
        _ = try call_method(rt, next, "assignSocket", &.{socket});
    }
    return undefined_value;
}

//
// The next-tick 'close' emission of a finished response, as emitCloseNT
// does.
//
pub fn emit_close_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = define.slots_of(call.callee)[0];
    const holder = field(rt, record, "holder");
    if (!value_module.is_object(holder)) {
        return undefined_value;
    }
    if (!field_bool(rt, holder, "closed")) {
        set_field_bool(rt, holder, "destroyed", true);
        set_field_bool(rt, holder, "closed", true);
        try sync_outgoing(rt, holder);
        _ = try emit(rt, field(rt, holder, "self"), "close", &.{});
    }
    return undefined_value;
}

//
// Handles body bytes: pushes them into the incoming message.
//
pub fn handle_body(rt: *Runtime, state: Value, holder: Value, body: []const u8) Thrown!void {
    assert(value_module.is_object(holder));
    const incoming = field(rt, holder, "incoming");
    if (!value_module.is_object(incoming)) {
        return;
    }
    const buffer = try buffer_from_bytes(rt, state, body);
    _ = try call_method(rt, incoming, "push", &.{buffer});
}

//
// Handles trailers: stores them on the incoming message.
//
pub fn handle_trailers(
    rt: *Runtime,
    state: Value,
    holder: Value,
    trailers: []const core.HeaderPair,
) Thrown!void {
    assert(value_module.is_object(holder));
    const incoming = field(rt, holder, "incoming");
    if (!value_module.is_object(incoming)) {
        return;
    }
    const raw = node_shared.make_array(rt);
    for (trailers) |pair| {
        _ = try node_shared.array_push(rt, raw, text(rt, pair.name));
        _ = try node_shared.array_push(rt, raw, text(rt, pair.value));
    }
    try set_property(rt, incoming, "rawTrailers", raw);
    const incoming_holder = try holder_or_undefined(rt, state, incoming);
    if (value_module.is_object(incoming_holder)) {
        set_field_number(rt, incoming_holder, "trailersCount", @floatFromInt(trailers.len * 2));
        set_field(rt, incoming_holder, "trailers", null_value);
        set_field(rt, incoming_holder, "trailersDistinct", null_value);
    }
}

//
// Handles a complete message: ends the incoming readable, and on the
// client side completes the request; upgrade and connect hand the socket
// over with the leftover head.
//
pub fn handle_message_complete(
    rt: *Runtime,
    state: Value,
    holder: Value,
    parser: *core.Parser,
) Thrown!void {
    assert(value_module.is_object(holder));
    const incoming = field(rt, holder, "incoming");
    if (value_module.is_object(incoming)) {
        try set_property(rt, incoming, "complete", true_value);
        _ = try call_method(rt, incoming, "push", &.{null_value});
    }
    set_field_bool(rt, holder, "incomingComplete", true);
    if (field_bool(rt, holder, "pendingUpgrade")) {
        set_field_bool(rt, holder, "pendingUpgrade", false);
        set_field_bool(rt, holder, "upgraded", true);
        const gpa = runtime_state.system_allocator(rt);
        const leftover = parser.take_leftover(gpa) catch {
            return node_crypto.out_of_memory(rt);
        };
        defer gpa.free(leftover);
        const head = try buffer_from_bytes(rt, state, leftover);
        const server = field(rt, holder, "server");
        const socket = field(rt, holder, "self");
        var event_name: []const u8 = "upgrade";
        if (field_bool(rt, holder, "pendingConnect")) {
            event_name = "connect";
        }
        const heard = try emit(rt, server, event_name, &.{ incoming, socket, head });
        if (!heard) {
            try destroy_socket(rt, state, holder, null_value);
        }
        return;
    }
    const server = field(rt, holder, "server");
    if (!value_module.is_object(server)) {
        try client_message_complete(rt, state, holder);
    }
}

//
// Handles end of stream from the peer: finishes the parser, ends the
// incoming message or reports the truncation, and half-closes as node's
// socketOnEnd does.
//
pub fn handle_socket_eof(rt: *Runtime, state: Value, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    set_field_bool(rt, holder, "readableEnded", true);
    const socket = field(rt, holder, "self");
    const server = field(rt, holder, "server");
    const agent = field(rt, holder, "agent");
    if (value_module.is_object(server) or value_module.is_object(agent)) {
        const parser_address = field_number(rt, holder, "parserAddress");
        if (parser_address != 0) {
            const parser: *core.Parser = @ptrFromInt(@as(usize, @intFromFloat(parser_address)));
            parser.finish();
            try dispatch_parser_events(rt, state, holder, parser);
            if (field_bool(rt, holder, "closed")) {
                return;
            }
        }
    }
    const incoming = field(rt, holder, "incoming");
    if (value_module.is_object(incoming) and
        !truthy(try property(rt, incoming, "complete")))
    {
        const error_value = try make_coded_error(
            rt,
            "Error",
            "ECONNRESET",
            "aborted",
        );
        _ = try call_method(rt, incoming, "destroy", &.{error_value});
    }
    if (value_module.is_object(server)) {
        const server_holder = try holder_or_undefined(rt, state, server);
        var half_open = false;
        if (value_module.is_object(server_holder)) {
            half_open = truthy(try property(rt, server, "httpAllowHalfOpen"));
        }
        if (!half_open) {
            try socket_end(rt, state, socket, null_value);
            return;
        }
        const queue = field(rt, holder, "outgoingQueue");
        const queued = try node_shared.array_length(rt, queue);
        if (queued > 0) {
            const last_message = try node_shared.array_at(rt, queue, queued - 1);
            const last_holder = try holder_or_undefined(rt, state, last_message);
            if (value_module.is_object(last_holder)) {
                set_field_bool(rt, last_holder, "last", true);
                try sync_outgoing(rt, last_holder);
            }
        } else if (field(rt, holder, "httpMessage") != null_value) {
            const message_holder = try holder_or_undefined(
                rt,
                state,
                field(rt, holder, "httpMessage"),
            );
            if (value_module.is_object(message_holder)) {
                set_field_bool(rt, message_holder, "last", true);
                try sync_outgoing(rt, message_holder);
            }
        } else {
            try socket_end(rt, state, socket, null_value);
        }
        return;
    }
    if (field_bool(rt, holder, "writableEnded")) {
        try close_socket(rt, state, holder, null_value);
    }
}

//
// Handles a socket failure: on a server, 'clientError' and the canned
// error response as socketOnError does; on a client, the request error.
//
pub fn handle_socket_error(
    rt: *Runtime,
    state: Value,
    holder: Value,
    error_value: Value,
) Thrown!void {
    assert(value_module.is_object(holder));
    if (field_bool(rt, holder, "errorHandled")) {
        return;
    }
    set_field_bool(rt, holder, "errorHandled", true);
    set_field_bool(rt, holder, "hadError", true);
    try sync_socket(rt, holder);
    const server = field(rt, holder, "server");
    if (value_module.is_object(server)) {
        const socket = field(rt, holder, "self");
        const heard = try emit(rt, server, "clientError", &.{ error_value, socket });
        if (!heard) {
            const writable = !field_bool(rt, holder, "writableEnded") and
                !field_bool(rt, holder, "destroyed");
            var header_sent = false;
            const message = field(rt, holder, "httpMessage");
            if (value_module.is_object(message)) {
                const message_holder = try holder_or_undefined(rt, state, message);
                if (value_module.is_object(message_holder)) {
                    header_sent = field_bool(rt, message_holder, "headerSent");
                }
            }
            if (writable and !header_sent) {
                const code = try property(rt, error_value, "code");
                var response: []const u8 = "HTTP/1.1 400 Bad Request\r\nConnection: close\r\n\r\n";
                if (is_string(code) and string.equals_latin1(rt, code, "HPE_HEADER_OVERFLOW")) {
                    response = "HTTP/1.1 431 Request Header Fields Too Large\r\n" ++
                        "Connection: close\r\n\r\n";
                } else if (is_string(code) and
                    string.equals_latin1(rt, code, "ERR_HTTP_REQUEST_TIMEOUT"))
                {
                    response = "HTTP/1.1 408 Request Timeout\r\nConnection: close\r\n\r\n";
                }
                _ = try socket_write(
                    rt,
                    state,
                    socket,
                    text(rt, response),
                    text(rt, "ascii"),
                    null_value,
                );
            }
            try destroy_socket(rt, state, holder, error_value);
        }
        return;
    }
    try client_socket_error(rt, state, holder, error_value);
}

//
// Makes an Agent instance from `options`, as the Agent constructor in
// lib/internal/http/agent.js sets its fields in node's order. `tls` gives
// the https agent defaults.
//
pub fn make_agent(rt: *Runtime, state: Value, options_argument: Value, tls: bool) Thrown!Value {
    assert(value_module.is_object(state));
    var options = options_argument;
    if (!value_module.is_object(options)) {
        options = object.create_plain_object(rt);
    }
    const holder = make_record(rt);
    set_field(rt, holder, "kind", text(rt, "agent"));
    set_field_bool(rt, holder, "tls", tls);
    const stored_options = object.create_object(rt, null_value);
    const keys = try object_keys(rt, options);
    const key_count = try node_shared.array_length(rt, keys);
    var key_index: u64 = 0;
    while (key_index < key_count) : (key_index += 1) {
        const key = try node_shared.array_at(rt, keys, key_index);
        const value = try object.get_property(rt, options, key);
        try object.set_property(rt, stored_options, key, value);
    }
    if (try property(rt, stored_options, "noDelay") == undefined_value) {
        try set_property(rt, stored_options, "noDelay", true_value);
    }
    try set_property(rt, stored_options, "path", null_value);
    set_field(rt, holder, "options", stored_options);
    var default_port: f64 = 80;
    if (tls) {
        default_port = 443;
    }
    const given_port = try property(rt, options, "defaultPort");
    if (truthy(given_port) and value_module.is_number(given_port)) {
        default_port = value_module.to_number_unchecked(given_port);
    }
    set_field_number(rt, holder, "defaultPort", default_port);
    var protocol: []const u8 = "http:";
    if (tls) {
        protocol = "https:";
    }
    const given_protocol = try property(rt, options, "protocol");
    if (is_string(given_protocol) and truthy(given_protocol)) {
        set_field(rt, holder, "protocol", given_protocol);
    } else {
        set_field(rt, holder, "protocol", text(rt, protocol));
    }
    set_field(rt, holder, "requests", object.create_object(rt, null_value));
    set_field(rt, holder, "sockets", object.create_object(rt, null_value));
    set_field(rt, holder, "freeSockets", object.create_object(rt, null_value));
    var keep_alive_msecs: f64 = 1000;
    const given_msecs = try property(rt, options, "keepAliveMsecs");
    if (truthy(given_msecs) and value_module.is_number(given_msecs)) {
        keep_alive_msecs = value_module.to_number_unchecked(given_msecs);
    }
    set_field_number(rt, holder, "keepAliveMsecs", keep_alive_msecs);
    set_field_bool(rt, holder, "keepAlive", truthy(try property(rt, options, "keepAlive")));
    var max_sockets = std.math.inf(f64);
    const given_max = try property(rt, options, "maxSockets");
    if (truthy(given_max) and value_module.is_number(given_max)) {
        max_sockets = value_module.to_number_unchecked(given_max);
    }
    set_field_number(rt, holder, "maxSockets", max_sockets);
    var max_free: f64 = 256;
    const given_free = try property(rt, options, "maxFreeSockets");
    if (truthy(given_free) and value_module.is_number(given_free)) {
        max_free = value_module.to_number_unchecked(given_free);
    }
    set_field_number(rt, holder, "maxFreeSockets", max_free);
    var scheduling = try property(rt, options, "scheduling");
    if (!truthy(scheduling)) {
        scheduling = text(rt, "lifo");
    }
    set_field(rt, holder, "scheduling", scheduling);
    const validate_one_of = try node_shared.state_get(rt, state, "validateOneOf");
    _ = try call_value(rt, validate_one_of, undefined_value, &.{
        scheduling,
        text(rt, "scheduling"),
        type_list(rt, &.{ "fifo", "lifo" }),
    });
    const max_total = try property(rt, options, "maxTotalSockets");
    if (max_total != undefined_value) {
        const validate_number = try node_shared.state_get(rt, state, "validateNumber");
        _ = try call_value(rt, validate_number, undefined_value, &.{
            max_total,
            text(rt, "maxTotalSockets"),
            value_module.from_number(1),
        });
        set_field_number(
            rt,
            holder,
            "maxTotalSockets",
            value_module.to_number_unchecked(max_total),
        );
    } else {
        set_field_number(rt, holder, "maxTotalSockets", std.math.inf(f64));
    }
    set_field_number(rt, holder, "totalSocketCount", 0);
    var buffer_value: f64 = 1000;
    const given_buffer = try property(rt, options, "agentKeepAliveTimeoutBuffer");
    if (value_module.is_number(given_buffer)) {
        const number = value_module.to_number_unchecked(given_buffer);
        if (number >= 0 and std.math.isFinite(number)) {
            buffer_value = number;
        }
    }
    set_field_number(rt, holder, "agentKeepAliveTimeoutBuffer", buffer_value);
    const emitter_class = try node_shared.state_get(rt, state, "EventEmitter");
    const instance = try function.construct(rt, emitter_class, &.{}, emitter_class);
    var class_name: []const u8 = "Agent";
    if (tls) {
        class_name = "HttpsAgent";
    }
    const constructor = try node_shared.state_get(rt, state, class_name);
    const prototype = try prototype_of(rt, constructor);
    _ = object.set_prototype_of(rt, instance, prototype) catch {
        _ = promise.take_exception(rt);
    };
    try hold(rt, state, instance, holder);
    try define_agent_properties(rt, instance, holder);
    if (tls) {
        var max_cached: f64 = 100;
        const given_cached = try property(rt, options, "maxCachedSessions");
        if (value_module.is_number(given_cached)) {
            max_cached = value_module.to_number_unchecked(given_cached);
        }
        try set_property(rt, instance, "maxCachedSessions", value_module.from_number(max_cached));
        const session_cache = object.create_plain_object(rt);
        try set_property(rt, session_cache, "map", object.create_plain_object(rt));
        try set_property(rt, session_cache, "list", node_shared.make_array(rt));
        try set_property(rt, instance, "_sessionCache", session_cache);
    }
    const record = make_record(rt);
    set_field(rt, record, "state", state);
    set_field(rt, record, "holder", holder);
    const free_listener = make_closure(rt, agent_free_body, "", 2, record);
    _ = try call_method(rt, instance, "on", &.{ text(rt, "free"), free_listener });
    assert(value_module.is_object(instance));
    return instance;
}

//
// Puts node's own properties on an agent instance in node's order.
//
pub fn define_agent_properties(rt: *Runtime, instance: Value, holder: Value) Thrown!void {
    assert(value_module.is_object(instance));
    try set_property(rt, instance, "options", field(rt, holder, "options"));
    try set_property(rt, instance, "defaultPort", value_module.from_number(
        field_number(rt, holder, "defaultPort"),
    ));
    try set_property(rt, instance, "protocol", field(rt, holder, "protocol"));
    try set_property(rt, instance, "requests", field(rt, holder, "requests"));
    try set_property(rt, instance, "sockets", field(rt, holder, "sockets"));
    try set_property(rt, instance, "freeSockets", field(rt, holder, "freeSockets"));
    try set_property(rt, instance, "keepAliveMsecs", value_module.from_number(
        field_number(rt, holder, "keepAliveMsecs"),
    ));
    try set_property(rt, instance, "keepAlive", bool_value(field_bool(rt, holder, "keepAlive")));
    try set_property(rt, instance, "maxSockets", value_module.from_number(
        field_number(rt, holder, "maxSockets"),
    ));
    try set_property(rt, instance, "maxFreeSockets", value_module.from_number(
        field_number(rt, holder, "maxFreeSockets"),
    ));
    try set_property(rt, instance, "scheduling", field(rt, holder, "scheduling"));
    try set_property(rt, instance, "maxTotalSockets", value_module.from_number(
        field_number(rt, holder, "maxTotalSockets"),
    ));
    try set_property(rt, instance, "totalSocketCount", value_module.from_number(0));
    try set_property(rt, instance, "agentKeepAliveTimeoutBuffer", value_module.from_number(
        field_number(rt, holder, "agentKeepAliveTimeoutBuffer"),
    ));
}

//
// Agent([options]): a connection pool agent.
//
pub fn agent_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    assert(value_module.is_object(state));
    return make_agent(rt, state, argument(call, 0), false);
}

//
// https.Agent([options]): an agent for TLS connections.
//
pub fn https_agent_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    assert(value_module.is_object(state));
    return make_agent(rt, state, argument(call, 0), true);
}

//
// Returns the holder of an agent, or throws ERR_INVALID_THIS.
//
pub fn holder_of_agent(rt: *Runtime, state: Value, this: Value) Thrown!Value {
    const holder = try holder_of(rt, state, this, "Agent");
    if (!string.equals_latin1(rt, field(rt, holder, "kind"), "agent")) {
        return node_shared.throw_invalid_this(rt, state, "Agent");
    }
    return holder;
}

//
// Returns the pool name for request options, as Agent.prototype.getName
// builds it.
//
pub fn agent_name(rt: *Runtime, options: Value) Thrown!Value {
    assert(options != value_module.empty_value);
    var name: std.ArrayList(u8) = .empty;
    defer name.deinit(runtime_state.system_allocator(rt));
    const gpa = runtime_state.system_allocator(rt);
    var host = try optional_property(rt, options, "host");
    if (!truthy(host)) {
        host = text(rt, "localhost");
    }
    var host_bytes = try string_bytes(rt, try to_text(rt, host));
    defer host_bytes.deinit(gpa);
    name.appendSlice(gpa, host_bytes.items) catch {
        return node_crypto.out_of_memory(rt);
    };
    name.append(gpa, ':') catch {
        return node_crypto.out_of_memory(rt);
    };
    const port = try optional_property(rt, options, "port");
    if (truthy(port)) {
        var port_bytes = try string_bytes(rt, try to_text(rt, port));
        defer port_bytes.deinit(gpa);
        name.appendSlice(gpa, port_bytes.items) catch {
            return node_crypto.out_of_memory(rt);
        };
    }
    name.append(gpa, ':') catch {
        return node_crypto.out_of_memory(rt);
    };
    const local = try optional_property(rt, options, "localAddress");
    if (truthy(local)) {
        var local_bytes = try string_bytes(rt, try to_text(rt, local));
        defer local_bytes.deinit(gpa);
        name.appendSlice(gpa, local_bytes.items) catch {
            return node_crypto.out_of_memory(rt);
        };
    }
    const family = try optional_property(rt, options, "family");
    if (value_module.is_number(family)) {
        const number = value_module.to_number_unchecked(family);
        if (number == 4 or number == 6) {
            const tail = std.fmt.allocPrint(gpa, ":{d}", .{@as(i64, @intFromFloat(number))}) catch {
                return node_crypto.out_of_memory(rt);
            };
            defer gpa.free(tail);
            name.appendSlice(gpa, tail) catch {
                return node_crypto.out_of_memory(rt);
            };
        }
    }
    const socket_path = try optional_property(rt, options, "socketPath");
    if (truthy(socket_path)) {
        name.append(gpa, ':') catch {
            return node_crypto.out_of_memory(rt);
        };
        var path_bytes = try string_bytes(rt, try to_text(rt, socket_path));
        defer path_bytes.deinit(gpa);
        name.appendSlice(gpa, path_bytes.items) catch {
            return node_crypto.out_of_memory(rt);
        };
    }
    return define.key_of(rt, name.items);
}

//
// getName([options]): the pool name for request options.
//
pub fn agent_get_name_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    _ = try holder_of_agent(rt, state, call.this);
    var options = argument(call, 0);
    if (options == undefined_value) {
        options = object.create_plain_object(rt);
    }
    return agent_name(rt, options);
}

//
// Returns the array stored under `name` in an agent pool record, or
// undefined.
//
pub fn pool_array(rt: *Runtime, pool: Value, name: Value) Thrown!Value {
    assert(is_string(name));
    return object.get_property(rt, pool, name);
}

//
// Stores `array` under `name` in an agent pool record, deleting the entry
// when the array is empty, as node's pool bookkeeping does.
//
pub fn pool_store(rt: *Runtime, pool: Value, name: Value, array: Value) Thrown!void {
    assert(is_string(name));
    if (is_array_value(rt, array) and try node_shared.array_length(rt, array) == 0) {
        _ = try object.delete(rt, pool, name);
        return;
    }
    try object.set_property(rt, pool, name, array);
}

//
// addRequest(req, options): gives the request a free socket, a new socket,
// or a place in the queue, as Agent.prototype.addRequest does without the
// proxy path, which docs/http.md records as not implemented.
//
pub fn agent_add_request_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of_agent(rt, state, call.this);
    try agent_add_request(rt, state, holder, argument(call, 0), argument(call, 1));
    return undefined_value;
}

//
// Adds a request to agent holder `holder` with request `options`.
//
pub fn agent_add_request(
    rt: *Runtime,
    state: Value,
    holder: Value,
    req: Value,
    options: Value,
) Thrown!void {
    assert(value_module.is_object(holder));
    if (field_bool(rt, holder, "tls")) {
        return throw_not_implemented_tls(rt, "https.Agent.addRequest");
    }
    const name = try agent_name(rt, options);
    const free_pool = field(rt, holder, "freeSockets");
    const free_sockets = try pool_array(rt, free_pool, name);
    if (is_array_value(rt, free_sockets) and
        try node_shared.array_length(rt, free_sockets) > 0)
    {
        var socket: Value = undefined;
        if (string.equals_latin1(rt, field(rt, holder, "scheduling"), "fifo")) {
            socket = try call_method(rt, free_sockets, "shift", &.{});
        } else {
            socket = try call_method(rt, free_sockets, "pop", &.{});
        }
        try pool_store(rt, free_pool, name, free_sockets);
        const socket_holder = try holder_of_socket(rt, state, socket);
        set_field_bool(rt, socket_holder, "reused", true);
        try agent_track_socket(rt, holder, name, socket);
        try assign_request_socket(rt, state, req, socket, true);
        return;
    }
    const sockets_pool = field(rt, holder, "sockets");
    var socket_count: f64 = 0;
    const sockets = try pool_array(rt, sockets_pool, name);
    if (is_array_value(rt, sockets)) {
        socket_count = @floatFromInt(try node_shared.array_length(rt, sockets));
    }
    if (socket_count < field_number(rt, holder, "maxSockets") and
        field_number(rt, holder, "totalSocketCount") <
            field_number(rt, holder, "maxTotalSockets"))
    {
        _ = try agent_create_socket(rt, state, holder, req, options, name);
        return;
    }
    const requests_pool = field(rt, holder, "requests");
    var requests = try pool_array(rt, requests_pool, name);
    if (!is_array_value(rt, requests)) {
        requests = node_shared.make_array(rt);
        try object.set_property(rt, requests_pool, name, requests);
    }
    const entry = make_record(rt);
    set_field(rt, entry, "req", req);
    set_field(rt, entry, "options", options);
    _ = try node_shared.array_push(rt, requests, entry);
}

//
// Tracks a socket in the agent's sockets pool under `name`.
//
pub fn agent_track_socket(
    rt: *Runtime,
    holder: Value,
    name: Value,
    socket: Value,
) Thrown!void {
    assert(is_string(name));
    const pool = field(rt, holder, "sockets");
    var sockets = try pool_array(rt, pool, name);
    if (!is_array_value(rt, sockets)) {
        sockets = node_shared.make_array(rt);
        try object.set_property(rt, pool, name, sockets);
    }
    _ = try node_shared.array_push(rt, sockets, socket);
}

//
// createSocket(req, options, callback): opens a new socket for the
// request, as Agent.prototype.createSocket does through createConnection.
//
pub fn agent_create_socket_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of_agent(rt, state, call.this);
    const options = argument(call, 1);
    const name = try agent_name(rt, options);
    const socket = try agent_create_socket(rt, state, holder, argument(call, 0), options, name);
    const callback = argument(call, 2);
    if (is_function(callback)) {
        _ = try call_value(rt, callback, undefined_value, &.{ null_value, socket });
    }
    return undefined_value;
}

//
// Opens a new socket for `req` with request `options` under pool `name`,
// through the agent's createConnection, as Agent.prototype.createSocket
// does: the connect options are the agent's options under the request's,
// with the socket path, noDelay and keep-alive settings node passes.
// Returns the socket.
//
pub fn agent_create_socket(
    rt: *Runtime,
    state: Value,
    holder: Value,
    req: Value,
    options: Value,
    name: Value,
) Thrown!Value {
    assert(value_module.is_object(holder));
    if (field_bool(rt, holder, "tls")) {
        return throw_not_implemented_tls(rt, "https.Agent.createSocket");
    }
    const connect_options = object.create_plain_object(rt);
    try copy_options(rt, connect_options, field(rt, holder, "options"));
    if (value_module.is_object(options)) {
        try copy_options(rt, connect_options, options);
    }
    var host = try property(rt, connect_options, "host");
    if (!truthy(host)) {
        host = text(rt, "localhost");
        try set_property(rt, connect_options, "host", host);
    }
    if (try property(rt, connect_options, "port") == undefined_value) {
        try set_property(rt, connect_options, "port", value_module.from_number(
            field_number(rt, holder, "defaultPort"),
        ));
    }
    const socket_path = try property(rt, connect_options, "socketPath");
    if (truthy(socket_path)) {
        try set_property(rt, connect_options, "path", socket_path);
    } else {
        try set_property(rt, connect_options, "path", null_value);
    }
    if (try property(rt, connect_options, "noDelay") == undefined_value) {
        try set_property(rt, connect_options, "noDelay", true_value);
    }
    try set_property(rt, connect_options, "keepAlive", bool_value(
        field_bool(rt, holder, "keepAlive"),
    ));
    try set_property(rt, connect_options, "keepAliveInitialDelay", value_module.from_number(
        field_number(rt, holder, "keepAliveMsecs"),
    ));
    const agent = field(rt, holder, "self");
    const socket = try call_method(rt, agent, "createConnection", &.{connect_options});
    if (!value_module.is_object(socket)) {
        return throw_coded_error(
            rt,
            "TypeError",
            "ERR_INVALID_RETURN_VALUE",
            "The \"createConnection\" option must return a socket",
        );
    }
    const socket_holder = try holder_of_socket(rt, state, socket);
    set_field(rt, socket_holder, "agent", agent);
    set_field(rt, socket_holder, "poolName", name);
    set_field(rt, socket_holder, "requestOptions", options);
    try agent_track_socket(rt, holder, name, socket);
    const total = field_number(rt, holder, "totalSocketCount") + 1;
    set_field_number(rt, holder, "totalSocketCount", total);
    try set_property(rt, agent, "totalSocketCount", value_module.from_number(total));
    const record = make_record(rt);
    set_field(rt, record, "state", state);
    set_field(rt, record, "req", req);
    set_field(rt, record, "socket", socket);
    const on_connect = make_closure(rt, request_socket_body, "", 1, record);
    set_field(rt, socket_holder, "onConnect", on_connect);
    if (value_module.is_object(req)) {
        try assign_request_socket(rt, state, req, socket, false);
    }
    return socket;
}

//
// The onConnect closure of a created socket: the request already holds the
// socket, so this only flushes it, as tickOnSocket does.
//
pub fn request_socket_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = define.slots_of(call.callee)[0];
    const state = field(rt, record, "state");
    const req = field(rt, record, "req");
    const req_holder = try holder_or_undefined(rt, state, req);
    if (value_module.is_object(req_holder)) {
        try flush_message(rt, state, req_holder);
    }
    return undefined_value;
}

//
// Assigns `socket` to client request `req`: both directions, the 'socket'
// event and a flush, as onSocket does.
//
pub fn assign_request_socket(
    rt: *Runtime,
    state: Value,
    req: Value,
    socket: Value,
    reused: bool,
) Thrown!void {
    assert(value_module.is_object(req));
    const req_holder = try holder_or_undefined(rt, state, req);
    const socket_holder = try holder_of_socket(rt, state, socket);
    set_field(rt, socket_holder, "httpMessage", req);
    try sync_socket(rt, socket_holder);
    if (value_module.is_object(req_holder)) {
        set_field(rt, req_holder, "socket", socket);
        set_field_bool(rt, req_holder, "reusedSocket", reused);
        try set_property(rt, req, "reusedSocket", bool_value(reused));
        const timeout = field_number(rt, req_holder, "timeout");
        if (timeout > 0) {
            _ = try call_method(rt, socket, "setTimeout", &.{value_module.from_number(timeout)});
        }
    }
    _ = try emit(rt, req, "socket", &.{socket});
    if (value_module.is_object(req_holder)) {
        try flush_message(rt, state, req_holder);
    }
}

//
// The agent 'free' listener: gives the socket to a queued request, pools
// it, or destroys it, as the Agent constructor's listener does.
//
pub fn agent_free_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = define.slots_of(call.callee)[0];
    const state = field(rt, record, "state");
    const holder = field(rt, record, "holder");
    const socket = argument(call, 0);
    const options = argument(call, 1);
    const name = try agent_name(rt, options);
    const socket_holder = try holder_of_socket(rt, state, socket);
    if (field_bool(rt, socket_holder, "destroyed") or
        field_bool(rt, socket_holder, "writableEnded"))
    {
        _ = try call_method(rt, socket, "destroy", &.{});
        return undefined_value;
    }
    const requests_pool = field(rt, holder, "requests");
    const requests = try pool_array(rt, requests_pool, name);
    if (is_array_value(rt, requests) and
        try node_shared.array_length(rt, requests) > 0)
    {
        const entry = try call_method(rt, requests, "shift", &.{});
        try pool_store(rt, requests_pool, name, requests);
        const req = field(rt, entry, "req");
        try assign_request_socket(rt, state, req, socket, false);
        return undefined_value;
    }
    const req = field(rt, socket_holder, "httpMessage");
    var should_keep_alive = false;
    if (value_module.is_object(req)) {
        const req_holder = try holder_or_undefined(rt, state, req);
        if (value_module.is_object(req_holder)) {
            should_keep_alive = field_bool(rt, req_holder, "shouldKeepAlive");
        }
    }
    if (!value_module.is_object(req) or !should_keep_alive or
        !field_bool(rt, holder, "keepAlive"))
    {
        _ = try call_method(rt, socket, "destroy", &.{});
        return undefined_value;
    }
    const free_pool = field(rt, holder, "freeSockets");
    var free_sockets = try pool_array(rt, free_pool, name);
    if (!is_array_value(rt, free_sockets)) {
        free_sockets = node_shared.make_array(rt);
    }
    const free_count: f64 = @floatFromInt(try node_shared.array_length(rt, free_sockets));
    var socket_count: f64 = 0;
    const sockets = try pool_array(rt, field(rt, holder, "sockets"), name);
    if (is_array_value(rt, sockets)) {
        socket_count = @floatFromInt(try node_shared.array_length(rt, sockets));
    }
    if (field_number(rt, holder, "totalSocketCount") >
        field_number(rt, holder, "maxTotalSockets") or
        free_count + socket_count > field_number(rt, holder, "maxSockets") or
        free_count >= field_number(rt, holder, "maxFreeSockets") or
        !try keep_socket_alive(rt, state, holder, socket))
    {
        _ = try call_method(rt, socket, "destroy", &.{});
        return undefined_value;
    }
    try object.set_property(rt, free_pool, name, free_sockets);
    set_field(rt, socket_holder, "httpMessage", null_value);
    try sync_socket(rt, socket_holder);
    try agent_remove_socket(rt, state, holder, socket, options);
    _ = try node_shared.array_push(rt, free_sockets, socket);
    return undefined_value;
}

//
// keepSocketAlive(socket): sets the keep-alive timeout on a pooled socket,
// as Agent.prototype.keepSocketAlive does. Returns whether to keep it.
//
pub fn keep_socket_alive(
    rt: *Runtime,
    state: Value,
    holder: Value,
    socket: Value,
) Thrown!bool {
    assert(value_module.is_object(holder));
    _ = state;
    const socket_holder = try holder_or_undefined(rt, field(rt, holder, "state"), socket);
    if (!value_module.is_object(socket_holder)) {
        return false;
    }
    var timeout: f64 = 0;
    const req = field(rt, socket_holder, "httpMessage");
    if (value_module.is_object(req)) {
        const req_holder = try holder_or_undefined(rt, field(rt, holder, "state"), req);
        if (value_module.is_object(req_holder)) {
            timeout = field_number(rt, req_holder, "keepAliveTimeout");
        }
    }
    if (timeout > 0) {
        const buffer = field_number(rt, holder, "agentKeepAliveTimeoutBuffer");
        _ = try call_method(rt, socket, "setTimeout", &.{
            value_module.from_number(timeout + buffer),
        });
    } else {
        _ = try call_method(rt, socket, "setTimeout", &.{value_module.from_number(0)});
    }
    return true;
}

//
// keepSocketAlive(socket) method body.
//
pub fn agent_keep_socket_alive_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of_agent(rt, state, call.this);
    return bool_value(try keep_socket_alive(rt, state, holder, argument(call, 0)));
}

//
// reuseSocket(socket, req): notes a pooled socket is in use again.
//
pub fn agent_reuse_socket_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    _ = try holder_of_agent(rt, state, call.this);
    const socket_holder = try holder_of_socket(rt, state, argument(call, 0));
    set_field_bool(rt, socket_holder, "reused", true);
    const req = argument(call, 1);
    const req_holder = try holder_or_undefined(rt, state, req);
    if (value_module.is_object(req_holder)) {
        set_field_bool(rt, req_holder, "reusedSocket", true);
        try set_property(rt, req, "reusedSocket", true_value);
    }
    return undefined_value;
}

//
// removeSocket(socket, options): untracks a socket and starts queued
// requests when a place opens, as Agent.prototype.removeSocket does.
//
pub fn agent_remove_socket_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of_agent(rt, state, call.this);
    try agent_remove_socket(rt, state, holder, argument(call, 0), argument(call, 1));
    return undefined_value;
}

//
// Untracks `socket` from agent holder `holder`.
//
pub fn agent_remove_socket(
    rt: *Runtime,
    state: Value,
    holder: Value,
    socket: Value,
    options: Value,
) Thrown!void {
    assert(value_module.is_object(holder));
    const name = try agent_name(rt, options);
    const pool = field(rt, holder, "sockets");
    const sockets = try pool_array(rt, pool, name);
    if (is_array_value(rt, sockets)) {
        const count = try node_shared.array_length(rt, sockets);
        var index: u64 = 0;
        while (index < count) : (index += 1) {
            if (try node_shared.array_at(rt, sockets, index) == socket) {
                _ = try call_method(rt, sockets, "splice", &.{
                    value_module.from_number(@floatFromInt(index)),
                    value_module.from_number(1),
                });
                break;
            }
        }
        try pool_store(rt, pool, name, sockets);
    }
    const requests_pool = field(rt, holder, "requests");
    const requests = try pool_array(rt, requests_pool, name);
    if (is_array_value(rt, requests) and
        try node_shared.array_length(rt, requests) > 0)
    {
        var socket_count: f64 = 0;
        const remaining = try pool_array(rt, pool, name);
        if (is_array_value(rt, remaining)) {
            socket_count = @floatFromInt(try node_shared.array_length(rt, remaining));
        }
        if (socket_count < field_number(rt, holder, "maxSockets")) {
            const entry = try call_method(rt, requests, "shift", &.{});
            try pool_store(rt, requests_pool, name, requests);
            _ = try agent_create_socket(
                rt,
                state,
                holder,
                field(rt, entry, "req"),
                field(rt, entry, "options"),
                name,
            );
        }
    }
}

//
// Notes a closed agent socket: untracks it everywhere and starts queued
// requests.
//
pub fn agent_socket_closed(
    rt: *Runtime,
    state: Value,
    agent: Value,
    socket: Value,
) Thrown!void {
    assert(value_module.is_object(agent));
    const holder = try holder_or_undefined(rt, state, agent);
    if (!value_module.is_object(holder)) {
        return;
    }
    const socket_holder = try holder_or_undefined(rt, state, socket);
    var options: Value = object.create_plain_object(rt);
    if (value_module.is_object(socket_holder)) {
        const stored = field(rt, socket_holder, "requestOptions");
        if (value_module.is_object(stored)) {
            options = stored;
        }
    }
    const name = try agent_name(rt, options);
    const free_pool = field(rt, holder, "freeSockets");
    const free_sockets = try pool_array(rt, free_pool, name);
    if (is_array_value(rt, free_sockets)) {
        const count = try node_shared.array_length(rt, free_sockets);
        var index: u64 = 0;
        while (index < count) : (index += 1) {
            if (try node_shared.array_at(rt, free_sockets, index) == socket) {
                _ = try call_method(rt, free_sockets, "splice", &.{
                    value_module.from_number(@floatFromInt(index)),
                    value_module.from_number(1),
                });
                break;
            }
        }
        try pool_store(rt, free_pool, name, free_sockets);
    }
    const total = field_number(rt, holder, "totalSocketCount") - 1;
    if (total >= 0) {
        set_field_number(rt, holder, "totalSocketCount", total);
        try set_property(rt, agent, "totalSocketCount", value_module.from_number(total));
    }
    try agent_remove_socket(rt, state, holder, socket, options);
}

//
// destroy(): destroys every socket and queued request of the agent, as
// Agent.prototype.destroy does.
//
pub fn agent_destroy_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of_agent(rt, state, call.this);
    const pools = [_][]const u8{ "freeSockets", "sockets" };
    for (pools) |pool_name| {
        const pool = field(rt, holder, pool_name);
        const keys = try object_keys(rt, pool);
        const key_count = try node_shared.array_length(rt, keys);
        var key_index: u64 = 0;
        while (key_index < key_count) : (key_index += 1) {
            const key = try node_shared.array_at(rt, keys, key_index);
            const sockets = try object.get_property(rt, pool, key);
            if (!is_array_value(rt, sockets)) {
                continue;
            }
            const copy = node_shared.make_array(rt);
            const count = try node_shared.array_length(rt, sockets);
            var index: u64 = 0;
            while (index < count) : (index += 1) {
                const held = try node_shared.array_at(rt, sockets, index);
                _ = try node_shared.array_push(rt, copy, held);
            }
            index = 0;
            while (index < count) : (index += 1) {
                const socket = try node_shared.array_at(rt, copy, index);
                _ = try call_method(rt, socket, "destroy", &.{});
            }
        }
    }
    return undefined_value;
}

//
// createConnection(...args): opens a socket through net.createConnection,
// as Agent.prototype.createConnection does. The proxy path is not
// implemented, as docs/http.md records.
//
pub fn agent_create_connection_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    _ = try holder_of_agent(rt, state, call.this);
    const net_create_connection = try node_shared.state_get(rt, state, "netcreateConnection");
    var arguments: [3]Value = .{ undefined_value, undefined_value, undefined_value };
    var count: usize = 0;
    while (count < arguments.len and argument(call, @intCast(count)) != undefined_value) {
        arguments[count] = argument(call, @intCast(count));
        count += 1;
    }
    return call_value(rt, net_create_connection, undefined_value, arguments[0..count]);
}

//
// createConnection(...args) of an https Agent: TLS is not implemented
// yet, so it throws ERR_NOT_IMPLEMENTED, as docs/http.md records. An http
// Agent's createConnection is net.createConnection itself.
//
pub fn https_agent_create_connection_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    _ = try holder_of_agent(rt, state, call.this);
    return throw_not_implemented_tls(rt, "https.Agent.createConnection");
}

//
// Returns whether `value` is a URL instance, as node's isURL check reads
// the href and protocol properties of the URL class.
//
pub fn is_url_instance(rt: *Runtime, value: Value) Thrown!bool {
    assert(value != value_module.empty_value);
    if (!value_module.is_object(value)) {
        return false;
    }
    const global = runtime_state.intrinsic(rt, .global_object);
    const url_class = try property(rt, global, "URL");
    const prototype = try prototype_of(rt, url_class);
    var current = try object.get_prototype_of(rt, value);
    while (value_module.is_object(current)) {
        if (current == prototype) {
            return true;
        }
        current = try object.get_prototype_of(rt, current);
    }
    return false;
}

//
// Converts a URL to request options, as urlToHttpOptions in
// lib/internal/url.js does for the fields HTTP reads.
//
pub fn url_to_options(rt: *Runtime, url: Value) Thrown!Value {
    assert(value_module.is_object(url));
    const made = object.create_object(rt, null_value);
    try set_property(rt, made, "protocol", try property(rt, url, "protocol"));
    const hostname = try property(rt, url, "hostname");
    if (is_string(hostname) and string.length_of(hostname) > 0) {
        var host_bytes = try string_bytes(rt, hostname);
        defer host_bytes.deinit(runtime_state.system_allocator(rt));
        if (host_bytes.items.len > 0 and host_bytes.items[0] == '[') {
            const inner = host_bytes.items[1 .. host_bytes.items.len - 1];
            try set_property(rt, made, "hostname", text(rt, inner));
        } else {
            try set_property(rt, made, "hostname", hostname);
        }
    }
    const port = try property(rt, url, "port");
    if (is_string(port) and string.length_of(port) > 0) {
        try set_property(rt, made, "port", port);
    }
    const pathname = try property(rt, url, "pathname");
    const search = try property(rt, url, "search");
    var path: std.ArrayList(u8) = .empty;
    defer path.deinit(runtime_state.system_allocator(rt));
    const gpa = runtime_state.system_allocator(rt);
    if (is_string(pathname)) {
        var path_bytes = try string_bytes(rt, pathname);
        defer path_bytes.deinit(gpa);
        path.appendSlice(gpa, path_bytes.items) catch {
            return node_crypto.out_of_memory(rt);
        };
    }
    if (is_string(search)) {
        var search_bytes = try string_bytes(rt, search);
        defer search_bytes.deinit(gpa);
        path.appendSlice(gpa, search_bytes.items) catch {
            return node_crypto.out_of_memory(rt);
        };
    }
    if (path.items.len == 0) {
        path.append(gpa, '/') catch {
            return node_crypto.out_of_memory(rt);
        };
    }
    try set_property(rt, made, "path", text(rt, path.items));
    const username = try property(rt, url, "username");
    const password = try property(rt, url, "password");
    if (is_string(username) and string.length_of(username) > 0) {
        var auth: std.ArrayList(u8) = .empty;
        defer auth.deinit(gpa);
        var user_bytes = try string_bytes(rt, username);
        defer user_bytes.deinit(gpa);
        auth.appendSlice(gpa, user_bytes.items) catch {
            return node_crypto.out_of_memory(rt);
        };
        if (is_string(password) and string.length_of(password) > 0) {
            auth.append(gpa, ':') catch {
                return node_crypto.out_of_memory(rt);
            };
            var password_bytes = try string_bytes(rt, password);
            defer password_bytes.deinit(gpa);
            auth.appendSlice(gpa, password_bytes.items) catch {
                return node_crypto.out_of_memory(rt);
            };
        }
        try set_property(rt, made, "auth", text(rt, auth.items));
    }
    return made;
}

//
// Validates a host option as validateHost in lib/internal/http/client.js:
// undefined and null pass, a string passes, anything else throws.
//
pub fn validate_host(rt: *Runtime, state: Value, host: Value, name: []const u8) Thrown!Value {
    assert(name.len > 0);
    if (host == undefined_value or host == null_value) {
        return undefined_value;
    }
    if (!is_string(host)) {
        var buffer: [32]u8 = undefined;
        const full = std.fmt.bufPrint(&buffer, "options.{s}", .{name}) catch unreachable;
        return throw_invalid_arg_type(
            rt,
            state,
            full,
            type_list(rt, &.{ "string", "undefined", "null" }),
            host,
        );
    }
    return host;
}

//
// Returns whether a request path holds a character it must not, as
// INVALID_PATH_REGEX in client.js matches space and control characters.
//
pub fn invalid_path(bytes: []const u8) bool {
    assert(bytes.len >= 0);
    for (bytes) |byte| {
        if (byte <= 0x20) {
            return true;
        }
    }
    return false;
}

//
// Makes a ClientRequest from input, options and callback, as the
// constructor in lib/internal/http/client.js does without the proxy
// rewriting, which docs/http.md records as not implemented. `tls` gives
// the https defaults through the default agent.
//
pub fn make_client_request(
    rt: *Runtime,
    state: Value,
    input_argument: Value,
    options_argument: Value,
    callback_argument: Value,
    tls: bool,
) Thrown!Value {
    assert(value_module.is_object(state));
    var input = input_argument;
    var options = options_argument;
    var callback = callback_argument;
    var path_from_url = false;
    if (is_string(input)) {
        const global = runtime_state.intrinsic(rt, .global_object);
        const url_class = try property(rt, global, "URL");
        const url = try function.construct(rt, url_class, &.{input}, url_class);
        input = try url_to_options(rt, url);
        path_from_url = true;
    } else if (try is_url_instance(rt, input)) {
        input = try url_to_options(rt, input);
        path_from_url = true;
    } else {
        callback = options;
        options = input;
        input = null_value;
    }
    if (is_function(options)) {
        callback = options;
        if (value_module.is_object(input)) {
            options = input;
        } else {
            options = object.create_plain_object(rt);
        }
    } else {
        if (path_from_url and value_module.is_object(options) and
            try has_own(rt, options, "path"))
        {
            path_from_url = false;
        }
        const merged = object.create_object(rt, null_value);
        if (value_module.is_object(input)) {
            try copy_options(rt, merged, input);
        }
        if (value_module.is_object(options)) {
            try copy_options(rt, merged, options);
        }
        options = merged;
    }
    const holder = try make_outgoing_holder(rt, state, options);
    set_field(rt, holder, "kind", text(rt, "request"));
    const high_water = try property(rt, options, "highWaterMark");
    if (value_module.is_number(high_water)) {
        set_field_number(rt, holder, "highWaterMark", value_module.to_number_unchecked(high_water));
    }
    var default_agent: Value = undefined;
    if (tls) {
        default_agent = try node_shared.state_get(rt, state, "httpsGlobalAgent");
    } else {
        default_agent = try node_shared.state_get(rt, state, "globalAgent");
    }
    const given_default = try property(rt, options, "_defaultAgent");
    if (value_module.is_object(given_default)) {
        default_agent = given_default;
    }
    var agent = try property(rt, options, "agent");
    if (agent == false_value) {
        agent = try make_agent(rt, state, object.create_plain_object(rt), tls);
    } else if (agent == null_value or agent == undefined_value) {
        const create_connection = try property(rt, options, "createConnection");
        if (!is_function(create_connection)) {
            agent = default_agent;
        } else {
            agent = undefined_value;
        }
    } else {
        const add_request = try property(rt, agent, "addRequest");
        if (!is_function(add_request)) {
            return throw_invalid_arg_type(
                rt,
                state,
                "options.agent",
                type_list(rt, &.{ "Agent-like Object", "undefined", "false" }),
                agent,
            );
        }
    }
    set_field(rt, holder, "agent", agent);
    const default_agent_holder = try holder_or_undefined(rt, state, default_agent);
    var expected_protocol = text(rt, "http:");
    var default_port: f64 = 80;
    if (value_module.is_object(default_agent_holder)) {
        expected_protocol = field(rt, default_agent_holder, "protocol");
        default_port = field_number(rt, default_agent_holder, "defaultPort");
    }
    if (value_module.is_object(agent)) {
        const agent_holder_value = try holder_or_undefined(rt, state, agent);
        if (value_module.is_object(agent_holder_value)) {
            expected_protocol = field(rt, agent_holder_value, "protocol");
            const agent_port = field_number(rt, agent_holder_value, "defaultPort");
            if (agent_port != 0) {
                default_port = agent_port;
            }
        }
    }
    var protocol = try property(rt, options, "protocol");
    if (!truthy(protocol)) {
        protocol = expected_protocol;
    }
    const path_option = try property(rt, options, "path");
    if (truthy(path_option)) {
        const path_text = try to_text(rt, path_option);
        var path_bytes = try string_bytes(rt, path_text);
        defer path_bytes.deinit(runtime_state.system_allocator(rt));
        if (invalid_path(path_bytes.items)) {
            return throw_coded_error(
                rt,
                "TypeError",
                "ERR_UNESCAPED_CHARACTERS",
                "Request path contains unescaped characters",
            );
        }
    }
    if (!is_string(protocol) or !strings_equal(rt, protocol, expected_protocol)) {
        var message: std.ArrayList(u8) = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        const gpa = runtime_state.system_allocator(rt);
        message.appendSlice(gpa, "Protocol \"") catch {
            return node_crypto.out_of_memory(rt);
        };
        if (is_string(protocol)) {
            var protocol_bytes = try string_bytes(rt, protocol);
            defer protocol_bytes.deinit(gpa);
            message.appendSlice(gpa, protocol_bytes.items) catch {
                return node_crypto.out_of_memory(rt);
            };
        }
        message.appendSlice(gpa, "\" not supported. Expected \"") catch {
            return node_crypto.out_of_memory(rt);
        };
        var expected_bytes = try string_bytes(rt, expected_protocol);
        defer expected_bytes.deinit(gpa);
        message.appendSlice(gpa, expected_bytes.items) catch {
            return node_crypto.out_of_memory(rt);
        };
        message.append(gpa, '"') catch {
            return node_crypto.out_of_memory(rt);
        };
        return throw_coded_error(rt, "TypeError", "ERR_INVALID_PROTOCOL", message.items);
    }
    const given_default_port = try property(rt, options, "defaultPort");
    if (truthy(given_default_port) and value_module.is_number(given_default_port)) {
        default_port = value_module.to_number_unchecked(given_default_port);
    }
    var port: f64 = default_port;
    const given_port = try property(rt, options, "port");
    if (truthy(given_port)) {
        port = try conversions.to_number(rt, given_port);
    }
    if (port == 0) {
        port = 80;
    }
    var host = try validate_host(rt, state, try property(rt, options, "hostname"), "hostname");
    if (host == undefined_value) {
        host = try validate_host(rt, state, try property(rt, options, "host"), "host");
    }
    if (host == undefined_value or !truthy(host)) {
        host = text(rt, "localhost");
    }
    var set_host = true;
    const set_host_option = try property(rt, options, "setHost");
    if (set_host_option != undefined_value) {
        set_host = truthy(set_host_option);
    } else {
        const set_defaults = try property(rt, options, "setDefaultHeaders");
        set_host = !(set_defaults == false_value);
    }
    const no_defaults = try property(rt, options, "setDefaultHeaders") == false_value;
    set_field_bool(rt, holder, "removedConnection", no_defaults);
    set_field_bool(rt, holder, "removedContLen", no_defaults);
    set_field_bool(rt, holder, "removedTE", no_defaults);
    set_field(rt, holder, "socketPath", try property(rt, options, "socketPath"));
    var timeout: f64 = 0;
    const timeout_option = try property(rt, options, "timeout");
    if (timeout_option != undefined_value) {
        timeout = try conversions.to_number(rt, timeout_option);
        if (timeout < 0 or std.math.isNan(timeout)) {
            timeout = 0;
        }
    }
    set_field_number(rt, holder, "timeout", timeout);
    var method = try property(rt, options, "method");
    if (method != null_value and method != undefined_value) {
        try validate_string(rt, state, method, "options.method");
    }
    if (truthy(method)) {
        var method_bytes = try string_bytes(rt, method);
        defer method_bytes.deinit(runtime_state.system_allocator(rt));
        if (!core.check_is_http_token(method_bytes.items)) {
            var message: std.ArrayList(u8) = .empty;
            defer message.deinit(runtime_state.system_allocator(rt));
            const gpa = runtime_state.system_allocator(rt);
            message.appendSlice(gpa, "Method must be a valid HTTP token [\"") catch {
                return node_crypto.out_of_memory(rt);
            };
            message.appendSlice(gpa, method_bytes.items) catch {
                return node_crypto.out_of_memory(rt);
            };
            message.appendSlice(gpa, "\"]") catch {
                return node_crypto.out_of_memory(rt);
            };
            return throw_coded_error(rt, "TypeError", "ERR_INVALID_HTTP_TOKEN", message.items);
        }
        method = try node_shared.call_method(rt, method, "toUpperCase", &.{});
    } else {
        method = text(rt, "GET");
    }
    set_field(rt, holder, "method", method);
    const max_header_size = try property(rt, options, "maxHeaderSize");
    if (max_header_size != undefined_value) {
        const validate_integer = try node_shared.state_get(rt, state, "validateInteger");
        _ = try call_value(rt, validate_integer, undefined_value, &.{
            max_header_size,
            text(rt, "maxHeaderSize"),
            value_module.from_number(0),
        });
    }
    set_field(rt, holder, "maxHeaderSize", max_header_size);
    const insecure = try boolean_option(
        rt,
        state,
        options,
        "insecureHTTPParser",
        "options.insecureHTTPParser",
        undefined_value,
    );
    set_field(rt, holder, "insecureHTTPParser", insecure);
    const validation = try property(rt, options, "httpValidation");
    if (validation != undefined_value) {
        const validate_one_of = try node_shared.state_get(rt, state, "validateOneOf");
        _ = try call_value(rt, validate_one_of, undefined_value, &.{
            validation,
            text(rt, "options.httpValidation"),
            type_list(rt, &.{ "strict", "relaxed", "insecure" }),
        });
        if (insecure != undefined_value) {
            return throw_coded_error(
                rt,
                "TypeError",
                "ERR_INVALID_ARG_VALUE",
                "The argument 'options.httpValidation' cannot be used together with " ++
                    "options.insecureHTTPParser",
            );
        }
    }
    set_field(rt, holder, "httpValidation", validation);
    const join_duplicates = try boolean_option(
        rt,
        state,
        options,
        "joinDuplicateHeaders",
        "options.joinDuplicateHeaders",
        undefined_value,
    );
    set_field(rt, holder, "joinDuplicateHeaders", join_duplicates);
    var path: Value = text(rt, "/");
    if (truthy(path_option)) {
        path = try to_text(rt, path_option);
    }
    if (string.equals_latin1(rt, method, "CONNECT") and path_from_url and
        is_string(path) and string.length_of(path) > 0)
    {
        var path_bytes = try string_bytes(rt, path);
        defer path_bytes.deinit(runtime_state.system_allocator(rt));
        if (path_bytes.items.len > 0 and path_bytes.items[0] == '/') {
            if (path_bytes.items.len == 1) {
                path = text(rt, "/");
            } else {
                path = text(rt, path_bytes.items[1..]);
            }
        }
    }
    set_field(rt, holder, "path", path);
    set_field(rt, holder, "host", host);
    set_field(rt, holder, "protocol", protocol);
    set_field_number(rt, holder, "port", port);
    set_field_number(rt, holder, "defaultPort", default_port);
    set_field_bool(rt, holder, "ended", false);
    set_field(rt, holder, "res", null_value);
    set_field_bool(rt, holder, "aborted", false);
    set_field(rt, holder, "timeoutCb", null_value);
    set_field_bool(rt, holder, "upgradeOrConnect", false);
    set_field(rt, holder, "parser", null_value);
    set_field(rt, holder, "maxHeadersCount", null_value);
    set_field_bool(rt, holder, "reusedSocket", false);
    set_field_number(rt, holder, "keepAliveTimeout", 0);
    const chunked_methods = [_][]const u8{
        "GET", "HEAD", "DELETE", "OPTIONS", "TRACE", "CONNECT",
    };
    var use_chunked = true;
    for (chunked_methods) |name| {
        if (string.equals_latin1(rt, method, name)) {
            use_chunked = false;
            break;
        }
    }
    set_field_bool(rt, holder, "useChunkedEncodingByDefault", use_chunked);
    if (value_module.is_object(agent)) {
        const agent_holder_value = try holder_or_undefined(rt, state, agent);
        var agent_keep_alive = false;
        var agent_max_sockets = std.math.inf(f64);
        if (value_module.is_object(agent_holder_value)) {
            agent_keep_alive = field_bool(rt, agent_holder_value, "keepAlive");
            agent_max_sockets = field_number(rt, agent_holder_value, "maxSockets");
        }
        if (!agent_keep_alive and !std.math.isFinite(agent_max_sockets)) {
            set_field_bool(rt, holder, "last", true);
            set_field_bool(rt, holder, "shouldKeepAlive", false);
        } else {
            set_field_bool(rt, holder, "last", false);
            set_field_bool(rt, holder, "shouldKeepAlive", true);
        }
    }
    const instance = try make_outgoing_instance(rt, state, "ClientRequest", holder);
    try define_request_properties(rt, instance, holder);
    if (truthy(callback)) {
        _ = try call_method(rt, instance, "once", &.{ text(rt, "response"), callback });
    }
    const signal = try property(rt, options, "signal");
    if (truthy(signal)) {
        try attach_request_signal(rt, state, holder, signal);
    }
    var host_header = host;
    {
        var host_bytes = try string_bytes(rt, host);
        defer host_bytes.deinit(runtime_state.system_allocator(rt));
        var colons: u32 = 0;
        for (host_bytes.items) |byte| {
            if (byte == ':') {
                colons += 1;
            }
        }
        var header_bytes: std.ArrayList(u8) = .empty;
        defer header_bytes.deinit(runtime_state.system_allocator(rt));
        const gpa = runtime_state.system_allocator(rt);
        if (colons > 1 and host_bytes.items.len > 0 and host_bytes.items[0] != '[') {
            header_bytes.append(gpa, '[') catch {
                return node_crypto.out_of_memory(rt);
            };
            header_bytes.appendSlice(gpa, host_bytes.items) catch {
                return node_crypto.out_of_memory(rt);
            };
            header_bytes.append(gpa, ']') catch {
                return node_crypto.out_of_memory(rt);
            };
        } else {
            header_bytes.appendSlice(gpa, host_bytes.items) catch {
                return node_crypto.out_of_memory(rt);
            };
        }
        if (port != 0 and port != default_port) {
            const tail = std.fmt.allocPrint(gpa, ":{d}", .{@as(i64, @intFromFloat(port))}) catch {
                return node_crypto.out_of_memory(rt);
            };
            defer gpa.free(tail);
            header_bytes.appendSlice(gpa, tail) catch {
                return node_crypto.out_of_memory(rt);
            };
        }
        host_header = text(rt, header_bytes.items);
    }
    const headers_option = try property(rt, options, "headers");
    if (is_array_value(rt, headers_option)) {
        try store_request_header(rt, state, holder, headers_option, true);
    } else {
        if (truthy(headers_option)) {
            const keys = try object_keys(rt, headers_option);
            const count = try node_shared.array_length(rt, keys);
            var index: u64 = 0;
            while (index < count) : (index += 1) {
                const key = try node_shared.array_at(rt, keys, index);
                const value = try object.get_property(rt, headers_option, key);
                _ = try call_method(rt, instance, "setHeader", &.{ key, value });
            }
        }
        const existing_host = try call_method(rt, instance, "getHeader", &.{text(rt, "host")});
        if (truthy(host) and !truthy(existing_host) and set_host) {
            var value = host_header;
            if (string.equals_latin1(rt, method, "CONNECT") and truthy(path_option)) {
                value = path;
            }
            _ = try call_method(rt, instance, "setHeader", &.{ text(rt, "Host"), value });
        }
        const auth = try property(rt, options, "auth");
        const existing_auth = try call_method(
            rt,
            instance,
            "getHeader",
            &.{text(rt, "Authorization")},
        );
        if (truthy(auth) and !truthy(existing_auth)) {
            const buffer_class = try node_shared.state_get(rt, state, "Buffer");
            const made = try call_method(rt, buffer_class, "from", &.{auth});
            const encoded = try call_method(rt, made, "toString", &.{text(rt, "base64")});
            var value_bytes: std.ArrayList(u8) = .empty;
            defer value_bytes.deinit(runtime_state.system_allocator(rt));
            const gpa = runtime_state.system_allocator(rt);
            value_bytes.appendSlice(gpa, "Basic ") catch {
                return node_crypto.out_of_memory(rt);
            };
            var encoded_bytes = try string_bytes(rt, encoded);
            defer encoded_bytes.deinit(gpa);
            value_bytes.appendSlice(gpa, encoded_bytes.items) catch {
                return node_crypto.out_of_memory(rt);
            };
            _ = try call_method(rt, instance, "setHeader", &.{
                text(rt, "Authorization"),
                text(rt, value_bytes.items),
            });
        }
        const expect = try call_method(rt, instance, "getHeader", &.{text(rt, "expect")});
        if (truthy(expect)) {
            try store_request_header(rt, state, holder, field(rt, holder, "outHeaders"), true);
        }
    }
    set_field(rt, holder, "uniqueHeaders", try parse_unique_headers(
        rt,
        try property(rt, options, "uniqueHeaders"),
    ));
    const request_options = object.create_object(rt, null_value);
    try copy_options(rt, request_options, options);
    try set_property(rt, request_options, "port", value_module.from_number(port));
    try set_property(rt, request_options, "host", host);
    set_field(rt, holder, "requestOptions", request_options);
    if (value_module.is_object(agent)) {
        const agent_holder_value = try holder_or_undefined(rt, state, agent);
        if (value_module.is_object(agent_holder_value)) {
            try agent_add_request(rt, state, agent_holder_value, instance, request_options);
        } else {
            _ = try call_method(rt, agent, "addRequest", &.{ instance, request_options });
        }
    } else {
        set_field_bool(rt, holder, "last", true);
        set_field_bool(rt, holder, "shouldKeepAlive", false);
        try sync_outgoing(rt, holder);
        const create_connection = try property(rt, options, "createConnection");
        if (is_function(create_connection)) {
            const socket = try call_value(rt, create_connection, undefined_value, &.{
                request_options,
            });
            if (!value_module.is_object(socket)) {
                return throw_coded_error(
                    rt,
                    "TypeError",
                    "ERR_INVALID_RETURN_VALUE",
                    "The \"createConnection\" option must return a socket",
                );
            }
            const socket_holder = try holder_of_socket(rt, state, socket);
            set_field(rt, socket_holder, "agent", default_agent);
            set_field(rt, socket_holder, "requestOptions", request_options);
            try assign_request_socket(rt, state, instance, socket, false);
        } else if (tls) {
            return throw_not_implemented_tls(rt, "https.request");
        } else {
            const net_create_connection = try node_shared.state_get(
                rt,
                state,
                "netcreateConnection",
            );
            const connect_options = object.create_object(rt, null_value);
            try copy_options(rt, connect_options, request_options);
            const socket_path = try property(rt, connect_options, "socketPath");
            if (truthy(socket_path)) {
                try set_property(rt, connect_options, "path", socket_path);
            } else {
                try set_property(rt, connect_options, "path", null_value);
            }
            if (try property(rt, connect_options, "noDelay") == undefined_value) {
                try set_property(rt, connect_options, "noDelay", true_value);
            }
            const socket = try call_value(rt, net_create_connection, undefined_value, &.{
                connect_options,
            });
            const socket_holder = try holder_of_socket(rt, state, socket);
            set_field(rt, socket_holder, "agent", default_agent);
            set_field(rt, socket_holder, "requestOptions", request_options);
            try assign_request_socket(rt, state, instance, socket, false);
        }
    }
    assert(value_module.is_object(instance));
    return instance;
}

//
// Copies own enumerable properties of `source` onto `target`.
//
pub fn copy_options(rt: *Runtime, target: Value, source: Value) Thrown!void {
    assert(value_module.is_object(target));
    const keys = try object_keys(rt, source);
    const count = try node_shared.array_length(rt, keys);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const key = try node_shared.array_at(rt, keys, index);
        const value = try object.get_property(rt, source, key);
        try object.set_property(rt, target, key, value);
    }
}

//
// Stores the request line and headers, as _implicitHeader and the expect
// path in the ClientRequest constructor do. `stored` says the headers are
// the stored record.
//
pub fn store_request_header(
    rt: *Runtime,
    state: Value,
    holder: Value,
    headers: Value,
    stored: bool,
) Thrown!void {
    assert(value_module.is_object(holder));
    var line: std.ArrayList(u8) = .empty;
    defer line.deinit(runtime_state.system_allocator(rt));
    const gpa = runtime_state.system_allocator(rt);
    var method_bytes = try string_bytes(rt, field(rt, holder, "method"));
    defer method_bytes.deinit(gpa);
    line.appendSlice(gpa, method_bytes.items) catch {
        return node_crypto.out_of_memory(rt);
    };
    line.append(gpa, ' ') catch {
        return node_crypto.out_of_memory(rt);
    };
    var path_bytes = try string_bytes(rt, field(rt, holder, "path"));
    defer path_bytes.deinit(gpa);
    line.appendSlice(gpa, path_bytes.items) catch {
        return node_crypto.out_of_memory(rt);
    };
    line.appendSlice(gpa, " HTTP/1.1\r\n") catch {
        return node_crypto.out_of_memory(rt);
    };
    try store_header_block(rt, state, holder, text(rt, line.items), headers, stored);
}

//
// Puts node's own properties on a client request instance in node's order,
// after the outgoing properties.
//
pub fn define_request_properties(rt: *Runtime, instance: Value, holder: Value) Thrown!void {
    assert(value_module.is_object(instance));
    try set_property(rt, instance, "agent", field(rt, holder, "agent"));
    try set_property(rt, instance, "socketPath", field(rt, holder, "socketPath"));
    try set_property(rt, instance, "method", field(rt, holder, "method"));
    try set_property(rt, instance, "maxHeaderSize", field(rt, holder, "maxHeaderSize"));
    try set_property(rt, instance, "insecureHTTPParser", field(rt, holder, "insecureHTTPParser"));
    try set_property(rt, instance, "httpValidation", field(rt, holder, "httpValidation"));
    try set_property(rt, instance, "joinDuplicateHeaders", field(
        rt,
        holder,
        "joinDuplicateHeaders",
    ));
    try set_property(rt, instance, "_ended", false_value);
    try set_property(rt, instance, "res", null_value);
    try set_property(rt, instance, "aborted", false_value);
    try set_property(rt, instance, "timeoutCb", null_value);
    try set_property(rt, instance, "upgradeOrConnect", false_value);
    try set_property(rt, instance, "parser", null_value);
    try set_property(rt, instance, "maxHeadersCount", null_value);
    try set_property(rt, instance, "reusedSocket", false_value);
    try set_property(rt, instance, "host", field(rt, holder, "host"));
    try set_property(rt, instance, "protocol", field(rt, holder, "protocol"));
    const timeout = field_number(rt, holder, "timeout");
    if (timeout > 0) {
        try set_property(rt, instance, "timeout", value_module.from_number(timeout));
    }
    try sync_outgoing(rt, holder);
}

//
// Attaches an AbortSignal to a client request, as addAbortSignal does for
// the request: aborting destroys it with the signal reason.
//
pub fn attach_request_signal(
    rt: *Runtime,
    state: Value,
    holder: Value,
    signal: Value,
) Thrown!void {
    assert(value_module.is_object(holder));
    if (truthy(try property(rt, signal, "aborted"))) {
        const reason = try property(rt, signal, "reason");
        const record = make_record(rt);
        set_field(rt, record, "state", state);
        set_field(rt, record, "holder", holder);
        set_field(rt, record, "error", reason);
        const made = make_closure(rt, abort_request_body, "", 0, record);
        try next_tick(rt, state, made, undefined_value);
        return;
    }
    const record = make_record(rt);
    set_field(rt, record, "state", state);
    set_field(rt, record, "holder", holder);
    set_field(rt, record, "signal", signal);
    const listener = make_closure(rt, abort_signal_listener_body, "", 0, record);
    const options = object.create_plain_object(rt);
    try set_property(rt, options, "once", true_value);
    _ = try call_method(rt, signal, "addEventListener", &.{
        text(rt, "abort"),
        listener,
        options,
    });
}

//
// The abort listener of a client request signal.
//
pub fn abort_signal_listener_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = define.slots_of(call.callee)[0];
    const state = field(rt, record, "state");
    const holder = field(rt, record, "holder");
    const signal = field(rt, record, "signal");
    const reason = try property(rt, signal, "reason");
    try destroy_request(rt, state, holder, reason);
    return undefined_value;
}

//
// The deferred abort of an already-aborted signal.
//
pub fn abort_request_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = define.slots_of(call.callee)[0];
    const state = field(rt, record, "state");
    const holder = field(rt, record, "holder");
    try destroy_request(rt, state, holder, field(rt, record, "error"));
    return undefined_value;
}

//
// ClientRequest(input[, options][, callback]): a client request.
//
pub fn client_request_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    assert(value_module.is_object(state));
    return make_client_request(
        rt,
        state,
        argument(call, 0),
        argument(call, 1),
        argument(call, 2),
        false,
    );
}

//
// Returns the holder of a client request, or throws ERR_INVALID_THIS.
//
pub fn holder_of_request(rt: *Runtime, state: Value, this: Value) Thrown!Value {
    const holder = try holder_of(rt, state, this, "ClientRequest");
    if (!string.equals_latin1(rt, field(rt, holder, "kind"), "request")) {
        return node_shared.throw_invalid_this(rt, state, "ClientRequest");
    }
    return holder;
}

//
// The path getter and setter of a client request.
//
pub fn request_path_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of_request(rt, state, call.this);
    return field(rt, holder, "path");
}

//
// The path setter, validating as node's does.
//
pub fn request_path_setter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of_request(rt, state, call.this);
    const path = try to_text(rt, argument(call, 0));
    var path_bytes = try string_bytes(rt, path);
    defer path_bytes.deinit(runtime_state.system_allocator(rt));
    if (invalid_path(path_bytes.items)) {
        return throw_coded_error(
            rt,
            "TypeError",
            "ERR_UNESCAPED_CHARACTERS",
            "Request path contains unescaped characters",
        );
    }
    set_field(rt, holder, "path", path);
    return undefined_value;
}

//
// _implicitHeader() of a client request: stores the request line.
//
pub fn request_implicit_header_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of_request(rt, state, call.this);
    try check_headers_not_sent(rt, holder, "render");
    try store_request_header(rt, state, holder, field(rt, holder, "outHeaders"), true);
    return undefined_value;
}

//
// _finish() of a client request: 'prefinish'.
//
pub fn request_finish_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of_request(rt, state, call.this);
    try emit_prefinish(rt, holder);
    return undefined_value;
}

//
// abort(): marks the request aborted, emits 'abort' on the next tick and
// destroys it, as ClientRequest.prototype.abort does.
//
pub fn request_abort_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of_request(rt, state, call.this);
    if (field_bool(rt, holder, "aborted")) {
        return undefined_value;
    }
    set_field_bool(rt, holder, "aborted", true);
    try set_property(rt, call.this, "aborted", true_value);
    const record = make_record(rt);
    set_field(rt, record, "state", state);
    set_field(rt, record, "holder", holder);
    const made = make_closure(rt, emit_abort_body, "", 0, record);
    try next_tick(rt, state, made, undefined_value);
    try destroy_request(rt, state, holder, undefined_value);
    return undefined_value;
}

//
// The next-tick 'abort' emission.
//
pub fn emit_abort_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = define.slots_of(call.callee)[0];
    const holder = field(rt, record, "holder");
    _ = try emit(rt, field(rt, holder, "self"), "abort", &.{});
    return undefined_value;
}

//
// destroy([error]) of a client request.
//
pub fn request_destroy_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of_request(rt, state, call.this);
    try destroy_request(rt, state, holder, argument(call, 0));
    return call.this;
}

//
// Destroys a client request, as ClientRequest.prototype.destroy does: the
// socket, the response and the error event on the next tick.
//
pub fn destroy_request(
    rt: *Runtime,
    state: Value,
    holder: Value,
    error_value: Value,
) Thrown!void {
    assert(value_module.is_object(holder));
    if (field_bool(rt, holder, "destroyed")) {
        return;
    }
    set_field_bool(rt, holder, "destroyed", true);
    if (error_value != null_value and error_value != undefined_value) {
        set_field(rt, holder, "errored", error_value);
    }
    try sync_outgoing(rt, holder);
    const res = field(rt, holder, "res");
    if (value_module.is_object(res)) {
        _ = try call_method(rt, res, "destroy", &.{error_value});
    }
    const socket = field(rt, holder, "socket");
    if (value_module.is_object(socket)) {
        _ = try call_method(rt, socket, "destroy", &.{});
    } else {
        const agent = field(rt, holder, "agent");
        if (value_module.is_object(agent)) {
            const agent_holder_value = try holder_or_undefined(rt, state, agent);
            if (value_module.is_object(agent_holder_value)) {
                try remove_queued_request(rt, state, agent_holder_value, holder);
            }
        }
    }
    if (error_value != null_value and error_value != undefined_value) {
        const record = make_record(rt);
        set_field(rt, record, "state", state);
        set_field(rt, record, "holder", holder);
        set_field(rt, record, "error", error_value);
        const made = make_closure(rt, request_error_body, "", 0, record);
        try next_tick(rt, state, made, undefined_value);
    }
    if (!field_bool(rt, holder, "closed")) {
        set_field_bool(rt, holder, "closed", true);
        try sync_outgoing(rt, holder);
        const record = make_record(rt);
        set_field(rt, record, "state", state);
        set_field(rt, record, "holder", holder);
        const made = make_closure(rt, request_close_body, "", 0, record);
        try next_tick(rt, state, made, undefined_value);
    }
}

//
// Removes a queued request from its agent, when it is destroyed before a
// socket arrives.
//
pub fn remove_queued_request(
    rt: *Runtime,
    state: Value,
    agent_holder_value: Value,
    holder: Value,
) Thrown!void {
    assert(value_module.is_object(holder));
    const options = field(rt, holder, "requestOptions");
    const name = try agent_name(rt, options);
    const pool = field(rt, agent_holder_value, "requests");
    const requests = try pool_array(rt, pool, name);
    if (!is_array_value(rt, requests)) {
        return;
    }
    const count = try node_shared.array_length(rt, requests);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const entry = try node_shared.array_at(rt, requests, index);
        if (field(rt, entry, "req") == field(rt, holder, "self")) {
            _ = try call_method(rt, requests, "splice", &.{
                value_module.from_number(@floatFromInt(index)),
                value_module.from_number(1),
            });
            break;
        }
    }
    try pool_store(rt, pool, name, requests);
    _ = state;
}

//
// The next-tick 'error' emission of a destroyed request.
//
pub fn request_error_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = define.slots_of(call.callee)[0];
    const holder = field(rt, record, "holder");
    _ = try emit(rt, field(rt, holder, "self"), "error", &.{field(rt, record, "error")});
    return undefined_value;
}

//
// The next-tick 'close' emission of a destroyed request.
//
pub fn request_close_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = define.slots_of(call.callee)[0];
    const holder = field(rt, record, "holder");
    _ = try emit(rt, field(rt, holder, "self"), "close", &.{});
    return undefined_value;
}

//
// onSocket(socket): assigns a socket to the request.
//
pub fn request_on_socket_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    _ = try holder_of_request(rt, state, call.this);
    try assign_request_socket(rt, state, call.this, argument(call, 0), false);
    return undefined_value;
}

//
// _deferToConnect(method, arguments): runs the method now or on connect, as
// node's does for setNoDelay and setSocketKeepAlive.
//
pub fn defer_to_connect(
    rt: *Runtime,
    state: Value,
    holder: Value,
    method: []const u8,
    arguments: []const Value,
) Thrown!void {
    assert(method.len > 0);
    const socket = field(rt, holder, "socket");
    if (value_module.is_object(socket)) {
        const socket_holder = try holder_or_undefined(rt, state, socket);
        if (value_module.is_object(socket_holder) and
            field_bool(rt, socket_holder, "connected"))
        {
            _ = try call_method(rt, socket, method, arguments);
            return;
        }
    }
    const record = make_record(rt);
    set_field(rt, record, "state", state);
    set_field(rt, record, "holder", holder);
    set_field(rt, record, "method", text(rt, method));
    const stored = node_shared.make_array(rt);
    for (arguments) |value| {
        _ = try node_shared.array_push(rt, stored, value);
    }
    set_field(rt, record, "arguments", stored);
    const made = make_closure(rt, deferred_socket_body, "", 1, record);
    _ = try call_method(rt, field(rt, holder, "self"), "once", &.{ text(rt, "socket"), made });
}

//
// _deferToConnect(method, arguments): calls the socket method now when the
// socket is connected, or when it connects, as ClientRequest does for
// setTimeout, setNoDelay and setSocketKeepAlive.
//
pub fn defer_to_connect_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of_request(rt, state, call.this);
    const method = argument(call, 0);
    if (!is_string(method)) {
        return throw_invalid_arg_type(
            rt,
            state,
            "method",
            type_list(rt, &.{"string"}),
            method,
        );
    }
    var method_bytes = try string_bytes(rt, method);
    defer method_bytes.deinit(runtime_state.system_allocator(rt));
    var arguments: [2]Value = .{ undefined_value, undefined_value };
    var count: usize = 0;
    const given = argument(call, 1);
    if (is_array_value(rt, given)) {
        const length = try node_shared.array_length(rt, given);
        while (count < length and count < arguments.len) : (count += 1) {
            arguments[count] = try node_shared.array_at(rt, given, count);
        }
    }
    try defer_to_connect(rt, state, holder, method_bytes.items, arguments[0..count]);
    return undefined_value;
}

//
// The deferred socket method call on 'socket'.
//
pub fn deferred_socket_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = define.slots_of(call.callee)[0];
    const socket = argument(call, 0);
    const method = field(rt, record, "method");
    var method_bytes = try string_bytes(rt, method);
    defer method_bytes.deinit(runtime_state.system_allocator(rt));
    const stored = field(rt, record, "arguments");
    const count = try node_shared.array_length(rt, stored);
    var arguments: [2]Value = .{ undefined_value, undefined_value };
    var index: u64 = 0;
    while (index < count and index < 2) : (index += 1) {
        arguments[index] = try node_shared.array_at(rt, stored, index);
    }
    _ = try call_method(rt, socket, method_bytes.items, arguments[0..count]);
    return undefined_value;
}

//
// setTimeout(msecs[, callback]) of a client request. Returns the request.
//
pub fn request_set_timeout_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of_request(rt, state, call.this);
    const timeout = argument(call, 0);
    if (value_module.is_number(timeout)) {
        set_field_number(rt, holder, "timeout", value_module.to_number_unchecked(timeout));
        try set_property(rt, call.this, "timeout", timeout);
    }
    const callback = argument(call, 1);
    if (is_function(callback)) {
        set_field(rt, holder, "timeoutCb", callback);
        try set_property(rt, call.this, "timeoutCb", callback);
        _ = try call_method(rt, call.this, "once", &.{ text(rt, "timeout"), callback });
    }
    const socket = field(rt, holder, "socket");
    if (value_module.is_object(socket)) {
        _ = try call_method(rt, socket, "setTimeout", &.{timeout});
    }
    return call.this;
}

//
// setNoDelay([noDelay]) of a client request.
//
pub fn request_set_no_delay_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of_request(rt, state, call.this);
    try defer_to_connect(rt, state, holder, "setNoDelay", &.{argument(call, 0)});
    return undefined_value;
}

//
// setSocketKeepAlive([enable[, initialDelay]]) of a client request.
//
pub fn request_set_keep_alive_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of_request(rt, state, call.this);
    try defer_to_connect(rt, state, holder, "setKeepAlive", &.{
        argument(call, 0),
        argument(call, 1),
    });
    return undefined_value;
}

//
// clearTimeout([callback]) of a client request. Returns the request.
//
pub fn request_clear_timeout_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of_request(rt, state, call.this);
    set_field_number(rt, holder, "timeout", 0);
    const socket = field(rt, holder, "socket");
    if (value_module.is_object(socket)) {
        _ = try call_method(rt, socket, "setTimeout", &.{value_module.from_number(0)});
    }
    const callback = argument(call, 0);
    if (is_function(callback)) {
        _ = try call_value(rt, callback, call.this, &.{});
    }
    return call.this;
}

//
// request(...args): a new ClientRequest, as http.request does.
//
pub fn request_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    assert(value_module.is_object(state));
    return make_client_request(
        rt,
        state,
        argument(call, 0),
        argument(call, 1),
        argument(call, 2),
        false,
    );
}

//
// get(...args): a ClientRequest ended at once, as http.get does.
//
pub fn get_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    assert(value_module.is_object(state));
    const req = try make_client_request(
        rt,
        state,
        argument(call, 0),
        argument(call, 1),
        argument(call, 2),
        false,
    );
    _ = try call_method(rt, req, "end", &.{});
    return req;
}

//
// Handles a response head on a client socket, as parserOnIncomingClient
// does: informational responses, upgrade and connect, the 'response'
// event and the dump when nobody listens.
//
pub fn client_head(
    rt: *Runtime,
    state: Value,
    holder: Value,
    head: *const core.Head,
) Thrown!void {
    assert(value_module.is_object(holder));
    const socket = field(rt, holder, "self");
    const req = field(rt, holder, "httpMessage");
    if (!value_module.is_object(req)) {
        try destroy_socket(rt, state, holder, null_value);
        return;
    }
    const req_holder = try holder_or_undefined(rt, state, req);
    if (!value_module.is_object(req_holder)) {
        try destroy_socket(rt, state, holder, null_value);
        return;
    }
    if (value_module.is_object(field(rt, req_holder, "res"))) {
        try destroy_socket(rt, state, holder, null_value);
        return;
    }
    const res = try make_incoming(rt, state, socket);
    try fill_incoming_head(rt, state, res, head);
    const join_duplicates = field(rt, req_holder, "joinDuplicateHeaders");
    if (join_duplicates != undefined_value) {
        try set_property(rt, res, "joinDuplicateHeaders", join_duplicates);
    }
    set_field(rt, holder, "incoming", res);
    set_field_bool(rt, holder, "incomingComplete", false);
    set_field(rt, req_holder, "res", res);
    try set_property(rt, req, "res", res);
    const method = field(rt, req_holder, "method");
    var is_connect = false;
    if (is_string(method) and string.equals_latin1(rt, method, "CONNECT")) {
        is_connect = true;
    }
    if (head.upgrade or is_connect) {
        try set_property(rt, res, "upgrade", true_value);
        set_field_bool(rt, holder, "pendingUpgrade", true);
        set_field_bool(rt, holder, "pendingConnect", is_connect);
        set_field_bool(rt, req_holder, "upgradeOrConnect", true);
        try set_property(rt, req, "upgradeOrConnect", true_value);
        return;
    }
    if (head.status_code >= 100 and head.status_code < 200 and head.status_code != 101) {
        set_field(rt, req_holder, "res", null_value);
        try set_property(rt, req, "res", null_value);
        set_field(rt, holder, "incoming", null_value);
        if (head.status_code == 100) {
            _ = try emit(rt, req, "continue", &.{});
        }
        const info = object.create_plain_object(rt);
        try set_property(rt, info, "statusCode", try property(rt, res, "statusCode"));
        try set_property(rt, info, "statusMessage", try property(rt, res, "statusMessage"));
        try set_property(rt, info, "httpVersion", try property(rt, res, "httpVersion"));
        try set_property(rt, info, "httpVersionMajor", try property(rt, res, "httpVersionMajor"));
        try set_property(rt, info, "httpVersionMinor", try property(rt, res, "httpVersionMinor"));
        try set_property(rt, info, "headers", try property(rt, res, "headers"));
        try set_property(rt, info, "rawHeaders", try property(rt, res, "rawHeaders"));
        _ = try emit(rt, req, "information", &.{info});
        return;
    }
    if (field_bool(rt, req_holder, "shouldKeepAlive") and !head.keep_alive) {
        set_field_bool(rt, req_holder, "shouldKeepAlive", false);
        try sync_outgoing(rt, req_holder);
    }
    set_field_number(rt, req_holder, "keepAliveTimeout", 0);
    const res_holder = try holder_or_undefined(rt, state, res);
    _ = res_holder;
    try set_property(rt, res, "req", req);
    const record = make_record(rt);
    set_field(rt, record, "state", state);
    set_field(rt, record, "holder", holder);
    set_field(rt, record, "req", req);
    set_field(rt, record, "res", res);
    const end_listener = make_closure(rt, response_end_body, "", 0, record);
    _ = try call_method(rt, res, "on", &.{ text(rt, "end"), end_listener });
    const finish_listener = make_closure(rt, request_finish_listener_body, "", 0, record);
    _ = try call_method(rt, req, "on", &.{ text(rt, "finish"), finish_listener });
    const aborted = field_bool(rt, req_holder, "aborted");
    const heard = try emit(rt, req, "response", &.{res});
    if (aborted or !heard) {
        _ = try call_method(rt, res, "_dump", &.{});
    }
}

//
// The response 'end' listener: keep-alive release or socket end, as
// responseOnEnd does.
//
pub fn response_end_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = define.slots_of(call.callee)[0];
    const state = field(rt, record, "state");
    const holder = field(rt, record, "holder");
    const req = field(rt, record, "req");
    const res = field(rt, record, "res");
    const req_holder = try holder_or_undefined(rt, state, req);
    const res_holder = try holder_or_undefined(rt, state, res);
    if (value_module.is_object(res_holder)) {
        try detach_abort_signal(rt, res_holder);
    }
    if (!value_module.is_object(req_holder)) {
        return undefined_value;
    }
    set_field_bool(rt, req_holder, "ended", true);
    try set_property(rt, req, "_ended", true_value);
    const socket = field(rt, holder, "self");
    if (!field_bool(rt, req_holder, "shouldKeepAlive")) {
        if (!field_bool(rt, holder, "writableEnded") and
            !field_bool(rt, holder, "destroyed"))
        {
            try socket_end(rt, state, socket, null_value);
        }
    } else if (field_bool(rt, req_holder, "writableFinished") and
        !truthy(try property(rt, res, "aborted")))
    {
        try response_keep_alive(rt, state, holder, req_holder);
    }
    return undefined_value;
}

//
// The request 'finish' listener: releases the socket when the response
// already ended, as requestOnFinish does.
//
pub fn request_finish_listener_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = define.slots_of(call.callee)[0];
    const state = field(rt, record, "state");
    const holder = field(rt, record, "holder");
    const req = field(rt, record, "req");
    const req_holder = try holder_or_undefined(rt, state, req);
    if (!value_module.is_object(req_holder)) {
        return undefined_value;
    }
    if (field_bool(rt, req_holder, "shouldKeepAlive") and
        field_bool(rt, req_holder, "ended") and
        !field_bool(rt, req_holder, "destroyed"))
    {
        try response_keep_alive(rt, state, holder, req_holder);
    }
    return undefined_value;
}

//
// Releases a keep-alive socket to its agent on the next tick, as
// responseKeepAlive and emitFreeNT do.
//
pub fn response_keep_alive(
    rt: *Runtime,
    state: Value,
    holder: Value,
    req_holder: Value,
) Thrown!void {
    assert(value_module.is_object(holder));
    if (field_bool(rt, req_holder, "released")) {
        return;
    }
    set_field_bool(rt, req_holder, "released", true);
    const timeout_callback = field(rt, req_holder, "timeoutCb");
    if (is_function(timeout_callback)) {
        const socket = field(rt, holder, "self");
        _ = try call_method(rt, socket, "setTimeout", &.{value_module.from_number(0)});
        set_field(rt, req_holder, "timeoutCb", null_value);
        try set_property(rt, field(rt, req_holder, "self"), "timeoutCb", null_value);
    }
    const record = make_record(rt);
    set_field(rt, record, "state", state);
    set_field(rt, record, "holder", holder);
    set_field(rt, record, "reqHolder", req_holder);
    const made = make_closure(rt, emit_free_body, "", 0, record);
    try next_tick(rt, state, made, undefined_value);
    set_field_bool(rt, req_holder, "destroyed", true);
    try sync_outgoing(rt, req_holder);
    const res = field(rt, req_holder, "res");
    if (value_module.is_object(res)) {
        try set_property(rt, res, "socket", null_value);
    }
}

//
// The next-tick free emission: request 'close', then the agent 'free'
// event with the socket and its request options.
//
pub fn emit_free_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = define.slots_of(call.callee)[0];
    const state = field(rt, record, "state");
    const holder = field(rt, record, "holder");
    const req_holder = field(rt, record, "reqHolder");
    const req = field(rt, req_holder, "self");
    set_field_bool(rt, req_holder, "closed", true);
    try sync_outgoing(rt, req_holder);
    _ = try emit(rt, req, "close", &.{});
    const socket = field(rt, holder, "self");
    const agent = field(rt, holder, "agent");
    if (value_module.is_object(agent)) {
        const options = field(rt, holder, "requestOptions");
        _ = try emit(rt, agent, "free", &.{ socket, options });
    }
    _ = state;
    return undefined_value;
}

//
// Completes a client message: upgrade and connect hand-over, as socketOnData
// does when the parser reports the upgrade.
//
pub fn client_message_complete(rt: *Runtime, state: Value, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    if (!field_bool(rt, holder, "pendingUpgrade")) {
        return;
    }
    set_field_bool(rt, holder, "pendingUpgrade", false);
    set_field_bool(rt, holder, "upgraded", true);
    const req = field(rt, holder, "httpMessage");
    const res = field(rt, holder, "incoming");
    const socket = field(rt, holder, "self");
    var event_name: []const u8 = "upgrade";
    if (field_bool(rt, holder, "pendingConnect")) {
        event_name = "connect";
    }
    const parser_address = field_number(rt, holder, "parserAddress");
    var head = try buffer_from_bytes(rt, state, "");
    if (parser_address != 0) {
        const parser: *core.Parser = @ptrFromInt(@as(usize, @intFromFloat(parser_address)));
        const gpa = runtime_state.system_allocator(rt);
        const leftover = parser.take_leftover(gpa) catch {
            return node_crypto.out_of_memory(rt);
        };
        defer gpa.free(leftover);
        head = try buffer_from_bytes(rt, state, leftover);
    }
    if (try listener_count(rt, req, event_name) > 0) {
        const req_holder = try holder_or_undefined(rt, state, req);
        set_field(rt, holder, "httpMessage", null_value);
        try sync_socket(rt, holder);
        _ = try emit(rt, req, event_name, &.{ res, socket, head });
        if (value_module.is_object(req_holder)) {
            set_field_bool(rt, req_holder, "destroyed", true);
            set_field_bool(rt, req_holder, "closed", true);
            try sync_outgoing(rt, req_holder);
        }
        _ = try emit(rt, req, "close", &.{});
    } else {
        try destroy_socket(rt, state, holder, null_value);
    }
}

//
// Handles a client socket failure: the request 'error' event, as
// socketErrorListener and emitErrorEvent do.
//
pub fn client_socket_error(
    rt: *Runtime,
    state: Value,
    holder: Value,
    error_value: Value,
) Thrown!void {
    assert(value_module.is_object(holder));
    const req = field(rt, holder, "httpMessage");
    set_field_bool(rt, holder, "hadError", true);
    try sync_socket(rt, holder);
    try destroy_socket(rt, state, holder, null_value);
    if (value_module.is_object(req)) {
        const req_holder = try holder_or_undefined(rt, state, req);
        if (value_module.is_object(req_holder) and
            !field_bool(rt, req_holder, "errorEmitted"))
        {
            set_field_bool(rt, req_holder, "errorEmitted", true);
            const record = make_record(rt);
            set_field(rt, record, "state", state);
            set_field(rt, record, "holder", req_holder);
            set_field(rt, record, "error", error_value);
            const made = make_closure(rt, request_error_body, "", 0, record);
            try next_tick(rt, state, made, undefined_value);
        }
    }
}

//
// websocketMask(source, mask, output, offset, length): masks bytes in
// place into output, as the internal websocket helper node:http exports.
//
pub fn websocket_mask_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const source = argument(call, 0);
    const mask = argument(call, 1);
    const output = argument(call, 2);
    const offset_value = argument(call, 3);
    const length_value = argument(call, 4);
    var source_bytes = view_bytes(rt, source);
    defer source_bytes.deinit(runtime_state.system_allocator(rt));
    var mask_bytes = view_bytes(rt, mask);
    defer mask_bytes.deinit(runtime_state.system_allocator(rt));
    var offset: usize = 0;
    if (value_module.is_number(offset_value)) {
        offset = @intCast(@as(i64, @intFromFloat(value_module.to_number_unchecked(offset_value))));
    }
    var length = source_bytes.items.len;
    if (value_module.is_number(length_value)) {
        length = @intCast(@as(i64, @intFromFloat(value_module.to_number_unchecked(length_value))));
    }
    if (length > source_bytes.items.len) {
        length = source_bytes.items.len;
    }
    var masked: std.ArrayList(u8) = .empty;
    defer masked.deinit(runtime_state.system_allocator(rt));
    const gpa = runtime_state.system_allocator(rt);
    var index: usize = 0;
    while (index < length) : (index += 1) {
        const byte = source_bytes.items[index] ^ mask_bytes.items[index % 4];
        masked.append(gpa, byte) catch {
            return node_crypto.out_of_memory(rt);
        };
    }
    const made = try buffer_from_bytes(rt, state, masked.items);
    const at = value_module.from_number(@floatFromInt(offset));
    _ = try call_method(rt, output, "set", &.{ made, at });
    return undefined_value;
}

//
// websocketUnmask(buffer, mask): unmasks bytes in place.
//
pub fn websocket_unmask_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const buffer = argument(call, 0);
    const mask = argument(call, 1);
    var bytes = view_bytes(rt, buffer);
    defer bytes.deinit(runtime_state.system_allocator(rt));
    var mask_bytes = view_bytes(rt, mask);
    defer mask_bytes.deinit(runtime_state.system_allocator(rt));
    for (bytes.items, 0..) |*byte, index| {
        byte.* ^= mask_bytes.items[index % 4];
    }
    const made = try buffer_from_bytes(rt, state, bytes.items);
    _ = try call_method(rt, buffer, "set", &.{made});
    return undefined_value;
}

//
// setMaxIdleHTTPParsers(max): sets the idle parser limit, validated as
// node's does. Parsers here are per socket, so the value is stored only.
//
pub fn set_max_idle_parsers_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const validate_integer = try node_shared.state_get(rt, state, "validateInteger");
    _ = try call_value(rt, validate_integer, undefined_value, &.{
        argument(call, 0),
        text(rt, "max"),
        value_module.from_number(0),
    });
    set_field(rt, state, "maxIdleParsers", argument(call, 0));
    return undefined_value;
}

//
// setGlobalProxyFromEnv([env]): proxy support is not implemented, as
// docs/http.md records; the call is accepted, does nothing, and gives
// the restore function node's does.
//
pub fn set_global_proxy_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    assert(value_module.is_object(state));
    return make_closure(rt, restore_proxy_body, "restore", 0, state);
}

//
// The restore function setGlobalProxyFromEnv gives: proxy support is
// not implemented, so there is nothing to restore.
//
pub fn restore_proxy_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    assert(value_module.is_object(state));
    return undefined_value;
}

//
// The maxHeaderSize getter of the http module object.
//
pub fn max_header_size_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const value = field(rt, state, "maxHeaderSize");
    if (value_module.is_number(value)) {
        return value;
    }
    return value_module.from_number(core.max_header_size_default);
}

//
// The globalAgent getter of the http module object.
//
pub fn global_agent_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    return node_shared.state_get(rt, state, "globalAgent");
}

//
// The globalAgent setter of the http module object.
//
pub fn global_agent_setter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    node_shared.state_set(rt, state, "globalAgent", argument(call, 0));
    return undefined_value;
}

//
// Makes a class with prototype chained to `parent_prototype` and the
// constructor chained to `parent`, stored in the state under `name`.
//
pub fn make_http_class(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    comptime body: define.NativeBody,
    length: u32,
    parent: Value,
) Thrown!Value {
    assert(name.len > 0);
    var display_name = name;
    if (std.mem.startsWith(u8, name, "Https")) {
        display_name = name[5..];
    }
    const parent_prototype = try prototype_of(rt, parent);
    const prototype = make_prototype(rt, parent_prototype);
    const constructor = node_shared.create_class(
        rt,
        body,
        display_name,
        length,
        prototype,
        parent,
        state,
    );
    node_shared.state_set(rt, state, name, constructor);
    assert(value_module.is_object(constructor));
    return constructor;
}

//
// Defines every prototype method and accessor of the http classes, in
// node's order for each class.
//
pub fn define_http_prototypes(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    const outgoing = try prototype_of(rt, try node_shared.state_get(rt, state, "OutgoingMessage"));
    _ = define_method(rt, outgoing, "_isLenientHeaderValidation", lenient_body, 0, state);
    define_accessor(rt, outgoing, "errored", errored_getter, null, state);
    define_accessor(rt, outgoing, "closed", closed_getter, null, state);
    define_accessor(rt, outgoing, "writableFinished", writable_finished_getter, null, state);
    define_accessor(rt, outgoing, "writableObjectMode", writable_object_mode_getter, null, state);
    define_accessor(rt, outgoing, "writableLength", writable_length_getter, null, state);
    define_accessor(rt, outgoing, "writableHighWaterMark", writable_high_water_getter, null, state);
    define_accessor(rt, outgoing, "writableCorked", writable_corked_getter, null, state);
    define_accessor(rt, outgoing, "connection", connection_getter, socket_setter, state);
    define_accessor(rt, outgoing, "socket", socket_getter, socket_setter, state);
    _ = define_method(rt, outgoing, "_renderHeaders", render_headers_body, 0, state);
    _ = define_method(rt, outgoing, "cork", cork_body, 0, state);
    _ = define_method(rt, outgoing, "uncork", uncork_body, 0, state);
    _ = define_method(rt, outgoing, "setTimeout", set_timeout_body, 2, state);
    _ = define_method(rt, outgoing, "destroy", destroy_body, 1, state);
    _ = define_method(rt, outgoing, "_send", send_body, 4, state);
    _ = define_method(rt, outgoing, "_writeRaw", write_raw_body, 4, state);
    _ = define_method(rt, outgoing, "_storeHeader", store_header_body, 2, state);
    _ = define_method(rt, outgoing, "setHeader", set_header_body, 2, state);
    _ = define_method(rt, outgoing, "setHeaders", set_headers_body, 1, state);
    _ = define_method(rt, outgoing, "appendHeader", append_header_body, 2, state);
    _ = define_method(rt, outgoing, "getHeader", get_header_body, 1, state);
    _ = define_method(rt, outgoing, "getHeaderNames", get_header_names_body, 0, state);
    _ = define_method(rt, outgoing, "getRawHeaderNames", get_raw_header_names_body, 0, state);
    _ = define_method(rt, outgoing, "getHeaders", get_headers_body, 0, state);
    _ = define_method(rt, outgoing, "hasHeader", has_header_body, 1, state);
    _ = define_method(rt, outgoing, "removeHeader", remove_header_body, 1, state);
    _ = define_method(rt, outgoing, "_implicitHeader", implicit_header_body, 0, state);
    define_accessor(rt, outgoing, "headersSent", headers_sent_getter, null, state);
    define_accessor(rt, outgoing, "writableEnded", writable_ended_getter, null, state);
    define_accessor(rt, outgoing, "writableNeedDrain", writable_need_drain_getter, null, state);
    _ = define_method(rt, outgoing, "write", write_body, 3, state);
    _ = define_method(rt, outgoing, "addTrailers", add_trailers_body, 1, state);
    _ = define_method(rt, outgoing, "end", end_body, 3, state);
    _ = define_method(rt, outgoing, "_finish", finish_body, 0, state);
    _ = define_method(rt, outgoing, "_flush", flush_body, 0, state);
    _ = define_method(rt, outgoing, "_flushOutput", flush_output_body, 1, state);
    _ = define_method(rt, outgoing, "flushHeaders", flush_headers_body, 0, state);
    _ = define_method(rt, outgoing, "pipe", pipe_body, 0, state);
    const incoming = try prototype_of(rt, try node_shared.state_get(rt, state, "IncomingMessage"));
    define_accessor(
        rt,
        incoming,
        "connection",
        incoming_connection_getter,
        incoming_connection_setter,
        state,
    );
    define_accessor(rt, incoming, "headers", headers_getter, headers_setter, state);
    define_accessor(
        rt,
        incoming,
        "headersDistinct",
        headers_distinct_getter,
        headers_distinct_setter,
        state,
    );
    define_accessor(rt, incoming, "trailers", trailers_getter, trailers_setter, state);
    define_accessor(
        rt,
        incoming,
        "trailersDistinct",
        trailers_distinct_getter,
        trailers_distinct_setter,
        state,
    );
    define_accessor(rt, incoming, "signal", signal_getter, null, state);
    _ = define_method(rt, incoming, "setTimeout", incoming_set_timeout_body, 2, state);
    _ = define_method(rt, incoming, "_read", incoming_read_body, 0, state);
    _ = define_method(rt, incoming, "_destroy", incoming_destroy_body, 2, state);
    _ = define_method(rt, incoming, "_addHeaderLines", add_header_lines_body, 2, state);
    _ = define_method(rt, incoming, "_addHeaderLine", add_header_line_body, 3, state);
    _ = define_method(
        rt,
        incoming,
        "_addHeaderLineDistinct",
        add_header_line_distinct_body,
        3,
        state,
    );
    _ = define_method(rt, incoming, "_dumpAndCloseReadable", dump_and_close_body, 0, state);
    _ = define_method(rt, incoming, "_dump", dump_body, 0, state);
    const response = try prototype_of(rt, try node_shared.state_get(rt, state, "ServerResponse"));
    _ = define_method(rt, response, "_finish", response_finish_body, 0, state);
    node_shared.define_data(
        rt,
        response,
        "statusCode",
        value_module.from_number(200),
        attribute.default_data,
    );
    node_shared.define_data(rt, response, "statusMessage", undefined_value, attribute.default_data);
    _ = define_method(rt, response, "assignSocket", assign_socket_body, 1, state);
    _ = define_method(rt, response, "detachSocket", detach_socket_body, 1, state);
    _ = define_method(rt, response, "writeInformation", write_information_body, 3, state);
    _ = define_method(rt, response, "writeContinue", write_continue_body, 1, state);
    _ = define_method(rt, response, "writeProcessing", write_processing_body, 1, state);
    _ = define_method(rt, response, "writeEarlyHints", write_early_hints_body, 2, state);
    _ = define_method(rt, response, "_implicitHeader", response_implicit_header_body, 0, state);
    _ = define_method(rt, response, "writeHead", write_head_body, 3, state);
    const request = try prototype_of(rt, try node_shared.state_get(rt, state, "ClientRequest"));
    define_accessor(rt, request, "path", request_path_getter, request_path_setter, state);
    _ = define_method(rt, request, "_finish", request_finish_body, 0, state);
    _ = define_method(rt, request, "_implicitHeader", request_implicit_header_body, 0, state);
    _ = define_method(rt, request, "abort", request_abort_body, 0, state);
    _ = define_method(rt, request, "destroy", request_destroy_body, 1, state);
    _ = define_method(rt, request, "onSocket", request_on_socket_body, 2, state);
    _ = define_method(rt, request, "_deferToConnect", defer_to_connect_body, 2, state);
    _ = define_method(rt, request, "setTimeout", request_set_timeout_body, 2, state);
    _ = define_method(rt, request, "setNoDelay", request_set_no_delay_body, 1, state);
    _ = define_method(rt, request, "setSocketKeepAlive", request_set_keep_alive_body, 2, state);
    _ = define_method(rt, request, "clearTimeout", request_clear_timeout_body, 1, state);
    const server = try prototype_of(rt, try node_shared.state_get(rt, state, "Server"));
    _ = define_method(rt, server, "close", server_close_body, 0, state);
    _ = define_method(rt, server, "closeAllConnections", close_all_connections_body, 0, state);
    _ = define_method(rt, server, "closeIdleConnections", close_idle_connections_body, 0, state);
    _ = define_method(rt, server, "setTimeout", server_set_timeout_body, 2, state);
    const agent = try prototype_of(rt, try node_shared.state_get(rt, state, "Agent"));
    _ = define_method(rt, agent, "createConnection", agent_create_connection_body, 0, state);
    _ = define_method(rt, agent, "getName", agent_get_name_body, 0, state);
    _ = define_method(rt, agent, "addRequest", agent_add_request_body, 4, state);
    _ = define_method(rt, agent, "createSocket", agent_create_socket_body, 3, state);
    _ = define_method(rt, agent, "removeSocket", agent_remove_socket_body, 2, state);
    _ = define_method(rt, agent, "keepSocketAlive", agent_keep_socket_alive_body, 1, state);
    _ = define_method(rt, agent, "reuseSocket", agent_reuse_socket_body, 2, state);
    _ = define_method(rt, agent, "destroy", agent_destroy_body, 0, state);

}

//
// Creates the http classes in the shared state, chained as node's are:
// OutgoingMessage on Stream, Agent on EventEmitter, Server on net.Server,
// IncomingMessage on Readable, ServerResponse and ClientRequest on
// OutgoingMessage.
//
pub fn create_http_classes(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    const emitter = try node_shared.state_get(rt, state, "EventEmitter");
    const stream = try node_shared.state_get(rt, state, "Stream");
    const readable = try node_shared.state_get(rt, state, "Readable");
    const net_server = try node_shared.state_get(rt, state, "netServer");
    _ = try make_http_class(rt, state, "OutgoingMessage", outgoing_constructor, 1, stream);
    const outgoing = try node_shared.state_get(rt, state, "OutgoingMessage");
    _ = try make_http_class(rt, state, "IncomingMessage", incoming_constructor, 1, readable);
    _ = try make_http_class(rt, state, "ServerResponse", server_response_constructor, 2, outgoing);
    _ = try make_http_class(rt, state, "ClientRequest", client_request_constructor, 3, outgoing);
    _ = try make_http_class(rt, state, "Server", server_constructor, 2, net_server);
    _ = try make_http_class(rt, state, "Agent", agent_constructor, 1, emitter);
    try define_http_prototypes(rt, state);
}

//
// Defines a module function on the exports object and returns it.
//
pub fn define_module_function(
    rt: *Runtime,
    made: Value,
    name: []const u8,
    comptime body: define.NativeBody,
    function_name: []const u8,
    length: u32,
    state: Value,
) Value {
    assert(name.len > 0);
    const function_value = make_closure(rt, body, function_name, length, state);
    node_shared.define_data(rt, made, name, function_value, attribute.default_data);
    assert(is_function(function_value));
    return function_value;
}

//
// Fills the shared state from the module dependencies: internal/errors at
// 0, buffer at 1, stream at 2, events at 3, internal/globals/process at 4,
// net at 5 and url at 6.
//
pub fn fill_http_state(rt: *Runtime, index: u64, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    const error_names = [_][]const u8{
        "ERR_INVALID_ARG_TYPE", "ERR_OUT_OF_RANGE", "ERR_INVALID_ARG_VALUE",
        "ERR_INVALID_THIS", "validateObject", "validateOneOf", "validateString",
        "validateInteger", "validateBoolean", "validateFunction",
        "validateNumber",
    };
    for (error_names) |name| {
        const constructor = try node_modules.dependency_export(rt, index, 0, name);
        node_shared.state_set(rt, state, name, constructor);
    }
    const buffer = try node_modules.dependency_export(rt, index, 1, "Buffer");
    node_shared.state_set(rt, state, "Buffer", buffer);
    const stream_names = [_][]const u8{ "Stream", "Readable", "Writable", "Duplex" };
    for (stream_names) |name| {
        const held = try node_modules.dependency_export(rt, index, 2, name);
        node_shared.state_set(rt, state, name, held);
    }
    const emitter = try node_modules.dependency_export(rt, index, 3, "EventEmitter");
    node_shared.state_set(rt, state, "EventEmitter", emitter);
    const process = try node_modules.dependency_export(rt, index, 4, "default");
    node_shared.state_set(rt, state, "process", process);
    const net_default = try node_modules.dependency_export(rt, index, 5, "default");
    node_shared.state_set(rt, state, "net", net_default);
    node_shared.state_set(rt, state, "netState", try property(rt, net_default, "_jsnState"));
    const net_names = [_][]const u8{ "Server", "Socket", "createConnection" };
    for (net_names) |name| {
        const held = try node_modules.dependency_export(rt, index, 5, name);
        var key_buffer: [32]u8 = undefined;
        const key = std.fmt.bufPrint(&key_buffer, "net{s}", .{name}) catch unreachable;
        node_shared.state_set(rt, state, key, held);
    }
    const url_to_http_options = try node_modules.dependency_export(
        rt,
        index,
        6,
        "urlToHttpOptions",
    );
    node_shared.state_set(rt, state, "urlToHttpOptions", url_to_http_options);
    node_shared.state_set(rt, state, "holders", try node_shared.make_weak_map(rt));
    set_field_number(rt, state, "maxHeaderSize", core.max_header_size_default);
}

//
// Evaluates node:http: the classes, METHODS, STATUS_CODES, the functions
// and the global agent, in node's export order.
//
pub fn evaluate_http(rt: *Runtime, index: u64) Thrown!void {
    const state = node_shared.make_state(rt);
    try fill_http_state(rt, index, state);
    try create_http_classes(rt, state);
    const agent_options = object.create_plain_object(rt);
    try set_property(rt, agent_options, "keepAlive", true_value);
    try set_property(rt, agent_options, "scheduling", text(rt, "lifo"));
    try set_property(rt, agent_options, "timeout", value_module.from_number(5000));
    const global_agent = try make_agent(rt, state, agent_options, false);
    node_shared.state_set(rt, state, "globalAgent", global_agent);
    const made = object.create_plain_object(rt);
    const connection_listener = define_module_function(
        rt,
        made,
        "_connectionListener",
        connection_listener_body,
        "connectionListener",
        1,
        state,
    );
    const methods = node_shared.make_array(rt);
    for (core.methods) |method| {
        _ = try node_shared.array_push(rt, methods, text(rt, method));
    }
    node_shared.define_data(rt, made, "METHODS", methods, attribute.default_data);
    const status_codes = object.create_plain_object(rt);
    for (core.status_codes) |entry| {
        var key_buffer: [8]u8 = undefined;
        const key = std.fmt.bufPrint(&key_buffer, "{d}", .{entry.code}) catch unreachable;
        node_shared.define_data(
            rt,
            status_codes,
            key,
            text(rt, entry.text),
            attribute.default_data,
        );
    }
    node_shared.define_data(rt, made, "STATUS_CODES", status_codes, attribute.default_data);
    const class_names = [_][]const u8{
        "Agent", "ClientRequest", "IncomingMessage", "OutgoingMessage",
        "Server", "ServerResponse",
    };
    for (class_names) |name| {
        const constructor = try node_shared.state_get(rt, state, name);
        node_shared.define_data(rt, made, name, constructor, attribute.default_data);
    }
    const create_server = define_module_function(
        rt,
        made,
        "createServer",
        create_server_body,
        "createServer",
        2,
        state,
    );
    const is_valid_name = define_module_function(
        rt,
        made,
        "isValidHeaderName",
        is_valid_header_name_body,
        "isValidHeaderName",
        1,
        state,
    );
    const is_valid_value = define_module_function(
        rt,
        made,
        "isValidHeaderValue",
        is_valid_header_value_body,
        "isValidHeaderValue",
        2,
        state,
    );
    const validate_name = define_module_function(
        rt,
        made,
        "validateHeaderName",
        validate_header_name_body,
        "validateHeaderName",
        0,
        state,
    );
    const validate_value = define_module_function(
        rt,
        made,
        "validateHeaderValue",
        validate_header_value_body,
        "validateHeaderValue",
        0,
        state,
    );
    const get_function = define_module_function(rt, made, "get", get_body, "get", 3, state);
    const request_function = define_module_function(
        rt,
        made,
        "request",
        request_body,
        "request",
        3,
        state,
    );
    const set_max_idle = define_module_function(
        rt,
        made,
        "setMaxIdleHTTPParsers",
        set_max_idle_parsers_body,
        "setMaxIdleHTTPParsers",
        1,
        state,
    );
    const set_proxy = define_module_function(
        rt,
        made,
        "setGlobalProxyFromEnv",
        set_global_proxy_body,
        "setGlobalProxyFromEnv",
        0,
        state,
    );
    const mask = define_module_function(
        rt,
        made,
        "websocketMask",
        websocket_mask_body,
        "websocketMask",
        5,
        state,
    );
    const unmask = define_module_function(
        rt,
        made,
        "websocketUnmask",
        websocket_unmask_body,
        "websocketUnmask",
        2,
        state,
    );
    node_shared.define_accessor_on(
        rt,
        made,
        "maxHeaderSize",
        max_header_size_getter,
        null,
        state,
        true,
    );
    node_shared.define_accessor_on(
        rt,
        made,
        "globalAgent",
        global_agent_getter,
        global_agent_setter,
        state,
        true,
    );
    const global = runtime_state.intrinsic(rt, .global_object);
    var websocket = try property(rt, global, "WebSocket");
    if (!is_function(websocket)) {
        websocket = try make_websocket_class(rt, state);
    }
    node_shared.define_data(rt, made, "WebSocket", websocket, attribute.default_data);
    var close_event = try property(rt, global, "CloseEvent");
    if (!is_function(close_event)) {
        close_event = try make_event_class(rt, state, "CloseEvent");
    }
    node_shared.define_data(rt, made, "CloseEvent", close_event, attribute.default_data);
    var message_event = try property(rt, global, "MessageEvent");
    if (!is_function(message_event)) {
        message_event = try make_event_class(rt, state, "MessageEvent");
    }
    node_shared.define_data(rt, made, "MessageEvent", message_event, attribute.default_data);
    node_shared.define_data(rt, made, "_jsnState", state, 0);
    try node_modules.set_export(rt, index, "default", made);
    try node_modules.set_export(rt, index, "_connectionListener", connection_listener);
    try node_modules.set_export(rt, index, "METHODS", methods);
    try node_modules.set_export(rt, index, "STATUS_CODES", status_codes);
    for (class_names) |name| {
        const constructor = try node_shared.state_get(rt, state, name);
        try node_modules.set_export(rt, index, name, constructor);
    }
    try node_modules.set_export(rt, index, "createServer", create_server);
    try node_modules.set_export(rt, index, "isValidHeaderName", is_valid_name);
    try node_modules.set_export(rt, index, "isValidHeaderValue", is_valid_value);
    try node_modules.set_export(rt, index, "validateHeaderName", validate_name);
    try node_modules.set_export(rt, index, "validateHeaderValue", validate_value);
    try node_modules.set_export(rt, index, "get", get_function);
    try node_modules.set_export(rt, index, "request", request_function);
    try node_modules.set_export(rt, index, "setMaxIdleHTTPParsers", set_max_idle);
    try node_modules.set_export(rt, index, "setGlobalProxyFromEnv", set_proxy);
    try node_modules.set_export(rt, index, "websocketMask", mask);
    try node_modules.set_export(rt, index, "websocketUnmask", unmask);
    try node_modules.set_export(rt, index, "maxHeaderSize", value_module.from_number(
        core.max_header_size_default,
    ));
    try node_modules.set_export(rt, index, "globalAgent", global_agent);
    try node_modules.set_export(rt, index, "WebSocket", websocket);
    try node_modules.set_export(rt, index, "CloseEvent", close_event);
    try node_modules.set_export(rt, index, "MessageEvent", message_event);
}

//
// Makes a WebSocket class whose constructor throws ERR_NOT_IMPLEMENTED,
// until the websocket client lands; node:http exports the class.
//
pub fn make_websocket_class(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const global = runtime_state.intrinsic(rt, .global_object);
    const event_target = try property(rt, global, "EventTarget");
    const prototype = make_prototype(rt, try prototype_of(rt, event_target));
    const constructor = node_shared.create_class(
        rt,
        websocket_constructor,
        "WebSocket",
        1,
        prototype,
        event_target,
        state,
    );
    _ = define_method(rt, prototype, "close", websocket_method_body, 0, state);
    _ = define_method(rt, prototype, "send", websocket_method_body, 1, state);
    const accessors = [_][]const u8{
        "readyState", "bufferedAmount", "url", "extensions", "protocol",
        "onopen", "onerror", "onclose", "onmessage", "binaryType",
    };
    for (accessors) |name| {
        define_accessor(
            rt,
            prototype,
            name,
            websocket_accessor_body,
            websocket_accessor_body,
            state,
        );
    }
    const constants = [_]struct { name: []const u8, value: f64 }{
        .{ .name = "CONNECTING", .value = 0 },
        .{ .name = "OPEN", .value = 1 },
        .{ .name = "CLOSING", .value = 2 },
        .{ .name = "CLOSED", .value = 3 },
    };
    for (constants) |entry| {
        node_shared.define_data(
            rt,
            constructor,
            entry.name,
            value_module.from_number(entry.value),
            attribute.default_data,
        );
        node_shared.define_data(
            rt,
            prototype,
            entry.name,
            value_module.from_number(entry.value),
            attribute.default_data,
        );
    }
    return constructor;
}

//
// The WebSocket constructor: not implemented yet.
//
pub fn websocket_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    assert(value_module.is_object(state));
    return throw_coded_error(
        rt,
        "Error",
        "ERR_NOT_IMPLEMENTED",
        "WebSocket is not implemented in jsn yet",
    );
}

//
// A WebSocket prototype method: no instance can exist while the
// constructor throws, so it throws the same ERR_NOT_IMPLEMENTED.
//
pub fn websocket_method_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    assert(value_module.is_object(state));
    return throw_coded_error(
        rt,
        "Error",
        "ERR_NOT_IMPLEMENTED",
        "WebSocket is not implemented in jsn yet",
    );
}

//
// A WebSocket prototype accessor: no instance can exist while the
// constructor throws, so it throws the same ERR_NOT_IMPLEMENTED.
//
pub fn websocket_accessor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    assert(value_module.is_object(state));
    return throw_coded_error(
        rt,
        "Error",
        "ERR_NOT_IMPLEMENTED",
        "WebSocket is not implemented in jsn yet",
    );
}

//
// Makes a CloseEvent or MessageEvent class over Event when the globals do
// not hold one.
//
pub fn make_event_class(rt: *Runtime, state: Value, name: []const u8) Thrown!Value {
    assert(name.len > 0);
    const global = runtime_state.intrinsic(rt, .global_object);
    const event_class = try property(rt, global, "Event");
    const prototype = make_prototype(rt, try prototype_of(rt, event_class));
    return node_shared.create_class(
        rt,
        event_constructor,
        name,
        1,
        prototype,
        event_class,
        state,
    );
}

//
// The CloseEvent and MessageEvent constructor: an Event with the init
// fields copied, as node's classes set them.
//
pub fn event_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    assert(value_module.is_object(state));
    const global = runtime_state.intrinsic(rt, .global_object);
    const event_class = try property(rt, global, "Event");
    const instance = try function.construct(
        rt,
        event_class,
        &.{ argument(call, 0), argument(call, 1) },
        event_class,
    );
    const init = argument(call, 1);
    if (value_module.is_object(init)) {
        const keys = try object_keys(rt, init);
        const count = try node_shared.array_length(rt, keys);
        var index: u64 = 0;
        while (index < count) : (index += 1) {
            const key = try node_shared.array_at(rt, keys, index);
            const value = try object.get_property(rt, init, key);
            try object.set_property(rt, instance, key, value);
        }
    }
    _ = object.set_prototype_of(rt, instance, try prototype_of(rt, call.callee)) catch {
        _ = promise.take_exception(rt);
    };
    return instance;
}

//
// https.Server([options][, requestListener]): an HTTPS server. Listening
// throws ERR_NOT_IMPLEMENTED until node:tls lands.
//
pub fn https_server_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    assert(value_module.is_object(state));
    return make_server(rt, state, "HttpsServer", argument(call, 0), argument(call, 1), true);
}

//
// https.createServer([options][, requestListener]): a new https.Server.
//
pub fn https_create_server_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    assert(value_module.is_object(state));
    return make_server(rt, state, "HttpsServer", argument(call, 0), argument(call, 1), true);
}

//
// https.request(...args): a ClientRequest for an https URL. The TLS
// handshake throws ERR_NOT_IMPLEMENTED until node:tls lands. Its length is
// 0, as node's rest-args wrapper gives it.
//
pub fn https_request_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    assert(value_module.is_object(state));
    return make_client_request(
        rt,
        state,
        argument(call, 0),
        argument(call, 1),
        argument(call, 2),
        true,
    );
}

//
// https.get(...args): an https ClientRequest ended at once.
//
pub fn https_get_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    assert(value_module.is_object(state));
    const req = try make_client_request(
        rt,
        state,
        argument(call, 0),
        argument(call, 1),
        argument(call, 2),
        true,
    );
    _ = try call_method(rt, req, "end", &.{});
    return req;
}

//
// Evaluates node:https on the node:http state its dependency evaluated:
// the https Agent and Server classes chained to the http ones, the global
// agent, and createServer, get and request, in node's export order.
//
pub fn evaluate_https(rt: *Runtime, index: u64) Thrown!void {
    const http_default = try node_modules.dependency_export(rt, index, 0, "default");
    const state = try property(rt, http_default, "_jsnState");
    assert(value_module.is_object(state));
    const agent_class = try node_shared.state_get(rt, state, "Agent");
    const server_class = try node_shared.state_get(rt, state, "Server");
    const https_agent = try make_http_class(
        rt,
        state,
        "HttpsAgent",
        https_agent_constructor,
        1,
        agent_class,
    );
    const https_server = try make_http_class(
        rt,
        state,
        "HttpsServer",
        https_server_constructor,
        2,
        server_class,
    );
    const https_agent_prototype = try prototype_of(rt, https_agent);
    _ = define_method(
        rt,
        https_agent_prototype,
        "createConnection",
        https_agent_create_connection_body,
        0,
        state,
    );
    const https_server_prototype = try prototype_of(rt, https_server);
    _ = define_method(
        rt,
        https_server_prototype,
        "listen",
        https_server_listen_body,
        0,
        state,
    );
    const agent_options = object.create_plain_object(rt);
    try set_property(rt, agent_options, "keepAlive", true_value);
    try set_property(rt, agent_options, "scheduling", text(rt, "lifo"));
    try set_property(rt, agent_options, "timeout", value_module.from_number(5000));
    const global_agent = try make_agent(rt, state, agent_options, true);
    node_shared.state_set(rt, state, "httpsGlobalAgent", global_agent);
    const made = object.create_plain_object(rt);
    node_shared.define_data(rt, made, "Agent", https_agent, attribute.default_data);
    node_shared.define_data(rt, made, "globalAgent", global_agent, attribute.default_data);
    node_shared.define_data(rt, made, "Server", https_server, attribute.default_data);
    const create_server = define_module_function(
        rt,
        made,
        "createServer",
        https_create_server_body,
        "createServer",
        2,
        state,
    );
    const get_function = define_module_function(
        rt,
        made,
        "get",
        https_get_body,
        "get",
        3,
        state,
    );
    const request_function = define_module_function(
        rt,
        made,
        "request",
        https_request_body,
        "request",
        0,
        state,
    );
    try node_modules.set_export(rt, index, "default", made);
    try node_modules.set_export(rt, index, "Agent", https_agent);
    try node_modules.set_export(rt, index, "globalAgent", global_agent);
    try node_modules.set_export(rt, index, "Server", https_server);
    try node_modules.set_export(rt, index, "createServer", create_server);
    try node_modules.set_export(rt, index, "get", get_function);
    try node_modules.set_export(rt, index, "request", request_function);
}

//
// Returns the Date header line for now, as utcDateHeader in
// lib/internal/http/outgoing.js formats it.
//
pub fn utc_date_header(rt: *Runtime) Thrown!Value {
    const global = runtime_state.intrinsic(rt, .global_object);
    const date_class = try property(rt, global, "Date");
    const now = try function.construct(rt, date_class, &.{}, date_class);
    const made = try call_method(rt, now, "toUTCString", &.{});
    assert(is_string(made));
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(runtime_state.system_allocator(rt));
    const gpa = runtime_state.system_allocator(rt);
    bytes.appendSlice(gpa, "Date: ") catch {
        return node_crypto.out_of_memory(rt);
    };
    var value_bytes = try string_bytes(rt, made);
    defer value_bytes.deinit(gpa);
    bytes.appendSlice(gpa, value_bytes.items) catch {
        return node_crypto.out_of_memory(rt);
    };
    bytes.appendSlice(gpa, "\r\n") catch {
        return node_crypto.out_of_memory(rt);
    };
    return text(rt, bytes.items);
}

//
// Notes one rendered header in the store state record, as matchHeader in
// lib/internal/http/outgoing.js does for the special names.
//
pub fn match_header(
    rt: *Runtime,
    holder: Value,
    state_record: Value,
    name: Value,
    value: Value,
) Thrown!void {
    assert(is_string(name));
    var name_bytes = try string_bytes(rt, name);
    defer name_bytes.deinit(runtime_state.system_allocator(rt));
    if (name_bytes.items.len < 4 or name_bytes.items.len > 17) {
        return;
    }
    for (name_bytes.items) |*byte| {
        byte.* = core.ascii_lower_byte(byte.*);
    }
    const lower = name_bytes.items;
    var value_bytes = try string_bytes(rt, try to_text(rt, value));
    defer value_bytes.deinit(runtime_state.system_allocator(rt));
    if (std.mem.eql(u8, lower, "connection")) {
        set_field_bool(rt, state_record, "connection", true);
        set_field_bool(rt, holder, "removedConnection", false);
        if (core.header_value_has_token(value_bytes.items, "close")) {
            set_field_bool(rt, holder, "last", true);
        } else {
            set_field_bool(rt, holder, "shouldKeepAlive", true);
        }
    } else if (std.mem.eql(u8, lower, "transfer-encoding")) {
        set_field_bool(rt, state_record, "te", true);
        set_field_bool(rt, holder, "removedTE", false);
        if (core.header_value_has_token(value_bytes.items, "chunked")) {
            set_field_bool(rt, holder, "chunkedEncoding", true);
        }
    } else if (std.mem.eql(u8, lower, "content-length")) {
        set_field_bool(rt, state_record, "contLen", true);
        const number = try conversions.to_number(rt, value);
        set_field(rt, holder, "contentLength", value_module.from_number(number));
        set_field_bool(rt, holder, "removedContLen", false);
    } else if (std.mem.eql(u8, lower, "date")) {
        set_field_bool(rt, state_record, "date", true);
    } else if (std.mem.eql(u8, lower, "expect")) {
        set_field_bool(rt, state_record, "expect", true);
    } else if (std.mem.eql(u8, lower, "trailer")) {
        set_field_bool(rt, state_record, "trailer", true);
    } else if (std.mem.eql(u8, lower, "keep-alive")) {
        set_field_bool(rt, holder, "defaultKeepAlive", false);
    }
}

//
// Renders one header line into the store state record, as storeHeader in
// lib/internal/http/outgoing.js does, validating when asked.
//
pub fn render_header_line(
    rt: *Runtime,
    holder: Value,
    state_record: Value,
    name: Value,
    value: Value,
    validate: bool,
    lenient: bool,
) Thrown!void {
    assert(value_module.is_object(state_record));
    if (validate) {
        try validate_header_value(rt, name, value, lenient);
    }
    const header = field(rt, state_record, "header");
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(runtime_state.system_allocator(rt));
    const gpa = runtime_state.system_allocator(rt);
    var header_bytes = try string_bytes(rt, header);
    defer header_bytes.deinit(gpa);
    bytes.appendSlice(gpa, header_bytes.items) catch {
        return node_crypto.out_of_memory(rt);
    };
    var name_bytes = try string_bytes(rt, try to_text(rt, name));
    defer name_bytes.deinit(gpa);
    bytes.appendSlice(gpa, name_bytes.items) catch {
        return node_crypto.out_of_memory(rt);
    };
    bytes.appendSlice(gpa, ": ") catch {
        return node_crypto.out_of_memory(rt);
    };
    var value_bytes = try string_bytes(rt, try to_text(rt, value));
    defer value_bytes.deinit(gpa);
    bytes.appendSlice(gpa, value_bytes.items) catch {
        return node_crypto.out_of_memory(rt);
    };
    bytes.appendSlice(gpa, "\r\n") catch {
        return node_crypto.out_of_memory(rt);
    };
    set_field(rt, state_record, "header", text(rt, bytes.items));
    try match_header(rt, holder, state_record, name, value);
}

//
// Renders one header, joining a cookie array with '; ' and rendering other
// arrays as one line each, as processHeader in lib/internal/http/outgoing.js
// does, with the uniqueHeaders join.
//
pub fn process_header(
    rt: *Runtime,
    holder: Value,
    state_record: Value,
    name: Value,
    value: Value,
    validate: bool,
    lenient: bool,
) Thrown!void {
    assert(value_module.is_object(state_record));
    if (validate) {
        try validate_header_name(rt, name, "Header name");
    }
    if (is_array_value(rt, value)) {
        const count = try node_shared.array_length(rt, value);
        var name_bytes = try string_bytes(rt, name);
        defer name_bytes.deinit(runtime_state.system_allocator(rt));
        for (name_bytes.items) |*byte| {
            byte.* = core.ascii_lower_byte(byte.*);
        }
        // isCookieField: only the cookie field joins; set-cookie keeps a line per value.
        const is_cookie = std.mem.eql(u8, name_bytes.items, "cookie");
        var is_unique = false;
        const unique = field(rt, holder, "uniqueHeaders");
        if (is_array_value(rt, unique)) {
            const unique_count = try node_shared.array_length(rt, unique);
            var index: u64 = 0;
            while (index < unique_count) : (index += 1) {
                const item = try node_shared.array_at(rt, unique, index);
                if (is_string(item) and string.equals_latin1(rt, item, name_bytes.items)) {
                    is_unique = true;
                    break;
                }
            }
        }
        if ((count < 2 or !is_cookie) and !is_unique) {
            var index: u64 = 0;
            while (index < count) : (index += 1) {
                const item = try node_shared.array_at(rt, value, index);
                try render_header_line(rt, holder, state_record, name, item, validate, lenient);
            }
            return;
        }
        var joined: std.ArrayList(u8) = .empty;
        defer joined.deinit(runtime_state.system_allocator(rt));
        const gpa = runtime_state.system_allocator(rt);
        var index: u64 = 0;
        while (index < count) : (index += 1) {
            if (index > 0) {
                joined.appendSlice(gpa, "; ") catch {
                    return node_crypto.out_of_memory(rt);
                };
            }
            const item = try node_shared.array_at(rt, value, index);
            var item_bytes = try string_bytes(rt, try to_text(rt, item));
            defer item_bytes.deinit(gpa);
            joined.appendSlice(gpa, item_bytes.items) catch {
                return node_crypto.out_of_memory(rt);
            };
        }
        try render_header_line(
            rt,
            holder,
            state_record,
            name,
            text(rt, joined.items),
            validate,
            lenient,
        );
        return;
    }
    try render_header_line(rt, holder, state_record, name, value, validate, lenient);
}

//
// Appends `words` to the header text in the store state record.
//
pub fn append_header_text(rt: *Runtime, state_record: Value, words: []const u8) Thrown!void {
    assert(words.len > 0);
    const header = field(rt, state_record, "header");
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(runtime_state.system_allocator(rt));
    const gpa = runtime_state.system_allocator(rt);
    var header_bytes = try string_bytes(rt, header);
    defer header_bytes.deinit(gpa);
    bytes.appendSlice(gpa, header_bytes.items) catch {
        return node_crypto.out_of_memory(rt);
    };
    bytes.appendSlice(gpa, words) catch {
        return node_crypto.out_of_memory(rt);
    };
    set_field(rt, state_record, "header", text(rt, bytes.items));
}

//
// Stores the rendered header block of holder `holder` from `first_line` and
// `headers`, as _storeHeader in lib/internal/http/outgoing.js: the date,
// keep-alive, content-length and chunked rules, and the trailer check.
// `headers` is the stored headers record when `stored` is true, else an
// object, an array of pairs, a flat array, or null.
//
pub fn store_header_block(
    rt: *Runtime,
    state: Value,
    holder: Value,
    first_line: Value,
    headers: Value,
    stored: bool,
) Thrown!void {
    assert(is_string(first_line));
    try read_outgoing(rt, holder);
    const state_record = make_record(rt);
    set_field_bool(rt, state_record, "connection", false);
    set_field_bool(rt, state_record, "contLen", false);
    set_field_bool(rt, state_record, "te", false);
    set_field_bool(rt, state_record, "date", false);
    set_field_bool(rt, state_record, "expect", false);
    set_field_bool(rt, state_record, "trailer", false);
    set_field(rt, state_record, "header", first_line);
    const lenient = try is_lenient_header_validation(rt, holder);
    if (stored) {
        if (value_module.is_object(headers)) {
            const keys = try object_keys(rt, headers);
            const count = try node_shared.array_length(rt, keys);
            var index: u64 = 0;
            while (index < count) : (index += 1) {
                const key = try node_shared.array_at(rt, keys, index);
                const pair = try object.get_property(rt, headers, key);
                const name = try node_shared.array_at(rt, pair, 0);
                const value = try node_shared.array_at(rt, pair, 1);
                try process_header(rt, holder, state_record, name, value, false, lenient);
            }
        }
    } else if (is_array_value(rt, headers)) {
        const count = try node_shared.array_length(rt, headers);
        var pairs = false;
        if (count > 0) {
            pairs = is_array_value(rt, try node_shared.array_at(rt, headers, 0));
        }
        if (pairs) {
            var index: u64 = 0;
            while (index < count) : (index += 1) {
                const pair = try node_shared.array_at(rt, headers, index);
                const name = try node_shared.array_at(rt, pair, 0);
                const value = try node_shared.array_at(rt, pair, 1);
                try process_header(rt, holder, state_record, name, value, true, lenient);
            }
        } else {
            if (count % 2 != 0) {
                return throw_coded_error(
                    rt,
                    "TypeError",
                    "ERR_INVALID_ARG_VALUE",
                    "The argument 'headers' is invalid. Received an array with an " ++
                        "odd number of elements",
                );
            }
            var index: u64 = 0;
            while (index < count) : (index += 2) {
                const name = try node_shared.array_at(rt, headers, index);
                const value = try node_shared.array_at(rt, headers, index + 1);
                try process_header(rt, holder, state_record, name, value, true, lenient);
            }
        }
    } else if (value_module.is_object(headers)) {
        const keys = try object_keys(rt, headers);
        const count = try node_shared.array_length(rt, keys);
        var index: u64 = 0;
        while (index < count) : (index += 1) {
            const key = try node_shared.array_at(rt, keys, index);
            const value = try object.get_property(rt, headers, key);
            try process_header(rt, holder, state_record, key, value, true, lenient);
        }
    }
    if (field_bool(rt, holder, "sendDate") and !field_bool(rt, state_record, "date")) {
        const date_line = try utc_date_header(rt);
        var date_bytes = try string_bytes(rt, date_line);
        defer date_bytes.deinit(runtime_state.system_allocator(rt));
        try append_header_text(rt, state_record, date_bytes.items);
    }
    const status_code = field_number(rt, holder, "statusCode");
    if (field_bool(rt, holder, "chunkedEncoding") and
        (status_code == 204 or status_code == 304))
    {
        set_field_bool(rt, holder, "chunkedEncoding", false);
        set_field_bool(rt, holder, "shouldKeepAlive", false);
    }
    if (field_bool(rt, holder, "removedConnection")) {
        set_field_bool(rt, holder, "last", !field_bool(rt, holder, "shouldKeepAlive"));
    } else if (!field_bool(rt, state_record, "connection")) {
        const should_send_keep_alive = field_bool(rt, holder, "shouldKeepAlive") and
            (field_bool(rt, state_record, "contLen") or
                field_bool(rt, holder, "useChunkedEncodingByDefault") or
                value_module.is_object(field(rt, holder, "agent")));
        if (should_send_keep_alive and
            field_bool(rt, holder, "maxRequestsOnConnectionReached"))
        {
            try append_header_text(rt, state_record, "Connection: close\r\n");
        } else if (should_send_keep_alive) {
            const timeout = field_number(rt, holder, "keepAliveTimeout");
            if (timeout != 0 and field_bool(rt, holder, "defaultKeepAlive")) {
                var line: std.ArrayList(u8) = .empty;
                defer line.deinit(runtime_state.system_allocator(rt));
                const gpa = runtime_state.system_allocator(rt);
                const seconds: i64 = @intFromFloat(@floor(timeout / 1000));
                const max_requests: i64 = @intFromFloat(
                    field_number(rt, holder, "maxRequestsPerSocket"),
                );
                const head = std.fmt.allocPrint(
                    gpa,
                    "Connection: keep-alive\r\nKeep-Alive: timeout={d}",
                    .{seconds},
                ) catch {
                    return node_crypto.out_of_memory(rt);
                };
                defer gpa.free(head);
                line.appendSlice(gpa, head) catch {
                    return node_crypto.out_of_memory(rt);
                };
                if (max_requests > 0) {
                    const tail = std.fmt.allocPrint(gpa, ", max={d}", .{max_requests}) catch {
                        return node_crypto.out_of_memory(rt);
                    };
                    defer gpa.free(tail);
                    line.appendSlice(gpa, tail) catch {
                        return node_crypto.out_of_memory(rt);
                    };
                }
                line.appendSlice(gpa, "\r\n") catch {
                    return node_crypto.out_of_memory(rt);
                };
                try append_header_text(rt, state_record, line.items);
            } else {
                try append_header_text(rt, state_record, "Connection: keep-alive\r\n");
            }
        } else {
            set_field_bool(rt, holder, "last", true);
            try append_header_text(rt, state_record, "Connection: close\r\n");
        }
    }
    if (!field_bool(rt, state_record, "contLen") and !field_bool(rt, state_record, "te")) {
        if (!field_bool(rt, holder, "hasBody")) {
            set_field_bool(rt, holder, "chunkedEncoding", false);
        } else if (!field_bool(rt, holder, "useChunkedEncodingByDefault")) {
            set_field_bool(rt, holder, "last", true);
        } else if (!field_bool(rt, state_record, "trailer") and
            !field_bool(rt, holder, "removedContLen") and
            value_module.is_number(field(rt, holder, "contentLength")))
        {
            const gpa = runtime_state.system_allocator(rt);
            const length = field_number(rt, holder, "contentLength");
            const made = std.fmt.allocPrint(gpa, "Content-Length: {d}\r\n", .{length}) catch {
                return node_crypto.out_of_memory(rt);
            };
            defer gpa.free(made);
            try append_header_text(rt, state_record, made);
        } else if (!field_bool(rt, holder, "removedTE")) {
            try append_header_text(rt, state_record, "Transfer-Encoding: chunked\r\n");
            set_field_bool(rt, holder, "chunkedEncoding", true);
        } else {
            set_field_bool(rt, holder, "last", true);
        }
    }
    if (!field_bool(rt, holder, "chunkedEncoding") and
        field_bool(rt, state_record, "trailer"))
    {
        return throw_coded_error(
            rt,
            "Error",
            "ERR_HTTP_TRAILER_INVALID",
            "Trailers are invalid with this transfer encoding",
        );
    }
    try append_header_text(rt, state_record, "\r\n");
    set_field(rt, holder, "header", field(rt, state_record, "header"));
    set_field_bool(rt, holder, "headerSent", false);
    try sync_outgoing(rt, holder);
    if (field_bool(rt, state_record, "expect")) {
        try send_data(rt, state, holder, text(rt, ""), undefined_value, null_value);
    }
}

//
// _renderHeaders(): the stored headers as an object keyed by the names as
// given, as OutgoingMessage.prototype._renderHeaders.
//
pub fn render_headers_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of(rt, state, call.this, "OutgoingMessage");
    try check_headers_not_sent(rt, holder, "render");
    const made = object.create_plain_object(rt);
    const headers = field(rt, holder, "outHeaders");
    if (!value_module.is_object(headers)) {
        return made;
    }
    const keys = try object_keys(rt, headers);
    const count = try node_shared.array_length(rt, keys);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const key = try node_shared.array_at(rt, keys, index);
        const pair = try object.get_property(rt, headers, key);
        const name = try node_shared.array_at(rt, pair, 0);
        const value = try node_shared.array_at(rt, pair, 1);
        try object.set_property(rt, made, name, value);
    }
    return made;
}

//
// _storeHeader(firstLine, headers): stores the rendered header block, as
// OutgoingMessage.prototype._storeHeader.
//
pub fn store_header_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of(rt, state, call.this, "OutgoingMessage");
    const headers = argument(call, 1);
    const stored = headers == field(rt, holder, "outHeaders") and
        value_module.is_object(headers);
    try store_header_block(rt, state, holder, argument(call, 0), headers, stored);
    return undefined_value;
}

test {
    _ = @import("node-http.test.zig");
    _ = @import("node-http-core.test.zig");
}
