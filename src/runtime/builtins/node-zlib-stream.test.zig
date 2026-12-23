//
// Tests of node-zlib-stream.zig, node's ZlibBase and Zlib streams: the flush helpers, the
// option checks of both constructors, output as zlib gives it on a flush, params, reset,
// close and _processChunk, and the errors node's streams give, driven through node:zlib with
// every native module evaluated, as a compiled program runs it. Each expected log is what
// node v26.15.0 gives for the same steps.
//

const std = @import("std");
const define = @import("define.zig");
const event_loop = @import("../event-loop.zig");
const node_modules_test = @import("node-modules.test.zig");
const node_shared = @import("node-shared.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const test_runtime = @import("../test-runtime.zig");
const u = @import("node-undici-shared.zig");
const zlib_stream = @import("node-zlib-stream.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;

fn log(rt: *Runtime, state: Value, line: Value) Thrown!void {
    try u.push(rt, try u.held(rt, state, "log"), line);
}

fn log_text(rt: *Runtime, state: Value) ![]u8 {
    const joined = try u.call(rt, try u.held(rt, state, "log"), "join", &.{u.text(rt, "\n")});
    const units = string.units_of(rt, joined);
    const length = string.units_length(units);
    const bytes = try testing.allocator.alloc(u8, length);
    for (bytes, 0..) |*byte, position| byte.* = @intCast(string.unit_at(units, position) & 0xff);
    return bytes;
}

//
// The thrown error's code, or its message when it has none.
//
fn thrown_code(rt: *Runtime, result: Thrown!Value) !Value {
    _ = result catch {
        const caught = u.take_exception(rt);
        const code = try u.get(rt, caught, "code");
        if (code != undefined_value) return code;
        return u.get(rt, caught, "message");
    };
    return error.TestExpectedError;
}

test "flushiness, maxFlush and the option checks follow node's" {
    try testing.expectEqual(@as(usize, 0), zlib_stream.flushiness(0));
    try testing.expectEqual(@as(usize, 1), zlib_stream.flushiness(5));
    try testing.expectEqual(@as(usize, 5), zlib_stream.flushiness(4));
    try testing.expectEqual(@as(usize, 0), zlib_stream.flushiness(99));
    try testing.expectEqual(@as(f64, 4), zlib_stream.max_flush(4, 3));
    try testing.expectEqual(@as(f64, 3), zlib_stream.max_flush(5, 3));
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const zlib = modules.export_of("node:zlib", "default");
    const deflate_class = try u.get(rt, zlib, "Deflate");
    const options = u.plain(rt);
    // chunkSize below 64, a windowBits out of range, a level that is not a number, an infinite
    // memLevel and a dictionary of the wrong type.
    try u.put(rt, options, "chunkSize", u.number(10));
    try testing.expect(u.is_text(rt, try thrown_code(rt, u.construct(rt, deflate_class, &.{options})), "ERR_OUT_OF_RANGE"));
    try u.put(rt, options, "chunkSize", u.number(std.math.nan(f64)));
    try u.put(rt, options, "windowBits", u.number(7));
    try testing.expect(u.is_text(rt, try thrown_code(rt, u.construct(rt, deflate_class, &.{options})), "ERR_OUT_OF_RANGE"));
    try u.put(rt, options, "windowBits", undefined_value);
    try u.put(rt, options, "level", u.text(rt, "9"));
    try testing.expect(u.is_text(rt, try thrown_code(rt, u.construct(rt, deflate_class, &.{options})), "ERR_INVALID_ARG_TYPE"));
    try u.put(rt, options, "level", undefined_value);
    try u.put(rt, options, "memLevel", u.number(std.math.inf(f64)));
    try testing.expect(u.is_text(rt, try thrown_code(rt, u.construct(rt, deflate_class, &.{options})), "ERR_OUT_OF_RANGE"));
    try u.put(rt, options, "memLevel", undefined_value);
    try u.put(rt, options, "dictionary", u.text(rt, "words"));
    try testing.expect(u.is_text(rt, try thrown_code(rt, u.construct(rt, deflate_class, &.{options})), "ERR_INVALID_ARG_TYPE"));
    try u.put(rt, options, "dictionary", try u.construct_global(rt, "ArrayBuffer", &.{u.number(4)}));
    try u.put(rt, options, "rejectGarbageAfterEnd", u.number(1));
    try testing.expect(u.is_text(rt, try thrown_code(rt, u.construct(rt, deflate_class, &.{options})), "ERR_INVALID_ARG_TYPE"));
    try u.put(rt, options, "rejectGarbageAfterEnd", undefined_value);
    try u.put(rt, options, "encoding", u.text(rt, "utf8"));
    try u.put(rt, options, "info", value_module.true_value);
    const made = try u.construct(rt, deflate_class, &.{options});
    try testing.expectEqual(value_module.true_value, try u.get(rt, made, "_info"));
    try testing.expectEqual(@as(f64, 15), u.num(try u.get(rt, made, "_level")) + 16);
    try testing.expectEqual(value_module.false_value, try u.get(rt, made, "_closed"));
    // Called without new, Deflate still makes an instance, and DeflateRaw takes windowBits 8
    // as 9.
    const plain = try u.invoke(rt, deflate_class, undefined_value, &.{});
    try testing.expectEqual(@as(f64, 1), u.num(try u.get(rt, plain, "_mode")));
    const raw_options = u.plain(rt);
    try u.put(rt, raw_options, "windowBits", u.number(8));
    _ = try u.call(rt, zlib, "createDeflateRaw", &.{raw_options});
    try testing.expectEqual(@as(f64, 9), u.num(try u.get(rt, raw_options, "windowBits")));
    // flush's kind is checked against the zlib flush bound.
    try testing.expect(u.is_text(rt, try thrown_code(rt, u.call(rt, plain, "flush", &.{u.number(6)})), "ERR_OUT_OF_RANGE"));
    try testing.expect(u.is_text(rt, try thrown_code(rt, u.call(rt, plain, "params", &.{ u.number(10), u.number(0) })), "ERR_OUT_OF_RANGE"));
    _ = try u.call(rt, plain, "close", &.{});
    _ = try u.call(rt, made, "close", &.{});
    try testing.expectEqual(event_loop.Outcome.completed, event_loop.run_event_loop(rt));
    try testing.expectEqual(value_module.true_value, try u.get(rt, plain, "_closed"));
    // reset after close is node's internal assertion.
    try testing.expect(u.is_text(rt, try thrown_code(rt, u.call(rt, plain, "reset", &.{})), "ERR_INTERNAL_ASSERTION"));
}

//
// The steps of the stream test: a deflate stream's output comes on each flush, before the
// end; params flushes first; the inflate of that output gives the text back; bad input is an
// error event; trailing junk with rejectGarbageAfterEnd destroys the stream.
//
fn on_data(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const chunk = u.argument(call_info, 0);
    try u.push(rt, try u.held(rt, state, "chunks"), chunk);
    try log(rt, state, try u.concat(rt, &.{ u.text(rt, "data "), try u.get(rt, chunk, "length") }));
    return undefined_value;
}

fn on_flushed(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    try log(rt, state, u.text(rt, "flushed"));
    const deflater = try u.held(rt, state, "deflater");
    _ = try u.call(rt, deflater, "params", &.{ u.number(9), u.number(1), node_shared.make_plain_function(rt, on_params, "", 1, state) });
    return undefined_value;
}

fn on_params(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const deflater = try u.held(rt, state, "deflater");
    try log(rt, state, try u.concat(rt, &.{ u.text(rt, "params "), try u.get(rt, deflater, "_level"), u.text(rt, " "), try u.get(rt, deflater, "_strategy") }));
    _ = try u.call(rt, deflater, "params", &.{ u.number(9), u.number(1), node_shared.make_plain_function(rt, on_same_params, "", 1, state) });
    return undefined_value;
}

fn on_same_params(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    try log(rt, state, u.text(rt, "same params"));
    const deflater = try u.held(rt, state, "deflater");
    _ = try u.call(rt, deflater, "end", &.{u.text(rt, " and the end")});
    return undefined_value;
}

fn on_deflate_end(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const deflater = try u.held(rt, state, "deflater");
    try log(rt, state, try u.concat(rt, &.{ u.text(rt, "end, bytesWritten "), try u.get(rt, deflater, "bytesWritten") }));
    _ = try u.call(rt, deflater, "flush", &.{node_shared.make_plain_function(rt, on_late_flush, "", 0, state)});
    const buffer = try node_shared.read_global(rt, "Buffer");
    const packed_value = try u.call(rt, buffer, "concat", &.{try u.held(rt, state, "chunks")});
    const zlib = try u.held(rt, state, "zlib");
    const inflater = try u.call(rt, zlib, "createInflate", &.{});
    _ = try u.call(rt, inflater, "on", &.{ u.text(rt, "data"), node_shared.make_plain_function(rt, on_inflated, "", 1, state) });
    _ = try u.call(rt, inflater, "on", &.{ u.text(rt, "end"), node_shared.make_plain_function(rt, on_inflate_end, "", 0, state) });
    _ = try u.call(rt, inflater, "end", &.{packed_value});
    return undefined_value;
}

fn on_late_flush(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    try log(rt, node_shared.state_of(call_info), u.text(rt, "late flush"));
    return undefined_value;
}

fn on_inflated(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    try log(rt, state, try u.concat(rt, &.{ u.text(rt, "inflated "), try u.call(rt, u.argument(call_info, 0), "toString", &.{}) }));
    return undefined_value;
}

fn on_inflate_end(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    try log(rt, state, u.text(rt, "inflate end"));
    const zlib = try u.held(rt, state, "zlib");
    const bad = try u.call(rt, zlib, "createGunzip", &.{});
    _ = try u.call(rt, bad, "on", &.{ u.text(rt, "error"), node_shared.make_plain_function(rt, on_bad_error, "", 1, state) });
    const buffer = try node_shared.read_global(rt, "Buffer");
    _ = try u.call(rt, bad, "end", &.{try u.call(rt, buffer, "from", &.{u.text(rt, "not gzip")})});
    return undefined_value;
}

fn on_bad_error(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const failure = u.argument(call_info, 0);
    try log(rt, state, try u.concat(rt, &.{ u.text(rt, "error "), try u.get(rt, failure, "code"), u.text(rt, " "), try u.get(rt, failure, "errno"), u.text(rt, " "), try u.get(rt, failure, "message") }));
    const zlib = try u.held(rt, state, "zlib");
    const options = u.plain(rt);
    try u.put(rt, options, "rejectGarbageAfterEnd", value_module.true_value);
    const strict = try u.call(rt, zlib, "createGunzip", &.{options});
    _ = try u.call(rt, strict, "on", &.{ u.text(rt, "error"), node_shared.make_plain_function(rt, on_junk_error, "", 1, state) });
    _ = try u.call(rt, strict, "resume", &.{});
    const buffer = try node_shared.read_global(rt, "Buffer");
    const gzipped = try u.call(rt, zlib, "gzipSync", &.{u.text(rt, "x")});
    const junk = try u.call(rt, buffer, "concat", &.{try make_list(rt, &.{ gzipped, try u.call(rt, buffer, "from", &.{u.text(rt, "junk")}) })});
    _ = try u.call(rt, strict, "end", &.{junk});
    return undefined_value;
}

fn on_junk_error(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    try log(rt, state, try u.concat(rt, &.{ u.text(rt, "junk "), try u.get(rt, u.argument(call_info, 0), "code") }));
    return undefined_value;
}

fn make_list(rt: *Runtime, values: []const Value) Thrown!Value {
    const list = u.array(rt);
    for (values) |each| try u.push(rt, list, each);
    return list;
}

const expected_stream_log =
    \\data 2
    \\data 16
    \\flushed
    \\params 9 1
    \\same params
    \\data 18
    \\end, bytesWritten 22
    \\late flush
    \\inflated hello zlib and the end
    \\inflate end
    \\error Z_DATA_ERROR -3 incorrect header check
    \\junk ERR_TRAILING_JUNK_AFTER_STREAM_END
;

test "a deflate stream gives its output on each flush, and its errors follow node's" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const zlib = modules.export_of("node:zlib", "default");
    const state = node_shared.make_state(rt);
    node_shared.state_set(rt, state, "log", u.array(rt));
    node_shared.state_set(rt, state, "chunks", u.array(rt));
    node_shared.state_set(rt, state, "zlib", zlib);
    const deflater = try u.call(rt, zlib, "createDeflate", &.{});
    node_shared.state_set(rt, state, "deflater", deflater);
    _ = try u.call(rt, deflater, "on", &.{ u.text(rt, "data"), node_shared.make_plain_function(rt, on_data, "", 1, state) });
    _ = try u.call(rt, deflater, "on", &.{ u.text(rt, "end"), node_shared.make_plain_function(rt, on_deflate_end, "", 0, state) });
    _ = try u.call(rt, deflater, "write", &.{u.text(rt, "hello zlib")});
    _ = try u.call(rt, deflater, "flush", &.{node_shared.make_plain_function(rt, on_flushed, "", 0, state)});
    try testing.expectEqual(event_loop.Outcome.completed, event_loop.run_event_loop(rt));
    const logged = try log_text(rt, state);
    defer testing.allocator.free(logged);
    try testing.expectEqualStrings(expected_stream_log, logged);
}

test "_processChunk runs synchronously, with maxOutputLength and trailing input checked" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const zlib = modules.export_of("node:zlib", "default");
    const buffer = try node_shared.read_global(rt, "Buffer");
    const input = try u.call(rt, try u.call(rt, buffer, "alloc", &.{ u.number(70000), u.text(rt, "a") }), "toString", &.{});
    const packed_value = try u.call(rt, zlib, "deflateSync", &.{input});
    // A small chunkSize makes the output fill several buffers.
    const options = u.plain(rt);
    try u.put(rt, options, "chunkSize", u.number(64));
    const inflater = try u.call(rt, zlib, "createInflate", &.{options});
    const out = try u.call(rt, inflater, "_processChunk", &.{ packed_value, u.number(4) });
    try testing.expectEqual(@as(f64, 70000), u.num(try u.get(rt, out, "length")));
    try testing.expectEqual(value_module.true_value, try u.get(rt, inflater, "_closed"));
    try testing.expect(u.num(try u.get(rt, inflater, "bytesWritten")) > 0);
    // Output past maxOutputLength is ERR_BUFFER_TOO_LARGE.
    const limited_options = u.plain(rt);
    try u.put(rt, limited_options, "maxOutputLength", u.number(100));
    const limited = try u.call(rt, zlib, "createInflate", &.{limited_options});
    try testing.expect(u.is_text(rt, try thrown_code(rt, u.call(rt, limited, "_processChunk", &.{ packed_value, u.number(4) })), "ERR_BUFFER_TOO_LARGE"));
    // Trailing input with rejectGarbageAfterEnd is ERR_TRAILING_JUNK_AFTER_STREAM_END.
    const strict_options = u.plain(rt);
    try u.put(rt, strict_options, "rejectGarbageAfterEnd", value_module.true_value);
    const strict = try u.call(rt, zlib, "createInflate", &.{strict_options});
    const junk = try u.call(rt, buffer, "concat", &.{try make_list(rt, &.{ packed_value, try u.call(rt, buffer, "from", &.{u.text(rt, "zz")}) })});
    try testing.expect(u.is_text(rt, try thrown_code(rt, u.call(rt, strict, "_processChunk", &.{ junk, u.number(4) })), "ERR_TRAILING_JUNK_AFTER_STREAM_END"));
    // Bad input throws the stream's error.
    const bad = try u.call(rt, zlib, "createInflate", &.{});
    _ = try u.call(rt, bad, "on", &.{ u.text(rt, "error"), node_shared.make_plain_function(rt, ignore, "", 1, u.plain(rt)) });
    try testing.expect(u.is_text(rt, try thrown_code(rt, u.call(rt, bad, "_processChunk", &.{ try u.call(rt, buffer, "from", &.{u.text(rt, "nope")}), u.number(4) })), "Z_DATA_ERROR"));
    // An empty result is an empty Buffer.
    const empty = try u.call(rt, zlib, "createInflate", &.{});
    const nothing = try u.call(rt, empty, "_processChunk", &.{ try u.call(rt, buffer, "alloc", &.{u.number(0)}), u.number(0) });
    try testing.expectEqual(@as(f64, 0), u.num(try u.get(rt, nothing, "length")));
    try testing.expectEqual(event_loop.Outcome.completed, event_loop.run_event_loop(rt));
}

