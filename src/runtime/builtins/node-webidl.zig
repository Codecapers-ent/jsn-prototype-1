//
// undici's lib/web/webidl/index.js, as node v26.15.0 bundles it (deps/undici, version
// 8.14.1): the Web IDL conversions and errors fetch, Headers, Request, Response, FormData
// and WebSocket use. Each function keeps undici's checks, order and messages, so a wrong
// argument throws the TypeError node throws. A converter that runs per element, such as
// sequence<ByteString>, takes the element converter as a Zig function, where undici builds
// a closure. docs/fetch.md explains how the fetch modules fit together.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const inspect = @import("../inspect.zig");
const iteration = @import("../iteration.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const symbol = @import("../symbol.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const MessageText = errors.MessageText;
const undefined_value = value_module.undefined_value;
const null_value = value_module.null_value;

//
// Appends text to a message being built.
//
pub fn add(rt: *Runtime, message: *MessageText, bytes: []const u8) void {
    errors.append_text(rt, message, bytes);
}

//
// Appends a string value to a message being built.
//
pub fn add_string(rt: *Runtime, message: *MessageText, text: Value) void {
    assert(value_module.is_string(text));
    errors.append_string(rt, message, text);
}

//
// Appends a number as JavaScript's String(number) writes it.
//
pub fn add_number(rt: *Runtime, message: *MessageText, number: f64) Thrown!void {
    const text = try conversions.to_string(rt, value_module.from_number(number));
    errors.append_string(rt, message, text);
}

//
// webidl.errors.exception: a TypeError whose message is `${header}: ${message}`. The
// caller builds the message and frees it.
//
pub fn exception(rt: *Runtime, header: []const u8, message: *MessageText) Thrown {
    var whole: MessageText = .empty;
    defer whole.deinit(runtime_state.system_allocator(rt));
    add(rt, &whole, header);
    add(rt, &whole, ": ");
    add(rt, &whole, message.items);
    return errors.throw_built(rt, .type_error, &whole);
}

//
// webidl.errors.exception with a message that is plain text.
//
pub fn exception_text(rt: *Runtime, header: []const u8, text: []const u8) Thrown {
    var message: MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    add(rt, &message, text);
    return exception(rt, header, &message);
}

//
// webidl.errors.conversionFailed: "Argument 1 could not be converted to one of: a, b."
//
pub fn conversion_failed(
    rt: *Runtime,
    prefix: []const u8,
    argument: []const u8,
    types: []const []const u8,
) Thrown {
    assert(types.len > 0);
    var message: MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    add(rt, &message, argument);
    add(rt, &message, " could not be converted to");
    add(rt, &message, if (types.len == 1) "" else " one of");
    add(rt, &message, ": ");
    for (types, 0..) |name, position| {
        if (position > 0) {
            add(rt, &message, ", ");
        }
        add(rt, &message, name);
    }
    add(rt, &message, ".");
    return exception(rt, prefix, &message);
}

//
// webidl.errors.invalidArgument: `"value" is an invalid type.`
//
pub fn invalid_argument(rt: *Runtime, prefix: []const u8, value: Value, type_name: []const u8) Thrown {
    var message: MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    add(rt, &message, "\"");
    add_string(rt, &message, try conversions.to_string(rt, value));
    add(rt, &message, "\" is an invalid ");
    add(rt, &message, type_name);
    add(rt, &message, ".");
    return exception(rt, prefix, &message);
}

//
// webidl.brandCheck's failure: a TypeError "Illegal invocation" whose code is
// ERR_INVALID_THIS, as undici sets it for node.
//
pub fn throw_illegal_invocation(rt: *Runtime) Thrown {
    return runtime_state.throw_value(rt, try illegal_invocation_error(rt));
}

//
// The error webidl.brandCheck throws, for a caller that rejects a promise with it.
//
pub fn illegal_invocation_error(rt: *Runtime) Thrown!Value {
    const made = errors.create_error(rt, .type_error, "Illegal invocation");
    try node_shared.set_property(rt, made, "code", node_shared.text_value(rt, "ERR_INVALID_THIS"));
    return made;
}

//
// webidl.argumentLengthCheck: "2 arguments required, but only 1 found."
//
pub fn argument_length_check(rt: *Runtime, length: usize, min: usize, context: []const u8) Thrown!void {
    if (length >= min) {
        return;
    }
    var message: MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    try add_number(rt, &message, @floatFromInt(min));
    add(rt, &message, " argument");
    add(rt, &message, if (min != 1) "s" else "");
    add(rt, &message, " required, but");
    add(rt, &message, if (length != 0) " only" else "");
    add(rt, &message, " ");
    try add_number(rt, &message, @floatFromInt(length));
    add(rt, &message, " found.");
    return exception(rt, context, &message);
}

//
// webidl.illegalConstructor.
//
pub fn illegal_constructor(rt: *Runtime) Thrown {
    return exception_text(rt, "TypeError", "Illegal constructor");
}

//
// webidl.util.Stringify: a symbol as Symbol(description), an object or function as
// util.inspect writes it, a string in double quotes, a bigint with its n, and anything else
// as String(V).
//
pub fn add_stringified(rt: *Runtime, message: *MessageText, value: Value) Thrown!void {
    if (value_module.is_symbol(value)) {
        add(rt, message, "Symbol(");
        const description = symbol.description_of(value);
        if (value_module.is_string(description)) {
            add_string(rt, message, description);
        } else {
            add(rt, message, "undefined");
        }
        add(rt, message, ")");
        return;
    }
    if (value_module.is_object(value)) {
        var text: inspect.Text = .empty;
        defer text.deinit(runtime_state.system_allocator(rt));
        try inspect.inspect(rt, &text, value);
        add(rt, message, text.items);
        return;
    }
    if (value_module.is_string(value)) {
        add(rt, message, "\"");
        add_string(rt, message, value);
        add(rt, message, "\"");
        return;
    }
    add_string(rt, message, try conversions.to_string(rt, value));
    if (value_module.is_bigint(value)) {
        add(rt, message, "n");
    }
}

//
// webidl.util.TypeValueToString: the ECMAScript type's name.
//
pub fn type_value_name(value: Value) []const u8 {
    if (value == undefined_value) return "Undefined";
    if (value == null_value) return "Null";
    if (value_module.is_boolean(value)) return "Boolean";
    if (value_module.is_string(value)) return "String";
    if (value_module.is_symbol(value)) return "Symbol";
    if (value_module.is_number(value)) return "Number";
    if (value_module.is_bigint(value)) return "BigInt";
    return "Object";
}

//
// webidl.converters.DOMString, without [LegacyNullToEmptyString]: a symbol throws, anything
// else is String(V).
//
pub fn dom_string(rt: *Runtime, value: Value, prefix: []const u8, argument: []const u8) Thrown!Value {
    if (value_module.is_symbol(value)) {
        var message: MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        add(rt, &message, argument);
        add(rt, &message, " is a symbol, which cannot be converted to a DOMString.");
        return exception(rt, prefix, &message);
    }
    return conversions.to_string(rt, value);
}

//
// webidl.converters.ByteString: String(V), refusing a code unit above 255 with undici's
// message.
//
pub fn byte_string(rt: *Runtime, value: Value, prefix: []const u8, argument: []const u8) Thrown!Value {
    if (value_module.is_symbol(value)) {
        var message: MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        add(rt, &message, argument);
        add(rt, &message, " is a symbol, which cannot be converted to a ByteString.");
        return exception(rt, prefix, &message);
    }
    const text = try conversions.to_string(rt, value);
    const units = string.units_of(rt, text);
    const length = string.units_length(units);
    var index: usize = 0;
    while (index < length) : (index += 1) {
        const unit = string.unit_at(units, index);
        if (unit > 255) {
            var message: MessageText = .empty;
            defer message.deinit(runtime_state.system_allocator(rt));
            add(rt, &message, "Cannot convert argument to a ByteString because the character at index ");
            try add_number(rt, &message, @floatFromInt(index));
            add(rt, &message, " has a value of ");
            try add_number(rt, &message, @floatFromInt(unit));
            add(rt, &message, " which is greater than 255.");
            return errors.throw_built(rt, .type_error, &message);
        }
    }
    return text;
}

//
// webidl.converters.USVString: `${value}`.toWellFormed().
//
pub fn usv_string(rt: *Runtime, value: Value) Thrown!Value {
    var text = value;
    if (!value_module.is_string(value)) {
        if (value_module.is_symbol(value)) {
            return errors.throw_type_error(rt, "Cannot convert a Symbol value to a string");
        }
        text = try conversions.to_string(rt, value);
    }
    return node_shared.call_method(rt, text, "toWellFormed", &.{});
}

//
// A converter of one element of a sequence or record: the value, the prefix and the
// argument's name.
//
pub const Converter = *const fn (rt: *Runtime, value: Value, prefix: []const u8, argument: []const u8) Thrown!Value;

//
// webidl.sequenceConverter(converter): reads an iterable into an array, converting each
// element. The method, when given, is the iterator method undici passes as Iterable.
//
pub fn sequence(
    rt: *Runtime,
    value: Value,
    prefix: []const u8,
    argument: []const u8,
    method: ?Value,
    converter: Converter,
) Thrown!Value {
    if (!value_module.is_object(value)) {
        var message: MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        add(rt, &message, argument);
        add(rt, &message, " (");
        try add_stringified(rt, &message, value);
        add(rt, &message, ") is not iterable.");
        return exception(rt, prefix, &message);
    }
    var iterator = undefined_value;
    if (method) |given| {
        iterator = try function.call(rt, given, value, &.{});
    } else {
        const key = runtime_state.well_known_symbol(rt, .iterator);
        const found = try object.get_property(rt, value, key);
        if (found != undefined_value and found != null_value) {
            iterator = try function.call(rt, found, value, &.{});
        }
    }
    var next = undefined_value;
    if (value_module.is_object(iterator)) {
        next = try node_shared.property(rt, iterator, "next");
    } else if (iterator != undefined_value and iterator != null_value) {
        next = try node_shared.property(rt, iterator, "next");
    }
    if (iterator == undefined_value or !node_shared.is_function_value(rt, next)) {
        var message: MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        add(rt, &message, argument);
        add(rt, &message, " is not iterable.");
        return exception(rt, prefix, &message);
    }
    const result = node_shared.make_array(rt);
    var index: u64 = 0;
    const gpa = runtime_state.system_allocator(rt);
    while (true) {
        const step = try function.call(rt, next, iterator, &.{});
        const done = try node_shared.property(rt, step, "done");
        const item = try node_shared.property(rt, step, "value");
        if (conversions.to_boolean(done)) {
            break;
        }
        var name: MessageText = .empty;
        defer name.deinit(gpa);
        add(rt, &name, argument);
        add(rt, &name, "[");
        try add_number(rt, &name, @floatFromInt(index));
        add(rt, &name, "]");
        index += 1;
        _ = try node_shared.array_push(rt, result, try converter(rt, item, prefix, name.items));
    }
    return result;
}

//
// webidl.recordConverter(keyConverter, valueConverter) for record<ByteString, ByteString>,
// for an object that is not a proxy: every own string and symbol key, each converted, into
// a plain object.
//
pub fn record(
    rt: *Runtime,
    state: Value,
    value: Value,
    prefix: []const u8,
    argument: []const u8,
    key_converter: Converter,
    value_converter: Converter,
) Thrown!Value {
    if (!value_module.is_object(value)) {
        var message: MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        add(rt, &message, argument);
        add(rt, &message, " (\"");
        add(rt, &message, type_value_name(value));
        add(rt, &message, "\") is not an Object.");
        return exception(rt, prefix, &message);
    }
    const result = object.create_plain_object(rt);
    const gpa = runtime_state.system_allocator(rt);
    const reflect = try node_shared.read_global(rt, "Reflect");
    const types = try node_utilities_types(rt, state);
    const is_proxy = try node_shared.call_method(rt, types, "isProxy", &.{value});
    const keys = try node_shared.call_method(rt, reflect, "ownKeys", &.{value});
    const count = try node_shared.array_length(rt, keys);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const key = try node_shared.array_at(rt, keys, index);
        if (conversions.to_boolean(is_proxy)) {
            const descriptor = try node_shared.call_method(rt, reflect, "getOwnPropertyDescriptor", &.{ value, key });
            if (!value_module.is_object(descriptor) or
                !conversions.to_boolean(try node_shared.property(rt, descriptor, "enumerable")))
            {
                continue;
            }
            const typed_key = try key_converter(rt, key, prefix, argument);
            const typed_value = try value_converter(rt, try object.get_property(rt, value, key), prefix, argument);
            try object.set_property(rt, result, try conversions.to_property_key(rt, typed_key), typed_value);
            continue;
        }
        var key_name: MessageText = .empty;
        defer key_name.deinit(gpa);
        try add_stringified(rt, &key_name, key);
        var key_argument: MessageText = .empty;
        defer key_argument.deinit(gpa);
        add(rt, &key_argument, "Key ");
        add(rt, &key_argument, key_name.items);
        add(rt, &key_argument, " in ");
        add(rt, &key_argument, argument);
        const typed_key = try key_converter(rt, key, prefix, key_argument.items);
        var value_argument: MessageText = .empty;
        defer value_argument.deinit(gpa);
        add(rt, &value_argument, argument);
        add(rt, &value_argument, "[");
        add(rt, &value_argument, key_name.items);
        add(rt, &value_argument, "]");
        const typed_value = try value_converter(rt, try object.get_property(rt, value, key), prefix, value_argument.items);
        try object.set_property(rt, result, try conversions.to_property_key(rt, typed_key), typed_value);
    }
    return result;
}

