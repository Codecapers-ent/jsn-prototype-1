//
// Parses class declarations and class expressions with their elements, methods, fields and static
// blocks, with the early errors ECMAScript 2025 gives them: one constructor at most, which is a
// plain method, no element named `#constructor`, no static element and no field named `prototype`,
// no field named `constructor`, and no private name declared twice except as one getter and one
// setter. It also checks that every private name a top-level item uses is declared by a class
// around the use, which needs the whole item, since a method can use a name its class declares
// after it. It is part of the TypeScript parser that ts-parser.zig describes.
//

const std = @import("std");
const diagnostic_module = @import("diagnostic.zig");
const build_nodes = @import("ts-build-nodes.zig");
const parse_auto_accessors = @import("ts-parse-auto-accessors.zig");
const parse_decorators = @import("ts-parse-decorators.zig");
const parser_module = @import("ts-parser.zig");
const parse_functions = @import("ts-parse-functions.zig");
const parse_parameter_properties = @import("ts-parse-parameter-properties.zig");
const parse_member_call = @import("ts-parse-member-call.zig");
const parse_operators = @import("ts-parse-operators.zig");
const parse_primary = @import("ts-parse-primary.zig");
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
const StringReference = syntax_tree.StringReference;
const Tree = syntax_tree.Tree;

//
// Where a class stands, which decides whether its name can be left out.
//
pub const ClassKind = enum {
    declaration,
    expression,
    export_default,
    ambient,
};

//
// Hashes and compares names kept in a tree's strings by their bytes, so a hash map can hold a
// StringReference as its key while the tree grows and moves its bytes. The private name maps of
// parse_class and check_private_names key their maps with it.
//
pub const StringReferenceContext = struct {
    //
    // The tree whose strings the keys refer to.
    //
    tree: *const Tree,

    //
    // Returns the hash of the bytes `key` refers to, as std.HashMapUnmanaged asks of a context.
    //
    pub fn hash(self: StringReferenceContext, key: StringReference) u64 {
        return std.hash.Wyhash.hash(0, syntax_tree.string_bytes(self.tree, key));
    }

    //
    // Returns whether `a` and `b` refer to the same bytes, as std.HashMapUnmanaged asks of a
    // context.
    //
    pub fn eql(self: StringReferenceContext, a: StringReference, b: StringReference) bool {
        const a_bytes = syntax_tree.string_bytes(self.tree, a);
        const b_bytes = syntax_tree.string_bytes(self.tree, b);
        return std.mem.eql(u8, a_bytes, b_bytes);
    }
};

//
// What a class has declared a private name as so far, so a second declaration of the name is
// refused unless it completes a getter and setter pair of the same staticness.
//
pub const PrivateNameUse = enum {
    //
    // A field or a method, or a getter and setter pair, which nothing can join.
    //
    complete,

    //
    // A getter of the instances, which a setter of the instances can join.
    //
    instance_getter,

    //
    // A setter of the instances, which a getter of the instances can join.
    //
    instance_setter,

    //
    // A static getter, which a static setter can join.
    //
    static_getter,

    //
    // A static setter, which a static getter can join.
    //
    static_setter,
};

//
// The private names one class body declares, keyed by name.
//
pub const PrivateNameMap = std.HashMapUnmanaged(
    StringReference,
    PrivateNameUse,
    StringReferenceContext,
    std.hash_map.default_max_load_percentage,
);

//
// What parse_class knows about the class whose body it is reading, which each element is checked
// against.
//
pub const ClassState = struct {
    //
    // Whether the class has `extends`, so its constructor can call `super(...)`.
    //
    has_super_class: bool,

    //
    // Whether an earlier element is the constructor, as a class can have only one.
    //
    has_constructor: bool,

    //
    // The private names the elements so far declare.
    //
    private_names: PrivateNameMap,

    //
    // The fields the constructor's parameter properties declare, which go at the start of the
    // class body.
    //
    parameter_fields: NodeList = syntax_tree.empty_node_list,

    //
    // The class's name, which a static auto-accessor reads its field through, or null for a
    // class with none.
    //
    name: ?StringReference = null,

    //
    // The auto-accessors read so far, whose fields parse_class names once the body is read.
    //
    auto_accessors: std.ArrayList(parse_auto_accessors.AutoAccessor) = .empty,

    //
    // The decorated elements read so far, which build_decorated_class gives records.
    //
    decorated: std.ArrayList(parse_decorators.DecoratedElement) = .empty,

    //
    // The field of the auto-accessor the element just read became, or null when it was no
    // auto-accessor: its setter is the element, and the getter is accessor_getter.
    //
    accessor_storage: ?NodeIndex = null,

    //
    // The getter of the auto-accessor the element just read became, or null.
    //
    accessor_getter: ?NodeIndex = null,
};

