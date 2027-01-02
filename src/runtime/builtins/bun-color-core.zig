//
// Parses a CSS colour, converts it between colour spaces and writes it as CSS, for Bun.color: a
// port of Bun 1.4.5's src/css/values/color.rs and color_generated.rs, with no browser targets,
// as Bun.color has none.
//

const std = @import("std");
const calc = @import("bun-css-calc.zig");
const color_names = @import("bun-color-names.zig");
const css_parser = @import("bun-css-parser.zig");
const matrices = @import("bun-color-matrices.zig");

const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;
const ChannelTable = calc.Channels;
const Name = css_parser.Name;
const ParseError = css_parser.ParseError;
const Parser = css_parser.Parser;
const clamp_hue = calc.euclidean_remainder;
const nan = std.math.nan(f32);

//
// A colour of 8 bits a channel.
//
pub const Rgba = struct {
    red: u8,
    green: u8,
    blue: u8,
    alpha: u8,
};

//
// The colour spaces.
//
pub const Space = enum {
    lab,
    lch,
    oklab,
    oklch,
    srgb,
    srgb_linear,
    p3,
    a98,
    prophoto,
    rec2020,
    xyz50,
    xyz65,
    hsl,
    hwb,
};

//
// A colour in a space: its three channels and its alpha, of which a missing one is no number.
//
pub const Channels = [4]f32;

//
// How a colour of a space was written, which says how it is written back: by a function of its
// own, by color(), or by rgb(), hsl() or hwb() with a missing channel.
//
pub const Form = enum {
    lab,
    predefined,
    float,
};

//
// A colour in a space.
//
pub const SpaceColor = struct {
    form: Form,
    space: Space,
    channels: Channels,
};

//
// A colour that is not light-dark(). A system colour is an index into the names.
//
pub const Simple = union(enum) {
    current_color,
    rgba: Rgba,
    space: SpaceColor,
    system: usize,
};

//
// A colour.
//
pub const Color = union(enum) {
    simple: Simple,
    light_dark: [2]Simple,
};

//
// The functions whose arguments are the channels of a space.
//
pub const ColorFunction = enum {
    lab,
    oklab,
    lch,
    oklch,
    hsl,
    hwb,
    rgb,
};

//
// The ways to go round the hue circle in color-mix().
//
pub const HueMethod = enum {
    shorter,
    longer,
    increasing,
    decreasing,
    specified,
};

//
// The spaces color-mix() mixes in.
//
pub const MixSpace = enum {
    srgb,
    srgb_linear,
    lab,
    oklab,
    xyz,
    xyz_d50,
    xyz_d65,
    hsl,
    hwb,
    lch,
    oklch,
};

//
// A number or a percentage of a channel.
//
pub const Component = struct {
    is_percentage: bool,
    value: f32,
};

//
// Parses the colour at the start of `text`, or gives null when there is none. What follows it is
// ignored, as Bun.color ignores it.
//
pub fn parse(allocator: Allocator, text: []const u8) Allocator.Error!?Color {
    var parser: Parser = .{ .source = text, .allocator = allocator };
    return parser.attempt(Color, parser.state(), parse_color(&parser));
}

//
// CssColor::parse: parses a colour.
//
pub fn parse_color(parser: *Parser) ParseError!Color {
    const token = try parser.next();
    switch (token) {
        .hash => |name| {
            const rgba = parse_hash(name.text()) orelse {
                return error.Invalid;
            };
            return .{ .simple = .{ .rgba = rgba } };
        },
        .ident => |name| {
            return .{ .simple = try parse_keyword(name) };
        },
        .function => |name| {
            const saved = try parser.enter_block();
            return parser.leave_block(Color, saved, parse_function(parser, name));
        },
        else => {
            return error.Invalid;
        },
    }
}

//
// Gives the colour of a keyword. The named colours are matched with their case, as Bun does.
//
pub fn parse_keyword(name: Name) ParseError!Simple {
    if (name.is("currentcolor")) {
        return .current_color;
    }
    if (name.is("transparent")) {
        return .{ .rgba = .{ .red = 0, .green = 0, .blue = 0, .alpha = 0 } };
    }
    for (color_names.named_colors) |named| {
        if (std.mem.eql(u8, named.name, name.text())) {
            return .{ .rgba = rgba_of_number(named.rgb, 255) };
        }
    }
    for (color_names.system_colors, 0..) |system, index| {
        if (name.is(system)) {
            return .{ .system = index };
        }
    }
    return error.Invalid;
}

//
// Gives the colour of a number 0xRRGGBB and an alpha.
//
pub fn rgba_of_number(number: u24, alpha: u8) Rgba {
    return .{
        .red = @intCast(number >> 16),
        .green = @intCast((number >> 8) & 0xff),
        .blue = @intCast(number & 0xff),
        .alpha = alpha,
    };
}

//
// Parses the digits of a hex colour.
//
pub fn parse_hash(digits: []const u8) ?Rgba {
    if (digits.len != 3 and digits.len != 4 and digits.len != 6 and digits.len != 8) {
        return null;
    }
    var bytes: [4]u8 = .{ 0, 0, 0, 255 };
    const is_short = digits.len <= 4;
    for (digits, 0..) |digit, index| {
        const value = std.fmt.charToDigit(digit, 16) catch {
            return null;
        };
        if (is_short) {
            bytes[index] = value * 17;
        } else if (index % 2 == 0) {
            bytes[index / 2] = value * 16;
        } else {
            bytes[index / 2] += value;
        }
    }
    return .{ .red = bytes[0], .green = bytes[1], .blue = bytes[2], .alpha = bytes[3] };
}

//
// parse_color_function: parses the arguments of a colour function.
//
pub fn parse_function(parser: *Parser, name: Name) ParseError!Color {
    if (name.is("hsla")) {
        return parse_relative(parser, .hsl);
    }
    if (name.is("rgba")) {
        return parse_relative(parser, .rgb);
    }
    if (calc.unit_named(ColorFunction, name)) |function| {
        return parse_relative(parser, function);
    }
    if (name.is("color")) {
        return parse_predefined(parser);
    }
    if (name.is("color-mix")) {
        return parse_color_mix(parser);
    }
    if (name.is("light-dark")) {
        const light = try parse_color(parser);
        try parser.expect_comma();
        const dark = try parse_color(parser);
        return .{ .light_dark = .{ side_of(light, 0), side_of(dark, 1) } };
    }
    return error.Invalid;
}

//
// Gives a colour for the light (0) or the dark (1) scheme.
//
pub fn side_of(color: Color, side: usize) Simple {
    return switch (color) {
        .simple => |simple| simple,
        .light_dark => |sides| sides[side],
    };
}

//
// The space a colour function's channels are in.
//
pub fn space_of_function(function: ColorFunction) Space {
    return switch (function) {
        .lab => .lab,
        .oklab => .oklab,
        .lch => .lch,
        .oklch => .oklch,
        .hsl => .hsl,
        .hwb => .hwb,
        .rgb => .srgb,
    };
}

//
// Parses `from` and a colour, when they are next.
//
pub fn parse_origin(parser: *Parser) ParseError!?Color {
    const start = parser.state();
    if (try parser.attempt(void, start, parser.expect_ident_matching("from")) == null) {
        return null;
    }
    return try parse_color(parser);
}

