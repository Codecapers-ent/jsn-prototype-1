//
// Decides whether the `<` after an expression starts type arguments, as in `make<string>("a")`,
// `new Map<string, number>()` or `list.map<number>(f)`, or is the less-than operator, as in
// `a < b`. The parser reads one token at a time and never goes back, so the rule looks ahead
// through the tokens with peek_at, as far as the `>` that would close the type arguments, and
// checks the token after it the way TypeScript does. Once it says yes, ts-parse-types.zig's
// parse_type_arguments reads the type arguments, and the expression goes on as if they were
// not there, because they are erased.
//

const std = @import("std");
const parser_module = @import("ts-parser.zig");
const parse_types = @import("ts-parse-types.zig");
const tokenizer_module = @import("tokenizer.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const ParseError = parser_module.ParseError;
const Parser = parser_module.Parser;
const Token = tokenizer_module.Token;

//
// How deep brackets and angle brackets may nest in type arguments the rule looks through. Deeper
// nesting reads as the less-than operator, which then fails to parse if it was type arguments.
//
pub const depth_limit = 64;

//
// What the look ahead has seen: the brackets open around the token it reads, innermost last,
// and what the token before it was.
//
pub const Scan = struct {
    //
    // The kind of each bracket still open, `<`, `(`, `[` or `{`, outermost first.
    //
    opened: [depth_limit]Token.Kind = undefined,

    //
    // How many entries of `opened` are in use.
    //
    depth: u32 = 0,

    //
    // The kind of the token before the one being read, with `>` for any token that closed angle
    // brackets.
    //
    previous_kind: Token.Kind = .less,

    //
    // Whether the token before the one being read was a word that a type can follow directly,
    // such as `keyof` or `extends`.
    //
    previous_is_prefix_word: bool = false,
};

//
// What reading one more token tells the look ahead.
//
pub const Step = enum {
    //
    // The token can be part of type arguments, which go on.
    //
    goes_on,

    //
    // The token closed the type arguments.
    //
    closed,

    //
    // The token cannot be part of type arguments here, so the `<` is the less-than operator.
    //
    refused,
};

//
// Returns whether the current `<` starts type arguments of the expression before it. It reads
// the tokens after the `<` with peek_at until one closes the type arguments or cannot be part of
// them, then checks the token after the closing `>` with can_follow_type_arguments. Every token
// that stops the reading is the last one it reads, so a `/` or `}` the parser must rescan is
// read no further.
//
pub fn is_type_arguments_ahead(gpa: Allocator, parser: *Parser) ParseError!bool {
    assert(parser.current.kind == .less);

    var scan: Scan = .{};
    scan.opened[0] = .less;
    scan.depth = 1;
    var distance: u32 = 1;
    while (true) {
        const token = try parser_module.peek_at(gpa, parser, distance);
        distance += 1;
        switch (scan_token(&scan, &token)) {
            .goes_on => {},
            .refused => return false,
            .closed => {
                const after = try parser_module.peek_at(gpa, parser, distance);
                assert(scan.depth == 0);
                return can_follow_type_arguments(&after);
            },
        }
    }
}

//
// Reads one more token of what may be type arguments into `scan` and says whether they go on,
// closed with it or cannot be type arguments. Two tokens that each make a whole type, such as two
// names, may only stand side by side when the first is a word like `keyof` or the second a word
// like `extends`, except in an object type, whose members a line break can part, so `a < b` on
// one line and `c > (d)` on the next stay comparisons.
//
pub fn scan_token(scan: *Scan, token: *const Token) Step {
    assert(scan.depth > 0);
    assert(scan.depth <= depth_limit);

    const top = scan.opened[scan.depth - 1];
    const kind = token.kind;
    var is_prefix_word = false;
    switch (kind) {
        .identifier => {
            if (token.keyword == .instanceof) {
                return .refused;
            }
            if (token.keyword == .in and !__scan_token_is_in_braces(scan)) {
                return .refused;
            }
            if (!__scan_token_may_stand_here(scan, token)) {
                return .refused;
            }
            is_prefix_word = is_prefix_word_token(token);
        },
        .string_literal, .numeric_literal, .bigint_literal => {
            if (!__scan_token_may_stand_here(scan, token)) {
                return .refused;
            }
        },
        .period, .comma, .pipe, .ampersand, .arrow, .ellipsis => {},
        .minus => {
            if (top != .left_brace and is_operand_end(scan.previous_kind)) {
                return .refused;
            }
        },
        .plus => {
            if (top != .left_brace) {
                return .refused;
            }
        },
        .question, .colon => {
            if (top == .less) {
                return .refused;
            }
        },
        .semicolon => {
            if (top != .left_brace) {
                return .refused;
            }
        },
        .less, .left_parenthesis, .left_bracket, .left_brace => {
            if (kind != .left_bracket and !__scan_token_may_stand_here(scan, token)) {
                return .refused;
            }
            if (scan.depth == depth_limit) {
                return .refused;
            }
            scan.opened[scan.depth] = kind;
            scan.depth += 1;
        },
        .right_parenthesis, .right_bracket, .right_brace => {
            if (top != __scan_token_opener(kind)) {
                return .refused;
            }
            scan.depth -= 1;
        },
        .greater, .greater_greater, .greater_greater_greater => {
            const step = __scan_token_close_angles(scan, kind);
            if (step != .goes_on) {
                return step;
            }
            scan.previous_kind = .greater;
            scan.previous_is_prefix_word = false;
            return .goes_on;
        },
        else => return .refused,
    }
    scan.previous_kind = kind;
    scan.previous_is_prefix_word = is_prefix_word;
    return .goes_on;
}

//
// Returns whether a `{` is open around the token, as in a mapped type `{ [K in Keys]: V }`,
// where `in` is part of the type.
//
pub fn __scan_token_is_in_braces(scan: *const Scan) bool {
    assert(scan.depth <= depth_limit);

    for (scan.opened[0..scan.depth]) |opened| {
        if (opened == .left_brace) {
            return true;
        }
    }
    return false;
}

//
// Returns whether `token`, which starts a type, may follow the token before it: inside an object
// type, after a token that cannot end a type, after a word like `keyof`, or when it is a word
// like `extends` itself. A `<` after a name, as in `Array<T>`, always may.
//
pub fn __scan_token_may_stand_here(scan: *const Scan, token: *const Token) bool {
    assert(scan.depth > 0);

    if (token.kind == .less) {
        return scan.previous_kind == .identifier or !is_operand_end(scan.previous_kind);
    }
    if (scan.opened[scan.depth - 1] == .left_brace) {
        return true;
    }
    if (!is_operand_end(scan.previous_kind)) {
        return true;
    }
    if (scan.previous_is_prefix_word) {
        return true;
    }
    return is_infix_word_token(token);
}

//
// Returns the bracket that the closing bracket of `kind` closes.
//
pub fn __scan_token_opener(kind: Token.Kind) Token.Kind {
    assert(kind == .right_parenthesis or kind == .right_bracket or kind == .right_brace);

    return switch (kind) {
        .right_parenthesis => .left_parenthesis,
        .right_bracket => .left_bracket,
        else => .left_brace,
    };
}

//
// Closes one angle bracket for each `>` in a `>`, `>>` or `>>>` token. It says the type
// arguments closed when the last `>` closes the first `<`, and refuses a `>` that closes any
// other bracket or comes after the first `<` closed.
//
pub fn __scan_token_close_angles(scan: *Scan, kind: Token.Kind) Step {
    assert(kind == .greater or kind == .greater_greater or kind == .greater_greater_greater);
    assert(scan.depth > 0);

    var count: u32 = switch (kind) {
        .greater => 1,
        .greater_greater => 2,
        else => 3,
    };
    while (count > 0) : (count -= 1) {
        if (scan.depth == 0 or scan.opened[scan.depth - 1] != .less) {
            return .refused;
        }
        scan.depth -= 1;
    }
    if (scan.depth == 0) {
        return .closed;
    }
    return .goes_on;
}

//
// Returns whether a token of `kind` can end a type, as a name, a literal, a closing bracket or a
// `>` that closed angle brackets do.
//
pub fn is_operand_end(kind: Token.Kind) bool {
    return switch (kind) {
        .identifier,
        .string_literal,
        .numeric_literal,
        .bigint_literal,
        .right_parenthesis,
        .right_bracket,
        .right_brace,
        .greater,
        => true,
        else => false,
    };
}

//
// The words a type can follow directly, as in `keyof T`, `typeof value`, `infer U`,
// `readonly T[]`, `unique symbol`, `new () => T`, `abstract new () => T`, `asserts x`,
// `x is T`, `T extends U`, `K in T`, `K as N` and `import("./module")`.
//
pub const prefix_words = [_][]const u8{
    "keyof",
    "typeof",
    "infer",
    "readonly",
    "unique",
    "new",
    "abstract",
    "asserts",
    "is",
    "extends",
    "in",
    "as",
    "import",
};

//
// The words that can follow a type directly, as in `T extends U`, `x is T`, `K in T` and
// `K as N`.
//
pub const infix_words = [_][]const u8{ "extends", "is", "in", "as" };

//
// Returns whether `token` is one of prefix_words.
//
pub fn is_prefix_word_token(token: *const Token) bool {
    assert(prefix_words.len > 0);

    for (prefix_words) |word| {
        if (parse_types.is_contextual_word(token, word)) {
            return true;
        }
    }
    return false;
}

//
// Returns whether `token` is one of infix_words.
//
pub fn is_infix_word_token(token: *const Token) bool {
    assert(infix_words.len > 0);

    for (infix_words) |word| {
        if (parse_types.is_contextual_word(token, word)) {
            return true;
        }
    }
    return false;
}

//
// Returns whether `token`, the token after the `>` that closes what may be type arguments, lets
// them be type arguments, as TypeScript decides: a `(` or a template makes a call or a tagged
// template; a `<`, `>`, `+` or `-` makes the `<` and `>` comparisons; any other token after a
// line break, or one that cannot start an expression, such as `;`, `)`, `.` or a binary
// operator, ends an expression with type arguments, as in `const make = create<string>;`.
//
pub fn can_follow_type_arguments(token: *const Token) bool {
    assert(token.location.line >= 1);

    switch (token.kind) {
        .left_parenthesis, .template_full, .template_head => return true,
        .less, .plus, .minus => return false,
        else => {},
    }
    if (parse_types.is_greater(token.kind)) {
        return false;
    }
    if (token.newline_before) {
        return true;
    }
    return !starts_operand(token);
}

//
// Returns whether `token` starts an operand of an expression, so it cannot follow a whole
// expression on the same line: a name that is not a binary operator like `in` or `as`, a
// literal, a private name, `[`, `{`, `!`, `~`, `++`, `--` or the `/=` that starts a regular
// expression.
//
pub fn starts_operand(token: *const Token) bool {
    assert(token.location.column >= 1);

    return switch (token.kind) {
        .identifier => token.keyword != .in and token.keyword != .instanceof and
            !parse_types.is_contextual_word(token, "as") and
            !parse_types.is_contextual_word(token, "satisfies"),
        .private_name,
        .string_literal,
        .numeric_literal,
        .bigint_literal,
        .regular_expression,
        .left_bracket,
        .left_brace,
        .bang,
        .tilde,
        .plus_plus,
        .minus_minus,
        .slash_equal,
        => true,
        else => false,
    };
}

test {
    _ = @import("ts-parse-type-arguments.test.zig");
}