//
// Parses a class declaration or expression, with the current token at `class`. A declaration
// needs a name and declares it in the scope around it; a class expression and an exported default
// class can leave it out. Type parameters may follow the name, and are erased like the rest of
// the heritage's types. The body is read element by element. Returns a ClassDeclaration node, or
// a ClassExpression node for an expression.
//
pub fn parse_class(gpa: Allocator, parser: *Parser, kind: ClassKind) ParseError!NodeIndex {
    assert(parser_module.is_keyword(parser, .class));

    const location = parser.current.location;
    const nodes_start = parser.tree.nodes.items.len;
    // The class's own decorators, taken now so that a class inside this one has none, and the
    // name a declarator gives it, taken for the same reason.
    const class_decorators = parser.class_decorators;
    parser.class_decorators = null;
    const context_name = parser.class_context_name;
    parser.class_context_name = null;
    try parser_module.advance(gpa, parser);
    // All of a class, its name and heritage included, is strict mode code.
    const was_strict = parser.context.is_strict;
    parser.context.is_strict = true;
    defer parser.context.is_strict = was_strict;
    var id: ?NodeIndex = null;
    const is_name = parser.current.kind == .identifier and
        !parser_module.is_keyword(parser, .extends) and
        !parser_module.is_keyword(parser, .implements);
    if (is_name) {
        const name_location = parser.current.location;
        const name = try parser_module.parse_binding_identifier(gpa, parser);
        if (kind != .expression and kind != .ambient) {
            const name_reference = parser_module.node_pointer(parser, name).data.identifier;
            const name_bytes = syntax_tree.string_bytes(parser.tree, name_reference);
            try parse_scopes.declare(gpa, parser, name_bytes, .lexical, name_location);
        }
        id = name;
    } else {
        if (kind == .declaration or kind == .ambient) {
            return parser_module.fail(
                parser,
                parser.current.location,
                "A class declaration needs a name.",
            );
        }
    }
    // A class declaration records the references to its name, which a decorated class's turn
    // into the decorated class, and so does a class expression with a name of its own or one a
    // declarator gives it, which may turn out to be decorated.
    const records = (kind == .declaration and id != null) or
        (kind == .expression and (id != null or context_name != null));
    var references_start: u32 = 0;
    if (records) {
        references_start = build_nodes.begin_recording(parser);
    }
    var is_recording = records;
    defer if (is_recording) build_nodes.end_recording(parser);
    const depth: u32 = @intCast(parser.scope_state.scopes.items.len);
    if (parser.current.kind == .less) {
        try parse_type_declarations.parse_type_parameters(gpa, parser);
    }
    const super_class = try __parse_class_heritage(gpa, parser);
    const body_location = try parser_module.expect(
        gpa,
        parser,
        .left_brace,
        "Expected `{` to start the class body.",
    );
    var class_state: ClassState = .{
        .has_super_class = super_class != null,
        .has_constructor = false,
        .private_names = .empty,
    };
    defer class_state.private_names.deinit(gpa);
    defer class_state.auto_accessors.deinit(gpa);
    defer class_state.decorated.deinit(gpa);
    if (id) |name| {
        class_state.name = parser_module.node_pointer(parser, name).data.identifier;
    }

    const start = parser_module.begin_list(parser);
    while (parser.current.kind != .right_brace) {
        if (parser.current.kind == .end_of_file) {
            return parser_module.fail(
                parser,
                parser.current.location,
                "Expected `}` to end the class body.",
            );
        }
        var decorators: ?NodeIndex = null;
        if (parse_decorators.is_decorator_start(parser)) {
            const decorators_start = parser.tree.nodes.items.len;
            decorators = try parse_decorators.parse_decorators(gpa, parser);
            if (kind == .expression) {
                try parse_decorators.check_expression_decorators(parser, decorators_start);
            }
        }
        class_state.accessor_storage = null;
        class_state.accessor_getter = null;
        const element_start = parser.tree.nodes.items.len;
        const element = try parse_class_element(gpa, parser, &class_state);
        if (decorators) |list| {
            try parse_decorators.note_element(
                gpa,
                parser,
                &class_state,
                list,
                element,
                element_start,
            );
        }
        if (element) |index| {
            try parser_module.push_list_item(gpa, parser, index);
        }
    }
    const elements = try parser_module.finish_list(gpa, parser, start);
    try parse_auto_accessors.name_storage(gpa, parser, &class_state, nodes_start);
    const body = try parse_parameter_properties.prepend_fields(
        gpa,
        parser,
        class_state.parameter_fields,
        elements,
    );
    try parser_module.advance(gpa, parser);
    if (is_recording) {
        is_recording = false;
        build_nodes.end_recording(parser);
    }
    const class: syntax_tree.Class = .{
        .id = id,
        .super_class = super_class,
        .body = body,
        .body_location = body_location,
        .source_start = parser_module.source_offset(parser, location),
        .source_end = parser.previous_end,
    };
    if (class_decorators != null or class_state.decorated.items.len > 0) {
        if (kind == .expression) {
            return parse_decorators.build_decorated_class_expression(
                gpa,
                parser,
                class,
                &class_state,
                .{
                    .class_decorators = class_decorators,
                    .location = location,
                    .references_start = references_start,
                    .depth = depth,
                },
                context_name,
            );
        }
        if (kind != .declaration) {
            return parser_module.fail(
                parser,
                location,
                "jsn reads decorators only on a class declaration yet.",
            );
        }
        return parse_decorators.build_decorated_class(gpa, parser, class, &class_state, .{
            .class_decorators = class_decorators,
            .location = location,
            .references_start = references_start,
            .depth = depth,
        });
    }
    if (records and parser.records_references == 0) {
        parser.references.shrinkRetainingCapacity(references_start);
    }
    if (kind == .expression) {
        return parser_module.add_node(gpa, parser, location, .{ .class_expression = class });
    }
    return parser_module.add_node(gpa, parser, location, .{ .class_declaration = class });
}

