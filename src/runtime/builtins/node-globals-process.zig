//
// Implements node:internal/globals/process in Zig: the process global, and
// node:process's default export. It is an EventEmitter, as node's is, with the process's
// facts (platform, arch, pid, version), its arguments and environment, its clocks and
// resource use, the standard streams, exit and exitCode with the 'beforeExit' and 'exit'
// events, nextTick, emitWarning and signal listeners. The runtime runs the tick queue,
// the two events and signal delivery through the hooks
// this module gives it, and this file calls the natives in node-process.zig directly.
// node-modules.zig evaluates the module by calling evaluate_process here.
// docs/node-modules.md explains the process global and how native modules work.
//

const std = @import("std");
const array = @import("../array.zig");
const async_context = @import("../async-context.zig");
const builtin = @import("builtin");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const inspect = @import("../inspect.zig");
const ipc_channel = @import("node-ipc-channel.zig");
const node_commonjs = @import("node-commonjs.zig");
const node_errors = @import("node-errors.zig");
const node_fs = @import("node-fs.zig");
const node_modules = @import("node-modules.zig");
const node_native = @import("node-native.zig");
const node_os = @import("node-os.zig");
const node_process = @import("node-process.zig");
const node_shared = @import("node-shared.zig");
const node_buffer = @import("node-buffer.zig");
const node_url = @import("node-url.zig");
const node_util = @import("node-util.zig");
const object_layout = @import("../object-layout.zig");
const typed_array_object = @import("../typed-array-object.zig");
const object = @import("../object.zig");
const operators = @import("../operators.zig");
const platform_module = @import("../platform.zig");
const proxy = @import("../proxy.zig");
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
// The version of node whose behaviour jsn follows.
//
const node_version = "26.15.0";

//
// Makes the process global and fills the module's default export with it. The
// dependencies are node:events, node:internal/errors and node:internal/warnings, in that
// order.
//
pub fn evaluate_process(rt: *Runtime, index: u64) Thrown!void {
    const state = try make_module_state(rt, index);
    const process = try create_process(rt, state);
    node_shared.state_set(rt, state, "process", process);
    const stdout = try make_stream(rt, state, 1);
    node_shared.state_set(rt, state, "stdout", stdout);
    const stderr = try make_stream(rt, state, 2);
    node_shared.state_set(rt, state, "stderr", stderr);
    const stdin = try make_stdin(rt, state);
    node_shared.state_set(rt, state, "stdin", stdin);
    try define_process_properties(rt, state, process);
    try install_process_hooks(rt, state);
    const write_warning = try node_shared.state_get(rt, state, "writeWarning");
    _ = try call_event_emitter_method(
        rt,
        state,
        process,
        "on",
        &.{ node_shared.text_value(rt, "warning"), write_warning },
    );
    node_shared.define_global(rt, "process", process, false);
    try setup_child_process_ipc_channel(rt, state, index, process);
    try node_modules.set_export(rt, index, "default", process);
    const get_support = node_shared.make_plain_function(
        rt,
        get_source_maps_support_body,
        "getSourceMapsSupport",
        0,
        state,
    );
    try node_modules.set_export(rt, index, "getSourceMapsSupport", get_support);
    const set_support = node_shared.make_plain_function(
        rt,
        set_source_maps_support_body,
        "setSourceMapsSupport",
        1,
        state,
    );
    try node_modules.set_export(rt, index, "setSourceMapsSupport", set_support);
    assert(value_module.is_object(process));
}

//
// node's setupChildProcessIpcChannel, which runs before the program does: when the parent
// started this process with an IPC channel, NODE_CHANNEL_FD names its descriptor. The
// variable and NODE_CHANNEL_SERIALIZATION_MODE are taken out of the environment, so a child
// of this process does not inherit them, and the channel is set up on the process object,
// as child_process._forkChild does (node-ipc-channel.zig), giving process.send,
// process.connected, process.disconnect and process.channel.
//
pub fn setup_child_process_ipc_channel(
    rt: *Runtime,
    state: Value,
    index: u64,
    process: Value,
) Thrown!void {
    const environment = try node_shared.state_get(rt, state, "env");
    const fd_text = try node_shared.property(rt, environment, "NODE_CHANNEL_FD");
    if (!value_module.is_string(fd_text) or string.length_of(fd_text) == 0) {
        return;
    }
    const parse_int = try node_shared.read_global(rt, "parseInt");
    const radix = value_module.from_number(10);
    const parsed = try function.call(rt, parse_int, undefined_value, &.{ fd_text, radix });
    const fd = value_module.to_number_unchecked(parsed);
    _ = try object.delete(rt, environment, define.key_of(rt, "NODE_CHANNEL_FD"));
    const mode_key = define.key_of(rt, "NODE_CHANNEL_SERIALIZATION_MODE");
    const mode_text = try object.get_property(rt, environment, mode_key);
    var mode: []const u8 = "json";
    if (value_module.is_string(mode_text) and string.equals_latin1(rt, mode_text, "advanced")) {
        mode = "advanced";
    }
    _ = try object.delete(rt, environment, mode_key);
    // node asserts fd >= 0; a value that is no descriptor leaves the process without a
    // channel instead of stopping it.
    if (!(fd >= 0 and fd < 1 << 31)) {
        return;
    }
    // The descriptor the channel is read and written through: the number itself on Linux and
    // macOS, and on Windows the handle the parent passed at that C runtime descriptor.
    const descriptor = platform_module.inherited_descriptor(&rt.platform, @intFromFloat(fd));
    if (descriptor < 0) {
        return;
    }
    // A Worker's process: the channel is the Worker's own, which node:worker_threads opens,
    // and the process gets no process.send, as a worker thread has none.
    var buffer: [32]u8 = undefined;
    if (platform_module.environment_variable(&rt.platform, "JSN_WORKER_ENTRY", &buffer) != null) {
        rt.worker_channel_fd = descriptor;
        _ = try object.delete(rt, environment, define.key_of(rt, "JSN_WORKER_ENTRY"));
        return;
    }
    const emitter = try node_shared.state_get(rt, state, "EventEmitter");
    const shared = try ipc_channel.make_shared(rt, index, 1, emitter, process);
    _ = try ipc_channel.fork_child(rt, shared, descriptor, mode);
}

//
// Makes the shared state of the module: the exit code and exiting flag, the tick queue,
// the symbol a stream's console-write-failed handler sits under, and the EventEmitter,
// error and warning values the module took from its dependencies.
//
pub fn make_module_state(rt: *Runtime, index: u64) Thrown!Value {
    const state = node_shared.make_state(rt);
    node_shared.state_set(rt, state, "exitCode", undefined_value);
    node_shared.state_set(rt, state, "exiting", value_module.false_value);
    node_shared.state_set(rt, state, "tickQueue", node_shared.make_array(rt));
    node_shared.state_set(rt, state, "signalInstalled", object.create_plain_object(rt));
    node_shared.state_set(rt, state, "finalizationCallbacks", node_shared.make_array(rt));
    const before_exit_callbacks = node_shared.make_array(rt);
    node_shared.state_set(rt, state, "finalizationBeforeExitCallbacks", before_exit_callbacks);
    const support = try make_source_maps_support(rt, false, false, false);
    node_shared.state_set(rt, state, "sourceMapsSupport", support);
    node_shared.state_set(rt, state, "execveWarned", value_module.false_value);
    node_shared.state_set(rt, state, "captureFn", value_module.null_value);
    node_shared.state_set(rt, state, "auxiliaryCallbacks", node_shared.make_array(rt));
    node_shared.state_set(rt, state, "reportFlag", value_module.false_value);
    const allowed = try make_empty_set(rt);
    node_shared.state_set(rt, state, "allowedNodeEnvironmentFlags", allowed);
    const finalization = try make_finalization(rt, state);
    node_shared.state_set(rt, state, "finalization", finalization);
    const report = try make_report(rt, state);
    node_shared.state_set(rt, state, "report", report);
    const environment = try make_environment(rt, state);
    node_shared.state_set(rt, state, "env", environment);
    const symbol_constructor = try node_shared.read_global(rt, "Symbol");
    const description = node_shared.text_value(rt, "kConsoleWriteFailed");
    const symbol = try function.call(rt, symbol_constructor, undefined_value, &.{description});
    node_shared.state_set(rt, state, "kConsoleWriteFailed", symbol);
    const event_emitter = try node_modules.dependency_export(rt, index, 0, "EventEmitter");
    node_shared.state_set(rt, state, "EventEmitter", event_emitter);
    const error_names = [_][]const u8{
        "ERR_INVALID_ARG_TYPE",  "ERR_INVALID_ARG_VALUE", "ERR_OUT_OF_RANGE",
        "ERR_UNKNOWN_ENCODING",  "validateFunction",      "validateInteger",
        "validateNumber",        "validateString",        "validateArray",
        "validateObject",        "validateBoolean",
    };
    for (error_names) |name| {
        const value = try node_modules.dependency_export(rt, index, 1, name);
        node_shared.state_set(rt, state, name, value);
    }
    const write_warning = try node_modules.dependency_export(rt, index, 2, "writeWarning");
    node_shared.state_set(rt, state, "writeWarning", write_warning);
    assert(value_module.is_object(state));
    return state;
}

//
// Makes the process object: an EventEmitter with Symbol.toStringTag "process", as the
// JavaScript made it with Object.create(EventEmitter.prototype) and
// EventEmitter.call(process).
//
pub fn create_process(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const event_emitter = try node_shared.state_get(rt, state, "EventEmitter");
    const emitter_prototype = try node_shared.property(rt, event_emitter, "prototype");
    const prototype = object.create_object(rt, emitter_prototype);
    const constructor = node_shared.make_plain_function(
        rt,
        process_constructor,
        "process",
        0,
        state,
    );
    const constructor_attributes = attribute.writable | attribute.configurable;
    object.define_property_with_attributes(
        rt,
        prototype,
        define.key_of(rt, "constructor"),
        constructor,
        constructor_attributes,
    );
    try define_signal_methods(rt, state, prototype);
    const process = object.create_object(rt, prototype);
    _ = try function.call(rt, event_emitter, process, &.{});
    const tag_key = runtime_state.well_known_symbol(rt, .to_string_tag);
    const tag = node_shared.text_value(rt, "process");
    const tag_attributes = attribute.writable | attribute.configurable;
    object.define_property_with_attributes(rt, process, tag_key, tag, tag_attributes);
    assert(value_module.is_object(process));
    return process;
}

//
// The process constructor on the process prototype, which node gives and a program
// does not call to make another process: it gives undefined.
//
pub fn process_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    assert(call.callee != undefined_value);
    return node_shared.finish_construct(made, undefined_value);
}

//
// Defines the EventEmitter listener methods on the process prototype, wrapped so a
// signal listener installs the system's signal handler and keeps the runtime's count
// of signal listeners current, as node's process does for a signal name. The methods
// keep node's names and lengths and are not enumerable, as class methods are.
//
pub fn define_signal_methods(rt: *Runtime, state: Value, prototype: Value) Thrown!void {
    assert(value_module.is_object(prototype));
    const methods = [_]struct { name: []const u8, function_name: []const u8, length: u32 }{
        .{ .name = "on", .function_name = "addListener", .length = 2 },
        .{ .name = "addListener", .function_name = "addListener", .length = 2 },
        .{ .name = "once", .function_name = "once", .length = 2 },
        .{ .name = "prependListener", .function_name = "prependListener", .length = 2 },
        .{ .name = "prependOnceListener", .function_name = "prependOnceListener", .length = 2 },
        .{ .name = "removeListener", .function_name = "removeListener", .length = 2 },
        .{ .name = "off", .function_name = "removeListener", .length = 2 },
        .{ .name = "removeAllListeners", .function_name = "removeAllListeners", .length = 1 },
    };
    inline for (methods) |method| {
        const made = node_shared.make_plain_function(
            rt,
            signal_listener_method,
            method.function_name,
            method.length,
            state,
        );
        define.slots_of(made)[1] = node_shared.text_value(rt, method.name);
        const attributes = attribute.writable | attribute.configurable;
        object.define_property_with_attributes(
            rt,
            prototype,
            define.key_of(rt, method.name),
            made,
            attributes,
        );
    }
    assert(value_module.is_object(prototype));
}

//
// One wrapped listener method: calls the EventEmitter method of the same name on
// `this`, then brings the signal handlers and the runtime's signal listener count up
// to date, so adding a 'SIGINT' listener installs its handler and removing the last
// one is counted. The platform layer has no way to take a handler out again, so a
// signal whose listeners are all removed stays handled and its event reaches no
// listener, where node restores the system's default action.
//
pub fn signal_listener_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const name_value = define.slots_of(call.callee)[1];
    assert(value_module.is_string(name_value));
    const name = try method_name_of(rt, name_value);
    const result = try call_event_emitter_method(rt, state, call.this, name, call.arguments);
    if (call.this == try node_shared.state_get(rt, state, "process")) {
        try sync_signal_listeners(rt, state);
    }
    return node_shared.finish_construct(made, result);
}

//
// Returns the listener method name a wrapped method holds in its second slot, as
// text the caller does not own.
//
pub fn method_name_of(rt: *Runtime, name_value: Value) Thrown![]const u8 {
    assert(value_module.is_string(name_value));
    const names = [_][]const u8{
        "on",           "addListener",        "once",       "prependListener",
        "prependOnceListener", "removeListener", "off",   "removeAllListeners",
    };
    for (names) |name| {
        if (string.equals_latin1(rt, name_value, name)) {
            return name;
        }
    }
    assert(false);
    return "on";
}

//
// Calls an EventEmitter prototype method on `target`, reading the method from the
// prototype so the process prototype's wrapped methods do not call themselves.
//
pub fn call_event_emitter_method(
    rt: *Runtime,
    state: Value,
    target: Value,
    name: []const u8,
    arguments: []const Value,
) Thrown!Value {
    assert(name.len > 0);
    const event_emitter = try node_shared.state_get(rt, state, "EventEmitter");
    const prototype = try node_shared.property(rt, event_emitter, "prototype");
    const method = try node_shared.property(rt, prototype, name);
    assert(object.is_callable(method));
    return function.call(rt, method, target, arguments);
}

//
// Returns how many listeners the process has for the event `name`, through
// EventEmitter's listenerCount.
//
pub fn process_listener_count(rt: *Runtime, state: Value, name: []const u8) Thrown!u32 {
    assert(name.len > 0);
    const process = try node_shared.state_get(rt, state, "process");
    const name_value = node_shared.text_value(rt, name);
    const count = try call_event_emitter_method(
        rt,
        state,
        process,
        "listenerCount",
        &.{name_value},
    );
    const number = value_module.to_number_unchecked(count);
    assert(number >= 0);
    return @intFromFloat(number);
}

//
// Brings the signal handlers and the runtime's count of signal listeners up to date
// with the process's listeners: a signal with a listener and no handler yet gets
// one installed through the platform layer, and rt.signal_listeners holds the total,
// which the event loop reads to know a signal event can reach a listener.
//
pub fn sync_signal_listeners(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    const installed = try node_shared.state_get(rt, state, "signalInstalled");
    var total: u32 = 0;
    for (node_os.signal_constants) |signal| {
        const number = signal_number_on(rt.platform.os, signal) orelse {
            continue;
        };
        const count = try process_listener_count(rt, state, signal.name);
        total += count;
        if (count > 0) {
            const already = try node_shared.property(rt, installed, signal.name);
            if (!conversions.to_boolean(already)) {
                _ = platform_module.install_signal_handler(&rt.platform, number);
                try node_shared.set_property(rt, installed, signal.name, value_module.true_value);
            }
        }
    }
    rt.signal_listeners = total;
    assert(rt.signal_listeners == total);
}

//
// Returns a signal constant's number on `os`, or null where the system does not
// define the signal, as os.constants.signals leaves it out there. The values are
// node:os's own table, so process and os.constants.signals agree.
//
pub fn signal_number_on(os: platform_module.Os, signal: node_os.OsConstant) ?u32 {
    assert(signal.name.len > 0);
    var value: ?i32 = null;
    switch (os) {
        .linux => {
            value = signal.linux;
        },
        .macos => {
            value = signal.macos;
        },
        .windows => {
            value = signal.windows;
        },
    }
    if (value) |number| {
        assert(number > 0);
        return @intCast(number);
    }
    return null;
}

//
// Returns the number of the signal `name` names on this system, or null for a name
// this system does not define, such as SIGUSR1 on Windows.
//
pub fn signal_number_named(rt: *Runtime, name: []const u8) ?u32 {
    assert(name.len > 0);
    for (node_os.signal_constants) |signal| {
        if (std.mem.eql(u8, signal.name, name)) {
            return signal_number_on(rt.platform.os, signal);
        }
    }
    return null;
}

//
// The runtime's signal hook: a signal arrived, and the event loop calls this with
// the signal's number. It emits the event on the process with the name and number,
// as node's signal listeners are called, then brings the listener count up to
// date, since a once listener has taken itself off. A name argument is taken as
// the name itself, so the hook gives the same event either way it is called.
//
pub fn signal_hook_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const given = argument(call, 0);
    var name_value = given;
    var number_value = undefined_value;
    if (value_module.is_number(given)) {
        const number: u32 = @intFromFloat(value_module.to_number_unchecked(given));
        number_value = given;
        name_value = node_shared.text_value(rt, signal_name_of(rt, number));
    }
    if (value_module.is_string(given)) {
        var name_buffer: [32]u8 = undefined;
        if (try text_into_buffer(rt, given, &name_buffer)) |name| {
            if (signal_number_named(rt, name)) |number| {
                number_value = value_module.from_number(@floatFromInt(number));
            }
        }
    }
    assert(value_module.is_string(name_value));
    const process = try node_shared.state_get(rt, state, "process");
    _ = try call_event_emitter_method(
        rt,
        state,
        process,
        "emit",
        &.{ name_value, name_value, number_value },
    );
    try sync_signal_listeners(rt, state);
    return node_shared.finish_construct(made, undefined_value);
}

//
// Returns the name of signal `number` on this system, the first name node:os's
// table gives it, or an empty name for a number no signal has, such as a real-time
// signal node's process does not name either.
//
pub fn signal_name_of(rt: *Runtime, number: u32) []const u8 {
    assert(number < 1024);
    for (node_os.signal_constants) |signal| {
        if (signal_number_on(rt.platform.os, signal)) |candidate| {
            if (candidate == number) {
                return signal.name;
            }
        }
    }
    assert(number < 1024);
    return "";
}

//
// Defines one of the process's own properties, writable, enumerable and configurable,
// as most of node's are.
//
pub fn define_process_value(rt: *Runtime, process: Value, name: []const u8, value: Value) void {
    assert(name.len > 0);
    assert(value_module.is_object(process));
    node_shared.define_data(rt, process, name, value, attribute.default_data);
}

//
// Defines one of the process's own properties with the attributes given, for the
// facts node makes read-only, such as version and pid.
//
pub fn define_process_value_with_attributes(
    rt: *Runtime,
    process: Value,
    name: []const u8,
    value: Value,
    attributes: u64,
) void {
    assert(name.len > 0);
    assert(value_module.is_object(process));
    node_shared.define_data(rt, process, name, value, attributes);
}

//
// Defines one of the process's methods: a plain function with node's name and length
// for it, holding the shared state, writable, enumerable and configurable. Gives the
// function back for the methods that hold another function, such as hrtime.bigint.
//
pub fn define_process_function(
    rt: *Runtime,
    state: Value,
    process: Value,
    name: []const u8,
    comptime body: define.NativeBody,
    function_name: []const u8,
    length: u32,
) Value {
    assert(name.len > 0);
    assert(value_module.is_object(process));
    const made = node_shared.make_plain_function(rt, body, function_name, length, state);
    define_process_value(rt, process, name, made);
    assert(object.is_callable(made));
    return made;
}

//
// Defines an accessor on the process, enumerable and configurable, with node's names
// for its getter and setter: "get" and "set", or a name of their own such as
// getStdout when `getter_name` gives one. A null setter defines a getter alone, as
// node's stdout, stdin, stderr and report have.
//
pub fn define_process_accessor(
    rt: *Runtime,
    state: Value,
    process: Value,
    name: []const u8,
    comptime getter: define.NativeBody,
    getter_name: []const u8,
    comptime setter: ?define.NativeBody,
    attributes: u64,
) void {
    assert(name.len > 0);
    assert(getter_name.len > 0);
    const key = define.key_of(rt, name);
    const getter_function = define.create_function(
        rt,
        getter,
        node_shared.text_value(rt, getter_name),
        0,
    );
    define.slots_of(getter_function)[0] = state;
    var setter_function = undefined_value;
    if (setter) |body| {
        setter_function = define.create_function(
            rt,
            body,
            node_shared.text_value(rt, "set"),
            1,
        );
        define.slots_of(setter_function)[0] = state;
    }
    object.define_accessor_with_attributes(
        rt,
        process,
        key,
        getter_function,
        setter_function,
        attributes,
    );
    assert(value_module.is_object(process));
}

//
// Defines the process's properties in node's order, with node's attributes, names
// and lengths: the version facts, the clocks and resource use, the methods, the
// standard streams, and at the end env, title, argv, execArgv, pid, ppid, execPath,
// debugPort, argv0 and report. Node's internal names, such as _rawDebug and binding,
// and the parts jsn does not give yet, such as loadEnvFile and execve, are left out,
// as docs/node-modules.md lists. argv holds the executable's path and then the
// program's own arguments: a compiled program has no script file for argv[1] to
// name, as a node program run with -e has none, so the first argument a person
// gives the program is argv[1].
//
pub fn define_process_properties(rt: *Runtime, state: Value, process: Value) Thrown!void {
    assert(value_module.is_object(process));
    const read_only = attribute.enumerable | attribute.configurable;
    const version = node_shared.text_value(rt, "v" ++ node_version);
    define_process_value_with_attributes(rt, process, "version", version, read_only);
    const versions = object.create_object(rt, value_module.null_value);
    const node = node_shared.text_value(rt, node_version);
    node_shared.define_data(rt, versions, "node", node, attribute.default_data);
    _ = try object.set_integrity_level(rt, versions, true);
    define_process_value_with_attributes(rt, process, "versions", versions, read_only);
    const arch = node_shared.text_value(rt, node_process.arch_name(builtin.cpu.arch));
    define_process_value_with_attributes(rt, process, "arch", arch, read_only);
    const platform = node_shared.text_value(rt, node_native.platform_name(rt.platform.os));
    define_process_value_with_attributes(rt, process, "platform", platform, read_only);
    const release = object.create_object(rt, value_module.null_value);
    node_shared.define_data(
        rt,
        release,
        "name",
        node_shared.text_value(rt, "node"),
        attribute.default_data,
    );
    _ = try object.set_integrity_level(rt, release, true);
    define_process_value_with_attributes(rt, process, "release", release, read_only);
    define_process_accessor(
        rt,
        state,
        process,
        "exitCode",
        exit_code_getter,
        "get",
        exit_code_setter,
        attribute.enumerable,
    );
    const config = try make_config(rt);
    define_process_value_with_attributes(rt, process, "config", config, read_only);
    _ = define_process_function(rt, state, process, "uptime", process_uptime, "uptime", 0);
    _ = define_process_function(rt, state, process, "cpuUsage", process_cpu_usage, "cpuUsage", 1);
    _ = define_process_function(
        rt,
        state,
        process,
        "threadCpuUsage",
        process_cpu_usage,
        "threadCpuUsage",
        1,
    );
    _ = define_process_function(
        rt,
        state,
        process,
        "resourceUsage",
        process_resource_usage,
        "resourceUsage",
        0,
    );
    const memory_usage = define_process_function(
        rt,
        state,
        process,
        "memoryUsage",
        process_memory_usage,
        "memoryUsage",
        0,
    );
    const rss = node_shared.make_plain_function(rt, memory_usage_rss, "rss", 0, state);
    try node_shared.set_property(rt, memory_usage, "rss", rss);
    _ = define_process_function(
        rt,
        state,
        process,
        "constrainedMemory",
        process_constrained_memory,
        "constrainedMemory",
        0,
    );
    _ = define_process_function(
        rt,
        state,
        process,
        "availableMemory",
        process_available_memory,
        "availableMemory",
        0,
    );
    _ = define_process_function(
        rt,
        state,
        process,
        "getActiveResourcesInfo",
        process_active_resources,
        "getActiveResourcesInfo",
        0,
    );
    _ = define_process_function(rt, state, process, "kill", process_kill, "kill", 2);
    _ = define_process_function(rt, state, process, "exit", process_exit, "exit", 1);
    _ = define_process_function(rt, state, process, "ref", process_ref, "ref", 1);
    _ = define_process_function(rt, state, process, "unref", process_unref, "unref", 1);
    define_process_accessor(
        rt,
        state,
        process,
        "finalization",
        finalization_getter,
        "get",
        finalization_setter,
        read_only,
    );
    const hrtime = define_process_function(
        rt, state, process, "hrtime", process_hrtime, "hrtime", 1,
    );
    const bigint = node_shared.make_plain_function(rt, hrtime_bigint, "bigint", 0, state);
    try node_shared.set_property(rt, hrtime, "bigint", bigint);
    _ = define_process_function(rt, state, process, "openStdin", process_open_stdin, "", 0);
    if (rt.platform.os != .windows) {
        _ = define_process_function(rt, state, process, "getuid", process_getuid, "getuid", 0);
        _ = define_process_function(rt, state, process, "geteuid", process_geteuid, "geteuid", 0);
        _ = define_process_function(rt, state, process, "getgid", process_getgid, "getgid", 0);
        _ = define_process_function(rt, state, process, "getegid", process_getegid, "getegid", 0);
        _ = define_process_function(
            rt,
            state,
            process,
            "getgroups",
            process_getgroups,
            "getgroups",
            0,
        );
    }
    define_process_accessor(
        rt,
        state,
        process,
        "allowedNodeEnvironmentFlags",
        allowed_flags_getter,
        "get",
        allowed_flags_setter,
        read_only,
    );
    const features = try make_features(rt);
    define_process_value_with_attributes(rt, process, "features", features, attribute.enumerable);
    const emit_warning = node_shared.make_plain_function(
        rt,
        process_emit_warning,
        "emitWarning",
        4,
        state,
    );
    define_process_value(rt, process, "emitWarning", emit_warning);
    _ = define_process_function(rt, state, process, "nextTick", process_next_tick, "nextTick", 1);
    define_process_accessor(
        rt,
        state,
        process,
        "sourceMapsEnabled",
        source_maps_getter,
        "get",
        null,
        read_only,
    );
    _ = define_process_function(
        rt,
        state,
        process,
        "setSourceMapsEnabled",
        process_set_source_maps,
        "setSourceMapsEnabled",
        1,
    );
    _ = define_process_function(
        rt, state, process, "getBuiltinModule", process_get_builtin_module, "getBuiltinModule", 1,
    );
    define_process_accessor(
        rt,
        state,
        process,
        "stdout",
        stdout_getter,
        "getStdout",
        null,
        read_only,
    );
    define_process_accessor(rt, state, process, "stdin", stdin_getter, "getStdin", null, read_only);
    define_process_accessor(
        rt,
        state,
        process,
        "stderr",
        stderr_getter,
        "getStderr",
        null,
        read_only,
    );
    _ = define_process_function(rt, state, process, "abort", process_abort, "abort", 0);
    _ = define_process_function(rt, state, process, "execve", process_execve, "execve", 1);
    _ = define_process_function(
        rt,
        state,
        process,
        "loadEnvFile",
        process_load_env_file,
        "loadEnvFile",
        0,
    );
    _ = define_process_function(
        rt,
        state,
        process,
        "setUncaughtExceptionCaptureCallback",
        process_set_capture_callback,
        "setUncaughtExceptionCaptureCallback",
        1,
    );
    _ = define_process_function(
        rt,
        state,
        process,
        "addUncaughtExceptionCaptureCallback",
        process_add_capture_callback,
        "addUncaughtExceptionCaptureCallback",
        1,
    );
    _ = define_process_function(
        rt,
        state,
        process,
        "hasUncaughtExceptionCaptureCallback",
        process_has_capture_callback,
        "hasUncaughtExceptionCaptureCallback",
        0,
    );
    _ = define_process_function(rt, state, process, "umask", process_umask, "wrappedUmask", 1);
    _ = define_process_function(rt, state, process, "chdir", process_chdir, "", 1);
    _ = define_process_function(rt, state, process, "cwd", process_cwd, "wrappedCwd", 0);
    if (rt.platform.os != .windows) {
        _ = define_process_function(
            rt, state, process, "initgroups", process_initgroups, "initgroups", 2,
        );
        _ = define_process_function(
            rt, state, process, "setgroups", process_setgroups, "setgroups", 1,
        );
        _ = define_process_function(rt, state, process, "setegid", process_setegid, "", 1);
        _ = define_process_function(rt, state, process, "seteuid", process_seteuid, "", 1);
        _ = define_process_function(rt, state, process, "setgid", process_setgid, "", 1);
        _ = define_process_function(rt, state, process, "setuid", process_setuid, "", 1);
    }
    const environment = try node_shared.state_get(rt, state, "env");
    define_process_value(rt, process, "env", environment);
    const exec_path = try executable_path_value(rt);
    node_shared.state_set(rt, state, "execPath", exec_path);
    const argv0 = try argument_zero_value(rt, exec_path);
    define_process_value(rt, process, "title", argv0);
    const argv = try make_argv(rt, exec_path);
    node_shared.state_set(rt, state, "argv", argv);
    define_process_value(rt, process, "argv", argv);
    define_process_value(rt, process, "execArgv", node_shared.make_array(rt));
    const pid = platform_module.process_id(&rt.platform);
    const pid_value = value_module.from_number(@floatFromInt(pid));
    define_process_value_with_attributes(rt, process, "pid", pid_value, read_only);
    const ppid = platform_module.parent_process_id(&rt.platform);
    define_process_value(rt, process, "ppid", value_module.from_number(@floatFromInt(ppid)));
    define_process_value(rt, process, "execPath", exec_path);
    define_process_value(rt, process, "debugPort", value_module.from_number(9229));
    define_process_value_with_attributes(rt, process, "argv0", argv0, attribute.enumerable);
    define_process_accessor(rt, state, process, "report", report_getter, "get", null, read_only);
    assert(value_module.is_object(process));
}

