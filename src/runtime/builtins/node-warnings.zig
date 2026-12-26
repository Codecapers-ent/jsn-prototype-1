//
// Implements node:internal/process/warning in Zig: node v26.15.0's
// lib/internal/process/warning.js translated function by function. emitWarning is
// process.emitWarning, which node:internal/globals/process puts on the process as
// lib/internal/bootstrap/node.js does; onWarning is the 'warning' listener that prints a
// warning on standard error, which node:internal/globals/process adds as setupWarningHandler
// in lib/internal/process/pre_execution.js does; emitWarningSync emits a warning at once.
//
// The module's lazily loaded variables and its imports are kept in one state object, held in
// the first slot of each function made here. The primordials it imports, Error,
// ErrorCaptureStackTrace, ErrorPrototypeToString, ArrayIsArray, SafeSet's methods and String,
// are read from the global object when the module evaluates, before any program code runs, as
// node's primordials are. node's module code reads the process as a free variable that the
// module wrapper gives it; the process does not exist yet when this module evaluates, so
// node:internal/globals/process hands it over with attach_process once it is made.
//
// Departures, each noted where it applies: jsn takes no node options, so getOptionValue's
// options hold their defaults: --diagnostic-dir and --redirect-warnings are empty, so
// lazyOption always gives '' and writeToFile and closeFdOnExit, which only a warning file
// reaches, are left out; --disable-warning is the empty list. require('internal/console/global')
// is the console object the global object holds when the module evaluates. The hint names
// node, not process.argv0, as onWarning explains.
// docs/node-modules.md explains how built-in modules work.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const function = @import("../function.zig");
const node_modules = @import("node-modules.zig");
const node_shared = @import("node-shared.zig");
const operators = @import("../operators.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;
const text_value = node_shared.text_value;

//
// The names node:internal/errors gives this module, in the order warning.js imports them.
//
pub const error_imports = [_][]const u8{
    "ERR_INVALID_ARG_TYPE",
    "isErrorStackTraceLimitWritable",
    "validateString",
};

//
// Fills the module's exports, emitWarning, emitWarningSync, onWarning and
// resetForSerialization, in module.exports' order. The dependencies are node:internal/errors,
// for ERR_INVALID_ARG_TYPE, isErrorStackTraceLimitWritable and validateString, and node:path,
// whose basename the hint reads, as warning.js's require('path') gives it.
//
pub fn evaluate_warning(rt: *Runtime, index: u64) Thrown!void {
    const state = try make_state(rt, index);
    assert(value_module.is_object(state));
    const do_emit = node_shared.make_plain_function(rt, do_emit_warning_body, "doEmitWarning", 1, state);
    node_shared.state_set(rt, state, "doEmitWarning", do_emit);
    const functions = [_]struct { name: []const u8, body: define.NativeBody, length: u32 }{
        .{ .name = "emitWarning", .body = emit_warning_body, .length = 4 },
        .{ .name = "emitWarningSync", .body = emit_warning_sync_body, .length = 4 },
        .{ .name = "onWarning", .body = on_warning_body, .length = 1 },
        .{ .name = "resetForSerialization", .body = reset_for_serialization_body, .length = 0 },
    };
    inline for (functions) |entry| {
        const made = node_shared.make_plain_function(rt, entry.body, entry.name, entry.length, state);
        node_shared.state_set(rt, state, entry.name, made);
        try node_modules.set_export(rt, index, entry.name, made);
    }
}

//
// Makes the module's state: the imports from its dependencies and the primordials, and its
// lazily loaded variables as warning.js declares them: fd, warningFile, error and
// disableWarningSet undefined, and traceWarningHelperShown false.
//
pub fn make_state(rt: *Runtime, index: u64) Thrown!Value {
    const state = node_shared.make_state(rt);
    for (error_imports) |name| {
        node_shared.state_set(rt, state, name, try node_modules.dependency_export(rt, index, 0, name));
    }
    node_shared.state_set(rt, state, "basename", try node_modules.dependency_export(rt, index, 1, "basename"));
    try capture_primordials(rt, state);
    node_shared.state_set(rt, state, "console", try node_shared.read_global(rt, "console"));
    node_shared.state_set(rt, state, "process", undefined_value);
    node_shared.state_set(rt, state, "fd", undefined_value);
    node_shared.state_set(rt, state, "warningFile", undefined_value);
    node_shared.state_set(rt, state, "traceWarningHelperShown", value_module.false_value);
    node_shared.state_set(rt, state, "error", undefined_value);
    node_shared.state_set(rt, state, "disableWarningSet", undefined_value);
    return state;
}

//
// Reads the primordials warning.js destructures, Error, ErrorCaptureStackTrace,
// ErrorPrototypeToString, ArrayIsArray and String, and SafeSet's constructor, has and add,
// from the global object, as node's primordials hold them from before any program runs.
//
pub fn capture_primordials(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    const error_constructor = try node_shared.read_global(rt, "Error");
    node_shared.state_set(rt, state, "Error", error_constructor);
    node_shared.state_set(rt, state, "ErrorCaptureStackTrace", try node_shared.property(rt, error_constructor, "captureStackTrace"));
    const error_prototype = try node_shared.property(rt, error_constructor, "prototype");
    node_shared.state_set(rt, state, "ErrorPrototypeToString", try node_shared.property(rt, error_prototype, "toString"));
    const array_constructor = try node_shared.read_global(rt, "Array");
    node_shared.state_set(rt, state, "ArrayIsArray", try node_shared.property(rt, array_constructor, "isArray"));
    node_shared.state_set(rt, state, "String", try node_shared.read_global(rt, "String"));
    const set_constructor = try node_shared.read_global(rt, "Set");
    node_shared.state_set(rt, state, "SafeSet", set_constructor);
    const set_prototype = try node_shared.property(rt, set_constructor, "prototype");
    node_shared.state_set(rt, state, "SafeSetHas", try node_shared.property(rt, set_prototype, "has"));
    node_shared.state_set(rt, state, "SafeSetAdd", try node_shared.property(rt, set_prototype, "add"));
}

//
// Gives the module the process object node:internal/globals/process made, which the module's
// functions read as node's read the process its module wrapper gives them. `emit_warning` is
// one of the module's own functions, whose first slot holds the state.
//
pub fn attach_process(rt: *Runtime, emit_warning: Value, process: Value) void {
    assert(value_module.is_object(emit_warning));
    assert(value_module.is_object(process));
    const state = define.slots_of(emit_warning)[0];
    assert(value_module.is_object(state));
    node_shared.state_set(rt, state, "process", process);
}

//
// Reads the process the module was given.
//
pub fn process_of(rt: *Runtime, state: Value) Thrown!Value {
    const process = try node_shared.state_get(rt, state, "process");
    assert(value_module.is_object(process));
    return process;
}

//
// resetForSerialization(): forgets the warning file and shows the hint again. node first
// removes closeFdOnExit from the process's 'exit' event when it opened a file; jsn never
// opens one, as lazyOption explains, so fd is always undefined there.
//
pub fn reset_for_serialization_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    assert(try node_shared.state_get(rt, state, "fd") == undefined_value);
    node_shared.state_set(rt, state, "fd", undefined_value);
    node_shared.state_set(rt, state, "warningFile", undefined_value);
    node_shared.state_set(rt, state, "traceWarningHelperShown", value_module.false_value);
    return node_shared.finish_construct(made, undefined_value);
}

