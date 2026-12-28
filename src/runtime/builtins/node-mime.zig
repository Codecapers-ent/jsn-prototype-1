//
// Implements node:internal/mime in Zig: node's MIMEType and MIMEParams classes, which
// node:util gives a program, following lib/internal/mime.js from v26.15.0 as the
// JavaScript module in src/node/internal/mime.js wrote it. Each instance keeps the
// state its private fields held in a WeakMap only this file reaches, so a method or
// getter on another object throws the TypeError a private member read throws, and
// MIMEParams parses its parameters on first use, as the JavaScript class did.
// node-modules.zig evaluates the module by calling evaluate_mime here.
// docs/node-modules.md explains how built-in modules work.
//

const std = @import("std");
const async_function = @import("../async-function.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const generator = @import("../generator.zig");
const iteration = @import("../iteration.zig");
const node_modules = @import("node-modules.zig");
const node_shared = @import("node-shared.zig");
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
// The code point class of an HTTP token code point, as a bit find_invalid tests, from
// the MIME Sniffing standard's classes the JavaScript module tabulated.
//
const http_token_class: u32 = 1;

//
// The code point class of an HTTP quoted-string token code point, as a bit
// find_invalid tests. Every HTTP token code point is in this class too.
//
const http_quoted_string_token_class: u32 = 2;

//
// The result of parsing the type and subtype of a MIME type string: whether it
// parsed, and either the lowercased type and subtype with where the parameters sit
// in the string, or the production that failed and where in it the failure was.
//
pub const ParsedMimeType = struct {
    //
    // Whether the string held a type and a subtype the parser accepted.
    //
    ok: bool,

    //
    // The production that failed, "type" or "subtype", for the error the constructor
    // throws. Empty when the string parsed.
    //
    production: []const u8,

    //
    // The offset in the failed production of its first code point outside the HTTP
    // token class, or -1 when the production was empty or the string ended inside
    // it. The error message names this offset when it is not -1.
    //
    invalid_index: i64,

    //
    // The type, lowercased, when the string parsed.
    //
    type_value: Value,

    //
    // The subtype, lowercased, when the string parsed.
    //
    subtype_value: Value,

    //
    // The offset in the string just past the semicolon after the subtype, where the
    // parameters start. One past the end of the string when it held no semicolon.
    //
    params_start: u32,

    //
    // The offset in the string where the parameters end, before any trailing HTTP
    // whitespace.
    //
    params_end: u32,
};

//
// Fills node:internal/mime's exports: MIMEParams and MIMEType, in that order, as the
// JavaScript module exported them. The module's one dependency is
// node:internal/errors, for the ERR_ILLEGAL_CONSTRUCTOR and ERR_INVALID_MIME_SYNTAX
// constructors the JavaScript module imported.
//
pub fn evaluate_mime(rt: *Runtime, index: u64) Thrown!void {
    const state = try make_module_state(rt, index);
    const params_class = create_mime_params_class(rt, state);
    const type_class = create_mime_type_class(rt, state);
    assert(value_module.is_object(params_class));
    assert(value_module.is_object(type_class));
    try node_modules.set_export(rt, index, "MIMEParams", params_class);
    try node_modules.set_export(rt, index, "MIMEType", type_class);
}

//
// Makes the shared state of the module: the WeakMaps of MIMEParams and MIMEType
// instance state, the bodies the parameter generator methods run, and the error
// constructors the module took from node:internal/errors, its one dependency.
//
pub fn make_module_state(rt: *Runtime, index: u64) Thrown!Value {
    const state = try make_empty_module_state(rt);
    const error_names = [_][]const u8{
        "ERR_ILLEGAL_CONSTRUCTOR",
        "ERR_INVALID_MIME_SYNTAX",
    };
    for (error_names) |name| {
        const constructor = try node_modules.dependency_export(rt, index, 0, name);
        assert(value_module.is_object(constructor));
        node_shared.state_set(rt, state, name, constructor);
    }
    assert(value_module.is_object(state));
    return state;
}

//
// Makes the shared state of the module without its dependency's error constructors,
// which make_module_state adds: the WeakMaps of instance state and the bodies the
// parameter generator methods run on their coroutines, each holding the state in its
// first slot. The bodies are functions no program reaches; a generator method's call
// makes a generator object whose body is one of them, so next, return and throw are
// Generator.prototype's own, as they were for the JavaScript generator methods.
//
pub fn make_empty_module_state(rt: *Runtime) Thrown!Value {
    const state = node_shared.make_state(rt);
    node_shared.state_set(rt, state, "paramsInstances", try node_shared.make_weak_map(rt));
    node_shared.state_set(rt, state, "typeInstances", try node_shared.make_weak_map(rt));
    const bodies = [_]struct {
        //
        // The generator method's name, which its body function also carries.
        //
        name: []const u8,

        //
        // The body the generator runs when next first resumes it.
        //
        body: define.NativeBody,

        //
        // The shared state field the body function is kept under.
        //
        held: []const u8,
    }{
        .{
            .name = "entries",
            .body = params_entries_body,
            .held = "entriesBody",
        },
        .{
            .name = "keys",
            .body = params_keys_body,
            .held = "keysBody",
        },
        .{
            .name = "values",
            .body = params_values_body,
            .held = "valuesBody",
        },
    };
    inline for (bodies) |entry| {
        const made = define.create_function(rt, entry.body, define.key_of(rt, entry.name), 0);
        define.slots_of(made)[0] = state;
        node_shared.state_set(rt, state, entry.held, made);
    }
    assert(value_module.is_object(state));
    return state;
}

//
// Makes the MIMEParams class: its prototype with delete, get, has, set, the entries,
// keys and values generator methods and toString, none of them enumerable, as a class
// defines its methods, then Symbol.iterator holding the entries function and toJSON
// holding the toString function, writable and configurable, as the JavaScript module
// defined them. The class and its toString function go in the shared state, where
// MIMEType makes parameter objects and stringifies them through the function it
// captured, whatever a program does to the prototype afterwards.
//
pub fn create_mime_params_class(rt: *Runtime, state: Value) Value {
    assert(value_module.is_object(state));
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    const prototype = object.create_object(rt, object_prototype);
    const constructor = node_shared.create_class(
        rt,
        params_constructor,
        "MIMEParams",
        0,
        prototype,
        0,
        state,
    );
    node_shared.define_kept_method(rt, prototype, "delete", params_delete, 1, state, false, @src());
    node_shared.define_kept_method(rt, prototype, "get", params_get, 1, state, false, @src());
    node_shared.define_kept_method(rt, prototype, "has", params_has, 1, state, false, @src());
    node_shared.define_kept_method(rt, prototype, "set", params_set, 2, state, false, @src());
    const entries = define_generator_method(rt, prototype, "entries", params_entries, state);
    _ = define_generator_method(rt, prototype, "keys", params_keys, state);
    _ = define_generator_method(rt, prototype, "values", params_values, state);
    const to_string = node_shared.define_method_on(
        rt,
        prototype,
        "toString",
        params_to_string,
        0,
        state,
        false,
    );
    const writable_configurable = attribute.writable | attribute.configurable;
    const iterator_key = runtime_state.well_known_symbol(rt, .iterator);
    object.define_property_with_attributes(
        rt,
        prototype,
        iterator_key,
        entries,
        writable_configurable,
    );
    define.named_value(rt, prototype, "toJSON", to_string, writable_configurable);
    node_shared.state_set(rt, state, "MIMEParams", constructor);
    node_shared.state_set(rt, state, "paramsToString", to_string);
    assert(value_module.is_object(constructor));
    return constructor;
}

//
// Makes the MIMEType class: its prototype with the type and subtype accessors, the
// essence and params getters and toString, none of them enumerable, as a class
// defines them, then toJSON holding the toString function, writable and
// configurable, and the parse static method on the constructor, as the JavaScript
// module defined them. The class goes in the shared state, where parse makes
// instances of it.
//
pub fn create_mime_type_class(rt: *Runtime, state: Value) Value {
    assert(value_module.is_object(state));
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    const prototype = object.create_object(rt, object_prototype);
    const constructor = node_shared.create_class(
        rt,
        type_constructor,
        "MIMEType",
        1,
        prototype,
        0,
        state,
    );
    node_shared.define_accessor_on(rt, prototype, "type", type_getter, type_setter, state, false);
    node_shared.define_accessor_on(
        rt,
        prototype,
        "subtype",
        subtype_getter,
        subtype_setter,
        state,
        false,
    );
    node_shared.define_accessor_on(rt, prototype, "essence", essence_getter, null, state, false);
    node_shared.define_accessor_on(rt, prototype, "params", params_getter, null, state, false);
    const to_string = node_shared.define_method_on(
        rt,
        prototype,
        "toString",
        type_to_string,
        0,
        state,
        false,
    );
    const writable_configurable = attribute.writable | attribute.configurable;
    define.named_value(rt, prototype, "toJSON", to_string, writable_configurable);
    _ = node_shared.define_static_method(rt, constructor, "parse", type_parse, 1, state);
    node_shared.state_set(rt, state, "MIMEType", constructor);
    assert(value_module.is_object(constructor));
    return constructor;
}

//
// Defines a generator method named `name` on a class prototype, as a class defines
// one: not enumerable, writable and configurable, with GeneratorFunction.prototype
// as its own prototype and a writable prototype object inheriting from
// Generator.prototype, holding the shared state in its first slot. Returns the
// function.
//
pub fn define_generator_method(
    rt: *Runtime,
    prototype: Value,
    name: []const u8,
    comptime body: define.NativeBody,
    state: Value,
) Value {
    assert(name.len > 0);
    assert(value_module.is_object(prototype));
    assert(value_module.is_object(state));
    const function_prototype = runtime_state.intrinsic(rt, .generator_function_prototype);
    const made = function.create_native_function(
        rt,
        define.native_code(body),
        define.key_of(rt, name),
        0,
        .{
            .prototype = function_prototype,
        },
    );
    define.slots_of(made)[0] = state;
    const generator_prototype = runtime_state.intrinsic(rt, .generator_prototype);
    const instance_prototype = object.create_object(rt, generator_prototype);
    object.define_property_with_attributes(
        rt,
        made,
        runtime_state.name_value(rt, .prototype),
        instance_prototype,
        attribute.writable,
    );
    const writable_configurable = attribute.writable | attribute.configurable;
    define.define_value(rt, prototype, name, made, writable_configurable);
    assert(define.slots_of(made)[0] == state);
    return made;
}

//
// Throws node's ERR_ILLEGAL_CONSTRUCTOR, as the MIMEType constructor does for a
// second argument that is neither null nor undefined: only MIMEType.parse may make
// an instance without the constructor parsing its string again, and it holds the
// token that lets it, which no program can pass.
//
pub fn throw_illegal_constructor(rt: *Runtime, state: Value) Thrown {
    assert(value_module.is_object(state));
    const constructor = try node_shared.state_get(rt, state, "ERR_ILLEGAL_CONSTRUCTOR");
    assert(value_module.is_object(constructor));
    return node_shared.throw_node_error(rt, constructor, &.{});
}

//
// Throws node's ERR_INVALID_MIME_SYNTAX for `production` in `text`, naming
// `invalid_index` when it is not -1, as the JavaScript module threw it for a type,
// subtype, parameter name or parameter value outside its code point class.
//
pub fn throw_invalid_mime_syntax(
    rt: *Runtime,
    state: Value,
    production: []const u8,
    text: Value,
    invalid_index: i64,
) Thrown {
    assert(production.len > 0);
    assert(value_module.is_string(text));
    assert(invalid_index >= -1);
    const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_MIME_SYNTAX");
    const name = node_shared.text_value(rt, production);
    const index = value_module.from_number(@floatFromInt(invalid_index));
    return node_shared.throw_node_error(rt, constructor, &.{ name, text, index });
}

//
// Returns whether `unit` is HTTP whitespace: space, tab, line feed or carriage
// return, the code points the MIME parser skips and trims.
//
pub fn is_http_whitespace(unit: u16) bool {
    if (unit == 0x20) {
        return true;
    }
    if (unit == 0x09) {
        return true;
    }
    if (unit == 0x0A) {
        return true;
    }
    return unit == 0x0D;
}

//
// Returns whether `unit` is an HTTP token code point, the class a type, subtype and
// parameter name are made of: the punctuation the MIME Sniffing standard lists, the
// digits and the ASCII letters.
//
pub fn is_http_token(unit: u16) bool {
    if (unit >= '0' and unit <= '9') {
        return true;
    }
    if (unit >= 'A' and unit <= 'Z') {
        return true;
    }
    if (unit >= 'a' and unit <= 'z') {
        return true;
    }
    switch (unit) {
        '!', '#', '$', '%', '&', '\'', '*', '+', '-', '.', '^', '_', '`', '|', '~' => {
            return true;
        },
        else => {
            return false;
        },
    }
}

//
// Returns whether `unit` is an HTTP quoted-string token code point, the class a
// parameter value is made of: tab, the printable ASCII code points and the code
// points from 0x80 to 0xFF.
//
pub fn is_http_quoted_string_token(unit: u16) bool {
    if (unit == 0x09) {
        return true;
    }
    if (unit >= 0x20 and unit <= 0x7E) {
        return true;
    }
    return unit >= 0x80 and unit <= 0xFF;
}

//
// Returns whether `unit` is in the code point class `class`, one of the two class
// bits, as the JavaScript module's lookup table answered. Only code points up to
// 0xFF can be in either class.
//
pub fn in_code_point_class(unit: u16, class: u32) bool {
    assert(class == http_token_class or class == http_quoted_string_token_class);
    if (class == http_token_class) {
        return is_http_token(unit);
    }
    return is_http_quoted_string_token(unit);
}

//
// Returns the offset from `start` of the first code unit in text[start, end) that is
// not in the class `class`, or -1 when every code unit there is in it, as the
// JavaScript module's findInvalid answered for the errors that name the offset.
//
pub fn find_invalid(rt: *Runtime, text: Value, start: u32, end: u32, class: u32) i64 {
    assert(value_module.is_string(text));
    assert(start <= end);
    assert(end <= string.length_of(text));
    const units = string.units_of(rt, text);
    var index = start;
    while (index < end) : (index += 1) {
        const unit = string.unit_at(units, index);
        if (!in_code_point_class(unit, class)) {
            return @intCast(index - start);
        }
    }
    return -1;
}

//
// Returns `text` with its ASCII capital letters lowercased and every other code unit
// as it was, as the JavaScript module's toASCIILower gave for a type, subtype or
// parameter name. The input itself comes back when it holds no capital, which keeps
// its cached hash for the parameter map's lookups.
//
pub fn ascii_lower(rt: *Runtime, text: Value) Value {
    assert(value_module.is_string(text));
    const units = string.units_of(rt, text);
    const length = string.units_length(units);
    var has_upper = false;
    for (0..length) |index| {
        const unit = string.unit_at(units, index);
        if (unit >= 'A' and unit <= 'Z') {
            has_upper = true;
        }
    }
    if (!has_upper) {
        return text;
    }
    const gpa = runtime_state.system_allocator(rt);
    var lowered: std.ArrayList(u16) = .empty;
    defer lowered.deinit(gpa);
    lowered.ensureTotalCapacityPrecise(gpa, length) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    for (0..length) |index| {
        var unit = string.unit_at(units, index);
        if (unit >= 'A' and unit <= 'Z') {
            unit += 'a' - 'A';
        }
        lowered.appendAssumeCapacity(unit);
    }
    assert(lowered.items.len == length);
    return string.string_from_utf16(rt, lowered.items);
}

//
// Parses the type and subtype of a MIME type string and locates its parameters, step
// by step as the MIME Sniffing standard's parse-a-mime-type does and as the
// JavaScript module's parseTypeAndSubtype did: leading HTTP whitespace is skipped,
// the type runs to the first slash, the subtype runs to the first semicolon with
// its trailing HTTP whitespace trimmed, and the parameters are the rest with the
// string's trailing HTTP whitespace trimmed. A failure names the production and the
// offset of its first code point outside the HTTP token class, or -1 when the
// production was empty or the string ended inside it.
//
pub fn parse_type_and_subtype(rt: *Runtime, text: Value) ParsedMimeType {
    assert(value_module.is_string(text));
    const units = string.units_of(rt, text);
    const length: u32 = @intCast(string.units_length(units));
    var position: u32 = 0;
    while (position < length) {
        if (!is_http_whitespace(string.unit_at(units, position))) {
            break;
        }
        position += 1;
    }
    const type_start = position;
    var invalid_type_index: i64 = -1;
    while (position < length) {
        const unit = string.unit_at(units, position);
        if (unit == '/') {
            break;
        }
        if (!is_http_token(unit)) {
            if (invalid_type_index == -1) {
                invalid_type_index = @intCast(position - type_start);
            }
        }
        position += 1;
    }
    if (position == type_start or invalid_type_index != -1 or position >= length) {
        return .{
            .ok = false,
            .production = "type",
            .invalid_index = invalid_type_index,
            .type_value = undefined_value,
            .subtype_value = undefined_value,
            .params_start = 0,
            .params_end = 0,
        };
    }
    const type_end = position;
    position += 1;
    const subtype_start = position;
    var subtype_end = position;
    var first_non_token: i64 = -1;
    while (position < length) {
        const unit = string.unit_at(units, position);
        if (unit == ';') {
            break;
        }
        if (!is_http_token(unit)) {
            if (first_non_token == -1) {
                first_non_token = @intCast(position);
            }
        }
        if (!is_http_whitespace(unit)) {
            subtype_end = position + 1;
        }
        position += 1;
    }
    const subtype_raw_end = position;
    var invalid_subtype_index: i64 = -1;
    if (first_non_token != -1 and first_non_token < subtype_end) {
        invalid_subtype_index = first_non_token - subtype_start;
    }
    if (subtype_end == subtype_start or invalid_subtype_index != -1) {
        return .{
            .ok = false,
            .production = "subtype",
            .invalid_index = invalid_subtype_index,
            .type_value = undefined_value,
            .subtype_value = undefined_value,
            .params_start = 0,
            .params_end = 0,
        };
    }
    var params_end = length;
    while (params_end > subtype_raw_end) {
        if (!is_http_whitespace(string.unit_at(units, params_end - 1))) {
            break;
        }
        params_end -= 1;
    }
    const type_text = string.substring(rt, text, type_start, type_end);
    const subtype_text = string.substring(rt, text, subtype_start, subtype_end);
    assert(type_end > type_start);
    assert(subtype_end > subtype_start);
    return .{
        .ok = true,
        .production = "",
        .invalid_index = -1,
        .type_value = ascii_lower(rt, type_text),
        .subtype_value = ascii_lower(rt, subtype_text),
        .params_start = subtype_raw_end + 1,
        .params_end = params_end,
    };
}

//
// Parses MIME type parameters from text[position, end) into the map `params`, as
// step 11 of parse-a-mime-type does and as the JavaScript module's parseParameters
// did: a parameter without a value, with an empty name, with a name outside the
// HTTP token class, or with an empty or invalid unquoted value is left out, a
// quoted value is unescaped and left out when it holds a code point outside the
// HTTP quoted-string token class, names are lowercased, and the first parameter of
// a name wins over later ones.
//
pub fn parse_parameters(
    rt: *Runtime,
    text: Value,
    start: u32,
    end: u32,
    params: Value,
) Thrown!void {
    assert(value_module.is_string(text));
    assert(end <= string.length_of(text));
    assert(value_module.is_object(params));
    var position = start;
    while (position < end) {
        const units = string.units_of(rt, text);
        while (position < end) {
            if (!is_http_whitespace(string.unit_at(units, position))) {
                break;
            }
            position += 1;
        }
        const name_start = position;
        var name_is_token = true;
        while (position < end) {
            const unit = string.unit_at(units, position);
            if (unit == ';' or unit == '=') {
                break;
            }
            if (!is_http_token(unit)) {
                name_is_token = false;
            }
            position += 1;
        }
        const name_end = position;
        if (position < end) {
            if (string.unit_at(units, position) == ';') {
                position += 1;
                continue;
            }
            position += 1;
        }
        if (position >= end) {
            break;
        }
        var value = undefined_value;
        if (string.unit_at(units, position) == '"') {
            value = try collect_quoted_value(rt, text, &position, end);
            const after = string.units_of(rt, text);
            while (position < end) {
                if (string.unit_at(after, position) == ';') {
                    break;
                }
                position += 1;
            }
            const value_length = string.length_of(value);
            const invalid = find_invalid(
                rt,
                value,
                0,
                value_length,
                http_quoted_string_token_class,
            );
            if (invalid != -1) {
                position += 1;
                continue;
            }
        } else {
            const value_start = position;
            var value_end = position;
            var first_invalid: i64 = -1;
            while (position < end) {
                const unit = string.unit_at(units, position);
                if (unit == ';') {
                    break;
                }
                if (first_invalid == -1 and !is_http_quoted_string_token(unit)) {
                    first_invalid = @intCast(position);
                }
                if (!is_http_whitespace(unit)) {
                    value_end = position + 1;
                }
                position += 1;
            }
            var value_is_invalid = false;
            if (first_invalid != -1 and first_invalid < value_end) {
                value_is_invalid = true;
            }
            if (value_end == value_start or value_is_invalid) {
                position += 1;
                continue;
            }
            value = string.substring(rt, text, value_start, value_end);
        }
        if (name_end != name_start and name_is_token) {
            const raw_name = string.substring(rt, text, name_start, name_end);
            const name = ascii_lower(rt, raw_name);
            const held = try node_shared.call_map(rt, params, "has", &.{name});
            if (!conversions.to_boolean(held)) {
                _ = try node_shared.call_map(rt, params, "set", &.{ name, value });
            }
        }
        position += 1;
    }
    assert(position >= end or position == end);
}

//
// Collects an HTTP quoted string from text at `position`, which points at its
// opening quote, with the extract-value flag, as the Fetch standard's collect an
// HTTP quoted string does: a backslash escapes the code point after it, a closing
// quote ends the value, and the end of the parameters ends it too, a trailing
// backslash staying in the value. `position` ends just past the closing quote, or
// at `end` when there was none. Returns the value.
//
pub fn collect_quoted_value(
    rt: *Runtime,
    text: Value,
    position: *u32,
    end: u32,
) Thrown!Value {
    assert(value_module.is_string(text));
    assert(position.* < end);
    const units = string.units_of(rt, text);
    assert(string.unit_at(units, position.*) == '"');
    position.* += 1;
    var value = node_shared.text_value(rt, "");
    var chunk_start = position.*;
    while (true) {
        while (position.* < end) {
            const unit = string.unit_at(units, position.*);
            if (unit == '"' or unit == '\\') {
                break;
            }
            position.* += 1;
        }
        if (position.* >= end) {
            const chunk = string.substring(rt, text, chunk_start, position.*);
            value = try string.concat(rt, value, chunk);
            break;
        }
        const quote_or_backslash = string.unit_at(units, position.*);
        const chunk = string.substring(rt, text, chunk_start, position.*);
        value = try string.concat(rt, value, chunk);
        position.* += 1;
        if (quote_or_backslash == '\\') {
            if (position.* >= end) {
                value = try string.concat(rt, value, node_shared.text_value(rt, "\\"));
                break;
            }
            chunk_start = position.*;
            position.* += 1;
        } else {
            break;
        }
    }
    assert(value_module.is_string(value));
    return value;
}

//
// Returns `text` with a backslash before every quote and backslash in it, as the
// JavaScript module's escapeQuoteOrSolidus gave for a parameter value written
// inside quotes.
//
pub fn escape_quote_or_solidus(rt: *Runtime, text: Value) Thrown!Value {
    assert(value_module.is_string(text));
    const units = string.units_of(rt, text);
    const length: u32 = @intCast(string.units_length(units));
    var result = node_shared.text_value(rt, "");
    var chunk_start: u32 = 0;
    var index: u32 = 0;
    while (index < length) : (index += 1) {
        const unit = string.unit_at(units, index);
        if (unit == '"' or unit == '\\') {
            const chunk = string.substring(rt, text, chunk_start, index);
            result = try string.concat(rt, result, chunk);
            result = try string.concat(rt, result, node_shared.text_value(rt, "\\"));
            const escaped = string.substring(rt, text, index, index + 1);
            result = try string.concat(rt, result, escaped);
            chunk_start = index + 1;
        }
    }
    const rest = string.substring(rt, text, chunk_start, length);
    result = try string.concat(rt, result, rest);
    assert(value_module.is_string(result));
    return result;
}

//
// Returns a parameter value as MIMEParams.toString writes it: two quotes for the
// empty value, the value itself when every code point in it is an HTTP token code
// point, and the value in quotes with its quotes and backslashes escaped otherwise,
// as the JavaScript module's encode gave.
//
pub fn encode_parameter_value(rt: *Runtime, text: Value) Thrown!Value {
    assert(value_module.is_string(text));
    const length = string.length_of(text);
    if (length == 0) {
        return node_shared.text_value(rt, "\"\"");
    }
    if (find_invalid(rt, text, 0, length, http_token_class) == -1) {
        return text;
    }
    const escaped = try escape_quote_or_solidus(rt, text);
    const opened = try string.concat(rt, node_shared.text_value(rt, "\""), escaped);
    const closed = try string.concat(rt, opened, node_shared.text_value(rt, "\""));
    assert(value_module.is_string(closed));
    return closed;
}

//
// Installs the state a MIMEParams instance's private fields held on `made`: the
// parameter map, null until the parameters are first read, and the string the
// parameters are parsed from on that first read, with where in it they sit, or null
// for an instance a program made, which starts with no parameters. The state goes
// in the module's WeakMap under the instance, where only this file reaches it.
//
pub fn install_params_state(
    rt: *Runtime,
    state: Value,
    made: Value,
    source: Value,
    start: u32,
    end: u32,
) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(made));
    assert(source == value_module.null_value or value_module.is_string(source));
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "data", value_module.null_value);
    node_shared.state_set(rt, held, "source", source);
    node_shared.state_set(rt, held, "start", value_module.from_number(@floatFromInt(start)));
    node_shared.state_set(rt, held, "end", value_module.from_number(@floatFromInt(end)));
    const instances = try node_shared.state_get(rt, state, "paramsInstances");
    _ = try node_shared.call_weak_map(rt, instances, "set", &.{ made, held });
    assert(value_module.is_object(held));
}

