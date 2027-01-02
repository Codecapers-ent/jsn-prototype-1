//
// Makes Bun.color over bun-color-core.zig: reads the input and the format and gives the colour
// in that format, a port of js_function_color in Bun 1.4.5's src/css_jsc/color_js.rs and of the
// colour depth in its src/bun_core/output.rs.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const core = @import("bun-color-core.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const node_shared = @import("node-shared.zig");
const node_url = @import("node-url.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");

const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;

//
// The formats a colour is written in.
//
pub const Format = enum {
    ansi,
    ansi_16,
    ansi_16m,
    ansi_256,
    css,
    hex,
    hex_upper,
    hsl,
    lab,
    number,
    rgb,
    rgba,
    rgb_array,
    rgba_array,
    rgb_object,
    rgba_object,
};

//
// The names of the formats, in the order Bun's message lists them.
//
pub const format_names = [_]struct { name: []const u8, format: Format }{
    .{ .name = "[r,g,b,a]", .format = .rgba_array },
    .{ .name = "[rgb]", .format = .rgb_array },
    .{ .name = "[rgba]", .format = .rgba_array },
    .{ .name = "{r,g,b}", .format = .rgb_object },
    .{ .name = "{rgb}", .format = .rgb_object },
    .{ .name = "{rgba}", .format = .rgba_object },
    .{ .name = "ansi_256", .format = .ansi_256 },
    .{ .name = "ansi-256", .format = .ansi_256 },
    .{ .name = "ansi_16", .format = .ansi_16 },
    .{ .name = "ansi-16", .format = .ansi_16 },
    .{ .name = "ansi_16m", .format = .ansi_16m },
    .{ .name = "ansi-16m", .format = .ansi_16m },
    .{ .name = "ansi-24bit", .format = .ansi_16m },
    .{ .name = "ansi-truecolor", .format = .ansi_16m },
    .{ .name = "ansi", .format = .ansi },
    .{ .name = "ansi256", .format = .ansi_256 },
    .{ .name = "css", .format = .css },
    .{ .name = "hex", .format = .hex },
    .{ .name = "HEX", .format = .hex_upper },
    .{ .name = "hsl", .format = .hsl },
    .{ .name = "lab", .format = .lab },
    .{ .name = "number", .format = .number },
    .{ .name = "rgb", .format = .rgb },
    .{ .name = "rgba", .format = .rgba },
};

//
// Defines color on the Bun object.
//
pub fn define_color(rt: *Runtime, bun: Value, state: Value) Thrown!void {
    _ = node_shared.define_method_on(rt, bun, "color", color_body, 2, state, true);
}

//
// Throws a TypeError with the code ERR_INVALID_ARG_TYPE.
//
pub fn throw_invalid_type(rt: *Runtime, message: []const u8) Thrown {
    const problem = errors.create_error(rt, .type_error, message);
    const code = node_shared.text_value(rt, "ERR_INVALID_ARG_TYPE");
    try node_shared.set_property(rt, problem, "code", code);
    rt.pending_exception = problem;
    return error.Thrown;
}

//
// Bun.color(input, format).
//
pub fn color_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const input = argument(call, 0);
    if (input == value_module.undefined_value) {
        const message = "Expected input to be a string, number, or object for 'color'.";
        return throw_invalid_type(rt, message);
    }
    const format = try read_format(rt, argument(call, 1));
    const color = try read_color(rt, input) orelse {
        return value_module.null_value;
    };
    return write_color(rt, color, format);
}

//
// Reads the format, css when there is none.
//
pub fn read_format(rt: *Runtime, value: Value) Thrown!Format {
    if (value_module.is_nullish(value)) {
        return .css;
    }
    if (!value_module.is_string(value)) {
        return throw_invalid_type(rt, "Expected format to be a string for 'color'.");
    }
    for (format_names) |entry| {
        if (string.equals_latin1(rt, value, entry.name)) {
            return entry.format;
        }
    }
    comptime var message: []const u8 = "format must be one of '" ++ format_names[0].name ++ "'";
    inline for (format_names[1..], 1..) |entry, index| {
        if (index + 1 == format_names.len) {
            message = message ++ " or '" ++ entry.name ++ "'";
        } else {
            message = message ++ ", '" ++ entry.name ++ "'";
        }
    }
    return throw_invalid_type(rt, message);
}

