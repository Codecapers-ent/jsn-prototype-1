//
// The Worker class of node:worker_threads, as node's lib/internal/worker.js from v26.15.0
// gives it, and the worker's side of it, as lib/internal/main/worker_thread.js sets a worker
// thread up. node-worker-threads.zig makes the module and calls in here.
//
// jsn runs a Worker as a child process of the same executable, not as a thread: the runtime
// is built single-threaded with one Runtime, which holds the whole state of the program, and
// a process gives the worker the isolated global state a V8 isolate gives node's. The
// compiler compiles in each module a `new Worker(...)` names with a filename it can read
// (commonjs.worker_specifiers) and registers it with node:internal/commonjs's
// registerWorkers, so the Worker looks the filename up in rt.worker_entries and starts the
// executable with JSN_WORKER_ENTRY naming that module, which the runtime evaluates in place
// of the entry module (runtime.zig's entry_module). The two talk over child_process's IPC
// channel (node-ipc-channel.zig) in its 'advanced' form, whose messages carry structured
// clones in V8's wire format (node-ipc-serdes.zig over node-v8-serdes.zig): node's LOAD_SCRIPT, UP_AND_RUNNING, ERROR_MESSAGE and
// COULD_NOT_SERIALIZE_ERROR messages, the messages of parentPort, and the requests behind
// cpuUsage and getHeapStatistics, each with cmd NODE_WORKER so they travel as internal
// messages. docs/worker-threads.md explains the design and every departure, which the
// comments here mark.
//

