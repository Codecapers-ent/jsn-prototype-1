//
// Lowers for-in, for-of and for-await-of loops. Each iteration takes the next key or value, binds
// it to the loop's left side (a fresh environment each iteration for a let or const head, so
// closures keep their own iteration's binding) and runs the body. A for-of loop keeps its iterator
// record in a control entry around the loop: `break`, a labelled exit and `return` close the
// iterator on the way out, and an exception in the binding or the body closes it, ignoring what
// return() throws, before it goes on.
//

const std = @import("std");
const ir = @import("ir.zig");
const syntax_tree = @import("syntax-tree.zig");
const scope_analysis = @import("scope-analysis.zig");
const lower_context = @import("lower-context.zig");
const lower_expressions = @import("lower-expressions.zig");
const lower_patterns = @import("lower-patterns.zig");
const lower_references = @import("lower-references.zig");
const lower_statements = @import("lower-statements.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const NodeIndex = syntax_tree.NodeIndex;
const FunctionLowering = lower_context.FunctionLowering;
const no_index = scope_analysis.no_index;
const values = ir.values;
const call = lower_context.call;
const place = lower_context.place;
const jump = lower_context.jump;
const new_label = lower_context.new_label;
const new_slot = lower_context.new_slot;
const slot_mark = lower_context.slot_mark;
const release_slots = lower_context.release_slots;
const branch_if_equal = lower_context.branch_if_equal;

//
// Which loop lower_for_each appends.
//
pub const ForEachKind = enum {
    //
    // `for (x in o)`: the enumerable string keys of o and its prototypes.
    //
    keys,

    //
    // `for (x of o)`: the values of o's iterator.
    //
    values,

    //
    // `for await (x of o)`: the values of o's async iterator, each awaited.
    //
    async_values,
};

//
// The left side of a for-in or for-of loop: the pattern each key or value goes to and how.
//
pub const ForEachTarget = struct {
    //
    // An Identifier, a member expression or a pattern.
    //
    pattern: NodeIndex,

    //
    // Initialization for a let or const head, assignment otherwise.
    //
    mode: lower_patterns.PatternMode,
};

//
// Appends a for-in loop.
//
pub fn lower_for_in(
    gpa: Allocator,
    function: *FunctionLowering,
    node: NodeIndex,
    fields: syntax_tree.ForIn,
) Allocator.Error!void {
    try lower_for_each(gpa, function, node, fields.left, fields.right, fields.body, .keys);
}

//
// Appends a for-of or for-await-of loop.
//
pub fn lower_for_of(
    gpa: Allocator,
    function: *FunctionLowering,
    node: NodeIndex,
    fields: syntax_tree.ForOf,
) Allocator.Error!void {
    var kind: ForEachKind = .values;
    if (fields.is_await) {
        kind = .async_values;
    }
    try lower_for_each(gpa, function, node, fields.left, fields.right, fields.body, kind);
}

//
// Appends code that gives `value` to the left side `target` of a for-in or for-of loop: binds or
// assigns its pattern, or, for a call standing there, `for (f() of a)`, runs the call and throws
// V8's ReferenceError.
//
pub fn bind_target(
    gpa: Allocator,
    function: *FunctionLowering,
    target: ForEachTarget,
    value: ir.Slot,
) Allocator.Error!void {
    if (lower_references.is_call_target(function, target.pattern)) {
        return lower_references.lower_call_target(
            gpa,
            function,
            target.pattern,
            "Invalid left-hand side in for-loop",
        );
    }
    try lower_patterns.bind_pattern(gpa, function, target.pattern, value, target.mode);
}

//
// Returns the pattern and mode of the left side `left` of a for-in or for-of loop.
//
pub fn for_each_target(function: *const FunctionLowering, left: NodeIndex) ForEachTarget {
    const data = lower_context.node_of(function, left).data;
    if (data == .variable_declaration) {
        const declaration = data.variable_declaration;
        const items = syntax_tree.node_list_items(function.module.tree, declaration.declarations);
        assert(items.len == 1);
        const declarator = lower_context.node_of(function, items[0]).data.variable_declarator;
        var mode: lower_patterns.PatternMode = .initialize;
        if (declaration.kind == .@"var") {
            mode = .assign;
        }
        return .{
            .pattern = declarator.id,
            .mode = mode,
        };
    }
    return .{
        .pattern = left,
        .mode = .assign,
    };
}

//
// Appends a for-in, for-of or for-await-of loop over `right` with left side `left` and body
// `body`: the head scope (in its TDZ while `right` runs), the key enumerator or iterator, then for
// each key or value a fresh iteration scope, the binding and the body.
//
pub fn lower_for_each(
    gpa: Allocator,
    function: *FunctionLowering,
    node: NodeIndex,
    left: NodeIndex,
    right: NodeIndex,
    body: NodeIndex,
    kind: ForEachKind,
) Allocator.Error!void {
    const mark = slot_mark(function);
    const scope = function.module.analysis.node_map[node];
    var scope_mark: u32 = 0;
    if (scope != no_index) {
        scope_mark = try lower_statements.open_scope(gpa, function, scope);
    }
    const source = new_slot(function);
    const record = new_slot(function);
    const value = new_slot(function);
    try lower_expressions.lower_expression(gpa, function, right, source);
    switch (kind) {
        .keys => try call(gpa, function, record, "jsn_for_in_create", &.{source}),
        .values => try call(gpa, function, record, "jsn_get_iterator", &.{source}),
        .async_values => try call(gpa, function, record, "jsn_get_async_iterator", &.{source}),
    }
    const outer_handler = function.handler;
    const close_on_throw = new_label(function);
    if (kind != .keys) {
        const labels = function.pending_label_count;
        function.pending_label_count = 0;
        const iterator = try lower_statements.push_control(gpa, function, .iterator);
        function.control.items[iterator].record_slot = record;
        function.pending_label_count = labels;
        function.handler = close_on_throw;
    }
    const index = try lower_statements.push_control(gpa, function, .loop);
    const step_label = new_label(function);
    const done = new_label(function);
    var break_label = done;
    if (kind != .keys) {
        break_label = new_label(function);
    }
    function.control.items[index].break_label = break_label;
    function.control.items[index].continue_label = step_label;
    try place(gpa, function, step_label);
    switch (kind) {
        .keys => try call(gpa, function, value, "jsn_for_in_step", &.{record}),
        .values, .async_values => try call(gpa, function, value, "jsn_iterator_step", &.{record}),
    }
    try branch_if_equal(gpa, function, value, values.empty_value, done);
    const target = for_each_target(function, left);
    if (scope != no_index) {
        try __lower_for_each_iteration_scope(gpa, function, scope, target.pattern);
    }
    if (lower_statements.using_kind_of(function, left)) |using_kind| {
        var first_await: ?NodeIndex = null;
        if (using_kind == .@"await using") {
            first_await = left;
        }
        const iteration: UsingIteration = .{
            .target = target,
            .kind = using_kind,
            .value = value,
            .body = body,
        };
        try lower_statements.lower_using_region(gpa, function, first_await, iteration, __lower_using_iteration);
    } else {
        try expect_iteration_target_store(gpa, function, target, right, kind);
        try bind_target(gpa, function, target, value);
        function.module.numeric_store_reads = null;
        function.module.numeric_store_from_iteration = false;
        try lower_statements.lower_statement(gpa, function, body);
    }
    try jump(gpa, function, step_label);
    lower_statements.pop_control(gpa, function);
    function.handler = outer_handler;
    if (kind != .keys) {
        lower_statements.pop_control(gpa, function);
        try place(gpa, function, break_label);
        try call(gpa, function, null, "jsn_iterator_close", &.{record});
        try jump(gpa, function, done);
        try lower_patterns.emit_close_on_throw(gpa, function, close_on_throw, record);
    }
    try place(gpa, function, done);
    if (scope != no_index) {
        lower_statements.close_scope(function, scope, scope_mark);
    }
    release_slots(function, mark);
}

//
// Sets the store bind_target makes into a for-of loop's name, when the loop iterates an array
// literal, to be one of the literal's elements' kind of value (expect_iteration_store), so a key
// that reads the name, as `console[name]` in `for (const name of ["log", "warn"])`, names only
// those elements.
//
pub fn expect_iteration_target_store(
    gpa: Allocator,
    function: *FunctionLowering,
    target: ForEachTarget,
    right: NodeIndex,
    kind: ForEachKind,
) Allocator.Error!void {
    if (kind != .values) return;
    if (lower_context.node_of(function, target.pattern).data != .identifier) return;
    const iterated = lower_context.node_of(function, right).data;
    if (iterated != .array_expression) return;
    const elements = syntax_tree.node_list_items(function.module.tree, iterated.array_expression);
    try lower_context.expect_iteration_store(gpa, function.module, elements);
}

//
// One iteration of a for-of statement whose head declares a `using` or `await using` binding, for
// __lower_using_iteration.
//
pub const UsingIteration = struct {
    //
    // The binding and how it is bound.
    //
    target: ForEachTarget,

    //
    // `using` or `await using`.
    //
    kind: syntax_tree.VariableKind,

    //
    // The slot that holds the iteration's value.
    //
    value: ir.Slot,

    //
    // The loop's body.
    //
    body: NodeIndex,
};

//
// Appends the body of the using region of one iteration of a for-of statement whose head declares
// a `using` or `await using` binding: the value added to the region's stack, the binding and the
// loop's body, so the value is disposed of at the end of each iteration, however it ends, before
// the loop goes on, breaks or closes its iterator.
//
pub fn __lower_using_iteration(
    gpa: Allocator,
    function: *FunctionLowering,
    iteration: UsingIteration,
) Allocator.Error!void {
    try lower_statements.__lower_variable_declaration_add_using(gpa, function, iteration.kind, iteration.value);
    try bind_target(gpa, function, iteration.target, iteration.value);
    try lower_statements.lower_statement(gpa, function, iteration.body);
}

//
// Appends the start of one iteration of a loop whose let or const head has scope `scope`: a new
// environment when the scope has one, and the head's bindings back in their TDZ when the pattern
// `pattern` can read them before it binds them.
//
pub fn __lower_for_each_iteration_scope(
    gpa: Allocator,
    function: *FunctionLowering,
    scope: u32,
    pattern: NodeIndex,
) Allocator.Error!void {
    assert(function.scope == scope);

    const record = lower_context.scope_at(function, scope);
    if (record.environment_size > 0) {
        const environment = function.module.environment_slots[scope];
        try lower_statements.create_environment(gpa, function, scope, environment);
    }
    const is_identifier = lower_context.node_of(function, pattern).data == .identifier;
    if (record.environment_size > 0 or !is_identifier) {
        try lower_statements.initialize_scope_values(gpa, function, scope);
    }
}

test {
    _ = @import("lower-iteration.test.zig");
}