//
// Makes process.config: node's build configuration object, of which jsn gives the
// fields alone, variables holding the processor names and target_defaults empty,
// since a compiled program was not built by node's build system and the figures
// node lists there describe that build, not the program.
//
pub fn make_config(rt: *Runtime) Thrown!Value {
    const config = object.create_plain_object(rt);
    const variables = object.create_plain_object(rt);
    const arch = node_shared.text_value(rt, node_process.arch_name(builtin.cpu.arch));
    node_shared.define_data(rt, variables, "host_arch", arch, attribute.default_data);
    node_shared.define_data(rt, variables, "target_arch", arch, attribute.default_data);
    const variables_attributes = attribute.enumerable;
    node_shared.define_data(rt, config, "variables", variables, variables_attributes);
    const target_defaults = object.create_plain_object(rt);
    node_shared.define_data(rt, config, "target_defaults", target_defaults, attribute.default_data);
    assert(value_module.is_object(config));
    return config;
}

//
// Makes an empty Set, for allowedNodeEnvironmentFlags: jsn takes no node options,
// so no flag is allowed in NODE_OPTIONS, and the set a program reads is empty where
// node's holds node's flags.
//
pub fn make_empty_set(rt: *Runtime) Thrown!Value {
    const constructor = runtime_state.intrinsic(rt, .set_constructor);
    assert(value_module.is_object(constructor));
    const made = try function.construct(rt, constructor, &.{}, constructor);
    assert(value_module.is_object(made));
    return made;
}

//
// Makes the frozen features object, a null-prototype object with node's flags in node's
// order.
//
pub fn make_features(rt: *Runtime) Thrown!Value {
    const features = object.create_object(rt, value_module.null_value);
    const flags = [_]struct { name: []const u8, value: bool }{
        .{ .name = "inspector", .value = false },
        .{ .name = "ipv6", .value = true },
        .{ .name = "tls_alpn", .value = false },
        .{ .name = "tls_sni", .value = false },
        .{ .name = "tls_ocsp", .value = false },
        .{ .name = "tls", .value = false },
        .{ .name = "cached_builtins", .value = true },
        .{ .name = "require_module", .value = true },
        .{ .name = "typescript", .value = false },
    };
    for (flags) |flag| {
        const value = value_module.from_boolean(flag.value);
        node_shared.define_data(rt, features, flag.name, value, attribute.default_data);
    }
    _ = try object.set_integrity_level(rt, features, true);
    assert(value_module.is_object(features));
    return features;
}

//
// Gives the runtime the hooks through which it runs the process: the tick queue, the
// 'beforeExit' and 'exit' events, the failed console write report and signal
// delivery, with the signal listener count starting at none.
//
pub fn install_process_hooks(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    const ticks = node_shared.make_plain_function(rt, run_ticks, "runTicks", 0, state);
    const before_exit = node_shared.make_plain_function(
        rt,
        emit_before_exit,
        "emitBeforeExit",
        0,
        state,
    );
    const exit = node_shared.make_plain_function(rt, emit_exit, "emitExit", 1, state);
    const write_failed = node_shared.make_plain_function(
        rt,
        console_write_failed,
        "consoleWriteFailed",
        0,
        state,
    );
    const signal_hook = node_shared.make_plain_function(rt, signal_hook_body, "", 1, state);
    rt.tick_hook = ticks;
    rt.before_exit_hook = before_exit;
    rt.exit_hook = exit;
    rt.write_failed_hook = write_failed;
    rt.signal_hook = signal_hook;
    rt.signal_listeners = 0;
    rt.uncaught_hook = node_shared.make_plain_function(rt, uncaught_hook_body, "", 4, state);
}

//
// Validates an exit code as node does: undefined, null, an integer or a string of one,
// through node:internal/errors' validateInteger for anything else.
//
pub fn validate_exit_code(rt: *Runtime, state: Value, code: Value) Thrown!void {
    assert(value_module.is_object(state));
    if (code == undefined_value or code == value_module.null_value) {
        return;
    }
    if (value_module.is_string(code) and string.length_of(code) > 0) {
        const number = try conversions.to_number(rt, code);
        if (std.math.isFinite(number) and @floor(number) == number) {
            return;
        }
    }
    const validate = try node_shared.state_get(rt, state, "validateInteger");
    const name = node_shared.text_value(rt, "code");
    _ = try function.call(rt, validate, undefined_value, &.{ code, name });
}

//
// Returns the code the program ends with: the exit code in the shared state as a number
// with its low 32 bits kept, as `+exitCode | 0` gave, or `fallback` when no exit code is
// set.
//
pub fn final_code(rt: *Runtime, state: Value, fallback: f64) Thrown!f64 {
    assert(value_module.is_object(state));
    const exit_code = try node_shared.state_get(rt, state, "exitCode");
    if (exit_code == undefined_value or exit_code == value_module.null_value) {
        return fallback;
    }
    const number = try conversions.to_number(rt, exit_code);
    return @floatFromInt(conversions.number_to_int32(number));
}

//
// Returns the exitCode of the process, or undefined when none is set.
//
pub fn exit_code_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    return node_shared.state_get(rt, state, "exitCode");
}

//
// Sets the exitCode of the process, validating it as node does first.
//
pub fn exit_code_setter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try validate_exit_code(rt, state, argument(call, 0));
    try node_shared.set_property(rt, state, "exitCode", argument(call, 0));
    return undefined_value;
}

//
// cwd(): the absolute path of the current directory, from the native node-native.zig
// gives the built-in modules.
//
pub fn process_cwd(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const path = try node_native.cwd(rt, call);
    assert(value_module.is_string(path));
    return node_shared.finish_construct(made, path);
}

//
// exit(code): ends the process with `code`, or the exitCode already set, emitting 'exit'
// once first when the process is not already exiting, as node's does.
//
pub fn process_exit(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    _ = made;
    const state = node_shared.state_of(call);
    try validate_exit_code(rt, state, argument(call, 0));
    if (argument(call, 0) != undefined_value) {
        try node_shared.set_property(rt, state, "exitCode", argument(call, 0));
    }
    const exiting = try node_shared.state_get(rt, state, "exiting");
    if (!conversions.to_boolean(exiting)) {
        try node_shared.set_property(rt, state, "exiting", value_module.true_value);
        const process = try node_shared.state_get(rt, state, "process");
        const code = value_module.from_number(try final_code(rt, state, 0));
        _ = try node_shared.call_method(
            rt,
            process,
            "emit",
            &.{ node_shared.text_value(rt, "exit"), code },
        );
    }
    const code = try final_code(rt, state, 0);
    platform_module.exit_process(&rt.platform, node_process.exit_status(code));
}

//
// hrtime(time): the monotonic clock as [seconds, nanoseconds], or the difference from a
// previous hrtime pair `time`, validated as node validates it.
//
pub fn process_hrtime(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const nanoseconds = platform_module.monotonic_nanoseconds(&rt.platform);
    const seconds: f64 = @floatFromInt(nanoseconds / std.time.ns_per_s);
    const rest: f64 = @floatFromInt(nanoseconds % std.time.ns_per_s);
    const time = argument(call, 0);
    if (time == undefined_value) {
        const pair = array.create_array_from(rt, &.{
            value_module.from_number(seconds),
            value_module.from_number(rest),
        });
        return node_shared.finish_construct(made, pair);
    }
    const array_constructor = try node_shared.read_global(rt, "Array");
    const is_array = try node_shared.call_method(rt, array_constructor, "isArray", &.{time});
    if (!conversions.to_boolean(is_array)) {
        const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE");
        const name = node_shared.text_value(rt, "time");
        const kind = node_shared.text_value(rt, "Array");
        return node_shared.throw_node_error(rt, constructor, &.{ name, kind, time });
    }
    const length = try node_shared.property(rt, time, "length");
    if (value_module.to_number_unchecked(length) != 2) {
        const constructor = try node_shared.state_get(rt, state, "ERR_OUT_OF_RANGE");
        const name = node_shared.text_value(rt, "time");
        const wanted = value_module.from_number(2);
        return node_shared.throw_node_error(rt, constructor, &.{ name, wanted, length });
    }
    const given_seconds = try conversions.to_number(rt, try node_shared.array_at(rt, time, 0));
    const given_rest = try conversions.to_number(rt, try node_shared.array_at(rt, time, 1));
    var difference_seconds = seconds - given_seconds;
    var difference_rest = rest - given_rest;
    if (difference_rest < 0) {
        difference_seconds -= 1;
        difference_rest += 1e9;
    }
    const pair = array.create_array_from(rt, &.{
        value_module.from_number(difference_seconds),
        value_module.from_number(difference_rest),
    });
    assert(value_module.is_object(pair));
    return node_shared.finish_construct(made, pair);
}

//
// hrtime.bigint(): the monotonic clock in nanoseconds as a BigInt.
//
pub fn hrtime_bigint(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const nanoseconds = platform_module.monotonic_nanoseconds(&rt.platform);
    const seconds: f64 = @floatFromInt(nanoseconds / std.time.ns_per_s);
    const rest: f64 = @floatFromInt(nanoseconds % std.time.ns_per_s);
    const bigint = try node_shared.read_global(rt, "BigInt");
    const seconds_big = try function.call(
        rt,
        bigint,
        undefined_value,
        &.{value_module.from_number(seconds)},
    );
    const scale = try function.call(
        rt,
        bigint,
        undefined_value,
        &.{value_module.from_number(1000000000)},
    );
    const scaled = try operators.bigint_operation(rt, .multiply, seconds_big, scale);
    const rest_big = try function.call(
        rt,
        bigint,
        undefined_value,
        &.{value_module.from_number(rest)},
    );
    const total = try operators.add(rt, scaled, rest_big);
    assert(value_module.is_bigint(total));
    return node_shared.finish_construct(made, total);
}

//
// uptime(): the seconds since the program started, with their fraction, from the native
// node-process.zig gives.
//
pub fn process_uptime(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const seconds = try node_process.uptime(rt, call);
    assert(value_module.is_number(seconds));
    return node_shared.finish_construct(made, seconds);
}

//
// memoryUsage(): the process's memory use as node's object: rss, heapTotal and heapUsed
// from the native, external and arrayBuffers 0.
//
pub fn process_memory_usage(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const usage = try node_process.memory_usage(rt, call);
    const result = object.create_plain_object(rt);
    const names = [_][]const u8{ "rss", "heapTotal", "heapUsed" };
    for (names, 0..) |name, index| {
        const value = try node_shared.array_at(rt, usage, index);
        node_shared.define_data(rt, result, name, value, attribute.default_data);
    }
    node_shared.define_data(
        rt,
        result,
        "external",
        value_module.from_number(0),
        attribute.default_data,
    );
    node_shared.define_data(
        rt,
        result,
        "arrayBuffers",
        value_module.from_number(0),
        attribute.default_data,
    );
    assert(value_module.is_object(result));
    return node_shared.finish_construct(made, result);
}

//
// memoryUsage.rss(): the resident set size in bytes, the first of the native's figures.
//
pub fn memory_usage_rss(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const usage = try node_process.memory_usage(rt, call);
    const rss = try node_shared.array_at(rt, usage, 0);
    assert(value_module.is_number(rss));
    return node_shared.finish_construct(made, rss);
}

//
// nextTick(callback, ...args): queues `callback` with its arguments on the tick queue,
// which the runtime runs before the microtasks, after the entry module and after every
// timer and immediate. While the process is exiting the callback is left out, as node's
// is.
//
pub fn process_next_tick(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const validate = try node_shared.state_get(rt, state, "validateFunction");
    const name = node_shared.text_value(rt, "callback");
    _ = try function.call(rt, validate, undefined_value, &.{ argument(call, 0), name });
    const exiting = try node_shared.state_get(rt, state, "exiting");
    if (conversions.to_boolean(exiting)) {
        return node_shared.finish_construct(made, undefined_value);
    }
    const tick = object.create_plain_object(rt);
    const async_id = async_context.allocate_id(rt, "TickObject", tick);
    node_shared.define_data(rt, tick, "callback", argument(call, 0), attribute.default_data);
    var arguments = undefined_value;
    if (call.arguments.len > 1) {
        arguments = node_shared.make_array(rt);
        var index: u64 = 1;
        while (index < call.arguments.len) : (index += 1) {
            _ = try node_shared.array_push(rt, arguments, call.arguments[@intCast(index)]);
        }
    }
    node_shared.define_data(rt, tick, "args", arguments, attribute.default_data);
    async_context.define_symbol_data(
        rt,
        tick,
        async_context.id_symbol(rt),
        value_module.from_number(@floatFromInt(async_id)),
    );
    async_context.define_symbol_data(
        rt,
        tick,
        async_context.trigger_symbol(rt),
        value_module.from_number(@floatFromInt(rt.async_execution_id)),
    );
    async_context.define_symbol_data(
        rt,
        tick,
        async_context.context_frame_symbol(rt),
        rt.async_context,
    );
    const queue = try node_shared.state_get(rt, state, "tickQueue");
    _ = try node_shared.array_push(rt, queue, tick);
    return node_shared.finish_construct(made, undefined_value);
}

//
// Runs the tick queue through the runtime's tick hook: each callback in order with its
// arguments, including ones queued while it runs, and returns whether a callback ran.
//
pub fn run_ticks(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const queue = try node_shared.state_get(rt, state, "tickQueue");
    if (try node_shared.array_length(rt, queue) == 0) {
        return node_shared.finish_construct(made, value_module.false_value);
    }
    while (try node_shared.array_length(rt, queue) > 0) {
        const tick = try node_shared.array_remove_at(rt, queue, 0);
        const callback = try node_shared.property(rt, tick, "callback");
        const arguments = try node_shared.property(rt, tick, "args");
        const context = async_context.symbol_data(
            rt,
            tick,
            async_context.context_frame_symbol(rt),
        );
        const async_id_value = async_context.symbol_data(rt, tick, async_context.id_symbol(rt));
        const trigger_value = async_context.symbol_data(
            rt,
            tick,
            async_context.trigger_symbol(rt),
        );
        var async_id: i64 = 0;
        if (value_module.is_number(async_id_value)) {
            async_id = @intFromFloat(value_module.to_number_unchecked(async_id_value));
        }
        var trigger_id: i64 = 0;
        if (value_module.is_number(trigger_value)) {
            trigger_id = @intFromFloat(value_module.to_number_unchecked(trigger_value));
        }
        const previous = async_context.enter(rt, .{
            .context = context,
            .id = async_id,
            .trigger_id = trigger_id,
            .resource = tick,
        });
        if (async_id != 0) {
            async_context.notify_before(rt, async_id);
        }
        const applied = apply_tick_callback(rt, callback, arguments);
        if (async_id != 0) {
            async_context.notify_after(rt, async_id);
        }
        async_context.restore(rt, previous);
        if (async_id != 0) {
            async_context.queue_destroy(rt, async_id);
        }
        try applied;
    }
    return node_shared.finish_construct(made, value_module.true_value);
}

//
// Calls a tick callback with its arguments: none when `arguments` is
// undefined, as node's TickObject holds, else the array it holds.
//
pub fn apply_tick_callback(rt: *Runtime, callback: Value, arguments: Value) Thrown!void {
    assert(value_module.is_object(callback));
    if (arguments == undefined_value) {
        _ = try function.call(rt, callback, undefined_value, &.{});
        return;
    }
    return apply_callback(rt, callback, arguments);
}

//
// Calls `callback` with no `this` and the arguments in the array `arguments`, as
// Reflect.apply(callback, undefined, args) did.
//
pub fn apply_callback(rt: *Runtime, callback: Value, arguments: Value) Thrown!void {
    assert(value_module.is_object(callback));
    assert(value_module.is_object(arguments));
    const length = try node_shared.array_length(rt, arguments);
    const gpa = runtime_state.system_allocator(rt);
    var values: std.ArrayList(Value) = .empty;
    defer values.deinit(gpa);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const value = try node_shared.array_at(rt, arguments, index);
        values.append(gpa, value) catch {
            return throw_out_of_memory(rt);
        };
    }
    _ = try function.call(rt, callback, undefined_value, values.items);
}

//
// Throws a RangeError for an allocation the runtime could not make.
//
pub fn throw_out_of_memory(rt: *Runtime) Thrown {
    const constructor = runtime_state.intrinsic(rt, .range_error_constructor);
    assert(value_module.is_object(constructor));
    const message = node_shared.text_value(rt, "Out of memory");
    const made = function.construct(rt, constructor, &.{message}, constructor) catch {
        return error.Thrown;
    };
    return runtime_state.throw_value(rt, made);
}

//
// Emits 'beforeExit' with the final code through the runtime's hook, when the event loop
// is empty.
//
pub fn emit_before_exit(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const process = try node_shared.state_get(rt, state, "process");
    const code = value_module.from_number(try final_code(rt, state, 0));
    _ = try node_shared.call_method(
        rt,
        process,
        "emit",
        &.{ node_shared.text_value(rt, "beforeExit"), code },
    );
    try run_finalization_callbacks(rt, state);
    return node_shared.finish_construct(made, undefined_value);
}

//
// Emits 'exit' with the final code through the runtime's hook and returns the code to
// end with, which a listener can change through process.exitCode. A non-zero status
// becomes the exit code first, as the JavaScript did.
//
pub fn emit_exit(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const final = try emit_exit_status(rt, state, argument(call, 0));
    return node_shared.finish_construct(made, final);
}

//
// Emits 'exit' for `status_value` and returns the final code, as emit_exit does for the
// runtime's hook and report_write_failure does for a failed write with no listener.
//
pub fn emit_exit_status(rt: *Runtime, state: Value, status_value: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const status = try conversions.to_number(rt, status_value);
    if (status != 0) {
        try node_shared.set_property(rt, state, "exitCode", status_value);
    }
    try node_shared.set_property(rt, state, "exiting", value_module.true_value);
    const process = try node_shared.state_get(rt, state, "process");
    const code = value_module.from_number(try final_code(rt, state, status));
    _ = try node_shared.call_method(
        rt,
        process,
        "emit",
        &.{ node_shared.text_value(rt, "exit"), code },
    );
    const final = value_module.from_number(try final_code(rt, state, status));
    assert(value_module.is_number(final));
    return final;
}

//
// emitWarning(warning, type, code, ctor): makes the warning an Error and emits it as
// 'warning' on the next tick, as node's process.emitWarning does. The type, code and
// detail may come from an options object or a constructor argument, as node's arguments
// allow.
//
pub fn process_emit_warning(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    var warning = argument(call, 0);
    var warning_type = argument(call, 1);
    var code = argument(call, 2);
    var detail = undefined_value;
    if (node_shared.has_object_type(warning_type) and !try is_array_value(rt, warning_type)) {
        code = try node_shared.property(rt, warning_type, "code");
        const given_detail = try node_shared.property(rt, warning_type, "detail");
        if (value_module.is_string(given_detail)) {
            detail = given_detail;
        }
        const given_type = try node_shared.property(rt, warning_type, "type");
        if (conversions.to_boolean(given_type)) {
            warning_type = given_type;
        } else {
            warning_type = node_shared.text_value(rt, "Warning");
        }
    } else if (node_shared.is_function_value(rt, warning_type)) {
        code = undefined_value;
        warning_type = node_shared.text_value(rt, "Warning");
    }
    if (warning_type != undefined_value) {
        try validate_string(rt, state, warning_type, "type");
    }
    if (node_shared.is_function_value(rt, code)) {
        code = undefined_value;
    } else if (code != undefined_value) {
        try validate_string(rt, state, code, "code");
    }
    if (value_module.is_string(warning)) {
        warning = try make_warning_error(rt, warning, warning_type, code, detail);
    } else if (!try is_error_value(rt, warning)) {
        const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE");
        const name = node_shared.text_value(rt, "warning");
        const kinds = node_shared.make_array(rt);
        _ = try node_shared.array_push(rt, kinds, node_shared.text_value(rt, "Error"));
        _ = try node_shared.array_push(rt, kinds, node_shared.text_value(rt, "string"));
        return node_shared.throw_node_error(rt, constructor, &.{ name, kinds, warning });
    }
    const process = try node_shared.state_get(rt, state, "process");
    const emit = make_emit_warning_closure(rt, state, process, warning);
    const next_tick = try node_shared.property(rt, process, "nextTick");
    _ = try function.call(rt, next_tick, process, &.{emit});
    return node_shared.finish_construct(made, undefined_value);
}

//
// Makes the Error a string warning becomes: its message, its name from the type or
// "Warning", and its code and detail when they are given, assigned as the JavaScript
// assigned them.
//
pub fn make_warning_error(
    rt: *Runtime,
    message: Value,
    warning_type: Value,
    code: Value,
    detail: Value,
) Thrown!Value {
    assert(value_module.is_string(message));
    const error_constructor = try node_shared.read_global(rt, "Error");
    const warning = try function.construct(rt, error_constructor, &.{message}, error_constructor);
    var name = warning_type;
    if (!conversions.to_boolean(name)) {
        name = node_shared.text_value(rt, "Warning");
    }
    const name_text = try node_shared.to_string_value(rt, name);
    try node_shared.set_property(rt, warning, "name", name_text);
    if (code != undefined_value) {
        try node_shared.set_property(rt, warning, "code", code);
    }
    if (detail != undefined_value) {
        try node_shared.set_property(rt, warning, "detail", detail);
    }
    assert(value_module.is_object(warning));
    return warning;
}

//
// Makes the closure emitWarning queues on the next tick: it emits 'warning' with the
// warning on the process, reading both from its second slot.
//
pub fn make_emit_warning_closure(
    rt: *Runtime,
    state: Value,
    process: Value,
    warning: Value,
) Value {
    assert(value_module.is_object(process));
    assert(value_module.is_object(warning));
    const held = object.create_plain_object(rt);
    node_shared.define_data(rt, held, "process", process, attribute.default_data);
    node_shared.define_data(rt, held, "warning", warning, attribute.default_data);
    const emit = define.create_function(rt, emit_warning_now, node_shared.text_value(rt, ""), 0);
    define.slots_of(emit)[0] = state;
    define.slots_of(emit)[1] = held;
    return emit;
}

//
// Emits 'warning' with the warning in the closure's second slot on the process there,
// when the next tick runs.
//
pub fn emit_warning_now(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const held = define.slots_of(call.callee)[1];
    assert(value_module.is_object(held));
    const process = try node_shared.property(rt, held, "process");
    const warning = try node_shared.property(rt, held, "warning");
    return node_shared.call_method(
        rt,
        process,
        "emit",
        &.{ node_shared.text_value(rt, "warning"), warning },
    );
}

