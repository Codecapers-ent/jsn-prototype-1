//
// undici's lib/web/fetch/formdata.js, as node v26.15.0 bundles it: the FormData class.
// An instance keeps undici's #state, its list of { name, value } entries, and #boundary in
// a WeakMap only this file reaches, and its iterator comes from the iterator mixin in
// node-fetch-headers.zig. A Blob value becomes a File named "blob", or the filename
// given, as makeEntry makes it. docs/fetch.md explains the design.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const node_crypto = @import("node-crypto.zig");
const node_fetch_headers = @import("node-fetch-headers.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const symbol_builtins = @import("symbol.zig");
const value_module = @import("../value.zig");
const webidl = @import("node-webidl.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const attribute = @import("../property-table.zig").attribute;
const undefined_value = value_module.undefined_value;
const null_value = value_module.null_value;
const true_value = value_module.true_value;
const false_value = value_module.false_value;

//
// Defines the FormData class, stores it in the state with the functions the iterator
// mixin and the body code read, and returns it.
//
pub fn create_form_data_class(rt: *Runtime, state: Value) Thrown!Value {
    node_shared.state_set(rt, state, "formData", try node_shared.make_weak_map(rt));
    const prototype = object.create_plain_object(rt);
    const class = node_shared.create_class(rt, construct_form_data, "FormData", 0, prototype, 0, state);
    node_shared.state_set(rt, state, "FormData", class);
    node_shared.define_kept_method(rt, prototype, "append", form_data_append, 2, state, true, @src());
    node_shared.define_kept_method(rt, prototype, "delete", form_data_delete, 1, state, true, @src());
    node_shared.define_kept_method(rt, prototype, "get", form_data_get, 1, state, true, @src());
    node_shared.define_kept_method(rt, prototype, "getAll", form_data_get_all, 1, state, true, @src());
    node_shared.define_kept_method(rt, prototype, "has", form_data_has, 1, state, true, @src());
    node_shared.define_kept_method(rt, prototype, "set", form_data_set, 2, state, true, @src());
    const custom_key = symbol_builtins.registered_symbol(rt, string.string_from_latin1(rt, "nodejs.util.inspect.custom"));
    const custom = define.create_function(rt, form_data_inspect, define.symbol_function_name(rt, custom_key, ""), 2);
    define.slots_of(custom)[0] = state;
    object.define_property_with_attributes(rt, prototype, custom_key, custom, attribute.writable | attribute.configurable);
    node_shared.state_set(rt, state, "formDataEntries", node_shared.make_plain_function(rt, entries_for_iterator, "formDataEntries", 1, state));
    node_shared.state_set(rt, state, "formDataBrandCheck", node_shared.make_plain_function(rt, brand_check_body, "formDataBrandCheck", 1, state));
    try node_fetch_headers.iterator_mixin(rt, state, "FormData", prototype, .form_data);
    define.define_string_tag(rt, prototype, "FormData");
    return class;
}

//
// The record of a FormData instance, { state, boundary }, or undefined for anything else.
//
pub fn record_of(rt: *Runtime, state: Value, target: Value) Thrown!Value {
    if (!value_module.is_object(target)) {
        return undefined_value;
    }
    return node_shared.call_weak_map(rt, try node_shared.state_get(rt, state, "formData"), "get", &.{target});
}

//
// webidl.is.FormData.
//
pub fn is_form_data(rt: *Runtime, state: Value, target: Value) Thrown!bool {
    return value_module.is_object(try record_of(rt, state, target));
}

//
// webidl.brandCheck(this, webidl.is.FormData), returning the record.
//
pub fn brand_check(rt: *Runtime, state: Value, target: Value) Thrown!Value {
    const held = try record_of(rt, state, target);
    if (!value_module.is_object(held)) {
        return webidl.throw_illegal_invocation(rt);
    }
    return held;
}

//
// The brand check as a function the iterator mixin calls.
//
pub fn brand_check_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = try brand_check(rt, node_shared.state_of(call), argument(call, 0));
    return undefined_value;
}

//
// getFormDataState.
//
pub fn get_state(rt: *Runtime, state: Value, form_data: Value) Thrown!Value {
    return node_shared.property(rt, try brand_check(rt, state, form_data), "state");
}

//
// setFormDataState.
//
pub fn set_state(rt: *Runtime, state: Value, form_data: Value, entries: Value) Thrown!void {
    try node_shared.set_property(rt, try brand_check(rt, state, form_data), "state", entries);
}

//
// getFormDataBoundary: made once, "----formdata-undici-0" and crypto.randomInt(1e11)
// padded to eleven digits.
//
pub fn get_boundary(rt: *Runtime, state: Value, form_data: Value) Thrown!Value {
    const held = try brand_check(rt, state, form_data);
    const boundary = try node_shared.property(rt, held, "boundary");
    if (boundary != null_value and boundary != undefined_value) {
        return boundary;
    }
    const number = node_crypto.random_below(rt, 100_000_000_000);
    var buffer: [64]u8 = undefined;
    const made = std.fmt.bufPrint(&buffer, "----formdata-undici-0{d:0>11}", .{number}) catch unreachable;
    const value = node_shared.text_value(rt, made);
    try node_shared.set_property(rt, held, "boundary", value);
    return value;
}

//
// The entries as [name, value] pairs, the iterator mixin's view of getFormDataState with
// keyIndex 'name' and valueIndex 'value'.
//
pub fn entries_for_iterator(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const entries = try get_state(rt, state, argument(call, 0));
    const result = node_shared.make_array(rt);
    const count = try node_shared.array_length(rt, entries);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const entry = try node_shared.array_at(rt, entries, index);
        _ = try node_shared.array_push(rt, result, try node_fetch_headers.pair_of(rt, try node_shared.property(rt, entry, "name"), try node_shared.property(rt, entry, "value")));
    }
    return result;
}

