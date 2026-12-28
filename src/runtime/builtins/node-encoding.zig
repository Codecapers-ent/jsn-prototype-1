//
// Implements node:internal/encoding in Zig, a translation of node's
// lib/internal/encoding.js: the TextEncoder and TextDecoder classes of the WHATWG Encoding
// Standard, getEncodingFromLabel and getUtf8Decoder. What encoding.js calls in C++ is in
// node-encoding-binding.zig (internalBinding('encoding_binding')) and node-i18n.zig
// (internalBinding('icu')); the single-byte decoders and the UTF-8 streaming helpers are
// the modules node:internal/encoding/single-byte and node:internal/encoding/util.
//
// node is built with ICU, so hasIntl is true and encoding.js takes its ICU branches.
// jsn's ICU binding opens only the UTF-16 converters, so TextDecoder throws
// ERR_ENCODING_NOT_SUPPORTED for the other encodings node's full ICU reads, such as
// gb18030, big5 and shift_jis, as docs/scope.md says. Two further departures: TextEncoder's
// private #encoding is kept in a WeakMap only this file reaches, which gives the same brand
// checks and messages as V8's private fields, and #encode writes a short string into a
// fresh array directly rather than through the shared scratch buffer, which nothing can see.
//
// node:internal/globals/encoding defines the TextEncoder and TextDecoder globals from this
// module's exports, as node's bootstrap exposes them. node-modules.zig evaluates both
// modules by calling evaluate_encoding and evaluate_globals_encoding here.
// docs/node-modules.md explains how native modules work, and docs/encoding.md how
// TextEncoder and TextDecoder are built.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const node_encoding_binding = @import("node-encoding-binding.zig");
const node_encoding_util = @import("node-encoding-util.zig");
const node_i18n = @import("node-i18n.zig");
const node_modules = @import("node-modules.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const symbol = @import("../symbol.zig");
const symbol_builtins = @import("symbol.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const attribute = property_table.attribute;
const undefined_value = value_module.undefined_value;
const null_value = value_module.null_value;

//
// The flags encoding.js passes the ICU converter, CONVERTER_FLAGS_FLUSH, _FATAL and
// _IGNORE_BOM.
//
pub const converter_flags_flush: u32 = node_i18n.flags_flush;
pub const converter_flags_fatal: u32 = node_i18n.flags_fatal;
pub const converter_flags_ignore_bom: u32 = node_i18n.flags_ignore_bom;

//
// The longest string #encode writes through encodeInto, kSmallEncodeLength.
//
pub const small_encode_length: usize = 32;

//
// encoding.js's map of labels to encodings, in its order, from the WHATWG Encoding
// Standard's table of encodings and labels.
//
pub const encodings = [_][2][]const u8{
    .{ "unicode-1-1-utf-8", "utf-8" },
    .{ "unicode11utf8", "utf-8" },
    .{ "unicode20utf8", "utf-8" },
    .{ "utf8", "utf-8" },
    .{ "utf-8", "utf-8" },
    .{ "x-unicode20utf8", "utf-8" },
    .{ "866", "ibm866" },
    .{ "cp866", "ibm866" },
    .{ "csibm866", "ibm866" },
    .{ "ibm866", "ibm866" },
    .{ "csisolatin2", "iso-8859-2" },
    .{ "iso-8859-2", "iso-8859-2" },
    .{ "iso-ir-101", "iso-8859-2" },
    .{ "iso8859-2", "iso-8859-2" },
    .{ "iso88592", "iso-8859-2" },
    .{ "iso_8859-2", "iso-8859-2" },
    .{ "iso_8859-2:1987", "iso-8859-2" },
    .{ "l2", "iso-8859-2" },
    .{ "latin2", "iso-8859-2" },
    .{ "csisolatin3", "iso-8859-3" },
    .{ "iso-8859-3", "iso-8859-3" },
    .{ "iso-ir-109", "iso-8859-3" },
    .{ "iso8859-3", "iso-8859-3" },
    .{ "iso88593", "iso-8859-3" },
    .{ "iso_8859-3", "iso-8859-3" },
    .{ "iso_8859-3:1988", "iso-8859-3" },
    .{ "l3", "iso-8859-3" },
    .{ "latin3", "iso-8859-3" },
    .{ "csisolatin4", "iso-8859-4" },
    .{ "iso-8859-4", "iso-8859-4" },
    .{ "iso-ir-110", "iso-8859-4" },
    .{ "iso8859-4", "iso-8859-4" },
    .{ "iso88594", "iso-8859-4" },
    .{ "iso_8859-4", "iso-8859-4" },
    .{ "iso_8859-4:1988", "iso-8859-4" },
    .{ "l4", "iso-8859-4" },
    .{ "latin4", "iso-8859-4" },
    .{ "csisolatincyrillic", "iso-8859-5" },
    .{ "cyrillic", "iso-8859-5" },
    .{ "iso-8859-5", "iso-8859-5" },
    .{ "iso-ir-144", "iso-8859-5" },
    .{ "iso8859-5", "iso-8859-5" },
    .{ "iso88595", "iso-8859-5" },
    .{ "iso_8859-5", "iso-8859-5" },
    .{ "iso_8859-5:1988", "iso-8859-5" },
    .{ "arabic", "iso-8859-6" },
    .{ "asmo-708", "iso-8859-6" },
    .{ "csiso88596e", "iso-8859-6" },
    .{ "csiso88596i", "iso-8859-6" },
    .{ "csisolatinarabic", "iso-8859-6" },
    .{ "ecma-114", "iso-8859-6" },
    .{ "iso-8859-6", "iso-8859-6" },
    .{ "iso-8859-6-e", "iso-8859-6" },
    .{ "iso-8859-6-i", "iso-8859-6" },
    .{ "iso-ir-127", "iso-8859-6" },
    .{ "iso8859-6", "iso-8859-6" },
    .{ "iso88596", "iso-8859-6" },
    .{ "iso_8859-6", "iso-8859-6" },
    .{ "iso_8859-6:1987", "iso-8859-6" },
    .{ "csisolatingreek", "iso-8859-7" },
    .{ "ecma-118", "iso-8859-7" },
    .{ "elot_928", "iso-8859-7" },
    .{ "greek", "iso-8859-7" },
    .{ "greek8", "iso-8859-7" },
    .{ "iso-8859-7", "iso-8859-7" },
    .{ "iso-ir-126", "iso-8859-7" },
    .{ "iso8859-7", "iso-8859-7" },
    .{ "iso88597", "iso-8859-7" },
    .{ "iso_8859-7", "iso-8859-7" },
    .{ "iso_8859-7:1987", "iso-8859-7" },
    .{ "sun_eu_greek", "iso-8859-7" },
    .{ "csiso88598e", "iso-8859-8" },
    .{ "csisolatinhebrew", "iso-8859-8" },
    .{ "hebrew", "iso-8859-8" },
    .{ "iso-8859-8", "iso-8859-8" },
    .{ "iso-8859-8-e", "iso-8859-8" },
    .{ "iso-ir-138", "iso-8859-8" },
    .{ "iso8859-8", "iso-8859-8" },
    .{ "iso88598", "iso-8859-8" },
    .{ "iso_8859-8", "iso-8859-8" },
    .{ "iso_8859-8:1988", "iso-8859-8" },
    .{ "visual", "iso-8859-8" },
    .{ "csiso88598i", "iso-8859-8-i" },
    .{ "iso-8859-8-i", "iso-8859-8-i" },
    .{ "logical", "iso-8859-8-i" },
    .{ "csisolatin6", "iso-8859-10" },
    .{ "iso-8859-10", "iso-8859-10" },
    .{ "iso-ir-157", "iso-8859-10" },
    .{ "iso8859-10", "iso-8859-10" },
    .{ "iso885910", "iso-8859-10" },
    .{ "l6", "iso-8859-10" },
    .{ "latin6", "iso-8859-10" },
    .{ "iso-8859-13", "iso-8859-13" },
    .{ "iso8859-13", "iso-8859-13" },
    .{ "iso885913", "iso-8859-13" },
    .{ "iso-8859-14", "iso-8859-14" },
    .{ "iso8859-14", "iso-8859-14" },
    .{ "iso885914", "iso-8859-14" },
    .{ "csisolatin9", "iso-8859-15" },
    .{ "iso-8859-15", "iso-8859-15" },
    .{ "iso8859-15", "iso-8859-15" },
    .{ "iso885915", "iso-8859-15" },
    .{ "iso_8859-15", "iso-8859-15" },
    .{ "l9", "iso-8859-15" },
    .{ "iso-8859-16", "iso-8859-16" },
    .{ "cskoi8r", "koi8-r" },
    .{ "koi", "koi8-r" },
    .{ "koi8", "koi8-r" },
    .{ "koi8-r", "koi8-r" },
    .{ "koi8_r", "koi8-r" },
    .{ "koi8-ru", "koi8-u" },
    .{ "koi8-u", "koi8-u" },
    .{ "csmacintosh", "macintosh" },
    .{ "mac", "macintosh" },
    .{ "macintosh", "macintosh" },
    .{ "x-mac-roman", "macintosh" },
    .{ "dos-874", "windows-874" },
    .{ "iso-8859-11", "windows-874" },
    .{ "iso8859-11", "windows-874" },
    .{ "iso885911", "windows-874" },
    .{ "tis-620", "windows-874" },
    .{ "windows-874", "windows-874" },
    .{ "cp1250", "windows-1250" },
    .{ "windows-1250", "windows-1250" },
    .{ "x-cp1250", "windows-1250" },
    .{ "cp1251", "windows-1251" },
    .{ "windows-1251", "windows-1251" },
    .{ "x-cp1251", "windows-1251" },
    .{ "ansi_x3.4-1968", "windows-1252" },
    .{ "ascii", "windows-1252" },
    .{ "cp1252", "windows-1252" },
    .{ "cp819", "windows-1252" },
    .{ "csisolatin1", "windows-1252" },
    .{ "ibm819", "windows-1252" },
    .{ "iso-8859-1", "windows-1252" },
    .{ "iso-ir-100", "windows-1252" },
    .{ "iso8859-1", "windows-1252" },
    .{ "iso88591", "windows-1252" },
    .{ "iso_8859-1", "windows-1252" },
    .{ "iso_8859-1:1987", "windows-1252" },
    .{ "l1", "windows-1252" },
    .{ "latin1", "windows-1252" },
    .{ "us-ascii", "windows-1252" },
    .{ "windows-1252", "windows-1252" },
    .{ "x-cp1252", "windows-1252" },
    .{ "cp1253", "windows-1253" },
    .{ "windows-1253", "windows-1253" },
    .{ "x-cp1253", "windows-1253" },
    .{ "cp1254", "windows-1254" },
    .{ "csisolatin5", "windows-1254" },
    .{ "iso-8859-9", "windows-1254" },
    .{ "iso-ir-148", "windows-1254" },
    .{ "iso8859-9", "windows-1254" },
    .{ "iso88599", "windows-1254" },
    .{ "iso_8859-9", "windows-1254" },
    .{ "iso_8859-9:1989", "windows-1254" },
    .{ "l5", "windows-1254" },
    .{ "latin5", "windows-1254" },
    .{ "windows-1254", "windows-1254" },
    .{ "x-cp1254", "windows-1254" },
    .{ "cp1255", "windows-1255" },
    .{ "windows-1255", "windows-1255" },
    .{ "x-cp1255", "windows-1255" },
    .{ "cp1256", "windows-1256" },
    .{ "windows-1256", "windows-1256" },
    .{ "x-cp1256", "windows-1256" },
    .{ "cp1257", "windows-1257" },
    .{ "windows-1257", "windows-1257" },
    .{ "x-cp1257", "windows-1257" },
    .{ "cp1258", "windows-1258" },
    .{ "windows-1258", "windows-1258" },
    .{ "x-cp1258", "windows-1258" },
    .{ "x-mac-cyrillic", "x-mac-cyrillic" },
    .{ "x-mac-ukrainian", "x-mac-cyrillic" },
    .{ "chinese", "gbk" },
    .{ "csgb2312", "gbk" },
    .{ "csiso58gb231280", "gbk" },
    .{ "gb2312", "gbk" },
    .{ "gb_2312", "gbk" },
    .{ "gb_2312-80", "gbk" },
    .{ "gbk", "gbk" },
    .{ "iso-ir-58", "gbk" },
    .{ "x-gbk", "gbk" },
    .{ "gb18030", "gb18030" },
    .{ "big5", "big5" },
    .{ "big5-hkscs", "big5" },
    .{ "cn-big5", "big5" },
    .{ "csbig5", "big5" },
    .{ "x-x-big5", "big5" },
    .{ "cseucpkdfmtjapanese", "euc-jp" },
    .{ "euc-jp", "euc-jp" },
    .{ "x-euc-jp", "euc-jp" },
    .{ "csiso2022jp", "iso-2022-jp" },
    .{ "iso-2022-jp", "iso-2022-jp" },
    .{ "csshiftjis", "shift_jis" },
    .{ "ms932", "shift_jis" },
    .{ "ms_kanji", "shift_jis" },
    .{ "shift-jis", "shift_jis" },
    .{ "shift_jis", "shift_jis" },
    .{ "sjis", "shift_jis" },
    .{ "windows-31j", "shift_jis" },
    .{ "x-sjis", "shift_jis" },
    .{ "cseuckr", "euc-kr" },
    .{ "csksc56011987", "euc-kr" },
    .{ "euc-kr", "euc-kr" },
    .{ "iso-ir-149", "euc-kr" },
    .{ "korean", "euc-kr" },
    .{ "ks_c_5601-1987", "euc-kr" },
    .{ "ks_c_5601-1989", "euc-kr" },
    .{ "ksc5601", "euc-kr" },
    .{ "ksc_5601", "euc-kr" },
    .{ "windows-949", "euc-kr" },
    .{ "csiso2022kr", "replacement" },
    .{ "hz-gb-2312", "replacement" },
    .{ "iso-2022-cn", "replacement" },
    .{ "iso-2022-cn-ext", "replacement" },
    .{ "iso-2022-kr", "replacement" },
    .{ "replacement", "replacement" },
    .{ "unicodefffe", "utf-16be" },
    .{ "utf-16be", "utf-16be" },
    .{ "csunicode", "utf-16le" },
    .{ "iso-10646-ucs-2", "utf-16le" },
    .{ "ucs-2", "utf-16le" },
    .{ "unicode", "utf-16le" },
    .{ "unicodefeff", "utf-16le" },
    .{ "utf-16le", "utf-16le" },
    .{ "utf-16", "utf-16le" },
    .{ "x-user-defined", "x-user-defined" },
};

//
// The symbols encoding.js keeps a TextDecoder's state under, in the order it makes them,
// with their descriptions.
//
pub const decoder_symbols = [_][2][]const u8{
    .{ "kSingleByte", "single-byte" },
    .{ "kHandle", "handle" },
    .{ "kFlags", "flags" },
    .{ "kEncoding", "encoding" },
    .{ "kDecoder", "decoder" },
    .{ "kChunk", "chunk" },
    .{ "kFatal", "kFatal" },
    .{ "kUTF8FastPath", "kUTF8FastPath" },
    .{ "kIgnoreBOM", "kIgnoreBOM" },
};

//
// The exports encoding.js takes from node:internal/errors and node:internal/validators,
// which jsn's node:internal/errors holds, its second dependency.
//
pub const error_imports = [_][]const u8{
    "ERR_ENCODING_NOT_SUPPORTED",          "ERR_INVALID_ARG_TYPE",
    "ERR_INVALID_THIS",                    "validateString",
    "validateObject",                      "kValidateObjectAllowObjectsAndNull",
    "inspect",
};

//
// Fills node:internal/encoding's exports in the order encoding.js exported them:
// getEncodingFromLabel, getUtf8Decoder, TextDecoder and TextEncoder. The dependencies are
// node:internal/buffer, node:internal/errors, node:internal/encoding/single-byte,
// node:internal/encoding/util and node:internal/util/types, in that order.
//
pub fn evaluate_encoding(rt: *Runtime, index: u64) Thrown!void {
    const state = try make_module_state(rt, index);
    const encoder = try create_text_encoder_class(rt, state);
    node_shared.state_set(rt, state, "TextEncoder", encoder);
    const decoder = try create_text_decoder_class(rt, state);
    node_shared.state_set(rt, state, "TextDecoder", decoder);
    const from_label = node_shared.make_plain_function(rt, get_encoding_from_label_body, "getEncodingFromLabel", 1, state);
    const utf8_decoder = node_shared.make_plain_function(rt, get_utf8_decoder_body, "getUtf8Decoder", 0, state);
    try node_modules.set_export(rt, index, "getEncodingFromLabel", from_label);
    try node_modules.set_export(rt, index, "getUtf8Decoder", utf8_decoder);
    try node_modules.set_export(rt, index, "TextDecoder", decoder);
    try node_modules.set_export(rt, index, "TextEncoder", encoder);
}

//
// Defines the TextEncoder and TextDecoder globals from node:internal/encoding, its one
// dependency, writable, not enumerable and configurable, as node's bootstrap exposes them
// with exposeLazyInterfaces. The module exports nothing itself.
//
pub fn evaluate_globals_encoding(rt: *Runtime, index: u64) Thrown!void {
    const encoder = try node_modules.dependency_export(rt, index, 0, "TextEncoder");
    const decoder = try node_modules.dependency_export(rt, index, 0, "TextDecoder");
    node_shared.define_global(rt, "TextEncoder", encoder, false);
    node_shared.define_global(rt, "TextDecoder", decoder, false);
}

//
// Makes the module's shared state: the imports, the symbols, the WeakMaps that hold each
// TextEncoder's brand and each converter's state, the Converter prototype the ICU binding
// gives its converters, Uint8Array as primordials hold it, the empty FastBuffer `empty`,
// and Symbol.for('nodejs.util.inspect.custom'), internal/util's customInspectSymbol.
//
pub fn make_module_state(rt: *Runtime, index: u64) Thrown!Value {
    const state = node_shared.make_state(rt);
    const fast_buffer = try node_modules.dependency_export(rt, index, 0, "FastBuffer");
    node_shared.state_set(rt, state, "FastBuffer", fast_buffer);
    for (error_imports) |name| {
        node_shared.state_set(rt, state, name, try node_modules.dependency_export(rt, index, 1, name));
    }
    for ([_][]const u8{ "isSinglebyteEncoding", "createSinglebyteDecoder" }) |name| {
        node_shared.state_set(rt, state, name, try node_modules.dependency_export(rt, index, 2, name));
    }
    for ([_][]const u8{ "unfinishedBytesUtf8", "mergePrefixUtf8" }) |name| {
        node_shared.state_set(rt, state, name, try node_modules.dependency_export(rt, index, 3, name));
    }
    for ([_][]const u8{ "isAnyArrayBuffer", "isArrayBufferView", "isUint8Array" }) |name| {
        node_shared.state_set(rt, state, name, try node_modules.dependency_export(rt, index, 4, name));
    }
    for (decoder_symbols) |entry| {
        node_shared.state_set(rt, state, entry[0], symbol.create_symbol(rt, node_shared.text_value(rt, entry[1])));
    }
    node_shared.state_set(rt, state, "kBOMSeen", symbol.create_symbol(rt, node_shared.text_value(rt, "BOM seen")));
    node_shared.state_set(rt, state, "encoders", try node_shared.make_weak_map(rt));
    node_shared.state_set(rt, state, "converters", try node_shared.make_weak_map(rt));
    node_shared.state_set(rt, state, "Converter", node_i18n.create_converter_prototype(rt));
    const prototype = runtime_state.intrinsic(rt, .uint8_array_prototype);
    node_shared.state_set(rt, state, "Uint8Array", try node_shared.property(rt, prototype, "constructor"));
    node_shared.state_set(rt, state, "empty", try function.construct(rt, fast_buffer, &.{}, fast_buffer));
    const inspect_key = string.string_from_latin1(rt, "nodejs.util.inspect.custom");
    node_shared.state_set(rt, state, "customInspectSymbol", symbol_builtins.registered_symbol(rt, inspect_key));
    node_shared.state_set(rt, state, "utf8Decoder", undefined_value);
    return state;
}

//
// Returns `target[key]` for a property key value, symbols included, as a member read does.
//
pub fn get_key(rt: *Runtime, target: Value, key: Value) Thrown!Value {
    return conversions.get_value_property(rt, target, key);
}

//
// Assigns `target[key] = value`, as an assignment does.
//
pub fn set_key(rt: *Runtime, target: Value, key: Value, value: Value) Thrown!void {
    try object.set_property(rt, target, key, value);
}

//
// Returns `this[symbol]` for the decoder symbol the state holds under `name`.
//
pub fn get_slot(rt: *Runtime, state: Value, this: Value, name: []const u8) Thrown!Value {
    return get_key(rt, this, try node_shared.state_get(rt, state, name));
}

//
// Assigns `this[symbol] = value` for the decoder symbol the state holds under `name`.
//
pub fn set_slot(rt: *Runtime, state: Value, this: Value, name: []const u8, value: Value) Thrown!void {
    try set_key(rt, this, try node_shared.state_get(rt, state, name), value);
}

//
// Calls the function the state holds under `name` with `arguments` and no receiver, as
// encoding.js calls its imports.
//
pub fn call_import(rt: *Runtime, state: Value, name: []const u8, arguments: []const Value) Thrown!Value {
    return function.call(rt, try node_shared.state_get(rt, state, name), undefined_value, arguments);
}

//
// Throws one of node's errors the state holds under `name`, made with `arguments`.
//
pub fn throw_error(rt: *Runtime, state: Value, name: []const u8, arguments: []const Value) Thrown {
    return node_shared.throw_node_error(rt, try node_shared.state_get(rt, state, name), arguments);
}

//
// Defines a method under a symbol key, as a class body or an object literal defines a
// computed method: named after the symbol's description in brackets, writable, not
// enumerable and configurable, holding the shared state in its first slot.
//
pub fn define_symbol_method(
    rt: *Runtime,
    state: Value,
    target: Value,
    key: Value,
    comptime body: define.NativeBody,
    name: []const u8,
    length: u32,
) void {
    const made = define.create_function(rt, body, node_shared.text_value(rt, name), length);
    define.slots_of(made)[0] = state;
    object.define_property_with_attributes(rt, target, key, made, attribute.writable | attribute.configurable);
}

// --------------------------------------------------------------------------------------
// getEncodingFromLabel
// --------------------------------------------------------------------------------------

//
// Returns whether `unit` is one of the spaces trimAsciiWhitespace removes: tab, line
// feed, form feed, carriage return and space.
//
pub fn is_ascii_whitespace(unit: u16) bool {
    return unit == 0x09 or unit == 0x0a or unit == 0x0c or unit == 0x0d or unit == 0x20;
}

//
// trimAsciiWhitespace(label): `label` without the ASCII whitespace at its start and end,
// as encoding.js trims it by hand because String.prototype.trim also removes other
// spaces.
//
pub fn trim_ascii_whitespace(rt: *Runtime, label: Value) Value {
    const units = string.units_of(rt, label);
    var s: usize = 0;
    var e: usize = string.units_length(units);
    while (s < e and is_ascii_whitespace(string.unit_at(units, s))) {
        s += 1;
    }
    while (e > s and is_ascii_whitespace(string.unit_at(units, e - 1))) {
        e -= 1;
    }
    return string.substring(rt, label, @intCast(s), @intCast(e));
}

//
// Returns the encoding the map gives the string value `label`, or null when the map has
// no such label, as `encodings.get(label)` reads it.
//
pub fn lookup_label(rt: *Runtime, label: Value) ?[]const u8 {
    assert(value_module.is_string(label));
    const units = string.units_of(rt, label);
    const length = string.units_length(units);
    for (encodings) |entry| {
        if (entry[0].len != length) {
            continue;
        }
        var same = true;
        for (entry[0], 0..) |byte, at| {
            if (string.unit_at(units, at) != byte) {
                same = false;
                break;
            }
        }
        if (same) {
            return entry[1];
        }
    }
    return null;
}

//
// getEncodingFromLabel(label): the encoding the map gives `label`, or else the one it gives
// `label.toLowerCase()` with its ASCII whitespace trimmed, or null when neither is a label,
// for undefined. `label` is a string, as TextDecoder gives it.
//
pub fn get_encoding_from_label(rt: *Runtime, label: Value) Thrown!?[]const u8 {
    if (value_module.is_string(label)) {
        if (lookup_label(rt, label)) |enc| {
            return enc;
        }
    }
    const lowered = try node_shared.call_method(rt, label, "toLowerCase", &.{});
    if (!value_module.is_string(lowered)) {
        return null;
    }
    return lookup_label(rt, trim_ascii_whitespace(rt, lowered));
}

//
// The getEncodingFromLabel export: the encoding's name, or undefined.
//
pub fn get_encoding_from_label_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const enc = try get_encoding_from_label(rt, argument(call, 0));
    const result = if (enc) |name| node_shared.text_value(rt, name) else undefined_value;
    return node_shared.finish_construct(made, result);
}

// --------------------------------------------------------------------------------------
// TextEncoder
// --------------------------------------------------------------------------------------

//
// Makes the TextEncoder class as encoding.js's class body and its ObjectDefineProperties
// make it: the encoding getter, encode, encodeInto and the inspect method, the first three
// then made enumerable, and Symbol.toStringTag.
//
pub fn create_text_encoder_class(rt: *Runtime, state: Value) Thrown!Value {
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    const prototype = object.create_object(rt, object_prototype);
    const constructor = node_shared.create_class(rt, construct_text_encoder, "TextEncoder", 0, prototype, 0, state);
    node_shared.define_accessor_on(rt, prototype, "encoding", encoder_encoding_getter, null, state, true);
    node_shared.define_kept_method(rt, prototype, "encode", encode_body, 0, state, true, @src());
    node_shared.define_kept_method(rt, prototype, "encodeInto", encode_into_body, 2, state, true, @src());
    const inspect_key = try node_shared.state_get(rt, state, "customInspectSymbol");
    define_symbol_method(rt, state, prototype, inspect_key, encoder_inspect_body, "[nodejs.util.inspect.custom]", 2);
    node_shared.define_tag(rt, prototype, "TextEncoder");
    return constructor;
}

//
// new TextEncoder(): a TextEncoder whose #encoding is 'utf-8'.
//
pub fn construct_text_encoder(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "TextEncoder");
    const state = node_shared.state_of(call);
    const constructor = try node_shared.state_get(rt, state, "TextEncoder");
    const fallback = try node_shared.property(rt, constructor, "prototype");
    const prototype = try node_shared.prototype_from_new_target(rt, call, fallback);
    const made = object.create_object(rt, prototype);
    const encoders = try node_shared.state_get(rt, state, "encoders");
    _ = try node_shared.call_weak_map(rt, encoders, "set", &.{ made, node_shared.text_value(rt, "utf-8") });
    return made;
}

