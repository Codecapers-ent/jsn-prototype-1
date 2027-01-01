//
// Node's console: the global console object, the Console class a program makes its own
// consoles with, and the node:console module, which gives the global console and its
// methods. log, info, debug and dirxml write to the console's standard output stream,
// error, warn, trace and a failed assert to its standard error stream, each line
// formatted the way Node's util.format formats its arguments. The global console writes
// to the process's standard streams through the platform layer; a Console instance
// writes through the write method of the streams it was given.
//

const std = @import("std");
const array_module = @import("../array.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const inspect = @import("../inspect.zig");
const intern = @import("../intern.zig");
const json = @import("json.zig");
const node_uv_errors = @import("node-uv-errors.zig");
const number_format = @import("../number-format.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const platform_module = @import("../platform.zig");
const promise = @import("../promise.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const symbol = @import("../symbol.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const attribute = property_table.attribute;
const undefined_value = value_module.undefined_value;

//
// One console method: its name, the native body that runs it and the length Node gives
// it on Console.prototype and on a Console instance. The global console's copies have
// length 0, as Node's do. dirxml is log and groupCollapsed is group, under their own
// names, as Node defines them.
//
const Method = struct {
    name: []const u8,
    body: define.NativeBody,
    length: u32,
};

//
// Every console method, in the order Node defines them on a console and on
// Console.prototype.
//
const methods = [_]Method{
    .{ .name = "log", .body = console_log, .length = 0 },
    .{ .name = "info", .body = console_log, .length = 0 },
    .{ .name = "debug", .body = console_log, .length = 0 },
    .{ .name = "warn", .body = console_error, .length = 0 },
    .{ .name = "error", .body = console_error, .length = 0 },
    .{ .name = "dir", .body = console_dir, .length = 2 },
    .{ .name = "time", .body = console_time, .length = 0 },
    .{ .name = "timeEnd", .body = console_time_end, .length = 0 },
    .{ .name = "timeLog", .body = console_time_log, .length = 0 },
    .{ .name = "trace", .body = console_trace, .length = 0 },
    .{ .name = "assert", .body = console_assert, .length = 1 },
    .{ .name = "clear", .body = console_clear, .length = 0 },
    .{ .name = "count", .body = console_count, .length = 0 },
    .{ .name = "countReset", .body = console_count_reset, .length = 0 },
    .{ .name = "group", .body = console_group, .length = 0 },
    .{ .name = "groupEnd", .body = console_group_end, .length = 0 },
    .{ .name = "table", .body = console_table, .length = 2 },
    .{ .name = "dirxml", .body = console_log, .length = 0 },
    .{ .name = "groupCollapsed", .body = console_group, .length = 0 },
};

//
// The slot and name text of the console method `method`, one for each name, which both the
// Console class's prototype and each console use: the executable holds the method's code only
// when the program or a kept part of the runtime names it (define.member, docs/tree-shaking.md).
// A method left out is still defined, since a console's methods are enumerable and so listed by
// Object.keys and by printing the console, and throws if called, which nothing does, since
// nothing names it.
//
fn method_member(comptime method: Method) type {
    return define.member(method.name, method.body, @src());
}

//
// The names node:console exports after its default export, in the order the global
// console holds them.
//
pub const module_export_names = [_][]const u8{
    "log",        "info",       "debug",       "warn",      "error",
    "dir",        "time",       "timeEnd",     "timeLog",   "trace",
    "assert",     "clear",      "count",       "countReset", "group",
    "groupEnd",   "table",      "dirxml",      "groupCollapsed", "Console",
    "profile",    "profileEnd", "timeStamp",   "context",   "createTask",
};

//
// Installs the Console class and the global console object, which holds its own copy of
// every method, the Console class, and profile, profileEnd, timeStamp, context and
// createTask, which only the global console has.
//
pub fn install(rt: *Runtime) void {
    const state = make_state(rt);
    define.set_intrinsic(rt, .console_state, state);
    const console_class = create_console_class(rt, state);
    state_set(rt, state, "consoleClass", console_class);
    const global_console = create_console_object(rt, state, .{
        .prototype = runtime_state.intrinsic(rt, .object_prototype),
        .stdout = undefined_value,
        .stderr = undefined_value,
        .ignore_errors = true,
        .color_mode = string.string_from_latin1(rt, "auto"),
        .group_indent_width = 2,
        .inspect_options = undefined_value,
        .is_global = true,
    });
    state_set(rt, state, "globalConsole", global_console);
    define.set_intrinsic(rt, .console_object, global_console);
    const log = object.get_property(rt, global_console, define.key_of(rt, "log")) catch unreachable;
    assert(object.is_callable(log));
    define.set_intrinsic(rt, .console_log, log);
    const global = runtime_state.intrinsic(rt, .global_object);
    const global_attributes = attribute.writable | attribute.configurable;
    define.named_value(rt, global, "console", global_console, global_attributes);
    assert(value_module.is_object(global_console));
}

//
// Makes the state every console shares: the symbols Node keys a console's counts,
// colour mode and group indentation by, the Map of each console's inspect options, and
// the Console class and global console once they exist. It lives in an intrinsic, where
// JavaScript code cannot reach it. The Map of inspect options is made by the first console
// made with inspect options (register_inspect_options), so a program that makes none holds
// no Map built-ins for it. The name "countsSymbol" is a label here: the code that reads a
// console's counts names it, which keeps the code that makes the counts Map (counts_member).
//
pub fn make_state(rt: *Runtime) Value {
    const state = object.create_object(rt, value_module.null_value);
    assert(value_module.is_object(state));
    state_set(rt, state, runtime_state.label("countsSymbol"), make_symbol(rt, "counts"));
    state_set(rt, state, "colorModeSymbol", make_symbol(rt, "kColorMode"));
    state_set(rt, state, "isConsoleSymbol", make_symbol(rt, "kIsConsole"));
    state_set(rt, state, "indentWidthSymbol", make_symbol(rt, "kGroupIndentWidth"));
    state_set(rt, state, "indentationSymbol", make_symbol(rt, "kGroupIndentationString"));
    state_set(rt, state, "inspectOptionsMap", undefined_value);
    state_set(rt, state, "warningHintShown", value_module.false_value);
    return state;
}

//
// Makes a symbol with a description, as Node's internal console symbols are made.
//
pub fn make_symbol(rt: *Runtime, description: []const u8) Value {
    assert(description.len > 0);
    const made = symbol.create_symbol(rt, string.string_from_latin1(rt, description));
    assert(value_module.is_symbol(made));
    return made;
}

//
// Stores a value in the shared console state under a name.
//
pub fn state_set(rt: *Runtime, state: Value, name: []const u8, value: Value) void {
    assert(value_module.is_object(state));
    assert(name.len > 0);
    object.set_property(rt, state, define.key_of(rt, name), value) catch unreachable;
}

//
// Reads a value from the shared console state.
//
pub fn state_get(rt: *Runtime, state: Value, name: []const u8) Thrown!Value {
    assert(value_module.is_object(state));
    assert(name.len > 0);
    return object.get_property(rt, state, define.key_of(rt, name));
}

//
// Returns the shared console state of this runtime.
//
pub fn shared_state(rt: *Runtime) Value {
    const state = runtime_state.intrinsic(rt, .console_state);
    assert(value_module.is_object(state));
    return state;
}

//
// Makes the Console class: a constructor of length 1 whose prototype holds every method
// as an enumerable property, as Node defines them. The constructor is callable without
// new, as Node's is, and gives a new console either way.
//
pub fn create_console_class(rt: *Runtime, state: Value) Value {
    assert(value_module.is_object(state));
    const prototype = object.create_object(rt, runtime_state.intrinsic(rt, .object_prototype));
    assert(value_module.is_object(prototype));
    // The constructor's code is kept only when something names Console, as a method's is, since
    // only console.Console and node:console's Console reach it (define.kept_code).
    const constructor = function.create_native_function(
        rt,
        define.kept_code("Console", console_constructor, @src()),
        define.key_of(rt, runtime_state.label("Console")),
        1,
        .{ .constructor = true },
    );
    define.slots_of(constructor)[0] = state;
    object.define_property_with_attributes(
        rt,
        constructor,
        runtime_state.name_value(rt, .prototype),
        prototype,
        attribute.writable,
    );
    object.define_builtin_property(
        rt,
        prototype,
        runtime_state.name_value(rt, .constructor),
        constructor,
    );
    inline for (methods) |method| {
        const Member = method_member(method);
        const name_key = define.key_of(rt, &Member.text);
        const made = function.create_native_function(rt, define.member_code_or_left_out(Member), name_key, method.length, .{});
        define.slots_of(made)[0] = undefined_value;
        object.define_property_with_attributes(
            rt,
            prototype,
            name_key,
            made,
            attribute.writable | attribute.enumerable | attribute.configurable,
        );
    }
    assert(object.is_callable(constructor));
    return constructor;
}

//
// What one console is made with: its prototype, the streams it writes to (undefined for
// the global console, which writes to the process's streams), whether write errors are
// ignored, its colour mode, its group indentation width and its inspect options.
//
pub const ConsoleOptions = struct {
    prototype: Value,
    stdout: Value,
    stderr: Value,
    ignore_errors: bool,
    color_mode: Value,
    group_indent_width: u64,
    inspect_options: Value,
    is_global: bool,
};

//
// Makes one console object: its own copy of every method, bound to it so a detached
// method still writes to its streams, then the stream, error handler, ignore-errors
// and timer properties and the symbol-keyed counts, colour mode and indentation Node
// gives a console. The global console also holds the Console class, the inspector
// methods and accessors for its streams, in Node's order.
//
pub fn create_console_object(rt: *Runtime, state: Value, options: ConsoleOptions) Value {
    assert(value_module.is_object(state));
    assert(value_module.is_object(options.prototype));
    const made = object.create_object(rt, options.prototype);
    assert(value_module.is_object(made));
    inline for (methods) |method| {
        var length = method.length;
        if (options.is_global) {
            length = 0;
        }
        const Member = method_member(method);
        const name_key = define.key_of(rt, &Member.text);
        const function_value = function.create_native_function(
            rt,
            define.member_code_or_left_out(Member),
            name_key,
            length,
            .{},
        );
        define.slots_of(function_value)[0] = made;
        object.define_property_with_attributes(
            rt,
            made,
            name_key,
            function_value,
            attribute.writable | attribute.enumerable | attribute.configurable,
        );
    }
    if (options.is_global) {
        define_global_console_tail(rt, state, made, options);
    } else {
        define_hidden(rt, made, define.key_of(rt, "_stdout"), options.stdout);
        define_hidden(rt, made, define.key_of(rt, "_stderr"), options.stderr);
        define_error_handlers(rt, made);
        define_hidden(
            rt,
            made,
            define.key_of(rt, "_ignoreErrors"),
            value_module.from_boolean(options.ignore_errors),
        );
        define_times(rt, made);
    }
    define_console_symbols(rt, state, made, options);
    return made;
}

//
// Records the inspect options of a console the Console constructor made, in the Map of every
// console's inspect options, which the first console with options makes.
//
pub fn register_inspect_options(rt: *Runtime, state: Value, made: Value, inspect_options: Value) void {
    assert(value_module.is_object(made));
    assert(inspect_options != undefined_value);
    var map = state_get(rt, state, "inspectOptionsMap") catch unreachable;
    if (map == undefined_value) {
        map = make_map(rt);
        state_set(rt, state, "inspectOptionsMap", map);
    }
    _ = call_method(rt, map, "set", &.{ made, inspect_options }) catch unreachable;
}

//
// The code that makes a console's timers Map, kept when something names _times, as the timer
// methods do through times_of and a program does by reading console._times: a slot of the member
// _times (define.member), so a program that names neither holds no Map built-ins for it. Its
// body is not a method; define_times calls the code itself.
//
fn times_member() type {
    return define.member("_times", make_map_body, @src());
}

//
// The code that makes a console's counts Map, kept when something names countsSymbol, as
// console.count and console.countReset do through counts_of: a slot of that name, as
// times_member is.
//
fn counts_member() type {
    return define.member("countsSymbol", make_map_body, @src());
}

//
// Makes an empty Map, as times_member's and counts_member's code.
//
fn make_map_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = call;
    return make_map(rt);
}

//
// The Map that `Member`'s code makes, or null when the linker left the code out: then nothing
// in the program reads the property the Map would be the value of, since nothing names it and
// nothing lists keys, which would keep the code (docs/tree-shaking.md).
//
fn kept_map(rt: *Runtime, comptime Member: type) ?Value {
    const code = define.member_code(Member) orelse return null;
    const made = code(rt, undefined_value, undefined_value, 0, &[_]Value{}, undefined_value);
    assert(value_module.is_object(made));
    return made;
}

//
// Defines a console's hidden _times property, the Map of its timers. When the code that makes
// the Map was left out, nothing reads the property, so it holds undefined, or in the test version
// of the runtime a stand-in that stops a program reading it (define.define_left_out).
//
pub fn define_times(rt: *Runtime, made: Value) void {
    const key = define.key_of(rt, runtime_state.label("_times"));
    if (kept_map(rt, times_member())) |map| {
        define_hidden(rt, made, key, map);
    } else if (define.check_left_out) {
        define.define_left_out(rt, made, key);
    } else {
        define_hidden(rt, made, key, undefined_value);
    }
}

//
// Defines the properties after the methods on the global console, in Node's order: the
// error handlers, ignore-errors and timers, the Console class, profile, profileEnd,
// timeStamp, context and createTask, then accessors for the two streams.
//
pub fn define_global_console_tail(
    rt: *Runtime,
    state: Value,
    made: Value,
    options: ConsoleOptions,
) void {
    assert(value_module.is_object(made));
    assert(options.is_global);
    define_error_handlers(rt, made);
    define_hidden(rt, made, define.key_of(rt, "_ignoreErrors"), value_module.true_value);
    define_times(rt, made);
    const console_class = state_get(rt, state, "consoleClass") catch unreachable;
    assert(object.is_callable(console_class));
    define_enumerable(rt, made, runtime_state.label("Console"), console_class);
    define_bound_method(rt, made, "profile", console_profile, 0);
    define_bound_method(rt, made, "profileEnd", console_profile, 0);
    define_bound_method(rt, made, "timeStamp", console_profile, 0);
    define_bound_method(rt, made, "context", console_context, 1);
    define_bound_method(rt, made, "createTask", console_create_task, 0);
    define_stream_accessor(rt, made, "_stdout", console_stdout_get, console_stdout_set);
    define_stream_accessor(rt, made, "_stderr", console_stderr_get, console_stderr_set);
}

//
// Defines one enumerable method on a console, bound to it.
//
pub fn define_bound_method(
    rt: *Runtime,
    made: Value,
    name: []const u8,
    comptime body: define.NativeBody,
    length: u32,
) void {
    assert(value_module.is_object(made));
    assert(name.len > 0);
    const function_value = define.create_function(rt, body, define.key_of(rt, name), length);
    define.slots_of(function_value)[0] = made;
    define_enumerable(rt, made, name, function_value);
}

//
// Defines the two stream error handlers a console holds: anonymous functions of length
// 1 that do nothing, which a write adds as the stream's error listener and takes off
// again, so a stream error during the write is ignored where Node ignores it.
//
pub fn define_error_handlers(rt: *Runtime, made: Value) void {
    assert(value_module.is_object(made));
    const empty_name = string.string_from_latin1(rt, "");
    const stdout_handler = define.create_function(rt, console_noop, empty_name, 1);
    define_hidden(rt, made, define.key_of(rt, "_stdoutErrorHandler"), stdout_handler);
    const stderr_handler = define.create_function(rt, console_noop, empty_name, 1);
    define_hidden(rt, made, define.key_of(rt, "_stderrErrorHandler"), stderr_handler);
}

//
// A function that does nothing and gives undefined: a console's stream error handler.
//
pub fn console_noop(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    _ = call;
    return undefined_value;
}

//
// Defines an accessor for one of the global console's streams, not enumerable and
// configurable, as Node defines it.
//
pub fn define_stream_accessor(
    rt: *Runtime,
    made: Value,
    name: []const u8,
    comptime getter: define.NativeBody,
    comptime setter: define.NativeBody,
) void {
    assert(value_module.is_object(made));
    assert(name.len > 0);
    const key = define.key_of(rt, name);
    const getter_name = define.accessor_name(rt, key, "get ");
    const getter_function = define.create_function(rt, getter, getter_name, 0);
    define.slots_of(getter_function)[0] = made;
    const setter_name = define.accessor_name(rt, key, "set ");
    const setter_function = define.create_function(rt, setter, setter_name, 1);
    define.slots_of(setter_function)[0] = made;
    object.define_accessor_with_attributes(
        rt,
        made,
        key,
        getter_function,
        setter_function,
        attribute.configurable,
    );
}

//
// Defines the symbol-keyed properties of a console: its counts, colour mode, the mark
// that it is a console, its group indentation width and current indentation, and its
// Symbol.toStringTag. The global console also holds the internal functions Node keys
// by symbols there.
//
pub fn define_console_symbols(
    rt: *Runtime,
    state: Value,
    made: Value,
    options: ConsoleOptions,
) void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(made));
    if (options.is_global) {
        define_global_console_symbols(rt, made);
    }
    // The counts Map, under its symbol: as define_times does for _times.
    const counts = state_get(rt, state, runtime_state.label("countsSymbol")) catch unreachable;
    if (kept_map(rt, counts_member())) |map| {
        define_hidden(rt, made, counts, map);
    } else if (define.check_left_out) {
        define.define_left_out(rt, made, counts);
    } else {
        define_hidden(rt, made, counts, undefined_value);
    }
    const color_mode = state_get(rt, state, "colorModeSymbol") catch unreachable;
    define_hidden(rt, made, color_mode, options.color_mode);
    const is_console = state_get(rt, state, "isConsoleSymbol") catch unreachable;
    define_hidden(rt, made, is_console, value_module.true_value);
    const indent_width = state_get(rt, state, "indentWidthSymbol") catch unreachable;
    define_hidden(
        rt,
        made,
        indent_width,
        value_module.from_number(@floatFromInt(options.group_indent_width)),
    );
    const indentation = state_get(rt, state, "indentationSymbol") catch unreachable;
    define_hidden(rt, made, indentation, string.string_from_latin1(rt, ""));
    define.define_string_tag(rt, made, "console");
}