//
// new FormData(form): any argument but undefined throws, as undici has no form element.
//
pub fn construct_form_data(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try node_shared.require_new(rt, call, "FormData");
    const class = try node_shared.state_get(rt, state, "FormData");
    const prototype = try node_shared.prototype_from_new_target(rt, call, try node_shared.property(rt, class, "prototype"));
    const instance = object.create_object(rt, prototype);
    try node_fetch_headers.mark_uncloneable(rt, instance);
    const held = object.create_plain_object(rt);
    try node_shared.set_property(rt, held, "state", node_shared.make_array(rt));
    try node_shared.set_property(rt, held, "boundary", null_value);
    _ = try node_shared.call_weak_map(rt, try node_shared.state_get(rt, state, "formData"), "set", &.{ instance, held });
    if (argument(call, 0) != undefined_value) {
        return webidl.conversion_failed(rt, "FormData constructor", "Argument 1", &.{"undefined"});
    }
    return instance;
}

//
// webidl.is.Blob and webidl.is.File: Blob[Symbol.hasInstance] and File's.
//
pub fn is_instance(rt: *Runtime, state: Value, class_name: []const u8, value: Value) Thrown!bool {
    const class = try node_shared.state_get(rt, state, class_name);
    const has_instance = try node_shared.property(rt, try node_shared.read_global(rt, "Function"), "prototype");
    const method = try object.get_property(rt, has_instance, runtime_state.well_known_symbol(rt, .has_instance));
    return conversions.to_boolean(try function.call(rt, method, class, &.{value}));
}

//
// The value argument of append and set: a Blob when there are three arguments or the value
// is a Blob, a USVString otherwise, and the filename as a USVString when given.
//
pub fn convert_value(rt: *Runtime, state: Value, call: *const NativeCall, prefix: []const u8) Thrown!struct { value: Value, filename: Value } {
    var value = argument(call, 1);
    var filename = argument(call, 2);
    if (call.arguments.len == 3 or try is_instance(rt, state, "Blob", value)) {
        if (!try is_instance(rt, state, "Blob", value)) {
            return webidl.throw_not_instance(rt, value, prefix, "value", "Blob");
        }
        if (filename != undefined_value) {
            filename = try webidl.usv_string(rt, filename);
        }
    } else {
        value = try webidl.usv_string(rt, value);
    }
    return .{ .value = value, .filename = filename };
}

