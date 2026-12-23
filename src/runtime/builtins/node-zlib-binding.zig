//
// node's internalBinding('zlib').Zlib for the zlib modes (DEFLATE to UNZIP): a port of
// node_zlib.cc's ZlibContext, CompressionStream and ZlibStream over zlib 1.3.1, which
// build.zig links unmodified into the runtime. A handle is constructed with its mode, set up
// with init, and given work with write, which runs zlib and calls back in a later turn as
// node's thread pool work does, or writeSync, which runs it at once; params, reset and close
// follow node's. zlib's state lives in a native resource, so the collector frees it when a
// program drops the handle, and its memory comes from the runtime's allocator with its size
// kept before each block, as node's AllocForZlib keeps it. docs/zlib.md explains it.
//
const std = @import("std");
const define = @import("define.zig");
const function = @import("../function.zig");
const native_resource = @import("../native-resource.zig");
const node_buffer = @import("node-buffer.zig");
const node_shared = @import("node-shared.zig");
const platform_module = @import("../platform.zig");
const runtime_state = @import("../runtime-state.zig");
const u = @import("node-undici-shared.zig");
const value_module = @import("../value.zig");

const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const undefined_value = value_module.undefined_value;
const null_value = value_module.null_value;

//
// zlib's version, which deflateInit2_ and inflateInit2_ check against the library's.
//
pub const zlib_version = "1.3.1";

//
// zlib's return codes and the flush values zlib.h defines.
//
pub const z = struct {
    pub const ok: c_int = 0;
    pub const stream_end: c_int = 1;
    pub const need_dict: c_int = 2;
    pub const errno: c_int = -1;
    pub const stream_error: c_int = -2;
    pub const data_error: c_int = -3;
    pub const mem_error: c_int = -4;
    pub const buf_error: c_int = -5;
    pub const version_error: c_int = -6;
    pub const no_flush: c_int = 0;
    pub const partial_flush: c_int = 1;
    pub const sync_flush: c_int = 2;
    pub const full_flush: c_int = 3;
    pub const finish: c_int = 4;
    pub const block: c_int = 5;
    pub const deflated: c_int = 8;
    pub const filtered: c_int = 1;
    pub const huffman_only: c_int = 2;
    pub const rle: c_int = 3;
    pub const fixed: c_int = 4;
    pub const default_strategy: c_int = 0;
    pub const min_windowbits: c_int = 8;
    pub const max_windowbits: c_int = 15;
    pub const min_level: c_int = -1;
    pub const max_level: c_int = 9;
    pub const min_memlevel: c_int = 1;
    pub const max_memlevel: c_int = 9;
};

//
// node_zlib.cc's node_zlib_mode.
//
pub const mode = struct {
    pub const none: i32 = 0;
    pub const deflate: i32 = 1;
    pub const inflate: i32 = 2;
    pub const gzip: i32 = 3;
    pub const gunzip: i32 = 4;
    pub const deflateraw: i32 = 5;
    pub const inflateraw: i32 = 6;
    pub const unzip: i32 = 7;
};

//
// The two bytes that start a gzip member.
//
pub const gzip_header_id1: u8 = 0x1f;
pub const gzip_header_id2: u8 = 0x8b;

//
// zlib's gz_header, as zlib.h lays it out: the gzip header deflateSetHeader writes.
//
pub const GzHeader = extern struct {
    text: c_int,
    time: c_ulong,
    xflags: c_int,
    os: c_int,
    extra: ?[*]u8,
    extra_len: c_uint,
    extra_max: c_uint,
    name: ?[*]u8,
    name_max: c_uint,
    comment: ?[*]u8,
    comm_max: c_uint,
    hcrc: c_int,
    done: c_int,
};

//
// The system byte zlib writes in a gzip header when it is built for each system, OS_CODE in
// zutil.h: 3 (Unix) for Linux, 19 for macOS and 10 for Windows, as node's zlib gives there.
// A runtime image is built once per processor and runs on every system, so the binding writes
// the byte of the system the program runs on through deflateSetHeader.
//
pub fn gzip_os_code(os: platform_module.Os) c_int {
    return switch (os) {
        .linux => 3,
        .macos => 19,
        .windows => 10,
    };
}