//
// lazyOption(): the warning file, loaded once from --diagnostic-dir or --redirect-warnings.
// jsn takes no node options, so both are their default, the empty string, and the warning
// file is ''.
//
pub fn lazy_option(rt: *Runtime, state: Value) Thrown!Value {
    const held = try node_shared.state_get(rt, state, "warningFile");
    if (held == undefined_value) {
        const diagnostic_dir = text_value(rt, "");
        const redirect_warnings = text_value(rt, "");
        var file = diagnostic_dir;
        if (!conversions.to_boolean(file)) {
            file = redirect_warnings;
        }
        if (!conversions.to_boolean(file)) {
            file = text_value(rt, "");
        }
        node_shared.state_set(rt, state, "warningFile", file);
    }
    return node_shared.state_get(rt, state, "warningFile");
}

//
// writeOut(message): prints the message with the console's error, read from the console
// the first time it is needed and kept, and called with no `this`, as node calls it.
//
pub fn write_out(rt: *Runtime, state: Value, message: Value) Thrown!void {
    var error_function = try node_shared.state_get(rt, state, "error");
    if (value_module.is_nullish(error_function)) {
        const console = try node_shared.state_get(rt, state, "console");
        error_function = try node_shared.property(rt, console, "error");
        node_shared.state_set(rt, state, "error", error_function);
    }
    _ = try function.call(rt, error_function, undefined_value, &.{message});
}