//
// Returns `this.#encoding`, or throws V8's TypeError for a `this` whose class did not
// declare it.
//
pub fn encoder_field(rt: *Runtime, state: Value, this: Value) Thrown!Value {
    const encoders = try node_shared.state_get(rt, state, "encoders");
    if (value_module.is_object(this)) {
        const held = try node_shared.call_weak_map(rt, encoders, "get", &.{this});
        if (held != undefined_value) {
            return held;
        }
    }
    return errors.throw_type_error(rt, "Cannot read private member #encoding from an object whose class did not declare it");
}

//
// Checks that `this` has TextEncoder's private methods, as a call of this.#encode or
// this.#encodeInto checks, throwing V8's TypeError when it does not.
//
pub fn check_encoder_brand(rt: *Runtime, state: Value, this: Value) Thrown!void {
    const encoders = try node_shared.state_get(rt, state, "encoders");
    if (value_module.is_object(this)) {
        const held = try node_shared.call_weak_map(rt, encoders, "get", &.{this});
        if (held != undefined_value) {
            return;
        }
    }
    return errors.throw_type_error(rt, "Receiver must be an instance of class TextEncoder");
}

//
// get encoding(): this.#encoding.
//
pub fn encoder_encoding_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return encoder_field(rt, node_shared.state_of(call), call.this);
}

