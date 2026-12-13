//
// Tests of typed-array-methods.zig, calling each native body directly on typed arrays made over
// fresh buffers.
//

const std = @import("std");
const array_module = @import("../array.zig");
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


//
// The value of a successful outcome.
//
fn value_of(outcome: test_runtime.Outcome) !Value {
    try testing.expect(outcome == .value);
    return outcome.value;
}

//
// The value of a typed array result.
//
fn value_of_view(result: runtime_state.Thrown!*typed_array_object.TypedArrayObject) runtime_state.Thrown!Value {
    return methods.value_of_typed_array(try result);
}

test "part A: map, filter, slice, subarray, with and toReversed" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    rt.platform.standard_error = 999_999;
    rt.platform.standard_output = 999_999;
    const array = try make(rt, .int8, &.{ 1, 2, 3, 4 });
    const number_function = test_runtime.lookup(rt, "Number");
    const boolean_function = test_runtime.lookup(rt, "Boolean");

    const mapped = try value_of(run(rt, methods.map, array, &.{number_function}));
    try expect_element(mapped, 3, 4);
    try test_runtime.expect_thrown(rt, run(rt, methods.map, array, &.{undefined_value}), "TypeError");
    const filtered = try value_of(run(rt, methods.filter, array, &.{boolean_function}));
    try expect_element(filtered, 3, 4);
    try test_runtime.expect_thrown(rt, run(rt, methods.filter, array, &.{undefined_value}), "TypeError");

    const sliced = try value_of(run(rt, methods.slice, array, &.{ number(1), number(-1) }));
    try testing.expectEqual(@as(u64, 2), typed_array_object.length_of(typed_array_object.typed_array_of(sliced)));
    try expect_element(sliced, 0, 2);
    const empty = try value_of(run(rt, methods.slice, array, &.{number(9)}));
    try testing.expectEqual(@as(u64, 0), typed_array_object.length_of(typed_array_object.typed_array_of(empty)));

    const view = try value_of(run(rt, methods.subarray, array, &.{ number(1), number(3) }));
    try testing.expectEqual(@as(u64, 2), typed_array_object.length_of(typed_array_object.typed_array_of(view)));
    try expect_element(view, 1, 3);
    const backwards = try value_of(run(rt, methods.subarray, array, &.{ number(3), number(1) }));
    try testing.expectEqual(@as(u64, 0), typed_array_object.length_of(typed_array_object.typed_array_of(backwards)));

    const replaced = try value_of(run(rt, methods.with, array, &.{ number(-1), number(9) }));
    try expect_element(replaced, 3, 9);
    try expect_element(replaced, 0, 1);
    try test_runtime.expect_thrown(rt, run(rt, methods.with, array, &.{ number(4), number(9) }), "RangeError");
    const reversed = try value_of(run(rt, methods.to_reversed, array, &.{}));
    try expect_element(reversed, 0, 4);
    try expect_element(reversed, 3, 1);
}

