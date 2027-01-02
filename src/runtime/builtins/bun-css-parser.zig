//
// Reads CSS text as tokens and blocks, for Bun.color: a port of the tokenizer and the parser of
// Bun 1.4.5's src/css/css_parser.rs (after rust-cssparser), with the tokens no colour uses read
// as one kind. Names are decoded into a small buffer, so a token owns no memory.
//

const std = @import("std");

const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;
const assert = std.debug.assert;

//
// Why parsing stopped.
//
pub const ParseError = error{ Invalid, EndOfInput, OutOfMemory };

//
// How deep blocks may nest. Deeper text is invalid, so it cannot use up the stack.
//
pub const depth_max: u32 = 256;

//
// The longest name kept, above the longest keyword of a colour.
//
pub const name_capacity = 32;

//
// A name with its escapes decoded. One that is too long to be a keyword is equal to none.
//
pub const Name = struct {
    bytes: [name_capacity]u8 = undefined,
    length: u32 = 0,
    is_too_long: bool = false,

    //
    // Adds bytes to the name.
    //
    pub fn append(self: *Name, bytes: []const u8) void {
        if (self.length + bytes.len > name_capacity) {
            self.is_too_long = true;
            return;
        }
        @memcpy(self.bytes[self.length..][0..bytes.len], bytes);
        self.length += @intCast(bytes.len);
    }

    //
    // Returns the text of the name, empty when it was too long to keep.
    //
    pub fn text(self: *const Name) []const u8 {
        if (self.is_too_long) {
            return "";
        }
        return self.bytes[0..self.length];
    }

    //
    // Returns whether the name is `keyword`, without regard to the case of ASCII letters.
    //
    pub fn is(self: *const Name, keyword: []const u8) bool {
        return std.ascii.eqlIgnoreCase(self.text(), keyword);
    }
};

//
// A number with a unit.
//
pub const Dimension = struct {
    value: f32,
    unit: Name,
};

//
// A token. `other` stands for every kind that is invalid in a colour.
//
pub const Token = union(enum) {
    ident: Name,
    function: Name,
    hash: Name,
    number: f32,
    percentage: f32,
    dimension: Dimension,
    delim: u8,
    whitespace,
    comment,
    comma,
    open_paren,
    open_square,
    open_curly,
    close_paren,
    close_square,
    close_curly,
    semicolon,
    other,
};

//
// The kinds of block a token opens.
//
pub const Block = enum {
    paren,
    square,
    curly,
};

//
// A place in the text to go back to.
//
pub const State = struct {
    position: usize,
    at_start_of: ?Block,
};

//
// What enter_block and enter_until put aside for the block around.
//
pub const Saved = struct {
    block: ?Block,
    stop_before: [3]u8,
};

//
// The bytes a parser stops before, of which the unused ones are zero.
//
pub const no_stop: [3]u8 = .{ 0, 0, 0 };

