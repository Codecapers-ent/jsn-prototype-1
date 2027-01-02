//
// Implements Bun.inspect and defines Bun.inspect.custom and Bun.inspect.table: Bun's printer of
// JavaScript values, ported from the Formatter of Bun 1.4.5's src/jsc/ConsoleObject.rs, the
// inspect function of src/runtime/api/BunObject.rs and the property walk and class names of
// src/jsc/bindings/bindings.cpp. bun-inspect-error.zig prints errors, bun-inspect-jsx.zig prints
// JSX elements, bun-inspect-table.zig prints tables and bun-inspect-text.zig has the text rules.
// It departs from Bun where this runtime has no such value: a DOM class prints as an object.
//

const std = @import("std");
const array = @import("../array.zig");
const bun_error = @import("bun-inspect-error.zig");
const bun_jsx = @import("bun-inspect-jsx.zig");
const bun_table = @import("bun-inspect-table.zig");
const conversions = @import("../conversions.zig");
const data_view = @import("data-view.zig");
const define = @import("define.zig");
const function = @import("../function.zig");
const inspect_module = @import("../inspect.zig");
const iteration = @import("../iteration.zig");
const json = @import("json.zig");
const node_modules = @import("node-modules.zig");
const node_shared = @import("node-shared.zig");
const node_url = @import("node-url.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const property_table = @import("../property-table.zig");
const proxy = @import("../proxy.zig");
const runtime_state = @import("../runtime-state.zig");
const stack_limit = @import("../stack-limit.zig");
const string = @import("../string.zig");
const symbol = @import("../symbol.zig");
const symbol_builtins = @import("symbol.zig");
const text_module = @import("bun-inspect-text.zig");
const typed_array_buffer = @import("../typed-array-buffer.zig");
const typed_array_elements = @import("../typed-array-elements.zig");
const typed_array_object = @import("../typed-array-object.zig");
const value_module = @import("../value.zig");

const KeyList = object.KeyList;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Text = std.ArrayList(u8);
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const append_bytes = inspect_module.append_bytes;
const argument = define.argument;
const out_of_memory = inspect_module.out_of_memory;
const undefined_value = value_module.undefined_value;

//
// The depth an infinite depth option gives.
//
pub const depth_unlimited: u32 = std.math.maxInt(u16);

//
// The elements of an array shown before `... N more items`.
//
pub const array_elements_max: u32 = 100;

//
// The elements of a typed array shown after the first one.
//
pub const typed_elements_max: u64 = 512;

//
// How many prototypes a walk over an object's properties reads.
//
pub const prototypes_max: u32 = 5;

//
// What a value prints as (Bun's formatter::Tag).
//
pub const Tag = enum {
    string,
    undefined,
    double,
    null,
    boolean,
    symbol,
    bigint,
    array,
    object,
    function,
    class,
    @"error",
    map,
    map_iterator,
    set_iterator,
    set,
    json,
    jsx,
    typed_array,
    global_object,
    promise,
    custom,
    revoked_proxy,
    proxy,
    accessor,
};

//
// A value's tag with what the printers ask of its type (Bun's TagResult).
//
pub const TagResult = struct {
    tag: Tag,

    //
    // Whether the value is a string or a String object.
    //
    string_like: bool = false,

    //
    // The value's custom inspect function for the custom tag.
    //
    callback: Value = undefined_value,
};

//
// A property's value as the property walk gives it: the value, or for an accessor whether it has
// a getter and a setter.
//
pub const PropertyValue = struct {
    value: Value = undefined_value,
    is_accessor: bool = false,
    has_getter: bool = false,
    has_setter: bool = false,
};

//
// The state of one inspect call (Bun's Formatter).
//
pub const Formatter = struct {
    //
    // The objects whose printing is in progress.
    //
    visited: std.ArrayList(Value) = .empty,

    //
    // The indentation, in steps of two spaces, and how deep the current value is nested.
    //
    indent: u32 = 0,
    depth: u32 = 0,
    max_depth: u32 = 8,

    //
    // The maximum depth outside the fields of an error, which print with a smaller one.
    //
    outer_max_depth: ?u32 = null,

    //
    // An estimate of the current line's length, which decides where lines break.
    //
    line_length: u64 = 0,

    colors: bool = false,
    quote_strings: bool = true,
    quote_keys: bool = false,
    single_line: bool = false,
    ordered_properties: bool = false,
    disable_inspect_custom: bool = false,
    format_buffer_as_text: bool = false,

    //
    // Whether an error is being printed, so an error in its fields prints in place.
    //
    had_errors: bool = false,
};

//
// The walk over one object's properties as they print (Bun's PropertyIteratorCtx).
//
pub const PropertyPrinter = struct {
    parent: Value,
    count: u64,
    always_newline: bool,
};

//
// Defines Bun.inspect on the Bun object, with its `custom` and `table` properties.
//
pub fn define_inspect(rt: *Runtime, bun: Value, state: Value) Thrown!void {
    const made = node_shared.define_method_on(rt, bun, "inspect", inspect_body, 2, state, true);
    node_modules.define_enumerable(rt, made, "custom", custom_symbol(rt));
    _ = node_shared.define_method_on(rt, made, "table", bun_table.table_body, 3, state, true);
}

//
// Returns Symbol.for("nodejs.util.inspect.custom").
//
pub fn custom_symbol(rt: *Runtime) Value {
    const name = string.string_from_latin1(rt, "nodejs.util.inspect.custom");
    return symbol_builtins.registered_symbol(rt, name);
}

//
// Bun.inspect(value, options): the value's text, or an empty string without an argument.
//
pub fn inspect_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (call.arguments.len == 0) {
        return string.string_from_latin1(rt, "");
    }
    const gpa = runtime_state.system_allocator(rt);
    var formatter: Formatter = .{};
    defer formatter.visited.deinit(gpa);
    if (call.arguments.len > 1) {
        try read_options(rt, &formatter, argument(call, 1), argument(call, 2));
    }
    var text: Text = .empty;
    defer text.deinit(gpa);
    const value = argument(call, 0);
    const result = try tag_of(rt, value, false, false);
    try format(rt, &formatter, &text, result, value);
    return string.string_from_wtf8(rt, text.items);
}

//
// Reads the options argument: an object with depth, colors, sorted and compact, or the depth
// itself with the colors after it (FormatOptions::from_js).
//
pub fn read_options(
    rt: *Runtime,
    formatter: *Formatter,
    options: Value,
    colors: Value,
) Thrown!void {
    if (!value_module.is_object(options)) {
        try set_depth(rt, formatter, options);
        if (!value_module.is_nullish(colors)) {
            formatter.colors = conversions.to_boolean(colors);
        }
        return;
    }
    const depth = try node_shared.property(rt, options, "depth");
    try set_depth(rt, formatter, depth);
    formatter.colors = try read_flag(rt, options, "colors", formatter.colors);
    formatter.ordered_properties =
        try read_flag(rt, options, "sorted", formatter.ordered_properties);
    formatter.single_line = try read_flag(rt, options, "compact", formatter.single_line);
}

//
// Reads a boolean option, by its truth, or gives `default` when it is undefined.
//
pub fn read_flag(rt: *Runtime, options: Value, name: []const u8, default: bool) Thrown!bool {
    const value = try node_shared.property(rt, options, name);
    if (value == undefined_value) {
        return default;
    }
    return conversions.to_boolean(value);
}

//
// Sets the maximum depth from a number; any other value leaves it (FormatOptions::set_depth).
//
pub fn set_depth(rt: *Runtime, formatter: *Formatter, depth: Value) Thrown!void {
    if (!value_module.is_number(depth)) {
        return;
    }
    const number = value_module.to_number_unchecked(depth);
    if (std.math.isInf(number)) {
        formatter.max_depth = depth_unlimited;
        return;
    }
    if (@trunc(number) != number) {
        return throw_depth(rt, "expected depth to be an integer, got ", number);
    }
    if (number < 0) {
        const message = "expected depth to be greater than or equal to 0, got ";
        return throw_depth(rt, message, number);
    }
    formatter.max_depth = @intFromFloat(@min(number, depth_unlimited));
}

//
// Throws the TypeError of an invalid depth: the message, then the number.
//
pub fn throw_depth(rt: *Runtime, message: []const u8, number: f64) Thrown {
    const gpa = runtime_state.system_allocator(rt);
    var text: Text = .empty;
    defer text.deinit(gpa);
    append_bytes(rt, &text, message);
    inspect_module.append_number(rt, &text, number);
    return node_url.throw_coded(rt, "ERR_INVALID_ARG_TYPE", text.items, null);
}