const std = @import("std");
const define = @import("define.zig");
const function = @import("../function.zig");
const ipc_channel = @import("node-ipc-channel.zig");
const node_clone = @import("node-clone.zig");
const node_messaging = @import("node-messaging.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const platform_module = @import("../platform.zig");
const promise = @import("../promise.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const symbol_builtins = @import("symbol.zig");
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
// The cmd every message between a Worker and its process carries.
//
pub const worker_cmd = "NODE_WORKER";

//
// The environment variable that tells the executable it is a Worker, and which module it
// runs, as runtime.zig's entry_module reads it.
//
pub const entry_variable = "JSN_WORKER_ENTRY";

//
// The order of internal/worker.js's resourceLimits array: kMaxYoungGenerationSizeMb,
// kMaxOldGenerationSizeMb, kCodeRangeSizeMb and kStackSizeMb.
//
pub const resource_limit_names = [_][]const u8{
    "maxYoungGenerationSizeMb", "maxOldGenerationSizeMb", "codeRangeSizeMb", "stackSizeMb",
};

// ---------------------------------------------------------------------------------------
// The Worker class
// ---------------------------------------------------------------------------------------

//
// Makes the Worker class, extending EventEmitter, with node's methods and getters.
//
pub fn create_worker_class(rt: *Runtime, state: Value) Thrown!Value {
    const emitter = try node_shared.state_get(rt, state, "EventEmitter");
    const emitter_prototype = try node_shared.property(rt, emitter, "prototype");
    const prototype = object.create_object(rt, emitter_prototype);
    const constructor = node_shared.create_class(rt, worker_constructor_body, "Worker", 1, prototype, emitter, state);
    const methods = [_]struct { name: []const u8, body: define.NativeBody, length: u32 }{
        .{ .name = "postMessage", .body = post_message_body, .length = 0 },
        .{ .name = "terminate", .body = terminate_body, .length = 0 },
        .{ .name = "ref", .body = ref_body, .length = 0 },
        .{ .name = "unref", .body = unref_body, .length = 0 },
        .{ .name = "getHeapSnapshot", .body = get_heap_snapshot_body, .length = 1 },
        .{ .name = "getHeapStatistics", .body = get_heap_statistics_body, .length = 0 },
        .{ .name = "cpuUsage", .body = cpu_usage_body, .length = 1 },
        .{ .name = "startCpuProfile", .body = start_cpu_profile_body, .length = 1 },
        .{ .name = "startHeapProfile", .body = start_heap_profile_body, .length = 1 },
    };
    inline for (methods) |entry| {
        _ = node_shared.define_method_on(rt, prototype, entry.name, entry.body, entry.length, state, false);
    }
    const dispose_key = runtime_state.well_known_symbol(rt, .async_dispose);
    const dispose = define.create_function(rt, async_dispose_body, text(rt, "[Symbol.asyncDispose]"), 0);
    define.slots_of(dispose)[0] = state;
    object.define_property_with_attributes(rt, prototype, dispose_key, dispose, attribute.writable | attribute.configurable);
    const getters = [_]struct { name: []const u8, body: define.NativeBody }{
        .{ .name = "threadId", .body = thread_id_getter },
        .{ .name = "threadName", .body = thread_name_getter },
        .{ .name = "stdin", .body = stdin_getter },
        .{ .name = "stdout", .body = stdout_getter },
        .{ .name = "stderr", .body = stderr_getter },
        .{ .name = "resourceLimits", .body = resource_limits_getter },
    };
    inline for (getters) |entry| {
        node_shared.define_accessor_on(rt, prototype, entry.name, entry.body, null, state, false);
    }
    node_shared.state_set(rt, state, "workerHolders", try node_shared.make_weak_map(rt));
    node_shared.state_set(rt, state, "nextThreadId", value_module.from_number(1));
    return constructor;
}

//
// Returns the record of a Worker, or throws ERR_INVALID_THIS for any other `this`.
//
pub fn record_of(rt: *Runtime, state: Value, this: Value) Thrown!Value {
    return node_shared.instance_state(rt, state, "workerHolders", this, "Worker");
}

//
// new Worker(filename, options): checks the options and the filename as node does, makes the
// worker's process for the module the filename names, wires its stdio, sends LOAD_SCRIPT
// with workerData and the environment data, and emits process's 'worker' on the next tick.
//
pub fn worker_constructor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try node_shared.require_new(rt, call, "Worker");
    const class = try node_shared.state_get(rt, state, "Worker");
    const fallback = try node_shared.property(rt, class, "prototype");
    const prototype = try node_shared.prototype_from_new_target(rt, call, fallback);
    const self = object.create_object(rt, prototype);
    const emitter = try node_shared.state_get(rt, state, "EventEmitter");
    _ = try function.call(rt, emitter, self, &.{});
    var filename = argument(call, 0);
    var options = argument(call, 1);
    if (options == undefined_value) {
        options = object.create_object(rt, null_value);
    }
    const exec_argv = try node_shared.property(rt, options, "execArgv");
    if (to_boolean(exec_argv)) {
        try validate(rt, state, "validateArray", &.{ exec_argv, text(rt, "options.execArgv") });
    }
    var argv = undefined_value;
    const given_argv = try node_shared.property(rt, options, "argv");
    if (to_boolean(given_argv)) {
        try validate(rt, state, "validateArray", &.{ given_argv, text(rt, "options.argv") });
        argv = try node_shared.call_method(rt, given_argv, "map", &.{try node_shared.read_global(rt, "String")});
    }
    const original = filename;
    const eval_option = try node_shared.property(rt, options, "eval");
    if (to_boolean(eval_option)) {
        if (!value_module.is_string(filename)) {
            const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_VALUE");
            return node_shared.throw_node_error(rt, constructor, &.{
                text(rt, "options.eval"),
                eval_option,
                text(rt, "must be false when 'filename' is not a string"),
            });
        }
        // Departure: node runs the string as the worker's source. jsn never runs code made
        // from a string, as CLAUDE.md requires, so it is an EvalError.
        return throw_eval_error(rt);
    }
    var url = undefined_value;
    if (try is_url(rt, filename)) {
        const protocol = try node_shared.property(rt, filename, "protocol");
        if (is_text(rt, protocol, "data:")) {
            // Departure: node runs a data: URL's text as the worker's source; jsn never runs
            // code made from a string.
            return throw_eval_error(rt);
        }
        url = filename;
        const file_url_to_path = try node_shared.state_get(rt, state, "fileURLToPath");
        filename = try function.call(rt, file_url_to_path, undefined_value, &.{filename});
    } else if (!value_module.is_string(filename)) {
        const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE");
        const expected = node_shared.make_array(rt);
        _ = try node_shared.array_push(rt, expected, text(rt, "string"));
        _ = try node_shared.array_push(rt, expected, text(rt, "URL"));
        return node_shared.throw_node_error(rt, constructor, &.{ text(rt, "filename"), expected, filename });
    } else {
        const path = try node_shared.state_get(rt, state, "path");
        const absolute = try node_shared.call_method(rt, path, "isAbsolute", &.{filename});
        if (absolute == true_value or starts_with_dot_slash(rt, filename)) {
            filename = try node_shared.call_method(rt, path, "resolve", &.{filename});
            const path_to_file_url = try node_shared.state_get(rt, state, "pathToFileURL");
            url = try function.call(rt, path_to_file_url, undefined_value, &.{filename});
        } else {
            const constructor = try node_shared.state_get(rt, state, "ERR_WORKER_PATH");
            return node_shared.throw_node_error(rt, constructor, &.{filename});
        }
    }
    const process = try node_shared.state_get(rt, state, "process");
    const env_option = try node_shared.property(rt, options, "env");
    const share_env = symbol_builtins.registered_symbol(rt, text(rt, "nodejs.worker_threads.SHARE_ENV"));
    var environment = undefined_value;
    if (value_module.is_object(env_option) and !object.is_callable(env_option)) {
        environment = object.create_object(rt, null_value);
        const object_global = try node_shared.read_global(rt, "Object");
        const entries = try node_shared.call_method(rt, object_global, "entries", &.{env_option});
        const length = try node_shared.array_length(rt, entries);
        var position: u64 = 0;
        while (position < length) : (position += 1) {
            const pair = try node_shared.array_at(rt, entries, position);
            const key = try node_shared.array_at(rt, pair, 0);
            const value_text = try node_shared.to_string_value(rt, try node_shared.array_at(rt, pair, 1));
            _ = try object.create_data_property(rt, environment, try @import("../conversions.zig").to_property_key(rt, key), value_text);
        }
    } else if (env_option == undefined_value or env_option == null_value) {
        environment = try node_shared.property(rt, process, "env");
    } else if (env_option != share_env) {
        const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE");
        const expected = node_shared.make_array(rt);
        for ([_][]const u8{ "object", "undefined", "null", "worker_threads.SHARE_ENV" }) |name| {
            _ = try node_shared.array_push(rt, expected, text(rt, name));
        }
        return node_shared.throw_node_error(rt, constructor, &.{ text(rt, "options.env"), expected, env_option });
    } else {
        // Departure: SHARE_ENV lets node's worker share process.env with its parent; a
        // process cannot share its environment, so the worker gets a copy.
        environment = try node_shared.property(rt, process, "env");
    }
    var name = text(rt, "WorkerThread");
    const name_option = try node_shared.property(rt, options, "name");
    if (to_boolean(name_option)) {
        try validate(rt, state, "validateString", &.{ name_option, text(rt, "options.name") });
        name = try node_shared.call_method(rt, name_option, "trim", &.{});
    }
    const limits = try parse_resource_limits(rt, try node_shared.property(rt, options, "resourceLimits"));
    const record = object.create_object(rt, null_value);
    const holders = try node_shared.state_get(rt, state, "workerHolders");
    _ = try node_shared.call_weak_map(rt, holders, "set", &.{ self, record });
    const thread_number = value_module.to_number_unchecked(try node_shared.state_get(rt, state, "nextThreadId"));
    node_shared.state_set(rt, state, "nextThreadId", value_module.from_number(thread_number + 1));
    set(rt, record, "threadId", value_module.from_number(thread_number));
    set(rt, record, "threadName", name);
    set(rt, record, "resourceLimits", limits);
    set(rt, record, "online", false_value);
    set(rt, record, "requests", try node_shared.make_map(rt));
    set(rt, record, "nextRequest", value_module.from_number(0));
    set(rt, record, "handle", null_value);
    const has_stdin = to_boolean(try node_shared.property(rt, options, "stdin"));
    // The message LOAD_SCRIPT carries, cloned now as node's postMessage clones it, so a
    // value that cannot be cloned and the transfer list throw here, as in node.
    const load = object.create_plain_object(rt);
    try node_shared.set_property(rt, load, "workerData", try node_shared.property(rt, options, "workerData"));
    try node_shared.set_property(rt, load, "environmentData", try node_shared.state_get(rt, state, "environmentData"));
    var transfer = try node_shared.property(rt, options, "transferList");
    if (!to_boolean(transfer)) {
        transfer = undefined_value;
    }
    const clone = try node_shared.state_get(rt, state, "structuredClone");
    const cloned = try node_clone.clone_for_message(rt, clone, load, transfer);
    const module_index = try find_worker_module(rt, original, url);
    if (module_index < 0) {
        // Departure: a filename that names no module compiled into the program is a module
        // node cannot find; its worker comes online, fails with MODULE_NOT_FOUND and exits.
        set(rt, record, "stdio", object.create_plain_object(rt));
        const fail = make_closure(rt, missing_module_body, "", 0, state, self, filename);
        const set_immediate = try node_shared.read_global(rt, "setImmediate");
        _ = try function.call(rt, set_immediate, undefined_value, &.{fail});
        try finish_construction(rt, state, self, record);
        return self;
    }
    const child = try spawn_worker(rt, state, filename, argv, environment, module_index, has_stdin);
    set(rt, record, "handle", child);
    const stdio = object.create_plain_object(rt);
    const stdout = try node_shared.property(rt, child, "stdout");
    const stderr = try node_shared.property(rt, child, "stderr");
    try node_shared.set_property(rt, stdio, "stdin", if (has_stdin) try node_shared.property(rt, child, "stdin") else null_value);
    try node_shared.set_property(rt, stdio, "stdout", stdout);
    try node_shared.set_property(rt, stdio, "stderr", stderr);
    set(rt, record, "stdio", stdio);
    if (!to_boolean(try node_shared.property(rt, options, "stdout"))) {
        try pipe_without_warning(rt, stdout, try node_shared.property(rt, process, "stdout"));
    }
    if (!to_boolean(try node_shared.property(rt, options, "stderr"))) {
        try pipe_without_warning(rt, stderr, try node_shared.property(rt, process, "stderr"));
    }
    const on_internal = make_closure(rt, parent_message_body, "", 2, state, self, undefined_value);
    _ = try node_shared.call_method(rt, child, "on", &.{ text(rt, "internalMessage"), on_internal });
    const on_close = make_closure(rt, child_close_body, "", 2, state, self, undefined_value);
    _ = try node_shared.call_method(rt, child, "on", &.{ text(rt, "close"), on_close });
    // Departure: a message sent while the worker's process is ending fails to write, and
    // the process emits the error. Node posts to a thread that has exited without an error,
    // and the worker's own exit is reported as 'exit', so the write error is dropped here.
    const on_error = make_closure(rt, child_error_body, "", 1, state, self, undefined_value);
    _ = try node_shared.call_method(rt, child, "on", &.{ text(rt, "error"), on_error });
    const message = object.create_plain_object(rt);
    try node_shared.set_property(rt, message, "cmd", text(rt, worker_cmd));
    try node_shared.set_property(rt, message, "type", text(rt, "loadScript"));
    try node_shared.set_property(rt, message, "threadId", value_module.from_number(thread_number));
    try node_shared.set_property(rt, message, "name", name);
    try node_shared.set_property(rt, message, "workerData", try node_shared.property(rt, cloned, "workerData"));
    try node_shared.set_property(rt, message, "environmentData", try node_shared.property(rt, cloned, "environmentData"));
    try node_shared.set_property(rt, message, "hasStdin", if (has_stdin) true_value else false_value);
    try node_shared.set_property(rt, message, "resourceLimits", limits);
    _ = try node_shared.call_method(rt, child, "send", &.{message});
    try finish_construction(rt, state, self, record);
    return self;
}

//
// The end of the constructor: performance.eventLoopUtilization, process's 'worker' on the
// next tick and the worker_threads diagnostics channel.
//
pub fn finish_construction(rt: *Runtime, state: Value, self: Value, record: Value) Thrown!void {
    _ = record;
    const performance = object.create_plain_object(rt);
    const utilization = make_closure(rt, event_loop_utilization_body, "bound eventLoopUtilization", 2, state, self, undefined_value);
    try node_shared.set_property(rt, performance, "eventLoopUtilization", utilization);
    try node_shared.set_property(rt, self, "performance", performance);
    const process = try node_shared.state_get(rt, state, "process");
    const emit_worker = make_closure(rt, emit_worker_body, "", 0, state, self, undefined_value);
    _ = try node_shared.call_method(rt, process, "nextTick", &.{emit_worker});
    const channel = try node_shared.state_get(rt, state, "workerThreadsChannel");
    if (to_boolean(try node_shared.property(rt, channel, "hasSubscribers"))) {
        const payload = object.create_plain_object(rt);
        try node_shared.set_property(rt, payload, "worker", self);
        _ = try node_shared.call_method(rt, channel, "publish", &.{payload});
    }
}

//
// () => process.emit('worker', this).
//
pub fn emit_worker_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = define.slots_of(call.callee)[0];
    const self = define.slots_of(call.callee)[1];
    const process = try node_shared.state_get(rt, state, "process");
    _ = try node_shared.call_method(rt, process, "emit", &.{ text(rt, "worker"), self });
    return undefined_value;
}

