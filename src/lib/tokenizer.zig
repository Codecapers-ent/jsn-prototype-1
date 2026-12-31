//
// Splits JavaScript source into the tokens of docs/language.md, so the parser can work on tokens
// instead of bytes. It reads the source from a stream through the stream's own buffer and gives
// the parser one token at a time, so no source file is ever held whole. It counts lines and
// columns as it reads, so each token carries the line and column where it starts, and notes
// whether a line terminator came before each token, which automatic semicolon insertion needs.
// A `/` can be division or start a regular expression, and a `}` can end a block or continue a
// template, which only the parser can tell, so the parser asks for those with
// rescan_regular_expression and rescan_template_continuation.
//

const std = @import("std");
const diagnostic_module = @import("diagnostic.zig");
const regexp_validator = @import("regexp-validator.zig");
const unicode_identifiers = @import("unicode-identifiers.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const Diagnostic = diagnostic_module.Diagnostic;
const SourceLocation = diagnostic_module.SourceLocation;
const SyntaxError = diagnostic_module.SyntaxError;

//
// The reserved words, the words of strict mode code and the contextual keywords, so the parser can
// tell which word an identifier name spells without comparing text. `none` is any other name.
//
pub const Keyword = enum {
    none,
    @"await",
    @"break",
    case,
    @"catch",
    class,
    @"const",
    @"continue",
    debugger,
    default,
    delete,
    do,
    @"else",
    @"enum",
    @"export",
    extends,
    false,
    finally,
    @"for",
    function,
    @"if",
    import,
    in,
    instanceof,
    new,
    null,
    @"return",
    super,
    @"switch",
    this,
    throw,
    true,
    @"try",
    typeof,
    @"var",
    void,
    @"while",
    with,
    yield,
    implements,
    interface,
    let,
    package,
    private,
    protected,
    public,
    static,
    as,
    @"async",
    from,
    get,
    meta,
    of,
    set,
    target,
    using,
    source,
    arguments,
    eval,
};

//
// is_reserved_word reads a keyword as reserved when it lies between `await` and `static`, so the
// reserved words must stay together at the start of Keyword and `static` must end them.
//
comptime {
    assert(@intFromEnum(Keyword.@"await") == @intFromEnum(Keyword.none) + 1);
    assert(@intFromEnum(Keyword.static) + 1 == @intFromEnum(Keyword.as));
}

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
    // The byte offsets in the source of the token's first byte and of the byte after its last,
    // so the parser can mark the source text of a function or class for
    // Function.prototype.toString.
    //
    start: u32 = 0,
    end: u32 = 0,

    //
    // Whether a line terminator, or a comment holding one, came between the previous token and
    // this one.
    //
    newline_before: bool,

    //
    // The word an identifier name spells, or none. It is set whether or not the name has an
    // escape in it, so the parser can still refuse an escaped reserved word as a name.
    //
    keyword: Keyword,

    //
    // Whether an identifier name or private name has a `\u` escape in it, which keeps it from
    // being a keyword.
    //
    is_escaped: bool,

    //
    // Whether a template part has an escape that is invalid, which only a tagged template allows.
    // Its `text` is then empty.
    //
    invalid_escape: bool,

    //
    // The name of an identifier, with its escapes applied; the name of a private name without
    // the `#`; the value of a string literal or a template part with its escapes applied, as
    // WTF-8; and the source text of a numeric literal, a BigInt literal (with its `n`) or a regular
    // expression literal. It is empty for every other kind. It borrows the Tokenizer's buffers and
    // stays valid until next_token has read two more tokens.
    //
    text: []const u8,

    //
    // The source text of a template part, between the backtick or `}` and the backtick or `${`,
    // with each carriage return and line feed pair and each lone carriage return read as a line
    // feed. It is empty for every other kind, and borrows the Tokenizer the same way as `text`.
    //
    raw: []const u8,

    //
    // Every kind of token, and end_of_file, which comes after the last token so the parser always
    // has a token to look at.
    //
    pub const Kind = enum {
        identifier,
        private_name,
        string_literal,
        numeric_literal,
        bigint_literal,
        regular_expression,
        template_full,
        template_head,
        template_middle,
        template_tail,
        left_brace,
        right_brace,
        left_parenthesis,
        right_parenthesis,
        left_bracket,
        right_bracket,
        period,
        ellipsis,
        semicolon,
        comma,
        less,
        greater,
        less_equal,
        greater_equal,
        equal_equal,
        bang_equal,
        equal_equal_equal,
        bang_equal_equal,
        plus,
        minus,
        star,
        star_star,
        slash,
        percent,
        plus_plus,
        minus_minus,
        less_less,
        greater_greater,
        greater_greater_greater,
        ampersand,
        pipe,
        caret,
        bang,
        tilde,
        ampersand_ampersand,
        pipe_pipe,
        question_question,
        question,
        question_period,
        colon,
        equal,
        plus_equal,
        minus_equal,
        star_equal,
        star_star_equal,
        slash_equal,
        percent_equal,
        less_less_equal,
        greater_greater_equal,
        greater_greater_greater_equal,
        ampersand_equal,
        pipe_equal,
        caret_equal,
        ampersand_ampersand_equal,
        pipe_pipe_equal,
        question_question_equal,
        arrow,
        // `@`, which starts a decorator, read only when reads_decorators is set.
        at,
        end_of_file,
    };
};

//
// The errors the tokenizer returns: out of memory for a token's text, source that breaks the
// grammar or a stream that cannot be read.
//
pub const TokenizeError = Allocator.Error || SyntaxError || error{ReadFailed};

//
// Where the tokenizer is in one module's source stream. init_tokenizer sets it up and
// deinit_tokenizer frees the buffers.
//
pub const Tokenizer = struct {
    //
    // The stream the source is read from, through the stream's own buffer.
    //
    reader: *std.Io.Reader,

    //
    // The line and column of the next byte to read.
    //
    location: SourceLocation,

    //
    // The byte offset in the source of the next byte to read.
    //
    offset: u32,

    //
    // Two buffers for the text of tokens, used in turn, so the text of the token before the
    // latest one is still there when the parser reads one token ahead.
    //
    text_buffers: [2]std.ArrayList(u8),

    //
    // Two buffers for the raw text of template parts, used in turn with text_buffers.
    //
    raw_buffers: [2]std.ArrayList(u8),

    //
    // The index in text_buffers and raw_buffers of the latest token's buffers.
    //
    buffer_index: u32,

    //
    // Whether no token has been read yet, so a `#!` line at the start can be skipped.
    //
    is_at_start: bool,

    //
    // Whether `@` is a token, as it is for the TypeScript parser, which reads decorators. For
    // every other parser it starts no token of the language.
    //
    reads_decorators: bool = false,

    //
    // Whether the source is a .tsx file, whose JSX the TypeScript parser reads with the jsx
    // functions here, and whose `/** @jsx name */` comment names the factory each element calls.
    //
    reads_jsx: bool = false,

    //
    // The factory a `@jsx` comment named, its first jsx_factory_length bytes, or none when
    // jsx_factory_length is 0.
    //
    jsx_factory: [jsx_factory_capacity]u8 = undefined,
    jsx_factory_length: u8 = 0,
};

//
// The most bytes of a factory name a `@jsx` comment can give, such as `React.createElement`.
//
pub const jsx_factory_capacity = 64;

//
// The least number of bytes the buffer of a tokenizer's reader has room for, the longest text the
// tokenizer looks ahead at.
//
pub const minimum_buffer_length = 4;

//
// Sets up `tokenizer` to read the source from `reader`, from line 1, column 1. The tokenizer
// borrows `reader`, which must stay open until the tokenizer is done.
//
pub fn init_tokenizer(tokenizer: *Tokenizer, reader: *std.Io.Reader) void {
    assert(reader.buffer.len >= minimum_buffer_length);

    tokenizer.* = .{
        .reader = reader,
        .location = .{
            .line = 1,
            .column = 1,
        },
        .offset = 0,
        .text_buffers = .{ .empty, .empty },
        .raw_buffers = .{ .empty, .empty },
        .buffer_index = 0,
        .is_at_start = true,
    };
    assert(tokenizer.text_buffers[0].items.len == 0);
}

//
// Frees the buffers of `tokenizer`, so the text of every token it gave is gone.
//
pub fn deinit_tokenizer(gpa: Allocator, tokenizer: *Tokenizer) void {
    assert(tokenizer.buffer_index < tokenizer.text_buffers.len);

    tokenizer.text_buffers[0].deinit(gpa);
    tokenizer.text_buffers[1].deinit(gpa);
    tokenizer.raw_buffers[0].deinit(gpa);
    tokenizer.raw_buffers[1].deinit(gpa);
}

//
// Returns whether `keyword` is reserved in a module, which is strict mode code, so it can never be
// the name of a binding or a reference.
//
pub fn is_reserved_word(keyword: Keyword) bool {
    const index = @intFromEnum(keyword);
    const reserved = index >= @intFromEnum(Keyword.@"await") and
        index <= @intFromEnum(Keyword.static);
    assert(!reserved or keyword != .none);
    return reserved;
}

