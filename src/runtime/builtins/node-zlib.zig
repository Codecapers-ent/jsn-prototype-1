//
// Implements node:zlib in Zig: the deflate, gzip, brotli and zstd
// compression functions in their synchronous, callback and Transform
// stream forms, the constants and codes objects, crc32 and crc32c, and
// the ZIP archive classes ZipEntry, ZipBuffer and ZipFile with
// createZipArchive, zipFiles and the content size limit. The algorithms
// are in node-zlib-core.zig, node-brotli-core.zig and node-zip-core.zig;
// this file is the JavaScript surface node gives, in node's order with
// node's names, lengths and errors. A stream gathers its input and
// gives the whole output when it ends, and callback work runs on the
// immediate queue, as docs/zlib.md records. node-modules.zig evaluates
// the module by calling evaluate_zlib here.
//

const std = @import("std");
const array_module = @import("../array.zig");
const brotli = @import("node-brotli-core.zig");
const conversions = @import("../conversions.zig");
const core = @import("node-zlib-core.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const node_buffer = @import("node-buffer.zig");
const node_crypto = @import("node-crypto.zig");
const node_modules = @import("node-modules.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const promise = @import("../promise.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");
const zip = @import("node-zip-core.zig");
const zlib_stream = @import("node-zlib-stream.zig");
const constants_module = @import("node-zlib-constants.zig");
const constants_table = constants_module.constants_table;

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const attribute = property_table.attribute;
const false_value = value_module.false_value;
const null_value = value_module.null_value;
const true_value = value_module.true_value;
const undefined_value = value_module.undefined_value;

const make_record = node_crypto.make_record;
const field = node_crypto.field;
const set_field = node_crypto.set_field;
const field_bool = node_crypto.field_bool;
const set_field_bool = node_crypto.set_field_bool;
const field_number = node_crypto.field_number;
const set_field_number = node_crypto.set_field_number;
const field_is_text = node_crypto.field_is_text;
const property = node_crypto.property;
const set_property = node_crypto.set_property;
const call_method = node_crypto.call_method;
const call_value = node_crypto.call_value;
const is_function = node_crypto.is_function;
const make_closure = node_crypto.make_closure;
const held_of = node_crypto.held_of;
const out_of_memory = node_crypto.out_of_memory;
const text = node_crypto.text;
const text_bytes = node_crypto.text_bytes;
const buffer_from_bytes = node_crypto.buffer_from_bytes;
const copy_view_bytes = node_crypto.copy_view_bytes;

//
// Returns the shared state a module function was made with: its first
// slot holds the state itself, or a kind holder record whose state field
// holds it.
//
pub fn state_of(rt: *Runtime, call: *const define.NativeCall) Value {
    const held = define.slots_of(call.callee)[0];
    assert(value_module.is_object(held));
    const state = object.get_property(
        rt,
        held,
        define.key_of(rt, "state"),
    ) catch unreachable;
    if (value_module.is_object(state)) {
        return state;
    }
    return held;
}

//
// The names node:zlib exports besides the default export, in the order
// the default export object holds them.
//
pub const export_names = [_][]const u8{
    "crc32", "crc32c", "Deflate", "Inflate", "Gzip", "Gunzip",
    "DeflateRaw", "InflateRaw", "Unzip", "BrotliCompress",
    "BrotliDecompress", "ZstdCompress", "ZstdDecompress", "deflate",
    "deflateSync", "gzip", "gzipSync", "deflateRaw", "deflateRawSync",
    "unzip", "unzipSync", "inflate", "inflateSync", "gunzip", "gunzipSync",
    "inflateRaw", "inflateRawSync", "brotliCompress", "brotliCompressSync",
    "brotliDecompress", "brotliDecompressSync", "zstdCompress",
    "zstdCompressSync", "zstdDecompress", "zstdDecompressSync",
    "createDeflate", "createInflate", "createDeflateRaw",
    "createInflateRaw", "createGzip", "createGunzip", "createUnzip",
    "createBrotliCompress", "createBrotliDecompress", "createZstdCompress",
    "createZstdDecompress", "constants", "codes", "ZipEntry", "ZipFile",
    "ZipBuffer", "createZipArchive", "createZipArchiveSync", "zipFiles",
    "getMaxZipContentSize", "setMaxZipContentSize",
};

//
// One compression operation: its name in a holder record, the class and
// factory names node gives it, and the mode number the constants table
// holds for it.
//
pub const Operation = struct {
    kind: []const u8,
    class_name: []const u8,
    factory_name: []const u8,
    mode: u32,
};

//
// Every compression operation, in the order the module holds the
// classes.
//
pub const operations = [_]Operation{
    .{ .kind = "deflate", .class_name = "Deflate", .factory_name = "createDeflate", .mode = 1 },
    .{ .kind = "inflate", .class_name = "Inflate", .factory_name = "createInflate", .mode = 2 },
    .{ .kind = "gzip", .class_name = "Gzip", .factory_name = "createGzip", .mode = 3 },
    .{ .kind = "gunzip", .class_name = "Gunzip", .factory_name = "createGunzip", .mode = 4 },
    .{
        .kind = "deflateRaw",
        .class_name = "DeflateRaw",
        .factory_name = "createDeflateRaw",
        .mode = 5,
    },
    .{
        .kind = "inflateRaw",
        .class_name = "InflateRaw",
        .factory_name = "createInflateRaw",
        .mode = 6,
    },
    .{ .kind = "unzip", .class_name = "Unzip", .factory_name = "createUnzip", .mode = 7 },
    .{
        .kind = "brotliDecompress",
        .class_name = "BrotliDecompress",
        .factory_name = "createBrotliDecompress",
        .mode = 8,
    },
    .{
        .kind = "brotliCompress",
        .class_name = "BrotliCompress",
        .factory_name = "createBrotliCompress",
        .mode = 9,
    },
    .{
        .kind = "zstdCompress",
        .class_name = "ZstdCompress",
        .factory_name = "createZstdCompress",
        .mode = 10,
    },
    .{
        .kind = "zstdDecompress",
        .class_name = "ZstdDecompress",
        .factory_name = "createZstdDecompress",
        .mode = 11,
    },
};

//
// Returns the operation a holder record names.
//
pub fn operation_of(rt: *Runtime, holder: Value) Operation {
    assert(value_module.is_object(holder));
    for (operations) |operation| {
        if (field_is_text(rt, holder, "kind", operation.kind)) {
            return operation;
        }
    }
    unreachable;
}

//
// Returns whether `kind` compresses, rather than decompresses.
//
pub fn is_compression(kind: []const u8) bool {
    assert(kind.len > 0);
    const names = [_][]const u8{
        "deflate", "gzip", "deflateRaw", "brotliCompress", "zstdCompress",
    };
    for (names) |name| {
        if (std.mem.eql(u8, kind, name)) {
            return true;
        }
    }
    return false;
}

//
// Throws node's ERR_INVALID_ARG_TYPE for argument `name`.
//
pub fn throw_invalid_arg_type(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    expected: Value,
    received: Value,
) Thrown {
    assert(name.len > 0);
    return node_crypto.throw_invalid_arg_type(rt, state, name, expected, received);
}

//
// Throws node's ERR_OUT_OF_RANGE for `name`.
//
pub fn throw_out_of_range(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    range: []const u8,
    received: Value,
) Thrown {
    assert(name.len > 0);
    return node_crypto.throw_out_of_range(rt, state, name, range, received);
}

//
// Makes an error with `message` and the code property `code`, as node's
// zlib errors carry theirs on a plain Error.
//
pub fn make_zlib_error(
    rt: *Runtime,
    code: []const u8,
    message: []const u8,
    errno_value: i32,
) Thrown!Value {
    assert(code.len > 0);
    assert(message.len > 0);
    const made = try node_crypto.make_coded_error(rt, "Error", code, message);
    try set_property(rt, made, "errno", value_module.from_number(@floatFromInt(errno_value)));
    assert(value_module.is_object(made));
    return made;
}

//
// Returns the error a failed operation gives, with node's code and
// message for the operation and the failure.
//
pub fn operation_error(
    rt: *Runtime,
    kind: []const u8,
    failure: anyerror,
) Thrown!Value {
    assert(kind.len > 0);
    if (failure == error.OutputTooLarge) {
        return make_zlib_error(
            rt,
            "ERR_BUFFER_TOO_LARGE",
            "Cannot create a Buffer larger than the maxOutputLength",
            0,
        );
    }
    if (failure == error.DictionaryMismatch) {
        return make_zlib_error(rt, "Z_NEED_DICT", "Missing dictionary", 2);
    }
    if (failure == error.TrailingJunk) {
        return make_zlib_error(
            rt,
            "ERR_TRAILING_JUNK_AFTER_STREAM_END",
            "Trailing junk found after the end of the compressed stream",
            0,
        );
    }
    if (failure == error.UnexpectedEnd) {
        return make_zlib_error(rt, "Z_BUF_ERROR", "unexpected end of file", -5);
    }
    if (std.mem.startsWith(u8, kind, "brotli")) {
        return make_zlib_error(
            rt,
            "ERR__ERROR_FORMAT_PADDING_1",
            "Decompression failed",
            -14,
        );
    }
    if (std.mem.startsWith(u8, kind, "zstd")) {
        return make_zlib_error(
            rt,
            "ZSTD_error_prefix_unknown",
            "Unknown frame descriptor",
            10,
        );
    }
    if (std.mem.eql(u8, kind, "inflateRaw")) {
        return make_zlib_error(rt, "Z_DATA_ERROR", "invalid code lengths set", -3);
    }
    return make_zlib_error(rt, "Z_DATA_ERROR", "incorrect header check", -3);
}

//
// Reads an integer option from `options` under `name`, giving `fallback`
// when it is absent, and refusing a value outside `low` to `high` with
// node's ERR_OUT_OF_RANGE naming options.<name>. A fractional value is
// truncated, as node's validation truncates it.
//
pub fn read_integer_option(
    rt: *Runtime,
    state: Value,
    options: Value,
    name: []const u8,
    fallback: f64,
    low: f64,
    high: f64,
    range: []const u8,
) Thrown!f64 {
    assert(name.len > 0);
    assert(low <= high);
    if (!value_module.is_object(options)) {
        return fallback;
    }
    const given = try property(rt, options, name);
    if (given == undefined_value) {
        return fallback;
    }
    if (!value_module.is_number(given)) {
        var full: [64]u8 = undefined;
        const written = std.fmt.bufPrint(&full, "options.{s}", .{name}) catch unreachable;
        return throw_invalid_arg_type(rt, state, written, text(rt, "number"), given);
    }
    const number = value_module.to_number_unchecked(given);
    if (std.math.isNan(number)) {
        return fallback;
    }
    const truncated = @trunc(number);
    if (truncated < low or truncated > high) {
        var full: [64]u8 = undefined;
        const written = std.fmt.bufPrint(&full, "options.{s}", .{name}) catch unreachable;
        return throw_out_of_range(rt, state, written, range, given);
    }
    assert(truncated >= low and truncated <= high);
    return truncated;
}

//
// Validates a brotli or zstd params object: each key names a parameter
// id node accepts for the operation and each value is a number, with
// node's errors. The values themselves are not range checked, as node
// leaves that to the native layer.
//
pub fn validate_params(
    rt: *Runtime,
    state: Value,
    kind: []const u8,
    params: Value,
) Thrown!void {
    assert(kind.len > 0);
    if (!value_module.is_object(params)) {
        return throw_invalid_arg_type(
            rt,
            state,
            "options.params[key]",
            text(rt, "number"),
            params,
        );
    }
    const keys = try call_method(
        rt,
        try node_shared.read_global(rt, "Object"),
        "keys",
        &.{params},
    );
    const count = try node_shared.array_length(rt, keys);
    var index: u32 = 0;
    while (index < count) : (index += 1) {
        const key = try node_shared.array_at(rt, keys, index);
        var key_text = text_bytes(rt, key);
        defer key_text.deinit(runtime_state.system_allocator(rt));
        const value = try property(rt, params, key_text.items);
        if (!value_module.is_number(value)) {
            return throw_invalid_arg_type(
                rt,
                state,
                "options.params[key]",
                text(rt, "number"),
                value,
            );
        }
        var key_bytes = text_bytes(rt, key);
        defer key_bytes.deinit(runtime_state.system_allocator(rt));
        const id = std.fmt.parseInt(i64, key_bytes.items, 10) catch -9999;
        if (!params_id_is_valid(kind, id)) {
            var message: errors.MessageText = .empty;
            defer message.deinit(runtime_state.system_allocator(rt));
            errors.append_string(rt, &message, key);
            if (std.mem.startsWith(u8, kind, "brotli")) {
                errors.append_text(rt, &message, " is not a valid Brotli parameter");
            } else {
                errors.append_text(rt, &message, " is not a valid zstd parameter");
            }
            const words = string.string_from_wtf8(rt, message.items);
            var code: []const u8 = "ERR_ZSTD_INVALID_PARAM";
            if (std.mem.startsWith(u8, kind, "brotli")) {
                code = "ERR_BROTLI_INVALID_PARAM";
            }
            const made = try node_crypto.make_coded_error(rt, "RangeError", code, "error");
            try set_property(rt, made, "message", words);
            return runtime_state.throw_value(rt, made);
        }
    }
    assert(count <= 0x7fff_ffff);
}

//
// Returns whether a params id is one node accepts for the operation.
//
pub fn params_id_is_valid(kind: []const u8, id: i64) bool {
    assert(kind.len > 0);
    if (std.mem.eql(u8, kind, "brotliCompress")) {
        return id >= 0 and id <= 8;
    }
    if (std.mem.eql(u8, kind, "brotliDecompress")) {
        return id >= 0 and id <= 5;
    }
    if (std.mem.eql(u8, kind, "zstdDecompress")) {
        return id == 100;
    }
    if (id >= 100 and id <= 107) {
        return true;
    }
    if (id >= 160 and id <= 164) {
        return true;
    }
    if (id >= 200 and id <= 202) {
        return true;
    }
    return id >= 400 and id <= 402;
}

//
// Validates the options object a zlib operation takes and stores the
// readings in `holder`: level, windowBits, memLevel, strategy,
// chunkSize, flush, finishFlush, maxOutputLength, info, the dictionary
// bytes and the brotli or zstd params object. An absent options gives
// node's defaults.
//
pub fn read_options(
    rt: *Runtime,
    state: Value,
    holder: Value,
    options: Value,
    kind: []const u8,
) Thrown!void {
    assert(value_module.is_object(holder));
    assert(kind.len > 0);
    const is_brotli = std.mem.startsWith(u8, kind, "brotli");
    const is_zstd = std.mem.startsWith(u8, kind, "zstd");
    const ignores_deflate_options = is_brotli or is_zstd;
    var flush_high: f64 = 5;
    var finish_default: f64 = 4;
    if (is_brotli) {
        flush_high = 3;
        finish_default = 2;
    }
    if (is_zstd) {
        flush_high = 2;
        finish_default = 2;
    }
    var level: f64 = -1;
    if (!ignores_deflate_options) {
        level = try read_integer_option(
            rt,
            state,
            options,
            "level",
            -1,
            -1,
            9,
            ">= -1 and <= 9",
        );
    }
    set_field_number(rt, holder, "level", level);
    var window_low: f64 = 8;
    var window_range: []const u8 = ">= 8 and <= 15";
    if (std.mem.eql(u8, kind, "gzip")) {
        window_low = 9;
        window_range = ">= 9 and <= 15";
    }
    var window_bits: f64 = 15;
    if (!ignores_deflate_options) {
        window_bits = try read_integer_option(
            rt,
            state,
            options,
            "windowBits",
            15,
            window_low,
            15,
            window_range,
        );
    }
    set_field_number(rt, holder, "windowBits", window_bits);
    var mem_level: f64 = 8;
    if (!ignores_deflate_options) {
        mem_level = try read_integer_option(
            rt,
            state,
            options,
            "memLevel",
            8,
            1,
            9,
            ">= 1 and <= 9",
        );
    }
    set_field_number(rt, holder, "memLevel", mem_level);
    var strategy: f64 = 0;
    if (!ignores_deflate_options) {
        strategy = try read_integer_option(
            rt,
            state,
            options,
            "strategy",
            0,
            0,
            4,
            ">= 0 and <= 4",
        );
    }
    set_field_number(rt, holder, "strategy", strategy);
    const chunk_size = try read_integer_option(
        rt,
        state,
        options,
        "chunkSize",
        16384,
        64,
        9007199254740991,
        ">= 64",
    );
    set_field_number(rt, holder, "chunkSize", chunk_size);
    var flush_range: []const u8 = ">= 0 and <= 5";
    if (is_brotli) {
        flush_range = ">= 0 and <= 3";
    }
    if (is_zstd) {
        flush_range = ">= 0 and <= 2";
    }
    const flush = try read_integer_option(
        rt,
        state,
        options,
        "flush",
        0,
        0,
        flush_high,
        flush_range,
    );
    set_field_number(rt, holder, "flush", flush);
    const finish_flush = try read_integer_option(
        rt,
        state,
        options,
        "finishFlush",
        finish_default,
        0,
        flush_high,
        flush_range,
    );
    set_field_number(rt, holder, "finishFlush", finish_flush);
    const max_output = try read_integer_option(
        rt,
        state,
        options,
        "maxOutputLength",
        9007199254740991,
        1,
        9007199254740991,
        ">= 1 and <= 9007199254740991",
    );
    set_field_number(rt, holder, "maxOutputLength", max_output);
    set_field_bool(rt, holder, "info", false);
    set_field(rt, holder, "dictionary", undefined_value);
    set_field(rt, holder, "params", undefined_value);
    if (!value_module.is_object(options)) {
        return;
    }
    const info = try property(rt, options, "info");
    if (info != undefined_value) {
        set_field_bool(rt, holder, "info", conversions.to_boolean(info));
    }
    const dictionary = try property(rt, options, "dictionary");
    if (dictionary != undefined_value) {
        if (value_module.is_string(dictionary) or
            !node_crypto.holds_view_bytes(rt, dictionary))
        {
            const expected = node_shared.make_array(rt);
            array_module.append(rt, expected, text(rt, "Buffer"));
            array_module.append(rt, expected, text(rt, "TypedArray"));
            array_module.append(rt, expected, text(rt, "DataView"));
            array_module.append(rt, expected, text(rt, "ArrayBuffer"));
            return throw_invalid_arg_type(
                rt,
                state,
                "options.dictionary",
                expected,
                dictionary,
            );
        }
        const bytes = try read_buffer_argument(rt, state, "options.dictionary", dictionary);
        set_field(rt, holder, "dictionary", bytes);
    }
    const reject_garbage = try property(rt, options, "rejectGarbageAfterEnd");
    set_field_bool(rt, holder, "rejectGarbageAfterEnd", false);
    if (reject_garbage != undefined_value) {
        if (!value_module.is_boolean(reject_garbage)) {
            return throw_invalid_arg_type(
                rt,
                state,
                "options.rejectGarbageAfterEnd",
                text(rt, "boolean"),
                reject_garbage,
            );
        }
        set_field_bool(
            rt,
            holder,
            "rejectGarbageAfterEnd",
            conversions.to_boolean(reject_garbage),
        );
    }
    if (is_zstd) {
        const pledged = try property(rt, options, "pledgedSrcSize");
        if (pledged != undefined_value) {
            if (!value_module.is_number(pledged)) {
                const made = try node_crypto.make_coded_error(
                    rt,
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "pledgedSrcSize must be a number",
                );
                return runtime_state.throw_value(rt, made);
            }
            if (value_module.to_number_unchecked(pledged) < 0) {
                const made = try node_crypto.make_coded_error(
                    rt,
                    "RangeError",
                    "ERR_OUT_OF_RANGE",
                    "pledgedSrcSize must be non-negative",
                );
                return runtime_state.throw_value(rt, made);
            }
        }
    }
    const params = try property(rt, options, "params");
    if (params != undefined_value and params != null_value) {
        try validate_params(rt, state, kind, params);
        set_field(rt, holder, "params", params);
    }
    assert(field_number(rt, holder, "chunkSize") >= 64);
}

//
// Returns the bytes a buffer argument holds as a Buffer value: a string
// as utf8, or a Buffer, TypedArray, DataView or ArrayBuffer copied.
// Throws node's ERR_INVALID_ARG_TYPE for anything else.
//
pub fn read_buffer_argument(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    value: Value,
) Thrown!Value {
    assert(name.len > 0);
    if (value_module.is_string(value)) {
        var bytes = text_bytes(rt, value);
        defer bytes.deinit(runtime_state.system_allocator(rt));
        return buffer_from_bytes(rt, state, bytes.items);
    }
    if (copy_view_bytes(rt, value)) |held| {
        var bytes = held;
        defer bytes.deinit(runtime_state.system_allocator(rt));
        return buffer_from_bytes(rt, state, bytes.items);
    }
    const expected = node_shared.make_array(rt);
    array_module.append(rt, expected, text(rt, "string"));
    array_module.append(rt, expected, text(rt, "Buffer"));
    array_module.append(rt, expected, text(rt, "TypedArray"));
    array_module.append(rt, expected, text(rt, "DataView"));
    array_module.append(rt, expected, text(rt, "ArrayBuffer"));
    return throw_invalid_arg_type(rt, state, name, expected, value);
}

//
// Returns the bytes of a data argument in a list the caller frees: a
// string as utf8, or a view copied. The argument name in node's error
// is "buffer".
//
pub fn read_data_argument(
    rt: *Runtime,
    state: Value,
    value: Value,
) Thrown!std.ArrayList(u8) {
    assert(value_module.is_object(state));
    if (value_module.is_string(value)) {
        return text_bytes(rt, value);
    }
    if (copy_view_bytes(rt, value)) |bytes| {
        return bytes;
    }
    const expected = node_shared.make_array(rt);
    array_module.append(rt, expected, text(rt, "string"));
    array_module.append(rt, expected, text(rt, "Buffer"));
    array_module.append(rt, expected, text(rt, "TypedArray"));
    array_module.append(rt, expected, text(rt, "DataView"));
    array_module.append(rt, expected, text(rt, "ArrayBuffer"));
    return throw_invalid_arg_type(rt, state, "buffer", expected, value);
}

//
// Returns the dictionary bytes a holder holds, in a list the caller
// frees, empty when it holds none.
//
pub fn dictionary_bytes(
    rt: *Runtime,
    holder: Value,
) std.ArrayList(u8) {
    assert(value_module.is_object(holder));
    const dictionary = field(rt, holder, "dictionary");
    if (dictionary == undefined_value) {
        return .empty;
    }
    const bytes = copy_view_bytes(rt, dictionary).?;
    assert(bytes.items.len <= 0x7fff_ffff);
    return bytes;
}

//
// Runs the operation a holder names over `data` and returns the output
// bytes in a slice the caller frees, or throws node's error for the
// failure.
//
pub fn run_operation(
    rt: *Runtime,
    holder: Value,
    data: []const u8,
) Thrown![]u8 {
    assert(value_module.is_object(holder));
    const operation = operation_of(rt, holder);
    const allocator = runtime_state.system_allocator(rt);
    var dictionary = dictionary_bytes(rt, holder);
    defer dictionary.deinit(allocator);
    const max_output: usize = @intFromFloat(@min(
        field_number(rt, holder, "maxOutputLength"),
        0x7fff_ffff,
    ));
    const level: i32 = @intFromFloat(field_number(rt, holder, "level"));
    const window_bits: u32 = @intFromFloat(field_number(rt, holder, "windowBits"));
    const strategy: u32 = @intFromFloat(field_number(rt, holder, "strategy"));
    const deflate_options = core.DeflateOptions{
        .level = level,
        .window_bits = window_bits,
        .strategy = strategy,
        .dictionary = dictionary.items,
    };
    const kind = operation.kind;
    if (data.len == 0 and !is_compression(kind)) {
        const made = try operation_error(rt, kind, error.UnexpectedEnd);
        return runtime_state.throw_value(rt, made);
    }
    const result = run_operation_bytes(
        allocator,
        kind,
        data,
        deflate_options,
        dictionary.items,
        max_output,
        field_bool(rt, holder, "rejectGarbageAfterEnd"),
    ) catch |failure| {
        if (failure == error.OutOfMemory) {
            out_of_memory(rt);
        }
        const made = try operation_error(rt, kind, failure);
        return runtime_state.throw_value(rt, made);
    };
    if (result.len > max_output and is_compression(kind)) {
        allocator.free(result);
        const made = try operation_error(rt, kind, error.OutputTooLarge);
        return runtime_state.throw_value(rt, made);
    }
    assert(result.len <= 0x7fff_ffff);
    return result;
}

//
// Runs one operation over bytes with the cores, giving the core error
// for a failure. Split from run_operation so the error mapping stays in
// one place.
//
pub fn run_operation_bytes(
    allocator: std.mem.Allocator,
    kind: []const u8,
    data: []const u8,
    deflate_options: core.DeflateOptions,
    dictionary: []const u8,
    max_output: usize,
    reject_garbage: bool,
) ![]u8 {
    assert(kind.len > 0);
    if (std.mem.eql(u8, kind, "deflate")) {
        return core.deflate(allocator, data, .zlib, deflate_options);
    }
    if (std.mem.eql(u8, kind, "gzip")) {
        return core.deflate(allocator, data, .gzip, deflate_options);
    }
    if (std.mem.eql(u8, kind, "deflateRaw")) {
        return core.deflate(allocator, data, .raw, deflate_options);
    }
    if (std.mem.eql(u8, kind, "inflate")) {
        return core.inflate_trailing(allocator, data, .zlib, dictionary, max_output, reject_garbage);
    }
    if (std.mem.eql(u8, kind, "gunzip")) {
        return core.inflate_trailing(allocator, data, .gzip, dictionary, max_output, reject_garbage);
    }
    if (std.mem.eql(u8, kind, "inflateRaw")) {
        return core.inflate_trailing(allocator, data, .raw, dictionary, max_output, reject_garbage);
    }
    if (std.mem.eql(u8, kind, "unzip")) {
        return core.unzip_trailing(allocator, data, dictionary, max_output, reject_garbage);
    }
    if (std.mem.eql(u8, kind, "brotliCompress")) {
        return brotli.compress_stored(allocator, data);
    }
    if (std.mem.eql(u8, kind, "brotliDecompress")) {
        return brotli.decompress(allocator, data, max_output);
    }
    if (std.mem.eql(u8, kind, "zstdCompress")) {
        return core.zstd_compress(allocator, data);
    }
    assert(std.mem.eql(u8, kind, "zstdDecompress"));
    return core.zstd_decompress(allocator, data, max_output);
}

//
// Makes a holder record for an operation with its options read and
// validated.
//
pub fn make_holder(
    rt: *Runtime,
    state: Value,
    kind: []const u8,
    options: Value,
) Thrown!Value {
    assert(kind.len > 0);
    const holder = make_record(rt);
    set_field(rt, holder, "state", state);
    set_field(rt, holder, "kind", text(rt, kind));
    try read_options(rt, state, holder, options, kind);
    set_field(rt, holder, "chunks", node_shared.make_array(rt));
    set_field_number(rt, holder, "bytesWritten", 0);
    assert(field_is_text(rt, holder, "kind", kind));
    return holder;
}

//
// Makes a Transform stream instance of an operation's class: the stream
// gathers its input, gives the whole output when it ends, and holds
// node's own properties for the operation.
//
pub fn make_stream(
    rt: *Runtime,
    state: Value,
    holder: Value,
) Thrown!Value {
    assert(value_module.is_object(holder));
    const operation = operation_of(rt, holder);
    const stream_options = object.create_plain_object(rt);
    const transform = make_closure(rt, stream_transform_body, "", 3, holder);
    try set_property(rt, stream_options, "transform", transform);
    const flush = make_closure(rt, stream_flush_body, "", 1, holder);
    try set_property(rt, stream_options, "flush", flush);
    const high_water = value_module.from_number(field_number(rt, holder, "chunkSize"));
    try set_property(rt, stream_options, "highWaterMark", high_water);
    const transform_class = try node_shared.state_get(rt, state, "Transform");
    const stream = try function.construct(rt, transform_class, &.{stream_options}, transform_class);
    const constructor = try node_shared.state_get(rt, state, operation.class_name);
    const prototype = try property(rt, constructor, "prototype");
    _ = object.set_prototype_of(rt, stream, prototype) catch {
        _ = promise.take_exception(rt);
    };
    node_shared.define_data(
        rt,
        stream,
        "bytesWritten",
        value_module.from_number(0),
        attribute.default_data,
    );
    node_shared.define_data(rt, stream, "_handle", null_value, attribute.default_data);
    const chunk_size = value_module.from_number(field_number(rt, holder, "chunkSize"));
    node_shared.define_data(rt, stream, "_chunkSize", chunk_size, attribute.default_data);
    const flush_flag = value_module.from_number(field_number(rt, holder, "flush"));
    node_shared.define_data(rt, stream, "_defaultFlushFlag", flush_flag, attribute.default_data);
    const finish_flag = value_module.from_number(field_number(rt, holder, "finishFlush"));
    node_shared.define_data(rt, stream, "_finishFlushFlag", finish_flag, attribute.default_data);
    node_shared.define_data(
        rt,
        stream,
        "_defaultFullFlushFlag",
        value_module.from_number(3),
        attribute.default_data,
    );
    const info_value = field_bool(rt, holder, "info");
    var info_held = false_value;
    if (info_value) {
        info_held = true_value;
    }
    node_shared.define_data(rt, stream, "_info", info_held, attribute.default_data);
    const max_output = value_module.from_number(field_number(rt, holder, "maxOutputLength"));
    node_shared.define_data(rt, stream, "_maxOutputLength", max_output, attribute.default_data);
    const level = value_module.from_number(field_number(rt, holder, "level"));
    node_shared.define_data(rt, stream, "_level", level, attribute.default_data);
    const strategy = value_module.from_number(field_number(rt, holder, "strategy"));
    node_shared.define_data(rt, stream, "_strategy", strategy, attribute.default_data);
    const mode = value_module.from_number(@floatFromInt(operation.mode));
    node_shared.define_data(rt, stream, "_mode", mode, attribute.default_data);
    const holders = try node_shared.state_get(rt, state, "holders");
    _ = try node_shared.call_weak_map(rt, holders, "set", &.{ stream, holder });
    set_field(rt, holder, "stream", stream);
    assert(value_module.is_object(stream));
    return stream;
}

//
// Returns the holder of a stream instance, or throws node's
// ERR_INVALID_THIS when `this` is not one of the operation's streams.
//
pub fn holder_of_stream(
    rt: *Runtime,
    state: Value,
    this: Value,
    class_name: []const u8,
) Thrown!Value {
    assert(class_name.len > 0);
    const holders = try node_shared.state_get(rt, state, "holders");
    const holder = try node_shared.call_weak_map(rt, holders, "get", &.{this});
    if (!value_module.is_object(holder)) {
        return node_shared.throw_invalid_this(rt, state, class_name);
    }
    assert(value_module.is_object(holder));
    return holder;
}

//
// A zlib stream's transform: gathers the chunk and calls the write
// callback. The output comes when the stream ends.
//
pub fn stream_transform_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = held_of(call);
    const state = field(rt, holder, "state");
    const callback = argument(call, 2);
    var data = read_data_argument(rt, state, argument(call, 0)) catch {
        const thrown = promise.take_exception(rt);
        if (is_function(callback)) {
            _ = try call_value(rt, callback, call.this, &.{thrown});
        }
        return undefined_value;
    };
    defer data.deinit(runtime_state.system_allocator(rt));
    const chunks = field(rt, holder, "chunks");
    const held = try buffer_from_bytes(rt, state, data.items);
    _ = try node_shared.array_push(rt, chunks, held);
    const written = field_number(rt, holder, "bytesWritten") +
        @as(f64, @floatFromInt(data.items.len));
    set_field_number(rt, holder, "bytesWritten", written);
    try set_property(rt, call.this, "bytesWritten", value_module.from_number(written));
    if (is_function(callback)) {
        _ = try call_value(rt, callback, call.this, &.{});
    }
    assert(value_module.is_object(state));
    return undefined_value;
}

//
// A zlib stream's flush: queues the operation over the gathered input on
// the immediate queue, so its output or error comes in a later turn, as
// node's does when its thread pool work calls back.
//
pub fn stream_flush_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = held_of(call);
    const state = field(rt, holder, "state");
    const task = make_record(rt);
    set_field(rt, task, "holder", holder);
    set_field(rt, task, "stream", call.this);
    set_field(rt, task, "callback", argument(call, 0));
    try queue_callback(rt, state, make_closure(rt, stream_flush_run, "", 0, task), &.{});
    return undefined_value;
}

