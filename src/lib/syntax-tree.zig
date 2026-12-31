//
// Defines the syntax tree the parser builds for one top-level item of a module at a time: one
// node type for each node type of ESTree, the tree format JavaScript tools share, with the fields
// ESTree gives it. The tree keeps its nodes, its lists of child nodes and the bytes of its names
// and values in three lists, so building it takes a few large allocations instead of one per node,
// and clearing it for the next item keeps their memory.
//

const std = @import("std");
const diagnostic_module = @import("diagnostic.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const SourceLocation = diagnostic_module.SourceLocation;

//
// The position of a node in Tree.nodes. Children are referred to by index rather than by pointer,
// because the list of nodes moves when it grows.
//
pub const NodeIndex = u32;

//
// A list of child nodes: `count` indexes in Tree.extra from `start`, in source order.
//
pub const NodeList = struct {
    //
    // The position in Tree.extra of the first index.
    //
    start: u32,

    //
    // How many indexes the list has.
    //
    count: u32,
};

//
// The empty list, for a node with no children in a list field.
//
pub const empty_node_list: NodeList = .{
    .start = 0,
    .count = 0,
};

//
// Bytes in Tree.strings: `length` bytes from `start`. A name or a value can be as large as the
// file, so both are 64-bit.
//
pub const StringReference = struct {
    //
    // The position in Tree.strings of the first byte.
    //
    start: u64,

    //
    // How many bytes.
    //
    length: u64,
};

//
// The syntax tree of one top-level item. init_tree sets it up empty, clear_tree empties it for
// the next item and keeps its memory, and deinit_tree frees it.
//
pub const Tree = struct {
    //
    // Every node, children before or after their parents in whatever order the parser made them.
    //
    nodes: std.ArrayList(Node),

    //
    // The indexes of the nodes of every NodeList, one list after another.
    //
    extra: std.ArrayList(NodeIndex),

    //
    // The bytes of every name and value a StringReference refers to.
    //
    strings: std.ArrayList(u8),
};

//
// One node: where it starts, whether the source wrapped it in parentheses and what it is.
//
pub const Node = struct {
    //
    // The line and column of the node's first token, where an error about it points.
    //
    location: SourceLocation,

    //
    // Whether the expression was written in parentheses. ESTree keeps no node for parentheses, but
    // a few rules depend on them: `(a) = 1` is an assignment and `({a}) = 1` is not, and `??`
    // mixes with `||` only in parentheses.
    //
    is_parenthesized: bool,

    //
    // The node type and its fields.
    //
    data: Data,
};

//
// Every node type, each with the fields ESTree gives it. A field that ESTree allows to be null is
// an optional NodeIndex here.
//
pub const Data = union(enum) {
    //
    // Expressions.
    //
    identifier: StringReference,
    private_identifier: StringReference,
    string_literal: StringReference,
    numeric_literal: StringReference,
    bigint_literal: StringReference,
    boolean_literal: bool,
    null_literal,
    regular_expression_literal: StringReference,
    this_expression,
    super,
    array_expression: NodeList,
    object_expression: NodeList,
    property: Property,
    function_expression: Function,
    arrow_function_expression: ArrowFunction,
    class_expression: Class,
    template_literal: TemplateLiteral,
    template_element: TemplateElement,
    tagged_template_expression: TaggedTemplate,
    member_expression: Member,
    call_expression: Call,
    chain_expression: NodeIndex,
    new_expression: New,
    meta_property: MetaProperty,
    import_expression: ImportExpression,
    update_expression: Update,
    unary_expression: Unary,
    binary_expression: Binary,
    logical_expression: Logical,
    conditional_expression: Conditional,
    assignment_expression: Assignment,
    sequence_expression: NodeList,
    yield_expression: Yield,
    await_expression: NodeIndex,
    spread_element: NodeIndex,

    //
    // The hole in an array literal or array pattern, such as the middle of `[a, , b]`, which
    // ESTree writes as null in the list of elements.
    //
    array_hole,

    //
    // Patterns.
    //
    object_pattern: NodeList,
    array_pattern: NodeList,
    rest_element: NodeIndex,
    assignment_pattern: AssignmentPattern,

    //
    // Classes.
    //
    class_declaration: Class,
    method_definition: MethodDefinition,
    property_definition: PropertyDefinition,
    static_block: NodeList,

    //
    // Statements and declarations.
    //
    expression_statement: NodeIndex,
    block_statement: NodeList,
    empty_statement,
    debugger_statement,
    return_statement: ?NodeIndex,
    labeled_statement: Labeled,
    break_statement: ?NodeIndex,
    continue_statement: ?NodeIndex,
    if_statement: If,
    switch_statement: Switch,
    switch_case: SwitchCase,
    throw_statement: NodeIndex,
    try_statement: Try,
    catch_clause: CatchClause,
    while_statement: While,
    do_while_statement: DoWhile,
    with_statement: With,
    for_statement: For,
    for_in_statement: ForIn,
    for_of_statement: ForOf,
    function_declaration: Function,
    variable_declaration: VariableDeclaration,
    variable_declarator: VariableDeclarator,

    //
    // Imports and exports.
    //
    import_declaration: ImportDeclaration,
    import_specifier: ImportSpecifier,
    import_default_specifier: NodeIndex,
    import_namespace_specifier: NodeIndex,
    import_attribute: ImportAttribute,
    export_named_declaration: ExportNamedDeclaration,
    export_specifier: ExportSpecifier,
    export_default_declaration: NodeIndex,
    export_all_declaration: ExportAllDeclaration,
};

//
// ESTree's Property: one entry of an object literal or object pattern.
//
pub const Property = struct {
    //
    // The name: an identifier, a string or numeric literal, or any expression when computed.
    //
    key: NodeIndex,

    //
    // The value, or a FunctionExpression for a method, getter or setter.
    //
    value: NodeIndex,

    //
    // Whether it is a plain entry, a getter or a setter.
    //
    kind: PropertyKind,

    //
    // Whether it is a method, `a() {}`.
    //
    is_method: bool,

    //
    // Whether it is written as its name alone, `{ a }`, so key and value are the same name.
    //
    is_shorthand: bool,

    //
    // Whether the key is in square brackets.
    //
    is_computed: bool,
};

//
// ESTree's kinds of Property.
//
pub const PropertyKind = enum {
    init,
    get,
    set,
};

//
// ESTree's Function fields, shared by FunctionDeclaration and FunctionExpression.
//
pub const Function = struct {
    //
    // The name, which a function expression and an exported default function can leave out.
    //
    id: ?NodeIndex,

    //
    // The parameters: patterns, AssignmentPatterns for defaults and a RestElement last.
    //
    params: NodeList,

    //
    // The BlockStatement of the body.
    //
    body: NodeIndex,

    //
    // Whether it is an async function.
    //
    is_async: bool,

    //
    // Whether it is a generator function.
    //
    is_generator: bool,

    //
    // Whether it is non-strict code, which only the code of a CommonJS module can be, rather
    // than strict mode code. The lowering gives such a function the rules of non-strict mode.
    //
    is_non_strict: bool = false,

    //
    // The byte offsets in the module's source of the first byte of the function's source text and of
    // the byte after its last, for Function.prototype.toString. Both are 0 for one the parser
    // made up, which has no source text.
    //
    source_start: u32 = 0,
    source_end: u32 = 0,
};

//
// ESTree's ArrowFunctionExpression.
//
pub const ArrowFunction = struct {
    //
    // The parameters, as for Function.
    //
    params: NodeList,

    //
    // A BlockStatement, or the expression that is the whole body.
    //
    body: NodeIndex,

    //
    // Whether it is an async arrow function.
    //
    is_async: bool,

    //
    // Whether the body is an expression rather than a block.
    //
    is_expression: bool,

    //
    // Whether it is non-strict code, as for Function.
    //
    is_non_strict: bool = false,

    //
    // The byte offsets in the module's source of the first byte of the arrow function's source text and of
    // the byte after its last, for Function.prototype.toString. Both are 0 for one the parser
    // made up, which has no source text.
    //
    source_start: u32 = 0,
    source_end: u32 = 0,
};

//
// ESTree's Class fields, shared by ClassDeclaration and ClassExpression. ESTree wraps the elements
// in a ClassBody node, which the printer prints from `body`.
//
pub const Class = struct {
    //
    // The name, which a class expression and an exported default class can leave out.
    //
    id: ?NodeIndex,

    //
    // The expression after `extends`.
    //
    super_class: ?NodeIndex,

    //
    // The elements: MethodDefinition, PropertyDefinition and StaticBlock nodes.
    //
    body: NodeList,

    //
    // The location of the opening brace, where ESTree's ClassBody starts.
    //
    body_location: SourceLocation,

    //
    // The byte offsets in the module's source of the first byte of the class's source text and of
    // the byte after its last, for Function.prototype.toString. Both are 0 for one the parser
    // made up, which has no source text.
    //
    source_start: u32 = 0,
    source_end: u32 = 0,
};

//
// ESTree's kinds of MethodDefinition.
//
pub const MethodKind = enum {
    constructor,
    method,
    get,
    set,
};

//
// ESTree's MethodDefinition: a method, getter, setter or constructor of a class.
//
pub const MethodDefinition = struct {
    //
    // The name: an identifier, a literal, a PrivateIdentifier or a computed expression.
    //
    key: NodeIndex,

    //
    // The FunctionExpression of the parameters and body.
    //
    value: NodeIndex,

    //
    // Which kind of method it is.
    //
    kind: MethodKind,

    //
    // Whether it is computed, `[name]() {}`.
    //
    is_computed: bool,

    //
    // Whether it is static.
    //
    is_static: bool,
};

//
// ESTree's PropertyDefinition: a field of a class.
//
pub const PropertyDefinition = struct {
    //
    // The name, as for MethodDefinition.
    //
    key: NodeIndex,

    //
    // The initializer.
    //
    value: ?NodeIndex,

    //
    // Whether the name is computed.
    //
    is_computed: bool,

    //
    // Whether it is static.
    //
    is_static: bool,
};

//
// ESTree's TemplateLiteral: the text parts and the substitutions between them, with one more
// text part than substitutions.
//
pub const TemplateLiteral = struct {
    //
    // The TemplateElement nodes.
    //
    quasis: NodeList,

    //
    // The substitutions.
    //
    expressions: NodeList,
};

//
// ESTree's TemplateElement: one text part of a template.
//
pub const TemplateElement = struct {
    //
    // The text with its escapes applied, as WTF-8, or null when it holds an escape that is invalid,
    // which only a tagged template allows.
    //
    cooked: ?StringReference,

    //
    // The text as the source writes it, with each carriage return and line feed pair, and each
    // lone carriage return, read as a line feed.
    //
    raw: StringReference,

    //
    // Whether it is the last part.
    //
    is_tail: bool,
};

//
// ESTree's TaggedTemplateExpression, `tag` followed by a template.
//
pub const TaggedTemplate = struct {
    //
    // The function the template is passed to.
    //
    tag: NodeIndex,

    //
    // The TemplateLiteral.
    //
    quasi: NodeIndex,
};

//
// ESTree's MemberExpression: `object.property`, `object[property]` or their `?.` forms.
//
pub const Member = struct {
    //
    // The object, or Super.
    //
    object: NodeIndex,

    //
    // An Identifier, a PrivateIdentifier or, when computed, any expression.
    //
    property: NodeIndex,

    //
    // Whether the property is in square brackets.
    //
    is_computed: bool,

    //
    // Whether it is written with `?.`.
    //
    is_optional: bool,
};

//
// ESTree's CallExpression.
//
pub const Call = struct {
    //
    // The function called, or Super.
    //
    callee: NodeIndex,

    //
    // The arguments, with SpreadElement for `...`.
    //
    arguments: NodeList,

    //
    // Whether it is written with `?.`.
    //
    is_optional: bool,
};

//
// ESTree's NewExpression.
//
pub const New = struct {
    //
    // The constructor.
    //
    callee: NodeIndex,

    //
    // The arguments, empty when the source has no parentheses.
    //
    arguments: NodeList,
};

//
// ESTree's MetaProperty: `new.target` or `import.meta`.
//
pub const MetaProperty = struct {
    //
    // The Identifier `new` or `import`.
    //
    meta: NodeIndex,

    //
    // The Identifier `target` or `meta`.
    //
    property: NodeIndex,
};

//
// ESTree's ImportExpression, `import(source)` or `import(source, options)`.
//
pub const ImportExpression = struct {
    //
    // The module specifier expression.
    //
    source: NodeIndex,

    //
    // The second argument.
    //
    options: ?NodeIndex,

    //
    // Whether this is `import.require("...")`, which only the source the compiler writes around a
    // CommonJS module may use: its value is the index of the module the specifier names when it
    // is required, which the module's `require` function evaluates on demand. Its options are
    // always null.
    //
    is_require_index: bool = false,

    //
    // Whether this is `import.source(source)`, a source phase import call, ESTree's `phase:
    // "source"`, which asks for the module's source object instead of its namespace. Its options
    // are always null.
    //
    is_source_phase: bool = false,
};

//
// The operators of UpdateExpression, named as the source writes them.
//
pub const UpdateOperator = enum {
    @"++",
    @"--",
};

//
// ESTree's UpdateExpression.
//
pub const Update = struct {
    //
    // `++` or `--`.
    //
    operator: UpdateOperator,

    //
    // The identifier or member expression updated.
    //
    argument: NodeIndex,

    //
    // Whether the operator comes before the argument.
    //
    is_prefix: bool,
};

//
// The operators of UnaryExpression.
//
pub const UnaryOperator = enum {
    @"-",
    @"+",
    @"!",
    @"~",
    typeof,
    void,
    delete,
};

//
// ESTree's UnaryExpression.
//
pub const Unary = struct {
    //
    // The operator.
    //
    operator: UnaryOperator,

    //
    // The operand.
    //
    argument: NodeIndex,
};

//
// The operators of BinaryExpression.
//
pub const BinaryOperator = enum {
    @"==",
    @"!=",
    @"===",
    @"!==",
    @"<",
    @"<=",
    @">",
    @">=",
    @"<<",
    @">>",
    @">>>",
    @"+",
    @"-",
    @"*",
    @"/",
    @"%",
    @"**",
    @"|",
    @"^",
    @"&",
    in,
    instanceof,
};

//
// ESTree's BinaryExpression. `left` is a PrivateIdentifier in `#name in object`.
//
pub const Binary = struct {
    //
    // The operator.
    //
    operator: BinaryOperator,

    //
    // The left operand.
    //
    left: NodeIndex,

    //
    // The right operand.
    //
    right: NodeIndex,
};

//
// The operators of LogicalExpression.
//
pub const LogicalOperator = enum {
    @"||",
    @"&&",
    @"??",
};

//
// ESTree's LogicalExpression.
//
pub const Logical = struct {
    //
    // The operator.
    //
    operator: LogicalOperator,

    //
    // The left operand.
    //
    left: NodeIndex,

    //
    // The right operand.
    //
    right: NodeIndex,
};

//
// ESTree's ConditionalExpression, `test ? consequent : alternate`.
//
pub const Conditional = struct {
    //
    // The condition.
    //
    test_expression: NodeIndex,

    //
    // The value when the condition is true.
    //
    consequent: NodeIndex,

    //
    // The value when the condition is false.
    //
    alternate: NodeIndex,
};

//
// The operators of AssignmentExpression.
//
pub const AssignmentOperator = enum {
    @"=",
    @"+=",
    @"-=",
    @"*=",
    @"/=",
    @"%=",
    @"**=",
    @"<<=",
    @">>=",
    @">>>=",
    @"|=",
    @"^=",
    @"&=",
    @"||=",
    @"&&=",
    @"??=",
};

//
// ESTree's AssignmentExpression.
//
pub const Assignment = struct {
    //
    // The operator.
    //
    operator: AssignmentOperator,

    //
    // The target: a pattern for `=`, or an identifier or member expression.
    //
    left: NodeIndex,

    //
    // The value.
    //
    right: NodeIndex,
};

//
// ESTree's YieldExpression.
//
pub const Yield = struct {
    //
    // The value yielded.
    //
    argument: ?NodeIndex,

    //
    // Whether it is `yield*`.
    //
    is_delegate: bool,
};

//
// ESTree's AssignmentPattern: a target with a default, `target = value`.
//
pub const AssignmentPattern = struct {
    //
    // The target.
    //
    left: NodeIndex,

    //
    // The default value.
    //
    right: NodeIndex,
};

//
// ESTree's LabeledStatement.
//
pub const Labeled = struct {
    //
    // The Identifier of the label.
    //
    label: NodeIndex,

    //
    // The statement labelled.
    //
    body: NodeIndex,
};

//
// ESTree's IfStatement.
//
pub const If = struct {
    //
    // The condition.
    //
    test_expression: NodeIndex,

    //
    // The statement run when it is true.
    //
    consequent: NodeIndex,

    //
    // The statement after `else`.
    //
    alternate: ?NodeIndex,
};

//
// ESTree's SwitchStatement.
//
pub const Switch = struct {
    //
    // The value switched on.
    //
    discriminant: NodeIndex,

    //
    // The SwitchCase nodes.
    //
    cases: NodeList,
};

//
// ESTree's SwitchCase.
//
pub const SwitchCase = struct {
    //
    // The value after `case`, or null for `default`.
    //
    test_expression: ?NodeIndex,

    //
    // The statements of the case.
    //
    consequent: NodeList,
};

//
// ESTree's TryStatement.
//
pub const Try = struct {
    //
    // The BlockStatement after `try`.
    //
    block: NodeIndex,

    //
    // The CatchClause.
    //
    handler: ?NodeIndex,

    //
    // The BlockStatement after `finally`.
    //
    finalizer: ?NodeIndex,
};

//
// ESTree's CatchClause.
//
pub const CatchClause = struct {
    //
    // The binding in parentheses, which can be left out.
    //
    param: ?NodeIndex,

    //
    // The BlockStatement.
    //
    body: NodeIndex,
};

//
// ESTree's WhileStatement.
//
pub const While = struct {
    //
    // The condition.
    //
    test_expression: NodeIndex,

    //
    // The statement repeated.
    //
    body: NodeIndex,
};

//
// ESTree's DoWhileStatement.
//
pub const DoWhile = struct {
    //
    // The statement repeated.
    //
    body: NodeIndex,

    //
    // The condition.
    //
    test_expression: NodeIndex,
};

//
// ESTree's WithStatement, which only non-strict code may hold: its body looks names up in the
// object first, as strict-mode.md explains.
//
pub const With = struct {
    //
    // The expression whose value, converted to an object, the body looks names up in.
    //
    object: NodeIndex,

    //
    // The statement that runs with the object's properties in scope.
    //
    body: NodeIndex,
};

//
// ESTree's ForStatement.
//
pub const For = struct {
    //
    // A VariableDeclaration or an expression.
    //
    init: ?NodeIndex,

    //
    // The condition.
    //
    test_expression: ?NodeIndex,

    //
    // The expression after the second semicolon.
    //
    update: ?NodeIndex,

    //
    // The statement repeated.
    //
    body: NodeIndex,
};

//
// ESTree's ForInStatement.
//
pub const ForIn = struct {
    //
    // A VariableDeclaration of one declarator with no initializer, or an assignment target.
    //
    left: NodeIndex,

    //
    // The object whose keys are visited.
    //
    right: NodeIndex,

    //
    // The statement repeated.
    //
    body: NodeIndex,
};

//
// ESTree's ForOfStatement.
//
pub const ForOf = struct {
    //
    // As for ForIn.
    //
    left: NodeIndex,

    //
    // The value iterated.
    //
    right: NodeIndex,

    //
    // The statement repeated.
    //
    body: NodeIndex,

    //
    // Whether it is `for await`.
    //
    is_await: bool,
};

//
// ESTree's kinds of VariableDeclaration, with the explicit resource management proposal's `using`
// and `await using`, whose bindings are const and whose values are disposed of when their block
// ends.
//
pub const VariableKind = enum {
    @"var",
    let,
    @"const",
    using,
    @"await using",
};

//
// ESTree's VariableDeclaration.
//
pub const VariableDeclaration = struct {
    //
    // `var`, `let`, `const`, `using` or `await using`.
    //
    kind: VariableKind,

    //
    // The VariableDeclarator nodes.
    //
    declarations: NodeList,
};

//
// ESTree's VariableDeclarator.
//
pub const VariableDeclarator = struct {
    //
    // The binding: an Identifier or a pattern.
    //
    id: NodeIndex,

    //
    // The initializer.
    //
    init: ?NodeIndex,
};

//
// ESTree's ImportDeclaration.
//
pub const ImportDeclaration = struct {
    //
    // The ImportSpecifier, ImportDefaultSpecifier and ImportNamespaceSpecifier nodes.
    //
    specifiers: NodeList,

    //
    // The string Literal of the module specifier.
    //
    source: NodeIndex,

    //
    // The ImportAttribute nodes after `with`.
    //
    attributes: NodeList,

    //
    // Whether it is a source phase import, `import source name from "m"`, ESTree's `phase:
    // "source"`, whose one ImportDefaultSpecifier binds the module's source object.
    //
    is_source_phase: bool = false,
};

//
// ESTree's ImportSpecifier, `imported as local`.
//
pub const ImportSpecifier = struct {
    //
    // The name the other module exports: an Identifier or a string Literal.
    //
    imported: NodeIndex,

    //
    // The Identifier the name is bound to here.
    //
    local: NodeIndex,
};

//
// ESTree's ImportAttribute, `key: value`.
//
pub const ImportAttribute = struct {
    //
    // An Identifier or a string Literal.
    //
    key: NodeIndex,

    //
    // A string Literal.
    //
    value: NodeIndex,
};

//
// ESTree's ExportNamedDeclaration: `export` and a declaration, or a list of names.
//
pub const ExportNamedDeclaration = struct {
    //
    // The declaration exported.
    //
    declaration: ?NodeIndex,

    //
    // The ExportSpecifier nodes.
    //
    specifiers: NodeList,

    //
    // The string Literal after `from`.
    //
    source: ?NodeIndex,

    //
    // The ImportAttribute nodes after `with`.
    //
    attributes: NodeList,
};

//
// ESTree's ExportSpecifier, `local as exported`.
//
pub const ExportSpecifier = struct {
    //
    // The name here, or in the module after `from`: an Identifier or a string Literal.
    //
    local: NodeIndex,

    //
    // The name exported: an Identifier or a string Literal.
    //
    exported: NodeIndex,
};

//
// ESTree's ExportAllDeclaration, `export * as exported from source`.
//
pub const ExportAllDeclaration = struct {
    //
    // The name after `as`.
    //
    exported: ?NodeIndex,

    //
    // The string Literal of the module specifier.
    //
    source: NodeIndex,

    //
    // The ImportAttribute nodes after `with`.
    //
    attributes: NodeList,
};

//
// Sets up `tree` empty, so the parser can add the first item's nodes.
//
pub fn init_tree(tree: *Tree) void {
    tree.* = .{
        .nodes = .empty,
        .extra = .empty,
        .strings = .empty,
    };
    assert(tree.nodes.items.len == 0);
    assert(tree.strings.items.len == 0);
}

//
// Frees the memory of `tree`.
//
pub fn deinit_tree(gpa: Allocator, tree: *Tree) void {
    assert(tree.extra.items.len <= tree.extra.capacity);

    tree.nodes.deinit(gpa);
    tree.extra.deinit(gpa);
    tree.strings.deinit(gpa);
}

//
// Empties `tree` for the next item and keeps its memory, so a file of many items reuses the same
// memory for each.
//
pub fn clear_tree(tree: *Tree) void {
    tree.nodes.clearRetainingCapacity();
    tree.extra.clearRetainingCapacity();
    tree.strings.clearRetainingCapacity();
    assert(tree.nodes.items.len == 0);
    assert(tree.extra.items.len == 0);
}

//
// Adds `node` to `tree` and returns its index. Returns error.OutOfMemory when the tree holds as
// many nodes as a NodeIndex can count, which no item reaches before memory runs out.
//
pub fn add_node(gpa: Allocator, tree: *Tree, node: Node) Allocator.Error!NodeIndex {
    assert(node.location.line >= 1);

    const index = std.math.cast(NodeIndex, tree.nodes.items.len) orelse return error.OutOfMemory;
    try tree.nodes.append(gpa, node);
    assert(tree.nodes.items.len == index + 1);
    return index;
}

//
// Adds `indexes` to `tree` as one list and returns it, so a node can keep a list of children of
// any length in one field.
//
pub fn add_node_list(
    gpa: Allocator,
    tree: *Tree,
    indexes: []const NodeIndex,
) Allocator.Error!NodeList {
    const start = std.math.cast(u32, tree.extra.items.len) orelse return error.OutOfMemory;
    const count = std.math.cast(u32, indexes.len) orelse return error.OutOfMemory;
    try tree.extra.appendSlice(gpa, indexes);
    assert(tree.extra.items.len == start + count);
    return .{
        .start = start,
        .count = count,
    };
}

//
// Adds a copy of `bytes` to `tree` and returns where it is, so a node can keep a name or a value
// after the token it came from is gone.
//
pub fn add_string(
    gpa: Allocator,
    tree: *Tree,
    bytes: []const u8,
) Allocator.Error!StringReference {
    const start: u64 = tree.strings.items.len;
    try tree.strings.appendSlice(gpa, bytes);
    assert(tree.strings.items.len == start + bytes.len);
    return .{
        .start = start,
        .length = bytes.len,
    };
}

//
// Returns the node at `index`.
//
pub fn node_at(tree: *const Tree, index: NodeIndex) *const Node {
    assert(index < tree.nodes.items.len);

    const node = &tree.nodes.items[index];
    assert(node.location.line >= 1);
    return node;
}

//
// Returns the indexes of `list`, borrowed from `tree` until it next grows.
//
pub fn node_list_items(tree: *const Tree, list: NodeList) []const NodeIndex {
    assert(list.start + list.count <= tree.extra.items.len);

    const items = tree.extra.items[list.start..][0..list.count];
    assert(items.len == list.count);
    return items;
}

//
// Returns the bytes `reference` refers to, borrowed from `tree` until it next grows.
//
pub fn string_bytes(tree: *const Tree, reference: StringReference) []const u8 {
    assert(reference.start + reference.length <= tree.strings.items.len);

    const start: usize = @intCast(reference.start);
    const length: usize = @intCast(reference.length);
    const bytes = tree.strings.items[start..][0..length];
    assert(bytes.len == reference.length);
    return bytes;
}

//
// One import attribute of a static import or export, or of an `import()` whose options are
// written out: its key and its value as text.
//
pub const RequestAttribute = struct {
    //
    // The attribute's name, such as `type`.
    //
    key: []const u8,

    //
    // Its value, such as `json`.
    //
    value: []const u8,
};

//
// Returns the attributes of `list`, ImportAttribute nodes, in the order of their keys, which is
// the order V8 gives them to node's loader in. The caller owns the list, and its text is borrowed
// from `tree` until it next grows.
//
pub fn request_attributes(gpa: Allocator, tree: *const Tree, list: NodeList) Allocator.Error![]RequestAttribute {
    const attributes = try gpa.alloc(RequestAttribute, list.count);
    for (node_list_items(tree, list), attributes) |node, *attribute| {
        const fields = node_at(tree, node).data.import_attribute;
        const key = switch (node_at(tree, fields.key).data) {
            .identifier, .string_literal => |text| text,
            else => unreachable,
        };
        attribute.* = .{
            .key = string_bytes(tree, key),
            .value = string_bytes(tree, node_at(tree, fields.value).data.string_literal),
        };
    }
    std.sort.insertion(RequestAttribute, attributes, {}, __request_attributes_less);
    return attributes;
}

//
// Orders attributes by their keys.
//
pub fn __request_attributes_less(context: void, left: RequestAttribute, right: RequestAttribute) bool {
    _ = context;
    return std.mem.lessThan(u8, left.key, right.key);
}

//
// Returns the value of the attribute `type` in `attributes`, or null when it has none.
//
pub fn type_attribute(attributes: []const RequestAttribute) ?[]const u8 {
    for (attributes) |attribute| {
        if (std.mem.eql(u8, attribute.key, "type")) {
            return attribute.value;
        }
    }
    return null;
}

test {
    _ = @import("syntax-tree.test.zig");
}