//
// Reads the next token of the source, skipping whitespace and comments first. Returns end_of_file
// at the end of the source, and again on every later call. It gives `/` and `/=` as punctuators and
// `}` as right_brace. On source that starts no token or a broken token, it fills in `diagnostic`
// and returns error.InvalidSyntax. When the stream cannot be read it returns error.ReadFailed.
//
pub fn next_token(
    gpa: Allocator,
    tokenizer: *Tokenizer,
    diagnostic: *Diagnostic,
) TokenizeError!Token {
    assert(tokenizer.location.line >= 1);
    assert(tokenizer.buffer_index < tokenizer.text_buffers.len);

    var newline_before = false;
    if (tokenizer.is_at_start) {
        try __next_token_skip_hashbang(tokenizer, diagnostic);
        tokenizer.is_at_start = false;
    }
    try __next_token_skip_whitespace_and_comments(tokenizer, &newline_before, diagnostic);
    tokenizer.buffer_index = 1 - tokenizer.buffer_index;
    const text = &tokenizer.text_buffers[tokenizer.buffer_index];
    const raw = &tokenizer.raw_buffers[tokenizer.buffer_index];
    text.clearRetainingCapacity();
    raw.clearRetainingCapacity();

    var token: Token = .{
        .kind = .end_of_file,
        .location = tokenizer.location,
        .start = tokenizer.offset,
        .end = tokenizer.offset,
        .newline_before = newline_before,
        .keyword = .none,
        .is_escaped = false,
        .invalid_escape = false,
        .text = "",
        .raw = "",
    };
    const byte = try __peek_byte(tokenizer, 0) orelse {
        return token;
    };
    switch (byte) {
        '"', '\'' => {
            try __next_token_string_literal(gpa, tokenizer, text, diagnostic);
            token.kind = .string_literal;
            token.text = text.items;
        },
        '`' => {
            __advance_byte(tokenizer);
            const end = try __read_template_part(gpa, tokenizer, text, raw, &token, diagnostic);
            token.kind = .template_full;
            if (end == .template_middle) {
                token.kind = .template_head;
            }
        },
        '0'...'9' => {
            token.kind = try __next_token_number(gpa, tokenizer, text, diagnostic);
            token.text = text.items;
        },
        '#' => {
            __advance_byte(tokenizer);
            if (!try __is_at_identifier_start(tokenizer, diagnostic)) {
                return __fail(diagnostic, token.location, "Expected a name after `#`.");
            }
            token.is_escaped = try __read_identifier_name(gpa, tokenizer, text, diagnostic);
            token.kind = .private_name;
            token.text = text.items;
        },
        '.' => {
            const after = try __peek_byte(tokenizer, 1) orelse 0;
            if (std.ascii.isDigit(after)) {
                token.kind = try __next_token_number(gpa, tokenizer, text, diagnostic);
                token.text = text.items;
            } else {
                token.kind = try __next_token_punctuator(tokenizer, diagnostic);
            }
        },
        'a'...'z', 'A'...'Z', '$', '_', '\\', 0x80...0xFF => {
            if (!try __is_at_identifier_start(tokenizer, diagnostic)) {
                return __fail(
                    diagnostic,
                    token.location,
                    "This character starts no token of the language.",
                );
            }
            token.is_escaped = try __read_identifier_name(gpa, tokenizer, text, diagnostic);
            token.kind = .identifier;
            token.text = text.items;
            token.keyword = keyword_of(text.items);
        },
        '@' => {
            if (!tokenizer.reads_decorators) {
                return __fail(
                    diagnostic,
                    token.location,
                    "This character starts no token of the language.",
                );
            }
            __advance_byte(tokenizer);
            token.kind = .at;
        },
        else => {
            token.kind = try __next_token_punctuator(tokenizer, diagnostic);
        },
    }
    token.raw = raw.items;
    token.end = tokenizer.offset;
    assert(token.kind != .end_of_file);
    return token;
}

//
// Reads a regular expression literal from the `/` or `/=` token `token` the parser just read, when
// the parser expects an expression there, and returns it in place of `token` with its source text
// as `text`. Nothing after `token` may have been read. On a pattern that does not end on its line,
// a backslash before a line terminator, a flag outside `dgimsuyv`, a flag twice, or both `u` and
// `v`, it fills in `diagnostic` and returns error.InvalidSyntax.
//
pub fn rescan_regular_expression(
    gpa: Allocator,
    tokenizer: *Tokenizer,
    token: Token,
    diagnostic: *Diagnostic,
) TokenizeError!Token {
    assert(token.kind == .slash or token.kind == .slash_equal);

    const text = &tokenizer.text_buffers[tokenizer.buffer_index];
    text.clearRetainingCapacity();
    try text.append(gpa, '/');
    if (token.kind == .slash_equal) {
        try text.append(gpa, '=');
    }
    try __rescan_regular_expression_body(gpa, tokenizer, text, token.location, diagnostic);
    try __rescan_regular_expression_flags(gpa, tokenizer, text, diagnostic);
    if (try regexp_validator.check_literal(gpa, text.items)) |problem| {
        return __fail(diagnostic, token.location, problem.message);
    }
    var result = token;
    result.kind = .regular_expression;
    result.text = text.items;
    result.end = tokenizer.offset;
    assert(result.text.len >= 2);
    return result;
}

//
// Reads the pattern of a regular expression literal after its opening `/`, up to and including the
// closing `/`, into `text`. A line terminator or the end of the source before the closing `/` fills
// in `diagnostic` at `location`, the literal's start, and returns error.InvalidSyntax, as does a
// backslash before a line terminator, at the backslash.
//
pub fn __rescan_regular_expression_body(
    gpa: Allocator,
    tokenizer: *Tokenizer,
    text: *std.ArrayList(u8),
    location: SourceLocation,
    diagnostic: *Diagnostic,
) TokenizeError!void {
    assert(text.items.len >= 1);
    assert(text.items[0] == '/');

    const unterminated = "This regular expression has no closing `/`.";
    const backslash_message = "A backslash in a regular expression cannot stand before a line " ++
        "terminator.";
    var in_class = false;
    while (true) {
        try __take_run(gpa, tokenizer, __is_regular_expression_byte, text, null);
        const byte = try __peek_byte(tokenizer, 0) orelse {
            return __fail(diagnostic, location, unterminated);
        };
        switch (byte) {
            '\n', '\r' => {
                return __fail(diagnostic, location, unterminated);
            },
            '\\' => {
                const backslash_location = tokenizer.location;
                try __take_byte(gpa, tokenizer, text);
                const escaped = try __peek_byte(tokenizer, 0) orelse continue;
                if (escaped < 0x80) {
                    if (escaped == '\n' or escaped == '\r') {
                        return __fail(diagnostic, backslash_location, backslash_message);
                    }
                    try __take_byte(gpa, tokenizer, text);
                    continue;
                }
                const character = try __peek_character(tokenizer, diagnostic);
                if (__is_line_terminator_code_point(character.code_point)) {
                    return __fail(diagnostic, backslash_location, backslash_message);
                }
                try __take_character(gpa, tokenizer, character, text);
            },
            '[' => {
                in_class = true;
                try __take_byte(gpa, tokenizer, text);
            },
            ']' => {
                in_class = false;
                try __take_byte(gpa, tokenizer, text);
            },
            '/' => {
                try __take_byte(gpa, tokenizer, text);
                if (!in_class) {
                    return;
                }
            },
            else => {
                assert(byte >= 0x80);
                const character = try __peek_character(tokenizer, diagnostic);
                if (__is_line_terminator_code_point(character.code_point)) {
                    return __fail(diagnostic, location, unterminated);
                }
                try __take_character(gpa, tokenizer, character, text);
            },
        }
    }
}

//
// Reads the flags after the closing `/` of a regular expression literal into `text`. A flag
// outside `dgimsuyv`, a flag written as an escape, a flag twice, or both `u` and `v` fills in
// `diagnostic` and returns error.InvalidSyntax.
//
pub fn __rescan_regular_expression_flags(
    gpa: Allocator,
    tokenizer: *Tokenizer,
    text: *std.ArrayList(u8),
    diagnostic: *Diagnostic,
) TokenizeError!void {
    assert(text.items.len >= 2);

    const flags = "dgimsuyv";
    const invalid = "This regular expression flag is invalid.";
    var seen: [flags.len]bool = @splat(false);
    const location = tokenizer.location;
    while (try __peek_byte(tokenizer, 0)) |byte| {
        if (byte == '\\') {
            return __fail(
                diagnostic,
                tokenizer.location,
                "A regular expression flag cannot be written as an escape.",
            );
        }
        if (byte >= 0x80) {
            const character = try __peek_character(tokenizer, diagnostic);
            if (__is_whitespace_code_point(character.code_point)) {
                break;
            }
            if (__is_line_terminator_code_point(character.code_point)) {
                break;
            }
            return __fail(diagnostic, tokenizer.location, invalid);
        }
        if (!__is_identifier_part_ascii_byte(byte)) {
            break;
        }
        const index = std.mem.indexOfScalar(u8, flags, byte) orelse {
            return __fail(diagnostic, tokenizer.location, invalid);
        };
        if (seen[index]) {
            return __fail(
                diagnostic,
                tokenizer.location,
                "This regular expression flag is repeated.",
            );
        }
        seen[index] = true;
        try __take_byte(gpa, tokenizer, text);
    }
    const unicode_index = comptime std.mem.indexOfScalar(u8, flags, 'u').?;
    const unicode_sets_index = comptime std.mem.indexOfScalar(u8, flags, 'v').?;
    if (seen[unicode_index] and seen[unicode_sets_index]) {
        return __fail(
            diagnostic,
            location,
            "A regular expression cannot have both the `u` and `v` flags.",
        );
    }
}

//
// Reads the rest of a template from the `}` token `token` the parser just read at the end of a
// substitution, and returns a template_middle, which ends at the next `${`, or a template_tail,
// which ends at the closing backtick, in place of `token`. Nothing after `token` may have been
// read.
//
pub fn rescan_template_continuation(
    gpa: Allocator,
    tokenizer: *Tokenizer,
    token: Token,
    diagnostic: *Diagnostic,
) TokenizeError!Token {
    assert(token.kind == .right_brace);

    const text = &tokenizer.text_buffers[tokenizer.buffer_index];
    const raw = &tokenizer.raw_buffers[tokenizer.buffer_index];
    text.clearRetainingCapacity();
    raw.clearRetainingCapacity();
    var result = token;
    result.kind = try __read_template_part(gpa, tokenizer, text, raw, &result, diagnostic);
    result.end = tokenizer.offset;
    assert(result.kind == .template_middle or result.kind == .template_tail);
    return result;
}