//
// Installs the state a MIMEType instance's private fields held on `made`: the
// lowercased type and subtype `parsed` found in `text`, and a MIMEParams instance
// holding the string's parameters unparsed, as the JavaScript class's private
// initializer made one. The state goes in the module's WeakMap under the instance,
// where only this file reaches it.
//
pub fn install_type_state(
    rt: *Runtime,
    state: Value,
    made: Value,
    text: Value,
    parsed: ParsedMimeType,
) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(made));
    assert(parsed.ok);
    const params_class = try node_shared.state_get(rt, state, "MIMEParams");
    const params_prototype = try node_shared.property(rt, params_class, "prototype");
    assert(value_module.is_object(params_prototype));
    const params = object.create_object(rt, params_prototype);
    try install_params_state(rt, state, params, text, parsed.params_start, parsed.params_end);
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "type", parsed.type_value);
    node_shared.state_set(rt, held, "subtype", parsed.subtype_value);
    node_shared.state_set(rt, held, "parameters", params);
    const instances = try node_shared.state_get(rt, state, "typeInstances");
    _ = try node_shared.call_weak_map(rt, instances, "set", &.{ made, held });
    assert(value_module.is_object(held));
}

//
// Returns the state object of the MIMEParams instance `this` is, or throws the
// TypeError reading the class's private parse method throws on another value:
// naming MIMEParams for undefined and null, and the receiver message for every
// other value the class did not make.
//
pub fn params_state_of(rt: *Runtime, state: Value, this: Value) Thrown!Value {
    assert(value_module.is_object(state));
    if (this == undefined_value or this == value_module.null_value) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, "Cannot read properties of ");
        if (this == undefined_value) {
            errors.append_text(rt, &message, "undefined");
        } else {
            errors.append_text(rt, &message, "null");
        }
        errors.append_text(rt, &message, " (reading 'MIMEParams')");
        return errors.throw_built(rt, .type_error, &message);
    }
    if (value_module.is_object(this)) {
        const instances = try node_shared.state_get(rt, state, "paramsInstances");
        const held = try node_shared.call_weak_map(rt, instances, "get", &.{this});
        if (value_module.is_object(held)) {
            return held;
        }
    }
    return errors.throw_type_error(rt, "Receiver must be an instance of class MIMEParams");
}