//
// makeEntry: a string as it is; a Blob that is not a File as a File named "blob" with its
// type; and, with a filename, a new File of that name keeping the type and lastModified.
//
pub fn make_entry(rt: *Runtime, state: Value, name: Value, given: Value, filename: Value) Thrown!Value {
    var value = given;
    if (!value_module.is_string(value)) {
        const file_class = try node_shared.state_get(rt, state, "File");
        if (!try is_instance(rt, state, "File", value)) {
            const parts = node_shared.make_array(rt);
            _ = try node_shared.array_push(rt, parts, value);
            const options = object.create_plain_object(rt);
            try node_shared.set_property(rt, options, "type", try node_shared.property(rt, value, "type"));
            value = try function.construct(rt, file_class, &.{ parts, node_shared.text_value(rt, "blob"), options }, file_class);
        }
        if (filename != undefined_value) {
            const options = object.create_plain_object(rt);
            try node_shared.set_property(rt, options, "type", try node_shared.property(rt, value, "type"));
            try node_shared.set_property(rt, options, "lastModified", try node_shared.property(rt, value, "lastModified"));
            const parts = node_shared.make_array(rt);
            _ = try node_shared.array_push(rt, parts, value);
            value = try function.construct(rt, file_class, &.{ parts, filename, options }, file_class);
        }
    }
    const entry = object.create_plain_object(rt);
    try node_shared.set_property(rt, entry, "name", name);
    try node_shared.set_property(rt, entry, "value", value);
    return entry;
}

//
// The index of the first entry with the name, or null.
//
pub fn find_index(rt: *Runtime, entries: Value, name: Value) Thrown!?u64 {
    const count = try node_shared.array_length(rt, entries);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const entry = try node_shared.array_at(rt, entries, index);
        if (string.equals(rt, try node_shared.property(rt, entry, "name"), name)) {
            return index;
        }
    }
    return null;
}

//
// FormData.prototype.append.
//
pub fn form_data_append(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try brand_check(rt, state, call.this);
    try webidl.argument_length_check(rt, call.arguments.len, 2, "FormData.append");
    const name = try webidl.usv_string(rt, argument(call, 0));
    const converted = try convert_value(rt, state, call, "FormData.append");
    const entry = try make_entry(rt, state, name, converted.value, converted.filename);
    _ = try node_shared.array_push(rt, try node_shared.property(rt, held, "state"), entry);
    return undefined_value;
}

//
// FormData.prototype.delete: keeps the entries with another name.
//
pub fn form_data_delete(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try brand_check(rt, state, call.this);
    try webidl.argument_length_check(rt, call.arguments.len, 1, "FormData.delete");
    const name = try webidl.usv_string(rt, argument(call, 0));
    const entries = try node_shared.property(rt, held, "state");
    const kept = node_shared.make_array(rt);
    const count = try node_shared.array_length(rt, entries);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const entry = try node_shared.array_at(rt, entries, index);
        if (!string.equals(rt, try node_shared.property(rt, entry, "name"), name)) {
            _ = try node_shared.array_push(rt, kept, entry);
        }
    }
    try node_shared.set_property(rt, held, "state", kept);
    return undefined_value;
}

//
// FormData.prototype.get: the first value with the name, or null.
//
pub fn form_data_get(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try brand_check(rt, state, call.this);
    try webidl.argument_length_check(rt, call.arguments.len, 1, "FormData.get");
    const name = try webidl.usv_string(rt, argument(call, 0));
    const entries = try node_shared.property(rt, held, "state");
    const found = try find_index(rt, entries, name) orelse return null_value;
    return node_shared.property(rt, try node_shared.array_at(rt, entries, found), "value");
}

//
// FormData.prototype.getAll: every value with the name.
//
pub fn form_data_get_all(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try brand_check(rt, state, call.this);
    try webidl.argument_length_check(rt, call.arguments.len, 1, "FormData.getAll");
    const name = try webidl.usv_string(rt, argument(call, 0));
    const entries = try node_shared.property(rt, held, "state");
    const result = node_shared.make_array(rt);
    const count = try node_shared.array_length(rt, entries);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const entry = try node_shared.array_at(rt, entries, index);
        if (string.equals(rt, try node_shared.property(rt, entry, "name"), name)) {
            _ = try node_shared.array_push(rt, result, try node_shared.property(rt, entry, "value"));
        }
    }
    return result;
}