//
// Makes a Uint8Array of `length` bytes with the Uint8Array the state holds, for
// encodeUtf8String and #encode.
//
pub const ArrayMaker = struct {
    state: Value,

    //
    // Makes the array.
    //
    pub fn make(self: ArrayMaker, rt: *Runtime, length: usize) Thrown!Value {
        const constructor = try node_shared.state_get(rt, self.state, "Uint8Array");
        const count = value_module.from_number(@floatFromInt(length));
        return function.construct(rt, constructor, &.{count}, constructor);
    }
};

//
// encode(input = ''): checks the brand, then #encode: `${input}`, encodeUtf8String for a
// string longer than 32 units, and otherwise encodeInto into a scratch buffer of 96 bytes
// copied into a new Uint8Array of the bytes written.
//
pub fn encode_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    var input = argument(call, 0);
    if (input == undefined_value) {
        input = node_shared.text_value(rt, "");
    }
    try check_encoder_brand(rt, state, call.this);
    const text = try node_shared.to_string_value(rt, input);
    const maker: ArrayMaker = .{ .state = state };
    if (string.length_of(text) > small_encode_length) {
        return node_encoding_binding.encode_utf8_string(rt, text, maker);
    }
    var scratch: [small_encode_length * 3]u8 = undefined;
    const units = string.units_of(rt, text);
    const written = node_encoding_binding.write_utf8_v2(units, &scratch).written;
    const result = try maker.make(rt, written);
    @memcpy(node_encoding_util.view_bytes(result)[0..written], scratch[0..written]);
    return result;
}

