//
// Tests node-buffer-module.zig: Buffer and its statics, the pool, the prototype
// methods, inspect and the default export, against a full runtime with the real
// primordials, buffer-binding, util/types, errors and internal/buffer modules as
// its dependencies and a util.inspect that renders a plain object the way node's
// does for the inspect extras.
//

const std = @import("std");
const binding = @import("node-buffer-binding.zig");
const buffer_module = @import("node-buffer-module.zig");
const define = @import("define.zig");
const function = @import("../function.zig");
const internal = @import("node-internal-buffer.zig");
const node_buffer = @import("node-buffer.zig");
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
// Sets property `name` of `target` to `value`.
//
pub fn set_property(rt: *Runtime, target: Value, name: []const u8, value: Value) !void {
    try object.set_property(rt, target, define.key_of(rt, name), value);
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
// atob given to the binding module in tests: returns its argument with atob: in
// front, so a test can tell the export is the dependency function.
//
pub fn test_atob(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const given = define.argument(call, 0);
    return operators.add(rt, node_shared.text_value(rt, "atob:"), given);
}

//
// btoa given to the binding module in tests: returns its argument with btoa: in
// front.
//
pub fn test_btoa(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const given = define.argument(call, 0);
    return operators.add(rt, node_shared.text_value(rt, "btoa:"), given);
}

//
// util.inspect given to the module in tests: renders a plain object with no
// prototype as node's inspect does, which Buffer's inspect slices the inside from.
//
pub fn test_inspect(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = call;
    return node_shared.text_value(rt, "[Object: null prototype] { a: 1 }");
}

//
// Creates the buffer module state with its real dependencies and returns the state
// holding its exports.
//
pub fn make_module(rt: *Runtime) !Value {
    const errors = try node_errors.create_errors(rt);
    const binding_state = node_shared.make_state(rt);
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
    const primordials = try node_primordials.__make_primordials(rt);
    const util_types = try node_util_types.create_util_types(rt);
    const internal_state = node_shared.make_state(rt);
    node_shared.state_set(rt, internal_state, "primordials", primordials);
    node_shared.state_set(rt, internal_state, "bufferBinding", binding_state);
    node_shared.state_set(rt, internal_state, "errors", errors);
    node_shared.state_set(rt, internal_state, "utilTypes", util_types);
    try internal.create_internal_buffer(rt, internal_state);
    const util = object.create_plain_object(rt);
    const inspect = define.create_function(rt, test_inspect, text(rt, "inspect"), 2);
    node_shared.define_data(rt, util, "inspect", inspect, 7);
    const state = node_shared.make_state(rt);
    node_shared.state_set(rt, state, "primordials", primordials);
    node_shared.state_set(rt, state, "bufferBinding", binding_state);
    node_shared.state_set(rt, state, "utilTypes", util_types);
    node_shared.state_set(rt, state, "util", util);
    node_shared.state_set(rt, state, "errors", errors);
    node_shared.state_set(rt, state, "internalBuffer", internal_state);
    try buffer_module.create_buffer_module(rt, state);
    return state;
}

//
// Returns the Buffer constructor of the module state.
//
pub fn buffer_of(rt: *Runtime, state: Value) !Value {
    return property(rt, state, "Buffer");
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
// Checks the own keys of `target` are `expected` in order.
//
pub fn expect_keys(rt: *Runtime, target: Value, expected: []const []const u8) !void {
    const key_list = try object.own_property_keys(rt, target);
    const keys = object.keys_of(key_list);
    try testing.expectEqual(expected.len, keys.len);
    for (expected, keys) |name, key| {
        try expect_text(rt, object.key_to_value(rt, key), name);
    }
}

//
// Goal: the default export and constants have node's keys in order, transcode is the
// module's function and the deprecated names are absent.
// Method: create the module and read the keys and values of the default export.
//
test "default export and constants" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_module(rt);
    const default = try property(rt, state, "default");
    try expect_keys(rt, default, &.{
        "Buffer", "transcode", "isUtf8", "isAscii", "isLatin1",
        "kMaxLength", "kStringMaxLength", "btoa", "atob", "constants",
        "INSPECT_MAX_BYTES", "Blob", "resolveObjectURL", "File",
    });
    try testing.expectEqual(
        try property(rt, state, "transcode"),
        try property(rt, default, "transcode"),
    );
    try expect_number(try property(rt, default, "kMaxLength"), 4294967296);
    try expect_number(try property(rt, default, "INSPECT_MAX_BYTES"), 50);
    const constants = try property(rt, default, "constants");
    try expect_keys(rt, constants, &.{ "MAX_LENGTH", "MAX_STRING_LENGTH" });
    try expect_number(try property(rt, constants, "MAX_LENGTH"), 4294967296);
    try expect_number(try property(rt, constants, "MAX_STRING_LENGTH"), 536870888);
    try testing.expectEqual(undefined_value, try property(rt, default, "SlowBuffer"));
    const atob = try property(rt, state, "atob");
    const decoded = try function.call(rt, atob, undefined_value, &.{text(rt, "aGk=")});
    try expect_text(rt, decoded, "atob:aGk=");
}

//
// Goal: Buffer is a plain function named Buffer with length 3 whose prototype is
// FastBuffer's, whose own prototype is Uint8Array, and calling it throws the
// deprecation message.
// Method: create the module, read Buffer's form and call it both ways.
//
test "Buffer form and deprecation" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_module(rt);
    const buffer = try buffer_of(rt, state);
    try expect_text(rt, try property(rt, buffer, "name"), "Buffer");
    try expect_number(try property(rt, buffer, "length"), 3);
    try expect_number(try property(rt, buffer, "poolSize"), 65536);
    const uint8_array = try node_shared.read_global(rt, "Uint8Array");
    try testing.expectEqual(uint8_array, try object.get_prototype_of(rt, buffer));
    const prototype = try property(rt, buffer, "prototype");
    try testing.expectEqual(buffer, try property(rt, prototype, "constructor"));
    const uint8_prototype = try property(rt, uint8_array, "prototype");
    try testing.expectEqual(uint8_prototype, try object.get_prototype_of(rt, prototype));
    try testing.expectError(
        error.Thrown,
        function.call(rt, buffer, undefined_value, &.{number(3)}),
    );
    const message = try property(rt, rt.pending_exception, "message");
    const expected = "Buffer() and new Buffer() are deprecated in node (DEP0005) and jsn " ++
        "leaves them out. Use Buffer.alloc(), Buffer.allocUnsafe() or " ++
        "Buffer.from() instead.";
    try expect_text(rt, message, expected);
    rt.pending_exception = undefined_value;
    try testing.expectError(
        error.Thrown,
        function.construct(rt, buffer, &.{number(3)}, buffer),
    );
    rt.pending_exception = undefined_value;
    const species_symbol = try node_shared.read_global(rt, "Symbol");
    const species_key = try property(rt, species_symbol, "species");
    const species = try object.get_property(rt, buffer, species_key);
    try expect_text(rt, try property(rt, species, "name"), "FastBuffer");
    const of = try property(rt, buffer, "of");
    try expect_number(try property(rt, of, "length"), 0);
    try testing.expectEqual(undefined_value, try property(rt, of, "prototype"));
}