//
// FormData.prototype.has.
//
pub fn form_data_has(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try brand_check(rt, state, call.this);
    try webidl.argument_length_check(rt, call.arguments.len, 1, "FormData.has");
    const name = try webidl.usv_string(rt, argument(call, 0));
    const found = try find_index(rt, try node_shared.property(rt, held, "state"), name);
    return if (found != null) true_value else false_value;
}

//
// FormData.prototype.set: replaces the first entry with the name and drops the others, or
// appends.
//
pub fn form_data_set(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try brand_check(rt, state, call.this);
    try webidl.argument_length_check(rt, call.arguments.len, 2, "FormData.set");
    const name = try webidl.usv_string(rt, argument(call, 0));
    const converted = try convert_value(rt, state, call, "FormData.set");
    const entry = try make_entry(rt, state, name, converted.value, converted.filename);
    const entries = try node_shared.property(rt, held, "state");
    const found = try find_index(rt, entries, name) orelse {
        _ = try node_shared.array_push(rt, entries, entry);
        return undefined_value;
    };
    const replaced = node_shared.make_array(rt);
    const count = try node_shared.array_length(rt, entries);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const current = try node_shared.array_at(rt, entries, index);
        if (index < found) {
            _ = try node_shared.array_push(rt, replaced, current);
        } else if (index == found) {
            _ = try node_shared.array_push(rt, replaced, entry);
        } else if (!string.equals(rt, try node_shared.property(rt, current, "name"), name)) {
            _ = try node_shared.array_push(rt, replaced, current);
        }
    }
    try node_shared.set_property(rt, held, "state", replaced);
    return undefined_value;
}

//
// FormData.prototype[util.inspect.custom]: the entries grouped by name, one value or an
// array of them, formatted with colors on unless the options say otherwise, after the
// null-prototype marker formatWithOptions writes.
//
pub fn form_data_inspect(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try brand_check(rt, state, call.this);
    const entries = try node_shared.property(rt, held, "state");
    const object_constructor = try node_shared.read_global(rt, "Object");
    const by_name = node_shared.make_plain_function(rt, entry_name, "", 1, state);
    const grouped = try node_shared.call_method(rt, object_constructor, "groupBy", &.{ entries, by_name });
    const pairs = try node_shared.call_method(rt, object_constructor, "entries", &.{grouped});
    const count = try node_shared.array_length(rt, pairs);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const pair = try node_shared.array_at(rt, pairs, index);
        const key = try node_shared.array_at(rt, pair, 0);
        const group = try node_shared.array_at(rt, pair, 1);
        const group_length = try node_shared.array_length(rt, group);
        var replacement: Value = undefined;
        if (group_length == 1) {
            replacement = try node_shared.property(rt, try node_shared.array_at(rt, group, 0), "value");
        } else {
            replacement = node_shared.make_array(rt);
            var position: u64 = 0;
            while (position < group_length) : (position += 1) {
                _ = try node_shared.array_push(rt, replacement, try node_shared.property(rt, try node_shared.array_at(rt, group, position), "value"));
            }
        }
        try object.set_property(rt, grouped, try conversions.to_property_key(rt, key), replacement);
    }
    const options = argument(call, 1);
    const depth = try node_shared.property(rt, options, "depth");
    if (depth == undefined_value or depth == null_value) {
        try node_shared.set_property(rt, options, "depth", argument(call, 0));
    }
    const colors = try node_shared.property(rt, options, "colors");
    if (colors == undefined_value or colors == null_value) {
        try node_shared.set_property(rt, options, "colors", true_value);
    }
    const format = try node_shared.state_get(rt, state, "formatWithOptions");
    const output = try function.call(rt, format, undefined_value, &.{ options, grouped });
    const bracket = try node_shared.call_method(rt, output, "indexOf", &.{node_shared.text_value(rt, "]")});
    const start = value_module.to_number_unchecked(bracket) + 2;
    const rest = try node_shared.call_method(rt, output, "slice", &.{value_module.from_number(start)});
    return string.concat(rt, node_shared.text_value(rt, "FormData "), rest);
}

//
// ({ name }) => name, for Object.groupBy.
//
pub fn entry_name(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return node_shared.property(rt, argument(call, 0), "name");
}

test {
    _ = @import("node-fetch-formdata.test.zig");
}