//
// zlib's z_stream, as zlib.h lays it out.
//
pub const ZStream = extern struct {
    next_in: ?[*]const u8,
    avail_in: c_uint,
    total_in: c_ulong,
    next_out: ?[*]u8,
    avail_out: c_uint,
    total_out: c_ulong,
    msg: ?[*:0]const u8,
    state: ?*anyopaque,
    zalloc: ?*const fn (?*anyopaque, c_uint, c_uint) callconv(.c) ?*anyopaque,
    zfree: ?*const fn (?*anyopaque, ?*anyopaque) callconv(.c) void,
    opaque_value: ?*anyopaque,
    data_type: c_int,
    adler: c_ulong,
    reserved: c_ulong,
};

extern fn deflateInit2_(strm: *ZStream, level: c_int, method: c_int, window_bits: c_int, mem_level: c_int, strategy: c_int, version: [*:0]const u8, stream_size: c_int) c_int;
extern fn inflateInit2_(strm: *ZStream, window_bits: c_int, version: [*:0]const u8, stream_size: c_int) c_int;
extern fn deflate(strm: *ZStream, flush: c_int) c_int;
extern fn inflate(strm: *ZStream, flush: c_int) c_int;
extern fn deflateEnd(strm: *ZStream) c_int;
extern fn inflateEnd(strm: *ZStream) c_int;
extern fn deflateReset(strm: *ZStream) c_int;
extern fn deflateSetHeader(strm: *ZStream, head: *GzHeader) c_int;
extern fn inflateReset(strm: *ZStream) c_int;
extern fn deflateParams(strm: *ZStream, level: c_int, strategy: c_int) c_int;
extern fn deflateSetDictionary(strm: *ZStream, dictionary: [*]const u8, length: c_uint) c_int;
extern fn inflateSetDictionary(strm: *ZStream, dictionary: [*]const u8, length: c_uint) c_int;

//
// CompressionStreamMemoryOwner's reserveSizeAndAlign: the bytes kept before each block zlib
// gets, which hold the block's size.
//
pub const reserve_size_and_align: usize = @max(@sizeOf(usize), 16);

//
// AllocForZlib: a block of items * size bytes, with its size kept before it, from the
// runtime's allocator. `data` is the context.
//
pub fn alloc_for_zlib(data: ?*anyopaque, items: c_uint, size: c_uint) callconv(.c) ?*anyopaque {
    const context: *ZlibContext = @ptrCast(@alignCast(data.?));
    const real_size = std.math.mul(usize, items, size) catch return null;
    const total = std.math.add(usize, real_size, reserve_size_and_align) catch return null;
    const memory = runtime_state.system_allocator(context.rt).alignedAlloc(u8, .@"16", total) catch return null;
    std.mem.writeInt(usize, memory[0..@sizeOf(usize)], total, .little);
    return memory.ptr + reserve_size_and_align;
}

//
// FreeForZlib: gives a block back, reading its size from before it.
//
pub fn free_for_zlib(data: ?*anyopaque, pointer: ?*anyopaque) callconv(.c) void {
    const block = pointer orelse return;
    const context: *ZlibContext = @ptrCast(@alignCast(data.?));
    const real: [*]align(16) u8 = @alignCast(@as([*]u8, @ptrCast(block)) - reserve_size_and_align);
    const total = std.mem.readInt(usize, real[0..@sizeOf(usize)], .little);
    runtime_state.system_allocator(context.rt).free(real[0..total]);
}

//
// CompressionError: a message, zlib's code name and its number, or no error.
//
pub const CompressionError = struct {
    message: ?[]const u8 = null,
    code: []const u8 = "",
    err: c_int = 0,

    pub fn is_error(self: CompressionError) bool {
        return self.message != null;
    }
};

//
// ZlibStrerror: the name of a zlib code.
//
pub fn zlib_strerror(err: c_int) []const u8 {
    return switch (err) {
        z.ok => "Z_OK",
        z.stream_end => "Z_STREAM_END",
        z.need_dict => "Z_NEED_DICT",
        z.errno => "Z_ERRNO",
        z.stream_error => "Z_STREAM_ERROR",
        z.data_error => "Z_DATA_ERROR",
        z.mem_error => "Z_MEM_ERROR",
        z.buf_error => "Z_BUF_ERROR",
        z.version_error => "Z_VERSION_ERROR",
        else => "Z_UNKNOWN_ERROR",
    };
}

