//
// Implements node:internal/encoding/single-byte in Zig, a translation of node's
// lib/internal/encoding/single-byte.js, which node simplified from the npm package
// @exodus/bytes: the decoders TextDecoder uses for the WHATWG Encoding Standard's legacy
// single-byte encodings and x-user-defined. Each encoding's table is kept as single-byte.js
// keeps it, as the differences from one mapped code point to the next from byte 0x80 on,
// with 0xfffd marking a byte the encoding leaves unmapped, and getEncoding unpacks it into
// the 256 code points of the bytes.
//
// Two departures, both because node:buffer reaches this module through
// node:internal/globals/web-streams and node:internal/encoding, so this module cannot import
// it, and a program that never loads node:buffer has no Buffer methods on FastBuffer's
// prototype, which node's bootstrap always adds. single-byte.js takes isAscii from
// node:buffer, whose isAscii checks the argument's type and then calls the binding's
// isAscii; this module calls the binding's isAscii from node:internal/buffer-binding
// itself, and a decoder is only ever given a FastBuffer, which the type check always
// passes. And where a decoder calls buf.latin1Slice() and b.ucs2Slice(), Buffer methods that
// node's addBufferPrototypeMethods sets to the binding's latin1Slice and ucs2Slice, this
// module calls those binding functions with the buffer, which differs only for a program
// that replaces Buffer.prototype.latin1Slice or ucs2Slice.
//
// node-modules.zig evaluates the module by calling evaluate_single_byte here.
// docs/node-modules.md explains how native modules work, and docs/encoding.md how
// TextEncoder and TextDecoder are built.
//