//
// Appends color markup: its escapes with colors, or its plain text without.
//
pub fn mark(
    rt: *Runtime,
    formatter: *const Formatter,
    text: *Text,
    comptime markup: []const u8,
) void {
    if (formatter.colors) {
        append_bytes(rt, text, text_module.pretty(markup, true));
    } else {
        append_bytes(rt, text, text_module.pretty(markup, false));
    }
}

//
// Appends the formatter's indentation.
//
pub fn write_indent(rt: *Runtime, formatter: *const Formatter, text: *Text) void {
    inspect_module.append_repeated(rt, text, ' ', @as(u64, formatter.indent) * 2);
}

//
// Appends a comma.
//
pub fn print_comma(rt: *Runtime, formatter: *Formatter, text: *Text) void {
    mark(rt, formatter, text, "<r><d>,<r>");
    formatter.line_length += 1;
}

//
// Appends a space.
//
pub fn space(rt: *Runtime, formatter: *Formatter, text: *Text) void {
    append_bytes(rt, text, " ");
    formatter.line_length += 1;
}

//
// Starts the estimate of a new line's length.
//
pub fn reset_line(formatter: *Formatter) void {
    formatter.line_length = @as(u64, formatter.indent) * 2;
}

//
// Returns whether the line is past 80 columns, and starts a new estimate when it is.
//
pub fn good_time_for_a_new_line(formatter: *Formatter) bool {
    if (formatter.line_length > 80) {
        reset_line(formatter);
        return true;
    }
    return false;
}

//
// Appends a string's text as UTF-8, a lone surrogate as U+FFFD.
//
pub fn append_text(rt: *Runtime, text: *Text, value: Value) void {
    const gpa = runtime_state.system_allocator(rt);
    string.append_utf8(rt, text, gpa, value, true) catch {
        out_of_memory(rt);
    };
}

//
// Returns whether a string has a unit past Latin-1, which Bun keeps as UTF-16.
//
pub fn is_utf16(rt: *Runtime, value: Value) bool {
    const units = string.units_of(rt, value);
    if (units.utf16) |wide| {
        for (wide) |unit| {
            if (unit > 0xFF) {
                return true;
            }
        }
    }
    return false;
}

//
// Appends a Latin-1 string as a JSON string.
//
pub fn append_latin1_json(rt: *Runtime, text: *Text, value: Value) void {
    const gpa = runtime_state.system_allocator(rt);
    const units = string.units_of(rt, value);
    if (units.latin1) |bytes| {
        text_module.append_json_latin1(gpa, text, bytes) catch {
            out_of_memory(rt);
        };
        return;
    }
    append_bytes(rt, text, "\"");
    for (units.utf16.?) |unit| {
        text_module.append_json_point(gpa, text, unit) catch {
            out_of_memory(rt);
        };
    }
    append_bytes(rt, text, "\"");
}

//
// Returns JSON.stringify(value, undefined, indent) as a string, `undefined` for undefined.
//
pub fn json_text(rt: *Runtime, value: Value, indent: u32) Thrown!Value {
    const spaces = value_module.from_number(@floatFromInt(indent));
    const arguments = [_]Value{ value, undefined_value, spaces };
    const result = try node_shared.call_primordial(rt, json.stringify, undefined_value, &arguments);
    return conversions.to_string(rt, result);
}

//
// Returns an object's own property `name` when it is a data property, or null.
//
pub fn own_data(rt: *Runtime, target: Value, key: Value) Thrown!?Value {
    var descriptor: object.PropertyDescriptor = .{};
    if (!try object.get_own_property(rt, target, key, &descriptor)) {
        return null;
    }
    if (!object.is_data_descriptor(&descriptor)) {
        return null;
    }
    return descriptor.value;
}

//
// Finds the property `key` on an object or its prototypes without calling a getter. Returns
// whether there is one.
//
pub fn lookup(
    rt: *Runtime,
    target: Value,
    key: Value,
    descriptor: *object.PropertyDescriptor,
) Thrown!bool {
    var current = target;
    while (value_module.is_object(current)) {
        if (try object.get_own_property(rt, current, key, descriptor)) {
            return true;
        }
        current = try object.get_prototype_of(rt, current);
    }
    return false;
}

//
// Returns whether a value is a class: a class constructor, or a native constructor that is not a
// bound function (JSC__JSValue__isClass).
//
pub fn is_class(value: Value) bool {
    if (!value_module.is_object(value) or !object.is_callable(value)) {
        return false;
    }
    const flags = object_layout.object_of(value).header.flags;
    if (flags & object_layout.object_flag.class_constructor != 0) {
        return true;
    }
    if (object_layout.class_of(value) != .function) {
        return false;
    }
    return object_layout.layout_of(object_layout.FunctionObject, value).info == 0 and
        flags & object_layout.object_flag.constructor != 0;
}

//
// Returns a function's display name: its own `displayName` or `name` when that is a string, or
// an empty string (JSC::getCalculatedDisplayName).
//
pub fn display_name(rt: *Runtime, value: Value) Thrown!Value {
    if (object.is_callable(value)) {
        for ([_][]const u8{ "displayName", "name" }) |name| {
            const found = try own_data(rt, value, define.key_of(rt, name));
            if (found) |text| {
                if (value_module.is_string(text)) {
                    return text;
                }
            }
        }
    }
    return string.string_from_latin1(rt, "");
}

//
// Returns an object's name: a function's display name, or its Symbol.toStringTag when that is a
// string, or an empty string (JSC__JSValue__getName).
//
pub fn name_of(rt: *Runtime, value: Value) Thrown!Value {
    if (!value_module.is_object(value)) {
        return string.string_from_latin1(rt, "");
    }
    const name = try display_name(rt, value);
    if (string.length_of(name) > 0) {
        return name;
    }
    const key = runtime_state.well_known_symbol(rt, .to_string_tag);
    const tag = try object.get_property(rt, value, key);
    if (value_module.is_string(tag)) {
        return tag;
    }
    return name;
}

//
// Returns the name of the constructor in a `constructor` property, or null when the property is
// no function.
//
pub fn constructor_name(
    rt: *Runtime,
    descriptor: *const object.PropertyDescriptor,
) Thrown!?Value {
    if (!object.is_data_descriptor(descriptor) or !object.is_callable(descriptor.value)) {
        return null;
    }
    return try display_name(rt, descriptor.value);
}

//
// Returns an object's class name: of its own `constructor`, else of its prototype's, and when
// that is Object or missing its Symbol.toStringTag, or Object (JSC::JSObject::calculatedClassName
// and JSC__JSValue__getClassName).
//
pub fn class_name(rt: *Runtime, value: Value) Thrown!Value {
    const key = runtime_state.name_value(rt, .constructor);
    var name: ?Value = null;
    var own: object.PropertyDescriptor = .{};
    if (try object.get_own_property(rt, value, key, &own)) {
        name = try constructor_name(rt, &own);
    }
    if (name == null) {
        var inherited: object.PropertyDescriptor = .{};
        const prototype = try object.get_prototype_of(rt, value);
        if (try lookup(rt, prototype, key, &inherited)) {
            name = try constructor_name(rt, &inherited);
        }
    }
    const object_name = runtime_state.name_value(rt, .Object);
    if (name) |found| {
        if (!string.equals(rt, found, object_name)) {
            if (string.length_of(found) == 0) {
                return object_name;
            }
            return found;
        }
    }
    var tag: object.PropertyDescriptor = .{};
    if (try lookup(rt, value, runtime_state.well_known_symbol(rt, .to_string_tag), &tag)) {
        if (object.is_data_descriptor(&tag) and value_module.is_string(tag.value)) {
            if (string.length_of(tag.value) > 0) {
                return tag.value;
            }
        }
    }
    return object_name;
}

//
// Appends the name before an object's brace, and a space: its class unless that is Object, or
// `[Object: null prototype]` (get_object_name).
//
pub fn append_object_name(rt: *Runtime, text: *Text, value: Value) Thrown!void {
    const name = try class_name(rt, value);
    if (!string.equals(rt, name, runtime_state.name_value(rt, .Object))) {
        append_text(rt, text, name);
        append_bytes(rt, text, " ");
        return;
    }
    if (try object.get_prototype_of(rt, value) == value_module.null_value) {
        append_bytes(rt, text, "[Object: null prototype] ");
    }
}