//
// ZlibContext with the CompressionStream fields around it: zlib's stream, node's settings
// and the state of the write in progress.
//
pub const ZlibContext = struct {
    //
    // The runtime, for the allocator zlib's blocks come from.
    //
    rt: *Runtime,

    //
    // zlib's stream. It stays where the native resource put it, since zlib's state points back
    // to it.
    //
    strm: ZStream = std.mem.zeroes(ZStream),

    //
    // The mode, which UNZIP changes to INFLATE or GUNZIP once it has seen the header.
    //
    mode: i32 = mode.none,

    //
    // Whether the mode was UNZIP, so reset detects the header again.
    //
    auto_detect: bool = false,

    //
    // zlib's last return code and the flush of the write in progress.
    //
    err: c_int = z.ok,
    flush: c_int = z.no_flush,

    //
    // The settings init gave.
    //
    level: c_int = 0,
    window_bits: c_int = 0,
    mem_level: c_int = 0,
    strategy: c_int = 0,
    reject_garbage_after_end: bool = false,

    //
    // Whether deflateInit2 or inflateInit2 has run.
    //
    zlib_init_done: bool = false,

    //
    // The gzip header a GZIP stream writes, all zlib's defaults but the system byte, which
    // gzip_os_code gives for the system the program runs on. zlib keeps a pointer to it, so it
    // lives as long as the stream.
    //
    gzip_header: GzHeader = std.mem.zeroes(GzHeader),

    //
    // How many of the gzip header's two bytes UNZIP has seen.
    //
    gzip_id_bytes_read: u8 = 0,

    //
    // Whether the gzip member is complete, and whether it has given output, which reset checks.
    //
    stream_complete: bool = true,
    output_emitted: bool = false,

    //
    // The dictionary, owned, or empty.
    //
    dictionary: []u8 = &.{},

    //
    // CompressionStream's init_done_, write_in_progress_, pending_close_ and closed_.
    //
    init_done: bool = false,
    write_in_progress: bool = false,
    pending_close: bool = false,
    closed: bool = false,

    //
    // Called when the native resource is released: closes zlib's stream.
    //
    pub fn release_native(self: *ZlibContext, rt: *Runtime) void {
        _ = rt;
        self.close();
    }

    //
    // ZlibContext::Close: ends zlib's stream and drops the dictionary.
    //
    pub fn close(self: *ZlibContext) void {
        if (!self.zlib_init_done) {
            self.free_dictionary();
            self.mode = mode.none;
            return;
        }
        std.debug.assert(self.mode <= mode.unzip);
        var status: c_int = z.ok;
        if (self.mode == mode.deflate or self.mode == mode.gzip or self.mode == mode.deflateraw) {
            status = deflateEnd(&self.strm);
        } else if (self.mode == mode.inflate or self.mode == mode.gunzip or self.mode == mode.inflateraw or self.mode == mode.unzip) {
            status = inflateEnd(&self.strm);
        }
        std.debug.assert(status == z.ok or status == z.data_error);
        self.mode = mode.none;
        self.zlib_init_done = false;
        self.free_dictionary();
    }

    fn free_dictionary(self: *ZlibContext) void {
        if (self.dictionary.len > 0) runtime_state.system_allocator(self.rt).free(self.dictionary);
        self.dictionary = &.{};
    }

    //
    // ZlibContext::SetMode.
    //
    pub fn set_mode(self: *ZlibContext, given: i32) void {
        if (given == mode.unzip) self.auto_detect = true;
        self.mode = given;
    }

    //
    // ZlibContext::Init: keeps the settings, with windowBits adjusted for gzip, auto-detection
    // and raw streams. zlib itself starts on the first write.
    //
    pub fn init(self: *ZlibContext, level: c_int, window_bits: c_int, mem_level: c_int, strategy: c_int, reject_garbage_after_end: bool, dictionary: []u8) void {
        self.strm.zalloc = alloc_for_zlib;
        self.strm.zfree = free_for_zlib;
        self.strm.opaque_value = self;
        if (!(window_bits == 0 and (self.mode == mode.inflate or self.mode == mode.gunzip or self.mode == mode.unzip))) {
            std.debug.assert(window_bits >= z.min_windowbits and window_bits <= z.max_windowbits);
        }
        std.debug.assert(level >= z.min_level and level <= z.max_level);
        std.debug.assert(mem_level >= z.min_memlevel and mem_level <= z.max_memlevel);
        std.debug.assert(strategy == z.filtered or strategy == z.huffman_only or strategy == z.rle or strategy == z.fixed or strategy == z.default_strategy);
        self.level = level;
        self.window_bits = window_bits;
        self.mem_level = mem_level;
        self.strategy = strategy;
        self.reject_garbage_after_end = reject_garbage_after_end;
        self.flush = z.no_flush;
        self.err = z.ok;
        self.stream_complete = true;
        self.output_emitted = false;
        if (self.mode == mode.gzip or self.mode == mode.gunzip) self.window_bits += 16;
        if (self.mode == mode.unzip) self.window_bits += 32;
        if (self.mode == mode.deflateraw or self.mode == mode.inflateraw) self.window_bits *= -1;
        self.dictionary = dictionary;
    }

    //
    // ZlibContext::InitZlib: deflateInit2 or inflateInit2 on the first call, then the
    // dictionary. Returns whether this was the first call.
    //
    pub fn init_zlib(self: *ZlibContext) bool {
        if (self.zlib_init_done) return false;
        self.strm.msg = null;
        switch (self.mode) {
            mode.deflate, mode.gzip, mode.deflateraw => {
                self.err = deflateInit2_(&self.strm, self.level, z.deflated, self.window_bits, self.mem_level, self.strategy, zlib_version, @sizeOf(ZStream));
            },
            mode.inflate, mode.gunzip, mode.inflateraw, mode.unzip => {
                self.err = inflateInit2_(&self.strm, self.window_bits, zlib_version, @sizeOf(ZStream));
            },
            else => unreachable,
        }
        if (self.err != z.ok) {
            self.free_dictionary();
            self.mode = mode.none;
            return true;
        }
        // Departure from node_zlib.cc, which leaves the header to zlib: the system byte zlib
        // was built with would be the runtime image's, not the system's, so it is set here.
        if (self.mode == mode.gzip) {
            self.gzip_header.os = gzip_os_code(self.rt.platform.os);
            self.err = deflateSetHeader(&self.strm, &self.gzip_header);
            std.debug.assert(self.err == z.ok);
        }
        _ = self.set_dictionary();
        self.zlib_init_done = true;
        return true;
    }

    //
    // ZlibContext::SetDictionary: deflate and raw inflate take the dictionary now; the other
    // inflates take it when zlib asks for it.
    //
    pub fn set_dictionary(self: *ZlibContext) CompressionError {
        if (self.dictionary.len == 0) return .{};
        self.err = z.ok;
        switch (self.mode) {
            mode.deflate, mode.deflateraw => {
                self.err = deflateSetDictionary(&self.strm, self.dictionary.ptr, @intCast(self.dictionary.len));
            },
            mode.inflateraw => {
                self.err = inflateSetDictionary(&self.strm, self.dictionary.ptr, @intCast(self.dictionary.len));
            },
            else => {},
        }
        if (self.err != z.ok) return self.error_for_message("Failed to set dictionary");
        return .{};
    }

    //
    // ZlibContext::SetParams: deflateParams for the deflate modes.
    //
    pub fn set_params(self: *ZlibContext, level: c_int, strategy: c_int) CompressionError {
        const first_init_call = self.init_zlib();
        if (first_init_call and self.err != z.ok) {
            return self.error_for_message("Failed to init stream before set parameters");
        }
        self.err = z.ok;
        switch (self.mode) {
            mode.deflate, mode.deflateraw => {
                self.err = deflateParams(&self.strm, level, strategy);
            },
            else => {},
        }
        if (self.err != z.ok and self.err != z.buf_error) {
            return self.error_for_message("Failed to set parameters");
        }
        return .{};
    }

    //
    // ZlibContext::ResetStream: refuses an incomplete gzip member that has given output, then
    // starts the header detection again and resets zlib's stream.
    //
    pub fn reset_stream(self: *ZlibContext) CompressionError {
        if (self.mode == mode.gzip and !self.stream_complete and self.output_emitted) {
            return .{
                .message = "Cannot reset a gzip stream with an incomplete member; end the stream or start a new gzip compressor",
                .code = "ERR_ZLIB_INCOMPLETE_FRAME",
                .err = z.stream_error,
            };
        }
        if (self.auto_detect) {
            self.mode = mode.unzip;
            self.gzip_id_bytes_read = 0;
        }
        return self.reset_z_stream();
    }

    //
    // ZlibContext::ResetZStream.
    //
    pub fn reset_z_stream(self: *ZlibContext) CompressionError {
        const first_init_call = self.init_zlib();
        if (first_init_call and self.err != z.ok) {
            return self.error_for_message("Failed to init stream before reset");
        }
        self.err = z.ok;
        switch (self.mode) {
            mode.deflate, mode.deflateraw, mode.gzip => self.err = deflateReset(&self.strm),
            mode.inflate, mode.inflateraw, mode.gunzip, mode.unzip => self.err = inflateReset(&self.strm),
            else => {},
        }
        if (self.err != z.ok) return self.error_for_message("Failed to reset stream");
        self.stream_complete = true;
        self.output_emitted = false;
        return self.set_dictionary();
    }

    //
    // ZlibContext::SetBuffers.
    //
    pub fn set_buffers(self: *ZlibContext, in: ?[*]const u8, in_len: u32, out: [*]u8, out_len: u32) void {
        self.strm.avail_in = in_len;
        self.strm.next_in = in;
        self.strm.avail_out = out_len;
        self.strm.next_out = out;
    }

    //
    // ZlibContext::DoThreadPoolWork: deflate, or inflate with UNZIP's header detection, the
    // dictionary zlib asks for and the next gzip member.
    //
    pub fn do_thread_pool_work(self: *ZlibContext) void {
        const first_init_call = self.init_zlib();
        if (first_init_call and self.err != z.ok) return;
        var next_expected_header_byte: ?[*]const u8 = null;
        var inflate_now = false;
        switch (self.mode) {
            mode.deflate, mode.gzip, mode.deflateraw => {
                const out_before = self.strm.avail_out;
                self.err = deflate(&self.strm, self.flush);
                if (out_before > self.strm.avail_out) self.output_emitted = true;
                if (self.err == z.stream_end) {
                    self.stream_complete = true;
                    self.output_emitted = false;
                } else if (self.err == z.ok or self.err == z.buf_error) {
                    self.stream_complete = false;
                }
            },
            mode.unzip => {
                if (self.strm.avail_in > 0) next_expected_header_byte = self.strm.next_in;
                detect: {
                    if (self.gzip_id_bytes_read == 0) {
                        const byte = next_expected_header_byte orelse break :detect;
                        if (byte[0] == gzip_header_id1) {
                            self.gzip_id_bytes_read = 1;
                            next_expected_header_byte = byte + 1;
                            if (self.strm.avail_in == 1) break :detect;
                        } else {
                            self.mode = mode.inflate;
                            break :detect;
                        }
                    }
                    if (self.gzip_id_bytes_read == 1) {
                        const byte = next_expected_header_byte orelse break :detect;
                        if (byte[0] == gzip_header_id2) {
                            self.gzip_id_bytes_read = 2;
                            self.mode = mode.gunzip;
                        } else {
                            self.mode = mode.inflate;
                        }
                        break :detect;
                    }
                    unreachable;
                }
                inflate_now = true;
            },
            mode.inflate, mode.gunzip, mode.inflateraw => inflate_now = true,
            else => unreachable,
        }
        if (!inflate_now) return;
        self.err = inflate(&self.strm, self.flush);
        if (self.mode != mode.inflateraw and self.err == z.need_dict and self.dictionary.len > 0) {
            self.err = inflateSetDictionary(&self.strm, self.dictionary.ptr, @intCast(self.dictionary.len));
            if (self.err == z.ok) {
                self.err = inflate(&self.strm, self.flush);
            } else if (self.err == z.data_error) {
                self.err = z.need_dict;
            }
        }
        while (self.strm.avail_in > 0 and self.mode == mode.gunzip and self.err == z.stream_end and
            !self.reject_garbage_after_end and self.strm.next_in.?[0] != 0x00)
        {
            _ = self.reset_z_stream();
            self.err = inflate(&self.strm, self.flush);
        }
    }

    //
    // ZlibContext::ErrorForMessage: zlib's own message when it has one.
    //
    pub fn error_for_message(self: *ZlibContext, message: []const u8) CompressionError {
        var chosen = message;
        if (self.strm.msg) |given| chosen = std.mem.span(given);
        return .{ .message = chosen, .code = zlib_strerror(self.err), .err = self.err };
    }

    //
    // ZlibContext::GetErrorInfo: what counts as an error after a write.
    //
    pub fn get_error_info(self: *ZlibContext) CompressionError {
        switch (self.err) {
            z.ok, z.buf_error => {
                if (self.strm.avail_out != 0 and self.flush == z.finish) {
                    return self.error_for_message("unexpected end of file");
                }
            },
            z.stream_end => {},
            z.need_dict => {
                if (self.dictionary.len == 0) return self.error_for_message("Missing dictionary");
                return self.error_for_message("Bad dictionary");
            },
            else => return self.error_for_message("Zlib error"),
        }
        return .{};
    }
};