//
// The parser: the text, where it is, the block whose opening token it just read, the bytes it
// stops before and how deep it is.
//
pub const Parser = struct {
    source: []const u8,
    position: usize = 0,
    at_start_of: ?Block = null,
    stop_before: [3]u8 = no_stop,
    depth: u32 = 0,
    math_function_failures: u64 = 0,
    allocator: Allocator,

    //
    // Returns the place the parser is at.
    //
    pub fn state(self: *const Parser) State {
        return .{ .position = self.position, .at_start_of = self.at_start_of };
    }

    //
    // Goes back to a place.
    //
    pub fn reset(self: *Parser, start: State) void {
        self.position = start.position;
        self.at_start_of = start.at_start_of;
    }

    //
    // try_parse: gives the result of a parse begun at `start`, or goes back there and gives null
    // when it failed.
    //
    pub fn attempt(
        self: *Parser,
        comptime T: type,
        start: State,
        result: ParseError!T,
    ) error{OutOfMemory}!?T {
        if (result) |value| {
            return value;
        } else |problem| {
            if (problem == error.OutOfMemory) {
                return error.OutOfMemory;
            }
            self.reset(start);
            return null;
        }
    }

    //
    // Reads the next token that is neither whitespace nor a comment.
    //
    pub fn next(self: *Parser) ParseError!Token {
        try self.skip_opened_block();
        self.skip_whitespace();
        return self.next_raw();
    }

    //
    // Reads the next token that is no comment.
    //
    pub fn next_including_whitespace(self: *Parser) ParseError!Token {
        while (true) {
            const token = try self.next_raw();
            if (token != .comment) {
                return token;
            }
        }
    }

    //
    // Reads the next token of any kind, and notes the block it opens.
    //
    pub fn next_raw(self: *Parser) ParseError!Token {
        try self.skip_opened_block();
        if (self.is_at_stop(self.stop_before)) {
            return error.EndOfInput;
        }
        const token = self.read_token() orelse {
            return error.EndOfInput;
        };
        self.at_start_of = opened_block(token);
        return token;
    }

    //
    // Skips the block whose opening token was read last, when nothing parsed it.
    //
    pub fn skip_opened_block(self: *Parser) error{OutOfMemory}!void {
        const block = self.at_start_of orelse {
            return;
        };
        self.at_start_of = null;
        try self.skip_to_block_end(block);
    }

    //
    // Returns whether the next byte is one of `stops`.
    //
    pub fn is_at_stop(self: *const Parser, stops: [3]u8) bool {
        if (self.position >= self.source.len) {
            return false;
        }
        const byte = self.source[self.position];
        return byte != 0 and std.mem.indexOfScalar(u8, &stops, byte) != null;
    }

    //
    // Reads tokens up to the end of a block that is open.
    //
    pub fn skip_to_block_end(self: *Parser, block: Block) error{OutOfMemory}!void {
        var open: ArrayList(Block) = .empty;
        defer open.deinit(self.allocator);
        try open.append(self.allocator, block);
        while (self.read_token()) |token| {
            if (closed_block(token)) |closed| {
                if (open.getLast() == closed) {
                    _ = open.pop();
                    if (open.items.len == 0) {
                        return;
                    }
                }
            }
            if (opened_block(token)) |opened| {
                try open.append(self.allocator, opened);
            }
        }
    }

    //
    // Begins to parse inside the block whose opening token was just read.
    //
    pub fn enter_block(self: *Parser) ParseError!Saved {
        const block = self.at_start_of orelse {
            return error.Invalid;
        };
        if (self.depth == depth_max) {
            return error.Invalid;
        }
        const saved: Saved = .{ .block = block, .stop_before = self.stop_before };
        self.at_start_of = null;
        self.depth += 1;
        switch (block) {
            .paren => {
                self.stop_before = .{ ')', 0, 0 };
            },
            .square => {
                self.stop_before = .{ ']', 0, 0 };
            },
            .curly => {
                self.stop_before = .{ '}', 0, 0 };
            },
        }
        return saved;
    }

    //
    // parse_nested_block's end: checks that the block was read whole and moves past it.
    //
    pub fn leave_block(
        self: *Parser,
        comptime T: type,
        saved: Saved,
        result: ParseError!T,
    ) ParseError!T {
        const checked = self.check_exhausted(T, result);
        try self.skip_opened_block();
        self.stop_before = saved.stop_before;
        self.depth -= 1;
        try self.skip_to_block_end(saved.block.?);
        return checked;
    }

    //
    // Begins to parse up to the next comma of the block the parser is in.
    //
    pub fn enter_until_comma(self: *Parser) Saved {
        const saved: Saved = .{ .block = null, .stop_before = self.stop_before };
        self.stop_before[2] = ',';
        return saved;
    }

    //
    // parse_until_before's end: checks that everything up to the comma was read and moves to it.
    //
    pub fn leave_until_comma(
        self: *Parser,
        comptime T: type,
        saved: Saved,
        result: ParseError!T,
    ) ParseError!T {
        const checked = self.check_exhausted(T, result);
        const stops = self.stop_before;
        self.stop_before = saved.stop_before;
        try self.skip_opened_block();
        while (!self.is_at_stop(stops)) {
            const token = self.read_token() orelse {
                break;
            };
            if (opened_block(token)) |block| {
                try self.skip_to_block_end(block);
            }
        }
        return checked;
    }

    //
    // Turns a result into a failure when something is left to read after it.
    //
    pub fn check_exhausted(
        self: *Parser,
        comptime T: type,
        result: ParseError!T,
    ) ParseError!T {
        const value = try result;
        if (!try self.is_exhausted()) {
            return error.Invalid;
        }
        return value;
    }

    //
    // Returns whether only whitespace and comments are left.
    //
    pub fn is_exhausted(self: *Parser) error{OutOfMemory}!bool {
        const start = self.state();
        defer self.reset(start);
        if (self.next()) |_| {
            return false;
        } else |problem| {
            if (problem == error.OutOfMemory) {
                return error.OutOfMemory;
            }
            return problem == error.EndOfInput;
        }
    }

    //
    // Reads a comma.
    //
    pub fn expect_comma(self: *Parser) ParseError!void {
        if (try self.next() != .comma) {
            return error.Invalid;
        }
    }

    //
    // Reads the delimiter `byte`.
    //
    pub fn expect_delim(self: *Parser, byte: u8) ParseError!void {
        const token = try self.next();
        if (token != .delim or token.delim != byte) {
            return error.Invalid;
        }
    }

    //
    // Reads a number.
    //
    pub fn expect_number(self: *Parser) ParseError!f32 {
        const token = try self.next();
        if (token != .number) {
            return error.Invalid;
        }
        return token.number;
    }

    //
    // Reads a percentage, where 1 is 100%.
    //
    pub fn expect_percentage(self: *Parser) ParseError!f32 {
        const token = try self.next();
        if (token != .percentage) {
            return error.Invalid;
        }
        return token.percentage;
    }

    //
    // Reads an identifier.
    //
    pub fn expect_ident(self: *Parser) ParseError!Name {
        const token = try self.next();
        if (token != .ident) {
            return error.Invalid;
        }
        return token.ident;
    }

    //
    // Reads the identifier `keyword`.
    //
    pub fn expect_ident_matching(self: *Parser, keyword: []const u8) ParseError!void {
        const name = try self.expect_ident();
        if (!name.is(keyword)) {
            return error.Invalid;
        }
    }

    //
    // Reads one of the keywords that the fields of `Keywords` name, where an underscore stands
    // for a hyphen.
    //
    pub fn expect_keyword(self: *Parser, comptime Keywords: type) ParseError!Keywords {
        const name = try self.expect_ident();
        inline for (@typeInfo(Keywords).@"enum".fields) |field| {
            if (name.is(comptime hyphenated(field.name))) {
                return @field(Keywords, field.name);
            }
        }
        return error.Invalid;
    }

    //
    // Skips whitespace and comments.
    //
    pub fn skip_whitespace(self: *Parser) void {
        while (self.position < self.source.len) {
            switch (self.source[self.position]) {
                ' ', '\t', '\n', 0x0c, '\r' => {
                    self.position += 1;
                },
                '/' => {
                    if (!self.starts_with("/*")) {
                        return;
                    }
                    self.skip_comment();
                },
                else => {
                    return;
                },
            }
        }
    }

    //
    // Skips a comment, or the rest of the text when it does not end.
    //
    pub fn skip_comment(self: *Parser) void {
        assert(self.starts_with("/*"));
        const end = std.mem.indexOfPos(u8, self.source, self.position + 2, "*/") orelse {
            self.position = self.source.len;
            return;
        };
        self.position = end + 2;
    }

    //
    // Returns whether the text goes on with `needle`.
    //
    pub fn starts_with(self: *const Parser, needle: []const u8) bool {
        return std.mem.startsWith(u8, self.source[self.position..], needle);
    }

    //
    // Returns the byte `offset` bytes ahead, or null past the end.
    //
    pub fn byte_at(self: *const Parser, offset: usize) ?u8 {
        if (self.position + offset >= self.source.len) {
            return null;
        }
        return self.source[self.position + offset];
    }

    //
    // Returns whether a digit is `offset` bytes ahead.
    //
    pub fn is_digit_at(self: *const Parser, offset: usize) bool {
        const byte = self.byte_at(offset) orelse {
            return false;
        };
        return std.ascii.isDigit(byte);
    }

    //
    // Returns whether a newline is `offset` bytes ahead.
    //
    pub fn is_newline_at(self: *const Parser, offset: usize) bool {
        const byte = self.byte_at(offset) orelse {
            return false;
        };
        return byte == '\n' or byte == '\r' or byte == 0x0c;
    }

    //
    // Returns whether a byte `offset` bytes ahead begins a name, hyphens aside.
    //
    pub fn is_name_byte_at(self: *const Parser, offset: usize) bool {
        const byte = self.byte_at(offset) orelse {
            return false;
        };
        return switch (byte) {
            'a'...'z', 'A'...'Z', '_', 0, 0x80...0xff => true,
            '\\' => !self.is_newline_at(1),
            else => false,
        };
    }

    //
    // Returns whether the text goes on with an identifier.
    //
    pub fn is_ident_start(self: *const Parser) bool {
        if (self.byte_at(0) == '-') {
            return self.byte_at(1) == '-' or self.is_name_byte_at(1);
        }
        return self.is_name_byte_at(0);
    }

    //
    // The tokenizer: reads one token, or gives null at the end of the text.
    //
    pub fn read_token(self: *Parser) ?Token {
        const byte = self.byte_at(0) orelse {
            return null;
        };
        switch (byte) {
            ' ', '\t', '\n', 0x0c, '\r' => {
                const rest = self.source[self.position..];
                const length = std.mem.indexOfNone(u8, rest, " \t\n\x0c\r") orelse rest.len;
                self.position += length;
                return .whitespace;
            },
            '"', '\'' => {
                self.skip_string(byte);
                return .other;
            },
            '#' => {
                self.position += 1;
                if (self.is_ident_start() or self.is_digit_at(0) or self.byte_at(0) == '-') {
                    return .{ .hash = self.read_name() };
                }
                return .{ .delim = '#' };
            },
            '+', '-', '.', '0'...'9' => {
                if (self.is_number_start()) {
                    return self.read_numeric();
                }
                if (byte == '-' and self.starts_with("-->")) {
                    self.position += 3;
                    return .other;
                }
                if (byte == '-' and self.is_ident_start()) {
                    return self.read_ident_like();
                }
                return self.single(.{ .delim = byte });
            },
            '/' => {
                if (self.starts_with("/*")) {
                    self.skip_comment();
                    return .comment;
                }
                return self.single(.{ .delim = '/' });
            },
            '(' => {
                return self.single(.open_paren);
            },
            ')' => {
                return self.single(.close_paren);
            },
            '[' => {
                return self.single(.open_square);
            },
            ']' => {
                return self.single(.close_square);
            },
            '{' => {
                return self.single(.open_curly);
            },
            '}' => {
                return self.single(.close_curly);
            },
            ',' => {
                return self.single(.comma);
            },
            ';' => {
                return self.single(.semicolon);
            },
            '$', '*', '^', '|', '~' => {
                if (self.byte_at(1) == '=') {
                    self.position += 2;
                    return .other;
                }
                return self.single(.{ .delim = byte });
            },
            'a'...'z', 'A'...'Z', '_', 0, 0x80...0xff => {
                return self.read_ident_like();
            },
            '\\' => {
                if (!self.is_newline_at(1)) {
                    return self.read_ident_like();
                }
                return self.single(.{ .delim = '\\' });
            },
            else => {
                return self.single(.{ .delim = byte });
            },
        }
    }

    //
    // Moves past one byte and gives its token.
    //
    pub fn single(self: *Parser, token: Token) Token {
        self.position += 1;
        return token;
    }

    //
    // Returns whether the text goes on with a number, its sign included.
    //
    pub fn is_number_start(self: *const Parser) bool {
        var offset: usize = 0;
        const byte = self.byte_at(0) orelse {
            return false;
        };
        if (byte == '+' or byte == '-') {
            offset = 1;
        }
        if (self.is_digit_at(offset)) {
            return true;
        }
        return self.byte_at(offset) == '.' and self.is_digit_at(offset + 1);
    }

    //
    // Moves past a quoted string.
    //
    pub fn skip_string(self: *Parser, quote: u8) void {
        self.position += 1;
        while (self.byte_at(0)) |byte| {
            if (self.is_newline_at(0)) {
                return;
            }
            self.position += 1;
            if (byte == quote) {
                return;
            }
            if (byte == '\\' and self.position < self.source.len) {
                self.position += 1;
            }
        }
    }

    //
    // Reads decimal digits into a number, adding them to `start`.
    //
    pub fn read_digits(self: *Parser, start: f64) f64 {
        var value = start;
        while (self.is_digit_at(0)) {
            value = value * 10.0 + @as(f64, @floatFromInt(self.source[self.position] - '0'));
            self.position += 1;
        }
        return value;
    }

    //
    // Reads a sign, when there is one, and returns 1 or -1.
    //
    pub fn read_sign(self: *Parser) f64 {
        const byte = self.byte_at(0) orelse {
            return 1.0;
        };
        if (byte != '-' and byte != '+') {
            return 1.0;
        }
        self.position += 1;
        if (byte == '-') {
            return -1.0;
        }
        return 1.0;
    }

    //
    // consume_numeric: reads a number, a percentage or a dimension.
    //
    pub fn read_numeric(self: *Parser) Token {
        const sign = self.read_sign();
        const integral_part = self.read_digits(0.0);
        var fractional_part: f64 = 0.0;
        if (self.byte_at(0) == '.' and self.is_digit_at(1)) {
            self.position += 1;
            var factor: f64 = 0.1;
            while (self.is_digit_at(0)) {
                const digit: f64 = @floatFromInt(self.source[self.position] - '0');
                fractional_part += digit * factor;
                factor *= 0.1;
                self.position += 1;
            }
        }
        var value = sign * (integral_part + fractional_part);
        if (self.is_exponent_start()) {
            self.position += 1;
            const exponent_sign = self.read_sign();
            const exponent = self.read_digits(0.0);
            value *= std.math.pow(f64, 10.0, exponent_sign * exponent);
        }
        if (self.byte_at(0) == '%') {
            self.position += 1;
            return .{ .percentage = @floatCast(value / 100.0) };
        }
        if (self.is_ident_start()) {
            return .{ .dimension = .{ .value = @floatCast(value), .unit = self.read_name() } };
        }
        return .{ .number = @floatCast(value) };
    }

    //
    // Returns whether the text goes on with an exponent.
    //
    pub fn is_exponent_start(self: *const Parser) bool {
        const byte = self.byte_at(0) orelse {
            return false;
        };
        if (byte != 'e' and byte != 'E') {
            return false;
        }
        if (self.is_digit_at(1)) {
            return true;
        }
        const has_sign = self.byte_at(1) == '+' or self.byte_at(1) == '-';
        return has_sign and self.is_digit_at(2);
    }

    //
    // consume_ident_like: reads an identifier, a function or an unquoted url(), which no colour
    // holds.
    //
    pub fn read_ident_like(self: *Parser) Token {
        const name = self.read_name();
        if (self.byte_at(0) != '(') {
            return .{ .ident = name };
        }
        self.position += 1;
        if (name.is("url")) {
            const rest = self.source[self.position..];
            const first = std.mem.indexOfNone(u8, rest, " \t\n\x0c\r") orelse rest.len;
            if (first == rest.len or (rest[first] != '"' and rest[first] != '\'')) {
                const length = std.mem.indexOfScalar(u8, rest, ')') orelse rest.len - 1;
                self.position += length + 1;
                return .other;
            }
        }
        return .{ .function = name };
    }

    //
    // consume_name: reads a name and decodes its escapes.
    //
    pub fn read_name(self: *Parser) Name {
        var name: Name = .{};
        while (self.byte_at(0)) |byte| {
            switch (byte) {
                'a'...'z', 'A'...'Z', '0'...'9', '_', '-', 0x80...0xff => {
                    self.position += 1;
                    name.append(&.{byte});
                },
                '\\' => {
                    if (self.is_newline_at(1)) {
                        return name;
                    }
                    self.position += 1;
                    self.read_escape(&name);
                },
                0 => {
                    self.position += 1;
                    name.append(&std.unicode.replacement_character_utf8);
                },
                else => {
                    return name;
                },
            }
        }
        return name;
    }

    //
    // consume_escape: reads what follows a backslash and adds the character it stands for.
    //
    pub fn read_escape(self: *Parser, name: *Name) void {
        const byte = self.byte_at(0) orelse {
            name.append(&std.unicode.replacement_character_utf8);
            return;
        };
        if (!std.ascii.isHex(byte)) {
            const length = std.unicode.utf8ByteSequenceLength(byte) catch 1;
            const end = @min(self.position + length, self.source.len);
            if (byte == 0) {
                name.append(&std.unicode.replacement_character_utf8);
            } else {
                name.append(self.source[self.position..end]);
            }
            self.position = end;
            return;
        }
        var code: u32 = 0;
        var count: u32 = 0;
        while (count < 6) : (count += 1) {
            const digit = self.byte_at(0) orelse {
                break;
            };
            const value = std.fmt.charToDigit(digit, 16) catch {
                break;
            };
            code = code * 16 + value;
            self.position += 1;
        }
        if (self.starts_with("\r\n")) {
            self.position += 2;
        } else if (self.is_newline_at(0) or self.byte_at(0) == ' ' or self.byte_at(0) == '\t') {
            self.position += 1;
        }
        if (code == 0 or code > 0x10ffff or (code >= 0xd800 and code <= 0xdfff)) {
            code = std.unicode.replacement_character;
        }
        var encoded: [4]u8 = undefined;
        const length = std.unicode.utf8Encode(@intCast(code), &encoded) catch {
            unreachable;
        };
        name.append(encoded[0..length]);
    }
};

//
// Returns the block a token opens, or null.
//
pub fn opened_block(token: Token) ?Block {
    return switch (token) {
        .function, .open_paren => .paren,
        .open_square => .square,
        .open_curly => .curly,
        else => null,
    };
}

//
// Returns the block a token closes, or null.
//
pub fn closed_block(token: Token) ?Block {
    return switch (token) {
        .close_paren => .paren,
        .close_square => .square,
        .close_curly => .curly,
        else => null,
    };
}

//
// Returns a name with hyphens in place of its underscores.
//
pub fn hyphenated(comptime name: []const u8) []const u8 {
    var made: [name.len]u8 = undefined;
    for (name, 0..) |byte, index| {
        made[index] = byte;
        if (byte == '_') {
            made[index] = '-';
        }
    }
    const finished = made;
    return &finished;
}
