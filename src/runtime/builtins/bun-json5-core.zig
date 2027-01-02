//
// Bun's JSON5 parser, ported function by function from src/parsers/json5.rs of Bun 1.4.5: a scanner
// that turns JSON5 text into tokens and a parser that reads only tokens, filling a tree of plain
// values. JSON5 is JSON with comments, trailing commas, unquoted keys, single-quoted strings,
// hexadecimal numbers, Infinity and NaN. What Bun's parser has for its formatter alone, the tokens
// of a text as written, is left out. This file knows nothing of the runtime.
//

const std = @import("std");
const data_tree = @import("bun-data-tree.zig");
const unicode_properties = @import("../unicode-properties.zig");

const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;
const ParseError = data_tree.ParseError;
const Tree = data_tree.Tree;
const assert = std.debug.assert;

//
// A token. A text or identifier token owns its text until the parser takes it.
//
pub const Token = union(enum) {
    eof,
    left_brace,
    right_brace,
    left_bracket,
    right_bracket,
    colon,
    comma,
    text: []u8,
    number: f64,
    boolean: bool,
    null,
    identifier: []u8,
};

//
// The text being parsed, where the scanner is in it, the token scanned last, and the message of the
// error that ended the parse.
//
pub const Parser = struct {
    source: []const u8,
    pos: usize = 0,
    token: Token = .eof,

    //
    // Whether nothing was scanned before the token being scanned.
    //
    is_first_token: bool = true,

    //
    // The lowest stack address the parser may reach.
    //
    stack_floor: usize,
    message: []const u8 = "",
};

//
// Parses a JSON5 document into `tree` and returns its root. On a syntax error `message` is set to
// Bun's message. `stack_floor` is the lowest stack address the parser may reach.
//
pub fn parse(
    gpa: Allocator,
    tree: *Tree,
    source: []const u8,
    stack_floor: usize,
    message: *[]const u8,
) ParseError!u32 {
    var parser: Parser = .{ .source = source, .stack_floor = stack_floor };
    defer free_token(gpa, &parser);
    return parse_root(gpa, &parser, tree) catch |err| {
        message.* = parser.message;
        return err;
    };
}

//
// Keeps the message of a syntax error and returns the error.
//
pub fn fail(parser: *Parser, message: []const u8) ParseError {
    assert(message.len > 0);
    parser.message = message;
    return error.SyntaxError;
}

//
// Frees what the current token owns and leaves the end-of-text token in its place.
//
pub fn free_token(gpa: Allocator, parser: *Parser) void {
    switch (parser.token) {
        .text, .identifier => |text| gpa.free(text),
        else => {},
    }
    parser.token = .eof;
}

//
// Returns the byte at the current position, or 0 at the end of the text.
//
pub fn peek(parser: *const Parser) u8 {
    if (parser.pos < parser.source.len) {
        return parser.source[parser.pos];
    }
    return 0;
}

//
// Moves past one byte and returns the token it is.
//
pub fn take_byte(parser: *Parser, token: Token) Token {
    parser.pos += 1;
    return token;
}

//
// Scans the next token into parser.token, skipping white space and comments.
//
pub fn scan(gpa: Allocator, parser: *Parser) ParseError!void {
    parser.is_first_token = parser.token == .eof;
    free_token(gpa, parser);
    while (true) {
        const byte = peek(parser);
        switch (byte) {
            0 => {
                if (parser.pos < parser.source.len) {
                    return fail(parser, "Unexpected character");
                }
                return;
            },
            '\t', '\n', '\r', ' ', 0x0b, 0x0c => {
                parser.pos += 1;
            },
            '{' => {
                parser.token = take_byte(parser, .left_brace);
                return;
            },
            '}' => {
                parser.token = take_byte(parser, .right_brace);
                return;
            },
            '[' => {
                parser.token = take_byte(parser, .left_bracket);
                return;
            },
            ']' => {
                parser.token = take_byte(parser, .right_bracket);
                return;
            },
            ':' => {
                parser.token = take_byte(parser, .colon);
                return;
            },
            ',' => {
                parser.token = take_byte(parser, .comma);
                return;
            },
            '+', '-' => {
                parser.pos += 1;
                const number = try scan_signed_value(parser, byte == '-');
                parser.token = .{ .number = number };
                return;
            },
            '"', '\'' => {
                const text = try scan_string(gpa, parser);
                parser.token = .{ .text = text };
                return;
            },
            '0'...'9', '.' => {
                const number = try scan_number(parser);
                parser.token = .{ .number = number };
                return;
            },
            '/' => {
                try skip_comment(parser);
            },
            else => {
                const white_space = multi_byte_white_space(parser);
                if (white_space == 0) {
                    const word = try scan_word(gpa, parser);
                    parser.token = word;
                    return;
                }
                parser.pos += white_space;
            },
        }
    }
}