//
// Makes the binding's Zlib class and keeps it in the zlib module's state.
//
pub fn create_zlib_binding_class(rt: *Runtime, state: Value) Thrown!Value {
    node_shared.state_set(rt, state, "zlibHandles", try node_shared.make_weak_map(rt));
    const object_class = try u.global(rt, "Object");
    const class = try u.make_class(rt, state, construct_handle, "Zlib", 1, object_class);
    try u.method(rt, state, class, "write", handle_write, 7);
    try u.method(rt, state, class, "writeSync", handle_write_sync, 7);
    try u.method(rt, state, class, "close", handle_close, 0);
    try u.method(rt, state, class, "init", handle_init, 7);
    try u.method(rt, state, class, "params", handle_params, 2);
    try u.method(rt, state, class, "reset", handle_reset, 0);
    node_shared.state_set(rt, state, "ZlibHandle", class);
    return class;
}

//
// The record a handle keeps: its native context, writeResult and write callback.
//
fn record_of(rt: *Runtime, state: Value, handle: Value) Thrown!Value {
    const record = try node_shared.call_weak_map(rt, try node_shared.state_get(rt, state, "zlibHandles"), "get", &.{handle});
    if (record == undefined_value) return node_shared.throw_invalid_this(rt, state, "Zlib");
    return record;
}