//
// ComponentParser::parse_relative: parses the channels of a colour function, whose names stand
// for the channels of the colour after `from`.
//
pub fn parse_relative(parser: *Parser, function: ColorFunction) ParseError!Color {
    const origin = try parse_origin(parser) orelse {
        return .{ .simple = try parse_channels(parser, null, function) };
    };
    switch (origin) {
        .simple => |simple| {
            return .{ .simple = try parse_channels_from(parser, simple, function) };
        },
        .light_dark => |sides| {
            const start = parser.state();
            const light = try parse_channels_from(parser, sides[0], function);
            parser.reset(start);
            const dark = try parse_channels_from(parser, sides[1], function);
            return .{ .light_dark = .{ light, dark } };
        },
    }
}

//
// Parses the channels of a colour function relative to a colour.
//
pub fn parse_channels_from(
    parser: *Parser,
    origin: Simple,
    function: ColorFunction,
) ParseError!Simple {
    const space = space_of_function(function);
    const channels = convert_simple(origin, space) orelse {
        return error.Invalid;
    };
    var table = channel_table(space, resolve(space, channels));
    if (space == .lch or space == .oklch) {
        table.values[2] = clamp_hue(table.values[2], 360.0);
    }
    return parse_channels(parser, &table, function);
}

//
// The names, values and types of the channels of a colour. srgb-linear's red counts as an angle,
// as it does in Bun.
//
pub fn channel_table(space: Space, channels: Channels) ChannelTable {
    const percentage = calc.channel_percentage;
    const number = calc.channel_number;
    const angle = calc.channel_angle;
    const names: [3][]const u8 = switch (space) {
        .lab, .oklab => .{ "l", "a", "b" },
        .lch, .oklch => .{ "l", "c", "h" },
        .hsl => .{ "h", "s", "l" },
        .hwb => .{ "h", "w", "b" },
        .xyz50, .xyz65 => .{ "x", "y", "z" },
        else => .{ "r", "g", "b" },
    };
    const types: [3]u8 = switch (space) {
        .lab, .oklab => .{ percentage, number, number },
        .lch, .oklch => .{ percentage, number, angle },
        .hsl, .hwb, .srgb_linear => .{ angle, percentage, percentage },
        else => .{ percentage, percentage, percentage },
    };
    return .{ .names = names, .values = channels, .types = types };
}

//
// Parses the channels of a colour function.
//
pub fn parse_channels(
    parser: *Parser,
    table: ?*const ChannelTable,
    function: ColorFunction,
) ParseError!Simple {
    const space = space_of_function(function);
    switch (function) {
        .lab, .oklab => {
            const l = clamp(try parse_percentage(parser, table), 0.0, std.math.floatMax(f32));
            const a = try parse_number(parser, table);
            const b = try parse_number(parser, table);
            const alpha = try parse_alpha(parser, table);
            return space_color(.lab, space, .{ l, a, b, alpha });
        },
        .lch, .oklch => {
            const l = clamp(try parse_percentage(parser, table), 0.0, std.math.floatMax(f32));
            const c = clamp(try parse_number(parser, table), 0.0, std.math.floatMax(f32));
            const h = try parse_hue(parser, table);
            const alpha = try parse_alpha(parser, table);
            return space_color(.lab, space, .{ l, c, h, alpha });
        },
        .hsl, .hwb => {
            return parse_hue_channels(parser, table, space);
        },
        .rgb => {
            return parse_rgb(parser, table);
        },
    }
}

//
// Makes a colour of a space.
//
pub fn space_color(form: Form, space: Space, channels: Channels) Simple {
    return .{ .space = .{ .form = form, .space = space, .channels = channels } };
}

//
// Returns whether a channel is missing.
//
pub fn has_missing(channels: Channels) bool {
    for (channels) |channel| {
        if (std.math.isNan(channel)) {
            return true;
        }
    }
    return false;
}

//
// parse_hsl_hwb: parses the channels of hsl() and hwb(), of which only hsl() may use commas.
//
pub fn parse_hue_channels(
    parser: *Parser,
    table: ?*const ChannelTable,
    space: Space,
) ParseError!Simple {
    const h = try parse_hue(parser, table);
    var is_legacy = false;
    if (space == .hsl and table == null and !std.math.isNan(h)) {
        const start = parser.state();
        is_legacy = try parser.attempt(void, start, parser.expect_comma()) != null;
    }
    const a = clamp(try parse_percentage(parser, table), 0.0, 1.0);
    if (is_legacy) {
        try parser.expect_comma();
    }
    const b = clamp(try parse_percentage(parser, table), 0.0, 1.0);
    if (is_legacy and (std.math.isNan(a) or std.math.isNan(b))) {
        return error.Invalid;
    }
    const channels: Channels = .{ h, a, b, try parse_any_alpha(parser, table, is_legacy) };
    if (has_missing(channels)) {
        return space_color(.float, space, channels);
    }
    return .{ .rgba = rgba_of_srgb(convert(space, .srgb, channels)) };
}

//
// parse_rgb: parses the channels of rgb(), with commas or without.
//
pub fn parse_rgb(parser: *Parser, table: ?*const ChannelTable) ParseError!Simple {
    const red = try parse_component(parser, table);
    var is_legacy = false;
    if (table == null and !std.math.isNan(red.value)) {
        const start = parser.state();
        is_legacy = try parser.attempt(void, start, parser.expect_comma()) != null;
    }
    var channels: Channels = undefined;
    if (is_legacy) {
        channels[0] = legacy_channel(red);
        channels[1] = try parse_legacy_channel(parser, red.is_percentage);
        try parser.expect_comma();
        channels[2] = try parse_legacy_channel(parser, red.is_percentage);
        if (std.math.isNan(channels[1]) or std.math.isNan(channels[2])) {
            return error.Invalid;
        }
    } else {
        channels[0] = unit_channel(red);
        channels[1] = unit_channel(try parse_component(parser, table));
        channels[2] = unit_channel(try parse_component(parser, table));
    }
    channels[3] = try parse_any_alpha(parser, table, is_legacy);
    if (has_missing(channels)) {
        return space_color(.float, .srgb, channels);
    }
    if (is_legacy) {
        return .{ .rgba = .{
            .red = @intFromFloat(channels[0]),
            .green = @intFromFloat(channels[1]),
            .blue = @intFromFloat(channels[2]),
            .alpha = byte_of_unit(channels[3]),
        } };
    }
    return .{ .rgba = rgba_of_floats(channels) };
}

//
// Parses the second or third channel of an rgb() with commas, of the kind the first was.
//
pub fn parse_legacy_channel(parser: *Parser, is_percentage: bool) ParseError!f32 {
    if (is_percentage) {
        const value = try parse_percentage(parser, null);
        return legacy_channel(.{ .is_percentage = true, .value = value });
    }
    const value = try parse_number(parser, null);
    return legacy_channel(.{ .is_percentage = false, .value = value });
}

//
// A channel of an rgb() with commas, from 0 to 255.
//
pub fn legacy_channel(component: Component) f32 {
    var value = component.value;
    if (component.is_percentage) {
        value *= 255.0;
    }
    return clamp(@round(value), 0.0, 255.0);
}

//
// A channel of an rgb() without commas, from 0 to 1.
//
pub fn unit_channel(component: Component) f32 {
    if (component.is_percentage) {
        return clamp(component.value, 0.0, 1.0);
    }
    return clamp(@round(component.value), 0.0, 255.0) / 255.0;
}

//
// f32::clamp, which keeps a value that is no number.
//
pub fn clamp(value: f32, lowest: f32, highest: f32) f32 {
    if (value < lowest) {
        return lowest;
    }
    if (value > highest) {
        return highest;
    }
    return value;
}