//
// Validates that `value` is a string through node:internal/errors' validateString, under
// the argument name `name`.
//
pub fn validate_string(
    rt: *Runtime,
    state: Value,
    value: Value,
    name: []const u8,
) Thrown!void {
    assert(name.len > 0);
    const validate = try node_shared.state_get(rt, state, "validateString");
    const name_value = node_shared.text_value(rt, name);
    _ = try function.call(rt, validate, undefined_value, &.{ value, name_value });
}

//
// Returns whether `value` is an array, through Array.isArray read from the global Array.
//
pub fn is_array_value(rt: *Runtime, value: Value) Thrown!bool {
    const array_constructor = try node_shared.read_global(rt, "Array");
    const result = try node_shared.call_method(rt, array_constructor, "isArray", &.{value});
    return conversions.to_boolean(result);
}

//
// Returns whether `value` is an Error, as `value instanceof Error` tells it, through the
// global Error.
//
pub fn is_error_value(rt: *Runtime, value: Value) Thrown!bool {
    const error_constructor = try node_shared.read_global(rt, "Error");
    return operators.instance_of(rt, value, error_constructor);
}

//
// Returns the text of a string value in a buffer the caller owns, as WTF-8 bytes
// for the platform layer, which the caller frees with the system allocator.
//
pub fn text_bytes(rt: *Runtime, value: Value) Thrown!std.ArrayList(u8) {
    assert(value_module.is_string(value));
    var bytes: std.ArrayList(u8) = .empty;
    const gpa = runtime_state.system_allocator(rt);
    string.append_utf8(rt, &bytes, gpa, value, false) catch {
        return throw_out_of_memory(rt);
    };
    assert(bytes.items.len >= string.length_of(value));
    return bytes;
}

//
// Copies a string value's text into `buffer` as WTF-8 and returns it, or null when
// it does not fit, for a short name such as a signal's.
//
pub fn text_into_buffer(rt: *Runtime, value: Value, buffer: []u8) Thrown!?[]u8 {
    assert(value_module.is_string(value));
    assert(buffer.len > 0);
    var bytes = try text_bytes(rt, value);
    defer bytes.deinit(runtime_state.system_allocator(rt));
    if (bytes.items.len > buffer.len) {
        return null;
    }
    @memcpy(buffer[0..bytes.items.len], bytes.items);
    assert(bytes.items.len <= buffer.len);
    return buffer[0..bytes.items.len];
}

//
// Returns a string value of WTF-8 bytes from the platform layer, such as an
// argument or an environment value.
//
pub fn text_from_platform(rt: *Runtime, bytes: []const u8) Value {
    assert(bytes.len < (1 << 32));
    const made = string.string_from_wtf8(rt, bytes);
    assert(value_module.is_string(made));
    return made;
}

//
// Throws an error of `kind` with node's `code` property and `message`, for the
// coded errors node:internal/errors does not export, such as ERR_UNKNOWN_SIGNAL.
//
pub fn throw_coded_error(
    rt: *Runtime,
    kind: errors.ErrorKind,
    code: []const u8,
    message: []const u8,
) Thrown {
    assert(code.len > 0);
    assert(message.len > 0);
    const made = errors.create_error(rt, kind, message);
    node_shared.define_data(
        rt,
        made,
        "code",
        node_shared.text_value(rt, code),
        attribute.default_data,
    );
    assert(value_module.is_object(made));
    return runtime_state.throw_value(rt, made);
}

//
// Returns node's name for an error number on this system, from node:os's errno
// table, or "UNKNOWN" for a number the table does not name. The platform layer
// gives the number with either sign, as a system errno or a libuv code, so its
// size is what is looked up.
//
pub fn error_name_of(rt: *Runtime, code: i32) []const u8 {
    assert(code != 0);
    const size: i32 = @intCast(@abs(code));
    for (node_os.errno_constants) |constant| {
        var value: ?i32 = null;
        switch (rt.platform.os) {
            .linux => {
                value = constant.linux;
            },
            .macos => {
                value = constant.macos;
            },
            .windows => {
                value = constant.windows;
            },
        }
        if (value) |number| {
            if (number == size) {
                return constant.name;
            }
        }
    }
    assert(size > 0);
    return "UNKNOWN";
}

//
// Throws node's system error for a failed call: an Error whose code is the error
// name, whose errno is the negative error number and whose syscall names the call,
// with `message` as its message, as process.kill and process.chdir throw.
//
pub fn throw_system_error(
    rt: *Runtime,
    code: i32,
    syscall: []const u8,
    message: []const u8,
) Thrown {
    assert(code != 0);
    assert(syscall.len > 0);
    const name = error_name_of(rt, code);
    const made = errors.create_error(rt, .@"error", message);
    node_shared.define_data(
        rt,
        made,
        "errno",
        value_module.from_number(-@as(f64, @floatFromInt(@abs(code)))),
        attribute.default_data,
    );
    const syscall_value = node_shared.text_value(rt, syscall);
    node_shared.define_data(rt, made, "syscall", syscall_value, attribute.default_data);
    node_shared.define_data(
        rt,
        made,
        "code",
        node_shared.text_value(rt, name),
        attribute.default_data,
    );
    assert(value_module.is_object(made));
    return runtime_state.throw_value(rt, made);
}

//
// Returns the executable's path as a string, from the platform layer, or an empty
// string where the system does not give it, for process.execPath and argv[0].
//
pub fn executable_path_value(rt: *Runtime) Thrown!Value {
    const gpa = runtime_state.system_allocator(rt);
    const buffer = gpa.alloc(u8, 65536) catch {
        return throw_out_of_memory(rt);
    };
    defer gpa.free(buffer);
    if (platform_module.executable_path(&rt.platform, buffer)) |path| {
        assert(path.len > 0);
        return text_from_platform(rt, path);
    }
    assert(buffer.len > 0);
    return node_shared.text_value(rt, "");
}

//
// Returns argument `index` the program was started with, as a string, or null
// where there is no such argument or it does not fit the buffer read into.
//
pub fn argument_value(rt: *Runtime, index: u32) Thrown!?Value {
    assert(index < 1000000);
    const gpa = runtime_state.system_allocator(rt);
    const buffer = gpa.alloc(u8, 65536) catch {
        return throw_out_of_memory(rt);
    };
    defer gpa.free(buffer);
    if (platform_module.argument_at(&rt.platform, index, buffer)) |text| {
        assert(text.len <= buffer.len);
        return text_from_platform(rt, text);
    }
    return null;
}

//
// Returns process.argv0: the first argument the program was started with, as it was
// given, or the executable's path where the system gives no argument at all.
//
pub fn argument_zero_value(rt: *Runtime, exec_path: Value) Thrown!Value {
    assert(value_module.is_string(exec_path));
    if (try argument_value(rt, 0)) |argv0| {
        assert(value_module.is_string(argv0));
        return argv0;
    }
    assert(value_module.is_string(exec_path));
    return exec_path;
}

//
// Makes process.argv: the executable's path, then the program's own arguments in
// order. A compiled program has no script file, so no entry stands between the
// executable and the first argument, as in a node program run with -e.
//
pub fn make_argv(rt: *Runtime, exec_path: Value) Thrown!Value {
    assert(value_module.is_string(exec_path));
    const argv = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, argv, exec_path);
    const count = platform_module.argument_count(&rt.platform);
    var index: u32 = 1;
    while (index < count) : (index += 1) {
        if (try argument_value(rt, index)) |argument_text| {
            _ = try node_shared.array_push(rt, argv, argument_text);
        } else {
            _ = try node_shared.array_push(rt, argv, node_shared.text_value(rt, ""));
        }
    }
    assert(try node_shared.array_length(rt, argv) >= 1);
    return argv;
}

//
// One environment entry read from the platform layer, its name and value as WTF-8
// bytes the caller owns and frees.
//
pub const EnvironmentPair = struct {
    name: []u8,
    value: []u8,
};

//
// Reads every environment entry from the platform layer into a list the caller
// owns, each name and value copied, for process.env's traps to answer from. The
// caller frees the list with free_environment_pairs.
//
pub fn read_environment_pairs(
    rt: *Runtime,
    gpa: std.mem.Allocator,
) Thrown!std.ArrayList(EnvironmentPair) {
    var pairs: std.ArrayList(EnvironmentPair) = .empty;
    errdefer free_environment_pairs(gpa, &pairs);
    const buffer = gpa.alloc(u8, 1048576) catch {
        return throw_out_of_memory(rt);
    };
    defer gpa.free(buffer);
    const count = platform_module.environment_count(&rt.platform);
    var index: u32 = 0;
    while (index < count) : (index += 1) {
        const entry = platform_module.environment_at(&rt.platform, index, buffer) orelse {
            continue;
        };
        const split = node_process.split_environment_entry(entry);
        const name = gpa.dupe(u8, split.name) catch {
            return throw_out_of_memory(rt);
        };
        errdefer gpa.free(name);
        const value = gpa.dupe(u8, split.value) catch {
            return throw_out_of_memory(rt);
        };
        pairs.append(gpa, .{
            .name = name,
            .value = value,
        }) catch {
            gpa.free(name);
            gpa.free(value);
            return throw_out_of_memory(rt);
        };
    }
    assert(pairs.items.len <= count);
    return pairs;
}

//
// Frees a list read_environment_pairs made, its names, values and the list itself.
//
pub fn free_environment_pairs(gpa: std.mem.Allocator, pairs: *std.ArrayList(EnvironmentPair)) void {
    for (pairs.items) |pair| {
        gpa.free(pair.name);
        gpa.free(pair.value);
    }
    pairs.deinit(gpa);
}

//
// Returns the value of the environment variable `name` as a string, or null where
// no variable of that name is set. Names compare without letter case on Windows,
// as node's process.env reads them there.
//
pub fn environment_lookup(rt: *Runtime, name: []const u8) Thrown!?Value {
    assert(name.len > 0);
    if (std.mem.indexOfScalar(u8, name, '=') != null) {
        // No variable's name holds '=', which ends a name in the environment.
        return null;
    }
    // The platform layer looks the one name up, so reading every variable, as
    // spreading process.env does, takes time in proportion to the variables
    // rather than to their square.
    const gpa = runtime_state.system_allocator(rt);
    const buffer = gpa.alloc(u8, 1048576) catch {
        return throw_out_of_memory(rt);
    };
    defer gpa.free(buffer);
    const value = platform_module.environment_variable(&rt.platform, name, buffer) orelse {
        return null;
    };
    assert(value.len < (1 << 32));
    return text_from_platform(rt, value);
}

//
// Makes process.env: a Proxy whose traps read and write the live environment
// through the platform layer, so an assignment calls set_environment and a read
// sees the value the system holds now. Its target is an ordinary object on a
// prototype holding only a constructor, as node's env is, so a name no variable
// holds falls through to Object.prototype's methods, such as toString. Inspecting
// it shows a Proxy, where node shows the variables, because jsn's inspect reads a
// proxy's target.
//
pub fn make_environment(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const prototype = object.create_plain_object(rt);
    const object_constructor = try node_shared.read_global(rt, "Object");
    const constructor_attributes = attribute.writable | attribute.configurable;
    object.define_property_with_attributes(
        rt,
        prototype,
        define.key_of(rt, "constructor"),
        object_constructor,
        constructor_attributes,
    );
    const target = object.create_object(rt, prototype);
    const handler = object.create_plain_object(rt);
    const traps = [_]struct { name: []const u8, body: define.NativeBody, length: u32 }{
        .{ .name = "get", .body = environment_get, .length = 3 },
        .{ .name = "set", .body = environment_set, .length = 4 },
        .{ .name = "has", .body = environment_has, .length = 2 },
        .{ .name = "deleteProperty", .body = environment_delete, .length = 2 },
        .{ .name = "ownKeys", .body = environment_own_keys, .length = 1 },
        .{ .name = "getOwnPropertyDescriptor", .body = environment_descriptor, .length = 2 },
        .{ .name = "defineProperty", .body = environment_define, .length = 3 },
        .{ .name = "preventExtensions", .body = environment_prevent_extensions, .length = 1 },
        .{ .name = "isExtensible", .body = environment_is_extensible, .length = 1 },
    };
    inline for (traps) |trap| {
        const made = node_shared.make_plain_function(rt, trap.body, trap.name, trap.length, state);
        node_shared.define_data(rt, handler, trap.name, made, attribute.default_data);
    }
    const environment = try proxy.create(rt, target, handler);
    assert(value_module.is_object(environment));
    return environment;
}

//
// The env get trap: the variable's value where one is set, and the target's
// property otherwise, so process.env.toString is Object.prototype's. A symbol key
// reads as undefined, as node's does.
//
pub fn environment_get(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const target = argument(call, 0);
    const key = argument(call, 1);
    const receiver = argument(call, 2);
    if (value_module.is_symbol(key)) {
        return undefined_value;
    }
    assert(value_module.is_string(key));
    var name = try text_bytes(rt, key);
    defer name.deinit(runtime_state.system_allocator(rt));
    if (name.items.len > 0) {
        if (try environment_lookup(rt, name.items)) |value| {
            assert(value_module.is_string(value));
            return value;
        }
    }
    assert(value_module.is_object(target));
    return object.get(rt, target, object.key_from_string(rt, key), receiver);
}

//
// The env set trap: writes the variable through the platform layer, the value
// converted to a string as node converts it, so a number, null and undefined are
// stored as their text and a symbol throws. A symbol key throws as node's does,
// and an empty name or one holding an equals sign is silently left unset.
//
pub fn environment_set(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const key = argument(call, 1);
    if (value_module.is_symbol(key)) {
        return errors.throw_type_error(rt, "Cannot convert a Symbol value to a string");
    }
    assert(value_module.is_string(key));
    var name = try text_bytes(rt, key);
    defer name.deinit(runtime_state.system_allocator(rt));
    const value_text = try node_shared.to_string_value(rt, argument(call, 2));
    var value = try text_bytes(rt, value_text);
    defer value.deinit(runtime_state.system_allocator(rt));
    if (node_process.is_environment_name(name.items)) {
        _ = platform_module.set_environment(&rt.platform, name.items, value.items);
    }
    return value_module.true_value;
}

//
// The env has trap: whether a variable of the name is set, or the target holds
// the property, as 'toString' in process.env tells it. A symbol is never there.
//
pub fn environment_has(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const target = argument(call, 0);
    const key = argument(call, 1);
    if (value_module.is_symbol(key)) {
        return value_module.false_value;
    }
    assert(value_module.is_string(key));
    var name = try text_bytes(rt, key);
    defer name.deinit(runtime_state.system_allocator(rt));
    if (name.items.len > 0) {
        if (try environment_lookup(rt, name.items)) |value| {
            assert(value_module.is_string(value));
            return value_module.true_value;
        }
    }
    assert(value_module.is_object(target));
    const key_value = object.key_from_string(rt, key);
    if (try object.has_property(rt, target, key_value)) {
        return value_module.true_value;
    }
    return value_module.false_value;
}

//
// The env deleteProperty trap: takes the variable out of the environment through
// the platform layer and gives true, as node's delete process.env.NAME does. A
// symbol key gives true and deletes no variable.
//
pub fn environment_delete(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const key = argument(call, 1);
    if (value_module.is_symbol(key)) {
        return value_module.true_value;
    }
    assert(value_module.is_string(key));
    var name = try text_bytes(rt, key);
    defer name.deinit(runtime_state.system_allocator(rt));
    if (node_process.is_environment_name(name.items)) {
        _ = platform_module.set_environment(&rt.platform, name.items, null);
    }
    return value_module.true_value;
}

//
// The env ownKeys trap: every variable's name, in the order the system holds
// them, each name once, as Object.keys(process.env) gives them.
//
pub fn environment_own_keys(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = call;
    const gpa = runtime_state.system_allocator(rt);
    var pairs = try read_environment_pairs(rt, gpa);
    defer free_environment_pairs(gpa, &pairs);
    const keys = node_shared.make_array(rt);
    const ignore_case = rt.platform.os == .windows;
    for (pairs.items, 0..) |pair, position| {
        var seen = false;
        for (pairs.items[0..position]) |earlier| {
            if (node_process.environment_names_equal(earlier.name, pair.name, ignore_case)) {
                seen = true;
            }
        }
        if (!seen) {
            _ = try node_shared.array_push(rt, keys, text_from_platform(rt, pair.name));
        }
    }
    assert(value_module.is_object(keys));
    return keys;
}

//
// The env getOwnPropertyDescriptor trap: a variable's descriptor, writable,
// enumerable and configurable with its value, or undefined where no variable of
// the name is set, as node's gives.
//
pub fn environment_descriptor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const key = argument(call, 1);
    if (value_module.is_symbol(key)) {
        return undefined_value;
    }
    assert(value_module.is_string(key));
    var name = try text_bytes(rt, key);
    defer name.deinit(runtime_state.system_allocator(rt));
    if (name.items.len == 0) {
        return undefined_value;
    }
    const value = try environment_lookup(rt, name.items) orelse {
        return undefined_value;
    };
    const descriptor = object.create_plain_object(rt);
    node_shared.define_data(rt, descriptor, "value", value, attribute.default_data);
    const writable = value_module.true_value;
    node_shared.define_data(rt, descriptor, "writable", writable, attribute.default_data);
    node_shared.define_data(rt, descriptor, "enumerable", writable, attribute.default_data);
    node_shared.define_data(rt, descriptor, "configurable", writable, attribute.default_data);
    assert(value_module.is_object(descriptor));
    return descriptor;
}

//
// The env defineProperty trap: node takes only a configurable, writable and
// enumerable data descriptor, whose value it stores as an assignment does, and
// throws ERR_INVALID_OBJECT_DEFINE_PROPERTY for any other, as here.
//
pub fn environment_define(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const key = argument(call, 1);
    const descriptor = argument(call, 2);
    if (value_module.is_symbol(key)) {
        return errors.throw_type_error(rt, "Cannot convert a Symbol value to a string");
    }
    assert(value_module.is_string(key));
    assert(value_module.is_object(descriptor));
    const getter = try node_shared.property(rt, descriptor, "get");
    const setter = try node_shared.property(rt, descriptor, "set");
    if (getter != undefined_value or setter != undefined_value) {
        const message = "'process.env' does not accept an accessor(getter/setter) descriptor";
        return throw_coded_error(rt, .type_error, "ERR_INVALID_OBJECT_DEFINE_PROPERTY", message);
    }
    const writable = try node_shared.property(rt, descriptor, "writable");
    const enumerable = try node_shared.property(rt, descriptor, "enumerable");
    const configurable = try node_shared.property(rt, descriptor, "configurable");
    var accepted = conversions.to_boolean(writable);
    if (!conversions.to_boolean(enumerable)) {
        accepted = false;
    }
    if (!conversions.to_boolean(configurable)) {
        accepted = false;
    }
    if (!accepted) {
        const message = "'process.env' only accepts a configurable, writable, " ++
            "and enumerable data descriptor";
        return throw_coded_error(rt, .type_error, "ERR_INVALID_OBJECT_DEFINE_PROPERTY", message);
    }
    const value = try node_shared.property(rt, descriptor, "value");
    var name = try text_bytes(rt, key);
    defer name.deinit(runtime_state.system_allocator(rt));
    const value_text = try node_shared.to_string_value(rt, value);
    var value_bytes = try text_bytes(rt, value_text);
    defer value_bytes.deinit(runtime_state.system_allocator(rt));
    if (node_process.is_environment_name(name.items)) {
        _ = platform_module.set_environment(&rt.platform, name.items, value_bytes.items);
    }
    return value_module.true_value;
}

//
// The env preventExtensions trap: node refuses to freeze or seal process.env,
// throwing a TypeError, as here.
//
pub fn environment_prevent_extensions(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = call;
    assert(rt.platform.os == .linux or rt.platform.os == .macos or rt.platform.os == .windows);
    return errors.throw_type_error(rt, "Cannot prevent extensions");
}

//
// The env isExtensible trap: process.env always takes a new variable, so it is
// extensible, as node's is.
//
pub fn environment_is_extensible(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    _ = call;
    return value_module.true_value;
}

//
// stdout, stdin and stderr getters: the stream the module made, held in the shared
// state, as node's lazy getters give the one stream each time.
//
pub fn stdout_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const stream = try node_shared.state_get(rt, state, "stdout");
    assert(value_module.is_object(stream));
    return stream;
}

//
// The stdin getter, as stdout_getter gives standard output.
//
pub fn stdin_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const stream = try node_shared.state_get(rt, state, "stdin");
    assert(value_module.is_object(stream));
    return stream;
}

//
// The stderr getter, as stdout_getter gives standard output.
//
pub fn stderr_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const stream = try node_shared.state_get(rt, state, "stderr");
    assert(value_module.is_object(stream));
    return stream;
}

//
// openStdin(): process.stdin, as node's gives it.
//
pub fn process_open_stdin(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const stream = try node_shared.state_get(rt, state, "stdin");
    assert(value_module.is_object(stream));
    return node_shared.finish_construct(made, stream);
}

//
// The allowedNodeEnvironmentFlags getter and setter: the set held in the shared
// state, empty at first, which a program may replace as node's allows.
//
pub fn allowed_flags_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const flags = try node_shared.state_get(rt, state, "allowedNodeEnvironmentFlags");
    assert(flags != undefined_value);
    return flags;
}

//
// The allowedNodeEnvironmentFlags setter, storing what it is given.
//
pub fn allowed_flags_setter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const value = argument(call, 0);
    try node_shared.set_property(rt, state, "allowedNodeEnvironmentFlags", value);
    assert(value != value_module.empty_value);
    return undefined_value;
}

//
// The finalization getter and setter: the object held in the shared state, which
// a program may replace as node's allows.
//
pub fn finalization_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const finalization = try node_shared.state_get(rt, state, "finalization");
    assert(finalization != undefined_value);
    return finalization;
}

//
// The finalization setter, storing what it is given.
//
pub fn finalization_setter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const value = argument(call, 0);
    try node_shared.set_property(rt, state, "finalization", value);
    assert(value != value_module.empty_value);
    return undefined_value;
}

//
// The sourceMapsEnabled getter: whether source maps are on, the enabled setting of the
// source map support held in the shared state. jsn keeps no source maps, so the flag
// changes no other behaviour.
//
pub fn source_maps_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const support = try node_shared.state_get(rt, state, "sourceMapsSupport");
    const enabled = try node_shared.property(rt, support, "enabled");
    assert(enabled == value_module.true_value or enabled == value_module.false_value);
    return enabled;
}

//
// setSourceMapsEnabled(val): sets the source map support through setSourceMapsSupport
// with val for its node_modules and generated code settings too, as node's does, so a
// value that is not a boolean throws node's error for its enabled argument.
//
pub fn process_set_source_maps(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const enabled = argument(call, 0);
    const options = object.create_object(rt, value_module.null_value);
    try node_shared.set_property(rt, options, "nodeModules", enabled);
    try node_shared.set_property(rt, options, "generatedCode", enabled);
    try set_source_maps_support(rt, state, enabled, options);
    return node_shared.finish_construct(made, undefined_value);
}

//
// module.getSourceMapsSupport(): the frozen null-prototype object of the source map
// settings, as node's source_map_cache.js keeps it. jsn keeps no source maps, so the
// settings change nothing else.
//
pub fn get_source_maps_support_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const support = try node_shared.state_get(rt, state, "sourceMapsSupport");
    return node_shared.finish_construct(made, support);
}

//
// module.setSourceMapsSupport(enabled, options): validates enabled as a boolean, options
// as an object and its nodeModules and generatedCode settings as booleans, with node's
// errors, and keeps them as a new frozen settings object.
//
pub fn set_source_maps_support_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    var options = argument(call, 1);
    if (options == undefined_value) {
        options = object.create_object(rt, value_module.null_value);
    }
    try set_source_maps_support(rt, state, argument(call, 0), options);
    return node_shared.finish_construct(made, undefined_value);
}

//
// Validates and keeps the source map settings, as node's setSourceMapsSupport does.
//
pub fn set_source_maps_support(
    rt: *Runtime,
    state: Value,
    enabled: Value,
    options: Value,
) Thrown!void {
    const validate_boolean = try node_shared.state_get(rt, state, "validateBoolean");
    _ = try function.call(rt, validate_boolean, undefined_value, &.{
        enabled,
        node_shared.text_value(rt, "enabled"),
    });
    const validate_object = try node_shared.state_get(rt, state, "validateObject");
    _ = try function.call(rt, validate_object, undefined_value, &.{
        options,
        node_shared.text_value(rt, "options"),
    });
    var node_modules_setting = try node_shared.property(rt, options, "nodeModules");
    if (node_modules_setting == undefined_value) {
        node_modules_setting = value_module.false_value;
    }
    var generated_code = try node_shared.property(rt, options, "generatedCode");
    if (generated_code == undefined_value) {
        generated_code = value_module.false_value;
    }
    _ = try function.call(rt, validate_boolean, undefined_value, &.{
        node_modules_setting,
        node_shared.text_value(rt, "options.nodeModules"),
    });
    _ = try function.call(rt, validate_boolean, undefined_value, &.{
        generated_code,
        node_shared.text_value(rt, "options.generatedCode"),
    });
    const support = try make_source_maps_support(
        rt,
        enabled == value_module.true_value,
        node_modules_setting == value_module.true_value,
        generated_code == value_module.true_value,
    );
    node_shared.state_set(rt, state, "sourceMapsSupport", support);
}

//
// Makes a frozen null-prototype source map settings object with enabled, nodeModules and
// generatedCode, in node's order.
//
pub fn make_source_maps_support(
    rt: *Runtime,
    enabled: bool,
    node_modules_setting: bool,
    generated_code: bool,
) Thrown!Value {
    const support = object.create_object(rt, value_module.null_value);
    const fields = [_]struct { name: []const u8, value: bool }{
        .{ .name = "enabled", .value = enabled },
        .{ .name = "nodeModules", .value = node_modules_setting },
        .{ .name = "generatedCode", .value = generated_code },
    };
    for (fields) |field_entry| {
        const value = value_module.from_boolean(field_entry.value);
        node_shared.define_data(rt, support, field_entry.name, value, attribute.default_data);
    }
    _ = try object.set_integrity_level(rt, support, true);
    return support;
}