//
// Skips the comment at the current position, or fails when the slash starts none.
//
pub fn skip_comment(parser: *Parser) ParseError!void {
    var next: u8 = 0;
    if (parser.pos + 1 < parser.source.len) {
        next = parser.source[parser.pos + 1];
    }
    if (next == '/') {
        parser.pos += 2;
        skip_to_end_of_line(parser);
        return;
    }
    if (next == '*') {
        parser.pos += 2;
        return skip_block_comment(parser);
    }
    return fail(parser, "Unexpected character");
}

//
// Scans a keyword or an identifier.
//
pub fn scan_word(gpa: Allocator, parser: *Parser) ParseError!Token {
    const byte = peek(parser);
    if (byte == 't' and scan_keyword(parser, "true")) {
        return .{ .boolean = true };
    }
    if (byte == 'f' and scan_keyword(parser, "false")) {
        return .{ .boolean = false };
    }
    if (byte == 'n' and scan_keyword(parser, "null")) {
        return .null;
    }
    if (std.ascii.isAlphabetic(byte) or byte == '_' or byte == '$' or byte == '\\') {
        return .{ .identifier = try scan_identifier(gpa, parser) };
    }
    if (byte >= 0x80 and is_identifier_start(read_code_point(parser).?.code_point)) {
        return .{ .identifier = try scan_identifier(gpa, parser) };
    }
    return fail(parser, "Unexpected character");
}

//
// Moves past `keyword` when the text has it here as a whole word, and returns whether it had.
//
pub fn scan_keyword(parser: *Parser, keyword: []const u8) bool {
    const rest = parser.source[parser.pos..];
    if (!std.mem.startsWith(u8, rest, keyword)) {
        return false;
    }
    if (rest.len > keyword.len) {
        const next = rest[keyword.len];
        if (is_identifier_byte(next) or next == '\\' or next >= 0x80) {
            return false;
        }
    }
    parser.pos += keyword.len;
    return true;
}

//
// Scans the number after a sign.
//
pub fn scan_signed_value(parser: *Parser, is_negative: bool) ParseError!f64 {
    var value: f64 = 0;
    switch (peek(parser)) {
        '0'...'9', '.' => {
            value = try scan_number(parser);
        },
        'I' => {
            if (!scan_keyword(parser, "Infinity")) {
                return fail(parser, "Unexpected character");
            }
            value = std.math.inf(f64);
        },
        'N' => {
            if (!scan_keyword(parser, "NaN")) {
                return fail(parser, "Unexpected character");
            }
            value = std.math.nan(f64);
        },
        0 => {
            // Bun looks at the kind of the token before the sign, which is the end of the text only
            // when nothing was scanned before.
            if (parser.is_first_token) {
                return fail(parser, "Unexpected end of input");
            }
            return fail(parser, "Unexpected token");
        },
        else => {
            return fail(parser, "Unexpected character");
        },
    }
    if (is_negative) {
        return -value;
    }
    return value;
}

//
// Parses the whole document: one value with nothing after it.
//
pub fn parse_root(gpa: Allocator, parser: *Parser, tree: *Tree) ParseError!u32 {
    try scan(gpa, parser);
    const result = try parse_value(gpa, parser, tree);
    if (parser.token != .eof) {
        return fail(parser, "Unexpected token after JSON5 value");
    }
    return result;
}

//
// Adds `node` and scans the token after it.
//
pub fn finish_leaf(
    gpa: Allocator,
    parser: *Parser,
    tree: *Tree,
    node: data_tree.Node,
) ParseError!u32 {
    const index = try data_tree.add_node(gpa, tree, node);
    try scan(gpa, parser);
    return index;
}

