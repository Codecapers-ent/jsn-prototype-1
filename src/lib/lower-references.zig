//
// Lowers what assigns to or removes a reference: `=`, the compound and logical assignment
// operators, `++` and `--`, and `delete`. A reference is evaluated once into slots (the binding, or
// the object and key of a member), read and written from there, in the order ECMA-262 gives.
// Destructuring assignment is in lower-patterns.zig.
//

const std = @import("std");
const ir = @import("ir.zig");
const syntax_tree = @import("syntax-tree.zig");
const scope_analysis = @import("scope-analysis.zig");
const lower_context = @import("lower-context.zig");
const lower_expressions = @import("lower-expressions.zig");
const lower_patterns = @import("lower-patterns.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const NodeIndex = syntax_tree.NodeIndex;
const FunctionLowering = lower_context.FunctionLowering;
const no_index = scope_analysis.no_index;
const values = ir.values;
const call = lower_context.call;
const call_infallible = lower_context.call_infallible;
const constant = lower_context.constant;
const move = lower_context.move;
const place = lower_context.place;
const new_label = lower_context.new_label;
const new_slot = lower_context.new_slot;
const slot_mark = lower_context.slot_mark;
const release_slots = lower_context.release_slots;

//
// What kind of member a member reference is.
//
pub const MemberKind = enum {
    ordinary,
    private,
    super,
};

//
// A reference evaluated into slots.
//
pub const Reference = union(enum) {
    //
    // A binding, referred to at a node.
    //
    binding: BindingReference,

    //
    // A name no scope declares, a property of the global object.
    //
    global: []const u8,

    //
    // A property of an object.
    //
    member: MemberReference,
};

//
// A binding and the node that refers to it.
//
pub const BindingReference = struct {
    //
    // The binding.
    //
    binding: u32,

    //
    // The Identifier that refers to it.
    //
    node: NodeIndex,
};

//
// A member whose object (`this` for a super property) and key are in slots.
//
pub const MemberReference = struct {
    //
    // The slot holding the object.
    //
    object: ir.Slot,

    //
    // The slot holding the key, or the private name value.
    //
    key: ir.Slot,

    //
    // Ordinary, private or super.
    //
    kind: MemberKind,
};

//
// Appends code that evaluates the assignment target `node`, an Identifier or member expression,
// into a Reference, using new slots the caller releases. A computed key is kept as its value:
// the read and the write of the reference each check the base and then convert the key with
// ToPropertyKey, as V8 does, so `null[key] += 1` throws its TypeError before the key's toString
// runs, and a reference read and then written, as in `o[key] += 1`, converts the key twice, as
// node does, where the specification converts it once.
//
pub fn evaluate_reference(
    gpa: Allocator,
    function: *FunctionLowering,
    node: NodeIndex,
) Allocator.Error!Reference {
    const data = lower_context.node_of(function, node).data;
    if (data == .identifier) {
        const binding = function.module.analysis.node_map[node];
        if (binding == no_index) {
            return .{ .global = lower_context.string_of(function, data.identifier) };
        }
        return .{
            .binding = .{
                .binding = binding,
                .node = node,
            },
        };
    }
    const fields = data.member_expression;
    const object = new_slot(function);
    const key = new_slot(function);
    const is_super = try lower_expressions.lower_member_parts(gpa, function, fields, object, key);
    var kind: MemberKind = .ordinary;
    if (is_super) {
        kind = .super;
    } else if (lower_expressions.is_private_member(function, fields)) {
        kind = .private;
    }
    assert(object != key);
    return .{
        .member = .{
            .object = object,
            .key = key,
            .kind = kind,
        },
    };
}

//
// Appends a read of `reference` into `destination`.
//
pub fn get_reference(
    gpa: Allocator,
    function: *FunctionLowering,
    reference: Reference,
    destination: ir.Slot,
) Allocator.Error!void {
    switch (reference) {
        .binding => |fields| {
            try lower_context.read_binding(gpa, function, destination, fields.binding, fields.node);
        },
        .global => |name| {
            lower_context.note_global(function.module, name);
            const mark = slot_mark(function);
            const key = new_slot(function);
            try lower_context.load_string(gpa, function, key, name);
            try call(gpa, function, destination, "jsn_get_global", &.{key});
            release_slots(function, mark);
        },
        .member => |fields| {
            try lower_expressions.emit_member_get(
                gpa,
                function,
                fields.kind == .super,
                fields.kind == .private,
                fields.object,
                fields.key,
                destination,
            );
        },
    }
}

//
// Appends a write of `value` to `reference`, as an assignment: PutValue, with the rules of the
// function's code. In non-strict code a write to a name no scope declares makes a property of
// the global object, and a write the object refuses is ignored; strict mode code throws for both.
//
pub fn put_reference(
    gpa: Allocator,
    function: *FunctionLowering,
    reference: Reference,
    value: ir.Slot,
) Allocator.Error!void {
    const mark = slot_mark(function);
    switch (reference) {
        .binding => |fields| try lower_context.assign_binding(
            gpa,
            function,
            fields.binding,
            value,
            fields.node,
        ),
        .global => |name| {
            lower_context.note_global(function.module, name);
            const key = new_slot(function);
            try lower_context.load_string(gpa, function, key, name);
            const set_global = if (function.is_non_strict) "jsn_set_global_non_strict" else "jsn_set_global";
            try call(gpa, function, null, set_global, &.{ key, value });
        },
        .member => |fields| {
            switch (fields.kind) {
                .ordinary => try call(
                    gpa,
                    function,
                    null,
                    if (function.is_non_strict) "jsn_set_property_non_strict" else "jsn_set_property",
                    &.{ fields.object, fields.key, value },
                ),
                .private => try call(
                    gpa,
                    function,
                    null,
                    "jsn_private_set",
                    &.{ fields.object, fields.key, value },
                ),
                .super => {
                    const home = new_slot(function);
                    try lower_expressions.lower_home_object(gpa, function, home);
                    const set_super = if (function.is_non_strict)
                        "jsn_set_super_property_non_strict"
                    else
                        "jsn_set_super_property";
                    try call(
                        gpa,
                        function,
                        null,
                        set_super,
                        &.{ home, fields.object, fields.key, value },
                    );
                },
            }
        },
    }
    release_slots(function, mark);
}

//
// Returns the name an anonymous function assigned to `target` gets: the name of an Identifier
// target, nothing for a member.
//
pub fn target_name(
    function: *const FunctionLowering,
    target: NodeIndex,
) lower_expressions.NameSource {
    const node = lower_context.node_of(function, target);
    // `(f) = function () {}` names no function: a parenthesized target is no IdentifierRef, so
    // the assignment does no NamedEvaluation.
    if (node.data == .identifier and !node.is_parenthesized) {
        return .{ .static = lower_context.string_of(function, node.data.identifier) };
    }
    return .none;
}

//
// Returns the runtime function of a compound assignment operator, such as jsn_add for `+=`.
//
pub fn compound_operator_function(operator: syntax_tree.AssignmentOperator) []const u8 {
    assert(operator != .@"=");
    assert(operator != .@"||=" and operator != .@"&&=" and operator != .@"??=");

    return switch (operator) {
        .@"+=" => "jsn_add",
        .@"-=" => "jsn_subtract",
        .@"*=" => "jsn_multiply",
        .@"/=" => "jsn_divide",
        .@"%=" => "jsn_remainder",
        .@"**=" => "jsn_exponent",
        .@"<<=" => "jsn_shift_left",
        .@">>=" => "jsn_shift_right",
        .@">>>=" => "jsn_shift_right_unsigned",
        .@"|=" => "jsn_bitwise_or",
        .@"^=" => "jsn_bitwise_xor",
        else => "jsn_bitwise_and",
    };
}

//
// Appends code for an assignment expression into `destination`, whose value is the value
// assigned (or, for a logical assignment that assigns nothing, the target's value).
//
pub fn lower_assignment(
    gpa: Allocator,
    function: *FunctionLowering,
    fields: syntax_tree.Assignment,
    destination: ir.Slot,
) Allocator.Error!void {
    const mark = slot_mark(function);
    const value = new_slot(function);
    switch (fields.operator) {
        .@"=" => {
            const target = lower_context.node_of(function, fields.left).data;
            switch (target) {
                .object_pattern, .array_pattern => {
                    try lower_expressions.lower_expression(gpa, function, fields.right, value);
                    try lower_patterns.assign_pattern(gpa, function, fields.left, value);
                },
                else => {
                    const reference = try evaluate_reference(gpa, function, fields.left);
                    const name = target_name(function, fields.left);
                    try lower_expressions.lower_named_expression(
                        gpa,
                        function,
                        fields.right,
                        value,
                        name,
                    );
                    try put_reference(gpa, function, reference, value);
                },
            }
        },
        .@"||=", .@"&&=", .@"??=" => {
            const reference = try evaluate_reference(gpa, function, fields.left);
            try get_reference(gpa, function, reference, value);
            const done = new_label(function);
            var operator: syntax_tree.LogicalOperator = .@"??";
            if (fields.operator == .@"||=") {
                operator = .@"||";
            } else if (fields.operator == .@"&&=") {
                operator = .@"&&";
            }
            try lower_expressions.branch_past_logical_right(gpa, function, operator, value, done);
            const name = target_name(function, fields.left);
            try lower_expressions.lower_named_expression(gpa, function, fields.right, value, name);
            try put_reference(gpa, function, reference, value);
            try place(gpa, function, done);
        },
        else => {
            const reference = try evaluate_reference(gpa, function, fields.left);
            const right = new_slot(function);
            try get_reference(gpa, function, reference, value);
            try lower_expressions.lower_expression(gpa, function, fields.right, right);
            try call(
                gpa,
                function,
                value,
                compound_operator_function(fields.operator),
                &.{ value, right },
            );
            try put_reference(gpa, function, reference, value);
        },
    }
    try move(gpa, function, destination, value);
    release_slots(function, mark);
}

//
// Appends code for `++` or `--` into `destination`: the target read and converted with
// ToNumeric, one added or taken away, written back; the value is the new one for a prefix
// operator and the converted old one for a postfix operator.
//
pub fn lower_update(
    gpa: Allocator,
    function: *FunctionLowering,
    fields: syntax_tree.Update,
    destination: ir.Slot,
) Allocator.Error!void {
    const mark = slot_mark(function);
    const reference = try evaluate_reference(gpa, function, fields.argument);
    const old = new_slot(function);
    const updated = new_slot(function);
    try get_reference(gpa, function, reference, old);
    try call(gpa, function, old, "jsn_to_numeric", &.{old});
    if (fields.operator == .@"++") {
        try call(gpa, function, updated, "jsn_increment", &.{old});
    } else {
        try call(gpa, function, updated, "jsn_decrement", &.{old});
    }
    try put_reference(gpa, function, reference, updated);
    if (fields.is_prefix) {
        try move(gpa, function, destination, updated);
    } else {
        try move(gpa, function, destination, old);
    }
    release_slots(function, mark);
}

//
// Appends code for `delete argument` into `destination`: a member is deleted (TRUE, or a
// TypeError for a property that cannot be deleted, FALSE in non-strict code), a name, which only
// non-strict code can delete, gives FALSE for a binding and deletes a property of the global
// object otherwise, `delete super.x` throws a ReferenceError,
// a `?.` chain that short-circuits gives TRUE, and any other expression is evaluated and gives
// TRUE.
//
pub fn lower_delete(
    gpa: Allocator,
    function: *FunctionLowering,
    argument: NodeIndex,
    destination: ir.Slot,
) Allocator.Error!void {
    const data = lower_context.node_of(function, argument).data;
    switch (data) {
        .chain_expression => |inner| {
            const saved = function.optional_label;
            defer function.optional_label = saved;
            const short_circuit = new_label(function);
            const done = new_label(function);
            function.optional_label = short_circuit;
            try lower_delete(gpa, function, inner, destination);
            try lower_context.jump(gpa, function, done);
            try place(gpa, function, short_circuit);
            try constant(gpa, function, destination, values.true_value);
            try place(gpa, function, done);
        },
        .member_expression => |fields| {
            const mark = slot_mark(function);
            const object = new_slot(function);
            const key = new_slot(function);
            const is_super = try lower_expressions.lower_member_parts(
                gpa,
                function,
                fields,
                object,
                key,
            );
            if (is_super) {
                try lower_context.throw_with_message(
                    gpa,
                    function,
                    "jsn_throw_reference_error",
                    "Unsupported reference to 'super'.",
                );
            } else {
                // Non-strict code gets false for a property that cannot be deleted, where strict
                // mode code throws.
                const delete_property = if (function.is_non_strict) "jsn_delete_property_non_strict" else "jsn_delete_property";
                try call(gpa, function, destination, delete_property, &.{ object, key });
            }
            release_slots(function, mark);
        },
        // Only non-strict code can delete a name. A declared binding cannot be deleted, so it
        // gives false. Any other name is a property of the global object, deleted as one.
        .identifier => |name| {
            assert(function.is_non_strict);
            const binding = function.module.analysis.node_map[argument];
            if (binding != no_index) {
                try constant(gpa, function, destination, values.false_value);
                return;
            }
            const mark = slot_mark(function);
            const key = new_slot(function);
            try lower_context.load_string(gpa, function, key, lower_context.string_of(function, name));
            try call(gpa, function, destination, "jsn_delete_global", &.{key});
            release_slots(function, mark);
        },
        else => {
            try lower_expressions.lower_expression(gpa, function, argument, destination);
            try constant(gpa, function, destination, values.true_value);
        },
    }
}

test {
    _ = @import("lower-references.test.zig");
}
