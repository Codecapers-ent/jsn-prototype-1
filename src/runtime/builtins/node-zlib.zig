//
// node:zlib's module object, translated from the end of node v26's lib/zlib.js: crc32 and
// crc32c, the stream classes, the convenience methods made by createConvenienceMethod, the
// create<Class> factories made by createProperty, the constants and codes objects and the ZIP
// archive API behind its experimental warning. The streams, the buffer helpers and the classes
// themselves are lib/zlib.js's earlier functions, translated in node-zlib-stream.zig over the
// binding in node-zlib-binding.zig; the ZIP archive API is node-zip.zig. node-modules.zig
// evaluates the module by calling evaluate_zlib here.
//
// Two of zlib.js's own additions are left out, as docs/zlib.md records: the deprecated zlib
// constants copied onto the module object ("These should be considered deprecated", the Z_
// and mode names beside zlib.constants), and the legacy jsref accessor on the binding's Zlib
// prototype, which zlib.js calls "not public API".
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const node_modules = @import("node-modules.zig");
const node_shared = @import("node-shared.zig");
const node_zip = @import("node-zip.zig");
const object = @import("../object.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const value_module = @import("../value.zig");
const zlib_stream = @import("node-zlib-stream.zig");
const binding = @import("node-zlib-binding.zig");
const u = @import("node-undici-shared.zig");
const constants_module = @import("node-zlib-constants.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const attribute = property_table.attribute;
const null_value = value_module.null_value;
const undefined_value = value_module.undefined_value;

//
// The names node:zlib exports besides the default export, in the order the default export
// object holds them: module.exports' own keys, then the ones ObjectDefineProperties adds.
//
// The names of the brotli and zstd classes, methods and factories, and of the ZIP archive API,
// are labels in these tables, so loading node:zlib names none of them: the linker keeps
// brotli's and zstd's code only for a program that names one (node-zlib-binding.zig's
// kept_names, node-zip.zig's zstd_codes).
//
pub const export_names = [_][]const u8{
    "crc32", "crc32c", "Deflate", "Inflate", "Gzip", "Gunzip",
    "DeflateRaw", "InflateRaw", "Unzip", runtime_state.label("BrotliCompress"),
    runtime_state.label("BrotliDecompress"), runtime_state.label("ZstdCompress"), runtime_state.label("ZstdDecompress"), "deflate",
    "deflateSync", "gzip", "gzipSync", "deflateRaw", "deflateRawSync",
    "unzip", "unzipSync", "inflate", "inflateSync", "gunzip", "gunzipSync",
    "inflateRaw", "inflateRawSync", runtime_state.label("brotliCompress"), runtime_state.label("brotliCompressSync"),
    runtime_state.label("brotliDecompress"), runtime_state.label("brotliDecompressSync"), runtime_state.label("zstdCompress"),
    runtime_state.label("zstdCompressSync"), runtime_state.label("zstdDecompress"), runtime_state.label("zstdDecompressSync"),
    "createDeflate", "createInflate", "createDeflateRaw",
    "createInflateRaw", "createGzip", "createGunzip", "createUnzip",
    runtime_state.label("createBrotliCompress"), runtime_state.label("createBrotliDecompress"), runtime_state.label("createZstdCompress"),
    runtime_state.label("createZstdDecompress"), "constants", "codes", runtime_state.label("ZipEntry"), runtime_state.label("ZipFile"),
    runtime_state.label("ZipBuffer"), runtime_state.label("createZipArchive"), runtime_state.label("createZipArchiveSync"), runtime_state.label("zipFiles"),
    "getMaxZipContentSize", "setMaxZipContentSize",
};

//
// One convenience method of module.exports: its name, the class it makes and whether it is the
// synchronous form, as createConvenienceMethod(ctor, sync) takes them, in module.exports' order.
//
pub const ConvenienceMethod = struct {
    //
    // The method's name on module.exports, such as deflateSync.
    //
    name: []const u8,

    //
    // The stream mode of the class it makes, as node_zlib.cc numbers them.
    //
    mode: i32,

    //
    // Whether it is syncBufferWrapper, rather than asyncBufferWrapper.
    //
    sync: bool,
};

//
// module.exports' convenience methods, in its order.
//
pub const convenience_methods = [_]ConvenienceMethod{
    .{ .name = "deflate", .mode = binding.mode.deflate, .sync = false },
    .{ .name = "deflateSync", .mode = binding.mode.deflate, .sync = true },
    .{ .name = "gzip", .mode = binding.mode.gzip, .sync = false },
    .{ .name = "gzipSync", .mode = binding.mode.gzip, .sync = true },
    .{ .name = "deflateRaw", .mode = binding.mode.deflateraw, .sync = false },
    .{ .name = "deflateRawSync", .mode = binding.mode.deflateraw, .sync = true },
    .{ .name = "unzip", .mode = binding.mode.unzip, .sync = false },
    .{ .name = "unzipSync", .mode = binding.mode.unzip, .sync = true },
    .{ .name = "inflate", .mode = binding.mode.inflate, .sync = false },
    .{ .name = "inflateSync", .mode = binding.mode.inflate, .sync = true },
    .{ .name = "gunzip", .mode = binding.mode.gunzip, .sync = false },
    .{ .name = "gunzipSync", .mode = binding.mode.gunzip, .sync = true },
    .{ .name = "inflateRaw", .mode = binding.mode.inflateraw, .sync = false },
    .{ .name = "inflateRawSync", .mode = binding.mode.inflateraw, .sync = true },
    .{ .name = runtime_state.label("brotliCompress"), .mode = binding.mode.brotli_encode, .sync = false },
    .{ .name = runtime_state.label("brotliCompressSync"), .mode = binding.mode.brotli_encode, .sync = true },
    .{ .name = runtime_state.label("brotliDecompress"), .mode = binding.mode.brotli_decode, .sync = false },
    .{ .name = runtime_state.label("brotliDecompressSync"), .mode = binding.mode.brotli_decode, .sync = true },
    .{ .name = runtime_state.label("zstdCompress"), .mode = binding.mode.zstd_compress, .sync = false },
    .{ .name = runtime_state.label("zstdCompressSync"), .mode = binding.mode.zstd_compress, .sync = true },
    .{ .name = runtime_state.label("zstdDecompress"), .mode = binding.mode.zstd_decompress, .sync = false },
    .{ .name = runtime_state.label("zstdDecompressSync"), .mode = binding.mode.zstd_decompress, .sync = true },
};

//
// The classes module.exports holds, in its order, which are also the classes createProperty
// makes factories for, in ObjectDefineProperties' order.
//
pub const class_names = [_][]const u8{
    "Deflate", "Inflate", "Gzip", "Gunzip", "DeflateRaw", "InflateRaw",
    "Unzip", runtime_state.label("BrotliCompress"), runtime_state.label("BrotliDecompress"), runtime_state.label("ZstdCompress"),
    runtime_state.label("ZstdDecompress"),
};

//
// The classes ObjectDefineProperties gives a create<Class> factory, in its order.
//
pub const factory_classes = [_][]const u8{
    "Deflate", "Inflate", "DeflateRaw", "InflateRaw", "Gzip", "Gunzip",
    "Unzip", runtime_state.label("BrotliCompress"), runtime_state.label("BrotliDecompress"), runtime_state.label("ZstdCompress"),
    runtime_state.label("ZstdDecompress"),
};

//
// zlib.js's `codes`: each result code's name and value, before the loop that maps each value
// back to its name.
//
pub const code_entries = [_]struct { name: []const u8, value: i32 }{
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

//
// Makes `codes` as zlib.js does: an ordinary object holding each name and value, then, for each
// of its keys, the value as a key holding the name, frozen.
//
pub fn make_codes(rt: *Runtime) Thrown!Value {
    const made = object.create_plain_object(rt);
    for (code_entries) |entry| {
        try object.set_property(rt, made, define.key_of(rt, entry.name), value_module.from_number(@floatFromInt(entry.value)));
    }
    const keys = try u.call(rt, try u.global(rt, "Object"), "keys", &.{made});
    const count = try u.length_of(rt, keys);
    var position: u64 = 0;
    while (position < count) : (position += 1) {
        const key = try u.at(rt, keys, position);
        const code = try object.get_property(rt, made, try conversions.to_property_key(rt, key));
        try object.set_property(rt, made, try conversions.to_property_key(rt, code), key);
    }
    _ = try u.call(rt, try u.global(rt, "Object"), "freeze", &.{made});
    return made;
}

//
// Makes the constants object as internalBinding('constants').zlib gives it: a null-prototype
// object holding every constant as a non-writable, enumerable, non-configurable property.
//
pub fn make_constants(rt: *Runtime) Value {
    const made = object.create_object(rt, null_value);
    for (constants_module.constants_table) |constant| {
        node_shared.define_data(rt, made, constant.name, value_module.from_number(constant.value), attribute.enumerable);
    }
    return made;
}

//
// The held record of a convenience method or a factory: the module's state and the stream mode
// of the class it makes.
//
fn make_held(rt: *Runtime, state: Value, stream_mode: i32) Thrown!Value {
    const held = object.create_plain_object(rt);
    try object.set_property(rt, held, define.key_of(rt, "state"), state);
    try object.set_property(rt, held, define.key_of(rt, "mode"), value_module.from_number(@floatFromInt(stream_mode)));
    return held;
}

//
// Reads a held record's state and stream mode.
//
fn held_of(rt: *Runtime, call: *const NativeCall) Thrown!struct { state: Value, mode: i32 } {
    const held = node_shared.state_of(call);
    const state = try object.get_property(rt, held, define.key_of(rt, "state"));
    const mode = try object.get_property(rt, held, define.key_of(rt, "mode"));
    return .{ .state = state, .mode = @intFromFloat(u.num(mode)) };
}

//
// syncBufferWrapper(buffer, opts), as createConvenienceMethod(ctor, true) returns it.
//
fn sync_buffer_wrapper_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = try held_of(rt, call);
    return zlib_stream.sync_buffer_wrapper(rt, held.state, held.mode, argument(call, 0), argument(call, 1));
}

//
// asyncBufferWrapper(buffer, opts, callback), as createConvenienceMethod(ctor, false) returns
// it, with withPledgedSrcSize and finishInOneWrite false for zstdCompress.
//
fn async_buffer_wrapper_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = try held_of(rt, call);
    return zlib_stream.async_buffer_wrapper(rt, held.state, held.mode, argument(call, 0), argument(call, 1), argument(call, 2));
}

//
// The function createProperty(ctor) makes, named create<Class> by assignFunctionName:
// function(options) { return new ctor(options); }.
//
fn factory_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = try held_of(rt, call);
    const class = try zlib_stream.class_of_mode(rt, held.state, held.mode);
    return @import("../function.zig").construct(rt, class, &.{argument(call, 0)}, class);
}

