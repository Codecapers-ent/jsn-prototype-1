//
// Tests of node-zlib-binding.zig, the port of node_zlib.cc's ZlibContext and CompressionStream
// over zlib 1.3.1: the context driven directly for each mode, the error each zlib code gives,
// the dictionary, params, reset and close, and the binding's Zlib class through node:zlib's
// state, with its argument checks.
//

const std = @import("std");
const binding = @import("node-zlib-binding.zig");
const event_loop = @import("../event-loop.zig");
const node_modules_test = @import("node-modules.test.zig");
const node_shared = @import("node-shared.zig");
const runtime_state = @import("../runtime-state.zig");
const test_runtime = @import("../test-runtime.zig");
const u = @import("node-undici-shared.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const Runtime = runtime_state.Runtime;
const ZlibContext = binding.ZlibContext;
const z = binding.z;

//
// Runs one write of `input` through `context` with `flush` into `out`, and returns how many
// bytes it gave.
//
fn run(context: *ZlibContext, input: []const u8, flush: c_int, out: []u8) usize {
    context.set_buffers(input.ptr, @intCast(input.len), out.ptr, @intCast(out.len));
    context.flush = flush;
    context.do_thread_pool_work();
    return out.len - context.strm.avail_out;
}

//
// A context of `given` mode set up with node's defaults.
//
fn make_context(rt: *Runtime, given: i32, window_bits: c_int, dictionary: []const u8) !*ZlibContext {
    const context = try testing.allocator.create(ZlibContext);
    context.* = .{ .rt = rt };
    context.set_mode(given);
    const owned = if (dictionary.len > 0) try runtime_state.system_allocator(rt).dupe(u8, dictionary) else &[_]u8{};
    context.init(-1, window_bits, 8, z.default_strategy, false, @constCast(owned));
    return context;
}

fn free_context(context: *ZlibContext) void {
    context.close();
    testing.allocator.destroy(context);
}

test "zlib_strerror names every zlib code and the unknown one" {
    try testing.expectEqualStrings("Z_OK", binding.zlib_strerror(z.ok));
    try testing.expectEqualStrings("Z_STREAM_END", binding.zlib_strerror(z.stream_end));
    try testing.expectEqualStrings("Z_NEED_DICT", binding.zlib_strerror(z.need_dict));
    try testing.expectEqualStrings("Z_ERRNO", binding.zlib_strerror(z.errno));
    try testing.expectEqualStrings("Z_STREAM_ERROR", binding.zlib_strerror(z.stream_error));
    try testing.expectEqualStrings("Z_DATA_ERROR", binding.zlib_strerror(z.data_error));
    try testing.expectEqualStrings("Z_MEM_ERROR", binding.zlib_strerror(z.mem_error));
    try testing.expectEqualStrings("Z_BUF_ERROR", binding.zlib_strerror(z.buf_error));
    try testing.expectEqualStrings("Z_VERSION_ERROR", binding.zlib_strerror(z.version_error));
    try testing.expectEqualStrings("Z_UNKNOWN_ERROR", binding.zlib_strerror(7));
}

test "each mode compresses and inflates back, sync flushes give output at once, and gzip members join" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const text = "hello hello hello hello zlib from jsn";
    const pairs = [_][2]i32{
        .{ binding.mode.deflate, binding.mode.inflate },
        .{ binding.mode.gzip, binding.mode.gunzip },
        .{ binding.mode.deflateraw, binding.mode.inflateraw },
        .{ binding.mode.gzip, binding.mode.unzip },
        .{ binding.mode.deflate, binding.mode.unzip },
    };
    for (pairs) |pair| {
        const deflater = try make_context(rt, pair[0], 15, "");
        defer free_context(deflater);
        var packed_bytes: [512]u8 = undefined;
        // A sync flush gives every byte so far before the end.
        const first = run(deflater, text, z.sync_flush, &packed_bytes);
        try testing.expect(first > 0);
        try testing.expect(deflater.output_emitted);
        try testing.expect(!deflater.stream_complete);
        const rest = run(deflater, "", z.finish, packed_bytes[first..]);
        try testing.expectEqual(z.stream_end, deflater.err);
        try testing.expect(deflater.stream_complete);
        const inflater = try make_context(rt, pair[1], if (pair[1] == binding.mode.inflateraw) 15 else 0, "");
        defer free_context(inflater);
        var out: [512]u8 = undefined;
        // The first part alone inflates to the whole text, as the sync flush made it.
        const partial = run(inflater, packed_bytes[0..first], z.sync_flush, &out);
        try testing.expectEqualStrings(text, out[0..partial]);
        try testing.expect(!inflater.get_error_info().is_error());
        const tail = run(inflater, packed_bytes[first .. first + rest], z.finish, out[partial..]);
        try testing.expectEqual(@as(usize, 0), tail);
        try testing.expectEqual(z.stream_end, inflater.err);
    }
    // Two gzip members in one input come out as one, and trailing zeros are padding.
    const gzip = try make_context(rt, binding.mode.gzip, 15, "");
    defer free_context(gzip);
    var member: [256]u8 = undefined;
    const member_length = run(gzip, "ab", z.finish, &member);
    var joined: [600]u8 = undefined;
    @memcpy(joined[0..member_length], member[0..member_length]);
    @memcpy(joined[member_length .. member_length * 2], member[0..member_length]);
    joined[member_length * 2] = 0;
    const gunzip = try make_context(rt, binding.mode.gunzip, 0, "");
    defer free_context(gunzip);
    var out: [64]u8 = undefined;
    const got = run(gunzip, joined[0 .. member_length * 2 + 1], z.finish, &out);
    try testing.expectEqualStrings("abab", out[0..got]);
    try testing.expectEqual(@as(c_uint, 1), gunzip.strm.avail_in);
}