//
// Reads a colour from a number, an array, an object or text, or gives null when the text is none.
//
pub fn read_color(rt: *Runtime, input: Value) Thrown!?core.Color {
    if (value_module.is_number(input)) {
        const number = value_module.to_number_unchecked(input);
        const bits: u32 = @truncate(@as(u64, @bitCast(std.math.lossyCast(i64, number))));
        var alpha: u8 = 255;
        if (bits > 0x00ff_ffff) {
            alpha = @intCast(bits >> 24);
        }
        return simple_color(core.rgba_of_number(@truncate(bits), alpha));
    }
    if (object_layout.is_class(input, .array) or object_layout.is_class(input, .typed_array)) {
        const length = try conversions.length_of_array_like(rt, input);
        if (length != 3 and length != 4) {
            return errors.throw_error(rt, .@"error", "Expected array length 3 or 4");
        }
        var channels: [4]u8 = .{ 0, 0, 0, 255 };
        const names = [_][]const u8{ "[0]", "[1]", "[2]", "[3]" };
        for (channels[0..@intFromFloat(length)], 0..) |*channel, index| {
            const key = object.index_key(@intCast(index));
            const value = try object.get_property(rt, input, key);
            channel.* = try read_channel(rt, value, names[index]);
        }
        return simple_color(rgba_of_bytes(channels));
    }
    if (value_module.is_object(input)) {
        var channels: [4]u8 = .{ 0, 0, 0, 255 };
        const names = [_][]const u8{ "r", "g", "b" };
        for (channels[0..3], names) |*channel, name| {
            channel.* = try read_channel(rt, try node_shared.property(rt, input, name), name);
        }
        const alpha = try node_shared.property(rt, input, "a");
        if (value_module.is_number(alpha) and conversions.to_boolean(alpha)) {
            const scaled = value_module.to_number_unchecked(alpha) * 255.0;
            channels[3] = std.math.lossyCast(u8, scaled);
        }
        return simple_color(rgba_of_bytes(channels));
    }
    const allocator = node_url.allocator_of(rt);
    const text = try node_url.text_argument(rt, input);
    defer allocator.free(text);
    return core.parse(allocator, text) catch {
        node_url.out_of_memory(rt);
    };
}

//
// Gives a colour of 8 bits a channel as a colour.
//
pub fn simple_color(rgba: core.Rgba) core.Color {
    return .{ .simple = .{ .rgba = rgba } };
}

//
// Gives the colour of four bytes.
//
pub fn rgba_of_bytes(bytes: [4]u8) core.Rgba {
    return .{ .red = bytes[0], .green = bytes[1], .blue = bytes[2], .alpha = bytes[3] };
}

//
// color_int_from_js: reads a channel from 0 to 255.
//
pub fn read_channel(rt: *Runtime, value: Value, name: []const u8) Thrown!u8 {
    if (!value_module.is_number(value)) {
        var buffer: [64]u8 = undefined;
        const message = std.fmt.bufPrint(
            &buffer,
            "Expected {s} to be a integer for 'color'.",
            .{name},
        ) catch {
            unreachable;
        };
        return throw_invalid_type(rt, message);
    }
    return @intCast(std.math.clamp(try conversions.to_int32(rt, value), 0, 255));
}

//
// Gives a colour in a format. One that depends on the page, and one of color(), is always
// written as CSS, as in Bun.
//
pub fn write_color(rt: *Runtime, color: core.Color, given_format: Format) Thrown!Value {
    var format = given_format;
    if (format == .ansi) {
        format = try format_of_terminal(rt) orelse {
            return node_shared.text_value(rt, "");
        };
    }
    if (format != .css and color == .simple) {
        const simple = color.simple;
        const is_predefined = simple == .space and simple.space.form == .predefined;
        if (!is_predefined) {
            if (format == .hsl) {
                if (core.convert_simple(simple, .hsl)) |hsl| {
                    const held = core.resolve_missing(hsl);
                    const values = .{ held[0], held[1] * 100.0, held[2] * 100.0 };
                    return format_text(rt, "hsl({d}, {d}%, {d}%)", values);
                }
            } else if (format == .lab) {
                if (core.convert_simple(simple, .lab)) |lab| {
                    const held = core.resolve_missing(lab);
                    const values = .{ held[0] * 100.0, held[1], held[2] };
                    return format_text(rt, "lab({d}% {d} {d})", values);
                }
            } else if (core.convert_simple(simple, .srgb)) |srgb| {
                return write_rgba(rt, core.rgba_of_srgb(srgb), format);
            }
        }
    }
    const allocator = node_url.allocator_of(rt);
    const text = core.to_css(allocator, color) catch {
        node_url.out_of_memory(rt);
    };
    defer allocator.free(text);
    return node_shared.text_value(rt, text);
}

//
// Gives a formatted text as a string.
//
pub fn format_text(rt: *Runtime, comptime format: []const u8, values: anytype) Value {
    const allocator = node_url.allocator_of(rt);
    const text = std.fmt.allocPrint(allocator, format, values) catch {
        node_url.out_of_memory(rt);
    };
    defer allocator.free(text);
    return node_shared.text_value(rt, text);
}

