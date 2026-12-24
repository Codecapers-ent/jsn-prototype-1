//
// The parts of node's lib/internal/webidl.js (v26.15.0) that jsn's built-in modules call:
// codedTypeError, makeException, type, toString, converters.DOMString,
// sequenceElementContext, createSequenceConverter and createInterfaceConverter, each
// translated from node's JavaScript in its order and with its messages. undici keeps its own webidl, which
// node-webidl.zig translates; this file is node's.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");

const function = @import("../function.zig");
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const attribute = property_table.attribute;

//
// The ConversionOptions node's converters take: the prefix and context of the message and
// the error code, each optional, as `options.prefix`, `options.context` and `options.code`
// read them. A null field is one the options leave out.
//
pub const ConversionOptions = struct {
    //
    // options.prefix, put before the message with ": " when given.
    //
    prefix: ?[]const u8 = null,

    //
    // options.context, the name of what was converted, "Value" when left out.
    //
    context: ?[]const u8 = null,

    //
    // options.code, the error's code, ERR_INVALID_ARG_TYPE when left out.
    //
    code: ?[]const u8 = null,
};

//
// codedTypeError(message, code): a TypeError with `message` and an own `code` property
// set with setOwnProperty, writable, enumerable and configurable.
//
pub fn coded_type_error(rt: *Runtime, message: Value, code: []const u8) Thrown!Value {
    const type_error = runtime_state.intrinsic(rt, .type_error_constructor);
    const made = try @import("../function.zig").construct(rt, type_error, &.{message}, type_error);
    object.define_property_with_attributes(rt, made, define.key_of(rt, "code"), node_shared.text_value(rt, code), attribute.default_data);
    return made;
}

//
// makeException(message, options): the coded TypeError a converter throws, its message
// `${prefix}${context}${message}`, where prefix is options.prefix and ": " when given and
// context is options.context, or "Value", and a space, or nothing when context is empty.
//
pub fn make_exception(rt: *Runtime, message: []const u8, options: ConversionOptions) Thrown!Value {
    var text: errors.MessageText = .empty;
    defer text.deinit(runtime_state.system_allocator(rt));
    if (options.prefix) |prefix| {
        if (prefix.len > 0) {
            errors.append_text(rt, &text, prefix);
            errors.append_text(rt, &text, ": ");
        }
    }
    const context = options.context orelse "Value";
    if (context.len > 0) {
        errors.append_text(rt, &text, context);
        errors.append_text(rt, &text, " ");
    }
    errors.append_text(rt, &text, message);
    const joined = string.string_from_latin1(rt, text.items);
    const code = if (options.code) |given| (if (given.len > 0) given else "ERR_INVALID_ARG_TYPE") else "ERR_INVALID_ARG_TYPE";
    return coded_type_error(rt, joined, code);
}

//
// toString(V, options): throws makeException for a Symbol, as ECMA-262's ToString does,
// and otherwise String(V), which for every other value is ToString(V).
//
pub fn to_string(rt: *Runtime, value: Value, options: ConversionOptions) Thrown!Value {
    if (value_module.is_symbol(value)) {
        const made = try make_exception(rt, "is a Symbol and cannot be converted to a string.", options);
        return runtime_state.throw_value(rt, made);
    }
    return conversions.to_string(rt, value);
}

//
// converters.DOMString(V, options): toString(V, options), since the core converter has no
// [LegacyNullToEmptyString].
//
pub fn dom_string(rt: *Runtime, value: Value, options: ConversionOptions) Thrown!Value {
    return to_string(rt, value, options);
}

//
// type(V) == 'Object': whether V is an object, functions included, as ECMA-262 6.1 names it.
//
pub fn is_object_type(value: Value) bool {
    return value_module.is_object(value);
}

//
// sequenceElementContext(index, options): `${options.context ?? 'Value'}[${index}]`, written
// into `buffer`.
//
pub fn sequence_element_context(buffer: []u8, index: usize, options: ConversionOptions) []const u8 {
    return std.fmt.bufPrint(buffer, "{s}[{d}]", .{ options.context orelse "Value", index }) catch unreachable;
}

//
// The function createSequenceConverter(converter) returns, called on V: requires an object
// with a callable Symbol.iterator, steps the iterator it returns with its next method,
// requiring an object for each result, and converts each value with `convert` under the
// options with the element's context, as makeOptions and sequenceElementContext give it.
// `context` is passed to `convert` untouched, as the converter's closure.
//
pub fn sequence(
    rt: *Runtime,
    value: Value,
    options: ConversionOptions,
    context: anytype,
    comptime convert: fn (*Runtime, @TypeOf(context), Value, ConversionOptions) Thrown!Value,
) Thrown!Value {
    if (!is_object_type(value)) {
        return runtime_state.throw_value(rt, try make_exception(rt, "cannot be converted to sequence.", options));
    }
    const method = try object.get_property(rt, value, runtime_state.well_known_symbol(rt, .iterator));
    if (!node_shared.is_function_value(rt, method)) {
        return runtime_state.throw_value(rt, try make_exception(rt, "cannot be converted to sequence.", options));
    }
    const iterator = try function.call(rt, method, value, &.{});
    if (!is_object_type(iterator)) {
        return runtime_state.throw_value(rt, try make_exception(rt, "cannot be converted to sequence.", options));
    }
    const next_method = try node_shared.property(rt, iterator, "next");
    if (!node_shared.is_function_value(rt, next_method)) {
        return runtime_state.throw_value(rt, try make_exception(rt, "cannot be converted to sequence.", options));
    }
    const result = node_shared.make_array(rt);
    var index: usize = 0;
    while (true) : (index += 1) {
        const next = try function.call(rt, next_method, iterator, &.{});
        if (!is_object_type(next)) {
            return runtime_state.throw_value(rt, try make_exception(rt, "cannot be converted to sequence.", options));
        }
        if (conversions.to_boolean(try node_shared.property(rt, next, "done"))) {
            break;
        }
        var buffer: [128]u8 = undefined;
        const element_options: ConversionOptions = .{
            .prefix = options.prefix,
            .context = sequence_element_context(&buffer, index, options),
            .code = options.code,
        };
        const converted = try convert(rt, context, try node_shared.property(rt, next, "value"), element_options);
        _ = try node_shared.array_push(rt, result, converted);
    }
    return result;
}

//
// The converter createInterfaceConverter(name, brandCheck) returns: V when `implements`,
// the brand check's answer, is true, and otherwise makeException(`is not of type ${name}.`).
//
pub fn interface(rt: *Runtime, value: Value, implements: bool, name: []const u8, options: ConversionOptions) Thrown!Value {
    if (implements) {
        return value;
    }
    var buffer: [128]u8 = undefined;
    const message = std.fmt.bufPrint(&buffer, "is not of type {s}.", .{name}) catch unreachable;
    return runtime_state.throw_value(rt, try make_exception(rt, message, options));
}

test {
    _ = @import("node-internal-webidl.test.zig");
}
