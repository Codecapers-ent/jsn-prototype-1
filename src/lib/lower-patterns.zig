//
// Lowers destructuring: binding a value to a pattern in a declaration or parameter list, and
// destructuring assignment. An object pattern reads each property by its key and gathers the rest
// with jsn_object_rest; an array pattern steps an iterator, fills holes and defaults, gathers the
// rest into an array and closes the iterator when the pattern does not exhaust it, or when
// anything in the pattern throws. Defaults are evaluated only for undefined, and give anonymous
// functions the target's name. The order of evaluation is ECMA-262's: the key, then an assignment
// target's object and key, then the value, then the default.
//

const std = @import("std");
const ir = @import("ir.zig");
const stack_guard = @import("stack-guard.zig");
const syntax_tree = @import("syntax-tree.zig");
const scope_analysis = @import("scope-analysis.zig");
const lower_context = @import("lower-context.zig");
const lower_expressions = @import("lower-expressions.zig");
const lower_references = @import("lower-references.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const NodeIndex = syntax_tree.NodeIndex;
const FunctionLowering = lower_context.FunctionLowering;
const Reference = lower_references.Reference;
const no_index = scope_analysis.no_index;
const values = ir.values;
const call = lower_context.call;
const call_infallible = lower_context.call_infallible;
const constant = lower_context.constant;
const place = lower_context.place;
const jump = lower_context.jump;
const new_label = lower_context.new_label;
const new_slot = lower_context.new_slot;
const slot_mark = lower_context.slot_mark;
const release_slots = lower_context.release_slots;
const branch_if_equal = lower_context.branch_if_equal;
const branch_if_not_equal = lower_context.branch_if_not_equal;

//
// How a pattern stores what it binds: as the initialization of declared bindings (let, const,
// parameters, catch, class), or as an assignment (var declarations and assignment expressions,
// which write through PutValue).
//
pub const PatternMode = enum {
    initialize,
    assign,
};

//
// A pattern element ready to receive its value: its target without its default, the default, and
// the reference of an assignment target already evaluated.
//
pub const PreparedTarget = struct {
    //
    // The target: an Identifier, a member expression or a nested pattern.
    //
    target: NodeIndex,

    //
    // The default value, or null.
    //
    default: ?NodeIndex,

    //
    // The evaluated reference of an Identifier or member target in assign mode.
    //
    reference: ?Reference,
};

//
// Appends code that binds `value` to the pattern `pattern` (an Identifier, an object or array
// pattern, or a target with a default) in `mode`.
//
pub fn bind_pattern(
    gpa: Allocator,
    function: *FunctionLowering,
    pattern: NodeIndex,
    value: ir.Slot,
    mode: PatternMode,
) Allocator.Error!void {
    const mark = slot_mark(function);
    const prepared = try prepare_target(gpa, function, pattern, mode);
    try finish_target(gpa, function, prepared, value, mode);
    release_slots(function, mark);
}

//
// Appends code for a destructuring assignment of `value` to `pattern`.
//
pub fn assign_pattern(
    gpa: Allocator,
    function: *FunctionLowering,
    pattern: NodeIndex,
    value: ir.Slot,
) Allocator.Error!void {
    try bind_pattern(gpa, function, pattern, value, .assign);
}

//
// Appends what comes before a pattern element's value: splits off its default and, in assign
// mode, evaluates an Identifier or member target's reference.
//
pub fn prepare_target(
    gpa: Allocator,
    function: *FunctionLowering,
    element: NodeIndex,
    mode: PatternMode,
) Allocator.Error!PreparedTarget {
    try stack_guard.check(lower_context.node_of(function, element).location);
    var prepared: PreparedTarget = .{
        .target = element,
        .default = null,
        .reference = null,
    };
    const data = lower_context.node_of(function, element).data;
    if (data == .assignment_pattern) {
        prepared.target = data.assignment_pattern.left;
        prepared.default = data.assignment_pattern.right;
    }
    if (mode == .assign) {
        const target = lower_context.node_of(function, prepared.target).data;
        switch (target) {
            .identifier, .member_expression => {
                prepared.reference = try lower_references.evaluate_reference(
                    gpa,
                    function,
                    prepared.target,
                );
            },
            else => {},
        }
    }
    return prepared;
}

//
// Appends what comes after a pattern element's value is in `value`: the default when the value
// is undefined, then the store into the target or the nested pattern.
//
pub fn finish_target(
    gpa: Allocator,
    function: *FunctionLowering,
    prepared: PreparedTarget,
    value: ir.Slot,
    mode: PatternMode,
) Allocator.Error!void {
    try stack_guard.check(lower_context.node_of(function, prepared.target).location);
    if (prepared.default) |default| {
        const done = new_label(function);
        try branch_if_not_equal(gpa, function, value, values.undefined_value, done);
        const name = lower_references.target_name(function, prepared.target);
        try lower_expressions.lower_named_expression(gpa, function, default, value, name);
        try place(gpa, function, done);
    }
    if (prepared.reference) |reference| {
        try lower_references.put_reference(gpa, function, reference, value);
        return;
    }
    const data = lower_context.node_of(function, prepared.target).data;
    switch (data) {
        .identifier => {
            assert(mode == .initialize);
            const binding = function.module.analysis.node_map[prepared.target];
            assert(binding != no_index);
            try lower_context.initialize_binding(gpa, function, binding, value);
        },
        .object_pattern => |properties| try bind_object_pattern(
            gpa,
            function,
            properties,
            value,
            mode,
        ),
        else => {
            const elements = data.array_pattern;
            try bind_array_pattern(gpa, function, elements, value, mode);
        },
    }
}

//
// Returns whether an object pattern ends with a rest element.
//
pub fn has_rest_property(function: *const FunctionLowering, properties: []const NodeIndex) bool {
    if (properties.len == 0) {
        return false;
    }
    const last = lower_context.node_of(function, properties[properties.len - 1]).data;
    return last == .rest_element;
}

//
// Appends code that binds `value` to an object pattern: RequireObjectCoercible, each property
// read by its key, and the rest of the own enumerable properties when the pattern ends with
// `...rest`.
//
pub fn bind_object_pattern(
    gpa: Allocator,
    function: *FunctionLowering,
    properties: syntax_tree.NodeList,
    value: ir.Slot,
    mode: PatternMode,
) Allocator.Error!void {
    const items = syntax_tree.node_list_items(function.module.tree, properties);
    const mark = slot_mark(function);
    const source = new_slot(function);
    const key = new_slot(function);
    const element = new_slot(function);
    const excluded = new_slot(function);
    try call(gpa, function, source, "jsn_require_object_coercible", &.{value});
    const has_rest = has_rest_property(function, items);
    if (has_rest) {
        try call_infallible(gpa, function, excluded, "jsn_array_create", &.{});
    }
    for (items) |item| {
        const element_mark = slot_mark(function);
        const data = lower_context.node_of(function, item).data;
        switch (data) {
            .rest_element => |target| {
                const prepared = try prepare_target(gpa, function, target, mode);
                try call(gpa, function, element, "jsn_object_rest", &.{ source, excluded });
                try finish_target(gpa, function, prepared, element, mode);
            },
            else => {
                const property = data.property;
                if (property.is_computed) {
                    try lower_context.note_property_key(gpa, function.module, property.key);
                    try lower_expressions.lower_expression(gpa, function, property.key, key);
                    try call(gpa, function, key, "jsn_to_property_key", &.{key});
                } else {
                    const name = try lower_expressions.lower_static_key(
                        gpa,
                        function,
                        property.key,
                        key,
                    );
                    if (name == null and has_rest) {
                        try call(gpa, function, key, "jsn_to_property_key", &.{key});
                    }
                }
                const prepared = try prepare_target(gpa, function, property.value, mode);
                try call(gpa, function, element, "jsn_get_property", &.{ source, key });
                try finish_target(gpa, function, prepared, element, mode);
                if (has_rest) {
                    try call_infallible(
                        gpa,
                        function,
                        null,
                        "jsn_array_append",
                        &.{ excluded, key },
                    );
                }
            },
        }
        release_slots(function, element_mark);
    }
    release_slots(function, mark);
}

//
// Appends code that binds `value` to an array pattern through its iterator: each element takes
// the next value or undefined once the iterator is done, a hole skips one, a rest element takes
// every value left in a new array. A normal end closes an iterator that is not done; an exception
// in the pattern closes it, ignoring what its return() throws, and is thrown on.
//
pub fn bind_array_pattern(
    gpa: Allocator,
    function: *FunctionLowering,
    elements: syntax_tree.NodeList,
    value: ir.Slot,
    mode: PatternMode,
) Allocator.Error!void {
    const items = syntax_tree.node_list_items(function.module.tree, elements);
    const mark = slot_mark(function);
    const record = new_slot(function);
    const element = new_slot(function);
    try call(gpa, function, record, "jsn_get_iterator", &.{value});
    const outer_handler = function.handler;
    const close_on_throw = new_label(function);
    function.handler = close_on_throw;
    for (items) |item| {
        const element_mark = slot_mark(function);
        const data = lower_context.node_of(function, item).data;
        switch (data) {
            .array_hole => try call(gpa, function, null, "jsn_iterator_step", &.{record}),
            .rest_element => |target| {
                const prepared = try prepare_target(gpa, function, target, mode);
                const array = new_slot(function);
                try call_infallible(gpa, function, array, "jsn_array_create", &.{});
                const next = new_label(function);
                const done = new_label(function);
                try place(gpa, function, next);
                try call(gpa, function, element, "jsn_iterator_step", &.{record});
                try branch_if_equal(gpa, function, element, values.empty_value, done);
                try call_infallible(gpa, function, null, "jsn_array_append", &.{ array, element });
                try jump(gpa, function, next);
                try place(gpa, function, done);
                try finish_target(gpa, function, prepared, array, mode);
            },
            else => {
                const prepared = try prepare_target(gpa, function, item, mode);
                const has_value = new_label(function);
                try call(gpa, function, element, "jsn_iterator_step", &.{record});
                try branch_if_not_equal(gpa, function, element, values.empty_value, has_value);
                try constant(gpa, function, element, values.undefined_value);
                try place(gpa, function, has_value);
                try finish_target(gpa, function, prepared, element, mode);
            },
        }
        release_slots(function, element_mark);
    }
    function.handler = outer_handler;
    try call(gpa, function, null, "jsn_iterator_close", &.{record});
    const after = new_label(function);
    try jump(gpa, function, after);
    try emit_close_on_throw(gpa, function, close_on_throw, record);
    try place(gpa, function, after);
    release_slots(function, mark);
}

//
// Appends, at `label`, the code an exception goes to while an iterator in `record` is in use: it
// takes the exception (or a generator's return completion) and closes the iterator, as
// IteratorClose does with that completion: after an exception what return() throws is ignored,
// and after a generator's return completion what return() throws, or a result of return() that is
// not an object, is thrown instead. Then it throws the completion on to the current handler.
//
pub fn emit_close_on_throw(
    gpa: Allocator,
    function: *FunctionLowering,
    label: ir.Label,
    record: ir.Slot,
) Allocator.Error!void {
    const mark = slot_mark(function);
    const saved = new_slot(function);
    try place(gpa, function, label);
    try call_infallible(gpa, function, saved, "jsn_catch_completion", &.{});
    try call(gpa, function, null, "jsn_iterator_close_completion", &.{ record, saved });
    try call(gpa, function, null, "jsn_rethrow", &.{saved});
    release_slots(function, mark);
}

test {
    _ = @import("lower-patterns.test.zig");
}