//
// Whether the bytes after a `<` are the type parameters of an arrow function and no JSX element,
// without reading past any of them. TypeScript's rule: a name, after `const` or not, and then a
// `,`, an `=`, or `extends` before anything but `=`, `>` or `/`, where `extends` would be an
// attribute.
//
pub fn is_jsx_type_parameters(tokenizer: *Tokenizer) error{ReadFailed}!bool {
    assert(tokenizer.reads_jsx);

    var offset: u32 = 0;
    var name = try __is_jsx_type_parameters_word(tokenizer, &offset);
    if (name == .@"const") {
        name = try __is_jsx_type_parameters_word(tokenizer, &offset);
    }
    if (name == .none) {
        return false;
    }
    const second = try __is_jsx_type_parameters_word(tokenizer, &offset);
    if (second == .extends) {
        const after = try __is_jsx_type_parameters_byte(tokenizer, &offset) orelse return false;
        return after != '=' and after != '>' and after != '/';
    }
    if (second != .none) {
        return false;
    }
    const after = try __is_jsx_type_parameters_byte(tokenizer, &offset) orelse return false;
    if (after == '=') {
        const next = try __peek_jsx_byte_at(tokenizer, offset + 1) orelse return false;
        return next != '=' and next != '>';
    }
    return after == ',';
}

//
// What a word is_jsx_type_parameters reads can be.
//
pub const JsxTypeParameterWord = enum {
    none,
    @"const",
    extends,
    other,
};

//
// Reads the word after the spaces and comments at `offset`, and moves `offset` past it. Without a
// word there, it returns none and leaves `offset` after the spaces.
//
pub fn __is_jsx_type_parameters_word(
    tokenizer: *Tokenizer,
    offset: *u32,
) error{ReadFailed}!JsxTypeParameterWord {
    const first = try __is_jsx_type_parameters_byte(tokenizer, offset) orelse return .none;
    if (std.ascii.isDigit(first)) {
        return .none;
    }
    const start = offset.*;
    while (try __peek_jsx_byte_at(tokenizer, offset.*)) |byte| {
        const is_word = std.ascii.isAlphanumeric(byte) or byte == '_' or byte == '$' or
            byte == '\\' or byte >= 0x80;
        if (!is_word) {
            break;
        }
        offset.* += 1;
    }
    if (offset.* == start) {
        return .none;
    }
    const word = tokenizer.reader.buffered()[start..offset.*];
    if (std.mem.eql(u8, word, "const")) {
        return .@"const";
    }
    return if (std.mem.eql(u8, word, "extends")) .extends else .other;
}

//
// Moves `offset` past spaces and comments and returns the byte there, or null at the end.
//
pub fn __is_jsx_type_parameters_byte(
    tokenizer: *Tokenizer,
    offset: *u32,
) error{ReadFailed}!?u8 {
    while (try __peek_jsx_byte_at(tokenizer, offset.*)) |byte| {
        if (std.ascii.isWhitespace(byte)) {
            offset.* += 1;
            continue;
        }
        const next = if (byte == '/') try __peek_jsx_byte_at(tokenizer, offset.* + 1) else null;
        if (next == null or (next.? != '/' and next.? != '*')) {
            return byte;
        }
        const is_line = next.? == '/';
        offset.* += 2;
        while (try __peek_jsx_byte_at(tokenizer, offset.*)) |inside| {
            offset.* += 1;
            if (is_line) {
                if (inside == '\n') break;
            } else if (inside == '*' and try __peek_jsx_byte_at(tokenizer, offset.*) == '/') {
                offset.* += 1;
                break;
            }
        }
    }
    return null;
}

//
// Returns the byte `offset` bytes ahead, or null past the end of the source or of what the
// reader's buffer can hold, where is_jsx_type_parameters gives up and an element is read.
//
pub fn __peek_jsx_byte_at(tokenizer: *Tokenizer, offset: u32) error{ReadFailed}!?u8 {
    if (offset >= tokenizer.reader.buffer.len) {
        return null;
    }
    return __peek_byte(tokenizer, offset);
}

//
// Skips the whitespace and line terminators between the parts of a JSX element, reading the source
// a byte at a time, as the TypeScript parser does inside a tag.
//
pub fn skip_jsx_whitespace(tokenizer: *Tokenizer) error{ReadFailed}!void {
    assert(tokenizer.reads_jsx);

    while (try __peek_byte(tokenizer, 0)) |byte| {
        if (__is_jsx_space_byte(byte)) {
            __advance_byte(tokenizer);
        } else if (byte == '\n' or byte == '\r') {
            try __advance_line_terminator(tokenizer);
        } else {
            break;
        }
    }
    assert(tokenizer.location.column >= 1);
}

//
// Skips whitespace and returns the next byte of a JSX element without reading past it, or null
// at the end of the source.
//
pub fn peek_jsx_byte(tokenizer: *Tokenizer) error{ReadFailed}!?u8 {
    try skip_jsx_whitespace(tokenizer);
    const byte = try __peek_byte(tokenizer, 0);
    assert(byte == null or tokenizer.reader.buffered().len > 0);
    return byte;
}

//
// Skips whitespace and moves past the next byte, which must be `byte`, the `<`, `/`, `>`, `=`, `{`
// or `}` of a JSX element. Any other byte fills in `diagnostic` with `message` and returns
// error.InvalidSyntax.
//
pub fn take_jsx_byte(
    tokenizer: *Tokenizer,
    byte: u8,
    diagnostic: *Diagnostic,
    message: []const u8,
) TokenizeError!void {
    assert(byte != '\n' and byte != '\r');
    assert(message.len > 0);

    if (try peek_jsx_byte(tokenizer) != byte) {
        return __fail(diagnostic, tokenizer.location, message);
    }
    __advance_byte(tokenizer);
}

//
// Skips whitespace and reads a JSX element or attribute name, such as `div`, `my-element`, `a.b`
// or `svg:rect`, returning its bytes, which stay until the next token or name is read. A byte that
// starts no name fills in `diagnostic` and returns error.InvalidSyntax.
//
pub fn read_jsx_name(
    gpa: Allocator,
    tokenizer: *Tokenizer,
    diagnostic: *Diagnostic,
) TokenizeError![]const u8 {
    const text = &tokenizer.text_buffers[tokenizer.buffer_index];
    text.clearRetainingCapacity();
    const first = try peek_jsx_byte(tokenizer) orelse 0;
    if (!std.ascii.isAlphabetic(first) and first != '$' and first != '_') {
        return __fail(diagnostic, tokenizer.location, "Expected a JSX name here.");
    }
    while (try __peek_byte(tokenizer, 0)) |byte| {
        if (!__is_jsx_name_byte(byte)) {
            break;
        }
        try __take_byte(gpa, tokenizer, text);
    }
    assert(text.items.len > 0);
    return text.items;
}

//
// Skips whitespace and reads a JSX attribute's string in `"` or `'` quotes, which has no escapes
// and can span lines, returning the bytes between the quotes, which stay until the next token or
// name is read. A string with no closing quote fills in `diagnostic` and returns
// error.InvalidSyntax.
//
pub fn read_jsx_string(
    gpa: Allocator,
    tokenizer: *Tokenizer,
    diagnostic: *Diagnostic,
) TokenizeError![]const u8 {
    const text = &tokenizer.text_buffers[tokenizer.buffer_index];
    text.clearRetainingCapacity();
    const location = tokenizer.location;
    const quote = try peek_jsx_byte(tokenizer) orelse 0;
    assert(quote == '"' or quote == '\'');
    __advance_byte(tokenizer);
    while (true) {
        const byte = try __peek_byte(tokenizer, 0) orelse {
            return __fail(diagnostic, location, "This JSX string has no closing quote.");
        };
        if (byte == quote) {
            __advance_byte(tokenizer);
            return text.items;
        }
        try __take_jsx_text_byte(gpa, tokenizer, text, diagnostic);
    }
}

//
// Reads the text of a JSX element up to the next `{` or `<`, as it stands in the source with its
// whitespace and line breaks, returning its bytes, which stay until the next token or name is
// read. Text that runs to the end of the source fills in `diagnostic` and returns
// error.InvalidSyntax.
//
pub fn read_jsx_text(
    gpa: Allocator,
    tokenizer: *Tokenizer,
    diagnostic: *Diagnostic,
) TokenizeError![]const u8 {
    assert(tokenizer.reads_jsx);

    const text = &tokenizer.text_buffers[tokenizer.buffer_index];
    text.clearRetainingCapacity();
    while (true) {
        const byte = try __peek_byte(tokenizer, 0) orelse {
            return __fail(diagnostic, tokenizer.location, "This JSX element has no closing tag.");
        };
        if (byte == '{' or byte == '<') {
            return text.items;
        }
        try __take_jsx_text_byte(gpa, tokenizer, text, diagnostic);
    }
}

