//
// Implements node:cluster in Zig, as node's lib/cluster.js from v26.15.0 gives it: the
// primary half, lib/internal/cluster/primary.js, in a process without NODE_UNIQUE_ID in its
// environment, and the worker half, lib/internal/cluster/child.js, in one with it, each over
// the Worker class of lib/internal/cluster/worker.js and the helpers of
// lib/internal/cluster/utils.js, translated function by function. The primary forks its
// workers with child_process.fork, whose IPC channel (node-ipc-channel.zig) carries the
// NODE_CLUSTER messages both halves exchange, and a worker sets itself up with _setupWorker
// when the module evaluates, as node's initializeClusterIPC does before the program runs.
// node-modules.zig evaluates the module by calling evaluate_cluster here; docs/worker-threads.md
// explains how it works and where jsn departs from node.
//
// Departures, which docs/worker-threads.md lists:
// - A compiled program has no script path in process.argv[1], so setupPrimary's default
//   exec is process.execPath, which child_process.fork runs as the program itself, and its
//   default args are process.argv.slice(1), so a worker sees the primary's process.argv.
// - Server handles are not shared: jsn's IPC channel cannot send a handle and node:net does
//   not ask the primary for one, so a queryServer message from a worker is answered with
//   UV_ENOTSUP and no RoundRobinHandle or SharedHandle is made.
// - There is no inspector, so the NODE_DEBUG_ENABLED listener and the --inspect-port a
//   forked worker gets under --inspect are left out.
// - cluster.isMaster and cluster.setupMaster, which node deprecates, are left out.
// - The named exports are the union of both halves' keys, so a name the other half has
//   imports as undefined where node fails to link it.
//

const std = @import("std");
const define = @import("define.zig");
const function = @import("../function.zig");
const ipc_channel = @import("node-ipc-channel.zig");
const node_modules = @import("node-modules.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const operators = @import("../operators.zig");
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
const false_value = value_module.false_value;
const null_value = value_module.null_value;
const true_value = value_module.true_value;
const undefined_value = value_module.undefined_value;
const make_closure = ipc_channel.make_closure;
const text = ipc_channel.text;
const is_text = ipc_channel.is_text;
const to_boolean = ipc_channel.to_boolean;

//
// The scheduling policies: SCHED_NONE leaves connections to the operating system, SCHED_RR
// has the primary hand them out in turn.
//
pub const sched_none: f64 = 1;
pub const sched_rr: f64 = 2;

//
// internalBinding('errors').exitCodes.kNoFailure, the code a worker exits with when the
// primary goes away or it is destroyed.
//
pub const no_failure: f64 = 0;

//
// TIMEOUT_MAX of internal/timers, the interval of a round-robin handle's keep-alive timer.
//
pub const timeout_max: f64 = 2147483647;

//
// libuv's UV_ENOTSUP, which the primary answers a worker's queryServer with, as it cannot
// send a server handle.
//
pub const uv_enotsup: f64 = -95;

//
// The names node:cluster exports: the cluster object as the default export, then the keys
// of the primary's module.exports and those only the worker's has, in node's order, without
// node's EventEmitter fields and the deprecated isMaster and setupMaster.
//
pub const export_names = [_][]const u8{
    "default",  "isWorker",     "isPrimary",  "Worker",           "workers",
    "settings", "SCHED_NONE",   "SCHED_RR",   "schedulingPolicy", "setupPrimary",
    "fork",     "disconnect",   "worker",     "_setupWorker",     "_getServer",
};

//
// Evaluates node:cluster: makes the primary's or the worker's cluster object, as
// lib/cluster.js picks by NODE_UNIQUE_ID, and fills the exports from it. In a worker it then
// runs _setupWorker and takes NODE_UNIQUE_ID out of the environment, as node's
// initializeClusterIPC does. The dependencies are node:internal/errors, node:events,
// node:child_process, node:internal/globals/process and node:path, in that order.
//
pub fn evaluate_cluster(rt: *Runtime, index: u64) Thrown!void {
    const state = try make_module_state(rt, index);
    const process = try node_shared.state_get(rt, state, "process");
    const environment = try node_shared.property(rt, process, "env");
    const object_global = try node_shared.read_global(rt, "Object");
    const object_prototype = try node_shared.property(rt, object_global, "prototype");
    const has_own = try node_shared.property(rt, object_prototype, "hasOwnProperty");
    const is_child = try function.call(rt, has_own, environment, &.{text(rt, "NODE_UNIQUE_ID")});
    var cluster: Value = undefined;
    if (is_child == true_value) {
        cluster = try make_child_cluster(rt, state);
    } else {
        cluster = try make_primary_cluster(rt, state);
    }
    node_shared.state_set(rt, state, "cluster", cluster);
    try node_modules.set_export(rt, index, "default", cluster);
    for (export_names[1..]) |name| {
        try node_modules.set_export(rt, index, name, try node_shared.property(rt, cluster, name));
    }
    if (is_child == true_value) {
        // Departure: node runs this only when process.argv[1] names a script, which a
        // compiled program's argv never does.
        _ = try node_shared.call_method(rt, cluster, "_setupWorker", &.{});
        _ = try object.delete(rt, environment, define.key_of(rt, "NODE_UNIQUE_ID"));
    }
}

//
// Makes the module's shared state: what it takes from its dependencies, utils.js's
// callbacks Map and seq counter, and the Worker class of worker.js.
//
pub fn make_module_state(rt: *Runtime, index: u64) Thrown!Value {
    const state = node_shared.make_state(rt);
    const error_names = [_][]const u8{
        "ERR_SOCKET_BAD_PORT",
        "validateObject",
    };
    for (error_names) |name| {
        node_shared.state_set(rt, state, name, try node_modules.dependency_export(rt, index, 0, name));
    }
    const emitter = try node_modules.dependency_export(rt, index, 1, "EventEmitter");
    node_shared.state_set(rt, state, "EventEmitter", emitter);
    const fork = try node_modules.dependency_export(rt, index, 2, "fork");
    node_shared.state_set(rt, state, "fork", fork);
    const process = try node_modules.dependency_export(rt, index, 3, "default");
    node_shared.state_set(rt, state, "process", process);
    const path = try node_modules.dependency_export(rt, index, 4, "default");
    node_shared.state_set(rt, state, "path", path);
    node_shared.state_set(rt, state, "callbacks", try node_shared.make_map(rt));
    node_shared.state_set(rt, state, "seq", value_module.from_number(0));
    node_shared.state_set(rt, state, "handles", try node_shared.make_map(rt));
    node_shared.state_set(rt, state, "indexes", try node_shared.make_map(rt));
    node_shared.state_set(rt, state, "ids", value_module.from_number(0));
    node_shared.state_set(rt, state, "initialized", false_value);
    const worker = try create_worker_class(rt, state);
    node_shared.state_set(rt, state, "Worker", worker);
    return state;
}

// ---------------------------------------------------------------------------------------
// lib/internal/cluster/worker.js
// ---------------------------------------------------------------------------------------

//
// Makes the Worker class of worker.js: a function whose prototype and itself inherit from
// EventEmitter's, with kill, send, isDead and isConnected. The primary and the worker each
// add their own disconnect and destroy.
//
pub fn create_worker_class(rt: *Runtime, state: Value) Thrown!Value {
    const worker = node_shared.make_plain_function(rt, worker_constructor_body, "Worker", 1, state);
    const emitter = try node_shared.state_get(rt, state, "EventEmitter");
    const emitter_prototype = try node_shared.property(rt, emitter, "prototype");
    const prototype = try node_shared.property(rt, worker, "prototype");
    _ = try object.set_prototype_of(rt, prototype, emitter_prototype);
    _ = try object.set_prototype_of(rt, worker, emitter);
    define_method(rt, prototype, "kill", worker_kill_body, 0, state);
    define_method(rt, prototype, "send", worker_send_body, 0, state);
    define_method(rt, prototype, "isDead", worker_is_dead_body, 0, state);
    define_method(rt, prototype, "isConnected", worker_is_connected_body, 0, state);
    return worker;
}

//
// function Worker(options): a call without new makes one with new. The worker starts with
// exitedAfterDisconnect undefined, the state and id the options give, and, when they give
// a process, relays its 'error' and 'message' events.
//
pub fn worker_constructor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const worker_class = try node_shared.state_get(rt, state, "Worker");
    const made = try node_shared.begin_construct(rt, call);
    var self = made;
    if (made == undefined_value) {
        if (!try operators.instance_of(rt, call.this, worker_class)) {
            return function.construct(rt, worker_class, &.{argument(call, 0)}, worker_class);
        }
        self = call.this;
    }
    const emitter = try node_shared.state_get(rt, state, "EventEmitter");
    _ = try function.call(rt, emitter, self, &.{});
    var options = argument(call, 0);
    if (options == null_value or !value_module.is_object(options) or object.is_callable(options)) {
        options = object.create_object(rt, null_value);
    }
    try node_shared.set_property(rt, self, "exitedAfterDisconnect", undefined_value);
    var worker_state = try node_shared.property(rt, options, "state");
    if (!to_boolean(worker_state)) {
        worker_state = text(rt, "none");
    }
    try node_shared.set_property(rt, self, "state", worker_state);
    const id = try node_shared.property(rt, options, "id");
    const id_number = try to_int32(rt, id);
    try node_shared.set_property(rt, self, "id", value_module.from_number(id_number));
    const process = try node_shared.property(rt, options, "process");
    if (to_boolean(process)) {
        try node_shared.set_property(rt, self, "process", process);
        const on_error = make_closure(rt, relay_error_body, "", 2, state, self, undefined_value);
        _ = try node_shared.call_method(rt, process, "on", &.{ text(rt, "error"), on_error });
        const on_message = make_closure(rt, relay_message_body, "", 2, state, self, undefined_value);
        _ = try node_shared.call_method(rt, process, "on", &.{ text(rt, "message"), on_message });
    }
    return node_shared.finish_construct(made, undefined_value);
}