//
// Defines the internal symbol-keyed functions of the global console, in Node's order:
// the stream binding functions, the write function and the formatting functions.
//
pub fn define_global_console_symbols(rt: *Runtime, made: Value) void {
    assert(value_module.is_object(made));
    const entries = [_]struct { []const u8, define.NativeBody, u32 }{
        .{ "kBindStreamsEager", console_noop, 2 },
        .{ "kBindStreamsLazy", console_noop, 1 },
        .{ "kBindProperties", console_noop, 2 },
        .{ "kWriteToConsole", console_write_to_console, 2 },
        .{ "kGetInspectOptions", console_get_inspect_options, 1 },
        .{ "kFormatForStdout", console_format_for_stdout, 1 },
        .{ "kFormatForStderr", console_format_for_stderr, 1 },
    };
    inline for (entries) |entry| {
        const key = make_symbol(rt, entry[0]);
        const function_value = define.create_function(
            rt,
            entry[1],
            define.symbol_function_name(rt, key, ""),
            entry[2],
        );
        define.slots_of(function_value)[0] = made;
        define_hidden(rt, made, key, function_value);
    }
}

//
// Defines a writable, not enumerable, configurable data property, as Node defines a
// console's internal properties.
//
pub fn define_hidden(rt: *Runtime, target: Value, key: Value, value: Value) void {
    assert(value_module.is_object(target));
    assert(object.is_property_key(key));
    object.define_property_with_attributes(
        rt,
        target,
        key,
        value,
        attribute.writable | attribute.configurable,
    );
}

//
// Defines an enumerable, writable, configurable data property named by text, as Node
// defines a console's methods.
//
pub fn define_enumerable(rt: *Runtime, target: Value, name: []const u8, value: Value) void {
    assert(value_module.is_object(target));
    assert(name.len > 0);
    object.define_property_with_attributes(
        rt,
        target,
        define.key_of(rt, name),
        value,
        attribute.writable | attribute.enumerable | attribute.configurable,
    );
}

//
// Makes an empty Map from the intrinsic constructor, for a console's counts and timers.
//
pub fn make_map(rt: *Runtime) Value {
    const constructor = runtime_state.intrinsic(rt, .map_constructor);
    assert(object.is_callable(constructor));
    const made = function.construct(rt, constructor, &.{}, constructor) catch unreachable;
    assert(value_module.is_object(made));
    return made;
}

