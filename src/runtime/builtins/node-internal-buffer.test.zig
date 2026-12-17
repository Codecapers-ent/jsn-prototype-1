//
// Tests node-internal-buffer.zig: FastBuffer, addBufferPrototypeMethods with the
// numeric read and write methods, the string writes, the untransferable marks and
// the unsafe buffer makers, against a full runtime with the real primordials,
// buffer-binding, errors and util/types modules as its dependencies.
//

const std = @import("std");
const binding = @import("node-buffer-binding.zig");
const define = @import("define.zig");
const function = @import("../function.zig");
const internal = @import("node-internal-buffer.zig");
const node_errors = @import("node-errors.zig");
const node_primordials = @import("node-primordials.zig");
const node_shared = @import("node-shared.zig");
const node_util_types = @import("node-util-types.zig");
const object = @import("../object.zig");
const operators = @import("../operators.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;

//
// Returns property `name` of `target`, failing the test when reading it throws.
//
pub fn property(rt: *Runtime, target: Value, name: []const u8) !Value {
    return node_shared.property(rt, target, name);
}

//
// Returns the text of a Latin-1 string value, failing the test when it is not one.
//
pub fn text_of(rt: *Runtime, value: Value) ![]const u8 {
    try testing.expect(value_module.is_string(value));
    const units = string.units_of(rt, value);
    try testing.expect(units.latin1 != null);
    return units.latin1.?;
}

//
// Returns a number value for `given`.
//
pub fn number(given: f64) Value {
    return value_module.from_number(given);
}

//
// Returns a string value for `given`.
//
pub fn text(rt: *Runtime, given: []const u8) Value {
    return node_shared.text_value(rt, given);
}

//
// Calls method `name` of `target` with `arguments` and `target` as this.
//
pub fn call_method(
    rt: *Runtime,
    target: Value,
    name: []const u8,
    arguments: []const Value,
) !Value {
    const callee = try property(rt, target, name);
    return function.call(rt, callee, target, arguments);
}

//
// Calls the function the state holds under `name` with `arguments`.
//
pub fn call_state(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    arguments: []const Value,
) !Value {
    const callee = try property(rt, state, name);
    return function.call(rt, callee, undefined_value, arguments);
}

//
// Joins string values into one string value for the atob and btoa test functions.
//
pub fn join_text(rt: *Runtime, parts: []const Value) runtime_state.Thrown!Value {
    var joined = node_shared.text_value(rt, "");
    for (parts) |part| {
        joined = try operators.add(rt, joined, part);
    }
    return joined;
}

//
// atob given to the binding module in tests: returns its argument unchanged.
//
pub fn test_atob(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = rt;
    return define.argument(call, 0);
}

//
// btoa given to the binding module in tests: returns its argument unchanged.
//
pub fn test_btoa(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = rt;
    return define.argument(call, 0);
}

//
// Creates the internal-buffer module state with its real dependencies and returns
// the state holding its exports.
//
pub fn make_internal(rt: *Runtime) !Value {
    const binding_state = node_shared.make_state(rt);
    const errors = try node_errors.create_errors(rt);
    const errors_object = object.create_object(rt, value_module.null_value);
    const unknown = try property(rt, errors, "ERR_UNKNOWN_ENCODING");
    node_shared.define_data(rt, errors_object, "ERR_UNKNOWN_ENCODING", unknown, 7);
    node_shared.state_set(rt, binding_state, "errors", errors_object);
    const encoding = object.create_object(rt, value_module.null_value);
    const atob = define.create_function(rt, test_atob, text(rt, "atob"), 1);
    const btoa = define.create_function(rt, test_btoa, text(rt, "btoa"), 1);
    node_shared.define_data(rt, encoding, "atob", atob, 7);
    node_shared.define_data(rt, encoding, "btoa", btoa, 7);
    node_shared.state_set(rt, binding_state, "encoding", encoding);
    try binding.create_buffer_binding(rt, binding_state);
    const state = node_shared.make_state(rt);
    const primordials = try node_primordials.__make_primordials(rt);
    node_shared.state_set(rt, state, "primordials", primordials);
    node_shared.state_set(rt, state, "bufferBinding", binding_state);
    node_shared.state_set(rt, state, "errors", errors);
    const util_types = try node_util_types.create_util_types(rt);
    node_shared.state_set(rt, state, "utilTypes", util_types);
    try internal.create_internal_buffer(rt, state);
    const fast_buffer = try property(rt, state, "FastBuffer");
    const prototype = try property(rt, fast_buffer, "prototype");
    _ = try call_state(rt, state, "addBufferPrototypeMethods", &.{prototype});
    return state;
}

//
// Returns a FastBuffer holding `bytes`, with the prototype methods added.
//
pub fn make_buffer(rt: *Runtime, state: Value, bytes: []const u8) !Value {
    const fast_buffer = try property(rt, state, "FastBuffer");
    const length = number(@floatFromInt(bytes.len));
    const made = try function.construct(rt, fast_buffer, &.{length}, fast_buffer);
    for (bytes, 0..) |byte, index| {
        const key = object.index_key(@intCast(index));
        try object.set_property(rt, made, key, number(@floatFromInt(byte)));
    }
    return made;
}

//
// Checks a buffer holds exactly `expected`.
//
pub fn expect_bytes(rt: *Runtime, value: Value, expected: []const u8) !void {
    const length = try property(rt, value, "length");
    const expected_length: f64 = @floatFromInt(expected.len);
    try testing.expectEqual(expected_length, value_module.to_number_unchecked(length));
    for (expected, 0..) |byte, index| {
        const item = try object.get_property(rt, value, object.index_key(@intCast(index)));
        const expected_byte: f64 = @floatFromInt(byte);
        try testing.expectEqual(expected_byte, value_module.to_number_unchecked(item));
    }
}

//
// Checks a value is the number `expected`.
//
pub fn expect_number(value: Value, expected: f64) !void {
    try testing.expect(value_module.is_number(value));
    try testing.expectEqual(expected, value_module.to_number_unchecked(value));
}

//
// Checks a value is the string `expected`.
//
pub fn expect_text(rt: *Runtime, value: Value, expected: []const u8) !void {
    try testing.expectEqualStrings(expected, try text_of(rt, value));
}

//
// Goal: FastBuffer is a Uint8Array subclass named FastBuffer with length 0, whose
// prototype chain runs through Uint8Array, and calling it without new throws.
// Method: create the module and read the constructor, its prototype and an instance.
//
test "FastBuffer form and construction" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_internal(rt);
    const fast_buffer = try property(rt, state, "FastBuffer");
    try expect_text(rt, try property(rt, fast_buffer, "name"), "FastBuffer");
    try expect_number(try property(rt, fast_buffer, "length"), 0);
    const uint8_array = try node_shared.read_global(rt, "Uint8Array");
    try testing.expectEqual(uint8_array, try object.get_prototype_of(rt, fast_buffer));
    const prototype = try property(rt, fast_buffer, "prototype");
    const uint8_prototype = try property(rt, uint8_array, "prototype");
    try testing.expectEqual(uint8_prototype, try object.get_prototype_of(rt, prototype));
    const made = try make_buffer(rt, state, &.{ 1, 2, 3 });
    try expect_bytes(rt, made, &.{ 1, 2, 3 });
    try testing.expectEqual(prototype, try object.get_prototype_of(rt, made));
    try testing.expectError(
        error.Thrown,
        function.call(rt, fast_buffer, undefined_value, &.{number(3)}),
    );
    rt.pending_exception = undefined_value;
}