//
// Parses an alpha after a comma or a slash, which is 1 when there is none.
//
pub fn parse_any_alpha(
    parser: *Parser,
    table: ?*const ChannelTable,
    is_legacy: bool,
) ParseError!f32 {
    if (!is_legacy) {
        return parse_alpha(parser, table);
    }
    if (try parser.is_exhausted()) {
        return 1.0;
    }
    try parser.expect_comma();
    return clamp((try parse_component(parser, table)).value, 0.0, 1.0);
}

//
// Parses an alpha after a slash.
//
pub fn parse_alpha(parser: *Parser, table: ?*const ChannelTable) ParseError!f32 {
    const start = parser.state();
    if (try parser.attempt(void, start, parser.expect_delim('/')) == null) {
        return 1.0;
    }
    return clamp((try parse_component(parser, table)).value, 0.0, 1.0);
}

//
// Parses the keyword `none`, a missing channel.
//
pub fn parse_none(parser: *Parser) ParseError!f32 {
    try parser.expect_ident_matching("none");
    return nan;
}

//
// Parses the name of a channel, when it is of an allowed type.
//
pub fn parse_channel_name(
    parser: *Parser,
    table: *const ChannelTable,
    allowed: u8,
) ParseError!f32 {
    return table.get(try parser.expect_ident(), allowed) orelse {
        return error.Invalid;
    };
}

//
// Parses a math function on channels that gives a plain number.
//
pub fn parse_channel_number(
    parser: *Parser,
    table: *const ChannelTable,
    allowed: u8,
) ParseError!f32 {
    const idents: calc.Idents = .{ .channels = table, .allowed = allowed, .kind = .number };
    const node = try calc.Calc(calc.Number).parse_with(parser, idents);
    return (try calc.Number.from_node(node)).value;
}

//
// Parses a math function on channels that gives a percentage.
//
pub fn parse_channel_percentage(
    parser: *Parser,
    table: *const ChannelTable,
    allowed: u8,
) ParseError!f32 {
    const idents: calc.Idents = .{ .channels = table, .allowed = allowed, .kind = .percentage };
    const node = try calc.Calc(calc.Percentage).parse_with(parser, idents);
    if (node != .value) {
        return error.Invalid;
    }
    return node.value.value;
}

//
// Parses a math function on channels that gives an angle, in degrees.
//
pub fn parse_channel_angle(
    parser: *Parser,
    table: *const ChannelTable,
    allowed: u8,
) ParseError!f32 {
    const idents: calc.Idents = .{ .channels = table, .allowed = allowed, .kind = .angle };
    const node = try calc.Calc(calc.Angle).parse_with(parser, idents);
    return (try calc.Angle.from_node(node)).to_degrees();
}

//
// Parses a number or a percentage. Channels of a relative colour count as percentages.
//
pub fn parse_component(parser: *Parser, table: ?*const ChannelTable) ParseError!Component {
    const start = parser.state();
    if (table) |channels| {
        const allowed = calc.channel_percentage | calc.channel_number;
        const named = parse_channel_name(parser, channels, allowed);
        if (try parser.attempt(f32, start, named)) |value| {
            return .{ .is_percentage = true, .value = value };
        }
        const number = parse_channel_number(parser, channels, allowed);
        if (try parser.attempt(f32, start, number)) |value| {
            return .{ .is_percentage = true, .value = value };
        }
        const percentage = parse_channel_percentage(parser, channels, allowed);
        if (try parser.attempt(f32, start, percentage)) |value| {
            return .{ .is_percentage = true, .value = value };
        }
    }
    if (try parser.attempt(calc.Number, start, calc.Number.parse(parser))) |number| {
        return .{ .is_percentage = false, .value = number.value };
    }
    const percentage = calc.Percentage.parse(parser);
    if (try parser.attempt(calc.Percentage, start, percentage)) |value| {
        return .{ .is_percentage = true, .value = value.value };
    }
    return .{ .is_percentage = false, .value = try parse_none(parser) };
}

//
// Parses a hue: an angle, or a number of degrees.
//
pub fn parse_hue(parser: *Parser, table: ?*const ChannelTable) ParseError!f32 {
    const start = parser.state();
    if (table) |channels| {
        const allowed = calc.channel_angle | calc.channel_number;
        const named = parse_channel_name(parser, channels, allowed);
        if (try parser.attempt(f32, start, named)) |value| {
            return value;
        }
        const number = parse_channel_number(parser, channels, allowed);
        if (try parser.attempt(f32, start, number)) |value| {
            return value;
        }
        const angle = parse_channel_angle(parser, channels, allowed);
        if (try parser.attempt(f32, start, angle)) |value| {
            return value;
        }
    }
    if (try parser.attempt(calc.Angle, start, calc.Angle.parse(parser))) |angle| {
        return angle.to_degrees();
    }
    if (try parser.attempt(calc.Number, start, calc.Number.parse(parser))) |number| {
        return number.value;
    }
    return parse_none(parser);
}

//
// Parses a percentage.
//
pub fn parse_percentage(parser: *Parser, table: ?*const ChannelTable) ParseError!f32 {
    const start = parser.state();
    if (table) |channels| {
        const allowed = calc.channel_percentage;
        const named = parse_channel_name(parser, channels, allowed);
        if (try parser.attempt(f32, start, named)) |value| {
            return value;
        }
        const percentage = parse_channel_percentage(parser, channels, allowed);
        if (try parser.attempt(f32, start, percentage)) |value| {
            return value;
        }
    }
    const percentage = calc.Percentage.parse(parser);
    if (try parser.attempt(calc.Percentage, start, percentage)) |value| {
        return value.value;
    }
    return parse_none(parser);
}

//
// Parses a number.
//
pub fn parse_number(parser: *Parser, table: ?*const ChannelTable) ParseError!f32 {
    const start = parser.state();
    if (table) |channels| {
        const allowed = calc.channel_number;
        const named = parse_channel_name(parser, channels, allowed);
        if (try parser.attempt(f32, start, named)) |value| {
            return value;
        }
        const number = parse_channel_number(parser, channels, allowed);
        if (try parser.attempt(f32, start, number)) |value| {
            return value;
        }
    }
    if (try parser.attempt(calc.Number, start, calc.Number.parse(parser))) |number| {
        return number.value;
    }
    return parse_none(parser);
}

//
// parse_predefined: parses the arguments of color().
//
pub fn parse_predefined(parser: *Parser) ParseError!Color {
    const origin = try parse_origin(parser);
    const name = try parser.expect_ident();
    const color = origin orelse {
        return .{ .simple = try parse_predefined_from(parser, name, null) };
    };
    switch (color) {
        .simple => |simple| {
            return .{ .simple = try parse_predefined_from(parser, name, simple) };
        },
        .light_dark => |sides| {
            const start = parser.state();
            const light = try parse_predefined_from(parser, name, sides[0]);
            parser.reset(start);
            const dark = try parse_predefined_from(parser, name, sides[1]);
            return .{ .light_dark = .{ light, dark } };
        },
    }
}

//
// The space a name in color() is. Bun reads a98-rgb only as the space of a relative colour's
// channels, and the colour itself as a99-rgb, so no A98 colour can be relative.
//
pub fn predefined_space(name: Name, is_relative: bool) ?Space {
    if (name.is("srgb")) {
        return .srgb;
    }
    if (name.is("srgb-linear")) {
        return .srgb_linear;
    }
    if (name.is("display-p3")) {
        return .p3;
    }
    if (name.is("a99-rgb") and !is_relative) {
        return .a98;
    }
    if (name.is("prophoto-rgb")) {
        return .prophoto;
    }
    if (name.is("rec2020")) {
        return .rec2020;
    }
    if (name.is("xyz-d50")) {
        return .xyz50;
    }
    if (name.is("xyz") or name.is("xyz-d65")) {
        return .xyz65;
    }
    return null;
}