const std = @import("std");
const builtin = @import("builtin");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const function = @import("../function.zig");
const node_encoding_util = @import("node-encoding-util.zig");
const node_modules = @import("node-modules.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const typed_array_object = @import("../typed-array-object.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const undefined_value = value_module.undefined_value;

//
// Whether the processor keeps the low byte of a 16-bit number first, as single-byte.js
// works out by reading the first byte of a Uint16Array holding 258. jsn's processors are
// all little-endian, so the decoders never swap the bytes of their output.
//
pub const is_big_endian = builtin.cpu.arch.endian() == .big;

//
// The code single-byte.js gives a byte an encoding leaves unmapped, U+FFFD.
//
pub const r: i32 = 0xfffd;

//
// `count` differences of 1, a run of bytes that map to consecutive code points, as
// single-byte.js's e(x) spreads them.
//
pub fn e(comptime count: usize) [count]i32 {
    return [_]i32{1} ** count;
}

//
// `count` unmapped bytes, as single-byte.js's h(x) spreads them.
//
pub fn h(comptime count: usize) [count]i32 {
    return [_]i32{r} ** count;
}

//
// One legacy single-byte encoding: its name and its table of differences from byte 0x80
// on, as single-byte.js lists it. A table shorter than 128 leaves the remaining bytes
// mapped to themselves.
//
pub const SingleByteEncoding = struct {
    //
    // The encoding's name, as the Encoding Standard names it.
    //
    name: []const u8,
    //
    // The differences from one mapped code point to the next, starting from 0x7f, with r
    // for an unmapped byte.
    //
    deltas: []const i32,
};

//
// Every table single-byte.js holds, in its order, from the Encoding Standard's index tables
// for the legacy single-byte encodings.
//
pub const encodings = [_]SingleByteEncoding{
    .{ .name = "ibm866", .deltas = &([_]i32{ 913 } ++ e(47) ++ [_]i32{ 8530, 1, 1, -145, 34, 61, 1, -12, -1, 14, -18, 6, 6, -1, -1, -75, 4, 32, -8, -16, -28, 60, 34, 1, -5, -6, 21, -3, -6, -16, 28, -5, 1, -4, 1, -12, -1, -6, 1, 24, -1, -82, -12, 124, -4, 8, 4, -16, -8512 } ++ e(15) ++ [_]i32{ -78, 80, -77, 80, -77, 80, -73, 80, -942, 8553, -8546, 8547, -260, -8306, 9468, -9472 }) },
    .{ .name = "iso-8859-10", .deltas = &(e(33) ++ [_]i32{ 100, 14, 16, 8, -2, 14, -143, 148, -43, 80, 6, 23, -208, 189, -32, -154, 85, 14, 16, 8, -2, 14, -128, 133, -43, 80, 6, 23, 7831, -7850, -32, -75, -63 } ++ e(5) ++ [_]i32{ 104, -34, -67, 79, -77, 75, -73, 1, 1, 1, 117, 7, -121, 1, 1, 1, 146, -144, 154, -152 } ++ e(5) ++ [_]i32{ 34, -32 } ++ e(5) ++ [_]i32{ 73, -34, -36, 48, -46, 44, -42, 1, 1, 1, 86, 7, -90, 1, 1, 1, 115, -113, 123, -121, 1, 1, 1, 1, 58 }) },
    .{ .name = "iso-8859-13", .deltas = &(e(33) ++ [_]i32{ 8061, -8059, 1, 1, 8058, -8056, 1, 49, -47, 173, -171, 1, 1, 1, 24, -22, 1, 1, 1, 8041, -8039, 1, 1, 65, -63, 158, -156, 1, 1, 1, 40, 30, 42, -46, 6, -66, 1, 83, -6, -6, -67, 176, -99, 12, 20, -12, 17, 37, -29, 2, -114, 121, -119, 1, 1, 155, -49, 25, 16, -142, 159, 2, -158, 38, 42, -46, 6, -35, 1, 52, -6, -6, -36, 145, -99, 12, 20, -12, 17, 37, -29, 2, -83, 90, -88, 1, 1, 124, -49, 25, 16, -111, 128, 2, 7835 }) },
    .{ .name = "iso-8859-14", .deltas = &(e(33) ++ [_]i32{ 7522, 1, -7520, 103, 1, 7423, -7523, 7641, -7639, 7641, -119, 231, -7749, 1, 202, 7334, 1, -7423, 1, 7455, 1, -7563, 7584, 43, -42, 44, -35, 147, -111, 1, -36, -7585 } ++ e(15) ++ [_]i32{ 165, -163 } ++ e(5) ++ [_]i32{ 7572, -7570 } ++ e(5) ++ [_]i32{ 153, -151 } ++ e(16) ++ [_]i32{ 134, -132 } ++ e(5) ++ [_]i32{ 7541, -7539 } ++ e(5) ++ [_]i32{ 122 }) },
    .{ .name = "iso-8859-15", .deltas = &(e(33) ++ [_]i32{ 1, 1, 1, 8201, -8199, 187, -185, 186, -184 } ++ e(10) ++ [_]i32{ 202, -200, 1, 1, 199, -197, 1, 1, 151, 1, 37 }) },
    .{ .name = "iso-8859-16", .deltas = &(e(33) ++ [_]i32{ 100, 1, 60, 8043, -142, -7870, -185, 186, -184, 367, -365, 206, -204, 205, 1, -203, 1, 91, 54, 59, 7840, -8039, 1, 199, -113, 268, -350, 151, 1, 37, 4, -188, 1, 1, 64, -62, 66, -64 } ++ e(9) ++ [_]i32{ 65, 51, -113, 1, 1, 124, -122, 132, 22, -151, 1, 1, 1, 60, 258, -315, 1, 1, 1, 33, -31, 35, -33 } ++ e(9) ++ [_]i32{ 34, 51, -82, 1, 1, 93, -91, 101, 22, -120, 1, 1, 1, 29, 258 }) },
    .{ .name = "iso-8859-2", .deltas = &(e(33) ++ [_]i32{ 100, 468, -407, -157, 153, 29, -179, 1, 184, -2, 6, 21, -204, 208, -2, -203, 85, 470, -409, -142, 138, 29, 364, -527, 169, -2, 6, 21, 355, -351, -2, -40, -147, 1, 64, -62, 117, -51, -63, 69, -67, 79, -77, 79, -77, 1, 64, 2, 51, 4, -116, 1, 124, -122, 1, 129, 22, -148, 150, -148, 1, 133, -131, 118, -116, 1, 33, -31, 86, -51, -32, 38, -36, 48, -46, 48, -46, 1, 33, 2, 51, 4, -85, 1, 93, -91, 1, 98, 22, -117, 119, -117, 1, 102, 374 }) },
    .{ .name = "iso-8859-3", .deltas = &(e(33) ++ [_]i32{ 134, 434, -565, 1, r, 128, -125, 1, 136, 46, -64, 22, -135, r, 206, -203, 119, -117, 1, 1, 1, 112, -110, 1, 121, 46, -64, 22, -120, r, 191, -188, 1, 1, r, 2, 70, -2, -65 } ++ e(8) ++ [_]i32{ r, 2, 1, 1, 1, 76, -74, 1, 69, -67, 1, 1, 1, 144, -16, -125, 1, 1, 1, r, 2, 39, -2, -34 } ++ e(8) ++ [_]i32{ r, 2, 1, 1, 1, 45, -43, 1, 38, -36, 1, 1, 1, 113, -16, 380 }) },
    .{ .name = "iso-8859-4", .deltas = &(e(33) ++ [_]i32{ 100, 52, 30, -178, 132, 19, -148, 1, 184, -78, 16, 68, -185, 208, -206, 1, 85, 470, -388, -163, 117, 19, 395, -527, 169, -78, 16, 68, -29, 52, -51, -75, -63 } ++ e(5) ++ [_]i32{ 104, -34, -67, 79, -77, 75, -73, 1, 92, -26, 53, 7, -22, -98, 1, 1, 1, 1, 154, -152, 1, 1, 140, 2, -139, 34, -32 } ++ e(5) ++ [_]i32{ 73, -34, -36, 48, -46, 44, -42, 1, 61, -26, 53, 7, -22, -67, 1, 1, 1, 1, 123, -121, 1, 1, 109, 2, 366 }) },
    .{ .name = "iso-8859-5", .deltas = &(e(33) ++ [_]i32{ 865 } ++ e(11) ++ [_]i32{ -863, 865 } ++ e(65) ++ [_]i32{ 7367, -7365 } ++ e(11) ++ [_]i32{ -949, 951, 1 }) },
    .{ .name = "iso-8859-6", .deltas = &(e(33) ++ [_]i32{ r, r, r, 4 } ++ h(7) ++ [_]i32{ 1384, -1375 } ++ h(13) ++ [_]i32{ 1390, r, r, r, 4, r, 2 } ++ e(25) ++ [_]i32{ r, r, r, r, r, 6 } ++ e(18) ++ h(13)) },
    .{ .name = "iso-8859-7", .deltas = &(e(33) ++ [_]i32{ 8056, 1, -8054, 8201, 3, -8201, 1, 1, 1, 721, -719, 1, 1, r, 8040, -8037, 1, 1, 1, 721, 1, 1, -719, 721, 1, 1, -719, 721, -719, 721 } ++ e(19) ++ [_]i32{ r, 2 } ++ e(43) ++ [_]i32{ r }) },
    .{ .name = "iso-8859-8", .deltas = &(e(33) ++ [_]i32{ r, 2 } ++ e(7) ++ [_]i32{ 46, -44 } ++ e(14) ++ [_]i32{ 62, -60, 1, 1, 1 } ++ h(32) ++ [_]i32{ 8025, -6727 } ++ e(26) ++ [_]i32{ r, r, 6692, 1, r }) },
    .{ .name = "koi8-r", .deltas = &([_]i32{ 9345, 2, 10, 4, 4, 4, 4, 8, 8, 8, 8, 68, 4, 4, 4, 4, 1, 1, 1, -627, 640, -903, 1, 46, 28, 1, -8645, 8833, -8817, 2, 5, 64, 9305, 1, 1, -8449, 8450 } ++ e(14) ++ [_]i32{ -8544, 8545 } ++ e(10) ++ [_]i32{ -9411, 933, -30, 1, 21, -18, 1, 15, -17, 18, -13 } ++ e(7) ++ [_]i32{ 16, -15, 1, 1, 1, -13, -4, 26, -1, -20, 17, 5, -4, -2, 3, -28, -30, 1, 21, -18, 1, 15, -17, 18, -13 } ++ e(7) ++ [_]i32{ 16, -15, 1, 1, 1, -13, -4, 26, -1, -20, 17, 5, -4, -2, 3 }) },
    .{ .name = "koi8-u", .deltas = &([_]i32{ 9345, 2, 10, 4, 4, 4, 4, 8, 8, 8, 8, 68, 4, 4, 4, 4, 1, 1, 1, -627, 640, -903, 1, 46, 28, 1, -8645, 8833, -8817, 2, 5, 64, 9305, 1, 1, -8449, 3, 8448, -8446, 1, 8448, 1, 1, 1, 1, -8394, -51, 8448, 1, 1, 1, -8544, 3, 8543, -8541, 1, 8543, 1, 1, 1, 1, -8410, -130, -869, 933, -30, 1, 21, -18, 1, 15, -17, 18, -13 } ++ e(7) ++ [_]i32{ 16, -15, 1, 1, 1, -13, -4, 26, -1, -20, 17, 5, -4, -2, 3, -28, -30, 1, 21, -18, 1, 15, -17, 18, -13 } ++ e(7) ++ [_]i32{ 16, -15, 1, 1, 1, -13, -4, 26, -1, -20, 17, 5, -4, -2, 3 }) },
    .{ .name = "macintosh", .deltas = &([_]i32{ 69, 1, 2, 2, 8, 5, 6, 5, -1, 2, 2, -1, 2, 2, 2, -1, 2, 1, 2, -1, 2, 1, 2, 2, -1, 2, 2, -1, 5, -1, 2, 1, 7972, -8048, -14, 1, 4, 8059, -8044, 41, -49, -5, 8313, -8302, -12, 8632, -8602, 18, 8518, -8557, 8627, 1, -8640, 16, 8525, 15, -2, -7759, 7787, -8577, 16, 751, -707, 18, -57, -30, 11, 8558, -8328, 8374, -66, -8539, 16, 8043, -8070, 32, 3, 18, 125, 1, 7872, 1, 8, 1, -5, 1, -7970, 9427, -9419, 121, 7884, 104, -115, 1, 56007, 1, -56033, -8042, 8035, 4, 18, -8046, 8, -9, 10, -3, 5, 1, 1, -3, 7, 1, 63531, -63533, 8, 1, -2, 88, 405, 22, -557, 553, 1, 1, -546, 549, -2, -20 }) },
    .{ .name = "windows-1250", .deltas = &([_]i32{ 8237, -8235, 8089, -8087, 8091, 8, -6, 1, -8089, 8104, -7888, 7897, -7903, 10, 25, -4, -233, 8072, 1, 3, 1, 5, -15, 1, -8060, 8330, -8129, 7897, -7903, 10, 25, -4, -218, 551, 17, -407, -157, 96, -94, 1, 1, 1, 181, -179, 1, 1, 1, 205, -203, 1, 554, -409, -142, 1, 1, 1, 1, 77, 90, -164, 130, 416, -415, 62, -40, -147, 1, 64, -62, 117, -51, -63, 69, -67, 79, -77, 79, -77, 1, 64, 2, 51, 4, -116, 1, 124, -122, 1, 129, 22, -148, 150, -148, 1, 133, -131, 118, -116, 1, 33, -31, 86, -51, -32, 38, -36, 48, -46, 48, -46, 1, 33, 2, 51, 4, -85, 1, 93, -91, 1, 98, 22, -117, 119, -117, 1, 102, 374 }) },
    .{ .name = "windows-1251", .deltas = &([_]i32{ 899, 1, 7191, -7111, 7115, 8, -6, 1, 139, -124, -7207, 7216, -7215, 2, -1, 4, 67, 7110, 1, 3, 1, 5, -15, 1, -8060, 8330, -7369, 7137, -7136, 2, -1, 4, -959, 878, 80, -86, -868, 1004, -1002, 1, 858, -856, 859, -857, 1, 1, 1, 857, -855, 1, 853, 80, 59, -988, 1, 1, 922, 7365, -7362, -921, 925, -83, 80, 2, -71 } ++ e(63)) },
    .{ .name = "windows-1252", .deltas = &([_]i32{ 8237, -8235, 8089, -7816, 7820, 8, -6, 1, -7515, 7530, -7888, 7897, -7911, -197, 240, -238, 1, 8072, 1, 3, 1, 5, -15, 1, -7480, 7750, -8129, 7897, -7911, -182, 225, -6 }) },
    .{ .name = "windows-1253", .deltas = &([_]i32{ 8237, -8235, 8089, -7816, 7820, 8, -6, 1, -8089, 8104, -8102, 8111, -8109, 1, 1, 1, 1, 8072, 1, 3, 1, 5, -15, 1, -8060, 8330, -8328, 8096, -8094, 1, 1, 1, 1, 741, 1, -739, 1, 1, 1, 1, 1, 1, r, 2, 1, 1, 1, 8039, -8037, 1, 1, 1, 721, -719, 1, 1, 721, 1, 1, -719, 721, -719, 721 } ++ e(19) ++ [_]i32{ r, 2 } ++ e(43) ++ [_]i32{ r }) },
    .{ .name = "windows-1254", .deltas = &([_]i32{ 8237, -8235, 8089, -7816, 7820, 8, -6, 1, -7515, 7530, -7888, 7897, -7911, -197, 1, 1, 1, 8072, 1, 3, 1, 5, -15, 1, -7480, 7750, -8129, 7897, -7911, -182, 1, 218, -216 } ++ e(47) ++ [_]i32{ 79, -77 } ++ e(11) ++ [_]i32{ 84, 46, -127 } ++ e(16) ++ [_]i32{ 48, -46 } ++ e(11) ++ [_]i32{ 53, 46 }) },
    .{ .name = "windows-1255", .deltas = &([_]i32{ 8237, -8235, 8089, -7816, 7820, 8, -6, 1, -7515, 7530, -8102, 8111, -8109, 1, 1, 1, 1, 8072, 1, 3, 1, 5, -15, 1, -7480, 7750, -8328, 8096, -8094 } ++ e(7) ++ [_]i32{ 8199, -8197, 1, 1, 1, 1, 46, -44 } ++ e(14) ++ [_]i32{ 62, -60, 1, 1, 1, 1, 1265 } ++ e(19) ++ [_]i32{ 45, 1, 1, 1, 1 } ++ h(7) ++ [_]i32{ -36 } ++ e(26) ++ [_]i32{ r, r, 6692, 1, r }) },
    .{ .name = "windows-1256", .deltas = &([_]i32{ 8237, -6702, 6556, -7816, 7820, 8, -6, 1, -7515, 7530, -6583, 6592, -7911, 1332, 18, -16, 39, 6505, 1, 3, 1, 5, -15, 1, -6507, 6777, -6801, 6569, -7911, 7865, 1, -6483, -1562, 1388, -1386 } ++ e(7) ++ [_]i32{ 1557, -1555 } ++ e(14) ++ [_]i32{ 1378, -1376, 1, 1, 1, 1377, 162, -160 } ++ e(21) ++ [_]i32{ -1375, 1376, 1, 1, 1, 6, 1, 1, 1, -1379, 1380, -1378, 1379, 1, 1, 1, -1377, 1, 1, 1, 1, 1374, 1, -1372, 1, 1372, 1, 1, 1, -1370, 1371, 1, -1369, 1370, -1368, 1369, -1367, 1, 7954, 1, -6461 }) },
    .{ .name = "windows-1257", .deltas = &([_]i32{ 8237, -8235, 8089, -8087, 8091, 8, -6, 1, -8089, 8104, -8102, 8111, -8109, 28, 543, -527, -40, 8072, 1, 3, 1, 5, -15, 1, -8060, 8330, -8328, 8096, -8094, 19, 556, -572, 1, r, 2, 1, 1, r, 2, 1, 49, -47, 173, -171, 1, 1, 1, 24, -22 } ++ e(5) ++ [_]i32{ 1, 1, 65, -63, 158, -156, 1, 1, 1, 40, 30, 42, -46, 6, -66, 1, 83, -6, -6, -67, 176, -99, 12, 20, -12, 17, 37, -29, 2, -114, 121, -119, 1, 1, 155, -49, 25, 16, -142, 159, 2, -158, 38, 42, -46, 6, -35, 1, 52, -6, -6, -36, 145, -99, 12, 20, -12, 17, 37, -29, 2, -83, 90, -88, 1, 1, 124, -49, 25, 16, -111, 128, 2, 347 }) },
    .{ .name = "windows-1258", .deltas = &([_]i32{ 8237, -8235, 8089, -7816, 7820, 8, -6, 1, -7515, 7530, -8102, 8111, -7911, -197, 1, 1, 1, 8072, 1, 3, 1, 5, -15, 1, -7480, 7750, -8328, 8096, -7911, -182, 1, 218, -216 } ++ e(34) ++ [_]i32{ 64, -62 } ++ e(7) ++ [_]i32{ 565, -563, 1, 1, 65, -63, 568, -566, 1, 204, -202, 1, 1, 1, 1, 1, 1, 211, 340, -548, 1, 1, 1, 33, -31 } ++ e(7) ++ [_]i32{ 534, -532, 1, 1, 34, -32, 562, -560, 1, 173, -171, 1, 1, 1, 1, 1, 1, 180, 7931 }) },
    .{ .name = "windows-874", .deltas = &([_]i32{ 8237, -8235, 1, 1, 1, 8098, -8096 } ++ e(10) ++ [_]i32{ 8072, 1, 3, 1, 5, -15, 1, -8060 } ++ e(8) ++ [_]i32{ 3425 } ++ e(57) ++ [_]i32{ r, r, r, r, 5 } ++ e(28) ++ [_]i32{ r, r, r, r }) },
    .{ .name = "x-mac-cyrillic", .deltas = &([_]i32{ 913 } ++ e(31) ++ [_]i32{ 7153, -8048, 992, -1005, 4, 8059, -8044, 848, -856, -5, 8313, -7456, 80, 7694, -7773, 80, 7627, -8557, 8627, 1, -7695, -929, 988, -137, -4, 80, -77, 80, -78, 80, -79, 80, -2, -83, -857, 8558, -8328, 8374, -66, -8539, 16, 8043, -8070, 875, 80, -79, 80, -7, 7102, 1, 8, 1, -5, 1, -7970, 7975, -7184, 80, -79, 80, 7351, -7445, 80, -2, -31 } ++ e(30) ++ [_]i32{ 7262 }) },
};

//
// Returns the position of `name` in encodings, or null when single-byte.js holds no table
// for it, as `ObjectPrototypeHasOwnProperty(encodings, encoding)` checks.
//
pub fn table_index(name: []const u8) ?usize {
    for (encodings, 0..) |encoding, at| {
        if (std.mem.eql(u8, encoding.name, name)) {
            return at;
        }
    }
    return null;
}

//
// The x-user-defined encoding, whose bytes 0x80 to 0xff map to U+F780 to U+F7FF, as the
// Encoding Standard's x-user-defined decoder reads them.
//
pub const x_user_defined = "x-user-defined";

//
// Fills `map` with the code points of the 256 bytes of the encoding at `at` of encodings,
// as getEncoding unpacks a table: each byte maps to itself, and from byte 0x80 on each
// difference is added to the last mapped code point, starting from 127, an unmapped byte
// taking 0xfffd and leaving the last mapped code point as it was.
//
pub fn unpack_table(at: usize, map: *[256]u16) void {
    assert(at < encodings.len);
    for (map, 0..) |*point, byte| {
        point.* = @intCast(byte);
    }
    var prev: i32 = 127;
    for (encodings[at].deltas, 0..) |x, offset| {
        assert(offset < 128);
        if (x == r) {
            map[128 + offset] = @intCast(x);
        } else {
            prev += x;
            map[128 + offset] = @intCast(prev);
        }
    }
}

//
// Fills `map` with the code points of x-user-defined's 256 bytes.
//
pub fn user_defined_table(map: *[256]u16) void {
    for (map, 0..) |*point, byte| {
        point.* = if (byte >= 0x80) @intCast(0xf700 + byte) else @intCast(byte);
    }
}

//
// Returns whether the table of the encoding at `at` has an unmapped byte, as
// `TypedArrayPrototypeIncludes(map, r)` checks the unpacked map.
//
pub fn has_unmapped(at: usize) bool {
    var map: [256]u16 = undefined;
    unpack_table(at, &map);
    for (map) |point| {
        if (point == r) {
            return true;
        }
    }
    return false;
}

//
// Fills the module's exports in the order single-byte.js exported them: isSinglebyteEncoding,
// createSinglebyteDecoder and getEncoding. The dependencies are node:internal/buffer-binding,
// for isAscii, latin1Slice and ucs2Slice, node:internal/buffer, for FastBuffer, and
// node:internal/errors, in that order.
//
pub fn evaluate_single_byte(rt: *Runtime, index: u64) Thrown!void {
    const state = try make_single_byte_state(rt, index);
    const is_single = define.create_function(rt, is_singlebyte_encoding_body, node_shared.text_value(rt, "isSinglebyteEncoding"), 1);
    define.slots_of(is_single)[0] = state;
    const create = node_shared.make_plain_function(rt, create_singlebyte_decoder_body, "createSinglebyteDecoder", 2, state);
    const get = node_shared.make_plain_function(rt, get_encoding_body, "getEncoding", 1, state);
    try node_modules.set_export(rt, index, "isSinglebyteEncoding", is_single);
    try node_modules.set_export(rt, index, "createSinglebyteDecoder", create);
    try node_modules.set_export(rt, index, "getEncoding", get);
}

//
// Makes the module's shared state: the imports, Uint16Array as primordials hold it, and
// the two maps of decoders already made, decodersLoose and decodersFatal.
//
pub fn make_single_byte_state(rt: *Runtime, index: u64) Thrown!Value {
    const state = node_shared.make_state(rt);
    for ([_][]const u8{ "isAscii", "latin1Slice", "ucs2Slice" }) |name| {
        node_shared.state_set(rt, state, name, try node_modules.dependency_export(rt, index, 0, name));
    }
    node_shared.state_set(rt, state, "FastBuffer", try node_modules.dependency_export(rt, index, 1, "FastBuffer"));
    const error_names = [_][]const u8{ "ERR_ENCODING_NOT_SUPPORTED", "ERR_ENCODING_INVALID_ENCODED_DATA" };
    for (error_names) |name| {
        node_shared.state_set(rt, state, name, try node_modules.dependency_export(rt, index, 2, name));
    }
    const prototype = runtime_state.intrinsic(rt, .uint16_array_prototype);
    node_shared.state_set(rt, state, "Uint16Array", try node_shared.property(rt, prototype, "constructor"));
    node_shared.state_set(rt, state, "decodersLoose", try node_shared.make_map(rt));
    node_shared.state_set(rt, state, "decodersFatal", try node_shared.make_map(rt));
    return state;
}

//
// Returns whether `name` is an encoding this module decodes: one with a table,
// iso-8859-8-i or x-user-defined, the set single-byte.js calls supported.
//
pub fn is_supported(name: []const u8) bool {
    if (table_index(name) != null) {
        return true;
    }
    return std.mem.eql(u8, name, "iso-8859-8-i") or std.mem.eql(u8, name, x_user_defined);
}

//
// Returns the bytes of the string value `value` when it is a short Latin-1 name that could
// be an encoding's, or null when it cannot be one.
//
pub fn name_of(rt: *Runtime, value: Value, buffer: *[32]u8) ?[]const u8 {
    if (!value_module.is_string(value)) {
        return null;
    }
    const units = string.units_of(rt, value);
    const length = string.units_length(units);
    if (length > buffer.len) {
        return null;
    }
    for (0..length) |at| {
        const unit = string.unit_at(units, at);
        if (unit > 0x7f) {
            return null;
        }
        buffer[at] = @intCast(unit);
    }
    return buffer[0..length];
}

//
// isSinglebyteEncoding(enc): whether `enc` is in the set of supported encodings, as
// `supported.has(enc)` checks it, so only a string can be one.
//
pub fn is_singlebyte_encoding_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    var buffer: [32]u8 = undefined;
    const name = name_of(rt, argument(call, 0), &buffer) orelse return value_module.false_value;
    return value_module.from_boolean(is_supported(name));
}