//
// Parses the heritage of a class for parse_class, from after its name and type parameters to
// before the `{`: an optional `extends` with the superclass expression and its type arguments,
// then an optional `implements` with a list of type references. The types are erased. Returns
// the superclass expression's node, or null for a class with no `extends`.
//
pub fn __parse_class_heritage(gpa: Allocator, parser: *Parser) ParseError!?NodeIndex {
    assert(!parser_module.is_keyword(parser, .class));

    var super_class: ?NodeIndex = null;
    if (try parser_module.eat_keyword(gpa, parser, .extends)) {
        super_class = try parse_member_call.parse_left_hand_side_expression(gpa, parser);
        if (parser.current.kind == .less) {
            try parse_types.parse_type_arguments(gpa, parser);
        }
    }
    if (try parser_module.eat_keyword(gpa, parser, .implements)) {
        try parse_types.parse_heritage_type_reference(gpa, parser);
        while (try parser_module.eat(gpa, parser, .comma)) {
            try parse_types.parse_heritage_type_reference(gpa, parser);
        }
    }
    assert(super_class == null or parser.previous_end > 0);
    return super_class;
}

//
// Parses one element of a class body for parse_class: a method, getter, setter or constructor, a
// field, a static block, or a `;`, which is no element and returns null. `static`, `async`,
// `get` and `set` are modifiers only when an element name follows them, and `async` only with no
// line break after it, so `static() {}`, `get = 1` and `async` on a line of its own are elements
// with that name. TypeScript's modifiers, such as `private`, `readonly` and `abstract`, stand
// before or after `static` and are erased, and an `abstract` or `declare` field is erased whole.
// A `?` after the name, which makes the method or field optional, is erased. The
// element is checked against `class_state`, which it updates. Returns a MethodDefinition,
// PropertyDefinition or StaticBlock node.
//
pub fn parse_class_element(
    gpa: Allocator,
    parser: *Parser,
    class_state: *ClassState,
) ParseError!?NodeIndex {
    assert(parser.current.kind != .right_brace);

    if (try parser_module.eat(gpa, parser, .semicolon)) {
        return null;
    }
    const location = parser.current.location;
    var is_erased = try __parse_class_element_modifiers(gpa, parser);
    // A modifier word that turns out to be the element's name, with where it stands.
    var name_word: ?[]const u8 = null;
    var name_word_location = parser.current.location;
    var is_static = false;
    if (parser_module.is_keyword(parser, .static)) {
        try parser_module.advance(gpa, parser);
        if (parser.current.kind == .left_brace) {
            return try parse_static_block(gpa, parser, location);
        }
        if (__parse_class_element_is_name_start(parser) or parser.current.kind == .star) {
            is_static = true;
        } else {
            name_word = "static";
        }
    }
    if (is_static and try __parse_class_element_modifiers(gpa, parser)) {
        is_erased = true;
    }
    if (name_word == null and try parse_auto_accessors.is_auto_accessor_start(gpa, parser)) {
        return try __parse_class_element_auto_accessor(gpa, parser, class_state, .{
            .location = location,
            .key = undefined,
            .is_computed = false,
            .is_static = is_static,
        }, is_erased);
    }
    // A method's source text starts after `static` and TypeScript's modifiers, at its first other
    // modifier or its name.
    var method_start = parser_module.source_offset(parser, name_word_location);
    if (is_static) {
        method_start = parser.current.start;
    }
    var is_async = false;
    if (name_word == null and parser_module.is_keyword(parser, .async)) {
        name_word_location = parser.current.location;
        try parser_module.advance(gpa, parser);
        const is_followed = __parse_class_element_is_name_start(parser) or
            parser.current.kind == .star;
        if (is_followed and !parser.current.newline_before) {
            is_async = true;
        } else {
            name_word = "async";
        }
    }
    var is_generator = false;
    if (name_word == null and parser.current.kind == .star) {
        try parser_module.advance(gpa, parser);
        is_generator = true;
    }
    var kind: syntax_tree.MethodKind = .method;
    if (name_word == null and !is_async and !is_generator) {
        const is_get = parser_module.is_keyword(parser, .get);
        if (is_get or parser_module.is_keyword(parser, .set)) {
            name_word_location = parser.current.location;
            try parser_module.advance(gpa, parser);
            if (__parse_class_element_is_name_start(parser)) {
                kind = .set;
                if (is_get) {
                    kind = .get;
                }
            } else {
                name_word = "set";
                if (is_get) {
                    name_word = "get";
                }
            }
        }
    }
    var key: NodeIndex = undefined;
    var is_computed = false;
    if (name_word) |word| {
        const name = try syntax_tree.add_string(gpa, parser.tree, word);
        key = try parser_module.add_node(gpa, parser, name_word_location, .{ .identifier = name });
    } else {
        const may_be_index_signature = parser.current.kind == .left_bracket and !is_async and
            !is_generator and kind == .method;
        if (parser.current.kind == .private_name) {
            key = try __parse_class_element_private_name(gpa, parser);
        } else if (may_be_index_signature) {
            const computed = try __parse_class_element_index_signature(gpa, parser);
            key = computed orelse return null;
            is_computed = true;
        } else {
            const property_name = try parse_primary.parse_property_name(gpa, parser);
            key = property_name.key;
            is_computed = property_name.is_computed;
        }
    }
    // An optional method or field: TypeScript erases the `?`.
    _ = try parser_module.eat(gpa, parser, .question);
    const element: Element = .{
        .location = location,
        .key = key,
        .is_computed = is_computed,
        .is_static = is_static,
        .method_start = method_start,
    };
    const is_method = parser.current.kind == .left_parenthesis or
        parser.current.kind == .less or kind != .method or is_generator or is_async;
    if (is_method) {
        return try __parse_class_element_method(gpa, parser, class_state, element, .{
            .kind = kind,
            .is_async = is_async,
            .is_generator = is_generator,
        });
    }
    const field = try __parse_class_element_field(gpa, parser, class_state, element);
    if (is_erased) {
        return null;
    }
    return field;
}