test "errors: unexpected end, bad data, a missing or bad dictionary, and zlib's own message" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    // A cut-off stream finished with Z_FINISH is an unexpected end.
    const deflater = try make_context(rt, binding.mode.deflate, 15, "");
    defer free_context(deflater);
    var packed_bytes: [256]u8 = undefined;
    const length = run(deflater, "some text that will be cut off", z.finish, &packed_bytes);
    const cut = try make_context(rt, binding.mode.inflate, 0, "");
    defer free_context(cut);
    var out: [256]u8 = undefined;
    _ = run(cut, packed_bytes[0 .. length - 4], z.finish, &out);
    const ended = cut.get_error_info();
    try testing.expect(ended.is_error());
    try testing.expectEqualStrings("unexpected end of file", ended.message.?);
    try testing.expectEqualStrings("Z_BUF_ERROR", ended.code.?);
    // Bad input gives zlib's own message.
    const bad = try make_context(rt, binding.mode.inflate, 0, "");
    defer free_context(bad);
    _ = run(bad, "not zlib data at all", z.finish, &out);
    const data_error = bad.get_error_info();
    try testing.expectEqualStrings("incorrect header check", data_error.message.?);
    try testing.expectEqualStrings("Z_DATA_ERROR", data_error.code.?);
    try testing.expectEqual(z.data_error, data_error.err);
    // A stream made with a dictionary needs it.
    const with_dictionary = try make_context(rt, binding.mode.deflate, 15, "dictionary words");
    defer free_context(with_dictionary);
    const dictionary_length = run(with_dictionary, "dictionary words and more words", z.finish, &packed_bytes);
    const missing = try make_context(rt, binding.mode.inflate, 0, "");
    defer free_context(missing);
    _ = run(missing, packed_bytes[0..dictionary_length], z.finish, &out);
    try testing.expectEqualStrings("Missing dictionary", missing.get_error_info().message.?);
    const wrong = try make_context(rt, binding.mode.inflate, 0, "another dictionary");
    defer free_context(wrong);
    _ = run(wrong, packed_bytes[0..dictionary_length], z.finish, &out);
    const bad_dictionary = wrong.get_error_info();
    try testing.expectEqualStrings("Bad dictionary", bad_dictionary.message.?);
    try testing.expectEqual(z.need_dict, bad_dictionary.err);
    const right = try make_context(rt, binding.mode.inflate, 0, "dictionary words");
    defer free_context(right);
    const inflated = run(right, packed_bytes[0..dictionary_length], z.finish, &out);
    try testing.expectEqualStrings("dictionary words and more words", out[0..inflated]);
    // A raw inflate takes its dictionary up front.
    const raw_deflate = try make_context(rt, binding.mode.deflateraw, 15, "raw words");
    defer free_context(raw_deflate);
    const raw_length = run(raw_deflate, "raw words raw words", z.finish, &packed_bytes);
    const raw_inflate = try make_context(rt, binding.mode.inflateraw, 15, "raw words");
    defer free_context(raw_inflate);
    const raw_out = run(raw_inflate, packed_bytes[0..raw_length], z.finish, &out);
    try testing.expectEqualStrings("raw words raw words", out[0..raw_out]);
    // Any other code is a "Zlib error" unless zlib has a message.
    const other = try make_context(rt, binding.mode.inflate, 0, "");
    defer free_context(other);
    other.err = z.mem_error;
    try testing.expectEqualStrings("Zlib error", other.get_error_info().message.?);
}

