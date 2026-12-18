//
// Tests for primitive.zig, through the shared test runtime.
//

const std = @import("std");
const define = @import("define.zig");
const primitive = @import("primitive.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;

const call = test_runtime.call;
const number = test_runtime.number;
const text = test_runtime.text;
const undefined_value = value_module.undefined_value;
const null_value = value_module.null_value;
const true_value = value_module.true_value;
const false_value = value_module.false_value;

fn native(this: value_module.Value, arguments: []const value_module.Value) define.NativeCall {
    return .{ .callee = undefined_value, .this = this, .arguments = arguments, .new_target = undefined_value };
}

test "String converts, wraps, reads code units and rejects foreign receivers" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try test_runtime.expect_text(rt, call(rt, "String", undefined_value, &.{}), "");
    try test_runtime.expect_text(rt, call(rt, "String", undefined_value, &.{number(12)}), "12");
    const symbol = try test_runtime.call_value(rt, "Symbol", undefined_value, &.{text(rt, "s")});
    try test_runtime.expect_text(rt, call(rt, "String", undefined_value, &.{symbol}), "Symbol(s)");
    try test_runtime.expect_thrown(rt, test_runtime.construct(rt, "String", &.{symbol}), "TypeError");
    const wrapped = try test_runtime.call_value(rt, "Reflect.construct", undefined_value, &.{ test_runtime.lookup(rt, "String"), try test_runtime.call_value(rt, "Array.of", undefined_value, &.{text(rt, "ab")}) });
    try testing.expect(value_module.is_object(wrapped));
    try test_runtime.expect_text(rt, call(rt, "String.prototype.valueOf", wrapped, &.{}), "ab");
    try test_runtime.expect_text(rt, call(rt, "String.prototype.toString", text(rt, "x"), &.{}), "x");
    try test_runtime.expect_thrown(rt, call(rt, "String.prototype.valueOf", number(1), &.{}), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "String.prototype.valueOf", test_runtime.lookup(rt, "Math"), &.{}), "TypeError");
    try test_runtime.expect_text(rt, call(rt, "String.fromCharCode", undefined_value, &.{ number(65), number(65536 + 66), text(rt, "67") }), "ABC");
    try test_runtime.expect_text(rt, call(rt, "String.fromCharCode", undefined_value, &.{}), "");
    try test_runtime.expect_thrown(rt, call(rt, "String.fromCharCode", undefined_value, &.{symbol}), "TypeError");
}

test "the string iterator walks code points and keeps lone surrogates alone" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try test_runtime.expect_thrown(rt, test_runtime.outcome_of(rt, primitive.string_iterator(rt, &native(undefined_value, &.{}))), "TypeError");
    try test_runtime.expect_thrown(rt, test_runtime.outcome_of(rt, primitive.string_iterator(rt, &native(null_value, &.{}))), "TypeError");
    // "a", a pair, a lone high surrogate at the end.
    const units = [_]u16{ 'a', 0xD83D, 0xDE00, 0xD800, 'b', 0xD801 };
    const source = @import("../string.zig").string_from_utf16(rt, &units);
    const iterator = try primitive.string_iterator(rt, &native(source, &.{}));
    const expected_lengths = [_]f64{ 1, 2, 1, 1, 1 };
    for (expected_lengths) |length| {
        const result = try primitive.string_iterator_next(rt, &native(iterator, &.{}));
        try test_runtime.expect_value(call(rt, "Reflect.get", undefined_value, &.{ result, text(rt, "done") }), false_value);
        const part = try test_runtime.call_value(rt, "Reflect.get", undefined_value, &.{ result, text(rt, "value") });
        try testing.expectEqual(@as(u32, @intFromFloat(length)), @import("../string.zig").length_of(part));
    }
    for (0..2) |_| {
        const result = try primitive.string_iterator_next(rt, &native(iterator, &.{}));
        try test_runtime.expect_value(call(rt, "Reflect.get", undefined_value, &.{ result, text(rt, "done") }), true_value);
        try test_runtime.expect_value(call(rt, "Reflect.get", undefined_value, &.{ result, text(rt, "value") }), undefined_value);
    }
    // A number `this` converts to its string.
    const digits = try primitive.string_iterator(rt, &native(number(7), &.{}));
    const first = try primitive.string_iterator_next(rt, &native(digits, &.{}));
    try test_runtime.expect_text(rt, call(rt, "Reflect.get", undefined_value, &.{ first, text(rt, "value") }), "7");
    try test_runtime.expect_thrown(rt, test_runtime.outcome_of(rt, primitive.string_iterator_next(rt, &native(number(1), &.{}))), "TypeError");
    try test_runtime.expect_thrown(rt, test_runtime.outcome_of(rt, primitive.string_iterator_next(rt, &native(test_runtime.lookup(rt, "Math"), &.{}))), "TypeError");
}