//
// The worker's listener for its process's 'error' event: (code, signal) => this.emit('error',
// code, signal).
//
pub fn relay_error_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const self = define.slots_of(call.callee)[1];
    _ = try node_shared.call_method(rt, self, "emit", &.{ text(rt, "error"), argument(call, 0), argument(call, 1) });
    return undefined_value;
}

//
// The worker's listener for its process's 'message' event: (message, handle) =>
// this.emit('message', message, handle).
//
pub fn relay_message_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const self = define.slots_of(call.callee)[1];
    _ = try node_shared.call_method(rt, self, "emit", &.{ text(rt, "message"), argument(call, 0), argument(call, 1) });
    return undefined_value;
}

//
// Worker.prototype.kill(): ReflectApply(this.destroy, this, arguments).
//
pub fn worker_kill_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const destroy = try node_shared.property(rt, call.this, "destroy");
    return function.call(rt, destroy, call.this, call.arguments);
}

//
// Worker.prototype.send(): ReflectApply(this.process.send, this.process, arguments).
//
pub fn worker_send_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const process = try node_shared.property(rt, call.this, "process");
    const send = try node_shared.property(rt, process, "send");
    return function.call(rt, send, process, call.arguments);
}

//
// Worker.prototype.isDead(): whether the process has an exit code or a signal code.
//
pub fn worker_is_dead_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const process = try node_shared.property(rt, call.this, "process");
    const exit_code = try node_shared.property(rt, process, "exitCode");
    const signal_code = try node_shared.property(rt, process, "signalCode");
    const dead = (exit_code != null_value and exit_code != undefined_value) or
        (signal_code != null_value and signal_code != undefined_value);
    return if (dead) true_value else false_value;
}

//
// Worker.prototype.isConnected(): this.process.connected.
//
pub fn worker_is_connected_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const process = try node_shared.property(rt, call.this, "process");
    return node_shared.property(rt, process, "connected");
}

// ---------------------------------------------------------------------------------------
// lib/internal/cluster/utils.js
// ---------------------------------------------------------------------------------------

//
// sendHelper(proc, message, handle, cb): nothing is sent once the process is disconnected;
// otherwise the message goes as { cmd: 'NODE_CLUSTER', ...message, seq }, a callback waits
// for the reply that acknowledges seq, and seq counts on.
//
pub fn send_helper(rt: *Runtime, state: Value, proc: Value, message: Value, handle: Value, callback: Value) Thrown!Value {
    const connected = try node_shared.property(rt, proc, "connected");
    if (!to_boolean(connected)) {
        return false_value;
    }
    const seq = try node_shared.state_get(rt, state, "seq");
    const wrapped = object.create_plain_object(rt);
    try node_shared.set_property(rt, wrapped, "cmd", text(rt, "NODE_CLUSTER"));
    try ipc_channel.copy_own_enumerable(rt, wrapped, message);
    try node_shared.set_property(rt, wrapped, "seq", seq);
    if (object.is_callable(callback)) {
        const callbacks = try node_shared.state_get(rt, state, "callbacks");
        _ = try node_shared.call_map(rt, callbacks, "set", &.{ seq, callback });
    }
    node_shared.state_set(rt, state, "seq", value_module.from_number(value_module.to_number_unchecked(seq) + 1));
    return node_shared.call_method(rt, proc, "send", &.{ wrapped, handle });
}

//
// internal(worker, cb): the internalMessage listener that hands a NODE_CLUSTER message to
// cb, or to the callback waiting for the seq its ack names, with the worker as this.
//
pub fn make_internal(rt: *Runtime, state: Value, worker: Value, callback: Value) Value {
    return make_closure(rt, internal_body, "onInternalMessage", 2, state, worker, callback);
}

//
// The listener make_internal makes.
//
pub fn internal_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = define.slots_of(call.callee)[0];
    const worker = define.slots_of(call.callee)[1];
    var callback = define.slots_of(call.callee)[2];
    const message = argument(call, 0);
    const cmd = try node_shared.property(rt, message, "cmd");
    if (!is_text(rt, cmd, "NODE_CLUSTER")) {
        return undefined_value;
    }
    const ack = try node_shared.property(rt, message, "ack");
    if (ack != undefined_value) {
        const callbacks = try node_shared.state_get(rt, state, "callbacks");
        const waiting = try node_shared.call_map(rt, callbacks, "get", &.{ack});
        if (waiting != undefined_value) {
            callback = waiting;
            _ = try node_shared.call_map(rt, callbacks, "delete", &.{ack});
        }
    }
    _ = try function.call(rt, callback, worker, call.arguments);
    return undefined_value;
}

// ---------------------------------------------------------------------------------------
// lib/internal/cluster/primary.js
// ---------------------------------------------------------------------------------------

//
// Makes the primary's cluster: an EventEmitter with isWorker, isPrimary, Worker, workers,
// settings, the scheduling policies, setupPrimary, fork and disconnect, and the Worker
// prototype's primary disconnect and destroy. The policy is NODE_CLUSTER_SCHED_POLICY's,
// 'rr' or 'none', or SCHED_NONE on Windows and SCHED_RR elsewhere.
//
pub fn make_primary_cluster(rt: *Runtime, state: Value) Thrown!Value {
    const emitter = try node_shared.state_get(rt, state, "EventEmitter");
    const cluster = try function.construct(rt, emitter, &.{}, emitter);
    const intercom = try function.construct(rt, emitter, &.{}, emitter);
    node_shared.state_set(rt, state, "intercom", intercom);
    node_shared.state_set(rt, state, "cluster", cluster);
    try node_shared.set_property(rt, cluster, "isWorker", false_value);
    // Departure: node sets the deprecated alias isMaster here.
    try node_shared.set_property(rt, cluster, "isPrimary", true_value);
    try node_shared.set_property(rt, cluster, "Worker", try node_shared.state_get(rt, state, "Worker"));
    try node_shared.set_property(rt, cluster, "workers", object.create_plain_object(rt));
    try node_shared.set_property(rt, cluster, "settings", object.create_plain_object(rt));
    try node_shared.set_property(rt, cluster, "SCHED_NONE", value_module.from_number(sched_none));
    try node_shared.set_property(rt, cluster, "SCHED_RR", value_module.from_number(sched_rr));
    const process = try node_shared.state_get(rt, state, "process");
    const environment = try node_shared.property(rt, process, "env");
    const policy_text = try node_shared.property(rt, environment, "NODE_CLUSTER_SCHED_POLICY");
    var policy = policy_text;
    if (is_text(rt, policy_text, "rr")) {
        policy = value_module.from_number(sched_rr);
    } else if (is_text(rt, policy_text, "none")) {
        policy = value_module.from_number(sched_none);
    } else if (rt.platform.os == .windows) {
        policy = value_module.from_number(sched_none);
    } else {
        policy = value_module.from_number(sched_rr);
    }
    node_shared.state_set(rt, state, "schedulingPolicy", policy);
    try node_shared.set_property(rt, cluster, "schedulingPolicy", policy);
    const setup = node_shared.make_plain_function(rt, setup_primary_body, "", 1, state);
    try node_shared.set_property(rt, cluster, "setupPrimary", setup);
    // Departure: node sets the deprecated alias setupMaster here.
    const fork = node_shared.make_plain_function(rt, fork_body, "", 1, state);
    try node_shared.set_property(rt, cluster, "fork", fork);
    const disconnect = node_shared.make_plain_function(rt, cluster_disconnect_body, "", 1, state);
    try node_shared.set_property(rt, cluster, "disconnect", disconnect);
    const worker = try node_shared.state_get(rt, state, "Worker");
    const prototype = try node_shared.property(rt, worker, "prototype");
    define_method(rt, prototype, "disconnect", primary_worker_disconnect_body, 0, state);
    define_method(rt, prototype, "destroy", primary_worker_destroy_body, 1, state);
    return cluster;
}

