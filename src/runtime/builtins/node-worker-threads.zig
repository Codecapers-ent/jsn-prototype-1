//
// Implements node:worker_threads in Zig, as node's lib/worker_threads.js from Node v26.15.0
// gives it to the main thread, with the parts of lib/internal/worker.js and
// lib/internal/worker/messaging.js it exports: isInternalThread, isMainThread, threadId and
// threadName from the worker binding of the main thread, resourceLimits ({} on the main
// thread), SHARE_ENV, setEnvironmentData and getEnvironmentData over the process's one
// environment data Map, parentPort and workerData (null), postMessageToThread, and the
// lazy locks. MessagePort, MessageChannel, BroadcastChannel, markAsUncloneable,
// moveMessagePortToContext and receiveMessageOnPort are the ones
// node:internal/globals/messaging (node-messaging.zig) makes, so the classes are the
// globals themselves, and markAsUntransferable and isMarkedAsUntransferable are
// node:internal/buffer's, so a mark made through either module is seen by both and by
// structuredClone.
//
// Worker is node-worker.zig's, which runs each worker as a process of the same executable
// with the module the compiler compiled in for its filename; in such a process this module
// gives the worker's isMainThread, threadId, threadName, resourceLimits, parentPort and
// workerData, as worker_thread.js sets them (docs/worker-threads.md). No worker registers a
// port in threadsPorts, so postMessageToThread finds none for another thread. Departures,
// which docs/node-modules.md lists: postMessageToThread settles its promise in a
// microtask, where node waits with Atomics.waitAsync and is woken by a task of V8's
// platform, which node runs in the event loop's poll phase; and locks is a plain data
// property, which is what node's lazy accessor has become by the time a program can read
// the module. node-modules.zig evaluates the module by calling evaluate_worker_threads
// here.
//

