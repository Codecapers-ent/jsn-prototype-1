//
// Evaluates CSS math functions, calc() and its kin, for Bun.color: a port of Bun 1.4.5's
// src/css/values/calc.rs with the number, angle, percentage, time and length values it computes
// on. A colour can only use a result that is one value, so an expression that stays unresolved is
// kept as the kind of node it is, without its operands.
//

const std = @import("std");
const css_parser = @import("bun-css-parser.zig");

const ArrayList = std.ArrayList;
const Name = css_parser.Name;
const Order = std.math.Order;
const ParseError = css_parser.ParseError;
const Parser = css_parser.Parser;

//
// A function of one number, and one of two.
//
pub const Operation = *const fn (f32) f32;
pub const BinaryOperation = *const fn (f32, f32) f32;

//
// What an identifier inside a math function stands for.
//
pub const IdentKind = enum {
    number,
    angle,
    percentage,
};

//
// The channels of a colour whose names a math function may use, in `rgb(from ...)`.
//
pub const Channels = struct {
    names: [3][]const u8,
    values: [4]f32,
    types: [3]u8,

    //
    // RelativeComponentParser::get_ident: the value of the channel `name`, when one of its types
    // is allowed.
    //
    pub fn get(self: *const Channels, name: Name, allowed: u8) ?f32 {
        for (self.names, self.types, 0..) |channel, channel_type, index| {
            if (name.is(channel) and allowed & channel_type != 0) {
                return self.values[index];
            }
        }
        if (name.is("alpha") and allowed & channel_percentage != 0) {
            return self.values[3];
        }
        return null;
    }
};

//
// The types of a channel, which are bits of a set.
//
pub const channel_percentage: u8 = 1 << 0;
pub const channel_angle: u8 = 1 << 1;
pub const channel_number: u8 = 1 << 2;

//
// How identifiers are looked up: in which channels, of which types, and as what kind of value.
//
pub const Idents = struct {
    channels: ?*const Channels = null,
    allowed: u8 = 0,
    kind: IdentKind = .number,

    //
    // Calc::number_ident: the same identifiers for a nested value type, which only takes numbers.
    //
    pub fn numbers_only(self: Idents) Idents {
        if (self.kind != .number) {
            return .{};
        }
        return self;
    }
};

//
// The math functions.
//
pub const Function = enum {
    abs,
    acos,
    asin,
    atan,
    atan2,
    calc,
    clamp,
    cos,
    exp,
    hypot,
    log,
    max,
    min,
    mod,
    pow,
    rem,
    round,
    sign,
    sin,
    sqrt,
    tan,
};

//
// The constants a math function may name.
//
pub const Constant = enum {
    e,
    pi,
    infinity,
    _infinity,
    nan,
};

//
// How round() rounds.
//
pub const RoundingStrategy = enum {
    nearest,
    up,
    down,
    to_zero,
};

//
// A plain number as the value of a math function.
//
pub const Number = struct {
    value: f32,

    //
    // CSSNumberFns::parse: a number or a math function that gives one.
    //
    pub fn parse(parser: *Parser) ParseError!Number {
        const start = parser.state();
        if (try parser.attempt(Calc(Number).Node, start, Calc(Number).parse(parser))) |node| {
            switch (node) {
                .value => |value| {
                    return value;
                },
                .number => |number| {
                    return .{ .value = number };
                },
                else => {
                    return error.Invalid;
                },
            }
        }
        return .{ .value = try parser.expect_number() };
    }

    //
    // Adds two numbers.
    //
    pub fn add(left: Number, right: Number) Number {
        return .{ .value = left.value + right.value };
    }

    //
    // The number an expression stands for, which a plain number does too.
    //
    pub fn from_node(node: Calc(Number).Node) ParseError!Number {
        switch (node) {
            .value => |value| {
                return value;
            },
            .number => |number| {
                return .{ .value = number };
            },
            else => {
                return error.Invalid;
            },
        }
    }

    //
    // Multiplies by a number.
    //
    pub fn scale(self: Number, factor: f32) Number {
        return .{ .value = self.value * factor };
    }

    //
    // Applies a function.
    //
    pub fn map(self: Number, operation: Operation) ?Number {
        return .{ .value = operation(self.value) };
    }

    //
    // Returns two values in one unit, or null when they have none in common.
    //
    pub fn common(left: Number, right: Number) ?[2]f32 {
        return .{ left.value, right.value };
    }

    //
    // Applies a function of two numbers.
    //
    pub fn combine(left: Number, right: Number, operation: BinaryOperation) ?Number {
        return .{ .value = operation(left.value, right.value) };
    }

    //
    // The sign of the value.
    //
    pub fn sign(self: Number) f32 {
        return sign_of(self.value);
    }
};

