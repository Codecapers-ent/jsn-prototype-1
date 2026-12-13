//
// Tests of bigint-methods.zig, through the shared test runtime.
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

test "BigInt.asIntN and asUintN wrap and reject bad bit counts" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const big = try test_runtime.call_value(rt, "BigInt", undefined_value, &.{number(255)});
    const signed = try test_runtime.call_value(rt, "BigInt.asIntN", undefined_value, &.{ number(8), big });
    try test_runtime.expect_text(rt, call(rt, "BigInt.prototype.toString", signed, &.{}), "-1");
    const unsigned = try test_runtime.call_value(rt, "BigInt.asUintN", undefined_value, &.{ number(4), big });
    try test_runtime.expect_text(rt, call(rt, "BigInt.prototype.toString", unsigned, &.{}), "15");
    const zero_bits = try test_runtime.call_value(rt, "BigInt.asIntN", undefined_value, &.{ number(0), big });
    try test_runtime.expect_text(rt, call(rt, "BigInt.prototype.toString", zero_bits, &.{}), "0");
    const wide = try test_runtime.call_value(rt, "BigInt.asUintN", undefined_value, &.{ number(200), big });
    try test_runtime.expect_text(rt, call(rt, "BigInt.prototype.toString", wide, &.{}), "255");
    try test_runtime.expect_thrown(rt, call(rt, "BigInt.asIntN", undefined_value, &.{ number(-1), big }), "RangeError");
    try test_runtime.expect_thrown(rt, call(rt, "BigInt.asUintN", undefined_value, &.{ number(8), number(1) }), "TypeError");
    try test_runtime.expect_text(rt, call(rt, "BigInt.prototype.toString", big, &.{number(16)}), "ff");
    try test_runtime.expect_thrown(rt, call(rt, "BigInt.prototype.toString", big, &.{number(1)}), "RangeError");
    try test_runtime.expect_thrown(rt, call(rt, "BigInt", undefined_value, &.{number(1.5)}), "RangeError");
    try test_runtime.expect_thrown(rt, test_runtime.construct(rt, "BigInt", &.{number(1)}), "TypeError");
}
