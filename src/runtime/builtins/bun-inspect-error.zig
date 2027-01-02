//
// Prints errors for Bun.inspect, ported from Bun 1.4.5's src/jsc/VirtualMachine.rs
// (print_errorlike_object, print_error_instance_js, print_error_name_and_message) and
// src/jsc/bindings/ZigException.cpp (fromErrorInstance): the name and message, the error's own
// properties, the frames of its stack and its causes. An executable holds no source text, so the
// source lines Bun shows above an error are left out, and the frames are those its `stack` string
// writes in the form Bun reads. bun-inspect.zig prints every other value.
//

const std = @import("std");
const bun_inspect = @import("bun-inspect.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const inspect_module = @import("../inspect.zig");
const iteration = @import("../iteration.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const platform = @import("../platform.zig");
const runtime_state = @import("../runtime-state.zig");
const stack_limit = @import("../stack-limit.zig");
const string = @import("../string.zig");
const text_module = @import("bun-inspect-text.zig");
const value_module = @import("../value.zig");

const Formatter = bun_inspect.Formatter;
const Runtime = runtime_state.Runtime;
const Text = std.ArrayList(u8);
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const append_bytes = inspect_module.append_bytes;
const mark = bun_inspect.mark;
const undefined_value = value_module.undefined_value;

//
// The widest a property name is padded to.
//
pub const name_width_max: u64 = 10;

//
// Drops the exception that is being thrown.
//
pub fn clear_exception(rt: *Runtime) void {
    rt.pending_exception = undefined_value;
    rt.pending_is_return = 0;
}

//
// Returns whether a value is an error object.
//
pub fn is_error(value: Value) bool {
    return object_layout.is_class(value, .@"error");
}

//
// Returns the depth errors nest to, which the fields of an error do not lower.
//
pub fn chain_max_depth(formatter: *const Formatter) u32 {
    return formatter.outer_max_depth orelse formatter.max_depth;
}

//
// Returns whether an error is an AggregateError: AggregateError.prototype is on its chain.
//
pub fn is_aggregate_error(rt: *Runtime, value: Value) Thrown!bool {
    const wanted = runtime_state.intrinsic_value(rt, .aggregate_error_prototype);
    var current = value;
    while (value_module.is_object(current)) {
        current = try object.get_prototype_of(rt, current);
        if (current == wanted and value_module.is_object(current)) {
            return true;
        }
    }
    return false;
}

//
// Appends an error, or for an AggregateError its errors in its place (print_errorlike_object).
//
pub fn print_error(rt: *Runtime, formatter: *Formatter, text: *Text, value: Value) Thrown!void {
    try stack_limit.check_stack(rt);
    if (is_error(value) and try is_aggregate_error(rt, value)) {
        const errors = node_shared.property(rt, value, "errors") catch blk: {
            clear_exception(rt);
            break :blk undefined_value;
        };
        if (errors != undefined_value) {
            const past_cap = formatter.depth + 1 > chain_max_depth(formatter);
            if (past_cap) {
                try print_instance(rt, formatter, text, value);
            }
            const printed = try print_members(rt, formatter, text, errors);
            if (printed or past_cap) {
                return;
            }
        }
    }
    try print_instance(rt, formatter, text, value);
}

//
// Appends each error of an AggregateError. Returns whether there was one.
//
pub fn print_members(rt: *Runtime, formatter: *Formatter, text: *Text, errors: Value) Thrown!bool {
    const record = iteration.get_iterator(rt, errors, false) catch {
        clear_exception(rt);
        return false;
    };
    var printed = false;
    while (true) {
        const member = iteration.step(rt, record) catch {
            clear_exception(rt);
            return printed;
        };
        if (member == value_module.empty_value) {
            return printed;
        }
        printed = true;
        formatter.depth += 1;
        defer formatter.depth -= 1;
        if (is_error(member) and bun_inspect.is_visited(formatter, member)) {
            mark(rt, formatter, text, "<r><cyan>[Circular]<r>\n");
        } else if (formatter.depth > chain_max_depth(formatter)) {
            mark(rt, formatter, text, "<r><cyan>[Error ...]<r>\n");
        } else {
            try print_error(rt, formatter, text, member);
        }
    }
}

//
// Appends one error with its causes (print_error_instance_js).
//
pub fn print_instance(rt: *Runtime, formatter: *Formatter, text: *Text, value: Value) Thrown!void {
    try stack_limit.check_stack(rt);
    if (is_error(value) and bun_inspect.is_visited(formatter, value)) {
        mark(rt, formatter, text, "<r><cyan>[Circular]<r>");
        return;
    }
    const previous_had_errors = formatter.had_errors;
    formatter.had_errors = true;
    defer formatter.had_errors = previous_had_errors;
    if (!is_error(value)) {
        return print_thrown_value(rt, formatter, text, value);
    }
    var recorded = false;
    defer if (recorded) {
        bun_inspect.leave(formatter, value);
    };
    const code = try code_of(rt, value);
    try print_name_and_message(rt, formatter, text, value, code);
    const causes = node_shared.make_array(rt);
    try print_fields(rt, formatter, text, value, code, causes, previous_had_errors, &recorded);
    print_stack(rt, formatter, text, value);
    const cause_count = try node_shared.array_length(rt, causes);
    if (!recorded and cause_count > 0) {
        recorded = bun_inspect.visit(rt, formatter, value);
    }
    for (0..cause_count) |index| {
        const cause = try node_shared.array_at(rt, causes, index);
        append_bytes(rt, text, "\n");
        formatter.depth += 1;
        defer formatter.depth -= 1;
        if (formatter.depth > chain_max_depth(formatter)) {
            mark(rt, formatter, text, "<r><cyan>[Error ...]<r>");
        } else {
            try print_instance(rt, formatter, text, cause);
        }
    }
}

//
// Appends a member of an AggregateError that is no error: `error: ` and its text, then the value.
//
pub fn print_thrown_value(
    rt: *Runtime,
    formatter: *Formatter,
    text: *Text,
    value: Value,
) Thrown!void {
    mark(rt, formatter, text, "<r><red>error<r><d>:<r> <b>");
    if (value_module.is_symbol(value)) {
        inspect_module.append_symbol(rt, text, value);
    } else {
        const shown = conversions.to_string(rt, value) catch blk: {
            clear_exception(rt);
            break :blk string.string_from_latin1(rt, "");
        };
        bun_inspect.append_text(rt, text, shown);
    }
    mark(rt, formatter, text, "<r>\n");
    const result = try bun_inspect.tag_of(rt, value, true, true);
    try bun_inspect.format(rt, formatter, text, result, value);
    append_bytes(rt, text, "\n");
}

//
// Returns an error's `code` when it is a Latin-1 string property, or null.
//
pub fn code_of(rt: *Runtime, value: Value) Thrown!?Value {
    var descriptor: object.PropertyDescriptor = .{};
    if (!try bun_inspect.lookup(rt, value, define.key_of(rt, "code"), &descriptor)) {
        return null;
    }
    const code = descriptor.value;
    if (!object.is_data_descriptor(&descriptor) or !value_module.is_string(code)) {
        return null;
    }
    if (bun_inspect.is_utf16(rt, code)) {
        return null;
    }
    return code;
}

//
// Returns an error's name as JSC::ErrorInstance::sanitizedNameString reads it: a data property of
// the error or its prototype, or Error.
//
pub fn name_of_error(rt: *Runtime, value: Value) Thrown!Value {
    var current = value;
    for (0..2) |_| {
        if (!value_module.is_object(current)) {
            break;
        }
        if (try bun_inspect.own_data(rt, current, runtime_state.name_value(rt, .name))) |name| {
            return conversions.to_string(rt, name);
        }
        current = try object.get_prototype_of(rt, current);
    }
    return runtime_state.name_value(rt, .Error);
}

//
// Appends `Name: message`, where the name Error is `error`, or the error's code when its message
// starts with it (print_error_name_and_message).
//
pub fn print_name_and_message(
    rt: *Runtime,
    formatter: *Formatter,
    text: *Text,
    value: Value,
    code: ?Value,
) Thrown!void {
    var message = message_of(rt, value) catch blk: {
        clear_exception(rt);
        break :blk string.string_from_latin1(rt, "");
    };
    var name = name_of_error(rt, value) catch blk: {
        clear_exception(rt);
        break :blk runtime_state.name_value(rt, .Error);
    };
    const message_length = string.length_of(message);
    if (message_length > 0 and string.equals(rt, name, runtime_state.name_value(rt, .Error))) {
        name = string.string_from_latin1(rt, "error");
        if (code) |code_text| {
            const length = string.length_of(code_text);
            const separator = string.string_from_latin1(rt, ": ");
            const prefix = try string.concat(rt, code_text, separator);
            if (message_length > length + 3 and
                string.equals(rt, string.substring(rt, message, 0, length + 2), prefix))
            {
                if (length > 0) {
                    name = code_text;
                }
                message = string.substring(rt, message, length + 2, message_length);
            }
        }
    }
    if (string.length_of(name) == 0) {
        name = string.string_from_latin1(rt, "error");
    }
    mark(rt, formatter, text, "<r><red>");
    bun_inspect.append_text(rt, text, name);
    mark(rt, formatter, text, "<r><d>:<r> ");
    if (message_length > 0) {
        mark(rt, formatter, text, "<b>");
        bun_inspect.append_text(rt, text, message);
        mark(rt, formatter, text, "<r>");
    }
    append_bytes(rt, text, "\n");
}

//
// Returns an error's message as a string, empty when it has none.
//
pub fn message_of(rt: *Runtime, value: Value) Thrown!Value {
    if (!try object.has_property(rt, value, runtime_state.name_value(rt, .message))) {
        return string.string_from_latin1(rt, "");
    }
    return conversions.to_string(rt, try object.get_named(rt, value, .message));
}

//
// Appends spaces and a space before a property name, which aligns the names right.
//
pub fn pad_name(rt: *Runtime, text: *Text, width: u64, length: u64) void {
    inspect_module.append_repeated(rt, text, ' ', width -| length);
    append_bytes(rt, text, " ");
}

//
// Appends an error's own enumerable properties but name, message and stack, then its code, each
// on a line, and adds the errors among them and its cause to `causes`, which print after it.
//
pub fn print_fields(
    rt: *Runtime,
    formatter: *Formatter,
    text: *Text,
    value: Value,
    code: ?Value,
    causes: Value,
    nested: bool,
    recorded: *bool,
) Thrown!void {
    const keys = try inspect_module.own_enumerable_keys(rt, value, .array);
    var width: u64 = 0;
    for (0..keys.count) |position| {
        const name = bun_inspect.name_of_key(rt, object.keys_of(keys)[position]);
        width = @max(width, string.length_of(name));
    }
    width = @min(width, name_width_max);
    var saw_cause = false;
    var any = false;
    for (0..keys.count) |position| {
        const key = object.keys_of(keys)[position];
        const name = bun_inspect.name_of_key(rt, key);
        if (string.length_of(name) == 0 or string.equals_latin1(rt, name, "message") or
            string.equals_latin1(rt, name, "name") or string.equals_latin1(rt, name, "stack"))
        {
            continue;
        }
        if (code != null and string.equals_latin1(rt, name, "code")) {
            continue;
        }
        const field = try bun_inspect.own_data(rt, value, key) orelse continue;
        const is_cause = string.equals_latin1(rt, name, "cause");
        const circular = is_error(field) and
            (field == value or bun_inspect.is_visited(formatter, field));
        if (is_cause and is_error(field) and (circular or !nested)) {
            saw_cause = true;
        }
        if (is_error(field) and !nested and !circular) {
            _ = try node_shared.array_push(rt, causes, field);
            continue;
        }
        if (!recorded.* and value_module.is_object(field)) {
            recorded.* = bun_inspect.visit(rt, formatter, value);
        }
        any = true;
        pad_name(rt, text, width, string.length_of(name));
        bun_inspect.append_text(rt, text, name);
        mark(rt, formatter, text, "<r><d>:<r> ");
        try print_field(rt, formatter, text, field);
        mark(rt, formatter, text, "<r><d>,<r>\n");
    }
    if (code) |code_text| {
        any = true;
        pad_name(rt, text, width, "code".len);
        mark(rt, formatter, text, "code<r><d>:<r> <green>");
        bun_inspect.append_latin1_json(rt, text, code_text);
        mark(rt, formatter, text, "<r>\n");
    }
    if (!saw_cause) {
        const cause_key = define.key_of(rt, "cause");
        const cause = try bun_inspect.own_data(rt, value, cause_key) orelse undefined_value;
        if (is_error(cause)) {
            if (cause == value or bun_inspect.is_visited(formatter, cause)) {
                any = true;
                pad_name(rt, text, width, "cause".len);
                mark(rt, formatter, text, "cause<r><d>:<r> <r><cyan>[Circular]<r><r><d>,<r>\n");
            } else {
                _ = try node_shared.array_push(rt, causes, cause);
            }
        }
    }
    if (any) {
        append_bytes(rt, text, "\n");
    }
}

//
// Appends the value of an error's property, one level deep, a Uint8Array of text as text and
// without custom inspect methods.
//
pub fn print_field(rt: *Runtime, formatter: *Formatter, text: *Text, field: Value) Thrown!void {
    const saved = formatter.*;
    formatter.outer_max_depth = chain_max_depth(formatter);
    formatter.depth += 1;
    formatter.max_depth = formatter.depth;
    formatter.format_buffer_as_text = true;
    formatter.quote_strings = true;
    formatter.disable_inspect_custom = true;
    const result = try bun_inspect.tag_of(rt, field, true, true);
    try bun_inspect.format(rt, formatter, text, result, field);
    formatter.depth -= 1;
    formatter.max_depth = saved.max_depth;
    formatter.outer_max_depth = saved.outer_max_depth;
    formatter.format_buffer_as_text = saved.format_buffer_as_text;
    formatter.quote_strings = saved.quote_strings;
    formatter.disable_inspect_custom = saved.disable_inspect_custom;
}

//
// Appends the frames of an error's stack string.
//
pub fn print_stack(rt: *Runtime, formatter: *Formatter, text: *Text, value: Value) void {
    const stack = object.get_named(rt, value, .stack) catch {
        clear_exception(rt);
        return;
    };
    if (!value_module.is_string(stack)) {
        return;
    }
    const gpa = runtime_state.system_allocator(rt);
    var frames: Text = .empty;
    defer frames.deinit(gpa);
    bun_inspect.append_text(rt, &frames, stack);
    if (formatter.colors) {
        var buffer: [4096]u8 = undefined;
        const root = platform.current_directory(&rt.platform, &buffer) orelse "";
        text_module.append_stack_trace(gpa, text, frames.items, root, true) catch {
            inspect_module.out_of_memory(rt);
        };
        return;
    }
    text_module.append_stack_trace(gpa, text, frames.items, "", false) catch {
        inspect_module.out_of_memory(rt);
    };
}