//
// Goal: addBufferPrototypeMethods adds the read and write methods enumerable, with
// aliases the same function and wrappers unnamed, fresh on each call.
// Method: add the methods to two plain objects and compare the functions.
//
test "addBufferPrototypeMethods aliases, names and fresh wrappers" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_internal(rt);
    const first = object.create_plain_object(rt);
    _ = try call_state(rt, state, "addBufferPrototypeMethods", &.{first});
    const second = object.create_plain_object(rt);
    _ = try call_state(rt, state, "addBufferPrototypeMethods", &.{second});
    const read_uint = try property(rt, first, "readUInt32LE");
    try testing.expectEqual(read_uint, try property(rt, first, "readUint32LE"));
    try testing.expect(read_uint != try property(rt, second, "readUInt32LE"));
    try expect_text(rt, try property(rt, read_uint, "name"), "");
    try expect_number(try property(rt, read_uint, "length"), 1);
    const read_big = try property(rt, first, "readBigUInt64LE");
    try testing.expectEqual(read_big, try property(rt, first, "readBigUint64LE"));
    try expect_text(rt, try property(rt, read_big, "name"), "readBigUInt64LE");
    try expect_number(try property(rt, read_big, "length"), 0);
    const write_uint = try property(rt, first, "writeUInt32LE");
    try testing.expectEqual(write_uint, try property(rt, first, "writeUint32LE"));
    const slice = try property(rt, first, "utf8Slice");
    try expect_number(try property(rt, slice, "length"), 2);
    const write = try property(rt, first, "utf8Write");
    try expect_number(try property(rt, write, "length"), 3);
}

