//
// Tests arguments-object.zig on mapped arguments objects that jsn_arguments_create_mapped makes
// over a hand-made environment: an index reads and writes its parameter, defining it as a value
// writes the parameter, an accessor, a non-writable definition or a delete ends the mapping, and
// an index past the parameters, or an unmapped arguments object, behaves as an ordinary object.
//

const std = @import("std");
const exports = @import("exports.zig");
const elements = @import("exports-elements.zig");
const object = @import("object.zig");
const runtime_state = @import("runtime-state.zig");
const test_runtime = @import("test-runtime.zig");
const value_module = @import("value.zig");

const testing = std.testing;
const Value = value_module.Value;

//
// Returns the number `x` as a Value.
//
fn n(x: f64) Value {
    return value_module.from_number(x);
}

//
// Makes a mapped arguments object of a function with parameters in environment slots 1 and 0,
// called with three arguments, and returns it with the environment's slots.
//
fn make_mapped(rt: *runtime_state.Runtime, slots: *[*]Value) Value {
    const environment = exports.environment_create(rt, 0, 2);
    const words: [*]Value = @ptrFromInt(environment);
    slots.* = words + 2;
    const values = [_]Value{ n(10), n(20), n(30) };
    const map = [_]u8{ 2, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0 };
    const callee = object.create_object(rt, value_module.null_value);
    const arguments = elements.jsn_arguments_create_mapped(rt, 3, @intFromPtr(&values), callee, environment, @intFromPtr(&map));
    slots.*[1] = n(10);
    slots.*[0] = n(20);
    return arguments;
}

test "a mapped arguments object reads and writes its parameters" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    var slots: [*]Value = undefined;
    const arguments = make_mapped(rt, &slots);
    try testing.expectEqual(n(10), try object.get(rt, arguments, object.index_key(0), arguments));
    slots[1] = n(11);
    try testing.expectEqual(n(11), try object.get(rt, arguments, object.index_key(0), arguments));
    try testing.expect(try object.set(rt, arguments, object.index_key(1), n(21), arguments));
    try testing.expectEqual(n(21), slots[0]);
    // The third argument has no parameter, so it is an ordinary property.
    try testing.expect(try object.set(rt, arguments, object.index_key(2), n(31), arguments));
    try testing.expectEqual(n(31), try object.get(rt, arguments, object.index_key(2), arguments));
}

test "a definition, an accessor or a delete ends the mapping as ECMA-262 says" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    var slots: [*]Value = undefined;
    const arguments = make_mapped(rt, &slots);

    // A value is written to the parameter; making it non-writable keeps the value and unmaps it.
    const value: object.PropertyDescriptor = .{ .value = n(12), .fields = object.descriptor_field.has_value };
    try testing.expect(try object.define_own_property(rt, arguments, object.index_key(0), &value));
    try testing.expectEqual(n(12), slots[1]);
    const frozen: object.PropertyDescriptor = .{ .fields = object.descriptor_field.has_writable };
    try testing.expect(try object.define_own_property(rt, arguments, object.index_key(0), &frozen));
    slots[1] = n(13);
    try testing.expectEqual(n(12), try object.get(rt, arguments, object.index_key(0), arguments));

    // A delete unmaps index 1, and a new value no longer reaches the parameter.
    try testing.expect(try object.delete(rt, arguments, object.index_key(1)));
    try testing.expect(try object.set(rt, arguments, object.index_key(1), n(22), arguments));
    try testing.expectEqual(n(20), slots[0]);

    // An unmapped arguments object is ordinary.
    const values = [_]Value{n(1)};
    const unmapped = elements.jsn_arguments_create(rt, 1, @intFromPtr(&values), value_module.undefined_value);
    try testing.expect(try object.delete(rt, unmapped, object.index_key(0)));
    try testing.expectEqual(value_module.undefined_value, try object.get(rt, unmapped, object.index_key(0), unmapped));
}

test "an accessor definition ends the mapping" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    var slots: [*]Value = undefined;
    const arguments = make_mapped(rt, &slots);
    const accessor: object.PropertyDescriptor = .{
        .getter = value_module.undefined_value,
        .fields = object.descriptor_field.has_get,
    };
    try testing.expect(try object.define_own_property(rt, arguments, object.index_key(0), &accessor));
    slots[1] = n(14);
    try testing.expectEqual(value_module.undefined_value, try object.get(rt, arguments, object.index_key(0), arguments));
}
