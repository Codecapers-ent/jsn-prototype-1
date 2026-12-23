//
// Tests for node-zlib.zig's own tables: the operation list and the
// export names agree with the module table, and the constants table
// holds node's entries in order. Behaviour is covered by the examples
// and smoke tests against node.
//

const std = @import("std");
const builtin = @import("builtin");
const node_zlib = @import("node-zlib.zig");
const constants_module = @import("node-zlib-constants.zig");

const testing = std.testing;

test "operations cover the classes in order" {
    try testing.expectEqual(@as(usize, 11), node_zlib.operations.len);
    try testing.expectEqualStrings("Deflate", node_zlib.operations[0].class_name);
    try testing.expect(node_zlib.is_compression("gzip"));
    try testing.expect(!node_zlib.is_compression("gunzip"));
}

test "constants table holds node entries" {
    const table = constants_module.constants_table;
    try testing.expectEqual(@as(usize, 172), table.len);
    try testing.expectEqualStrings("Z_NO_FLUSH", table[0].name);
    try testing.expectEqual(@as(f64, 0), table[0].value);
}

test "export names hold node order" {
    try testing.expectEqual(@as(usize, 56), node_zlib.export_names.len);
    try testing.expectEqualStrings("crc32", node_zlib.export_names[0]);
    try testing.expectEqualStrings("ZipEntry", node_zlib.export_names[48]);
    try testing.expectEqualStrings(
        "setMaxZipContentSize",
        node_zlib.export_names[55],
    );
}

test "params ids follow node" {
    try testing.expect(node_zlib.params_id_is_valid("brotliCompress", 8));
    try testing.expect(!node_zlib.params_id_is_valid("brotliCompress", 9));
    try testing.expect(node_zlib.params_id_is_valid("brotliDecompress", 1));
    try testing.expect(node_zlib.params_id_is_valid("zstdCompress", 100));
    try testing.expect(node_zlib.params_id_is_valid("zstdCompress", 402));
    try testing.expect(!node_zlib.params_id_is_valid("zstdCompress", 108));
    try testing.expect(node_zlib.params_id_is_valid("zstdDecompress", 100));
    try testing.expect(!node_zlib.params_id_is_valid("zstdDecompress", 101));
}

test "cp437 table covers the high bytes" {
    try testing.expectEqual(@as(usize, 128), node_zlib.cp437_high.len);
    try testing.expectEqual(@as(u16, 0x0398), node_zlib.cp437_high[0xe9 - 0x80]);
}

//
// Behaviour tests for node:zlib, driven through every native module
// evaluated together, as a compiled program importing node:zlib runs
// it. The synchronous, callback and stream forms of each operation,
// the options each form takes, crc32 and crc32c, the constants and
// codes objects, the ZIP archive classes and functions, and the
// CompressionStream and DecompressionStream globals are covered here,
// with round trips, bytes node produced, and the errors node gives
// for corrupt input and for options outside their ranges.
//

const define = @import("define.zig");
const event_loop = @import("../event-loop.zig");
const function = @import("../function.zig");
const node_modules_test = @import("node-modules.test.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const operators = @import("../operators.zig");
const promise = @import("../promise.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const false_value = value_module.false_value;
const null_value = value_module.null_value;
const true_value = value_module.true_value;
const undefined_value = value_module.undefined_value;

//
// Returns property `name` of `target`, failing the test on a throw.
//
fn property(rt: *Runtime, target: Value, name: []const u8) !Value {
    return node_shared.property(rt, target, name);
}

//
// Returns the string value of ASCII `bytes`.
//
fn text(rt: *Runtime, bytes: []const u8) Value {
    return test_runtime.text(rt, bytes);
}

//
// Returns the number value of `value`.
//
fn number(value: f64) Value {
    return test_runtime.number(value);
}

//
// Calls `callee` with `this` and `arguments`, failing on a throw.
//
fn call_value(
    rt: *Runtime,
    callee: Value,
    this: Value,
    arguments: []const Value,
) !Value {
    return function.call(rt, callee, this, arguments);
}

//
// Calls method `name` of `target`, failing the test on a throw.
//
fn method(
    rt: *Runtime,
    target: Value,
    name: []const u8,
    arguments: []const Value,
) !Value {
    return node_shared.call_method(rt, target, name, arguments);
}

//
// Returns the outcome of calling `callee`, value or thrown value.
//
fn outcome_of_call(
    rt: *Runtime,
    callee: Value,
    this: Value,
    arguments: []const Value,
) test_runtime.Outcome {
    return test_runtime.outcome_of(rt, function.call(rt, callee, this, arguments));
}

//
// Returns the outcome of calling method `name` of `target`.
//
fn outcome_of_method(
    rt: *Runtime,
    target: Value,
    name: []const u8,
    arguments: []const Value,
) test_runtime.Outcome {
    return test_runtime.outcome_of(
        rt,
        node_shared.call_method(rt, target, name, arguments),
    );
}

//
// Returns the outcome of reading property `name` of `target`.
//
fn outcome_of_property(
    rt: *Runtime,
    target: Value,
    name: []const u8,
) test_runtime.Outcome {
    return test_runtime.outcome_of(rt, node_shared.property(rt, target, name));
}

//
// One named field of an options object a test builds.
//
const Field = struct {
    name: []const u8,
    value: Value,
};

//
// Makes an object holding `fields` as enumerable properties, for the
// options arguments of the zlib functions.
//
fn make_options(rt: *Runtime, fields: []const Field) Value {
    const made = object.create_plain_object(rt);
    for (fields) |field| {
        node_shared.define_data(rt, made, field.name, field.value, 7);
    }
    return made;
}

//
// Makes a JavaScript array holding `values` in order.
//
fn make_array_of(rt: *Runtime, values: []const Value) Value {
    const made = node_shared.make_array(rt);
    for (values) |value| {
        _ = node_shared.array_push(rt, made, value) catch unreachable;
    }
    return made;
}

//
// Makes a Buffer from ASCII text through Buffer.from.
//
fn buffer_of_text(rt: *Runtime, buffer_class: Value, bytes: []const u8) !Value {
    return method(rt, buffer_class, "from", &.{text(rt, bytes)});
}

//
// Makes a Buffer holding `bytes` through Buffer.from on an array.
//
fn buffer_of_bytes(
    rt: *Runtime,
    buffer_class: Value,
    bytes: []const u8,
) !Value {
    const list = node_shared.make_array(rt);
    for (bytes) |byte| {
        _ = try node_shared.array_push(rt, list, number(@floatFromInt(byte)));
    }
    return method(rt, buffer_class, "from", &.{list});
}

//
// Makes a Buffer from the bytes the hex text `hex` spells, for the
// compressed streams node produced that the tests hold as hex.
//
fn buffer_of_hex(
    rt: *Runtime,
    buffer_class: Value,
    hex: []const u8,
) !Value {
    const bytes = try testing.allocator.alloc(u8, hex.len / 2);
    defer testing.allocator.free(bytes);
    _ = try std.fmt.hexToBytes(bytes, hex);
    return buffer_of_bytes(rt, buffer_class, bytes);
}

//
// Returns the length of a Buffer or typed array value.
//
fn byte_length(rt: *Runtime, value: Value) !u64 {
    const length = try property(rt, value, "length");
    try testing.expect(value_module.is_number(length));
    return @intFromFloat(value_module.to_number_unchecked(length));
}

//
// Returns byte `index` of a Buffer or typed array value.
//
fn byte_at(rt: *Runtime, value: Value, index: u64) !u8 {
    const byte = try node_shared.array_at(rt, value, index);
    try testing.expect(value_module.is_number(byte));
    return @intFromFloat(value_module.to_number_unchecked(byte));
}

//
// Checks that `value` is a Buffer holding exactly `expected`.
//
// The system byte a gzip header carries, as node's zlib writes it on the system the tests run
// on: 3 on Linux, 19 on macOS and 10 on Windows.
//
const gzip_os_code: u8 = switch (builtin.os.tag) {
    .windows => 10,
    .macos => 19,
    else => 3,
};

//
fn expect_buffer_bytes(
    rt: *Runtime,
    buffer_class: Value,
    value: Value,
    expected: []const u8,
) !void {
    const is_buffer = try method(rt, buffer_class, "isBuffer", &.{value});
    try testing.expectEqual(true_value, is_buffer);
    try testing.expectEqual(@as(u64, @intCast(expected.len)), try byte_length(rt, value));
    for (expected, 0..) |byte, index| {
        try testing.expectEqual(byte, try byte_at(rt, value, @intCast(index)));
    }
}

//
// Checks that a Buffer or typed array holds `expected` as its text,
// through its toString method.
//
fn expect_buffer_text(rt: *Runtime, value: Value, expected: []const u8) !void {
    const made = try method(rt, value, "toString", &.{});
    try testing.expect(string.equals_latin1(rt, made, expected));
}

//
// Checks that `value` is the number `expected`.
//
fn expect_number(value: Value, expected: f64) !void {
    try testing.expect(value_module.is_number(value));
    try testing.expectEqual(expected, value_module.to_number_unchecked(value));
}

//
// Checks that `value` is the ASCII string `expected`.
//
fn expect_text(rt: *Runtime, value: Value, expected: []const u8) !void {
    try testing.expect(string.equals_latin1(rt, value, expected));
}

//
// Checks that property `name` of `target` is the number `expected`.
//
fn expect_property_number(
    rt: *Runtime,
    target: Value,
    name: []const u8,
    expected: f64,
) !void {
    try expect_number(try property(rt, target, name), expected);
}

//
// Checks that property `name` of `target` is the string `expected`.
//
fn expect_property_text(
    rt: *Runtime,
    target: Value,
    name: []const u8,
    expected: []const u8,
) !void {
    try expect_text(rt, try property(rt, target, name), expected);
}

//
// Checks that an outcome threw an error holding code `code`, and
// returns the thrown value for further checks.
//
fn expect_thrown_code(
    rt: *Runtime,
    outcome: test_runtime.Outcome,
    code: []const u8,
) !Value {
    switch (outcome) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| {
            try testing.expect(value_module.is_object(thrown));
            try expect_property_text(rt, thrown, "code", code);
            return thrown;
        },
    }
}

//
// Checks that an outcome threw an error of class `name` holding code
// `code`, and returns the thrown value.
//
fn expect_thrown_name_code(
    rt: *Runtime,
    outcome: test_runtime.Outcome,
    name: []const u8,
    code: []const u8,
) !Value {
    const thrown = try expect_thrown_code(rt, outcome, code);
    try expect_property_text(rt, thrown, "name", name);
    return thrown;
}

//
// A recorder function body: records `this` and the arguments as one
// array in its held state, and returns undefined.
//
fn recorder_body(
    rt: *Runtime,
    call: *const define.NativeCall,
) runtime_state.Thrown!Value {
    const held = define.slots_of(call.callee)[0];
    const entry = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, entry, call.this);
    for (call.arguments) |value| {
        _ = try node_shared.array_push(rt, entry, value);
    }
    const calls = try node_shared.state_get(rt, held, "calls");
    _ = try node_shared.array_push(rt, calls, entry);
    return undefined_value;
}

//
// Makes a recorder function named `name` with its own held state, for
// callbacks, event listeners and forEach functions.
//
fn make_recorder(rt: *Runtime, name: []const u8) Value {
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "calls", node_shared.make_array(rt));
    return node_shared.make_plain_function(rt, recorder_body, name, 0, held);
}

//
// Returns how many calls a recorder recorded.
//
fn call_count(rt: *Runtime, recorder: Value) !u64 {
    const held = define.slots_of(recorder)[0];
    const calls = try node_shared.state_get(rt, held, "calls");
    return node_shared.array_length(rt, calls);
}

//
// Returns element `index` of the call at `at` a recorder recorded,
// where element zero is `this` and the rest are the arguments.
//
fn call_element(
    rt: *Runtime,
    recorder: Value,
    at: u64,
    index: u64,
) !Value {
    const held = define.slots_of(recorder)[0];
    const calls = try node_shared.state_get(rt, held, "calls");
    const entry = try node_shared.array_at(rt, calls, at);
    return node_shared.array_at(rt, entry, index);
}

//
// Runs the microtask and tick queues and the immediate queue until
// neither holds more work, failing when a callback throws or a
// rejection reaches the end unhandled. The zlib callbacks, the stream
// turns and the zip gathering steps run on these queues.
//
fn drain(rt: *Runtime) !void {
    var turns: u32 = 0;
    while (turns < 200) : (turns += 1) {
        try testing.expectEqual(
            event_loop.Outcome.completed,
            event_loop.drain_microtasks(rt),
        );
        if (!event_loop.has_pending_immediates(rt)) {
            return;
        }
        try testing.expectEqual(
            event_loop.Outcome.completed,
            event_loop.run_immediates(rt),
        );
    }
    return error.TestDrainDidNotFinish;
}

//
// Checks that a promise fulfilled, after the queues drain, and
// returns its value.
//
fn expect_fulfilled(rt: *Runtime, promise_value: Value) !Value {
    try testing.expect(promise.is_promise(promise_value));
    try drain(rt);
    try testing.expectEqual(
        object_layout.promise_state.fulfilled,
        promise.promise_of(promise_value).state,
    );
    return promise.promise_of(promise_value).result;
}

//
// Checks that a promise rejected with an error holding code `code`,
// after the queues drain, and returns the reason. A catch handler is
// attached first so the rejection is handled while draining.
//
fn expect_rejected_code(
    rt: *Runtime,
    promise_value: Value,
    code: []const u8,
) !Value {
    try testing.expect(promise.is_promise(promise_value));
    const recorder = make_recorder(rt, "catcher");
    _ = try method(rt, promise_value, "then", &.{ undefined_value, recorder });
    try drain(rt);
    try testing.expectEqual(
        object_layout.promise_state.rejected,
        promise.promise_of(promise_value).state,
    );
    const reason = promise.promise_of(promise_value).result;
    try expect_property_text(rt, reason, "code", code);
    try testing.expectEqual(@as(u64, 1), try call_count(rt, recorder));
    return reason;
}

//
// Gathers the values of a synchronous iterator into a JavaScript
// array, in iteration order.
//
fn iterator_values(rt: *Runtime, iterator: Value) !Value {
    const values = node_shared.make_array(rt);
    var steps: u32 = 0;
    while (steps < 100) : (steps += 1) {
        const result = try method(rt, iterator, "next", &.{});
        const done = try property(rt, result, "done");
        if (done == true_value) {
            return values;
        }
        try testing.expectEqual(false_value, done);
        _ = try node_shared.array_push(rt, values, try property(rt, result, "value"));
    }
    return error.TestIteratorDidNotFinish;
}

//
// Gathers the values of an async iterator into a JavaScript array,
// draining the queues for each step's promise.
//
fn async_iterator_values(rt: *Runtime, iterator: Value) !Value {
    const values = node_shared.make_array(rt);
    var steps: u32 = 0;
    while (steps < 100) : (steps += 1) {
        const step = try method(rt, iterator, "next", &.{});
        const result = try expect_fulfilled(rt, step);
        const done = try property(rt, result, "done");
        if (done == true_value) {
            return values;
        }
        try testing.expectEqual(false_value, done);
        _ = try node_shared.array_push(rt, values, try property(rt, result, "value"));
    }
    return error.TestIteratorDidNotFinish;
}

//
// Returns the method a well-known symbol names on `target`, such as
// Symbol.iterator or Symbol.dispose.
//
fn symbol_method(
    rt: *Runtime,
    target: Value,
    symbol: runtime_state.WellKnownSymbol,
) !Value {
    const key = runtime_state.well_known_symbol(rt, symbol);
    return object.get_property(rt, target, key);
}

//
// Calls the method a well-known symbol names on `target`.
//
fn call_symbol_method(
    rt: *Runtime,
    target: Value,
    symbol: runtime_state.WellKnownSymbol,
    arguments: []const Value,
) !Value {
    const made = try symbol_method(rt, target, symbol);
    return call_value(rt, made, target, arguments);
}

//
// Collects the data chunks of a readable stream until its end event,
// drains the queues, and returns the chunks joined with Buffer.concat.
// An error event fails the test.
//
fn collect_readable(
    rt: *Runtime,
    buffer_class: Value,
    stream: Value,
) !Value {
    const chunks = node_shared.make_array(rt);
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "chunks", chunks);
    const on_data = node_shared.make_plain_function(
        rt,
        collect_data_body,
        "onData",
        1,
        held,
    );
    const on_end = make_recorder(rt, "onEnd");
    const on_error = make_recorder(rt, "onError");
    _ = try method(rt, stream, "on", &.{ text(rt, "data"), on_data });
    _ = try method(rt, stream, "on", &.{ text(rt, "end"), on_end });
    _ = try method(rt, stream, "on", &.{ text(rt, "error"), on_error });
    try drain(rt);
    try testing.expectEqual(@as(u64, 0), try call_count(rt, on_error));
    try testing.expectEqual(@as(u64, 1), try call_count(rt, on_end));
    return method(rt, buffer_class, "concat", &.{chunks});
}

//
// A data listener body: adds the chunk it receives to the array its
// held state keeps.
//
fn collect_data_body(
    rt: *Runtime,
    call: *const define.NativeCall,
) runtime_state.Thrown!Value {
    const held = define.slots_of(call.callee)[0];
    const chunks = try node_shared.state_get(rt, held, "chunks");
    _ = try node_shared.array_push(rt, chunks, define.argument(call, 0));
    return undefined_value;
}

//
// Runs a zlib Transform stream over one input chunk: writes the
// chunk, ends the stream, and returns the joined output chunks. An
// error event fails the test.
//
fn run_stream_chunk(
    rt: *Runtime,
    buffer_class: Value,
    stream: Value,
    chunk: Value,
) !Value {
    const chunks = node_shared.make_array(rt);
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "chunks", chunks);
    const on_data = node_shared.make_plain_function(
        rt,
        collect_data_body,
        "onData",
        1,
        held,
    );
    const on_end = make_recorder(rt, "onEnd");
    const on_error = make_recorder(rt, "onError");
    _ = try method(rt, stream, "on", &.{ text(rt, "data"), on_data });
    _ = try method(rt, stream, "on", &.{ text(rt, "end"), on_end });
    _ = try method(rt, stream, "on", &.{ text(rt, "error"), on_error });
    _ = try method(rt, stream, "write", &.{chunk});
    _ = try method(rt, stream, "end", &.{});
    try drain(rt);
    try testing.expectEqual(@as(u64, 0), try call_count(rt, on_error));
    try testing.expectEqual(@as(u64, 1), try call_count(rt, on_end));
    return method(rt, buffer_class, "concat", &.{chunks});
}

//
// Runs a zlib Transform stream over ASCII text written in two halves,
// and returns the joined output chunks.
//
fn run_stream_text(
    rt: *Runtime,
    buffer_class: Value,
    stream: Value,
    input: []const u8,
) !Value {
    const half = input.len / 2;
    const chunks = node_shared.make_array(rt);
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "chunks", chunks);
    const on_data = node_shared.make_plain_function(
        rt,
        collect_data_body,
        "onData",
        1,
        held,
    );
    const on_end = make_recorder(rt, "onEnd");
    const on_error = make_recorder(rt, "onError");
    _ = try method(rt, stream, "on", &.{ text(rt, "data"), on_data });
    _ = try method(rt, stream, "on", &.{ text(rt, "end"), on_end });
    _ = try method(rt, stream, "on", &.{ text(rt, "error"), on_error });
    _ = try method(rt, stream, "write", &.{text(rt, input[0..half])});
    _ = try method(rt, stream, "write", &.{text(rt, input[half..])});
    _ = try method(rt, stream, "end", &.{});
    try drain(rt);
    try testing.expectEqual(@as(u64, 0), try call_count(rt, on_error));
    try testing.expectEqual(@as(u64, 1), try call_count(rt, on_end));
    return method(rt, buffer_class, "concat", &.{chunks});
}

