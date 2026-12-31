//
// Tests tokenizer.zig. Each source is read through a ChunkedReader with read buffers of several
// sizes, the smallest the tokenizer accepts among them, so every token is also read across the
// edge of a buffer refill. The black-box tests read whole sources with next_token and the two
// rescans; the tests after them call each helper directly.
//

const std = @import("std");
const tokenizer_module = @import("tokenizer.zig");
const chunked_reader_module = @import("chunked-reader.zig");
const diagnostic_module = @import("diagnostic.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const Character = tokenizer_module.Character;
const ChunkedReader = chunked_reader_module.ChunkedReader;
const Diagnostic = diagnostic_module.Diagnostic;
const EscapeResult = tokenizer_module.EscapeResult;
const Keyword = tokenizer_module.Keyword;
const Token = tokenizer_module.Token;
const Tokenizer = tokenizer_module.Tokenizer;
const TokenizeError = tokenizer_module.TokenizeError;

//
// The read buffer sizes every black-box test reads its source through: the smallest the tokenizer
// accepts, one a little larger and one that holds every test source whole.
//
const buffer_sizes = [_]u32{ 4, 5, 16, 4096 };

//
// The largest read buffer a test uses, which is also the size of the buffer in a TestTokenizer.
//
const buffer_size_max: u32 = 4096;

//
// A tokenizer over an in-memory source and everything it borrows, kept together so a test can set
// one up in place with init_test_tokenizer and free it with deinit_test_tokenizer.
//
const TestTokenizer = struct {
    //
    // The read buffer, of which the reader uses the first `buffer_size` bytes.
    //
    buffer: [buffer_size_max]u8,

    //
    // The stream over the source.
    //
    reader: ChunkedReader,

    //
    // The tokenizer under test.
    //
    tokenizer: Tokenizer,

    //
    // Where the tokenizer reports a syntax error.
    //
    diagnostic: Diagnostic,
};

//
// What a TestTokenizer's reader does: how big its buffer is and where it fails.
//
const TestTokenizerOptions = struct {
    //
    // The size of the read buffer, at least 4.
    //
    buffer_size: u32,

    //
    // The byte at which reads fail with error.ReadFailed, or null for a reader that never fails.
    //
    failure_position: ?u32 = null,
};

//
// Sets up `test_tokenizer` in place to read `source` as `options` says. The reader hands out at
// most the buffer's size in one read.
//
fn init_test_tokenizer(
    test_tokenizer: *TestTokenizer,
    source: []const u8,
    options: TestTokenizerOptions,
) void {
    assert(options.buffer_size >= 4);
    assert(options.buffer_size <= buffer_size_max);

    chunked_reader_module.init_chunked_reader(
        &test_tokenizer.reader,
        source,
        test_tokenizer.buffer[0..options.buffer_size],
        .{
            .chunk_size = options.buffer_size,
            .failure_position = options.failure_position,
        },
    );
    tokenizer_module.init_tokenizer(&test_tokenizer.tokenizer, &test_tokenizer.reader.interface);
    test_tokenizer.diagnostic = .{
        .location = .{
            .line = 0,
            .column = 0,
        },
        .message = "",
    };
}

//
// Frees the buffers of `test_tokenizer`'s tokenizer.
//
fn deinit_test_tokenizer(gpa: Allocator, test_tokenizer: *TestTokenizer) void {
    tokenizer_module.deinit_tokenizer(gpa, &test_tokenizer.tokenizer);
}

//
// Returns whether a `/` after a token of `kind` starts a regular expression, which is enough of the
// parser's rule for the test sources: after a value it is division.
//
fn is_regular_expression_allowed_after(kind: ?Token.Kind) bool {
    const previous = kind orelse return true;
    return switch (previous) {
        .identifier,
        .private_name,
        .string_literal,
        .numeric_literal,
        .bigint_literal,
        .regular_expression,
        .template_full,
        .template_tail,
        .right_parenthesis,
        .right_bracket,
        .right_brace,
        => false,
        else => true,
    };
}

//
// Which descriptions describe_tokens writes for each token.
//
const DescriptionStyle = enum {
    //
    // The kind, then the text after a space when there is one.
    //
    kind_and_text,

    //
    // The line and column, `newline` when a line terminator came before the token, then the kind
    // and the text.
    //
    detailed,
};

//
// Reads every token of `source` through a TestTokenizer with `buffer_size` and appends a
// description of each token in `style` to `descriptions`, ending with end_of_file. The caller frees
// the descriptions. On a syntax error it returns error.InvalidSyntax with the diagnostic in
// `diagnostic`.
//
fn describe_tokens(
    gpa: Allocator,
    source: []const u8,
    buffer_size: u32,
    style: DescriptionStyle,
    descriptions: *std.ArrayList([]u8),
    diagnostic: *Diagnostic,
) TokenizeError!void {
    var test_tokenizer: TestTokenizer = undefined;
    init_test_tokenizer(&test_tokenizer, source, .{
        .buffer_size = buffer_size,
    });
    defer deinit_test_tokenizer(gpa, &test_tokenizer);

    errdefer diagnostic.* = test_tokenizer.diagnostic;
    try read_all_tokens(gpa, &test_tokenizer, style, descriptions);
}

//
// Reads every token of `test_tokenizer` until end_of_file, rescanning a `/` or `/=` as a regular
// expression where is_regular_expression_allowed_after says so and a `}` that ends a substitution
// as a template continuation, as the parser does. When given `descriptions`, it appends a
// description of each token in `style` to it, which the caller frees.
//
fn read_all_tokens(
    gpa: Allocator,
    test_tokenizer: *TestTokenizer,
    style: DescriptionStyle,
    descriptions: ?*std.ArrayList([]u8),
) TokenizeError!void {
    const tokenizer = &test_tokenizer.tokenizer;
    const diagnostic = &test_tokenizer.diagnostic;
    var substitution_depths: [16]u32 = @splat(0);
    var template_depth: u32 = 0;
    var previous: ?Token.Kind = null;
    while (true) {
        var token = try tokenizer_module.next_token(gpa, tokenizer, diagnostic);
        if (token.kind == .slash or token.kind == .slash_equal) {
            if (is_regular_expression_allowed_after(previous)) {
                token = try tokenizer_module.rescan_regular_expression(
                    gpa,
                    tokenizer,
                    token,
                    diagnostic,
                );
            }
        }
        if (token.kind == .left_brace and template_depth > 0) {
            substitution_depths[template_depth - 1] += 1;
        }
        if (token.kind == .right_brace and template_depth > 0) {
            if (substitution_depths[template_depth - 1] == 0) {
                token = try tokenizer_module.rescan_template_continuation(
                    gpa,
                    tokenizer,
                    token,
                    diagnostic,
                );
            } else {
                substitution_depths[template_depth - 1] -= 1;
            }
        }
        if (token.kind == .template_head) {
            template_depth += 1;
            substitution_depths[template_depth - 1] = 0;
        }
        if (token.kind == .template_tail) {
            template_depth -= 1;
        }
        if (descriptions) |list| {
            const description = try describe_token(gpa, token, style);
            errdefer gpa.free(description);

            try list.append(gpa, description);
        }
        if (token.kind == .end_of_file) {
            return;
        }
        previous = token.kind;
    }
}

//
// Returns a description of `token` in `style`, owned by the caller. A template part's text is
// followed by ` | ` and its raw text, and its text reads `invalid` when it has an invalid escape.
//
fn describe_token(gpa: Allocator, token: Token, style: DescriptionStyle) Allocator.Error![]u8 {
    var description: std.ArrayList(u8) = .empty;
    errdefer description.deinit(gpa);

    if (style == .detailed) {
        try description.print(gpa, "{d}:{d} ", .{ token.location.line, token.location.column });
        if (token.newline_before) {
            try description.appendSlice(gpa, "newline ");
        }
    }
    try description.appendSlice(gpa, @tagName(token.kind));
    const is_template = switch (token.kind) {
        .template_full, .template_head, .template_middle, .template_tail => true,
        else => false,
    };
    if (is_template) {
        if (token.invalid_escape) {
            try description.print(gpa, " invalid | {s}", .{token.raw});
        } else {
            try description.print(gpa, " {s} | {s}", .{ token.text, token.raw });
        }
    } else if (token.text.len > 0) {
        try description.print(gpa, " {s}", .{token.text});
    }
    if (token.is_escaped) {
        try description.appendSlice(gpa, " (escaped)");
    }
    if (token.keyword != .none) {
        try description.print(gpa, " (keyword {s})", .{@tagName(token.keyword)});
    }
    return description.toOwnedSlice(gpa);
}

//
// Frees `descriptions` and every description in it.
//
fn free_descriptions(gpa: Allocator, descriptions: *std.ArrayList([]u8)) void {
    for (descriptions.items) |description| {
        gpa.free(description);
    }
    descriptions.deinit(gpa);
}

//
// Checks that `source` reads as the tokens `expected` describes in `style`, end_of_file included,
// through every buffer size in buffer_sizes.
//
fn expect_descriptions(
    source: []const u8,
    style: DescriptionStyle,
    expected: []const []const u8,
) !void {
    const gpa = std.testing.allocator;
    for (buffer_sizes) |buffer_size| {
        var descriptions: std.ArrayList([]u8) = .empty;
        defer free_descriptions(gpa, &descriptions);

        var diagnostic: Diagnostic = undefined;
        describe_tokens(gpa, source, buffer_size, style, &descriptions, &diagnostic) catch |err| {
            std.debug.print(
                "buffer size {d}: {s} at {d}:{d}: {s}\n",
                .{
                    buffer_size,
                    @errorName(err),
                    diagnostic.location.line,
                    diagnostic.location.column,
                    diagnostic.message,
                },
            );
            return err;
        };
        try std.testing.expectEqual(expected.len, descriptions.items.len);
        for (expected, descriptions.items) |expected_description, description| {
            try std.testing.expectEqualStrings(expected_description, description);
        }
    }
}

//
// Checks that `source` reads as the tokens `expected` names by kind and text, with end_of_file
// left out of `expected`.
//
fn expect_tokens(source: []const u8, expected: []const []const u8) !void {
    const gpa = std.testing.allocator;
    var with_end: std.ArrayList([]const u8) = .empty;
    defer with_end.deinit(gpa);

    try with_end.appendSlice(gpa, expected);
    try with_end.append(gpa, "end_of_file");
    try expect_descriptions(source, .kind_and_text, with_end.items);
}

//
// Checks that reading `source` fails with a syntax error whose `line:column message` is
// `expected`, through every buffer size in buffer_sizes.
//
fn expect_syntax_error(source: []const u8, expected: []const u8) !void {
    const gpa = std.testing.allocator;
    for (buffer_sizes) |buffer_size| {
        var descriptions: std.ArrayList([]u8) = .empty;
        defer free_descriptions(gpa, &descriptions);

        var diagnostic: Diagnostic = undefined;
        const result = describe_tokens(
            gpa,
            source,
            buffer_size,
            .kind_and_text,
            &descriptions,
            &diagnostic,
        );
        try std.testing.expectError(error.InvalidSyntax, result);
        var actual_buffer: [256]u8 = undefined;
        const actual = try std.fmt.bufPrint(&actual_buffer, "{d}:{d} {s}", .{
            diagnostic.location.line,
            diagnostic.location.column,
            diagnostic.message,
        });
        try std.testing.expectEqualStrings(expected, actual);
    }
}

//
// Reads every token of `source` with `gpa` through a 16-byte buffer, for
// checkAllAllocationFailures, which fails each allocation in turn.
//
fn tokenize_with_allocator(gpa: Allocator, source: []const u8) !void {
    var descriptions: std.ArrayList([]u8) = .empty;
    defer free_descriptions(gpa, &descriptions);

    var diagnostic: Diagnostic = undefined;
    try describe_tokens(gpa, source, 16, .kind_and_text, &descriptions, &diagnostic);
}

//
// Checks that reading `source` through a reader that fails at each byte in turn returns
// error.ReadFailed, whichever read fails, so every read the tokenizer makes passes the failure on.
//
fn expect_read_failure_at_every_byte(source: []const u8) !void {
    const gpa = std.testing.allocator;
    for ([_]u32{ 4, 16 }) |buffer_size| {
        for (0..source.len + 1) |failure_position| {
            var test_tokenizer: TestTokenizer = undefined;
            init_test_tokenizer(&test_tokenizer, source, .{
                .buffer_size = buffer_size,
                .failure_position = @intCast(failure_position),
            });
            defer deinit_test_tokenizer(gpa, &test_tokenizer);

            const result = read_all_tokens(gpa, &test_tokenizer, .kind_and_text, null);
            try std.testing.expectError(error.ReadFailed, result);
        }
    }
}

//
// A source with every kind of token, comment, escape and line terminator, for the tests of read
// failures and allocation failures.
//
const every_kind_source = "#!/usr/bin/env jsn\n" ++
    "a\\u0062c \u{00E9}t\u{00E9} #p \"s\\n\\x41\\u{1F600}\\\n\u{2028}\" 's' " ++
    "`t${x}m${ {} }\\r\\u0041\r\n` 0x1F 1_000n 1.5e-3 .5 /re[/]\\//gi a / b // c\n" ++
    "/* d\r\ne */ \u{00A0}\u{2029}\u{3000} >>>= ?. ... tag`\\unicode` x";

//
// Tests that init_tokenizer starts at line 1, column 1 with empty buffers, and deinit_tokenizer
// frees buffers that tokens filled. Method: initialize, read a string token so a buffer holds
// text, check, then free with the testing allocator, which reports a leak.
//
test "init_tokenizer starts at the first line and deinit_tokenizer frees the buffers" {
    const gpa = std.testing.allocator;
    var test_tokenizer: TestTokenizer = undefined;
    init_test_tokenizer(&test_tokenizer, "'text'", .{
        .buffer_size = 16,
    });
    defer deinit_test_tokenizer(gpa, &test_tokenizer);

    const tokenizer = &test_tokenizer.tokenizer;
    try std.testing.expectEqual(1, tokenizer.location.line);
    try std.testing.expectEqual(1, tokenizer.location.column);
    try std.testing.expect(tokenizer.is_at_start);
    try std.testing.expectEqual(0, tokenizer.text_buffers[0].items.len);
    const token = try tokenizer_module.next_token(gpa, tokenizer, &test_tokenizer.diagnostic);
    try std.testing.expectEqualStrings("text", token.text);
}

//
// Tests that is_reserved_word holds for the reserved words of strict mode code and for no other
// keyword. Method: check every keyword against the list of reserved words in the specification.
//
test "is_reserved_word holds for exactly the reserved words of strict mode code" {
    const reserved = [_][]const u8{
        "await",      "break",     "case",   "catch",     "class",    "const",   "continue",
        "debugger",   "default",   "delete", "do",        "else",     "enum",    "export",
        "extends",    "false",     "finally", "for",      "function", "if",      "import",
        "in",         "instanceof", "new",   "null",      "return",   "super",   "switch",
        "this",       "throw",     "true",   "try",       "typeof",   "var",     "void",
        "while",      "with",      "yield",  "implements", "interface", "let",   "package",
        "private",    "protected", "public", "static",
    };
    for (std.enums.values(Keyword)) |keyword| {
        var is_listed = false;
        for (reserved) |word| {
            if (std.mem.eql(u8, word, @tagName(keyword))) {
                is_listed = true;
            }
        }
        try std.testing.expectEqual(is_listed, tokenizer_module.is_reserved_word(keyword));
    }
}

//
// Tests that keyword_of returns the keyword a name spells and none for other names, including
// names too short or too long to be one and the word `none` itself. Method: compare results for
// each kind of name.
//
test "keyword_of returns the keyword a name spells" {
    try std.testing.expectEqual(Keyword.@"while", tokenizer_module.keyword_of("while"));
    try std.testing.expectEqual(Keyword.as, tokenizer_module.keyword_of("as"));
    try std.testing.expectEqual(Keyword.instanceof, tokenizer_module.keyword_of("instanceof"));
    try std.testing.expectEqual(Keyword.implements, tokenizer_module.keyword_of("implements"));
    try std.testing.expectEqual(Keyword.eval, tokenizer_module.keyword_of("eval"));
    try std.testing.expectEqual(Keyword.using, tokenizer_module.keyword_of("using"));
    try std.testing.expectEqual(Keyword.none, tokenizer_module.keyword_of("x"));
    try std.testing.expectEqual(Keyword.none, tokenizer_module.keyword_of("instanceofs"));
    try std.testing.expectEqual(Keyword.none, tokenizer_module.keyword_of("whale"));
    try std.testing.expectEqual(Keyword.none, tokenizer_module.keyword_of("none"));
}

//
// Tests that next_token reads names, keywords and escaped names, and returns end_of_file again
// after the end. Method: read a source of names and check each token, then read past the end.
//
test "next_token reads identifier names and keywords" {
    try expect_tokens("value $x _y a1 \u{00E9}t\u{00E9} \u{4E2D}\u{6587} x\u{200C}y z\u{200D}", &.{
        "identifier value",
        "identifier $x",
        "identifier _y",
        "identifier a1",
        "identifier \u{00E9}t\u{00E9}",
        "identifier \u{4E2D}\u{6587}",
        "identifier x\u{200C}y",
        "identifier z\u{200D}",
    });
    try expect_tokens("if let await of", &.{
        "identifier if (keyword if)",
        "identifier let (keyword let)",
        "identifier await (keyword await)",
        "identifier of (keyword of)",
    });
    try expect_tokens("\\u0061b a\\u{62}c \\u{1D400}x i\\u0066 \\u{10000}", &.{
        "identifier ab (escaped)",
        "identifier abc (escaped)",
        "identifier \u{1D400}x (escaped)",
        "identifier if (escaped) (keyword if)",
        "identifier \u{10000} (escaped)",
    });
    try expect_tokens("a\\u0030 a\\u200C", &.{
        "identifier a0 (escaped)",
        "identifier a\u{200C} (escaped)",
    });

    const gpa = std.testing.allocator;
    var test_tokenizer: TestTokenizer = undefined;
    init_test_tokenizer(&test_tokenizer, "x", .{
        .buffer_size = 4,
    });
    defer deinit_test_tokenizer(gpa, &test_tokenizer);

    const tokenizer = &test_tokenizer.tokenizer;
    const diagnostic = &test_tokenizer.diagnostic;
    try std.testing.expectEqual(
        .identifier,
        (try tokenizer_module.next_token(gpa, tokenizer, diagnostic)).kind,
    );
    try std.testing.expectEqual(
        .end_of_file,
        (try tokenizer_module.next_token(gpa, tokenizer, diagnostic)).kind,
    );
    try std.testing.expectEqual(
        .end_of_file,
        (try tokenizer_module.next_token(gpa, tokenizer, diagnostic)).kind,
    );
}

//
// Tests the errors in identifier names: a backslash without `u`, broken escapes, escapes that stand
// for characters a name cannot hold there, U+200C and U+200D at the start, and bytes that are not
// UTF-8. Method: check each error's location and message.
//
test "next_token reports broken identifier names" {
    try expect_syntax_error("a\\x", "1:2 A backslash in a name must start a `\\u` escape.");
    try expect_syntax_error("a\\", "1:2 A backslash in a name must start a `\\u` escape.");
    try expect_syntax_error("\\u00", "1:1 This `\\u` escape is invalid.");
    try expect_syntax_error("\\u{}", "1:1 This `\\u` escape is invalid.");
    try expect_syntax_error("\\u{110000}", "1:1 This `\\u` escape is invalid.");
    try expect_syntax_error("\\u{61", "1:1 This `\\u` escape is invalid.");
    try expect_syntax_error(
        "\\u0030",
        "1:1 This escape stands for a character that a name cannot hold here.",
    );
    try expect_syntax_error(
        "a\\u002D",
        "1:2 This escape stands for a character that a name cannot hold here.",
    );
    try expect_syntax_error(
        "\\u200C",
        "1:1 This escape stands for a character that a name cannot hold here.",
    );
    try expect_syntax_error(
        "a\\uD800",
        "1:2 This escape stands for a character that a name cannot hold here.",
    );
    try expect_syntax_error(
        "a\\u00A0",
        "1:2 This escape stands for a character that a name cannot hold here.",
    );
    try expect_syntax_error(
        "a\\u2028",
        "1:2 This escape stands for a character that a name cannot hold here.",
    );
    try expect_syntax_error("\u{200C}", "1:1 This character starts no token of the language.");
    try expect_syntax_error("\u{200D}x", "1:1 This character starts no token of the language.");
    try expect_syntax_error("a\xFF", "1:2 This byte does not start a valid UTF-8 character.");
    try expect_syntax_error("\xC3", "1:1 This byte does not start a valid UTF-8 character.");
    try expect_syntax_error("\xC3(", "1:1 This byte does not start a valid UTF-8 character.");
    try expect_syntax_error(
        "\xED\xA0\x80",
        "1:1 This byte does not start a valid UTF-8 character.",
    );
    try expect_syntax_error("\xC0\x80", "1:1 This byte does not start a valid UTF-8 character.");
    try expect_syntax_error("\x80", "1:1 This byte does not start a valid UTF-8 character.");
}

//
// Tests private names, with and without escapes, and the error for a `#` with no name after it,
// including a `#!` after the start of the source. Method: check the tokens and the errors.
//
test "next_token reads private names" {
    try expect_tokens("#x #\\u0061b #\u{00E9}", &.{
        "private_name x",
        "private_name ab (escaped)",
        "private_name \u{00E9}",
    });
    try expect_syntax_error("#", "1:1 Expected a name after `#`.");
    try expect_syntax_error("# x", "1:1 Expected a name after `#`.");
    try expect_syntax_error("#1", "1:1 Expected a name after `#`.");
    try expect_syntax_error("#\u{00A0}", "1:1 Expected a name after `#`.");
    try expect_syntax_error(" #!x", "1:2 Expected a name after `#`.");
    try expect_syntax_error("x\n#!x", "2:1 Expected a name after `#`.");
    try expect_syntax_error(
        "#\\u0031",
        "1:2 This escape stands for a character that a name cannot hold here.",
    );
}

//
// Tests every punctuator, longest match first, `?.` before a digit, and a `<!--` and `-->`, which
// are no comments in a module. Method: check the tokens of sources of punctuators.
//
test "next_token reads every punctuator" {
    try expect_tokens("{ } ( ) [ ] . ... ; , < > <= >= == != === !== + - * % ** ++ --", &.{
        "left_brace",       "right_brace",   "left_parenthesis", "right_parenthesis",
        "left_bracket",     "right_bracket", "period",           "ellipsis",
        "semicolon",        "comma",         "less",             "greater",
        "less_equal",       "greater_equal", "equal_equal",      "bang_equal",
        "equal_equal_equal", "bang_equal_equal", "plus",         "minus",
        "star",             "percent",       "star_star",        "plus_plus",
        "minus_minus",
    });
    try expect_tokens("<< >> >>> & | ^ ! ~ && || ?? ? ?. : = += -= *= %= **= <<= >>=", &.{
        "less_less",     "greater_greater", "greater_greater_greater", "ampersand",
        "pipe",          "caret",           "bang",                    "tilde",
        "ampersand_ampersand", "pipe_pipe", "question_question",      "question",
        "question_period", "colon",         "equal",                   "plus_equal",
        "minus_equal",   "star_equal",      "percent_equal",           "star_star_equal",
        "less_less_equal", "greater_greater_equal",
    });
    try expect_tokens(">>>= &= |= ^= &&= ||= ??= => a / b /= c", &.{
        "greater_greater_greater_equal", "ampersand_equal",  "pipe_equal",
        "caret_equal",                   "ampersand_ampersand_equal", "pipe_pipe_equal",
        "question_question_equal",       "arrow",            "identifier a",
        "slash",                         "identifier b",     "slash_equal",
        "identifier c",
    });
    try expect_tokens("a?.5:b a?.b ..", &.{
        "identifier a",  "question", "numeric_literal .5", "colon",
        "identifier b",  "identifier a", "question_period", "identifier b",
        "period",        "period",
    });
    try expect_tokens("x<!--y\n-->z", &.{
        "identifier x", "less",    "bang",         "minus_minus",
        "identifier y", "minus_minus", "greater",  "identifier z",
    });
    try expect_syntax_error("a @b", "1:3 This character starts no token of the language.");
    try expect_syntax_error("\x00", "1:1 This character starts no token of the language.");
}

//
// Tests numeric literals and BigInt literals in every radix, with separators, fractions and
// exponents. Method: check that each reads as one token with its source text.
//
test "next_token reads numeric literals and BigInt literals" {
    try expect_tokens("0 7 42 3.14 .5 1. 6.02e23 1E+3 2e-3 1.e5 0.0 0e0", &.{
        "numeric_literal 0",     "numeric_literal 7",   "numeric_literal 42",
        "numeric_literal 3.14",  "numeric_literal .5",  "numeric_literal 1.",
        "numeric_literal 6.02e23", "numeric_literal 1E+3", "numeric_literal 2e-3",
        "numeric_literal 1.e5",  "numeric_literal 0.0", "numeric_literal 0e0",
    });
    try expect_tokens("0x1F 0XaB 0o17 0O7 0b101 0B1 1_000", &.{
        "numeric_literal 0x1F", "numeric_literal 0XaB",  "numeric_literal 0o17",
        "numeric_literal 0O7",  "numeric_literal 0b101", "numeric_literal 0B1",
        "numeric_literal 1_000",
    });
    try expect_tokens("1_000.0_1e1_0 0x1_F 0b1_0 0o1_7 .1_1", &.{
        "numeric_literal 1_000.0_1e1_0", "numeric_literal 0x1_F", "numeric_literal 0b1_0",
        "numeric_literal 0o1_7",         "numeric_literal .1_1",
    });
    try expect_tokens("0n 10n 1_0n 0x1Fn 0o7n 0b1n", &.{
        "bigint_literal 0n",    "bigint_literal 10n",  "bigint_literal 1_0n",
        "bigint_literal 0x1Fn", "bigint_literal 0o7n", "bigint_literal 0b1n",
    });
    try expect_tokens("1..a 1\u{00A0}2 3\u{2028}4 5)", &.{
        "numeric_literal 1.", "period",            "identifier a",
        "numeric_literal 1",  "numeric_literal 2", "numeric_literal 3",
        "numeric_literal 4",  "numeric_literal 5", "right_parenthesis",
    });
}

//
// Tests the errors in numeric literals: leading zeros, misplaced separators, prefixes and exponents
// with no digits, BigInt literals that are not whole numbers, and names, digits and bytes that are
// not UTF-8 right after a literal. Method: check each error's location and message.
//
test "next_token reports broken numeric literals" {
    const leading_zero = "A module cannot have a number that starts with `0` and a digit, " ++
        "such as `010` or `08`.";
    const after = "A name or a digit cannot follow a numeric literal directly.";
    const separator = "A `_` must stand between two digits.";
    try expect_syntax_error("010", "1:1 " ++ leading_zero);
    try expect_syntax_error("08", "1:1 " ++ leading_zero);
    try expect_syntax_error("09.5", "1:1 " ++ leading_zero);
    try expect_syntax_error("08n", "1:1 " ++ leading_zero);
    try expect_syntax_error("00", "1:1 " ++ leading_zero);
    try expect_syntax_error("0_1", "1:2 A `_` cannot follow a leading `0`.");
    try expect_syntax_error("1__0", "1:3 " ++ separator);
    try expect_syntax_error("1_", "1:2 " ++ separator);
    try expect_syntax_error("1_.5", "1:2 " ++ separator);
    try expect_syntax_error("1._5", "1:3 " ++ separator);
    try expect_syntax_error("1e_1", "1:3 " ++ separator);
    try expect_syntax_error("1e1_", "1:4 " ++ separator);
    try expect_syntax_error("0x_1", "1:3 " ++ separator);
    try expect_syntax_error("0x1__2", "1:5 " ++ separator);
    try expect_syntax_error(
        "0x",
        "1:3 This number has no digits after its `0x`, `0o` or `0b` prefix.",
    );
    try expect_syntax_error(
        "0b2",
        "1:3 This number has no digits after its `0x`, `0o` or `0b` prefix.",
    );
    try expect_syntax_error(
        "0on",
        "1:3 This number has no digits after its `0x`, `0o` or `0b` prefix.",
    );
    try expect_syntax_error("1e", "1:3 This number has no digits in its exponent.");
    try expect_syntax_error("1e+", "1:4 This number has no digits in its exponent.");
    try expect_syntax_error("1en", "1:3 This number has no digits in its exponent.");
    const bigint = "A BigInt literal cannot have a decimal point or an exponent.";
    try expect_syntax_error("1.5n", "1:4 " ++ bigint);
    try expect_syntax_error(".5n", "1:3 " ++ bigint);
    try expect_syntax_error("1e3n", "1:4 " ++ bigint);
    try expect_syntax_error("1.n", "1:3 " ++ bigint);
    try expect_syntax_error("3in []", "1:2 " ++ after);
    try expect_syntax_error("0b12", "1:4 " ++ after);
    try expect_syntax_error("0o78", "1:4 " ++ after);
    try expect_syntax_error("0a", "1:2 " ++ after);
    try expect_syntax_error("1n2", "1:3 " ++ after);
    try expect_syntax_error("1.toString", "1:3 " ++ after);
    try expect_syntax_error("3\\u0061", "1:2 " ++ after);
    try expect_syntax_error("3$", "1:2 " ++ after);
    try expect_syntax_error("3\u{00E9}", "1:2 " ++ after);
    try expect_syntax_error("3\xFF", "1:2 This byte does not start a valid UTF-8 character.");
}

//
// Tests string literals: both quotes, every escape, line continuations with each line terminator,
// U+2028 and U+2029 written as they are, characters outside ASCII and surrogate escapes, which
// join into one character when they pair. Method: check each string's value.
//
test "next_token reads string literals and their escapes" {
    try expect_tokens("\"double\" 'single' \"it's\" '\"' 'a' ''", &.{
        "string_literal double",
        "string_literal single",
        "string_literal it's",
        "string_literal \"",
        "string_literal a",
        "string_literal",
    });
    try expect_tokens("'\\b\\f\\n\\r\\t\\v\\0\\'\\\"\\\\\\a\\$'", &.{
        "string_literal \x08\x0C\n\r\t\x0B\x00'\"\\a$",
    });
    try expect_tokens("'\\x41\\x7a\\u0042\\u{1F600}\\u{0000000043}\\u00e9'", &.{
        "string_literal Az\u{0042}\u{1F600}C\u{00E9}",
    });
    try expect_tokens("'a\\\nb\\\r\nc\\\rd\\\u{2028}e\\\u{2029}f'", &.{
        "string_literal abcdef",
    });
    try expect_tokens("'\u{2028}\u{2029}\u{00E9}\u{1F600}\\\u{00E9}'", &.{
        "string_literal \u{2028}\u{2029}\u{00E9}\u{1F600}\u{00E9}",
    });
    try expect_tokens("'\\uD83D\\uDE00' '\\uD800' '\\uDC00\\uD800' 'a\\uDE00'", &.{
        "string_literal \u{1F600}",
        "string_literal \xED\xA0\x80",
        "string_literal \xED\xB0\x80\xED\xA0\x80",
        "string_literal a\xED\xB8\x80",
    });
}

//
// Tests the errors in string literals: no closing quote before a line feed, a carriage return or
// the end, octal escapes and `\8` and `\9`, broken `\x` and `\u` escapes, and bytes that are not
// UTF-8. Method: check each error's location and message.
//
test "next_token reports broken string literals" {
    const unterminated = "This string literal has no closing quote on its line.";
    try expect_syntax_error("'abc", "1:1 " ++ unterminated);
    try expect_syntax_error("x 'a\nb'", "1:3 " ++ unterminated);
    try expect_syntax_error("'a\rb'", "1:1 " ++ unterminated);
    try expect_syntax_error("'a\\", "1:1 " ++ unterminated);
    try expect_syntax_error("\"a'", "1:1 " ++ unterminated);
    const octal = "A module cannot have an octal escape such as `\\1` or `\\01`.";
    try expect_syntax_error("'\\1'", "1:2 " ++ octal);
    try expect_syntax_error("'a\\7'", "1:3 " ++ octal);
    try expect_syntax_error("'\\01'", "1:2 " ++ octal);
    try expect_syntax_error("'\\08'", "1:2 " ++ octal);
    try expect_syntax_error("'\\8'", "1:2 A module cannot have the escape `\\8` or `\\9`.");
    try expect_syntax_error("'\\9'", "1:2 A module cannot have the escape `\\8` or `\\9`.");
    try expect_syntax_error("'\\x4'", "1:2 A `\\x` escape needs two hex digits.");
    try expect_syntax_error("'\\x'", "1:2 A `\\x` escape needs two hex digits.");
    try expect_syntax_error("'\\x", "1:2 A `\\x` escape needs two hex digits.");
    const unicode = "A `\\u` escape needs four hex digits, or hex digits up to `10FFFF` in braces.";
    try expect_syntax_error("'\\u004'", "1:2 " ++ unicode);
    try expect_syntax_error("'\\u{}'", "1:2 " ++ unicode);
    try expect_syntax_error("'\\u{110000}'", "1:2 " ++ unicode);
    try expect_syntax_error("'\\u{41'", "1:2 " ++ unicode);
    try expect_syntax_error("'\\u", "1:2 " ++ unicode);
    try expect_syntax_error("'a\xFF'", "1:3 This byte does not start a valid UTF-8 character.");
    try expect_syntax_error("'\\\xFF'", "1:3 This byte does not start a valid UTF-8 character.");
}

//
// Tests templates: whole templates, heads, middles and tails, `$` without `{`, cooked and raw text
// with each line terminator, carriage returns read as line feeds in both, line continuations,
// characters outside ASCII and every escape. Method: check each part's cooked and raw text.
//
test "next_token and rescan_template_continuation read templates" {
    try expect_tokens("`plain` `` `a$b$`", &.{
        "template_full plain | plain",
        "template_full  | ",
        "template_full a$b$ | a$b$",
    });
    try expect_tokens("`a${x}b${ {y} }c`", &.{
        "template_head a | a",
        "identifier x",
        "template_middle b | b",
        "left_brace",
        "identifier y",
        "right_brace",
        "template_tail c | c",
    });
    try expect_tokens("`${`${x}`}`", &.{
        "template_head  | ",
        "template_head  | ",
        "identifier x",
        "template_tail  | ",
        "template_tail  | ",
    });
    try expect_tokens("`a\nb\r\nc\rd\u{2028}e\u{2029}f\u{00E9}`", &.{
        "template_full a\nb\nc\nd\u{2028}e\u{2029}f\u{00E9} | " ++
            "a\nb\nc\nd\u{2028}e\u{2029}f\u{00E9}",
    });
    try expect_tokens("`\\\n\\\r\n\\\r\\\u{2028}\\\u{2029}`", &.{
        "template_full  | \\\n\\\n\\\n\\\u{2028}\\\u{2029}",
    });
    try expect_tokens("`\\n\\x41\\u0042\\u{43}\\0\\`\\${\\\u{00E9}`", &.{
        "template_full \nABC\x00`${\u{00E9} | \\n\\x41\\u0042\\u{43}\\0\\`\\${\\\u{00E9}",
    });
}

//
// Tests invalid escapes in templates, which only a tagged template may hold: each is read only as
// far as it is valid, the cooked text is empty, the raw text is the source and the template carries
// on after the escape. Method: check each template's raw text and that it reads as invalid.
//
test "next_token reads templates with invalid escapes" {
    try expect_tokens("`\\01` `\\1` `\\8` `\\9` `\\xg` `\\xAg` `\\x`", &.{
        "template_full invalid | \\01",
        "template_full invalid | \\1",
        "template_full invalid | \\8",
        "template_full invalid | \\9",
        "template_full invalid | \\xg",
        "template_full invalid | \\xAg",
        "template_full invalid | \\x",
    });
    try expect_tokens("`\\u0` `\\u00g` `\\u{g` `\\u{0` `\\u{10FFFFF}` `\\u{110000}${x}a`", &.{
        "template_full invalid | \\u0",
        "template_full invalid | \\u00g",
        "template_full invalid | \\u{g",
        "template_full invalid | \\u{0",
        "template_full invalid | \\u{10FFFFF}",
        "template_head invalid | \\u{110000}",
        "identifier x",
        "template_tail a | a",
    });
    try expect_tokens("`a${x}\\u{`", &.{
        "template_head a | a",
        "identifier x",
        "template_tail invalid | \\u{",
    });
}

//
// Tests the errors in templates: no closing backtick, in a whole template and in a continuation,
// and bytes that are not UTF-8. Method: check each error's location and message.
//
test "next_token and rescan_template_continuation report broken templates" {
    try expect_syntax_error("`abc", "1:5 This template has no closing backtick.");
    try expect_syntax_error("`abc\\", "1:6 This template has no closing backtick.");
    try expect_syntax_error("`abc$", "1:6 This template has no closing backtick.");
    try expect_syntax_error("`a${x}\nb", "2:2 This template has no closing backtick.");
    try expect_syntax_error("`\xFF`", "1:2 This byte does not start a valid UTF-8 character.");
    try expect_syntax_error("`\\\xFF`", "1:3 This byte does not start a valid UTF-8 character.");
}

//
// Tests regular expression literals: from `/` and `/=`, with character classes that hold `/` and
// `]`, escapes, characters outside ASCII, and every flag, ending at whitespace or a line
// terminator outside ASCII. Method: check each literal's source text.
//
test "rescan_regular_expression reads regular expression literals" {
    try expect_tokens("/ab+c/gi, /=x/, /[/]/, /[\\]/]/, /\\//dgimsuy, /a/v, /[[]/", &.{
        "regular_expression /ab+c/gi",
        "comma",
        "regular_expression /=x/",
        "comma",
        "regular_expression /[/]/",
        "comma",
        "regular_expression /[\\]/]/",
        "comma",
        "regular_expression /\\//dgimsuy",
        "comma",
        "regular_expression /a/v",
        "comma",
        "regular_expression /[[]/",
    });
    try expect_tokens("/\u{00E9}\\\u{00E9}/, /a/\u{00A0}, /b/g\u{2028}x", &.{
        "regular_expression /\u{00E9}\\\u{00E9}/",
        "comma",
        "regular_expression /a/",
        "comma",
        "regular_expression /b/g",
        "identifier x",
    });
    try expect_tokens("(/a/)", &.{
        "left_parenthesis",
        "regular_expression /a/",
        "right_parenthesis",
    });
}

//
// Tests the errors in regular expression literals: no closing `/` before a line terminator or
// the end, a backslash before a line terminator, bad, escaped and repeated flags, both `u` and
// `v`, and bytes that are not UTF-8. Method: check each error's location and message.
//
test "rescan_regular_expression reports broken regular expression literals" {
    const unterminated = "This regular expression has no closing `/`.";
    try expect_syntax_error("/abc", "1:1 " ++ unterminated);
    try expect_syntax_error("x = /a\n/", "1:5 " ++ unterminated);
    try expect_syntax_error("/a\r/", "1:1 " ++ unterminated);
    try expect_syntax_error("/a\u{2028}/", "1:1 " ++ unterminated);
    try expect_syntax_error("/[/", "1:1 " ++ unterminated);
    try expect_syntax_error("/a\\", "1:1 " ++ unterminated);
    const backslash = "A backslash in a regular expression cannot stand before a line terminator.";
    try expect_syntax_error("/a\\\n/", "1:3 " ++ backslash);
    try expect_syntax_error("/a\\\r/", "1:3 " ++ backslash);
    try expect_syntax_error("/a\\\u{2029}/", "1:3 " ++ backslash);
    try expect_syntax_error("/a/x", "1:4 This regular expression flag is invalid.");
    try expect_syntax_error("/a/G", "1:4 This regular expression flag is invalid.");
    try expect_syntax_error("/a/g\u{00E9}", "1:5 This regular expression flag is invalid.");
    try expect_syntax_error("/a/gg", "1:5 This regular expression flag is repeated.");
    try expect_syntax_error(
        "/a/\\u0067",
        "1:4 A regular expression flag cannot be written as an escape.",
    );
    try expect_syntax_error(
        "/a/uv",
        "1:4 A regular expression cannot have both the `u` and `v` flags.",
    );
    try expect_syntax_error("/\xFF/", "1:2 This byte does not start a valid UTF-8 character.");
    try expect_syntax_error("/\\\xFF/", "1:3 This byte does not start a valid UTF-8 character.");
    try expect_syntax_error("/a/\xFF", "1:4 This byte does not start a valid UTF-8 character.");
}

//
// Tests whitespace and comments between tokens: every whitespace character, `//` and `/*`
// comments with characters outside ASCII, a `#!` line at the start, which is a comment only there,
// and comments that hold line terminators setting newline_before. Method: check each token's line,
// column and newline_before.
//
test "next_token skips whitespace and comments" {
    try expect_descriptions(
        "\ta\x0B\x0Cb\u{00A0}\u{1680}\u{2000}\u{200A}\u{202F}\u{205F}\u{3000}\u{FEFF}c",
        .detailed,
        &.{
            "1:2 identifier a",
            "1:5 identifier b",
            "1:29 identifier c",
            "1:30 end_of_file",
        },
    );
    const hashbang_source = "#!/usr/bin/env jsn \u{00E9}\na // \u{00E9}\u{2028}b /* x */ c";
    try expect_descriptions(hashbang_source, .detailed, &.{
        "2:1 newline identifier a",
        "3:1 newline identifier b",
        "3:11 identifier c",
        "3:12 end_of_file",
    });
    const comment_source = "a /* \u{00E9}\n */ b /*\r\n*/ c /*\u{2029}*/ d /**/ e /***/ f";
    try expect_descriptions(comment_source, .detailed, &.{
        "1:1 identifier a",
        "2:5 newline identifier b",
        "3:4 newline identifier c",
        "4:4 newline identifier d",
        "4:11 identifier e",
        "4:19 identifier f",
        "4:20 end_of_file",
    });
    try expect_descriptions("#!x\r\na\rb\r\n\nc // d", .detailed, &.{
        "2:1 newline identifier a",
        "3:1 newline identifier b",
        "5:1 newline identifier c",
        "5:7 end_of_file",
    });
    try expect_descriptions("#!only", .detailed, &.{
        "1:7 end_of_file",
    });
    try expect_descriptions("", .detailed, &.{
        "1:1 end_of_file",
    });
    try expect_descriptions("a / b", .detailed, &.{
        "1:1 identifier a",
        "1:3 slash",
        "1:5 identifier b",
        "1:6 end_of_file",
    });
}

//
// Tests the errors between tokens: a `/*` comment with no `*/` and bytes that are not UTF-8 in
// comments and whitespace. Method: check each error's location and message.
//
test "next_token reports broken comments" {
    try expect_syntax_error("a /* b", "1:3 This comment has no closing `*/`.");
    try expect_syntax_error("/* b *", "1:1 This comment has no closing `*/`.");
    try expect_syntax_error("a\n /* \n", "2:2 This comment has no closing `*/`.");
    try expect_syntax_error("// \xFF", "1:4 This byte does not start a valid UTF-8 character.");
    try expect_syntax_error("/* \xFF */", "1:4 This byte does not start a valid UTF-8 character.");
    try expect_syntax_error("#!\xFF", "1:3 This byte does not start a valid UTF-8 character.");
    try expect_syntax_error(" \xE2\x80", "1:2 This byte does not start a valid UTF-8 character.");
}

//
// Tests the lines and columns of tokens, counted in bytes from 1, with a carriage return and line
// feed pair counted as one line terminator, and that newline_before follows the token after each
// kind of line terminator, including those in strings and templates. Method: check the detailed
// description of each token.
//
test "next_token counts lines and columns" {
    try expect_descriptions(
        "\u{00E9}t\u{00E9} x\r\n  'a\\\r\nb' y `c\rd` z\u{2028}w \"\u{2028}\" v",
        .detailed,
        &.{
            "1:1 identifier \u{00E9}t\u{00E9}",
            "1:7 identifier x",
            "2:3 newline string_literal ab",
            "3:4 identifier y",
            "3:6 template_full c\nd | c\nd",
            "4:4 identifier z",
            "5:1 newline identifier w",
            "5:3 string_literal \u{2028}",
            "6:3 identifier v",
            "6:4 end_of_file",
        },
    );
}

//
// Tests that a reader that fails at any byte makes every read return error.ReadFailed: in
// whitespace, comments, names, strings, templates, numbers, punctuators and regular expressions.
// Method: read a source with every kind of token through readers that fail at each byte in turn.
//
test "next_token and the rescans pass on read failures" {
    try expect_read_failure_at_every_byte(every_kind_source);
    try expect_read_failure_at_every_byte("a\u{00E9}\u{00E9}");
    try expect_read_failure_at_every_byte("    x");
}

//
// Tests that every allocation for token text can fail without leaking. Method: read a source with
// every kind of token with checkAllAllocationFailures, which fails each allocation in turn.
//
test "next_token and the rescans free nothing they still need when allocation fails" {
    try std.testing.checkAllAllocationFailures(
        std.testing.allocator,
        tokenize_with_allocator,
        .{every_kind_source},
    );
}

//
// Tests that the text of the token before the latest one stays valid, because the parser reads
// one token ahead. Method: read three tokens and check the first two texts.
//
test "next_token keeps the previous token's text" {
    const gpa = std.testing.allocator;
    var test_tokenizer: TestTokenizer = undefined;
    init_test_tokenizer(&test_tokenizer, "'first' `second` third", .{
        .buffer_size = 4,
    });
    defer deinit_test_tokenizer(gpa, &test_tokenizer);

    const tokenizer = &test_tokenizer.tokenizer;
    const diagnostic = &test_tokenizer.diagnostic;
    const first = try tokenizer_module.next_token(gpa, tokenizer, diagnostic);
    const second = try tokenizer_module.next_token(gpa, tokenizer, diagnostic);
    try std.testing.expectEqualStrings("first", first.text);
    try std.testing.expectEqualStrings("second", second.text);
    try std.testing.expectEqualStrings("second", second.raw);
    const third = try tokenizer_module.next_token(gpa, tokenizer, diagnostic);
    try std.testing.expectEqualStrings("second", second.text);
    try std.testing.expectEqualStrings("third", third.text);
}

//
// Tests __fail directly: it fills in the diagnostic and returns error.InvalidSyntax.
//
test "__fail fills in the diagnostic" {
    var diagnostic: Diagnostic = undefined;
    const location: diagnostic_module.SourceLocation = .{
        .line = 3,
        .column = 7,
    };
    const result = tokenizer_module.__fail(&diagnostic, location, "Message.");
    try std.testing.expectEqual(error.InvalidSyntax, result);
    try std.testing.expectEqual(3, diagnostic.location.line);
    try std.testing.expectEqual(7, diagnostic.location.column);
    try std.testing.expectEqualStrings("Message.", diagnostic.message);
}

//
// Tests __peek_byte, __advance_byte, __advance_bytes and __take_byte directly: peeking ahead
// across a refill of a 4-byte buffer, null past the end, the column after moving, and text kept
// by __take_byte.
//
test "__peek_byte and the advance functions move through the source" {
    const gpa = std.testing.allocator;
    var test_tokenizer: TestTokenizer = undefined;
    init_test_tokenizer(&test_tokenizer, "abcdef", .{
        .buffer_size = 4,
    });
    defer deinit_test_tokenizer(gpa, &test_tokenizer);

    const tokenizer = &test_tokenizer.tokenizer;
    try std.testing.expectEqual('d', try tokenizer_module.__peek_byte(tokenizer, 3));
    tokenizer_module.__advance_byte(tokenizer);
    tokenizer_module.__advance_bytes(tokenizer, 2);
    try std.testing.expectEqual(4, tokenizer.location.column);
    try std.testing.expectEqual('f', try tokenizer_module.__peek_byte(tokenizer, 2));
    try std.testing.expectEqual(null, try tokenizer_module.__peek_byte(tokenizer, 3));
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(gpa);

    try tokenizer_module.__take_byte(gpa, tokenizer, &text);
    try tokenizer_module.__take_byte(gpa, tokenizer, null);
    try std.testing.expectEqualStrings("d", text.items);
    try std.testing.expectEqual(6, tokenizer.location.column);
}

//
// Tests __advance_line_terminator directly with each line terminator: each counts one line and
// starts column 1, and a carriage return and line feed pair is one.
//
test "__advance_line_terminator counts one line for each line terminator" {
    const gpa = std.testing.allocator;
    var test_tokenizer: TestTokenizer = undefined;
    init_test_tokenizer(&test_tokenizer, "\n\r\n\r\u{2028}\u{2029}\r", .{
        .buffer_size = 4,
    });
    defer deinit_test_tokenizer(gpa, &test_tokenizer);

    const tokenizer = &test_tokenizer.tokenizer;
    for (0..6) |index| {
        try tokenizer_module.__advance_line_terminator(tokenizer);
        try std.testing.expectEqual(index + 2, tokenizer.location.line);
        try std.testing.expectEqual(1, tokenizer.location.column);
    }
    try std.testing.expectEqual(null, try tokenizer_module.__peek_byte(tokenizer, 0));
}

//
// Tests __take_character directly: it appends the character's bytes when given a list and moves
// past them either way.
//
test "__take_character appends and moves past one character" {
    const gpa = std.testing.allocator;
    var test_tokenizer: TestTokenizer = undefined;
    init_test_tokenizer(&test_tokenizer, "\u{00E9}\u{1F600}", .{
        .buffer_size = 4,
    });
    defer deinit_test_tokenizer(gpa, &test_tokenizer);

    const tokenizer = &test_tokenizer.tokenizer;
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(gpa);

    const first = try tokenizer_module.__peek_character(tokenizer, &test_tokenizer.diagnostic);
    try tokenizer_module.__take_character(gpa, tokenizer, first, &text);
    const second = try tokenizer_module.__peek_character(tokenizer, &test_tokenizer.diagnostic);
    try tokenizer_module.__take_character(gpa, tokenizer, second, null);
    try std.testing.expectEqualStrings("\u{00E9}", text.items);
    try std.testing.expectEqual(7, tokenizer.location.column);
}

//
// Tests __peek_character directly: it decodes characters of two, three and four bytes without
// moving, and refuses a stray continuation byte, an overlong encoding, an encoded surrogate, a
// code point past 10FFFF and a character cut off by the end.
//
test "__peek_character decodes UTF-8 and refuses invalid bytes" {
    const gpa = std.testing.allocator;
    const valid = [_][]const u8{ "\u{00E9}", "\u{2028}", "\u{1F600}" };
    const code_points = [_]u21{ 0xE9, 0x2028, 0x1F600 };
    for (valid, code_points) |source, code_point| {
        var test_tokenizer: TestTokenizer = undefined;
        init_test_tokenizer(&test_tokenizer, source, .{
            .buffer_size = 4,
        });
        defer deinit_test_tokenizer(gpa, &test_tokenizer);

        const character = try tokenizer_module.__peek_character(
            &test_tokenizer.tokenizer,
            &test_tokenizer.diagnostic,
        );
        try std.testing.expectEqual(code_point, character.code_point);
        try std.testing.expectEqual(source.len, character.length);
        try std.testing.expectEqual(1, test_tokenizer.tokenizer.location.column);
    }
    const invalid = [_][]const u8{
        "\x80",
        "\xC0\xAF",
        "\xED\xA0\x80",
        "\xF4\x90\x80\x80",
        "\xE2\x80",
    };
    for (invalid) |source| {
        var test_tokenizer: TestTokenizer = undefined;
        init_test_tokenizer(&test_tokenizer, source, .{
            .buffer_size = 4,
        });
        defer deinit_test_tokenizer(gpa, &test_tokenizer);

        const result = tokenizer_module.__peek_character(
            &test_tokenizer.tokenizer,
            &test_tokenizer.diagnostic,
        );
        try std.testing.expectError(error.InvalidSyntax, result);
        try std.testing.expectEqualStrings(
            "This byte does not start a valid UTF-8 character.",
            test_tokenizer.diagnostic.message,
        );
    }
}

//
// Tests __is_whitespace_code_point and __is_line_terminator_code_point directly against the
// whitespace and line terminators of the specification and some characters that are neither.
//
test "__is_whitespace_code_point and __is_line_terminator_code_point" {
    const whitespace = [_]u21{
        0x09, 0x0B, 0x0C, 0x20, 0xA0, 0x1680, 0x2000, 0x2005, 0x200A, 0x202F, 0x205F, 0x3000,
        0xFEFF,
    };
    for (whitespace) |code_point| {
        try std.testing.expect(tokenizer_module.__is_whitespace_code_point(code_point));
        try std.testing.expect(!tokenizer_module.__is_line_terminator_code_point(code_point));
    }
    const line_terminators = [_]u21{ '\n', '\r', 0x2028, 0x2029 };
    for (line_terminators) |code_point| {
        try std.testing.expect(tokenizer_module.__is_line_terminator_code_point(code_point));
        try std.testing.expect(!tokenizer_module.__is_whitespace_code_point(code_point));
    }
    const neither = [_]u21{ 'a', 0x180E, 0x200B, 0x200C, 0x2027, 0xE9 };
    for (neither) |code_point| {
        try std.testing.expect(!tokenizer_module.__is_whitespace_code_point(code_point));
        try std.testing.expect(!tokenizer_module.__is_line_terminator_code_point(code_point));
    }
}

//
// Tests __next_token_skip_hashbang directly: it skips a `#!` line at the start up to its line
// terminator and leaves any other start alone.
//
test "__next_token_skip_hashbang skips only a #! line" {
    const gpa = std.testing.allocator;
    const sources = [_][]const u8{ "#!a b\nc", "#a", "x" };
    const columns = [_]u64{ 6, 1, 1 };
    for (sources, columns) |source, column| {
        var test_tokenizer: TestTokenizer = undefined;
        init_test_tokenizer(&test_tokenizer, source, .{
            .buffer_size = 4,
        });
        defer deinit_test_tokenizer(gpa, &test_tokenizer);

        try tokenizer_module.__next_token_skip_hashbang(
            &test_tokenizer.tokenizer,
            &test_tokenizer.diagnostic,
        );
        try std.testing.expectEqual(column, test_tokenizer.tokenizer.location.column);
        try std.testing.expectEqual(1, test_tokenizer.tokenizer.location.line);
    }
}

//
// Tests __skip_single_line_comment directly: it stops at each kind of line terminator, which it
// leaves, and at the end of the source.
//
test "__skip_single_line_comment stops at the line terminator" {
    const gpa = std.testing.allocator;
    const sources = [_][]const u8{
        "// a\nb", "// a\rb", "// \u{00E9}\u{2028}b", "// a\u{2029}", "// end",
    };
    const columns = [_]u64{ 5, 5, 6, 5, 7 };
    for (sources, columns) |source, column| {
        var test_tokenizer: TestTokenizer = undefined;
        init_test_tokenizer(&test_tokenizer, source, .{
            .buffer_size = 4,
        });
        defer deinit_test_tokenizer(gpa, &test_tokenizer);

        const tokenizer = &test_tokenizer.tokenizer;
        _ = try tokenizer_module.__peek_byte(tokenizer, 1);
        try tokenizer_module.__skip_single_line_comment(tokenizer, &test_tokenizer.diagnostic);
        try std.testing.expectEqual(column, tokenizer.location.column);
        try std.testing.expectEqual(1, tokenizer.location.line);
    }
}

//
// Tests __next_token_skip_whitespace_and_comments directly: it skips to the next token, sets
// newline_before only when a line terminator came first, and leaves a `/` that starts no comment.
//
test "__next_token_skip_whitespace_and_comments stops at the next token" {
    const gpa = std.testing.allocator;
    const sources = [_][]const u8{ "  /* */ x", " \r /**/ /", "\u{2028}\u{00A0}x", "\u{00E9}" };
    const columns = [_]u64{ 9, 7, 3, 1 };
    const newlines = [_]bool{ false, true, true, false };
    for (sources, columns, newlines) |source, column, newline| {
        var test_tokenizer: TestTokenizer = undefined;
        init_test_tokenizer(&test_tokenizer, source, .{
            .buffer_size = 4,
        });
        defer deinit_test_tokenizer(gpa, &test_tokenizer);

        var newline_before = false;
        try tokenizer_module.__next_token_skip_whitespace_and_comments(
            &test_tokenizer.tokenizer,
            &newline_before,
            &test_tokenizer.diagnostic,
        );
        try std.testing.expectEqual(column, test_tokenizer.tokenizer.location.column);
        try std.testing.expectEqual(newline, newline_before);
    }
}

//
// Tests __skip_ascii_whitespace_run directly: it takes spaces, tabs, vertical tabs, form feeds and
// line feeds across several buffer refills, counting lines and columns, and stops at anything
// else, including a carriage return.
//
test "__skip_ascii_whitespace_run takes whitespace across refills" {
    const gpa = std.testing.allocator;
    var test_tokenizer: TestTokenizer = undefined;
    init_test_tokenizer(&test_tokenizer, " \t\x0B\x0C  \n    \n   \rx", .{
        .buffer_size = 4,
    });
    defer deinit_test_tokenizer(gpa, &test_tokenizer);

    const tokenizer = &test_tokenizer.tokenizer;
    var newline_before = false;
    try tokenizer_module.__skip_ascii_whitespace_run(tokenizer, &newline_before);
    try std.testing.expect(newline_before);
    try std.testing.expectEqual(3, tokenizer.location.line);
    try std.testing.expectEqual(4, tokenizer.location.column);
    try std.testing.expectEqual('\r', try tokenizer_module.__peek_byte(tokenizer, 0));
}

//
// Tests __skip_block_comment directly: it skips to just past `*/`, counting the lines of every
// kind of line terminator in it, and reports a comment with no `*/` at the comment's start.
//
test "__skip_block_comment skips past the closing */" {
    const gpa = std.testing.allocator;
    var test_tokenizer: TestTokenizer = undefined;
    init_test_tokenizer(&test_tokenizer, "/* a\n\r\n\r\u{2028}\u{00E9} ** */x", .{
        .buffer_size = 4,
    });
    defer deinit_test_tokenizer(gpa, &test_tokenizer);

    const tokenizer = &test_tokenizer.tokenizer;
    var newline_before = false;
    _ = try tokenizer_module.__peek_byte(tokenizer, 1);
    try tokenizer_module.__skip_block_comment(
        tokenizer,
        &newline_before,
        &test_tokenizer.diagnostic,
    );
    try std.testing.expect(newline_before);
    try std.testing.expectEqual(5, tokenizer.location.line);
    try std.testing.expectEqual(9, tokenizer.location.column);
    try std.testing.expectEqual('x', try tokenizer_module.__peek_byte(tokenizer, 0));

    var unclosed: TestTokenizer = undefined;
    init_test_tokenizer(&unclosed, "/* a", .{
        .buffer_size = 4,
    });
    defer deinit_test_tokenizer(gpa, &unclosed);

    _ = try tokenizer_module.__peek_byte(&unclosed.tokenizer, 1);
    const result = tokenizer_module.__skip_block_comment(
        &unclosed.tokenizer,
        &newline_before,
        &unclosed.diagnostic,
    );
    try std.testing.expectError(error.InvalidSyntax, result);
    try std.testing.expectEqual(1, unclosed.diagnostic.location.column);
}

//
// Tests __peek_run, __skip_run and __take_run directly: a run spans buffer refills, stops at the
// first byte outside it and at the end of the source, and __take_run copies it to both lists.
//
test "__peek_run, __skip_run and __take_run take whole runs" {
    const gpa = std.testing.allocator;
    var test_tokenizer: TestTokenizer = undefined;
    init_test_tokenizer(&test_tokenizer, "abcdefgh*ijklm", .{
        .buffer_size = 4,
    });
    defer deinit_test_tokenizer(gpa, &test_tokenizer);

    const tokenizer = &test_tokenizer.tokenizer;
    const is_block_comment_byte = tokenizer_module.__is_block_comment_byte;
    const first = try tokenizer_module.__peek_run(tokenizer, is_block_comment_byte);
    try std.testing.expectEqualStrings("abcd", first);
    try tokenizer_module.__skip_run(tokenizer, is_block_comment_byte);
    try std.testing.expectEqual(9, tokenizer.location.column);
    const empty = try tokenizer_module.__peek_run(tokenizer, is_block_comment_byte);
    try std.testing.expectEqual(0, empty.len);
    tokenizer_module.__advance_byte(tokenizer);
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(gpa);

    var raw: std.ArrayList(u8) = .empty;
    defer raw.deinit(gpa);

    const is_template_byte = tokenizer_module.__is_template_byte;
    try tokenizer_module.__take_run(gpa, tokenizer, is_template_byte, &text, &raw);
    try std.testing.expectEqualStrings("ijklm", text.items);
    try std.testing.expectEqualStrings("ijklm", raw.items);
    const end = try tokenizer_module.__peek_run(tokenizer, is_template_byte);
    try std.testing.expectEqual(0, end.len);
}

//
// Tests the run byte functions directly: each takes ordinary ASCII bytes and refuses its own stop
// bytes, every line terminator byte and every byte outside ASCII.
//
test "the run byte functions refuse their stop bytes" {
    const functions = [_]*const fn (u8) bool{
        tokenizer_module.__is_single_line_comment_byte,
        tokenizer_module.__is_block_comment_byte,
        tokenizer_module.__is_double_quoted_string_byte,
        tokenizer_module.__is_single_quoted_string_byte,
        tokenizer_module.__is_template_byte,
        tokenizer_module.__is_regular_expression_byte,
        tokenizer_module.__is_identifier_part_ascii_byte,
    };
    const stops = [_][]const u8{ "", "*", "\"\\", "'\\", "`$\\", "\\[]/", " -#\\" };
    for (functions, stops) |function, stop| {
        try std.testing.expect(function('a'));
        try std.testing.expect(function('_'));
        try std.testing.expect(!function('\n'));
        try std.testing.expect(!function('\r'));
        try std.testing.expect(!function(0x80));
        try std.testing.expect(!function(0xFF));
        for (stop) |byte| {
            try std.testing.expect(!function(byte));
        }
    }
    try std.testing.expect(tokenizer_module.__is_identifier_part_ascii_byte('9'));
    try std.testing.expect(tokenizer_module.__is_identifier_part_ascii_byte('$'));
    try std.testing.expect(tokenizer_module.__is_double_quoted_string_byte('\''));
    try std.testing.expect(tokenizer_module.__is_single_quoted_string_byte('"'));
}

//
// Tests __is_at_identifier_start directly: ASCII letters, `$`, `_`, a backslash and characters
// outside ASCII start a name; digits, punctuation, whitespace outside ASCII, U+200C and the end of
// the source do not.
//
test "__is_at_identifier_start" {
    const gpa = std.testing.allocator;
    const sources = [_][]const u8{
        "a", "Z", "$", "_", "\\", "\u{00E9}", "1", "-", "\u{3000}", "\u{200C}", "",
    };
    const results = [_]bool{
        true, true, true, true, true, true, false, false, false, false, false,
    };
    for (sources, results) |source, expected| {
        var test_tokenizer: TestTokenizer = undefined;
        init_test_tokenizer(&test_tokenizer, source, .{
            .buffer_size = 4,
        });
        defer deinit_test_tokenizer(gpa, &test_tokenizer);

        const result = try tokenizer_module.__is_at_identifier_start(
            &test_tokenizer.tokenizer,
            &test_tokenizer.diagnostic,
        );
        try std.testing.expectEqual(expected, result);
    }
}

//
// Tests __read_identifier_name directly: it reads ASCII runs, escapes and characters outside
// ASCII, stops at whitespace outside ASCII and at punctuation, and returns whether it saw an
// escape.
//
test "__read_identifier_name reads a whole name" {
    const gpa = std.testing.allocator;
    const sources = [_][]const u8{ "abc\\u0064e\u{00E9}f.", "x\u{3000}y", "\u{00E9}" };
    const names = [_][]const u8{ "abcde\u{00E9}f", "x", "\u{00E9}" };
    const escapes = [_]bool{ true, false, false };
    for (sources, names, escapes) |source, name, escaped| {
        var test_tokenizer: TestTokenizer = undefined;
        init_test_tokenizer(&test_tokenizer, source, .{
            .buffer_size = 4,
        });
        defer deinit_test_tokenizer(gpa, &test_tokenizer);

        var text: std.ArrayList(u8) = .empty;
        defer text.deinit(gpa);

        const is_escaped = try tokenizer_module.__read_identifier_name(
            gpa,
            &test_tokenizer.tokenizer,
            &text,
            &test_tokenizer.diagnostic,
        );
        try std.testing.expectEqualStrings(name, text.items);
        try std.testing.expectEqual(escaped, is_escaped);
    }
}

//
// Tests __is_identifier_code_point directly at the start of a name and after it, in ASCII and
// outside it.
//
test "__is_identifier_code_point" {
    const is_identifier_code_point = tokenizer_module.__is_identifier_code_point;
    try std.testing.expect(is_identifier_code_point('a', true));
    try std.testing.expect(is_identifier_code_point('$', true));
    try std.testing.expect(is_identifier_code_point('_', true));
    try std.testing.expect(!is_identifier_code_point('1', true));
    try std.testing.expect(is_identifier_code_point('1', false));
    try std.testing.expect(!is_identifier_code_point('-', false));
    try std.testing.expect(is_identifier_code_point(0xE9, true));
    try std.testing.expect(is_identifier_code_point(0x1D400, true));
    try std.testing.expect(!is_identifier_code_point(0x1F600, true));
    try std.testing.expect(!is_identifier_code_point(0x2E2F, false));
    try std.testing.expect(is_identifier_code_point(0x300, false));
    try std.testing.expect(!is_identifier_code_point(0x300, true));
    try std.testing.expect(!is_identifier_code_point(0x200C, true));
    try std.testing.expect(is_identifier_code_point(0x200C, false));
    try std.testing.expect(!is_identifier_code_point(0x200D, true));
    try std.testing.expect(is_identifier_code_point(0x200D, false));
    try std.testing.expect(!is_identifier_code_point(0xA0, false));
    try std.testing.expect(!is_identifier_code_point(0x2029, false));
    try std.testing.expect(!is_identifier_code_point(0xD800, false));
    try std.testing.expect(!is_identifier_code_point(0xDFFF, false));
}

//
// Tests __read_unicode_escape directly: four hex digits, braced forms with leading zeros, and each
// broken form, which returns null; the raw text it reads is appended when a list is given.
//
test "__read_unicode_escape reads four digits or a braced code point" {
    const gpa = std.testing.allocator;
    const sources = [_][]const u8{
        "\\u0041", "\\u{1F600}", "\\u{000041}", "\\u004", "\\u{}", "\\u{110000}", "\\u{41", "\\u",
    };
    const results = [_]?u21{ 0x41, 0x1F600, 0x41, null, null, null, null, null };
    const raws = [_][]const u8{ "0041", "{1F600}", "{000041}", "004", "{", "{11000", "{41", "" };
    for (sources, results, raws) |source, expected, expected_raw| {
        var test_tokenizer: TestTokenizer = undefined;
        init_test_tokenizer(&test_tokenizer, source, .{
            .buffer_size = 4,
        });
        defer deinit_test_tokenizer(gpa, &test_tokenizer);

        var raw: std.ArrayList(u8) = .empty;
        defer raw.deinit(gpa);

        _ = try tokenizer_module.__peek_byte(&test_tokenizer.tokenizer, 1);
        tokenizer_module.__advance_bytes(&test_tokenizer.tokenizer, 2);
        const result = try tokenizer_module.__read_unicode_escape(
            gpa,
            &test_tokenizer.tokenizer,
            &raw,
        );
        try std.testing.expectEqual(expected, result);
        try std.testing.expectEqualStrings(expected_raw, raw.items);
    }
}

//
// Tests __append_code_point directly: ASCII, characters of two to four bytes, a lone surrogate as
// WTF-8, and a low surrogate after a high one joined into one character, but not after other text.
//
test "__append_code_point writes WTF-8 and joins surrogate pairs" {
    const gpa = std.testing.allocator;
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(gpa);

    try tokenizer_module.__append_code_point(gpa, &text, 'A');
    try tokenizer_module.__append_code_point(gpa, &text, 0xE9);
    try tokenizer_module.__append_code_point(gpa, &text, 0x1F600);
    try tokenizer_module.__append_code_point(gpa, &text, 0xD83D);
    try tokenizer_module.__append_code_point(gpa, &text, 0xDE00);
    try std.testing.expectEqualStrings("A\u{00E9}\u{1F600}\u{1F600}", text.items);
    text.clearRetainingCapacity();
    try tokenizer_module.__append_code_point(gpa, &text, 0xDE00);
    try tokenizer_module.__append_code_point(gpa, &text, 0x4E2D);
    try tokenizer_module.__append_code_point(gpa, &text, 0xDE00);
    try std.testing.expectEqualStrings("\xED\xB8\x80\u{4E2D}\xED\xB8\x80", text.items);
}

//
// Tests __next_token_string_literal directly: it reads a whole string with its escapes and stops
// after the closing quote.
//
test "__next_token_string_literal reads one string literal" {
    const gpa = std.testing.allocator;
    var test_tokenizer: TestTokenizer = undefined;
    init_test_tokenizer(&test_tokenizer, "'a\\tb\u{00E9}\"' x", .{
        .buffer_size = 4,
    });
    defer deinit_test_tokenizer(gpa, &test_tokenizer);

    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(gpa);

    try tokenizer_module.__next_token_string_literal(
        gpa,
        &test_tokenizer.tokenizer,
        &text,
        &test_tokenizer.diagnostic,
    );
    try std.testing.expectEqualStrings("a\tb\u{00E9}\"", text.items);
    const after = try tokenizer_module.__peek_byte(&test_tokenizer.tokenizer, 0);
    try std.testing.expectEqual(' ', after);
}

//
// Tests __next_token_string_literal_escape_message directly: null for a valid escape and a message
// for each broken one.
//
test "__next_token_string_literal_escape_message" {
    const escape_message = tokenizer_module.__next_token_string_literal_escape_message;
    try std.testing.expectEqual(null, escape_message(.valid));
    for ([_]EscapeResult{
        .legacy_octal,
        .non_octal_decimal,
        .invalid_hexadecimal,
        .invalid_unicode,
    }) |result| {
        const message = escape_message(result).?;
        try std.testing.expect(message.len > 0);
        try std.testing.expectEqual('.', message[message.len - 1]);
    }
}

//
// Tests __read_escape directly: each kind of escape, what it appends to the cooked and raw text,
// and how far it reads.
//
test "__read_escape reads each kind of escape" {
    const gpa = std.testing.allocator;
    const sources = [_][]const u8{
        "\\n", "\\\r\n", "\\0", "\\01", "\\3", "\\9", "\\x41", "\\x4g", "\\u{41}", "\\u4", "\\q",
        "\\\u{00E9}", "\\\u{2028}", "\\",
    };
    const results = [_]EscapeResult{
        .valid,         .valid,         .valid, .legacy_octal, .legacy_octal,
        .non_octal_decimal, .valid,     .invalid_hexadecimal, .valid,
        .invalid_unicode, .valid,       .valid, .valid,        .valid,
    };
    const texts = [_][]const u8{
        "\n", "", "\x00", "", "", "", "A", "", "A", "", "q", "\u{00E9}", "", "",
    };
    const raws = [_][]const u8{
        "\\n", "\\\n", "\\0", "\\0", "\\3", "\\9", "\\x41", "\\x4", "\\u{41}", "\\u4", "\\q",
        "\\\u{00E9}", "\\\u{2028}", "\\",
    };
    for (sources, results, texts, raws) |source, expected, expected_text, expected_raw| {
        var test_tokenizer: TestTokenizer = undefined;
        init_test_tokenizer(&test_tokenizer, source, .{
            .buffer_size = 4,
        });
        defer deinit_test_tokenizer(gpa, &test_tokenizer);

        var text: std.ArrayList(u8) = .empty;
        defer text.deinit(gpa);

        var raw: std.ArrayList(u8) = .empty;
        defer raw.deinit(gpa);

        const result = try tokenizer_module.__read_escape(
            gpa,
            &test_tokenizer.tokenizer,
            &text,
            &raw,
            &test_tokenizer.diagnostic,
        );
        try std.testing.expectEqual(expected, result);
        try std.testing.expectEqualStrings(expected_text, text.items);
        try std.testing.expectEqualStrings(expected_raw, raw.items);
    }
}

//
// Tests __read_template_part directly: it reads to `${` as a template_middle and to the backtick
// as a template_tail, filling in the token's text and raw text.
//
test "__read_template_part reads one part of a template" {
    const gpa = std.testing.allocator;
    const sources = [_][]const u8{ "a\\x41${", "b\r\\u{`" };
    const kinds = [_]Token.Kind{ .template_middle, .template_tail };
    const texts = [_][]const u8{ "aA", "" };
    const raws = [_][]const u8{ "a\\x41", "b\n\\u{" };
    for (sources, kinds, texts, raws) |source, kind, expected_text, expected_raw| {
        var test_tokenizer: TestTokenizer = undefined;
        init_test_tokenizer(&test_tokenizer, source, .{
            .buffer_size = 4,
        });
        defer deinit_test_tokenizer(gpa, &test_tokenizer);

        var text: std.ArrayList(u8) = .empty;
        defer text.deinit(gpa);

        var raw: std.ArrayList(u8) = .empty;
        defer raw.deinit(gpa);

        var token: Token = .{
            .kind = .right_brace,
            .location = test_tokenizer.tokenizer.location,
            .newline_before = false,
            .keyword = .none,
            .is_escaped = false,
            .invalid_escape = false,
            .text = "",
            .raw = "",
        };
        const result = try tokenizer_module.__read_template_part(
            gpa,
            &test_tokenizer.tokenizer,
            &text,
            &raw,
            &token,
            &test_tokenizer.diagnostic,
        );
        try std.testing.expectEqual(kind, result);
        try std.testing.expectEqualStrings(expected_text, token.text);
        try std.testing.expectEqualStrings(expected_raw, token.raw);
        try std.testing.expectEqual(expected_text.len == 0, token.invalid_escape);
    }
}

//
// Tests __next_token_number, __next_token_number_decimal and __next_token_number_check_end
// directly: each reads one literal and stops before the punctuator after it.
//
test "__next_token_number reads one literal" {
    const gpa = std.testing.allocator;
    const sources = [_][]const u8{ "0x1Fn;", "1.5e3;", "12n;", ".5;" };
    const kinds = [_]Token.Kind{
        .bigint_literal,
        .numeric_literal,
        .bigint_literal,
        .numeric_literal,
    };
    const texts = [_][]const u8{ "0x1Fn", "1.5e3", "12n", ".5" };
    for (sources, kinds, texts) |source, kind, expected_text| {
        var test_tokenizer: TestTokenizer = undefined;
        init_test_tokenizer(&test_tokenizer, source, .{
            .buffer_size = 4,
        });
        defer deinit_test_tokenizer(gpa, &test_tokenizer);

        var text: std.ArrayList(u8) = .empty;
        defer text.deinit(gpa);

        const result = try tokenizer_module.__next_token_number(
            gpa,
            &test_tokenizer.tokenizer,
            &text,
            &test_tokenizer.diagnostic,
        );
        try std.testing.expectEqual(kind, result);
        try std.testing.expectEqualStrings(expected_text, text.items);
        const after = try tokenizer_module.__peek_byte(&test_tokenizer.tokenizer, 0);
        try std.testing.expectEqual(';', after);
    }
    var decimal: TestTokenizer = undefined;
    init_test_tokenizer(&decimal, "7.0;", .{
        .buffer_size = 4,
    });
    defer deinit_test_tokenizer(gpa, &decimal);

    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(gpa);

    const kind = try tokenizer_module.__next_token_number_decimal(
        gpa,
        &decimal.tokenizer,
        &text,
        &decimal.diagnostic,
    );
    try std.testing.expectEqual(.numeric_literal, kind);
    try std.testing.expectEqualStrings("7.0", text.items);
    try tokenizer_module.__next_token_number_check_end(&decimal.tokenizer, &decimal.diagnostic);
}

//
// Tests __read_digits directly: it counts digits of each radix, keeps separators in the text and
// stops at the first byte that is not a digit of the radix.
//
test "__read_digits reads digits and separators of a radix" {
    const gpa = std.testing.allocator;
    const sources = [_][]const u8{ "1_01_1z", "7_78", "9_09a", "fF_0g", "z" };
    const radixes = [_]u8{ 2, 8, 10, 16, 10 };
    const counts = [_]u32{ 4, 2, 3, 3, 0 };
    const texts = [_][]const u8{ "1_01_1", "7_7", "9_09", "fF_0", "" };
    for (sources, radixes, counts, texts) |source, radix, expected_count, expected_text| {
        var test_tokenizer: TestTokenizer = undefined;
        init_test_tokenizer(&test_tokenizer, source, .{
            .buffer_size = 4,
        });
        defer deinit_test_tokenizer(gpa, &test_tokenizer);

        var text: std.ArrayList(u8) = .empty;
        defer text.deinit(gpa);

        const count = try tokenizer_module.__read_digits(
            gpa,
            &test_tokenizer.tokenizer,
            &text,
            radix,
            &test_tokenizer.diagnostic,
        );
        try std.testing.expectEqual(expected_count, count);
        try std.testing.expectEqualStrings(expected_text, text.items);
    }
}

//
// Tests __next_token_punctuator directly: it reads the longest punctuator and refuses a byte that
// starts none.
//
test "__next_token_punctuator reads the longest punctuator" {
    const gpa = std.testing.allocator;
    var test_tokenizer: TestTokenizer = undefined;
    init_test_tokenizer(&test_tokenizer, ">>>=>@", .{
        .buffer_size = 4,
    });
    defer deinit_test_tokenizer(gpa, &test_tokenizer);

    const tokenizer = &test_tokenizer.tokenizer;
    const diagnostic = &test_tokenizer.diagnostic;
    try std.testing.expectEqual(
        .greater_greater_greater_equal,
        try tokenizer_module.__next_token_punctuator(tokenizer, diagnostic),
    );
    try std.testing.expectEqual(
        .greater,
        try tokenizer_module.__next_token_punctuator(tokenizer, diagnostic),
    );
    try std.testing.expectError(
        error.InvalidSyntax,
        tokenizer_module.__next_token_punctuator(tokenizer, diagnostic),
    );
}

//
// Tests __punctuator_of and __punctuator_length directly: every punctuator's text maps to its kind
// and its length is the length of its text, with 0 bytes past the end of the source.
//
test "__punctuator_of and __punctuator_length agree with each punctuator's text" {
    const texts = [_][]const u8{
        "{",   "}",   "(",   ")",   "[",   "]",   ".",   "...", ";",   ",",   "<",   ">",
        "<=",  ">=",  "==",  "!=",  "===", "!==", "+",   "-",   "*",   "**",  "/",   "%",
        "++",  "--",  "<<",  ">>",  ">>>", "&",   "|",   "^",   "!",   "~",   "&&",  "||",
        "??",  "?",   "?.",  ":",   "=",   "+=",  "-=",  "*=",  "**=", "/=",  "%=",  "<<=",
        ">>=", ">>>=", "&=", "|=",  "^=",  "&&=", "||=", "??=", "=>",
    };
    const kinds = [_]Token.Kind{
        .left_brace,          .right_brace,          .left_parenthesis,  .right_parenthesis,
        .left_bracket,        .right_bracket,        .period,            .ellipsis,
        .semicolon,           .comma,                .less,              .greater,
        .less_equal,          .greater_equal,        .equal_equal,       .bang_equal,
        .equal_equal_equal,   .bang_equal_equal,     .plus,              .minus,
        .star,                .star_star,            .slash,             .percent,
        .plus_plus,           .minus_minus,          .less_less,         .greater_greater,
        .greater_greater_greater, .ampersand,        .pipe,              .caret,
        .bang,                .tilde,                .ampersand_ampersand, .pipe_pipe,
        .question_question,   .question,             .question_period,   .colon,
        .equal,               .plus_equal,           .minus_equal,       .star_equal,
        .star_star_equal,     .slash_equal,          .percent_equal,     .less_less_equal,
        .greater_greater_equal, .greater_greater_greater_equal, .ampersand_equal, .pipe_equal,
        .caret_equal,         .ampersand_ampersand_equal, .pipe_pipe_equal,
        .question_question_equal,
        .arrow,
    };
    for (texts, kinds) |text, kind| {
        var bytes: [4]u8 = @splat(0);
        @memcpy(bytes[0..text.len], text);
        try std.testing.expectEqual(kind, tokenizer_module.__punctuator_of(bytes).?);
        try std.testing.expectEqual(text.len, tokenizer_module.__punctuator_length(kind));
    }
    try std.testing.expectEqual(.question, tokenizer_module.__punctuator_of("?.5\x00".*).?);
    try std.testing.expectEqual(null, tokenizer_module.__punctuator_of("@abc".*));
    try std.testing.expectEqual(1, tokenizer_module.__punctuator_length(.identifier));
}

//
// Tests __rescan_regular_expression_body and __rescan_regular_expression_flags directly: the body
// ends at the `/` after a class and the flags stop at a byte that is no identifier part.
//
test "__rescan_regular_expression_body and __rescan_regular_expression_flags" {
    const gpa = std.testing.allocator;
    var test_tokenizer: TestTokenizer = undefined;
    init_test_tokenizer(&test_tokenizer, "a[/]b/gu;", .{
        .buffer_size = 4,
    });
    defer deinit_test_tokenizer(gpa, &test_tokenizer);

    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(gpa);

    try text.append(gpa, '/');
    try tokenizer_module.__rescan_regular_expression_body(
        gpa,
        &test_tokenizer.tokenizer,
        &text,
        test_tokenizer.tokenizer.location,
        &test_tokenizer.diagnostic,
    );
    try std.testing.expectEqualStrings("/a[/]b/", text.items);
    try tokenizer_module.__rescan_regular_expression_flags(
        gpa,
        &test_tokenizer.tokenizer,
        &text,
        &test_tokenizer.diagnostic,
    );
    try std.testing.expectEqualStrings("/a[/]b/gu", text.items);
    const after = try tokenizer_module.__peek_byte(&test_tokenizer.tokenizer, 0);
    try std.testing.expectEqual(';', after);
}

//
// Tests rescan_template_continuation directly: after the `}` that ends a substitution it reads a
// template_middle up to the next `${`, then a template_tail up to the closing backtick, each with
// its own text and the location of its `}`.
//
test "rescan_template_continuation reads a middle and a tail" {
    const gpa = std.testing.allocator;
    var test_tokenizer: TestTokenizer = undefined;
    init_test_tokenizer(&test_tokenizer, "}ab${}cd`;", .{
        .buffer_size = 4,
    });
    defer deinit_test_tokenizer(gpa, &test_tokenizer);

    const tokenizer = &test_tokenizer.tokenizer;
    const diagnostic = &test_tokenizer.diagnostic;
    const first = try tokenizer_module.next_token(gpa, tokenizer, diagnostic);
    try std.testing.expectEqual(.right_brace, first.kind);
    const middle = try tokenizer_module.rescan_template_continuation(
        gpa,
        tokenizer,
        first,
        diagnostic,
    );
    try std.testing.expectEqual(.template_middle, middle.kind);
    try std.testing.expectEqualStrings("ab", middle.text);
    try std.testing.expectEqual(1, middle.location.column);
    const second = try tokenizer_module.next_token(gpa, tokenizer, diagnostic);
    try std.testing.expectEqual(.right_brace, second.kind);
    const tail = try tokenizer_module.rescan_template_continuation(
        gpa,
        tokenizer,
        second,
        diagnostic,
    );
    try std.testing.expectEqual(.template_tail, tail.kind);
    try std.testing.expectEqualStrings("cd", tail.text);
    try std.testing.expectEqual(6, tail.location.column);
    const after = try tokenizer_module.next_token(gpa, tokenizer, diagnostic);
    try std.testing.expectEqual(.semicolon, after.kind);
}

//
// Tests rescan_template_continuation directly on a template that never closes: it reports the
// missing backtick at the end of the input, where the backtick could go.
//
test "rescan_template_continuation reports a template with no closing backtick" {
    const gpa = std.testing.allocator;
    var test_tokenizer: TestTokenizer = undefined;
    init_test_tokenizer(&test_tokenizer, "}abc", .{
        .buffer_size = 4,
    });
    defer deinit_test_tokenizer(gpa, &test_tokenizer);

    const tokenizer = &test_tokenizer.tokenizer;
    const diagnostic = &test_tokenizer.diagnostic;
    const brace = try tokenizer_module.next_token(gpa, tokenizer, diagnostic);
    try std.testing.expectError(
        error.InvalidSyntax,
        tokenizer_module.rescan_template_continuation(gpa, tokenizer, brace, diagnostic),
    );
    const message = "This template has no closing backtick.";
    try std.testing.expectEqualStrings(message, diagnostic.message);
    try std.testing.expectEqual(1, diagnostic.location.line);
    try std.testing.expectEqual(5, diagnostic.location.column);
}

//
// Tests __next_token_number directly on the prefixed radixes it reads itself: each of `0b`, `0o`
// and `0x` in both cases, with and without the `n` of a BigInt literal.
//
test "__next_token_number reads every radix prefix" {
    const gpa = std.testing.allocator;
    const sources = [_][]const u8{ "0b101;", "0B1n;", "0o17;", "0O7n;", "0XfF;", "0x0n;" };
    const kinds = [_]Token.Kind{
        .numeric_literal,
        .bigint_literal,
        .numeric_literal,
        .bigint_literal,
        .numeric_literal,
        .bigint_literal,
    };
    for (sources, kinds) |source, kind| {
        var test_tokenizer: TestTokenizer = undefined;
        init_test_tokenizer(&test_tokenizer, source, .{
            .buffer_size = 4,
        });
        defer deinit_test_tokenizer(gpa, &test_tokenizer);

        var text: std.ArrayList(u8) = .empty;
        defer text.deinit(gpa);

        const result = try tokenizer_module.__next_token_number(
            gpa,
            &test_tokenizer.tokenizer,
            &text,
            &test_tokenizer.diagnostic,
        );
        try std.testing.expectEqual(kind, result);
        try std.testing.expectEqualStrings(source[0 .. source.len - 1], text.items);
    }
}

//
// Tests __next_token_number directly on each literal it refuses: a leading `0` before a digit or a
// `_`, a prefix with no digits, a prefix digit of the wrong radix and a name right after it. Each
// error's message and column are checked.
//
test "__next_token_number reports each broken literal" {
    const gpa = std.testing.allocator;
    const sources = [_][]const u8{ "010", "08", "0_1", "0x;", "0b2", "0o8", "0x1g", "1_" };
    const expected = [_][]const u8{
        "1:1 A module cannot have a number that starts with `0` and a digit, such as `010` or " ++
            "`08`.",
        "1:1 A module cannot have a number that starts with `0` and a digit, such as `010` or " ++
            "`08`.",
        "1:2 A `_` cannot follow a leading `0`.",
        "1:3 This number has no digits after its `0x`, `0o` or `0b` prefix.",
        "1:3 This number has no digits after its `0x`, `0o` or `0b` prefix.",
        "1:3 This number has no digits after its `0x`, `0o` or `0b` prefix.",
        "1:4 A name or a digit cannot follow a numeric literal directly.",
        "1:2 A `_` must stand between two digits.",
    };
    for (sources, expected) |source, expected_error| {
        var test_tokenizer: TestTokenizer = undefined;
        init_test_tokenizer(&test_tokenizer, source, .{
            .buffer_size = 4,
        });
        defer deinit_test_tokenizer(gpa, &test_tokenizer);

        var text: std.ArrayList(u8) = .empty;
        defer text.deinit(gpa);

        try std.testing.expectError(error.InvalidSyntax, tokenizer_module.__next_token_number(
            gpa,
            &test_tokenizer.tokenizer,
            &text,
            &test_tokenizer.diagnostic,
        ));
        const diagnostic = test_tokenizer.diagnostic;
        const description = try std.fmt.allocPrint(gpa, "{d}:{d} {s}", .{
            diagnostic.location.line,
            diagnostic.location.column,
            diagnostic.message,
        });
        defer gpa.free(description);

        try std.testing.expectEqualStrings(expected_error, description);
    }
}

//
// Tests __next_token_number_decimal directly: an exponent with a sign, an integer BigInt literal,
// and each literal it refuses, which are an exponent with no digits and a BigInt literal with a
// decimal point or an exponent.
//
test "__next_token_number_decimal reads exponents and refuses broken BigInt literals" {
    const gpa = std.testing.allocator;
    const valid_sources = [_][]const u8{ "1e+5;", "2E-3;", "3.;", "45n;" };
    const valid_kinds = [_]Token.Kind{
        .numeric_literal,
        .numeric_literal,
        .numeric_literal,
        .bigint_literal,
    };
    for (valid_sources, valid_kinds) |source, kind| {
        var test_tokenizer: TestTokenizer = undefined;
        init_test_tokenizer(&test_tokenizer, source, .{
            .buffer_size = 4,
        });
        defer deinit_test_tokenizer(gpa, &test_tokenizer);

        var text: std.ArrayList(u8) = .empty;
        defer text.deinit(gpa);

        const result = try tokenizer_module.__next_token_number_decimal(
            gpa,
            &test_tokenizer.tokenizer,
            &text,
            &test_tokenizer.diagnostic,
        );
        try std.testing.expectEqual(kind, result);
        try std.testing.expectEqualStrings(source[0 .. source.len - 1], text.items);
    }
    const broken_sources = [_][]const u8{ "1e;", "1e+;", "1.5n", "1e3n", ".5n" };
    const messages = [_][]const u8{
        "This number has no digits in its exponent.",
        "This number has no digits in its exponent.",
        "A BigInt literal cannot have a decimal point or an exponent.",
        "A BigInt literal cannot have a decimal point or an exponent.",
        "A BigInt literal cannot have a decimal point or an exponent.",
    };
    for (broken_sources, messages) |source, message| {
        var test_tokenizer: TestTokenizer = undefined;
        init_test_tokenizer(&test_tokenizer, source, .{
            .buffer_size = 4,
        });
        defer deinit_test_tokenizer(gpa, &test_tokenizer);

        var text: std.ArrayList(u8) = .empty;
        defer text.deinit(gpa);

        try std.testing.expectError(
            error.InvalidSyntax,
            tokenizer_module.__next_token_number_decimal(
                gpa,
                &test_tokenizer.tokenizer,
                &text,
                &test_tokenizer.diagnostic,
            ),
        );
        try std.testing.expectEqualStrings(message, test_tokenizer.diagnostic.message);
    }
}

//
// Tests __next_token_number_check_end directly on the character after a one-digit literal: the
// end of the source, punctuation, whitespace and line terminators outside ASCII pass; an ASCII
// name or digit, a backslash and a name character outside ASCII fail; and bytes that are not
// UTF-8 fail with their own message.
//
test "__next_token_number_check_end accepts only a character that ends a literal" {
    const gpa = std.testing.allocator;
    const sources = [_][]const u8{
        "1",
        "1;",
        "1 ",
        "1\u{00A0}",
        "1\u{2028}",
        "1a",
        "19",
        "1$",
        "1\\u0061",
        "1\u{00E9}",
        "1\xFF",
    };
    const messages = [_]?[]const u8{
        null,
        null,
        null,
        null,
        null,
        "A name or a digit cannot follow a numeric literal directly.",
        "A name or a digit cannot follow a numeric literal directly.",
        "A name or a digit cannot follow a numeric literal directly.",
        "A name or a digit cannot follow a numeric literal directly.",
        "A name or a digit cannot follow a numeric literal directly.",
        "This byte does not start a valid UTF-8 character.",
    };
    for (sources, messages) |source, expected_message| {
        var test_tokenizer: TestTokenizer = undefined;
        init_test_tokenizer(&test_tokenizer, source, .{
            .buffer_size = 4,
        });
        defer deinit_test_tokenizer(gpa, &test_tokenizer);

        const tokenizer = &test_tokenizer.tokenizer;
        _ = try tokenizer_module.__peek_byte(tokenizer, 0);
        tokenizer_module.__advance_byte(tokenizer);
        const result = tokenizer_module.__next_token_number_check_end(
            tokenizer,
            &test_tokenizer.diagnostic,
        );
        if (expected_message) |message| {
            try std.testing.expectError(error.InvalidSyntax, result);
            try std.testing.expectEqualStrings(message, test_tokenizer.diagnostic.message);
            try std.testing.expectEqual(2, test_tokenizer.diagnostic.location.column);
        } else {
            try result;
            try std.testing.expectEqual(2, tokenizer.location.column);
        }
    }
}

//
// Tests `@`, which is a token only when the tokenizer reads decorators, as the TypeScript parser
// asks. Method: read `@a.b` with reads_decorators set and check the tokens, then check that
// without it `@` starts no token.
//
test "next_token reads `@` as a token only when it reads decorators" {
    const gpa = std.testing.allocator;
    const source = "@a.b";
    var test_tokenizer: TestTokenizer = undefined;
    init_test_tokenizer(&test_tokenizer, source, .{ .buffer_size = 4 });
    defer deinit_test_tokenizer(gpa, &test_tokenizer);
    test_tokenizer.tokenizer.reads_decorators = true;
    const tokenizer = &test_tokenizer.tokenizer;
    const diagnostic = &test_tokenizer.diagnostic;
    const at = try tokenizer_module.next_token(gpa, tokenizer, diagnostic);
    try std.testing.expectEqual(Token.Kind.at, at.kind);
    try std.testing.expectEqual(@as(u32, 1), at.location.column);
    try std.testing.expectEqual(@as(u32, 1), at.end);
    const name = try tokenizer_module.next_token(gpa, tokenizer, diagnostic);
    try std.testing.expectEqual(Token.Kind.identifier, name.kind);
    try std.testing.expectEqualStrings("a", name.text);
    try expect_syntax_error("@a", "1:1 This character starts no token of the language.");
}

//
// Tests the `@jsx` pragma of a .tsx file. Method: skip comments that hold `@jsx`, `@jsxFrag`,
// `@jsx` with a tab and with no name, and check the factory each leaves, then check that a
// tokenizer that reads no JSX takes no factory.
//
test "next_token takes the factory of a `@jsx` comment only when it reads JSX" {
    const gpa = std.testing.allocator;
    const cases = [_]struct { source: []const u8, factory: []const u8 }{
        .{ .source = "/* @jsx a.b */ x", .factory = "a.b" },
        .{ .source = "/* @jsxFrag F */ x", .factory = "" },
        .{ .source = "/* @jsx\th*/ x", .factory = "h" },
        .{ .source = "/* @js */ x", .factory = "" },
        .{ .source = "/* @jsx", .factory = "" },
    };
    for (cases) |case| {
        var test_tokenizer: TestTokenizer = undefined;
        init_test_tokenizer(&test_tokenizer, case.source, .{ .buffer_size = 4 });
        defer deinit_test_tokenizer(gpa, &test_tokenizer);
        const tokenizer = &test_tokenizer.tokenizer;
        tokenizer.reads_jsx = true;
        _ = tokenizer_module.next_token(gpa, tokenizer, &test_tokenizer.diagnostic) catch {};
        const factory = tokenizer.jsx_factory[0..tokenizer.jsx_factory_length];
        try std.testing.expectEqualStrings(case.factory, factory);
    }
    var test_tokenizer: TestTokenizer = undefined;
    init_test_tokenizer(&test_tokenizer, "/* @jsx h */ x", .{ .buffer_size = 4 });
    defer deinit_test_tokenizer(gpa, &test_tokenizer);
    const tokenizer = &test_tokenizer.tokenizer;
    _ = try tokenizer_module.next_token(gpa, tokenizer, &test_tokenizer.diagnostic);
    try std.testing.expectEqual(@as(u8, 0), tokenizer.jsx_factory_length);
}

//
// Tests JSX text and strings, which keep line breaks and characters outside ASCII. Method: read
// text up to `<` and a string across lines, and check their bytes and the line count.
//
test "read_jsx_text and read_jsx_string keep line breaks and characters outside ASCII" {
    const gpa = std.testing.allocator;
    var test_tokenizer: TestTokenizer = undefined;
    init_test_tokenizer(&test_tokenizer, "é\r\nb<'x\ny'", .{ .buffer_size = 4 });
    defer deinit_test_tokenizer(gpa, &test_tokenizer);
    const tokenizer = &test_tokenizer.tokenizer;
    const diagnostic = &test_tokenizer.diagnostic;
    tokenizer.reads_jsx = true;
    const text = try tokenizer_module.read_jsx_text(gpa, tokenizer, diagnostic);
    try std.testing.expectEqualStrings("é\nb", text);
    try tokenizer_module.take_jsx_byte(tokenizer, '<', diagnostic, "Expected `<`.");
    const string = try tokenizer_module.read_jsx_string(gpa, tokenizer, diagnostic);
    try std.testing.expectEqualStrings("x\ny", string);
    try std.testing.expectEqual(@as(u32, 3), tokenizer.location.line);
}

//
// A reader whose stream hands out the source a few bytes at a time and fills nothing on the
// call at `empty_at`, as the FramedReader may do where it moves from the text before a module to
// the module's own text.
//
const EmptyFillReader = struct {
    interface: std.Io.Reader,
    source: []const u8,
    position: usize,
    empty_at: usize,
    calls: usize,

    fn stream(reader: *std.Io.Reader, writer: *std.Io.Writer, limit: std.Io.Limit) std.Io.Reader.StreamError!usize {
        const self: *EmptyFillReader = @fieldParentPtr("interface", reader);
        self.calls += 1;
        if (self.calls == self.empty_at) {
            return 0;
        }
        if (self.position >= self.source.len) {
            return error.EndOfStream;
        }
        const count = @min(limit.minInt(3), self.source.len - self.position);
        try writer.writeAll(self.source[self.position..][0..count]);
        self.position += count;
        return count;
    }
};

//
// Checks a line comment that a fill of no bytes splits is still skipped to its end, at every
// call where that fill can come.
//
test "a fill of no bytes inside a line comment does not end the comment" {
    const gpa = std.testing.allocator;
    const source = "1 // comment\n2";
    var empty_at: usize = 1;
    while (empty_at < 12) : (empty_at += 1) {
        var buffer: [16]u8 = undefined;
        var reader: EmptyFillReader = .{
            .interface = .{
                .vtable = &.{ .stream = EmptyFillReader.stream },
                .buffer = &buffer,
                .seek = 0,
                .end = 0,
            },
            .source = source,
            .position = 0,
            .empty_at = empty_at,
            .calls = 0,
        };
        var tokenizer: Tokenizer = undefined;
        tokenizer_module.init_tokenizer(&tokenizer, &reader.interface);
        defer tokenizer_module.deinit_tokenizer(gpa, &tokenizer);
        var diagnostic: Diagnostic = .{ .location = .{ .line = 0, .column = 0 }, .message = "" };
        var count: usize = 0;
        while (true) {
            const token = try tokenizer_module.next_token(gpa, &tokenizer, &diagnostic);
            if (token.kind == .end_of_file) {
                break;
            }
            count += 1;
        }
        try std.testing.expectEqual(@as(usize, 2), count);
    }
}

//
// Tests which text after a `<` in a .tsx file starts the type parameters of an arrow function.
// Method: read the `<`, ask, and check the next token still starts right after it.
//
test "is_jsx_type_parameters finds what TypeScript reads as type parameters" {
    const gpa = std.testing.allocator;
    const cases = [_]struct { source: []const u8, expected: bool }{
        .{ .source = "T,>(x) => x", .expected = true },
        .{ .source = "T, U>(x) => x", .expected = true },
        .{ .source = " T /* a */ , // b\n >(x) => x", .expected = true },
        .{ .source = "const T,>(x) => x", .expected = true },
        .{ .source = "T extends object>(x) => x", .expected = true },
        .{ .source = "T extends /* c */ {}>(x) => x", .expected = true },
        .{ .source = "T = any>(x) => x", .expected = true },
        .{ .source = "$é,>(x) => x", .expected = true },
        .{ .source = "T>(x) => x</T>", .expected = false },
        .{ .source = "T extends>a</T>", .expected = false },
        .{ .source = "T extends={1}/>", .expected = false },
        .{ .source = "T extends />", .expected = false },
        .{ .source = "T extended/>", .expected = false },
        .{ .source = "p id=\"a\">x</p>", .expected = false },
        .{ .source = "T-x,", .expected = false },
        .{ .source = "T.x/>", .expected = false },
        .{ .source = "T => x", .expected = false },
        .{ .source = "T == x", .expected = false },
        .{ .source = "const>a</const>", .expected = false },
        .{ .source = ">a</>", .expected = false },
        .{ .source = "1,", .expected = false },
        .{ .source = "T", .expected = false },
        .{ .source = "T extends", .expected = false },
        .{ .source = "T /* open", .expected = false },
        .{ .source = "", .expected = false },
    };
    for (cases) |case| {
        var source_buffer: [64]u8 = undefined;
        const source = try std.fmt.bufPrint(&source_buffer, "<{s}", .{case.source});
        var test_tokenizer: TestTokenizer = undefined;
        init_test_tokenizer(&test_tokenizer, source, .{ .buffer_size = 64 });
        defer deinit_test_tokenizer(gpa, &test_tokenizer);
        const tokenizer = &test_tokenizer.tokenizer;
        tokenizer.reads_jsx = true;
        const less = try tokenizer_module.next_token(gpa, tokenizer, &test_tokenizer.diagnostic);
        try std.testing.expectEqual(.less, less.kind);
        try std.testing.expectEqual(case.expected, try tokenizer_module.is_jsx_type_parameters(tokenizer));
        try std.testing.expectEqual(@as(u64, 2), tokenizer.location.column);
    }
}

//
// Tests that names longer than the reader's buffer are read as an element.
//
test "is_jsx_type_parameters gives up past the reader's buffer" {
    const gpa = std.testing.allocator;
    var test_tokenizer: TestTokenizer = undefined;
    init_test_tokenizer(&test_tokenizer, "<LongName, U>(x) => x", .{ .buffer_size = 4 });
    defer deinit_test_tokenizer(gpa, &test_tokenizer);
    const tokenizer = &test_tokenizer.tokenizer;
    tokenizer.reads_jsx = true;
    _ = try tokenizer_module.next_token(gpa, tokenizer, &test_tokenizer.diagnostic);
    try std.testing.expect(!try tokenizer_module.is_jsx_type_parameters(tokenizer));
}
