//
// Tests of collection-table.zig.
//

const std = @import("std");
const test_runtime = @import("test-runtime.zig");
const value_module = @import("value.zig");

const testing = std.testing;
const call = test_runtime.call;
const number = test_runtime.number;
const undefined_value = value_module.undefined_value;

test "a Map table hashes NaN and BigInt keys, compacts and rebuilds its index" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const map = test_runtime.construct(rt, "Map", &.{}).value;
    _ = call(rt, "Map.prototype.set", map, &.{ number(std.math.nan(f64)), number(1) });
    try test_runtime.expect_number(call(rt, "Map.prototype.get", map, &.{number(std.math.nan(f64))}), 1);
    const big = try test_runtime.call_value(rt, "BigInt", undefined_value, &.{number(12)});
    _ = call(rt, "Map.prototype.set", map, &.{ big, number(2) });
    const big_again = try test_runtime.call_value(rt, "BigInt", undefined_value, &.{number(12)});
    try test_runtime.expect_number(call(rt, "Map.prototype.get", map, &.{big_again}), 2);
    var key: f64 = 0;
    while (key < 200) : (key += 1) {
        _ = call(rt, "Map.prototype.set", map, &.{ number(key), number(key) });
    }
    key = 0;
    while (key < 190) : (key += 1) {
        _ = call(rt, "Map.prototype.delete", map, &.{number(key)});
    }
    key = 1000;
    while (key < 1300) : (key += 1) {
        _ = call(rt, "Map.prototype.set", map, &.{ number(key), number(key) });
    }
    try test_runtime.expect_number(test_runtime.call_getter(rt, "Map.prototype.size", map), 312);
    try test_runtime.expect_number(call(rt, "Map.prototype.get", map, &.{number(195)}), 195);

    // with an iterator open the deleted pairs stay, and the rebuilt index skips them
    const set = test_runtime.construct(rt, "Set", &.{}).value;
    const iterator = call(rt, "Set.prototype.values", set, &.{}).value;
    key = 0;
    while (key < 100) : (key += 1) {
        _ = call(rt, "Set.prototype.add", set, &.{number(key)});
        if (@mod(key, 2) == 0) {
            _ = call(rt, "Set.prototype.delete", set, &.{number(key)});
        }
    }
    try test_runtime.expect_number(test_runtime.call_getter(rt, "Set.prototype.size", set), 50);
    try test_runtime.expect_value(call(rt, "Set.prototype.has", set, &.{number(99)}), value_module.true_value);
    try testing.expect(value_module.is_object(iterator));
}
