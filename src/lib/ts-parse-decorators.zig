//
// Reads decorators, `@name`, `@name.member(...)` and `@(expression)`, before a class declaration
// and its elements, and builds the JavaScript that decorates the class as TC39's decorators
// proposal says and TypeScript does. The class becomes a `let` that evaluates the decorators
// first, where the class stands, so a decorator can `yield` or `await` as its function can, and
// then the class, whose first static block decorates it through node:internal/typescript-
// decorators:
//
//     let __jsn_decorated_1 = H.prepare([sealed], [[logged], [double]]),
//         C = (class C {
//             static { H.decorate(this, __jsn_decorated_1, [["method", "add", false],
//                 ["field", "factor", false]]); }
//             #__jsn_decorated_1_start = H.startInstance(this, __jsn_decorated_1);
//             add() { ... }
//             factor = H.initialize(this, __jsn_decorated_1, 1, 3);
//             #__jsn_decorated_1_end = H.endInstance(this, __jsn_decorated_1);
//             static { H.finishClass(this, __jsn_decorated_1); }
//         }, __jsn_decorated_1.value);
//
// In a class with a superclass, `extends B` becomes `extends H.superclass(__jsn_decorated_1,
// H.checkSuperclass(B), [[logged], [double]])` and prepare gets an empty array, so B is evaluated
// and checked after the class's decorators and before its elements'.
//
// H is the module's import of the helpers, which parse_module_item adds at the end of a module
// with a decorated class. A decorated private method, getter or setter becomes a getter or setter
// that calls the function its decorators gave, which the record holds, since only the class's
// own code can reach a private element. A decorator on a constructor's parameter is TypeScript's
// experimental kind, and is erased. docs/typescript-decorators.md explains how it works. It is part
// of the TypeScript parser that ts-parser.zig describes.
//

