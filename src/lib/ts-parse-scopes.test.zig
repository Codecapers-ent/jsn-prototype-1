//
// Tests ts-parse-scopes.zig. Each test sets up a parser over a source of blanks, so no token gets
// in the way, then enters and exits scopes and declares and exports names directly, and checks
// which declarations the grammar's early errors refuse and where the error points.
//

const std = @import("std");
const diagnostic_module = @import("diagnostic.zig");
const parse_scopes = @import("ts-parse-scopes.zig");
const parser_module = @import("ts-parser.zig");
const syntax_tree = @import("syntax-tree.zig");
const tokenizer_module = @import("tokenizer.zig");

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const expectError = std.testing.expectError;
const Allocator = std.mem.Allocator;
const Diagnostic = diagnostic_module.Diagnostic;
const SourceLocation = diagnostic_module.SourceLocation;
const BindingKind = parse_scopes.BindingKind;
const Parser = parser_module.Parser;

//
// A parser over a source of blanks, for the scope functions to work on.
//
const Fixture = struct {
    reader: std.Io.Reader,
    tokenizer: tokenizer_module.Tokenizer,
    tree: syntax_tree.Tree,
    diagnostic: Diagnostic,
    parser: Parser,
    listener_context: u8,
};

//
// Takes no note of a module specifier.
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
// Sets up `fixture` with a parser over four blanks.
//
fn init_fixture(gpa: Allocator, fixture: *Fixture) !void {
    fixture.reader = std.Io.Reader.fixed("    ");
    tokenizer_module.init_tokenizer(&fixture.tokenizer, &fixture.reader);
    errdefer tokenizer_module.deinit_tokenizer(gpa, &fixture.tokenizer);
    syntax_tree.init_tree(&fixture.tree);
    errdefer syntax_tree.deinit_tree(gpa, &fixture.tree);
    fixture.diagnostic = .{
        .location = .{
            .line = 1,
            .column = 1,
        },
        .message = "no error",
    };
    fixture.listener_context = 0;
    try parser_module.init_parser(
        gpa,
        &fixture.parser,
        &fixture.tokenizer,
        &fixture.tree,
        &fixture.diagnostic,
        .{
            .context = &fixture.listener_context,
            .on_module_request = ignore_module_request,
        },
    );
}

//
// Frees the memory of `fixture`.
//
fn deinit_fixture(gpa: Allocator, fixture: *Fixture) void {
    parser_module.deinit_parser(gpa, &fixture.parser);
    syntax_tree.deinit_tree(gpa, &fixture.tree);
    tokenizer_module.deinit_tokenizer(gpa, &fixture.tokenizer);
}

//
// Returns a location on line 1 at `column`, so each declaration of a test has its own place.
//
fn at(column: u64) SourceLocation {
    return .{
        .line = 1,
        .column = column,
    };
}

//
// One step of a scope test: enter a scope, exit one, or declare a name.
//
const Step = union(enum) {
    enter: parse_scopes.ScopeKind,
    exit,
    declare: struct {
        name: []const u8,
        kind: BindingKind,
    },
};

//
// Runs `steps` on a new parser and returns the 1-based index of the step whose declaration the
// scopes refused, or 0 when every step passed, so a table of cases can say which one fails.
//
fn run_steps(steps: []const Step) !u64 {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture);
    defer deinit_fixture(gpa, &fixture);
    for (steps, 1..) |step, number| {
        switch (step) {
            .enter => |kind| try parse_scopes.enter_scope(gpa, &fixture.parser, kind),
            .exit => try parse_scopes.exit_scope(gpa, &fixture.parser),
            .declare => |declaration| {
                parse_scopes.declare(
                    gpa,
                    &fixture.parser,
                    declaration.name,
                    declaration.kind,
                    at(number),
                ) catch |err| {
                    try expectEqual(error.InvalidSyntax, err);
                    try expectEqual(@as(u64, number), fixture.diagnostic.location.column);
                    return number;
                };
            },
        }
    }
    return 0;
}

