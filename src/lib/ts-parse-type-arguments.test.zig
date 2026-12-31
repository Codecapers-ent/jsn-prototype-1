//
// Tests ts-parse-type-arguments.zig. is_type_arguments_ahead runs on a parser reading a short
// source three bytes at a time, at the `<` after a name, and is checked to say whether the `<`
// starts type arguments without moving the parser. The other functions are called on tokens a
// test builds, one case for each kind of token they treat apart.
//

const std = @import("std");
const chunked_reader_module = @import("chunked-reader.zig");
const diagnostic_module = @import("diagnostic.zig");
const parser_module = @import("ts-parser.zig");
const parse_type_arguments = @import("ts-parse-type-arguments.zig");
const syntax_tree = @import("syntax-tree.zig");
const tokenizer_module = @import("tokenizer.zig");

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const expectError = std.testing.expectError;
const Allocator = std.mem.Allocator;
const ChunkedReader = chunked_reader_module.ChunkedReader;
const Diagnostic = diagnostic_module.Diagnostic;
const SourceLocation = diagnostic_module.SourceLocation;
const Parser = parser_module.Parser;
const Scan = parse_type_arguments.Scan;
const Step = parse_type_arguments.Step;
const Token = tokenizer_module.Token;
const Tree = syntax_tree.Tree;
const Tokenizer = tokenizer_module.Tokenizer;
const scan_token = parse_type_arguments.scan_token;
const __scan_token_is_in_braces = parse_type_arguments.__scan_token_is_in_braces;
const __scan_token_may_stand_here = parse_type_arguments.__scan_token_may_stand_here;
const __scan_token_opener = parse_type_arguments.__scan_token_opener;
const __scan_token_close_angles = parse_type_arguments.__scan_token_close_angles;
const is_operand_end = parse_type_arguments.is_operand_end;
const is_prefix_word_token = parse_type_arguments.is_prefix_word_token;
const is_infix_word_token = parse_type_arguments.is_infix_word_token;
const can_follow_type_arguments = parse_type_arguments.can_follow_type_arguments;
const starts_operand = parse_type_arguments.starts_operand;

//
// A parser reading a source in memory three bytes at a time, with the stream, tokenizer, tree and
// diagnostic it uses, so a test can set one up in two lines. It must not move once set up.
//
const TestParser = struct {
    buffer: [8]u8,
    chunked_reader: ChunkedReader,
    tokenizer: Tokenizer,
    tree: Tree,
    diagnostic: Diagnostic,
    parser: Parser,
};

//
// Takes no note of a module request, as the parser's listener in these tests.
//
fn ignore_module_request(
    context: *anyopaque,
    gpa: Allocator,
    specifier: []const u8,
    attributes: []const syntax_tree.RequestAttribute,
    location: SourceLocation,
) Allocator.Error!void {
    _ = context;
    _ = gpa;
    _ = specifier;
    _ = location;
    _ = attributes;
}

//
// Sets up `test_parser` to read `source`, at its first token. The caller frees it with
// deinit_test_parser.
//
fn init_test_parser(gpa: Allocator, test_parser: *TestParser, source: []const u8) !void {
    chunked_reader_module.init_chunked_reader(
        &test_parser.chunked_reader,
        source,
        &test_parser.buffer,
        .{
            .chunk_size = 3,
        },
    );
    tokenizer_module.init_tokenizer(&test_parser.tokenizer, &test_parser.chunked_reader.interface);
    errdefer tokenizer_module.deinit_tokenizer(gpa, &test_parser.tokenizer);
    syntax_tree.init_tree(&test_parser.tree);
    errdefer syntax_tree.deinit_tree(gpa, &test_parser.tree);
    test_parser.diagnostic = .{
        .location = .{
            .line = 1,
            .column = 1,
        },
        .message = "",
    };
    try parser_module.init_parser(
        gpa,
        &test_parser.parser,
        &test_parser.tokenizer,
        &test_parser.tree,
        &test_parser.diagnostic,
        .{
            .context = test_parser,
            .on_module_request = ignore_module_request,
        },
    );
}

//
// Frees what init_test_parser set up.
//
fn deinit_test_parser(gpa: Allocator, test_parser: *TestParser) void {
    parser_module.deinit_parser(gpa, &test_parser.parser);
    syntax_tree.deinit_tree(gpa, &test_parser.tree);
    tokenizer_module.deinit_tokenizer(gpa, &test_parser.tokenizer);
}

