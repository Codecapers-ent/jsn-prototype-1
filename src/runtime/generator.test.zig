//
// Tests generator.zig: a generator or async generator whose parameters are not simple binds them
// at its call, on its coroutine up to jsn_generator_start, so an error there is thrown by the call
// and the `prototype` is read after them, and a throw() or return() before the first next()
// completes it without running the rest. Each "compiled" body here is a Zig function with the
// compiled-function signature, called through a FunctionInfo record of the generator's kind.
//

const std = @import("std");
const errors = @import("errors.zig");
const function = @import("function.zig");
const function_info = @import("function-info.zig");
const generator = @import("generator.zig");
const object = @import("object.zig");
const object_layout = @import("object-layout.zig");
const promise = @import("promise.zig");
const runtime_state = @import("runtime-state.zig");
const test_runtime = @import("test-runtime.zig");
const value_module = @import("value.zig");

const testing = std.testing;
const CoroutineObject = object_layout.CoroutineObject;
const FunctionInfo = function_info.FunctionInfo;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const generator_state = object_layout.generator_state;
const transfer_kind = object_layout.transfer_kind;
const undefined_value = value_module.undefined_value;

//
// What the bodies below did, in order: 'p' for the parameters, 'b' for the rest of the body.
//
var steps: [8]u8 = undefined;
var step_count: usize = 0;

fn step(tag: u8) void {
    steps[step_count] = tag;
    step_count += 1;
}

fn steps_taken() []const u8 {
    return steps[0..step_count];
}

//
// A prototype the parameters of replacing_body put on the generator function, to show that the
// call reads `prototype` after them.
//
var replacement_prototype: Value = undefined_value;

//
// Binds its "parameters", suspends at jsn_generator_start, then runs the rest and returns 7.
//
fn starting_body(rt: *Runtime, callee: Value, this: Value, argument_count: u64, arguments: [*]const Value, new_target: Value) callconv(.c) Value {
    _ = .{ callee, this, argument_count, arguments, new_target };
    step('p');
    generator.generator_start(rt);
    step('b');
    return value_module.from_number(7);
}

//
// Throws a TypeError while it binds its "parameters".
//
fn throwing_body(rt: *Runtime, callee: Value, this: Value, argument_count: u64, arguments: [*]const Value, new_target: Value) callconv(.c) Value {
    _ = .{ callee, this, argument_count, arguments, new_target };
    step('p');
    return runtime_state.result_of(errors.throw_type_error(rt, "a default threw"));
}

//
// Replaces its function's `prototype` while it binds its "parameters", then suspends.
//
fn replacing_body(rt: *Runtime, callee: Value, this: Value, argument_count: u64, arguments: [*]const Value, new_target: Value) callconv(.c) Value {
    _ = .{ this, argument_count, arguments, new_target };
    step('p');
    replacement_prototype = object.create_plain_object(rt);
    object.set_property(rt, callee, runtime_state.name_value(rt, .prototype), replacement_prototype) catch unreachable;
    generator.generator_start(rt);
    step('b');
    return undefined_value;
}

//
// The FunctionInfo records of the functions above; flags 0 means the parameter list is not
// simple, so the call binds the parameters.
//
var starting_info: FunctionInfo = undefined;
var throwing_info: FunctionInfo = undefined;
var replacing_info: FunctionInfo = undefined;

fn make_function(rt: *Runtime, info: *FunctionInfo, code: function_info.CompiledFunction, kind: function_info.FunctionKind, flags: u32) Value {
    info.* = std.mem.zeroes(FunctionInfo);
    info.code_address = @intFromPtr(code);
    info.kind = @intFromEnum(kind);
    info.flags = flags;
    step_count = 0;
    return function.create_function(rt, info, 0, undefined_value);
}

fn layout_of(generator_value: Value) *CoroutineObject {
    return object_layout.layout_of(CoroutineObject, generator_value);
}