//
// Appends the next character of JSX text or a JSX string to `text` and moves past it, keeping a
// line break as `\n` and counting its line.
//
pub fn __take_jsx_text_byte(
    gpa: Allocator,
    tokenizer: *Tokenizer,
    text: *std.ArrayList(u8),
    diagnostic: *Diagnostic,
) TokenizeError!void {
    const byte = (try __peek_byte(tokenizer, 0)).?;
    if (byte == '\n' or byte == '\r') {
        try __advance_line_terminator(tokenizer);
        try text.append(gpa, '\n');
        return;
    }
    if (byte < 0x80) {
        try __take_byte(gpa, tokenizer, text);
        return;
    }
    const character = try __peek_character(tokenizer, diagnostic);
    if (__is_line_terminator_code_point(character.code_point)) {
        try text.appendSlice(gpa, tokenizer.reader.buffered()[0..character.length]);
        try __advance_line_terminator(tokenizer);
        return;
    }
    try __take_character(gpa, tokenizer, character, text);
    assert(text.items.len > 0);
}

//
// Returns the keyword `name` spells, or none.
//
pub fn keyword_of(name: []const u8) Keyword {
    if (name.len < 2 or name.len > 10) {
        return .none;
    }
    const keyword = std.meta.stringToEnum(Keyword, name) orelse return .none;
    assert(keyword != .none or std.mem.eql(u8, name, "none"));
    return keyword;
}

//
// Fills in `diagnostic` with `message` at `location` and returns error.InvalidSyntax, so every
// syntax error is reported the same way.
//
pub fn __fail(
    diagnostic: *Diagnostic,
    location: SourceLocation,
    message: []const u8,
) SyntaxError {
    assert(message.len > 0);
    assert(location.line >= 1);

    diagnostic.* = .{
        .location = location,
        .message = message,
    };
    return error.InvalidSyntax;
}

//
// Returns the byte `offset` bytes after the next one without reading past it, or null when the
// source ends first.
//
pub fn __peek_byte(tokenizer: *Tokenizer, offset: u32) error{ReadFailed}!?u8 {
    assert(offset < tokenizer.reader.buffer.len);

    tokenizer.reader.fill(offset + 1) catch |err| switch (err) {
        error.EndOfStream => {
            assert(tokenizer.reader.buffered().len <= offset);
            return null;
        },
        error.ReadFailed => return error.ReadFailed,
    };
    return tokenizer.reader.buffered()[offset];
}

//
// Moves past the next byte, which must not be a line terminator, and counts it in the column.
//
pub fn __advance_byte(tokenizer: *Tokenizer) void {
    assert(tokenizer.reader.buffered().len > 0);
    assert(tokenizer.reader.buffered()[0] != '\n');

    tokenizer.reader.toss(1);
    tokenizer.location.column += 1;
    tokenizer.offset += 1;
}

//
// Moves past the next `count` bytes, which a peek has already buffered and which hold no line
// terminator, and counts them in the column.
//
pub fn __advance_bytes(tokenizer: *Tokenizer, count: u32) void {
    assert(count > 0);
    assert(tokenizer.reader.buffered().len >= count);

    tokenizer.reader.toss(count);
    tokenizer.location.column += count;
    tokenizer.offset += count;
}

//
// Appends the next byte to `text`, when there is a `text`, and moves past it, so the readers of
// escapes and regular expressions can keep the source text of what they read.
//
pub fn __take_byte(
    gpa: Allocator,
    tokenizer: *Tokenizer,
    text: ?*std.ArrayList(u8),
) Allocator.Error!void {
    assert(tokenizer.reader.buffered().len > 0);

    if (text) |list| {
        try list.append(gpa, tokenizer.reader.buffered()[0]);
    }
    __advance_byte(tokenizer);
}

//
// Appends `character`, the next character, which is no line terminator, to `text` as its UTF-8
// bytes, when there is a `text`, and moves past it.
//
pub fn __take_character(
    gpa: Allocator,
    tokenizer: *Tokenizer,
    character: Character,
    text: ?*std.ArrayList(u8),
) Allocator.Error!void {
    assert(!__is_line_terminator_code_point(character.code_point));
    assert(tokenizer.reader.buffered().len >= character.length);

    if (text) |list| {
        try list.appendSlice(gpa, tokenizer.reader.buffered()[0..character.length]);
    }
    __advance_bytes(tokenizer, character.length);
}

//
// Moves past the line terminator that starts at the next byte: a line feed, a carriage return, a
// carriage return and line feed together, or U+2028 or U+2029, and counts one line.
//
pub fn __advance_line_terminator(tokenizer: *Tokenizer) error{ReadFailed}!void {
    const byte = (try __peek_byte(tokenizer, 0)).?;
    const line = tokenizer.location.line;
    if (byte == '\r') {
        tokenizer.reader.toss(1);
        tokenizer.offset += 1;
        if (try __peek_byte(tokenizer, 0) == '\n') {
            tokenizer.reader.toss(1);
            tokenizer.offset += 1;
        }
    } else if (byte == '\n') {
        tokenizer.reader.toss(1);
        tokenizer.offset += 1;
    } else {
        assert(byte == 0xE2);
        assert(try __peek_byte(tokenizer, 2) != null);
        tokenizer.reader.toss(3);
        tokenizer.offset += 3;
    }
    tokenizer.location.line = line + 1;
    tokenizer.location.column = 1;
}

//
// One character of the source outside ASCII: its code point and the count of its UTF-8 bytes, so
// the tokenizer can check what it is and then copy or skip its bytes.
//
pub const Character = struct {
    //
    // The code point the bytes encode.
    //
    code_point: u21,

    //
    // How many bytes encode it: 2, 3 or 4.
    //
    length: u3,
};

//
// Decodes the character outside ASCII whose first byte is the next byte, without moving past it.
// Bytes that are not valid UTF-8, including an encoded surrogate, fill in `diagnostic` and return
// error.InvalidSyntax, because the source is read as UTF-8.
//
pub fn __peek_character(tokenizer: *Tokenizer, diagnostic: *Diagnostic) TokenizeError!Character {
    const first = (try __peek_byte(tokenizer, 0)).?;
    assert(first >= 0x80);

    const invalid = "This byte does not start a valid UTF-8 character.";
    const length = std.unicode.utf8ByteSequenceLength(first) catch {
        return __fail(diagnostic, tokenizer.location, invalid);
    };
    var bytes: [4]u8 = @splat(0);
    for (0..length) |index| {
        bytes[index] = try __peek_byte(tokenizer, @intCast(index)) orelse {
            return __fail(diagnostic, tokenizer.location, invalid);
        };
    }
    const code_point = std.unicode.utf8Decode(bytes[0..length]) catch {
        return __fail(diagnostic, tokenizer.location, invalid);
    };
    assert(length >= 2);
    assert(code_point >= 0x80);
    return .{
        .code_point = code_point,
        .length = length,
    };
}

//
// Returns whether `code_point` is whitespace between tokens: tab, vertical tab, form feed, space,
// the no-break space, the byte order mark or another Unicode space separator.
//
pub fn __is_whitespace_code_point(code_point: u21) bool {
    const result = switch (code_point) {
        0x09, 0x0B, 0x0C, 0x20, 0xA0, 0x1680, 0x2000...0x200A => true,
        0x202F, 0x205F, 0x3000, 0xFEFF => true,
        else => false,
    };
    assert(!result or code_point != '\n');
    return result;
}

//
// Returns whether `code_point` is a line terminator: a line feed, a carriage return, U+2028 or
// U+2029.
//
pub fn __is_line_terminator_code_point(code_point: u21) bool {
    const result = code_point == '\n' or code_point == '\r' or code_point == 0x2028 or
        code_point == 0x2029;
    assert(!result or !__is_whitespace_code_point(code_point));
    return result;
}

//
// Skips a `#!` line at the very start of the source, as a script run with a shebang line has. A
// `#!` anywhere else is no comment.
//
pub fn __next_token_skip_hashbang(
    tokenizer: *Tokenizer,
    diagnostic: *Diagnostic,
) TokenizeError!void {
    assert(tokenizer.is_at_start);
    assert(tokenizer.location.line == 1);
    assert(tokenizer.location.column == 1);

    if (try __peek_byte(tokenizer, 0) != '#' or try __peek_byte(tokenizer, 1) != '!') {
        return;
    }
    try __skip_single_line_comment(tokenizer, diagnostic);
}

//
// Skips a `//` comment or a `#!` line, whose first byte is the next byte, up to the line
// terminator that ends it, which it leaves, or the end of the source. It takes ASCII bytes a whole
// buffered run at a time.
//
pub fn __skip_single_line_comment(
    tokenizer: *Tokenizer,
    diagnostic: *Diagnostic,
) TokenizeError!void {
    assert(tokenizer.reader.buffered().len >= 2);

    while (true) {
        try __skip_run(tokenizer, __is_single_line_comment_byte);
        const byte = try __peek_byte(tokenizer, 0) orelse return;
        if (byte == '\n' or byte == '\r') {
            return;
        }
        const character = try __peek_character(tokenizer, diagnostic);
        if (__is_line_terminator_code_point(character.code_point)) {
            return;
        }
        __advance_bytes(tokenizer, character.length);
    }
}

//
// Skips the whitespace and comments before the next token and sets `newline_before` when a line
// terminator is among them. A `/*` comment with no `*/` or bytes that are not UTF-8 fill in
// `diagnostic` and return error.InvalidSyntax.
//
pub fn __next_token_skip_whitespace_and_comments(
    tokenizer: *Tokenizer,
    newline_before: *bool,
    diagnostic: *Diagnostic,
) TokenizeError!void {
    assert(tokenizer.location.column >= 1);

    while (true) {
        try __skip_ascii_whitespace_run(tokenizer, newline_before);
        const byte = try __peek_byte(tokenizer, 0) orelse return;
        if (byte == '\r') {
            try __advance_line_terminator(tokenizer);
            newline_before.* = true;
            continue;
        }
        if (byte == '/') {
            const after = try __peek_byte(tokenizer, 1);
            if (after == '/') {
                try __skip_single_line_comment(tokenizer, diagnostic);
                continue;
            }
            if (after == '*') {
                try __skip_block_comment(tokenizer, newline_before, diagnostic);
                continue;
            }
            return;
        }
        if (byte < 0x80) {
            return;
        }
        const character = try __peek_character(tokenizer, diagnostic);
        if (__is_line_terminator_code_point(character.code_point)) {
            try __advance_line_terminator(tokenizer);
            newline_before.* = true;
            continue;
        }
        if (!__is_whitespace_code_point(character.code_point)) {
            return;
        }
        __advance_bytes(tokenizer, character.length);
    }
}