//
// Reads the auto-accessor `element` for parse_class_element, which returns what this returns:
// pushes the field and the getter it becomes onto the scratch stack, as elements of the class
// body parse_class is reading, and returns the setter, or null for one `is_erased` erases.
//
pub fn __parse_class_element_auto_accessor(
    gpa: Allocator,
    parser: *Parser,
    class_state: *ClassState,
    element: Element,
    is_erased: bool,
) ParseError!?NodeIndex {
    assert(element.location.line >= 1);

    const parts = try parse_auto_accessors.parse_auto_accessor(
        gpa,
        parser,
        class_state,
        element,
        is_erased,
    ) orelse return null;
    try parser_module.push_list_item(gpa, parser, parts.storage);
    try parser_module.push_list_item(gpa, parser, parts.getter);
    class_state.accessor_storage = parts.storage;
    class_state.accessor_getter = parts.getter;
    assert(parts.setter < parser.tree.nodes.items.len);
    return parts.setter;
}

//
// Parses what follows a class element's `[` for parse_class_element: an index signature,
// `[name: type]: type`, which ends the element and is erased, or a computed name's expression
// and `]`. A name followed by `:` starts an index signature. Returns the computed name's node,
// or null for an index signature.
//
pub fn __parse_class_element_index_signature(
    gpa: Allocator,
    parser: *Parser,
) ParseError!?NodeIndex {
    assert(parser.current.kind == .left_bracket);

    try parser_module.advance(gpa, parser);
    if (parser.current.kind == .identifier) {
        const next = try parser_module.peek(gpa, parser);
        if (next.kind == .colon) {
            try parse_types.parse_index_signature_rest(gpa, parser);
            try parser_module.consume_semicolon(gpa, parser);
            return null;
        }
    }
    const key = try parse_operators.parse_assignment_expression(gpa, parser, true);
    _ = try parser_module.expect(gpa, parser, .right_bracket, "Expected `]` here.");
    assert(key < parser.tree.nodes.items.len);
    return key;
}

//
// Reads TypeScript's modifiers of a class element for parse_class_element, before or after
// `static`: `public`, `private`, `protected`, `readonly`, `override`, `abstract` and `declare`.
// Each is a modifier only when an element name or `*` follows it on its line, and a name
// otherwise. The modifiers are erased. Returns whether one was `abstract` or `declare`, which
// erase the whole element.
//
pub fn __parse_class_element_modifiers(gpa: Allocator, parser: *Parser) ParseError!bool {
    var is_erased = false;
    while (__parse_class_element_is_modifier_word(parser)) {
        const next = try parser_module.peek(gpa, parser);
        const is_followed = next.kind == .identifier or next.kind == .private_name or
            next.kind == .string_literal or next.kind == .numeric_literal or
            next.kind == .bigint_literal or next.kind == .left_bracket or next.kind == .star;
        if (!is_followed or next.newline_before) {
            break;
        }
        const is_abstract = parse_types.is_contextual_word(&parser.current, "abstract");
        if (is_abstract or parse_types.is_contextual_word(&parser.current, "declare")) {
            is_erased = true;
        }
        try parser_module.advance(gpa, parser);
    }
    assert(!is_erased or parser.previous_end > 0);
    return is_erased;
}

//
// Returns whether the current token spells one of TypeScript's class element modifiers, with
// no escape.
//
pub fn __parse_class_element_is_modifier_word(parser: *const Parser) bool {
    const token = &parser.current;
    if (token.kind != .identifier or token.is_escaped) {
        return false;
    }
    const words = [_][]const u8{
        "public", "private", "protected", "readonly", "override", "abstract", "declare",
    };
    for (words) |word| {
        if (parse_types.is_contextual_word(token, word)) {
            return true;
        }
    }
    assert(token.kind == .identifier);
    return false;
}