//
// encodeInto(src, dest): validateString(src, 'src'), ERR_INVALID_ARG_TYPE for a `dest`
// that is not a Uint8Array, then the brand check and #encodeInto: the binding's encodeInto,
// returned as { read, written }.
//
pub fn encode_into_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const src = argument(call, 0);
    const dest = argument(call, 1);
    _ = try call_import(rt, state, "validateString", &.{ src, node_shared.text_value(rt, "src") });
    const is_uint8 = try call_import(rt, state, "isUint8Array", &.{dest});
    if (!conversions.to_boolean(dest) or !conversions.to_boolean(is_uint8)) {
        return throw_error(rt, state, "ERR_INVALID_ARG_TYPE", &.{ node_shared.text_value(rt, "dest"), node_shared.text_value(rt, "Uint8Array"), dest });
    }
    try check_encoder_brand(rt, state, call.this);
    const result = try node_encoding_binding.encode_into(rt, src, dest);
    const made = object.create_plain_object(rt);
    node_shared.define_data(rt, made, "read", value_module.from_number(@floatFromInt(result.read)), attribute.default_data);
    node_shared.define_data(rt, made, "written", value_module.from_number(@floatFromInt(result.written)), attribute.default_data);
    return made;
}

//
// getConstructorOf(obj) of internal/util: the first `constructor` own data property up the
// prototype chain that is a function with a name, or null.
//
pub fn get_constructor_of(rt: *Runtime, start: Value) Thrown!Value {
    var obj = start;
    while (conversions.to_boolean(obj)) {
        if (!value_module.is_object(obj)) {
            obj = try object.get_prototype_of(rt, try conversions.to_object(rt, obj));
            continue;
        }
        var descriptor: object.PropertyDescriptor = .{};
        const key = runtime_state.name_value(rt, .constructor);
        if (try object.get_own_property(rt, obj, key, &descriptor)) {
            if (object.is_data_descriptor(&descriptor) and object.is_callable(descriptor.value)) {
                const name = try node_shared.property(rt, descriptor.value, "name");
                if (!(value_module.is_string(name) and string.length_of(name) == 0)) {
                    return descriptor.value;
                }
            }
        }
        obj = try object.get_prototype_of(rt, obj);
    }
    return null_value;
}