//
// Runs is_type_arguments_ahead on `source` at the `<` after its first token and returns what it
// says, after checking that the parser is still at the `<`.
//
fn ahead(gpa: Allocator, source: []const u8) !bool {
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;
    try parser_module.advance(gpa, parser);
    const location = parser.current.location;
    const result = try parse_type_arguments.is_type_arguments_ahead(gpa, parser);
    try expectEqual(Token.Kind.less, parser.current.kind);
    try expectEqual(location.column, parser.current.location.column);
    return result;
}

//
// Checks that the `<` in `source` starts type arguments.
//
fn expect_type_arguments(source: []const u8) !void {
    try expect(try ahead(std.testing.allocator, source));
}

//
// Checks that the `<` in `source` is the less-than operator.
//
fn expect_less_than(source: []const u8) !void {
    try expect(!try ahead(std.testing.allocator, source));
}

//
// Returns a token of `kind` with `text`, on a line of its own when `newline_before` is set, so a
// test can hand the functions any token.
//
fn token_of(kind: Token.Kind, text: []const u8, newline_before: bool) Token {
    return .{
        .kind = kind,
        .location = .{
            .line = 1,
            .column = 1,
        },
        .newline_before = newline_before,
        .keyword = .none,
        .is_escaped = false,
        .invalid_escape = false,
        .text = text,
        .raw = "",
    };
}

//
// Returns an identifier token for `text`, with `keyword` as its keyword.
//
fn word(text: []const u8, keyword: tokenizer_module.Keyword) Token {
    var token = token_of(.identifier, text, false);
    token.keyword = keyword;
    return token;
}

//
// Returns a token of `kind` with no text.
//
fn mark(kind: Token.Kind) Token {
    return token_of(kind, "", false);
}

//
// Returns a scan with `opened` open, innermost last, after a token of `previous_kind`.
//
fn scan_with(opened: []const Token.Kind, previous_kind: Token.Kind) Scan {
    var scan: Scan = .{};
    for (opened, 0..) |kind, index| {
        scan.opened[index] = kind;
    }
    scan.depth = @intCast(opened.len);
    scan.previous_kind = previous_kind;
    return scan;
}

test "is_type_arguments_ahead says yes before a call, a template or the end of an expression" {
    try expect_type_arguments("f<number>(x)");
    try expect_type_arguments("f<Array<Array<number>>>(x)");
    try expect_type_arguments("f<string, { a: number; b?: string }>(x)");
    try expect_type_arguments("f<(a: number) => void, keyof T>(x)");
    try expect_type_arguments("f<number[]>([1])");
    try expect_type_arguments("f<T>`x`");
    try expect_type_arguments("f<T>;");
    try expect_type_arguments("f<T>\nx");
    try expect_type_arguments("f<T> as G;");
    try expect_type_arguments("f<-1>()");
}

test "is_type_arguments_ahead says no to comparisons" {
    try expect_less_than("a < b;");
    try expect_less_than("a < b > c;");
    try expect_less_than("a < b > -c;");
    try expect_less_than("a < b >= c;");
    try expect_less_than("a<b>>c;");
    try expect_less_than("a < b\nc > (d);");
    try expect_less_than("a < b - c > (d);");
    try expect_less_than("a < b && c > d;");
    try expect_less_than("a < /x/.y;");
    try expect_less_than("a < b ? c : d;");
}

test "is_type_arguments_ahead reports an error in a token it reads" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "f < b \"c");
    defer deinit_test_parser(gpa, &test_parser);
    try parser_module.advance(gpa, &test_parser.parser);
    try expectError(
        error.InvalidSyntax,
        parse_type_arguments.is_type_arguments_ahead(gpa, &test_parser.parser),
    );
}

//
// Runs is_type_arguments_ahead on `source`, for checkAllAllocationFailures.
//
fn ahead_for_allocations(gpa: Allocator, source: []const u8) !void {
    _ = try ahead(gpa, source);
}

test "is_type_arguments_ahead frees what it allocated when it runs out of memory" {
    try std.testing.checkAllAllocationFailures(
        std.testing.allocator,
        ahead_for_allocations,
        .{"make<Map<string, number>>(entries)"},
    );
}

test "scan_token refuses `instanceof` and `in` outside braces" {
    var scan = scan_with(&.{.less}, .less);
    try expectEqual(Step.refused, scan_token(&scan, &word("instanceof", .instanceof)));
    try expectEqual(Step.refused, scan_token(&scan, &word("in", .in)));
    var mapped = scan_with(&.{ .less, .left_brace, .left_bracket }, .identifier);
    try expectEqual(Step.goes_on, scan_token(&mapped, &word("in", .in)));
    try expect(mapped.previous_is_prefix_word);
}

