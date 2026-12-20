//
// Tests ffi-abi.zig: calls through the call assembly reach functions with every kind of
// argument and result in the right registers and stack slots, and native calls of the thunks
// reach the callback handler with their arguments read back and their result returned. On
// x86_64 both the System V and the Microsoft x64 conventions are tested, with Zig functions
// declared in each; on aarch64 the host's own convention is.
//

const std = @import("std");
const builtin = @import("builtin");
const abi_module = @import("ffi-abi.zig");

const testing = std.testing;
const Abi = abi_module.Abi;
const CallBuilder = abi_module.CallBuilder;
const Type = abi_module.Type;

//
// The conventions this processor can test, each with the Zig calling convention that
// declares a function with it.
//
const Convention = struct {
    abi: Abi,
    zig: std.builtin.CallingConvention,
};

const conventions: []const Convention = switch (builtin.cpu.arch) {
    .x86_64 => &.{
        .{ .abi = .sysv_x86_64, .zig = .{ .x86_64_sysv = .{} } },
        .{ .abi = .win64, .zig = .{ .x86_64_win = .{} } },
    },
    .aarch64 => &.{
        .{ .abi = if (builtin.os.tag == .macos) .apple_arm64 else .aapcs64, .zig = .c },
    },
    else => &.{},
};

fn bits(value: f64) u64 {
    return @bitCast(value);
}

fn float_bits(value: f32) u64 {
    return @as(u32, @bitCast(value));
}

fn Functions(comptime convention: std.builtin.CallingConvention) type {
    return struct {
        fn add_i32(a: i32, b: i32) callconv(convention) i32 {
            return a + b;
        }

        fn negate_i8(a: i8) callconv(convention) i8 {
            return -%a;
        }

        fn pass_u16(a: u16) callconv(convention) u16 {
            return a +% 1;
        }

        fn many_integers(
            a: i64,
            b: i64,
            c: i64,
            d: i64,
            e: i64,
            f: i64,
            g: i64,
            h: i64,
            i: i64,
            j: i64,
        ) callconv(convention) i64 {
            return a + 2 * b + 3 * c + 4 * d + 5 * e + 6 * f + 7 * g + 8 * h + 9 * i + 10 * j;
        }

        fn many_doubles(
            a: f64,
            b: f64,
            c: f64,
            d: f64,
            e: f64,
            f: f64,
            g: f64,
            h: f64,
            i: f64,
            j: f64,
        ) callconv(convention) f64 {
            return a + 2 * b + 3 * c + 4 * d + 5 * e + 6 * f + 7 * g + 8 * h + 9 * i + 10 * j;
        }

        fn mixed(a: i32, b: f64, c: u8, d: f32, e: u64, f: i16) callconv(convention) f64 {
            return @as(f64, @floatFromInt(a)) + b + @as(f64, @floatFromInt(c)) + d +
                @as(f64, @floatFromInt(e)) + @as(f64, @floatFromInt(f));
        }

        fn half(a: f32) callconv(convention) f32 {
            return a / 2;
        }

        fn narrow_stack(
            a: i64,
            b: i64,
            c: i64,
            d: i64,
            e: i64,
            f: i64,
            g: i64,
            h: i64,
            i: i8,
            j: i16,
            k: i32,
            l: u8,
        ) callconv(convention) i64 {
            return a + b + c + d + e + f + g + h + i + j + k + l;
        }

        fn pointer_identity(a: ?*anyopaque) callconv(convention) ?*anyopaque {
            return a;
        }

        fn nothing() callconv(convention) void {
            touched += 1;
        }
    };
}

var touched: u32 = 0;

fn call(abi: Abi, target: anytype, arguments: []const struct { Type, u64 }, result: Type) u64 {
    var stack: [16]u64 = undefined;
    var builder = CallBuilder.init(abi, @intFromPtr(target), &stack);
    for (arguments) |argument| {
        builder.push(argument[0], argument[1]);
    }
    return builder.invoke(result);
}