test "params, reset and close follow node's ZlibContext" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const deflater = try make_context(rt, binding.mode.deflate, 15, "");
    defer free_context(deflater);
    try testing.expect(!deflater.set_params(9, z.filtered).is_error());
    try testing.expect(deflater.zlib_init_done);
    var out: [128]u8 = undefined;
    _ = run(deflater, "first", z.finish, &out);
    try testing.expect(!deflater.reset_stream().is_error());
    const second = run(deflater, "second", z.finish, &out);
    try testing.expect(second > 0);
    // An incomplete gzip member that has given output cannot be reset.
    const gzip = try make_context(rt, binding.mode.gzip, 15, "");
    defer free_context(gzip);
    _ = run(gzip, "part", z.sync_flush, &out);
    const refused = gzip.reset_stream();
    try testing.expectEqualStrings("ERR_ZLIB_INCOMPLETE_FRAME", refused.code.?);
    try testing.expectEqual(z.stream_error, refused.err);
    // UNZIP detects the header again after a reset.
    const unzip = try make_context(rt, binding.mode.unzip, 0, "");
    defer free_context(unzip);
    _ = run(unzip, &.{0x1f}, z.no_flush, &out);
    try testing.expectEqual(@as(u8, 1), unzip.gzip_id_bytes_read);
    try testing.expect(!unzip.reset_stream().is_error());
    try testing.expectEqual(binding.mode.unzip, unzip.mode);
    try testing.expectEqual(@as(u8, 0), unzip.gzip_id_bytes_read);
    // params on an inflate does nothing; close before init only drops the dictionary.
    const inflater = try make_context(rt, binding.mode.inflate, 0, "words");
    try testing.expect(!inflater.set_params(1, 0).is_error());
    inflater.close();
    try testing.expectEqual(binding.mode.none, inflater.mode);
    testing.allocator.destroy(inflater);
    const fresh = try make_context(rt, binding.mode.inflate, 0, "words");
    fresh.close();
    try testing.expectEqual(@as(usize, 0), fresh.dictionary.len);
    testing.allocator.destroy(fresh);
}