//
// Goal: Buffer.from makes buffers from strings in each encoding, arrays, typed
// arrays, ArrayBuffers and the toJSON form, and throws for other values.
// Method: call from each way and check the bytes and the error code.
//
test "Buffer.from" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_module(rt);
    const buffer = try buffer_of(rt, state);
    const from_string = try call_method(rt, buffer, "from", &.{text(rt, "hi")});
    try expect_bytes(rt, from_string, &.{ 0x68, 0x69 });
    const from_hex = try call_method(rt, buffer, "from", &.{ text(rt, "6869"), text(rt, "hex") });
    try expect_bytes(rt, from_hex, &.{ 0x68, 0x69 });
    const from_base64 = try call_method(
        rt,
        buffer,
        "from",
        &.{ text(rt, "aGk="), text(rt, "base64") },
    );
    try expect_bytes(rt, from_base64, &.{ 0x68, 0x69 });
    const array = try node_shared.read_global(rt, "Array");
    const list = try function.construct(rt, array, &.{ number(1), number(2), number(300) }, array);
    const from_array = try call_method(rt, buffer, "from", &.{list});
    try expect_bytes(rt, from_array, &.{ 1, 2, 44 });
    const backing = try property(rt, from_string, "buffer");
    const from_backing = try call_method(rt, buffer, "from", &.{ backing, number(0), number(2) });
    try expect_bytes(rt, from_backing, &.{ 0x68, 0x69 });
    const json = try call_method(rt, from_string, "toJSON", &.{});
    const from_json = try call_method(rt, buffer, "from", &.{json});
    try expect_bytes(rt, from_json, &.{ 0x68, 0x69 });
    try testing.expectError(
        error.Thrown,
        call_method(rt, buffer, "from", &.{number(42)}),
    );
    const code = try property(rt, rt.pending_exception, "code");
    try expect_text(rt, code, "ERR_INVALID_ARG_TYPE");
    rt.pending_exception = undefined_value;
    try testing.expectError(
        error.Thrown,
        call_method(rt, buffer, "from", &.{ text(rt, "hi"), text(rt, "utf7") }),
    );
    rt.pending_exception = undefined_value;
}