//
// Returns the parameter map of the MIMEParams instance `this` is, parsing the
// deferred parameter string into it on first use, as the class's private parse
// method did: the map is installed before parsing starts and the string is dropped
// before it runs, so a later read gives the same map whatever parsing did. Throws
// the private member TypeError on a value the class did not make.
//
pub fn params_data(rt: *Runtime, state: Value, this: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const held = try params_state_of(rt, state, this);
    const data = try node_shared.state_get(rt, held, "data");
    if (data != value_module.null_value) {
        assert(value_module.is_object(data));
        return data;
    }
    const made = try node_shared.make_map(rt);
    node_shared.state_set(rt, held, "data", made);
    const source = try node_shared.state_get(rt, held, "source");
    if (source != value_module.null_value) {
        assert(value_module.is_string(source));
        node_shared.state_set(rt, held, "source", value_module.null_value);
        const start_value = try node_shared.state_get(rt, held, "start");
        const end_value = try node_shared.state_get(rt, held, "end");
        const start_number = try conversions.to_number(rt, start_value);
        const end_number = try conversions.to_number(rt, end_value);
        const start: u32 = @intFromFloat(start_number);
        const end: u32 = @intFromFloat(end_number);
        try parse_parameters(rt, source, start, end, made);
    }
    assert(value_module.is_object(made));
    return made;
}

