//
// undici's lib/dispatcher/pool-base.js, pool.js and fixed-queue.js and lib/util/stats.js,
// as node v26.15.0 bundles them (undici 8.14.1): the Pool of Clients for one origin, its
// queue of requests that wait for a free client, and the stats objects. docs/fetch.md
// explains the design.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const operators = @import("../operators.zig");
const runtime_state = @import("../runtime-state.zig");
const value_module = @import("../value.zig");
const errors = @import("node-undici-errors.zig");
const dispatchers = @import("node-undici.zig");
const u = @import("node-undici-shared.zig");

const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = u.argument;
const undefined_value = u.undefined_value;
const null_value = u.null_value;
const true_value = u.true_value;
const false_value = u.false_value;

const pool_symbols = [_][2][]const u8{
    // pool-base.js
    .{ "pool.kClients", "clients" },                 .{ "pool.kNeedDrain", "needDrain" },
    .{ "pool.kQueue", "queue" },                     .{ "pool.kClosedResolve", "closed resolve" },
    .{ "pool.kOnDrain", "onDrain" },                 .{ "pool.kOnConnect", "onConnect" },
    .{ "pool.kOnDisconnect", "onDisconnect" },       .{ "pool.kOnConnectionError", "onConnectionError" },
    .{ "pool.kOnClientBusy", "on client busy" },     .{ "pool.kOnClientDrain", "on client drain" },
    .{ "pool.kDrainQueue", "drain queue" },          .{ "pool.kGetDispatcher", "get dispatcher" },
    .{ "pool.kHasDispatcher", "has dispatcher" },    .{ "pool.kAddClient", "add client" },
    .{ "pool.kRemoveClient", "remove client" },      .{ "pool.kRetireClient", "retire client" },
    .{ "pool.kRetiring", "retiring clients" },       .{ "pool.kShiftQueue", "shift queue" },
    .{ "pool.kAbortQueued", "abort queued" },
    // pool.js
    .{ "pool.kOptions", "options" },                 .{ "pool.kConnections", "connections" },
    .{ "pool.kFactory", "factory" },                 .{ "pool.kProtocol", "protocol" },
    .{ "pool.kProtocolProbe", "protocol probe" },
};

const k_size = 2048;
const k_mask = k_size - 1;

pub fn create_classes(rt: *Runtime, state: Value) Thrown!void {
    try u.make_symbols(rt, state, &pool_symbols);
    const object_class = try u.global(rt, "Object");
    const client_stats = try u.make_class(rt, state, construct_client_stats, "ClientStats", 1, object_class);
    node_shared.state_set(rt, state, "ClientStats", client_stats);
    const pool_stats = try u.make_class(rt, state, construct_pool_stats, "PoolStats", 1, object_class);
    node_shared.state_set(rt, state, "PoolStats", pool_stats);

    const buffer = try u.make_class(rt, state, construct_circular_buffer, "FixedCircularBuffer", 0, object_class);
    try u.method(rt, state, buffer, "isEmpty", buffer_is_empty, 0);
    try u.method(rt, state, buffer, "isFull", buffer_is_full, 0);
    try u.method(rt, state, buffer, "push", buffer_push, 1);
    try u.method(rt, state, buffer, "shift", buffer_shift, 0);
    node_shared.state_set(rt, state, "FixedCircularBuffer", buffer);
    const queue = try u.make_class(rt, state, construct_fixed_queue, "FixedQueue", 0, object_class);
    try u.method(rt, state, queue, "isEmpty", queue_is_empty, 0);
    try u.method(rt, state, queue, "push", queue_push, 1);
    try u.method(rt, state, queue, "shift", queue_shift, 0);
    node_shared.state_set(rt, state, "FixedQueue", queue);

    const queued = try u.make_class(rt, state, construct_queued_request, "QueuedRequest", 2, try u.held(rt, state, "AsyncResource"));
    try u.method(rt, state, queued, "dispatch", queued_dispatch, 1);
    node_shared.state_set(rt, state, "QueuedRequest", queued);

    const base = try u.make_class(rt, state, construct_pool_base, "PoolBase", 1, try u.held(rt, state, "DispatcherBase"));
    try u.symbol_method(rt, state, base, "pool.kOnDrain", pool_on_drain, 3);
    try u.symbol_method(rt, state, base, "pool.kOnClientBusy", pool_nothing, 0);
    try u.symbol_method(rt, state, base, "pool.kOnClientDrain", pool_nothing, 0);
    try u.symbol_method(rt, state, base, "pool.kDrainQueue", pool_drain_queue, 2);
    try u.symbol_method(rt, state, base, "pool.kShiftQueue", pool_shift_queue, 0);
    try u.symbol_method(rt, state, base, "pool.kAbortQueued", pool_abort_queued, 2);
    try u.symbol_getter(rt, state, base, "kBusy", pool_busy);
    try u.symbol_getter(rt, state, base, "kHasConnectedClient", pool_has_connected_client);
    try u.symbol_getter(rt, state, base, "kConnected", pool_connected);
    try u.symbol_getter(rt, state, base, "kFree", pool_free);
    try u.symbol_getter(rt, state, base, "kPending", pool_pending);
    try u.symbol_getter(rt, state, base, "kRunning", pool_running);
    try u.symbol_getter(rt, state, base, "kSize", pool_size);
    try u.getter(rt, state, base, "stats", pool_stats_getter);
    try u.symbol_method(rt, state, base, "kClose", pool_close, 0);
    try u.symbol_method(rt, state, base, "kDestroy", pool_destroy, 1);
    try u.symbol_method(rt, state, base, "kDispatch", pool_dispatch, 2);
    try u.symbol_method(rt, state, base, "pool.kHasDispatcher", pool_base_has_dispatcher, 0);
    try u.symbol_method(rt, state, base, "pool.kAddClient", pool_add_client, 1);
    try u.symbol_method(rt, state, base, "pool.kRetireClient", pool_retire_client, 1);
    try u.symbol_method(rt, state, base, "pool.kRemoveClient", pool_remove_client, 1);
    node_shared.state_set(rt, state, "PoolBase", base);

    const pool = try u.make_class(rt, state, construct_pool, "Pool", 0, base);
    try u.symbol_method(rt, state, pool, "pool.kOnClientBusy", pool_on_client_busy, 1);
    try u.symbol_method(rt, state, pool, "pool.kOnClientDrain", pool_on_client_drain, 1);
    try u.symbol_method(rt, state, pool, "pool.kGetDispatcher", pool_get_dispatcher, 0);
    try u.symbol_method(rt, state, pool, "pool.kHasDispatcher", pool_has_dispatcher, 0);
    node_shared.state_set(rt, state, "Pool", pool);
}