//
// The queued flush: runs the operation over the gathered input, pushes
// the output and calls the flush callback, or gives it the error the
// operation met.
//
pub fn stream_flush_run(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    const holder = field(rt, task, "holder");
    const stream = field(rt, task, "stream");
    const state = field(rt, holder, "state");
    const callback = field(rt, task, "callback");
    const data = try joined_chunks(rt, holder);
    defer runtime_state.system_allocator(rt).free(data);
    const result = run_operation(rt, holder, data) catch {
        const thrown = promise.take_exception(rt);
        if (is_function(callback)) {
            _ = try call_value(rt, callback, stream, &.{thrown});
        }
        return undefined_value;
    };
    defer runtime_state.system_allocator(rt).free(result);
    if (result.len > 0) {
        const held = try buffer_from_bytes(rt, state, result);
        _ = try call_method(rt, stream, "push", &.{held});
    }
    if (is_function(callback)) {
        _ = try call_value(rt, callback, stream, &.{});
    }
    assert(value_module.is_object(state));
    return undefined_value;
}

//
// Returns the bytes of every chunk a holder gathered, joined, in a
// slice the caller frees.
//
pub fn joined_chunks(rt: *Runtime, holder: Value) Thrown![]u8 {
    assert(value_module.is_object(holder));
    const chunks = field(rt, holder, "chunks");
    const count = try node_shared.array_length(rt, chunks);
    var joined: std.ArrayList(u8) = .empty;
    errdefer joined.deinit(runtime_state.system_allocator(rt));
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const chunk = try node_shared.array_at(rt, chunks, index);
        var bytes = copy_view_bytes(rt, chunk).?;
        defer bytes.deinit(runtime_state.system_allocator(rt));
        joined.appendSlice(runtime_state.system_allocator(rt), bytes.items) catch {
            out_of_memory(rt);
        };
    }
    const made = joined.toOwnedSlice(runtime_state.system_allocator(rt)) catch {
        out_of_memory(rt);
    };
    assert(made.len <= 0x7fff_ffff);
    return made;
}

//
// The constructor of an operation's stream class. Called without new it
// gives the same instance, as node's does.
//
pub fn stream_constructor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = held_of(call);
    const kind = try text_of_field(rt, holder, "kind");
    const made_holder = try make_holder(rt, state, kind, argument(call, 0));
    const made = try make_stream(rt, state, made_holder);
    assert(value_module.is_object(made));
    return made;
}

//
// Returns the text a record field holds, as bytes the caller does not
// free: the field holds one of the module's own words, and the match
// against the operation table gives the constant.
//
pub fn text_of_field(rt: *Runtime, record: Value, name: []const u8) Thrown![]const u8 {
    assert(name.len > 0);
    for (operations) |operation| {
        if (field_is_text(rt, record, name, operation.kind)) {
            return operation.kind;
        }
    }
    unreachable;
}

//
// A create<Operation> factory: a new stream of the operation's class.
//
pub fn factory_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = held_of(call);
    const kind = try text_of_field(rt, holder, "kind");
    // createDeflate(o) and the other zlib factories are `new Deflate(o)`, through the classes
    // node-zlib-stream.zig translates from node's lib/zlib.js.
    for (operations) |operation| {
        if (std.mem.eql(u8, operation.kind, kind) and operation.mode <= 7) {
            const class = try node_shared.state_get(rt, state, operation.class_name);
            return function.construct(rt, class, &.{argument(call, 0)}, class);
        }
    }
    const made_holder = try make_holder(rt, state, kind, argument(call, 0));
    const made = try make_stream(rt, state, made_holder);
    assert(value_module.is_object(made));
    return made;
}

//
// stream.flush([kind], [callback]): the output comes at the end of the
// stream in jsn, so a flush validates its kind and calls back on the
// immediate queue, as node's does when there is nothing to write.
//
pub fn stream_flush_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    _ = try holder_of_stream(rt, state, call.this, "Zlib");
    var kind_value = argument(call, 0);
    var callback = argument(call, 1);
    if (is_function(kind_value)) {
        callback = kind_value;
        kind_value = undefined_value;
    }
    if (kind_value != undefined_value) {
        if (!value_module.is_number(kind_value)) {
            return throw_invalid_arg_type(rt, state, "kind", text(rt, "number"), kind_value);
        }
        const kind = value_module.to_number_unchecked(kind_value);
        if (kind < 0 or kind > 5) {
            return throw_out_of_range(rt, state, "kind", ">= 0 and <= 5", kind_value);
        }
    }
    if (is_function(callback)) {
        try queue_callback(rt, state, callback, &.{});
    }
    assert(value_module.is_object(state));
    return undefined_value;
}

//
// stream.params(level, strategy, callback): sets the level and strategy
// the operation runs with and calls back, as node's does. Only the
// deflate family has params in node; the others give the same method
// through the shared prototype in jsn and accept the call.
//
pub fn stream_params_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of_stream(rt, state, call.this, "Zlib");
    const level = argument(call, 0);
    const strategy = argument(call, 1);
    const callback = argument(call, 2);
    if (!value_module.is_number(level)) {
        return throw_invalid_arg_type(rt, state, "level", text(rt, "number"), level);
    }
    const level_number = @trunc(value_module.to_number_unchecked(level));
    if (level_number < -1 or level_number > 9) {
        return throw_out_of_range(rt, state, "level", ">= -1 and <= 9", level);
    }
    if (!value_module.is_number(strategy)) {
        return throw_invalid_arg_type(rt, state, "strategy", text(rt, "number"), strategy);
    }
    const strategy_number = @trunc(value_module.to_number_unchecked(strategy));
    if (strategy_number < 0 or strategy_number > 4) {
        return throw_out_of_range(rt, state, "strategy", ">= 0 and <= 4", strategy);
    }
    set_field_number(rt, holder, "level", level_number);
    set_field_number(rt, holder, "strategy", strategy_number);
    try set_property(rt, call.this, "_level", value_module.from_number(level_number));
    try set_property(rt, call.this, "_strategy", value_module.from_number(strategy_number));
    if (is_function(callback)) {
        try queue_callback(rt, state, callback, &.{});
    }
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// stream.reset(): drops the gathered input, as node's resets the
// engine.
//
pub fn stream_reset_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try holder_of_stream(rt, state, call.this, "Zlib");
    set_field(rt, holder, "chunks", node_shared.make_array(rt));
    set_field_number(rt, holder, "bytesWritten", 0);
    try set_property(rt, call.this, "bytesWritten", value_module.from_number(0));
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// stream.close([callback]): calls back on the immediate queue, as
// node's does once the engine is closed.
//
pub fn stream_close_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    _ = try holder_of_stream(rt, state, call.this, "Zlib");
    const callback = argument(call, 0);
    if (is_function(callback)) {
        try queue_callback(rt, state, callback, &.{});
    }
    assert(value_module.is_object(state));
    return undefined_value;
}

//
// Queues a call of `callback` with `arguments` on the immediate queue,
// through setImmediate read from the global object.
//
pub fn queue_callback(
    rt: *Runtime,
    state: Value,
    callback: Value,
    arguments: []const Value,
) Thrown!void {
    assert(value_module.is_object(state));
    assert(is_function(callback));
    const task = make_record(rt);
    set_field(rt, task, "state", state);
    set_field(rt, task, "callback", callback);
    const args = node_shared.make_array(rt);
    for (arguments) |arg| {
        _ = try node_shared.array_push(rt, args, arg);
    }
    set_field(rt, task, "args", args);
    const run = make_closure(rt, run_callback_body, "", 0, task);
    const set_immediate = try node_shared.read_global(rt, "setImmediate");
    _ = try call_value(rt, set_immediate, undefined_value, &.{run});
}

//
// Runs a queued callback with its held arguments.
//
pub fn run_callback_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    const callback = field(rt, task, "callback");
    const args = field(rt, task, "args");
    const count = try node_shared.array_length(rt, args);
    var held: [4]Value = undefined;
    var index: u64 = 0;
    while (index < count and index < held.len) : (index += 1) {
        held[index] = try node_shared.array_at(rt, args, index);
    }
    assert(count <= held.len);
    _ = try call_value(rt, callback, undefined_value, held[0..@intCast(count)]);
    assert(is_function(callback));
    return undefined_value;
}

