//
// Tests the tokenizer: that it reads every kind of token from a stream with the line and column
// where it starts, whatever size of chunk the stream hands out, that it reports each byte that
// breaks the grammar and each stream that fails, and that each helper of next_token does its one
// step. Every source is read through a ChunkedReader.
//

const std = @import("std");
const chunked_reader_module = @import("chunked-reader.zig");
const diagnostic_module = @import("diagnostic.zig");
const tokenizer_module = @import("tokenizer.zig");

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const expectError = std.testing.expectError;
const Allocator = std.mem.Allocator;
const ChunkedReader = chunked_reader_module.ChunkedReader;
const Diagnostic = diagnostic_module.Diagnostic;
const Token = tokenizer_module.Token;
const Tokenizer = tokenizer_module.Tokenizer;

//
// A tokenizer reading a source in memory, with the stream and buffer it reads through, so a test
// can set one up in two lines.
//
const TestTokenizer = struct {
    buffer: [8]u8,
    chunked_reader: ChunkedReader,
    tokenizer: Tokenizer,
};

//
// Sets up `test_tokenizer` to read `source` in chunks of `chunk_size` bytes, failing at
// `failure_position` when it is not null.
//
fn init_test_tokenizer(
    test_tokenizer: *TestTokenizer,
    source: []const u8,
    chunk_size: u32,
    failure_position: ?u32,
) void {
    chunked_reader_module.init_chunked_reader(
        &test_tokenizer.chunked_reader,
        source,
        &test_tokenizer.buffer,
        .{
            .chunk_size = chunk_size,
            .failure_position = failure_position,
        },
    );
    tokenizer_module.init_tokenizer(
        &test_tokenizer.tokenizer,
        &test_tokenizer.chunked_reader.interface,
    );
}

//
// The kind, line, column and text a test expects of one token.
//
const ExpectedToken = struct {
    kind: Token.Kind,
    line: u64,
    column: u64,
    text: []const u8 = "",
};

//
// Reads `source` in chunks of `chunk_size` bytes and checks it gives `expected_tokens`, the last
// of which is end_of_file.
//
fn expect_tokens(
    gpa: Allocator,
    source: []const u8,
    chunk_size: u32,
    expected_tokens: []const ExpectedToken,
) !void {
    var test_tokenizer: TestTokenizer = undefined;
    init_test_tokenizer(&test_tokenizer, source, chunk_size, null);
    defer tokenizer_module.deinit_tokenizer(gpa, &test_tokenizer.tokenizer);

    var diagnostic: Diagnostic = undefined;
    for (expected_tokens) |expected_token| {
        const token = try tokenizer_module.next_token(gpa, &test_tokenizer.tokenizer, &diagnostic);
        try expectEqual(expected_token.kind, token.kind);
        try expectEqual(expected_token.line, token.location.line);
        try expectEqual(expected_token.column, token.location.column);
        try expectEqualStrings(expected_token.text, token.text);
    }
}

//
// The tokens of example_source, which has every kind of token on several lines.
//
const example_source =
    \\import { a, b } from "./m.js"
    \\export function main() {
    \\  console.log("Hi")
    \\}
    \\main()
    \\