fn plain_instance(rt: *Runtime, call_info: *const NativeCall, state: Value, class_name: []const u8) Thrown!Value {
    try node_shared.require_new(rt, call_info, class_name);
    const prototype = try node_shared.prototype_from_new_target(rt, call_info, try u.get(rt, try u.held(rt, state, class_name), "prototype"));
    return object.create_object(rt, prototype);
}

// ---------------------------------------------------------------------------------------
// ClientStats and PoolStats

pub fn construct_client_stats(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const made = try plain_instance(rt, call_info, state, "ClientStats");
    const client = argument(call_info, 0);
    try u.put(rt, made, "connected", try u.sget(rt, state, client, "kConnected"));
    try u.put(rt, made, "pending", try u.sget(rt, state, client, "kPending"));
    try u.put(rt, made, "running", try u.sget(rt, state, client, "kRunning"));
    try u.put(rt, made, "size", try u.sget(rt, state, client, "kSize"));
    return made;
}

pub fn construct_pool_stats(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const made = try plain_instance(rt, call_info, state, "PoolStats");
    const pool = argument(call_info, 0);
    try u.put(rt, made, "connected", try u.sget(rt, state, pool, "kConnected"));
    try u.put(rt, made, "free", try u.sget(rt, state, pool, "kFree"));
    try u.put(rt, made, "pending", try u.sget(rt, state, pool, "kPending"));
    try u.put(rt, made, "queued", try u.sget(rt, state, pool, "kQueued"));
    try u.put(rt, made, "running", try u.sget(rt, state, pool, "kRunning"));
    try u.put(rt, made, "size", try u.sget(rt, state, pool, "kSize"));
    return made;
}

// ---------------------------------------------------------------------------------------
// FixedCircularBuffer and FixedQueue

pub fn construct_circular_buffer(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const made = try plain_instance(rt, call_info, state, "FixedCircularBuffer");
    try u.put(rt, made, "bottom", u.number(0));
    try u.put(rt, made, "top", u.number(0));
    const list = try u.construct_global(rt, "Array", &.{u.number(k_size)});
    try u.put(rt, made, "list", try u.call(rt, list, "fill", &.{undefined_value}));
    try u.put(rt, made, "next", null_value);
    return made;
}

fn index_field(rt: *Runtime, target: Value, name: []const u8) Thrown!u32 {
    return @intFromFloat(u.num(try u.get(rt, target, name)));
}

pub fn buffer_is_empty(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    return u.boolean(operators.strictly_equal(rt, try u.get(rt, call_info.this, "top"), try u.get(rt, call_info.this, "bottom")));
}

pub fn buffer_is_full(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const top = try index_field(rt, call_info.this, "top");
    return u.boolean(((top + 1) & k_mask) == try index_field(rt, call_info.this, "bottom"));
}

pub fn buffer_push(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const top = try index_field(rt, call_info.this, "top");
    try node_shared.array_set(rt, try u.get(rt, call_info.this, "list"), top, argument(call_info, 0));
    try u.put(rt, call_info.this, "top", u.number(@floatFromInt((top + 1) & k_mask)));
    return undefined_value;
}

pub fn buffer_shift(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const bottom = try index_field(rt, call_info.this, "bottom");
    const list = try u.get(rt, call_info.this, "list");
    const next_item = try u.at(rt, list, bottom);
    if (next_item == undefined_value) return null_value;
    try node_shared.array_set(rt, list, bottom, undefined_value);
    try u.put(rt, call_info.this, "bottom", u.number(@floatFromInt((bottom + 1) & k_mask)));
    return next_item;
}

pub fn construct_fixed_queue(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const made = try plain_instance(rt, call_info, state, "FixedQueue");
    const buffer = try u.construct(rt, try u.held(rt, state, "FixedCircularBuffer"), &.{});
    try u.put(rt, made, "tail", buffer);
    try u.put(rt, made, "head", buffer);
    return made;
}

pub fn queue_is_empty(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    return u.call(rt, try u.get(rt, call_info.this, "head"), "isEmpty", &.{});
}

pub fn queue_push(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const self = call_info.this;
    if (u.truthy(try u.call(rt, try u.get(rt, self, "head"), "isFull", &.{}))) {
        const buffer = try u.construct(rt, try u.held(rt, state, "FixedCircularBuffer"), &.{});
        try u.put(rt, try u.get(rt, self, "head"), "next", buffer);
        try u.put(rt, self, "head", buffer);
    }
    _ = try u.call(rt, try u.get(rt, self, "head"), "push", &.{argument(call_info, 0)});
    return undefined_value;
}

pub fn queue_shift(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const self = call_info.this;
    const tail = try u.get(rt, self, "tail");
    const next = try u.call(rt, tail, "shift", &.{});
    if (u.truthy(try u.call(rt, tail, "isEmpty", &.{})) and try u.get(rt, tail, "next") != null_value) {
        try u.put(rt, self, "tail", try u.get(rt, tail, "next"));
        try u.put(rt, tail, "next", null_value);
    }
    return next;
}

