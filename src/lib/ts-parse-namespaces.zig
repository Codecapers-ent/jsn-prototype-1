//
// Parses TypeScript's namespace declarations, `namespace N { ... }`, `namespace A.B { ... }` and
// the older `module N { ... }`, into the JavaScript TypeScript emits for them, which jsn compiles
// like any other:
//
//     var N = (function (N) {
//         function f() {}
//         N.f = f;
//         N.x = 1;
//         return N;
//     })({});
//
// The body runs in a function of its own whose parameter is the namespace's object. Each exported
// function, class, enum or namespace keeps its local name and becomes a property of the object
// too. An exported variable lives only as a property, so each reference to it in the body reads
// `N.x`, as TypeScript emits it. A declaration whose name the scope already declares adds to the
// object that name holds, `(function (N) { ... })(N || (N = {}))`, so a namespace merges with a
// class, a function, an enum or an earlier namespace of its name. A namespace that holds only
// types emits nothing. Each function is one rule of the TypeScript grammar in docs/language.md.
// It is part of the TypeScript parser that ts-parser.zig describes.
//

const std = @import("std");
const stack_guard = @import("stack-guard.zig");
const build_nodes = @import("ts-build-nodes.zig");
const diagnostic_module = @import("diagnostic.zig");
const parse_ambient = @import("ts-parse-ambient.zig");
const parse_enums = @import("ts-parse-enums.zig");
const parse_elision = @import("ts-parse-elision.zig");
const parse_import_aliases = @import("ts-parse-import-aliases.zig");
const parse_scopes = @import("ts-parse-scopes.zig");
const parse_statements = @import("ts-parse-statements.zig");
const parse_type_declarations = @import("ts-parse-type-declarations.zig");
const parse_types = @import("ts-parse-types.zig");
const parser_module = @import("ts-parser.zig");
const syntax_tree = @import("syntax-tree.zig");

const assert = std.debug.assert;
const is_contextual_word = parse_types.is_contextual_word;
const Allocator = std.mem.Allocator;
const NodeIndex = syntax_tree.NodeIndex;
const ParseError = parser_module.ParseError;
const Parser = parser_module.Parser;
const SourceLocation = diagnostic_module.SourceLocation;
const StringReference = syntax_tree.StringReference;

