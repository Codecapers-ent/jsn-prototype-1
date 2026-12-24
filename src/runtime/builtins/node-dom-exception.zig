//
// node:internal/globals/dom-exception, node v26.15.0's lib/internal/per_context/domexception.js
// translated to Zig: DOMException, a class with no `extends` whose constructor makes an Error
// and gives it new.target's prototype, its name, message and code getters, the legacy code
// constants, and QuotaExceededError, which extends it. Each function keeps node's branches,
// conversions and errors in node's order.
//
// How the JavaScript maps here:
//
// - internalsMap, nameToCodeMap and disusedNamesSet live in the module state, which the
//   constructors and getters hold in their first slot. QuotaExceededError's #quota and
//   #requested are one WeakMap entry per instance in the state, which the getters ask as
//   `#quota in this` asks.
// - Primordials (Error, ObjectSetPrototypeOf, ObjectDefineProperty and the rest) are the
//   intrinsics called directly.
//
// Departure: the [messaging_clone_symbol] and [messaging_deserialize_symbol] methods and
// `self[transfer_mode_private_symbol] = kCloneable` are left out until node-clone.zig
// translates node's host object serialization (src/node_messaging.cc), which is what reads
// them; docs/faithful-port-audit.md lists it.
//
// node-modules.zig evaluates the module by calling evaluate_dom_exception. docs/node-modules.md
// explains how native modules work.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const operators = @import("../operators.zig");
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
const null_value = value_module.null_value;

//
// One entry of the table the module's loop reads: the error name, its constant's name and
// its legacy code.
//
pub const LegacyCode = struct {
    name: []const u8,
    code_name: []const u8,
    value: u32,
};

//
// The table of names, constants and codes, in node's order.
//
pub const legacy_codes = [_]LegacyCode{
    .{ .name = "IndexSizeError", .code_name = "INDEX_SIZE_ERR", .value = 1 },
    .{ .name = "DOMStringSizeError", .code_name = "DOMSTRING_SIZE_ERR", .value = 2 },
    .{ .name = "HierarchyRequestError", .code_name = "HIERARCHY_REQUEST_ERR", .value = 3 },
    .{ .name = "WrongDocumentError", .code_name = "WRONG_DOCUMENT_ERR", .value = 4 },
    .{ .name = "InvalidCharacterError", .code_name = "INVALID_CHARACTER_ERR", .value = 5 },
    .{ .name = "NoDataAllowedError", .code_name = "NO_DATA_ALLOWED_ERR", .value = 6 },
    .{ .name = "NoModificationAllowedError", .code_name = "NO_MODIFICATION_ALLOWED_ERR", .value = 7 },
    .{ .name = "NotFoundError", .code_name = "NOT_FOUND_ERR", .value = 8 },
    .{ .name = "NotSupportedError", .code_name = "NOT_SUPPORTED_ERR", .value = 9 },
    .{ .name = "InUseAttributeError", .code_name = "INUSE_ATTRIBUTE_ERR", .value = 10 },
    .{ .name = "InvalidStateError", .code_name = "INVALID_STATE_ERR", .value = 11 },
    .{ .name = "SyntaxError", .code_name = "SYNTAX_ERR", .value = 12 },
    .{ .name = "InvalidModificationError", .code_name = "INVALID_MODIFICATION_ERR", .value = 13 },
    .{ .name = "NamespaceError", .code_name = "NAMESPACE_ERR", .value = 14 },
    .{ .name = "InvalidAccessError", .code_name = "INVALID_ACCESS_ERR", .value = 15 },
    .{ .name = "ValidationError", .code_name = "VALIDATION_ERR", .value = 16 },
    .{ .name = "TypeMismatchError", .code_name = "TYPE_MISMATCH_ERR", .value = 17 },
    .{ .name = "SecurityError", .code_name = "SECURITY_ERR", .value = 18 },
    .{ .name = "NetworkError", .code_name = "NETWORK_ERR", .value = 19 },
    .{ .name = "AbortError", .code_name = "ABORT_ERR", .value = 20 },
    .{ .name = "URLMismatchError", .code_name = "URL_MISMATCH_ERR", .value = 21 },
    .{ .name = "QuotaExceededError", .code_name = "QUOTA_EXCEEDED_ERR", .value = 22 },
    .{ .name = "TimeoutError", .code_name = "TIMEOUT_ERR", .value = 23 },
    .{ .name = "InvalidNodeTypeError", .code_name = "INVALID_NODE_TYPE_ERR", .value = 24 },
    .{ .name = "DataCloneError", .code_name = "DATA_CLONE_ERR", .value = 25 },
};

//
// The names removed from the error names table (https://github.com/heycam/webidl/pull/946),
// disusedNamesSet's entries.
//
pub const disused_names = [_][]const u8{ "DOMStringSizeError", "NoDataAllowedError", "ValidationError" };