//
// Returns a step that declares `name` as `kind`.
//
fn decl(name: []const u8, kind: BindingKind) Step {
    return .{
        .declare = .{
            .name = name,
            .kind = kind,
        },
    };
}

test "init_scope_state starts with only the module scope" {
    var state: parse_scopes.ScopeState = undefined;
    parse_scopes.init_scope_state(&state);
    defer parse_scopes.deinit_scope_state(std.testing.allocator, &state);
    try expectEqual(@as(usize, 0), state.scopes.items.len);
    try expect(!state.is_exporting);
}

test "deinit_scope_state frees every list and map" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture);
    try parse_scopes.enter_scope(gpa, &fixture.parser, .block);
    try parse_scopes.declare(gpa, &fixture.parser, "a", .lexical, at(1));
    try parse_scopes.declare(gpa, &fixture.parser, "b", .var_binding, at(2));
    try parse_scopes.add_export_name(gpa, &fixture.parser, "c", at(3));
    try parse_scopes.add_local_export(gpa, &fixture.parser, "d", at(4));
    deinit_fixture(gpa, &fixture);
}

test "add_name and name_at keep names of any bytes" {
    const gpa = std.testing.allocator;
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(gpa);
    const first = try parse_scopes.add_name(gpa, &bytes, "name");
    const empty = try parse_scopes.add_name(gpa, &bytes, "");
    const binary = try parse_scopes.add_name(gpa, &bytes, "a\x00b");
    try expectEqual(@as(u32, 0), first);
    try expectEqualStrings("name", parse_scopes.name_at(&bytes, first));
    try expectEqualStrings("", parse_scopes.name_at(&bytes, empty));
    try expectEqualStrings("a\x00b", parse_scopes.name_at(&bytes, binary));
}

test "NameContext and NameAdapter hash a name the same" {
    const gpa = std.testing.allocator;
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(gpa);
    const offset = try parse_scopes.add_name(gpa, &bytes, "abc");
    const other = try parse_scopes.add_name(gpa, &bytes, "abd");
    const context: parse_scopes.NameContext = .{
        .bytes = &bytes,
    };
    const adapter: parse_scopes.NameAdapter = .{
        .bytes = &bytes,
    };
    try expectEqual(context.hash(offset), adapter.hash("abc"));
    try expect(context.eql(offset, offset));
    try expect(!context.eql(offset, other));
    try expect(adapter.eql("abc", offset));
    try expect(!adapter.eql("abc", other));
}

test "enter_scope and exit_scope keep a stack and empty the item's names at the end" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture);
    defer deinit_fixture(gpa, &fixture);
    const parser = &fixture.parser;
    try expectEqual(parse_scopes.ScopeKind.module, parse_scopes.current_scope_kind(parser));
    try parse_scopes.enter_scope(gpa, parser, .function);
    try parse_scopes.enter_scope(gpa, parser, .block);
    try expectEqual(parse_scopes.ScopeKind.block, parse_scopes.current_scope_kind(parser));
    try parse_scopes.declare(gpa, parser, "a", .lexical, at(1));
    try parse_scopes.declare(gpa, parser, "b", .var_binding, at(2));
    try expectEqual(@as(usize, 3), parser.scope_state.item_entry_log.items.len);
    try parse_scopes.exit_scope(gpa, parser);
    try expectEqual(@as(usize, 1), parser.scope_state.item_entry_log.items.len);
    try expectEqual(parse_scopes.ScopeKind.function, parse_scopes.current_scope_kind(parser));
    try parse_scopes.declare(gpa, parser, "a", .lexical, at(3));
    try expectError(error.InvalidSyntax, parse_scopes.declare(gpa, parser, "b", .lexical, at(4)));
    try parse_scopes.exit_scope(gpa, parser);
    try expectEqual(@as(usize, 0), parser.scope_state.item_names.count());
    try expectEqual(@as(usize, 0), parser.scope_state.item_name_bytes.items.len);
    try expectEqual(@as(usize, 0), parser.scope_state.item_entries.items.len);
}

