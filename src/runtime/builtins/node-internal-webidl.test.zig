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