//
// The worker of a filename no module was compiled in for: it comes online, emits node's
// error for a module it cannot find, and exits with code 1.
//
pub fn missing_module_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const self = define.slots_of(call.callee)[1];
    const filename = define.slots_of(call.callee)[2];
    _ = try node_shared.call_method(rt, self, "emit", &.{text(rt, "online")});
    const constructor = try node_shared.read_global(rt, "Error");
    const message = try node_shared.call_method(rt, text(rt, "Cannot find module '"), "concat", &.{ filename, text(rt, "'") });
    const made = try function.construct(rt, constructor, &.{message}, constructor);
    try node_shared.set_property(rt, made, "code", text(rt, "MODULE_NOT_FOUND"));
    _ = try node_shared.call_method(rt, self, "emit", &.{ text(rt, "error"), made });
    const state = define.slots_of(call.callee)[0];
    set(rt, try record_of(rt, state, self), "exited", true_value);
    _ = try node_shared.call_method(rt, self, "emit", &.{ text(rt, "exit"), value_module.from_number(1) });
    _ = try node_shared.call_method(rt, self, "removeAllListeners", &.{});
    return undefined_value;
}

//
// Throws the EvalError jsn gives for code made from a string, as the global eval does.
//
pub fn throw_eval_error(rt: *Runtime) Thrown {
    const constructor = try node_shared.read_global(rt, "EvalError");
    const made = try function.construct(rt, constructor, &.{text(rt, "Code generation from strings disallowed for this context")}, constructor);
    return runtime_state.throw_value(rt, made);
}

//
// Calls the validator `name` of node:internal/errors with `arguments`.
//
pub fn validate(rt: *Runtime, state: Value, name: []const u8, arguments: []const Value) Thrown!void {
    const validator = try node_shared.state_get(rt, state, name);
    _ = try function.call(rt, validator, undefined_value, arguments);
}

//
// node's isURL: an object with an href and a protocol, and no auth or path.
//
pub fn is_url(rt: *Runtime, value: Value) Thrown!bool {
    if (!value_module.is_object(value)) {
        return false;
    }
    const href = try node_shared.property(rt, value, "href");
    const protocol = try node_shared.property(rt, value, "protocol");
    return to_boolean(href) and to_boolean(protocol) and
        try node_shared.property(rt, value, "auth") == undefined_value and
        try node_shared.property(rt, value, "path") == undefined_value;
}

//
// RegExpPrototypeExec(/^\.\.?[\\/]/, filename) !== null.
//
pub fn starts_with_dot_slash(rt: *Runtime, filename: Value) bool {
    const units = string.units_of(rt, filename);
    var start: [3]u16 = .{ 0, 0, 0 };
    const length = @min(string.length_of(filename), 3);
    var index: usize = 0;
    while (index < length) : (index += 1) {
        start[index] = if (units.latin1) |bytes| bytes[index] else units.utf16.?[index];
    }
    const is_separator = struct {
        fn check(unit: u16) bool {
            return unit == '/' or unit == '\\';
        }
    }.check;
    if (length >= 2 and start[0] == '.' and is_separator(start[1])) {
        return true;
    }
    return length >= 3 and start[0] == '.' and start[1] == '.' and is_separator(start[2]);
}

//
// parseResourceLimits(obj): an array of the four limits, -1 where obj gives no number, with
// maxOldGenerationSizeMb at least 2.
//
pub fn parse_resource_limits(rt: *Runtime, given: Value) Thrown!Value {
    const limits = node_shared.make_array(rt);
    for (resource_limit_names) |name| {
        var limit = value_module.from_number(-1);
        if (value_module.is_object(given)) {
            const held = try node_shared.property(rt, given, name);
            if (value_module.is_number(held)) {
                limit = held;
                if (std.mem.eql(u8, name, "maxOldGenerationSizeMb")) {
                    limit = value_module.from_number(@max(value_module.to_number_unchecked(held), 2));
                }
            }
        }
        _ = try node_shared.array_push(rt, limits, limit);
    }
    return limits;
}

//
// makeResourceLimits(float64arr): the object of the four limits.
//
pub fn make_resource_limits(rt: *Runtime, limits: Value) Thrown!Value {
    const made = object.create_plain_object(rt);
    for (resource_limit_names, 0..) |name, position| {
        try node_shared.set_property(rt, made, name, try node_shared.array_at(rt, limits, position));
    }
    return made;
}

//
// Returns the index of the module compiled in for a worker's filename, as given, and its
// file URL, or -1 when the program has none: the entry whose module has that URL, or else
// the entry whose specifier is the filename as written.
//
pub fn find_worker_module(rt: *Runtime, original: Value, url: Value) Thrown!f64 {
    if (rt.worker_entries == undefined_value) {
        return -1;
    }
    var href = undefined_value;
    if (url != undefined_value) {
        href = try node_shared.to_string_value(rt, try node_shared.property(rt, url, "href"));
    }
    const length = try node_shared.array_length(rt, rt.worker_entries);
    var position: u64 = 0;
    while (position < length) : (position += 1) {
        const entry = try node_shared.array_at(rt, rt.worker_entries, position);
        const entry_url = try node_shared.array_at(rt, entry, 2);
        if (href != undefined_value and value_module.is_string(entry_url) and string.equals(rt, href, entry_url)) {
            return value_module.to_number_unchecked(try node_shared.array_at(rt, entry, 1));
        }
    }
    if (!value_module.is_string(original)) {
        return -1;
    }
    position = 0;
    while (position < length) : (position += 1) {
        const entry = try node_shared.array_at(rt, rt.worker_entries, position);
        const specifier = try node_shared.array_at(rt, entry, 0);
        if (string.equals(rt, specifier, original)) {
            return value_module.to_number_unchecked(try node_shared.array_at(rt, entry, 1));
        }
    }
    return -1;
}

//
// Starts the worker's process: the executable again, with the filename and argv as its
// arguments, so its process.argv is node's worker's, the environment with JSN_WORKER_ENTRY
// naming the module, stdout and stderr piped to the parent as node relays them, stdin piped
// when options.stdin asks, and an IPC channel in the 'advanced' form.
//
pub fn spawn_worker(
    rt: *Runtime,
    state: Value,
    filename: Value,
    argv: Value,
    environment: Value,
    module_index: f64,
    has_stdin: bool,
) Thrown!Value {
    const process = try node_shared.state_get(rt, state, "process");
    const arguments = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, arguments, filename);
    if (value_module.is_object(argv)) {
        const length = try node_shared.array_length(rt, argv);
        var position: u64 = 0;
        while (position < length) : (position += 1) {
            _ = try node_shared.array_push(rt, arguments, try node_shared.array_at(rt, argv, position));
        }
    }
    const child_environment = object.create_plain_object(rt);
    try ipc_channel.copy_own_enumerable(rt, child_environment, environment);
    const index_text = try node_shared.to_string_value(rt, value_module.from_number(module_index));

    try node_shared.set_property(rt, child_environment, entry_variable, index_text);
    const stdio = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, stdio, text(rt, if (has_stdin) "pipe" else "ignore"));
    _ = try node_shared.array_push(rt, stdio, text(rt, "pipe"));
    _ = try node_shared.array_push(rt, stdio, text(rt, "pipe"));
    _ = try node_shared.array_push(rt, stdio, text(rt, "ipc"));
    const options = object.create_plain_object(rt);
    try node_shared.set_property(rt, options, "env", child_environment);
    try node_shared.set_property(rt, options, "stdio", stdio);
    try node_shared.set_property(rt, options, "serialization", text(rt, "advanced"));
    const spawn = try node_shared.state_get(rt, state, "spawn");
    return function.call(rt, spawn, undefined_value, &.{ try node_shared.property(rt, process, "execPath"), arguments, options });
}

