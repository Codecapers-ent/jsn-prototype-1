//
// Implements node:process in Zig: lib/process.js, whose module.exports is the process
// global, as an ES module gives it, which node's BuiltinModule in
// lib/internal/bootstrap/realm.js makes from a built-in's exports: the process as the
// default export and each of its own enumerable keys, ObjectKeys(process), as a named
// export, read with getOwn. The process itself is made in node:internal/globals/process,
// this module's one dependency. The EventEmitter methods live on the process's
// prototype, so node exports none of them, and neither does jsn.
// node-modules.zig evaluates the module by calling evaluate_process_module here.
// docs/node-modules.md explains how built-in modules work.
//

const std = @import("std");
const define = @import("define.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;

//
// The names node:process exports from the process object itself, the own enumerable keys
// of jsn's process, in alphabetical order, as a module namespace lists them. jsn's export
// lists are fixed when the program is compiled, where node takes ObjectKeys(process) when
// the module loads, so the user and group id names are there on every system and hold
// undefined on Windows, where the process does not hold them and node's namespace has no
// such name. node's own keys that jsn's process does not have, such as _events, binding and
// dlopen, are not here.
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
// Fills node:process's exports from the process object its dependency,
// node:internal/globals/process, gives as its default export: the process as the default
// export, and each name as getOwn(process, name, process) reads it, as BuiltinModule's
// getESMFacade and syncExports do.
//
pub fn evaluate_process_module(rt: *Runtime, index: u64) Thrown!void {
    const node_modules = @import("node-modules.zig");
    const process = try node_modules.dependency_export(rt, index, 0, "default");
    assert(value_module.is_object(process));
    try node_modules.set_export(rt, index, "default", process);
    for (value_export_names) |name| {
        const value = try get_own(rt, process, name);
        try node_modules.set_export(rt, index, name, value);
    }
}

//
// realm.js's getOwn(target, property, receiver) with the target as its receiver:
// ReflectGet of the property when ObjectPrototypeHasOwnProperty finds it own, and undefined
// otherwise, so a name the process inherits gives undefined.
//
pub fn get_own(rt: *Runtime, target: Value, name: []const u8) Thrown!Value {
    assert(value_module.is_object(target));
    assert(name.len > 0);
    const key = define.key_of(rt, name);
    var descriptor: object.PropertyDescriptor = .{};
    if (!try object.get_own_property(rt, target, key, &descriptor)) {
        return undefined_value;
    }
    return object.get_property(rt, target, key);
}

test {
    _ = @import("node-process-module.test.zig");
}