test "current_scope_kind names the innermost scope" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture);
    defer deinit_fixture(gpa, &fixture);
    const kinds = [_]parse_scopes.ScopeKind{ .static_block, .catch_clause, .block, .function };
    for (kinds) |kind| {
        try parse_scopes.enter_scope(gpa, &fixture.parser, kind);
        try expectEqual(kind, parse_scopes.current_scope_kind(&fixture.parser));
    }
}

test "declare refuses a lexical name declared twice in one scope" {
    try expectEqual(@as(u64, 2), try run_steps(&.{
        decl("a", .lexical),
        decl("a", .lexical),
    }));
    try expectEqual(@as(u64, 2), try run_steps(&.{
        decl("a", .import),
        decl("a", .function_declaration),
    }));
    try expectEqual(@as(u64, 2), try run_steps(&.{
        decl("a", .function_declaration),
        decl("a", .function_declaration),
    }));
    try expectEqual(@as(u64, 3), try run_steps(&.{
        .{ .enter = .block },
        decl("a", .function_declaration),
        decl("a", .function_declaration),
    }));
    try expectEqual(@as(u64, 0), try run_steps(&.{
        decl("a", .lexical),
        .{ .enter = .block },
        decl("a", .lexical),
        .exit,
        .{ .enter = .block },
        decl("a", .function_declaration),
    }));
}

test "declare refuses a var and a lexical name in the scopes the var passes" {
    try expectEqual(@as(u64, 2), try run_steps(&.{
        decl("a", .var_binding),
        decl("a", .lexical),
    }));
    try expectEqual(@as(u64, 2), try run_steps(&.{
        decl("a", .lexical),
        decl("a", .var_binding),
    }));
    try expectEqual(@as(u64, 3), try run_steps(&.{
        decl("a", .import),
        .{ .enter = .block },
        decl("a", .var_binding),
    }));
    try expectEqual(@as(u64, 4), try run_steps(&.{
        .{ .enter = .block },
        decl("a", .var_binding),
        .exit,
        decl("a", .function_declaration),
    }));
    try expectEqual(@as(u64, 4), try run_steps(&.{
        .{ .enter = .block },
        decl("a", .lexical),
        .{ .enter = .block },
        decl("a", .var_binding),
    }));
    try expectEqual(@as(u64, 0), try run_steps(&.{
        decl("a", .lexical),
        .{ .enter = .function },
        decl("a", .var_binding),
        .{ .enter = .block },
        decl("a", .var_binding),
        decl("b", .var_binding),
        .exit,
        decl("b", .var_binding),
        .exit,
        decl("b", .lexical),
    }));
    try expectEqual(@as(u64, 0), try run_steps(&.{
        decl("a", .var_binding),
        decl("a", .var_binding),
        .{ .enter = .static_block },
        decl("a", .lexical),
        .exit,
    }));
}

test "declare treats a function at the top of a function body or static block as a var" {
    const kinds = [_]parse_scopes.ScopeKind{ .function, .static_block };
    for (kinds) |kind| {
        try expectEqual(@as(u64, 0), try run_steps(&.{
            .{ .enter = kind },
            decl("a", .function_declaration),
            decl("a", .function_declaration),
            decl("a", .var_binding),
            decl("b", .var_binding),
            decl("b", .function_declaration),
        }));
        try expectEqual(@as(u64, 3), try run_steps(&.{
            .{ .enter = kind },
            decl("a", .lexical),
            decl("a", .function_declaration),
        }));
        try expectEqual(@as(u64, 3), try run_steps(&.{
            .{ .enter = kind },
            decl("a", .function_declaration),
            decl("a", .lexical),
        }));
    }
    try expectEqual(@as(u64, 4), try run_steps(&.{
        .{ .enter = .function },
        .{ .enter = .block },
        decl("a", .function_declaration),
        decl("a", .var_binding),
    }));
}

test "declare checks parameters against the names of the body" {
    try expectEqual(@as(u64, 0), try run_steps(&.{
        .{ .enter = .function },
        decl("a", .parameter),
        decl("a", .var_binding),
        decl("a", .function_declaration),
        .{ .enter = .block },
        decl("a", .lexical),
    }));
    try expectEqual(@as(u64, 3), try run_steps(&.{
        .{ .enter = .function },
        decl("a", .parameter),
        decl("a", .parameter),
    }));
    try expectEqual(@as(u64, 3), try run_steps(&.{
        .{ .enter = .function },
        decl("a", .parameter),
        decl("a", .lexical),
    }));
}