//
// Defines the DOMException and QuotaExceededError globals, writable, not enumerable and
// configurable, as node's bootstrap exposes them, and exports DOMException as the default
// export and by name, and QuotaExceededError by name.
//
pub fn evaluate_dom_exception(rt: *Runtime, index: u64) Thrown!void {
    const node_modules = @import("node-modules.zig");
    const constructor = try create_dom_exception(rt);
    const quota = try create_quota_exceeded_error(rt, constructor);
    const global = runtime_state.intrinsic(rt, .global_object);
    define.define_value(rt, global, "DOMException", constructor, attribute.writable | attribute.configurable);
    define.define_value(rt, global, "QuotaExceededError", quota, attribute.writable | attribute.configurable);
    try node_modules.set_export(rt, index, "default", constructor);
    try node_modules.set_export(rt, index, "DOMException", constructor);
    try node_modules.set_export(rt, index, "QuotaExceededError", quota);
}

//
// The module from its top to `exports.DOMException = DOMException`: the module state with
// internalsMap, nameToCodeMap and disusedNamesSet; class DOMException, whose constructor's
// own prototype is Function.prototype; its prototype given Error.prototype, the
// Symbol.toStringTag and its getters made enumerable; then each code constant on the
// constructor and the prototype, and nameToCodeMap filled. Returns DOMException.
//
pub fn create_dom_exception(rt: *Runtime) Thrown!Value {
    const state = node_shared.make_state(rt);
    node_shared.state_set(rt, state, "internalsMap", try node_shared.make_weak_map(rt));
    node_shared.state_set(rt, state, "quotaFields", try node_shared.make_weak_map(rt));
    const map_class = runtime_state.intrinsic(rt, .map_constructor);
    node_shared.state_set(rt, state, "nameToCodeMap", try function.construct(rt, map_class, &.{}, map_class));
    const set_class = runtime_state.intrinsic(rt, .set_constructor);
    const disused = try function.construct(rt, set_class, &.{}, set_class);
    for (disused_names) |name| {
        _ = try node_shared.call_method(rt, disused, "add", &.{node_shared.text_value(rt, name)});
    }
    node_shared.state_set(rt, state, "disusedNamesSet", disused);
    // class DOMException { ... }: a prototype from Object.prototype, the constructor from
    // Function.prototype.
    const prototype = object.create_plain_object(rt);
    const constructor = define.create_constructor(rt, dom_exception_constructor, "DOMException", 0, prototype, runtime_state.intrinsic(rt, .function_prototype));
    define.slots_of(constructor)[0] = state;
    node_shared.define_accessor_on(rt, prototype, "name", name_getter, null, state, false);
    node_shared.define_accessor_on(rt, prototype, "message", message_getter, null, state, false);
    node_shared.define_accessor_on(rt, prototype, "code", code_getter, null, state, false);
    // ObjectSetPrototypeOf(DOMExceptionPrototype, ErrorPrototype);
    _ = try object.set_prototype_of(rt, prototype, runtime_state.intrinsic(rt, .error_prototype));
    // ObjectDefineProperties(DOMExceptionPrototype, { [SymbolToStringTag], name, message, code }).
    define.define_string_tag(rt, prototype, "DOMException");
    for ([_][]const u8{ "name", "message", "code" }) |name| {
        try make_enumerable(rt, prototype, name);
    }
    const name_to_code = try node_shared.state_get(rt, state, "nameToCodeMap");
    for (legacy_codes) |entry| {
        const value = value_module.from_number(@floatFromInt(entry.value));
        define.define_value(rt, constructor, entry.code_name, value, attribute.enumerable);
        define.define_value(rt, prototype, entry.code_name, value, attribute.enumerable);
        _ = try node_shared.call_map(rt, name_to_code, "set", &.{ node_shared.text_value(rt, entry.name), value });
    }
    node_shared.state_set(rt, state, "DOMException", constructor);
    return constructor;
}

//
// ObjectDefineProperty(target, name, { __proto__: null, enumerable: true, configurable: true }).
//
pub fn make_enumerable(rt: *Runtime, target: Value, name: []const u8) Thrown!void {
    var descriptor: object.PropertyDescriptor = .{
        .fields = object.descriptor_field.has_enumerable | object.descriptor_field.enumerable |
            object.descriptor_field.has_configurable | object.descriptor_field.configurable,
    };
    const defined = try object.define_own_property(rt, target, define.key_of(rt, name), &descriptor);
    assert(defined);
}

