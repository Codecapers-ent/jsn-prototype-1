//
// Implements node:internal/warnings in Zig: emitWarning and writeWarning, how node's
// built-in modules print a warning, as node's process.emitWarning does when no listener hears
// for the process's 'warning' event: one line on standard error,
// "(node:<pid>) [<code>] <type>: <message>", with node's hint on how to trace it after the
// first warning a program prints, once the code that warned has finished. The process
// global's emitWarning writes its warnings with writeWarning. node-modules.zig evaluates the
// module by calling evaluate_warnings here. docs/node-modules.md explains how built-in
// modules work.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const node_modules = @import("node-modules.zig");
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
const attribute = property_table.attribute;
const undefined_value = value_module.undefined_value;

//
// Fills node:internal/warnings' exports, emitWarning and writeWarning, which share one hint
// state made here, so the hint prints after the first warning of either kind in a program and
// a second runtime starts with the hint unshown again.
//
pub fn evaluate_warnings(rt: *Runtime, index: u64) Thrown!void {
    const state = __make_hint_state(rt);
    assert(value_module.is_object(state));
    const emit_warning = __make_warning_function(rt, __emit_warning, "emitWarning", state);
    const write_warning = __make_warning_function(rt, __write_warning, "writeWarning", state);
    assert(value_module.is_object(emit_warning));
    assert(value_module.is_object(write_warning));
    try node_modules.set_export(rt, index, "emitWarning", emit_warning);
    try node_modules.set_export(rt, index, "writeWarning", write_warning);
}

//
// Makes the state the two warning functions share: a null-prototype object whose hintShown
// property starts false and turns true when the first warning's text is made. The functions
// keep it in their first slot, where JavaScript code cannot reach it.
//
pub fn __make_hint_state(rt: *Runtime) Value {
    const state = object.create_object(rt, value_module.null_value);
    assert(value_module.is_object(state));
    define.define_value(rt, state, "hintShown", value_module.false_value, attribute.default_data);
    const shown = object.get_property(rt, state, define.key_of(rt, "hintShown")) catch unreachable;
    assert(shown == value_module.false_value);
    return state;
}

//
// Makes one warning function: a constructible native function of length 1 with a prototype
// object, as a function declaration makes, holding the shared hint state in its first slot.
//
pub fn __make_warning_function(
    rt: *Runtime,
    comptime body: define.NativeBody,
    name: []const u8,
    state: Value,
) Value {
    assert(name.len > 0);
    assert(value_module.is_object(state));
    const made = function.create_native_function(
        rt,
        define.native_code(body),
        define.key_of(rt, name),
        1,
        .{
            .constructor = true,
        },
    );
    const prototype = object.create_plain_object(rt);
    object.define_property_with_attributes(
        rt,
        made,
        runtime_state.name_value(rt, .prototype),
        prototype,
        attribute.writable,
    );
    object.define_builtin_property(rt, prototype, runtime_state.name_value(rt, .constructor), made);
    define.slots_of(made)[0] = state;
    assert(define.slots_of(made)[0] == state);
    return made;
}

//
// Returns the hint state a warning function was made with, from its first slot.
//
pub fn __hint_state_of(call: *const NativeCall) Value {
    assert(value_module.is_object(call.callee));
    const state = define.slots_of(call.callee)[0];
    assert(value_module.is_object(state));
    return state;
}

//
// Returns whether the hint has been shown, from the shared state's hintShown property.
//
pub fn __hint_shown(rt: *Runtime, state: Value) Thrown!bool {
    assert(value_module.is_object(state));
    const shown = try object.get_property(rt, state, define.key_of(rt, "hintShown"));
    assert(value_module.is_boolean(shown));
    return shown == value_module.true_value;
}

//
// Marks the hint as shown in the shared state, so later warnings leave it out.
//
pub fn __mark_hint_shown(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    try object.set_property(rt, state, define.key_of(rt, "hintShown"), value_module.true_value);
    assert(try __hint_shown(rt, state));
}

//
// Joins text onto the warning text being built and returns the longer string.
//
pub fn __append_text(rt: *Runtime, text: Value, bytes: []const u8) Thrown!Value {
    assert(value_module.is_string(text));
    assert(bytes.len > 0);
    return string.concat(rt, text, string.string_from_latin1(rt, bytes));
}

//
// Joins a value onto the warning text being built, converting it to a string as a template
// substitution does, so a symbol throws and an object's toString runs, and returns the
// longer string.
//
pub fn __append_value(rt: *Runtime, text: Value, value: Value) Thrown!Value {
    assert(value_module.is_string(text));
    const converted = try conversions.to_string(rt, value);
    assert(value_module.is_string(converted));
    return string.concat(rt, text, converted);
}

//
// Returns the text of a warning: "(node:<pid>) [<code>] <type>: <message>", the detail on
// its own line when there is one, and node's hint after the first warning a program prints.
// The code converts first, then the type and the message, then the detail, as the template
// literals they came from convert them, so a conversion that throws leaves the hint unshown.
// The flag in the hint is --trace-deprecation only when the type is that exact string.
//
pub fn __warning_text(
    rt: *Runtime,
    state: Value,
    message: Value,
    warning_type: Value,
    code: Value,
    detail: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    var text = string.string_from_latin1(rt, "");
    if (code != undefined_value) {
        text = try __append_text(rt, text, "[");
        text = try __append_value(rt, text, code);
        text = try __append_text(rt, text, "] ");
    }
    var pid_buffer: [16]u8 = undefined;
    const pid = platform_module.process_id(&rt.platform);
    assert(pid > 0);
    const pid_text = std.fmt.bufPrint(&pid_buffer, "(node:{d}) ", .{pid}) catch unreachable;
    var headed = try __append_text(rt, string.string_from_latin1(rt, ""), pid_text);
    headed = try __append_value(rt, headed, text);
    headed = try __append_value(rt, headed, warning_type);
    headed = try __append_text(rt, headed, ": ");
    text = try __append_value(rt, headed, message);
    if (detail != undefined_value) {
        text = try __append_text(rt, text, "\n");
        text = try __append_value(rt, text, detail);
    }
    if (!try __hint_shown(rt, state)) {
        try __mark_hint_shown(rt, state);
        var flag: []const u8 = "--trace-warnings";
        if (value_module.is_string(warning_type)) {
            if (string.equals_latin1(rt, warning_type, "DeprecationWarning")) {
                flag = "--trace-deprecation";
            }
        }
        text = try __append_text(rt, text, "\n(Use `node ");
        text = try __append_text(rt, text, flag);
        text = try __append_text(rt, text, " ...` to show where the warning was created)");
    }
    assert(value_module.is_string(text));
    return text;
}

