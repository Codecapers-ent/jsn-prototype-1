//
// undici's lib/util/timers.js, as node v26.15.0 bundles it (undici 8.14.1): the FastTimer
// class, whose timers share one Node.js timer that ticks about twice a second, for the
// long timeouts of a connection (keep-alive, headers and body), and setTimeout, which
// uses a Node.js timer for a delay of up to a second. fastNow, fastNowTimeout and
// fastTimers live in the fetch module's state. docs/fetch.md explains the design.
//

const std = @import("std");
const define = @import("define.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const value_module = @import("../value.zig");
const u = @import("node-undici-shared.zig");

const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = u.argument;
const undefined_value = u.undefined_value;
const null_value = u.null_value;
const true_value = u.true_value;

const resolution_ms: f64 = 1e3;
const tick_ms: f64 = (1000 >> 1) - 1;
const not_in_list: f64 = -2;
const to_be_cleared: f64 = -1;
const pending: f64 = 0;
const active: f64 = 1;

pub fn setup(rt: *Runtime, state: Value) Thrown!void {
    try u.make_symbols(rt, state, &.{.{ "timers.kFastTimer", "kFastTimer" }});
    node_shared.state_set(rt, state, "timers.fastNow", u.number(0));
    node_shared.state_set(rt, state, "timers.fastNowTimeout", undefined_value);
    node_shared.state_set(rt, state, "timers.fastTimers", u.array(rt));
    const timer = try u.make_class(rt, state, construct_fast_timer, "FastTimer", 3, try u.global(rt, "Object"));
    try u.method(rt, state, timer, "refresh", timer_refresh, 0);
    try u.method(rt, state, timer, "clear", timer_clear, 0);
    node_shared.state_set(rt, state, "FastTimer", timer);
}

fn on_tick(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    try tick_once(rt, node_shared.state_of(call_info));
    return undefined_value;
}

fn tick_once(rt: *Runtime, state: Value) Thrown!void {
    const fast_now = u.num(try u.held(rt, state, "timers.fastNow")) + tick_ms;
    node_shared.state_set(rt, state, "timers.fastNow", u.number(fast_now));
    const fast_timers = try u.held(rt, state, "timers.fastTimers");
    var idx: u64 = 0;
    var len = try u.length_of(rt, fast_timers);
    while (idx < len) {
        const timer = try u.at(rt, fast_timers, idx);
        const timer_state = u.num(try u.get(rt, timer, "_state"));
        if (timer_state == pending) {
            try u.put(rt, timer, "_idleStart", u.number(u.num(try u.held(rt, state, "timers.fastNow")) - tick_ms));
            try u.put(rt, timer, "_state", u.number(active));
        } else if (timer_state == active and u.num(try u.held(rt, state, "timers.fastNow")) >= u.num(try u.get(rt, timer, "_idleStart")) + u.num(try u.get(rt, timer, "_idleTimeout"))) {
            try u.put(rt, timer, "_state", u.number(to_be_cleared));
            try u.put(rt, timer, "_idleStart", u.number(-1));
            _ = try u.invoke(rt, try u.get(rt, timer, "_onTimeout"), timer, &.{try u.get(rt, timer, "_timerArg")});
        }
        if (u.num(try u.get(rt, timer, "_state")) == to_be_cleared) {
            try u.put(rt, timer, "_state", u.number(not_in_list));
            len -= 1;
            if (len != 0) {
                try object.set_property(rt, fast_timers, u.number(@floatFromInt(idx)), try u.at(rt, fast_timers, len));
            }
        } else {
            idx += 1;
        }
    }
    try u.put(rt, fast_timers, "length", u.number(@floatFromInt(len)));
    if (len != 0) try refresh_timeout(rt, state);
}

fn refresh_timeout(rt: *Runtime, state: Value) Thrown!void {
    const current = try u.held(rt, state, "timers.fastNowTimeout");
    if (!u.nullish(current) and u.truthy(try u.get(rt, current, "refresh"))) {
        _ = try u.call(rt, current, "refresh", &.{});
    } else {
        _ = try u.invoke(rt, try u.global(rt, "clearTimeout"), undefined_value, &.{current});
        const callback = node_shared.make_plain_function(rt, on_tick, "onTick", 0, state);
        const made = try u.invoke(rt, try u.global(rt, "setTimeout"), undefined_value, &.{ callback, u.number(tick_ms) });
        node_shared.state_set(rt, state, "timers.fastNowTimeout", made);
        if (!u.nullish(made)) _ = try u.call(rt, made, "unref", &.{});
    }
}

pub fn construct_fast_timer(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    try node_shared.require_new(rt, call_info, "FastTimer");
    const prototype = try node_shared.prototype_from_new_target(rt, call_info, try u.get(rt, try u.held(rt, state, "FastTimer"), "prototype"));
    const self = object.create_object(rt, prototype);
    try u.sput(rt, state, self, "timers.kFastTimer", true_value);
    try u.put(rt, self, "_state", u.number(not_in_list));
    try u.put(rt, self, "_idleTimeout", u.number(-1));
    try u.put(rt, self, "_idleStart", u.number(-1));
    try u.put(rt, self, "_onTimeout", undefined_value);
    try u.put(rt, self, "_timerArg", undefined_value);
    try u.put(rt, self, "_onTimeout", argument(call_info, 0));
    try u.put(rt, self, "_idleTimeout", argument(call_info, 1));
    try u.put(rt, self, "_timerArg", argument(call_info, 2));
    _ = try u.call(rt, self, "refresh", &.{});
    return self;
}

fn timer_refresh(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const self = call_info.this;
    const fast_timers = try u.held(rt, state, "timers.fastTimers");
    if (u.num(try u.get(rt, self, "_state")) == not_in_list) try u.push(rt, fast_timers, self);
    if (!u.truthy(try u.held(rt, state, "timers.fastNowTimeout")) or try u.length_of(rt, fast_timers) == 1) try refresh_timeout(rt, state);
    try u.put(rt, self, "_state", u.number(pending));
    return undefined_value;
}

fn timer_clear(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    try u.put(rt, call_info.this, "_state", u.number(to_be_cleared));
    try u.put(rt, call_info.this, "_idleStart", u.number(-1));
    return undefined_value;
}

//
// timers.setTimeout(callback, delay, arg): a Node.js timer for a delay of up to a second,
// otherwise a FastTimer.
//
pub fn set_timeout(rt: *Runtime, state: Value, callback: Value, delay: f64, arg: Value) Thrown!Value {
    if (delay <= resolution_ms) return u.invoke(rt, try u.global(rt, "setTimeout"), undefined_value, &.{ callback, u.number(delay), arg });
    return u.construct(rt, try u.held(rt, state, "FastTimer"), &.{ callback, u.number(delay), arg });
}

pub fn clear_timeout(rt: *Runtime, state: Value, timeout: Value) Thrown!void {
    if (u.truthy(try u.sget(rt, state, timeout, "timers.kFastTimer"))) {
        _ = try u.call(rt, timeout, "clear", &.{});
    } else {
        _ = try u.invoke(rt, try u.global(rt, "clearTimeout"), undefined_value, &.{timeout});
    }
}

pub fn set_fast_timeout(rt: *Runtime, state: Value, callback: Value, delay: f64, arg: Value) Thrown!Value {
    return u.construct(rt, try u.held(rt, state, "FastTimer"), &.{ callback, u.number(delay), arg });
}

pub fn clear_fast_timeout(rt: *Runtime, timeout: Value) Thrown!void {
    _ = try u.call(rt, timeout, "clear", &.{});
}

pub fn now(rt: *Runtime, state: Value) Thrown!f64 {
    return u.num(try u.held(rt, state, "timers.fastNow"));
}

test {
    _ = std;
    _ = null_value;
}