// ---------------------------------------------------------------------------------------
// QueuedRequest

pub fn construct_queued_request(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    try node_shared.require_new(rt, call_info, "QueuedRequest");
    const made = try u.super_construct(rt, try u.held(rt, state, "AsyncResource"), &.{u.text(rt, "UNDICI_POOL_QUEUED_REQUEST")}, call_info.new_target);
    try u.put(rt, made, "opts", argument(call_info, 0));
    try u.put(rt, made, "handler", argument(call_info, 1));
    try u.put(rt, made, "queued", true_value);
    return made;
}

pub fn queued_dispatch(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const self = call_info.this;
    const dispatcher = argument(call_info, 0);
    return u.call(rt, self, "runInAsyncScope", &.{ try u.get(rt, dispatcher, "dispatch"), dispatcher, try u.get(rt, self, "opts"), try u.get(rt, self, "handler") });
}

// ---------------------------------------------------------------------------------------
// PoolBase

fn clients_of(rt: *Runtime, state: Value, pool: Value) Thrown!Value {
    return u.sget(rt, state, pool, "pool.kClients");
}

//
// closeClients(pool): closes every live client and waits for the retiring ones.
//
fn close_clients(rt: *Runtime, state: Value, pool: Value) Thrown!Value {
    const close_all = u.array(rt);
    const clients = try clients_of(rt, state, pool);
    var index: u64 = 0;
    while (index < try u.length_of(rt, clients)) : (index += 1) {
        const client = try u.at(rt, clients, index);
        if (!u.truthy(try u.get(rt, client, "destroyed"))) try u.push(rt, close_all, try u.call(rt, client, "close", &.{}));
    }
    const retiring = try dispatchers.map_values(rt, try u.sget(rt, state, pool, "pool.kRetiring"));
    const count = try u.length_of(rt, retiring);
    index = 0;
    while (index < count) : (index += 1) try u.push(rt, close_all, try u.at(rt, retiring, index));
    return u.promise_all(rt, close_all);
}

pub fn construct_pool_base(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    try node_shared.require_new(rt, call_info, "PoolBase");
    return super_pool_base(rt, state, argument(call_info, 0), call_info.new_target);
}

//
// PoolBase as super(): DispatcherBase, then PoolBase's fields.
//
pub fn super_pool_base(rt: *Runtime, state: Value, opts: Value, new_target: Value) Thrown!Value {
    const self = try dispatchers.super_dispatcher_base(rt, state, opts, new_target);
    try u.sput(rt, state, self, "pool.kQueue", try u.construct(rt, try u.held(rt, state, "FixedQueue"), &.{}));
    try u.sput(rt, state, self, "kQueued", u.number(0));
    try u.sput(rt, state, self, "pool.kClients", u.array(rt));
    try u.sput(rt, state, self, "pool.kRetiring", try u.construct_global(rt, "Map", &.{}));
    try u.sput(rt, state, self, "pool.kNeedDrain", false_value);
    try u.sput(rt, state, self, "pool.kOnConnect", u.closure(rt, pool_emit, "", 2, state, try event_context(rt, self, "connect")));
    try u.sput(rt, state, self, "pool.kOnDisconnect", u.closure(rt, pool_emit, "", 3, state, try event_context(rt, self, "disconnect")));
    try u.sput(rt, state, self, "pool.kOnConnectionError", u.closure(rt, pool_emit, "", 3, state, try event_context(rt, self, "connectionError")));
    return self;
}

fn event_context(rt: *Runtime, self: Value, name: []const u8) Thrown!Value {
    const context = u.plain(rt);
    try u.put(rt, context, "self", self);
    try u.put(rt, context, "event", u.text(rt, name));
    return context;
}

pub fn pool_emit(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const context = u.context_of(call_info);
    const self = try u.get(rt, context, "self");
    const event = try u.get(rt, context, "event");
    const targets = try dispatchers.prepend(rt, self, argument(call_info, 1));
    if (u.is_text(rt, event, "connect")) {
        _ = try u.call(rt, self, "emit", &.{ event, argument(call_info, 0), targets });
    } else {
        _ = try u.call(rt, self, "emit", &.{ event, argument(call_info, 0), targets, argument(call_info, 2) });
    }
    return undefined_value;
}

pub fn pool_nothing(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    _ = rt;
    _ = call_info;
    return undefined_value;
}

fn queued_count(rt: *Runtime, state: Value, pool: Value) Thrown!f64 {
    return u.num(try u.sget(rt, state, pool, "kQueued"));
}

fn then_resolve(rt: *Runtime, state: Value, pool: Value) Thrown!Value {
    return u.call(rt, try close_clients(rt, state, pool), "then", &.{try u.sget(rt, state, pool, "pool.kClosedResolve")});
}

//
// [kOnDrain](client, origin, targets): hands queued requests to the drained client.
//
pub fn pool_on_drain(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const self = call_info.this;
    const client = argument(call_info, 0);
    const origin = argument(call_info, 1);
    const targets = argument(call_info, 2);
    if (u.truthy(try u.get(rt, client, "closed")) or u.truthy(try u.get(rt, client, "destroyed"))) return undefined_value;
    var need_drain = false;
    _ = try u.scall(rt, state, self, "pool.kOnClientDrain", &.{client});
    while (!need_drain) {
        const item = try u.scall(rt, state, self, "pool.kShiftQueue", &.{});
        if (!u.truthy(item)) break;
        need_drain = !u.truthy(try u.call(rt, item, "dispatch", &.{client}));
    }
    try u.sput(rt, state, client, "pool.kNeedDrain", u.boolean(need_drain));
    if (need_drain) {
        _ = try u.scall(rt, state, self, "pool.kOnClientBusy", &.{client});
        if (try queued_count(rt, state, self) > 0) {
            return u.scall(rt, state, self, "pool.kDrainQueue", &.{ origin, targets });
        }
    }
    if (!need_drain and u.truthy(try u.sget(rt, state, self, "pool.kNeedDrain"))) {
        try u.sput(rt, state, self, "pool.kNeedDrain", false_value);
        _ = try u.call(rt, self, "emit", &.{ u.text(rt, "drain"), origin, try dispatchers.prepend(rt, self, targets) });
    }
    if (u.truthy(try u.sget(rt, state, self, "pool.kClosedResolve")) and try queued_count(rt, state, self) == 0) {
        return then_resolve(rt, state, self);
    }
    return undefined_value;
}