//
// Returns the tag of a value nested in another, where the global object prints by name.
//
pub fn nested_tag(rt: *Runtime, formatter: *const Formatter, value: Value) Thrown!TagResult {
    return tag_of(rt, value, true, formatter.disable_inspect_custom);
}

//
// Decides what a value prints as (Tag::get_advanced).
//
pub fn tag_of(
    rt: *Runtime,
    value: Value,
    hide_global: bool,
    disable_custom: bool,
) Thrown!TagResult {
    if (value == undefined_value) {
        return .{ .tag = .undefined };
    }
    if (value == value_module.null_value) {
        return .{ .tag = .null };
    }
    if (value_module.is_number(value)) {
        return .{ .tag = .double };
    }
    if (value_module.is_boolean(value)) {
        return .{ .tag = .boolean };
    }
    if (value_module.is_string(value)) {
        return .{ .tag = .string, .string_like = true };
    }
    if (value_module.is_symbol(value)) {
        return .{ .tag = .symbol };
    }
    if (value_module.is_bigint(value)) {
        return .{ .tag = .bigint };
    }
    const class = object_layout.class_of(value);
    if (class == .proxy) {
        const handler = object_layout.layout_of(proxy.ProxyObject, value).handler;
        if (value_module.is_nullish(handler)) {
            return .{ .tag = .revoked_proxy };
        }
        return .{ .tag = .proxy };
    }
    const string_like = class == .string_wrapper;
    if (!disable_custom) {
        const callback = try object.get_property(rt, value, custom_symbol(rt));
        if (object.is_callable(callback)) {
            return .{ .tag = .custom, .string_like = string_like, .callback = callback };
        }
    }
    if (object.is_callable(value)) {
        if (is_class(value)) {
            return .{ .tag = .class };
        }
        return .{ .tag = .function };
    }
    if (try is_element(rt, value)) {
        return .{ .tag = .jsx, .string_like = string_like };
    }
    const tag: Tag = switch (class) {
        .@"error" => .@"error",
        .number_wrapper => .double,
        .array, .arguments => .array,
        .string_wrapper, .regexp => .string,
        .boolean_wrapper => .boolean,
        .map, .weak_map => .map,
        .map_iterator => .map_iterator,
        .set_iterator => .set_iterator,
        .set, .weak_set => .set,
        .promise => .promise,
        .array_buffer, .typed_array, .data_view => .typed_array,
        .date,
        .generator,
        .async_generator,
        .string_iterator,
        .disposable_stack,
        .async_disposable_stack,
        => .json,
        else => .object,
    };
    if (hide_global and value == runtime_state.intrinsic(rt, .global_object)) {
        return .{ .tag = .global_object };
    }
    return .{ .tag = tag, .string_like = string_like };
}

//
// Returns whether an object is a React element: its own `$$typeof` is one of React's symbols.
//
pub fn is_element(rt: *Runtime, value: Value) Thrown!bool {
    const key = define.key_of(rt, "$$typeof");
    var descriptor: object.PropertyDescriptor = .{};
    if (!try object.get_own_property(rt, value, key, &descriptor)) {
        return false;
    }
    const kind = try object.get_property(rt, value, key);
    const names = [_][]const u8{
        "react.element",
        "react.transitional.element",
        "react.fragment",
    };
    for (names) |name| {
        if (kind == symbol_builtins.registered_symbol(rt, string.string_from_latin1(rt, name))) {
            return true;
        }
    }
    return false;
}

//
// Returns whether an object's printing is in progress.
//
pub fn is_visited(formatter: *const Formatter, value: Value) bool {
    return std.mem.indexOfScalar(Value, formatter.visited.items, value) != null;
}

//
// Notes that an object's printing is in progress. Returns whether it was not already.
//
pub fn visit(rt: *Runtime, formatter: *Formatter, value: Value) bool {
    if (is_visited(formatter, value)) {
        return false;
    }
    formatter.visited.append(runtime_state.system_allocator(rt), value) catch {
        out_of_memory(rt);
    };
    return true;
}

//
// Notes that an object's printing ended.
//
pub fn leave(formatter: *Formatter, value: Value) void {
    const index = std.mem.indexOfScalar(Value, formatter.visited.items, value) orelse return;
    _ = formatter.visited.swapRemove(index);
}

//
// Appends a value as its tag prints (Formatter::print_as).
//
pub fn format(
    rt: *Runtime,
    formatter: *Formatter,
    text: *Text,
    result: TagResult,
    value: Value,
) Thrown!void {
    try stack_limit.check_stack(rt);
    const circular = switch (result.tag) {
        .function, .array, .object, .map, .set, .class, .jsx => true,
        else => false,
    };
    if (circular and !visit(rt, formatter, value)) {
        mark(rt, formatter, text, "<r><cyan>[Circular]<r>");
        return;
    }
    defer if (circular) {
        leave(formatter, value);
    };
    switch (result.tag) {
        .string => try print_string(rt, formatter, text, value),
        .undefined => {
            formatter.line_length += 9;
            mark(rt, formatter, text, "<r><d>undefined<r>");
        },
        .null => {
            formatter.line_length += 4;
            mark(rt, formatter, text, "<r><yellow>null<r>");
        },
        .double => try print_double(rt, formatter, text, value),
        .boolean => try print_boolean(rt, formatter, text, value),
        .symbol => print_symbol(rt, formatter, text, value),
        .bigint => print_bigint(rt, formatter, text, value),
        .array => try print_array(rt, formatter, text, value),
        .object => try print_object(rt, formatter, text, value),
        .function => try print_function(rt, formatter, text, value),
        .class => try print_class(rt, formatter, text, value),
        .@"error" => try bun_error.print_error(rt, formatter, text, value),
        .map, .set => try print_collection(rt, formatter, text, value),
        .map_iterator => try print_iterator(rt, formatter, text, value, "MapIterator"),
        .set_iterator => try print_iterator(rt, formatter, text, value, "SetIterator"),
        .json => try print_json(rt, formatter, text, value),
        .jsx => try bun_jsx.print_jsx(rt, formatter, text, value),
        .typed_array => print_typed_array(rt, formatter, text, value),
        .global_object => {
            formatter.line_length += "[Global Object]".len;
            mark(rt, formatter, text, "<cyan>[Global Object]<r>");
        },
        .promise => print_promise(rt, formatter, text, value),
        .custom => try print_custom(rt, formatter, text, value, result.callback),
        .revoked_proxy => {
            formatter.line_length += "<Revoked Proxy>".len;
            mark(rt, formatter, text, "<r><cyan>");
            append_bytes(rt, text, "<Revoked Proxy>");
            mark(rt, formatter, text, "<r>");
        },
        .proxy => try print_proxy(rt, formatter, text, value),
        .accessor => unreachable,
    }
}

//
// Appends the target of a proxy, through any proxies between.
//
pub fn print_proxy(rt: *Runtime, formatter: *Formatter, text: *Text, value: Value) Thrown!void {
    var target = object_layout.layout_of(proxy.ProxyObject, value).target;
    while (true) {
        const result = try tag_of(rt, target, false, false);
        if (result.tag != .proxy) {
            return format(rt, formatter, text, result, target);
        }
        target = object_layout.layout_of(proxy.ProxyObject, target).target;
    }
}

//
// Appends a string, a String object or a regular expression (print_string).
//
pub fn print_string(rt: *Runtime, formatter: *Formatter, text: *Text, value: Value) Thrown!void {
    const is_regexp = object_layout.is_class(value, .regexp);
    const shown = try conversions.to_string(rt, value);
    formatter.line_length += string.length_of(shown);
    if (is_regexp) {
        mark(rt, formatter, text, "<r><red>");
        append_text(rt, text, shown);
        mark(rt, formatter, text, "<r>");
        return;
    }
    if (formatter.quote_strings) {
        if (string.length_of(shown) == 0) {
            append_bytes(rt, text, "\"\"");
            return;
        }
        mark(rt, formatter, text, "<r><green>");
        try append_json(rt, formatter, text, value, shown);
        mark(rt, formatter, text, "<r>");
        return;
    }
    if (object_layout.is_class(value, .string_wrapper)) {
        mark(rt, formatter, text, "<r><green>");
        append_bytes(rt, text, "[String: ");
        try append_json(rt, formatter, text, value, shown);
        append_bytes(rt, text, "]");
        mark(rt, formatter, text, "<r>");
        return;
    }
    append_text(rt, text, shown);
}

