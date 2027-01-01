//
// Formats values the way Node's util.inspect does with its default options (depth 2, break length
// 80, compact 3, at most 100 array items): console.log prints every argument that is not a string
// with it, and uncaught errors are printed with it. Also names values in error messages.
//

const std = @import("std");
const character_widths = @import("character-widths.zig");
const array = @import("array.zig");
const bigint = @import("bigint.zig");
const collections = @import("builtins/collections.zig");
const conversions = @import("conversions.zig");
const data_view = @import("builtins/data-view.zig");
const date = @import("builtins/date.zig");
const define = @import("builtins/define.zig");
const function_info = @import("function-info.zig");
const function_module = @import("function.zig");
const number_format = @import("number-format.zig");
const object = @import("object.zig");
const operators = @import("operators.zig");
const object_layout = @import("object-layout.zig");
const proxy = @import("proxy.zig");
const property_table = @import("property-table.zig");
const runtime_state = @import("runtime-state.zig");
const stack_limit = @import("stack-limit.zig");
const string = @import("string.zig");
const symbol = @import("symbol.zig");
const symbol_builtins = @import("builtins/symbol.zig");
const typed_array_buffer = @import("typed-array-buffer.zig");
const typed_array_elements = @import("typed-array-elements.zig");
const typed_array_object = @import("typed-array-object.zig");
const value_array = @import("value-array.zig");
const value_module = @import("value.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const ObjectClass = object_layout.ObjectClass;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;

//
// WTF-8 text that inspect builds, in memory from the runtime's system allocator.
//
pub const Text = std.ArrayList(u8);

//
// Node's default inspect options.
//
pub const break_length: u64 = 80;
pub const default_depth: u64 = 2;
pub const compact_levels: u64 = 3;
pub const array_items_max: u64 = 100;
pub const string_length_max: u64 = 10000;

//
// The state of one inspect call: the objects being formatted (for cycles), the objects found in
// cycles (their reference numbers), the indentation and the depth of the last formatted object.
//
pub const Context = struct {
    //
    // The objects whose formatting is in progress, outermost first.
    //
    seen: std.ArrayList(Value) = .empty,

    //
    // The objects a cycle leads back to; an object's reference number is its position plus one.
    //
    circular: std.ArrayList(Value) = .empty,

    //
    // The columns the current entry is indented by.
    //
    indentation: u64 = 0,

    //
    // The nesting level of the object formatted last (Node's ctx.currentDepth).
    //
    current_depth: u64 = 0,

    //
    // The deepest nesting level whose objects are shown in full.
    //
    depth: u64 = default_depth,

    //
    // Whether the depth option was null, which a custom inspect method sees as null.
    //
    depth_is_null: bool = false,

    //
    // A depth option below zero (node's events and errors give -1), which shows even the value
    // itself in its short form, as [EventEmitter], and which a custom inspect method sees.
    //
    depth_below_zero: ?f64 = null,

    //
    // Whether an object's util.inspect.custom method formats it (node's customInspect option).
    //
    custom_inspect: bool = true,

    //
    // The options util.inspect was given, with node's option names and the caller's other keys
    // under userOptions, which a custom inspect method sees; undefined for node's defaults.
    //
    options: Value = value_module.undefined_value,
};

//
// The option names a custom inspect method sees, with node's defaults (inspectDefaultOptions);
// depth and stylize come from the context.
//
pub const option_defaults = [_]struct { name: []const u8, value: Value }{
    .{ .name = "showHidden", .value = value_module.false_value },
    .{ .name = "depth", .value = value_module.undefined_value },
    .{ .name = "colors", .value = value_module.false_value },
    .{ .name = "customInspect", .value = value_module.true_value },
    .{ .name = "showProxy", .value = value_module.false_value },
    .{ .name = "maxArrayLength", .value = value_module.from_number(100) },
    .{ .name = "maxStringLength", .value = value_module.from_number(10000) },
    .{ .name = "breakLength", .value = value_module.from_number(80) },
    .{ .name = "compact", .value = value_module.from_number(3) },
    .{ .name = "sorted", .value = value_module.false_value },
    .{ .name = "getters", .value = value_module.false_value },
    .{ .name = "numericSeparator", .value = value_module.false_value },
};

//
// The kinds of entry lists reduce_to_single_string joins.
//
pub const ExtrasKind = enum {
    //
    // Entries of an object: `key: value`.
    //
    object_entries,

    //
    // Entries of an array: values, then the extra keys.
    //
    array_entries,
};

//
// Stops the program when the system allocator fails.
//
pub fn out_of_memory(rt: *Runtime) noreturn {
    runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
}

//
// Appends bytes to a text.
//
pub fn append_bytes(rt: *Runtime, text: *Text, bytes: []const u8) void {
    text.appendSlice(runtime_state.system_allocator(rt), bytes) catch {
        out_of_memory(rt);
    };
}

//
// Appends a byte `count` times to a text.
//
pub fn append_repeated(rt: *Runtime, text: *Text, byte: u8, count: u64) void {
    text.appendNTimes(runtime_state.system_allocator(rt), byte, count) catch {
        out_of_memory(rt);
    };
}

//
// Appends a string value's units as WTF-8.
//
pub fn append_string_units(rt: *Runtime, text: *Text, value: Value) void {
    string.append_utf8(rt, text, runtime_state.system_allocator(rt), value, false) catch {
        out_of_memory(rt);
    };
}

//
// Appends an unsigned integer in decimal.
//
pub fn append_integer(rt: *Runtime, text: *Text, integer: u64) void {
    var buffer: [24]u8 = undefined;
    const digits = std.fmt.bufPrint(&buffer, "{d}", .{integer}) catch unreachable;
    append_bytes(rt, text, digits);
}

//
// Returns the length JavaScript gives a WTF-8 text: its UTF-16 code units.
//
pub fn text_length(bytes: []const u8) u64 {
    var length: u64 = 0;
    for (bytes) |byte| {
        if (byte & 0xC0 != 0x80) {
            length += 1;
        }
        if (byte >= 0xF0) {
            length += 1;
        }
    }
    return length;
}

//
// Formats a value as Node's util.inspect with default options and appends it.
//
pub fn inspect(rt: *Runtime, text: *Text, value: Value) Thrown!void {
    var context: Context = .{};
    root_context(rt, &context);
    defer deinit_context(rt, &context);
    try format_value(rt, &context, text, value, 0);
}

//
// Formats a value with a depth limit and appends it (console.log's %s and %o use other depths).
//
pub fn inspect_with_depth(rt: *Runtime, text: *Text, value: Value, depth: u64) Thrown!void {
    var context: Context = .{ .depth = depth };
    root_context(rt, &context);
    defer deinit_context(rt, &context);
    try format_value(rt, &context, text, value, 0);
}

//
// Formats a value with node's default options but without calling util.inspect.custom methods, as
// V8's error messages name a value.
//
pub fn inspect_without_custom(rt: *Runtime, text: *Text, value: Value, depth: u64) Thrown!void {
    var context: Context = .{ .depth = depth, .custom_inspect = false };
    root_context(rt, &context);
    defer deinit_context(rt, &context);
    try format_value(rt, &context, text, value, 0);
}

//
// Formats a value with the options of util.inspect: an object with node's option names, whose
// depth (null for every level) and customInspect it reads, and which a custom inspect method sees.
//
pub fn inspect_with_options(rt: *Runtime, text: *Text, value: Value, options: Value) Thrown!void {
    var context: Context = .{ .options = options };
    root_context(rt, &context);
    defer deinit_context(rt, &context);
    if (value_module.is_object(options)) {
        const depth = try object.get_property(rt, options, define.key_of(rt, "depth"));
        context.depth_is_null = depth == value_module.null_value;
        context.depth = if (context.depth_is_null) std.math.maxInt(u64) else depth_limit_of(depth);
        if (value_module.is_number(depth) and value_module.to_number_unchecked(depth) < 0) {
            context.depth_below_zero = value_module.to_number_unchecked(depth);
        }
        const custom = try object.get_property(rt, options, define.key_of(rt, "customInspect"));
        context.custom_inspect = custom == value_module.undefined_value or conversions.to_boolean(custom);
    }
    try format_value(rt, &context, text, value, 0);
}

//
// Returns the depth limit a depth option gives: node's 2 for anything but a number, 0 for a
// negative number or NaN, every level for Infinity or a number past u64's range, and otherwise
// the number rounded down.
//
pub fn depth_limit_of(depth: Value) u64 {
    if (!value_module.is_number(depth)) {
        return default_depth;
    }
    const number = value_module.to_number_unchecked(depth);
    if (std.math.isNan(number) or number <= 0) {
        return 0;
    }
    if (number >= 18446744073709551615.0) {
        return std.math.maxInt(u64);
    }
    return @intFromFloat(@floor(number));
}

//
// inspect(value, options): util.inspect as the runtime gives it to a custom inspect method when
// no program module loaded node:util, reading the options as inspect_with_options does.
//
pub fn inspect_function(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    const gpa = runtime_state.system_allocator(rt);
    var text: Text = .empty;
    defer text.deinit(gpa);
    try inspect_with_options(rt, &text, define.argument(call, 0), define.argument(call, 1));
    return string.string_from_wtf8(rt, text.items);
}

//
// stylize(text): node's stylizeNoColor, which a custom inspect method gets in its options to
// style a piece of text; it gives the text unchanged.
//
pub fn stylize_no_color(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    _ = rt;
    return define.argument(call, 0);
}

//
// Makes the objects an inspect context's lists hold roots, until deinit_context. A getter or
// a custom inspect method can give an object that only the lists hold while its formatting
// allocates.
//
pub fn root_context(rt: *Runtime, context: *Context) void {
    runtime_state.root_values(rt, &context.seen.items);
    runtime_state.root_values(rt, &context.circular.items);
}

//
// Stops the lists of an inspect context made roots by root_context being roots, and frees
// them.
//
pub fn deinit_context(rt: *Runtime, context: *Context) void {
    runtime_state.unroot_values(rt, &context.circular.items);
    runtime_state.unroot_values(rt, &context.seen.items);
    const gpa = runtime_state.system_allocator(rt);
    context.seen.deinit(gpa);
    context.circular.deinit(gpa);
}

//
// formatValue: a primitive as formatPrimitive does, an object seen higher up as a cycle
// reference, any other object through format_raw.
//
pub fn format_value(rt: *Runtime, context: *Context, text: *Text, value: Value, recurse_times: u64) Thrown!void {
    if (!value_module.is_object(value)) {
        return format_primitive(rt, context, text, value);
    }
    // A proxy is shown as its target inside Proxy(...), so no trap runs.
    var target = value;
    var proxies: u64 = 0;
    while (object_layout.class_of(target) == .proxy) {
        const inner = proxy.target_of(target);
        if (inner == value_module.null_value) {
            __append_repeated_text(rt, text, "Proxy(", proxies);
            append_bytes(rt, text, "<Revoked Proxy>");
            __append_repeated_text(rt, text, ")", proxies);
            return;
        }
        target = inner;
        proxies += 1;
    }
    if (context.custom_inspect and try format_custom(rt, context, text, value, target, recurse_times)) {
        return;
    }
    __append_repeated_text(rt, text, "Proxy(", proxies);
    defer __append_repeated_text(rt, text, ")", proxies);
    for (context.seen.items) |seen| {
        if (seen == target) {
            append_bytes(rt, text, "[Circular *");
            append_integer(rt, text, circular_index(rt, context, target));
            append_bytes(rt, text, "]");
            return;
        }
    }
    return format_raw(rt, context, text, target, recurse_times);
}

//
// Appends `piece` `count` times.
//
pub fn __append_repeated_text(rt: *Runtime, text: *Text, piece: []const u8, count: u64) void {
    for (0..count) |_| {
        append_bytes(rt, text, piece);
    }
}

//
// Node's hook for custom inspection: when the object (a proxy's target, without a trap) has a
// function at Symbol.for("nodejs.util.inspect.custom") that is not util.inspect and the object is
// not a prototype, calls it on the object with the depth left, the options and util.inspect. A
// string it returns is the text, with each line after the first indented as the entry is; any
// other value but the object itself is formatted in its place. Returns whether it wrote the text.
//
pub fn format_custom(rt: *Runtime, context: *Context, text: *Text, value: Value, target: Value, recurse_times: u64) Thrown!bool {
    const key = symbol_builtins.registered_symbol(rt, string.string_from_latin1(rt, "nodejs.util.inspect.custom"));
    const custom = try object.get_property(rt, target, key);
    if (!object.is_callable(custom) or custom == rt.inspect_function) {
        return false;
    }
    var descriptor: object.PropertyDescriptor = .{};
    if (try object.get_own_property(rt, target, define.key_of(rt, "constructor"), &descriptor) and
        object.is_data_descriptor(&descriptor) and value_module.is_object(descriptor.value))
    {
        if (try object.get_property(rt, descriptor.value, define.key_of(rt, "prototype")) == target) {
            return false;
        }
    }
    var depth = value_module.null_value;
    if (!context.depth_is_null) {
        const limit: f64 = context.depth_below_zero orelse if (context.depth == std.math.maxInt(u64)) std.math.inf(f64) else @floatFromInt(context.depth);
        depth = value_module.from_number(limit - @as(f64, @floatFromInt(recurse_times)));
    }
    const options = try custom_options(rt, context, value != target or !__inherits_object_prototype(rt, target));
    var inspect_value = rt.inspect_function;
    if (inspect_value == value_module.undefined_value) {
        inspect_value = define.create_function(rt, inspect_function, define.key_of(rt, "inspect"), 2);
    }
    const result = try function_module.call(rt, custom, value, &.{ depth, options, inspect_value });
    if (result == value) {
        return false;
    }
    if (!value_module.is_string(result)) {
        try format_value(rt, context, text, result, recurse_times);
        return true;
    }
    const gpa = runtime_state.system_allocator(rt);
    var lines: Text = .empty;
    defer lines.deinit(gpa);
    append_string_units(rt, &lines, result);
    for (lines.items) |byte| {
        append_bytes(rt, text, &.{byte});
        if (byte == '\n') {
            append_repeated(rt, text, ' ', context.indentation);
        }
    }
    return true;
}

//
// Returns whether Object.prototype is on an object's prototype chain, as `value instanceof Object`
// finds for an object that is not a proxy.
//
pub fn __inherits_object_prototype(rt: *Runtime, value: Value) bool {
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    var current = object_layout.object_of(value).prototype;
    var steps: u64 = 0;
    while (value_module.is_object(current) and steps < 100000) : (steps += 1) {
        if (current == object_prototype) {
            return true;
        }
        if (object_layout.class_of(current) == .proxy) {
            return false;
        }
        current = object_layout.object_of(current).prototype;
    }
    return false;
}

//
// The options object a custom inspect method gets, as node's getUserOptions makes it: stylize and
// node's option names, from the options util.inspect was given or else node's defaults, then the
// caller's other option keys. For a proxy or an object that does not inherit from Object, which
// node treats as coming from another context, the object has no prototype, keeps only primitive
// values, and gets a stylize with no prototype last.
//
pub fn custom_options(rt: *Runtime, context: *const Context, cross_context: bool) Thrown!Value {
    const prototype = if (cross_context) value_module.null_value else runtime_state.intrinsic(rt, .object_prototype);
    const options = object.create_object(rt, prototype);
    const given = context.options;
    const has_given = value_module.is_object(given);
    var stylize = value_module.undefined_value;
    if (has_given) {
        stylize = try object.get_property(rt, given, define.key_of(rt, "stylize"));
    }
    if (stylize == value_module.undefined_value or cross_context) {
        stylize = define.create_function(rt, stylize_no_color, define.key_of(rt, "stylizeNoColor"), 1);
    }
    if (cross_context) {
        object_layout.object_of(stylize).prototype = value_module.null_value;
    } else {
        try object.create_data_property_or_throw(rt, options, define.key_of(rt, "stylize"), stylize);
    }
    for (option_defaults) |option| {
        const key = define.key_of(rt, option.name);
        var value = option.value;
        if (has_given) {
            value = try object.get_property(rt, given, key);
        } else if (std.mem.eql(u8, option.name, "depth")) {
            value = value_module.from_number(context.depth_below_zero orelse if (context.depth == std.math.maxInt(u64)) std.math.inf(f64) else @floatFromInt(context.depth));
        }
        try __add_option(rt, options, key, value, cross_context);
    }
    if (has_given) {
        const user_options = try object.get_property(rt, given, define.key_of(rt, "userOptions"));
        if (value_module.is_object(user_options)) {
            var keys = try object.own_property_keys(rt, user_options);
            for (object.keys_of(keys)) |key| {
                var descriptor: object.PropertyDescriptor = .{};
                if (!try object.get_own_property(rt, user_options, key, &descriptor)) {
                    continue;
                }
                if (descriptor.fields & object.descriptor_field.enumerable == 0) {
                    continue;
                }
                try __add_option(rt, options, key, try object.get_property(rt, user_options, key), cross_context);
            }
            keys.count = 0;
        }
    }
    if (cross_context) {
        try object.create_data_property_or_throw(rt, options, define.key_of(rt, "stylize"), stylize);
    }
    return options;
}

//
// Adds one option to a custom inspect method's options, leaving out an object or a function when
// they are for another context.
//
pub fn __add_option(rt: *Runtime, options: Value, key: Value, value: Value, cross_context: bool) Thrown!void {
    if (cross_context and value_module.is_object(value)) {
        _ = try object.delete(rt, options, key);
        return;
    }
    try object.create_data_property_or_throw(rt, options, key, value);
}

//
// Returns the reference number of an object a cycle leads to, numbering it on first use.
//
pub fn circular_index(rt: *Runtime, context: *Context, value: Value) u64 {
    for (context.circular.items, 0..) |known, position| {
        if (known == value) {
            return position + 1;
        }
    }
    context.circular.append(runtime_state.system_allocator(rt), value) catch {
        out_of_memory(rt);
    };
    return context.circular.items.len;
}

//
// formatPrimitive: strings quoted (and split at line breaks when long), -0, BigInts with `n`,
// symbols as Symbol(description).
//
pub fn format_primitive(rt: *Runtime, context: *Context, text: *Text, value: Value) Thrown!void {
    if (value_module.is_string(value)) {
        const length = string.length_of(value);
        const room = break_length -| context.indentation -| 4;
        if (length > 16 and length > room) {
            return __format_primitive_lines(rt, text, value, context.indentation);
        }
        return append_quoted(rt, text, value);
    }
    return append_primitive_text(rt, text, value);
}

//
// Appends a long nested string that has line breaks as quoted pieces joined with ` +` lines, as
// Node splits them after each line break.
//
pub fn __format_primitive_lines(rt: *Runtime, text: *Text, value: Value, indentation: u64) void {
    const units = string.units_of(rt, value);
    const length = string.units_length(units);
    var start: usize = 0;
    var pieces: u64 = 0;
    var position: usize = 0;
    while (position < length) {
        position += 1;
        if (string.unit_at(units, position - 1) != '\n' and position < length) {
            continue;
        }
        if (pieces > 0) {
            append_bytes(rt, text, " +\n");
            append_repeated(rt, text, ' ', indentation + 2);
        }
        const piece = string.substring(rt, value, @intCast(start), @intCast(position));
        append_quoted(rt, text, piece);
        pieces += 1;
        start = position;
    }
    assert(pieces >= 1);
}

//
// Appends a primitive other than a string as inspect prints it.
//
pub fn append_primitive_text(rt: *Runtime, text: *Text, value: Value) void {
    assert(!value_module.is_object(value));
    if (value_module.is_number(value)) {
        return append_number(rt, text, value_module.to_number_unchecked(value));
    }
    if (value_module.is_bigint(value)) {
        append_string_units(rt, text, bigint.to_string(rt, value, 10));
        append_bytes(rt, text, "n");
        return;
    }
    if (value_module.is_symbol(value)) {
        return append_symbol(rt, text, value);
    }
    if (value_module.is_string(value)) {
        return append_string_units(rt, text, value);
    }
    switch (value) {
        value_module.undefined_value => append_bytes(rt, text, runtime_state.label("undefined")),
        value_module.null_value => append_bytes(rt, text, "null"),
        value_module.true_value => append_bytes(rt, text, "true"),
        value_module.false_value => append_bytes(rt, text, "false"),
        else => append_bytes(rt, text, "<internal>"),
    }
}

//
// Appends a number as JavaScript prints it, with -0 as `-0`.
//
pub fn append_number(rt: *Runtime, text: *Text, number: f64) void {
    if (number == 0 and std.math.signbit(number)) {
        append_bytes(rt, text, "-0");
        return;
    }
    var buffer: [number_format.decimal_buffer_length]u8 = undefined;
    append_bytes(rt, text, number_format.format_number(&buffer, number));
}

//
// Appends `Symbol(description)`.
//
pub fn append_symbol(rt: *Runtime, text: *Text, value: Value) void {
    append_bytes(rt, text, "Symbol(");
    const description = symbol.description_of(value);
    if (description != value_module.undefined_value) {
        append_string_units(rt, text, description);
    }
    append_bytes(rt, text, ")");
}

//
// The escape sequence Node's strEscape writes for a code unit below 0xA0, or null when the unit
// is written as it is. The quote passed is the one the string is wrapped in.
//
pub fn escape_of(unit: u16, quote: u8) ?[]const u8 {
    const hex = "0123456789ABCDEF";
    _ = hex;
    switch (unit) {
        8 => return "\\b",
        9 => return "\\t",
        10 => return "\\n",
        12 => return "\\f",
        13 => return "\\r",
        '\\' => return "\\\\",
        else => {},
    }
    if (unit == '\'' and quote == '\'') {
        return "\\'";
    }
    return null;
}

//
// Appends a string in quotes, escaped like Node's strEscape: single quotes unless the string
// holds one, then double quotes, then backticks.
//
pub fn append_quoted(rt: *Runtime, text: *Text, value: Value) void {
    const units = string.units_of(rt, value);
    const total = string.units_length(units);
    var length = total;
    if (length > string_length_max) {
        length = string_length_max;
    }
    const quote = __append_quoted_quote(units, length);
    append_bytes(rt, text, &.{quote});
    var position: usize = 0;
    while (position < length) {
        const unit = string.unit_at(units, position);
        position += 1;
        if (escape_of(unit, quote)) |escape| {
            append_bytes(rt, text, escape);
            continue;
        }
        if (unit < 32 or (unit >= 0x7F and unit < 0xA0)) {
            var buffer: [4]u8 = undefined;
            const hex = std.fmt.bufPrint(&buffer, "\\x{X:0>2}", .{unit}) catch unreachable;
            append_bytes(rt, text, hex);
            continue;
        }
        if (unit >= 0xD800 and unit <= 0xDFFF) {
            if (unit <= 0xDBFF and position < length) {
                const low = string.unit_at(units, position);
                if (low >= 0xDC00 and low <= 0xDFFF) {
                    position += 1;
                    const code_point = 0x10000 + ((@as(u21, unit) - 0xD800) << 10) + (low - 0xDC00);
                    __append_quoted_code_point(rt, text, code_point);
                    continue;
                }
            }
            var buffer: [8]u8 = undefined;
            const hex = std.fmt.bufPrint(&buffer, "\\u{x}", .{unit}) catch unreachable;
            append_bytes(rt, text, hex);
            continue;
        }
        __append_quoted_code_point(rt, text, unit);
    }
    append_bytes(rt, text, &.{quote});
    if (total > length) {
        append_bytes(rt, text, "... ");
        append_integer(rt, text, total - length);
        append_bytes(rt, text, " more character");
        if (total - length > 1) {
            append_bytes(rt, text, "s");
        }
    }
}

//
// Picks the quote of a string: `'` unless it holds one; then `"` unless it holds one; then a
// backtick unless it holds one or `${`; else `'` with the quotes escaped.
//
pub fn __append_quoted_quote(units: string.Units, length: usize) u8 {
    var single = false;
    var double = false;
    var backtick = false;
    for (0..length) |position| {
        const unit = string.unit_at(units, position);
        single = single or unit == '\'';
        double = double or unit == '"';
        backtick = backtick or unit == '`';
        if (unit == '$' and position + 1 < length and string.unit_at(units, position + 1) == '{') {
            backtick = true;
        }
    }
    if (!single) {
        return '\'';
    }
    if (!double) {
        return '"';
    }
    if (!backtick) {
        return '`';
    }
    return '\'';
}

//
// Appends one code point as UTF-8.
//
pub fn __append_quoted_code_point(rt: *Runtime, text: *Text, code_point: u21) void {
    string.append_code_point(text, runtime_state.system_allocator(rt), code_point) catch {
        out_of_memory(rt);
    };
}

//
// Returns whether a key prints without quotes: /^[a-zA-Z_][a-zA-Z_0-9]*$/.
//
pub fn is_plain_key(rt: *Runtime, key: Value) bool {
    const units = string.units_of(rt, key);
    const length = string.units_length(units);
    if (length == 0) {
        return false;
    }
    for (0..length) |position| {
        const unit = string.unit_at(units, position);
        const letter = (unit >= 'a' and unit <= 'z') or (unit >= 'A' and unit <= 'Z') or unit == '_';
        const digit = unit >= '0' and unit <= '9';
        if (!letter and !(digit and position > 0)) {
            return false;
        }
    }
    return true;
}

//
// The parts of an object's printed form that format_raw decides before its entries.
//
pub const Frame = struct {
    //
    // Text before the opening brace, such as `[Function: f]` or an error's stack.
    //
    base: Text = .empty,

    //
    // The opening brace with its prefix, such as `Foo {` or `Array(3) [`.
    //
    open: Text = .empty,

    //
    // The closing brace.
    //
    close: u8 = '}',

    //
    // Whether the entries are array items.
    //
    extras: ExtrasKind = .object_entries,

    //
    // The class of the object.
    //
    class: ObjectClass = .ordinary,
};

//
// The entries of an object being formatted. Each is written straight into the output, on a line
// of its own, which is how an object that doesn't fit on one line prints. An object that does fit
// is short, so reduce_to_single_string writes it again on one line. That way the text of a value
// nested deeply is never copied from level to level.
//
pub const Entries = struct {
    //
    // The output.
    //
    text: *Text,

    //
    // Where the base text starts in the output.
    //
    base_start: usize,

    //
    // Where the opening brace starts, after the base text and its space.
    //
    brace_start: usize,

    //
    // Where the entries start, after the opening brace.
    //
    start: usize,

    //
    // The columns the object is indented by.
    //
    indentation: u64,

    //
    // Where each entry starts and ends in the output.
    //
    spans: std.ArrayList(struct { start: usize, end: usize }) = .empty,

    //
    // The number of entries.
    //
    pub fn count(self: *const Entries) usize {
        return self.spans.items.len;
    }

    //
    // The text of an entry.
    //
    pub fn entry_at(self: *const Entries, position: usize) []const u8 {
        const span = self.spans.items[position];
        return self.text.items[span.start..span.end];
    }

    //
    // The base text in front of the opening brace, without the space between them.
    //
    pub fn base(self: *const Entries) []const u8 {
        return self.text.items[self.base_start..@max(self.base_start, self.brace_start -| 1)];
    }

    //
    // Moves the brace and the entries on after text was inserted in front of the base text.
    //
    pub fn move_by(self: *Entries, length: usize) void {
        self.brace_start += length;
        self.start += length;
        for (self.spans.items) |*span| {
            span.start += length;
            span.end += length;
        }
    }
};

//
// formatRaw: formats an object's own entries inside its braces, or a short form when it has
// none or is deeper than the depth limit.
//
pub fn format_raw(rt: *Runtime, context: *Context, text: *Text, value: Value, recurse_times: u64) Thrown!void {
    const gpa = runtime_state.system_allocator(rt);
    const class = object_layout.class_of(value);
    var constructor = try constructor_name_of(rt, value);
    var tag = try string_tag_of(rt, value, constructor);
    if (tag) |tag_text| {
        if (__tag_qualifies_name(rt, tag_text, constructor)) {
            constructor = tag_text;
            tag = null;
        }
    }
    var keys = try own_enumerable_keys(rt, value, class);
    var frame: Frame = .{ .class = class };
    defer frame.base.deinit(gpa);
    defer frame.open.deinit(gpa);
    var key_count: u64 = keys.count;
    if (class == .@"error") {
        var extra: [4]Value = undefined;
        key_count += try error_extra_keys(rt, value, &extra);
    }
    if (try __format_raw_frame(rt, context, text, value, &frame, constructor, tag, key_count)) {
        return;
    }
    if (recurse_times > context.depth or context.depth_below_zero != null) {
        append_bytes(rt, text, "[");
        if (constructor) |name| {
            append_string_units(rt, text, name);
        } else {
            append_bytes(rt, text, "Object: null prototype");
        }
        append_bytes(rt, text, "]");
        return;
    }
    const level = recurse_times + 1;
    context.seen.append(gpa, value) catch {
        out_of_memory(rt);
    };
    context.current_depth = level;
    const indentation = context.indentation;
    const start = text.items.len;
    __append_base(rt, text, &frame);
    var entries: Entries = .{
        .text = text,
        .base_start = start,
        .brace_start = text.items.len - frame.open.items.len,
        .start = text.items.len,
        .indentation = indentation,
    };
    defer entries.spans.deinit(gpa);
    __format_raw_children(rt, context, &entries, value, class, object.keys_of(keys), level) catch {
        if (!is_stack_overflow(rt, rt.pending_exception)) {
            return error.Thrown;
        }
        // handleMaxCallStackSize.
        rt.pending_exception = value_module.undefined_value;
        _ = context.seen.pop();
        context.indentation = indentation;
        text.shrinkRetainingCapacity(start);
        var prefix: Text = .empty;
        defer prefix.deinit(gpa);
        __append_prefix(rt, &prefix, constructor, tag, runtime_state.label("Object"), null);
        append_bytes(rt, text, "[");
        append_bytes(rt, text, prefix.items[0 .. prefix.items.len - 1]);
        append_bytes(rt, text, ": Inspection interrupted prematurely. Maximum call stack size exceeded.]");
        return;
    };
    keys.count = 0;
    _ = context.seen.pop();
    for (context.circular.items, 0..) |known, position| {
        if (known == value) {
            var reference: Text = .empty;
            defer reference.deinit(gpa);
            append_bytes(rt, &reference, "<ref *");
            append_integer(rt, &reference, position + 1);
            append_bytes(rt, &reference, "> ");
            text.insertSlice(gpa, start, reference.items) catch {
                out_of_memory(rt);
            };
            entries.move_by(reference.items.len);
        }
    }
    try reduce_to_single_string(rt, context, &entries, &frame, level, value);
}

//
// The entries of an object: what its class adds, then its keys. The values inside it go through
// format_raw again, so a value nested too deeply runs out of stack here.
//
fn __format_raw_children(
    rt: *Runtime,
    context: *Context,
    entries: *Entries,
    value: Value,
    class: ObjectClass,
    keys: []const Value,
    level: u64,
) Thrown!void {
    try stack_limit.check_stack(rt);
    try format_entries(rt, context, entries, value, class, level);
    for (keys) |key| {
        const entry = begin_entry(rt, entries);
        try format_property(rt, context, entry, value, key, level, .object_entries);
        end_entry(entries);
    }
    if (class == .@"error") {
        // formatError pushes its extra keys after the enumerable ones.
        var extra: [4]Value = undefined;
        const count = try error_extra_keys(rt, value, &extra);
        for (extra[0..count]) |key| {
            const entry = begin_entry(rt, entries);
            try format_property(rt, context, entry, value, key, level, .object_entries);
            end_entry(entries);
        }
    }
}

//
// Node's isStackOverflowError: whether a thrown value is the RangeError of a stack overflow.
//
fn is_stack_overflow(rt: *Runtime, thrown: Value) bool {
    if (!object_layout.is_class(thrown, .@"error")) {
        return false;
    }
    const message = __data_property(rt, thrown, define.key_of(rt, "message"));
    return value_module.is_string(message) and string.equals_latin1(rt, message, "Maximum call stack size exceeded");
}

//
// Starts an entry on a line of its own in the output. Returns the output, for the caller to
// append the entry to before end_entry.
//
pub fn begin_entry(rt: *Runtime, entries: *Entries) *Text {
    if (entries.spans.items.len > 0) {
        append_bytes(rt, entries.text, ",");
    }
    append_bytes(rt, entries.text, "\n");
    append_repeated(rt, entries.text, ' ', entries.indentation + 2);
    const start = entries.text.items.len;
    entries.spans.append(runtime_state.system_allocator(rt), .{ .start = start, .end = start }) catch {
        out_of_memory(rt);
    };
    return entries.text;
}

//
// Ends the entry begin_entry started last, at the end of the output.
//
pub fn end_entry(entries: *Entries) void {
    entries.spans.items[entries.spans.items.len - 1].end = entries.text.items.len;
}

//
// Decides the braces and base text of an object from its class, constructor name and tag.
// Returns true when the short form was appended already (an object without entries).
//
pub fn __format_raw_frame(
    rt: *Runtime,
    context: *Context,
    text: *Text,
    value: Value,
    frame: *Frame,
    constructor: ?Value,
    tag: ?Value,
    key_count: u64,
) Thrown!bool {
    switch (frame.class) {
        .array, .arguments => {
            frame.extras = .array_entries;
            frame.close = ']';
            var length: u64 = 0;
            if (frame.class == .array) {
                length = array.length_of(value);
                if (!__is_name(rt, constructor, runtime_state.label("Array")) or tag != null) {
                    __append_prefix(rt, &frame.open, constructor, tag, runtime_state.label("Array"), length);
                }
            } else {
                length = @intFromFloat(try conversions.length_of_array_like(rt, value));
                append_bytes(rt, &frame.open, "[Arguments] ");
            }
            append_bytes(rt, &frame.open, "[");
            if (length == 0 and key_count == 0) {
                append_bytes(rt, text, frame.open.items);
                append_bytes(rt, text, "]");
                return true;
            }
            return false;
        },
        .map, .set => {
            const size = collection_size_of(value);
            if (frame.class == .map) {
                __append_prefix(rt, &frame.open, constructor, tag, runtime_state.label("Map"), size);
            } else {
                __append_prefix(rt, &frame.open, constructor, tag, runtime_state.label("Set"), size);
            }
            append_bytes(rt, &frame.open, "{");
            if (size == 0 and key_count == 0) {
                append_bytes(rt, text, frame.open.items);
                append_bytes(rt, text, "}");
                return true;
            }
            return false;
        },
        .map_iterator, .set_iterator => {
            append_bytes(rt, &frame.open, __iterator_brace(value, frame.class));
            return false;
        },
        .promise => {
            __append_prefix(rt, &frame.open, constructor, tag, runtime_state.label("Promise"), null);
            append_bytes(rt, &frame.open, "{");
            return false;
        },
        .module_namespace => {
            append_bytes(rt, &frame.open, "[Module: null prototype] {");
            return false;
        },
        .weak_map, .weak_set => {
            if (frame.class == .weak_map) {
                __append_prefix(rt, &frame.open, constructor, tag, runtime_state.label("WeakMap"), null);
            } else {
                __append_prefix(rt, &frame.open, constructor, tag, runtime_state.label("WeakSet"), null);
            }
            append_bytes(rt, &frame.open, "{");
            return false;
        },
        .typed_array => {
            frame.extras = .array_entries;
            frame.close = ']';
            const typed_array = typed_array_object.typed_array_of(value);
            const length = typed_array_object.length_of(typed_array);
            const fallback = typed_array_elements.constructor_name(typed_array_object.element_type_of(typed_array));
            __append_prefix(rt, &frame.open, constructor, tag, fallback, length);
            append_bytes(rt, &frame.open, "[");
            if (length == 0 and key_count == 0) {
                append_bytes(rt, text, frame.open.items);
                append_bytes(rt, text, "]");
                return true;
            }
            return false;
        },
        .array_buffer => {
            const shared = typed_array_buffer.is_shared(typed_array_buffer.buffer_of(value));
            __append_prefix(rt, &frame.open, constructor, tag, if (shared) runtime_state.label("SharedArrayBuffer") else runtime_state.label("ArrayBuffer"), null);
            append_bytes(rt, &frame.open, "{");
            return false;
        },
        .data_view => {
            __append_prefix(rt, &frame.open, constructor, tag, runtime_state.label("DataView"), null);
            append_bytes(rt, &frame.open, "{");
            return false;
        },
        .date, .regexp => {
            try __append_date_regexp_base(rt, &frame.base, value, frame.class, constructor, tag);
            append_bytes(rt, &frame.open, "{");
            if (key_count == 0) {
                append_bytes(rt, text, frame.base.items);
                return true;
            }
            return false;
        },
        else => {},
    }
    append_bytes(rt, &frame.open, "{");
    if (object.is_callable(value)) {
        try append_function_base(rt, &frame.base, value, constructor, tag);
    } else if (frame.class == .@"error") {
        try append_error_text(rt, context, &frame.base, value);
    } else if (__is_wrapper(frame.class)) {
        try append_wrapper_base(rt, &frame.base, value, constructor, tag);
    } else if (!__is_name(rt, constructor, runtime_state.label("Object")) or tag != null) {
        frame.open.clearRetainingCapacity();
        __append_prefix(rt, &frame.open, constructor, tag, runtime_state.label("Object"), null);
        append_bytes(rt, &frame.open, "{");
    }
    if (key_count > 0) {
        return false;
    }
    if (frame.base.items.len > 0) {
        append_bytes(rt, text, frame.base.items);
        return true;
    }
    append_bytes(rt, text, frame.open.items);
    append_bytes(rt, text, "}");
    return true;
}

//
// The base text of a Date (its ISO string, or "Invalid Date") or a RegExp (`/source/flags`),
// after the prefix when the constructor is not the built-in one or there is a tag.
//
pub fn __append_date_regexp_base(rt: *Runtime, text: *Text, value: Value, class: ObjectClass, constructor: ?Value, tag: ?Value) Thrown!void {
    var fallback: []const u8 = runtime_state.label("RegExp");
    if (class == .date) {
        fallback = runtime_state.label("Date");
    }
    if (!__is_name(rt, constructor, fallback) or tag != null) {
        __append_prefix(rt, text, constructor, tag, fallback, null);
    }
    if (class == .date) {
        const time = value_module.to_number_unchecked(object_layout.layout_of(object_layout.WrapperObject, value).primitive);
        append_string_units(rt, text, date.format_time(rt, time, .iso));
        return;
    }
    const source = try object.get_property(rt, value, define.key_of(rt, "source"));
    const flags = try object.get_property(rt, value, define.key_of(rt, "flags"));
    append_bytes(rt, text, "/");
    append_string_units(rt, text, try conversions.to_string(rt, source));
    append_bytes(rt, text, "/");
    append_string_units(rt, text, try conversions.to_string(rt, flags));
}

//
// Returns whether an object class is a primitive wrapper.
//
pub fn __is_wrapper(class: ObjectClass) bool {
    return switch (class) {
        .boolean_wrapper, .number_wrapper, .string_wrapper, .symbol_wrapper, .bigint_wrapper => true,
        else => false,
    };
}

//
// Returns whether a constructor name equals the given ASCII text.
//
pub fn __is_name(rt: *Runtime, name: ?Value, expected: []const u8) bool {
    const found = name orelse return false;
    return string.equals_latin1(rt, found, expected);
}

//
// getPrefix: `Name(size) [tag] `, or `[Fallback(size): null prototype] ` for an object without
// a constructor.
//
pub fn __append_prefix(rt: *Runtime, text: *Text, constructor: ?Value, tag: ?Value, fallback: []const u8, size: ?u64) void {
    if (constructor) |name| {
        append_string_units(rt, text, name);
        __append_prefix_size(rt, text, size);
        if (tag) |tag_text| {
            append_bytes(rt, text, " [");
            append_string_units(rt, text, tag_text);
            append_bytes(rt, text, "]");
        }
        append_bytes(rt, text, " ");
        return;
    }
    append_bytes(rt, text, "[");
    append_bytes(rt, text, fallback);
    __append_prefix_size(rt, text, size);
    append_bytes(rt, text, ": null prototype] ");
    if (tag) |tag_text| {
        if (!string.equals_latin1(rt, tag_text, fallback)) {
            append_bytes(rt, text, "[");
            append_string_units(rt, text, tag_text);
            append_bytes(rt, text, "] ");
        }
    }
}

//
// Appends `(size)` when a size is given.
//
pub fn __append_prefix_size(rt: *Runtime, text: *Text, size: ?u64) void {
    const count = size orelse return;
    append_bytes(rt, text, "(");
    append_integer(rt, text, count);
    append_bytes(rt, text, ")");
}

//
// getConstructorName: the name of the first `constructor` on the prototype chain that is a
// named function the object is an instance of, or null when the chain starts with null.
//
pub fn constructor_name_of(rt: *Runtime, value: Value) Thrown!?Value {
    var current = value;
    var first = true;
    var steps: u64 = 0;
    while (value_module.is_object(current) and steps < 10000) {
        steps += 1;
        var descriptor: object.PropertyDescriptor = .{};
        const key = runtime_state.name_value(rt, .constructor);
        if (try object.get_own_property(rt, current, key, &descriptor)) {
            const candidate = descriptor.value;
            if (object.is_data_descriptor(&descriptor) and object.is_callable(candidate)) {
                const name = try object.get_named(rt, candidate, .name);
                if (value_module.is_string(name) and string.length_of(name) > 0) {
                    if (try __is_instance(rt, value, candidate)) {
                        return name;
                    }
                }
            }
        }
        current = try object.get_prototype_of(rt, current);
        if (first and current == value_module.null_value) {
            return null;
        }
        first = false;
    }
    return runtime_state.name_value(rt, .Object);
}

//
// Returns whether `constructor.prototype` is on an object's prototype chain.
//
pub fn __is_instance(rt: *Runtime, value: Value, constructor: Value) Thrown!bool {
    const prototype = try object.get_named(rt, constructor, .prototype);
    if (!value_module.is_object(prototype)) {
        return false;
    }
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
// Node prints a tag such as `Intl.Collator` in place of the constructor name `Collator` when the
// tag ends with a dot followed by that name.
//
pub fn __tag_qualifies_name(rt: *Runtime, tag: Value, constructor: ?Value) bool {
    const name = constructor orelse return false;
    const tag_units = string.units_of(rt, tag);
    const name_units = string.units_of(rt, name);
    const tag_length = string.units_length(tag_units);
    const name_length = string.units_length(name_units);
    if (tag_length <= name_length) {
        return false;
    }
    const start = tag_length - name_length;
    if (string.unit_at(tag_units, start - 1) != '.') {
        return false;
    }
    for (0..name_length) |index| {
        if (string.unit_at(tag_units, start + index) != string.unit_at(name_units, index)) {
            return false;
        }
    }
    return true;
}

//
// Returns an object's Symbol.toStringTag when it is a non-empty string that is not an own
// enumerable property and differs from the constructor name, else null.
//
pub fn string_tag_of(rt: *Runtime, value: Value, constructor: ?Value) Thrown!?Value {
    const key = runtime_state.well_known_symbol(rt, .to_string_tag);
    const tag = try object.get(rt, value, key, value);
    if (!value_module.is_string(tag) or string.length_of(tag) == 0) {
        return null;
    }
    var descriptor: object.PropertyDescriptor = .{};
    if (try object.get_own_property(rt, value, key, &descriptor)) {
        if (descriptor.fields & object.descriptor_field.enumerable != 0) {
            return null;
        }
    }
    if (constructor) |name| {
        if (string.equals(rt, name, tag)) {
            return null;
        }
    }
    return tag;
}

//
// Returns the keys inspect shows as `key: value` entries: own enumerable string keys (indexes
// excluded for arrays, arguments and string wrappers), then own enumerable symbols.
//
pub fn own_enumerable_keys(rt: *Runtime, value: Value, class: ObjectClass) Thrown!object.KeyList {
    var all = try object.own_property_keys(rt, value);
    var shown: object.KeyList = .{ .cell = 0, .count = 0 };
    const skip_indexes = class == .array or class == .arguments or class == .string_wrapper or class == .typed_array;
    for (0..2) |pass| {
        for (object.keys_of(all)) |key| {
            if (value_module.is_symbol(key) != (pass == 1)) {
                continue;
            }
            if (skip_indexes and object.index_of_key(key) != null) {
                continue;
            }
            var descriptor: object.PropertyDescriptor = .{};
            if (!try object.get_own_property(rt, value, key, &descriptor)) {
                continue;
            }
            if (descriptor.fields & object.descriptor_field.enumerable == 0) {
                continue;
            }
            object.append_key(rt, &shown, key);
        }
    }
    all.count = 0;
    return shown;
}

//
// Formats the entries an object's class adds before its keys: array items with hole runs, map
// and set entries, a promise's state, an error's cause.
//
//
// formatError's extra keys: an error's own non-enumerable `cause`, `errors` (only when it is an
// array, as on an AggregateError), `error` and `suppressed` (as on a SuppressedError), which
// the enumerable keys leave out. Returns how many it wrote.
//
pub fn error_extra_keys(rt: *Runtime, value: Value, out: *[4]Value) Thrown!usize {
    const names = [_][]const u8{ "cause", "errors", "error", "suppressed" };
    var count: usize = 0;
    for (names) |name| {
        const key = object.key_from_bytes(rt, name);
        var descriptor: object.PropertyDescriptor = .{};
        if (!try object.get_own_property(rt, value, key, &descriptor)) {
            continue;
        }
        if (descriptor.fields & object.descriptor_field.enumerable != 0) {
            continue;
        }
        if (std.mem.eql(u8, name, "errors")) {
            // A getter that throws hides `errors`, as node's try/catch does.
            const errors_value = object.get_property(rt, value, key) catch {
                rt.pending_exception = value_module.undefined_value;
                rt.pending_is_return = 0;
                continue;
            };
            if (!object.is_array(errors_value)) {
                continue;
            }
        }
        out[count] = key;
        count += 1;
    }
    return count;
}

pub fn format_entries(rt: *Runtime, context: *Context, entries: *Entries, value: Value, class: ObjectClass, level: u64) Thrown!void {
    switch (class) {
        .array, .arguments => {
            return format_array_items(rt, context, entries, value, level);
        },
        .map, .set => {
            return format_collection(rt, context, entries, value, class, level);
        },
        .map_iterator, .set_iterator => {
            return format_collection_iterator(rt, context, entries, value, class, level);
        },
        .typed_array => {
            format_typed_array_items(rt, entries, value);
        },
        .array_buffer => {
            format_array_buffer_contents(rt, entries, value);
            const buffer = typed_array_buffer.buffer_of(value);
            const byte_length: u64 = if (typed_array_buffer.is_detached(buffer)) 0 else buffer.byte_length;
            try __append_hidden_entry(rt, context, entries, runtime_state.label("byteLength"), value_module.from_number(@floatFromInt(byte_length)), level);
        },
        .data_view => {
            const view = data_view.data_view_of(value);
            const out_of_bounds = data_view.is_out_of_bounds(view);
            const byte_length: u64 = if (out_of_bounds) 0 else data_view.view_byte_length(view);
            const byte_offset: u64 = if (out_of_bounds) 0 else view.byte_offset;
            try __append_hidden_entry(rt, context, entries, runtime_state.label("byteLength"), value_module.from_number(@floatFromInt(byte_length)), level);
            try __append_hidden_entry(rt, context, entries, runtime_state.label("byteOffset"), value_module.from_number(@floatFromInt(byte_offset)), level);
            try __append_hidden_entry(rt, context, entries, runtime_state.label("buffer"), view.buffer, level);
        },
        .weak_map, .weak_set => {
            const entry = begin_entry(rt, entries);
            append_bytes(rt, entry, "<items unknown>");
            end_entry(entries);
        },
        .promise => {
            const promise = object_layout.layout_of(object_layout.PromiseObject, value);
            const entry = begin_entry(rt, entries);
            if (promise.state == object_layout.promise_state.pending) {
                append_bytes(rt, entry, "<pending>");
            } else {
                if (promise.state == object_layout.promise_state.rejected) {
                    append_bytes(rt, entry, "<rejected> ");
                }
                context.indentation += 2;
                defer context.indentation -= 2;
                try format_value(rt, context, entry, promise.result, level);
            }
            end_entry(entries);
        },
        else => {},
    }
}

//
// formatArray: up to 100 items, runs of holes as `<n empty items>`, then `... n more items`.
//
pub fn format_array_items(rt: *Runtime, context: *Context, entries: *Entries, value: Value, level: u64) Thrown!void {
    var length: u64 = 0;
    if (object_layout.class_of(value) == .array) {
        length = array.length_of(value);
    } else {
        length = @intFromFloat(try conversions.length_of_array_like(rt, value));
    }
    var index: u64 = 0;
    while (index < length and entries.count() < array_items_max) {
        const key = object.key_from_number(rt, @floatFromInt(index));
        var descriptor: object.PropertyDescriptor = .{};
        if (!try object.get_own_property(rt, value, key, &descriptor)) {
            var holes: u64 = 1;
            while (index + holes < length) {
                const next = object.key_from_number(rt, @floatFromInt(index + holes));
                if (try object.get_own_property(rt, value, next, &descriptor)) {
                    break;
                }
                holes += 1;
            }
            const entry = begin_entry(rt, entries);
            append_bytes(rt, entry, "<");
            append_integer(rt, entry, holes);
            append_bytes(rt, entry, " empty item");
            if (holes > 1) {
                append_bytes(rt, entry, "s");
            }
            append_bytes(rt, entry, ">");
            end_entry(entries);
            index += holes;
            continue;
        }
        const entry = begin_entry(rt, entries);
        try format_property(rt, context, entry, value, key, level, .array_entries);
        end_entry(entries);
        index += 1;
    }
    if (index < length) {
        __append_more_items(rt, entries, length - index);
    }
}

//
// formatTypedArray: up to 100 elements as numbers (-0 as `-0`) or BigInts with `n`, then
// `... n more items`.
//
pub fn format_typed_array_items(rt: *Runtime, entries: *Entries, value: Value) void {
    const typed_array = typed_array_object.typed_array_of(value);
    const length = typed_array_object.length_of(typed_array);
    const shown = @min(length, array_items_max);
    for (0..shown) |index| {
        const entry = begin_entry(rt, entries);
        append_primitive_text(rt, entry, typed_array_object.get_element(rt, typed_array, @floatFromInt(index)));
        end_entry(entries);
    }
    if (shown < length) {
        __append_more_items(rt, entries, length - shown);
    }
}

//
// formatArrayBuffer: `[Uint8Contents]: <00 01 ...>` with at most 100 bytes and then
// `... n more bytes`, or `(detached)`.
//
pub fn format_array_buffer_contents(rt: *Runtime, entries: *Entries, value: Value) void {
    const buffer = typed_array_buffer.buffer_of(value);
    const entry = begin_entry(rt, entries);
    if (typed_array_buffer.is_detached(buffer)) {
        append_bytes(rt, entry, "(detached)");
        end_entry(entries);
        return;
    }
    const bytes = typed_array_buffer.bytes_of(buffer);
    const shown = @min(bytes.len, array_items_max);
    append_bytes(rt, entry, "[Uint8Contents]: <");
    for (bytes[0..shown], 0..) |byte, index| {
        if (index > 0) {
            append_bytes(rt, entry, " ");
        }
        const digits = "0123456789abcdef";
        append_bytes(rt, entry, &.{ digits[byte >> 4], digits[byte & 15] });
    }
    if (shown < bytes.len) {
        const remaining = bytes.len - shown;
        append_bytes(rt, entry, " ... ");
        append_integer(rt, entry, remaining);
        append_bytes(rt, entry, " more byte");
        if (remaining > 1) {
            append_bytes(rt, entry, "s");
        }
    }
    append_bytes(rt, entry, ">");
    end_entry(entries);
}

//
// Appends a `[name]: value` entry for a property node shows through a getter (byteLength,
// byteOffset, buffer).
//
pub fn __append_hidden_entry(rt: *Runtime, context: *Context, entries: *Entries, name: []const u8, child: Value, level: u64) Thrown!void {
    const entry = begin_entry(rt, entries);
    append_bytes(rt, entry, "[");
    append_bytes(rt, entry, name);
    append_bytes(rt, entry, "]: ");
    context.indentation += 2;
    defer context.indentation -= 2;
    try format_value(rt, context, entry, child, level);
    end_entry(entries);
}

//
// Appends the `... n more item(s)` entry that ends a list cut at 100 items.
//
pub fn __append_more_items(rt: *Runtime, entries: *Entries, remaining: u64) void {
    const entry = begin_entry(rt, entries);
    append_bytes(rt, entry, "... ");
    append_integer(rt, entry, remaining);
    append_bytes(rt, entry, " more item");
    if (remaining > 1) {
        append_bytes(rt, entry, "s");
    }
    end_entry(entries);
}

//
// Returns the number of live entries of a Map or Set.
//
pub fn collection_size_of(value: Value) u64 {
    return object_layout.layout_of(object_layout.CollectionObject, value).size;
}

//
// formatMap and formatSet: `key => value` or the value, for each live entry in order.
//
pub fn format_collection(rt: *Runtime, context: *Context, entries: *Entries, value: Value, class: ObjectClass, level: u64) Thrown!void {
    const collection = object_layout.layout_of(object_layout.CollectionObject, value);
    context.indentation += 2;
    defer context.indentation -= 2;
    var position: u64 = 0;
    var shown: u64 = 0;
    while (position < collection.used) {
        const pair = value_array.values_of(collection.entries)[position * 2 ..][0..2];
        position += 1;
        if (pair[0] == value_module.empty_value) {
            continue;
        }
        if (shown == array_items_max) {
            __append_more_items(rt, entries, collection.size - shown);
            return;
        }
        shown += 1;
        const entry = begin_entry(rt, entries);
        try format_value(rt, context, entry, pair[0], level);
        if (class == .map) {
            append_bytes(rt, entry, " => ");
            try format_value(rt, context, entry, pair[1], level);
        }
        end_entry(entries);
    }
}

//
// The opening brace of a Map or Set iterator: `[Map Entries] {` for an entries iterator (a Set's
// too), else `[Map Iterator] {` or `[Set Iterator] {`.
//
pub fn __iterator_brace(value: Value, class: ObjectClass) []const u8 {
    const iterator = object_layout.layout_of(collections.CollectionIteratorObject, value);
    const entries = iterator.kind == object_layout.iteration_kind.entries;
    if (class == .map_iterator) {
        return if (entries) "[Map Entries] {" else "[Map Iterator] {";
    }
    return if (entries) "[Set Entries] {" else "[Set Iterator] {";
}

//
// formatIterator: the entries a Map or Set iterator has left, without consuming them. An entries
// iterator prints each as `[ key, value ]`; at most 100 are shown.
//
pub fn format_collection_iterator(rt: *Runtime, context: *Context, entries: *Entries, value: Value, class: ObjectClass, level: u64) Thrown!void {
    const iterator = object_layout.layout_of(collections.CollectionIteratorObject, value);
    if (iterator.collection == value_module.undefined_value) {
        return;
    }
    const collection = object_layout.layout_of(object_layout.CollectionObject, iterator.collection);
    context.indentation += 2;
    defer context.indentation -= 2;
    var position: u64 = iterator.position;
    var shown: u64 = 0;
    while (position < collection.used) {
        const pair = value_array.values_of(collection.entries)[position * 2 ..][0..2];
        position += 1;
        if (pair[0] == value_module.empty_value) {
            continue;
        }
        if (shown == array_items_max) {
            var remaining: u64 = 0;
            var rest = position - 1;
            while (rest < collection.used) : (rest += 1) {
                if (value_array.values_of(collection.entries)[rest * 2] != value_module.empty_value) {
                    remaining += 1;
                }
            }
            __append_more_items(rt, entries, remaining);
            return;
        }
        shown += 1;
        const second = if (class == .set_iterator) pair[0] else pair[1];
        const entry = begin_entry(rt, entries);
        if (iterator.kind == object_layout.iteration_kind.entries) {
            append_bytes(rt, entry, "[ ");
            try format_value(rt, context, entry, pair[0], level);
            append_bytes(rt, entry, ", ");
            try format_value(rt, context, entry, second, level);
            append_bytes(rt, entry, " ]");
        } else if (iterator.kind == object_layout.iteration_kind.keys) {
            try format_value(rt, context, entry, pair[0], level);
        } else {
            try format_value(rt, context, entry, second, level);
        }
        end_entry(entries);
    }
}

//
// formatProperty: `key: value` with the key unquoted when it is an identifier or a symbol, in
// brackets when it is not enumerable, `[Getter]`/`[Setter]`/`[Getter/Setter]` for accessors.
// Array items print the value alone.
//
pub fn format_property(rt: *Runtime, context: *Context, entry: *Text, value: Value, key: Value, level: u64, extras: ExtrasKind) Thrown!void {
    var descriptor: object.PropertyDescriptor = .{};
    _ = try object.get_own_property(rt, value, key, &descriptor);
    if (extras != .array_entries) {
        append_property_key(rt, entry, key, descriptor.fields & object.descriptor_field.enumerable != 0);
        append_bytes(rt, entry, ": ");
    }
    if (object.is_accessor_descriptor(&descriptor)) {
        const has_getter = descriptor.getter != value_module.undefined_value;
        const has_setter = descriptor.setter != value_module.undefined_value;
        if (has_getter and has_setter) {
            append_bytes(rt, entry, "[Getter/Setter]");
        } else if (has_getter) {
            append_bytes(rt, entry, "[Getter]");
        } else if (has_setter) {
            append_bytes(rt, entry, "[Setter]");
        } else {
            append_bytes(rt, entry, runtime_state.label("undefined"));
        }
        return;
    }
    context.indentation += 2;
    defer context.indentation -= 2;
    try format_value(rt, context, entry, descriptor.value, level);
}

//
// Appends a property's key as formatProperty writes it.
//
pub fn append_property_key(rt: *Runtime, entry: *Text, key: Value, enumerable: bool) void {
    if (value_module.is_symbol(key)) {
        // Node 26 writes an enumerable symbol key as it is, `Symbol(name): value`, and a hidden
        // one in brackets, as it writes a hidden string key.
        if (!enumerable) {
            append_bytes(rt, entry, "[");
        }
        append_symbol(rt, entry, key);
        if (!enumerable) {
            append_bytes(rt, entry, "]");
        }
        return;
    }
    const name = object.key_to_value(rt, key);
    if (string.equals_latin1(rt, name, "__proto__")) {
        append_bytes(rt, entry, "['__proto__']");
    } else if (!enumerable) {
        append_bytes(rt, entry, "[");
        append_string_units(rt, entry, name);
        append_bytes(rt, entry, "]");
    } else if (is_plain_key(rt, name)) {
        append_string_units(rt, entry, name);
    } else {
        append_quoted(rt, entry, name);
    }
}

//
// reduceToSingleString: puts the entries on one line inside the braces when the nesting below is
// shallow and the line fits in the break length; else one entry per line, indented. Arrays of
// more than six short items are grouped in columns first.
//
// The entries are in the output already, each on its line.
//
pub fn reduce_to_single_string(rt: *Runtime, context: *Context, entries: *Entries, frame: *const Frame, level: u64, value: Value) Thrown!void {
    const text = entries.text;
    const entry_count = entries.count();
    if (frame.extras == .array_entries and entry_count > 6) {
        try group_array_elements(rt, context, entries, value);
    }
    if (context.current_depth - level < compact_levels and entry_count == entries.count()) {
        const start = entry_count + context.indentation + text_length(frame.open.items) + text_length(entries.base()) + 10;
        if (is_below_break_length(entries, start)) {
            var joined: Text = .empty;
            defer joined.deinit(runtime_state.system_allocator(rt));
            for (0..entry_count) |position| {
                if (position > 0) {
                    append_bytes(rt, &joined, ", ");
                }
                append_bytes(rt, &joined, entries.entry_at(position));
            }
            if (std.mem.indexOfScalar(u8, joined.items, '\n') == null) {
                text.shrinkRetainingCapacity(entries.start);
                append_bytes(rt, text, " ");
                append_bytes(rt, text, joined.items);
                append_bytes(rt, text, " ");
                append_bytes(rt, text, &.{frame.close});
                return;
            }
        }
    }
    append_bytes(rt, text, "\n");
    append_repeated(rt, text, ' ', context.indentation);
    append_bytes(rt, text, &.{frame.close});
}

//
// Appends `base ` (when there is a base) and the opening brace.
//
pub fn __append_base(rt: *Runtime, text: *Text, frame: *const Frame) void {
    if (frame.base.items.len > 0) {
        append_bytes(rt, text, frame.base.items);
        append_bytes(rt, text, " ");
    }
    append_bytes(rt, text, frame.open.items);
}

//
// isBelowBreakLength: whether the entries, their separators and `start` fit in the break length
// and the base has no line break.
//
pub fn is_below_break_length(entries: *const Entries, start: u64) bool {
    var total = entries.count() + start;
    if (total + entries.count() > break_length) {
        return false;
    }
    for (0..entries.count()) |position| {
        const entry = entries.entry_at(position);
        if (is_past_break_length(entry)) {
            return false;
        }
        total += text_length(entry);
        if (total > break_length) {
            return false;
        }
    }
    return std.mem.indexOfScalar(u8, entries.base(), '\n') == null;
}

//
// Whether a text has so many bytes that it must be longer than the break length, without reading
// it: a UTF-16 code unit takes at most three bytes in WTF-8.
//
pub fn is_past_break_length(bytes: []const u8) bool {
    return bytes.len > break_length * 3;
}

//
// getStringWidth: the terminal columns a text takes, as character-widths.zig counts them. Control
// characters take none.
//
pub fn display_width(bytes: []const u8) u64 {
    var width: u64 = 0;
    var index: usize = 0;
    while (index < bytes.len) {
        if (bytes[index] < 0x80) {
            width += @intFromBool(bytes[index] >= 32 and bytes[index] != 127);
            index += 1;
            continue;
        }
        const length = std.unicode.utf8ByteSequenceLength(bytes[index]) catch unreachable;
        const point = std.unicode.wtf8Decode(bytes[index..][0..length]) catch unreachable;
        width += if (point < 0xA0) 0 else character_widths.columns_of(point);
        index += length;
    }
    return width;
}

//
// groupArrayElements: lays short array items out in aligned columns (numbers padded on the
// left, others on the right), several per entry, as Node does for arrays of more than six.
//
pub fn group_array_elements(rt: *Runtime, context: *Context, entries: *Entries, value: Value) Thrown!void {
    const gpa = runtime_state.system_allocator(rt);
    var output_length = entries.count();
    const has_more = output_length > 0 and std.mem.startsWith(u8, entries.entry_at(output_length - 1), "... ") and output_length > array_items_max;
    if (has_more) {
        output_length -= 1;
    }
    const separator_space: u64 = 2;
    var total_length: u64 = 0;
    var max_length: u64 = 0;
    for (0..output_length) |position| {
        const length = display_width(entries.entry_at(position));
        total_length += length + separator_space;
        max_length = @max(max_length, length);
    }
    const actual_max = max_length + separator_space;
    const fits = actual_max * 3 + context.indentation < break_length;
    const ratio = @as(f64, @floatFromInt(total_length)) / @as(f64, @floatFromInt(actual_max));
    if (!fits or !(ratio > 5 or max_length <= 6)) {
        return;
    }
    const average = @as(f64, @floatFromInt(total_length)) / @as(f64, @floatFromInt(entries.count()));
    const average_bias = @sqrt(@as(f64, @floatFromInt(actual_max)) - average);
    const biased_max = @max(@as(f64, @floatFromInt(actual_max)) - 3 - average_bias, 1);
    const square = @round(@sqrt(2.5 * biased_max * @as(f64, @floatFromInt(output_length))) / biased_max);
    var columns: u64 = @intFromFloat(@max(square, 0));
    columns = @min(columns, (break_length - context.indentation) / actual_max);
    columns = @min(columns, compact_levels * 4);
    columns = @min(columns, 15);
    if (columns <= 1) {
        return;
    }
    var line_lengths: [15]u64 = @splat(0);
    for (0..columns) |column| {
        var position = column;
        while (position < output_length) : (position += columns) {
            line_lengths[column] = @max(line_lengths[column], display_width(entries.entry_at(position)));
        }
        line_lengths[column] += separator_space;
    }
    const pad_start = try __group_array_elements_numeric(rt, value, entries.count());
    var grouped: std.ArrayList(Text) = .empty;
    defer {
        for (grouped.items) |*line| {
            line.deinit(gpa);
        }
        grouped.deinit(gpa);
    }
    var row: u64 = 0;
    while (row < output_length) : (row += columns) {
        const end = @min(row + columns, output_length);
        var line: Text = .empty;
        for (row..end) |position| {
            const entry = entries.entry_at(position);
            var width = line_lengths[position - row];
            var piece_length = display_width(entry) + 2;
            if (position == end - 1) {
                if (!pad_start) {
                    append_bytes(rt, &line, entry);
                    break;
                }
                width -= separator_space;
                piece_length -= 2;
            }
            if (pad_start and width > piece_length) {
                append_repeated(rt, &line, ' ', width - piece_length);
            }
            append_bytes(rt, &line, entry);
            if (position != end - 1) {
                append_bytes(rt, &line, ", ");
            }
            if (!pad_start and width > piece_length) {
                append_repeated(rt, &line, ' ', width - piece_length);
            }
        }
        grouped.append(gpa, line) catch {
            out_of_memory(rt);
        };
    }
    if (has_more) {
        var line: Text = .empty;
        append_bytes(rt, &line, entries.entry_at(output_length));
        grouped.append(gpa, line) catch {
            out_of_memory(rt);
        };
    }
    entries.text.shrinkRetainingCapacity(entries.start);
    entries.spans.clearRetainingCapacity();
    for (grouped.items) |line| {
        append_bytes(rt, begin_entry(rt, entries), line.items);
        end_entry(entries);
    }
}

//
// Returns whether every item shown is a number or a BigInt (padded on the left).
//
pub fn __group_array_elements_numeric(rt: *Runtime, value: Value, count: u64) Thrown!bool {
    if (object_layout.class_of(value) == .typed_array) {
        return true;
    }
    if (object_layout.class_of(value) != .array) {
        return false;
    }
    for (0..count) |index| {
        const item = try object.get(rt, value, object.key_from_number(rt, @floatFromInt(index)), value);
        if (!value_module.is_number(item) and !value_module.is_bigint(item)) {
            return false;
        }
    }
    return true;
}

//
// getFunctionBase: `[Function: name]`, `[AsyncFunction: name]`, `[GeneratorFunction (anonymous)]`
// or `[class A extends B]`.
//
pub fn append_function_base(rt: *Runtime, text: *Text, value: Value, constructor: ?Value, tag: ?Value) Thrown!void {
    const name = try object.get_named(rt, value, .name);
    if (object_layout.object_of(value).header.flags & object_layout.object_flag.class_constructor != 0) {
        append_bytes(rt, text, "[class ");
        if (value_module.is_string(name) and string.length_of(name) > 0) {
            append_string_units(rt, text, name);
        } else {
            append_bytes(rt, text, "(anonymous)");
        }
        if (constructor != null and !__is_name(rt, constructor, runtime_state.label("Function"))) {
            append_bytes(rt, text, " [");
            append_string_units(rt, text, constructor.?);
            append_bytes(rt, text, "]");
        }
        if (constructor == null) {
            append_bytes(rt, text, " extends [null prototype]");
        } else {
            const parent = try object.get_prototype_of(rt, value);
            if (value_module.is_object(parent)) {
                const parent_name = try object.get_named(rt, parent, .name);
                if (value_module.is_string(parent_name) and string.length_of(parent_name) > 0) {
                    append_bytes(rt, text, " extends ");
                    append_string_units(rt, text, parent_name);
                }
            }
        }
        append_bytes(rt, text, "]");
        return;
    }
    var type_name: []const u8 = runtime_state.label("Function");
    if (object_layout.class_of(value) == .function) {
        const layout = object_layout.layout_of(object_layout.FunctionObject, value);
        if (layout.info != 0) {
            const kind = function_info.kind_of(@ptrFromInt(layout.info));
            if (function_info.is_generator_kind(kind)) {
                type_name = "GeneratorFunction";
            } else if (function_info.is_async_generator_kind(kind)) {
                type_name = "AsyncGeneratorFunction";
            } else if (function_info.is_async_kind(kind)) {
                type_name = "AsyncFunction";
            }
        }
    }
    append_bytes(rt, text, "[");
    append_bytes(rt, text, type_name);
    if (constructor == null) {
        append_bytes(rt, text, " (null prototype)");
    }
    if (value_module.is_string(name) and string.length_of(name) > 0) {
        append_bytes(rt, text, ": ");
        append_string_units(rt, text, name);
    } else {
        append_bytes(rt, text, " (anonymous)");
    }
    append_bytes(rt, text, "]");
    if (constructor) |constructor_name| {
        if (!string.equals_latin1(rt, constructor_name, type_name)) {
            append_bytes(rt, text, " ");
            append_string_units(rt, text, constructor_name);
        }
    }
    if (tag) |tag_text| {
        append_bytes(rt, text, " [");
        append_string_units(rt, text, tag_text);
        append_bytes(rt, text, "]");
    }
}

//
// formatError: the error's `stack` when it is a string (else Error.prototype.toString), in
// brackets when it has no stack lines, indented to the current entry.
//
pub fn append_error_text(rt: *Runtime, context: *Context, text: *Text, value: Value) Thrown!void {
    const gpa = runtime_state.system_allocator(rt);
    var stack = try object.get_named(rt, value, .stack);
    if (!value_module.is_string(stack)) {
        stack = try errors_header(rt, value);
    }
    var raw: Text = .empty;
    defer raw.deinit(gpa);
    append_string_units(rt, &raw, stack);
    const has_frames = std.mem.indexOf(u8, raw.items, "\n    at") != null;
    if (!has_frames) {
        append_bytes(rt, text, "[");
    }
    for (raw.items) |byte| {
        append_bytes(rt, text, &.{byte});
        if (byte == '\n') {
            append_repeated(rt, text, ' ', context.indentation);
        }
    }
    if (!has_frames) {
        append_bytes(rt, text, "]");
    }
}

//
// Returns Error.prototype.toString of an error object without its stack: `Name: message`.
//
pub fn errors_header(rt: *Runtime, value: Value) Thrown!Value {
    var name = try object.get_named(rt, value, .name);
    if (name == value_module.undefined_value) {
        name = runtime_state.name_value(rt, .Error);
    }
    name = try conversions.to_string(rt, name);
    var message = try object.get_named(rt, value, .message);
    if (message == value_module.undefined_value) {
        return name;
    }
    message = try conversions.to_string(rt, message);
    if (string.length_of(message) == 0) {
        return name;
    }
    if (string.length_of(name) == 0) {
        return message;
    }
    const with_separator = try string.concat(rt, name, string.string_from_latin1(rt, ": "));
    return string.concat(rt, with_separator, message);
}

//
// getBoxedBase: `[Number: 3]`, `[String: 'abc']`, with the constructor and tag when they differ
// from the primitive's type.
//
pub fn append_wrapper_base(rt: *Runtime, text: *Text, value: Value, constructor: ?Value, tag: ?Value) Thrown!void {
    const primitive = object_layout.layout_of(object_layout.WrapperObject, value).primitive;
    var type_name: []const u8 = runtime_state.label("Number");
    switch (object_layout.class_of(value)) {
        .boolean_wrapper => type_name = runtime_state.label("Boolean"),
        .string_wrapper => type_name = runtime_state.label("String"),
        .symbol_wrapper => type_name = runtime_state.label("Symbol"),
        .bigint_wrapper => type_name = runtime_state.label("BigInt"),
        else => {},
    }
    append_bytes(rt, text, "[");
    append_bytes(rt, text, type_name);
    if (constructor == null) {
        append_bytes(rt, text, " (null prototype)");
    } else if (!string.equals_latin1(rt, constructor.?, type_name)) {
        append_bytes(rt, text, " (");
        append_string_units(rt, text, constructor.?);
        append_bytes(rt, text, ")");
    }
    append_bytes(rt, text, ": ");
    if (value_module.is_string(primitive)) {
        append_quoted(rt, text, primitive);
    } else {
        append_primitive_text(rt, text, primitive);
    }
    append_bytes(rt, text, "]");
    if (tag) |tag_text| {
        append_bytes(rt, text, " [");
        append_string_units(rt, text, tag_text);
        append_bytes(rt, text, "]");
    }
}

//
// Appends a short description of a value for an error message, as V8 names values: a string in
// double quotes, another primitive as it prints, a function as `function name`... V8 prints the
// source text of a function; the runtime prints its name. An object prints as `#<Name>`.
//
pub fn append_message_value(rt: *Runtime, text: *Text, value: Value) void {
    if (value_module.is_string(value)) {
        append_bytes(rt, text, "\"");
        append_string_units(rt, text, value);
        append_bytes(rt, text, "\"");
        return;
    }
    if (!value_module.is_object(value)) {
        return append_primitive_text(rt, text, value);
    }
    if (object.is_callable(value)) {
        var name = runtime_state.name_value(rt, .empty);
        var descriptor: object.PropertyDescriptor = .{};
        const key = runtime_state.name_value(rt, .name);
        if (object.ordinary_get_own_property(rt, value, key, &descriptor)) {
            name = descriptor.value;
        }
        if (value_module.is_string(name) and string.length_of(name) > 0) {
            append_string_units(rt, text, name);
        } else {
            append_bytes(rt, text, "function");
        }
        return;
    }
    const class = object_layout.class_of(value);
    if (class == .array) {
        return;
    }
    append_bytes(rt, text, "#<");
    const constructor = constructor_name_of(rt, value) catch {
        rt.pending_exception = value_module.undefined_value;
        append_bytes(rt, text, "Object>");
        return;
    };
    if (constructor) |name| {
        append_string_units(rt, text, name);
    } else {
        append_bytes(rt, text, runtime_state.label("Object"));
    }
    append_bytes(rt, text, ">");
}

//
// V8's NoSideEffectsToMaybeString, the text some messages give a value, such as the key of a
// property read from null: a primitive as String gives it (a symbol as Symbol(description)), a
// function as its source, an error as "name: message", and an object whose toString is
// Object.prototype.toString as #<Constructor>. Returns false, writing nothing, for any other
// object, which V8 then names some other way or leaves out. It reads only data properties, so it
// runs no getter and no proxy trap.
//
pub fn append_side_effect_free_maybe_string(rt: *Runtime, text: *Text, value: Value) bool {
    if (!value_module.is_object(value)) {
        if (value_module.is_number(value) and value_module.to_number_unchecked(value) == 0) {
            append_bytes(rt, text, "0");
            return true;
        }
        if (value_module.is_bigint(value)) {
            append_string_units(rt, text, bigint.to_string(rt, value, 10));
            return true;
        }
        append_primitive_text(rt, text, value);
        return true;
    }
    const class = object_layout.class_of(value);
    if (object.is_callable(value) and class != .proxy) {
        append_function_source(rt, text, value);
        return true;
    }
    const to_string = __data_property(rt, value, object.key_from_bytes(rt, "toString"));
    const error_to_string = __data_property(rt, runtime_state.intrinsic(rt, .error_prototype), object.key_from_bytes(rt, "toString"));
    if (class == .@"error" or to_string == error_to_string) {
        const name = __data_property(rt, value, runtime_state.name_value(rt, .name));
        const message = __data_property(rt, value, object.key_from_bytes(rt, "message"));
        const has_name = value_module.is_string(name) and string.length_of(name) > 0;
        const has_message = value_module.is_string(message) and string.length_of(message) > 0;
        if (has_name) {
            append_string_units(rt, text, name);
        }
        if (has_name and has_message) {
            append_bytes(rt, text, ": ");
        }
        if (has_message) {
            append_string_units(rt, text, message);
        }
        return true;
    }
    const object_to_string = __data_property(rt, runtime_state.intrinsic(rt, .object_prototype), object.key_from_bytes(rt, "toString"));
    if (to_string == object_to_string) {
        const constructor = __data_property(rt, value, runtime_state.name_value(rt, .constructor));
        if (object.is_callable(constructor)) {
            const name = __data_property(rt, constructor, runtime_state.name_value(rt, .name));
            if (value_module.is_string(name) and string.length_of(name) > 0) {
                append_bytes(rt, text, "#<");
                append_string_units(rt, text, name);
                append_bytes(rt, text, ">");
                return true;
            }
        }
    }
    return false;
}

//
// V8's NoSideEffectsToString, the text some messages give a value, such as DisposableStack's
// "x is not a function": what append_side_effect_free_maybe_string writes, else, for an object it
// has no text for, `[object Tag]` with the object's toStringTag or its kind.
//
pub fn append_side_effect_free_string(rt: *Runtime, text: *Text, value: Value) void {
    if (append_side_effect_free_maybe_string(rt, text, value)) {
        return;
    }
    const class = object_layout.class_of(value);
    append_bytes(rt, text, "[object ");
    const tag = __data_property(rt, value, runtime_state.well_known_symbol(rt, .to_string_tag));
    if (value_module.is_string(tag)) {
        append_string_units(rt, text, tag);
    } else {
        append_bytes(rt, text, switch (class) {
            .array => runtime_state.label("Array"),
            .arguments => "Arguments",
            .@"error" => runtime_state.label("Error"),
            .date => runtime_state.label("Date"),
            .regexp => runtime_state.label("RegExp"),
            .boolean_wrapper => runtime_state.label("Boolean"),
            .number_wrapper => runtime_state.label("Number"),
            .string_wrapper => runtime_state.label("String"),
            .typed_array => typed_array_elements.constructor_name(typed_array_object.element_type_of(typed_array_object.typed_array_of(value))),
            else => if (object.is_callable(value)) runtime_state.label("Function") else runtime_state.label("Object"),
        });
    }
    append_bytes(rt, text, "]");
}

//
// V8's NoSideEffectsToString of a function: its source text, with the middle of a text longer
// than 128 units cut to "...<omitted>...", else `function name() { [native code] }` (or
// `class name { }`) for a function without source.
//
fn append_function_source(rt: *Runtime, text: *Text, value: Value) void {
    if (object_layout.class_of(value) == .function) {
        if (function_module.info_of(value)) |info| {
            if (function_info.source_of(info)) |source| {
                const whole = string.string_from_wtf8(rt, source);
                const length = string.length_of(whole);
                if (length <= 128) return append_string_units(rt, text, whole);
                append_string_units(rt, text, string.substring(rt, whole, 0, 111));
                append_bytes(rt, text, "...<omitted>...");
                return append_string_units(rt, text, string.substring(rt, whole, length - 2, length));
            }
        }
    }
    if (object_layout.class_of(value) == .bound_function) {
        return append_bytes(rt, text, "function () { [native code] }");
    }
    const name = __data_property(rt, value, runtime_state.name_value(rt, .name));
    const flags = object_layout.object_of(value).header.flags;
    const is_class = flags & object_layout.object_flag.class_constructor != 0;
    append_bytes(rt, text, if (is_class) "class " else "function ");
    if (value_module.is_string(name)) append_string_units(rt, text, name);
    append_bytes(rt, text, if (is_class) " { }" else "() { [native code] }");
}

//
// V8's GetDataProperty: a data property found along the prototype chain without running a
// getter or a proxy trap; undefined for an accessor, a proxy or a missing property.
//
pub fn __data_property(rt: *Runtime, value: Value, key: Value) Value {
    var current = value;
    var steps: u64 = 0;
    while (value_module.is_object(current) and steps < 10000) : (steps += 1) {
        if (object_layout.class_of(current) == .proxy) {
            return value_module.undefined_value;
        }
        var descriptor: object.PropertyDescriptor = .{};
        if (object.ordinary_get_own_property(rt, current, key, &descriptor)) {
            if (object.is_data_descriptor(&descriptor)) {
                return descriptor.value;
            }
            return value_module.undefined_value;
        }
        current = object_layout.object_of(current).prototype;
    }
    return value_module.undefined_value;
}

//
// identicalSequenceRange(a, b) of lib/internal/util/inspect.js: [len, i] for the first
// entry i of `a` from which more than three entries in a row also stand in `b`, from the
// first place b holds a[i], with more than three entries of b left there; [0, 0] when
// there is none. `a` and `b` are arrays, read with Get and compared with
// ArrayPrototypeIndexOf and ===, as node's are.
//
pub fn identical_sequence_range(rt: *Runtime, a: Value, b: Value) Thrown!Value {
    const array_builtins = @import("builtins/array.zig");
    const node_shared = @import("builtins/node-shared.zig");
    const a_length = try conversions.to_number(rt, try node_shared.property(rt, a, "length"));
    const b_length = try conversions.to_number(rt, try node_shared.property(rt, b, "length"));
    var i: f64 = 0;
    while (i < a_length - 3) : (i += 1) {
        const entry = try object.get_property(rt, a, try conversions.to_property_key(rt, value_module.from_number(i)));
        const found = try node_shared.call_primordial(rt, array_builtins.index_of, b, &.{entry});
        const pos = value_module.to_number_unchecked(found);
        if (pos != -1) {
            const rest = b_length - pos;
            if (rest > 3) {
                var len: f64 = 1;
                const max_len = @min(a_length - i, rest);
                while (max_len > len and operators.strictly_equal(
                    rt,
                    try object.get_property(rt, a, try conversions.to_property_key(rt, value_module.from_number(i + len))),
                    try object.get_property(rt, b, try conversions.to_property_key(rt, value_module.from_number(pos + len))),
                )) {
                    len += 1;
                }
                if (len > 3) {
                    return array.create_array_from(rt, &.{ value_module.from_number(len), value_module.from_number(i) });
                }
            }
        }
    }
    return array.create_array_from(rt, &.{ value_module.from_number(0), value_module.from_number(0) });
}

test {
    _ = @import("inspect.test.zig");
}
