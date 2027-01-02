//
// Bun's JSONC parser, ported from src/parsers/json_index.rs, json_stage2.rs and json.rs of Bun
// 1.4.5 with the options Bun.JSONC.parse gives it: comments and trailing commas are allowed, and
// what comes after the first value is not looked at. The first stage lists where each string,
// bracket, comma, colon and scalar starts, as the scalar indexer of json_index.rs does; the second
// reads the values from that list into a tree. Left out is what Bun.JSONC.parse never shows: the
// warnings for duplicate keys, the source positions of values and whether a collection was on one
// line. This file knows nothing of the runtime.
//

const std = @import("std");
const data_tree = @import("bun-data-tree.zig");
const json5 = @import("bun-json5-core.zig");

const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;
const ParseError = data_tree.ParseError;
const Tree = data_tree.Tree;
const assert = std.debug.assert;

//
// An error found in the text: its place, the length of what it marks, and its message, which the
// list of errors owns.
//
pub const Message = struct {
    offset: usize,
    length: usize,
    text: []u8,
};

//
// What stopped the first stage: a comment without its end, or a slash that starts none.
//
pub const IndexFailure = struct {
    offset: usize,
    is_comment: bool,
};

//
// The state of a parse: the text, the starts of its tokens, and the errors found.
//
pub const Parser = struct {
    contents: []const u8,
    starts: ArrayList(u32) = .empty,
    index_failure: ?IndexFailure = null,
    cursor: usize = 0,

    //
    // Where the token being read starts, which an error without a place of its own is reported at.
    //
    token_start: usize = 0,

    //
    // The place of the error reported last: a second error there is not reported.
    //
    previous_error: ?usize = null,
    messages: ArrayList(Message) = .empty,

    //
    // The lowest stack address the parser may reach.
    //
    stack_floor: usize,
};

//
// Parses a JSONC document into `tree` and returns its root. On a syntax error `message` is set to
// Bun's message, which the caller frees. `stack_floor` is the lowest stack address it may reach.
//
pub fn parse(
    gpa: Allocator,
    tree: *Tree,
    contents: []const u8,
    stack_floor: usize,
    message: *[]u8,
) ParseError!u32 {
    assert(contents.len <= std.math.maxInt(i32));
    var parser: Parser = .{ .contents = contents, .stack_floor = stack_floor };
    defer free_parser(gpa, &parser);
    try index_contents(gpa, &parser);
    const result = parse_value(gpa, &parser, tree);
    if (result == error.OutOfMemory or result == error.StackOverflow) {
        return result;
    }
    if (parser.index_failure) |failure| {
        if (!has_message_before(&parser, failure.offset)) {
            message.* = try gpa.dupe(u8, index_failure_message(failure));
            return error.SyntaxError;
        }
    }
    if (parser.messages.items.len > 0) {
        message.* = try gpa.dupe(u8, parser.messages.items[0].text);
        return error.SyntaxError;
    }
    return result;
}

//
// Frees what the parser holds.
//
pub fn free_parser(gpa: Allocator, parser: *Parser) void {
    for (parser.messages.items) |message| {
        gpa.free(message.text);
    }
    parser.messages.deinit(gpa);
    parser.starts.deinit(gpa);
}

//
// Returns whether an error was reported on text that ends at or before `offset`.
//
pub fn has_message_before(parser: *const Parser, offset: usize) bool {
    for (parser.messages.items) |message| {
        if (message.offset + @max(message.length, 1) <= offset) {
            return true;
        }
    }
    return false;
}

//
// Returns Bun's message for what stopped the first stage.
//
pub fn index_failure_message(failure: IndexFailure) []const u8 {
    if (failure.is_comment) {
        return "Expected \"*/\" to terminate multi-line comment";
    }
    return "Unsupported syntax: Operators are not allowed in JSON";
}