test "the module object holds every export in node order" {
    //
    // The default export holds the 56 names node gives, in node's
    // order, each named export is the same value as the property, the
    // functions and classes hold node's names and lengths, and the
    // constants and codes objects hold node's entries.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const zlib = modules.export_of("node:zlib", "default");
    try testing.expect(value_module.is_object(zlib));
    const object_global = test_runtime.lookup(rt, "Object");
    const keys = try method(rt, object_global, "keys", &.{zlib});
    try testing.expectEqual(@as(u64, 56), try node_shared.array_length(rt, keys));
    for (node_zlib.export_names, 0..) |name, index| {
        const key = try node_shared.array_at(rt, keys, @intCast(index));
        try expect_text(rt, key, name);
        const held = try property(rt, zlib, name);
        try testing.expectEqual(modules.export_of("node:zlib", name), held);
        if (std.mem.eql(u8, name, "constants") or std.mem.eql(u8, name, "codes")) {
            try testing.expect(value_module.is_object(held));
            try testing.expect(!object.is_callable(held));
        } else {
            try testing.expect(object.is_callable(held));
        }
    }
    const named = [_]struct { name: []const u8, function_name: []const u8, length: f64 }{
        .{ .name = "crc32", .function_name = "crc32", .length = 1 },
        .{ .name = "crc32c", .function_name = "crc32c", .length = 1 },
        .{ .name = "Deflate", .function_name = "Deflate", .length = 1 },
        .{ .name = "Inflate", .function_name = "Inflate", .length = 1 },
        .{ .name = "Gzip", .function_name = "Gzip", .length = 1 },
        .{ .name = "Gunzip", .function_name = "Gunzip", .length = 1 },
        .{ .name = "DeflateRaw", .function_name = "DeflateRaw", .length = 1 },
        .{ .name = "InflateRaw", .function_name = "InflateRaw", .length = 1 },
        .{ .name = "Unzip", .function_name = "Unzip", .length = 1 },
        .{ .name = "BrotliCompress", .function_name = "BrotliCompress", .length = 1 },
        .{ .name = "BrotliDecompress", .function_name = "BrotliDecompress", .length = 1 },
        .{ .name = "ZstdCompress", .function_name = "ZstdCompress", .length = 1 },
        .{ .name = "ZstdDecompress", .function_name = "ZstdDecompress", .length = 1 },
        .{ .name = "createDeflate", .function_name = "createDeflate", .length = 1 },
        .{ .name = "createInflate", .function_name = "createInflate", .length = 1 },
        .{ .name = "createDeflateRaw", .function_name = "createDeflateRaw", .length = 1 },
        .{ .name = "createInflateRaw", .function_name = "createInflateRaw", .length = 1 },
        .{ .name = "createGzip", .function_name = "createGzip", .length = 1 },
        .{ .name = "createGunzip", .function_name = "createGunzip", .length = 1 },
        .{ .name = "createUnzip", .function_name = "createUnzip", .length = 1 },
        .{
            .name = "createBrotliCompress",
            .function_name = "createBrotliCompress",
            .length = 1,
        },
        .{
            .name = "createBrotliDecompress",
            .function_name = "createBrotliDecompress",
            .length = 1,
        },
        .{ .name = "createZstdCompress", .function_name = "createZstdCompress", .length = 1 },
        .{
            .name = "createZstdDecompress",
            .function_name = "createZstdDecompress",
            .length = 1,
        },
        .{ .name = "ZipEntry", .function_name = "ZipEntry", .length = 0 },
        .{ .name = "ZipFile", .function_name = "ZipFile", .length = 0 },
        .{ .name = "ZipBuffer", .function_name = "ZipBuffer", .length = 1 },
        .{ .name = "createZipArchive", .function_name = "", .length = 0 },
        .{ .name = "createZipArchiveSync", .function_name = "", .length = 0 },
        .{ .name = "zipFiles", .function_name = "", .length = 0 },
        .{ .name = "getMaxZipContentSize", .function_name = "", .length = 0 },
        .{ .name = "setMaxZipContentSize", .function_name = "", .length = 0 },
    };
    for (named) |entry| {
        const held = try property(rt, zlib, entry.name);
        try expect_property_text(rt, held, "name", entry.function_name);
        try expect_property_number(rt, held, "length", entry.length);
    }
    const operations = [_][]const u8{
        "deflate", "gzip", "deflateRaw", "unzip", "inflate", "gunzip",
        "inflateRaw", "brotliCompress", "brotliDecompress", "zstdCompress",
        "zstdDecompress",
    };
    for (operations) |name| {
        const callback_form = try property(rt, zlib, name);
        try expect_property_text(rt, callback_form, "name", "asyncBufferWrapper");
        try expect_property_number(rt, callback_form, "length", 3);
        var sync_name: [40]u8 = undefined;
        const written = try std.fmt.bufPrint(&sync_name, "{s}Sync", .{name});
        const sync_form = try property(rt, zlib, written);
        try expect_property_text(rt, sync_form, "name", "syncBufferWrapper");
        try expect_property_number(rt, sync_form, "length", 2);
    }
    const constants = try property(rt, zlib, "constants");
    const constant_keys = try method(rt, object_global, "keys", &.{constants});
    try testing.expectEqual(
        @as(u64, 172),
        try node_shared.array_length(rt, constant_keys),
    );
    for (constants_module.constants_table, 0..) |constant, index| {
        const key = try node_shared.array_at(rt, constant_keys, @intCast(index));
        try expect_text(rt, key, constant.name);
        try expect_property_number(rt, constants, constant.name, constant.value);
    }
    try expect_property_number(rt, constants, "Z_BEST_COMPRESSION", 9);
    try expect_property_number(rt, constants, "Z_DEFAULT_COMPRESSION", -1);
    try expect_property_number(rt, constants, "BROTLI_DEFAULT_QUALITY", 11);
    try expect_property_number(rt, constants, "ZSTD_c_compressionLevel", 100);
    const constants_prototype = try method(
        rt,
        object_global,
        "getPrototypeOf",
        &.{constants},
    );
    try testing.expectEqual(null_value, constants_prototype);
    _ = test_runtime.outcome_of(rt, set_named_value(rt, constants, "Z_OK", number(99)));
    try expect_property_number(rt, constants, "Z_OK", 0);
    const codes = try property(rt, zlib, "codes");
    const code_entries = [_]struct { name: []const u8, value: f64 }{
        .{ .name = "Z_OK", .value = 0 },
        .{ .name = "Z_STREAM_END", .value = 1 },
        .{ .name = "Z_NEED_DICT", .value = 2 },
        .{ .name = "Z_ERRNO", .value = -1 },
        .{ .name = "Z_STREAM_ERROR", .value = -2 },
        .{ .name = "Z_DATA_ERROR", .value = -3 },
        .{ .name = "Z_MEM_ERROR", .value = -4 },
        .{ .name = "Z_BUF_ERROR", .value = -5 },
        .{ .name = "Z_VERSION_ERROR", .value = -6 },
    };
    for (code_entries) |entry| {
        try expect_property_number(rt, codes, entry.name, entry.value);
        var digits: [8]u8 = undefined;
        const code_value: i32 = @intFromFloat(entry.value);
        const written = try std.fmt.bufPrint(&digits, "{d}", .{code_value});
        try expect_property_text(rt, codes, written, entry.name);
    }
    const code_keys = try method(rt, object_global, "keys", &.{codes});
    try testing.expectEqual(@as(u64, 18), try node_shared.array_length(rt, code_keys));
    const codes_prototype = try method(rt, object_global, "getPrototypeOf", &.{codes});
    try testing.expectEqual(null_value, codes_prototype);
    const frozen = try method(rt, object_global, "isFrozen", &.{codes});
    try testing.expectEqual(true_value, frozen);
    _ = test_runtime.outcome_of(rt, set_named_value(rt, codes, "Z_OK", number(99)));
    try expect_property_number(rt, codes, "Z_OK", 0);
}

//
// Assigns `value` to property `name` of `target` and returns
// undefined, so a test can read the outcome of an assignment that may
// throw, as writing to the constants object does.
//
fn set_named_value(
    rt: *Runtime,
    target: Value,
    name: []const u8,
    value: Value,
) runtime_state.Thrown!Value {
    try node_shared.set_property(rt, target, name, value);
    return undefined_value;
}

test "crc32 and crc32c give node checksums and continue from a value" {
    //
    // Both checksums match node's values for text, for a Buffer and
    // for a typed array, continue from a starting value, and refuse a
    // data argument or a value of the wrong kind.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const zlib = modules.export_of("node:zlib", "default");
    const buffer_class = modules.export_of("node:buffer", "Buffer");
    const crc32 = try property(rt, zlib, "crc32");
    const crc32c = try property(rt, zlib, "crc32c");
    const cases = [_]struct { input: []const u8, crc: f64, crc_c: f64 }{
        .{ .input = "", .crc = 0, .crc_c = 0 },
        .{ .input = "hello", .crc = 907060870, .crc_c = 2591144780 },
        .{ .input = "123456789", .crc = 3421780262, .crc_c = 3808858755 },
        .{ .input = "hello hello hello", .crc = 3858335872, .crc_c = 0 },
    };
    for (cases) |case| {
        const made = try call_value(rt, crc32, undefined_value, &.{text(rt, case.input)});
        try expect_number(made, case.crc);
        if (case.crc_c != 0 or case.input.len == 0) {
            const made_c = try call_value(
                rt,
                crc32c,
                undefined_value,
                &.{text(rt, case.input)},
            );
            try expect_number(made_c, case.crc_c);
        }
        const as_buffer = try buffer_of_text(rt, buffer_class, case.input);
        const from_buffer = try call_value(rt, crc32, undefined_value, &.{as_buffer});
        try expect_number(from_buffer, case.crc);
    }
    const binary = try buffer_of_bytes(rt, buffer_class, &.{ 0, 1, 2, 255 });
    const binary_crc = try call_value(rt, crc32, undefined_value, &.{binary});
    try expect_number(binary_crc, 1068644388);
    const hel = try call_value(rt, crc32, undefined_value, &.{text(rt, "hel")});
    const continued = try call_value(rt, crc32, undefined_value, &.{ text(rt, "lo"), hel });
    try expect_number(continued, 907060870);
    const hel_c = try call_value(rt, crc32c, undefined_value, &.{text(rt, "hel")});
    const continued_c = try call_value(
        rt,
        crc32c,
        undefined_value,
        &.{ text(rt, "lo"), hel_c },
    );
    try expect_number(continued_c, 2591144780);
    const from_zero = try call_value(
        rt,
        crc32,
        undefined_value,
        &.{ text(rt, "hello"), number(0) },
    );
    try expect_number(from_zero, 907060870);
    const from_max = try call_value(
        rt,
        crc32,
        undefined_value,
        &.{ text(rt, ""), number(4294967295) },
    );
    try expect_number(from_max, 4294967295);
    const uint8_array = test_runtime.lookup(rt, "Uint8Array");
    const view = try function.construct(rt, uint8_array, &.{number(5)}, uint8_array);
    for ("hello", 0..) |byte, index| {
        try node_shared.array_set(rt, view, @intCast(index), number(@floatFromInt(byte)));
    }
    const from_view = try call_value(rt, crc32, undefined_value, &.{view});
    try expect_number(from_view, 907060870);
    _ = try expect_thrown_name_code(
        rt,
        outcome_of_call(rt, crc32, undefined_value, &.{number(42)}),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
    );
    _ = try expect_thrown_name_code(
        rt,
        outcome_of_call(rt, crc32c, undefined_value, &.{null_value}),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
    );
    _ = try expect_thrown_name_code(
        rt,
        outcome_of_call(rt, crc32, undefined_value, &.{}),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
    );
    _ = try expect_thrown_name_code(
        rt,
        outcome_of_call(rt, crc32, undefined_value, &.{ text(rt, "x"), text(rt, "1") }),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
    );
    _ = try expect_thrown_name_code(
        rt,
        outcome_of_call(rt, crc32, undefined_value, &.{ text(rt, "x"), number(-1) }),
        "RangeError",
        "ERR_OUT_OF_RANGE",
    );
    _ = try expect_thrown_name_code(
        rt,
        outcome_of_call(
            rt,
            crc32c,
            undefined_value,
            &.{ text(rt, "x"), number(4294967296) },
        ),
        "RangeError",
        "ERR_OUT_OF_RANGE",
    );
}

//
// One compression operation and the operation that reverses it, with
// the stream class each direction gives through the info option.
//
const OperationPair = struct {
    compress: []const u8,
    decompress: []const u8,
    compress_class: []const u8,
    decompress_class: []const u8,
};

//
// Every compression operation with its reverse, in the order the
// synchronous tests drive them.
//
const operation_pairs = [_]OperationPair{
    .{
        .compress = "deflateSync",
        .decompress = "inflateSync",
        .compress_class = "Deflate",
        .decompress_class = "Inflate",
    },
    .{
        .compress = "gzipSync",
        .decompress = "gunzipSync",
        .compress_class = "Gzip",
        .decompress_class = "Gunzip",
    },
    .{
        .compress = "deflateRawSync",
        .decompress = "inflateRawSync",
        .compress_class = "DeflateRaw",
        .decompress_class = "InflateRaw",
    },
    .{
        .compress = "brotliCompressSync",
        .decompress = "brotliDecompressSync",
        .compress_class = "BrotliCompress",
        .decompress_class = "BrotliDecompress",
    },
    .{
        .compress = "zstdCompressSync",
        .decompress = "zstdDecompressSync",
        .compress_class = "ZstdCompress",
        .decompress_class = "ZstdDecompress",
    },
};

test "the synchronous operations round trip text, bytes and empty input" {
    //
    // Each synchronous pair compresses and decompresses empty input,
    // short text, repeated text and binary bytes back to the input,
    // unzip reads both the zlib and the gzip wrappers, and the info
    // option gives the buffer with an engine of the operation's class.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const zlib = modules.export_of("node:zlib", "default");
    const buffer_class = modules.export_of("node:buffer", "Buffer");
    const inputs = [_][]const u8{
        "",
        "a",
        "hello hello hello",
        "compress me " ** 50,
        "0123456789" ** 200,
    };
    for (operation_pairs) |pair| {
        const compress = try property(rt, zlib, pair.compress);
        const decompress = try property(rt, zlib, pair.decompress);
        for (inputs) |input| {
            const packed_bytes = try call_value(
                rt,
                compress,
                undefined_value,
                &.{text(rt, input)},
            );
            const is_buffer = try method(rt, buffer_class, "isBuffer", &.{packed_bytes});
            try testing.expectEqual(true_value, is_buffer);
            try testing.expect(try byte_length(rt, packed_bytes) > 0);
            const plain = try call_value(rt, decompress, undefined_value, &.{packed_bytes});
            try expect_buffer_bytes(rt, buffer_class, plain, input);
            const as_buffer = try buffer_of_text(rt, buffer_class, input);
            const packed_again = try call_value(
                rt,
                compress,
                undefined_value,
                &.{as_buffer},
            );
            const plain_again = try call_value(
                rt,
                decompress,
                undefined_value,
                &.{packed_again},
            );
            try expect_buffer_text(rt, plain_again, input);
        }
        const binary = [_]u8{ 0, 1, 2, 250, 255, 0, 10, 13, 0, 99 };
        const binary_buffer = try buffer_of_bytes(rt, buffer_class, &binary);
        const binary_packed = try call_value(
            rt,
            compress,
            undefined_value,
            &.{binary_buffer},
        );
        const binary_plain = try call_value(
            rt,
            decompress,
            undefined_value,
            &.{binary_packed},
        );
        try expect_buffer_bytes(rt, buffer_class, binary_plain, &binary);
        const info_options = make_options(rt, &.{.{ .name = "info", .value = true_value }});
        const info = try call_value(
            rt,
            compress,
            undefined_value,
            &.{ text(rt, "hello hello hello"), info_options },
        );
        const info_buffer = try property(rt, info, "buffer");
        const info_is_buffer = try method(rt, buffer_class, "isBuffer", &.{info_buffer});
        try testing.expectEqual(true_value, info_is_buffer);
        const engine = try property(rt, info, "engine");
        const engine_class = try property(rt, zlib, pair.compress_class);
        try testing.expect(try operators.instance_of(rt, engine, engine_class));
        const back_info = try call_value(
            rt,
            decompress,
            undefined_value,
            &.{ info_buffer, info_options },
        );
        try expect_buffer_text(rt, try property(rt, back_info, "buffer"), "hello hello hello");
        const back_engine = try property(rt, back_info, "engine");
        const back_class = try property(rt, zlib, pair.decompress_class);
        try testing.expect(try operators.instance_of(rt, back_engine, back_class));
        const no_info = make_options(rt, &.{.{ .name = "info", .value = false_value }});
        const plain_result = try call_value(
            rt,
            compress,
            undefined_value,
            &.{ text(rt, "hello"), no_info },
        );
        const plain_is_buffer = try method(
            rt,
            buffer_class,
            "isBuffer",
            &.{plain_result},
        );
        try testing.expectEqual(true_value, plain_is_buffer);
    }
    const repeated = "compress me " ** 20;
    const deflate_sync = try property(rt, zlib, "deflateSync");
    const gzip_sync = try property(rt, zlib, "gzipSync");
    const unzip_sync = try property(rt, zlib, "unzipSync");
    const deflated = try call_value(rt, deflate_sync, undefined_value, &.{text(rt, repeated)});
    const gzipped = try call_value(rt, gzip_sync, undefined_value, &.{text(rt, repeated)});
    try testing.expect(try byte_length(rt, gzipped) < repeated.len);
    try expect_buffer_text(
        rt,
        try call_value(rt, unzip_sync, undefined_value, &.{deflated}),
        repeated,
    );
    try expect_buffer_text(
        rt,
        try call_value(rt, unzip_sync, undefined_value, &.{gzipped}),
        repeated,
    );
    const unzip_info = make_options(rt, &.{.{ .name = "info", .value = true_value }});
    const unzip_result = try call_value(
        rt,
        unzip_sync,
        undefined_value,
        &.{ gzipped, unzip_info },
    );
    const unzip_engine = try property(rt, unzip_result, "engine");
    const unzip_class = try property(rt, zlib, "Unzip");
    try testing.expect(try operators.instance_of(rt, unzip_engine, unzip_class));
    const first = try call_value(rt, gzip_sync, undefined_value, &.{text(rt, "one ")});
    const second = try call_value(rt, gzip_sync, undefined_value, &.{text(rt, "two")});
    const joined = try method(
        rt,
        buffer_class,
        "concat",
        &.{make_array_of(rt, &.{ first, second })},
    );
    const gunzip_sync = try property(rt, zlib, "gunzipSync");
    try expect_buffer_text(
        rt,
        try call_value(rt, gunzip_sync, undefined_value, &.{joined}),
        "one two",
    );
    const padded = try method(
        rt,
        buffer_class,
        "concat",
        &.{make_array_of(rt, &.{
            joined,
            try buffer_of_bytes(rt, buffer_class, &.{ 0, 0, 0 }),
        })},
    );
    try expect_buffer_text(
        rt,
        try call_value(rt, gunzip_sync, undefined_value, &.{padded}),
        "one two",
    );
}

test "the synchronous operations give known bytes and read node streams" {
    //
    // Stored and empty streams hold the exact bytes node gives, the
    // wrappers hold their headers and checksums, and streams node
    // produced in each format decompress to their text.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const zlib = modules.export_of("node:zlib", "default");
    const buffer_class = modules.export_of("node:buffer", "Buffer");
    const level_zero = make_options(rt, &.{.{ .name = "level", .value = number(0) }});
    const deflate_sync = try property(rt, zlib, "deflateSync");
    const stored = try call_value(
        rt,
        deflate_sync,
        undefined_value,
        &.{ text(rt, "hello hello hello"), level_zero },
    );
    try expect_buffer_bytes(rt, buffer_class, stored, &.{
        120, 1, 1, 17, 0, 238, 255,
        'h', 'e', 'l', 'l', 'o', ' ', 'h', 'e', 'l', 'l', 'o', ' ',
        'h', 'e', 'l', 'l', 'o', 58, 46, 6, 125,
    });
    const raw_sync = try property(rt, zlib, "deflateRawSync");
    const stored_raw = try call_value(
        rt,
        raw_sync,
        undefined_value,
        &.{ text(rt, "hello"), level_zero },
    );
    try expect_buffer_bytes(rt, buffer_class, stored_raw, &.{
        1, 5, 0, 250, 255, 'h', 'e', 'l', 'l', 'o',
    });
    const gzip_sync = try property(rt, zlib, "gzipSync");
    const stored_gzip = try call_value(
        rt,
        gzip_sync,
        undefined_value,
        &.{ text(rt, "hello"), level_zero },
    );
    try expect_buffer_bytes(rt, buffer_class, stored_gzip, &.{
        // zlib marks the fastest level with 4 in the header's extra flags, and names the
        // system it was built for in the last header byte, as node's gives.
        31, 139, 8, 0, 0, 0, 0, 0, 4, gzip_os_code,
        1, 5, 0, 250, 255, 'h', 'e', 'l', 'l', 'o',
        134, 166, 16, 54, 5, 0, 0, 0,
    });
    const empty_deflate = try call_value(rt, deflate_sync, undefined_value, &.{text(rt, "")});
    try expect_buffer_bytes(rt, buffer_class, empty_deflate, &.{ 120, 156, 3, 0, 0, 0, 0, 1 });
    const empty_gzip = try call_value(rt, gzip_sync, undefined_value, &.{text(rt, "")});
    try expect_buffer_bytes(rt, buffer_class, empty_gzip, &.{
        31, 139, 8, 0, 0, 0, 0, 0, 0, gzip_os_code, 3, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    });
    const empty_raw = try call_value(rt, raw_sync, undefined_value, &.{text(rt, "")});
    try expect_buffer_bytes(rt, buffer_class, empty_raw, &.{ 3, 0 });
    const zstd_sync = try property(rt, zlib, "zstdCompressSync");
    const empty_zstd = try call_value(rt, zstd_sync, undefined_value, &.{text(rt, "")});
    try expect_buffer_bytes(rt, buffer_class, empty_zstd, &.{
        40, 181, 47, 253, 32, 0, 1, 0, 0,
    });
    const zstd_hello = try call_value(
        rt,
        zstd_sync,
        undefined_value,
        &.{text(rt, "hello hello hello")},
    );
    try testing.expectEqual(@as(u8, 40), try byte_at(rt, zstd_hello, 0));
    try testing.expectEqual(@as(u8, 181), try byte_at(rt, zstd_hello, 1));
    try testing.expectEqual(@as(u8, 47), try byte_at(rt, zstd_hello, 2));
    try testing.expectEqual(@as(u8, 253), try byte_at(rt, zstd_hello, 3));
    const zstd_index = try method(rt, zstd_hello, "indexOf", &.{text(rt, "hello hello hello")});
    try expect_number(zstd_index, 9);
    const brotli_sync = try property(rt, zlib, "brotliCompressSync");
    const brotli_hello = try call_value(
        rt,
        brotli_sync,
        undefined_value,
        &.{text(rt, "hello hello hello")},
    );
    const brotli_index = try method(
        rt,
        brotli_hello,
        "indexOf",
        &.{text(rt, "hello hello hello")},
    );
    try testing.expect(value_module.to_number_unchecked(brotli_index) > 0);
    const deflated = try call_value(
        rt,
        deflate_sync,
        undefined_value,
        &.{text(rt, "hello hello hello")},
    );
    try testing.expectEqual(@as(u8, 120), try byte_at(rt, deflated, 0));
    try testing.expectEqual(@as(u8, 156), try byte_at(rt, deflated, 1));
    const deflated_length = try byte_length(rt, deflated);
    try testing.expectEqual(@as(u8, 58), try byte_at(rt, deflated, deflated_length - 4));
    try testing.expectEqual(@as(u8, 46), try byte_at(rt, deflated, deflated_length - 3));
    try testing.expectEqual(@as(u8, 6), try byte_at(rt, deflated, deflated_length - 2));
    try testing.expectEqual(@as(u8, 125), try byte_at(rt, deflated, deflated_length - 1));
    const repeated = "compress me " ** 20;
    const node_streams = [_]struct { decompress: []const u8, hex: []const u8 }{
        .{
            .decompress = "gunzipSync",
            .hex = "1f8b08000000000000034bcecf2d284a2d2e56c84d55481e016c00615b6255f0000000",
        },
        .{
            .decompress = "inflateSync",
            .hex = "789c4bcecf2d284a2d2e56c84d55481e016c007cd659d9",
        },
        .{ .decompress = "inflateRawSync", .hex = "4bcecf2d284a2d2e56c84d55481e016c00" },
        .{ .decompress = "brotliDecompressSync", .hex = "1bef00f82541cada0a98d16a018ffc798f03" },
        .{
            .decompress = "zstdDecompressSync",
            .hex = "28b52ffd20f09d000060636f6d7072657373206d65200100e1532509",
        },
        .{
            .decompress = "unzipSync",
            .hex = "1f8b08000000000000034bcecf2d284a2d2e56c84d55481e016c00615b6255f0000000",
        },
        .{
            .decompress = "unzipSync",
            .hex = "789c4bcecf2d284a2d2e56c84d55481e016c007cd659d9",
        },
    };
    for (node_streams) |stream| {
        const decompress = try property(rt, zlib, stream.decompress);
        const packed_bytes = try buffer_of_hex(rt, buffer_class, stream.hex);
        const plain = try call_value(rt, decompress, undefined_value, &.{packed_bytes});
        try expect_buffer_text(rt, plain, repeated);
    }
    const brotli_node = try buffer_of_hex(
        rt,
        buffer_class,
        "1b1000f88d946ede445586966c206f014f1c601c",
    );
    const brotli_decompress = try property(rt, zlib, "brotliDecompressSync");
    try expect_buffer_text(
        rt,
        try call_value(rt, brotli_decompress, undefined_value, &.{brotli_node}),
        "hello hello hello",
    );
    const brotli_empty = try buffer_of_bytes(rt, buffer_class, &.{59});
    const brotli_plain = try call_value(
        rt,
        brotli_decompress,
        undefined_value,
        &.{brotli_empty},
    );
    try expect_buffer_bytes(rt, buffer_class, brotli_plain, &.{});
    const zstd_node = try buffer_of_hex(
        rt,
        buffer_class,
        "28b52ffd20116500003068656c6c6f200100314a11",
    );
    const zstd_decompress = try property(rt, zlib, "zstdDecompressSync");
    try expect_buffer_text(
        rt,
        try call_value(rt, zstd_decompress, undefined_value, &.{zstd_node}),
        "hello hello hello",
    );
}