//
// A synchronous operation function, such as gzipSync(buffer, options):
// runs the operation and gives the Buffer, or the { buffer, engine }
// object when the info option is set.
//
pub fn sync_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const held = held_of(call);
    const kind = try text_of_field(rt, held, "kind");
    // deflateSync and the other zlib modes are createConvenienceMethod's syncBufferWrapper,
    // translated in node-zlib-stream.zig.
    for (operations) |operation| {
        if (std.mem.eql(u8, operation.kind, kind) and operation.mode <= 7) {
            return zlib_stream.sync_buffer_wrapper(rt, state, @intCast(operation.mode), argument(call, 0), argument(call, 1));
        }
    }
    var data = try read_data_argument(rt, state, argument(call, 0));
    defer data.deinit(runtime_state.system_allocator(rt));
    const holder = try make_holder(rt, state, kind, argument(call, 1));
    const result = try run_operation(rt, holder, data.items);
    defer runtime_state.system_allocator(rt).free(result);
    const made = try buffer_from_bytes(rt, state, result);
    if (!field_bool(rt, holder, "info")) {
        return made;
    }
    const engine = try make_stream(rt, state, holder);
    const info = object.create_plain_object(rt);
    node_shared.define_data(rt, info, "buffer", made, attribute.default_data);
    node_shared.define_data(rt, info, "engine", engine, attribute.default_data);
    assert(value_module.is_object(info));
    return info;
}

//
// A callback operation function, such as gzip(buffer, options,
// callback): validates the arguments, then runs the operation on the
// immediate queue and calls back with the error or the Buffer, and the
// engine when the info option is set.
//
pub fn callback_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const held = held_of(call);
    const kind = try text_of_field(rt, held, "kind");
    // deflate and the other zlib modes are createConvenienceMethod's asyncBufferWrapper,
    // translated in node-zlib-stream.zig.
    for (operations) |operation| {
        if (std.mem.eql(u8, operation.kind, kind) and operation.mode <= 7) {
            return zlib_stream.async_buffer_wrapper(rt, state, @intCast(operation.mode), argument(call, 0), argument(call, 1), argument(call, 2));
        }
    }
    var options = argument(call, 1);
    var callback = argument(call, 2);
    if (is_function(options)) {
        callback = options;
        options = undefined_value;
    }
    if (!is_function(callback)) {
        return throw_invalid_arg_type(rt, state, "callback", text(rt, "function"), callback);
    }
    const holder = try make_holder(rt, state, kind, options);
    const data = read_data_argument(rt, state, argument(call, 0)) catch {
        const thrown = promise.take_exception(rt);
        try queue_callback(rt, state, callback, &.{thrown});
        return undefined_value;
    };
    var held_data = data;
    defer held_data.deinit(runtime_state.system_allocator(rt));
    set_field(rt, holder, "data", try buffer_from_bytes(rt, state, held_data.items));
    set_field(rt, holder, "callback", callback);
    const run = make_closure(rt, run_callback_operation_body, "", 0, holder);
    const set_immediate = try node_shared.read_global(rt, "setImmediate");
    _ = try call_value(rt, set_immediate, undefined_value, &.{run});
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// Runs a queued callback operation and calls its callback.
//
pub fn run_callback_operation_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = held_of(call);
    const state = field(rt, holder, "state");
    const callback = field(rt, holder, "callback");
    var data = copy_view_bytes(rt, field(rt, holder, "data")).?;
    defer data.deinit(runtime_state.system_allocator(rt));
    const result = run_operation(rt, holder, data.items) catch {
        const thrown = promise.take_exception(rt);
        _ = try call_value(rt, callback, undefined_value, &.{thrown});
        return undefined_value;
    };
    defer runtime_state.system_allocator(rt).free(result);
    const made = try buffer_from_bytes(rt, state, result);
    if (field_bool(rt, holder, "info")) {
        const engine = try make_stream(rt, state, holder);
        _ = try call_value(rt, callback, undefined_value, &.{ null_value, made, engine });
        return undefined_value;
    }
    _ = try call_value(rt, callback, undefined_value, &.{ null_value, made });
    assert(is_function(callback));
    return undefined_value;
}

//
// zlib.crc32(data, value) and zlib.crc32c(data, value): the checksum of
// the data continued from value, which defaults to zero.
//
pub fn crc_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const held = held_of(call);
    var data = try read_crc_data(rt, state, argument(call, 0));
    defer data.deinit(runtime_state.system_allocator(rt));
    var initial: u32 = 0;
    const given = argument(call, 1);
    if (given != undefined_value) {
        if (!value_module.is_number(given)) {
            return throw_invalid_arg_type(rt, state, "value", text(rt, "number"), given);
        }
        const number = value_module.to_number_unchecked(given);
        if (std.math.isNan(number) or number < 0 or number > 4294967295) {
            return throw_out_of_range(
                rt,
                state,
                "value",
                ">= 0 and <= 4294967295",
                given,
            );
        }
        initial = @intFromFloat(@trunc(number));
    }
    var made: u32 = undefined;
    if (field_is_text(rt, held, "kind", "crc32c")) {
        made = core.crc32c(data.items, initial);
    } else {
        made = core.crc32(data.items, initial);
    }
    assert(made <= 4294967295);
    return value_module.from_number(@floatFromInt(made));
}

//
// Returns the bytes of a crc32 data argument: a string as utf8, or a
// view copied, with node's error naming the argument "data".
//
pub fn read_crc_data(
    rt: *Runtime,
    state: Value,
    value: Value,
) Thrown!std.ArrayList(u8) {
    assert(value_module.is_object(state));
    if (value_module.is_string(value)) {
        return text_bytes(rt, value);
    }
    if (copy_view_bytes(rt, value)) |bytes| {
        return bytes;
    }
    const expected = node_shared.make_array(rt);
    array_module.append(rt, expected, text(rt, "string"));
    array_module.append(rt, expected, text(rt, "Buffer"));
    array_module.append(rt, expected, text(rt, "TypedArray"));
    array_module.append(rt, expected, text(rt, "DataView"));
    return throw_invalid_arg_type(rt, state, "data", expected, value);
}

//
// Makes the constants object: a null-prototype object holding every
// constant as a non-writable, enumerable, non-configurable property, as
// node's does.
//
pub fn make_constants(rt: *Runtime) Value {
    const made = object.create_object(rt, null_value);
    for (constants_table) |constant| {
        node_shared.define_data(
            rt,
            made,
            constant.name,
            value_module.from_number(constant.value),
            attribute.enumerable,
        );
    }
    assert(object.get_prototype_of(rt, made) catch unreachable == null_value);
    return made;
}

//
// Makes the codes object: a frozen null-prototype object mapping the
// zlib result codes to their names and back, in node's order.
//
pub fn make_codes(rt: *Runtime) Thrown!Value {
    const made = object.create_object(rt, null_value);
    const entries = [_]struct { name: []const u8, value: i32 }{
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
    for (entries[0..3]) |entry| {
        var digits: [8]u8 = undefined;
        const written = std.fmt.bufPrint(&digits, "{d}", .{entry.value}) catch unreachable;
        node_shared.define_data(rt, made, written, text(rt, entry.name), attribute.enumerable);
    }
    for (entries) |entry| {
        node_shared.define_data(
            rt,
            made,
            entry.name,
            value_module.from_number(@floatFromInt(entry.value)),
            attribute.enumerable,
        );
    }
    for (entries[3..]) |entry| {
        var digits: [8]u8 = undefined;
        const written = std.fmt.bufPrint(&digits, "{d}", .{entry.value}) catch unreachable;
        node_shared.define_data(rt, made, written, text(rt, entry.name), attribute.enumerable);
    }
    const object_global = try node_shared.read_global(rt, "Object");
    _ = try call_method(rt, object_global, "freeze", &.{made});
    assert(value_module.is_object(made));
    return made;
}

//
// Makes the stream classes over Transform, with the shared flush,
// params, reset and close methods on a common prototype between them
// and Transform, as node's ZlibBase and Zlib prototypes sit there. The
// classes are kept in the state under their names.
//
pub fn create_stream_classes(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    const transform_class = try node_shared.state_get(rt, state, "Transform");
    const transform_prototype = try property(rt, transform_class, "prototype");
    const base_prototype = object.create_object(rt, transform_prototype);
    _ = node_shared.define_method_on(
        rt,
        base_prototype,
        "flush",
        stream_flush_method,
        2,
        state,
        false,
    );
    _ = node_shared.define_method_on(
        rt,
        base_prototype,
        "params",
        stream_params_method,
        3,
        state,
        false,
    );
    _ = node_shared.define_method_on(
        rt,
        base_prototype,
        "reset",
        stream_reset_method,
        0,
        state,
        false,
    );
    _ = node_shared.define_method_on(
        rt,
        base_prototype,
        "close",
        stream_close_method,
        1,
        state,
        false,
    );
    for (operations) |operation| {
        const prototype = object.create_object(rt, base_prototype);
        const holder = make_record(rt);
        set_field(rt, holder, "state", state);
        set_field(rt, holder, "kind", text(rt, operation.kind));
        const constructor = node_shared.create_class(
            rt,
            stream_constructor_body,
            operation.class_name,
            1,
            prototype,
            transform_class,
            holder,
        );
        node_shared.state_set(rt, state, operation.class_name, constructor);
    }
    assert(value_module.is_object(base_prototype));
}

//
// Defines a module function on the module object, holding `held` in its
// first slot, with node's name and length for it.
//
pub fn define_module_function(
    rt: *Runtime,
    made: Value,
    name: []const u8,
    comptime body: define.NativeBody,
    function_name: []const u8,
    length: u32,
    held: Value,
) Value {
    assert(name.len > 0);
    const function_value = make_closure(rt, body, function_name, length, held);
    node_shared.define_data(rt, made, name, function_value, attribute.default_data);
    assert(is_function(function_value));
    return function_value;
}

//
// Returns a holder record naming `kind`, for a module function's first
// slot.
//
pub fn kind_holder(rt: *Runtime, state: Value, kind: []const u8) Value {
    assert(kind.len > 0);
    const holder = make_record(rt);
    set_field(rt, holder, "state", state);
    set_field(rt, holder, "kind", text(rt, kind));
    assert(field_is_text(rt, holder, "kind", kind));
    return holder;
}

//
// Evaluates node:zlib: the module object holding every function, class
// and object in node's order, as the default export with each property
// a named export. The dependencies are node:internal/errors,
// node:buffer, node:stream, node:fs and node:internal/globals/process,
// in that order.
//
pub fn evaluate_zlib(rt: *Runtime, index: u64) Thrown!void {
    const state = node_shared.make_state(rt);
    const error_names = [_][]const u8{
        "ERR_INVALID_ARG_TYPE", "ERR_OUT_OF_RANGE", "ERR_INVALID_ARG_VALUE",
        "ERR_INVALID_THIS", "ERR_ILLEGAL_CONSTRUCTOR", "ERR_MISSING_ARGS",
        "ERR_BUFFER_TOO_LARGE", "ERR_TRAILING_JUNK_AFTER_STREAM_END",
        "genericNodeError", "validateBoolean", "validateFunction",
    };
    for (error_names) |name| {
        const constructor = try node_modules.dependency_export(rt, index, 0, name);
        node_shared.state_set(rt, state, name, constructor);
    }
    const buffer = try node_modules.dependency_export(rt, index, 1, "Buffer");
    node_shared.state_set(rt, state, "Buffer", buffer);
    const buffer_concat = try property(rt, buffer, "concat");
    node_shared.state_set(rt, state, "bufferConcat", buffer_concat);
    const transform = try node_modules.dependency_export(rt, index, 2, "Transform");
    node_shared.state_set(rt, state, "Transform", transform);
    const readable = try node_modules.dependency_export(rt, index, 2, "Readable");
    node_shared.state_set(rt, state, "Readable", readable);
    node_shared.state_set(rt, state, "finished", try node_modules.dependency_export(rt, index, 2, "finished"));
    node_shared.state_set(rt, state, "utilTypes", try node_modules.dependency_export(rt, index, 5, "default"));
    const fs_names = [_][]const u8{
        "readFileSync", "writeFileSync", "statSync", "existsSync",
    };
    for (fs_names) |name| {
        const held = try node_modules.dependency_export(rt, index, 3, name);
        node_shared.state_set(rt, state, name, held);
    }
    const process = try node_modules.dependency_export(rt, index, 4, "default");
    node_shared.state_set(rt, state, "process", process);
    node_shared.state_set(rt, state, "holders", try node_shared.make_weak_map(rt));
    node_shared.state_set(rt, state, "zipHolders", try node_shared.make_weak_map(rt));
    set_field_number(rt, state, "maxZipContentSize", 268435456);
    try create_stream_classes(rt, state);
    try zlib_stream.create_zlib_stream_classes(rt, state);
    node_shared.state_set(rt, state, "syncScratchBuffer", undefined_value);
    try create_zip_classes(rt, state);

    const made = object.create_plain_object(rt);
    _ = define_module_function(
        rt,
        made,
        "crc32",
        crc_body,
        "crc32",
        1,
        kind_holder(rt, state, "crc32"),
    );
    _ = define_module_function(
        rt,
        made,
        "crc32c",
        crc_body,
        "crc32c",
        1,
        kind_holder(rt, state, "crc32c"),
    );
    const class_order = [_][]const u8{
        "Deflate", "Inflate", "Gzip", "Gunzip", "DeflateRaw", "InflateRaw",
        "Unzip", "BrotliCompress", "BrotliDecompress", "ZstdCompress",
        "ZstdDecompress",
    };
    for (class_order) |name| {
        const class = try node_shared.state_get(rt, state, name);
        node_shared.define_data(rt, made, name, class, attribute.default_data);
    }
    const function_order = [_][]const u8{
        "deflate", "gzip", "deflateRaw", "unzip", "inflate", "gunzip",
        "inflateRaw", "brotliCompress", "brotliDecompress", "zstdCompress",
        "zstdDecompress",
    };
    for (function_order) |kind| {
        _ = define_module_function(
            rt,
            made,
            kind,
            callback_body,
            "asyncBufferWrapper",
            3,
            kind_holder(rt, state, kind),
        );
        var sync_name: [40]u8 = undefined;
        const written = std.fmt.bufPrint(&sync_name, "{s}Sync", .{kind}) catch unreachable;
        _ = define_module_function(
            rt,
            made,
            written,
            sync_body,
            "syncBufferWrapper",
            2,
            kind_holder(rt, state, kind),
        );
    }
    const factory_order = [_]Operation{
        operations[0], operations[1], operations[4], operations[5],
        operations[2], operations[3], operations[6], operations[8],
        operations[7], operations[9], operations[10],
    };
    for (factory_order) |operation| {
        _ = define_module_function(
            rt,
            made,
            operation.factory_name,
            factory_body,
            operation.factory_name,
            1,
            kind_holder(rt, state, operation.kind),
        );
    }
    const constants = make_constants(rt);
    node_shared.define_data(rt, made, "constants", constants, attribute.default_data);
    const codes = try make_codes(rt);
    node_shared.define_data(rt, made, "codes", codes, attribute.enumerable);
    const zip_names = [_][]const u8{ "ZipEntry", "ZipFile", "ZipBuffer" };
    for (zip_names) |name| {
        const class = try node_shared.state_get(rt, state, name);
        node_shared.define_data(rt, made, name, class, attribute.default_data);
    }
    _ = define_module_function(
        rt,
        made,
        "createZipArchive",
        create_zip_archive_body,
        "",
        0,
        state,
    );
    _ = define_module_function(
        rt,
        made,
        "createZipArchiveSync",
        create_zip_archive_sync_body,
        "",
        0,
        state,
    );
    _ = define_module_function(rt, made, "zipFiles", zip_files_body, "", 0, state);
    _ = define_module_function(
        rt,
        made,
        "getMaxZipContentSize",
        get_max_zip_content_size_body,
        "",
        0,
        state,
    );
    _ = define_module_function(
        rt,
        made,
        "setMaxZipContentSize",
        set_max_zip_content_size_body,
        "",
        0,
        state,
    );

    try node_modules.set_export(rt, index, "default", made);
    for (export_names) |name| {
        const held = try property(rt, made, name);
        try node_modules.set_export(rt, index, name, held);
    }
    assert(value_module.is_object(made));
}

//
// The ZIP archive classes: ZipEntry, ZipBuffer and ZipFile, with
// createZipArchive, zipFiles and the content size limit. An entry
// holder keeps the name, comment, method, sizes, dates and mode node
// gives, the decompressed content when it is known and the raw
// compressed bytes. A buffer or file holder keeps its entries in a
// JavaScript Map from name to entry, in archive order, as node's
// Map-like classes do.
//

// The largest content a zip entry gives by default: 256 MiB.
pub const default_max_zip_content_size: f64 = 268435456;

//
// Emits node's ExperimentalWarning for the ZIP archive API, once, as
// node emits it on first use of the API.
//
pub fn emit_zip_warning(rt: *Runtime, state: Value) void {
    assert(value_module.is_object(state));
    if (field_bool(rt, state, "zipWarningEmitted")) {
        return;
    }
    set_field_bool(rt, state, "zipWarningEmitted", true);
    const process = node_shared.state_get(rt, state, "process") catch return;
    _ = call_method(rt, process, "emitWarning", &.{
        text(
            rt,
            "The zlib ZIP archive API is an experimental feature and " ++
                "might change at any time",
        ),
        text(rt, "ExperimentalWarning"),
    }) catch {
        _ = promise.take_exception(rt);
    };
}

//
// Makes an error with node's zip code and message.
//
pub fn make_zip_error(rt: *Runtime, code: []const u8, message: []const u8) Thrown!Value {
    assert(code.len > 0);
    assert(message.len > 0);
    const made = try node_crypto.make_coded_error(rt, "Error", code, message);
    assert(value_module.is_object(made));
    return made;
}

//
// Throws an error with node's zip code and message.
//
pub fn throw_zip_error(rt: *Runtime, code: []const u8, message: []const u8) Thrown {
    assert(code.len > 0);
    const made = try make_zip_error(rt, code, message);
    return runtime_state.throw_value(rt, made);
}

//
// Returns the current time in milliseconds, for an entry's default
// modified date.
//
pub fn now_milliseconds(rt: *Runtime) f64 {
    const date_global = node_shared.read_global(rt, "Date") catch unreachable;
    const made = call_method(rt, date_global, "now", &.{}) catch unreachable;
    assert(value_module.is_number(made));
    return value_module.to_number_unchecked(made);
}

//
// Makes a Date value for a time in milliseconds.
//
pub fn date_from_milliseconds(rt: *Runtime, milliseconds: f64) Thrown!Value {
    assert(!std.math.isNan(milliseconds) or milliseconds != milliseconds);
    const date_global = try node_shared.read_global(rt, "Date");
    const made = try function.construct(
        rt,
        date_global,
        &.{value_module.from_number(milliseconds)},
        date_global,
    );
    assert(value_module.is_object(made));
    return made;
}

//
// Reads the options a zip entry creation takes into `holder`: method,
// modified, mode and comment, with node's defaults and errors. The
// data and name are read by the caller.
//
pub fn read_entry_options(
    rt: *Runtime,
    state: Value,
    holder: Value,
    options: Value,
    is_directory: bool,
) Thrown!void {
    assert(value_module.is_object(holder));
    set_field_number(rt, holder, "method", -1);
    set_field_number(rt, holder, "modified", now_milliseconds(rt));
    var default_mode: f64 = 420;
    if (is_directory) {
        default_mode = 493;
    }
    set_field_number(rt, holder, "mode", default_mode);
    set_field(rt, holder, "comment", text(rt, ""));
    if (!value_module.is_object(options)) {
        return;
    }
    const method = try property(rt, options, "method");
    if (method != undefined_value) {
        if (value_module.is_string(method) and string.equals_latin1(rt, method, "store")) {
            set_field_number(rt, holder, "method", 0);
        } else if (value_module.is_string(method) and
            string.equals_latin1(rt, method, "deflate"))
        {
            set_field_number(rt, holder, "method", 8);
        } else if (value_module.is_string(method) and
            string.equals_latin1(rt, method, "zstd"))
        {
            set_field_number(rt, holder, "method", 93);
        } else {
            return node_crypto.throw_invalid_arg_value_one_of(
                rt,
                "options.method",
                "'deflate', 'store', or 'zstd'",
                method,
            );
        }
    }
    const modified = try property(rt, options, "modified");
    if (modified != undefined_value and modified != null_value) {
        const date_global = try node_shared.read_global(rt, "Date");
        const operators = @import("../operators.zig");
        const is_date = try operators.instance_of(rt, modified, date_global);
        if (!is_date) {
            return throw_invalid_arg_type(
                rt,
                state,
                "options.modified",
                text(rt, "Date"),
                modified,
            );
        }
        const time = try call_method(rt, modified, "getTime", &.{});
        set_field_number(rt, holder, "modified", value_module.to_number_unchecked(time));
    }
    const mode = try property(rt, options, "mode");
    if (mode != undefined_value) {
        if (!value_module.is_number(mode)) {
            return throw_invalid_arg_type(rt, state, "options.mode", text(rt, "number"), mode);
        }
        const number = value_module.to_number_unchecked(mode);
        if (std.math.isNan(number) or number < 0 or number > 4294967295) {
            return throw_out_of_range(
                rt,
                state,
                "options.mode",
                ">= 0 and <= 4294967295",
                mode,
            );
        }
        const masked = @as(u64, @intFromFloat(@trunc(number))) & 0o7777;
        set_field_number(rt, holder, "mode", @floatFromInt(masked));
    }
    const comment = try property(rt, options, "comment");
    if (comment != undefined_value) {
        if (!value_module.is_string(comment)) {
            return throw_invalid_arg_type(
                rt,
                state,
                "options.comment",
                text(rt, "string"),
                comment,
            );
        }
        set_field(rt, holder, "comment", comment);
    }
    assert(field_number(rt, holder, "mode") >= 0);
}

//
// Validates an entry name argument and returns it.
//
pub fn read_entry_name(
    rt: *Runtime,
    state: Value,
    value: Value,
    argument_name: []const u8,
) Thrown!Value {
    assert(argument_name.len > 0);
    if (!value_module.is_string(value)) {
        return throw_invalid_arg_type(rt, state, argument_name, text(rt, "string"), value);
    }
    if (string.length_of(value) == 0) {
        const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_VALUE");
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, "The argument '");
        errors.append_text(rt, &message, argument_name);
        errors.append_text(rt, &message, "' must not be empty. Received ''");
        const words = string.string_from_wtf8(rt, message.items);
        return node_shared.throw_node_error(rt, constructor, &.{words});
    }
    assert(string.length_of(value) > 0);
    return value;
}