//
// The first stage: lists the start of every bracket, comma, colon and run of other characters, and
// both quotes of every string, stepping over comments and white space.
//
pub fn index_contents(gpa: Allocator, parser: *Parser) ParseError!void {
    const contents = parser.contents;
    var index: usize = 0;
    var previous_is_scalar = false;
    var is_escaped = false;
    while (index < contents.len) {
        const byte = contents[index];
        const was_escaped = is_escaped;
        is_escaped = false;
        if ((byte == '"' or byte == '\'') and !was_escaped) {
            previous_is_scalar = false;
            index = try index_string(gpa, parser, index);
        } else if (byte == '/') {
            previous_is_scalar = false;
            index = end_of_comment(contents, index) orelse {
                const is_comment = index + 1 < contents.len and contents[index + 1] == '*';
                parser.index_failure = .{ .offset = index, .is_comment = is_comment };
                return;
            };
        } else if (std.mem.indexOfScalar(u8, "{}[]:,", byte) != null) {
            try parser.starts.append(gpa, @intCast(index));
            previous_is_scalar = false;
            index += 1;
        } else if (is_json_white_space(byte)) {
            previous_is_scalar = false;
            index += 1;
        } else {
            is_escaped = byte == '\\' and !was_escaped;
            if (!previous_is_scalar) {
                try parser.starts.append(gpa, @intCast(index));
            }
            previous_is_scalar = true;
            index += 1;
        }
    }
}

//
// Lists the quotes of the string that starts at `open` and returns where it ends. A string without
// its closing quote has only the first listed.
//
pub fn index_string(gpa: Allocator, parser: *Parser, open: usize) ParseError!usize {
    const contents = parser.contents;
    try parser.starts.append(gpa, @intCast(open));
    var index = open + 1;
    while (index < contents.len) {
        if (contents[index] == contents[open]) {
            try parser.starts.append(gpa, @intCast(index));
            return index + 1;
        }
        if (contents[index] == '\\') {
            index += 1;
        }
        index += 1;
    }
    return contents.len;
}

//
// Returns where the comment that starts at `start` ends, or null when it has no end or the slash
// starts none.
//
pub fn end_of_comment(contents: []const u8, start: usize) ?usize {
    assert(contents[start] == '/');
    if (start + 1 >= contents.len) {
        return null;
    }
    if (contents[start + 1] == '*') {
        const close = std.mem.indexOfPos(u8, contents, start + 2, "*/") orelse {
            return null;
        };
        return close + 2;
    }
    if (contents[start + 1] != '/') {
        return null;
    }
    var index = start + 2;
    while (index < contents.len) {
        const byte = contents[index];
        if (byte == '\n' or byte == '\r' or json5.is_line_separator(contents, index)) {
            return index;
        }
        index += 1;
    }
    return index;
}

//
// Returns whether a byte is the white space JSON allows.
//
pub fn is_json_white_space(byte: u8) bool {
    return byte == ' ' or byte == '\t' or byte == '\n' or byte == '\r';
}

//
// Returns whether a code point is white space Bun allows beyond JSON's: a vertical tab, a form
// feed, a line or paragraph separator, a byte order mark or a Unicode space separator.
//
pub fn is_exotic_white_space(code_point: u21) bool {
    return switch (code_point) {
        0x0b, 0x0c, 0x2028, 0x2029, 0xfeff => true,
        0x20, 0xa0, 0x1680, 0x2000...0x200a, 0x202f, 0x205f, 0x3000 => true,
        else => false,
    };
}

//
// Returns where the token numbered `cursor` starts, or the end of the text past the last token.
//
pub fn start_at(parser: *const Parser, cursor: usize) usize {
    if (cursor < parser.starts.items.len) {
        return parser.starts.items[cursor];
    }
    return parser.contents.len;
}

//
// Returns the text from the token numbered `cursor` to the next one.
//
pub fn run_at(parser: *const Parser, cursor: usize) []const u8 {
    return parser.contents[start_at(parser, cursor)..start_at(parser, cursor + 1)];
}

//
// Reports an error, unless the last one was at the same place.
//
pub fn report(
    gpa: Allocator,
    parser: *Parser,
    offset: usize,
    length: usize,
    comptime format: []const u8,
    arguments: anytype,
) ParseError!void {
    if (parser.previous_error == offset) {
        return;
    }
    const text = try std.fmt.allocPrint(gpa, format, arguments);
    errdefer gpa.free(text);
    try parser.messages.append(gpa, .{ .offset = offset, .length = length, .text = text });
    parser.previous_error = offset;
}

