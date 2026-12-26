//
// Implements what node's internalBinding('icu') gives TextDecoder, getConverter and
// decode, from src/node_i18n.cc's ConverterObject::Create and ConverterObject::Decode,
// with the UTF-16BE and UTF-16LE converters they open from ICU ported from ICU's
// common/ucnv_u16.cpp, and the parts of ucnv_toUnicode in common/ucnv.cpp and of the
// callbacks in ucnv_err.cpp and ucnv_cb.cpp those converters reach.
//
// jsn holds no ICU data, so ucnv_open here opens only the two UTF-16 converters, which
// need none. Every other encoding node's full ICU opens, such as gb18030, big5,
// shift_jis, euc-jp, iso-2022-jp and euc-kr, fails to open, as ICU fails for a name it
// does not know, and TextDecoder throws ERR_ENCODING_NOT_SUPPORTED for it, as
// docs/scope.md says. The parts of ucnv_toUnicode only other converters reach are left out:
// the replay of bytes an m:n extension table held back (preToU), which the UTF-16
// converters never use, and the offsets, which node never asks for.
//
// node-encoding.zig calls get_converter and decode here. docs/encoding.md explains how
// TextDecoder is built.
//

const std = @import("std");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const native_resource = @import("../native-resource.zig");
const node_encoding_util = @import("node-encoding-util.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const attribute = property_table.attribute;
const undefined_value = value_module.undefined_value;

//
// ConverterObject's flags, as node_i18n.h numbers them: the decode flags TextDecoder
// passes, and the two the converter keeps for itself.
//
pub const flags_flush: u32 = 0x1;
pub const flags_fatal: u32 = 0x2;
pub const flags_ignore_bom: u32 = 0x4;
pub const flags_unicode: u32 = 0x8;
pub const flags_bom_seen: u32 = 0x10;

//
// The ICU error codes the UTF-16 converters and ucnv_toUnicode set, with their ICU names.
//
pub const ErrorCode = enum {
    zero_error,
    illegal_char_found,
    truncated_char_found,
    buffer_overflow_error,
};

//
// Returns whether `code` is a failure, as U_FAILURE checks.
//
pub fn failed(code: ErrorCode) bool {
    return code != .zero_error;
}

//
// What a UTF-16 UConverter keeps between calls of ucnv_toUnicode, for one of the two byte
// orders, with the flags node's ConverterObject keeps beside it.
//
pub const Converter = struct {
    //
    // Whether the converter reads UTF-16BE, and otherwise UTF-16LE.
    //
    big_endian: bool,
    //
    // Whether its to-Unicode callback is UCNV_TO_U_CALLBACK_STOP, which node sets for a
    // fatal decoder, and otherwise ICU's default, UCNV_TO_U_CALLBACK_SUBSTITUTE.
    //
    stop_on_error: bool,
    //
    // ConverterObject's flags_: those TextDecoder made it with, CONVERTER_FLAGS_UNICODE and
    // CONVERTER_FLAGS_BOM_SEEN.
    //
    flags: u32,
    //
    // toUnicodeStatus: 0, or 0x100 with a byte of a code unit whose other byte came in an
    // earlier buffer, after an unmatched lead surrogate.
    //
    to_unicode_status: u32 = 0,
    //
    // toUBytes and toULength: the bytes of a code unit or surrogate pair not finished yet.
    //
    to_u_bytes: [8]u8 = @splat(0),
    to_u_length: u32 = 0,
    //
    // invalidCharLength: how many bytes the last callback was given.
    //
    invalid_char_length: u32 = 0,
    //
    // UCharErrorBuffer and UCharErrorBufferLength: output that did not fit the target.
    //
    uchar_error_buffer: [2]u16 = @splat(0),
    uchar_error_length: u32 = 0,
    //
    // mode: 8 for the plain UTF-16BE and UTF-16LE converters, which handle no BOM.
    //
    mode: u32 = 8,
};

//
// The arguments of one call of a converter's toUnicode function, as UConverterToUnicodeArgs
// holds them without offsets: the bytes from `source` to their end, the units written into
// `target` up to `target_limit`, and whether this is the last call.
//
pub const ToUnicodeArgs = struct {
    converter: *Converter,
    flush: bool,
    bytes: []const u8,
    source: usize,
    target: []u16,
    written: usize,
};

//
// Opens a converter for `label` with `flags`, as ConverterObject::Create calls ucnv_open,
// or returns null when ucnv_open fails, for any name but utf-16be and utf-16le. A fatal
// converter stops at an error, as Create sets UCNV_TO_U_CALLBACK_STOP. The
// ConverterObject constructor then marks a UTF-16 converter as a Unicode one.
//
pub fn open(label: []const u8, flags: u32) ?Converter {
    var big_endian: bool = undefined;
    if (std.ascii.eqlIgnoreCase(label, "utf-16be")) {
        big_endian = true;
    } else if (std.ascii.eqlIgnoreCase(label, "utf-16le")) {
        big_endian = false;
    } else {
        return null;
    }
    const fatal = (flags & flags_fatal) == flags_fatal;
    return .{ .big_endian = big_endian, .stop_on_error = fatal, .flags = flags | flags_unicode };
}

//
// Reads the code unit of bytes `first` and `second`, in the converter's byte order.
//
pub fn unit_of(converter: *const Converter, first: u8, second: u8) u16 {
    if (converter.big_endian) {
        return (@as(u16, first) << 8) | second;
    }
    return (@as(u16, second) << 8) | first;
}

//
// Writes the two bytes of code unit `unit` into `bytes`, in the converter's byte order.
//
pub fn store_unit(converter: *const Converter, unit: u16, bytes: *[8]u8) void {
    if (converter.big_endian) {
        bytes[0] = @intCast(unit >> 8);
        bytes[1] = @truncate(unit);
    } else {
        bytes[0] = @truncate(unit);
        bytes[1] = @intCast(unit >> 8);
    }
}

//
// Returns whether `unit` is no surrogate, as U16_IS_SINGLE checks.
//
pub fn is_single(unit: u16) bool {
    return (unit & 0xf800) != 0xd800;
}

//
// Returns whether `unit` is a lead surrogate, as U16_IS_SURROGATE_LEAD checks.
//
pub fn is_lead(unit: u16) bool {
    return (unit & 0x400) == 0;
}

//
// Returns whether `unit` is a trail surrogate, as U16_IS_TRAIL checks.
//
pub fn is_trail(unit: u16) bool {
    return (unit & 0xfc00) == 0xdc00;
}

//
// Writes `unit` into the target, as a converter writes `*target++=c`.
//
pub fn put(args: *ToUnicodeArgs, unit: u16) void {
    assert(args.written < args.target.len);
    args.target[args.written] = unit;
    args.written += 1;
}

//
// The toUnicode function of the UTF-16BE and UTF-16LE converters, _UTF16BEToUnicodeWithOffsets
// and _UTF16LEToUnicodeWithOffsets of ucnv_u16.cpp, which differ only in byte order, without
// offsets: finishes the code unit or pair an earlier buffer left, copies complete units, and
// keeps an unfinished unit or pair in toUBytes, reporting an unmatched surrogate as
// U_ILLEGAL_CHAR_FOUND with its bytes in toUBytes.
//
pub fn to_unicode(args: *ToUnicodeArgs, error_code: *ErrorCode) void {
    const cnv = args.converter;
    assert(cnv.mode >= 8);
    var source = args.source;
    var length: usize = args.bytes.len - source;
    if (length == 0 and cnv.to_unicode_status == 0) {
        return;
    }
    if (args.written >= args.target.len) {
        error_code.* = .buffer_overflow_error;
        return;
    }
    var target_capacity: usize = args.target.len - args.written;
    var c: u16 = 0;
    var trail: u16 = 0;
    var count: usize = undefined;
    if (cnv.to_unicode_status != 0) {
        cnv.to_u_bytes[0] = @truncate(cnv.to_unicode_status);
        cnv.to_u_length = 1;
        cnv.to_unicode_status = 0;
    }
    count = cnv.to_u_length;
    if (count != 0) {
        const p = &cnv.to_u_bytes;
        while (true) {
            assert(source < args.bytes.len);
            p[count] = args.bytes[source];
            count += 1;
            source += 1;
            length -= 1;
            if (count == 2) {
                c = unit_of(cnv, p[0], p[1]);
                if (is_single(c)) {
                    put(args, c);
                    target_capacity -= 1;
                    count = 0;
                    c = 0;
                    break;
                } else if (is_lead(c)) {
                    c = 0;
                } else {
                    break;
                }
            } else if (count == 4) {
                c = unit_of(cnv, p[0], p[1]);
                trail = unit_of(cnv, p[2], p[3]);
                if (is_trail(trail)) {
                    put(args, c);
                    if (target_capacity >= 2) {
                        put(args, trail);
                        target_capacity -= 2;
                    } else {
                        target_capacity = 0;
                        cnv.uchar_error_buffer[0] = trail;
                        cnv.uchar_error_length = 1;
                        error_code.* = .buffer_overflow_error;
                    }
                    count = 0;
                    c = 0;
                    break;
                } else {
                    error_code.* = .illegal_char_found;
                    // ICU subtracts the current byte's place from the start of the input,
                    // so this is never true: the third byte always goes into
                    // toUnicodeStatus and only the fourth is backed out, and the next call
                    // reads the third back first, as backing out both bytes would.
                    const backed: isize = @as(isize, @intCast(args.source)) - @as(isize, @intCast(source));
                    if (backed >= 2) {
                        source -= 2;
                    } else {
                        cnv.to_unicode_status = 0x100 | @as(u32, p[2]);
                        source -= 1;
                    }
                    cnv.to_u_length = 2;
                    args.source = source;
                    return;
                }
            }
            if (length == 0) {
                break;
            }
        }
        cnv.to_u_length = @intCast(count);
    }
    count = 2 * target_capacity;
    if (count > length) {
        count = length & ~@as(usize, 1);
    }
    if (c == 0 and count > 0) {
        length -= count;
        count >>= 1;
        target_capacity -= count;
        while (true) {
            c = unit_of(cnv, args.bytes[source], args.bytes[source + 1]);
            source += 2;
            if (is_single(c)) {
                put(args, c);
            } else if (is_lead(c) and count >= 2 and is_trail(unit_of(cnv, args.bytes[source], args.bytes[source + 1]))) {
                trail = unit_of(cnv, args.bytes[source], args.bytes[source + 1]);
                source += 2;
                count -= 1;
                put(args, c);
                put(args, trail);
            } else {
                break;
            }
            count -= 1;
            if (count == 0) {
                break;
            }
        }
        if (count == 0) {
            c = 0;
        } else {
            length += 2 * (count - 1);
            target_capacity += count;
        }
    }
    if (c != 0) {
        store_unit(cnv, c, &cnv.to_u_bytes);
        cnv.to_u_length = 2;
        if (is_lead(c)) {
            if (length >= 2) {
                trail = unit_of(cnv, args.bytes[source], args.bytes[source + 1]);
                if (is_trail(trail)) {
                    source += 2;
                    length -= 2;
                    put(args, c);
                    cnv.uchar_error_buffer[0] = trail;
                    cnv.uchar_error_length = 1;
                    cnv.to_u_length = 0;
                    error_code.* = .buffer_overflow_error;
                } else {
                    error_code.* = .illegal_char_found;
                }
            }
        } else {
            error_code.* = .illegal_char_found;
        }
    }
    if (!failed(error_code.*)) {
        if (length > 0) {
            if (target_capacity == 0) {
                error_code.* = .buffer_overflow_error;
            } else {
                assert(length == 1);
                cnv.to_u_bytes[cnv.to_u_length] = args.bytes[source];
                cnv.to_u_length += 1;
                source += 1;
            }
        }
    }
    args.source = source;
}

//
// Writes `units` into the target, keeping what does not fit in UCharErrorBuffer with
// U_BUFFER_OVERFLOW_ERROR, as ucnv_toUWriteUChars does for a callback's output.
//
pub fn write_uchars(args: *ToUnicodeArgs, units: []const u16, error_code: *ErrorCode) void {
    if (failed(error_code.*)) {
        return;
    }
    var at: usize = 0;
    while (at < units.len and args.written < args.target.len) : (at += 1) {
        put(args, units[at]);
    }
    if (at < units.len) {
        const cnv = args.converter;
        while (at < units.len) : (at += 1) {
            cnv.uchar_error_buffer[cnv.uchar_error_length] = units[at];
            cnv.uchar_error_length += 1;
        }
        error_code.* = .buffer_overflow_error;
    }
}

//
// The to-Unicode callback, called with the bytes of an illegal or truncated sequence:
// UCNV_TO_U_CALLBACK_STOP leaves the error as it is, and UCNV_TO_U_CALLBACK_SUBSTITUTE
// clears it and writes the substitute, U+FFFD, as ucnv_cbToUWriteSub writes it for a
// converter whose subChar1 ucnv_setSubstChars set to 0.
//
pub fn call_back(args: *ToUnicodeArgs, error_code: *ErrorCode) void {
    if (args.converter.stop_on_error) {
        return;
    }
    error_code.* = .zero_error;
    write_uchars(args, &.{0xfffd}, error_code);
}

//
// Resets the converter's to-Unicode state, as _reset with UCNV_RESET_TO_UNICODE does and
// _UTF16BEReset and _UTF16LEReset then set mode 8 again.
//
pub fn reset_to_unicode(cnv: *Converter) void {
    cnv.to_unicode_status = 0;
    cnv.mode = 0;
    cnv.to_u_length = 0;
    cnv.invalid_char_length = 0;
    cnv.uchar_error_length = 0;
    cnv.mode = 8;
}

//
// _toUnicodeWithCallback of ucnv.cpp, without offsets and replay: runs the converter, then
// at the end of the input of a flush reports a truncated sequence left in toUBytes, calls
// the callback for each illegal or truncated sequence, and resets the converter once it
// has seen the end of a flushed input.
//
pub fn to_unicode_with_callback(args: *ToUnicodeArgs, error_code: *ErrorCode) void {
    const cnv = args.converter;
    var converter_saw_end_of_input = false;
    var called_callback = false;
    while (true) {
        if (!failed(error_code.*)) {
            to_unicode(args, error_code);
            converter_saw_end_of_input = !failed(error_code.*) and args.flush and
                args.source == args.bytes.len and cnv.to_u_length == 0;
        } else {
            converter_saw_end_of_input = false;
        }
        called_callback = false;
        while (true) {
            if (!failed(error_code.*)) {
                if (args.source < args.bytes.len) {
                    break;
                } else if (args.flush and cnv.to_u_length > 0) {
                    error_code.* = .truncated_char_found;
                    called_callback = false;
                } else {
                    if (args.flush) {
                        if (!converter_saw_end_of_input) {
                            break;
                        }
                        reset_to_unicode(cnv);
                    }
                    return;
                }
            }
            if (called_callback or error_code.* == .buffer_overflow_error) {
                return;
            }
            cnv.invalid_char_length = cnv.to_u_length;
            cnv.to_u_length = 0;
            call_back(args, error_code);
            called_callback = true;
        }
    }
}

//
// ucnv_toUnicode without offsets: writes out what an earlier call kept in UCharErrorBuffer,
// returns at once when there is no new input and no flush, and otherwise converts.
//
pub fn convert(cnv: *Converter, target: []u16, bytes: []const u8, flush: bool, error_code: *ErrorCode) usize {
    var args: ToUnicodeArgs = .{
        .converter = cnv,
        .flush = flush,
        .bytes = bytes,
        .source = 0,
        .target = target,
        .written = 0,
    };
    if (cnv.uchar_error_length > 0) {
        const kept = cnv.uchar_error_buffer;
        const kept_length = cnv.uchar_error_length;
        cnv.uchar_error_length = 0;
        write_uchars(&args, kept[0..kept_length], error_code);
        if (failed(error_code.*)) {
            return args.written;
        }
    }
    if (!flush and bytes.len == 0) {
        return args.written;
    }
    to_unicode_with_callback(&args, error_code);
    return args.written;
}

//
// How many bytes the converter holds that it has not converted yet, as
// ucnv_toUCountPending counts them for a converter with no replay.
//
pub fn count_pending(cnv: *const Converter) usize {
    return cnv.to_u_length;
}

//
// Resets the converter in both directions, as Converter::reset calls ucnv_reset. Its
// callbacks ignore the reset, and the from-Unicode state is one TextDecoder never uses.
//
pub fn reset(cnv: *Converter) void {
    reset_to_unicode(cnv);
}

//
// Throws a TypeError with node's code and message, as node's C++ THROW_ERR_* macros make
// one: a plain error of that kind with a code property, not one of node's JavaScript
// error classes.
//
pub fn throw_coded(rt: *Runtime, kind: errors.ErrorKind, code: []const u8, message: []const u8) Thrown {
    const made = errors.create_error(rt, kind, message);
    node_shared.define_data(rt, made, "code", node_shared.text_value(rt, code), attribute.default_data);
    return runtime_state.throw_value(rt, made);
}

//
// Makes the Converter class whose instance template ConverterObject::Create instantiates:
// a function named Converter made from a FunctionTemplate with no callback, so a call
// returns undefined and `new` returns the new object, and returns its prototype.
//
pub fn create_converter_prototype(rt: *Runtime) Value {
    const converter = node_shared.make_plain_function(rt, converter_body, "Converter", 0, node_shared.make_state(rt));
    const prototype = object.get_property(rt, converter, runtime_state.name_value(rt, .prototype)) catch {
        runtime_state.fatal(rt, "Fatal: a native module could not read a prototype.");
    };
    assert(value_module.is_object(prototype));
    return prototype;
}

//
// The Converter function, whose template has no callback: it does nothing.
//
pub fn converter_body(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    return node_shared.finish_construct(made, undefined_value);
}

//
// getConverter(label, flags): ConverterObject::Create. Makes a Converter instance with
// `prototype`, whose state the WeakMap `converters` keeps for it, or returns undefined
// when ucnv_open fails.
//
pub fn get_converter(rt: *Runtime, converters: Value, prototype: Value, label: []const u8, flags: u32) Thrown!Value {
    const opened = open(label, flags) orelse return undefined_value;
    const handle = object.create_object(rt, prototype);
    const resource = native_resource.create(rt, Converter, opened);
    _ = try node_shared.call_weak_map(rt, converters, "set", &.{ handle, resource });
    return handle;
}

//
// Returns the converter state the WeakMap `converters` keeps for `handle`.
//
pub fn converter_of(rt: *Runtime, converters: Value, handle: Value) Thrown!*Converter {
    const resource = try node_shared.call_weak_map(rt, converters, "get", &.{handle});
    return native_resource.get(Converter, resource).?;
}

//
// decode(converter, input, flags, encoding): ConverterObject::Decode. Converts the bytes
// of `input`, an ArrayBuffer, a SharedArrayBuffer or a view, with a target as large as
// node allocates, drops a BOM that starts the stream unless the decoder ignores BOMs, and
// on a flush resets the converter and forgets the BOM. A conversion that fails, as a
// fatal converter's does at an error, throws ERR_ENCODING_INVALID_ENCODED_DATA naming
// `encoding`.
//
pub fn decode(
    rt: *Runtime,
    converters: Value,
    handle: Value,
    input: Value,
    flags: u32,
    encoding: []const u8,
) Thrown!Value {
    const converter = try converter_of(rt, converters, handle);
    const bytes = try input_bytes(rt, input);
    const flush = (flags & flags_flush) == flags_flush;
    const pending: usize = if (flush) count_pending(converter) else 0;
    const limit: usize = 2 * 2 * (if (!flush) bytes.len else @max(bytes.len, pending));
    const gpa = runtime_state.system_allocator(rt);
    const result = gpa.alloc(u16, limit) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    defer gpa.free(result);
    defer if (flush) {
        converter.flags &= ~flags_bom_seen;
        reset(converter);
    };
    var error_code: ErrorCode = .zero_error;
    const written = convert(converter, result, bytes, flush, &error_code);
    if (!failed(error_code)) {
        var omit_initial_bom = false;
        if (limit > 0) {
            if (written > 0 and (converter.flags & flags_unicode) != 0 and
                (converter.flags & flags_ignore_bom) == 0 and (converter.flags & flags_bom_seen) == 0)
            {
                if (result[0] == 0xfeff) {
                    omit_initial_bom = true;
                }
                converter.flags |= flags_bom_seen;
            }
        }
        const beginning: usize = if (omit_initial_bom) 1 else 0;
        return string.string_from_utf16(rt, result[beginning..written]);
    }
    var message: errors.MessageText = .empty;
    defer message.deinit(gpa);
    errors.append_text(rt, &message, "The encoded data was not valid for encoding ");
    errors.append_text(rt, &message, encoding);
    return throw_coded(rt, .type_error, "ERR_ENCODING_INVALID_ENCODED_DATA", message.items);
}

//
// Returns the bytes of `input` as Decode reads them through ArrayBufferViewContents, or
// throws the ERR_INVALID_ARG_TYPE node's C++ throws for anything but an ArrayBuffer, a
// SharedArrayBuffer or an ArrayBufferView.
//
pub fn input_bytes(rt: *Runtime, input: Value) Thrown![]const u8 {
    if (node_encoding_util.buffer_bytes(input)) |bytes| {
        return bytes;
    }
    return throw_coded(
        rt,
        .type_error,
        "ERR_INVALID_ARG_TYPE",
        "The \"input\" argument must be an instance of SharedArrayBuffer, ArrayBuffer or ArrayBufferView.",
    );
}

test {
    _ = @import("node-i18n.test.zig");
}