//
// Appends a string value in double quotes: a Latin-1 one with Bun's own escapes, another through
// JSON.stringify.
//
pub fn append_json(
    rt: *Runtime,
    formatter: *Formatter,
    text: *Text,
    value: Value,
    shown: Value,
) Thrown!void {
    if (is_utf16(rt, shown)) {
        return print_json(rt, formatter, text, value);
    }
    append_latin1_json(rt, text, shown);
}

//
// Appends a number, or a Number object as `[Number: 3]`, with its class when it is a subclass
// (print_integer and print_double).
//
pub fn print_double(rt: *Runtime, formatter: *Formatter, text: *Text, value: Value) Thrown!void {
    if (value_module.is_object(value)) {
        return print_wrapper(rt, formatter, text, value, runtime_state.label("Number"));
    }
    const start = text.items.len;
    mark(rt, formatter, text, "<r><yellow>");
    const number_start = text.items.len;
    inspect_module.append_number(rt, text, value_module.to_number_unchecked(value));
    formatter.line_length += text.items.len - number_start;
    mark(rt, formatter, text, "<r>");
    std.debug.assert(text.items.len > start);
}

//
// Appends a Number or Boolean object: `[Number: 3]`, or `[Number (Sub): 3]` for a subclass.
//
pub fn print_wrapper(
    rt: *Runtime,
    formatter: *Formatter,
    text: *Text,
    value: Value,
    type_name: []const u8,
) Thrown!void {
    const name = try class_name(rt, value);
    const shown = try conversions.to_string(rt, value);
    formatter.line_length += string.length_of(shown) + string.length_of(name) + "[: ]".len;
    mark(rt, formatter, text, "<r><yellow>");
    append_bytes(rt, text, "[");
    append_bytes(rt, text, type_name);
    if (!string.equals_latin1(rt, name, type_name)) {
        formatter.line_length += type_name.len + "()".len;
        append_bytes(rt, text, " (");
        append_text(rt, text, name);
        append_bytes(rt, text, ")");
    }
    append_bytes(rt, text, ": ");
    append_text(rt, text, shown);
    append_bytes(rt, text, "]");
    mark(rt, formatter, text, "<r>");
}

//
// Appends a boolean or a Boolean object.
//
pub fn print_boolean(rt: *Runtime, formatter: *Formatter, text: *Text, value: Value) Thrown!void {
    if (value_module.is_object(value)) {
        return print_wrapper(rt, formatter, text, value, runtime_state.label("Boolean"));
    }
    if (value == value_module.true_value) {
        formatter.line_length += 4;
        mark(rt, formatter, text, "<r><yellow>true<r>");
    } else {
        formatter.line_length += 5;
        mark(rt, formatter, text, "<r><yellow>false<r>");
    }
}

//
// Appends a BigInt with its `n`.
//
pub fn print_bigint(rt: *Runtime, formatter: *Formatter, text: *Text, value: Value) void {
    mark(rt, formatter, text, "<r><yellow>");
    const start = text.items.len;
    inspect_module.append_primitive_text(rt, text, value);
    formatter.line_length += text.items.len - start - 1;
    mark(rt, formatter, text, "<r>");
}

//
// Appends `Symbol(description)`.
//
pub fn print_symbol(rt: *Runtime, formatter: *Formatter, text: *Text, value: Value) void {
    formatter.line_length += "Symbol".len;
    const description = symbol.description_of(value);
    if (description != undefined_value and string.length_of(description) > 0) {
        formatter.line_length += string.length_of(description) + "()".len;
    }
    mark(rt, formatter, text, "<r><blue>");
    append_bytes(rt, text, "Symbol(");
    if (description != undefined_value) {
        append_text(rt, text, description);
    }
    append_bytes(rt, text, ")");
    mark(rt, formatter, text, "<r>");
}

//
// Appends `[class Name extends Base]`.
//
pub fn print_class(rt: *Runtime, formatter: *Formatter, text: *Text, value: Value) Thrown!void {
    const name = try name_of(rt, value);
    formatter.line_length += string.length_of(name);
    const parent = try object.get_prototype_of(rt, value);
    var parent_name = string.string_from_latin1(rt, "");
    if (is_class(parent)) {
        parent_name = try name_of(rt, parent);
    }
    formatter.line_length += string.length_of(parent_name);
    mark(rt, formatter, text, "<cyan>");
    append_bytes(rt, text, "[class ");
    if (string.length_of(name) == 0) {
        append_bytes(rt, text, "(anonymous)");
    } else {
        append_text(rt, text, name);
    }
    if (string.length_of(parent_name) > 0) {
        append_bytes(rt, text, " extends ");
        append_text(rt, text, parent_name);
    }
    append_bytes(rt, text, "]");
    mark(rt, formatter, text, "<r>");
}

//
// Appends `[Function: name]`, with the kind of function its prototype names, as AsyncFunction.
//
pub fn print_function(rt: *Runtime, formatter: *Formatter, text: *Text, value: Value) Thrown!void {
    const name = try name_of(rt, value);
    const kind = try name_of(rt, try object.get_prototype_of(rt, value));
    mark(rt, formatter, text, "<cyan>");
    append_bytes(rt, text, "[");
    if (string.length_of(kind) == 0) {
        append_bytes(rt, text, "Function");
    } else {
        append_text(rt, text, kind);
    }
    if (string.length_of(name) > 0 and !string.equals(rt, name, kind)) {
        append_bytes(rt, text, ": ");
        append_text(rt, text, name);
    }
    append_bytes(rt, text, "]");
    mark(rt, formatter, text, "<r>");
}

//
// Appends `Promise { <pending> }`, or its `<resolved>` or `<rejected>` form.
//
pub fn print_promise(rt: *Runtime, formatter: *Formatter, text: *Text, value: Value) void {
    if (!formatter.single_line and good_time_for_a_new_line(formatter)) {
        append_bytes(rt, text, "\n");
        write_indent(rt, formatter, text);
    }
    append_bytes(rt, text, "Promise { ");
    mark(rt, formatter, text, "<r><cyan>");
    switch (object_layout.layout_of(object_layout.PromiseObject, value).state) {
        object_layout.promise_state.pending => append_bytes(rt, text, "<pending>"),
        object_layout.promise_state.fulfilled => append_bytes(rt, text, "<resolved>"),
        else => append_bytes(rt, text, "<rejected>"),
    }
    mark(rt, formatter, text, "<r>");
    append_bytes(rt, text, " }");
}

//
// Appends a value as JSON.stringify gives it, and a Date as its ISO string without quotes or as
// `Invalid Date` (print_json).
//
pub fn print_json(rt: *Runtime, formatter: *Formatter, text: *Text, value: Value) Thrown!void {
    const shown = try json_text(rt, value, formatter.indent);
    const length = string.length_of(shown);
    formatter.line_length += length;
    if (!object_layout.is_class(value, .date)) {
        append_text(rt, text, shown);
        return;
    }
    mark(rt, formatter, text, "<r><magenta>");
    if (string.equals_latin1(rt, shown, "null")) {
        append_bytes(rt, text, "Invalid Date");
    } else if (length > 2) {
        append_text(rt, text, string.substring(rt, shown, 1, length - 1));
    } else {
        append_text(rt, text, shown);
    }
    mark(rt, formatter, text, "<r>");
}

//
// Appends what a value's custom inspect method gives: a string as it is, or the value it gives
// printed (print_custom_formatted_object and JSC__JSValue__callCustomInspectFunction).
//
pub fn print_custom(
    rt: *Runtime,
    formatter: *Formatter,
    text: *Text,
    value: Value,
    callback: Value,
) Thrown!void {
    const options = object.create_plain_object(rt);
    const empty = string.string_from_latin1(rt, "");
    var stylize = undefined_value;
    if (formatter.colors) {
        stylize = define.create_function(rt, stylize_with_color, empty, 2);
    } else {
        stylize = define.create_function(rt, inspect_module.stylize_no_color, empty, 1);
    }
    node_modules.define_enumerable(rt, options, "stylize", stylize);
    const max_depth = value_module.from_number(@floatFromInt(formatter.max_depth));
    node_modules.define_enumerable(rt, options, "depth", max_depth);
    const colors = value_module.from_boolean(formatter.colors);
    node_modules.define_enumerable(rt, options, "colors", colors);
    const depth = value_module.from_number(@floatFromInt(formatter.max_depth -| formatter.depth));
    const arguments = [_]Value{ depth, options, util_inspect(rt) };
    const shown = try function.call(rt, callback, value, &arguments);
    if (value_module.is_string(shown)) {
        append_text(rt, text, shown);
        return;
    }
    const result = try tag_of(rt, shown, false, shown == value);
    try format(rt, formatter, text, result, shown);
}