;
const example_tokens = [_]ExpectedToken{
    .{ .kind = .keyword_import, .line = 1, .column = 1, .text = "import" },
    .{ .kind = .left_brace, .line = 1, .column = 8 },
    .{ .kind = .identifier, .line = 1, .column = 10, .text = "a" },
    .{ .kind = .comma, .line = 1, .column = 11 },
    .{ .kind = .identifier, .line = 1, .column = 13, .text = "b" },
    .{ .kind = .right_brace, .line = 1, .column = 15 },
    .{ .kind = .identifier, .line = 1, .column = 17, .text = "from" },
    .{ .kind = .string_literal, .line = 1, .column = 22, .text = "./m.js" },
    .{ .kind = .keyword_export, .line = 2, .column = 1, .text = "export" },
    .{ .kind = .keyword_function, .line = 2, .column = 8, .text = "function" },
    .{ .kind = .identifier, .line = 2, .column = 17, .text = "main" },
    .{ .kind = .left_parenthesis, .line = 2, .column = 21 },
    .{ .kind = .right_parenthesis, .line = 2, .column = 22 },
    .{ .kind = .left_brace, .line = 2, .column = 24 },
    .{ .kind = .identifier, .line = 3, .column = 3, .text = "console" },
    .{ .kind = .period, .line = 3, .column = 10 },
    .{ .kind = .identifier, .line = 3, .column = 11, .text = "log" },
    .{ .kind = .left_parenthesis, .line = 3, .column = 14 },
    .{ .kind = .string_literal, .line = 3, .column = 15, .text = "Hi" },
    .{ .kind = .right_parenthesis, .line = 3, .column = 19 },
    .{ .kind = .right_brace, .line = 4, .column = 1 },
    .{ .kind = .identifier, .line = 5, .column = 1, .text = "main" },
    .{ .kind = .left_parenthesis, .line = 5, .column = 5 },
    .{ .kind = .right_parenthesis, .line = 5, .column = 6 },
    .{ .kind = .end_of_file, .line = 6, .column = 1 },
    .{ .kind = .end_of_file, .line = 6, .column = 1 },
};

//
// Checks init_tokenizer starts at line 1, column 1 with empty text buffers.
//
test "init_tokenizer starts at line 1 column 1" {
    var test_tokenizer: TestTokenizer = undefined;
    init_test_tokenizer(&test_tokenizer, "main()", 1, null);
    const tokenizer = &test_tokenizer.tokenizer;
    try expectEqual(1, tokenizer.location.line);
    try expectEqual(1, tokenizer.location.column);
    try expectEqual(0, tokenizer.text_buffers[0].items.len);
    try expectEqual(0, tokenizer.text_buffers[1].items.len);
    try expect(tokenizer.reader == &test_tokenizer.chunked_reader.interface);
}

//
// Checks deinit_tokenizer frees the text of the tokens read. The testing allocator fails the test
// on a leak.
//
test "deinit_tokenizer frees the text buffers" {
    const gpa = std.testing.allocator;
    var test_tokenizer: TestTokenizer = undefined;
    init_test_tokenizer(&test_tokenizer, "first \"second\"", 3, null);
    var diagnostic: Diagnostic = undefined;
    _ = try tokenizer_module.next_token(gpa, &test_tokenizer.tokenizer, &diagnostic);
    _ = try tokenizer_module.next_token(gpa, &test_tokenizer.tokenizer, &diagnostic);
    try expect(test_tokenizer.tokenizer.text_buffers[0].capacity > 0);
    try expect(test_tokenizer.tokenizer.text_buffers[1].capacity > 0);
    tokenizer_module.deinit_tokenizer(gpa, &test_tokenizer.tokenizer);
}

//
// Checks next_token reads every kind of token with its line and column, and end_of_file again
// after the end, whatever the chunk size of the stream.
//
test "next_token reads every kind of token in any chunk size" {
    const gpa = std.testing.allocator;
    for ([_]u32{ 1, 2, 3, 7, 64 }) |chunk_size| {
        try expect_tokens(gpa, example_source, chunk_size, &example_tokens);
    }
}

//
// Checks next_token gives end_of_file at line 1, column 1 for an empty source.
//
test "next_token gives end_of_file for an empty source" {
    try expect_tokens(std.testing.allocator, "", 1, &.{
        .{ .kind = .end_of_file, .line = 1, .column = 1 },
    });
}

//
// Checks the text of a token is still there after one more token is read, so the parser can look
// one token ahead.
//
test "next_token keeps the text of the token before the latest one" {
    const gpa = std.testing.allocator;
    var test_tokenizer: TestTokenizer = undefined;
    init_test_tokenizer(&test_tokenizer, "first \"second\" third", 2, null);
    defer tokenizer_module.deinit_tokenizer(gpa, &test_tokenizer.tokenizer);

    var diagnostic: Diagnostic = undefined;
    const first = try tokenizer_module.next_token(gpa, &test_tokenizer.tokenizer, &diagnostic);
    const second = try tokenizer_module.next_token(gpa, &test_tokenizer.tokenizer, &diagnostic);
    try expectEqualStrings("first", first.text);
    try expectEqualStrings("second", second.text);
    const third = try tokenizer_module.next_token(gpa, &test_tokenizer.tokenizer, &diagnostic);
    try expectEqualStrings("second", second.text);
    try expectEqualStrings("third", third.text);
}