//
// getEncoding(encoding): the Uint16Array of the code points of the 256 bytes of
// `encoding`, x-user-defined's from its rule and any other's unpacked from its table, or
// node's ERR_ENCODING_NOT_SUPPORTED for an encoding with no table.
//
pub fn get_encoding_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const result = try get_encoding(rt, state, argument(call, 0));
    return node_shared.finish_construct(made, result);
}

//
// getEncoding's work, for the export and for createSinglebyteDecoder.
//
pub fn get_encoding(rt: *Runtime, state: Value, encoding: Value) Thrown!Value {
    var buffer: [32]u8 = undefined;
    const name = name_of(rt, encoding, &buffer);
    var map: [256]u16 = undefined;
    if (name != null and std.mem.eql(u8, name.?, x_user_defined)) {
        user_defined_table(&map);
        return make_uint16_array(rt, state, &map);
    }
    const at = if (name) |known| table_index(known) else null;
    if (at == null) {
        const constructor = try node_shared.state_get(rt, state, "ERR_ENCODING_NOT_SUPPORTED");
        return node_shared.throw_node_error(rt, constructor, &.{encoding});
    }
    unpack_table(at.?, &map);
    return make_uint16_array(rt, state, &map);
}

//
// Makes a Uint16Array holding `points` with the Uint16Array the module captured.
//
pub fn make_uint16_array(rt: *Runtime, state: Value, points: []const u16) Thrown!Value {
    const constructor = try node_shared.state_get(rt, state, "Uint16Array");
    const count = value_module.from_number(@floatFromInt(points.len));
    const made = try function.construct(rt, constructor, &.{count}, constructor);
    const bytes = node_encoding_util.view_bytes(made);
    assert(bytes.len == points.len * 2);
    for (points, 0..) |point, at| {
        std.mem.writeInt(u16, bytes[at * 2 ..][0..2], point, builtin.cpu.arch.endian());
    }
    return made;
}