//
// The handle's context, which must not have been released.
//
fn context_of(rt: *Runtime, record: Value) Thrown!*ZlibContext {
    return native_resource.get(ZlibContext, try u.get(rt, record, "context")).?;
}

//
// ZlibStream::New(mode).
//
fn construct_handle(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    try node_shared.require_new(rt, call_info, "Zlib");
    const self = try u.super_construct(rt, try u.global(rt, "Object"), &.{}, call_info.new_target);
    const given = argument(call_info, 0);
    std.debug.assert(value_module.is_number(given));
    var context: ZlibContext = .{ .rt = rt };
    context.set_mode(@intFromFloat(u.num(given)));
    const record = u.plain(rt);
    try u.put(rt, record, "context", native_resource.create(rt, ZlibContext, context));
    try u.put(rt, record, "writeResult", null_value);
    try u.put(rt, record, "callback", undefined_value);
    _ = try node_shared.call_weak_map(rt, try node_shared.state_get(rt, state, "zlibHandles"), "set", &.{ self, record });
    return self;
}

//
// init(windowBits, level, memLevel, strategy, writeResult, writeCallback, dictionary[,
// rejectGarbageAfterEnd]).
//
fn handle_init(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    std.debug.assert(call_info.arguments.len == 7 or call_info.arguments.len == 8);
    const record = try record_of(rt, state, call_info.this);
    const context = try context_of(rt, record);
    const conversions = @import("../conversions.zig");
    const window_bits: c_int = @intCast(try conversions.to_uint32(rt, argument(call_info, 0)));
    const level: c_int = try conversions.to_int32(rt, argument(call_info, 1));
    const mem_level: c_int = @intCast(try conversions.to_uint32(rt, argument(call_info, 2)));
    const strategy: c_int = @intCast(try conversions.to_uint32(rt, argument(call_info, 3)));
    try u.put(rt, record, "writeResult", argument(call_info, 4));
    const callback = argument(call_info, 5);
    std.debug.assert(@import("../object.zig").is_callable(callback));
    var dictionary: []u8 = &.{};
    const given = argument(call_info, 6);
    const buffer_class = try node_shared.read_global(rt, "Buffer");
    if (u.truthy(try u.call(rt, buffer_class, "isBuffer", &.{given}))) {
        const bytes = try node_buffer.bytes_argument(rt, given);
        if (bytes.len > 0) {
            dictionary = runtime_state.system_allocator(rt).dupe(u8, bytes) catch @import("node-crypto.zig").out_of_memory(rt);
        }
    }
    var reject_garbage_after_end = false;
    if (call_info.arguments.len == 8) {
        reject_garbage_after_end = argument(call_info, 7) == value_module.true_value;
    }
    try u.put(rt, record, "callback", callback);
    context.init_done = true;
    context.init(level, window_bits, mem_level, strategy, reject_garbage_after_end, dictionary);
    return undefined_value;
}