//
// pipeWithoutWarning(source, dest): source.pipe(dest) with both streams' listener limits
// lifted meanwhile. jsn's pipe ends its destination as node's does for any stream but
// process.stdout and process.stderr, so the pipe asks it not to, which is node's behaviour.
//
pub fn pipe_without_warning(rt: *Runtime, source: Value, destination: Value) Thrown!void {
    const source_max = try node_shared.property(rt, source, "_maxListeners");
    const destination_max = try node_shared.property(rt, destination, "_maxListeners");
    const infinity = value_module.from_number(std.math.inf(f64));
    _ = try node_shared.call_method(rt, source, "setMaxListeners", &.{infinity});
    _ = try node_shared.call_method(rt, destination, "setMaxListeners", &.{infinity});
    const options = object.create_plain_object(rt);
    try node_shared.set_property(rt, options, "end", false_value);
    _ = try node_shared.call_method(rt, source, "pipe", &.{ destination, options });
    try node_shared.set_property(rt, source, "_maxListeners", source_max);
    try node_shared.set_property(rt, destination, "_maxListeners", destination_max);
}

//
// The worker process's internal messages, node's kOnMessage: UP_AND_RUNNING brings the worker
// online, a parentPort message is emitted as 'message', ERROR_MESSAGE and
// COULD_NOT_SERIALIZE_ERROR are emitted as 'error', and a reply settles its request.
//
pub fn parent_message_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = define.slots_of(call.callee)[0];
    const self = define.slots_of(call.callee)[1];
    const message = argument(call, 0);
    if (!is_text(rt, try node_shared.property(rt, message, "cmd"), worker_cmd)) {
        return undefined_value;
    }
    const record = try record_of(rt, state, self);
    const kind = try node_shared.property(rt, message, "type");
    if (is_text(rt, kind, "upAndRunning")) {
        set(rt, record, "online", true_value);
        _ = try node_shared.call_method(rt, self, "emit", &.{text(rt, "online")});
    } else if (is_text(rt, kind, "message")) {
        _ = try node_shared.call_method(rt, self, "emit", &.{ text(rt, "message"), try node_shared.property(rt, message, "data") });
    } else if (is_text(rt, kind, "errorMessage")) {
        // kOnErrorMessage: what is called for uncaught exceptions.
        const made = try deserialize_error(rt, try node_shared.property(rt, message, "error"));
        _ = try node_shared.call_method(rt, self, "emit", &.{ text(rt, "error"), made });
    } else if (is_text(rt, kind, "couldNotSerializeError")) {
        const constructor = try node_shared.state_get(rt, state, "ERR_WORKER_UNSERIALIZABLE_ERROR");
        _ = try node_shared.call_method(rt, self, "emit", &.{ text(rt, "error"), try node_shared.make_node_error(rt, constructor, &.{}) });
    } else if (is_text(rt, kind, "reply")) {
        const requests = field(rt, record, "requests");
        const id = try node_shared.property(rt, message, "id");
        const request = try node_shared.call_map(rt, requests, "get", &.{id});
        if (request != undefined_value) {
            _ = try node_shared.call_map(rt, requests, "delete", &.{id});
            try settle_request(rt, request, try node_shared.property(rt, message, "result"));
        }
    }
    return undefined_value;
}

//
// The worker process's 'close', once its channel and stdio have ended: node's kOnExit with
// the exit code, 1 for a process a signal ended, as a terminated thread's is.
//
pub fn child_close_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = define.slots_of(call.callee)[0];
    const self = define.slots_of(call.callee)[1];
    var code = argument(call, 0);
    if (!value_module.is_number(code)) {
        code = value_module.from_number(1);
    }
    const record = try record_of(rt, state, self);
    _ = try node_shared.call_method(rt, self, "removeAllListeners", &.{text(rt, "message")});
    _ = try node_shared.call_method(rt, self, "removeAllListeners", &.{text(rt, "messageerror")});
    // kDispose: the handle is gone. Pending requests reject, as node's takers do when the
    // thread stops.
    set(rt, record, "handle", null_value);
    set(rt, record, "exited", true_value);
    const requests = field(rt, record, "requests");
    const array_global = try node_shared.read_global(rt, "Array");
    const pending = try node_shared.call_method(rt, array_global, "from", &.{try node_shared.call_map(rt, requests, "values", &.{})});
    _ = try node_shared.call_map(rt, requests, "clear", &.{});
    const length = try node_shared.array_length(rt, pending);
    var position: u64 = 0;
    while (position < length) : (position += 1) {
        const request = try node_shared.array_at(rt, pending, position);
        const constructor = try node_shared.state_get(rt, state, "ERR_WORKER_NOT_RUNNING");
        const reject = try node_shared.property(rt, request, "reject");
        _ = try function.call(rt, reject, undefined_value, &.{try node_shared.make_node_error(rt, constructor, &.{})});
    }
    _ = try node_shared.call_method(rt, self, "emit", &.{ text(rt, "exit"), code });
    _ = try node_shared.call_method(rt, self, "removeAllListeners", &.{});
    return undefined_value;
}

//
// worker.postMessage(...args): nothing once the worker is gone; otherwise the value is cloned
// with its transfer list, as a MessagePort's postMessage clones it, and sent to the worker's
// parentPort. A message for a worker whose channel already closed is dropped, as node drops
// one for a thread that stopped.
//
pub fn post_message_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const record = try record_of(rt, state, call.this);
    const child = field(rt, record, "handle");
    if (child == null_value) {
        return undefined_value;
    }
    const transfer = try node_messaging.transfer_list_of(rt, argument(call, 1));
    const clone = try node_shared.state_get(rt, state, "structuredClone");
    const copy = try node_clone.clone_for_message(rt, clone, argument(call, 0), transfer);
    if (!to_boolean(try node_shared.property(rt, child, "connected"))) {
        return undefined_value;
    }
    const message = object.create_plain_object(rt);
    try node_shared.set_property(rt, message, "cmd", text(rt, worker_cmd));
    try node_shared.set_property(rt, message, "type", text(rt, "message"));
    try node_shared.set_property(rt, message, "data", copy);
    _ = try node_shared.call_method(rt, child, "send", &.{message});
    return undefined_value;
}

//
// The 'error' listener on a worker's process: drops the error a write to a process that is
// ending gives, as posting to an exited thread gives none in node.
//
pub fn child_error_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    assert(call.callee != undefined_value);
    return undefined_value;
}

//
// worker.terminate(): refs the worker, stops it and gives a promise of its exit code, which
// is 1, as a stopped thread's is; a worker already gone gives a promise of undefined.
// The process is killed with SIGKILL, so nothing in it runs on, as nothing does in a
// terminated thread.
//
pub fn terminate_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const record = try record_of(rt, state, call.this);
    _ = try node_shared.call_method(rt, call.this, "ref", &.{});
    const child = field(rt, record, "handle");
    const result = promise.create_intrinsic_promise(rt);
    if (child == null_value) {
        promise.fulfill_promise(rt, result, undefined_value);
        return result;
    }
    if (!to_boolean(try node_shared.property(rt, record, "terminating"))) {
        set(rt, record, "terminating", true_value);
        _ = try node_shared.call_method(rt, child, "kill", &.{text(rt, "SIGKILL")});
    }
    const resolve = make_closure(rt, resolve_body, "", 1, state, result, undefined_value);
    _ = try node_shared.call_method(rt, call.this, "once", &.{ text(rt, "exit"), resolve });
    return result;
}

//
// Fulfills the promise in the closure's second slot with the first argument.
//
pub fn resolve_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const target = define.slots_of(call.callee)[1];
    promise.fulfill_promise(rt, target, argument(call, 0));
    return undefined_value;
}

