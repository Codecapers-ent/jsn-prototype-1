//
// Tests of typed-array-methods.zig, calling each native body directly on typed arrays made over
// fresh buffers.
//

const std = @import("std");
const buffer_module = @import("../typed-array-buffer.zig");
const define = @import("define.zig");
const methods = @import("typed-array-methods.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const test_runtime = @import("../test-runtime.zig");
const typed_array_object = @import("../typed-array-object.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const NativeBody = define.NativeBody;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const number = test_runtime.number;
const undefined_value = value_module.undefined_value;
const true_value = value_module.true_value;
const false_value = value_module.false_value;

//
// Makes a typed array of `element_type` holding `numbers`.
//
fn make(rt: *Runtime, element_type: anytype, numbers: []const f64) !Value {
    const size = @import("../typed-array-elements.zig").element_size(element_type);
    const bytes = numbers.len * size;
    const buffer = try buffer_module.create_buffer(rt, value_module.null_value, bytes, bytes, 0);
    const value = typed_array_object.create_typed_array(rt, value_module.null_value, element_type, buffer, 0, numbers.len, false);
    const view = typed_array_object.typed_array_of(value);
    for (numbers, 0..) |item, index| {
        typed_array_object.store_element_number(view, index, item);
    }
    return value;
}

//
// Runs native `body` with `this` and arguments.
//
fn run(rt: *Runtime, comptime body: NativeBody, this: Value, arguments: []const Value) test_runtime.Outcome {
    const native_call = define.NativeCall{ .callee = undefined_value, .this = this, .arguments = arguments, .new_target = undefined_value };
    return test_runtime.outcome_of(rt, body(rt, &native_call));
}

//
// Expects element `index` of typed array `value` to be `expected`.
//
fn expect_element(value: Value, index: u64, expected: f64) !void {
    try testing.expectEqual(expected, typed_array_object.load_element_number(typed_array_object.typed_array_of(value), index));
}

test "at, includes, indexOf and lastIndexOf read elements" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const array = try make(rt, .int8, &.{ 1, 2, 3, 2 });
    try test_runtime.expect_number(run(rt, methods.at, array, &.{number(-1)}), 2);
    try test_runtime.expect_number(run(rt, methods.at, array, &.{number(0)}), 1);
    try test_runtime.expect_value(run(rt, methods.at, array, &.{number(4)}), undefined_value);
    try test_runtime.expect_value(run(rt, methods.at, array, &.{number(-5)}), undefined_value);
    try test_runtime.expect_value(run(rt, methods.includes, array, &.{number(3)}), true_value);
    try test_runtime.expect_value(run(rt, methods.includes, array, &.{ number(1), number(1) }), false_value);
    try test_runtime.expect_value(run(rt, methods.includes, array, &.{ number(2), number(std.math.inf(f64)) }), false_value);
    try test_runtime.expect_number(run(rt, methods.index_of, array, &.{number(2)}), 1);
    try test_runtime.expect_number(run(rt, methods.index_of, array, &.{ number(2), number(-2) }), 3);
    try test_runtime.expect_number(run(rt, methods.index_of, array, &.{number(9)}), -1);
    try test_runtime.expect_number(run(rt, methods.last_index_of, array, &.{number(2)}), 3);
    try test_runtime.expect_number(run(rt, methods.last_index_of, array, &.{ number(2), number(-2) }), 1);
    try test_runtime.expect_number(run(rt, methods.last_index_of, array, &.{ number(2), number(-std.math.inf(f64)) }), -1);
    try test_runtime.expect_number(run(rt, methods.last_index_of, array, &.{number(9)}), -1);
    const empty = try make(rt, .uint8, &.{});
    try test_runtime.expect_value(run(rt, methods.includes, empty, &.{number(0)}), false_value);
    try test_runtime.expect_thrown(rt, run(rt, methods.at, number(1), &.{}), "TypeError");
}

test "fill, copyWithin and reverse write in place" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const array = try make(rt, .uint8, &.{ 1, 2, 3, 4, 5 });
    _ = run(rt, methods.fill, array, &.{ number(9), number(1), number(-2) });
    try expect_element(array, 0, 1);
    try expect_element(array, 1, 9);
    try expect_element(array, 2, 9);
    try expect_element(array, 3, 4);
    _ = run(rt, methods.copy_within, array, &.{ number(0), number(3) });
    try expect_element(array, 0, 4);
    try expect_element(array, 1, 5);
    _ = run(rt, methods.copy_within, array, &.{ number(1), number(0), number(3) });
    try expect_element(array, 1, 4);
    try expect_element(array, 2, 5);
    try expect_element(array, 3, 9);
    _ = run(rt, methods.copy_within, array, &.{ number(9), number(0) });
    _ = run(rt, methods.reverse, array, &.{});
    try expect_element(array, 0, 5);
    try expect_element(array, 4, 4);
    const single = try make(rt, .uint8, &.{7});
    try test_runtime.expect_value(run(rt, methods.reverse, single, &.{}), single);
}

