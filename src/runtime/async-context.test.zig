//
// Tests async-context.zig: frames, id allocation, hook dispatch and the
// destroy queue, against a full runtime with hook records made here the way
// node-async-hooks makes them.
//

const std = @import("std");
const async_context = @import("async-context.zig");
const define = @import("builtins/define.zig");
const node_shared = @import("builtins/node-shared.zig");
const object = @import("object.zig");
const property_table = @import("property-table.zig");
const runtime_state = @import("runtime-state.zig");
const string = @import("string.zig");
const test_runtime = @import("test-runtime.zig");
const value_module = @import("value.zig");

const testing = std.testing;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;

//
// A hook callback that records its name and first argument into the events
// array in its state, and throws when the state holds "throwValue".
//
fn hook_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const events = try node_shared.state_get(rt, state, "events");
    const name = try node_shared.state_get(rt, state, "hookName");
    _ = try node_shared.array_push(rt, events, name);
    if (call.arguments.len > 0) {
        _ = try node_shared.array_push(rt, events, define.argument(call, 0));
    }
    if (call.arguments.len > 1) {
        _ = try node_shared.array_push(rt, events, define.argument(call, 1));
    }
    const thrown = try node_shared.state_get(rt, state, "throwValue");
    if (thrown != value_module.undefined_value) {
        return runtime_state.throw_value(rt, thrown);
    }
    return value_module.undefined_value;
}

//
// Makes a hook record holding callbacks for every name, recording into
// `events`, and enables it on the runtime. Returns the record.
//
fn enable_hook(rt: *Runtime, events: Value) !Value {
    const record = object.create_plain_object(rt);
    const names = [_][]const u8{ "init", "before", "after", "destroy", "promiseResolve" };
    for (names) |name| {
        const state = node_shared.make_state(rt);
        node_shared.state_set(rt, state, "events", events);
        node_shared.state_set(rt, state, "hookName", node_shared.text_value(rt, name));
        const callback = node_shared.make_plain_function(rt, hook_body, name, 1, state);
        node_shared.define_data(
            rt,
            record,
            name,
            callback,
            property_table.attribute.default_data,
        );
    }
    node_shared.define_data(
        rt,
        record,
        "enabled",
        value_module.true_value,
        property_table.attribute.default_data,
    );
    const hooks = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, hooks, record);
    rt.async_hooks = hooks;
    rt.async_hooks_enabled = 1;
    return record;
}

//
// Joins the recorded events with commas for one comparison.
//
fn joined(rt: *Runtime, events: Value) !Value {
    return node_shared.call_method(rt, events, "join", &.{node_shared.text_value(rt, ",")});
}

test "capture and enter round-trip the execution frame" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const main = async_context.capture(rt);
    try testing.expectEqual(@as(i64, 1), main.id);
    try testing.expectEqual(@as(i64, 0), main.trigger_id);
    const previous = async_context.enter(rt, .{
        .context = value_module.true_value,
        .id = 9,
        .trigger_id = 1,
        .resource = value_module.false_value,
    });
    try testing.expectEqual(@as(i64, 9), rt.async_execution_id);
    try testing.expectEqual(@as(i64, 1), rt.async_trigger_id);
    try testing.expectEqual(value_module.true_value, rt.async_context);
    try testing.expectEqual(value_module.false_value, rt.async_execution_resource);
    const inside = async_context.capture(rt);
    try testing.expectEqual(@as(i64, 9), inside.id);
    async_context.restore(rt, previous);
    try testing.expectEqual(@as(i64, 1), rt.async_execution_id);
    try testing.expectEqual(value_module.undefined_value, rt.async_context);
}

test "allocate_id hands out increasing ids and notifies init" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const first = async_context.allocate_id(rt, "Timeout", value_module.undefined_value);
    const second = async_context.allocate_id(rt, "Immediate", value_module.undefined_value);
    try testing.expect(second > first);
    try testing.expect(!async_context.hooks_enabled(rt));
    try testing.expect(!async_context.has_hook(rt, "init"));
    const events = node_shared.make_array(rt);
    _ = try enable_hook(rt, events);
    try testing.expect(async_context.hooks_enabled(rt));
    try testing.expect(async_context.has_hook(rt, "init"));
    try testing.expect(async_context.has_hook(rt, "promiseResolve"));
    try testing.expect(!async_context.has_hook(rt, "missing"));
    const resource = object.create_plain_object(rt);
    const third = async_context.allocate_id(rt, "Timeout", resource);
    try testing.expect(third > second);
    const shown = try joined(rt, events);
    const expected = try std.fmt.allocPrint(
        testing.allocator,
        "init,{d},Timeout",
        .{third},
    );
    defer testing.allocator.free(expected);
    try testing.expect(string.equals_latin1(rt, shown, expected));
    const triggered = async_context.allocate_id_triggered_by(
        rt,
        "PROMISE",
        42,
        resource,
    );
    try testing.expect(triggered > third);
}