test "declare lets a var share the name of a single-name catch parameter" {
    try expectEqual(@as(u64, 0), try run_steps(&.{
        .{ .enter = .catch_clause },
        decl("e", .catch_parameter),
        decl("e", .var_binding),
        .{ .enter = .block },
        decl("e", .var_binding),
    }));
    try expectEqual(@as(u64, 3), try run_steps(&.{
        .{ .enter = .catch_clause },
        decl("e", .catch_parameter),
        decl("e", .lexical),
    }));
    try expectEqual(@as(u64, 3), try run_steps(&.{
        .{ .enter = .catch_clause },
        decl("e", .catch_parameter),
        decl("e", .function_declaration),
    }));
    try expectEqual(@as(u64, 3), try run_steps(&.{
        .{ .enter = .catch_clause },
        decl("e", .lexical),
        decl("e", .var_binding),
    }));
}

//
// Makes each early error declare reports in turn, on a new parser each time, and checks the
// message and location of each, so every refusal of __declare_in_current_scope and __declare_var
// says what went wrong rather than only that something did.
//
test "declare reports each early error with its own message" {
    const gpa = std.testing.allocator;
    const already = "This name is already declared in this scope.";
    const lexical = "This name is already declared with `let`, `const`, `class`, `function` " ++
        "or `import`.";
    const parameters = "A function cannot have two parameters of the same name.";
    const Case = struct {
        scope: ?parse_scopes.ScopeKind,
        first: BindingKind,
        second: BindingKind,
        message: []const u8,
    };
    const cases = [_]Case{
        .{
            .scope = .function,
            .first = .lexical,
            .second = .function_declaration,
            .message = already,
        },
        .{
            .scope = .block,
            .first = .lexical,
            .second = .function_declaration,
            .message = already,
        },
        .{ .scope = .function, .first = .parameter, .second = .parameter, .message = parameters },
        .{ .scope = null, .first = .import, .second = .lexical, .message = already },
        .{ .scope = null, .first = .lexical, .second = .var_binding, .message = lexical },
    };
    for (cases) |case| {
        var fixture: Fixture = undefined;
        try init_fixture(gpa, &fixture);
        defer deinit_fixture(gpa, &fixture);
        const parser = &fixture.parser;
        if (case.scope) |kind| {
            try parse_scopes.enter_scope(gpa, parser, kind);
        }
        try parse_scopes.declare(gpa, parser, "a", case.first, at(1));
        try expectError(
            error.InvalidSyntax,
            parse_scopes.declare(gpa, parser, "a", case.second, at(2)),
        );
        try expectEqualStrings(case.message, fixture.diagnostic.message);
        try expectEqual(@as(u64, 2), fixture.diagnostic.location.column);
    }
}

test "declare exports names of the module scope while a declaration is exported" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture);
    defer deinit_fixture(gpa, &fixture);
    const parser = &fixture.parser;
    parser.scope_state.is_exporting = true;
    try parse_scopes.declare(gpa, parser, "a", .lexical, at(1));
    try parse_scopes.enter_scope(gpa, parser, .function);
    try parse_scopes.declare(gpa, parser, "b", .parameter, at(2));
    try parse_scopes.exit_scope(gpa, parser);
    try expectEqual(@as(u32, 1), parser.scope_state.export_names.count());
    try expectError(error.InvalidSyntax, parse_scopes.add_export_name(gpa, parser, "a", at(3)));
    try parse_scopes.add_export_name(gpa, parser, "b", at(4));
}