test "the synchronous options change the stream and validate their ranges" {
    //
    // Level, windowBits, memLevel, strategy, chunkSize, flush,
    // finishFlush, dictionary, params, pledgedSrcSize and
    // maxOutputLength are accepted in range and round trip, and the
    // dictionary form needs the dictionary to decompress.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const zlib = modules.export_of("node:zlib", "default");
    const buffer_class = modules.export_of("node:buffer", "Buffer");
    const input = "options and dictionaries " ** 10;
    const deflate_sync = try property(rt, zlib, "deflateSync");
    const inflate_sync = try property(rt, zlib, "inflateSync");
    const gzip_sync = try property(rt, zlib, "gzipSync");
    const gunzip_sync = try property(rt, zlib, "gunzipSync");
    var level: f64 = -1;
    while (level <= 9) : (level += 1) {
        const options = make_options(rt, &.{.{ .name = "level", .value = number(level) }});
        const packed_bytes = try call_value(
            rt,
            deflate_sync,
            undefined_value,
            &.{ text(rt, input), options },
        );
        const plain = try call_value(rt, inflate_sync, undefined_value, &.{packed_bytes});
        try expect_buffer_text(rt, plain, input);
        const gzipped = try call_value(
            rt,
            gzip_sync,
            undefined_value,
            &.{ text(rt, input), options },
        );
        try testing.expectEqual(@as(u8, 31), try byte_at(rt, gzipped, 0));
        try testing.expectEqual(@as(u8, 139), try byte_at(rt, gzipped, 1));
        const gunzipped = try call_value(rt, gunzip_sync, undefined_value, &.{gzipped});
        try expect_buffer_text(rt, gunzipped, input);
    }
    const level_nine = make_options(rt, &.{.{ .name = "level", .value = number(9) }});
    const best = try call_value(
        rt,
        deflate_sync,
        undefined_value,
        &.{ text(rt, "hello hello hello"), level_nine },
    );
    try testing.expectEqual(@as(u8, 120), try byte_at(rt, best, 0));
    try testing.expectEqual(@as(u8, 218), try byte_at(rt, best, 1));
    const level_one = make_options(rt, &.{.{ .name = "level", .value = number(1) }});
    const fast = try call_value(
        rt,
        deflate_sync,
        undefined_value,
        &.{ text(rt, "hello hello hello"), level_one },
    );
    try testing.expectEqual(@as(u8, 120), try byte_at(rt, fast, 0));
    try testing.expectEqual(@as(u8, 1), try byte_at(rt, fast, 1));
    var window_bits: f64 = 8;
    while (window_bits <= 15) : (window_bits += 1) {
        const options = make_options(rt, &.{
            .{ .name = "windowBits", .value = number(window_bits) },
        });
        const packed_bytes = try call_value(
            rt,
            deflate_sync,
            undefined_value,
            &.{ text(rt, input), options },
        );
        // zlib takes a window of 8 bits as 9 for deflate, so both give 24, as in node.
        const effective_bits: u32 = @max(@as(u32, @intFromFloat(window_bits)), 9);
        const expected_first: u8 = @intCast((effective_bits - 8) * 16 + 8);
        try testing.expectEqual(expected_first, try byte_at(rt, packed_bytes, 0));
        const plain = try call_value(rt, inflate_sync, undefined_value, &.{packed_bytes});
        try expect_buffer_text(rt, plain, input);
    }
    var mem_level: f64 = 1;
    while (mem_level <= 9) : (mem_level += 1) {
        const options = make_options(rt, &.{
            .{ .name = "memLevel", .value = number(mem_level) },
        });
        const packed_bytes = try call_value(
            rt,
            deflate_sync,
            undefined_value,
            &.{ text(rt, input), options },
        );
        const plain = try call_value(rt, inflate_sync, undefined_value, &.{packed_bytes});
        try expect_buffer_text(rt, plain, input);
    }
    var strategy: f64 = 0;
    while (strategy <= 4) : (strategy += 1) {
        const options = make_options(rt, &.{
            .{ .name = "strategy", .value = number(strategy) },
        });
        const packed_bytes = try call_value(
            rt,
            deflate_sync,
            undefined_value,
            &.{ text(rt, input), options },
        );
        const plain = try call_value(rt, inflate_sync, undefined_value, &.{packed_bytes});
        try expect_buffer_text(rt, plain, input);
    }
    const combined = make_options(rt, &.{
        .{ .name = "level", .value = number(6) },
        .{ .name = "windowBits", .value = number(12) },
        .{ .name = "memLevel", .value = number(9) },
        .{ .name = "strategy", .value = number(1) },
        .{ .name = "chunkSize", .value = number(64) },
        .{ .name = "flush", .value = number(2) },
        .{ .name = "finishFlush", .value = number(4) },
        .{ .name = "maxOutputLength", .value = number(100000) },
    });
    const combined_packed = try call_value(
        rt,
        deflate_sync,
        undefined_value,
        &.{ text(rt, input), combined },
    );
    const combined_plain = try call_value(
        rt,
        inflate_sync,
        undefined_value,
        &.{ combined_packed, combined },
    );
    try expect_buffer_text(rt, combined_plain, input);
    // The finish flush ends the deflate stream only when it is Z_FINISH, so the other flushes
    // leave a stream inflateSync finds unfinished, with node's lengths and error.
    const flush_lengths = [_]f64{ 2, 30, 34, 34, 34, 29 };
    var flush: f64 = 0;
    while (flush <= 5) : (flush += 1) {
        const options = make_options(rt, &.{
            .{ .name = "flush", .value = number(flush) },
            .{ .name = "finishFlush", .value = number(flush) },
            .{ .name = "chunkSize", .value = number(64 + flush) },
        });
        const packed_bytes = try call_value(
            rt,
            deflate_sync,
            undefined_value,
            &.{ text(rt, input), options },
        );
        try testing.expectEqual(flush_lengths[@intFromFloat(flush)], @as(f64, @floatFromInt(try byte_length(rt, packed_bytes))));
        if (flush == 4) {
            const plain = try call_value(rt, inflate_sync, undefined_value, &.{packed_bytes});
            try expect_buffer_text(rt, plain, input);
        } else {
            const unfinished = try expect_thrown_code(rt, outcome_of_call(rt, inflate_sync, undefined_value, &.{packed_bytes}), "Z_BUF_ERROR");
            try expect_property_text(rt, unfinished, "message", "unexpected end of file");
        }
    }
    const dictionary = try buffer_of_text(rt, buffer_class, "options and dictionaries ");
    const dictionary_options = make_options(rt, &.{
        .{ .name = "dictionary", .value = dictionary },
    });
    const with_dictionary = try call_value(
        rt,
        deflate_sync,
        undefined_value,
        &.{ text(rt, input), dictionary_options },
    );
    try testing.expectEqual(@as(u8, 120), try byte_at(rt, with_dictionary, 0));
    try testing.expect(try byte_at(rt, with_dictionary, 1) & 0x20 != 0);
    const dictionary_plain = try call_value(
        rt,
        inflate_sync,
        undefined_value,
        &.{ with_dictionary, dictionary_options },
    );
    try expect_buffer_text(rt, dictionary_plain, input);
    const missing = expect_thrown_code(
        rt,
        outcome_of_call(rt, inflate_sync, undefined_value, &.{with_dictionary}),
        "Z_NEED_DICT",
    );
    try expect_property_text(rt, try missing, "message", "Missing dictionary");
    try expect_property_number(rt, try missing, "errno", 2);
    const wrong_dictionary = make_options(rt, &.{
        .{
            .name = "dictionary",
            .value = try buffer_of_text(rt, buffer_class, "other words"),
        },
    });
    _ = try expect_thrown_code(
        rt,
        outcome_of_call(
            rt,
            inflate_sync,
            undefined_value,
            &.{ with_dictionary, wrong_dictionary },
        ),
        "Z_NEED_DICT",
    );
    const node_dictionary = try buffer_of_hex(
        rt,
        buffer_class,
        "78bb1f9c047f4b1e616c007cd659d9",
    );
    const node_dictionary_options = make_options(rt, &.{
        .{
            .name = "dictionary",
            .value = try buffer_of_text(rt, buffer_class, "compress me "),
        },
    });
    const node_plain = try call_value(
        rt,
        inflate_sync,
        undefined_value,
        &.{ node_dictionary, node_dictionary_options },
    );
    try expect_buffer_text(rt, node_plain, "compress me " ** 20);
    const raw_sync = try property(rt, zlib, "deflateRawSync");
    const raw_inflate = try property(rt, zlib, "inflateRawSync");
    const raw_dictionary = try call_value(
        rt,
        raw_sync,
        undefined_value,
        &.{ text(rt, input), dictionary_options },
    );
    const raw_plain = try call_value(
        rt,
        raw_inflate,
        undefined_value,
        &.{ raw_dictionary, dictionary_options },
    );
    try expect_buffer_text(rt, raw_plain, input);
    const brotli_sync = try property(rt, zlib, "brotliCompressSync");
    const brotli_decompress = try property(rt, zlib, "brotliDecompressSync");
    const brotli_params = make_options(rt, &.{
        .{ .name = "1", .value = number(5) },
        .{ .name = "2", .value = number(20) },
        .{ .name = "0", .value = number(1) },
    });
    const brotli_options = make_options(rt, &.{
        .{ .name = "params", .value = brotli_params },
        .{ .name = "flush", .value = number(1) },
        .{ .name = "finishFlush", .value = number(2) },
        .{ .name = "chunkSize", .value = number(64) },
    });
    const brotli_packed = try call_value(
        rt,
        brotli_sync,
        undefined_value,
        &.{ text(rt, input), brotli_options },
    );
    const brotli_decompress_options = make_options(rt, &.{
        .{ .name = "params", .value = make_options(rt, &.{
            .{ .name = "0", .value = number(1) },
            .{ .name = "1", .value = number(5) },
        }) },
        .{ .name = "flush", .value = number(1) },
        .{ .name = "finishFlush", .value = number(2) },
        .{ .name = "chunkSize", .value = number(64) },
    });
    const brotli_plain = try call_value(
        rt,
        brotli_decompress,
        undefined_value,
        &.{ brotli_packed, brotli_decompress_options },
    );
    try expect_buffer_text(rt, brotli_plain, input);
    const brotli_null_params = make_options(rt, &.{
        .{ .name = "params", .value = null_value },
    });
    const brotli_null_packed = try call_value(
        rt,
        brotli_sync,
        undefined_value,
        &.{ text(rt, input), brotli_null_params },
    );
    try expect_buffer_text(
        rt,
        try call_value(rt, brotli_decompress, undefined_value, &.{brotli_null_packed}),
        input,
    );
    const zstd_sync = try property(rt, zlib, "zstdCompressSync");
    const zstd_decompress = try property(rt, zlib, "zstdDecompressSync");
    const zstd_params = make_options(rt, &.{
        .{ .name = "100", .value = number(19) },
        .{ .name = "101", .value = number(10) },
        .{ .name = "200", .value = number(1) },
        .{ .name = "400", .value = number(1) },
    });
    const zstd_options = make_options(rt, &.{
        .{ .name = "params", .value = zstd_params },
        .{ .name = "flush", .value = number(1) },
        .{ .name = "finishFlush", .value = number(2) },
        .{ .name = "pledgedSrcSize", .value = number(input.len) },
    });
    const zstd_packed = try call_value(
        rt,
        zstd_sync,
        undefined_value,
        &.{ text(rt, input), zstd_options },
    );
    const zstd_decompress_options = make_options(rt, &.{
        .{ .name = "params", .value = make_options(rt, &.{
            .{ .name = "100", .value = number(19) },
        }) },
        .{ .name = "flush", .value = number(1) },
        .{ .name = "finishFlush", .value = number(2) },
    });
    const zstd_plain = try call_value(
        rt,
        zstd_decompress,
        undefined_value,
        &.{ zstd_packed, zstd_decompress_options },
    );
    try expect_buffer_text(rt, zstd_plain, input);
    const pledged_zero = make_options(rt, &.{
        .{ .name = "pledgedSrcSize", .value = number(0) },
    });
    const pledged_packed = try call_value(
        rt,
        zstd_sync,
        undefined_value,
        &.{ text(rt, input), pledged_zero },
    );
    try expect_buffer_text(
        rt,
        try call_value(rt, zstd_decompress, undefined_value, &.{pledged_packed}),
        input,
    );
    const garbage_options = make_options(rt, &.{
        .{ .name = "rejectGarbageAfterEnd", .value = false_value },
    });
    const garbage_packed = try call_value(
        rt,
        deflate_sync,
        undefined_value,
        &.{text(rt, "hello")},
    );
    const with_garbage = try method(rt, buffer_class, "concat", &.{make_array_of(rt, &.{
        garbage_packed,
        try buffer_of_text(rt, buffer_class, "junk"),
    })});
    const garbage_plain = try call_value(
        rt,
        inflate_sync,
        undefined_value,
        &.{ with_garbage, garbage_options },
    );
    try expect_buffer_text(rt, garbage_plain, "hello");
    const fractional = make_options(rt, &.{
        .{ .name = "level", .value = number(6.9) },
        .{ .name = "chunkSize", .value = number(64.5) },
    });
    const fractional_packed = try call_value(
        rt,
        deflate_sync,
        undefined_value,
        &.{ text(rt, input), fractional },
    );
    try expect_buffer_text(
        rt,
        try call_value(rt, inflate_sync, undefined_value, &.{fractional_packed}),
        input,
    );
    const nan_level = make_options(rt, &.{
        .{ .name = "level", .value = number(std.math.nan(f64)) },
    });
    const nan_packed = try call_value(
        rt,
        deflate_sync,
        undefined_value,
        &.{ text(rt, input), nan_level },
    );
    try expect_buffer_text(
        rt,
        try call_value(rt, inflate_sync, undefined_value, &.{nan_packed}),
        input,
    );
    const non_object = try call_value(
        rt,
        deflate_sync,
        undefined_value,
        &.{ text(rt, input), number(42) },
    );
    try expect_buffer_text(
        rt,
        try call_value(rt, inflate_sync, undefined_value, &.{non_object}),
        input,
    );
    const null_options = try call_value(
        rt,
        deflate_sync,
        undefined_value,
        &.{ text(rt, input), null_value },
    );
    try expect_buffer_text(
        rt,
        try call_value(rt, inflate_sync, undefined_value, &.{null_options}),
        input,
    );
}

test "the callback operations call back on the immediate queue" {
    //
    // Each callback pair compresses and decompresses through its
    // callback with a null error, options and the info form work,
    // corrupt input and a bad data argument reach the callback as its
    // error, and a missing callback or bad options throw at the call.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const zlib = modules.export_of("node:zlib", "default");
    const buffer_class = modules.export_of("node:buffer", "Buffer");
    const input = "callback text " ** 10;
    const callback_pairs = [_]struct { compress: []const u8, decompress: []const u8 }{
        .{ .compress = "deflate", .decompress = "inflate" },
        .{ .compress = "gzip", .decompress = "gunzip" },
        .{ .compress = "deflateRaw", .decompress = "inflateRaw" },
        .{ .compress = "brotliCompress", .decompress = "brotliDecompress" },
        .{ .compress = "zstdCompress", .decompress = "zstdDecompress" },
    };
    for (callback_pairs) |pair| {
        const compress = try property(rt, zlib, pair.compress);
        const decompress = try property(rt, zlib, pair.decompress);
        const on_compressed = make_recorder(rt, "onCompressed");
        const returned = try call_value(
            rt,
            compress,
            undefined_value,
            &.{ text(rt, input), on_compressed },
        );
        try testing.expectEqual(undefined_value, returned);
        try testing.expectEqual(@as(u64, 0), try call_count(rt, on_compressed));
        try drain(rt);
        try testing.expectEqual(@as(u64, 1), try call_count(rt, on_compressed));
        try testing.expectEqual(
            null_value,
            try call_element(rt, on_compressed, 0, 1),
        );
        const packed_bytes = try call_element(rt, on_compressed, 0, 2);
        const is_buffer = try method(rt, buffer_class, "isBuffer", &.{packed_bytes});
        try testing.expectEqual(true_value, is_buffer);
        const on_plain = make_recorder(rt, "onPlain");
        const options = make_options(rt, &.{.{ .name = "chunkSize", .value = number(64) }});
        _ = try call_value(
            rt,
            decompress,
            undefined_value,
            &.{ packed_bytes, options, on_plain },
        );
        try testing.expectEqual(@as(u64, 0), try call_count(rt, on_plain));
        try drain(rt);
        try testing.expectEqual(@as(u64, 1), try call_count(rt, on_plain));
        try testing.expectEqual(null_value, try call_element(rt, on_plain, 0, 1));
        try expect_buffer_text(rt, try call_element(rt, on_plain, 0, 2), input);
    }
    const gzip = try property(rt, zlib, "gzip");
    const info_options = make_options(rt, &.{
        .{ .name = "info", .value = true_value },
        .{ .name = "level", .value = number(9) },
    });
    const on_info = make_recorder(rt, "onInfo");
    _ = try call_value(
        rt,
        gzip,
        undefined_value,
        &.{ text(rt, input), info_options, on_info },
    );
    try drain(rt);
    try testing.expectEqual(@as(u64, 1), try call_count(rt, on_info));
    try testing.expectEqual(null_value, try call_element(rt, on_info, 0, 1));
    // With info, node calls back with one { buffer, engine } object.
    const info_result = try call_element(rt, on_info, 0, 2);
    const info_buffer = try property(rt, info_result, "buffer");
    const gunzip_sync = try property(rt, zlib, "gunzipSync");
    try expect_buffer_text(
        rt,
        try call_value(rt, gunzip_sync, undefined_value, &.{info_buffer}),
        input,
    );
    const engine = try property(rt, info_result, "engine");
    const gzip_class = try property(rt, zlib, "Gzip");
    try testing.expect(try operators.instance_of(rt, engine, gzip_class));
    const unzip = try property(rt, zlib, "unzip");
    const on_unzip = make_recorder(rt, "onUnzip");
    _ = try call_value(rt, unzip, undefined_value, &.{ info_buffer, on_unzip });
    try drain(rt);
    try testing.expectEqual(null_value, try call_element(rt, on_unzip, 0, 1));
    try expect_buffer_text(rt, try call_element(rt, on_unzip, 0, 2), input);
    const corrupt_cases = [_]struct { name: []const u8, code: []const u8 }{
        .{ .name = "inflate", .code = "Z_DATA_ERROR" },
        .{ .name = "gunzip", .code = "Z_DATA_ERROR" },
        .{ .name = "inflateRaw", .code = "Z_DATA_ERROR" },
        .{ .name = "unzip", .code = "Z_DATA_ERROR" },
        .{ .name = "brotliDecompress", .code = "ERR__ERROR_FORMAT_PADDING_1" },
        .{ .name = "zstdDecompress", .code = "ZSTD_error_prefix_unknown" },
    };
    for (corrupt_cases) |case| {
        const operation = try property(rt, zlib, case.name);
        const on_error = make_recorder(rt, "onError");
        _ = try call_value(
            rt,
            operation,
            undefined_value,
            &.{ text(rt, "not compressed data at all"), on_error },
        );
        try testing.expectEqual(@as(u64, 0), try call_count(rt, on_error));
        try drain(rt);
        try testing.expectEqual(@as(u64, 1), try call_count(rt, on_error));
        const failure = try call_element(rt, on_error, 0, 1);
        try expect_property_text(rt, failure, "code", case.code);
        try expect_property_text(rt, failure, "name", "Error");
    }
    const deflate = try property(rt, zlib, "deflate");
    const on_bad_data = make_recorder(rt, "onBadData");
    // A zlib mode's stream takes a number through end(), which throws, as node's does.
    _ = try expect_thrown_name_code(
        rt,
        outcome_of_call(rt, deflate, undefined_value, &.{ number(42), on_bad_data }),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
    );
    try drain(rt);
    try testing.expectEqual(@as(u64, 0), try call_count(rt, on_bad_data));
    _ = try expect_thrown_name_code(
        rt,
        outcome_of_call(rt, deflate, undefined_value, &.{text(rt, input)}),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
    );
    _ = try expect_thrown_name_code(
        rt,
        outcome_of_call(
            rt,
            deflate,
            undefined_value,
            &.{ text(rt, input), make_options(rt, &.{}), text(rt, "callback") },
        ),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
    );
    const bad_level = make_options(rt, &.{.{ .name = "level", .value = number(10) }});
    const on_bad_level = make_recorder(rt, "onBadLevel");
    _ = try expect_thrown_name_code(
        rt,
        outcome_of_call(
            rt,
            deflate,
            undefined_value,
            &.{ text(rt, input), bad_level, on_bad_level },
        ),
        "RangeError",
        "ERR_OUT_OF_RANGE",
    );
    try drain(rt);
    try testing.expectEqual(@as(u64, 0), try call_count(rt, on_bad_level));
    const dictionary = try buffer_of_text(rt, buffer_class, "callback text ");
    const dictionary_options = make_options(rt, &.{
        .{ .name = "dictionary", .value = dictionary },
    });
    const on_dictionary = make_recorder(rt, "onDictionary");
    _ = try call_value(
        rt,
        deflate,
        undefined_value,
        &.{ text(rt, input), dictionary_options, on_dictionary },
    );
    try drain(rt);
    const dictionary_packed = try call_element(rt, on_dictionary, 0, 2);
    const inflate = try property(rt, zlib, "inflate");
    const on_dictionary_plain = make_recorder(rt, "onDictionaryPlain");
    _ = try call_value(
        rt,
        inflate,
        undefined_value,
        &.{ dictionary_packed, dictionary_options, on_dictionary_plain },
    );
    try drain(rt);
    try testing.expectEqual(
        null_value,
        try call_element(rt, on_dictionary_plain, 0, 1),
    );
    try expect_buffer_text(
        rt,
        try call_element(rt, on_dictionary_plain, 0, 2),
        input,
    );
    const on_missing_dictionary = make_recorder(rt, "onMissingDictionary");
    _ = try call_value(
        rt,
        inflate,
        undefined_value,
        &.{ dictionary_packed, on_missing_dictionary },
    );
    try drain(rt);
    const missing_error = try call_element(rt, on_missing_dictionary, 0, 1);
    try expect_property_text(rt, missing_error, "code", "Z_NEED_DICT");
}