//
// Returns node's util.inspect, which a custom inspect method gets as its last argument.
//
pub fn util_inspect(rt: *Runtime) Value {
    if (rt.inspect_function != undefined_value) {
        return rt.inspect_function;
    }
    const name = define.key_of(rt, "inspect");
    return define.create_function(rt, inspect_module.inspect_function, name, 2);
}

//
// stylize(text, styleType) with colors: the text in the color node's default styles give the
// type, or the text itself for a type without one (util.inspect's stylizeWithColor).
//
pub fn stylize_with_color(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const styles = [_]struct { name: []const u8, open: []const u8, close: []const u8 }{
        .{ .name = "special", .open = "\x1b[36m", .close = "\x1b[39m" },
        .{ .name = "number", .open = "\x1b[33m", .close = "\x1b[39m" },
        .{ .name = "bigint", .open = "\x1b[33m", .close = "\x1b[39m" },
        .{ .name = "boolean", .open = "\x1b[33m", .close = "\x1b[39m" },
        .{ .name = "undefined", .open = "\x1b[90m", .close = "\x1b[39m" },
        .{ .name = "null", .open = "\x1b[1m", .close = "\x1b[22m" },
        .{ .name = "string", .open = "\x1b[32m", .close = "\x1b[39m" },
        .{ .name = "symbol", .open = "\x1b[32m", .close = "\x1b[39m" },
        .{ .name = "date", .open = "\x1b[35m", .close = "\x1b[39m" },
        .{ .name = "regexp", .open = "\x1b[31m", .close = "\x1b[39m" },
        .{ .name = "module", .open = "\x1b[4m", .close = "\x1b[24m" },
    };
    const style = argument(call, 1);
    if (!value_module.is_string(style)) {
        return argument(call, 0);
    }
    for (styles) |entry| {
        if (!string.equals_latin1(rt, style, entry.name)) {
            continue;
        }
        const shown = try conversions.to_string(rt, argument(call, 0));
        const opened = try string.concat(rt, string.string_from_latin1(rt, entry.open), shown);
        return string.concat(rt, opened, string.string_from_latin1(rt, entry.close));
    }
    return argument(call, 0);
}

//
// Appends the short form of a value nested past the maximum depth, as `[Array ...]`.
//
pub fn print_depth_exceeded(
    rt: *Runtime,
    formatter: *Formatter,
    text: *Text,
    name: []const u8,
) void {
    formatter.line_length += name.len + 6;
    mark(rt, formatter, text, "<r><cyan>[");
    append_bytes(rt, text, name);
    mark(rt, formatter, text, " ...]<r>");
}

//
// Appends the break before an array element after the first: a new line when the line is long or
// keys are sorted, else a space. Returns whether it was a new line.
//
pub fn separate_element(rt: *Runtime, formatter: *Formatter, text: *Text) bool {
    print_comma(rt, formatter, text);
    if (!formatter.single_line and
        (formatter.ordered_properties or good_time_for_a_new_line(formatter)))
    {
        append_bytes(rt, text, "\n");
        write_indent(rt, formatter, text);
        return true;
    }
    space(rt, formatter, text);
    return false;
}

//
// Appends the text for `count` holes in a row.
//
pub fn print_holes(rt: *Runtime, formatter: *Formatter, text: *Text, count: u64) void {
    mark(rt, formatter, text, "<r><d>");
    if (count == 1) {
        formatter.line_length += "empty item".len;
        append_bytes(rt, text, "empty item");
    } else {
        const start = text.items.len;
        inspect_module.append_integer(rt, text, count);
        formatter.line_length += text.items.len - start + " x empty items".len;
        append_bytes(rt, text, " x empty items");
    }
    mark(rt, formatter, text, "<r>");
}

//
// Appends one array element.
//
pub fn print_element(
    rt: *Runtime,
    formatter: *Formatter,
    text: *Text,
    result: TagResult,
    element: Value,
) Thrown!void {
    try format(rt, formatter, text, result, element);
    if (result.string_like) {
        mark(rt, formatter, text, "<r>");
    }
}

//
// Returns an array's own element, or null for a hole (JSC__JSValue__getDirectIndex).
//
pub fn element_at(rt: *Runtime, value: Value, index: u64) Thrown!?Value {
    const key = object.key_from_number(rt, @floatFromInt(index));
    var descriptor: object.PropertyDescriptor = .{};
    if (!try object.get_own_property(rt, value, key, &descriptor)) {
        return null;
    }
    if (object.is_data_descriptor(&descriptor)) {
        return descriptor.value;
    }
    return try object.get_property(rt, value, key);
}

//
// Appends an array or an arguments object: its elements with runs of holes counted, then its
// other own properties (print_array).
//
pub fn print_array(rt: *Runtime, formatter: *Formatter, text: *Text, value: Value) Thrown!void {
    const is_arguments = object_layout.is_class(value, .arguments);
    var length: u64 = 0;
    if (is_arguments) {
        length = @intFromFloat(try conversions.length_of_array_like(rt, value));
    } else {
        length = array.length_of(value);
    }
    if (length == 0) {
        append_bytes(rt, text, "[]");
        formatter.line_length += 2;
        return;
    }
    if (formatter.depth > formatter.max_depth) {
        return print_depth_exceeded(rt, formatter, text, "Array");
    }
    var was_good_time = length > 10;
    formatter.indent += 1;
    formatter.depth += 1;
    formatter.line_length += 2;
    const quote_strings = formatter.quote_strings;
    formatter.quote_strings = true;
    try print_elements(rt, formatter, text, value, length, is_arguments, &was_good_time);
    formatter.quote_strings = quote_strings;
    formatter.indent -= 1;
    formatter.depth -= 1;
    if (!formatter.single_line and (formatter.ordered_properties or was_good_time or
        good_time_for_a_new_line(formatter)))
    {
        append_bytes(rt, text, "\n");
        write_indent(rt, formatter, text);
        append_bytes(rt, text, "]");
        reset_line(formatter);
        formatter.line_length += 1;
    } else {
        append_bytes(rt, text, " ]");
        formatter.line_length += 2;
    }
}

//
// Appends what is between an array's brackets, and sets `was_good_time` when a line broke.
//
pub fn print_elements(
    rt: *Runtime,
    formatter: *Formatter,
    text: *Text,
    value: Value,
    length: u64,
    is_arguments: bool,
    was_good_time: *bool,
) Thrown!void {
    var empty_start: ?u64 = null;
    const first = try element_at(rt, value, 0);
    const first_result = try nested_tag(rt, formatter, first orelse undefined_value);
    const primitive = switch (first_result.tag) {
        .string, .undefined, .double, .null, .boolean, .symbol, .bigint => true,
        else => false,
    };
    if (!was_good_time.*) {
        was_good_time.* = !primitive or good_time_for_a_new_line(formatter);
    }
    if (!formatter.single_line and (formatter.ordered_properties or was_good_time.*)) {
        reset_line(formatter);
        append_bytes(rt, text, "[\n");
        write_indent(rt, formatter, text);
        formatter.line_length += 1;
    } else {
        append_bytes(rt, text, "[ ");
        formatter.line_length += 2;
    }
    if (first) |element| {
        try print_element(rt, formatter, text, first_result, element);
    } else {
        empty_start = 0;
    }
    var index: u64 = 1;
    var shown: u32 = 1;
    while (index < length) : (index += 1) {
        const element = try element_at(rt, value, index) orelse {
            if (empty_start == null) {
                empty_start = index;
            }
            continue;
        };
        if (shown >= array_elements_max) {
            print_comma(rt, formatter, text);
            append_bytes(rt, text, "\n");
            write_indent(rt, formatter, text);
            formatter.line_length = "... N more items".len;
            mark(rt, formatter, text, "<r><d>... ");
            inspect_module.append_integer(rt, text, length - index);
            mark(rt, formatter, text, " more items<r>");
            break;
        }
        shown += 1;
        if (empty_start) |start| {
            if (start > 0 and separate_element(rt, formatter, text)) {
                was_good_time.* = true;
            }
            print_holes(rt, formatter, text, index - start);
            empty_start = null;
        }
        if (separate_element(rt, formatter, text)) {
            was_good_time.* = true;
        }
        const result = try nested_tag(rt, formatter, element);
        try print_element(rt, formatter, text, result, element);
    }
    if (empty_start) |start| {
        if (start > 0 and separate_element(rt, formatter, text)) {
            was_good_time.* = true;
        }
        print_holes(rt, formatter, text, length - start);
    }
    if (is_arguments) {
        return;
    }
    var printer: PropertyPrinter = .{
        .parent = value,
        .count = index,
        .always_newline = !formatter.single_line and good_time_for_a_new_line(formatter),
    };
    try walk_non_indexed(rt, formatter, text, value, &printer);
}