//
// [kDrainQueue](origin, targets): hands queued requests to free or new clients.
//
pub fn pool_drain_queue(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const self = call_info.this;
    const origin = argument(call_info, 0);
    const targets = argument(call_info, 1);
    var has_dispatcher = true;
    while (try queued_count(rt, state, self) > 0) {
        const dispatcher = u.scall(rt, state, self, "pool.kGetDispatcher", &.{}) catch {
            const thrown = u.take_exception(rt);
            const item = try u.scall(rt, state, self, "pool.kShiftQueue", &.{});
            const handler = try u.get(rt, item, "handler");
            _ = try u.call(rt, item, "runInAsyncScope", &.{ try u.get(rt, handler, "onResponseError"), handler, null_value, thrown });
            has_dispatcher = !u.truthy(try u.get(rt, self, "destroyed")) and u.truthy(try u.scall(rt, state, self, "pool.kHasDispatcher", &.{false_value}));
            continue;
        };
        if (!u.truthy(dispatcher)) {
            has_dispatcher = false;
            break;
        }
        const item = try u.scall(rt, state, self, "pool.kShiftQueue", &.{});
        if (!u.truthy(try u.call(rt, item, "dispatch", &.{dispatcher}))) {
            try u.sput(rt, state, dispatcher, "pool.kNeedDrain", true_value);
            _ = try u.scall(rt, state, self, "pool.kOnClientBusy", &.{dispatcher});
            has_dispatcher = u.truthy(try u.scall(rt, state, self, "pool.kHasDispatcher", &.{false_value}));
            if (!has_dispatcher) break;
        }
    }
    if (has_dispatcher and u.truthy(try u.sget(rt, state, self, "pool.kNeedDrain"))) {
        try u.sput(rt, state, self, "pool.kNeedDrain", false_value);
        _ = try u.call(rt, self, "emit", &.{ u.text(rt, "drain"), origin, try dispatchers.prepend(rt, self, targets) });
    }
    if (u.truthy(try u.sget(rt, state, self, "pool.kClosedResolve")) and try queued_count(rt, state, self) == 0) {
        return then_resolve(rt, state, self);
    }
    return undefined_value;
}

//
// [kShiftQueue](): the next live queued request, skipping aborted ones.
//
pub fn pool_shift_queue(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const self = call_info.this;
    const queue = try u.sget(rt, state, self, "pool.kQueue");
    var item = try u.call(rt, queue, "shift", &.{});
    while (item != null_value and try u.get(rt, item, "queued") == false_value) {
        item = try u.call(rt, queue, "shift", &.{});
    }
    if (item != null_value) {
        try u.sput(rt, state, self, "kQueued", u.number(try queued_count(rt, state, self) - 1));
        try u.put(rt, item, "queued", false_value);
    }
    return item;
}

//
// [kAbortQueued](item, reason).
//
pub fn pool_abort_queued(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const self = call_info.this;
    const item = argument(call_info, 0);
    const reason = argument(call_info, 1);
    if (!u.truthy(try u.get(rt, item, "queued"))) return undefined_value;
    const handler = try u.get(rt, item, "handler");
    try u.put(rt, item, "queued", false_value);
    try u.put(rt, item, "opts", null_value);
    try u.put(rt, item, "handler", null_value);
    try u.sput(rt, state, self, "kQueued", u.number(try queued_count(rt, state, self) - 1));
    const controller = try @import("node-undici-request.zig").create_aborted_controller(rt, state, reason);
    _ = try u.call(rt, item, "runInAsyncScope", &.{ try u.get(rt, handler, "onResponseError"), handler, controller, reason });
    if (u.truthy(try u.sget(rt, state, self, "pool.kClosedResolve")) and try queued_count(rt, state, self) == 0) {
        _ = try then_resolve(rt, state, self);
    }
    return undefined_value;
}

pub fn pool_busy(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    return u.sget(rt, node_shared.state_of(call_info), call_info.this, "pool.kNeedDrain");
}

pub fn pool_has_connected_client(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const clients = try clients_of(rt, state, call_info.this);
    var index: u64 = 0;
    while (index < try u.length_of(rt, clients)) : (index += 1) {
        if (u.truthy(try u.sget(rt, state, try u.at(rt, clients, index), "kConnected"))) return true_value;
    }
    return false_value;
}

fn sum_clients(rt: *Runtime, state: Value, pool: Value, comptime name: []const u8, start: Value) Thrown!Value {
    var total = start;
    const clients = try u.call(rt, try u.global(rt, "Array"), "from", &.{try clients_of(rt, state, pool)});
    const count = try u.length_of(rt, clients);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        total = try operators.add(rt, total, try u.sget(rt, state, try u.at(rt, clients, index), name));
    }
    return total;
}

pub fn pool_connected(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    return sum_clients(rt, node_shared.state_of(call_info), call_info.this, "kConnected", u.number(0));
}

pub fn pool_free(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    var total = u.number(0);
    const clients = try u.call(rt, try u.global(rt, "Array"), "from", &.{try clients_of(rt, state, call_info.this)});
    const count = try u.length_of(rt, clients);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const client = try u.at(rt, clients, index);
        const connected = try u.sget(rt, state, client, "kConnected");
        const need_drain = try u.sget(rt, state, client, "pool.kNeedDrain");
        // connected && !needDrain
        const term = if (u.truthy(connected)) u.boolean(!u.truthy(need_drain)) else connected;
        total = try operators.add(rt, total, term);
    }
    return total;
}