//
// cluster.setupPrimary(options): the settings are the defaults, then cluster.settings, then
// the options; --logfile=v8-%p.log joins execArgv under --prof. The first call freezes the
// scheduling policy, which must be SCHED_NONE or SCHED_RR. Each call emits 'setup' with the
// settings on the next tick.
//
pub fn setup_primary_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const cluster = try node_shared.state_get(rt, state, "cluster");
    const process = try node_shared.state_get(rt, state, "process");
    const options = argument(call, 0);
    const settings = object.create_plain_object(rt);
    const argv = try node_shared.property(rt, process, "argv");
    // Departure: node's defaults are process.argv.slice(2) and process.argv[1], the script;
    // a compiled program is its own script, so its arguments start at argv[1] and exec is
    // the executable, which child_process.fork runs as the program itself.
    const args = try node_shared.call_method(rt, argv, "slice", &.{value_module.from_number(1)});
    try node_shared.set_property(rt, settings, "args", args);
    try node_shared.set_property(rt, settings, "exec", try node_shared.property(rt, process, "execPath"));
    try node_shared.set_property(rt, settings, "execArgv", try node_shared.property(rt, process, "execArgv"));
    try node_shared.set_property(rt, settings, "silent", false_value);
    try ipc_channel.copy_own_enumerable(rt, settings, try node_shared.property(rt, cluster, "settings"));
    try ipc_channel.copy_own_enumerable(rt, settings, options);
    const exec_argv = try node_shared.property(rt, settings, "execArgv");
    if (try some_starts_with(rt, exec_argv, "--prof") and !try some_starts_with(rt, exec_argv, "--logfile=")) {
        const extended = try node_shared.array_copy(rt, exec_argv);
        _ = try node_shared.array_push(rt, extended, text(rt, "--logfile=v8-%p.log"));
        try node_shared.set_property(rt, settings, "execArgv", extended);
    }
    try node_shared.set_property(rt, cluster, "settings", settings);
    const setup_tick = make_closure(rt, setup_settings_body, "setupSettingsNT", 1, state, undefined_value, undefined_value);
    if (try node_shared.state_get(rt, state, "initialized") == true_value) {
        _ = try node_shared.call_method(rt, process, "nextTick", &.{ setup_tick, settings });
        return undefined_value;
    }
    node_shared.state_set(rt, state, "initialized", true_value);
    const policy = try node_shared.property(rt, cluster, "schedulingPolicy");
    node_shared.state_set(rt, state, "schedulingPolicy", policy);
    const is_known = value_module.is_number(policy) and
        (value_module.to_number_unchecked(policy) == sched_none or
            value_module.to_number_unchecked(policy) == sched_rr);
    if (!is_known) {
        return throw_internal_assertion(rt, policy);
    }
    _ = try node_shared.call_method(rt, process, "nextTick", &.{ setup_tick, settings });
    // Departure: node listens here for NODE_DEBUG_ENABLED to start the inspector of each
    // worker, and jsn has no inspector.
    return undefined_value;
}

//
// setupSettingsNT(settings): cluster.emit('setup', settings).
//
pub fn setup_settings_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = define.slots_of(call.callee)[0];
    const cluster = try node_shared.state_get(rt, state, "cluster");
    _ = try node_shared.call_method(rt, cluster, "emit", &.{ text(rt, "setup"), argument(call, 0) });
    return undefined_value;
}

//
// Throws node's internal assertion for a scheduling policy that is neither SCHED_NONE nor
// SCHED_RR: assert(..., `Bad cluster.schedulingPolicy: ${schedulingPolicy}`).
//
pub fn throw_internal_assertion(rt: *Runtime, policy: Value) Thrown {
    const shown = try node_shared.to_string_value(rt, policy);
    const gpa = runtime_state.system_allocator(rt);
    var message: std.ArrayList(u8) = .empty;
    defer message.deinit(gpa);
    message.appendSlice(gpa, "Bad cluster.schedulingPolicy: ") catch ipc_channel.out_of_memory(rt);
    string.append_utf8(rt, &message, gpa, shown, true) catch ipc_channel.out_of_memory(rt);
    message.appendSlice(gpa, "\nThis is caused by either a bug in Node.js or incorrect usage of " ++
        "Node.js internals.\nPlease open an issue with this stack trace at " ++
        "https://github.com/nodejs/node/issues\n") catch ipc_channel.out_of_memory(rt);
    const constructor = try node_shared.read_global(rt, "Error");
    const made = try function.construct(rt, constructor, &.{string.string_from_wtf8(rt, message.items)}, constructor);
    try node_shared.set_property(rt, made, "code", text(rt, "ERR_INTERNAL_ASSERTION"));
    return runtime_state.throw_value(rt, made);
}

//
// Returns whether some string of the array `list` starts with `prefix`.
//
pub fn some_starts_with(rt: *Runtime, list: Value, prefix: []const u8) Thrown!bool {
    if (!value_module.is_object(list)) {
        return false;
    }
    const length = try node_shared.array_length(rt, list);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const item = try node_shared.array_at(rt, list, index);
        const shown = try node_shared.to_string_value(rt, item);
        const result = try node_shared.call_method(rt, shown, "startsWith", &.{text(rt, prefix)});
        if (result == true_value) {
            return true;
        }
    }
    return false;
}

//
// createWorkerProcess(id, env): forks the worker with the settings, its environment being
// process.env, then env, then NODE_UNIQUE_ID. An inspectPort of null throws
// ERR_SOCKET_BAD_PORT.
//
pub fn create_worker_process(rt: *Runtime, state: Value, id: f64, environment: Value) Thrown!Value {
    const cluster = try node_shared.state_get(rt, state, "cluster");
    const process = try node_shared.state_get(rt, state, "process");
    const settings = try node_shared.property(rt, cluster, "settings");
    const worker_environment = object.create_plain_object(rt);
    try ipc_channel.copy_own_enumerable(rt, worker_environment, try node_shared.property(rt, process, "env"));
    try ipc_channel.copy_own_enumerable(rt, worker_environment, environment);
    const id_text = try node_shared.to_string_value(rt, value_module.from_number(id));
    try node_shared.set_property(rt, worker_environment, "NODE_UNIQUE_ID", id_text);
    const exec_argv = try node_shared.array_copy(rt, try node_shared.property(rt, settings, "execArgv"));
    const inspect_port = try node_shared.property(rt, settings, "inspectPort");
    if (inspect_port == null_value) {
        const constructor = try node_shared.state_get(rt, state, "ERR_SOCKET_BAD_PORT");
        return node_shared.throw_node_error(rt, constructor, &.{ text(rt, "Port"), null_value, true_value });
    }
    // Departure: node adds --inspect-port here when the settings' execArgv turns on the
    // inspector, and jsn has no inspector.
    const options = object.create_plain_object(rt);
    try node_shared.set_property(rt, options, "cwd", try node_shared.property(rt, settings, "cwd"));
    try node_shared.set_property(rt, options, "env", worker_environment);
    try node_shared.set_property(rt, options, "serialization", try node_shared.property(rt, settings, "serialization"));
    try node_shared.set_property(rt, options, "silent", try node_shared.property(rt, settings, "silent"));
    try node_shared.set_property(rt, options, "windowsHide", try node_shared.property(rt, settings, "windowsHide"));
    try node_shared.set_property(rt, options, "execArgv", exec_argv);
    try node_shared.set_property(rt, options, "stdio", try node_shared.property(rt, settings, "stdio"));
    try node_shared.set_property(rt, options, "gid", try node_shared.property(rt, settings, "gid"));
    try node_shared.set_property(rt, options, "uid", try node_shared.property(rt, settings, "uid"));
    const fork = try node_shared.state_get(rt, state, "fork");
    return function.call(rt, fork, undefined_value, &.{
        try node_shared.property(rt, settings, "exec"),
        try node_shared.property(rt, settings, "args"),
        options,
    });
}

