//
// Implements node:internal/globals/process in Zig: the process global, and
// node:process's default export. It is an EventEmitter, as node's is, with the process's
// facts (platform, arch, pid, version), its clocks, its memory use, the standard output
// and error streams, exit and exitCode with the 'beforeExit' and 'exit' events, nextTick
// and emitWarning. The runtime runs the tick queue and the two events through the hooks
// this module gives it, as the JavaScript module gave them with setProcessHooks from the
// natives in node-process.zig, whose functions this file calls directly.
// node-modules.zig evaluates the module by calling evaluate_process here.
// docs/node-modules.md explains the process global and how native modules work.
//

const std = @import("std");
const array = @import("../array.zig");
const builtin = @import("builtin");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const function = @import("../function.zig");
const node_modules = @import("node-modules.zig");
const node_native = @import("node-native.zig");
const node_process = @import("node-process.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const operators = @import("../operators.zig");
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
    try define_process_facts(rt, state, process);
    try define_process_methods(rt, state, process);
    try install_process_hooks(rt, state);
    const emit_warning = node_shared.make_plain_function(
        rt,
        process_emit_warning,
        "emitWarning",
        4,
        state,
    );
    define_process_value(rt, process, "emitWarning", emit_warning);
    const write_warning = try node_shared.state_get(rt, state, "writeWarning");
    _ = try node_shared.call_method(
        rt,
        process,
        "on",
        &.{ node_shared.text_value(rt, "warning"), write_warning },
    );
    const stdout = try make_stream(rt, state, 1);
    node_shared.state_set(rt, state, "stdout", stdout);
    define_process_value(rt, process, "stdout", stdout);
    const stderr = try make_stream(rt, state, 2);
    node_shared.state_set(rt, state, "stderr", stderr);
    define_process_value(rt, process, "stderr", stderr);
    node_shared.define_global(rt, "process", process, false);
    try node_modules.set_export(rt, index, "default", process);
    assert(value_module.is_object(process));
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
    const symbol_constructor = try node_shared.read_global(rt, "Symbol");
    const description = node_shared.text_value(rt, "kConsoleWriteFailed");
    const symbol = try function.call(rt, symbol_constructor, undefined_value, &.{description});
    node_shared.state_set(rt, state, "kConsoleWriteFailed", symbol);
    const event_emitter = try node_modules.dependency_export(rt, index, 0, "EventEmitter");
    node_shared.state_set(rt, state, "EventEmitter", event_emitter);
    const error_names = [_][]const u8{
        "ERR_INVALID_ARG_TYPE", "ERR_OUT_OF_RANGE", "validateFunction",
        "validateInteger",      "validateString",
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
    const prototype = try node_shared.property(rt, event_emitter, "prototype");
    const process = object.create_object(rt, prototype);
    _ = try function.call(rt, event_emitter, process, &.{});
    const tag_key = runtime_state.well_known_symbol(rt, .to_string_tag);
    const tag = node_shared.text_value(rt, "process");
    object.define_property_with_attributes(
        rt,
        process,
        tag_key,
        tag,
        attribute.configurable,
    );
    assert(value_module.is_object(process));
    return process;
}

//
// Defines one of the process's own properties, writable, enumerable and configurable, as
// the JavaScript define helper did, in the order node gives them.
//
pub fn define_process_value(rt: *Runtime, process: Value, name: []const u8, value: Value) void {
    assert(name.len > 0);
    assert(value_module.is_object(process));
    node_shared.define_data(rt, process, name, value, attribute.default_data);
}

//
// Defines the process's facts in node's order: title, version, versions, arch, platform,
// release, execArgv, features and pid, then the exitCode accessor, enumerable and not
// configurable.
//
pub fn define_process_facts(rt: *Runtime, state: Value, process: Value) Thrown!void {
    assert(value_module.is_object(process));
    define_process_value(rt, process, "title", node_shared.text_value(rt, "node"));
    define_process_value(rt, process, "version", node_shared.text_value(rt, "v" ++ node_version));
    const versions = object.create_object(rt, value_module.null_value);
    const version = node_shared.text_value(rt, node_version);
    node_shared.define_data(rt, versions, "node", version, attribute.default_data);
    _ = try object.set_integrity_level(rt, versions, true);
    define_process_value(rt, process, "versions", versions);
    const arch = node_shared.text_value(rt, node_process.arch_name(builtin.cpu.arch));
    define_process_value(rt, process, "arch", arch);
    const platform = node_shared.text_value(rt, node_native.platform_name(rt.platform.os));
    define_process_value(rt, process, "platform", platform);
    const release = object.create_object(rt, value_module.null_value);
    node_shared.define_data(
        rt,
        release,
        "name",
        node_shared.text_value(rt, "node"),
        attribute.default_data,
    );
    _ = try object.set_integrity_level(rt, release, true);
    define_process_value(rt, process, "release", release);
    define_process_value(rt, process, "execArgv", node_shared.make_array(rt));
    define_process_value(rt, process, "features", try make_features(rt));
    const pid = platform_module.process_id(&rt.platform);
    define_process_value(rt, process, "pid", value_module.from_number(@floatFromInt(pid)));
    const key = define.key_of(rt, "exitCode");
    const getter = define.create_function(
        rt,
        exit_code_getter,
        define.accessor_name(rt, key, "get "),
        0,
    );
    define.slots_of(getter)[0] = state;
    const setter = define.create_function(
        rt,
        exit_code_setter,
        define.accessor_name(rt, key, "set "),
        1,
    );
    define.slots_of(setter)[0] = state;
    object.define_accessor_with_attributes(
        rt,
        process,
        key,
        getter,
        setter,
        attribute.enumerable,
    );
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
// Defines the process's methods in node's order: cwd, exit, hrtime with its bigint,
// uptime, memoryUsage with its rss, and nextTick, each a plain function as the JavaScript
// function expressions were.
//
pub fn define_process_methods(rt: *Runtime, state: Value, process: Value) Thrown!void {
    assert(value_module.is_object(process));
    const cwd = node_shared.make_plain_function(rt, process_cwd, "cwd", 0, state);
    define_process_value(rt, process, "cwd", cwd);
    const exit = node_shared.make_plain_function(rt, process_exit, "exit", 1, state);
    define_process_value(rt, process, "exit", exit);
    const hrtime = node_shared.make_plain_function(rt, process_hrtime, "hrtime", 0, state);
    const bigint = node_shared.make_plain_function(rt, hrtime_bigint, "bigint", 0, state);
    try node_shared.set_property(rt, hrtime, "bigint", bigint);
    define_process_value(rt, process, "hrtime", hrtime);
    const uptime = node_shared.make_plain_function(rt, process_uptime, "uptime", 0, state);
    define_process_value(rt, process, "uptime", uptime);
    const memory_usage = node_shared.make_plain_function(
        rt,
        process_memory_usage,
        "memoryUsage",
        0,
        state,
    );
    const rss = node_shared.make_plain_function(rt, memory_usage_rss, "rss", 0, state);
    try node_shared.set_property(rt, memory_usage, "rss", rss);
    define_process_value(rt, process, "memoryUsage", memory_usage);
    const next_tick = node_shared.make_plain_function(rt, process_next_tick, "nextTick", 1, state);
    define_process_value(rt, process, "nextTick", next_tick);
}

//
// Gives the runtime the hooks through which it runs the process: the tick queue, the
// 'beforeExit' and 'exit' events, and the failed console write report, as the JavaScript
// gave them with setProcessHooks.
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
    rt.tick_hook = ticks;
    rt.before_exit_hook = before_exit;
    rt.exit_hook = exit;
    rt.write_failed_hook = write_failed;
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
    node_shared.define_data(rt, tick, "callback", argument(call, 0), attribute.default_data);
    const arguments = node_shared.make_array(rt);
    var index: u64 = 1;
    while (index < call.arguments.len) : (index += 1) {
        _ = try node_shared.array_push(rt, arguments, call.arguments[@intCast(index)]);
    }
    node_shared.define_data(rt, tick, "args", arguments, attribute.default_data);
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
        try apply_callback(rt, callback, arguments);
    }
    return node_shared.finish_construct(made, value_module.true_value);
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
    const write = make_stream_function(rt, stream_write, "write", 3, state, held);
    try node_shared.set_property(rt, stream, "write", write);
    const end = make_stream_function(rt, stream_end, "end", 3, state, held);
    try node_shared.set_property(rt, stream, "end", end);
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