//
// Calls a method of an object by name and gives what it gives.
//
pub fn call_method(
    rt: *Runtime,
    target: Value,
    name: []const u8,
    arguments: []const Value,
) Thrown!Value {
    assert(value_module.is_object(target));
    assert(name.len > 0);
    const method = try object.get_property(rt, target, define.key_of(rt, name));
    return function.call(rt, method, target, arguments);
}

//
// The Console constructor: new Console(options) or new Console(stdout, stderr,
// ignoreErrors), and the same call without new. The options hold stdout and stderr
// streams, ignoreErrors, colorMode, groupIndentation and inspectOptions, checked as
// Node checks them, with Node's errors.
//
pub fn console_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = define.slots_of(call.callee)[0];
    assert(value_module.is_object(state));
    const first = define.argument(call, 0);
    var stdout = undefined_value;
    var stderr = undefined_value;
    var ignore_errors = true;
    var color_mode = string.string_from_latin1(rt, "auto");
    var group_indent_width: u64 = 2;
    var inspect_options = undefined_value;
    if (is_stream_like(rt, first) and try property_of(rt, first, "stdout") == undefined_value) {
        stdout = first;
        stderr = define.argument(call, 1);
        if (stderr == undefined_value) {
            stderr = stdout;
        }
        const given = define.argument(call, 2);
        if (given != undefined_value) {
            ignore_errors = conversions.to_boolean(given);
        }
    } else if (value_module.is_object(first)) {
        stdout = try property_of(rt, first, "stdout");
        stderr = try property_of(rt, first, "stderr");
        if (stderr == undefined_value) {
            stderr = stdout;
        }
        const given_ignore = try property_of(rt, first, "ignoreErrors");
        if (given_ignore != undefined_value) {
            ignore_errors = conversions.to_boolean(given_ignore);
        }
        color_mode = try read_color_mode(rt, first);
        group_indent_width = try read_group_indentation(rt, first);
        inspect_options = try read_inspect_options(rt, first);
    }
    try check_stream(rt, stdout, "stdout");
    try check_stream(rt, stderr, "stderr");
    var prototype = runtime_state.intrinsic(rt, .object_prototype);
    if (call.new_target != undefined_value) {
        const given = try property_of(rt, call.new_target, "prototype");
        if (value_module.is_object(given)) {
            prototype = given;
        }
    } else {
        const console_class = try state_get(rt, state, "consoleClass");
        prototype = try property_of(rt, console_class, "prototype");
    }
    const made = create_console_object(rt, state, .{
        .prototype = prototype,
        .stdout = stdout,
        .stderr = stderr,
        .ignore_errors = ignore_errors,
        .color_mode = color_mode,
        .group_indent_width = group_indent_width,
        .inspect_options = inspect_options,
        .is_global = false,
    });
    if (inspect_options != undefined_value) {
        register_inspect_options(rt, state, made, inspect_options);
    }
    return made;
}

//
// Reads a property of a value, giving undefined for a value that is not an object.
//
pub fn property_of(rt: *Runtime, target: Value, name: []const u8) Thrown!Value {
    assert(name.len > 0);
    if (!value_module.is_object(target)) {
        return undefined_value;
    }
    return object.get_property(rt, target, define.key_of(rt, name));
}

//
// Whether a value can be a console stream: an object with a write function.
//
pub fn is_stream_like(rt: *Runtime, value: Value) bool {
    if (!value_module.is_object(value)) {
        return false;
    }
    const write = object.get_property(rt, value, define.key_of(rt, "write")) catch {
        rt.pending_exception = undefined_value;
        return false;
    };
    return object.is_callable(write);
}

//
// Checks a console stream, throwing Node's ERR_CONSOLE_WRITABLE_STREAM error when the
// value is not an object with a write function.
//
pub fn check_stream(rt: *Runtime, stream: Value, name: []const u8) Thrown!void {
    assert(name.len > 0);
    if (is_stream_like(rt, stream)) {
        return;
    }
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, "Console expects a writable stream instance for ");
    errors.append_text(rt, &message, name);
    return throw_coded(rt, .type_error, "ERR_CONSOLE_WRITABLE_STREAM", &message);
}

//
// Reads and checks the colorMode option: 'auto', true or false, 'auto' when it is not
// given, with Node's ERR_INVALID_ARG_VALUE error for anything else.
//
pub fn read_color_mode(rt: *Runtime, options: Value) Thrown!Value {
    assert(value_module.is_object(options));
    const given = try property_of(rt, options, "colorMode");
    if (given == undefined_value) {
        return string.string_from_latin1(rt, "auto");
    }
    if (given == value_module.true_value or given == value_module.false_value) {
        return given;
    }
    if (value_module.is_string(given)) {
        var text: inspect.Text = .empty;
        defer text.deinit(runtime_state.system_allocator(rt));
        inspect.append_string_units(rt, &text, given);
        if (std.mem.eql(u8, text.items, "auto")) {
            return given;
        }
    }
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(
        rt,
        &message,
        "The argument 'colorMode' must be one of: 'auto', true, false. Received ",
    );
    try append_received(rt, &message, given);
    return throw_coded(rt, .type_error, "ERR_INVALID_ARG_VALUE", &message);
}

//
// Reads and checks the groupIndentation option: an integer from 0 to 1000, 2 when it
// is not given, with Node's errors for a value that is not a number, not an integer or
// out of range.
//
pub fn read_group_indentation(rt: *Runtime, options: Value) Thrown!u64 {
    assert(value_module.is_object(options));
    const given = try property_of(rt, options, "groupIndentation");
    if (given == undefined_value) {
        return 2;
    }
    if (!value_module.is_number(given)) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(
            rt,
            &message,
            "The \"groupIndentation\" argument must be of type number. Received ",
        );
        try append_received_type(rt, &message, given);
        return throw_coded(rt, .type_error, "ERR_INVALID_ARG_TYPE", &message);
    }
    const number = value_module.to_number_unchecked(given);
    if (number != @floor(number)) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(
            rt,
            &message,
            "The value of \"groupIndentation\" is out of range. It must be an integer. Received ",
        );
        try append_received(rt, &message, given);
        return throw_coded(rt, .range_error, "ERR_OUT_OF_RANGE", &message);
    }
    if (number < 0 or number > 1000) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(
            rt,
            &message,
            "The value of \"groupIndentation\" is out of range. " ++
                "It must be >= 0 && <= 1000. Received ",
        );
        try append_received(rt, &message, given);
        return throw_coded(rt, .range_error, "ERR_OUT_OF_RANGE", &message);
    }
    return @intFromFloat(number);
}

//
// Reads and checks the inspectOptions option: an object, or undefined when it is not
// given, with Node's ERR_INVALID_ARG_TYPE error for anything else.
//
pub fn read_inspect_options(rt: *Runtime, options: Value) Thrown!Value {
    assert(value_module.is_object(options));
    const given = try property_of(rt, options, "inspectOptions");
    if (given == undefined_value or value_module.is_object(given)) {
        return given;
    }
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(
        rt,
        &message,
        "The \"options.inspectOptions\" property must be of type object. Received ",
    );
    try append_received_type(rt, &message, given);
    return throw_coded(rt, .type_error, "ERR_INVALID_ARG_TYPE", &message);
}

//
// Appends a value as Node's errors name a received value: a string in quotes, anything
// else inspected.
//
pub fn append_received(rt: *Runtime, message: *errors.MessageText, value: Value) Thrown!void {
    assert(message.capacity >= message.items.len);
    var text: inspect.Text = .empty;
    defer text.deinit(runtime_state.system_allocator(rt));
    if (value_module.is_string(value)) {
        inspect.append_bytes(rt, &text, "'");
        inspect.append_string_units(rt, &text, value);
        inspect.append_bytes(rt, &text, "'");
    } else {
        try inspect.inspect(rt, &text, value);
    }
    errors.append_text(rt, message, text.items);
}

//
// Appends a value as Node's type errors name it: its type and the value, such as
// type string ('x').
//
pub fn append_received_type(
    rt: *Runtime,
    message: *errors.MessageText,
    value: Value,
) Thrown!void {
    assert(message.capacity >= message.items.len);
    errors.append_text(rt, message, "type ");
    errors.append_text(rt, message, type_name_of(value));
    errors.append_text(rt, message, " (");
    try append_received(rt, message, value);
    errors.append_text(rt, message, ")");
}

//
// Returns the type name Node's errors give a value.
//
pub fn type_name_of(value: Value) []const u8 {
    if (value == undefined_value) {
        return "undefined";
    }
    if (value == value_module.null_value) {
        return "object";
    }
    if (value_module.is_string(value)) {
        return "string";
    }
    if (value_module.is_number(value)) {
        return "number";
    }
    if (value_module.is_boolean(value)) {
        return "boolean";
    }
    if (value_module.is_symbol(value)) {
        return "symbol";
    }
    if (value_module.is_bigint(value)) {
        return "bigint";
    }
    if (object.is_callable(value)) {
        return "function";
    }
    return "object";
}

//
// Throws an error of a kind with Node's code property and message.
//
pub fn throw_coded(
    rt: *Runtime,
    kind: errors.ErrorKind,
    code: []const u8,
    message: *errors.MessageText,
) Thrown {
    assert(code.len > 0);
    assert(message.items.len > 0);
    errors.throw_built(rt, kind, message) catch {};
    const thrown = rt.pending_exception;
    if (value_module.is_object(thrown)) {
        object.set_property(
            rt,
            thrown,
            define.key_of(rt, "code"),
            string.string_from_latin1(rt, code),
        ) catch {
            rt.pending_exception = thrown;
        };
    }
    return error.Thrown;
}

//
// Returns the console a method call belongs to: the console the method was bound to,
// or `this` for a method taken from Console.prototype. A receiver that is not a
// console throws as Node's method does.
//
pub fn instance_of(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    var bound = undefined_value;
    if (value_module.is_object(call.callee)) {
        bound = define.slots_of(call.callee)[0];
    }
    if (value_module.is_object(bound)) {
        return bound;
    }
    if (call.this == undefined_value or call.this == value_module.null_value) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, "Cannot read properties of ");
        errors.append_text(rt, &message, type_name_of(call.this));
        errors.append_text(rt, &message, " (reading 'Symbol(kWriteToConsole)')");
        return errors.throw_built(rt, .type_error, &message);
    }
    if (!value_module.is_object(call.this)) {
        return errors.throw_type_error(rt, "this[kFormatForStdout] is not a function");
    }
    const state = shared_state(rt);
    const is_console = try state_get(rt, state, "isConsoleSymbol");
    const mark = try object.get_property(rt, call.this, is_console);
    if (mark != value_module.true_value) {
        return errors.throw_type_error(rt, "this[kFormatForStdout] is not a function");
    }
    return call.this;
}

