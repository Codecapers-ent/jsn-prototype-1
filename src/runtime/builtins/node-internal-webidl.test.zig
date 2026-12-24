//
// Tests of node-internal-webidl.zig, node's lib/internal/webidl.js converters.
//

const std = @import("std");
const node_shared = @import("node-shared.zig");
const promise = @import("../promise.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const symbol = @import("../symbol.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");
const webidl = @import("node-internal-webidl.zig");

const testing = std.testing;

//
// Reads the string property `name` of `target` as latin1 bytes compared to `expected`.
//
fn expect_text(rt: anytype, target: value_module.Value, name: []const u8, expected: []const u8) !void {
    const value = try node_shared.property(rt, target, name);
    try testing.expect(string.equals_latin1(rt, value, expected));
}

test "makeException puts the prefix and context before the message and codes the error" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const plain = try webidl.make_exception(rt, "is bad.", .{});
    try expect_text(rt, plain, "message", "Value is bad.");
    try expect_text(rt, plain, "code", "ERR_INVALID_ARG_TYPE");
    const full = try webidl.make_exception(rt, "is bad.", .{ .prefix = "Failed", .context = "Argument 1", .code = "ERR_X" });
    try expect_text(rt, full, "message", "Failed: Argument 1 is bad.");
    try expect_text(rt, full, "code", "ERR_X");
    const bare = try webidl.make_exception(rt, "is bad.", .{ .prefix = "", .context = "", .code = "" });
    try expect_text(rt, bare, "message", "is bad.");
    try expect_text(rt, bare, "code", "ERR_INVALID_ARG_TYPE");
}

test "DOMString converts a value with String and throws a coded TypeError for a Symbol" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const converted = try webidl.dom_string(rt, value_module.from_number(12), .{});
    try testing.expect(string.equals_latin1(rt, converted, "12"));
    const made = symbol.create_symbol(rt, node_shared.text_value(rt, "s"));
    try testing.expectError(error.Thrown, webidl.dom_string(rt, made, .{}));
    const thrown = promise.take_exception(rt);
    try expect_text(rt, thrown, "message", "Value is a Symbol and cannot be converted to a string.");
    try expect_text(rt, thrown, "code", "ERR_INVALID_ARG_TYPE");
}

//
// The element converter of the sequence tests: throws for a string with the element's
// context, and doubles a number, counting its calls in `calls`.
//
fn double_or_throw(rt: *runtime_state.Runtime, calls: *u32, value: value_module.Value, options: webidl.ConversionOptions) runtime_state.Thrown!value_module.Value {
    calls.* += 1;
    if (value_module.is_string(value)) {
        return webidl.interface(rt, value, false, "Number", options);
    }
    return value_module.from_number(value_module.to_number_unchecked(value) * 2);
}

//
// Expects the last call to have thrown a coded TypeError with `message`, and clears it.
//
fn expect_thrown_message(rt: *runtime_state.Runtime, result: anytype, message: []const u8) !void {
    try testing.expectError(error.Thrown, result);
    const thrown = promise.take_exception(rt);
    try expect_text(rt, thrown, "message", message);
    try expect_text(rt, thrown, "code", "ERR_INVALID_ARG_TYPE");
}

test "createSequenceConverter steps the iterator and converts each element with its context" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var calls: u32 = 0;
    const list = try test_runtime.call_value(rt, "Array.of", value_module.undefined_value, &.{ value_module.from_number(1), value_module.from_number(4) });
    const converted = try webidl.sequence(rt, list, .{ .context = "signals" }, &calls, double_or_throw);
    try testing.expectEqual(@as(u32, 2), calls);
    try testing.expectEqual(value_module.from_number(8), try node_shared.property(rt, converted, "1"));
    const with_text = try test_runtime.call_value(rt, "Array.of", value_module.undefined_value, &.{ value_module.from_number(1), node_shared.text_value(rt, "x") });
    try expect_thrown_message(rt, webidl.sequence(rt, with_text, .{ .context = "signals" }, &calls, double_or_throw), "signals[1] is not of type Number.");
    try expect_thrown_message(rt, webidl.sequence(rt, with_text, .{}, &calls, double_or_throw), "Value[1] is not of type Number.");
    try expect_thrown_message(rt, webidl.sequence(rt, value_module.from_number(1), .{ .context = "signals" }, &calls, double_or_throw), "signals cannot be converted to sequence.");
    // An object with no iterator method, one whose iterator is not an object, one whose next
    // is not a function, and one whose step is not an object.
    const no_iterator = try test_runtime.call_value(rt, "Object", value_module.undefined_value, &.{});
    try expect_thrown_message(rt, webidl.sequence(rt, no_iterator, .{}, &calls, double_or_throw), "Value cannot be converted to sequence.");
    const returns_number = try make_iterable(rt, 0);
    try expect_thrown_message(rt, webidl.sequence(rt, returns_number, .{}, &calls, double_or_throw), "Value cannot be converted to sequence.");
    const next_not_function = try make_iterable(rt, 1);
    try expect_thrown_message(rt, webidl.sequence(rt, next_not_function, .{}, &calls, double_or_throw), "Value cannot be converted to sequence.");
    const step_not_object = try make_iterable(rt, 2);
    try expect_thrown_message(rt, webidl.sequence(rt, step_not_object, .{}, &calls, double_or_throw), "Value cannot be converted to sequence.");
}