//
// Goal: the integer reads give node's values for every size and byte order, signed
// and unsigned, through the specific methods and the byteLength dispatch.
// Method: read a known byte sequence each way and compare with the values.
//
test "integer reads" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_internal(rt);
    const buf = try make_buffer(rt, state, &.{ 0x01, 0x02, 0x03, 0x04, 0x05, 0x06 });
    try expect_number(try call_method(rt, buf, "readUInt8", &.{number(0)}), 1);
    try expect_number(try call_method(rt, buf, "readUInt16LE", &.{number(0)}), 0x0201);
    try expect_number(try call_method(rt, buf, "readUInt16BE", &.{number(0)}), 0x0102);
    try expect_number(try call_method(rt, buf, "readUInt32LE", &.{number(0)}), 0x04030201);
    try expect_number(try call_method(rt, buf, "readUInt32BE", &.{number(0)}), 0x01020304);
    const dispatch = [_]Value{ number(0), number(6) };
    const read_uint_le = try call_method(rt, buf, "readUIntLE", &dispatch);
    try expect_number(read_uint_le, 0x060504030201);
    const read_uint_be = try call_method(rt, buf, "readUIntBE", &dispatch);
    try expect_number(read_uint_be, 0x010203040506);
    const signed = try make_buffer(rt, state, &.{ 0xff, 0xff, 0xff, 0xff });
    try expect_number(try call_method(rt, signed, "readInt32LE", &.{number(0)}), -1);
    try expect_number(try call_method(rt, signed, "readInt8", &.{number(0)}), -1);
    const dispatch_signed = [_]Value{ number(0), number(4) };
    try expect_number(try call_method(rt, signed, "readIntBE", &dispatch_signed), -1);
}

//
// Goal: the integer writes store node's bytes for every size and byte order and
// return the offset after the value, through the specific methods and the dispatch.
// Method: write known values into zeroed buffers and read the bytes back.
//
test "integer writes" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_internal(rt);
    const buf = try make_buffer(rt, state, &.{ 0, 0, 0, 0, 0, 0 });
    const end = try call_method(rt, buf, "writeUInt32LE", &.{ number(0x04030201), number(0) });
    try expect_number(end, 4);
    try expect_bytes(rt, buf, &.{ 1, 2, 3, 4, 0, 0 });
    _ = try call_method(rt, buf, "writeUInt16BE", &.{ number(0x0506), number(4) });
    try expect_bytes(rt, buf, &.{ 1, 2, 3, 4, 5, 6 });
    const dispatch = [_]Value{ number(0x060504030201), number(0), number(6) };
    _ = try call_method(rt, buf, "writeUIntLE", &dispatch);
    try expect_bytes(rt, buf, &.{ 1, 2, 3, 4, 5, 6 });
    const signed = try make_buffer(rt, state, &.{ 0, 0, 0, 0 });
    _ = try call_method(rt, signed, "writeInt32BE", &.{ number(-1), number(0) });
    try expect_bytes(rt, signed, &.{ 0xff, 0xff, 0xff, 0xff });
    const dispatch_signed = [_]Value{ number(-2), number(0), number(2) };
    _ = try call_method(rt, signed, "writeIntLE", &dispatch_signed);
    try expect_bytes(rt, signed, &.{ 0xfe, 0xff, 0xff, 0xff });
}

//
// Goal: BigInt reads and writes round trip signed and unsigned values at the edges
// of the 64-bit range.
// Method: write the largest unsigned and the smallest signed value and read them back.
//
test "BigInt reads and writes" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_internal(rt);
    const buf = try make_buffer(rt, state, &.{ 0, 0, 0, 0, 0, 0, 0, 0 });
    const big_int = try node_shared.read_global(rt, "BigInt");
    const largest_text = text(rt, "18446744073709551615");
    const largest = try function.call(rt, big_int, undefined_value, &.{largest_text});
    _ = try call_method(rt, buf, "writeBigUInt64LE", &.{ largest, number(0) });
    try expect_bytes(rt, buf, &.{ 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff });
    const read_back = try call_method(rt, buf, "readBigUInt64LE", &.{});
    const to_string = try property(rt, read_back, "toString");
    const rendered = try function.call(rt, to_string, read_back, &.{});
    try expect_text(rt, rendered, "18446744073709551615");
    const smallest_text = text(rt, "-9223372036854775808");
    const smallest = try function.call(rt, big_int, undefined_value, &.{smallest_text});
    _ = try call_method(rt, buf, "writeBigInt64BE", &.{ smallest, number(0) });
    try expect_bytes(rt, buf, &.{ 0x80, 0, 0, 0, 0, 0, 0, 0 });
    const signed_back = try call_method(rt, buf, "readBigInt64BE", &.{});
    const signed_string = try property(rt, signed_back, "toString");
    const signed_rendered = try function.call(rt, signed_string, signed_back, &.{});
    try expect_text(rt, signed_rendered, "-9223372036854775808");
}