//
// throwInvalidThisError(Base, type): a new Base() given a non-enumerable message `Value of
// "this" must be of ${type}`, a non-enumerable toString method and the code ERR_INVALID_THIS,
// thrown.
//
pub fn throw_invalid_this_error(rt: *Runtime, base: Value, type_name: []const u8) Thrown {
    const err = try function.construct(rt, base, &.{}, base);
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, "Value of \"this\" must be of ");
    errors.append_text(rt, &message, type_name);
    const text = string.string_from_wtf8(rt, message.items);
    const hidden = attribute.writable | attribute.configurable;
    object.define_property_with_attributes(rt, err, define.key_of(rt, "message"), text, hidden);
    const to_string = define.create_function(rt, invalid_this_to_string, node_shared.text_value(rt, "toString"), 0);
    object.define_property_with_attributes(rt, err, define.key_of(rt, "toString"), to_string, hidden);
    try node_shared.set_property(rt, err, "code", node_shared.text_value(rt, "ERR_INVALID_THIS"));
    return runtime_state.throw_value(rt, err);
}

//
// function toString() { return `${this.name} [${key}]: ${this.message}`; }, key being
// 'ERR_INVALID_THIS'.
//
pub fn invalid_this_to_string(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const this = if (made != undefined_value) made else call.this;
    const name = try conversions.to_string(rt, try conversions.get_value_property(rt, this, define.key_of(rt, "name")));
    const message = try conversions.to_string(rt, try conversions.get_value_property(rt, this, define.key_of(rt, "message")));
    const head = try string.concat(rt, name, node_shared.text_value(rt, " [ERR_INVALID_THIS]: "));
    return node_shared.finish_construct(made, try string.concat(rt, head, message));
}

//
// constructor(message = '', options = 'Error'): `const self = new Error()`, given
// new.target.prototype; for an object options, internals of `${message}` and the `${name}`
// read from it, and its cause defined when `'cause' in options`; otherwise internals of
// `${message}` and `${options}`. Returns self, overriding the constructor's own object.
//
pub fn dom_exception_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "DOMException");
    const object_builtins = @import("object.zig");
    const state = node_shared.state_of(call);
    var message = argument(call, 0);
    if (message == undefined_value) {
        message = node_shared.text_value(rt, "");
    }
    var options = argument(call, 1);
    if (options == undefined_value) {
        options = node_shared.text_value(rt, "Error");
    }
    const error_class = runtime_state.intrinsic(rt, .error_constructor);
    const self = try function.construct(rt, error_class, &.{}, error_class);
    const target_prototype = try object.get_property(rt, call.new_target, runtime_state.name_value(rt, .prototype));
    _ = try node_shared.call_primordial(rt, object_builtins.set_prototype_of, runtime_state.intrinsic(rt, .object_constructor), &.{ self, target_prototype });
    const internals = try node_shared.state_get(rt, state, "internalsMap");
    const held = object.create_plain_object(rt);
    if (conversions.to_boolean(options) and value_module.is_object(options) and !object.is_callable(options)) {
        const name = try object.get_property(rt, options, runtime_state.name_value(rt, .name));
        try node_shared.set_property(rt, held, "message", try template_string(rt, message));
        try node_shared.set_property(rt, held, "name", try template_string(rt, name));
        _ = try node_shared.call_weak_map(rt, internals, "set", &.{ self, held });
        const cause_key = runtime_state.name_value(rt, .cause);
        if (try operators.has_property_operator(rt, cause_key, options)) {
            const cause = try object.get_property(rt, options, cause_key);
            object.define_property_with_attributes(rt, self, cause_key, cause, attribute.writable | attribute.configurable);
        }
    } else {
        try node_shared.set_property(rt, held, "message", try template_string(rt, message));
        try node_shared.set_property(rt, held, "name", try template_string(rt, options));
        _ = try node_shared.call_weak_map(rt, internals, "set", &.{ self, held });
    }
    return self;
}

//
// `${value}`: ToString, which throws for a symbol.
//
pub fn template_string(rt: *Runtime, value: Value) Thrown!Value {
    return conversions.to_string(rt, value);
}

//
// internalsMap.get(this), throwing throwInvalidThisError(TypeError, 'DOMException') when it is
// undefined.
//
pub fn internals_of(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    var internals = undefined_value;
    if (value_module.is_object(call.this)) {
        internals = try node_shared.call_weak_map(rt, try node_shared.state_get(rt, state, "internalsMap"), "get", &.{call.this});
    }
    if (internals == undefined_value) {
        return throw_invalid_this_error(rt, runtime_state.intrinsic(rt, .type_error_constructor), "DOMException");
    }
    return internals;
}

//
// get name().
//
pub fn name_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return node_shared.property(rt, try internals_of(rt, call), "name");
}

//
// get message().
//
pub fn message_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return node_shared.property(rt, try internals_of(rt, call), "message");
}