//
// Adds the text of the current token, which the tree takes over, and scans the token after it.
//
pub fn finish_text(gpa: Allocator, parser: *Parser, tree: *Tree, text: []u8) ParseError!u32 {
    const index = try data_tree.add_node(gpa, tree, .{ .text = text });
    parser.token = .null;
    try scan(gpa, parser);
    return index;
}

//
// Parses the value that starts with the current token.
//
pub fn parse_value(gpa: Allocator, parser: *Parser, tree: *Tree) ParseError!u32 {
    if (data_tree.stack_is_exhausted(parser.stack_floor)) {
        return error.StackOverflow;
    }
    switch (parser.token) {
        .left_brace => return parse_object(gpa, parser, tree),
        .left_bracket => return parse_array(gpa, parser, tree),
        .text => |text| return finish_text(gpa, parser, tree, text),
        .number => |number| return finish_leaf(gpa, parser, tree, .{ .number = number }),
        .boolean => |value| return finish_leaf(gpa, parser, tree, .{ .boolean = value }),
        .null => return finish_leaf(gpa, parser, tree, .null),
        .identifier => |text| {
            if (std.mem.eql(u8, text, "NaN")) {
                return finish_leaf(gpa, parser, tree, .{ .number = std.math.nan(f64) });
            }
            if (std.mem.eql(u8, text, "Infinity")) {
                return finish_leaf(gpa, parser, tree, .{ .number = std.math.inf(f64) });
            }
            return fail(parser, "Unexpected token");
        },
        .eof => return fail(parser, "Unexpected end of input"),
        else => return fail(parser, "Unexpected token"),
    }
}

//
// Returns whether a token can start a value, which decides between "a comma was expected" and "the
// closing bracket was expected".
//
pub fn can_start_value(token: Token) bool {
    return switch (token) {
        .text, .number, .boolean, .identifier, .null, .left_brace, .left_bracket => true,
        .eof, .right_brace, .right_bracket, .colon, .comma => false,
    };
}

//
// Parses an object, from its opening brace.
//
pub fn parse_object(gpa: Allocator, parser: *Parser, tree: *Tree) ParseError!u32 {
    const object = try data_tree.add_node(gpa, tree, .{ .object = .empty });
    try scan(gpa, parser);
    while (parser.token != .right_brace) {
        const key = try parse_object_key(gpa, parser, tree);
        if (parser.token != .colon) {
            return fail(parser, "Expected ':' after object key");
        }
        try scan(gpa, parser);
        const value = try parse_value(gpa, parser, tree);
        try data_tree.add_property(gpa, tree, object, key, value);
        switch (parser.token) {
            .comma => try scan(gpa, parser),
            .right_brace => {},
            .eof => return fail(parser, "Unterminated object"),
            else => {
                if (can_start_value(parser.token)) {
                    return fail(parser, "Expected ','");
                }
                return fail(parser, "Expected '}'");
            },
        }
    }
    try scan(gpa, parser);
    return object;
}

//
// Parses the key of a property.
//
pub fn parse_object_key(gpa: Allocator, parser: *Parser, tree: *Tree) ParseError!u32 {
    switch (parser.token) {
        .text, .identifier => |text| return finish_text(gpa, parser, tree, text),
        .boolean => |value| return finish_leaf(gpa, parser, tree, .{ .boolean = value }),
        .null => return finish_leaf(gpa, parser, tree, .null),
        .eof => return fail(parser, "Unexpected end of input"),
        else => return fail(parser, "Invalid identifier start character"),
    }
}

//
// Parses an array, from its opening bracket.
//
pub fn parse_array(gpa: Allocator, parser: *Parser, tree: *Tree) ParseError!u32 {
    const array = try data_tree.add_node(gpa, tree, .{ .array = .empty });
    try scan(gpa, parser);
    while (parser.token != .right_bracket) {
        const item = try parse_value(gpa, parser, tree);
        try data_tree.add_item(gpa, tree, array, item);
        switch (parser.token) {
            .comma => try scan(gpa, parser),
            .right_bracket => {},
            .eof => return fail(parser, "Unterminated array"),
            else => {
                if (can_start_value(parser.token)) {
                    return fail(parser, "Expected ','");
                }
                return fail(parser, "Expected ']'");
            },
        }
    }
    try scan(gpa, parser);
    return array;
}

