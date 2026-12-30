//
// Tests object.zig.
//

const std = @import("std");
const object = @import("object.zig");
const object_layout = @import("object-layout.zig");
const property_table = @import("property-table.zig");
const runtime_state = @import("runtime-state.zig");
const symbol = @import("symbol.zig");
const test_runtime = @import("test-runtime.zig");
const value_array = @import("value-array.zig");
const value_module = @import("value.zig");

const testing = std.testing;
const attribute = property_table.attribute;
const field = object.descriptor_field;
const PropertyDescriptor = object.PropertyDescriptor;
const undefined_value = value_module.undefined_value;

test "key_from_bytes makes index keys and is_property_key rejects other values" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try testing.expectEqual(object.index_key(5), object.key_from_bytes(rt, "5"));
    try testing.expect(object.is_property_key(object.key_from_bytes(rt, "x")));
    try testing.expect(!object.is_property_key(value_module.from_boolean(true)));
    try testing.expect(!object.is_property_key(undefined_value));
}

test "own_property_keys leaves out the private names of private elements" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const target = object.create_plain_object(rt);
    const private_name = symbol.create_private_name(rt, test_runtime.text(rt, "#x"));
    const public_symbol = symbol.create_symbol(rt, test_runtime.text(rt, "y"));
    object.define_property_with_attributes(rt, target, private_name, test_runtime.number(1), 0);
    object.define_property_with_attributes(rt, target, public_symbol, test_runtime.number(2), 0);
    const keys = object.keys_of(try object.own_property_keys(rt, target));
    try testing.expectEqual(1, keys.len);
    try testing.expectEqual(public_symbol, keys[0]);
}

test "set_prototype_of to the same prototype succeeds even when not extensible" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const target = object.create_plain_object(rt);
    const prototype = try object.get_prototype_of(rt, target);
    _ = try object.prevent_extensions(rt, target);
    try testing.expect(try object.set_prototype_of(rt, target, prototype));
    try testing.expect(!try object.set_prototype_of(rt, target, value_module.null_value));
}

test "set_prototype_of keeps Object.prototype's prototype, which is immutable" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    try testing.expect(try object.set_prototype_of(rt, object_prototype, value_module.null_value));
    try testing.expect(!try object.set_prototype_of(rt, object_prototype, object.create_object(rt, value_module.null_value)));
    try testing.expectEqual(value_module.null_value, try object.get_prototype_of(rt, object_prototype));
}

test "String wrapper objects: own index properties, define, delete and keys" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const wrapper = try (switch (test_runtime.construct(rt, "String", &.{test_runtime.text(rt, "ab")})) {
        .value => |value| value,
        .thrown => error.Thrown,
    });
    var descriptor: PropertyDescriptor = .{};
    try testing.expect(try object.get_own_property(rt, wrapper, object.index_key(1), &descriptor));
    try testing.expect(!try object.get_own_property(rt, wrapper, object.index_key(5), &descriptor));
    // Redefining an index with its own value is compatible; another value is not.
    const same = object.data_descriptor(test_runtime.text(rt, "a"), attribute.enumerable);
    try testing.expect(try object.define_own_property(rt, wrapper, object.index_key(0), &same));
    const other: PropertyDescriptor = .{ .value = test_runtime.text(rt, "z"), .fields = field.has_value };
    try testing.expect(!try object.define_own_property(rt, wrapper, object.index_key(0), &other));
    // Past the string, an ordinary property.
    const extra = object.data_descriptor(test_runtime.number(3), attribute.default_data);
    try testing.expect(try object.define_own_property(rt, wrapper, object.index_key(9), &extra));
    try testing.expect(!try object.delete(rt, wrapper, object.index_key(0)));
    try testing.expect(try object.delete(rt, wrapper, object.index_key(9)));
    const keys = try object.own_property_keys(rt, wrapper);
    const list = object.keys_of(keys);
    try testing.expect(list.len >= 3);
    try testing.expectEqual(object.index_key(0), list[0]);
    try testing.expectEqual(object.index_key(1), list[1]);
}