test "createInterfaceConverter gives the value that passes the brand check" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const value = value_module.from_number(3);
    try testing.expectEqual(value, try webidl.interface(rt, value, true, "AbortSignal", .{}));
    try expect_thrown_message(rt, webidl.interface(rt, value, false, "AbortSignal", .{ .context = "signal" }), "signal is not of type AbortSignal.");
    var buffer: [32]u8 = undefined;
    try testing.expectEqualStrings("Value[7]", webidl.sequence_element_context(&buffer, 7, .{}));
    try testing.expect(webidl.is_object_type(no_value_object(rt)));
    try testing.expect(!webidl.is_object_type(value));
}

//
// A plain object, for is_object_type.
//
fn no_value_object(rt: *runtime_state.Runtime) value_module.Value {
    return @import("../object.zig").create_plain_object(rt);
}

//
// The body of an iterator method of make_iterable: gives 1 (kind 0), an object whose next is
// 1 (kind 1), or an object whose next gives 1 (kind 2), as the kind in its state says.
//
fn iterator_body(rt: *runtime_state.Runtime, call: *const @import("define.zig").NativeCall) runtime_state.Thrown!value_module.Value {
    const kind = value_module.to_number_unchecked(try node_shared.state_get(rt, node_shared.state_of(call), "kind"));
    if (kind == 0) return value_module.from_number(1);
    const iterator = no_value_object(rt);
    if (kind == 1) {
        try node_shared.set_property(rt, iterator, "next", value_module.from_number(1));
    } else {
        try node_shared.set_property(rt, iterator, "next", node_shared.make_plain_function(rt, one_body, "next", 0, node_shared.state_of(call)));
    }
    return iterator;
}

//
// A next method that gives 1.
//
fn one_body(rt: *runtime_state.Runtime, call: *const @import("define.zig").NativeCall) runtime_state.Thrown!value_module.Value {
    _ = rt;
    _ = call;
    return value_module.from_number(1);
}

//
// An object whose Symbol.iterator method is iterator_body with the given kind.
//
fn make_iterable(rt: *runtime_state.Runtime, kind: f64) !value_module.Value {
    const state = node_shared.make_state(rt);
    node_shared.state_set(rt, state, "kind", value_module.from_number(kind));
    const iterable = no_value_object(rt);
    const method = node_shared.make_plain_function(rt, iterator_body, "", 0, state);
    try @import("../object.zig").set_property(rt, iterable, runtime_state.well_known_symbol(rt, .iterator), method);
    return iterable;
}

