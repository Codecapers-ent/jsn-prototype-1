//
// Works out, for one whole module, every scope and every binding in it and which binding each
// name refers to, so lowering knows where each value lives before it emits any code: a frame slot
// when only the function that declares a binding uses it, a slot of a heap environment when a
// nested function captures it, and a program cell for each binding at the top level of the module.
// It hoists declarations the way ECMA-262 instantiates scopes (var and function declarations to
// their function, let, const, class and block functions to their block), creates the hidden
// bindings that arrow functions read `this`, `new.target`, `arguments` and `super` through, and
// the hidden bindings a class keeps for its computed field keys and private methods. It walks the
// tree twice in all: once over the statements of each scope to declare what the scope holds, then
// once over every node to resolve names, so its time grows with the size of the module.
//

const std = @import("std");
const stack_guard = @import("stack-guard.zig");
const syntax_tree = @import("syntax-tree.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const NodeIndex = syntax_tree.NodeIndex;
const NodeList = syntax_tree.NodeList;
const Tree = syntax_tree.Tree;

//
// The value of an index field that points at no scope, binding or node.
//
pub const no_index: u32 = std.math.maxInt(u32);

//
// What declared a binding, which decides its first value, whether it can be assigned and whether a
// read must check that it was initialized.
//
pub const BindingKind = enum {
    //
    // `var`: UNDEFINED from the start of its function, assignable.
    //
    var_binding,

    //
    // `let`: EMPTY until its declaration runs, assignable.
    //
    let_binding,

    //
    // `const`: EMPTY until its declaration runs, never assignable.
    //
    const_binding,

    //
    // The name a class declaration declares in the scope around it: EMPTY until the class is
    // defined, assignable.
    //
    class_binding,

    //
    // The name of a class inside its own body: EMPTY until the class constructor exists, never
    // assignable.
    //
    class_name,

    //
    // A function declaration: holds its function from the start of its scope, assignable.
    //
    function_declaration,

    //
    // A parameter: assignable. In a parameter list with defaults, patterns or a rest parameter it
    // is EMPTY until its own parameter is bound.
    //
    parameter,

    //
    // The binding of a catch clause, assignable.
    //
    catch_parameter,

    //
    // The name of a function expression inside its own body: always the function, never
    // assignable.
    //
    function_name,

    //
    // An imported name: the exporter's cell, never assignable.
    //
    import_binding,

    //
    // The hidden binding `export default <expression>` stores its value in: EMPTY until the
    // export runs.
    //
    default_export,

    //
    // A private name of a class, `#name`: holds the private name value the class creates.
    //
    private_name,

    //
    // A value a class keeps for its field initializers: a computed field key, or the function
    // of a private method.
    //
    class_hidden,

    //
    // The `this` of a function, which an arrow function inside it reads.
    //
    this_value,

    //
    // The `new.target` of a function, which an arrow function inside it reads.
    //
    new_target,

    //
    // The arguments object of a function.
    //
    arguments_object,

    //
    // The object `super.name` looks up from in a method, which an arrow function inside it reads.
    //
    home_object,

    //
    // The function itself, which an arrow function inside a derived constructor passes to
    // `super(...)`.
    //
    active_function,

    //
    // The object a `with` statement looks names up in, its expression's value converted to an
    // object, set before its body runs.
    //
    with_object,
};

//
// One binding.
//
pub const Binding = struct {
    //
    // The name, borrowed from the tree's strings. Empty for the hidden kinds.
    //
    name: []const u8,

    //
    // What declared it.
    //
    kind: BindingKind,

    //
    // The scope it belongs to.
    //
    scope: u32,

    //
    // The binding declared before it in the same scope, so a scope's bindings form a list, newest
    // first.
    //
    next_in_scope: u32,

    //
    // The binding with the same name that it hides while its scope is open, restored when the
    // scope closes.
    //
    shadowed: u32,

    //
    // The node after which a read in the declaring function needs no check for EMPTY: the
    // declaration, which comes before every node of the code after it, because the parser adds a
    // node after its children. no_index when every read is checked.
    //
    initialized_after: NodeIndex,

    //
    // The node that declared it: the function declaration of a function_declaration binding, the
    // class node of a class name, the parameter node of a parameter.
    //
    declaration_node: NodeIndex,

    //
    // Whether a function other than the one that declares it uses it, so it lives in a heap
    // environment.
    //
    is_captured: bool,

    //
    // The slot of the binding in its scope's environment, when it is captured.
    //
    environment_index: u32,

    //
    // The module-local program cell of a binding at the top level of the module, or of an import
    // (a placeholder id below Analysis.import_count). no_index otherwise.
    //
    global: u32,
};

//
// What kind of scope a scope is.
//
pub const ScopeKind = enum {
    //
    // The top level of the module, whose bindings are program cells.
    //
    module,

    //
    // A function's parameters and, unless the parameters have expressions, its body.
    //
    function,

    //
    // The var declarations of a function body whose parameters have expressions, which ECMA-262
    // keeps apart from the parameters.
    //
    function_body,

    //
    // A block, or the cases of a switch.
    //
    block,

    //
    // The cases of a switch, where a case can jump past a declaration, so every read is checked.
    //
    switch_block,

    //
    // The binding of a catch clause.
    //
    catch_clause,

    //
    // The let or const bindings in the head of a for, for-in or for-of loop.
    //
    for_head,

    //
    // The body of a class: its inner name, its private names and its hidden values.
    //
    class,

    //
    // The hidden function a class runs to define the fields of each new instance, or its static
    // fields and static blocks, where `this` is the object being defined.
    //
    class_initializer,

    //
    // A class static block, which runs as a function of its own.
    //
    static_block,

    //
    // The body of a `with` statement, whose one binding is the object it looks names up in.
    //
    with,
};

//
// One scope.
//
pub const Scope = struct {
    //
    // What kind of scope.
    //
    kind: ScopeKind,

    //
    // The scope around it, or no_index for the module.
    //
    parent: u32,

    //
    // The scope of the function it is in: itself for a function, class_initializer, static_block
    // or module scope.
    //
    function: u32,

    //
    // The newest binding of the scope, or no_index.
    //
    first_binding: u32,

    //
    // How many captured bindings the scope has, the slot count of its environment. A scope with
    // none needs no environment.
    //
    environment_size: u32,

    //
    // The node of the scope: the function, block, catch clause, loop, switch, class or module item.
    //
    node: NodeIndex,

    //
    // For a function scope: whether it is an arrow function, which takes `this`, `new.target`,
    // `arguments` and `super` from the function around it.
    //
    is_arrow: bool,

    //
    // For a function scope: whether code in it or in a function inside it reads a captured binding
    // of a scope outside it, so the function reads the environment its closure was created with.
    //
    needs_closure_environment: bool,
};

//
// The result: every scope and binding of the module, and what each node maps to.
//
pub const Analysis = struct {
    //
    // Every scope, the module scope first.
    //
    scopes: std.ArrayList(Scope),

    //
    // Every binding.
    //
    bindings: std.ArrayList(Binding),

    //
    // For each node of the tree, by index: the binding an Identifier refers to or declares, the
    // scope a scope node opens (a class opens its two initializer scopes next), the body scope of
    // a function whose parameters have expressions from its body block, the hidden binding of a
    // class element, or no_index.
    //
    node_map: []u32,

    //
    // For each node of the tree, by index: for an Identifier that refers to a name from inside a
    // `with` statement's body, the innermost such `with` scope between it and the scope that
    // declares the name (or the module, for a name no scope declares), whose object the name is
    // looked up in first; no_index otherwise. with_object_of gives the scope's object binding,
    // and next_with the next `with` scope out.
    //
    with_map: []u32,

    //
    // How many imported bindings the module has: their placeholder global ids are 0 to
    // import_count - 1, in source order.
    //
    import_count: u32,

    //
    // The next free module-local global id after the imports, the namespace cell and the module's
    // top-level bindings, where lowering numbers its constant caches from.
    //
    global_count: u32,

    //
    // The module-local global id of the module's namespace cell.
    //
    namespace_global: u32,

    //
    // Whether `await` stands at the top level of the module.
    //
    has_top_level_await: bool,
};

//
// The state of the walk: the analysis being built, the tree, and the table that maps each name in
// scope to its innermost binding.
//
pub const Analyser = struct {
    //
    // The result being built.
    //
    analysis: *Analysis,

    //
    // The module's tree, read only.
    //
    tree: *const Tree,

    //
    // Each name in scope to its innermost binding.
    //
    names: std.StringHashMapUnmanaged(u32),

    //
    // Each private name in scope, without its `#`, to its innermost binding.
    //
    private_names: std.StringHashMapUnmanaged(u32),

    //
    // The scope the walk is in.
    //
    scope: u32,
};

//
// Analyses the module whose top-level items, in source order, are `items` in `tree`, and fills in
// `analysis`, which the caller frees with deinit_analysis.
//
pub fn analyse_module(
    gpa: Allocator,
    tree: *const Tree,
    items: []const NodeIndex,
    analysis: *Analysis,
) Allocator.Error!void {
    assert(tree.nodes.items.len < no_index);

    analysis.* = .{
        .scopes = .empty,
        .bindings = .empty,
        .node_map = &.{},
        .with_map = &.{},
        .import_count = 0,
        .global_count = 0,
        .namespace_global = 0,
        .has_top_level_await = false,
    };
    errdefer deinit_analysis(gpa, analysis);
    analysis.node_map = try gpa.alloc(u32, tree.nodes.items.len);
    @memset(analysis.node_map, no_index);
    analysis.with_map = try gpa.alloc(u32, tree.nodes.items.len);
    @memset(analysis.with_map, no_index);

    var analyser: Analyser = .{
        .analysis = analysis,
        .tree = tree,
        .names = .empty,
        .private_names = .empty,
        .scope = no_index,
    };
    defer analyser.names.deinit(gpa);
    defer analyser.private_names.deinit(gpa);

    const module_scope = try open_scope(gpa, &analyser, .module, no_index);
    assert(module_scope == 0);
    try __analyse_module_declare(gpa, &analyser, items);
    for (items) |item| {
        try analyse_node(gpa, &analyser, item);
    }
    close_scope(&analyser);
    capture_mapped_parameters(analyser.tree, analysis);
    assign_environment_slots(analysis);
    assert(analyser.scope == no_index);
}

//
// Frees what `analysis` owns.
//
pub fn deinit_analysis(gpa: Allocator, analysis: *Analysis) void {
    assert(analysis.scopes.items.len <= analysis.scopes.capacity);

    analysis.scopes.deinit(gpa);
    analysis.bindings.deinit(gpa);
    gpa.free(analysis.node_map);
    gpa.free(analysis.with_map);
    analysis.* = undefined;
}

//
// Declares the module's bindings: the imports first, so their placeholder global ids come first,
// then the namespace cell, then the declarations and var declarations of the top level, each
// given a cell.
//
pub fn __analyse_module_declare(
    gpa: Allocator,
    analyser: *Analyser,
    items: []const NodeIndex,
) Allocator.Error!void {
    const analysis = analyser.analysis;
    assert(analysis.bindings.items.len == 0);

    for (items) |item| {
        const node = syntax_tree.node_at(analyser.tree, item);
        if (node.data == .import_declaration) {
            const specifiers = node.data.import_declaration.specifiers;
            for (syntax_tree.node_list_items(analyser.tree, specifiers)) |specifier| {
                const local = __import_specifier_local(analyser.tree, specifier);
                const binding = try declare_name(gpa, analyser, local, .import_binding);
                analysis.bindings.items[binding].global = analysis.import_count;
                analysis.import_count += 1;
            }
        }
    }
    analysis.namespace_global = analysis.import_count;
    analysis.global_count = analysis.import_count + 1;
    try declare_lexical(gpa, analyser, items, true);
    for (items) |item| {
        try declare_var_names(gpa, analyser, item);
    }
    var binding = analysis.scopes.items[0].first_binding;
    while (binding != no_index) {
        const record = &analysis.bindings.items[binding];
        if (record.kind != .import_binding) {
            record.global = analysis.global_count;
            analysis.global_count += 1;
        }
        binding = record.next_in_scope;
    }
    assert(analysis.global_count > analysis.import_count);
}

//
// Returns the local Identifier node of an import specifier of any kind.
//
pub fn __import_specifier_local(tree: *const Tree, specifier: NodeIndex) NodeIndex {
    const node = syntax_tree.node_at(tree, specifier);
    switch (node.data) {
        .import_specifier => |fields| return fields.local,
        .import_default_specifier => |local| return local,
        else => return node.data.import_namespace_specifier,
    }
}

//
// Opens a scope of `kind` for `node` inside the current one and makes it current. Returns its
// index.
//
pub fn open_scope(
    gpa: Allocator,
    analyser: *Analyser,
    kind: ScopeKind,
    node: NodeIndex,
) Allocator.Error!u32 {
    const analysis = analyser.analysis;
    const index: u32 = @intCast(analysis.scopes.items.len);
    var function = index;
    if (analyser.scope != no_index) {
        switch (kind) {
            .module, .function, .class_initializer, .static_block => {},
            else => function = analysis.scopes.items[analyser.scope].function,
        }
    }
    try analysis.scopes.append(gpa, .{
        .kind = kind,
        .parent = analyser.scope,
        .function = function,
        .first_binding = no_index,
        .environment_size = 0,
        .node = node,
        .is_arrow = false,
        .needs_closure_environment = false,
    });
    analyser.scope = index;
    assert(analysis.scopes.items.len == index + 1);
    return index;
}

//
// Closes the current scope: makes each of its names refer again to the binding it hid, and makes
// the scope around it current.
//
pub fn close_scope(analyser: *Analyser) void {
    const analysis = analyser.analysis;
    assert(analyser.scope != no_index);

    const scope = &analysis.scopes.items[analyser.scope];
    var binding = scope.first_binding;
    while (binding != no_index) {
        const record = &analysis.bindings.items[binding];
        __close_scope_restore(analyser, record);
        binding = record.next_in_scope;
    }
    analyser.scope = scope.parent;
}

//
// Makes the name of `record` refer again to the binding it hid, in the table it was declared in.
//
pub fn __close_scope_restore(analyser: *Analyser, record: *const Binding) void {
    if (record.name.len == 0) {
        return;
    }
    var table = &analyser.names;
    if (record.kind == .private_name) {
        table = &analyser.private_names;
    }
    if (record.shadowed == no_index) {
        _ = table.remove(record.name);
    } else {
        table.putAssumeCapacity(record.name, record.shadowed);
    }
}

//
// Adds a binding of `kind` named `name` to the current scope, hiding any binding of that name
// around it. Hidden kinds have an empty name and are not looked up by name. Returns its index.
//
pub fn add_binding(
    gpa: Allocator,
    analyser: *Analyser,
    name: []const u8,
    kind: BindingKind,
    declaration_node: NodeIndex,
) Allocator.Error!u32 {
    const analysis = analyser.analysis;
    assert(analyser.scope != no_index);

    const index: u32 = @intCast(analysis.bindings.items.len);
    const scope = &analysis.scopes.items[analyser.scope];
    var shadowed: u32 = no_index;
    if (name.len > 0) {
        var table = &analyser.names;
        if (kind == .private_name) {
            table = &analyser.private_names;
        }
        const entry = try table.getOrPut(gpa, name);
        if (entry.found_existing) {
            shadowed = entry.value_ptr.*;
        }
        entry.value_ptr.* = index;
    }
    try analysis.bindings.append(gpa, .{
        .name = name,
        .kind = kind,
        .scope = analyser.scope,
        .next_in_scope = scope.first_binding,
        .shadowed = shadowed,
        .initialized_after = no_index,
        .declaration_node = declaration_node,
        .is_captured = false,
        .environment_index = no_index,
        .global = no_index,
    });
    scope.first_binding = index;
    assert(analysis.bindings.items.len == index + 1);
    return index;
}

//
// Declares the Identifier `identifier` as a binding of `kind` in the current scope and maps the
// node to it. A var-like declaration (var, function declaration) of a name the scope already
// declares var-like reuses that binding, as ECMA-262 does. Returns the binding.
//
pub fn declare_name(
    gpa: Allocator,
    analyser: *Analyser,
    identifier: NodeIndex,
    kind: BindingKind,
) Allocator.Error!u32 {
    const analysis = analyser.analysis;
    const node = syntax_tree.node_at(analyser.tree, identifier);
    const name = syntax_tree.string_bytes(analyser.tree, node.data.identifier);
    assert(name.len > 0);

    // A function of non-strict code may repeat a parameter's name, which the parser allows only
    // there: every parameter of that name is the one binding, the last one's value winning.
    if (kind == .parameter) {
        if (analyser.names.get(name)) |existing| {
            const record = &analysis.bindings.items[existing];
            if (record.scope == analyser.scope and record.kind == .parameter) {
                analysis.node_map[identifier] = existing;
                return existing;
            }
        }
    }
    if (kind == .var_binding or kind == .function_declaration) {
        if (analyser.names.get(name)) |existing| {
            const record = &analysis.bindings.items[existing];
            if (record.scope == analyser.scope and __declare_name_is_var_like(record.kind)) {
                const is_overridden = record.kind == .var_binding or
                    record.kind == .arguments_object;
                if (kind == .function_declaration and is_overridden) {
                    record.kind = .function_declaration;
                }
                analysis.node_map[identifier] = existing;
                return existing;
            }
        }
    }
    // `var arguments` in a function is the binding that holds the function's arguments object,
    // which the var does not reset, as ECMA-262's FunctionDeclarationInstantiation leaves a var
    // of a parameter binding's name alone. A parameter or function declaration of the name, which
    // the branches above reuse, takes the binding's place instead.
    var declared_kind = kind;
    if (kind == .var_binding and std.mem.eql(u8, name, "arguments") and
        __declare_name_is_arguments_scope(analyser))
    {
        declared_kind = .arguments_object;
    }
    const binding = try add_binding(gpa, analyser, name, declared_kind, identifier);
    analysis.node_map[identifier] = binding;
    return binding;
}

//
// Returns whether a binding of `kind` is one a var or function declaration of the same name in
// the same scope shares.
//
pub fn __declare_name_is_var_like(kind: BindingKind) bool {
    return kind == .var_binding or kind == .function_declaration or kind == .parameter or
        kind == .arguments_object;
}

//
// Returns whether the current scope is the scope of a function that has an arguments object: a
// function that is not an arrow function, whose var declarations it holds.
//
pub fn __declare_name_is_arguments_scope(analyser: *const Analyser) bool {
    const scope = analyser.analysis.scopes.items[analyser.scope];
    return scope.kind == .function and !scope.is_arrow and scope.function == analyser.scope;
}

//
// Declares the let, const, class and function declarations among `statements` in the current
// scope. With `is_module`, also the declarations exported by `export` and `export default`.
//
pub fn declare_lexical(
    gpa: Allocator,
    analyser: *Analyser,
    statements: []const NodeIndex,
    is_module: bool,
) Allocator.Error!void {
    for (statements) |statement| {
        var declaration = statement;
        const node = syntax_tree.node_at(analyser.tree, statement);
        if (is_module) {
            switch (node.data) {
                .export_named_declaration => |fields| {
                    declaration = fields.declaration orelse continue;
                },
                .export_default_declaration => |inner| {
                    try __declare_lexical_default(gpa, analyser, statement, inner);
                    continue;
                },
                else => {},
            }
        }
        try __declare_lexical_one(gpa, analyser, declaration);
    }
}

//
// Declares what `export default` declares: a named function or class under its name, an anonymous
// function as the hidden default binding initialized with the scope, anything else as the hidden
// default binding, EMPTY until the export runs. The export node maps to the hidden binding.
//
pub fn __declare_lexical_default(
    gpa: Allocator,
    analyser: *Analyser,
    export_node: NodeIndex,
    inner: NodeIndex,
) Allocator.Error!void {
    const node = syntax_tree.node_at(analyser.tree, inner);
    switch (node.data) {
        .function_declaration => |function| {
            if (function.id != null) {
                try __declare_lexical_one(gpa, analyser, inner);
                return;
            }
            const binding = try add_binding(gpa, analyser, "", .function_declaration, inner);
            analyser.analysis.node_map[export_node] = binding;
        },
        .class_declaration => |class| {
            if (class.id != null) {
                try __declare_lexical_one(gpa, analyser, inner);
                return;
            }
            const binding = try add_binding(gpa, analyser, "", .default_export, export_node);
            analyser.analysis.node_map[export_node] = binding;
            analyser.analysis.bindings.items[binding].initialized_after = export_node;
        },
        else => {
            const binding = try add_binding(gpa, analyser, "", .default_export, export_node);
            analyser.analysis.node_map[export_node] = binding;
            analyser.analysis.bindings.items[binding].initialized_after = export_node;
        },
    }
}

//
// Declares the bindings of one statement when it is a let, const, using, await using, class or
// function declaration. Only a `let` binding can be assigned.
//
pub fn __declare_lexical_one(
    gpa: Allocator,
    analyser: *Analyser,
    statement: NodeIndex,
) Allocator.Error!void {
    const node = syntax_tree.node_at(analyser.tree, statement);
    switch (node.data) {
        .variable_declaration => |declaration| {
            if (declaration.kind == .@"var") {
                return;
            }
            var kind: BindingKind = .let_binding;
            if (declaration.kind != .let) {
                kind = .const_binding;
            }
            const declarators = syntax_tree.node_list_items(
                analyser.tree,
                declaration.declarations,
            );
            for (declarators) |declarator| {
                const target = syntax_tree.node_at(analyser.tree, declarator);
                const first = analyser.analysis.bindings.items.len;
                try declare_pattern(gpa, analyser, target.data.variable_declarator.id, kind);
                __declare_lexical_set_after(analyser, first, statement);
            }
        },
        .class_declaration => |class| {
            const id = class.id orelse return;
            const binding = try declare_name(gpa, analyser, id, .class_binding);
            analyser.analysis.bindings.items[binding].initialized_after = statement;
        },
        .function_declaration => |function| {
            const id = function.id orelse return;
            const binding = try declare_name(gpa, analyser, id, .function_declaration);
            analyser.analysis.bindings.items[binding].declaration_node = statement;
        },
        else => {},
    }
}

//
// Sets initialized_after to `node` on every binding added since index `first`.
//
pub fn __declare_lexical_set_after(analyser: *Analyser, first: usize, node: NodeIndex) void {
    const bindings = analyser.analysis.bindings.items;
    assert(first <= bindings.len);

    for (bindings[first..]) |*binding| {
        binding.initialized_after = node;
    }
}

//
// Declares every name a binding pattern binds as `kind` in the current scope.
//
pub fn declare_pattern(
    gpa: Allocator,
    analyser: *Analyser,
    pattern: NodeIndex,
    kind: BindingKind,
) Allocator.Error!void {
    try stack_guard.check(syntax_tree.node_at(analyser.tree, pattern).location);
    const node = syntax_tree.node_at(analyser.tree, pattern);
    switch (node.data) {
        .object_pattern => |properties| {
            for (syntax_tree.node_list_items(analyser.tree, properties)) |property| {
                const entry = syntax_tree.node_at(analyser.tree, property);
                switch (entry.data) {
                    .rest_element => |target| try declare_pattern(gpa, analyser, target, kind),
                    else => {
                        const value = entry.data.property.value;
                        try declare_pattern(gpa, analyser, value, kind);
                    },
                }
            }
        },
        .array_pattern => |elements| {
            for (syntax_tree.node_list_items(analyser.tree, elements)) |element| {
                try declare_pattern(gpa, analyser, element, kind);
            }
        },
        .rest_element => |target| try declare_pattern(gpa, analyser, target, kind),
        .assignment_pattern => |fields| try declare_pattern(gpa, analyser, fields.left, kind),
        .array_hole => {},
        else => {
            _ = try declare_name(gpa, analyser, pattern, kind);
        },
    }
}

//
// Declares, in the current scope, every name a var declaration anywhere in `statement` binds,
// looking into blocks, loops, labels, try and switch but never into functions or classes, as
// ECMA-262's VarDeclaredNames does.
//
pub fn declare_var_names(
    gpa: Allocator,
    analyser: *Analyser,
    statement: NodeIndex,
) Allocator.Error!void {
    try stack_guard.check(syntax_tree.node_at(analyser.tree, statement).location);
    const tree = analyser.tree;
    const node = syntax_tree.node_at(tree, statement);
    switch (node.data) {
        .variable_declaration => |declaration| {
            if (declaration.kind != .@"var") {
                return;
            }
            for (syntax_tree.node_list_items(tree, declaration.declarations)) |declarator| {
                const target = syntax_tree.node_at(tree, declarator).data.variable_declarator.id;
                try declare_pattern(gpa, analyser, target, .var_binding);
            }
        },
        .block_statement => |statements| {
            for (syntax_tree.node_list_items(tree, statements)) |inner| {
                try declare_var_names(gpa, analyser, inner);
            }
        },
        .if_statement => |fields| {
            try declare_var_names(gpa, analyser, fields.consequent);
            if (fields.alternate) |alternate| {
                try declare_var_names(gpa, analyser, alternate);
            }
        },
        .for_statement => |fields| {
            if (fields.init) |init| {
                try declare_var_names(gpa, analyser, init);
            }
            try declare_var_names(gpa, analyser, fields.body);
        },
        .for_in_statement => |fields| {
            try declare_var_names(gpa, analyser, fields.left);
            try declare_var_names(gpa, analyser, fields.body);
        },
        .for_of_statement => |fields| {
            try declare_var_names(gpa, analyser, fields.left);
            try declare_var_names(gpa, analyser, fields.body);
        },
        .while_statement => |fields| try declare_var_names(gpa, analyser, fields.body),
        .do_while_statement => |fields| try declare_var_names(gpa, analyser, fields.body),
        .with_statement => |fields| try declare_var_names(gpa, analyser, fields.body),
        .labeled_statement => |fields| try declare_var_names(gpa, analyser, fields.body),
        .try_statement => |fields| {
            try declare_var_names(gpa, analyser, fields.block);
            if (fields.handler) |handler| {
                const clause = syntax_tree.node_at(tree, handler).data.catch_clause;
                try declare_var_names(gpa, analyser, clause.body);
            }
            if (fields.finalizer) |finalizer| {
                try declare_var_names(gpa, analyser, finalizer);
            }
        },
        .switch_statement => |fields| {
            for (syntax_tree.node_list_items(tree, fields.cases)) |case| {
                const consequent = syntax_tree.node_at(tree, case).data.switch_case.consequent;
                for (syntax_tree.node_list_items(tree, consequent)) |inner| {
                    try declare_var_names(gpa, analyser, inner);
                }
            }
        },
        .export_named_declaration => |fields| {
            if (fields.declaration) |declaration| {
                try declare_var_names(gpa, analyser, declaration);
            }
        },
        else => {},
    }
}

//
// Returns the binding `name` refers to in the current scope, or no_index when no scope declares
// it.
//
pub fn lookup_name(analyser: *const Analyser, name: []const u8) u32 {
    assert(name.len > 0);

    return analyser.names.get(name) orelse no_index;
}

//
// Records that code in the current function uses `binding`: when the binding belongs to another
// function and is not a program cell, marks it captured and marks every function from the
// current one out to the binding's own as reading its closure environment.
//
pub fn use_binding(analyser: *Analyser, binding: u32) void {
    const analysis = analyser.analysis;
    assert(binding < analysis.bindings.items.len);

    const record = &analysis.bindings.items[binding];
    if (record.global != no_index) {
        return;
    }
    const target_function = analysis.scopes.items[record.scope].function;
    var function = analysis.scopes.items[analyser.scope].function;
    if (function == target_function) {
        return;
    }
    record.is_captured = true;
    while (function != target_function) {
        const scope = &analysis.scopes.items[function];
        assert(scope.parent != no_index);
        scope.needs_closure_environment = true;
        function = analysis.scopes.items[scope.parent].function;
    }
}

//
// Returns the function scope `this`, `new.target`, `arguments` and `super` belong to from the
// current scope: the nearest function scope that is not an arrow function.
//
pub fn this_function_scope(analyser: *const Analyser) u32 {
    const scopes = analyser.analysis.scopes.items;
    var function = scopes[analyser.scope].function;
    while (scopes[function].is_arrow) {
        assert(scopes[function].parent != no_index);
        function = scopes[scopes[function].parent].function;
    }
    assert(!scopes[function].is_arrow);
    return function;
}

//
// Returns the hidden binding of `kind` that function scope `function` keeps, adding it the first
// time. The binding belongs to the function's own scope.
//
pub fn function_value_binding(
    gpa: Allocator,
    analyser: *Analyser,
    function: u32,
    kind: BindingKind,
) Allocator.Error!u32 {
    const analysis = analyser.analysis;
    var binding = analysis.scopes.items[function].first_binding;
    while (binding != no_index) {
        if (analysis.bindings.items[binding].kind == kind) {
            return binding;
        }
        binding = analysis.bindings.items[binding].next_in_scope;
    }
    const saved = analyser.scope;
    analyser.scope = function;
    defer analyser.scope = saved;
    const added = try add_binding(gpa, analyser, "", kind, analysis.scopes.items[function].node);
    assert(analysis.bindings.items[added].kind == kind);
    return added;
}

//
// Records a use of the `kind` value (`this`, `new.target`, the home object or the active
// function) of the function `this` belongs to, from an arrow function: the value then lives in a
// binding the arrow captures. A use in the function itself needs no binding.
//
pub fn use_function_value(
    gpa: Allocator,
    analyser: *Analyser,
    kind: BindingKind,
) Allocator.Error!void {
    const function = this_function_scope(analyser);
    const scopes = analyser.analysis.scopes.items;
    if (scopes[analyser.scope].function == function) {
        return;
    }
    if (scopes[function].kind == .module) {
        return;
    }
    const binding = try function_value_binding(gpa, analyser, function, kind);
    use_binding(analyser, binding);
}

//
// Resolves the Identifier `identifier` used as a reference: maps it to its binding and records
// the use, or to the arguments object of its function for `arguments`, or leaves it unresolved
// for a global.
//
pub fn resolve_reference(
    gpa: Allocator,
    analyser: *Analyser,
    identifier: NodeIndex,
) Allocator.Error!void {
    const node = syntax_tree.node_at(analyser.tree, identifier);
    const name = syntax_tree.string_bytes(analyser.tree, node.data.identifier);
    var binding = lookup_name(analyser, name);
    if (std.mem.eql(u8, name, "arguments")) {
        // `arguments` names the arguments object of the nearest function that is not an arrow
        // function, unless a binding of that name inside that function hides it. A binding of
        // the name around the function does not.
        const function = this_function_scope(analyser);
        const is_function = analyser.analysis.scopes.items[function].kind == .function;
        if (is_function and !__resolve_reference_is_inside(analyser, binding, function)) {
            binding = try function_value_binding(gpa, analyser, function, .arguments_object);
        }
    }
    try __resolve_reference_note_with(analyser, identifier, binding);
    if (binding == no_index) {
        return;
    }
    analyser.analysis.node_map[identifier] = binding;
    use_binding(analyser, binding);
}

//
// Records in with_map the innermost `with` scope between the current scope and the scope of
// `binding` (the module for no_index, a name no scope declares), and marks the object binding of
// every such `with` scope used, since the reference reads each of them, as ECMA-262's
// ResolveBinding asks each object environment from the innermost out.
//
pub fn __resolve_reference_note_with(analyser: *Analyser, identifier: NodeIndex, binding: u32) Allocator.Error!void {
    const analysis = analyser.analysis;
    var target: u32 = no_index;
    if (binding != no_index) {
        target = analysis.bindings.items[binding].scope;
    }
    var scope = analyser.scope;
    while (scope != no_index and scope != target) : (scope = analysis.scopes.items[scope].parent) {
        if (analysis.scopes.items[scope].kind != .with) {
            continue;
        }
        if (analysis.with_map[identifier] == no_index) {
            analysis.with_map[identifier] = scope;
        }
        use_binding(analyser, with_object_of(analysis, scope));
    }
}

//
// Returns the object binding of the `with` scope `scope`, its only binding.
//
pub fn with_object_of(analysis: *const Analysis, scope: u32) u32 {
    const record = analysis.scopes.items[scope];
    assert(record.kind == .with);
    const binding = record.first_binding;
    assert(binding != no_index);
    assert(analysis.bindings.items[binding].kind == .with_object);
    return binding;
}

//
// Returns the next `with` scope out from `scope`, stopping before the scope `target` (no_index for
// none), or no_index when there is none.
//
pub fn next_with(analysis: *const Analysis, scope: u32, target: u32) u32 {
    var current = analysis.scopes.items[scope].parent;
    while (current != no_index and current != target) : (current = analysis.scopes.items[current].parent) {
        if (analysis.scopes.items[current].kind == .with) {
            return current;
        }
    }
    return no_index;
}

//
// Analyses a `with` statement: its object in the current scope, then its body in a `with` scope
// holding the object binding, which is set before the body runs.
//
pub fn analyse_with(
    gpa: Allocator,
    analyser: *Analyser,
    node: NodeIndex,
    fields: syntax_tree.With,
) Allocator.Error!void {
    try analyse_node(gpa, analyser, fields.object);
    const scope = try open_scope(gpa, analyser, .with, node);
    analyser.analysis.node_map[node] = scope;
    const binding = try add_binding(gpa, analyser, "", .with_object, node);
    analyser.analysis.bindings.items[binding].initialized_after = fields.object;
    try analyse_node(gpa, analyser, fields.body);
    close_scope(analyser);
}

//
// Returns whether `binding`, no_index for none, belongs to a scope from the current one out to
// the scope `function`, which holds the current one.
//
pub fn __resolve_reference_is_inside(analyser: *const Analyser, binding: u32, function: u32) bool {
    if (binding == no_index) {
        return false;
    }
    const scopes = analyser.analysis.scopes.items;
    const target = analyser.analysis.bindings.items[binding].scope;
    var scope = analyser.scope;
    while (true) {
        if (scope == target) {
            return true;
        }
        if (scope == function) {
            return false;
        }
        assert(scopes[scope].parent != no_index);
        scope = scopes[scope].parent;
    }
}

//
// Resolves the PrivateIdentifier `identifier` to the private name binding of the class that
// declares it and records the use.
//
pub fn resolve_private_name(analyser: *Analyser, identifier: NodeIndex) void {
    const node = syntax_tree.node_at(analyser.tree, identifier);
    const name = syntax_tree.string_bytes(analyser.tree, node.data.private_identifier);
    const binding = analyser.private_names.get(name) orelse return;
    analyser.analysis.node_map[identifier] = binding;
    use_binding(analyser, binding);
}

//
// Walks `node` and everything in it: opens and closes the scopes it holds, declares their
// bindings and resolves every name.
//
pub fn analyse_node(
    gpa: Allocator,
    analyser: *Analyser,
    node_index: NodeIndex,
) Allocator.Error!void {
    try stack_guard.check(syntax_tree.node_at(analyser.tree, node_index).location);
    const tree = analyser.tree;
    const node = syntax_tree.node_at(tree, node_index);
    assert(node.data != .method_definition and node.data != .property_definition);
    assert(node.data != .static_block and node.data != .export_specifier);
    switch (node.data) {
        .identifier => try resolve_reference(gpa, analyser, node_index),
        .private_identifier => resolve_private_name(analyser, node_index),
        .string_literal,
        .numeric_literal,
        .bigint_literal,
        .boolean_literal,
        .null_literal,
        .regular_expression_literal,
        .array_hole,
        .empty_statement,
        .debugger_statement,
        .template_element,
        .import_attribute,
        .method_definition,
        .property_definition,
        .static_block,
        .import_specifier,
        .import_default_specifier,
        .import_namespace_specifier,
        .export_specifier,
        .break_statement,
        .continue_statement,
        .export_all_declaration,
        => {},
        .this_expression => try use_function_value(gpa, analyser, .this_value),
        .super => {
            try use_function_value(gpa, analyser, .this_value);
            try use_function_value(gpa, analyser, .home_object);
        },
        .array_expression,
        .array_pattern,
        .sequence_expression,
        .object_expression,
        .object_pattern,
        => |list| try analyse_list(gpa, analyser, list),
        .property => |fields| {
            if (fields.is_computed) {
                try analyse_node(gpa, analyser, fields.key);
            }
            if (fields.value != fields.key or fields.is_computed) {
                try analyse_node(gpa, analyser, fields.value);
            } else {
                try resolve_reference(gpa, analyser, fields.value);
            }
        },
        .function_expression, .function_declaration => |function| {
            try analyse_function(gpa, analyser, node_index, function);
        },
        .arrow_function_expression => |arrow| try analyse_arrow(gpa, analyser, node_index, arrow),
        .class_expression, .class_declaration => |class| {
            try analyse_class(gpa, analyser, node_index, class);
        },
        .template_literal => |fields| try analyse_list(gpa, analyser, fields.expressions),
        .tagged_template_expression => |fields| {
            try analyse_node(gpa, analyser, fields.tag);
            try analyse_node(gpa, analyser, fields.quasi);
        },
        .member_expression => |fields| {
            try analyse_node(gpa, analyser, fields.object);
            if (fields.is_computed) {
                try analyse_node(gpa, analyser, fields.property);
            } else {
                const property = syntax_tree.node_at(tree, fields.property);
                if (property.data == .private_identifier) {
                    resolve_private_name(analyser, fields.property);
                }
            }
        },
        .call_expression => |fields| {
            const callee = syntax_tree.node_at(tree, fields.callee);
            if (callee.data == .super) {
                try use_function_value(gpa, analyser, .this_value);
                try use_function_value(gpa, analyser, .new_target);
                try use_function_value(gpa, analyser, .active_function);
            } else {
                try analyse_node(gpa, analyser, fields.callee);
            }
            try analyse_list(gpa, analyser, fields.arguments);
        },
        .chain_expression => |inner| try analyse_node(gpa, analyser, inner),
        .new_expression => |fields| {
            try analyse_node(gpa, analyser, fields.callee);
            try analyse_list(gpa, analyser, fields.arguments);
        },
        .meta_property => |fields| {
            const meta = syntax_tree.node_at(tree, fields.meta);
            const name = syntax_tree.string_bytes(tree, meta.data.identifier);
            if (std.mem.eql(u8, name, "new")) {
                try use_function_value(gpa, analyser, .new_target);
            }
        },
        .import_expression => |fields| {
            try analyse_node(gpa, analyser, fields.source);
            if (fields.options) |options| {
                try analyse_node(gpa, analyser, options);
            }
        },
        .update_expression => |fields| try analyse_node(gpa, analyser, fields.argument),
        .unary_expression => |fields| try analyse_node(gpa, analyser, fields.argument),
        .binary_expression, .logical_expression => try __analyse_node_chain(gpa, analyser, node_index),
        .conditional_expression => |fields| {
            // A chain, `a ? b : c ? d : e`, takes one turn of the loop for each condition, so its
            // length takes no stack.
            var chain = fields;
            while (true) {
                try analyse_node(gpa, analyser, chain.test_expression);
                try analyse_node(gpa, analyser, chain.consequent);
                const alternate = syntax_tree.node_at(tree, chain.alternate).data;
                if (alternate != .conditional_expression) {
                    break;
                }
                chain = alternate.conditional_expression;
            }
            try analyse_node(gpa, analyser, chain.alternate);
        },
        .assignment_expression => |fields| {
            try analyse_node(gpa, analyser, fields.left);
            try analyse_node(gpa, analyser, fields.right);
        },
        .assignment_pattern => |fields| {
            try analyse_node(gpa, analyser, fields.left);
            try analyse_node(gpa, analyser, fields.right);
        },
        .yield_expression => |fields| {
            if (fields.argument) |argument| {
                try analyse_node(gpa, analyser, argument);
            }
        },
        .await_expression => |argument| {
            __analyse_node_note_await(analyser);
            try analyse_node(gpa, analyser, argument);
        },
        .spread_element, .rest_element, .expression_statement, .throw_statement => |inner| {
            try analyse_node(gpa, analyser, inner);
        },
        .return_statement => |argument| {
            if (argument) |inner| {
                try analyse_node(gpa, analyser, inner);
            }
        },
        .block_statement => |statements| try analyse_block(gpa, analyser, node_index, statements),
        .labeled_statement => |fields| try analyse_node(gpa, analyser, fields.body),
        .if_statement => |fields| {
            try analyse_node(gpa, analyser, fields.test_expression);
            try analyse_node(gpa, analyser, fields.consequent);
            if (fields.alternate) |alternate| {
                try analyse_node(gpa, analyser, alternate);
            }
        },
        .switch_statement => |fields| try analyse_switch(gpa, analyser, node_index, fields),
        .switch_case => |fields| {
            if (fields.test_expression) |test_expression| {
                try analyse_node(gpa, analyser, test_expression);
            }
            try analyse_list(gpa, analyser, fields.consequent);
        },
        .try_statement => |fields| {
            try analyse_node(gpa, analyser, fields.block);
            if (fields.handler) |handler| {
                try analyse_node(gpa, analyser, handler);
            }
            if (fields.finalizer) |finalizer| {
                try analyse_node(gpa, analyser, finalizer);
            }
        },
        .catch_clause => |fields| try analyse_catch(gpa, analyser, node_index, fields),
        .with_statement => |fields| try analyse_with(gpa, analyser, node_index, fields),
        .while_statement => |fields| {
            try analyse_node(gpa, analyser, fields.test_expression);
            try analyse_node(gpa, analyser, fields.body);
        },
        .do_while_statement => |fields| {
            try analyse_node(gpa, analyser, fields.body);
            try analyse_node(gpa, analyser, fields.test_expression);
        },
        .for_statement => |fields| try analyse_for(gpa, analyser, node_index, fields),
        .for_in_statement => |fields| {
            try analyse_for_each(gpa, analyser, node_index, fields.left, fields.right, fields.body);
        },
        .for_of_statement => |fields| {
            if (fields.is_await) {
                __analyse_node_note_await(analyser);
            }
            try analyse_for_each(gpa, analyser, node_index, fields.left, fields.right, fields.body);
        },
        .variable_declaration => |fields| {
            if (fields.kind == .@"await using") {
                __analyse_node_note_await(analyser);
            }
            try analyse_list(gpa, analyser, fields.declarations);
        },
        .variable_declarator => |fields| {
            try analyse_node(gpa, analyser, fields.id);
            if (fields.init) |init| {
                try analyse_node(gpa, analyser, init);
            }
        },
        .import_declaration => {},
        .export_named_declaration => |fields| {
            if (fields.declaration) |declaration| {
                try analyse_node(gpa, analyser, declaration);
            } else if (fields.source == null) {
                for (syntax_tree.node_list_items(tree, fields.specifiers)) |specifier| {
                    const local = syntax_tree.node_at(tree, specifier).data.export_specifier.local;
                    try __analyse_node_export_local(gpa, analyser, local);
                }
            }
        },
        .export_default_declaration => |inner| try analyse_node(gpa, analyser, inner),
    }
}

//
// Analyses the operands of the binary or logical expression `node_index` from left to right. A
// chain, `a + b + c`, whose left operand is itself such an expression, takes one turn of a loop
// for each operator, so its length takes no stack.
//
pub fn __analyse_node_chain(
    gpa: Allocator,
    analyser: *Analyser,
    node_index: NodeIndex,
) Allocator.Error!void {
    // The right operands of the chain, last to first.
    var rights: std.ArrayList(NodeIndex) = .empty;
    defer rights.deinit(gpa);
    var first = node_index;
    while (true) {
        switch (syntax_tree.node_at(analyser.tree, first).data) {
            .binary_expression => |fields| {
                try rights.append(gpa, fields.right);
                first = fields.left;
            },
            .logical_expression => |fields| {
                try rights.append(gpa, fields.right);
                first = fields.left;
            },
            else => break,
        }
    }
    assert(rights.items.len > 0);
    try analyse_node(gpa, analyser, first);
    while (rights.pop()) |right| {
        try analyse_node(gpa, analyser, right);
    }
}

//
// Resolves the local name of `export { local }`, an Identifier or, only with `from`, a string.
//
pub fn __analyse_node_export_local(
    gpa: Allocator,
    analyser: *Analyser,
    local: NodeIndex,
) Allocator.Error!void {
    if (syntax_tree.node_at(analyser.tree, local).data == .identifier) {
        try resolve_reference(gpa, analyser, local);
    }
}

//
// Records an `await`, `for await` or `await using` at the current place: at the top level of the
// module it makes the module body async.
//
pub fn __analyse_node_note_await(analyser: *Analyser) void {
    const scopes = analyser.analysis.scopes.items;
    if (scopes[scopes[analyser.scope].function].kind == .module) {
        analyser.analysis.has_top_level_await = true;
    }
}

//
// Walks every node of `list`.
//
pub fn analyse_list(gpa: Allocator, analyser: *Analyser, list: NodeList) Allocator.Error!void {
    for (syntax_tree.node_list_items(analyser.tree, list)) |item| {
        try analyse_node(gpa, analyser, item);
    }
}

//
// Walks a block: opens a block scope when it declares anything lexically, maps the block to it,
// and walks its statements.
//
pub fn analyse_block(
    gpa: Allocator,
    analyser: *Analyser,
    node: NodeIndex,
    statements: NodeList,
) Allocator.Error!void {
    const items = syntax_tree.node_list_items(analyser.tree, statements);
    if (!has_lexical_declaration(analyser.tree, items)) {
        for (items) |item| {
            try analyse_node(gpa, analyser, item);
        }
        return;
    }
    const scope = try open_scope(gpa, analyser, .block, node);
    analyser.analysis.node_map[node] = scope;
    try declare_lexical(gpa, analyser, items, false);
    for (items) |item| {
        try analyse_node(gpa, analyser, item);
    }
    close_scope(analyser);
}

//
// Returns whether any of `statements` is a let, const, class or function declaration.
//
pub fn has_lexical_declaration(tree: *const Tree, statements: []const NodeIndex) bool {
    for (statements) |statement| {
        switch (syntax_tree.node_at(tree, statement).data) {
            .variable_declaration => |declaration| {
                if (declaration.kind != .@"var") {
                    return true;
                }
            },
            .class_declaration, .function_declaration => return true,
            else => {},
        }
    }
    return false;
}

//
// Walks a switch: the discriminant outside, then the cases in one switch scope when any case
// declares anything lexically.
//
pub fn analyse_switch(
    gpa: Allocator,
    analyser: *Analyser,
    node: NodeIndex,
    fields: syntax_tree.Switch,
) Allocator.Error!void {
    const tree = analyser.tree;
    try analyse_node(gpa, analyser, fields.discriminant);
    const cases = syntax_tree.node_list_items(tree, fields.cases);
    var has_declaration = false;
    for (cases) |case| {
        const consequent = syntax_tree.node_at(tree, case).data.switch_case.consequent;
        if (has_lexical_declaration(tree, syntax_tree.node_list_items(tree, consequent))) {
            has_declaration = true;
        }
    }
    if (!has_declaration) {
        try analyse_list(gpa, analyser, fields.cases);
        return;
    }
    const scope = try open_scope(gpa, analyser, .switch_block, node);
    analyser.analysis.node_map[node] = scope;
    for (cases) |case| {
        const consequent = syntax_tree.node_at(tree, case).data.switch_case.consequent;
        try declare_lexical(gpa, analyser, syntax_tree.node_list_items(tree, consequent), false);
    }
    try analyse_list(gpa, analyser, fields.cases);
    close_scope(analyser);
}

//
// Walks a catch clause: its parameter in a catch scope, then its block.
//
pub fn analyse_catch(
    gpa: Allocator,
    analyser: *Analyser,
    node: NodeIndex,
    fields: syntax_tree.CatchClause,
) Allocator.Error!void {
    const param = fields.param orelse {
        try analyse_node(gpa, analyser, fields.body);
        return;
    };
    const scope = try open_scope(gpa, analyser, .catch_clause, node);
    analyser.analysis.node_map[node] = scope;
    try declare_pattern(gpa, analyser, param, .catch_parameter);
    try analyse_pattern_expressions(gpa, analyser, param);
    try analyse_node(gpa, analyser, fields.body);
    close_scope(analyser);
}

//
// Walks the default values and computed keys of a binding pattern whose names are already
// declared, and maps each name in it to its binding.
//
pub fn analyse_pattern_expressions(
    gpa: Allocator,
    analyser: *Analyser,
    pattern: NodeIndex,
) Allocator.Error!void {
    try analyse_node(gpa, analyser, pattern);
}

//
// Walks a for statement: a for_head scope for a let or const head, then the head, test, update
// and body.
//
pub fn analyse_for(
    gpa: Allocator,
    analyser: *Analyser,
    node: NodeIndex,
    fields: syntax_tree.For,
) Allocator.Error!void {
    var has_scope = false;
    if (fields.init) |init| {
        const init_node = syntax_tree.node_at(analyser.tree, init);
        if (init_node.data == .variable_declaration and
            init_node.data.variable_declaration.kind != .@"var")
        {
            has_scope = true;
            const scope = try open_scope(gpa, analyser, .for_head, node);
            analyser.analysis.node_map[node] = scope;
            try __declare_lexical_one(gpa, analyser, init);
        }
        try analyse_node(gpa, analyser, init);
    }
    if (fields.test_expression) |test_expression| {
        try analyse_node(gpa, analyser, test_expression);
    }
    if (fields.update) |update| {
        try analyse_node(gpa, analyser, update);
    }
    try analyse_node(gpa, analyser, fields.body);
    if (has_scope) {
        close_scope(analyser);
    }
}

//
// Walks a for-in or for-of statement: a for_head scope for a let or const head, which also holds
// the expression after `in` or `of` (its names are in their TDZ there), then the body.
//
pub fn analyse_for_each(
    gpa: Allocator,
    analyser: *Analyser,
    node: NodeIndex,
    left: NodeIndex,
    right: NodeIndex,
    body: NodeIndex,
) Allocator.Error!void {
    const left_node = syntax_tree.node_at(analyser.tree, left);
    var has_scope = false;
    if (left_node.data == .variable_declaration and
        left_node.data.variable_declaration.kind != .@"var")
    {
        has_scope = true;
        const scope = try open_scope(gpa, analyser, .for_head, node);
        analyser.analysis.node_map[node] = scope;
        const first = analyser.analysis.bindings.items.len;
        try __declare_lexical_one(gpa, analyser, left);
        __declare_lexical_set_after(analyser, first, right);
    }
    try analyse_node(gpa, analyser, left);
    try analyse_node(gpa, analyser, right);
    try analyse_node(gpa, analyser, body);
    if (has_scope) {
        close_scope(analyser);
    }
}

//
// Returns whether a parameter list is simple: only plain names, no defaults, patterns or rest.
//
pub fn is_simple_parameter_list(tree: *const Tree, params: NodeList) bool {
    for (syntax_tree.node_list_items(tree, params)) |param| {
        if (syntax_tree.node_at(tree, param).data != .identifier) {
            return false;
        }
    }
    return true;
}

//
// Returns whether a parameter list has an expression in it: a default value or a computed key,
// which makes ECMA-262 keep the body's var declarations in a scope of their own.
//
pub fn has_parameter_expressions(tree: *const Tree, params: NodeList) bool {
    for (syntax_tree.node_list_items(tree, params)) |param| {
        if (__has_parameter_expressions_pattern(tree, param)) {
            return true;
        }
    }
    return false;
}

//
// Returns whether the pattern `pattern` holds a default value or a computed key.
//
pub fn __has_parameter_expressions_pattern(tree: *const Tree, pattern: NodeIndex) bool {
    const node = syntax_tree.node_at(tree, pattern);
    switch (node.data) {
        .assignment_pattern => return true,
        .rest_element => |target| return __has_parameter_expressions_pattern(tree, target),
        .array_pattern => |elements| {
            for (syntax_tree.node_list_items(tree, elements)) |element| {
                if (__has_parameter_expressions_pattern(tree, element)) {
                    return true;
                }
            }
            return false;
        },
        .object_pattern => |properties| {
            for (syntax_tree.node_list_items(tree, properties)) |property| {
                const entry = syntax_tree.node_at(tree, property);
                // The rest element of an object pattern binds a lone name.
                switch (entry.data) {
                    .rest_element => {},
                    else => {
                        const fields = entry.data.property;
                        if (fields.is_computed) {
                            return true;
                        }
                        if (__has_parameter_expressions_pattern(tree, fields.value)) {
                            return true;
                        }
                    },
                }
            }
            return false;
        },
        else => return false,
    }
}

//
// Walks a function declaration or expression: opens its function scope (and its body scope when
// its parameters have expressions), declares its name, parameters and hoisted declarations, and
// walks its parameters and body.
//
pub fn analyse_function(
    gpa: Allocator,
    analyser: *Analyser,
    node: NodeIndex,
    function: syntax_tree.Function,
) Allocator.Error!void {
    const tree = analyser.tree;
    const is_declaration = syntax_tree.node_at(tree, node).data == .function_declaration;
    if (is_declaration) {
        if (function.id) |id| {
            if (analyser.analysis.node_map[id] == no_index) {
                try resolve_reference(gpa, analyser, id);
            }
        }
    }
    const scope = try open_scope(gpa, analyser, .function, node);
    analyser.analysis.node_map[node] = scope;
    if (!is_declaration) {
        if (function.id) |id| {
            _ = try declare_name(gpa, analyser, id, .function_name);
        }
    }
    try analyse_function_body(gpa, analyser, function.params, function.body);
    close_scope(analyser);
}

//
// Declares the parameters and the hoisted declarations of the function whose scope is current,
// opening its body scope when its parameters have expressions (mapped from the body block
// `body_node`), and walks the parameters and the statements of the body.
//
pub fn analyse_function_body(
    gpa: Allocator,
    analyser: *Analyser,
    params: NodeList,
    body_node: NodeIndex,
) Allocator.Error!void {
    const tree = analyser.tree;
    const body = syntax_tree.node_at(tree, body_node).data.block_statement;
    const is_simple = is_simple_parameter_list(tree, params);
    for (syntax_tree.node_list_items(tree, params)) |param| {
        const first = analyser.analysis.bindings.items.len;
        try declare_pattern(gpa, analyser, param, .parameter);
        const bindings = analyser.analysis.bindings.items;
        for (bindings[first..]) |*binding| {
            binding.declaration_node = param;
            if (!is_simple) {
                binding.initialized_after = param;
            }
        }
    }
    for (syntax_tree.node_list_items(tree, params)) |param| {
        try analyse_node(gpa, analyser, param);
    }
    const statements = syntax_tree.node_list_items(tree, body);
    var has_body_scope = false;
    if (has_parameter_expressions(tree, params)) {
        has_body_scope = true;
        const function_node = analyser.analysis.scopes.items[analyser.scope].node;
        const body_scope = try open_scope(gpa, analyser, .function_body, function_node);
        analyser.analysis.node_map[body_node] = body_scope;
    }
    for (statements) |statement| {
        try declare_var_names(gpa, analyser, statement);
    }
    try declare_lexical(gpa, analyser, statements, false);
    for (statements) |statement| {
        try analyse_node(gpa, analyser, statement);
    }
    if (has_body_scope) {
        close_scope(analyser);
    }
}

//
// Walks an arrow function: opens its function scope marked as an arrow, declares its parameters
// and hoisted declarations, and walks its parameters and body.
//
pub fn analyse_arrow(
    gpa: Allocator,
    analyser: *Analyser,
    node: NodeIndex,
    arrow: syntax_tree.ArrowFunction,
) Allocator.Error!void {
    const tree = analyser.tree;
    const scope = try open_scope(gpa, analyser, .function, node);
    analyser.analysis.node_map[node] = scope;
    analyser.analysis.scopes.items[scope].is_arrow = true;
    if (arrow.is_expression) {
        const is_simple = is_simple_parameter_list(tree, arrow.params);
        for (syntax_tree.node_list_items(tree, arrow.params)) |param| {
            const first = analyser.analysis.bindings.items.len;
            try declare_pattern(gpa, analyser, param, .parameter);
            for (analyser.analysis.bindings.items[first..]) |*binding| {
                binding.declaration_node = param;
                if (!is_simple) {
                    binding.initialized_after = param;
                }
            }
        }
        try analyse_list(gpa, analyser, arrow.params);
        try analyse_node(gpa, analyser, arrow.body);
    } else {
        try analyse_function_body(gpa, analyser, arrow.params, arrow.body);
    }
    close_scope(analyser);
}

//
// Walks a class: resolves the declaration's outer name, opens the class scope and right after it
// the instance and static initializer scopes (so they are the class scope's index plus 1 and 2),
// declares the inner name, walks the heritage, declares the private names and the hidden
// bindings of computed field keys and private methods, then walks each element: computed keys
// and methods in the class scope,
// instance field initializers in the instance initializer scope, static fields and static blocks
// in the static initializer scope.
//
pub fn analyse_class(
    gpa: Allocator,
    analyser: *Analyser,
    node: NodeIndex,
    class: syntax_tree.Class,
) Allocator.Error!void {
    const tree = analyser.tree;
    const analysis = analyser.analysis;
    const is_declaration = syntax_tree.node_at(tree, node).data == .class_declaration;
    if (is_declaration) {
        if (class.id) |id| {
            if (analysis.node_map[id] == no_index) {
                try resolve_reference(gpa, analyser, id);
            }
        }
    }
    const class_scope = try open_scope(gpa, analyser, .class, node);
    analysis.node_map[node] = class_scope;
    const instance_scope = try open_scope(gpa, analyser, .class_initializer, node);
    close_scope(analyser);
    const static_scope = try open_scope(gpa, analyser, .class_initializer, node);
    close_scope(analyser);
    assert(instance_scope == class_scope + 1);
    assert(static_scope == class_scope + 2);
    if (class.id) |id| {
        const name = syntax_tree.string_bytes(tree, syntax_tree.node_at(tree, id).data.identifier);
        const binding = try add_binding(gpa, analyser, name, .class_name, node);
        if (!is_declaration) {
            analysis.node_map[id] = binding;
        }
    }
    if (class.super_class) |super_class| {
        try analyse_node(gpa, analyser, super_class);
    }
    const elements = syntax_tree.node_list_items(tree, class.body);
    try __analyse_class_declare_elements(gpa, analyser, elements);
    for (elements) |element| {
        try __analyse_class_element_keys(gpa, analyser, element);
    }
    analyser.scope = instance_scope;
    for (elements) |element| {
        try __analyse_class_initializer(gpa, analyser, element, false);
    }
    close_scope(analyser);
    analyser.scope = static_scope;
    for (elements) |element| {
        try __analyse_class_initializer(gpa, analyser, element, true);
    }
    close_scope(analyser);
    close_scope(analyser);
}

//
// Declares, in the class scope, a private name binding for each private name the elements
// declare (a getter and setter pair shares one), and a hidden binding for each computed field key
// and each private method or accessor, mapped from its element.
//
pub fn __analyse_class_declare_elements(
    gpa: Allocator,
    analyser: *Analyser,
    elements: []const NodeIndex,
) Allocator.Error!void {
    const tree = analyser.tree;
    const analysis = analyser.analysis;
    const class_scope = analyser.scope;
    for (elements) |element| {
        const node = syntax_tree.node_at(tree, element);
        var key: NodeIndex = undefined;
        var needs_hidden = false;
        switch (node.data) {
            .method_definition => |method| {
                key = method.key;
                const key_node = syntax_tree.node_at(tree, key);
                needs_hidden = key_node.data == .private_identifier and !method.is_static;
            },
            .property_definition => |field| {
                key = field.key;
                needs_hidden = field.is_computed;
            },
            else => continue,
        }
        const key_node = syntax_tree.node_at(tree, key);
        if (key_node.data == .private_identifier) {
            const name = syntax_tree.string_bytes(tree, key_node.data.private_identifier);
            const existing = analyser.private_names.get(name);
            var is_declared = false;
            if (existing) |binding| {
                is_declared = analysis.bindings.items[binding].scope == class_scope;
            }
            if (!is_declared) {
                _ = try add_binding(gpa, analyser, name, .private_name, element);
            }
        }
        if (needs_hidden) {
            const binding = try add_binding(gpa, analyser, "", .class_hidden, element);
            analysis.node_map[element] = binding;
        }
    }
}

//
// Walks what of a class element belongs to the class scope: a computed key, a method's function,
// and the private name of a private key.
//
pub fn __analyse_class_element_keys(
    gpa: Allocator,
    analyser: *Analyser,
    element: NodeIndex,
) Allocator.Error!void {
    const tree = analyser.tree;
    const node = syntax_tree.node_at(tree, element);
    switch (node.data) {
        .method_definition => |method| {
            try __analyse_class_key(gpa, analyser, method.key, method.is_computed);
            try analyse_node(gpa, analyser, method.value);
        },
        .static_block => {},
        else => {
            const field = node.data.property_definition;
            try __analyse_class_key(gpa, analyser, field.key, field.is_computed);
        },
    }
}

//
// Walks a class element key: a computed key as an expression, a private name resolved to its
// binding.
//
pub fn __analyse_class_key(
    gpa: Allocator,
    analyser: *Analyser,
    key: NodeIndex,
    is_computed: bool,
) Allocator.Error!void {
    if (is_computed) {
        try analyse_node(gpa, analyser, key);
        return;
    }
    if (syntax_tree.node_at(analyser.tree, key).data == .private_identifier) {
        resolve_private_name(analyser, key);
    }
}

//
// Walks the part of a class element that runs in an initializer: a field's value when the field
// is static as `is_static` asks, and a static block when `is_static`. A computed field key is used
// by the initializer, through its hidden binding.
//
pub fn __analyse_class_initializer(
    gpa: Allocator,
    analyser: *Analyser,
    element: NodeIndex,
    is_static: bool,
) Allocator.Error!void {
    const tree = analyser.tree;
    const node = syntax_tree.node_at(tree, element);
    switch (node.data) {
        .property_definition => |field| {
            if (field.is_static != is_static) {
                return;
            }
            const hidden = analyser.analysis.node_map[element];
            if (hidden != no_index) {
                use_binding(analyser, hidden);
            }
            __analyse_class_initializer_use_private(analyser, field.key);
            if (field.value) |value| {
                try analyse_node(gpa, analyser, value);
            }
        },
        .method_definition => |method| {
            if (is_static or method.is_static) {
                return;
            }
            const hidden = analyser.analysis.node_map[element];
            if (hidden != no_index) {
                use_binding(analyser, hidden);
                __analyse_class_initializer_use_private(analyser, method.key);
            }
        },
        else => {
            const statements = node.data.static_block;
            if (!is_static) {
                return;
            }
            const scope = try open_scope(gpa, analyser, .static_block, element);
            analyser.analysis.node_map[element] = scope;
            const items = syntax_tree.node_list_items(tree, statements);
            for (items) |statement| {
                try declare_var_names(gpa, analyser, statement);
            }
            try declare_lexical(gpa, analyser, items, false);
            for (items) |statement| {
                try analyse_node(gpa, analyser, statement);
            }
            close_scope(analyser);
        },
    }
}

//
// Records that the initializer whose scope is current uses the private name binding of `key`
// when the key is a private name, because it defines the field or method on the object.
//
pub fn __analyse_class_initializer_use_private(analyser: *Analyser, key: NodeIndex) void {
    if (syntax_tree.node_at(analyser.tree, key).data != .private_identifier) {
        return;
    }
    const binding = analyser.analysis.node_map[key];
    if (binding != no_index) {
        use_binding(analyser, binding);
    }
}

//
// Marks captured the parameters of each function whose arguments object is a mapped one: a
// function of non-strict code with a simple parameter list that has an arguments object. Such an
// object reads and writes the parameters themselves, so they must live in the function's
// environment, where the runtime can reach them (jsn_arguments_create_mapped).
//
pub fn capture_mapped_parameters(tree: *const Tree, analysis: *Analysis) void {
    for (analysis.bindings.items) |binding| {
        if (binding.kind != .arguments_object) {
            continue;
        }
        const scope = analysis.scopes.items[binding.scope];
        if (mapped_arguments_function(tree, scope.node) == null) {
            continue;
        }
        var parameter = scope.first_binding;
        while (parameter != no_index) {
            const record = &analysis.bindings.items[parameter];
            if (record.kind == .parameter) {
                record.is_captured = true;
            }
            parameter = record.next_in_scope;
        }
    }
}

//
// Returns the Function of the function at `node` when its arguments object is a mapped one: a
// function of non-strict code with a simple parameter list. Returns null for any other node.
//
pub fn mapped_arguments_function(tree: *const Tree, node: NodeIndex) ?syntax_tree.Function {
    if (node == no_index) {
        return null;
    }
    const fields = switch (syntax_tree.node_at(tree, node).data) {
        .function_expression, .function_declaration => |fields| fields,
        else => return null,
    };
    if (!fields.is_non_strict or !is_simple_parameter_list(tree, fields.params)) {
        return null;
    }
    return fields;
}

//
// Numbers the captured bindings of each scope from 0, in the order they were declared, and sets
// each scope's environment size.
//
pub fn assign_environment_slots(analysis: *Analysis) void {
    for (analysis.bindings.items) |*binding| {
        if (!binding.is_captured) {
            continue;
        }
        assert(binding.global == no_index);
        const scope = &analysis.scopes.items[binding.scope];
        binding.environment_index = scope.environment_size;
        scope.environment_size += 1;
    }
}

test {
    _ = @import("scope-analysis.test.zig");
}