test "ordinary_define_own_property refuses new keys on non-extensible objects and incompatible changes" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const target = object.create_plain_object(rt);
    const key = object.key_from_bytes(rt, "fixed");
    object.define_property_with_attributes(rt, target, key, test_runtime.number(1), 0);
    const change = object.data_descriptor(test_runtime.number(2), attribute.default_data);
    try testing.expect(!object.ordinary_define_own_property(rt, target, key, &change));
    _ = try object.prevent_extensions(rt, target);
    try testing.expect(!object.ordinary_define_own_property(rt, target, object.key_from_bytes(rt, "new"), &change));
}

test "add_property_from_descriptor adds an accessor and __apply_descriptor switches kinds" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const target = object.create_plain_object(rt);
    const getter = test_runtime.lookup(rt, "Math.random");
    const key = object.key_from_bytes(rt, "acc");
    const accessor: PropertyDescriptor = .{
        .getter = getter,
        .fields = field.has_get | field.has_set | field.has_enumerable | field.enumerable | field.has_configurable | field.configurable,
    };
    try testing.expect(try object.define_own_property(rt, target, key, &accessor));
    var got: PropertyDescriptor = .{};
    try testing.expect(try object.get_own_property(rt, target, key, &got));
    try testing.expect(object.is_accessor_descriptor(&got));
    try testing.expectEqual(getter, got.getter);
    // Accessor to data.
    const data: PropertyDescriptor = .{ .value = test_runtime.number(7), .fields = field.has_value };
    try testing.expect(try object.define_own_property(rt, target, key, &data));
    try testing.expect(try object.get_own_property(rt, target, key, &got));
    try testing.expect(object.is_data_descriptor(&got));
    try testing.expectEqual(test_runtime.number(7), got.value);
    try testing.expect(got.fields & field.enumerable != 0);
    try testing.expect(got.fields & field.writable == 0);
    // Data to accessor.
    try testing.expect(try object.define_own_property(rt, target, key, &accessor));
    try testing.expect(try object.get_own_property(rt, target, key, &got));
    try testing.expect(object.is_accessor_descriptor(&got));
    try testing.expectEqual(undefined_value, got.setter);
}

test "is_compatible_descriptor follows ValidateAndApplyPropertyDescriptor for non-configurable properties" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const one = test_runtime.number(1);
    const getter = test_runtime.lookup(rt, "Math.random");
    const data_current: PropertyDescriptor = .{ .value = one, .fields = field.has_value | field.has_writable | field.has_enumerable | field.has_configurable };
    const writable_current: PropertyDescriptor = .{ .value = one, .fields = data_current.fields | field.writable };
    const accessor_current: PropertyDescriptor = .{ .getter = getter, .fields = field.has_get | field.has_set | field.has_enumerable | field.has_configurable };
    const configurable_current: PropertyDescriptor = .{ .fields = data_current.fields | field.configurable };
    const check = object.is_compatible_descriptor;
    try testing.expect(check(rt, true, &.{ .fields = field.has_configurable | field.configurable }, &configurable_current));
    try testing.expect(!check(rt, true, &.{ .fields = field.has_configurable | field.configurable }, &data_current));
    try testing.expect(!check(rt, true, &.{ .fields = field.has_enumerable | field.enumerable }, &data_current));
    try testing.expect(check(rt, true, &.{ .fields = field.has_enumerable }, &data_current));
    try testing.expect(check(rt, true, &.{}, &data_current));
    try testing.expect(!check(rt, true, &.{ .fields = field.has_get, .getter = getter }, &data_current));
    try testing.expect(check(rt, true, &.{ .fields = field.has_get, .getter = getter }, &accessor_current));
    try testing.expect(!check(rt, true, &.{ .fields = field.has_get, .getter = undefined_value }, &accessor_current));
    try testing.expect(!check(rt, true, &.{ .fields = field.has_set, .setter = getter }, &accessor_current));
    try testing.expect(check(rt, true, &.{ .fields = field.has_set }, &accessor_current));
    try testing.expect(check(rt, true, &.{ .fields = field.has_value | field.has_writable | field.writable, .value = one }, &writable_current));
    try testing.expect(!check(rt, true, &.{ .fields = field.has_writable | field.writable }, &data_current));
    try testing.expect(check(rt, true, &.{ .fields = field.has_writable }, &data_current));
    try testing.expect(check(rt, true, &.{ .fields = field.has_value, .value = one }, &data_current));
    try testing.expect(!check(rt, true, &.{ .fields = field.has_value, .value = test_runtime.number(2) }, &data_current));
}