test "the binding's Zlib class writes, calls back, checks its buffers and reports errors" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    _ = modules.export_of("node:zlib", "default");
    const state = node_shared.make_state(rt);
    node_shared.state_set(rt, state, "ERR_INVALID_THIS", try node_shared.read_global(rt, "TypeError"));
    const class = try binding.create_zlib_binding_class(rt, state);
    const handle = try u.construct(rt, class, &.{u.number(@floatFromInt(binding.mode.deflate))});
    const write_result = try u.construct_global(rt, "Uint32Array", &.{u.number(2)});
    const callbacks = u.array(rt);
    node_shared.state_set(rt, state, "callbacks", callbacks);
    const callback = node_shared.make_plain_function(rt, record_callback, "", 0, state);
    _ = try u.call(rt, handle, "init", &.{ u.number(15), u.number(-1), u.number(8), u.number(0), write_result, callback, value_module.undefined_value });
    const buffer_class = try node_shared.read_global(rt, "Buffer");
    const input = try u.call(rt, buffer_class, "from", &.{u.text(rt, "abcabcabc")});
    const out = try u.call(rt, buffer_class, "alloc", &.{u.number(64)});
    _ = try u.call(rt, handle, "writeSync", &.{ u.number(4), input, u.number(0), u.number(9), out, u.number(0), u.number(64) });
    try testing.expectEqual(@as(f64, 0), u.num(try u.get(rt, write_result, "1")));
    try testing.expect(u.num(try u.get(rt, write_result, "0")) < 64);
    _ = try u.call(rt, handle, "reset", &.{});
    _ = try u.call(rt, handle, "params", &.{ u.number(1), u.number(0) });
    _ = try u.call(rt, handle, "write", &.{ u.number(4), value_module.null_value, u.number(0), u.number(0), out, u.number(0), u.number(64) });
    try testing.expectEqual(event_loop.Outcome.completed, event_loop.run_event_loop(rt));
    try testing.expectEqual(@as(u64, 1), try u.length_of(rt, callbacks));
    // A buffer past its end is a RangeError with node's code.
    const thrown = u.call(rt, handle, "writeSync", &.{ u.number(0), input, u.number(5), u.number(9), out, u.number(0), u.number(64) });
    try testing.expectError(error.Thrown, thrown);
    const caught = u.take_exception(rt);
    try testing.expect(u.is_text(rt, try u.get(rt, caught, "code"), "ERR_OUT_OF_RANGE"));
    const thrown_out = u.call(rt, handle, "writeSync", &.{ u.number(0), input, u.number(0), u.number(9), out, u.number(60), u.number(64) });
    try testing.expectError(error.Thrown, thrown_out);
    _ = u.take_exception(rt);
    // An inflate handle given bad data calls onerror with zlib's message, errno and code.
    const inflate = try u.construct(rt, class, &.{u.number(@floatFromInt(binding.mode.inflate))});
    try u.put(rt, inflate, "onerror", node_shared.make_plain_function(rt, record_error, "", 3, state));
    _ = try u.call(rt, inflate, "init", &.{ u.number(0), u.number(-1), u.number(8), u.number(0), write_result, callback, try u.call(rt, buffer_class, "from", &.{u.text(rt, "dict")}), value_module.true_value });
    _ = try u.call(rt, inflate, "writeSync", &.{ u.number(4), input, u.number(0), u.number(9), out, u.number(0), u.number(64) });
    const failure = try u.held(rt, state, "error");
    try testing.expect(u.is_text(rt, failure, "incorrect header check|-3|Z_DATA_ERROR"));
    _ = try u.call(rt, inflate, "write", &.{ u.number(4), input, u.number(0), u.number(9), out, u.number(0), u.number(64) });
    _ = try u.call(rt, inflate, "close", &.{});
    try testing.expectEqual(event_loop.Outcome.completed, event_loop.run_event_loop(rt));
    _ = try u.call(rt, handle, "close", &.{});
    // A handle that is not one is refused.
    const plain = u.plain(rt);
    try testing.expectError(error.Thrown, u.invoke(rt, try u.get(rt, try u.get(rt, class, "prototype"), "close"), plain, &.{}));
    _ = u.take_exception(rt);
}

fn record_callback(rt: *Runtime, call_info: *const @import("define.zig").NativeCall) runtime_state.Thrown!value_module.Value {
    const state = node_shared.state_of(call_info);
    try u.push(rt, try u.held(rt, state, "callbacks"), u.number(1));
    return value_module.undefined_value;
}

fn record_error(rt: *Runtime, call_info: *const @import("define.zig").NativeCall) runtime_state.Thrown!value_module.Value {
    const state = node_shared.state_of(call_info);
    const joined = try u.call(rt, u.array(rt), "concat", &.{ u.argument(call_info, 0), u.argument(call_info, 1), u.argument(call_info, 2) });
    node_shared.state_set(rt, state, "error", try u.call(rt, joined, "join", &.{u.text(rt, "|")}));
    return value_module.undefined_value;
}

test "gzip_os_code gives the system byte node's zlib writes on each system" {
    try testing.expectEqual(@as(c_int, 3), binding.gzip_os_code(.linux));
    try testing.expectEqual(@as(c_int, 19), binding.gzip_os_code(.macos));
    try testing.expectEqual(@as(c_int, 10), binding.gzip_os_code(.windows));
}

