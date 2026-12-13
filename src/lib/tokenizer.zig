//
// Splits jsn source into the tokens docs/language.md defines, so the parser can work on tokens
// instead of bytes. It reads the source from a stream through the stream's own small buffer and
// gives the parser one token at a time, so no source file is ever held whole. It counts lines and
// columns as it reads, so each token carries the line and column where it starts.
//

const std = @import("std");
const diagnostic_module = @import("diagnostic.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const Diagnostic = diagnostic_module.Diagnostic;
const SourceLocation = diagnostic_module.SourceLocation;
const SyntaxError = diagnostic_module.SyntaxError;

//
// One token of the source, with where it starts and its text, so the parser can check it, copy
// the text it keeps and point a Diagnostic at it.
//
pub const Token = struct {
    //
    // What the token is.
    //
    kind: Kind,

    //
    // The line and column of the token's first byte, or of the end of the source for
    // end_of_file.
    //
    location: SourceLocation,

    //
    // The text of an identifier or a keyword, or the bytes between the quotes of a string
    // literal. It is empty for every other kind. It borrows the Tokenizer's text buffers and stays
    // valid until next_token has read two more tokens, so the parser can look one token ahead
    // and still read the current one.
    //
    text: []const u8,

    //
    // Every kind of token in docs/language.md, and end_of_file, which comes after the last token
    // so the parser always has a token to look at.
    //
    pub const Kind = enum {
        keyword_function,
        keyword_import,
        keyword_export,
        identifier,
        string_literal,
        left_parenthesis,
        right_parenthesis,
        left_brace,
        right_brace,
        period,
        comma,
        end_of_file,
    };
};

//
// The errors next_token returns: out of memory for a token's text, a byte that breaks the grammar
// or a stream that cannot be read.
//
pub const TokenizeError = Allocator.Error || SyntaxError || error{ReadFailed};

//
// Where the tokenizer is in one module's source stream. init_tokenizer sets it up and
// deinit_tokenizer frees the text buffers.
//
pub const Tokenizer = struct {
    //
    // The stream the source is read from. The tokenizer reads it through the stream's own buffer
    // and never holds more of the source than that buffer.
    //
    reader: *std.Io.Reader,

    //
    // The line and column of the next byte to read.
    //
    location: SourceLocation,

    //
    // Two buffers for the text of tokens, used in turn, so the text of the token before the
    // latest one is still there when the parser reads one token ahead.
    //
    text_buffers: [2]std.ArrayList(u8),

    //
    // The index in text_buffers of the buffer the latest token's text is in.
    //
    text_buffer_index: u32,
};

//
// Sets up `tokenizer` to read the source from `reader`, from line 1, column 1. The tokenizer
// borrows `reader`, which must stay open until the tokenizer is done.
//
pub fn init_tokenizer(tokenizer: *Tokenizer, reader: *std.Io.Reader) void {
    assert(reader.buffer.len > 0);

    tokenizer.* = .{
        .reader = reader,
        .location = .{
            .line = 1,
            .column = 1,
        },
        .text_buffers = .{ .empty, .empty },
        .text_buffer_index = 0,
    };
    assert(tokenizer.text_buffers[0].items.len == 0);
}

//
// Frees the text buffers of `tokenizer`, so the text of every token it gave is gone.
//
pub fn deinit_tokenizer(gpa: Allocator, tokenizer: *Tokenizer) void {
    assert(tokenizer.text_buffer_index < tokenizer.text_buffers.len);

    tokenizer.text_buffers[0].deinit(gpa);
    tokenizer.text_buffers[1].deinit(gpa);
}

//
// Reads the next token of the source, skipping whitespace first, so the parser can read the source
// one token at a time. Returns end_of_file at the end of the source, and again on every later
// call. On a byte that starts no token, or a broken string literal, it fills in `diagnostic` and
// returns error.InvalidSyntax. When the stream cannot be read it returns error.ReadFailed.
//
pub fn next_token(
    gpa: Allocator,
    tokenizer: *Tokenizer,
    diagnostic: *Diagnostic,
) TokenizeError!Token {
    assert(tokenizer.location.line >= 1);

    try __next_token_skip_whitespace(tokenizer);
    const location = tokenizer.location;
    const byte = try __next_token_peek_byte(tokenizer) orelse {
        return .{
            .kind = .end_of_file,
            .location = location,
            .text = "",
        };
    };

    tokenizer.text_buffer_index = 1 - tokenizer.text_buffer_index;
    const text = &tokenizer.text_buffers[tokenizer.text_buffer_index];
    text.clearRetainingCapacity();
    const single_byte_kind: Token.Kind = switch (byte) {
        '(' => .left_parenthesis,
        ')' => .right_parenthesis,
        '{' => .left_brace,
        '}' => .right_brace,
        '.' => .period,
        ',' => .comma,
        '"' => {
            return __next_token_string_literal(gpa, tokenizer, text, diagnostic);
        },
        'a'...'z', 'A'...'Z', '_', '$' => {
            return __next_token_identifier(gpa, tokenizer, text);
        },
        else => {
            diagnostic.* = .{
                .location = location,
                .message = "This character starts no token of the language.",
            };
            return error.InvalidSyntax;
        },
    };
    __next_token_advance(tokenizer, byte);
    assert(tokenizer.location.column == location.column + 1);
    return .{
        .kind = single_byte_kind,
        .location = location,
        .text = "",
    };
}

//
// Skips the whitespace before the next token, so next_token starts at a token or at the end of
// the source. It works through the bytes already in the stream's buffer a whole buffer at a time,
// because a file can hold far more whitespace than anything else.
//
pub fn __next_token_skip_whitespace(tokenizer: *Tokenizer) error{ReadFailed}!void {
    while (true) {
        const bytes = tokenizer.reader.buffered();
        if (bytes.len == 0) {
            tokenizer.reader.fillMore() catch |err| switch (err) {
                error.EndOfStream => return,
                error.ReadFailed => return error.ReadFailed,
            };
            continue;
        }
        var count: u32 = 0;
        for (bytes) |byte| {
            switch (byte) {
                ' ', '\t', '\r' => {
                    tokenizer.location.column += 1;
                },
                '\n' => {
                    tokenizer.location.line += 1;
                    tokenizer.location.column = 1;
                },
                else => {
                    break;
                },
            }
            count += 1;
        }
        assert(count <= bytes.len);
        tokenizer.reader.toss(count);
        if (count < bytes.len) {
            return;
        }
    }
}

//
// Takes every byte from the next one on for which `in_run` is true and appends them to `text`, so
// a string literal or an identifier is read a whole buffer at a time rather than a byte at a time.
// `in_run` is never true of a line feed, so the run moves only the column. It stops at the first
// other byte, which it leaves in the stream, or at the end of the source.
//
pub fn __next_token_take_run(
    gpa: Allocator,
    tokenizer: *Tokenizer,
    text: *std.ArrayList(u8),
    comptime in_run: fn (byte: u8) bool,
) TokenizeError!void {
    comptime assert(!in_run('\n'));

    while (true) {
        const bytes = tokenizer.reader.buffered();
        if (bytes.len == 0) {
            tokenizer.reader.fillMore() catch |err| switch (err) {
                error.EndOfStream => return,
                error.ReadFailed => return error.ReadFailed,
            };
            continue;
        }
        var count: u64 = 0;
        while (count < bytes.len and in_run(bytes[count])) {
            count += 1;
        }
        assert(count <= bytes.len);
        try text.appendSlice(gpa, bytes[0..count]);
        tokenizer.location.column += count;
        tokenizer.reader.toss(count);
        if (count < bytes.len) {
            return;
        }
    }
}

//
// Returns whether `byte` can be in a string literal: any byte but the closing quote, a backslash,
// which the language does not allow, and a line feed, which ends the line before the closing
// quote.
//
pub fn __next_token_is_string_byte(byte: u8) bool {
    const in_string = byte != '"' and byte != '\\' and byte != '\n';
    assert(in_string or byte == '"' or byte == '\\' or byte == '\n');
    return in_string;
}

//
// Returns whether `byte` can be in an identifier after its first byte: a letter, a digit, an
// underscore or a dollar sign.
//
pub fn __next_token_is_identifier_byte(byte: u8) bool {
    const in_identifier = std.ascii.isAlphanumeric(byte) or byte == '_' or byte == '$';
    assert(!in_identifier or byte != '\n');
    return in_identifier;
}

//
// Returns the next byte of the source without reading past it, or null at the end of the source,
// so the tokenizer can decide what the byte starts before it takes it.
//
pub fn __next_token_peek_byte(tokenizer: *Tokenizer) error{ReadFailed}!?u8 {
    const byte = tokenizer.reader.peekByte() catch |err| switch (err) {
        error.EndOfStream => return null,
        error.ReadFailed => return error.ReadFailed,
    };
    return byte;
}

//
// Moves past `byte`, the next byte of the source, and counts it in the line and column, so every
// byte the tokenizer takes moves the location the same way.
//
pub fn __next_token_advance(tokenizer: *Tokenizer, byte: u8) void {
    assert(tokenizer.reader.buffered().len > 0);
    assert(tokenizer.reader.buffered()[0] == byte);

    tokenizer.reader.toss(1);
    if (byte == '\n') {
        tokenizer.location.line += 1;
        tokenizer.location.column = 1;
    } else {
        tokenizer.location.column += 1;
    }
}

//
// Reads the string literal whose opening quote is the next byte, so next_token can return it,
// with the bytes between the quotes as its text in `text`. When the literal holds a backslash or a
// line feed, or the source ends before the closing quote, it fills in `diagnostic` and returns
// error.InvalidSyntax.
//
pub fn __next_token_string_literal(
    gpa: Allocator,
    tokenizer: *Tokenizer,
    text: *std.ArrayList(u8),
    diagnostic: *Diagnostic,
) TokenizeError!Token {
    assert(text.items.len == 0);

    const location = tokenizer.location;
    __next_token_advance(tokenizer, '"');
    try __next_token_take_run(gpa, tokenizer, text, __next_token_is_string_byte);
    if (try __next_token_peek_byte(tokenizer)) |byte| {
        switch (byte) {
            '"' => {
                __next_token_advance(tokenizer, byte);
                return .{
                    .kind = .string_literal,
                    .location = location,
                    .text = text.items,
                };
            },
            '\\' => {
                diagnostic.* = .{
                    .location = tokenizer.location,
                    .message = "A string literal cannot hold a backslash.",
                };
                return error.InvalidSyntax;
            },
            else => {
                assert(byte == '\n');
            },
        }
    }
    diagnostic.* = .{
        .location = location,
        .message = "This string literal has no closing quote on its line.",
    };
    return error.InvalidSyntax;
}

//
// Reads the identifier, or the keyword `function`, `import` or `export`, whose first byte is the
// next byte, so next_token can return it, with its text in `text`.
//
pub fn __next_token_identifier(
    gpa: Allocator,
    tokenizer: *Tokenizer,
    text: *std.ArrayList(u8),
) TokenizeError!Token {
    assert(text.items.len == 0);

    const location = tokenizer.location;
    try __next_token_take_run(gpa, tokenizer, text, __next_token_is_identifier_byte);
    assert(text.items.len > 0);
    var kind: Token.Kind = .identifier;
    if (std.mem.eql(u8, text.items, "function")) {
        kind = .keyword_function;
    }
    if (std.mem.eql(u8, text.items, "import")) {
        kind = .keyword_import;
    }
    if (std.mem.eql(u8, text.items, "export")) {
        kind = .keyword_export;
    }
    return .{
        .kind = kind,
        .location = location,
        .text = text.items,
    };
}

test {
    _ = @import("tokenizer.test.zig");
}