//
// The context of a namespace's body: no `await`, `yield`, `return` or `new.target`, as at the top
// of a function that is neither async nor a generator and is not one the source wrote.
//
const namespace_context: parser_module.Context = .{
    .in_function = false,
    .is_async = false,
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
// One name of a namespace's dotted name, `A` or `B` of `namespace A.B {}`.
//
pub const NamespaceName = struct {
    //
    // The name.
    //
    name: StringReference,

    //
    // Where it is.
    //
    location: SourceLocation,
};

//
// Returns whether the current token starts a namespace declaration: an unescaped `namespace` or
// `module` followed on its line by a name. Either word alone is an ordinary name, as in
// `namespace = 1`. It peeks, so the caller calls it only where the current token is a name, after
// which no regular expression can start.
//
pub fn is_namespace_declaration_start(gpa: Allocator, parser: *Parser) ParseError!bool {
    if (!is_contextual_word(&parser.current, "namespace") and
        !is_contextual_word(&parser.current, "module"))
    {
        return false;
    }
    const after = try parser_module.peek(gpa, parser);
    assert(parser.current.kind == .identifier);
    return after.kind == .identifier and !after.newline_before;
}

//
// Parses a namespace declaration from its `namespace` or `module` as a statement: the declaration
// or statement TypeScript emits for it, or an empty statement for a namespace that holds only
// types.
//
pub fn parse_namespace_statement(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    const location = parser.current.location;
    assert(location.line >= 1);

    const statement = try parse_namespace_declaration(gpa, parser, null);
    if (statement) |node| {
        return node;
    }
    return parser_module.add_node(gpa, parser, location, .empty_statement);
}

//
// Parses a namespace declaration from its `namespace` or `module`: the word, its dotted name and
// its body. `outer`, when it is not null, names the namespace whose body exports this one. It
// returns null for a namespace that holds only types, which emits nothing.
//
pub fn parse_namespace_declaration(
    gpa: Allocator,
    parser: *Parser,
    outer: ?StringReference,
) ParseError!?NodeIndex {
    try stack_guard.check(parser.current.location);
    assert(is_contextual_word(&parser.current, "namespace") or
        is_contextual_word(&parser.current, "module"));

    const location = parser.current.location;
    try parser_module.advance(gpa, parser);
    var names: std.ArrayList(NamespaceName) = .empty;
    defer names.deinit(gpa);
    while (true) {
        try parser_module.check_identifier(parser, true);
        const name_location = parser.current.location;
        const name = try parser_module.add_token_text(gpa, parser);
        try parser_module.advance(gpa, parser);
        try names.append(gpa, .{
            .name = name,
            .location = name_location,
        });
        if (!try parser_module.eat(gpa, parser, .period)) {
            break;
        }
    }
    return parse_namespace_body(gpa, parser, location, names.items, outer);
}

//
// Parses the body of the namespace `names[0]`, whose dotted name goes on with the rest of `names`,
// and returns what TypeScript emits for it, or null when it holds only types. For a dotted name
// the body of each namespace is the next one, which it exports.
//
pub fn parse_namespace_body(
    gpa: Allocator,
    parser: *Parser,
    location: SourceLocation,
    names: []const NamespaceName,
    outer: ?StringReference,
) ParseError!?NodeIndex {
    try stack_guard.check(parser.current.location);
    assert(names.len > 0);

    const name = names[0].name;
    const is_merge = parse_scopes.is_declared_in_current_scope(
        parser,
        syntax_tree.string_bytes(parser.tree, name),
    );
    const is_module_scope = parse_scopes.current_scope_kind(parser) == .module;
    var object_name: StringReference = name;
    const body = try __parse_namespace_body_statements(gpa, parser, names, !is_merge, &object_name);
    const statements = body orelse {
        // A namespace of types alone is no value, so an import alias of it stands for none.
        try parse_elision.note_type_name(gpa, parser, syntax_tree.string_bytes(parser.tree, name));
        return null;
    };
    if (!is_merge) {
        var binding_kind: parse_scopes.BindingKind = .lexical;
        if (is_module_scope) {
            binding_kind = .var_binding;
        }
        // The name is read from the tree again here, because the body added strings to the
        // tree, which can move them and leave a slice read before the body pointing at freed
        // memory.
        const name_bytes = syntax_tree.string_bytes(parser.tree, name);
        try parse_scopes.declare(gpa, parser, name_bytes, binding_kind, names[0].location);
    }
    var argument: NodeIndex = undefined;
    if (is_merge) {
        const fallback = try build_nodes.build_empty_object(gpa, parser, location);
        argument = try build_nodes.build_existing_or_assign(gpa, parser, location, name, fallback);
    } else if (outer) |outer_name| {
        argument = try parse_enums.build_namespace_property(
            gpa,
            parser,
            location,
            outer_name,
            name,
        );
    } else {
        argument = try build_nodes.build_empty_object(gpa, parser, location);
    }
    const call = try build_nodes.build_function_call(
        gpa,
        parser,
        location,
        object_name,
        statements,
        argument,
    );
    if (is_merge) {
        return try build_nodes.build_expression_statement(gpa, parser, location, call);
    }
    var kind: syntax_tree.VariableKind = .let;
    if (is_module_scope) {
        kind = .@"var";
    }
    return try build_nodes.build_variable_declaration(gpa, parser, location, kind, name, call);
}

//
// Parses the statements of the body of the namespace `names[0]` in a scope and context of their
// own, turns each reference to an exported variable, or to a member an earlier declaration of the
// namespace exported, into a property of the namespace's object and adds `return name;` when
// `returns_object` is set. It remembers the members this body exports for a later declaration.
// It returns the statements as a list in the tree, or null when the body holds only types, and
// sets `object_name` to the name the body reads the namespace's object by, the parameter of its
// function: the namespace's name, or a new one when the body declares that name itself, as
// __rename_namespace_object explains.
//
pub fn __parse_namespace_body_statements(
    gpa: Allocator,
    parser: *Parser,
    names: []const NamespaceName,
    returns_object: bool,
    object_name: *StringReference,
) ParseError!?syntax_tree.NodeList {
    assert(names.len > 0);

    const name = names[0].name;
    // The body's own references to the object get a string of their own, so a new name can
    // replace them later without touching the program's own references to the name.
    const name_bytes = try gpa.dupe(u8, syntax_tree.string_bytes(parser.tree, name));
    defer gpa.free(name_bytes);
    var object = try syntax_tree.add_string(gpa, parser.tree, name_bytes);
    const nodes_start = parser.tree.nodes.items.len;
    var merged: std.ArrayList(StringReference) = .empty;
    defer merged.deinit(gpa);
    try parse_scopes.add_remembered_members(gpa, parser, .namespace_declaration, name, &merged);
    const saved_context = parser.context;
    defer parser.context = saved_context;
    parser.context = namespace_context;
    parser.context.label_base = @intCast(parser.labels.items.len);
    try parse_scopes.enter_scope(gpa, parser, .function);
    try parse_scopes.watch_namespace_name(gpa, parser, name_bytes);
    const depth: u32 = @intCast(parser.scope_state.scopes.items.len);
    var exported: std.ArrayList(StringReference) = .empty;
    defer exported.deinit(gpa);
    var members: std.ArrayList(StringReference) = .empty;
    defer members.deinit(gpa);
    const references_start = build_nodes.begin_recording(parser);
    const start = parser_module.begin_list(parser);
    var count: u32 = 0;
    {
        defer build_nodes.end_recording(parser);
        if (names.len > 1) {
            const inner_location = names[1].location;
            const inner = try parse_namespace_body(gpa, parser, inner_location, names[1..], object);
            if (inner) |statement| {
                try parser_module.push_list_item(gpa, parser, statement);
                try members.append(gpa, names[1].name);
                count += 1;
            }
        } else {
            _ = try parser_module.expect(gpa, parser, .left_brace, "Expected `{` here.");
            while (parser.current.kind != .right_brace) {
                count += try parse_namespace_element(gpa, parser, object, &exported, &members);
            }
            try parser_module.advance(gpa, parser);
        }
        try build_nodes.rewrite_references(
            gpa,
            parser,
            references_start,
            depth - 1,
            merged.items,
            object,
        );
    }
    try build_nodes.rewrite_references(gpa, parser, references_start, depth, exported.items, object);
    if (parse_scopes.end_namespace_watch(gpa, parser)) {
        object = try __rename_namespace_object(gpa, parser, nodes_start, object, name_bytes);
    }
    object_name.* = object;
    try parse_scopes.exit_scope(gpa, parser);
    try members.appendSlice(gpa, exported.items);
    try parse_scopes.remember_members(gpa, parser, .namespace_declaration, name, members.items);
    if (count == 0) {
        parser.scratch.shrinkRetainingCapacity(start);
        return null;
    }
    if (returns_object) {
        const location = names[0].location;
        const returned = try build_nodes.build_identifier(gpa, parser, location, object);
        const statement = try parser_module.add_node(gpa, parser, location, .{
            .return_statement = returned,
        });
        try parser_module.push_list_item(gpa, parser, statement);
    }
    return try parser_module.finish_list(gpa, parser, start);
}

//
// Gives the namespace object's references in the body, the identifiers since `nodes_start` that
// hold the string `object`, a new name, and returns it: `base_1`, or `base_2` and on when the body
// uses that name already. TypeScript does this when a scope in the body declares the namespace's
// own name, `base`, as in `namespace A { class A {} }`, so the body's `A` is the class while the
// function's parameter, the object, is `A_1`.
//
pub fn __rename_namespace_object(
    gpa: Allocator,
    parser: *Parser,
    nodes_start: usize,
    object: StringReference,
    base: []const u8,
) ParseError!StringReference {
    assert(nodes_start <= parser.tree.nodes.items.len);
    assert(base.len > 0);

    var candidate: std.ArrayList(u8) = .empty;
    defer candidate.deinit(gpa);
    var suffix: u32 = 1;
    while (true) : (suffix += 1) {
        candidate.clearRetainingCapacity();
        try candidate.print(gpa, "{s}_{d}", .{ base, suffix });
        if (!__body_uses_name(parser, nodes_start, candidate.items)) {
            break;
        }
    }
    const renamed = try syntax_tree.add_string(gpa, parser.tree, candidate.items);
    for (parser.tree.nodes.items[nodes_start..]) |*node| {
        switch (node.data) {
            .identifier => |reference| {
                if (reference.start == object.start and reference.length == object.length) {
                    node.data = .{ .identifier = renamed };
                }
            },
            else => {},
        }
    }
    return renamed;
}

//
// Returns whether an identifier since `nodes_start` spells `name`.
//
pub fn __body_uses_name(parser: *const Parser, nodes_start: usize, name: []const u8) bool {
    for (parser.tree.nodes.items[nodes_start..]) |node| {
        switch (node.data) {
            .identifier => |reference| {
                if (std.mem.eql(u8, syntax_tree.string_bytes(parser.tree, reference), name)) {
                    return true;
                }
            },
            else => {},
        }
    }
    return false;
}

//
// Parses one element of the body of the namespace `namespace`, pushes the statements TypeScript
// emits for it onto the scratch stack and returns how many of them run code, 0 for one that is
// only types. An ambient declaration of a value emits nothing but returns 1, because TypeScript
// counts it as instantiating the namespace, which then still gets its object, and so does a
// function's overload signature. Each name an exported variable declares is added to
// `exported`, and the name of each other exported declaration that runs code to `members`.
//
pub fn parse_namespace_element(
    gpa: Allocator,
    parser: *Parser,
    namespace: StringReference,
    exported: *std.ArrayList(StringReference),
    members: *std.ArrayList(StringReference),
) ParseError!u32 {
    assert(namespace.length > 0);
    assert(parser.current.kind != .right_brace);

    const is_alias = parser_module.is_keyword(parser, .import) and
        try parse_import_aliases.is_import_alias_start(gpa, parser);
    if (is_alias) {
        const statement = try parse_import_aliases.parse_import_alias(gpa, parser);
        try parser_module.push_list_item(gpa, parser, statement);
        // TypeScript's getModuleInstanceState counts an alias that is not exported as no code.
        return 0;
    }
    if (!parser_module.is_keyword(parser, .@"export")) {
        const is_ambient = parser.current.kind == .identifier and
            try parse_ambient.is_ambient_declaration_start(gpa, parser);
        if (is_ambient) {
            return @intFromBool(try parse_ambient.parse_ambient_declaration(gpa, parser));
        }
        // TypeScript's getModuleInstanceState counts every function declaration as
        // instantiating the namespace, an overload signature with no body included.
        const is_function = parser_module.is_keyword(parser, .function) or
            try parse_statements.is_async_function_start(gpa, parser);
        const statement = try parse_statements.parse_statement_list_item(gpa, parser);
        try parser_module.push_list_item(gpa, parser, statement);
        if (is_function) {
            return 1;
        }
        return __runs_code(parser, statement);
    }
    try parser_module.advance(gpa, parser);
    if (try parse_enums.is_enum_declaration_start(gpa, parser)) {
        const statement = try parse_enums.parse_enum_declaration(gpa, parser, namespace);
        try parser_module.push_list_item(gpa, parser, statement);
        try __add_declared_name(gpa, parser, statement, members);
        return 1;
    }
    const is_variable = parser_module.is_keyword(parser, .@"var") or
        parser_module.is_keyword(parser, .let) or
        parser_module.is_keyword(parser, .@"const");
    if (is_variable) {
        return parse_namespace_exported_variables(gpa, parser, namespace, exported);
    }
    const is_exported_alias = parser_module.is_keyword(parser, .import) and
        try parse_import_aliases.is_import_alias_start(gpa, parser);
    if (is_exported_alias) {
        const saved_skip = parser.scope_state.skips_declarations_at;
        defer parser.scope_state.skips_declarations_at = saved_skip;
        parser.scope_state.skips_declarations_at = parser.scope_state.scopes.items.len;
        var alias_index: u32 = undefined;
        const declaration = try parse_import_aliases.parse_exportable_import_alias(
            gpa,
            parser,
            true,
            &alias_index,
        );
        try push_exported_declarators(gpa, parser, declaration, namespace, exported);
        // The alias's one declarator has a value, so its `N.a = A.B;` is the last item pushed.
        const statement = parser.scratch.items[parser.scratch.items.len - 1];
        parse_elision.set_alias_statement(parser, alias_index, statement);
        return 1;
    }
    if (parser.current.kind == .identifier and try is_namespace_declaration_start(gpa, parser)) {
        const statement = try parse_namespace_declaration(gpa, parser, namespace) orelse return 0;
        try parser_module.push_list_item(gpa, parser, statement);
        try __add_declared_name(gpa, parser, statement, members);
        return 1;
    }
    const is_ambient = parser.current.kind == .identifier and
        try parse_ambient.is_ambient_declaration_start(gpa, parser);
    if (is_ambient) {
        return @intFromBool(try parse_ambient.parse_ambient_declaration(gpa, parser));
    }
    const is_type = parser.current.kind == .identifier and
        try parse_type_declarations.is_type_declaration_start(gpa, parser);
    if (is_type) {
        _ = try parse_statements.parse_statement_list_item(gpa, parser);
        return 0;
    }
    const is_declaration = parser_module.is_keyword(parser, .function) or
        parser_module.is_keyword(parser, .class) or
        try parse_statements.is_async_function_start(gpa, parser) or
        try parse_statements.is_abstract_class_start(gpa, parser);
    if (!is_declaration) {
        return parser_module.fail(
            parser,
            parser.current.location,
            "Expected a declaration after `export`.",
        );
    }
    const statement = try parse_statements.parse_statement_list_item(gpa, parser);
    try parser_module.push_list_item(gpa, parser, statement);
    // An exported overload signature with no body counts too, as getModuleInstanceState says.
    const name = __declared_name(parser, statement) orelse return 1;
    try members.append(gpa, name);
    const location = syntax_tree.node_at(parser.tree, statement).location;
    const property = try __build_export_property(gpa, parser, location, namespace, name);
    try parser_module.push_list_item(gpa, parser, property);
    return 1;
}

//
// Parses an exported `var`, `let` or `const` declaration in the body of the namespace
// `namespace`, adds each name it declares to `exported` and pushes `namespace.name = value;` for
// each declarator with a value, which is all TypeScript emits for it. A pattern assigns each name
// it binds to the property of that name. It returns 1, as a namespace with a variable is one
// TypeScript emits, even when no declarator has a value.
//
pub fn parse_namespace_exported_variables(
    gpa: Allocator,
    parser: *Parser,
    namespace: StringReference,
    exported: *std.ArrayList(StringReference),
) ParseError!u32 {
    assert(parser.current.kind == .identifier);
    assert(namespace.length > 0);

    // The names are declared in no scope, as the compiler emits properties for them.
    const saved_skip = parser.scope_state.skips_declarations_at;
    parser.scope_state.skips_declarations_at = parser.scope_state.scopes.items.len;
    const declaration = parse_statements.parse_variable_declaration(gpa, parser, true, false) catch |err| {
        parser.scope_state.skips_declarations_at = saved_skip;
        return err;
    };
    parser.scope_state.skips_declarations_at = saved_skip;
    try parser_module.consume_semicolon(gpa, parser);
    try push_exported_declarators(gpa, parser, declaration, namespace, exported);
    return 1;
}

//
// Turns each declarator of the exported variable declaration `declaration` in the body of the
// namespace `namespace` into the property it sets, adds each name it declares to `exported` and
// pushes `namespace.name = value;` for each declarator with a value.
//
pub fn push_exported_declarators(
    gpa: Allocator,
    parser: *Parser,
    declaration: NodeIndex,
    namespace: StringReference,
    exported: *std.ArrayList(StringReference),
) ParseError!void {
    assert(declaration < parser.tree.nodes.items.len);
    assert(namespace.length > 0);

    const declarations = syntax_tree.node_at(parser.tree, declaration).data
        .variable_declaration.declarations;
    var count: u32 = 0;
    var index: u32 = 0;
    while (index < declarations.count) : (index += 1) {
        const declarator_index = parser.tree.extra.items[declarations.start + index];
        const declarator = syntax_tree.node_at(parser.tree, declarator_index).*;
        const target = declarator.data.variable_declarator.id;
        try to_namespace_target(gpa, parser, target, namespace, exported);
        const value = declarator.data.variable_declarator.init orelse continue;
        const location = declarator.location;
        const assignment = try build_nodes.build_assignment(gpa, parser, location, target, value);
        const statement = try build_nodes.build_expression_statement(
            gpa,
            parser,
            location,
            assignment,
        );
        try parser_module.push_list_item(gpa, parser, statement);
        count += 1;
    }
    assert(count <= declarations.count);
}

//
// Turns the binding target `node` of an exported variable into an assignment target that sets
// properties of the namespace's object: each name becomes `namespace.name`, and is added to
// `exported`.
//
pub fn to_namespace_target(
    gpa: Allocator,
    parser: *Parser,
    node: NodeIndex,
    namespace: StringReference,
    exported: *std.ArrayList(StringReference),
) ParseError!void {
    try stack_guard.check(parser.current.location);
    assert(node < parser.tree.nodes.items.len);
    assert(namespace.length > 0);

    const data = syntax_tree.node_at(parser.tree, node).data;
    switch (data) {
        .identifier => |name| {
            try exported.append(gpa, name);
            const location = syntax_tree.node_at(parser.tree, node).location;
            const object = try build_nodes.build_identifier(gpa, parser, location, namespace);
            const property = try build_nodes.build_identifier(gpa, parser, location, name);
            parser_module.node_pointer(parser, node).data = .{
                .member_expression = .{
                    .object = object,
                    .property = property,
                    .is_computed = false,
                    .is_optional = false,
                },
            };
        },
        .object_pattern, .array_pattern => |list| {
            var index: u32 = 0;
            while (index < list.count) : (index += 1) {
                const item = parser.tree.extra.items[list.start + index];
                try to_namespace_target(gpa, parser, item, namespace, exported);
            }
        },
        .property => |property| {
            parser_module.node_pointer(parser, node).data.property.is_shorthand = false;
            try to_namespace_target(gpa, parser, property.value, namespace, exported);
        },
        .assignment_pattern => |pattern| {
            try to_namespace_target(gpa, parser, pattern.left, namespace, exported);
        },
        .rest_element => |argument| {
            try to_namespace_target(gpa, parser, argument, namespace, exported);
        },
        else => {},
    }
}

//
// Returns 1 when the statement `node` runs code, and 0 for the empty statement an erased
// declaration leaves.
//
pub fn __runs_code(parser: *const Parser, node: NodeIndex) u32 {
    assert(node < parser.tree.nodes.items.len);

    if (syntax_tree.node_at(parser.tree, node).data == .empty_statement) {
        return 0;
    }
    return 1;
}

//
// Appends the name the statement `node` declares to `members`, when it declares one, for
// parse_namespace_element.
//
pub fn __add_declared_name(
    gpa: Allocator,
    parser: *const Parser,
    node: NodeIndex,
    members: *std.ArrayList(StringReference),
) ParseError!void {
    assert(node < parser.tree.nodes.items.len);
    const count_before = members.items.len;

    if (__declared_name(parser, node)) |name| {
        try members.append(gpa, name);
    }
    assert(members.items.len <= count_before + 1);
}

//
// Returns the name a function or class declaration `node` declares, or the first name of a
// variable declaration, as an enum or namespace emits one, or null for any other statement,
// such as the empty statement of an overload signature.
//
pub fn __declared_name(parser: *const Parser, node: NodeIndex) ?StringReference {
    assert(node < parser.tree.nodes.items.len);

    const id = switch (syntax_tree.node_at(parser.tree, node).data) {
        .function_declaration => |function| function.id,
        .class_declaration => |class| class.id,
        .variable_declaration => |declaration| __first_declared_id(parser, declaration),
        else => return null,
    };
    const id_node = id orelse return null;
    return syntax_tree.node_at(parser.tree, id_node).data.identifier;
}

//
// Returns the binding target of the first declarator of `declaration` when it is a name, or null.
//
pub fn __first_declared_id(
    parser: *const Parser,
    declaration: syntax_tree.VariableDeclaration,
) ?NodeIndex {
    assert(declaration.declarations.count > 0);

    const first = syntax_tree.node_list_items(parser.tree, declaration.declarations)[0];
    const id = syntax_tree.node_at(parser.tree, first).data.variable_declarator.id;
    if (syntax_tree.node_at(parser.tree, id).data != .identifier) {
        return null;
    }
    return id;
}

//
// Builds `namespace.name = name;`, which makes the function or class `name` a property of the
// namespace's object.
//
pub fn __build_export_property(
    gpa: Allocator,
    parser: *Parser,
    location: SourceLocation,
    namespace: StringReference,
    name: StringReference,
) ParseError!NodeIndex {
    assert(namespace.length > 0);
    assert(name.length > 0);

    const object = try build_nodes.build_identifier(gpa, parser, location, namespace);
    const target = try build_nodes.build_member(gpa, parser, location, object, name);
    const value = try build_nodes.build_identifier(gpa, parser, location, name);
    const assignment = try build_nodes.build_assignment(gpa, parser, location, target, value);
    return build_nodes.build_expression_statement(gpa, parser, location, assignment);
}

test {
    _ = @import("ts-parse-namespaces.test.zig");
}