//
// Returns the state object of the MIMEType instance `this` is, or throws the
// TypeError reading or writing the private member `member`, such as "#type", throws
// on another value, as the JavaScript class's private fields threw it. `write` says
// whether the access writes the member, as a setter's last step does.
//
pub fn type_state_of(
    rt: *Runtime,
    state: Value,
    this: Value,
    member: []const u8,
    write: bool,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(member.len > 1);
    if (this == undefined_value or this == value_module.null_value) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        if (write) {
            errors.append_text(rt, &message, "Cannot set properties of ");
        } else {
            errors.append_text(rt, &message, "Cannot read properties of ");
        }
        if (this == undefined_value) {
            errors.append_text(rt, &message, "undefined");
        } else {
            errors.append_text(rt, &message, "null");
        }
        if (write) {
            errors.append_text(rt, &message, " (setting '");
        } else {
            errors.append_text(rt, &message, " (reading '");
        }
        errors.append_text(rt, &message, member);
        errors.append_text(rt, &message, "')");
        return errors.throw_built(rt, .type_error, &message);
    }
    if (value_module.is_object(this)) {
        const instances = try node_shared.state_get(rt, state, "typeInstances");
        const held = try node_shared.call_weak_map(rt, instances, "get", &.{this});
        if (value_module.is_object(held)) {
            return held;
        }
    }
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    if (write) {
        errors.append_text(rt, &message, "Cannot write private member ");
        errors.append_text(rt, &message, member);
        errors.append_text(rt, &message, " to an object whose class did not declare it");
    } else {
        errors.append_text(rt, &message, "Cannot read private member ");
        errors.append_text(rt, &message, member);
        errors.append_text(rt, &message, " from an object whose class did not declare it");
    }
    return errors.throw_built(rt, .type_error, &message);
}