//
// worker[Symbol.asyncDispose](): await this.terminate().
//
pub fn async_dispose_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const terminated = try node_shared.call_method(rt, call.this, "terminate", &.{});
    const result = promise.create_intrinsic_promise(rt);
    const state = define.slots_of(call.callee)[0];
    const settle = make_closure(rt, resolve_undefined_body, "", 0, state, result, undefined_value);
    _ = try node_shared.call_method(rt, terminated, "then", &.{settle});
    return result;
}

//
// Fulfills the promise in the closure's second slot with undefined.
//
pub fn resolve_undefined_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    promise.fulfill_promise(rt, define.slots_of(call.callee)[1], undefined_value);
    return undefined_value;
}

//
// worker.ref(): the worker keeps the event loop alive again, through its process and its
// channel. Nothing once it is gone.
//
pub fn ref_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return set_referenced(rt, call, "ref");
}

//
// worker.unref(): the worker no longer keeps the event loop alive.
//
pub fn unref_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return set_referenced(rt, call, "unref");
}

//
// Calls `method`, ref or unref, on the worker's process, its output pipes and its channel.
//
pub fn set_referenced(rt: *Runtime, call: *const NativeCall, method: []const u8) Thrown!Value {
    const state = node_shared.state_of(call);
    const record = try record_of(rt, state, call.this);
    const child = field(rt, record, "handle");
    if (child == null_value) {
        return undefined_value;
    }
    _ = try node_shared.call_method(rt, child, method, &.{});
    for ([_][]const u8{ "stdout", "stderr" }) |name| {
        const stream = try node_shared.property(rt, child, name);
        if (value_module.is_object(stream)) {
            _ = try node_shared.call_method(rt, stream, method, &.{});
        }
    }
    const channel = try node_shared.property(rt, child, "channel");
    if (to_boolean(channel)) {
        _ = try node_shared.call_method(rt, channel, method, &.{});
    }
    return undefined_value;
}

//
// worker.threadId: the worker's id, or -1 once it is gone.
//
pub fn thread_id_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const record = try record_of(rt, state, call.this);
    if (to_boolean(field(rt, record, "exited"))) {
        return value_module.from_number(-1);
    }
    return field(rt, record, "threadId");
}

//
// worker.threadName: the worker's name, or null once it is gone.
//
pub fn thread_name_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const record = try record_of(rt, state, call.this);
    if (to_boolean(field(rt, record, "exited"))) {
        return null_value;
    }
    return field(rt, record, "threadName");
}

//
// worker.stdin, stdout and stderr: the streams of the worker's process.
//
pub fn stdin_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return stdio_stream(rt, call, "stdin");
}

pub fn stdout_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return stdio_stream(rt, call, "stdout");
}

pub fn stderr_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return stdio_stream(rt, call, "stderr");
}

//
// Returns the stdio stream `name` of the worker.
//
pub fn stdio_stream(rt: *Runtime, call: *const NativeCall, name: []const u8) Thrown!Value {
    const state = node_shared.state_of(call);
    const record = try record_of(rt, state, call.this);
    const stdio = field(rt, record, "stdio");
    if (!value_module.is_object(stdio)) {
        return null_value;
    }
    const stream = try node_shared.property(rt, stdio, name);
    if (stream == undefined_value) {
        return null_value;
    }
    return stream;
}

//
// worker.resourceLimits: {} once the worker is gone, otherwise its limits. Departure: node
// gives the limits V8 applies, defaults filled in; jsn has no V8 heap to limit, so it gives
// the limits the options asked for, -1 for the rest.
//
pub fn resource_limits_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const record = try record_of(rt, state, call.this);
    if (to_boolean(field(rt, record, "exited"))) {
        return object.create_plain_object(rt);
    }
    return make_resource_limits(rt, field(rt, record, "resourceLimits"));
}

//
// worker.performance.eventLoopUtilization(util1, util2): node's gives zeros until the worker
// is online and its loop has started. Departure: node then reads the worker's loop times
// from memory the thread shares; a process shares none, so jsn gives zeros throughout.
//
pub fn event_loop_utilization_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = call;
    const made = object.create_plain_object(rt);
    try node_shared.set_property(rt, made, "idle", value_module.from_number(0));
    try node_shared.set_property(rt, made, "active", value_module.from_number(0));
    try node_shared.set_property(rt, made, "utilization", value_module.from_number(0));
    return made;
}

//
// Sends the worker a request of kind `kind` and returns a promise its reply settles, or that
// rejects with ERR_WORKER_NOT_RUNNING when the worker is gone, as node's takers do.
//
pub fn send_request(rt: *Runtime, state: Value, self: Value, kind: []const u8, previous: Value) Thrown!Value {
    const record = try record_of(rt, state, self);
    const result = promise.create_intrinsic_promise(rt);
    const child = field(rt, record, "handle");
    if (child == null_value or !to_boolean(try node_shared.property(rt, child, "connected"))) {
        const constructor = try node_shared.state_get(rt, state, "ERR_WORKER_NOT_RUNNING");
        promise.reject_promise(rt, result, try node_shared.make_node_error(rt, constructor, &.{}));
        return result;
    }
    const id = field(rt, record, "nextRequest");
    set(rt, record, "nextRequest", value_module.from_number(value_module.to_number_unchecked(id) + 1));
    const entry = object.create_object(rt, null_value);
    set(rt, entry, "promise", result);
    set(rt, entry, "kind", text(rt, kind));
    set(rt, entry, "previous", previous);
    set(rt, entry, "reject", make_closure(rt, reject_body, "", 1, state, result, undefined_value));
    _ = try node_shared.call_map(rt, field(rt, record, "requests"), "set", &.{ id, entry });
    const message = object.create_plain_object(rt);
    try node_shared.set_property(rt, message, "cmd", text(rt, worker_cmd));
    try node_shared.set_property(rt, message, "type", text(rt, kind));
    try node_shared.set_property(rt, message, "id", id);
    _ = try node_shared.call_method(rt, child, "send", &.{message});
    return result;
}

//
// Rejects the promise in the closure's second slot with the first argument.
//
pub fn reject_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    promise.reject_promise(rt, define.slots_of(call.callee)[1], argument(call, 0));
    return undefined_value;
}

//
// Settles a request with the worker's reply: cpuUsage subtracts the previous reading when it
// was given one, as node's taker does.
//
pub fn settle_request(rt: *Runtime, entry: Value, result: Value) Thrown!void {
    const target = field(rt, entry, "promise");
    const previous = field(rt, entry, "previous");
    if (is_text(rt, field(rt, entry, "kind"), "cpuUsage") and to_boolean(previous)) {
        const made = object.create_plain_object(rt);
        for ([_][]const u8{ "user", "system" }) |name| {
            const current = value_module.to_number_unchecked(try node_shared.property(rt, result, name));
            const before = value_module.to_number_unchecked(try node_shared.property(rt, previous, name));
            try node_shared.set_property(rt, made, name, value_module.from_number(current - before));
        }
        promise.fulfill_promise(rt, target, made);
        return;
    }
    promise.fulfill_promise(rt, target, result);
}

//
// worker.cpuUsage(prev): checks prev as node does, then asks the worker for its process's
// cpuUsage. Departure: node reads the thread's CPU time; the worker's is its process's.
//
pub fn cpu_usage_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const previous = argument(call, 0);
    if (to_boolean(previous)) {
        try validate(rt, state, "validateObject", &.{ previous, text(rt, "prev") });
        const maximum = value_module.from_number(9007199254740991);
        try validate(rt, state, "validateNumber", &.{ try node_shared.property(rt, previous, "user"), text(rt, "prev.user"), value_module.from_number(0), maximum });
        try validate(rt, state, "validateNumber", &.{ try node_shared.property(rt, previous, "system"), text(rt, "prev.system"), value_module.from_number(0), maximum });
    }
    // node's check for SunOS, where cpuUsage throws ERR_OPERATION_FAILED, is left out: jsn
    // runs on no such system.
    return send_request(rt, state, call.this, "cpuUsage", previous);
}

//
// worker.getHeapStatistics(): asks the worker for its heap statistics. Departure: node gives
// V8's v8.getHeapStatistics() of the worker's isolate; jsn has no V8 heap, so the worker
// answers with node's keys filled from its process.memoryUsage(): total_heap_size from
// heapTotal, used_heap_size from heapUsed, total_physical_size from rss, external_memory
// from external, and 0 for the rest.
//
pub fn get_heap_statistics_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    return send_request(rt, state, call.this, "heapStatistics", undefined_value);
}

