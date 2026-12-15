//
// Tests for fundamental.zig, through the shared test runtime.
//

const std = @import("std");
const define = @import("define.zig");
const fundamental = @import("fundamental.zig");
const function = @import("../function.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const undefined_value = value_module.undefined_value;
const Value = value_module.Value;

test "Function.prototype returns undefined and %ThrowTypeError% throws" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const function_prototype = runtime_state.intrinsic(rt, .function_prototype);
    try testing.expect(object.is_callable(function_prototype));
    try test_runtime.expect_value(test_runtime.call(rt, "Function.prototype", undefined_value, &.{test_runtime.number(1)}), undefined_value);
    const thrower = runtime_state.intrinsic(rt, .throw_type_error);
    const call: define.NativeCall = .{ .callee = thrower, .this = undefined_value, .arguments = &.{}, .new_target = undefined_value };
    try test_runtime.expect_thrown(rt, test_runtime.outcome_of(rt, fundamental.throw_type_error(rt, &call)), "TypeError");
    try test_runtime.expect_value(test_runtime.outcome_of(rt, fundamental.function_prototype_call(rt, &call)), undefined_value);
    try testing.expect(!(try object.is_extensible(rt, thrower)));
    try testing.expect(fundamental.try_prevent_extensions(rt, object.create_object(rt, value_module.null_value)));
}

test "Function.prototype.caller and .arguments have their own throwing accessors and %ThrowTypeError% is frozen" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const function_prototype = runtime_state.intrinsic(rt, .function_prototype);
    const thrower = runtime_state.intrinsic(rt, .throw_type_error);
    try testing.expect(!(try object.is_extensible(rt, thrower)));
    var accessors: [4]Value = undefined;
    for ([_][]const u8{ "caller", "arguments" }, 0..) |name, index| {
        var descriptor: object.PropertyDescriptor = .{};
        try testing.expect(try object.get_own_property(rt, function_prototype, define.key_of(rt, name), &descriptor));
        accessors[index * 2] = descriptor.getter;
        accessors[index * 2 + 1] = descriptor.setter;
        try testing.expect(try object.is_extensible(rt, descriptor.getter));
    }
    for (accessors, 0..) |accessor, index| {
        try testing.expect(accessor != thrower);
        for (accessors[index + 1 ..]) |other| try testing.expect(accessor != other);
    }
    try test_runtime.expect_thrown(rt, test_runtime.call_getter(rt, "Function.prototype.caller", function_prototype), "TypeError");
    try test_runtime.expect_thrown(rt, test_runtime.outcome_of(rt, function.call(rt, accessors[3], function_prototype, &.{undefined_value})), "TypeError");
}