//
// createSinglebyteDecoder(encoding, fatal): the decoder of `encoding`, iso-8859-8-i taking
// iso-8859-8's, made once for each encoding and each of fatal and loose and kept in
// decodersFatal or decodersLoose, so a later call gets the same function, which still
// names in its error the encoding it was first made for.
//
pub fn create_singlebyte_decoder_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const result = try create_singlebyte_decoder(rt, state, argument(call, 0), argument(call, 1));
    return node_shared.finish_construct(made, result);
}

//
// createSinglebyteDecoder's work, for the export and for node:internal/encoding.
//
pub fn create_singlebyte_decoder(rt: *Runtime, state: Value, encoding: Value, fatal: Value) Thrown!Value {
    var buffer: [32]u8 = undefined;
    const name = name_of(rt, encoding, &buffer);
    var id = encoding;
    if (name != null and std.mem.eql(u8, name.?, "iso-8859-8-i")) {
        id = node_shared.text_value(rt, "iso-8859-8");
    }
    const decoders = try node_shared.state_get(rt, state, if (conversions.to_boolean(fatal)) "decodersFatal" else "decodersLoose");
    const cached = try node_shared.call_map(rt, decoders, "get", &.{id});
    if (conversions.to_boolean(cached)) {
        return cached;
    }
    const map = try get_encoding(rt, state, id);
    const incomplete = includes_unmapped(map);
    const decoder = define.create_function(rt, decoder_body, node_shared.text_value(rt, "decoder"), 1);
    const holder = object.create_object(rt, value_module.null_value);
    node_shared.state_set(rt, holder, "map", map);
    node_shared.state_set(rt, holder, "encoding", encoding);
    node_shared.state_set(rt, holder, "fatal", fatal);
    node_shared.state_set(rt, holder, "incomplete", value_module.from_boolean(incomplete));
    define.slots_of(decoder)[0] = state;
    define.slots_of(decoder)[1] = holder;
    _ = try node_shared.call_map(rt, decoders, "set", &.{ id, decoder });
    return decoder;
}