//
// crc32(data, value = 0).
//
fn crc32_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return zlib_stream.crc_wrapper(rt, node_shared.state_of(call), argument(call, 0), argument(call, 1), "crc32");
}

//
// crc32c(data, value = 0).
//
fn crc32c_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return zlib_stream.crc_wrapper(rt, node_shared.state_of(call), argument(call, 0), argument(call, 1), "crc32c");
}

//
// The stream mode of a class name.
//
fn mode_of_class(name: []const u8) i32 {
    inline for (zlib_stream.zlib_classes ++ zlib_stream.brotli_and_zstd_classes) |class| {
        if (std.mem.eql(u8, class.name, name)) return class.mode;
    }
    unreachable;
}

//
// Evaluates node:zlib: takes what zlib.js requires from its dependencies into the state, makes
// the classes, and builds module.exports in zlib.js's order.
//
pub fn evaluate_zlib(rt: *Runtime, index: u64) Thrown!void {
    const state = node_shared.make_state(rt);
    const error_names = [_][]const u8{
        "ERR_BROTLI_INVALID_PARAM", "ERR_BUFFER_TOO_LARGE", "ERR_INVALID_ARG_TYPE",
        "ERR_OUT_OF_RANGE", "ERR_TRAILING_JUNK_AFTER_STREAM_END", "ERR_ZSTD_INVALID_PARAM",
        "ERR_INVALID_ARG_VALUE", "ERR_INVALID_THIS", "ERR_ILLEGAL_CONSTRUCTOR",
        "ERR_MISSING_ARGS", "genericNodeError", "validateBoolean", "validateFunction",
        "validateUint32",
    };
    for (error_names) |name| {
        node_shared.state_set(rt, state, name, try node_modules.dependency_export(rt, index, 0, name));
    }
    const buffer = try node_modules.dependency_export(rt, index, 1, "Buffer");
    node_shared.state_set(rt, state, "Buffer", buffer);
    node_shared.state_set(rt, state, "bufferConcat", try object.get_property(rt, buffer, define.key_of(rt, "concat")));
    for ([_][]const u8{ "Transform", "Readable", "finished" }) |name| {
        node_shared.state_set(rt, state, name, try node_modules.dependency_export(rt, index, 2, name));
    }
    for ([_][]const u8{ "readFileSync", "writeFileSync", "statSync", "existsSync" }) |name| {
        node_shared.state_set(rt, state, name, try node_modules.dependency_export(rt, index, 3, name));
    }
    node_shared.state_set(rt, state, "process", try node_modules.dependency_export(rt, index, 4, "default"));
    node_shared.state_set(rt, state, "utilTypes", try node_modules.dependency_export(rt, index, 5, "default"));
    node_shared.state_set(rt, state, "syncScratchBuffer", undefined_value);
    try zlib_stream.create_zlib_stream_classes(rt, state);
    try node_zip.create_zip_classes(rt, state);

    const made = object.create_plain_object(rt);
    node_shared.define_data(rt, made, "crc32", node_shared.make_plain_function(rt, crc32_body, "crc32", 1, state), attribute.default_data);
    node_shared.define_data(rt, made, "crc32c", node_shared.make_plain_function(rt, crc32c_body, "crc32c", 1, state), attribute.default_data);
    for (class_names) |name| {
        node_shared.define_data(rt, made, name, try node_shared.state_get(rt, state, name), attribute.default_data);
    }
    for (convenience_methods) |method| {
        const held = try make_held(rt, state, method.mode);
        const wrapper = if (method.sync)
            node_shared.make_plain_function(rt, sync_buffer_wrapper_body, "syncBufferWrapper", 2, held)
        else
            node_shared.make_plain_function(rt, async_buffer_wrapper_body, "asyncBufferWrapper", 3, held);
        node_shared.define_data(rt, made, method.name, wrapper, attribute.default_data);
    }
    for (factory_classes) |name| {
        const held = try make_held(rt, state, mode_of_class(name));
        var factory_name: [40]u8 = undefined;
        const written = std.fmt.bufPrint(&factory_name, "create{s}", .{name}) catch unreachable;
        const factory = node_shared.make_plain_function(rt, factory_body, written, 1, held);
        node_shared.define_data(rt, made, written, factory, attribute.enumerable | attribute.configurable);
    }
    node_shared.define_data(rt, made, "constants", make_constants(rt), attribute.enumerable);
    node_shared.define_data(rt, made, "codes", try make_codes(rt), attribute.enumerable);
    try node_zip.define_zip_exports(rt, state, made);

    try node_modules.set_export(rt, index, "default", made);
    for (export_names) |name| {
        try node_modules.set_export(rt, index, name, try object.get_property(rt, made, define.key_of(rt, name)));
    }
    assert(value_module.is_object(made));
}

test {
    _ = @import("node-zlib.test.zig");
}