//
// Scans a quoted string and returns its text with the escapes resolved.
//
pub fn scan_string(gpa: Allocator, parser: *Parser) ParseError![]u8 {
    const quote = parser.source[parser.pos];
    parser.pos += 1;
    var text: ArrayList(u8) = .empty;
    defer text.deinit(gpa);
    while (parser.pos < parser.source.len) {
        const byte = parser.source[parser.pos];
        parser.pos += 1;
        if (byte == quote) {
            return text.toOwnedSlice(gpa);
        }
        if (byte == '\\') {
            try parse_escape_sequence(gpa, parser, &text);
        } else if (byte == '\n' or byte == '\r') {
            return fail(parser, "Unterminated string");
        } else {
            try text.append(gpa, byte);
        }
    }
    return fail(parser, "Unterminated string");
}

//
// Resolves the escape after a backslash into `text`.
//
pub fn parse_escape_sequence(
    gpa: Allocator,
    parser: *Parser,
    text: *ArrayList(u8),
) ParseError!void {
    if (parser.pos >= parser.source.len) {
        return fail(parser, "Unexpected end of input in escape sequence");
    }
    const byte = parser.source[parser.pos];
    parser.pos += 1;
    switch (byte) {
        'b' => try text.append(gpa, 0x08),
        'f' => try text.append(gpa, 0x0c),
        'n' => try text.append(gpa, '\n'),
        'r' => try text.append(gpa, '\r'),
        't' => try text.append(gpa, '\t'),
        'v' => try text.append(gpa, 0x0b),
        '0' => {
            if (std.ascii.isDigit(peek(parser))) {
                return fail(parser, octal_message);
            }
            try text.append(gpa, 0);
        },
        'x' => {
            const value = try read_hex_digits(parser, 2, "Invalid hex escape");
            try append_code_point(gpa, text, value);
        },
        'u' => try parse_unicode_escape(gpa, parser, text),
        '\r' => {
            if (peek(parser) == '\n') {
                parser.pos += 1;
            }
        },
        '\n' => {},
        '1'...'9' => return fail(parser, octal_message),
        0xe2 => {
            const rest = parser.source[parser.pos..];
            const is_separator = rest.len >= 2 and rest[0] == 0x80 and
                (rest[1] == 0xa8 or rest[1] == 0xa9);
            if (is_separator) {
                parser.pos += 2;
            } else {
                try text.append(gpa, 0xe2);
            }
        },
        else => try text.append(gpa, byte),
    }
}

//
// The message for a backslash before a digit that is no \0.
//
pub const octal_message = "Octal escape sequences are not allowed in JSON5";

//
// The message for a \u without four hexadecimal digits.
//
pub const unicode_message = "Invalid unicode escape: expected 4 hex digits";

//
// Resolves the digits of a \u escape, joining two escapes that make a surrogate pair.
//
pub fn parse_unicode_escape(
    gpa: Allocator,
    parser: *Parser,
    text: *ArrayList(u8),
) ParseError!void {
    const first = try read_hex_digits(parser, 4, unicode_message);
    const is_lead = first >= 0xd800 and first <= 0xdbff;
    if (!is_lead or !std.mem.startsWith(u8, parser.source[parser.pos..], "\\u")) {
        return append_code_point(gpa, text, first);
    }
    parser.pos += 2;
    const second = try read_hex_digits(parser, 4, unicode_message);
    if (second >= 0xdc00 and second <= 0xdfff) {
        return append_code_point(gpa, text, join_surrogates(first, second));
    }
    try append_code_point(gpa, text, first);
    try append_code_point(gpa, text, second);
}

//
// Returns the code point of a surrogate pair.
//
pub fn join_surrogates(lead: u21, trail: u21) u21 {
    assert(lead >= 0xd800 and lead <= 0xdbff);
    assert(trail >= 0xdc00 and trail <= 0xdfff);
    return 0x10000 + ((lead - 0xd800) << 10) + (trail - 0xdc00);
}

//
// Moves past decimal digits and returns whether there was one.
//
pub fn skip_digits(parser: *Parser) bool {
    const start = parser.pos;
    while (std.ascii.isDigit(peek(parser))) {
        parser.pos += 1;
    }
    return parser.pos > start;
}