//
// Reports "Syntax Error" at the current token, unless an error was reported before, and returns the
// error.
//
pub fn syntax_error(gpa: Allocator, parser: *Parser) ParseError {
    if (parser.messages.items.len == 0) {
        report(gpa, parser, parser.token_start, 0, "Syntax Error", .{}) catch |err| return err;
    }
    return error.SyntaxError;
}

//
// Reports "Syntax Error" at `offset`, as syntax_error does.
//
pub fn syntax_error_at(gpa: Allocator, parser: *Parser, offset: usize) ParseError {
    parser.token_start = offset;
    return syntax_error(gpa, parser);
}

//
// Reports a string without its end and returns the error.
//
pub fn unterminated_string(gpa: Allocator, parser: *Parser) ParseError {
    report(gpa, parser, parser.token_start, 0, "Unterminated string literal", .{}) catch |err| {
        return err;
    };
    return error.SyntaxError;
}

//
// Returns the text of the token numbered `cursor`, as an error message shows it. It is empty at the
// end of the text.
//
pub fn token_text(parser: *const Parser, cursor: usize) []const u8 {
    const start = start_at(parser, cursor);
    if (start >= parser.contents.len) {
        return "";
    }
    const byte = parser.contents[start];
    if (std.mem.indexOfScalar(u8, "{}[]:,", byte) != null) {
        return parser.contents[start .. start + 1];
    }
    if (byte == '"' or byte == '\'') {
        const close = start_at(parser, cursor + 1);
        if (close < parser.contents.len and parser.contents[close] == byte) {
            return parser.contents[start .. close + 1];
        }
        return parser.contents[start .. start + 1];
    }
    const run = std.mem.trimEnd(u8, run_at(parser, cursor), " \t\n\r\x0c");
    return parser.contents[start .. start + @max(run.len, 1)];
}

//
// Copies `text` with its control characters as \x escapes. Owned by the caller.
//
pub fn escape_control_characters(gpa: Allocator, text: []const u8) ParseError![]u8 {
    var out: ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    for (text) |byte| {
        switch (byte) {
            '\n' => try out.appendSlice(gpa, "\\n"),
            '\r' => try out.appendSlice(gpa, "\\r"),
            '\t' => try out.appendSlice(gpa, "\\t"),
            0...0x08, 0x0b, 0x0c, 0x0e...0x1f, 0x7f => try out.print(gpa, "\\x{x:0>2}", .{byte}),
            else => try out.append(gpa, byte),
        }
    }
    return out.toOwnedSlice(gpa);
}

//
// Reports that the token numbered `cursor` was not expected, and returns the error.
//
pub fn unexpected(gpa: Allocator, parser: *Parser, cursor: usize) ParseError {
    const start = start_at(parser, cursor);
    const raw = token_text(parser, cursor);
    if (raw.len == 0) {
        report(gpa, parser, start, 0, "Unexpected end of file", .{}) catch |err| return err;
        return error.SyntaxError;
    }
    const text = escape_control_characters(gpa, raw) catch |err| return err;
    defer gpa.free(text);
    report(gpa, parser, start, raw.len, "Unexpected {s}", .{text}) catch |err| return err;
    return error.SyntaxError;
}

//
// Reports that `what` was expected where the token numbered `cursor` is, and returns the error.
//
pub fn expected(gpa: Allocator, parser: *Parser, cursor: usize, what: []const u8) ParseError {
    const start = start_at(parser, cursor);
    const raw = token_text(parser, cursor);
    if (raw.len == 0) {
        report(gpa, parser, start, 0, "Expected {s} but found end of file", .{what}) catch |err| {
            return err;
        };
        return error.SyntaxError;
    }
    const text = escape_control_characters(gpa, raw) catch |err| return err;
    defer gpa.free(text);
    const format = "Expected {s} but found \"{s}\"";
    report(gpa, parser, start, raw.len, format, .{ what, text }) catch |err| return err;
    return error.SyntaxError;
}

//
// Returns Bun's message for a character that is punctuation in JavaScript but not in JSON.
//
pub fn punctuation_message(byte: u8) ?[]const u8 {
    return switch (byte) {
        '#' => "Private identifiers are not allowed in JSON",
        ';' => "Semicolons are not allowed in JSON",
        '@' => "Decorators are not allowed in JSON",
        '~' => "~ is not allowed in JSON",
        '%', '&', '|', '^', '+', '=', '<', '>', '!', '`' => "Operators are not allowed in JSON",
        else => null,
    };
}