//
// worker.getHeapSnapshot(options): a promise that rejects with ERR_WORKER_NOT_RUNNING when
// the worker is gone. Departure: node gives a stream of a V8 heap snapshot of the worker;
// jsn has no heap snapshots, so it rejects with ERR_NOT_IMPLEMENTED.
//
pub fn get_heap_snapshot_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return not_implemented(rt, call, "worker.getHeapSnapshot()");
}

//
// worker.startCpuProfile(options). Departure: node starts V8's CPU profiler in the worker;
// jsn has none, so a running worker's promise rejects with ERR_NOT_IMPLEMENTED.
//
pub fn start_cpu_profile_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return not_implemented(rt, call, "worker.startCpuProfile()");
}

//
// worker.startHeapProfile(options). Departure: node starts V8's sampling heap profiler in
// the worker; jsn has none, so a running worker's promise rejects with ERR_NOT_IMPLEMENTED.
//
pub fn start_heap_profile_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return not_implemented(rt, call, "worker.startHeapProfile()");
}

//
// A promise that rejects with ERR_WORKER_NOT_RUNNING once the worker is gone, and with
// ERR_NOT_IMPLEMENTED for `what` while it runs.
//
pub fn not_implemented(rt: *Runtime, call: *const NativeCall, what: []const u8) Thrown!Value {
    const state = node_shared.state_of(call);
    const record = try record_of(rt, state, call.this);
    const result = promise.create_intrinsic_promise(rt);
    if (field(rt, record, "handle") == null_value) {
        const constructor = try node_shared.state_get(rt, state, "ERR_WORKER_NOT_RUNNING");
        promise.reject_promise(rt, result, try node_shared.make_node_error(rt, constructor, &.{}));
        return result;
    }
    const constructor = try node_shared.read_global(rt, "Error");
    const message = try node_shared.call_method(rt, text(rt, what), "concat", &.{text(rt, " is not implemented in jsn yet")});
    const made = try function.construct(rt, constructor, &.{message}, constructor);
    try node_shared.set_property(rt, made, "code", text(rt, "ERR_NOT_IMPLEMENTED"));
    promise.reject_promise(rt, result, made);
    return result;
}

// ---------------------------------------------------------------------------------------
// The worker's side
// ---------------------------------------------------------------------------------------

//
// Sets this process up as a Worker, as worker_thread.js does for a thread, when the process
// global found the Worker's channel (rt.worker_channel_fd): opens the channel, waits for
// LOAD_SCRIPT, keeps its threadId, name, workerData, environment data and resource limits in
// the module state, makes parentPort, tells the parent it is up and running, and hooks the
// uncaught exception and the exit. Returns whether this process is a Worker.
//
pub fn setup_worker_side(rt: *Runtime, state: Value, shared: Value) Thrown!bool {
    if (rt.worker_channel_fd < 0) {
        return false;
    }
    const emitter = try node_shared.state_get(rt, state, "EventEmitter");
    const target = try function.construct(rt, emitter, &.{}, emitter);
    const channel = try ipc_channel.setup_channel(rt, shared, target, rt.worker_channel_fd, "advanced", false);
    node_shared.state_set(rt, state, "workerChannel", channel);
    node_shared.state_set(rt, state, "workerTarget", target);
    const load = try ipc_channel.receive_sync(rt, channel);
    if (!value_module.is_object(load)) {
        const process = try node_shared.state_get(rt, state, "process");
        _ = try node_shared.call_method(rt, process, "exit", &.{value_module.from_number(1)});
        return false;
    }
    node_shared.state_set(rt, state, "workerThreadId", try node_shared.property(rt, load, "threadId"));
    node_shared.state_set(rt, state, "workerThreadName", try node_shared.property(rt, load, "name"));
    node_shared.state_set(rt, state, "workerData", try node_shared.property(rt, load, "workerData"));
    node_shared.state_set(rt, state, "workerResourceLimits", try node_shared.property(rt, load, "resourceLimits"));
    // assignEnvironmentData(environmentData).
    const data = try node_shared.property(rt, load, "environmentData");
    if (value_module.is_object(data)) {
        const environment_data = try node_shared.state_get(rt, state, "environmentData");
        const array_global = try node_shared.read_global(rt, "Array");
        const entries = try node_shared.call_method(rt, array_global, "from", &.{data});
        const length = try node_shared.array_length(rt, entries);
        var position: u64 = 0;
        while (position < length) : (position += 1) {
            const pair = try node_shared.array_at(rt, entries, position);
            _ = try node_shared.call_map(rt, environment_data, "set", &.{ try node_shared.array_at(rt, pair, 0), try node_shared.array_at(rt, pair, 1) });
        }
    }
    // parentPort: a MessagePort whose other end forwards to the parent, and to which the
    // parent's messages are posted.
    const channel_class = try node_shared.state_get(rt, state, "MessageChannel");
    const ports = try function.construct(rt, channel_class, &.{}, channel_class);
    const public_port = try node_shared.property(rt, ports, "port1");
    const bridge = try node_shared.property(rt, ports, "port2");
    node_shared.state_set(rt, state, "parentPort", public_port);
    node_shared.state_set(rt, state, "workerBridge", bridge);
    const forward = make_closure(rt, forward_to_parent_body, "", 1, state, channel, undefined_value);
    _ = try node_shared.call_method(rt, bridge, "on", &.{ text(rt, "message"), forward });
    _ = try node_shared.call_method(rt, bridge, "unref", &.{});
    const on_internal = make_closure(rt, worker_message_body, "", 2, state, channel, undefined_value);
    _ = try node_shared.call_method(rt, target, "on", &.{ text(rt, "internalMessage"), on_internal });
    const on_disconnect = make_closure(rt, parent_gone_body, "", 0, state, channel, undefined_value);
    _ = try node_shared.call_method(rt, target, "on", &.{ text(rt, "disconnect"), on_disconnect });
    // Messages the parent sent after LOAD_SCRIPT may have arrived with it: they go out now,
    // on the next tick, as later ones do.
    try ipc_channel.on_read(rt, channel, &.{});
    const process = try node_shared.state_get(rt, state, "process");
    if (!to_boolean(try node_shared.property(rt, load, "hasStdin"))) {
        // process.stdin.push(null): the worker's stdin is the null device, which ends at once.
    }
    const on_exit = make_closure(rt, worker_exit_body, "", 0, state, channel, undefined_value);
    _ = try node_shared.call_method(rt, process, "on", &.{ text(rt, "exit"), on_exit });
    rt.fatal_exception_hook = make_closure(rt, worker_fatal_body, "", 1, state, channel, undefined_value);
    try send_to_parent(rt, state, channel, "upAndRunning", null);
    return true;
}

//
// Sends the parent a NODE_WORKER message of type `kind`, with `extra` set on it.
//
pub fn send_to_parent(rt: *Runtime, state: Value, channel: Value, kind: []const u8, extra: ?[]const [2]Value) Thrown!void {
    const target = try node_shared.state_get(rt, state, "workerTarget");
    if (!to_boolean(try node_shared.property(rt, target, "connected"))) {
        return;
    }
    _ = channel;
    const message = object.create_plain_object(rt);
    try node_shared.set_property(rt, message, "cmd", text(rt, worker_cmd));
    try node_shared.set_property(rt, message, "type", text(rt, kind));
    if (extra) |pairs| {
        for (pairs) |pair| {
            try object.set_property(rt, message, try @import("../conversions.zig").to_property_key(rt, pair[0]), pair[1]);
        }
    }
    _ = try node_shared.call_method(rt, target, "send", &.{message});
}

//
// The parentPort bridge's listener: a message posted on parentPort goes to the parent.
//
pub fn forward_to_parent_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = define.slots_of(call.callee)[0];
    const channel = define.slots_of(call.callee)[1];
    try send_to_parent(rt, state, channel, "message", &.{.{ text(rt, "data"), argument(call, 0) }});
    return undefined_value;
}