pub fn pool_pending(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    return sum_clients(rt, state, call_info.this, "kPending", try u.sget(rt, state, call_info.this, "kQueued"));
}

pub fn pool_running(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    return sum_clients(rt, node_shared.state_of(call_info), call_info.this, "kRunning", u.number(0));
}

pub fn pool_size(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    return sum_clients(rt, state, call_info.this, "kSize", try u.sget(rt, state, call_info.this, "kQueued"));
}

pub fn pool_stats_getter(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    return u.construct(rt, try u.held(rt, state, "PoolStats"), &.{call_info.this});
}

pub fn pool_close(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const self = call_info.this;
    if (try queued_count(rt, state, self) == 0) return close_clients(rt, state, self);
    const resolvers = try u.call(rt, try u.global(rt, "Promise"), "withResolvers", &.{});
    try u.sput(rt, state, self, "pool.kClosedResolve", try u.get(rt, resolvers, "resolve"));
    return u.get(rt, resolvers, "promise");
}

pub fn pool_destroy(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const self = call_info.this;
    const failure = argument(call_info, 0);
    while (true) {
        const item = try u.scall(rt, state, self, "pool.kShiftQueue", &.{});
        if (!u.truthy(item)) break;
        _ = try u.call(rt, try u.get(rt, item, "handler"), "onResponseError", &.{ null_value, failure });
    }
    const destroy_all = u.array(rt);
    const clients = try clients_of(rt, state, self);
    var index: u64 = 0;
    while (index < try u.length_of(rt, clients)) : (index += 1) {
        try u.push(rt, destroy_all, try u.call(rt, try u.at(rt, clients, index), "destroy", &.{failure}));
    }
    const retiring = try u.call(rt, try u.global(rt, "Array"), "from", &.{try u.call(rt, try u.sget(rt, state, self, "pool.kRetiring"), "keys", &.{})});
    const count = try u.length_of(rt, retiring);
    index = 0;
    while (index < count) : (index += 1) try u.push(rt, destroy_all, try u.call(rt, try u.at(rt, retiring, index), "destroy", &.{failure}));
    return u.promise_all(rt, destroy_all);
}

pub fn queued_abort_hook(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const context = u.context_of(call_info);
    return u.scall(rt, state, try u.get(rt, context, "pool"), "pool.kAbortQueued", &.{ try u.get(rt, context, "item"), argument(call_info, 0) });
}

//
// [kDispatch](opts, handler): a free client takes the request, or it waits in the queue.
//
pub fn pool_dispatch(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const self = call_info.this;
    const opts = argument(call_info, 0);
    const handler = argument(call_info, 1);
    const dispatcher = try u.scall(rt, state, self, "pool.kGetDispatcher", &.{});
    if (!u.truthy(dispatcher)) {
        const item = try u.construct(rt, try u.held(rt, state, "QueuedRequest"), &.{ opts, handler });
        try u.sput(rt, state, self, "pool.kNeedDrain", true_value);
        _ = try u.call(rt, try u.sget(rt, state, self, "pool.kQueue"), "push", &.{item});
        try u.sput(rt, state, self, "kQueued", u.number(try queued_count(rt, state, self) + 1));
        const on_queued = try u.sget(rt, state, opts, "kQueuedAbort");
        if (on_queued != undefined_value) {
            const context = u.plain(rt);
            try u.put(rt, context, "pool", self);
            try u.put(rt, context, "item", item);
            _ = try u.invoke(rt, on_queued, opts, &.{u.closure(rt, queued_abort_hook, "", 1, state, context)});
        }
    } else if (!u.truthy(try u.call(rt, dispatcher, "dispatch", &.{ opts, handler }))) {
        try u.sput(rt, state, dispatcher, "pool.kNeedDrain", true_value);
        _ = try u.scall(rt, state, self, "pool.kOnClientBusy", &.{dispatcher});
        try u.sput(rt, state, self, "pool.kNeedDrain", u.boolean(!u.truthy(try u.scall(rt, state, self, "pool.kHasDispatcher", &.{}))));
    }
    return u.boolean(!u.truthy(try u.sget(rt, state, self, "pool.kNeedDrain")));
}

fn usable(rt: *Runtime, state: Value, dispatcher: Value) Thrown!bool {
    return !u.truthy(try u.sget(rt, state, dispatcher, "pool.kNeedDrain")) and
        try u.get(rt, dispatcher, "closed") != true_value and
        try u.get(rt, dispatcher, "destroyed") != true_value;
}

pub fn pool_base_has_dispatcher(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const clients = try clients_of(rt, state, call_info.this);
    var index: u64 = 0;
    while (index < try u.length_of(rt, clients)) : (index += 1) {
        if (try usable(rt, state, try u.at(rt, clients, index))) return true_value;
    }
    return false_value;
}

pub fn pool_add_client(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const self = call_info.this;
    const client = argument(call_info, 0);
    const on_drain = try u.call(rt, try u.sget(rt, state, self, "pool.kOnDrain"), "bind", &.{ self, client });
    var chained = try u.call(rt, client, "on", &.{ u.text(rt, "drain"), on_drain });
    chained = try u.call(rt, chained, "on", &.{ u.text(rt, "connect"), try u.sget(rt, state, self, "pool.kOnConnect") });
    chained = try u.call(rt, chained, "on", &.{ u.text(rt, "disconnect"), try u.sget(rt, state, self, "pool.kOnDisconnect") });
    _ = try u.call(rt, chained, "on", &.{ u.text(rt, "connectionError"), try u.sget(rt, state, self, "pool.kOnConnectionError") });
    try u.push(rt, try clients_of(rt, state, self), client);
    if (u.truthy(try u.sget(rt, state, self, "pool.kNeedDrain"))) {
        const context = u.plain(rt);
        try u.put(rt, context, "pool", self);
        try u.put(rt, context, "client", client);
        try u.queue_microtask(rt, u.closure(rt, add_client_drain, "", 0, state, context));
    }
    return self;
}