//
// Makes `{ __proto__: { constructor } }`, the object encoding.js's inspect methods fill.
//
pub fn inspect_holder(rt: *Runtime, constructor: Value) Value {
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    const inner = object.create_object(rt, object_prototype);
    node_shared.define_data(rt, inner, "constructor", constructor, attribute.default_data);
    return object.create_object(rt, inner);
}

//
// TextEncoder's [inspect](depth, opts): `this` for a negative number depth, and otherwise
// inspect of an object whose prototype names this's constructor, or TextEncoder, holding
// this.#encoding.
//
pub fn encoder_inspect_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const depth = argument(call, 0);
    if (value_module.is_number(depth) and value_module.to_number_unchecked(depth) < 0) {
        return call.this;
    }
    const ctor = try get_constructor_of(rt, call.this);
    const fallback = try node_shared.state_get(rt, state, "TextEncoder");
    const obj = inspect_holder(rt, if (ctor == null_value) fallback else ctor);
    try node_shared.set_property(rt, obj, "encoding", try encoder_field(rt, state, call.this));
    return call_import(rt, state, "inspect", &.{ obj, argument(call, 1) });
}

// --------------------------------------------------------------------------------------
// TextDecoder
// --------------------------------------------------------------------------------------

//
// Makes the TextDecoder class as encoding.js makes it: decode from the class body, then
// ObjectDefineProperties with decode made enumerable, the shared encoding, fatal and
// ignoreBOM getters, enumerable and configurable as an object literal's, the inspect
// method, not enumerable, and Symbol.toStringTag.
//
pub fn create_text_decoder_class(rt: *Runtime, state: Value) Thrown!Value {
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    const prototype = object.create_object(rt, object_prototype);
    const constructor = node_shared.create_class(rt, construct_text_decoder, "TextDecoder", 0, prototype, 0, state);
    node_shared.define_kept_method(rt, prototype, "decode", decode_body, 0, state, true, @src());
    node_shared.define_accessor_on(rt, prototype, "encoding", decoder_encoding_getter, null, state, true);
    node_shared.define_accessor_on(rt, prototype, "fatal", fatal_getter, null, state, true);
    node_shared.define_accessor_on(rt, prototype, "ignoreBOM", ignore_bom_getter, null, state, true);
    const inspect_key = try node_shared.state_get(rt, state, "customInspectSymbol");
    define_symbol_method(rt, state, prototype, inspect_key, decoder_inspect_body, "[nodejs.util.inspect.custom]", 2);
    node_shared.define_tag(rt, prototype, "TextDecoder");
    return constructor;
}