//
// Goal: Buffer.alloc, allocUnsafe, allocUnsafeSlow and of make buffers of the size
// with the fill given, and small unsafe buffers come from the shared pool.
// Method: allocate each way, check bytes, pool sharing and alignment validation.
//
test "Buffer.alloc, allocUnsafe, allocUnsafeSlow and of" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_module(rt);
    const buffer = try buffer_of(rt, state);
    const zeroed = try call_method(rt, buffer, "alloc", &.{number(3)});
    try expect_bytes(rt, zeroed, &.{ 0, 0, 0 });
    const filled = try call_method(rt, buffer, "alloc", &.{ number(4), text(rt, "ab") });
    try expect_bytes(rt, filled, &.{ 0x61, 0x62, 0x61, 0x62 });
    const number_filled = try call_method(rt, buffer, "alloc", &.{ number(3), number(7) });
    try expect_bytes(rt, number_filled, &.{ 7, 7, 7 });
    const pooled = try call_method(rt, buffer, "allocUnsafe", &.{number(10)});
    const pooled_backing = try property(rt, pooled, "buffer");
    try expect_number(try property(rt, pooled_backing, "byteLength"), 65600);
    const pooled_again = try call_method(rt, buffer, "allocUnsafe", &.{number(10)});
    try testing.expectEqual(pooled_backing, try property(rt, pooled_again, "buffer"));
    const slow = try call_method(rt, buffer, "allocUnsafeSlow", &.{number(10)});
    const slow_backing = try property(rt, slow, "buffer");
    try expect_number(try property(rt, slow_backing, "byteLength"), 10);
    const aligned = try call_method(
        rt,
        buffer,
        "allocUnsafeSlow",
        &.{ number(10), number(64) },
    );
    try expect_number(try property(rt, aligned, "length"), 10);
    try testing.expectError(
        error.Thrown,
        call_method(rt, buffer, "allocUnsafe", &.{ number(10), number(3) }),
    );
    const code = try property(rt, rt.pending_exception, "code");
    try expect_text(rt, code, "ERR_INVALID_ARG_VALUE");
    rt.pending_exception = undefined_value;
    const of = try call_method(rt, buffer, "of", &.{ number(1), number(2), number(3) });
    try expect_bytes(rt, of, &.{ 1, 2, 3 });
}