//
// The report getter: the report object held in the shared state.
//
pub fn report_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const report = try node_shared.state_get(rt, state, "report");
    assert(value_module.is_object(report));
    return report;
}

//
// cpuUsage(previous) and threadCpuUsage(previous): the user and system time the
// process has used, in microseconds, less a previous reading where one is given,
// validated as node validates it. jsn runs a program on one thread, so the thread
// reading is the process reading.
//
pub fn process_cpu_usage(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    var previous_user: f64 = 0;
    var previous_system: f64 = 0;
    const previous = argument(call, 0);
    if (previous != undefined_value and previous != value_module.null_value) {
        if (!node_shared.has_object_type(previous)) {
            const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE");
            const name = node_shared.text_value(rt, "prevValue");
            const kind = node_shared.text_value(rt, "object");
            return node_shared.throw_node_error(rt, constructor, &.{ name, kind, previous });
        }
        previous_user = try previous_cpu_figure(rt, state, previous, "user");
        previous_system = try previous_cpu_figure(rt, state, previous, "system");
    }
    const usage = platform_module.cpu_usage(&rt.platform);
    const result = object.create_plain_object(rt);
    const user = node_process.cpu_usage_difference(usage.user_microseconds, previous_user);
    const system = node_process.cpu_usage_difference(usage.system_microseconds, previous_system);
    node_shared.define_data(
        rt,
        result,
        "user",
        value_module.from_number(user),
        attribute.default_data,
    );
    node_shared.define_data(
        rt,
        result,
        "system",
        value_module.from_number(system),
        attribute.default_data,
    );
    assert(value_module.is_object(result));
    return node_shared.finish_construct(made, result);
}

//
// Returns one figure of a previous cpuUsage reading, validated as a number under
// its prevValue name, as node validates it.
//
pub fn previous_cpu_figure(
    rt: *Runtime,
    state: Value,
    previous: Value,
    name: []const u8,
) Thrown!f64 {
    assert(name.len > 0);
    const value = try node_shared.property(rt, previous, name);
    if (!value_module.is_number(value)) {
        const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE");
        var full_name: [64]u8 = undefined;
        const written = std.fmt.bufPrint(&full_name, "prevValue.{s}", .{name}) catch unreachable;
        const name_value = node_shared.text_value(rt, written);
        const kind = node_shared.text_value(rt, "number");
        return node_shared.throw_node_error(rt, constructor, &.{ name_value, kind, value });
    }
    const number = value_module.to_number_unchecked(value);
    return number;
}

//
// resourceUsage(): the process's resource use as node's object, its fields in
// node's order, from the platform layer's reading.
//
pub fn process_resource_usage(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const result = try resource_usage_object(rt);
    assert(value_module.is_object(result));
    return node_shared.finish_construct(made, result);
}

//
// Makes the resourceUsage object from the platform layer's reading, for
// process.resourceUsage and the report's resourceUsage field.
//
pub fn resource_usage_object(rt: *Runtime) Thrown!Value {
    const usage = platform_module.resource_usage(&rt.platform);
    const result = object.create_plain_object(rt);
    const fields = [_]struct { name: []const u8, value: u64 }{
        .{ .name = "userCPUTime", .value = usage.user_microseconds },
        .{ .name = "systemCPUTime", .value = usage.system_microseconds },
        .{ .name = "maxRSS", .value = usage.max_rss_kilobytes },
        .{ .name = "sharedMemorySize", .value = usage.shared_memory_kilobytes },
        .{ .name = "unsharedDataSize", .value = usage.unshared_data_kilobytes },
        .{ .name = "unsharedStackSize", .value = usage.unshared_stack_kilobytes },
        .{ .name = "minorPageFault", .value = usage.minor_page_faults },
        .{ .name = "majorPageFault", .value = usage.major_page_faults },
        .{ .name = "swappedOut", .value = usage.swapped_out },
        .{ .name = "fsRead", .value = usage.fs_read },
        .{ .name = "fsWrite", .value = usage.fs_write },
        .{ .name = "ipcSent", .value = usage.ipc_sent },
        .{ .name = "ipcReceived", .value = usage.ipc_received },
        .{ .name = "signalsCount", .value = usage.signals_received },
        .{ .name = "voluntaryContextSwitches", .value = usage.voluntary_context_switches },
        .{ .name = "involuntaryContextSwitches", .value = usage.involuntary_context_switches },
    };
    for (fields) |field| {
        const value = value_module.from_number(@floatFromInt(field.value));
        node_shared.define_data(rt, result, field.name, value, attribute.default_data);
    }
    assert(value_module.is_object(result));
    return result;
}

//
// constrainedMemory(): node's GetConstrainedMemory (src/node_process_methods.cc), the
// result of uv_get_constrained_memory as a double, which the platform layer gives.
//
pub fn process_constrained_memory(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const value = platform_module.constrained_memory(&rt.platform);
    return node_shared.finish_construct(made, value_module.from_number(@floatFromInt(value)));
}

//
// availableMemory(): node's GetAvailableMemory, the result of uv_get_available_memory as a
// double, which the platform layer gives.
//
pub fn process_available_memory(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const value = platform_module.available_memory(&rt.platform);
    return node_shared.finish_construct(made, value_module.from_number(@floatFromInt(value)));
}

//
// getActiveResourcesInfo(): the kinds of resource keeping the event loop alive.
// jsn does not track them by kind, so it gives an empty array where node lists
// names such as PipeWrap.
//
pub fn process_active_resources(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const resources = node_shared.make_array(rt);
    assert(try node_shared.array_length(rt, resources) == 0);
    return node_shared.finish_construct(made, resources);
}

//
// ref(object) and unref(object): keep the event loop alive for an object or stop
// keeping it alive, by calling the object's own ref or unref method where it has
// one, as a timer's are called. An object with neither is left alone, as node's
// does with one it does not track.
//
pub fn process_ref(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    try call_ref_method(rt, argument(call, 0), "ref");
    assert(call.callee != undefined_value);
    return node_shared.finish_construct(made, undefined_value);
}

//
// unref(object), as process_ref does for ref.
//
pub fn process_unref(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    try call_ref_method(rt, argument(call, 0), "unref");
    assert(call.callee != undefined_value);
    return node_shared.finish_construct(made, undefined_value);
}

//
// Calls the ref or unref method of `target` where it is an object holding one.
//
pub fn call_ref_method(rt: *Runtime, target: Value, name: []const u8) Thrown!void {
    assert(name.len > 0);
    if (!value_module.is_object(target)) {
        return;
    }
    const method = try node_shared.property(rt, target, name);
    if (object.is_callable(method)) {
        _ = try function.call(rt, method, target, &.{});
    }
    assert(name.len > 0);
}

//
// kill(pid, signal): sends `signal`, SIGTERM where none is given, to the process
// `pid` names, and gives true. The pid is validated as an integer and the signal
// as a name this system defines or a number, with node's errors, and a failure
// from the system throws node's kill error.
//
pub fn process_kill(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const pid_value = argument(call, 0);
    var pid_is_integer = value_module.is_number(pid_value);
    if (pid_is_integer) {
        const number = value_module.to_number_unchecked(pid_value);
        if (!std.math.isFinite(number) or @floor(number) != number) {
            pid_is_integer = false;
        }
    }
    if (!pid_is_integer) {
        const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE");
        const name = node_shared.text_value(rt, "pid");
        const kind = node_shared.text_value(rt, "number");
        return node_shared.throw_node_error(rt, constructor, &.{ name, kind, pid_value });
    }
    const pid_number = value_module.to_number_unchecked(pid_value);
    const pid: i64 = @intFromFloat(std.math.clamp(pid_number, -9.0e18, 9.0e18));
    const signal = try signal_argument(rt, argument(call, 1));
    if (platform_module.kill_process(&rt.platform, pid, signal)) |code| {
        const name = error_name_of(rt, code);
        var message_buffer: [128]u8 = undefined;
        const message = std.fmt.bufPrint(&message_buffer, "kill {s}", .{name}) catch unreachable;
        return throw_system_error(rt, code, "kill", message);
    }
    assert(signal < 1024);
    return node_shared.finish_construct(made, value_module.true_value);
}

//
// Returns the signal number a kill argument names: SIGTERM for undefined and
// null, the number itself for an integer, and the named signal's number for a
// string. Anything else throws node's ERR_UNKNOWN_SIGNAL.
//
pub fn signal_argument(rt: *Runtime, value: Value) Thrown!u32 {
    if (value == undefined_value or value == value_module.null_value) {
        const term = signal_number_named(rt, "SIGTERM") orelse 15;
        assert(term > 0);
        return term;
    }
    if (value_module.is_number(value)) {
        const number = value_module.to_number_unchecked(value);
        if (std.math.isFinite(number) and @floor(number) == number and number >= 0) {
            if (number > 65535) {
                return throw_system_error(rt, 22, "kill", "kill EINVAL");
            }
            assert(number <= 65535);
            return @intFromFloat(number);
        }
        return throw_unknown_signal(rt, value);
    }
    if (value_module.is_string(value)) {
        var buffer: [64]u8 = undefined;
        if (try text_into_buffer(rt, value, &buffer)) |name| {
            if (signal_number_named(rt, name)) |number| {
                assert(number > 0);
                return number;
            }
        }
        return throw_unknown_signal(rt, value);
    }
    assert(value != undefined_value);
    return throw_unknown_signal(rt, value);
}

//
// Throws node's ERR_UNKNOWN_SIGNAL for a signal argument, naming it as node does.
//
pub fn throw_unknown_signal(rt: *Runtime, value: Value) Thrown {
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, "Unknown signal: ");
    errors.append_plain_value(rt, &message, value);
    const made = errors.create_error(rt, .type_error, message.items);
    node_shared.define_data(
        rt,
        made,
        "code",
        node_shared.text_value(rt, "ERR_UNKNOWN_SIGNAL"),
        attribute.default_data,
    );
    assert(value_module.is_object(made));
    return runtime_state.throw_value(rt, made);
}

//
// abort(): ends the program at once with SIGABRT, as node's does, without the
// 'exit' event. Where the signal is ignored the program ends with its status.
//
pub fn process_abort(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = call;
    const signal = signal_number_named(rt, "SIGABRT") orelse 6;
    const pid: i64 = @intCast(platform_module.process_id(&rt.platform));
    _ = platform_module.kill_process(&rt.platform, pid, signal);
    assert(signal > 0);
    platform_module.exit_process(&rt.platform, 134);
}

//
// umask(mask): sets the file mode mask and gives the mask it replaced. The mask
// is a number or an octal string, validated as node validates it, and with no
// mask the current one is read by setting it to 0 and back, as node's gives it.
//
pub fn process_umask(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const value = argument(call, 0);
    if (value == undefined_value) {
        const current = platform_module.file_mode_mask(&rt.platform, 0);
        _ = platform_module.file_mode_mask(&rt.platform, current);
        const result = value_module.from_number(@floatFromInt(current));
        return node_shared.finish_construct(made, result);
    }
    var mask: u32 = 0;
    if (value_module.is_string(value)) {
        var bytes = try text_bytes(rt, value);
        defer bytes.deinit(runtime_state.system_allocator(rt));
        mask = node_process.parse_octal_mask(bytes.items) orelse {
            const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_VALUE");
            const name = node_shared.text_value(rt, "mask");
            const reason = node_shared.text_value(
                rt,
                "must be a 32-bit unsigned integer or an octal string",
            );
            return node_shared.throw_node_error(rt, constructor, &.{ name, value, reason });
        };
    } else {
        const validated = try validate_integer_argument(rt, state, value, "mask", 0, 4294967295);
        mask = @intCast(validated);
    }
    const previous = platform_module.file_mode_mask(&rt.platform, mask);
    assert(mask <= 0xffff_ffff);
    const result = value_module.from_number(@floatFromInt(previous));
    return node_shared.finish_construct(made, result);
}

//
// Validates `value` as an integer between `minimum` and `maximum` through
// node:internal/errors' validateInteger, which throws node's errors, and gives
// the integer.
//
pub fn validate_integer_argument(
    rt: *Runtime,
    state: Value,
    value: Value,
    name: []const u8,
    minimum: i64,
    maximum: i64,
) Thrown!i64 {
    assert(name.len > 0);
    assert(minimum < maximum);
    const validate = try node_shared.state_get(rt, state, "validateInteger");
    const arguments = [_]Value{
        value,
        node_shared.text_value(rt, name),
        value_module.from_number(@floatFromInt(minimum)),
        value_module.from_number(@floatFromInt(maximum)),
    };
    _ = try function.call(rt, validate, undefined_value, &arguments);
    assert(value_module.is_number(value));
    const number = value_module.to_number_unchecked(value);
    assert(number >= @as(f64, @floatFromInt(minimum)));
    return @intFromFloat(number);
}

//
// chdir(directory): changes the current directory, validated as a string, and
// throws node's error, naming the directory left and the one refused, where the
// system refuses it.
//
pub fn process_chdir(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const directory = argument(call, 0);
    if (!value_module.is_string(directory)) {
        const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE");
        const name = node_shared.text_value(rt, "directory");
        const kind = node_shared.text_value(rt, "string");
        return node_shared.throw_node_error(rt, constructor, &.{ name, kind, directory });
    }
    var bytes = try text_bytes(rt, directory);
    defer bytes.deinit(runtime_state.system_allocator(rt));
    if (bytes.items.len == 0) {
        return throw_chdir_error(rt, call, 2, directory);
    }
    if (platform_module.change_directory(&rt.platform, bytes.items)) |code| {
        return throw_chdir_error(rt, call, code, directory);
    }
    return node_shared.finish_construct(made, undefined_value);
}

//
// process.setUncaughtExceptionCaptureCallback(fn): sets the primary capture callback, which
// takes every uncaught exception in place of the 'uncaughtException' event, or with null
// takes it off, as node's in lib/internal/process/execution.js does. A function while one
// is set throws ERR_UNCAUGHT_EXCEPTION_CAPTURE_ALREADY_SET. Setting one turns
// process.report.reportOnUncaughtException off and keeps its setting, which taking the last
// callback off restores.
//
pub fn process_set_capture_callback(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const given = argument(call, 0);
    if (given == value_module.null_value) {
        node_shared.state_set(rt, state, "captureFn", value_module.null_value);
        const auxiliary = try node_shared.state_get(rt, state, "auxiliaryCallbacks");
        if (try node_shared.array_length(rt, auxiliary) == 0) {
            const flag = try node_shared.state_get(rt, state, "reportFlag");
            try set_report_on_uncaught(rt, state, flag);
        }
        return node_shared.finish_construct(made, undefined_value);
    }
    if (!node_shared.is_function_value(rt, given)) {
        const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE");
        const expected = node_shared.make_array(rt);
        _ = try node_shared.array_push(rt, expected, node_shared.text_value(rt, "Function"));
        _ = try node_shared.array_push(rt, expected, node_shared.text_value(rt, "null"));
        const name = node_shared.text_value(rt, "fn");
        return node_shared.throw_node_error(rt, constructor, &.{ name, expected, given });
    }
    if (try node_shared.state_get(rt, state, "captureFn") != value_module.null_value) {
        return throw_coded_error(
            rt,
            .@"error",
            "ERR_UNCAUGHT_EXCEPTION_CAPTURE_ALREADY_SET",
            "`process.setupUncaughtExceptionCapture()` was called while a capture " ++
                "callback was already active",
        );
    }
    node_shared.state_set(rt, state, "captureFn", given);
    try keep_report_on_uncaught(rt, state);
    return node_shared.finish_construct(made, undefined_value);
}

//
// process.addUncaughtExceptionCaptureCallback(fn): adds an auxiliary capture callback,
// which coexists with the primary one. Without a primary callback, the auxiliary ones are
// called last added first, and the first to give true takes the exception. The first
// callback of either kind turns process.report.reportOnUncaughtException off and keeps
// its setting.
//
pub fn process_add_capture_callback(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const given = argument(call, 0);
    const validate = try node_shared.state_get(rt, state, "validateFunction");
    _ = try function.call(rt, validate, undefined_value, &.{ given, node_shared.text_value(rt, "fn") });
    const auxiliary = try node_shared.state_get(rt, state, "auxiliaryCallbacks");
    const primary = try node_shared.state_get(rt, state, "captureFn");
    if (try node_shared.array_length(rt, auxiliary) == 0 and primary == value_module.null_value) {
        try keep_report_on_uncaught(rt, state);
    }
    _ = try node_shared.array_push(rt, auxiliary, given);
    return node_shared.finish_construct(made, undefined_value);
}

//
// process.hasUncaughtExceptionCaptureCallback(): whether a primary capture callback is set.
//
pub fn process_has_capture_callback(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const primary = try node_shared.state_get(rt, state, "captureFn");
    const result = value_module.from_boolean(primary != value_module.null_value);
    return node_shared.finish_construct(made, result);
}

//
// Keeps whether process.report.reportOnUncaughtException is true and turns it off, as
// node does when the first capture callback is set.
//
pub fn keep_report_on_uncaught(rt: *Runtime, state: Value) Thrown!void {
    const process = try node_shared.state_get(rt, state, "process");
    const report = try node_shared.property(rt, process, "report");
    const current = try node_shared.property(rt, report, "reportOnUncaughtException");
    const kept = value_module.from_boolean(current == value_module.true_value);
    node_shared.state_set(rt, state, "reportFlag", kept);
    try set_report_on_uncaught(rt, state, value_module.false_value);
}

//
// Sets process.report.reportOnUncaughtException to `value`.
//
pub fn set_report_on_uncaught(rt: *Runtime, state: Value, value: Value) Thrown!void {
    const process = try node_shared.state_get(rt, state, "process");
    const report = try node_shared.property(rt, process, "report");
    try node_shared.set_property(rt, report, "reportOnUncaughtException", value);
}

//
// The runtime's uncaught hook, node's process._fatalException from
// createOnGlobalUncaughtException: given an exception, whether it came from a promise, the
// promise and whether it is the entry module's evaluation, gives whether the program
// carries on. The entry module's rejection goes on as an exception from a promise, as
// node's ESM loader hands it on. Another rejection is first offered to the
// 'unhandledRejection' event, and with no listener goes on as an exception, its reason
// wrapped in node's UnhandledPromiseRejection when it is not error-like. The exception is
// emitted as 'uncaughtExceptionMonitor', then taken by the primary capture callback, or by
// an auxiliary one that gives true, or by an 'uncaughtException' listener, each told whether
// it came from an exception or a rejection.
//
pub fn uncaught_hook_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const process = try node_shared.state_get(rt, state, "process");
    var thrown = argument(call, 0);
    const from_promise = argument(call, 1) == value_module.true_value;
    var kind: []const u8 = "uncaughtException";
    if (from_promise and argument(call, 3) == value_module.true_value) {
        kind = "unhandledRejection";
    } else if (from_promise) {
        const rejection = try node_shared.call_method(rt, process, "emit", &.{
            node_shared.text_value(rt, "unhandledRejection"),
            thrown,
            argument(call, 2),
        });
        if (rejection == value_module.true_value) {
            return value_module.true_value;
        }
        if (!try is_error_like(rt, thrown)) {
            thrown = try make_unhandled_rejection_error(rt, thrown);
        }
        kind = "unhandledRejection";
    }
    const kind_value = node_shared.text_value(rt, kind);
    _ = try node_shared.call_method(rt, process, "emit", &.{
        node_shared.text_value(rt, "uncaughtExceptionMonitor"),
        thrown,
        kind_value,
    });
    const primary = try node_shared.state_get(rt, state, "captureFn");
    if (primary != value_module.null_value) {
        _ = try function.call(rt, primary, undefined_value, &.{thrown});
        return value_module.true_value;
    }
    const auxiliary = try node_shared.state_get(rt, state, "auxiliaryCallbacks");
    var index = try node_shared.array_length(rt, auxiliary);
    while (index > 0) {
        index -= 1;
        const callback = try node_shared.array_at(rt, auxiliary, index);
        const answer = try function.call(rt, callback, undefined_value, &.{thrown});
        if (answer == value_module.true_value) {
            return value_module.true_value;
        }
    }
    const listened = try node_shared.call_method(rt, process, "emit", &.{
        node_shared.text_value(rt, "uncaughtException"),
        thrown,
        kind_value,
    });
    return value_module.from_boolean(listened == value_module.true_value);
}

//
// node's isErrorLike: an object with an own stack property.
//
pub fn is_error_like(rt: *Runtime, value: Value) Thrown!bool {
    if (!value_module.is_object(value)) {
        return false;
    }
    const object_constructor = try node_shared.read_global(rt, "Object");
    const has = try node_shared.call_method(rt, object_constructor, "hasOwn", &.{
        value,
        node_shared.text_value(rt, "stack"),
    });
    return has == value_module.true_value;
}

//
// Makes node's UnhandledPromiseRejection for a rejection whose reason is not error-like:
// an Error with own code ERR_UNHANDLED_REJECTION and name UnhandledPromiseRejection whose
// message gives the reason as V8's NoSideEffectsToString writes it.
//
pub fn make_unhandled_rejection_error(rt: *Runtime, reason: Value) Thrown!Value {
    const gpa = runtime_state.system_allocator(rt);
    var message: errors.MessageText = .empty;
    defer message.deinit(gpa);
    errors.append_text(
        rt,
        &message,
        "This error originated either by throwing inside of an async function without a " ++
            "catch block, or by rejecting a promise which was not handled with .catch(). " ++
            "The promise rejected with the reason \"",
    );
    try append_no_side_effects_text(rt, &message, reason);
    errors.append_text(rt, &message, "\".");
    const made = errors.create_error(rt, .@"error", message.items);
    const code = node_shared.text_value(rt, "ERR_UNHANDLED_REJECTION");
    node_shared.define_data(rt, made, "code", code, attribute.default_data);
    const name = node_shared.text_value(rt, "UnhandledPromiseRejection");
    node_shared.define_data(rt, made, "name", name, attribute.default_data);
    return made;
}

//
// Appends `value` as V8's NoSideEffectsToString writes it: a primitive as its string, a
// symbol as Symbol(description), a function as its source text, an array as
// [object Array] and another object as #<ConstructorName>.
//
pub fn append_no_side_effects_text(
    rt: *Runtime,
    message: *errors.MessageText,
    value: Value,
) Thrown!void {
    if (value_module.is_symbol(value)) {
        const symbol_prototype = try node_shared.read_global(rt, "Symbol");
        const prototype = try node_shared.property(rt, symbol_prototype, "prototype");
        const to_string = try node_shared.property(rt, prototype, "toString");
        const text = try function.call(rt, to_string, value, &.{});
        errors.append_string(rt, message, text);
        return;
    }
    if (!value_module.is_object(value)) {
        errors.append_string(rt, message, try node_shared.to_string_value(rt, value));
        return;
    }
    if (node_shared.is_function_value(rt, value)) {
        const function_global = try node_shared.read_global(rt, "Function");
        const prototype = try node_shared.property(rt, function_global, "prototype");
        const to_string = try node_shared.property(rt, prototype, "toString");
        errors.append_string(rt, message, try function.call(rt, to_string, value, &.{}));
        return;
    }
    if (try is_array_value(rt, value)) {
        errors.append_text(rt, message, "[object Array]");
        return;
    }
    errors.append_text(rt, message, "#<");
    if (try inspect.constructor_name_of(rt, value)) |name| {
        errors.append_string(rt, message, name);
    } else {
        errors.append_text(rt, message, "Object");
    }
    errors.append_text(rt, message, ">");
}

//
// process.loadEnvFile(path = '.env'): reads the file at path, a string, Buffer,
// Uint8Array or file URL validated as node's getValidatedPath validates it, and sets
// each variable it names that the environment does not already hold, as node's
// LoadEnvFile and Dotenv::SetEnvironment do. A file that cannot be opened is node's
// ENOENT open error whatever stopped it, and one that cannot be read is node's
// "Contents of '...' should be a valid string." error.
//
pub fn process_load_env_file(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const gpa = runtime_state.system_allocator(rt);
    var path: std.ArrayList(u8) = .empty;
    defer path.deinit(gpa);
    const given = argument(call, 0);
    if (given == undefined_value or given == value_module.null_value) {
        path.appendSlice(gpa, ".env") catch return throw_out_of_memory(rt);
    } else {
        try validated_path_bytes(rt, state, given, &path);
    }
    var fd: i64 = 0;
    const opened = platform_module.file_open(
        &rt.platform,
        path.items,
        platform_module.file_open_read,
        0o666,
        &fd,
    );
    if (opened != 0) {
        return throw_env_file_missing(rt, path.items);
    }
    var content: std.ArrayList(u8) = .empty;
    defer content.deinit(gpa);
    var buffer: [8192]u8 = undefined;
    var read_failed = false;
    while (true) {
        var count: u32 = 0;
        const result = platform_module.file_read(&rt.platform, fd, &buffer, -1, &count);
        if (result != 0) {
            read_failed = true;
            break;
        }
        if (count == 0) {
            break;
        }
        content.appendSlice(gpa, buffer[0..count]) catch return throw_out_of_memory(rt);
    }
    _ = platform_module.file_close(&rt.platform, fd);
    if (read_failed) {
        var message: errors.MessageText = .empty;
        defer message.deinit(gpa);
        errors.append_text(rt, &message, "Contents of '");
        errors.append_text(rt, &message, path.items);
        errors.append_text(rt, &message, "' should be a valid string.");
        return throw_coded_error(rt, .type_error, "ERR_INVALID_ARG_TYPE", message.items);
    }
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    var store: node_util.DotenvStore = .{ .arena = arena_state.allocator() };
    node_util.parse_dotenv_content(&store, content.items) catch return throw_out_of_memory(rt);
    std.mem.sort(node_util.DotenvEntry, store.entries.items, {}, node_util.dotenv_entry_less);
    for (store.entries.items) |entry| {
        if (!node_process.is_environment_name(entry.key)) {
            continue;
        }
        if (environment_is_set(rt, entry.key)) {
            continue;
        }
        _ = platform_module.set_environment(&rt.platform, entry.key, entry.value);
    }
    return node_shared.finish_construct(made, undefined_value);
}