//
// Returns the inspect options of a console, undefined when it has none.
//
pub fn inspect_options_of(rt: *Runtime, instance: Value) Thrown!Value {
    assert(value_module.is_object(instance));
    const state = shared_state(rt);
    const map = try state_get(rt, state, "inspectOptionsMap");
    // No console has been made with inspect options yet.
    if (map == undefined_value) return undefined_value;
    return call_method(rt, map, "get", &.{instance});
}

//
// Whether a console is the global console.
//
pub fn is_global_console(rt: *Runtime, instance: Value) bool {
    assert(value_module.is_object(instance));
    return instance == runtime_state.intrinsic(rt, .console_object);
}

//
// Writes one formatted line to a console's stream: the text indented by its open
// groups, with a line break, in one write.
//
pub fn write_console_line(
    rt: *Runtime,
    instance: Value,
    stream: platform_module.Stream,
    text: []const u8,
) Thrown!void {
    assert(value_module.is_object(instance));
    var line: inspect.Text = .empty;
    defer line.deinit(runtime_state.system_allocator(rt));
    const indentation = try indentation_of(rt, instance);
    append_indented(rt, &line, indentation, text);
    inspect.append_bytes(rt, &line, "\n");
    try write_console_bytes(rt, instance, stream, line.items);
}

//
// Appends text with the group indentation before its first line and after every line
// break inside it, as Node indents a console's output.
//
pub fn append_indented(
    rt: *Runtime,
    line: *inspect.Text,
    indentation: u64,
    text: []const u8,
) void {
    assert(line.capacity >= line.items.len);
    inspect.append_repeated(rt, line, ' ', indentation);
    for (text, 0..) |byte, position| {
        inspect.append_bytes(rt, line, text[position .. position + 1]);
        if (byte == '\n' and position + 1 < text.len) {
            inspect.append_repeated(rt, line, ' ', indentation);
        }
    }
}

//
// Returns how many columns a console's open groups indent its lines by.
//
pub fn indentation_of(rt: *Runtime, instance: Value) Thrown!u64 {
    assert(value_module.is_object(instance));
    const state = shared_state(rt);
    const key = try state_get(rt, state, "indentationSymbol");
    const held = try object.get_property(rt, instance, key);
    if (!value_module.is_string(held)) {
        return 0;
    }
    var text: inspect.Text = .empty;
    defer text.deinit(runtime_state.system_allocator(rt));
    inspect.append_string_units(rt, &text, held);
    return text.items.len;
}

//
// Writes bytes to a console's stream. The global console writes to the process's
// stream through the platform layer, keeping Node's failed-write rule, unless its
// stream was replaced; a Console instance writes through its stream's write method,
// adding its error handler as the stream's error listener for the write, and ignoring
// a write error where its ignoreErrors is set.
//
pub fn write_console_bytes(
    rt: *Runtime,
    instance: Value,
    stream: platform_module.Stream,
    bytes: []const u8,
) Thrown!void {
    assert(value_module.is_object(instance));
    assert(bytes.len > 0);
    const target = try stream_of(rt, instance, stream);
    if (is_global_console(rt, instance) and is_process_stream(rt, stream, target)) {
        const code = platform_module.write_bytes_code(&rt.platform, stream, bytes);
        if (code != 0 and stream == .standard_output) {
            note_failed_write(rt, code);
        }
        return;
    }
    try write_to_stream(rt, instance, stream, target, bytes);
}

//
// Returns the stream a console writes to for standard output or standard error.
//
pub fn stream_of(
    rt: *Runtime,
    instance: Value,
    stream: platform_module.Stream,
) Thrown!Value {
    assert(value_module.is_object(instance));
    if (stream == .standard_output) {
        return property_of(rt, instance, "_stdout");
    }
    return property_of(rt, instance, "_stderr");
}

//
// Whether a stream value is the process's own stream, or no stream at all, so the
// global console writes through the platform layer as it did before process loaded.
//
pub fn is_process_stream(rt: *Runtime, stream: platform_module.Stream, target: Value) bool {
    if (target == undefined_value) {
        return true;
    }
    const global = runtime_state.intrinsic(rt, .global_object);
    const process = object.get_property(rt, global, define.key_of(rt, "process")) catch {
        rt.pending_exception = undefined_value;
        return false;
    };
    if (!value_module.is_object(process)) {
        return false;
    }
    const name = if (stream == .standard_output) "stdout" else "stderr";
    const held = object.get_property(rt, process, define.key_of(rt, name)) catch {
        rt.pending_exception = undefined_value;
        return false;
    };
    return held == target;
}

//
// Writes bytes through a stream's write method, as Node writes to a console stream:
// the console's error handler is added with the stream's once method and taken off
// with removeListener after the write, and a stream with no once method is not written
// to at all. A write that throws is ignored where the console's ignoreErrors is set.
//
pub fn write_to_stream(
    rt: *Runtime,
    instance: Value,
    stream: platform_module.Stream,
    target: Value,
    bytes: []const u8,
) Thrown!void {
    assert(value_module.is_object(instance));
    assert(bytes.len > 0);
    var handler_name: []const u8 = "_stderrErrorHandler";
    if (stream == .standard_output) {
        handler_name = "_stdoutErrorHandler";
    }
    const handler = try property_of(rt, instance, handler_name);
    const error_name = string.string_from_latin1(rt, "error");
    const ignore = try property_of(rt, instance, "_ignoreErrors");
    var write_result: Thrown!Value = undefined_value;
    if (value_module.is_object(target)) {
        const once = try property_of(rt, target, "once");
        if (object.is_callable(once)) {
            _ = try function.call(rt, once, target, &.{ error_name, handler });
            write_result = write_stream_text(rt, target, bytes);
        }
    }
    if (value_module.is_object(target)) {
        const remove = try property_of(rt, target, "removeListener");
        if (!object.is_callable(remove)) {
            if (write_result) |_| {} else |_| {
                rt.pending_exception = undefined_value;
            }
            return errors.throw_type_error(rt, "stream.removeListener is not a function");
        }
        _ = function.call(rt, remove, target, &.{ error_name, handler }) catch |failure| {
            if (write_result) |_| {} else |_| {
                rt.pending_exception = undefined_value;
            }
            return failure;
        };
    }
    if (write_result) |_| {
        return;
    } else |failure| {
        if (conversions.to_boolean(ignore)) {
            rt.pending_exception = undefined_value;
            return;
        }
        return failure;
    }
}

//
// Calls a stream's write method with text.
//
pub fn write_stream_text(rt: *Runtime, target: Value, bytes: []const u8) Thrown!Value {
    assert(bytes.len > 0);
    if (!value_module.is_object(target)) {
        return errors.throw_type_error(rt, "stream.write is not a function");
    }
    const write = try property_of(rt, target, "write");
    if (!object.is_callable(write)) {
        return errors.throw_type_error(rt, "stream.write is not a function");
    }
    const text = string.string_from_wtf8(rt, bytes);
    return function.call(rt, write, target, &.{text});
}

//
// console.log, console.info, console.debug and console.dirxml: the arguments formatted
// to the console's standard output.
//
pub fn console_log(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const instance = try instance_of(rt, call);
    try write_formatted(rt, instance, .standard_output, call.arguments);
    return undefined_value;
}

//
// console.error and console.warn: the arguments formatted to the console's standard
// error.
//
pub fn console_error(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const instance = try instance_of(rt, call);
    try write_formatted(rt, instance, .standard_error, call.arguments);
    return undefined_value;
}

//
// Formats arguments with a console's inspect options and writes them as one line.
//
pub fn write_formatted(
    rt: *Runtime,
    instance: Value,
    stream: platform_module.Stream,
    arguments: []const Value,
) Thrown!void {
    assert(value_module.is_object(instance));
    var text: inspect.Text = .empty;
    defer text.deinit(runtime_state.system_allocator(rt));
    const options = try inspect_options_of(rt, instance);
    try format_arguments_with_options(rt, &text, arguments, options);
    try write_console_line(rt, instance, stream, text.items);
}

//
// console.trace: "Trace: " and the formatted arguments, to standard error. Node adds
// the call stack after the line; jsn keeps no source positions for native frames, so
// the stack lines are left out, as docs/node-modules.md records.
//
pub fn console_trace(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const instance = try instance_of(rt, call);
    var text: inspect.Text = .empty;
    defer text.deinit(runtime_state.system_allocator(rt));
    inspect.append_bytes(rt, &text, "Trace");
    if (call.arguments.len > 0) {
        inspect.append_bytes(rt, &text, ": ");
        const options = try inspect_options_of(rt, instance);
        try format_arguments_with_options(rt, &text, call.arguments, options);
    }
    try write_console_line(rt, instance, .standard_error, text.items);
    return undefined_value;
}

//
// console.assert: nothing when the first argument is truthy, else "Assertion failed"
// and the other arguments to standard error, a string message after a colon.
//
pub fn console_assert(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const instance = try instance_of(rt, call);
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
        const options = try inspect_options_of(rt, instance);
        try format_arguments_with_options(rt, &text, rest, options);
    }
    try write_console_line(rt, instance, .standard_error, text.items);
    return undefined_value;
}

//
// console.dir: the first argument inspected with the options given, over the console's
// inspect options, strings quoted, to standard output.
//
pub fn console_dir(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const instance = try instance_of(rt, call);
    var text: inspect.Text = .empty;
    defer text.deinit(runtime_state.system_allocator(rt));
    const value = define.argument(call, 0);
    const given = define.argument(call, 1);
    const held = try inspect_options_of(rt, instance);
    const options = try merged_options(rt, held, given);
    try inspect.inspect_with_options(rt, &text, value, options);
    try write_console_line(rt, instance, .standard_output, text.items);
    return undefined_value;
}

//
// Returns inspect options holding the console's options with the given options over
// them, as console.dir reads its options argument.
//
pub fn merged_options(rt: *Runtime, held: Value, given: Value) Thrown!Value {
    if (!value_module.is_object(given)) {
        return held;
    }
    if (!value_module.is_object(held)) {
        return given;
    }
    const merged = object.create_plain_object(rt);
    assert(value_module.is_object(merged));
    try copy_option_keys(rt, merged, held);
    try copy_option_keys(rt, merged, given);
    return merged;
}

