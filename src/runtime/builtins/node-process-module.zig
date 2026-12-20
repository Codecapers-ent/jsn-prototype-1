//
// Implements node:process in Zig: the process global as a module, its default export,
// with its methods and properties as named exports, as node's CommonJS module gives
// them to an ES module. The process itself is made in node:internal/globals/process,
// this module's one dependency. The EventEmitter methods are wrappers that call the
// method on the process, as the JavaScript module's arrow functions did, where node's
// named exports are the same functions called on the module namespace.
// node-modules.zig evaluates the module by calling evaluate_process_module here.
// docs/node-modules.md explains how built-in modules work.
//

const std = @import("std");
const define = @import("define.zig");
const function = @import("../function.zig");
const node_shared = @import("node-shared.zig");
const runtime_state = @import("../runtime-state.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;

//
// The names node:process exports from the process object itself, destructured from it
// when the module evaluates, in alphabetical order. The user and group id names are
// there on every system, and hold undefined on Windows, where the process itself
// does not hold them, as node's module namespace holds no name a system lacks.
//
pub const value_export_names = [_][]const u8{
    "abort", "addUncaughtExceptionCaptureCallback", "allowedNodeEnvironmentFlags", "arch", "argv",
    "argv0", "availableMemory", "chdir", "config", "constrainedMemory", "cpuUsage", "cwd",
    "debugPort", "emitWarning", "env", "execArgv", "execPath", "execve", "exit", "exitCode",
    "features", "finalization", "getActiveResourcesInfo", "getBuiltinModule", "getegid", "geteuid",
    "getgid", "getgroups", "getuid", "hasUncaughtExceptionCaptureCallback", "hrtime", "initgroups",
    "kill", "loadEnvFile", "memoryUsage", "nextTick", "openStdin", "pid", "platform", "ppid", "ref",
    "release", "report", "resourceUsage", "setSourceMapsEnabled",
    "setUncaughtExceptionCaptureCallback", "setegid", "seteuid", "setgid", "setgroups", "setuid",
    "sourceMapsEnabled", "stderr", "stdin", "stdout", "threadCpuUsage", "title", "umask", "unref",
    "uptime", "version", "versions",
};

//
// The EventEmitter method names node:process exports as wrappers calling the method on
// the process, in the order the JavaScript module listed them.
//
pub const wrapper_export_names = [_][]const u8{
    "addListener",        "emit",               "eventNames",     "getMaxListeners",
    "listenerCount",      "listeners",          "off",            "on",
    "once",               "prependListener",    "prependOnceListener", "rawListeners",
    "removeAllListeners", "removeListener",     "setMaxListeners",
};

//
// Fills node:process's exports from the process object its dependency,
// node:internal/globals/process, gives as its default export: the process as the
// default export, the destructured names from the process, and a wrapper for each
// EventEmitter method.
//
pub fn evaluate_process_module(rt: *Runtime, index: u64) Thrown!void {
    const node_modules = @import("node-modules.zig");
    const process = try node_modules.dependency_export(rt, index, 0, "default");
    assert(value_module.is_object(process));
    try node_modules.set_export(rt, index, "default", process);
    for (value_export_names) |name| {
        const value = try node_modules.property_of(rt, process, name);
        try node_modules.set_export(rt, index, name, value);
    }
    for (wrapper_export_names) |name| {
        const wrapper = make_wrapper(rt, process, name);
        assert(value_module.is_object(wrapper));
        try node_modules.set_export(rt, index, name, wrapper);
    }
}

//
// Makes one EventEmitter wrapper: a function of length 0, as a rest-parameter arrow
// function is, holding the process in its first slot and the method name in its
// second, where JavaScript code cannot reach them.
//
pub fn make_wrapper(rt: *Runtime, process: Value, name: []const u8) Value {
    assert(value_module.is_object(process));
    assert(name.len > 0);
    const made = define.create_function(rt, wrapper_body, define.key_of(rt, name), 0);
    define.slots_of(made)[0] = process;
    define.slots_of(made)[1] = node_shared.text_value(rt, name);
    assert(define.slots_of(made)[0] == process);
    return made;
}

//
// Calls the EventEmitter method the wrapper was made for on the process, with the
// arguments the wrapper was given, as the arrow function in the JavaScript module did.
// eventNames takes none, as its arrow function passed none on. The method is read from
// the process on every call, so replacing it changes what the wrapper calls.
//
pub fn wrapper_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const process = define.slots_of(call.callee)[0];
    const name = define.slots_of(call.callee)[1];
    assert(value_module.is_object(process));
    assert(value_module.is_string(name));
    for (wrapper_export_names) |candidate| {
        if (is_named(rt, name, candidate)) {
            if (std.mem.eql(u8, candidate, "eventNames")) {
                return node_shared.call_method(rt, process, candidate, &.{});
            }
            return node_shared.call_method(rt, process, candidate, call.arguments);
        }
    }
    assert(false);
    return undefined_value;
}

//
// Returns whether the method name a wrapper holds is `candidate`.
//
pub fn is_named(rt: *Runtime, name: Value, candidate: []const u8) bool {
    assert(value_module.is_string(name));
    assert(candidate.len > 0);
    const string = @import("../string.zig");
    return string.equals_latin1(rt, name, candidate);
}

test {
    _ = @import("node-process-module.test.zig");
}