//
// Goal: Buffer.copyBytesFrom copies the bytes of a typed array range, isBuffer,
// compare and isEncoding answer as node's do, and concat joins buffers.
// Method: copy from a Uint16Array, check each static and join two buffers.
//
test "copyBytesFrom, isBuffer, compare, isEncoding and concat" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_module(rt);
    const buffer = try buffer_of(rt, state);
    const uint16_array = try node_shared.read_global(rt, "Uint16Array");
    const words = try function.construct(rt, uint16_array, &.{number(2)}, uint16_array);
    try object.set_property(rt, words, object.index_key(0), number(0x0201));
    try object.set_property(rt, words, object.index_key(1), number(0x0403));
    const copied = try call_method(rt, buffer, "copyBytesFrom", &.{ words, number(1), number(1) });
    try expect_bytes(rt, copied, &.{ 3, 4 });
    const first = try call_method(rt, buffer, "from", &.{text(rt, "ab")});
    const second = try call_method(rt, buffer, "from", &.{text(rt, "cd")});
    try testing.expectEqual(
        value_module.true_value,
        try call_method(rt, buffer, "isBuffer", &.{first}),
    );
    try testing.expectEqual(
        value_module.false_value,
        try call_method(rt, buffer, "isBuffer", &.{words}),
    );
    try expect_number(try call_method(rt, buffer, "compare", &.{ first, second }), -1);
    try expect_number(try call_method(rt, buffer, "compare", &.{ first, first }), 0);
    try testing.expectEqual(
        value_module.true_value,
        try call_method(rt, buffer, "isEncoding", &.{text(rt, "utf8")}),
    );
    try testing.expectEqual(
        value_module.false_value,
        try call_method(rt, buffer, "isEncoding", &.{text(rt, "utf7")}),
    );
    try testing.expectEqual(
        value_module.false_value,
        try call_method(rt, buffer, "isEncoding", &.{text(rt, "")}),
    );
    const array = try node_shared.read_global(rt, "Array");
    const list = try function.construct(rt, array, &.{ first, second }, array);
    const joined = try call_method(rt, buffer, "concat", &.{list});
    try expect_bytes(rt, joined, &.{ 0x61, 0x62, 0x63, 0x64 });
    const cut = try call_method(rt, buffer, "concat", &.{ list, number(3) });
    try expect_bytes(rt, cut, &.{ 0x61, 0x62, 0x63 });
    const padded = try call_method(rt, buffer, "concat", &.{ list, number(6) });
    try expect_bytes(rt, padded, &.{ 0x61, 0x62, 0x63, 0x64, 0, 0 });
}

//
// Goal: Buffer.byteLength and Buffer.stringLength count bytes and characters in
// each encoding, with node's handling of unknown encodings.
// Method: count a known string and buffer each way.
//
test "Buffer.byteLength and Buffer.stringLength" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_module(rt);
    const buffer = try buffer_of(rt, state);
    try expect_number(try call_method(rt, buffer, "byteLength", &.{text(rt, "hi")}), 2);
    const hex_length = try call_method(
        rt,
        buffer,
        "byteLength",
        &.{ text(rt, "6869"), text(rt, "hex") },
    );
    try expect_number(hex_length, 2);
    const base64_length = try call_method(
        rt,
        buffer,
        "byteLength",
        &.{ text(rt, "aGk="), text(rt, "base64") },
    );
    try expect_number(base64_length, 2);
    const unknown_length = try call_method(
        rt,
        buffer,
        "byteLength",
        &.{ text(rt, "hi"), text(rt, "utf7") },
    );
    try expect_number(unknown_length, 2);
    const buf = try call_method(rt, buffer, "from", &.{text(rt, "hi")});
    try expect_number(try call_method(rt, buffer, "byteLength", &.{buf}), 2);
    try expect_number(try call_method(rt, buffer, "stringLength", &.{buf}), 2);
    const hex_chars = try call_method(
        rt,
        buffer,
        "stringLength",
        &.{ buf, text(rt, "hex") },
    );
    try expect_number(hex_chars, 4);
    const base64_chars = try call_method(
        rt,
        buffer,
        "stringLength",
        &.{ buf, text(rt, "base64") },
    );
    try expect_number(base64_chars, 4);
    try testing.expectError(
        error.Thrown,
        call_method(rt, buffer, "stringLength", &.{ buf, text(rt, "utf7") }),
    );
    rt.pending_exception = undefined_value;
}

