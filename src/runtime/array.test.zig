//
// Tests array.zig.
//

const std = @import("std");
const array = @import("array.zig");
const object = @import("object.zig");
const property_table = @import("property-table.zig");
const runtime_state = @import("runtime-state.zig");
const test_runtime = @import("test-runtime.zig");
const value_module = @import("value.zig");

const testing = std.testing;
const attribute = property_table.attribute;
const field = object.descriptor_field;
const PropertyDescriptor = object.PropertyDescriptor;
const number = test_runtime.number;

fn three(rt: *runtime_state.Runtime) Value {
    return array.create_array_from(rt, &.{ number(1), number(2), number(3) });
}

const Value = value_module.Value;

test "append and keys on a sparse array" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const list = three(rt);
    array.move_elements_to_table(rt, list);
    try testing.expect(!array.is_dense(list));
    array.append(rt, list, number(4));
    try testing.expectEqual(@as(u64, 4), array.length_of(list));
    try testing.expectEqual(number(4), try object.get_property(rt, list, object.index_key(3)));
    const keys = try object.own_property_keys(rt, list);
    try testing.expectEqual(object.index_key(0), object.keys_of(keys)[0]);
    try testing.expectEqual(object.index_key(3), object.keys_of(keys)[3]);
    // Truncating a sparse array deletes from the end.
    const shorter = object.data_descriptor(number(1), 0);
    var length_descriptor: PropertyDescriptor = .{ .value = shorter.value, .fields = field.has_value };
    try testing.expect(try array.set_length(rt, list, &length_descriptor));
    try testing.expectEqual(@as(u64, 1), array.length_of(list));
    try testing.expect(!try object.has_property(rt, list, object.index_key(2)));
    // A non-configurable element stops the truncation just past it.
    const fixed = object.data_descriptor(number(9), attribute.enumerable);
    try testing.expect(try object.define_own_property(rt, list, object.index_key(5), &fixed));
    length_descriptor.value = number(0);
    try testing.expect(!try array.set_length(rt, list, &length_descriptor));
    try testing.expectEqual(@as(u64, 6), array.length_of(list));
    // An empty sparse array with no table truncates too.
    const empty = array.create_array(rt, 0);
    array.move_elements_to_table(rt, empty);
    try testing.expect(array.truncate(rt, empty, 0));
}

test "set_element_fast fills holes and refuses gaps, non-extensible, read-only length and prototype indexes" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const list = three(rt);
    try testing.expect(array.set_element_fast(rt, list, object.index_key(1), number(7)));
    try testing.expect(!array.set_element_fast(rt, list, object.index_key(10), number(7)));
    try testing.expect(!array.set_element_fast(rt, list, object.key_from_bytes(rt, "x"), number(7)));
    // A hole is filled in place, as OrdinarySet defines the element, when no prototype has the
    // index and the array is extensible.
    _ = try object.delete(rt, list, object.index_key(0));
    try testing.expect(array.set_element_fast(rt, list, object.index_key(0), number(7)));
    try testing.expectEqual(number(7), try object.get(rt, list, object.index_key(0), list));
    // An index on Object.prototype.
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    object.add_property(rt, object_prototype, object.index_key(3), number(0), value_module.undefined_value, attribute.default_data);
    try testing.expect(!array.set_element_fast(rt, list, object.index_key(3), number(7)));
    // A hole whose index Object.prototype has goes the slow way, which finds that property.
    _ = try object.delete(rt, list, object.index_key(2));
    object.add_property(rt, object_prototype, object.index_key(2), number(0), value_module.undefined_value, attribute.default_data);
    try testing.expect(!array.set_element_fast(rt, list, object.index_key(2), number(7)));
    _ = try object.delete(rt, object_prototype, object.index_key(2));
    _ = try object.delete(rt, object_prototype, object.index_key(3));
    try testing.expect(array.set_element_fast(rt, list, object.index_key(3), number(7)));
    // An index on Array.prototype, an array itself.
    const array_prototype = runtime_state.intrinsic(rt, .array_prototype);
    const probe = three(rt);
    // A dense element there is a writable data property, so the set may still append.
    try object.create_data_property_or_throw(rt, array_prototype, object.index_key(3), number(0));
    try testing.expect(array.set_element_fast(rt, probe, object.index_key(3), number(7)));
    // One in its property table stops the fast path.
    object.add_property(rt, array_prototype, object.index_key(4), number(0), value_module.undefined_value, attribute.enumerable);
    try testing.expect(!array.set_element_fast(rt, probe, object.index_key(4), number(7)));
    // A read-only length.
    const read_only: PropertyDescriptor = .{ .fields = field.has_writable };
    try testing.expect(try array.set_length(rt, list, &read_only));
    try testing.expect(!array.set_element_fast(rt, list, object.index_key(4), number(7)));
    const longer: PropertyDescriptor = .{ .value = number(9), .fields = field.has_value };
    try testing.expect(!try array.set_length(rt, list, &longer));
    const writable_again: PropertyDescriptor = .{ .fields = field.has_writable | field.writable };
    try testing.expect(!try array.set_length(rt, list, &writable_again));
    // Not extensible.
    const other = three(rt);
    _ = try object.delete(rt, other, object.index_key(1));
    _ = try object.prevent_extensions(rt, other);
    try testing.expect(!array.set_element_fast(rt, other, object.index_key(3), number(7)));
    try testing.expect(!array.set_element_fast(rt, other, object.index_key(1), number(7)));
    // Another prototype.
    const orphan = three(rt);
    _ = try object.set_prototype_of(rt, orphan, value_module.null_value);
    try testing.expect(!array.set_element_fast(rt, orphan, object.index_key(3), number(7)));
    // Array.prototype whose own prototype changed.
    try testing.expect(array.__is_index_on_prototypes(rt, runtime_state.intrinsic(rt, .array_prototype), object.index_key(3)) == false);
}