//
// Scans an unsigned number, decimal or hexadecimal.
//
pub fn scan_number(parser: *Parser) ParseError!f64 {
    const start = parser.pos;
    if (peek(parser) == '0' and parser.pos + 1 < parser.source.len) {
        switch (parser.source[parser.pos + 1]) {
            'x', 'X' => return scan_hex_number(parser),
            '0'...'9' => return fail(parser, "Leading zeros are not allowed in JSON5"),
            else => {},
        }
    }
    var has_digits = skip_digits(parser);
    if (peek(parser) == '.') {
        parser.pos += 1;
        if (skip_digits(parser)) {
            has_digits = true;
        }
    }
    if (!has_digits) {
        return fail(parser, "Invalid number");
    }
    if (peek(parser) == 'e' or peek(parser) == 'E') {
        parser.pos += 1;
        if (peek(parser) == '+' or peek(parser) == '-') {
            parser.pos += 1;
        }
        if (!skip_digits(parser)) {
            return fail(parser, "Invalid number");
        }
    }
    return std.fmt.parseFloat(f64, parser.source[start..parser.pos]) catch {
        return fail(parser, "Invalid number");
    };
}

//
// Scans a hexadecimal number, from its 0x, of at most 64 bits.
//
pub fn scan_hex_number(parser: *Parser) ParseError!f64 {
    parser.pos += 2;
    const start = parser.pos;
    while (std.ascii.isHex(peek(parser))) {
        parser.pos += 1;
    }
    const value = std.fmt.parseInt(u64, parser.source[start..parser.pos], 16) catch {
        return fail(parser, "Invalid hex number");
    };
    return @floatFromInt(value);
}

//
// Scans an identifier, whose characters may be \u escapes, and returns its text.
//
pub fn scan_identifier(gpa: Allocator, parser: *Parser) ParseError![]u8 {
    var text: ArrayList(u8) = .empty;
    defer text.deinit(gpa);
    while (read_code_point(parser)) |next| {
        const is_first = text.items.len == 0;
        var code_point = next.code_point;
        const is_escape = code_point == '\\';
        if (is_escape) {
            parser.pos += 1;
            if (peek(parser) != 'u') {
                return fail(parser, unicode_message);
            }
            parser.pos += 1;
            code_point = try read_hex_digits(parser, 4, unicode_message);
        }
        var belongs = is_identifier_part(code_point);
        if (is_first) {
            belongs = is_identifier_start(code_point);
        }
        if (!belongs) {
            if (is_escape or is_first) {
                return fail(parser, "Invalid identifier start character");
            }
            break;
        }
        if (!is_escape) {
            parser.pos += next.length;
        }
        try append_code_point(gpa, &text, code_point);
    }
    return text.toOwnedSlice(gpa);
}

//
// Moves to the line terminator that ends a // comment, or to the end of the text.
//
pub fn skip_to_end_of_line(parser: *Parser) void {
    while (parser.pos < parser.source.len) {
        const byte = parser.source[parser.pos];
        if (byte == '\n' or byte == '\r') {
            return;
        }
        if (is_line_separator(parser.source, parser.pos)) {
            return;
        }
        parser.pos += 1;
    }
}

//
// Returns whether U+2028 or U+2029 is at `position`.
//
pub fn is_line_separator(source: []const u8, position: usize) bool {
    const rest = source[position..];
    if (rest.len < 3) {
        return false;
    }
    return rest[0] == 0xe2 and rest[1] == 0x80 and (rest[2] == 0xa8 or rest[2] == 0xa9);
}

//
// Moves past the end of a block comment.
//
pub fn skip_block_comment(parser: *Parser) ParseError!void {
    const close = std.mem.indexOfPos(u8, parser.source, parser.pos, "*/") orelse {
        return fail(parser, "Unterminated multi-line comment");
    };
    parser.pos = close + 2;
}