//
// node:util's types, kept in the module's state, which the record converter asks whether an object is a proxy.
//
pub fn node_utilities_types(rt: *Runtime, state: Value) Thrown!Value {
    return node_shared.state_get(rt, state, "types");
}

//
// The ByteString converter as a Converter.
//
pub fn byte_string_converter(rt: *Runtime, value: Value, prefix: []const u8, argument: []const u8) Thrown!Value {
    return byte_string(rt, value, prefix, argument);
}

//
// sequence<ByteString> as a Converter.
//
pub fn byte_string_sequence(rt: *Runtime, value: Value, prefix: []const u8, argument: []const u8) Thrown!Value {
    return sequence(rt, value, prefix, argument, null, byte_string_converter);
}

//
// webidl.interfaceConverter's failure: `Expected argument ("V") to be an instance of Name.`
//
pub fn throw_not_instance(
    rt: *Runtime,
    value: Value,
    prefix: []const u8,
    argument: []const u8,
    name: []const u8,
) Thrown {
    var message: MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    add(rt, &message, "Expected ");
    add(rt, &message, argument);
    add(rt, &message, " (\"");
    try add_stringified(rt, &message, value);
    add(rt, &message, "\") to be an instance of ");
    add(rt, &message, name);
    add(rt, &message, ".");
    return exception(rt, prefix, &message);
}