test "the stream classes and factories transform in both directions" {
    //
    // Every stream class, made through its factory and through its
    // constructor, gathers written chunks and gives the transformed
    // bytes at the end, with node's stream properties for the
    // operation. Unzip reads both wrappers through a stream.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const zlib = modules.export_of("node:zlib", "default");
    const buffer_class = modules.export_of("node:buffer", "Buffer");
    const transform_class = modules.export_of("node:stream", "Transform");
    const input = "streaming text " ** 20;
    const streams = [_]struct {
        class_name: []const u8,
        factory: []const u8,
        mode: f64,
        finish_flush: f64,
        compressing: bool,
        sync_reverse: []const u8,
        sync_forward: []const u8,
    }{
        .{
            .class_name = "Deflate",
            .factory = "createDeflate",
            .mode = 1,
            .finish_flush = 4,
            .compressing = true,
            .sync_reverse = "inflateSync",
            .sync_forward = "deflateSync",
        },
        .{
            .class_name = "Inflate",
            .factory = "createInflate",
            .mode = 2,
            .finish_flush = 4,
            .compressing = false,
            .sync_reverse = "deflateSync",
            .sync_forward = "inflateSync",
        },
        .{
            .class_name = "Gzip",
            .factory = "createGzip",
            .mode = 3,
            .finish_flush = 4,
            .compressing = true,
            .sync_reverse = "gunzipSync",
            .sync_forward = "gzipSync",
        },
        .{
            .class_name = "Gunzip",
            .factory = "createGunzip",
            .mode = 4,
            .finish_flush = 4,
            .compressing = false,
            .sync_reverse = "gzipSync",
            .sync_forward = "gunzipSync",
        },
        .{
            .class_name = "DeflateRaw",
            .factory = "createDeflateRaw",
            .mode = 5,
            .finish_flush = 4,
            .compressing = true,
            .sync_reverse = "inflateRawSync",
            .sync_forward = "deflateRawSync",
        },
        .{
            .class_name = "InflateRaw",
            .factory = "createInflateRaw",
            .mode = 6,
            .finish_flush = 4,
            .compressing = false,
            .sync_reverse = "deflateRawSync",
            .sync_forward = "inflateRawSync",
        },
        .{
            .class_name = "Unzip",
            .factory = "createUnzip",
            .mode = 7,
            .finish_flush = 4,
            .compressing = false,
            .sync_reverse = "gzipSync",
            .sync_forward = "unzipSync",
        },
        .{
            .class_name = "BrotliCompress",
            .factory = "createBrotliCompress",
            .mode = 9,
            .finish_flush = 2,
            .compressing = true,
            .sync_reverse = "brotliDecompressSync",
            .sync_forward = "brotliCompressSync",
        },
        .{
            .class_name = "BrotliDecompress",
            .factory = "createBrotliDecompress",
            .mode = 8,
            .finish_flush = 2,
            .compressing = false,
            .sync_reverse = "brotliCompressSync",
            .sync_forward = "brotliDecompressSync",
        },
        .{
            .class_name = "ZstdCompress",
            .factory = "createZstdCompress",
            .mode = 10,
            .finish_flush = 2,
            .compressing = true,
            .sync_reverse = "zstdDecompressSync",
            .sync_forward = "zstdCompressSync",
        },
        .{
            .class_name = "ZstdDecompress",
            .factory = "createZstdDecompress",
            .mode = 11,
            .finish_flush = 2,
            .compressing = false,
            .sync_reverse = "zstdCompressSync",
            .sync_forward = "zstdDecompressSync",
        },
    };
    for (streams) |entry| {
        const class = try property(rt, zlib, entry.class_name);
        const factory = try property(rt, zlib, entry.factory);
        const stream = try call_value(rt, factory, undefined_value, &.{});
        try testing.expect(try operators.instance_of(rt, stream, class));
        try testing.expect(try operators.instance_of(rt, stream, transform_class));
        try expect_property_number(rt, stream, "bytesWritten", 0);
        try expect_property_number(rt, stream, "_mode", entry.mode);
        try expect_property_number(rt, stream, "_chunkSize", 16384);
        try expect_property_number(rt, stream, "_defaultFlushFlag", 0);
        try expect_property_number(rt, stream, "_finishFlushFlag", entry.finish_flush);
        try expect_property_number(rt, stream, "_defaultFullFlushFlag", 3);
        try expect_property_number(rt, stream, "_level", -1);
        try expect_property_number(rt, stream, "_strategy", 0);
        try expect_property_number(rt, stream, "_maxOutputLength", 9007199254740991);
        if (entry.mode <= 7) {
            // The zlib modes are node's ZlibBase streams: _handle is the native handle and
            // _info is opts?.info.
            try testing.expect(value_module.is_object(try property(rt, stream, "_handle")));
            try testing.expectEqual(undefined_value, try property(rt, stream, "_info"));
        } else {
            try testing.expectEqual(null_value, try property(rt, stream, "_handle"));
            try testing.expectEqual(false_value, try property(rt, stream, "_info"));
        }
        for ([_][]const u8{ "flush", "params", "reset", "close", "write", "end", "on" }) |name| {
            try testing.expect(object.is_callable(try property(rt, stream, name)));
        }
        var output: Value = undefined;
        if (entry.compressing) {
            output = try run_stream_text(rt, buffer_class, stream, input);
            try expect_property_number(
                rt,
                stream,
                "bytesWritten",
                @floatFromInt(input.len),
            );
            const reverse = try property(rt, zlib, entry.sync_reverse);
            const plain = try call_value(rt, reverse, undefined_value, &.{output});
            try expect_buffer_text(rt, plain, input);
        } else {
            const forward = try property(rt, zlib, entry.sync_reverse);
            const packed_bytes = try call_value(
                rt,
                forward,
                undefined_value,
                &.{text(rt, input)},
            );
            output = try run_stream_chunk(rt, buffer_class, stream, packed_bytes);
            try expect_buffer_text(rt, output, input);
            try expect_property_number(
                rt,
                stream,
                "bytesWritten",
                @floatFromInt(try byte_length(rt, packed_bytes)),
            );
        }
        const constructed = try function.construct(rt, class, &.{}, class);
        try testing.expect(try operators.instance_of(rt, constructed, class));
        var constructed_output: Value = undefined;
        if (entry.compressing) {
            constructed_output = try run_stream_text(
                rt,
                buffer_class,
                constructed,
                input,
            );
            const reverse = try property(rt, zlib, entry.sync_reverse);
            const plain = try call_value(
                rt,
                reverse,
                undefined_value,
                &.{constructed_output},
            );
            try expect_buffer_text(rt, plain, input);
        } else {
            const forward = try property(rt, zlib, entry.sync_reverse);
            const packed_bytes = try call_value(
                rt,
                forward,
                undefined_value,
                &.{text(rt, input)},
            );
            constructed_output = try run_stream_chunk(
                rt,
                buffer_class,
                constructed,
                packed_bytes,
            );
            try expect_buffer_text(rt, constructed_output, input);
        }
    }
    const gzip_class = try property(rt, zlib, "Gzip");
    const called = try call_value(rt, gzip_class, undefined_value, &.{});
    try testing.expect(try operators.instance_of(rt, called, gzip_class));
    const called_output = try run_stream_text(rt, buffer_class, called, input);
    const gunzip_sync = try property(rt, zlib, "gunzipSync");
    try expect_buffer_text(
        rt,
        try call_value(rt, gunzip_sync, undefined_value, &.{called_output}),
        input,
    );
    const gzip_options = make_options(rt, &.{
        .{ .name = "level", .value = number(9) },
        .{ .name = "chunkSize", .value = number(64) },
        .{ .name = "flush", .value = number(2) },
        .{ .name = "finishFlush", .value = number(4) },
        .{ .name = "strategy", .value = number(1) },
        .{ .name = "info", .value = true_value },
    });
    const create_gzip = try property(rt, zlib, "createGzip");
    const optioned = try call_value(rt, create_gzip, undefined_value, &.{gzip_options});
    try expect_property_number(rt, optioned, "_level", 9);
    try expect_property_number(rt, optioned, "_chunkSize", 64);
    try expect_property_number(rt, optioned, "_defaultFlushFlag", 2);
    try expect_property_number(rt, optioned, "_finishFlushFlag", 4);
    try expect_property_number(rt, optioned, "_strategy", 1);
    try testing.expectEqual(true_value, try property(rt, optioned, "_info"));
    const optioned_output = try run_stream_text(rt, buffer_class, optioned, input);
    try expect_buffer_text(
        rt,
        try call_value(rt, gunzip_sync, undefined_value, &.{optioned_output}),
        input,
    );
    const create_unzip = try property(rt, zlib, "createUnzip");
    const deflate_sync = try property(rt, zlib, "deflateSync");
    const deflated = try call_value(rt, deflate_sync, undefined_value, &.{text(rt, input)});
    const unzip_stream = try call_value(rt, create_unzip, undefined_value, &.{});
    const unzip_output = try run_stream_chunk(rt, buffer_class, unzip_stream, deflated);
    try expect_buffer_text(rt, unzip_output, input);
    const dictionary = try buffer_of_text(rt, buffer_class, "streaming text ");
    const dictionary_options = make_options(rt, &.{
        .{ .name = "dictionary", .value = dictionary },
    });
    const create_deflate = try property(rt, zlib, "createDeflate");
    const dictionary_stream = try call_value(
        rt,
        create_deflate,
        undefined_value,
        &.{dictionary_options},
    );
    const dictionary_output = try run_stream_text(
        rt,
        buffer_class,
        dictionary_stream,
        input,
    );
    const inflate_sync = try property(rt, zlib, "inflateSync");
    const dictionary_plain = try call_value(
        rt,
        inflate_sync,
        undefined_value,
        &.{ dictionary_output, dictionary_options },
    );
    try expect_buffer_text(rt, dictionary_plain, input);
    const brotli_params = make_options(rt, &.{.{ .name = "1", .value = number(5) }});
    const brotli_options = make_options(rt, &.{
        .{ .name = "params", .value = brotli_params },
    });
    const create_brotli = try property(rt, zlib, "createBrotliCompress");
    const brotli_stream = try call_value(
        rt,
        create_brotli,
        undefined_value,
        &.{brotli_options},
    );
    const brotli_output = try run_stream_text(rt, buffer_class, brotli_stream, input);
    const brotli_decompress = try property(rt, zlib, "brotliDecompressSync");
    try expect_buffer_text(
        rt,
        try call_value(rt, brotli_decompress, undefined_value, &.{brotli_output}),
        input,
    );
    const zstd_params = make_options(rt, &.{.{ .name = "100", .value = number(3) }});
    const zstd_options = make_options(rt, &.{
        .{ .name = "params", .value = zstd_params },
        .{ .name = "pledgedSrcSize", .value = number(input.len) },
    });
    const create_zstd = try property(rt, zlib, "createZstdCompress");
    const zstd_stream = try call_value(rt, create_zstd, undefined_value, &.{zstd_options});
    const zstd_output = try run_stream_text(rt, buffer_class, zstd_stream, input);
    const zstd_decompress = try property(rt, zlib, "zstdDecompressSync");
    try expect_buffer_text(
        rt,
        try call_value(rt, zstd_decompress, undefined_value, &.{zstd_output}),
        input,
    );
}

test "stream flush, params, reset and close run with their callbacks" {
    //
    // The shared stream methods validate their arguments, call back
    // on the immediate queue, change the level and strategy the
    // stream runs with, drop gathered input on reset, and refuse a
    // receiver the class did not make. A corrupt stream input gives
    // an error event, and write and end callbacks run.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const zlib = modules.export_of("node:zlib", "default");
    const buffer_class = modules.export_of("node:buffer", "Buffer");
    const create_gzip = try property(rt, zlib, "createGzip");
    const stream = try call_value(rt, create_gzip, undefined_value, &.{});
    const on_flush = make_recorder(rt, "onFlush");
    _ = try method(rt, stream, "flush", &.{on_flush});
    try testing.expectEqual(@as(u64, 0), try call_count(rt, on_flush));
    try drain(rt);
    try testing.expectEqual(@as(u64, 1), try call_count(rt, on_flush));
    const on_flush_kind = make_recorder(rt, "onFlushKind");
    _ = try method(rt, stream, "flush", &.{ number(2), on_flush_kind });
    try drain(rt);
    try testing.expectEqual(@as(u64, 1), try call_count(rt, on_flush_kind));
    _ = try method(rt, stream, "flush", &.{});
    _ = try method(rt, stream, "flush", &.{number(0)});
    try drain(rt);
    _ = try expect_thrown_name_code(
        rt,
        outcome_of_method(rt, stream, "flush", &.{number(6)}),
        "RangeError",
        "ERR_OUT_OF_RANGE",
    );
    _ = try expect_thrown_name_code(
        rt,
        outcome_of_method(rt, stream, "flush", &.{number(-1)}),
        "RangeError",
        "ERR_OUT_OF_RANGE",
    );
    _ = try expect_thrown_name_code(
        rt,
        outcome_of_method(rt, stream, "flush", &.{text(rt, "kind")}),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
    );
    const on_params = make_recorder(rt, "onParams");
    _ = try method(rt, stream, "params", &.{ number(0), number(0), on_params });
    try testing.expectEqual(@as(u64, 0), try call_count(rt, on_params));
    try drain(rt);
    try testing.expectEqual(@as(u64, 1), try call_count(rt, on_params));
    try expect_property_number(rt, stream, "_level", 0);
    try expect_property_number(rt, stream, "_strategy", 0);
    _ = try method(rt, stream, "params", &.{ number(9), number(4) });
    try drain(rt);
    try expect_property_number(rt, stream, "_level", 9);
    try expect_property_number(rt, stream, "_strategy", 4);
    _ = try expect_thrown_name_code(
        rt,
        outcome_of_method(rt, stream, "params", &.{ number(10), number(0) }),
        "RangeError",
        "ERR_OUT_OF_RANGE",
    );
    _ = try expect_thrown_name_code(
        rt,
        outcome_of_method(rt, stream, "params", &.{ number(0), number(5) }),
        "RangeError",
        "ERR_OUT_OF_RANGE",
    );
    _ = try expect_thrown_name_code(
        rt,
        outcome_of_method(rt, stream, "params", &.{ text(rt, "level"), number(0) }),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
    );
    _ = try expect_thrown_name_code(
        rt,
        outcome_of_method(rt, stream, "params", &.{ number(0), text(rt, "strategy") }),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
    );
    const stored_stream = try call_value(rt, create_gzip, undefined_value, &.{});
    _ = try method(rt, stored_stream, "params", &.{ number(0), number(0) });
    const stored_output = try run_stream_text(
        rt,
        buffer_class,
        stored_stream,
        "hello hello hello",
    );
    const stored_index = try method(
        rt,
        stored_output,
        "indexOf",
        &.{text(rt, "hello hello hello")},
    );
    // node's params waits for a sync flush, by which time the write is already in zlib at
    // the old level, so the text is not stored: node gives -1 too.
    try expect_number(stored_index, -1);
    // Reset of a gzip member that has given output is node's ERR_ZLIB_INCOMPLETE_FRAME, as an
    // error event, and bytesWritten stays.
    const reset_stream = try call_value(rt, create_gzip, undefined_value, &.{});
    const on_reset_error = make_recorder(rt, "onResetError");
    _ = try method(rt, reset_stream, "on", &.{ text(rt, "error"), on_reset_error });
    _ = try method(rt, reset_stream, "write", &.{text(rt, "discarded discarded ")});
    try drain(rt);
    try expect_property_number(rt, reset_stream, "bytesWritten", 20);
    _ = try method(rt, reset_stream, "reset", &.{});
    try drain(rt);
    try expect_property_number(rt, reset_stream, "bytesWritten", 20);
    try testing.expectEqual(@as(u64, 1), try call_count(rt, on_reset_error));
    try expect_property_text(rt, try call_element(rt, on_reset_error, 0, 1), "code", "ERR_ZLIB_INCOMPLETE_FRAME");
    const gunzip_sync = try property(rt, zlib, "gunzipSync");
    const close_stream = try call_value(rt, create_gzip, undefined_value, &.{});
    const on_close = make_recorder(rt, "onClose");
    _ = try method(rt, close_stream, "close", &.{on_close});
    try testing.expectEqual(@as(u64, 0), try call_count(rt, on_close));
    try drain(rt);
    try testing.expectEqual(@as(u64, 1), try call_count(rt, on_close));
    _ = try method(rt, close_stream, "close", &.{});
    try drain(rt);
    // The brotli and zstd streams' methods are still jsn's own, which refuse a receiver
    // they did not make.
    const brotli_stream = try call_value(rt, try property(rt, zlib, "createBrotliCompress"), undefined_value, &.{});
    const plain = object.create_plain_object(rt);
    for ([_][]const u8{ "flush", "params", "reset", "close" }) |name| {
        const stream_method = try property(rt, brotli_stream, name);
        const arguments = [_]Value{ number(0), number(0) };
        _ = try expect_thrown_code(
            rt,
            outcome_of_call(rt, stream_method, plain, &arguments),
            "ERR_INVALID_THIS",
        );
    }
    const write_stream = try call_value(rt, create_gzip, undefined_value, &.{});
    const chunks = node_shared.make_array(rt);
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "chunks", chunks);
    const on_data = node_shared.make_plain_function(
        rt,
        collect_data_body,
        "onData",
        1,
        held,
    );
    _ = try method(rt, write_stream, "on", &.{ text(rt, "data"), on_data });
    const on_write = make_recorder(rt, "onWrite");
    const write_returned = try method(
        rt,
        write_stream,
        "write",
        &.{ text(rt, "written with a callback "), on_write },
    );
    try testing.expectEqual(true_value, write_returned);
    const on_end = make_recorder(rt, "onEnd");
    _ = try method(
        rt,
        write_stream,
        "end",
        &.{ text(rt, "and ended with a chunk"), on_end },
    );
    try drain(rt);
    try testing.expectEqual(@as(u64, 1), try call_count(rt, on_write));
    try testing.expectEqual(@as(u64, 1), try call_count(rt, on_end));
    const written = try method(rt, buffer_class, "concat", &.{chunks});
    try expect_buffer_text(
        rt,
        try call_value(rt, gunzip_sync, undefined_value, &.{written}),
        "written with a callback and ended with a chunk",
    );
    const create_gunzip = try property(rt, zlib, "createGunzip");
    const corrupt_stream = try call_value(rt, create_gunzip, undefined_value, &.{});
    const on_error = make_recorder(rt, "onError");
    _ = try method(rt, corrupt_stream, "on", &.{ text(rt, "error"), on_error });
    _ = try method(rt, corrupt_stream, "end", &.{text(rt, "not gzip data")});
    try drain(rt);
    try testing.expectEqual(@as(u64, 1), try call_count(rt, on_error));
    const failure = try call_element(rt, on_error, 0, 1);
    try expect_property_text(rt, failure, "code", "Z_DATA_ERROR");
    const destroy_stream = try call_value(rt, create_gzip, undefined_value, &.{});
    _ = try method(rt, destroy_stream, "destroy", &.{});
    try drain(rt);
    const destroyed = try property(rt, destroy_stream, "destroyed");
    try testing.expectEqual(true_value, destroyed);
}