//
// Goal: parent and offset give the backing ArrayBuffer and byte offset of a pooled
// buffer, and undefined for a value that is not a Buffer.
// Method: read them on a pooled buffer and on a plain object through the getters.
//
test "parent and offset" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_module(rt);
    const buffer = try buffer_of(rt, state);
    const buf = try call_method(rt, buffer, "from", &.{text(rt, "hi")});
    const parent = try property(rt, buf, "parent");
    try testing.expectEqual(try property(rt, buf, "buffer"), parent);
    try expect_number(try property(rt, parent, "byteLength"), 65600);
    const offset = try property(rt, buf, "offset");
    try testing.expectEqual(try property(rt, buf, "byteOffset"), offset);
    const prototype = try property(rt, buffer, "prototype");
    const descriptor = try call_method(
        rt,
        try node_shared.read_global(rt, "Object"),
        "getOwnPropertyDescriptor",
        &.{ prototype, text(rt, "parent") },
    );
    const getter = try property(rt, descriptor, "get");
    const plain = object.create_plain_object(rt);
    const none = try function.call(rt, getter, plain, &.{});
    try testing.expectEqual(undefined_value, none);
}

//
// Goal: copy, toString, equals, compare, indexOf, lastIndexOf, includes, fill,
// write, toJSON, subarray and the swaps behave as node's prototype methods do.
// Method: run each on known buffers and check results and bytes.
//
test "prototype methods" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_module(rt);
    const buffer = try buffer_of(rt, state);
    const buf = try call_method(rt, buffer, "from", &.{text(rt, "hello")});
    try expect_text(rt, try call_method(rt, buf, "toString", &.{}), "hello");
    const part = try call_method(
        rt,
        buf,
        "toString",
        &.{ text(rt, "utf8"), number(1), number(3) },
    );
    try expect_text(rt, part, "el");
    const hex = try call_method(rt, buf, "toString", &.{text(rt, "hex")});
    try expect_text(rt, hex, "68656c6c6f");
    const target = try call_method(rt, buffer, "alloc", &.{number(5)});
    try expect_number(try call_method(rt, buf, "copy", &.{target}), 5);
    try expect_text(rt, try call_method(rt, target, "toString", &.{}), "hello");
    try testing.expectEqual(
        value_module.true_value,
        try call_method(rt, buf, "equals", &.{target}),
    );
    try expect_number(try call_method(rt, buf, "compare", &.{target}), 0);
    try expect_number(try call_method(rt, buf, "indexOf", &.{text(rt, "l")}), 2);
    try expect_number(try call_method(rt, buf, "lastIndexOf", &.{text(rt, "l")}), 3);
    try testing.expectEqual(
        value_module.true_value,
        try call_method(rt, buf, "includes", &.{text(rt, "ell")}),
    );
    try expect_number(try call_method(rt, buf, "indexOf", &.{number(0x6f)}), 4);
    const filled = try call_method(rt, target, "fill", &.{text(rt, "ab")});
    try testing.expectEqual(target, filled);
    try expect_bytes(rt, target, &.{ 0x61, 0x62, 0x61, 0x62, 0x61 });
    const written = try call_method(rt, target, "write", &.{ text(rt, "hi"), number(1) });
    try expect_number(written, 2);
    try expect_bytes(rt, target, &.{ 0x61, 0x68, 0x69, 0x62, 0x61 });
    const json = try call_method(rt, buf, "toJSON", &.{});
    try expect_text(rt, try property(rt, json, "type"), "Buffer");
    const data = try property(rt, json, "data");
    try expect_number(try property(rt, data, "length"), 5);
    const sub = try call_method(rt, buf, "subarray", &.{ number(1), number(3) });
    try expect_text(rt, try call_method(rt, sub, "toString", &.{}), "el");
    try testing.expectEqual(try property(rt, buf, "buffer"), try property(rt, sub, "buffer"));
    const swapped = try call_method(rt, buffer, "from", &.{text(rt, "abcd")});
    _ = try call_method(rt, swapped, "swap16", &.{});
    try expect_bytes(rt, swapped, &.{ 0x62, 0x61, 0x64, 0x63 });
    _ = try call_method(rt, swapped, "swap32", &.{});
    try expect_bytes(rt, swapped, &.{ 0x63, 0x64, 0x61, 0x62 });
    const eight = try call_method(rt, buffer, "from", &.{text(rt, "abcdefgh")});
    _ = try call_method(rt, eight, "swap64", &.{});
    try expect_bytes(rt, eight, &.{ 0x68, 0x67, 0x66, 0x65, 0x64, 0x63, 0x62, 0x61 });
    try testing.expectError(error.Thrown, call_method(rt, buf, "swap16", &.{}));
    const code = try property(rt, rt.pending_exception, "code");
    try expect_text(rt, code, "ERR_INVALID_BUFFER_SIZE");
    rt.pending_exception = undefined_value;
    const prototype = try property(rt, buffer, "prototype");
    try testing.expectEqual(
        try property(rt, prototype, "toString"),
        try property(rt, prototype, "toLocaleString"),
    );
}

