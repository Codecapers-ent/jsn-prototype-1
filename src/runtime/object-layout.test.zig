//
// Tests object-layout.zig.
//

const std = @import("std");
const object = @import("object.zig");
const object_layout = @import("object-layout.zig");
const property_table = @import("property-table.zig");
const test_runtime = @import("test-runtime.zig");
const value_array = @import("value-array.zig");
const value_module = @import("value.zig");

const testing = std.testing;

test "property_table_word_count counts the header and every entry" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const table = property_table.allocate_table(host.rt, 6);
    try testing.expectEqual(object_layout.property_table_header_words + 6 * object_layout.property_entry_words, object_layout.property_table_word_count(table));
}

test "value_array_capacity reads a value array's capacity" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const cell = value_array.allocate_value_array(host.rt, 7);
    try testing.expectEqual(value_array.capacity_of(cell), object_layout.value_array_capacity(cell));
}

test "object_of, class_of, is_class, layout_of and value_of_object" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const plain = object.create_plain_object(host.rt);
    const cell = object_layout.object_of(plain);
    try testing.expectEqual(plain, object_layout.value_of_object(cell));
    try testing.expectEqual(object_layout.ObjectClass.ordinary, object_layout.class_of(plain));
    try testing.expect(object_layout.is_class(plain, .ordinary));
    try testing.expect(!object_layout.is_class(plain, .array));
    try testing.expect(!object_layout.is_class(value_module.from_number(1), .ordinary));
    const layout = object_layout.layout_of(object_layout.Object, plain);
    try testing.expectEqual(@intFromPtr(cell), @intFromPtr(layout));
}

test "finalize_object leaves an ordinary object alone and frees a generator's coroutine slot" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const plain = object.create_plain_object(host.rt);
    object_layout.finalize_object(host.rt, @intFromPtr(object_layout.object_of(plain)));
    const generator = object.allocate_object(host.rt, object_layout.CoroutineObject, .generator, value_module.null_value);
    object_layout.finalize_object(host.rt, @intFromPtr(generator));
    try testing.expectEqual(@as(u64, 0), generator.coroutine);
}

test "a collection traces objects, including a generator with no coroutine" {
    var platform: @import("platform.zig").Platform = undefined;
    @import("platform.zig").init_platform(&platform, .linux, &[1]u64{0});
    const realm = @import("realm.zig");
    const rt = realm.create_runtime(&platform, @frameAddress());
    defer _ = realm.destroy_runtime(rt);
    const global = @import("runtime-state.zig").intrinsic(rt, .global_object);
    const generator = object.allocate_object(rt, object_layout.CoroutineObject, .generator, value_module.null_value);
    const value = object_layout.value_of_object(@ptrCast(generator));
    object.add_property(rt, global, object.key_from_bytes(rt, "__layout_test_generator"), value, value_module.undefined_value, 0);
    // An unreachable generator is finalized.
    _ = object.allocate_object(rt, object_layout.CoroutineObject, .generator, value_module.null_value);
    @import("gc.zig").collect_garbage(rt);
    try testing.expectEqual(object_layout.ObjectClass.generator, object_layout.class_of(value));
}