test "corrupt input, bad types and bad options give node errors" {
    //
    // Each decompressor refuses corrupt and truncated input with its
    // code, the data argument and each option refuse values outside
    // their kind or range, and maxOutputLength bounds both
    // directions.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const zlib = modules.export_of("node:zlib", "default");
    const buffer_class = modules.export_of("node:buffer", "Buffer");
    const corrupt = [_]struct {
        name: []const u8,
        code: []const u8,
        message: []const u8,
        errno_value: f64,
    }{
        .{
            .name = "inflateSync",
            .code = "Z_DATA_ERROR",
            .message = "incorrect header check",
            .errno_value = -3,
        },
        .{
            .name = "gunzipSync",
            .code = "Z_DATA_ERROR",
            .message = "incorrect header check",
            .errno_value = -3,
        },
        .{
            .name = "unzipSync",
            .code = "Z_DATA_ERROR",
            .message = "incorrect header check",
            .errno_value = -3,
        },
        .{
            .name = "inflateRawSync",
            .code = "Z_DATA_ERROR",
            .message = "invalid block type",
            .errno_value = -3,
        },
        .{
            .name = "brotliDecompressSync",
            .code = "ERR__ERROR_FORMAT_PADDING_1",
            .message = "Decompression failed",
            .errno_value = -14,
        },
        .{
            .name = "zstdDecompressSync",
            .code = "ZSTD_error_prefix_unknown",
            .message = "Unknown frame descriptor",
            .errno_value = 10,
        },
    };
    for (corrupt) |case| {
        const operation = try property(rt, zlib, case.name);
        const thrown = try expect_thrown_code(
            rt,
            outcome_of_call(
                rt,
                operation,
                undefined_value,
                &.{text(rt, "not compressed data at all")},
            ),
            case.code,
        );
        try expect_property_text(rt, thrown, "name", "Error");
        try expect_property_text(rt, thrown, "message", case.message);
        try expect_property_number(rt, thrown, "errno", case.errno_value);
        const empty_thrown = try expect_thrown_code(
            rt,
            outcome_of_call(rt, operation, undefined_value, &.{text(rt, "")}),
            "Z_BUF_ERROR",
        );
        try expect_property_text(rt, empty_thrown, "message", "unexpected end of file");
        try expect_property_number(rt, empty_thrown, "errno", -5);
    }
    const gzip_sync = try property(rt, zlib, "gzipSync");
    const gunzip_sync = try property(rt, zlib, "gunzipSync");
    const gzipped = try call_value(
        rt,
        gzip_sync,
        undefined_value,
        &.{text(rt, "hello hello hello")},
    );
    const truncated = try method(
        rt,
        gzipped,
        "subarray",
        &.{ number(0), number(12) },
    );
    _ = try expect_thrown_code(
        rt,
        outcome_of_call(rt, gunzip_sync, undefined_value, &.{truncated}),
        "Z_BUF_ERROR",
    );
    const damaged = try method(rt, buffer_class, "from", &.{gzipped});
    const last_index = try byte_length(rt, damaged) - 1;
    const last_byte = try byte_at(rt, damaged, last_index);
    try node_shared.array_set(
        rt,
        damaged,
        last_index,
        number(@floatFromInt(last_byte ^ 0xff)),
    );
    _ = try expect_thrown_code(
        rt,
        outcome_of_call(rt, gunzip_sync, undefined_value, &.{damaged}),
        "Z_DATA_ERROR",
    );
    const deflate_sync = try property(rt, zlib, "deflateSync");
    const inflate_sync = try property(rt, zlib, "inflateSync");
    const deflated = try call_value(
        rt,
        deflate_sync,
        undefined_value,
        &.{text(rt, "hello hello hello")},
    );
    _ = try expect_thrown_code(
        rt,
        outcome_of_call(rt, gunzip_sync, undefined_value, &.{deflated}),
        "Z_DATA_ERROR",
    );
    const bad_data = [_]Value{
        number(42),
        null_value,
        undefined_value,
        true_value,
        object.create_plain_object(rt),
        make_array_of(rt, &.{number(1)}),
    };
    for (bad_data) |value| {
        _ = try expect_thrown_name_code(
            rt,
            outcome_of_call(rt, deflate_sync, undefined_value, &.{value}),
            "TypeError",
            "ERR_INVALID_ARG_TYPE",
        );
    }
    _ = try expect_thrown_name_code(
        rt,
        outcome_of_call(rt, deflate_sync, undefined_value, &.{}),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
    );
    const bad_options = [_]struct {
        operation: []const u8,
        field: []const u8,
        value: Value,
        name: []const u8,
        code: []const u8,
    }{
        .{
            .operation = "gzipSync",
            .field = "level",
            .value = number(10),
            .name = "RangeError",
            .code = "ERR_OUT_OF_RANGE",
        },
        .{
            .operation = "gzipSync",
            .field = "level",
            .value = number(-2),
            .name = "RangeError",
            .code = "ERR_OUT_OF_RANGE",
        },
        .{
            .operation = "gzipSync",
            .field = "level",
            .value = text(rt, "9"),
            .name = "TypeError",
            .code = "ERR_INVALID_ARG_TYPE",
        },
        .{
            .operation = "deflateSync",
            .field = "windowBits",
            .value = number(7),
            .name = "RangeError",
            .code = "ERR_OUT_OF_RANGE",
        },
        .{
            .operation = "deflateSync",
            .field = "windowBits",
            .value = number(16),
            .name = "RangeError",
            .code = "ERR_OUT_OF_RANGE",
        },
        .{
            .operation = "gzipSync",
            .field = "windowBits",
            .value = number(8),
            .name = "RangeError",
            .code = "ERR_OUT_OF_RANGE",
        },
        .{
            .operation = "deflateSync",
            .field = "memLevel",
            .value = number(0),
            .name = "RangeError",
            .code = "ERR_OUT_OF_RANGE",
        },
        .{
            .operation = "deflateSync",
            .field = "memLevel",
            .value = number(10),
            .name = "RangeError",
            .code = "ERR_OUT_OF_RANGE",
        },
        .{
            .operation = "deflateSync",
            .field = "strategy",
            .value = number(5),
            .name = "RangeError",
            .code = "ERR_OUT_OF_RANGE",
        },
        .{
            .operation = "deflateSync",
            .field = "strategy",
            .value = number(-1),
            .name = "RangeError",
            .code = "ERR_OUT_OF_RANGE",
        },
        .{
            .operation = "deflateSync",
            .field = "chunkSize",
            .value = number(63),
            .name = "RangeError",
            .code = "ERR_OUT_OF_RANGE",
        },
        .{
            .operation = "deflateSync",
            .field = "flush",
            .value = number(6),
            .name = "RangeError",
            .code = "ERR_OUT_OF_RANGE",
        },
        .{
            .operation = "deflateSync",
            .field = "finishFlush",
            .value = number(-1),
            .name = "RangeError",
            .code = "ERR_OUT_OF_RANGE",
        },
        .{
            .operation = "brotliCompressSync",
            .field = "flush",
            .value = number(4),
            .name = "RangeError",
            .code = "ERR_OUT_OF_RANGE",
        },
        .{
            .operation = "brotliCompressSync",
            .field = "finishFlush",
            .value = number(4),
            .name = "RangeError",
            .code = "ERR_OUT_OF_RANGE",
        },
        .{
            .operation = "zstdCompressSync",
            .field = "flush",
            .value = number(3),
            .name = "RangeError",
            .code = "ERR_OUT_OF_RANGE",
        },
        .{
            .operation = "deflateSync",
            .field = "maxOutputLength",
            .value = number(0),
            .name = "RangeError",
            .code = "ERR_OUT_OF_RANGE",
        },
        .{
            .operation = "deflateSync",
            .field = "dictionary",
            .value = text(rt, "dictionary"),
            .name = "TypeError",
            .code = "ERR_INVALID_ARG_TYPE",
        },
        .{
            .operation = "deflateSync",
            .field = "dictionary",
            .value = number(42),
            .name = "TypeError",
            .code = "ERR_INVALID_ARG_TYPE",
        },
        .{
            .operation = "inflateSync",
            .field = "rejectGarbageAfterEnd",
            .value = text(rt, "yes"),
            .name = "TypeError",
            .code = "ERR_INVALID_ARG_TYPE",
        },
        .{
            .operation = "zstdCompressSync",
            .field = "pledgedSrcSize",
            .value = text(rt, "10"),
            .name = "TypeError",
            .code = "ERR_INVALID_ARG_TYPE",
        },
        .{
            .operation = "zstdCompressSync",
            .field = "pledgedSrcSize",
            .value = number(-1),
            .name = "RangeError",
            .code = "ERR_OUT_OF_RANGE",
        },
    };
    for (bad_options) |case| {
        const operation = try property(rt, zlib, case.operation);
        const options = make_options(rt, &.{.{ .name = case.field, .value = case.value }});
        _ = try expect_thrown_name_code(
            rt,
            outcome_of_call(
                rt,
                operation,
                undefined_value,
                &.{ text(rt, "hello hello hello"), options },
            ),
            case.name,
            case.code,
        );
    }
    const bad_params = [_]struct {
        operation: []const u8,
        params: Value,
        name: []const u8,
        code: []const u8,
    }{
        .{
            .operation = "brotliCompressSync",
            .params = make_options(rt, &.{.{ .name = "9", .value = number(1) }}),
            .name = "RangeError",
            .code = "ERR_BROTLI_INVALID_PARAM",
        },
        .{
            .operation = "brotliDecompressSync",
            .params = make_options(rt, &.{.{ .name = "6", .value = number(1) }}),
            .name = "RangeError",
            .code = "ERR_BROTLI_INVALID_PARAM",
        },
        .{
            .operation = "brotliCompressSync",
            .params = make_options(rt, &.{.{ .name = "1", .value = text(rt, "x") }}),
            .name = "TypeError",
            .code = "ERR_INVALID_ARG_TYPE",
        },
        .{
            .operation = "brotliCompressSync",
            .params = number(42),
            .name = "TypeError",
            .code = "ERR_INVALID_ARG_TYPE",
        },
        .{
            .operation = "zstdCompressSync",
            .params = make_options(rt, &.{.{ .name = "108", .value = number(1) }}),
            .name = "RangeError",
            .code = "ERR_ZSTD_INVALID_PARAM",
        },
        .{
            .operation = "zstdDecompressSync",
            .params = make_options(rt, &.{.{ .name = "101", .value = number(1) }}),
            .name = "RangeError",
            .code = "ERR_ZSTD_INVALID_PARAM",
        },
        .{
            .operation = "zstdCompressSync",
            .params = make_options(rt, &.{.{ .name = "100", .value = text(rt, "x") }}),
            .name = "TypeError",
            .code = "ERR_INVALID_ARG_TYPE",
        },
    };
    for (bad_params) |case| {
        const operation = try property(rt, zlib, case.operation);
        const options = make_options(rt, &.{.{ .name = "params", .value = case.params }});
        _ = try expect_thrown_name_code(
            rt,
            outcome_of_call(
                rt,
                operation,
                undefined_value,
                &.{ text(rt, "hello hello hello"), options },
            ),
            case.name,
            case.code,
        );
    }
    const small_output = make_options(rt, &.{
        .{ .name = "maxOutputLength", .value = number(4) },
    });
    _ = try expect_thrown_code(
        rt,
        outcome_of_call(
            rt,
            inflate_sync,
            undefined_value,
            &.{ deflated, small_output },
        ),
        "ERR_BUFFER_TOO_LARGE",
    );
    _ = try expect_thrown_code(
        rt,
        outcome_of_call(
            rt,
            deflate_sync,
            undefined_value,
            &.{ text(rt, "hello hello hello hello"), small_output },
        ),
        "ERR_BUFFER_TOO_LARGE",
    );
    const brotli_decompress = try property(rt, zlib, "brotliDecompressSync");
    const brotli_sync = try property(rt, zlib, "brotliCompressSync");
    const brotli_packed = try call_value(
        rt,
        brotli_sync,
        undefined_value,
        &.{text(rt, "hello hello hello")},
    );
    _ = try expect_thrown_code(
        rt,
        outcome_of_call(
            rt,
            brotli_decompress,
            undefined_value,
            &.{ brotli_packed, small_output },
        ),
        "ERR_BUFFER_TOO_LARGE",
    );
    const zstd_decompress = try property(rt, zlib, "zstdDecompressSync");
    const zstd_sync = try property(rt, zlib, "zstdCompressSync");
    const zstd_packed = try call_value(
        rt,
        zstd_sync,
        undefined_value,
        &.{text(rt, "hello hello hello")},
    );
    _ = try expect_thrown_code(
        rt,
        outcome_of_call(
            rt,
            zstd_decompress,
            undefined_value,
            &.{ zstd_packed, small_output },
        ),
        "ERR_BUFFER_TOO_LARGE",
    );
    const create_gzip = try property(rt, zlib, "createGzip");
    const bad_level = make_options(rt, &.{.{ .name = "level", .value = number(10) }});
    _ = try expect_thrown_name_code(
        rt,
        outcome_of_call(rt, create_gzip, undefined_value, &.{bad_level}),
        "RangeError",
        "ERR_OUT_OF_RANGE",
    );
    const gzip_class = try property(rt, zlib, "Gzip");
    const construct_outcome = test_runtime.outcome_of(
        rt,
        function.construct(rt, gzip_class, &.{bad_level}, gzip_class),
    );
    _ = try expect_thrown_name_code(rt, construct_outcome, "RangeError", "ERR_OUT_OF_RANGE");
}

test "string, Buffer, typed array, DataView and ArrayBuffer inputs work" {
    //
    // The data argument takes each byte form node takes, a view at an
    // offset reads only its window, and text outside ASCII round
    // trips as UTF-8 bytes.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const zlib = modules.export_of("node:zlib", "default");
    const buffer_class = modules.export_of("node:buffer", "Buffer");
    const deflate_sync = try property(rt, zlib, "deflateSync");
    const inflate_sync = try property(rt, zlib, "inflateSync");
    const input = "typed input typed input";
    const uint8_array = test_runtime.lookup(rt, "Uint8Array");
    const view = try function.construct(
        rt,
        uint8_array,
        &.{number(@floatFromInt(input.len))},
        uint8_array,
    );
    for (input, 0..) |byte, index| {
        try node_shared.array_set(rt, view, @intCast(index), number(@floatFromInt(byte)));
    }
    const view_packed = try call_value(rt, deflate_sync, undefined_value, &.{view});
    try expect_buffer_text(
        rt,
        try call_value(rt, inflate_sync, undefined_value, &.{view_packed}),
        input,
    );
    const array_buffer = try property(rt, view, "buffer");
    const buffer_packed = try call_value(
        rt,
        deflate_sync,
        undefined_value,
        &.{array_buffer},
    );
    try expect_buffer_text(
        rt,
        try call_value(rt, inflate_sync, undefined_value, &.{buffer_packed}),
        input,
    );
    const data_view_class = test_runtime.lookup(rt, "DataView");
    const data_view = try function.construct(
        rt,
        data_view_class,
        &.{array_buffer},
        data_view_class,
    );
    const data_view_packed = try call_value(
        rt,
        deflate_sync,
        undefined_value,
        &.{data_view},
    );
    try expect_buffer_text(
        rt,
        try call_value(rt, inflate_sync, undefined_value, &.{data_view_packed}),
        input,
    );
    const padded = try buffer_of_text(rt, buffer_class, "xxhello hello helloyy");
    const window = try method(rt, padded, "subarray", &.{ number(2), number(19) });
    const window_packed = try call_value(rt, deflate_sync, undefined_value, &.{window});
    try expect_buffer_text(
        rt,
        try call_value(rt, inflate_sync, undefined_value, &.{window_packed}),
        "hello hello hello",
    );
    const alloc = try method(rt, buffer_class, "alloc", &.{number(4)});
    try expect_buffer_bytes(rt, buffer_class, alloc, &.{ 0, 0, 0, 0 });
    const alloc_packed = try call_value(rt, deflate_sync, undefined_value, &.{alloc});
    try expect_buffer_bytes(
        rt,
        buffer_class,
        try call_value(rt, inflate_sync, undefined_value, &.{alloc_packed}),
        &.{ 0, 0, 0, 0 },
    );
    const unicode = string.string_from_wtf8(rt, "héllo wörld héllo");
    const unicode_packed = try call_value(rt, deflate_sync, undefined_value, &.{unicode});
    const unicode_plain = try call_value(
        rt,
        inflate_sync,
        undefined_value,
        &.{unicode_packed},
    );
    try expect_buffer_bytes(
        rt,
        buffer_class,
        unicode_plain,
        "héllo wörld héllo",
    );
    const crc32 = try property(rt, zlib, "crc32");
    const unicode_crc = try call_value(rt, crc32, undefined_value, &.{unicode});
    const bytes_crc = try call_value(rt, crc32, undefined_value, &.{unicode_plain});
    try testing.expectEqual(unicode_crc, bytes_crc);
}

//
// Makes a Uint8Array holding `bytes`, for writing to a web stream.
//
fn uint8_of_bytes(rt: *Runtime, bytes: []const u8) !Value {
    const uint8_array = test_runtime.lookup(rt, "Uint8Array");
    const made = try function.construct(
        rt,
        uint8_array,
        &.{number(@floatFromInt(bytes.len))},
        uint8_array,
    );
    for (bytes, 0..) |byte, index| {
        try node_shared.array_set(rt, made, @intCast(index), number(@floatFromInt(byte)));
    }
    return made;
}

//
// Runs a CompressionStream or DecompressionStream over one chunk:
// writes the chunk, closes the writable side, reads the readable
// side to its end, and returns the chunks joined as a Buffer.
//
fn run_web_stream(
    rt: *Runtime,
    buffer_class: Value,
    stream: Value,
    chunk: Value,
) !Value {
    const writable = try property(rt, stream, "writable");
    const writer = try method(rt, writable, "getWriter", &.{});
    const written = try method(rt, writer, "write", &.{chunk});
    _ = try expect_fulfilled(rt, written);
    const closed = try method(rt, writer, "close", &.{});
    _ = try expect_fulfilled(rt, closed);
    const readable = try property(rt, stream, "readable");
    const reader = try method(rt, readable, "getReader", &.{});
    const chunks = node_shared.make_array(rt);
    var steps: u32 = 0;
    while (steps < 100) : (steps += 1) {
        const step = try method(rt, reader, "read", &.{});
        const result = try expect_fulfilled(rt, step);
        if (try property(rt, result, "done") == true_value) {
            break;
        }
        const value = try property(rt, result, "value");
        const as_buffer = try method(rt, buffer_class, "from", &.{value});
        _ = try node_shared.array_push(rt, chunks, as_buffer);
    }
    return method(rt, buffer_class, "concat", &.{chunks});
}