//
// Copies the own enumerable string-keyed properties of an options object onto another.
//
pub fn copy_option_keys(rt: *Runtime, target: Value, source: Value) Thrown!void {
    assert(value_module.is_object(target));
    assert(value_module.is_object(source));
    var keys: std.ArrayList(Value) = .empty;
    defer keys.deinit(runtime_state.system_allocator(rt));
    runtime_state.root_values(rt, &keys.items);
    defer runtime_state.unroot_values(rt, &keys.items);
    try __table_keys(rt, source, &keys);
    for (keys.items) |key| {
        const value = try object.get_property(rt, source, key);
        try object.set_property(rt, target, key, value);
    }
}

//
// console.group and console.groupCollapsed: logs the arguments, if any, then indents
// later lines by the console's group indentation width.
//
pub fn console_group(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const instance = try instance_of(rt, call);
    if (call.arguments.len > 0) {
        try write_formatted(rt, instance, .standard_output, call.arguments);
    }
    const state = shared_state(rt);
    const width_key = try state_get(rt, state, "indentWidthSymbol");
    const width_value = try object.get_property(rt, instance, width_key);
    var width: u64 = 2;
    if (value_module.is_number(width_value)) {
        const number = value_module.to_number_unchecked(width_value);
        if (number > 0 and number <= 1000) {
            width = @intFromFloat(number);
        }
    }
    const indentation = try indentation_of(rt, instance);
    try set_indentation(rt, instance, indentation + width);
    return undefined_value;
}

//
// console.groupEnd: indents later lines by the group indentation width less, never
// below no indentation.
//
pub fn console_group_end(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const instance = try instance_of(rt, call);
    const state = shared_state(rt);
    const width_key = try state_get(rt, state, "indentWidthSymbol");
    const width_value = try object.get_property(rt, instance, width_key);
    var width: u64 = 2;
    if (value_module.is_number(width_value)) {
        const number = value_module.to_number_unchecked(width_value);
        if (number > 0 and number <= 1000) {
            width = @intFromFloat(number);
        }
    }
    const indentation = try indentation_of(rt, instance);
    var next: u64 = 0;
    if (indentation > width) {
        next = indentation - width;
    }
    try set_indentation(rt, instance, next);
    return undefined_value;
}

//
// Stores a console's current group indentation as a string of spaces, as Node holds it.
//
pub fn set_indentation(rt: *Runtime, instance: Value, indentation: u64) Thrown!void {
    assert(value_module.is_object(instance));
    var text: inspect.Text = .empty;
    defer text.deinit(runtime_state.system_allocator(rt));
    inspect.append_repeated(rt, &text, ' ', indentation);
    const state = shared_state(rt);
    const key = try state_get(rt, state, "indentationSymbol");
    try object.set_property(rt, instance, key, string.string_from_wtf8(rt, text.items));
}

//
// console.count: "<label>: <calls so far>" for the label, "default" when none is given.
//
pub fn console_count(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const instance = try instance_of(rt, call);
    var label: inspect.Text = .empty;
    defer label.deinit(runtime_state.system_allocator(rt));
    try __append_label(rt, &label, call.arguments);
    const counts = try counts_of(rt, instance);
    const key = string.string_from_wtf8(rt, label.items);
    const held = try call_method(rt, counts, "get", &.{key});
    var count: u64 = 1;
    if (value_module.is_number(held)) {
        count = @intFromFloat(value_module.to_number_unchecked(held) + 1);
    }
    const count_value = value_module.from_number(@floatFromInt(count));
    _ = try call_method(rt, counts, "set", &.{ key, count_value });
    inspect.append_bytes(rt, &label, ": ");
    inspect.append_integer(rt, &label, count);
    try write_console_line(rt, instance, .standard_output, label.items);
    return undefined_value;
}

//
// console.countReset: sets the label's counter back to zero, or warns that it has none,
// as Node warns through process.emitWarning.
//
pub fn console_count_reset(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const instance = try instance_of(rt, call);
    var label: inspect.Text = .empty;
    defer label.deinit(runtime_state.system_allocator(rt));
    try __append_label(rt, &label, call.arguments);
    const counts = try counts_of(rt, instance);
    const key = string.string_from_wtf8(rt, label.items);
    const held = try call_method(rt, counts, "has", &.{key});
    if (held == value_module.true_value) {
        _ = try call_method(rt, counts, "set", &.{ key, value_module.from_number(0) });
        return undefined_value;
    }
    var warning: inspect.Text = .empty;
    defer warning.deinit(runtime_state.system_allocator(rt));
    inspect.append_bytes(rt, &warning, "Count for '");
    inspect.append_bytes(rt, &warning, label.items);
    inspect.append_bytes(rt, &warning, "' does not exist");
    try write_warning(rt, warning.items);
    return undefined_value;
}

//
// Returns the counts Map of a console.
//
pub fn counts_of(rt: *Runtime, instance: Value) Thrown!Value {
    assert(value_module.is_object(instance));
    const state = shared_state(rt);
    const key = try state_get(rt, state, "countsSymbol");
    const counts = try object.get_property(rt, instance, key);
    if (!value_module.is_object(counts)) {
        return errors.throw_type_error(rt, "this[Symbol(counts)] is not a Map");
    }
    return counts;
}

//
// console.time: starts a timer for the label, warning when the label already has one.
//
pub fn console_time(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const instance = try instance_of(rt, call);
    var label: inspect.Text = .empty;
    defer label.deinit(runtime_state.system_allocator(rt));
    try __append_label(rt, &label, call.arguments);
    const times = try times_of(rt, instance);
    const key = string.string_from_wtf8(rt, label.items);
    const held = try call_method(rt, times, "has", &.{key});
    if (held == value_module.true_value) {
        var warning: inspect.Text = .empty;
        defer warning.deinit(runtime_state.system_allocator(rt));
        inspect.append_bytes(rt, &warning, "Label '");
        inspect.append_bytes(rt, &warning, label.items);
        inspect.append_bytes(rt, &warning, "' already exists for console.time()");
        try write_warning(rt, warning.items);
        return undefined_value;
    }
    const start = monotonic_pair(rt);
    _ = try call_method(rt, times, "set", &.{ key, start });
    return undefined_value;
}

//
// console.timeEnd: writes "<label>: <duration>" and takes the timer out, warning when
// the label has no timer.
//
pub fn console_time_end(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const instance = try instance_of(rt, call);
    try write_timer(rt, instance, call.arguments, "timeEnd", true);
    return undefined_value;
}

//
// console.timeLog: writes "<label>: <duration>" and the other arguments, keeping the
// timer, warning when the label has no timer.
//
pub fn console_time_log(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const instance = try instance_of(rt, call);
    try write_timer(rt, instance, call.arguments, "timeLog", false);
    return undefined_value;
}

//
// Writes a timer's label and duration, with any arguments after the label formatted
// after it, taking the timer out when `ending` is set.
//
pub fn write_timer(
    rt: *Runtime,
    instance: Value,
    arguments: []const Value,
    method: []const u8,
    ending: bool,
) Thrown!void {
    assert(value_module.is_object(instance));
    assert(method.len > 0);
    var label: inspect.Text = .empty;
    defer label.deinit(runtime_state.system_allocator(rt));
    try __append_label(rt, &label, arguments);
    const times = try times_of(rt, instance);
    const key = string.string_from_wtf8(rt, label.items);
    const start = try call_method(rt, times, "get", &.{key});
    if (start == undefined_value) {
        var warning: inspect.Text = .empty;
        defer warning.deinit(runtime_state.system_allocator(rt));
        inspect.append_bytes(rt, &warning, "No such label '");
        inspect.append_bytes(rt, &warning, label.items);
        inspect.append_bytes(rt, &warning, "' for console.");
        inspect.append_bytes(rt, &warning, method);
        inspect.append_bytes(rt, &warning, "()");
        try write_warning(rt, warning.items);
        return;
    }
    if (ending) {
        _ = try call_method(rt, times, "delete", &.{key});
    }
    var text: inspect.Text = .empty;
    defer text.deinit(runtime_state.system_allocator(rt));
    inspect.append_bytes(rt, &text, label.items);
    inspect.append_bytes(rt, &text, ": ");
    append_duration(rt, &text, try elapsed_nanoseconds(rt, start));
    if (arguments.len > 1) {
        inspect.append_bytes(rt, &text, " ");
        const options = try inspect_options_of(rt, instance);
        try format_arguments_with_options(rt, &text, arguments[1..], options);
    }
    try write_console_line(rt, instance, .standard_output, text.items);
}

//
// Returns the timers Map of a console.
//
pub fn times_of(rt: *Runtime, instance: Value) Thrown!Value {
    assert(value_module.is_object(instance));
    const times = try property_of(rt, instance, "_times");
    if (!value_module.is_object(times)) {
        return errors.throw_type_error(rt, "this._times is not a Map");
    }
    return times;
}

//
// Returns the monotonic clock as a [seconds, nanoseconds] pair, as Node holds a
// timer's start in _times.
//
pub fn monotonic_pair(rt: *Runtime) Value {
    const nanoseconds = platform_module.monotonic_nanoseconds(&rt.platform);
    assert(nanoseconds >= 0);
    const pair = array_module.create_array(rt, 2);
    assert(value_module.is_object(pair));
    object.set_property(
        rt,
        pair,
        value_module.from_number(0),
        value_module.from_number(@floatFromInt(nanoseconds / 1_000_000_000)),
    ) catch unreachable;
    object.set_property(
        rt,
        pair,
        value_module.from_number(1),
        value_module.from_number(@floatFromInt(nanoseconds % 1_000_000_000)),
    ) catch unreachable;
    return pair;
}

//
// Returns the nanoseconds since a timer's [seconds, nanoseconds] start pair.
//
pub fn elapsed_nanoseconds(rt: *Runtime, start: Value) Thrown!u64 {
    assert(value_module.is_object(start));
    const seconds_value = try object.get_property(rt, start, value_module.from_number(0));
    const nanoseconds_value = try object.get_property(rt, start, value_module.from_number(1));
    var start_nanoseconds: u64 = 0;
    if (value_module.is_number(seconds_value) and value_module.is_number(nanoseconds_value)) {
        const seconds = value_module.to_number_unchecked(seconds_value);
        const nanoseconds = value_module.to_number_unchecked(nanoseconds_value);
        start_nanoseconds = @intFromFloat(seconds * 1_000_000_000 + nanoseconds);
    }
    const now = platform_module.monotonic_nanoseconds(&rt.platform);
    if (now <= start_nanoseconds) {
        return 0;
    }
    return now - start_nanoseconds;
}