pub fn add_client_drain(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const context = u.context_of(call_info);
    const self = try u.get(rt, context, "pool");
    const client = try u.get(rt, context, "client");
    if (u.truthy(try u.sget(rt, state, self, "pool.kNeedDrain")) and !u.truthy(try u.sget(rt, state, client, "pool.kNeedDrain"))) {
        const targets = u.array(rt);
        try u.push(rt, targets, client);
        try u.push(rt, targets, self);
        _ = try u.scall(rt, state, self, "pool.kOnDrain", &.{ client, try u.sget(rt, state, client, "kUrl"), targets });
    }
    return undefined_value;
}

//
// [kRetireClient](client): out of rotation, closing, and waited for by close.
//
pub fn pool_retire_client(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const self = call_info.this;
    const client = argument(call_info, 0);
    const clients = try clients_of(rt, state, self);
    const idx = try u.call(rt, clients, "indexOf", &.{client});
    if (u.num(idx) != -1) _ = try u.call(rt, clients, "splice", &.{ idx, u.number(1) });
    const retiring = try u.sget(rt, state, self, "pool.kRetiring");
    if (u.truthy(try u.get(rt, client, "destroyed")) or u.truthy(try u.call(rt, retiring, "has", &.{client}))) return undefined_value;
    const resolvers = try u.call(rt, try u.global(rt, "Promise"), "withResolvers", &.{});
    _ = try u.call(rt, retiring, "set", &.{ client, try u.get(rt, resolvers, "promise") });
    const context = u.plain(rt);
    try u.put(rt, context, "done", false_value);
    try u.put(rt, context, "retiring", retiring);
    try u.put(rt, context, "client", client);
    try u.put(rt, context, "resolve", try u.get(rt, resolvers, "resolve"));
    _ = try u.call(rt, client, "close", &.{u.closure(rt, retired, "", 0, state, context)});
    return undefined_value;
}

pub fn retired(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const context = u.context_of(call_info);
    if (!u.truthy(try u.get(rt, context, "done"))) {
        try u.put(rt, context, "done", true_value);
        _ = try u.call(rt, try u.get(rt, context, "retiring"), "delete", &.{try u.get(rt, context, "client")});
        _ = try u.invoke(rt, try u.get(rt, context, "resolve"), undefined_value, &.{});
    }
    return undefined_value;
}

pub fn pool_remove_client(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const self = call_info.this;
    _ = try u.scall(rt, state, self, "pool.kRetireClient", &.{argument(call_info, 0)});
    const clients = try clients_of(rt, state, self);
    var any = false;
    var index: u64 = 0;
    while (index < try u.length_of(rt, clients)) : (index += 1) {
        if (try usable(rt, state, try u.at(rt, clients, index))) {
            any = true;
            break;
        }
    }
    try u.sput(rt, state, self, "pool.kNeedDrain", u.boolean(!any));
    return undefined_value;
}

// ---------------------------------------------------------------------------------------
// Pool

pub fn pool_default_factory(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    return u.construct(rt, try u.held(rt, state, "Client"), &.{ argument(call_info, 0), argument(call_info, 1) });
}

//
// shouldCreateProtocolProbe(pool, dispatcher).
//
fn should_create_protocol_probe(rt: *Runtime, state: Value, pool: Value, dispatcher: Value) Thrown!bool {
    if (!try operators.instance_of(rt, dispatcher, try u.held(rt, state, "Client"))) return false;
    if (u.is_text(rt, try u.sget(rt, state, pool, "pool.kProtocol"), "h1")) return false;
    const options = try u.sget(rt, state, pool, "pool.kOptions");
    if (try u.get(rt, options, "useH2c") == true_value) return true;
    return u.is_text(rt, try u.get(rt, try u.sget(rt, state, pool, "kUrl"), "protocol"), "https:") and try u.get(rt, options, "allowH2") != false_value;
}

//
// createClient(pool).
//
fn create_client(rt: *Runtime, state: Value, pool: Value) Thrown!Value {
    const dispatcher = try u.invoke(rt, try u.sget(rt, state, pool, "pool.kFactory"), pool, &.{ try u.sget(rt, state, pool, "kUrl"), try u.sget(rt, state, pool, "pool.kOptions") });
    if (try should_create_protocol_probe(rt, state, pool, dispatcher)) {
        try u.sput(rt, state, pool, "pool.kProtocolProbe", dispatcher);
    }
    _ = try u.scall(rt, state, pool, "pool.kAddClient", &.{dispatcher});
    return dispatcher;
}

fn is_finite_number(value: Value) bool {
    return value_module.is_number(value) and std.math.isFinite(u.num(value));
}

