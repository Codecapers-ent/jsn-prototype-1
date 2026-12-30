//
// Parses functions, arrow functions and methods: their parameters and bodies, with the early errors
// ECMAScript 2025 gives them in a module. A function whose parameters are not all plain names
// cannot start its body with a "use strict" directive, a getter takes no parameter and a setter
// exactly one. The parameters declare their names in the function's scope, where the scope rules
// refuse a name declared twice. Each function sets the parser's context for its parameters and
// body, so the rules inside can check where `await`, `yield`, `return`, `super`, `new.target` and
// `arguments` stand. A parameter and the parameters of a function may each have a TypeScript type
// annotation, which is read and erased. It is part of the TypeScript parser that ts-parser.zig
// describes.
//

const std = @import("std");
const diagnostic_module = @import("diagnostic.zig");
const parser_module = @import("ts-parser.zig");
const parse_modules = @import("ts-parse-modules.zig");
const parse_operators = @import("ts-parse-operators.zig");
const parse_decorators = @import("ts-parse-decorators.zig");
const parse_parameter_properties = @import("ts-parse-parameter-properties.zig");
const parse_patterns = @import("ts-parse-patterns.zig");
const parse_scopes = @import("ts-parse-scopes.zig");
const parse_statements = @import("ts-parse-statements.zig");
const parse_type_declarations = @import("ts-parse-type-declarations.zig");
const parse_types = @import("ts-parse-types.zig");
const syntax_tree = @import("syntax-tree.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const SourceLocation = diagnostic_module.SourceLocation;
const Context = parser_module.Context;
const ParseError = parser_module.ParseError;
const Parser = parser_module.Parser;
const NodeIndex = syntax_tree.NodeIndex;
const NodeList = syntax_tree.NodeList;

//
// Where a function stands, which decides whether its name can be left out.
//
pub const FunctionKind = enum {
    declaration,
    expression,
    export_default,
};

//
// What a method is, which decides its parameters and what `super` can do in it.
//
pub const MethodKind = enum {
    method,
    get,
    set,
    constructor,
    derived_constructor,
    object_method,
    object_get,
    object_set,
};

//
// The parameters and body of a function, which the rules for functions and methods put in a
// Function node.
//
pub const FunctionParts = struct {
    //
    // The parameters.
    //
    params: NodeList,

    //
    // The BlockStatement of the body, or null for an overload signature, which has none.
    //
    body: ?NodeIndex,

    //
    // Whether the function is strict mode code: it stands in strict mode code or its body
    // starts with a "use strict" directive.
    //
    is_strict: bool,
};

//
// Parses a function declaration or expression, with the current token at `function` and, when
// `is_async`, the `async` before it already read. `location` is where the function starts: the
// `async` or the `function`. A declaration needs a name and declares it in the scope around it; a
// function expression and an exported default function can leave it out. A declaration or an
// exported default function with no body is an overload signature, which declares nothing and is
// erased. Returns a
// FunctionDeclaration node, or a FunctionExpression node for an expression, or an EmptyStatement
// node for an overload signature.
//
pub fn parse_function(
    gpa: Allocator,
    parser: *Parser,
    kind: FunctionKind,
    is_async: bool,
    location: SourceLocation,
) ParseError!NodeIndex {
    assert(parser_module.is_keyword(parser, .function));
    assert(location.line >= 1);

    try parser_module.advance(gpa, parser);
    const is_generator = try parser_module.eat(gpa, parser, .star);
    var id: ?NodeIndex = null;
    var name_location = parser.current.location;
    if (parser.current.kind == .identifier) {
        name_location = parser.current.location;
        // A function expression's name is read as the function's own code reads it, so
        // `yield` is reserved in a generator expression's name and free in a plain function
        // expression's, even inside a generator, and `await` likewise for an async function
        // expression. A declaration's name is read as the code around it reads it.
        var name_context = parser.context;
        if (kind == .expression) {
            name_context.is_generator = is_generator;
            name_context.is_async = is_async;
        }
        id = try parser_module.with_context(
            gpa,
            parser,
            name_context,
            parser_module.parse_binding_identifier,
            .{},
        );
    } else {
        if (kind == .declaration) {
            return parser_module.fail(
                parser,
                parser.current.location,
                "A function declaration needs a name.",
            );
        }
    }
    const context: Context = .{
        .in_function = true,
        .is_async = is_async,
        .is_generator = is_generator,
        .in_parameters = true,
        .allow_super_property = false,
        .allow_super_call = false,
        .allow_new_target = true,
        .forbids_arguments = false,
        .in_static_block = false,
        .in_iteration = false,
        .in_switch = false,
        .label_base = @intCast(parser.labels.items.len),
        .is_strict = parser.context.is_strict,
        .allows_duplicate_parameters = !parser.context.is_strict,
    };
    const parts = try parser_module.with_context(
        gpa,
        parser,
        context,
        __parse_function_parts,
        .{ null, kind != .expression },
    );
    const body = parts.body orelse {
        return parser_module.add_node(gpa, parser, location, .empty_statement);
    };
    // A function whose body starts with "use strict" is strict mode code from its name on.
    if (!parser.context.is_strict and parts.is_strict) {
        if (id) |name| {
            try parse_patterns.check_strict_binding_name(parser, name);
        }
    }
    if (id) |name| {
        if (kind != .expression) {
            const name_reference = parser_module.node_pointer(parser, name).data.identifier;
            const name_bytes = syntax_tree.string_bytes(parser.tree, name_reference);
            try parse_scopes.declare(gpa, parser, name_bytes, .function_declaration, name_location);
        }
    }
    const function: syntax_tree.Function = .{
        .id = id,
        .params = parts.params,
        .body = body,
        .is_async = is_async,
        .is_generator = is_generator,
        .is_non_strict = !parts.is_strict,
        .source_start = parser_module.source_offset(parser, location),
        .source_end = parser.previous_end,
    };
    if (kind == .expression) {
        return parser_module.add_node(gpa, parser, location, .{ .function_expression = function });
    }
    return parser_module.add_node(gpa, parser, location, .{ .function_declaration = function });
}

//
// Parses an arrow function's body, with the current token at `=>` and `parameters` the
// expressions the caller read in the parentheses before it, or the one name. `location` is where
// the arrow function starts: the `async`, the `(` or the name. It turns the parameters into
// patterns, declaring their names, which the scope rules refuse twice, and parses the body, a
// block or an assignment expression, with the context of the function around it for `super`,
// `new.target` and `arguments`. Returns an ArrowFunctionExpression node.
//
pub fn parse_arrow_function(
    gpa: Allocator,
    parser: *Parser,
    parameters: NodeList,
    is_async: bool,
    location: SourceLocation,
) ParseError!NodeIndex {
    assert(parser.current.kind == .arrow);
    assert(location.line >= 1);

    if (parser.current.newline_before) {
        return parser_module.fail(
            parser,
            parser.current.location,
            "A line break cannot come before `=>`.",
        );
    }
    var context = parser.context;
    context.in_function = true;
    context.is_async = is_async;
    context.is_generator = false;
    context.in_parameters = false;
    context.in_iteration = false;
    context.in_switch = false;
    context.label_base = @intCast(parser.labels.items.len);
    context.allows_duplicate_parameters = false;
    return parser_module.with_context(
        gpa,
        parser,
        context,
        __parse_arrow_function_body,
        .{ parameters, is_async, location },
    );
}

//
// Parses the rest of an arrow function for parse_arrow_function, with the arrow function's
// context in place and the current token at `=>`, and returns its node.
//
pub fn __parse_arrow_function_body(
    gpa: Allocator,
    parser: *Parser,
    parameters: NodeList,
    is_async: bool,
    location: SourceLocation,
) ParseError!NodeIndex {
    assert(parser.current.kind == .arrow);
    assert(parser.context.in_function);

    try parse_scopes.enter_scope(gpa, parser, .function);
    try parse_patterns.to_parameters(gpa, parser, parameters);

    // The body is an expression of its own: what the expression around the arrow function
    // noted does not reach into it, and what it notes does not reach out.
    const saved_cover_initializer = parser.cover_initializer_location;
    const saved_yield_or_await = parser.yield_or_await_location;
    const saved_await_name = parser.await_name_location;
    defer parser.cover_initializer_location = saved_cover_initializer;
    defer parser.yield_or_await_location = saved_yield_or_await;
    defer parser.await_name_location = saved_await_name;
    parser.cover_initializer_location = null;
    parser.yield_or_await_location = null;
    parser.await_name_location = null;

    try parser_module.advance(gpa, parser);
    var body: NodeIndex = undefined;
    var is_expression = false;
    if (parser.current.kind == .left_brace) {
        body = try parse_function_body(gpa, parser, parameters);
    } else {
        // An expression body cannot be an arrow function with a return type annotation where the
        // arrow function itself cannot, as in the consequent of a conditional.
        const start = parser_module.source_offset(parser, location);
        if (parser.arrow_return_type_barred_at == start) {
            parser.forbids_arrow_return_type = true;
        }
        body = try parse_operators.parse_assignment_expression(gpa, parser, true);
        is_expression = true;
    }
    try parse_scopes.exit_scope(gpa, parser);
    return parser_module.add_node(gpa, parser, location, .{
        .arrow_function_expression = .{
            .params = parameters,
            .body = body,
            .is_async = is_async,
            .is_expression = is_expression,
            .is_non_strict = !parser.context.is_strict,
            .source_start = parser_module.source_offset(parser, location),
            .source_end = parser.previous_end,
        },
    });
}

//
// Parses the parameters and body of a method, getter, setter or constructor of an object literal or
// a class, with the current token at the `(` after its name, or at the `<` of a method's type
// parameters. `location` is where the FunctionExpression starts. A getter takes no parameter and a
// setter exactly one that is not a rest parameter. `super.name` can stand in every method and
// `super(...)` only in the constructor of a class with `extends`. A method of a class with no body
// is an overload or abstract signature, and is erased. Returns the FunctionExpression node, with no
// name, or null for a signature.
//
pub fn parse_method(
    gpa: Allocator,
    parser: *Parser,
    kind: MethodKind,
    is_async: bool,
    is_generator: bool,
    location: SourceLocation,
) ParseError!?NodeIndex {
    assert(parser.current.kind == .left_parenthesis or parser.current.kind == .less);
    const is_plain_method = kind == .method or kind == .object_method;
    if (!is_plain_method) assert(!is_async);
    if (!is_plain_method) assert(!is_generator);

    const context: Context = .{
        .in_function = true,
        .is_async = is_async,
        .is_generator = is_generator,
        .in_parameters = true,
        .allow_super_property = true,
        .allow_super_call = kind == .derived_constructor,
        .allow_new_target = true,
        .forbids_arguments = false,
        .in_static_block = false,
        .in_iteration = false,
        .in_switch = false,
        .label_base = @intCast(parser.labels.items.len),
        // A class is strict mode code; a method of an object literal is as strict as the code
        // around it.
        .is_strict = parser.context.is_strict or !__is_object_method(kind),
    };
    const parts = try parser_module.with_context(
        gpa,
        parser,
        context,
        __parse_function_parts,
        .{ kind, __parse_method_is_in_class(kind) },
    );
    const body = parts.body orelse return null;
    return try parser_module.add_node(gpa, parser, location, .{
        .function_expression = .{
            .id = null,
            .params = parts.params,
            .body = body,
            .is_async = is_async,
            .is_generator = is_generator,
            .is_non_strict = !parts.is_strict,
            .source_start = parser_module.source_offset(parser, location),
            .source_end = parser.previous_end,
        },
    });
}

//
// Returns whether a method of `kind` belongs to an object literal rather than a class.
//
pub fn __is_object_method(kind: MethodKind) bool {
    return switch (kind) {
        .object_method, .object_get, .object_set => true,
        .method, .get, .set, .constructor, .derived_constructor => false,
    };
}

//
// Returns whether a method of `kind` belongs to a class, where it can be a signature with no body,
// and not to an object literal.
//
pub fn __parse_method_is_in_class(kind: MethodKind) bool {
    const is_object = kind == .object_method or kind == .object_get or kind == .object_set;
    assert(!is_object or kind != .method);
    assert(!is_object or kind != .constructor);
    return !is_object;
}

//
// Parses the parameters and body of a function or method for parse_function and parse_method,
// with the function's context in place, `in_parameters` set and the current token at the `(`, or
// at the `<` of type parameters, which a function and a method that is no getter, setter or
// constructor can have. A type annotation for what the function returns may come between the `)`
// and the body. Both are erased. It opens the function's scope, which holds both its parameters
// and the names its body declares, and closes it after the body. `method_kind` is the kind of a
// method, or null for a function, so a getter's and a setter's parameters can be checked. When
// `allows_signature`, a `;`, a line break, a `}` or the end of the file in place of the body
// makes it a signature, which has no body.
//
pub fn __parse_function_parts(
    gpa: Allocator,
    parser: *Parser,
    method_kind: ?MethodKind,
    allows_signature: bool,
) ParseError!FunctionParts {
    assert(parser.context.in_function);
    assert(parser.context.in_parameters);

    const saved_cover_initializer = parser.cover_initializer_location;
    const saved_yield_or_await = parser.yield_or_await_location;
    const saved_await_name = parser.await_name_location;
    defer parser.cover_initializer_location = saved_cover_initializer;
    defer parser.yield_or_await_location = saved_yield_or_await;
    defer parser.await_name_location = saved_await_name;
    parser.cover_initializer_location = null;
    parser.yield_or_await_location = null;
    parser.await_name_location = null;

    try parse_scopes.enter_scope(gpa, parser, .function);
    const takes_type_parameters = __parse_function_parts_takes_type_parameters(method_kind);
    if (parser.current.kind == .less and takes_type_parameters) {
        try parse_type_declarations.parse_type_parameters(gpa, parser);
    }
    const parenthesis_location = parser.current.location;
    const saved_duplicate = parser.duplicate_parameter_location;
    defer parser.duplicate_parameter_location = saved_duplicate;
    parser.duplicate_parameter_location = null;
    const params = try parse_parameters(gpa, parser);
    if (method_kind) |kind| {
        try __parse_function_parts_check_accessor(parser, kind, params, parenthesis_location);
    }
    try __check_duplicate_parameters(gpa, parser, params);
    parser.context.in_parameters = false;
    parser.context.allows_duplicate_parameters = false;
    if (parser.current.kind == .colon) {
        try parse_types.parse_return_type_annotation(gpa, parser);
    }
    var body: ?NodeIndex = null;
    if (!allows_signature or !__parse_function_parts_is_signature_end(parser)) {
        body = try parse_function_body(gpa, parser, params);
    } else {
        try parser_module.consume_semicolon(gpa, parser);
    }
    try parse_scopes.exit_scope(gpa, parser);
    return .{
        .params = params,
        .body = body,
        .is_strict = parser.context.is_strict,
    };
}

//
// Returns whether the current token ends a signature in place of a body: a `;`, a token after a
// line break, a `}` or the end of the file.
//
pub fn __parse_function_parts_is_signature_end(parser: *const Parser) bool {
    const kind = parser.current.kind;
    assert(parser.current.location.line >= 1);
    if (kind == .left_brace) {
        return false;
    }
    const ends = kind == .semicolon or kind == .right_brace or kind == .end_of_file or
        parser.current.newline_before;
    assert(!ends or kind != .left_brace);
    return ends;
}

//
// Returns whether a function, for a null `method_kind`, or a method of `method_kind` can have
// type parameters: a getter, a setter and a constructor cannot.
//
pub fn __parse_function_parts_takes_type_parameters(method_kind: ?MethodKind) bool {
    const kind = method_kind orelse return true;
    const takes = kind == .method or kind == .object_method;
    assert(!takes or kind != .constructor);
    assert(!takes or kind != .get);
    return takes;
}

//
// Reports the parameter at Parser.duplicate_parameter_location, one that repeats an earlier
// parameter's name, when `params` is not a simple parameter list, since only a function with
// plain names for parameters may repeat one in non-strict code.
//
pub fn __check_duplicate_parameters(gpa: Allocator, parser: *Parser, params: NodeList) ParseError!void {
    _ = gpa;
    const location = parser.duplicate_parameter_location orelse return;
    for (syntax_tree.node_list_items(parser.tree, params)) |item| {
        if (syntax_tree.node_at(parser.tree, item).data != .identifier) {
            return parser_module.fail(
                parser,
                location,
                "A function cannot have two parameters of the same name.",
            );
        }
    }
}

//
// Reports an error when `params`, read from the parentheses at `location`, are wrong for a
// getter or setter of `kind`: a getter takes none, a setter exactly one that is not a rest
// parameter. Other kinds of method take any.
//
pub fn __parse_function_parts_check_accessor(
    parser: *Parser,
    kind: MethodKind,
    params: NodeList,
    location: SourceLocation,
) ParseError!void {
    assert(location.line >= 1);

    if (kind == .get or kind == .object_get) {
        if (params.count != 0) {
            return parser_module.fail(parser, location, "A getter cannot have parameters.");
        }
        return;
    }
    if (kind == .set or kind == .object_set) {
        if (params.count != 1) {
            return parser_module.fail(parser, location, "A setter needs exactly one parameter.");
        }
        const parameter = syntax_tree.node_list_items(parser.tree, params)[0];
        if (syntax_tree.node_at(parser.tree, parameter).data == .rest_element) {
            return parser_module.fail(
                parser,
                location,
                "A setter cannot have a rest parameter.",
            );
        }
    }
}

//
// Parses a function's parameters in parentheses, from the `(` to past the `)`: an optional
// `this` parameter, which is erased, then each a binding target with an optional `?`, type
// annotation and default, and a rest parameter, which comes last with no comma after it and has
// no default. Each parameter declares its names in the current scope. Returns the parameter
// nodes, with a RestElement for the rest parameter.
//
pub fn parse_parameters(gpa: Allocator, parser: *Parser) ParseError!NodeList {
    assert(parser.context.in_parameters);

    const allows_properties = parser.reads_constructor_parameters;
    parser.reads_constructor_parameters = false;
    _ = try parser_module.expect(gpa, parser, .left_parenthesis, "Expected `(` here.");
    if (try __parse_parameters_this(gpa, parser)) {
        if (!try parser_module.eat(gpa, parser, .comma)) {
            _ = try parser_module.expect(
                gpa,
                parser,
                .right_parenthesis,
                "Expected `,` or `)` after a parameter.",
            );
            return syntax_tree.empty_node_list;
        }
    }
    const start = parser_module.begin_list(parser);
    while (parser.current.kind != .right_parenthesis) {
        if (parser.current.kind == .ellipsis) {
            const rest = try __parse_parameters_rest(gpa, parser);
            try parser_module.push_list_item(gpa, parser, rest);
            break;
        }
        const parameter = try parse_parameter(gpa, parser, allows_properties);
        try parser_module.push_list_item(gpa, parser, parameter);
        if (!try parser_module.eat(gpa, parser, .comma)) {
            break;
        }
    }
    _ = try parser_module.expect(
        gpa,
        parser,
        .right_parenthesis,
        "Expected `,` or `)` after a parameter.",
    );
    return parser_module.finish_list(gpa, parser, start);
}

//
// Parses the `this` parameter for parse_parameters, which only TypeScript has: `this` as the first
// parameter, with an optional type annotation that says what `this` is in the function, which is
// erased with it. Returns whether there was one, and leaves the current token at the `,` or `)`
// after it.
//
pub fn __parse_parameters_this(gpa: Allocator, parser: *Parser) ParseError!bool {
    if (!parser_module.is_keyword(parser, .this)) {
        return false;
    }
    const next = try parser_module.peek(gpa, parser);
    const ends = next.kind == .comma or next.kind == .right_parenthesis;
    if (next.kind != .colon and !ends) {
        return false;
    }
    try parser_module.advance(gpa, parser);
    if (ends) {
        return true;
    }
    try parse_types.parse_type_annotation(gpa, parser);
    assert(parser.current.kind != .colon);
    return true;
}

//
// Parses one parameter for parse_parameters, other than a rest parameter: a binding target, or a
// parameter property's modifiers and name when `allows_properties` says the parameters are a class
// constructor's, then an optional `?` and an optional type annotation, which are erased, then an
// optional default. It declares the target's names in the current scope. Returns the target's
// node, or an AssignmentPattern node for a parameter with a default.
//
pub fn parse_parameter(
    gpa: Allocator,
    parser: *Parser,
    allows_properties: bool,
) ParseError!NodeIndex {
    assert(parser.context.in_parameters);
    assert(parser.current.kind != .ellipsis);

    if (parse_decorators.is_decorator_start(parser)) {
        try parse_decorators.parse_parameter_decorators(gpa, parser);
    }
    const location = parser.current.location;
    var target: NodeIndex = undefined;
    if (try parse_parameter_properties.is_modifier_start(gpa, parser)) {
        target = try parse_parameter_properties.parse_parameter_property(
            gpa,
            parser,
            allows_properties,
        );
    } else {
        target = try parse_patterns.parse_binding_target(gpa, parser, .parameter);
    }
    _ = try parser_module.eat(gpa, parser, .question);
    if (parser.current.kind == .colon) {
        try parse_types.parse_type_annotation(gpa, parser);
    }
    if (parser.current.kind != .equal) {
        return target;
    }
    try parser_module.advance(gpa, parser);
    const value = try parse_operators.parse_assignment_expression(gpa, parser, true);
    assert(value > target);
    return parser_module.add_node(gpa, parser, location, .{
        .assignment_pattern = .{
            .left = target,
            .right = value,
        },
    });
}

//
// Parses a rest parameter for parse_parameters, from the `...` to its binding target and an
// optional type annotation, which is erased, and which must be followed by the `)`. Returns the
// RestElement node.
//
pub fn __parse_parameters_rest(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    assert(parser.current.kind == .ellipsis);

    const location = parser.current.location;
    try parser_module.advance(gpa, parser);
    const argument = try parse_patterns.parse_binding_target(gpa, parser, .parameter);
    if (parser.current.kind == .colon) {
        try parse_types.parse_type_annotation(gpa, parser);
    }
    if (parser.current.kind == .equal) {
        return parser_module.fail(
            parser,
            parser.current.location,
            "A rest parameter cannot have a default value.",
        );
    }
    if (parser.current.kind != .right_parenthesis) {
        return parser_module.fail(
            parser,
            parser.current.location,
            "A rest parameter must be the last parameter.",
        );
    }
    const rest = try parser_module.add_node(gpa, parser, location, .{ .rest_element = argument });
    assert(rest > argument);
    return rest;
}

//
// Parses a function body, from the `{` to past the `}`, with the function's context in place,
// and returns its BlockStatement node. It reads the directive prologue, the string literal
// statements at the start, and reports a "use strict" directive when `params`, the function's
// parameters, are not all plain names, as such a function cannot have one. A "use strict"
// directive makes the rest of the function strict mode code, and the body of the function the
// compiler wraps a CommonJS module in, at Parser.commonjs_body, starts as non-strict code. An
// import or export of types may stand at the top level of that function's body, and is erased.
//
pub fn parse_function_body(gpa: Allocator, parser: *Parser, params: NodeList) ParseError!NodeIndex {
    assert(parser.context.in_function);
    assert(!parser.context.in_parameters);

    const location = try parser_module.expect(
        gpa,
        parser,
        .left_brace,
        "Expected `{` to start the function body.",
    );
    var is_commonjs_body = false;
    if (parser.commonjs_body) |commonjs_body| {
        if (location.line == commonjs_body.line and location.column == commonjs_body.column) {
            is_commonjs_body = true;
            parser.context.is_strict = false;
        }
    }
    const start = parser_module.begin_list(parser);
    var in_prologue = true;
    while (parser.current.kind != .right_brace) {
        if (parser.current.kind == .end_of_file) {
            return parser_module.fail(
                parser,
                parser.current.location,
                "Expected `}` to end the function body.",
            );
        }
        if (is_commonjs_body) {
            // An import or export of types is erased where it stands, before a directive too.
            if (try parse_modules.parse_commonjs_type_declaration(gpa, parser)) |statement| {
                try parser_module.push_list_item(gpa, parser, statement);
                continue;
            }
        }
        if (!in_prologue) {
            const statement = try parse_statements.parse_statement_list_item(gpa, parser);
            try parser_module.push_list_item(gpa, parser, statement);
            continue;
        }
        const is_use_strict = __parse_function_body_is_use_strict(parser);
        const statement = try parse_statements.parse_statement_list_item(gpa, parser);
        try parser_module.push_list_item(gpa, parser, statement);
        in_prologue = __parse_function_body_is_directive(parser, statement);
        if (in_prologue and is_use_strict) {
            try parse_patterns.check_parameters(gpa, parser, params, true);
            // The rest of the function is strict mode code. Its parameters, read as non-strict
            // mode code, must also be what strict mode code allows.
            if (!parser.context.is_strict) {
                parser.context.is_strict = true;
                try parse_patterns.check_strict_parameter_names(parser, params);
                if (parser.duplicate_parameter_location) |duplicate| {
                    return parser_module.fail(
                        parser,
                        duplicate,
                        "A function cannot have two parameters of the same name.",
                    );
                }
            }
        }
    }
    const body = try parser_module.finish_list(gpa, parser, start);
    try parser_module.advance(gpa, parser);
    return parser_module.add_node(gpa, parser, location, .{ .block_statement = body });
}

//
// Returns whether the current token is a string literal written exactly `"use strict"` or
// `'use strict'`, with no escape or line continuation, so parse_function_body can tell the
// directive from a string with the same value. The tokenizer gives the value with escapes
// applied, so it compares the token's length in the source: the tokenizer stands just after the
// token until the parser peeks, and nothing peeks at the start of a statement.
//
pub fn __parse_function_body_is_use_strict(parser: *const Parser) bool {
    const token = parser.current;
    if (token.kind != .string_literal) {
        return false;
    }
    if (!std.mem.eql(u8, token.text, "use strict")) {
        return false;
    }
    if (parser.peeked != null) {
        return false;
    }
    const end = parser.tokenizer.location;
    assert(end.line >= token.location.line);
    return end.line == token.location.line and end.column == token.location.column + 12;
}

//
// Returns whether `statement` is a directive: an expression statement of a string literal alone,
// not in parentheses, so parse_function_body knows whether the directive prologue goes on.
//
pub fn __parse_function_body_is_directive(parser: *const Parser, statement: NodeIndex) bool {
    const node = syntax_tree.node_at(parser.tree, statement);
    if (node.data != .expression_statement) {
        return false;
    }
    const expression = syntax_tree.node_at(parser.tree, node.data.expression_statement);
    return expression.data == .string_literal and !expression.is_parenthesized;
}

test {
    _ = @import("ts-parse-functions.test.zig");
}