//
// Reports the character at `offset`, which starts no token, and returns the error.
//
pub fn junk_error(gpa: Allocator, parser: *Parser, offset: usize) ParseError {
    const message = punctuation_message(parser.contents[offset]) orelse {
        return unexpected(gpa, parser, parser.cursor);
    };
    report(gpa, parser, offset + 1, 0, "Unsupported syntax: {s}", .{message}) catch |err| {
        return err;
    };
    return error.SyntaxError;
}

//
// Reports that `what` was expected at the current token, or that the character there is JavaScript
// punctuation, and returns the error.
//
pub fn separator_error(gpa: Allocator, parser: *Parser, offset: usize) ParseError {
    if (punctuation_message(parser.contents[offset]) != null) {
        return junk_error(gpa, parser, offset);
    }
    return expected(gpa, parser, parser.cursor, "\",\"");
}

//
// Returns the first position at or after `start` that is neither white space of any kind nor in a
// comment, or null at the end of the text.
//
pub fn skip_white_space(contents: []const u8, start: usize) ?usize {
    var index = start;
    while (json5.code_point_at(contents, index)) |next| {
        if (next.code_point == '/') {
            index = end_of_comment(contents, index) orelse {
                if (index + 1 < contents.len and contents[index + 1] == '*') {
                    return null;
                }
                return index;
            };
        } else if (is_white_space(next.code_point)) {
            index += next.length;
        } else {
            return index;
        }
    }
    return null;
}

//
// Returns whether a code point is white space of any kind.
//
pub fn is_white_space(code_point: u21) bool {
    if (code_point < 0x80 and is_json_white_space(@intCast(code_point))) {
        return true;
    }
    return is_exotic_white_space(code_point);
}

//
// Returns whether `text` holds only white space and comments.
//
pub fn is_blank(text: []const u8) bool {
    var index: usize = 0;
    while (json5.code_point_at(text, index)) |next| {
        if (next.code_point == '/') {
            index = end_of_comment(text, index) orelse return false;
        } else if (is_white_space(next.code_point)) {
            index += next.length;
        } else {
            return false;
        }
    }
    return true;
}

//
// Steps the cursor over tokens that are only white space JSON does not allow, and returns where the
// next one starts, or null at the end of the text. The place can lie inside a token that starts
// with such white space.
//
pub fn skip_exotic_white_space(parser: *Parser) ?usize {
    const position = skip_white_space(parser.contents, start_at(parser, parser.cursor)) orelse {
        parser.cursor = parser.starts.items.len;
        return null;
    };
    while (start_at(parser, parser.cursor) < position and
        start_at(parser, parser.cursor + 1) <= position)
    {
        parser.cursor += 1;
    }
    return position;
}

//
// Returns whether the byte starts white space that JSON does not allow, or another character beyond
// ASCII.
//
pub fn needs_white_space_check(byte: u8) bool {
    return byte >= 0x80 or byte == 0x0b or byte == 0x0c;
}

//
// Returns the first byte of the current token after any white space, or null at the end of the
// text.
//
pub fn peek(parser: *Parser) ?u8 {
    const start = start_at(parser, parser.cursor);
    if (start >= parser.contents.len) {
        return null;
    }
    const byte = parser.contents[start];
    if (!needs_white_space_check(byte)) {
        return byte;
    }
    const position = skip_exotic_white_space(parser) orelse return null;
    return parser.contents[position];
}

//
// Parses the value at the current token.
//
pub fn parse_value(gpa: Allocator, parser: *Parser, tree: *Tree) ParseError!u32 {
    if (data_tree.stack_is_exhausted(parser.stack_floor)) {
        return error.StackOverflow;
    }
    const start = start_at(parser, parser.cursor);
    parser.token_start = start;
    if (start >= parser.contents.len) {
        return unexpected(gpa, parser, parser.cursor);
    }
    switch (parser.contents[start]) {
        '{' => return parse_object(gpa, parser, tree),
        '[' => return parse_array(gpa, parser, tree),
        '"', '\'' => return parse_string(gpa, parser, tree),
        else => return parse_scalar(gpa, parser, tree),
    }
}