//
// The MIMEParams constructor: new MIMEParams() gives parameters holding no entries.
// The instance's prototype comes from new.target, falling back to Object.prototype
// when new.target's prototype is no object, as a base class constructor makes its
// instance before its body runs. Arguments are ignored, as the JavaScript
// constructor ignored them.
//
pub fn params_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "MIMEParams");
    const state = node_shared.state_of(call);
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    const prototype = try node_shared.prototype_from_new_target(rt, call, object_prototype);
    const made = object.create_object(rt, prototype);
    try install_params_state(rt, state, made, value_module.null_value, 0, 0);
    assert(value_module.is_object(made));
    return made;
}

//
// The MIMEType constructor: new MIMEType(string) parses the string, throwing
// ERR_INVALID_MIME_SYNTAX for a type or subtype outside the HTTP token class, and
// ERR_ILLEGAL_CONSTRUCTOR for a second argument that is neither null nor undefined,
// which only MIMEType.parse may pass, with the token it holds. The instance is made
// from new.target's prototype before the string is converted, as a base class
// constructor makes its instance before its body runs, and the conversion comes
// before both checks, as the JavaScript constructor ordered them.
//
pub fn type_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "MIMEType");
    const state = node_shared.state_of(call);
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    const prototype = try node_shared.prototype_from_new_target(rt, call, object_prototype);
    const made = object.create_object(rt, prototype);
    const text = try node_shared.to_string_value(rt, argument(call, 0));
    const second = argument(call, 1);
    if (second != undefined_value and second != value_module.null_value) {
        return throw_illegal_constructor(rt, state);
    }
    const parsed = parse_type_and_subtype(rt, text);
    if (!parsed.ok) {
        return throw_invalid_mime_syntax(
            rt,
            state,
            parsed.production,
            text,
            parsed.invalid_index,
        );
    }
    try install_type_state(rt, state, made, text, parsed);
    assert(value_module.is_object(made));
    return made;
}