const std = @import("std");
const runtime_module = @import("../runtime.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const function = @import("../function.zig");
const ipc_channel = @import("node-ipc-channel.zig");
const node_modules = @import("node-modules.zig");
const node_shared = @import("node-shared.zig");
const node_worker = @import("node-worker.zig");
const object = @import("../object.zig");
const promise = @import("../promise.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const symbol_builtins = @import("symbol.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const attribute = property_table.attribute;
const undefined_value = value_module.undefined_value;
const null_value = value_module.null_value;

//
// The main thread's id, node's threadId binding value there.
//
pub const main_thread_id: f64 = 0;

//
// messaging.js's response codes, which the receiving side stores in the shared memory's
// result slot.
//
pub const result_delivered: f64 = 0;
pub const result_no_listeners: f64 = 1;
pub const result_listener_error: f64 = 2;

//
// What a postMessageToThread call waits for: the response its message got, or, for a
// timeout that rounds to no time, Atomics.waitAsync's synchronous "timed-out".
//
pub const timed_out: f64 = -1;

//
// The names node:worker_threads exports, in the order lib/worker_threads.js puts them in
// module.exports, with locks last, as defineLazyProperties adds it after the object literal.
//
pub const export_names = [_][]const u8{
    "isInternalThread", "isMainThread",     "MessagePort",
    "MessageChannel",   "markAsUncloneable", "markAsUntransferable",
    "isMarkedAsUntransferable", "moveMessagePortToContext", "receiveMessageOnPort",
    "resourceLimits",   "postMessageToThread", "threadId",
    "threadName",       "SHARE_ENV",        "Worker",
    "parentPort",       "workerData",       "BroadcastChannel",
    "setEnvironmentData", "getEnvironmentData", "locks",
};

//
// Fills node:worker_threads' exports and its default object, module.exports, in node's
// order, after setting this process up as a worker when it is one. The dependencies are
// node:internal/errors, node:internal/globals/messaging, node:internal/buffer,
// node:internal/globals/navigator, node:internal/globals/process, node:events,
// node:child_process, node:internal/globals/clone, node:url, node:path and
// node:diagnostics_channel, in that order.
//
pub fn evaluate_worker_threads(rt: *Runtime, index: u64) Thrown!void {
    // Keeps the runtime's reading of JSN_WORKER_ENTRY, which only a program with workers needs.
    std.mem.doNotOptimizeAway(&runtime_module.worker_entry_module);
    const state = try make_module_state(rt, index);
    const process = try node_shared.state_get(rt, state, "process");
    const emitter = try node_shared.state_get(rt, state, "EventEmitter");
    const shared = try ipc_channel.make_shared(rt, index, 0, emitter, process);
    const is_worker = try node_worker.setup_worker_side(rt, state, shared);
    node_shared.state_set(rt, state, "isWorker", if (is_worker) value_module.true_value else value_module.false_value);
    node_shared.state_set(rt, state, "Worker", try node_worker.create_worker_class(rt, state));
    const exports = object.create_plain_object(rt);
    for (export_names) |name| {
        const value = try export_value(rt, index, state, name);
        // Departure: node defines locks with defineLazyProperties, an accessor that loads
        // internal/locks on first read and then redefines locks as a writable data
        // property. Loading the module for a program reads every export, so a program
        // only ever sees that data property; jsn makes it at once, enumerable and
        // configurable as the accessor was, from navigator.locks' LockManager.
        node_shared.define_data(rt, exports, name, value, attribute.default_data);
        try node_modules.set_export(rt, index, name, value);
    }
    try node_modules.set_export(rt, index, "default", exports);
    assert(value_module.is_object(exports));
}

//
// Makes the shared state of the module: what it takes from its dependencies, the
// process's environment data Map of internal/worker.js and messaging.js's threadsPorts
// Map, which only the main thread fills, from the worker ports it registers.
//
pub fn make_module_state(rt: *Runtime, index: u64) Thrown!Value {
    const state = node_shared.make_state(rt);
    const error_names = [_][]const u8{
        "validateNumber",
        "ERR_WORKER_MESSAGING_ERRORED",
        "ERR_WORKER_MESSAGING_FAILED",
        "ERR_WORKER_MESSAGING_SAME_THREAD",
        "ERR_WORKER_MESSAGING_TIMEOUT",
        "validateArray",
        "validateString",
        "validateObject",
        "ERR_INVALID_ARG_TYPE",
        "ERR_INVALID_ARG_VALUE",
        "ERR_WORKER_PATH",
        "ERR_WORKER_NOT_RUNNING",
        "ERR_WORKER_UNSERIALIZABLE_ERROR",
        "inspect",
    };
    for (error_names) |name| {
        node_shared.state_set(rt, state, name, try node_modules.dependency_export(rt, index, 0, name));
    }
    const messaging_names = [_][]const u8{
        "MessagePort",       "MessageChannel",           "BroadcastChannel",
        "markAsUncloneable", "moveMessagePortToContext", "receiveMessageOnPort",
    };
    for (messaging_names) |name| {
        node_shared.state_set(rt, state, name, try node_modules.dependency_export(rt, index, 1, name));
    }
    for ([_][]const u8{ "markAsUntransferable", "isMarkedAsUntransferable" }) |name| {
        node_shared.state_set(rt, state, name, try node_modules.dependency_export(rt, index, 2, name));
    }
    node_shared.state_set(rt, state, "locks", try node_modules.dependency_export(rt, index, 3, "locks"));
    node_shared.state_set(rt, state, "process", try node_modules.dependency_export(rt, index, 4, "default"));
    node_shared.state_set(rt, state, "EventEmitter", try node_modules.dependency_export(rt, index, 5, "EventEmitter"));
    node_shared.state_set(rt, state, "spawn", try node_modules.dependency_export(rt, index, 6, "spawn"));
    node_shared.state_set(rt, state, "structuredClone", try node_modules.dependency_export(rt, index, 7, "structuredClone"));
    for ([_][]const u8{ "fileURLToPath", "pathToFileURL" }) |name| {
        node_shared.state_set(rt, state, name, try node_modules.dependency_export(rt, index, 8, name));
    }
    node_shared.state_set(rt, state, "path", try node_modules.dependency_export(rt, index, 9, "default"));
    const make_channel = try node_modules.dependency_export(rt, index, 10, "channel");
    const channel = try function.call(rt, make_channel, undefined_value, &.{node_shared.text_value(rt, "worker_threads")});
    node_shared.state_set(rt, state, "workerThreadsChannel", channel);
    try fill_state(rt, state);
    return state;
}

//
// Fills the part of the module state that needs no dependency: the environment data Map
// and the threadsPorts Map.
//
pub fn fill_state(rt: *Runtime, state: Value) Thrown!void {
    node_shared.state_set(rt, state, "environmentData", try node_shared.make_map(rt));
    node_shared.state_set(rt, state, "threadsPorts", try node_shared.make_map(rt));
}

//
// Returns the value of export `name`: one taken from a dependency, one of the main
// thread's constants, or one of the module's own functions.
//
pub fn export_value(rt: *Runtime, index: u64, state: Value, name: []const u8) Thrown!Value {
    _ = index;
    const eql = std.mem.eql;
    if (eql(u8, name, "isInternalThread")) {
        return value_module.false_value;
    }
    const is_worker = try node_shared.state_get(rt, state, "isWorker") == value_module.true_value;
    if (eql(u8, name, "isMainThread")) {
        return if (is_worker) value_module.false_value else value_module.true_value;
    }
    if (eql(u8, name, "resourceLimits")) {
        // internal/worker.js: !isMainThread ? makeResourceLimits(resourceLimitsRaw) : {}.
        if (is_worker) {
            return node_worker.make_resource_limits(rt, try node_shared.state_get(rt, state, "workerResourceLimits"));
        }
        return object.create_plain_object(rt);
    }
    if (eql(u8, name, "threadId")) {
        if (is_worker) {
            return node_shared.state_get(rt, state, "workerThreadId");
        }
        return value_module.from_number(main_thread_id);
    }
    if (eql(u8, name, "threadName")) {
        // The worker binding's threadName, the empty string on the main thread and the
        // Worker's name in a worker.
        if (is_worker) {
            return node_shared.state_get(rt, state, "workerThreadName");
        }
        return node_shared.text_value(rt, "");
    }
    if (eql(u8, name, "SHARE_ENV")) {
        return symbol_builtins.registered_symbol(rt, node_shared.text_value(rt, "nodejs.worker_threads.SHARE_ENV"));
    }
    if (eql(u8, name, "parentPort") or eql(u8, name, "workerData")) {
        // worker_thread.js sets both from LOAD_SCRIPT in a worker; they are null on the
        // main thread.
        if (is_worker) {
            return node_shared.state_get(rt, state, name);
        }
        return null_value;
    }
    if (eql(u8, name, "postMessageToThread")) {
        const made = define.create_function(rt, post_message_to_thread, node_shared.text_value(rt, "postMessageToThread"), 4);
        define.slots_of(made)[0] = state;
        return made;
    }
    if (eql(u8, name, "setEnvironmentData")) {
        return node_shared.make_plain_function(rt, set_environment_data, "setEnvironmentData", 2, state);
    }
    if (eql(u8, name, "getEnvironmentData")) {
        return node_shared.make_plain_function(rt, get_environment_data, "getEnvironmentData", 1, state);
    }
    return node_shared.state_get(rt, state, name);
}

//
// setEnvironmentData(key, value): sets key to value in the environment data Map, or
// deletes key when value is undefined.
//
pub fn set_environment_data(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const data = try node_shared.state_get(rt, state, "environmentData");
    const key = argument(call, 0);
    const value = argument(call, 1);
    if (value == undefined_value) {
        _ = try node_shared.call_map(rt, data, "delete", &.{key});
    } else {
        _ = try node_shared.call_map(rt, data, "set", &.{ key, value });
    }
    return node_shared.finish_construct(made, undefined_value);
}

//
// getEnvironmentData(key): the value key has in the environment data Map, or undefined.
//
pub fn get_environment_data(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const data = try node_shared.state_get(rt, state, "environmentData");
    const result = try node_shared.call_map(rt, data, "get", &.{argument(call, 0)});
    return node_shared.finish_construct(made, result);
}

//
// postMessageToThread(threadId, value, transferList, timeout): messaging.js's async
// function. A number as transferList with no timeout is the timeout; a timeout is checked
// with validateNumber(timeout, 'timeout', 0); the main thread's own id throws
// ERR_WORKER_MESSAGING_SAME_THREAD; each of these rejects the promise before it is
// returned, as a throw before the first await does. Then the message goes the way
// handleMessageFromThread sends a SEND_MESSAGE_TO_WORKER one, and the promise settles
// from the response: ERR_WORKER_MESSAGING_TIMEOUT when the timeout ran out,
// ERR_WORKER_MESSAGING_FAILED when no thread or listener took it,
// ERR_WORKER_MESSAGING_ERRORED when a listener threw, and undefined when it was
// delivered.
//
pub fn post_message_to_thread(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const result = promise.create_intrinsic_promise(rt);
    const response = start_post(rt, state, call) catch {
        promise.reject_promise(rt, result, promise.take_exception(rt));
        return result;
    };
    const step = define.create_function(rt, finish_post, node_shared.text_value(rt, ""), 1);
    define.slots_of(step)[0] = state;
    define.slots_of(step)[1] = value_module.from_number(response);
    const started = promise.create_intrinsic_promise(rt);
    promise.fulfill_promise(rt, started, undefined_value);
    // Departure: node awaits the promise Atomics.waitAsync gave, which the response's
    // Atomics.notify resolves through a task of V8's platform that node runs in the event
    // loop's poll phase, after the timers and before setImmediate. With no other thread
    // the response is always there already, so jsn resumes a microtask later, as an
    // await of a settled value does, which is also node's timing for a timeout that
    // rounds to no time, where Atomics.waitAsync gives "timed-out" at once.
    promise.perform_then(rt, started, step, undefined_value, .{ .promise = result }, undefined_value);
    return result;
}

//
// The part of postMessageToThread before its await: checks the arguments in node's
// order, sends the message, and returns what the await will give: timed_out, or the
// response code the receiving side stored.
//
pub fn start_post(rt: *Runtime, state: Value, call: *const NativeCall) Thrown!f64 {
    const thread_id = argument(call, 0);
    const value = argument(call, 1);
    var transfer_list = argument(call, 2);
    var timeout = argument(call, 3);
    if (value_module.is_number(transfer_list) and timeout == undefined_value) {
        timeout = transfer_list;
        transfer_list = node_shared.make_array(rt);
    }
    if (timeout != undefined_value) {
        const validate = try node_shared.state_get(rt, state, "validateNumber");
        _ = try function.call(rt, validate, undefined_value, &.{ timeout, node_shared.text_value(rt, "timeout"), value_module.from_number(0) });
    }
    var own_id = main_thread_id;
    if (try node_shared.state_get(rt, state, "isWorker") == value_module.true_value) {
        own_id = value_module.to_number_unchecked(try node_shared.state_get(rt, state, "workerThreadId"));
    }
    if (is_thread(thread_id, own_id)) {
        const same = try node_shared.state_get(rt, state, "ERR_WORKER_MESSAGING_SAME_THREAD");
        return node_shared.throw_node_error(rt, same, &.{});
    }
    if (own_id != main_thread_id) {
        // Departure: a worker's message for another thread goes through the main thread's
        // threadsPorts in node; jsn's workers are processes with no such port, so a worker
        // gets the no-listeners response for any other thread.
        const waits = waits_for_response(timeout);
        if (!waits) {
            return timed_out;
        }
        return result_no_listeners;
    }
    const waits = waits_for_response(timeout);
    const response = try send_message_to_worker(rt, state, main_thread_id, thread_id, value, transfer_list);
    if (!waits) {
        return timed_out;
    }
    return response;
}

//
// Whether `value === id` for a thread id, so -0 is the main thread's 0 too.
//
pub fn is_thread(value: Value, id: f64) bool {
    if (!value_module.is_number(value)) {
        return false;
    }
    return value_module.to_number_unchecked(value) == id;
}

//
// Whether Atomics.waitAsync(status, 0, 0, timeout) waits rather than giving "timed-out"
// at once: V8 waits forever for an undefined or infinite timeout and gives "timed-out"
// at once when the timeout, in whole nanoseconds, is zero. The timeout was checked to be
// a number of at least 0.
//
pub fn waits_for_response(timeout: Value) bool {
    if (timeout == undefined_value) {
        return true;
    }
    assert(value_module.is_number(timeout));
    const milliseconds = value_module.to_number_unchecked(timeout);
    assert(milliseconds >= 0);
    return milliseconds * 1e6 >= 1;
}

//
// messaging.js's sendMessageToWorker on the main thread: a message for the main thread
// goes to receiveMessageFromWorker, and one for a thread with no port in threadsPorts
// gets the no-listeners response. Returns the response code. Departure: the branch that
// posts the message on a worker's port is left for the Worker batch, since no thread
// registers a port until a Worker exists; jsn gives a thread that has one the
// no-listeners response too.
//
pub fn send_message_to_worker(
    rt: *Runtime,
    state: Value,
    source: f64,
    destination: Value,
    value: Value,
    transfer_list: Value,
) Thrown!f64 {
    _ = transfer_list;
    if (is_thread(destination, main_thread_id)) {
        return receive_message_from_worker(rt, state, value_module.from_number(source), value);
    }
    const threads_ports = try node_shared.state_get(rt, state, "threadsPorts");
    const port = try node_shared.call_map(rt, threads_ports, "get", &.{destination});
    assert(port == undefined_value);
    return result_no_listeners;
}

//
// messaging.js's receiveMessageFromWorker: emits 'workerMessage' on process with the
// value and the source thread's id, and returns the response: delivered when a listener
// took it, no listeners when none, and listener error when one threw.
//
pub fn receive_message_from_worker(rt: *Runtime, state: Value, source: Value, value: Value) Thrown!f64 {
    const process = try node_shared.state_get(rt, state, "process");
    const name = node_shared.text_value(rt, "workerMessage");
    const emitted = node_shared.call_method(rt, process, "emit", &.{ name, value, source }) catch {
        _ = promise.take_exception(rt);
        return result_listener_error;
    };
    if (conversions.to_boolean(emitted)) {
        return result_delivered;
    }
    return result_no_listeners;
}

//
// What postMessageToThread does after its await: throws the error for the response, or
// returns undefined when the message was delivered.
//
pub fn finish_post(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const slots = define.slots_of(call.callee);
    const state = slots[0];
    const response = value_module.to_number_unchecked(slots[1]);
    var name: []const u8 = "";
    if (response == timed_out) {
        name = "ERR_WORKER_MESSAGING_TIMEOUT";
    } else if (response == result_no_listeners) {
        name = "ERR_WORKER_MESSAGING_FAILED";
    } else if (response == result_listener_error) {
        name = "ERR_WORKER_MESSAGING_ERRORED";
    } else {
        assert(response == result_delivered);
        return undefined_value;
    }
    const constructor = try node_shared.state_get(rt, state, name);
    return node_shared.throw_node_error(rt, constructor, &.{});
}

test {
    _ = @import("node-worker-threads.test.zig");
}