//
// params(level, strategy).
//
fn handle_params(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const record = try record_of(rt, state, call_info.this);
    const context = try context_of(rt, record);
    const conversions = @import("../conversions.zig");
    const level = try conversions.to_int32(rt, argument(call_info, 0));
    const strategy = try conversions.to_int32(rt, argument(call_info, 1));
    const err = context.set_params(level, strategy);
    if (err.is_error()) try emit_error(rt, call_info.this, context, err);
    return undefined_value;
}

//
// reset(): refuses a reset during a write, else resets the stream.
//
fn handle_reset(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const record = try record_of(rt, state, call_info.this);
    const context = try context_of(rt, record);
    if (context.write_in_progress) {
        const error_class = runtime_state.intrinsic(rt, .error_constructor);
        return u.throw_value(rt, try function.construct(rt, error_class, &.{u.text(rt, "Cannot reset zlib stream while a write is in progress")}, error_class));
    }
    const err = context.reset_stream();
    if (err.is_error()) try emit_error(rt, call_info.this, context, err);
    return undefined_value;
}

//
// close(): CompressionStream::Close, which waits for a write in progress.
//
fn handle_close(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const record = try record_of(rt, state, call_info.this);
    stream_close(try context_of(rt, record));
    return undefined_value;
}

fn stream_close(context: *ZlibContext) void {
    if (context.write_in_progress) {
        context.pending_close = true;
        return;
    }
    context.pending_close = false;
    context.closed = true;
    std.debug.assert(context.init_done);
    context.close();
}