//
// MIMEType.parse(string): the MIMEType the string parses as, or null when its type
// or subtype is outside the HTTP token class, as the static method gave. The
// instance's prototype is MIMEType.prototype, read from the class each time, as the
// constructor call inside the JavaScript method read it.
//
pub fn type_parse(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const text = try node_shared.to_string_value(rt, argument(call, 0));
    const parsed = parse_type_and_subtype(rt, text);
    if (!parsed.ok) {
        return value_module.null_value;
    }
    const constructor = try node_shared.state_get(rt, state, "MIMEType");
    const prototype = try node_shared.property(rt, constructor, "prototype");
    assert(value_module.is_object(prototype));
    const made = object.create_object(rt, prototype);
    try install_type_state(rt, state, made, text, parsed);
    assert(value_module.is_object(made));
    return made;
}

//
// MIMEParams.prototype.delete(name): removes the parameter `name`, lowercased as
// ASCII, and gives undefined, as the JavaScript method did. The receiver is checked
// and its parameters parsed before the name is converted.
//
pub fn params_delete(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const data = try params_data(rt, state, call.this);
    const given = try node_shared.to_string_value(rt, argument(call, 0));
    const name = ascii_lower(rt, given);
    _ = try node_shared.call_map(rt, data, "delete", &.{name});
    assert(value_module.is_object(data));
    return undefined_value;
}

//
// MIMEParams.prototype.get(name): the value of the parameter `name`, lowercased as
// ASCII, or null when the parameters hold no such name. The receiver is checked and
// its parameters parsed before the name is converted.
//
pub fn params_get(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const data = try params_data(rt, state, call.this);
    const given = try node_shared.to_string_value(rt, argument(call, 0));
    const name = ascii_lower(rt, given);
    const value = try node_shared.call_map(rt, data, "get", &.{name});
    if (value == undefined_value) {
        return value_module.null_value;
    }
    assert(value != value_module.empty_value);
    return value;
}