//
// Parses the channels of color() in a space, relative to a colour when there is one.
//
pub fn parse_predefined_from(parser: *Parser, name: Name, origin: ?Simple) ParseError!Simple {
    const space = predefined_space(name, origin != null) orelse {
        return error.Invalid;
    };
    var table: ?*const ChannelTable = null;
    var held: ChannelTable = undefined;
    if (origin) |simple| {
        const channels = convert_simple(simple, space) orelse {
            return error.Invalid;
        };
        held = channel_table(space, resolve_missing(channels));
        table = &held;
    }
    const a = (try parse_component(parser, table)).value;
    const b = (try parse_component(parser, table)).value;
    const c = (try parse_component(parser, table)).value;
    return space_color(.predefined, space, .{ a, b, c, try parse_alpha(parser, table) });
}

//
// parse_color_mix: parses the arguments of color-mix() and mixes the colours.
//
pub fn parse_color_mix(parser: *Parser) ParseError!Color {
    try parser.expect_ident_matching("in");
    const mix_space = try parser.expect_keyword(MixSpace);
    const space: Space = switch (mix_space) {
        .srgb => .srgb,
        .srgb_linear => .srgb_linear,
        .lab => .lab,
        .oklab => .oklab,
        .xyz, .xyz_d50, .xyz_d65 => .xyz65,
        .hsl => .hsl,
        .hwb => .hwb,
        .lch => .lch,
        .oklch => .oklch,
    };
    var method: HueMethod = .shorter;
    if (space == .hsl or space == .hwb or space == .lch or space == .oklch) {
        const start = parser.state();
        const keyword = parser.expect_keyword(HueMethod);
        if (try parser.attempt(HueMethod, start, keyword)) |found| {
            method = found;
            try parser.expect_ident_matching("hue");
        }
    }
    try parser.expect_comma();
    const first = try parse_weighted(parser);
    try parser.expect_comma();
    const second = try parse_weighted(parser);
    if (!is_weight(first.weight) or !is_weight(second.weight)) {
        return error.Invalid;
    }
    var weights: [2]f32 = .{ 0.5, 0.5 };
    if (first.weight != null or second.weight != null) {
        weights[0] = first.weight orelse 1.0 - second.weight.?;
        weights[1] = second.weight orelse 1.0 - first.weight.?;
    }
    if (weights[0] + weights[1] == 0.0) {
        return error.Invalid;
    }
    if (first.color == .simple and second.color == .simple) {
        const colors: [2]Simple = .{ first.color.simple, second.color.simple };
        return .{ .simple = try mix(space, colors, weights, method) };
    }
    if (is_current_color(first.color) or is_current_color(second.color)) {
        return error.Invalid;
    }
    var sides: [2]Simple = undefined;
    for (&sides, 0..) |*side, index| {
        const colors: [2]Simple = .{ side_of(first.color, index), side_of(second.color, index) };
        side.* = try mix(space, colors, weights, method);
    }
    return .{ .light_dark = sides };
}

//
// A colour of color-mix() and its percentage.
//
pub const Weighted = struct {
    color: Color,
    weight: ?f32,
};

//
// Parses a colour with a percentage before or after it.
//
pub fn parse_weighted(parser: *Parser) ParseError!Weighted {
    const before = parser.state();
    const leading = try parser.attempt(f32, before, parser.expect_percentage());
    const color = try parse_color(parser);
    if (leading != null) {
        return .{ .color = color, .weight = leading };
    }
    const after = parser.state();
    const trailing = try parser.attempt(f32, after, parser.expect_percentage());
    return .{ .color = color, .weight = trailing };
}

//
// Returns whether a percentage of color-mix() is absent or from 0 to 1.
//
pub fn is_weight(weight: ?f32) bool {
    const value = weight orelse {
        return true;
    };
    return value >= 0.0 and value <= 1.0;
}

//
// Returns whether a colour is currentColor.
//
pub fn is_current_color(color: Color) bool {
    return color == .simple and color.simple == .current_color;
}

//
// CssColor::interpolate: mixes two colours in a space.
//
pub fn mix(
    space: Space,
    colors: [2]Simple,
    given_weights: [2]f32,
    method: HueMethod,
) ParseError!Simple {
    var mixed: [2]Channels = undefined;
    for (&mixed, colors) |*channels, color| {
        channels.* = convert_simple(color, space) orelse {
            return error.Invalid;
        };
        if (color == .space and color.space.space == space) {
            if (!is_in_gamut(space, channels.*)) {
                channels.* = map_gamut(space, channels.*);
            }
            drop_powerless(space, channels);
        }
    }
    for (0..4) |index| {
        if (std.math.isNan(mixed[0][index])) {
            mixed[0][index] = mixed[1][index];
        }
        if (std.math.isNan(mixed[1][index])) {
            mixed[1][index] = mixed[0][index];
        }
    }
    const hue = hue_index(space);
    if (hue) |index| {
        adjust_hue(method, &mixed[0][index], &mixed[1][index]);
    }
    const is_polar = space == .hsl or space == .hwb;
    for (&mixed) |*channels| {
        if (!std.math.isNan(channels[3])) {
            for (@intFromBool(is_polar)..3) |index| {
                channels[index] *= channels[3];
            }
        }
    }
    var weights = given_weights;
    var multiplier = weights[0] + weights[1];
    if (multiplier != 1.0) {
        weights[0] /= multiplier;
        weights[1] /= multiplier;
        multiplier = @min(multiplier, 1.0);
    }
    var result: Channels = undefined;
    for (&result, mixed[0], mixed[1]) |*channel, left, right| {
        channel.* = left * weights[0] + right * weights[1];
    }
    if (is_polar) {
        result[0] = clamp_hue(result[0], 360.0);
    }
    if (!std.math.isNan(result[3]) and (is_polar or result[3] != 0.0)) {
        for (@intFromBool(is_polar)..3) |index| {
            result[index] /= result[3];
        }
        result[3] *= multiplier;
    }
    switch (space) {
        .srgb, .hsl, .hwb => {
            return .{ .rgba = rgba_of_srgb(convert(space, .srgb, result)) };
        },
        .lab, .lch, .oklab, .oklch => {
            return space_color(.lab, space, result);
        },
        else => {
            return space_color(.predefined, space, result);
        },
    }
}

//
// The index of the channel that is a hue, for the spaces that mix it by a method.
//
pub fn hue_index(space: Space) ?usize {
    return switch (space) {
        .hsl, .hwb => 0,
        .lch, .oklch => 2,
        else => null,
    };
}

//
// adjust_powerless_components: marks the channels as missing that do not change the colour.
//
pub fn drop_powerless(space: Space, channels: *Channels) void {
    const epsilon = std.math.floatEps(f32);
    switch (space) {
        .lab, .oklab => {
            if (@abs(channels[0]) < epsilon) {
                channels[1] = nan;
                channels[2] = nan;
            }
        },
        .lch, .oklch => {
            if (@abs(channels[1]) < epsilon) {
                channels[2] = nan;
            }
            if (@abs(channels[0]) < epsilon) {
                channels[1] = nan;
                channels[2] = nan;
            }
        },
        .hsl => {
            if (@abs(channels[1]) < epsilon) {
                channels[0] = nan;
            }
            if (@abs(channels[2]) < epsilon or @abs(channels[2] - 1.0) < epsilon) {
                channels[0] = nan;
                channels[1] = nan;
            }
        },
        .hwb => {
            if (@abs(channels[1] + channels[2] - 1.0) < epsilon) {
                channels[0] = nan;
            }
        },
        else => {},
    }
}