//
// What every class element has, which parse_class_element reads before it knows whether the
// element is a method or a field.
//
pub const Element = struct {
    //
    // Where the element starts, at its first modifier or its name.
    //
    location: SourceLocation,

    //
    // The name's node.
    //
    key: NodeIndex,

    //
    // Whether the name is in square brackets.
    //
    is_computed: bool,

    //
    // Whether the element is static.
    //
    is_static: bool,

    //
    // The byte offset in the source where a method's source text starts: its first modifier
    // after `static`, or its name.
    //
    method_start: u32 = 0,
};

//
// What a method is beyond what every element has.
//
pub const MethodModifiers = struct {
    //
    // A method, a getter or a setter. A method named `constructor` becomes the constructor.
    //
    kind: syntax_tree.MethodKind,

    //
    // Whether it is async.
    //
    is_async: bool,

    //
    // Whether it is a generator.
    //
    is_generator: bool,
};

//
// Returns whether the current token can start a class element's name: an identifier name, a
// private name, a string, a number or a `[`, so parse_class_element can tell a modifier from a
// name.
//
pub fn __parse_class_element_is_name_start(parser: *const Parser) bool {
    return switch (parser.current.kind) {
        .identifier,
        .private_name,
        .string_literal,
        .numeric_literal,
        .bigint_literal,
        .left_bracket,
        => true,
        else => false,
    };
}

//
// Parses the private name that is the current token into a PrivateIdentifier node, refusing
// `#constructor`.
//
pub fn __parse_class_element_private_name(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    assert(parser.current.kind == .private_name);

    const location = parser.current.location;
    if (std.mem.eql(u8, parser.current.text, "constructor")) {
        return parser_module.fail(
            parser,
            location,
            "A class element cannot be named `#constructor`.",
        );
    }
    const name = try parser_module.add_token_text(gpa, parser);
    try parser_module.advance(gpa, parser);
    return parser_module.add_node(gpa, parser, location, .{ .private_identifier = name });
}

//
// Parses the parameters and body of the method `element` with `modifiers`, the current token at
// the `(` or the `<` of its type parameters, checks it against `class_state` and returns its
// MethodDefinition node, or null for an overload or abstract signature with no body, which is
// erased. A method named `constructor` that is not static is the constructor, which must be an
// ordinary method and the only one with a body.
//
pub fn __parse_class_element_method(
    gpa: Allocator,
    parser: *Parser,
    class_state: *ClassState,
    element: Element,
    modifiers: MethodModifiers,
) ParseError!?NodeIndex {
    assert(element.location.line >= 1);

    const key_location = syntax_tree.node_at(parser.tree, element.key).location;
    var kind = modifiers.kind;
    var method_kind: parse_functions.MethodKind = .method;
    if (kind == .get) {
        method_kind = .get;
    }
    if (kind == .set) {
        method_kind = .set;
    }
    if (!element.is_static and __is_key_named(parser, element, "constructor")) {
        if (kind != .method) {
            return parser_module.fail(
                parser,
                key_location,
                "A class constructor cannot be a getter or a setter.",
            );
        }
        if (modifiers.is_generator) {
            return parser_module.fail(
                parser,
                key_location,
                "A class constructor cannot be a generator.",
            );
        }
        if (modifiers.is_async) {
            return parser_module.fail(parser, key_location, "A class constructor cannot be async.");
        }
        if (class_state.has_constructor) {
            return parser_module.fail(
                parser,
                key_location,
                "A class can have only one constructor.",
            );
        }
        kind = .constructor;
        method_kind = .constructor;
        if (class_state.has_super_class) {
            method_kind = .derived_constructor;
        }
    }
    if (element.is_static and __is_key_named(parser, element, "prototype")) {
        return parser_module.fail(
            parser,
            key_location,
            "A static class element cannot be named `prototype`.",
        );
    }
    try __declare_private_name(gpa, parser, class_state, element, kind);
    if (parser.current.kind != .left_parenthesis and parser.current.kind != .less) {
        return parser_module.fail(parser, parser.current.location, "Expected `(` here.");
    }
    const properties_start = parser.parameter_properties.items.len;
    parser.reads_constructor_parameters = kind == .constructor;
    const parsed = try parse_functions.parse_method(
        gpa,
        parser,
        method_kind,
        modifiers.is_async,
        modifiers.is_generator,
        parser.current.location,
    );
    const value = parsed orelse {
        parser.parameter_properties.shrinkRetainingCapacity(properties_start);
        return null;
    };
    if (kind == .constructor) {
        class_state.has_constructor = true;
        class_state.parameter_fields = try parse_parameter_properties.build_constructor_parts(
            gpa,
            parser,
            properties_start,
            value,
        );
    }
    parser_module.node_pointer(parser, value).data.function_expression.source_start =
        element.method_start;
    return try parser_module.add_node(gpa, parser, element.location, .{
        .method_definition = .{
            .key = element.key,
            .value = value,
            .kind = kind,
            .is_computed = element.is_computed,
            .is_static = element.is_static,
        },
    });
}