//
// Goal: float and double reads and writes round trip in both byte orders.
// Method: write 1.5 as a float and a double each way and read them back.
//
test "float and double reads and writes" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_internal(rt);
    const buf = try make_buffer(rt, state, &.{ 0, 0, 0, 0, 0, 0, 0, 0 });
    _ = try call_method(rt, buf, "writeFloatLE", &.{ number(1.5), number(0) });
    try expect_bytes(rt, buf, &.{ 0, 0, 0xc0, 0x3f, 0, 0, 0, 0 });
    try expect_number(try call_method(rt, buf, "readFloatLE", &.{}), 1.5);
    _ = try call_method(rt, buf, "writeFloatBE", &.{ number(1.5), number(0) });
    try expect_bytes(rt, buf, &.{ 0x3f, 0xc0, 0, 0, 0, 0, 0, 0 });
    try expect_number(try call_method(rt, buf, "readFloatBE", &.{}), 1.5);
    _ = try call_method(rt, buf, "writeDoubleLE", &.{ number(1.5), number(0) });
    try expect_number(try call_method(rt, buf, "readDoubleLE", &.{}), 1.5);
    _ = try call_method(rt, buf, "writeDoubleBE", &.{ number(1.5), number(0) });
    try expect_number(try call_method(rt, buf, "readDoubleBE", &.{}), 1.5);
}

//
// Goal: reads and writes outside the buffer or outside the value range throw node's
// errors with their codes.
// Method: read past the end, write a value too large and dispatch a bad byteLength.
//
test "read and write errors" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_internal(rt);
    const buf = try make_buffer(rt, state, &.{ 1, 2 });
    try testing.expectError(error.Thrown, call_method(rt, buf, "readUInt32LE", &.{number(0)}));
    var code = try property(rt, rt.pending_exception, "code");
    try expect_text(rt, code, "ERR_BUFFER_OUT_OF_BOUNDS");
    rt.pending_exception = undefined_value;
    try testing.expectError(
        error.Thrown,
        call_method(rt, buf, "writeUInt8", &.{ number(256), number(0) }),
    );
    code = try property(rt, rt.pending_exception, "code");
    try expect_text(rt, code, "ERR_OUT_OF_RANGE");
    rt.pending_exception = undefined_value;
    const dispatch = [_]Value{ number(0), number(7) };
    try testing.expectError(error.Thrown, call_method(rt, buf, "readUIntLE", &dispatch));
    code = try property(rt, rt.pending_exception, "code");
    try expect_text(rt, code, "ERR_OUT_OF_RANGE");
    rt.pending_exception = undefined_value;
}

//
// Goal: the exported readUInt16BE and readUInt32BE take a buffer and offset, the
// exported hexSlice is the binding function, and the exported string writes check
// their offset and length.
// Method: call each export directly, including out-of-bounds writes.
//
test "exported reads, hexSlice and string writes" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_internal(rt);
    const buf = try make_buffer(rt, state, &.{ 0x01, 0x02, 0x03, 0x04 });
    try expect_number(try call_state(rt, state, "readUInt16BE", &.{ buf, number(0) }), 0x0102);
    try expect_number(try call_state(rt, state, "readUInt32BE", &.{ buf, number(0) }), 0x01020304);
    const hex = try call_state(rt, state, "hexSlice", &.{ buf, number(0), number(4) });
    try expect_text(rt, hex, "01020304");
    const target = try make_buffer(rt, state, &.{ 0, 0, 0, 0 });
    const written = try call_state(
        rt,
        state,
        "utf8Write",
        &.{ target, text(rt, "hi"), number(1), number(2) },
    );
    try expect_number(written, 2);
    try expect_bytes(rt, target, &.{ 0, 0x68, 0x69, 0 });
    _ = try call_state(rt, state, "asciiWrite", &.{ target, text(rt, "ab"), number(0), number(2) });
    try expect_bytes(rt, target, &.{ 0x61, 0x62, 0x69, 0 });
    const latin_arguments = [_]Value{ target, text(rt, "cd"), number(2), number(2) };
    _ = try call_state(rt, state, "latin1Write", &latin_arguments);
    try expect_bytes(rt, target, &.{ 0x61, 0x62, 0x63, 0x64 });
    const outside = [_]Value{ target, text(rt, "hi"), number(5), number(1) };
    try testing.expectError(error.Thrown, call_state(rt, state, "utf8Write", &outside));
    const code = try property(rt, rt.pending_exception, "code");
    try expect_text(rt, code, "ERR_BUFFER_OUT_OF_BOUNDS");
    rt.pending_exception = undefined_value;
}