test "scan_token lets a name or literal follow another only after a word like `keyof`" {
    var scan = scan_with(&.{.less}, .identifier);
    try expectEqual(Step.refused, scan_token(&scan, &word("b", .none)));
    scan.previous_is_prefix_word = true;
    try expectEqual(Step.goes_on, scan_token(&scan, &word("b", .none)));
    try expect(!scan.previous_is_prefix_word);
    try expectEqual(Step.refused, scan_token(&scan, &mark(.numeric_literal)));
    try expectEqual(Step.goes_on, scan_token(&scan, &word("extends", .extends)));
    try expectEqual(Step.goes_on, scan_token(&scan, &mark(.string_literal)));
    try expectEqual(Token.Kind.string_literal, scan.previous_kind);
}

test "scan_token reads separators and refuses a `-` or `+` after a type" {
    var scan = scan_with(&.{.less}, .identifier);
    try expectEqual(Step.goes_on, scan_token(&scan, &mark(.pipe)));
    try expectEqual(Step.goes_on, scan_token(&scan, &mark(.minus)));
    try expectEqual(Step.goes_on, scan_token(&scan, &mark(.numeric_literal)));
    try expectEqual(Step.refused, scan_token(&scan, &mark(.minus)));
    try expectEqual(Step.refused, scan_token(&scan, &mark(.plus)));
    var braces = scan_with(&.{ .less, .left_brace }, .identifier);
    try expectEqual(Step.goes_on, scan_token(&braces, &mark(.minus)));
    try expectEqual(Step.goes_on, scan_token(&braces, &mark(.plus)));
}

test "scan_token takes `?`, `:` and `;` only inside brackets" {
    var scan = scan_with(&.{.less}, .identifier);
    try expectEqual(Step.refused, scan_token(&scan, &mark(.question)));
    try expectEqual(Step.refused, scan_token(&scan, &mark(.colon)));
    try expectEqual(Step.refused, scan_token(&scan, &mark(.semicolon)));
    var parentheses = scan_with(&.{ .less, .left_parenthesis }, .identifier);
    try expectEqual(Step.goes_on, scan_token(&parentheses, &mark(.question)));
    try expectEqual(Step.goes_on, scan_token(&parentheses, &mark(.colon)));
    try expectEqual(Step.refused, scan_token(&parentheses, &mark(.semicolon)));
    var braces = scan_with(&.{ .less, .left_brace }, .identifier);
    try expectEqual(Step.goes_on, scan_token(&braces, &mark(.semicolon)));
}

test "scan_token opens and closes brackets and refuses a mismatch" {
    var scan = scan_with(&.{.less}, .identifier);
    try expectEqual(Step.goes_on, scan_token(&scan, &mark(.left_bracket)));
    try expectEqual(Step.goes_on, scan_token(&scan, &mark(.right_bracket)));
    try expectEqual(Step.refused, scan_token(&scan, &mark(.left_parenthesis)));
    try expectEqual(@as(u32, 1), scan.depth);
    var after_comma = scan_with(&.{.less}, .comma);
    try expectEqual(Step.goes_on, scan_token(&after_comma, &mark(.left_brace)));
    try expectEqual(@as(u32, 2), after_comma.depth);
    try expectEqual(Step.refused, scan_token(&after_comma, &mark(.right_parenthesis)));
    try expectEqual(Step.goes_on, scan_token(&after_comma, &mark(.right_brace)));
    try expectEqual(Step.refused, scan_token(&after_comma, &mark(.right_brace)));
}

test "scan_token refuses brackets nested past the limit" {
    var scan = scan_with(&.{.less}, .less);
    for (1..parse_type_arguments.depth_limit) |_| {
        try expectEqual(Step.goes_on, scan_token(&scan, &mark(.left_bracket)));
    }
    try expectEqual(Step.refused, scan_token(&scan, &mark(.left_bracket)));
}

test "scan_token closes angle brackets with `>`, `>>` and `>>>` and refuses the rest" {
    var scan = scan_with(&.{ .less, .less, .less }, .identifier);
    try expectEqual(Step.goes_on, scan_token(&scan, &mark(.greater)));
    try expectEqual(Token.Kind.greater, scan.previous_kind);
    try expectEqual(Step.closed, scan_token(&scan, &mark(.greater_greater)));
    var once = scan_with(&.{.less}, .identifier);
    try expectEqual(Step.refused, scan_token(&once, &mark(.greater_greater)));
    var three = scan_with(&.{ .less, .less, .less }, .identifier);
    try expectEqual(Step.closed, scan_token(&three, &mark(.greater_greater_greater)));
    var equal = scan_with(&.{.less}, .identifier);
    try expectEqual(Step.refused, scan_token(&equal, &mark(.greater_equal)));
    try expectEqual(Step.refused, scan_token(&equal, &mark(.private_name)));
}