//
// Returns whether a name ends with a slash, marking a directory entry.
//
pub fn name_is_directory(rt: *Runtime, name: Value) bool {
    assert(value_module.is_string(name));
    var bytes = text_bytes(rt, name);
    defer bytes.deinit(runtime_state.system_allocator(rt));
    if (bytes.items.len == 0) {
        return false;
    }
    return bytes.items[bytes.items.len - 1] == '/';
}

//
// Finishes an entry holder from its content bytes: chooses the method
// when none was given (deflate when it shrinks the data, store
// otherwise, as node chooses), compresses the raw bytes and records
// the sizes and checksum.
//
pub fn finish_entry(
    rt: *Runtime,
    state: Value,
    holder: Value,
    content: []const u8,
) Thrown!void {
    assert(value_module.is_object(holder));
    const allocator = runtime_state.system_allocator(rt);
    set_field(rt, holder, "content", try buffer_from_bytes(rt, state, content));
    set_field_number(rt, holder, "size", @floatFromInt(content.len));
    set_field_number(rt, holder, "crc32", @floatFromInt(core.crc32(content, 0)));
    var method = field_number(rt, holder, "method");
    const is_directory = field_bool(rt, holder, "isDirectory");
    const is_symlink = field_bool(rt, holder, "isSymlink");
    if (is_directory or is_symlink) {
        method = 0;
    }
    var raw: []u8 = undefined;
    if (method == 8) {
        raw = core.deflate(allocator, content, .raw, .{}) catch out_of_memory(rt);
    } else if (method == 93) {
        raw = core.zstd_compress(allocator, content) catch out_of_memory(rt);
    } else if (method == 0) {
        raw = allocator.dupe(u8, content) catch out_of_memory(rt);
    } else {
        const deflated = core.deflate(allocator, content, .raw, .{}) catch out_of_memory(rt);
        if (deflated.len < content.len) {
            method = 8;
            raw = deflated;
        } else {
            allocator.free(deflated);
            method = 0;
            raw = allocator.dupe(u8, content) catch out_of_memory(rt);
        }
    }
    defer allocator.free(raw);
    set_field_number(rt, holder, "method", method);
    set_field(rt, holder, "raw", try buffer_from_bytes(rt, state, raw));
    set_field_number(rt, holder, "compressedSize", @floatFromInt(raw.len));
    set_field_number(rt, holder, "flags", 2048);
    assert(field_number(rt, holder, "size") == @as(f64, @floatFromInt(content.len)));
}

//
// Makes a ZipEntry instance from a finished holder.
//
pub fn make_entry_instance(rt: *Runtime, state: Value, holder: Value) Thrown!Value {
    assert(value_module.is_object(holder));
    const class = try node_shared.state_get(rt, state, "ZipEntry");
    const prototype = try property(rt, class, "prototype");
    const instance = object.create_object(rt, prototype);
    const holders = try node_shared.state_get(rt, state, "zipHolders");
    _ = try node_shared.call_weak_map(rt, holders, "set", &.{ instance, holder });
    set_field(rt, holder, "entry", instance);
    assert(value_module.is_object(instance));
    return instance;
}

//
// Returns the holder of a ZipEntry instance, or throws node's
// ERR_INVALID_ARG_TYPE naming the argument when the value is none.
//
pub fn entry_holder_of(
    rt: *Runtime,
    state: Value,
    value: Value,
    argument_name: []const u8,
) Thrown!Value {
    assert(argument_name.len > 0);
    if (value_module.is_object(value)) {
        const holders = try node_shared.state_get(rt, state, "zipHolders");
        const holder = try node_shared.call_weak_map(rt, holders, "get", &.{value});
        if (value_module.is_object(holder) and field_is_text(rt, holder, "zipKind", "entry")) {
            return holder;
        }
    }
    return throw_invalid_arg_type(rt, state, argument_name, text(rt, "ZipEntry"), value);
}

//
// Returns the holder of the ZipEntry `this` is, for its getters and
// methods.
//
pub fn entry_this(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const holder = try entry_holder_of(rt, state, call.this, "this");
    assert(value_module.is_object(holder));
    return holder;
}

//
// Creates an entry holder from a name, content bytes and options, as
// ZipEntry.createSync and the add methods do.
//
pub fn create_entry_holder(
    rt: *Runtime,
    state: Value,
    name_value: Value,
    data_value: Value,
    options: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    emit_zip_warning(rt, state);
    const name = try read_entry_name(rt, state, name_value, "filename");
    if (!value_module.is_object(data_value) or !node_crypto.holds_view_bytes(rt, data_value)) {
        const expected = node_shared.make_array(rt);
        array_module.append(rt, expected, text(rt, "Buffer"));
        array_module.append(rt, expected, text(rt, "TypedArray"));
        array_module.append(rt, expected, text(rt, "DataView"));
        array_module.append(rt, expected, text(rt, "ArrayBuffer"));
        return throw_invalid_arg_type(rt, state, "data", expected, data_value);
    }
    var content = copy_view_bytes(rt, data_value).?;
    defer content.deinit(runtime_state.system_allocator(rt));
    const is_directory = name_is_directory(rt, name);
    if (is_directory and content.items.len > 0) {
        const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_VALUE");
        const words = text(
            rt,
            "The argument 'data' must be empty for a directory entry",
        );
        return node_shared.throw_node_error(rt, constructor, &.{words});
    }
    const holder = make_record(rt);
    set_field(rt, holder, "state", state);
    set_field(rt, holder, "zipKind", text(rt, "entry"));
    set_field(rt, holder, "name", name);
    var name_bytes = text_bytes(rt, name);
    defer name_bytes.deinit(runtime_state.system_allocator(rt));
    set_field(rt, holder, "nameBuffer", try buffer_from_bytes(rt, state, name_bytes.items));
    set_field_bool(rt, holder, "isDirectory", is_directory);
    set_field_bool(rt, holder, "isSymlink", false);
    set_field_bool(rt, holder, "streaming", false);
    try read_entry_options(rt, state, holder, options, is_directory);
    try finish_entry(rt, state, holder, content.items);
    assert(field_is_text(rt, holder, "zipKind", "entry"));
    return holder;
}

//
// A ZipEntry getter: gives the holder field its name names, with the
// conversions node gives (a Date for modified, booleans for the kind
// checks, a fresh Buffer for nameBuffer).
//
pub fn entry_getter_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try entry_this(rt, call);
    const held = held_of(call);
    const name = field(rt, held, "getterName");
    assert(value_module.is_string(name));
    if (string.equals_latin1(rt, name, "name")) {
        return field(rt, holder, "name");
    }
    if (string.equals_latin1(rt, name, "nameBuffer")) {
        const state = field(rt, holder, "state");
        var bytes = copy_view_bytes(rt, field(rt, holder, "nameBuffer")).?;
        defer bytes.deinit(runtime_state.system_allocator(rt));
        return buffer_from_bytes(rt, state, bytes.items);
    }
    if (string.equals_latin1(rt, name, "comment")) {
        return field(rt, holder, "comment");
    }
    if (string.equals_latin1(rt, name, "modified")) {
        return date_from_milliseconds(rt, field_number(rt, holder, "modified"));
    }
    if (string.equals_latin1(rt, name, "compressed")) {
        if (field_number(rt, holder, "method") != 0) {
            return true_value;
        }
        return false_value;
    }
    if (string.equals_latin1(rt, name, "isDirectory")) {
        if (field_bool(rt, holder, "isDirectory")) {
            return true_value;
        }
        return false_value;
    }
    if (string.equals_latin1(rt, name, "isSymlink")) {
        if (field_bool(rt, holder, "isSymlink")) {
            return true_value;
        }
        return false_value;
    }
    if (string.equals_latin1(rt, name, "isFile")) {
        if (!field_bool(rt, holder, "isDirectory") and
            !field_bool(rt, holder, "isSymlink"))
        {
            return true_value;
        }
        return false_value;
    }
    if (field_bool(rt, holder, "streaming") and
        !field_bool(rt, holder, "serialized"))
    {
        if (string.equals_latin1(rt, name, "crc32") or
            string.equals_latin1(rt, name, "size") or
            string.equals_latin1(rt, name, "compressedSize"))
        {
            return throw_zip_error(
                rt,
                "ERR_INVALID_STATE",
                "Invalid state: this streaming entry has not finished serializing yet",
            );
        }
    }
    var name_bytes = text_bytes(rt, name);
    defer name_bytes.deinit(runtime_state.system_allocator(rt));
    const made = field_number(rt, holder, name_bytes.items);
    assert(!std.math.isNan(made));
    return value_module.from_number(made);
}

//
// Checks an entry content size against the limit the options or the
// global maximum give, throwing node's ERR_ZIP_ENTRY_TOO_LARGE.
//
pub fn check_entry_size(
    rt: *Runtime,
    state: Value,
    holder: Value,
    options: Value,
    raw: bool,
) Thrown!void {
    assert(value_module.is_object(holder));
    var limit = field_number(rt, state, "maxZipContentSize");
    if (value_module.is_object(options)) {
        const max_size = try property(rt, options, "maxSize");
        if (value_module.is_number(max_size)) {
            limit = value_module.to_number_unchecked(max_size);
        }
    }
    var declared = field_number(rt, holder, "size");
    if (raw) {
        declared = field_number(rt, holder, "compressedSize");
    }
    if (declared > limit) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, "ZIP entry exceeds the allowed size: entry \"");
        errors.append_string(rt, &message, field(rt, holder, "name"));
        errors.append_text(rt, &message, "\" declares ");
        var digits: [40]u8 = undefined;
        const declared_text = std.fmt.bufPrint(&digits, "{d}", .{declared}) catch unreachable;
        errors.append_text(rt, &message, declared_text);
        if (raw) {
            errors.append_text(rt, &message, " compressed");
        }
        errors.append_text(rt, &message, " bytes, exceeding the ");
        const limit_text = std.fmt.bufPrint(&digits, "{d}", .{limit}) catch unreachable;
        errors.append_text(rt, &message, limit_text);
        errors.append_text(rt, &message, " byte limit");
        const words = string.string_from_wtf8(rt, message.items);
        const made = try node_crypto.make_coded_error(
            rt,
            "RangeError",
            "ERR_ZIP_ENTRY_TOO_LARGE",
            "error",
        );
        try set_property(rt, made, "message", words);
        return runtime_state.throw_value(rt, made);
    }
    assert(declared <= limit);
}

//
// Returns the decompressed content bytes of an entry, verifying the
// checksum, or throws node's error for an unsupported method, a corrupt
// entry or a streaming entry whose content is not readable.
//
pub fn entry_content_bytes(
    rt: *Runtime,
    holder: Value,
) Thrown![]u8 {
    assert(value_module.is_object(holder));
    const allocator = runtime_state.system_allocator(rt);
    if (field_bool(rt, holder, "streaming")) {
        if (!field_bool(rt, holder, "serialized")) {
            return throw_zip_error(
                rt,
                "ERR_INVALID_STATE",
                "Invalid state: this streaming entry has not finished serializing yet",
            );
        }
        return throw_zip_error(
            rt,
            "ERR_INVALID_STATE",
            "Invalid state: the content of a streaming entry is not available for reading",
        );
    }
    const method: u32 = @intFromFloat(field_number(rt, holder, "method"));
    var raw = copy_view_bytes(rt, field(rt, holder, "raw")).?;
    defer raw.deinit(allocator);
    var content: []u8 = undefined;
    if (method == 0) {
        content = allocator.dupe(u8, raw.items) catch out_of_memory(rt);
    } else if (method == 8) {
        var made = core.inflate_raw(allocator, raw.items, &.{}, null) catch {
            return throw_entry_corrupt(rt, holder);
        };
        content = made.bytes.toOwnedSlice(allocator) catch out_of_memory(rt);
    } else if (method == 93) {
        content = core.zstd_decompress(allocator, raw.items, null) catch {
            return throw_entry_corrupt(rt, holder);
        };
    } else {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, "unsupported ZIP feature: entry \"");
        errors.append_string(rt, &message, field(rt, holder, "name"));
        errors.append_text(rt, &message, "\" uses compression method ");
        var digits: [16]u8 = undefined;
        const written = std.fmt.bufPrint(&digits, "{d}", .{method}) catch unreachable;
        errors.append_text(rt, &message, written);
        const words = string.string_from_wtf8(rt, message.items);
        const made = try make_zip_error(rt, "ERR_ZIP_UNSUPPORTED_FEATURE", "error");
        try set_property(rt, made, "message", words);
        return runtime_state.throw_value(rt, made);
    }
    const wanted_crc: u32 = @intFromFloat(field_number(rt, holder, "crc32"));
    if (core.crc32(content, 0) != wanted_crc) {
        allocator.free(content);
        return throw_entry_corrupt(rt, holder);
    }
    const wanted_size: usize = @intFromFloat(field_number(rt, holder, "size"));
    if (content.len != wanted_size) {
        allocator.free(content);
        return throw_entry_corrupt(rt, holder);
    }
    assert(content.len == wanted_size);
    return content;
}

//
// Throws node's ERR_ZIP_ENTRY_CORRUPT for an entry.
//
pub fn throw_entry_corrupt(rt: *Runtime, holder: Value) Thrown {
    assert(value_module.is_object(holder));
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, "ZIP entry is corrupt: entry \"");
    errors.append_string(rt, &message, field(rt, holder, "name"));
    errors.append_text(rt, &message, "\" failed CRC-32 verification");
    const words = string.string_from_wtf8(rt, message.items);
    const made = make_zip_error(rt, "ERR_ZIP_ENTRY_CORRUPT", "error") catch {
        return runtime_state.throw_value(rt, undefined_value);
    };
    set_property(rt, made, "message", words) catch {
        return runtime_state.throw_value(rt, made);
    };
    return runtime_state.throw_value(rt, made);
}

//
// ZipEntry.prototype.contentSync and rawContentSync: the content or
// raw bytes as a Buffer, with the size limit checked.
//
pub fn entry_content_sync_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try entry_this(rt, call);
    const state = field(rt, holder, "state");
    const held = held_of(call);
    const raw = field_bool(rt, held, "raw");
    try check_entry_size(rt, state, holder, argument(call, 0), raw);
    if (raw) {
        var bytes = copy_view_bytes(rt, field(rt, holder, "raw")).?;
        defer bytes.deinit(runtime_state.system_allocator(rt));
        return buffer_from_bytes(rt, state, bytes.items);
    }
    const content = try entry_content_bytes(rt, holder);
    defer runtime_state.system_allocator(rt).free(content);
    const made = try buffer_from_bytes(rt, state, content);
    assert(value_module.is_object(made));
    return made;
}

//
// ZipEntry.prototype.content and rawContent: a promise of the same
// bytes contentSync gives, rejected with its error.
//
pub fn entry_content_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = entry_content_sync_body(rt, call) catch {
        const thrown = promise.take_exception(rt);
        return node_crypto.promise_reject_value(rt, thrown);
    };
    assert(value_module.is_object(made));
    return node_crypto.promise_resolve_value(rt, made);
}

//
// Makes an iterator object over the values in a JavaScript array: next
// gives each in turn, and Symbol.iterator or Symbol.asyncIterator
// gives the iterator itself, as a generator does. An async iterator's
// next gives a promise of the result.
//
pub fn make_list_iterator(
    rt: *Runtime,
    state: Value,
    values: Value,
    is_async: bool,
) Thrown!Value {
    assert(value_module.is_object(values));
    const holder = make_record(rt);
    set_field(rt, holder, "state", state);
    set_field(rt, holder, "values", values);
    set_field_number(rt, holder, "index", 0);
    set_field_bool(rt, holder, "isAsync", is_async);
    const iterator = object.create_plain_object(rt);
    const next = make_closure(rt, list_iterator_next, "next", 0, holder);
    node_shared.define_data(rt, iterator, "next", next, attribute.default_data);
    const self = make_closure(rt, list_iterator_self, "", 0, holder);
    set_field(rt, holder, "iterator", iterator);
    var key = runtime_state.well_known_symbol(rt, .iterator);
    if (is_async) {
        key = runtime_state.well_known_symbol(rt, .async_iterator);
    }
    object.define_property_with_attributes(rt, iterator, key, self, attribute.default_data);
    assert(value_module.is_object(iterator));
    return iterator;
}

//
// An iterator's next: the next held value, or done.
//
pub fn list_iterator_next(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = held_of(call);
    const values = field(rt, holder, "values");
    const count = try node_shared.array_length(rt, values);
    const index = field_number(rt, holder, "index");
    const result = object.create_plain_object(rt);
    if (index >= @as(f64, @floatFromInt(count))) {
        node_shared.define_data(rt, result, "value", undefined_value, attribute.default_data);
        node_shared.define_data(rt, result, "done", true_value, attribute.default_data);
    } else {
        const value = try node_shared.array_at(rt, values, @intFromFloat(index));
        set_field_number(rt, holder, "index", index + 1);
        node_shared.define_data(rt, result, "value", value, attribute.default_data);
        node_shared.define_data(rt, result, "done", false_value, attribute.default_data);
    }
    if (field_bool(rt, holder, "isAsync")) {
        return node_crypto.promise_resolve_value(rt, result);
    }
    assert(value_module.is_object(result));
    return result;
}

//
// An iterator's Symbol.iterator: itself.
//
pub fn list_iterator_self(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = held_of(call);
    const iterator = field(rt, holder, "iterator");
    assert(value_module.is_object(iterator));
    return iterator;
}

//
// ZipEntry.prototype.contentIterator and rawContentIterator: an async
// iterator over the content in one piece, with no size limit, as node
// gives. A failure gives an iterator whose next rejects.
//
pub fn entry_content_iterator_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try entry_this(rt, call);
    const state = field(rt, holder, "state");
    const held = held_of(call);
    const raw = field_bool(rt, held, "raw");
    const values = node_shared.make_array(rt);
    if (raw) {
        var bytes = copy_view_bytes(rt, field(rt, holder, "raw")).?;
        defer bytes.deinit(runtime_state.system_allocator(rt));
        _ = try node_shared.array_push(rt, values, try buffer_from_bytes(rt, state, bytes.items));
    } else {
        const content = entry_content_bytes(rt, holder) catch {
            const thrown = promise.take_exception(rt);
            return make_rejecting_iterator(rt, state, thrown);
        };
        defer runtime_state.system_allocator(rt).free(content);
        _ = try node_shared.array_push(rt, values, try buffer_from_bytes(rt, state, content));
    }
    const made = try make_list_iterator(rt, state, values, true);
    assert(value_module.is_object(made));
    return made;
}