//
// Goal: inspect shows the hex bytes with the constructor name, counts bytes past
// INSPECT_MAX_BYTES, adds own properties from a context, and the setter validates.
// Method: inspect a small buffer, a buffer with a property and a long buffer after
// setting INSPECT_MAX_BYTES on the default export.
//
test "inspect and INSPECT_MAX_BYTES" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_module(rt);
    const buffer = try buffer_of(rt, state);
    const buf = try call_method(rt, buffer, "from", &.{text(rt, "hi")});
    const shown = try call_method(rt, buf, "inspect", &.{});
    try expect_text(rt, shown, "<Buffer 68 69>");
    try set_property(rt, buf, "a", number(1));
    const ctx = object.create_plain_object(rt);
    const with_extras = try call_method(rt, buf, "inspect", &.{ number(0), ctx });
    try expect_text(rt, with_extras, "<Buffer 68 69, a: 1>");
    const default = try property(rt, state, "default");
    try set_property(rt, default, "INSPECT_MAX_BYTES", number(2));
    try expect_number(try property(rt, default, "INSPECT_MAX_BYTES"), 2);
    const long = try call_method(rt, buffer, "from", &.{text(rt, "hello")});
    const cut = try call_method(rt, long, "inspect", &.{});
    try expect_text(rt, cut, "<Buffer 68 65 ... 3 more bytes>");
    try testing.expectError(
        error.Thrown,
        set_property(rt, default, "INSPECT_MAX_BYTES", text(rt, "many")),
    );
    rt.pending_exception = undefined_value;
}

//
// Goal: isUtf8, isAscii and isLatin1 answer for buffers and strings and throw
// ERR_INVALID_ARG_TYPE for other values.
// Method: call each export with valid, invalid and wrong-typed values.
//
test "isUtf8, isAscii and isLatin1" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_module(rt);
    const buffer = try buffer_of(rt, state);
    const buf = try call_method(rt, buffer, "from", &.{text(rt, "hi")});
    try testing.expectEqual(
        value_module.true_value,
        try call_state(rt, state, "isUtf8", &.{buf}),
    );
    try testing.expectEqual(
        value_module.true_value,
        try call_state(rt, state, "isAscii", &.{buf}),
    );
    const invalid = try call_method(rt, buffer, "from", &.{ text(rt, "ff"), text(rt, "hex") });
    try testing.expectEqual(
        value_module.false_value,
        try call_state(rt, state, "isUtf8", &.{invalid}),
    );
    try testing.expectEqual(
        value_module.true_value,
        try call_state(rt, state, "isLatin1", &.{text(rt, "hi")}),
    );
    const wide = string.string_from_utf16(rt, &.{0x20ac});
    try testing.expectEqual(
        value_module.false_value,
        try call_state(rt, state, "isLatin1", &.{wide}),
    );
    try testing.expectError(error.Thrown, call_state(rt, state, "isUtf8", &.{text(rt, "hi")}));
    const code = try property(rt, rt.pending_exception, "code");
    try expect_text(rt, code, "ERR_INVALID_ARG_TYPE");
    rt.pending_exception = undefined_value;
}