//
// Goal: the slice and write wrappers on the prototype read and write strings in
// each encoding.
// Method: call utf8Slice, hexSlice, base64Write and ucs2Write on a buffer.
//
test "prototype slice and write wrappers" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_internal(rt);
    const buf = try make_buffer(rt, state, &.{ 0x68, 0x69, 0, 0 });
    const sliced = try call_method(rt, buf, "utf8Slice", &.{ number(0), number(2) });
    try expect_text(rt, sliced, "hi");
    const hex = try call_method(rt, buf, "hexSlice", &.{ number(0), number(2) });
    try expect_text(rt, hex, "6869");
    _ = try call_method(rt, buf, "base64Write", &.{ text(rt, "aGk="), number(0), number(2) });
    try expect_bytes(rt, buf, &.{ 0x68, 0x69, 0, 0 });
    _ = try call_method(rt, buf, "ucs2Write", &.{ text(rt, "hi"), number(0), number(4) });
    try expect_bytes(rt, buf, &.{ 0x68, 0, 0x69, 0 });
}

//
// Goal: markAsUntransferable and isMarkedAsUntransferable track objects and
// ArrayBuffers and leave primitives alone.
// Method: mark an object and an ArrayBuffer and check each kind of value.
//
test "untransferable marks" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_internal(rt);
    const obj = object.create_plain_object(rt);
    var marked = try call_state(rt, state, "isMarkedAsUntransferable", &.{obj});
    try testing.expectEqual(value_module.false_value, marked);
    _ = try call_state(rt, state, "markAsUntransferable", &.{obj});
    marked = try call_state(rt, state, "isMarkedAsUntransferable", &.{obj});
    try testing.expectEqual(value_module.true_value, marked);
    const array_buffer = try node_shared.read_global(rt, "ArrayBuffer");
    const backing = try function.construct(rt, array_buffer, &.{number(8)}, array_buffer);
    _ = try call_state(rt, state, "markAsUntransferable", &.{backing});
    marked = try call_state(rt, state, "isMarkedAsUntransferable", &.{backing});
    try testing.expectEqual(value_module.true_value, marked);
    _ = try call_state(rt, state, "markAsUntransferable", &.{number(42)});
    marked = try call_state(rt, state, "isMarkedAsUntransferable", &.{value_module.null_value});
    try testing.expectEqual(value_module.false_value, marked);
}

//
// Goal: createUnsafeBuffer makes small buffers directly and larger ones over their
// own ArrayBuffer, alignmentPadding raises small alignments to 8, and
// createUnsafeAlignedBuffer makes an aligned buffer and an empty one for size 0.
// Method: create buffers each way and read their lengths and backing stores.
//
test "unsafe and aligned buffer makers" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_internal(rt);
    const small = try call_state(rt, state, "createUnsafeBuffer", &.{number(8)});
    try expect_number(try property(rt, small, "length"), 8);
    const large = try call_state(rt, state, "createUnsafeBuffer", &.{number(128)});
    try expect_number(try property(rt, large, "length"), 128);
    const backing = try property(rt, large, "buffer");
    try expect_number(try property(rt, backing, "byteLength"), 128);
    try expect_number(try call_state(rt, state, "alignmentPadding", &.{number(1)}), 8);
    try expect_number(try call_state(rt, state, "alignmentPadding", &.{number(64)}), 64);
    const aligned = try call_state(
        rt,
        state,
        "createUnsafeAlignedBuffer",
        &.{ number(10), number(64) },
    );
    try expect_number(try property(rt, aligned, "length"), 10);
    const aligned_backing = try property(rt, aligned, "buffer");
    try expect_number(try property(rt, aligned_backing, "byteLength"), 74);
    const empty = try call_state(
        rt,
        state,
        "createUnsafeAlignedBuffer",
        &.{ number(0), number(64) },
    );
    try expect_number(try property(rt, empty, "length"), 0);
}
