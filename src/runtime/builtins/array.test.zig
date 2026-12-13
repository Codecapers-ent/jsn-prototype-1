//
// Tests of array.zig (the Array constructor and Array.prototype), through the shared test
// runtime.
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

test "Array methods that read an array" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const array = try test_runtime.call_value(rt, "Array.of", undefined_value, &.{ number(3), number(1), number(2) });
    const truthy = test_runtime.lookup(rt, "Boolean");
    const max = test_runtime.lookup(rt, "Math.max");
    try test_runtime.expect_value(call(rt, "Array.isArray", undefined_value, &.{array}), true_value);
    try test_runtime.expect_value(call(rt, "Array.isArray", undefined_value, &.{number(1)}), false_value);
    try test_runtime.expect_number(call(rt, "Array.prototype.at", array, &.{number(-1)}), 2);
    try test_runtime.expect_value(call(rt, "Array.prototype.at", array, &.{number(9)}), undefined_value);
    try test_runtime.expect_text(rt, call(rt, "Array.prototype.join", array, &.{}), "3,1,2");
    try test_runtime.expect_text(rt, call(rt, "Array.prototype.join", array, &.{test_runtime.text(rt, "-")}), "3-1-2");
    try test_runtime.expect_text(rt, call(rt, "Array.prototype.toString", array, &.{}), "3,1,2");
    try test_runtime.expect_text(rt, call(rt, "Array.prototype.toLocaleString", array, &.{}), "3,1,2");
    try test_runtime.expect_value(call(rt, "Array.prototype.includes", array, &.{number(1)}), true_value);
    try test_runtime.expect_value(call(rt, "Array.prototype.includes", array, &.{number(7)}), false_value);
    try test_runtime.expect_number(call(rt, "Array.prototype.indexOf", array, &.{number(2)}), 2);
    try test_runtime.expect_number(call(rt, "Array.prototype.indexOf", array, &.{number(7)}), -1);
    try test_runtime.expect_number(call(rt, "Array.prototype.lastIndexOf", array, &.{number(3)}), 0);
    try test_runtime.expect_number(call(rt, "Array.prototype.lastIndexOf", array, &.{number(7)}), -1);
    try test_runtime.expect_value(call(rt, "Array.prototype.every", array, &.{truthy}), true_value);
    try test_runtime.expect_value(call(rt, "Array.prototype.some", array, &.{truthy}), true_value);
    try test_runtime.expect_number(call(rt, "Array.prototype.find", array, &.{truthy}), 3);
    try test_runtime.expect_number(call(rt, "Array.prototype.findIndex", array, &.{truthy}), 0);
    try test_runtime.expect_number(call(rt, "Array.prototype.findLast", array, &.{truthy}), 2);
    try test_runtime.expect_number(call(rt, "Array.prototype.findLastIndex", array, &.{truthy}), 2);
    try test_runtime.expect_number(call(rt, "Array.prototype.reduce", array, &.{max}), std.math.nan(f64));
    try test_runtime.expect_number(call(rt, "Array.prototype.reduceRight", array, &.{max}), std.math.nan(f64));
    try test_runtime.expect_value(call(rt, "Array.prototype.forEach", array, &.{max}), undefined_value);
    const callbacks = [_][]const u8{ "Array.prototype.every", "Array.prototype.some", "Array.prototype.find", "Array.prototype.findIndex", "Array.prototype.findLast", "Array.prototype.findLastIndex", "Array.prototype.forEach", "Array.prototype.map", "Array.prototype.filter", "Array.prototype.reduce", "Array.prototype.reduceRight", "Array.prototype.flatMap" };
    for (callbacks) |name| {
        try test_runtime.expect_thrown(rt, call(rt, name, array, &.{number(1)}), "TypeError");
    }
    const empty = try test_runtime.call_value(rt, "Array.of", undefined_value, &.{});
    try test_runtime.expect_thrown(rt, call(rt, "Array.prototype.reduce", empty, &.{max}), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "Array.prototype.reduceRight", empty, &.{max}), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "Array.prototype.join", undefined_value, &.{}), "TypeError");
}