//
// doEmitWarning(warning): emits 'warning' on the process with the warning, which
// process.nextTick calls with the warning as its argument.
//
pub fn do_emit_warning_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const process = try process_of(rt, state);
    _ = try node_shared.call_method(rt, process, "emit", &.{ text_value(rt, "warning"), define.argument(call, 0) });
    return node_shared.finish_construct(made, undefined_value);
}

//
// Returns whether `value === text` for a string literal `text`.
//
pub fn is_text(rt: *Runtime, value: Value, text: []const u8) bool {
    return value_module.is_string(value) and string.equals_latin1(rt, value, text);
}

//
// Returns `value?.[name]`: undefined for null or undefined, and the property otherwise.
//
pub fn optional_property(rt: *Runtime, value: Value, name: []const u8) Thrown!Value {
    if (value_module.is_nullish(value)) {
        return undefined_value;
    }
    return conversions.get_value_property(rt, value, define.key_of(rt, name));
}

//
// Returns whether the disabled set holds `value`, through SafeSet's has.
//
pub fn set_has(rt: *Runtime, state: Value, set: Value, value: Value) Thrown!bool {
    const has = try node_shared.state_get(rt, state, "SafeSetHas");
    return conversions.to_boolean(try function.call(rt, has, set, &.{value}));
}

//
// Appends `${value}` to `text`, converting the value as a template substitution does.
//
pub fn append_value(rt: *Runtime, text: Value, value: Value) Thrown!Value {
    assert(value_module.is_string(text));
    const converted = try conversions.to_string(rt, value);
    return string.concat(rt, text, converted);
}

//
// Appends literal text to `text`.
//
pub fn append_text(rt: *Runtime, text: Value, bytes: []const u8) Thrown!Value {
    assert(value_module.is_string(text));
    return string.concat(rt, text, string.string_from_latin1(rt, bytes));
}

//
// onWarning(warning): the 'warning' listener. Leaves out a warning whose code or name
// --disable-warning names, anything that is not an Error, and a DeprecationWarning under
// process.noDeprecation; otherwise prints "(<release name>:<pid>) [<code>] " then the
// stack when tracing or the warning's toString, the detail on its own line, and node's hint
// on how to trace it after the first warning that is not traced.
//
pub fn on_warning_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    try on_warning(rt, state, define.argument(call, 0));
    return node_shared.finish_construct(made, undefined_value);
}