//
// Parses the string at the current token.
//
pub fn parse_string(gpa: Allocator, parser: *Parser, tree: *Tree) ParseError!u32 {
    const open = start_at(parser, parser.cursor);
    const close = start_at(parser, parser.cursor + 1);
    parser.token_start = open;
    if (close >= parser.contents.len or parser.contents[close] != parser.contents[open]) {
        return unterminated_string(gpa, parser);
    }
    parser.cursor += 2;
    const text = try decode_escapes(gpa, parser, parser.contents[open + 1 .. close]);
    errdefer gpa.free(text);
    return data_tree.add_node(gpa, tree, .{ .text = text });
}

//
// Returns the value of `count` hexadecimal digits at the start of `text`.
//
pub fn hex_value(gpa: Allocator, parser: *Parser, text: []const u8, count: usize) ParseError!u21 {
    assert(count <= 4);
    if (text.len < count) {
        return syntax_error(gpa, parser);
    }
    var value: u21 = 0;
    for (text[0..count]) |byte| {
        const digit = std.fmt.charToDigit(byte, 16) catch return syntax_error(gpa, parser);
        value = value * 16 + digit;
    }
    return value;
}

//
// Returns the trailing surrogate that a \u escape at the start of `text` gives, or null.
//
pub fn trail_surrogate(text: []const u8) ?u21 {
    if (text.len < 6 or text[0] != '\\' or text[1] != 'u') {
        return null;
    }
    var value: u21 = 0;
    for (text[2..6]) |byte| {
        const digit = std.fmt.charToDigit(byte, 16) catch return null;
        value = value * 16 + digit;
    }
    if (value < 0xdc00 or value > 0xdfff) {
        return null;
    }
    return value;
}

//
// Resolves the escapes of a string's text. Owned by the caller.
//
pub fn decode_escapes(gpa: Allocator, parser: *Parser, body: []const u8) ParseError![]u8 {
    var out: ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    var index: usize = 0;
    while (index < body.len) {
        const byte = body[index];
        index += 1;
        if (byte == '\n' or byte == '\r') {
            return unterminated_string(gpa, parser);
        }
        if (byte < 0x20) {
            return syntax_error(gpa, parser);
        }
        if (byte != '\\') {
            try out.append(gpa, byte);
            continue;
        }
        if (index >= body.len) {
            break;
        }
        const escape = body[index];
        index += 1;
        switch (escape) {
            'b' => try out.append(gpa, 0x08),
            'f' => try out.append(gpa, 0x0c),
            'n' => try out.append(gpa, '\n'),
            'r' => try out.append(gpa, '\r'),
            't' => try out.append(gpa, '\t'),
            'v' => try out.append(gpa, 0x0b),
            '8', '9', '"', '\\', '/' => try out.append(gpa, escape),
            'x' => {
                const value = try hex_value(gpa, parser, body[index..], 2);
                index += 2;
                try json5.append_code_point(gpa, &out, value);
            },
            'u' => {
                var value = try hex_value(gpa, parser, body[index..], 4);
                index += 4;
                if (value >= 0xd800 and value <= 0xdbff) {
                    if (trail_surrogate(body[index..])) |trail| {
                        value = json5.join_surrogates(value, trail);
                        index += 6;
                    }
                }
                try json5.append_code_point(gpa, &out, value);
            },
            else => return syntax_error(gpa, parser),
        }
    }
    return out.toOwnedSlice(gpa);
}

//
// Parses the keyword or number at the current token, stepping over white space that JSON does not
// allow first.
//
pub fn parse_scalar(gpa: Allocator, parser: *Parser, tree: *Tree) ParseError!u32 {
    const start = start_at(parser, parser.cursor);
    if (!needs_white_space_check(parser.contents[start])) {
        return parse_scalar_at(gpa, parser, tree, start);
    }
    const position = skip_exotic_white_space(parser) orelse {
        parser.token_start = parser.contents.len;
        return unexpected(gpa, parser, parser.cursor);
    };
    if (position == start) {
        return unexpected(gpa, parser, parser.cursor);
    }
    if (position == start_at(parser, parser.cursor)) {
        return parse_value(gpa, parser, tree);
    }
    return parse_scalar_at(gpa, parser, tree, position);
}