//
// An angle and its unit.
//
pub const Angle = struct {
    unit: Unit,
    value: f32,

    //
    // The units of an angle.
    //
    pub const Unit = enum {
        deg,
        grad,
        turn,
        rad,
    };

    //
    // Angle::parse: an angle or a math function that gives one.
    //
    pub fn parse(parser: *Parser) ParseError!Angle {
        const start = parser.state();
        if (try parser.attempt(Calc(Angle).Node, start, Calc(Angle).parse(parser))) |node| {
            return Angle.from_node(node);
        }
        const token = try parser.next();
        if (token != .dimension) {
            return error.Invalid;
        }
        const unit = unit_named(Unit, token.dimension.unit) orelse {
            return error.Invalid;
        };
        return .{ .unit = unit, .value = token.dimension.value };
    }

    //
    // The angle in degrees.
    //
    pub fn to_degrees(self: Angle) f32 {
        const degrees_per_radian: f32 = 180.0 / @as(f32, std.math.pi);
        return switch (self.unit) {
            .deg => self.value,
            .rad => self.value * degrees_per_radian,
            .grad => self.value * 180.0 / 200.0,
            .turn => self.value * 360.0,
        };
    }

    //
    // The angle in radians.
    //
    pub fn to_radians(self: Angle) f32 {
        const radians_per_degree: f32 = @as(f32, std.math.pi) / 180.0;
        return switch (self.unit) {
            .deg => self.value * radians_per_degree,
            .rad => self.value,
            .grad => self.value * 180.0 / 200.0 * radians_per_degree,
            .turn => self.value * 360.0 * radians_per_degree,
        };
    }

    //
    // Adds two angles.
    //
    pub fn add(left: Angle, right: Angle) Angle {
        return left.combine(right, add_numbers).?;
    }

    //
    // The angle an expression stands for.
    //
    pub fn from_node(node: Calc(Angle).Node) ParseError!Angle {
        if (node != .value) {
            return error.Invalid;
        }
        return node.value;
    }

    //
    // Multiplies by a number.
    //
    pub fn scale(self: Angle, factor: f32) Angle {
        return .{ .unit = self.unit, .value = self.value * factor };
    }

    //
    // Applies a function to the number of the unit.
    //
    pub fn map(self: Angle, operation: Operation) ?Angle {
        return .{ .unit = self.unit, .value = operation(self.value) };
    }

    //
    // Returns two angles in their common unit, or in degrees.
    //
    pub fn common(left: Angle, right: Angle) ?[2]f32 {
        if (left.unit == right.unit) {
            return .{ left.value, right.value };
        }
        return .{ left.to_degrees(), right.to_degrees() };
    }

    //
    // Applies a function of two numbers.
    //
    pub fn combine(left: Angle, right: Angle, operation: BinaryOperation) ?Angle {
        const values = left.common(right).?;
        var unit: Unit = .deg;
        if (left.unit == right.unit) {
            unit = left.unit;
        }
        return .{ .unit = unit, .value = operation(values[0], values[1]) };
    }

    //
    // The sign of the angle.
    //
    pub fn sign(self: Angle) f32 {
        return sign_of(self.value);
    }
};

//
// A percentage, where 1 is 100%.
//
pub const Percentage = struct {
    value: f32,

    //
    // Percentage::parse: a percentage or a math function that gives one.
    //
    pub fn parse(parser: *Parser) ParseError!Percentage {
        const start = parser.state();
        const result = Calc(Percentage).parse(parser);
        if (try parser.attempt(Calc(Percentage).Node, start, result)) |node| {
            if (node != .value) {
                return error.Invalid;
            }
            return node.value;
        }
        return .{ .value = try parser.expect_percentage() };
    }

    //
    // Adds two percentages.
    //
    pub fn add(left: Percentage, right: Percentage) Percentage {
        return .{ .value = left.value + right.value };
    }

    //
    // The percentage an expression stands for, which is no number when it is not resolved.
    //
    pub fn from_node(node: Calc(Percentage).Node) ParseError!Percentage {
        if (node != .value) {
            return .{ .value = std.math.nan(f32) };
        }
        return node.value;
    }

    //
    // Multiplies by a number.
    //
    pub fn scale(self: Percentage, factor: f32) Percentage {
        return .{ .value = self.value * factor };
    }

    //
    // A percentage is resolved before functions of one number apply, so none does.
    //
    pub fn map(self: Percentage, operation: Operation) ?Percentage {
        _ = self;
        _ = operation;
        return null;
    }

    //
    // Returns the two numbers.
    //
    pub fn common(left: Percentage, right: Percentage) ?[2]f32 {
        return .{ left.value, right.value };
    }

    //
    // Applies a function of two numbers.
    //
    pub fn combine(left: Percentage, right: Percentage, operation: BinaryOperation) ?Percentage {
        return .{ .value = operation(left.value, right.value) };
    }

    //
    // The sign of the percentage.
    //
    pub fn sign(self: Percentage) f32 {
        return sign_of(self.value);
    }
};