//
// The start of webidl.dictionaryConverter: refuses a value that is neither null, undefined
// nor an object.
//
pub fn check_dictionary(rt: *Runtime, value: Value, prefix: []const u8) Thrown!void {
    if (value == undefined_value or value == null_value or value_module.is_object(value)) {
        return;
    }
    var message: MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    add(rt, &message, "Expected ");
    add_string(rt, &message, try conversions.to_string(rt, value));
    add(rt, &message, " to be one of: Null, Undefined, Object.");
    return exception(rt, prefix, &message);
}

//
// Reads a dictionary member, undefined when the dictionary is null or undefined.
//
pub fn member(rt: *Runtime, dictionary: Value, key: []const u8) Thrown!Value {
    if (dictionary == undefined_value or dictionary == null_value) {
        return undefined_value;
    }
    return node_shared.property(rt, dictionary, key);
}

//
// A dictionary member's allowedValues check: "x is not an accepted type. Expected one of a, b."
//
pub fn check_allowed(rt: *Runtime, value: Value, prefix: []const u8, allowed: []const []const u8) Thrown!void {
    assert(value_module.is_string(value));
    for (allowed) |name| {
        if (string.equals_latin1(rt, value, name)) {
            return;
        }
    }
    var message: MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    add_string(rt, &message, value);
    add(rt, &message, " is not an accepted type. Expected one of ");
    for (allowed, 0..) |name, position| {
        if (position > 0) {
            add(rt, &message, ", ");
        }
        add(rt, &message, name);
    }
    add(rt, &message, ".");
    return exception(rt, prefix, &message);
}