//
// The body of onWarning, as on_warning_body describes it.
//
pub fn on_warning(rt: *Runtime, state: Value, warning: Value) Thrown!void {
    var disable_warning_set = try node_shared.state_get(rt, state, "disableWarningSet");
    if (!conversions.to_boolean(disable_warning_set)) {
        const set_constructor = try node_shared.state_get(rt, state, "SafeSet");
        disable_warning_set = try function.construct(rt, set_constructor, &.{}, set_constructor);
        node_shared.state_set(rt, state, "disableWarningSet", disable_warning_set);
        // getOptionValue('--disable-warning') is its default, the empty list, since jsn
        // takes no node options, so nothing is added.
    }
    const code = try optional_property(rt, warning, "code");
    if (conversions.to_boolean(code)) {
        if (try set_has(rt, state, disable_warning_set, try conversions.get_value_property(rt, warning, define.key_of(rt, "code")))) {
            return;
        }
    }
    const name = try optional_property(rt, warning, "name");
    if (conversions.to_boolean(name)) {
        if (try set_has(rt, state, disable_warning_set, try conversions.get_value_property(rt, warning, define.key_of(rt, "name")))) {
            return;
        }
    }
    const error_constructor = try node_shared.state_get(rt, state, "Error");
    if (!try operators.instance_of(rt, warning, error_constructor)) {
        return;
    }
    const process = try process_of(rt, state);
    const warning_name = try node_shared.property(rt, warning, "name");
    const is_deprecation = is_text(rt, warning_name, "DeprecationWarning");
    if (is_deprecation and conversions.to_boolean(try node_shared.property(rt, process, "noDeprecation"))) {
        return;
    }
    var trace = try node_shared.property(rt, process, "traceProcessWarnings");
    if (!conversions.to_boolean(trace)) {
        trace = value_module.from_boolean(is_deprecation);
        if (is_deprecation) {
            trace = try node_shared.property(rt, process, "traceDeprecation");
        }
    }
    const tracing = conversions.to_boolean(trace);
    const release = try node_shared.property(rt, process, "release");
    var message = try append_text(rt, text_value(rt, ""), "(");
    message = try append_value(rt, message, try node_shared.property(rt, release, "name"));
    message = try append_text(rt, message, ":");
    message = try append_value(rt, message, try node_shared.property(rt, process, "pid"));
    message = try append_text(rt, message, ") ");
    const warning_code = try node_shared.property(rt, warning, "code");
    if (conversions.to_boolean(warning_code)) {
        message = try append_text(rt, message, "[");
        message = try append_value(rt, message, try node_shared.property(rt, warning, "code"));
        message = try append_text(rt, message, "] ");
    }
    if (tracing and conversions.to_boolean(try node_shared.property(rt, warning, "stack"))) {
        message = try append_value(rt, message, try node_shared.property(rt, warning, "stack"));
    } else {
        const to_string = try node_shared.property(rt, warning, "toString");
        if (node_shared.is_function_value(rt, to_string)) {
            message = try append_value(rt, message, try node_shared.call_method(rt, warning, "toString", &.{}));
        } else {
            const prototype_to_string = try node_shared.state_get(rt, state, "ErrorPrototypeToString");
            message = try append_value(rt, message, try function.call(rt, prototype_to_string, warning, &.{}));
        }
    }
    const detail = try node_shared.property(rt, warning, "detail");
    if (value_module.is_string(detail)) {
        message = try append_text(rt, message, "\n");
        message = try append_value(rt, message, try node_shared.property(rt, warning, "detail"));
    }
    const shown = try node_shared.state_get(rt, state, "traceWarningHelperShown");
    if (!tracing and !conversions.to_boolean(shown)) {
        const flag: []const u8 = if (is_deprecation) "--trace-deprecation" else "--trace-warnings";
        // node names require('path').basename(process.argv0 || 'node', '.exe'), its own
        // executable. A jsn program's process.argv0 is the program's own executable, which
        // takes no node options, so jsn passes node's name to basename, as node running the
        // same program prints it.
        const argv0 = text_value(rt, "node");
        const basename = try node_shared.state_get(rt, state, "basename");
        const base = try function.call(rt, basename, undefined_value, &.{ argv0, text_value(rt, ".exe") });
        message = try append_text(rt, message, "\n(Use `");
        message = try append_value(rt, message, base);
        message = try append_text(rt, message, " ");
        message = try append_text(rt, message, flag);
        message = try append_text(rt, message, " ...` to show where the warning ");
        message = try append_text(rt, message, "was created)");
        node_shared.state_set(rt, state, "traceWarningHelperShown", value_module.true_value);
    }
    const warning_file = try lazy_option(rt, state);
    // writeToFile is reached only with a warning file, which jsn never has, as lazyOption
    // explains, so it is left out.
    assert(!conversions.to_boolean(warning_file));
    try write_out(rt, state, message);
}