//
// A time and its unit.
//
pub const Time = struct {
    unit: Unit,
    value: f32,

    //
    // The units of a time.
    //
    pub const Unit = enum {
        s,
        ms,
    };

    //
    // Time::parse: a time or a math function that gives one.
    //
    pub fn parse(parser: *Parser) ParseError!Time {
        const start = parser.state();
        if (try parser.attempt(Calc(Time).Node, start, Calc(Time).parse(parser))) |node| {
            return Time.from_node(node);
        }
        const token = try parser.next();
        if (token != .dimension) {
            return error.Invalid;
        }
        const unit = unit_named(Unit, token.dimension.unit) orelse {
            return error.Invalid;
        };
        return .{ .unit = unit, .value = token.dimension.value };
    }

    //
    // Adds two times.
    //
    pub fn add(left: Time, right: Time) Time {
        return left.combine(right, add_numbers).?;
    }

    //
    // The time an expression stands for.
    //
    pub fn from_node(node: Calc(Time).Node) ParseError!Time {
        if (node != .value) {
            return error.Invalid;
        }
        return node.value;
    }

    //
    // Multiplies by a number.
    //
    pub fn scale(self: Time, factor: f32) Time {
        return .{ .unit = self.unit, .value = self.value * factor };
    }

    //
    // Applies a function to the number of the unit.
    //
    pub fn map(self: Time, operation: Operation) ?Time {
        return .{ .unit = self.unit, .value = operation(self.value) };
    }

    //
    // Returns two times in the unit of the first.
    //
    pub fn common(left: Time, right: Time) ?[2]f32 {
        if (left.unit == right.unit) {
            return .{ left.value, right.value };
        }
        if (left.unit == .s) {
            return .{ left.value, right.value / 1000.0 };
        }
        return .{ left.value, right.value * 1000.0 };
    }

    //
    // Applies a function of two numbers.
    //
    pub fn combine(left: Time, right: Time, operation: BinaryOperation) ?Time {
        const values = left.common(right).?;
        return .{ .unit = left.unit, .value = operation(values[0], values[1]) };
    }

    //
    // The sign of the time.
    //
    pub fn sign(self: Time) f32 {
        return sign_of(self.value);
    }
};