test "Array methods that make new arrays" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const array = try test_runtime.call_value(rt, "Array.of", undefined_value, &.{ number(3), number(1), number(2) });
    const nested = try test_runtime.call_value(rt, "Array.of", undefined_value, &.{ array, number(4) });
    const truthy = test_runtime.lookup(rt, "Boolean");
    const join = "Array.prototype.join";
    const cases = [_]struct { method: []const u8, this: value_module.Value, arguments: []const value_module.Value, expected: []const u8 }{
        .{ .method = "Array.prototype.map", .this = array, .arguments = &.{truthy}, .expected = "true,true,true" },
        .{ .method = "Array.prototype.filter", .this = array, .arguments = &.{truthy}, .expected = "3,1,2" },
        .{ .method = "Array.prototype.slice", .this = array, .arguments = &.{number(1)}, .expected = "1,2" },
        .{ .method = "Array.prototype.concat", .this = array, .arguments = &.{ array, number(9) }, .expected = "3,1,2,3,1,2,9" },
        .{ .method = "Array.prototype.flat", .this = nested, .arguments = &.{}, .expected = "3,1,2,4" },
        .{ .method = "Array.prototype.flatMap", .this = array, .arguments = &.{truthy}, .expected = "true,true,true" },
        .{ .method = "Array.prototype.toReversed", .this = array, .arguments = &.{}, .expected = "2,1,3" },
        .{ .method = "Array.prototype.toSorted", .this = array, .arguments = &.{}, .expected = "1,2,3" },
        .{ .method = "Array.prototype.toSpliced", .this = array, .arguments = &.{ number(0), number(1) }, .expected = "1,2" },
        .{ .method = "Array.prototype.with", .this = array, .arguments = &.{ number(0), number(7) }, .expected = "7,1,2" },
        .{ .method = "Array.from", .this = undefined_value, .arguments = &.{array}, .expected = "3,1,2" },
    };
    for (cases) |entry| {
        const made = try test_runtime.call_value(rt, entry.method, entry.this, entry.arguments);
        try test_runtime.expect_text(rt, call(rt, join, made, &.{}), entry.expected);
    }
    try test_runtime.expect_thrown(rt, call(rt, "Array.prototype.with", array, &.{ number(5), number(1) }), "RangeError");
    try test_runtime.expect_thrown(rt, call(rt, "Array.prototype.toSorted", array, &.{number(1)}), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "Array.from", undefined_value, &.{ array, number(1) }), "TypeError");
    const made = test_runtime.construct(rt, "Array", &.{number(2)});
    try test_runtime.expect_text(rt, call(rt, join, made.value, &.{}), ",");
    try test_runtime.expect_thrown(rt, test_runtime.construct(rt, "Array", &.{number(-1)}), "RangeError");
    const listed = try test_runtime.call_value(rt, "Array", undefined_value, &.{ number(1), number(2) });
    try test_runtime.expect_text(rt, call(rt, join, listed, &.{}), "1,2");
    for ([_][]const u8{ "Array.prototype.keys", "Array.prototype.values", "Array.prototype.entries" }) |name| {
        try testing.expect(value_module.is_object(try test_runtime.call_value(rt, name, array, &.{})));
    }
}

test "Array methods that change the array in place" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const array = try test_runtime.call_value(rt, "Array.of", undefined_value, &.{ number(3), number(1), number(2) });
    const join = "Array.prototype.join";
    try test_runtime.expect_number(call(rt, "Array.prototype.push", array, &.{number(4)}), 4);
    try test_runtime.expect_number(call(rt, "Array.prototype.pop", array, &.{}), 4);
    try test_runtime.expect_number(call(rt, "Array.prototype.unshift", array, &.{number(0)}), 4);
    try test_runtime.expect_number(call(rt, "Array.prototype.shift", array, &.{}), 0);
    _ = try test_runtime.call_value(rt, "Array.prototype.reverse", array, &.{});
    try test_runtime.expect_text(rt, call(rt, join, array, &.{}), "2,1,3");
    _ = try test_runtime.call_value(rt, "Array.prototype.sort", array, &.{});
    try test_runtime.expect_text(rt, call(rt, join, array, &.{}), "1,2,3");
    const removed = try test_runtime.call_value(rt, "Array.prototype.splice", array, &.{ number(1), number(1), number(8), number(9) });
    try test_runtime.expect_text(rt, call(rt, join, removed, &.{}), "2");
    try test_runtime.expect_text(rt, call(rt, join, array, &.{}), "1,8,9,3");
    _ = try test_runtime.call_value(rt, "Array.prototype.copyWithin", array, &.{ number(0), number(2) });
    try test_runtime.expect_text(rt, call(rt, join, array, &.{}), "9,3,9,3");
    _ = try test_runtime.call_value(rt, "Array.prototype.fill", array, &.{ number(0), number(1), number(3) });
    try test_runtime.expect_text(rt, call(rt, join, array, &.{}), "9,0,0,3");
    const empty = try test_runtime.call_value(rt, "Array.of", undefined_value, &.{});
    try test_runtime.expect_value(call(rt, "Array.prototype.pop", empty, &.{}), undefined_value);
    try test_runtime.expect_value(call(rt, "Array.prototype.shift", empty, &.{}), undefined_value);
    try test_runtime.expect_thrown(rt, call(rt, "Array.prototype.sort", array, &.{number(1)}), "TypeError");
    const frozen = try test_runtime.call_value(rt, "Object.freeze", undefined_value, &.{array});
    try test_runtime.expect_thrown(rt, call(rt, "Array.prototype.push", frozen, &.{number(1)}), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "Array.prototype.pop", frozen, &.{}), "TypeError");
    _ = object;
}