fn ignore(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    _ = rt;
    _ = call_info;
    return undefined_value;
}

// ---------------------------------------------------------------------------------------
// The convenience functions

//
// The bytes of a Buffer joined with commas, as Array.from(buffer).join(',') gives them.
//
fn bytes_text(rt: *Runtime, buffer: Value) Thrown!Value {
    return u.call(rt, try u.call(rt, try u.global(rt, "Array"), "from", &.{buffer}), "join", &.{u.text(rt, ",")});
}

//
// A callback that logs its label, the error's code (or null) and the result's bytes, length
// or text, as the state's `show` says.
//
fn on_result(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const context = u.context_of(call_info);
    const state = try u.get(rt, context, "state");
    const failure = u.argument(call_info, 0);
    const label = try u.get(rt, context, "label");
    if (failure != value_module.null_value) {
        try log(rt, state, try u.concat(rt, &.{ label, u.text(rt, " "), try u.get(rt, failure, "code"), u.text(rt, " "), try u.get(rt, failure, "message") }));
        return undefined_value;
    }
    const result = u.argument(call_info, 1);
    const show = try u.get(rt, context, "show");
    var shown: Value = undefined;
    if (u.is_text(rt, show, "bytes")) {
        shown = try bytes_text(rt, result);
    } else if (u.is_text(rt, show, "length")) {
        shown = try u.get(rt, result, "length");
    } else {
        shown = try u.concat(rt, &.{ try u.call(rt, try u.get(rt, result, "buffer"), "toString", &.{}), u.text(rt, " "), try u.get(rt, try u.get(rt, try u.get(rt, result, "engine"), "constructor"), "name") });
    }
    try log(rt, state, try u.concat(rt, &.{ label, u.text(rt, " null "), shown }));
    return undefined_value;
}