test "brotli's encoder compresses and its decoder gives the bytes back, with parameters and a dictionary" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const gpa = runtime_state.system_allocator(rt);
    const text = "brotli brotli brotli, the dictionary words and the text, brotli";
    var encoder: binding.BrotliEncoderContext = .{ .rt = rt };
    defer encoder.release_native(rt);
    encoder.set_mode(binding.mode.brotli_encode);
    var dictionary: std.ArrayList(u8) = .empty;
    try dictionary.appendSlice(gpa, "the dictionary words");
    try testing.expect(!encoder.init(dictionary).is_error());
    // BROTLI_PARAM_QUALITY is 1; a value past 11 is clamped by brotli, so it succeeds.
    try testing.expect(!encoder.set_params(1, 5).is_error());
    try testing.expect(!encoder.set_params(1, 6).is_error());
    try testing.expectEqual(@as(usize, 1), encoder.params.items.len);
    try testing.expectEqual(@as(u32, 6), encoder.params.items[0][1]);
    // An unknown parameter is refused.
    const refused = encoder.set_params(200, 1);
    try testing.expectEqualStrings("ERR_BROTLI_PARAM_SET_FAILED", refused.code.?);
    var packed_bytes: [512]u8 = undefined;
    encoder.set_buffers(text.ptr, text.len, &packed_bytes, packed_bytes.len);
    encoder.set_flush(binding.brotli.operation_finish);
    encoder.do_thread_pool_work();
    try testing.expect(!encoder.get_error_info().is_error());
    const offsets = encoder.get_after_write_offsets();
    try testing.expectEqual(@as(u32, 0), offsets[0]);
    const packed_length = packed_bytes.len - offsets[1];
    // The decoder needs the same dictionary.
    var decoder: binding.BrotliDecoderContext = .{ .rt = rt };
    defer decoder.release_native(rt);
    decoder.set_mode(binding.mode.brotli_decode);
    var decoder_dictionary: std.ArrayList(u8) = .empty;
    try decoder_dictionary.appendSlice(gpa, "the dictionary words");
    try testing.expect(!decoder.init(decoder_dictionary).is_error());
    var out: [256]u8 = undefined;
    decoder.set_buffers(&packed_bytes, @intCast(packed_length), &out, out.len);
    decoder.set_flush(binding.brotli.operation_finish);
    decoder.do_thread_pool_work();
    try testing.expect(!decoder.get_error_info().is_error());
    try testing.expectEqualStrings(text, out[0 .. out.len - decoder.get_after_write_offsets()[1]]);
    // A reset keeps the dictionary and the parameters.
    try testing.expect(!encoder.reset_stream().is_error());
    try testing.expectEqual(@as(usize, 20), encoder.dictionary.items.len);
    try testing.expectEqual(@as(usize, 1), encoder.params.items.len);
    // A parameter can be set only before the decoder starts, so after a reset.
    try testing.expect(decoder.set_params(0, 1).is_error());
    try testing.expect(!decoder.reset_stream().is_error());
    try testing.expect(!decoder.set_params(0, 1).is_error());
    try testing.expect(!decoder.reset_stream().is_error());
    try testing.expectEqual(@as(usize, 1), decoder.params.items.len);
    // Cut-off input finished with BROTLI_OPERATION_FINISH is zlib's unexpected end.
    decoder.set_buffers(&packed_bytes, 3, &out, out.len);
    decoder.do_thread_pool_work();
    const ended = decoder.get_error_info();
    try testing.expectEqualStrings("unexpected end of file", ended.message.?);
    try testing.expectEqualStrings("Z_BUF_ERROR", ended.code.?);
    // Bad input is brotli's error, named with ERR_ before it.
    try testing.expect(!decoder.reset_stream().is_error());
    const garbage = [_]u8{ 0xff, 0xff, 0xff, 0xff, 0xff, 0xff };
    decoder.set_buffers(&garbage, garbage.len, &out, out.len);
    decoder.do_thread_pool_work();
    const bad = decoder.get_error_info();
    try testing.expectEqualStrings("Decompression failed", bad.message.?);
    try testing.expect(std.mem.startsWith(u8, bad.code.?, "ERR__ERROR_FORMAT_"));
    // A failed compression is ERR_BROTLI_COMPRESSION_FAILED.
    encoder.last_result = false;
    try testing.expectEqualStrings("ERR_BROTLI_COMPRESSION_FAILED", encoder.get_error_info().code.?);
    encoder.close();
    try testing.expectEqual(binding.mode.none, encoder.mode);
    try testing.expectEqual(@as(?*binding.brotli.EncoderState, null), encoder.state);
}