const std = @import("std");
const build_nodes = @import("ts-build-nodes.zig");
const diagnostic_module = @import("diagnostic.zig");
const parse_classes = @import("ts-parse-classes.zig");
const parse_member_call = @import("ts-parse-member-call.zig");
const parse_operators = @import("ts-parse-operators.zig");
const parse_scopes = @import("ts-parse-scopes.zig");
const parse_statements = @import("ts-parse-statements.zig");
const parse_types = @import("ts-parse-types.zig");
const parser_module = @import("ts-parser.zig");
const syntax_tree = @import("syntax-tree.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const ClassState = parse_classes.ClassState;
const NodeIndex = syntax_tree.NodeIndex;
const NodeList = syntax_tree.NodeList;
const ParseError = parser_module.ParseError;
const Parser = parser_module.Parser;
const SourceLocation = diagnostic_module.SourceLocation;
const StringReference = syntax_tree.StringReference;

//
// The specifier of the built-in module that holds the functions a decorated class calls.
//
pub const helpers_specifier = "node:internal/typescript-decorators";

//
// The name the module imports the helpers as, `import * as __jsn_typescript_decorators`.
//
pub const helpers_name = "__jsn_typescript_decorators";

//
// What kind of element a decorator stands before, as the decorator's context names it.
//
pub const ElementKind = enum {
    method,
    getter,
    setter,
    field,
    accessor,

    //
    // Returns the name the context's `kind` gives this kind.
    //
    pub fn text(kind: ElementKind) []const u8 {
        return switch (kind) {
            .method => "method",
            .getter => "getter",
            .setter => "setter",
            .field => "field",
            .accessor => "accessor",
        };
    }
};

//
// A decorated element of the class being read, which build_decorated_class gives a record.
//
pub const DecoratedElement = struct {
    //
    // The ArrayExpression of the element's decorators, in source order.
    //
    decorators: NodeIndex,

    //
    // What kind of element it is.
    //
    kind: ElementKind,

    //
    // The element's name: an Identifier, a string Literal or a PrivateIdentifier.
    //
    key: NodeIndex,

    //
    // Whether the element is static.
    //
    is_static: bool,

    //
    // The PropertyDefinition whose value the decorators' initializers take, for a field or an
    // accessor, whose field holds its value.
    //
    field: ?NodeIndex = null,

    //
    // The MethodDefinition of a method, getter or setter, or the getter and the setter of an
    // accessor. A private one's become getters and setters that call the helpers.
    //
    methods: [2]?NodeIndex = .{ null, null },
};

//
// Returns whether the current token is `@`, which starts a decorator.
//
pub fn is_decorator_start(parser: *const Parser) bool {
    return parser.current.kind == .at;
}

//
// Parses one or more decorators, each starting with `@`, and returns an ArrayExpression node of
// their expressions, in source order, at the first `@`.
//
pub fn parse_decorators(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    assert(is_decorator_start(parser));

    const location = parser.current.location;
    const start = parser_module.begin_list(parser);
    while (is_decorator_start(parser)) {
        const decorator = try parse_decorator(gpa, parser);
        try parser_module.push_list_item(gpa, parser, decorator);
    }
    const decorators = try parser_module.finish_list(gpa, parser, start);
    assert(decorators.count > 0);
    return parser_module.add_node(gpa, parser, location, .{ .array_expression = decorators });
}

//
// Parses one decorator, the current token at `@`, and returns its expression: a parenthesized
// expression, `@(expression)`, or a name with members after it, which may be called, with type
// arguments that are erased, `@name.member<T>(arguments)`.
//
pub fn parse_decorator(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    assert(is_decorator_start(parser));

    try parser_module.advance(gpa, parser);
    if (try parser_module.eat(gpa, parser, .left_parenthesis)) {
        const expression = try parse_operators.parse_expression(gpa, parser, true);
        _ = try parser_module.expect(gpa, parser, .right_parenthesis, "Expected `)` here.");
        parser_module.node_pointer(parser, expression).is_parenthesized = true;
        return expression;
    }
    const location = parser.current.location;
    var expression = try parse_decorator_member_expression(gpa, parser);
    if (parser.current.kind == .less) {
        try parse_types.parse_type_arguments(gpa, parser);
    }
    if (parser.current.kind == .left_parenthesis) {
        const arguments = try parse_member_call.parse_arguments(gpa, parser, false);
        expression = try parser_module.add_node(gpa, parser, location, .{
            .call_expression = .{
                .callee = expression,
                .arguments = arguments,
                .is_optional = false,
            },
        });
    }
    assert(expression < parser.tree.nodes.items.len);
    return expression;
}

//
// Parses a decorator's name and the members after it, `name.member.#private`, into an Identifier
// or MemberExpression node.
//
pub fn parse_decorator_member_expression(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    const location = parser.current.location;
    var expression = try parser_module.parse_identifier_reference(gpa, parser);
    while (try parser_module.eat(gpa, parser, .period)) {
        var property: NodeIndex = undefined;
        if (parser.current.kind == .private_name) {
            const name_location = parser.current.location;
            const name = try parser_module.add_token_text(gpa, parser);
            try parser_module.advance(gpa, parser);
            property = try parser_module.add_node(gpa, parser, name_location, .{
                .private_identifier = name,
            });
        } else {
            property = try parser_module.parse_identifier_name(gpa, parser);
        }
        expression = try parser_module.add_node(gpa, parser, location, .{
            .member_expression = .{
                .object = expression,
                .property = property,
                .is_computed = false,
                .is_optional = false,
            },
        });
    }
    assert(expression < parser.tree.nodes.items.len);
    return expression;
}

//
// Parses a decorated class declaration in a statement list, the current token at its first `@`:
// the decorators, an optional `abstract`, which is erased, and the class, which parse_class
// builds with the decorators. Returns what parse_class returns.
//
pub fn parse_decorated_class(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    assert(is_decorator_start(parser));

    const decorators = try parse_decorators(gpa, parser);
    if (parser_module.is_keyword(parser, .@"export")) {
        const location = parser.current.location;
        if (parser.scope_state.scopes.items.len != 0 or parser.scope_state.is_exporting) {
            return parser_module.fail(
                parser,
                location,
                "An export declaration can only stand at the top level of the module.",
            );
        }
        try parser_module.advance(gpa, parser);
        const is_default = try parser_module.eat_keyword(gpa, parser, .default);
        if (is_decorator_start(parser)) {
            return parser_module.fail(
                parser,
                parser.current.location,
                "Decorators cannot stand both before and after `export`.",
            );
        }
        return parse_exported_decorated_class(gpa, parser, decorators, is_default, location);
    }
    if (try parse_statements.is_abstract_class_start(gpa, parser)) {
        try parser_module.advance(gpa, parser);
    }
    if (!parser_module.is_keyword(parser, .class)) {
        return parser_module.fail(
            parser,
            parser.current.location,
            "A decorator must stand before a class or a class element.",
        );
    }
    parser.class_decorators = decorators;
    return parse_classes.parse_class(gpa, parser, .declaration);
}

//
// Parses a decorated class expression, `@dec class {}`, with the current token at its first `@`,
// for parse_primary_or_arrow: the decorators and the class, which parse_class builds with them
// as build_decorated_class_expression explains.
//
pub fn parse_decorated_class_expression(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    assert(is_decorator_start(parser));

    const context_name = parser.class_context_name;
    parser.class_context_name = null;
    const decorators_start = parser.tree.nodes.items.len;
    const decorators = try parse_decorators(gpa, parser);
    try check_expression_decorators(parser, decorators_start);
    if (!parser_module.is_keyword(parser, .class)) {
        return parser_module.fail(
            parser,
            parser.current.location,
            "A decorator must stand before a class or a class element.",
        );
    }
    parser.class_decorators = decorators;
    parser.class_context_name = context_name;
    return parse_classes.parse_class(gpa, parser, .expression);
}

//
// Refuses a decorator of a class expression read since node `start` that holds `yield` or
// `await`: build_decorated_class_expression evaluates the decorators in an arrow function, where
// neither can stand. A function inside such a decorator that holds one is refused too, which only
// refuses more than it must.
//
pub fn check_expression_decorators(parser: *Parser, start: usize) ParseError!void {
    assert(start <= parser.tree.nodes.items.len);
    for (parser.tree.nodes.items[start..]) |node| {
        switch (node.data) {
            .yield_expression, .await_expression => {
                return parser_module.fail(
                    parser,
                    node.location,
                    "jsn reads `yield` and `await` in a class expression's decorators not yet. " ++
                        "Decorate a class declaration instead.",
                );
            },
            else => {},
        }
    }
}

//
// Builds what a decorated class expression becomes: the `let` build_decorated_class builds for a
// declaration, in an arrow function called where the class stands, which returns the decorated
// class, `(() => { let __jsn_decorated_1 = H.prepare(...), C = (class C {...},
// __jsn_decorated_1.value); return C; })()`. An arrow function keeps `this`, `arguments` and
// `super` of the code around it. The class keeps its own name, or takes the one a declarator
// gives it, `context_name`, as NamedEvaluation would name it; a class with neither is refused,
// since the `let` needs a name. A class that takes a declarator's name binds it in its body, as
// a class expression with that name would, so its body's references to the name read the
// decorated class.
//
pub fn build_decorated_class_expression(
    gpa: Allocator,
    parser: *Parser,
    class: syntax_tree.Class,
    class_state: *const ClassState,
    decorated_class: DecoratedClass,
    context_name: ?StringReference,
) ParseError!NodeIndex {
    const location = decorated_class.location;
    var named = class;
    if (named.id == null) {
        const name = context_name orelse return parser_module.fail(
            parser,
            location,
            "jsn reads decorators on a class expression only with a name yet: give the class a " ++
                "name, or make it a declaration's value.",
        );
        named.id = try build_nodes.build_identifier(gpa, parser, location, name);
    }
    const class_name = syntax_tree.node_at(parser.tree, named.id.?).data.identifier;
    const declaration = try build_decorated_class(gpa, parser, named, class_state, decorated_class);
    const returned = try build_nodes.build_identifier(gpa, parser, location, class_name);
    const return_statement = try parser_module.add_node(gpa, parser, location, .{
        .return_statement = returned,
    });
    const body = try parser_module.add_node(gpa, parser, location, .{
        .block_statement = try __build_list(gpa, parser, &.{ declaration, return_statement }),
    });
    const arrow = try parser_module.add_node(gpa, parser, location, .{
        .arrow_function_expression = .{
            .params = syntax_tree.empty_node_list,
            .body = body,
            .is_async = false,
            .is_expression = false,
        },
    });
    parser_module.node_pointer(parser, arrow).is_parenthesized = true;
    return parser_module.add_node(gpa, parser, location, .{
        .call_expression = .{
            .callee = arrow,
            .arguments = syntax_tree.empty_node_list,
            .is_optional = false,
        },
    });
}

//
// The export an exported decorated class owes, for parse_module_item to build as the item after
// the class.
//
pub const PendingExport = struct {
    //
    // The class's name, owned by the parser's allocator.
    //
    local: []u8,

    //
    // Whether the class is the module's default export, `export { C as default }`, rather than
    // `export { C }`.
    //
    is_default: bool,

    //
    // Where the class's `export` stands.
    //
    location: SourceLocation,
};

//
// Parses an exported decorated class after its `export`, and `default` when `is_default`, with
// the current token at what follows: an optional `abstract`, which is erased, and the class,
// which parse_class builds with `decorators`. The decorators stand before `export`, as in
// `@dec export class C {}`, or after it, as in `export @dec class C {}`, which mean the same.
// The class is built as a declaration, a `let` that also declares the class's state, and the
// export of its name is left in parser.pending_export, for parse_module_item to return as the
// next item, so the state is not exported with it. `location` is where `export` is. A default
// export needs a name for now: TypeScript names an anonymous one `default_1`, and jsn does not
// build that yet. Returns what parse_class returns.
//
pub fn parse_exported_decorated_class(
    gpa: Allocator,
    parser: *Parser,
    decorators: NodeIndex,
    is_default: bool,
    location: SourceLocation,
) ParseError!NodeIndex {
    assert(parser.pending_export == null);
    assert(parser.scope_state.scopes.items.len == 0);

    if (try parse_statements.is_abstract_class_start(gpa, parser)) {
        try parser_module.advance(gpa, parser);
    }
    if (!parser_module.is_keyword(parser, .class)) {
        return parser_module.fail(
            parser,
            parser.current.location,
            "A decorator must stand before a class or a class element.",
        );
    }
    const next = try parser_module.peek(gpa, parser);
    const is_named = next.kind == .identifier and next.keyword != .extends and
        next.keyword != .implements;
    if (!is_named) {
        return parser_module.fail(
            parser,
            parser.current.location,
            "jsn reads decorators on an exported default class only with a name yet. " ++
                "Give the class a name.",
        );
    }
    const local = try gpa.dupe(u8, next.text);
    errdefer gpa.free(local);
    try parse_scopes.add_export_name(gpa, parser, if (is_default) "default" else local, location);
    parser.class_decorators = decorators;
    const class = try parse_classes.parse_class(gpa, parser, .declaration);
    parser.pending_export = .{ .local = local, .is_default = is_default, .location = location };
    return class;
}

//
// Builds the export that an exported decorated class left in parser.pending_export,
// `export { C }` or `export { C as default }`, as an ExportNamedDeclaration node.
//
pub fn build_pending_export(
    gpa: Allocator,
    parser: *Parser,
    pending: PendingExport,
) ParseError!NodeIndex {
    assert(pending.local.len > 0);

    const location = pending.location;
    const local_name = try syntax_tree.add_string(gpa, parser.tree, pending.local);
    const local = try build_nodes.build_identifier(gpa, parser, location, local_name);
    var exported = local;
    if (pending.is_default) {
        const default_name = try syntax_tree.add_string(gpa, parser.tree, "default");
        exported = try build_nodes.build_identifier(gpa, parser, location, default_name);
    }
    const specifier = try parser_module.add_node(gpa, parser, location, .{
        .export_specifier = .{ .local = local, .exported = exported },
    });
    return parser_module.add_node(gpa, parser, location, .{
        .export_named_declaration = .{
            .declaration = null,
            .specifiers = try __build_list(gpa, parser, &.{specifier}),
            .source = null,
            .attributes = syntax_tree.empty_node_list,
        },
    });
}

//
// Parses the decorators before a parameter, which TypeScript reads only with its experimental
// decorators, and erases them.
//
pub fn parse_parameter_decorators(gpa: Allocator, parser: *Parser) ParseError!void {
    assert(is_decorator_start(parser));

    _ = try parse_decorators(gpa, parser);
    assert(!is_decorator_start(parser));
}

//
// Notes the element parse_class_element just read, `element`, whose nodes start at
// `nodes_start`, with its `decorators`, in `class_state`, for build_decorated_class. Refuses
// decorators on what no decorator can stand before, an element TypeScript erases, a static
// block or the constructor, and on an element jsn cannot decorate yet: one whose name is computed
// or a number, and a private method, getter or setter that uses `super`.
//
pub fn note_element(
    gpa: Allocator,
    parser: *Parser,
    class_state: *ClassState,
    decorators: NodeIndex,
    element: ?NodeIndex,
    nodes_start: usize,
) ParseError!void {
    assert(nodes_start <= parser.tree.nodes.items.len);

    const location = syntax_tree.node_at(parser.tree, decorators).location;
    const index = element orelse {
        return parser_module.fail(
            parser,
            location,
            "A decorator must stand before a class element that has a body or a value.",
        );
    };
    var decorated: DecoratedElement = .{
        .decorators = decorators,
        .kind = .field,
        .key = undefined,
        .is_static = false,
    };
    switch (syntax_tree.node_at(parser.tree, index).data) {
        .method_definition => |method| {
            decorated.key = method.key;
            decorated.is_static = method.is_static;
            decorated.methods[0] = index;
            if (method.is_computed) {
                return __note_element_computed(parser, location);
            }
            decorated.kind = switch (method.kind) {
                .method => .method,
                .get => .getter,
                .set => .setter,
                .constructor => {
                    return parser_module.fail(
                        parser,
                        location,
                        "A decorator cannot stand before a constructor.",
                    );
                },
            };
        },
        .property_definition => |property| {
            decorated.key = property.key;
            decorated.is_static = property.is_static;
            decorated.field = index;
            if (property.is_computed) {
                return __note_element_computed(parser, location);
            }
        },
        else => {
            return parser_module.fail(
                parser,
                location,
                "A decorator cannot stand before a static block.",
            );
        },
    }
    if (class_state.accessor_storage) |storage| {
        const storage_definition = syntax_tree.node_at(parser.tree, storage).data;
        decorated.kind = .accessor;
        decorated.field = storage;
        decorated.methods = .{ class_state.accessor_getter, index };
        decorated.key = syntax_tree.node_at(parser.tree, index).data.method_definition.key;
        assert(storage_definition == .property_definition);
    }
    try __note_element_check(parser, decorated, location, nodes_start);
    try class_state.decorated.append(gpa, decorated);
}

//
// Refuses decorators at `location` on an element whose name is computed.
//
pub fn __note_element_computed(parser: *Parser, location: SourceLocation) ParseError {
    assert(location.line >= 1);
    assert(parser.tree.nodes.items.len > 0);

    return parser_module.fail(
        parser,
        location,
        "jsn reads a decorator on an element with a computed name not yet.",
    );
}

//
// Refuses decorators at `location` on `decorated` when its name is a number, or when it is a
// private method, getter or setter whose nodes, from `nodes_start` on, use `super`, which its
// function cannot once it moves out of the class.
//
pub fn __note_element_check(
    parser: *Parser,
    decorated: DecoratedElement,
    location: SourceLocation,
    nodes_start: usize,
) ParseError!void {
    assert(nodes_start <= parser.tree.nodes.items.len);

    const key = syntax_tree.node_at(parser.tree, decorated.key).data;
    switch (key) {
        .identifier, .string_literal => return,
        .private_identifier => {},
        else => {
            return parser_module.fail(
                parser,
                location,
                "jsn reads a decorator on an element named by a number not yet.",
            );
        },
    }
    if (decorated.kind == .field or decorated.kind == .accessor) {
        return;
    }
    for (parser.tree.nodes.items[nodes_start..]) |node| {
        if (node.data == .super) {
            return parser_module.fail(
                parser,
                location,
                "jsn reads `super` in a decorated private method not yet.",
            );
        }
    }
    assert(key == .private_identifier);
}

//
// Where a decorated class stands, for build_decorated_class.
//
pub const DecoratedClass = struct {
    //
    // The ArrayExpression of the class's decorators, or null for a class with none.
    //
    class_decorators: ?NodeIndex,

    //
    // Where the class starts.
    //
    location: SourceLocation,

    //
    // Where the records of the references parse_class read in the class start, as
    // build_nodes.begin_recording returned it.
    //
    references_start: u32,

    //
    // The depth of the scope that declares the class's name.
    //
    depth: u32,
};

//
// Builds what a decorated class declaration becomes, from `class` and `class_state` once
// parse_class has read the body, with what `decorated_class` says: a `let` of the class's state
// and of the class's name, as this file's header shows. Each reference to the class's name in
// the class becomes `__jsn_decorated_N.value`, the decorated class, as TypeScript emits it. Notes
// that the module needs the helpers.
//
pub fn build_decorated_class(
    gpa: Allocator,
    parser: *Parser,
    class: syntax_tree.Class,
    class_state: *const ClassState,
    decorated_class: DecoratedClass,
) ParseError!NodeIndex {
    assert(class.id != null);
    assert(decorated_class.class_decorators != null or class_state.decorated.items.len > 0);

    const class_decorators = decorated_class.class_decorators;
    const location = decorated_class.location;
    if (parser.decorators_location == null) {
        parser.decorators_location = location;
    }
    parser.decorated_class_count += 1;
    var buffer: [32]u8 = undefined;
    const state_bytes = std.fmt.bufPrint(
        &buffer,
        "__jsn_decorated_{d}",
        .{parser.decorated_class_count},
    ) catch unreachable;
    const state_name = try syntax_tree.add_string(gpa, parser.tree, state_bytes);
    const builder: Builder = .{
        .gpa = gpa,
        .parser = parser,
        .location = location,
        .state_name = state_name,
    };
    const class_name = syntax_tree.node_at(parser.tree, class.id.?).data.identifier;
    try __build_class_references(builder, decorated_class, class_name);

    var records: std.ArrayList(NodeIndex) = .empty;
    defer records.deinit(gpa);
    var element_decorators: std.ArrayList(NodeIndex) = .empty;
    defer element_decorators.deinit(gpa);
    var has_instance_element = false;
    for (class_state.decorated.items, 0..) |decorated, index| {
        try records.append(gpa, try __build_record(builder, decorated, index));
        try element_decorators.append(gpa, decorated.decorators);
        if (!decorated.is_static) {
            has_instance_element = true;
        }
    }
    const body = try __build_body(builder, class.body, records.items, has_instance_element);

    const element_lists = try builder.array(element_decorators.items);
    var class_expression = class;
    class_expression.body = body;
    var prepared_elements = element_lists;
    if (class.super_class) |super_class| {
        if (element_decorators.items.len > 0) {
            // TypeScript evaluates the superclass, and refuses one that is no constructor,
            // between the class's decorators and the elements'.
            class_expression.super_class = try builder.call("superclass", &.{
                try builder.state(),
                try builder.call("checkSuperclass", &.{super_class}),
                element_lists,
            });
            prepared_elements = try builder.array(&.{});
        }
    }
    const class_node = try parser_module.add_node(gpa, parser, location, .{
        .class_expression = class_expression,
    });
    const value = try build_nodes.build_member(
        gpa,
        parser,
        location,
        try builder.state(),
        try syntax_tree.add_string(gpa, parser.tree, "value"),
    );
    const sequence = try parser_module.add_node(gpa, parser, location, .{
        .sequence_expression = try __build_list(gpa, parser, &.{ class_node, value }),
    });
    parser_module.node_pointer(parser, sequence).is_parenthesized = true;

    const empty = try builder.array(&.{});
    const prepare = try builder.call("prepare", &.{
        class_decorators orelse empty,
        prepared_elements,
    });
    const state_declarator = try parser_module.add_node(gpa, parser, location, .{
        .variable_declarator = .{ .id = try builder.state(), .init = prepare },
    });
    const name = try build_nodes.build_identifier(gpa, parser, location, class_name);
    const class_declarator = try parser_module.add_node(gpa, parser, location, .{
        .variable_declarator = .{ .id = name, .init = sequence },
    });
    return parser_module.add_node(gpa, parser, location, .{
        .variable_declaration = .{
            .kind = .let,
            .declarations = try __build_list(gpa, parser, &.{ state_declarator, class_declarator }),
        },
    });
}

//
// Turns each reference to the class's name, `class_name`, that parse_class recorded since
// `decorated_class.references_start` and no scope deeper than the class's declared, into
// `__jsn_decorated_N.value`, which holds the decorated class once the class's first static block
// has run. The records it turns are dropped, and the others are kept for an outer rule that
// records too, or dropped when none does.
//
pub fn __build_class_references(
    builder: Builder,
    decorated_class: DecoratedClass,
    class_name: StringReference,
) ParseError!void {
    assert(decorated_class.references_start <= builder.parser.references.items.len);

    const parser = builder.parser;
    const name_bytes = try builder.gpa.dupe(u8, syntax_tree.string_bytes(parser.tree, class_name));
    defer builder.gpa.free(name_bytes);
    var kept = decorated_class.references_start;
    var index = decorated_class.references_start;
    while (index < parser.references.items.len) : (index += 1) {
        const reference = parser.references.items[index];
        const data = syntax_tree.node_at(parser.tree, reference.node).data;
        const is_match = switch (data) {
            .identifier => |name| reference.declared_depth <= decorated_class.depth and
                std.mem.eql(u8, syntax_tree.string_bytes(parser.tree, name), name_bytes),
            else => false,
        };
        if (!is_match) {
            parser.references.items[kept] = reference;
            kept += 1;
            continue;
        }
        const value = try syntax_tree.add_string(builder.gpa, parser.tree, "value");
        const member = try build_nodes.build_member(
            builder.gpa,
            parser,
            builder.location,
            try builder.state(),
            value,
        );
        const member_data = syntax_tree.node_at(parser.tree, member).data;
        parser_module.node_pointer(parser, reference.node).data = member_data;
    }
    if (parser.records_references == 0) {
        kept = decorated_class.references_start;
    }
    parser.references.shrinkRetainingCapacity(kept);
    assert(parser.references.items.len >= kept);
}

//
// Builds the elements of the decorated class's body: the static block that decorates the class,
// the private field that starts each instance when the class has a decorated instance element
// (`has_instance_element`), the elements of `body`, the private field that ends each instance,
// and the static block that finishes the class. `records` are the decorated elements' records.
//
pub fn __build_body(
    builder: Builder,
    body: NodeList,
    records: []const NodeIndex,
    has_instance_element: bool,
) ParseError!NodeList {
    assert(body.start + body.count <= builder.parser.tree.extra.items.len);

    const gpa = builder.gpa;
    const parser = builder.parser;
    const this = try builder.this_expression();
    const decorate = try builder.call("decorate", &.{
        this,
        try builder.state(),
        try builder.array(records),
    });
    const start = parser_module.begin_list(parser);
    try parser_module.push_list_item(gpa, parser, try builder.static_block(decorate));
    if (has_instance_element) {
        const field = try builder.hook_field("_start", "startInstance");
        try parser_module.push_list_item(gpa, parser, field);
    }
    for (0..body.count) |index| {
        const element = parser.tree.extra.items[body.start + index];
        try parser_module.push_list_item(gpa, parser, element);
    }
    if (has_instance_element) {
        const field = try builder.hook_field("_end", "endInstance");
        try parser_module.push_list_item(gpa, parser, field);
    }
    const finish = try builder.call("finishClass", &.{
        try builder.this_expression(),
        try builder.state(),
    });
    try parser_module.push_list_item(gpa, parser, try builder.static_block(finish));
    const list = try parser_module.finish_list(gpa, parser, start);
    assert(list.count >= body.count + 2);
    return list;
}

//
// Builds the record of `decorated`, the element at `index` among the class's decorated
// elements, `[kind, name, is_static]`, which a private element follows with functions that
// reach it, `has`, `get` and `set`, then the functions its methods had. A field's or an
// accessor's value is wrapped in a call to `initialize`, and a private method's, getter's or
// setter's becomes a call of the function its decorators gave.
//
pub fn __build_record(
    builder: Builder,
    decorated: DecoratedElement,
    index: usize,
) ParseError!NodeIndex {
    assert(decorated.decorators < builder.parser.tree.nodes.items.len);

    const parser = builder.parser;
    if (decorated.field) |field| {
        try __build_record_initialize(builder, field, index);
    }
    const key = syntax_tree.node_at(parser.tree, decorated.key).data;
    const start = parser_module.begin_list(parser);
    const kind = try builder.string(decorated.kind.text());
    try parser_module.push_list_item(builder.gpa, parser, kind);
    switch (key) {
        .identifier, .string_literal => |name| {
            const name_bytes = syntax_tree.string_bytes(parser.tree, name);
            const copy = try builder.gpa.dupe(u8, name_bytes);
            defer builder.gpa.free(copy);
            try parser_module.push_list_item(builder.gpa, parser, try builder.string(copy));
        },
        .private_identifier => |name| {
            const name_bytes = syntax_tree.string_bytes(parser.tree, name);
            const copy = try std.mem.concat(builder.gpa, u8, &.{ "#", name_bytes });
            defer builder.gpa.free(copy);
            try parser_module.push_list_item(builder.gpa, parser, try builder.string(copy));
        },
        else => unreachable,
    }
    const is_static = try parser_module.add_node(builder.gpa, parser, builder.location, .{
        .boolean_literal = decorated.is_static,
    });
    try parser_module.push_list_item(builder.gpa, parser, is_static);
    if (key == .private_identifier) {
        try __build_record_private(builder, decorated, key.private_identifier, index);
    }
    const items = try parser_module.finish_list(builder.gpa, parser, start);
    assert(items.count == 3 or items.count >= 6);
    return parser_module.add_node(builder.gpa, parser, builder.location, .{
        .array_expression = items,
    });
}

//
// Wraps the value of `field`, the PropertyDefinition of the decorated field or accessor at
// `index`, in a call that runs its decorators' initializers on it, `initialize(this, state,
// index, value)`, where a field with no value has `void 0`.
//
pub fn __build_record_initialize(builder: Builder, field: NodeIndex, index: usize) ParseError!void {
    assert(field < builder.parser.tree.nodes.items.len);

    const parser = builder.parser;
    const definition = syntax_tree.node_at(parser.tree, field).data.property_definition;
    const value = definition.value orelse try builder.undefined_value();
    const call = try builder.call("initialize", &.{
        try builder.this_expression(),
        try builder.state(),
        try builder.number(index),
        value,
    });
    parser_module.node_pointer(parser, field).data.property_definition.value = call;
    assert(syntax_tree.node_at(parser.tree, field).data == .property_definition);
}

//
// Pushes, onto the record being built, the functions that reach the private element `decorated`,
// named `name`, at `index`: `has`, `(o) => #name in o`, `get`, `(o) => o.#name`, and `set`,
// `(o, value) => o.#name = value`, null where the element's kind has none, then the functions of
// its methods, which move into the record while the methods become a getter or setter that calls
// the function its decorators gave.
//
pub fn __build_record_private(
    builder: Builder,
    decorated: DecoratedElement,
    name: StringReference,
    index: usize,
) ParseError!void {
    assert(name.length > 0);

    const gpa = builder.gpa;
    const parser = builder.parser;
    const has_body = try parser_module.add_node(gpa, parser, builder.location, .{
        .binary_expression = .{
            .operator = .in,
            .left = try builder.private_name(name),
            .right = try builder.name("o"),
        },
    });
    try parser_module.push_list_item(gpa, parser, try builder.arrow(&.{"o"}, has_body));
    if (decorated.kind == .setter) {
        try parser_module.push_list_item(gpa, parser, try builder.null_value());
    } else {
        const get_body = try builder.private_member(try builder.name("o"), name);
        try parser_module.push_list_item(gpa, parser, try builder.arrow(&.{"o"}, get_body));
    }
    if (decorated.kind == .method or decorated.kind == .getter) {
        try parser_module.push_list_item(gpa, parser, try builder.null_value());
    } else {
        const target = try builder.private_member(try builder.name("o"), name);
        const set_body = try build_nodes.build_assignment(
            gpa,
            parser,
            builder.location,
            target,
            try builder.name("value"),
        );
        const set = try builder.arrow(&.{ "o", "value" }, set_body);
        try parser_module.push_list_item(gpa, parser, set);
    }
    if (decorated.kind == .field) {
        return;
    }
    for (decorated.methods) |method| {
        const definition = method orelse continue;
        const moved = try __build_record_private_method(builder, decorated.kind, definition, index);
        try parser_module.push_list_item(gpa, parser, moved);
    }
}

//
// Moves the function of `method`, the MethodDefinition of a decorated private method, getter or
// setter, or of an accessor of `kind`, out of it and returns that function, which goes in the
// record at `index`. The method becomes a getter that returns the function the decorators gave,
// `get #name() { return privateMethod(state, index); }`, or a getter or setter that calls it,
// `get #name() { return privateGet(state, index, this); }` and `set #name(value) {
// privateSet(state, index, this, value); }`.
//
pub fn __build_record_private_method(
    builder: Builder,
    kind: ElementKind,
    method: NodeIndex,
    index: usize,
) ParseError!NodeIndex {
    assert(kind != .field);

    const gpa = builder.gpa;
    const parser = builder.parser;
    const definition = syntax_tree.node_at(parser.tree, method).data.method_definition;
    const moved = definition.value;
    var statement: NodeIndex = undefined;
    var parameters = syntax_tree.empty_node_list;
    var method_kind = definition.kind;
    if (kind == .method) {
        const call = try builder.call("privateMethod", &.{
            try builder.state(),
            try builder.number(index),
        });
        statement = try parser_module.add_node(gpa, parser, builder.location, .{
            .return_statement = call,
        });
        method_kind = .get;
    } else if (definition.kind == .get) {
        const call = try builder.call("privateGet", &.{
            try builder.state(),
            try builder.number(index),
            try builder.this_expression(),
        });
        statement = try parser_module.add_node(gpa, parser, builder.location, .{
            .return_statement = call,
        });
    } else {
        const call = try builder.call("privateSet", &.{
            try builder.state(),
            try builder.number(index),
            try builder.this_expression(),
            try builder.name("value"),
        });
        statement = try build_nodes.build_expression_statement(gpa, parser, builder.location, call);
        parameters = try __build_list(gpa, parser, &.{try builder.name("value")});
    }
    const body = try parser_module.add_node(gpa, parser, builder.location, .{
        .block_statement = try __build_list(gpa, parser, &.{statement}),
    });
    const function = try parser_module.add_node(gpa, parser, builder.location, .{
        .function_expression = .{
            .id = null,
            .params = parameters,
            .body = body,
            .is_async = false,
            .is_generator = false,
        },
    });
    const pointer = parser_module.node_pointer(parser, method);
    pointer.data.method_definition.value = function;
    pointer.data.method_definition.kind = method_kind;
    assert(syntax_tree.node_at(parser.tree, moved).data == .function_expression);
    return moved;
}

//
// Builds the `import * as __jsn_typescript_decorators from "node:internal/typescript-decorators"`
// that parse_module_item adds at the end of a module with a decorated class, and asks the
// compiler to load the module, as a static import does.
//
pub fn build_helpers_import(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    assert(parser.decorators_location != null);

    const location = parser.decorators_location.?;
    const listener = parser.module_request_listener;
    try listener.on_module_request(listener.context, gpa, helpers_specifier, &.{}, location);
    const name = try syntax_tree.add_string(gpa, parser.tree, helpers_name);
    const local = try build_nodes.build_identifier(gpa, parser, location, name);
    const specifier = try parser_module.add_node(gpa, parser, location, .{
        .import_namespace_specifier = local,
    });
    const source_text = try syntax_tree.add_string(gpa, parser.tree, helpers_specifier);
    const source = try build_nodes.build_string_literal(gpa, parser, location, source_text);
    const import = try parser_module.add_node(gpa, parser, location, .{
        .import_declaration = .{
            .specifiers = try __build_list(gpa, parser, &.{specifier}),
            .source = source,
            .attributes = syntax_tree.empty_node_list,
        },
    });
    assert(syntax_tree.node_at(parser.tree, import).data == .import_declaration);
    return import;
}

//
// Puts `items` in a list in the tree and returns it.
//
pub fn __build_list(gpa: Allocator, parser: *Parser, items: []const NodeIndex) ParseError!NodeList {
    assert(items.len < 1 << 16);

    const start = parser_module.begin_list(parser);
    for (items) |item| {
        try parser_module.push_list_item(gpa, parser, item);
    }
    const list = try parser_module.finish_list(gpa, parser, start);
    assert(list.count == items.len);
    return list;
}

//
// Builds the nodes of one decorated class, all at `location`, the class's: references to its
// state, `state_name`, and to the helpers, and the calls, lists and elements that use them.
//
pub const Builder = struct {
    gpa: Allocator,
    parser: *Parser,
    location: SourceLocation,
    state_name: StringReference,

    //
    // Builds an Identifier that names the class's state, `__jsn_decorated_N`.
    //
    pub fn state(builder: Builder) ParseError!NodeIndex {
        assert(builder.state_name.length > 0);
        return build_nodes.build_identifier(
            builder.gpa,
            builder.parser,
            builder.location,
            builder.state_name,
        );
    }

    //
    // Builds an Identifier named `bytes`, which are not bytes of the tree's strings.
    //
    pub fn name(builder: Builder, bytes: []const u8) ParseError!NodeIndex {
        assert(bytes.len > 0);
        const reference = try syntax_tree.add_string(builder.gpa, builder.parser.tree, bytes);
        const location = builder.location;
        return build_nodes.build_identifier(builder.gpa, builder.parser, location, reference);
    }

    //
    // Builds a PrivateIdentifier named `reference`, which is in the tree's strings.
    //
    pub fn private_name(builder: Builder, reference: StringReference) ParseError!NodeIndex {
        assert(reference.length > 0);
        return parser_module.add_node(builder.gpa, builder.parser, builder.location, .{
            .private_identifier = reference,
        });
    }

    //
    // Builds `object.#name`.
    //
    pub fn private_member(
        builder: Builder,
        object: NodeIndex,
        reference: StringReference,
    ) ParseError!NodeIndex {
        assert(object < builder.parser.tree.nodes.items.len);
        return parser_module.add_node(builder.gpa, builder.parser, builder.location, .{
            .member_expression = .{
                .object = object,
                .property = try builder.private_name(reference),
                .is_computed = false,
                .is_optional = false,
            },
        });
    }

    //
    // Builds `this`.
    //
    pub fn this_expression(builder: Builder) ParseError!NodeIndex {
        assert(builder.location.line >= 1);
        const location = builder.location;
        return parser_module.add_node(builder.gpa, builder.parser, location, .this_expression);
    }

    //
    // Builds `null`.
    //
    pub fn null_value(builder: Builder) ParseError!NodeIndex {
        assert(builder.location.line >= 1);
        return parser_module.add_node(builder.gpa, builder.parser, builder.location, .null_literal);
    }

    //
    // Builds `void 0`, which is undefined whatever a scope calls `undefined`.
    //
    pub fn undefined_value(builder: Builder) ParseError!NodeIndex {
        const zero = try builder.number(0);
        return parser_module.add_node(builder.gpa, builder.parser, builder.location, .{
            .unary_expression = .{ .operator = .void, .argument = zero },
        });
    }

    //
    // Builds a numeric literal of `value`.
    //
    pub fn number(builder: Builder, value: usize) ParseError!NodeIndex {
        var buffer: [24]u8 = undefined;
        const digits = std.fmt.bufPrint(&buffer, "{d}", .{value}) catch unreachable;
        assert(digits.len > 0);
        const location = builder.location;
        return build_nodes.build_numeric_literal(builder.gpa, builder.parser, location, digits);
    }

    //
    // Builds a string literal of `bytes`, which are not bytes of the tree's strings.
    //
    pub fn string(builder: Builder, bytes: []const u8) ParseError!NodeIndex {
        const reference = try syntax_tree.add_string(builder.gpa, builder.parser.tree, bytes);
        assert(reference.length == bytes.len);
        return build_nodes.build_string_literal(
            builder.gpa,
            builder.parser,
            builder.location,
            reference,
        );
    }

    //
    // Builds an array literal of `items`.
    //
    pub fn array(builder: Builder, items: []const NodeIndex) ParseError!NodeIndex {
        const list = try __build_list(builder.gpa, builder.parser, items);
        assert(list.count == items.len);
        return parser_module.add_node(builder.gpa, builder.parser, builder.location, .{
            .array_expression = list,
        });
    }

    //
    // Builds `__jsn_typescript_decorators.function_name(arguments)`, a call of a helper.
    //
    pub fn call(
        builder: Builder,
        function_name: []const u8,
        arguments: []const NodeIndex,
    ) ParseError!NodeIndex {
        assert(function_name.len > 0);
        const gpa = builder.gpa;
        const parser = builder.parser;
        const callee = try build_nodes.build_member(
            gpa,
            parser,
            builder.location,
            try builder.name(helpers_name),
            try syntax_tree.add_string(gpa, parser.tree, function_name),
        );
        return parser_module.add_node(gpa, parser, builder.location, .{
            .call_expression = .{
                .callee = callee,
                .arguments = try __build_list(gpa, parser, arguments),
                .is_optional = false,
            },
        });
    }

    //
    // Builds `(parameters) => body`, an arrow function whose body is an expression.
    //
    pub fn arrow(
        builder: Builder,
        parameters: []const []const u8,
        body: NodeIndex,
    ) ParseError!NodeIndex {
        assert(parameters.len <= 2);
        var names: [2]NodeIndex = undefined;
        for (parameters, 0..) |parameter, index| {
            names[index] = try builder.name(parameter);
        }
        return parser_module.add_node(builder.gpa, builder.parser, builder.location, .{
            .arrow_function_expression = .{
                .params = try __build_list(builder.gpa, builder.parser, names[0..parameters.len]),
                .body = body,
                .is_async = false,
                .is_expression = true,
            },
        });
    }

    //
    // Builds `static { expression; }`.
    //
    pub fn static_block(builder: Builder, expression: NodeIndex) ParseError!NodeIndex {
        assert(expression < builder.parser.tree.nodes.items.len);
        const gpa = builder.gpa;
        const parser = builder.parser;
        const statement = try build_nodes.build_expression_statement(
            gpa,
            parser,
            builder.location,
            expression,
        );
        return parser_module.add_node(gpa, parser, builder.location, .{
            .static_block = try __build_list(gpa, parser, &.{statement}),
        });
    }

    //
    // Builds the private field `#__jsn_decorated_N<suffix> = function_name(this, state)`, which
    // runs a helper on each instance where the field stands in the class.
    //
    pub fn hook_field(
        builder: Builder,
        suffix: []const u8,
        function_name: []const u8,
    ) ParseError!NodeIndex {
        assert(suffix.len > 0);
        const gpa = builder.gpa;
        const parser = builder.parser;
        const state_bytes = syntax_tree.string_bytes(parser.tree, builder.state_name);
        const field_bytes = try std.mem.concat(gpa, u8, &.{ state_bytes, suffix });
        defer gpa.free(field_bytes);
        const field_name = try syntax_tree.add_string(gpa, parser.tree, field_bytes);
        const value = try builder.call(function_name, &.{
            try builder.this_expression(),
            try builder.state(),
        });
        return parser_module.add_node(gpa, parser, builder.location, .{
            .property_definition = .{
                .key = try builder.private_name(field_name),
                .value = value,
                .is_computed = false,
                .is_static = false,
            },
        });
    }
};

test {
    _ = @import("ts-parse-decorators.test.zig");
}
