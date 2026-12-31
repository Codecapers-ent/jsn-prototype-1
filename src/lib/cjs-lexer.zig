//
// Finds the names a CommonJS module exports, and the modules whose names it exports again, the way
// node does before an ES module imports them by name. It is a port of merve, the library behind
// node v26.15.0's internalBinding('cjs_lexer') (deps/merve/merve.cpp), function by function: a
// scan of the module's text that knows strings, comments, regular expressions, templates and
// brackets, and looks for the forms that write to `exports`. commonjs.zig runs it on the source of
// each CommonJS module. See docs/module-formats.md.
//
// The differences from merve: a position is an index into the source, where merve has pointers, so
// a byte past either end reads as 0; the source is read a part at a time (Text), where merve holds
// all of it, so a bracket's entry keeps what is asked of the token before it, not its position; the
// bracket stack grows, where merve has room for 2,048; and an error only ends the scan, since node
// uses none of its details.
//

const std = @import("std");
const diagnostic_module = @import("diagnostic.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const SourceRange = diagnostic_module.SourceRange;

//
// How deep templates may nest (STACK_DEPTH).
//
pub const stack_depth = 2048;

//
// How many modules whose names may be exported again with a loop are remembered (MAX_STAR_EXPORTS).
//
pub const max_star_exports = 256;

//
// The template depth outside every template.
//
pub const no_template = std.math.maxInt(usize);

//
// What the scan found.
//
pub const Exports = struct {
    //
    // The exported names, in the order found, each once. Owned.
    //
    names: std.ArrayList([]u8) = .empty,

    //
    // The specifiers of the modules whose names are exported too, in the order found. Owned.
    //
    reexports: std.ArrayList([]u8) = .empty,
};

//
// Frees everything `exports` owns.
//
pub fn free_exports(gpa: Allocator, exports: *Exports) void {
    __clear(gpa, &exports.names);
    __clear(gpa, &exports.reexports);
    exports.names.deinit(gpa);
    exports.reexports.deinit(gpa);
    exports.* = undefined;
}

//
// Frees the strings of `list` and empties it.
//
pub fn __clear(gpa: Allocator, list: *std.ArrayList([]u8)) void {
    for (list.items) |text| {
        gpa.free(text);
    }
    list.clearRetainingCapacity();
}

//
// Where a module's source is read from: `open` starts it from its beginning and returns null when it
// cannot, and `close` ends what `open` started.
//
pub const Opener = struct {
    context: *anyopaque,
    open: *const fn (context: *anyopaque) Allocator.Error!?*std.Io.Reader,
    close: *const fn (context: *anyopaque, reader: *std.Io.Reader) void,
};

//
// The most of a source a Text holds at a time.
//
pub const text_size_limit = 256 * 1024;

//
// How many bytes that end a token are asked for: the longest keyword, `instanceof`, and the byte
// before it.
//
pub const token_size = 11;

//
// A module's source, of which it holds one part, since a module can be larger than what the compiler
// may hold. The part moves on with the scan, and keeps what was read last for the few bytes the scan
// looks back over, and those of the last token, which any number of spaces can follow. A look back
// past that, which takes a form that goes on for longer than the part, reads the source again from
// its start.
//
pub const Text = struct {
    gpa: Allocator,

    //
    // Where the rest of the source is read from, or null when `part` is all of it.
    //
    opener: ?Opener = null,
    reader: ?*std.Io.Reader = null,

    //
    // The part held, in `buffer` when there is an opener, and the position it starts at.
    //
    part: []const u8 = "",
    start: isize = 0,
    buffer: []u8 = &.{},

    //
    // The ranges of the source that read as spaces, in order, none inside another, and the index of
    // the first that ends past what was read.
    //
    blanks: []const SourceRange = &.{},
    next_blank: usize = 0,

    //
    // Whether the part ends where the source does, and why it could not be read.
    //
    is_last: bool = true,
    failure: ?error{ OutOfMemory, ReadFailed } = null,

    //
    // Where the last token the scan passed ends (lastTokenPos), and its last bytes, from
    // `token_start`, once the part has moved past them.
    //
    last_token_pos: isize = -1,
    token_bytes: [token_size]u8 = @splat(0),
    token_start: isize = 0,
    token_length: usize = 0,

    //
    // Returns the byte at `position`, or 0 past either end of the source.
    //
    pub fn at(self: *Text, position: isize) u8 {
        const offset: usize = @bitCast(position -% self.start);
        if (offset < self.part.len) {
            return self.part[offset];
        }
        const token_offset: usize = @bitCast(position -% self.token_start);
        if (token_offset < self.token_length) {
            return self.token_bytes[token_offset];
        }
        return if (self.has(position)) self.part[@intCast(position - self.start)] else 0;
    }

    //
    // Returns whether the source has a byte at `position`, reading on to it. A source that cannot be
    // read ends there, with the reason in `failure`.
    //
    pub fn has(self: *Text, position: isize) bool {
        if (position < 0 or position >= past_end or self.failure != null) {
            return false;
        }
        if (position < self.start) {
            self.__restart();
        }
        while (position - self.start >= self.part.len) {
            if (self.is_last or self.failure != null) {
                return false;
            }
            self.__read_on() catch |failure| {
                self.failure = failure;
            };
        }
        return true;
    }

    //
    // Opens the source from its start.
    //
    pub fn __restart(self: *Text) void {
        self.close();
        self.part = "";
        self.start = 0;
        self.next_blank = 0;
        self.is_last = false;
        const opener = self.opener.?;
        self.reader = opener.open(opener.context) catch |failure| {
            self.failure = failure;
            return;
        };
        if (self.reader == null) {
            self.failure = error.ReadFailed;
        }
    }

    //
    // Reads the next bytes of the source after the part, letting the first half of a full part go.
    //
    pub fn __read_on(self: *Text) error{ OutOfMemory, ReadFailed }!void {
        var length = self.part.len;
        if (length == self.buffer.len) {
            if (length < text_size_limit) {
                const size = if (length == 0) 16 * 1024 else 2 * length;
                self.buffer = try self.gpa.realloc(self.buffer, size);
            } else {
                const half = length / 2;
                self.__keep_token(half);
                @memcpy(self.buffer[0 .. length - half], self.buffer[half..length]);
                self.start += @intCast(half);
                length -= half;
            }
        }
        const read = self.reader.?.readSliceShort(self.buffer[length..]) catch return error.ReadFailed;
        const read_start: usize = @as(usize, @intCast(self.start)) + length;
        self.__blank(self.buffer[length..][0..read], read_start);
        self.is_last = read < self.buffer.len - length;
        self.part = self.buffer[0 .. length + read];
    }

    //
    // Keeps the last bytes of the last token when they are among the first `leaving` bytes of the
    // part, which it lets go.
    //
    pub fn __keep_token(self: *Text, leaving: usize) void {
        const end = self.last_token_pos + 1 - self.start;
        const first = @max(end - token_size, 0);
        if (first >= leaving or end <= 0 or end > self.part.len) {
            return;
        }
        const bytes = self.part[@intCast(first)..@intCast(end)];
        @memcpy(self.token_bytes[0..bytes.len], bytes);
        self.token_start = self.start + first;
        self.token_length = bytes.len;
    }

    //
    // Writes spaces over what `blanks` covers of `bytes`, which are at `position` in the source.
    //
    pub fn __blank(self: *Text, bytes: []u8, position: usize) void {
        while (self.next_blank < self.blanks.len) {
            const range = self.blanks[self.next_blank];
            if (range.start >= position + bytes.len) {
                return;
            }
            const first = @max(range.start, position) - position;
            const last = @min(range.end, position + bytes.len);
            if (last > position + first) {
                @memset(bytes[first .. last - position], ' ');
            }
            if (range.end > position + bytes.len) {
                return;
            }
            self.next_blank += 1;
        }
    }

    //
    // Closes the source, if it is open.
    //
    pub fn close(self: *Text) void {
        if (self.reader) |reader| {
            self.opener.?.close(self.opener.?.context, reader);
            self.reader = null;
        }
    }
};

//
// A position past the end of every source, where the scan goes after an error.
//
pub const past_end: isize = std.math.maxInt(isize) - 1024;

//
// Scans `source` and returns what it exports, which is nothing when the scan ends in an error, as
// node's binding gives it (parse_commonjs). The caller frees the result with free_exports.
//
pub fn parse(gpa: Allocator, source: []const u8) Allocator.Error!Exports {
    var text: Text = .{ .gpa = gpa, .part = source };
    return __parse_text(&text);
}

//
// Scans the source `opener` gives, with spaces for what `blanks` covers, whose ranges are in order,
// none inside another, and returns what it exports, as parse does, or null when it cannot be read.
//
pub fn parse_stream(gpa: Allocator, opener: Opener, blanks: []const SourceRange) Allocator.Error!?Exports {
    var text: Text = .{ .gpa = gpa, .opener = opener, .blanks = blanks };
    defer gpa.free(text.buffer);
    defer text.close();
    text.__restart();
    var exports = try __parse_text(&text);
    const failure = text.failure orelse return exports;
    free_exports(gpa, &exports);
    return switch (failure) {
        error.OutOfMemory => error.OutOfMemory,
        error.ReadFailed => null,
    };
}

//
// Scans `text` and returns what it exports.
//
pub fn __parse_text(text: *Text) Allocator.Error!Exports {
    const gpa = text.gpa;
    var names: std.heap.ArenaAllocator = .init(gpa);
    defer names.deinit();
    var lexer: Lexer = .{
        .gpa = gpa,
        .names = names.allocator(),
        .text = text,
    };
    defer lexer.open_tokens.deinit(gpa);
    defer lexer.templates.deinit(gpa);
    errdefer free_exports(gpa, &lexer.exports);
    if (!try lexer.parse()) {
        __clear(gpa, &lexer.exports.names);
        __clear(gpa, &lexer.exports.reexports);
    }
    return lexer.exports;
}

//
// Returns the value of a hexadecimal digit, or null (hexDigit).
//
pub fn hex_digit(byte: u8) ?u32 {
    return switch (byte) {
        '0'...'9' => byte - '0',
        'a'...'f' => byte - 'a' + 10,
        'A'...'F' => byte - 'A' + 10,
        else => null,
    };
}

//
// Appends `code_point` to `out` as UTF-8 (encodeUtf8).
//
pub fn encode_utf8(gpa: Allocator, out: *std.ArrayList(u8), code_point: u32) Allocator.Error!void {
    var buffer: [4]u8 = undefined;
    const length = std.unicode.utf8Encode(@intCast(code_point), &buffer) catch return;
    try out.appendSlice(gpa, buffer[0..length]);
}

//
// A code point a `\u` escape stands for, with the index of the escape's last byte.
//
pub const Escaped = struct {
    code_point: u32,
    last: usize,
};

//
// Returns the text the JavaScript string literal text `text` stands for, or null for an escape
// that is not valid, such as a lone surrogate (unescapeJsString). The caller owns the result.
//
pub fn unescape_js_string(gpa: Allocator, text: []const u8) Allocator.Error!?[]u8 {
    var result: std.ArrayList(u8) = .empty;
    defer result.deinit(gpa);
    var index: usize = 0;
    while (index < text.len) : (index += 1) {
        if (text[index] != '\\') {
            try result.append(gpa, text[index]);
            continue;
        }
        index += 1;
        if (index >= text.len) {
            return null;
        }
        switch (text[index]) {
            'n' => try result.append(gpa, '\n'),
            'r' => try result.append(gpa, '\r'),
            't' => try result.append(gpa, '\t'),
            'b' => try result.append(gpa, 0x08),
            'f' => try result.append(gpa, 0x0C),
            'v' => try result.append(gpa, 0x0B),
            '0' => try result.append(gpa, 0),
            'x' => {
                if (index + 2 >= text.len) {
                    return null;
                }
                const high = hex_digit(text[index + 1]) orelse return null;
                const low = hex_digit(text[index + 2]) orelse return null;
                try result.append(gpa, @intCast(high << 4 | low));
                index += 2;
            },
            'u' => {
                if (index + 1 >= text.len) {
                    return null;
                }
                const escaped = __unicode_escape(text, index) orelse return null;
                try encode_utf8(gpa, &result, escaped.code_point);
                index = escaped.last;
            },
            else => |byte| try result.append(gpa, byte),
        }
    }
    return try result.toOwnedSlice(gpa);
}

//
// Reads the `\u` escape whose `u` is at `index` of `text`, and the escape after it when the two
// are a surrogate pair. Returns null for one that is not valid.
//
pub fn __unicode_escape(text: []const u8, index: usize) ?Escaped {
    const first = __one_unicode_escape(text, index) orelse return null;
    if (first.code_point >= 0xDC00 and first.code_point <= 0xDFFF) {
        return null;
    }
    if (first.code_point < 0xD800 or first.code_point > 0xDBFF) {
        return first;
    }
    // A high surrogate needs a low one after it, written the same way.
    const has_brace = text[index + 1] == '{';
    if (first.last + 3 >= text.len or text[first.last + 1] != '\\' or text[first.last + 2] != 'u' or
        (text[first.last + 3] == '{') != has_brace)
    {
        return null;
    }
    const second = __one_unicode_escape(text, first.last + 2) orelse return null;
    if (second.code_point < 0xDC00 or second.code_point > 0xDFFF) {
        return null;
    }
    return .{
        .code_point = 0x10000 + ((first.code_point - 0xD800) << 10) + (second.code_point - 0xDC00),
        .last = second.last,
    };
}

//
// Reads the one `\u` escape whose `u` is at `index` of `text`: four hexadecimal digits, or any
// number of them in braces.
//
pub fn __one_unicode_escape(text: []const u8, index: usize) ?Escaped {
    var digits: []const u8 = undefined;
    var last: usize = undefined;
    if (text[index + 1] == '{') {
        last = std.mem.indexOfScalarPos(u8, text, index + 2, '}') orelse return null;
        digits = text[index + 2 .. last];
        if (digits.len == 0) {
            return null;
        }
    } else {
        if (index + 4 >= text.len) {
            return null;
        }
        last = index + 4;
        digits = text[index + 1 .. index + 5];
    }
    var code_point: u32 = 0;
    for (digits) |digit| {
        code_point = code_point << 4 | (hex_digit(digit) orelse return null);
        if (code_point > 0x10FFFF) {
            return null;
        }
    }
    return .{
        .code_point = code_point,
        .last = last,
    };
}

//
// Returns whether `byte` ends a line (isBr).
//
pub fn is_br(byte: u8) bool {
    return byte == '\r' or byte == '\n';
}

//
// Returns whether `byte` is a space or ends a line (isBrOrWs).
//
pub fn is_br_or_ws(byte: u8) bool {
    return (byte > 8 and byte < 14) or byte == ' ';
}

//
// Returns whether `byte` is a punctuator (isPunctuator).
//
pub fn is_punctuator(byte: u8) bool {
    return switch (byte) {
        '!', '%', '&', '[', ']', '^' => true,
        40...47, 58...63, 123...126 => true,
        else => false,
    };
}

//
// Returns whether `byte` is a punctuator that an expression can follow (isExpressionPunctuator).
//
pub fn is_expression_punctuator(byte: u8) bool {
    return is_punctuator(byte) and byte != ')' and byte != ']' and byte != '}' and byte != '/';
}

//
// Returns whether `byte` is a space, ends a line or is a punctuator other than a dot
// (isBrOrWsOrPunctuatorNotDot).
//
pub fn is_br_or_ws_or_punctuator_not_dot(byte: u8) bool {
    return is_br_or_ws(byte) or (is_punctuator(byte) and byte != '.');
}

//
// Returns whether `byte` can start an identifier (isIdentifierStart).
//
pub fn is_identifier_start(byte: u8) bool {
    return std.ascii.isAlphabetic(byte) or byte == '_' or byte == '$' or byte >= 0x80;
}

//
// Returns whether `byte` can be in an identifier (isIdentifierChar).
//
pub fn is_identifier_char(byte: u8) bool {
    return is_identifier_start(byte) or std.ascii.isDigit(byte);
}

//
// What a `require("...")` call that try_parse_require reads is for (RequireType).
//
pub const RequireType = enum {
    import,
    export_assign,
    export_star,
};

//
// A module a variable was given with `require`, which a loop may export the names of
// (StarExportBinding).
//
pub const StarExportBinding = struct {
    specifier: []const u8 = "",
    id: []const u8 = "",
};

//
// An open bracket: what the token before it is (openTokenPosStack_) and whether it is the `{` of a
// class body (openClassPosStack). What the entry above the top holds still counts, for the bracket
// that closed last.
//
pub const OpenToken = struct {
    //
    // Whether the token is a keyword that a parenthesis and then a statement follow.
    //
    is_paren_keyword: bool = false,

    //
    // Whether a block follows the token, not an object, as at the start of the source.
    //
    is_terminator: bool = false,
    is_class: bool = false,
};

//
// The state of a scan (CJSLexer).
//
pub const Lexer = struct {
    gpa: Allocator,
    text: *Text,

    //
    // Holds each part of the source that slice gives, since `text` moves on.
    //
    names: Allocator,
    pos: isize = -1,
    open_token_depth: usize = 0,
    template_depth: usize = no_template,
    last_slash_was_division: bool = false,
    next_brace_is_class: bool = false,
    has_error: bool = false,
    templates: std.ArrayList(usize) = .empty,
    open_tokens: std.ArrayList(OpenToken) = .empty,
    star_exports: [max_star_exports]StarExportBinding = @splat(.{}),
    star_export_count: usize = 0,
    exports: Exports = .{},

    //
    // Returns the byte at `position`, or 0 past either end of the source.
    //
    pub fn at(self: *const Lexer, position: isize) u8 {
        return self.text.at(position);
    }

    //
    // Returns whether `position` is before the end of the source.
    //
    pub fn is_inside(self: *const Lexer, position: isize) bool {
        const offset: usize = @bitCast(position -% self.text.start);
        return offset < self.text.part.len or position < 0 or self.text.has(position);
    }

    //
    // Returns the source from `start` to `stop`.
    //
    pub fn slice(self: *const Lexer, start: isize, stop: isize) Allocator.Error![]const u8 {
        var part: std.ArrayList(u8) = .empty;
        var position = start;
        while (position < stop and self.is_inside(position)) : (position += 1) {
            try part.append(self.names, self.at(position));
        }
        return part.items;
    }

    //
    // Returns whether the source has `expected` at `position` (matchesAt).
    //
    pub fn matches_at(self: *const Lexer, position: isize, expected: []const u8) bool {
        if (position < 0) {
            return false;
        }
        for (expected, 0..) |byte, offset| {
            if (self.at(position + @as(isize, @intCast(offset))) != byte) {
                return false;
            }
        }
        return true;
    }

    //
    // Returns whether a keyword can start at `position` (keywordStart).
    //
    pub fn keyword_start(self: *const Lexer, position: isize) bool {
        return position == 0 or (position > 0 and is_br_or_ws_or_punctuator_not_dot(self.at(position - 1)));
    }

    //
    // Returns whether `keyword` ends at `position` and starts as a keyword does
    // (readPrecedingKeyword).
    //
    pub fn read_preceding_keyword(self: *const Lexer, position: isize, keyword: []const u8) bool {
        const start = position - @as(isize, @intCast(keyword.len)) + 1;
        return start >= 0 and self.matches_at(start, keyword) and
            (start == 0 or is_br_or_ws_or_punctuator_not_dot(self.at(start - 1)));
    }

    //
    // Returns whether a keyword that an expression follows ends at `position`
    // (isExpressionKeyword).
    //
    pub fn is_expression_keyword(self: *const Lexer, position: isize) bool {
        const keywords = switch (self.at(position)) {
            'd' => &[_][]const u8{ "void", "yield" },
            'e' => &[_][]const u8{ "else", "case", "delete" },
            'f' => &[_][]const u8{ "instanceof", "typeof" },
            'n' => &[_][]const u8{ "in", "return" },
            'o' => &[_][]const u8{"do"},
            'r' => &[_][]const u8{"debugger"},
            't' => &[_][]const u8{"await"},
            'w' => &[_][]const u8{ "new", "throw" },
            else => return false,
        };
        for (keywords) |keyword| {
            if (self.read_preceding_keyword(position, keyword)) {
                return true;
            }
        }
        return false;
    }

    //
    // Returns whether a keyword that a parenthesis and then a statement follow ends at `position`
    // (isParenKeyword).
    //
    pub fn is_paren_keyword(self: *const Lexer, position: isize) bool {
        return self.read_preceding_keyword(position, "while") or
            self.read_preceding_keyword(position, "for") or
            self.read_preceding_keyword(position, "if");
    }

    //
    // Returns whether the token that ends at `position` comes before a block, not an object
    // (isExpressionTerminator).
    //
    pub fn is_expression_terminator(self: *const Lexer, position: isize) bool {
        return switch (self.at(position)) {
            '>' => self.at(position - 1) == '=',
            ';', ')' => true,
            'h' => self.read_preceding_keyword(position, "catch"),
            'y' => self.read_preceding_keyword(position, "finally"),
            'e' => self.read_preceding_keyword(position, "else"),
            else => false,
        };
    }

    //
    // Ends the scan with an error (syntaxError).
    //
    pub fn syntax_error(self: *Lexer) void {
        self.has_error = true;
        self.pos = past_end;
    }

    //
    // Moves past spaces and comments and returns the byte there, or 0 at the end of the source
    // (commentWhitespace).
    //
    pub fn comment_whitespace(self: *Lexer) u8 {
        while (true) {
            if (!self.is_inside(self.pos)) {
                return 0;
            }
            const byte = self.at(self.pos);
            if (byte == '/') {
                switch (self.at(self.pos + 1)) {
                    '/' => self.line_comment(),
                    '*' => self.block_comment(),
                    else => return byte,
                }
            } else if (!is_br_or_ws(byte)) {
                return byte;
            }
            self.pos += 1;
        }
    }

    //
    // Moves on `count` bytes, then past spaces and comments, and returns the byte there.
    //
    pub fn skip(self: *Lexer, count: usize) u8 {
        self.pos += @intCast(count);
        return self.comment_whitespace();
    }

    //
    // Moves past `text` when it is at the position, then past spaces and comments, and returns the
    // byte there. Returns null, where it is, when `text` is not there.
    //
    pub fn take(self: *Lexer, text: []const u8) ?u8 {
        if (!self.matches_at(self.pos, text)) {
            return null;
        }
        return self.skip(text.len);
    }

    //
    // Moves to the end of the line of a `//` comment (lineComment).
    //
    pub fn line_comment(self: *Lexer) void {
        while (self.is_inside(self.pos)) {
            self.pos += 1;
            if (is_br(self.at(self.pos))) {
                return;
            }
        }
        self.pos += 1;
    }

    //
    // Moves to the last byte of a `/*` comment (blockComment).
    //
    pub fn block_comment(self: *Lexer) void {
        self.pos += 1;
        while (self.is_inside(self.pos)) {
            self.pos += 1;
            if (self.at(self.pos) == '*' and self.at(self.pos + 1) == '/') {
                self.pos += 1;
                return;
            }
        }
        self.pos += 1;
    }

    //
    // Moves to the quote that ends the string literal that starts at the position
    // (stringLiteral).
    //
    pub fn string_literal(self: *Lexer, quote: u8) void {
        while (self.is_inside(self.pos)) {
            self.pos += 1;
            const byte = self.at(self.pos);
            if (byte == quote) {
                return;
            }
            if (byte == '\\') {
                if (!self.is_inside(self.pos + 1)) {
                    break;
                }
                self.pos += 1;
                if (self.at(self.pos) == '\r' and self.at(self.pos + 1) == '\n') {
                    self.pos += 1;
                }
            } else if (is_br(byte)) {
                break;
            }
        }
        self.syntax_error();
    }

    //
    // Moves to the `/` that ends the regular expression that starts at the position
    // (regularExpression).
    //
    pub fn regular_expression(self: *Lexer) void {
        while (self.is_inside(self.pos)) {
            self.pos += 1;
            switch (self.at(self.pos)) {
                '/' => return,
                '[' => self.regex_character_class(),
                '\\' => self.pos += @intFromBool(self.is_inside(self.pos + 1)),
                '\n', '\r' => break,
                else => {},
            }
        }
        self.syntax_error();
    }

    //
    // Moves to the `]` that ends the character class that starts at the position
    // (regexCharacterClass).
    //
    pub fn regex_character_class(self: *Lexer) void {
        while (self.is_inside(self.pos)) {
            self.pos += 1;
            switch (self.at(self.pos)) {
                ']' => return,
                '\\' => self.pos += @intFromBool(self.is_inside(self.pos + 1)),
                '\n', '\r' => break,
                else => {},
            }
        }
        self.syntax_error();
    }

    //
    // Moves to the backtick that ends the template, or to the `{` of its next substitution
    // (templateString).
    //
    pub fn template_string(self: *Lexer) Allocator.Error!void {
        while (self.is_inside(self.pos)) {
            self.pos += 1;
            const byte = self.at(self.pos);
            if (byte == '$' and self.at(self.pos + 1) == '{') {
                self.pos += 1;
                if (self.templates.items.len >= stack_depth) {
                    self.syntax_error();
                    return;
                }
                try self.templates.append(self.gpa, self.template_depth);
                self.open_token_depth += 1;
                self.template_depth = self.open_token_depth;
                return;
            }
            if (byte == '`') {
                return;
            }
            if (byte == '\\' and self.is_inside(self.pos + 1)) {
                self.pos += 1;
            }
        }
        self.syntax_error();
    }

    //
    // Moves past the identifier at the position, which `start` starts, and returns whether there is
    // one (identifier).
    //
    pub fn identifier(self: *Lexer, start: u8) bool {
        if (!is_identifier_start(start)) {
            return false;
        }
        self.pos += 1;
        while (self.is_inside(self.pos) and is_identifier_char(self.at(self.pos))) {
            self.pos += 1;
        }
        return true;
    }

    //
    // Returns the text the identifier or string literal `written` stands for, or null when an escape
    // in it is not valid. The caller owns the result.
    //
    pub fn __written_text(self: *Lexer, written: []const u8) Allocator.Error!?[]u8 {
        var text = written;
        if (text.len >= 2 and (text[0] == '\'' or text[0] == '"')) {
            text = text[1 .. text.len - 1];
        }
        return unescape_js_string(self.gpa, text);
    }

    //
    // Adds the exported name `written` unless it is there (addExport).
    //
    pub fn add_export(self: *Lexer, written: []const u8) Allocator.Error!void {
        const name = try self.__written_text(written) orelse return;
        errdefer self.gpa.free(name);
        for (self.exports.names.items) |existing| {
            if (std.mem.eql(u8, existing, name)) {
                self.gpa.free(name);
                return;
            }
        }
        try self.exports.names.append(self.gpa, name);
    }

    //
    // Adds the module whose names are exported too (addReexport).
    //
    pub fn add_reexport(self: *Lexer, written: []const u8) Allocator.Error!void {
        const name = try self.__written_text(written) orelse return;
        errdefer self.gpa.free(name);
        try self.exports.reexports.append(self.gpa, name);
    }

    //
    // Moves past `exports` or `module.exports` when it is at the position, where `first` is, and
    // returns whether it is (readExportsOrModuleDotExports).
    //
    pub fn read_exports_or_module_dot_exports(self: *Lexer, first: u8) bool {
        const revert_pos = self.pos;
        var byte = first;
        if (byte == 'm' and self.matches_at(self.pos, "module")) {
            byte = self.skip(6);
            if (byte != '.') {
                self.pos = revert_pos;
                return false;
            }
            byte = self.skip(1);
        }
        if (byte == 'e' and self.matches_at(self.pos, "exports")) {
            self.pos += 7;
            return true;
        }
        self.pos = revert_pos;
        return false;
    }

    //
    // Moves past `require("...")` when it is at the position, keeps its specifier for what
    // `require_type` says, and returns whether it is there (tryParseRequire).
    //
    pub fn try_parse_require(self: *Lexer, require_type: RequireType) Allocator.Error!bool {
        const revert_pos = self.pos;
        if (!self.matches_at(self.pos + 1, "equire")) {
            return false;
        }
        if (self.skip(7) == '(') {
            const quote = self.skip(1);
            const start = self.pos;
            if (quote == '\'' or quote == '"') {
                self.string_literal(quote);
                self.pos += 1;
                const stop = self.pos;
                if (self.comment_whitespace() == ')') {
                    const written = try self.slice(start, stop);
                    if (require_type != .import) {
                        try self.add_reexport(written);
                    } else if (self.star_export_count < max_star_exports - 1) {
                        self.star_exports[self.star_export_count].specifier = written;
                    }
                    return true;
                }
            }
        }
        self.pos = revert_pos;
        return false;
    }

    //
    // Moves past the value of a property of an object literal when it is a `require` call or starts
    // with an identifier, and returns whether it is (tryParsePropertyValue).
    //
    pub fn try_parse_property_value(self: *Lexer, byte: *u8) Allocator.Error!bool {
        if ((byte.* == 'r' and try self.try_parse_require(.export_assign)) or self.identifier(byte.*)) {
            byte.* = self.at(self.pos);
            return true;
        }
        return false;
    }

    //
    // Reads the names of the object literal assigned to `module.exports`, whose `{` is at the
    // position (tryParseLiteralExports).
    //
    pub fn try_parse_literal_exports(self: *Lexer) Allocator.Error!void {
        const revert_pos = self.pos - 1;
        while (self.is_inside(self.pos)) {
            self.pos += 1;
            var byte = self.comment_whitespace();
            const start = self.pos;
            if (self.identifier(byte)) {
                const stop = self.pos;
                byte = self.comment_whitespace();
                // A getter ends the names.
                if (byte != ':' and stop - start == 3 and self.matches_at(start, "get") and self.identifier(byte)) {
                    byte = self.comment_whitespace();
                    if (byte == '(') {
                        self.pos = revert_pos;
                        return;
                    }
                }
                if (byte == ':') {
                    byte = self.skip(1);
                    if (!try self.try_parse_property_value(&byte)) {
                        self.pos = revert_pos;
                        return;
                    }
                }
                try self.add_export(try self.slice(start, stop));
            } else if (byte == '\'' or byte == '"') {
                self.string_literal(byte);
                self.pos += 1;
                const stop = self.pos;
                byte = self.comment_whitespace();
                if (byte == ':') {
                    byte = self.skip(1);
                    if (!try self.try_parse_property_value(&byte)) {
                        self.pos = revert_pos;
                        return;
                    }
                    try self.add_export(try self.slice(start, stop));
                }
            } else if (byte == '.' and self.matches_at(self.pos, "...")) {
                self.pos += 3;
                if (self.is_inside(self.pos) and self.at(self.pos) == 'r' and try self.try_parse_require(.export_assign)) {
                    self.pos += 1;
                } else if (self.is_inside(self.pos) and !self.identifier(self.at(self.pos))) {
                    self.pos = revert_pos;
                    return;
                }
                byte = self.comment_whitespace();
            } else {
                self.pos = revert_pos;
                return;
            }
            if (byte == '}') {
                return;
            }
            if (byte != ',') {
                self.pos = revert_pos;
                return;
            }
        }
        self.pos += 1;
    }

    //
    // Reads an assignment to `exports`, which is at the position, or to one of its properties.
    // `assign` says that it is the `exports` of `module.exports` (tryParseExportsDotAssign).
    //
    pub fn try_parse_exports_dot_assign(self: *Lexer, assign: bool) Allocator.Error!void {
        self.pos += 7;
        const revert_pos = self.pos - 1;
        switch (self.comment_whitespace()) {
            '.' => {
                const byte = self.skip(1);
                const start = self.pos;
                if (self.identifier(byte)) {
                    const stop = self.pos;
                    if (self.comment_whitespace() == '=') {
                        try self.add_export(try self.slice(start, stop));
                        return;
                    }
                }
            },
            '[' => {
                const quote = self.skip(1);
                if (quote == '\'' or quote == '"') {
                    const start = self.pos;
                    self.string_literal(quote);
                    self.pos += 1;
                    const stop = self.pos;
                    if (self.comment_whitespace() == ']' and self.skip(1) == '=') {
                        try self.add_export(try self.slice(start, stop));
                    }
                }
            },
            '=' => if (assign) {
                __clear(self.gpa, &self.exports.reexports);
                const byte = self.skip(1);
                if (byte == '{') {
                    try self.try_parse_literal_exports();
                    return;
                }
                if (byte == 'r') {
                    _ = try self.try_parse_require(.export_assign);
                }
            },
            else => {},
        }
        self.pos = revert_pos;
    }

    //
    // Reads an assignment to `module.exports`, whose `module` is at the position
    // (tryParseModuleExportsDotAssign).
    //
    pub fn try_parse_module_exports_dot_assign(self: *Lexer) Allocator.Error!void {
        self.pos += 6;
        const revert_pos = self.pos - 1;
        if (self.comment_whitespace() == '.') {
            if (self.skip(1) == 'e' and self.matches_at(self.pos, "exports")) {
                try self.try_parse_exports_dot_assign(true);
                return;
            }
        }
        self.pos = revert_pos;
    }

    //
    // Moves past `Object.prototype.hasOwnProperty.call(name, id)`, with or without `prototype`, and
    // returns whether it is at the position (tryParseObjectHasOwnProperty).
    //
    pub fn try_parse_object_has_own_property(self: *Lexer, it_id: []const u8) bool {
        _ = self.comment_whitespace();
        _ = self.take("Object") orelse return false;
        if ((self.take(".") orelse return false) == 'p') {
            _ = self.take("prototype") orelse return false;
            _ = self.take(".") orelse return false;
        }
        for ([_][]const u8{ "hasOwnProperty", ".", "call" }) |text| {
            _ = self.take(text) orelse return false;
        }
        if (!self.identifier(self.take("(") orelse return false)) {
            return false;
        }
        _ = self.comment_whitespace();
        _ = self.take(",") orelse return false;
        _ = self.take(it_id) orelse return false;
        if (self.at(self.pos) != ')') {
            return false;
        }
        self.pos += 1;
        return true;
    }

    //
    // Reads an `Object.defineProperty` that defines an export, or, when `keys` says that it is
    // outside every bracket, an `Object.keys(...).forEach` that exports the names of another module.
    // `Object` is at the position (tryParseObjectDefineOrKeys).
    //
    pub fn try_parse_object_define_or_keys(self: *Lexer, keys: bool) Allocator.Error!void {
        self.pos += 6;
        var revert_pos = self.pos - 1;
        if (self.comment_whitespace() == '.') {
            const byte = self.skip(1);
            if (byte == 'd' and self.matches_at(self.pos, "defineProperty")) {
                self.pos += 14;
                revert_pos = self.pos - 1;
                if (try self.__define_property(revert_pos)) {
                    return;
                }
            } else if (keys and byte == 'k' and self.matches_at(self.pos, "keys")) {
                self.pos += 4;
                revert_pos = self.pos - 1;
                if (try self.__keys_for_each(&revert_pos)) {
                    return;
                }
            }
        }
        self.pos = revert_pos;
    }

    //
    // Reads the arguments of an `Object.defineProperty` that defines an export with a value or with
    // a getter that returns a name or a property of one, and returns whether they do.
    // `revert_pos` is where the scan goes on for a value.
    //
    pub fn __define_property(self: *Lexer, revert_pos: isize) Allocator.Error!bool {
        _ = self.comment_whitespace();
        if (!self.read_exports_or_module_dot_exports(self.take("(") orelse return false)) {
            return false;
        }
        _ = self.comment_whitespace();
        const quote = self.take(",") orelse return false;
        if (quote != '\'' and quote != '"') {
            return false;
        }
        const start = self.pos;
        self.string_literal(quote);
        self.pos += 1;
        const name = try self.slice(start, self.pos);
        _ = self.comment_whitespace();
        _ = self.take(",") orelse return false;
        var byte = self.take("{") orelse return false;
        if (byte == 'e') {
            for ([_][]const u8{ "enumerable", ":", "true", "," }) |text| {
                byte = self.take(text) orelse return false;
            }
        }
        if (byte == 'v') {
            if ((self.take("value") orelse return false) != ':') {
                return false;
            }
            try self.add_export(name);
            self.pos = revert_pos;
            return true;
        }
        if (byte != 'g' or !self.__take_getter_start()) {
            return false;
        }
        if (!self.identifier(self.comment_whitespace())) {
            return false;
        }
        byte = self.comment_whitespace();
        if (byte == '.') {
            if (!self.identifier(self.skip(1))) {
                return false;
            }
            byte = self.comment_whitespace();
        } else if (byte == '[') {
            byte = self.skip(1);
            if (byte != '\'' and byte != '"') {
                return false;
            }
            self.string_literal(byte);
            _ = self.skip(1);
            _ = self.take("]") orelse return false;
        }
        if (!self.__take_getter_end()) {
            return false;
        }
        try self.add_export(name);
        return true;
    }

    //
    // Moves past `get() { return`, or `get: function name() { return`, and returns whether it is at
    // the position.
    //
    pub fn __take_getter_start(self: *Lexer) bool {
        if ((self.take("get") orelse return false) == ':') {
            _ = self.skip(1);
            if (!self.matches_at(self.pos, "function")) {
                return false;
            }
            self.pos += 8;
            const last_pos = self.pos;
            const byte = self.comment_whitespace();
            if (byte != '(' and (last_pos == self.pos or !self.identifier(byte))) {
                return false;
            }
            _ = self.comment_whitespace();
        }
        for ([_][]const u8{ "(", ")", "{", "return" }) |text| {
            _ = self.take(text) orelse return false;
        }
        return true;
    }

    //
    // Moves past `; }, })`, whose `;` and `,` need not be there, to its `)`, and returns whether it
    // is at the position.
    //
    pub fn __take_getter_end(self: *Lexer) bool {
        _ = self.take(";");
        _ = self.take("}") orelse return false;
        _ = self.take(",");
        return (self.take("}") orelse return false) == ')';
    }

    //
    // Moves past each of `texts`, with spaces and comments between, and returns whether they are at
    // the position.
    //
    pub fn __take_all(self: *Lexer, texts: []const []const u8) bool {
        for (texts) |text| {
            _ = self.take(text) orelse return false;
        }
        return true;
    }

    //
    // Moves past a string literal of the text `text` and returns whether it is at the position.
    //
    pub fn __take_quoted(self: *Lexer, text: []const u8) bool {
        const quote = self.at(self.pos);
        if ((quote != '"' and quote != '\'') or !self.matches_at(self.pos + 1, text)) {
            return false;
        }
        if (self.skip(1 + text.len) != quote) {
            return false;
        }
        _ = self.skip(1);
        return true;
    }

    //
    // Moves past `exports` or `module.exports`, then spaces and comments, and returns whether it is
    // at the position.
    //
    pub fn __take_exports(self: *Lexer) bool {
        const is_there = self.read_exports_or_module_dot_exports(self.at(self.pos));
        _ = self.comment_whitespace();
        return is_there;
    }

    //
    // Reads the rest of `Object.keys(id).forEach(function (key) { ... })` in the forms Babel and
    // TypeScript write to export every name of a module, and returns whether it is one, with the
    // module as one whose names are exported when a variable of its name was given it by `require`.
    // Moves `revert_pos` on as it goes, and leaves the scan there when it found the module.
    //
    pub fn __keys_for_each(self: *Lexer, revert_pos: *isize) Allocator.Error!bool {
        _ = self.comment_whitespace();
        const id_byte = self.take("(") orelse return false;
        const id_pos = self.pos;
        if (!self.identifier(id_byte)) {
            return false;
        }
        const id = try self.slice(id_pos, self.pos);
        if (self.comment_whitespace() != ')') {
            return false;
        }
        revert_pos.* = self.pos;
        _ = self.skip(1);
        if (!self.__take_all(&.{ ".", "forEach" })) {
            return false;
        }
        revert_pos.* = self.pos - 1;
        if (!self.__take_all(&.{ "(", "function" })) {
            return false;
        }
        const it_byte = self.take("(") orelse return false;
        const it_pos = self.pos;
        if (!self.identifier(it_byte)) {
            return false;
        }
        const it_id = try self.slice(it_pos, self.pos);
        _ = self.comment_whitespace();
        if (!self.__take_all(&.{ ")", "{", "if", "(", it_id })) {
            return false;
        }
        const is_filtered = switch (self.at(self.pos)) {
            '=' => self.__skip_default_and_es_module(id, it_id),
            '!' => self.__unless_default(it_id),
            else => false,
        };
        if (!is_filtered) {
            return false;
        }
        const is_copied = if (self.__take_exports())
            self.__copy_with_assignment(id, it_id)
        else
            self.at(self.pos) == 'O' and self.__copy_with_getter(id, it_id);
        if (!is_copied) {
            return false;
        }
        if ((self.take("}") orelse return false) != ')') {
            return false;
        }
        for (self.star_exports[0..self.star_export_count]) |binding| {
            if (std.mem.eql(u8, binding.id, id)) {
                try self.add_reexport(binding.specifier);
                self.pos = revert_pos.*;
                return true;
            }
        }
        return true;
    }

    //
    // Moves past `=== "default" || key === "__esModule") return;` and the `if` statements after it
    // that leave out names that are exported already, and returns whether they are at the position.
    //
    pub fn __skip_default_and_es_module(self: *Lexer, id: []const u8, it_id: []const u8) bool {
        if (!self.__take_all(&.{"==="}) or !self.__take_quoted("default") or
            !self.__take_all(&.{ "||", it_id, "===" }) or !self.__take_quoted("__esModule") or
            !self.__take_all(&.{ ")", "return" }))
        {
            return false;
        }
        _ = self.take(";");
        if (!self.matches_at(self.pos, "if")) {
            return true;
        }
        if (self.skip(2) != '(') {
            return false;
        }
        self.pos += 1;
        const inner_pos = self.pos;
        if (self.try_parse_object_has_own_property(it_id)) {
            _ = self.comment_whitespace();
            if (!self.__take_all(&.{ ")", "return" })) {
                return false;
            }
            _ = self.take(";");
            if (!self.matches_at(self.pos, "if")) {
                return true;
            }
            if (self.skip(2) != '(') {
                return false;
            }
            self.pos += 1;
        } else {
            self.pos = inner_pos;
        }
        // `key in exports && exports[key] === id[key]) return;`
        if (!self.__take_all(&.{ it_id, "in " }) or !self.__take_exports() or !self.__take_all(&.{"&&"}) or
            !self.__take_exports() or
            !self.__take_all(&.{ "[", it_id, "]", "===", id, "[", it_id, "]", ")", "return" }))
        {
            return false;
        }
        _ = self.take(";");
        return true;
    }

    //
    // Moves past `!== "default")`, or `!== "default" && !` and a hasOwnProperty call, and returns
    // whether it is at the position.
    //
    pub fn __unless_default(self: *Lexer, it_id: []const u8) bool {
        if (!self.__take_all(&.{"!=="}) or !self.__take_quoted("default")) {
            return false;
        }
        if (self.at(self.pos) == '&') {
            if (!self.__take_all(&.{ "&&", "!" })) {
                return false;
            }
            const byte = self.at(self.pos);
            if (byte == 'O' and self.matches_at(self.pos, "Object.")) {
                if (!self.try_parse_object_has_own_property(it_id)) {
                    return false;
                }
            } else if (self.identifier(byte)) {
                _ = self.comment_whitespace();
                if (!self.__take_all(&.{ ".", "hasOwnProperty", "(", it_id, ")" })) {
                    return false;
                }
            }
            _ = self.comment_whitespace();
        }
        return self.__take_all(&.{")"});
    }

    //
    // Moves past the rest of `exports[key] = id[key];` and returns whether it is at the position.
    //
    pub fn __copy_with_assignment(self: *Lexer, id: []const u8, it_id: []const u8) bool {
        if (!self.__take_all(&.{ "[", it_id, "]", "=", id, "[", it_id, "]" })) {
            return false;
        }
        _ = self.take(";");
        return true;
    }

    //
    // Moves past an `Object.defineProperty(exports, key, ...)` with a getter that returns `id[key]`,
    // and returns whether it is at the position.
    //
    pub fn __copy_with_getter(self: *Lexer, id: []const u8, it_id: []const u8) bool {
        if (!self.__take_all(&.{ "Object", ".", "defineProperty", "(" }) or !self.__take_exports() or
            !self.__take_all(&.{ ",", it_id, ",", "{", "enumerable", ":", "true", "," }) or
            !self.__take_getter_start() or !self.__take_all(&.{ id, "[", it_id, "]" }) or
            !self.__take_getter_end())
        {
            return false;
        }
        _ = self.skip(1);
        _ = self.take(";");
        return true;
    }

    //
    // Keeps the name of the variable that the `require` call after `start` gives a module to, for
    // __keys_for_each (tryBacktrackAddStarExportBinding).
    //
    pub fn try_backtrack_add_star_export_binding(self: *Lexer, start: isize) Allocator.Error!void {
        var position = start;
        if (position < 0) {
            return;
        }
        while (position > 0 and self.at(position) == ' ') {
            position -= 1;
        }
        if (self.at(position) != '=' or position <= 0) {
            return;
        }
        position -= 1;
        while (position > 0 and self.at(position) == ' ') {
            position -= 1;
        }
        const id_end = position;
        var has_identifier_start = false;
        while (position > 0 and is_identifier_char(self.at(position))) {
            has_identifier_start = is_identifier_start(self.at(position));
            position -= 1;
        }
        if (!has_identifier_start or self.at(position) != ' ') {
            return;
        }
        if (self.star_export_count == max_star_exports - 1) {
            return;
        }
        self.star_exports[self.star_export_count].id = try self.slice(position + 1, id_end + 1);
        while (position > 0 and self.at(position) == ' ') {
            position -= 1;
        }
        const is_declared = self.read_preceding_keyword(position, "var") or
            self.read_preceding_keyword(position, "let") or self.read_preceding_keyword(position, "const");
        self.star_export_count += @intFromBool(is_declared);
    }

    //
    // Opens a bracket whose token before it is at `position`.
    //
    pub fn __open(self: *Lexer, position: isize) Allocator.Error!void {
        while (self.open_tokens.items.len <= self.open_token_depth) {
            try self.open_tokens.append(self.gpa, .{});
        }
        const token = &self.open_tokens.items[self.open_token_depth];
        token.is_paren_keyword = self.is_paren_keyword(position);
        token.is_terminator = position < 0 or self.is_expression_terminator(position);
        self.open_token_depth += 1;
    }

    //
    // Returns the entry above the top of the bracket stack, that of the bracket that closed last.
    //
    pub fn __closed(self: *const Lexer) OpenToken {
        const tokens = self.open_tokens.items;
        return if (self.open_token_depth < tokens.len) tokens[self.open_token_depth] else .{};
    }

    //
    // Ends the scan with an error at an `import` statement or `import.meta`, which starts at the
    // position (throwIfImportStatement).
    //
    pub fn throw_if_import_statement(self: *Lexer) Allocator.Error!void {
        const start = self.pos;
        switch (self.skip(6)) {
            '(' => return self.__open(start),
            '.' => {
                if (self.skip(1) == 'm' and self.matches_at(self.pos, "meta") and
                    !is_identifier_char(self.at(self.pos + 4)))
                {
                    self.syntax_error();
                }
                return;
            },
            '"', '\'', '{', '*' => {},
            else => if (self.pos == start + 6) {
                return;
            },
        }
        if (self.open_token_depth != 0) {
            self.pos -= 1;
            return;
        }
        self.syntax_error();
    }

    //
    // Ends the scan with an error at an `export` statement, which starts at the position
    // (throwIfExportStatement).
    //
    pub fn throw_if_export_statement(self: *Lexer) void {
        const start = self.pos + 6;
        const byte = self.skip(6);
        if (self.pos == start and !is_punctuator(byte)) {
            return;
        }
        self.syntax_error();
    }

    //
    // Returns whether the `/` at the position starts a regular expression, going by the token before
    // it.
    //
    pub fn __starts_regular_expression(self: *const Lexer) bool {
        if (self.text.last_token_pos < 0) {
            return true;
        }
        const last_token = self.at(self.text.last_token_pos);
        const before = self.at(self.text.last_token_pos - 1);
        const is_operand = (last_token == '.' and std.ascii.isDigit(before)) or
            (last_token == '+' and before == '+') or (last_token == '-' and before == '-');
        const closed = self.__closed();
        return (is_expression_punctuator(last_token) and !is_operand) or
            (last_token == ')' and closed.is_paren_keyword) or
            (last_token == '}' and (closed.is_terminator or closed.is_class)) or
            (last_token == '/' and self.last_slash_was_division) or
            self.is_expression_keyword(self.text.last_token_pos) or last_token == 0;
    }

    //
    // Reads a token that only counts outside every bracket: an `import` statement, a `require` call,
    // or a call of one of the helpers Babel and TypeScript write to export every name of a module.
    // `byte` is at the position. Returns whether it is the start of one.
    //
    pub fn __outer_token(self: *Lexer, byte: u8) Allocator.Error!bool {
        const start = self.pos;
        switch (byte) {
            'i' => if (self.is_inside(self.pos + 6) and self.matches_at(self.pos, "import") and self.keyword_start(self.pos)) {
                try self.throw_if_import_statement();
            },
            'r' => if (try self.try_parse_require(.import) and self.keyword_start(start)) {
                try self.try_backtrack_add_star_export_binding(start - 1);
            },
            '_' => {
                const starts = self.keyword_start(self.pos) or self.at(self.pos - 1) == '.';
                if (self.is_inside(self.pos + 23) and self.matches_at(self.pos, "_interopRequireWildcard") and starts) {
                    self.pos += 23;
                    if (self.at(self.pos) == '(') {
                        self.pos += 1;
                        try self.__open(self.text.last_token_pos);
                        if (try self.try_parse_require(.import) and self.keyword_start(start)) {
                            try self.try_backtrack_add_star_export_binding(start - 1);
                        }
                    }
                } else if (self.is_inside(self.pos + 8) and self.matches_at(self.pos, "__export") and starts) {
                    self.pos += 8;
                    if (self.is_inside(self.pos + 4) and self.matches_at(self.pos, "Star")) {
                        self.pos += 4;
                    }
                    if (self.at(self.pos) == '(') {
                        try self.__open(self.text.last_token_pos);
                        if (self.at(self.pos + 1) == 'r') {
                            self.pos += 1;
                            _ = try self.try_parse_require(.export_star);
                        }
                    }
                }
            },
            else => return false,
        }
        return true;
    }

    //
    // Scans the source and returns whether it ended without an error (parse).
    //
    pub fn parse(self: *Lexer) Allocator.Error!bool {
        if (self.matches_at(0, "#!")) {
            if (!self.is_inside(2)) {
                return true;
            }
            self.pos += 2;
            while (self.is_inside(self.pos) and !is_br(self.at(self.pos))) {
                self.pos += 1;
            }
            self.text.last_token_pos = self.pos;
        }
        while (self.is_inside(self.pos)) {
            self.pos += 1;
            const byte = self.at(self.pos);
            if (is_br_or_ws(byte)) {
                continue;
            }
            if (self.open_token_depth == 0 and try self.__outer_token(byte)) {
                self.text.last_token_pos = self.pos;
                continue;
            }
            if (byte == '/') {
                const next = self.at(self.pos + 1);
                if (next == '/') {
                    self.line_comment();
                    continue;
                }
                if (next == '*') {
                    self.block_comment();
                    continue;
                }
            }
            if (!try self.__token(byte)) {
                return false;
            }
            self.text.last_token_pos = self.pos;
        }
        return !self.has_error and self.template_depth == no_template and self.open_token_depth == 0;
    }

    //
    // Reads the token that starts with `byte`, at the position, and returns false at an error that
    // ends the scan at once.
    //
    pub fn __token(self: *Lexer, byte: u8) Allocator.Error!bool {
        switch (byte) {
            'e' => if (self.is_inside(self.pos + 6) and self.matches_at(self.pos, "export") and self.keyword_start(self.pos)) {
                if (self.is_inside(self.pos + 7) and self.at(self.pos + 6) == 's') {
                    try self.try_parse_exports_dot_assign(false);
                } else if (self.open_token_depth == 0) {
                    self.throw_if_export_statement();
                }
            },
            'c' => if (self.keyword_start(self.pos) and self.matches_at(self.pos, "class") and
                is_br_or_ws(self.at(self.pos + 5)))
            {
                self.next_brace_is_class = true;
            },
            'm' => if (self.is_inside(self.pos + 6) and self.matches_at(self.pos, "module") and self.keyword_start(self.pos)) {
                try self.try_parse_module_exports_dot_assign();
            },
            'O' => if (self.is_inside(self.pos + 6) and self.matches_at(self.pos, "Object") and self.keyword_start(self.pos)) {
                try self.try_parse_object_define_or_keys(self.open_token_depth == 0);
            },
            '(' => try self.__open(self.text.last_token_pos),
            ')' => {
                if (self.open_token_depth == 0) {
                    return false;
                }
                self.open_token_depth -= 1;
            },
            '{' => {
                try self.__open(self.text.last_token_pos);
                self.open_tokens.items[self.open_token_depth - 1].is_class = self.next_brace_is_class;
                self.next_brace_is_class = false;
            },
            '}' => {
                if (self.open_token_depth == 0) {
                    return false;
                }
                const is_substitution = self.open_token_depth == self.template_depth;
                self.open_token_depth -= 1;
                if (is_substitution) {
                    self.template_depth = self.templates.pop().?;
                    try self.template_string();
                } else if (self.template_depth != no_template and self.open_token_depth < self.template_depth) {
                    return false;
                }
            },
            '\'', '"' => self.string_literal(byte),
            '/' => {
                const is_regular_expression = self.__starts_regular_expression();
                if (is_regular_expression) {
                    self.regular_expression();
                }
                self.last_slash_was_division = !is_regular_expression;
            },
            '`' => try self.template_string(),
            else => {},
        }
        return true;
    }
};

test {
    _ = @import("cjs-lexer.test.zig");
}