//
// write(flush, in, in_off, in_len, out, out_off, out_len): runs zlib now and calls back in a
// later turn, as node's thread pool work does.
//
fn handle_write(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    return write_common(rt, call_info, true);
}

//
// writeSync(...): runs zlib and updates writeResult at once.
//
fn handle_write_sync(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    return write_common(rt, call_info, false);
}

//
// CompressionStream::Write's argument checks, then the write.
//
fn write_common(rt: *Runtime, call_info: *const NativeCall, comptime async_write: bool) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const conversions = @import("../conversions.zig");
    std.debug.assert(call_info.arguments.len == 7);
    std.debug.assert(argument(call_info, 0) != undefined_value);
    const flush = try conversions.to_uint32(rt, argument(call_info, 0));
    if (flush != z.no_flush and flush != z.partial_flush and flush != z.sync_flush and flush != z.full_flush and flush != z.finish and flush != z.block) {
        @panic("Invalid flush value");
    }
    var in: ?[*]const u8 = null;
    var in_len: u32 = 0;
    const in_value = argument(call_info, 1);
    if (in_value != null_value) {
        const in_off = try conversions.to_uint32(rt, argument(call_info, 2));
        in_len = try conversions.to_uint32(rt, argument(call_info, 3));
        const bytes = try node_buffer.bytes_argument(rt, in_value);
        if (@as(u64, in_off) + in_len > bytes.len) {
            return throw_out_of_range(rt, "input buffer is out of bounds");
        }
        in = bytes.ptr + in_off;
    }
    const out_value = argument(call_info, 4);
    const out_off = try conversions.to_uint32(rt, argument(call_info, 5));
    const out_len = try conversions.to_uint32(rt, argument(call_info, 6));
    const out_bytes = try node_buffer.bytes_argument(rt, out_value);
    if (@as(u64, out_off) + out_len > out_bytes.len) {
        return throw_out_of_range(rt, "output buffer is out of bounds");
    }
    const record = try record_of(rt, state, call_info.this);
    const context = try context_of(rt, record);
    std.debug.assert(context.init_done);
    std.debug.assert(!context.closed);
    std.debug.assert(!context.write_in_progress);
    std.debug.assert(!context.pending_close);
    context.write_in_progress = true;
    context.set_buffers(in, in_len, out_bytes.ptr + out_off, out_len);
    context.flush = @intCast(flush);
    if (!async_write) {
        context.do_thread_pool_work();
        if (try check_error(rt, call_info.this, context)) {
            try update_write_result(rt, record, context);
            context.write_in_progress = false;
        }
        return undefined_value;
    }
    context.do_thread_pool_work();
    // The input and output stay referenced until the callback, as the JavaScript side keeps
    // them in handle.buffer and _outBuffer.
    const set_immediate = try node_shared.read_global(rt, "setImmediate");
    const after = u.closure(rt, after_thread_pool_work, "", 0, state, call_info.this);
    _ = try u.invoke(rt, set_immediate, undefined_value, &.{after});
    return undefined_value;
}