//
// removeWorker(worker): takes the worker out of cluster.workers, and once none is left
// (with no handle left, as node asserts) emits 'disconnect' on the intercom.
//
pub fn remove_worker(rt: *Runtime, state: Value, worker: Value) Thrown!void {
    const cluster = try node_shared.state_get(rt, state, "cluster");
    const workers = try node_shared.property(rt, cluster, "workers");
    const id = try node_shared.property(rt, worker, "id");
    _ = try object.delete(rt, workers, try conversions_key(rt, id));
    const object_global = try node_shared.read_global(rt, "Object");
    const keys = try node_shared.call_method(rt, object_global, "keys", &.{workers});
    if (try node_shared.array_length(rt, keys) == 0) {
        const intercom = try node_shared.state_get(rt, state, "intercom");
        _ = try node_shared.call_method(rt, intercom, "emit", &.{text(rt, "disconnect")});
    }
}

//
// Returns the property key a worker id names, as cluster.workers[worker.id] reads it.
//
pub fn conversions_key(rt: *Runtime, id: Value) Thrown!Value {
    const conversions = @import("../conversions.zig");
    return conversions.to_property_key(rt, id);
}

//
// removeHandlesForWorker(worker): each handle the worker held lets it go, and a handle no
// worker holds any more leaves the map. Server handles are never shared in jsn, so the map
// stays empty.
//
pub fn remove_handles_for_worker(rt: *Runtime, state: Value, worker: Value) Thrown!void {
    const handles = try node_shared.state_get(rt, state, "handles");
    const array_global = try node_shared.read_global(rt, "Array");
    const entries = try node_shared.call_method(rt, array_global, "from", &.{handles});
    const length = try node_shared.array_length(rt, entries);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const entry = try node_shared.array_at(rt, entries, index);
        const key = try node_shared.array_at(rt, entry, 0);
        const handle = try node_shared.array_at(rt, entry, 1);
        const removed = try node_shared.call_method(rt, handle, "remove", &.{worker});
        if (to_boolean(removed)) {
            _ = try node_shared.call_map(rt, handles, "delete", &.{key});
        }
    }
}

//
// cluster.fork(env): sets the primary up, forks a worker process with the next id, wraps it
// in a Worker, relays its messages to the cluster, follows its exit and disconnect, hands its
// internal messages to onmessage, emits 'fork' on the next tick and adds it to
// cluster.workers.
//
pub fn fork_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const cluster = try node_shared.state_get(rt, state, "cluster");
    const process = try node_shared.state_get(rt, state, "process");
    _ = try node_shared.call_method(rt, cluster, "setupPrimary", &.{});
    const id = value_module.to_number_unchecked(try node_shared.state_get(rt, state, "ids")) + 1;
    node_shared.state_set(rt, state, "ids", value_module.from_number(id));
    const worker_process = try create_worker_process(rt, state, id, argument(call, 0));
    const options = object.create_plain_object(rt);
    try node_shared.set_property(rt, options, "id", value_module.from_number(id));
    try node_shared.set_property(rt, options, "process", worker_process);
    const worker_class = try node_shared.state_get(rt, state, "Worker");
    const worker = try function.construct(rt, worker_class, &.{options}, worker_class);
    const on_message = make_closure(rt, cluster_message_body, "", 2, state, worker, undefined_value);
    _ = try node_shared.call_method(rt, worker, "on", &.{ text(rt, "message"), on_message });
    const on_exit = make_closure(rt, worker_exit_body, "", 2, state, worker, undefined_value);
    _ = try node_shared.call_method(rt, worker_process, "once", &.{ text(rt, "exit"), on_exit });
    const on_disconnect = make_closure(rt, worker_disconnect_event_body, "", 0, state, worker, undefined_value);
    _ = try node_shared.call_method(rt, worker_process, "once", &.{ text(rt, "disconnect"), on_disconnect });
    const onmessage = make_closure(rt, primary_onmessage_body, "onmessage", 2, state, undefined_value, undefined_value);
    _ = try node_shared.call_method(rt, worker_process, "on", &.{
        text(rt, "internalMessage"),
        make_internal(rt, state, worker, onmessage),
    });
    const emit_fork = make_closure(rt, emit_fork_body, "emitForkNT", 1, state, undefined_value, undefined_value);
    _ = try node_shared.call_method(rt, process, "nextTick", &.{ emit_fork, worker });
    const workers = try node_shared.property(rt, cluster, "workers");
    try object.set_property(rt, workers, try conversions_key(rt, try node_shared.property(rt, worker, "id")), worker);
    return worker;
}

//
// The worker's 'message' listener the primary adds: cluster.emit('message', this, message,
// handle).
//
pub fn cluster_message_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = define.slots_of(call.callee)[0];
    const cluster = try node_shared.state_get(rt, state, "cluster");
    _ = try node_shared.call_method(rt, cluster, "emit", &.{ text(rt, "message"), call.this, argument(call, 0), argument(call, 1) });
    return undefined_value;
}

//
// The worker process's 'exit' listener: a disconnected worker leaves the list with its
// handles; the worker is then dead, and 'exit' is emitted on it and on the cluster.
//
pub fn worker_exit_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = define.slots_of(call.callee)[0];
    const worker = define.slots_of(call.callee)[1];
    const cluster = try node_shared.state_get(rt, state, "cluster");
    const connected = try node_shared.call_method(rt, worker, "isConnected", &.{});
    if (!to_boolean(connected)) {
        try remove_handles_for_worker(rt, state, worker);
        try remove_worker(rt, state, worker);
    }
    try set_exited_after_disconnect(rt, worker);
    try node_shared.set_property(rt, worker, "state", text(rt, "dead"));
    _ = try node_shared.call_method(rt, worker, "emit", &.{ text(rt, "exit"), argument(call, 0), argument(call, 1) });
    _ = try node_shared.call_method(rt, cluster, "emit", &.{ text(rt, "exit"), worker, argument(call, 0), argument(call, 1) });
    return undefined_value;
}

//
// The worker process's 'disconnect' listener: its handles go, a dead worker leaves the
// list, and the worker is disconnected, with 'disconnect' emitted on it and on the cluster.
//
pub fn worker_disconnect_event_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = define.slots_of(call.callee)[0];
    const worker = define.slots_of(call.callee)[1];
    const cluster = try node_shared.state_get(rt, state, "cluster");
    try remove_handles_for_worker(rt, state, worker);
    const dead = try node_shared.call_method(rt, worker, "isDead", &.{});
    if (to_boolean(dead)) {
        try remove_worker(rt, state, worker);
    }
    try set_exited_after_disconnect(rt, worker);
    try node_shared.set_property(rt, worker, "state", text(rt, "disconnected"));
    _ = try node_shared.call_method(rt, worker, "emit", &.{text(rt, "disconnect")});
    _ = try node_shared.call_method(rt, cluster, "emit", &.{ text(rt, "disconnect"), worker });
    return undefined_value;
}

//
// worker.exitedAfterDisconnect = !!worker.exitedAfterDisconnect.
//
pub fn set_exited_after_disconnect(rt: *Runtime, worker: Value) Thrown!void {
    const held = try node_shared.property(rt, worker, "exitedAfterDisconnect");
    try node_shared.set_property(rt, worker, "exitedAfterDisconnect", if (to_boolean(held)) true_value else false_value);
}

//
// emitForkNT(worker): cluster.emit('fork', worker).
//
pub fn emit_fork_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = define.slots_of(call.callee)[0];
    const cluster = try node_shared.state_get(rt, state, "cluster");
    _ = try node_shared.call_method(rt, cluster, "emit", &.{ text(rt, "fork"), argument(call, 0) });
    return undefined_value;
}

