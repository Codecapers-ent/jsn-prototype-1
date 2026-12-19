//
// Tests node-dom-exception.zig: the DOMException constructor, its getters, legacy codes and
// constants, against a full runtime.
//

const std = @import("std");
const define = @import("define.zig");
const dom_exception = @import("node-dom-exception.zig");
const function = @import("../function.zig");
const object = @import("../object.zig");
const string = @import("../string.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const Runtime = @import("../runtime-state.zig").Runtime;
const Value = value_module.Value;

//
// Returns property `name` of `target`, failing the test when reading it throws.
//
fn property(rt: *Runtime, target: Value, name: []const u8) !Value {
    return object.get_property(rt, target, define.key_of(rt, name));
}

//
// Returns whether the string `value` holds `text`.
//
fn holds(rt: *Runtime, value: Value, text: []const u8) bool {
    return string.equals_latin1(rt, value, text);
}

test "create_dom_exception makes a constructor with getters, codes and constants" {
    //
    // A DOMException holds its name and message behind getters, its code is the legacy code
    // of its name, the constants sit on the constructor and the prototype, and a getter on
    // another object throws ERR_INVALID_THIS.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const constructor = try dom_exception.create_dom_exception(rt);
    const message = string.string_from_latin1(rt, "boom");
    const name = string.string_from_latin1(rt, "AbortError");
    const made = try function.construct(rt, constructor, &.{ message, name }, constructor);
    try testing.expect(holds(rt, try property(rt, made, "name"), "AbortError"));
    try testing.expect(holds(rt, try property(rt, made, "message"), "boom"));
    try testing.expectEqual(@as(f64, 20), value_module.to_number_unchecked(
        try property(rt, made, "code"),
    ));
    try testing.expectEqual(@as(f64, 20), value_module.to_number_unchecked(
        try property(rt, constructor, "ABORT_ERR"),
    ));
    const prototype = try property(rt, constructor, "prototype");
    try testing.expectEqual(@as(f64, 25), value_module.to_number_unchecked(
        try property(rt, prototype, "DATA_CLONE_ERR"),
    ));
    const stack = try property(rt, made, "stack");
    try testing.expect(string.length_of(stack) > 0);
    try testing.expectError(error.Thrown, property(rt, prototype, "name"));
    const thrown = rt.pending_exception;
    try testing.expect(holds(rt, try property(rt, thrown, "code"), "ERR_INVALID_THIS"));
}

test "dom_exception_constructor defaults, options and cause" {
    //
    // With no arguments the name is Error and the message empty; an options object gives
    // the name and a non-enumerable cause; calling without new throws.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const constructor = try dom_exception.create_dom_exception(rt);
    const empty = try function.construct(rt, constructor, &.{}, constructor);
    try testing.expect(holds(rt, try property(rt, empty, "name"), "Error"));
    try testing.expectEqual(@as(u32, 0), string.length_of(try property(rt, empty, "message")));
    try testing.expectEqual(@as(f64, 0), value_module.to_number_unchecked(
        try property(rt, empty, "code"),
    ));
    const options = object.create_plain_object(rt);
    define.define_value(
        rt,
        options,
        "name",
        string.string_from_latin1(rt, "DataCloneError"),
        7,
    );
    define.define_value(rt, options, "cause", value_module.from_number(5), 7);
    const message = string.string_from_latin1(rt, "m");
    const caused = try function.construct(rt, constructor, &.{ message, options }, constructor);
    try testing.expect(holds(rt, try property(rt, caused, "name"), "DataCloneError"));
    try testing.expectEqual(@as(f64, 25), value_module.to_number_unchecked(
        try property(rt, caused, "code"),
    ));
    try testing.expectEqual(@as(f64, 5), value_module.to_number_unchecked(
        try property(rt, caused, "cause"),
    ));
    try testing.expectError(
        error.Thrown,
        function.call(rt, constructor, value_module.undefined_value, &.{}),
    );
}

test "legacy_code_of and frames_of" {
    //
    // A name with a legacy code gives it, another gives 0, and the frames of a stack start
    // at its first newline.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const abort = string.string_from_latin1(rt, "AbortError");
    try testing.expectEqual(@as(u32, 20), dom_exception.legacy_code_of(rt, abort));
    const other = string.string_from_latin1(rt, "SomethingElse");
    try testing.expectEqual(@as(u32, 0), dom_exception.legacy_code_of(rt, other));
    const stack = string.string_from_latin1(rt, "Error: m\n    at <anonymous>");
    try testing.expect(holds(rt, dom_exception.frames_of(rt, stack), "\n    at <anonymous>"));
    const bare = string.string_from_latin1(rt, "Error");
    try testing.expectEqual(@as(u32, 0), string.length_of(dom_exception.frames_of(rt, bare)));
}

//
// Constructs `constructor` with `arguments` and returns what it threw, failing the test when
// it threw nothing.
//
fn construct_thrown(rt: *Runtime, constructor: Value, arguments: []const Value) !Value {
    const outcome = test_runtime.outcome_of(rt, function.construct(rt, constructor, arguments, constructor));
    try testing.expect(outcome == .thrown);
    return outcome.thrown;
}

//
// Makes an options object holding `name` with `value`.
//
fn option(rt: *Runtime, name: []const u8, value: Value) Value {
    const made = object.create_plain_object(rt);
    define.define_value(rt, made, name, value, 7);
    return made;
}

test "QuotaExceededError extends DOMException with a checked quota and requested" {
    //
    // A QuotaExceededError is a DOMException named QuotaExceededError with code 22, whose
    // quota and requested are null unless options give them; bad options throw node's
    // TypeError or RangeError, and the getters on another object throw ERR_INVALID_THIS.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const dom = try dom_exception.create_dom_exception(rt);
    const quota_class = try dom_exception.create_quota_exceeded_error(rt, dom);
    try testing.expectEqual(dom, try object.get_prototype_of(rt, quota_class));
    const prototype = try property(rt, quota_class, "prototype");
    try testing.expectEqual(try property(rt, dom, "prototype"), try object.get_prototype_of(rt, prototype));

    const plain = try function.construct(rt, quota_class, &.{}, quota_class);
    try testing.expect(holds(rt, try property(rt, plain, "name"), "QuotaExceededError"));
    try testing.expectEqual(@as(f64, 22), value_module.to_number_unchecked(try property(rt, plain, "code")));
    try testing.expectEqual(value_module.null_value, try property(rt, plain, "quota"));
    try testing.expectEqual(value_module.null_value, try property(rt, plain, "requested"));
    try testing.expectEqual(prototype, try object.get_prototype_of(rt, plain));

    const both = object.create_plain_object(rt);
    define.define_value(rt, both, "quota", value_module.from_number(1), 7);
    define.define_value(rt, both, "requested", string.string_from_latin1(rt, "2"), 7);
    const message = string.string_from_latin1(rt, "m");
    const full = try function.construct(rt, quota_class, &.{ message, both }, quota_class);
    try testing.expect(holds(rt, try property(rt, full, "message"), "m"));
    try testing.expectEqual(@as(f64, 1), value_module.to_number_unchecked(try property(rt, full, "quota")));
    try testing.expectEqual(@as(f64, 2), value_module.to_number_unchecked(try property(rt, full, "requested")));
    _ = try function.construct(rt, quota_class, &.{ message, value_module.null_value }, quota_class);

    const nan = try construct_thrown(rt, quota_class, &.{ message, option(rt, "quota", string.string_from_latin1(rt, "x")) });
    try testing.expect(holds(rt, try property(rt, nan, "message"), "Cannot convert options.quota to a double: the value is NaN"));
    const infinite = try construct_thrown(rt, quota_class, &.{ message, option(rt, "requested", value_module.from_number(std.math.inf(f64))) });
    try testing.expect(holds(rt, try property(rt, infinite, "message"), "Cannot convert options.requested to a double: the value is Infinity"));
    const negative = try construct_thrown(rt, quota_class, &.{ message, option(rt, "quota", value_module.from_number(-1)) });
    try testing.expect(holds(rt, try property(rt, negative, "message"), "options.quota must not be negative"));
    try testing.expect(holds(rt, try property(rt, negative, "name"), "RangeError"));
    const less = object.create_plain_object(rt);
    define.define_value(rt, less, "quota", value_module.from_number(5), 7);
    define.define_value(rt, less, "requested", value_module.from_number(4), 7);
    const smaller = try construct_thrown(rt, quota_class, &.{ message, less });
    try testing.expect(holds(rt, try property(rt, smaller, "message"), "options.requested must not be less than options.quota"));
    const primitive = try construct_thrown(rt, quota_class, &.{ message, value_module.from_number(5) });
    try testing.expect(holds(rt, try property(rt, primitive, "message"), "Cannot use 'in' operator to search for 'quota' in 5"));

    try testing.expectError(error.Thrown, function.call(rt, quota_class, value_module.undefined_value, &.{}));
    try testing.expectError(error.Thrown, property(rt, prototype, "quota"));
    try testing.expect(holds(rt, try property(rt, rt.pending_exception, "message"), "Value of \"this\" must be of QuotaExceededError"));
    const other = try function.construct(rt, dom, &.{}, dom);
    var descriptor: object.PropertyDescriptor = .{};
    try testing.expect(try object.get_own_property(rt, prototype, define.key_of(rt, "requested"), &descriptor));
    const requested_getter = descriptor.getter;
    try testing.expectError(error.Thrown, function.call(rt, requested_getter, other, &.{}));
    try testing.expect(holds(rt, try property(rt, rt.pending_exception, "code"), "ERR_INVALID_THIS"));
}