//
// Checks next_token points the Diagnostic at a byte that starts no token.
//
test "next_token reports a byte that starts no token" {
    const gpa = std.testing.allocator;
    var test_tokenizer: TestTokenizer = undefined;
    init_test_tokenizer(&test_tokenizer, "main\n  @()", 1, null);
    defer tokenizer_module.deinit_tokenizer(gpa, &test_tokenizer.tokenizer);

    var diagnostic: Diagnostic = undefined;
    _ = try tokenizer_module.next_token(gpa, &test_tokenizer.tokenizer, &diagnostic);
    try expectError(
        error.InvalidSyntax,
        tokenizer_module.next_token(gpa, &test_tokenizer.tokenizer, &diagnostic),
    );
    try expectEqual(2, diagnostic.location.line);
    try expectEqual(3, diagnostic.location.column);
    try expectEqualStrings("This character starts no token of the language.", diagnostic.message);
}

//
// Checks next_token returns error.ReadFailed when the stream fails before a token, inside an
// identifier and inside a string literal.
//
test "next_token reports a stream that fails" {
    const gpa = std.testing.allocator;
    const cases = [_]struct { source: []const u8, failure_position: u32 }{
        .{ .source = "   main", .failure_position = 2 },
        .{ .source = "main", .failure_position = 2 },
        .{ .source = "\"message\"", .failure_position = 3 },
    };
    for (cases) |case| {
        var test_tokenizer: TestTokenizer = undefined;
        init_test_tokenizer(&test_tokenizer, case.source, 1, case.failure_position);
        defer tokenizer_module.deinit_tokenizer(gpa, &test_tokenizer.tokenizer);

        var diagnostic: Diagnostic = undefined;
        try expectError(
            error.ReadFailed,
            tokenizer_module.next_token(gpa, &test_tokenizer.tokenizer, &diagnostic),
        );
    }
}

//
// Reads every token of example_source with `gpa`, for the allocation failure test.
//
fn read_example_tokens(gpa: Allocator) !void {
    var test_tokenizer: TestTokenizer = undefined;
    init_test_tokenizer(&test_tokenizer, example_source, 3, null);
    defer tokenizer_module.deinit_tokenizer(gpa, &test_tokenizer.tokenizer);

    var diagnostic: Diagnostic = undefined;
    while (true) {
        const token = try tokenizer_module.next_token(gpa, &test_tokenizer.tokenizer, &diagnostic);
        if (token.kind == .end_of_file) {
            break;
        }
    }
}

//
// Checks next_token frees its text buffers when each of their allocations fails in turn.
//
test "next_token frees everything when an allocation fails" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, read_example_tokens, .{});
}

//
// Checks __next_token_skip_whitespace counts every kind of whitespace in the line and column,
// across the edges of reads, and stops at the first other byte.
//
test "__next_token_skip_whitespace skips to the next token" {
    var test_tokenizer: TestTokenizer = undefined;
    init_test_tokenizer(&test_tokenizer, " \t\r\n\n   x", 2, null);
    try tokenizer_module.__next_token_skip_whitespace(&test_tokenizer.tokenizer);
    try expectEqual(3, test_tokenizer.tokenizer.location.line);
    try expectEqual(4, test_tokenizer.tokenizer.location.column);
    try expectEqual('x', try test_tokenizer.chunked_reader.interface.peekByte());
}