//
// validateDecoder(obj): ERR_INVALID_THIS for a `this` that is null or undefined or whose
// [kDecoder] is not true.
//
pub fn validate_decoder(rt: *Runtime, state: Value, obj: Value) Thrown!void {
    if (obj == undefined_value or obj == null_value or try get_slot(rt, state, obj, "kDecoder") != value_module.true_value) {
        return throw_error(rt, state, "ERR_INVALID_THIS", &.{node_shared.text_value(rt, "TextDecoder")});
    }
}

//
// Calls validateObject(options, 'options', kValidateObjectAllowObjectsAndNull).
//
pub fn validate_options(rt: *Runtime, state: Value, options: Value) Thrown!void {
    const allow = try node_shared.state_get(rt, state, "kValidateObjectAllowObjectsAndNull");
    _ = try call_import(rt, state, "validateObject", &.{ options, node_shared.text_value(rt, "options"), allow });
}

//
// Returns `options?.[name]`: undefined for null or undefined options, and otherwise the
// property.
//
pub fn optional_property(rt: *Runtime, options: Value, name: []const u8) Thrown!Value {
    if (options == undefined_value or options == null_value) {
        return undefined_value;
    }
    return node_shared.property(rt, options, name);
}

//
// new TextDecoder(encoding = 'utf-8', options = kEmptyObject): `${encoding}`, validateObject
// of options, the encoding from its label or ERR_ENCODING_NOT_SUPPORTED, the flags from
// options.fatal and options.ignoreBOM, the state under the decoder symbols in encoding.js's
// order, and then the UTF-8 fast path, a single-byte decoder or the ICU converter.
//
pub fn construct_text_decoder(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "TextDecoder");
    const state = node_shared.state_of(call);
    const constructor = try node_shared.state_get(rt, state, "TextDecoder");
    const fallback = try node_shared.property(rt, constructor, "prototype");
    const prototype = try node_shared.prototype_from_new_target(rt, call, fallback);
    const this = object.create_object(rt, prototype);
    var encoding = argument(call, 0);
    if (encoding == undefined_value) {
        encoding = node_shared.text_value(rt, "utf-8");
    }
    var options = argument(call, 1);
    encoding = try node_shared.to_string_value(rt, encoding);
    if (options == undefined_value) {
        options = object.create_object(rt, null_value);
    }
    try validate_options(rt, state, options);
    const enc_name = try get_encoding_from_label(rt, encoding) orelse {
        return throw_error(rt, state, "ERR_ENCODING_NOT_SUPPORTED", &.{encoding});
    };
    const enc = node_shared.text_value(rt, enc_name);
    var flags: u32 = 0;
    if (options != null_value) {
        if (conversions.to_boolean(try node_shared.property(rt, options, "fatal"))) {
            flags |= converter_flags_fatal;
        }
        if (conversions.to_boolean(try node_shared.property(rt, options, "ignoreBOM"))) {
            flags |= converter_flags_ignore_bom;
        }
    }
    try set_slot(rt, state, this, "kDecoder", value_module.true_value);
    try set_slot(rt, state, this, "kFlags", value_module.from_number(@floatFromInt(flags)));
    try set_slot(rt, state, this, "kEncoding", enc);
    const ignore_bom = conversions.to_boolean(try optional_property(rt, options, "ignoreBOM"));
    try set_slot(rt, state, this, "kIgnoreBOM", value_module.from_boolean(ignore_bom));
    const fatal = conversions.to_boolean(try optional_property(rt, options, "fatal"));
    try set_slot(rt, state, this, "kFatal", value_module.from_boolean(fatal));
    try set_slot(rt, state, this, "kUTF8FastPath", value_module.false_value);
    try set_slot(rt, state, this, "kHandle", undefined_value);
    try set_slot(rt, state, this, "kSingleByte", undefined_value);
    try set_slot(rt, state, this, "kChunk", null_value);
    if (std.mem.eql(u8, enc_name, "utf-8")) {
        try set_slot(rt, state, this, "kUTF8FastPath", value_module.true_value);
        try set_slot(rt, state, this, "kBOMSeen", value_module.false_value);
    } else if (conversions.to_boolean(try call_import(rt, state, "isSinglebyteEncoding", &.{enc}))) {
        const decoder = try call_import(rt, state, "createSinglebyteDecoder", &.{ enc, try get_slot(rt, state, this, "kFatal") });
        try set_slot(rt, state, this, "kSingleByte", decoder);
    } else {
        try prepare_converter(rt, state, this);
    }
    return this;
}

//
// #prepareConverter(): with ICU, the converter of this[kEncoding], gbk taking gb18030's
// decoder as the Encoding Standard says, made with this[kFlags], or
// ERR_ENCODING_NOT_SUPPORTED when ICU opens none.
//
pub fn prepare_converter(rt: *Runtime, state: Value, this: Value) Thrown!void {
    var icu_encoding = try get_slot(rt, state, this, "kEncoding");
    if (value_module.is_string(icu_encoding) and string.equals_latin1(rt, icu_encoding, "gbk")) {
        icu_encoding = node_shared.text_value(rt, "gb18030");
    }
    const flags = try conversions.to_uint32(rt, try get_slot(rt, state, this, "kFlags"));
    const label = try label_bytes(rt, try node_shared.to_string_value(rt, icu_encoding));
    defer runtime_state.system_allocator(rt).free(label);
    const converters = try node_shared.state_get(rt, state, "converters");
    const converter_prototype = try node_shared.state_get(rt, state, "Converter");
    const handle = try node_i18n.get_converter(rt, converters, converter_prototype, label, flags);
    if (handle == undefined_value) {
        return throw_error(rt, state, "ERR_ENCODING_NOT_SUPPORTED", &.{try get_slot(rt, state, this, "kEncoding")});
    }
    try set_slot(rt, state, this, "kHandle", handle);
}