//
// cluster.disconnect(cb): with no workers the intercom's 'disconnect' comes on the next
// tick; otherwise each connected worker disconnects. cb waits for the intercom's
// 'disconnect'.
//
pub fn cluster_disconnect_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const cluster = try node_shared.state_get(rt, state, "cluster");
    const process = try node_shared.state_get(rt, state, "process");
    const intercom = try node_shared.state_get(rt, state, "intercom");
    const object_global = try node_shared.read_global(rt, "Object");
    const workers = try node_shared.call_method(rt, object_global, "values", &.{try node_shared.property(rt, cluster, "workers")});
    const length = try node_shared.array_length(rt, workers);
    if (length == 0) {
        const emit_later = make_closure(rt, intercom_disconnect_body, "", 0, state, undefined_value, undefined_value);
        _ = try node_shared.call_method(rt, process, "nextTick", &.{emit_later});
    } else {
        var index: u64 = 0;
        while (index < length) : (index += 1) {
            const worker = try node_shared.array_at(rt, workers, index);
            const connected = try node_shared.call_method(rt, worker, "isConnected", &.{});
            if (to_boolean(connected)) {
                _ = try node_shared.call_method(rt, worker, "disconnect", &.{});
            }
        }
    }
    const callback = argument(call, 0);
    if (object.is_callable(callback)) {
        _ = try node_shared.call_method(rt, intercom, "once", &.{ text(rt, "disconnect"), callback });
    }
    return undefined_value;
}

//
// The tick cluster.disconnect queues with no workers: intercom.emit('disconnect').
//
pub fn intercom_disconnect_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = define.slots_of(call.callee)[0];
    const intercom = try node_shared.state_get(rt, state, "intercom");
    _ = try node_shared.call_method(rt, intercom, "emit", &.{text(rt, "disconnect")});
    return undefined_value;
}

//
// The primary's onmessage(message, handle), with the worker as this: methodMessageMapping
// picks close, exitedAfterDisconnect, listening, online or queryServer by message.act.
//
pub fn primary_onmessage_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = define.slots_of(call.callee)[0];
    const worker = call.this;
    const message = argument(call, 0);
    const act = try node_shared.property(rt, message, "act");
    if (is_text(rt, act, "close")) {
        try primary_close(rt, state, worker, message);
    } else if (is_text(rt, act, "exitedAfterDisconnect")) {
        try node_shared.set_property(rt, worker, "exitedAfterDisconnect", true_value);
        const reply = object.create_plain_object(rt);
        try node_shared.set_property(rt, reply, "ack", try node_shared.property(rt, message, "seq"));
        _ = try primary_send(rt, state, worker, reply, undefined_value, undefined_value);
    } else if (is_text(rt, act, "listening")) {
        try primary_listening(rt, state, worker, message);
    } else if (is_text(rt, act, "online")) {
        const cluster = try node_shared.state_get(rt, state, "cluster");
        try node_shared.set_property(rt, worker, "state", text(rt, "online"));
        _ = try node_shared.call_method(rt, worker, "emit", &.{text(rt, "online")});
        _ = try node_shared.call_method(rt, cluster, "emit", &.{ text(rt, "online"), worker });
    } else if (is_text(rt, act, "queryServer")) {
        try primary_query_server(rt, state, worker, message);
    }
    return undefined_value;
}

//
// queryServer(worker, message). Departure: node makes a RoundRobinHandle or SharedHandle
// for the address and sends the worker the listening handle or its socket name; jsn's
// channel cannot send a handle, so a worker that is not disconnecting gets UV_ENOTSUP for
// the key node builds, which its listen reports as an error.
//
pub fn primary_query_server(rt: *Runtime, state: Value, worker: Value, message: Value) Thrown!void {
    if (to_boolean(try node_shared.property(rt, worker, "exitedAfterDisconnect"))) {
        return;
    }
    const key = try node_shared.call_method(rt, try node_shared.read_global(rt, "Array"), "of", &.{
        try node_shared.property(rt, message, "address"),
        try node_shared.property(rt, message, "port"),
        try node_shared.property(rt, message, "addressType"),
        try node_shared.property(rt, message, "fd"),
    });
    var key_text = try node_shared.call_method(rt, key, "join", &.{text(rt, ":")});
    const port = try node_shared.property(rt, message, "port");
    if (value_module.is_number(port) and value_module.to_number_unchecked(port) == 0) {
        const index_text = try node_shared.to_string_value(rt, try node_shared.property(rt, message, "index"));
        const joined = try node_shared.call_method(rt, key_text, "concat", &.{ text(rt, ":"), index_text });
        key_text = joined;
    }
    const reply = object.create_plain_object(rt);
    try node_shared.set_property(rt, reply, "errno", value_module.from_number(uv_enotsup));
    try node_shared.set_property(rt, reply, "key", key_text);
    try node_shared.set_property(rt, reply, "ack", try node_shared.property(rt, message, "seq"));
    try node_shared.set_property(rt, reply, "data", try node_shared.property(rt, message, "data"));
    _ = try primary_send(rt, state, worker, reply, undefined_value, undefined_value);
}

//
// listening(worker, message): the worker is listening, and 'listening' is emitted on it and
// on the cluster with the address.
//
pub fn primary_listening(rt: *Runtime, state: Value, worker: Value, message: Value) Thrown!void {
    const cluster = try node_shared.state_get(rt, state, "cluster");
    const info = object.create_plain_object(rt);
    for ([_][]const u8{ "addressType", "address", "port", "fd" }) |name| {
        try node_shared.set_property(rt, info, name, try node_shared.property(rt, message, name));
    }
    try node_shared.set_property(rt, worker, "state", text(rt, "listening"));
    _ = try node_shared.call_method(rt, worker, "emit", &.{ text(rt, "listening"), info });
    _ = try node_shared.call_method(rt, cluster, "emit", &.{ text(rt, "listening"), worker, info });
}

//
// close(worker, message): the handle the key names lets the worker go.
//
pub fn primary_close(rt: *Runtime, state: Value, worker: Value, message: Value) Thrown!void {
    const handles = try node_shared.state_get(rt, state, "handles");
    const key = try node_shared.property(rt, message, "key");
    const handle = try node_shared.call_map(rt, handles, "get", &.{key});
    if (to_boolean(handle)) {
        const removed = try node_shared.call_method(rt, handle, "remove", &.{worker});
        if (to_boolean(removed)) {
            _ = try node_shared.call_map(rt, handles, "delete", &.{key});
        }
    }
}

//
// send(worker, message, handle, cb): sendHelper on the worker's process.
//
pub fn primary_send(rt: *Runtime, state: Value, worker: Value, message: Value, handle: Value, callback: Value) Thrown!Value {
    const process = try node_shared.property(rt, worker, "process");
    return send_helper(rt, state, process, message, handle, callback);
}

//
// The primary's Worker.prototype.disconnect(): the worker is told to disconnect, leaves
// the list with its handles, and is returned.
//
pub fn primary_worker_disconnect_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try node_shared.set_property(rt, call.this, "exitedAfterDisconnect", true_value);
    const message = object.create_plain_object(rt);
    try node_shared.set_property(rt, message, "act", text(rt, "disconnect"));
    _ = try primary_send(rt, state, call.this, message, undefined_value, undefined_value);
    try remove_handles_for_worker(rt, state, call.this);
    try remove_worker(rt, state, call.this);
    return call.this;
}

//
// The primary's Worker.prototype.destroy(signo): kills the process with the signal, or
// SIGTERM.
//
pub fn primary_worker_destroy_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    var signal = argument(call, 0);
    if (!to_boolean(signal)) {
        signal = text(rt, "SIGTERM");
    }
    const process = try node_shared.property(rt, call.this, "process");
    _ = try node_shared.call_method(rt, process, "kill", &.{signal});
    return undefined_value;
}

// ---------------------------------------------------------------------------------------
// lib/internal/cluster/child.js
// ---------------------------------------------------------------------------------------