//
// A length and its unit, which is null for a sum of units with nothing in common.
//
pub const Length = struct {
    unit: ?Unit,
    value: f32,

    //
    // The units of a length.
    //
    pub const Unit = enum {
        px, in, cm, mm, q, pt, pc, em, rem, ex, rex, ch, rch, cap, rcap, ic, ric, lh, rlh,
        vw, lvw, svw, dvw, cqw, vh, lvh, svh, dvh, cqh, vi, svi, lvi, dvi, cqi, vb, svb, lvb,
        dvb, cqb, vmin, svmin, lvmin, dvmin, cqmin, vmax, svmax, lvmax, dvmax, cqmax,
    };

    //
    // Length::parse: a length or a math function that gives one.
    //
    pub fn parse(parser: *Parser) ParseError!Length {
        const start = parser.state();
        if (try parser.attempt(Calc(Length).Node, start, Calc(Length).parse(parser))) |node| {
            return Length.from_node(node);
        }
        const token = try parser.next();
        if (token == .number) {
            return .{ .unit = .px, .value = token.number };
        }
        if (token != .dimension) {
            return error.Invalid;
        }
        const unit = unit_named(Unit, token.dimension.unit) orelse {
            return error.Invalid;
        };
        return .{ .unit = unit, .value = token.dimension.value };
    }

    //
    // The length in pixels, or null for a unit that depends on the page.
    //
    pub fn to_px(self: Length) ?f32 {
        const unit = self.unit orelse {
            return null;
        };
        const px_per_in: f32 = 96.0;
        const px_per_cm: f32 = px_per_in / 2.54;
        return switch (unit) {
            .px => self.value,
            .in => self.value * px_per_in,
            .cm => self.value * px_per_cm,
            .mm => self.value * (px_per_cm / 10.0),
            .q => self.value * (px_per_cm / 40.0),
            .pt => self.value * (px_per_in / 72.0),
            .pc => self.value * (px_per_in / 6.0),
            else => null,
        };
    }

    //
    // Adds two lengths.
    //
    pub fn add(left: Length, right: Length) Length {
        if (left.combine(right, add_numbers)) |sum| {
            return sum;
        }
        if (left.unit != null and left.value == 0.0) {
            return right;
        }
        if (right.unit != null and right.value == 0.0) {
            return left;
        }
        return .{ .unit = null, .value = 0.0 };
    }

    //
    // The length an expression stands for.
    //
    pub fn from_node(node: Calc(Length).Node) ParseError!Length {
        if (node != .value) {
            return .{ .unit = null, .value = 0.0 };
        }
        return node.value;
    }

    //
    // Multiplies by a number.
    //
    pub fn scale(self: Length, factor: f32) Length {
        return .{ .unit = self.unit, .value = self.value * factor };
    }

    //
    // Applies a function to the number of the unit.
    //
    pub fn map(self: Length, operation: Operation) ?Length {
        if (self.unit == null) {
            return null;
        }
        return .{ .unit = self.unit, .value = operation(self.value) };
    }

    //
    // Returns two lengths in their common unit or in pixels, or null when neither fits.
    //
    pub fn common(left: Length, right: Length) ?[2]f32 {
        if (left.unit != null and left.unit == right.unit) {
            return .{ left.value, right.value };
        }
        const left_px = left.to_px() orelse {
            return null;
        };
        const right_px = right.to_px() orelse {
            return null;
        };
        return .{ left_px, right_px };
    }

    //
    // Applies a function of two numbers.
    //
    pub fn combine(left: Length, right: Length, operation: BinaryOperation) ?Length {
        const values = left.common(right) orelse {
            return null;
        };
        var unit: Unit = .px;
        if (left.unit == right.unit) {
            unit = left.unit.?;
        }
        return .{ .unit = unit, .value = operation(values[0], values[1]) };
    }

    //
    // The sign of the length.
    //
    pub fn sign(self: Length) f32 {
        return sign_of(self.value);
    }
};