//
// Prints an array's own properties that are not elements, `length` and `constructor` left out
// (forEachPropertyImpl with nonIndexedOnly).
//
pub fn walk_non_indexed(
    rt: *Runtime,
    formatter: *Formatter,
    text: *Text,
    value: Value,
    printer: *PropertyPrinter,
) Thrown!void {
    var keys: KeyList = .{ .cell = 0, .count = 0 };
    object.append_table_keys(rt, value, &keys, false);
    for (0..keys.count) |position| {
        const key = object.keys_of(keys)[position];
        if (value_module.is_string(key) and string.equals_latin1(rt, key, "length")) {
            continue;
        }
        _ = try walk_key(rt, formatter, text, value, key, printer);
    }
}

//
// Appends an object: its class name, then the properties of it and of its prototypes before the
// built-in ones (print_object).
//
pub fn print_object(rt: *Runtime, formatter: *Formatter, text: *Text, value: Value) Thrown!void {
    const quote_strings = formatter.quote_strings;
    formatter.quote_strings = true;
    defer formatter.quote_strings = quote_strings;
    var printer: PropertyPrinter = .{
        .parent = value,
        .count = 0,
        .always_newline = !formatter.single_line and good_time_for_a_new_line(formatter),
    };
    if (formatter.depth > formatter.max_depth) {
        return print_object_depth_exceeded(rt, formatter, text, value);
    }
    if (formatter.ordered_properties) {
        try walk_ordered(rt, formatter, text, value, &printer);
    } else {
        try walk_properties(rt, formatter, text, value, &printer);
    }
    if (printer.count == 0) {
        try append_object_name(rt, text, value);
        append_bytes(rt, text, "{}");
        return;
    }
    formatter.depth -= 1;
    if (printer.always_newline) {
        formatter.indent -|= 1;
        print_comma(rt, formatter, text);
        append_bytes(rt, text, "\n");
        write_indent(rt, formatter, text);
        append_bytes(rt, text, "}");
        formatter.line_length += 1;
    } else {
        formatter.line_length += 2;
        append_bytes(rt, text, " }");
    }
}

//
// Appends the short form of an object nested past the maximum depth, `[Object ...]` or its
// Symbol.toStringTag.
//
pub fn print_object_depth_exceeded(
    rt: *Runtime,
    formatter: *Formatter,
    text: *Text,
    value: Value,
) Thrown!void {
    if (formatter.single_line) {
        append_bytes(rt, text, " ");
    } else if (good_time_for_a_new_line(formatter)) {
        append_bytes(rt, text, "\n");
        write_indent(rt, formatter, text);
        reset_line(formatter);
    }
    var name = try name_of(rt, value);
    if (string.length_of(name) == 0) {
        name = runtime_state.name_value(rt, .Object);
    }
    mark(rt, formatter, text, "<r><cyan>[");
    append_text(rt, text, name);
    mark(rt, formatter, text, " ...]<r>");
}

//
// Returns whether an object's properties are plain: no index keys and no accessors, so Bun walks
// its structure, where strings and symbols keep one insertion order
// (canPerformFastPropertyEnumerationForIterationBun).
//
pub fn has_plain_properties(value: Value) bool {
    if (!value_module.is_object(value) or object.is_callable(value)) {
        return false;
    }
    switch (object_layout.class_of(value)) {
        .array,
        .arguments,
        .@"error",
        .string_wrapper,
        .regexp,
        .module_namespace,
        .proxy,
        .typed_array,
        .web_storage,
        => return false,
        else => {},
    }
    const table = object_layout.object_of(value).properties;
    if (table == 0) {
        return true;
    }
    const used = property_table.header_of(table).used;
    for (property_table.entries_of(table)[0..used]) |entry| {
        if (value_module.is_number(entry.key) or
            entry.attributes & property_table.attribute.accessor != 0)
        {
            return false;
        }
    }
    return true;
}

//
// Returns the string and symbol keys of an object's property table in one insertion order, or
// none for an object without properties.
//
pub fn table_keys(rt: *Runtime, value: Value) KeyList {
    var keys: KeyList = .{ .cell = 0, .count = 0 };
    const table = object_layout.object_of(value).properties;
    if (table == 0) {
        return keys;
    }
    const used = property_table.header_of(table).used;
    for (0..used) |position| {
        const key = property_table.entries_of(table)[position].key;
        if (value_module.is_string(key) or
            (value_module.is_symbol(key) and !symbol.is_private(key)))
        {
            object.append_key(rt, &keys, key);
        }
    }
    return keys;
}

//
// Returns whether a property walk ends before a prototype: at null and at Object.prototype and
// Function.prototype.
//
pub fn is_walk_end(rt: *Runtime, prototype: Value) bool {
    return !value_module.is_object(prototype) or
        prototype == runtime_state.intrinsic(rt, .object_prototype) or
        prototype == runtime_state.intrinsic(rt, .function_prototype);
}

//
// Prints an object's properties and those of up to five prototypes, each name once
// (forEachPropertyImpl): first the plain objects in their insertion order, then from the first
// that is not plain on, each one's index keys, strings and symbols, not enumerable ones too.
//
pub fn walk_properties(
    rt: *Runtime,
    formatter: *Formatter,
    text: *Text,
    value: Value,
    printer: *PropertyPrinter,
) Thrown!void {
    var current = value;
    var prototype_count: u32 = 0;
    var plain = has_plain_properties(value);
    if (plain and table_keys(rt, value).count == 0) {
        plain = false;
        const prototype = try object.get_prototype_of(rt, value);
        if (value_module.is_object(prototype)) {
            current = prototype;
            plain = has_plain_properties(prototype);
            prototype_count = 1;
        }
    }
    var seen: KeyList = .{ .cell = 0, .count = 0 };
    while (plain) {
        if (!try walk_plain(rt, formatter, text, value, current, &seen, printer)) {
            break;
        }
        prototype_count += 1;
        if (prototype_count > prototypes_max) {
            return;
        }
        const prototype = try object.get_prototype_of(rt, current);
        if (is_walk_end(rt, prototype)) {
            return;
        }
        current = prototype;
        plain = has_plain_properties(prototype);
    }
    while (!is_walk_end(rt, current) and prototype_count < prototypes_max) {
        prototype_count += 1;
        const keys = try object.own_property_keys(rt, current);
        for (0..keys.count) |position| {
            const key = object.keys_of(keys)[position];
            if (current != value and contains(seen, key)) {
                continue;
            }
            if (try walk_key(rt, formatter, text, value, key, printer)) {
                object.append_key(rt, &seen, key);
            }
        }
        if (object.is_callable(current) or
            current == runtime_state.intrinsic(rt, .global_object))
        {
            return;
        }
        current = try object.get_prototype_of(rt, current);
    }
}

//
// Returns whether a key list holds a key.
//
pub fn contains(keys: KeyList, key: Value) bool {
    return std.mem.indexOfScalar(Value, object.keys_of(keys), key) != null;
}

//
// Prints the properties of one plain object of the walk from `value`, which Bun reads from its
// structure. Returns whether there was one.
//
pub fn walk_plain(
    rt: *Runtime,
    formatter: *Formatter,
    text: *Text,
    value: Value,
    current: Value,
    seen: *KeyList,
    printer: *PropertyPrinter,
) Thrown!bool {
    const keys = table_keys(rt, current);
    var any = false;
    for (0..keys.count) |position| {
        const key = object.keys_of(keys)[position];
        if (key == runtime_state.name_value(rt, .constructor) or
            key == define.key_of(rt, "__proto__") or
            key == runtime_state.well_known_symbol(rt, .to_string_tag))
        {
            continue;
        }
        if (current != value) {
            if (key == define.key_of(rt, "__esModule") or contains(seen.*, key)) {
                continue;
            }
        }
        object.append_key(rt, seen, key);
        var descriptor: object.PropertyDescriptor = .{};
        if (!try object.get_own_property(rt, current, key, &descriptor)) {
            continue;
        }
        any = true;
        const property = property_value_of(&descriptor);
        try print_property(rt, formatter, text, key, property, printer);
    }
    return any;
}