//
// Gives a colour of 8 bits a channel in a format.
//
pub fn write_rgba(rt: *Runtime, rgba: core.Rgba, format: Format) Thrown!Value {
    const r = rgba.red;
    const g = rgba.green;
    const b = rgba.blue;
    const alpha = @as(f32, @floatFromInt(rgba.alpha)) / 255.0;
    switch (format) {
        .rgb_object, .rgba_object => {
            const made = object.create_plain_object(rt);
            try node_shared.set_property(rt, made, "r", byte_value(r));
            try node_shared.set_property(rt, made, "g", byte_value(g));
            try node_shared.set_property(rt, made, "b", byte_value(b));
            if (format == .rgba_object) {
                try node_shared.set_property(rt, made, "a", value_module.from_number(alpha));
            }
            return made;
        },
        .rgb_array, .rgba_array => {
            const made = node_shared.make_array(rt);
            for ([_]u8{ r, g, b }) |channel| {
                _ = try node_shared.array_push(rt, made, byte_value(channel));
            }
            if (format == .rgba_array) {
                _ = try node_shared.array_push(rt, made, byte_value(rgba.alpha));
            }
            return made;
        },
        .number => {
            const number = @as(u32, r) << 16 | @as(u32, g) << 8 | b;
            return value_module.from_number(@floatFromInt(number));
        },
        .hex => {
            return format_text(rt, "#{x:0>2}{x:0>2}{x:0>2}", .{ r, g, b });
        },
        .hex_upper => {
            return format_text(rt, "#{X:0>2}{X:0>2}{X:0>2}", .{ r, g, b });
        },
        .rgb => {
            return format_text(rt, "rgb({d}, {d}, {d})", .{ r, g, b });
        },
        .rgba => {
            return format_text(rt, "rgba({d}, {d}, {d}, {d})", .{ r, g, b, alpha });
        },
        .ansi_16 => {
            const index = ansi_16_colors[ansi_256_index(r, g, b)];
            var code = index + 30;
            if (index >= 8) {
                code = index + 82;
            }
            return format_text(rt, "\x1b[{d}m", .{code});
        },
        .ansi_256 => {
            return format_text(rt, "\x1b[38;5;{d}m", .{ansi_256_index(r, g, b)});
        },
        .ansi_16m => {
            return format_text(rt, "\x1b[38;2;{d};{d};{d}m", .{ r, g, b });
        },
        .ansi, .css, .hsl, .lab => unreachable,
    }
}

//
// Gives a byte as a number value.
//
pub fn byte_value(byte: u8) Value {
    return value_module.from_number(@floatFromInt(byte));
}

//
// The square of the distance between two colours.
//
pub fn distance(left: [3]i32, right: [3]i32) i32 {
    var sum: i32 = 0;
    for (left, right) |a, b| {
        sum += (a - b) * (a - b);
    }
    return sum;
}

//
// ansi256::get: the index of the nearest of the terminal's 256 colours, in its cube or its greys.
//
pub fn ansi_256_index(r: u8, g: u8, b: u8) u8 {
    const levels = [_]i32{ 0x00, 0x5f, 0x87, 0xaf, 0xd7, 0xff };
    const wanted = [3]i32{ r, g, b };
    var steps: [3]u8 = undefined;
    var cube: [3]i32 = undefined;
    for (wanted, &steps, &cube) |channel, *step, *level| {
        if (channel < 48) {
            step.* = 0;
        } else if (channel < 114) {
            step.* = 1;
        } else {
            step.* = @intCast(@divTrunc(channel - 35, 40));
        }
        level.* = levels[step.*];
    }
    const cube_index = 16 + 36 * steps[0] + 6 * steps[1] + steps[2];
    const average = @divTrunc(wanted[0] + wanted[1] + wanted[2], 3);
    var grey_index: i32 = 23;
    if (average <= 238) {
        grey_index = @divTrunc(@max(average - 3, 0), 10);
    }
    const grey: [3]i32 = @splat(8 + 10 * grey_index);
    if (distance(grey, wanted) < distance(cube, wanted)) {
        return @intCast(232 + grey_index);
    }
    return cube_index;
}