//
// THROW_ERR_OUT_OF_RANGE(env, message): a RangeError with node's code.
//
fn throw_out_of_range(rt: *Runtime, message: []const u8) Thrown {
    const constructor = runtime_state.intrinsic(rt, .range_error_constructor);
    const made = try function.construct(rt, constructor, &.{u.text(rt, message)}, constructor);
    try u.put(rt, made, "code", u.text(rt, "ERR_OUT_OF_RANGE"));
    return u.throw_value(rt, made);
}

//
// AfterThreadPoolWork: the error check, writeResult and the write callback, then a close that
// waited for the write.
//
fn after_thread_pool_work(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const handle = u.context_of(call_info);
    const record = try record_of(rt, state, handle);
    const context = native_resource.get(ZlibContext, try u.get(rt, record, "context")) orelse return undefined_value;
    std.debug.assert(context.init_done);
    context.write_in_progress = false;
    if (!try check_error(rt, handle, context)) return undefined_value;
    try update_write_result(rt, record, context);
    _ = try u.invoke(rt, try u.get(rt, record, "callback"), handle, &.{});
    if (context.pending_close) stream_close(context);
    return undefined_value;
}

//
// UpdateWriteResult: writeResult[0] is avail_out and writeResult[1] avail_in.
//
fn update_write_result(rt: *Runtime, record: Value, context: *ZlibContext) Thrown!void {
    const result = try u.get(rt, record, "writeResult");
    try u.put(rt, result, "0", u.number(@floatFromInt(context.strm.avail_out)));
    try u.put(rt, result, "1", u.number(@floatFromInt(context.strm.avail_in)));
}

//
// CheckError: emits the error, if any, and returns whether there was none.
//
fn check_error(rt: *Runtime, handle: Value, context: *ZlibContext) Thrown!bool {
    const err = context.get_error_info();
    if (!err.is_error()) return true;
    try emit_error(rt, handle, context, err);
    return false;
}

//
// EmitError: handle.onerror(message, errno, code), then a close that waited for the write.
//
fn emit_error(rt: *Runtime, handle: Value, context: *ZlibContext, err: CompressionError) Thrown!void {
    const onerror = try u.get(rt, handle, "onerror");
    _ = try u.invoke(rt, onerror, handle, &.{ u.text(rt, err.message.?), u.number(@floatFromInt(err.err)), u.text(rt, err.code) });
    context.write_in_progress = false;
    if (context.pending_close) stream_close(context);
}

test {
    _ = @import("node-zlib-binding.test.zig");
}