//
// MIMEParams.prototype.has(name): whether the parameters hold the name `name`,
// lowercased as ASCII. The receiver is checked and its parameters parsed before the
// name is converted.
//
pub fn params_has(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const data = try params_data(rt, state, call.this);
    const given = try node_shared.to_string_value(rt, argument(call, 0));
    const name = ascii_lower(rt, given);
    const held = try node_shared.call_map(rt, data, "has", &.{name});
    assert(held != value_module.empty_value);
    return held;
}

//
// MIMEParams.prototype.set(name, value): sets the parameter `name`, lowercased as
// ASCII, to `value`, throwing ERR_INVALID_MIME_SYNTAX for an empty name or one
// outside the HTTP token class, then for a value outside the HTTP quoted-string
// token class, and gives undefined. The receiver is checked and its parameters
// parsed first, then the name and the value are converted, in that order, as the
// JavaScript method ordered them. Setting a name the parameters hold keeps its
// place in their order, as the map under them keeps it.
//
pub fn params_set(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const data = try params_data(rt, state, call.this);
    const given_name = try node_shared.to_string_value(rt, argument(call, 0));
    const name = ascii_lower(rt, given_name);
    const value = try node_shared.to_string_value(rt, argument(call, 1));
    const name_length = string.length_of(name);
    const invalid_name = find_invalid(rt, name, 0, name_length, http_token_class);
    if (name_length == 0 or invalid_name != -1) {
        return throw_invalid_mime_syntax(rt, state, "parameter name", name, invalid_name);
    }
    const value_length = string.length_of(value);
    const invalid_value = find_invalid(
        rt,
        value,
        0,
        value_length,
        http_quoted_string_token_class,
    );
    if (invalid_value != -1) {
        return throw_invalid_mime_syntax(rt, state, "parameter value", value, invalid_value);
    }
    _ = try node_shared.call_map(rt, data, "set", &.{ name, value });
    assert(value_module.is_object(data));
    return undefined_value;
}

//
// Makes the generator object a parameter generator method's call gives, whose body
// is the function the shared state holds under `body_name`, running on the call's
// receiver when next first resumes it, as a generator method's body waits for its
// first next. The generator's prototype comes from the method's own prototype
// property, falling back to Generator.prototype when that is no object, as calling
// a generator function makes its generator.
//
pub fn make_params_generator(
    rt: *Runtime,
    call: *const NativeCall,
    body_name: []const u8,
) Thrown!Value {
    assert(body_name.len > 0);
    assert(value_module.is_object(call.callee));
    const state = node_shared.state_of(call);
    const prototype = try function.prototype_from_constructor(
        rt,
        call.callee,
        .generator_prototype,
    );
    const body = try node_shared.state_get(rt, state, body_name);
    assert(value_module.is_object(body));
    const made = async_function.create_coroutine_object(
        rt,
        .generator,
        prototype,
        body,
        call.this,
        call.arguments,
    );
    const generator_value = object_layout.value_of_object(&made.object);
    assert(value_module.is_object(generator_value));
    return generator_value;
}

//
// MIMEParams.prototype.entries(): a generator yielding each parameter's name and
// value as a pair, in the order the parameters hold them. Nothing runs, and the
// receiver is not checked, until the generator's first next, as a generator
// method's body waits.
//
pub fn params_entries(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return make_params_generator(rt, call, "entriesBody");
}

//
// MIMEParams.prototype.keys(): a generator yielding each parameter's name, in the
// order the parameters hold them, with the receiver checked at its first next.
//
pub fn params_keys(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return make_params_generator(rt, call, "keysBody");
}

//
// MIMEParams.prototype.values(): a generator yielding each parameter's value, in
// the order the parameters hold them, with the receiver checked at its first next.
//
pub fn params_values(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return make_params_generator(rt, call, "valuesBody");
}

//
// The body the entries generator runs: checks the receiver, parses its parameters
// and delegates to the parameter map's entries iterator, as the JavaScript
// generator method's yield* did, so next, return and throw pass through to that
// iterator and changes to the parameters during iteration show as the map's
// iterator shows them. Gives the delegation's result, which the generator's last
// next reports as its value.
//
pub fn params_entries_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const data = try params_data(rt, state, call.this);
    const iterator = try node_shared.call_map(rt, data, "entries", &.{});
    assert(value_module.is_object(iterator));
    return generator.yield_delegate(rt, iterator);
}

//
// The body the keys generator runs: checks the receiver, parses its parameters and
// delegates to the parameter map's keys iterator, as the JavaScript generator
// method's yield* did.
//
pub fn params_keys_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const data = try params_data(rt, state, call.this);
    const iterator = try node_shared.call_map(rt, data, "keys", &.{});
    assert(value_module.is_object(iterator));
    return generator.yield_delegate(rt, iterator);
}

//
// The body the values generator runs: checks the receiver, parses its parameters
// and delegates to the parameter map's values iterator, as the JavaScript generator
// method's yield* did.
//
pub fn params_values_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const data = try params_data(rt, state, call.this);
    const iterator = try node_shared.call_map(rt, data, "values", &.{});
    assert(value_module.is_object(iterator));
    return generator.yield_delegate(rt, iterator);
}

//
// MIMEParams.prototype.toString(): the parameters as name=value pairs joined by
// semicolons, each value encoded as encode_parameter_value writes it, in the order
// the parameters hold them, and the empty string when they hold none. The pairs
// come from iterating the parameter map, as the JavaScript method's loop did, and
// its iterator is closed when reading a pair throws.
//
pub fn params_to_string(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const data = try params_data(rt, state, call.this);
    const record = try iteration.get_iterator(rt, data, false);
    var result = node_shared.text_value(rt, "");
    while (true) {
        const pair = iteration.step(rt, record) catch |err| {
            iteration.close_on_throw(rt, record);
            return err;
        };
        if (pair == value_module.empty_value) {
            break;
        }
        const joined = append_parameter(rt, result, pair) catch |err| {
            iteration.close_on_throw(rt, record);
            return err;
        };
        result = joined;
    }
    assert(value_module.is_string(result));
    return result;
}