//
// Checks __next_token_skip_whitespace stops at the end of a source of only whitespace, and reads
// nothing when no whitespace is next.
//
test "__next_token_skip_whitespace stops at the end and at a token" {
    var test_tokenizer: TestTokenizer = undefined;
    init_test_tokenizer(&test_tokenizer, "  \n", 1, null);
    try tokenizer_module.__next_token_skip_whitespace(&test_tokenizer.tokenizer);
    try expectEqual(2, test_tokenizer.tokenizer.location.line);
    try expectEqual(1, test_tokenizer.tokenizer.location.column);

    init_test_tokenizer(&test_tokenizer, "x ", 1, null);
    try tokenizer_module.__next_token_skip_whitespace(&test_tokenizer.tokenizer);
    try expectEqual(1, test_tokenizer.tokenizer.location.column);
    try expectEqual('x', try test_tokenizer.chunked_reader.interface.peekByte());
}

//
// Checks __next_token_skip_whitespace returns error.ReadFailed when the stream fails.
//
test "__next_token_skip_whitespace reports a stream that fails" {
    var test_tokenizer: TestTokenizer = undefined;
    init_test_tokenizer(&test_tokenizer, "     x", 2, 3);
    try expectError(
        error.ReadFailed,
        tokenizer_module.__next_token_skip_whitespace(&test_tokenizer.tokenizer),
    );
}

//
// Checks __next_token_peek_byte gives the next byte without moving past it, null at the end, and
// error.ReadFailed when the stream fails.
//
test "__next_token_peek_byte peeks without reading past" {
    var test_tokenizer: TestTokenizer = undefined;
    init_test_tokenizer(&test_tokenizer, "a", 1, null);
    try expectEqual('a', try tokenizer_module.__next_token_peek_byte(&test_tokenizer.tokenizer));
    try expectEqual('a', try tokenizer_module.__next_token_peek_byte(&test_tokenizer.tokenizer));
    tokenizer_module.__next_token_advance(&test_tokenizer.tokenizer, 'a');
    try expectEqual(null, try tokenizer_module.__next_token_peek_byte(&test_tokenizer.tokenizer));

    init_test_tokenizer(&test_tokenizer, "a", 1, 0);
    try expectError(
        error.ReadFailed,
        tokenizer_module.__next_token_peek_byte(&test_tokenizer.tokenizer),
    );
}

//
// Checks __next_token_advance adds a column for a byte and starts a new line after a line feed.
//
test "__next_token_advance moves the line and column" {
    var test_tokenizer: TestTokenizer = undefined;
    init_test_tokenizer(&test_tokenizer, "a\nb", 3, null);
    const tokenizer = &test_tokenizer.tokenizer;
    _ = try tokenizer_module.__next_token_peek_byte(tokenizer);
    tokenizer_module.__next_token_advance(tokenizer, 'a');
    try expectEqual(1, tokenizer.location.line);
    try expectEqual(2, tokenizer.location.column);
    tokenizer_module.__next_token_advance(tokenizer, '\n');
    try expectEqual(2, tokenizer.location.line);
    try expectEqual(1, tokenizer.location.column);
    try expectEqual('b', try tokenizer_module.__next_token_peek_byte(tokenizer));
}

//
// Reads the string literal at the start of `source` with __next_token_string_literal, after
// peeking its opening quote as next_token does.
//
fn read_string_literal(
    gpa: Allocator,
    test_tokenizer: *TestTokenizer,
    text: *std.ArrayList(u8),
    source: []const u8,
    diagnostic: *Diagnostic,
) !Token {
    init_test_tokenizer(test_tokenizer, source, 2, null);
    _ = try tokenizer_module.__next_token_peek_byte(&test_tokenizer.tokenizer);
    return tokenizer_module.__next_token_string_literal(
        gpa,
        &test_tokenizer.tokenizer,
        text,
        diagnostic,
    );
}

//
// Checks __next_token_string_literal reads to the closing quote, with the bytes between the
// quotes as the text, and reads an empty string literal.
//
test "__next_token_string_literal reads to the closing quote" {
    const gpa = std.testing.allocator;
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(gpa);

    var test_tokenizer: TestTokenizer = undefined;
    var diagnostic: Diagnostic = undefined;
    const token = try read_string_literal(
        gpa,
        &test_tokenizer,
        &text,
        "\"Hello, world!\")",
        &diagnostic,
    );
    try expectEqual(.string_literal, token.kind);
    try expectEqual(1, token.location.column);
    try expectEqualStrings("Hello, world!", token.text);
    try expectEqual(16, test_tokenizer.tokenizer.location.column);

    text.clearRetainingCapacity();
    const empty = try read_string_literal(gpa, &test_tokenizer, &text, "\"\"", &diagnostic);
    try expectEqualStrings("", empty.text);
}

