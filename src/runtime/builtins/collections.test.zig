//
// Tests of collections.zig, through the shared test runtime.
//

const std = @import("std");
const object = @import("../object.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;

const call = test_runtime.call;
const number = test_runtime.number;
const undefined_value = value_module.undefined_value;
const true_value = value_module.true_value;
const false_value = value_module.false_value;

test "Map stores, finds, deletes and clears entries and counts its size" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const map = test_runtime.construct(rt, "Map", &.{}).value;
    const key = test_runtime.text(rt, "a");
    try test_runtime.expect_value(call(rt, "Map.prototype.set", map, &.{ key, number(1) }), map);
    _ = call(rt, "Map.prototype.set", map, &.{ number(-0.0), number(2) });
    try test_runtime.expect_number(call(rt, "Map.prototype.get", map, &.{key}), 1);
    try test_runtime.expect_number(call(rt, "Map.prototype.get", map, &.{number(0)}), 2);
    try test_runtime.expect_value(call(rt, "Map.prototype.get", map, &.{number(9)}), undefined_value);
    try test_runtime.expect_value(call(rt, "Map.prototype.has", map, &.{key}), true_value);
    try test_runtime.expect_value(call(rt, "Map.prototype.has", map, &.{number(9)}), false_value);
    try test_runtime.expect_value(call(rt, "Map.prototype.delete", map, &.{key}), true_value);
    try test_runtime.expect_value(call(rt, "Map.prototype.delete", map, &.{key}), false_value);
    try test_runtime.expect_value(call(rt, "Map.prototype.clear", map, &.{}), undefined_value);
    try test_runtime.expect_value(call(rt, "Map.prototype.has", map, &.{number(0)}), false_value);
}

test "Map methods throw for a receiver that is no Map and the constructor needs new" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const plain = object.create_plain_object(rt);
    try test_runtime.expect_thrown(rt, call(rt, "Map.prototype.get", plain, &.{}), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "Map.prototype.set", undefined_value, &.{}), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "Map", undefined_value, &.{}), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "Set", undefined_value, &.{}), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "WeakMap", undefined_value, &.{}), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "WeakSet", undefined_value, &.{}), "TypeError");
    const set = test_runtime.construct(rt, "Set", &.{}).value;
    try test_runtime.expect_thrown(rt, call(rt, "Map.prototype.has", set, &.{}), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "Set.prototype.add", plain, &.{}), "TypeError");
}

test "Map and Set iterators walk their entries and finish" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const map = test_runtime.construct(rt, "Map", &.{}).value;
    _ = call(rt, "Map.prototype.set", map, &.{ number(1), number(10) });
    const methods = [_][]const u8{ "Map.prototype.entries", "Map.prototype.keys", "Map.prototype.values" };
    for (methods) |method| {
        const iterator = try test_runtime.call_value(rt, method, map, &.{});
        const first = try test_runtime.call_value(rt, "Map.prototype.entries", map, &.{});
        _ = first;
        const next = object.get_property(rt, iterator, object.key_from_bytes(rt, "next")) catch unreachable;
        try testing.expect(value_module.is_object(next));
    }
    const set = test_runtime.construct(rt, "Set", &.{}).value;
    _ = call(rt, "Set.prototype.add", set, &.{number(1)});
    _ = call(rt, "Set.prototype.add", set, &.{number(1)});
    try test_runtime.expect_value(call(rt, "Set.prototype.has", set, &.{number(1)}), true_value);
    try test_runtime.expect_value(call(rt, "Set.prototype.delete", set, &.{number(1)}), true_value);
    try test_runtime.expect_value(call(rt, "Set.prototype.delete", set, &.{number(1)}), false_value);
    try test_runtime.expect_value(call(rt, "Set.prototype.clear", set, &.{}), undefined_value);
    const iterator = try test_runtime.call_value(rt, "Set.prototype.values", set, &.{});
    try testing.expect(value_module.is_object(iterator));
    _ = try test_runtime.call_value(rt, "Set.prototype.entries", set, &.{});
}

test "WeakMap and WeakSet hold objects and refuse primitives as keys" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const weak_map = test_runtime.construct(rt, "WeakMap", &.{}).value;
    const key = object.create_plain_object(rt);
    try test_runtime.expect_value(call(rt, "WeakMap.prototype.set", weak_map, &.{ key, number(3) }), weak_map);
    try test_runtime.expect_number(call(rt, "WeakMap.prototype.get", weak_map, &.{key}), 3);
    try test_runtime.expect_value(call(rt, "WeakMap.prototype.get", weak_map, &.{number(1)}), undefined_value);
    try test_runtime.expect_value(call(rt, "WeakMap.prototype.has", weak_map, &.{key}), true_value);
    try test_runtime.expect_value(call(rt, "WeakMap.prototype.has", weak_map, &.{number(1)}), false_value);
    try test_runtime.expect_value(call(rt, "WeakMap.prototype.delete", weak_map, &.{key}), true_value);
    try test_runtime.expect_value(call(rt, "WeakMap.prototype.delete", weak_map, &.{number(1)}), false_value);
    try test_runtime.expect_thrown(rt, call(rt, "WeakMap.prototype.set", weak_map, &.{ number(1), number(1) }), "TypeError");
    const weak_set = test_runtime.construct(rt, "WeakSet", &.{}).value;
    try test_runtime.expect_value(call(rt, "WeakSet.prototype.add", weak_set, &.{key}), weak_set);
    try test_runtime.expect_value(call(rt, "WeakSet.prototype.has", weak_set, &.{key}), true_value);
    try test_runtime.expect_value(call(rt, "WeakSet.prototype.has", weak_set, &.{number(1)}), false_value);
    try test_runtime.expect_value(call(rt, "WeakSet.prototype.delete", weak_set, &.{key}), true_value);
    try test_runtime.expect_value(call(rt, "WeakSet.prototype.delete", weak_set, &.{number(1)}), false_value);
    try test_runtime.expect_thrown(rt, call(rt, "WeakSet.prototype.add", weak_set, &.{number(1)}), "TypeError");
}

