//
// The console object of Node: log, info and debug write to standard output, error and warn to
// standard error, each line formatted the way Node's util.format formats its arguments.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const inspect = @import("../inspect.zig");
const object = @import("../object.zig");
const platform_module = @import("../platform.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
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
// Formats the arguments as one line, indented by console.group, and writes it to `stream`.
//
pub fn write_line(rt: *Runtime, stream: platform_module.Stream, arguments: []const Value) Thrown!void {
    var text: inspect.Text = .empty;
    defer text.deinit(runtime_state.system_allocator(rt));
    try format_arguments(rt, &text, arguments);
    inspect.append_bytes(rt, &text, "\n");
    _ = platform_module.write_bytes(&rt.platform, stream, text.items);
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
                try inspect.inspect_with_depth(rt, text, value, 1);
            } else {
                try inspect.inspect(rt, text, value);
            }
        },
        'd', 'i', 'f' => {
            if (value_module.is_object(value) or value_module.is_symbol(value)) {
                inspect.append_bytes(rt, text, "NaN");
                return;
            }
            var number = try conversions.to_number(rt, value);
            if (directive == 'i') {
                number = @trunc(number);
            }
            inspect.append_number(rt, text, number);
        },
        'j', 'o', 'O' => {
            try inspect.inspect(rt, text, value);
        },
        'c' => {},
        else => unreachable,
    }
    _ = string;
}

test {
    _ = @import("console.test.zig");
}