test "part A: species creation and length-tracking subarray" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    rt.platform.standard_error = 999_999;
    rt.platform.standard_output = 999_999;
    // A Float64Array made by its constructor uses the intrinsic species (default path).
    const float64 = try value_of(test_runtime.construct(rt, "Float64Array", &.{number(3)}));
    const created = try methods.species_create(rt, float64, .{ .length = 2 });
    try testing.expectEqual(@as(u64, 2), typed_array_object.length_of(created));
    // Through a constructor: a length, a view with and without a length, and a short result.
    const constructor = test_runtime.lookup(rt, "Int16Array");
    const made = try methods.create_from_constructor(rt, constructor, .{ .length = 3 });
    try testing.expectEqual(@as(u64, 3), typed_array_object.length_of(made));
    const buffer = made.buffer;
    const whole = try methods.create_from_constructor(rt, constructor, .{ .view = .{ .buffer = buffer, .byte_offset = 2, .length = null } });
    try testing.expectEqual(@as(u64, 2), typed_array_object.length_of(whole));
    const part = try methods.create_from_constructor(rt, constructor, .{ .view = .{ .buffer = buffer, .byte_offset = 0, .length = 1 } });
    try testing.expectEqual(@as(u64, 1), typed_array_object.length_of(part));
    // A content type mismatch, a non-object constructor and a non-constructor species.
    const bigint_constructor = test_runtime.lookup(rt, "BigInt64Array");
    const float_value = value_module.from_pointer(value_module.tag_object, @intFromPtr(made));
    define.define_value(rt, float_value, "constructor", bigint_constructor, 0b111);
    try test_runtime.expect_thrown(rt, test_runtime.outcome_of(rt, value_of_view(methods.species_create(rt, float_value, .{ .length = 1 }))), "TypeError");
    _ = try test_runtime.call_value(rt, "Reflect.set", value_module.undefined_value, &.{ float_value, test_runtime.text(rt, "constructor"), number(1) });
    try test_runtime.expect_thrown(rt, run(rt, methods.map, float_value, &.{bigint_constructor}), "TypeError");
    _ = try test_runtime.call_value(rt, "Reflect.set", value_module.undefined_value, &.{ float_value, test_runtime.text(rt, "constructor"), float_value });
    try test_runtime.expect_thrown(rt, run(rt, methods.map, float_value, &.{bigint_constructor}), "TypeError");
    // Length-tracking subarray over a resizable buffer.
    const resizable = try buffer_module.create_buffer(rt, value_module.null_value, 4, 8, buffer_module.buffer_flag.resizable);
    const tracking = typed_array_object.create_typed_array(rt, value_module.null_value, .uint8, resizable, 0, 0, true);
    const tail = try value_of(run(rt, methods.subarray, tracking, &.{number(1)}));
    try testing.expect(typed_array_object.is_length_tracking(typed_array_object.typed_array_of(tail)));
    try test_runtime.expect_thrown(rt, run(rt, methods.subarray, number(1), &.{}), "TypeError");
}

//
// Part B helpers: a BigInt64/BigUint64 array holding raw `bits`.
//
fn value_of_outcome(outcome: test_runtime.Outcome) !Value {
    return switch (outcome) {
        .value => |value| value,
        .thrown => error.TestUnexpectedResult,
    };
}

fn make_bits(rt: *Runtime, element_type: anytype, bits: []const u64) !Value {
    const bytes = bits.len * 8;
    const buffer = try buffer_module.create_buffer(rt, value_module.null_value, bytes, bytes, 0);
    const value = typed_array_object.create_typed_array(rt, value_module.null_value, element_type, buffer, 0, bits.len, false);
    for (bits, 0..) |item, index| {
        typed_array_object.store_element_bits(typed_array_object.typed_array_of(value), index, item);
    }
    return value;
}

test "part B: sort and toSorted" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    rt.platform.standard_error = 999_999;
    rt.platform.standard_output = 999_999;
    const nan = std.math.nan(f64);
    const floats = try make(rt, .float64, &.{ 3, nan, 0, -0.0, -1, 2, nan, 0 });
    try test_runtime.expect_value(run(rt, methods.sort, floats, &.{}), floats);
    try expect_element(floats, 0, -1);
    const view = typed_array_object.typed_array_of(floats);
    try testing.expect(std.math.signbit(typed_array_object.load_element_number(view, 1)));
    try testing.expect(!std.math.signbit(typed_array_object.load_element_number(view, 2)));
    try expect_element(floats, 5, 3);
    try testing.expect(std.math.isNan(typed_array_object.load_element_number(view, 7)));

    const ints = try make(rt, .int16, &.{ 5, 1, 4 });
    const sorted = try value_of_outcome(run(rt, methods.to_sorted, ints, &.{}));
    try expect_element(sorted, 0, 1);
    try expect_element(ints, 0, 5);
    const max = test_runtime.lookup(rt, "Math.max");
    _ = try value_of_outcome(run(rt, methods.sort, ints, &.{max}));
    try test_runtime.expect_thrown(rt, run(rt, methods.sort, ints, &.{number(1)}), "TypeError");
    try test_runtime.expect_thrown(rt, run(rt, methods.to_sorted, ints, &.{number(1)}), "TypeError");
    const half = try make(rt, .float64, &.{ 2.5, 1.5 });
    try test_runtime.expect_thrown(rt, run(rt, methods.sort, half, &.{test_runtime.lookup(rt, "BigInt")}), "RangeError");

    const signed = try make_bits(rt, .big_int64, &.{ 5, 0 -% @as(u64, 3), 1 });
    _ = try value_of_outcome(run(rt, methods.sort, signed, &.{}));
    try testing.expectEqual(0 -% @as(u64, 3), typed_array_object.load_element_bits(typed_array_object.typed_array_of(signed), 0));
    const unsigned = try make_bits(rt, .big_uint64, &.{ 0 -% @as(u64, 1), 2, 7 });
    _ = try value_of_outcome(run(rt, methods.sort, unsigned, &.{}));
    try testing.expectEqual(@as(u64, 2), typed_array_object.load_element_bits(typed_array_object.typed_array_of(unsigned), 0));
    _ = try value_of_outcome(run(rt, methods.sort, unsigned, &.{test_runtime.lookup(rt, "Object.is")}));
    _ = try value_of_outcome(run(rt, methods.sort, signed, &.{test_runtime.lookup(rt, "Object.is")}));
}

