//
// Lowers statements and scopes to IR: opening a scope (frame slots for its bindings, a heap
// environment for its captured ones, EMPTY for its TDZ bindings, its hoisted functions), blocks,
// variable declarations, if, while, do-while, for with per-iteration bindings, switch, labels,
// break and continue, return, throw, try with catch and finally, and the disposal of `using` and
// `await using` declarations' values when their statement list ends. Every exit that leaves a
// finally block runs it first and every exit that leaves a for-of loop closes its iterator:
// emit_exit walks the stack of control entries and sends the exit through each in turn.
//

const std = @import("std");
const ir = @import("ir.zig");
const stack_guard = @import("stack-guard.zig");
const syntax_tree = @import("syntax-tree.zig");
const scope_analysis = @import("scope-analysis.zig");
const lower_builder = @import("lower-builder.zig");
const lower_context = @import("lower-context.zig");
const lower_expressions = @import("lower-expressions.zig");
const lower_patterns = @import("lower-patterns.zig");
const lower_functions = @import("lower-functions.zig");
const lower_classes = @import("lower-classes.zig");
const lower_iteration = @import("lower-iteration.zig");
const lower_references = @import("lower-references.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const NodeIndex = syntax_tree.NodeIndex;
const NodeList = syntax_tree.NodeList;
const FunctionLowering = lower_context.FunctionLowering;
const ControlEntry = lower_context.ControlEntry;
const FinallyExit = lower_context.FinallyExit;
const no_index = scope_analysis.no_index;
const values = ir.values;
const call = lower_context.call;
const call_infallible = lower_context.call_infallible;
const constant = lower_context.constant;
const move = lower_context.move;
const place = lower_context.place;
const jump = lower_context.jump;
const new_label = lower_context.new_label;
const new_slot = lower_context.new_slot;
const slot_mark = lower_context.slot_mark;
const release_slots = lower_context.release_slots;
const branch_if_equal = lower_context.branch_if_equal;

//
// Returns the slot holding the environment a new environment of `scope` gets as its parent: the
// closure environment for the function's own scope, else the environment in effect around the
// scope.
//
pub fn parent_environment(
    gpa: Allocator,
    function: *FunctionLowering,
    scope: u32,
) Allocator.Error!ir.Slot {
    if (scope == function.function_scope) {
        if (function.closure_environment != no_index) {
            return function.closure_environment;
        }
        const slot = new_slot(function);
        try constant(gpa, function, slot, 0);
        return slot;
    }
    return lower_context.current_environment(
        gpa,
        function,
        lower_context.scope_at(function, scope).parent,
    );
}

//
// Appends the creation of a new environment for `scope`, which has captured bindings, into
// `destination`.
//
pub fn create_environment(
    gpa: Allocator,
    function: *FunctionLowering,
    scope: u32,
    destination: ir.Slot,
) Allocator.Error!void {
    const size = lower_context.scope_at(function, scope).environment_size;
    assert(size > 0);

    const mark = slot_mark(function);
    const parent = try parent_environment(gpa, function, scope);
    const count = new_slot(function);
    try constant(gpa, function, count, size);
    try call_infallible(gpa, function, destination, "jsn_environment_create", &.{ parent, count });
    release_slots(function, mark);
}

//
// Opens `scope` and makes it current: a frame slot for each binding that lives in one, the
// scope's environment when it has captured bindings, and the first values (UNDEFINED for var-like
// bindings, EMPTY for bindings in their TDZ, the function for a captured function name). Hoisted
// functions come later, from instantiate_functions. Returns the slot mark close_scope releases
// to.
//
pub fn open_scope(gpa: Allocator, function: *FunctionLowering, scope: u32) Allocator.Error!u32 {
    const module = function.module;
    const record = lower_context.scope_at(function, scope);
    assert(record.kind != .module);

    const mark = slot_mark(function);
    var binding = record.first_binding;
    while (binding != no_index) {
        const binding_record = lower_context.binding_at(function, binding);
        if (!binding_record.is_captured and binding_record.kind != .function_name) {
            module.binding_slots[binding] = new_slot(function);
        }
        binding = binding_record.next_in_scope;
    }
    if (record.environment_size > 0) {
        const slot = new_slot(function);
        try create_environment(gpa, function, scope, slot);
        module.environment_slots[scope] = slot;
    }
    function.scope = scope;
    try initialize_scope_values(gpa, function, scope);
    return mark;
}

//
// Appends the first values of the bindings of `scope`, which is open.
//
pub fn initialize_scope_values(
    gpa: Allocator,
    function: *FunctionLowering,
    scope: u32,
) Allocator.Error!void {
    const mark = slot_mark(function);
    var empty: ir.Slot = no_index;
    var undefined_slot: ir.Slot = no_index;
    var binding = lower_context.scope_at(function, scope).first_binding;
    while (binding != no_index) {
        const record = lower_context.binding_at(function, binding);
        var value: ?u64 = null;
        switch (record.kind) {
            .let_binding, .const_binding, .class_binding, .class_name, .default_export => {
                value = values.empty_value;
            },
            .parameter => {
                if (record.initialized_after != no_index) {
                    value = values.empty_value;
                } else if (!record.is_captured) {
                    value = values.undefined_value;
                }
            },
            .var_binding,
            .function_declaration,
            .catch_parameter,
            .private_name,
            .class_hidden,
            .arguments_object,
            => {
                if (!record.is_captured) {
                    value = values.undefined_value;
                }
            },
            .function_name => {
                if (record.is_captured) {
                    try lower_context.initialize_binding(
                        gpa,
                        function,
                        binding,
                        ir.parameter_slots.callee,
                    );
                }
            },
            .import_binding, .this_value, .new_target, .home_object, .active_function => {},
            // lower_with sets the object as soon as the scope opens.
            .with_object => {},
        }
        if (value) |first| {
            var slot = &undefined_slot;
            if (first == values.empty_value) {
                slot = &empty;
            }
            if (slot.* == no_index) {
                slot.* = new_slot(function);
                try constant(gpa, function, slot.*, first);
            }
            // EMPTY is never read as a value, and undefined as a key names `undefined`, which
            // names no method, so neither stops a binding from holding only numbers.
            try lower_context.expect_numeric_store(gpa, function.module, null, false, null);
            try lower_context.initialize_binding(gpa, function, binding, slot.*);
        }
        binding = record.next_in_scope;
    }
    release_slots(function, mark);
}

//
// Closes `scope`, opened with open_scope, which returned `mark`: the scope around it becomes
// current and its slots are handed out again.
//
pub fn close_scope(function: *FunctionLowering, scope: u32, mark: u32) void {
    assert(function.scope == scope);

    function.scope = lower_context.scope_at(function, scope).parent;
    release_slots(function, mark);
}

//
// Appends the creation of every function declared in `scope` (its function declarations, block
// functions or module functions) and stores each in its binding, so they can be called before
// their declarations.
//
pub fn instantiate_functions(
    gpa: Allocator,
    function: *FunctionLowering,
    scope: u32,
) Allocator.Error!void {
    var binding = lower_context.scope_at(function, scope).first_binding;
    while (binding != no_index) {
        const record = lower_context.binding_at(function, binding);
        if (is_function_declaration_binding(function, record)) {
            const mark = slot_mark(function);
            const value = new_slot(function);
            var name: lower_expressions.NameSource = .none;
            if (record.name.len == 0) {
                name = .{ .static = "default" };
            }
            try lower_functions.lower_function_value(
                gpa,
                function,
                record.declaration_node,
                value,
                name,
            );
            try lower_context.initialize_binding(gpa, function, binding, value);
            release_slots(function, mark);
        }
        binding = record.next_in_scope;
    }
}

//
// Returns whether the binding `record` holds a function declaration that instantiate_functions
// creates: a function declaration's own binding, or the binding of a parameter that a function
// declaration of the same name shares, as non-strict code allows. FunctionDeclarationInstantiation
// creates the function after it binds the parameters, so the function is the binding's value.
//
pub fn is_function_declaration_binding(
    function: *const FunctionLowering,
    record: *const scope_analysis.Binding,
) bool {
    if (record.kind == .function_declaration) {
        return true;
    }
    if (record.kind != .parameter or record.declaration_node == no_index) {
        return false;
    }
    const declaration = syntax_tree.node_at(function.module.tree, record.declaration_node);
    return declaration.data == .function_declaration;
}

//
// Appends the statements of `statements` in order.
//
pub fn lower_statement_list(
    gpa: Allocator,
    function: *FunctionLowering,
    statements: NodeList,
) Allocator.Error!void {
    const items = syntax_tree.node_list_items(function.module.tree, statements);
    try lower_statement_items(gpa, function, items);
}

//
// Appends the statements `items`, a block, a function body or a module body, in order. From the
// first `using` or `await using` declaration on, they run in lower_using_items, which disposes of
// the declared values when the list ends.
//
pub fn lower_statement_items(
    gpa: Allocator,
    function: *FunctionLowering,
    items: []const NodeIndex,
) Allocator.Error!void {
    for (items, 0..) |item, index| {
        if (using_kind_of(function, item) != null) {
            try lower_using_items(gpa, function, items[index..]);
            return;
        }
        try lower_statement(gpa, function, item);
    }
}

//
// Returns the kind of `node` when it is a `using` or `await using` declaration, else null.
//
pub fn using_kind_of(function: *FunctionLowering, node: NodeIndex) ?syntax_tree.VariableKind {
    const data = lower_context.node_of(function, node).data;
    if (data != .variable_declaration) {
        return null;
    }
    const kind = data.variable_declaration.kind;
    if (kind != .using and kind != .@"await using") {
        return null;
    }
    return kind;
}

//
// Appends the statements `items` of a list from its first `using` or `await using` declaration
// on, in a using region (lower_using_region) whose stack the declarations add their values to. A
// list with an `await using` declaration disposes with an async stack and awaits the disposal.
//
pub fn lower_using_items(
    gpa: Allocator,
    function: *FunctionLowering,
    items: []const NodeIndex,
) Allocator.Error!void {
    assert(items.len >= 1);
    assert(using_kind_of(function, items[0]) != null);

    const first_await = __lower_using_items_first_await(function, items);
    try lower_using_region(gpa, function, first_await, items, __lower_using_items_body);
}

//
// Appends the statements `items`, the body of lower_using_items' region.
//
pub fn __lower_using_items_body(
    gpa: Allocator,
    function: *FunctionLowering,
    items: []const NodeIndex,
) Allocator.Error!void {
    for (items) |item| {
        try lower_statement(gpa, function, item);
    }
}

//
// Appends `body(gpa, function, context)` as a region with a stack of values to dispose of, like a
// try statement with a finally block: however the region ends (falling off the end, a throw, a
// break, continue or return), the values the region's `using` and `await using` declarations
// added to the stack (function.using_stack while the body runs) are disposed of, last first, then
// the region goes on the same way, unless disposing threw. `first_await` is the region's first
// `await using` declaration, whose region disposes with an async stack and awaits the disposal at
// that declaration's place, or null for a sync stack. A list of statements, a `for` statement whose
// head declares `using` bindings and each iteration of a for-of statement that does are such
// regions.
//
pub fn lower_using_region(
    gpa: Allocator,
    function: *FunctionLowering,
    first_await: ?NodeIndex,
    context: anytype,
    comptime body: fn (Allocator, *FunctionLowering, @TypeOf(context)) Allocator.Error!void,
) Allocator.Error!void {
    const mark = slot_mark(function);
    const stack = new_slot(function);
    const is_async = new_slot(function);
    var flag = values.false_value;
    if (first_await != null) {
        flag = values.true_value;
    }
    try constant(gpa, function, is_async, flag);
    try call(gpa, function, stack, "jsn_using_stack", &.{is_async});
    const outer = function.handler;
    const after = new_label(function);
    // The labels of a statement the region is the start of, such as a labeled `for` statement,
    // belong to that statement's loop, not to the region.
    const labels = function.pending_label_count;
    function.pending_label_count = 0;
    const index = try push_control(gpa, function, .finally);
    function.pending_label_count = labels;
    const finally_label = new_label(function);
    const throw_label = new_label(function);
    {
        const entry = &function.control.items[index];
        entry.finally_label = finally_label;
        entry.completion_slot = new_slot(function);
        entry.value_slot = new_slot(function);
    }
    const completion = function.control.items[index].completion_slot;
    const thrown = function.control.items[index].value_slot;
    try constant(gpa, function, thrown, values.empty_value);
    const saved_stack = function.using_stack;
    function.using_stack = stack;
    function.handler = throw_label;
    try body(gpa, function, context);
    function.using_stack = saved_stack;
    try constant(gpa, function, completion, lower_context.completion_normal);
    try jump(gpa, function, finally_label);
    try place(gpa, function, throw_label);
    try call_infallible(gpa, function, thrown, "jsn_catch_completion", &.{});
    try constant(gpa, function, completion, lower_context.completion_throw);
    try place(gpa, function, finally_label);
    function.handler = outer;
    var entry = function.control.pop().?;
    defer entry.exits.deinit(gpa);
    const disposed = new_slot(function);
    try call(gpa, function, disposed, "jsn_using_dispose", &.{ stack, thrown });
    if (first_await) |declaration| {
        if (function.kind == .async_module_body) {
            try lower_expressions.lower_top_level_await(gpa, function, declaration, disposed);
        } else {
            try call(gpa, function, disposed, "jsn_await", &.{disposed});
        }
    }
    try emit_finally_dispatch(gpa, function, &entry, index, thrown, after);
    try place(gpa, function, after);
    release_slots(function, mark);
}

//
// Returns the first `await using` declaration among `items`, whose list then disposes with an
// async stack, or null.
//
pub fn __lower_using_items_first_await(
    function: *FunctionLowering,
    items: []const NodeIndex,
) ?NodeIndex {
    for (items) |item| {
        if (using_kind_of(function, item) == .@"await using") {
            return item;
        }
    }
    return null;
}

//
// Appends one statement.
//
pub fn lower_statement(
    gpa: Allocator,
    function: *FunctionLowering,
    node: NodeIndex,
) Allocator.Error!void {
    try stack_guard.check(lower_context.node_of(function, node).location);
    const mark = slot_mark(function);
    defer release_slots(function, mark);
    const data = lower_context.node_of(function, node).data;
    switch (data) {
        .expression_statement => |expression| {
            const slot = new_slot(function);
            try lower_expressions.lower_expression(gpa, function, expression, slot);
        },
        .variable_declaration => |fields| try lower_variable_declaration(gpa, function, fields),
        .function_declaration, .empty_statement, .debugger_statement, .import_declaration => {},
        .export_all_declaration => {},
        .class_declaration => try lower_classes.lower_class_declaration(gpa, function, node),
        .return_statement => |argument| {
            const slot = new_slot(function);
            if (argument) |expression| {
                try lower_expressions.lower_expression(gpa, function, expression, slot);
                // An async generator's `return value` awaits the value there, inside any try
                // block around it, as the return statement's evaluation does; a bare `return`
                // and the end of the body await nothing.
                switch (function.kind) {
                    .async_generator, .async_generator_method => {
                        try call(gpa, function, slot, "jsn_await", &.{slot});
                    },
                    else => {},
                }
            } else {
                try constant(gpa, function, slot, values.undefined_value);
            }
            try lower_functions.emit_function_return(gpa, function, slot);
        },
        .if_statement => |fields| {
            const otherwise = new_label(function);
            try lower_expressions.lower_condition(gpa, function, fields.test_expression, otherwise);
            try lower_statement(gpa, function, fields.consequent);
            if (fields.alternate) |alternate| {
                const done = new_label(function);
                try jump(gpa, function, done);
                try place(gpa, function, otherwise);
                try lower_statement(gpa, function, alternate);
                try place(gpa, function, done);
            } else {
                try place(gpa, function, otherwise);
            }
        },
        .block_statement => |statements| try lower_block(gpa, function, node, statements),
        .labeled_statement => |fields| try lower_labeled(gpa, function, fields),
        .break_statement => |label| try lower_break(gpa, function, label, .break_statement),
        .continue_statement => |label| try lower_break(gpa, function, label, .continue_statement),
        .throw_statement => |argument| {
            const slot = new_slot(function);
            try lower_expressions.lower_expression(gpa, function, argument, slot);
            try call(gpa, function, null, "jsn_throw", &.{slot});
        },
        .try_statement => |fields| try lower_try(gpa, function, fields),
        .while_statement => |fields| try lower_while(gpa, function, fields),
        .do_while_statement => |fields| try lower_do_while(gpa, function, fields),
        .with_statement => |fields| {
            // A name in the body can be a property of the object, found as the code runs.
            function.module.uses_computed_keys = true;
            try lower_with(gpa, function, node, fields);
        },
        .for_statement => |fields| try lower_for(gpa, function, node, fields),
        .for_in_statement => |fields| try lower_iteration.lower_for_in(gpa, function, node, fields),
        .for_of_statement => |fields| try lower_iteration.lower_for_of(gpa, function, node, fields),
        .switch_statement => |fields| try lower_switch(gpa, function, node, fields),
        .export_named_declaration => |fields| {
            if (fields.declaration) |declaration| {
                try lower_statement(gpa, function, declaration);
            }
        },
        .export_default_declaration => |inner| try lower_export_default(gpa, function, node, inner),
        else => unreachable,
    }
}

//
// Appends `export default` of anything but a function declaration, which is hoisted: a class
// declaration, named "default" when it has no name, or an expression, named "default" when it is
// an anonymous function or class, stored in the hidden default binding.
//
pub fn lower_export_default(
    gpa: Allocator,
    function: *FunctionLowering,
    node: NodeIndex,
    inner: NodeIndex,
) Allocator.Error!void {
    const data = lower_context.node_of(function, inner).data;
    switch (data) {
        .function_declaration => {},
        .class_declaration => |class| {
            if (class.id != null) {
                try lower_classes.lower_class_declaration(gpa, function, inner);
                return;
            }
            const binding = function.module.analysis.node_map[node];
            const slot = new_slot(function);
            try lower_classes.lower_class(gpa, function, inner, slot, .{ .static = "default" });
            try lower_context.initialize_binding(gpa, function, binding, slot);
        },
        else => {
            const binding = function.module.analysis.node_map[node];
            const slot = new_slot(function);
            try lower_expressions.lower_named_expression(
                gpa,
                function,
                inner,
                slot,
                .{ .static = "default" },
            );
            try lower_context.initialize_binding(gpa, function, binding, slot);
        },
    }
}

//
// Appends a var, let or const declaration: each declarator's initializer (anonymous functions
// named after an Identifier target) bound to its pattern; a let with no initializer is
// initialized to undefined, a var with none does nothing.
//
pub fn lower_variable_declaration(
    gpa: Allocator,
    function: *FunctionLowering,
    fields: syntax_tree.VariableDeclaration,
) Allocator.Error!void {
    var mode: lower_patterns.PatternMode = .initialize;
    if (fields.kind == .@"var") {
        mode = .assign;
    }
    for (syntax_tree.node_list_items(function.module.tree, fields.declarations)) |declarator| {
        const mark = slot_mark(function);
        const declaration = lower_context.node_of(function, declarator).data.variable_declarator;
        const value = new_slot(function);
        const is_with_name = mode == .assign and
            lower_context.node_of(function, declaration.id).data == .identifier and
            function.module.analysis.with_map[declaration.id] != no_index;
        if (declaration.init != null and is_with_name) {
            // Inside a `with` statement the name is looked up once the initializer has run, as V8
            // does, and the value goes where the name is found then.
            const reference = try lower_references.evaluate_reference(gpa, function, declaration.id);
            const name = lower_references.target_name(function, declaration.id);
            try lower_expressions.lower_named_expression(gpa, function, declaration.init.?, value, name);
            try lower_references.put_reference(gpa, function, reference, value);
        } else if (declaration.init) |init| {
            const name = lower_references.target_name(function, declaration.id);
            try lower_expressions.lower_named_expression(gpa, function, init, value, name);
            if (fields.kind == .using or fields.kind == .@"await using") {
                try __lower_variable_declaration_add_using(gpa, function, fields.kind, value);
            }
            if (lower_context.node_of(function, declaration.id).data == .identifier) {
                try lower_context.expect_numeric_store(gpa, function.module, init, false, null);
            }
            try lower_patterns.bind_pattern(gpa, function, declaration.id, value, mode);
            function.module.numeric_store_reads = null;
        } else if (mode == .initialize) {
            // undefined as a key names `undefined`, which names no method.
            try constant(gpa, function, value, values.undefined_value);
            if (lower_context.node_of(function, declaration.id).data == .identifier) {
                try lower_context.expect_numeric_store(gpa, function.module, null, false, null);
            }
            try lower_patterns.bind_pattern(gpa, function, declaration.id, value, mode);
            function.module.numeric_store_reads = null;
        }
        release_slots(function, mark);
    }
}

//
// Appends the call that adds `value`, a `using` or `await using` declaration's value, to the
// stack of the statement list being lowered, before the declaration binds it.
//
pub fn __lower_variable_declaration_add_using(
    gpa: Allocator,
    function: *FunctionLowering,
    kind: syntax_tree.VariableKind,
    value: ir.Slot,
) Allocator.Error!void {
    assert(function.using_stack != no_index);
    assert(kind == .using or kind == .@"await using");

    const mark = slot_mark(function);
    const is_await = new_slot(function);
    var flag = values.false_value;
    if (kind == .@"await using") {
        flag = values.true_value;
    }
    try constant(gpa, function, is_await, flag);
    try call(gpa, function, null, "jsn_using_add", &.{ function.using_stack, value, is_await });
    release_slots(function, mark);
}

//
// Appends a block: its scope opened when it declares anything, its hoisted functions, its
// statements.
//
pub fn lower_block(
    gpa: Allocator,
    function: *FunctionLowering,
    node: NodeIndex,
    statements: NodeList,
) Allocator.Error!void {
    const scope = function.module.analysis.node_map[node];
    if (scope == no_index) {
        try lower_statement_list(gpa, function, statements);
        return;
    }
    const mark = try open_scope(gpa, function, scope);
    try instantiate_functions(gpa, function, scope);
    try lower_statement_list(gpa, function, statements);
    close_scope(function, scope, mark);
}

//
// Appends a `with` statement: its expression converted to an object, which throws a TypeError for
// null or undefined, stored in the object binding of its scope, then its body, whose names look
// in the object first, as lower_references.lower_with_lookup does.
//
pub fn lower_with(
    gpa: Allocator,
    function: *FunctionLowering,
    node: NodeIndex,
    fields: syntax_tree.With,
) Allocator.Error!void {
    const scope = function.module.analysis.node_map[node];
    assert(scope != no_index);
    const outer_mark = slot_mark(function);
    const value = new_slot(function);
    try lower_expressions.lower_expression(gpa, function, fields.object, value);
    try call(gpa, function, value, "jsn_with_object", &.{value});
    const mark = try open_scope(gpa, function, scope);
    const binding = scope_analysis.with_object_of(function.module.analysis, scope);
    try lower_context.initialize_binding(gpa, function, binding, value);
    try lower_statement(gpa, function, fields.body);
    close_scope(function, scope, mark);
    release_slots(function, outer_mark);
}

//
// Pushes a control entry of `kind` with the labels waiting for it, and returns its index.
//
pub fn push_control(
    gpa: Allocator,
    function: *FunctionLowering,
    kind: lower_context.ControlKind,
) Allocator.Error!u32 {
    const index: u32 = @intCast(function.control.items.len);
    const label_count = function.pending_label_count;
    const label_start: u32 = @intCast(function.label_names.items.len - label_count);
    function.pending_label_count = 0;
    try function.control.append(gpa, .{
        .kind = kind,
        .label_start = label_start,
        .label_count = label_count,
        .break_label = no_index,
        .continue_label = no_index,
        .outer_handler = function.handler,
        .finally_label = no_index,
        .completion_slot = no_index,
        .value_slot = no_index,
        .exits = .empty,
        .record_slot = no_index,
    });
    return index;
}

//
// Pops the newest control entry and frees its list of exits.
//
pub fn pop_control(gpa: Allocator, function: *FunctionLowering) void {
    assert(function.control.items.len > 0);

    var entry = function.control.pop().?;
    entry.exits.deinit(gpa);
}

//
// Appends a labelled statement: a loop takes the label (with any labels around it); any other
// statement gets an entry that `break label` leaves.
//
pub fn lower_labeled(
    gpa: Allocator,
    function: *FunctionLowering,
    fields: syntax_tree.Labeled,
) Allocator.Error!void {
    const name = lower_expressions.identifier_name(function, fields.label);
    try function.label_names.append(gpa, name);
    function.pending_label_count += 1;
    defer function.label_names.shrinkRetainingCapacity(function.label_names.items.len - 1);
    const body = lower_context.node_of(function, fields.body).data;
    switch (body) {
        .labeled_statement,
        .while_statement,
        .do_while_statement,
        .for_statement,
        .for_in_statement,
        .for_of_statement,
        => try lower_statement(gpa, function, fields.body),
        else => {
            const index = try push_control(gpa, function, .labeled_block);
            const done = new_label(function);
            function.control.items[index].break_label = done;
            try lower_statement(gpa, function, fields.body);
            pop_control(gpa, function);
            try place(gpa, function, done);
        },
    }
}

//
// Returns whether control entry `entry` carries the label `name`.
//
pub fn has_label(
    function: *const FunctionLowering,
    entry: *const ControlEntry,
    name: []const u8,
) bool {
    const names = function.label_names.items[entry.label_start..][0..entry.label_count];
    for (names) |label| {
        if (std.mem.eql(u8, label, name)) {
            return true;
        }
    }
    return false;
}

//
// Appends `break` or `continue`, with or without a label: finds the entry it goes to and exits
// to it through every finally block and iterator in between.
//
pub fn lower_break(
    gpa: Allocator,
    function: *FunctionLowering,
    label: ?NodeIndex,
    kind: lower_context.ExitKind,
) Allocator.Error!void {
    var name: ?[]const u8 = null;
    if (label) |node| {
        name = lower_expressions.identifier_name(function, node);
    }
    var index = function.control.items.len;
    while (index > 0) {
        index -= 1;
        const entry = &function.control.items[index];
        if (__lower_break_is_target(function, entry, name, kind)) {
            const slot = new_slot(function);
            try emit_exit(gpa, function, .{
                .kind = kind,
                .target = @intCast(index),
            }, slot);
            release_slots(function, slot);
            return;
        }
    }
    unreachable;
}

//
// Returns whether `entry` is where a break or continue of `kind` with label `name` goes.
//
pub fn __lower_break_is_target(
    function: *const FunctionLowering,
    entry: *const ControlEntry,
    name: ?[]const u8,
    kind: lower_context.ExitKind,
) bool {
    switch (entry.kind) {
        .loop => {},
        .switch_statement, .labeled_block => {
            if (kind == .continue_statement) {
                return false;
            }
            if (entry.kind == .labeled_block and name == null) {
                return false;
            }
        },
        .finally, .iterator => return false,
    }
    if (name) |label| {
        return has_label(function, entry, label);
    }
    return true;
}

//
// Appends an exit (break, continue or return of the value in `value`) from the current place,
// through every control entry on the stack.
//
pub fn emit_exit(
    gpa: Allocator,
    function: *FunctionLowering,
    exit: FinallyExit,
    value: ir.Slot,
) Allocator.Error!void {
    try emit_exit_from(gpa, function, exit, value, @intCast(function.control.items.len));
}

//
// Appends an exit from inside control entry `from` (exclusive) outward: each iterator left is
// closed, the first finally block left takes the exit over (it goes on once the block has run),
// and a break or continue that reaches its entry jumps there; a return that leaves every entry
// returns.
//
pub fn emit_exit_from(
    gpa: Allocator,
    function: *FunctionLowering,
    exit: FinallyExit,
    value: ir.Slot,
    from: u32,
) Allocator.Error!void {
    var index = from;
    while (index > 0) {
        index -= 1;
        const entry = &function.control.items[index];
        if (exit.kind != .return_statement and index == exit.target) {
            if (exit.kind == .break_statement) {
                try jump(gpa, function, entry.break_label);
            } else {
                try jump(gpa, function, entry.continue_label);
            }
            return;
        }
        switch (entry.kind) {
            .iterator => {
                try lower_builder.emit_call(
                    gpa,
                    &function.builder,
                    null,
                    "jsn_iterator_close",
                    &.{entry.record_slot},
                    entry.outer_handler,
                );
            },
            .finally => {
                const number = try register_finally_exit(gpa, entry, exit);
                if (exit.kind == .return_statement) {
                    try move(gpa, function, function.return_slot, value);
                }
                try constant(gpa, function, entry.completion_slot, number);
                try jump(gpa, function, entry.finally_label);
                return;
            },
            else => {},
        }
    }
    assert(exit.kind == .return_statement);
    try lower_functions.emit_final_return(gpa, function, value);
}

//
// Returns the completion number of `exit` in finally entry `entry`, adding it to the entry's
// exits the first time.
//
pub fn register_finally_exit(
    gpa: Allocator,
    entry: *ControlEntry,
    exit: FinallyExit,
) Allocator.Error!u64 {
    for (entry.exits.items, 0..) |existing, index| {
        if (existing.kind == exit.kind and existing.target == exit.target) {
            return lower_context.completion_first_exit + index;
        }
    }
    try entry.exits.append(gpa, exit);
    return lower_context.completion_first_exit + entry.exits.items.len - 1;
}

//
// Appends the code that takes the pending exception at the start of a catch block into `value`.
// A generator's return() reaches a catch block as a pending completion jsn_catch leaves pending:
// it goes on to `outer` without running the block.
//
pub fn emit_catch_entry(
    gpa: Allocator,
    function: *FunctionLowering,
    value: ir.Slot,
    outer: ir.Label,
) Allocator.Error!void {
    try lower_builder.emit_call(gpa, &function.builder, value, "jsn_catch", &.{}, outer);
}

//
// Appends a catch clause whose exception the code at the current place takes: the parameter, in
// its scope, bound to the exception, then the block.
//
pub fn lower_catch_clause(
    gpa: Allocator,
    function: *FunctionLowering,
    handler: NodeIndex,
    outer: ir.Label,
) Allocator.Error!void {
    const clause = lower_context.node_of(function, handler).data.catch_clause;
    const mark = slot_mark(function);
    const exception = new_slot(function);
    try emit_catch_entry(gpa, function, exception, outer);
    if (clause.param) |param| {
        const scope = function.module.analysis.node_map[handler];
        assert(scope != no_index);
        const scope_mark = try open_scope(gpa, function, scope);
        try lower_patterns.bind_pattern(gpa, function, param, exception, .initialize);
        try lower_statement(gpa, function, clause.body);
        close_scope(function, scope, scope_mark);
    } else {
        try lower_statement(gpa, function, clause.body);
    }
    release_slots(function, mark);
}

//
// Appends a try statement: with only a catch, the try block's exceptions go to the catch clause;
// with a finally block, every way out of the try block and catch clause (falling off the end, a
// throw, a break, continue or return) runs the finally block, which then goes on the same way
// unless it leaves some other way itself.
//
pub fn lower_try(
    gpa: Allocator,
    function: *FunctionLowering,
    fields: syntax_tree.Try,
) Allocator.Error!void {
    const outer = function.handler;
    const after = new_label(function);
    const finalizer = fields.finalizer orelse {
        const catch_label = new_label(function);
        function.handler = catch_label;
        try lower_statement(gpa, function, fields.block);
        function.handler = outer;
        try jump(gpa, function, after);
        try place(gpa, function, catch_label);
        try lower_catch_clause(gpa, function, fields.handler.?, outer);
        try place(gpa, function, after);
        return;
    };
    const mark = slot_mark(function);
    const index = try push_control(gpa, function, .finally);
    const finally_label = new_label(function);
    const throw_label = new_label(function);
    {
        const entry = &function.control.items[index];
        entry.finally_label = finally_label;
        entry.completion_slot = new_slot(function);
        entry.value_slot = new_slot(function);
    }
    const completion = function.control.items[index].completion_slot;
    const thrown = function.control.items[index].value_slot;
    if (fields.handler) |handler| {
        const catch_label = new_label(function);
        function.handler = catch_label;
        try lower_statement(gpa, function, fields.block);
        try constant(gpa, function, completion, lower_context.completion_normal);
        try jump(gpa, function, finally_label);
        try place(gpa, function, catch_label);
        function.handler = throw_label;
        try lower_catch_clause(gpa, function, handler, throw_label);
    } else {
        function.handler = throw_label;
        try lower_statement(gpa, function, fields.block);
    }
    try constant(gpa, function, completion, lower_context.completion_normal);
    try jump(gpa, function, finally_label);
    try place(gpa, function, throw_label);
    try call_infallible(gpa, function, thrown, "jsn_catch_completion", &.{});
    try constant(gpa, function, completion, lower_context.completion_throw);
    try place(gpa, function, finally_label);
    function.handler = outer;
    var entry = function.control.pop().?;
    defer entry.exits.deinit(gpa);
    try lower_statement(gpa, function, finalizer);
    try emit_finally_dispatch(gpa, function, &entry, index, thrown, after);
    try place(gpa, function, after);
    release_slots(function, mark);
}

//
// Appends the end of a finally block, whose control entry `entry`, popped from index `index`,
// kept its completion: a throw rethrows `thrown`, each exit that went through the block goes on
// outward, and a normal completion jumps to `after`.
//
pub fn emit_finally_dispatch(
    gpa: Allocator,
    function: *FunctionLowering,
    entry: *const ControlEntry,
    index: u32,
    thrown: ir.Slot,
    after: ir.Label,
) Allocator.Error!void {
    assert(entry.kind == .finally);
    assert(index == function.control.items.len);

    const completion = entry.completion_slot;
    const rethrow = new_label(function);
    try branch_if_equal(gpa, function, completion, lower_context.completion_throw, rethrow);
    var exit_labels: std.ArrayList(ir.Label) = .empty;
    defer exit_labels.deinit(gpa);
    for (entry.exits.items, 0..) |_, exit_index| {
        const label = new_label(function);
        try exit_labels.append(gpa, label);
        try branch_if_equal(
            gpa,
            function,
            completion,
            lower_context.completion_first_exit + exit_index,
            label,
        );
    }
    try jump(gpa, function, after);
    try place(gpa, function, rethrow);
    try call(gpa, function, null, "jsn_rethrow", &.{thrown});
    for (entry.exits.items, 0..) |exit, exit_index| {
        try place(gpa, function, exit_labels.items[exit_index]);
        try emit_exit_from(gpa, function, exit, function.return_slot, index);
    }
}

//
// Appends a while loop.
//
pub fn lower_while(
    gpa: Allocator,
    function: *FunctionLowering,
    fields: syntax_tree.While,
) Allocator.Error!void {
    const index = try push_control(gpa, function, .loop);
    const test_label = new_label(function);
    const done = new_label(function);
    function.control.items[index].break_label = done;
    function.control.items[index].continue_label = test_label;
    try place(gpa, function, test_label);
    try lower_expressions.lower_condition(gpa, function, fields.test_expression, done);
    try lower_statement(gpa, function, fields.body);
    try jump(gpa, function, test_label);
    pop_control(gpa, function);
    try place(gpa, function, done);
}

//
// Appends a do-while loop.
//
pub fn lower_do_while(
    gpa: Allocator,
    function: *FunctionLowering,
    fields: syntax_tree.DoWhile,
) Allocator.Error!void {
    const index = try push_control(gpa, function, .loop);
    const body_label = new_label(function);
    const test_label = new_label(function);
    const done = new_label(function);
    function.control.items[index].break_label = done;
    function.control.items[index].continue_label = test_label;
    try place(gpa, function, body_label);
    try lower_statement(gpa, function, fields.body);
    try place(gpa, function, test_label);
    try lower_expressions.lower_condition(gpa, function, fields.test_expression, done);
    try jump(gpa, function, body_label);
    pop_control(gpa, function);
    try place(gpa, function, done);
}

//
// Appends ECMA-262's CreatePerIterationEnvironment for the open scope `scope` when it has an
// environment: a new environment with the same parent and a copy of every slot, so closures made
// in one iteration keep that iteration's bindings.
//
pub fn copy_iteration_environment(
    gpa: Allocator,
    function: *FunctionLowering,
    scope: u32,
) Allocator.Error!void {
    const size = lower_context.scope_at(function, scope).environment_size;
    if (size == 0) {
        return;
    }
    const mark = slot_mark(function);
    const old = function.module.environment_slots[scope];
    const fresh = new_slot(function);
    const value = new_slot(function);
    try create_environment(gpa, function, scope, fresh);
    var slot: u32 = 0;
    while (slot < size) : (slot += 1) {
        const offset = lower_context.environment_first_slot_offset + 8 * slot;
        try lower_builder.emit_load_field(gpa, &function.builder, value, old, offset);
        try lower_builder.emit_store_field(gpa, &function.builder, fresh, offset, value);
    }
    try move(gpa, function, old, fresh);
    release_slots(function, mark);
}

//
// Appends a for loop: its let or const head in a scope of its own, copied for each iteration
// when closures capture it, then the test, body and update.
//
pub fn lower_for(
    gpa: Allocator,
    function: *FunctionLowering,
    node: NodeIndex,
    fields: syntax_tree.For,
) Allocator.Error!void {
    const scope = function.module.analysis.node_map[node];
    var scope_mark: u32 = 0;
    if (scope != no_index) {
        scope_mark = try open_scope(gpa, function, scope);
    }
    if (fields.init) |init| {
        const init_data = lower_context.node_of(function, init).data;
        if (using_kind_of(function, init)) |kind| {
            var first_await: ?NodeIndex = null;
            if (kind == .@"await using") {
                first_await = init;
            }
            const context: ForLoop = .{ .fields = fields, .scope = scope };
            try lower_using_region(gpa, function, first_await, context, __lower_for_using_body);
            if (scope != no_index) {
                close_scope(function, scope, scope_mark);
            }
            return;
        }
        if (init_data == .variable_declaration) {
            try lower_statement(gpa, function, init);
        } else {
            const mark = slot_mark(function);
            const slot = new_slot(function);
            try lower_expressions.lower_expression(gpa, function, init, slot);
            release_slots(function, mark);
        }
    }
    try __lower_for_loop(gpa, function, fields, scope);
    if (scope != no_index) {
        close_scope(function, scope, scope_mark);
    }
}

//
// A `for` statement for __lower_for_using_body: its fields and its head's scope, or no_index.
//
pub const ForLoop = struct {
    //
    // The statement's head and body.
    //
    fields: syntax_tree.For,

    //
    // The scope of its head, open while the loop runs, or no_index.
    //
    scope: u32,
};

//
// Appends the body of the using region of a `for` statement whose head declares `using` or
// `await using` bindings: the declaration, which adds each value to the region's stack, then the
// loop, so the values are disposed of once the loop ends, not at each iteration, as the bindings
// are constant and get no copy per iteration.
//
pub fn __lower_for_using_body(
    gpa: Allocator,
    function: *FunctionLowering,
    loop: ForLoop,
) Allocator.Error!void {
    try lower_statement(gpa, function, loop.fields.init.?);
    try __lower_for_loop(gpa, function, loop.fields, loop.scope);
}

//
// Appends the loop of a `for` statement after its head's declaration or expression: the test,
// the body and the update, with a copy of the head's environment for each iteration when its scope
// `scope` has one.
//
pub fn __lower_for_loop(
    gpa: Allocator,
    function: *FunctionLowering,
    fields: syntax_tree.For,
    scope: u32,
) Allocator.Error!void {
    if (scope != no_index) {
        try copy_iteration_environment(gpa, function, scope);
    }
    const index = try push_control(gpa, function, .loop);
    const test_label = new_label(function);
    const continue_label = new_label(function);
    const done = new_label(function);
    function.control.items[index].break_label = done;
    function.control.items[index].continue_label = continue_label;
    try place(gpa, function, test_label);
    if (fields.test_expression) |test_expression| {
        try lower_expressions.lower_condition(gpa, function, test_expression, done);
    }
    try lower_statement(gpa, function, fields.body);
    try place(gpa, function, continue_label);
    if (scope != no_index) {
        try copy_iteration_environment(gpa, function, scope);
    }
    if (fields.update) |update| {
        const mark = slot_mark(function);
        const slot = new_slot(function);
        try lower_expressions.lower_expression(gpa, function, update, slot);
        release_slots(function, mark);
    }
    try jump(gpa, function, test_label);
    pop_control(gpa, function);
    try place(gpa, function, done);
}

//
// Appends a switch: the discriminant, then each case's test compared with `===` in source order
// until one matches, then the cases' statements from the match on (or from `default`), in one
// scope.
//
pub fn lower_switch(
    gpa: Allocator,
    function: *FunctionLowering,
    node: NodeIndex,
    fields: syntax_tree.Switch,
) Allocator.Error!void {
    const tree = function.module.tree;
    const mark = slot_mark(function);
    const discriminant = new_slot(function);
    const result = new_slot(function);
    try lower_expressions.lower_expression(gpa, function, fields.discriminant, discriminant);
    const scope = function.module.analysis.node_map[node];
    var scope_mark: u32 = 0;
    if (scope != no_index) {
        scope_mark = try open_scope(gpa, function, scope);
        try instantiate_functions(gpa, function, scope);
    }
    const index = try push_control(gpa, function, .switch_statement);
    const done = new_label(function);
    function.control.items[index].break_label = done;
    const cases = syntax_tree.node_list_items(tree, fields.cases);
    var case_labels: std.ArrayList(ir.Label) = .empty;
    defer case_labels.deinit(gpa);
    var default_label: ir.Label = done;
    for (cases) |case| {
        const label = new_label(function);
        try case_labels.append(gpa, label);
        const case_data = lower_context.node_of(function, case).data.switch_case;
        if (case_data.test_expression) |test_expression| {
            try lower_expressions.lower_expression(gpa, function, test_expression, result);
            try call_infallible(
                gpa,
                function,
                result,
                "jsn_strict_equal",
                &.{ discriminant, result },
            );
            try branch_if_equal(gpa, function, result, values.true_value, label);
        } else {
            default_label = label;
        }
    }
    try jump(gpa, function, default_label);
    for (cases, 0..) |case, case_index| {
        try place(gpa, function, case_labels.items[case_index]);
        const case_data = lower_context.node_of(function, case).data.switch_case;
        try lower_statement_list(gpa, function, case_data.consequent);
    }
    pop_control(gpa, function);
    try place(gpa, function, done);
    if (scope != no_index) {
        close_scope(function, scope, scope_mark);
    }
    release_slots(function, mark);
}

test {
    _ = @import("lower-statements.test.zig");
}