//
// Returns whether a string's code units are all at or below 255 and holds the given unit.
//
pub fn string_contains_unit(rt: *Runtime, text: Value, unit: u16) bool {
    const units = string.units_of(rt, text);
    const length = string.units_length(units);
    var index: usize = 0;
    while (index < length) : (index += 1) {
        if (string.unit_at(units, index) == unit) {
            return true;
        }
    }
    return false;
}

//
// webidl.util.ConvertToInt without [EnforceRange] or [Clamp], as the unsigned short,
// unsigned long and long long converters use it: NaN, zero and the infinities give 0,
// anything else its integer part modulo 2^bits, made negative above the signed range.
//
pub fn convert_to_int(rt: *Runtime, value: Value, bits: u7, signed: bool) Thrown!f64 {
    var x = try conversions.to_number(rt, value);
    if (x == 0) x = 0;
    if (std.math.isNan(x) or x == 0 or std.math.isInf(x)) {
        return 0;
    }
    x = if (x < 0) -@floor(@abs(x)) else @floor(@abs(x));
    const modulus = std.math.pow(f64, 2, @floatFromInt(bits));
    x = @rem(x, modulus);
    if (signed and x >= std.math.pow(f64, 2, @floatFromInt(bits - 1))) {
        return x - modulus;
    }
    return x;
}

//
// webidl.converters['unsigned short'].
//
pub fn unsigned_short(rt: *Runtime, value: Value) Thrown!f64 {
    return convert_to_int(rt, value, 16, false);
}