test "calls reach functions with integers, floats, narrow values and stack arguments" {
    inline for (conventions) |convention| {
        const F = Functions(convention.zig);
        const abi = convention.abi;
        try testing.expectEqual(@as(u64, 42), call(abi, &F.add_i32, &.{ .{ .sint32, 40 }, .{ .sint32, 2 } }, .sint32));
        const minus_three: u64 = @bitCast(@as(i64, -3));
        try testing.expectEqual(minus_three, call(abi, &F.add_i32, &.{ .{ .sint32, 2 }, .{ .sint32, @bitCast(@as(i64, -5)) } }, .sint32));
        try testing.expectEqual(@as(u64, @bitCast(@as(i64, -100))), call(abi, &F.negate_i8, &.{.{ .sint8, 100 }}, .sint8));
        try testing.expectEqual(@as(u64, 0), call(abi, &F.pass_u16, &.{.{ .uint16, 0xFFFF }}, .uint16));
        const many: [10]struct { Type, u64 } = .{
            .{ .sint64, 1 }, .{ .sint64, 2 }, .{ .sint64, 3 }, .{ .sint64, 4 }, .{ .sint64, 5 },
            .{ .sint64, 6 }, .{ .sint64, 7 }, .{ .sint64, 8 }, .{ .sint64, 9 }, .{ .sint64, 10 },
        };
        try testing.expectEqual(@as(u64, 385), call(abi, &F.many_integers, &many, .sint64));
        var doubles: [10]struct { Type, u64 } = undefined;
        for (&doubles, 0..) |*entry, index| {
            entry.* = .{ .double, bits(@floatFromInt(index + 1)) };
        }
        try testing.expectEqual(bits(385), call(abi, &F.many_doubles, &doubles, .double));
        const mixed_result = call(abi, &F.mixed, &.{
            .{ .sint32, @bitCast(@as(i64, -1)) },
            .{ .double, bits(0.5) },
            .{ .uint8, 200 },
            .{ .float, float_bits(1.25) },
            .{ .uint64, 1000 },
            .{ .sint16, @bitCast(@as(i64, -7)) },
        }, .double);
        try testing.expectEqual(bits(1193.75), mixed_result);
        try testing.expectEqual(float_bits(1.5), call(abi, &F.half, &.{.{ .float, float_bits(3) }}, .float));
        const narrow = call(abi, &F.narrow_stack, &.{
            .{ .sint64, 1 }, .{ .sint64, 1 },  .{ .sint64, 1 },                         .{ .sint64, 1 },
            .{ .sint64, 1 }, .{ .sint64, 1 },  .{ .sint64, 1 },                         .{ .sint64, 1 },
            .{ .sint8, @bitCast(@as(i64, -2)) }, .{ .sint16, 300 }, .{ .sint32, @bitCast(@as(i64, -70000)) }, .{ .uint8, 255 },
        }, .sint64);
        try testing.expectEqual(@as(u64, @bitCast(@as(i64, 8 - 2 + 300 - 70000 + 255))), narrow);
        try testing.expectEqual(@as(u64, 0x1234_5678), call(abi, &F.pointer_identity, &.{.{ .pointer, 0x1234_5678 }}, .pointer));
        touched = 0;
        _ = call(abi, &F.nothing, &.{}, .void);
        try testing.expectEqual(@as(u32, 1), touched);
    }
}

test "values are extended from their own width" {
    try testing.expectEqual(@as(u64, 0xFFFF_FFFF_FFFF_FF80), abi_module.extend(.sint8, 0x180));
    try testing.expectEqual(@as(u64, 0x80), abi_module.extend(.uint8, 0xFFFF_FF80));
    try testing.expectEqual(@as(u64, 0xFFFF_FFFF_FFFF_8000), abi_module.extend(.sint16, 0x8000));
    try testing.expectEqual(@as(u64, 0xFFFF), abi_module.extend(.uint16, 0xFFFF_FFFF));
    try testing.expectEqual(@as(u64, 0xFFFF_FFFF_8000_0000), abi_module.extend(.sint32, 0x8000_0000));
    try testing.expectEqual(@as(u64, 0x8000_0000), abi_module.extend(.uint32, 0xFFFF_FFFF_8000_0000));
    try testing.expectEqual(@as(u64, 0), abi_module.extend(.void, 9));
    try testing.expectEqual(@as(u64, 9), abi_module.read_return(.sint64, 9, 1));
    try testing.expectEqual(@as(u64, 1), abi_module.read_return(.double, 9, 1));
    try testing.expectEqual(@as(u64, 4), abi_module.type_size(.float));
    try testing.expectEqual(@as(u64, 0), abi_module.type_size(.void));
    try testing.expect(!abi_module.char_is_signed(.aapcs64));
    try testing.expect(abi_module.char_is_signed(.apple_arm64));
    try testing.expect(abi_module.char_is_signed(.win64));
}