test "a generator whose parameters are not simple binds them at its call and runs the rest at next()" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const callee = make_function(rt, &starting_info, &starting_body, .generator, 0);
    try testing.expect(generator.binds_parameters_at_call(callee));
    const made = try function.call(rt, callee, undefined_value, &.{});
    try testing.expectEqualStrings("p", steps_taken());
    try testing.expectEqual(generator_state.suspended_start, layout_of(made).state);
    try testing.expect(layout_of(made).coroutine != 0);
    try testing.expectEqual(try object.get_named(rt, callee, .prototype), object_layout.object_of(made).prototype);
    const result = try generator.generator_resume(rt, made, transfer_kind.normal, undefined_value, "next");
    try testing.expectEqualStrings("pb", steps_taken());
    try testing.expectEqual(value_module.from_number(7), try object.get_named(rt, result, .value));
    try testing.expectEqual(value_module.true_value, try object.get_named(rt, result, .done));
    try testing.expectEqual(@as(u64, 0), layout_of(made).coroutine);
}

test "a parameter that throws makes the call of a generator or async generator throw" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    for ([_]function_info.FunctionKind{ .generator, .async_generator, .generator_method, .async_generator_method }) |kind| {
        const callee = make_function(rt, &throwing_info, &throwing_body, kind, 0);
        try testing.expectError(error.Thrown, function.call(rt, callee, undefined_value, &.{}));
        try testing.expectEqualStrings("p", steps_taken());
        const thrown = promise.take_exception(rt);
        try testing.expect(object_layout.is_class(thrown, .@"error"));
        try testing.expect(rt.free_coroutine_stacks != 0);
    }
}

test "a generator's call reads its prototype after the parameters" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const callee = make_function(rt, &replacing_info, &replacing_body, .generator, 0);
    const made = try function.call(rt, callee, undefined_value, &.{});
    try testing.expectEqual(replacement_prototype, object_layout.object_of(made).prototype);
}

test "throw() and return() before the first next() complete a started generator without running it" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const callee = make_function(rt, &starting_info, &starting_body, .generator, 0);
    const returned = try function.call(rt, callee, undefined_value, &.{});
    const result = try generator.generator_resume(rt, returned, transfer_kind.@"return", value_module.from_number(3), "return");
    try testing.expectEqual(value_module.from_number(3), try object.get_named(rt, result, .value));
    try testing.expectEqual(generator_state.completed, layout_of(returned).state);
    try testing.expectEqual(@as(u64, 0), layout_of(returned).coroutine);
    const thrown = try function.call(rt, callee, undefined_value, &.{});
    try testing.expectError(error.Thrown, generator.generator_resume(rt, thrown, transfer_kind.throw, value_module.from_number(4), "throw"));
    try testing.expectEqual(value_module.from_number(4), promise.take_exception(rt));
    try testing.expectEqual(@as(u64, 0), layout_of(thrown).coroutine);
    try testing.expectEqualStrings("pp", steps_taken());
}

test "return() before the first next() completes a started async generator without running it" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const callee = make_function(rt, &starting_info, &starting_body, .async_generator, 0);
    const made = try function.call(rt, callee, undefined_value, &.{});
    try testing.expect(layout_of(made).coroutine != 0);
    const result = generator.async_generator_enqueue(rt, made, transfer_kind.@"return", value_module.from_number(5));
    try testing.expect(promise.is_promise(result));
    try testing.expectEqual(@as(u64, 0), layout_of(made).coroutine);
    try testing.expectEqualStrings("p", steps_taken());
}

test "a generator with a simple parameter list starts nothing at its call" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const callee = make_function(rt, &starting_info, &starting_body, .generator, function_info.flag_simple_parameters);
    try testing.expect(!generator.binds_parameters_at_call(callee));
    const made = try function.call(rt, callee, undefined_value, &.{});
    try testing.expectEqualStrings("", steps_taken());
    try testing.expectEqual(@as(u64, 0), layout_of(made).coroutine);
}