test "zstd's compressor and decompressor round-trip frames, pledge sizes and tell trailing input apart" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const text = "zstd zstd zstd and some more text for zstd to compress";
    var compressor: binding.ZstdCompressContext = .{ .rt = rt };
    defer compressor.release_native(rt);
    try testing.expect(!compressor.init(text.len, "", false).is_error());
    // ZSTD_c_compressionLevel is 100.
    try testing.expect(!compressor.set_parameter(100, 3).is_error());
    try testing.expectEqualStrings("ERR_ZSTD_PARAM_SET_FAILED", compressor.set_parameter(9999, 1).code.?);
    var packed_bytes: [512]u8 = undefined;
    compressor.set_buffers(text.ptr, text.len, &packed_bytes, packed_bytes.len);
    compressor.set_flush(binding.zstd.e_end);
    compressor.do_thread_pool_work();
    try testing.expect(!compressor.get_error_info().is_error());
    try testing.expect(compressor.frame_complete);
    const packed_length = packed_bytes.len - compressor.get_after_write_offsets()[1];
    // Ending an ended frame again gives nothing.
    var extra: [64]u8 = undefined;
    compressor.set_buffers(null, 0, &extra, extra.len);
    compressor.do_thread_pool_work();
    try testing.expectEqual(@as(u32, extra.len), compressor.get_after_write_offsets()[1]);
    // A pledge that does not match the input is ZSTD_error_srcSize_wrong.
    try testing.expect(!compressor.init(3, "", false).is_error());
    compressor.set_buffers(text.ptr, 2, &extra, extra.len);
    compressor.set_flush(binding.zstd.e_end);
    compressor.do_thread_pool_work();
    try testing.expectEqualStrings("ZSTD_error_srcSize_wrong", compressor.get_error_info().code.?);
    // A frame that has given output cannot be reset until it ends.
    try testing.expect(!compressor.init(binding.zstd.contentsize_unknown, "", false).is_error());
    compressor.set_buffers(text.ptr, text.len, &extra, extra.len);
    compressor.set_flush(binding.zstd.e_flush);
    compressor.do_thread_pool_work();
    try testing.expectEqualStrings("ERR_ZLIB_INCOMPLETE_FRAME", compressor.reset_stream().code.?);
    compressor.frame_output_emitted = false;
    try testing.expect(!compressor.reset_stream().is_error());

    var decompressor: binding.ZstdDecompressContext = .{ .rt = rt };
    defer decompressor.release_native(rt);
    try testing.expect(!decompressor.init(binding.zstd.contentsize_unknown, "", false).is_error());
    // Two frames and trailing junk: both frames come out and the junk is ignored.
    var input: [1100]u8 = undefined;
    @memcpy(input[0..packed_length], packed_bytes[0..packed_length]);
    @memcpy(input[packed_length .. packed_length * 2], packed_bytes[0..packed_length]);
    @memcpy(input[packed_length * 2 ..][0..4], "junk");
    var out: [256]u8 = undefined;
    decompressor.set_buffers(&input, @intCast(packed_length * 2 + 4), &out, out.len);
    decompressor.set_flush(binding.zstd.e_end);
    decompressor.do_thread_pool_work();
    try testing.expect(!decompressor.get_error_info().is_error());
    const got = out.len - decompressor.get_after_write_offsets()[1];
    try testing.expectEqualStrings(text ++ text, out[0..got]);
    try testing.expect(decompressor.ignoring_trailing_input);
    // With rejectGarbageAfterEnd the junk is an error.
    try testing.expect(!decompressor.init(binding.zstd.contentsize_unknown, "", true).is_error());
    @memcpy(input[packed_length..][0..4], "junk");
    decompressor.set_buffers(&input, @intCast(packed_length + 4), &out, out.len);
    decompressor.do_thread_pool_work();
    try testing.expectEqualStrings("ERR_TRAILING_JUNK_AFTER_STREAM_END", decompressor.get_error_info().code.?);
    // A cut-off frame is an unexpected end; bad data is zstd's own error.
    try testing.expect(!decompressor.reset_stream().is_error());
    decompressor.set_buffers(&input, @intCast(packed_length - 3), &out, out.len);
    decompressor.do_thread_pool_work();
    try testing.expectEqualStrings("Z_BUF_ERROR", decompressor.get_error_info().code.?);
    try testing.expect(!decompressor.reset_stream().is_error());
    decompressor.set_buffers("not a zstd frame", 16, &out, out.len);
    decompressor.do_thread_pool_work();
    try testing.expectEqualStrings("ZSTD_error_prefix_unknown", decompressor.get_error_info().code.?);
    // ZSTD_d_windowLogMax is 100; a parameter is taken only between frames.
    try testing.expect(!decompressor.reset_stream().is_error());
    try testing.expect(!decompressor.set_parameter(100, 27).is_error());
    try testing.expectEqualStrings("ERR_ZSTD_PARAM_SET_FAILED", decompressor.set_parameter(9999, 1).code.?);
}