//
// Parses the rest of the field `element`, an optional `!`, an optional type annotation, its
// optional initializer and the `;` or line break after it, checks it against `class_state` and
// returns its PropertyDefinition node. The `!` and the type are erased. The initializer is read
// like the body of a method that cannot name `arguments`.
//
pub fn __parse_class_element_field(
    gpa: Allocator,
    parser: *Parser,
    class_state: *ClassState,
    element: Element,
) ParseError!NodeIndex {
    assert(element.location.line >= 1);

    const key_location = syntax_tree.node_at(parser.tree, element.key).location;
    if (__is_key_named(parser, element, "constructor")) {
        return parser_module.fail(
            parser,
            key_location,
            "A class field cannot be named `constructor`.",
        );
    }
    if (element.is_static and __is_key_named(parser, element, "prototype")) {
        return parser_module.fail(
            parser,
            key_location,
            "A static class element cannot be named `prototype`.",
        );
    }
    try __declare_private_name(gpa, parser, class_state, element, .method);
    _ = try parser_module.eat(gpa, parser, .bang);
    if (parser.current.kind == .colon) {
        try parse_types.parse_type_annotation(gpa, parser);
    }
    var value: ?NodeIndex = null;
    if (try parser_module.eat(gpa, parser, .equal)) {
        const context: Context = .{
            .in_function = false,
            .is_async = false,
            .is_generator = false,
            .in_parameters = false,
            .allow_super_property = true,
            .allow_super_call = false,
            .allow_new_target = true,
            .forbids_arguments = true,
            .in_static_block = false,
            .in_iteration = false,
            .in_switch = false,
            .label_base = @intCast(parser.labels.items.len),
        };
        value = try parser_module.with_context(
            gpa,
            parser,
            context,
            __parse_class_element_field_initializer,
            .{},
        );
    }
    try parser_module.consume_semicolon(gpa, parser);
    return parser_module.add_node(gpa, parser, element.location, .{
        .property_definition = .{
            .key = element.key,
            .value = value,
            .is_computed = element.is_computed,
            .is_static = element.is_static,
        },
    });
}

//
// Parses a field's initializer for __parse_class_element_field, with the field's context in
// place, as an expression of its own: the locations of a shorthand initializer or an `await` or
// `yield` that the expression around the class noted do not reach into it.
//
pub fn __parse_class_element_field_initializer(
    gpa: Allocator,
    parser: *Parser,
) ParseError!NodeIndex {
    assert(parser.context.forbids_arguments);
    assert(!parser.context.in_function);

    const saved_cover_initializer = parser.cover_initializer_location;
    const saved_yield_or_await = parser.yield_or_await_location;
    const saved_await_name = parser.await_name_location;
    defer parser.cover_initializer_location = saved_cover_initializer;
    defer parser.yield_or_await_location = saved_yield_or_await;
    defer parser.await_name_location = saved_await_name;
    parser.cover_initializer_location = null;
    parser.yield_or_await_location = null;
    parser.await_name_location = null;

    return parse_operators.parse_assignment_expression(gpa, parser, true);
}

//
// Returns whether the name of `element` is `name`: an identifier or string literal with that
// value, not in square brackets, as the checks on `constructor` and `prototype` need.
//
pub fn __is_key_named(parser: *const Parser, element: Element, name: []const u8) bool {
    assert(name.len > 0);

    if (element.is_computed) {
        return false;
    }
    const key = syntax_tree.node_at(parser.tree, element.key);
    const reference = switch (key.data) {
        .identifier => |reference| reference,
        .string_literal => |reference| reference,
        else => return false,
    };
    return std.mem.eql(u8, syntax_tree.string_bytes(parser.tree, reference), name);
}

//
// Notes the private name of `element`, a method of `kind` or, with `kind` method, a field, in
// `class_state`, and reports it when the class already declares it, unless the two make one
// getter and one setter of the same staticness. An element whose name is not private is left
// alone.
//
pub fn __declare_private_name(
    gpa: Allocator,
    parser: *Parser,
    class_state: *ClassState,
    element: Element,
    kind: syntax_tree.MethodKind,
) ParseError!void {
    assert(kind != .constructor or !element.is_static);

    const key = syntax_tree.node_at(parser.tree, element.key);
    if (key.data != .private_identifier) {
        return;
    }
    const location = key.location;
    var use: PrivateNameUse = .complete;
    if (kind == .get) {
        use = .instance_getter;
        if (element.is_static) {
            use = .static_getter;
        }
    }
    if (kind == .set) {
        use = .instance_setter;
        if (element.is_static) {
            use = .static_setter;
        }
    }
    const context: StringReferenceContext = .{
        .tree = parser.tree,
    };
    const entry = try class_state.private_names.getOrPutContext(
        gpa,
        key.data.private_identifier,
        context,
    );
    if (!entry.found_existing) {
        entry.value_ptr.* = use;
        return;
    }
    const previous = entry.value_ptr.*;
    const is_pair = (previous == .instance_getter and use == .instance_setter) or
        (previous == .instance_setter and use == .instance_getter) or
        (previous == .static_getter and use == .static_setter) or
        (previous == .static_setter and use == .static_getter);
    if (!is_pair) {
        return parser_module.fail(
            parser,
            location,
            "A class cannot declare the same private name twice.",
        );
    }
    entry.value_ptr.* = .complete;
}