//
// Makes an async iterator whose next rejects with `reason`.
//
pub fn make_rejecting_iterator(rt: *Runtime, state: Value, reason: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const holder = make_record(rt);
    set_field(rt, holder, "state", state);
    set_field(rt, holder, "reason", reason);
    const iterator = object.create_plain_object(rt);
    const next = make_closure(rt, rejecting_iterator_next, "next", 0, holder);
    node_shared.define_data(rt, iterator, "next", next, attribute.default_data);
    set_field(rt, holder, "iterator", iterator);
    const self = make_closure(rt, list_iterator_self, "", 0, holder);
    const key = runtime_state.well_known_symbol(rt, .async_iterator);
    object.define_property_with_attributes(rt, iterator, key, self, attribute.default_data);
    assert(value_module.is_object(iterator));
    return iterator;
}

//
// A rejecting iterator's next: a rejected promise.
//
pub fn rejecting_iterator_next(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = held_of(call);
    const reason = field(rt, holder, "reason");
    assert(reason != undefined_value);
    return node_crypto.promise_reject_value(rt, reason);
}

//
// ZipEntry.prototype[Symbol.iterator] and [Symbol.asyncIterator]: the
// serialised local entry, header chunk then raw content chunk.
//
pub fn entry_serialized_iterator_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try entry_this(rt, call);
    const state = field(rt, holder, "state");
    const held = held_of(call);
    const is_async = field_bool(rt, held, "isAsync");
    const chunks = try serialized_entry_chunks(rt, state, holder);
    const made = try make_list_iterator(rt, state, chunks, is_async);
    assert(value_module.is_object(made));
    return made;
}

//
// Returns the serialised local entry of a holder as an array of two
// Buffers: the local header and the raw content, in the form the zip
// core writes, with the data descriptor flag for a streaming entry.
//
pub fn serialized_entry_chunks(
    rt: *Runtime,
    state: Value,
    holder: Value,
) Thrown!Value {
    assert(value_module.is_object(holder));
    const archive = try write_archive_of(rt, state, &.{holder}, "");
    defer runtime_state.system_allocator(rt).free(archive);
    var name_bytes = copy_view_bytes(rt, field(rt, holder, "nameBuffer")).?;
    defer name_bytes.deinit(runtime_state.system_allocator(rt));
    const header_length = 30 + name_bytes.items.len;
    const raw_length: usize = @intFromFloat(field_number(rt, holder, "compressedSize"));
    const chunks = node_shared.make_array(rt);
    const header = archive[0..@min(header_length, archive.len)];
    _ = try node_shared.array_push(rt, chunks, try buffer_from_bytes(rt, state, header));
    const raw = archive[header_length..@min(header_length + raw_length, archive.len)];
    _ = try node_shared.array_push(rt, chunks, try buffer_from_bytes(rt, state, raw));
    assert(try node_shared.array_length(rt, chunks) == 2);
    return chunks;
}

//
// ZipEntry.prototype[Symbol.dispose] and [Symbol.asyncDispose]: no
// effect for an in-memory entry, as node's give.
//
pub fn entry_dispose_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = try entry_this(rt, call);
    const held = held_of(call);
    if (field_bool(rt, held, "isAsync")) {
        return node_crypto.promise_resolve_value(rt, undefined_value);
    }
    return undefined_value;
}

//
// Writes an archive of entry holders with the archive comment given,
// through the zip core, and returns the bytes in a slice the caller
// frees. A streaming entry is gathered first when `gather_streaming`
// holds; otherwise it throws node's synchronous serialisation error.
//
pub fn write_archive_of(
    rt: *Runtime,
    state: Value,
    holders: []const Value,
    comment: []const u8,
) Thrown![]u8 {
    assert(value_module.is_object(state));
    const allocator = runtime_state.system_allocator(rt);
    const entries = allocator.alloc(zip.WriteEntry, holders.len) catch out_of_memory(rt);
    defer allocator.free(entries);
    var held_bytes: std.ArrayList([]u8) = .empty;
    defer {
        for (held_bytes.items) |bytes| {
            allocator.free(bytes);
        }
        held_bytes.deinit(allocator);
    }
    for (holders, 0..) |holder, index| {
        const modified = field_number(rt, holder, "modified");
        if (std.math.isNan(modified)) {
            const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_VALUE");
            const words = text(
                rt,
                "The argument 'modified' must be a valid Date. Received Invalid Date",
            );
            return node_shared.throw_node_error(rt, constructor, &.{words});
        }
        var content: []u8 = undefined;
        if (field_bool(rt, holder, "streaming")) {
            content = try gather_streaming_entry(rt, holder);
        } else {
            content = try entry_content_bytes(rt, holder);
        }
        held_bytes.append(allocator, content) catch out_of_memory(rt);
        var name_bytes = copy_view_bytes(rt, field(rt, holder, "nameBuffer")).?;
        defer name_bytes.deinit(allocator);
        const name_copy = allocator.dupe(u8, name_bytes.items) catch out_of_memory(rt);
        held_bytes.append(allocator, name_copy) catch out_of_memory(rt);
        var comment_bytes = text_bytes(rt, field(rt, holder, "comment"));
        defer comment_bytes.deinit(allocator);
        const comment_copy = allocator.dupe(u8, comment_bytes.items) catch out_of_memory(rt);
        held_bytes.append(allocator, comment_copy) catch out_of_memory(rt);
        var mode: u32 = @intFromFloat(field_number(rt, holder, "mode"));
        if (field_bool(rt, holder, "isSymlink")) {
            mode = 0o120777;
        } else if (field_bool(rt, holder, "isDirectory")) {
            mode |= 0o040000;
        } else {
            mode |= 0o100000;
        }
        const method: u16 = @intFromFloat(field_number(rt, holder, "method"));
        entries[index] = .{
            .name = name_copy,
            .data = content,
            .method = method,
            .modified_unix = @intFromFloat(@divTrunc(modified, 1000)),
            .mode = mode,
            .comment = comment_copy,
            .symlink_target = null,
        };
        if (field_bool(rt, holder, "isSymlink")) {
            entries[index].data = "";
            entries[index].symlink_target = content;
        }
    }
    const made = zip.write_archive(allocator, entries, .{ .comment = comment }) catch {
        out_of_memory(rt);
    };
    assert(made.len >= 22);
    return made;
}

//
// Gathers a streaming entry's source into content bytes, finishing the
// entry so its sizes and checksum become readable, and refusing a
// second serialisation, as node does. The source is read through its
// async iterator; gathering runs the iterator to completion by
// queueing its steps, so this form is for the asynchronous archive
// path, which calls it from a queued task.
//
pub fn gather_streaming_entry(rt: *Runtime, holder: Value) Thrown![]u8 {
    assert(value_module.is_object(holder));
    if (field_bool(rt, holder, "serialized")) {
        return throw_zip_error(
            rt,
            "ERR_INVALID_STATE",
            "Invalid state: a streaming entry can only be serialized once",
        );
    }
    const gathered = field(rt, holder, "gatheredContent");
    if (gathered == undefined_value) {
        return throw_zip_error(
            rt,
            "ERR_INVALID_STATE",
            "Invalid state: a streaming entry cannot be serialized synchronously",
        );
    }
    var content = copy_view_bytes(rt, gathered).?;
    defer content.deinit(runtime_state.system_allocator(rt));
    const state = field(rt, holder, "state");
    try finish_entry(rt, state, holder, content.items);
    set_field_number(rt, holder, "flags", 2056);
    set_field_bool(rt, holder, "serialized", true);
    const made = runtime_state.system_allocator(rt).dupe(u8, content.items) catch {
        out_of_memory(rt);
    };
    assert(made.len == content.items.len);
    return made;
}

//
// Parses archive bytes into entry holders in central directory order,
// duplicates kept, with node's error for an invalid archive. The raw
// bytes of each entry are copied into its holder.
//
// The holders are in system memory, which the collector does not scan, so the caller makes the
// slice a root with runtime_state.root_values for as long as it uses it.
//
pub fn parse_archive_holders(
    rt: *Runtime,
    state: Value,
    bytes: []const u8,
) Thrown![]Value {
    assert(value_module.is_object(state));
    const allocator = runtime_state.system_allocator(rt);
    const entries = zip.parse(allocator, bytes) catch {
        return throw_zip_error(
            rt,
            "ERR_ZIP_INVALID_ARCHIVE",
            "invalid ZIP archive: no end of central directory record found",
        );
    };
    defer allocator.free(entries);
    const holders = allocator.alloc(Value, entries.len) catch out_of_memory(rt);
    errdefer allocator.free(holders);
    @memset(holders, value_module.undefined_value);
    runtime_state.root_values(rt, &holders);
    defer runtime_state.unroot_values(rt, &holders);
    for (entries, 0..) |*entry, index| {
        const holder = make_record(rt);
        set_field(rt, holder, "state", state);
        set_field(rt, holder, "zipKind", text(rt, "entry"));
        set_field(rt, holder, "nameBuffer", try buffer_from_bytes(rt, state, entry.name));
        const decoded = decode_entry_name(rt, entry);
        set_field(rt, holder, "name", decoded);
        set_field(rt, holder, "comment", string.string_from_wtf8(rt, entry.comment));
        set_field_number(rt, holder, "method", @floatFromInt(entry.method));
        set_field_number(rt, holder, "flags", @floatFromInt(entry.flags));
        set_field_number(rt, holder, "crc32", @floatFromInt(entry.crc32));
        set_field_number(rt, holder, "size", @floatFromInt(entry.size));
        set_field_number(rt, holder, "compressedSize", @floatFromInt(entry.compressed_size));
        set_field_number(
            rt,
            holder,
            "modified",
            @floatFromInt(entry.modified_unix * 1000),
        );
        set_field_number(rt, holder, "mode", @floatFromInt(entry.mode & 0o7777));
        set_field_bool(rt, holder, "isDirectory", entry.is_directory);
        set_field_bool(rt, holder, "isSymlink", entry.is_symlink);
        set_field_bool(rt, holder, "streaming", false);
        const raw = zip.raw_data(bytes, entry);
        set_field(rt, holder, "raw", try buffer_from_bytes(rt, state, raw));
        holders[index] = holder;
    }
    assert(holders.len == entries.len);
    return holders;
}

//
// Decodes an entry name: UTF-8 when the flag names it, and the CP437
// table otherwise, as node decodes a foreign archive's names.
//
pub fn decode_entry_name(rt: *Runtime, entry: *const zip.Entry) Value {
    assert(entry.name.len <= 0x7fff_ffff);
    if ((entry.flags & 0x800) != 0) {
        return string.string_from_wtf8(rt, entry.name);
    }
    var units: std.ArrayList(u16) = .empty;
    defer units.deinit(runtime_state.system_allocator(rt));
    for (entry.name) |byte| {
        if (byte < 0x80) {
            units.append(runtime_state.system_allocator(rt), byte) catch {
                out_of_memory(rt);
            };
        } else {
            units.append(runtime_state.system_allocator(rt), cp437_high[byte - 0x80]) catch {
                out_of_memory(rt);
            };
        }
    }
    const made = string.string_from_utf16(rt, units.items);
    assert(string.length_of(made) == entry.name.len);
    return made;
}

//
// The Unicode code points of CP437 bytes 0x80 to 0xFF, for decoding a
// foreign archive's entry names.
//
pub const cp437_high = [_]u16{
    0x00c7, 0x00fc, 0x00e9, 0x00e2, 0x00e4, 0x00e0, 0x00e5, 0x00e7,
    0x00ea, 0x00eb, 0x00e8, 0x00ef, 0x00ee, 0x00ec, 0x00c4, 0x00c5,
    0x00c9, 0x00e6, 0x00c6, 0x00f4, 0x00f6, 0x00f2, 0x00fb, 0x00f9,
    0x00ff, 0x00d6, 0x00dc, 0x00a2, 0x00a3, 0x00a5, 0x20a7, 0x0192,
    0x00e1, 0x00ed, 0x00f3, 0x00fa, 0x00f1, 0x00d1, 0x00aa, 0x00ba,
    0x00bf, 0x2310, 0x00ac, 0x00bd, 0x00bc, 0x00a1, 0x00ab, 0x00bb,
    0x2591, 0x2592, 0x2593, 0x2502, 0x2524, 0x2561, 0x2562, 0x2556,
    0x2555, 0x2563, 0x2551, 0x2557, 0x255d, 0x255c, 0x255b, 0x2510,
    0x2514, 0x2534, 0x252c, 0x251c, 0x2500, 0x253c, 0x255e, 0x255f,
    0x255a, 0x2554, 0x2569, 0x2566, 0x2560, 0x2550, 0x256c, 0x2567,
    0x2568, 0x2564, 0x2565, 0x2559, 0x2558, 0x2552, 0x2553, 0x256b,
    0x256a, 0x2518, 0x250c, 0x2588, 0x2584, 0x258c, 0x2590, 0x2580,
    0x03b1, 0x00df, 0x0393, 0x03c0, 0x03a3, 0x03c3, 0x00b5, 0x03c4,
    0x03a6, 0x0398, 0x03a9, 0x03b4, 0x221e, 0x03c6, 0x03b5, 0x2229,
    0x2261, 0x00b1, 0x2265, 0x2264, 0x2320, 0x2321, 0x00f7, 0x2248,
    0x00b0, 0x2219, 0x00b7, 0x221a, 0x207f, 0x00b2, 0x25a0, 0x00a0,
};

//
// Reads the archive comment option: a string shorthand, an object with
// a comment string, or nothing, giving the comment text in a list the
// caller frees, or the fallback when none is given.
//
pub fn read_archive_comment(
    rt: *Runtime,
    state: Value,
    options: Value,
    fallback: []const u8,
) Thrown!std.ArrayList(u8) {
    assert(value_module.is_object(state));
    if (options == undefined_value or options == null_value) {
        var made: std.ArrayList(u8) = .empty;
        made.appendSlice(runtime_state.system_allocator(rt), fallback) catch {
            out_of_memory(rt);
        };
        return made;
    }
    if (value_module.is_string(options)) {
        return text_bytes(rt, options);
    }
    if (!value_module.is_object(options)) {
        return throw_invalid_arg_type(rt, state, "options", text(rt, "object"), options);
    }
    const comment = try property(rt, options, "comment");
    if (comment == undefined_value) {
        var made: std.ArrayList(u8) = .empty;
        made.appendSlice(runtime_state.system_allocator(rt), fallback) catch {
            out_of_memory(rt);
        };
        return made;
    }
    if (!value_module.is_string(comment)) {
        return throw_invalid_arg_type(
            rt,
            state,
            "options.comment",
            text(rt, "string"),
            comment,
        );
    }
    return text_bytes(rt, comment);
}

//
// Makes a Map value for a buffer or file holder's entries.
//
pub fn make_entry_map(rt: *Runtime) Thrown!Value {
    const constructor = runtime_state.intrinsic(rt, .map_constructor);
    const made = try function.construct(rt, constructor, &.{}, constructor);
    assert(value_module.is_object(made));
    return made;
}

//
// Adds entry holders to a holder's entry map, a duplicate name
// replacing the earlier entry in its place, as node's Map-like classes
// do.
//
pub fn fill_entry_map(
    rt: *Runtime,
    state: Value,
    holder: Value,
    holders: []const Value,
) Thrown!void {
    assert(value_module.is_object(holder));
    const map = field(rt, holder, "entries");
    for (holders) |entry_holder| {
        const instance = try make_entry_instance(rt, state, entry_holder);
        const name = field(rt, entry_holder, "name");
        _ = try node_shared.call_map(rt, map, "set", &.{ name, instance });
    }
    assert(value_module.is_object(map));
}

//
// Returns the entry holders of a buffer or file holder in map order,
// in a slice the caller frees.
//
// The values are in system memory, which the collector does not scan, so the caller makes the
// slice a root with runtime_state.root_values for as long as it uses it.
//
pub fn entry_holders_of(rt: *Runtime, holder: Value) Thrown![]Value {
    assert(value_module.is_object(holder));
    const state = field(rt, holder, "state");
    const map = field(rt, holder, "entries");
    const values = try node_shared.call_map(rt, map, "values", &.{});
    const list = try iterator_values(rt, values);
    defer runtime_state.system_allocator(rt).free(list);
    runtime_state.root_values(rt, &list);
    defer runtime_state.unroot_values(rt, &list);
    const holders = runtime_state.system_allocator(rt).alloc(Value, list.len) catch {
        out_of_memory(rt);
    };
    errdefer runtime_state.system_allocator(rt).free(holders);
    @memset(holders, value_module.undefined_value);
    runtime_state.root_values(rt, &holders);
    defer runtime_state.unroot_values(rt, &holders);
    for (list, 0..) |instance, index| {
        holders[index] = try entry_holder_of(rt, state, instance, "entry");
    }
    assert(holders.len == list.len);
    return holders;
}

//
// Gathers the values of a synchronous iterator into a slice the caller
// frees.
//
// The values are in system memory, which the collector does not scan, so the caller makes the
// slice a root with runtime_state.root_values for as long as it uses it.
//
pub fn iterator_values(rt: *Runtime, iterator: Value) Thrown![]Value {
    assert(value_module.is_object(iterator));
    var values: std.ArrayList(Value) = .empty;
    errdefer values.deinit(runtime_state.system_allocator(rt));
    runtime_state.root_values(rt, &values.items);
    defer runtime_state.unroot_values(rt, &values.items);
    while (true) {
        const result = try call_method(rt, iterator, "next", &.{});
        const done = try property(rt, result, "done");
        if (conversions.to_boolean(done)) {
            break;
        }
        const value = try property(rt, result, "value");
        values.append(runtime_state.system_allocator(rt), value) catch {
            out_of_memory(rt);
        };
    }
    const made = values.toOwnedSlice(runtime_state.system_allocator(rt)) catch {
        out_of_memory(rt);
    };
    assert(made.len <= 0x7fff_ffff);
    return made;
}

//
// Returns the holder of a ZipBuffer or ZipFile instance, or throws
// node's ERR_INVALID_THIS naming the class.
//
pub fn archive_this(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const held = held_of(call);
    var class_name: []const u8 = "ZipBuffer";
    if (field_is_text(rt, held, "zipKind", "file")) {
        class_name = "ZipFile";
    }
    if (value_module.is_object(call.this)) {
        const holders = try node_shared.state_get(rt, state, "zipHolders");
        const holder = try node_shared.call_weak_map(rt, holders, "get", &.{call.this});
        if (value_module.is_object(holder)) {
            if (field_bool(rt, holder, "closed")) {
                return throw_zip_error(
                    rt,
                    "ERR_INVALID_STATE",
                    "Invalid state: the ZipFile has been closed",
                );
            }
            return holder;
        }
    }
    return node_shared.throw_invalid_this(rt, state, class_name);
}

//
// A ZipBuffer or ZipFile getter: writable, comment or size.
//
pub fn archive_getter_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try archive_this(rt, call);
    const held = held_of(call);
    if (field_is_text(rt, held, "getterName", "writable")) {
        if (field_bool(rt, holder, "writable")) {
            return true_value;
        }
        return false_value;
    }
    if (field_is_text(rt, held, "getterName", "comment")) {
        return field(rt, holder, "comment");
    }
    const map = field(rt, holder, "entries");
    const size = try property(rt, map, "size");
    assert(value_module.is_number(size));
    return size;
}

//
// Validates an entry name argument of a buffer or file method.
//
pub fn read_lookup_name(
    rt: *Runtime,
    state: Value,
    value: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    if (!value_module.is_string(value)) {
        return throw_invalid_arg_type(rt, state, "name", text(rt, "string"), value);
    }
    assert(string.length_of(value) >= 0);
    return value;
}

//
// Returns the entry instance a name holds in an archive holder, or
// throws node's ERR_ZIP_ENTRY_NOT_FOUND.
//
pub fn lookup_entry(rt: *Runtime, holder: Value, name: Value) Thrown!Value {
    assert(value_module.is_object(holder));
    const map = field(rt, holder, "entries");
    const instance = try node_shared.call_map(rt, map, "get", &.{name});
    if (instance == undefined_value) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, "no such entry \"");
        errors.append_string(rt, &message, name);
        errors.append_text(rt, &message, "\" in the archive");
        const words = string.string_from_wtf8(rt, message.items);
        const made = try make_zip_error(rt, "ERR_ZIP_ENTRY_NOT_FOUND", "error");
        try set_property(rt, made, "message", words);
        return runtime_state.throw_value(rt, made);
    }
    assert(value_module.is_object(instance));
    return instance;
}