test "dense element definitions: accessors, partial descriptors, non-extensible and far indexes" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const list = three(rt);
    const accessor: PropertyDescriptor = .{ .getter = test_runtime.lookup(rt, "Math.random"), .fields = field.has_get | field.has_configurable | field.configurable | field.has_enumerable | field.enumerable };
    try testing.expect(!array.__define_dense_element(rt, list, 0, &accessor));
    // A value-only change of an existing element stays dense.
    const value_only: PropertyDescriptor = .{ .value = number(5), .fields = field.has_value };
    try testing.expect(array.__define_dense_element(rt, list, 0, &value_only));
    try testing.expectEqual(number(5), try object.get_property(rt, list, object.index_key(0)));
    // A new element needs every attribute.
    try testing.expect(!array.__define_dense_element(rt, list, 3, &value_only));
    const full = object.data_descriptor(number(6), attribute.default_data);
    try testing.expect(!array.__define_dense_element(rt, list, 100000, &full));
    _ = try object.prevent_extensions(rt, list);
    try testing.expect(!array.__define_dense_element(rt, list, 3, &full));
    // Defining an element on a non-extensible sparse array fails.
    try testing.expect(!try object.define_own_property(rt, list, object.index_key(100000), &full));
}

test "set_length rejects an incompatible descriptor and invalid lengths, and grows far by going sparse" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const list = three(rt);
    const configurable: PropertyDescriptor = .{ .fields = field.has_configurable | field.configurable };
    try testing.expect(!try array.set_length(rt, list, &configurable));
    const bad: PropertyDescriptor = .{ .value = number(1.5), .fields = field.has_value };
    try testing.expectError(error.Thrown, array.set_length(rt, list, &bad));
    rt.pending_exception = value_module.undefined_value;
    try testing.expect(array.truncate(rt, list, 1_000_000));
    try testing.expect(!array.is_dense(list));
    try testing.expectEqual(@as(u64, 1_000_000), array.length_of(list));
    try testing.expectEqual(@as(?bool, false), array.delete_element(rt, list, runtime_state.name_value(rt, .length)));
}

test "__is_index_on_prototypes is true when Array.prototype's prototype changed" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const array_prototype = runtime_state.intrinsic(rt, .array_prototype);
    _ = try object.set_prototype_of(rt, array_prototype, value_module.null_value);
    try testing.expect(array.__is_index_on_prototypes(rt, array_prototype, object.index_key(0)));
}

test "a length up to dense_length_max keeps an array's elements in place, and a longer one moves them" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const near = array.create_array(rt, 0);
    try testing.expect(array.truncate(rt, near, 10000));
    try testing.expect(array.is_dense(near));
    try testing.expect(array.set_element_fast(rt, near, object.index_key(9999), number(1)));
    try testing.expect(!try object.has_property(rt, near, object.index_key(5)));
    const far = array.create_array(rt, 0);
    try testing.expect(array.truncate(rt, far, array.dense_length_max + 1));
    try testing.expect(!array.is_dense(far));
}

test "an internal array has no prototype and holds what is appended" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const list = array.create_internal_array(rt);
    try testing.expectEqual(value_module.null_value, try object.get_prototype_of(rt, list));
    try testing.expect(array.is_dense(list));
    try testing.expectEqual(@as(u64, 0), array.length_of(list));
    array.append(rt, list, number(7));
    array.append(rt, list, number(8));
    try testing.expectEqual(@as(u64, 2), array.length_of(list));
    try testing.expectEqual(number(8), try object.get_property(rt, list, object.index_key(1)));
    // Nothing is inherited: Array.prototype's methods are not there.
    try testing.expectEqual(value_module.undefined_value, try object.get_property(rt, list, object.key_from_bytes(rt, "push")));
    try testing.expect(array.truncate(rt, list, 0));
    try testing.expectEqual(@as(u64, 0), array.length_of(list));
}