//
// Parses a class static block, with the current token at the `{` after `static` at `location`,
// and returns its StaticBlock node. Its statements run like a method's body, with no
// `arguments`, `await`, `yield` or `return`, in a scope of their own.
//
pub fn parse_static_block(
    gpa: Allocator,
    parser: *Parser,
    location: SourceLocation,
) ParseError!NodeIndex {
    assert(parser.current.kind == .left_brace);

    const context: Context = .{
        .in_function = false,
        .is_async = false,
        .is_generator = false,
        .in_parameters = false,
        .allow_super_property = true,
        .allow_super_call = false,
        .allow_new_target = true,
        .forbids_arguments = true,
        .in_static_block = true,
        .in_iteration = false,
        .in_switch = false,
        .label_base = @intCast(parser.labels.items.len),
    };
    const body = try parser_module.with_context(
        gpa,
        parser,
        context,
        __parse_static_block_statements,
        .{},
    );
    return parser_module.add_node(gpa, parser, location, .{ .static_block = body });
}

//
// Parses the statements of a static block for parse_static_block, from the `{` to past the `}`,
// with the block's context in place.
//
pub fn __parse_static_block_statements(gpa: Allocator, parser: *Parser) ParseError!NodeList {
    assert(parser.context.in_static_block);
    assert(parser.current.kind == .left_brace);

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
    try parse_scopes.enter_scope(gpa, parser, .static_block);
    const start = parser_module.begin_list(parser);
    while (parser.current.kind != .right_brace) {
        if (parser.current.kind == .end_of_file) {
            return parser_module.fail(
                parser,
                parser.current.location,
                "Expected `}` to end the static block.",
            );
        }
        const statement = try parse_statements.parse_statement_list_item(gpa, parser);
        try parser_module.push_list_item(gpa, parser, statement);
    }
    const statements = try parser_module.finish_list(gpa, parser, start);
    try parse_scopes.exit_scope(gpa, parser);
    try parser_module.advance(gpa, parser);
    return statements;
}

//
// One step of check_private_names' walk over a tree: visit a node, enter the body of a class,
// whose private names its elements can use, or leave it.
//
pub const WalkStep = union(enum) {
    //
    // Check the node and walk its children.
    //
    visit: NodeIndex,

    //
    // Add the private names that the elements of this class node declare.
    //
    enter_class: NodeIndex,

    //
    // Take back the private names declared after the first this many, which were in scope when
    // the class was reached.
    //
    leave_class: u32,
};

//
// The private names the classes around a step of the walk declare: how many declarations of each
// name are in scope, and every declaration in order, so leaving a class takes back its own.
//
pub const DeclaredPrivateNames = struct {
    //
    // How many declarations of each name are in scope.
    //
    counts: std.HashMapUnmanaged(
        StringReference,
        u32,
        StringReferenceContext,
        std.hash_map.default_max_load_percentage,
    ),

    //
    // Every declaration in scope, outermost class first.
    //
    names: std.ArrayList(StringReference),
};

//
// Reports the first private name that the item at `root` uses where no class around the use
// declares it, as `this.#x` or `#x in object`, because ECMAScript makes that an early error of the
// whole module. The walk covers the item's tree once, and only when the tree holds a private name
// at all. The parser calls it after each top-level item.
//
pub fn check_private_names(gpa: Allocator, parser: *Parser, root: NodeIndex) ParseError!void {
    const tree = parser.tree;
    assert(root < tree.nodes.items.len);

    var has_private_name = false;
    for (tree.nodes.items) |node| {
        if (node.data == .private_identifier) {
            has_private_name = true;
            break;
        }
    }
    if (!has_private_name) {
        return;
    }
    const context: StringReferenceContext = .{
        .tree = tree,
    };
    var declared: DeclaredPrivateNames = .{
        .counts = .empty,
        .names = .empty,
    };
    defer declared.counts.deinit(gpa);
    defer declared.names.deinit(gpa);

    var stack: std.ArrayList(WalkStep) = .empty;
    defer stack.deinit(gpa);

    try stack.append(gpa, .{ .visit = root });
    while (stack.pop()) |step| {
        switch (step) {
            .visit => |index| {
                const node = syntax_tree.node_at(tree, index);
                if (node.data == .private_identifier) {
                    const name = node.data.private_identifier;
                    if (declared.counts.getContext(name, context) == null) {
                        return parser_module.fail(
                            parser,
                            node.location,
                            "This private name is not declared by a class around it.",
                        );
                    }
                    continue;
                }
                const names_count: u32 = @intCast(declared.names.items.len);
                try __check_private_names_push_children(gpa, &stack, tree, index, names_count);
            },
            .enter_class => |index| {
                try __check_private_names_enter_class(gpa, &declared, tree, index);
            },
            .leave_class => |names_count| {
                __check_private_names_leave_class(&declared, tree, names_count);
            },
        }
    }
    assert(declared.names.items.len == 0);
}