test "the default convention follows the operating system" {
    switch (builtin.cpu.arch) {
        .x86_64 => {
            try testing.expectEqual(Abi.sysv_x86_64, abi_module.default_abi(0));
            try testing.expectEqual(Abi.sysv_x86_64, abi_module.default_abi(1));
            try testing.expectEqual(Abi.win64, abi_module.default_abi(2));
        },
        .aarch64 => {
            try testing.expectEqual(Abi.aapcs64, abi_module.default_abi(0));
            try testing.expectEqual(Abi.apple_arm64, abi_module.default_abi(1));
        },
        else => {},
    }
}

test "Apple's convention packs stack arguments at their natural alignment" {
    var stack: [8]u64 = undefined;
    var builder = CallBuilder.init(.apple_arm64, 0x1000, &stack);
    var index: u32 = 0;
    while (index < 8) : (index += 1) {
        builder.push(.sint64, index);
        builder.push(.double, bits(@floatFromInt(index)));
    }
    builder.push(.sint8, 0x11);
    builder.push(.sint16, 0x2233);
    builder.push(.sint32, 0x4455_6677);
    builder.push(.double, bits(2));
    const bytes = std.mem.sliceAsBytes(stack[0..3]);
    try testing.expectEqual(@as(u8, 0x11), bytes[0]);
    try testing.expectEqual(@as(u16, 0x2233), std.mem.readInt(u16, bytes[2..4], .little));
    try testing.expectEqual(@as(u32, 0x4455_6677), std.mem.readInt(u32, bytes[4..8], .little));
    try testing.expectEqual(bits(2), stack[1]);
    try testing.expectEqual(@as(u64, 16), builder.stack_bytes);
    var reader: abi_module.CallbackArguments = .{
        .abi = .apple_arm64,
        .gp = &builder.frame.gp,
        .fp = &builder.frame.fp,
        .stack = bytes.ptr,
        .gp_used = 0,
        .fp_used = 0,
        .position = 0,
        .stack_bytes = 0,
    };
    index = 0;
    while (index < 8) : (index += 1) {
        try testing.expectEqual(@as(u64, index), reader.next(.sint64));
        try testing.expectEqual(bits(@floatFromInt(index)), reader.next(.double));
    }
    try testing.expectEqual(@as(u64, 0x11), reader.next(.sint8));
    try testing.expectEqual(@as(u64, 0x2233), reader.next(.sint16));
    try testing.expectEqual(@as(u64, 0x4455_6677), reader.next(.sint32));
    try testing.expectEqual(bits(2), reader.next(.double));
}

test "Windows places arguments by position and the others by register class" {
    var stack: [4]u64 = undefined;
    var builder = CallBuilder.init(.win64, 0x1000, &stack);
    builder.push(.double, bits(1));
    builder.push(.sint32, 2);
    builder.push(.float, float_bits(3));
    builder.push(.uint64, 4);
    builder.push(.double, bits(5));
    try testing.expectEqual(bits(1), builder.frame.fp[0]);
    try testing.expectEqual(@as(u64, 2), builder.frame.gp[1]);
    try testing.expectEqual(float_bits(3), builder.frame.fp[2]);
    try testing.expectEqual(@as(u64, 4), builder.frame.gp[3]);
    try testing.expectEqual(bits(5), stack[0]);
    var sysv = CallBuilder.init(.sysv_x86_64, 0x1000, &stack);
    sysv.push(.double, bits(1));
    sysv.push(.sint32, 2);
    sysv.push(.float, float_bits(3));
    try testing.expectEqual(bits(1), sysv.frame.fp[0]);
    try testing.expectEqual(float_bits(3), sysv.frame.fp[1]);
    try testing.expectEqual(@as(u64, 2), sysv.frame.gp[0]);
}

var seen_slot: u32 = 0;
var seen: [12]u64 = @splat(0);
var seen_types: []const Type = &.{};
var result_type: Type = .void;
var result_value: u64 = 0;

fn record(slot: u32, arguments: *abi_module.CallbackArguments, result: *abi_module.CallbackReturn) void {
    seen_slot = slot;
    for (seen_types, 0..) |kind, index| {
        seen[index] = arguments.next(kind);
    }
    abi_module.set_callback_return(result, result_type, result_value);
}

