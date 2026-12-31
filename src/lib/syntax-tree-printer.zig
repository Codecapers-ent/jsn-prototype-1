//
// Prints the syntax tree of a module in the format docs/language.md gives in "Printing the syntax
// tree", for `jsn --parse`: one line per node, indented two spaces deeper than its parent, with
// the fields of each node in the order acorn gives them, so the output can be compared byte for
// byte with acorn's tree. It prints each top-level item as soon as the parser has read it and
// clears the tree before the next one, so memory stays at the size of the largest item. It walks
// the tree with its own stack of tasks rather than by recursion, so a deep tree, such as a long
// chain of `+`, cannot run the native stack out.
//

const std = @import("std");
const diagnostic_module = @import("diagnostic.zig");
const parser_module = @import("parser.zig");
const syntax_tree = @import("syntax-tree.zig");
const tokenizer_module = @import("tokenizer.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const Diagnostic = diagnostic_module.Diagnostic;
const SourceLocation = diagnostic_module.SourceLocation;
const Node = syntax_tree.Node;
const NodeIndex = syntax_tree.NodeIndex;
const NodeList = syntax_tree.NodeList;
const StringReference = syntax_tree.StringReference;
const Tree = syntax_tree.Tree;
const Writer = std.Io.Writer;

//
// One step of printing a tree, on the stack print_node works through. Printing a node pushes the
// steps for its children in reverse order, so they come off the stack in the order acorn gives
// its fields.
//
pub const PrintTask = union(enum) {
    //
    // Prints one node's line, then pushes the steps for its children.
    //
    node: NodeTask,

    //
    // Prints the line that names a list field, then the steps for its items.
    //
    list: ListTask,

    //
    // Prints the items of a list from `position` on: the item at `position` first, then the rest.
    //
    list_items: ListItemsTask,

    //
    // Prints the ClassBody node that ESTree wraps a class's elements in, then its elements.
    //
    class_body: ClassBodyTask,
};

//
// A node to print, the field it is in and how deep.
//
pub const NodeTask = struct {
    //
    // The node.
    //
    index: NodeIndex,

    //
    // The name of the field the node is in, printed before it, or null for an item of a list.
    //
    field: ?[]const u8,

    //
    // How many levels of indentation the line has.
    //
    depth: u32,
};

//
// A list field to print: its name on a line of its own, then its items one level deeper.
//
pub const ListTask = struct {
    //
    // The name of the field.
    //
    field: []const u8,

    //
    // The items, at least one.
    //
    list: NodeList,

    //
    // How many levels of indentation the field's line has.
    //
    depth: u32,
};

//
// The items of a list still to print.
//
pub const ListItemsTask = struct {
    //
    // The whole list.
    //
    list: NodeList,

    //
    // The position in the list of the next item to print.
    //
    position: u32,

    //
    // How many levels of indentation each item's line has.
    //
    depth: u32,
};

//
// A class body to print, in the field `body` of its class.
//
pub const ClassBodyTask = struct {
    //
    // The class's elements.
    //
    elements: NodeList,

    //
    // How many levels of indentation the ClassBody line has.
    //
    depth: u32,
};

//
// One child of a node, in the order acorn gives its fields, as node_children returns them.
//
pub const Child = union(enum) {
    //
    // A field that holds one node, or null when the node leaves it out.
    //
    node: ChildNode,

    //
    // A field that holds a list of nodes.
    //
    list: ChildList,

    //
    // The `body` field of a class, which ESTree wraps in a ClassBody node.
    //
    class_body: NodeList,
};

//
// A field that holds one node.
//
pub const ChildNode = struct {
    //
    // The name of the field.
    //
    field: []const u8,

    //
    // The node, or null when the field is empty, which prints no line.
    //
    index: ?NodeIndex,
};

//
// A field that holds a list of nodes.
//
pub const ChildList = struct {
    //
    // The name of the field.
    //
    field: []const u8,

    //
    // The nodes, which print no line when there are none.
    //
    list: NodeList,
};

//
// The most children a node type has: ForStatement and ExportNamedDeclaration have four fields of
// nodes.
//
pub const children_max = 4;

//
// Parses the module `reader` reads and prints its syntax tree to `writer`: `Program`, then each
// top-level item under `body:` as soon as the parser has read it, so the items before a syntax
// error are printed when the error is returned. On a syntax error the parser fills in
// `diagnostic`. The caller flushes `writer`.
//
pub fn print_module(
    gpa: Allocator,
    reader: *std.Io.Reader,
    writer: *Writer,
    diagnostic: *Diagnostic,
) (parser_module.ParseError || Writer.Error)!void {
    try writer.writeAll("Program\n");

    var tokenizer: tokenizer_module.Tokenizer = undefined;
    tokenizer_module.init_tokenizer(&tokenizer, reader);
    defer tokenizer_module.deinit_tokenizer(gpa, &tokenizer);

    var tree: Tree = undefined;
    syntax_tree.init_tree(&tree);
    defer syntax_tree.deinit_tree(gpa, &tree);

    var tasks: std.ArrayList(PrintTask) = .empty;
    defer tasks.deinit(gpa);

    //
    // The listener has no state, but its context must point somewhere.
    //
    var listener_context: u8 = 0;
    var parser: parser_module.Parser = undefined;
    try parser_module.init_parser(gpa, &parser, &tokenizer, &tree, diagnostic, .{
        .context = &listener_context,
        .on_module_request = __print_module_on_module_request,
    });
    defer parser_module.deinit_parser(gpa, &parser);

    var item_count: u64 = 0;
    while (try parser_module.parse_module_item(gpa, &parser)) |item| {
        if (item_count == 0) {
            try writer.writeAll("  body:\n");
        }
        try print_node(gpa, writer, &tree, &tasks, item, 2);
        syntax_tree.clear_tree(&tree);
        item_count += 1;
    }
    assert(tasks.items.len == 0);
    assert(tree.nodes.items.len == 0);
}

//
// Takes no note of a module specifier, because printing the tree loads no other module. It is
// the module request listener print_module gives the parser.
//
pub fn __print_module_on_module_request(
    context: *anyopaque,
    gpa: Allocator,
    specifier: []const u8,
    attributes: []const syntax_tree.RequestAttribute,
    location: SourceLocation,
) Allocator.Error!void {
    _ = context;
    _ = gpa;
    _ = specifier;
    _ = attributes;
    assert(location.line >= 1);
    assert(location.column >= 1);
}

//
// Prints the node at `index` of `tree` and every node under it to `writer`, the node's line
// indented `depth` levels and with no field name, as an item of a list. `tasks` is the stack of
// steps, empty before and after, which the caller keeps so its memory is reused from one item to
// the next.
//
pub fn print_node(
    gpa: Allocator,
    writer: *Writer,
    tree: *const Tree,
    tasks: *std.ArrayList(PrintTask),
    index: NodeIndex,
    depth: u32,
) (Allocator.Error || Writer.Error)!void {
    assert(tasks.items.len == 0);
    assert(index < tree.nodes.items.len);

    //
    // A failed write leaves steps on the stack, which the next call must not see.
    //
    errdefer tasks.clearRetainingCapacity();
    try tasks.append(gpa, .{
        .node = .{
            .index = index,
            .field = null,
            .depth = depth,
        },
    });
    while (tasks.pop()) |task| {
        switch (task) {
            .node => |node_task| {
                try __print_node_line(writer, tree, node_task);
                try __print_node_push_children(gpa, tree, tasks, node_task);
            },
            .list => |list_task| {
                assert(list_task.list.count > 0);
                try print_indentation(writer, list_task.depth);
                try writer.writeAll(list_task.field);
                try writer.writeAll(":\n");
                try tasks.append(gpa, .{
                    .list_items = .{
                        .list = list_task.list,
                        .position = 0,
                        .depth = list_task.depth + 1,
                    },
                });
            },
            .list_items => |items_task| {
                assert(items_task.position < items_task.list.count);
                const items = syntax_tree.node_list_items(tree, items_task.list);
                if (items_task.position + 1 < items_task.list.count) {
                    try tasks.append(gpa, .{
                        .list_items = .{
                            .list = items_task.list,
                            .position = items_task.position + 1,
                            .depth = items_task.depth,
                        },
                    });
                }
                try tasks.append(gpa, .{
                    .node = .{
                        .index = items[items_task.position],
                        .field = null,
                        .depth = items_task.depth,
                    },
                });
            },
            .class_body => |class_body_task| {
                try print_indentation(writer, class_body_task.depth);
                try writer.writeAll("body: ClassBody\n");
                if (class_body_task.elements.count > 0) {
                    try tasks.append(gpa, .{
                        .list = .{
                            .field = "body",
                            .list = class_body_task.elements,
                            .depth = class_body_task.depth + 1,
                        },
                    });
                }
            },
        }
    }
    assert(tasks.items.len == 0);
}

//
// Prints the line of one node: its indentation, its field name, its type and its flags and
// values.
//
pub fn __print_node_line(
    writer: *Writer,
    tree: *const Tree,
    node_task: NodeTask,
) Writer.Error!void {
    try print_indentation(writer, node_task.depth);
    if (node_task.field) |field| {
        assert(field.len > 0);
        try writer.writeAll(field);
        try writer.writeAll(": ");
    }
    try print_node_head(writer, tree, syntax_tree.node_at(tree, node_task.index));
    try writer.writeByte('\n');
}

//
// Pushes the steps that print the children of the node of `node_task`, last child first, so
// they come off the stack in order. An empty field pushes no step.
//
pub fn __print_node_push_children(
    gpa: Allocator,
    tree: *const Tree,
    tasks: *std.ArrayList(PrintTask),
    node_task: NodeTask,
) Allocator.Error!void {
    var children_buffer: [children_max]Child = undefined;
    const children = node_children(syntax_tree.node_at(tree, node_task.index), &children_buffer);
    assert(children.len <= children_max);

    const child_depth = node_task.depth + 1;
    var position = children.len;
    while (position > 0) {
        position -= 1;
        switch (children[position]) {
            .node => |child| {
                if (child.index) |child_index| {
                    try tasks.append(gpa, .{
                        .node = .{
                            .index = child_index,
                            .field = child.field,
                            .depth = child_depth,
                        },
                    });
                }
            },
            .list => |child| {
                if (child.list.count > 0) {
                    try tasks.append(gpa, .{
                        .list = .{
                            .field = child.field,
                            .list = child.list,
                            .depth = child_depth,
                        },
                    });
                }
            },
            .class_body => |elements| {
                try tasks.append(gpa, .{
                    .class_body = .{
                        .elements = elements,
                        .depth = child_depth,
                    },
                });
            },
        }
    }
    assert(tasks.items.len <= tasks.capacity);
}

//
// Prints `depth` levels of indentation, two spaces each.
//
pub fn print_indentation(writer: *Writer, depth: u32) Writer.Error!void {
    assert(depth < std.math.maxInt(u32));

    try writer.splatBytesAll("  ", depth);
}

//
// Prints what a node's line holds after the field name: the node type, then its name or value,
// then its flags and values in acorn's order of fields, such as `MemberExpression computed` or
// `UnaryExpression operator=- prefix`. An array hole prints `null`, as acorn's null in the list of
// elements.
//
pub fn print_node_head(writer: *Writer, tree: *const Tree, node: *const Node) Writer.Error!void {
    assert(node.location.line >= 1);

    switch (node.data) {
        .identifier => |name| {
            try writer.writeAll("Identifier ");
            try writer.writeAll(syntax_tree.string_bytes(tree, name));
        },
        .private_identifier => |name| {
            try writer.writeAll("PrivateIdentifier ");
            try writer.writeAll(syntax_tree.string_bytes(tree, name));
        },
        .string_literal => |value| {
            try writer.writeAll("Literal ");
            try print_json_string(writer, syntax_tree.string_bytes(tree, value));
        },
        .numeric_literal, .bigint_literal, .regular_expression_literal => |raw| {
            try writer.writeAll("Literal ");
            try writer.writeAll(syntax_tree.string_bytes(tree, raw));
        },
        .boolean_literal => |value| {
            if (value) {
                try writer.writeAll("Literal true");
            } else {
                try writer.writeAll("Literal false");
            }
        },
        .null_literal => try writer.writeAll("Literal null"),
        .this_expression => try writer.writeAll("ThisExpression"),
        .super => try writer.writeAll("Super"),
        .array_expression => try writer.writeAll("ArrayExpression"),
        .object_expression => try writer.writeAll("ObjectExpression"),
        .property => |property| {
            try writer.writeAll("Property");
            try print_flag(writer, "method", property.is_method);
            try print_flag(writer, "shorthand", property.is_shorthand);
            try print_flag(writer, "computed", property.is_computed);
            try writer.writeAll(" kind=");
            try writer.writeAll(@tagName(property.kind));
        },
        .function_expression => |function| {
            try writer.writeAll("FunctionExpression");
            try print_flag(writer, "generator", function.is_generator);
            try print_flag(writer, "async", function.is_async);
        },
        .arrow_function_expression => |arrow| {
            try writer.writeAll("ArrowFunctionExpression");
            try print_flag(writer, "expression", arrow.is_expression);
            try print_flag(writer, "async", arrow.is_async);
        },
        .class_expression => try writer.writeAll("ClassExpression"),
        .template_literal => try writer.writeAll("TemplateLiteral"),
        .template_element => |element| {
            try writer.writeAll("TemplateElement");
            if (element.cooked) |cooked| {
                try writer.writeAll(" cooked=");
                try print_json_string(writer, syntax_tree.string_bytes(tree, cooked));
            }
            try writer.writeAll(" raw=");
            try print_json_string(writer, syntax_tree.string_bytes(tree, element.raw));
            try print_flag(writer, "tail", element.is_tail);
        },
        .tagged_template_expression => try writer.writeAll("TaggedTemplateExpression"),
        .member_expression => |member| {
            try writer.writeAll("MemberExpression");
            try print_flag(writer, "computed", member.is_computed);
            try print_flag(writer, "optional", member.is_optional);
        },
        .call_expression => |call| {
            try writer.writeAll("CallExpression");
            try print_flag(writer, "optional", call.is_optional);
        },
        .chain_expression => try writer.writeAll("ChainExpression"),
        .new_expression => try writer.writeAll("NewExpression"),
        .meta_property => try writer.writeAll("MetaProperty"),
        .import_expression => |import| {
            try writer.writeAll("ImportExpression");
            try print_flag(writer, "require", import.is_require_index);
            try print_flag(writer, "source", import.is_source_phase);
        },
        .update_expression => |update| {
            try writer.writeAll("UpdateExpression operator=");
            try writer.writeAll(@tagName(update.operator));
            try print_flag(writer, "prefix", update.is_prefix);
        },
        .unary_expression => |unary| {
            try writer.writeAll("UnaryExpression operator=");
            try writer.writeAll(@tagName(unary.operator));
            try writer.writeAll(" prefix");
        },
        .binary_expression => |binary| {
            try writer.writeAll("BinaryExpression operator=");
            try writer.writeAll(@tagName(binary.operator));
        },
        .logical_expression => |logical| {
            try writer.writeAll("LogicalExpression operator=");
            try writer.writeAll(@tagName(logical.operator));
        },
        .conditional_expression => try writer.writeAll("ConditionalExpression"),
        .assignment_expression => |assignment| {
            try writer.writeAll("AssignmentExpression operator=");
            try writer.writeAll(@tagName(assignment.operator));
        },
        .sequence_expression => try writer.writeAll("SequenceExpression"),
        .yield_expression => |yield| {
            try writer.writeAll("YieldExpression");
            try print_flag(writer, "delegate", yield.is_delegate);
        },
        .await_expression => try writer.writeAll("AwaitExpression"),
        .spread_element => try writer.writeAll("SpreadElement"),
        .array_hole => try writer.writeAll("null"),
        .object_pattern => try writer.writeAll("ObjectPattern"),
        .array_pattern => try writer.writeAll("ArrayPattern"),
        .rest_element => try writer.writeAll("RestElement"),
        .assignment_pattern => try writer.writeAll("AssignmentPattern"),
        .class_declaration => try writer.writeAll("ClassDeclaration"),
        .method_definition => |method| {
            try writer.writeAll("MethodDefinition");
            try print_flag(writer, "static", method.is_static);
            try print_flag(writer, "computed", method.is_computed);
            try writer.writeAll(" kind=");
            try writer.writeAll(@tagName(method.kind));
        },
        .property_definition => |property| {
            try writer.writeAll("PropertyDefinition");
            try print_flag(writer, "static", property.is_static);
            try print_flag(writer, "computed", property.is_computed);
        },
        .static_block => try writer.writeAll("StaticBlock"),
        .expression_statement => try writer.writeAll("ExpressionStatement"),
        .block_statement => try writer.writeAll("BlockStatement"),
        .empty_statement => try writer.writeAll("EmptyStatement"),
        .debugger_statement => try writer.writeAll("DebuggerStatement"),
        .return_statement => try writer.writeAll("ReturnStatement"),
        .labeled_statement => try writer.writeAll("LabeledStatement"),
        .break_statement => try writer.writeAll("BreakStatement"),
        .continue_statement => try writer.writeAll("ContinueStatement"),
        .if_statement => try writer.writeAll("IfStatement"),
        .switch_statement => try writer.writeAll("SwitchStatement"),
        .switch_case => try writer.writeAll("SwitchCase"),
        .throw_statement => try writer.writeAll("ThrowStatement"),
        .try_statement => try writer.writeAll("TryStatement"),
        .catch_clause => try writer.writeAll("CatchClause"),
        .while_statement => try writer.writeAll("WhileStatement"),
        .do_while_statement => try writer.writeAll("DoWhileStatement"),
        .with_statement => try writer.writeAll("WithStatement"),
        .for_statement => try writer.writeAll("ForStatement"),
        .for_in_statement => try writer.writeAll("ForInStatement"),
        .for_of_statement => |for_of| {
            try writer.writeAll("ForOfStatement");
            try print_flag(writer, "await", for_of.is_await);
        },
        .function_declaration => |function| {
            try writer.writeAll("FunctionDeclaration");
            try print_flag(writer, "generator", function.is_generator);
            try print_flag(writer, "async", function.is_async);
        },
        .variable_declaration => |declaration| {
            try writer.writeAll("VariableDeclaration kind=");
            try writer.writeAll(@tagName(declaration.kind));
        },
        .variable_declarator => try writer.writeAll("VariableDeclarator"),
        .import_declaration => |import| {
            try writer.writeAll("ImportDeclaration");
            try print_flag(writer, "source", import.is_source_phase);
        },
        .import_specifier => try writer.writeAll("ImportSpecifier"),
        .import_default_specifier => try writer.writeAll("ImportDefaultSpecifier"),
        .import_namespace_specifier => try writer.writeAll("ImportNamespaceSpecifier"),
        .import_attribute => try writer.writeAll("ImportAttribute"),
        .export_named_declaration => try writer.writeAll("ExportNamedDeclaration"),
        .export_specifier => try writer.writeAll("ExportSpecifier"),
        .export_default_declaration => try writer.writeAll("ExportDefaultDeclaration"),
        .export_all_declaration => try writer.writeAll("ExportAllDeclaration"),
    }
}

//
// Prints a space and `name` when `is_set`, as acorn's dump prints a flag only when it is true.
//
pub fn print_flag(writer: *Writer, name: []const u8, is_set: bool) Writer.Error!void {
    assert(name.len > 0);

    if (is_set) {
        try writer.writeByte(' ');
        try writer.writeAll(name);
    }
}

//
// Fills `buffer` with the children of `node`, in the order acorn gives its fields, and returns
// the part of `buffer` it filled. Fields that hold a name, a value or a flag are not children:
// print_node_head prints them.
//
pub fn node_children(node: *const Node, buffer: *[children_max]Child) []const Child {
    assert(node.location.line >= 1);

    const count: u32 = switch (node.data) {
        .identifier,
        .private_identifier,
        .string_literal,
        .numeric_literal,
        .bigint_literal,
        .boolean_literal,
        .null_literal,
        .regular_expression_literal,
        .this_expression,
        .super,
        .template_element,
        .array_hole,
        .empty_statement,
        .debugger_statement,
        => 0,
        .array_expression, .array_pattern => |elements| __node_children_lists(buffer, .{
            "elements",
        }, .{elements}),
        .object_expression, .object_pattern => |properties| __node_children_lists(buffer, .{
            "properties",
        }, .{properties}),
        .sequence_expression => |expressions| __node_children_lists(buffer, .{
            "expressions",
        }, .{expressions}),
        .block_statement, .static_block => |body| __node_children_lists(buffer, .{
            "body",
        }, .{body}),
        .property => |property| __node_children_nodes(buffer, .{
            "key",
            "value",
        }, .{
            property.key,
            property.value,
        }),
        .function_expression, .function_declaration => |function| count: {
            buffer[0] = __node_child("id", function.id);
            buffer[1] = __node_child_list("params", function.params);
            buffer[2] = __node_child("body", function.body);
            break :count 3;
        },
        .arrow_function_expression => |arrow| count: {
            buffer[0] = __node_child_list("params", arrow.params);
            buffer[1] = __node_child("body", arrow.body);
            break :count 2;
        },
        .class_expression, .class_declaration => |class| count: {
            buffer[0] = __node_child("id", class.id);
            buffer[1] = __node_child("superClass", class.super_class);
            buffer[2] = .{
                .class_body = class.body,
            };
            break :count 3;
        },
        .template_literal => |template| __node_children_lists(buffer, .{
            "expressions",
            "quasis",
        }, .{
            template.expressions,
            template.quasis,
        }),
        .tagged_template_expression => |tagged| __node_children_nodes(buffer, .{
            "tag",
            "quasi",
        }, .{
            tagged.tag,
            tagged.quasi,
        }),
        .member_expression => |member| __node_children_nodes(buffer, .{
            "object",
            "property",
        }, .{
            member.object,
            member.property,
        }),
        .call_expression => |call| count: {
            buffer[0] = __node_child("callee", call.callee);
            buffer[1] = __node_child_list("arguments", call.arguments);
            break :count 2;
        },
        .new_expression => |new| count: {
            buffer[0] = __node_child("callee", new.callee);
            buffer[1] = __node_child_list("arguments", new.arguments);
            break :count 2;
        },
        .chain_expression, .expression_statement => |expression| __node_children_nodes(buffer, .{
            "expression",
        }, .{expression}),
        .meta_property => |meta| __node_children_nodes(buffer, .{
            "meta",
            "property",
        }, .{
            meta.meta,
            meta.property,
        }),
        .import_expression => |import| count: {
            buffer[0] = __node_child("source", import.source);
            buffer[1] = __node_child("options", import.options);
            break :count 2;
        },
        .update_expression => |update| __node_children_nodes(buffer, .{
            "argument",
        }, .{update.argument}),
        .unary_expression => |unary| __node_children_nodes(buffer, .{
            "argument",
        }, .{unary.argument}),
        .binary_expression => |binary| __node_children_nodes(buffer, .{
            "left",
            "right",
        }, .{
            binary.left,
            binary.right,
        }),
        .logical_expression => |logical| __node_children_nodes(buffer, .{
            "left",
            "right",
        }, .{
            logical.left,
            logical.right,
        }),
        .conditional_expression => |conditional| __node_children_nodes(buffer, .{
            "test",
            "consequent",
            "alternate",
        }, .{
            conditional.test_expression,
            conditional.consequent,
            conditional.alternate,
        }),
        .assignment_expression => |assignment| __node_children_nodes(buffer, .{
            "left",
            "right",
        }, .{
            assignment.left,
            assignment.right,
        }),
        .yield_expression => |yield| count: {
            buffer[0] = __node_child("argument", yield.argument);
            break :count 1;
        },
        .await_expression,
        .spread_element,
        .rest_element,
        .throw_statement,
        => |argument| __node_children_nodes(buffer, .{
            "argument",
        }, .{argument}),
        .assignment_pattern => |pattern| __node_children_nodes(buffer, .{
            "left",
            "right",
        }, .{
            pattern.left,
            pattern.right,
        }),
        .method_definition => |method| __node_children_nodes(buffer, .{
            "key",
            "value",
        }, .{
            method.key,
            method.value,
        }),
        .property_definition => |property| count: {
            buffer[0] = __node_child("key", property.key);
            buffer[1] = __node_child("value", property.value);
            break :count 2;
        },
        .return_statement => |argument| count: {
            buffer[0] = __node_child("argument", argument);
            break :count 1;
        },
        .labeled_statement => |labeled| __node_children_nodes(buffer, .{
            "body",
            "label",
        }, .{
            labeled.body,
            labeled.label,
        }),
        .break_statement, .continue_statement => |label| count: {
            buffer[0] = __node_child("label", label);
            break :count 1;
        },
        .if_statement => |if_statement| count: {
            buffer[0] = __node_child("test", if_statement.test_expression);
            buffer[1] = __node_child("consequent", if_statement.consequent);
            buffer[2] = __node_child("alternate", if_statement.alternate);
            break :count 3;
        },
        .switch_statement => |switch_statement| count: {
            buffer[0] = __node_child("discriminant", switch_statement.discriminant);
            buffer[1] = __node_child_list("cases", switch_statement.cases);
            break :count 2;
        },
        .switch_case => |switch_case| count: {
            buffer[0] = __node_child_list("consequent", switch_case.consequent);
            buffer[1] = __node_child("test", switch_case.test_expression);
            break :count 2;
        },
        .try_statement => |try_statement| count: {
            buffer[0] = __node_child("block", try_statement.block);
            buffer[1] = __node_child("handler", try_statement.handler);
            buffer[2] = __node_child("finalizer", try_statement.finalizer);
            break :count 3;
        },
        .catch_clause => |catch_clause| count: {
            buffer[0] = __node_child("param", catch_clause.param);
            buffer[1] = __node_child("body", catch_clause.body);
            break :count 2;
        },
        .while_statement => |while_statement| __node_children_nodes(buffer, .{
            "test",
            "body",
        }, .{
            while_statement.test_expression,
            while_statement.body,
        }),
        .do_while_statement => |do_while| __node_children_nodes(buffer, .{
            "body",
            "test",
        }, .{
            do_while.body,
            do_while.test_expression,
        }),
        .with_statement => |with_statement| __node_children_nodes(buffer, .{
            "object",
            "body",
        }, .{
            with_statement.object,
            with_statement.body,
        }),
        .for_statement => |for_statement| count: {
            buffer[0] = __node_child("init", for_statement.init);
            buffer[1] = __node_child("test", for_statement.test_expression);
            buffer[2] = __node_child("update", for_statement.update);
            buffer[3] = __node_child("body", for_statement.body);
            break :count 4;
        },
        .for_in_statement => |for_in| __node_children_nodes(buffer, .{
            "left",
            "right",
            "body",
        }, .{
            for_in.left,
            for_in.right,
            for_in.body,
        }),
        .for_of_statement => |for_of| __node_children_nodes(buffer, .{
            "left",
            "right",
            "body",
        }, .{
            for_of.left,
            for_of.right,
            for_of.body,
        }),
        .variable_declaration => |declaration| __node_children_lists(buffer, .{
            "declarations",
        }, .{declaration.declarations}),
        .variable_declarator => |declarator| count: {
            buffer[0] = __node_child("id", declarator.id);
            buffer[1] = __node_child("init", declarator.init);
            break :count 2;
        },
        .import_declaration => |import| count: {
            buffer[0] = __node_child_list("specifiers", import.specifiers);
            buffer[1] = __node_child("source", import.source);
            buffer[2] = __node_child_list("attributes", import.attributes);
            break :count 3;
        },
        .import_specifier => |specifier| __node_children_nodes(buffer, .{
            "imported",
            "local",
        }, .{
            specifier.imported,
            specifier.local,
        }),
        .import_default_specifier, .import_namespace_specifier => |local| __node_children_nodes(
            buffer,
            .{"local"},
            .{local},
        ),
        .import_attribute => |attribute| __node_children_nodes(buffer, .{
            "key",
            "value",
        }, .{
            attribute.key,
            attribute.value,
        }),
        .export_named_declaration => |export_named| count: {
            buffer[0] = __node_child("declaration", export_named.declaration);
            buffer[1] = __node_child_list("specifiers", export_named.specifiers);
            buffer[2] = __node_child("source", export_named.source);
            buffer[3] = __node_child_list("attributes", export_named.attributes);
            break :count 4;
        },
        .export_specifier => |specifier| __node_children_nodes(buffer, .{
            "local",
            "exported",
        }, .{
            specifier.local,
            specifier.exported,
        }),
        .export_default_declaration => |declaration| __node_children_nodes(buffer, .{
            "declaration",
        }, .{declaration}),
        .export_all_declaration => |export_all| count: {
            buffer[0] = __node_child("exported", export_all.exported);
            buffer[1] = __node_child("source", export_all.source);
            buffer[2] = __node_child_list("attributes", export_all.attributes);
            break :count 3;
        },
    };
    assert(count <= children_max);
    return buffer[0..count];
}

//
// Fills `buffer` with one node child for each name in `fields` and index in `indexes`, and
// returns how many, for the node types whose children are all single nodes.
//
pub fn __node_children_nodes(
    buffer: *[children_max]Child,
    comptime fields: anytype,
    indexes: [fields.len]NodeIndex,
) u32 {
    comptime assert(fields.len <= children_max);
    comptime assert(fields.len > 0);

    inline for (fields, 0..) |field, position| {
        buffer[position] = __node_child(field, indexes[position]);
    }
    return fields.len;
}

//
// Fills `buffer` with one list child for each name in `fields` and list in `lists`, and returns
// how many, for the node types whose children are all lists.
//
pub fn __node_children_lists(
    buffer: *[children_max]Child,
    comptime fields: anytype,
    lists: [fields.len]NodeList,
) u32 {
    comptime assert(fields.len <= children_max);
    comptime assert(fields.len > 0);

    inline for (fields, 0..) |field, position| {
        buffer[position] = __node_child_list(field, lists[position]);
    }
    return fields.len;
}

//
// Builds the child for a field of one node, from the field's name and the node, which may be
// null.
//
pub fn __node_child(field: []const u8, index: ?NodeIndex) Child {
    assert(field.len > 0);

    return .{
        .node = .{
            .field = field,
            .index = index,
        },
    };
}

//
// Builds the child for a field that holds a list of nodes.
//
pub fn __node_child_list(field: []const u8, list: NodeList) Child {
    assert(field.len > 0);

    return .{
        .list = .{
            .field = field,
            .list = list,
        },
    };
}

//
// Prints `bytes`, a WTF-8 string, in double quotes with the escapes JavaScript's JSON.stringify
// writes, so a string value prints the same as in acorn's tree: `"` and `\` with a backslash, the
// control characters below U+0020 as `\b`, `\t`, `\n`, `\f`, `\r` or `\u00xx`, and each half of a
// surrogate pair with no other half as `\udxxx`, all in lowercase hex. Every other character is
// printed as it is. A byte sequence that is not WTF-8 prints U+FFFD once for each longest start
// of a sequence that could have been valid, as Node replaces it when it reads a file as UTF-8.
//
pub fn print_json_string(writer: *Writer, bytes: []const u8) Writer.Error!void {
    try writer.writeByte('"');
    var position: usize = 0;
    while (position < bytes.len) {
        //
        // A run of bytes that need no escape is printed in one write.
        //
        const run_start = position;
        while (position < bytes.len and __print_json_string_is_plain_byte(bytes[position])) {
            position += 1;
        }
        if (position > run_start) {
            try writer.writeAll(bytes[run_start..position]);
            continue;
        }
        const byte = bytes[position];
        if (byte < 0x80) {
            try __print_json_string_escape(writer, byte);
            position += 1;
            continue;
        }
        const sequence = utf8_sequence_at(bytes[position..]);
        assert(sequence.length >= 1);
        assert(position + sequence.length <= bytes.len);
        switch (sequence.kind) {
            .character => try writer.writeAll(bytes[position..][0..sequence.length]),
            .surrogate => {
                //
                // A surrogate is 1110xxxx 10xxxxxx 10xxxxxx, so its three bytes hold 16 bits.
                //
                const code_point = (@as(u16, bytes[position] & 0x0F) << 12) |
                    (@as(u16, bytes[position + 1] & 0x3F) << 6) |
                    @as(u16, bytes[position + 2] & 0x3F);
                assert(code_point >= 0xD800);
                try writer.print("\\u{x:0>4}", .{code_point});
            },
            .invalid => try writer.writeAll("\u{FFFD}"),
        }
        position += sequence.length;
    }
    try writer.writeByte('"');
}

//
// Returns whether print_json_string prints `byte` as it is, with no escape and no decoding: an
// ASCII character from U+0020 on, other than `"` and `\`.
//
pub fn __print_json_string_is_plain_byte(byte: u8) bool {
    if (byte < 0x20) {
        return false;
    }
    if (byte >= 0x80) {
        return false;
    }
    return byte != '"' and byte != '\\';
}

//
// Prints the escape JSON.stringify writes for the ASCII character `byte`, which is `"`, `\` or a
// control character below U+0020.
//
pub fn __print_json_string_escape(writer: *Writer, byte: u8) Writer.Error!void {
    assert(byte < 0x80);
    assert(!__print_json_string_is_plain_byte(byte));

    switch (byte) {
        '"' => try writer.writeAll("\\\""),
        '\\' => try writer.writeAll("\\\\"),
        0x08 => try writer.writeAll("\\b"),
        0x09 => try writer.writeAll("\\t"),
        0x0A => try writer.writeAll("\\n"),
        0x0C => try writer.writeAll("\\f"),
        0x0D => try writer.writeAll("\\r"),
        else => try writer.print("\\u{x:0>4}", .{byte}),
    }
}

//
// What utf8_sequence_at found at the start of the bytes.
//
pub const Utf8Sequence = struct {
    //
    // How many bytes it covers, at least one.
    //
    length: u32,

    //
    // Whether it is a character, half of a surrogate pair written as WTF-8, or bytes that are
    // neither.
    //
    kind: Kind,

    //
    // The kinds of sequence.
    //
    pub const Kind = enum {
        character,
        surrogate,
        invalid,
    };
};

//
// Reads the sequence that starts at the first byte of `bytes`, which is at least 0x80, so
// print_json_string can print it whole, escape it or replace it. An invalid sequence covers the
// longest start of a valid one, or the first byte alone, which is the part the WHATWG UTF-8
// decoder Node uses replaces with one U+FFFD.
//
pub fn utf8_sequence_at(bytes: []const u8) Utf8Sequence {
    assert(bytes.len > 0);
    assert(bytes[0] >= 0x80);

    const lead = bytes[0];
    //
    // The length of a valid sequence with this lead byte, and the range its second byte must be
    // in. The ranges leave out overlong forms and code points above U+10FFFF. After 0xED, the
    // range takes in the second bytes of surrogates, A0 to BF, which WTF-8 allows.
    //
    var length: u32 = 0;
    var second_min: u8 = 0x80;
    var second_max: u8 = 0xBF;
    switch (lead) {
        0xC2...0xDF => length = 2,
        0xE0 => {
            length = 3;
            second_min = 0xA0;
        },
        0xE1...0xEF => length = 3,
        0xF0 => {
            length = 4;
            second_min = 0x90;
        },
        0xF1...0xF3 => length = 4,
        0xF4 => {
            length = 4;
            second_max = 0x8F;
        },
        else => {
            return .{
                .length = 1,
                .kind = .invalid,
            };
        },
    }
    var valid_count: u32 = 1;
    while (valid_count < length) {
        if (valid_count >= bytes.len) {
            break;
        }
        const byte = bytes[valid_count];
        var minimum: u8 = 0x80;
        var maximum: u8 = 0xBF;
        if (valid_count == 1) {
            minimum = second_min;
            maximum = second_max;
        }
        if (byte < minimum or byte > maximum) {
            break;
        }
        valid_count += 1;
    }
    if (valid_count < length) {
        return .{
            .length = valid_count,
            .kind = .invalid,
        };
    }
    if (lead == 0xED and bytes[1] >= 0xA0) {
        return .{
            .length = 3,
            .kind = .surrogate,
        };
    }
    return .{
        .length = length,
        .kind = .character,
    };
}

test {
    _ = @import("syntax-tree-printer.test.zig");
}