test "zstd_strerror names node's codes and calls the rest generic" {
    try testing.expectEqualStrings("ZSTD_error_no_error", binding.zstd_strerror(0));
    try testing.expectEqualStrings("ZSTD_error_srcSize_wrong", binding.zstd_strerror(72));
    try testing.expectEqualStrings("ZSTD_error_GENERIC", binding.zstd_strerror(49));
    try testing.expectEqualStrings("ZSTD_error_GENERIC", binding.zstd_strerror(100));
}

test "ErrorText keeps at most its capacity and record_brotli_param replaces a key's value" {
    var text: binding.ErrorText = .{};
    text.set(&.{ "ERR_", "SOMETHING" });
    try testing.expectEqualStrings("ERR_SOMETHING", text.slice());
    const long = "x" ** 200;
    text.set(&.{long});
    try testing.expectEqual(binding.error_text_capacity, text.slice().len);
    text.clear();
    try testing.expectEqualStrings("", text.slice());
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    var params: std.ArrayList([2]u32) = .empty;
    defer params.deinit(runtime_state.system_allocator(host.rt));
    binding.record_brotli_param(host.rt, &params, 1, 5);
    binding.record_brotli_param(host.rt, &params, 2, 7);
    binding.record_brotli_param(host.rt, &params, 1, 9);
    try testing.expectEqual(@as(usize, 2), params.items.len);
    try testing.expectEqual(@as(u32, 9), params.items[0][1]);
}

test "is_int32, is_uint32 and is_safe_js_int follow V8 and node" {
    try testing.expect(binding.is_int32(u.number(-2147483648)));
    try testing.expect(!binding.is_int32(u.number(2147483648)));
    try testing.expect(!binding.is_int32(u.number(-0.0)));
    try testing.expect(!binding.is_int32(u.number(1.5)));
    try testing.expect(binding.is_uint32(u.number(4294967295)));
    try testing.expect(!binding.is_uint32(u.number(-1)));
    try testing.expect(!binding.is_uint32(value_module.undefined_value));
    try testing.expect(binding.is_safe_js_int(u.number(9007199254740991)));
    try testing.expect(!binding.is_safe_js_int(u.number(9007199254740992)));
    try testing.expect(!binding.is_safe_js_int(u.number(std.math.inf(f64))));
    try testing.expect(!binding.is_safe_js_int(u.number(0.5)));
}

test "zlib_crc32 and extend_crc32c give zlib's and abseil's results" {
    try testing.expectEqual(@as(u32, 0xcbf43926), binding.zlib_crc32(0, "123456789"));
    try testing.expectEqual(@as(u32, 0xe3069283), binding.extend_crc32c(0, "123456789"));
    // Continuing from a value gives the CRC of the whole.
    try testing.expectEqual(binding.extend_crc32c(0, "123456789"), binding.extend_crc32c(binding.extend_crc32c(0, "1234"), "56789"));
    try testing.expectEqual(binding.zlib_crc32(0, "123456789"), binding.zlib_crc32(binding.zlib_crc32(0, "12345"), "6789"));
    try testing.expectEqual(@as(u32, 0), binding.zlib_crc32(0, ""));
}

