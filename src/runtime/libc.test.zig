//
// Tests libc.zig.
//

const std = @import("std");
const libc = @import("libc.zig");
const platform_module = @import("platform.zig");
const system_memory = @import("system-memory.zig");
const test_runtime = @import("test-runtime.zig");

const testing = std.testing;

//
// Points libc at a fresh SystemMemory that hands its blocks to the debug allocator, runs `body`
// and checks that every block went back.
//
fn with_system_memory(comptime body: fn () anyerror!void) !void {
    var platform: platform_module.Platform = undefined;
    test_runtime.init_host_platform(&platform);
    var memory: system_memory.SystemMemory = undefined;
    system_memory.init_system_memory(&memory, &platform);
    system_memory.check_with_debug_allocator(&memory, testing.allocator);
    const before = libc.system_memory;
    libc.set_system_memory(&memory);
    defer libc.system_memory = before;
    try body();
    try testing.expectEqual(@as(u64, 0), system_memory.deinit_system_memory(&memory));
}

test "malloc gives a 16-byte-aligned block that free gives back" {
    try with_system_memory(struct {
        fn run() !void {
            const pointer = libc.malloc(100) orelse return error.TestUnexpectedResult;
            try testing.expectEqual(@as(usize, 0), @intFromPtr(pointer) % 16);
            const bytes: [*]u8 = @ptrCast(pointer);
            @memset(bytes[0..100], 0x5A);
            libc.free(pointer);
        }
    }.run);
}

test "calloc zeroes its block and refuses an overflowing product" {
    try with_system_memory(struct {
        fn run() !void {
            const pointer = libc.calloc(10, 7) orelse return error.TestUnexpectedResult;
            const bytes: [*]u8 = @ptrCast(pointer);
            for (bytes[0..70]) |byte| try testing.expectEqual(@as(u8, 0), byte);
            libc.free(pointer);
            try testing.expectEqual(@as(?*anyopaque, null), libc.calloc(std.math.maxInt(usize), 2));
        }
    }.run);
}

test "malloc refuses a length that overflows with its header" {
    try with_system_memory(struct {
        fn run() !void {
            try testing.expectEqual(@as(?*anyopaque, null), libc.malloc(std.math.maxInt(usize)));
        }
    }.run);
}

test "malloc gives null before a runtime is made and free of null does nothing" {
    const before = libc.system_memory;
    libc.system_memory = null;
    defer libc.system_memory = before;
    try testing.expectEqual(@as(?*anyopaque, null), libc.malloc(8));
    libc.free(null);
}

test "log2 gives C's log2" {
    try testing.expectEqual(@as(f64, 3), libc.log2(8));
    try testing.expectEqual(@as(f64, 0), libc.log2(1));
    try testing.expect(std.math.isNegativeInf(libc.log2(0)));
}

test "header_length keeps max_align_t's alignment" {
    try testing.expectEqual(@as(usize, 16), libc.header_length);
}

test "log2 gives exact powers of two, the special values and results within an ulp of the host's" {
    try testing.expectEqual(@as(f64, 3), libc.log2(8));
    try testing.expectEqual(@as(f64, 0), libc.log2(1));
    try testing.expectEqual(@as(f64, -1074), libc.log2(0x1p-1074));
    try testing.expectEqual(-std.math.inf(f64), libc.log2(0));
    try testing.expectEqual(std.math.inf(f64), libc.log2(std.math.inf(f64)));
    try testing.expect(std.math.isNan(libc.log2(-1)));
    var value: f64 = 1.0e-300;
    while (value < 1.0e300) : (value *= 1.37) {
        const ours = libc.log2(value);
        const host = std.math.log2(value);
        const ours_bits: i64 = @bitCast(ours);
        const host_bits: i64 = @bitCast(host);
        try testing.expect(@abs(ours_bits - host_bits) <= 1);
    }
    var near: f64 = 0.95;
    while (near < 1.05) : (near += 0.0013) {
        const ours_bits: i64 = @bitCast(libc.log2(near));
        const host_bits: i64 = @bitCast(std.math.log2(near));
        try testing.expect(@abs(ours_bits - host_bits) <= 1);
    }
}