//
// Returns whether the environment holds a variable named `name`, whatever the length
// of its value.
//
pub fn environment_is_set(rt: *Runtime, name: []const u8) bool {
    assert(name.len > 0);
    const gpa = runtime_state.system_allocator(rt);
    const buffer = gpa.alloc(u8, 1048576) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    defer gpa.free(buffer);
    return platform_module.environment_variable(&rt.platform, name, buffer) != null;
}

//
// Writes the bytes of path argument `value` to `out`, as node's getValidatedPath takes
// a path: a file URL becomes its file path, through fileURLToPath's rules and errors,
// and then a string or Uint8Array is taken, with node's errors for another value and
// for a path holding a null byte.
//
pub fn validated_path_bytes(
    rt: *Runtime,
    state: Value,
    value: Value,
    out: *std.ArrayList(u8),
) Thrown!void {
    assert(value_module.is_object(state));
    const gpa = runtime_state.system_allocator(rt);
    var path = value;
    if (try is_url_like(rt, value)) {
        const allocator = node_url.allocator_of(rt);
        var url = try node_url.file_url_argument(rt, state, value, "path");
        defer url.deinit(allocator);
        const converted = try node_url.path_of_file_url(rt, &url, rt.platform.os == .windows);
        defer allocator.free(converted);
        path = node_url.value_of_utf8(rt, converted);
    }
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(gpa);
    if (value_module.is_string(path)) {
        bytes = try text_bytes(rt, path);
    } else if (is_uint8_array_value(path)) {
        const held = try node_buffer.bytes_argument(rt, path);
        bytes.appendSlice(gpa, held) catch return throw_out_of_memory(rt);
    } else {
        const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE");
        const expected = node_shared.make_array(rt);
        for ([_][]const u8{ "string", "Buffer", "URL" }) |name| {
            _ = try node_shared.array_push(rt, expected, node_shared.text_value(rt, name));
        }
        const name = node_shared.text_value(rt, "path");
        return node_shared.throw_node_error(rt, constructor, &.{ name, expected, path });
    }
    if (std.mem.indexOfScalar(u8, bytes.items, 0) != null) {
        const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_VALUE");
        return node_shared.throw_node_error(rt, constructor, &.{
            node_shared.text_value(rt, "path"),
            path,
            node_shared.text_value(rt, "must be a string, Uint8Array, or URL without null bytes"),
        });
    }
    out.appendSlice(gpa, bytes.items) catch return throw_out_of_memory(rt);
}

//
// Returns whether `value` reads as a URL to node's isURL: an href and a protocol that
// are truthy, and no auth or path property, as a URL instance has.
//
pub fn is_url_like(rt: *Runtime, value: Value) Thrown!bool {
    if (!value_module.is_object(value)) {
        return false;
    }
    const href = try node_shared.property(rt, value, "href");
    if (!conversions.to_boolean(href)) {
        return false;
    }
    const protocol = try node_shared.property(rt, value, "protocol");
    if (!conversions.to_boolean(protocol)) {
        return false;
    }
    if (try node_shared.property(rt, value, "auth") != undefined_value) {
        return false;
    }
    return try node_shared.property(rt, value, "path") == undefined_value;
}

//
// Returns whether `value` is a Uint8Array, a Buffer included.
//
pub fn is_uint8_array_value(value: Value) bool {
    if (!value_module.is_object(value)) {
        return false;
    }
    if (object_layout.class_of(value) != .typed_array) {
        return false;
    }
    const typed_array = typed_array_object.typed_array_of(value);
    return typed_array_object.element_type_of(typed_array) == .uint8;
}

//
// Throws the error node's LoadEnvFile gives for a file it cannot open, a UVException
// for ENOENT with syscall open and the path, whatever error stopped the open.
//
pub fn throw_env_file_missing(rt: *Runtime, path: []const u8) Thrown {
    const gpa = runtime_state.system_allocator(rt);
    var message: errors.MessageText = .empty;
    defer message.deinit(gpa);
    errors.append_text(rt, &message, "ENOENT: no such file or directory, open '");
    errors.append_text(rt, &message, path);
    errors.append_text(rt, &message, "'");
    const made = errors.create_error(rt, .@"error", message.items);
    var uv_code: f64 = -2;
    if (rt.platform.os == .windows) {
        uv_code = -4058;
    }
    node_shared.define_data(rt, made, "errno", value_module.from_number(uv_code), attribute.default_data);
    const code = node_shared.text_value(rt, "ENOENT");
    node_shared.define_data(rt, made, "code", code, attribute.default_data);
    const syscall = node_shared.text_value(rt, "open");
    node_shared.define_data(rt, made, "syscall", syscall, attribute.default_data);
    const path_value = text_from_platform(rt, path);
    node_shared.define_data(rt, made, "path", path_value, attribute.default_data);
    return runtime_state.throw_value(rt, made);
}

//
// process.execve(execPath, args = [], env = process.env): replaces the running program
// with the one at execPath, as node's execve in lib/internal/process/per_thread.js and
// node_process_methods.cc do. It warns once that the feature is experimental, refuses
// on Windows, validates its arguments with node's errors and builds the environment
// from env's own enumerable string entries. It returns only by throwing: node's
// ErrnoException, `CODE, description 'execPath'`, when the system refuses the program.
// Exit handlers and 'exit' listeners do not run, as in node.
//
pub fn process_execve(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    try warn_execve_experimental(rt, state);
    if (rt.platform.os == .windows) {
        return throw_coded_error(
            rt,
            .type_error,
            "ERR_FEATURE_UNAVAILABLE_ON_PLATFORM",
            "The feature process.execve is unavailable on the current platform, " ++
                "which is being used to run Node.js",
        );
    }
    const exec_path = argument(call, 0);
    var args = argument(call, 1);
    if (args == undefined_value) {
        args = node_shared.make_array(rt);
    }
    var env = argument(call, 2);
    if (env == undefined_value) {
        env = try node_shared.state_get(rt, state, "env");
    }
    try validate_string(rt, state, exec_path, "execPath");
    const validate_array = try node_shared.state_get(rt, state, "validateArray");
    _ = try function.call(rt, validate_array, undefined_value, &.{
        args,
        node_shared.text_value(rt, "args"),
    });
    const gpa = runtime_state.system_allocator(rt);
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var argument_list: std.ArrayList(?[*:0]const u8) = .empty;
    const count = try node_shared.array_length(rt, args);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const entry = try node_shared.array_at(rt, args, index);
        const text = try execve_text(rt, arena, entry);
        if (text == null) {
            var name: errors.MessageText = .empty;
            defer name.deinit(gpa);
            errors.append_text(rt, &name, "args[");
            var digits: [24]u8 = undefined;
            const printed = std.fmt.bufPrint(&digits, "{d}", .{index}) catch unreachable;
            errors.append_text(rt, &name, printed);
            errors.append_text(rt, &name, "]");
            const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_VALUE");
            return node_shared.throw_node_error(rt, constructor, &.{
                string.string_from_wtf8(rt, name.items),
                entry,
                node_shared.text_value(rt, "must be a string without null bytes"),
            });
        }
        argument_list.append(arena, text.?) catch return throw_out_of_memory(rt);
    }
    argument_list.append(arena, null) catch return throw_out_of_memory(rt);
    const validate_object = try node_shared.state_get(rt, state, "validateObject");
    _ = try function.call(rt, validate_object, undefined_value, &.{
        env,
        node_shared.text_value(rt, "env"),
    });
    var environment_list: std.ArrayList(?[*:0]const u8) = .empty;
    const object_constructor = try node_shared.read_global(rt, "Object");
    const entries = try node_shared.call_method(rt, object_constructor, "entries", &.{env});
    const entry_count = try node_shared.array_length(rt, entries);
    index = 0;
    while (index < entry_count) : (index += 1) {
        const pair = try node_shared.array_at(rt, entries, index);
        const key = try node_shared.array_at(rt, pair, 0);
        const value = try node_shared.array_at(rt, pair, 1);
        const key_text = try execve_text(rt, arena, key);
        const value_text = try execve_text(rt, arena, value);
        if (key_text == null or value_text == null) {
            const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_VALUE");
            return node_shared.throw_node_error(rt, constructor, &.{
                node_shared.text_value(rt, "env"),
                env,
                node_shared.text_value(
                    rt,
                    "must be an object with string keys and values without null bytes",
                ),
            });
        }
        const joined = std.fmt.allocPrintSentinel(
            arena,
            "{s}={s}",
            .{ std.mem.span(key_text.?), std.mem.span(value_text.?) },
            0,
        ) catch return throw_out_of_memory(rt);
        environment_list.append(arena, joined.ptr) catch return throw_out_of_memory(rt);
    }
    environment_list.append(arena, null) catch return throw_out_of_memory(rt);
    const path = (try execve_text(rt, arena, exec_path)) orelse {
        return throw_execve_error(rt, 2, exec_path);
    };
    const arguments_pointer: [*:null]const ?[*:0]const u8 = @ptrCast(argument_list.items.ptr);
    const environment_pointer: [*:null]const ?[*:0]const u8 =
        @ptrCast(environment_list.items.ptr);
    const code = platform_module.replace_program(
        &rt.platform,
        path,
        arguments_pointer,
        environment_pointer,
    );
    return throw_execve_error(rt, code, exec_path);
}

//
// Emits node's ExperimentalWarning for process.execve, once, as emitExperimentalWarning
// does on the first call.
//
pub fn warn_execve_experimental(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    const warned = try node_shared.state_get(rt, state, "execveWarned");
    if (warned == value_module.true_value) {
        return;
    }
    node_shared.state_set(rt, state, "execveWarned", value_module.true_value);
    const process = try node_shared.state_get(rt, state, "process");
    _ = try node_shared.call_method(rt, process, "emitWarning", &.{
        node_shared.text_value(
            rt,
            "process.execve is an experimental feature and might change at any time",
        ),
        node_shared.text_value(rt, "ExperimentalWarning"),
    });
}

//
// Returns `value` as a null-terminated UTF-8 string in `arena` when it is a string
// without a null character, and null for any other value, as process.execve accepts
// its program, arguments and environment entries.
//
pub fn execve_text(rt: *Runtime, arena: std.mem.Allocator, value: Value) Thrown!?[*:0]const u8 {
    if (!value_module.is_string(value)) {
        return null;
    }
    var bytes = try text_bytes(rt, value);
    defer bytes.deinit(runtime_state.system_allocator(rt));
    if (std.mem.indexOfScalar(u8, bytes.items, 0) != null) {
        return null;
    }
    const copy = arena.dupeZ(u8, bytes.items) catch return throw_out_of_memory(rt);
    return copy.ptr;
}

//
// Throws node's ErrnoException for a refused execve: the message `CODE, description
// 'path'` with the system's description of the error, and the errno, code, path and
// syscall properties in node's order.
//
pub fn throw_execve_error(rt: *Runtime, code: i32, path: Value) Thrown {
    assert(code > 0);
    assert(value_module.is_string(path));
    const name = error_name_of(rt, code);
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, name);
    errors.append_text(rt, &message, ", ");
    var unknown: [40]u8 = undefined;
    errors.append_text(rt, &message, system_error_description(rt, name, code, &unknown));
    errors.append_text(rt, &message, " '");
    errors.append_string(rt, &message, path);
    errors.append_text(rt, &message, "'");
    const made = errors.create_error(rt, .@"error", message.items);
    const errno_value = value_module.from_number(@floatFromInt(code));
    node_shared.define_data(rt, made, "errno", errno_value, attribute.default_data);
    const code_value = node_shared.text_value(rt, name);
    node_shared.define_data(rt, made, "code", code_value, attribute.default_data);
    node_shared.define_data(rt, made, "path", path, attribute.default_data);
    const syscall = node_shared.text_value(rt, "execve");
    node_shared.define_data(rt, made, "syscall", syscall, attribute.default_data);
    return runtime_state.throw_value(rt, made);
}

//
// The C library's strerror text for the error named `name`, as node's ErrnoException
// takes it, for the errors execve gives; glibc and macOS word these the same. Another
// error reads as the C library's unknown error text, written into `buffer`.
//
pub fn system_error_description(
    rt: *Runtime,
    name: []const u8,
    code: i32,
    buffer: *[40]u8,
) []const u8 {
    assert(code > 0);
    const known = [_]struct { name: []const u8, text: []const u8 }{
        .{ .name = "EPERM", .text = "Operation not permitted" },
        .{ .name = "ENOENT", .text = "No such file or directory" },
        .{ .name = "EIO", .text = "Input/output error" },
        .{ .name = "E2BIG", .text = "Argument list too long" },
        .{ .name = "ENOEXEC", .text = "Exec format error" },
        .{ .name = "ENOMEM", .text = "Cannot allocate memory" },
        .{ .name = "EACCES", .text = "Permission denied" },
        .{ .name = "EFAULT", .text = "Bad address" },
        .{ .name = "ENOTDIR", .text = "Not a directory" },
        .{ .name = "EISDIR", .text = "Is a directory" },
        .{ .name = "EINVAL", .text = "Invalid argument" },
        .{ .name = "ENFILE", .text = "Too many open files in system" },
        .{ .name = "EMFILE", .text = "Too many open files" },
        .{ .name = "ETXTBSY", .text = "Text file busy" },
        .{ .name = "ENAMETOOLONG", .text = "File name too long" },
        .{ .name = "ELOOP", .text = "Too many levels of symbolic links" },
    };
    for (known) |entry| {
        if (std.mem.eql(u8, entry.name, name)) {
            return entry.text;
        }
    }
    if (rt.platform.os == .macos) {
        return std.fmt.bufPrint(buffer, "Unknown error: {d}", .{code}) catch unreachable;
    }
    return std.fmt.bufPrint(buffer, "Unknown error {d}", .{code}) catch unreachable;
}

//
// Throws node's chdir error: the error name and its description, the directory
// the program is in as path and the one refused as dest.
//
pub fn throw_chdir_error(
    rt: *Runtime,
    call: *const NativeCall,
    code: i32,
    directory: Value,
) Thrown {
    assert(code != 0);
    assert(value_module.is_string(directory));
    const name = error_name_of(rt, code);
    const description = node_process.error_description(name);
    var current: Value = node_shared.text_value(rt, "");
    if (node_native.cwd(rt, call)) |cwd| {
        current = cwd;
    } else |_| {
        rt.pending_exception = undefined_value;
    }
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, name);
    errors.append_text(rt, &message, ": ");
    errors.append_text(rt, &message, description);
    errors.append_text(rt, &message, ", chdir '");
    errors.append_string(rt, &message, current);
    errors.append_text(rt, &message, "' -> '");
    errors.append_string(rt, &message, directory);
    errors.append_text(rt, &message, "'");
    const made = errors.create_error(rt, .@"error", message.items);
    node_shared.define_data(
        rt,
        made,
        "errno",
        value_module.from_number(-@as(f64, @floatFromInt(@abs(code)))),
        attribute.default_data,
    );
    node_shared.define_data(
        rt,
        made,
        "syscall",
        node_shared.text_value(rt, "chdir"),
        attribute.default_data,
    );
    node_shared.define_data(
        rt,
        made,
        "code",
        node_shared.text_value(rt, name),
        attribute.default_data,
    );
    node_shared.define_data(rt, made, "path", current, attribute.default_data);
    node_shared.define_data(rt, made, "dest", directory, attribute.default_data);
    assert(value_module.is_object(made));
    return runtime_state.throw_value(rt, made);
}

//
// getuid, geteuid, getgid and getegid: the process's user and group ids from the
// platform layer, absent on Windows as node's are. Where the platform layer
// gives no ids the reading is undefined.
//
pub fn process_getuid(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const result = try process_id_value(rt, .user);
    assert(result != value_module.empty_value);
    return node_shared.finish_construct(made, result);
}

//
// geteuid(), as process_getuid does for the user id.
//
pub fn process_geteuid(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const result = try process_id_value(rt, .effective_user);
    assert(result != value_module.empty_value);
    return node_shared.finish_construct(made, result);
}

//
// getgid(), as process_getuid does for the user id.
//
pub fn process_getgid(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const result = try process_id_value(rt, .group);
    assert(result != value_module.empty_value);
    return node_shared.finish_construct(made, result);
}

//
// getegid(), as process_getuid does for the user id.
//
pub fn process_getegid(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const result = try process_id_value(rt, .effective_group);
    assert(result != value_module.empty_value);
    return node_shared.finish_construct(made, result);
}

//
// Which of the process's ids a reading or a setting names.
//
pub const ProcessIdKind = enum {
    user,
    effective_user,
    group,
    effective_group,
};

//
// Returns one of the process's ids as a number, or undefined where the platform
// layer gives no ids.
//
pub fn process_id_value(rt: *Runtime, kind: ProcessIdKind) Thrown!Value {
    const ids = platform_module.process_ids(&rt.platform) orelse {
        return undefined_value;
    };
    var id: u32 = 0;
    switch (kind) {
        .user => {
            id = ids.user;
        },
        .effective_user => {
            id = ids.effective_user;
        },
        .group => {
            id = ids.group;
        },
        .effective_group => {
            id = ids.effective_group;
        },
    }
    assert(id <= 0xffff_ffff);
    return value_module.from_number(@floatFromInt(id));
}

//
// getgroups(): the supplementary group ids, as node's GetGroups reads them with getgroups,
// with the effective group id added at the end when the list does not hold it.
//
pub fn process_getgroups(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const gpa = runtime_state.system_allocator(rt);
    const ids = gpa.alloc(u32, max_group_count) catch {
        return throw_out_of_memory(rt);
    };
    defer gpa.free(ids);
    var count: u32 = 0;
    switch (platform_module.get_groups(&rt.platform, ids)) {
        .count => |read| {
            count = read;
        },
        .system_error => |code| {
            return throw_errno_exception(rt, code, "getgroups");
        },
    }
    const groups = node_shared.make_array(rt);
    for (ids[0..count]) |id| {
        _ = try node_shared.array_push(rt, groups, value_module.from_number(@floatFromInt(id)));
    }
    const effective = try process_id_value(rt, .effective_group);
    if (effective != undefined_value) {
        const effective_id: u32 = @intFromFloat(value_module.to_number_unchecked(effective));
        if (std.mem.indexOfScalar(u32, ids[0..count], effective_id) == null) {
            _ = try node_shared.array_push(rt, groups, effective);
        }
    }
    assert(value_module.is_object(groups));
    return node_shared.finish_construct(made, groups);
}

//
// getBuiltinModule(id): the built-in module `id` names, with or without the node: scheme,
// as node's does: validateString, BuiltinModule.normalizeRequirableId, which takes a node:
// name any program may require and a bare name that needs no scheme, and the module's
// exports, as require gives them; any other id gives undefined. jsn compiles every module
// ahead of time, so the module is the one compiled into the program, which a literal
// getBuiltinModule("...") or require("...") brings in. Where node would load a built-in
// module the program does not hold, jsn throws ERR_UNKNOWN_BUILTIN_MODULE, as a computed
// require does, which docs/module-formats.md explains.
//
pub fn process_get_builtin_module(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const id = argument(call, 0);
    const validator = try node_shared.state_get(rt, state, "validateString");
    _ = try function.call(rt, validator, undefined_value, &.{
        id,
        node_shared.text_value(rt, "id"),
    });
    var bytes = try text_bytes(rt, id);
    defer bytes.deinit(runtime_state.system_allocator(rt));
    const normalized = normalize_requirable_id(bytes.items) orelse {
        return node_shared.finish_construct(made, undefined_value);
    };
    var path_buffer: [64]u8 = undefined;
    const path = std.fmt.bufPrint(&path_buffer, "node:{s}", .{normalized}) catch unreachable;
    const path_value = node_shared.text_value(rt, path);
    const index = try node_commonjs.module_index_of_path(rt, path_value);
    if (value_module.to_number_unchecked(index) < 0) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, "No such built-in module: ");
        errors.append_text(rt, &message, path);
        const failure = errors.create_error(rt, .@"error", message.items);
        node_shared.define_data(rt, failure, "code",
            node_shared.text_value(rt, "ERR_UNKNOWN_BUILTIN_MODULE"), attribute.default_data);
        return runtime_state.throw_value(rt, failure);
    }
    const namespace = try node_commonjs.evaluate_module_value(rt, index);
    const exports = try node_shared.property(rt, namespace, "default");
    return node_shared.finish_construct(made, exports);
}

//
// BuiltinModule.normalizeRequirableId: the name without its scheme for a node: name that
// canBeRequiredByUsers, any public built-in module, and the name itself for a bare name
// that canBeRequiredWithoutScheme, one not kept to the node: scheme; null otherwise.
//
pub fn normalize_requirable_id(id: []const u8) ?[]const u8 {
    if (std.mem.startsWith(u8, id, "node:")) {
        const normalized = id["node:".len..];
        for (node_commonjs.scheme_only_module_names) |name| {
            if (std.mem.eql(u8, name, id)) {
                return normalized;
            }
        }
        for (node_commonjs.builtin_module_names) |name| {
            if (std.mem.eql(u8, name, normalized)) {
                return normalized;
            }
        }
        return null;
    }
    for (node_commonjs.builtin_module_names) |name| {
        if (std.mem.eql(u8, name, id)) {
            return id;
        }
    }
    return null;
}

//
// The most supplementary group ids a process can have, the kernel's NGROUPS_MAX on Linux,
// which is more than macOS allows.
//
pub const max_group_count: usize = 65536;

//
// Throws node's ErrnoException for a failed call: an Error whose message is the error name
// and the C library's description, "EPERM, Operation not permitted", with the positive
// error number as errno, the name as code and the call as syscall, as the credential
// functions throw.
//
pub fn throw_errno_exception(rt: *Runtime, code: i32, syscall: []const u8) Thrown {
    assert(code != 0);
    assert(syscall.len > 0);
    const size: i32 = @intCast(@abs(code));
    const name = error_name_of(rt, size);
    var unknown: [40]u8 = undefined;
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, name);
    errors.append_text(rt, &message, ", ");
    errors.append_text(rt, &message, system_error_description(rt, name, size, &unknown));
    const made = errors.create_error(rt, .@"error", message.items);
    const errno_value = value_module.from_number(@floatFromInt(size));
    node_shared.define_data(rt, made, "errno", errno_value, attribute.default_data);
    node_shared.define_data(rt, made, "code", node_shared.text_value(rt, name),
        attribute.default_data);
    node_shared.define_data(rt, made, "syscall", node_shared.text_value(rt, syscall),
        attribute.default_data);
    return runtime_state.throw_value(rt, made);
}

//
// Throws node's ERR_UNKNOWN_CREDENTIAL for the credential `id` of `kind`, "User" or "Group":
// "<kind> identifier does not exist: <id>".
//
pub fn throw_unknown_credential(rt: *Runtime, kind: []const u8, id: Value) Thrown {
    assert(kind.len > 0);
    const text = try conversions.to_string(rt, id);
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, kind);
    errors.append_text(rt, &message, " identifier does not exist: ");
    errors.append_string(rt, &message, text);
    const made = errors.create_error(rt, .@"error", message.items);
    node_shared.define_data(
        rt,
        made,
        "code",
        node_shared.text_value(rt, "ERR_UNKNOWN_CREDENTIAL"),
        attribute.default_data,
    );
    return runtime_state.throw_value(rt, made);
}

//
// validateId(id, name) from node's credential setters: a number must be a uint32, through
// validateInteger, and anything else but a string throws ERR_INVALID_ARG_TYPE naming both
// types.
//
pub fn validate_credential_id(rt: *Runtime, state: Value, value: Value, name: Value) Thrown!void {
    assert(value_module.is_string(name));
    if (value_module.is_number(value)) {
        const validate = try node_shared.state_get(rt, state, "validateInteger");
        _ = try function.call(rt, validate, undefined_value, &.{
            value,
            name,
            value_module.from_number(0),
            value_module.from_number(4294967295),
        });
        return;
    }
    if (!value_module.is_string(value)) {
        const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE");
        const kinds = node_shared.make_array(rt);
        _ = try node_shared.array_push(rt, kinds, node_shared.text_value(rt, "number"));
        _ = try node_shared.array_push(rt, kinds, node_shared.text_value(rt, "string"));
        return node_shared.throw_node_error(rt, constructor, &.{ name, kinds, value });
    }
}

//
// The id a validated credential names, as node's uid_by_name and gid_by_name give it: a
// number is the id itself, and a name is looked up in the user or group database, giving
// null when it has no such name.
//
pub fn credential_id(rt: *Runtime, value: Value, kind: CredentialKind) Thrown!?u32 {
    if (value_module.is_number(value)) {
        const number = value_module.to_number_unchecked(value);
        assert(number >= 0 and number <= 4294967295);
        return @intFromFloat(number);
    }
    assert(value_module.is_string(value));
    var bytes = try text_bytes(rt, value);
    defer bytes.deinit(runtime_state.system_allocator(rt));
    if (bytes.items.len == 0) {
        return null;
    }
    switch (kind) {
        .user => {
            return platform_module.user_id_by_name(&rt.platform, bytes.items);
        },
        .group => {
            return platform_module.group_id_by_name(&rt.platform, bytes.items);
        },
    }
}

//
// Which database credential_id looks a name up in.
//
pub const CredentialKind = enum {
    user,
    group,
};

//
// setgroups(groups): validates `groups` as an array of ids, each a uint32 or a name, looks
// each name up in the group database, throwing ERR_UNKNOWN_CREDENTIAL for the first that
// has no entry, and sets the supplementary groups to them, as node's setgroups does.
//
pub fn process_setgroups(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const groups = argument(call, 0);
    const validate_array = try node_shared.state_get(rt, state, "validateArray");
    _ = try function.call(rt, validate_array, undefined_value, &.{
        groups,
        node_shared.text_value(rt, "groups"),
    });
    var index: u64 = 0;
    while (index < try node_shared.array_length(rt, groups)) : (index += 1) {
        var name_buffer: [40]u8 = undefined;
        const name = std.fmt.bufPrint(&name_buffer, "groups[{d}]", .{index}) catch unreachable;
        const group = try node_shared.array_at(rt, groups, index);
        try validate_credential_id(rt, state, group, node_shared.text_value(rt, name));
    }
    const length = try node_shared.array_length(rt, groups);
    const gpa = runtime_state.system_allocator(rt);
    const ids = gpa.alloc(u32, @max(length, 1)) catch {
        return throw_out_of_memory(rt);
    };
    defer gpa.free(ids);
    index = 0;
    while (index < length) : (index += 1) {
        const group = try node_shared.array_at(rt, groups, index);
        const id = try credential_id(rt, group, .group) orelse {
            return throw_unknown_credential(rt, "Group", group);
        };
        ids[index] = id;
    }
    if (platform_module.set_groups(&rt.platform, ids[0..length])) |code| {
        return throw_errno_exception(rt, code, "setgroups");
    }
    return node_shared.finish_construct(made, undefined_value);
}