//
// get code(): 0 for a name in disusedNamesSet, otherwise nameToCodeMap's code for the name,
// or 0.
//
pub fn code_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const internals = try internals_of(rt, call);
    const name = try node_shared.property(rt, internals, "name");
    const disused = try node_shared.state_get(rt, state, "disusedNamesSet");
    if (conversions.to_boolean(try node_shared.call_method(rt, disused, "has", &.{name}))) {
        return value_module.from_number(0);
    }
    const code = try node_shared.call_map(rt, try node_shared.state_get(rt, state, "nameToCodeMap"), "get", &.{name});
    if (code == undefined_value) {
        return value_module.from_number(0);
    }
    return code;
}

// ---------------------------------------------------------------------------------------
// QuotaExceededError
// ---------------------------------------------------------------------------------------

//
// class QuotaExceededError extends DOMException, with its quota and requested getters made
// enumerable and its Symbol.toStringTag.
//
pub fn create_quota_exceeded_error(rt: *Runtime, dom_exception: Value) Thrown!Value {
    const state = define.slots_of(dom_exception)[0];
    const parent_prototype = try object.get_property(rt, dom_exception, runtime_state.name_value(rt, .prototype));
    const prototype = object.create_object(rt, parent_prototype);
    const constructor = define.create_constructor(rt, quota_exceeded_error_constructor, "QuotaExceededError", 0, prototype, dom_exception);
    define.slots_of(constructor)[0] = state;
    node_shared.define_accessor_on(rt, prototype, "quota", quota_getter, null, state, false);
    node_shared.define_accessor_on(rt, prototype, "requested", requested_getter, null, state, false);
    define.define_string_tag(rt, prototype, "QuotaExceededError");
    try make_enumerable(rt, prototype, "quota");
    try make_enumerable(rt, prototype, "requested");
    return constructor;
}

//
// constructor(message = '', options = { __proto__: null }): super(message,
// 'QuotaExceededError'); quota and requested each from options when `in` it, converted with
// unary plus, finite and not negative; requested not less than quota when both are given;
// then this.#quota and this.#requested.
//
pub fn quota_exceeded_error_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "QuotaExceededError");
    const state = node_shared.state_of(call);
    var message = argument(call, 0);
    if (message == undefined_value) {
        message = node_shared.text_value(rt, "");
    }
    var options = argument(call, 1);
    if (options == undefined_value) {
        options = object.create_object(rt, null_value);
    }
    const dom_exception = try node_shared.state_get(rt, state, "DOMException");
    const made = try function.construct(rt, dom_exception, &.{ message, node_shared.text_value(rt, "QuotaExceededError") }, call.new_target);
    var quota = null_value;
    var requested = null_value;
    if (!value_module.is_nullish(options)) {
        quota = try read_quota_option(rt, options, "quota");
        requested = try read_quota_option(rt, options, "requested");
    }
    if (quota != null_value and requested != null_value and value_module.to_number_unchecked(requested) < value_module.to_number_unchecked(quota)) {
        return errors.throw_range_error(rt, "options.requested must not be less than options.quota");
    }
    const held = object.create_plain_object(rt);
    try node_shared.set_property(rt, held, "quota", quota);
    try node_shared.set_property(rt, held, "requested", requested);
    _ = try node_shared.call_weak_map(rt, try node_shared.state_get(rt, state, "quotaFields"), "set", &.{ made, held });
    return made;
}

//
// One option of QuotaExceededError's constructor: null unless `name in options`; then
// `+options[name]`, a TypeError when it is not finite and a RangeError when it is negative.
//
pub fn read_quota_option(rt: *Runtime, options: Value, name: []const u8) Thrown!Value {
    const key = define.key_of(rt, name);
    if (!try operators.has_property_operator(rt, key, options)) {
        return null_value;
    }
    const number = try conversions.to_number(rt, try object.get_property(rt, options, key));
    if (!std.math.isFinite(number)) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, "Cannot convert options.");
        errors.append_text(rt, &message, name);
        errors.append_text(rt, &message, " to a double: the value is ");
        errors.append_text(rt, &message, if (std.math.isNan(number)) "NaN" else "Infinity");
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
// The #quota and #requested of `this`, or throwInvalidThisError(TypeError,
// 'QuotaExceededError') when `this` has none.
//
pub fn quota_fields_of(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    if (value_module.is_object(call.this)) {
        const held = try node_shared.call_weak_map(rt, try node_shared.state_get(rt, state, "quotaFields"), "get", &.{call.this});
        if (held != undefined_value) {
            return held;
        }
    }
    return throw_invalid_this_error(rt, runtime_state.intrinsic(rt, .type_error_constructor), "QuotaExceededError");
}

//
// get quota().
//
pub fn quota_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return node_shared.property(rt, try quota_fields_of(rt, call), "quota");
}

//
// get requested().
//
pub fn requested_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return node_shared.property(rt, try quota_fields_of(rt, call), "requested");
}

test {
    _ = @import("node-dom-exception.test.zig");
}
