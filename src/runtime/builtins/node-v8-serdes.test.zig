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

//
// The bytes node v26.15.0's v8.serialize writes for objects, arrays dense, holey and sparse,
// dates, regular expressions, maps, sets, bigints, wrapper objects, array buffers, typed
// arrays and DataViews (which node writes as host objects), errors, repeated and cyclic
// references, strings and numbers, made with node from the values each name describes.
//
const node_vectors = [_]struct { name: []const u8, hex: []const u8 }{
        .{ .name = "object", .hex = "ff0f6f490a542201614902220162220374776f22016341034902490449062400032201646f220165302201665f7b0222022d31467b06" },
        .{ .name = "nested", .hex = "ff0f6f22046c69737441036f2201784e000000000000f83f7b016f2201794e00000000000000807b0141014100240000240001240003220173006304e9002d4e7b02" },
        .{ .name = "dense", .hex = "ff0f41074902220161305f54464e0000000000000440240007" },
        .{ .name = "holey", .hex = "ff0f6103490049024904490622056578747261220178400303" },
        .{ .name = "sparse", .hex = "ff0f61e90749d00f490222017049044002e907" },
        .{ .name = "date", .hex = "ff0f4400008056febc7842" },
        .{ .name = "invalid date", .hex = "ff0f44000000000000f87f" },
        .{ .name = "regexp", .hex = "ff0f52220461622b63bf01" },
        .{ .name = "regexp v", .hex = "ff0f52220a5b5c707b4c7d2d2d615d8002" },
        .{ .name = "map", .hex = "ff0f3b49022201612201626f22016349047b016f7b0041002400003a06" },
        .{ .name = "set", .hex = "ff0f2749022201615a100200000000000000302c04" },
        .{ .name = "bigint", .hex = "ff0f41055a005a1001000000000000005a1101000000000000005a20d20a3f4eeee073c3f60fe98e010000005a31000000000000000000000000000000000400000000000000240005" },
        .{ .name = "wrappers", .hex = "ff0f41066e0000000000000840787973220268e97322036162637a100500000000000000240006" },
        .{ .name = "arraybuffer", .hex = "ff0f42080102030405060708" },
        .{ .name = "resizable", .hex = "ff0f7e041000000000" },
        .{ .name = "typed", .hex = "ff0f410c5c010201025c0001ff5c0402ffff5c0302feff5c060400286bee5c0504fdffffff5c07040000c03f5c080800000000000004405c0b08fbffffffffffffff5c0c0805000000000000005c0201ff5c0902000024000c" },
        .{ .name = "buffer", .hex = "ff0f5c0a0568656c6c6f" },
        .{ .name = "errors", .hex = "ff0f4109726d22016d2e72546d2201742e72526d2201722e72536d2201732e72466d2201662e72456d2201652e72556d2201752e726d22016363490e2e722e240009" },
        .{ .name = "cyclic", .hex = "ff0f6f22046e616d65220163220473656c665e0022046c69737441015e002400017b03" },
        .{ .name = "shared", .hex = "ff0f41046f22017349027b015e0122036475702203647570240004" },
        .{ .name = "strings", .hex = "ff0f4104220022ac026161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161610063043dd800de2201ff240004" },
        .{ .name = "numbers", .hex = "ff0f41094e00000000000000004e00000000000000804e000000000000f87f4e000000000000f07f4e000000000000f0ff4e000000000000e0414e000000000000e0c14e00000000000040434e59f3f8c21f6ea501240009" },
        .{ .name = "empty", .hex = "ff0f41046f7b0041002400003b3a00272c00240004" },
        .{ .name = "nullproto", .hex = "ff0f6f22016b49027b01" },
        .{ .name = "ints", .hex = "ff0f6f49002201614e0000c0ffffffef41220162220a343239343936373239352201632203312e352201647b04" },
};

test "v8.deserialize reads node's bytes and v8.serialize writes them back byte for byte" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const buffer_class = modules.export_of("node:buffer", "Buffer");
    const deserialize = modules.export_of("node:v8", "deserialize");
    var out: [1024]u8 = undefined;
    var failures: u32 = 0;
    for (node_vectors) |vector| {
        const bytes = try call_method(rt, buffer_class, "from", &.{
            string.string_from_latin1(rt, vector.hex),
            string.string_from_latin1(rt, "hex"),
        });
        const value = try function.call(rt, deserialize, undefined_value, &.{bytes});
        const written = try serialized_hex(rt, &modules, value, &out);
        if (!std.mem.eql(u8, written, vector.hex)) {
            std.debug.print("{s}:\n  node {s}\n  jsn  {s}\n", .{ vector.name, vector.hex, written });
            failures += 1;
        }
    }
    try testing.expectEqual(@as(u32, 0), failures);
}

fn text(rt: *Runtime, bytes: []const u8) Value {
    return string.string_from_latin1(rt, bytes);
}

fn hex_buffer(rt: *Runtime, modules: *node_modules_test.NativeModules, hex: []const u8) !Value {
    const buffer_class = modules.export_of("node:buffer", "Buffer");
    return call_method(rt, buffer_class, "from", &.{ text(rt, hex), text(rt, "hex") });
}

fn expect_message(rt: *Runtime, result: runtime_state.Thrown!Value, message: []const u8) !void {
    const outcome = test_runtime.outcome_of(rt, result);
    try testing.expect(outcome == .thrown);
    const found = try get(rt, outcome.thrown, "message");
    if (!string.equals_latin1(rt, found, message)) {
        std.debug.print("expected the message {s}\n", .{message});
        return error.TestUnexpectedResult;
    }
}

