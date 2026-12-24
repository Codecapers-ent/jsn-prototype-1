//
// Tests node-dom-exception.zig, node v26's lib/internal/per_context/domexception.js: the
// DOMException class and its prototype chain, the constructor's options, the name, message
// and code getters with the disused names, the code constants, throwInvalidThisError and
// QuotaExceededError's options and getters. Each expectation is what node v26 gives.
//

const std = @import("std");
const define = @import("define.zig");
const dom_exception = @import("node-dom-exception.zig");
const function = @import("../function.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const symbol = @import("../symbol.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;
const null_value = value_module.null_value;

//
// Returns property `name` of `target`.
//
fn property(rt: *Runtime, target: Value, name: []const u8) !Value {
    return node_shared.property(rt, target, name);
}

//
// A string value.
//
fn text(rt: *Runtime, bytes: []const u8) Value {
    return string.string_from_latin1(rt, bytes);
}

//
// A number value.
//
fn number(value: f64) Value {
    return value_module.from_number(value);
}

//
// Expects `value` to be the string `expected`.
//
fn expect_text(rt: *Runtime, value: Value, expected: []const u8) !void {
    try testing.expect(value_module.is_string(value));
    if (!string.equals_latin1(rt, value, expected)) {
        std.debug.print("expected \"{s}\"\n", .{expected});
        return error.TestUnexpectedText;
    }
}

//
// Takes the exception a call threw, failing the test when it did not throw.
//
fn take_thrown(rt: *Runtime, result: anytype) !Value {
    if (result) |_| {
        return error.TestExpectedThrow;
    } else |_| {}
    const thrown = rt.pending_exception;
    rt.pending_exception = undefined_value;
    return thrown;
}

//
// The own string keys of `target`, joined with commas.
//
fn own_names(rt: *Runtime, target: Value) !Value {
    const object_class = runtime_state.intrinsic(rt, .object_constructor);
    const names = try node_shared.call_method(rt, object_class, "getOwnPropertyNames", &.{target});
    return node_shared.call_method(rt, names, "join", &.{text(rt, ",")});
}

test "DOMException is a class whose instances are Errors with node's prototype chain" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const class = try dom_exception.create_dom_exception(rt);
    try testing.expectEqual(runtime_state.intrinsic(rt, .function_prototype), try object.get_prototype_of(rt, class));
    try testing.expectEqual(number(0), try property(rt, class, "length"));
    const prototype = try property(rt, class, "prototype");
    try testing.expectEqual(runtime_state.intrinsic(rt, .error_prototype), try object.get_prototype_of(rt, prototype));
    try expect_text(rt, try object.get_property(rt, prototype, runtime_state.well_known_symbol(rt, .to_string_tag)), "DOMException");
    for ([_][]const u8{ "name", "message", "code" }) |name| {
        var descriptor: object.PropertyDescriptor = .{};
        try testing.expect(try object.get_own_property(rt, prototype, define.key_of(rt, name), &descriptor));
        try testing.expect(descriptor.fields & object.descriptor_field.enumerable != 0);
    }
    // The constants, enumerable and fixed, on the class and the prototype.
    try testing.expectEqual(number(20), try property(rt, class, "ABORT_ERR"));
    try testing.expectEqual(number(25), try property(rt, prototype, "DATA_CLONE_ERR"));
    var constant: object.PropertyDescriptor = .{};
    try testing.expect(try object.get_own_property(rt, class, define.key_of(rt, "INDEX_SIZE_ERR"), &constant));
    try testing.expect(constant.fields & object.descriptor_field.writable == 0);
    // An instance: an Error, stack first, then cause, its stack header read lazily.
    const options = object.create_plain_object(rt);
    try node_shared.set_property(rt, options, "name", text(rt, "AbortError"));
    try node_shared.set_property(rt, options, "cause", number(1));
    const made = try function.construct(rt, class, &.{ text(rt, "m"), options }, class);
    try testing.expectEqual(prototype, try object.get_prototype_of(rt, made));
    try expect_text(rt, try own_names(rt, made), "stack,cause");
    try expect_text(rt, try property(rt, made, "name"), "AbortError");
    try expect_text(rt, try property(rt, made, "message"), "m");
    try testing.expectEqual(number(20), try property(rt, made, "code"));
    try testing.expectEqual(number(1), try property(rt, made, "cause"));
    const stack = try property(rt, made, "stack");
    try testing.expectEqual(value_module.true_value, try node_shared.call_method(rt, stack, "startsWith", &.{text(rt, "AbortError: m")}));
    // A subclass keeps its prototype; Reflect.construct with Object gives Object.prototype.
    const object_class = runtime_state.intrinsic(rt, .object_constructor);
    const plain = try function.construct(rt, class, &.{text(rt, "x")}, object_class);
    try testing.expectEqual(runtime_state.intrinsic(rt, .object_prototype), try object.get_prototype_of(rt, plain));
    const called = try take_thrown(rt, function.call(rt, class, undefined_value, &.{}));
    try expect_text(rt, try property(rt, called, "message"), "Class constructor DOMException cannot be invoked without 'new'");
}