//
// Skips spaces, tabs, vertical tabs, form feeds and line feeds a whole buffered run at a time,
// because a file can hold far more whitespace than anything else, and sets `newline_before` when a
// line feed is among them.
//
pub fn __skip_ascii_whitespace_run(
    tokenizer: *Tokenizer,
    newline_before: *bool,
) error{ReadFailed}!void {
    assert(tokenizer.location.line >= 1);

    while (true) {
        const bytes = tokenizer.reader.buffered();
        if (bytes.len == 0) {
            tokenizer.reader.fillMore() catch |err| switch (err) {
                error.EndOfStream => return,
                error.ReadFailed => return error.ReadFailed,
            };
            continue;
        }
        var count: usize = 0;
        var column = tokenizer.location.column;
        for (bytes) |byte| {
            switch (byte) {
                ' ', '\t', 0x0B, 0x0C => {
                    column += 1;
                },
                '\n' => {
                    tokenizer.location.line += 1;
                    column = 1;
                    newline_before.* = true;
                },
                else => {
                    break;
                },
            }
            count += 1;
        }
        assert(count <= bytes.len);
        tokenizer.location.column = column;
        tokenizer.reader.toss(count);
        tokenizer.offset += @intCast(count);
        if (count < bytes.len) {
            return;
        }
    }
}

//
// Skips a `/*` comment up to and including its `*/`, and sets `newline_before` when it holds a
// line terminator. A comment with no `*/` fills in `diagnostic` and returns error.InvalidSyntax.
//
pub fn __skip_block_comment(
    tokenizer: *Tokenizer,
    newline_before: *bool,
    diagnostic: *Diagnostic,
) TokenizeError!void {
    assert(tokenizer.reader.buffered().len >= 2);

    const location = tokenizer.location;
    __advance_bytes(tokenizer, 2);
    while (true) {
        if (tokenizer.reads_jsx) {
            try __skip_run(tokenizer, __is_jsx_comment_byte);
        } else {
            try __skip_run(tokenizer, __is_block_comment_byte);
        }
        const byte = try __peek_byte(tokenizer, 0) orelse {
            return __fail(diagnostic, location, "This comment has no closing `*/`.");
        };
        if (byte == '@') {
            __advance_byte(tokenizer);
            try __skip_block_comment_jsx_pragma(tokenizer);
            continue;
        }
        if (byte == '*') {
            __advance_byte(tokenizer);
            if (try __peek_byte(tokenizer, 0) == '/') {
                __advance_byte(tokenizer);
                return;
            }
            continue;
        }
        if (byte == '\n' or byte == '\r') {
            try __advance_line_terminator(tokenizer);
            newline_before.* = true;
            continue;
        }
        const character = try __peek_character(tokenizer, diagnostic);
        if (__is_line_terminator_code_point(character.code_point)) {
            try __advance_line_terminator(tokenizer);
            newline_before.* = true;
            continue;
        }
        __advance_bytes(tokenizer, character.length);
    }
}

//
// Reads the factory name of a `@jsx name` pragma, after its `@`, into jsx_factory, as TypeScript
// does for a .tsx file. Anything else after `@`, such as `@jsxFrag` or `@param`, it leaves for the
// comment to skip.
//
pub fn __skip_block_comment_jsx_pragma(tokenizer: *Tokenizer) error{ReadFailed}!void {
    assert(tokenizer.reader.buffer.len >= 4);

    for ("jsx", 0..) |expected, offset| {
        if (try __peek_byte(tokenizer, @intCast(offset)) != expected) {
            return;
        }
    }
    const separator = try __peek_byte(tokenizer, 3) orelse return;
    if (separator != ' ' and separator != '\t') {
        return;
    }
    __advance_bytes(tokenizer, 3);
    try __skip_run(tokenizer, __is_jsx_space_byte);
    var length: u8 = 0;
    while (try __peek_byte(tokenizer, 0)) |byte| {
        if (!__is_jsx_factory_byte(byte) or length == jsx_factory_capacity) {
            break;
        }
        tokenizer.jsx_factory[length] = byte;
        length += 1;
        __advance_byte(tokenizer);
    }
    tokenizer.jsx_factory_length = length;
    assert(tokenizer.jsx_factory_length <= jsx_factory_capacity);
}

//
// Returns the bytes at the front of the read buffer for which `is_run_byte` holds, reading more
// first when the buffer is empty, so whitespace, names, strings, templates and comments are taken a
// whole buffered run at a time. It returns an empty run at the end of the source or when the next
// byte is not a run byte. `is_run_byte` must refuse every line terminator byte and every byte
// outside ASCII, because a run counts each byte as one column.
//
pub fn __peek_run(
    tokenizer: *Tokenizer,
    comptime is_run_byte: fn (byte: u8) bool,
) error{ReadFailed}![]const u8 {
    comptime assert(!is_run_byte('\n') and !is_run_byte('\r') and !is_run_byte(0x80));

    // A reader may fill no bytes at once, as the FramedReader does where it moves from the
    // text before a module to the module's own text, so it fills until a byte is there or
    // the source ends: an empty run must mean the next byte is not a run byte.
    while (tokenizer.reader.buffered().len == 0) {
        tokenizer.reader.fillMore() catch |err| switch (err) {
            error.EndOfStream => return "",
            error.ReadFailed => return error.ReadFailed,
        };
    }
    const bytes = tokenizer.reader.buffered();
    var count: usize = 0;
    while (count < bytes.len and is_run_byte(bytes[count])) {
        count += 1;
    }
    assert(count <= bytes.len);
    return bytes[0..count];
}

//
// Moves past the bytes for which `is_run_byte` holds, a whole buffered run at a time, up to the
// first byte for which it does not hold or the end of the source.
//
pub fn __skip_run(
    tokenizer: *Tokenizer,
    comptime is_run_byte: fn (byte: u8) bool,
) error{ReadFailed}!void {
    assert(tokenizer.location.column >= 1);

    while (true) {
        const run = try __peek_run(tokenizer, is_run_byte);
        if (run.len == 0) {
            return;
        }
        __advance_bytes(tokenizer, @intCast(run.len));
    }
}

//
// Appends the bytes for which `is_run_byte` holds to `text`, and to `raw` when given, a whole
// buffered run at a time, and moves past them, up to the first byte for which it does not hold or
// the end of the source.
//
pub fn __take_run(
    gpa: Allocator,
    tokenizer: *Tokenizer,
    comptime is_run_byte: fn (byte: u8) bool,
    text: *std.ArrayList(u8),
    raw: ?*std.ArrayList(u8),
) TokenizeError!void {
    assert(tokenizer.location.column >= 1);

    while (true) {
        const run = try __peek_run(tokenizer, is_run_byte);
        if (run.len == 0) {
            return;
        }
        try text.appendSlice(gpa, run);
        if (raw) |list| {
            try list.appendSlice(gpa, run);
        }
        __advance_bytes(tokenizer, @intCast(run.len));
    }
}

//
// Returns whether `byte` continues a `//` comment in a run: any ASCII byte but a line feed or a
// carriage return.
//
pub fn __is_single_line_comment_byte(byte: u8) bool {
    return byte < 0x80 and byte != '\n' and byte != '\r';
}

//
// Returns whether `byte` continues a `/*` comment in a run: any ASCII byte but `*`, which may
// start its end, a line feed or a carriage return.
//
pub fn __is_block_comment_byte(byte: u8) bool {
    return byte < 0x80 and byte != '*' and byte != '\n' and byte != '\r';
}

//
// Returns whether `byte` continues a block comment in a run in a .tsx file, which stops at `@` too,
// so a `@jsx` pragma can be read.
//
pub fn __is_jsx_comment_byte(byte: u8) bool {
    return __is_block_comment_byte(byte) and byte != '@';
}

//
// Returns whether `byte` is a space or a tab, the whitespace JSX skips on one line.
//
pub fn __is_jsx_space_byte(byte: u8) bool {
    return byte == ' ' or byte == '\t';
}

//
// Returns whether `byte` can be part of the factory name of a `@jsx` pragma: a name, or names
// joined by dots.
//
pub fn __is_jsx_factory_byte(byte: u8) bool {
    return byte == '.' or __is_identifier_part_ascii_byte(byte);
}

//
// Returns whether `byte` can be part of a JSX element or attribute name: an identifier byte, a
// `-`, or the `.` and `:` that join names.
//
pub fn __is_jsx_name_byte(byte: u8) bool {
    return byte == '-' or byte == '.' or byte == ':' or __is_identifier_part_ascii_byte(byte);
}

//
// Returns whether `byte` continues a string literal in `"` quotes in a run: any ASCII byte but the
// quote, a backslash, a line feed or a carriage return.
//
pub fn __is_double_quoted_string_byte(byte: u8) bool {
    return byte < 0x80 and byte != '"' and byte != '\\' and byte != '\n' and byte != '\r';
}

//
// Returns whether `byte` continues a string literal in `'` quotes in a run: any ASCII byte but the
// quote, a backslash, a line feed or a carriage return.
//
pub fn __is_single_quoted_string_byte(byte: u8) bool {
    return byte < 0x80 and byte != '\'' and byte != '\\' and byte != '\n' and byte != '\r';
}