//
// initgroups(user, extraGroup): validates both as ids, finds the user's name, from the user
// database when given a number, and the extra group's id, throwing ERR_UNKNOWN_CREDENTIAL for
// the one that has no entry, and sets the supplementary groups to the user's groups and the
// extra group, as node's initgroups does.
//
pub fn process_initgroups(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const user = argument(call, 0);
    const extra_group = argument(call, 1);
    try validate_credential_id(rt, state, user, node_shared.text_value(rt, "user"));
    try validate_credential_id(rt, state, extra_group, node_shared.text_value(rt, "extraGroup"));
    const gpa = runtime_state.system_allocator(rt);
    var name_buffer: [1024]u8 = undefined;
    var user_name: []const u8 = "";
    var user_bytes: std.ArrayList(u8) = .empty;
    defer user_bytes.deinit(gpa);
    if (value_module.is_number(user)) {
        const id = try credential_id(rt, user, .user) orelse unreachable;
        user_name = platform_module.user_name_by_id(&rt.platform, id, &name_buffer) orelse {
            return throw_unknown_credential(rt, "User", user);
        };
    } else {
        user_bytes = try text_bytes(rt, user);
        user_name = user_bytes.items;
    }
    const extra = try credential_id(rt, extra_group, .group) orelse {
        return throw_unknown_credential(rt, "Group", extra_group);
    };
    if (user_name.len == 0) {
        return throw_errno_exception(rt, 1, "initgroups");
    }
    if (platform_module.init_groups(&rt.platform, user_name, extra)) |code| {
        return throw_errno_exception(rt, code, "initgroups");
    }
    return node_shared.finish_construct(made, undefined_value);
}

//
// setuid(id), seteuid(id), setgid(id) and setegid(id): set one of the process's
// ids through the platform layer, validated as node's wrapIdSetter validates it. A
// name is looked up in the user or group database, and one with no entry throws
// node's ERR_UNKNOWN_CREDENTIAL.
//
pub fn process_setuid(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    try set_process_id(rt, call, .user);
    assert(call.callee != undefined_value);
    return node_shared.finish_construct(made, undefined_value);
}

//
// seteuid(id), as process_setuid does for the user id.
//
pub fn process_seteuid(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    try set_process_id(rt, call, .effective_user);
    assert(call.callee != undefined_value);
    return node_shared.finish_construct(made, undefined_value);
}

//
// setgid(id), as process_setuid does for the user id.
//
pub fn process_setgid(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    try set_process_id(rt, call, .group);
    assert(call.callee != undefined_value);
    return node_shared.finish_construct(made, undefined_value);
}

//
// setegid(id), as process_setuid does for the user id.
//
pub fn process_setegid(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    try set_process_id(rt, call, .effective_group);
    assert(call.callee != undefined_value);
    return node_shared.finish_construct(made, undefined_value);
}

//
// Sets the id `kind` names from the call's first argument, as node's wrapIdSetter
// does: validateId, a name looked up in the user or group database, throwing
// ERR_UNKNOWN_CREDENTIAL when it has no entry, and node's ErrnoException where the
// system refuses the id.
//
pub fn set_process_id(rt: *Runtime, call: *const NativeCall, kind: ProcessIdKind) Thrown!void {
    const state = node_shared.state_of(call);
    const value = argument(call, 0);
    try validate_credential_id(rt, state, value, node_shared.text_value(rt, "id"));
    const user = kind == .user or kind == .effective_user;
    var credential_kind: CredentialKind = .group;
    var type_name: []const u8 = "Group";
    if (user) {
        credential_kind = .user;
        type_name = "User";
    }
    const id = try credential_id(rt, value, credential_kind) orelse {
        return throw_unknown_credential(rt, type_name, value);
    };
    var outcome: ?i32 = null;
    var syscall: []const u8 = "setuid";
    switch (kind) {
        .user => {
            outcome = platform_module.set_user_id(&rt.platform, id, false);
            syscall = "setuid";
        },
        .effective_user => {
            outcome = platform_module.set_user_id(&rt.platform, id, true);
            syscall = "seteuid";
        },
        .group => {
            outcome = platform_module.set_group_id(&rt.platform, id, false);
            syscall = "setgid";
        },
        .effective_group => {
            outcome = platform_module.set_group_id(&rt.platform, id, true);
            syscall = "setegid";
        },
    }
    if (outcome) |code| {
        return throw_errno_exception(rt, code, syscall);
    }
    assert(id <= 0xffff_ffff);
}

//
// Makes process.finalization: register, registerBeforeExit and unregister, which
// hold a callback against an object and run it as the program ends, as node's
// does. The callbacks are held in the shared state's lists, which keeps the
// objects alive until then, where node holds them weakly.
//
pub fn make_finalization(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const finalization = object.create_plain_object(rt);
    const methods = [_]struct { name: []const u8, body: define.NativeBody, length: u32 }{
        .{ .name = "register", .body = finalization_register, .length = 2 },
        .{ .name = "registerBeforeExit", .body = finalization_register_before_exit, .length = 2 },
        .{ .name = "unregister", .body = finalization_unregister, .length = 1 },
    };
    inline for (methods) |method| {
        const made = node_shared.make_plain_function(
            rt, method.body, method.name, method.length, state,
        );
        node_shared.define_data(rt, finalization, method.name, made, attribute.default_data);
    }
    assert(value_module.is_object(finalization));
    return finalization;
}

//
// register(object, callback): holds `callback` to run as the program ends and
// gives the unregister function for the registration, as node's does. The object
// is validated as node validates it; a callback that is not a function is held
// and never called, as node's register takes it.
//
pub fn finalization_register(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const unregister = try register_finalization(rt, call, "finalizationCallbacks");
    assert(object.is_callable(unregister));
    return node_shared.finish_construct(made, unregister);
}

//
// registerBeforeExit(object, callback), as finalization_register does, for the
// callbacks that run at 'beforeExit'.
//
pub fn finalization_register_before_exit(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const unregister = try register_finalization(rt, call, "finalizationBeforeExitCallbacks");
    assert(object.is_callable(unregister));
    return node_shared.finish_construct(made, unregister);
}

//
// Holds one finalization registration in the state's list `list_name` and gives
// its unregister function, which holds the entry in its second slot.
//
pub fn register_finalization(
    rt: *Runtime,
    call: *const NativeCall,
    list_name: []const u8,
) Thrown!Value {
    assert(list_name.len > 0);
    const state = node_shared.state_of(call);
    const target = argument(call, 0);
    if (!value_module.is_object(target)) {
        const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE");
        const name = node_shared.text_value(rt, "obj");
        const kind = node_shared.text_value(rt, "object");
        return node_shared.throw_node_error(rt, constructor, &.{ name, kind, target });
    }
    const entry = object.create_plain_object(rt);
    node_shared.define_data(rt, entry, "ref", target, attribute.default_data);
    node_shared.define_data(rt, entry, "callback", argument(call, 1), attribute.default_data);
    node_shared.define_data(rt, entry, "list", node_shared.text_value(rt, list_name),
        attribute.default_data);
    const list = try node_shared.state_get(rt, state, list_name);
    _ = try node_shared.array_push(rt, list, entry);
    const unregister = node_shared.make_plain_function(
        rt,
        finalization_unregister_entry,
        "unregister",
        1,
        state,
    );
    define.slots_of(unregister)[1] = entry;
    assert(object.is_callable(unregister));
    return unregister;
}

//
// unregister(object): takes every registration held against `object` out of both
// lists, as node's does. An argument that is not an object unregisters no entry.
//
pub fn finalization_unregister(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    try remove_finalization_ref(rt, state, argument(call, 0));
    assert(call.callee != undefined_value);
    return node_shared.finish_construct(made, undefined_value);
}

//
// The unregister function a registration gives: takes that entry out of its list.
//
pub fn finalization_unregister_entry(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const entry = define.slots_of(call.callee)[1];
    assert(value_module.is_object(entry));
    const list_name_value = try node_shared.property(rt, entry, "list");
    var buffer: [64]u8 = undefined;
    if (try text_into_buffer(rt, list_name_value, &buffer)) |list_name| {
        const list = try node_shared.state_get(rt, state, list_name);
        try remove_array_entry(rt, list, entry);
    }
    assert(value_module.is_object(entry));
    return node_shared.finish_construct(made, undefined_value);
}

//
// Takes every finalization entry held against `target` out of both lists.
//
pub fn remove_finalization_ref(rt: *Runtime, state: Value, target: Value) Thrown!void {
    assert(value_module.is_object(state));
    const names = [_][]const u8{ "finalizationCallbacks", "finalizationBeforeExitCallbacks" };
    for (names) |name| {
        const list = try node_shared.state_get(rt, state, name);
        var index: u64 = 0;
        while (index < try node_shared.array_length(rt, list)) {
            const entry = try node_shared.array_at(rt, list, index);
            const ref = try node_shared.property(rt, entry, "ref");
            if (ref == target) {
                _ = try node_shared.array_remove_at(rt, list, index);
            } else {
                index += 1;
            }
        }
    }
    assert(target != value_module.empty_value);
}

//
// Takes `entry` out of the array `list` where it is there.
//
pub fn remove_array_entry(rt: *Runtime, list: Value, entry: Value) Thrown!void {
    assert(value_module.is_object(list));
    var index: u64 = 0;
    while (index < try node_shared.array_length(rt, list)) : (index += 1) {
        if (try node_shared.array_at(rt, list, index) == entry) {
            _ = try node_shared.array_remove_at(rt, list, index);
            return;
        }
    }
    assert(index >= try node_shared.array_length(rt, list));
}

//
// Runs the finalization callbacks as the program ends: the registerBeforeExit
// list, then the register list, each callback that is a function called with no
// arguments. Both lists are emptied first, so a callback registering another
// callback does not run it in the same ending.
//
pub fn run_finalization_callbacks(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    const names = [_][]const u8{ "finalizationBeforeExitCallbacks", "finalizationCallbacks" };
    for (names) |name| {
        const list = try node_shared.state_get(rt, state, name);
        const entries = try node_shared.array_copy(rt, list);
        try node_shared.set_property(rt, list, "length", value_module.from_number(0));
        var index: u64 = 0;
        while (index < try node_shared.array_length(rt, entries)) : (index += 1) {
            const entry = try node_shared.array_at(rt, entries, index);
            const callback = try node_shared.property(rt, entry, "callback");
            if (object.is_callable(callback)) {
                _ = try function.call(rt, callback, undefined_value, &.{});
            }
        }
    }
    assert(value_module.is_object(state));
}

//
// Makes process.report: writeReport and getReport with the settings accessors
// node gives, their values held in the shared state. getReport gives the report
// object's fields in node's order with the readings jsn has; writeReport writes the
// same report as node's JSON to a file or a standard stream.
//
pub fn make_report(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const settings = object.create_plain_object(rt);
    node_shared.state_set(rt, state, "reportSettings", settings);
    const defaults = [_]struct { name: []const u8, value: Value }{
        .{ .name = "directory", .value = node_shared.text_value(rt, "") },
        .{ .name = "filename", .value = node_shared.text_value(rt, "") },
        .{ .name = "compact", .value = value_module.false_value },
        .{ .name = "excludeNetwork", .value = value_module.false_value },
        .{ .name = "signal", .value = node_shared.text_value(rt, "SIGUSR2") },
        .{ .name = "reportOnFatalError", .value = value_module.false_value },
        .{ .name = "reportOnSignal", .value = value_module.false_value },
        .{ .name = "reportOnUncaughtException", .value = value_module.false_value },
        .{ .name = "excludeEnv", .value = value_module.false_value },
    };
    for (defaults) |setting| {
        node_shared.define_data(rt, settings, setting.name, setting.value, attribute.default_data);
    }
    node_shared.state_set(rt, state, "reportSequence", value_module.from_number(0));
    const report = object.create_plain_object(rt);
    const write_report = node_shared.make_plain_function(rt, report_write, "writeReport", 2, state);
    node_shared.define_data(rt, report, "writeReport", write_report, attribute.default_data);
    const get_report = node_shared.make_plain_function(rt, report_get, "getReport", 1, state);
    node_shared.define_data(rt, report, "getReport", get_report, attribute.default_data);
    for (defaults) |setting| {
        define_report_setting(rt, state, report, setting.name);
    }
    assert(value_module.is_object(report));
    return report;
}

//
// Defines one report setting accessor, enumerable and configurable, with node's
// "get <name>" and "set <name>" names, holding the setting's name in each
// function's second slot.
//
pub fn define_report_setting(rt: *Runtime, state: Value, report: Value, name: []const u8) void {
    assert(name.len > 0);
    assert(value_module.is_object(report));
    const key = define.key_of(rt, name);
    const getter = define.create_function(
        rt,
        report_setting_getter,
        define.accessor_name(rt, key, "get "),
        0,
    );
    define.slots_of(getter)[0] = state;
    define.slots_of(getter)[1] = node_shared.text_value(rt, name);
    const setter = define.create_function(
        rt,
        report_setting_setter,
        define.accessor_name(rt, key, "set "),
        1,
    );
    define.slots_of(setter)[0] = state;
    define.slots_of(setter)[1] = node_shared.text_value(rt, name);
    const attributes = attribute.enumerable | attribute.configurable;
    object.define_accessor_with_attributes(rt, report, key, getter, setter, attributes);
    assert(value_module.is_object(report));
}

//
// Returns the report setting name an accessor holds in its second slot, as text
// the caller does not own, from the names make_report defines.
//
pub fn report_setting_name(rt: *Runtime, call: *const NativeCall) []const u8 {
    const name_value = define.slots_of(call.callee)[1];
    assert(value_module.is_string(name_value));
    const names = [_][]const u8{
        "directory",   "filename",    "compact",     "excludeNetwork", "signal",
        "reportOnFatalError", "reportOnSignal", "reportOnUncaughtException", "excludeEnv",
    };
    for (names) |name| {
        if (string.equals_latin1(rt, name_value, name)) {
            return name;
        }
    }
    assert(false);
    return "directory";
}

//
// A report setting getter: the value held in the shared state's settings.
//
pub fn report_setting_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const settings = try node_shared.state_get(rt, state, "reportSettings");
    const value = try node_shared.property(rt, settings, report_setting_name(rt, call));
    assert(value != value_module.empty_value);
    return value;
}

//
// A report setting setter: stores the value, converting a directory or filename
// to a string and validating the signal name as node does, which throws
// ERR_UNKNOWN_SIGNAL for a name this system does not define.
//
pub fn report_setting_setter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const settings = try node_shared.state_get(rt, state, "reportSettings");
    const name = report_setting_name(rt, call);
    var value = argument(call, 0);
    if (std.mem.eql(u8, name, "signal")) {
        _ = try signal_argument(rt, value);
        if (!value_module.is_string(value)) {
            value = try node_shared.to_string_value(rt, value);
        }
    }
    if (std.mem.eql(u8, name, "directory") or std.mem.eql(u8, name, "filename")) {
        value = try node_shared.to_string_value(rt, value);
    }
    try node_shared.set_property(rt, settings, name, value);
    assert(value != value_module.empty_value);
    return undefined_value;
}

//
// report.writeReport(file, err): a translation of node's lib/internal/process/report.js
// writeReport, with what its internalBinding('report').writeReport does in
// src/node_report.cc's TriggerNodeReport and WriteNodeReport done natively. An object as
// the first argument is the error; a file is validated with validateString and
// getValidatedPath. The error is validated as an object (node makes an ERR_SYNTHETIC
// when there is none, for the report's stack, which jsn's report leaves empty). The file
// name is the one given, else report.filename, else node's DiagnosticFilename,
// report.<date>.<time>.<pid>.0.<sequence>.json. "stdout" and "stderr" write the report to
// that stream; any other name is a file in report.directory, or the current directory
// when it is empty. Returns the name, or "" when the file cannot be opened, as node does.
// The permission model's check is left out: jsn has no permission model.
//
pub fn report_write(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    var file = argument(call, 0);
    var err = argument(call, 1);
    // typeof file === 'object' && file !== null: an object that is not a function.
    if (value_module.is_object(file) and !object.is_callable(file)) {
        err = file;
        file = undefined_value;
    } else if (file != undefined_value) {
        try validate_string(rt, state, file, "file");
    }
    const gpa = runtime_state.system_allocator(rt);
    var name: std.ArrayList(u8) = .empty;
    defer name.deinit(gpa);
    if (file != undefined_value) {
        try validated_path_bytes(rt, state, file, &name);
    }
    if (err != undefined_value) {
        // validateObject: typeof must be 'object' (not a function), and not null or an array.
        if (!value_module.is_object(err) or object.is_callable(err) or try is_array_value(rt, err)) {
            const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE");
            const label = node_shared.text_value(rt, "err");
            const kind = node_shared.text_value(rt, "Object");
            return node_shared.throw_node_error(rt, constructor, &.{ label, kind, err });
        }
    }
    const settings = try node_shared.state_get(rt, state, "reportSettings");
    if (name.items.len == 0) {
        const configured = try node_shared.property(rt, settings, "filename");
        if (value_module.is_string(configured) and string.length_of(configured) > 0) {
            var bytes = try text_bytes(rt, configured);
            defer bytes.deinit(gpa);
            name.appendSlice(gpa, bytes.items) catch return throw_out_of_memory(rt);
        } else {
            try diagnostic_filename(rt, state, &name);
        }
    }
    const filename = node_url.value_of_utf8(rt, name.items);
    const report = try build_report(rt, state, call, "API", filename);
    const compact = conversions.to_boolean(try node_shared.property(rt, settings, "compact"));
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(gpa);
    var writer: ReportWriter = .{ .rt = rt, .out = &text, .compact = compact };
    try writer.json_start();
    try writer.members(report);
    try writer.json_objectend();
    const is_stdout = std.mem.eql(u8, name.items, "stdout");
    const is_stderr = std.mem.eql(u8, name.items, "stderr");
    if (is_stdout or is_stderr) {
        const stream: platform_module.Stream = if (is_stdout) .standard_output else .standard_error;
        _ = platform_module.write_bytes(&rt.platform, stream, text.items);
    } else {
        const directory_value = try node_shared.property(rt, settings, "directory");
        var directory = try text_bytes(rt, directory_value);
        defer directory.deinit(gpa);
        var pathname: std.ArrayList(u8) = .empty;
        defer pathname.deinit(gpa);
        if (directory.items.len > 0) {
            pathname.appendSlice(gpa, directory.items) catch return throw_out_of_memory(rt);
            const separator: u8 = if (rt.platform.os == .windows) '\\' else '/';
            pathname.append(gpa, separator) catch return throw_out_of_memory(rt);
        }
        pathname.appendSlice(gpa, name.items) catch return throw_out_of_memory(rt);
        const code = write_whole_file(rt, pathname.items, text.items);
        if (code != 0) {
            var message: std.ArrayList(u8) = .empty;
            defer message.deinit(gpa);
            var errno_value: i32 = code;
            if (rt.platform.os == .windows) {
                _ = node_fs.windows_error_name(code, &errno_value);
            }
            message.print(gpa, "\nFailed to open Node.js report file: {s}", .{name.items}) catch
                return throw_out_of_memory(rt);
            if (directory.items.len > 0) {
                message.print(gpa, " directory: {s}", .{directory.items}) catch
                    return throw_out_of_memory(rt);
            }
            message.print(gpa, " (errno: {d})\n", .{errno_value}) catch return throw_out_of_memory(rt);
            _ = platform_module.write_bytes(&rt.platform, .standard_error, message.items);
            return node_shared.text_value(rt, "");
        }
        var notice: std.ArrayList(u8) = .empty;
        defer notice.deinit(gpa);
        notice.print(gpa, "\nWriting Node.js report to file: {s}", .{name.items}) catch
            return throw_out_of_memory(rt);
        _ = platform_module.write_bytes(&rt.platform, .standard_error, notice.items);
    }
    if (!is_stderr) {
        _ = platform_module.write_bytes(&rt.platform, .standard_error, "\nNode.js report completed\n");
    }
    return filename;
}

//
// Creates or truncates the file at `path` and writes `bytes` to it, as node's report
// opens an std::ofstream. Returns zero, or the platform's error number for the open or a
// write that failed.
//
pub fn write_whole_file(rt: *Runtime, path: []const u8, bytes: []const u8) i32 {
    var fd: i64 = 0;
    const flags = platform_module.file_open_write | platform_module.file_open_create |
        platform_module.file_open_truncate;
    const opened = platform_module.file_open(&rt.platform, path, flags, 0o666, &fd);
    if (opened != 0) {
        return opened;
    }
    var at: usize = 0;
    var result: i32 = 0;
    while (at < bytes.len) {
        var count: u32 = 0;
        const chunk = @min(bytes.len - at, 0x7ffff000);
        const code = platform_module.file_write(&rt.platform, fd, bytes[at .. at + chunk], -1, &count);
        if (code != 0) {
            result = code;
            break;
        }
        at += count;
    }
    _ = platform_module.file_close(&rt.platform, fd);
    return result;
}

//
// Appends node's DiagnosticFilename for a report to `out`, as src/util.cc's
// DiagnosticFilename::MakeFilename makes it: report.YYYYMMDD.HHMMSS.<pid>.<thread
// id>.<sequence>.json, in local time, the thread id 0 for the main thread and the
// sequence counting the process's reports from 001.
//
pub fn diagnostic_filename(rt: *Runtime, state: Value, out: *std.ArrayList(u8)) Thrown!void {
    const sequence_value = try node_shared.state_get(rt, state, "reportSequence");
    const sequence = value_module.to_number_unchecked(sequence_value) + 1;
    node_shared.state_set(rt, state, "reportSequence", value_module.from_number(sequence));
    const now_ms: i64 = @intCast(platform_module.wall_clock_nanoseconds(&rt.platform) / std.time.ns_per_ms);
    const offset = platform_module.local_offset_minutes(&rt.platform, now_ms);
    const local_seconds = @divFloor(now_ms, 1000) + @as(i64, offset) * 60;
    const epoch_seconds: std.time.epoch.EpochSeconds = .{ .secs = @intCast(@max(local_seconds, 0)) };
    const day = epoch_seconds.getEpochDay();
    const year_day = day.calculateYearDay();
    const month_day = year_day.calculateMonthDay();
    const day_seconds = epoch_seconds.getDaySeconds();
    const gpa = runtime_state.system_allocator(rt);
    out.print(gpa, "report.{d:0>4}{d:0>2}{d:0>2}.{d:0>2}{d:0>2}{d:0>2}.{d}.0.{d:0>3}.json", .{
        year_day.year,
        month_day.month.numeric(),
        @as(u32, month_day.day_index) + 1,
        day_seconds.getHoursIntoDay(),
        day_seconds.getMinutesIntoHour(),
        day_seconds.getSecondsIntoMinute(),
        platform_module.process_id(&rt.platform),
        @as(u64, @intFromFloat(sequence)),
    }) catch return throw_out_of_memory(rt);
}

//
// Writes a report object as JSON, a translation of node's JSONWriter in
// src/json_utils.h, which node's report writes through: two spaces of indent per level
// and a line per member unless compact, empty arrays and objects opened and closed on
// lines of their own, strings escaped as EscapeJsonChars does, and the top-level object
// starting on a new line and ending with one. A number is written as C++'s ostream
// writes it: an integer's digits, or a fraction with six significant digits.
//
pub const ReportWriter = struct {
    //
    // The runtime the report's values belong to.
    //
    rt: *Runtime,

    //
    // The JSON text so far.
    //
    out: *std.ArrayList(u8),

    //
    // Whether report.compact is set: no new lines, indent or spaces.
    //
    compact: bool,

    //
    // The indent of the current level, in spaces.
    //
    indent: u32 = 0,

    //
    // Whether a value was just written, so the next member needs a comma first
    // (JSONWriter's kAfterValue).
    //
    after_value: bool = false,

    fn put(writer: *ReportWriter, bytes: []const u8) Thrown!void {
        const gpa = runtime_state.system_allocator(writer.rt);
        writer.out.appendSlice(gpa, bytes) catch return throw_out_of_memory(writer.rt);
    }

    fn advance(writer: *ReportWriter) Thrown!void {
        if (writer.compact) return;
        var index: u32 = 0;
        while (index < writer.indent) : (index += 1) {
            try writer.put(" ");
        }
    }

    fn new_line(writer: *ReportWriter) Thrown!void {
        if (writer.compact) return;
        try writer.put("\n");
    }

    fn comma(writer: *ReportWriter) Thrown!void {
        if (writer.after_value) try writer.put(",");
    }

    //
    // JSONWriter::json_start: an object as an array element, or the report itself.
    //
    pub fn json_start(writer: *ReportWriter) Thrown!void {
        try writer.comma();
        try writer.new_line();
        try writer.advance();
        try writer.put("{");
        writer.indent += 2;
        writer.after_value = false;
    }

    //
    // JSONWriter::json_end.
    //
    pub fn json_end(writer: *ReportWriter) Thrown!void {
        try writer.new_line();
        writer.indent -= 2;
        try writer.advance();
        try writer.put("}");
        writer.after_value = true;
    }

    //
    // JSONWriter::json_objectend, which ends the line after the top-level object.
    //
    pub fn json_objectend(writer: *ReportWriter) Thrown!void {
        try writer.new_line();
        writer.indent -= 2;
        try writer.advance();
        try writer.put("}");
        if (writer.indent == 0) try writer.put("\n");
        writer.after_value = true;
    }

    fn json_arrayend(writer: *ReportWriter) Thrown!void {
        try writer.new_line();
        writer.indent -= 2;
        try writer.advance();
        try writer.put("]");
        writer.after_value = true;
    }

    fn key_start(writer: *ReportWriter, key: Value, open: []const u8) Thrown!void {
        try writer.comma();
        try writer.new_line();
        try writer.advance();
        try writer.write_string(key);
        try writer.put(":");
        if (!writer.compact) try writer.put(" ");
        if (open.len > 0) {
            try writer.put(open);
            writer.indent += 2;
            writer.after_value = false;
        }
    }

    //
    // Writes every own enumerable member of `holder`, in order, as a key and value.
    //
    pub fn members(writer: *ReportWriter, holder: Value) Thrown!void {
        const keys = try node_errors.call_global_method(writer.rt, "Object", "keys", &.{holder});
        const count = try node_shared.array_length(writer.rt, keys);
        var index: u64 = 0;
        while (index < count) : (index += 1) {
            const key = try node_shared.array_at(writer.rt, keys, index);
            const value = try object.get_property(writer.rt, holder, key);
            if (value_module.is_object(value)) {
                if (try is_array_value(writer.rt, value)) {
                    try writer.key_start(key, "[");
                    try writer.elements(value);
                    try writer.json_arrayend();
                } else {
                    try writer.key_start(key, "{");
                    try writer.members(value);
                    try writer.json_objectend();
                }
            } else {
                try writer.key_start(key, "");
                try writer.write_value(value);
                writer.after_value = true;
            }
        }
    }

    fn elements(writer: *ReportWriter, list: Value) Thrown!void {
        const count = try node_shared.array_length(writer.rt, list);
        var index: u64 = 0;
        while (index < count) : (index += 1) {
            const value = try node_shared.array_at(writer.rt, list, index);
            if (value_module.is_object(value) and !(try is_array_value(writer.rt, value))) {
                try writer.json_start();
                try writer.members(value);
                try writer.json_end();
            } else {
                try writer.comma();
                try writer.new_line();
                try writer.advance();
                try writer.write_value(value);
                writer.after_value = true;
            }
        }
    }

    fn write_value(writer: *ReportWriter, value: Value) Thrown!void {
        if (value_module.is_string(value)) {
            return writer.write_string(value);
        }
        if (value_module.is_boolean(value)) {
            return writer.put(if (value == value_module.true_value) "true" else "false");
        }
        if (value_module.is_number(value)) {
            var buffer: [64]u8 = undefined;
            return writer.put(format_report_number(value_module.to_number_unchecked(value), &buffer));
        }
        return writer.put("null");
    }

    fn write_string(writer: *ReportWriter, value: Value) Thrown!void {
        const gpa = runtime_state.system_allocator(writer.rt);
        var bytes = try text_bytes(writer.rt, value);
        defer bytes.deinit(gpa);
        try writer.put("\"");
        for (bytes.items) |byte| {
            switch (byte) {
                '\\' => try writer.put("\\\\"),
                '"' => try writer.put("\\\""),
                0x08 => try writer.put("\\b"),
                0x09 => try writer.put("\\t"),
                0x0a => try writer.put("\\n"),
                0x0c => try writer.put("\\f"),
                0x0d => try writer.put("\\r"),
                else => {
                    if (byte < 0x20) {
                        var escape: [6]u8 = undefined;
                        try writer.put(std.fmt.bufPrint(&escape, "\\u{x:0>4}", .{byte}) catch unreachable);
                    } else {
                        try writer.put(&.{byte});
                    }
                },
            }
        }
        try writer.put("\"");
    }
};