test "__declare_in_current_scope sets the flag of each kind" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture);
    defer deinit_fixture(gpa, &fixture);
    const parser = &fixture.parser;
    const declare = parse_scopes.__declare_in_current_scope;
    try declare(gpa, parser, "a", .import, at(1));
    try parse_scopes.enter_scope(gpa, parser, .function);
    try declare(gpa, parser, "p", .parameter, at(2));
    try declare(gpa, parser, "f", .function_declaration, at(3));
    try parse_scopes.enter_scope(gpa, parser, .catch_clause);
    try declare(gpa, parser, "e", .catch_parameter, at(4));
    const flags_of = parse_scopes.__declare_flags_pointer;
    try expect((try flags_of(gpa, parser, "a", 0)).is_lexical);
    try expect((try flags_of(gpa, parser, "p", 1)).is_parameter);
    try expect((try flags_of(gpa, parser, "f", 1)).is_function);
    try expect((try flags_of(gpa, parser, "e", 2)).is_catch_parameter);
    try expectError(error.InvalidSyntax, declare(gpa, parser, "e", .lexical, at(5)));
    const message = "This name is already declared in this scope.";
    try expectEqualStrings(message, fixture.diagnostic.message);
}

test "__declare_var marks every scope out to the nearest var scope" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture);
    defer deinit_fixture(gpa, &fixture);
    const parser = &fixture.parser;
    try parse_scopes.enter_scope(gpa, parser, .block);
    try parse_scopes.enter_scope(gpa, parser, .function);
    try parse_scopes.enter_scope(gpa, parser, .block);
    try parse_scopes.enter_scope(gpa, parser, .catch_clause);
    try parse_scopes.__declare_var(gpa, parser, "v", at(1));
    const flags_of = parse_scopes.__declare_flags_pointer;
    try expect((try flags_of(gpa, parser, "v", 4)).is_var);
    try expect((try flags_of(gpa, parser, "v", 3)).is_var);
    try expect((try flags_of(gpa, parser, "v", 2)).is_var);
    try expect(!(try flags_of(gpa, parser, "v", 1)).is_var);
    try expect(!parse_scopes.is_module_name(parser, "v"));
    try parse_scopes.enter_scope(gpa, parser, .block);
    try parse_scopes.declare(gpa, parser, "w", .lexical, at(2));
    try parse_scopes.enter_scope(gpa, parser, .block);
    try expectError(error.InvalidSyntax, parse_scopes.__declare_var(gpa, parser, "w", at(3)));
    try expectEqual(@as(u64, 3), fixture.diagnostic.location.column);
}

test "__declare_flags_pointer keeps each name's chain from the deepest scope out" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture);
    defer deinit_fixture(gpa, &fixture);
    const parser = &fixture.parser;
    try parse_scopes.enter_scope(gpa, parser, .block);
    try parse_scopes.enter_scope(gpa, parser, .block);
    try parse_scopes.enter_scope(gpa, parser, .block);
    const flags_of = parse_scopes.__declare_flags_pointer;
    (try flags_of(gpa, parser, "n", 1)).is_var = true;
    (try flags_of(gpa, parser, "n", 3)).is_lexical = true;
    (try flags_of(gpa, parser, "n", 2)).is_function = true;
    const state = &parser.scope_state;
    const head = state.item_names.getAdapted(@as([]const u8, "n"), parse_scopes.NameAdapter{
        .bytes = &state.item_name_bytes,
    }).?;
    const first = state.item_entries.items[head];
    const second = state.item_entries.items[first.next];
    const third = state.item_entries.items[second.next];
    try expectEqual(@as(u32, 3), first.depth);
    try expectEqual(@as(u32, 2), second.depth);
    try expectEqual(@as(u32, 1), third.depth);
    try expectEqual(parse_scopes.no_entry, third.next);
    try expect((try flags_of(gpa, parser, "n", 2)).is_function);
    (try flags_of(gpa, parser, "m", 0)).is_var = true;
    try expect(parse_scopes.is_module_name(parser, "m"));
    try expectEqual(@as(usize, 3), state.item_entries.items.len);
}

test "is_module_name finds only names of the module scope" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture);
    defer deinit_fixture(gpa, &fixture);
    try parse_scopes.declare(gpa, &fixture.parser, "a", .import, at(1));
    try parse_scopes.enter_scope(gpa, &fixture.parser, .block);
    try parse_scopes.declare(gpa, &fixture.parser, "b", .lexical, at(2));
    try expect(parse_scopes.is_module_name(&fixture.parser, "a"));
    try expect(!parse_scopes.is_module_name(&fixture.parser, "b"));
}