//
// Refuses a mutation of a read-only ZipFile, as node does.
//
pub fn check_writable(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    if (field_is_text(rt, holder, "zipKind", "file") and
        !field_bool(rt, holder, "writable"))
    {
        const made = try node_crypto.make_coded_error(
            rt,
            "TypeError",
            "ERR_ZIP_NOT_WRITABLE",
            "this archive was not opened for writing",
        );
        return runtime_state.throw_value(rt, made);
    }
}

//
// Writes a writable ZipFile's archive back to its file, as node writes
// each mutation through.
//
pub fn persist_zip_file(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    if (!field_is_text(rt, holder, "zipKind", "file")) {
        return;
    }
    const state = field(rt, holder, "state");
    const holders = try entry_holders_of(rt, holder);
    defer runtime_state.system_allocator(rt).free(holders);
    runtime_state.root_values(rt, &holders);
    defer runtime_state.unroot_values(rt, &holders);
    var comment = text_bytes(rt, field(rt, holder, "comment"));
    defer comment.deinit(runtime_state.system_allocator(rt));
    const archive = try write_archive_of(rt, state, holders, comment.items);
    defer runtime_state.system_allocator(rt).free(archive);
    const write_file = try node_shared.state_get(rt, state, "writeFileSync");
    const bytes = try buffer_from_bytes(rt, state, archive);
    _ = try call_value(rt, write_file, undefined_value, &.{
        field(rt, holder, "path"),
        bytes,
    });
}

//
// The has, get and getSync methods of ZipBuffer and ZipFile. The file
// get gives a promise of the entry, as node's does.
//
pub fn archive_lookup_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try archive_this(rt, call);
    const state = field(rt, holder, "state");
    const held = held_of(call);
    const name = try read_lookup_name(rt, state, argument(call, 0));
    if (field_is_text(rt, held, "methodName", "has")) {
        const map = field(rt, holder, "entries");
        const found = try node_shared.call_map(rt, map, "has", &.{name});
        assert(value_module.is_boolean(found));
        return found;
    }
    const is_async = field_bool(rt, held, "isAsync");
    const instance = lookup_entry(rt, holder, name) catch {
        const thrown = promise.take_exception(rt);
        if (is_async) {
            return node_crypto.promise_reject_value(rt, thrown);
        }
        return runtime_state.throw_value(rt, thrown);
    };
    if (is_async) {
        return node_crypto.promise_resolve_value(rt, instance);
    }
    assert(value_module.is_object(instance));
    return instance;
}

//
// The add, addSync, addEntry and addEntrySync methods: creates or
// takes an entry, puts it in the map in place of any entry of the same
// name, and writes a writable file through. The asynchronous forms
// give a promise of the entry.
//
pub fn archive_add_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try archive_this(rt, call);
    const state = field(rt, holder, "state");
    const held = held_of(call);
    const is_async = field_bool(rt, held, "isAsync");
    const made = archive_add_inner(rt, state, holder, held, call) catch {
        const thrown = promise.take_exception(rt);
        if (is_async) {
            return node_crypto.promise_reject_value(rt, thrown);
        }
        return runtime_state.throw_value(rt, thrown);
    };
    if (is_async) {
        return node_crypto.promise_resolve_value(rt, made);
    }
    assert(value_module.is_object(made));
    return made;
}

//
// The work of an add method, giving the entry instance.
//
pub fn archive_add_inner(
    rt: *Runtime,
    state: Value,
    holder: Value,
    held: Value,
    call: *const NativeCall,
) Thrown!Value {
    assert(value_module.is_object(holder));
    try check_writable(rt, holder);
    var instance: Value = undefined;
    if (field_bool(rt, held, "takesEntry")) {
        instance = argument(call, 0);
        _ = try entry_holder_of(rt, state, instance, "entry");
    } else {
        const entry_holder = try create_entry_holder(
            rt,
            state,
            argument(call, 0),
            argument(call, 1),
            argument(call, 2),
        );
        instance = try make_entry_instance(rt, state, entry_holder);
    }
    const entry_holder = try entry_holder_of(rt, state, instance, "entry");
    const map = field(rt, holder, "entries");
    _ = try node_shared.call_map(rt, map, "set", &.{
        field(rt, entry_holder, "name"),
        instance,
    });
    try persist_zip_file(rt, holder);
    assert(value_module.is_object(instance));
    return instance;
}

//
// The delete and deleteSync methods, and ZipBuffer.clear.
//
pub fn archive_delete_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try archive_this(rt, call);
    const state = field(rt, holder, "state");
    const held = held_of(call);
    const is_async = field_bool(rt, held, "isAsync");
    const made = archive_delete_inner(rt, state, holder, held, call) catch {
        const thrown = promise.take_exception(rt);
        if (is_async) {
            return node_crypto.promise_reject_value(rt, thrown);
        }
        return runtime_state.throw_value(rt, thrown);
    };
    if (is_async) {
        return node_crypto.promise_resolve_value(rt, made);
    }
    return made;
}

//
// The work of a delete or clear method.
//
pub fn archive_delete_inner(
    rt: *Runtime,
    state: Value,
    holder: Value,
    held: Value,
    call: *const NativeCall,
) Thrown!Value {
    assert(value_module.is_object(holder));
    try check_writable(rt, holder);
    const map = field(rt, holder, "entries");
    if (field_is_text(rt, held, "methodName", "clear")) {
        _ = try node_shared.call_map(rt, map, "clear", &.{});
        try persist_zip_file(rt, holder);
        return undefined_value;
    }
    const name = try read_lookup_name(rt, state, argument(call, 0));
    const removed = try node_shared.call_map(rt, map, "delete", &.{name});
    try persist_zip_file(rt, holder);
    assert(value_module.is_boolean(removed));
    return removed;
}

//
// The keys, values, entries and their Sync forms: iterators over the
// entry map, with the file's asynchronous forms giving promises of the
// entries, as node's do.
//
pub fn archive_iterate_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try archive_this(rt, call);
    const state = field(rt, holder, "state");
    const held = held_of(call);
    const map = field(rt, holder, "entries");
    const is_file = field_is_text(rt, holder, "zipKind", "file");
    const promise_values = is_file and field_bool(rt, held, "promiseValues");
    const values = node_shared.make_array(rt);
    if (field_is_text(rt, held, "methodName", "keys")) {
        const iterator = try node_shared.call_map(rt, map, "keys", &.{});
        const names = try iterator_values(rt, iterator);
        defer runtime_state.system_allocator(rt).free(names);
        runtime_state.root_values(rt, &names);
        defer runtime_state.unroot_values(rt, &names);
        for (names) |name| {
            _ = try node_shared.array_push(rt, values, name);
        }
        return make_list_iterator(rt, state, values, false);
    }
    const iterator = try node_shared.call_map(rt, map, "entries", &.{});
    const pairs = try iterator_values(rt, iterator);
    defer runtime_state.system_allocator(rt).free(pairs);
    runtime_state.root_values(rt, &pairs);
    defer runtime_state.unroot_values(rt, &pairs);
    for (pairs) |pair| {
        const name = try node_shared.array_at(rt, pair, 0);
        var instance = try node_shared.array_at(rt, pair, 1);
        if (promise_values) {
            instance = try node_crypto.promise_resolve_value(rt, instance);
        }
        if (field_is_text(rt, held, "methodName", "values")) {
            _ = try node_shared.array_push(rt, values, instance);
        } else {
            const made_pair = node_shared.make_array(rt);
            _ = try node_shared.array_push(rt, made_pair, name);
            _ = try node_shared.array_push(rt, made_pair, instance);
            _ = try node_shared.array_push(rt, values, made_pair);
        }
    }
    const made = try make_list_iterator(rt, state, values, false);
    assert(value_module.is_object(made));
    return made;
}

//
// ZipFile.prototype[Symbol.asyncIterator]: an async iterator over the
// entries themselves.
//
pub fn archive_async_iterate_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try archive_this(rt, call);
    const state = field(rt, holder, "state");
    const map = field(rt, holder, "entries");
    const iterator = try node_shared.call_map(rt, map, "values", &.{});
    const instances = try iterator_values(rt, iterator);
    defer runtime_state.system_allocator(rt).free(instances);
    runtime_state.root_values(rt, &instances);
    defer runtime_state.unroot_values(rt, &instances);
    const values = node_shared.make_array(rt);
    for (instances) |instance| {
        _ = try node_shared.array_push(rt, values, instance);
    }
    const made = try make_list_iterator(rt, state, values, true);
    assert(value_module.is_object(made));
    return made;
}

//
// The forEach and forEachSync methods: calls the callback with each
// entry, its name and the archive, honouring thisArg. The file's
// forEach gives a promise of each entry, as node's does.
//
pub fn archive_for_each_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try archive_this(rt, call);
    const state = field(rt, holder, "state");
    const held = held_of(call);
    const callback = argument(call, 0);
    if (!is_function(callback)) {
        return throw_invalid_arg_type(rt, state, "callback", text(rt, "function"), callback);
    }
    const map = field(rt, holder, "entries");
    const iterator = try node_shared.call_map(rt, map, "entries", &.{});
    const pairs = try iterator_values(rt, iterator);
    defer runtime_state.system_allocator(rt).free(pairs);
    runtime_state.root_values(rt, &pairs);
    defer runtime_state.unroot_values(rt, &pairs);
    const is_file = field_is_text(rt, holder, "zipKind", "file");
    const promise_values = is_file and field_bool(rt, held, "promiseValues");
    for (pairs) |pair| {
        const name = try node_shared.array_at(rt, pair, 0);
        var instance = try node_shared.array_at(rt, pair, 1);
        if (promise_values) {
            instance = try node_crypto.promise_resolve_value(rt, instance);
        }
        _ = try call_value(rt, callback, argument(call, 1), &.{ instance, name, call.this });
    }
    assert(is_function(callback));
    return undefined_value;
}

//
// ZipBuffer.prototype.toBufferSync and toBuffer: the archive bytes,
// with the comment the argument names or the archive's own.
//
pub fn archive_to_buffer_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try archive_this(rt, call);
    const state = field(rt, holder, "state");
    const held = held_of(call);
    const is_async = field_bool(rt, held, "isAsync");
    var fallback = text_bytes(rt, field(rt, holder, "comment"));
    defer fallback.deinit(runtime_state.system_allocator(rt));
    var comment = try read_archive_comment(rt, state, argument(call, 0), fallback.items);
    defer comment.deinit(runtime_state.system_allocator(rt));
    const holders = try entry_holders_of(rt, holder);
    defer runtime_state.system_allocator(rt).free(holders);
    runtime_state.root_values(rt, &holders);
    defer runtime_state.unroot_values(rt, &holders);
    const archive = try write_archive_of(rt, state, holders, comment.items);
    defer runtime_state.system_allocator(rt).free(archive);
    const made = try buffer_from_bytes(rt, state, archive);
    if (is_async) {
        return node_crypto.promise_resolve_value(rt, made);
    }
    assert(value_module.is_object(made));
    return made;
}

//
// ZipFile.prototype.compactSync and compact: a compacted archive as a
// Buffer or a Readable, rewriting the file when it is writable. The
// argument is the comment string alone, as node takes it there.
//
pub fn archive_compact_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try archive_this(rt, call);
    const state = field(rt, holder, "state");
    const held = held_of(call);
    const given = argument(call, 0);
    var comment: std.ArrayList(u8) = .empty;
    defer comment.deinit(runtime_state.system_allocator(rt));
    if (given == undefined_value or given == null_value) {
        var fallback = text_bytes(rt, field(rt, holder, "comment"));
        defer fallback.deinit(runtime_state.system_allocator(rt));
        comment.appendSlice(runtime_state.system_allocator(rt), fallback.items) catch {
            out_of_memory(rt);
        };
    } else if (value_module.is_string(given)) {
        comment = text_bytes(rt, given);
    } else {
        return throw_invalid_arg_type(
            rt,
            state,
            "options.comment",
            text(rt, "string"),
            given,
        );
    }
    const holders = try entry_holders_of(rt, holder);
    defer runtime_state.system_allocator(rt).free(holders);
    runtime_state.root_values(rt, &holders);
    defer runtime_state.unroot_values(rt, &holders);
    const archive = try write_archive_of(rt, state, holders, comment.items);
    defer runtime_state.system_allocator(rt).free(archive);
    if (field_bool(rt, holder, "writable")) {
        const write_file = try node_shared.state_get(rt, state, "writeFileSync");
        const bytes = try buffer_from_bytes(rt, state, archive);
        _ = try call_value(rt, write_file, undefined_value, &.{
            field(rt, holder, "path"),
            bytes,
        });
    }
    const made = try buffer_from_bytes(rt, state, archive);
    if (field_bool(rt, held, "isAsync")) {
        return readable_from_buffer(rt, state, made);
    }
    assert(value_module.is_object(made));
    return made;
}

//
// ZipFile.prototype.stream(name): a promise of a Readable of the
// entry's decompressed content.
//
pub fn archive_stream_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try archive_this(rt, call);
    const state = field(rt, holder, "state");
    const name = try read_lookup_name(rt, state, argument(call, 0));
    const instance = lookup_entry(rt, holder, name) catch {
        const thrown = promise.take_exception(rt);
        return node_crypto.promise_reject_value(rt, thrown);
    };
    const entry_holder = try entry_holder_of(rt, state, instance, "entry");
    const content = entry_content_bytes(rt, entry_holder) catch {
        const thrown = promise.take_exception(rt);
        return node_crypto.promise_reject_value(rt, thrown);
    };
    defer runtime_state.system_allocator(rt).free(content);
    const bytes = try buffer_from_bytes(rt, state, content);
    const readable = try readable_from_buffer(rt, state, bytes);
    const made = try node_crypto.promise_resolve_value(rt, readable);
    assert(value_module.is_object(made));
    return made;
}

//
// Returns a Readable stream giving the bytes of a Buffer in one chunk,
// through Readable.from.
//
pub fn readable_from_buffer(rt: *Runtime, state: Value, bytes: Value) Thrown!Value {
    assert(value_module.is_object(bytes));
    const readable_class = try node_shared.state_get(rt, state, "Readable");
    const chunks = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, chunks, bytes);
    const made = try call_method(rt, readable_class, "from", &.{chunks});
    assert(value_module.is_object(made));
    return made;
}

//
// ZipFile.prototype.closeSync, close and the dispose methods: marks
// the file closed; closing again is allowed.
//
pub fn archive_close_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const held = held_of(call);
    if (value_module.is_object(call.this)) {
        const holders = try node_shared.state_get(rt, state, "zipHolders");
        const holder = try node_shared.call_weak_map(rt, holders, "get", &.{call.this});
        if (value_module.is_object(holder)) {
            set_field_bool(rt, holder, "closed", true);
        }
    }
    if (field_bool(rt, held, "isAsync")) {
        return node_crypto.promise_resolve_value(rt, undefined_value);
    }
    return undefined_value;
}

//
// ZipBuffer.prototype[Symbol.dispose]: clears the entries.
//
pub fn archive_dispose_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try archive_this(rt, call);
    const map = field(rt, holder, "entries");
    _ = try node_shared.call_map(rt, map, "clear", &.{});
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// ZipEntry.createSync and create: a new entry from a name and data,
// the asynchronous form giving a promise of it.
//
pub fn entry_create_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const held = held_of(call);
    const is_async = field_bool(rt, held, "isAsync");
    const holder = create_entry_holder(
        rt,
        state,
        argument(call, 0),
        argument(call, 1),
        argument(call, 2),
    ) catch {
        const thrown = promise.take_exception(rt);
        if (is_async) {
            return node_crypto.promise_reject_value(rt, thrown);
        }
        return runtime_state.throw_value(rt, thrown);
    };
    const instance = try make_entry_instance(rt, state, holder);
    if (is_async) {
        return node_crypto.promise_resolve_value(rt, instance);
    }
    assert(value_module.is_object(instance));
    return instance;
}

//
// ZipEntry.createSymlink: an entry whose content is the target path,
// with the symlink mode node forces.
//
pub fn entry_create_symlink_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    emit_zip_warning(rt, state);
    const name = try read_entry_name(rt, state, argument(call, 0), "filename");
    const target = argument(call, 1);
    if (!value_module.is_string(target)) {
        return throw_invalid_arg_type(rt, state, "target", text(rt, "string"), target);
    }
    const holder = make_record(rt);
    set_field(rt, holder, "state", state);
    set_field(rt, holder, "zipKind", text(rt, "entry"));
    set_field(rt, holder, "name", name);
    var name_bytes = text_bytes(rt, name);
    defer name_bytes.deinit(runtime_state.system_allocator(rt));
    set_field(rt, holder, "nameBuffer", try buffer_from_bytes(rt, state, name_bytes.items));
    set_field_bool(rt, holder, "isDirectory", false);
    set_field_bool(rt, holder, "isSymlink", true);
    set_field_bool(rt, holder, "streaming", false);
    try read_entry_options(rt, state, holder, argument(call, 2), false);
    var target_bytes = text_bytes(rt, target);
    defer target_bytes.deinit(runtime_state.system_allocator(rt));
    try finish_entry(rt, state, holder, target_bytes.items);
    set_field_number(rt, holder, "mode", 511);
    const instance = try make_entry_instance(rt, state, holder);
    assert(value_module.is_object(instance));
    return instance;
}

//
// ZipEntry.createStream: an entry whose content comes from an async
// iterable of chunks, gathered when the entry is serialised into an
// archive through the asynchronous path. The gathering starts here by
// queueing the source's steps, so the content is ready when a later
// archive write asks for it in the same turn order node gives.
//
pub fn entry_create_stream_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    emit_zip_warning(rt, state);
    const name = try read_entry_name(rt, state, argument(call, 0), "filename");
    const holder = make_record(rt);
    set_field(rt, holder, "state", state);
    set_field(rt, holder, "zipKind", text(rt, "entry"));
    set_field(rt, holder, "name", name);
    var name_bytes = text_bytes(rt, name);
    defer name_bytes.deinit(runtime_state.system_allocator(rt));
    set_field(rt, holder, "nameBuffer", try buffer_from_bytes(rt, state, name_bytes.items));
    set_field_bool(rt, holder, "isDirectory", name_is_directory(rt, name));
    set_field_bool(rt, holder, "isSymlink", false);
    set_field_bool(rt, holder, "streaming", true);
    set_field_bool(rt, holder, "serialized", false);
    set_field(rt, holder, "source", argument(call, 1));
    try read_entry_options(rt, state, holder, argument(call, 2), false);
    if (field_number(rt, holder, "method") == -1) {
        set_field_number(rt, holder, "method", 8);
    }
    set_field_number(rt, holder, "flags", 2056);
    set_field_number(rt, holder, "crc32", 0);
    set_field_number(rt, holder, "size", 0);
    set_field_number(rt, holder, "compressedSize", 0);
    set_field(rt, holder, "raw", try buffer_from_bytes(rt, state, &.{}));
    set_field(rt, holder, "content", try buffer_from_bytes(rt, state, &.{}));
    const instance = try make_entry_instance(rt, state, holder);
    queue_stream_gather(rt, state, holder);
    assert(value_module.is_object(instance));
    return instance;
}

//
// Queues a function on the immediate queue.
//
pub fn queue_immediate(rt: *Runtime, function_value: Value) void {
    assert(is_function(function_value));
    const set_immediate = node_shared.read_global(rt, "setImmediate") catch return;
    _ = call_value(rt, set_immediate, undefined_value, &.{function_value}) catch {
        _ = promise.take_exception(rt);
    };
}

//
// Queues the gathering of a streaming entry's source on the immediate
// queue: each step asks the source iterator for the next chunk and
// queues the following step, so synchronous work queued after it sees
// the gathered content, as node's stream reading does.
//
pub fn queue_stream_gather(rt: *Runtime, state: Value, holder: Value) void {
    assert(value_module.is_object(holder));
    const task = make_record(rt);
    set_field(rt, task, "state", state);
    set_field(rt, task, "holder", holder);
    set_field(rt, task, "chunks", node_shared.make_array(rt));
    const step = make_closure(rt, stream_gather_step, "", 0, task);
    set_field(rt, task, "step", step);
    queue_immediate(rt, step);
}

