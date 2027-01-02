//
// Tests bun-color.zig: the inputs and formats of Bun.color with what Bun 1.4.5 gives for them.
//

const std = @import("std");
const bun_color = @import("bun-color.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const string = @import("../string.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;

test "Bun.color writes each format" {
    var held: test_runtime.TestRuntime = undefined;
    held.init();
    defer held.deinit();
    const rt = held.rt;
    const bun = object.create_plain_object(rt);
    try bun_color.define_color(rt, bun, node_shared.make_state(rt));
    const cases = [_][3][]const u8{
        .{ "#abcd", "rgba", "rgba(170, 187, 204, 0.8666667)" },
        .{ "#abcd", "HEX", "#AABBCC" },
        .{ "#abcd", "hsl", "hsl(210, 25%, 73.333336%)" },
        .{ "red", "lab", "lab(54.290546% 80.80492 69.89099)" },
        .{ "red", "ansi-16", "\x1b[91m" },
        .{ "#abc", "ansi-256", "\x1b[38;5;146m" },
        .{ "canvas", "hex", "canvas" },
        .{ "color(srgb .5 .2 .1)", "rgb", "color(srgb .5 .2 .1)" },
    };
    for (cases) |case| {
        const input = test_runtime.text(rt, case[0]);
        const format = test_runtime.text(rt, case[1]);
        const found = try node_shared.call_method(rt, bun, "color", &.{ input, format });
        try testing.expect(string.equals_latin1(rt, found, case[2]));
    }
    const number = value_module.from_number(0xff00ff);
    const magenta = try node_shared.call_method(rt, bun, "color", &.{number});
    try testing.expect(string.equals_latin1(rt, magenta, "#f0f"));
    try testing.expectError(error.Thrown, node_shared.call_method(rt, bun, "color", &.{}));
}