//
// The keywords and their values.
//
pub const keywords = [_]struct { text: []const u8, node: data_tree.Node }{
    .{ .text = "true", .node = .{ .boolean = true } },
    .{ .text = "false", .node = .{ .boolean = false } },
    .{ .text = "null", .node = .null },
};

//
// Parses the keyword or number at `start`, which lies in the current token.
//
pub fn parse_scalar_at(
    gpa: Allocator,
    parser: *Parser,
    tree: *Tree,
    start: usize,
) ParseError!u32 {
    const text = parser.contents[start..start_at(parser, parser.cursor + 1)];
    parser.token_start = start;
    for (keywords) |keyword| {
        if (std.mem.startsWith(u8, text, keyword.text) and is_blank(text[keyword.text.len..])) {
            parser.cursor += 1;
            return data_tree.add_node(gpa, tree, keyword.node);
        }
    }
    switch (text[0]) {
        '0'...'9', '.' => return parse_number(gpa, parser, tree, start, false),
        '-' => return parse_negative_number(gpa, parser, tree, start),
        '\\' => return parse_escaped_keyword(gpa, parser, tree, start),
        else => {},
    }
    if (start != start_at(parser, parser.cursor) and json5.is_identifier_byte(text[0])) {
        var length: usize = 1;
        while (length < text.len and json5.is_identifier_byte(text[length])) {
            length += 1;
        }
        try report(gpa, parser, start, length, "Unexpected {s}", .{text[0..length]});
        return error.SyntaxError;
    }
    return junk_error(gpa, parser, start);
}

//
// Parses the number after the minus sign at `minus`, which white space and comments may separate
// from it.
//
pub fn parse_negative_number(
    gpa: Allocator,
    parser: *Parser,
    tree: *Tree,
    minus: usize,
) ParseError!u32 {
    parser.token_start = minus;
    const position = skip_white_space(parser.contents, minus + 1) orelse {
        parser.cursor = parser.starts.items.len;
        return expected(gpa, parser, parser.cursor, "number");
    };
    while (start_at(parser, parser.cursor) < position and
        start_at(parser, parser.cursor + 1) <= position)
    {
        parser.cursor += 1;
    }
    const byte = parser.contents[position];
    if (!std.ascii.isDigit(byte) and byte != '.') {
        return expected(gpa, parser, parser.cursor, "number");
    }
    return parse_number(gpa, parser, tree, position, true);
}

//
// Parses the number at `start`, which must be all there is in the current token.
//
pub fn parse_number(
    gpa: Allocator,
    parser: *Parser,
    tree: *Tree,
    start: usize,
    is_negative: bool,
) ParseError!u32 {
    const text = parser.contents[start..start_at(parser, parser.cursor + 1)];
    parser.token_start = start;
    const number = try parse_number_text(gpa, parser, text);
    if (!is_blank(text[number.length..])) {
        const end = start + number.length;
        const byte = parser.contents[end];
        const is_word = json5.is_identifier_byte(byte) and !std.ascii.isDigit(byte);
        if (is_word or byte == '\\') {
            return syntax_error_at(gpa, parser, end);
        }
        return junk_error(gpa, parser, end);
    }
    parser.cursor += 1;
    var value = number.value;
    if (is_negative) {
        value = -value;
    }
    return data_tree.add_node(gpa, tree, .{ .number = value });
}

//
// A number and how many bytes of the text it takes.
//
pub const Number = struct {
    value: f64,
    length: usize,
};

//
// Moves `index` past decimal digits and the single underscores between them. `underscore` is where
// the last underscore was.
//
pub fn skip_digits(
    gpa: Allocator,
    parser: *Parser,
    text: []const u8,
    index: *usize,
    underscore: *?usize,
) ParseError!void {
    while (index.* < text.len) {
        const byte = text[index.*];
        if (byte == '_') {
            if (follows_underscore(index.*, underscore.*)) {
                return syntax_error(gpa, parser);
            }
            underscore.* = index.*;
        } else if (!std.ascii.isDigit(byte)) {
            return;
        }
        index.* += 1;
    }
}

