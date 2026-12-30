//
// node's lib/zlib.js streams for the zlib modes: ZlibBase, Zlib and Deflate, Inflate, Gzip,
// Gunzip, DeflateRaw, InflateRaw and Unzip, translated from node v26.15.0 over the native
// handle in node-zlib-binding.zig. Each function keeps node's checks, defaults, errors and
// order: the constructors read their options as ZlibBase and Zlib do, _transform hands each
// chunk to processChunk, processCallback pushes the output as zlib gives it and writes again
// while the output buffer fills, flush writes one of the empty flush buffers, and
// processChunkSync drives writeSync for _processChunk. The convenience functions and the
// brotli and zstd streams are still node-zlib.zig's own, as docs/zlib.md records.
//
const std = @import("std");
const define = @import("define.zig");
const function = @import("../function.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const symbol_runtime = @import("../symbol.zig");
const string = @import("../string.zig");
const u = @import("node-undici-shared.zig");
const binding = @import("node-zlib-binding.zig");
const value_module = @import("../value.zig");
const conversions = @import("../conversions.zig");
const constants_module = @import("node-zlib-constants.zig");

const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const undefined_value = value_module.undefined_value;
const null_value = value_module.null_value;
const true_value = value_module.true_value;
const false_value = value_module.false_value;

//
// The constants lib/zlib.js reads from internalBinding('constants').zlib.
//
pub const c = struct {
    pub const z_no_flush: f64 = 0;
    pub const z_partial_flush: f64 = 1;
    pub const z_sync_flush: f64 = 2;
    pub const z_full_flush: f64 = 3;
    pub const z_finish: f64 = 4;
    pub const z_block: f64 = 5;
    pub const z_min_chunk: f64 = 64;
    pub const z_min_windowbits: f64 = 8;
    pub const z_max_windowbits: f64 = 15;
    pub const z_min_level: f64 = -1;
    pub const z_max_level: f64 = 9;
    pub const z_min_memlevel: f64 = 1;
    pub const z_max_memlevel: f64 = 9;
    pub const z_default_chunk: f64 = 16384;
    pub const z_default_compression: f64 = -1;
    pub const z_default_strategy: f64 = 0;
    pub const z_default_windowbits: f64 = 15;
    pub const z_default_memlevel: f64 = 8;
    pub const z_fixed: f64 = 4;
    pub const k_max_length: f64 = 9007199254740991;
    pub const brotli_operation_process: f64 = 0;
    pub const brotli_operation_flush: f64 = 1;
    pub const brotli_operation_finish: f64 = 2;
    pub const brotli_operation_emit_metadata: f64 = 3;
    pub const zstd_e_continue: f64 = 0;
    pub const zstd_e_flush: f64 = 1;
    pub const zstd_e_end: f64 = 2;
};

//
// FLUSH_BOUND: the lowest and highest flush value of the zlib, brotli and zstd modes, indexed
// by FLUSH_BOUND_IDX_NORMAL, FLUSH_BOUND_IDX_BROTLI and FLUSH_BOUND_IDX_ZSTD.
//
pub const flush_bound = [3][2]f64{
    .{ c.z_no_flush, c.z_block },
    .{ c.brotli_operation_process, c.brotli_operation_emit_metadata },
    .{ c.zstd_e_continue, c.zstd_e_end },
};
//
// FLUSH_BOUND[index] as JavaScript reads it from an object's _flushBoundIdx: the bounds of the
// entry an index 0, 1 or 2 names, as a number or its digits, and otherwise the TypeError V8
// gives for reading [0] of the undefined the lookup yields, as for a receiver that is not a zlib
// stream.
//
pub fn flush_bound_at(rt: *Runtime, index: Value) Thrown![2]f64 {
    if (value_module.is_number(index)) {
        const number = u.num(index);
        if (number == 0 or number == 1 or number == 2) return flush_bound[@intFromFloat(number)];
    } else if (value_module.is_string(index)) {
        for ([_][]const u8{ "0", "1", "2" }, 0..) |digits, position| {
            if (u.is_text(rt, index, digits)) return flush_bound[position];
        }
    }
    return @import("../errors.zig").throw_type_error(rt, "Cannot read properties of undefined (reading '0')");
}

pub const flush_bound_idx_normal: usize = 0;
pub const flush_bound_idx_brotli: usize = 1;
pub const flush_bound_idx_zstd: usize = 2;

//
// The flush bound index of a mode, as ZlibBase picks it.
//
pub fn flush_bound_idx_of(stream_mode: i32) usize {
    if (stream_mode == binding.mode.brotli_encode or stream_mode == binding.mode.brotli_decode) return flush_bound_idx_brotli;
    if (stream_mode == binding.mode.zstd_compress or stream_mode == binding.mode.zstd_decompress) return flush_bound_idx_zstd;
    return flush_bound_idx_normal;
}

//
// The flush values in the order of node's flushiness: Z_NO_FLUSH < Z_BLOCK < Z_PARTIAL_FLUSH <
// Z_SYNC_FLUSH < Z_FULL_FLUSH < Z_FINISH.
//
pub const flush_flag_list = [_]f64{ c.z_no_flush, c.z_block, c.z_partial_flush, c.z_sync_flush, c.z_full_flush, c.z_finish };

//
// flushiness[flag]: the place of a flush value in flush_flag_list.
//
pub fn flushiness(flag: f64) usize {
    for (flush_flag_list, 0..) |listed, position| {
        if (listed == flag) return position;
    }
    return 0;
}

//
// maxFlush(a, b): the stronger of two flush values.
//
pub fn max_flush(a: f64, b: f64) f64 {
    return if (flushiness(a) > flushiness(b)) a else b;
}

//
// One zlib stream class: its name and its mode.
//
pub const ZlibClass = struct { name: []const u8, mode: i32 };

//
// The zlib stream classes, in node's order.
//
pub const zlib_classes = [_]ZlibClass{
    .{ .name = "Deflate", .mode = binding.mode.deflate },
    .{ .name = "Inflate", .mode = binding.mode.inflate },
    .{ .name = "Gzip", .mode = binding.mode.gzip },
    .{ .name = "Gunzip", .mode = binding.mode.gunzip },
    .{ .name = "DeflateRaw", .mode = binding.mode.deflateraw },
    .{ .name = "InflateRaw", .mode = binding.mode.inflateraw },
    .{ .name = "Unzip", .mode = binding.mode.unzip },
};

//
// Makes ZlibBase, Zlib and the zlib stream classes, the symbols and flush buffers they share,
// and keeps each class in the state under its name.
//
pub fn create_zlib_stream_classes(rt: *Runtime, state: Value) Thrown!void {
    const binding_object = u.plain(rt);
    try binding.create_zlib_binding(rt, state, binding_object);
    node_shared.state_set(rt, state, "binding", binding_object);
    for ([_][]const u8{ "kFlushFlag", "kError", "kBufferResult", "owner_symbol" }) |name| {
        node_shared.state_set(rt, state, name, symbol_runtime.create_symbol(rt, u.text(rt, name)));
    }
    // kFlushBuffers: an empty Buffer for each flush value, marked with it.
    const buffer_class = try node_shared.state_get(rt, state, "Buffer");
    const dummy = try u.construct_global(rt, "ArrayBuffer", &.{});
    const flush_buffers = u.array(rt);
    var index: usize = 0;
    while (index <= 5) : (index += 1) try u.push(rt, flush_buffers, undefined_value);
    for (flush_flag_list) |flag| {
        const made = try u.call(rt, buffer_class, "from", &.{dummy});
        try object.set_property(rt, made, try node_shared.state_get(rt, state, "kFlushFlag"), u.number(flag));
        try object.set_property(rt, flush_buffers, try @import("../conversions.zig").to_property_key(rt, u.number(flag)), made);
    }
    node_shared.state_set(rt, state, "kFlushBuffers", flush_buffers);
    node_shared.state_set(rt, state, "zlibProcessCallback", node_shared.make_plain_function(rt, process_callback, "processCallback", 0, state));
    node_shared.state_set(rt, state, "zlibOnError", node_shared.make_plain_function(rt, zlib_on_error, "zlibOnError", 3, state));

    const transform = try node_shared.state_get(rt, state, "Transform");
    const base = try make_function_class(rt, state, zlib_base_body, "ZlibBase", 4, transform);
    const base_prototype = try u.get(rt, base, "prototype");
    node_shared.define_accessor_on(rt, base_prototype, "_closed", base_closed, null, state, true);
    node_shared.define_kept_method(rt, base_prototype, "reset", base_reset, 0, state, true, @src());
    node_shared.define_kept_method(rt, base_prototype, "_flush", base_flush_internal, 1, state, true, @src());
    node_shared.define_kept_method(rt, base_prototype, "_final", base_final, 1, state, true, @src());
    node_shared.define_kept_method(rt, base_prototype, "flush", base_flush, 2, state, true, @src());
    node_shared.define_kept_method(rt, base_prototype, "close", base_close, 1, state, true, @src());
    node_shared.define_kept_method(rt, base_prototype, "_destroy", base_destroy, 2, state, true, @src());
    node_shared.define_kept_method(rt, base_prototype, "_transform", base_transform, 3, state, true, @src());
    node_shared.define_kept_method(rt, base_prototype, "_processChunk", base_process_chunk, 3, state, true, @src());
    node_shared.state_set(rt, state, "ZlibBase", base);

    const zlib = try make_function_class(rt, state, zlib_body, "Zlib", 2, base);
    node_shared.define_kept_method(rt, try u.get(rt, zlib, "prototype"), "params", zlib_params, 3, state, true, @src());
    node_shared.state_set(rt, state, "Zlib", zlib);

    inline for (zlib_classes) |class| {
        const made = try make_function_class(rt, state, stream_body(class.mode), class.name, 1, zlib);
        node_shared.state_set(rt, state, class.name, made);
    }

    try create_brotli_and_zstd_classes(rt, state, base, zlib);
}

//
// A function class as node's lib/zlib.js makes one: a function whose prototype inherits the
// parent's prototype and which inherits the parent.
//
fn make_function_class(rt: *Runtime, state: Value, comptime body: define.NativeBody, name: []const u8, length: u32, parent: Value) Thrown!Value {
    const made = node_shared.make_plain_function(rt, body, name, length, state);
    _ = try object.set_prototype_of(rt, made, parent);
    _ = try object.set_prototype_of(rt, try u.get(rt, made, "prototype"), try u.get(rt, parent, "prototype"));
    return made;
}

//
// Deflate(opts) and the other zlib classes: Zlib.call(this, opts, MODE). Called without new,
// node warns with DEP0184 through deprecateInstantiation; jsn leaves the deprecated call's
// warning out and makes the instance, as it did before (see docs/zlib.md).
//
fn stream_body(comptime stream_mode: i32) define.NativeBody {
    return struct {
        fn body(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
            const state = node_shared.state_of(call_info);
            const made = try node_shared.begin_construct(rt, call_info);
            var opts = argument(call_info, 0);
            if (made == undefined_value) {
                return function.construct(rt, call_info.callee, &.{opts}, call_info.callee);
            }
            if (stream_mode == binding.mode.deflateraw and value_module.is_object(opts)) {
                const bits = try u.get(rt, opts, "windowBits");
                if (value_module.is_number(bits) and u.num(bits) == 8) try u.put(rt, opts, "windowBits", u.number(9));
            }
            _ = &opts;
            try zlib_construct(rt, state, made, opts, stream_mode);
            return node_shared.finish_construct(made, undefined_value);
        }
    }.body;
}

//
// ZlibBase and Zlib called as functions: Zlib.call(this, opts, mode) and the like.
//
fn zlib_body(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    try zlib_construct(rt, state, call_info.this, argument(call_info, 0), @intFromFloat(u.num(argument(call_info, 1))));
    return undefined_value;
}

fn zlib_base_body(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    // Called as a function, ZlibBase.call(this, ...); constructed, as the super() of a class
    // that extends it, it makes the object from new.target.
    const made = try node_shared.begin_construct(rt, call_info);
    const self = if (made == undefined_value) call_info.this else made;
    try zlib_base_construct(rt, state, self, argument(call_info, 0), argument(call_info, 1), argument(call_info, 2), argument(call_info, 3));
    return node_shared.finish_construct(made, undefined_value);
}

//
// validateFiniteNumber(number, name): false for undefined and NaN, true for a finite
// number, ERR_INVALID_ARG_TYPE for anything else that is not a number and ERR_OUT_OF_RANGE
// for an infinite one.
//
pub fn validate_finite_number(rt: *Runtime, state: Value, number: Value, name: []const u8) Thrown!bool {
    if (number == undefined_value) return false;
    if (value_module.is_number(number)) {
        const given = value_module.to_number_unchecked(number);
        if (std.math.isFinite(given)) return true;
        if (std.math.isNan(given)) return false;
        return node_shared.throw_node_error(rt, try node_shared.state_get(rt, state, "ERR_OUT_OF_RANGE"), &.{ u.text(rt, name), u.text(rt, "a finite number"), number });
    }
    return node_shared.throw_node_error(rt, try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE"), &.{ u.text(rt, name), u.text(rt, "number"), number });
}

//
// checkRangesOrGetDefault(number, name, lower, upper, def).
//
pub fn check_ranges_or_get_default(rt: *Runtime, state: Value, number: Value, name: []const u8, lower: f64, upper: f64, def: Value) Thrown!Value {
    if (!try validate_finite_number(rt, state, number, name)) return def;
    const given = u.num(number);
    if (given < lower or given > upper) {
        var buffer: [96]u8 = undefined;
        const range = std.fmt.bufPrint(&buffer, ">= {d} and <= {d}", .{ lower, upper }) catch unreachable;
        return node_shared.throw_node_error(rt, try node_shared.state_get(rt, state, "ERR_OUT_OF_RANGE"), &.{ u.text(rt, name), u.text(rt, range), number });
    }
    return number;
}

//
// options?.name, reading nothing from undefined or null.
//
fn optional_member(rt: *Runtime, opts: Value, name: []const u8) Thrown!Value {
    if (u.nullish(opts)) return undefined_value;
    return u.get(rt, opts, name);
}

//
// Zlib(opts, mode): windowBits, level, memLevel, strategy and the dictionary, the native
// handle and its init, then ZlibBase.
//
fn zlib_construct(rt: *Runtime, state: Value, self: Value, opts: Value, stream_mode: i32) Thrown!void {
    var window_bits = u.number(c.z_default_windowbits);
    var level = u.number(c.z_default_compression);
    var mem_level = u.number(c.z_default_memlevel);
    var strategy = u.number(c.z_default_strategy);
    var dictionary = undefined_value;
    if (u.truthy(opts)) {
        const given_bits = try u.get(rt, opts, "windowBits");
        if ((u.nullish(given_bits) or (value_module.is_number(given_bits) and u.num(given_bits) == 0)) and
            (stream_mode == binding.mode.inflate or stream_mode == binding.mode.gunzip or stream_mode == binding.mode.unzip))
        {
            window_bits = u.number(0);
        } else {
            const min = c.z_min_windowbits + @as(f64, if (stream_mode == binding.mode.gzip) 1 else 0);
            window_bits = try check_ranges_or_get_default(rt, state, given_bits, "options.windowBits", min, c.z_max_windowbits, u.number(c.z_default_windowbits));
        }
        level = try check_ranges_or_get_default(rt, state, try u.get(rt, opts, "level"), "options.level", c.z_min_level, c.z_max_level, u.number(c.z_default_compression));
        mem_level = try check_ranges_or_get_default(rt, state, try u.get(rt, opts, "memLevel"), "options.memLevel", c.z_min_memlevel, c.z_max_memlevel, u.number(c.z_default_memlevel));
        strategy = try check_ranges_or_get_default(rt, state, try u.get(rt, opts, "strategy"), "options.strategy", c.z_default_strategy, c.z_fixed, u.number(c.z_default_strategy));
        dictionary = try u.get(rt, opts, "dictionary");
        if (dictionary != undefined_value and !u.truthy(try u.call(rt, try u.global(rt, "ArrayBuffer"), "isView", &.{dictionary}))) {
            const types = try node_shared.state_get(rt, state, "utilTypes");
            if (u.truthy(try u.call(rt, types, "isAnyArrayBuffer", &.{dictionary}))) {
                dictionary = try u.call(rt, try node_shared.state_get(rt, state, "Buffer"), "from", &.{dictionary});
            } else {
                const expected = u.array(rt);
                for ([_][]const u8{ "Buffer", "TypedArray", "DataView", "ArrayBuffer" }) |name| try u.push(rt, expected, u.text(rt, name));
                return node_shared.throw_node_error(rt, try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE"), &.{ u.text(rt, "options.dictionary"), expected, dictionary });
            }
        }
    }
    const handle_class = try node_shared.state_get(rt, state, "ZlibHandle");
    const handle = try u.construct(rt, handle_class, &.{u.number(@floatFromInt(stream_mode))});
    const write_state = try u.construct_global(rt, "Uint32Array", &.{u.number(2)});
    try u.put(rt, self, "_writeState", write_state);
    const reject = try optional_member(rt, opts, "rejectGarbageAfterEnd");
    _ = try u.call(rt, handle, "init", &.{
        window_bits,
        level,
        mem_level,
        strategy,
        write_state,
        try node_shared.state_get(rt, state, "zlibProcessCallback"),
        dictionary,
        u.boolean(reject == true_value),
    });
    const defaults = u.plain(rt);
    try u.put(rt, defaults, "flush", u.number(c.z_no_flush));
    try u.put(rt, defaults, "finishFlush", u.number(c.z_finish));
    try u.put(rt, defaults, "fullFlush", u.number(c.z_full_flush));
    try zlib_base_construct(rt, state, self, opts, u.number(@floatFromInt(stream_mode)), handle, defaults);
    try u.put(rt, self, "_level", level);
    try u.put(rt, self, "_strategy", strategy);
    try u.put(rt, self, "_mode", u.number(@floatFromInt(stream_mode)));
}

//
// ZlibBase(opts, mode, handle, { flush, finishFlush, fullFlush }), with the flush bound of the
// mode.
//
fn zlib_base_construct(rt: *Runtime, state: Value, self: Value, given_opts: Value, mode_value: Value, handle: Value, defaults: Value) Thrown!void {
    var opts = given_opts;
    var chunk_size = u.number(c.z_default_chunk);
    var max_output_length = u.number(c.k_max_length);
    // assert(typeof mode === 'number') and assert(mode >= DEFLATE && mode <= ZSTD_DECOMPRESS).
    if (!value_module.is_number(mode_value)) return throw_internal_assertion(rt, null);
    const mode_number = u.num(mode_value);
    if (!(mode_number >= @as(f64, @floatFromInt(binding.mode.deflate)) and mode_number <= @as(f64, @floatFromInt(binding.mode.zstd_decompress)))) {
        return throw_internal_assertion(rt, null);
    }
    var flush_bound_idx = flush_bound_idx_normal;
    if (mode_number == @as(f64, @floatFromInt(binding.mode.brotli_encode)) or mode_number == @as(f64, @floatFromInt(binding.mode.brotli_decode))) {
        flush_bound_idx = flush_bound_idx_brotli;
    } else if (mode_number == @as(f64, @floatFromInt(binding.mode.zstd_compress)) or mode_number == @as(f64, @floatFromInt(binding.mode.zstd_decompress))) {
        flush_bound_idx = flush_bound_idx_zstd;
    }
    const bound = flush_bound[flush_bound_idx];
    var flush = try u.get(rt, defaults, "flush");
    var finish_flush = try u.get(rt, defaults, "finishFlush");
    const full_flush = try u.get(rt, defaults, "fullFlush");
    if (u.truthy(opts)) {
        chunk_size = try u.get(rt, opts, "chunkSize");
        if (!try validate_finite_number(rt, state, chunk_size, "options.chunkSize")) {
            chunk_size = u.number(c.z_default_chunk);
        } else if (u.num(chunk_size) < c.z_min_chunk) {
            return node_shared.throw_node_error(rt, try node_shared.state_get(rt, state, "ERR_OUT_OF_RANGE"), &.{ u.text(rt, "options.chunkSize"), u.text(rt, ">= 64"), chunk_size });
        }
        flush = try check_ranges_or_get_default(rt, state, try u.get(rt, opts, "flush"), "options.flush", bound[0], bound[1], flush);
        finish_flush = try check_ranges_or_get_default(rt, state, try u.get(rt, opts, "finishFlush"), "options.finishFlush", bound[0], bound[1], finish_flush);
        max_output_length = try check_ranges_or_get_default(rt, state, try u.get(rt, opts, "maxOutputLength"), "options.maxOutputLength", 1, c.k_max_length, u.number(c.k_max_length));
        const reject = try u.get(rt, opts, "rejectGarbageAfterEnd");
        if (reject != undefined_value) {
            _ = try u.invoke(rt, try node_shared.state_get(rt, state, "validateBoolean"), undefined_value, &.{ reject, u.text(rt, "options.rejectGarbageAfterEnd") });
        }
        if (u.truthy(try u.get(rt, opts, "encoding")) or u.truthy(try u.get(rt, opts, "objectMode")) or
            u.truthy(try u.get(rt, opts, "writableObjectMode")) or try u.get(rt, opts, "decodeStrings") == false_value)
        {
            opts = try u.spread(rt, &.{opts});
            try u.put(rt, opts, "encoding", null_value);
            try u.put(rt, opts, "objectMode", false_value);
            try u.put(rt, opts, "writableObjectMode", false_value);
            try u.put(rt, opts, "decodeStrings", true_value);
        }
    }
    const transform_options = u.plain(rt);
    try u.put(rt, transform_options, "autoDestroy", true_value);
    const merged = if (u.nullish(opts)) transform_options else try u.spread(rt, &.{ transform_options, opts });
    _ = try u.invoke(rt, try node_shared.state_get(rt, state, "Transform"), self, &.{merged});
    try object.set_property(rt, self, try node_shared.state_get(rt, state, "kError"), null_value);
    try u.put(rt, self, "bytesWritten", u.number(0));
    try u.put(rt, self, "_handle", handle);
    try object.set_property(rt, handle, try node_shared.state_get(rt, state, "owner_symbol"), self);
    try u.put(rt, handle, "onerror", try node_shared.state_get(rt, state, "zlibOnError"));
    try u.put(rt, self, "_outBuffer", try u.call(rt, try node_shared.state_get(rt, state, "Buffer"), "allocUnsafe", &.{chunk_size}));
    try u.put(rt, self, "_outOffset", u.number(0));
    try u.put(rt, self, "_chunkSize", chunk_size);
    try u.put(rt, self, "_defaultFlushFlag", flush);
    try u.put(rt, self, "_finishFlushFlag", finish_flush);
    try u.put(rt, self, "_defaultFullFlushFlag", full_flush);
    try u.put(rt, self, "_flushBoundIdx", u.number(@floatFromInt(flush_bound_idx)));
    try u.put(rt, self, "_info", try optional_member(rt, opts, "info"));
    try u.put(rt, self, "_maxOutputLength", max_output_length);
    try u.put(rt, self, "_rejectGarbageAfterEnd", u.boolean(try optional_member(rt, opts, "rejectGarbageAfterEnd") == true_value));
}

//
// get _closed(): whether the handle is gone.
//
fn base_closed(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    return u.boolean(!u.truthy(try u.get(rt, call_info.this, "_handle")));
}

//
// reset(): assert(this._handle, 'zlib binding closed'), then the handle's reset.
//
fn base_reset(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const handle = try u.get(rt, call_info.this, "_handle");
    if (!u.truthy(handle)) return throw_internal_assertion(rt, "zlib binding closed");
    return u.call(rt, handle, "reset", &.{});
}

//
// internal/assert's failure: ERR_INTERNAL_ASSERTION with node's message.
//
fn throw_internal_assertion(rt: *Runtime, given: ?[]const u8) Thrown {
    const suffix = "This is caused by either a bug in Node.js or incorrect usage of Node.js internals.\nPlease open an issue with this stack trace at https://github.com/nodejs/node/issues\n";
    var buffer: [256]u8 = undefined;
    const full = if (given) |message| std.fmt.bufPrint(&buffer, "{s}\n" ++ suffix, .{message}) catch unreachable else suffix;
    const constructor = runtime_state.intrinsic(rt, .error_constructor);
    const made = try function.construct(rt, constructor, &.{u.text(rt, full)}, constructor);
    try u.put(rt, made, "code", u.text(rt, "ERR_INTERNAL_ASSERTION"));
    return u.throw_value(rt, made);
}

//
// _flush(callback): this._transform(new FastBuffer(), '', callback).
//
fn base_flush_internal(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const empty = try u.call(rt, try node_shared.state_get(rt, state, "Buffer"), "alloc", &.{u.number(0)});
    return u.call(rt, call_info.this, "_transform", &.{ empty, u.text(rt, ""), argument(call_info, 0) });
}

//
// _final(callback): callback().
//
fn base_final(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    _ = try u.invoke(rt, argument(call_info, 0), undefined_value, &.{});
    return undefined_value;
}

//
// flush(kind, callback): the kind checked against the flush bound, then a callback on the
// next tick once the stream finished, at 'end' once it ended, or a write of the flush buffer.
//
fn base_flush(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const self = call_info.this;
    var kind = argument(call_info, 0);
    var callback = argument(call_info, 1);
    if (object.is_callable(kind) or (kind == undefined_value and !u.truthy(callback))) {
        callback = kind;
        kind = try u.get(rt, self, "_defaultFullFlushFlag");
    }
    const bound = try flush_bound_at(rt, try u.get(rt, self, "_flushBoundIdx"));
    kind = try check_ranges_or_get_default(rt, state, kind, "kind", bound[0], bound[1], try u.get(rt, self, "_defaultFullFlushFlag"));
    if (u.truthy(try u.get(rt, self, "writableFinished"))) {
        if (u.truthy(callback)) {
            _ = try u.call(rt, try node_shared.state_get(rt, state, "process"), "nextTick", &.{callback});
        }
    } else if (u.truthy(try u.get(rt, self, "writableEnded"))) {
        if (u.truthy(callback)) _ = try u.call(rt, self, "once", &.{ u.text(rt, "end"), callback });
    } else {
        const buffers = try node_shared.state_get(rt, state, "kFlushBuffers");
        const flush_buffer = try object.get_property(rt, buffers, try @import("../conversions.zig").to_property_key(rt, kind));
        _ = try u.call(rt, self, "write", &.{ flush_buffer, u.text(rt, ""), callback });
    }
    return undefined_value;
}

//
// close(callback): finished(this, callback) when given, then destroy().
//
fn base_close(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const callback = argument(call_info, 0);
    if (u.truthy(callback)) {
        _ = try u.invoke(rt, try node_shared.state_get(rt, state, "finished"), undefined_value, &.{ call_info.this, callback });
    }
    _ = try u.call(rt, call_info.this, "destroy", &.{});
    return undefined_value;
}

//
// _destroy(err, callback): _close(this), then callback(err).
//
fn base_destroy(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    try close_engine(rt, call_info.this);
    _ = try u.invoke(rt, argument(call_info, 1), undefined_value, &.{argument(call_info, 0)});
    return undefined_value;
}

//
// _close(engine): engine._handle?.close(), then engine._handle = null.
//
fn close_engine(rt: *Runtime, engine: Value) Thrown!void {
    const handle = try u.get(rt, engine, "_handle");
    if (!u.nullish(handle)) _ = try u.call(rt, handle, "close", &.{});
    try u.put(rt, engine, "_handle", null_value);
}

//
// _transform(chunk, encoding, cb): the default flush, a flush buffer's own, and the finish
// flush for the last chunk, then processChunk.
//
fn base_transform(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const self = call_info.this;
    const chunk = argument(call_info, 0);
    var flush_flag = u.num(try u.get(rt, self, "_defaultFlushFlag"));
    const marked = try object.get_property(rt, chunk, try node_shared.state_get(rt, state, "kFlushFlag"));
    if (value_module.is_number(marked)) flush_flag = u.num(marked);
    if (u.truthy(try u.get(rt, self, "writableEnded")) and
        u.num(try u.get(rt, self, "writableLength")) == u.num(try u.get(rt, chunk, "byteLength")))
    {
        flush_flag = max_flush(flush_flag, u.num(try u.get(rt, self, "_finishFlushFlag")));
    }
    try process_chunk(rt, state, self, chunk, flush_flag, argument(call_info, 2));
    return undefined_value;
}

//
// _processChunk(chunk, flushFlag, cb): processChunk with a callback, else processChunkSync.
//
fn base_process_chunk(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const callback = argument(call_info, 2);
    if (object.is_callable(callback)) {
        try process_chunk(rt, state, call_info.this, argument(call_info, 0), u.num(argument(call_info, 1)), callback);
        return undefined_value;
    }
    return process_chunk_sync(rt, state, call_info.this, argument(call_info, 0), u.num(argument(call_info, 1)));
}

//
// processChunk(self, chunk, flushFlag, cb): the handle's write of the chunk into the output
// buffer, with what processCallback needs kept on the handle.
//
pub fn process_chunk(rt: *Runtime, state: Value, self: Value, chunk: Value, flush_flag: f64, callback: Value) Thrown!void {
    const handle = try u.get(rt, self, "_handle");
    if (!u.truthy(handle)) {
        _ = try u.call(rt, try node_shared.state_get(rt, state, "process"), "nextTick", &.{callback});
        return;
    }
    try u.put(rt, handle, "buffer", chunk);
    try u.put(rt, handle, "cb", callback);
    const avail_out_before = u.num(try u.get(rt, self, "_chunkSize")) - u.num(try u.get(rt, self, "_outOffset"));
    try u.put(rt, handle, "availOutBefore", u.number(avail_out_before));
    const avail_in_before = try u.get(rt, chunk, "byteLength");
    try u.put(rt, handle, "availInBefore", avail_in_before);
    try u.put(rt, handle, "inOff", u.number(0));
    try u.put(rt, handle, "flushFlag", u.number(flush_flag));
    _ = try u.call(rt, handle, "write", &.{
        u.number(flush_flag),
        chunk,
        u.number(0),
        avail_in_before,
        try u.get(rt, self, "_outBuffer"),
        try u.get(rt, self, "_outOffset"),
        u.number(avail_out_before),
    });
}

//
// processCallback(), with the handle as `this`: counts the input taken, pushes the output,
// makes a new output buffer when this one is full, writes again while zlib has more output,
// handles input left after the end, and calls the chunk's callback.
//
fn process_callback(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const handle = call_info.this;
    const self = try object.get_property(rt, handle, try node_shared.state_get(rt, state, "owner_symbol"));
    const write_state = try u.get(rt, self, "_writeState");
    if (u.truthy(try u.get(rt, self, "destroyed"))) {
        try u.put(rt, handle, "buffer", null_value);
        _ = try u.call(rt, handle, "cb", &.{});
        return undefined_value;
    }
    const avail_out_after = u.num(try u.get(rt, write_state, "0"));
    const avail_in_after = u.num(try u.get(rt, write_state, "1"));
    const in_delta = u.num(try u.get(rt, handle, "availInBefore")) - avail_in_after;
    try u.put(rt, self, "bytesWritten", u.number(u.num(try u.get(rt, self, "bytesWritten")) + in_delta));
    const have = u.num(try u.get(rt, handle, "availOutBefore")) - avail_out_after;
    var stream_buffer_is_full = false;
    const buffer_result = try object.get_property(rt, self, try node_shared.state_get(rt, state, "kBufferResult"));
    if (have > 0) {
        const out_offset = u.num(try u.get(rt, self, "_outOffset"));
        const out = try u.call(rt, try u.get(rt, self, "_outBuffer"), "slice", &.{ u.number(out_offset), u.number(out_offset + have) });
        try u.put(rt, self, "_outOffset", u.number(out_offset + have));
        if (buffer_result == true_value) {
            try zlib_buffer_add_chunk(rt, state, self, out);
        } else {
            stream_buffer_is_full = !u.truthy(try u.call(rt, self, "push", &.{out}));
        }
    } else {
        std.debug.assert(have == 0);
    }
    if (u.truthy(try u.get(rt, self, "destroyed"))) {
        _ = try u.call(rt, handle, "cb", &.{});
        return undefined_value;
    }
    if (avail_out_after == 0 or u.num(try u.get(rt, self, "_outOffset")) >= u.num(try u.get(rt, self, "_chunkSize"))) {
        if (avail_out_after == 0 and buffer_result == true_value) try zlib_buffer_grow_chunk_size(rt, self);
        const chunk_size = try u.get(rt, self, "_chunkSize");
        try u.put(rt, handle, "availOutBefore", chunk_size);
        try u.put(rt, self, "_outOffset", u.number(0));
        try u.put(rt, self, "_outBuffer", try u.call(rt, try node_shared.state_get(rt, state, "Buffer"), "allocUnsafe", &.{chunk_size}));
    }
    if (avail_out_after == 0) {
        try u.put(rt, handle, "inOff", u.number(u.num(try u.get(rt, handle, "inOff")) + in_delta));
        try u.put(rt, handle, "availInBefore", u.number(avail_in_after));
        if (!stream_buffer_is_full) {
            try write_again(rt, self, handle);
        } else {
            const old_read = try u.get(rt, self, "_read");
            const context = u.plain(rt);
            try u.put(rt, context, "self", self);
            try u.put(rt, context, "handle", handle);
            try u.put(rt, context, "oldRead", old_read);
            try u.put(rt, self, "_read", u.closure(rt, read_then_write, "", 1, state, context));
        }
        return undefined_value;
    }
    if (avail_in_after > 0) {
        if (u.truthy(try u.get(rt, self, "_rejectGarbageAfterEnd"))) {
            const made = try node_shared.make_node_error(rt, try node_shared.state_get(rt, state, "ERR_TRAILING_JUNK_AFTER_STREAM_END"), &.{});
            _ = try u.call(rt, self, "destroy", &.{made});
            _ = try u.call(rt, handle, "cb", &.{made});
            return undefined_value;
        }
        if (buffer_result != true_value) _ = try u.call(rt, self, "push", &.{null_value});
    }
    try u.put(rt, handle, "buffer", null_value);
    _ = try u.call(rt, handle, "cb", &.{});
    return undefined_value;
}

//
// this.write(handle.flushFlag, this.buffer, handle.inOff, handle.availInBefore,
// self._outBuffer, self._outOffset, self._chunkSize).
//
fn write_again(rt: *Runtime, self: Value, handle: Value) Thrown!void {
    _ = try u.call(rt, handle, "write", &.{
        try u.get(rt, handle, "flushFlag"),
        try u.get(rt, handle, "buffer"),
        try u.get(rt, handle, "inOff"),
        try u.get(rt, handle, "availInBefore"),
        try u.get(rt, self, "_outBuffer"),
        try u.get(rt, self, "_outOffset"),
        try u.get(rt, self, "_chunkSize"),
    });
}

//
// self._read = (n) => { self._read = oldRead; this.write(...); self._read(n) }.
//
fn read_then_write(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const context = u.context_of(call_info);
    const self = try u.get(rt, context, "self");
    try u.put(rt, self, "_read", try u.get(rt, context, "oldRead"));
    try write_again(rt, self, try u.get(rt, context, "handle"));
    _ = try u.call(rt, self, "_read", &.{argument(call_info, 0)});
    return undefined_value;
}

//
// processChunkSync(self, chunk, flushFlag): writeSync until zlib leaves room in the output,
// gathering the output, with node's checks of maxOutputLength and trailing input.
//
fn process_chunk_sync(rt: *Runtime, state: Value, self: Value, chunk: Value, flush_flag: f64) Thrown!Value {
    var avail_in_before = u.num(try u.get(rt, chunk, "byteLength"));
    const chunk_size = u.num(try u.get(rt, self, "_chunkSize"));
    var avail_out_before = chunk_size - u.num(try u.get(rt, self, "_outOffset"));
    var in_off: f64 = 0;
    var avail_out_after: f64 = 0;
    var avail_in_after: f64 = 0;
    const buffers = u.array(rt);
    var nread: f64 = 0;
    var input_read: f64 = 0;
    const write_state = try u.get(rt, self, "_writeState");
    const handle = try u.get(rt, self, "_handle");
    var buffer = try u.get(rt, self, "_outBuffer");
    var offset = u.num(try u.get(rt, self, "_outOffset"));
    const record = u.plain(rt);
    try u.put(rt, record, "error", undefined_value);
    _ = try u.call(rt, self, "on", &.{ u.text(rt, "error"), u.closure(rt, sync_on_error, "onError", 1, state, record) });
    while (true) {
        _ = try u.call(rt, handle, "writeSync", &.{
            u.number(flush_flag),
            chunk,
            u.number(in_off),
            u.number(avail_in_before),
            buffer,
            u.number(offset),
            u.number(avail_out_before),
        });
        const failure = try u.get(rt, record, "error");
        if (u.truthy(failure)) return u.throw_value(rt, failure);
        const own_error = try object.get_property(rt, self, try node_shared.state_get(rt, state, "kError"));
        if (u.truthy(own_error)) return u.throw_value(rt, own_error);
        avail_out_after = u.num(try u.get(rt, write_state, "0"));
        avail_in_after = u.num(try u.get(rt, write_state, "1"));
        const in_delta = avail_in_before - avail_in_after;
        input_read += in_delta;
        const have = avail_out_before - avail_out_after;
        if (have > 0) {
            const out = try u.call(rt, buffer, "slice", &.{ u.number(offset), u.number(offset + have) });
            offset += have;
            try u.push(rt, buffers, out);
            nread += u.num(try u.get(rt, out, "byteLength"));
            if (nread > u.num(try u.get(rt, self, "_maxOutputLength"))) {
                try close_engine(rt, self);
                return node_shared.throw_node_error(rt, try node_shared.state_get(rt, state, "ERR_BUFFER_TOO_LARGE"), &.{try u.get(rt, self, "_maxOutputLength")});
            }
        } else {
            std.debug.assert(have == 0);
        }
        if (avail_out_after == 0 or offset >= chunk_size) {
            avail_out_before = chunk_size;
            offset = 0;
            buffer = try u.call(rt, try node_shared.state_get(rt, state, "Buffer"), "allocUnsafe", &.{u.number(chunk_size)});
        }
        if (avail_out_after == 0) {
            in_off += in_delta;
            avail_in_before = avail_in_after;
        } else {
            break;
        }
    }
    if (avail_in_after > 0 and u.truthy(try u.get(rt, self, "_rejectGarbageAfterEnd"))) {
        try close_engine(rt, self);
        return node_shared.throw_node_error(rt, try node_shared.state_get(rt, state, "ERR_TRAILING_JUNK_AFTER_STREAM_END"), &.{});
    }
    try u.put(rt, self, "bytesWritten", u.number(input_read));
    try close_engine(rt, self);
    if (nread == 0) return u.call(rt, try node_shared.state_get(rt, state, "Buffer"), "alloc", &.{u.number(0)});
    if (try u.length_of(rt, buffers) == 1) return u.at(rt, buffers, 0);
    return u.call(rt, try node_shared.state_get(rt, state, "Buffer"), "concat", &.{ buffers, u.number(nread) });
}

//
// self.on('error', function onError(er) { error = er }).
//
fn sync_on_error(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    try u.put(rt, u.context_of(call_info), "error", argument(call_info, 0));
    return undefined_value;
}

//
// zlibError(message, errno, code): ERR_TRAILING_JUNK_AFTER_STREAM_END for that code, else
// genericNodeError with errno and code.
//
fn zlib_error(rt: *Runtime, state: Value, message: Value, errno_value: Value, code: Value) Thrown!Value {
    if (u.is_text(rt, code, "ERR_TRAILING_JUNK_AFTER_STREAM_END")) {
        return node_shared.make_node_error(rt, try node_shared.state_get(rt, state, "ERR_TRAILING_JUNK_AFTER_STREAM_END"), &.{});
    }
    const details = u.plain(rt);
    try u.put(rt, details, "errno", errno_value);
    try u.put(rt, details, "code", code);
    const made = try u.invoke(rt, try node_shared.state_get(rt, state, "genericNodeError"), undefined_value, &.{ message, details });
    try u.put(rt, made, "errno", errno_value);
    try u.put(rt, made, "code", code);
    return made;
}

//
// zlibOnError(message, errno, code), with the handle as `this`: destroys the stream with the
// error and keeps it under kError.
//
fn zlib_on_error(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const self = try object.get_property(rt, call_info.this, try node_shared.state_get(rt, state, "owner_symbol"));
    const made = try zlib_error(rt, state, argument(call_info, 0), argument(call_info, 1), argument(call_info, 2));
    _ = try u.call(rt, self, "destroy", &.{made});
    try object.set_property(rt, self, try node_shared.state_get(rt, state, "kError"), made);
    return undefined_value;
}

//
// paramsAfterFlushCallback(level, strategy, callback, err), bound to the stream.
//
fn params_after_flush(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const context = u.context_of(call_info);
    const self = try u.get(rt, context, "self");
    const callback = try u.get(rt, context, "callback");
    const err = argument(call_info, 0);
    const handle = try u.get(rt, self, "_handle");
    if (u.truthy(err) or u.truthy(try u.get(rt, self, "destroyed")) or !u.truthy(handle)) {
        if (u.truthy(callback)) _ = try u.invoke(rt, callback, undefined_value, &.{err});
        return undefined_value;
    }
    const level = try u.get(rt, context, "level");
    const strategy = try u.get(rt, context, "strategy");
    _ = try u.call(rt, handle, "params", &.{ level, strategy });
    try u.put(rt, self, "_level", level);
    try u.put(rt, self, "_strategy", strategy);
    if (u.truthy(callback)) _ = try u.invoke(rt, callback, undefined_value, &.{});
    return undefined_value;
}

//
// params(level, strategy, callback): both checked, then a Z_SYNC_FLUSH before the change, or
// the callback on the next tick when nothing changes.
//
fn zlib_params(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const self = call_info.this;
    const level = argument(call_info, 0);
    const strategy = argument(call_info, 1);
    const callback = argument(call_info, 2);
    _ = try check_ranges_or_get_default(rt, state, level, "level", c.z_min_level, c.z_max_level, undefined_value);
    _ = try check_ranges_or_get_default(rt, state, strategy, "strategy", c.z_default_strategy, c.z_fixed, undefined_value);
    const same_level = @import("../operators.zig").strictly_equal(rt, try u.get(rt, self, "_level"), level);
    const same_strategy = @import("../operators.zig").strictly_equal(rt, try u.get(rt, self, "_strategy"), strategy);
    if (!same_level or !same_strategy) {
        const context = u.plain(rt);
        try u.put(rt, context, "self", self);
        try u.put(rt, context, "level", level);
        try u.put(rt, context, "strategy", strategy);
        try u.put(rt, context, "callback", callback);
        _ = try u.call(rt, self, "flush", &.{ u.number(c.z_sync_flush), u.closure(rt, params_after_flush, "bound paramsAfterFlushCallback", 1, state, context) });
    } else {
        _ = try u.call(rt, try node_shared.state_get(rt, state, "process"), "nextTick", &.{callback});
    }
    return undefined_value;
}

// ---------------------------------------------------------------------------------------
// The convenience functions: zlib.deflate(buffer, opts, callback), zlib.deflateSync(buffer,
// opts) and the others of the zlib modes, as createConvenienceMethod makes them.

//
// kMaxBufferResultChunkSize: the largest output buffer a one-shot call grows to.
//
pub const k_max_buffer_result_chunk_size: f64 = 1024 * 1024;

//
// The class name of each zlib mode, for kEngineModes.
//
pub fn class_of_mode(rt: *Runtime, state: Value, stream_mode: i32) Thrown!Value {
    inline for (zlib_classes ++ brotli_and_zstd_classes) |class| {
        if (class.mode == stream_mode) return node_shared.state_get(rt, state, class.name);
    }
    unreachable;
}

//
// syncBufferWrapper(buffer, opts): zlibBufferSyncWithDefaults(ctor, buffer) without options,
// else zlibBufferSync(new ctor(opts), buffer).
//
pub fn sync_buffer_wrapper(rt: *Runtime, state: Value, stream_mode: i32, buffer: Value, opts: Value) Thrown!Value {
    if (opts == undefined_value) return zlib_buffer_sync_with_defaults(rt, state, stream_mode, buffer);
    const class = try class_of_mode(rt, state, stream_mode);
    return zlib_buffer_sync(rt, state, try u.construct(rt, class, &.{opts}), buffer);
}

//
// asyncBufferWrapper(buffer, opts, callback): a function as opts is the callback, with {} as
// the options; then prepareOpts(buffer, opts) when the method has one, and zlibBuffer(new
// ctor(opts), buffer, callback, finishInOneWrite). Only zstdCompress has a prepareOpts,
// withPledgedSrcSize, and only it writes its input and ends the frame in separate calls.
//
pub fn async_buffer_wrapper(rt: *Runtime, state: Value, stream_mode: i32, buffer: Value, given_opts: Value, given_callback: Value) Thrown!Value {
    var opts = given_opts;
    var callback = given_callback;
    if (u.is_function(rt, opts)) {
        callback = opts;
        opts = u.plain(rt);
    }
    const zstd_compress = stream_mode == binding.mode.zstd_compress;
    if (zstd_compress) opts = try with_pledged_src_size(rt, state, buffer, opts);
    const class = try class_of_mode(rt, state, stream_mode);
    try zlib_buffer(rt, state, try u.construct(rt, class, &.{opts}), buffer, callback, !zstd_compress);
    return undefined_value;
}

//
// zlibBuffer(engine, buffer, callback, finishInOneWrite): processes the whole input with the
// finish flush in one write when nothing needs the stream, else ends the stream with the
// input and gathers its output.
//
pub fn zlib_buffer(rt: *Runtime, state: Value, engine: Value, given_buffer: Value, callback: Value, finish_in_one_write: bool) Thrown!void {
    _ = try u.invoke(rt, try node_shared.state_get(rt, state, "validateFunction"), undefined_value, &.{ callback, u.text(rt, "callback") });
    var buffer = given_buffer;
    const types = try node_shared.state_get(rt, state, "utilTypes");
    const buffer_class = try node_shared.state_get(rt, state, "Buffer");
    if (u.truthy(try u.call(rt, types, "isArrayBufferView", &.{buffer})) and !u.truthy(try u.call(rt, types, "isUint8Array", &.{buffer}))) {
        buffer = try u.call(rt, buffer_class, "from", &.{ try u.get(rt, buffer, "buffer"), try u.get(rt, buffer, "byteOffset"), try u.get(rt, buffer, "byteLength") });
    } else if (u.truthy(try u.call(rt, types, "isAnyArrayBuffer", &.{buffer}))) {
        buffer = try u.call(rt, buffer_class, "from", &.{buffer});
    }
    try u.put(rt, engine, "buffers", null_value);
    try u.put(rt, engine, "nread", u.number(0));
    try u.put(rt, engine, "cb", callback);
    _ = try u.call(rt, engine, "on", &.{ u.text(rt, "error"), node_shared.make_plain_function(rt, zlib_buffer_on_error, "zlibBufferOnError", 1, state) });
    if (finish_in_one_write and !u.truthy(try u.get(rt, engine, "_info")) and
        u.num(try u.get(rt, engine, "_defaultFlushFlag")) == (try flush_bound_at(rt, try u.get(rt, engine, "_flushBoundIdx")))[0])
    {
        if (value_module.is_string(buffer)) {
            const encoding = try u.get(rt, try u.get(rt, engine, "_writableState"), "defaultEncoding");
            buffer = try u.call(rt, buffer_class, "from", &.{ buffer, encoding });
        }
        if (u.truthy(try u.call(rt, types, "isUint8Array", &.{buffer}))) {
            try object.set_property(rt, engine, try node_shared.state_get(rt, state, "kBufferResult"), true_value);
            const done = node_shared.make_plain_function(rt, zlib_buffer_on_write_done, "zlibBufferOnWriteDone", 1, state);
            try process_chunk(rt, state, engine, buffer, u.num(try u.get(rt, engine, "_finishFlushFlag")), done);
            return;
        }
    }
    _ = try u.call(rt, engine, "on", &.{ u.text(rt, "data"), node_shared.make_plain_function(rt, zlib_buffer_on_data, "zlibBufferOnData", 1, state) });
    _ = try u.call(rt, engine, "on", &.{ u.text(rt, "end"), node_shared.make_plain_function(rt, zlib_buffer_on_end, "zlibBufferOnEnd", 0, state) });
    _ = try u.call(rt, engine, "end", &.{buffer});
}

//
// zlibBufferAddChunk(engine, chunk): keeps the chunk and counts it, closing the engine and
// calling back with ERR_BUFFER_TOO_LARGE past maxOutputLength.
//
fn zlib_buffer_add_chunk(rt: *Runtime, state: Value, engine: Value, chunk: Value) Thrown!void {
    const buffers = try u.get(rt, engine, "buffers");
    if (!u.truthy(buffers)) {
        const list = u.array(rt);
        try u.push(rt, list, chunk);
        try u.put(rt, engine, "buffers", list);
    } else {
        try u.push(rt, buffers, chunk);
    }
    const nread = u.num(try u.get(rt, engine, "nread")) + u.num(try u.get(rt, chunk, "length"));
    try u.put(rt, engine, "nread", u.number(nread));
    const max_output_length = try u.get(rt, engine, "_maxOutputLength");
    if (nread > u.num(max_output_length)) {
        _ = try u.call(rt, engine, "close", &.{});
        _ = try u.call(rt, engine, "removeAllListeners", &.{u.text(rt, "end")});
        const made = try node_shared.make_node_error(rt, try node_shared.state_get(rt, state, "ERR_BUFFER_TOO_LARGE"), &.{max_output_length});
        _ = try u.call(rt, engine, "cb", &.{made});
    }
}

//
// zlibBufferOnData(chunk), with the engine as `this`.
//
fn zlib_buffer_on_data(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    try zlib_buffer_add_chunk(rt, node_shared.state_of(call_info), call_info.this, argument(call_info, 0));
    return undefined_value;
}

//
// zlibBufferGrowChunkSize(engine): doubles the output buffer, up to kMaxBufferResultChunkSize
// and one past what maxOutputLength still allows.
//
fn zlib_buffer_grow_chunk_size(rt: *Runtime, engine: Value) Thrown!void {
    const chunk_size = u.num(try u.get(rt, engine, "_chunkSize"));
    const left = u.num(try u.get(rt, engine, "_maxOutputLength")) - u.num(try u.get(rt, engine, "nread")) + 1;
    const size = @min(@min(chunk_size * 2, k_max_buffer_result_chunk_size), left);
    if (size > chunk_size) try u.put(rt, engine, "_chunkSize", u.number(size));
}

//
// zlibBufferOnError(err), with the engine as `this`.
//
fn zlib_buffer_on_error(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    _ = try u.call(rt, call_info.this, "removeAllListeners", &.{u.text(rt, "end")});
    _ = try u.call(rt, call_info.this, "cb", &.{argument(call_info, 0)});
    return undefined_value;
}

//
// zlibBufferFinish(engine): the gathered output as one Buffer, then the engine closed and the
// callback called with the Buffer, or with { buffer, engine } for the info option.
//
fn zlib_buffer_finish(rt: *Runtime, state: Value, engine: Value) Thrown!void {
    const buffer_class = try node_shared.state_get(rt, state, "Buffer");
    const nread = try u.get(rt, engine, "nread");
    var buf: Value = undefined;
    if (u.num(nread) == 0) {
        buf = try u.call(rt, buffer_class, "alloc", &.{u.number(0)});
    } else {
        const bufs = try u.get(rt, engine, "buffers");
        buf = if (try u.length_of(rt, bufs) == 1) try u.at(rt, bufs, 0) else try u.call(rt, buffer_class, "concat", &.{ bufs, nread });
    }
    _ = try u.call(rt, engine, "close", &.{});
    if (u.truthy(try u.get(rt, engine, "_info"))) {
        const result = u.plain(rt);
        try u.put(rt, result, "buffer", buf);
        try u.put(rt, result, "engine", engine);
        _ = try u.call(rt, engine, "cb", &.{ null_value, result });
    } else {
        _ = try u.call(rt, engine, "cb", &.{ null_value, buf });
    }
}

//
// zlibBufferOnEnd(), with the engine as `this`.
//
fn zlib_buffer_on_end(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    try zlib_buffer_finish(rt, node_shared.state_of(call_info), call_info.this);
    return undefined_value;
}

//
// zlibBufferOnWriteDone(err), with the handle as `this`: finishes once the whole input is
// processed, unless an error was already reported.
//
fn zlib_buffer_on_write_done(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const engine = try object.get_property(rt, call_info.this, try node_shared.state_get(rt, state, "owner_symbol"));
    if (argument(call_info, 0) == undefined_value and !u.truthy(try u.get(rt, engine, "destroyed"))) {
        try zlib_buffer_finish(rt, state, engine);
    }
    return undefined_value;
}

//
// toSyncInput(buffer): a string or ArrayBuffer as a Buffer, an ArrayBufferView as it is, and
// ERR_INVALID_ARG_TYPE for anything else.
//
fn to_sync_input(rt: *Runtime, state: Value, buffer: Value) Thrown!Value {
    const buffer_class = try node_shared.state_get(rt, state, "Buffer");
    if (value_module.is_string(buffer)) return u.call(rt, buffer_class, "from", &.{buffer});
    const types = try node_shared.state_get(rt, state, "utilTypes");
    if (!u.truthy(try u.call(rt, types, "isArrayBufferView", &.{buffer}))) {
        if (u.truthy(try u.call(rt, types, "isAnyArrayBuffer", &.{buffer}))) return u.call(rt, buffer_class, "from", &.{buffer});
        const expected = u.array(rt);
        for ([_][]const u8{ "string", "Buffer", "TypedArray", "DataView", "ArrayBuffer" }) |name| try u.push(rt, expected, u.text(rt, name));
        return node_shared.throw_node_error(rt, try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE"), &.{ u.text(rt, "buffer"), expected, buffer });
    }
    return buffer;
}

//
// zlibBufferSync(engine, buffer): processChunkSync with the finish flush, giving { buffer,
// engine } for the info option.
//
pub fn zlib_buffer_sync(rt: *Runtime, state: Value, engine: Value, given_buffer: Value) Thrown!Value {
    const input = try to_sync_input(rt, state, given_buffer);
    const buffer = try process_chunk_sync(rt, state, engine, input, u.num(try u.get(rt, engine, "_finishFlushFlag")));
    if (u.truthy(try u.get(rt, engine, "_info"))) {
        const result = u.plain(rt);
        try u.put(rt, result, "buffer", buffer);
        try u.put(rt, result, "engine", engine);
        return result;
    }
    return buffer;
}

//
// zlibSyncOnError(message, errno, code), with the handle as `this`.
//
fn zlib_sync_on_error(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const made = try zlib_error(rt, state, argument(call_info, 0), argument(call_info, 1), argument(call_info, 2));
    try object.set_property(rt, call_info.this, try node_shared.state_get(rt, state, "kError"), made);
    return undefined_value;
}

//
// createDefaultHandle(mode, writeState): the native handle the engine for the mode makes when
// its constructor gets no options.
//
fn create_default_handle(rt: *Runtime, state: Value, stream_mode: i32, write_state: Value) Thrown!Value {
    const process_callback_value = try node_shared.state_get(rt, state, "zlibProcessCallback");
    switch (stream_mode) {
        binding.mode.brotli_encode, binding.mode.brotli_decode => {
            const name = if (stream_mode == binding.mode.brotli_decode) "BrotliDecoderHandle" else "BrotliEncoderHandle";
            const handle = try u.construct(rt, try node_shared.state_get(rt, state, name), &.{u.number(@floatFromInt(stream_mode))});
            const params = try node_shared.state_get(rt, state, "brotliInitParamsArray");
            _ = try u.call(rt, params, "fill", &.{u.number(-1)});
            _ = try u.call(rt, handle, "init", &.{ params, write_state, process_callback_value, undefined_value });
            return handle;
        },
        binding.mode.zstd_compress => {
            const params = try node_shared.state_get(rt, state, "zstdInitCParamsArray");
            _ = try u.call(rt, params, "fill", &.{u.number(-1)});
            const handle = try u.construct(rt, try node_shared.state_get(rt, state, "ZstdCompressHandle"), &.{});
            _ = try u.call(rt, handle, "init", &.{ params, undefined_value, write_state, process_callback_value, undefined_value, false_value });
            return handle;
        },
        binding.mode.zstd_decompress => {
            const params = try node_shared.state_get(rt, state, "zstdInitDParamsArray");
            _ = try u.call(rt, params, "fill", &.{u.number(-1)});
            const handle = try u.construct(rt, try node_shared.state_get(rt, state, "ZstdDecompressHandle"), &.{});
            _ = try u.call(rt, handle, "init", &.{ params, undefined_value, write_state, process_callback_value, undefined_value, false_value });
            return handle;
        },
        else => {},
    }
    const handle = try u.construct(rt, try node_shared.state_get(rt, state, "ZlibHandle"), &.{u.number(@floatFromInt(stream_mode))});
    _ = try u.call(rt, handle, "init", &.{
        u.number(c.z_default_windowbits),
        u.number(c.z_default_compression),
        u.number(c.z_default_memlevel),
        u.number(c.z_default_strategy),
        write_state,
        try node_shared.state_get(rt, state, "zlibProcessCallback"),
        undefined_value,
        false_value,
    });
    return handle;
}

//
// zlibBufferSyncWithDefaults(ctor, buffer): drives a default handle directly, with the scratch
// buffer kept between calls, and closes the handle however the call ends.
//
pub fn zlib_buffer_sync_with_defaults(rt: *Runtime, state: Value, stream_mode: i32, buffer: Value) Thrown!Value {
    const chunk = try to_sync_input(rt, state, buffer);
    const write_state = try u.construct_global(rt, "Uint32Array", &.{u.number(2)});
    const handle = try create_default_handle(rt, state, stream_mode, write_state);
    try u.put(rt, handle, "onerror", node_shared.make_plain_function(rt, zlib_sync_on_error, "zlibSyncOnError", 3, state));
    var scratch = try node_shared.state_get(rt, state, "syncScratchBuffer");
    if (scratch == undefined_value) {
        scratch = try u.call(rt, try node_shared.state_get(rt, state, "Buffer"), "allocUnsafeSlow", &.{u.number(c.z_default_chunk)});
    }
    node_shared.state_set(rt, state, "syncScratchBuffer", undefined_value);
    const result = process_sync_with_defaults(rt, state, handle, write_state, chunk, default_finish_flush(stream_mode), scratch) catch {
        const thrown = u.take_exception(rt);
        _ = try u.call(rt, handle, "close", &.{});
        node_shared.state_set(rt, state, "syncScratchBuffer", scratch);
        return u.throw_value(rt, thrown);
    };
    _ = try u.call(rt, handle, "close", &.{});
    node_shared.state_set(rt, state, "syncScratchBuffer", scratch);
    return result;
}

//
// processSyncWithDefaults(handle, writeState, chunk, flushFlag, scratch): processChunkSync
// for an engine made without options, into the scratch buffer first.
//
fn process_sync_with_defaults(rt: *Runtime, state: Value, handle: Value, write_state: Value, chunk: Value, flush_flag: f64, scratch: Value) Thrown!Value {
    const chunk_size = c.z_default_chunk;
    const buffer_class = try node_shared.state_get(rt, state, "Buffer");
    const k_error = try node_shared.state_get(rt, state, "kError");
    var out = scratch;
    var in_off: f64 = 0;
    var avail_in = u.num(try u.get(rt, chunk, "byteLength"));
    var buffers = null_value;
    var nread: f64 = 0;
    while (true) {
        _ = try u.call(rt, handle, "writeSync", &.{ u.number(flush_flag), chunk, u.number(in_off), u.number(avail_in), out, u.number(0), u.number(chunk_size) });
        const failure = try object.get_property(rt, handle, k_error);
        if (failure != undefined_value) return u.throw_value(rt, failure);
        const avail_out_after = u.num(try u.get(rt, write_state, "0"));
        const avail_in_after = u.num(try u.get(rt, write_state, "1"));
        const have = chunk_size - avail_out_after;
        if (have > 0) {
            nread += have;
            if (nread > c.k_max_length) {
                return node_shared.throw_node_error(rt, try node_shared.state_get(rt, state, "ERR_BUFFER_TOO_LARGE"), &.{u.number(c.k_max_length)});
            }
            if (out != scratch) {
                try u.push(rt, buffers, try u.call(rt, out, "subarray", &.{ u.number(0), u.number(have) }));
            } else if (avail_out_after == 0) {
                buffers = u.array(rt);
                try u.push(rt, buffers, out);
            }
        }
        if (avail_out_after != 0) break;
        in_off += avail_in - avail_in_after;
        avail_in = avail_in_after;
        out = try u.call(rt, buffer_class, "allocUnsafe", &.{u.number(chunk_size)});
    }
    if (nread == 0) return u.call(rt, buffer_class, "alloc", &.{u.number(0)});
    if (buffers == null_value) {
        const result = try u.call(rt, buffer_class, "allocUnsafe", &.{u.number(nread)});
        _ = try u.call(rt, scratch, "copy", &.{ result, u.number(0), u.number(0), u.number(nread) });
        return result;
    }
    return u.call(rt, buffer_class, "concat", &.{ buffers, u.number(nread) });
}

// ---------------------------------------------------------------------------------------
// The brotli and zstd streams: Brotli, BrotliCompress and BrotliDecompress, as functions in
// node's style, and Zstd, ZstdCompress and ZstdDecompress, as classes.

//
// The brotli and zstd stream classes, with their modes. Their names are labels, since a
// string of one would keep brotli's or zstd's code in every program that loads node:zlib
// (node-zlib-binding.zig's kept_names).
//
pub const brotli_and_zstd_classes = [_]ZlibClass{
    .{ .name = runtime_state.label("BrotliCompress"), .mode = binding.mode.brotli_encode },
    .{ .name = runtime_state.label("BrotliDecompress"), .mode = binding.mode.brotli_decode },
    .{ .name = runtime_state.label("ZstdCompress"), .mode = binding.mode.zstd_compress },
    .{ .name = runtime_state.label("ZstdDecompress"), .mode = binding.mode.zstd_decompress },
};

//
// MathMax(...) over the constants whose names start with `prefix`, 0 for the rest, as zlib.js
// computes kMaxBrotliParam, kMaxZstdCParam and kMaxZstdDParam from the constants object.
//
pub fn max_param(prefix: []const u8) f64 {
    var largest: f64 = -std.math.inf(f64);
    for (constants_module.constants_table) |constant| {
        const value: f64 = if (std.mem.startsWith(u8, constant.name, prefix)) constant.value else 0;
        largest = @max(largest, value);
    }
    return largest;
}

//
// The flush values of a { flush, finishFlush, fullFlush } defaults object.
//
fn make_default_opts(rt: *Runtime, flush: f64, finish_flush: f64, full_flush: f64) Thrown!Value {
    const made = u.plain(rt);
    try u.put(rt, made, "flush", u.number(flush));
    try u.put(rt, made, "finishFlush", u.number(finish_flush));
    try u.put(rt, made, "fullFlush", u.number(full_flush));
    return made;
}

//
// Makes Brotli, BrotliCompress, BrotliDecompress, Zstd, ZstdCompress and ZstdDecompress, the
// parameter arrays they fill and the defaults objects, keeping each in the state.
//
fn create_brotli_and_zstd_classes(rt: *Runtime, state: Value, base: Value, zlib: Value) Thrown!void {
    node_shared.state_set(rt, state, "brotliInitParamsArray", try u.construct_global(rt, "Uint32Array", &.{u.number(max_param("BROTLI_PARAM_") + 1)}));
    node_shared.state_set(rt, state, "zstdInitCParamsArray", try u.construct_global(rt, "Uint32Array", &.{u.number(max_param("ZSTD_c_") + 1)}));
    node_shared.state_set(rt, state, "zstdInitDParamsArray", try u.construct_global(rt, "Uint32Array", &.{u.number(max_param("ZSTD_d_") + 1)}));
    node_shared.state_set(rt, state, "brotliDefaultOpts", try make_default_opts(rt, c.brotli_operation_process, c.brotli_operation_finish, c.brotli_operation_flush));
    node_shared.state_set(rt, state, "zstdDefaultOpts", try make_default_opts(rt, c.zstd_e_continue, c.zstd_e_end, c.zstd_e_flush));

    const brotli = try make_function_class(rt, state, brotli_function_body, "Brotli", 2, zlib);
    node_shared.state_set(rt, state, "Brotli", brotli);
    const brotli_compress = try make_function_class(rt, state, brotli_stream_body(binding.mode.brotli_encode), runtime_state.label("BrotliCompress"), 1, brotli);
    node_shared.state_set(rt, state, runtime_state.label("BrotliCompress"), brotli_compress);
    const brotli_decompress = try make_function_class(rt, state, brotli_stream_body(binding.mode.brotli_decode), runtime_state.label("BrotliDecompress"), 1, brotli);
    node_shared.state_set(rt, state, runtime_state.label("BrotliDecompress"), brotli_decompress);

    const zstd = try make_es_class(rt, state, zstd_class_body, "Zstd", 4, base);
    node_shared.state_set(rt, state, "Zstd", zstd);
    const zstd_compress = try make_es_class(rt, state, zstd_subclass_body(binding.mode.zstd_compress), runtime_state.label("ZstdCompress"), 1, zstd);
    node_shared.state_set(rt, state, runtime_state.label("ZstdCompress"), zstd_compress);
    const zstd_decompress = try make_es_class(rt, state, zstd_subclass_body(binding.mode.zstd_decompress), runtime_state.label("ZstdDecompress"), 1, zstd);
    node_shared.state_set(rt, state, runtime_state.label("ZstdDecompress"), zstd_decompress);
}

//
// A class as `class Name extends parent` makes one: a constructor whose prototype inherits
// the parent's prototype and which inherits the parent, callable only with new.
//
fn make_es_class(rt: *Runtime, state: Value, comptime body: define.NativeBody, name: []const u8, length: u32, parent: Value) Thrown!Value {
    const prototype = object.create_object(rt, try u.get(rt, parent, "prototype"));
    return node_shared.create_class(rt, body, name, length, prototype, parent, state);
}

//
// BrotliCompress(opts) and BrotliDecompress(opts): Brotli.call(this, opts, MODE). Called
// without new, node warns with DEP0184 through deprecateInstantiation; jsn leaves the
// deprecated call's warning out, as it does for the zlib classes (see docs/zlib.md).
//
fn brotli_stream_body(comptime stream_mode: i32) define.NativeBody {
    return struct {
        fn body(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
            const state = node_shared.state_of(call_info);
            const made = try node_shared.begin_construct(rt, call_info);
            const opts = argument(call_info, 0);
            if (made == undefined_value) {
                return function.construct(rt, call_info.callee, &.{opts}, call_info.callee);
            }
            try brotli_construct(rt, state, made, opts, u.number(@floatFromInt(stream_mode)));
            return node_shared.finish_construct(made, undefined_value);
        }
    }.body;
}

//
// Brotli called as a function: Brotli.call(this, opts, mode).
//
fn brotli_function_body(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const made = try node_shared.begin_construct(rt, call_info);
    const self = if (made == undefined_value) call_info.this else made;
    try brotli_construct(rt, state, self, argument(call_info, 0), argument(call_info, 1));
    return node_shared.finish_construct(made, undefined_value);
}

//
// The checks of each key of opts.params that Brotli and Zstd make: the key as a number is
// a parameter no greater than `max` that the array does not hold yet, and its value is a
// number or a boolean. Each value is kept in `params`.
//
fn fill_params(rt: *Runtime, state: Value, opts: Value, params: Value, max: f64, comptime invalid_code: []const u8) Thrown!void {
    if (u.nullish(opts)) return;
    const given = try u.get(rt, opts, "params");
    if (!u.truthy(given)) return;
    const keys = try u.call(rt, try u.global(rt, "Object"), "keys", &.{given});
    const count = try u.length_of(rt, keys);
    var position: u64 = 0;
    while (position < count) : (position += 1) {
        const orig_key = try u.at(rt, keys, position);
        const key = try conversions.to_number(rt, orig_key);
        if (std.math.isNan(key) or key < 0 or key > max or
            try conversions.to_int32(rt, try object.get_property(rt, params, try conversions.to_property_key(rt, u.number(key)))) != -1)
        {
            return node_shared.throw_node_error(rt, try node_shared.state_get(rt, state, invalid_code), &.{orig_key});
        }
        const value = try object.get_property(rt, try u.get(rt, opts, "params"), try conversions.to_property_key(rt, orig_key));
        if (!value_module.is_number(value) and value != true_value and value != false_value) {
            const original = try object.get_property(rt, try u.get(rt, opts, "params"), try conversions.to_property_key(rt, orig_key));
            return node_shared.throw_node_error(rt, try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE"), &.{ u.text(rt, "options.params[key]"), u.text(rt, "number"), original });
        }
        try object.set_property(rt, params, try conversions.to_property_key(rt, u.number(key)), value);
    }
}

//
// opts?.dictionary checked: an ArrayBufferView as it is, an ArrayBuffer as `convert` makes a
// view of it, and ERR_INVALID_ARG_TYPE for anything else but undefined.
//
fn read_dictionary(rt: *Runtime, state: Value, opts: Value, comptime as_buffer: bool) Thrown!Value {
    var dictionary = if (u.nullish(opts)) undefined_value else try u.get(rt, opts, "dictionary");
    const types = try node_shared.state_get(rt, state, "utilTypes");
    if (dictionary != undefined_value and !u.truthy(try u.call(rt, types, "isArrayBufferView", &.{dictionary}))) {
        if (u.truthy(try u.call(rt, types, "isAnyArrayBuffer", &.{dictionary}))) {
            if (as_buffer) {
                dictionary = try u.call(rt, try node_shared.state_get(rt, state, "Buffer"), "from", &.{dictionary});
            } else {
                dictionary = try u.construct_global(rt, "Uint8Array", &.{dictionary});
            }
        } else {
            const expected = u.array(rt);
            for ([_][]const u8{ "Buffer", "TypedArray", "DataView", "ArrayBuffer" }) |name| try u.push(rt, expected, u.text(rt, name));
            return node_shared.throw_node_error(rt, try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE"), &.{ u.text(rt, "options.dictionary"), expected, dictionary });
        }
    }
    return dictionary;
}

//
// Brotli(opts, mode): the parameters and the dictionary checked, the native encoder or
// decoder made and initialised, then ZlibBase with brotli's flush defaults.
//
fn brotli_construct(rt: *Runtime, state: Value, self: Value, opts: Value, mode_value: Value) Thrown!void {
    const mode_number = if (value_module.is_number(mode_value)) u.num(mode_value) else std.math.nan(f64);
    if (mode_number != @as(f64, @floatFromInt(binding.mode.brotli_decode)) and mode_number != @as(f64, @floatFromInt(binding.mode.brotli_encode))) {
        return throw_internal_assertion(rt, null);
    }
    const params = try node_shared.state_get(rt, state, "brotliInitParamsArray");
    _ = try u.call(rt, params, "fill", &.{u.number(-1)});
    try fill_params(rt, state, opts, params, max_param("BROTLI_PARAM_"), "ERR_BROTLI_INVALID_PARAM");
    const dictionary = try read_dictionary(rt, state, opts, true);
    const decode = mode_number == @as(f64, @floatFromInt(binding.mode.brotli_decode));
    const handle_class = try node_shared.state_get(rt, state, if (decode) "BrotliDecoderHandle" else "BrotliEncoderHandle");
    const handle = try u.construct(rt, handle_class, &.{mode_value});
    const write_state = try u.construct_global(rt, "Uint32Array", &.{u.number(2)});
    try u.put(rt, self, "_writeState", write_state);
    _ = try u.call(rt, handle, "init", &.{ params, write_state, try node_shared.state_get(rt, state, "zlibProcessCallback"), dictionary });
    try zlib_base_construct(rt, state, self, opts, mode_value, handle, try node_shared.state_get(rt, state, "brotliDefaultOpts"));
}

//
// Zstd's constructor(opts, mode, initParamsArray, maxParam): the parameters and the
// dictionary checked, the native compressor or decompressor made and initialised with the
// pledged size, then super() and this._writeState.
//
fn zstd_class_body(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    try node_shared.require_new(rt, call_info, "Zstd");
    return zstd_construct(rt, state, call_info.new_target, argument(call_info, 0), argument(call_info, 1), argument(call_info, 2), argument(call_info, 3));
}

fn zstd_construct(rt: *Runtime, state: Value, new_target: Value, opts: Value, mode_value: Value, params: Value, max_value: Value) Thrown!Value {
    const compress = value_module.is_number(mode_value) and u.num(mode_value) == @as(f64, @floatFromInt(binding.mode.zstd_compress));
    const decompress = value_module.is_number(mode_value) and u.num(mode_value) == @as(f64, @floatFromInt(binding.mode.zstd_decompress));
    if (!compress and !decompress) return throw_internal_assertion(rt, null);
    _ = try u.call(rt, params, "fill", &.{u.number(-1)});
    try fill_params(rt, state, opts, params, try conversions.to_number(rt, max_value), "ERR_ZSTD_INVALID_PARAM");
    const dictionary = try read_dictionary(rt, state, opts, false);
    const handle = try u.construct(rt, try node_shared.state_get(rt, state, if (compress) "ZstdCompressHandle" else "ZstdDecompressHandle"), &.{});
    const pledged_src_size = if (u.nullish(opts)) undefined_value else try u.get(rt, opts, "pledgedSrcSize");
    const write_state = try u.construct_global(rt, "Uint32Array", &.{u.number(2)});
    const reject = if (u.nullish(opts)) undefined_value else try u.get(rt, opts, "rejectGarbageAfterEnd");
    _ = try u.call(rt, handle, "init", &.{
        params,
        pledged_src_size,
        write_state,
        try node_shared.state_get(rt, state, "zlibProcessCallback"),
        dictionary,
        u.boolean(reject == true_value),
    });
    const self = try u.super_construct(rt, try node_shared.state_get(rt, state, "ZlibBase"), &.{ opts, mode_value, handle, try node_shared.state_get(rt, state, "zstdDefaultOpts") }, new_target);
    try u.put(rt, self, "_writeState", write_state);
    return self;
}

//
// ZstdCompress's and ZstdDecompress's constructor(opts): super(opts, MODE, the parameter
// array, its largest key).
//
fn zstd_subclass_body(comptime stream_mode: i32) define.NativeBody {
    return struct {
        fn body(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
            const state = node_shared.state_of(call_info);
            const compress = stream_mode == binding.mode.zstd_compress;
            try node_shared.require_new(rt, call_info, if (compress) runtime_state.label("ZstdCompress") else runtime_state.label("ZstdDecompress"));
            const params = try node_shared.state_get(rt, state, if (compress) "zstdInitCParamsArray" else "zstdInitDParamsArray");
            const max = max_param(if (compress) "ZSTD_c_" else "ZSTD_d_");
            const zstd = try node_shared.state_get(rt, state, "Zstd");
            return u.super_construct(rt, zstd, &.{ argument(call_info, 0), u.number(@floatFromInt(stream_mode)), params, u.number(max) }, call_info.new_target);
        }
    }.body;
}

//
// defaultFinishFlush(mode): the finish flush of the mode's defaults.
//
pub fn default_finish_flush(stream_mode: i32) f64 {
    if (stream_mode == binding.mode.brotli_encode or stream_mode == binding.mode.brotli_decode) return c.brotli_operation_finish;
    if (stream_mode == binding.mode.zstd_compress or stream_mode == binding.mode.zstd_decompress) return c.zstd_e_end;
    return c.z_finish;
}

//
// withPledgedSrcSize(buffer, opts): opts with pledgedSrcSize set to the input's byte length,
// unless it is set already, a string is written with an encoding other than UTF-8, or the
// input is neither a string nor a buffer.
//
pub fn with_pledged_src_size(rt: *Runtime, state: Value, buffer: Value, opts: Value) Thrown!Value {
    if (!u.nullish(opts) and try u.get(rt, opts, "pledgedSrcSize") != undefined_value) return opts;
    var pledged: Value = undefined;
    const types = try node_shared.state_get(rt, state, "utilTypes");
    if (value_module.is_string(buffer)) {
        const encoding = if (u.nullish(opts)) undefined_value else try u.get(rt, opts, "defaultEncoding");
        if (!u.nullish(encoding) and !u.is_text(rt, encoding, "utf8") and !u.is_text(rt, encoding, "utf-8")) return opts;
        pledged = try u.call(rt, try node_shared.state_get(rt, state, "Buffer"), "byteLength", &.{buffer});
    } else if (u.truthy(try u.call(rt, types, "isArrayBufferView", &.{buffer})) or u.truthy(try u.call(rt, types, "isAnyArrayBuffer", &.{buffer}))) {
        pledged = try u.get(rt, buffer, "byteLength");
    } else {
        return opts;
    }
    const made = object.create_object(rt, null_value);
    if (!u.nullish(opts)) _ = try u.call(rt, try u.global(rt, "Object"), "assign", &.{ made, opts });
    try u.put(rt, made, "pledgedSrcSize", pledged);
    return made;
}

// ---------------------------------------------------------------------------------------
// crc32, crc32c and the createDeflate-style factories.

//
// crc32(data, value = 0) and crc32c(data, value = 0): data must be a string or an
// ArrayBufferView, value a uint32, then the native function with -0 made +0.
//
pub fn crc_wrapper(rt: *Runtime, state: Value, data: Value, given_value: Value, comptime native_name: []const u8) Thrown!Value {
    const value = if (given_value == undefined_value) u.number(0) else given_value;
    const types = try node_shared.state_get(rt, state, "utilTypes");
    if (!value_module.is_string(data) and !u.truthy(try u.call(rt, types, "isArrayBufferView", &.{data}))) {
        const expected = u.array(rt);
        for ([_][]const u8{ "Buffer", "TypedArray", "DataView", "string" }) |name| try u.push(rt, expected, u.text(rt, name));
        return node_shared.throw_node_error(rt, try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE"), &.{ u.text(rt, "data"), expected, data });
    }
    _ = try u.invoke(rt, try node_shared.state_get(rt, state, "validateUint32"), undefined_value, &.{ value, u.text(rt, "value") });
    const coerced = u.number(u.num(value) + 0);
    return u.call(rt, try node_shared.state_get(rt, state, "binding"), native_name, &.{ data, coerced });
}

test {
    _ = @import("node-zlib-stream.test.zig");
}
