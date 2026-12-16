//
// Tests of symbol.zig, through the shared test runtime.
//

const std = @import("std");
const object = @import("../object.zig");
const symbol_builtins = @import("symbol.zig");
const runtime_state = @import("../runtime-state.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;

const call = test_runtime.call;
const number = test_runtime.number;
const undefined_value = value_module.undefined_value;
const true_value = value_module.true_value;
const false_value = value_module.false_value;

test "Symbol makes symbols, Symbol.for shares them and keyFor finds their keys" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const made = try test_runtime.call_value(rt, "Symbol", undefined_value, &.{test_runtime.text(rt, "d")});
    try testing.expect(value_module.is_symbol(made));
    try test_runtime.expect_text(rt, call(rt, "Symbol.prototype.toString", made, &.{}), "Symbol(d)");
    try test_runtime.expect_value(call(rt, "Symbol.prototype.valueOf", made, &.{}), made);
    try test_runtime.expect_value(call(rt, "Symbol.keyFor", undefined_value, &.{made}), undefined_value);
    const shared = try test_runtime.call_value(rt, "Symbol.for", undefined_value, &.{test_runtime.text(rt, "k")});
    try test_runtime.expect_value(call(rt, "Symbol.for", undefined_value, &.{test_runtime.text(rt, "k")}), shared);
    try test_runtime.expect_text(rt, call(rt, "Symbol.keyFor", undefined_value, &.{shared}), "k");
    try test_runtime.expect_thrown(rt, call(rt, "Symbol.keyFor", undefined_value, &.{number(1)}), "TypeError");
    try test_runtime.expect_thrown(rt, test_runtime.construct(rt, "Symbol", &.{}), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "Symbol.prototype.toString", number(1), &.{}), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "Symbol.prototype.valueOf", number(1), &.{}), "TypeError");
    const plain = try test_runtime.call_value(rt, "Symbol", undefined_value, &.{});
    try test_runtime.expect_text(rt, call(rt, "Symbol.prototype.toString", plain, &.{}), "Symbol()");
    try test_runtime.expect_text(rt, test_runtime.call_getter(rt, "Symbol.prototype.description", made), "d");
    try test_runtime.expect_value(test_runtime.call_getter(rt, "Symbol.prototype.description", plain), undefined_value);
    const boxed = try test_runtime.call_value(rt, "Object", undefined_value, &.{made});
    try test_runtime.expect_value(call(rt, "Symbol.prototype.valueOf", boxed, &.{}), made);
}

test "Symbol.for registers a new key once" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const first = try test_runtime.call_value(rt, "Symbol.for", undefined_value, &.{test_runtime.text(rt, "fresh-key")});
    const other = try test_runtime.call_value(rt, "Symbol.for", undefined_value, &.{test_runtime.text(rt, "other-key")});
    try testing.expect(first != other);
    try test_runtime.expect_value(call(rt, "Symbol.for", undefined_value, &.{test_runtime.text(rt, "other-key")}), other);
}

test "registered_symbol gives the symbol Symbol.for gives for the same key" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const made = symbol_builtins.registered_symbol(rt, test_runtime.text(rt, "shared-key"));
    try testing.expect(value_module.is_symbol(made));
    try test_runtime.expect_value(call(rt, "Symbol.for", undefined_value, &.{test_runtime.text(rt, "shared-key")}), made);
    try testing.expectEqual(made, symbol_builtins.registered_symbol(rt, test_runtime.text(rt, "shared-key")));
}

test "Symbol.dispose and Symbol.asyncDispose are well-known symbols with their descriptions" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const dispose = test_runtime.lookup(rt, "Symbol.dispose");
    const async_dispose = test_runtime.lookup(rt, "Symbol.asyncDispose");
    try std.testing.expect(value_module.is_symbol(dispose));
    try std.testing.expect(value_module.is_symbol(async_dispose));
    try std.testing.expect(dispose != async_dispose);
    try std.testing.expectEqual(runtime_state.well_known_symbol(rt, .dispose), dispose);
    try test_runtime.expect_text(rt, test_runtime.call_getter(rt, "Symbol.prototype.description", dispose), "Symbol.dispose");
    try test_runtime.expect_text(rt, test_runtime.call_getter(rt, "Symbol.prototype.description", async_dispose), "Symbol.asyncDispose");
}