//
// The nearest of the terminal's 16 colours to each of its 256.
//
pub const ansi_16_colors = [256]u8{
    0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15,
    0, 4, 4, 4, 12, 12, 2, 6, 4, 4, 12, 12, 2, 2, 6, 4,
    12, 12, 2, 2, 2, 6, 12, 12, 10, 10, 10, 10, 14, 12, 10, 10,
    10, 10, 10, 14, 1, 5, 4, 4, 12, 12, 3, 8, 4, 4, 12, 12,
    2, 2, 6, 4, 12, 12, 2, 2, 2, 6, 12, 12, 10, 10, 10, 10,
    14, 12, 10, 10, 10, 10, 10, 14, 1, 1, 5, 4, 12, 12, 1, 1,
    5, 4, 12, 12, 3, 3, 8, 4, 12, 12, 2, 2, 2, 6, 12, 12,
    10, 10, 10, 10, 14, 12, 10, 10, 10, 10, 10, 14, 1, 1, 1, 5,
    12, 12, 1, 1, 1, 5, 12, 12, 1, 1, 1, 5, 12, 12, 3, 3,
    3, 7, 12, 12, 10, 10, 10, 10, 14, 12, 10, 10, 10, 10, 10, 14,
    9, 9, 9, 9, 13, 12, 9, 9, 9, 9, 13, 12, 9, 9, 9, 9,
    13, 12, 9, 9, 9, 9, 13, 12, 11, 11, 11, 11, 7, 12, 10, 10,
    10, 10, 10, 14, 9, 9, 9, 9, 9, 13, 9, 9, 9, 9, 9, 13,
    9, 9, 9, 9, 9, 13, 9, 9, 9, 9, 9, 13, 9, 9, 9, 9,
    9, 13, 11, 11, 11, 11, 11, 15, 0, 0, 0, 0, 0, 0, 8, 8,
    8, 8, 8, 8, 7, 7, 7, 7, 7, 7, 15, 15, 15, 15, 15, 15,
};

//
// compute_color_depth: the ansi format the environment says the terminal shows, or null for none.
//
pub fn format_of_terminal(rt: *Runtime) Thrown!?Format {
    const process = try node_shared.read_global(rt, "process");
    const env = try node_shared.property(rt, process, "env");
    const force = try node_shared.property(rt, env, "FORCE_COLOR");
    if (value_module.is_string(force)) {
        if (string.equals_latin1(rt, force, "0") or string.equals_latin1(rt, force, "false")) {
            return null;
        }
        if (string.equals_latin1(rt, force, "2")) {
            return .ansi_256;
        }
        if (string.equals_latin1(rt, force, "3")) {
            return .ansi_16m;
        }
        return .ansi_16;
    }
    const no_color = try node_shared.property(rt, env, "NO_COLOR");
    if (value_module.is_string(no_color) and !string.equals_latin1(rt, no_color, "0") and
        !string.equals_latin1(rt, no_color, "false"))
    {
        return null;
    }
    const term_value = try node_shared.property(rt, env, "TERM");
    const allocator = node_url.allocator_of(rt);
    var term: []u8 = &.{};
    if (value_module.is_string(term_value)) {
        term = node_url.utf8_of_string(rt, term_value);
    }
    defer allocator.free(term);
    if (std.mem.eql(u8, term, "dumb")) {
        return null;
    }
    if (value_module.is_string(try node_shared.property(rt, env, "TMUX"))) {
        return .ansi_16m;
    }
    if (value_module.is_string(try node_shared.property(rt, env, "CI"))) {
        return .ansi_16;
    }
    const program = try node_shared.property(rt, env, "TERM_PROGRAM");
    if (value_module.is_string(program)) {
        for ([_][]const u8{ "ghostty", "MacTerm", "WezTerm", "HyperTerm", "iTerm.app" }) |name| {
            if (string.equals_latin1(rt, program, name)) {
                return .ansi_16m;
            }
        }
    }
    const color_term = try node_shared.property(rt, env, "COLORTERM");
    const has_color_term = value_module.is_string(color_term);
    if (has_color_term and (string.equals_latin1(rt, color_term, "truecolor") or
        string.equals_latin1(rt, color_term, "24bit")))
    {
        return .ansi_16m;
    }
    if (std.mem.startsWith(u8, term, "xterm-256")) {
        return .ansi_256;
    }
    for ([_][]const u8{ "mosh", "terminator", "xterm-ghostty", "rxvt-unicode-24bit" }) |name| {
        if (std.mem.eql(u8, term, name)) {
            return .ansi_16m;
        }
    }
    const exact = [_][]const u8{ "st", "hurd", "eterm", "gnome", "kterm", "putty", "dtterm" };
    for (exact ++ [_][]const u8{ "cygwin", "mlterm", "jfbterm", "konsole" }) |name| {
        if (std.mem.eql(u8, term, name)) {
            return .ansi_16;
        }
    }
    const parts = [_][]const u8{ "con", "ansi", "rxvt", "color", "linux", "vt100", "xterm" };
    for (parts ++ [_][]const u8{"screen"}) |part| {
        if (std.mem.indexOf(u8, term, part) != null) {
            return .ansi_16;
        }
    }
    if (has_color_term) {
        return .ansi_16;
    }
    return null;
}

test {
    _ = @import("bun-color.test.zig");
}