//
// One gathering step of a streaming entry: takes the source iterator
// on the first step, then each chunk, queueing the next step until
// the source ends and the content is stored on the holder.
//
pub fn stream_gather_step(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    const holder = field(rt, task, "holder");
    const state = field(rt, holder, "state");
    var iterator = field(rt, task, "iterator");
    if (iterator == undefined_value) {
        const source = field(rt, holder, "source");
        iterator = async_iterator_of(rt, source) catch {
            const thrown = promise.take_exception(rt);
            set_field(rt, holder, "gatherError", thrown);
            return undefined_value;
        };
        set_field(rt, task, "iterator", iterator);
    }
    const result = call_method(rt, iterator, "next", &.{}) catch {
        const thrown = promise.take_exception(rt);
        set_field(rt, holder, "gatherError", thrown);
        return undefined_value;
    };
    const on_value = make_closure(rt, stream_gather_value, "", 1, task);
    const on_error = make_closure(rt, stream_gather_error, "", 1, task);
    _ = try call_method(rt, result, "then", &.{ on_value, on_error });
    assert(value_module.is_object(state));
    return undefined_value;
}

//
// The source iterator of a streaming entry: its Symbol.asyncIterator,
// or its Symbol.iterator for a plain iterable, as node accepts both.
//
pub fn async_iterator_of(rt: *Runtime, source: Value) Thrown!Value {
    assert(source != undefined_value or source == undefined_value);
    if (!value_module.is_object(source)) {
        const made = try node_crypto.make_coded_error(
            rt,
            "TypeError",
            "",
            "source is not async iterable",
        );
        return runtime_state.throw_value(rt, made);
    }
    const async_key = runtime_state.well_known_symbol(rt, .async_iterator);
    const async_method = try object.get_property(rt, source, async_key);
    if (is_function(async_method)) {
        const made = try call_value(rt, async_method, source, &.{});
        assert(value_module.is_object(made));
        return made;
    }
    const sync_key = runtime_state.well_known_symbol(rt, .iterator);
    const sync_method = try object.get_property(rt, source, sync_key);
    if (is_function(sync_method)) {
        const made = try call_value(rt, sync_method, source, &.{});
        assert(value_module.is_object(made));
        return made;
    }
    const made = try node_crypto.make_coded_error(
        rt,
        "TypeError",
        "",
        "source is not async iterable",
    );
    return runtime_state.throw_value(rt, made);
}

//
// A gathered chunk arrives: stores it and queues the next step, or
// finishes the entry content when the source ends. A chunk that is
// not a Uint8Array records node's error for the archive write.
//
pub fn stream_gather_value(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    const holder = field(rt, task, "holder");
    const state = field(rt, holder, "state");
    const result = argument(call, 0);
    const done = try property(rt, result, "done");
    if (conversions.to_boolean(done)) {
        const chunks = field(rt, task, "chunks");
        const concat = try node_shared.state_get(rt, state, "bufferConcat");
        const joined = try call_value(rt, concat, undefined_value, &.{chunks});
        set_field(rt, holder, "gatheredContent", joined);
        return undefined_value;
    }
    const chunk = try property(rt, result, "value");
    if (!is_uint8_array(rt, chunk)) {
        const expected = node_shared.make_array(rt);
        array_module.append(rt, expected, text(rt, "Uint8Array"));
        _ = throw_invalid_arg_type(rt, state, "chunk", expected, chunk) catch {
            const thrown = promise.take_exception(rt);
            set_field(rt, holder, "gatherError", thrown);
            return undefined_value;
        };
        return undefined_value;
    }
    _ = try node_shared.array_push(rt, field(rt, task, "chunks"), chunk);
    queue_immediate(rt, field(rt, task, "step"));
    return undefined_value;
}

//
// Whether a value is a Uint8Array, Buffer included.
//
pub fn is_uint8_array(rt: *Runtime, value: Value) bool {
    assert(value != value_module.empty_value);
    if (!value_module.is_object(value)) {
        return false;
    }
    const constructor = node_shared.read_global(rt, "Uint8Array") catch return false;
    const operators = @import("../operators.zig");
    const made = operators.instance_of(rt, value, constructor) catch return false;
    return made;
}

//
// A gathering failure: records it for the archive write to throw.
//
pub fn stream_gather_error(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    const holder = field(rt, task, "holder");
    set_field(rt, holder, "gatherError", argument(call, 0));
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// ZipEntry.read(buffer): a generator of the archive's entries in
// central directory order, duplicates kept. Parsing waits for the
// first next, as a generator body does.
//
pub fn entry_read_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    emit_zip_warning(rt, state);
    const holder = make_record(rt);
    set_field(rt, holder, "state", state);
    set_field(rt, holder, "buffer", argument(call, 0));
    set_field_bool(rt, holder, "started", false);
    set_field_number(rt, holder, "index", 0);
    const iterator = object.create_plain_object(rt);
    const next = make_closure(rt, entry_read_next, "next", 0, holder);
    node_shared.define_data(rt, iterator, "next", next, attribute.default_data);
    set_field(rt, holder, "iterator", iterator);
    const self = make_closure(rt, list_iterator_self, "", 0, holder);
    const key = runtime_state.well_known_symbol(rt, .iterator);
    object.define_property_with_attributes(rt, iterator, key, self, attribute.default_data);
    assert(value_module.is_object(iterator));
    return iterator;
}

//
// One step of ZipEntry.read: parses on the first step, then gives
// each entry instance in turn.
//
pub fn entry_read_next(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = held_of(call);
    const state = field(rt, holder, "state");
    if (!field_bool(rt, holder, "started")) {
        set_field_bool(rt, holder, "started", true);
        const buffer = field(rt, holder, "buffer");
        if (!value_module.is_object(buffer) or !node_crypto.holds_view_bytes(rt, buffer)) {
            const expected = node_shared.make_array(rt);
            array_module.append(rt, expected, text(rt, "Buffer"));
            array_module.append(rt, expected, text(rt, "TypedArray"));
            array_module.append(rt, expected, text(rt, "DataView"));
            array_module.append(rt, expected, text(rt, "ArrayBuffer"));
            return throw_invalid_arg_type(rt, state, "buffer", expected, buffer);
        }
        var bytes = copy_view_bytes(rt, buffer).?;
        defer bytes.deinit(runtime_state.system_allocator(rt));
        const holders = try parse_archive_holders(rt, state, bytes.items);
        defer runtime_state.system_allocator(rt).free(holders);
        runtime_state.root_values(rt, &holders);
        defer runtime_state.unroot_values(rt, &holders);
        const instances = node_shared.make_array(rt);
        for (holders) |entry_holder| {
            const instance = try make_entry_instance(rt, state, entry_holder);
            _ = try node_shared.array_push(rt, instances, instance);
        }
        set_field(rt, holder, "instances", instances);
    }
    const instances = field(rt, holder, "instances");
    const count = try node_shared.array_length(rt, instances);
    const index = field_number(rt, holder, "index");
    const result = object.create_plain_object(rt);
    if (index >= @as(f64, @floatFromInt(count))) {
        node_shared.define_data(rt, result, "value", undefined_value, attribute.default_data);
        node_shared.define_data(rt, result, "done", true_value, attribute.default_data);
    } else {
        const instance = try node_shared.array_at(rt, instances, @intFromFloat(index));
        set_field_number(rt, holder, "index", index + 1);
        node_shared.define_data(rt, result, "value", instance, attribute.default_data);
        node_shared.define_data(rt, result, "done", false_value, attribute.default_data);
    }
    assert(value_module.is_object(result));
    return result;
}

//
// Makes a ZipBuffer or ZipFile instance around a holder.
//
pub fn make_archive_instance(
    rt: *Runtime,
    state: Value,
    holder: Value,
    class_name: []const u8,
) Thrown!Value {
    assert(class_name.len > 0);
    const class = try node_shared.state_get(rt, state, class_name);
    const prototype = try property(rt, class, "prototype");
    const instance = object.create_object(rt, prototype);
    const holders = try node_shared.state_get(rt, state, "zipHolders");
    _ = try node_shared.call_weak_map(rt, holders, "set", &.{ instance, holder });
    set_field(rt, holder, "instance", instance);
    assert(value_module.is_object(instance));
    return instance;
}

//
// The ZipBuffer constructor: parses the archive buffer it is given,
// duplicates collapsing to the last entry of a name.
//
pub fn zip_buffer_constructor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    emit_zip_warning(rt, state);
    if (call.new_target == undefined_value) {
        return throw_class_constructor(rt, "ExperimentalZipBuffer");
    }
    const buffer = argument(call, 0);
    if (!value_module.is_object(buffer) or !node_crypto.holds_view_bytes(rt, buffer)) {
        const expected = node_shared.make_array(rt);
        array_module.append(rt, expected, text(rt, "Buffer"));
        array_module.append(rt, expected, text(rt, "TypedArray"));
        array_module.append(rt, expected, text(rt, "DataView"));
        array_module.append(rt, expected, text(rt, "ArrayBuffer"));
        return throw_invalid_arg_type(rt, state, "buffer", expected, buffer);
    }
    var bytes = copy_view_bytes(rt, buffer).?;
    defer bytes.deinit(runtime_state.system_allocator(rt));
    const holders = try parse_archive_holders(rt, state, bytes.items);
    defer runtime_state.system_allocator(rt).free(holders);
    runtime_state.root_values(rt, &holders);
    defer runtime_state.unroot_values(rt, &holders);
    const comment = zip.archive_comment(bytes.items) catch "";
    const holder = make_record(rt);
    set_field(rt, holder, "state", state);
    set_field(rt, holder, "zipKind", text(rt, "buffer"));
    set_field_bool(rt, holder, "writable", true);
    set_field_bool(rt, holder, "closed", false);
    set_field(rt, holder, "comment", string.string_from_wtf8(rt, comment));
    set_field(rt, holder, "entries", try make_entry_map(rt));
    try fill_entry_map(rt, state, holder, holders);
    const instance = try make_archive_instance(rt, state, holder, "ZipBuffer");
    assert(value_module.is_object(instance));
    return instance;
}

//
// Throws the class constructor error node gives when a zip class is
// called without new.
//
pub fn throw_class_constructor(rt: *Runtime, class_name: []const u8) Thrown {
    assert(class_name.len > 0);
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, "Class constructor ");
    errors.append_text(rt, &message, class_name);
    errors.append_text(rt, &message, " cannot be invoked without 'new'");
    const words = string.string_from_wtf8(rt, message.items);
    const made = node_crypto.make_coded_error(rt, "TypeError", "", "error") catch {
        return runtime_state.throw_value(rt, undefined_value);
    };
    set_property(rt, made, "message", words) catch {
        return runtime_state.throw_value(rt, made);
    };
    return runtime_state.throw_value(rt, made);
}

//
// The ZipEntry and ZipFile constructors: node gives a hollow entry and
// throws for a file, as its internal constructors need their data.
//
pub fn zip_hollow_constructor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = held_of(call);
    if (call.new_target == undefined_value) {
        if (field_is_text(rt, held, "zipKind", "entry")) {
            return throw_class_constructor(rt, "ExperimentalZipEntry");
        }
        return throw_class_constructor(rt, "ExperimentalZipFile");
    }
    if (field_is_text(rt, held, "zipKind", "file")) {
        const made = try node_crypto.make_coded_error(
            rt,
            "TypeError",
            "",
            "Cannot read properties of undefined (reading 'length')",
        );
        return runtime_state.throw_value(rt, made);
    }
    const state = state_of(rt, call);
    const class = try node_shared.state_get(rt, state, "ZipEntry");
    const prototype = try property(rt, class, "prototype");
    const instance = object.create_object(rt, prototype);
    assert(value_module.is_object(instance));
    return instance;
}

//
// ZipFile.openSync and open: reads the archive file, read-only unless
// the writable option holds, with the file system's error for a
// missing file.
//
pub fn zip_file_open_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const held = held_of(call);
    const is_async = field_bool(rt, held, "isAsync");
    const made = zip_file_open_inner(rt, state, call) catch {
        const thrown = promise.take_exception(rt);
        if (is_async) {
            return node_crypto.promise_reject_value(rt, thrown);
        }
        return runtime_state.throw_value(rt, thrown);
    };
    if (is_async) {
        return node_crypto.promise_resolve_value(rt, made);
    }
    assert(value_module.is_object(made));
    return made;
}

//
// The work of ZipFile.open: reads and parses the file.
//
pub fn zip_file_open_inner(rt: *Runtime, state: Value, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(state));
    emit_zip_warning(rt, state);
    const filename = argument(call, 0);
    if (!value_module.is_string(filename)) {
        return throw_invalid_arg_type(rt, state, "filename", text(rt, "string"), filename);
    }
    const read_file = try node_shared.state_get(rt, state, "readFileSync");
    const buffer = try call_value(rt, read_file, undefined_value, &.{filename});
    var bytes = copy_view_bytes(rt, buffer).?;
    defer bytes.deinit(runtime_state.system_allocator(rt));
    const holders = try parse_archive_holders(rt, state, bytes.items);
    defer runtime_state.system_allocator(rt).free(holders);
    runtime_state.root_values(rt, &holders);
    defer runtime_state.unroot_values(rt, &holders);
    const comment = zip.archive_comment(bytes.items) catch "";
    var writable = false;
    const options = argument(call, 1);
    if (value_module.is_object(options)) {
        const given = try property(rt, options, "writable");
        writable = conversions.to_boolean(given);
    }
    const holder = make_record(rt);
    set_field(rt, holder, "state", state);
    set_field(rt, holder, "zipKind", text(rt, "file"));
    set_field_bool(rt, holder, "writable", writable);
    set_field_bool(rt, holder, "closed", false);
    set_field(rt, holder, "comment", string.string_from_wtf8(rt, comment));
    set_field(rt, holder, "entries", try make_entry_map(rt));
    set_field(rt, holder, "path", filename);
    try fill_entry_map(rt, state, holder, holders);
    const instance = try make_archive_instance(rt, state, holder, "ZipFile");
    assert(value_module.is_object(instance));
    return instance;
}

//
// Gathers the entry holders of an iterable of ZipEntry values.
//
// The values are in system memory, which the collector does not scan, so the caller makes the
// slice a root with runtime_state.root_values for as long as it uses it.
//
pub fn holders_from_iterable(
    rt: *Runtime,
    state: Value,
    entries: Value,
) Thrown![]Value {
    assert(value_module.is_object(state));
    if (!value_module.is_object(entries)) {
        const made = try node_crypto.make_coded_error(
            rt,
            "TypeError",
            "",
            "entries is not iterable",
        );
        return runtime_state.throw_value(rt, made);
    }
    const key = runtime_state.well_known_symbol(rt, .iterator);
    const method = try object.get_property(rt, entries, key);
    if (!is_function(method)) {
        const made = try node_crypto.make_coded_error(
            rt,
            "TypeError",
            "",
            "entries is not iterable",
        );
        return runtime_state.throw_value(rt, made);
    }
    const iterator = try call_value(rt, method, entries, &.{});
    const instances = try iterator_values(rt, iterator);
    defer runtime_state.system_allocator(rt).free(instances);
    runtime_state.root_values(rt, &instances);
    defer runtime_state.unroot_values(rt, &instances);
    const holders = runtime_state.system_allocator(rt).alloc(Value, instances.len) catch {
        out_of_memory(rt);
    };
    errdefer runtime_state.system_allocator(rt).free(holders);
    @memset(holders, value_module.undefined_value);
    runtime_state.root_values(rt, &holders);
    defer runtime_state.unroot_values(rt, &holders);
    for (instances, 0..) |instance, index| {
        holders[index] = try entry_holder_of(rt, state, instance, "entry");
    }
    assert(holders.len == instances.len);
    return holders;
}

//
// createZipArchiveSync(entries[, comment]): a generator of archive
// chunks, the whole archive in pieces node gives: each local entry,
// then the central directory and end record together.
//
pub fn create_zip_archive_sync_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    emit_zip_warning(rt, state);
    const holders = try holders_from_iterable(rt, state, argument(call, 0));
    defer runtime_state.system_allocator(rt).free(holders);
    runtime_state.root_values(rt, &holders);
    defer runtime_state.unroot_values(rt, &holders);
    var comment = try read_archive_comment(rt, state, argument(call, 1), "");
    defer comment.deinit(runtime_state.system_allocator(rt));
    const archive = try write_archive_of(rt, state, holders, comment.items);
    defer runtime_state.system_allocator(rt).free(archive);
    const chunks = node_shared.make_array(rt);
    var offset: usize = 0;
    for (holders) |holder| {
        var name_bytes = copy_view_bytes(rt, field(rt, holder, "nameBuffer")).?;
        defer name_bytes.deinit(runtime_state.system_allocator(rt));
        const raw_length: usize = @intFromFloat(field_number(rt, holder, "compressedSize"));
        const local_length = 30 + name_bytes.items.len + raw_length;
        const end = @min(offset + local_length, archive.len);
        const chunk = try buffer_from_bytes(rt, state, archive[offset..end]);
        _ = try node_shared.array_push(rt, chunks, chunk);
        offset = end;
    }
    if (offset < archive.len) {
        const chunk = try buffer_from_bytes(rt, state, archive[offset..]);
        _ = try node_shared.array_push(rt, chunks, chunk);
    }
    const made = try make_list_iterator(rt, state, chunks, false);
    assert(value_module.is_object(made));
    return made;
}

//
// createZipArchive(entries[, comment]): a Readable of the archive
// bytes, gathering streaming entries first through the queue.
//
pub fn create_zip_archive_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    emit_zip_warning(rt, state);
    const holders = holders_from_iterable(rt, state, argument(call, 0)) catch {
        const thrown = promise.take_exception(rt);
        return errored_readable(rt, state, thrown);
    };
    defer runtime_state.system_allocator(rt).free(holders);
    var comment = read_archive_comment(rt, state, argument(call, 1), "") catch {
        const thrown = promise.take_exception(rt);
        return errored_readable(rt, state, thrown);
    };
    defer comment.deinit(runtime_state.system_allocator(rt));
    for (holders) |holder| {
        if (field_bool(rt, holder, "streaming")) {
            const gather_error = field(rt, holder, "gatherError");
            if (gather_error != undefined_value) {
                return errored_readable(rt, state, gather_error);
            }
        }
    }
    const archive = write_archive_of(rt, state, holders, comment.items) catch {
        const thrown = promise.take_exception(rt);
        return errored_readable(rt, state, thrown);
    };
    defer runtime_state.system_allocator(rt).free(archive);
    const bytes = try buffer_from_bytes(rt, state, archive);
    const made = try readable_from_buffer(rt, state, bytes);
    assert(value_module.is_object(made));
    return made;
}

//
// Returns a Readable that errors with the given reason when read, as
// node's archive streams give their failures.
//
pub fn errored_readable(rt: *Runtime, state: Value, reason: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const readable_class = try node_shared.state_get(rt, state, "Readable");
    const holder = make_record(rt);
    set_field(rt, holder, "state", state);
    set_field(rt, holder, "reason", reason);
    const read = make_closure(rt, errored_readable_read, "read", 0, holder);
    const options = object.create_plain_object(rt);
    node_shared.define_data(rt, options, "read", read, attribute.default_data);
    const made = try function.construct(rt, readable_class, &.{options}, readable_class);
    assert(value_module.is_object(made));
    return made;
}

//
// The read of an errored Readable: destroys it with the reason.
//
pub fn errored_readable_read(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = held_of(call);
    _ = try call_method(rt, call.this, "destroy", &.{field(rt, holder, "reason")});
    assert(value_module.is_object(call.this));
    return undefined_value;
}

//
// zipFiles(files[, comment]): a Readable of an archive of the named
// files, each pair a source path and the entry name, with the mode
// and modified time of the source file, symlinks followed.
//
pub fn zip_files_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    const made = zip_files_inner(rt, state, call) catch {
        const thrown = promise.take_exception(rt);
        return errored_readable(rt, state, thrown);
    };
    assert(value_module.is_object(made));
    return made;
}