//
// Checks __next_token_string_literal points the Diagnostic at a backslash, and at the opening
// quote for a line feed or the end of the source before the closing quote.
//
test "__next_token_string_literal reports a broken string literal" {
    const gpa = std.testing.allocator;
    const cases = [_]struct { source: []const u8, column: u64, message: []const u8 }{
        .{
            .source = "\"a\\b\"",
            .column = 3,
            .message = "A string literal cannot hold a backslash.",
        },
        .{
            .source = "\"ab\ncd\"",
            .column = 1,
            .message = "This string literal has no closing quote on its line.",
        },
        .{
            .source = "\"ab",
            .column = 1,
            .message = "This string literal has no closing quote on its line.",
        },
    };
    for (cases) |case| {
        var text: std.ArrayList(u8) = .empty;
        defer text.deinit(gpa);

        var test_tokenizer: TestTokenizer = undefined;
        var diagnostic: Diagnostic = undefined;
        try expectError(
            error.InvalidSyntax,
            read_string_literal(gpa, &test_tokenizer, &text, case.source, &diagnostic),
        );
        try expectEqual(1, diagnostic.location.line);
        try expectEqual(case.column, diagnostic.location.column);
        try expectEqualStrings(case.message, diagnostic.message);
    }
}

//
// Reads the identifier at the start of `source` with __next_token_identifier.
//
fn read_identifier(
    gpa: Allocator,
    test_tokenizer: *TestTokenizer,
    text: *std.ArrayList(u8),
    source: []const u8,
) !Token {
    init_test_tokenizer(test_tokenizer, source, 3, null);
    return tokenizer_module.__next_token_identifier(gpa, &test_tokenizer.tokenizer, text);
}

//
// Checks __next_token_identifier reads to the first byte that cannot be in an identifier, and to
// the end of the source.
//
test "__next_token_identifier reads to the end of the identifier" {
    const gpa = std.testing.allocator;
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(gpa);

    var test_tokenizer: TestTokenizer = undefined;
    const token = try read_identifier(gpa, &test_tokenizer, &text, "a_$9Z(");
    try expectEqual(.identifier, token.kind);
    try expectEqualStrings("a_$9Z", token.text);
    try expectEqual('(', try test_tokenizer.chunked_reader.interface.peekByte());

    text.clearRetainingCapacity();
    const last = try read_identifier(gpa, &test_tokenizer, &text, "functions");
    try expectEqual(.identifier, last.kind);
    try expectEqualStrings("functions", last.text);
}

//
// Checks __next_token_identifier gives the keyword kinds for `function`, `import` and `export`.
//
test "__next_token_identifier recognises the keywords" {
    const gpa = std.testing.allocator;
    const cases = [_]struct { source: []const u8, kind: Token.Kind }{
        .{ .source = "function", .kind = .keyword_function },
        .{ .source = "import", .kind = .keyword_import },
        .{ .source = "export", .kind = .keyword_export },
    };
    for (cases) |case| {
        var text: std.ArrayList(u8) = .empty;
        defer text.deinit(gpa);

        var test_tokenizer: TestTokenizer = undefined;
        const token = try read_identifier(gpa, &test_tokenizer, &text, case.source);
        try expectEqual(case.kind, token.kind);
    }
}

//
// Checks __next_token_identifier returns error.ReadFailed when the stream fails inside the
// identifier.
//
test "__next_token_identifier reports a stream that fails" {
    const gpa = std.testing.allocator;
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(gpa);

    var test_tokenizer: TestTokenizer = undefined;
    init_test_tokenizer(&test_tokenizer, "name", 1, 2);
    try expectError(
        error.ReadFailed,
        tokenizer_module.__next_token_identifier(gpa, &test_tokenizer.tokenizer, &text),
    );
}

test {
    _ = @import("chunked-reader.zig");
}
