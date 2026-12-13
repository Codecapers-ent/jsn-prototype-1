//
// The console object of Node: log, info and debug write to standard output, error and warn to
// standard error, each line formatted the way Node's util.format formats its arguments.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const inspect = @import("../inspect.zig");
const json = @import("json.zig");
const number_format = @import("../number-format.zig");
const object = @import("../object.zig");
const platform_module = @import("../platform.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;

//
// Installs the console object as the global `console`.
//
pub fn install(rt: *Runtime) void {
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    const console = object.create_object(rt, object_prototype);
    define.set_intrinsic(rt, .console_object, console);
    const log = define.define_method(rt, console, "log", console_log, 0);
    define.set_intrinsic(rt, .console_log, log);
    _ = define.define_method(rt, console, "info", console_log, 0);
    _ = define.define_method(rt, console, "debug", console_log, 0);
    _ = define.define_method(rt, console, "error", console_error, 0);
    _ = define.define_method(rt, console, "warn", console_error, 0);
    _ = define.define_method(rt, console, "trace", console_trace, 0);
    _ = define.define_method(rt, console, "assert", console_assert, 0);
    _ = define.define_method(rt, console, "dir", console_dir, 0);
    _ = define.define_method(rt, console, "table", console_log, 0);
    _ = define.define_method(rt, console, "group", console_group, 0);
    _ = define.define_method(rt, console, "groupCollapsed", console_group, 0);
    _ = define.define_method(rt, console, "groupEnd", console_group_end, 0);
    _ = define.define_method(rt, console, "count", console_count, 0);
    _ = define.define_method(rt, console, "countReset", console_count_reset, 0);
    const global = runtime_state.intrinsic(rt, .global_object);
    const configurable_writable = property_table.attribute.writable | property_table.attribute.configurable;
    define.define_value(rt, global, "console", console, configurable_writable);
    assert(value_module.is_object(console));
}

//
// console.log, console.info and console.debug.
//
pub fn console_log(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try write_line(rt, .standard_output, call.arguments);
    return undefined_value;
}

//
// console.error and console.warn.
//
pub fn console_error(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try write_line(rt, .standard_error, call.arguments);
    return undefined_value;
}

//
// The columns console.group indents each line by (two per open group). One runtime runs per
// process, so the console's state lives here.
//
pub var group_indentation: u64 = 0;

//
// console.count's counter of each label.
//
pub var counters: std.StringHashMapUnmanaged(u64) = .empty;

//
// console.trace: "Trace: " and the formatted arguments, to standard error.
//
pub fn console_trace(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    var text: inspect.Text = .empty;
    defer text.deinit(runtime_state.system_allocator(rt));
    inspect.append_bytes(rt, &text, "Trace");
    if (call.arguments.len > 0) {
        inspect.append_bytes(rt, &text, ": ");
        try format_arguments(rt, &text, call.arguments);
    }
    write_text(rt, .standard_error, text.items);
    return undefined_value;
}

//
// console.assert: nothing when the first argument is truthy, else "Assertion failed" and the
// other arguments to standard error (a string message follows a colon).
//
pub fn console_assert(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (call.arguments.len > 0 and conversions.to_boolean(call.arguments[0])) {
        return undefined_value;
    }
    var text: inspect.Text = .empty;
    defer text.deinit(runtime_state.system_allocator(rt));
    inspect.append_bytes(rt, &text, "Assertion failed");
    if (call.arguments.len > 1) {
        const rest = call.arguments[1..];
        if (value_module.is_string(rest[0])) {
            inspect.append_bytes(rt, &text, ": ");
        } else {
            inspect.append_bytes(rt, &text, " ");
        }
        try format_arguments(rt, &text, rest);
    }
    write_text(rt, .standard_error, text.items);
    return undefined_value;
}

//
// console.dir: the first argument inspected, strings quoted, to standard output.
//
pub fn console_dir(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    var text: inspect.Text = .empty;
    defer text.deinit(runtime_state.system_allocator(rt));
    var value = undefined_value;
    if (call.arguments.len > 0) {
        value = call.arguments[0];
    }
    try inspect.inspect(rt, &text, value);
    write_text(rt, .standard_output, text.items);
    return undefined_value;
}

//
// console.group and console.groupCollapsed: logs the arguments, if any, then indents later
// lines by two more columns.
//
pub fn console_group(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (call.arguments.len > 0) {
        try write_line(rt, .standard_output, call.arguments);
    }
    group_indentation += 2;
    return undefined_value;
}

//
// console.groupEnd: indents later lines by two columns less.
//
pub fn console_group_end(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    _ = call;
    if (group_indentation >= 2) {
        group_indentation -= 2;
    }
    return undefined_value;
}

//
// console.count: "<label>: <calls so far>" for the label (default "default").
//
pub fn console_count(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    var label: inspect.Text = .empty;
    const gpa = runtime_state.system_allocator(rt);
    defer label.deinit(gpa);
    try __append_label(rt, &label, call.arguments);
    var count: u64 = 1;
    if (counters.getPtr(label.items)) |known| {
        known.* += 1;
        count = known.*;
    } else {
        const key = gpa.dupe(u8, label.items) catch inspect.out_of_memory(rt);
        counters.put(gpa, key, 1) catch inspect.out_of_memory(rt);
    }
    inspect.append_bytes(rt, &label, ": ");
    inspect.append_integer(rt, &label, count);
    write_text(rt, .standard_output, label.items);
    return undefined_value;
}

//
// console.countReset: sets the label's counter back to zero, or warns that it has none.
//
pub fn console_count_reset(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    var label: inspect.Text = .empty;
    defer label.deinit(runtime_state.system_allocator(rt));
    try __append_label(rt, &label, call.arguments);
    if (counters.getPtr(label.items)) |known| {
        known.* = 0;
        return undefined_value;
    }
    var warning: inspect.Text = .empty;
    defer warning.deinit(runtime_state.system_allocator(rt));
    inspect.append_bytes(rt, &warning, "Warning: Count for '");
    inspect.append_bytes(rt, &warning, label.items);
    inspect.append_bytes(rt, &warning, "' does not exist");
    write_text(rt, .standard_error, warning.items);
    return undefined_value;
}

//
// Appends a count label: the first argument as a string, "default" when it is missing or
// undefined.
//
pub fn __append_label(rt: *Runtime, label: *inspect.Text, arguments: []const Value) Thrown!void {
    if (arguments.len == 0 or arguments[0] == undefined_value) {
        inspect.append_bytes(rt, label, "default");
        return;
    }
    const name = try conversions.to_string(rt, arguments[0]);
    inspect.append_string_units(rt, label, name);
}

//
// Formats the arguments as one line, indented by console.group, and writes it to `stream`.
//
pub fn write_line(rt: *Runtime, stream: platform_module.Stream, arguments: []const Value) Thrown!void {
    var text: inspect.Text = .empty;
    defer text.deinit(runtime_state.system_allocator(rt));
    try format_arguments(rt, &text, arguments);
    write_text(rt, stream, text.items);
}

//
// Writes formatted text and a line break to `stream` in one write, every line indented by the
// open groups. A failed write (a full disk, a closed pipe) ends the program with exit code 1, since
// the program's output is lost.
//
pub fn write_text(rt: *Runtime, stream: platform_module.Stream, bytes: []const u8) void {
    var line: inspect.Text = .empty;
    defer line.deinit(runtime_state.system_allocator(rt));
    inspect.append_repeated(rt, &line, ' ', group_indentation);
    for (bytes, 0..) |byte, position| {
        inspect.append_bytes(rt, &line, bytes[position .. position + 1]);
        if (byte == '\n') {
            inspect.append_repeated(rt, &line, ' ', group_indentation);
        }
    }
    inspect.append_bytes(rt, &line, "\n");
    if (!platform_module.write_bytes(&rt.platform, stream, line.items)) {
        platform_module.exit_process(&rt.platform, 1);
    }
}

//
// util.format: when the first argument is a string, its %s %d %i %f %j %o %O %c and %%
// directives take the next arguments; every remaining argument follows, a space before each,
// strings as they are and other values inspected.
//
pub fn format_arguments(rt: *Runtime, text: *inspect.Text, arguments: []const Value) Thrown!void {
    var next: usize = 0;
    if (arguments.len > 0 and value_module.is_string(arguments[0])) {
        next = 1;
        if (arguments.len == 1) {
            inspect.append_string_units(rt, text, arguments[0]);
        } else {
            next = try __format_directives(rt, text, arguments);
        }
    }
    while (next < arguments.len) : (next += 1) {
        if (next > 0) {
            inspect.append_bytes(rt, text, " ");
        }
        const value = arguments[next];
        if (value_module.is_string(value)) {
            inspect.append_string_units(rt, text, value);
        } else {
            try inspect.inspect(rt, text, value);
        }
    }
}

//
// Expands the directives of the format string arguments[0]; returns the index of the first
// argument no directive took.
//
pub fn __format_directives(rt: *Runtime, text: *inspect.Text, arguments: []const Value) Thrown!usize {
    var format: inspect.Text = .empty;
    const gpa = runtime_state.system_allocator(rt);
    defer format.deinit(gpa);
    inspect.append_string_units(rt, &format, arguments[0]);
    var next: usize = 1;
    var position: usize = 0;
    const bytes = format.items;
    while (position < bytes.len) {
        const byte = bytes[position];
        if (byte != '%' or position + 1 >= bytes.len) {
            inspect.append_bytes(rt, text, bytes[position .. position + 1]);
            position += 1;
            continue;
        }
        const directive = bytes[position + 1];
        if (directive == '%') {
            inspect.append_bytes(rt, text, "%");
            position += 2;
            continue;
        }
        const known = std.mem.indexOfScalar(u8, "sdifjoOc", directive) != null;
        if (!known or next >= arguments.len) {
            inspect.append_bytes(rt, text, bytes[position .. position + 1]);
            position += 1;
            continue;
        }
        try __format_directive(rt, text, directive, arguments[next]);
        next += 1;
        position += 2;
    }
    return next;
}

//
// Appends one argument as a format directive takes it.
//
pub fn __format_directive(rt: *Runtime, text: *inspect.Text, directive: u8, value: Value) Thrown!void {
    switch (directive) {
        's' => {
            if (value_module.is_string(value)) {
                inspect.append_string_units(rt, text, value);
            } else if (value_module.is_object(value)) {
                try inspect.inspect_with_depth(rt, text, value, 0);
            } else if (value_module.is_symbol(value)) {
                inspect.append_symbol(rt, text, value);
            } else {
                try inspect.inspect(rt, text, value);
            }
        },
        'd' => {
            if (value_module.is_bigint(value)) {
                try inspect.inspect(rt, text, value);
            } else if (value_module.is_symbol(value)) {
                inspect.append_bytes(rt, text, "NaN");
            } else {
                inspect.append_number(rt, text, try conversions.to_number(rt, value));
            }
        },
        'i', 'f' => {
            if (value_module.is_bigint(value) and directive == 'i') {
                try inspect.inspect(rt, text, value);
                return;
            }
            if (value_module.is_symbol(value)) {
                inspect.append_bytes(rt, text, "NaN");
                return;
            }
            var digits: inspect.Text = .empty;
            defer digits.deinit(runtime_state.system_allocator(rt));
            inspect.append_string_units(rt, &digits, try conversions.to_string(rt, value));
            if (directive == 'i') {
                inspect.append_number(rt, text, parse_integer_prefix(digits.items));
            } else {
                inspect.append_number(rt, text, parse_float_prefix(digits.items));
            }
        },
        'j' => {
            try __append_json(rt, text, value);
        },
        'o' => {
            try inspect.inspect_with_depth(rt, text, value, 4);
        },
        'O' => {
            try inspect.inspect(rt, text, value);
        },
        'c' => {},
        else => unreachable,
    }
}

//
// %j: JSON.stringify of the value, "undefined" when it gives undefined, "[Circular]" when the
// value holds a cycle.
//
pub fn __append_json(rt: *Runtime, text: *inspect.Text, value: Value) Thrown!void {
    const arguments = [_]Value{value};
    const call: NativeCall = .{
        .callee = undefined_value,
        .this = undefined_value,
        .arguments = &arguments,
        .new_target = undefined_value,
    };
    const result = json.stringify(rt, &call) catch |failure| {
        if (__is_circular_error(rt)) {
            rt.pending_exception = undefined_value;
            inspect.append_bytes(rt, text, "[Circular]");
            return;
        }
        return failure;
    };
    if (value_module.is_string(result)) {
        inspect.append_string_units(rt, text, result);
    } else {
        inspect.append_bytes(rt, text, "undefined");
    }
}

//
// Whether the pending exception is the TypeError JSON.stringify throws on a cycle.
//
pub fn __is_circular_error(rt: *Runtime) bool {
    const exception = rt.pending_exception;
    if (!value_module.is_object(exception)) {
        return false;
    }
    const message_value = object.get_named(rt, exception, .message) catch return false;
    if (!value_module.is_string(message_value)) {
        return false;
    }
    var message: inspect.Text = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    inspect.append_string_units(rt, &message, message_value);
    return std.mem.indexOf(u8, message.items, "circular") != null;
}

//
// White space parseInt and parseFloat skip before the number.
//
pub fn __skip_space(bytes: []const u8) usize {
    var position: usize = 0;
    while (position < bytes.len and std.mem.indexOfScalar(u8, " \t\n\r\x0b\x0c", bytes[position]) != null) {
        position += 1;
    }
    return position;
}

//
// parseInt(text) with no radix: an optional sign, then hex digits after 0x or decimal digits;
// NaN when no digit follows.
//
pub fn parse_integer_prefix(bytes: []const u8) f64 {
    var position = __skip_space(bytes);
    var sign: f64 = 1;
    if (position < bytes.len and (bytes[position] == '-' or bytes[position] == '+')) {
        if (bytes[position] == '-') {
            sign = -1;
        }
        position += 1;
    }
    var radix: u8 = 10;
    const rest = bytes[position..];
    if (rest.len >= 2 and rest[0] == '0' and (rest[1] == 'x' or rest[1] == 'X')) {
        radix = 16;
        position += 2;
    }
    const start = position;
    while (position < bytes.len and std.fmt.charToDigit(bytes[position], radix) != error.InvalidCharacter) {
        position += 1;
    }
    if (position == start) {
        return std.math.nan(f64);
    }
    return sign * number_format.parse_integer_digits(bytes[start..position], radix);
}

//
// parseFloat(text): the longest prefix that is a decimal literal or Infinity, with an optional
// sign; NaN when there is none.
//
pub fn parse_float_prefix(bytes: []const u8) f64 {
    const start = __skip_space(bytes);
    var position = start;
    var sign: f64 = 1;
    if (position < bytes.len and (bytes[position] == '-' or bytes[position] == '+')) {
        if (bytes[position] == '-') {
            sign = -1;
        }
        position += 1;
    }
    if (std.mem.startsWith(u8, bytes[position..], "Infinity")) {
        return sign * std.math.inf(f64);
    }
    const digits_start = position;
    var digit_count: usize = __count_digits(bytes[position..]);
    position += digit_count;
    if (position < bytes.len and bytes[position] == '.') {
        const fraction = __count_digits(bytes[position + 1 ..]);
        if (fraction > 0 or digit_count > 0) {
            position += 1 + fraction;
            digit_count += fraction;
        }
    }
    if (digit_count == 0) {
        return std.math.nan(f64);
    }
    if (position < bytes.len and (bytes[position] == 'e' or bytes[position] == 'E')) {
        var exponent = position + 1;
        if (exponent < bytes.len and (bytes[exponent] == '-' or bytes[exponent] == '+')) {
            exponent += 1;
        }
        const exponent_digits = __count_digits(bytes[exponent..]);
        if (exponent_digits > 0) {
            position = exponent + exponent_digits;
        }
    }
    const number = std.fmt.parseFloat(f64, bytes[digits_start..position]) catch unreachable;
    return sign * number;
}

//
// The number of ASCII digits `bytes` starts with.
//
pub fn __count_digits(bytes: []const u8) usize {
    var count: usize = 0;
    while (count < bytes.len and std.ascii.isDigit(bytes[count])) {
        count += 1;
    }
    return count;
}

test {
    _ = @import("console.test.zig");
}
