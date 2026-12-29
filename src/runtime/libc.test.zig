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