//
// Makes the worker's cluster: an EventEmitter with isWorker, isPrimary, worker, Worker,
// _setupWorker and _getServer, and the Worker prototype's worker disconnect and destroy.
//
pub fn make_child_cluster(rt: *Runtime, state: Value) Thrown!Value {
    const emitter = try node_shared.state_get(rt, state, "EventEmitter");
    const cluster = try function.construct(rt, emitter, &.{}, emitter);
    node_shared.state_set(rt, state, "cluster", cluster);
    try node_shared.set_property(rt, cluster, "isWorker", true_value);
    // Departure: node sets the deprecated alias isMaster here.
    try node_shared.set_property(rt, cluster, "isPrimary", false_value);
    try node_shared.set_property(rt, cluster, "worker", null_value);
    try node_shared.set_property(rt, cluster, "Worker", try node_shared.state_get(rt, state, "Worker"));
    const setup = node_shared.make_plain_function(rt, setup_worker_body, "", 0, state);
    try node_shared.set_property(rt, cluster, "_setupWorker", setup);
    const get_server = node_shared.make_plain_function(rt, get_server_body, "", 3, state);
    try node_shared.set_property(rt, cluster, "_getServer", get_server);
    const worker = try node_shared.state_get(rt, state, "Worker");
    const prototype = try node_shared.property(rt, worker, "prototype");
    define_method(rt, prototype, "disconnect", child_worker_disconnect_body, 0, state);
    define_method(rt, prototype, "destroy", child_worker_destroy_body, 0, state);
    return cluster;
}

//
// cluster._setupWorker(): makes the worker for this process, online, with the id
// NODE_UNIQUE_ID gives; an unexpected disconnect from the primary ends the process; the
// primary's internal messages go to onmessage; and the primary hears 'online'.
//
pub fn setup_worker_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const cluster = try node_shared.state_get(rt, state, "cluster");
    const process = try node_shared.state_get(rt, state, "process");
    const environment = try node_shared.property(rt, process, "env");
    const unique = try node_shared.property(rt, environment, "NODE_UNIQUE_ID");
    const id = try to_int32(rt, value_module.from_number(try to_number(rt, unique)));
    const options = object.create_plain_object(rt);
    try node_shared.set_property(rt, options, "id", value_module.from_number(id));
    try node_shared.set_property(rt, options, "process", process);
    try node_shared.set_property(rt, options, "state", text(rt, "online"));
    const worker_class = try node_shared.state_get(rt, state, "Worker");
    const worker = try function.construct(rt, worker_class, &.{options}, worker_class);
    try node_shared.set_property(rt, cluster, "worker", worker);
    const on_disconnect = make_closure(rt, child_process_disconnect_body, "", 0, state, worker, undefined_value);
    _ = try node_shared.call_method(rt, process, "once", &.{ text(rt, "disconnect"), on_disconnect });
    const onmessage = make_closure(rt, child_onmessage_body, "onmessage", 2, state, worker, undefined_value);
    _ = try node_shared.call_method(rt, process, "on", &.{
        text(rt, "internalMessage"),
        make_internal(rt, state, worker, onmessage),
    });
    const online = object.create_plain_object(rt);
    try node_shared.set_property(rt, online, "act", text(rt, "online"));
    _ = try child_send(rt, state, online, undefined_value);
    return undefined_value;
}

//
// The worker process's 'disconnect' listener: the worker emits 'disconnect', and a
// disconnect it did not ask for ends the process with kNoFailure.
//
pub fn child_process_disconnect_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = define.slots_of(call.callee)[0];
    const worker = define.slots_of(call.callee)[1];
    _ = try node_shared.call_method(rt, worker, "emit", &.{text(rt, "disconnect")});
    if (!to_boolean(try node_shared.property(rt, worker, "exitedAfterDisconnect"))) {
        const process = try node_shared.state_get(rt, state, "process");
        _ = try node_shared.call_method(rt, process, "exit", &.{value_module.from_number(no_failure)});
    }
    return undefined_value;
}

//
// The worker's onmessage(message, handle): a new round-robin connection goes to
// onconnection, and the primary's 'disconnect' runs _disconnect as primary-initiated.
//
pub fn child_onmessage_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = define.slots_of(call.callee)[0];
    const worker = define.slots_of(call.callee)[1];
    const message = argument(call, 0);
    const act = try node_shared.property(rt, message, "act");
    if (is_text(rt, act, "newconn")) {
        try child_onconnection(rt, state, message, argument(call, 1));
    } else if (is_text(rt, act, "disconnect")) {
        try child_disconnect(rt, state, worker, true);
    }
    return undefined_value;
}

//
// cluster._getServer(obj, options, cb): asks the primary for the server the options name,
// with the next index for its address, and hands the reply to shared or rr; once obj
// listens, the primary hears 'listening' with the port.
//
pub fn get_server_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const process = try node_shared.state_get(rt, state, "process");
    const server = argument(call, 0);
    const options = argument(call, 1);
    const callback = argument(call, 2);
    var address = try node_shared.property(rt, options, "address");
    const port = try node_shared.property(rt, options, "port");
    const port_number = try to_number(rt, port);
    if (port_number < 0 and value_module.is_string(address) and rt.platform.os != .windows) {
        const path = try node_shared.state_get(rt, state, "path");
        address = try node_shared.call_method(rt, path, "resolve", &.{address});
    }
    const parts = try node_shared.call_method(rt, try node_shared.read_global(rt, "Array"), "of", &.{
        address,
        port,
        try node_shared.property(rt, options, "addressType"),
        try node_shared.property(rt, options, "fd"),
    });
    const indexes_key = try node_shared.call_method(rt, parts, "join", &.{text(rt, ":")});
    const indexes = try node_shared.state_get(rt, state, "indexes");
    var index_set = try node_shared.call_map(rt, indexes, "get", &.{indexes_key});
    if (index_set == undefined_value) {
        index_set = object.create_plain_object(rt);
        try node_shared.set_property(rt, index_set, "nextIndex", value_module.from_number(0));
        try node_shared.set_property(rt, index_set, "set", try make_set(rt));
        _ = try node_shared.call_map(rt, indexes, "set", &.{ indexes_key, index_set });
    }
    const next_index = try node_shared.property(rt, index_set, "nextIndex");
    try node_shared.set_property(rt, index_set, "nextIndex", value_module.from_number(value_module.to_number_unchecked(next_index) + 1));
    _ = try node_shared.call_method(rt, try node_shared.property(rt, index_set, "set"), "add", &.{next_index});
    const message = object.create_plain_object(rt);
    try node_shared.set_property(rt, message, "act", text(rt, "queryServer"));
    try node_shared.set_property(rt, message, "index", next_index);
    try node_shared.set_property(rt, message, "data", null_value);
    try ipc_channel.copy_own_enumerable(rt, message, options);
    try node_shared.set_property(rt, message, "address", address);
    const get_data = try node_shared.property(rt, server, "_getServerData");
    if (to_boolean(get_data)) {
        try node_shared.set_property(rt, message, "data", try function.call(rt, get_data, server, &.{}));
    }
    const context = object.create_object(rt, null_value);
    try node_shared.set_property(rt, context, "server", server);
    try node_shared.set_property(rt, context, "callback", callback);
    try node_shared.set_property(rt, context, "indexesKey", indexes_key);
    try node_shared.set_property(rt, context, "index", next_index);
    try node_shared.set_property(rt, context, "message", message);
    try node_shared.set_property(rt, context, "options", options);
    const on_reply = make_closure(rt, get_server_reply_body, "", 2, state, context, undefined_value);
    _ = try child_send(rt, state, message, on_reply);
    const on_listening = make_closure(rt, get_server_listening_body, "", 0, state, context, undefined_value);
    _ = try node_shared.call_method(rt, server, "once", &.{ text(rt, "listening"), on_listening });
    _ = process;
    return undefined_value;
}

//
// The reply to queryServer: obj takes the reply's data, then a handle in the reply makes a
// shared listen socket, and none a round-robin server.
//
pub fn get_server_reply_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = define.slots_of(call.callee)[0];
    const context = define.slots_of(call.callee)[1];
    const reply = argument(call, 0);
    const handle = argument(call, 1);
    const server = try node_shared.property(rt, context, "server");
    const set_data = try node_shared.property(rt, server, "_setServerData");
    if (object.is_callable(set_data)) {
        _ = try function.call(rt, set_data, server, &.{try node_shared.property(rt, reply, "data")});
    }
    if (to_boolean(handle)) {
        try child_shared(rt, state, context, reply, handle);
    } else {
        try child_rr(rt, state, context, reply);
    }
    return undefined_value;
}