//
// Returns the property value a descriptor holds.
//
pub fn property_value_of(descriptor: *const object.PropertyDescriptor) PropertyValue {
    if (object.is_accessor_descriptor(descriptor)) {
        return .{
            .is_accessor = true,
            .has_getter = descriptor.getter != undefined_value,
            .has_setter = descriptor.setter != undefined_value,
        };
    }
    return .{ .value = descriptor.value };
}

//
// Prints one property of an object that is found by key, on the object or its prototypes, and
// returns whether it is one the walk shows.
//
pub fn walk_key(
    rt: *Runtime,
    formatter: *Formatter,
    text: *Text,
    value: Value,
    key: Value,
    printer: *PropertyPrinter,
) Thrown!bool {
    if (key == runtime_state.name_value(rt, .constructor)) {
        return false;
    }
    var descriptor: object.PropertyDescriptor = .{};
    if (!try lookup(rt, value, key, &descriptor)) {
        return false;
    }
    if (descriptor.fields & object.descriptor_field.enumerable == 0) {
        if (key == define.key_of(rt, "__proto__") or key == define.key_of(rt, "__esModule") or
            key == runtime_state.well_known_symbol(rt, .to_string_tag))
        {
            return false;
        }
    }
    const property = property_value_of(&descriptor);
    try print_property(rt, formatter, text, key, property, printer);
    return true;
}

//
// Prints an object's own properties in the order of their names' code points
// (JSC__JSValue__forEachPropertyOrdered).
//
pub fn walk_ordered(
    rt: *Runtime,
    formatter: *Formatter,
    text: *Text,
    value: Value,
    printer: *PropertyPrinter,
) Thrown!void {
    const keys = try object.own_property_keys(rt, value);
    var names: KeyList = .{ .cell = 0, .count = 0 };
    for (0..keys.count) |position| {
        object.append_key(rt, &names, name_of_key(rt, object.keys_of(keys)[position]));
    }
    const gpa = runtime_state.system_allocator(rt);
    const order = gpa.alloc(usize, keys.count) catch {
        out_of_memory(rt);
    };
    defer gpa.free(order);
    for (order, 0..) |*position, index| {
        position.* = index;
    }
    const sorting: Sorting = .{ .rt = rt, .names = names };
    std.sort.heap(usize, order, sorting, Sorting.less);
    for (order) |position| {
        const key = object.keys_of(keys)[position];
        _ = try walk_key(rt, formatter, text, value, key, printer);
    }
}

//
// Orders the positions of a key list by their names, and equal names by position.
//
pub const Sorting = struct {
    rt: *Runtime,
    names: KeyList,

    //
    // Returns whether the name at `left` comes before the name at `right`.
    //
    pub fn less(sorting: Sorting, left: usize, right: usize) bool {
        const names = object.keys_of(sorting.names);
        return switch (string.compare(sorting.rt, names[left], names[right])) {
            .lt => true,
            .gt => false,
            .eq => left < right,
        };
    }
};

//
// Returns the text of a key: a string key itself, an index as its digits and a symbol's
// description.
//
pub fn name_of_key(rt: *Runtime, key: Value) Value {
    if (!value_module.is_symbol(key)) {
        return object.key_to_value(rt, key);
    }
    const description = symbol.description_of(key);
    if (description == undefined_value) {
        return string.string_from_latin1(rt, "");
    }
    return description;
}

//
// Appends one `key: value` of an object, after the brace for its first property or the comma for
// another (PropertyIteratorCtx::for_each).
//
pub fn print_property(
    rt: *Runtime,
    formatter: *Formatter,
    text: *Text,
    key: Value,
    property: PropertyValue,
    printer: *PropertyPrinter,
) Thrown!void {
    var result: TagResult = .{ .tag = .accessor };
    if (!property.is_accessor) {
        result = try nested_tag(rt, formatter, property.value);
    }
    if (printer.count == 0) {
        try open_object(rt, formatter, text, printer);
    } else {
        print_comma(rt, formatter, text);
        if (!formatter.single_line and
            (printer.always_newline or good_time_for_a_new_line(formatter)))
        {
            append_bytes(rt, text, "\n");
            write_indent(rt, formatter, text);
            reset_line(formatter);
        } else {
            space(rt, formatter, text);
        }
    }
    printer.count += 1;
    print_key(rt, formatter, text, key);
    if (property.is_accessor) {
        print_accessor(rt, formatter, text, property);
        return;
    }
    if (result.string_like) {
        mark(rt, formatter, text, "<r><green>");
    }
    try format(rt, formatter, text, result, property.value);
    if (result.string_like) {
        mark(rt, formatter, text, "<r>");
    }
}

//
// Appends an object's name and opening brace before its first property (handle_first_property).
//
pub fn open_object(
    rt: *Runtime,
    formatter: *Formatter,
    text: *Text,
    printer: *PropertyPrinter,
) Thrown!void {
    if (!object.is_callable(printer.parent)) {
        try append_object_name(rt, text, printer.parent);
    }
    if (!formatter.single_line) {
        printer.always_newline = true;
    }
    formatter.line_length = @as(u64, formatter.indent) * 2 + 1;
    formatter.indent += 1;
    formatter.depth += 1;
    if (formatter.single_line) {
        append_bytes(rt, text, "{ ");
    } else {
        append_bytes(rt, text, "{\n");
        write_indent(rt, formatter, text);
    }
}

//
// Appends a property's key and colon: an identifier as it is, another string in double quotes, a
// symbol in brackets (write_property_key).
//
pub fn print_key(rt: *Runtime, formatter: *Formatter, text: *Text, key: Value) void {
    const name = name_of_key(rt, key);
    const length = string.length_of(name);
    if (value_module.is_symbol(key)) {
        formatter.line_length += 1 + "[Symbol()]:".len + length;
        mark(rt, formatter, text, "<r><d>[<r><blue>Symbol(");
        append_text(rt, text, name);
        mark(rt, formatter, text, ")<r><d>]:<r> ");
        return;
    }
    if (!formatter.quote_keys and is_identifier(rt, name)) {
        formatter.line_length += length + 1;
        mark(rt, formatter, text, "<r>");
        append_text(rt, text, name);
        mark(rt, formatter, text, "<d>:<r> ");
        return;
    }
    formatter.line_length += length + 2;
    mark(rt, formatter, text, "<r><green>");
    if (is_utf16(rt, name)) {
        append_bytes(rt, text, "\"");
        append_text(rt, text, name);
        append_bytes(rt, text, "\"");
    } else {
        append_latin1_json(rt, text, name);
    }
    mark(rt, formatter, text, "<r><d>:<r> ");
}

//
// Returns whether a string prints as a key without quotes.
//
pub fn is_identifier(rt: *Runtime, name: Value) bool {
    const units = string.units_of(rt, name);
    if (units.latin1) |bytes| {
        return text_module.is_latin1_identifier(bytes);
    }
    return text_module.is_latin1_identifier(units.utf16.?);
}

//
// Appends `[Getter]`, `[Setter]` or `[Getter/Setter]`.
//
pub fn print_accessor(
    rt: *Runtime,
    formatter: *Formatter,
    text: *Text,
    property: PropertyValue,
) void {
    if (property.has_getter and property.has_setter) {
        mark(rt, formatter, text, "<cyan>[Getter/Setter]<r>");
    } else if (property.has_getter) {
        mark(rt, formatter, text, "<cyan>[Getter]<r>");
    } else if (property.has_setter) {
        mark(rt, formatter, text, "<cyan>[Setter]<r>");
    }
}