//
// Returns whether the last underscore is right before `index`.
//
pub fn follows_underscore(index: usize, underscore: ?usize) bool {
    const position = underscore orelse return false;
    return index == position + 1;
}

//
// Reads the unsigned number at the start of `text` as JavaScript writes numbers: with a fraction,
// an exponent, underscores or a radix prefix.
//
pub fn parse_number_text(gpa: Allocator, parser: *Parser, text: []const u8) ParseError!Number {
    const first = text[0];
    if (first == '.' and (text.len < 2 or !std.ascii.isDigit(text[1]))) {
        return syntax_error(gpa, parser);
    }
    if (first == '0' and text.len > 1) {
        switch (text[1]) {
            'b', 'B' => return parse_radix_number(gpa, parser, text, 2, 1, false),
            'o', 'O' => return parse_radix_number(gpa, parser, text, 2, 3, false),
            'x', 'X' => return parse_radix_number(gpa, parser, text, 2, 4, false),
            '0'...'9', '_' => return parse_radix_number(gpa, parser, text, 1, 3, true),
            else => {},
        }
    }
    var index: usize = 1;
    var underscore: ?usize = null;
    try skip_digits(gpa, parser, text, &index, &underscore);
    if (first != '.' and index < text.len and text[index] == '.') {
        if (follows_underscore(index, underscore)) {
            return syntax_error(gpa, parser);
        }
        index += 1;
        if (index < text.len and text[index] == '_') {
            return syntax_error(gpa, parser);
        }
        try skip_digits(gpa, parser, text, &index, &underscore);
    }
    if (index < text.len and (text[index] == 'e' or text[index] == 'E')) {
        if (follows_underscore(index, underscore)) {
            return syntax_error(gpa, parser);
        }
        index += 1;
        if (index < text.len and (text[index] == '+' or text[index] == '-')) {
            index += 1;
        }
        if (index >= text.len or !std.ascii.isDigit(text[index])) {
            return syntax_error(gpa, parser);
        }
        try skip_digits(gpa, parser, text, &index, &underscore);
    }
    if (follows_underscore(index, underscore)) {
        return syntax_error(gpa, parser);
    }
    return .{ .value = try decimal_value(gpa, parser, text[0..index]), .length = index };
}

//
// Returns the value of a decimal number, whose underscores are left out first.
//
pub fn decimal_value(gpa: Allocator, parser: *Parser, text: []const u8) ParseError!f64 {
    var digits: ArrayList(u8) = .empty;
    defer digits.deinit(gpa);
    for (text) |byte| {
        if (byte != '_') {
            try digits.append(gpa, byte);
        }
    }
    return std.fmt.parseFloat(f64, digits.items) catch {
        try report(gpa, parser, parser.token_start, 0, "Invalid number", .{});
        return error.SyntaxError;
    };
}

//
// Reads a number with a radix of two to the power `bits`, after a prefix of `prefix` bytes. A
// `is_legacy` one has only a leading zero as its prefix, and is decimal when it has an 8 or a 9.
// The digits that 64 bits do not hold only give a power of two and decide a tie.
//
pub fn parse_radix_number(
    gpa: Allocator,
    parser: *Parser,
    text: []const u8,
    prefix: usize,
    bits: u3,
    is_legacy: bool,
) ParseError!Number {
    var index = prefix;
    var underscore: ?usize = null;
    var leading: u64 = 0;
    var dropped_bits: i32 = 0;
    var is_inexact = false;
    var is_decimal = false;
    while (index < text.len) {
        const byte = text[index];
        if (byte == '_') {
            if (is_legacy or index == prefix or follows_underscore(index, underscore)) {
                return syntax_error(gpa, parser);
            }
            underscore = index;
            index += 1;
            continue;
        }
        const digit = std.fmt.charToDigit(byte, 16) catch break;
        const is_octal_decimal = is_legacy and digit < 10;
        if (digit >= @as(u32, 1) << bits and !is_octal_decimal) {
            return syntax_error(gpa, parser);
        }
        if (digit >= 8 and is_legacy) {
            is_decimal = true;
        }
        if (leading >> @intCast(64 - @as(u32, bits)) == 0) {
            leading = (leading << bits) | digit;
        } else {
            dropped_bits +|= bits;
            is_inexact = is_inexact or digit != 0;
        }
        index += 1;
    }
    if (index == prefix or follows_underscore(index, underscore)) {
        return syntax_error(gpa, parser);
    }
    if (is_decimal) {
        return .{ .value = try decimal_value(gpa, parser, text[0..index]), .length = index };
    }
    const mantissa: f64 = @floatFromInt(leading | @intFromBool(is_inexact));
    return .{ .value = std.math.ldexp(mantissa, dropped_bits), .length = index };
}