test "the binding object has node's classes, crc32, crc32c and ZLIB_VERSION, and brotli and zstd handles work" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    _ = modules.export_of("node:zlib", "default");
    const state = node_shared.make_state(rt);
    node_shared.state_set(rt, state, "ERR_INVALID_THIS", try node_shared.read_global(rt, "TypeError"));
    const target = u.plain(rt);
    try binding.create_zlib_binding(rt, state, target);
    try testing.expect(u.is_text(rt, try u.get(rt, target, "ZLIB_VERSION"), "1.3.1"));
    const buffer_class = try node_shared.read_global(rt, "Buffer");
    const data = try u.call(rt, buffer_class, "from", &.{u.text(rt, "123456789")});
    try testing.expectEqual(@as(f64, 0xcbf43926), u.num(try u.call(rt, target, "crc32", &.{ data, u.number(0) })));
    try testing.expectEqual(@as(f64, 0xe3069283), u.num(try u.call(rt, target, "crc32c", &.{ u.text(rt, "123456789"), u.number(0) })));
    const callbacks = u.array(rt);
    node_shared.state_set(rt, state, "callbacks", callbacks);
    const callback = node_shared.make_plain_function(rt, record_callback, "", 0, state);
    const write_result = try u.construct_global(rt, "Uint32Array", &.{u.number(2)});
    const params = try u.construct_global(rt, "Uint32Array", &.{u.number(10)});
    _ = try u.call(rt, params, "fill", &.{u.number(-1)});
    const input = try u.call(rt, buffer_class, "from", &.{u.text(rt, "abcabcabc")});
    const out = try u.call(rt, buffer_class, "alloc", &.{u.number(64)});
    // BrotliEncoder: init(params, writeResult, writeCallback, dictionary).
    const encoder = try u.construct(rt, try u.get(rt, target, "BrotliEncoder"), &.{u.number(@floatFromInt(binding.mode.brotli_encode))});
    _ = try u.call(rt, encoder, "init", &.{ params, write_result, callback, value_module.undefined_value });
    _ = try u.call(rt, encoder, "writeSync", &.{ u.number(2), input, u.number(0), u.number(9), out, u.number(0), u.number(64) });
    try testing.expectEqual(@as(f64, 0), u.num(try u.get(rt, write_result, "1")));
    try testing.expect(u.num(try u.get(rt, write_result, "0")) < 64);
    _ = try u.call(rt, encoder, "params", &.{});
    _ = try u.call(rt, encoder, "reset", &.{});
    // A dictionary that is not a view is ERR_INVALID_ARG_TYPE.
    const decoder = try u.construct(rt, try u.get(rt, target, "BrotliDecoder"), &.{u.number(@floatFromInt(binding.mode.brotli_decode))});
    try testing.expectError(error.Thrown, u.call(rt, decoder, "init", &.{ params, write_result, callback, u.text(rt, "dict") }));
    const caught = u.take_exception(rt);
    try testing.expect(u.is_text(rt, try u.get(rt, caught, "code"), "ERR_INVALID_ARG_TYPE"));
    // ZstdCompress: init(params, pledgedSrcSize, writeResult, writeCallback, dictionary, reject).
    const compressor = try u.construct(rt, try u.get(rt, target, "ZstdCompress"), &.{});
    try testing.expectError(error.Thrown, u.call(rt, compressor, "init", &.{ params, u.text(rt, "9"), write_result, callback }));
    try testing.expect(u.is_text(rt, try u.get(rt, u.take_exception(rt), "code"), "ERR_INVALID_ARG_TYPE"));
    try testing.expectError(error.Thrown, u.call(rt, compressor, "init", &.{ params, u.number(0.5), write_result, callback }));
    try testing.expect(u.is_text(rt, try u.get(rt, u.take_exception(rt), "code"), "ERR_OUT_OF_RANGE"));
    try testing.expectError(error.Thrown, u.call(rt, compressor, "init", &.{ params, u.number(-1), write_result, callback }));
    try testing.expect(u.is_text(rt, try u.get(rt, u.take_exception(rt), "code"), "ERR_OUT_OF_RANGE"));
    _ = try u.call(rt, compressor, "init", &.{ params, u.number(9), write_result, callback, value_module.undefined_value, value_module.false_value });
    _ = try u.call(rt, compressor, "write", &.{ u.number(2), input, u.number(0), u.number(9), out, u.number(0), u.number(64) });
    try testing.expectEqual(event_loop.Outcome.completed, event_loop.run_event_loop(rt));
    try testing.expectEqual(@as(u64, 1), try u.length_of(rt, callbacks));
    _ = try u.call(rt, compressor, "close", &.{});
    const decompressor = try u.construct(rt, try u.get(rt, target, "ZstdDecompress"), &.{});
    _ = try u.call(rt, decompressor, "init", &.{ params, value_module.undefined_value, write_result, callback, try u.call(rt, buffer_class, "from", &.{u.text(rt, "dictionary")}) });
    _ = try u.call(rt, decompressor, "close", &.{});
    // A Zlib method given a brotli handle is refused, as ASSIGN_OR_RETURN_UNWRAP refuses it.
    const zlib_close = try u.get(rt, try u.get(rt, try u.get(rt, target, "Zlib"), "prototype"), "close");
    try testing.expectError(error.Thrown, u.invoke(rt, zlib_close, encoder, &.{}));
    _ = u.take_exception(rt);
    _ = try u.call(rt, encoder, "close", &.{});
    _ = try u.call(rt, decoder, "close", &.{});
}
