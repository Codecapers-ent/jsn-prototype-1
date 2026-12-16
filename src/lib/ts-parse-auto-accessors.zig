//
// Reads TypeScript's auto-accessors, `accessor name = value;` in a class, and builds the
// JavaScript TypeScript emits for one when it targets ES2022: a private field that holds the
// value and a getter and a setter of the name that read and write it.
//
//     #name_accessor_storage = value;
//     get name() { return this.#name_accessor_storage; }
//     set name(value) { this.#name_accessor_storage = value; }
//
// A static auto-accessor reads and writes the field through the class's name, `C.#...`, so a
// subclass that inherits it still reaches the class's own field. The field's name is chosen once
// the class body is read, so it can avoid every private name the body uses, as TypeScript does.
// It is part of the TypeScript parser that ts-parser.zig describes.
//

const std = @import("std");
const build_nodes = @import("ts-build-nodes.zig");
const parse_classes = @import("ts-parse-classes.zig");
const parse_primary = @import("ts-parse-primary.zig");
const parse_types = @import("ts-parse-types.zig");
const parser_module = @import("ts-parser.zig");
const syntax_tree = @import("syntax-tree.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const ClassState = parse_classes.ClassState;
const Element = parse_classes.Element;
const NodeIndex = syntax_tree.NodeIndex;
const ParseError = parser_module.ParseError;
const Parser = parser_module.Parser;
const StringReference = syntax_tree.StringReference;

//
// An auto-accessor of the class being read whose field has no name yet: the name the field's
// name starts from and the PrivateIdentifier nodes of the field, the getter and the setter that
// name_storage fills in.
//
pub const AutoAccessor = struct {
    //
    // The accessor's name for an identifier or private name, or a name made up for any other.
    //
    base: StringReference,

    //
    // The field's key, and the `#...` of the getter's and the setter's member expressions.
    //
    storage_names: [3]NodeIndex,
};

//
// The three nodes an auto-accessor becomes, in the order they go in the class body.
//
pub const AutoAccessorParts = struct {
    storage: NodeIndex,
    getter: NodeIndex,
    setter: NodeIndex,
};

//
// Returns whether the current token is `accessor` as a modifier: the word with no escape,
// followed on its line by a class element name.
//
pub fn is_auto_accessor_start(gpa: Allocator, parser: *Parser) ParseError!bool {
    if (!parse_types.is_contextual_word(&parser.current, "accessor")) {
        return false;
    }
    const next = try parser_module.peek(gpa, parser);
    const is_name = switch (next.kind) {
        .identifier,
        .private_name,
        .string_literal,
        .numeric_literal,
        .bigint_literal,
        .left_bracket,
        => true,
        else => false,
    };
    assert(parser.current.kind == .identifier);
    return is_name and !next.newline_before;
}

//
// Parses an auto-accessor for parse_class_element, with the current token at `accessor` and
// `element` holding where it starts and whether it is static, and returns the field, getter and
// setter it becomes, or null for one that `abstract` or `declare` erases (`is_erased`). The name
// is read like a field's, and the rest of it by the field's own rule, so it takes a `!`, a type
// and an initializer. A computed name must be a literal, since the getter and the setter each
// need it.
//
pub fn parse_auto_accessor(
    gpa: Allocator,
    parser: *Parser,
    class_state: *ClassState,
    element_start: Element,
    is_erased: bool,
) ParseError!?AutoAccessorParts {
    assert(parse_types.is_contextual_word(&parser.current, "accessor"));

    try parser_module.advance(gpa, parser);
    var element = element_start;
    const name_location = parser.current.location;
    if (parser.current.kind == .private_name) {
        element.key = try parse_classes.__parse_class_element_private_name(gpa, parser);
        element.is_computed = false;
    } else {
        const property_name = try parse_primary.parse_property_name(gpa, parser);
        element.key = property_name.key;
        element.is_computed = property_name.is_computed;
    }
    _ = try parser_module.eat(gpa, parser, .question);
    if (parser.current.kind == .left_parenthesis or parser.current.kind == .less) {
        return parser_module.fail(
            parser,
            parser.current.location,
            "An auto-accessor cannot have parameters.",
        );
    }
    const key = syntax_tree.node_at(parser.tree, element.key);
    if (element.is_computed and !is_literal(key.data)) {
        return parser_module.fail(
            parser,
            name_location,
            "An auto-accessor's computed name must be a string or number literal here.",
        );
    }
    if (element.is_static and class_state.name == null and !is_erased) {
        return parser_module.fail(
            parser,
            element.location,
            "A static auto-accessor needs a class with a name here.",
        );
    }
    const field = try parse_classes.__parse_class_element_field(gpa, parser, class_state, element);
    if (is_erased) {
        return null;
    }
    return try build_auto_accessor(gpa, parser, class_state, element, field);
}

//
// Returns whether `data`, a computed name's expression, is a literal that reads the same each
// time it runs, so the getter and the setter can each have it.
//
pub fn is_literal(data: syntax_tree.Data) bool {
    return switch (data) {
        .string_literal, .numeric_literal, .bigint_literal => true,
        else => false,
    };
}

//
// Builds what the auto-accessor `element` emits from `field`, its PropertyDefinition: the field
// gets a private name for its key, which name_storage fills in, and a getter and a setter of the
// accessor's name read and write it. Notes the accessor in `class_state`.
//
pub fn build_auto_accessor(
    gpa: Allocator,
    parser: *Parser,
    class_state: *ClassState,
    element: Element,
    field: NodeIndex,
) ParseError!AutoAccessorParts {
    assert(syntax_tree.node_at(parser.tree, field).data == .property_definition);
    assert(element.key < parser.tree.nodes.items.len);

    const location = element.location;
    const base = try __build_auto_accessor_base(gpa, parser, element);
    const storage_key = try parser_module.add_node(gpa, parser, location, .{
        .private_identifier = base,
    });
    const definition = &parser_module.node_pointer(parser, field).data.property_definition;
    definition.key = storage_key;
    definition.is_computed = false;

    const getter_object = try __build_auto_accessor_object(gpa, parser, class_state, element);
    const getter_name = try parser_module.add_node(gpa, parser, location, .{
        .private_identifier = base,
    });
    const getter_member = try __build_auto_accessor_member(gpa, parser, getter_object, getter_name);
    const returned = try parser_module.add_node(gpa, parser, location, .{
        .return_statement = getter_member,
    });
    const getter = try __build_auto_accessor_method(gpa, parser, element, element.key, .{
        .kind = .get,
        .parameters = &.{},
        .statements = &.{returned},
    });

    const value_name = try syntax_tree.add_string(gpa, parser.tree, "value");
    const setter_object = try __build_auto_accessor_object(gpa, parser, class_state, element);
    const setter_name = try parser_module.add_node(gpa, parser, location, .{
        .private_identifier = base,
    });
    const setter_member = try __build_auto_accessor_member(gpa, parser, setter_object, setter_name);
    const value = try build_nodes.build_identifier(gpa, parser, location, value_name);
    const assignment = try build_nodes.build_assignment(
        gpa,
        parser,
        location,
        setter_member,
        value,
    );
    const statement = try build_nodes.build_expression_statement(
        gpa,
        parser,
        location,
        assignment,
    );
    const key_data = syntax_tree.node_at(parser.tree, element.key).data;
    const setter_key = try parser_module.add_node(gpa, parser, location, key_data);
    const parameter = try build_nodes.build_identifier(gpa, parser, location, value_name);
    const setter = try __build_auto_accessor_method(gpa, parser, element, setter_key, .{
        .kind = .set,
        .parameters = &.{parameter},
        .statements = &.{statement},
    });

    try class_state.auto_accessors.append(gpa, .{
        .base = base,
        .storage_names = .{ storage_key, getter_name, setter_name },
    });
    return .{
        .storage = field,
        .getter = getter,
        .setter = setter,
    };
}

//
// Returns the name an auto-accessor's field is named from: the accessor's own name when it is an
// identifier or a private name, or else `_a`, `_b` and on, counted over the module, as TypeScript
// names it.
//
pub fn __build_auto_accessor_base(
    gpa: Allocator,
    parser: *Parser,
    element: Element,
) ParseError!StringReference {
    assert(element.key < parser.tree.nodes.items.len);

    const key = syntax_tree.node_at(parser.tree, element.key).data;
    if (!element.is_computed) {
        switch (key) {
            .identifier => |name| return name,
            .private_identifier => |name| return name,
            else => {},
        }
    }
    var buffer: [16]u8 = undefined;
    const count = parser.auto_accessor_count;
    parser.auto_accessor_count += 1;
    var made: []const u8 = undefined;
    if (count < 26) {
        buffer[0] = '_';
        buffer[1] = 'a' + @as(u8, @intCast(count));
        made = buffer[0..2];
    } else {
        made = std.fmt.bufPrint(&buffer, "_{d}", .{count - 26}) catch unreachable;
    }
    assert(made.len >= 2);
    return syntax_tree.add_string(gpa, parser.tree, made);
}

//
// Builds what an auto-accessor's getter or setter reads its field on: `this`, or the class's name
// for a static one.
//
pub fn __build_auto_accessor_object(
    gpa: Allocator,
    parser: *Parser,
    class_state: *const ClassState,
    element: Element,
) ParseError!NodeIndex {
    assert(!element.is_static or class_state.name != null);

    if (element.is_static) {
        const name = class_state.name.?;
        return build_nodes.build_identifier(gpa, parser, element.location, name);
    }
    return parser_module.add_node(gpa, parser, element.location, .this_expression);
}

//
// Builds `object.#name`, with `name` the PrivateIdentifier node of the field's name.
//
pub fn __build_auto_accessor_member(
    gpa: Allocator,
    parser: *Parser,
    object: NodeIndex,
    name: NodeIndex,
) ParseError!NodeIndex {
    assert(object < parser.tree.nodes.items.len);
    assert(syntax_tree.node_at(parser.tree, name).data == .private_identifier);

    const location = syntax_tree.node_at(parser.tree, name).location;
    return parser_module.add_node(gpa, parser, location, .{
        .member_expression = .{
            .object = object,
            .property = name,
            .is_computed = false,
            .is_optional = false,
        },
    });
}

//
// What one of an auto-accessor's methods is beyond its key.
//
pub const AccessorMethod = struct {
    //
    // A getter or a setter.
    //
    kind: syntax_tree.MethodKind,

    //
    // The parameters, none for a getter and one for a setter.
    //
    parameters: []const NodeIndex,

    //
    // The statements of the body.
    //
    statements: []const NodeIndex,
};

//
// Builds the getter or setter `method` of `key` for `element`.
//
pub fn __build_auto_accessor_method(
    gpa: Allocator,
    parser: *Parser,
    element: Element,
    key: NodeIndex,
    method: AccessorMethod,
) ParseError!NodeIndex {
    assert(method.kind == .get or method.kind == .set);
    assert(method.statements.len > 0);

    const location = element.location;
    const parameters = try __build_list(gpa, parser, method.parameters);
    const body_statements = try __build_list(gpa, parser, method.statements);
    const body = try parser_module.add_node(gpa, parser, location, .{
        .block_statement = body_statements,
    });
    const function = try parser_module.add_node(gpa, parser, location, .{
        .function_expression = .{
            .id = null,
            .params = parameters,
            .body = body,
            .is_async = false,
            .is_generator = false,
        },
    });
    return parser_module.add_node(gpa, parser, location, .{
        .method_definition = .{
            .key = key,
            .value = function,
            .kind = method.kind,
            .is_computed = element.is_computed,
            .is_static = element.is_static,
        },
    });
}

//
// Puts `items` in a list in the tree and returns it.
//
pub fn __build_list(
    gpa: Allocator,
    parser: *Parser,
    items: []const NodeIndex,
) ParseError!syntax_tree.NodeList {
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
// Names the fields of the auto-accessors the class being read noted in `class_state`, once its
// body is read: `#name_accessor_storage`, or `#name_1_accessor_storage` and on when the body
// uses that name already, in a node from `nodes_start` on, as TypeScript names them. A nested
// class's fields are named already, so the names avoid them too.
//
pub fn name_storage(
    gpa: Allocator,
    parser: *Parser,
    class_state: *const ClassState,
    nodes_start: usize,
) ParseError!void {
    assert(nodes_start <= parser.tree.nodes.items.len);

    for (class_state.auto_accessors.items, 0..) |accessor, index| {
        const base = syntax_tree.string_bytes(parser.tree, accessor.base);
        var buffer: std.ArrayList(u8) = .empty;
        defer buffer.deinit(gpa);
        var suffix: u32 = 0;
        while (true) : (suffix += 1) {
            buffer.clearRetainingCapacity();
            try buffer.appendSlice(gpa, base);
            if (suffix > 0) {
                try buffer.print(gpa, "_{d}", .{suffix});
            }
            try buffer.appendSlice(gpa, "_accessor_storage");
            const is_used = __name_storage_is_used(
                parser,
                class_state.auto_accessors.items[index..],
                nodes_start,
                buffer.items,
            );
            if (!is_used) {
                break;
            }
        }
        const name = try syntax_tree.add_string(gpa, parser.tree, buffer.items);
        for (accessor.storage_names) |node| {
            parser_module.node_pointer(parser, node).data.private_identifier = name;
        }
    }
    assert(class_state.auto_accessors.items.len == 0 or nodes_start < parser.tree.nodes.items.len);
}

//
// Returns whether a PrivateIdentifier node from `nodes_start` on, other than those of `unnamed`,
// the auto-accessors whose fields have no name yet, is named `name`.
//
pub fn __name_storage_is_used(
    parser: *const Parser,
    unnamed: []const AutoAccessor,
    nodes_start: usize,
    name: []const u8,
) bool {
    assert(nodes_start <= parser.tree.nodes.items.len);
    assert(name.len > 0);

    for (parser.tree.nodes.items[nodes_start..], nodes_start..) |node, index| {
        const reference = switch (node.data) {
            .private_identifier => |reference| reference,
            else => continue,
        };
        if (__is_unnamed_storage(unnamed, @intCast(index))) {
            continue;
        }
        if (std.mem.eql(u8, syntax_tree.string_bytes(parser.tree, reference), name)) {
            return true;
        }
    }
    return false;
}

//
// Returns whether `index` is the node of a field name of one of `unnamed`.
//
pub fn __is_unnamed_storage(unnamed: []const AutoAccessor, index: NodeIndex) bool {
    for (unnamed) |accessor| {
        for (accessor.storage_names) |node| {
            if (node == index) {
                return true;
            }
        }
    }
    return false;
}

test {
    _ = @import("ts-parse-auto-accessors.test.zig");
}