test "convertToInt wraps, clamps and enforces the range as node's does" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const n = value_module.from_number;
    // The in-range shortcut, -0 to +0 and the integer part.
    try testing.expectEqual(@as(f64, 7), try webidl.unsigned_long(rt, n(7), .{}));
    try testing.expectEqual(@as(f64, 7), try webidl.unsigned_long(rt, n(7.9), .{}));
    try testing.expectEqual(@as(f64, 0), try webidl.unsigned_long(rt, n(-0.0), .{}));
    try testing.expect(!std.math.signbit(try webidl.unsigned_long(rt, n(-0.5), .{})));
    // Out of range wraps modulo 2^32; NaN and the infinities give 0.
    try testing.expectEqual(@as(f64, 4294967295), try webidl.unsigned_long(rt, n(-1), .{}));
    try testing.expectEqual(@as(f64, 1), try webidl.unsigned_long(rt, n(4294967297), .{}));
    try testing.expectEqual(@as(f64, 0), try webidl.unsigned_long(rt, n(std.math.inf(f64)), .{}));
    try testing.expectEqual(@as(f64, 0), try webidl.unsigned_long(rt, n(std.math.nan(f64)), .{}));
    try testing.expectEqual(@as(f64, 5), try webidl.unsigned_long(rt, string.string_from_latin1(rt, "5"), .{}));
    try testing.expectEqual(@as(f64, -1), try webidl.convert_to_int(rt, n(65535), 16, true, .{}));
    try testing.expectEqual(@as(f64, -2147483648), try webidl.convert_to_int(rt, string.string_from_latin1(rt, "2147483648"), 32, true, .{}));
    // The 64-bit wrap of BigInt modulo 2^64.
    try testing.expectEqual(@as(f64, 0), try webidl.convert_to_int(rt, n(18446744073709551616), 64, false, .{}));
    try testing.expectEqual(@as(f64, -9007199254740992), try webidl.convert_to_int(rt, n(18437736874454810624.0), 64, true, .{}));
    try testing.expectEqual(@as(f64, 18446744073709551616 - 9007199254740992), try webidl.convert_to_int(rt, n(-9007199254740992), 64, false, .{}));
    // [Clamp] rounds ties to even and clamps into the range.
    try testing.expectEqual(@as(f64, 2), try webidl.convert_to_int(rt, n(2.5), 8, false, .{ .clamp = true }));
    try testing.expectEqual(@as(f64, 4), try webidl.convert_to_int(rt, n(3.5), 8, false, .{ .clamp = true }));
    try testing.expectEqual(@as(f64, 255), try webidl.convert_to_int(rt, n(300), 8, false, .{ .clamp = true }));
    try testing.expectEqual(@as(f64, -128), try webidl.convert_to_int(rt, string.string_from_latin1(rt, "-300"), 8, true, .{ .clamp = true }));
    try testing.expectEqual(@as(f64, 0), try webidl.convert_to_int(rt, n(-1), 8, false, .{ .clamp = true }));
    try testing.expectEqual(@as(f64, -3), try webidl.convert_to_int(rt, string.string_from_latin1(rt, "-2.6"), 8, true, .{ .clamp = true }));
    // [EnforceRange] refuses what is not finite or out of range.
    try expect_thrown_message(rt, webidl.convert_to_int(rt, n(std.math.inf(f64)), 8, false, .{ .enforce_range = true, .context = "x" }), "x is not a finite number.");
    try expect_thrown_message(rt, webidl.convert_to_int(rt, string.string_from_latin1(rt, "NaN"), 8, false, .{ .enforce_range = true, .context = "x" }), "x is not a finite number.");
    try testing.expectError(error.Thrown, webidl.convert_to_int(rt, n(256), 8, false, .{ .enforce_range = true, .context = "x" }));
    const out_of_range = promise.take_exception(rt);
    try expect_text(rt, out_of_range, "message", "x is outside the expected range of 0 to 255.");
    try expect_text(rt, out_of_range, "code", "ERR_OUT_OF_RANGE");
    try testing.expectError(error.Thrown, webidl.convert_to_int(rt, string.string_from_latin1(rt, "-200"), 8, true, .{ .enforce_range = true, .context = "x" }));
    try expect_text(rt, promise.take_exception(rt), "message", "x is outside the expected range of -128 to 127.");
    try testing.expectEqual(@as(f64, 3), try webidl.convert_to_int(rt, string.string_from_latin1(rt, "3.7"), 8, false, .{ .enforce_range = true }));
    // toNumber refuses a BigInt and a Symbol.
    const big = try test_runtime.call_value(rt, "BigInt", value_module.undefined_value, &.{n(1)});
    try expect_thrown_message(rt, webidl.unsigned_long(rt, big, .{ .context = "maxSize" }), "maxSize is a BigInt and cannot be converted to a number.");
    try expect_thrown_message(rt, webidl.unsigned_long(rt, symbol.create_symbol(rt, string.string_from_latin1(rt, "s")), .{}), "Value is a Symbol and cannot be converted to a number.");
    try testing.expectEqual(@as(f64, 0), webidl.modulo(-4, 4));
}