pub fn construct_pool(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    try node_shared.require_new(rt, call_info, "Pool");
    const origin = argument(call_info, 0);
    var given = argument(call_info, 1);
    if (given == undefined_value) given = u.plain(rt);
    const connections = try u.get(rt, given, "connections");
    var factory = try u.get(rt, given, "factory");
    if (factory == undefined_value) factory = node_shared.make_plain_function(rt, pool_default_factory, "defaultFactory", 2, state);
    var connect = try u.get(rt, given, "connect");
    const names = [_][]const u8{ "connectTimeout", "tls", "maxCachedSessions", "socketPath", "autoSelectFamily", "autoSelectFamilyAttemptTimeout", "allowH2", "useH2c", "clientTtl" };
    var picked: [names.len]Value = undefined;
    for (names, 0..) |name, index| picked[index] = try u.get(rt, given, name);
    const connect_timeout = picked[0];
    const tls = picked[1];
    const max_cached_sessions = picked[2];
    const socket_path = picked[3];
    const auto_select_family = picked[4];
    const auto_select_family_attempt_timeout = picked[5];
    const allow_h2 = picked[6];
    const use_h2c = picked[7];
    const client_ttl = picked[8];
    const options = try dispatchers.rest_of(rt, given, &(.{ "connections", "factory", "connect" } ++ names));
    if (!u.nullish(connections) and (!is_finite_number(connections) or u.num(connections) < 0)) {
        return errors.throw(rt, state, "InvalidArgumentError", "invalid connections");
    }
    if (!u.is_function(rt, factory)) return errors.throw(rt, state, "InvalidArgumentError", "factory must be a function.");
    if (!u.nullish(connect) and !u.is_function(rt, connect) and !value_module.is_object(connect)) {
        return errors.throw(rt, state, "InvalidArgumentError", "connect must be a function or an object");
    }
    if (!u.is_function(rt, connect)) {
        const fields = u.plain(rt);
        try u.put(rt, fields, "maxCachedSessions", max_cached_sessions);
        try u.put(rt, fields, "allowH2", allow_h2);
        try u.put(rt, fields, "useH2c", use_h2c);
        try u.put(rt, fields, "socketPath", socket_path);
        try u.put(rt, fields, "timeout", connect_timeout);
        var family = undefined_value;
        if (value_module.is_boolean(auto_select_family)) {
            family = u.plain(rt);
            try u.put(rt, family, "autoSelectFamily", auto_select_family);
            try u.put(rt, family, "autoSelectFamilyAttemptTimeout", auto_select_family_attempt_timeout);
        }
        connect = try @import("node-undici-connect.zig").build_connector(rt, state, try u.spread(rt, &.{ tls, fields, family, connect }));
    }
    const self = try super_pool_base(rt, state, options, call_info.new_target);
    try u.sput(rt, state, self, "pool.kConnections", if (u.truthy(connections)) connections else null_value);
    try u.sput(rt, state, self, "kUrl", try @import("node-undici-util.zig").parse_origin(rt, state, origin));
    const extra = u.plain(rt);
    try u.put(rt, extra, "connect", connect);
    try u.put(rt, extra, "allowH2", allow_h2);
    try u.put(rt, extra, "useH2c", use_h2c);
    try u.put(rt, extra, "clientTtl", client_ttl);
    try u.put(rt, extra, "socketPath", socket_path);
    try u.sput(rt, state, self, "pool.kOptions", try u.spread(rt, &.{ try dispatchers.deep_clone(rt, options), extra }));
    try u.sput(rt, state, self, "pool.kFactory", factory);
    try u.sput(rt, state, self, "pool.kProtocol", null_value);
    try u.sput(rt, state, self, "pool.kProtocolProbe", null_value);
    const context = u.plain(rt);
    try u.put(rt, context, "pool", self);
    try u.put(rt, context, "clientTtl", client_ttl);
    _ = try u.call(rt, self, "on", &.{ u.text(rt, "connect"), u.closure(rt, pool_on_connect, "", 2, state, context) });
    _ = try u.call(rt, self, "on", &.{ u.text(rt, "disconnect"), u.closure(rt, pool_on_disconnect, "", 2, state, context) });
    _ = try u.call(rt, self, "on", &.{ u.text(rt, "connectionError"), u.closure(rt, pool_on_connection_error, "", 2, state, context) });
    return self;
}

//
// The pool's 'connect' listener: stamps the targets for clientTtl, notes the protocol, and
// releases the protocol probe.
//
pub fn pool_on_connect(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const context = u.context_of(call_info);
    const self = try u.get(rt, context, "pool");
    const origin = argument(call_info, 0);
    const targets = argument(call_info, 1);
    const client_ttl = try u.get(rt, context, "clientTtl");
    const count = try u.length_of(rt, targets);
    if (!u.nullish(client_ttl) and try u.less(rt, u.number(0), client_ttl)) {
        var index: u64 = 0;
        while (index < count) : (index += 1) {
            const stamp = u.plain(rt);
            try u.put(rt, stamp, "ttl", try u.call(rt, try u.global(rt, "Date"), "now", &.{}));
            _ = try u.call(rt, try u.global(rt, "Object"), "assign", &.{ try u.at(rt, targets, index), stamp });
        }
    }
    const client = try u.at(rt, targets, count -% 1);
    if (try operators.instance_of(rt, client, try u.held(rt, state, "Client"))) {
        try u.sput(rt, state, self, "pool.kProtocol", try u.optional(rt, try u.sget(rt, state, client, "kHTTPContext"), "version"));
    }
    if (operators.strictly_equal(rt, client, try u.sget(rt, state, self, "pool.kProtocolProbe"))) {
        const probe = u.plain(rt);
        try u.put(rt, probe, "pool", self);
        try u.put(rt, probe, "client", client);
        try u.put(rt, probe, "origin", origin);
        try u.put(rt, probe, "targets", try u.call(rt, targets, "slice", &.{u.number(1)}));
        const release = u.closure(rt, release_probe, "releaseProbe", 0, state, probe);
        const session = try u.sget(rt, state, client, "kHTTP2Session");
        if (!u.is_text(rt, try u.sget(rt, state, self, "pool.kProtocol"), "h2") or u.truthy(try u.sget(rt, state, session, "kRemoteSettings"))) {
            _ = try u.invoke(rt, release, undefined_value, &.{});
        } else {
            _ = try u.call(rt, session, "once", &.{ u.text(rt, "remoteSettings"), release });
        }
    }
    return undefined_value;
}