test "innermost_declaring_depth finds the deepest scope that declares a name" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture);
    defer deinit_fixture(gpa, &fixture);
    const parser = &fixture.parser;

    try parse_scopes.declare(gpa, parser, "a", .lexical, at(1));
    try parse_scopes.enter_scope(gpa, parser, .function);
    try parse_scopes.declare(gpa, parser, "b", .lexical, at(2));
    try parse_scopes.enter_scope(gpa, parser, .block);
    try parse_scopes.declare(gpa, parser, "b", .lexical, at(3));
    try expectEqual(0, parse_scopes.innermost_declaring_depth(parser, "a"));
    try expectEqual(2, parse_scopes.innermost_declaring_depth(parser, "b"));
    try expectEqual(0, parse_scopes.innermost_declaring_depth(parser, "c"));
    try parse_scopes.exit_scope(gpa, parser);
    try expectEqual(1, parse_scopes.innermost_declaring_depth(parser, "b"));
    try parse_scopes.exit_scope(gpa, parser);
}

test "is_declared_in_current_scope looks only at the innermost scope" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture);
    defer deinit_fixture(gpa, &fixture);
    const parser = &fixture.parser;

    try parse_scopes.declare(gpa, parser, "a", .lexical, at(1));
    try expect(parse_scopes.is_declared_in_current_scope(parser, "a"));
    try expect(!parse_scopes.is_declared_in_current_scope(parser, "b"));
    try parse_scopes.enter_scope(gpa, parser, .function);
    try parse_scopes.declare(gpa, parser, "b", .lexical, at(2));
    try parse_scopes.enter_scope(gpa, parser, .block);
    try parse_scopes.declare(gpa, parser, "c", .lexical, at(3));
    try expect(!parse_scopes.is_declared_in_current_scope(parser, "a"));
    try expect(!parse_scopes.is_declared_in_current_scope(parser, "b"));
    try expect(parse_scopes.is_declared_in_current_scope(parser, "c"));
    try expect(!parse_scopes.is_declared_in_current_scope(parser, "d"));
    try parse_scopes.exit_scope(gpa, parser);
    try expect(parse_scopes.is_declared_in_current_scope(parser, "b"));
    try parse_scopes.exit_scope(gpa, parser);
}

//
// Returns the members add_remembered_members gives for `owner` of `kind`, joined with spaces,
// in `buffer`.
//
fn remembered_names(
    gpa: Allocator,
    parser: *Parser,
    kind: parse_scopes.MemberOwnerKind,
    owner: []const u8,
    buffer: []u8,
) ![]const u8 {
    var names: std.ArrayList(syntax_tree.StringReference) = .empty;
    defer names.deinit(gpa);
    const reference = try syntax_tree.add_string(gpa, parser.tree, owner);
    try parse_scopes.add_remembered_members(gpa, parser, kind, reference, &names);
    var writer: std.Io.Writer = .fixed(buffer);
    for (names.items, 0..) |name, index| {
        if (index > 0) {
            try writer.writeAll(" ");
        }
        try writer.writeAll(syntax_tree.string_bytes(parser.tree, name));
    }
    return writer.buffered();
}

//
// Remembers `members` for `owner` of `kind` in the current scope of `parser`.
//
fn remember(
    gpa: Allocator,
    parser: *Parser,
    kind: parse_scopes.MemberOwnerKind,
    owner: []const u8,
    members: []const []const u8,
) !void {
    var references: std.ArrayList(syntax_tree.StringReference) = .empty;
    defer references.deinit(gpa);
    for (members) |member| {
        try references.append(gpa, try syntax_tree.add_string(gpa, parser.tree, member));
    }
    const reference = try syntax_tree.add_string(gpa, parser.tree, owner);
    try parse_scopes.remember_members(gpa, parser, kind, reference, references.items);
}