//
// HueInterpolationMethod::interpolate: moves two hues so that mixing them goes round the circle
// the way the method says.
//
pub fn adjust_hue(method: HueMethod, a: *f32, b: *f32) void {
    const delta = b.* - a.*;
    switch (method) {
        .shorter => {
            if (delta > 180.0) {
                a.* += 360.0;
            } else if (delta < -180.0) {
                b.* += 360.0;
            }
        },
        .longer => {
            if (0.0 < delta and delta < 180.0) {
                a.* += 360.0;
            } else if (-180.0 < delta and delta < 0.0) {
                b.* += 360.0;
            }
        },
        .increasing => {
            if (b.* < a.*) {
                b.* += 360.0;
            }
        },
        .decreasing => {
            if (a.* < b.*) {
                a.* += 360.0;
            }
        },
        .specified => {
            a.* = clamp_hue(clamp_hue(a.*, 360.0) + 360.0, 360.0);
            b.* = clamp_hue(clamp_hue(b.*, 360.0) + 360.0, 360.0);
        },
    }
}

//
// try_from_css_color: a colour's channels in a space, or null for one that depends on the page.
//
pub fn convert_simple(color: Simple, space: Space) ?Channels {
    switch (color) {
        .rgba => |rgba| {
            return convert(.srgb, space, srgb_of_rgba(rgba));
        },
        .space => |held| {
            return convert(held.space, space, held.channels);
        },
        .current_color, .system => {
            return null;
        },
    }
}

//
// The sRGB channels of a colour of 8 bits a channel.
//
pub fn srgb_of_rgba(rgba: Rgba) Channels {
    return .{
        @as(f32, @floatFromInt(rgba.red)) / 255.0,
        @as(f32, @floatFromInt(rgba.green)) / 255.0,
        @as(f32, @floatFromInt(rgba.blue)) / 255.0,
        @as(f32, @floatFromInt(rgba.alpha)) / 255.0,
    };
}

//
// clamp_unit_f32: a channel from 0 to 1 as a byte, rounded.
//
pub fn byte_of_unit(value: f32) u8 {
    if (std.math.isNan(value)) {
        return 0;
    }
    return @intFromFloat(clamp(@round(value * 255.0), 0.0, 255.0));
}

//
// A colour of 8 bits a channel from channels of 0 to 1.
//
pub fn rgba_of_floats(channels: Channels) Rgba {
    return .{
        .red = byte_of_unit(channels[0]),
        .green = byte_of_unit(channels[1]),
        .blue = byte_of_unit(channels[2]),
        .alpha = byte_of_unit(channels[3]),
    };
}

//
// SRGB::into_rgba: brings an sRGB colour into the gamut and rounds it.
//
pub fn rgba_of_srgb(channels: Channels) Rgba {
    return rgba_of_floats(resolve(.srgb, channels));
}

//
// Puts zero in place of the missing channels.
//
pub fn resolve_missing(channels: Channels) Channels {
    var resolved = channels;
    for (&resolved) |*channel| {
        if (std.math.isNan(channel.*)) {
            channel.* = 0.0;
        }
    }
    return resolved;
}

//
// Colorspace::resolve: fills the missing channels and brings the colour into the space's gamut.
//
pub fn resolve(space: Space, channels: Channels) Channels {
    const resolved = resolve_missing(channels);
    if (is_in_gamut(space, resolved)) {
        return resolved;
    }
    return map_gamut(space, resolved);
}

//
// The index of the first channel a space bounds to 0 to 1, or 3 for an unbounded space.
//
pub fn first_bounded(space: Space) usize {
    return switch (space) {
        .lab, .lch, .oklab, .oklch, .xyz50, .xyz65 => 3,
        .hsl, .hwb => 1,
        else => 0,
    };
}

//
// Returns whether a colour is in its space's gamut.
//
pub fn is_in_gamut(space: Space, channels: Channels) bool {
    for (channels[first_bounded(space)..3]) |channel| {
        if (!(channel >= 0.0 and channel <= 1.0)) {
            return false;
        }
    }
    return true;
}

//
// ColorGamut::clip: clamps the channels to the gamut.
//
pub fn clip(space: Space, channels: Channels) Channels {
    const first = first_bounded(space);
    if (first == 3) {
        return channels;
    }
    var clipped = channels;
    if (first == 1) {
        clipped[0] = clamp_hue(clipped[0], 360.0);
    }
    for (clipped[first..]) |*channel| {
        channel.* = clamp(channel.*, 0.0, 1.0);
    }
    return clipped;
}

//
// map_gamut: lowers the chroma until clipping the colour makes no visible difference.
//
pub fn map_gamut(space: Space, channels: Channels) Channels {
    const just_noticeable: f32 = 0.02;
    const epsilon: f32 = 0.00001;
    var current = convert(space, .oklch, channels);
    if (@abs(current[0] - 1.0) < epsilon or current[0] > 1.0) {
        return convert(.oklch, space, .{ 1.0, 0.0, 0.0, current[3] });
    }
    if (current[0] < epsilon) {
        return convert(.oklch, space, .{ 0.0, 0.0, 0.0, current[3] });
    }
    const first_clipped = clip(space, convert(.oklch, space, current));
    if (difference(space, first_clipped, current) < just_noticeable) {
        return first_clipped;
    }
    var lowest: f32 = 0.0;
    var highest = current[1];
    while (highest - lowest > epsilon) {
        const chroma = (lowest + highest) / 2.0;
        if (chroma == lowest or chroma == highest) {
            break;
        }
        current[1] = chroma;
        const converted = convert(.oklch, space, current);
        if (is_in_gamut(space, converted)) {
            lowest = chroma;
            continue;
        }
        const clipped = clip(space, converted);
        if (difference(space, clipped, current) < just_noticeable) {
            return clipped;
        }
        highest = chroma;
    }
    return convert(.oklch, space, current);
}

//
// delta_eok: how different a colour looks from an OKLCH colour.
//
pub fn difference(space: Space, channels: Channels, other: Channels) f32 {
    const a = convert(space, .oklab, channels);
    const b = convert(.oklch, .oklab, other);
    const l = a[0] - b[0];
    const first = a[1] - b[1];
    const second = a[2] - b[2];
    return @sqrt(l * l + first * first + second * second);
}

//
// Converts a colour to another space, through the spaces Bun's conversion graph goes through:
// every pair without a formula of its own meets at XYZ D65, except HSL and HWB, which meet at
// sRGB.
//
pub fn convert(from: Space, to: Space, channels: Channels) Channels {
    if (from == to or next_space(from, to) == to or from == .xyz65) {
        return convert_directly(from, to, channels);
    }
    if ((from == .hsl or from == .hwb) and (to == .hsl or to == .hwb)) {
        return convert_directly(from, to, channels);
    }
    return convert_directly(.xyz65, to, convert_directly(from, .xyz65, channels));
}

//
// Converts a colour to another space by the steps next_space gives.
//
pub fn convert_directly(from: Space, to: Space, channels: Channels) Channels {
    var space = from;
    var current = channels;
    while (space != to) {
        const step = next_space(space, to);
        current = convert_step(space, step, current);
        space = step;
    }
    return current;
}

