//
// Tests node-internal-fixed-queue.zig, node's lib/internal/fixed_queue.js: the ring buffer's
// empty and full checks, the queue growing past one buffer and shrinking back, and the pool
// of emptied buffers.
//

const std = @import("std");
const fixed_queue = @import("node-internal-fixed-queue.zig");
const function = @import("../function.zig");
const node_shared = @import("node-shared.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;

test "a FixedQueue keeps order across buffers and pools the emptied ones" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try fixed_queue.create_classes(rt);
    const class = try node_shared.state_get(rt, state, "FixedQueue");
    const queue = try function.construct(rt, class, &.{}, class);
    try testing.expectEqual(value_module.true_value, try node_shared.call_method(rt, queue, "isEmpty", &.{}));
    // One buffer holds kSize - 1 items, so 3000 need two.
    var index: f64 = 0;
    while (index < 3000) : (index += 1) {
        _ = try node_shared.call_method(rt, queue, "push", &.{value_module.from_number(index)});
    }
    const head = try node_shared.property(rt, queue, "head");
    try testing.expect(head != try node_shared.property(rt, queue, "tail"));
    index = 0;
    while (index < 3000) : (index += 1) {
        try testing.expectEqual(value_module.from_number(index), try node_shared.call_method(rt, queue, "shift", &.{}));
    }
    try testing.expectEqual(value_module.null_value, try node_shared.call_method(rt, queue, "shift", &.{}));
    try testing.expectEqual(value_module.true_value, try node_shared.call_method(rt, queue, "isEmpty", &.{}));
    // The first buffer went to the pool, reset, and a new queue takes it.
    const pool = try node_shared.state_get(rt, state, "pool");
    try testing.expectEqual(value_module.from_number(1), try node_shared.property(rt, pool, "length"));
    const pooled = try node_shared.array_at(rt, pool, 0);
    try testing.expectEqual(value_module.from_number(0), try node_shared.property(rt, pooled, "top"));
    const second = try function.construct(rt, class, &.{}, class);
    try testing.expectEqual(pooled, try node_shared.property(rt, second, "head"));
    try testing.expectEqual(value_module.from_number(0), try node_shared.property(rt, pool, "length"));
}

test "a FixedCircularBuffer wraps and says when it is full" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try fixed_queue.create_classes(rt);
    const class = try node_shared.state_get(rt, state, "FixedCircularBuffer");
    const buffer = try function.construct(rt, class, &.{}, class);
    try testing.expectEqual(value_module.from_number(2048), try node_shared.property(rt, try node_shared.property(rt, buffer, "list"), "length"));
    try testing.expectEqual(value_module.null_value, try node_shared.call_method(rt, buffer, "shift", &.{}));
    try node_shared.set_property(rt, buffer, "top", value_module.from_number(2047));
    _ = try node_shared.call_method(rt, buffer, "push", &.{value_module.from_number(9)});
    try testing.expectEqual(value_module.from_number(0), try node_shared.property(rt, buffer, "top"));
    try node_shared.set_property(rt, buffer, "bottom", value_module.from_number(1));
    try testing.expectEqual(value_module.true_value, try node_shared.call_method(rt, buffer, "isFull", &.{}));
    // Constructors need new.
    try test_runtime.expect_thrown(rt, test_runtime.outcome_of(rt, function.call(rt, class, value_module.undefined_value, &.{})), "TypeError");
}