fn result_callback(rt: *Runtime, state: Value, label: []const u8, show: []const u8) Value {
    const context = u.plain(rt);
    u.put(rt, context, "state", state) catch unreachable;
    u.put(rt, context, "label", u.text(rt, label)) catch unreachable;
    u.put(rt, context, "show", u.text(rt, show)) catch unreachable;
    return u.closure(rt, on_result, "", 2, state, context);
}

fn filled(rt: *Runtime, size: f64, fill: []const u8) Thrown!Value {
    return u.call(rt, try node_shared.read_global(rt, "Buffer"), "alloc", &.{ u.number(size), u.text(rt, fill) });
}

fn with_option(rt: *Runtime, name: []const u8, option: Value) Thrown!Value {
    const made = u.plain(rt);
    try u.put(rt, made, name, option);
    return made;
}

const convenience_expected =
    \\a 170,202,44,40,72,77,81,40,73,173,40,1,0,0,0,255,255
    \\b 120,156,203,72,205,201,201,7,0,6,44,2,21
    \\c 40000
    \\d abc
    \\e 120,156,203,200,4,0,1,59,0,210 Deflate 2
    \\f Z_DATA_ERROR -3 incorrect header check
    \\g ERR_INVALID_ARG_TYPE The "buffer" argument must be of type string or an instance of Buffer, TypedArray, DataView, or ArrayBuffer. Received type number (5)
    \\h ERR_BUFFER_TOO_LARGE Cannot create a Buffer larger than 10 bytes
    \\i 12 11
    \\p ERR_INVALID_ARG_TYPE The "callback" argument must be of type function. Received undefined
    \\j null 120,156,75,44,174,204,75,6,0,6,96,2,31
    \\l Z_DATA_ERROR incorrect header check
    \\m ERR_BUFFER_TOO_LARGE Cannot create a Buffer larger than 5000 bytes
    \\n null 10
    \\o null 74,203,41,45,206,72,77,1,0,0,0,255,255,3,0
    \\k null async Inflate
    \\q null 300000