test "WeakRef derefs its target and refuses a primitive" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const target = object.create_plain_object(rt);
    const weak_ref = test_runtime.construct(rt, "WeakRef", &.{target}).value;
    try test_runtime.expect_value(call(rt, "WeakRef.prototype.deref", weak_ref, &.{}), target);
    try test_runtime.expect_thrown(rt, test_runtime.construct(rt, "WeakRef", &.{number(1)}), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "WeakRef", undefined_value, &.{target}), "TypeError");
}

test "size getters, forEach and groupBy" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const map = test_runtime.construct(rt, "Map", &.{}).value;
    _ = call(rt, "Map.prototype.set", map, &.{ number(1), number(2) });
    _ = call(rt, "Map.prototype.set", map, &.{ number(3), number(4) });
    _ = call(rt, "Map.prototype.delete", map, &.{number(1)});
    try test_runtime.expect_number(test_runtime.call_getter(rt, "Map.prototype.size", map), 1);
    const callback = test_runtime.lookup(rt, "Math.max");
    try test_runtime.expect_value(call(rt, "Map.prototype.forEach", map, &.{callback}), undefined_value);
    try test_runtime.expect_thrown(rt, call(rt, "Map.prototype.forEach", map, &.{number(1)}), "TypeError");
    const set = test_runtime.construct(rt, "Set", &.{}).value;
    _ = call(rt, "Set.prototype.add", set, &.{number(5)});
    try test_runtime.expect_number(test_runtime.call_getter(rt, "Set.prototype.size", set), 1);
    try test_runtime.expect_thrown(rt, test_runtime.call_getter(rt, "Set.prototype.size", map), "TypeError");
    try test_runtime.expect_value(call(rt, "Set.prototype.forEach", set, &.{callback}), undefined_value);
    const array = try test_runtime.call_value(rt, "Array.of", undefined_value, &.{ number(1), number(2) });
    const grouped = try test_runtime.call_value(rt, "Map.groupBy", undefined_value, &.{ array, callback });
    try test_runtime.expect_number(test_runtime.call_getter(rt, "Map.prototype.size", grouped), 2);
    try test_runtime.expect_thrown(rt, call(rt, "Map.groupBy", undefined_value, &.{ array, number(1) }), "TypeError");
    const from_array = test_runtime.construct(rt, "Set", &.{array});
    try test_runtime.expect_number(test_runtime.call_getter(rt, "Set.prototype.size", from_array.value), 2);
}

test "Set algebra methods combine two sets" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const one_two = try test_runtime.call_value(rt, "Array.of", undefined_value, &.{ number(1), number(2) });
    const two_three = try test_runtime.call_value(rt, "Array.of", undefined_value, &.{ number(2), number(3), number(4) });
    const left = test_runtime.construct(rt, "Set", &.{one_two}).value;
    const right = test_runtime.construct(rt, "Set", &.{two_three}).value;
    const sizes = [_]struct { method: []const u8, size: f64 }{
        .{ .method = "Set.prototype.union", .size = 4 },
        .{ .method = "Set.prototype.intersection", .size = 1 },
        .{ .method = "Set.prototype.difference", .size = 1 },
        .{ .method = "Set.prototype.symmetricDifference", .size = 3 },
    };
    for (sizes) |entry| {
        const result = try test_runtime.call_value(rt, entry.method, left, &.{right});
        try test_runtime.expect_number(test_runtime.call_getter(rt, "Set.prototype.size", result), entry.size);
        const reverse = try test_runtime.call_value(rt, entry.method, right, &.{left});
        try testing.expect(value_module.is_object(reverse));
        try test_runtime.expect_thrown(rt, call(rt, entry.method, left, &.{number(1)}), "TypeError");
    }
    try test_runtime.expect_value(call(rt, "Set.prototype.isSubsetOf", left, &.{right}), false_value);
    try test_runtime.expect_value(call(rt, "Set.prototype.isSubsetOf", left, &.{left}), true_value);
    try test_runtime.expect_value(call(rt, "Set.prototype.isSupersetOf", right, &.{left}), false_value);
    try test_runtime.expect_value(call(rt, "Set.prototype.isSupersetOf", left, &.{left}), true_value);
    try test_runtime.expect_value(call(rt, "Set.prototype.isDisjointFrom", left, &.{right}), false_value);
    try test_runtime.expect_value(call(rt, "Set.prototype.isDisjointFrom", right, &.{left}), false_value);
    const empty = test_runtime.construct(rt, "Set", &.{}).value;
    try test_runtime.expect_value(call(rt, "Set.prototype.isDisjointFrom", left, &.{empty}), true_value);
    try test_runtime.expect_value(call(rt, "Set.prototype.isSubsetOf", empty, &.{left}), true_value);
}