//
// Appends a duration as Node's console.timeEnd writes it: milliseconds with up to
// three decimal places under a second, seconds with three from a second, minutes and
// seconds from a minute, and hours, minutes and seconds from an hour.
//
pub fn append_duration(rt: *Runtime, text: *inspect.Text, nanoseconds: u64) void {
    assert(text.capacity >= text.items.len);
    const milliseconds = @as(f64, @floatFromInt(nanoseconds)) / 1_000_000;
    var buffer: [64]u8 = undefined;
    if (milliseconds < 1000) {
        const written = std.fmt.bufPrint(&buffer, "{d:.3}", .{milliseconds}) catch unreachable;
        inspect.append_bytes(rt, text, trim_decimal_zeros(written));
        inspect.append_bytes(rt, text, "ms");
        return;
    }
    const seconds = milliseconds / 1000;
    if (seconds < 60) {
        const written = std.fmt.bufPrint(&buffer, "{d:.3}", .{seconds}) catch unreachable;
        inspect.append_bytes(rt, text, written);
        inspect.append_bytes(rt, text, "s");
        return;
    }
    const whole_seconds: u64 = @intFromFloat(@floor(seconds));
    const minutes = whole_seconds / 60;
    const rest_seconds = seconds - @as(f64, @floatFromInt(minutes * 60));
    if (minutes < 60) {
        inspect.append_integer(rt, text, minutes);
        inspect.append_bytes(rt, text, "m ");
        const written = std.fmt.bufPrint(&buffer, "{d:.3}", .{rest_seconds}) catch unreachable;
        inspect.append_bytes(rt, text, written);
        inspect.append_bytes(rt, text, "s");
        return;
    }
    const hours = minutes / 60;
    inspect.append_integer(rt, text, hours);
    inspect.append_bytes(rt, text, "h ");
    inspect.append_integer(rt, text, minutes % 60);
    inspect.append_bytes(rt, text, "m ");
    const written = std.fmt.bufPrint(&buffer, "{d:.3}", .{rest_seconds}) catch unreachable;
    inspect.append_bytes(rt, text, written);
    inspect.append_bytes(rt, text, "s");
}

//
// Returns decimal text with trailing zeros and a trailing point taken off.
//
pub fn trim_decimal_zeros(text: []const u8) []const u8 {
    assert(text.len > 0);
    var end = text.len;
    while (end > 0 and text[end - 1] == '0') {
        end -= 1;
    }
    if (end > 0 and text[end - 1] == '.') {
        end -= 1;
    }
    if (end == 0) {
        return "0";
    }
    return text[0..end];
}

//
// Writes a warning as Node's process.emitWarning writes one with no listener: one line
// on standard error naming the process, with Node's hint after the first warning.
//
pub fn write_warning(rt: *Runtime, message: []const u8) Thrown!void {
    assert(message.len > 0);
    var text: inspect.Text = .empty;
    defer text.deinit(runtime_state.system_allocator(rt));
    inspect.append_bytes(rt, &text, "(node:");
    inspect.append_integer(rt, &text, platform_module.process_id(&rt.platform));
    inspect.append_bytes(rt, &text, ") Warning: ");
    inspect.append_bytes(rt, &text, message);
    inspect.append_bytes(rt, &text, "\n");
    const state = shared_state(rt);
    const shown = try state_get(rt, state, "warningHintShown");
    if (shown != value_module.true_value) {
        state_set(rt, state, "warningHintShown", value_module.true_value);
        inspect.append_bytes(
            rt,
            &text,
            "(Use `node --trace-warnings ...` to show where the warning was created)\n",
        );
    }
    _ = platform_module.write_bytes(&rt.platform, .standard_error, text.items);
}

//
// console.clear: writes the clear-screen escapes to standard output when it is a
// terminal, and nothing when it is not, as Node does.
//
pub fn console_clear(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const instance = try instance_of(rt, call);
    const target = try stream_of(rt, instance, .standard_output);
    var is_tty = false;
    if (is_global_console(rt, instance) and is_process_stream(rt, .standard_output, target)) {
        is_tty = platform_module.stream_is_tty(&rt.platform, .standard_output);
    } else if (value_module.is_object(target)) {
        const held = try property_of(rt, target, "isTTY");
        is_tty = conversions.to_boolean(held);
    }
    if (!is_tty) {
        return undefined_value;
    }
    try write_console_bytes(rt, instance, .standard_output, "\x1b[1;1H");
    try write_console_bytes(rt, instance, .standard_output, "\x1b[0J");
    return undefined_value;
}

//
// console.profile, console.profileEnd and console.timeStamp on the global console:
// they mark the inspector's timeline in Node and write nothing, so here they do
// nothing and give undefined.
//
pub fn console_profile(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = try instance_of(rt, call);
    return undefined_value;
}

//
// console.context: a new console writing to the global console's streams, with its own
// counts, timers and groups, holding every method and the inspector methods, as Node's
// context console does.
//
pub fn console_context(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const instance = try instance_of(rt, call);
    const state = shared_state(rt);
    const stdout = try stream_of(rt, instance, .standard_output);
    const stderr = try stream_of(rt, instance, .standard_error);
    const made = create_console_object(rt, state, .{
        .prototype = runtime_state.intrinsic(rt, .object_prototype),
        .stdout = stdout,
        .stderr = stderr,
        .ignore_errors = true,
        .color_mode = string.string_from_latin1(rt, "auto"),
        .group_indent_width = 2,
        .inspect_options = try inspect_options_of(rt, instance),
        .is_global = false,
    });
    assert(value_module.is_object(made));
    define_bound_method(rt, made, "profile", console_profile, 0);
    define_bound_method(rt, made, "profileEnd", console_profile, 0);
    define_bound_method(rt, made, "timeStamp", console_profile, 0);
    return made;
}

//
// console.createTask: a task object whose run method runs a function, as Node's
// inspector task does. The name must be a non-empty string.
//
pub fn console_create_task(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = try instance_of(rt, call);
    const name = define.argument(call, 0);
    var valid = false;
    if (value_module.is_string(name)) {
        var text: inspect.Text = .empty;
        defer text.deinit(runtime_state.system_allocator(rt));
        inspect.append_string_units(rt, &text, name);
        valid = text.items.len > 0;
    }
    if (!valid) {
        return errors.throw_error(rt, .@"error", "First argument must be a non-empty string.");
    }
    const task = object.create_plain_object(rt);
    assert(value_module.is_object(task));
    const run = define.create_function(rt, console_task_run, define.key_of(rt, "run"), 0);
    define.slots_of(run)[0] = task;
    define_enumerable(rt, task, "run", run);
    return task;
}

//
// A task's run method: runs the function given, with no arguments, and gives what it
// gives. Anything else throws as Node's task does.
//
pub fn console_task_run(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const target = define.argument(call, 0);
    if (!object.is_callable(target)) {
        return errors.throw_error(rt, .@"error", "First argument must be a function.");
    }
    return function.call(rt, target, undefined_value, &.{});
}

//
// The global console's _stdout getter: the stream it writes to, the process's standard
// output when none was assigned.
//
pub fn console_stdout_get(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const instance = try instance_of(rt, call);
    return held_stream(rt, instance, "_stdout", "stdout");
}

//
// The global console's _stderr getter: the stream it writes to, the process's standard
// error when none was assigned.
//
pub fn console_stderr_get(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const instance = try instance_of(rt, call);
    return held_stream(rt, instance, "_stderr", "stderr");
}

//
// Returns a stream assigned to the global console, or the process's stream of that name
// when none was assigned and process has loaded.
//
pub fn held_stream(
    rt: *Runtime,
    instance: Value,
    held_name: []const u8,
    process_name: []const u8,
) Thrown!Value {
    assert(value_module.is_object(instance));
    assert(held_name.len > 0);
    const held = try state_get(rt, shared_state(rt), held_name);
    if (held != undefined_value) {
        return held;
    }
    const global = runtime_state.intrinsic(rt, .global_object);
    const process = try object.get_property(rt, global, define.key_of(rt, "process"));
    if (!value_module.is_object(process)) {
        return undefined_value;
    }
    return property_of(rt, process, process_name);
}

//
// The global console's _stdout setter: assigns the stream it writes to.
//
pub fn console_stdout_set(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = try instance_of(rt, call);
    state_set(rt, shared_state(rt), "_stdout", define.argument(call, 0));
    return undefined_value;
}

//
// The global console's _stderr setter: assigns the stream it writes to.
//
pub fn console_stderr_set(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = try instance_of(rt, call);
    state_set(rt, shared_state(rt), "_stderr", define.argument(call, 0));
    return undefined_value;
}

//
// The global console's internal write function: writes text to a stream, the process's
// standard output or standard error when the stream is one of those.
//
pub fn console_write_to_console(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const instance = try instance_of(rt, call);
    const target = define.argument(call, 0);
    const text_value = define.argument(call, 1);
    var text: inspect.Text = .empty;
    defer text.deinit(runtime_state.system_allocator(rt));
    if (value_module.is_string(text_value)) {
        inspect.append_string_units(rt, &text, text_value);
    }
    if (is_process_stream(rt, .standard_output, target)) {
        try write_console_bytes(rt, instance, .standard_output, text.items);
    } else if (is_process_stream(rt, .standard_error, target)) {
        try write_console_bytes(rt, instance, .standard_error, text.items);
    } else {
        try write_to_stream(rt, instance, .standard_output, target, text.items);
    }
    return undefined_value;
}

//
// The global console's internal inspect-options function: the options its formatting
// uses, or an empty object when it has none.
//
pub fn console_get_inspect_options(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const instance = try instance_of(rt, call);
    const options = try inspect_options_of(rt, instance);
    if (value_module.is_object(options)) {
        return options;
    }
    return object.create_plain_object(rt);
}

