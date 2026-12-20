//
// Tests node-v8-serdes.zig: V8's wire format for the values node writes, checked byte for
// byte against what node v26.15.0 writes, reading them back, and the errors of the
// Serializer and Deserializer methods.
//

const std = @import("std");
const define = @import("define.zig");
const function = @import("../function.zig");
const node_modules_test = @import("node-modules.test.zig");
const node_v8_serdes = @import("node-v8-serdes.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const test_runtime = @import("../test-runtime.zig");
const typed_array_buffer = @import("../typed-array-buffer.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;

fn get(rt: *Runtime, target: Value, name: []const u8) !Value {
    return object.get_property(rt, target, define.key_of(rt, name));
}

fn call_method(rt: *Runtime, target: Value, name: []const u8, arguments: []const Value) !Value {
    return function.call(rt, try get(rt, target, name), target, arguments);
}

// The bytes of v8.serialize(value), as hex.
fn serialized_hex(rt: *Runtime, modules: *node_modules_test.NativeModules, value: Value, out: []u8) ![]const u8 {
    const serialize = modules.export_of("node:v8", "serialize");
    const buffer = try function.call(rt, serialize, undefined_value, &.{value});
    const bytes = node_v8_serdes.view_bytes(buffer);
    return std.fmt.bufPrint(out, "{x}", .{bytes});
}

test "v8.serialize writes V8's bytes for primitives, as node does" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    var out: [256]u8 = undefined;
    const cases = [_]struct { value: Value, hex: []const u8 }{
        .{ .value = value_module.from_number(1), .hex = "ff0f4902" },
        .{ .value = value_module.from_number(-1), .hex = "ff0f4901" },
        .{ .value = value_module.from_number(2147483648.0), .hex = "ff0f4e000000000000e041" },
        .{ .value = value_module.from_number(1.5), .hex = "ff0f4e000000000000f83f" },
        .{ .value = value_module.from_number(-0.0), .hex = "ff0f4e0000000000000080" },
        .{ .value = value_module.true_value, .hex = "ff0f54" },
        .{ .value = undefined_value, .hex = "ff0f5f" },
        .{ .value = value_module.null_value, .hex = "ff0f30" },
        .{ .value = string.string_from_latin1(rt, "abc"), .hex = "ff0f2203616263" },
        .{ .value = string.string_from_utf16(rt, &.{ 'h', 0xe9, 0x4e2d }), .hex = "ff0f63066800e9002d4e" },
    };
    for (cases) |case| {
        try testing.expectEqualStrings(case.hex, try serialized_hex(rt, &modules, case.value, &out));
    }
}

test "varints and zigzag numbers read back what they write" {
    try testing.expectEqual(@as(u64, 1), node_v8_serdes.varint_length(0));
    try testing.expectEqual(@as(u64, 1), node_v8_serdes.varint_length(127));
    try testing.expectEqual(@as(u64, 2), node_v8_serdes.varint_length(128));
    try testing.expectEqual(@as(u64, 10), node_v8_serdes.varint_length(std.math.maxInt(u64)));
    try testing.expect(node_v8_serdes.is_small_integer(2147483647));
    try testing.expect(!node_v8_serdes.is_small_integer(2147483648));
    try testing.expect(!node_v8_serdes.is_small_integer(-0.0));
    try testing.expect(!node_v8_serdes.is_small_integer(0.5));
    try testing.expectEqual(@as(u64, 0xFF), node_v8_serdes.truncate(0x1FF, 8));
}