//
// Formats a report number as C++'s ostream does with its default flags: an integer's
// digits, or %g with six significant digits for a fraction, trailing zeros dropped.
//
pub fn format_report_number(number: f64, buffer: []u8) []const u8 {
    if (std.math.isNan(number)) return "nan";
    if (std.math.isInf(number)) return if (number < 0) "-inf" else "inf";
    if (number == @trunc(number) and @abs(number) < 1e15) {
        return std.fmt.bufPrint(buffer, "{d}", .{@as(i64, @intFromFloat(number))}) catch unreachable;
    }
    if (number == 0) return "0";
    const exponent: i32 = @intFromFloat(@floor(std.math.log10(@abs(number))));
    if (exponent < -4 or exponent >= 6) {
        const text = std.fmt.bufPrint(buffer, "{e:.5}", .{number}) catch unreachable;
        return trim_exponent_form(text, buffer);
    }
    const decimals: usize = @intCast(5 - exponent);
    const text = std.fmt.bufPrint(buffer, "{d:.[1]}", .{ number, decimals }) catch unreachable;
    var end = text.len;
    if (std.mem.indexOfScalar(u8, text, '.') != null) {
        while (end > 0 and text[end - 1] == '0') end -= 1;
        if (end > 0 and text[end - 1] == '.') end -= 1;
    }
    return text[0..end];
}

//
// Rewrites Zig's exponent form, such as 1.23450e6, as C's %g writes it, 1.2345e+06.
//
fn trim_exponent_form(text: []const u8, buffer: []u8) []const u8 {
    const at = std.mem.indexOfScalar(u8, text, 'e').?;
    var mantissa_end = at;
    while (mantissa_end > 0 and text[mantissa_end - 1] == '0') mantissa_end -= 1;
    if (mantissa_end > 0 and text[mantissa_end - 1] == '.') mantissa_end -= 1;
    var mantissa: [32]u8 = undefined;
    @memcpy(mantissa[0..mantissa_end], text[0..mantissa_end]);
    const exponent = std.fmt.parseInt(i32, text[at + 1 ..], 10) catch 0;
    const sign: u8 = if (exponent < 0) '-' else '+';
    return std.fmt.bufPrint(buffer, "{s}e{c}{d:0>2}", .{ mantissa[0..mantissa_end], sign, @abs(exponent) }) catch unreachable;
}

//
// report.getReport(error): the report object, its fields in node's order: a
// header naming the process, the heap and resource readings jsn has, and the
// environment variables. The stack, library and worker fields are empty, since
// jsn keeps none of them. An error argument is validated as node validates it.
//
pub fn report_get(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const given = argument(call, 0);
    if (given != undefined_value and !value_module.is_object(given)) {
        const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE");
        const name = node_shared.text_value(rt, "err");
        const kind = node_shared.text_value(rt, "object");
        return node_shared.throw_node_error(rt, constructor, &.{ name, kind, given });
    }
    const report = try build_report(rt, state, call, "GetReport", value_module.null_value);
    return node_shared.finish_construct(made, report);
}

//
// Makes the report object getReport gives and writeReport writes, its fields in node's
// order, with the trigger and file name its header names.
//
pub fn build_report(
    rt: *Runtime,
    state: Value,
    call: *const NativeCall,
    trigger_name: []const u8,
    filename: Value,
) Thrown!Value {
    const report = object.create_plain_object(rt);
    const header = try report_header(rt, state, call, trigger_name, filename);
    node_shared.define_data(rt, report, "header", header, attribute.default_data);
    const stack = object.create_plain_object(rt);
    node_shared.define_data(
        rt,
        stack,
        "message",
        node_shared.text_value(rt, ""),
        attribute.default_data,
    );
    node_shared.define_data(rt, stack, "stack", node_shared.make_array(rt), attribute.default_data);
    node_shared.define_data(rt, report, "javascriptStack", stack, attribute.default_data);
    const heap = try report_heap(rt, call);
    node_shared.define_data(rt, report, "javascriptHeap", heap, attribute.default_data);
    node_shared.define_data(
        rt,
        report,
        "nativeStack",
        node_shared.make_array(rt),
        attribute.default_data,
    );
    const usage = try resource_usage_object(rt);
    node_shared.define_data(rt, report, "resourceUsage", usage, attribute.default_data);
    const thread_usage = object.create_plain_object(rt);
    node_shared.define_data(
        rt,
        report,
        "uvthreadResourceUsage",
        thread_usage,
        attribute.default_data,
    );
    node_shared.define_data(rt, report, "libuv", node_shared.make_array(rt),
        attribute.default_data);
    node_shared.define_data(rt, report, "workers", node_shared.make_array(rt),
        attribute.default_data);
    const environment = try report_environment(rt, state);
    const variables_name = "environmentVariables";
    node_shared.define_data(rt, report, variables_name, environment, attribute.default_data);
    // Node's report has no user limits on Windows, which has no resource limits.
    if (rt.platform.os != .windows) {
        const limits = object.create_plain_object(rt);
        node_shared.define_data(rt, report, "userLimits", limits, attribute.default_data);
    }
    node_shared.define_data(
        rt,
        report,
        "sharedObjects",
        node_shared.make_array(rt),
        attribute.default_data,
    );
    assert(value_module.is_object(report));
    return report;
}

//
// Makes the report's header: the version, the event, the trigger (GetReport for a
// getReport call, API for writeReport) and the file name (null for getReport), the process id, the current directory, the command line from
// argv, and the version, processor and platform names.
//
pub fn report_header(
    rt: *Runtime,
    state: Value,
    call: *const NativeCall,
    trigger_name: []const u8,
    filename: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    const header = object.create_plain_object(rt);
    node_shared.define_data(
        rt,
        header,
        "reportVersion",
        value_module.from_number(5),
        attribute.default_data,
    );
    const event = node_shared.text_value(rt, "JavaScript API");
    node_shared.define_data(rt, header, "event", event, attribute.default_data);
    const trigger = node_shared.text_value(rt, trigger_name);
    node_shared.define_data(rt, header, "trigger", trigger, attribute.default_data);
    node_shared.define_data(rt, header, "filename", filename, attribute.default_data);
    const pid = platform_module.process_id(&rt.platform);
    const pid_value = value_module.from_number(@floatFromInt(pid));
    node_shared.define_data(rt, header, "processId", pid_value, attribute.default_data);
    node_shared.define_data(rt, header, "threadId", value_module.from_number(0),
        attribute.default_data);
    var cwd: Value = node_shared.text_value(rt, "");
    if (node_native.cwd(rt, call)) |value| {
        cwd = value;
    } else |_| {
        rt.pending_exception = undefined_value;
    }
    node_shared.define_data(rt, header, "cwd", cwd, attribute.default_data);
    var command_line = node_shared.make_array(rt);
    if (node_shared.state_get(rt, state, "argv")) |argv| {
        if (value_module.is_object(argv)) {
            command_line = try node_shared.array_copy(rt, argv);
        }
    } else |_| {
        rt.pending_exception = undefined_value;
    }
    node_shared.define_data(rt, header, "commandLine", command_line, attribute.default_data);
    const version = node_shared.text_value(rt, "v" ++ node_version);
    node_shared.define_data(rt, header, "nodejsVersion", version, attribute.default_data);
    const arch = node_shared.text_value(rt, node_process.arch_name(builtin.cpu.arch));
    node_shared.define_data(rt, header, "arch", arch, attribute.default_data);
    const platform = node_shared.text_value(rt, node_native.platform_name(rt.platform.os));
    node_shared.define_data(rt, header, "platform", platform, attribute.default_data);
    assert(value_module.is_object(header));
    return header;
}

//
// Makes the report's javascriptHeap field from the memory usage reading: the
// heap's total and used bytes under node's names for them.
//
pub fn report_heap(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const usage = try node_process.memory_usage(rt, call);
    const heap = object.create_plain_object(rt);
    const total = try node_shared.array_at(rt, usage, 1);
    const used = try node_shared.array_at(rt, usage, 2);
    node_shared.define_data(rt, heap, "totalMemory", total, attribute.default_data);
    node_shared.define_data(rt, heap, "usedMemory", used, attribute.default_data);
    assert(value_module.is_object(heap));
    return heap;
}

//
// Makes the report's environmentVariables field: a plain object of the variables
// and their values, or an empty object where the report settings exclude them.
//
pub fn report_environment(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const made = object.create_plain_object(rt);
    const settings = try node_shared.state_get(rt, state, "reportSettings");
    const excluded = try node_shared.property(rt, settings, "excludeEnv");
    if (conversions.to_boolean(excluded)) {
        return made;
    }
    const gpa = runtime_state.system_allocator(rt);
    var pairs = try read_environment_pairs(rt, gpa);
    defer free_environment_pairs(gpa, &pairs);
    for (pairs.items) |pair| {
        const key = object.key_from_bytes(rt, pair.name);
        const value = text_from_platform(rt, pair.value);
        object.define_property_with_attributes(rt, made, key, value, attribute.default_data);
    }
    assert(value_module.is_object(made));
    return made;
}

//
// Makes process.stdin: an EventEmitter with fd 0, readable, isTTY where standard
// input is a terminal, setEncoding, pause, resume, isPaused, read, destroy, pipe
// and unpipe, and 'data', 'readable', 'end', 'close' and 'error' events. It is not
// a node:stream stream, as stdout and stderr are not. Reading blocks in the
// platform layer, so a flowing stdin waits for input inside its read turn and
// timers and other work wait with it, where node's stdin is read by the event
// loop without blocking it; at the end of the input the 'end' and 'close' events
// follow the last chunk, as node's do.
//
pub fn make_stdin(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const event_emitter = try node_shared.state_get(rt, state, "EventEmitter");
    const prototype = try node_shared.property(rt, event_emitter, "prototype");
    const stream = object.create_object(rt, prototype);
    _ = try function.call(rt, event_emitter, stream, &.{});
    const held = object.create_plain_object(rt);
    node_shared.define_data(rt, held, "stream", stream, attribute.default_data);
    node_shared.define_data(rt, held, "fd", value_module.from_number(0), attribute.default_data);
    node_shared.define_data(rt, held, "encoding", value_module.null_value, attribute.default_data);
    node_shared.define_data(rt, held, "flowing", value_module.null_value, attribute.default_data);
    node_shared.define_data(rt, held, "ended", value_module.false_value, attribute.default_data);
    node_shared.define_data(rt, held, "destroyed", value_module.false_value,
        attribute.default_data);
    node_shared.define_data(rt, held, "reading", value_module.false_value, attribute.default_data);
    node_shared.define_data(rt, held, "buffered", value_module.null_value, attribute.default_data);
    try node_shared.set_property(rt, stream, "fd", value_module.from_number(0));
    try node_shared.set_property(rt, stream, "readable", value_module.true_value);
    try node_shared.set_property(rt, stream, "readableFlowing", value_module.null_value);
    try node_shared.set_property(rt, stream, "readableEnded", value_module.false_value);
    try node_shared.set_property(rt, stream, "destroyed", value_module.false_value);
    if (platform_module.stream_is_tty(&rt.platform, .standard_input)) {
        try node_shared.set_property(rt, stream, "isTTY", value_module.true_value);
    }
    const methods = [_]struct { name: []const u8, body: define.NativeBody, length: u32 }{
        .{ .name = "setEncoding", .body = stdin_set_encoding, .length = 1 },
        .{ .name = "pause", .body = stdin_pause, .length = 0 },
        .{ .name = "resume", .body = stdin_resume, .length = 0 },
        .{ .name = "isPaused", .body = stdin_is_paused, .length = 0 },
        .{ .name = "read", .body = stdin_read, .length = 1 },
        .{ .name = "destroy", .body = stdin_destroy, .length = 2 },
        .{ .name = "pipe", .body = stdin_pipe, .length = 2 },
        .{ .name = "unpipe", .body = stdin_unpipe, .length = 1 },
        .{ .name = "on", .body = stdin_on, .length = 2 },
        .{ .name = "addListener", .body = stdin_on, .length = 2 },
        .{ .name = "once", .body = stdin_once, .length = 2 },
        .{ .name = "prependListener", .body = stdin_prepend, .length = 2 },
        .{ .name = "prependOnceListener", .body = stdin_prepend_once, .length = 2 },
    };
    inline for (methods) |method| {
        const made = make_stream_function(rt, method.body, method.name, method.length, state, held);
        try node_shared.set_property(rt, stream, method.name, made);
    }
    assert(value_module.is_object(stream));
    return stream;
}

//
// Returns whether stdin's held state flag `name` is set.
//
pub fn stdin_flag(rt: *Runtime, held: Value, name: []const u8) Thrown!bool {
    assert(name.len > 0);
    const value = try node_shared.property(rt, held, name);
    assert(value == value_module.true_value or value == value_module.false_value);
    return conversions.to_boolean(value);
}

//
// Sets stdin's flowing state in its held state and on the stream itself, where
// readableFlowing gives it: true flowing, false paused and null neither yet.
//
pub fn stdin_set_flowing(rt: *Runtime, held: Value, flowing: Value) Thrown!void {
    assert(value_module.is_object(held));
    try node_shared.set_property(rt, held, "flowing", flowing);
    const stream = try node_shared.property(rt, held, "stream");
    try node_shared.set_property(rt, stream, "readableFlowing", flowing);
    assert(flowing != value_module.empty_value);
}

//
// on(event, listener) and addListener on stdin: registers the listener through
// EventEmitter, then a 'data' listener starts the flow and a 'readable' listener
// starts a read turn, as node's stream does, unless stdin is paused or ended.
//
pub fn stdin_on(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return stdin_add_listener(rt, call, "on");
}

//
// once(event, listener) on stdin, as stdin_on does for on.
//
pub fn stdin_once(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return stdin_add_listener(rt, call, "once");
}

//
// prependListener(event, listener) on stdin, as stdin_on does for on.
//
pub fn stdin_prepend(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return stdin_add_listener(rt, call, "prependListener");
}

//
// prependOnceListener(event, listener) on stdin, as stdin_on does for on.
//
pub fn stdin_prepend_once(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return stdin_add_listener(rt, call, "prependOnceListener");
}

//
// Registers a listener on stdin through the EventEmitter method `name` and
// starts reading where the event calls for it, giving stdin back as node's
// listener methods do.
//
pub fn stdin_add_listener(
    rt: *Runtime,
    call: *const NativeCall,
    name: []const u8,
) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const held = stream_state_of(call);
    const stream = try node_shared.property(rt, held, "stream");
    _ = try call_event_emitter_method(rt, state, stream, name, call.arguments);
    const event = argument(call, 0);
    if (value_module.is_string(event)) {
        if (string.equals_latin1(rt, event, "data")) {
            const flowing = try node_shared.property(rt, held, "flowing");
            if (flowing != value_module.false_value) {
                try stdin_start_flowing(rt, state, held);
            }
        }
        if (string.equals_latin1(rt, event, "readable")) {
            try stdin_schedule_read(rt, state, held);
        }
    }
    assert(value_module.is_object(stream));
    return node_shared.finish_construct(made, stream);
}

//
// Starts stdin flowing where it is not ended or destroyed: readableFlowing
// becomes true, a 'resume' event is emitted on the change, and a read turn is
// scheduled on the next immediate, as node's resume does in its own turn order.
//
pub fn stdin_start_flowing(rt: *Runtime, state: Value, held: Value) Thrown!void {
    assert(value_module.is_object(held));
    if (try stdin_flag(rt, held, "ended")) {
        return;
    }
    if (try stdin_flag(rt, held, "destroyed")) {
        return;
    }
    const flowing = try node_shared.property(rt, held, "flowing");
    try stdin_set_flowing(rt, held, value_module.true_value);
    if (flowing != value_module.true_value) {
        const stream = try node_shared.property(rt, held, "stream");
        _ = try call_event_emitter_method(
            rt,
            state,
            stream,
            "emit",
            &.{node_shared.text_value(rt, "resume")},
        );
    }
    try stdin_schedule_read(rt, state, held);
}

//
// Schedules one stdin read turn on the next immediate, where no turn is already
// scheduled and stdin is not ended or destroyed. The turn blocks reading, so it
// runs after the work already queued, as node's flowing read does.
//
pub fn stdin_schedule_read(rt: *Runtime, state: Value, held: Value) Thrown!void {
    assert(value_module.is_object(held));
    if (try stdin_flag(rt, held, "reading")) {
        return;
    }
    if (try stdin_flag(rt, held, "ended")) {
        return;
    }
    if (try stdin_flag(rt, held, "destroyed")) {
        return;
    }
    try node_shared.set_property(rt, held, "reading", value_module.true_value);
    const turn = make_stream_function(rt, stdin_read_turn, "readStdin", 0, state, held);
    const set_immediate = try node_shared.read_global(rt, "setImmediate");
    _ = try function.call(rt, set_immediate, undefined_value, &.{turn});
    assert(object.is_callable(turn));
}

//
// One stdin read turn: reads one chunk, blocking until input or its end, and
// gives it to the 'data' listeners where stdin is flowing, or holds it and
// emits 'readable' where it is not. At the end of the input stdin finishes,
// with 'end' and 'close'; a failed read emits 'error' and finishes. A flowing
// stdin schedules the next turn, so chunks keep coming until pause, destroy or
// the end.
//
pub fn stdin_read_turn(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const held = stream_state_of(call);
    try node_shared.set_property(rt, held, "reading", value_module.false_value);
    if (try stdin_flag(rt, held, "destroyed")) {
        return node_shared.finish_construct(made, undefined_value);
    }
    if (try stdin_flag(rt, held, "ended")) {
        return node_shared.finish_construct(made, undefined_value);
    }
    const chunk = stdin_read_chunk(rt, held) catch {
        const failure = rt.pending_exception;
        rt.pending_exception = undefined_value;
        const stream = try node_shared.property(rt, held, "stream");
        const listeners = try call_event_emitter_method(
            rt,
            state,
            stream,
            "listenerCount",
            &.{node_shared.text_value(rt, "error")},
        );
        if (value_module.to_number_unchecked(listeners) == 0) {
            return runtime_state.throw_value(rt, failure);
        }
        _ = try call_event_emitter_method(
            rt,
            state,
            stream,
            "emit",
            &.{ node_shared.text_value(rt, "error"), failure },
        );
        try stdin_finish(rt, state, held);
        return node_shared.finish_construct(made, undefined_value);
    };
    if (chunk == value_module.null_value) {
        try stdin_finish(rt, state, held);
        return node_shared.finish_construct(made, undefined_value);
    }
    const flowing = try node_shared.property(rt, held, "flowing");
    const stream = try node_shared.property(rt, held, "stream");
    if (flowing == value_module.true_value) {
        _ = try call_event_emitter_method(
            rt,
            state,
            stream,
            "emit",
            &.{ node_shared.text_value(rt, "data"), chunk },
        );
        const still_flowing = try node_shared.property(rt, held, "flowing");
        if (still_flowing == value_module.true_value) {
            try stdin_schedule_read(rt, state, held);
        }
    } else {
        try node_shared.set_property(rt, held, "buffered", chunk);
        _ = try call_event_emitter_method(
            rt,
            state,
            stream,
            "emit",
            &.{node_shared.text_value(rt, "readable")},
        );
    }
    assert(value_module.is_object(stream));
    return node_shared.finish_construct(made, undefined_value);
}

//
// Reads one chunk from standard input through the platform layer, blocking, and
// gives it in stdin's encoding, or null at the end of the input. A failed read
// throws node's read error, which the read turn's caller lets end the program
// where no 'error' listener takes it, as an uncaught error there does in node.
//
pub fn stdin_read_chunk(rt: *Runtime, held: Value) Thrown!Value {
    assert(value_module.is_object(held));
    const gpa = runtime_state.system_allocator(rt);
    const buffer = gpa.alloc(u8, 65536) catch {
        return throw_out_of_memory(rt);
    };
    defer gpa.free(buffer);
    const count = platform_module.read_standard_input(&rt.platform, buffer);
    if (count == 0) {
        return value_module.null_value;
    }
    if (count < 0) {
        const code: i32 = @intCast(count);
        const name = error_name_of(rt, code);
        const description = node_process.error_description(name);
        var message_buffer: [256]u8 = undefined;
        const message = std.fmt.bufPrint(
            &message_buffer,
            "{s}: {s}, read",
            .{ name, description },
        ) catch unreachable;
        return throw_system_error(rt, code, "read", message);
    }
    assert(count > 0);
    const bytes = buffer[0..@intCast(count)];
    return stdin_chunk_value(rt, held, bytes);
}

//
// Gives a chunk of bytes in stdin's encoding: a Buffer where no encoding is set,
// as node's data chunks are, and a string in the encoding where one is.
//
pub fn stdin_chunk_value(rt: *Runtime, held: Value, bytes: []const u8) Thrown!Value {
    assert(bytes.len > 0);
    const encoding = try node_shared.property(rt, held, "encoding");
    if (encoding == value_module.null_value) {
        return bytes_value(rt, bytes);
    }
    assert(value_module.is_string(encoding));
    var name_buffer: [32]u8 = undefined;
    const name = try text_into_buffer(rt, encoding, &name_buffer) orelse {
        return bytes_value(rt, bytes);
    };
    if (std.ascii.eqlIgnoreCase(name, "utf8") or std.ascii.eqlIgnoreCase(name, "utf-8")) {
        return text_from_platform(rt, bytes);
    }
    if (std.ascii.eqlIgnoreCase(name, "hex")) {
        return encoded_text_value(rt, bytes, .hex);
    }
    if (std.ascii.eqlIgnoreCase(name, "base64")) {
        return encoded_text_value(rt, bytes, .base64);
    }
    if (std.ascii.eqlIgnoreCase(name, "base64url")) {
        return encoded_text_value(rt, bytes, .base64url);
    }
    if (std.ascii.eqlIgnoreCase(name, "utf16le") or std.ascii.eqlIgnoreCase(name, "utf-16le")) {
        return utf16_text_value(rt, bytes);
    }
    if (std.ascii.eqlIgnoreCase(name, "ucs2") or std.ascii.eqlIgnoreCase(name, "ucs-2")) {
        return utf16_text_value(rt, bytes);
    }
    if (std.ascii.eqlIgnoreCase(name, "ascii")) {
        return ascii_text_value(rt, bytes);
    }
    assert(name.len > 0);
    return string.string_from_latin1(rt, bytes);
}

//
// Which text encoding a chunk is written in, for encoded_text_value.
//
pub const ChunkEncoding = enum {
    hex,
    base64,
    base64url,
};

//
// Gives bytes as hex or base64 text, as a chunk in either encoding is given.
//
pub fn encoded_text_value(rt: *Runtime, bytes: []const u8, encoding: ChunkEncoding) Thrown!Value {
    assert(bytes.len > 0);
    const gpa = runtime_state.system_allocator(rt);
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(gpa);
    switch (encoding) {
        .hex => {
            node_process.append_hex(&text, gpa, bytes) catch {
                return throw_out_of_memory(rt);
            };
        },
        .base64 => {
            node_process.append_base64(&text, gpa, bytes, false) catch {
                return throw_out_of_memory(rt);
            };
        },
        .base64url => {
            node_process.append_base64(&text, gpa, bytes, true) catch {
                return throw_out_of_memory(rt);
            };
        },
    }
    assert(text.items.len > 0);
    return string.string_from_latin1(rt, text.items);
}