//
// The math functions over values of type V.
//
pub fn Calc(comptime V: type) type {
    return struct {
        //
        // An expression: a value, a number, or one of the kinds that stay unresolved, of which a
        // product holds its number.
        //
        pub const Node = union(enum) {
            value: V,
            number: f32,
            sum,
            product: f32,
            function,
        };

        //
        // Parses a math function without identifiers.
        //
        pub fn parse(parser: *Parser) ParseError!Node {
            return parse_with(parser, .{});
        }

        //
        // Parses a math function.
        //
        pub fn parse_with(parser: *Parser, idents: Idents) ParseError!Node {
            const token = try parser.next();
            if (token != .function) {
                return error.Invalid;
            }
            const function = function_named(token.function) orelse {
                return error.Invalid;
            };
            const saved = try parser.enter_block();
            const result = parse_arguments(parser, function, idents);
            return parser.leave_block(Node, saved, result);
        }

        //
        // Parses the arguments of a math function and computes what it can.
        //
        pub fn parse_arguments(
            parser: *Parser,
            function: Function,
            idents: Idents,
        ) ParseError!Node {
            switch (function) {
                .calc => {
                    return parse_sum(parser, idents);
                },
                .min => {
                    return parse_extreme(parser, .lt, idents);
                },
                .max => {
                    return parse_extreme(parser, .gt, idents);
                },
                .clamp => {
                    return parse_clamp(parser, idents);
                },
                .round => {
                    return parse_round(parser, idents);
                },
                .rem => {
                    return parse_binary(parser, remainder, idents);
                },
                .mod => {
                    return parse_binary(parser, modulus, idents);
                },
                .sin, .cos, .tan, .asin, .acos, .atan => {
                    return parse_trigonometric(parser, function, idents);
                },
                .atan2 => {
                    return from_radians(try parse_atan2(parser, idents));
                },
                .pow => {
                    const base = try parse_numeric(parser, idents);
                    try parser.expect_comma();
                    return .{ .number = power(base, try parse_numeric(parser, idents)) };
                },
                .log => {
                    return .{ .number = try parse_logarithm(parser, idents) };
                },
                .sqrt => {
                    return .{ .number = @sqrt(try parse_numeric(parser, idents)) };
                },
                .exp => {
                    return .{ .number = @exp(try parse_numeric(parser, idents)) };
                },
                .hypot => {
                    return parse_hypot(parser, idents);
                },
                .abs => {
                    return map_node(try parse_sum(parser, idents), absolute) orelse .function;
                },
                .sign => {
                    return parse_sign(parser, idents);
                },
            }
        }

        //
        // Parses sums separated by commas. The caller frees them.
        //
        pub fn parse_list(parser: *Parser, idents: Idents) ParseError!ArrayList(Node) {
            var nodes: ArrayList(Node) = .empty;
            errdefer nodes.deinit(parser.allocator);
            while (true) {
                const saved = parser.enter_until_comma();
                const result = parse_sum(parser, idents);
                try nodes.append(
                    parser.allocator,
                    try parser.leave_until_comma(Node, saved, result),
                );
                if (try parser.is_exhausted()) {
                    return nodes;
                }
                try parser.expect_comma();
            }
        }

        //
        // Parses min() or max(), by the order that makes a value win.
        //
        pub fn parse_extreme(parser: *Parser, order: Order, idents: Idents) ParseError!Node {
            var nodes = try parse_list(parser, idents);
            defer nodes.deinit(parser.allocator);
            var kept: usize = 0;
            for (nodes.items) |node| {
                if (keep_extreme(nodes.items[0..kept], node, order)) {
                    nodes.items[kept] = node;
                    kept += 1;
                }
            }
            if (kept == 1) {
                return nodes.items[0];
            }
            return .function;
        }

        //
        // reduce_args' step: compares a node with the first one kept that compares to it, taking
        // that one's place when it wins. Returns whether the node is to be kept beside them.
        //
        pub fn keep_extreme(kept: []Node, node: Node, order: Order) bool {
            for (kept) |*other| {
                const found = compare(node, other.*) orelse {
                    continue;
                };
                if (found == order) {
                    other.* = node;
                }
                return false;
            }
            return true;
        }

        //
        // Parses clamp().
        //
        pub fn parse_clamp(parser: *Parser, idents: Idents) ParseError!Node {
            const lowest = try parse_sum(parser, idents);
            try parser.expect_comma();
            var center = try parse_sum(parser, idents);
            try parser.expect_comma();
            const highest = try parse_sum(parser, idents);
            const above = compare(center, highest) orelse {
                return .function;
            };
            if (above == .gt) {
                center = highest;
            }
            const below = compare(center, lowest) orelse {
                return .function;
            };
            if (below == .lt) {
                return lowest;
            }
            return center;
        }

        //
        // Parses round() after its optional strategy.
        //
        pub fn parse_round(parser: *Parser, idents: Idents) ParseError!Node {
            const start = parser.state();
            const result = parser.expect_keyword(RoundingStrategy);
            var strategy: RoundingStrategy = .nearest;
            if (try parser.attempt(RoundingStrategy, start, result)) |found| {
                strategy = found;
                try parser.expect_comma();
            }
            const operation: BinaryOperation = switch (strategy) {
                .nearest => round_nearest,
                .up => round_up,
                .down => round_down,
                .to_zero => round_to_zero,
            };
            return parse_binary(parser, operation, idents);
        }

        //
        // Parses two arguments and applies a function to them.
        //
        pub fn parse_binary(
            parser: *Parser,
            operation: BinaryOperation,
            idents: Idents,
        ) ParseError!Node {
            const left = try parse_sum(parser, idents);
            try parser.expect_comma();
            const right = try parse_sum(parser, idents);
            return combine_nodes(left, right, operation) orelse .function;
        }

        //
        // Parses log(), to a base or natural.
        //
        pub fn parse_logarithm(parser: *Parser, idents: Idents) ParseError!f32 {
            const value = try parse_numeric(parser, idents);
            const start = parser.state();
            if (try parser.attempt(void, start, parser.expect_comma()) != null) {
                const base = try parse_numeric(parser, idents);
                return @floatCast(@log(@as(f64, value)) / @log(@as(f64, base)));
            }
            return @log(value);
        }

        //
        // Parses hypot().
        //
        pub fn parse_hypot(parser: *Parser, idents: Idents) ParseError!Node {
            var nodes = try parse_list(parser, idents);
            defer nodes.deinit(parser.allocator);
            if (nodes.items.len == 1) {
                return nodes.items[0];
            }
            if (nodes.items.len == 2) {
                return combine_nodes(nodes.items[0], nodes.items[1], hypotenuse) orelse .function;
            }
            var sum = map_node(nodes.items[0], square) orelse {
                return .function;
            };
            for (nodes.items[1..]) |node| {
                sum = combine_nodes(sum, node, add_square) orelse {
                    return .function;
                };
            }
            return map_node(sum, square_root) orelse .function;
        }

        //
        // Parses sign().
        //
        pub fn parse_sign(parser: *Parser, idents: Idents) ParseError!Node {
            const node = try parse_sum(parser, idents);
            switch (node) {
                .number => |number| {
                    return .{ .number = math_sign(number) };
                },
                .value => |value| {
                    const mapped = value.map(math_sign) orelse {
                        return .function;
                    };
                    return .{ .number = mapped.sign() };
                },
                else => {
                    return .function;
                },
            }
        }

        //
        // Parses terms joined by + and -.
        //
        pub fn parse_sum(parser: *Parser, idents: Idents) ParseError!Node {
            var node = try parse_product(parser, idents);
            while (true) {
                const start = parser.state();
                const result = parser.next_including_whitespace();
                const token = try parser.attempt(css_parser.Token, start, result) orelse {
                    return node;
                };
                if (token != .whitespace) {
                    parser.reset(start);
                    return node;
                }
                if (try parser.is_exhausted()) {
                    return node;
                }
                const operator = try parser.next();
                if (operator != .delim) {
                    return error.Invalid;
                }
                if (operator.delim == '+') {
                    node = try add_nodes(node, try parse_product(parser, idents));
                } else if (operator.delim == '-') {
                    const right = scale_node(try parse_product(parser, idents), -1.0);
                    node = try add_nodes(node, right);
                } else {
                    return error.Invalid;
                }
            }
        }

        //
        // Parses factors joined by * and /.
        //
        pub fn parse_product(parser: *Parser, idents: Idents) ParseError!Node {
            var node = try parse_value(parser, idents);
            while (true) {
                const start = parser.state();
                const result = parser.next();
                const token = try parser.attempt(css_parser.Token, start, result) orelse {
                    return node;
                };
                if (token == .delim and token.delim == '*') {
                    const right = try parse_value(parser, idents);
                    if (right == .number) {
                        node = scale_node(node, right.number);
                    } else if (node == .number) {
                        node = scale_node(right, node.number);
                    } else {
                        return error.Invalid;
                    }
                } else if (token == .delim and token.delim == '/') {
                    const right = try parse_value(parser, idents);
                    if (right != .number or right.number == 0.0) {
                        return error.Invalid;
                    }
                    node = scale_node(node, 1.0 / right.number);
                } else {
                    parser.reset(start);
                    return node;
                }
            }
        }

        //
        // Parses a math function, a parenthesis, a number, a constant, an identifier or a value.
        //
        pub fn parse_value(parser: *Parser, idents: Idents) ParseError!Node {
            const start = parser.state();
            const nested = parse(parser);
            if (nested) |node| {
                return node;
            } else |problem| {
                if (problem == error.OutOfMemory) {
                    return problem;
                }
                parser.reset(start);
                const token = parser.next() catch |next_problem| {
                    return next_problem;
                };
                if (token == .function) {
                    if (function_named(token.function)) |function| {
                        if (is_type_independent(function)) {
                            parser.math_function_failures += 1;
                        }
                        return problem;
                    }
                }
                if (token == .open_paren) {
                    const saved = try parser.enter_block();
                    return parser.leave_block(Node, saved, parse_sum(parser, idents));
                }
                if (token == .number) {
                    return .{ .number = token.number };
                }
                if (token == .ident) {
                    return ident_value(token.ident, idents);
                }
                parser.reset(start);
            }
            return .{ .value = try V.parse(parser) };
        }

        //
        // The value of a constant or an identifier.
        //
        pub fn ident_value(name: Name, idents: Idents) ParseError!Node {
            inline for (@typeInfo(Constant).@"enum".fields) |field| {
                if (name.is(comptime css_parser.hyphenated(field.name))) {
                    return .{ .number = constant_value(@field(Constant, field.name)) };
                }
            }
            const channels = idents.channels orelse {
                return error.Invalid;
            };
            const value = channels.get(name, idents.allowed) orelse {
                return error.Invalid;
            };
            switch (idents.kind) {
                .number => {
                    return .{ .number = value };
                },
                .angle => {
                    if (V != Angle) {
                        return error.Invalid;
                    }
                    return .{ .value = .{ .unit = .deg, .value = value } };
                },
                .percentage => {
                    if (V != Percentage) {
                        return error.Invalid;
                    }
                    return .{ .value = .{ .value = value } };
                },
            }
        }

        //
        // Parses the argument of a trigonometric function, an angle or a number, and applies it.
        //
        pub fn parse_trigonometric(
            parser: *Parser,
            function: Function,
            idents: Idents,
        ) ParseError!Node {
            const gives_angle = function == .asin or function == .acos or function == .atan;
            const node = try Calc(Angle).parse_sum(parser, idents.numbers_only());
            var argument: f32 = 0.0;
            if (node == .number) {
                argument = node.number;
            } else if (node == .value and !gives_angle) {
                argument = node.value.to_radians();
            } else {
                return error.Invalid;
            }
            const result = trigonometric(function, argument);
            if (gives_angle and !std.math.isNan(result)) {
                return from_radians(result);
            }
            return .{ .number = result };
        }

        //
        // Calc::parse_atan2: reads the two arguments as angles, lengths, percentages, times or
        // numbers, and gives the angle in radians.
        //
        pub fn parse_atan2(parser: *Parser, idents: Idents) ParseError!f32 {
            const start = parser.state();
            const failures = parser.math_function_failures;
            const numbers = idents.numbers_only();
            const angles = Calc(Angle).parse_atan2_arguments(parser, numbers);
            if (try parser.attempt(f32, start, angles)) |radians| {
                return radians;
            }
            if (parser.math_function_failures != failures) {
                return error.Invalid;
            }
            const lengths = Calc(Length).parse_atan2_arguments(parser, .{});
            if (try parser.attempt(f32, start, lengths)) |radians| {
                return radians;
            }
            const percentages = Calc(Percentage).parse_atan2_arguments(parser, .{});
            if (try parser.attempt(f32, start, percentages)) |radians| {
                return radians;
            }
            const times = Calc(Time).parse_atan2_arguments(parser, .{});
            if (try parser.attempt(f32, start, times)) |radians| {
                return radians;
            }
            return Calc(Number).parse_atan2_arguments(parser, numbers);
        }

        //
        // Reads the two arguments of atan2() as values of type V, or as numbers.
        //
        pub fn parse_atan2_arguments(parser: *Parser, idents: Idents) ParseError!f32 {
            const left = try parse_sum(parser, idents);
            try parser.expect_comma();
            const right = try parse_sum(parser, idents);
            if (left == .value and right == .value) {
                const values = left.value.common(right.value) orelse {
                    return error.Invalid;
                };
                return arctangent(values[0], values[1]);
            }
            if (left == .number and right == .number) {
                return arctangent(left.number, right.number);
            }
            return error.Invalid;
        }

        //
        // Parses an argument that must be a plain number.
        //
        pub fn parse_numeric(parser: *Parser, idents: Idents) ParseError!f32 {
            const node = try Calc(Number).parse_sum(parser, idents.numbers_only());
            return (try Number.from_node(node)).value;
        }

        //
        // Gives an angle in radians as a value, which only angles can hold.
        //
        pub fn from_radians(radians: f32) ParseError!Node {
            if (V != Angle) {
                return error.Invalid;
            }
            return .{ .value = .{ .unit = .rad, .value = radians } };
        }

        //
        // Adds two expressions.
        //
        pub fn add_nodes(left: Node, right: Node) ParseError!Node {
            if (left == .number and right == .number) {
                return .{ .number = left.number + right.number };
            }
            const has_value = left == .value or right == .value;
            if (!has_value and (left == .function or right == .function)) {
                return .sum;
            }
            return .{ .value = V.add(try V.from_node(left), try V.from_node(right)) };
        }

        //
        // Multiplies an expression by a number.
        //
        pub fn scale_node(node: Node, factor: f32) Node {
            if (factor == 1.0) {
                return node;
            }
            switch (node) {
                .value => |value| {
                    return .{ .value = value.scale(factor) };
                },
                .number => |number| {
                    return .{ .number = number * factor };
                },
                .sum => {
                    return .sum;
                },
                .product => |number| {
                    if (number * factor == 1.0) {
                        return .function;
                    }
                    return .{ .product = number * factor };
                },
                .function => {
                    return .{ .product = factor };
                },
            }
        }

        //
        // Applies a function of one number to a value or a number.
        //
        pub fn map_node(node: Node, operation: Operation) ?Node {
            switch (node) {
                .number => |number| {
                    return .{ .number = operation(number) };
                },
                .value => |value| {
                    const mapped = value.map(operation) orelse {
                        return null;
                    };
                    return .{ .value = mapped };
                },
                else => {
                    return null;
                },
            }
        }

        //
        // Applies a function of two numbers to two values or two numbers.
        //
        pub fn combine_nodes(left: Node, right: Node, operation: BinaryOperation) ?Node {
            if (left == .value and right == .value) {
                const combined = left.value.combine(right.value, operation) orelse {
                    return null;
                };
                return .{ .value = combined };
            }
            if (left == .number and right == .number) {
                return .{ .number = operation(left.number, right.number) };
            }
            return null;
        }

        //
        // Compares two values, or gives null when they are not comparable.
        //
        pub fn compare(left: Node, right: Node) ?Order {
            if (left != .value or right != .value) {
                return null;
            }
            const values = left.value.common(right.value) orelse {
                return null;
            };
            if (std.math.isNan(values[0]) or std.math.isNan(values[1])) {
                return null;
            }
            return std.math.order(values[0], values[1]);
        }
    };
}