test "CompressionStream and DecompressionStream round trip each format" {
    //
    // Each format node gives compresses through a CompressionStream
    // and decompresses through a DecompressionStream, the streams
    // pipe through each other from a Blob, and a format node does
    // not give, a missing format and a call without new are refused.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const buffer_class = modules.export_of("node:buffer", "Buffer");
    const compression_class = test_runtime.lookup(rt, "CompressionStream");
    const decompression_class = test_runtime.lookup(rt, "DecompressionStream");
    try expect_property_text(rt, compression_class, "name", "CompressionStream");
    try expect_property_number(rt, compression_class, "length", 1);
    try expect_property_text(rt, decompression_class, "name", "DecompressionStream");
    try expect_property_number(rt, decompression_class, "length", 1);
    const input = "web compression " ** 20;
    const formats = [_][]const u8{ "gzip", "deflate", "deflate-raw", "brotli" };
    for (formats) |format| {
        const compressor = try function.construct(
            rt,
            compression_class,
            &.{text(rt, format)},
            compression_class,
        );
        try testing.expect(try operators.instance_of(rt, compressor, compression_class));
        try testing.expect(value_module.is_object(try property(rt, compressor, "readable")));
        try testing.expect(value_module.is_object(try property(rt, compressor, "writable")));
        const compressed = try run_web_stream(
            rt,
            buffer_class,
            compressor,
            try uint8_of_bytes(rt, input),
        );
        try testing.expect(try byte_length(rt, compressed) > 0);
        if (std.mem.eql(u8, format, "gzip")) {
            try testing.expectEqual(@as(u8, 31), try byte_at(rt, compressed, 0));
            try testing.expectEqual(@as(u8, 139), try byte_at(rt, compressed, 1));
        }
        if (std.mem.eql(u8, format, "deflate")) {
            try testing.expectEqual(@as(u8, 120), try byte_at(rt, compressed, 0));
        }
        const decompressor = try function.construct(
            rt,
            decompression_class,
            &.{text(rt, format)},
            decompression_class,
        );
        try testing.expect(
            try operators.instance_of(rt, decompressor, decompression_class),
        );
        const restored = try run_web_stream(rt, buffer_class, decompressor, compressed);
        try expect_buffer_text(rt, restored, input);
    }
    const blob_class = test_runtime.lookup(rt, "Blob");
    const blob = try function.construct(
        rt,
        blob_class,
        &.{make_array_of(rt, &.{text(rt, input)})},
        blob_class,
    );
    const source = try method(rt, blob, "stream", &.{});
    const pipe_compressor = try function.construct(
        rt,
        compression_class,
        &.{text(rt, "gzip")},
        compression_class,
    );
    const compressed_stream = try method(rt, source, "pipeThrough", &.{pipe_compressor});
    const pipe_decompressor = try function.construct(
        rt,
        decompression_class,
        &.{text(rt, "gzip")},
        decompression_class,
    );
    const restored_stream = try method(
        rt,
        compressed_stream,
        "pipeThrough",
        &.{pipe_decompressor},
    );
    const reader = try method(rt, restored_stream, "getReader", &.{});
    const chunks = node_shared.make_array(rt);
    var steps: u32 = 0;
    while (steps < 100) : (steps += 1) {
        const step = try method(rt, reader, "read", &.{});
        const result = try expect_fulfilled(rt, step);
        if (try property(rt, result, "done") == true_value) {
            break;
        }
        const value = try property(rt, result, "value");
        const as_buffer = try method(rt, buffer_class, "from", &.{value});
        _ = try node_shared.array_push(rt, chunks, as_buffer);
    }
    const joined = try method(rt, buffer_class, "concat", &.{chunks});
    try expect_buffer_text(rt, joined, input);
    const bad_formats = [_]Value{
        text(rt, "zstd"),
        text(rt, ""),
        text(rt, "GZIP"),
        number(42),
        undefined_value,
        null_value,
    };
    for (bad_formats) |format| {
        const outcome = test_runtime.outcome_of(
            rt,
            function.construct(rt, compression_class, &.{format}, compression_class),
        );
        const thrown = try expect_thrown_name_code(
            rt,
            outcome,
            "TypeError",
            "ERR_INVALID_ARG_VALUE",
        );
        const message = try property(rt, thrown, "message");
        const message_text = try method(rt, message, "includes", &.{
            text(rt, "is not a valid enum value of type CompressionFormat"),
        });
        try testing.expectEqual(true_value, message_text);
        const other = test_runtime.outcome_of(
            rt,
            function.construct(rt, decompression_class, &.{format}, decompression_class),
        );
        _ = try expect_thrown_name_code(rt, other, "TypeError", "ERR_INVALID_ARG_VALUE");
    }
    const no_new = outcome_of_call(
        rt,
        compression_class,
        undefined_value,
        &.{text(rt, "gzip")},
    );
    switch (no_new) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| {
            try expect_property_text(rt, thrown, "name", "TypeError");
        },
    }
    const corrupt = try function.construct(
        rt,
        decompression_class,
        &.{text(rt, "gzip")},
        decompression_class,
    );
    const corrupt_writable = try property(rt, corrupt, "writable");
    const corrupt_writer = try method(rt, corrupt_writable, "getWriter", &.{});
    const corrupt_write = try method(
        rt,
        corrupt_writer,
        "write",
        &.{try uint8_of_bytes(rt, "not gzip data")},
    );
    _ = try expect_fulfilled(rt, corrupt_write);
    const corrupt_close = try method(rt, corrupt_writer, "close", &.{});
    const close_recorder = make_recorder(rt, "onCloseError");
    _ = try method(rt, corrupt_close, "then", &.{ undefined_value, close_recorder });
    const corrupt_readable = try property(rt, corrupt, "readable");
    const corrupt_reader = try method(rt, corrupt_readable, "getReader", &.{});
    const corrupt_read = try method(rt, corrupt_reader, "read", &.{});
    const read_recorder = make_recorder(rt, "onReadError");
    _ = try method(rt, corrupt_read, "then", &.{ undefined_value, read_recorder });
    const corrupt_writer_closed = try property(rt, corrupt_writer, "closed");
    _ = try method(rt, corrupt_writer_closed, "then", &.{ undefined_value, close_recorder });
    const corrupt_reader_closed = try property(rt, corrupt_reader, "closed");
    _ = try method(rt, corrupt_reader_closed, "then", &.{ undefined_value, read_recorder });
    try drain(rt);
    const close_calls = try call_count(rt, close_recorder);
    const read_calls = try call_count(rt, read_recorder);
    try testing.expect(close_calls + read_calls >= 1);
    if (read_calls == 1) {
        const failure = try call_element(rt, read_recorder, 0, 1);
        try expect_property_text(rt, failure, "name", "TypeError");
        try expect_property_text(rt, failure, "message", "The compressed data is corrupt");
    }
    const bad_chunk_stream = try function.construct(
        rt,
        compression_class,
        &.{text(rt, "deflate")},
        compression_class,
    );
    const bad_writable = try property(rt, bad_chunk_stream, "writable");
    const bad_writer = try method(rt, bad_writable, "getWriter", &.{});
    const bad_write = try method(rt, bad_writer, "write", &.{text(rt, "text chunk")});
    const bad_recorder = make_recorder(rt, "onBadChunk");
    _ = try method(rt, bad_write, "then", &.{ undefined_value, bad_recorder });
    const bad_writer_closed = try property(rt, bad_writer, "closed");
    _ = try method(rt, bad_writer_closed, "then", &.{ undefined_value, bad_recorder });
    const bad_readable = try property(rt, bad_chunk_stream, "readable");
    const bad_reader = try method(rt, bad_readable, "getReader", &.{});
    const bad_reader_closed = try property(rt, bad_reader, "closed");
    _ = try method(rt, bad_reader_closed, "then", &.{ undefined_value, bad_recorder });
    const bad_read = try method(rt, bad_reader, "read", &.{});
    _ = try method(rt, bad_read, "then", &.{ undefined_value, bad_recorder });
    try drain(rt);
    try testing.expect(try call_count(rt, bad_recorder) >= 1);
    const bad_failure = try call_element(rt, bad_recorder, 0, 1);
    try expect_property_text(rt, bad_failure, "name", "TypeError");
}

//
// Takes the process warning listener off and records warnings in a
// recorder instead, so the ZIP archive experimental warning is heard
// by the test and not printed. Returns the recorder.
//
fn record_zip_warnings(
    rt: *Runtime,
    modules: *node_modules_test.NativeModules,
) !Value {
    const process = modules.export_of("node:process", "default");
    _ = try method(rt, process, "removeAllListeners", &.{text(rt, "warning")});
    const recorder = make_recorder(rt, "onWarning");
    _ = try method(rt, process, "on", &.{ text(rt, "warning"), recorder });
    return recorder;
}

//
// Checks that the warning recorder heard the ZIP archive experimental
// warning exactly once.
//
fn expect_zip_warning(rt: *Runtime, recorder: Value) !void {
    try drain(rt);
    try testing.expectEqual(@as(u64, 1), try call_count(rt, recorder));
    const warning = try call_element(rt, recorder, 0, 1);
    try expect_property_text(rt, warning, "name", "ExperimentalWarning");
    const message = try property(rt, warning, "message");
    const heard = try method(rt, message, "includes", &.{
        text(rt, "The zlib ZIP archive API is an experimental feature"),
    });
    try testing.expectEqual(true_value, heard);
}

test "ZipEntry creates entries and gives their content in each form" {
    //
    // Entries are created synchronously and through a promise, with
    // a comment, mode, modified date and each method, directories and
    // symlinks hold their kinds, and the content, raw content,
    // iterators and dispose methods give what node gives.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const warnings = try record_zip_warnings(rt, &modules);
    const zlib = modules.export_of("node:zlib", "default");
    const buffer_class = modules.export_of("node:buffer", "Buffer");
    const entry_class = try property(rt, zlib, "ZipEntry");
    const create_sync = try property(rt, entry_class, "createSync");
    const date_class = test_runtime.lookup(rt, "Date");
    const modified = try function.construct(
        rt,
        date_class,
        &.{number(1700000000000)},
        date_class,
    );
    const entry_options = make_options(rt, &.{
        .{ .name = "comment", .value = text(rt, "a greeting") },
        .{ .name = "mode", .value = number(0o644) },
        .{ .name = "modified", .value = modified },
    });
    const entry = try call_value(rt, create_sync, entry_class, &.{
        text(rt, "hello.txt"),
        try buffer_of_text(rt, buffer_class, "hello hello hello"),
        entry_options,
    });
    try testing.expect(try operators.instance_of(rt, entry, entry_class));
    try expect_property_text(rt, entry, "name", "hello.txt");
    try expect_property_number(rt, entry, "size", 17);
    try expect_property_number(rt, entry, "method", 8);
    try expect_property_number(rt, entry, "mode", 0o644);
    try expect_property_text(rt, entry, "comment", "a greeting");
    try expect_property_number(rt, entry, "crc32", 3858335872);
    const compressed_size = value_module.to_number_unchecked(
        try property(rt, entry, "compressedSize"),
    );
    try testing.expect(compressed_size > 0 and compressed_size < 17);
    try expect_property_number(rt, entry, "flags", 2048);
    try testing.expectEqual(true_value, try property(rt, entry, "compressed"));
    try testing.expectEqual(true_value, try property(rt, entry, "isFile"));
    try testing.expectEqual(false_value, try property(rt, entry, "isDirectory"));
    try testing.expectEqual(false_value, try property(rt, entry, "isSymlink"));
    const name_buffer = try property(rt, entry, "nameBuffer");
    try expect_buffer_bytes(rt, buffer_class, name_buffer, "hello.txt");
    const entry_modified = try property(rt, entry, "modified");
    const modified_time = try method(rt, entry_modified, "getTime", &.{});
    try expect_number(modified_time, 1700000000000);
    try expect_buffer_text(
        rt,
        try method(rt, entry, "contentSync", &.{}),
        "hello hello hello",
    );
    // Compressed bytes can differ from node's encoder (docs/zlib.md), so
    // the raw content is checked by length against compressedSize, and by
    // contentSync above, not byte for byte.
    try testing.expectEqual(
        @as(u64, @intFromFloat(compressed_size)),
        try byte_length(rt, try method(rt, entry, "rawContentSync", &.{})),
    );
    const content_promise = try method(rt, entry, "content", &.{});
    try expect_buffer_text(
        rt,
        try expect_fulfilled(rt, content_promise),
        "hello hello hello",
    );
    const raw_promise = try method(rt, entry, "rawContent", &.{});
    const raw_value = try expect_fulfilled(rt, raw_promise);
    try testing.expectEqual(
        @as(u64, @intFromFloat(compressed_size)),
        try byte_length(rt, raw_value),
    );
    const content_iterator = try method(rt, entry, "contentIterator", &.{});
    const content_values = try async_iterator_values(rt, content_iterator);
    try testing.expectEqual(@as(u64, 1), try node_shared.array_length(rt, content_values));
    try expect_buffer_text(
        rt,
        try node_shared.array_at(rt, content_values, 0),
        "hello hello hello",
    );
    const raw_iterator = try method(rt, entry, "rawContentIterator", &.{});
    const raw_values = try async_iterator_values(rt, raw_iterator);
    try testing.expectEqual(@as(u64, 1), try node_shared.array_length(rt, raw_values));
    try testing.expectEqual(
        @as(u64, @intFromFloat(compressed_size)),
        try byte_length(rt, try node_shared.array_at(rt, raw_values, 0)),
    );
    const serialized = try call_symbol_method(rt, entry, .iterator, &.{});
    const serialized_values = try iterator_values(rt, serialized);
    try testing.expectEqual(
        @as(u64, 2),
        try node_shared.array_length(rt, serialized_values),
    );
    const header = try node_shared.array_at(rt, serialized_values, 0);
    try testing.expectEqual(@as(u64, 39), try byte_length(rt, header));
    try expect_buffer_bytes(
        rt,
        buffer_class,
        try method(rt, header, "subarray", &.{ number(0), number(4) }),
        &.{ 'P', 'K', 3, 4 },
    );
    const serialized_raw = try node_shared.array_at(rt, serialized_values, 1);
    try testing.expectEqual(
        @as(u64, @intFromFloat(compressed_size)),
        try byte_length(rt, serialized_raw),
    );
    const async_serialized = try call_symbol_method(rt, entry, .async_iterator, &.{});
    const async_values = try async_iterator_values(rt, async_serialized);
    try testing.expectEqual(@as(u64, 2), try node_shared.array_length(rt, async_values));
    const disposed = try call_symbol_method(rt, entry, .dispose, &.{});
    try testing.expectEqual(undefined_value, disposed);
    const async_disposed = try call_symbol_method(rt, entry, .async_dispose, &.{});
    try testing.expectEqual(
        undefined_value,
        try expect_fulfilled(rt, async_disposed),
    );
    const create = try property(rt, entry_class, "create");
    const created = try call_value(rt, create, entry_class, &.{
        text(rt, "async.txt"),
        try buffer_of_text(rt, buffer_class, "hi"),
    });
    const async_entry = try expect_fulfilled(rt, created);
    try expect_property_text(rt, async_entry, "name", "async.txt");
    try expect_buffer_text(
        rt,
        try method(rt, async_entry, "contentSync", &.{}),
        "hi",
    );
    const failed_create = try call_value(rt, create, entry_class, &.{
        text(rt, ""),
        try buffer_of_text(rt, buffer_class, "hi"),
    });
    _ = try expect_rejected_code(rt, failed_create, "ERR_INVALID_ARG_VALUE");
    const directory = try call_value(rt, create_sync, entry_class, &.{
        text(rt, "folder/"),
        try method(rt, buffer_class, "alloc", &.{number(0)}),
    });
    try testing.expectEqual(true_value, try property(rt, directory, "isDirectory"));
    try testing.expectEqual(false_value, try property(rt, directory, "isFile"));
    try expect_property_number(rt, directory, "mode", 0o755);
    try expect_property_number(rt, directory, "method", 0);
    try expect_property_number(rt, directory, "size", 0);
    try expect_buffer_bytes(
        rt,
        buffer_class,
        try method(rt, directory, "contentSync", &.{}),
        &.{},
    );
    const create_symlink = try property(rt, entry_class, "createSymlink");
    const link = try call_value(rt, create_symlink, entry_class, &.{
        text(rt, "link.txt"),
        text(rt, "hello.txt"),
    });
    try testing.expectEqual(true_value, try property(rt, link, "isSymlink"));
    try testing.expectEqual(false_value, try property(rt, link, "isFile"));
    try expect_property_number(rt, link, "mode", 0o777);
    try expect_property_number(rt, link, "method", 0);
    try expect_buffer_text(
        rt,
        try method(rt, link, "contentSync", &.{}),
        "hello.txt",
    );
    const store_options = make_options(rt, &.{
        .{ .name = "method", .value = text(rt, "store") },
    });
    const stored = try call_value(rt, create_sync, entry_class, &.{
        text(rt, "stored.txt"),
        try buffer_of_text(rt, buffer_class, "abc"),
        store_options,
    });
    try expect_property_number(rt, stored, "method", 0);
    try testing.expectEqual(false_value, try property(rt, stored, "compressed"));
    try expect_buffer_bytes(
        rt,
        buffer_class,
        try method(rt, stored, "rawContentSync", &.{}),
        "abc",
    );
    const deflate_options = make_options(rt, &.{
        .{ .name = "method", .value = text(rt, "deflate") },
    });
    const deflated = try call_value(rt, create_sync, entry_class, &.{
        text(rt, "deflated.txt"),
        try buffer_of_text(rt, buffer_class, "abc"),
        deflate_options,
    });
    try expect_property_number(rt, deflated, "method", 8);
    try expect_buffer_text(
        rt,
        try method(rt, deflated, "contentSync", &.{}),
        "abc",
    );
    const zstd_options = make_options(rt, &.{
        .{ .name = "method", .value = text(rt, "zstd") },
    });
    const zstd_entry = try call_value(rt, create_sync, entry_class, &.{
        text(rt, "zstd.txt"),
        try buffer_of_text(rt, buffer_class, "hello hello hello"),
        zstd_options,
    });
    try expect_property_number(rt, zstd_entry, "method", 93);
    try testing.expectEqual(true_value, try property(rt, zstd_entry, "compressed"));
    try expect_buffer_text(
        rt,
        try method(rt, zstd_entry, "contentSync", &.{}),
        "hello hello hello",
    );
    const small = try call_value(rt, create_sync, entry_class, &.{
        text(rt, "small.txt"),
        try buffer_of_text(rt, buffer_class, "hi"),
    });
    try expect_property_number(rt, small, "method", 0);
    try expect_property_number(rt, small, "mode", 0o644);
    try expect_property_text(rt, small, "comment", "");
    const hollow = try function.construct(rt, entry_class, &.{}, entry_class);
    try testing.expect(try operators.instance_of(rt, hollow, entry_class));
    switch (outcome_of_call(rt, entry_class, undefined_value, &.{})) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| {
            try expect_property_text(rt, thrown, "name", "TypeError");
            try expect_property_text(
                rt,
                thrown,
                "message",
                "Class constructor ExperimentalZipEntry cannot be invoked without 'new'",
            );
        },
    }
    _ = try expect_thrown_name_code(
        rt,
        outcome_of_call(rt, create_sync, entry_class, &.{
            text(rt, ""),
            try buffer_of_text(rt, buffer_class, "hi"),
        }),
        "TypeError",
        "ERR_INVALID_ARG_VALUE",
    );
    _ = try expect_thrown_name_code(
        rt,
        outcome_of_call(rt, create_sync, entry_class, &.{
            number(42),
            try buffer_of_text(rt, buffer_class, "hi"),
        }),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
    );
    _ = try expect_thrown_name_code(
        rt,
        outcome_of_call(rt, create_sync, entry_class, &.{
            text(rt, "a.txt"),
            text(rt, "not bytes"),
        }),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
    );
    _ = try expect_thrown_name_code(
        rt,
        outcome_of_call(rt, create_sync, entry_class, &.{
            text(rt, "folder/"),
            try buffer_of_text(rt, buffer_class, "data"),
        }),
        "TypeError",
        "ERR_INVALID_ARG_VALUE",
    );
    const bad_method = make_options(rt, &.{
        .{ .name = "method", .value = text(rt, "brotli") },
    });
    _ = try expect_thrown_name_code(
        rt,
        outcome_of_call(rt, create_sync, entry_class, &.{
            text(rt, "a.txt"),
            try buffer_of_text(rt, buffer_class, "hi"),
            bad_method,
        }),
        "TypeError",
        "ERR_INVALID_ARG_VALUE",
    );
    const bad_mode = make_options(rt, &.{.{ .name = "mode", .value = text(rt, "644") }});
    _ = try expect_thrown_name_code(
        rt,
        outcome_of_call(rt, create_sync, entry_class, &.{
            text(rt, "a.txt"),
            try buffer_of_text(rt, buffer_class, "hi"),
            bad_mode,
        }),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
    );
    const negative_mode = make_options(rt, &.{.{ .name = "mode", .value = number(-1) }});
    _ = try expect_thrown_name_code(
        rt,
        outcome_of_call(rt, create_sync, entry_class, &.{
            text(rt, "a.txt"),
            try buffer_of_text(rt, buffer_class, "hi"),
            negative_mode,
        }),
        "RangeError",
        "ERR_OUT_OF_RANGE",
    );
    const bad_comment = make_options(rt, &.{.{ .name = "comment", .value = number(42) }});
    _ = try expect_thrown_name_code(
        rt,
        outcome_of_call(rt, create_sync, entry_class, &.{
            text(rt, "a.txt"),
            try buffer_of_text(rt, buffer_class, "hi"),
            bad_comment,
        }),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
    );
    const bad_modified = make_options(rt, &.{
        .{ .name = "modified", .value = number(1700000000000) },
    });
    _ = try expect_thrown_name_code(
        rt,
        outcome_of_call(rt, create_sync, entry_class, &.{
            text(rt, "a.txt"),
            try buffer_of_text(rt, buffer_class, "hi"),
            bad_modified,
        }),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
    );
    _ = try expect_thrown_name_code(
        rt,
        outcome_of_call(rt, create_symlink, entry_class, &.{
            text(rt, "link.txt"),
            number(42),
        }),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
    );
    const max_size_options = make_options(rt, &.{
        .{ .name = "maxSize", .value = number(5) },
    });
    _ = try expect_thrown_name_code(
        rt,
        outcome_of_method(rt, entry, "contentSync", &.{max_size_options}),
        "RangeError",
        "ERR_ZIP_ENTRY_TOO_LARGE",
    );
    const large_max = make_options(rt, &.{
        .{ .name = "maxSize", .value = number(100) },
    });
    try expect_buffer_text(
        rt,
        try method(rt, entry, "contentSync", &.{large_max}),
        "hello hello hello",
    );
    const content_too_large = try method(rt, entry, "content", &.{max_size_options});
    _ = try expect_rejected_code(rt, content_too_large, "ERR_ZIP_ENTRY_TOO_LARGE");
    try expect_zip_warning(rt, warnings);
}