test "part B: set, toLocaleString, from and of" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    rt.platform.standard_error = 999_999;
    rt.platform.standard_output = 999_999;
    const target = try make(rt, .uint8, &.{ 0, 0, 0, 0 });
    const source = try make(rt, .float32, &.{ 1.5, 300 });
    try test_runtime.expect_value(run(rt, methods.set, target, &.{ source, number(1) }), undefined_value);
    try expect_element(target, 1, 1);
    try expect_element(target, 2, 44);
    const same = try make(rt, .uint8, &.{ 7, 8 });
    _ = try value_of_outcome(run(rt, methods.set, target, &.{same}));
    try expect_element(target, 1, 8);
    try test_runtime.expect_thrown(rt, run(rt, methods.set, target, &.{ source, number(3) }), "RangeError");
    try test_runtime.expect_thrown(rt, run(rt, methods.set, target, &.{ source, number(-1) }), "RangeError");
    try test_runtime.expect_thrown(rt, run(rt, methods.set, number(1), &.{source}), "TypeError");
    const big = try make_bits(rt, .big_int64, &.{1});
    try test_runtime.expect_thrown(rt, run(rt, methods.set, target, &.{big}), "TypeError");
    const big_target = try make_bits(rt, .big_uint64, &.{ 0, 0 });
    _ = try value_of_outcome(run(rt, methods.set, big_target, &.{ big, number(1) }));
    try testing.expectEqual(@as(u64, 1), typed_array_object.load_element_bits(typed_array_object.typed_array_of(big_target), 1));

    const buffer = typed_array_object.viewed_buffer(typed_array_object.typed_array_of(target));
    const buffer_value = value_module.from_pointer(value_module.tag_object, @intFromPtr(buffer));
    const overlap = typed_array_object.create_typed_array(rt, value_module.null_value, .uint8, buffer_value, 1, 3, false);
    _ = try value_of_outcome(run(rt, methods.set, target, &.{overlap}));
    try expect_element(target, 0, 8);
    try expect_element(target, 1, 44);

    const list = array_module.create_array_from(rt, &.{ number(9), number(10) });
    _ = try value_of_outcome(run(rt, methods.set, target, &.{ list, number(2) }));
    try expect_element(target, 3, 10);
    try test_runtime.expect_thrown(rt, run(rt, methods.set, target, &.{ list, number(3) }), "RangeError");

    try test_runtime.expect_text(rt, run(rt, methods.to_locale_string, same, &.{}), "7,8");
    const signed = try make_bits(rt, .big_int64, &.{ 0 -% @as(u64, 2), 3 });
    try test_runtime.expect_text(rt, run(rt, methods.to_locale_string, signed, &.{}), "-2,3");
    try test_runtime.expect_thrown(rt, run(rt, methods.to_locale_string, number(1), &.{}), "TypeError");

    const constructor = test_runtime.lookup(rt, "Int8Array");
    const made = try value_of_outcome(run(rt, methods.typed_array_of_items, constructor, &.{ number(1), number(-2) }));
    try expect_element(made, 1, -2);
    try test_runtime.expect_thrown(rt, run(rt, methods.typed_array_of_items, number(1), &.{}), "TypeError");
    const copied = try value_of_outcome(run(rt, methods.typed_array_from, constructor, &.{ list, test_runtime.lookup(rt, "Math.abs") }));
    try expect_element(copied, 1, 10);
    const empty = try value_of_outcome(run(rt, methods.typed_array_from, constructor, &.{number(5)}));
    try testing.expectEqual(@as(u64, 0), typed_array_object.length_of(typed_array_object.typed_array_of(empty)));
    try test_runtime.expect_thrown(rt, run(rt, methods.typed_array_from, number(1), &.{list}), "TypeError");
    try test_runtime.expect_thrown(rt, run(rt, methods.typed_array_from, constructor, &.{ list, number(1) }), "TypeError");
}