test "callback walks and folds" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const array = try make(rt, .float64, &.{ 0, 3, 0, 5 });
    const truthy = test_runtime.lookup(rt, "Boolean");
    try test_runtime.expect_value(run(rt, methods.for_each, array, &.{truthy}), undefined_value);
    try test_runtime.expect_value(run(rt, methods.every, array, &.{truthy}), false_value);
    try test_runtime.expect_value(run(rt, methods.some, array, &.{truthy}), true_value);
    try test_runtime.expect_number(run(rt, methods.find, array, &.{truthy}), 3);
    try test_runtime.expect_number(run(rt, methods.find_index, array, &.{truthy}), 1);
    try test_runtime.expect_number(run(rt, methods.find_last, array, &.{truthy}), 5);
    try test_runtime.expect_number(run(rt, methods.find_last_index, array, &.{truthy}), 3);
    const first = test_runtime.lookup(rt, "Number");
    try test_runtime.expect_number(run(rt, methods.reduce, array, &.{first}), 0);
    try test_runtime.expect_number(run(rt, methods.reduce_right, array, &.{first}), 5);
    try test_runtime.expect_number(run(rt, methods.reduce_right, array, &.{ first, number(9) }), 9);
    const zeros = try make(rt, .float64, &.{ 0, 0 });
    try test_runtime.expect_value(run(rt, methods.every, zeros, &.{truthy}), false_value);
    try test_runtime.expect_value(run(rt, methods.some, zeros, &.{truthy}), false_value);
    try test_runtime.expect_value(run(rt, methods.find, zeros, &.{truthy}), undefined_value);
    try test_runtime.expect_number(run(rt, methods.find_index, zeros, &.{truthy}), -1);
    const ones = try make(rt, .float64, &.{ 1, 1 });
    try test_runtime.expect_value(run(rt, methods.every, ones, &.{truthy}), true_value);
    const empty = try make(rt, .float64, &.{});
    try test_runtime.expect_thrown(rt, run(rt, methods.reduce, empty, &.{first}), "TypeError");
    try test_runtime.expect_thrown(rt, run(rt, methods.reduce, array, &.{number(1)}), "TypeError");
    try test_runtime.expect_thrown(rt, run(rt, methods.some, array, &.{number(1)}), "TypeError");
}

test "install_methods defines the methods on a prototype" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const prototype = object.create_object(rt, value_module.null_value);
    methods.install_methods(rt, prototype);
    try testing.expect(try object.has_property(rt, prototype, define.key_of(rt, "findLastIndex")));
    const realm_prototype = runtime_state.intrinsic(rt, .typed_array_prototype);
    try testing.expect(try object.has_property(rt, realm_prototype, define.key_of(rt, "copyWithin")));
}

test "join and the iterators" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const array = try make(rt, .int16, &.{ 1, -2, 3 });
    try test_runtime.expect_text(rt, run(rt, methods.join, array, &.{}), "1,-2,3");
    try test_runtime.expect_text(rt, run(rt, methods.join, array, &.{test_runtime.text(rt, "|")}), "1|-2|3");
    try testing.expect(value_module.is_object(run(rt, methods.keys, array, &.{}).value));
    try testing.expect(value_module.is_object(run(rt, methods.values, array, &.{}).value));
    try testing.expect(value_module.is_object(run(rt, methods.entries, array, &.{}).value));
}