//
// Returns whether `byte` continues a template part in a run: any ASCII byte but a backtick, `$`,
// which may start a substitution, a backslash, a line feed or a carriage return.
//
pub fn __is_template_byte(byte: u8) bool {
    return byte < 0x80 and byte != '`' and byte != '$' and byte != '\\' and byte != '\n' and
        byte != '\r';
}

//
// Returns whether `byte` continues the pattern of a regular expression in a run: any ASCII byte
// but a backslash, `[`, `]`, `/`, a line feed or a carriage return.
//
pub fn __is_regular_expression_byte(byte: u8) bool {
    return byte < 0x80 and byte != '\\' and byte != '[' and byte != ']' and byte != '/' and
        byte != '\n' and byte != '\r';
}

//
// Returns whether `byte` is an ASCII byte that can be in an identifier name after its start: a
// letter, a digit, `$` or `_`.
//
pub fn __is_identifier_part_ascii_byte(byte: u8) bool {
    const result = std.ascii.isAlphanumeric(byte) or byte == '$' or byte == '_';
    assert(!result or byte < 0x80);
    return result;
}

//
// Returns whether the next character can start an identifier name: an ASCII letter, `$`, `_`, a
// backslash, which must start a `\u` escape, or a character outside ASCII that is not whitespace,
// a line terminator, U+200C or U+200D. Bytes that are not UTF-8 fill in `diagnostic` and return
// error.InvalidSyntax.
//
pub fn __is_at_identifier_start(tokenizer: *Tokenizer, diagnostic: *Diagnostic) TokenizeError!bool {
    const byte = try __peek_byte(tokenizer, 0) orelse return false;
    if (byte < 0x80) {
        const result = std.ascii.isAlphabetic(byte) or byte == '$' or byte == '_' or byte == '\\';
        return result;
    }
    const character = try __peek_character(tokenizer, diagnostic);
    return __is_identifier_code_point(character.code_point, true);
}

//
// Reads an identifier name, whose first character can start one, into `text`, applying its `\u`
// escapes, and returns whether it had one. It stops at the first character that cannot continue
// the name. A backslash with no `u`, a broken escape, an escape that stands for a character the
// name cannot hold there, or bytes that are not UTF-8 fill in `diagnostic` and return
// error.InvalidSyntax.
//
pub fn __read_identifier_name(
    gpa: Allocator,
    tokenizer: *Tokenizer,
    text: *std.ArrayList(u8),
    diagnostic: *Diagnostic,
) TokenizeError!bool {
    assert(text.items.len == 0);

    var is_escaped = false;
    while (true) {
        try __take_run(gpa, tokenizer, __is_identifier_part_ascii_byte, text, null);
        const byte = try __peek_byte(tokenizer, 0) orelse break;
        if (byte == '\\') {
            const location = tokenizer.location;
            __advance_byte(tokenizer);
            if (try __peek_byte(tokenizer, 0) != 'u') {
                return __fail(
                    diagnostic,
                    location,
                    "A backslash in a name must start a `\\u` escape.",
                );
            }
            __advance_byte(tokenizer);
            const code_point = try __read_unicode_escape(gpa, tokenizer, null) orelse {
                return __fail(diagnostic, location, "This `\\u` escape is invalid.");
            };
            if (!__is_identifier_code_point(code_point, text.items.len == 0)) {
                return __fail(
                    diagnostic,
                    location,
                    "This escape stands for a character that a name cannot hold here.",
                );
            }
            try __append_code_point(gpa, text, code_point);
            is_escaped = true;
            continue;
        }
        if (byte < 0x80) {
            break;
        }
        const character = try __peek_character(tokenizer, diagnostic);
        if (!__is_identifier_code_point(character.code_point, text.items.len == 0)) {
            break;
        }
        try __take_character(gpa, tokenizer, character, text);
    }
    assert(text.items.len > 0);
    return is_escaped;
}

//
// Returns whether `code_point` can be in a name, at its start when `is_start`. In ASCII these are
// the letters, `$` and `_`, and the digits after the start. Outside ASCII they are the Unicode
// ID_Start characters, and after the start the ID_Continue characters, U+200C and U+200D.
//
pub fn __is_identifier_code_point(code_point: u21, is_start: bool) bool {
    if (code_point < 0x80) {
        const byte: u8 = @intCast(code_point);
        if (is_start) {
            return std.ascii.isAlphabetic(byte) or byte == '$' or byte == '_';
        }
        return __is_identifier_part_ascii_byte(byte);
    }
    if (is_start) {
        return unicode_identifiers.is_id_start(code_point);
    }
    if (code_point == 0x200C or code_point == 0x200D) {
        return true;
    }
    return unicode_identifiers.is_id_continue(code_point);
}

//
// Reads the hex digits of a `\u` escape after the `u`: four of them, or one or more in braces up to
// 10FFFF. Returns the code point, or null when the escape is broken, having read as far as it is
// valid. It appends the source text it reads to `raw` when given.
//
pub fn __read_unicode_escape(
    gpa: Allocator,
    tokenizer: *Tokenizer,
    raw: ?*std.ArrayList(u8),
) TokenizeError!?u21 {
    assert(tokenizer.location.column > 2);

    var value: u32 = 0;
    if (try __peek_byte(tokenizer, 0) == '{') {
        try __take_byte(gpa, tokenizer, raw);
        var count: u32 = 0;
        while (try __peek_byte(tokenizer, 0)) |byte| {
            const digit = std.fmt.charToDigit(byte, 16) catch break;
            value = value * 16 + digit;
            if (value > 0x10FFFF) {
                return null;
            }
            count += 1;
            try __take_byte(gpa, tokenizer, raw);
        }
        if (count == 0 or try __peek_byte(tokenizer, 0) != '}') {
            return null;
        }
        try __take_byte(gpa, tokenizer, raw);
        return @intCast(value);
    }
    for (0..4) |_| {
        const byte = try __peek_byte(tokenizer, 0) orelse return null;
        const digit = std.fmt.charToDigit(byte, 16) catch return null;
        value = value * 16 + digit;
        try __take_byte(gpa, tokenizer, raw);
    }
    assert(value <= 0xFFFF);
    return @intCast(value);
}

//
// Appends `code_point` to `text` as WTF-8. A low surrogate right after a high surrogate in
// `text` joins it into the one character the pair stands for, as JavaScript reads them.
//
pub fn __append_code_point(
    gpa: Allocator,
    text: *std.ArrayList(u8),
    code_point: u21,
) Allocator.Error!void {
    assert(code_point <= 0x10FFFF);

    const items = text.items;
    if (code_point >= 0xDC00 and code_point <= 0xDFFF and items.len >= 3) {
        const last = items[items.len - 3 ..];
        if (last[0] == 0xED and last[1] >= 0xA0 and last[1] <= 0xAF) {
            const high: u21 = 0xD000 | (@as(u21, last[1] & 0x3F) << 6) | (last[2] & 0x3F);
            const joined: u21 = 0x10000 + ((high - 0xD800) << 10) + (code_point - 0xDC00);
            text.items.len -= 3;
            var bytes: [4]u8 = undefined;
            const length = std.unicode.utf8Encode(joined, &bytes) catch unreachable;
            assert(length == 4);
            try text.appendSlice(gpa, bytes[0..length]);
            return;
        }
    }
    var bytes: [4]u8 = undefined;
    const length = std.unicode.wtf8Encode(code_point, &bytes) catch unreachable;
    try text.appendSlice(gpa, bytes[0..length]);
}

//
// Reads a string literal, whose opening quote is the next byte, into `text` with its escapes
// applied. U+2028 and U+2029 may stand in it as they are. A line feed or carriage return before the
// closing quote, the end of the source, a broken escape, an octal escape or `\8` or `\9`, which
// strict mode code cannot have, or bytes that are not UTF-8 fill in `diagnostic` and return
// error.InvalidSyntax.
//
pub fn __next_token_string_literal(
    gpa: Allocator,
    tokenizer: *Tokenizer,
    text: *std.ArrayList(u8),
    diagnostic: *Diagnostic,
) TokenizeError!void {
    assert(text.items.len == 0);

    const location = tokenizer.location;
    const quote = (try __peek_byte(tokenizer, 0)).?;
    assert(quote == '"' or quote == '\'');
    __advance_byte(tokenizer);
    while (true) {
        if (quote == '"') {
            try __take_run(gpa, tokenizer, __is_double_quoted_string_byte, text, null);
        } else {
            try __take_run(gpa, tokenizer, __is_single_quoted_string_byte, text, null);
        }
        const byte = try __peek_byte(tokenizer, 0) orelse break;
        if (byte == quote) {
            __advance_byte(tokenizer);
            return;
        }
        if (byte == '\n' or byte == '\r') {
            break;
        }
        if (byte == '\\') {
            const escape_location = tokenizer.location;
            const result = try __read_escape(gpa, tokenizer, text, null, diagnostic);
            const message = __next_token_string_literal_escape_message(result) orelse continue;
            return __fail(diagnostic, escape_location, message);
        }
        const character = try __peek_character(tokenizer, diagnostic);
        if (__is_line_terminator_code_point(character.code_point)) {
            try text.appendSlice(gpa, tokenizer.reader.buffered()[0..character.length]);
            try __advance_line_terminator(tokenizer);
            continue;
        }
        try __take_character(gpa, tokenizer, character, text);
    }
    return __fail(diagnostic, location, "This string literal has no closing quote on its line.");
}