//
// The parent's internal messages in the worker: a message for parentPort is posted on its
// bridge, and a request is answered from this process.
//
pub fn worker_message_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = define.slots_of(call.callee)[0];
    const channel = define.slots_of(call.callee)[1];
    const message = argument(call, 0);
    if (!is_text(rt, try node_shared.property(rt, message, "cmd"), worker_cmd)) {
        return undefined_value;
    }
    const kind = try node_shared.property(rt, message, "type");
    const process = try node_shared.state_get(rt, state, "process");
    if (is_text(rt, kind, "message")) {
        const bridge = try node_shared.state_get(rt, state, "workerBridge");
        _ = try node_shared.call_method(rt, bridge, "postMessage", &.{try node_shared.property(rt, message, "data")});
    } else if (is_text(rt, kind, "cpuUsage")) {
        const usage = try node_shared.call_method(rt, process, "cpuUsage", &.{});
        try send_to_parent(rt, state, channel, "reply", &.{
            .{ text(rt, "id"), try node_shared.property(rt, message, "id") },
            .{ text(rt, "result"), usage },
        });
    } else if (is_text(rt, kind, "heapStatistics")) {
        const usage = try node_shared.call_method(rt, process, "memoryUsage", &.{});
        const statistics = try heap_statistics(rt, usage);
        try send_to_parent(rt, state, channel, "reply", &.{
            .{ text(rt, "id"), try node_shared.property(rt, message, "id") },
            .{ text(rt, "result"), statistics },
        });
    }
    return undefined_value;
}

//
// Node's v8.getHeapStatistics() keys, filled from process.memoryUsage().
//
pub fn heap_statistics(rt: *Runtime, usage: Value) Thrown!Value {
    const made = object.create_plain_object(rt);
    const keys = [_]struct { name: []const u8, from: ?[]const u8 }{
        .{ .name = "total_heap_size", .from = "heapTotal" },
        .{ .name = "total_heap_size_executable", .from = null },
        .{ .name = "total_physical_size", .from = "rss" },
        .{ .name = "total_available_size", .from = null },
        .{ .name = "used_heap_size", .from = "heapUsed" },
        .{ .name = "heap_size_limit", .from = null },
        .{ .name = "malloced_memory", .from = null },
        .{ .name = "peak_malloced_memory", .from = null },
        .{ .name = "does_zap_garbage", .from = null },
        .{ .name = "number_of_native_contexts", .from = null },
        .{ .name = "number_of_detached_contexts", .from = null },
        .{ .name = "total_global_handles_size", .from = null },
        .{ .name = "used_global_handles_size", .from = null },
        .{ .name = "external_memory", .from = "external" },
    };
    for (keys) |key| {
        var value = value_module.from_number(0);
        if (key.from) |from| {
            value = try node_shared.property(rt, usage, from);
        }
        try node_shared.set_property(rt, made, key.name, value);
    }
    return made;
}

//
// The worker's process 'exit' listener: whatever the channel still queues goes to the parent
// before the process ends, so a message posted just before process.exit arrives, as one
// posted on a thread's port does.
//
pub fn worker_exit_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = define.slots_of(call.callee)[0];
    const channel = define.slots_of(call.callee)[1];
    try drain_bridge(rt, state, channel);
    try ipc_channel.flush_sync(rt, channel);
    return undefined_value;
}

//
// Sends the parent what parentPort posted that its bridge has not delivered yet, taken with
// receiveMessageOnPort, as a thread's port would already have handed it to the parent.
//
pub fn drain_bridge(rt: *Runtime, state: Value, channel: Value) Thrown!void {
    const bridge = try node_shared.state_get(rt, state, "workerBridge");
    const receive = try node_shared.state_get(rt, state, "receiveMessageOnPort");
    while (true) {
        const received = try function.call(rt, receive, undefined_value, &.{bridge});
        if (!value_module.is_object(received)) {
            return;
        }
        try send_to_parent(rt, state, channel, "message", &.{.{ text(rt, "data"), try node_shared.property(rt, received, "message") }});
    }
}

//
// The worker's channel closing: the parent is gone or stopped the worker, and the worker
// ends at once, as its thread would.
//
pub fn parent_gone_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = call;
    platform_module.exit_process(&rt.platform, 1);
}

//
// workerOnGlobalUncaughtException, once nothing took the exception: the error goes to the
// parent as ERROR_MESSAGE, or COULD_NOT_SERIALIZE_ERROR when it cannot be cloned, written out
// before the process exits with code 1.
//
pub fn worker_fatal_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = define.slots_of(call.callee)[0];
    const channel = define.slots_of(call.callee)[1];
    try drain_bridge(rt, state, channel);
    const remember = try make_set(rt);
    const serialized = serialize_error(rt, state, argument(call, 0), remember) catch {
        _ = promise.take_exception(rt);
        try send_to_parent(rt, state, channel, "couldNotSerializeError", null);
        try ipc_channel.flush_sync(rt, channel);
        return undefined_value;
    };
    try send_to_parent(rt, state, channel, "errorMessage", &.{.{ text(rt, "error"), serialized }});
    try ipc_channel.flush_sync(rt, channel);
    return undefined_value;
}

// ---------------------------------------------------------------------------------------
// lib/internal/error_serdes.js
// ---------------------------------------------------------------------------------------

//
// error_serdes.js's kinds of serialized error.
//
pub const serialized_error: f64 = 0;
pub const serialized_object: f64 = 1;
pub const inspected_error: f64 = 2;
pub const inspected_symbol: f64 = 3;
pub const custom_inspected_object: f64 = 4;
pub const circular_reference: f64 = 5;

//
// The error constructors whose instances serializeError keeps as themselves.
//
pub const error_constructor_names = [_][]const u8{
    "AggregateError", "Error", "EvalError", "RangeError", "ReferenceError", "SyntaxError",
    "TypeError", "URIError",
};

//
// serializeError(error, rememberSet): what the worker sends for an uncaught exception, as
// node's does, as an object of its kind and contents instead of node's Buffer of a kind
// byte and V8's serialization, since the channel serializes it anyway: a symbol or a value
// with a custom inspect as their inspection, an error of a built-in error class as its
// class's name and all its properties, the prototypes' first, with a cause serialized the
// same way and an error seen before as a circular reference, anything else as its clone,
// and what cannot be cloned as its inspection.
//
pub fn serialize_error(rt: *Runtime, state: Value, error_value: Value, remember: Value) Thrown!Value {
    const made = object.create_plain_object(rt);
    if (value_module.is_symbol(error_value)) {
        try node_shared.set_property(rt, made, "kind", value_module.from_number(inspected_symbol));
        try node_shared.set_property(rt, made, "text", try inspect_value(rt, state, error_value));
        return made;
    }
    const clone = try node_shared.state_get(rt, state, "structuredClone");
    if (value_module.is_object(error_value) and !object.is_callable(error_value)) {
        const to_string = try node_clone.prototype_method(rt, "Object", "toString");
        const tag = function.call(rt, to_string, error_value, &.{}) catch blk: {
            _ = promise.take_exception(rt);
            break :blk undefined_value;
        };
        if (is_text(rt, tag, "[object Error]")) {
            if (try node_shared.call_method(rt, remember, "has", &.{error_value}) == true_value) {
                try node_shared.set_property(rt, made, "kind", value_module.from_number(circular_reference));
                return made;
            }
            _ = try node_shared.call_method(rt, remember, "add", &.{error_value});
            if (try serialized_error_of(rt, state, clone, error_value, remember)) |serialized| {
                return serialized;
            }
        }
    }
    const custom = symbol_builtins.registered_symbol(rt, text(rt, "nodejs.util.inspect.custom"));
    if (value_module.is_object(error_value) and try object.has_property(rt, error_value, custom)) {
        try node_shared.set_property(rt, made, "kind", value_module.from_number(custom_inspected_object));
        try node_shared.set_property(rt, made, "text", try inspect_value(rt, state, error_value));
        return made;
    }
    if (node_clone.clone_for_message(rt, clone, error_value, undefined_value)) |copy| {
        try node_shared.set_property(rt, made, "kind", value_module.from_number(serialized_object));
        try node_shared.set_property(rt, made, "value", copy);
        return made;
    } else |_| {
        _ = promise.take_exception(rt);
    }
    try node_shared.set_property(rt, made, "kind", value_module.from_number(inspected_error));
    try node_shared.set_property(rt, made, "text", try inspect_value(rt, state, error_value));
    return made;
}