test "remember_members keeps members apart by owner, kind and scope" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture);
    defer deinit_fixture(gpa, &fixture);
    const parser = &fixture.parser;
    var buffer: [128]u8 = undefined;

    try remember(gpa, parser, .enum_declaration, "E", &.{ "A", "B" });
    try remember(gpa, parser, .namespace_declaration, "E", &.{"x"});
    try remember(gpa, parser, .enum_declaration, "F", &.{"C"});
    try remember(gpa, parser, .enum_declaration, "E", &.{"D"});
    try expectEqualStrings("A B D", try remembered_names(
        gpa,
        parser,
        .enum_declaration,
        "E",
        &buffer,
    ));
    try expectEqualStrings("x", try remembered_names(
        gpa,
        parser,
        .namespace_declaration,
        "E",
        &buffer,
    ));
    try parse_scopes.enter_scope(gpa, parser, .function);
    try expectEqualStrings("", try remembered_names(gpa, parser, .enum_declaration, "E", &buffer));
    try remember(gpa, parser, .enum_declaration, "E", &.{"G"});
    try expectEqualStrings("G", try remembered_names(gpa, parser, .enum_declaration, "E", &buffer));
    try parse_scopes.exit_scope(gpa, parser);
    try expectEqual(5, parser.scope_state.remembered_members.items.len);
    try expectEqualStrings("A B D", try remembered_names(
        gpa,
        parser,
        .enum_declaration,
        "E",
        &buffer,
    ));
}

test "add_remembered_members still matches its owner when the tree's strings move" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture);
    defer deinit_fixture(gpa, &fixture);
    const parser = &fixture.parser;
    var buffer: [128]u8 = undefined;

    try remember(gpa, parser, .namespace_declaration, "N", &.{ "a", "b", "c", "d" });
    const owner = try syntax_tree.add_string(gpa, parser.tree, "N");
    // Fill the strings to their capacity, so each member the lookup adds moves them.
    const strings = &parser.tree.strings;
    try strings.appendNTimes(gpa, ' ', strings.capacity - strings.items.len);
    var names: std.ArrayList(syntax_tree.StringReference) = .empty;
    defer names.deinit(gpa);
    try parse_scopes.add_remembered_members(gpa, parser, .namespace_declaration, owner, &names);
    try expectEqual(4, names.items.len);
    try expectEqualStrings("a b c d", try remembered_names(
        gpa,
        parser,
        .namespace_declaration,
        "N",
        &buffer,
    ));
}

test "forget_members drops the members of deeper scopes and their bytes" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture);
    defer deinit_fixture(gpa, &fixture);
    const parser = &fixture.parser;
    const state = &parser.scope_state;

    try remember(gpa, parser, .enum_declaration, "E", &.{"A"});
    const bytes = state.remembered_bytes.items.len;
    try parse_scopes.enter_scope(gpa, parser, .function);
    try remember(gpa, parser, .enum_declaration, "F", &.{ "B", "C" });
    try expectEqual(3, state.remembered_members.items.len);
    parse_scopes.forget_members(state, 1);
    try expectEqual(3, state.remembered_members.items.len);
    parse_scopes.forget_members(state, 0);
    try expectEqual(1, state.remembered_members.items.len);
    try expectEqual(bytes, state.remembered_bytes.items.len);
    try parse_scopes.exit_scope(gpa, parser);
    parse_scopes.forget_members(state, 0);
    try expectEqual(1, state.remembered_members.items.len);
}

//
// Remembers and reads back members with `gpa`, for checkAllAllocationFailures.
//
fn remember_members_with_allocator(gpa: Allocator) !void {
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture);
    defer deinit_fixture(gpa, &fixture);
    const parser = &fixture.parser;
    var buffer: [128]u8 = undefined;

    try remember(gpa, parser, .enum_declaration, "E", &.{ "A", "B" });
    try parse_scopes.enter_scope(gpa, parser, .block);
    try remember(gpa, parser, .namespace_declaration, "N", &.{"x"});
    _ = try remembered_names(gpa, parser, .namespace_declaration, "N", &buffer);
    try parse_scopes.exit_scope(gpa, parser);
    _ = try remembered_names(gpa, parser, .enum_declaration, "E", &buffer);
}