test "Number converts, tests its statics and prints in radixes" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try test_runtime.expect_number(call(rt, "Number", undefined_value, &.{}), 0);
    try test_runtime.expect_number(call(rt, "Number", undefined_value, &.{text(rt, "4.5")}), 4.5);
    const big = try test_runtime.call_value(rt, "BigInt", undefined_value, &.{number(9)});
    try test_runtime.expect_number(call(rt, "Number", undefined_value, &.{big}), 9);
    const boxed = try test_runtime.call_value(rt, "Reflect.construct", undefined_value, &.{ test_runtime.lookup(rt, "Number"), try test_runtime.call_value(rt, "Array.of", undefined_value, &.{number(3)}) });
    try test_runtime.expect_number(call(rt, "Number.prototype.valueOf", boxed, &.{}), 3);
    try test_runtime.expect_thrown(rt, call(rt, "Number.prototype.valueOf", text(rt, "3"), &.{}), "TypeError");
    try test_runtime.expect_value(call(rt, "Number.isFinite", undefined_value, &.{number(1)}), true_value);
    try test_runtime.expect_value(call(rt, "Number.isFinite", undefined_value, &.{number(std.math.inf(f64))}), false_value);
    try test_runtime.expect_value(call(rt, "Number.isFinite", undefined_value, &.{text(rt, "1")}), false_value);
    try test_runtime.expect_value(call(rt, "Number.isInteger", undefined_value, &.{number(2)}), true_value);
    try test_runtime.expect_value(call(rt, "Number.isInteger", undefined_value, &.{number(2.5)}), false_value);
    try test_runtime.expect_value(call(rt, "Number.isInteger", undefined_value, &.{}), false_value);
    try test_runtime.expect_value(call(rt, "Number.isNaN", undefined_value, &.{number(std.math.nan(f64))}), true_value);
    try test_runtime.expect_value(call(rt, "Number.isNaN", undefined_value, &.{number(1)}), false_value);
    try test_runtime.expect_value(call(rt, "Number.isNaN", undefined_value, &.{text(rt, "x")}), false_value);
    try test_runtime.expect_value(call(rt, "Number.isSafeInteger", undefined_value, &.{number(9007199254740991)}), true_value);
    try test_runtime.expect_value(call(rt, "Number.isSafeInteger", undefined_value, &.{number(9007199254740992)}), false_value);
    try test_runtime.expect_value(call(rt, "Number.isSafeInteger", undefined_value, &.{number(1.5)}), false_value);
    try test_runtime.expect_value(call(rt, "Number.isSafeInteger", undefined_value, &.{true_value}), false_value);
    try test_runtime.expect_text(rt, call(rt, "Number.prototype.toString", number(255), &.{}), "255");
    try test_runtime.expect_text(rt, call(rt, "Number.prototype.toString", number(255), &.{number(10)}), "255");
    try test_runtime.expect_text(rt, call(rt, "Number.prototype.toString", number(255), &.{number(16)}), "ff");
    try test_runtime.expect_text(rt, call(rt, "Number.prototype.toString", boxed, &.{number(2)}), "11");
    try test_runtime.expect_thrown(rt, call(rt, "Number.prototype.toString", number(1), &.{number(1)}), "RangeError");
    try test_runtime.expect_thrown(rt, call(rt, "Number.prototype.toString", number(1), &.{number(37)}), "RangeError");
    try test_runtime.expect_thrown(rt, call(rt, "Number.prototype.toString", text(rt, "1"), &.{}), "TypeError");
}

test "Boolean converts and its prototype methods check the receiver" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try test_runtime.expect_value(call(rt, "Boolean", undefined_value, &.{}), false_value);
    try test_runtime.expect_value(call(rt, "Boolean", undefined_value, &.{text(rt, "x")}), true_value);
    const boxed = try test_runtime.call_value(rt, "Reflect.construct", undefined_value, &.{ test_runtime.lookup(rt, "Boolean"), try test_runtime.call_value(rt, "Array.of", undefined_value, &.{number(0)}) });
    try testing.expect(value_module.is_object(boxed));
    try test_runtime.expect_value(call(rt, "Boolean.prototype.valueOf", boxed, &.{}), false_value);
    try test_runtime.expect_text(rt, call(rt, "Boolean.prototype.toString", true_value, &.{}), "true");
    try test_runtime.expect_text(rt, call(rt, "Boolean.prototype.toString", boxed, &.{}), "false");
    try test_runtime.expect_thrown(rt, call(rt, "Boolean.prototype.toString", number(1), &.{}), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "Boolean.prototype.valueOf", number(1), &.{}), "TypeError");
}