//
// Reads a global by name as an identifier read does: the global object's property, or a
// ReferenceError when the global object has no such property, so a program that deletes
// queueMicrotask or console makes the warning functions throw as the JavaScript did.
//
pub fn __read_global(rt: *Runtime, name: []const u8) Thrown!Value {
    assert(name.len > 0);
    const global = runtime_state.intrinsic(rt, .global_object);
    assert(value_module.is_object(global));
    const key = define.key_of(rt, name);
    if (!try object.has_property(rt, global, key)) {
        return errors.throw_reference_error_name(rt, "", name, " is not defined");
    }
    return object.get_property(rt, global, key);
}

//
// Calls console.error with the warning text as its one argument and console as `this`,
// reading both from the global object at call time as the JavaScript did, and returns what
// console.error returns.
//
pub fn __call_console_error(rt: *Runtime, text: Value) Thrown!Value {
    assert(value_module.is_string(text));
    assert(string.length_of(text) > 0);
    const console = try __read_global(rt, "console");
    const error_key = define.key_of(rt, "error");
    const error_function = try conversions.get_value_property(rt, console, error_key);
    return function.call(rt, error_function, console, &.{text});
}

//
// Prints the warning text in the first slot on standard error through console.error: the
// callback emitWarning queues as a microtask, an anonymous function of length 0.
//
pub fn __print_warning(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(call.new_target == undefined_value);
    assert(value_module.is_object(call.callee));
    const text = define.slots_of(call.callee)[0];
    assert(value_module.is_string(text));
    return __call_console_error(rt, text);
}

//
// Makes the object a `new` call of a warning function returns, reading new.target's
// prototype before the body runs as OrdinaryCreateFromConstructor does, or returns undefined
// for a plain call.
//
pub fn __begin_construct(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (call.new_target == undefined_value) {
        return undefined_value;
    }
    assert(value_module.is_object(call.new_target));
    const prototype = try function.prototype_from_constructor(
        rt,
        call.new_target,
        .object_prototype,
    );
    assert(value_module.is_object(prototype));
    return object.create_object(rt, prototype);
}

//
// Returns what a warning function call returns: the body's result for a plain call, and for
// a `new` call the object made before the body ran, unless the body returned an object.
//
pub fn __finish_construct(made: Value, result: Value) Value {
    assert(result != value_module.empty_value);
    assert(result != value_module.exception_value);
    if (made == undefined_value) {
        return result;
    }
    assert(value_module.is_object(made));
    if (value_module.is_object(result)) {
        return result;
    }
    return made;
}

//
// emitWarning(message, type, code): makes the warning's text now, with type defaulting to
// "Warning" when it is undefined, and queues a microtask that prints it, so the warning
// reaches standard error once the code that warned has finished. queueMicrotask is read from
// the global object and called with no `this`, as the JavaScript called it. Returns
// undefined, or the new object for a `new` call.
//
pub fn __emit_warning(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try __begin_construct(rt, call);
    const message = define.argument(call, 0);
    var warning_type = define.argument(call, 1);
    if (warning_type == undefined_value) {
        warning_type = string.string_from_latin1(rt, "Warning");
    }
    const code = define.argument(call, 2);
    const state = __hint_state_of(call);
    const text = try __warning_text(rt, state, message, warning_type, code, undefined_value);
    assert(value_module.is_string(text));
    const queue_microtask = try __read_global(rt, "queueMicrotask");
    const print = define.create_function(rt, __print_warning, string.string_from_latin1(rt, ""), 0);
    define.slots_of(print)[0] = text;
    assert(define.slots_of(print)[0] == text);
    _ = try function.call(rt, queue_microtask, undefined_value, &.{print});
    if (made != undefined_value) assert(value_module.is_object(made));
    return __finish_construct(made, undefined_value);
}

//
// writeWarning(warning): prints a warning the process global's emitWarning made, an Error,
// on standard error now, reading its message, name, code and detail in that order. Returns
// undefined, or the new object for a `new` call.
//
pub fn __write_warning(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try __begin_construct(rt, call);
    const warning = define.argument(call, 0);
    const message = try conversions.get_value_property(rt, warning, define.key_of(rt, "message"));
    const name = try conversions.get_value_property(rt, warning, define.key_of(rt, "name"));
    const code = try conversions.get_value_property(rt, warning, define.key_of(rt, "code"));
    const detail = try conversions.get_value_property(rt, warning, define.key_of(rt, "detail"));
    const text = try __warning_text(rt, __hint_state_of(call), message, name, code, detail);
    assert(value_module.is_string(text));
    if (made != undefined_value) assert(value_module.is_object(made));
    _ = try __call_console_error(rt, text);
    return __finish_construct(made, undefined_value);
}

test {
    _ = @import("node-warnings.test.zig");
}