test "__scan_token_is_in_braces looks through every open bracket" {
    try expect(!__scan_token_is_in_braces(&scan_with(&.{.less}, .less)));
    try expect(__scan_token_is_in_braces(
        &scan_with(&.{ .less, .left_brace, .left_bracket }, .less),
    ));
}

test "__scan_token_may_stand_here parts two types side by side" {
    const after_name = scan_with(&.{.less}, .identifier);
    try expect(__scan_token_may_stand_here(&after_name, &mark(.less)));
    try expect(!__scan_token_may_stand_here(&after_name, &word("b", .none)));
    try expect(__scan_token_may_stand_here(&after_name, &word("is", .none)));
    const after_bracket = scan_with(&.{.less}, .right_bracket);
    try expect(!__scan_token_may_stand_here(&after_bracket, &mark(.less)));
    const after_comma = scan_with(&.{.less}, .comma);
    try expect(__scan_token_may_stand_here(&after_comma, &word("b", .none)));
    const in_braces = scan_with(&.{ .less, .left_brace }, .identifier);
    try expect(__scan_token_may_stand_here(&in_braces, &word("b", .none)));
    var after_keyof = scan_with(&.{.less}, .identifier);
    after_keyof.previous_is_prefix_word = true;
    try expect(__scan_token_may_stand_here(&after_keyof, &word("b", .none)));
}

test "__scan_token_opener pairs each closing bracket with its opening one" {
    try expectEqual(Token.Kind.left_parenthesis, __scan_token_opener(.right_parenthesis));
    try expectEqual(Token.Kind.left_bracket, __scan_token_opener(.right_bracket));
    try expectEqual(Token.Kind.left_brace, __scan_token_opener(.right_brace));
}

test "__scan_token_close_angles closes one bracket for each `>`" {
    var scan = scan_with(&.{ .less, .less }, .identifier);
    try expectEqual(Step.goes_on, __scan_token_close_angles(&scan, .greater));
    try expectEqual(Step.closed, __scan_token_close_angles(&scan, .greater));
    var bracket = scan_with(&.{ .less, .left_parenthesis }, .identifier);
    try expectEqual(Step.refused, __scan_token_close_angles(&bracket, .greater));
    var past = scan_with(&.{ .less, .less }, .identifier);
    try expectEqual(Step.refused, __scan_token_close_angles(&past, .greater_greater_greater));
}

test "is_operand_end matches the tokens that end a type" {
    try expect(is_operand_end(.identifier));
    try expect(is_operand_end(.bigint_literal));
    try expect(is_operand_end(.right_brace));
    try expect(is_operand_end(.greater));
    try expect(!is_operand_end(.comma));
    try expect(!is_operand_end(.less));
}

test "is_prefix_word_token and is_infix_word_token match their words only" {
    try expect(is_prefix_word_token(&word("keyof", .none)));
    try expect(is_prefix_word_token(&word("import", .import)));
    try expect(!is_prefix_word_token(&word("number", .none)));
    try expect(is_infix_word_token(&word("extends", .extends)));
    try expect(!is_infix_word_token(&word("keyof", .none)));
    var escaped = word("is", .none);
    escaped.is_escaped = true;
    try expect(!is_infix_word_token(&escaped));
}

test "can_follow_type_arguments decides as TypeScript does" {
    try expect(can_follow_type_arguments(&mark(.left_parenthesis)));
    try expect(can_follow_type_arguments(&mark(.template_full)));
    try expect(can_follow_type_arguments(&mark(.template_head)));
    try expect(!can_follow_type_arguments(&mark(.less)));
    try expect(!can_follow_type_arguments(&mark(.plus)));
    try expect(!can_follow_type_arguments(&mark(.minus)));
    try expect(!can_follow_type_arguments(&mark(.greater_greater)));
    try expect(can_follow_type_arguments(&token_of(.identifier, "x", true)));
    try expect(!can_follow_type_arguments(&word("x", .none)));
    try expect(can_follow_type_arguments(&mark(.semicolon)));
    try expect(can_follow_type_arguments(&mark(.star)));
}

test "starts_operand matches the tokens that start an operand" {
    try expect(starts_operand(&word("x", .none)));
    try expect(!starts_operand(&word("in", .in)));
    try expect(!starts_operand(&word("instanceof", .instanceof)));
    try expect(!starts_operand(&word("as", .as)));
    try expect(!starts_operand(&word("satisfies", .none)));
    try expect(starts_operand(&mark(.private_name)));
    try expect(starts_operand(&mark(.left_bracket)));
    try expect(starts_operand(&mark(.slash_equal)));
    try expect(!starts_operand(&mark(.slash)));
    try expect(!starts_operand(&mark(.comma)));
}
