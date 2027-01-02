//
// Tests bun-color-core.zig: colours of each syntax with what Bun 1.4.5 writes for them.
//

const std = @import("std");
const color_core = @import("bun-color-core.zig");

const testing = std.testing;

test "colours are written as Bun writes them" {
    const cases = [_][2]?[]const u8{
        .{ "#12345678", "#12345678" },
        .{ "RED", null },
        .{ "rgb(1 2 3 / 50%)", "#01020380" },
        .{ "hsl(120, 50%, 50%)", "#40bf40" },
        .{ "hwb(10 60% 60%)", "gray" },
        .{ "oklch(60% .2 30 / 0.5)", "oklch(60% .2 30 / .5)" },
        .{ "color-mix(in lab, red, blue 20%)", "lab(49.3461% 78.3014 33.5069)" },
        .{ "color-mix(in oklab, red 10%, blue 20%)", "oklab(51.0661% .0533163 -.165737 / .3)" },
        .{ "rgb(from light-dark(red,blue) r g b)", "light-dark(red, #00f)" },
        .{ "lch(from red l c h)", "lch(54.2905% 106.837 40.8577)" },
        .{ "rgb(calc((1 + 2) * 3) 2 3)", "#090203" },
        .{ "hsl(atan2(1px,1px) 50% 50%)", "#bf9f40" },
        .{ "rgb(min(1,2) max(3,4) clamp(1,2,3))", null },
        .{ "lab(0.5% 1e10 1e-10)", "lab(.5% 10000000000 1e-10)" },
        .{ "r\\65 d", "red" },
        .{ "rgb(1 2 3", "#010203" },
    };
    for (cases) |case| {
        const parsed = try color_core.parse(testing.allocator, case[0].?);
        if (case[1]) |expected| {
            const text = try color_core.to_css(testing.allocator, parsed.?);
            defer testing.allocator.free(text);
            try testing.expectEqualStrings(expected, text);
        } else {
            try testing.expectEqual(null, parsed);
        }
    }
}

test "a Lab colour converts to HSL by way of sRGB" {
    const parsed = try color_core.parse(testing.allocator, "lab(50% 40 -20)");
    const hsl = color_core.convert_simple(parsed.?.simple, .hsl).?;
    try testing.expectEqual(@as(f32, 312.49493), hsl[0]);
}