//
// Returns whether the Uint16Array `map` holds 0xfffd, an unmapped byte.
//
pub fn includes_unmapped(map: Value) bool {
    const bytes = node_encoding_util.view_bytes(map);
    var at: usize = 0;
    while (at + 1 < bytes.len) : (at += 2) {
        if (std.mem.readInt(u16, bytes[at..][0..2], builtin.cpu.arch.endian()) == r) {
            return true;
        }
    }
    return false;
}

//
// A single-byte decoder, given a FastBuffer: the empty string for no bytes, the bytes as
// Latin-1 when they are all ASCII, and otherwise each byte's code point from the map, as a
// string read back from the 16-bit units through ucs2Slice. A fatal decoder of an encoding
// with unmapped bytes throws node's ERR_ENCODING_INVALID_ENCODED_DATA when the string holds
// U+FFFD.
//
pub fn decoder_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = define.slots_of(call.callee)[1];
    const buf = argument(call, 0);
    const byte_length = try node_shared.property(rt, buf, "byteLength");
    if (value_module.to_number_unchecked(byte_length) == 0) {
        return node_shared.text_value(rt, "");
    }
    const is_ascii = try node_shared.state_get(rt, state, "isAscii");
    if (conversions.to_boolean(try function.call(rt, is_ascii, undefined_value, &.{buf}))) {
        const latin1_slice = try node_shared.state_get(rt, state, "latin1Slice");
        return function.call(rt, latin1_slice, undefined_value, &.{buf});
    }
    const length = try node_shared.property(rt, buf, "length");
    const uint16_array = try node_shared.state_get(rt, state, "Uint16Array");
    const o = try function.construct(rt, uint16_array, &.{length}, uint16_array);
    const map = node_encoding_util.view_bytes(try node_shared.state_get(rt, holder, "map"));
    const source = node_encoding_util.view_bytes(buf);
    const target = node_encoding_util.view_bytes(o);
    assert(target.len == source.len * 2);
    for (source, 0..) |byte, at| {
        const point = std.mem.readInt(u16, map[@as(usize, byte) * 2 ..][0..2], builtin.cpu.arch.endian());
        std.mem.writeInt(u16, target[at * 2 ..][0..2], point, builtin.cpu.arch.endian());
    }
    const fast_buffer = try node_shared.state_get(rt, state, "FastBuffer");
    const o_buffer = try node_shared.property(rt, o, "buffer");
    const o_offset = try node_shared.property(rt, o, "byteOffset");
    const o_length = try node_shared.property(rt, o, "byteLength");
    const b = try function.construct(rt, fast_buffer, &.{ o_buffer, o_offset, o_length }, fast_buffer);
    if (is_big_endian) {
        _ = try node_shared.call_method(rt, b, "swap16", &.{});
    }
    const ucs2_slice = try node_shared.state_get(rt, state, "ucs2Slice");
    const text = try function.call(rt, ucs2_slice, undefined_value, &.{b});
    const fatal = try node_shared.state_get(rt, holder, "fatal");
    const incomplete = try node_shared.state_get(rt, holder, "incomplete");
    if (conversions.to_boolean(fatal) and incomplete == value_module.true_value and holds_replacement(rt, text)) {
        const constructor = try node_shared.state_get(rt, state, "ERR_ENCODING_INVALID_ENCODED_DATA");
        const encoding = try node_shared.state_get(rt, holder, "encoding");
        return node_shared.throw_node_error(rt, constructor, &.{ encoding, undefined_value });
    }
    return text;
}

//
// Returns whether the string value `text` holds U+FFFD, as
// `StringPrototypeIncludes(string, '\uFFFD')` checks.
//
pub fn holds_replacement(rt: *Runtime, text: Value) bool {
    assert(value_module.is_string(text));
    const units = string.units_of(rt, text);
    for (0..string.units_length(units)) |at| {
        if (string.unit_at(units, at) == 0xfffd) {
            return true;
        }
    }
    return false;
}

test {
    _ = @import("node-encoding-single-byte.test.zig");
}