//
// How an escape read: valid, a legacy octal escape such as `\1` or `\01`, `\8` or `\9`, a `\x`
// without two hex digits, or a `\u` without four hex digits or a code point in braces. A string
// literal in a module can only hold valid ones, and a template holds the others only when tagged.
//
pub const EscapeResult = enum {
    valid,
    legacy_octal,
    non_octal_decimal,
    invalid_hexadecimal,
    invalid_unicode,
};

//
// Returns the error message for an escape in a string literal that read as `result`, or null for
// a valid escape, so __next_token_string_literal can report each broken escape in its own words.
//
pub fn __next_token_string_literal_escape_message(result: EscapeResult) ?[]const u8 {
    const message: ?[]const u8 = switch (result) {
        .valid => null,
        .legacy_octal => "A module cannot have an octal escape such as `\\1` or `\\01`.",
        .non_octal_decimal => "A module cannot have the escape `\\8` or `\\9`.",
        .invalid_hexadecimal => "A `\\x` escape needs two hex digits.",
        .invalid_unicode => "A `\\u` escape needs four hex digits, or hex digits up to `10FFFF` " ++
            "in braces.",
    };
    assert(message == null or message.?.len > 0);
    return message;
}

//
// Reads the escape whose backslash is the next byte and appends what it stands for to `text`. A
// backslash before a line terminator appends nothing. When given `raw`, it appends the source text
// it reads there, with a carriage return and line feed pair or a lone carriage return as a line
// feed, as a template's raw text needs. A broken escape is read only as far as it is valid, so a
// template carries on after it. A backslash at the end of the source reads as valid and the caller
// finds the end. Bytes after the backslash that are not UTF-8 fill in `diagnostic` and return
// error.InvalidSyntax.
//
pub fn __read_escape(
    gpa: Allocator,
    tokenizer: *Tokenizer,
    text: *std.ArrayList(u8),
    raw: ?*std.ArrayList(u8),
    diagnostic: *Diagnostic,
) TokenizeError!EscapeResult {
    assert(try __peek_byte(tokenizer, 0) == '\\');

    try __take_byte(gpa, tokenizer, raw);
    const byte = try __peek_byte(tokenizer, 0) orelse return .valid;
    switch (byte) {
        '\n', '\r' => {
            if (raw) |list| {
                try list.append(gpa, '\n');
            }
            try __advance_line_terminator(tokenizer);
        },
        'b', 'f', 'n', 'r', 't', 'v' => {
            const value: u8 = switch (byte) {
                'b' => 0x08,
                'f' => 0x0C,
                'n' => '\n',
                'r' => '\r',
                't' => '\t',
                else => 0x0B,
            };
            try text.append(gpa, value);
            try __take_byte(gpa, tokenizer, raw);
        },
        '0' => {
            try __take_byte(gpa, tokenizer, raw);
            const after = try __peek_byte(tokenizer, 0) orelse 0;
            if (std.ascii.isDigit(after)) {
                return .legacy_octal;
            }
            try text.append(gpa, 0);
        },
        '1'...'7' => {
            try __take_byte(gpa, tokenizer, raw);
            return .legacy_octal;
        },
        '8', '9' => {
            try __take_byte(gpa, tokenizer, raw);
            return .non_octal_decimal;
        },
        'x' => {
            try __take_byte(gpa, tokenizer, raw);
            var value: u21 = 0;
            for (0..2) |_| {
                const digit_byte = try __peek_byte(tokenizer, 0) orelse 0;
                const digit = std.fmt.charToDigit(digit_byte, 16) catch {
                    return .invalid_hexadecimal;
                };
                value = value * 16 + digit;
                try __take_byte(gpa, tokenizer, raw);
            }
            try __append_code_point(gpa, text, value);
        },
        'u' => {
            try __take_byte(gpa, tokenizer, raw);
            const code_point = try __read_unicode_escape(gpa, tokenizer, raw) orelse {
                return .invalid_unicode;
            };
            try __append_code_point(gpa, text, code_point);
        },
        0x80...0xFF => {
            const character = try __peek_character(tokenizer, diagnostic);
            if (__is_line_terminator_code_point(character.code_point)) {
                if (raw) |list| {
                    try list.appendSlice(gpa, tokenizer.reader.buffered()[0..character.length]);
                }
                try __advance_line_terminator(tokenizer);
            } else {
                try text.appendSlice(gpa, tokenizer.reader.buffered()[0..character.length]);
                try __take_character(gpa, tokenizer, character, raw);
            }
        },
        else => {
            try text.append(gpa, byte);
            try __take_byte(gpa, tokenizer, raw);
        },
    }
    return .valid;
}

//
// Reads one part of a template, after its opening backtick or the `}` that ends a substitution,
// up to and including the next `${` or closing backtick. The cooked text goes in `text` and the
// raw text in `raw`, both with a carriage return and line feed pair or a lone carriage return read
// as a line feed, and `token` gets both and invalid_escape, with an empty `text` when an escape is
// invalid. Returns template_middle when it ended at `${` and template_tail at the backtick. A
// template with no closing backtick (reported at the end of the input) or bytes that are not UTF-8
// fill in `diagnostic` and return error.InvalidSyntax.
//
pub fn __read_template_part(
    gpa: Allocator,
    tokenizer: *Tokenizer,
    text: *std.ArrayList(u8),
    raw: *std.ArrayList(u8),
    token: *Token,
    diagnostic: *Diagnostic,
) TokenizeError!Token.Kind {
    assert(text.items.len == 0);
    assert(raw.items.len == 0);

    var kind: Token.Kind = .template_tail;
    part: while (true) {
        try __take_run(gpa, tokenizer, __is_template_byte, text, raw);
        const byte = try __peek_byte(tokenizer, 0) orelse {
            // At the end of the input, where node reports it, since the backtick could go there.
            return __fail(diagnostic, tokenizer.location, "This template has no closing backtick.");
        };
        switch (byte) {
            '`' => {
                __advance_byte(tokenizer);
                break :part;
            },
            '$' => {
                __advance_byte(tokenizer);
                if (try __peek_byte(tokenizer, 0) == '{') {
                    __advance_byte(tokenizer);
                    kind = .template_middle;
                    break :part;
                }
                try text.append(gpa, '$');
                try raw.append(gpa, '$');
            },
            '\n', '\r' => {
                try text.append(gpa, '\n');
                try raw.append(gpa, '\n');
                try __advance_line_terminator(tokenizer);
            },
            '\\' => {
                const result = try __read_escape(gpa, tokenizer, text, raw, diagnostic);
                if (result != .valid) {
                    token.invalid_escape = true;
                }
            },
            else => {
                assert(byte >= 0x80);
                const character = try __peek_character(tokenizer, diagnostic);
                const bytes = tokenizer.reader.buffered()[0..character.length];
                try text.appendSlice(gpa, bytes);
                try raw.appendSlice(gpa, bytes);
                if (__is_line_terminator_code_point(character.code_point)) {
                    try __advance_line_terminator(tokenizer);
                } else {
                    __advance_bytes(tokenizer, character.length);
                }
            },
        }
    }
    if (token.invalid_escape) {
        text.clearRetainingCapacity();
    }
    token.text = text.items;
    token.raw = raw.items;
    return kind;
}

//
// Reads a numeric literal or BigInt literal, whose first byte is a digit or a `.` before a digit,
// into `text`, as the source writes it, and returns which it is. A legacy octal literal such as
// `010` or a decimal one with a leading zero such as `08`, a misplaced `_`, a prefix or an
// exponent with no digits, a BigInt literal with a decimal point or an exponent, or a name or digit
// right after the literal fills in `diagnostic` and returns error.InvalidSyntax.
//
pub fn __next_token_number(
    gpa: Allocator,
    tokenizer: *Tokenizer,
    text: *std.ArrayList(u8),
    diagnostic: *Diagnostic,
) TokenizeError!Token.Kind {
    assert(text.items.len == 0);

    const location = tokenizer.location;
    const first = (try __peek_byte(tokenizer, 0)).?;
    const second = try __peek_byte(tokenizer, 1) orelse 0;
    assert(std.ascii.isDigit(first) or first == '.');
    var radix: u8 = 10;
    if (first == '0') {
        switch (second) {
            'x', 'X' => {
                radix = 16;
            },
            'o', 'O' => {
                radix = 8;
            },
            'b', 'B' => {
                radix = 2;
            },
            '0'...'9' => {
                return __fail(
                    diagnostic,
                    location,
                    "A module cannot have a number that starts with `0` and a digit, such as " ++
                        "`010` or `08`.",
                );
            },
            '_' => {
                const separator_location: SourceLocation = .{
                    .line = location.line,
                    .column = location.column + 1,
                };
                return __fail(
                    diagnostic,
                    separator_location,
                    "A `_` cannot follow a leading `0`.",
                );
            },
            else => {},
        }
    }
    var kind: Token.Kind = .numeric_literal;
    if (radix != 10) {
        try __take_byte(gpa, tokenizer, text);
        try __take_byte(gpa, tokenizer, text);
        if (try __read_digits(gpa, tokenizer, text, radix, diagnostic) == 0) {
            return __fail(
                diagnostic,
                tokenizer.location,
                "This number has no digits after its `0x`, `0o` or `0b` prefix.",
            );
        }
        if (try __peek_byte(tokenizer, 0) == 'n') {
            try __take_byte(gpa, tokenizer, text);
            kind = .bigint_literal;
        }
    } else {
        kind = try __next_token_number_decimal(gpa, tokenizer, text, diagnostic);
    }
    try __next_token_number_check_end(tokenizer, diagnostic);
    return kind;
}