test "ZipBuffer reads, changes and rewrites an archive" {
    //
    // An archive written from entries reads back through ZipBuffer
    // and ZipEntry.read with its comment, entries are added, replaced,
    // deleted and cleared, the iteration forms give names, entries
    // and pairs, and the content size limit bounds entry content.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const warnings = try record_zip_warnings(rt, &modules);
    const zlib = modules.export_of("node:zlib", "default");
    const buffer_class = modules.export_of("node:buffer", "Buffer");
    const entry_class = try property(rt, zlib, "ZipEntry");
    const create_sync = try property(rt, entry_class, "createSync");
    const directory = try call_value(rt, create_sync, entry_class, &.{
        text(rt, "folder/"),
        try method(rt, buffer_class, "alloc", &.{number(0)}),
    });
    const entry_options = make_options(rt, &.{
        .{ .name = "comment", .value = text(rt, "a greeting") },
        .{ .name = "mode", .value = number(0o644) },
    });
    const entry = try call_value(rt, create_sync, entry_class, &.{
        text(rt, "hello.txt"),
        try buffer_of_text(rt, buffer_class, "hello hello hello"),
        entry_options,
    });
    const create_symlink = try property(rt, entry_class, "createSymlink");
    const link = try call_value(rt, create_symlink, entry_class, &.{
        text(rt, "link.txt"),
        text(rt, "hello.txt"),
    });
    const create_archive_sync = try property(rt, zlib, "createZipArchiveSync");
    const archive_options = make_options(rt, &.{
        .{ .name = "comment", .value = text(rt, "archive comment") },
    });
    const entries = make_array_of(rt, &.{ directory, entry, link });
    const chunks_iterator = try call_value(
        rt,
        create_archive_sync,
        undefined_value,
        &.{ entries, archive_options },
    );
    const chunks = try iterator_values(rt, chunks_iterator);
    try testing.expect(try node_shared.array_length(rt, chunks) >= 2);
    const archive = try method(rt, buffer_class, "concat", &.{chunks});
    try expect_buffer_bytes(
        rt,
        buffer_class,
        try method(rt, archive, "subarray", &.{ number(0), number(4) }),
        &.{ 'P', 'K', 3, 4 },
    );
    const buffer_archive_class = try property(rt, zlib, "ZipBuffer");
    const archive_buffer = try function.construct(
        rt,
        buffer_archive_class,
        &.{archive},
        buffer_archive_class,
    );
    try testing.expect(
        try operators.instance_of(rt, archive_buffer, buffer_archive_class),
    );
    try expect_property_number(rt, archive_buffer, "size", 3);
    try expect_property_text(rt, archive_buffer, "comment", "archive comment");
    try testing.expectEqual(true_value, try property(rt, archive_buffer, "writable"));
    const keys_iterator = try method(rt, archive_buffer, "keys", &.{});
    const keys = try iterator_values(rt, keys_iterator);
    try testing.expectEqual(@as(u64, 3), try node_shared.array_length(rt, keys));
    try expect_text(rt, try node_shared.array_at(rt, keys, 0), "folder/");
    try expect_text(rt, try node_shared.array_at(rt, keys, 1), "hello.txt");
    try expect_text(rt, try node_shared.array_at(rt, keys, 2), "link.txt");
    const values_iterator = try method(rt, archive_buffer, "values", &.{});
    const values = try iterator_values(rt, values_iterator);
    try testing.expectEqual(@as(u64, 3), try node_shared.array_length(rt, values));
    try expect_property_text(rt, try node_shared.array_at(rt, values, 1), "name", "hello.txt");
    const pairs_iterator = try method(rt, archive_buffer, "entries", &.{});
    const pairs = try iterator_values(rt, pairs_iterator);
    try testing.expectEqual(@as(u64, 3), try node_shared.array_length(rt, pairs));
    const first_pair = try node_shared.array_at(rt, pairs, 0);
    try expect_text(rt, try node_shared.array_at(rt, first_pair, 0), "folder/");
    try expect_property_text(
        rt,
        try node_shared.array_at(rt, first_pair, 1),
        "name",
        "folder/",
    );
    const symbol_iterator = try call_symbol_method(rt, archive_buffer, .iterator, &.{});
    const symbol_pairs = try iterator_values(rt, symbol_iterator);
    try testing.expectEqual(@as(u64, 3), try node_shared.array_length(rt, symbol_pairs));
    const for_each_recorder = make_recorder(rt, "forEachEntry");
    _ = try method(rt, archive_buffer, "forEach", &.{for_each_recorder});
    try testing.expectEqual(@as(u64, 3), try call_count(rt, for_each_recorder));
    try expect_property_text(
        rt,
        try call_element(rt, for_each_recorder, 1, 1),
        "name",
        "hello.txt",
    );
    try expect_text(rt, try call_element(rt, for_each_recorder, 1, 2), "hello.txt");
    try testing.expectEqual(
        archive_buffer,
        try call_element(rt, for_each_recorder, 1, 3),
    );
    _ = try expect_thrown_name_code(
        rt,
        outcome_of_method(rt, archive_buffer, "forEach", &.{number(42)}),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
    );
    try testing.expectEqual(
        true_value,
        try method(rt, archive_buffer, "has", &.{text(rt, "hello.txt")}),
    );
    try testing.expectEqual(
        false_value,
        try method(rt, archive_buffer, "has", &.{text(rt, "missing.txt")}),
    );
    const held_entry = try method(rt, archive_buffer, "get", &.{text(rt, "hello.txt")});
    try expect_buffer_text(
        rt,
        try method(rt, held_entry, "contentSync", &.{}),
        "hello hello hello",
    );
    try expect_property_text(rt, held_entry, "comment", "a greeting");
    const missing = try expect_thrown_code(
        rt,
        outcome_of_method(rt, archive_buffer, "get", &.{text(rt, "missing.txt")}),
        "ERR_ZIP_ENTRY_NOT_FOUND",
    );
    try expect_property_text(
        rt,
        missing,
        "message",
        "no such entry \"missing.txt\" in the archive",
    );
    _ = try expect_thrown_name_code(
        rt,
        outcome_of_method(rt, archive_buffer, "get", &.{number(42)}),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
    );
    _ = try expect_thrown_name_code(
        rt,
        outcome_of_method(rt, archive_buffer, "has", &.{null_value}),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
    );
    const read = try property(rt, entry_class, "read");
    const read_iterator = try call_value(rt, read, entry_class, &.{archive});
    const read_entries = try iterator_values(rt, read_iterator);
    try testing.expectEqual(@as(u64, 3), try node_shared.array_length(rt, read_entries));
    try expect_property_text(
        rt,
        try node_shared.array_at(rt, read_entries, 0),
        "name",
        "folder/",
    );
    try expect_buffer_text(
        rt,
        try method(
            rt,
            try node_shared.array_at(rt, read_entries, 1),
            "contentSync",
            &.{},
        ),
        "hello hello hello",
    );
    try expect_buffer_text(
        rt,
        try method(
            rt,
            try node_shared.array_at(rt, read_entries, 2),
            "contentSync",
            &.{},
        ),
        "hello.txt",
    );
    const added = try method(rt, archive_buffer, "addSync", &.{
        text(rt, "added.txt"),
        try buffer_of_text(rt, buffer_class, "added later"),
    });
    try expect_property_text(rt, added, "name", "added.txt");
    try expect_property_number(rt, archive_buffer, "size", 4);
    const replaced = try method(rt, archive_buffer, "addSync", &.{
        text(rt, "added.txt"),
        try buffer_of_text(rt, buffer_class, "replaced content"),
    });
    try expect_property_number(rt, archive_buffer, "size", 4);
    try expect_buffer_text(
        rt,
        try method(rt, replaced, "contentSync", &.{}),
        "replaced content",
    );
    const add_promise = try method(rt, archive_buffer, "add", &.{
        text(rt, "async.txt"),
        try buffer_of_text(rt, buffer_class, "async data"),
    });
    const async_added = try expect_fulfilled(rt, add_promise);
    try expect_property_text(rt, async_added, "name", "async.txt");
    try expect_property_number(rt, archive_buffer, "size", 5);
    const extra = try call_value(rt, create_sync, entry_class, &.{
        text(rt, "entry2.txt"),
        try buffer_of_text(rt, buffer_class, "two"),
    });
    const entry_added = try method(rt, archive_buffer, "addEntry", &.{extra});
    try testing.expectEqual(extra, entry_added);
    try expect_property_number(rt, archive_buffer, "size", 6);
    _ = try expect_thrown_name_code(
        rt,
        outcome_of_method(rt, archive_buffer, "addSync", &.{
            text(rt, "bad.txt"),
            text(rt, "not bytes"),
        }),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
    );
    const bad_add = try method(rt, archive_buffer, "add", &.{
        text(rt, "bad.txt"),
        text(rt, "not bytes"),
    });
    _ = try expect_rejected_code(rt, bad_add, "ERR_INVALID_ARG_TYPE");
    try testing.expectEqual(
        true_value,
        try method(rt, archive_buffer, "delete", &.{text(rt, "added.txt")}),
    );
    try testing.expectEqual(
        false_value,
        try method(rt, archive_buffer, "delete", &.{text(rt, "added.txt")}),
    );
    try expect_property_number(rt, archive_buffer, "size", 5);
    const rewritten = try method(rt, archive_buffer, "toBufferSync", &.{});
    const rewritten_buffer = try function.construct(
        rt,
        buffer_archive_class,
        &.{rewritten},
        buffer_archive_class,
    );
    try expect_property_number(rt, rewritten_buffer, "size", 5);
    try expect_property_text(rt, rewritten_buffer, "comment", "archive comment");
    try testing.expectEqual(
        true_value,
        try method(rt, rewritten_buffer, "has", &.{text(rt, "async.txt")}),
    );
    const commented = try method(
        rt,
        archive_buffer,
        "toBufferSync",
        &.{text(rt, "new comment")},
    );
    const commented_buffer = try function.construct(
        rt,
        buffer_archive_class,
        &.{commented},
        buffer_archive_class,
    );
    try expect_property_text(rt, commented_buffer, "comment", "new comment");
    const to_buffer_promise = try method(rt, archive_buffer, "toBuffer", &.{});
    const to_buffer_value = try expect_fulfilled(rt, to_buffer_promise);
    const is_buffer = try method(rt, buffer_class, "isBuffer", &.{to_buffer_value});
    try testing.expectEqual(true_value, is_buffer);
    const object_global = test_runtime.lookup(rt, "Object");
    const object_prototype = try property(rt, object_global, "prototype");
    const to_string = try property(rt, object_prototype, "toString");
    const tag_text = try call_value(rt, to_string, archive_buffer, &.{});
    try expect_text(rt, tag_text, "[object ZipBuffer]");
    const get_max = try property(rt, zlib, "getMaxZipContentSize");
    const set_max = try property(rt, zlib, "setMaxZipContentSize");
    try expect_number(
        try call_value(rt, get_max, undefined_value, &.{}),
        268435456,
    );
    _ = try call_value(rt, set_max, undefined_value, &.{number(5)});
    try expect_number(try call_value(rt, get_max, undefined_value, &.{}), 5);
    _ = try expect_thrown_name_code(
        rt,
        outcome_of_method(rt, entry, "contentSync", &.{}),
        "RangeError",
        "ERR_ZIP_ENTRY_TOO_LARGE",
    );
    const raw_under_limit = try method(rt, entry, "rawContentSync", &.{
        make_options(rt, &.{.{ .name = "maxSize", .value = number(100) }}),
    });
    try testing.expectEqual(
        @as(u64, @intFromFloat(value_module.to_number_unchecked(
            try property(rt, entry, "compressedSize"),
        ))),
        try byte_length(rt, raw_under_limit),
    );
    _ = try call_value(rt, set_max, undefined_value, &.{number(268435456)});
    try expect_number(
        try call_value(rt, get_max, undefined_value, &.{}),
        268435456,
    );
    try expect_buffer_text(
        rt,
        try method(rt, entry, "contentSync", &.{}),
        "hello hello hello",
    );
    const bad_sizes = [_]struct { value: Value, name: []const u8, code: []const u8 }{
        .{ .value = text(rt, "5"), .name = "TypeError", .code = "ERR_INVALID_ARG_TYPE" },
        .{ .value = number(-1), .name = "RangeError", .code = "ERR_OUT_OF_RANGE" },
        .{ .value = number(1.5), .name = "RangeError", .code = "ERR_OUT_OF_RANGE" },
        .{
            .value = number(std.math.nan(f64)),
            .name = "RangeError",
            .code = "ERR_OUT_OF_RANGE",
        },
        .{
            .value = number(std.math.inf(f64)),
            .name = "RangeError",
            .code = "ERR_OUT_OF_RANGE",
        },
    };
    for (bad_sizes) |case| {
        _ = try expect_thrown_name_code(
            rt,
            outcome_of_call(rt, set_max, undefined_value, &.{case.value}),
            case.name,
            case.code,
        );
    }
    try expect_number(
        try call_value(rt, get_max, undefined_value, &.{}),
        268435456,
    );
    _ = try method(rt, archive_buffer, "clear", &.{});
    try expect_property_number(rt, archive_buffer, "size", 0);
    const cleared_archive = try method(rt, archive_buffer, "toBufferSync", &.{});
    const cleared_buffer = try function.construct(
        rt,
        buffer_archive_class,
        &.{cleared_archive},
        buffer_archive_class,
    );
    try expect_property_number(rt, cleared_buffer, "size", 0);
    const disposable = try function.construct(
        rt,
        buffer_archive_class,
        &.{archive},
        buffer_archive_class,
    );
    try expect_property_number(rt, disposable, "size", 3);
    _ = try call_symbol_method(rt, disposable, .dispose, &.{});
    try expect_property_number(rt, disposable, "size", 0);
    const invalid = test_runtime.outcome_of(
        rt,
        function.construct(
            rt,
            buffer_archive_class,
            &.{try buffer_of_text(rt, buffer_class, "junk data")},
            buffer_archive_class,
        ),
    );
    _ = try expect_thrown_code(rt, invalid, "ERR_ZIP_INVALID_ARCHIVE");
    const wrong_type = test_runtime.outcome_of(
        rt,
        function.construct(
            rt,
            buffer_archive_class,
            &.{text(rt, "archive")},
            buffer_archive_class,
        ),
    );
    _ = try expect_thrown_name_code(
        rt,
        wrong_type,
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
    );
    switch (outcome_of_call(rt, buffer_archive_class, undefined_value, &.{archive})) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| {
            try expect_property_text(rt, thrown, "name", "TypeError");
        },
    }
    const bad_read_iterator = try call_value(rt, read, entry_class, &.{
        try buffer_of_text(rt, buffer_class, "junk"),
    });
    _ = try expect_thrown_code(
        rt,
        outcome_of_method(rt, bad_read_iterator, "next", &.{}),
        "ERR_ZIP_INVALID_ARCHIVE",
    );
    try expect_zip_warning(rt, warnings);
}

test "createZipArchive gives a readable archive and refuses bad entries" {
    //
    // The asynchronous archive form gives a Readable holding the
    // archive bytes with its comment, an empty entry list gives an
    // empty archive, and a value that is not an entry errors the
    // readable or throws in the synchronous form.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const warnings = try record_zip_warnings(rt, &modules);
    const zlib = modules.export_of("node:zlib", "default");
    const buffer_class = modules.export_of("node:buffer", "Buffer");
    const entry_class = try property(rt, zlib, "ZipEntry");
    const create_sync = try property(rt, entry_class, "createSync");
    const entry = try call_value(rt, create_sync, entry_class, &.{
        text(rt, "hello.txt"),
        try buffer_of_text(rt, buffer_class, "hello hello hello"),
    });
    const create_archive = try property(rt, zlib, "createZipArchive");
    const archive_options = make_options(rt, &.{
        .{ .name = "comment", .value = text(rt, "async comment") },
    });
    const readable = try call_value(rt, create_archive, undefined_value, &.{
        make_array_of(rt, &.{entry}),
        archive_options,
    });
    const readable_class = modules.export_of("node:stream", "Readable");
    try testing.expect(try operators.instance_of(rt, readable, readable_class));
    const archive = try collect_readable(rt, buffer_class, readable);
    const buffer_archive_class = try property(rt, zlib, "ZipBuffer");
    const archive_buffer = try function.construct(
        rt,
        buffer_archive_class,
        &.{archive},
        buffer_archive_class,
    );
    try expect_property_number(rt, archive_buffer, "size", 1);
    try expect_property_text(rt, archive_buffer, "comment", "async comment");
    const held = try method(rt, archive_buffer, "get", &.{text(rt, "hello.txt")});
    try expect_buffer_text(
        rt,
        try method(rt, held, "contentSync", &.{}),
        "hello hello hello",
    );
    const string_comment = try call_value(rt, create_archive, undefined_value, &.{
        make_array_of(rt, &.{entry}),
        text(rt, "string comment"),
    });
    const string_archive = try collect_readable(rt, buffer_class, string_comment);
    const string_buffer = try function.construct(
        rt,
        buffer_archive_class,
        &.{string_archive},
        buffer_archive_class,
    );
    try expect_property_text(rt, string_buffer, "comment", "string comment");
    const create_archive_sync = try property(rt, zlib, "createZipArchiveSync");
    const empty_iterator = try call_value(
        rt,
        create_archive_sync,
        undefined_value,
        &.{make_array_of(rt, &.{})},
    );
    const empty_chunks = try iterator_values(rt, empty_iterator);
    const empty_archive = try method(rt, buffer_class, "concat", &.{empty_chunks});
    try testing.expectEqual(@as(u64, 22), try byte_length(rt, empty_archive));
    const empty_buffer = try function.construct(
        rt,
        buffer_archive_class,
        &.{empty_archive},
        buffer_archive_class,
    );
    try expect_property_number(rt, empty_buffer, "size", 0);
    try expect_property_text(rt, empty_buffer, "comment", "");
    _ = try expect_thrown_name_code(
        rt,
        outcome_of_call(rt, create_archive_sync, undefined_value, &.{
            make_array_of(rt, &.{number(42)}),
        }),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
    );
    switch (outcome_of_call(rt, create_archive_sync, undefined_value, &.{number(42)})) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| {
            try expect_property_text(rt, thrown, "name", "TypeError");
            try expect_property_text(rt, thrown, "message", "entries is not iterable");
        },
    }
    const bad_readable = try call_value(rt, create_archive, undefined_value, &.{
        make_array_of(rt, &.{number(42)}),
    });
    const on_error = make_recorder(rt, "onArchiveError");
    _ = try method(rt, bad_readable, "on", &.{ text(rt, "error"), on_error });
    const on_data = make_recorder(rt, "onArchiveData");
    _ = try method(rt, bad_readable, "on", &.{ text(rt, "data"), on_data });
    try drain(rt);
    try testing.expectEqual(@as(u64, 1), try call_count(rt, on_error));
    const failure = try call_element(rt, on_error, 0, 1);
    try expect_property_text(rt, failure, "code", "ERR_INVALID_ARG_TYPE");
    try expect_zip_warning(rt, warnings);
}