//
// Returns the math function a name is, without regard to case.
//
pub fn function_named(name: Name) ?Function {
    return unit_named(Function, name);
}

//
// Returns the field of an enum a name is, without regard to case.
//
pub fn unit_named(comptime Units: type, name: Name) ?Units {
    inline for (@typeInfo(Units).@"enum".fields) |field| {
        if (name.is(field.name)) {
            return @field(Units, field.name);
        }
    }
    return null;
}

//
// Whether a function reads its arguments the same way for every value type.
//
pub fn is_type_independent(function: Function) bool {
    return switch (function) {
        .sin, .cos, .tan, .asin, .acos, .atan, .atan2, .pow, .log, .sqrt, .exp => true,
        else => false,
    };
}

//
// The number of a constant.
//
pub fn constant_value(constant: Constant) f32 {
    return switch (constant) {
        .e => std.math.e,
        .pi => std.math.pi,
        .infinity => std.math.inf(f32),
        ._infinity => -std.math.inf(f32),
        .nan => std.math.nan(f32),
    };
}

//
// Raises to a power, computed in double precision and rounded once.
//
pub fn power(base: f32, exponent: f32) f32 {
    return @floatCast(std.math.pow(f64, base, exponent));
}

//
// Applies a trigonometric function, computed in double precision and rounded once.
//
pub fn trigonometric(function: Function, argument: f32) f32 {
    const wide: f64 = argument;
    return @floatCast(switch (function) {
        .sin => @sin(wide),
        .cos => @cos(wide),
        .tan => @tan(wide),
        .asin => std.math.asin(wide),
        .acos => std.math.acos(wide),
        .atan => std.math.atan(wide),
        else => unreachable,
    });
}