//
// The next space on the way from one space to another.
//
pub fn next_space(from: Space, to: Space) Space {
    return switch (from) {
        .lab => if (to == .lch) .lch else .xyz50,
        .lch => .lab,
        .oklab => if (to == .oklch) .oklch else .xyz65,
        .oklch => .oklab,
        .srgb => if (to == .hsl or to == .hwb) to else .srgb_linear,
        .srgb_linear => switch (to) {
            .srgb, .hsl, .hwb => .srgb,
            else => .xyz65,
        },
        .p3, .a98, .rec2020 => .xyz65,
        .prophoto => .xyz50,
        .hsl, .hwb => .srgb,
        .xyz50 => switch (to) {
            .lab, .lch => .lab,
            .prophoto => .prophoto,
            else => .xyz65,
        },
        .xyz65 => switch (to) {
            .lab, .lch, .prophoto, .xyz50 => .xyz50,
            .oklab, .oklch => .oklab,
            .srgb, .hsl, .hwb, .srgb_linear => .srgb_linear,
            else => to,
        },
    };
}

//
// Converts between two spaces with a formula of their own.
//
pub fn convert_step(from: Space, to: Space, channels: Channels) Channels {
    const held = resolve_missing(channels);
    switch (from) {
        .lab => {
            if (to == .lch) {
                return polar_of(held);
            }
            return xyz_of_lab(held);
        },
        .lch, .oklch => {
            return rectangular_of(held);
        },
        .oklab => {
            if (to == .oklch) {
                return polar_of(held);
            }
            var cone = multiply(&matrices.oklab_to_lms, held);
            for (cone[0..3]) |*channel| {
                channel.* = calc.power(channel.*, 3.0);
            }
            return multiply(&matrices.lms_to_xyz, cone);
        },
        .srgb => {
            if (to == .hsl) {
                return hsl_of_srgb(held);
            }
            if (to == .hwb) {
                return hwb_of_srgb(held);
            }
            return map_channels(held, linear_of_gamma);
        },
        .srgb_linear => {
            if (to == .srgb) {
                return map_channels(held, gamma_of_linear);
            }
            return multiply(&matrices.linear_to_xyz65, held);
        },
        .p3 => {
            return multiply(&matrices.p3_to_xyz65, map_channels(held, linear_of_gamma));
        },
        .a98 => {
            return multiply(&matrices.a98_to_xyz65, map_channels(held, linear_of_a98));
        },
        .rec2020 => {
            return multiply(&matrices.rec2020_to_xyz65, map_channels(held, linear_of_rec2020));
        },
        .prophoto => {
            return multiply(&matrices.prophoto_to_xyz50, map_channels(held, linear_of_prophoto));
        },
        .hsl => {
            return srgb_of_hsl(held);
        },
        .hwb => {
            return srgb_of_hwb(held);
        },
        .xyz50 => {
            if (to == .lab) {
                return lab_of_xyz(held);
            }
            if (to == .prophoto) {
                const linear = multiply(&matrices.xyz50_to_prophoto, held);
                return map_channels(linear, prophoto_of_linear);
            }
            return multiply(&matrices.xyz50_to_xyz65, held);
        },
        .xyz65 => {
            return convert_xyz65(to, held);
        },
    }
}

//
// Converts an XYZ D65 colour to a space beside it.
//
pub fn convert_xyz65(to: Space, held: Channels) Channels {
    switch (to) {
        .xyz50 => {
            return multiply(&matrices.xyz65_to_xyz50, held);
        },
        .oklab => {
            var cone = multiply(&matrices.xyz_to_lms, held);
            for (cone[0..3]) |*channel| {
                channel.* = cube_root(channel.*);
            }
            return multiply(&matrices.lms_to_oklab, cone);
        },
        .srgb_linear => {
            return multiply(&matrices.xyz65_to_linear, held);
        },
        .a98 => {
            return map_channels(multiply(&matrices.xyz65_to_a98, held), a98_of_linear);
        },
        .rec2020 => {
            return map_channels(multiply(&matrices.xyz65_to_rec2020, held), rec2020_of_linear);
        },
        .p3 => {
            return map_channels(multiply(&matrices.xyz65_to_p3, held), gamma_of_linear);
        },
        else => unreachable,
    }
}

//
// Multiplies the channels by a matrix and keeps the alpha.
//
pub fn multiply(matrix: *const matrices.Matrix, channels: Channels) Channels {
    var result = channels;
    for (0..3) |row| {
        const m = matrix[row * 3 ..][0..3];
        result[row] = m[0] * channels[0] + m[1] * channels[1] + m[2] * channels[2];
    }
    return result;
}

//
// Applies a transfer function to the channels and keeps the alpha.
//
pub fn map_channels(channels: Channels, operation: calc.Operation) Channels {
    var result = channels;
    for (result[0..3]) |*channel| {
        channel.* = operation(channel.*);
    }
    return result;
}

//
// The cube root, computed in double precision and rounded once.
//
pub fn cube_root(value: f32) f32 {
    return @floatCast(std.math.cbrt(@as(f64, value)));
}

//
// A power of a magnitude with the sign of the channel.
//
pub fn signed_power(channel: f32, magnitude: f32, exponent: f32) f32 {
    const result = calc.power(magnitude, exponent);
    if (channel < 0.0) {
        return -result;
    }
    return result;
}

//
// The transfer functions of sRGB and Display P3, both ways.
//
pub fn gamma_of_linear(channel: f32) f32 {
    const magnitude = @abs(channel);
    if (magnitude > 0.0031308) {
        const raised = 1.055 * calc.power(magnitude, 1.0 / 2.4) - 0.055;
        if (channel < 0.0) {
            return -raised;
        }
        return raised;
    }
    return 12.92 * channel;
}

pub fn linear_of_gamma(channel: f32) f32 {
    const magnitude = @abs(channel);
    if (magnitude < 0.04045) {
        return channel / 12.92;
    }
    return signed_power(channel, (magnitude + 0.055) / 1.055, 2.4);
}

//
// The transfer functions of A98 RGB, both ways.
//
pub fn linear_of_a98(channel: f32) f32 {
    return signed_power(channel, @abs(channel), 563.0 / 256.0);
}

pub fn a98_of_linear(channel: f32) f32 {
    return signed_power(channel, @abs(channel), 256.0 / 563.0);
}

//
// The transfer functions of ProPhoto RGB, both ways.
//
pub fn linear_of_prophoto(channel: f32) f32 {
    if (@abs(channel) <= 16.0 / 512.0) {
        return channel / 16.0;
    }
    return signed_power(channel, @abs(channel), 1.8);
}

pub fn prophoto_of_linear(channel: f32) f32 {
    if (@abs(channel) >= 1.0 / 512.0) {
        return signed_power(channel, @abs(channel), 1.0 / 1.8);
    }
    return 16.0 * channel;
}

//
// The transfer functions of Rec. 2020, both ways, and their constants.
//
pub const rec2020_a: f32 = 1.09929682680944;
pub const rec2020_b: f32 = 0.018053968510807;

pub fn linear_of_rec2020(channel: f32) f32 {
    const magnitude = @abs(channel);
    if (magnitude < rec2020_b * 4.5) {
        return channel / 4.5;
    }
    return signed_power(channel, (magnitude + rec2020_a - 1.0) / rec2020_a, 1.0 / 0.45);
}

pub fn rec2020_of_linear(channel: f32) f32 {
    const magnitude = @abs(channel);
    if (magnitude > rec2020_b) {
        const raised = rec2020_a * calc.power(magnitude, 0.45) - (rec2020_a - 1.0);
        if (channel < 0.0) {
            return -raised;
        }
        return raised;
    }
    return 4.5 * channel;
}