test "a Serializer writes raw fields and a transferred ArrayBuffer as node's does, and a Deserializer reads them" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const serializer_class = modules.export_of("node:v8", "Serializer");
    const deserializer_class = modules.export_of("node:v8", "Deserializer");
    const serializer = try function.construct(rt, serializer_class, &.{}, serializer_class);
    _ = try call_method(rt, serializer, "writeHeader", &.{});
    _ = try call_method(rt, serializer, "writeUint32", &.{value_module.from_number(7)});
    _ = try call_method(rt, serializer, "writeUint64", &.{ value_module.from_number(1), value_module.from_number(2) });
    _ = try call_method(rt, serializer, "writeDouble", &.{value_module.from_number(1.5)});
    _ = try call_method(rt, serializer, "writeRawBytes", &.{try hex_buffer(rt, &modules, "090807")});
    const pair = try function.call(rt, test_runtime.lookup(rt, "Array"), undefined_value, &.{ value_module.from_number(1), value_module.from_number(2) });
    const holder = object.create_plain_object(rt);
    try object.set_property(rt, holder, define.key_of(rt, "a"), pair);
    _ = try call_method(rt, serializer, "writeValue", &.{holder});
    const array_buffer_class = test_runtime.lookup(rt, "ArrayBuffer");
    const transferred = try function.construct(rt, array_buffer_class, &.{value_module.from_number(4)}, array_buffer_class);
    _ = try call_method(rt, serializer, "transferArrayBuffer", &.{ value_module.from_number(3), transferred });
    _ = try call_method(rt, serializer, "writeValue", &.{transferred});
    const released = try call_method(rt, serializer, "releaseBuffer", &.{});
    var out: [256]u8 = undefined;
    const hex = try std.fmt.bufPrint(&out, "{x}", .{node_v8_serdes.view_bytes(released)});
    // What node v26.15.0 writes for the same calls.
    try testing.expectEqualStrings("ff0f078280808010000000000000f83f0908076f2201614102490249042400027b017403", hex);
    _ = test_runtime.outcome_of(rt, call_method(rt, serializer, "transferArrayBuffer", &.{ value_module.from_number(1), value_module.from_number(2) }));

    const deserializer = try function.construct(rt, deserializer_class, &.{released}, deserializer_class);
    try testing.expectEqual(value_module.true_value, try call_method(rt, deserializer, "readHeader", &.{}));
    try testing.expectEqual(value_module.from_number(15), try call_method(rt, deserializer, "getWireFormatVersion", &.{}));
    try testing.expectEqual(value_module.from_number(7), try call_method(rt, deserializer, "readUint32", &.{}));
    const pair_read = try call_method(rt, deserializer, "readUint64", &.{});
    try testing.expectEqual(value_module.from_number(1), try get(rt, pair_read, "0"));
    try testing.expectEqual(value_module.from_number(2), try get(rt, pair_read, "1"));
    try testing.expectEqual(value_module.from_number(1.5), try call_method(rt, deserializer, "readDouble", &.{}));
    _ = try call_method(rt, deserializer, "readRawBytes", &.{value_module.from_number(3)});
    const read_holder = try call_method(rt, deserializer, "readValue", &.{});
    try testing.expect(value_module.is_object(try get(rt, read_holder, "a")));
    const target = try function.construct(rt, array_buffer_class, &.{value_module.from_number(4)}, array_buffer_class);
    _ = try call_method(rt, deserializer, "transferArrayBuffer", &.{ value_module.from_number(3), target });
    try testing.expectEqual(target, try call_method(rt, deserializer, "readValue", &.{}));
    try expect_message(rt, call_method(rt, deserializer, "readUint64", &.{}), "ReadUint64() failed");
    try expect_message(rt, call_method(rt, deserializer, "readUint32", &.{}), "ReadUint32() failed");
    try expect_message(rt, call_method(rt, deserializer, "readDouble", &.{}), "ReadDouble() failed");
    // A method called on an object that is no instance does nothing, as node's unwrap returns.
    _ = test_runtime.outcome_of(rt, function.call(rt, try get(rt, serializer, "writeUint32"), object.create_plain_object(rt), &.{value_module.from_number(1)}));
    _ = test_runtime.outcome_of(rt, function.call(rt, try get(rt, deserializer, "readUint32"), object.create_plain_object(rt), &.{}));
    _ = test_runtime.outcome_of(rt, function.construct(rt, deserializer_class, &.{value_module.from_number(1)}, deserializer_class));
}

test "v8.serialize and v8.deserialize give node's errors for values and bytes they cannot take" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const serialize = modules.export_of("node:v8", "serialize");
    const deserialize = modules.export_of("node:v8", "deserialize");
    const symbol = try function.call(rt, test_runtime.lookup(rt, "Symbol"), undefined_value, &.{text(rt, "x")});
    try expect_message(rt, function.call(rt, serialize, undefined_value, &.{symbol}), "Symbol(x) could not be cloned.");
    const shared_class = test_runtime.lookup(rt, "SharedArrayBuffer");
    const shared = try function.construct(rt, shared_class, &.{value_module.from_number(4)}, shared_class);
    try expect_message(rt, function.call(rt, serialize, undefined_value, &.{shared}), "#<SharedArrayBuffer> could not be cloned.");
    const unable = "Unable to deserialize cloned data.";
    for ([_][]const u8{ "ff0f", "ff0f6f", "ff0f49", "ff0d6f220161490201", "ff0f22ff" }) |hex| {
        try expect_message(rt, function.call(rt, deserialize, undefined_value, &.{try hex_buffer(rt, &modules, hex)}), unable);
    }
    try expect_message(rt, function.call(rt, deserialize, undefined_value, &.{try hex_buffer(rt, &modules, "ff1f30")}), "Unable to deserialize cloned data due to invalid or unsupported version.");
}