//
// Pushes the steps that walk the children of the node at `index` onto `stack`, last child first,
// so they are visited in source order. A class walks its `extends` expression, where its own
// private names are not in scope, then enters its body and finally leaves it, keeping the first
// `names_count` names, those in scope where the class stands. The private name that names a
// method or field is a declaration, not a use, so it is not visited.
//
pub fn __check_private_names_push_children(
    gpa: Allocator,
    stack: *std.ArrayList(WalkStep),
    tree: *const Tree,
    index: NodeIndex,
    names_count: u32,
) Allocator.Error!void {
    const node = syntax_tree.node_at(tree, index);
    switch (node.data) {
        .class_declaration, .class_expression => |class| {
            try stack.append(gpa, .{ .leave_class = names_count });
            try __push_list(gpa, stack, tree, class.body);
            try stack.append(gpa, .{ .enter_class = index });
            if (class.super_class) |super_class| {
                try stack.append(gpa, .{ .visit = super_class });
            }
        },
        .method_definition => |method| {
            try stack.append(gpa, .{ .visit = method.value });
            if (syntax_tree.node_at(tree, method.key).data != .private_identifier) {
                try stack.append(gpa, .{ .visit = method.key });
            }
        },
        .property_definition => |property| {
            if (property.value) |value| {
                try stack.append(gpa, .{ .visit = value });
            }
            if (syntax_tree.node_at(tree, property.key).data != .private_identifier) {
                try stack.append(gpa, .{ .visit = property.key });
            }
        },
        inline else => |payload| {
            try __push_children(gpa, stack, tree, payload);
        },
    }
}

//
// Pushes a visit of every node that `value`, a node's data or one of its fields, refers to: a
// NodeIndex, an optional one, a NodeList or a struct of them, last first. Names, flags, kinds and
// locations refer to no node. Every NodeIndex-sized integer in the node types is a NodeIndex, so
// an integer field is taken as one, except the source_start and source_end byte offsets.
//
pub fn __push_children(
    gpa: Allocator,
    stack: *std.ArrayList(WalkStep),
    tree: *const Tree,
    value: anytype,
) Allocator.Error!void {
    const T = @TypeOf(value);
    if (T == NodeIndex) {
        try stack.append(gpa, .{ .visit = value });
        return;
    }
    if (T == ?NodeIndex) {
        if (value) |index| {
            try stack.append(gpa, .{ .visit = index });
        }
        return;
    }
    if (T == NodeList) {
        try __push_list(gpa, stack, tree, value);
        return;
    }
    const is_leaf = T == void or T == bool or T == StringReference or T == ?StringReference or
        T == SourceLocation;
    if (is_leaf) {
        return;
    }
    switch (@typeInfo(T)) {
        .@"enum" => {},
        .@"struct" => |info| {
            comptime var field_index = info.fields.len;
            inline while (field_index > 0) {
                field_index -= 1;
                // The byte offsets of a function's or class's source text are no nodes.
                const name = info.fields[field_index].name;
                if (comptime std.mem.startsWith(u8, name, "source_")) {
                    continue;
                }
                const field = @field(value, name);
                try __push_children(gpa, stack, tree, field);
            }
        },
        else => @compileError("A node field of an unknown type: " ++ @typeName(T)),
    }
}

//
// Pushes a visit of every node in `list`, last first.
//
pub fn __push_list(
    gpa: Allocator,
    stack: *std.ArrayList(WalkStep),
    tree: *const Tree,
    list: NodeList,
) Allocator.Error!void {
    const items = syntax_tree.node_list_items(tree, list);
    var index = items.len;
    while (index > 0) {
        index -= 1;
        try stack.append(gpa, .{ .visit = items[index] });
    }
}

//
// Adds the private names that the elements of the class at `index` declare to `declared`, so the
// uses in its body and in the classes inside it find them.
//
pub fn __check_private_names_enter_class(
    gpa: Allocator,
    declared: *DeclaredPrivateNames,
    tree: *const Tree,
    index: NodeIndex,
) Allocator.Error!void {
    const context: StringReferenceContext = .{
        .tree = tree,
    };
    const class = switch (syntax_tree.node_at(tree, index).data) {
        .class_declaration, .class_expression => |class| class,
        else => unreachable,
    };
    for (syntax_tree.node_list_items(tree, class.body)) |element| {
        const key = switch (syntax_tree.node_at(tree, element).data) {
            .method_definition => |method| method.key,
            .property_definition => |property| property.key,
            else => continue,
        };
        const key_node = syntax_tree.node_at(tree, key);
        if (key_node.data != .private_identifier) {
            continue;
        }
        const name = key_node.data.private_identifier;
        try declared.names.append(gpa, name);
        const entry = try declared.counts.getOrPutContext(gpa, name, context);
        if (!entry.found_existing) {
            entry.value_ptr.* = 0;
        }
        entry.value_ptr.* += 1;
    }
}

//
// Takes the private names declared after the first `names_count` out of `declared`, as the walk
// leaves the class that declared them.
//
pub fn __check_private_names_leave_class(
    declared: *DeclaredPrivateNames,
    tree: *const Tree,
    names_count: u32,
) void {
    assert(names_count <= declared.names.items.len);

    const context: StringReferenceContext = .{
        .tree = tree,
    };
    while (declared.names.items.len > names_count) {
        const name = declared.names.pop().?;
        const count = declared.counts.getPtrContext(name, context).?;
        assert(count.* > 0);
        count.* -= 1;
        if (count.* == 0) {
            const is_removed = declared.counts.removeContext(name, context);
            assert(is_removed);
        }
    }
}

test {
    _ = @import("ts-parse-classes.test.zig");
}