pub fn release_probe(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const probe = u.context_of(call_info);
    const self = try u.get(rt, probe, "pool");
    const client = try u.get(rt, probe, "client");
    if (operators.strictly_equal(rt, client, try u.sget(rt, state, self, "pool.kProtocolProbe"))) {
        try u.sput(rt, state, self, "pool.kProtocolProbe", null_value);
        if (!u.truthy(try u.get(rt, self, "destroyed")) and (try queued_count(rt, state, self) > 0 or (!u.truthy(try u.get(rt, self, "closed")) and u.truthy(try u.scall(rt, state, self, "pool.kHasDispatcher", &.{false_value}))))) {
            _ = try u.scall(rt, state, self, "pool.kDrainQueue", &.{ try u.get(rt, probe, "origin"), try u.get(rt, probe, "targets") });
        }
    }
    return undefined_value;
}

pub fn pool_on_disconnect(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const self = try u.get(rt, u.context_of(call_info), "pool");
    const targets = argument(call_info, 1);
    if (u.truthy(try u.call(rt, targets, "includes", &.{try u.sget(rt, state, self, "pool.kProtocolProbe")}))) {
        try u.sput(rt, state, self, "pool.kProtocolProbe", null_value);
        _ = try u.scall(rt, state, self, "pool.kDrainQueue", &.{ argument(call_info, 0), try u.call(rt, targets, "slice", &.{u.number(1)}) });
    }
    return undefined_value;
}

pub fn pool_on_connection_error(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const self = try u.get(rt, u.context_of(call_info), "pool");
    const targets = argument(call_info, 1);
    var resume_queued = false;
    const count = try u.length_of(rt, targets);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const target = try u.at(rt, targets, index);
        if (operators.strictly_equal(rt, target, try u.sget(rt, state, self, "pool.kProtocolProbe"))) {
            try u.sput(rt, state, self, "pool.kProtocolProbe", null_value);
            resume_queued = true;
        }
        if (u.truthy(try u.call(rt, try clients_of(rt, state, self), "includes", &.{target}))) {
            _ = try u.scall(rt, state, self, "pool.kRetireClient", &.{target});
        }
    }
    if (resume_queued or try queued_count(rt, state, self) > 0) {
        _ = try u.scall(rt, state, self, "pool.kDrainQueue", &.{ argument(call_info, 0), try u.call(rt, targets, "slice", &.{u.number(1)}) });
    }
    return undefined_value;
}

pub fn pool_on_client_busy(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const self = call_info.this;
    const client = argument(call_info, 0);
    if (try u.sget(rt, state, self, "pool.kProtocolProbe") == null_value and u.truthy(try u.sget(rt, state, client, "kConnecting")) and try should_create_protocol_probe(rt, state, self, client)) {
        try u.sput(rt, state, self, "pool.kProtocolProbe", client);
    }
    return undefined_value;
}

pub fn pool_on_client_drain(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    if (operators.strictly_equal(rt, argument(call_info, 0), try u.sget(rt, state, call_info.this, "pool.kProtocolProbe"))) {
        try u.sput(rt, state, call_info.this, "pool.kProtocolProbe", null_value);
    }
    return undefined_value;
}

//
// Whether a client is stale for clientTtl.
//
fn is_stale(rt: *Runtime, client: Value, client_ttl: Value) Thrown!bool {
    if (u.nullish(client_ttl) or !(try u.less(rt, u.number(0), client_ttl))) return false;
    const ttl = try u.get(rt, client, "ttl");
    if (!u.truthy(ttl)) return false;
    const now = try u.call(rt, try u.global(rt, "Date"), "now", &.{});
    return u.less(rt, client_ttl, try operators.numeric(rt, .subtract, now, ttl));
}

fn can_create(rt: *Runtime, state: Value, self: Value) Thrown!bool {
    const connections = try u.sget(rt, state, self, "pool.kConnections");
    if (!u.truthy(connections)) return true;
    return u.less(rt, try u.get(rt, try clients_of(rt, state, self), "length"), connections);
}

pub fn pool_get_dispatcher(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const self = call_info.this;
    const client_ttl = try u.get(rt, try u.sget(rt, state, self, "pool.kOptions"), "clientTtl");
    var index: i64 = 0;
    while (index < @as(i64, @intCast(try u.length_of(rt, try clients_of(rt, state, self))))) : (index += 1) {
        const client = try u.at(rt, try clients_of(rt, state, self), @intCast(index));
        if (try is_stale(rt, client, client_ttl)) {
            _ = try u.scall(rt, state, self, "pool.kRemoveClient", &.{client});
            index -= 1;
        } else if (!u.truthy(try u.sget(rt, state, client, "pool.kNeedDrain"))) {
            return client;
        }
    }
    if (try u.sget(rt, state, self, "pool.kProtocolProbe") != null_value) return undefined_value;
    if (try can_create(rt, state, self)) return create_client(rt, state, self);
    return undefined_value;
}

pub fn pool_has_dispatcher(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const self = call_info.this;
    const create = if (call_info.arguments.len > 0 and call_info.arguments[0] != undefined_value) u.truthy(call_info.arguments[0]) else true;
    const client_ttl = try u.get(rt, try u.sget(rt, state, self, "pool.kOptions"), "clientTtl");
    var index: i64 = 0;
    while (index < @as(i64, @intCast(try u.length_of(rt, try clients_of(rt, state, self))))) : (index += 1) {
        const client = try u.at(rt, try clients_of(rt, state, self), @intCast(index));
        if (try is_stale(rt, client, client_ttl)) {
            _ = try u.scall(rt, state, self, "pool.kRemoveClient", &.{client});
            index -= 1;
        } else if (!u.truthy(try u.sget(rt, state, client, "pool.kNeedDrain"))) {
            return true_value;
        }
    }
    if (try u.sget(rt, state, self, "pool.kProtocolProbe") != null_value) return false_value;
    if (try can_create(rt, state, self)) {
        if (create) _ = try create_client(rt, state, self);
        return true_value;
    }
    return false_value;
}

test {
    _ = conversions;
}