//
// The global console's internal format function for standard output: formats its
// arguments as console.log does and gives the text.
//
pub fn console_format_for_stdout(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const instance = try instance_of(rt, call);
    var text: inspect.Text = .empty;
    defer text.deinit(runtime_state.system_allocator(rt));
    const options = try inspect_options_of(rt, instance);
    try format_arguments_with_options(rt, &text, call.arguments, options);
    return string.string_from_wtf8(rt, text.items);
}

//
// The global console's internal format function for standard error: formats its
// arguments as console.error does and gives the text.
//
pub fn console_format_for_stderr(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return console_format_for_stdout(rt, call);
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
// Formats the arguments as one line and writes it to `stream` of the global console,
// for the compiled code fast path of console.log("constant").
//
pub fn write_line(
    rt: *Runtime,
    stream: platform_module.Stream,
    arguments: []const Value,
) Thrown!void {
    const instance = runtime_state.intrinsic(rt, .console_object);
    assert(value_module.is_object(instance));
    try write_formatted(rt, instance, stream, arguments);
}

//
// The errors a write to a standard stream gives, from libuv's table: a program that only writes
// with console.log holds these and not the whole table.
//
const write_errors = blk: {
    const names = [_][]const u8{
        "EAGAIN", "EBADF", "EFBIG", "EINVAL", "EIO", "ENOSPC", "ENXIO", "EOF", "EPERM", "EPIPE",
    };
    @setEvalBranchQuota(20_000);
    var found: [names.len]node_uv_errors.UvError = undefined;
    for (names, &found) |name, *entry| {
        entry.* = for (node_uv_errors.uv_errors) |known| {
            if (std.mem.eql(u8, known.name, name)) {
                break known;
            }
        } else unreachable;
    }
    break :blk found;
};

//
// The name and message of a failed write's error, whose bytes the caller's buffer holds, and
// whether a libuv stream made it, which sets its properties in another order than fs.writeSync.
//
pub const WriteError = struct {
    name: []const u8,
    message: []const u8,
    through_stream: bool,
};

//
// Returns the name and message node gives the error of a write to standard output or standard
// error that failed with libuv's error code `code`. node writes to a file with fs.writeSync, whose
// error holds libuv's message, and to a pipe or a terminal through a libuv stream, whose error
// holds the name alone. Only a pipe or a terminal gives EPIPE, EAGAIN and EOF.
//
pub fn describe_write_error(
    rt: *Runtime,
    stream: platform_module.Stream,
    code: i32,
    buffer: *[128]u8,
) WriteError {
    assert(code < 0);
    // libuv's name and message for a code it doesn't know, such as Linux's EDQUOT.
    const unknown = std.fmt.bufPrint(buffer[0..32], "Unknown system error {d}", .{code}) catch unreachable;
    const known: node_uv_errors.UvError = for (write_errors) |entry| {
        if (node_uv_errors.code_on(entry, rt.platform.os) == code) {
            break entry;
        }
    } else .{ .name = unknown, .message = unknown, .linux = code, .macos = code, .windows = code };
    const through_stream = for ([_][]const u8{ "EPIPE", "EAGAIN", "EOF" }) |name| {
        if (std.mem.eql(u8, known.name, name)) {
            break true;
        }
    } else platform_module.stream_is_tty(&rt.platform, stream);
    const message = if (through_stream)
        std.fmt.bufPrint(buffer[32..], "write {s}", .{known.name}) catch unreachable
    else
        std.fmt.bufPrint(buffer[32..], "{s}: {s}, write", .{ known.name, known.message }) catch unreachable;
    return .{ .name = known.name, .message = message, .through_stream = through_stream };
}

//
// Writes on standard error what node prints when a failed write with libuv's error code `code`
// ends the program.
//
pub fn report_unhandled_write_error(rt: *Runtime, stream: platform_module.Stream, code: i32) void {
    var buffer: [128]u8 = undefined;
    const described = describe_write_error(rt, stream, code, &buffer);
    const parts = [_][]const u8{
        "node:events:505\n    throw er; // Unhandled 'error' event\n    ^\n\nError: ",
        described.message,
        "\n",
    };
    for (parts) |part| {
        _ = platform_module.write_bytes(&rt.platform, .standard_error, part);
    }
}

//
// Records a write to standard output that failed with libuv's error code `code`. In node the write marks process.stdout errored and
// queues the 'error' event on the next tick, so further writes before that tick join the same
// error (see process_failed_writes).
//
pub fn note_failed_write(rt: *Runtime, code: i32) void {
    assert(code < 0);
    // Once the process global has loaded, process.stdout keeps the stream's state, as in node.
    if (rt.write_failed_hook != value_module.undefined_value) {
        _ = function.call(rt, rt.write_failed_hook, value_module.undefined_value, &.{value_module.from_number(@floatFromInt(code))}) catch {
            _ = promise.take_exception(rt);
        };
        return;
    }
    if (!rt.standard_output_failed) {
        rt.standard_output_error = code;
    }
    rt.standard_output_failed = true;
}

//
// Node's tick queue, for failed writes: runs where node processes its next ticks, which is after
// the entry module, after each turn of the microtask queue and after each timer or immediate.
// The first error console emits on process.stdout finds the no-op listener console adds, and
// is ignored. Once one has been emitted, console no longer adds the listener, so the next
// failed write raises an unhandled 'error' event and ends the program with exit code 1.
//
pub fn process_failed_writes(rt: *Runtime) void {
    if (!rt.standard_output_failed) {
        return;
    }
    rt.standard_output_failed = false;
    if (rt.standard_output_error_emitted) {
        report_unhandled_write_error(rt, .standard_output, rt.standard_output_error);
        platform_module.exit_process(&rt.platform, 1);
    }
    rt.standard_output_error_emitted = true;
}

//
// util.format: when the first argument is a string, its %s %d %i %f %j %o %O %c and %%
// directives take the next arguments; every remaining argument follows, a space before each,
// strings as they are and other values inspected.
//
pub fn format_arguments(rt: *Runtime, text: *inspect.Text, arguments: []const Value) Thrown!void {
    return format_arguments_with_options(rt, text, arguments, undefined_value);
}

//
// util.format with inspect options, as a console with inspectOptions formats: the
// directives and remaining arguments of format_arguments, with values inspected under
// the options.
//
pub fn format_arguments_with_options(
    rt: *Runtime,
    text: *inspect.Text,
    arguments: []const Value,
    options: Value,
) Thrown!void {
    var next: usize = 0;
    if (arguments.len > 0 and value_module.is_string(arguments[0])) {
        next = 1;
        if (arguments.len == 1) {
            inspect.append_string_units(rt, text, arguments[0]);
        } else {
            next = try __format_directives(rt, text, arguments, options);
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
            try inspect.inspect_with_options(rt, text, value, options);
        }
    }
}

//
// Expands the directives of the format string arguments[0]; returns the index of the first
// argument no directive took.
//
pub fn __format_directives(
    rt: *Runtime,
    text: *inspect.Text,
    arguments: []const Value,
    options: Value,
) Thrown!usize {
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
        try __format_directive(rt, text, directive, arguments[next], options);
        next += 1;
        position += 2;
    }
    return next;
}