test "DOMException's options give the name, and the defaults are '' and 'Error'" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const class = try dom_exception.create_dom_exception(rt);
    const bare = try function.construct(rt, class, &.{}, class);
    try expect_text(rt, try property(rt, bare, "name"), "Error");
    try expect_text(rt, try property(rt, bare, "message"), "");
    try testing.expectEqual(number(0), try property(rt, bare, "code"));
    try expect_text(rt, try own_names(rt, bare), "stack");
    // A falsy or non-object options is the name, as `${options}`.
    const with_null = try function.construct(rt, class, &.{ text(rt, "a"), null_value }, class);
    try expect_text(rt, try property(rt, with_null, "name"), "null");
    const numbered = try function.construct(rt, class, &.{ number(1), number(5) }, class);
    try expect_text(rt, try property(rt, numbered, "name"), "5");
    try expect_text(rt, try property(rt, numbered, "message"), "1");
    // An object without a name gives 'undefined'; a disused name gives the code 0.
    const nameless = try function.construct(rt, class, &.{ text(rt, "a"), object.create_plain_object(rt) }, class);
    try expect_text(rt, try property(rt, nameless, "name"), "undefined");
    const disused = try function.construct(rt, class, &.{ text(rt, "a"), text(rt, "ValidationError") }, class);
    try testing.expectEqual(number(0), try property(rt, disused, "code"));
    const found = try function.construct(rt, class, &.{ text(rt, "a"), text(rt, "NotFoundError") }, class);
    try testing.expectEqual(number(8), try property(rt, found, "code"));
    // A symbol message cannot be made a string.
    const symbol_message = try take_thrown(rt, function.construct(rt, class, &.{symbol.create_symbol(rt, text(rt, "s"))}, class));
    try expect_text(rt, try property(rt, symbol_message, "message"), "Cannot convert a Symbol value to a string");
}

test "a getter on another object throws throwInvalidThisError's TypeError" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const class = try dom_exception.create_dom_exception(rt);
    const prototype = try property(rt, class, "prototype");
    for ([_][]const u8{ "name", "message", "code" }) |name| {
        var descriptor: object.PropertyDescriptor = .{};
        try testing.expect(try object.get_own_property(rt, prototype, define.key_of(rt, name), &descriptor));
        const err = try take_thrown(rt, function.call(rt, descriptor.getter, object.create_plain_object(rt), &.{}));
        try expect_text(rt, try property(rt, err, "code"), "ERR_INVALID_THIS");
        try expect_text(rt, try property(rt, err, "message"), "Value of \"this\" must be of DOMException");
        try expect_text(rt, try own_names(rt, err), "stack,message,toString,code");
        try expect_text(rt, try node_shared.call_method(rt, err, "toString", &.{}), "TypeError [ERR_INVALID_THIS]: Value of \"this\" must be of DOMException");
    }
}