//
// The D50 white point, and the constants of CIE Lab.
//
pub const white = [3]f32{ 0.3457 / 0.3585, 1.0, (1.0 - 0.3457 - 0.3585) / 0.3585 };
pub const lab_k: f32 = 24389.0 / 27.0;
pub const lab_e: f32 = 216.0 / 24389.0;

//
// Converts CIE Lab to XYZ D50.
//
pub fn xyz_of_lab(lab: Channels) Channels {
    const l = lab[0] * 100.0;
    const f1 = (l + 16.0) / 116.0;
    const f0 = lab[1] / 500.0 + f1;
    const f2 = f1 - lab[2] / 200.0;
    var y = l / lab_k;
    if (l > lab_k * lab_e) {
        y = calc.power((l + 16.0) / 116.0, 3.0);
    }
    return .{ xyz_part(f0) * white[0], y * white[1], xyz_part(f2) * white[2], lab[3] };
}

//
// X or Z of a CIE Lab colour before the white point.
//
pub fn xyz_part(f: f32) f32 {
    const cubed = calc.power(f, 3.0);
    if (cubed > lab_e) {
        return cubed;
    }
    return (116.0 * f - 16.0) / lab_k;
}

//
// Converts XYZ D50 to CIE Lab.
//
pub fn lab_of_xyz(xyz: Channels) Channels {
    const f0 = lab_part(xyz[0] / white[0]);
    const f1 = lab_part(xyz[1] / white[1]);
    const f2 = lab_part(xyz[2] / white[2]);
    return .{ (116.0 * f1 - 16.0) / 100.0, 500.0 * (f0 - f1), 200.0 * (f1 - f2), xyz[3] };
}

//
// The function of CIE Lab on X, Y or Z.
//
pub fn lab_part(value: f32) f32 {
    if (value > lab_e) {
        return cube_root(value);
    }
    return (lab_k * value + 16.0) / 116.0;
}

//
// rectangular_to_polar: gives the chroma and the hue of a and b.
//
pub fn polar_of(channels: Channels) Channels {
    const a = channels[1];
    const b = channels[2];
    var hue = calc.arctangent(b, a) * 180.0 / @as(f32, std.math.pi);
    if (hue < 0.0) {
        hue += 360.0;
    }
    return .{ channels[0], @sqrt(a * a + b * b), clamp_hue(hue, 360.0), channels[3] };
}

//
// polar_to_rectangular: gives a and b of a chroma and a hue.
//
pub fn rectangular_of(channels: Channels) Channels {
    const radians = channels[2] * @as(f32, std.math.pi) / 180.0;
    const a = channels[1] * calc.trigonometric(.cos, radians);
    const b = channels[1] * calc.trigonometric(.sin, radians);
    return .{ channels[0], a, b, channels[3] };
}

//
// Converts sRGB to HSL. A grey has no hue.
//
pub fn hsl_of_srgb(channels: Channels) Channels {
    const held = resolve(.srgb, channels);
    const r = held[0];
    const g = held[1];
    const b = held[2];
    const highest = @max(r, g, b);
    const lowest = @min(r, g, b);
    const l = (lowest + highest) / 2.0;
    const d = highest - lowest;
    if (d == 0.0) {
        return .{ nan, 0.0, l, held[3] };
    }
    var s: f32 = 0.0;
    if (l != 0.0 and l != 1.0) {
        s = (highest - l) / @min(l, 1.0 - l);
    }
    var h: f32 = undefined;
    if (highest == r) {
        h = (g - b) / d;
        if (g < b) {
            h += 6.0;
        } else {
            h += 0.0;
        }
    } else if (highest == g) {
        h = (b - r) / d + 2.0;
    } else {
        h = (r - g) / d + 4.0;
    }
    return .{ h * 60.0, s, l, held[3] };
}

//
// Converts sRGB to HWB.
//
pub fn hwb_of_srgb(channels: Channels) Channels {
    const held = resolve(.srgb, channels);
    const hue = hsl_of_srgb(held)[0];
    const whiteness = @min(held[0], held[1], held[2]);
    return .{ hue, whiteness, 1.0 - @max(held[0], held[1], held[2]), held[3] };
}

//
// Converts HSL to sRGB.
//
pub fn srgb_of_hsl(hsl: Channels) Channels {
    const h = (hsl[0] - 360.0 * @floor(hsl[0] / 360.0)) / 360.0;
    const s = hsl[1];
    const l = hsl[2];
    var m2 = l + s - l * s;
    if (l <= 0.5) {
        m2 = l * (s + 1.0);
    }
    const m1 = l * 2.0 - m2;
    const h3 = h * 3.0;
    return .{
        channel_of_hue(m1, m2, h3 + 1.0),
        channel_of_hue(m1, m2, h3),
        channel_of_hue(m1, m2, h3 - 1.0),
        hsl[3],
    };
}

//
// hue_to_rgb: a channel of a hue that is multiplied by three.
//
pub fn channel_of_hue(m1: f32, m2: f32, given: f32) f32 {
    var h3 = given;
    if (h3 < 0.0) {
        h3 += 3.0;
    }
    if (h3 > 3.0) {
        h3 -= 3.0;
    }
    if (h3 * 2.0 < 1.0) {
        return m1 + (m2 - m1) * h3 * 2.0;
    }
    if (h3 * 2.0 < 3.0) {
        return m2;
    }
    if (h3 < 2.0) {
        return m1 + (m2 - m1) * (2.0 - h3) * 2.0;
    }
    return m1;
}

//
// Converts HWB to sRGB.
//
pub fn srgb_of_hwb(hwb: Channels) Channels {
    const w = hwb[1];
    const b = hwb[2];
    if (w + b >= 1.0) {
        const gray = w / (w + b);
        return .{ gray, gray, gray, hwb[3] };
    }
    var result = srgb_of_hsl(.{ hwb[0], 1.0, 0.5, hwb[3] });
    const rest = 1.0 - w - b;
    for (result[0..3]) |*channel| {
        channel.* = channel.* * rest + w;
    }
    return result;
}

//
// CssColor::to_css: writes a colour as CSS. The caller frees the text.
//
pub fn to_css(allocator: Allocator, color: Color) Allocator.Error![]u8 {
    var out: ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    switch (color) {
        .simple => |simple| {
            try write_simple(allocator, &out, simple);
        },
        .light_dark => |sides| {
            try out.appendSlice(allocator, "light-dark(");
            try write_simple(allocator, &out, sides[0]);
            try out.appendSlice(allocator, ", ");
            try write_simple(allocator, &out, sides[1]);
            try out.append(allocator, ')');
        },
    }
    return out.toOwnedSlice(allocator);
}

//
// Writes a colour that is not light-dark().
//
pub fn write_simple(
    allocator: Allocator,
    out: *ArrayList(u8),
    color: Simple,
) Allocator.Error!void {
    switch (color) {
        .current_color => {
            try out.appendSlice(allocator, "currentColor");
        },
        .system => |index| {
            try out.appendSlice(allocator, color_names.system_colors[index]);
        },
        .rgba => |rgba| {
            try write_rgba(allocator, out, rgba);
        },
        .space => |held| {
            if (held.form == .float) {
                const srgb = convert(held.space, .srgb, held.channels);
                return write_rgba(allocator, out, rgba_of_srgb(srgb));
            }
            try write_space_color(allocator, out, held);
        },
    }
}