//
// Gives bytes as UTF-16LE text, a trailing odd byte left out, as a chunk in the
// utf16le encoding is given. A character split between chunks is not held over,
// where node's decoder holds it.
//
pub fn utf16_text_value(rt: *Runtime, bytes: []const u8) Thrown!Value {
    assert(bytes.len > 0);
    const gpa = runtime_state.system_allocator(rt);
    const units = gpa.alloc(u16, bytes.len / 2) catch {
        return throw_out_of_memory(rt);
    };
    defer gpa.free(units);
    for (units, 0..) |*unit, index| {
        unit.* = @as(u16, bytes[index * 2]) | (@as(u16, bytes[index * 2 + 1]) << 8);
    }
    assert(units.len == bytes.len / 2);
    return string.string_from_utf16(rt, units);
}

//
// Gives bytes as ASCII text, each byte's high bit cleared, as a chunk in the
// ascii encoding is given.
//
pub fn ascii_text_value(rt: *Runtime, bytes: []const u8) Thrown!Value {
    assert(bytes.len > 0);
    const gpa = runtime_state.system_allocator(rt);
    const masked = gpa.alloc(u8, bytes.len) catch {
        return throw_out_of_memory(rt);
    };
    defer gpa.free(masked);
    for (bytes, 0..) |byte, index| {
        masked[index] = byte & 0x7f;
    }
    assert(masked.len == bytes.len);
    return string.string_from_latin1(rt, masked);
}

//
// Gives bytes as a Buffer, through Buffer.from where Buffer is loaded, and as a
// Uint8Array where it is not, since a program that never names Buffer does not
// hold the buffer module.
//
pub fn bytes_value(rt: *Runtime, bytes: []const u8) Thrown!Value {
    assert(bytes.len > 0);
    const numbers = node_shared.make_array(rt);
    for (bytes) |byte| {
        _ = try node_shared.array_push(rt, numbers, value_module.from_number(@floatFromInt(byte)));
    }
    const buffer = node_shared.read_global(rt, "Buffer") catch blk: {
        rt.pending_exception = undefined_value;
        break :blk undefined_value;
    };
    if (object.is_callable(buffer)) {
        return node_shared.call_method(rt, buffer, "from", &.{numbers});
    }
    const uint8_array = try node_shared.read_global(rt, "Uint8Array");
    const made = try node_shared.call_method(rt, uint8_array, "from", &.{numbers});
    assert(value_module.is_object(made));
    return made;
}

//
// Finishes stdin at the end of its input: readable becomes false, readableEnded
// true, and 'end' then 'close' are emitted, as node's are.
//
pub fn stdin_finish(rt: *Runtime, state: Value, held: Value) Thrown!void {
    assert(value_module.is_object(held));
    if (try stdin_flag(rt, held, "ended")) {
        return;
    }
    try node_shared.set_property(rt, held, "ended", value_module.true_value);
    const stream = try node_shared.property(rt, held, "stream");
    try node_shared.set_property(rt, stream, "readable", value_module.false_value);
    try node_shared.set_property(rt, stream, "readableEnded", value_module.true_value);
    _ = try call_event_emitter_method(
        rt,
        state,
        stream,
        "emit",
        &.{node_shared.text_value(rt, "end")},
    );
    _ = try call_event_emitter_method(
        rt,
        state,
        stream,
        "emit",
        &.{node_shared.text_value(rt, "close")},
    );
    assert(value_module.is_object(stream));
}

//
// setEncoding(encoding): sets the encoding data chunks are given in, validated
// as node validates it, and gives stdin back.
//
pub fn stdin_set_encoding(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const held = stream_state_of(call);
    const encoding = argument(call, 0);
    var valid = value_module.is_string(encoding);
    if (valid) {
        var buffer: [32]u8 = undefined;
        if (try text_into_buffer(rt, encoding, &buffer)) |name| {
            valid = node_process.is_encoding_name(name);
        } else {
            valid = false;
        }
    }
    if (!valid) {
        const constructor = try node_shared.state_get(rt, state, "ERR_UNKNOWN_ENCODING");
        return node_shared.throw_node_error(rt, constructor, &.{encoding});
    }
    try node_shared.set_property(rt, held, "encoding", encoding);
    const stream = try node_shared.property(rt, held, "stream");
    assert(value_module.is_object(stream));
    return node_shared.finish_construct(made, stream);
}

//
// pause(): stops the flow, readableFlowing becoming false with a 'pause' event
// on the change, and gives stdin back. A read already waiting for input still
// gives its chunk when input comes, since the platform layer's read cannot be
// called off.
//
pub fn stdin_pause(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const held = stream_state_of(call);
    const flowing = try node_shared.property(rt, held, "flowing");
    try stdin_set_flowing(rt, held, value_module.false_value);
    const stream = try node_shared.property(rt, held, "stream");
    if (flowing == value_module.true_value) {
        _ = try call_event_emitter_method(
            rt,
            state,
            stream,
            "emit",
            &.{node_shared.text_value(rt, "pause")},
        );
    }
    assert(value_module.is_object(stream));
    return node_shared.finish_construct(made, stream);
}

//
// resume(): starts the flow and gives stdin back, as node's does.
//
pub fn stdin_resume(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const held = stream_state_of(call);
    try stdin_start_flowing(rt, state, held);
    const stream = try node_shared.property(rt, held, "stream");
    assert(value_module.is_object(stream));
    return node_shared.finish_construct(made, stream);
}

//
// isPaused(): whether stdin is paused, readableFlowing being false.
//
pub fn stdin_is_paused(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const held = stream_state_of(call);
    const flowing = try node_shared.property(rt, held, "flowing");
    const paused = value_module.from_boolean(flowing == value_module.false_value);
    assert(paused == value_module.true_value or paused == value_module.false_value);
    return node_shared.finish_construct(made, paused);
}

//
// read(size): gives the chunk a 'readable' turn held, or reads one chunk now,
// blocking, and gives it, or null at the end of the input, where stdin finishes
// with 'end' and 'close'. The size is left out of account: a chunk is given
// whole, where node's read gives at most size bytes.
//
pub fn stdin_read(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const held = stream_state_of(call);
    const buffered = try node_shared.property(rt, held, "buffered");
    if (buffered != value_module.null_value) {
        try node_shared.set_property(rt, held, "buffered", value_module.null_value);
        try stdin_schedule_read(rt, state, held);
        return node_shared.finish_construct(made, buffered);
    }
    if (try stdin_flag(rt, held, "ended")) {
        return node_shared.finish_construct(made, value_module.null_value);
    }
    if (try stdin_flag(rt, held, "destroyed")) {
        return node_shared.finish_construct(made, value_module.null_value);
    }
    const chunk = try stdin_read_chunk(rt, held);
    if (chunk == value_module.null_value) {
        try stdin_finish(rt, state, held);
        return node_shared.finish_construct(made, value_module.null_value);
    }
    assert(chunk != value_module.empty_value);
    return node_shared.finish_construct(made, chunk);
}

//
// destroy(error): ends stdin at once, destroyed becoming true and readable
// false, emits 'error' where an error is given and then 'close', and gives
// stdin back, as node's stream destroy does.
//
pub fn stdin_destroy(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const held = stream_state_of(call);
    const stream = try node_shared.property(rt, held, "stream");
    const already = try stdin_flag(rt, held, "destroyed");
    try node_shared.set_property(rt, held, "destroyed", value_module.true_value);
    try node_shared.set_property(rt, stream, "destroyed", value_module.true_value);
    try node_shared.set_property(rt, stream, "readable", value_module.false_value);
    if (!already) {
        const given = argument(call, 0);
        if (given != undefined_value and given != value_module.null_value) {
            _ = try call_event_emitter_method(
                rt,
                state,
                stream,
                "emit",
                &.{ node_shared.text_value(rt, "error"), given },
            );
        }
        _ = try call_event_emitter_method(
            rt,
            state,
            stream,
            "emit",
            &.{node_shared.text_value(rt, "close")},
        );
    }
    assert(value_module.is_object(stream));
    return node_shared.finish_construct(made, stream);
}

//
// pipe(destination): writes each chunk to the destination and ends it at the
// end of the input, giving the destination back, as node's pipe does. The
// destination's backpressure is left out of account.
//
pub fn stdin_pipe(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const held = stream_state_of(call);
    const stream = try node_shared.property(rt, held, "stream");
    const destination = argument(call, 0);
    const on_data = make_stream_function(rt, stdin_pipe_data, "ondata", 1, state, held);
    const held_destination = object.create_plain_object(rt);
    node_shared.define_data(rt, held_destination, "destination", destination,
        attribute.default_data);
    node_shared.define_data(rt, held_destination, "held", held, attribute.default_data);
    define.slots_of(on_data)[1] = held_destination;
    _ = try node_shared.call_method(
        rt, stream, "on",
        &.{ node_shared.text_value(rt, "data"), on_data },
    );
    const on_end = node_shared.make_plain_function(rt, stdin_pipe_end, "onend", 0, state);
    define.slots_of(on_end)[1] = held_destination;
    _ = try node_shared.call_method(
        rt, stream, "on",
        &.{ node_shared.text_value(rt, "end"), on_end },
    );
    assert(destination != value_module.empty_value);
    return node_shared.finish_construct(made, destination);
}

//
// A pipe's data listener: writes the chunk to the destination its second slot
// holds.
//
pub fn stdin_pipe_data(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = define.slots_of(call.callee)[1];
    assert(value_module.is_object(held));
    const destination = try node_shared.property(rt, held, "destination");
    const result = try node_shared.call_method(rt, destination, "write", &.{argument(call, 0)});
    assert(result != value_module.empty_value);
    return undefined_value;
}

//
// A pipe's end listener: ends the destination its second slot holds, where it
// has an end method.
//
pub fn stdin_pipe_end(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = define.slots_of(call.callee)[1];
    assert(value_module.is_object(held));
    const destination = try node_shared.property(rt, held, "destination");
    if (value_module.is_object(destination)) {
        const end = try node_shared.property(rt, destination, "end");
        if (object.is_callable(end)) {
            _ = try function.call(rt, end, destination, &.{});
        }
    }
    assert(value_module.is_object(held));
    return undefined_value;
}

//
// unpipe(destination): pauses stdin, giving it back. Which destination is
// unpiped is left out of account: the pipe's listeners stay, and resume starts
// the flow to them again.
//
pub fn stdin_unpipe(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const held = stream_state_of(call);
    try stdin_set_flowing(rt, held, value_module.false_value);
    const stream = try node_shared.property(rt, held, "stream");
    assert(value_module.is_object(stream));
    return node_shared.finish_construct(made, stream);
}

//
// Makes one standard stream: an EventEmitter with node's write, which takes a string in
// an encoding or a Buffer and calls its callback on the next tick, and end. A write that
// fails passes the error to its callback, and the writes that fail in one turn of the
// program emit one 'error' event after their callbacks; with nothing listening, the
// program ends as node's does. The stream's state sits in a plain object its functions
// hold in their second slot.
//
pub fn make_stream(rt: *Runtime, state: Value, fd: u64) Thrown!Value {
    assert(fd == 1 or fd == 2);
    const event_emitter = try node_shared.state_get(rt, state, "EventEmitter");
    const prototype = try node_shared.property(rt, event_emitter, "prototype");
    const stream = object.create_object(rt, prototype);
    _ = try function.call(rt, event_emitter, stream, &.{});
    const held = object.create_plain_object(rt);
    node_shared.define_data(rt, held, "stream", stream, attribute.default_data);
    const fd_value = value_module.from_number(@floatFromInt(fd));
    node_shared.define_data(rt, held, "fd", fd_value, attribute.default_data);
    node_shared.define_data(rt, held, "failed", value_module.null_value, attribute.default_data);
    node_shared.define_data(
        rt,
        held,
        "errorEmitted",
        value_module.false_value,
        attribute.default_data,
    );
    const failed_handler = make_stream_function(
        rt,
        stream_console_write_failed,
        "consoleWriteFailed",
        0,
        state,
        held,
    );
    const symbol = try node_shared.state_get(rt, state, "kConsoleWriteFailed");
    try object.set_property(rt, stream, symbol, failed_handler);
    try node_shared.set_property(rt, stream, "fd", fd_value);
    try node_shared.set_property(rt, stream, "writable", value_module.true_value);
    var stream_kind = platform_module.Stream.standard_output;
    if (fd == 2) {
        stream_kind = .standard_error;
    }
    if (platform_module.stream_is_tty(&rt.platform, stream_kind)) {
        try node_shared.set_property(rt, stream, "isTTY", value_module.true_value);
    }
    const write = make_stream_function(rt, stream_write, "write", 3, state, held);
    try node_shared.set_property(rt, stream, "write", write);
    const end = make_stream_function(rt, stream_end, "end", 3, state, held);
    try node_shared.set_property(rt, stream, "end", end);
    node_shared.define_data(rt, held, "corked", value_module.from_number(0), attribute.default_data);
    node_shared.define_data(rt, held, "corkedWrites", node_shared.make_array(rt), attribute.default_data);
    const cork = make_stream_function(rt, stream_cork, "cork", 0, state, held);
    try node_shared.set_property(rt, stream, "cork", cork);
    const uncork = make_stream_function(rt, stream_uncork, "uncork", 0, state, held);
    try node_shared.set_property(rt, stream, "uncork", uncork);
    assert(value_module.is_object(stream));
    return stream;
}

//
// Makes one of a stream's functions: a plain function holding the shared state in its
// first slot and the stream's state in its second.
//
pub fn make_stream_function(
    rt: *Runtime,
    comptime body: define.NativeBody,
    name: []const u8,
    length: u32,
    state: Value,
    held: Value,
) Value {
    assert(name.len > 0);
    assert(value_module.is_object(held));
    const made = node_shared.make_plain_function(rt, body, name, length, state);
    define.slots_of(made)[1] = held;
    assert(define.slots_of(made)[1] == held);
    return made;
}

//
// Returns the stream state a stream function was made with, from its second slot.
//
pub fn stream_state_of(call: *const NativeCall) Value {
    assert(value_module.is_object(call.callee));
    const held = define.slots_of(call.callee)[1];
    assert(value_module.is_object(held));
    return held;
}

//
// Makes the error a failed stream write reports: node's ENOSPC write error, with its
// errno, syscall and code assigned as the JavaScript assigned them.
//
pub fn write_error(rt: *Runtime) Thrown!Value {
    const error_constructor = try node_shared.read_global(rt, "Error");
    const message = node_shared.text_value(rt, "ENOSPC: no space left on device, write");
    const made = try function.construct(rt, error_constructor, &.{message}, error_constructor);
    try node_shared.set_property(rt, made, "errno", value_module.from_number(-28));
    const syscall = node_shared.text_value(rt, "write");
    try node_shared.set_property(rt, made, "syscall", syscall);
    try node_shared.set_property(rt, made, "code", node_shared.text_value(rt, "ENOSPC"));
    assert(value_module.is_object(made));
    return made;
}

//
// Records a failed write on a stream, with its callback, and queues the turn that
// reports the failures on the next tick. Writes that fail before the error is emitted,
// also from its callbacks, join the same report.
//
pub fn record_write_failure(
    rt: *Runtime,
    state: Value,
    held: Value,
    callback: Value,
) Thrown!void {
    assert(value_module.is_object(held));
    var failed = try node_shared.property(rt, held, "failed");
    if (failed == value_module.null_value) {
        failed = object.create_plain_object(rt);
        node_shared.define_data(rt, failed, "error", try write_error(rt), attribute.default_data);
        const callbacks = node_shared.make_array(rt);
        node_shared.define_data(rt, failed, "callbacks", callbacks, attribute.default_data);
        try node_shared.set_property(rt, held, "failed", failed);
        const report = make_stream_function(
            rt,
            report_write_failure,
            "reportFailure",
            0,
            state,
            held,
        );
        const process = try node_shared.state_get(rt, state, "process");
        const next_tick = try node_shared.property(rt, process, "nextTick");
        _ = try function.call(rt, next_tick, process, &.{report});
    }
    if (node_shared.is_function_value(rt, callback)) {
        const callbacks = try node_shared.property(rt, failed, "callbacks");
        _ = try node_shared.array_push(rt, callbacks, callback);
    }
}

//
// Reports a stream's failed writes on the next tick: each callback with the error, then
// one 'error' event. With nothing listening for 'error' the program ends with node's
// report and the 'exit' event, as node's does.
//
pub fn report_write_failure(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const held = stream_state_of(call);
    const failed = try node_shared.property(rt, held, "failed");
    const error_value = try node_shared.property(rt, failed, "error");
    const callbacks = try node_shared.property(rt, failed, "callbacks");
    const length = try node_shared.array_length(rt, callbacks);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const callback = try node_shared.array_at(rt, callbacks, index);
        _ = try function.call(rt, callback, undefined_value, &.{error_value});
    }
    try node_shared.set_property(rt, held, "failed", value_module.null_value);
    try node_shared.set_property(rt, held, "errorEmitted", value_module.true_value);
    const stream = try node_shared.property(rt, held, "stream");
    const listeners = try node_shared.call_method(
        rt,
        stream,
        "listenerCount",
        &.{node_shared.text_value(rt, "error")},
    );
    if (value_module.to_number_unchecked(listeners) == 0) {
        _ = try node_process.report_write_error(rt, call);
        const code = try emit_exit_status(rt, state, value_module.from_number(1));
        platform_module.exit_process(
            &rt.platform,
            node_process.exit_status(value_module.to_number_unchecked(code)),
        );
    }
    _ = try node_shared.call_method(
        rt,
        stream,
        "emit",
        &.{ node_shared.text_value(rt, "error"), error_value },
    );
    return node_shared.finish_construct(made, undefined_value);
}

//
// A failed console.log on this stream: node's console listens with a no-op for the first
// error only, then the failure is recorded as a failed write with no callback.
//
pub fn stream_console_write_failed(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const held = stream_state_of(call);
    const stream = try node_shared.property(rt, held, "stream");
    const listeners = try node_shared.call_method(
        rt,
        stream,
        "listenerCount",
        &.{node_shared.text_value(rt, "error")},
    );
    const emitted = try node_shared.property(rt, held, "errorEmitted");
    if (value_module.to_number_unchecked(listeners) == 0 and !conversions.to_boolean(emitted)) {
        const noop = define.create_function(rt, stream_noop, node_shared.text_value(rt, "noop"), 0);
        define.slots_of(noop)[0] = state;
        _ = try node_shared.call_method(
            rt,
            stream,
            "once",
            &.{ node_shared.text_value(rt, "error"), noop },
        );
    }
    try record_write_failure(rt, state, held, undefined_value);
    return node_shared.finish_construct(made, undefined_value);
}

//
// Does nothing and returns undefined: the listener node's console puts on a stream for
// the first failed write only.
//
pub fn stream_noop(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    _ = call;
    return undefined_value;
}


//
// cork(): holds this stream's writes until uncork brings the count back to
// zero, as node's writable cork does.
//
pub fn stream_cork(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const held = stream_state_of(call);
    const corked = try node_shared.property(rt, held, "corked");
    const next = value_module.to_number_unchecked(corked) + 1;
    try node_shared.set_property(rt, held, "corked", value_module.from_number(next));
    assert(next > 0);
    return node_shared.finish_construct(made, undefined_value);
}

//
// uncork(): lowers the cork count and, at zero, writes the held chunks in
// order with their callbacks on the next tick.
//
pub fn stream_uncork(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const held = stream_state_of(call);
    const corked = try node_shared.property(rt, held, "corked");
    const count = value_module.to_number_unchecked(corked);
    if (count > 0) {
        try node_shared.set_property(rt, held, "corked", value_module.from_number(count - 1));
    }
    if (count > 1) {
        return node_shared.finish_construct(made, undefined_value);
    }
    const queue = try node_shared.property(rt, held, "corkedWrites");
    try node_shared.set_property(rt, held, "corkedWrites", node_shared.make_array(rt));
    const fd = try node_shared.property(rt, held, "fd");
    const length = try node_shared.array_length(rt, queue);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const entry = try node_shared.array_at(rt, queue, index);
        const chunk = try node_shared.property(rt, entry, "chunk");
        const callback = try node_shared.property(rt, entry, "callback");
        const written = try write_chunk(rt, fd, chunk);
        if (written) {
            if (node_shared.is_function_value(rt, callback)) {
                const process = try node_shared.state_get(rt, state, "process");
                const next_tick = try node_shared.property(rt, process, "nextTick");
                _ = try function.call(rt, next_tick, process, &.{ callback, value_module.null_value });
            }
        } else {
            try record_write_failure(rt, state, held, callback);
        }
    }
    assert(length <= 0x7fff_ffff);
    return node_shared.finish_construct(made, undefined_value);
}

//
// write(chunk, encoding, callback): writes `chunk`, a string in an encoding or a Buffer
// or other view, to the stream, and calls `callback` on the next tick with null, or with
// the error when the write fails. Returns true, as node's stream write does here.
//
pub fn stream_write(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const held = stream_state_of(call);
    var chunk = argument(call, 0);
    var encoding = argument(call, 1);
    var callback = argument(call, 2);
    if (node_shared.is_function_value(rt, encoding)) {
        callback = encoding;
        encoding = undefined_value;
    }
    if (value_module.is_string(chunk)) {
        chunk = try encode_chunk(rt, chunk, encoding);
    } else if (!try is_view_value(rt, chunk)) {
        const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE");
        const name = node_shared.text_value(rt, "chunk");
        const kinds = node_shared.make_array(rt);
        const kind_names = [_][]const u8{ "string", "Buffer", "TypedArray", "DataView" };
        for (kind_names) |kind| {
            _ = try node_shared.array_push(rt, kinds, node_shared.text_value(rt, kind));
        }
        return node_shared.throw_node_error(rt, constructor, &.{ name, kinds, chunk });
    }
    const corked = try node_shared.property(rt, held, "corked");
    if (value_module.to_number_unchecked(corked) > 0) {
        const entry = object.create_plain_object(rt);
        node_shared.define_data(rt, entry, "chunk", chunk, attribute.default_data);
        node_shared.define_data(rt, entry, "callback", callback, attribute.default_data);
        const queue = try node_shared.property(rt, held, "corkedWrites");
        _ = try node_shared.array_push(rt, queue, entry);
        return node_shared.finish_construct(made, value_module.true_value);
    }
    const fd = try node_shared.property(rt, held, "fd");
    const written = try write_chunk(rt, fd, chunk);
    if (written) {
        if (node_shared.is_function_value(rt, callback)) {
            const process = try node_shared.state_get(rt, state, "process");
            const next_tick = try node_shared.property(rt, process, "nextTick");
            _ = try function.call(rt, next_tick, process, &.{ callback, value_module.null_value });
        }
    } else {
        try record_write_failure(rt, state, held, callback);
    }
    return node_shared.finish_construct(made, value_module.true_value);
}

//
// Returns a string chunk in the bytes of its encoding through Buffer.from, when the
// encoding is given and is not UTF-8 and Buffer is there, as the JavaScript converted it;
// the string itself otherwise, which the write then writes as UTF-8.
//
pub fn encode_chunk(rt: *Runtime, chunk: Value, encoding: Value) Thrown!Value {
    assert(value_module.is_string(chunk));
    if (encoding == undefined_value) {
        return chunk;
    }
    if (value_module.is_string(encoding)) {
        if (string.equals_latin1(rt, encoding, "utf8")) {
            return chunk;
        }
        if (string.equals_latin1(rt, encoding, "utf-8")) {
            return chunk;
        }
    }
    const buffer = node_shared.read_global(rt, "Buffer") catch blk: {
        rt.pending_exception = undefined_value;
        break :blk undefined_value;
    };
    if (!node_shared.is_function_value(rt, buffer)) {
        return chunk;
    }
    return node_shared.call_method(rt, buffer, "from", &.{ chunk, encoding });
}

//
// Returns whether `value` is an ArrayBuffer view, through ArrayBuffer.isView read from
// the global ArrayBuffer.
//
pub fn is_view_value(rt: *Runtime, value: Value) Thrown!bool {
    const array_buffer = try node_shared.read_global(rt, "ArrayBuffer");
    const result = try node_shared.call_method(rt, array_buffer, "isView", &.{value});
    return conversions.to_boolean(result);
}

//
// Writes `chunk` to the stream `fd` names through the native node-process.zig gives,
// and returns whether the write succeeded.
//
pub fn write_chunk(rt: *Runtime, fd: Value, chunk: Value) Thrown!bool {
    assert(value_module.is_number(fd));
    const callee = define.create_function(
        rt,
        node_process.write_stream,
        node_shared.text_value(rt, "writeStream"),
        2,
    );
    const call: NativeCall = .{
        .callee = callee,
        .this = undefined_value,
        .arguments = &.{ fd, chunk },
        .new_target = undefined_value,
    };
    const written = try node_process.write_stream(rt, &call);
    return conversions.to_boolean(written);
}

//
// end(chunk, encoding, callback): writes `chunk` when one is given, calls `callback` on
// the next tick, and returns the stream, as node's stream end does here.
//
pub fn stream_end(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const held = stream_state_of(call);
    const stream = try node_shared.property(rt, held, "stream");
    var chunk = argument(call, 0);
    const encoding = argument(call, 1);
    var callback = argument(call, 2);
    if (node_shared.is_function_value(rt, chunk)) {
        callback = chunk;
        chunk = undefined_value;
    }
    if (chunk != undefined_value and chunk != value_module.null_value) {
        _ = try node_shared.call_method(rt, stream, "write", &.{ chunk, encoding });
    }
    if (node_shared.is_function_value(rt, callback)) {
        const process = try node_shared.state_get(rt, state, "process");
        const next_tick = try node_shared.property(rt, process, "nextTick");
        _ = try function.call(rt, next_tick, process, &.{callback});
    }
    return node_shared.finish_construct(made, stream);
}

//
// Hears of a failed console write to standard output through the runtime's hook, and
// passes it to process.stdout's handler, as the JavaScript consoleWriteFailed did.
//
pub fn console_write_failed(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const stdout = try node_shared.state_get(rt, state, "stdout");
    const symbol = try node_shared.state_get(rt, state, "kConsoleWriteFailed");
    const handler = try object.get(rt, stdout, symbol, stdout);
    _ = try function.call(rt, handler, stdout, &.{});
    return node_shared.finish_construct(made, undefined_value);
}

test {
    _ = @import("node-globals-process.test.zig");
}