test "__fpclassifyl classifies a long double as musl's does" {
    try testing.expectEqual(libc.FP_ZERO, libc.__fpclassifyl(0.0));
    try testing.expectEqual(libc.FP_ZERO, libc.__fpclassifyl(-0.0));
    try testing.expectEqual(libc.FP_NORMAL, libc.__fpclassifyl(1.5));
    try testing.expectEqual(libc.FP_NORMAL, libc.__fpclassifyl(-1.0e300));
    try testing.expectEqual(libc.FP_INFINITE, libc.__fpclassifyl(std.math.inf(c_longdouble)));
    try testing.expectEqual(libc.FP_INFINITE, libc.__fpclassifyl(-std.math.inf(c_longdouble)));
    try testing.expectEqual(libc.FP_NAN, libc.__fpclassifyl(std.math.nan(c_longdouble)));
    try testing.expectEqual(libc.FP_SUBNORMAL, libc.__fpclassifyl(std.math.floatTrueMin(c_longdouble)));
}

//
// Compares two bytes, as a program's comparison for qsort and bsearch does.
//
fn compare_bytes(left: *const anyopaque, right: *const anyopaque) callconv(.c) c_int {
    const first: *const u8 = @ptrCast(left);
    const second: *const u8 = @ptrCast(right);
    return @as(c_int, first.*) - second.*;
}

test "qsort sorts, and bsearch and memchr find a byte or give null" {
    var bytes = "qwertyuiop".*;
    libc.qsort(&bytes, bytes.len, 1, compare_bytes);
    try testing.expectEqualStrings("eiopqrtuwy", &bytes);
    try testing.expect(libc.bsearch("t", &bytes, bytes.len, 1, compare_bytes) == @as(?*const anyopaque, &bytes[6]));
    try testing.expect(libc.bsearch("a", &bytes, bytes.len, 1, compare_bytes) == null);
    try testing.expect(libc.memchr(&bytes, 'o', bytes.len).? == @as([*]const u8, &bytes) + 2);
    try testing.expect(libc.memchr(&bytes, 'y', bytes.len - 1) == null);
}

test "strtod reads a decimal number, where it ends and whether it is out of range" {
    var end: [*:0]const u8 = undefined;
    const text = "-1.5e3,";
    try testing.expectEqual(@as(f64, -1500), libc.strtod(text, &end));
    try testing.expectEqual(@as(u8, ','), end[0]);
    libc.error_number = 0;
    try testing.expect(std.math.isInf(libc.strtod("1e400", &end)));
    try testing.expectEqual(libc.error_range, libc.error_number);
    libc.error_number = 0;
    try testing.expect(std.math.isInf(libc.strtod("+inf", &end)));
    try testing.expectEqual(@as(c_int, 0), libc.error_number);
    const wrong = "e5";
    try testing.expectEqual(@as(f64, 0), libc.strtod(wrong, &end));
    try testing.expectEqual(@as(u8, 'e'), end[0]);
}

test "strtoll reads an integer in a base and cuts it to its range" {
    var end: [*:0]const u8 = undefined;
    try testing.expectEqual(@as(c_longlong, -42), libc.strtoll("-42x", &end, 10));
    try testing.expectEqual(@as(u8, 'x'), end[0]);
    try testing.expectEqual(@as(c_longlong, 255), libc.strtoll("ff", &end, 16));
    libc.error_number = 0;
    const least = std.math.minInt(i64);
    try testing.expectEqual(least, libc.strtoll("-9223372036854775808", &end, 10));
    try testing.expectEqual(@as(c_int, 0), libc.error_number);
    try testing.expectEqual(least, libc.strtoll("-9223372036854775809", &end, 10));
    try testing.expectEqual(libc.error_range, libc.error_number);
}

test "the string functions compare, find and span as C's do" {
    try testing.expect(libc.strcmp("a", "b") < 0);
    try testing.expectEqual(@as(c_int, 0), libc.strncmp("true", "truer", 4));
    try testing.expectEqual(@as(u8, 'c'), libc.strchr("abc", 'c').?[0]);
    try testing.expectEqual(@as(?[*:0]const u8, null), libc.strchr("abc", 'd'));
    try testing.expectEqual(@as(usize, 2), libc.strspn("  x", " \t"));
}

test "realloc keeps what a block held" {
    try with_system_memory(struct {
        fn run() !void {
            const pointer = libc.realloc(null, 4) orelse return error.TestUnexpectedResult;
            @memcpy(@as([*]u8, @ptrCast(pointer))[0..4], "abcd");
            const grown = libc.realloc(pointer, 100) orelse return error.TestUnexpectedResult;
            try testing.expectEqualStrings("abcd", @as([*]u8, @ptrCast(grown))[0..4]);
            libc.free(grown);
        }
    }.run);
}