//
// The serializeError branch for an error: the first constructor on its prototype chain that
// is a built-in error class names the class, and its properties are TryGetAllProperties's,
// cloned. Returns null when none is, or when the properties cannot be cloned, so the next
// branch is tried.
//
pub fn serialized_error_of(rt: *Runtime, state: Value, clone: Value, error_value: Value, remember: Value) Thrown!?Value {
    var current = error_value;
    while (current != null_value) {
        const constructor = try own_value(rt, current, "constructor");
        if (to_boolean(constructor)) {
            const name = try own_value(rt, constructor, "name");
            for (error_constructor_names) |known| {
                if (!is_text(rt, name, known)) {
                    continue;
                }
                const properties = try all_properties(rt, state, error_value, error_value, remember);
                const contents = object.create_plain_object(rt);
                try node_shared.set_property(rt, contents, "constructor", name);
                try node_shared.set_property(rt, contents, "properties", properties);
                const copy = node_clone.clone_for_message(rt, clone, contents, undefined_value) catch {
                    _ = promise.take_exception(rt);
                    return null;
                };
                const made = object.create_plain_object(rt);
                try node_shared.set_property(rt, made, "kind", value_module.from_number(serialized_error));
                try node_shared.set_property(rt, made, "contents", copy);
                return made;
            }
        }
        current = try object.get_prototype_of(rt, current);
    }
    return null;
}

//
// TryGetAllProperties(object, target, rememberSet): the property descriptors of `object`
// and its prototypes, the prototypes' first, with a getter's value read from `target`, a
// cause serialized as an error, and functions and symbols left out.
//
pub fn all_properties(rt: *Runtime, state: Value, current: Value, target: Value, remember: Value) Thrown!Value {
    // Lists and reads every own key of the error and its prototypes, Object.prototype's
    // __defineGetter__ and the rest included, so every built-in member is kept wherever this is
    // (docs/tree-shaking.md); the left-out check found a worker's error reading one left out.
    define.keep_all_members();
    const all = object.create_object(rt, null_value);
    if (current == null_value) {
        return all;
    }
    const object_global = try node_shared.read_global(rt, "Object");
    const inherited = try all_properties(rt, state, try object.get_prototype_of(rt, current), target, remember);
    _ = try node_shared.call_method(rt, object_global, "assign", &.{ all, inherited });
    const keys = try node_shared.call_method(rt, object_global, "getOwnPropertyNames", &.{current});
    const length = try node_shared.array_length(rt, keys);
    var position: u64 = 0;
    while (position < length) : (position += 1) {
        const key = try node_shared.array_at(rt, keys, position);
        const descriptor = node_shared.call_method(rt, object_global, "getOwnPropertyDescriptor", &.{ current, key }) catch {
            _ = promise.take_exception(rt);
            continue;
        };
        const getter = try node_shared.property(rt, descriptor, "get");
        if (to_boolean(getter) and !is_text(rt, key, "__proto__")) {
            if (function.call(rt, getter, target, &.{})) |got| {
                try node_shared.set_property(rt, descriptor, "value", got);
                _ = try object.delete(rt, descriptor, define.key_of(rt, "get"));
                _ = try object.delete(rt, descriptor, define.key_of(rt, "set"));
            } else |_| {
                _ = promise.take_exception(rt);
            }
        }
        const property_key = try @import("../conversions.zig").to_property_key(rt, key);
        if (is_text(rt, key, "cause")) {
            const cause = try node_shared.property(rt, descriptor, "value");
            try node_shared.set_property(rt, descriptor, "value", try serialize_error(rt, state, cause, remember));
            try object.set_property(rt, all, property_key, descriptor);
        } else if (try object.has_property(rt, descriptor, define.key_of(rt, "value"))) {
            const held = try node_shared.property(rt, descriptor, "value");
            if (!object.is_callable(held) and !value_module.is_symbol(held)) {
                try object.set_property(rt, all, property_key, descriptor);
            }
        }
    }
    return all;
}

//
// deserializeError(error): the parent's side of serializeError: an error of the class it
// names, made with Object.create from its properties and a Symbol.toStringTag of 'Error',
// its cause deserialized; a clone as itself; an inspection as its text; a symbol as the
// registered symbol of its description; and an object whose custom inspection gives the
// text, or '[Circular object]' for a circular reference.
//
pub fn deserialize_error(rt: *Runtime, serialized: Value) Thrown!Value {
    if (!value_module.is_object(serialized)) {
        return serialized;
    }
    const kind = value_module.to_number_unchecked(try node_shared.property(rt, serialized, "kind"));
    if (kind == serialized_error) {
        const contents = try node_shared.property(rt, serialized, "contents");
        const name = try node_shared.property(rt, contents, "constructor");
        const properties = try node_shared.property(rt, contents, "properties");
        var constructor_name: []const u8 = "Error";
        for (error_constructor_names) |known| {
            if (is_text(rt, name, known)) {
                constructor_name = known;
            }
        }
        const constructor = try node_shared.read_global(rt, constructor_name);
        const tag_descriptor = object.create_object(rt, null_value);
        try node_shared.set_property(rt, tag_descriptor, "value", text(rt, "Error"));
        try node_shared.set_property(rt, tag_descriptor, "configurable", true_value);
        const tag_key = runtime_state.well_known_symbol(rt, .to_string_tag);
        object.define_property_with_attributes(rt, properties, tag_key, tag_descriptor, attribute.enumerable);
        const cause = try node_shared.property(rt, properties, "cause");
        if (value_module.is_object(cause) and try object.has_property(rt, cause, define.key_of(rt, "value"))) {
            try node_shared.set_property(rt, cause, "value", try deserialize_error(rt, try node_shared.property(rt, cause, "value")));
        }
        const object_global = try node_shared.read_global(rt, "Object");
        return node_shared.call_method(rt, object_global, "create", &.{ try node_shared.property(rt, constructor, "prototype"), properties });
    }
    if (kind == serialized_object) {
        return node_shared.property(rt, serialized, "value");
    }
    const shown = try node_shared.property(rt, serialized, "text");
    if (kind == inspected_error) {
        return shown;
    }
    if (kind == inspected_symbol) {
        const length = string.length_of(shown);
        const description = try node_shared.call_method(rt, shown, "substring", &.{
            value_module.from_number(7),
            value_module.from_number(@as(f64, @floatFromInt(length)) - 1),
        });
        return symbol_builtins.registered_symbol(rt, description);
    }
    const made = object.create_object(rt, null_value);
    var custom_text = shown;
    if (kind == circular_reference) {
        custom_text = text(rt, "[Circular object]");
    }
    const custom = symbol_builtins.registered_symbol(rt, text(rt, "nodejs.util.inspect.custom"));
    const giver = define.create_function(rt, give_text_body, text(rt, ""), 0);
    define.slots_of(giver)[0] = custom_text;
    object.define_property_with_attributes(rt, made, custom, giver, attribute.default_data);
    return made;
}

//
// A custom inspect that gives the text in its first slot.
//
pub fn give_text_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    return define.slots_of(call.callee)[0];
}

//
// Returns the value of the own data property `name` of `target`, or undefined.
//
pub fn own_value(rt: *Runtime, target: Value, name: []const u8) Thrown!Value {
    const object_global = try node_shared.read_global(rt, "Object");
    const descriptor = try node_shared.call_method(rt, object_global, "getOwnPropertyDescriptor", &.{ target, text(rt, name) });
    if (!value_module.is_object(descriptor)) {
        return undefined_value;
    }
    return node_shared.property(rt, descriptor, "value");
}

//
// util.inspect(value), through node:internal/errors' inspect.
//
pub fn inspect_value(rt: *Runtime, state: Value, value: Value) Thrown!Value {
    const inspect = try node_shared.state_get(rt, state, "inspect");
    return function.call(rt, inspect, undefined_value, &.{value});
}

//
// Makes an empty Set.
//
pub fn make_set(rt: *Runtime) Thrown!Value {
    const set_global = try node_shared.read_global(rt, "Set");
    return function.construct(rt, set_global, &.{}, set_global);
}

//
// Returns a field of a record.
//
pub fn field(rt: *Runtime, record: Value, name: []const u8) Value {
    return ipc_channel.field(rt, record, name);
}

//
// Stores a field on a record.
//
pub fn set(rt: *Runtime, record: Value, name: []const u8, value: Value) void {
    ipc_channel.set_field(rt, record, name, value);
}

test {
    _ = @import("node-worker.test.zig");
}
