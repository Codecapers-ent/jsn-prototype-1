//
// Implements node:module's compile cache functions in Zig: constants, enableCompileCache,
// flushCompileCache and getCompileCacheDir, node's lib/internal/modules/helpers.js rewritten,
// with the parts it calls in C++ (src/node_modules.cc and Environment::EnableCompileCache in
// src/env.cc) done here.
//
// Node keeps V8's compiled code of each module in a cache directory so a later run compiles
// less. jsn compiles every module to machine code ahead of time and has no such cache, so
// enabling one never succeeds: where node's CompileCacheHandler would enable the cache, jsn
// reports compileCacheStatus.DISABLED with a message that says why, after the same argument
// checks and with node's own result when NODE_DISABLE_COMPILE_CACHE is set. With no cache
// ever enabled, flushCompileCache has nothing to write and getCompileCacheDir returns
// undefined, as node's do while no cache is enabled. docs/node-modules.md notes the
// departure. node-modules.zig makes the functions when it evaluates node:module.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const function = @import("../function.zig");
const node_crypto = @import("node-crypto.zig");
const node_os = @import("node-os.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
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
// The compile cache statuses, in the order of node's COMPILE_CACHE_STATUS list, whose
// position is each one's value.
//
pub const status_names = [_][]const u8{ "FAILED", "ENABLED", "ALREADY_ENABLED", "DISABLED" };

//
// The value of compileCacheStatus.DISABLED, the status every enableCompileCache call gives.
//
pub const status_disabled: f64 = 3;

//
// The message jsn's enableCompileCache gives where node would enable the cache.
//
pub const ahead_of_time_message = "Disabled because jsn compiles every module to machine code ahead of time";

//
// The functions node:module exports for the compile cache, and its constants object.
//
pub const CompileCache = struct {
    constants: Value,
    enable: Value,
    flush: Value,
    get_directory: Value,
};

//
// Makes the constants object and the three functions. enableCompileCache reads
// process.env from `process`, and calls `tmpdir` (node:os's) and `join` (node:path's) for
// its default directory, as the JavaScript did through lazyTmpdir and path.join.
//
pub fn make_compile_cache(rt: *Runtime, process: Value, tmpdir: Value, join: Value) Thrown!CompileCache {
    assert(value_module.is_object(process));
    assert(value_module.is_object(tmpdir));
    assert(value_module.is_object(join));
    const state = node_shared.make_state(rt);
    node_shared.state_set(rt, state, "process", process);
    node_shared.state_set(rt, state, "tmpdir", tmpdir);
    node_shared.state_set(rt, state, "join", join);
    const enable = define.create_function(
        rt,
        enable_compile_cache,
        define.key_of(rt, "enableCompileCache"),
        1,
    );
    define.slots_of(enable)[0] = state;
    const flush = define.create_function(
        rt,
        flush_compile_cache,
        define.key_of(rt, "flushCompileCache"),
        0,
    );
    const get_directory = define.create_function(
        rt,
        get_compile_cache_dir,
        define.key_of(rt, "getCompileCacheDir"),
        0,
    );
    return .{
        .constants = try make_constants(rt),
        .enable = enable,
        .flush = flush,
        .get_directory = get_directory,
    };
}

//
// Makes module.constants: a frozen null-prototype object holding compileCacheStatus, a
// frozen null-prototype object naming each status by its value.
//
pub fn make_constants(rt: *Runtime) Thrown!Value {
    const statuses = object.create_object(rt, value_module.null_value);
    for (status_names, 0..) |name, position| {
        const value = value_module.from_number(@floatFromInt(position));
        try node_shared.set_property(rt, statuses, name, value);
    }
    _ = try object.set_integrity_level(rt, statuses, true);
    const constants = object.create_object(rt, value_module.null_value);
    define.define_value(rt, constants, "compileCacheStatus", statuses, attribute.default_data);
    _ = try object.set_integrity_level(rt, constants, true);
    return constants;
}

//
// enableCompileCache(options): reads the directory, portable and readOnly options, from an
// object or as the directory itself, fills the ones left undefined from NODE_COMPILE_CACHE,
// NODE_COMPILE_CACHE_PORTABLE and NODE_COMPILE_CACHE_READONLY in process.env, with the
// directory's default node-compile-cache in the temporary directory, and returns the result
// of enabling the cache: an object with the status and, when they are set, the message and
// the directory.
//
pub fn enable_compile_cache(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const options = argument(call, 0);
    var directory = options;
    var portable = undefined_value;
    var read_only = undefined_value;
    if (node_shared.has_object_type(options)) {
        directory = try node_shared.property(rt, options, "directory");
        portable = try node_shared.property(rt, options, "portable");
        read_only = try node_shared.property(rt, options, "readOnly");
    }
    if (directory == undefined_value) {
        const given = try environment_value(rt, state, "NODE_COMPILE_CACHE");
        if (conversions.to_boolean(given)) {
            directory = given;
        } else {
            const tmpdir = try node_shared.state_get(rt, state, "tmpdir");
            const folder = try function.call(rt, tmpdir, undefined_value, &.{});
            const join = try node_shared.state_get(rt, state, "join");
            const name = node_shared.text_value(rt, "node-compile-cache");
            directory = try function.call(rt, join, undefined_value, &.{ folder, name });
        }
    }
    if (portable == undefined_value) {
        portable = try environment_is_one(rt, state, "NODE_COMPILE_CACHE_PORTABLE");
    }
    if (read_only == undefined_value) {
        read_only = try environment_is_one(rt, state, "NODE_COMPILE_CACHE_READONLY");
    }
    const native = try enable_natively(rt, directory, portable, read_only);
    const result = object.create_plain_object(rt);
    try node_shared.set_property(rt, result, "status", native.status);
    // The JavaScript sets message and directory only when the native result holds them. jsn's
    // always holds a message and never a directory, since no cache is ever enabled.
    assert(conversions.to_boolean(native.message));
    try node_shared.set_property(rt, result, "message", native.message);
    return result;
}

//
// What the native enableCompileCache gives: the status and the message. Node's also holds
// the cache directory of a cache it enabled, which jsn never has.
//
pub const NativeResult = struct {
    status: Value,
    message: Value,
};

//
// The native _enableCompileCache(directory, portable, readOnly): throws node's
// ERR_INVALID_ARG_TYPE for a directory that is not a string, then gives node's DISABLED
// result when NODE_DISABLE_COMPILE_CACHE is set in the environment and jsn's DISABLED
// result otherwise, since jsn has no cache to enable. The portable and read-only flags only
// shape a cache node enables, so they change nothing here.
//
pub fn enable_natively(rt: *Runtime, directory: Value, portable: Value, read_only: Value) Thrown!NativeResult {
    _ = portable;
    _ = read_only;
    if (!value_module.is_string(directory)) {
        return node_crypto.throw_coded_error(
            rt,
            "TypeError",
            "ERR_INVALID_ARG_TYPE",
            "cacheDir should be a string",
        );
    }
    var buffer: [4096]u8 = undefined;
    var message: []const u8 = ahead_of_time_message;
    if (node_os.environment_value(rt, "NODE_DISABLE_COMPILE_CACHE", &buffer) != null) {
        message = "Disabled by NODE_DISABLE_COMPILE_CACHE";
    }
    return .{
        .status = value_module.from_number(status_disabled),
        .message = node_shared.text_value(rt, message),
    };
}

//
// Returns process.env[name], read from the process object as the JavaScript read it.
//
pub fn environment_value(rt: *Runtime, state: Value, name: []const u8) Thrown!Value {
    assert(name.len > 0);
    const process = try node_shared.state_get(rt, state, "process");
    const environment = try node_shared.property(rt, process, "env");
    return node_shared.property(rt, environment, name);
}

//
// Returns whether process.env[name] is the string "1", as the JavaScript compared it.
//
pub fn environment_is_one(rt: *Runtime, state: Value, name: []const u8) Thrown!Value {
    const given = try environment_value(rt, state, name);
    const one = value_module.is_string(given) and string.equals_latin1(rt, given, "1");
    return value_module.from_boolean(one);
}

//
// flushCompileCache(keepDeserializedCache): throws node's ERR_INVALID_ARG_TYPE for an
// argument that is neither a boolean nor undefined, and otherwise writes nothing, as node
// writes nothing while no cache is enabled.
//
pub fn flush_compile_cache(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const keep = argument(call, 0);
    if (!value_module.is_boolean(keep) and keep != undefined_value) {
        return node_crypto.throw_coded_error(
            rt,
            "TypeError",
            "ERR_INVALID_ARG_TYPE",
            "keepDeserializedCache should be a boolean",
        );
    }
    return undefined_value;
}

//
// getCompileCacheDir(): the cache directory while a cache is enabled, and undefined
// otherwise, which is always in jsn: node's native function gives the empty string while
// no cache is enabled, which `|| undefined` turns into undefined.
//
pub fn get_compile_cache_dir(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    _ = call;
    return undefined_value;
}

test {
    _ = @import("node-compile-cache.test.zig");
}
