//
// Parses a TypeScript module, one top-level item at a time, into the syntax tree in
// syntax-tree.zig, by recursive descent with one function for each rule of the TypeScript grammar
// in docs/language.md. The compiler parses an ES module whose file ends in `.ts`, `.mts`, `.cts` or
// `.tsx` with it, and every other module with parser.zig. TypeScript's types are erased: the rules
// read them and add no node for them, so the tree holds only the JavaScript that runs. This file
// holds the parser's state and the helpers every rule uses: reading tokens, reporting errors,
// adding nodes, automatic semicolon insertion and the names the rules check. The rules themselves
// are in the ts-parse-<area>.zig files. It reads the tokens one at a time from a Tokenizer and
// keeps only the current token and, when a rule needs it, the one after, so no list of tokens is
// ever built.
//

const std = @import("std");
const diagnostic_module = @import("diagnostic.zig");
const syntax_tree = @import("syntax-tree.zig");
const tokenizer_module = @import("tokenizer.zig");
const parse_classes = @import("ts-parse-classes.zig");
const parse_import_aliases = @import("ts-parse-import-aliases.zig");
const parse_decorators = @import("ts-parse-decorators.zig");
const parse_elision = @import("ts-parse-elision.zig");
const parse_modules = @import("ts-parse-modules.zig");
const parse_scopes = @import("ts-parse-scopes.zig");
const parse_statements = @import("ts-parse-statements.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const Diagnostic = diagnostic_module.Diagnostic;
const SourceLocation = diagnostic_module.SourceLocation;
const SyntaxError = diagnostic_module.SyntaxError;
const Keyword = tokenizer_module.Keyword;
const Token = tokenizer_module.Token;
const Tokenizer = tokenizer_module.Tokenizer;
const NodeIndex = syntax_tree.NodeIndex;
const NodeList = syntax_tree.NodeList;
const StringReference = syntax_tree.StringReference;
const Tree = syntax_tree.Tree;

//
// The errors every parse function returns: those of the tokenizer, and those of the module request
// listener, which can only run out of memory.
//
pub const ParseError = tokenizer_module.TokenizeError;

//
// Hears about each module specifier of a static import or export once its import attributes are
// read, so the compiler can start loading the module it names while the parser carries on, and a
// syntax error later in the file never hides an import before it.
//
pub const ModuleRequestListener = struct {
    //
    // The state on_module_request needs, passed back to it on every call.
    //
    context: *anyopaque,

    //
    // Takes note of `specifier`, the value of the string literal at `location`, and of the import
    // attributes after it, in the order of their keys. Both are borrowed until the parser reads
    // on. It can only run out of memory.
    //
    on_module_request: *const fn (
        context: *anyopaque,
        gpa: Allocator,
        specifier: []const u8,
        attributes: []const syntax_tree.RequestAttribute,
        location: SourceLocation,
    ) Allocator.Error!void,
};

//
// What the code around the parser's place allows, which the rules for functions, classes and
// loops set and restore, so a rule can check where `await`, `yield`, `return`, `break`,
// `continue`, `super`, `new.target` and `arguments` stand.
//
pub const Context = struct {
    //
    // Whether the parser is in a function body, where `return` can stand.
    //
    in_function: bool,

    //
    // Whether an `await` expression can stand here: at the top level of the module and in an
    // async function, outside its parameters.
    //
    is_async: bool,

    //
    // Whether a `yield` expression can stand here: in a generator function, outside its
    // parameters.
    //
    is_generator: bool,

    //
    // Whether the parser is in a function's parameters, where `await` and `yield` expressions of
    // that function cannot stand.
    //
    in_parameters: bool,

    //
    // Whether `super.name` and `super[name]` can stand here: in methods, class fields and static
    // blocks, and arrow functions inside them.
    //
    allow_super_property: bool,

    //
    // Whether `super(...)` can stand here: in the constructor of a class with `extends`, and arrow
    // functions inside it.
    //
    allow_super_call: bool,

    //
    // Whether `new.target` can stand here: in any function that is not an arrow function, class
    // fields and static blocks, and arrow functions inside those.
    //
    allow_new_target: bool,

    //
    // Whether `arguments` cannot be named here: in class fields and static blocks, and arrow
    // functions inside them.
    //
    forbids_arguments: bool,

    //
    // Whether the parser is in a class static block, where `await` cannot be used at all.
    //
    in_static_block: bool,

    //
    // Whether the parser is in a loop of the current function, where `continue` and a bare
    // `break` can stand.
    //
    in_iteration: bool,

    //
    // Whether the parser is in a `switch` of the current function, where a bare `break` can
    // stand.
    //
    in_switch: bool,

    //
    // The index in Parser.labels of the first label of the current function, because a label
    // outside the function cannot be the target of a `break` or `continue` in it.
    //
    label_base: u32,

    //
    // Whether the code here is strict mode code: all of a module and of a class, and a function
    // whose body starts with a "use strict" directive or that stands in strict mode code. Only
    // the code of a CommonJS module, in the function Parser.commonjs_body opens, starts out as
    // non-strict code, as node runs it. Non-strict code may use the words strict mode reserves
    // as names, bind and assign `eval` and `arguments` and `delete` a name.
    //
    is_strict: bool = true,

    //
    // Whether a parameter may share its name with an earlier one: in the parameters of a
    // function, not an arrow function or a method, in non-strict code, as long as the parameter
    // list turns out simple and the body has no "use strict" directive.
    //
    allows_duplicate_parameters: bool = false,
};

//
// The context at the top level of a module: `await` can stand there, nothing else.
//
pub const module_context: Context = .{
    .in_function = false,
    .is_async = true,
    .is_generator = false,
    .in_parameters = false,
    .allow_super_property = false,
    .allow_super_call = false,
    .allow_new_target = false,
    .forbids_arguments = false,
    .in_static_block = false,
    .in_iteration = false,
    .in_switch = false,
    .label_base = 0,
};

//
// A label around the statement being parsed.
//
pub const Label = struct {
    //
    // The label's name, in the tree's strings.
    //
    name: StringReference,

    //
    // Whether it labels a loop, so `continue` can name it.
    //
    is_loop: bool,
};

//
// An identifier reference read while a rule records references, with what the rule needs to know
// to rewrite it.
//
pub const RecordedReference = struct {
    //
    // The Identifier node.
    //
    node: NodeIndex,

    //
    // The depth of the innermost scope that declared the name when it was read, 0 for the
    // module scope or none.
    //
    declared_depth: u32,
};

//
// A class constructor's parameter property, `public x`, as parse_parameter reads it, which
// ts-parse-parameter-properties.zig turns into a field and an assignment.
//
pub const ParameterProperty = struct {
    //
    // The parameter's name.
    //
    name: StringReference,

    //
    // Where the name is.
    //
    location: SourceLocation,
};

//
// Where the parser is in the module. Every parse function takes it, so they share one place in
// the tokens and one tree.
//
pub const Parser = struct {
    //
    // The tokenizer the tokens come from.
    //
    tokenizer: *Tokenizer,

    //
    // The tree of the item being parsed.
    //
    tree: *Tree,

    //
    // The diagnostic an error fills in.
    //
    diagnostic: *Diagnostic,

    //
    // Hears about each module specifier.
    //
    module_request_listener: ModuleRequestListener,

    //
    // The next token to read. Its text borrows the tokenizer.
    //
    current: Token,

    //
    // The token after `current`, once peek has read it. Its text borrows the tokenizer.
    //
    peeked: ?Token,

    //
    // The byte offset in the source just after the token before `current`, where the source text
    // of a function or class that ends at that token ends.
    //
    previous_end: u32,

    //
    // Where the source has the types the parser erased, by byte offsets, in the order they end, for a
    // reader of the text without its types (__compile_find_export_names in compiler.zig).
    //
    erased_ranges: std.ArrayList(diagnostic_module.SourceRange) = .empty,

    //
    // The byte offset in the source of the start of each line a token starts on, indexed by the
    // line less one, so source_offset can turn a node's location into a byte offset. Lines no
    // token starts on hold 0.
    //
    line_starts: std.ArrayList(u32),

    //
    // A stack of node indexes that the rules push the children of a list onto, then turn into a
    // NodeList with finish_list, so building a list allocates only when the stack grows.
    //
    scratch: std.ArrayList(NodeIndex),

    //
    // The labels around the statement being parsed, outermost first.
    //
    labels: std.ArrayList(Label),

    //
    // What the code around the parser's place allows.
    //
    context: Context,

    //
    // The location of the first `{ a = 1 }` shorthand with an initializer in the expression being
    // parsed, which is only valid once the expression turns into a pattern, or null.
    //
    cover_initializer_location: ?SourceLocation,

    //
    // The location of the first `await` or `yield` expression in the expression being parsed, so
    // parameters of an arrow function, which are parsed as an expression first, can be refused
    // when they hold one, or null.
    //
    yield_or_await_location: ?SourceLocation,

    //
    // The location of an `await` the statement parser has already read, when `await using` turned
    // out not to start an `await using` declaration, so the next unary expression is its operand.
    // Null otherwise.
    //
    pending_await_location: ?SourceLocation,

    //
    // The names each open scope declares and the names the module exports, for the early errors
    // of ts-parse-scopes.zig.
    //
    scope_state: parse_scopes.ScopeState,

    //
    // Whether the assignment expression that starts next cannot be an arrow function with a
    // return type annotation, as in the consequent of a conditional and a `case` test, where
    // `(a) : b` is a parenthesized expression before the `:`. That assignment expression takes
    // it into arrow_return_type_barred_at.
    //
    forbids_arrow_return_type: bool = false,

    //
    // The byte offset where the assignment expression being parsed starts, when it cannot be an
    // arrow function with a return type annotation, or null. An arrow function's expression body
    // and a conditional's alternate that start such an expression are barred in turn.
    //
    arrow_return_type_barred_at: ?u32 = null,

    //
    // The byte offset where the element being parsed of a parenthesized expression or an async
    // call's arguments starts, when it may still turn into an arrow function's parameter and so
    // end in the `?` of an optional parameter, or null.
    //
    cover_parameter_start: ?u32 = null,

    //
    // The location of the first `?` or type annotation of a parameter in the parenthesized
    // expression or async call's arguments being parsed, which only an arrow function's
    // parameters can have, or null.
    //
    parameter_type_location: ?SourceLocation = null,

    //
    // Whether the type that parse_type reads next is the type after a conditional type's
    // `extends`, which cannot itself be a conditional type unless it is in brackets. parse_type
    // takes it into type_is_extends_operand.
    //
    next_type_is_extends_operand: bool = false,

    //
    // Whether the type parse_type is reading at its own level, not in brackets, is the type after
    // a conditional type's `extends`.
    //
    type_is_extends_operand: bool = false,

    //
    // Whether the source may use `import.require("...")`, which only the source the compiler
    // writes around a CommonJS module uses. The compiler sets it after init_parser for such a
    // module, so a program's own code can never name it.
    //
    allows_internal_syntax: bool = false,

    //
    // Where the `{` that opens the body of the function the compiler wraps a CommonJS module in
    // stands, or null for any other module. That body is non-strict code unless it starts with a
    // "use strict" directive, as node's CommonJS wrapper is, so the parser parses it so. The
    // compiler sets it after init_parser, so a program's own code can never be read as non-strict
    // through it.
    //
    commonjs_body: ?SourceLocation = null,

    //
    // Where the first `await` read as a name since the start of the current function, class
    // field or static block stands, or null. A CommonJS module can name a binding `await`
    // outside an async function, but an async arrow function's parameters cannot, and they are
    // read as a call's arguments first, so the async arrow function checks this.
    //
    await_name_location: ?SourceLocation = null,

    //
    // Where the first parameter of the function being parsed that repeats an earlier one's name
    // stands, which Context.allows_duplicate_parameters let through, or null. The function
    // refuses it once its parameter list is not simple or its body says "use strict".
    //
    duplicate_parameter_location: ?SourceLocation = null,

    //
    // The identifier references read while an enum's members or a namespace's body are read, so
    // the rule can turn those that name a member or an export into member expressions once it
    // knows every name. ts-build-nodes.zig's begin_recording and rewrite_references use it.
    //
    references: std.ArrayList(RecordedReference) = .empty,

    //
    // How many rules are recording references now. parse_identifier_reference records only
    // when it is more than 0.
    //
    records_references: u32 = 0,

    //
    // The parameter properties of the constructors being read, innermost last. A class takes its
    // constructor's off the end once the constructor is read.
    //
    parameter_properties: std.ArrayList(ParameterProperty) = .empty,

    //
    // Whether the next parameters parse_parameters reads are a class constructor's, which can be
    // parameter properties. parse_parameters clears it.
    //
    reads_constructor_parameters: bool = false,

    //
    // How many auto-accessors with a name that is not an identifier the module has, which
    // ts-parse-auto-accessors.zig names their fields after: `_a`, `_b` and on.
    //
    auto_accessor_count: u32 = 0,

    //
    // The class decorators read before the `class` that parse_class is about to read, as an
    // ArrayExpression node, or null. parse_class takes them and sets it back to null.
    //
    class_decorators: ?NodeIndex = null,

    //
    // The name a declarator gives the class expression that starts its initializer, as
    // note_class_name in ts-parse-statements.zig notes it, or null. parse_class takes it and sets
    // it back to null.
    //
    class_context_name: ?StringReference = null,

    //
    // How many decorated classes the module has, which ts-parse-decorators.zig names each one's
    // state after: `__jsn_decorated_1` and on.
    //
    decorated_class_count: u32 = 0,

    //
    // Where the first decorated class of the module starts, or null for a module with none. Once
    // the module is read, parse_module_item adds the import of the decorator helpers there.
    //
    decorators_location: ?SourceLocation = null,

    //
    // Whether parse_module_item has added the import of the decorator helpers.
    //
    has_decorators_import: bool = false,

    //
    // The export that an exported decorated class still owes, `export { C }` or
    // `export { C as default }`, or null. A decorated class becomes a `let` that also declares
    // the class's state, so it cannot be exported as a declaration, which would export the state
    // too. parse_module_item returns the class first and this export as the next item.
    //
    pending_export: ?parse_decorators.PendingExport = null,

    //
    // The tokens peek_at read after `peeked`, in order. advance takes them one at a time, so
    // `peeked` holds a token whenever this does.
    //
    lookahead: std.ArrayList(Token) = .empty,

    //
    // Copies of the text and raw text of the tokens peek_at read, and of the current and peeked
    // tokens when it started reading, because the tokenizer reuses its buffers once it has read
    // two more tokens. The parser frees them once lookahead is empty and it has read three new
    // tokens, when no token it hands out can hold one any more.
    //
    lookahead_texts: std.ArrayList([]u8) = .empty,

    //
    // How many tokens the parser has read from the tokenizer since peek_at last read one.
    //
    reads_since_lookahead: u32 = 0,

    //
    // The import aliases, import bindings and references ts-parse-elision.zig keeps to decide
    // what the TypeScript compiler leaves out of its JavaScript.
    //
    elision: parse_elision.ElisionState = .{},
};

//
// Sets up `parser` to parse the module `tokenizer` reads into `tree`, which the caller set up
// with init_tree, filling in `diagnostic` on an error and passing module specifiers to
// `module_request_listener`. It reads the first token.
//
pub fn init_parser(
    gpa: Allocator,
    parser: *Parser,
    tokenizer: *Tokenizer,
    tree: *Tree,
    diagnostic: *Diagnostic,
    module_request_listener: ModuleRequestListener,
) ParseError!void {
    assert(tree.nodes.items.len == 0);

    parser.* = .{
        .tokenizer = tokenizer,
        .tree = tree,
        .diagnostic = diagnostic,
        .module_request_listener = module_request_listener,
        .current = undefined,
        .peeked = null,
        .previous_end = 0,
        .line_starts = .empty,
        .scratch = .empty,
        .labels = .empty,
        .context = module_context,
        .cover_initializer_location = null,
        .yield_or_await_location = null,
        .pending_await_location = null,
        .scope_state = undefined,
    };
    parse_scopes.init_scope_state(&parser.scope_state);
    tokenizer.reads_decorators = true;
    parser.current = try tokenizer_module.next_token(gpa, tokenizer, diagnostic);
    assert(parser.current.location.line >= 1);
    try __note_line_start(gpa, parser);
}

//
// Frees the memory of `parser`'s stacks and scope names. The tree and the tokenizer are the
// caller's.
//
pub fn deinit_parser(gpa: Allocator, parser: *Parser) void {
    assert(parser.labels.items.len <= parser.labels.capacity);

    if (parser.pending_export) |pending| {
        gpa.free(pending.local);
        parser.pending_export = null;
    }

    parser.scratch.deinit(gpa);
    __free_lookahead_texts(gpa, parser);
    parser.lookahead_texts.deinit(gpa);
    parser.lookahead.deinit(gpa);
    parser.references.deinit(gpa);
    parser.parameter_properties.deinit(gpa);
    parser.labels.deinit(gpa);
    parser.line_starts.deinit(gpa);
    parser.elision.deinit(gpa);
    parser.erased_ranges.deinit(gpa);
    parse_scopes.deinit_scope_state(gpa, &parser.scope_state);
}

//
// Notes that the parser erased the source from the byte offset `start` to the end of the token
// before the current one.
//
pub fn note_erased(gpa: Allocator, parser: *Parser, start: u32) ParseError!void {
    assert(parser.previous_end >= start);
    try parser.erased_ranges.append(gpa, .{
        .start = start,
        .end = parser.previous_end,
    });
}

//
// Finishes the module once parse_module_item has returned null, as finish_elision in
// ts-parse-elision.zig explains: it turns each import alias the TypeScript compiler leaves out
// into an empty statement and returns the import declarations none of whose bindings is read as
// a value, which the compiler leaves out when the module they name does not exist. The tree must
// still hold every item of the module. The result is owned by the parser.
//
pub fn finish_module(gpa: Allocator, parser: *Parser) ParseError![]const parse_elision.ErasableImport {
    assert(parser.current.kind == .end_of_file);
    return parse_elision.finish_elision(gpa, parser);
}

//
// Parses the next top-level item of the module into the tree and returns its node, or returns
// null at the end of the module, once the checks that need the whole module have passed. The
// caller reads the item's tree, then clears it with syntax_tree.clear_tree before the next call,
// so the tree only ever holds one item. Each item's private names are checked once the item is
// whole, because a method can use a name its class declares after it.
//
pub fn parse_module_item(gpa: Allocator, parser: *Parser) ParseError!?NodeIndex {
    assert(parser.scratch.items.len == 0);
    assert(parser.labels.items.len == 0);
    assert(parser.scope_state.scopes.items.len == 0);

    if (parser.pending_export) |pending| {
        parser.pending_export = null;
        defer gpa.free(pending.local);
        return try parse_decorators.build_pending_export(gpa, parser, pending);
    }
    if (parser.current.kind == .end_of_file) {
        try parse_scopes.check_module_end(parser);
        if (parser.decorators_location != null and !parser.has_decorators_import) {
            parser.has_decorators_import = true;
            return try parse_decorators.build_helpers_import(gpa, parser);
        }
        return null;
    }
    parser.context = module_context;
    const item = try __parse_module_item_tree(gpa, parser);
    try parse_classes.check_private_names(gpa, parser, item);
    return item;
}

//
// Parses the import declaration, export declaration or statement list item at the current token,
// for parse_module_item.
//
pub fn __parse_module_item_tree(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    assert(parser.current.kind != .end_of_file);
    assert(parser.context.label_base == 0);

    if (is_keyword(parser, .import)) {
        if (try parse_import_aliases.is_import_alias_start(gpa, parser)) {
            return try parse_import_aliases.parse_import_alias(gpa, parser);
        }
        const after = try peek(gpa, parser);
        if (after.kind != .left_parenthesis and after.kind != .period) {
            return try parse_modules.parse_import_declaration(gpa, parser);
        }
    }
    if (is_keyword(parser, .@"export")) {
        return try parse_modules.parse_export_declaration(gpa, parser);
    }
    return try parse_statements.parse_statement_list_item(gpa, parser);
}

//
// Moves to the next token: the peeked one if there is one, else a new one from the tokenizer.
// The first token peek_at read after the peeked one, if any, becomes the peeked one.
//
pub fn advance(gpa: Allocator, parser: *Parser) ParseError!void {
    assert(parser.current.kind != .end_of_file or parser.peeked == null);
    assert(parser.lookahead.items.len == 0 or parser.peeked != null);

    parser.previous_end = parser.current.end;
    if (parser.peeked) |token| {
        parser.current = token;
        parser.peeked = null;
        if (parser.lookahead.items.len > 0) {
            parser.peeked = parser.lookahead.orderedRemove(0);
        }
    } else {
        parser.current = try __read_token(gpa, parser);
    }
    try __note_line_start(gpa, parser);
}

//
// Reads a new token from the tokenizer for advance or peek, and frees the copies of
// lookahead_texts once it is the third token read since peek_at last read one.
//
pub fn __read_token(gpa: Allocator, parser: *Parser) ParseError!Token {
    assert(parser.lookahead.items.len == 0);

    const token = try tokenizer_module.next_token(gpa, parser.tokenizer, parser.diagnostic);
    if (parser.lookahead_texts.items.len > 0) {
        parser.reads_since_lookahead += 1;
        if (parser.reads_since_lookahead >= 3) {
            __free_lookahead_texts(gpa, parser);
        }
    }
    assert(token.location.line >= 1);
    return token;
}

//
// Frees the copies in lookahead_texts and empties it.
//
pub fn __free_lookahead_texts(gpa: Allocator, parser: *Parser) void {
    assert(parser.lookahead_texts.items.len <= parser.lookahead_texts.capacity);

    for (parser.lookahead_texts.items) |text| {
        gpa.free(text);
    }
    parser.lookahead_texts.clearRetainingCapacity();
    parser.reads_since_lookahead = 0;
}

//
// Notes in line_starts the byte offset where the current token's line starts.
//
pub fn __note_line_start(gpa: Allocator, parser: *Parser) Allocator.Error!void {
    const token = &parser.current;
    assert(token.location.line >= 1);
    assert(token.location.column >= 1);
    assert(token.start + 1 >= token.location.column);

    const index: usize = @intCast(token.location.line - 1);
    if (index < parser.line_starts.items.len) {
        return;
    }
    try parser.line_starts.appendNTimes(gpa, 0, index - parser.line_starts.items.len);
    try parser.line_starts.append(gpa, token.start + 1 - @as(u32, @intCast(token.location.column)));
}

//
// Returns the byte offset in the source of `location`, which must be where a token starts.
//
pub fn source_offset(parser: *const Parser, location: SourceLocation) u32 {
    assert(location.line >= 1);
    assert(location.line <= parser.line_starts.items.len);

    const line_start = parser.line_starts.items[@intCast(location.line - 1)];
    return line_start + @as(u32, @intCast(location.column - 1));
}

//
// Returns the token after the current one, reading it once. A rule may only peek where the
// current token can be neither the start of a regular expression nor the end of a template
// substitution, because those need the tokenizer to rescan from the current token.
//
pub fn peek(gpa: Allocator, parser: *Parser) ParseError!*const Token {
    if (parser.peeked == null) {
        parser.peeked = try __read_token(gpa, parser);
    }
    assert(parser.peeked != null);
    return &parser.peeked.?;
}

//
// Returns the token `distance` tokens after the current one, reading up to it once, where 1 is
// the token peek returns, so a rule can look past the next token, as the check for type arguments
// in an expression does. The tokens it reads wait in lookahead for advance. A token the
// tokenizer would read differently in another place, a `/` that may start a regular expression
// or a `}` that may end a template substitution, may only be the last token a rule reads this
// way, because the parser rescans such a token when nothing was read after it.
//
pub fn peek_at(gpa: Allocator, parser: *Parser, distance: u32) ParseError!Token {
    assert(distance >= 1);

    _ = try peek(gpa, parser);
    while (parser.lookahead.items.len + 1 < distance) {
        if (parser.lookahead.items.len == 0) {
            try __own_token_text(gpa, parser, &parser.current);
            try __own_token_text(gpa, parser, &parser.peeked.?);
        }
        try parser.lookahead.ensureUnusedCapacity(gpa, 1);
        var token = try tokenizer_module.next_token(gpa, parser.tokenizer, parser.diagnostic);
        try __own_token_text(gpa, parser, &token);
        parser.lookahead.appendAssumeCapacity(token);
        parser.reads_since_lookahead = 0;
    }
    assert(parser.peeked != null);
    if (distance == 1) {
        return parser.peeked.?;
    }
    return parser.lookahead.items[distance - 2];
}

//
// Points `token`'s text and raw text at copies kept in lookahead_texts, so they outlast the
// tokenizer's buffers while peek_at reads on.
//
pub fn __own_token_text(gpa: Allocator, parser: *Parser, token: *Token) Allocator.Error!void {
    assert(token.location.line >= 1);

    try parser.lookahead_texts.ensureUnusedCapacity(gpa, 2);
    if (token.text.len > 0) {
        const copy = try gpa.dupe(u8, token.text);
        parser.lookahead_texts.appendAssumeCapacity(copy);
        token.text = copy;
    }
    if (token.raw.len > 0) {
        const copy = try gpa.dupe(u8, token.raw);
        parser.lookahead_texts.appendAssumeCapacity(copy);
        token.raw = copy;
    }
    assert(parser.lookahead_texts.items.len <= parser.lookahead_texts.capacity);
}

//
// Reads the current `/` or `/=` token again as a regular expression literal, because the grammar
// expects an expression here.
//
pub fn rescan_regular_expression(gpa: Allocator, parser: *Parser) ParseError!void {
    assert(parser.peeked == null);
    assert(parser.current.kind == .slash or parser.current.kind == .slash_equal);

    parser.current = try tokenizer_module.rescan_regular_expression(
        gpa,
        parser.tokenizer,
        parser.current,
        parser.diagnostic,
    );
}

//
// Reads the current `}` token again as the continuation of a template, because it ends a
// substitution.
//
pub fn rescan_template_continuation(gpa: Allocator, parser: *Parser) ParseError!void {
    assert(parser.peeked == null);
    assert(parser.current.kind == .right_brace);

    parser.current = try tokenizer_module.rescan_template_continuation(
        gpa,
        parser.tokenizer,
        parser.current,
        parser.diagnostic,
    );
}

//
// Fills in the diagnostic with `message` at `location` and returns error.InvalidSyntax, so every
// rule reports an error the same way: `return parser_module.fail(parser, location, "...")`.
//
pub fn fail(parser: *Parser, location: SourceLocation, message: []const u8) SyntaxError {
    assert(message.len > 0);
    assert(location.line >= 1);

    parser.diagnostic.* = .{
        .location = location,
        .message = message,
    };
    return error.InvalidSyntax;
}

//
// Reports `message` at the current token unless it is of `kind`, and moves past it when it is,
// returning its location.
//
pub fn expect(
    gpa: Allocator,
    parser: *Parser,
    kind: Token.Kind,
    message: []const u8,
) ParseError!SourceLocation {
    const location = parser.current.location;
    if (parser.current.kind != kind) {
        return fail(parser, location, message);
    }
    try advance(gpa, parser);
    return location;
}

//
// Moves past the current token when it is of `kind` and returns whether it did.
//
pub fn eat(gpa: Allocator, parser: *Parser, kind: Token.Kind) ParseError!bool {
    if (parser.current.kind != kind) {
        return false;
    }
    try advance(gpa, parser);
    assert(parser.current.location.line >= 1);
    return true;
}

//
// Returns whether the current token is the keyword or contextual keyword `keyword`, written with
// no escape.
//
pub fn is_keyword(parser: *const Parser, keyword: Keyword) bool {
    assert(keyword != .none);

    return parser.current.kind == .identifier and parser.current.keyword == keyword and
        !parser.current.is_escaped;
}

//
// Moves past the current token when it is the keyword `keyword` and returns whether it did.
//
pub fn eat_keyword(gpa: Allocator, parser: *Parser, keyword: Keyword) ParseError!bool {
    if (!is_keyword(parser, keyword)) {
        return false;
    }
    try advance(gpa, parser);
    return true;
}

//
// Reports `message` unless the current token is the keyword `keyword`, and moves past it.
//
pub fn expect_keyword(
    gpa: Allocator,
    parser: *Parser,
    keyword: Keyword,
    message: []const u8,
) ParseError!SourceLocation {
    const location = parser.current.location;
    if (!is_keyword(parser, keyword)) {
        return fail(parser, location, message);
    }
    try advance(gpa, parser);
    return location;
}

//
// Ends a statement that ends with `;` in the grammar: moves past the `;`, or accepts its absence
// by automatic semicolon insertion when the current token is `}`, the end of the file or on a
// later line, and otherwise reports that a `;` was expected.
//
pub fn consume_semicolon(gpa: Allocator, parser: *Parser) ParseError!void {
    if (try eat(gpa, parser, .semicolon)) {
        return;
    }
    const kind = parser.current.kind;
    if (kind == .right_brace or kind == .end_of_file or parser.current.newline_before) {
        return;
    }
    return fail(parser, parser.current.location, "Expected `;` or a new line here.");
}

//
// Adds a node to the tree and returns its index.
//
pub fn add_node(
    gpa: Allocator,
    parser: *Parser,
    location: SourceLocation,
    data: syntax_tree.Data,
) ParseError!NodeIndex {
    assert(location.line >= 1);

    return syntax_tree.add_node(gpa, parser.tree, .{
        .location = location,
        .is_parenthesized = false,
        .data = data,
    });
}

//
// Returns the node at `index` for the rule to change, such as setting is_parenthesized or turning
// an expression into a pattern. The pointer is valid until the next node is added.
//
pub fn node_pointer(parser: *Parser, index: NodeIndex) *syntax_tree.Node {
    assert(index < parser.tree.nodes.items.len);

    const node = &parser.tree.nodes.items[index];
    assert(node.location.line >= 1);
    return node;
}

//
// Returns where the scratch stack is, so a rule can push a list's children and turn them into a
// NodeList with finish_list from there.
//
pub fn begin_list(parser: *const Parser) u32 {
    const start: u32 = @intCast(parser.scratch.items.len);
    assert(start <= parser.scratch.capacity);
    return start;
}

//
// Pushes a child onto the scratch stack.
//
pub fn push_list_item(gpa: Allocator, parser: *Parser, index: NodeIndex) ParseError!void {
    assert(index < parser.tree.nodes.items.len);

    try parser.scratch.append(gpa, index);
}

//
// Turns the children pushed since `start` into a NodeList in the tree, and takes them off the
// scratch stack.
//
pub fn finish_list(gpa: Allocator, parser: *Parser, start: u32) ParseError!NodeList {
    assert(start <= parser.scratch.items.len);

    const list = try syntax_tree.add_node_list(gpa, parser.tree, parser.scratch.items[start..]);
    parser.scratch.shrinkRetainingCapacity(start);
    assert(parser.scratch.items.len == start);
    return list;
}

//
// Copies the current token's text into the tree's strings, so a node can keep it after the token
// is gone.
//
pub fn add_token_text(gpa: Allocator, parser: *Parser) ParseError!StringReference {
    return syntax_tree.add_string(gpa, parser.tree, parser.current.text);
}

//
// Parses an identifier name, any name including reserved words, as after `.` or as a property
// key, into an Identifier node.
//
pub fn parse_identifier_name(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    const location = parser.current.location;
    if (parser.current.kind != .identifier) {
        return fail(parser, location, "Expected a name here.");
    }
    const name = try add_token_text(gpa, parser);
    try advance(gpa, parser);
    return add_node(gpa, parser, location, .{ .identifier = name });
}

//
// Checks that the current token can name a binding or a reference here: an identifier that is no
// reserved word of the code here, nor `arguments` where class fields and static blocks forbid
// it. With `is_binding`, `eval` and `arguments` cannot be declared either in strict mode code.
//
pub fn check_identifier(parser: *Parser, is_binding: bool) SyntaxError!void {
    const token = parser.current;
    if (token.kind != .identifier) {
        return fail(parser, token.location, "Expected a name here.");
    }
    if (token.keyword == .@"await") {
        if (parser.context.in_static_block) {
            return fail(parser, token.location, "A class static block cannot use `await`.");
        }
        // A CommonJS module is a script, as node runs it, where `await` is a name outside an
        // async function. An ES module reserves it everywhere.
        if (parser.commonjs_body == null) {
            return fail(parser, token.location, "`await` is a reserved word in a module.");
        }
        if (parser.context.is_async) {
            return fail(parser, token.location, "An async function cannot use `await` as a name.");
        }
        if (parser.await_name_location == null) {
            parser.await_name_location = token.location;
        }
    }
    if (is_reserved_here(parser, token.keyword)) {
        return fail(parser, token.location, "This reserved word cannot be a name.");
    }
    if (token.keyword == .arguments and parser.context.forbids_arguments) {
        if (parser.context.in_static_block) {
            return fail(parser, token.location, "A class static block cannot use `arguments`.");
        }
        return fail(parser, token.location, "A class field cannot use `arguments`.");
    }
    if (is_binding and parser.context.is_strict and
        (token.keyword == .eval or token.keyword == .arguments))
    {
        return fail(parser, token.location, "A module cannot declare `eval` or `arguments`.");
    }
}

//
// Returns whether `keyword` is a reserved word in the code at the parser's place, so it cannot
// be a name there. Strict mode code reserves every word is_reserved_word names but `await`,
// which only an ES module, an async function and a class static block reserve. Non-strict mode
// code leaves `implements`, `interface`, `let`, `package`, `private`, `protected`, `public` and
// `static` free as names, and `yield` outside a generator, as ECMAScript does.
//
pub fn is_reserved_here(parser: *const Parser, keyword: tokenizer_module.Keyword) bool {
    if (!tokenizer_module.is_reserved_word(keyword)) {
        return false;
    }
    // `await` is reserved in an ES module, an async function and a class static block. A
    // CommonJS module is a script, where it is a name elsewhere, in strict mode code too.
    if (keyword == .@"await") {
        return parser.commonjs_body == null or parser.context.is_async or
            parser.context.in_static_block;
    }
    if (parser.context.is_strict) {
        return true;
    }
    return switch (keyword) {
        .implements, .interface, .let, .package, .private, .protected, .public, .static => false,
        .yield => parser.context.is_generator,
        else => true,
    };
}

//
// Checks that the current token can name a label, in a `label:` statement or after `break` or
// `continue`. Labels live apart from bindings, so `arguments` names a label even in a class field
// or static block, where it cannot name a reference.
//
pub fn check_label_identifier(parser: *Parser) SyntaxError!void {
    const forbids_arguments = parser.context.forbids_arguments;
    parser.context.forbids_arguments = false;
    defer parser.context.forbids_arguments = forbids_arguments;
    try check_identifier(parser, false);
}

//
// Parses the name of a binding, such as a declared variable, parameter or function, into an
// Identifier node.
//
pub fn parse_binding_identifier(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    try check_identifier(parser, true);
    const location = parser.current.location;
    const name = try add_token_text(gpa, parser);
    try advance(gpa, parser);
    return add_node(gpa, parser, location, .{ .identifier = name });
}

//
// Parses a name that refers to a binding into an Identifier node.
//
pub fn parse_identifier_reference(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    try check_identifier(parser, false);
    const location = parser.current.location;
    const name = try add_token_text(gpa, parser);
    try advance(gpa, parser);
    const node = try add_node(gpa, parser, location, .{ .identifier = name });
    if (parser.records_references > 0) {
        try record_reference(gpa, parser, node);
    }
    try parse_elision.note_reference(gpa, parser, syntax_tree.string_bytes(parser.tree, name));
    return node;
}

//
// Records the Identifier `node` for the rules recording references, with the depth of the
// innermost scope that declares its name now.
//
pub fn record_reference(gpa: Allocator, parser: *Parser, node: NodeIndex) ParseError!void {
    assert(parser.records_references > 0);

    const name = syntax_tree.string_bytes(parser.tree, syntax_tree.node_at(parser.tree, node)
        .data.identifier);
    assert(name.len > 0);
    try parser.references.append(gpa, .{
        .node = node,
        .declared_depth = parse_scopes.innermost_declaring_depth(parser, name),
    });
}

//
// Drops the record of the Identifier `node`, which turned out to be a parameter of an arrow
// function rather than a reference, so no rule rewrites it.
//
pub fn forget_reference(parser: *Parser, node: NodeIndex) void {
    assert(node < parser.tree.nodes.items.len);

    var index = parser.references.items.len;
    while (index > 0) {
        index -= 1;
        if (parser.references.items[index].node == node) {
            _ = parser.references.orderedRemove(index);
            return;
        }
    }
}

//
// Runs `function` with `context` in place of the parser's context and restores the old one
// afterwards, even when it fails, so a rule for a function, class or loop can change what the code
// inside it allows. `function` is called as function(gpa, parser, arguments...).
//
pub fn with_context(
    gpa: Allocator,
    parser: *Parser,
    context: Context,
    comptime function: anytype,
    arguments: anytype,
) @typeInfo(@TypeOf(function)).@"fn".return_type.? {
    const saved = parser.context;
    defer parser.context = saved;
    parser.context = context;
    return @call(.auto, function, .{ gpa, parser } ++ arguments);
}

test {
    _ = @import("ts-parser.test.zig");
}