;

fn after_deflate(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const out = u.argument(call_info, 1);
    try log(rt, state, try u.concat(rt, &.{ u.text(rt, "j null "), try bytes_text(rt, out) }));
    const zlib = try u.held(rt, state, "zlib");
    _ = try u.call(rt, zlib, "inflate", &.{ out, try with_option(rt, "info", value_module.true_value), result_callback(rt, state, "k", "info") });
    return undefined_value;
}

test "the zlib convenience functions give node's output and errors, sync and async" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const zlib = modules.export_of("node:zlib", "default");
    const constants = try u.get(rt, zlib, "constants");
    const state = node_shared.make_state(rt);
    node_shared.state_set(rt, state, "log", u.array(rt));
    node_shared.state_set(rt, state, "zlib", zlib);
    const sync_flush = try u.get(rt, constants, "Z_SYNC_FLUSH");
    // The sync functions, with and without options.
    const raw = try u.call(rt, zlib, "deflateRawSync", &.{ u.text(rt, "zipped text"), try with_option(rt, "finishFlush", sync_flush) });
    try log(rt, state, try u.concat(rt, &.{ u.text(rt, "a "), try bytes_text(rt, raw) }));
    try log(rt, state, try u.concat(rt, &.{ u.text(rt, "b "), try bytes_text(rt, try u.call(rt, zlib, "deflateSync", &.{u.text(rt, "hello")})) }));
    const big = try u.call(rt, zlib, "inflateSync", &.{try u.call(rt, zlib, "deflateSync", &.{try filled(rt, 40000, "x")})});
    try log(rt, state, try u.concat(rt, &.{ u.text(rt, "c "), try u.get(rt, big, "length") }));
    const gzipped = try u.call(rt, zlib, "gzipSync", &.{ u.text(rt, "abc"), try with_option(rt, "level", u.number(1)) });
    try log(rt, state, try u.concat(rt, &.{ u.text(rt, "d "), try u.call(rt, try u.call(rt, zlib, "gunzipSync", &.{gzipped}), "toString", &.{}) }));
    const info = try u.call(rt, zlib, "deflateSync", &.{ u.text(rt, "hi"), try with_option(rt, "info", value_module.true_value) });
    const engine = try u.get(rt, info, "engine");
    try log(rt, state, try u.concat(rt, &.{
        u.text(rt, "e "),                                                 try bytes_text(rt, try u.get(rt, info, "buffer")),
        u.text(rt, " "),                                                  try u.get(rt, try u.get(rt, engine, "constructor"), "name"),
        u.text(rt, " "),                                                  try u.get(rt, engine, "bytesWritten"),
    }));
    _ = u.call(rt, zlib, "inflateSync", &.{u.text(rt, "not zlib")}) catch {
        const caught = u.take_exception(rt);
        try log(rt, state, try u.concat(rt, &.{ u.text(rt, "f "), try u.get(rt, caught, "code"), u.text(rt, " "), try u.get(rt, caught, "errno"), u.text(rt, " "), try u.get(rt, caught, "message") }));
    };
    for ([_][]const u8{ "g", "h" }) |label| {
        const attempt = if (label[0] == 'g')
            u.call(rt, zlib, "deflateSync", &.{u.number(5)})
        else
            u.call(rt, zlib, "inflateSync", &.{ try u.call(rt, zlib, "deflateSync", &.{try filled(rt, 1000, "\x00")}), try with_option(rt, "maxOutputLength", u.number(10)) });
        _ = attempt catch {
            const caught = u.take_exception(rt);
            try log(rt, state, try u.concat(rt, &.{ u.text(rt, label), u.text(rt, " "), try u.get(rt, caught, "code"), u.text(rt, " "), try u.get(rt, caught, "message") }));
        };
    }
    const words = try u.construct_global(rt, "Uint16Array", &.{u.number(2)});
    try u.put(rt, words, "0", u.number(1));
    try u.put(rt, words, "1", u.number(2));
    const from_words = try u.call(rt, zlib, "deflateSync", &.{words});
    const from_array_buffer = try u.call(rt, zlib, "deflateSync", &.{try u.construct_global(rt, "ArrayBuffer", &.{u.number(3)})});
    try log(rt, state, try u.concat(rt, &.{ u.text(rt, "i "), try u.get(rt, from_words, "length"), u.text(rt, " "), try u.get(rt, from_array_buffer, "length") }));
    // The async functions: one write with the finish flush, the stream when flush is set, the
    // info option, errors and maxOutputLength.
    _ = try u.call(rt, zlib, "deflate", &.{ u.text(rt, "async"), node_shared.make_plain_function(rt, after_deflate, "", 2, state) });
    _ = try u.call(rt, zlib, "gunzip", &.{ try u.call(rt, try node_shared.read_global(rt, "Buffer"), "from", &.{u.text(rt, "junk")}), result_callback(rt, state, "l", "bytes") });
    _ = try u.call(rt, zlib, "inflate", &.{ try u.call(rt, zlib, "deflateSync", &.{try filled(rt, 100000, "y")}), try with_option(rt, "maxOutputLength", u.number(5000)), result_callback(rt, state, "m", "length") });
    const word = try u.construct_global(rt, "Uint16Array", &.{u.number(1)});
    try u.put(rt, word, "0", u.number(7));
    _ = try u.call(rt, zlib, "deflate", &.{ word, result_callback(rt, state, "n", "length") });
    _ = try u.call(rt, zlib, "deflateRaw", &.{ u.text(rt, "flushed"), try with_option(rt, "flush", sync_flush), result_callback(rt, state, "o", "bytes") });
    _ = u.call(rt, zlib, "deflate", &.{ u.text(rt, "x"), u.text(rt, "nope") }) catch {
        const caught = u.take_exception(rt);
        try log(rt, state, try u.concat(rt, &.{ u.text(rt, "p "), try u.get(rt, caught, "code"), u.text(rt, " "), try u.get(rt, caught, "message") }));
    };
    _ = try u.call(rt, zlib, "inflate", &.{ try u.call(rt, zlib, "deflateSync", &.{try filled(rt, 300000, "z")}), result_callback(rt, state, "q", "length") });
    try testing.expectEqual(event_loop.Outcome.completed, event_loop.run_event_loop(rt));
    const logged = try log_text(rt, state);
    defer testing.allocator.free(logged);
    try testing.expectEqualStrings(convenience_expected, logged);
}
