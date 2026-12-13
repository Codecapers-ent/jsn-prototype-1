//
// Tests inspect.zig.
//

const std = @import("std");
const inspect = @import("inspect.zig");
const object = @import("object.zig");
const runtime_state = @import("runtime-state.zig");
const test_runtime = @import("test-runtime.zig");
const typed_array_buffer = @import("typed-array-buffer.zig");
const value_module = @import("value.zig");

const testing = std.testing;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const number = test_runtime.number;

//
// Constructs the built-in at `path`; a throw fails the test.
//
fn make(rt: *Runtime, path: []const u8, arguments: []const Value) !Value {
    return switch (test_runtime.construct(rt, path, arguments)) {
        .value => |value| value,
        .thrown => error.TestUnexpectedResult,
    };
}

//
// Inspects a value and compares the text with the expected text.
//
fn expect_inspect(rt: *Runtime, value: Value, expected: []const u8) !void {
    var text: inspect.Text = .empty;
    defer text.deinit(runtime_state.system_allocator(rt));
    try inspect.inspect(rt, &text, value);
    try testing.expectEqualStrings(expected, text.items);
}

test "typed arrays inspect as sized lists" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try expect_inspect(rt, try make(rt, "Int16Array", &.{number(0)}), "Int16Array(0) []");
    const bytes = try make(rt, "Uint8Array", &.{number(3)});
    _ = try object.set(rt, bytes, object.key_from_number(rt, 1), number(2), bytes);
    try expect_inspect(rt, bytes, "Uint8Array(3) [ 0, 2, 0 ]");
    const floats = try make(rt, "Float64Array", &.{number(1)});
    _ = try object.set(rt, floats, object.key_from_number(rt, 0), number(-0.0), floats);
    try expect_inspect(rt, floats, "Float64Array(1) [ -0 ]");
    try expect_inspect(rt, try make(rt, "BigInt64Array", &.{number(1)}), "BigInt64Array(1) [ 0n ]");
    try expect_inspect(rt, try make(rt, "Uint8Array", &.{number(7)}), "Uint8Array(7) [\n  0, 0, 0, 0,\n  0, 0, 0\n]");
    var text: inspect.Text = .empty;
    defer text.deinit(runtime_state.system_allocator(rt));
    try inspect.inspect(rt, &text, try make(rt, "Uint8Array", &.{number(101)}));
    try testing.expect(std.mem.endsWith(u8, text.items, "... 1 more item\n]"));
}

test "array buffers and data views inspect their contents" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const buffer = try make(rt, "ArrayBuffer", &.{number(2)});
    typed_array_buffer.bytes_of(typed_array_buffer.buffer_of(buffer))[0] = 0xab;
    try expect_inspect(rt, buffer, "ArrayBuffer { [Uint8Contents]: <ab 00>, [byteLength]: 2 }");
    try expect_inspect(rt, try make(rt, "SharedArrayBuffer", &.{number(1)}), "SharedArrayBuffer { [Uint8Contents]: <00>, [byteLength]: 1 }");
    try expect_inspect(rt, try make(rt, "DataView", &.{ buffer, number(1) }), "DataView {\n  [byteLength]: 1,\n  [byteOffset]: 1,\n  [buffer]: ArrayBuffer { [Uint8Contents]: <ab 00>, [byteLength]: 2 }\n}");
    var text: inspect.Text = .empty;
    defer text.deinit(runtime_state.system_allocator(rt));
    try inspect.inspect(rt, &text, try make(rt, "ArrayBuffer", &.{number(102)}));
    try testing.expect(std.mem.endsWith(u8, text.items, "00 ... 2 more bytes>,\n  [byteLength]: 102\n}"));
    text.clearRetainingCapacity();
    try inspect.inspect(rt, &text, try make(rt, "ArrayBuffer", &.{number(101)}));
    try testing.expect(std.mem.endsWith(u8, text.items, "00 ... 1 more byte>,\n  [byteLength]: 101\n}"));
    typed_array_buffer.detach(typed_array_buffer.buffer_of(buffer));
    try expect_inspect(rt, buffer, "ArrayBuffer { (detached), [byteLength]: 0 }");
}