//
// Goal: transcode re-encodes bytes as node's ICU binding does and throws node's errors.
// Method: transcode UTF-8 to Latin-1 and UTF-16LE, an empty source, an encoding transcode
// does not take, invalid UTF-8 to UTF-16LE and a string source.
//
test "transcode" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_module(rt);
    const buffer = try buffer_of(rt, state);
    const hex = text(rt, "hex");
    const source = try call_method(rt, buffer, "from", &.{ text(rt, "68c3a9e282ac"), hex });
    const to_latin1 = [_]Value{ source, text(rt, "UTF-8"), text(rt, "binary") };
    const latin1 = try call_state(rt, state, "transcode", &to_latin1);
    try testing.expect(try buffer_module.is_buffer_value(rt, state, latin1));
    const latin1_bytes = try node_buffer.bytes_argument(rt, latin1);
    try testing.expectEqualSlices(u8, &.{ 0x68, 0xe9, 0x3f }, latin1_bytes);
    const to_wide = [_]Value{ source, undefined_value, text(rt, "ucs2") };
    const wide = try call_state(rt, state, "transcode", &to_wide);
    const wide_bytes = [_]u8{ 0x68, 0x00, 0xe9, 0x00, 0xac, 0x20 };
    try testing.expectEqualSlices(u8, &wide_bytes, try node_buffer.bytes_argument(rt, wide));
    const empty = try call_method(rt, buffer, "alloc", &.{value_module.from_number(0)});
    const to_nothing = [_]Value{ empty, text(rt, "x"), text(rt, "y") };
    const nothing = try call_state(rt, state, "transcode", &to_nothing);
    try expect_number(try property(rt, nothing, "length"), 0);
    const unsupported = [_]Value{ source, hex, text(rt, "utf8") };
    try testing.expectError(error.Thrown, call_state(rt, state, "transcode", &unsupported));
    const illegal = rt.pending_exception;
    rt.pending_exception = undefined_value;
    try expect_text(rt, try property(rt, illegal, "code"), "U_ILLEGAL_ARGUMENT_ERROR");
    try expect_number(try property(rt, illegal, "errno"), 1);
    const message = "Unable to transcode Buffer [U_ILLEGAL_ARGUMENT_ERROR]";
    try expect_text(rt, try property(rt, illegal, "message"), message);
    const invalid = try call_method(rt, buffer, "from", &.{ text(rt, "41c3"), hex });
    const invalid_arguments = [_]Value{ invalid, text(rt, "utf8"), text(rt, "utf16le") };
    try testing.expectError(error.Thrown, call_state(rt, state, "transcode", &invalid_arguments));
    const invalid_char = rt.pending_exception;
    rt.pending_exception = undefined_value;
    try expect_text(rt, try property(rt, invalid_char, "code"), "U_INVALID_CHAR_FOUND");
    try expect_number(try property(rt, invalid_char, "errno"), 10);
    const string_arguments = [_]Value{ text(rt, "hi"), text(rt, "utf8"), text(rt, "ucs2") };
    try testing.expectError(error.Thrown, call_state(rt, state, "transcode", &string_arguments));
    const wrong_type = rt.pending_exception;
    rt.pending_exception = undefined_value;
    try expect_text(rt, try property(rt, wrong_type, "code"), "ERR_INVALID_ARG_TYPE");
}