//
// Returns `result` with the parameter pair `pair` appended as name=value, separated
// from what came before by a semicolon when `result` holds a pair already, as
// MIMEParams.toString builds its string. The name and value are read from the
// pair's first two elements and converted to strings, as the JavaScript method's
// destructuring and template did.
//
pub fn append_parameter(rt: *Runtime, result: Value, pair: Value) Thrown!Value {
    assert(value_module.is_string(result));
    const key_value = try conversions.get_value_property(rt, pair, object.index_key(0));
    const held_value = try conversions.get_value_property(rt, pair, object.index_key(1));
    const key = try node_shared.to_string_value(rt, key_value);
    const value = try node_shared.to_string_value(rt, held_value);
    const encoded = try encode_parameter_value(rt, value);
    var joined = result;
    if (string.length_of(joined) > 0) {
        joined = try string.concat(rt, joined, node_shared.text_value(rt, ";"));
    }
    joined = try string.concat(rt, joined, key);
    joined = try string.concat(rt, joined, node_shared.text_value(rt, "="));
    joined = try string.concat(rt, joined, encoded);
    assert(value_module.is_string(joined));
    return joined;
}

//
// The type getter: the MIMEType's type, lowercased, throwing the private member
// TypeError on a value the class did not make.
//
pub fn type_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try type_state_of(rt, state, call.this, "#type", false);
    const value = try node_shared.state_get(rt, held, "type");
    assert(value_module.is_string(value));
    return value;
}

//
// The subtype getter: the MIMEType's subtype, lowercased, throwing the private
// member TypeError on a value the class did not make.
//
pub fn subtype_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try type_state_of(rt, state, call.this, "#subtype", false);
    const value = try node_shared.state_get(rt, held, "subtype");
    assert(value_module.is_string(value));
    return value;
}

//
// Sets the part of a MIMEType the shared state holds under `field`, "type" or
// "subtype", from the call's first argument: the argument is converted and checked
// against the HTTP token class first, throwing ERR_INVALID_MIME_SYNTAX naming
// `production` for an empty value or one outside the class, and only then is the
// receiver checked, as the JavaScript setter wrote its private field last. The
// value is stored lowercased as ASCII. Gives undefined.
//
pub fn set_type_part(
    rt: *Runtime,
    call: *const NativeCall,
    production: []const u8,
    field: []const u8,
    member: []const u8,
) Thrown!Value {
    assert(production.len > 0);
    assert(field.len > 0);
    assert(member.len > 1);
    const state = node_shared.state_of(call);
    const value = try node_shared.to_string_value(rt, argument(call, 0));
    const length = string.length_of(value);
    const invalid = find_invalid(rt, value, 0, length, http_token_class);
    if (length == 0 or invalid != -1) {
        return throw_invalid_mime_syntax(rt, state, production, value, invalid);
    }
    const held = try type_state_of(rt, state, call.this, member, true);
    node_shared.state_set(rt, held, field, ascii_lower(rt, value));
    assert(value_module.is_object(held));
    return undefined_value;
}

//
// The type setter: sets the MIMEType's type, throwing ERR_INVALID_MIME_SYNTAX for
// an empty value or one outside the HTTP token class.
//
pub fn type_setter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return set_type_part(rt, call, "type", "type", "#type");
}

//
// The subtype setter: sets the MIMEType's subtype, throwing
// ERR_INVALID_MIME_SYNTAX for an empty value or one outside the HTTP token class.
//
pub fn subtype_setter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return set_type_part(rt, call, "subtype", "subtype", "#subtype");
}

//
// The essence getter: the MIMEType's type and subtype joined by a slash, without
// its parameters, throwing the private member TypeError on a value the class did
// not make.
//
pub fn essence_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try type_state_of(rt, state, call.this, "#type", false);
    const type_value = try node_shared.state_get(rt, held, "type");
    const subtype_value = try node_shared.state_get(rt, held, "subtype");
    assert(value_module.is_string(type_value));
    assert(value_module.is_string(subtype_value));
    const opened = try string.concat(rt, type_value, node_shared.text_value(rt, "/"));
    const essence = try string.concat(rt, opened, subtype_value);
    assert(value_module.is_string(essence));
    return essence;
}

//
// The params getter: the MIMEType's MIMEParams instance, the same one on every
// read, throwing the private member TypeError on a value the class did not make.
//
pub fn params_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try type_state_of(rt, state, call.this, "#parameters", false);
    const value = try node_shared.state_get(rt, held, "parameters");
    assert(value_module.is_object(value));
    return value;
}

//
// MIMEType.prototype.toString(): the type and subtype joined by a slash, then a
// semicolon and the parameters when the parameters hold an entry, as the JavaScript
// method gave. The parameters are stringified through the MIMEParams toString
// function the module captured when it evaluated, as the JavaScript method called
// the function it captured, whatever a program does to MIMEParams.prototype
// afterwards.
//
pub fn type_to_string(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try type_state_of(rt, state, call.this, "#type", false);
    const type_value = try node_shared.state_get(rt, held, "type");
    const subtype_value = try node_shared.state_get(rt, held, "subtype");
    const parameters = try node_shared.state_get(rt, held, "parameters");
    assert(value_module.is_string(type_value));
    assert(value_module.is_string(subtype_value));
    assert(value_module.is_object(parameters));
    const opened = try string.concat(rt, type_value, node_shared.text_value(rt, "/"));
    var result = try string.concat(rt, opened, subtype_value);
    const captured_to_string = try node_shared.state_get(rt, state, "paramsToString");
    const param_text = try function.call(rt, captured_to_string, parameters, &.{});
    const param_string = try node_shared.to_string_value(rt, param_text);
    if (string.length_of(param_string) > 0) {
        result = try string.concat(rt, result, node_shared.text_value(rt, ";"));
        result = try string.concat(rt, result, param_string);
    }
    assert(value_module.is_string(result));
    return result;
}

test {
    _ = @import("node-mime.test.zig");
}