//
// Reads a decimal numeric literal or BigInt literal, whose first byte is a digit or a `.` before a
// digit, into `text`, and returns which it is. An exponent with no digits, a misplaced `_` or a
// BigInt literal with a decimal point or an exponent fills in `diagnostic` and returns
// error.InvalidSyntax.
//
pub fn __next_token_number_decimal(
    gpa: Allocator,
    tokenizer: *Tokenizer,
    text: *std.ArrayList(u8),
    diagnostic: *Diagnostic,
) TokenizeError!Token.Kind {
    assert(text.items.len == 0);

    var is_integer = true;
    if (try __peek_byte(tokenizer, 0) != '.') {
        const count = try __read_digits(gpa, tokenizer, text, 10, diagnostic);
        assert(count > 0);
    }
    if (try __peek_byte(tokenizer, 0) == '.') {
        is_integer = false;
        try __take_byte(gpa, tokenizer, text);
        _ = try __read_digits(gpa, tokenizer, text, 10, diagnostic);
    }
    const exponent = try __peek_byte(tokenizer, 0);
    if (exponent == 'e' or exponent == 'E') {
        is_integer = false;
        try __take_byte(gpa, tokenizer, text);
        const sign = try __peek_byte(tokenizer, 0);
        if (sign == '+' or sign == '-') {
            try __take_byte(gpa, tokenizer, text);
        }
        if (try __read_digits(gpa, tokenizer, text, 10, diagnostic) == 0) {
            return __fail(
                diagnostic,
                tokenizer.location,
                "This number has no digits in its exponent.",
            );
        }
    }
    if (try __peek_byte(tokenizer, 0) != 'n') {
        return .numeric_literal;
    }
    if (!is_integer) {
        return __fail(
            diagnostic,
            tokenizer.location,
            "A BigInt literal cannot have a decimal point or an exponent.",
        );
    }
    try __take_byte(gpa, tokenizer, text);
    return .bigint_literal;
}

//
// Checks the character after a numeric literal, which cannot be a digit or start a name, so `3in`
// and `1_000x` are errors. Such a character, or bytes that are not UTF-8, fill in `diagnostic` and
// return error.InvalidSyntax.
//
pub fn __next_token_number_check_end(
    tokenizer: *Tokenizer,
    diagnostic: *Diagnostic,
) TokenizeError!void {
    assert(tokenizer.location.column > 1);

    const message = "A name or a digit cannot follow a numeric literal directly.";
    const byte = try __peek_byte(tokenizer, 0) orelse return;
    if (byte < 0x80) {
        if (__is_identifier_part_ascii_byte(byte) or byte == '\\') {
            return __fail(diagnostic, tokenizer.location, message);
        }
        return;
    }
    const character = try __peek_character(tokenizer, diagnostic);
    if (__is_whitespace_code_point(character.code_point)) {
        return;
    }
    if (__is_line_terminator_code_point(character.code_point)) {
        return;
    }
    return __fail(diagnostic, tokenizer.location, message);
}

//
// Reads digits of `radix` and the `_` separators between them into `text`, and returns how many
// digits it read. A `_` that is not between two digits fills in `diagnostic` and returns
// error.InvalidSyntax.
//
pub fn __read_digits(
    gpa: Allocator,
    tokenizer: *Tokenizer,
    text: *std.ArrayList(u8),
    radix: u8,
    diagnostic: *Diagnostic,
) TokenizeError!u32 {
    assert(radix == 2 or radix == 8 or radix == 10 or radix == 16);

    const message = "A `_` must stand between two digits.";
    var count: u32 = 0;
    var separator_location: ?SourceLocation = null;
    while (try __peek_byte(tokenizer, 0)) |byte| {
        if (byte == '_') {
            if (count == 0 or separator_location != null) {
                return __fail(diagnostic, tokenizer.location, message);
            }
            separator_location = tokenizer.location;
            try __take_byte(gpa, tokenizer, text);
            continue;
        }
        _ = std.fmt.charToDigit(byte, radix) catch break;
        separator_location = null;
        count += 1;
        try __take_byte(gpa, tokenizer, text);
    }
    if (separator_location) |location| {
        return __fail(diagnostic, location, message);
    }
    assert(text.items.len >= count);
    return count;
}

//
// Reads the punctuator that starts at the next byte, taking the longest one that matches, and
// returns its kind. A byte that starts no token fills in `diagnostic` and returns
// error.InvalidSyntax.
//
pub fn __next_token_punctuator(
    tokenizer: *Tokenizer,
    diagnostic: *Diagnostic,
) TokenizeError!Token.Kind {
    var bytes: [4]u8 = @splat(0);
    for (0..bytes.len) |index| {
        bytes[index] = try __peek_byte(tokenizer, @intCast(index)) orelse 0;
    }
    const kind = __punctuator_of(bytes) orelse {
        return __fail(
            diagnostic,
            tokenizer.location,
            "This character starts no token of the language.",
        );
    };
    __advance_bytes(tokenizer, __punctuator_length(kind));
    return kind;
}

//
// Returns the kind of the longest punctuator that `bytes`, the next four bytes with 0 past the end
// of the source, start with, or null when they start none. `?.` before a digit is `?`, so
// `a?.5:b` reads as a conditional expression.
//
pub fn __punctuator_of(bytes: [4]u8) ?Token.Kind {
    switch (bytes[0]) {
        '{' => return .left_brace,
        '}' => return .right_brace,
        '(' => return .left_parenthesis,
        ')' => return .right_parenthesis,
        '[' => return .left_bracket,
        ']' => return .right_bracket,
        ';' => return .semicolon,
        ',' => return .comma,
        '~' => return .tilde,
        ':' => return .colon,
        '.' => {
            if (bytes[1] == '.' and bytes[2] == '.') {
                return .ellipsis;
            }
            return .period;
        },
        '<' => {
            if (bytes[1] == '<') {
                if (bytes[2] == '=') {
                    return .less_less_equal;
                }
                return .less_less;
            }
            if (bytes[1] == '=') {
                return .less_equal;
            }
            return .less;
        },
        '>' => {
            if (bytes[1] == '>') {
                if (bytes[2] == '>') {
                    if (bytes[3] == '=') {
                        return .greater_greater_greater_equal;
                    }
                    return .greater_greater_greater;
                }
                if (bytes[2] == '=') {
                    return .greater_greater_equal;
                }
                return .greater_greater;
            }
            if (bytes[1] == '=') {
                return .greater_equal;
            }
            return .greater;
        },
        '=' => {
            if (bytes[1] == '>') {
                return .arrow;
            }
            if (bytes[1] == '=') {
                if (bytes[2] == '=') {
                    return .equal_equal_equal;
                }
                return .equal_equal;
            }
            return .equal;
        },
        '!' => {
            if (bytes[1] == '=') {
                if (bytes[2] == '=') {
                    return .bang_equal_equal;
                }
                return .bang_equal;
            }
            return .bang;
        },
        '+' => {
            if (bytes[1] == '+') {
                return .plus_plus;
            }
            if (bytes[1] == '=') {
                return .plus_equal;
            }
            return .plus;
        },
        '-' => {
            if (bytes[1] == '-') {
                return .minus_minus;
            }
            if (bytes[1] == '=') {
                return .minus_equal;
            }
            return .minus;
        },
        '*' => {
            if (bytes[1] == '*') {
                if (bytes[2] == '=') {
                    return .star_star_equal;
                }
                return .star_star;
            }
            if (bytes[1] == '=') {
                return .star_equal;
            }
            return .star;
        },
        '/' => {
            if (bytes[1] == '=') {
                return .slash_equal;
            }
            return .slash;
        },
        '%' => {
            if (bytes[1] == '=') {
                return .percent_equal;
            }
            return .percent;
        },
        '^' => {
            if (bytes[1] == '=') {
                return .caret_equal;
            }
            return .caret;
        },
        '&' => {
            if (bytes[1] == '&') {
                if (bytes[2] == '=') {
                    return .ampersand_ampersand_equal;
                }
                return .ampersand_ampersand;
            }
            if (bytes[1] == '=') {
                return .ampersand_equal;
            }
            return .ampersand;
        },
        '|' => {
            if (bytes[1] == '|') {
                if (bytes[2] == '=') {
                    return .pipe_pipe_equal;
                }
                return .pipe_pipe;
            }
            if (bytes[1] == '=') {
                return .pipe_equal;
            }
            return .pipe;
        },
        '?' => {
            if (bytes[1] == '?') {
                if (bytes[2] == '=') {
                    return .question_question_equal;
                }
                return .question_question;
            }
            if (bytes[1] == '.' and !std.ascii.isDigit(bytes[2])) {
                return .question_period;
            }
            return .question;
        },
        else => return null,
    }
}

//
// Returns how many bytes the punctuator `kind` is written with, so __next_token_punctuator can move
// past it.
//
pub fn __punctuator_length(kind: Token.Kind) u32 {
    const length: u32 = switch (kind) {
        .greater_greater_greater_equal => 4,
        .ellipsis,
        .equal_equal_equal,
        .bang_equal_equal,
        .star_star_equal,
        .less_less_equal,
        .greater_greater_equal,
        .greater_greater_greater,
        .ampersand_ampersand_equal,
        .pipe_pipe_equal,
        .question_question_equal,
        => 3,
        .less_equal,
        .greater_equal,
        .equal_equal,
        .bang_equal,
        .star_star,
        .plus_plus,
        .minus_minus,
        .less_less,
        .greater_greater,
        .ampersand_ampersand,
        .pipe_pipe,
        .question_question,
        .question_period,
        .plus_equal,
        .minus_equal,
        .star_equal,
        .slash_equal,
        .percent_equal,
        .ampersand_equal,
        .pipe_equal,
        .caret_equal,
        .arrow,
        => 2,
        else => 1,
    };
    assert(length >= 1 and length <= 4);
    return length;
}

test {
    _ = @import("tokenizer.test.zig");
}