//
// Appends one argument as a format directive takes it.
//
pub fn __format_directive(
    rt: *Runtime,
    text: *inspect.Text,
    directive: u8,
    value: Value,
    options: Value,
) Thrown!void {
    switch (directive) {
        's' => {
            if (value_module.is_string(value)) {
                inspect.append_string_units(rt, text, value);
            } else if (value_module.is_object(value)) {
                try inspect_with_depth_options(rt, text, value, 0, options);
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
            try inspect_with_depth_options(rt, text, value, 4, options);
        },
        'O' => {
            try inspect.inspect_with_options(rt, text, value, options);
        },
        'c' => {},
        else => unreachable,
    }
}

//
// Inspects a value at a depth limit under inspect options, as the %s and %o directives
// do: the options with their depth replaced by the limit.
//
pub fn inspect_with_depth_options(
    rt: *Runtime,
    text: *inspect.Text,
    value: Value,
    depth: u64,
    options: Value,
) Thrown!void {
    assert(text.capacity >= text.items.len);
    if (!value_module.is_object(options)) {
        return inspect.inspect_with_depth(rt, text, value, depth);
    }
    const merged = object.create_plain_object(rt);
    assert(value_module.is_object(merged));
    try copy_option_keys(rt, merged, options);
    try object.set_property(
        rt,
        merged,
        define.key_of(rt, "depth"),
        value_module.from_number(@floatFromInt(depth)),
    );
    return inspect.inspect_with_options(rt, text, value, merged);
}

//
// JSON.stringify's code, for %j, as the slot below holds it.
//
pub const JsonStringify = *const fn (rt: *Runtime, call: *const NativeCall) Thrown!Value;

//
// JSON.stringify's code, which jsn_keep_program_lookups in exports.zig keeps, and with it the
// slot's target, for every program that is not plain console output (linker.zig's
// program_lookups_symbol): only such a program can give the console a format string.
//
pub const kept_json_stringify: JsonStringify = &json.stringify;

//
// JSON.stringify's code for %j, in a section whose references keep nothing in the runtime
// package, so the slot is null in a program that gives the console no format string, and then
// no %j can be reached. A var, so the compiler cannot read the value it starts with in its place.
//
pub var json_stringify_slot: ?JsonStringify linksection(json_stringify_section) = kept_json_stringify;

//
// The section of json_stringify_slot.
//
const json_stringify_section = if (@import("builtin").os.tag == .freestanding) ".data.rel.ro.jsn_weak.console_json" else switch (@import("builtin").object_format) {
    .macho => "__DATA,__data",
    .coff => ".data",
    else => ".data",
};

//
// The code of JSON.stringify for %j, or null when the executable left it out.
//
pub fn json_stringify() ?JsonStringify {
    // Read through a volatile pointer, so the optimizer cannot put the value the slot starts
    // with in its place.
    const slot: *const volatile ?JsonStringify = &json_stringify_slot;
    return slot.*;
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
    const stringify = json_stringify() orelse return define.throw_left_out(rt);
    const result = stringify(rt, &call) catch |failure| {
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

//
// One column of console.table: its header and one cell per row ('' where the row has none).
//
pub const TableColumn = struct {
    header: inspect.Text = .empty,
    cells: []inspect.Text = &.{},
};

//
// Appends a property key as Node prints it in a table header or index cell (no quotes).
//
pub fn __append_table_key(rt: *Runtime, text: *inspect.Text, key: Value) void {
    if (object.index_of_key(key)) |index| {
        inspect.append_integer(rt, text, index);
    } else {
        inspect.append_string_units(rt, text, key);
    }
}

//
// Object.keys of a value: own enumerable string keys in order (a primitive has none here).
//
pub fn __table_keys(rt: *Runtime, value: Value, keys: *std.ArrayList(Value)) Thrown!void {
    if (!value_module.is_object(value)) {
        return;
    }
    const all = try object.own_property_keys(rt, value);
    for (object.keys_of(all)) |key| {
        if (value_module.is_symbol(key)) {
            continue;
        }
        var descriptor: object.PropertyDescriptor = .{};
        if (!try object.get_own_property(rt, value, key, &descriptor)) {
            continue;
        }
        if (descriptor.fields & object.descriptor_field.enumerable == 0) {
            continue;
        }
        keys.append(runtime_state.system_allocator(rt), key) catch inspect.out_of_memory(rt);
    }
}

//
// Node's console.table cell formatting: depth 0, or -1 (just [Object]) for a non-array object with
// more than two keys.
//
pub fn __append_table_value(rt: *Runtime, text: *inspect.Text, value: Value) Thrown!void {
    if (value_module.is_object(value) and object_layout.class_of(value) != .array) {
        var keys: std.ArrayList(Value) = .empty;
        defer keys.deinit(runtime_state.system_allocator(rt));
        runtime_state.root_values(rt, &keys.items);
        defer runtime_state.unroot_values(rt, &keys.items);
        try __table_keys(rt, value, &keys);
        if (keys.items.len > 2 and !object.is_callable(value)) {
            inspect.append_bytes(rt, text, "[Object]");
            return;
        }
    }
    try inspect.inspect_with_depth(rt, text, value, 0);
}

//
// The column whose header is `header`, added at the end if new.
//
pub fn __table_column(rt: *Runtime, columns: *std.ArrayList(TableColumn), header: []const u8, rows: usize) *TableColumn {
    const gpa = runtime_state.system_allocator(rt);
    for (columns.items) |*column| {
        if (std.mem.eql(u8, column.header.items, header)) {
            return column;
        }
    }
    var column: TableColumn = .{};
    inspect.append_bytes(rt, &column.header, header);
    column.cells = gpa.alloc(inspect.Text, rows) catch inspect.out_of_memory(rt);
    for (column.cells) |*cell| {
        cell.* = .empty;
    }
    columns.append(gpa, column) catch inspect.out_of_memory(rt);
    return &columns.items[columns.items.len - 1];
}

//
// The display width of UTF-8 text (one column per code point).
//
pub fn table_text_width(bytes: []const u8) u64 {
    var width: u64 = 0;
    for (bytes) |byte| {
        if (byte & 0xC0 != 0x80) {
            width += 1;
        }
    }
    return width;
}

//
// Appends one table row: each cell padded to its column's width with a space on each side.
//
pub fn append_table_row(rt: *Runtime, text: *inspect.Text, cells: []const []const u8, widths: []const u64) void {
    inspect.append_bytes(rt, text, "│");
    for (cells, widths) |cell, width| {
        inspect.append_bytes(rt, text, " ");
        inspect.append_bytes(rt, text, cell);
        inspect.append_repeated(rt, text, ' ', width - table_text_width(cell) + 1);
        inspect.append_bytes(rt, text, "│");
    }
}

//
// Appends a horizontal rule of the table: `left`, dashes per column joined by `middle`, `right`.
//
pub fn append_table_rule(rt: *Runtime, text: *inspect.Text, widths: []const u64, left: []const u8, middle: []const u8, right: []const u8) void {
    inspect.append_bytes(rt, text, left);
    for (widths, 0..) |width, position| {
        if (position > 0) {
            inspect.append_bytes(rt, text, middle);
        }
        for (0..width + 2) |_| {
            inspect.append_bytes(rt, text, "─");
        }
    }
    inspect.append_bytes(rt, text, right);
}

//
// Renders the header row and the columns as Node's renderTable does (no trailing line break).
//
pub fn render_table(rt: *Runtime, text: *inspect.Text, columns: []const TableColumn, rows: usize) void {
    const gpa = runtime_state.system_allocator(rt);
    const widths = gpa.alloc(u64, columns.len) catch inspect.out_of_memory(rt);
    defer gpa.free(widths);
    const cells = gpa.alloc([]const u8, columns.len) catch inspect.out_of_memory(rt);
    defer gpa.free(cells);
    for (columns, 0..) |column, position| {
        widths[position] = table_text_width(column.header.items);
        for (column.cells) |cell| {
            widths[position] = @max(widths[position], table_text_width(cell.items));
        }
        cells[position] = column.header.items;
    }
    append_table_rule(rt, text, widths, "┌", "┬", "┐\n");
    append_table_row(rt, text, cells, widths);
    append_table_rule(rt, text, widths, "\n├", "┼", "┤");
    for (0..rows) |row| {
        for (columns, 0..) |column, position| {
            cells[position] = column.cells[row].items;
        }
        inspect.append_bytes(rt, text, "\n");
        append_table_row(rt, text, cells, widths);
    }
    append_table_rule(rt, text, widths, "\n└", "┴", "┘");
}

//
// Whether a value is an array, as Array.isArray answers.
//
pub fn is_array_value(rt: *Runtime, value: Value) bool {
    if (!value_module.is_object(value)) {
        return false;
    }
    const array_constructor = runtime_state.intrinsic(rt, .array_constructor);
    const is_array_key = define.key_of(rt, "isArray");
    const is_array = object.get_property(rt, array_constructor, is_array_key) catch {
        rt.pending_exception = undefined_value;
        return false;
    };
    const result = function.call(rt, is_array, array_constructor, &.{value}) catch {
        rt.pending_exception = undefined_value;
        return false;
    };
    return result == value_module.true_value;
}

//
// console.table(data, properties): a box-drawn table of an object's rows (Node's format); a
// primitive is logged as console.log logs it.
//
pub fn console_table(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const instance = try instance_of(rt, call);
    if (call.arguments.len > 1 and call.arguments[1] != undefined_value and
        !is_array_value(rt, call.arguments[1]))
    {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(
            rt,
            &message,
            "The \"properties\" argument must be an instance of Array. Received ",
        );
        try append_received_type(rt, &message, call.arguments[1]);
        return throw_coded(rt, .type_error, "ERR_INVALID_ARG_TYPE", &message);
    }
    if (call.arguments.len == 0 or !value_module.is_object(call.arguments[0])) {
        const first = call.arguments[0..@min(call.arguments.len, 1)];
        try write_formatted(rt, instance, .standard_output, first);
        return undefined_value;
    }
    const gpa = runtime_state.system_allocator(rt);
    const data = call.arguments[0];
    // The properties argument's elements, kept in `property_list` while the table is built.
    // A getter can make an element that nothing else holds, so the list is a root.
    var property_list: std.ArrayList(Value) = .empty;
    defer property_list.deinit(gpa);
    runtime_state.root_values(rt, &property_list.items);
    defer runtime_state.unroot_values(rt, &property_list.items);
    var properties: ?*const std.ArrayList(Value) = null;
    if (call.arguments.len > 1 and value_module.is_object(call.arguments[1])) {
        const length = try conversions.to_number(rt, try object.get_property(rt, call.arguments[1], intern.intern_latin1(rt, "length")));
        var index: u32 = 0;
        while (@as(f64, @floatFromInt(index)) < length) : (index += 1) {
            const element = try object.get_property(rt, call.arguments[1], value_module.from_number(@floatFromInt(index)));
            property_list.append(gpa, element) catch inspect.out_of_memory(rt);
        }
        properties = &property_list;
    }
    var index_keys: std.ArrayList(Value) = .empty;
    defer index_keys.deinit(gpa);
    runtime_state.root_values(rt, &index_keys.items);
    defer runtime_state.unroot_values(rt, &index_keys.items);
    try __table_keys(rt, data, &index_keys);
    const rows = index_keys.items.len;
    var columns: std.ArrayList(TableColumn) = .empty;
    defer {
        for (columns.items) |*column| {
            column.header.deinit(gpa);
            for (column.cells) |*cell| {
                cell.deinit(gpa);
            }
            gpa.free(column.cells);
        }
        columns.deinit(gpa);
    }
    const index_column = __table_column(rt, &columns, "(index)", rows);
    for (index_keys.items, 0..) |key, row| {
        __append_table_key(rt, &index_column.cells[row], key);
    }
    var values: TableColumn = .{};
    values.cells = gpa.alloc(inspect.Text, rows) catch inspect.out_of_memory(rt);
    for (values.cells) |*cell| {
        cell.* = .empty;
    }
    defer {
        for (values.cells) |*cell| {
            cell.deinit(gpa);
        }
        gpa.free(values.cells);
    }
    var has_primitives = false;
    var header: inspect.Text = .empty;
    defer header.deinit(gpa);
    for (index_keys.items, 0..) |index_key, row| {
        const item = try object.get_property(rt, data, index_key);
        const primitive = !value_module.is_object(item);
        if (properties == null and primitive) {
            has_primitives = true;
            try __append_table_value(rt, &values.cells[row], item);
            continue;
        }
        var keys: std.ArrayList(Value) = .empty;
        defer keys.deinit(gpa);
        runtime_state.root_values(rt, &keys.items);
        defer runtime_state.unroot_values(rt, &keys.items);
        if (properties) |list| {
            keys.appendSlice(gpa, list.items) catch inspect.out_of_memory(rt);
        } else {
            try __table_keys(rt, item, &keys);
        }
        for (keys.items) |raw_key| {
            const key = try conversions.to_property_key(rt, raw_key);
            header.clearRetainingCapacity();
            __append_table_key(rt, &header, key);
            const column = __table_column(rt, &columns, header.items, rows);
            if (primitive) {
                continue;
            }
            var descriptor: object.PropertyDescriptor = .{};
            if (!try object.get_own_property(rt, item, key, &descriptor)) {
                continue;
            }
            const cell_value = try object.get_property(rt, item, key);
            try __append_table_value(rt, &column.cells[row], cell_value);
        }
    }
    if (has_primitives) {
        var column = __table_column(rt, &columns, "Values", rows);
        std.mem.swap([]inspect.Text, &column.cells, &values.cells);
    }
    var text: inspect.Text = .empty;
    defer text.deinit(gpa);
    render_table(rt, &text, columns.items, rows);
    try write_console_line(rt, instance, .standard_output, text.items);
    return undefined_value;
}