test "call_getter returns undefined without a getter" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    try testing.expectEqual(undefined_value, try object.call_getter(host.rt, undefined_value, undefined_value));
}

test "__set_fast writes writable data properties only" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const target = object.create_plain_object(rt);
    const writable = object.key_from_bytes(rt, "w");
    const fixed = object.key_from_bytes(rt, "f");
    object.define_property_with_attributes(rt, target, writable, test_runtime.number(1), attribute.writable);
    object.define_property_with_attributes(rt, target, fixed, test_runtime.number(1), 0);
    try testing.expect(object.__set_fast(rt, target, writable, test_runtime.number(2)));
    try testing.expectEqual(test_runtime.number(2), try object.get_property(rt, target, writable));
    try testing.expect(!object.__set_fast(rt, target, fixed, test_runtime.number(2)));
    try testing.expect(!object.__set_fast(rt, target, object.key_from_bytes(rt, "absent"), test_runtime.number(2)));
    const map = try (switch (test_runtime.construct(rt, "Map", &.{})) {
        .value => |value| value,
        .thrown => error.Thrown,
    });
    try testing.expect(!object.__set_fast(rt, map, writable, test_runtime.number(2)));
}

test "set_with_own_descriptor covers OrdinarySetWithOwnDescriptor's cases" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const key = object.key_from_bytes(rt, "k");
    const receiver = object.create_plain_object(rt);
    const value = test_runtime.number(5);
    const no_setter: PropertyDescriptor = .{ .getter = test_runtime.lookup(rt, "Math.random"), .fields = field.has_get | field.has_set };
    try testing.expect(!try object.set_with_own_descriptor(rt, key, value, receiver, &no_setter));
    const with_setter: PropertyDescriptor = .{ .setter = test_runtime.lookup(rt, "Math.max"), .fields = field.has_get | field.has_set };
    try testing.expect(try object.set_with_own_descriptor(rt, key, value, receiver, &with_setter));
    const read_only = object.data_descriptor(value, 0);
    try testing.expect(!try object.set_with_own_descriptor(rt, key, value, receiver, &read_only));
    const writable = object.data_descriptor(value, attribute.default_data);
    try testing.expect(!try object.set_with_own_descriptor(rt, key, value, test_runtime.number(1), &writable));
    // The receiver has no such property: created.
    try testing.expect(try object.set_with_own_descriptor(rt, key, value, receiver, &writable));
    try testing.expectEqual(value, try object.get_property(rt, receiver, key));
    // The receiver has a writable one: updated.
    try testing.expect(try object.set_with_own_descriptor(rt, key, test_runtime.number(6), receiver, &writable));
    try testing.expectEqual(test_runtime.number(6), try object.get_property(rt, receiver, key));
    // The receiver has a read-only one or an accessor: refused.
    const fixed = object.key_from_bytes(rt, "fixed");
    object.define_property_with_attributes(rt, receiver, fixed, value, attribute.configurable);
    try testing.expect(!try object.set_with_own_descriptor(rt, fixed, value, receiver, &writable));
    const accessor = object.key_from_bytes(rt, "accessor");
    object.define_accessor_with_attributes(rt, receiver, accessor, undefined_value, undefined_value, attribute.configurable);
    try testing.expect(!try object.set_with_own_descriptor(rt, accessor, value, receiver, &writable));
}