//
// Writes a colour as its name or its hex code, whichever is shorter.
//
pub fn write_rgba(allocator: Allocator, out: *ArrayList(u8), rgba: Rgba) Allocator.Error!void {
    const bytes = [4]u8{ rgba.red, rgba.green, rgba.blue, rgba.alpha };
    var used: []const u8 = &bytes;
    if (rgba.alpha == 255) {
        used = bytes[0..3];
        const number = std.mem.readInt(u24, bytes[0..3], .big);
        for (color_names.short_names) |short| {
            if (short.rgb == number) {
                return out.appendSlice(allocator, short.name);
            }
        }
    }
    var is_short = true;
    for (used) |byte| {
        if (byte >> 4 != byte & 0xf) {
            is_short = false;
        }
    }
    const digits = "0123456789abcdef";
    try out.append(allocator, '#');
    for (used) |byte| {
        try out.append(allocator, digits[byte >> 4]);
        if (!is_short) {
            try out.append(allocator, digits[byte & 0xf]);
        }
    }
}

//
// The name of a space in CSS.
//
pub fn css_name(space: Space) []const u8 {
    return switch (space) {
        .lab => "lab",
        .lch => "lch",
        .oklab => "oklab",
        .oklch => "oklch",
        .srgb => "srgb",
        .srgb_linear => "srgb-linear",
        .p3 => "display-p3",
        .a98 => "a98-rgb",
        .prophoto => "prophoto-rgb",
        .rec2020 => "rec2020",
        .xyz50 => "xyz-d50",
        .xyz65 => "xyz",
        .hsl => "hsl",
        .hwb => "hwb",
    };
}

//
// write_components and write_predefined: writes a colour function with its channels.
//
pub fn write_space_color(
    allocator: Allocator,
    out: *ArrayList(u8),
    color: SpaceColor,
) Allocator.Error!void {
    const channels = color.channels;
    if (color.form == .lab) {
        try out.appendSlice(allocator, css_name(color.space));
        try out.append(allocator, '(');
        if (std.math.isNan(channels[0])) {
            try out.appendSlice(allocator, "none");
        } else {
            try write_percentage(allocator, out, channels[0]);
        }
    } else {
        try out.appendSlice(allocator, "color(");
        try out.appendSlice(allocator, css_name(color.space));
        try out.append(allocator, ' ');
        try write_channel(allocator, out, channels[0]);
    }
    for (channels[1..3]) |channel| {
        try out.append(allocator, ' ');
        try write_channel(allocator, out, channel);
    }
    const alpha = channels[3];
    if (std.math.isNan(alpha) or @abs(alpha - 1.0) > std.math.floatEps(f32)) {
        try out.appendSlice(allocator, " / ");
        try write_channel(allocator, out, alpha);
    }
    try out.append(allocator, ')');
}

//
// Writes a channel, `none` when it is missing.
//
pub fn write_channel(allocator: Allocator, out: *ArrayList(u8), value: f32) Allocator.Error!void {
    if (std.math.isNan(value)) {
        return out.appendSlice(allocator, "none");
    }
    var buffer: [number_capacity]u8 = undefined;
    const text = short_number(&buffer, value);
    try write_trimmed(allocator, out, text, value != 0.0 and @abs(value) < 1.0, value);
}

//
// Writes a percentage of 1.
//
pub fn write_percentage(
    allocator: Allocator,
    out: *ArrayList(u8),
    value: f32,
) Allocator.Error!void {
    var buffer: [number_capacity]u8 = undefined;
    const text = short_number(&buffer, value * 100.0);
    try write_trimmed(allocator, out, text, value != 0.0 and @abs(value) < 0.01, value);
    try out.append(allocator, '%');
}

//
// Writes the text of a number, without the zero before its point when `is_trimmed` is set.
//
pub fn write_trimmed(
    allocator: Allocator,
    out: *ArrayList(u8),
    text: []const u8,
    is_trimmed: bool,
    value: f32,
) Allocator.Error!void {
    if (!is_trimmed) {
        return out.appendSlice(allocator, text);
    }
    if (value < 0.0) {
        try out.append(allocator, '-');
        var rest = text;
        if (std.mem.startsWith(u8, rest, "-0")) {
            rest = rest[2..];
        }
        return out.appendSlice(allocator, rest);
    }
    try out.appendSlice(allocator, std.mem.trimStart(u8, text, "0"));
}

//
// The room a number of six digits takes as text, its zeros included.
//
pub const number_capacity = 64;

//
// dtoa_short: writes a number with six significant digits, laid out as JavaScript lays out a
// number: with an exponent only from 1e21 up and below 1e-6.
//
pub fn short_number(buffer: *[number_capacity]u8, value: f32) []const u8 {
    if (std.math.isNan(value)) {
        return "0";
    }
    if (std.math.isInf(value)) {
        if (value < 0.0) {
            return "-3.40282e38";
        }
        return "3.40282e38";
    }
    if (value == 0.0) {
        return "0";
    }
    var scientific_buffer: [number_capacity]u8 = undefined;
    const magnitude: f64 = @abs(value);
    const scientific = std.fmt.bufPrint(&scientific_buffer, "{e}", .{magnitude}) catch {
        unreachable;
    };
    const mark = std.mem.indexOfScalar(u8, scientific, 'e').?;
    var digits: [32]u8 = @splat('0');
    var count: usize = 0;
    for (scientific[0..mark]) |byte| {
        if (byte != '.') {
            digits[count] = byte;
            count += 1;
        }
    }
    var exponent = std.fmt.parseInt(i32, scientific[mark + 1 ..], 10) catch {
        unreachable;
    };
    const original_exponent = exponent;
    count = round_digits(&digits, count, &exponent);
    var writer: std.Io.Writer = .fixed(buffer);
    write_digits(&writer, value < 0.0, digits[0..count], exponent, original_exponent) catch {
        unreachable;
    };
    return writer.buffered();
}

//
// Rounds decimal digits half up to six, drops the zeros at their end and returns how many are
// left. A carry out of the first digit raises the exponent.
//
pub fn round_digits(digits: *[32]u8, given: usize, exponent: *i32) usize {
    const precision = 6;
    var count = given;
    if (count > precision) {
        count = precision;
        if (digits[precision] >= '5') {
            while (count > 0 and digits[count - 1] == '9') {
                count -= 1;
            }
            if (count == 0) {
                digits[0] = '1';
                exponent.* += 1;
                return 1;
            }
            digits[count - 1] += 1;
        }
    }
    while (count > 1 and digits[count - 1] == '0') {
        count -= 1;
    }
    return count;
}

//
// Writes digits with their point or their exponent.
//
pub fn write_digits(
    writer: *std.Io.Writer,
    is_negative: bool,
    digits: []const u8,
    exponent: i32,
    original_exponent: i32,
) std.Io.Writer.Error!void {
    if (is_negative) {
        try writer.writeByte('-');
    }
    if (original_exponent >= 21 or original_exponent < -6) {
        try writer.writeByte(digits[0]);
        if (digits.len > 1) {
            try writer.print(".{s}", .{digits[1..]});
        }
        var sign: []const u8 = "-";
        if (exponent >= 0) {
            sign = "+";
        }
        return writer.print("e{s}{d}", .{ sign, @abs(exponent) });
    }
    if (exponent < 0) {
        try writer.writeAll("0.");
        try writer.splatByteAll('0', @intCast(-exponent - 1));
        return writer.writeAll(digits);
    }
    const integral: usize = @intCast(exponent + 1);
    if (digits.len <= integral) {
        try writer.writeAll(digits);
        return writer.splatByteAll('0', integral - digits.len);
    }
    try writer.print("{s}.{s}", .{ digits[0..integral], digits[integral..] });
}

test {
    _ = @import("bun-color-core.test.zig");
}