test "QuotaExceededError extends DOMException with a checked quota and requested" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const parent = try dom_exception.create_dom_exception(rt);
    const class = try dom_exception.create_quota_exceeded_error(rt, parent);
    try testing.expectEqual(parent, try object.get_prototype_of(rt, class));
    try testing.expectEqual(number(0), try property(rt, class, "length"));
    const prototype = try property(rt, class, "prototype");
    try expect_text(rt, try object.get_property(rt, prototype, runtime_state.well_known_symbol(rt, .to_string_tag)), "QuotaExceededError");
    const options = object.create_plain_object(rt);
    try node_shared.set_property(rt, options, "quota", text(rt, "2"));
    try node_shared.set_property(rt, options, "requested", number(3));
    const made = try function.construct(rt, class, &.{ text(rt, "q"), options }, class);
    try testing.expectEqual(number(2), try property(rt, made, "quota"));
    try testing.expectEqual(number(3), try property(rt, made, "requested"));
    try expect_text(rt, try property(rt, made, "name"), "QuotaExceededError");
    try testing.expectEqual(number(22), try property(rt, made, "code"));
    const bare = try function.construct(rt, class, &.{}, class);
    try testing.expectEqual(null_value, try property(rt, bare, "quota"));
    try testing.expectEqual(null_value, try property(rt, bare, "requested"));
    try expect_text(rt, try property(rt, bare, "message"), "");
    const cases = [_]struct { key: []const u8, value: f64, name: []const u8, message: []const u8 }{
        .{ .key = "quota", .value = std.math.nan(f64), .name = "TypeError", .message = "Cannot convert options.quota to a double: the value is NaN" },
        .{ .key = "requested", .value = std.math.inf(f64), .name = "TypeError", .message = "Cannot convert options.requested to a double: the value is Infinity" },
        .{ .key = "requested", .value = -1, .name = "RangeError", .message = "options.requested must not be negative" },
        .{ .key = "quota", .value = -1, .name = "RangeError", .message = "options.quota must not be negative" },
    };
    for (cases) |case| {
        const bad = object.create_plain_object(rt);
        try node_shared.set_property(rt, bad, case.key, number(case.value));
        const err = try take_thrown(rt, function.construct(rt, class, &.{ text(rt, "q"), bad }, class));
        try expect_text(rt, try property(rt, err, "name"), case.name);
        try expect_text(rt, try property(rt, err, "message"), case.message);
    }
    const crossed = object.create_plain_object(rt);
    try node_shared.set_property(rt, crossed, "quota", number(3));
    try node_shared.set_property(rt, crossed, "requested", number(2));
    const err = try take_thrown(rt, function.construct(rt, class, &.{ text(rt, "q"), crossed }, class));
    try expect_text(rt, try property(rt, err, "message"), "options.requested must not be less than options.quota");
    // `in` on a primitive options throws; null options gives nulls.
    _ = try take_thrown(rt, function.construct(rt, class, &.{ text(rt, "q"), number(5) }, class));
    const with_null = try function.construct(rt, class, &.{ text(rt, "q"), null_value }, class);
    try testing.expectEqual(null_value, try property(rt, with_null, "quota"));
    // The getters on a DOMException that is not a QuotaExceededError.
    var descriptor: object.PropertyDescriptor = .{};
    try testing.expect(try object.get_own_property(rt, prototype, define.key_of(rt, "quota"), &descriptor));
    const plain = try function.construct(rt, parent, &.{}, parent);
    const invalid = try take_thrown(rt, function.call(rt, descriptor.getter, plain, &.{}));
    try expect_text(rt, try property(rt, invalid, "message"), "Value of \"this\" must be of QuotaExceededError");
    var requested: object.PropertyDescriptor = .{};
    try testing.expect(try object.get_own_property(rt, prototype, define.key_of(rt, "requested"), &requested));
    _ = try take_thrown(rt, function.call(rt, requested.getter, number(1), &.{}));
    _ = try take_thrown(rt, function.call(rt, class, undefined_value, &.{}));
}