//
// Returns the UTF-8 of a string, as node's C++ reads a label with Utf8Value, for the
// caller to free.
//
pub fn label_bytes(rt: *Runtime, text: Value) Thrown![]u8 {
    const gpa = runtime_state.system_allocator(rt);
    var out: std.ArrayList(u8) = .empty;
    string.append_utf8(rt, &out, gpa, text, false) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    return out.toOwnedSlice(gpa) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
}

//
// Constructs a FastBuffer with `arguments`, returning `empty` when that throws, as
// parseInput's try and catch do.
//
pub fn fast_buffer_or_empty(rt: *Runtime, state: Value, arguments: []const Value) Thrown!Value {
    const fast_buffer = try node_shared.state_get(rt, state, "FastBuffer");
    return function.construct(rt, fast_buffer, arguments, fast_buffer) catch |caught| {
        if (caught != error.Thrown) {
            return caught;
        }
        rt.pending_exception = undefined_value;
        return node_shared.state_get(rt, state, "empty");
    };
}

//
// parseInput(input): a FastBuffer over an ArrayBuffer or SharedArrayBuffer, or over the
// bytes an ArrayBufferView sees, the empty FastBuffer when making it throws, and
// ERR_INVALID_ARG_TYPE for anything else.
//
pub fn parse_input(rt: *Runtime, state: Value, input: Value) Thrown!Value {
    if (conversions.to_boolean(try call_import(rt, state, "isAnyArrayBuffer", &.{input}))) {
        return fast_buffer_or_empty(rt, state, &.{input});
    }
    if (conversions.to_boolean(try call_import(rt, state, "isArrayBufferView", &.{input}))) {
        const parts = blk: {
            const buffer = node_shared.property(rt, input, "buffer") catch break :blk null;
            const offset = node_shared.property(rt, input, "byteOffset") catch break :blk null;
            const length = node_shared.property(rt, input, "byteLength") catch break :blk null;
            break :blk [3]Value{ buffer, offset, length };
        };
        if (parts) |given| {
            return fast_buffer_or_empty(rt, state, &given);
        }
        rt.pending_exception = undefined_value;
        return node_shared.state_get(rt, state, "empty");
    }
    const kinds = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, kinds, node_shared.text_value(rt, "ArrayBuffer"));
    _ = try node_shared.array_push(rt, kinds, node_shared.text_value(rt, "ArrayBufferView"));
    return throw_error(rt, state, "ERR_INVALID_ARG_TYPE", &.{ node_shared.text_value(rt, "input"), kinds, input });
}

//
// Returns `value.length` as a whole number, for the FastBuffers decode works on.
//
pub fn length_of(rt: *Runtime, value: Value) Thrown!f64 {
    return conversions.to_number(rt, try node_shared.property(rt, value, "length"));
}

//
// Calls `target.subarray(...numbers)`.
//
pub fn subarray(rt: *Runtime, target: Value, numbers: []const f64) Thrown!Value {
    var arguments: [2]Value = undefined;
    for (numbers, 0..) |number, at| {
        arguments[at] = value_module.from_number(number);
    }
    return node_shared.call_method(rt, target, "subarray", arguments[0..numbers.len]);
}

//
// Calls the binding's decodeUTF8(input, ignoreBom, fatal), which counts a flag only when
// it is true itself, as V8's IsTrue checks.
//
pub fn decode_utf8_call(rt: *Runtime, input: Value, ignore_bom: Value, fatal: Value) Thrown!Value {
    return node_encoding_binding.decode_utf8(rt, input, ignore_bom == value_module.true_value, fatal == value_module.true_value);
}

//
// decode(input = empty, options = kEmptyObject): validateDecoder, validateObject of
// options, then the single-byte decoder, the UTF-8 fast path with its streamed tail of
// unfinished bytes, or the ICU converter, flushed unless options.stream.
//
pub fn decode_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const this = call.this;
    var input = argument(call, 0);
    if (input == undefined_value) {
        input = try node_shared.state_get(rt, state, "empty");
    }
    var options = argument(call, 1);
    if (options == undefined_value) {
        options = object.create_object(rt, null_value);
    }
    try validate_decoder(rt, state, this);
    try validate_options(rt, state, options);
    const single_byte = try get_slot(rt, state, this, "kSingleByte");
    if (conversions.to_boolean(single_byte)) {
        const parsed = try parse_input(rt, state, input);
        return function.call(rt, single_byte, undefined_value, &.{parsed});
    }
    const stream = try optional_property(rt, options, "stream");
    if (conversions.to_boolean(try get_slot(rt, state, this, "kUTF8FastPath"))) {
        return decode_utf8_fast_path(rt, state, this, input, conversions.to_boolean(stream));
    }
    const flags: u32 = if (conversions.to_boolean(stream)) 0 else converter_flags_flush;
    const handle = try get_slot(rt, state, this, "kHandle");
    const encoding = try get_slot(rt, state, this, "kEncoding");
    const converters = try node_shared.state_get(rt, state, "converters");
    const name = try label_bytes(rt, try node_shared.to_string_value(rt, encoding));
    defer runtime_state.system_allocator(rt).free(name);
    return node_i18n.decode(rt, converters, handle, input, flags, name);
}