//
// The angle of a point, in radians.
//
pub fn arctangent(y: f32, x: f32) f32 {
    return @floatCast(std.math.atan2(@as(f64, y), @as(f64, x)));
}

//
// The functions of one and two numbers the math functions apply.
//
pub fn add_numbers(left: f32, right: f32) f32 {
    return left + right;
}

pub fn absolute(value: f32) f32 {
    return @abs(value);
}

pub fn square(value: f32) f32 {
    return power(value, 2.0);
}

pub fn square_root(value: f32) f32 {
    return @sqrt(value);
}

pub fn add_square(sum: f32, value: f32) f32 {
    return sum + power(value, 2.0);
}

pub fn hypotenuse(left: f32, right: f32) f32 {
    const wide_left: f64 = left;
    const wide_right: f64 = right;
    return @floatCast(@sqrt(wide_left * wide_left + wide_right * wide_right));
}

pub fn remainder(dividend: f32, divisor: f32) f32 {
    return dividend - divisor * @floor(dividend / divisor);
}

pub fn modulus(dividend: f32, divisor: f32) f32 {
    return float_remainder(float_remainder(dividend, divisor) + divisor, divisor);
}

pub fn round_nearest(value: f32, interval: f32) f32 {
    return @round(value / interval) * interval;
}

