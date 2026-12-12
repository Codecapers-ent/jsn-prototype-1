//
// Splits jsn source into the tokens docs/language.md defines, so the parser can work on tokens
// instead of bytes. Like Zig's own tokenizer, a token holds only its kind and where it is in the
// source; its text is read back from the source when needed.
//

const std = @import("std");
const diagnostic_module = @import("diagnostic.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const Diagnostic = diagnostic_module.Diagnostic;
const SyntaxError = diagnostic_module.SyntaxError;

//
// One token of the source, with the bytes it covers, so the parser can read its text and point a
// Diagnostic at it.
//
pub const Token = struct {
    //
    // What the token is.
    //
    kind: Kind,

    //
    // The offset of the token's first byte in the source.
    //
    start: u32,

    //
    // The offset one past the token's last byte. It equals `start` only for end_of_file.
    //
    end: u32,

    //
    // Every kind of token in docs/language.md, and end_of_file, which ends every token list so the
    // parser always has a token to look at.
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
// Splits `source` into tokens for the parser. Returns the tokens, owned by the caller, ending with
// one end_of_file token. On a byte that starts no token, or a broken string literal, it fills in
// `diagnostic` and returns error.InvalidSyntax.
//
pub fn tokenize(
    gpa: Allocator,
    source: []const u8,
    diagnostic: *Diagnostic,
) (Allocator.Error || SyntaxError)![]Token {
    assert(source.len <= std.math.maxInt(u32));

    var tokens: std.ArrayList(Token) = .empty;
    errdefer tokens.deinit(gpa);

    var offset: u32 = 0;
    while (true) {
        //
        // Every token but end_of_file covers at least one byte, so the list never holds more
        // tokens than the source has bytes, plus the end_of_file token.
        //
        assert(tokens.items.len <= source.len);
        const token = try read_token(source, offset, diagnostic);
        try tokens.append(gpa, token);
        if (token.kind == .end_of_file) {
            break;
        }
        assert(token.end > offset);
        offset = token.end;
    }
    const owned_tokens = try tokens.toOwnedSlice(gpa);
    assert(owned_tokens[owned_tokens.len - 1].kind == .end_of_file);
    return owned_tokens;
}

//
// Reads the token that starts at or after `start` in `source`, skipping whitespace first, so
// tokenize can read the source one token at a time. Returns end_of_file at the end of the source.
// On a byte that starts no token, or a broken string literal, it fills in `diagnostic` and returns
// error.InvalidSyntax.
//
pub fn read_token(source: []const u8, start: u32, diagnostic: *Diagnostic) SyntaxError!Token {
    assert(start <= source.len);

    const token_start = __read_token_whitespace_end(source, start);
    assert(token_start >= start);
    if (token_start == source.len) {
        return .{
            .kind = .end_of_file,
            .start = token_start,
            .end = token_start,
        };
    }
    const single_byte_kind: Token.Kind = switch (source[token_start]) {
        '(' => .left_parenthesis,
        ')' => .right_parenthesis,
        '{' => .left_brace,
        '}' => .right_brace,
        '.' => .period,
        ',' => .comma,
        '"' => {
            return __read_token_string_literal(source, token_start, diagnostic);
        },
        'a'...'z', 'A'...'Z', '_', '$' => {
            return __read_token_identifier(source, token_start);
        },
        else => {
            diagnostic.* = .{
                .offset = token_start,
                .message = "This character starts no token of the language.",
            };
            return error.InvalidSyntax;
        },
    };
    return .{
        .kind = single_byte_kind,
        .start = token_start,
        .end = token_start + 1,
    };
}

//
// Returns the offset of the first byte at or after `start` that is not whitespace, or the source
// length when only whitespace is left, so read_token knows where the next token starts.
//
pub fn __read_token_whitespace_end(source: []const u8, start: u32) u32 {
    assert(start <= source.len);

    var offset = start;
    while (offset < source.len) {
        switch (source[offset]) {
            ' ', '\t', '\r', '\n' => {
                offset += 1;
            },
            else => {
                break;
            },
        }
    }
    assert(offset >= start);
    assert(offset <= source.len);
    return offset;
}

//
// Reads the string literal whose opening quote is at `start`, so read_token can return it. The
// token covers both quotes. When the literal holds a backslash or a line feed, or the source ends
// before the closing quote, it fills in `diagnostic` and returns error.InvalidSyntax.
//
pub fn __read_token_string_literal(
    source: []const u8,
    start: u32,
    diagnostic: *Diagnostic,
) SyntaxError!Token {
    assert(start < source.len);
    assert(source[start] == '"');

    var offset = start + 1;
    while (offset < source.len) {
        switch (source[offset]) {
            '"' => {
                return .{
                    .kind = .string_literal,
                    .start = start,
                    .end = offset + 1,
                };
            },
            '\\' => {
                diagnostic.* = .{
                    .offset = offset,
                    .message = "A string literal cannot hold a backslash.",
                };
                return error.InvalidSyntax;
            },
            '\n' => {
                break;
            },
            else => {
                offset += 1;
            },
        }
    }
    diagnostic.* = .{
        .offset = start,
        .message = "This string literal has no closing quote on its line.",
    };
    return error.InvalidSyntax;
}

//
// Reads the identifier, or the keyword `function`, `import` or `export`, that starts at `start`,
// so read_token can return it.
//
pub fn __read_token_identifier(source: []const u8, start: u32) Token {
    assert(start < source.len);

    var offset = start + 1;
    while (offset < source.len) {
        switch (source[offset]) {
            'a'...'z', 'A'...'Z', '0'...'9', '_', '$' => {
                offset += 1;
            },
            else => {
                break;
            },
        }
    }
    assert(offset > start);
    const text = source[start..offset];
    var kind: Token.Kind = .identifier;
    if (std.mem.eql(u8, text, "function")) {
        kind = .keyword_function;
    } else {
        if (std.mem.eql(u8, text, "import")) {
            kind = .keyword_import;
        } else {
            if (std.mem.eql(u8, text, "export")) {
                kind = .keyword_export;
            }
        }
    }
    return .{
        .kind = kind,
        .start = start,
        .end = offset,
    };
}

test {
    _ = @import("tokenizer.test.zig");
}