//
// decode's UTF-8 fast path, as encoding.js writes it: a decode with no stream and no
// tail left is decodeUTF8 of the input; otherwise the tail kept in [kChunk] is merged with
// the start of the input, the unfinished bytes at the end of a streamed input are kept as
// the new tail, and the two parts are decoded, with the BOM seen once a streamed decode
// succeeds and the tail dropped when it throws.
//
pub fn decode_utf8_fast_path(rt: *Runtime, state: Value, this: Value, input: Value, stream: bool) Thrown!Value {
    const chunk = try get_slot(rt, state, this, "kChunk");
    const ignore_bom_flag = try get_slot(rt, state, this, "kIgnoreBOM");
    const ignore_bom = if (conversions.to_boolean(ignore_bom_flag)) ignore_bom_flag else try get_slot(rt, state, this, "kBOMSeen");
    if (!stream) {
        try set_slot(rt, state, this, "kBOMSeen", value_module.false_value);
        if (!conversions.to_boolean(chunk)) {
            return decode_utf8_call(rt, input, ignore_bom, try get_slot(rt, state, this, "kFatal"));
        }
    }
    var u = try parse_input(rt, state, input);
    if (try length_of(rt, u) == 0 and stream) {
        return node_shared.text_value(rt, "");
    }
    var prefix = undefined_value;
    if (conversions.to_boolean(chunk)) {
        const merged = try call_import(rt, state, "mergePrefixUtf8", &.{ u, try get_slot(rt, state, this, "kChunk") });
        if (try length_of(rt, u) < 3) {
            u = merged;
        } else {
            prefix = merged;
            const add = try length_of(rt, prefix) - try length_of(rt, try get_slot(rt, state, this, "kChunk"));
            if (add > 0) {
                u = try subarray(rt, u, &.{add});
            }
        }
        try set_slot(rt, state, this, "kChunk", null_value);
    }
    if (stream) {
        const trail_value = try call_import(rt, state, "unfinishedBytesUtf8", &.{ u, try node_shared.property(rt, u, "length") });
        const trail = value_module.to_number_unchecked(trail_value);
        if (trail > 0) {
            const fast_buffer = try node_shared.state_get(rt, state, "FastBuffer");
            const tail = try subarray(rt, u, &.{-trail});
            try set_slot(rt, state, this, "kChunk", try function.construct(rt, fast_buffer, &.{tail}, fast_buffer));
            if (!conversions.to_boolean(prefix) and trail == try length_of(rt, u)) {
                return node_shared.text_value(rt, "");
            }
            u = try subarray(rt, u, &.{ 0, -trail });
        }
    }
    const res = decode_parts(rt, state, this, prefix, u, ignore_bom) catch |caught| {
        if (caught == error.Thrown) {
            const thrown = rt.pending_exception;
            rt.pending_exception = undefined_value;
            try set_slot(rt, state, this, "kChunk", null_value);
            return runtime_state.throw_value(rt, thrown);
        }
        return caught;
    };
    if (stream) {
        try set_slot(rt, state, this, "kBOMSeen", value_module.true_value);
    }
    return res;
}

//
// `(prefix ? decodeUTF8(prefix, ignoreBom, this[kFatal]) : '') + decodeUTF8(u, ignoreBom ||
// prefix, this[kFatal])`.
//
pub fn decode_parts(rt: *Runtime, state: Value, this: Value, prefix: Value, u: Value, ignore_bom: Value) Thrown!Value {
    var first = node_shared.text_value(rt, "");
    if (conversions.to_boolean(prefix)) {
        first = try decode_utf8_call(rt, prefix, ignore_bom, try get_slot(rt, state, this, "kFatal"));
    }
    const second_ignore = if (conversions.to_boolean(ignore_bom)) ignore_bom else prefix;
    const second = try decode_utf8_call(rt, u, second_ignore, try get_slot(rt, state, this, "kFatal"));
    return string.concat(rt, first, second);
}

//
// get encoding(): validateDecoder, then this[kEncoding].
//
pub fn decoder_encoding_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try validate_decoder(rt, state, call.this);
    return get_slot(rt, state, call.this, "kEncoding");
}

//
// Returns whether `(this[kFlags] & flag) === flag`, after validateDecoder.
//
pub fn flag_set(rt: *Runtime, call: *const NativeCall, flag: u32) Thrown!Value {
    const state = node_shared.state_of(call);
    try validate_decoder(rt, state, call.this);
    const flags = try conversions.to_int32(rt, try get_slot(rt, state, call.this, "kFlags"));
    const masked: i32 = flags & @as(i32, @intCast(flag));
    return value_module.from_boolean(masked == @as(i32, @intCast(flag)));
}

//
// get fatal(): whether this[kFlags] has CONVERTER_FLAGS_FATAL.
//
pub fn fatal_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return flag_set(rt, call, converter_flags_fatal);
}

//
// get ignoreBOM(): whether this[kFlags] has CONVERTER_FLAGS_IGNORE_BOM.
//
pub fn ignore_bom_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return flag_set(rt, call, converter_flags_ignore_bom);
}

//
// TextDecoder's [inspect](depth, opts): validateDecoder, `this` for a negative number
// depth, and otherwise the name of this's constructor, or TextDecoder's, and inspect of an
// object holding encoding, fatal and ignoreBOM, with [kFlags] and [kHandle] when
// opts.showHidden.
//
pub fn decoder_inspect_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const this = call.this;
    try validate_decoder(rt, state, this);
    const depth = argument(call, 0);
    if (value_module.is_number(depth) and value_module.to_number_unchecked(depth) < 0) {
        return this;
    }
    var constructor = try get_constructor_of(rt, this);
    if (!conversions.to_boolean(constructor)) {
        constructor = try node_shared.state_get(rt, state, "TextDecoder");
    }
    const obj = inspect_holder(rt, constructor);
    try node_shared.set_property(rt, obj, "encoding", try node_shared.property(rt, this, "encoding"));
    try node_shared.set_property(rt, obj, "fatal", try node_shared.property(rt, this, "fatal"));
    try node_shared.set_property(rt, obj, "ignoreBOM", try node_shared.property(rt, this, "ignoreBOM"));
    const opts = argument(call, 1);
    if (conversions.to_boolean(try node_shared.property(rt, opts, "showHidden"))) {
        const flags_key = try node_shared.state_get(rt, state, "kFlags");
        try set_key(rt, obj, flags_key, try get_key(rt, this, flags_key));
        const handle_key = try node_shared.state_get(rt, state, "kHandle");
        try set_key(rt, obj, handle_key, try get_key(rt, this, handle_key));
    }
    const shown = try call_import(rt, state, "inspect", &.{obj});
    const name = try node_shared.to_string_value(rt, try node_shared.property(rt, constructor, "name"));
    const shown_text = try node_shared.to_string_value(rt, shown);
    return string.concat(rt, try string.concat(rt, name, node_shared.text_value(rt, " ")), shown_text);
}

//
// getUtf8Decoder(): the TextDecoder for UTF-8 with the default options that node's
// internal modules share, made the first time it is asked for.
//
pub fn get_utf8_decoder_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    var decoder = try node_shared.state_get(rt, state, "utf8Decoder");
    if (decoder == undefined_value or decoder == null_value) {
        const constructor = try node_shared.state_get(rt, state, "TextDecoder");
        decoder = try function.construct(rt, constructor, &.{}, constructor);
        node_shared.state_set(rt, state, "utf8Decoder", decoder);
    }
    return node_shared.finish_construct(made, decoder);
}

test {
    _ = @import("node-encoding.test.zig");
}