//
// Parses a keyword written with \u escapes, which starts at `start`.
//
pub fn parse_escaped_keyword(
    gpa: Allocator,
    parser: *Parser,
    tree: *Tree,
    start: usize,
) ParseError!u32 {
    const run = parser.contents[start..start_at(parser, parser.cursor + 1)];
    parser.token_start = start;
    var index: usize = 0;
    while (index < run.len) {
        if (run[index] == '\\') {
            if (index + 1 >= run.len or run[index + 1] != 'u') {
                return syntax_error(gpa, parser);
            }
            _ = try hex_value(gpa, parser, run[index + 2 ..], 4);
            index += 6;
        } else if (json5.is_identifier_byte(run[index])) {
            index += 1;
        } else {
            break;
        }
    }
    if (!is_blank(run[index..])) {
        return junk_error(gpa, parser, start + index);
    }
    const word = try decode_escapes(gpa, parser, run[0..index]);
    defer gpa.free(word);
    for (keywords) |keyword| {
        if (std.mem.eql(u8, word, keyword.text)) {
            parser.cursor += 1;
            return data_tree.add_node(gpa, tree, keyword.node);
        }
    }
    return unexpected(gpa, parser, parser.cursor);
}

//
// Parses an array, from its opening bracket.
//
pub fn parse_array(gpa: Allocator, parser: *Parser, tree: *Tree) ParseError!u32 {
    const array = try data_tree.add_node(gpa, tree, .{ .array = .empty });
    parser.cursor += 1;
    while (try next_entry(gpa, parser, ']', "\"]\"", tree.nodes.items[array].array.items.len)) {
        const item = try parse_value(gpa, parser, tree);
        try data_tree.add_item(gpa, tree, array, item);
    }
    return array;
}

//
// Steps over the comma before the next entry of a collection that has `count` entries so far, and
// returns whether there is one. The closing bracket `close`, also after a trailing comma, ends it.
//
pub fn next_entry(
    gpa: Allocator,
    parser: *Parser,
    close: u8,
    close_name: []const u8,
    count: usize,
) ParseError!bool {
    const byte = peek(parser) orelse {
        parser.token_start = parser.contents.len;
        return expected(gpa, parser, parser.cursor, close_name);
    };
    if (byte == close) {
        parser.cursor += 1;
        return false;
    }
    if (count == 0) {
        return true;
    }
    if (byte != ',') {
        return separator_error(gpa, parser, start_at(parser, parser.cursor));
    }
    parser.cursor += 1;
    if (peek(parser) == close) {
        parser.cursor += 1;
        return false;
    }
    return true;
}

//
// Parses an object, from its opening brace.
//
pub fn parse_object(gpa: Allocator, parser: *Parser, tree: *Tree) ParseError!u32 {
    const object = try data_tree.add_node(gpa, tree, .{ .object = .empty });
    parser.cursor += 1;
    while (try next_entry(gpa, parser, '}', "\"}\"", tree.nodes.items[object].object.items.len)) {
        const byte = peek(parser) orelse 0;
        parser.token_start = start_at(parser, parser.cursor);
        if (byte != '"' and byte != '\'') {
            return expected(gpa, parser, parser.cursor, "string");
        }
        const key = try parse_string(gpa, parser, tree);
        if (peek(parser) != ':') {
            return expected(gpa, parser, parser.cursor, "\":\"");
        }
        parser.cursor += 1;
        const value = try parse_value(gpa, parser, tree);
        try data_tree.add_property(gpa, tree, object, key, value);
    }
    return object;
}

test {
    _ = @import("bun-jsonc-core.test.zig");
}