//
// emitWarning(warning, type, code, ctor): process.emitWarning. Takes the type, code, detail
// and constructor from an options object or a constructor argument, checks the type and
// code are strings, makes a string warning an Error, throws ERR_INVALID_ARG_TYPE for
// anything else that is not an Error, and emits 'warning' on the next tick; a
// DeprecationWarning is dropped under process.noDeprecation and thrown on the next tick under
// process.throwDeprecation.
//
pub fn emit_warning_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const process = try process_of(rt, state);
    var warning = define.argument(call, 0);
    var warning_type = define.argument(call, 1);
    var code = define.argument(call, 2);
    var ctor = define.argument(call, 3);
    if (conversions.to_boolean(try node_shared.property(rt, process, "noDeprecation")) and
        is_text(rt, warning_type, "DeprecationWarning"))
    {
        return node_shared.finish_construct(made, undefined_value);
    }
    var detail = undefined_value;
    const array_is_array = try node_shared.state_get(rt, state, "ArrayIsArray");
    if (warning_type != value_module.null_value and node_shared.has_object_type(warning_type) and
        !node_shared.is_function_value(rt, warning_type) and
        !conversions.to_boolean(try function.call(rt, array_is_array, undefined_value, &.{warning_type})))
    {
        ctor = try node_shared.property(rt, warning_type, "ctor");
        code = try node_shared.property(rt, warning_type, "code");
        if (value_module.is_string(try node_shared.property(rt, warning_type, "detail"))) {
            detail = try node_shared.property(rt, warning_type, "detail");
        }
        const given_type = try node_shared.property(rt, warning_type, "type");
        warning_type = if (conversions.to_boolean(given_type)) given_type else text_value(rt, "Warning");
    } else if (node_shared.is_function_value(rt, warning_type)) {
        ctor = warning_type;
        code = undefined_value;
        warning_type = text_value(rt, "Warning");
    }
    const validate_string = try node_shared.state_get(rt, state, "validateString");
    if (warning_type != undefined_value) {
        _ = try function.call(rt, validate_string, undefined_value, &.{ warning_type, text_value(rt, "type") });
    }
    if (node_shared.is_function_value(rt, code)) {
        ctor = code;
        code = undefined_value;
    } else if (code != undefined_value) {
        _ = try function.call(rt, validate_string, undefined_value, &.{ code, text_value(rt, "code") });
    }
    if (value_module.is_string(warning)) {
        warning = try create_warning_object(rt, state, warning, warning_type, code, ctor, detail);
    } else if (!try operators.instance_of(rt, warning, try node_shared.state_get(rt, state, "Error"))) {
        const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE");
        const kinds = node_shared.make_array(rt);
        _ = try node_shared.array_push(rt, kinds, text_value(rt, "Error"));
        _ = try node_shared.array_push(rt, kinds, text_value(rt, "string"));
        return node_shared.throw_node_error(rt, constructor, &.{ text_value(rt, "warning"), kinds, warning });
    }
    const name = try node_shared.property(rt, warning, "name");
    if (is_text(rt, name, "DeprecationWarning")) {
        if (conversions.to_boolean(try node_shared.property(rt, process, "noDeprecation"))) {
            return node_shared.finish_construct(made, undefined_value);
        }
        if (conversions.to_boolean(try node_shared.property(rt, process, "throwDeprecation"))) {
            // Delay throwing the error to guarantee that all former warnings were properly
            // logged.
            const thrower = define.create_function(rt, throw_warning_body, text_value(rt, ""), 0);
            define.slots_of(thrower)[0] = warning;
            const result = try node_shared.call_method(rt, process, "nextTick", &.{thrower});
            return node_shared.finish_construct(made, result);
        }
    }
    const do_emit = try node_shared.state_get(rt, state, "doEmitWarning");
    _ = try node_shared.call_method(rt, process, "nextTick", &.{ do_emit, warning });
    return node_shared.finish_construct(made, undefined_value);
}