//
// The work of zipFiles: reads each source and writes the archive.
//
pub fn zip_files_inner(rt: *Runtime, state: Value, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(state));
    emit_zip_warning(rt, state);
    const files = argument(call, 0);
    if (!value_module.is_object(files)) {
        const made = try node_crypto.make_coded_error(
            rt,
            "TypeError",
            "",
            "files is not iterable",
        );
        return runtime_state.throw_value(rt, made);
    }
    const key = runtime_state.well_known_symbol(rt, .iterator);
    const method = try object.get_property(rt, files, key);
    if (!is_function(method)) {
        const made = try node_crypto.make_coded_error(
            rt,
            "TypeError",
            "",
            "files is not iterable",
        );
        return runtime_state.throw_value(rt, made);
    }
    const iterator = try call_value(rt, method, files, &.{});
    const pairs = try iterator_values(rt, iterator);
    defer runtime_state.system_allocator(rt).free(pairs);
    runtime_state.root_values(rt, &pairs);
    defer runtime_state.unroot_values(rt, &pairs);
    const holders = runtime_state.system_allocator(rt).alloc(Value, pairs.len) catch {
        out_of_memory(rt);
    };
    defer runtime_state.system_allocator(rt).free(holders);
    @memset(holders, value_module.undefined_value);
    runtime_state.root_values(rt, &holders);
    defer runtime_state.unroot_values(rt, &holders);
    const stat_sync = try node_shared.state_get(rt, state, "statSync");
    const read_file = try node_shared.state_get(rt, state, "readFileSync");
    for (pairs, 0..) |pair, index| {
        const source = try pair_at(rt, pair, 0);
        const name = try pair_at(rt, pair, 1);
        if (!value_module.is_string(source)) {
            return throw_invalid_arg_type(rt, state, "sourcePath", text(rt, "string"), source);
        }
        if (!value_module.is_string(name)) {
            return throw_invalid_arg_type(rt, state, "name", text(rt, "string"), name);
        }
        const stats = try call_value(rt, stat_sync, undefined_value, &.{source});
        const is_directory = conversions.to_boolean(
            try call_method(rt, stats, "isDirectory", &.{}),
        );
        var entry_name = name;
        if (is_directory and !name_is_directory(rt, name)) {
            var joined: errors.MessageText = .empty;
            defer joined.deinit(runtime_state.system_allocator(rt));
            errors.append_string(rt, &joined, name);
            errors.append_text(rt, &joined, "/");
            entry_name = string.string_from_wtf8(rt, joined.items);
        }
        var data: Value = try buffer_from_bytes(rt, state, &.{});
        if (!is_directory) {
            data = try call_value(rt, read_file, undefined_value, &.{source});
        }
        const options = object.create_plain_object(rt);
        const mode = try property(rt, stats, "mode");
        node_shared.define_data(rt, options, "mode", mode, attribute.default_data);
        const modified = try property(rt, stats, "mtime");
        node_shared.define_data(rt, options, "modified", modified, attribute.default_data);
        node_shared.define_data(rt, options, "method", text(rt, "deflate"), attribute.default_data);
        if (is_directory) {
            node_shared.define_data(
                rt,
                options,
                "method",
                text(rt, "store"),
                attribute.default_data,
            );
        }
        holders[index] = try create_entry_holder(rt, state, entry_name, data, options);
    }
    var comment = try read_archive_comment(rt, state, argument(call, 1), "");
    defer comment.deinit(runtime_state.system_allocator(rt));
    const archive = try write_archive_of(rt, state, holders, comment.items);
    defer runtime_state.system_allocator(rt).free(archive);
    const bytes = try buffer_from_bytes(rt, state, archive);
    const made = try readable_from_buffer(rt, state, bytes);
    assert(value_module.is_object(made));
    return made;
}

//
// Reads one member of a zipFiles pair, by index for an array or a
// string as node destructures it.
//
pub fn pair_at(rt: *Runtime, pair: Value, index: u32) Thrown!Value {
    assert(index < 2);
    if (value_module.is_string(pair)) {
        if (index < string.length_of(pair)) {
            return string.substring(rt, pair, index, index + 1);
        }
        return undefined_value;
    }
    if (!value_module.is_object(pair)) {
        return undefined_value;
    }
    const made = try node_shared.array_at(rt, pair, index);
    assert(made != undefined_value or made == undefined_value);
    return made;
}

//
// getMaxZipContentSize(): the largest content a zip entry gives.
//
pub fn get_max_zip_content_size_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    emit_zip_warning(rt, state);
    const made = field_number(rt, state, "maxZipContentSize");
    assert(made >= 0);
    return value_module.from_number(made);
}

//
// setMaxZipContentSize(size): sets that limit, with node's errors.
//
pub fn set_max_zip_content_size_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(rt, call);
    emit_zip_warning(rt, state);
    const size = argument(call, 0);
    if (!value_module.is_number(size)) {
        return throw_invalid_arg_type(rt, state, "size", text(rt, "number"), size);
    }
    const number = value_module.to_number_unchecked(size);
    if (std.math.isNan(number) or std.math.isInf(number) or @trunc(number) != number) {
        return throw_out_of_range_integer(rt, state, "size", size);
    }
    if (number < 0 or number > 9007199254740991) {
        return throw_out_of_range(
            rt,
            state,
            "size",
            ">= 0 && <= 9007199254740991",
            size,
        );
    }
    set_field_number(rt, state, "maxZipContentSize", number);
    assert(field_number(rt, state, "maxZipContentSize") == number);
    return undefined_value;
}

//
// Throws node's ERR_OUT_OF_RANGE for a value that must be an integer.
//
pub fn throw_out_of_range_integer(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    value: Value,
) Thrown {
    assert(name.len > 0);
    const constructor = node_shared.state_get(rt, state, "ERR_OUT_OF_RANGE") catch {
        return runtime_state.throw_value(rt, undefined_value);
    };
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, "The value of \"");
    errors.append_text(rt, &message, name);
    errors.append_text(rt, &message, "\" is out of range. It must be an integer. Received ");
    errors.append_value(rt, &message, value);
    const words = string.string_from_wtf8(rt, message.items);
    return node_shared.throw_node_error(rt, constructor, &.{words});
}

//
// Defines a getter on a prototype, not enumerable and configurable
// with no setter, as node's zip getters are.
//
pub fn define_zip_getter(
    rt: *Runtime,
    state: Value,
    prototype: Value,
    name: []const u8,
    comptime body: define.NativeBody,
    kind: []const u8,
) void {
    assert(name.len > 0);
    const holder = make_record(rt);
    set_field(rt, holder, "state", state);
    set_field(rt, holder, "getterName", text(rt, name));
    set_field(rt, holder, "zipKind", text(rt, kind));
    const getter = make_closure(rt, body, name, 0, holder);
    object.define_accessor_with_attributes(
        rt,
        prototype,
        define.key_of(rt, name),
        getter,
        undefined_value,
        attribute.configurable,
    );
}

//
// Defines a method on a prototype, writable and configurable and not
// enumerable, holding its dispatch fields in the closure record.
//
pub fn define_zip_method(
    rt: *Runtime,
    state: Value,
    prototype: Value,
    name: []const u8,
    length: u32,
    comptime body: define.NativeBody,
    kind: []const u8,
    is_async: bool,
) void {
    assert(name.len > 0);
    const holder = make_record(rt);
    set_field(rt, holder, "state", state);
    set_field(rt, holder, "methodName", text(rt, name));
    set_field(rt, holder, "zipKind", text(rt, kind));
    set_field_bool(rt, holder, "isAsync", is_async);
    set_field_bool(rt, holder, "raw", std.mem.startsWith(u8, name, "raw"));
    const made = make_closure(rt, body, name, length, holder);
    define.define_value(
        rt,
        prototype,
        name,
        made,
        attribute.writable | attribute.configurable,
    );
}

//
// Defines a symbol method on a prototype.
//
pub fn define_zip_symbol_method(
    rt: *Runtime,
    state: Value,
    prototype: Value,
    symbol: runtime_state.WellKnownSymbol,
    comptime body: define.NativeBody,
    kind: []const u8,
    is_async: bool,
) void {
    assert(kind.len > 0);
    const holder = make_record(rt);
    set_field(rt, holder, "state", state);
    set_field(rt, holder, "zipKind", text(rt, kind));
    set_field_bool(rt, holder, "isAsync", is_async);
    if (symbol == .iterator or symbol == .async_iterator) {
        set_field_bool(rt, holder, "raw", false);
    }
    const made = make_closure(rt, body, "", 0, holder);
    const key = runtime_state.well_known_symbol(rt, symbol);
    object.define_property_with_attributes(
        rt,
        prototype,
        key,
        made,
        attribute.writable | attribute.configurable,
    );
}

//
// Makes the ZipEntry, ZipBuffer and ZipFile classes with their
// getters, methods and statics, and holds them in the state.
//
pub fn create_zip_classes(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    const entry_class = make_zip_class(
        rt,
        state,
        "ZipEntry",
        0,
        zip_hollow_constructor_body,
        "entry",
    );
    const entry_prototype = try property(rt, entry_class, "prototype");
    const entry_getters = [_][]const u8{
        "compressed", "method",    "flags",   "crc32",  "name",
        "nameBuffer", "comment",   "size",    "compressedSize",
        "modified",   "mode",      "isSymlink", "isFile", "isDirectory",
    };
    for (entry_getters) |name| {
        define_zip_getter(rt, state, entry_prototype, name, entry_getter_body, "entry");
    }
    define_zip_method(rt, state, entry_prototype, "content", 1, entry_content_body, "entry", true);
    define_zip_content_method(rt, state, entry_prototype, "contentSync", false);
    define_zip_content_method(rt, state, entry_prototype, "contentIterator", false);
    define_zip_method(
        rt,
        state,
        entry_prototype,
        "rawContent",
        1,
        entry_content_body,
        "entry",
        true,
    );
    define_zip_content_method(rt, state, entry_prototype, "rawContentSync", true);
    define_zip_content_method(rt, state, entry_prototype, "rawContentIterator", true);
    define_zip_symbol_method(
        rt,
        state,
        entry_prototype,
        .iterator,
        entry_serialized_iterator_body,
        "entry",
        false,
    );
    define_zip_symbol_method(
        rt,
        state,
        entry_prototype,
        .async_iterator,
        entry_serialized_iterator_body,
        "entry",
        true,
    );
    define_zip_symbol_method(
        rt,
        state,
        entry_prototype,
        .dispose,
        entry_dispose_body,
        "entry",
        false,
    );
    define_zip_symbol_method(
        rt,
        state,
        entry_prototype,
        .async_dispose,
        entry_dispose_body,
        "entry",
        true,
    );
    define_zip_static(rt, state, entry_class, "read", entry_read_body, false);
    define_zip_static(rt, state, entry_class, "create", entry_create_body, true);
    define_zip_static(rt, state, entry_class, "createSync", entry_create_body, false);
    define_zip_static(rt, state, entry_class, "createStream", entry_create_stream_body, false);
    define_zip_static(rt, state, entry_class, "createSymlink", entry_create_symlink_body, false);
    set_field(rt, state, "ZipEntry", entry_class);

    const buffer_class = make_zip_class(
        rt,
        state,
        "ZipBuffer",
        1,
        zip_buffer_constructor_body,
        "buffer",
    );
    const buffer_prototype = try property(rt, buffer_class, "prototype");
    define_archive_surface(rt, state, buffer_prototype, "buffer");
    set_field(rt, state, "ZipBuffer", buffer_class);

    const file_class = make_zip_class(rt, state, "ZipFile", 0, zip_hollow_constructor_body, "file");
    const file_prototype = try property(rt, file_class, "prototype");
    define_archive_surface(rt, state, file_prototype, "file");
    define_zip_static(rt, state, file_class, "open", zip_file_open_body, true);
    define_zip_static(rt, state, file_class, "openSync", zip_file_open_body, false);
    set_field(rt, state, "ZipFile", file_class);
    assert(value_module.is_object(entry_class));
}

//
// Defines a content method of ZipEntry, marking whether it gives the
// raw bytes and whether it iterates.
//
pub fn define_zip_content_method(
    rt: *Runtime,
    state: Value,
    prototype: Value,
    name: []const u8,
    raw: bool,
) void {
    assert(name.len > 0);
    const holder = make_record(rt);
    set_field(rt, holder, "state", state);
    set_field(rt, holder, "methodName", text(rt, name));
    set_field(rt, holder, "zipKind", text(rt, "entry"));
    set_field_bool(rt, holder, "raw", raw);
    var made: Value = undefined;
    if (std.mem.endsWith(u8, name, "Iterator")) {
        made = make_closure(rt, entry_content_iterator_body, name, 1, holder);
    } else {
        made = make_closure(rt, entry_content_sync_body, name, 1, holder);
    }
    define.define_value(
        rt,
        prototype,
        name,
        made,
        attribute.writable | attribute.configurable,
    );
}

//
// Defines a static method of a zip class, length 0 as node's are.
//
pub fn define_zip_static(
    rt: *Runtime,
    state: Value,
    class: Value,
    name: []const u8,
    comptime body: define.NativeBody,
    is_async: bool,
) void {
    assert(name.len > 0);
    const holder = make_record(rt);
    set_field(rt, holder, "state", state);
    set_field(rt, holder, "methodName", text(rt, name));
    set_field_bool(rt, holder, "isAsync", is_async);
    const made = make_closure(rt, body, name, 0, holder);
    define.define_value(rt, class, name, made, attribute.writable | attribute.configurable);
}

//
// Makes one zip class: a constructor function whose prototype holds
// the surface, as node's classes give.
//
pub fn make_zip_class(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    length: u32,
    comptime body: define.NativeBody,
    kind: []const u8,
) Value {
    assert(name.len > 0);
    const holder = make_record(rt);
    set_field(rt, holder, "state", state);
    set_field(rt, holder, "zipKind", text(rt, kind));
    const prototype = object.create_plain_object(rt);
    const made = node_shared.create_class(
        rt,
        body,
        name,
        length,
        prototype,
        0,
        holder,
    );
    assert(value_module.is_object(made));
    return made;
}

//
// Defines the shared ZipBuffer and ZipFile surface on a prototype,
// with the file's asynchronous forms and extra methods.
//
pub fn define_archive_surface(
    rt: *Runtime,
    state: Value,
    prototype: Value,
    kind: []const u8,
) void {
    assert(kind.len > 0);
    const is_file = std.mem.eql(u8, kind, "file");
    define_zip_getter(rt, state, prototype, "writable", archive_getter_body, kind);
    define_zip_getter(rt, state, prototype, "comment", archive_getter_body, kind);
    define_zip_getter(rt, state, prototype, "size", archive_getter_body, kind);
    define_zip_method(rt, state, prototype, "has", 1, archive_lookup_body, kind, false);
    define_zip_method(rt, state, prototype, "get", 1, archive_lookup_body, kind, is_file);
    if (is_file) {
        define_zip_method(rt, state, prototype, "getSync", 1, archive_lookup_body, kind, false);
        define_zip_method(rt, state, prototype, "stream", 2, archive_stream_body, kind, true);
    }
    define_archive_add_method(rt, state, prototype, "addEntry", 1, kind, is_file, true);
    define_archive_add_method(rt, state, prototype, "add", 3, kind, true, false);
    if (is_file) {
        define_archive_add_method(rt, state, prototype, "addEntrySync", 1, kind, false, true);
    }
    define_archive_add_method(rt, state, prototype, "addSync", 3, kind, false, false);
    define_zip_method(rt, state, prototype, "delete", 1, archive_delete_body, kind, is_file);
    if (is_file) {
        define_zip_method(rt, state, prototype, "deleteSync", 1, archive_delete_body, kind, false);
        define_zip_method(rt, state, prototype, "compact", 1, archive_compact_body, kind, true);
        define_zip_method(
            rt,
            state,
            prototype,
            "compactSync",
            1,
            archive_compact_body,
            kind,
            false,
        );
    }
    if (!is_file) {
        define_zip_method(rt, state, prototype, "clear", 0, archive_delete_body, kind, false);
    }
    define_archive_iterate_method(rt, state, prototype, "keys", kind, false);
    define_archive_iterate_method(rt, state, prototype, "values", kind, is_file);
    if (is_file) {
        define_archive_iterate_method(rt, state, prototype, "valuesSync", kind, false);
    }
    define_archive_iterate_method(rt, state, prototype, "entries", kind, is_file);
    if (is_file) {
        define_archive_iterate_method(rt, state, prototype, "entriesSync", kind, false);
    }
    define_archive_for_each_method(rt, state, prototype, "forEach", kind, is_file);
    if (is_file) {
        define_archive_for_each_method(rt, state, prototype, "forEachSync", kind, false);
        define_zip_method(rt, state, prototype, "close", 0, archive_close_body, kind, true);
        define_zip_method(rt, state, prototype, "closeSync", 0, archive_close_body, kind, false);
    }
    if (!is_file) {
        define_zip_method(rt, state, prototype, "toBuffer", 1, archive_to_buffer_body, kind, true);
        define_zip_method(
            rt,
            state,
            prototype,
            "toBufferSync",
            1,
            archive_to_buffer_body,
            kind,
            false,
        );
    }
    define_zip_symbol_method(rt, state, prototype, .iterator, archive_iterate_body, kind, false);
    if (is_file) {
        define_zip_symbol_method(
            rt,
            state,
            prototype,
            .async_iterator,
            archive_async_iterate_body,
            kind,
            true,
        );
        define_zip_symbol_method(
            rt,
            state,
            prototype,
            .async_dispose,
            archive_close_body,
            kind,
            true,
        );
        define_zip_symbol_method(rt, state, prototype, .dispose, archive_close_body, kind, false);
    } else {
        define_zip_symbol_method(rt, state, prototype, .dispose, archive_dispose_body, kind, false);
    }
    define_zip_tag(rt, state, prototype, kind);
}

//
// Defines the Symbol.toStringTag getter of a zip archive class.
//
pub fn define_zip_tag(rt: *Runtime, state: Value, prototype: Value, kind: []const u8) void {
    assert(kind.len > 0);
    const holder = make_record(rt);
    set_field(rt, holder, "state", state);
    if (std.mem.eql(u8, kind, "file")) {
        set_field(rt, holder, "tag", text(rt, "ZipFile"));
    } else {
        set_field(rt, holder, "tag", text(rt, "ZipBuffer"));
    }
    const getter = make_closure(rt, zip_tag_body, "get [Symbol.toStringTag]", 0, holder);
    const key = runtime_state.well_known_symbol(rt, .to_string_tag);
    object.define_accessor_with_attributes(
        rt,
        prototype,
        key,
        getter,
        undefined_value,
        attribute.configurable,
    );
}

//
// The Symbol.toStringTag getter of a zip archive class.
//
pub fn zip_tag_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = held_of(call);
    const made = field(rt, holder, "tag");
    assert(value_module.is_string(made));
    return made;
}

//
// Defines an add method, marking whether it takes an entry and
// whether it is asynchronous.
//
pub fn define_archive_add_method(
    rt: *Runtime,
    state: Value,
    prototype: Value,
    name: []const u8,
    length: u32,
    kind: []const u8,
    is_async: bool,
    takes_entry: bool,
) void {
    assert(name.len > 0);
    const holder = make_record(rt);
    set_field(rt, holder, "state", state);
    set_field(rt, holder, "methodName", text(rt, name));
    set_field(rt, holder, "zipKind", text(rt, kind));
    set_field_bool(rt, holder, "isAsync", is_async);
    set_field_bool(rt, holder, "takesEntry", takes_entry);
    const made = make_closure(rt, archive_add_body, name, length, holder);
    define.define_value(
        rt,
        prototype,
        name,
        made,
        attribute.writable | attribute.configurable,
    );
}

//
// Defines an iteration method, marking whether its values are
// promises of entries.
//
pub fn define_archive_iterate_method(
    rt: *Runtime,
    state: Value,
    prototype: Value,
    name: []const u8,
    kind: []const u8,
    promise_values: bool,
) void {
    assert(name.len > 0);
    const holder = make_record(rt);
    set_field(rt, holder, "state", state);
    var method_name = name;
    if (std.mem.endsWith(u8, name, "Sync")) {
        method_name = name[0 .. name.len - 4];
    }
    set_field(rt, holder, "methodName", text(rt, method_name));
    set_field(rt, holder, "zipKind", text(rt, kind));
    set_field_bool(rt, holder, "promiseValues", promise_values);
    const made = make_closure(rt, archive_iterate_body, name, 0, holder);
    define.define_value(
        rt,
        prototype,
        name,
        made,
        attribute.writable | attribute.configurable,
    );
}

//
// Defines a forEach method, marking whether its entries are promises.
//
pub fn define_archive_for_each_method(
    rt: *Runtime,
    state: Value,
    prototype: Value,
    name: []const u8,
    kind: []const u8,
    promise_values: bool,
) void {
    assert(name.len > 0);
    const holder = make_record(rt);
    set_field(rt, holder, "state", state);
    set_field(rt, holder, "methodName", text(rt, name));
    set_field(rt, holder, "zipKind", text(rt, kind));
    set_field_bool(rt, holder, "promiseValues", promise_values);
    const made = make_closure(rt, archive_for_each_body, name, 2, holder);
    define.define_value(
        rt,
        prototype,
        name,
        made,
        attribute.writable | attribute.configurable,
    );
}

test {
    _ = @import("node-zlib.test.zig");
}