//
// Returns the length of the white space character of more than one byte here, or 0.
//
pub fn multi_byte_white_space(parser: *const Parser) u8 {
    const rest = parser.source[parser.pos..];
    if (rest.len >= 2 and rest[0] == 0xc2 and rest[1] == 0xa0) {
        return 2;
    }
    if (rest.len < 3) {
        return 0;
    }
    const code: u24 = (@as(u24, rest[0]) << 16) | (@as(u24, rest[1]) << 8) | rest[2];
    return switch (code) {
        0xefbbbf, 0xe280a8, 0xe280a9, 0xe19a80, 0xe280af, 0xe2819f, 0xe38080 => 3,
        0xe28080...0xe2808a => 3,
        else => 0,
    };
}

//
// Reads exactly `count` hexadecimal digits, or fails with `message`.
//
pub fn read_hex_digits(parser: *Parser, count: u8, message: []const u8) ParseError!u21 {
    assert(count <= 4);
    var value: u21 = 0;
    for (0..count) |_| {
        const digit = std.fmt.charToDigit(peek(parser), 16) catch {
            return fail(parser, message);
        };
        value = value * 16 + digit;
        parser.pos += 1;
    }
    return value;
}

//
// A code point and how many bytes it takes.
//
pub const CodePoint = struct {
    code_point: u21,
    length: u8,
};

//
// Returns the code point at the current position, or null at the end of the text.
//
pub fn read_code_point(parser: *const Parser) ?CodePoint {
    return code_point_at(parser.source, parser.pos);
}

//
// Returns the code point at `position`, taking a byte that starts no valid sequence as itself, or
// null at the end of the text.
//
pub fn code_point_at(source: []const u8, position: usize) ?CodePoint {
    if (position >= source.len) {
        return null;
    }
    const rest = source[position..];
    const single: CodePoint = .{ .code_point = rest[0], .length = 1 };
    const length = std.unicode.utf8ByteSequenceLength(rest[0]) catch return single;
    if (length > rest.len) {
        return single;
    }
    const code_point = std.unicode.wtf8Decode(rest[0..length]) catch return single;
    return .{ .code_point = code_point, .length = length };
}

//
// Appends a code point as WTF-8, so a surrogate without its pair is kept.
//
pub fn append_code_point(
    gpa: Allocator,
    text: *ArrayList(u8),
    code_point: u21,
) Allocator.Error!void {
    assert(code_point <= 0x10ffff);
    var bytes: [4]u8 = undefined;
    const length = std.unicode.wtf8Encode(code_point, &bytes) catch unreachable;
    try text.appendSlice(gpa, bytes[0..length]);
}

//
// Returns whether an ASCII byte may stand in an identifier.
//
pub fn is_identifier_byte(byte: u8) bool {
    return std.ascii.isAlphanumeric(byte) or byte == '_' or byte == '$';
}

//
// Returns the number of the Unicode property table of the binary property `name`.
//
pub fn table_of(comptime name: []const u8) u16 {
    @setEvalBranchQuota(100000);
    for (unicode_properties.binary_properties) |entry| {
        if (std.mem.eql(u8, entry.name, name)) {
            return entry.table;
        }
    }
    @compileError("no binary property " ++ name);
}

//
// Orders a code point against a range of code points.
//
pub fn compare_range(code_point: u21, range: unicode_properties.Range) std.math.Order {
    if (code_point < range.low) {
        return .lt;
    }
    if (code_point > range.high) {
        return .gt;
    }
    return .eq;
}

//
// Returns whether a code point is in the Unicode property table numbered `table`.
//
pub fn in_table(table: u16, code_point: u21) bool {
    const ranges = unicode_properties.tables[table];
    const Range = unicode_properties.Range;
    return std.sort.binarySearch(Range, ranges, code_point, compare_range) != null;
}

//
// Returns whether a code point may start an identifier.
//
pub fn is_identifier_start(code_point: u21) bool {
    if (code_point < 0x80) {
        const byte: u8 = @intCast(code_point);
        return is_identifier_byte(byte) and !std.ascii.isDigit(byte);
    }
    return in_table(comptime table_of("ID_Start"), code_point);
}

//
// Returns whether a code point may stand in an identifier after its start.
//
pub fn is_identifier_part(code_point: u21) bool {
    if (code_point < 0x80) {
        return is_identifier_byte(@intCast(code_point));
    }
    if (code_point == 0x200c or code_point == 0x200d) {
        return true;
    }
    return in_table(comptime table_of("ID_Continue"), code_point);
}

test {
    _ = @import("bun-json5-core.test.zig");
}