test "BigInt converts integral numbers and primitives and prints in radixes" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try test_runtime.expect_thrown(rt, test_runtime.construct(rt, "BigInt", &.{number(1)}), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "BigInt", undefined_value, &.{number(1.5)}), "RangeError");
    try test_runtime.expect_thrown(rt, call(rt, "BigInt", undefined_value, &.{number(std.math.inf(f64))}), "RangeError");
    try test_runtime.expect_text(rt, call(rt, "BigInt.prototype.toString", try test_runtime.call_value(rt, "BigInt", undefined_value, &.{number(-42)}), &.{}), "-42");
    const from_true = try test_runtime.call_value(rt, "BigInt", undefined_value, &.{true_value});
    try test_runtime.expect_text(rt, call(rt, "BigInt.prototype.toString", from_true, &.{}), "1");
    const from_false = try test_runtime.call_value(rt, "BigInt", undefined_value, &.{false_value});
    try test_runtime.expect_text(rt, call(rt, "BigInt.prototype.toString", from_false, &.{}), "0");
    const from_text = try test_runtime.call_value(rt, "BigInt", undefined_value, &.{text(rt, "255")});
    try test_runtime.expect_text(rt, call(rt, "BigInt.prototype.toString", from_text, &.{number(16)}), "ff");
    try test_runtime.expect_text(rt, call(rt, "BigInt.prototype.toString", from_text, &.{number(10)}), "255");
    try test_runtime.expect_value(call(rt, "BigInt", undefined_value, &.{from_text}), from_text);
    try test_runtime.expect_thrown(rt, call(rt, "BigInt", undefined_value, &.{text(rt, "1.5")}), "SyntaxError");
    const symbol = try test_runtime.call_value(rt, "Symbol", undefined_value, &.{});
    try test_runtime.expect_thrown(rt, call(rt, "BigInt", undefined_value, &.{symbol}), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "BigInt", undefined_value, &.{undefined_value}), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "BigInt", undefined_value, &.{null_value}), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "BigInt.prototype.toString", from_text, &.{number(1)}), "RangeError");
    try test_runtime.expect_thrown(rt, call(rt, "BigInt.prototype.toString", from_text, &.{number(37)}), "RangeError");
    try test_runtime.expect_thrown(rt, call(rt, "BigInt.prototype.toString", number(1), &.{}), "TypeError");
    try test_runtime.expect_value(call(rt, "BigInt.prototype.valueOf", from_text, &.{}), from_text);
    const boxed = try test_runtime.call_value(rt, "Object", undefined_value, &.{from_text});
    try test_runtime.expect_value(call(rt, "BigInt.prototype.valueOf", boxed, &.{}), from_text);
    try test_runtime.expect_thrown(rt, call(rt, "BigInt.prototype.valueOf", number(1), &.{}), "TypeError");
}

test "to_bigint turns an object into a primitive first" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const five = try test_runtime.call_value(rt, "BigInt", undefined_value, &.{number(5)});
    const wrapper = try test_runtime.call_value(rt, "Object", undefined_value, &.{five});
    try testing.expect(value_module.is_object(wrapper));
    const converted = try primitive.to_bigint(rt, wrapper);
    try testing.expect(value_module.is_bigint(converted));
    try test_runtime.expect_text(rt, call(rt, "BigInt.prototype.toString", converted, &.{}), "5");
    // A BigInt64Array takes the wrapper as its BigInt.
    const big = test_runtime.construct(rt, "BigInt64Array", &.{number(1)}).value;
    const object = @import("../object.zig");
    const fill = try object.get_property(rt, big, object.key_from_bytes(rt, "fill"));
    _ = try @import("../function.zig").call(rt, fill, big, &.{wrapper});
    const first = try object.get_property(rt, big, object.index_key(0));
    try test_runtime.expect_text(rt, call(rt, "BigInt.prototype.toString", first, &.{}), "5");
    try test_runtime.expect_thrown(rt, test_runtime.outcome_of(rt, primitive.to_bigint(rt, test_runtime.lookup(rt, "Math"))), "SyntaxError");
}
