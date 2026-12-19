//
// Tests node-trace-events.zig: createTracing's checks, a Tracing's enable, disable, getters
// and inspect method, and the sorted list getEnabledCategories gives.
//

const std = @import("std");
const define = @import("define.zig");
const function = @import("../function.zig");
const node_modules_test = @import("node-modules.test.zig");
const node_perf_hooks = @import("node-perf-hooks.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;

fn text(rt: *Runtime, bytes: []const u8) Value {
    return string.string_from_latin1(rt, bytes);
}

fn get(rt: *Runtime, target: Value, name: []const u8) !Value {
    return object.get_property(rt, target, define.key_of(rt, name));
}

fn list(rt: *Runtime, values: []const Value) !Value {
    const made = node_shared.make_array(rt);
    for (values) |value| {
        _ = try node_shared.array_push(rt, made, value);
    }
    return made;
}

fn tracing_for(rt: *Runtime, create: Value, categories: Value) !Value {
    const options = object.create_plain_object(rt);
    try object.set_property(rt, options, define.key_of(rt, "categories"), categories);
    return function.call(rt, create, undefined_value, &.{options});
}

fn call_method(rt: *Runtime, target: Value, name: []const u8) !Value {
    return function.call(rt, try get(rt, target, name), target, &.{});
}

fn expect_text(rt: *Runtime, value: Value, expected: []const u8) !void {
    try testing.expect(value_module.is_string(value));
    try testing.expect(string.equals_latin1(rt, value, expected));
}

test "Tracing objects turn their categories on and off" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const create = modules.export_of("node:trace_events", "createTracing");
    const enabled = modules.export_of("node:trace_events", "getEnabledCategories");
    try testing.expectEqual(undefined_value, try function.call(rt, enabled, undefined_value, &.{}));
    const first = try tracing_for(rt, create, try list(rt, &.{ text(rt, "v8"), text(rt, "node.perf"), text(rt, "v8") }));
    const second = try tracing_for(rt, create, try list(rt, &.{ text(rt, "node.perf"), text(rt, "a") }));
    try testing.expectEqual(value_module.false_value, try get(rt, first, "enabled"));
    try expect_text(rt, try get(rt, first, "categories"), "v8,node.perf,v8");
    _ = try call_method(rt, first, "enable");
    _ = try call_method(rt, first, "enable");
    _ = try call_method(rt, second, "enable");
    try testing.expectEqual(value_module.true_value, try get(rt, first, "enabled"));
    try expect_text(rt, try function.call(rt, enabled, undefined_value, &.{}), "a,node.perf,v8");
    _ = try call_method(rt, first, "disable");
    _ = try call_method(rt, first, "disable");
    try expect_text(rt, try function.call(rt, enabled, undefined_value, &.{}), "a,node.perf");
    _ = try call_method(rt, second, "disable");
    try testing.expectEqual(undefined_value, try function.call(rt, enabled, undefined_value, &.{}));

    const key = try node_perf_hooks.inspect_custom_key(rt);
    const inspect = try object.get_property(rt, first, key);
    const shown = try function.call(rt, inspect, first, &.{ value_module.from_number(2), object.create_plain_object(rt) });
    try testing.expect(value_module.is_string(shown));
    try testing.expectEqual(first, try function.call(rt, inspect, first, &.{value_module.from_number(-1)}));

    var created: usize = 0;
    while (created < 11) : (created += 1) {
        const many = try tracing_for(rt, create, try list(rt, &.{text(rt, "c")}));
        _ = try call_method(rt, many, "enable");
    }
    try expect_text(rt, try function.call(rt, enabled, undefined_value, &.{}), "c");

    const plain = object.create_plain_object(rt);
    const prototype = try object.get_prototype_of(rt, first);
    const names = [_][]const u8{ "enable", "disable" };
    for (names) |name| {
        const method = try get(rt, prototype, name);
        try testing.expect(test_runtime.outcome_of(rt, function.call(rt, method, plain, &.{})) == .thrown);
    }
    try testing.expect(test_runtime.outcome_of(rt, function.call(rt, create, undefined_value, &.{})) == .thrown);
    try testing.expect(test_runtime.outcome_of(rt, tracing_for(rt, create, node_shared.make_array(rt))) == .thrown);
    try testing.expect(test_runtime.outcome_of(rt, tracing_for(rt, create, text(rt, "x"))) == .thrown);
    const class = try get(rt, prototype, "constructor");
    try testing.expect(test_runtime.outcome_of(rt, function.call(rt, class, undefined_value, &.{})) == .thrown);
    const odd = try function.construct(rt, class, &.{value_module.from_number(5)}, class);
    _ = try call_method(rt, odd, "enable");
}