//
// The arrow function `() => { throw warning; }` emitWarning hands process.nextTick under
// process.throwDeprecation, holding the warning in its first slot.
//
pub fn throw_warning_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(call.new_target == undefined_value);
    return runtime_state.throw_value(rt, define.slots_of(call.callee)[0]);
}

//
// emitWarningSync(warning, type, code, ctor): emits 'warning' on the process at once with
// the Error createWarningObject makes.
//
pub fn emit_warning_sync_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const process = try process_of(rt, state);
    const warning = try create_warning_object(
        rt,
        state,
        define.argument(call, 0),
        define.argument(call, 1),
        define.argument(call, 2),
        define.argument(call, 3),
        undefined_value,
    );
    _ = try node_shared.call_method(rt, process, "emit", &.{ text_value(rt, "warning"), warning });
    return node_shared.finish_construct(made, undefined_value);
}

//
// createWarningObject(warning, type, code, ctor, detail): an Error with the warning as its
// message, made with Error.stackTraceLimit at 0 where it is writable, so no frames are
// collected, named String(type || 'Warning'), with the code and detail when they are given,
// and its stack captured from `ctor` or process.emitWarning.
//
pub fn create_warning_object(
    rt: *Runtime,
    state: Value,
    message: Value,
    warning_type: Value,
    code: Value,
    ctor: Value,
    detail: Value,
) Thrown!Value {
    // node's assert(typeof warning === 'string').
    assert(value_module.is_string(message));
    const error_constructor = try node_shared.state_get(rt, state, "Error");
    const is_writable = try node_shared.state_get(rt, state, "isErrorStackTraceLimitWritable");
    const temporary_limit = try node_shared.property(rt, error_constructor, "stackTraceLimit");
    if (conversions.to_boolean(try function.call(rt, is_writable, undefined_value, &.{}))) {
        try node_shared.set_property(rt, error_constructor, "stackTraceLimit", value_module.from_number(0));
    }
    const warning = try function.construct(rt, error_constructor, &.{message}, error_constructor);
    if (conversions.to_boolean(try function.call(rt, is_writable, undefined_value, &.{}))) {
        try node_shared.set_property(rt, error_constructor, "stackTraceLimit", temporary_limit);
    }
    const string_constructor = try node_shared.state_get(rt, state, "String");
    const given_name = if (conversions.to_boolean(warning_type)) warning_type else text_value(rt, "Warning");
    try node_shared.set_property(rt, warning, "name", try function.call(rt, string_constructor, undefined_value, &.{given_name}));
    if (code != undefined_value) {
        try node_shared.set_property(rt, warning, "code", code);
    }
    if (detail != undefined_value) {
        try node_shared.set_property(rt, warning, "detail", detail);
    }
    var capture_from = ctor;
    if (!conversions.to_boolean(capture_from)) {
        capture_from = try node_shared.property(rt, try process_of(rt, state), "emitWarning");
    }
    const capture = try node_shared.state_get(rt, state, "ErrorCaptureStackTrace");
    _ = try function.call(rt, capture, undefined_value, &.{ warning, capture_from });
    return warning;
}

test {
    _ = @import("node-warnings.test.zig");
}