//
// obj's 'listening' listener: unless the server was already closed, the worker is listening
// and the primary hears it with the port obj's address gives.
//
pub fn get_server_listening_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = define.slots_of(call.callee)[0];
    const context = define.slots_of(call.callee)[1];
    const indexes = try node_shared.state_get(rt, state, "indexes");
    const indexes_key = try node_shared.property(rt, context, "indexesKey");
    if (try node_shared.call_map(rt, indexes, "has", &.{indexes_key}) != true_value) {
        return undefined_value;
    }
    const cluster = try node_shared.state_get(rt, state, "cluster");
    const worker = try node_shared.property(rt, cluster, "worker");
    try node_shared.set_property(rt, worker, "state", text(rt, "listening"));
    const server = try node_shared.property(rt, context, "server");
    const address = try node_shared.call_method(rt, server, "address", &.{});
    const message = try node_shared.property(rt, context, "message");
    try node_shared.set_property(rt, message, "act", text(rt, "listening"));
    var port = undefined_value;
    if (value_module.is_object(address)) {
        port = try node_shared.property(rt, address, "port");
    }
    if (!to_boolean(port)) {
        port = try node_shared.property(rt, try node_shared.property(rt, context, "options"), "port");
    }
    try node_shared.set_property(rt, message, "port", port);
    _ = try child_send(rt, state, message, undefined_value);
    return undefined_value;
}

//
// removeIndexesKey(indexesKey, index): the index leaves its set, and an empty set leaves
// the map.
//
pub fn remove_indexes_key(rt: *Runtime, state: Value, indexes_key: Value, index: Value) Thrown!void {
    const indexes = try node_shared.state_get(rt, state, "indexes");
    const index_set = try node_shared.call_map(rt, indexes, "get", &.{indexes_key});
    if (!to_boolean(index_set)) {
        return;
    }
    const set = try node_shared.property(rt, index_set, "set");
    _ = try node_shared.call_method(rt, set, "delete", &.{index});
    const size = try node_shared.property(rt, set, "size");
    if (value_module.is_number(size) and value_module.to_number_unchecked(size) == 0) {
        _ = try node_shared.call_map(rt, indexes, "delete", &.{indexes_key});
    }
}

//
// shared(message, { handle, indexesKey, index }, cb): the handle's close tells the primary,
// forgets the handle and its index before closing it, and cb gets the reply's errno and
// the handle.
//
pub fn child_shared(rt: *Runtime, state: Value, context: Value, reply: Value, handle: Value) Thrown!void {
    const key = try node_shared.property(rt, reply, "key");
    const close = try node_shared.property(rt, handle, "close");
    try node_shared.set_property(rt, context, "key", key);
    try node_shared.set_property(rt, context, "handle", handle);
    try node_shared.set_property(rt, context, "originalClose", close);
    const patched = make_closure(rt, shared_close_body, "", 0, state, context, undefined_value);
    try node_shared.set_property(rt, handle, "close", patched);
    const handles = try node_shared.state_get(rt, state, "handles");
    _ = try node_shared.call_map(rt, handles, "set", &.{ key, handle });
    const callback = try node_shared.property(rt, context, "callback");
    _ = try function.call(rt, callback, undefined_value, &.{ try node_shared.property(rt, reply, "errno"), handle });
}

//
// The close a shared handle gets: tells the primary, forgets the handle and its index,
// then closes it with the original close.
//
pub fn shared_close_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = define.slots_of(call.callee)[0];
    const context = define.slots_of(call.callee)[1];
    const key = try node_shared.property(rt, context, "key");
    const message = object.create_plain_object(rt);
    try node_shared.set_property(rt, message, "act", text(rt, "close"));
    try node_shared.set_property(rt, message, "key", key);
    _ = try child_send(rt, state, message, undefined_value);
    const handles = try node_shared.state_get(rt, state, "handles");
    _ = try node_shared.call_map(rt, handles, "delete", &.{key});
    try remove_indexes_key(rt, state, try node_shared.property(rt, context, "indexesKey"), try node_shared.property(rt, context, "index"));
    const close = try node_shared.property(rt, context, "originalClose");
    return function.call(rt, close, try node_shared.property(rt, context, "handle"), call.arguments);
}

//
// rr(message, { indexesKey, index }, cb): an errno goes to cb with no handle; otherwise cb
// gets a faux handle whose ref keeps an interval timer running, whose close tells the
// primary and forgets the key, and whose getsockname gives the reply's socket name.
//
pub fn child_rr(rt: *Runtime, state: Value, context: Value, reply: Value) Thrown!void {
    const callback = try node_shared.property(rt, context, "callback");
    const errno = try node_shared.property(rt, reply, "errno");
    if (to_boolean(errno)) {
        _ = try function.call(rt, callback, undefined_value, &.{ errno, null_value });
        return;
    }
    try node_shared.set_property(rt, context, "key", try node_shared.property(rt, reply, "key"));
    try node_shared.set_property(rt, context, "fakeHandle", null_value);
    try node_shared.set_property(rt, context, "reply", reply);
    const handle = object.create_plain_object(rt);
    try node_shared.set_property(rt, handle, "close", make_closure(rt, rr_close_body, "close", 0, state, context, undefined_value));
    try node_shared.set_property(rt, handle, "listen", make_closure(rt, rr_listen_body, "listen", 1, state, context, undefined_value));
    try node_shared.set_property(rt, handle, "ref", make_closure(rt, rr_ref_body, "ref", 0, state, context, undefined_value));
    try node_shared.set_property(rt, handle, "unref", make_closure(rt, rr_unref_body, "unref", 0, state, context, undefined_value));
    _ = try node_shared.call_method(rt, handle, "ref", &.{});
    if (to_boolean(try node_shared.property(rt, reply, "sockname"))) {
        try node_shared.set_property(rt, handle, "getsockname", make_closure(rt, rr_getsockname_body, "getsockname", 1, state, context, undefined_value));
    }
    const handles = try node_shared.state_get(rt, state, "handles");
    _ = try node_shared.call_map(rt, handles, "set", &.{ try node_shared.property(rt, context, "key"), handle });
    _ = try function.call(rt, callback, undefined_value, &.{ value_module.from_number(0), handle });
}

//
// The faux handle's ref: fakeHandle ||= setInterval(noop, TIMEOUT_MAX).
//
pub fn rr_ref_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const context = define.slots_of(call.callee)[1];
    if (to_boolean(try node_shared.property(rt, context, "fakeHandle"))) {
        return undefined_value;
    }
    const set_interval = try node_shared.read_global(rt, "setInterval");
    const noop = define.create_function(rt, noop_body, text(rt, ""), 0);
    const timer = try function.call(rt, set_interval, undefined_value, &.{ noop, value_module.from_number(timeout_max) });
    try node_shared.set_property(rt, context, "fakeHandle", timer);
    return undefined_value;
}

//
// The faux handle's unref: clears the interval timer.
//
pub fn rr_unref_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const context = define.slots_of(call.callee)[1];
    const timer = try node_shared.property(rt, context, "fakeHandle");
    if (to_boolean(timer)) {
        const clear_interval = try node_shared.read_global(rt, "clearInterval");
        _ = try function.call(rt, clear_interval, undefined_value, &.{timer});
        try node_shared.set_property(rt, context, "fakeHandle", null_value);
    }
    return undefined_value;
}

//
// The faux handle's listen(backlog): 0, as node's TODO leaves it.
//
pub fn rr_listen_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    _ = call;
    return value_module.from_number(0);
}

//
// The faux handle's close: once, unrefs, tells the primary and forgets the key and index.
//
pub fn rr_close_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = define.slots_of(call.callee)[0];
    const context = define.slots_of(call.callee)[1];
    const key = try node_shared.property(rt, context, "key");
    if (key == undefined_value) {
        return undefined_value;
    }
    _ = try rr_unref_body(rt, call);
    const message = object.create_plain_object(rt);
    try node_shared.set_property(rt, message, "act", text(rt, "close"));
    try node_shared.set_property(rt, message, "key", key);
    _ = try child_send(rt, state, message, undefined_value);
    const handles = try node_shared.state_get(rt, state, "handles");
    _ = try node_shared.call_map(rt, handles, "delete", &.{key});
    try remove_indexes_key(rt, state, try node_shared.property(rt, context, "indexesKey"), try node_shared.property(rt, context, "index"));
    try node_shared.set_property(rt, context, "key", undefined_value);
    return undefined_value;
}

//
// The faux handle's getsockname(out): copies the reply's socket name while the key holds.
//
pub fn rr_getsockname_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const context = define.slots_of(call.callee)[1];
    if (to_boolean(try node_shared.property(rt, context, "key"))) {
        const reply = try node_shared.property(rt, context, "reply");
        try ipc_channel.copy_own_enumerable(rt, argument(call, 0), try node_shared.property(rt, reply, "sockname"));
    }
    return value_module.from_number(0);
}