pub fn round_up(value: f32, interval: f32) f32 {
    return @ceil(value / interval) * interval;
}

pub fn round_down(value: f32, interval: f32) f32 {
    return @floor(value / interval) * interval;
}

pub fn round_to_zero(value: f32, interval: f32) f32 {
    return @trunc(value / interval) * interval;
}

//
// The remainder of a division with the sign of the dividend, which is no number for a zero
// divisor.
//
pub fn float_remainder(dividend: f32, divisor: f32) f32 {
    if (divisor == 0.0 or std.math.isNan(divisor) or !std.math.isFinite(dividend)) {
        return std.math.nan(f32);
    }
    return @rem(dividend, @abs(divisor));
}

//
// rem_euclid: the remainder of a division that is never negative.
//
pub fn euclidean_remainder(dividend: f32, divisor: f32) f32 {
    const rest = float_remainder(dividend, divisor);
    if (rest < 0.0) {
        return rest + @abs(divisor);
    }
    return rest;
}

//
// std_math_sign: 1, -1, or the zero or the NaN the number is.
//
pub fn math_sign(value: f32) f32 {
    if (value > 0.0) {
        return 1.0;
    }
    if (value < 0.0) {
        return -1.0;
    }
    return value;
}

//
// CSSNumberFns::sign: the sign of a number, 0 for both zeros.
//
pub fn sign_of(value: f32) f32 {
    if (value == 0.0) {
        return 0.0;
    }
    return math_sign(value);
}