test "notify dispatches before, after and promiseResolve and drops throws" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const events = node_shared.make_array(rt);
    _ = try enable_hook(rt, events);
    async_context.notify_before(rt, 5);
    async_context.notify_after(rt, 5);
    async_context.notify_promise_resolve(rt, 6);
    async_context.notify_one(rt, "destroy", 7);
    async_context.notify_init(rt, 8, "TEST", 1, object.create_plain_object(rt));
    try testing.expect(
        string.equals_latin1(
            rt,
            try joined(rt, events),
            "before,5,after,5,promiseResolve,6,destroy,7,init,8,TEST",
        ),
    );
    rt.async_hooks_enabled = 0;
    async_context.notify_before(rt, 9);
    try testing.expect(
        string.equals_latin1(
            rt,
            try joined(rt, events),
            "before,5,after,5,promiseResolve,6,destroy,7,init,8,TEST",
        ),
    );
}

test "a throwing hook callback is dropped and stops the rest" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const events = node_shared.make_array(rt);
    const first = try enable_hook(rt, events);
    const second = try enable_hook(rt, events);
    const hooks = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, hooks, first);
    _ = try node_shared.array_push(rt, hooks, second);
    rt.async_hooks = hooks;
    rt.async_hooks_enabled = 2;
    const before = try node_shared.property(rt, first, "before");
    const state = define.slots_of(before)[0];
    node_shared.state_set(rt, state, "throwValue", node_shared.text_value(rt, "boom"));
    async_context.notify_before(rt, 3);
    try testing.expectEqual(value_module.undefined_value, rt.pending_exception);
    try testing.expect(
        string.equals_latin1(rt, try joined(rt, events), "before,3"),
    );
}

test "destroy queue drains in order and reports work queued while draining" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    try testing.expect(!async_context.destroy_queued(rt));
    try testing.expect(!async_context.drain_destroy(rt));
    const events = node_shared.make_array(rt);
    _ = try enable_hook(rt, events);
    async_context.queue_destroy(rt, 10);
    async_context.queue_destroy(rt, 11);
    try testing.expect(async_context.destroy_queued(rt));
    // The queue is the runtime's own list, which needs no Array.prototype.
    try testing.expectEqual(value_module.null_value, try object.get_prototype_of(rt, rt.async_destroy_queue));
    try testing.expect(async_context.drain_destroy(rt));
    try testing.expect(!async_context.destroy_queued(rt));
    try testing.expect(
        string.equals_latin1(rt, try joined(rt, events), "destroy,10,destroy,11"),
    );
}

test "hook record lookup tolerates missing and non-object records" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const hooks = node_shared.make_array(rt);
    try testing.expectEqual(
        @as(?Value, null),
        async_context.hook_record_at(rt, hooks, 0),
    );
    _ = try node_shared.array_push(rt, hooks, value_module.from_number(5));
    try testing.expectEqual(
        @as(?Value, null),
        async_context.hook_record_at(rt, hooks, 0),
    );
    const record = object.create_plain_object(rt);
    _ = try node_shared.array_push(rt, hooks, record);
    try testing.expectEqual(record, async_context.hook_record_at(rt, hooks, 1).?);
    try testing.expectEqual(
        value_module.undefined_value,
        async_context.record_property(rt, record, "init").?,
    );
    const callback = node_shared.make_plain_function(
        rt,
        hook_body,
        "init",
        1,
        node_shared.make_state(rt),
    );
    node_shared.define_data(rt, record, "init", callback, property_table.attribute.default_data);
    try testing.expectEqual(
        callback,
        async_context.record_property(rt, record, "init").?,
    );
    node_shared.define_data(
        rt,
        record,
        "before",
        value_module.from_number(5),
        property_table.attribute.default_data,
    );
    try testing.expectEqual(
        value_module.from_number(5),
        async_context.record_property(rt, record, "before").?,
    );
    rt.async_hooks = hooks;
    rt.async_hooks_enabled = 1;
    async_context.notify(rt, "missing", &.{value_module.from_number(1)});
}

test "shared symbols are stable and hold data on objects" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const id = async_context.id_symbol(rt);
    try testing.expectEqual(id, async_context.id_symbol(rt));
    const trigger = async_context.trigger_symbol(rt);
    const frame = async_context.context_frame_symbol(rt);
    try testing.expect(id != trigger);
    try testing.expect(id != frame);
    const target = object.create_plain_object(rt);
    async_context.define_symbol_data(rt, target, id, value_module.from_number(12));
    try testing.expectEqual(
        value_module.from_number(12),
        async_context.symbol_data(rt, target, id),
    );
    try testing.expectEqual(
        value_module.undefined_value,
        async_context.symbol_data(rt, target, trigger),
    );
    try testing.expectEqual(
        value_module.undefined_value,
        async_context.symbol_data(rt, value_module.from_number(5), id),
    );
    try testing.expectEqual(
        value_module.undefined_value,
        async_context.symbol_data(rt, value_module.undefined_value, id),
    );
}