test "remember_members frees everything when an allocation fails" {
    try std.testing.checkAllAllocationFailures(
        std.testing.allocator,
        remember_members_with_allocator,
        .{},
    );
}

test "add_export_name refuses a name exported twice" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture);
    defer deinit_fixture(gpa, &fixture);
    try parse_scopes.add_export_name(gpa, &fixture.parser, "default", at(1));
    try parse_scopes.add_export_name(gpa, &fixture.parser, "a\x00", at(2));
    try parse_scopes.add_export_name(gpa, &fixture.parser, "a", at(3));
    try expectError(
        error.InvalidSyntax,
        parse_scopes.add_export_name(gpa, &fixture.parser, "default", at(4)),
    );
    try expectEqualStrings("The module already exports this name.", fixture.diagnostic.message);
    try expectEqual(@as(u64, 4), fixture.diagnostic.location.column);
}

test "add_local_export notes only names the module has not declared yet" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture);
    defer deinit_fixture(gpa, &fixture);
    try parse_scopes.declare(gpa, &fixture.parser, "a", .var_binding, at(1));
    try parse_scopes.add_local_export(gpa, &fixture.parser, "a", at(2));
    try parse_scopes.add_local_export(gpa, &fixture.parser, "b", at(3));
    const pending = fixture.parser.scope_state.pending_exports.items;
    try expectEqual(@as(usize, 1), pending.len);
    try expectEqual(@as(u64, 3), pending[0].location.column);
}

test "check_module_end refuses an export of a name the module never declares" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture);
    defer deinit_fixture(gpa, &fixture);
    const parser = &fixture.parser;
    try parse_scopes.add_local_export(gpa, parser, "a", at(1));
    try parse_scopes.add_local_export(gpa, parser, "b", at(2));
    try parse_scopes.add_local_export(gpa, parser, "c", at(3));
    try parse_scopes.declare(gpa, parser, "a", .function_declaration, at(4));
    try parse_scopes.declare(gpa, parser, "c", .lexical, at(5));
    try expectError(error.InvalidSyntax, parse_scopes.check_module_end(parser));
    const message = "The module exports a name it never declares.";
    try expectEqualStrings(message, fixture.diagnostic.message);
    try expectEqual(@as(u64, 2), fixture.diagnostic.location.column);
    try parse_scopes.declare(gpa, parser, "b", .lexical, at(6));
    try parse_scopes.check_module_end(parser);
    try expectEqual(@as(usize, 0), parser.scope_state.pending_exports.items.len);
    try parse_scopes.check_module_end(parser);
}

//
// Declares and exports names in nested scopes, so checkAllAllocationFailures can fail each
// allocation of the scope state in turn.
//
fn declare_many(gpa: Allocator) !void {
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture);
    defer deinit_fixture(gpa, &fixture);
    const parser = &fixture.parser;
    try parse_scopes.declare(gpa, parser, "a", .import, at(1));
    try parse_scopes.enter_scope(gpa, parser, .function);
    try parse_scopes.declare(gpa, parser, "p", .parameter, at(2));
    try parse_scopes.enter_scope(gpa, parser, .block);
    try parse_scopes.declare(gpa, parser, "v", .var_binding, at(3));
    try parse_scopes.declare(gpa, parser, "l", .lexical, at(4));
    try parse_scopes.exit_scope(gpa, parser);
    try parse_scopes.exit_scope(gpa, parser);
    try parse_scopes.enter_scope(gpa, parser, .block);
    try parse_scopes.declare(gpa, parser, "w", .var_binding, at(5));
    try parse_scopes.exit_scope(gpa, parser);
    try parse_scopes.add_export_name(gpa, parser, "x", at(6));
    try parse_scopes.add_local_export(gpa, parser, "y", at(7));
    try expectError(error.InvalidSyntax, parse_scopes.check_module_end(parser));
}

test "the scope state frees everything when an allocation fails" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, declare_many, .{});
}