test "a thunk called natively reaches the handler with its slot, arguments and result" {
    abi_module.callback_handler = record;
    defer abi_module.callback_handler = null;
    defer abi_module.set_callback_abi(abi_module.default_abi(switch (builtin.os.tag) {
        .windows => 2,
        .macos => 1,
        else => 0,
    }));
    inline for (conventions) |convention| {
        abi_module.set_callback_abi(convention.abi);
        const zig = convention.zig;
        const Integers = *const fn (i32, i64, u8, i16, i64, i64, i64, i64, i64, i8) callconv(zig) i64;
        const integers: Integers = @ptrFromInt(abi_module.thunk_address(7));
        seen_types = &.{ .sint32, .sint64, .uint8, .sint16, .sint64, .sint64, .sint64, .sint64, .sint64, .sint8 };
        result_type = .sint64;
        result_value = @bitCast(@as(i64, -99));
        const got = integers(-1, 2, 250, -300, 5, 6, 7, 8, 9, -10);
        try testing.expectEqual(@as(i64, -99), got);
        try testing.expectEqual(@as(u32, 7), seen_slot);
        try testing.expectEqual(@as(u64, @bitCast(@as(i64, -1))), seen[0]);
        try testing.expectEqual(@as(u64, 2), seen[1]);
        try testing.expectEqual(@as(u64, 250), seen[2]);
        try testing.expectEqual(@as(u64, @bitCast(@as(i64, -300))), seen[3]);
        try testing.expectEqual(@as(u64, 9), seen[8]);
        try testing.expectEqual(@as(u64, @bitCast(@as(i64, -10))), seen[9]);

        const Floats = *const fn (f64, f32, f64, f64, f64, f64, f64, f64, f64, f64) callconv(zig) f64;
        const floats: Floats = @ptrFromInt(abi_module.thunk_address(abi_module.thunk_count - 1));
        seen_types = &.{ .double, .float, .double, .double, .double, .double, .double, .double, .double, .double };
        result_type = .double;
        result_value = bits(6.5);
        try testing.expectEqual(@as(f64, 6.5), floats(1, 2, 3, 4, 5, 6, 7, 8, 9, 10));
        try testing.expectEqual(abi_module.thunk_count - 1, seen_slot);
        try testing.expectEqual(bits(1), seen[0]);
        try testing.expectEqual(float_bits(2), seen[1]);
        try testing.expectEqual(bits(10), seen[9]);

        const Narrow = *const fn (f32) callconv(zig) u8;
        const narrow: Narrow = @ptrFromInt(abi_module.thunk_address(0));
        seen_types = &.{.float};
        result_type = .uint8;
        result_value = 0x1FF;
        try testing.expectEqual(@as(u8, 0xFF), narrow(0.25));
        try testing.expectEqual(float_bits(0.25), seen[0]);

        const Single = *const fn (f32) callconv(zig) f32;
        const single: Single = @ptrFromInt(abi_module.thunk_address(1));
        result_type = .float;
        result_value = float_bits(-2.5);
        try testing.expectEqual(@as(f32, -2.5), single(1));
    }
}

test "a thunk with no handler returns zero, and thunk slots come back from addresses" {
    abi_module.callback_handler = null;
    try testing.expectEqual(@as(?u32, 5), abi_module.thunk_slot(abi_module.thunk_address(5)));
    try testing.expectEqual(@as(?u32, null), abi_module.thunk_slot(abi_module.thunk_address(5) + 1));
    try testing.expectEqual(@as(?u32, null), abi_module.thunk_slot(1));
    try testing.expectEqual(@as(?u32, null), abi_module.thunk_slot(abi_module.thunk_address(0) + abi_module.thunk_count * abi_module.thunk_stride));
    if (builtin.cpu.arch == .x86_64 or builtin.cpu.arch == .aarch64) {
        const convention = conventions[0];
        abi_module.set_callback_abi(convention.abi);
        defer abi_module.set_callback_abi(abi_module.default_abi(switch (builtin.os.tag) {
            .windows => 2,
            .macos => 1,
            else => 0,
        }));
        const Plain = *const fn (i64) callconv(convention.zig) i64;
        const plain: Plain = @ptrFromInt(abi_module.thunk_address(3));
        try testing.expectEqual(@as(i64, 0), plain(5));
    }
    var result: abi_module.CallbackReturn = .{ 1, 2, 3, 4 };
    abi_module.set_callback_return(&result, .void, 9);
    try testing.expectEqual(abi_module.CallbackReturn{ 0, 0, 0, 0 }, result);
}