test "__append_table_keys_less orders index keys numerically" {
    try testing.expect(object.__append_table_keys_less({}, object.index_key(2), object.index_key(10)));
    try testing.expect(!object.__append_table_keys_less({}, object.index_key(10), object.index_key(2)));
}

test "own_property_keys lists index keys in ascending order whatever order they were added in" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const target = object.create_plain_object(rt);
    const added = [_]u32{ 7, 3, 4294967294, 0, 12, 1, 9, 100, 2, 5 };
    for (added) |index| {
        object.define_property_with_attributes(rt, target, object.index_key(index), test_runtime.number(1), 0);
    }
    const keys = object.keys_of(try object.own_property_keys(rt, target));
    const expected = [_]u32{ 0, 1, 2, 3, 5, 7, 9, 12, 100, 4294967294 };
    try testing.expectEqual(expected.len, keys.len);
    for (expected, keys) |index, key| {
        try testing.expectEqual(object.index_key(index), key);
    }
}

test "set_integrity_level fails when preventExtensions returns false" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const handler = object.create_plain_object(rt);
    object.define_builtin_property(rt, handler, object.key_from_bytes(rt, "preventExtensions"), test_runtime.lookup(rt, "Number.isNaN"));
    const proxy = try (switch (test_runtime.construct(rt, "Proxy", &.{ object.create_plain_object(rt), handler })) {
        .value => |value| value,
        .thrown => error.Thrown,
    });
    try testing.expect(!try object.set_integrity_level(rt, proxy, true));
}

test "module namespace objects dispatch to module-namespace.zig" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    // A namespace with no exports, made by hand since the test has no module records.
    const made = object.allocate_object(rt, object_layout.ModuleNamespaceObject, .module_namespace, value_module.null_value);
    made.module_index = 0;
    made.names = 0;
    made.name_count = 0;
    made.es_module_marker = 0;
    made.object.header.flags &= ~object_layout.object_flag.extensible;
    const namespace = object_layout.value_of_object(&made.object);
    const key = object.key_from_bytes(rt, "missing");
    try testing.expect(!try object.set_prototype_of(rt, namespace, object.create_plain_object(rt)));
    var descriptor: PropertyDescriptor = .{};
    try testing.expect(!try object.get_own_property(rt, namespace, key, &descriptor));
    const data = object.data_descriptor(test_runtime.number(1), attribute.default_data);
    try testing.expect(!try object.define_own_property(rt, namespace, key, &data));
    try testing.expect(!try object.set(rt, namespace, key, test_runtime.number(1), namespace));
    try testing.expect(try object.delete(rt, namespace, key));
    const keys = try object.own_property_keys(rt, namespace);
    try testing.expectEqual(@as(usize, 0), object.keys_of(keys).len);
}

test "has_property on a namespace answers from the export names without reading a binding" {
    //
    // The namespace is made by hand with one export name and a module index no module record has,
    // so reading the binding would fail the test: [[HasProperty]] of a string must not read it
    // (ECMA-262 10.4.6.7), while a symbol goes to the ordinary lookup.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const made = object.allocate_object(rt, object_layout.ModuleNamespaceObject, .module_namespace, value_module.null_value);
    made.module_index = 7;
    made.es_module_marker = 0;
    const count = object.key_from_bytes(rt, "count");
    made.names = value_array.value_array_from(rt, &.{count});
    made.name_count = 1;
    const namespace = object_layout.value_of_object(&made.object);
    const tag = runtime_state.well_known_symbol(rt, .to_string_tag);
    object.add_property(rt, namespace, tag, test_runtime.text(rt, "Module"), value_module.undefined_value, 0);
    try testing.expect(try object.has_property(rt, namespace, count));
    try testing.expect(!try object.has_property(rt, namespace, object.key_from_bytes(rt, "missing")));
    try testing.expect(try object.has_property(rt, namespace, tag));
    try testing.expect(!try object.has_property(rt, namespace, runtime_state.well_known_symbol(rt, .iterator)));
}