//
// A function that does nothing, node's FunctionPrototype noop.
//
pub fn noop_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    _ = call;
    return undefined_value;
}

//
// onconnection(message, handle): a connection for a server this worker holds is accepted
// unless the server is at maxConnections; the primary hears which, and the server gets the
// connection or the handle is closed.
//
pub fn child_onconnection(rt: *Runtime, state: Value, message: Value, handle: Value) Thrown!void {
    const key = try node_shared.property(rt, message, "key");
    const handles = try node_shared.state_get(rt, state, "handles");
    const server = try node_shared.call_map(rt, handles, "get", &.{key});
    // Departure: node also refuses the connection when the server that owns the handle,
    // handle[owner_symbol], is at maxConnections; jsn's handles have no owner, since
    // node:net does not take server handles from the primary.
    const accepted = server != undefined_value;
    const reply = object.create_plain_object(rt);
    try node_shared.set_property(rt, reply, "ack", try node_shared.property(rt, message, "seq"));
    try node_shared.set_property(rt, reply, "accepted", if (accepted) true_value else false_value);
    _ = try child_send(rt, state, reply, undefined_value);
    if (accepted) {
        _ = try node_shared.call_method(rt, server, "onconnection", &.{ value_module.from_number(0), handle });
    } else if (to_boolean(handle)) {
        _ = try node_shared.call_method(rt, handle, "close", &.{});
    }
}

//
// send(message, cb) of child.js: sendHelper on this process, with no handle.
//
pub fn child_send(rt: *Runtime, state: Value, message: Value, callback: Value) Thrown!Value {
    const process = try node_shared.state_get(rt, state, "process");
    return send_helper(rt, state, process, message, null_value, callback);
}

//
// _disconnect(primaryInitiated), with the worker as this: the worker has exited after
// disconnect; each handle closes; once all have closed the process disconnects, at once
// when the primary asked, otherwise after the primary acknowledges exitedAfterDisconnect.
//
pub fn child_disconnect(rt: *Runtime, state: Value, worker: Value, primary_initiated: bool) Thrown!void {
    try node_shared.set_property(rt, worker, "exitedAfterDisconnect", true_value);
    const counter = object.create_object(rt, null_value);
    try node_shared.set_property(rt, counter, "waitingCount", value_module.from_number(1));
    try node_shared.set_property(rt, counter, "primaryInitiated", if (primary_initiated) true_value else false_value);
    const check = make_closure(rt, check_waiting_count_body, "checkWaitingCount", 0, state, counter, undefined_value);
    const handles = try node_shared.state_get(rt, state, "handles");
    const array_global = try node_shared.read_global(rt, "Array");
    const values = try node_shared.call_method(rt, array_global, "from", &.{try node_shared.call_map(rt, handles, "values", &.{})});
    const length = try node_shared.array_length(rt, values);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const handle = try node_shared.array_at(rt, values, index);
        const count = try node_shared.property(rt, counter, "waitingCount");
        try node_shared.set_property(rt, counter, "waitingCount", value_module.from_number(value_module.to_number_unchecked(count) + 1));
        // Departure: node closes the handle's owner, handle[owner_symbol], when it has
        // one; jsn's handles have no owner, so the handle itself closes.
        _ = try node_shared.call_method(rt, handle, "close", &.{check});
    }
    _ = try node_shared.call_map(rt, handles, "clear", &.{});
    _ = try function.call(rt, check, undefined_value, &.{});
}

//
// checkWaitingCount of _disconnect: the last count disconnects the process, after the
// primary acknowledges exitedAfterDisconnect unless the primary asked.
//
pub fn check_waiting_count_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = define.slots_of(call.callee)[0];
    const counter = define.slots_of(call.callee)[1];
    const count = value_module.to_number_unchecked(try node_shared.property(rt, counter, "waitingCount")) - 1;
    try node_shared.set_property(rt, counter, "waitingCount", value_module.from_number(count));
    if (count != 0) {
        return undefined_value;
    }
    const process = try node_shared.state_get(rt, state, "process");
    if (try node_shared.property(rt, counter, "primaryInitiated") == true_value) {
        _ = try node_shared.call_method(rt, process, "disconnect", &.{});
    } else {
        const message = object.create_plain_object(rt);
        try node_shared.set_property(rt, message, "act", text(rt, "exitedAfterDisconnect"));
        const then_disconnect = make_closure(rt, process_disconnect_body, "", 0, state, undefined_value, undefined_value);
        _ = try child_send(rt, state, message, then_disconnect);
    }
    return undefined_value;
}

//
// () => process.disconnect().
//
pub fn process_disconnect_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = define.slots_of(call.callee)[0];
    const process = try node_shared.state_get(rt, state, "process");
    _ = try node_shared.call_method(rt, process, "disconnect", &.{});
    return undefined_value;
}

//
// () => process.exit(kNoFailure).
//
pub fn process_exit_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = define.slots_of(call.callee)[0];
    const process = try node_shared.state_get(rt, state, "process");
    _ = try node_shared.call_method(rt, process, "exit", &.{value_module.from_number(no_failure)});
    return undefined_value;
}

//
// The worker's Worker.prototype.disconnect(): unless already disconnecting or destroying,
// the worker is disconnecting and runs _disconnect. Returns the worker.
//
pub fn child_worker_disconnect_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const worker_state = try node_shared.property(rt, call.this, "state");
    if (!is_text(rt, worker_state, "disconnecting") and !is_text(rt, worker_state, "destroying")) {
        try node_shared.set_property(rt, call.this, "state", text(rt, "disconnecting"));
        try child_disconnect(rt, state, call.this, false);
    }
    return call.this;
}

//
// The worker's Worker.prototype.destroy(): once, the worker has exited after disconnect; a
// disconnected process exits now, a connected one tells the primary, disconnects once it
// acknowledges, and exits on the disconnect.
//
pub fn child_worker_destroy_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const process = try node_shared.state_get(rt, state, "process");
    if (is_text(rt, try node_shared.property(rt, call.this, "state"), "destroying")) {
        return undefined_value;
    }
    try node_shared.set_property(rt, call.this, "exitedAfterDisconnect", true_value);
    const connected = try node_shared.call_method(rt, call.this, "isConnected", &.{});
    if (!to_boolean(connected)) {
        _ = try node_shared.call_method(rt, process, "exit", &.{value_module.from_number(no_failure)});
        return undefined_value;
    }
    try node_shared.set_property(rt, call.this, "state", text(rt, "destroying"));
    const message = object.create_plain_object(rt);
    try node_shared.set_property(rt, message, "act", text(rt, "exitedAfterDisconnect"));
    const then_disconnect = make_closure(rt, process_disconnect_body, "", 0, state, undefined_value, undefined_value);
    _ = try child_send(rt, state, message, then_disconnect);
    const then_exit = make_closure(rt, process_exit_body, "", 0, state, undefined_value, undefined_value);
    _ = try node_shared.call_method(rt, process, "once", &.{ text(rt, "disconnect"), then_exit });
    return undefined_value;
}

// ---------------------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------------------

//
// Defines a method on a prototype as worker.js, primary.js and child.js do, by assignment,
// so it is an enumerable data property.
//
pub fn define_method(
    rt: *Runtime,
    prototype: Value,
    name: []const u8,
    comptime body: define.NativeBody,
    length: u32,
    state: Value,
) void {
    _ = node_shared.define_method_on(rt, prototype, name, body, length, state, true);
}

//
// Returns `value | 0`.
//
pub fn to_int32(rt: *Runtime, value: Value) Thrown!f64 {
    const conversions = @import("../conversions.zig");
    return @floatFromInt(try conversions.to_int32(rt, value));
}

//
// Returns `+value`.
//
pub fn to_number(rt: *Runtime, value: Value) Thrown!f64 {
    const conversions = @import("../conversions.zig");
    return conversions.to_number(rt, value);
}

//
// Makes an empty Set, node's SafeSet.
//
pub fn make_set(rt: *Runtime) Thrown!Value {
    const set_global = try node_shared.read_global(rt, "Set");
    return function.construct(rt, set_global, &.{}, set_global);
}

test {
    _ = @import("node-cluster.test.zig");
}