//
// Appends a Map or Set, or the empty braces of a WeakMap or WeakSet, which have no size
// (print_map_like and print_set).
//
pub fn print_collection(
    rt: *Runtime,
    formatter: *Formatter,
    text: *Text,
    value: Value,
) Thrown!void {
    const class = object_layout.class_of(value);
    const size = try node_shared.property(rt, value, "size");
    const length = try conversions.to_int32(rt, size);
    const quote_strings = formatter.quote_strings;
    formatter.quote_strings = true;
    defer formatter.quote_strings = quote_strings;
    const name: []const u8 = switch (class) {
        .map => "Map",
        .weak_map => "WeakMap",
        .set => "Set",
        else => "WeakSet",
    };
    if (length == 0) {
        append_bytes(rt, text, name);
        append_bytes(rt, text, " {}");
        return;
    }
    if (formatter.depth > formatter.max_depth) {
        return print_depth_exceeded(rt, formatter, text, name);
    }
    append_bytes(rt, text, name);
    append_bytes(rt, text, "(");
    inspect_module.append_number(rt, text, @floatFromInt(length));
    append_bytes(rt, text, ") {");
    if (formatter.single_line) {
        append_bytes(rt, text, " ");
    } else {
        append_bytes(rt, text, "\n");
    }
    formatter.indent += 1;
    formatter.depth += 1;
    const count = try print_entries(rt, formatter, text, value, class == .map);
    formatter.indent -= 1;
    formatter.depth -= 1;
    if (formatter.single_line) {
        if (count > 0) {
            append_bytes(rt, text, " ");
        }
    } else {
        write_indent(rt, formatter, text);
    }
    append_bytes(rt, text, "}");
}

//
// Appends the entries of a collection through its iterator: `key: value` when `is_map` is set.
// Returns how many there were.
//
pub fn print_entries(
    rt: *Runtime,
    formatter: *Formatter,
    text: *Text,
    value: Value,
    is_map: bool,
) Thrown!u64 {
    const record = try iteration.get_iterator(rt, value, false);
    errdefer iteration.close_on_throw(rt, record);
    var count: u64 = 0;
    while (true) {
        const entry = try iteration.step(rt, record);
        if (entry == value_module.empty_value) {
            return count;
        }
        if (!formatter.single_line) {
            write_indent(rt, formatter, text);
        } else if (count > 0) {
            print_comma(rt, formatter, text);
            append_bytes(rt, text, " ");
        }
        if (is_map) {
            const key = try object.get_property(rt, entry, object.index_key(0));
            const item = try object.get_property(rt, entry, object.index_key(1));
            try format(rt, formatter, text, try nested_tag(rt, formatter, key), key);
            append_bytes(rt, text, ": ");
            try format(rt, formatter, text, try nested_tag(rt, formatter, item), item);
        } else {
            try format(rt, formatter, text, try nested_tag(rt, formatter, entry), entry);
        }
        count += 1;
        if (!formatter.single_line) {
            print_comma(rt, formatter, text);
            append_bytes(rt, text, "\n");
        }
    }
}

//
// Appends a Map or Set iterator with the values it has left, which printing takes from it, as in
// Bun (print_map_iterator_like).
//
pub fn print_iterator(
    rt: *Runtime,
    formatter: *Formatter,
    text: *Text,
    value: Value,
    label: []const u8,
) Thrown!void {
    if (formatter.depth > formatter.max_depth) {
        return print_depth_exceeded(rt, formatter, text, label);
    }
    const quote_strings = formatter.quote_strings;
    formatter.quote_strings = true;
    defer formatter.quote_strings = quote_strings;
    append_bytes(rt, text, label);
    append_bytes(rt, text, " { ");
    formatter.indent += 1;
    formatter.depth += 1;
    const record = try iteration.get_iterator(rt, value, false);
    errdefer iteration.close_on_throw(rt, record);
    var count: u64 = 0;
    while (true) {
        const entry = try iteration.step(rt, record);
        if (entry == value_module.empty_value) {
            break;
        }
        if (!formatter.single_line) {
            append_bytes(rt, text, "\n");
            write_indent(rt, formatter, text);
        } else if (count > 0) {
            print_comma(rt, formatter, text);
            append_bytes(rt, text, " ");
        }
        try format(rt, formatter, text, try nested_tag(rt, formatter, entry), entry);
        count += 1;
        if (!formatter.single_line) {
            print_comma(rt, formatter, text);
        }
    }
    formatter.indent -= 1;
    formatter.depth -= 1;
    if (formatter.single_line) {
        if (count > 0 and std.mem.eql(u8, label, "MapIterator")) {
            append_bytes(rt, text, " ");
        }
    } else {
        if (count > 0) {
            append_bytes(rt, text, "\n");
        }
        write_indent(rt, formatter, text);
    }
    append_bytes(rt, text, "}");
}

//
// Returns the bytes an ArrayBuffer or DataView shows.
//
pub fn bytes_of_view(value: Value) []const u8 {
    if (object_layout.class_of(value) == .array_buffer) {
        return typed_array_buffer.bytes_of(typed_array_buffer.buffer_of(value));
    }
    const view = data_view.data_view_of(value);
    if (data_view.is_out_of_bounds(view)) {
        return "";
    }
    const bytes = typed_array_buffer.bytes_of(data_view.viewed_buffer(view));
    return bytes[view.byte_offset..][0..data_view.view_byte_length(view)];
}

//
// Returns whether a typed array is a Buffer: its constructor has node's Buffer name.
//
pub fn is_buffer(rt: *Runtime, value: Value) bool {
    const name = class_name(rt, value) catch {
        bun_error.clear_exception(rt);
        return false;
    };
    return string.equals_latin1(rt, name, "Buffer");
}

//
// Appends a typed array, ArrayBuffer or DataView: its name, length and up to 513 elements, bytes
// for the last two (print_typed_array).
//
pub fn print_typed_array(rt: *Runtime, formatter: *Formatter, text: *Text, value: Value) void {
    const gpa = runtime_state.system_allocator(rt);
    const class = object_layout.class_of(value);
    var name: []const u8 = "DataView";
    var length: u64 = 0;
    if (class == .typed_array) {
        const typed_array = typed_array_object.typed_array_of(value);
        const element_type = typed_array_object.element_type_of(typed_array);
        name = typed_array_elements.constructor_name(element_type);
        length = typed_array_object.length_of(typed_array);
        if (std.mem.eql(u8, name, "Uint8Array")) {
            const all = typed_array_buffer.bytes_of(typed_array_object.viewed_buffer(typed_array));
            const bytes = all[@min(all.len, typed_array.byte_offset)..][0..length];
            if (formatter.format_buffer_as_text and std.unicode.utf8ValidateSlice(bytes)) {
                mark(rt, formatter, text, "<r><green>");
                text_module.append_json_utf8(gpa, text, bytes) catch {
                    out_of_memory(rt);
                };
                mark(rt, formatter, text, "<r>");
                return;
            }
            if (is_buffer(rt, value)) {
                name = "Buffer";
            }
        }
    } else {
        length = bytes_of_view(value).len;
        if (class == .array_buffer) {
            name = "ArrayBuffer";
            if (typed_array_buffer.is_shared(typed_array_buffer.buffer_of(value))) {
                name = "SharedArrayBuffer";
            }
        }
    }
    append_bytes(rt, text, name);
    append_bytes(rt, text, "(");
    inspect_module.append_integer(rt, text, length);
    if (length == 0) {
        append_bytes(rt, text, ") []");
        return;
    }
    append_bytes(rt, text, ") [ ");
    const shown = @min(length, typed_elements_max + 1);
    for (0..shown) |index| {
        if (index > 0) {
            print_comma(rt, formatter, text);
            space(rt, formatter, text);
        }
        mark(rt, formatter, text, "<r><yellow>");
        append_view_element(rt, text, value, index);
        mark(rt, formatter, text, "<r>");
    }
    if (length > shown) {
        mark(rt, formatter, text, "<r><d>");
        if (std.mem.startsWith(u8, name, "Big")) {
            append_bytes(rt, text, "n");
        }
        append_bytes(rt, text, ", ... ");
        inspect_module.append_integer(rt, text, length - shown);
        mark(rt, formatter, text, " more<r>");
    }
    append_bytes(rt, text, " ]");
}

//
// Appends one element of a typed array, -0 as 0, or one byte of a buffer or view.
//
pub fn append_view_element(rt: *Runtime, text: *Text, value: Value, index: usize) void {
    if (object_layout.class_of(value) != .typed_array) {
        inspect_module.append_integer(rt, text, bytes_of_view(value)[index]);
        return;
    }
    const typed_array = typed_array_object.typed_array_of(value);
    const element = typed_array_object.get_element(rt, typed_array, @floatFromInt(index));
    if (value_module.is_number(element) and value_module.to_number_unchecked(element) == 0) {
        append_bytes(rt, text, "0");
        return;
    }
    inspect_module.append_primitive_text(rt, text, element);
}

test {
    _ = @import("bun-inspect.test.zig");
}
