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
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const function = @import("../function.zig");
const native_resource = @import("../native-resource.zig");
const node_buffer = @import("node-buffer.zig");
const node_buffer_binding = @import("node-buffer-binding.zig");
const node_i18n = @import("node-i18n.zig");
const node_shared = @import("node-shared.zig");
const node_string_bytes = @import("node-string-bytes.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const platform_module = @import("../platform.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const typed_array = @import("../typed-array-object.zig");
const u = @import("node-undici-shared.zig");
const value_module = @import("../value.zig");

comptime {
    // brotli and zstd name these C functions; a runtime image gets them from the runtime.
    _ = @import("../libc.zig");
}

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
    pub const brotli_decode: i32 = 8;
    pub const brotli_encode: i32 = 9;
    pub const zstd_compress: i32 = 10;
    pub const zstd_decompress: i32 = 11;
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
    return alloc_block(context.rt, real_size);
}

//
// FreeForZlib: gives a block back, reading its size from before it.
//
pub fn free_for_zlib(data: ?*anyopaque, pointer: ?*anyopaque) callconv(.c) void {
    if (pointer == null) return;
    const context: *ZlibContext = @ptrCast(@alignCast(data.?));
    free_block(context.rt, pointer);
}

//
// CompressionError: a message, zlib's code name and its number, or no error.
//
pub const CompressionError = struct {
    message: ?[]const u8 = null,
    code: ?[]const u8 = null,
    err: c_int = 0,

    pub fn is_error(self: CompressionError) bool {
        return self.code != null;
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
    stream: StreamFlags = .{},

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
    // ZlibContext::SetFlush.
    //
    pub fn set_flush(self: *ZlibContext, flush: c_int) void {
        self.flush = flush;
    }

    //
    // ZlibContext::GetAfterWriteOffsets: avail_in and avail_out.
    //
    pub fn get_after_write_offsets(self: *const ZlibContext) [2]u32 {
        return .{ self.strm.avail_in, self.strm.avail_out };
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
// The bytes CompressionStreamMemoryOwner::AllocForBrotli gives: a block of `size` bytes with
// its whole length kept before it, from the runtime's allocator.
//
pub fn alloc_block(rt: *Runtime, size: usize) ?*anyopaque {
    const total = std.math.add(usize, size, reserve_size_and_align) catch return null;
    const memory = runtime_state.system_allocator(rt).alignedAlloc(u8, .@"16", total) catch return null;
    std.mem.writeInt(usize, memory[0..@sizeOf(usize)], total, .little);
    return memory.ptr + reserve_size_and_align;
}

//
// FreeForZlib's body: gives a block alloc_block gave back, reading its length from before it.
//
pub fn free_block(rt: *Runtime, pointer: ?*anyopaque) void {
    const block = pointer orelse return;
    const real: [*]align(16) u8 = @alignCast(@as([*]u8, @ptrCast(block)) - reserve_size_and_align);
    const total = std.mem.readInt(usize, real[0..@sizeOf(usize)], .little);
    runtime_state.system_allocator(rt).free(real[0..total]);
}

//
// AllocForBrotli and FreeForZlib for a context of type `Context`, whose `rt` field gives the
// runtime: the functions brotli's and zstd's allocators call, with the context as `opaque`, as
// AllocatorOpaquePointerForContext gives node's stream.
//
pub fn MemoryFunctions(comptime Context: type) type {
    return struct {
        pub fn alloc_for_brotli(data: ?*anyopaque, size: usize) callconv(.c) ?*anyopaque {
            const context: *Context = @ptrCast(@alignCast(data.?));
            return alloc_block(context.rt, size);
        }

        pub fn free_for_zlib(data: ?*anyopaque, pointer: ?*anyopaque) callconv(.c) void {
            if (pointer == null) return;
            const context: *Context = @ptrCast(@alignCast(data.?));
            free_block(context.rt, pointer);
        }
    };
}

//
// brotli's encoder and decoder, linked unmodified from deps/brotli's release (build.zig).
//
pub const brotli = struct {
    pub const AllocFunc = *const fn (?*anyopaque, usize) callconv(.c) ?*anyopaque;
    pub const FreeFunc = *const fn (?*anyopaque, ?*anyopaque) callconv(.c) void;
    pub const EncoderState = opaque {};
    pub const DecoderState = opaque {};
    pub const EncoderPreparedDictionary = opaque {};

    //
    // BrotliEncoderOperation, which node passes as the flush value.
    //
    pub const operation_process: c_int = 0;
    pub const operation_flush: c_int = 1;
    pub const operation_finish: c_int = 2;
    pub const operation_emit_metadata: c_int = 3;

    //
    // BrotliDecoderResult.
    //
    pub const decoder_result_error: c_int = 0;
    pub const decoder_result_success: c_int = 1;
    pub const decoder_result_needs_more_input: c_int = 2;
    pub const decoder_result_needs_more_output: c_int = 3;

    //
    // BROTLI_DECODER_NO_ERROR, BROTLI_SHARED_DICTIONARY_RAW and BROTLI_MAX_QUALITY.
    //
    pub const decoder_no_error: c_int = 0;
    pub const shared_dictionary_raw: c_int = 0;
    pub const max_quality: c_int = 11;

    pub extern fn BrotliEncoderCreateInstance(alloc_func: ?AllocFunc, free_func: ?FreeFunc, opaque_value: ?*anyopaque) ?*EncoderState;
    pub extern fn BrotliEncoderDestroyInstance(state: ?*EncoderState) void;
    pub extern fn BrotliEncoderSetParameter(state: ?*EncoderState, param: c_int, value: u32) c_int;
    pub extern fn BrotliEncoderCompressStream(state: ?*EncoderState, op: c_int, available_in: *usize, next_in: *?[*]const u8, available_out: *usize, next_out: *?[*]u8, total_out: ?*usize) c_int;
    pub extern fn BrotliEncoderPrepareDictionary(dictionary_type: c_int, data_size: usize, data: [*]const u8, quality: c_int, alloc_func: ?AllocFunc, free_func: ?FreeFunc, opaque_value: ?*anyopaque) ?*EncoderPreparedDictionary;
    pub extern fn BrotliEncoderDestroyPreparedDictionary(dictionary: ?*EncoderPreparedDictionary) void;
    pub extern fn BrotliEncoderAttachPreparedDictionary(state: ?*EncoderState, dictionary: ?*const EncoderPreparedDictionary) c_int;
    pub extern fn BrotliDecoderCreateInstance(alloc_func: ?AllocFunc, free_func: ?FreeFunc, opaque_value: ?*anyopaque) ?*DecoderState;
    pub extern fn BrotliDecoderDestroyInstance(state: ?*DecoderState) void;
    pub extern fn BrotliDecoderSetParameter(state: ?*DecoderState, param: c_int, value: u32) c_int;
    pub extern fn BrotliDecoderDecompressStream(state: ?*DecoderState, available_in: *usize, next_in: *?[*]const u8, available_out: *usize, next_out: *?[*]u8, total_out: ?*usize) c_int;
    pub extern fn BrotliDecoderGetErrorCode(state: ?*const DecoderState) c_int;
    pub extern fn BrotliDecoderErrorString(code: c_int) [*:0]const u8;
    pub extern fn BrotliDecoderAttachDictionary(state: ?*DecoderState, dictionary_type: c_int, data_size: usize, data: [*]const u8) c_int;
};

//
// zstd's streaming compression and decompression, linked unmodified from deps/zstd's release
// (build.zig).
//
pub const zstd = struct {
    pub const CCtx = opaque {};
    pub const DCtx = opaque {};

    //
    // ZSTD_customMem, which node gives zstd as NODE_BUNDLED_ZSTD builds do.
    //
    pub const CustomMem = extern struct {
        custom_alloc: ?*const fn (?*anyopaque, usize) callconv(.c) ?*anyopaque,
        custom_free: ?*const fn (?*anyopaque, ?*anyopaque) callconv(.c) void,
        opaque_value: ?*anyopaque,
    };

    //
    // ZSTD_inBuffer and ZSTD_outBuffer.
    //
    pub const InBuffer = extern struct { src: ?[*]const u8, size: usize, pos: usize };
    pub const OutBuffer = extern struct { dst: ?[*]u8, size: usize, pos: usize };

    //
    // ZSTD_EndDirective, which node passes as the flush value, ZSTD_reset_session_only and
    // ZSTD_CONTENTSIZE_UNKNOWN.
    //
    pub const e_continue: c_int = 0;
    pub const e_flush: c_int = 1;
    pub const e_end: c_int = 2;
    pub const reset_session_only: c_int = 1;
    pub const contentsize_unknown: u64 = std.math.maxInt(u64);

    pub extern fn ZSTD_createCCtx_advanced(custom_mem: CustomMem) ?*CCtx;
    pub extern fn ZSTD_freeCCtx(cctx: ?*CCtx) usize;
    pub extern fn ZSTD_CCtx_loadDictionary(cctx: ?*CCtx, dict: [*]const u8, dict_size: usize) usize;
    pub extern fn ZSTD_CCtx_setPledgedSrcSize(cctx: ?*CCtx, pledged_src_size: c_ulonglong) usize;
    pub extern fn ZSTD_CCtx_setParameter(cctx: ?*CCtx, param: c_int, value: c_int) usize;
    pub extern fn ZSTD_CCtx_reset(cctx: ?*CCtx, reset: c_int) usize;
    pub extern fn ZSTD_compressStream2(cctx: ?*CCtx, output: *OutBuffer, input: *InBuffer, end_op: c_int) usize;
    pub extern fn ZSTD_createDCtx_advanced(custom_mem: CustomMem) ?*DCtx;
    pub extern fn ZSTD_freeDCtx(dctx: ?*DCtx) usize;
    pub extern fn ZSTD_DCtx_loadDictionary(dctx: ?*DCtx, dict: [*]const u8, dict_size: usize) usize;
    pub extern fn ZSTD_DCtx_setParameter(dctx: ?*DCtx, param: c_int, value: c_int) usize;
    pub extern fn ZSTD_DCtx_reset(dctx: ?*DCtx, reset: c_int) usize;
    pub extern fn ZSTD_decompressStream(dctx: ?*DCtx, output: *OutBuffer, input: *InBuffer) usize;
    pub extern fn ZSTD_isError(code: usize) c_uint;
    pub extern fn ZSTD_getErrorCode(function_result: usize) c_int;
    pub extern fn ZSTD_getErrorString(code: c_int) [*:0]const u8;

    //
    // The ZSTD_ErrorCode values node's ZSTD_ERROR_CODES names.
    //
    pub const error_no_error: c_int = 0;
    pub const error_generic: c_int = 1;
    pub const error_stage_wrong: c_int = 60;
    pub const error_src_size_wrong: c_int = 72;
};

//
// ZSTD_ERROR_CODES: the codes ZstdStrerror names, with their values.
//
pub const zstd_error_codes = [_]struct { name: []const u8, code: c_int }{
    .{ .name = "ZSTD_error_no_error", .code = 0 },
    .{ .name = "ZSTD_error_GENERIC", .code = 1 },
    .{ .name = "ZSTD_error_prefix_unknown", .code = 10 },
    .{ .name = "ZSTD_error_version_unsupported", .code = 12 },
    .{ .name = "ZSTD_error_frameParameter_unsupported", .code = 14 },
    .{ .name = "ZSTD_error_frameParameter_windowTooLarge", .code = 16 },
    .{ .name = "ZSTD_error_corruption_detected", .code = 20 },
    .{ .name = "ZSTD_error_checksum_wrong", .code = 22 },
    .{ .name = "ZSTD_error_literals_headerWrong", .code = 24 },
    .{ .name = "ZSTD_error_dictionary_corrupted", .code = 30 },
    .{ .name = "ZSTD_error_dictionary_wrong", .code = 32 },
    .{ .name = "ZSTD_error_dictionaryCreation_failed", .code = 34 },
    .{ .name = "ZSTD_error_parameter_unsupported", .code = 40 },
    .{ .name = "ZSTD_error_parameter_combination_unsupported", .code = 41 },
    .{ .name = "ZSTD_error_parameter_outOfBound", .code = 42 },
    .{ .name = "ZSTD_error_tableLog_tooLarge", .code = 44 },
    .{ .name = "ZSTD_error_maxSymbolValue_tooLarge", .code = 46 },
    .{ .name = "ZSTD_error_maxSymbolValue_tooSmall", .code = 48 },
    .{ .name = "ZSTD_error_stabilityCondition_notRespected", .code = 50 },
    .{ .name = "ZSTD_error_stage_wrong", .code = 60 },
    .{ .name = "ZSTD_error_init_missing", .code = 62 },
    .{ .name = "ZSTD_error_memory_allocation", .code = 64 },
    .{ .name = "ZSTD_error_workSpace_tooSmall", .code = 66 },
    .{ .name = "ZSTD_error_dstSize_tooSmall", .code = 70 },
    .{ .name = "ZSTD_error_srcSize_wrong", .code = 72 },
    .{ .name = "ZSTD_error_dstBuffer_null", .code = 74 },
    .{ .name = "ZSTD_error_noForwardProgress_destFull", .code = 80 },
    .{ .name = "ZSTD_error_noForwardProgress_inputEmpty", .code = 82 },
};

//
// ZstdStrerror: the name of a zstd error code, ZSTD_error_GENERIC for one node does not list.
//
pub fn zstd_strerror(err: c_int) []const u8 {
    for (zstd_error_codes) |entry| {
        if (entry.code == err) return entry.name;
    }
    return "ZSTD_error_GENERIC";
}

//
// The longest message brotli's BrotliDecoderErrorString gives, with node's "ERR_" before it,
// and the longest zstd's ZSTD_getErrorString gives: the room each context keeps for the code
// and message it reports, as node keeps them in a std::string.
//
pub const error_text_capacity: usize = 96;

//
// A fixed-capacity copy of an error text a context reports, as node's std::string members.
//
pub const ErrorText = struct {
    bytes: [error_text_capacity]u8 = undefined,
    len: usize = 0,

    pub fn set(self: *ErrorText, parts: []const []const u8) void {
        self.len = 0;
        for (parts) |part| {
            const room = error_text_capacity - self.len;
            const taken = @min(room, part.len);
            @memcpy(self.bytes[self.len..][0..taken], part[0..taken]);
            self.len += taken;
        }
    }

    pub fn clear(self: *ErrorText) void {
        self.len = 0;
    }

    pub fn slice(self: *const ErrorText) []const u8 {
        return self.bytes[0..self.len];
    }
};

//
// RecordBrotliParam: keeps a parameter's latest value, replacing an earlier one with its key,
// for ResetStream to set again.
//
pub fn record_brotli_param(rt: *Runtime, params: *std.ArrayList([2]u32), key: u32, value: u32) void {
    for (params.items) |*entry| {
        if (entry[0] == key) {
            entry[1] = value;
            return;
        }
    }
    params.append(runtime_state.system_allocator(rt), .{ key, value }) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
}

//
// The fields every context has for CompressionStream: init_done_, write_in_progress_,
// pending_close_ and closed_.
//
pub const StreamFlags = struct {
    init_done: bool = false,
    write_in_progress: bool = false,
    pending_close: bool = false,
    closed: bool = false,
};

//
// BrotliContext's fields with BrotliEncoderContext's, and CompressionStream's around them.
//
pub const BrotliEncoderContext = struct {
    //
    // The runtime, for the allocator brotli's blocks come from.
    //
    rt: *Runtime,

    //
    // BrotliContext's mode_, next_in_, next_out_, avail_in_, avail_out_ and flush_.
    //
    mode: i32 = mode.none,
    next_in: ?[*]const u8 = null,
    next_out: ?[*]u8 = null,
    avail_in: usize = 0,
    avail_out: usize = 0,
    flush: c_int = brotli.operation_process,

    //
    // last_result_, state_, prepared_dictionary_, dictionary_ and params_.
    //
    last_result: bool = false,
    state: ?*brotli.EncoderState = null,
    prepared_dictionary: ?*brotli.EncoderPreparedDictionary = null,
    dictionary: std.ArrayList(u8) = .empty,
    params: std.ArrayList([2]u32) = .empty,

    //
    // CompressionStream's flags.
    //
    stream: StreamFlags = .{},

    const memory = MemoryFunctions(BrotliEncoderContext);

    pub fn release_native(self: *BrotliEncoderContext, rt: *Runtime) void {
        self.close();
        self.dictionary.deinit(runtime_state.system_allocator(rt));
        self.params.deinit(runtime_state.system_allocator(rt));
    }

    pub fn set_mode(self: *BrotliEncoderContext, given: i32) void {
        self.mode = given;
    }

    //
    // BrotliContext::SetBuffers, SetFlush and GetAfterWriteOffsets.
    //
    pub fn set_buffers(self: *BrotliEncoderContext, in: ?[*]const u8, in_len: u32, out: [*]u8, out_len: u32) void {
        self.next_in = in;
        self.next_out = out;
        self.avail_in = in_len;
        self.avail_out = out_len;
    }

    pub fn set_flush(self: *BrotliEncoderContext, flush: c_int) void {
        self.flush = flush;
    }

    pub fn get_after_write_offsets(self: *const BrotliEncoderContext) [2]u32 {
        return .{ @intCast(self.avail_in), @intCast(self.avail_out) };
    }

    //
    // BrotliEncoderContext::DoThreadPoolWork.
    //
    pub fn do_thread_pool_work(self: *BrotliEncoderContext) void {
        check_context(self.rt, self.mode == mode.brotli_encode, "mode_ == BROTLI_ENCODE");
        check_context(self.rt, self.state != null, "state_");
        var next_in = self.next_in;
        self.last_result = brotli.BrotliEncoderCompressStream(self.state, self.flush, &self.avail_in, &next_in, &self.avail_out, &self.next_out, null) != 0;
        self.next_in = next_in;
    }

    //
    // BrotliEncoderContext::Close.
    //
    pub fn close(self: *BrotliEncoderContext) void {
        self.reset_state();
        self.dictionary.clearRetainingCapacity();
        self.params.clearRetainingCapacity();
        self.mode = mode.none;
    }

    //
    // state_.reset() and prepared_dictionary_.reset().
    //
    fn reset_state(self: *BrotliEncoderContext) void {
        if (self.state) |state| brotli.BrotliEncoderDestroyInstance(state);
        self.state = null;
        if (self.prepared_dictionary) |dictionary| brotli.BrotliEncoderDestroyPreparedDictionary(dictionary);
        self.prepared_dictionary = null;
    }

    //
    // BrotliEncoderContext::Init: a new encoder, with the dictionary prepared and attached.
    // `dictionary` is taken over.
    //
    pub fn init(self: *BrotliEncoderContext, dictionary: std.ArrayList(u8)) CompressionError {
        const gpa = runtime_state.system_allocator(self.rt);
        if (self.prepared_dictionary) |prepared| brotli.BrotliEncoderDestroyPreparedDictionary(prepared);
        self.prepared_dictionary = null;
        self.dictionary.clearRetainingCapacity();
        self.params.clearRetainingCapacity();
        if (self.state) |state| brotli.BrotliEncoderDestroyInstance(state);
        self.state = brotli.BrotliEncoderCreateInstance(memory.alloc_for_brotli, memory.free_for_zlib, self);
        if (self.state == null) {
            var given = dictionary;
            given.deinit(gpa);
            return .{ .message = "Could not initialize Brotli instance", .code = "ERR_ZLIB_INITIALIZATION_FAILED", .err = -1 };
        }
        if (dictionary.items.len > 0) {
            self.dictionary.deinit(gpa);
            self.dictionary = dictionary;
            self.prepared_dictionary = brotli.BrotliEncoderPrepareDictionary(brotli.shared_dictionary_raw, self.dictionary.items.len, self.dictionary.items.ptr, brotli.max_quality, memory.alloc_for_brotli, memory.free_for_zlib, self);
            if (self.prepared_dictionary == null) {
                return .{ .message = "Failed to prepare brotli dictionary", .code = "ERR_ZLIB_DICTIONARY_LOAD_FAILED", .err = -1 };
            }
            if (brotli.BrotliEncoderAttachPreparedDictionary(self.state, self.prepared_dictionary) == 0) {
                return .{ .message = "Failed to attach brotli dictionary", .code = "ERR_ZLIB_DICTIONARY_LOAD_FAILED", .err = -1 };
            }
        } else {
            var given = dictionary;
            given.deinit(gpa);
        }
        return .{};
    }

    //
    // BrotliEncoderContext::ResetStream: Init again with the dictionary, then the parameters
    // set before.
    //
    pub fn reset_stream(self: *BrotliEncoderContext) CompressionError {
        const gpa = runtime_state.system_allocator(self.rt);
        var dictionary: std.ArrayList(u8) = .empty;
        dictionary.appendSlice(gpa, self.dictionary.items) catch runtime_state.fatal(self.rt, "Fatal: the runtime ran out of memory.");
        const params = gpa.dupe([2]u32, self.params.items) catch runtime_state.fatal(self.rt, "Fatal: the runtime ran out of memory.");
        defer gpa.free(params);
        var err = self.init(dictionary);
        if (err.is_error()) return err;
        for (params) |entry| {
            err = self.set_params(entry[0], entry[1]);
            if (err.is_error()) return err;
        }
        return .{};
    }

    //
    // BrotliEncoderContext::SetParams.
    //
    pub fn set_params(self: *BrotliEncoderContext, key: u32, value: u32) CompressionError {
        if (brotli.BrotliEncoderSetParameter(self.state, @bitCast(key), value) == 0) {
            return .{ .message = "Setting parameter failed", .code = "ERR_BROTLI_PARAM_SET_FAILED", .err = -1 };
        }
        record_brotli_param(self.rt, &self.params, key, value);
        return .{};
    }

    //
    // BrotliEncoderContext::GetErrorInfo.
    //
    pub fn get_error_info(self: *const BrotliEncoderContext) CompressionError {
        if (!self.last_result) {
            return .{ .message = "Compression failed", .code = "ERR_BROTLI_COMPRESSION_FAILED", .err = -1 };
        }
        return .{};
    }
};

//
// BrotliContext's fields with BrotliDecoderContext's, and CompressionStream's around them.
//
pub const BrotliDecoderContext = struct {
    //
    // The runtime, for the allocator brotli's blocks come from.
    //
    rt: *Runtime,

    //
    // BrotliContext's mode_, next_in_, next_out_, avail_in_, avail_out_ and flush_.
    //
    mode: i32 = mode.none,
    next_in: ?[*]const u8 = null,
    next_out: ?[*]u8 = null,
    avail_in: usize = 0,
    avail_out: usize = 0,
    flush: c_int = brotli.operation_process,

    //
    // last_result_, error_, error_string_, state_, dictionary_ and params_.
    //
    last_result: c_int = brotli.decoder_result_success,
    @"error": c_int = brotli.decoder_no_error,
    error_string: ErrorText = .{},
    state: ?*brotli.DecoderState = null,
    dictionary: std.ArrayList(u8) = .empty,
    params: std.ArrayList([2]u32) = .empty,

    //
    // CompressionStream's flags.
    //
    stream: StreamFlags = .{},

    const memory = MemoryFunctions(BrotliDecoderContext);

    pub fn release_native(self: *BrotliDecoderContext, rt: *Runtime) void {
        self.close();
        self.dictionary.deinit(runtime_state.system_allocator(rt));
        self.params.deinit(runtime_state.system_allocator(rt));
    }

    pub fn set_mode(self: *BrotliDecoderContext, given: i32) void {
        self.mode = given;
    }

    pub fn set_buffers(self: *BrotliDecoderContext, in: ?[*]const u8, in_len: u32, out: [*]u8, out_len: u32) void {
        self.next_in = in;
        self.next_out = out;
        self.avail_in = in_len;
        self.avail_out = out_len;
    }

    pub fn set_flush(self: *BrotliDecoderContext, flush: c_int) void {
        self.flush = flush;
    }

    pub fn get_after_write_offsets(self: *const BrotliDecoderContext) [2]u32 {
        return .{ @intCast(self.avail_in), @intCast(self.avail_out) };
    }

    //
    // BrotliDecoderContext::Close.
    //
    pub fn close(self: *BrotliDecoderContext) void {
        if (self.state) |state| brotli.BrotliDecoderDestroyInstance(state);
        self.state = null;
        self.dictionary.clearRetainingCapacity();
        self.params.clearRetainingCapacity();
        self.mode = mode.none;
    }

    //
    // BrotliDecoderContext::DoThreadPoolWork.
    //
    pub fn do_thread_pool_work(self: *BrotliDecoderContext) void {
        check_context(self.rt, self.mode == mode.brotli_decode, "mode_ == BROTLI_DECODE");
        check_context(self.rt, self.state != null, "state_");
        var next_in = self.next_in;
        self.last_result = brotli.BrotliDecoderDecompressStream(self.state, &self.avail_in, &next_in, &self.avail_out, &self.next_out, null);
        self.next_in = next_in;
        if (self.last_result == brotli.decoder_result_error) {
            self.@"error" = brotli.BrotliDecoderGetErrorCode(self.state);
            self.error_string.set(&.{ "ERR_", std.mem.span(brotli.BrotliDecoderErrorString(self.@"error")) });
        }
    }

    //
    // BrotliDecoderContext::Init: a new decoder with the dictionary attached. `dictionary` is
    // taken over.
    //
    pub fn init(self: *BrotliDecoderContext, dictionary: std.ArrayList(u8)) CompressionError {
        const gpa = runtime_state.system_allocator(self.rt);
        self.dictionary.clearRetainingCapacity();
        self.params.clearRetainingCapacity();
        if (self.state) |state| brotli.BrotliDecoderDestroyInstance(state);
        self.state = brotli.BrotliDecoderCreateInstance(memory.alloc_for_brotli, memory.free_for_zlib, self);
        if (self.state == null) {
            var given = dictionary;
            given.deinit(gpa);
            return .{ .message = "Could not initialize Brotli instance", .code = "ERR_ZLIB_INITIALIZATION_FAILED", .err = -1 };
        }
        if (dictionary.items.len > 0) {
            self.dictionary.deinit(gpa);
            self.dictionary = dictionary;
            if (brotli.BrotliDecoderAttachDictionary(self.state, brotli.shared_dictionary_raw, self.dictionary.items.len, self.dictionary.items.ptr) == 0) {
                return .{ .message = "Failed to attach brotli dictionary", .code = "ERR_ZLIB_DICTIONARY_LOAD_FAILED", .err = -1 };
            }
        } else {
            var given = dictionary;
            given.deinit(gpa);
        }
        return .{};
    }

    //
    // BrotliDecoderContext::ResetStream.
    //
    pub fn reset_stream(self: *BrotliDecoderContext) CompressionError {
        const gpa = runtime_state.system_allocator(self.rt);
        var dictionary: std.ArrayList(u8) = .empty;
        dictionary.appendSlice(gpa, self.dictionary.items) catch runtime_state.fatal(self.rt, "Fatal: the runtime ran out of memory.");
        const params = gpa.dupe([2]u32, self.params.items) catch runtime_state.fatal(self.rt, "Fatal: the runtime ran out of memory.");
        defer gpa.free(params);
        var err = self.init(dictionary);
        if (err.is_error()) return err;
        for (params) |entry| {
            err = self.set_params(entry[0], entry[1]);
            if (err.is_error()) return err;
        }
        return .{};
    }

    //
    // BrotliDecoderContext::SetParams.
    //
    pub fn set_params(self: *BrotliDecoderContext, key: u32, value: u32) CompressionError {
        if (brotli.BrotliDecoderSetParameter(self.state, @bitCast(key), value) == 0) {
            return .{ .message = "Setting parameter failed", .code = "ERR_BROTLI_PARAM_SET_FAILED", .err = -1 };
        }
        record_brotli_param(self.rt, &self.params, key, value);
        return .{};
    }

    //
    // BrotliDecoderContext::GetErrorInfo: brotli's error, or zlib's "unexpected end of file"
    // when the input ended with the stream unfinished.
    //
    pub fn get_error_info(self: *const BrotliDecoderContext) CompressionError {
        if (self.@"error" != brotli.decoder_no_error) {
            return .{ .message = "Decompression failed", .code = self.error_string.slice(), .err = self.@"error" };
        } else if (self.flush == brotli.operation_finish and self.last_result == brotli.decoder_result_needs_more_input) {
            return .{ .message = "unexpected end of file", .code = "Z_BUF_ERROR", .err = z.buf_error };
        }
        return .{};
    }
};

//
// ZstdContext's fields: flush_, input_, output_, error_, error_string_ and error_code_string_.
//
pub const ZstdFields = struct {
    flush: c_int = zstd.e_continue,
    input: zstd.InBuffer = .{ .src = null, .size = 0, .pos = 0 },
    output: zstd.OutBuffer = .{ .dst = null, .size = 0, .pos = 0 },
    @"error": c_int = zstd.error_no_error,
    error_string: ErrorText = .{},
    error_code_string: ErrorText = .{},

    //
    // ZstdContext::SetBuffers.
    //
    pub fn set_buffers(self: *ZstdFields, in: ?[*]const u8, in_len: u32, out: [*]u8, out_len: u32) void {
        self.input = .{ .src = in, .size = in_len, .pos = 0 };
        self.output = .{ .dst = out, .size = out_len, .pos = 0 };
    }

    //
    // ZstdContext::GetAfterWriteOffsets.
    //
    pub fn get_after_write_offsets(self: *const ZstdFields) [2]u32 {
        return .{ @intCast(self.input.size - self.input.pos), @intCast(self.output.size - self.output.pos) };
    }

    //
    // ZstdContext::GetErrorInfo.
    //
    pub fn get_error_info(self: *const ZstdFields) CompressionError {
        if (self.@"error" != zstd.error_no_error) {
            return .{ .message = self.error_string.slice(), .code = self.error_code_string.slice(), .err = self.@"error" };
        }
        return .{};
    }

    //
    // error_ = code, with its name and zstd's message.
    //
    pub fn set_error(self: *ZstdFields, code: c_int) void {
        self.@"error" = code;
        self.error_code_string.set(&.{zstd_strerror(code)});
        self.error_string.set(&.{std.mem.span(zstd.ZSTD_getErrorString(code))});
    }

    //
    // error_ = ZSTD_error_no_error, with both strings cleared.
    //
    pub fn clear_error(self: *ZstdFields) void {
        self.@"error" = zstd.error_no_error;
        self.error_string.clear();
        self.error_code_string.clear();
    }
};

//
// The CompressionError of a zstd result that is an error: zstd's message and the code's name.
//
pub fn zstd_result_error(result: usize) CompressionError {
    const code = zstd.ZSTD_getErrorCode(result);
    return .{ .message = std.mem.span(zstd.ZSTD_getErrorString(code)), .code = zstd_strerror(code), .err = code };
}

//
// ZstdCompressContext, with CompressionStream's fields around it.
//
pub const ZstdCompressContext = struct {
    rt: *Runtime,
    fields: ZstdFields = .{},

    //
    // cctx_, pledged_src_size_, consumed_src_size_, frame_ended_, frame_complete_ and
    // frame_output_emitted_.
    //
    cctx: ?*zstd.CCtx = null,
    pledged_src_size: u64 = zstd.contentsize_unknown,
    consumed_src_size: ?u64 = null,
    frame_ended: bool = false,
    frame_complete: bool = true,
    frame_output_emitted: bool = false,

    stream: StreamFlags = .{},

    const memory = MemoryFunctions(ZstdCompressContext);

    pub fn release_native(self: *ZstdCompressContext, rt: *Runtime) void {
        _ = rt;
        self.close();
    }

    pub fn set_buffers(self: *ZstdCompressContext, in: ?[*]const u8, in_len: u32, out: [*]u8, out_len: u32) void {
        self.fields.set_buffers(in, in_len, out, out_len);
    }

    pub fn set_flush(self: *ZstdCompressContext, flush: c_int) void {
        self.fields.flush = flush;
    }

    pub fn get_after_write_offsets(self: *const ZstdCompressContext) [2]u32 {
        return self.fields.get_after_write_offsets();
    }

    pub fn get_error_info(self: *const ZstdCompressContext) CompressionError {
        return self.fields.get_error_info();
    }

    //
    // ZstdCompressContext::SetParameter.
    //
    pub fn set_parameter(self: *ZstdCompressContext, key: c_int, value: c_int) CompressionError {
        // Open departure, listed in docs/faithful-port-audit.md and docs/zlib.md: node builds zstd
        // with ZSTD_MULTITHREAD, and jsn does not yet, so zstd here refuses ZSTD_c_nbWorkers,
        // ZSTD_c_jobSize and ZSTD_c_overlapLog (400 to 402) above 0. jsn keeps the behaviour it
        // had before zstd became a library: it accepts them and compresses on the calling thread.
        if (key >= 400 and key <= 402) {
            return .{};
        }
        const result = zstd.ZSTD_CCtx_setParameter(self.cctx, key, value);
        if (zstd.ZSTD_isError(result) != 0) {
            return .{ .message = "Setting parameter failed", .code = "ERR_ZSTD_PARAM_SET_FAILED", .err = -1 };
        }
        return .{};
    }

    //
    // ZstdCompressContext::Close.
    //
    pub fn close(self: *ZstdCompressContext) void {
        if (self.cctx) |cctx| _ = zstd.ZSTD_freeCCtx(cctx);
        self.cctx = null;
    }

    //
    // ZstdCompressContext::Init.
    //
    pub fn init(self: *ZstdCompressContext, pledged_src_size: u64, dictionary: []const u8, reject_garbage_after_end: bool) CompressionError {
        _ = reject_garbage_after_end;
        self.pledged_src_size = pledged_src_size;
        self.frame_ended = false;
        self.frame_complete = true;
        self.frame_output_emitted = false;
        if (pledged_src_size == zstd.contentsize_unknown) {
            self.consumed_src_size = null;
        } else {
            self.consumed_src_size = 0;
        }
        const custom_mem: zstd.CustomMem = .{ .custom_alloc = memory.alloc_for_brotli, .custom_free = memory.free_for_zlib, .opaque_value = self };
        if (self.cctx) |cctx| _ = zstd.ZSTD_freeCCtx(cctx);
        self.cctx = zstd.ZSTD_createCCtx_advanced(custom_mem);
        if (self.cctx == null) {
            return .{ .message = "Could not initialize zstd instance", .code = "ERR_ZLIB_INITIALIZATION_FAILED", .err = -1 };
        }
        if (dictionary.len > 0) {
            const ret = zstd.ZSTD_CCtx_loadDictionary(self.cctx, dictionary.ptr, dictionary.len);
            if (zstd.ZSTD_isError(ret) != 0) {
                return .{ .message = "Failed to load zstd dictionary", .code = "ERR_ZLIB_DICTIONARY_LOAD_FAILED", .err = -1 };
            }
        }
        const result = zstd.ZSTD_CCtx_setPledgedSrcSize(self.cctx, pledged_src_size);
        if (zstd.ZSTD_isError(result) != 0) {
            return .{ .message = "Could not set pledged src size", .code = "ERR_ZLIB_INITIALIZATION_FAILED", .err = -1 };
        }
        return .{};
    }

    //
    // ZstdCompressContext::ResetStream: refuses an incomplete frame that has given output, as
    // its bytes cannot be taken back, else starts a new frame with the same pledge.
    //
    pub fn reset_stream(self: *ZstdCompressContext) CompressionError {
        if (!self.frame_complete and self.frame_output_emitted) {
            return .{
                .message = "Cannot reset a zstd stream with an incomplete frame; end the frame or discard the output produced so far",
                .code = "ERR_ZLIB_INCOMPLETE_FRAME",
                .err = zstd.error_stage_wrong,
            };
        }
        var result = zstd.ZSTD_CCtx_reset(self.cctx, zstd.reset_session_only);
        if (zstd.ZSTD_isError(result) != 0) return zstd_result_error(result);
        result = zstd.ZSTD_CCtx_setPledgedSrcSize(self.cctx, self.pledged_src_size);
        if (zstd.ZSTD_isError(result) != 0) return zstd_result_error(result);
        if (self.pledged_src_size == zstd.contentsize_unknown) {
            self.consumed_src_size = null;
        } else {
            self.consumed_src_size = 0;
        }
        self.frame_ended = false;
        self.frame_complete = true;
        self.frame_output_emitted = false;
        self.fields.clear_error();
        return .{};
    }

    //
    // ZstdCompressContext::DoThreadPoolWork: compresses, keeping track of the frame and of the
    // bytes taken against the pledged size.
    //
    pub fn do_thread_pool_work(self: *ZstdCompressContext) void {
        if (self.frame_ended and self.fields.input.size == 0) return;
        const input_pos = self.fields.input.pos;
        const remaining = zstd.ZSTD_compressStream2(self.cctx, &self.fields.output, &self.fields.input, self.fields.flush);
        if (self.consumed_src_size) |consumed| {
            self.consumed_src_size = consumed + (self.fields.input.pos - input_pos);
        }
        self.frame_ended = remaining == 0 and self.fields.flush == zstd.e_end;
        if (self.fields.output.pos > 0) self.frame_output_emitted = true;
        if (zstd.ZSTD_isError(remaining) != 0) {
            self.fields.set_error(zstd.ZSTD_getErrorCode(remaining));
            self.frame_complete = false;
        } else if (remaining == 0 and self.fields.flush == zstd.e_end) {
            self.frame_complete = true;
            self.frame_output_emitted = false;
            if (self.consumed_src_size) |consumed| {
                self.consumed_src_size = null;
                if (consumed != self.pledged_src_size) self.fields.set_error(zstd.error_src_size_wrong);
            }
        } else {
            self.frame_complete = false;
        }
    }
};

//
// ZstdDecompressContext, with CompressionStream's fields around it.
//
pub const ZstdDecompressContext = struct {
    rt: *Runtime,
    fields: ZstdFields = .{},

    //
    // dctx_, frame_complete_, decoding_frame_after_complete_, reject_garbage_after_end_,
    // ignoring_trailing_input_, frame_prefix_size_ and possible_frame_types_.
    //
    dctx: ?*zstd.DCtx = null,
    frame_complete: bool = false,
    decoding_frame_after_complete: bool = false,
    reject_garbage_after_end: bool = false,
    ignoring_trailing_input: bool = false,
    frame_prefix_size: usize = 0,
    possible_frame_types: u8 = 0,

    stream: StreamFlags = .{},

    const memory = MemoryFunctions(ZstdDecompressContext);

    //
    // The first bytes of a zstd frame and of a skippable frame, whose first byte's low nibble
    // may be anything.
    //
    pub const zstd_magic = [4]u8{ 0x28, 0xb5, 0x2f, 0xfd };
    pub const skippable_magic = [4]u8{ 0x50, 0x2a, 0x4d, 0x18 };

    pub fn release_native(self: *ZstdDecompressContext, rt: *Runtime) void {
        _ = rt;
        self.close();
    }

    pub fn set_buffers(self: *ZstdDecompressContext, in: ?[*]const u8, in_len: u32, out: [*]u8, out_len: u32) void {
        self.fields.set_buffers(in, in_len, out, out_len);
    }

    pub fn set_flush(self: *ZstdDecompressContext, flush: c_int) void {
        self.fields.flush = flush;
    }

    pub fn get_after_write_offsets(self: *const ZstdDecompressContext) [2]u32 {
        return self.fields.get_after_write_offsets();
    }

    //
    // ZstdDecompressContext::SetParameter.
    //
    pub fn set_parameter(self: *ZstdDecompressContext, key: c_int, value: c_int) CompressionError {
        const result = zstd.ZSTD_DCtx_setParameter(self.dctx, key, value);
        if (zstd.ZSTD_isError(result) != 0) {
            return .{ .message = "Setting parameter failed", .code = "ERR_ZSTD_PARAM_SET_FAILED", .err = -1 };
        }
        return .{};
    }

    //
    // ZstdDecompressContext::Close.
    //
    pub fn close(self: *ZstdDecompressContext) void {
        if (self.dctx) |dctx| _ = zstd.ZSTD_freeDCtx(dctx);
        self.dctx = null;
    }

    //
    // ZstdDecompressContext::Init.
    //
    pub fn init(self: *ZstdDecompressContext, pledged_src_size: u64, dictionary: []const u8, reject_garbage_after_end: bool) CompressionError {
        _ = pledged_src_size;
        self.frame_complete = false;
        self.decoding_frame_after_complete = false;
        self.reject_garbage_after_end = reject_garbage_after_end;
        self.ignoring_trailing_input = false;
        self.frame_prefix_size = 0;
        self.possible_frame_types = 0;
        const custom_mem: zstd.CustomMem = .{ .custom_alloc = memory.alloc_for_brotli, .custom_free = memory.free_for_zlib, .opaque_value = self };
        if (self.dctx) |dctx| _ = zstd.ZSTD_freeDCtx(dctx);
        self.dctx = zstd.ZSTD_createDCtx_advanced(custom_mem);
        if (self.dctx == null) {
            return .{ .message = "Could not initialize zstd instance", .code = "ERR_ZLIB_INITIALIZATION_FAILED", .err = -1 };
        }
        if (dictionary.len > 0) {
            const ret = zstd.ZSTD_DCtx_loadDictionary(self.dctx, dictionary.ptr, dictionary.len);
            if (zstd.ZSTD_isError(ret) != 0) {
                return .{ .message = "Failed to load zstd dictionary", .code = "ERR_ZLIB_DICTIONARY_LOAD_FAILED", .err = -1 };
            }
        }
        return .{};
    }

    //
    // ZstdDecompressContext::ResetStream.
    //
    pub fn reset_stream(self: *ZstdDecompressContext) CompressionError {
        const result = zstd.ZSTD_DCtx_reset(self.dctx, zstd.reset_session_only);
        if (zstd.ZSTD_isError(result) != 0) return zstd_result_error(result);
        self.frame_complete = false;
        self.decoding_frame_after_complete = false;
        self.ignoring_trailing_input = false;
        self.frame_prefix_size = 0;
        self.possible_frame_types = 0;
        self.fields.clear_error();
        return .{};
    }

    //
    // ZstdDecompressContext::DoThreadPoolWork: decompresses frame after frame while the input
    // and output last, telling another frame apart from trailing input by its first four
    // bytes.
    //
    pub fn do_thread_pool_work(self: *ZstdDecompressContext) void {
        if (self.ignoring_trailing_input) return;
        if (self.frame_complete and self.fields.input.size == 0) return;
        while (true) {
            if (self.frame_complete) {
                self.decoding_frame_after_complete = true;
                self.frame_prefix_size = 0;
                self.possible_frame_types = 0b11;
            }
            if (self.decoding_frame_after_complete and self.frame_prefix_size < 4) {
                const data = self.fields.input.src;
                var input_prefix_offset: usize = 0;
                while (self.frame_prefix_size < 4 and self.fields.input.pos + input_prefix_offset < self.fields.input.size) {
                    const index = self.frame_prefix_size;
                    const byte = data.?[self.fields.input.pos + input_prefix_offset];
                    if (byte != zstd_magic[index]) self.possible_frame_types &= ~@as(u8, 0b01);
                    if ((index == 0 and (byte & 0xf0) != skippable_magic[0]) or (index != 0 and byte != skippable_magic[index])) {
                        self.possible_frame_types &= ~@as(u8, 0b10);
                    }
                    self.frame_prefix_size += 1;
                    input_prefix_offset += 1;
                }
                if (self.possible_frame_types == 0) {
                    self.frame_complete = true;
                    self.decoding_frame_after_complete = false;
                    if (self.reject_garbage_after_end) {
                        self.fields.@"error" = zstd.error_generic;
                        self.fields.error_code_string.set(&.{"ERR_TRAILING_JUNK_AFTER_STREAM_END"});
                        self.fields.error_string.set(&.{"Trailing junk found after the end of the compressed stream"});
                    } else {
                        self.ignoring_trailing_input = true;
                    }
                    return;
                }
            }
            const ret = zstd.ZSTD_decompressStream(self.dctx, &self.fields.output, &self.fields.input);
            if (zstd.ZSTD_isError(ret) != 0) {
                self.frame_complete = false;
                self.fields.set_error(zstd.ZSTD_getErrorCode(ret));
                return;
            }
            self.frame_complete = ret == 0;
            if (self.frame_complete) self.decoding_frame_after_complete = false;
            if (!(self.frame_complete and self.fields.input.pos < self.fields.input.size and self.fields.output.pos < self.fields.output.size)) break;
        }
    }

    //
    // ZstdDecompressContext::GetErrorInfo: zstd's error, else trailing input after the last
    // frame or "unexpected end of file" when the input ended inside a frame.
    //
    pub fn get_error_info(self: *const ZstdDecompressContext) CompressionError {
        const err = self.fields.get_error_info();
        if (err.is_error()) return err;
        if (self.fields.flush == zstd.e_end and !self.frame_complete and self.fields.input.pos == self.fields.input.size and
            self.fields.output.pos < self.fields.output.size)
        {
            if (self.decoding_frame_after_complete) {
                if (self.frame_prefix_size < 4) {
                    if (self.reject_garbage_after_end) {
                        return .{ .message = "Trailing junk found after the end of the compressed stream", .code = "ERR_TRAILING_JUNK_AFTER_STREAM_END", .err = -1 };
                    }
                    return .{};
                }
            }
            return .{ .message = "unexpected end of file", .code = "Z_BUF_ERROR", .err = z.buf_error };
        }
        return .{};
    }
};

//
// node's CHECK inside a context: a failed one ends the process, as node's does.
//
pub fn check_context(rt: *Runtime, condition: bool, comptime expression: []const u8) void {
    if (!condition) runtime_state.fatal(rt, "node_zlib.cc: Assertion failed: " ++ expression);
}

//
// The CHECKs of the handles' own functions.
//
pub fn check(rt: *Runtime, condition: bool, comptime expression: []const u8) void {
    check_context(rt, condition, expression);
}

//
// The CompressionStream fields of a context: ZlibContext keeps them as its own fields, the
// others in `stream`.
//
fn flags_of(context: anytype) *StreamFlags {
    return &context.stream;
}

//
// Makes the binding's Zlib, BrotliEncoder, BrotliDecoder, ZstdCompress and ZstdDecompress
// classes, as node_zlib.cc's Initialize does with MakeClass, keeps each in the zlib module's
// state, and puts them, crc32, crc32c and ZLIB_VERSION on `target`, the binding object.
//
// The brotli and zstd classes' constructors and methods, which hold all of brotli's and zstd's
// code, are kept as one bundle each (define.kept_codes_of_names) under the names a program
// reaches that class by: the stream class, its convenience methods and its factory. A program
// that only gzips names none of them, so it holds no brotli or zstd (docs/tree-shaking.md).
// Every name here is a label, so making the classes names nothing.
//
pub fn create_zlib_binding(rt: *Runtime, state: Value, target: Value) Thrown!void {
    node_shared.state_set(rt, state, "zlibHandles", try node_shared.make_weak_map(rt));
    const object_class = try u.global(rt, "Object");
    inline for (.{
        .{ "Zlib", "ZlibHandle", ZlibContext, construct_zlib, &[_][]const u8{}, @src() },
        .{ "BrotliEncoder", "BrotliEncoderHandle", BrotliEncoderContext, construct_brotli(BrotliEncoderContext), &kept_names.brotli_encoder, @src() },
        .{ "BrotliDecoder", "BrotliDecoderHandle", BrotliDecoderContext, construct_brotli(BrotliDecoderContext), &kept_names.brotli_decoder, @src() },
        .{ "ZstdCompress", "ZstdCompressHandle", ZstdCompressContext, construct_zstd(ZstdCompressContext), &kept_names.zstd_compress, @src() },
        .{ "ZstdDecompress", "ZstdDecompressHandle", ZstdDecompressContext, construct_zstd(ZstdDecompressContext), &kept_names.zstd_decompress, @src() },
    }) |entry| {
        const S = Stream(entry[2]);
        const bodies = .{ entry[3], S.write_async, S.write_sync, S.close_handle, init_of(entry[2]), params_of(entry[2]), S.reset_handle };
        const codes = comptime_codes_of(entry[4], bodies, entry[5]);
        const name = comptime runtime_state.label(entry[0]);
        const prototype = object.create_object(rt, try u.get(rt, object_class, "prototype"));
        const class = node_shared.create_class_of_code(rt, codes[0], name, 0, prototype, object_class, state);
        const method_names = [_][]const u8{ "write", "writeSync", "close", "init", "params", "reset" };
        inline for (method_names, 1..) |method_name, index| {
            node_shared.define_method_code_on(rt, prototype, method_name, codes[index], 0, state, false);
        }
        node_shared.state_set(rt, state, comptime runtime_state.label(entry[1]), class);
        try u.put(rt, target, name, class);
    }
    try u.put(rt, target, "crc32", node_shared.make_plain_function(rt, crc32_body, "crc32", 0, state));
    try u.put(rt, target, "crc32c", node_shared.make_plain_function(rt, crc32c_body, "crc32c", 0, state));
    try u.put(rt, target, "ZLIB_VERSION", u.text(rt, zlib_version));
}

//
// The names under which each brotli and zstd handle class is kept: the binding class's own,
// its stream class's, the stream class's convenience methods' and its factory's. node:fetch
// names createBrotliDecompress and createZstdDecompress when it decodes a body, which keeps
// the decoders there.
//
pub const kept_names = struct {
    //
    // BrotliEncoder's, for BrotliCompress.
    //
    pub const brotli_encoder = [_][]const u8{ "BrotliEncoder", "BrotliCompress", "brotliCompress", "brotliCompressSync", "createBrotliCompress" };

    //
    // BrotliDecoder's, for BrotliDecompress.
    //
    pub const brotli_decoder = [_][]const u8{ "BrotliDecoder", "BrotliDecompress", "brotliDecompress", "brotliDecompressSync", "createBrotliDecompress" };

    //
    // ZstdCompress's.
    //
    pub const zstd_compress = [_][]const u8{ "ZstdCompress", "zstdCompress", "zstdCompressSync", "createZstdCompress" };

    //
    // ZstdDecompress's.
    //
    pub const zstd_decompress = [_][]const u8{ "ZstdDecompress", "zstdDecompress", "zstdDecompressSync", "createZstdDecompress" };
};

//
// The code of a handle class's constructor and methods, `bodies`: kept together under `names`
// (define.kept_codes_of_names), or always kept when `names` is empty, as the Zlib class's are,
// since every zlib stream makes one.
//
inline fn comptime_codes_of(
    comptime names: []const []const u8,
    comptime bodies: anytype,
    comptime place: std.builtin.SourceLocation,
) [bodies.len]define.CompiledFunction {
    if (names.len == 0) {
        var made: [bodies.len]define.CompiledFunction = undefined;
        inline for (0..bodies.len) |index| made[index] = define.native_code(bodies[index]);
        return made;
    }
    return define.kept_codes_of_names(names, bodies, place);
}

//
// Makes the Zlib class alone, for the zlib modes' streams: create_zlib_binding without the
// rest.
//
pub fn create_zlib_binding_class(rt: *Runtime, state: Value) Thrown!Value {
    const target = u.plain(rt);
    try create_zlib_binding(rt, state, target);
    return u.get(rt, target, "Zlib");
}

//
// The Init of each class.
//
fn init_of(comptime Context: type) define.NativeBody {
    return switch (Context) {
        ZlibContext => handle_init,
        BrotliEncoderContext, BrotliDecoderContext => brotli_init(Context),
        else => zstd_init(Context),
    };
}

//
// The Params of each class: ZlibStream's, and the no-op of the others.
//
fn params_of(comptime Context: type) define.NativeBody {
    return switch (Context) {
        ZlibContext => handle_params,
        else => params_no_op,
    };
}

//
// BrotliCompressionStream::Params and ZstdStream::Params: currently a no-op, and not reached
// from JavaScript, as node's comment says.
//
fn params_no_op(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    _ = rt;
    _ = call_info;
    return undefined_value;
}

//
// The record a handle keeps: its native context, writeResult and write callback.
//
fn record_of(rt: *Runtime, state: Value, handle: Value, name: []const u8) Thrown!Value {
    const record = try node_shared.call_weak_map(rt, try node_shared.state_get(rt, state, "zlibHandles"), "get", &.{handle});
    if (record == undefined_value) return node_shared.throw_invalid_this(rt, state, name);
    return record;
}

//
// The class name a context's handle has.
//
fn class_name_of(comptime Context: type) []const u8 {
    return switch (Context) {
        ZlibContext => "Zlib",
        BrotliEncoderContext => runtime_state.label("BrotliEncoder"),
        BrotliDecoderContext => runtime_state.label("BrotliDecoder"),
        ZstdCompressContext => runtime_state.label("ZstdCompress"),
        else => runtime_state.label("ZstdDecompress"),
    };
}

//
// A handle's context of type `Context`, from its record. ASSIGN_OR_RETURN_UNWRAP refuses a
// handle of another class.
//
fn context_of(comptime Context: type, rt: *Runtime, state: Value, handle: Value) Thrown!*Context {
    const record = try record_of(rt, state, handle, class_name_of(Context));
    const kind = try u.get(rt, record, "kind");
    if (!u.is_text(rt, kind, class_name_of(Context))) return node_shared.throw_invalid_this(rt, state, class_name_of(Context));
    return native_resource.get(Context, try u.get(rt, record, "context")).?;
}

//
// Keeps a new handle's record: its context, kind, writeResult and write callback.
//
fn keep_record(rt: *Runtime, state: Value, self: Value, comptime Context: type, context: Context) Thrown!void {
    const record = u.plain(rt);
    try u.put(rt, record, "context", native_resource.create(rt, Context, context));
    try u.put(rt, record, "kind", u.text(rt, class_name_of(Context)));
    try u.put(rt, record, "writeResult", null_value);
    try u.put(rt, record, "callback", undefined_value);
    _ = try node_shared.call_weak_map(rt, try node_shared.state_get(rt, state, "zlibHandles"), "set", &.{ self, record });
}

//
// ZlibStream::New(mode): CHECK(args[0]->IsInt32()).
//
fn construct_zlib(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    try node_shared.require_new(rt, call_info, "Zlib");
    const self = try u.super_construct(rt, try u.global(rt, "Object"), &.{}, call_info.new_target);
    const given = argument(call_info, 0);
    check(rt, is_int32(given), "args[0]->IsInt32()");
    var context: ZlibContext = .{ .rt = rt };
    context.set_mode(@intFromFloat(u.num(given)));
    try keep_record(rt, state, self, ZlibContext, context);
    return self;
}

//
// Whether a value is a number that is an int32, as V8's IsInt32.
//
pub fn is_int32(value: Value) bool {
    if (!value_module.is_number(value)) return false;
    const number = value_module.to_number_unchecked(value);
    if (number != @trunc(number)) return false;
    if (number == 0 and std.math.signbit(number)) return false;
    return number >= -2147483648 and number <= 2147483647;
}

//
// BrotliCompressionStream::New(mode).
//
fn construct_brotli(comptime Context: type) define.NativeBody {
    return struct {
        fn body(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
            const state = node_shared.state_of(call_info);
            try node_shared.require_new(rt, call_info, class_name_of(Context));
            const self = try u.super_construct(rt, try u.global(rt, "Object"), &.{}, call_info.new_target);
            const given = argument(call_info, 0);
            check(rt, is_int32(given), "args[0]->IsInt32()");
            var context: Context = .{ .rt = rt };
            context.set_mode(@intFromFloat(u.num(given)));
            try keep_record(rt, state, self, Context, context);
            return self;
        }
    }.body;
}

//
// ZstdStream::New().
//
fn construct_zstd(comptime Context: type) define.NativeBody {
    return struct {
        fn body(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
            const state = node_shared.state_of(call_info);
            try node_shared.require_new(rt, call_info, class_name_of(Context));
            const self = try u.super_construct(rt, try u.global(rt, "Object"), &.{}, call_info.new_target);
            try keep_record(rt, state, self, Context, .{ .rt = rt });
            return self;
        }
    }.body;
}

//
// Whether a value is a Uint32Array, as V8's IsUint32Array.
//
pub fn is_uint32_array(value: Value) bool {
    if (!value_module.is_object(value)) return false;
    if (object_layout.class_of(value) != .typed_array) return false;
    return typed_array.element_type_of(typed_array.typed_array_of(value)) == .uint32;
}

//
// InitStream(write_result, write_js_callback): keeps both and marks the stream initialized.
//
fn init_stream(rt: *Runtime, record: Value, flags: *StreamFlags, write_result: Value, callback: Value) Thrown!void {
    try u.put(rt, record, "writeResult", write_result);
    try u.put(rt, record, "callback", callback);
    flags.init_done = true;
}

//
// THROW_ERR_ZLIB_INITIALIZATION_FAILED(env, message).
//
fn throw_initialization_failed(rt: *Runtime, message: []const u8) Thrown {
    return node_i18n.throw_coded(rt, .@"error", "ERR_ZLIB_INITIALIZATION_FAILED", message);
}

//
// THROW_ERR_INVALID_ARG_TYPE(env, message).
//
fn throw_invalid_arg_type(rt: *Runtime, message: []const u8) Thrown {
    return node_i18n.throw_coded(rt, .type_error, "ERR_INVALID_ARG_TYPE", message);
}

//
// The elements of a Uint32Array the handle reads, as Buffer::Data gives them.
//
fn uint32_elements(rt: *Runtime, value: Value) []align(1) u32 {
    const bytes = node_buffer.bytes_argument(rt, value) catch unreachable;
    return std.mem.bytesAsSlice(u32, bytes);
}

//
// BrotliCompressionStream::Init(params, writeResult, writeCallback[, dictionary]).
//
fn brotli_init(comptime Context: type) define.NativeBody {
    return struct {
        fn body(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
            const state = node_shared.state_of(call_info);
            const context = try context_of(Context, rt, state, call_info.this);
            const record = try record_of(rt, state, call_info.this, class_name_of(Context));
            const length = call_info.arguments.len;
            check(rt, length == 3 or length == 4, "(args.Length() == 3 || args.Length() == 4) && \"init(params, writeResult, writeCallback[, dictionary])\"");
            check(rt, is_uint32_array(argument(call_info, 1)), "args[1]->IsUint32Array()");
            check(rt, uint32_elements(rt, argument(call_info, 1)).len >= 2, "args[1].As<Uint32Array>()->Length() >= 2");
            check(rt, object.is_callable(argument(call_info, 2)), "args[2]->IsFunction()");
            try init_stream(rt, record, flags_of(context), argument(call_info, 1), argument(call_info, 2));
            var dictionary: std.ArrayList(u8) = .empty;
            if (length == 4 and argument(call_info, 3) != undefined_value) {
                const given = argument(call_info, 3);
                if (!node_buffer_binding.has_instance(given)) {
                    return throw_invalid_arg_type(rt, "dictionary must be an ArrayBufferView if provided");
                }
                dictionary.appendSlice(runtime_state.system_allocator(rt), node_buffer.bytes_argument(rt, given) catch unreachable) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
            }
            var err = context.init(dictionary);
            if (err.is_error()) {
                try emit_error(Context, rt, call_info.this, context, err);
                return throw_initialization_failed(rt, "Initialization failed");
            }
            check(rt, is_uint32_array(argument(call_info, 0)), "args[0]->IsUint32Array()");
            const data = uint32_elements(rt, argument(call_info, 0));
            for (data, 0..) |value, index| {
                if (value == std.math.maxInt(u32)) continue;
                err = context.set_params(@intCast(index), value);
                if (err.is_error()) {
                    try emit_error(Context, rt, call_info.this, context, err);
                    return throw_initialization_failed(rt, "Initialization failed");
                }
            }
            return undefined_value;
        }
    }.body;
}

//
// Whether a number is a safe integer, as node's IsSafeJsInt.
//
pub fn is_safe_js_int(value: Value) bool {
    if (!value_module.is_number(value)) return false;
    const number = value_module.to_number_unchecked(value);
    if (!std.math.isFinite(number) or number != @trunc(number)) return false;
    return @abs(number) <= 9007199254740991;
}

//
// ZstdStream::Init(params, pledgedSrcSize, writeResult, writeCallback[, dictionary[,
// rejectGarbageAfterEnd]]).
//
fn zstd_init(comptime Context: type) define.NativeBody {
    return struct {
        fn body(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
            const state = node_shared.state_of(call_info);
            const length = call_info.arguments.len;
            check(rt, length >= 4 and length <= 6, "(args.Length() >= 4 && args.Length() <= 6) && \"init(params, pledgedSrcSize, writeResult, writeCallback[, dictionary[, rejectGarbageAfterEnd]])\"");
            const context = try context_of(Context, rt, state, call_info.this);
            const record = try record_of(rt, state, call_info.this, class_name_of(Context));
            check(rt, is_uint32_array(argument(call_info, 2)), "args[2]->IsUint32Array()");
            check(rt, uint32_elements(rt, argument(call_info, 2)).len >= 2, "args[2].As<Uint32Array>()->Length() >= 2");
            check(rt, object.is_callable(argument(call_info, 3)), "args[3]->IsFunction()");
            try init_stream(rt, record, flags_of(context), argument(call_info, 2), argument(call_info, 3));
            var pledged_src_size: u64 = zstd.contentsize_unknown;
            const pledged = argument(call_info, 1);
            if (pledged != undefined_value) {
                if (!value_module.is_number(pledged)) return throw_invalid_arg_type(rt, "pledgedSrcSize must be a number");
                if (!is_safe_js_int(pledged)) {
                    return node_i18n.throw_coded(rt, .range_error, "ERR_OUT_OF_RANGE", "pledgedSrcSize must be a safe integer");
                }
                const signed_pledged_src_size: i64 = @intFromFloat(value_module.to_number_unchecked(pledged));
                if (signed_pledged_src_size < 0) {
                    return node_i18n.throw_coded(rt, .range_error, "ERR_OUT_OF_RANGE", "pledgedSrcSize must be non-negative");
                }
                pledged_src_size = @intCast(signed_pledged_src_size);
            }
            var dictionary: []const u8 = &.{};
            if (length >= 5 and argument(call_info, 4) != undefined_value) {
                const given = argument(call_info, 4);
                if (!node_buffer_binding.has_instance(given)) {
                    return throw_invalid_arg_type(rt, "dictionary must be an ArrayBufferView if provided");
                }
                dictionary = node_buffer.bytes_argument(rt, given) catch unreachable;
            }
            var reject_garbage_after_end = false;
            if (length == 6) {
                const given = argument(call_info, 5);
                check(rt, given == value_module.true_value or given == value_module.false_value, "args[5]->IsBoolean()");
                reject_garbage_after_end = given == value_module.true_value;
            }
            var err = context.init(pledged_src_size, dictionary, reject_garbage_after_end);
            if (err.is_error()) {
                try emit_error(Context, rt, call_info.this, context, err);
                return throw_initialization_failed(rt, err.message.?);
            }
            check(rt, is_uint32_array(argument(call_info, 0)), "args[0]->IsUint32Array()");
            const data = uint32_elements(rt, argument(call_info, 0));
            for (data, 0..) |value, index| {
                if (value == std.math.maxInt(u32)) continue;
                err = context.set_parameter(@intCast(index), @bitCast(value));
                if (err.is_error()) {
                    try emit_error(Context, rt, call_info.this, context, err);
                    return throw_initialization_failed(rt, err.message.?);
                }
            }
            return undefined_value;
        }
    }.body;
}

//
// ZlibStream::Init(windowBits, level, memLevel, strategy, writeResult, writeCallback,
// dictionary[, rejectGarbageAfterEnd]).
//
fn handle_init(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const length = call_info.arguments.len;
    check(rt, length == 7 or length == 8, "(args.Length() == 7 || args.Length() == 8) && \"init(windowBits, level, memLevel, strategy, writeResult, writeCallback, dictionary[, rejectGarbageAfterEnd])\"");
    const context = try context_of(ZlibContext, rt, state, call_info.this);
    const record = try record_of(rt, state, call_info.this, "Zlib");
    const window_bits: c_int = @intCast(try conversions.to_uint32(rt, argument(call_info, 0)));
    const level: c_int = try conversions.to_int32(rt, argument(call_info, 1));
    const mem_level: c_int = @intCast(try conversions.to_uint32(rt, argument(call_info, 2)));
    const strategy: c_int = @intCast(try conversions.to_uint32(rt, argument(call_info, 3)));
    check(rt, is_uint32_array(argument(call_info, 4)), "args[4]->IsUint32Array()");
    check(rt, object.is_callable(argument(call_info, 5)), "args[5]->IsFunction()");
    try init_stream(rt, record, flags_of(context), argument(call_info, 4), argument(call_info, 5));
    var dictionary: []u8 = &.{};
    const given = argument(call_info, 6);
    if (node_buffer_binding.has_instance(given)) {
        const bytes = node_buffer.bytes_argument(rt, given) catch unreachable;
        if (bytes.len > 0) {
            dictionary = runtime_state.system_allocator(rt).dupe(u8, bytes) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
        }
    }
    var reject_garbage_after_end = false;
    if (length == 8) {
        check(rt, argument(call_info, 7) == value_module.true_value or argument(call_info, 7) == value_module.false_value, "args[7]->IsBoolean()");
        reject_garbage_after_end = argument(call_info, 7) == value_module.true_value;
    }
    context.init(level, window_bits, mem_level, strategy, reject_garbage_after_end, dictionary);
    return undefined_value;
}

//
// ZlibStream::Params(level, strategy).
//
fn handle_params(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    check(rt, call_info.arguments.len == 2, "args.Length() == 2 && \"params(level, strategy)\"");
    const context = try context_of(ZlibContext, rt, state, call_info.this);
    const level = try conversions.to_int32(rt, argument(call_info, 0));
    const strategy = try conversions.to_int32(rt, argument(call_info, 1));
    const err = context.set_params(level, strategy);
    if (err.is_error()) try emit_error(ZlibContext, rt, call_info.this, context, err);
    return undefined_value;
}

//
// CompressionStream's Write, Close and Reset, and what they call, for a context of type
// `Context`.
//
pub fn Stream(comptime Context: type) type {
    return struct {
        //
        // write(flush, in, in_off, in_len, out, out_off, out_len): runs the library now and
        // calls back in a later turn, as node's thread pool work does.
        //
        pub fn write_async(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
            return write_common(rt, call_info, true);
        }

        //
        // writeSync(...): runs the library and updates writeResult at once.
        //
        pub fn write_sync(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
            return write_common(rt, call_info, false);
        }

        //
        // close(): CompressionStream::Close, which waits for a write in progress.
        //
        pub fn close_handle(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
            const state = node_shared.state_of(call_info);
            stream_close(rt, try context_of(Context, rt, state, call_info.this));
            return undefined_value;
        }

        //
        // reset(): refuses a reset during a write, else ResetStream.
        //
        pub fn reset_handle(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
            const state = node_shared.state_of(call_info);
            const context = try context_of(Context, rt, state, call_info.this);
            if (flags_of(context).write_in_progress) {
                const error_class = runtime_state.intrinsic(rt, .error_constructor);
                return u.throw_value(rt, try function.construct(rt, error_class, &.{u.text(rt, "Cannot reset zlib stream while a write is in progress")}, error_class));
            }
            const err = context.reset_stream();
            if (err.is_error()) try emit_error(Context, rt, call_info.this, context, err);
            return undefined_value;
        }

        //
        // CompressionStream::Write's argument checks, then the write.
        //
        fn write_common(rt: *Runtime, call_info: *const NativeCall, comptime async_write: bool) Thrown!Value {
            const state = node_shared.state_of(call_info);
            check(rt, call_info.arguments.len == 7, "args.Length() == 7");
            check(rt, argument(call_info, 0) != undefined_value, "false == args[0]->IsUndefined() && \"must provide flush value\"");
            const flush = try conversions.to_uint32(rt, argument(call_info, 0));
            if (flush != z.no_flush and flush != z.partial_flush and flush != z.sync_flush and flush != z.full_flush and flush != z.finish and flush != z.block) {
                runtime_state.fatal(rt, "node_zlib.cc: Unreachable code reached: Invalid flush value");
            }
            var in: ?[*]const u8 = null;
            var in_len: u32 = 0;
            const in_value = argument(call_info, 1);
            if (in_value != null_value) {
                check(rt, node_buffer_binding.has_instance(in_value), "Buffer::HasInstance(args[1])");
                const in_off = try conversions.to_uint32(rt, argument(call_info, 2));
                in_len = try conversions.to_uint32(rt, argument(call_info, 3));
                const bytes = node_buffer.bytes_argument(rt, in_value) catch unreachable;
                if (@as(u64, in_off) + in_len > bytes.len) {
                    return node_i18n.throw_coded(rt, .range_error, "ERR_OUT_OF_RANGE", "input buffer is out of bounds");
                }
                in = bytes.ptr + in_off;
            }
            const out_value = argument(call_info, 4);
            check(rt, node_buffer_binding.has_instance(out_value), "Buffer::HasInstance(args[4])");
            const out_off = try conversions.to_uint32(rt, argument(call_info, 5));
            const out_len = try conversions.to_uint32(rt, argument(call_info, 6));
            const out_bytes = node_buffer.bytes_argument(rt, out_value) catch unreachable;
            if (@as(u64, out_off) + out_len > out_bytes.len) {
                return node_i18n.throw_coded(rt, .range_error, "ERR_OUT_OF_RANGE", "output buffer is out of bounds");
            }
            const context = try context_of(Context, rt, state, call_info.this);
            const record = try record_of(rt, state, call_info.this, class_name_of(Context));
            const flags = flags_of(context);
            check(rt, flags.init_done, "init_done_ && \"write before init\"");
            check(rt, !flags.closed, "!closed_ && \"already finalized\"");
            check(rt, !flags.write_in_progress, "false == write_in_progress_");
            check(rt, !flags.pending_close, "false == pending_close_");
            flags.write_in_progress = true;
            context.set_buffers(in, in_len, out_bytes.ptr + out_off, out_len);
            context.set_flush(@intCast(flush));
            if (!async_write) {
                context.do_thread_pool_work();
                if (try check_error(Context, rt, call_info.this, context)) {
                    try update_write_result(rt, record, context);
                    flags.write_in_progress = false;
                }
                return undefined_value;
            }
            // ScheduleWork: the work runs now and AfterThreadPoolWork in a later turn, as the
            // runtime is single-threaded. The input and output stay referenced until the
            // callback, as the JavaScript side keeps them in handle.buffer and _outBuffer.
            context.do_thread_pool_work();
            const set_immediate = try node_shared.read_global(rt, "setImmediate");
            const after = u.closure(rt, after_thread_pool_work, "", 0, state, call_info.this);
            _ = try u.invoke(rt, set_immediate, undefined_value, &.{after});
            return undefined_value;
        }

        //
        // AfterThreadPoolWork: the error check, writeResult and the write callback, then a
        // close that waited for the write.
        //
        fn after_thread_pool_work(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
            const state = node_shared.state_of(call_info);
            const handle = u.context_of(call_info);
            const record = try record_of(rt, state, handle, class_name_of(Context));
            const context = native_resource.get(Context, try u.get(rt, record, "context")) orelse return undefined_value;
            const flags = flags_of(context);
            std.debug.assert(flags.init_done);
            flags.write_in_progress = false;
            if (!try check_error(Context, rt, handle, context)) return undefined_value;
            try update_write_result(rt, record, context);
            _ = try u.invoke(rt, try u.get(rt, record, "callback"), handle, &.{});
            if (flags.pending_close) stream_close(rt, context);
            return undefined_value;
        }
    };
}

//
// CompressionStream::Close: waits for a write in progress, else closes the context.
//
fn stream_close(rt: *Runtime, context: anytype) void {
    const flags = flags_of(context);
    if (flags.write_in_progress) {
        flags.pending_close = true;
        return;
    }
    flags.pending_close = false;
    flags.closed = true;
    check(rt, flags.init_done, "init_done_ && \"close before init\"");
    context.close();
}

//
// UpdateWriteResult: GetAfterWriteOffsets(&write_result_[1], &write_result_[0]), so
// writeResult[0] is avail_out and writeResult[1] avail_in.
//
fn update_write_result(rt: *Runtime, record: Value, context: anytype) Thrown!void {
    const offsets = context.get_after_write_offsets();
    const result = uint32_elements(rt, try u.get(rt, record, "writeResult"));
    result[1] = offsets[0];
    result[0] = offsets[1];
}

//
// CheckError: emits the error, if any, and returns whether there was none.
//
fn check_error(comptime Context: type, rt: *Runtime, handle: Value, context: *Context) Thrown!bool {
    const err = context.get_error_info();
    if (!err.is_error()) return true;
    try emit_error(Context, rt, handle, context, err);
    return false;
}

//
// EmitError: handle.onerror(message, errno, code), then a close that waited for the write.
//
fn emit_error(comptime Context: type, rt: *Runtime, handle: Value, context: *Context, err: CompressionError) Thrown!void {
    // MakeCallback(env->onerror_string(), ...): AsyncWrap::MakeCallback calls nothing when the
    // property is not a function, as when Init fails before ZlibBase has set onerror.
    const onerror = try u.get(rt, handle, "onerror");
    if (u.is_function(rt, onerror)) {
        _ = try u.invoke(rt, onerror, handle, &.{ u.text(rt, err.message.?), u.number(@floatFromInt(err.err)), u.text(rt, err.code.?) });
    }
    const flags = flags_of(context);
    flags.write_in_progress = false;
    if (flags.pending_close) stream_close(rt, context);
}

//
// CallOnSequence: a string's UTF-8 bytes, or the bytes an ArrayBufferView sees. The returned
// slice of a string is owned by the caller.
//
fn sequence_bytes(rt: *Runtime, value: Value, owned: *?[]u8) Thrown![]const u8 {
    if (value_module.is_string(value)) {
        const gpa = runtime_state.system_allocator(rt);
        const bytes = node_string_bytes.utf8_value(gpa, string.units_of(rt, value)) catch return node_string_bytes.throw_allocation_failed(rt);
        owned.* = bytes;
        return bytes;
    }
    return node_buffer.bytes_argument(rt, value) catch unreachable;
}

//
// Whether a value is a number that is a uint32, as V8's IsUint32.
//
pub fn is_uint32(value: Value) bool {
    if (!value_module.is_number(value)) return false;
    const number = value_module.to_number_unchecked(value);
    if (number != @trunc(number)) return false;
    if (number == 0 and std.math.signbit(number)) return false;
    return number >= 0 and number <= 4294967295;
}

extern fn crc32(crc: c_ulong, buf: ?[*]const u8, len: c_uint) c_ulong;

//
// zlib's crc32 over any length, in pieces that fit its unsigned length, as crc32_z does.
//
pub fn zlib_crc32(value: u32, bytes: []const u8) u32 {
    var crc: c_ulong = value;
    var rest = bytes;
    while (rest.len > 0) {
        const piece: usize = @min(rest.len, std.math.maxInt(c_uint));
        crc = crc32(crc, rest.ptr, @intCast(piece));
        rest = rest[piece..];
    }
    return @truncate(crc);
}

//
// absl::ExtendCrc32c: the CRC-32C (Castagnoli) of `bytes` continued from `value`, which Zig's
// standard library computes as std.hash.crc.Crc32Iscsi.
//
pub fn extend_crc32c(value: u32, bytes: []const u8) u32 {
    var hasher: std.hash.crc.Crc32Iscsi = .{ .crc = ~value };
    hasher.update(bytes);
    return hasher.final();
}

//
// CRC32(data, value): CHECK(args[0]->IsArrayBufferView() || args[0]->IsString()) and
// CHECK(args[1]->IsUint32()).
//
fn crc32_body(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    return crc_common(rt, call_info, zlib_crc32);
}

//
// CRC32C(data, value), with the same checks.
//
fn crc32c_body(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    return crc_common(rt, call_info, extend_crc32c);
}

fn crc_common(rt: *Runtime, call_info: *const NativeCall, comptime crc: fn (u32, []const u8) u32) Thrown!Value {
    const data = argument(call_info, 0);
    check(rt, node_buffer_binding.has_instance(data) or value_module.is_string(data), "args[0]->IsArrayBufferView() || args[0]->IsString()");
    check(rt, is_uint32(argument(call_info, 1)), "args[1]->IsUint32()");
    const value: u32 = @intFromFloat(value_module.to_number_unchecked(argument(call_info, 1)));
    var owned: ?[]u8 = null;
    const bytes = try sequence_bytes(rt, data, &owned);
    defer if (owned) |given| runtime_state.system_allocator(rt).free(given);
    return u.number(@floatFromInt(crc(value, bytes)));
}

test {
    _ = @import("node-zlib-binding.test.zig");
}