test "ZipFile opens an archive file and zipFiles archives named files" {
    //
    // zipFiles archives files from disk, ZipFile opens the archive
    // read-only and writable, its asynchronous forms give promises of
    // entries, mutations write through when writable, and compact,
    // stream, close and the dispose methods run.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const warnings = try record_zip_warnings(rt, &modules);
    const zlib = modules.export_of("node:zlib", "default");
    const buffer_class = modules.export_of("node:buffer", "Buffer");
    const fs = modules.export_of("node:fs", "default");
    var temporary = testing.tmpDir(.{});
    defer temporary.cleanup();
    var directory_buffer: [256]u8 = undefined;
    const directory = try std.fmt.bufPrint(
        &directory_buffer,
        ".zig-cache/tmp/{s}",
        .{temporary.sub_path},
    );
    var source_buffer: [192]u8 = undefined;
    const source_path = try std.fmt.bufPrint(
        &source_buffer,
        "{s}/source.txt",
        .{directory},
    );
    _ = try method(rt, fs, "writeFileSync", &.{
        text(rt, source_path),
        text(rt, "file content file content"),
    });
    var second_buffer: [192]u8 = undefined;
    const second_path = try std.fmt.bufPrint(
        &second_buffer,
        "{s}/second.txt",
        .{directory},
    );
    _ = try method(rt, fs, "writeFileSync", &.{
        text(rt, second_path),
        text(rt, "second file"),
    });
    const zip_files = try property(rt, zlib, "zipFiles");
    const pairs = make_array_of(rt, &.{
        make_array_of(rt, &.{ text(rt, source_path), text(rt, "source.txt") }),
        make_array_of(rt, &.{ text(rt, second_path), text(rt, "nested/second.txt") }),
    });
    const zip_options = make_options(rt, &.{
        .{ .name = "comment", .value = text(rt, "from files") },
    });
    const readable = try call_value(rt, zip_files, undefined_value, &.{ pairs, zip_options });
    const archive = try collect_readable(rt, buffer_class, readable);
    var archive_buffer_path: [192]u8 = undefined;
    const archive_path = try std.fmt.bufPrint(
        &archive_buffer_path,
        "{s}/archive.zip",
        .{directory},
    );
    _ = try method(rt, fs, "writeFileSync", &.{ text(rt, archive_path), archive });
    const file_class = try property(rt, zlib, "ZipFile");
    const open_sync = try property(rt, file_class, "openSync");
    const file = try call_value(rt, open_sync, file_class, &.{text(rt, archive_path)});
    try testing.expect(try operators.instance_of(rt, file, file_class));
    try expect_property_number(rt, file, "size", 2);
    try expect_property_text(rt, file, "comment", "from files");
    try testing.expectEqual(false_value, try property(rt, file, "writable"));
    try testing.expectEqual(
        true_value,
        try method(rt, file, "has", &.{text(rt, "source.txt")}),
    );
    const held_sync = try method(rt, file, "getSync", &.{text(rt, "source.txt")});
    try expect_buffer_text(
        rt,
        try method(rt, held_sync, "contentSync", &.{}),
        "file content file content",
    );
    const get_promise = try method(rt, file, "get", &.{text(rt, "nested/second.txt")});
    const held_async = try expect_fulfilled(rt, get_promise);
    try expect_buffer_text(
        rt,
        try method(rt, held_async, "contentSync", &.{}),
        "second file",
    );
    const missing_promise = try method(rt, file, "get", &.{text(rt, "missing.txt")});
    _ = try expect_rejected_code(rt, missing_promise, "ERR_ZIP_ENTRY_NOT_FOUND");
    _ = try expect_thrown_code(
        rt,
        outcome_of_method(rt, file, "getSync", &.{text(rt, "missing.txt")}),
        "ERR_ZIP_ENTRY_NOT_FOUND",
    );
    const keys = try iterator_values(rt, try method(rt, file, "keys", &.{}));
    try testing.expectEqual(@as(u64, 2), try node_shared.array_length(rt, keys));
    try expect_text(rt, try node_shared.array_at(rt, keys, 0), "source.txt");
    try expect_text(rt, try node_shared.array_at(rt, keys, 1), "nested/second.txt");
    const values_sync = try iterator_values(rt, try method(rt, file, "valuesSync", &.{}));
    try testing.expectEqual(@as(u64, 2), try node_shared.array_length(rt, values_sync));
    const values_async = try iterator_values(rt, try method(rt, file, "values", &.{}));
    try testing.expectEqual(@as(u64, 2), try node_shared.array_length(rt, values_async));
    const first_value = try expect_fulfilled(
        rt,
        try node_shared.array_at(rt, values_async, 0),
    );
    try expect_property_text(rt, first_value, "name", "source.txt");
    const entries_sync = try iterator_values(rt, try method(rt, file, "entriesSync", &.{}));
    try testing.expectEqual(@as(u64, 2), try node_shared.array_length(rt, entries_sync));
    const entries_async = try iterator_values(rt, try method(rt, file, "entries", &.{}));
    const first_async_pair = try node_shared.array_at(rt, entries_async, 0);
    try expect_text(rt, try node_shared.array_at(rt, first_async_pair, 0), "source.txt");
    const first_async_entry = try expect_fulfilled(
        rt,
        try node_shared.array_at(rt, first_async_pair, 1),
    );
    try expect_property_text(rt, first_async_entry, "name", "source.txt");
    const symbol_pairs = try iterator_values(
        rt,
        try call_symbol_method(rt, file, .iterator, &.{}),
    );
    try testing.expectEqual(@as(u64, 2), try node_shared.array_length(rt, symbol_pairs));
    const async_iterator = try call_symbol_method(rt, file, .async_iterator, &.{});
    const async_entries = try async_iterator_values(rt, async_iterator);
    try testing.expectEqual(@as(u64, 2), try node_shared.array_length(rt, async_entries));
    try expect_property_text(
        rt,
        try node_shared.array_at(rt, async_entries, 1),
        "name",
        "nested/second.txt",
    );
    const for_each_sync = make_recorder(rt, "forEachSyncEntry");
    _ = try method(rt, file, "forEachSync", &.{for_each_sync});
    try testing.expectEqual(@as(u64, 2), try call_count(rt, for_each_sync));
    try expect_text(rt, try call_element(rt, for_each_sync, 0, 2), "source.txt");
    const for_each_async = make_recorder(rt, "forEachEntry");
    _ = try method(rt, file, "forEach", &.{for_each_async});
    try testing.expectEqual(@as(u64, 2), try call_count(rt, for_each_async));
    const for_each_entry = try expect_fulfilled(
        rt,
        try call_element(rt, for_each_async, 0, 1),
    );
    try expect_property_text(rt, for_each_entry, "name", "source.txt");
    const stream_promise = try method(rt, file, "stream", &.{text(rt, "source.txt")});
    const entry_stream = try expect_fulfilled(rt, stream_promise);
    const streamed = try collect_readable(rt, buffer_class, entry_stream);
    try expect_buffer_text(rt, streamed, "file content file content");
    const missing_stream = try method(rt, file, "stream", &.{text(rt, "missing.txt")});
    _ = try expect_rejected_code(rt, missing_stream, "ERR_ZIP_ENTRY_NOT_FOUND");
    _ = try expect_thrown_name_code(
        rt,
        outcome_of_method(rt, file, "addSync", &.{
            text(rt, "added.txt"),
            try buffer_of_text(rt, buffer_class, "added"),
        }),
        "TypeError",
        "ERR_ZIP_NOT_WRITABLE",
    );
    const bad_add = try method(rt, file, "add", &.{
        text(rt, "added.txt"),
        try buffer_of_text(rt, buffer_class, "added"),
    });
    _ = try expect_rejected_code(rt, bad_add, "ERR_ZIP_NOT_WRITABLE");
    _ = try expect_thrown_name_code(
        rt,
        outcome_of_method(rt, file, "deleteSync", &.{text(rt, "source.txt")}),
        "TypeError",
        "ERR_ZIP_NOT_WRITABLE",
    );
    const compacted = try method(rt, file, "compactSync", &.{});
    const buffer_archive_class = try property(rt, zlib, "ZipBuffer");
    const compacted_buffer = try function.construct(
        rt,
        buffer_archive_class,
        &.{compacted},
        buffer_archive_class,
    );
    try expect_property_number(rt, compacted_buffer, "size", 2);
    try expect_property_text(rt, compacted_buffer, "comment", "from files");
    const compact_readable = try method(
        rt,
        file,
        "compact",
        &.{text(rt, "compacted comment")},
    );
    const compact_archive = try collect_readable(rt, buffer_class, compact_readable);
    const compact_buffer = try function.construct(
        rt,
        buffer_archive_class,
        &.{compact_archive},
        buffer_archive_class,
    );
    try expect_property_text(rt, compact_buffer, "comment", "compacted comment");
    _ = try expect_thrown_name_code(
        rt,
        outcome_of_method(rt, file, "compactSync", &.{number(42)}),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
    );
    const object_global = test_runtime.lookup(rt, "Object");
    const object_prototype = try property(rt, object_global, "prototype");
    const to_string = try property(rt, object_prototype, "toString");
    try expect_text(rt, try call_value(rt, to_string, file, &.{}), "[object ZipFile]");
    _ = try method(rt, file, "closeSync", &.{});
    const close_promise = try method(rt, file, "close", &.{});
    try testing.expectEqual(undefined_value, try expect_fulfilled(rt, close_promise));
    const open = try property(rt, file_class, "open");
    const writable_options = make_options(rt, &.{
        .{ .name = "writable", .value = true_value },
    });
    const opened = try call_value(rt, open, file_class, &.{
        text(rt, archive_path),
        writable_options,
    });
    const writable_file = try expect_fulfilled(rt, opened);
    try testing.expectEqual(true_value, try property(rt, writable_file, "writable"));
    const added = try method(rt, writable_file, "addSync", &.{
        text(rt, "added.txt"),
        try buffer_of_text(rt, buffer_class, "added later"),
    });
    try expect_property_text(rt, added, "name", "added.txt");
    try expect_property_number(rt, writable_file, "size", 3);
    const entry_class = try property(rt, zlib, "ZipEntry");
    const create_sync = try property(rt, entry_class, "createSync");
    const extra = try call_value(rt, create_sync, entry_class, &.{
        text(rt, "extra.txt"),
        try buffer_of_text(rt, buffer_class, "extra"),
    });
    const added_entry = try method(rt, writable_file, "addEntrySync", &.{extra});
    try testing.expectEqual(extra, added_entry);
    const another = try call_value(rt, create_sync, entry_class, &.{
        text(rt, "another.txt"),
        try buffer_of_text(rt, buffer_class, "another"),
    });
    const add_entry_promise = try method(rt, writable_file, "addEntry", &.{another});
    const another_added = try expect_fulfilled(rt, add_entry_promise);
    try testing.expectEqual(another, another_added);
    try expect_property_number(rt, writable_file, "size", 5);
    const delete_promise = try method(
        rt,
        writable_file,
        "delete",
        &.{text(rt, "another.txt")},
    );
    try testing.expectEqual(true_value, try expect_fulfilled(rt, delete_promise));
    try testing.expectEqual(
        true_value,
        try method(rt, writable_file, "deleteSync", &.{text(rt, "extra.txt")}),
    );
    try expect_property_number(rt, writable_file, "size", 3);
    const reopened = try call_value(rt, open_sync, file_class, &.{text(rt, archive_path)});
    try expect_property_number(rt, reopened, "size", 3);
    try testing.expectEqual(
        true_value,
        try method(rt, reopened, "has", &.{text(rt, "added.txt")}),
    );
    const disposed = try call_symbol_method(rt, reopened, .dispose, &.{});
    try testing.expectEqual(undefined_value, disposed);
    const async_disposed = try call_symbol_method(rt, writable_file, .async_dispose, &.{});
    try testing.expectEqual(undefined_value, try expect_fulfilled(rt, async_disposed));
    var missing_buffer: [192]u8 = undefined;
    const missing_path = try std.fmt.bufPrint(
        &missing_buffer,
        "{s}/missing.zip",
        .{directory},
    );
    const missing_outcome = outcome_of_call(rt, open_sync, file_class, &.{
        text(rt, missing_path),
    });
    switch (missing_outcome) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| {
            try expect_property_text(rt, thrown, "code", "ENOENT");
        },
    }
    const missing_open = try call_value(rt, open, file_class, &.{text(rt, missing_path)});
    _ = try expect_rejected_code(rt, missing_open, "ENOENT");
    _ = try expect_thrown_name_code(
        rt,
        outcome_of_call(rt, open_sync, file_class, &.{number(42)}),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
    );
    switch (outcome_of_call(rt, file_class, undefined_value, &.{})) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| {
            try expect_property_text(rt, thrown, "name", "TypeError");
        },
    }
    const hollow_outcome = test_runtime.outcome_of(
        rt,
        function.construct(rt, file_class, &.{}, file_class),
    );
    switch (hollow_outcome) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| {
            try expect_property_text(rt, thrown, "name", "TypeError");
        },
    }
    const bad_pairs = make_array_of(rt, &.{
        make_array_of(rt, &.{ text(rt, missing_path), text(rt, "missing.txt") }),
    });
    const bad_readable = try call_value(rt, zip_files, undefined_value, &.{bad_pairs});
    const on_error = make_recorder(rt, "onZipFilesError");
    _ = try method(rt, bad_readable, "on", &.{ text(rt, "error"), on_error });
    const on_data = make_recorder(rt, "onZipFilesData");
    _ = try method(rt, bad_readable, "on", &.{ text(rt, "data"), on_data });
    try drain(rt);
    try testing.expectEqual(@as(u64, 1), try call_count(rt, on_error));
    const failure = try call_element(rt, on_error, 0, 1);
    try expect_property_text(rt, failure, "code", "ENOENT");
    const not_iterable = try call_value(rt, zip_files, undefined_value, &.{number(42)});
    const on_type_error = make_recorder(rt, "onZipFilesTypeError");
    _ = try method(rt, not_iterable, "on", &.{ text(rt, "error"), on_type_error });
    _ = try method(rt, not_iterable, "on", &.{ text(rt, "data"), on_data });
    try drain(rt);
    try testing.expectEqual(@as(u64, 1), try call_count(rt, on_type_error));
    const type_failure = try call_element(rt, on_type_error, 0, 1);
    try expect_property_text(rt, type_failure, "name", "TypeError");
    _ = test_runtime.outcome_of(
        rt,
        method(rt, fs, "unlinkSync", &.{text(rt, archive_path)}),
    );
    _ = test_runtime.outcome_of(
        rt,
        method(rt, fs, "unlinkSync", &.{text(rt, source_path)}),
    );
    _ = test_runtime.outcome_of(
        rt,
        method(rt, fs, "unlinkSync", &.{text(rt, second_path)}),
    );
    _ = test_runtime.outcome_of(
        rt,
        method(rt, fs, "rmdirSync", &.{text(rt, directory)}),
    );
    try expect_zip_warning(rt, warnings);
}

//
// An async iterator next body: gives a promise of the next held value,
// or of a done result at the end of the held values.
//
fn async_source_next_body(
    rt: *Runtime,
    call: *const define.NativeCall,
) runtime_state.Thrown!Value {
    const held = define.slots_of(call.callee)[0];
    const values = try node_shared.state_get(rt, held, "values");
    const index = try node_shared.state_get(rt, held, "index");
    const at = value_module.to_number_unchecked(index);
    const count = try node_shared.array_length(rt, values);
    const result = object.create_plain_object(rt);
    if (at >= @as(f64, @floatFromInt(count))) {
        node_shared.define_data(rt, result, "value", undefined_value, 7);
        node_shared.define_data(rt, result, "done", true_value, 7);
    } else {
        const value = try node_shared.array_at(rt, values, @intFromFloat(at));
        node_shared.define_data(rt, result, "value", value, 7);
        node_shared.define_data(rt, result, "done", false_value, 7);
        node_shared.state_set(rt, held, "index", number(at + 1));
    }
    const promise_global = test_runtime.lookup(rt, "Promise");
    return method(rt, promise_global, "resolve", &.{result});
}

//
// A Symbol.asyncIterator body: gives an iterator over the held values
// of the source it was made for.
//
fn async_source_iterator_body(
    rt: *Runtime,
    call: *const define.NativeCall,
) runtime_state.Thrown!Value {
    const held = define.slots_of(call.callee)[0];
    const iterator = object.create_plain_object(rt);
    const next = node_shared.make_plain_function(
        rt,
        async_source_next_body,
        "next",
        0,
        held,
    );
    node_shared.define_data(rt, iterator, "next", next, 7);
    return iterator;
}

//
// Makes an async iterable giving `values` in order, as a streaming
// zip entry source takes.
//
fn make_async_source(rt: *Runtime, values: Value) Value {
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "values", values);
    node_shared.state_set(rt, held, "index", number(0));
    const source = object.create_plain_object(rt);
    const iterator_method = node_shared.make_plain_function(
        rt,
        async_source_iterator_body,
        "[Symbol.asyncIterator]",
        0,
        held,
    );
    const key = runtime_state.well_known_symbol(rt, .async_iterator);
    object.define_property_with_attributes(rt, source, key, iterator_method, 7);
    return source;
}

test "ZipEntry.createStream gathers its source into an archive" {
    //
    // A streaming entry gathers chunks from an iterable source, its
    // sizes refuse to read before serialisation, the asynchronous
    // and synchronous archive forms serialise it once, and a source
    // that is not iterable or gives a chunk of the wrong kind errors
    // the archive readable.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const warnings = try record_zip_warnings(rt, &modules);
    const zlib = modules.export_of("node:zlib", "default");
    const buffer_class = modules.export_of("node:buffer", "Buffer");
    const entry_class = try property(rt, zlib, "ZipEntry");
    const create_stream = try property(rt, entry_class, "createStream");
    const chunks = make_array_of(rt, &.{
        try buffer_of_text(rt, buffer_class, "streamed "),
        try buffer_of_text(rt, buffer_class, "content "),
        try buffer_of_text(rt, buffer_class, "streamed content"),
    });
    const entry = try call_value(rt, create_stream, entry_class, &.{
        text(rt, "streamed.txt"),
        make_async_source(rt, chunks),
    });
    try testing.expect(try operators.instance_of(rt, entry, entry_class));
    try expect_property_text(rt, entry, "name", "streamed.txt");
    try expect_property_number(rt, entry, "method", 8);
    try expect_property_number(rt, entry, "flags", 2056);
    try testing.expectEqual(true_value, try property(rt, entry, "isFile"));
    _ = try expect_thrown_code(
        rt,
        outcome_of_property(rt, entry, "size"),
        "ERR_INVALID_STATE",
    );
    _ = try expect_thrown_code(
        rt,
        outcome_of_property(rt, entry, "crc32"),
        "ERR_INVALID_STATE",
    );
    _ = try expect_thrown_code(
        rt,
        outcome_of_property(rt, entry, "compressedSize"),
        "ERR_INVALID_STATE",
    );
    _ = try expect_thrown_code(
        rt,
        outcome_of_method(rt, entry, "contentSync", &.{}),
        "ERR_INVALID_STATE",
    );
    try drain(rt);
    const create_archive = try property(rt, zlib, "createZipArchive");
    const readable = try call_value(rt, create_archive, undefined_value, &.{
        make_array_of(rt, &.{entry}),
    });
    const archive = try collect_readable(rt, buffer_class, readable);
    const buffer_archive_class = try property(rt, zlib, "ZipBuffer");
    const archive_buffer = try function.construct(
        rt,
        buffer_archive_class,
        &.{archive},
        buffer_archive_class,
    );
    try expect_property_number(rt, archive_buffer, "size", 1);
    const held = try method(rt, archive_buffer, "get", &.{text(rt, "streamed.txt")});
    try expect_buffer_text(
        rt,
        try method(rt, held, "contentSync", &.{}),
        "streamed content streamed content",
    );
    try expect_property_number(rt, entry, "size", 33);
    try expect_property_number(rt, entry, "flags", 2056);
    _ = try expect_thrown_code(
        rt,
        outcome_of_method(rt, entry, "contentSync", &.{}),
        "ERR_INVALID_STATE",
    );
    const second_readable = try call_value(rt, create_archive, undefined_value, &.{
        make_array_of(rt, &.{entry}),
    });
    const on_second_error = make_recorder(rt, "onSecondError");
    _ = try method(rt, second_readable, "on", &.{ text(rt, "error"), on_second_error });
    const on_second_data = make_recorder(rt, "onSecondData");
    _ = try method(rt, second_readable, "on", &.{ text(rt, "data"), on_second_data });
    try drain(rt);
    try testing.expectEqual(@as(u64, 1), try call_count(rt, on_second_error));
    const second_failure = try call_element(rt, on_second_error, 0, 1);
    try expect_property_text(rt, second_failure, "code", "ERR_INVALID_STATE");
    const sync_chunks = make_array_of(rt, &.{
        try buffer_of_text(rt, buffer_class, "sync streamed"),
    });
    const sync_entry = try call_value(rt, create_stream, entry_class, &.{
        text(rt, "sync.txt"),
        make_async_source(rt, sync_chunks),
    });
    try drain(rt);
    const create_archive_sync = try property(rt, zlib, "createZipArchiveSync");
    const sync_iterator = try call_value(rt, create_archive_sync, undefined_value, &.{
        make_array_of(rt, &.{sync_entry}),
    });
    const sync_archive_chunks = try iterator_values(rt, sync_iterator);
    const sync_archive = try method(rt, buffer_class, "concat", &.{sync_archive_chunks});
    const sync_buffer = try function.construct(
        rt,
        buffer_archive_class,
        &.{sync_archive},
        buffer_archive_class,
    );
    const sync_held = try method(rt, sync_buffer, "get", &.{text(rt, "sync.txt")});
    try expect_buffer_text(
        rt,
        try method(rt, sync_held, "contentSync", &.{}),
        "sync streamed",
    );
    const store_options = make_options(rt, &.{
        .{ .name = "method", .value = text(rt, "store") },
        .{ .name = "comment", .value = text(rt, "streamed comment") },
    });
    const store_chunks = make_array_of(rt, &.{
        try buffer_of_text(rt, buffer_class, "stored stream"),
    });
    const store_entry = try call_value(rt, create_stream, entry_class, &.{
        text(rt, "stored-stream.txt"),
        make_async_source(rt, store_chunks),
        store_options,
    });
    try expect_property_number(rt, store_entry, "method", 0);
    try expect_property_text(rt, store_entry, "comment", "streamed comment");
    try drain(rt);
    const store_readable = try call_value(rt, create_archive, undefined_value, &.{
        make_array_of(rt, &.{store_entry}),
    });
    const store_archive = try collect_readable(rt, buffer_class, store_readable);
    const store_buffer = try function.construct(
        rt,
        buffer_archive_class,
        &.{store_archive},
        buffer_archive_class,
    );
    const store_held = try method(
        rt,
        store_buffer,
        "get",
        &.{text(rt, "stored-stream.txt")},
    );
    try expect_buffer_text(
        rt,
        try method(rt, store_held, "contentSync", &.{}),
        "stored stream",
    );
    const bad_entry = try call_value(rt, create_stream, entry_class, &.{
        text(rt, "bad.txt"),
        number(42),
    });
    try drain(rt);
    const bad_readable = try call_value(rt, create_archive, undefined_value, &.{
        make_array_of(rt, &.{bad_entry}),
    });
    const on_bad_error = make_recorder(rt, "onBadSourceError");
    _ = try method(rt, bad_readable, "on", &.{ text(rt, "error"), on_bad_error });
    const on_bad_data = make_recorder(rt, "onBadSourceData");
    _ = try method(rt, bad_readable, "on", &.{ text(rt, "data"), on_bad_data });
    try drain(rt);
    try testing.expectEqual(@as(u64, 1), try call_count(rt, on_bad_error));
    const bad_failure = try call_element(rt, on_bad_error, 0, 1);
    try expect_property_text(rt, bad_failure, "name", "TypeError");
    const wrong_chunks = make_array_of(rt, &.{text(rt, "text chunk")});
    const wrong_entry = try call_value(rt, create_stream, entry_class, &.{
        text(rt, "wrong.txt"),
        make_async_source(rt, wrong_chunks),
    });
    try drain(rt);
    const wrong_readable = try call_value(rt, create_archive, undefined_value, &.{
        make_array_of(rt, &.{wrong_entry}),
    });
    const on_wrong_error = make_recorder(rt, "onWrongChunkError");
    _ = try method(rt, wrong_readable, "on", &.{ text(rt, "error"), on_wrong_error });
    const on_wrong_data = make_recorder(rt, "onWrongChunkData");
    _ = try method(rt, wrong_readable, "on", &.{ text(rt, "data"), on_wrong_data });
    try drain(rt);
    try testing.expectEqual(@as(u64, 1), try call_count(rt, on_wrong_error));
    const wrong_failure = try call_element(rt, on_wrong_error, 0, 1);
    try expect_property_text(rt, wrong_failure, "code", "ERR_INVALID_ARG_TYPE");
    _ = try expect_thrown_name_code(
        rt,
        outcome_of_call(rt, create_stream, entry_class, &.{
            text(rt, ""),
            make_async_source(rt, chunks),
        }),
        "TypeError",
        "ERR_INVALID_ARG_VALUE",
    );
    try expect_zip_warning(rt, warnings);
}
