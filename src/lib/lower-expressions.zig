//
// Lowers JavaScript expressions to IR: literals and constants, names, `this` and the other values
// a function takes from its caller, operators, short-circuit logic, conditionals, member access,
// optional chains, calls and `new`, array, object and template literals, tagged templates,
// `yield`, `await`, `import()` and `import.meta`. Each expression writes its value into a slot the
// caller chooses, and every operation that can throw goes to the current exception handler.
// Assignment, update and delete are in lower-references.zig, functions in lower-functions.zig and
// classes in lower-classes.zig.
//

const std = @import("std");
const diagnostic = @import("diagnostic.zig");
const ir = @import("ir.zig");
const commonjs = @import("commonjs.zig");
const stack_guard = @import("stack-guard.zig");
const syntax_tree = @import("syntax-tree.zig");
const scope_analysis = @import("scope-analysis.zig");
const lower_builder = @import("lower-builder.zig");
const lower_context = @import("lower-context.zig");
const lower_references = @import("lower-references.zig");
const lower_functions = @import("lower-functions.zig");
const lower_classes = @import("lower-classes.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const NodeIndex = syntax_tree.NodeIndex;
const NodeList = syntax_tree.NodeList;
const FunctionLowering = lower_context.FunctionLowering;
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
const new_slots = lower_context.new_slots;
const slot_mark = lower_context.slot_mark;
const release_slots = lower_context.release_slots;
const branch_if_equal = lower_context.branch_if_equal;
const branch_if_not_equal = lower_context.branch_if_not_equal;

//
// The name a function or class gets from where it stands, when it has none of its own
// (ECMA-262's NamedEvaluation): none, a name known while compiling, or a property key known only
// when the code runs.
//
pub const NameSource = union(enum) {
    //
    // The function keeps the empty name.
    //
    none,

    //
    // The name, as WTF-8.
    //
    static: []const u8,

    //
    // A property key in a slot, with the prefix jsn_function_set_name puts before it.
    //
    computed: ComputedName,
};

//
// A name from a property key in a slot.
//
pub const ComputedName = struct {
    //
    // The slot holding the property key.
    //
    key: ir.Slot,

    //
    // 0 for no prefix, 1 for "get", 2 for "set".
    //
    prefix: u64,
};

//
// Appends code that evaluates the expression `node` into `destination`.
//
pub fn lower_expression(
    gpa: Allocator,
    function: *FunctionLowering,
    node: NodeIndex,
    destination: ir.Slot,
) Allocator.Error!void {
    try stack_guard.check(lower_context.node_of(function, node).location);
    const data = lower_context.node_of(function, node).data;
    const saved_position = function.position;
    defer function.position = saved_position;
    if (call_position(function, node)) |position| {
        function.position = position;
    }
    switch (data) {
        .identifier => try lower_identifier(gpa, function, node, destination),
        .string_literal => |text| {
            try lower_context.load_string(
                gpa,
                function,
                destination,
                lower_context.string_of(function, text),
            );
        },
        .numeric_literal => |text| {
            const bits = try numeric_literal_bits(gpa, lower_context.string_of(function, text));
            try constant(gpa, function, destination, bits);
        },
        .bigint_literal => |text| try lower_bigint(
            gpa,
            function,
            lower_context.string_of(function, text),
            destination,
        ),
        .boolean_literal => |is_true| {
            if (is_true) {
                try constant(gpa, function, destination, values.true_value);
            } else {
                try constant(gpa, function, destination, values.false_value);
            }
        },
        .null_literal => try constant(gpa, function, destination, values.null_value),
        .regular_expression_literal => |text| {
            const mark = slot_mark(function);
            const first = try lower_context.load_bytes_arguments(
                gpa,
                function,
                lower_context.string_of(function, text),
            );
            try call(gpa, function, destination, "jsn_regexp_create", &.{ first, first + 1 });
            release_slots(function, mark);
        },
        .this_expression => try lower_this(gpa, function, destination),
        .array_expression => |elements| try lower_array(gpa, function, elements, destination),
        .object_expression => |properties| try lower_object(gpa, function, properties, destination),
        .function_expression, .arrow_function_expression => {
            try lower_functions.lower_function_value(gpa, function, node, destination, .none);
        },
        .class_expression => try lower_classes.lower_class(gpa, function, node, destination, .none),
        .template_literal => |fields| try lower_template(gpa, function, fields, destination),
        .tagged_template_expression => |fields| try lower_tagged_template(
            gpa,
            function,
            fields,
            destination,
        ),
        .member_expression => |fields| try lower_member(gpa, function, fields, destination),
        .call_expression => |fields| try lower_call(gpa, function, fields, destination),
        .chain_expression => |inner| try lower_chain(gpa, function, inner, destination),
        .new_expression => |fields| try lower_new(gpa, function, fields, destination),
        .meta_property => |fields| try lower_meta_property(gpa, function, fields, destination),
        .import_expression => |fields| try lower_import_call(gpa, function, fields, destination),
        .update_expression => |fields| try lower_references.lower_update(
            gpa,
            function,
            fields,
            destination,
        ),
        .unary_expression => |fields| try lower_unary(gpa, function, fields, destination),
        .binary_expression => |fields| try lower_binary(gpa, function, fields, destination),
        .logical_expression => |fields| try lower_logical(gpa, function, fields, destination),
        .conditional_expression => |fields| {
            // A chain, `a ? b : c ? d : e`, takes one turn of the loop for each condition, so its
            // length takes no stack.
            var chain = fields;
            var otherwise = new_label(function);
            const done = new_label(function);
            while (true) {
                try lower_condition(gpa, function, chain.test_expression, otherwise);
                try lower_expression(gpa, function, chain.consequent, destination);
                try jump(gpa, function, done);
                try place(gpa, function, otherwise);
                const alternate = lower_context.node_of(function, chain.alternate).data;
                if (alternate != .conditional_expression) {
                    break;
                }
                chain = alternate.conditional_expression;
                otherwise = new_label(function);
            }
            try lower_expression(gpa, function, chain.alternate, destination);
            try place(gpa, function, done);
        },
        .assignment_expression => |fields| {
            try lower_references.lower_assignment(gpa, function, fields, destination);
        },
        .sequence_expression => |expressions| {
            for (syntax_tree.node_list_items(function.module.tree, expressions)) |expression| {
                try lower_expression(gpa, function, expression, destination);
            }
        },
        .yield_expression => |fields| try lower_yield(gpa, function, fields, destination),
        .await_expression => |argument| {
            try lower_expression(gpa, function, argument, destination);
            if (function.kind == .async_module_body) {
                try lower_top_level_await(gpa, function, node, destination);
            } else {
                try call(gpa, function, destination, "jsn_await", &.{destination});
            }
        },
        else => unreachable,
    }
}

//
// Appends code that evaluates `node` into `destination`, giving an anonymous function or class
// the name `name` as ECMA-262's NamedEvaluation does.
//
pub fn lower_named_expression(
    gpa: Allocator,
    function: *FunctionLowering,
    node: NodeIndex,
    destination: ir.Slot,
    name: NameSource,
) Allocator.Error!void {
    if (name == .none or !is_anonymous_function_definition(function.module.tree, node)) {
        try lower_expression(gpa, function, node, destination);
        return;
    }
    const data = lower_context.node_of(function, node).data;
    switch (data) {
        .class_expression => try lower_classes.lower_class(gpa, function, node, destination, name),
        else => try lower_functions.lower_function_value(gpa, function, node, destination, name),
    }
}

//
// Returns whether `node` is a function or class expression with no name of its own, or an arrow
// function, in parentheses or not.
//
pub fn is_anonymous_function_definition(tree: *const syntax_tree.Tree, node: NodeIndex) bool {
    const data = syntax_tree.node_at(tree, node).data;
    switch (data) {
        .function_expression => |fields| return fields.id == null,
        .class_expression => |fields| return fields.id == null,
        .arrow_function_expression => return true,
        else => return false,
    }
}

//
// Returns the bits of the f64 a numeric literal's source text stands for: decimal with an
// optional fraction and exponent, or hexadecimal, octal or binary with its prefix, with `_`
// separators anywhere between digits. The value is rounded to the nearest f64, ties to even.
//
pub fn numeric_literal_bits(gpa: Allocator, text: []const u8) Allocator.Error!u64 {
    assert(text.len > 0);

    if (text.len > 2 and text[0] == '0') {
        switch (text[1]) {
            'x', 'X' => return @bitCast(__numeric_literal_bits_radix(text[2..], 4)),
            'o', 'O' => return @bitCast(__numeric_literal_bits_radix(text[2..], 3)),
            'b', 'B' => return @bitCast(__numeric_literal_bits_radix(text[2..], 1)),
            else => {},
        }
    }
    if (std.mem.indexOfScalar(u8, text, '_') == null) {
        const value = std.fmt.parseFloat(f64, text) catch unreachable;
        return @bitCast(value);
    }
    const digits = try gpa.alloc(u8, text.len);
    defer gpa.free(digits);
    var length: usize = 0;
    for (text) |byte| {
        if (byte != '_') {
            digits[length] = byte;
            length += 1;
        }
    }
    const value = std.fmt.parseFloat(f64, digits[0..length]) catch unreachable;
    return @bitCast(value);
}

//
// Returns the f64 nearest to the integer whose digits in `text` each hold `bits_per_digit` bits
// (1 binary, 3 octal, 4 hexadecimal), `_` skipped, rounding once, ties to even, however many
// digits there are: it keeps the top 64 bits and folds every lower bit into the lowest one, which
// rounds the same, then scales by the bits left out.
//
pub fn __numeric_literal_bits_radix(text: []const u8, bits_per_digit: u6) f64 {
    assert(bits_per_digit == 1 or bits_per_digit == 3 or bits_per_digit == 4);

    const radix = @as(u8, 1) << @intCast(bits_per_digit);
    var top: u64 = 0;
    var bit_length: u64 = 0;
    var dropped: u64 = 0;
    var is_sticky = false;
    for (text) |byte| {
        if (byte == '_') {
            continue;
        }
        const digit: u64 = std.fmt.charToDigit(byte, radix) catch unreachable;
        var bit: u6 = bits_per_digit;
        while (bit > 0) {
            bit -= 1;
            const value = (digit >> bit) & 1;
            if (bit_length == 0 and value == 0) {
                continue;
            }
            if (bit_length < 64) {
                top = (top << 1) | value;
            } else {
                dropped += 1;
                if (value == 1) {
                    is_sticky = true;
                }
            }
            bit_length += 1;
        }
    }
    if (is_sticky) {
        top |= 1;
    }
    const scale: i32 = @intCast(@min(dropped, 2048));
    return std.math.ldexp(@as(f64, @floatFromInt(top)), scale);
}

//
// Appends code that puts the BigInt a BigInt literal's text (with its `n`) stands for in
// `destination`, cached in a cell of its own.
//
pub fn lower_bigint(
    gpa: Allocator,
    function: *FunctionLowering,
    text: []const u8,
    destination: ir.Slot,
) Allocator.Error!void {
    const global = lower_context.new_global(function.module);
    const data = try lower_context.byte_blob(gpa, function.module, text);
    const mark = slot_mark(function);
    const first = try lower_context.load_constant_arguments(gpa, function, global, data);
    try call_infallible(
        gpa,
        function,
        destination,
        "jsn_bigint_constant",
        &.{ first, first + 1, first + 2 },
    );
    release_slots(function, mark);
}

//
// Appends a read of the name `node` refers to into `destination`: its binding, or the global of
// that name. `undefined`, `NaN` and `Infinity` with no binding are the constants the global object
// holds, which no program can change.
//
pub fn lower_identifier(
    gpa: Allocator,
    function: *FunctionLowering,
    node: NodeIndex,
    destination: ir.Slot,
) Allocator.Error!void {
    if (function.module.analysis.with_map[node] != no_index) {
        // A name inside a `with` statement's body is read from the object that holds it, or as
        // any name is when none does.
        const mark = slot_mark(function);
        const reference = try lower_references.evaluate_reference(gpa, function, node);
        try lower_references.get_reference(gpa, function, reference, destination);
        release_slots(function, mark);
        return;
    }
    try lower_identifier_outside_with(gpa, function, node, destination);
}

//
// Appends a read of the name `node` refers to as if no `with` statement were around it, for
// lower_identifier and the fallback of a `with` reference.
//
pub fn lower_identifier_outside_with(
    gpa: Allocator,
    function: *FunctionLowering,
    node: NodeIndex,
    destination: ir.Slot,
) Allocator.Error!void {
    const binding = function.module.analysis.node_map[node];
    if (binding != no_index) {
        try lower_context.read_binding(gpa, function, destination, binding, node);
        return;
    }
    const name = identifier_name(function, node);
    if (std.mem.eql(u8, name, "undefined")) {
        try constant(gpa, function, destination, values.undefined_value);
        return;
    }
    if (std.mem.eql(u8, name, "NaN")) {
        try constant(gpa, function, destination, @bitCast(std.math.nan(f64)));
        return;
    }
    if (std.mem.eql(u8, name, "Infinity")) {
        try constant(gpa, function, destination, @bitCast(std.math.inf(f64)));
        return;
    }
    try lower_context.note_global(gpa, function.module, name);
    const mark = slot_mark(function);
    const key = new_slot(function);
    try lower_context.load_string(gpa, function, key, name);
    try call(gpa, function, destination, "jsn_get_global", &.{key});
    release_slots(function, mark);
}

//
// Returns the name of the Identifier `node`.
//
pub fn identifier_name(function: *const FunctionLowering, node: NodeIndex) []const u8 {
    const data = lower_context.node_of(function, node).data;
    return lower_context.string_of(function, data.identifier);
}

//
// Returns the function scope `this`, `new.target`, `arguments` and `super` belong to from the
// current scope: the nearest function scope that is not an arrow function.
//
pub fn this_function_scope(function: *const FunctionLowering) u32 {
    const scopes = function.module.analysis.scopes.items;
    var current = function.function_scope;
    while (scopes[current].is_arrow) {
        current = scopes[scopes[current].parent].function;
    }
    assert(!scopes[current].is_arrow);
    return current;
}

//
// Returns the hidden binding of `kind` that function scope `scope` keeps, or no_index.
//
pub fn find_function_value_binding(
    function: *const FunctionLowering,
    scope: u32,
    kind: scope_analysis.BindingKind,
) u32 {
    var binding = lower_context.scope_at(function, scope).first_binding;
    while (binding != no_index) {
        const record = lower_context.binding_at(function, binding);
        if (record.kind == kind) {
            return binding;
        }
        binding = record.next_in_scope;
    }
    return no_index;
}

//
// Appends a read of a value a function takes from its caller (`this`, `new.target` or the active
// function, which are parameter slots) into `destination`: from the slot in the function itself,
// or from the hidden binding an arrow function reads it through.
//
pub fn lower_function_value(
    gpa: Allocator,
    function: *FunctionLowering,
    kind: scope_analysis.BindingKind,
    parameter_slot: ir.Slot,
    destination: ir.Slot,
) Allocator.Error!u32 {
    const target = this_function_scope(function);
    if (lower_context.scope_at(function, target).kind == .module) {
        try constant(gpa, function, destination, values.undefined_value);
        return target;
    }
    const binding = find_function_value_binding(function, target, kind);
    if (binding == no_index) {
        assert(target == function.function_scope);
        try move(gpa, function, destination, parameter_slot);
        return target;
    }
    try lower_context.read_binding(gpa, function, destination, binding, no_index);
    return target;
}

//
// Appends a read of `this` into `destination`, checked for EMPTY in a derived constructor, where
// `this` exists only once `super()` has returned.
//
pub fn lower_this(
    gpa: Allocator,
    function: *FunctionLowering,
    destination: ir.Slot,
) Allocator.Error!void {
    const target = try lower_function_value(
        gpa,
        function,
        .this_value,
        ir.parameter_slots.this,
        destination,
    );
    if (this_can_be_global_object(function, target)) function.module.uses_global_object = true;
    if (function.module.is_derived_constructor[target]) {
        try call(gpa, function, destination, "jsn_check_this_initialized", &.{destination});
    }
}

//
// Whether `this` in function scope `target` can be the global object: in a non-strict function,
// which a call with no receiver gives the global object as `this`. The function a CommonJS
// module's code is wrapped in, the only non-strict function at the top level of a module, is left
// out, since its `this` is always `module.exports`. Code that reaches the global object this way
// can read any global, so the linker keeps every built-in area (docs/tree-shaking.md).
//
pub fn this_can_be_global_object(function: *const FunctionLowering, target: u32) bool {
    const scope = lower_context.scope_at(function, target);
    if (scope.kind == .module) return false;
    if (lower_context.scope_at(function, scope.parent).kind == .module) return false;
    return switch (lower_context.node_of(function, scope.node).data) {
        .function_expression, .function_declaration => |fields| fields.is_non_strict,
        else => false,
    };
}

//
// Appends a read of the home object `super` looks up from into `destination`.
//
pub fn lower_home_object(
    gpa: Allocator,
    function: *FunctionLowering,
    destination: ir.Slot,
) Allocator.Error!void {
    const target = this_function_scope(function);
    const binding = find_function_value_binding(function, target, .home_object);
    if (binding != no_index and target != function.function_scope) {
        try lower_context.read_binding(gpa, function, destination, binding, no_index);
        return;
    }
    assert(target == function.function_scope);
    try call_infallible(
        gpa,
        function,
        destination,
        "jsn_function_home_object",
        &.{ir.parameter_slots.callee},
    );
}

//
// Appends code that builds an array literal into `destination`.
//
pub fn lower_array(
    gpa: Allocator,
    function: *FunctionLowering,
    elements: NodeList,
    destination: ir.Slot,
) Allocator.Error!void {
    const mark = slot_mark(function);
    const array = new_slot(function);
    const value = new_slot(function);
    try call_infallible(gpa, function, array, "jsn_array_create", &.{});
    for (syntax_tree.node_list_items(function.module.tree, elements)) |element| {
        const data = lower_context.node_of(function, element).data;
        switch (data) {
            .array_hole => try call_infallible(
                gpa,
                function,
                null,
                "jsn_array_append_hole",
                &.{array},
            ),
            .spread_element => |argument| {
                try lower_expression(gpa, function, argument, value);
                try call(gpa, function, null, "jsn_array_append_spread", &.{ array, value });
            },
            else => {
                try lower_expression(gpa, function, element, value);
                try call_infallible(gpa, function, null, "jsn_array_append", &.{ array, value });
            },
        }
    }
    try move(gpa, function, destination, array);
    release_slots(function, mark);
}

//
// Appends code that puts the key of a non-computed property name in `destination`: the string of
// an Identifier or string literal, the number of a numeric literal, the BigInt of a BigInt
// literal. The runtime turns a number or BigInt key into its string. Returns the key as a static
// name when it is a name or string, for NamedEvaluation.
//
pub fn lower_static_key(
    gpa: Allocator,
    function: *FunctionLowering,
    key: NodeIndex,
    destination: ir.Slot,
) Allocator.Error!?[]const u8 {
    const data = lower_context.node_of(function, key).data;
    switch (data) {
        .identifier => |text| {
            const name = lower_context.string_of(function, text);
            try lower_context.load_string(gpa, function, destination, name);
            return name;
        },
        .string_literal => |text| {
            const name = lower_context.string_of(function, text);
            try lower_context.load_string(gpa, function, destination, name);
            return name;
        },
        else => {
            try lower_expression(gpa, function, key, destination);
            return null;
        },
    }
}

//
// Appends code that evaluates a property name into `destination` as a property key: a computed
// key converted with ToPropertyKey, or a static key. Returns how a function value at the key is
// named.
//
pub fn lower_property_key(
    gpa: Allocator,
    function: *FunctionLowering,
    key: NodeIndex,
    is_computed: bool,
    destination: ir.Slot,
) Allocator.Error!NameSource {
    if (is_computed) {
        try lower_expression(gpa, function, key, destination);
        try call(gpa, function, destination, "jsn_to_property_key", &.{destination});
        return .{
            .computed = .{
                .key = destination,
                .prefix = 0,
            },
        };
    }
    const name = try lower_static_key(gpa, function, key, destination);
    if (name) |static_name| {
        return .{ .static = static_name };
    }
    return .{
        .computed = .{
            .key = destination,
            .prefix = 0,
        },
    };
}

//
// Returns whether an object literal property is `__proto__: value`, which sets the prototype
// instead of defining a property.
//
pub fn is_proto_setter(function: *const FunctionLowering, property: syntax_tree.Property) bool {
    if (property.is_computed or property.is_shorthand or property.is_method) {
        return false;
    }
    if (property.kind != .init) {
        return false;
    }
    const data = lower_context.node_of(function, property.key).data;
    switch (data) {
        .identifier => |text| return std.mem.eql(
            u8,
            lower_context.string_of(function, text),
            "__proto__",
        ),
        .string_literal => |text| return std.mem.eql(
            u8,
            lower_context.string_of(function, text),
            "__proto__",
        ),
        else => return false,
    }
}

//
// Appends code that builds an object literal into `destination`: each property, method,
// accessor, `__proto__` and spread in order.
//
pub fn lower_object(
    gpa: Allocator,
    function: *FunctionLowering,
    properties: NodeList,
    destination: ir.Slot,
) Allocator.Error!void {
    const mark = slot_mark(function);
    const object = new_slot(function);
    const key = new_slot(function);
    const value = new_slot(function);
    try call_infallible(gpa, function, object, "jsn_object_create", &.{});
    for (syntax_tree.node_list_items(function.module.tree, properties)) |entry| {
        const data = lower_context.node_of(function, entry).data;
        switch (data) {
            .spread_element => |argument| {
                try lower_expression(gpa, function, argument, value);
                function.module.copies_properties = true;
                try call(gpa, function, null, "jsn_copy_data_properties", &.{ object, value });
            },
            .property => |property| try __lower_object_property(
                gpa,
                function,
                property,
                object,
                key,
                value,
            ),
            else => unreachable,
        }
    }
    try move(gpa, function, destination, object);
    release_slots(function, mark);
}

//
// Appends code that adds one `property` to the object in `object`, using `key` and `value` as
// scratch slots.
//
pub fn __lower_object_property(
    gpa: Allocator,
    function: *FunctionLowering,
    property: syntax_tree.Property,
    object: ir.Slot,
    key: ir.Slot,
    value: ir.Slot,
) Allocator.Error!void {
    if (is_proto_setter(function, property)) {
        try lower_expression(gpa, function, property.value, value);
        try call(gpa, function, null, "jsn_object_set_prototype", &.{ object, value });
        return;
    }
    var name = try lower_property_key(gpa, function, property.key, property.is_computed, key);
    switch (property.kind) {
        .init => {
            if (property.is_method) {
                try lower_functions.lower_method_value(gpa, function, property.value, value, .{
                    .name = name,
                    .home_object = object,
                    .kind = .method,
                });
            } else {
                try lower_named_expression(gpa, function, property.value, value, name);
            }
            try call(gpa, function, null, "jsn_define_data_property", &.{ object, key, value });
        },
        .get, .set => {
            var accessor_kind: u64 = 0;
            var method_kind: lower_functions.MethodKind = .getter;
            if (property.kind == .set) {
                accessor_kind = 1;
                method_kind = .setter;
            }
            name = accessor_name(name, accessor_kind + 1);
            try lower_functions.lower_method_value(gpa, function, property.value, value, .{
                .name = name,
                .home_object = object,
                .kind = method_kind,
            });
            const kind_slot = new_slot(function);
            try constant(gpa, function, kind_slot, accessor_kind);
            try call(
                gpa,
                function,
                null,
                "jsn_define_accessor",
                &.{ object, key, value, kind_slot },
            );
            release_slots(function, kind_slot);
        },
    }
}

//
// Returns the name of a getter (`prefix` 1) or setter (`prefix` 2) at a key named `name`: a
// computed key gets the prefix at run time, and lower_method_value adds it to a static name.
//
pub fn accessor_name(name: NameSource, prefix: u64) NameSource {
    assert(prefix == 1 or prefix == 2);

    switch (name) {
        .computed => |computed| return .{
            .computed = .{
                .key = computed.key,
                .prefix = prefix,
            },
        },
        else => return name,
    }
}

//
// Appends code that builds the string of an untagged template literal into `destination`: each
// text part, and each substitution converted with ToString, concatenated in order.
//
pub fn lower_template(
    gpa: Allocator,
    function: *FunctionLowering,
    fields: syntax_tree.TemplateLiteral,
    destination: ir.Slot,
) Allocator.Error!void {
    const tree = function.module.tree;
    const quasis = syntax_tree.node_list_items(tree, fields.quasis);
    const expressions = syntax_tree.node_list_items(tree, fields.expressions);
    assert(quasis.len == expressions.len + 1);

    const mark = slot_mark(function);
    const result = new_slot(function);
    const part = new_slot(function);
    try lower_context.load_string(gpa, function, result, template_cooked(function, quasis[0]));
    for (expressions, 0..) |expression, index| {
        try lower_expression(gpa, function, expression, part);
        try call(gpa, function, part, "jsn_to_string", &.{part});
        try call(gpa, function, result, "jsn_add", &.{ result, part });
        const text = template_cooked(function, quasis[index + 1]);
        if (text.len > 0) {
            try lower_context.load_string(gpa, function, part, text);
            try call(gpa, function, result, "jsn_add", &.{ result, part });
        }
    }
    try move(gpa, function, destination, result);
    release_slots(function, mark);
}

//
// Returns the cooked text of a TemplateElement of an untagged template, which always has one.
//
pub fn template_cooked(function: *const FunctionLowering, element: NodeIndex) []const u8 {
    const data = lower_context.node_of(function, element).data.template_element;
    const cooked = data.cooked orelse unreachable;
    return lower_context.string_of(function, cooked);
}

//
// Adds the record jsn_template_object reads for a tagged template's parts and returns its blob:
// a u64 count, then for each part a u64 cooked length (all ones when the part has no cooked
// value), a u64 raw length, the cooked bytes, the raw bytes and padding to 8.
//
pub fn template_record_blob(
    gpa: Allocator,
    function: *FunctionLowering,
    quasis: []const NodeIndex,
) Allocator.Error!ir.DataId {
    var size: usize = 8;
    for (quasis) |element| {
        const data = lower_context.node_of(function, element).data.template_element;
        var cooked_length: u64 = 0;
        if (data.cooked) |cooked| {
            cooked_length = cooked.length;
        }
        size += 16 + std.mem.alignForward(usize, @intCast(cooked_length + data.raw.length), 8);
    }
    const bytes = try gpa.alloc(u8, size);
    var is_owned = true;
    errdefer if (is_owned) gpa.free(bytes);
    @memset(bytes, 0);
    std.mem.writeInt(u64, bytes[0..8], quasis.len, .little);
    var offset: usize = 8;
    for (quasis) |element| {
        const data = lower_context.node_of(function, element).data.template_element;
        const raw = lower_context.string_of(function, data.raw);
        var cooked: []const u8 = &.{};
        var cooked_length: u64 = std.math.maxInt(u64);
        if (data.cooked) |reference| {
            cooked = lower_context.string_of(function, reference);
            cooked_length = cooked.len;
        }
        std.mem.writeInt(u64, bytes[offset..][0..8], cooked_length, .little);
        std.mem.writeInt(u64, bytes[offset + 8 ..][0..8], raw.len, .little);
        offset += 16;
        @memcpy(bytes[offset..][0..cooked.len], cooked);
        @memcpy(bytes[offset + cooked.len ..][0..raw.len], raw);
        offset += std.mem.alignForward(usize, cooked.len + raw.len, 8);
    }
    assert(offset == size);
    const id = try lower_context.add_data_blob(gpa, function.module, bytes, 8);
    is_owned = false;
    return id;
}

//
// Appends code that calls a tagged template's tag with the site's frozen strings array (cached
// per site) and the substitutions, `this` being the object of a member tag, into `destination`.
//
pub fn lower_tagged_template(
    gpa: Allocator,
    function: *FunctionLowering,
    fields: syntax_tree.TaggedTemplate,
    destination: ir.Slot,
) Allocator.Error!void {
    const tree = function.module.tree;
    const template = lower_context.node_of(function, fields.quasi).data.template_literal;
    const quasis = syntax_tree.node_list_items(tree, template.quasis);
    const expressions = syntax_tree.node_list_items(tree, template.expressions);
    const mark = slot_mark(function);
    const callee = new_slot(function);
    const this = new_slot(function);
    try lower_callee(gpa, function, fields.tag, callee, this);
    const count: u32 = @intCast(expressions.len + 1);
    const first = new_slots(function, count);
    const record = try template_record_blob(gpa, function, quasis);
    const global = lower_context.new_global(function.module);
    const cell = new_slot(function);
    const info = new_slot(function);
    try lower_context.load_global_address(gpa, function, cell, global);
    try lower_context.load_data_address(gpa, function, info, record);
    try call_infallible(gpa, function, first, "jsn_template_object", &.{ cell, info });
    for (expressions, 1..) |expression, index| {
        try lower_expression(gpa, function, expression, first + @as(u32, @intCast(index)));
    }
    try emit_call_with_slots(gpa, function, callee, this, first, count, destination);
    release_slots(function, mark);
}

//
// Returns the place V8 gives a call, a `new` or a tagged template in its call sites, or null for
// any other node: the property's name for a call of a member, as in `a.b()`, and otherwise where
// the node starts. The text before a CommonJS module's own text on its first line, the start of
// the module wrapper (commonjs.zig), is not counted, as node compiles the module's text alone.
//
pub fn call_position(function: *const FunctionLowering, node: NodeIndex) ?ir.SourcePosition {
    const tree = function.module.tree;
    var at_node = node;
    switch (lower_context.node_of(function, node).data) {
        .call_expression => |fields| {
            const callee = lower_context.node_of(function, fields.callee).data;
            if (callee == .member_expression and !callee.member_expression.is_computed) {
                at_node = callee.member_expression.property;
            }
        },
        .new_expression, .tagged_template_expression => {},
        else => return null,
    }
    const location = syntax_tree.node_at(tree, at_node).location;
    var column = location.column;
    if (location.line == 1) {
        column -= @min(column - 1, commonjs_head_length(function.module.source));
    }
    return .{
        .line = @intCast(@min(location.line, std.math.maxInt(u32))),
        .column = @intCast(@min(column, std.math.maxInt(u32))),
    };
}

//
// Returns how many characters the module wrapper takes on the first line of a CommonJS module's
// source, up to the end of its factory function's opening, or 0 for any other module.
//
pub fn commonjs_head_length(source: []const u8) u64 {
    const line_end = std.mem.indexOfScalar(u8, source, '\n') orelse source.len;
    const at = std.mem.indexOf(u8, source[0..line_end], commonjs.factory_prefix) orelse return 0;
    return at + commonjs.factory_prefix.len;
}

//
// Appends a jsn_call of `callee` with `this` and the `count` consecutive argument slots from
// `first`, into `destination`.
//
pub fn emit_call_with_slots(
    gpa: Allocator,
    function: *FunctionLowering,
    callee: ir.Slot,
    this: ir.Slot,
    first: ir.Slot,
    count: u32,
    destination: ir.Slot,
) Allocator.Error!void {
    const mark = slot_mark(function);
    const count_slot = new_slot(function);
    const pointer = new_slot(function);
    try constant(gpa, function, count_slot, count);
    try load_arguments_pointer(gpa, function, pointer, first, count);
    try call(gpa, function, destination, "jsn_call", &.{ callee, this, count_slot, pointer });
    release_slots(function, mark);
}

//
// Appends code that puts the address of the argument slots from `first` in `destination`, or 0
// when there are none.
//
pub fn load_arguments_pointer(
    gpa: Allocator,
    function: *FunctionLowering,
    destination: ir.Slot,
    first: ir.Slot,
    count: u32,
) Allocator.Error!void {
    if (count == 0) {
        try constant(gpa, function, destination, 0);
        return;
    }
    try lower_builder.emit(gpa, &function.builder, .{
        .address_of_slot = .{
            .destination = destination,
            .slot = first,
        },
    });
}

//
// Appends a nullish check of `slot` that goes to the current optional chain's short-circuit label.
//
pub fn branch_if_nullish(
    gpa: Allocator,
    function: *FunctionLowering,
    slot: ir.Slot,
) Allocator.Error!void {
    assert(function.optional_label != no_index);

    try branch_if_equal(gpa, function, slot, values.undefined_value, function.optional_label);
    try branch_if_equal(gpa, function, slot, values.null_value, function.optional_label);
}

//
// Appends code that evaluates a member expression's object into `object` and its key into `key`
// (a string for `.name`, the value for `[expression]`; for `super.name` the object is `this`).
// Returns whether it is a super property. A private name puts the private name value in `key`.
// `is_read` says that the member is only read, not written, deleted or called, so a computed key
// on an object of the program's own is narrowed as such a read (note_member_read_key).
//
pub fn lower_member_parts(
    gpa: Allocator,
    function: *FunctionLowering,
    fields: syntax_tree.Member,
    object: ir.Slot,
    key: ir.Slot,
    is_read: bool,
) Allocator.Error!bool {
    const object_node = lower_context.node_of(function, fields.object);
    var is_super = false;
    if (object_node.data == .super) {
        is_super = true;
        try lower_this(gpa, function, object);
    } else {
        try lower_expression(gpa, function, fields.object, object);
        if (fields.is_optional) {
            try branch_if_nullish(gpa, function, object);
        }
    }
    if (fields.is_computed) {
        if (is_read and !is_super) {
            try lower_context.note_member_read_key(gpa, function.module, fields.object, fields.property);
        } else {
            try lower_context.note_property_key(gpa, function.module, fields.property);
        }
        try lower_expression(gpa, function, fields.property, key);
        return is_super;
    }
    const property = lower_context.node_of(function, fields.property);
    switch (property.data) {
        .private_identifier => {
            const binding = function.module.analysis.node_map[fields.property];
            assert(binding != no_index);
            try lower_context.read_binding(gpa, function, key, binding, no_index);
        },
        .identifier => |text| {
            try lower_context.load_string(
                gpa,
                function,
                key,
                lower_context.string_of(function, text),
            );
        },
        else => unreachable,
    }
    return is_super;
}

//
// Returns whether a member expression's property is a private name.
//
pub fn is_private_member(function: *const FunctionLowering, fields: syntax_tree.Member) bool {
    if (fields.is_computed) {
        return false;
    }
    return lower_context.node_of(function, fields.property).data == .private_identifier;
}

//
// Appends the read of a property whose object and key are in slots into `destination`: a super
// property, a private name or an ordinary property.
//
pub fn emit_member_get(
    gpa: Allocator,
    function: *FunctionLowering,
    is_super: bool,
    is_private: bool,
    object: ir.Slot,
    key: ir.Slot,
    destination: ir.Slot,
) Allocator.Error!void {
    if (is_super) {
        const home = new_slot(function);
        try lower_home_object(gpa, function, home);
        try call(gpa, function, destination, "jsn_get_super_property", &.{ home, object, key });
        release_slots(function, home);
        return;
    }
    if (is_private) {
        try call(gpa, function, destination, "jsn_private_get", &.{ object, key });
        return;
    }
    try call(gpa, function, destination, "jsn_get_property", &.{ object, key });
}

//
// Appends code that reads a member expression into `destination`.
//
pub fn lower_member(
    gpa: Allocator,
    function: *FunctionLowering,
    fields: syntax_tree.Member,
    destination: ir.Slot,
) Allocator.Error!void {
    const mark = slot_mark(function);
    const object = new_slot(function);
    const key = new_slot(function);
    const is_super = try lower_member_parts(gpa, function, fields, object, key, true);
    const is_private = is_private_member(function, fields);
    try emit_member_get(gpa, function, is_super, is_private, object, key, destination);
    release_slots(function, mark);
}

//
// Appends code that evaluates the callee of a call into `callee` and the `this` it is called with
// into `this`: the object of a member callee, or undefined.
//
pub fn lower_callee(
    gpa: Allocator,
    function: *FunctionLowering,
    node: NodeIndex,
    callee: ir.Slot,
    this: ir.Slot,
) Allocator.Error!void {
    try stack_guard.check(lower_context.node_of(function, node).location);
    const data = lower_context.node_of(function, node).data;
    switch (data) {
        .member_expression => |fields| {
            const mark = slot_mark(function);
            const key = new_slot(function);
            const is_super = try lower_member_parts(gpa, function, fields, this, key, false);
            const is_private = is_private_member(function, fields);
            try emit_member_get(gpa, function, is_super, is_private, this, key, callee);
            release_slots(function, mark);
        },
        .chain_expression => |inner| {
            if (lower_context.node_of(function, inner).data != .member_expression) {
                try lower_expression(gpa, function, node, callee);
                try constant(gpa, function, this, values.undefined_value);
                return;
            }
            try __lower_callee_chain(gpa, function, inner, callee, this);
        },
        .identifier => {
            if (function.module.analysis.with_map[node] == no_index) {
                try lower_identifier_outside_with(gpa, function, node, callee);
                try constant(gpa, function, this, values.undefined_value);
                return;
            }
            // A function a `with` object holds is called with the object as `this`, its
            // environment's WithBaseObject; otherwise `this` is undefined.
            const mark = slot_mark(function);
            const key = new_slot(function);
            const otherwise = new_label(function);
            const done = new_label(function);
            try lower_references.lower_with_lookup(gpa, function, node, this, key);
            try lower_context.branch_if_equal(gpa, function, this, values.undefined_value, otherwise);
            try call(gpa, function, callee, "jsn_with_get", &.{ this, key });
            try lower_context.jump(gpa, function, done);
            try place(gpa, function, otherwise);
            try lower_identifier_outside_with(gpa, function, node, callee);
            try place(gpa, function, done);
            release_slots(function, mark);
        },
        else => {
            try lower_expression(gpa, function, node, callee);
            try constant(gpa, function, this, values.undefined_value);
        },
    }
}

//
// Appends the callee of a call whose callee is an optional chain that ends in a member, as in
// `(a?.b)()`: a parenthesized expression keeps the chain's Reference, so the call gets the
// member's object as `this`. When the chain short-circuits, the callee and `this` are undefined.
//
pub fn __lower_callee_chain(
    gpa: Allocator,
    function: *FunctionLowering,
    inner: NodeIndex,
    callee: ir.Slot,
    this: ir.Slot,
) Allocator.Error!void {
    const saved = function.optional_label;
    defer function.optional_label = saved;
    const short_circuit = new_label(function);
    const done = new_label(function);
    function.optional_label = short_circuit;
    try lower_callee(gpa, function, inner, callee, this);
    try jump(gpa, function, done);
    try place(gpa, function, short_circuit);
    try constant(gpa, function, callee, values.undefined_value);
    try constant(gpa, function, this, values.undefined_value);
    try place(gpa, function, done);
}

//
// Returns whether a call is `console.log("text")` with `console` a global, which the runtime's
// jsn_console_log_string writes without building the string value.
//
pub fn is_console_log_of_string(function: *const FunctionLowering, fields: syntax_tree.Call) bool {
    if (fields.is_optional or fields.arguments.count != 1) {
        return false;
    }
    const argument = syntax_tree.node_list_items(function.module.tree, fields.arguments)[0];
    if (lower_context.node_of(function, argument).data != .string_literal) {
        return false;
    }
    const callee = lower_context.node_of(function, fields.callee).data;
    if (callee != .member_expression) {
        return false;
    }
    const member = callee.member_expression;
    if (member.is_computed or member.is_optional) {
        return false;
    }
    const object = lower_context.node_of(function, member.object).data;
    if (object != .identifier) {
        return false;
    }
    if (function.module.analysis.node_map[member.object] != no_index) {
        return false;
    }
    if (!std.mem.eql(u8, lower_context.string_of(function, object.identifier), "console")) {
        return false;
    }
    const property = lower_context.node_of(function, member.property).data;
    return std.mem.eql(u8, lower_context.string_of(function, property.identifier), "log");
}

//
// Returns whether any of `arguments` is a spread element.
//
pub fn has_spread(function: *const FunctionLowering, arguments: NodeList) bool {
    for (syntax_tree.node_list_items(function.module.tree, arguments)) |argument| {
        if (lower_context.node_of(function, argument).data == .spread_element) {
            return true;
        }
    }
    return false;
}

//
// Appends code that evaluates `arguments` into consecutive new slots and returns the first.
//
pub fn lower_argument_slots(
    gpa: Allocator,
    function: *FunctionLowering,
    arguments: NodeList,
) Allocator.Error!ir.Slot {
    const items = syntax_tree.node_list_items(function.module.tree, arguments);
    if (items.len == 0) {
        return function.builder.slot_top;
    }
    const first = new_slots(function, @intCast(items.len));
    for (items, 0..) |argument, index| {
        try lower_expression(gpa, function, argument, first + @as(u32, @intCast(index)));
    }
    return first;
}

//
// Appends code that evaluates `arguments`, with spreads, into a new array in `destination`.
//
pub fn lower_argument_array(
    gpa: Allocator,
    function: *FunctionLowering,
    arguments: NodeList,
    destination: ir.Slot,
) Allocator.Error!void {
    try lower_array(gpa, function, arguments, destination);
}

//
// Appends code for a call expression into `destination`: `super(...)`, the console.log fast
// path, or a call of its callee with its `this` and arguments.
//
pub fn lower_call(
    gpa: Allocator,
    function: *FunctionLowering,
    fields: syntax_tree.Call,
    destination: ir.Slot,
) Allocator.Error!void {
    if (lower_context.node_of(function, fields.callee).data == .super) {
        try lower_functions.lower_super_call(gpa, function, fields.arguments, destination);
        return;
    }
    if (is_console_log_of_string(function, fields)) {
        const argument = syntax_tree.node_list_items(function.module.tree, fields.arguments)[0];
        const text = lower_context.node_of(function, argument).data.string_literal;
        const string = try lower_context.string_constant_of(
            gpa,
            function.module,
            lower_context.string_of(function, text),
        );
        const mark = slot_mark(function);
        const first = try lower_context.load_constant_arguments(
            gpa,
            function,
            string.global,
            string.data,
        );
        try call(
            gpa,
            function,
            destination,
            "jsn_console_log_string",
            &.{ first, first + 1, first + 2 },
        );
        release_slots(function, mark);
        return;
    }
    const mark = slot_mark(function);
    const callee = new_slot(function);
    const this = new_slot(function);
    try lower_callee(gpa, function, fields.callee, callee, this);
    if (fields.is_optional) {
        try branch_if_nullish(gpa, function, callee);
    }
    if (has_spread(function, fields.arguments)) {
        const array = new_slot(function);
        try lower_argument_array(gpa, function, fields.arguments, array);
        try call(gpa, function, destination, "jsn_call_spread", &.{ callee, this, array });
    } else {
        const first = try lower_argument_slots(gpa, function, fields.arguments);
        try emit_call_with_slots(
            gpa,
            function,
            callee,
            this,
            first,
            fields.arguments.count,
            destination,
        );
    }
    release_slots(function, mark);
}

//
// Appends code for an optional chain into `destination`: the chain, or undefined as soon as a
// `?.` finds null or undefined.
//
pub fn lower_chain(
    gpa: Allocator,
    function: *FunctionLowering,
    inner: NodeIndex,
    destination: ir.Slot,
) Allocator.Error!void {
    const saved = function.optional_label;
    defer function.optional_label = saved;
    const short_circuit = new_label(function);
    const done = new_label(function);
    function.optional_label = short_circuit;
    try lower_expression(gpa, function, inner, destination);
    try jump(gpa, function, done);
    try place(gpa, function, short_circuit);
    try constant(gpa, function, destination, values.undefined_value);
    try place(gpa, function, done);
}

//
// Appends code for `new callee(arguments)` into `destination`.
//
pub fn lower_new(
    gpa: Allocator,
    function: *FunctionLowering,
    fields: syntax_tree.New,
    destination: ir.Slot,
) Allocator.Error!void {
    const mark = slot_mark(function);
    const callee = new_slot(function);
    try lower_expression(gpa, function, fields.callee, callee);
    if (has_spread(function, fields.arguments)) {
        const array = new_slot(function);
        try lower_argument_array(gpa, function, fields.arguments, array);
        try call(gpa, function, destination, "jsn_construct_spread", &.{ callee, array, callee });
    } else {
        const first = try lower_argument_slots(gpa, function, fields.arguments);
        const count = new_slot(function);
        const pointer = new_slot(function);
        try constant(gpa, function, count, fields.arguments.count);
        try load_arguments_pointer(gpa, function, pointer, first, fields.arguments.count);
        try call(gpa, function, destination, "jsn_construct", &.{ callee, count, pointer, callee });
    }
    release_slots(function, mark);
}

//
// Appends code for `new.target` or `import.meta` into `destination`.
//
pub fn lower_meta_property(
    gpa: Allocator,
    function: *FunctionLowering,
    fields: syntax_tree.MetaProperty,
    destination: ir.Slot,
) Allocator.Error!void {
    const meta = identifier_name(function, fields.meta);
    if (std.mem.eql(u8, meta, "new")) {
        _ = try lower_function_value(
            gpa,
            function,
            .new_target,
            ir.parameter_slots.new_target,
            destination,
        );
        return;
    }
    const data = try lower_context.module_index_blob(gpa, function.module);
    const mark = slot_mark(function);
    const index = new_slot(function);
    try lower_context.load_blob_word(gpa, function, index, data);
    try call(gpa, function, destination, "jsn_import_meta", &.{index});
    release_slots(function, mark);
}

//
// Appends the await of a module body's top-level `await` expression `node`, whose operand is in
// `destination` and which leaves the awaited value there. It calls jsn_module_await with the
// module's index and the text node prints after the file URL when the program ends with the module
// still waiting there: `:<line>`, the source line and a caret under the `await`.
//
pub fn lower_top_level_await(
    gpa: Allocator,
    function: *FunctionLowering,
    node: NodeIndex,
    destination: ir.Slot,
) Allocator.Error!void {
    assert(function.kind == .async_module_body);

    const location = lower_context.node_of(function, node).location;
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(gpa);

    try append_await_location(gpa, &text, function.module.source, location);
    const data = try lower_context.module_index_blob(gpa, function.module);
    const mark = slot_mark(function);
    const index = new_slot(function);
    const location_text = new_slot(function);
    try lower_context.load_blob_word(gpa, function, index, data);
    try lower_context.load_string(gpa, function, location_text, text.items);
    try call(gpa, function, destination, "jsn_module_await", &.{ index, destination, location_text });
    release_slots(function, mark);
}

//
// Appends to `text` where an `await` at `location` in `source` is, as node's unsettled top-level
// await warning prints it after the file URL: `:<line>`, a line feed, the source line, a line
// feed, and spaces up to the await's column (in UTF-16 code units, as node counts) then `^`. The
// source line is empty when `source` does not reach the line, as when the compiler did not read
// the source again.
//
pub fn append_await_location(
    gpa: Allocator,
    text: *std.ArrayList(u8),
    source: []const u8,
    location: diagnostic.SourceLocation,
) Allocator.Error!void {
    assert(location.line >= 1);
    assert(location.column >= 1);

    var line_start: u64 = 0;
    var line: u64 = 1;
    while (line < location.line and line_start < source.len) {
        const end = std.mem.indexOfScalarPos(u8, source, line_start, '\n') orelse source.len;
        line_start = end + 1;
        line += 1;
    }
    var line_text: []const u8 = "";
    if (line == location.line and line_start < source.len) {
        const end = std.mem.indexOfScalarPos(u8, source, line_start, '\n') orelse source.len;
        line_text = std.mem.trimEnd(u8, source[line_start..end], "\r");
    }
    var number: [20]u8 = undefined;
    const digits = std.fmt.bufPrint(&number, "{d}", .{location.line}) catch unreachable;
    try text.append(gpa, ':');
    try text.appendSlice(gpa, digits);
    try text.append(gpa, '\n');
    try text.appendSlice(gpa, line_text);
    try text.append(gpa, '\n');
    const prefix = line_text[0..@min(location.column - 1, line_text.len)];
    for (prefix) |byte| {
        // A UTF-16 code unit for each byte that starts a UTF-8 sequence, and a second for each
        // four-byte sequence, which is a surrogate pair.
        if (byte & 0xC0 != 0x80) {
            try text.append(gpa, ' ');
        }
        if (byte >= 0xF0) {
            try text.append(gpa, ' ');
        }
    }
    try text.append(gpa, '^');
}

//
// Appends code for `import(source, options)` into `destination`: a string literal source names a
// module compiled into the program by its index (jsn_dynamic_import); any other source is resolved
// by the runtime against the importing module's path (jsn_dynamic_import_specifier). A source
// phase call, `import.source(...)`, calls jsn_dynamic_import_source or
// jsn_dynamic_import_source_specifier instead, which ask for the module's source object.
//
pub fn lower_import_call(
    gpa: Allocator,
    function: *FunctionLowering,
    fields: syntax_tree.ImportExpression,
    destination: ir.Slot,
) Allocator.Error!void {
    if (fields.is_require_index) {
        try lower_require_index(gpa, function, fields, destination);
        return;
    }
    function.module.uses_dynamic_import = true;
    const mark = slot_mark(function);
    const index = new_slot(function);
    const specifier = new_slot(function);
    const options = new_slot(function);
    try lower_expression(gpa, function, fields.source, specifier);
    if (fields.options) |options_node| {
        try lower_expression(gpa, function, options_node, options);
    } else {
        try constant(gpa, function, options, values.undefined_value);
    }
    const source = lower_context.node_of(function, fields.source);
    if (source.data == .string_literal) {
        const text = lower_context.string_of(function, source.data.string_literal);
        var attributes: []const syntax_tree.RequestAttribute = &.{};
        var type_attribute: [1]syntax_tree.RequestAttribute = undefined;
        if (fields.options) |options_node| {
            if (written_import_type(function, options_node)) |import_type| {
                type_attribute[0] = .{
                    .key = "type",
                    .value = import_type,
                };
                attributes = &type_attribute;
            }
        }
        const request = try lower_context.add_attributed_request(
            gpa,
            function.module,
            text,
            attributes,
            source.location,
            false,
        );
        const data = try lower_context.request_index_blob(gpa, function.module, request);
        try lower_context.load_blob_word(gpa, function, index, data);
        const referrer = new_slot(function);
        try lower_context.load_blob_word(gpa, function, referrer, try lower_context.module_index_blob(gpa, function.module));
        const name = if (fields.is_source_phase) "jsn_dynamic_import_source" else "jsn_dynamic_import";
        try call(gpa, function, destination, name, &.{ index, referrer, specifier, options });
    } else {
        const data = try lower_context.module_index_blob(gpa, function.module);
        try lower_context.load_blob_word(gpa, function, index, data);
        const name = if (fields.is_source_phase)
            "jsn_dynamic_import_source_specifier"
        else
            "jsn_dynamic_import_specifier";
        try call(gpa, function, destination, name, &.{ index, specifier, options });
    }
    release_slots(function, mark);
}

//
// Returns the `type` import attribute the options of an `import()` call write out, as in
// `{ with: { type: "json" } }`, or null when they have none or hold anything but plain entries
// with a string for the type, so only running the program tells it.
//
pub fn written_import_type(function: *const FunctionLowering, options: NodeIndex) ?[]const u8 {
    const attributes = written_property(function, options, "with") orelse return null;
    const value = written_property(function, attributes, "type") orelse return null;
    const data = lower_context.node_of(function, value).data;
    if (data != .string_literal) {
        return null;
    }
    return lower_context.string_of(function, data.string_literal);
}

//
// Returns the value of the last entry named `name` of the object literal `node`, or null when
// `node` is not an object literal, has no such entry, or holds a spread, a method, an accessor or
// a computed key.
//
pub fn written_property(function: *const FunctionLowering, node: NodeIndex, name: []const u8) ?NodeIndex {
    const data = lower_context.node_of(function, node).data;
    if (data != .object_expression) {
        return null;
    }
    var found: ?NodeIndex = null;
    for (syntax_tree.node_list_items(function.module.tree, data.object_expression)) |item| {
        const entry = lower_context.node_of(function, item).data;
        if (entry != .property or entry.property.kind != .init or entry.property.is_method or
            entry.property.is_computed)
        {
            return null;
        }
        const key = switch (lower_context.node_of(function, entry.property.key).data) {
            .identifier, .string_literal => |text| lower_context.string_of(function, text),
            else => continue,
        };
        if (std.mem.eql(u8, key, name)) {
            found = entry.property.value;
        }
    }
    return found;
}

//
// Appends code for `import.require("...")` into `destination`: the index, as a number, of the
// module its specifier names when it is required, which the linker fills in, or -1 when no
// module was compiled in for it (jsn_module_index_number).
//
pub fn lower_require_index(
    gpa: Allocator,
    function: *FunctionLowering,
    fields: syntax_tree.ImportExpression,
    destination: ir.Slot,
) Allocator.Error!void {
    assert(fields.is_require_index);
    assert(fields.options == null);

    const source = lower_context.node_of(function, fields.source);
    assert(source.data == .string_literal);
    const mark = slot_mark(function);
    const index = new_slot(function);
    const text = lower_context.string_of(function, source.data.string_literal);
    const request = try lower_context.add_require_request(
        gpa,
        function.module,
        text,
        source.location,
    );
    const data = try lower_context.request_index_blob(gpa, function.module, request);
    try lower_context.load_blob_word(gpa, function, index, data);
    try call(gpa, function, destination, "jsn_module_index_number", &.{index});
    release_slots(function, mark);
}

//
// Appends code for a unary expression into `destination`.
//
pub fn lower_unary(
    gpa: Allocator,
    function: *FunctionLowering,
    fields: syntax_tree.Unary,
    destination: ir.Slot,
) Allocator.Error!void {
    switch (fields.operator) {
        .delete => try lower_references.lower_delete(gpa, function, fields.argument, destination),
        .typeof => try lower_typeof(gpa, function, fields.argument, destination),
        .void => {
            try lower_expression(gpa, function, fields.argument, destination);
            try constant(gpa, function, destination, values.undefined_value);
        },
        .@"!" => {
            try lower_expression(gpa, function, fields.argument, destination);
            try call_infallible(gpa, function, destination, "jsn_logical_not", &.{destination});
        },
        .@"-" => {
            try lower_expression(gpa, function, fields.argument, destination);
            try call(gpa, function, destination, "jsn_negate", &.{destination});
        },
        .@"+" => {
            try lower_expression(gpa, function, fields.argument, destination);
            try call(gpa, function, destination, "jsn_to_number", &.{destination});
        },
        .@"~" => {
            try lower_expression(gpa, function, fields.argument, destination);
            try call(gpa, function, destination, "jsn_bitwise_not", &.{destination});
        },
    }
}

//
// Appends code for `typeof argument` into `destination`: an unresolvable name gives "undefined"
// instead of a ReferenceError.
//
pub fn lower_typeof(
    gpa: Allocator,
    function: *FunctionLowering,
    argument: NodeIndex,
    destination: ir.Slot,
) Allocator.Error!void {
    const data = lower_context.node_of(function, argument).data;
    if (data == .identifier and function.module.analysis.with_map[argument] != no_index) {
        // A name a `with` object holds is read from it; otherwise the name is looked at as it
        // would be outside the `with` statement.
        const mark = slot_mark(function);
        const object = new_slot(function);
        const key = new_slot(function);
        const otherwise = new_label(function);
        const done = new_label(function);
        try lower_references.lower_with_lookup(gpa, function, argument, object, key);
        try lower_context.branch_if_equal(gpa, function, object, values.undefined_value, otherwise);
        try call(gpa, function, destination, "jsn_with_get", &.{ object, key });
        try call_infallible(gpa, function, destination, "jsn_typeof", &.{destination});
        try lower_context.jump(gpa, function, done);
        try place(gpa, function, otherwise);
        try lower_typeof_outside_with(gpa, function, argument, destination);
        try place(gpa, function, done);
        release_slots(function, mark);
        return;
    }
    try lower_typeof_outside_with(gpa, function, argument, destination);
}

//
// Appends code for `typeof argument` as if no `with` statement were around it.
//
pub fn lower_typeof_outside_with(
    gpa: Allocator,
    function: *FunctionLowering,
    argument: NodeIndex,
    destination: ir.Slot,
) Allocator.Error!void {
    const data = lower_context.node_of(function, argument).data;
    if (data == .identifier and function.module.analysis.node_map[argument] == no_index) {
        const name = lower_context.string_of(function, data.identifier);
        try lower_context.note_global(gpa, function.module, name);
        const mark = slot_mark(function);
        const key = new_slot(function);
        try lower_context.load_string(gpa, function, key, name);
        try call(gpa, function, destination, "jsn_typeof_global", &.{key});
        release_slots(function, mark);
        return;
    }
    if (data == .identifier) {
        try lower_identifier_outside_with(gpa, function, argument, destination);
    } else {
        try lower_expression(gpa, function, argument, destination);
    }
    try call_infallible(gpa, function, destination, "jsn_typeof", &.{destination});
}

//
// Returns the runtime function of a binary operator.
//
pub fn binary_operator_function(operator: syntax_tree.BinaryOperator) []const u8 {
    return switch (operator) {
        .@"==" => "jsn_equal",
        .@"!=" => "jsn_not_equal",
        .@"===" => "jsn_strict_equal",
        .@"!==" => "jsn_strict_not_equal",
        .@"<" => "jsn_less",
        .@"<=" => "jsn_less_equal",
        .@">" => "jsn_greater",
        .@">=" => "jsn_greater_equal",
        .@"<<" => "jsn_shift_left",
        .@">>" => "jsn_shift_right",
        .@">>>" => "jsn_shift_right_unsigned",
        .@"+" => "jsn_add",
        .@"-" => "jsn_subtract",
        .@"*" => "jsn_multiply",
        .@"/" => "jsn_divide",
        .@"%" => "jsn_remainder",
        .@"**" => "jsn_exponent",
        .@"|" => "jsn_bitwise_or",
        .@"^" => "jsn_bitwise_xor",
        .@"&" => "jsn_bitwise_and",
        .in => "jsn_in",
        .instanceof => "jsn_instanceof",
    };
}

//
// Returns whether a binary operator's result is always TRUE or FALSE, so a condition can branch
// on it without ToBoolean.
//
pub fn is_boolean_operator(operator: syntax_tree.BinaryOperator) bool {
    return switch (operator) {
        .@"==", .@"!=", .@"===", .@"!==", .@"<", .@"<=", .@">", .@">=", .in, .instanceof => true,
        else => false,
    };
}

//
// Appends code for a binary expression into `destination`: both operands in order, then the
// operator's runtime function. `#name in object` checks for the private name. A chain,
// `a + b + c`, whose left operand is itself a binary expression, keeps the chain's value so far
// in one slot and takes one turn of a loop for each operator, so its length takes no stack.
//
pub fn lower_binary(
    gpa: Allocator,
    function: *FunctionLowering,
    fields: syntax_tree.Binary,
    destination: ir.Slot,
) Allocator.Error!void {
    const mark = slot_mark(function);
    const left = new_slot(function);
    const right = new_slot(function);
    var chain: std.ArrayList(syntax_tree.Binary) = .empty;
    defer chain.deinit(gpa);
    var first = fields;
    while (true) {
        if (first.operator == .in and
            lower_context.node_of(function, first.left).data != .private_identifier)
        {
            try lower_context.note_in_key(gpa, function.module, first.left, first.right);
        }
        try chain.append(gpa, first);
        const inner = lower_context.node_of(function, first.left).data;
        if (inner != .binary_expression) {
            break;
        }
        first = inner.binary_expression;
    }
    const is_private_in = lower_context.node_of(function, first.left).data == .private_identifier;
    if (is_private_in) {
        const binding = function.module.analysis.node_map[first.left];
        assert(binding != no_index);
        try lower_context.read_binding(gpa, function, left, binding, no_index);
    } else {
        try lower_expression(gpa, function, first.left, left);
    }
    var index = chain.items.len;
    while (index > 0) {
        index -= 1;
        const operation = chain.items[index];
        const result = if (index == 0) destination else left;
        const operands = [_]ir.Slot{ left, right };
        try lower_expression(gpa, function, operation.right, right);
        if (is_private_in and index == chain.items.len - 1) {
            try call(gpa, function, result, "jsn_private_in", &operands);
        } else if (operation.operator == .@"===" or operation.operator == .@"!==") {
            const name = binary_operator_function(operation.operator);
            try call_infallible(gpa, function, result, name, &operands);
        } else {
            const name = binary_operator_function(operation.operator);
            try call(gpa, function, result, name, &operands);
        }
    }
    release_slots(function, mark);
}

//
// Appends code for `left && right`, `left || right` or `left ?? right` into `destination`,
// evaluating `right` only when the operator needs it. A chain, `a || b || c`, whose left operand
// is itself a logical expression, takes one turn of a loop for each operator.
//
pub fn lower_logical(
    gpa: Allocator,
    function: *FunctionLowering,
    fields: syntax_tree.Logical,
    destination: ir.Slot,
) Allocator.Error!void {
    var chain: std.ArrayList(syntax_tree.Logical) = .empty;
    defer chain.deinit(gpa);
    var first = fields;
    while (true) {
        try chain.append(gpa, first);
        const inner = lower_context.node_of(function, first.left).data;
        if (inner != .logical_expression) {
            break;
        }
        first = inner.logical_expression;
    }
    try lower_expression(gpa, function, first.left, destination);
    var index = chain.items.len;
    while (index > 0) {
        index -= 1;
        const operation = chain.items[index];
        const done = new_label(function);
        try branch_past_logical_right(gpa, function, operation.operator, destination, done);
        try lower_expression(gpa, function, operation.right, destination);
        try place(gpa, function, done);
    }
}

//
// Appends the branch to `done` that a logical operator takes when the value in `slot` decides
// the result: truthy for `||`, falsy for `&&`, neither null nor undefined for `??`.
//
pub fn branch_past_logical_right(
    gpa: Allocator,
    function: *FunctionLowering,
    operator: syntax_tree.LogicalOperator,
    slot: ir.Slot,
    done: ir.Label,
) Allocator.Error!void {
    switch (operator) {
        .@"??" => {
            const evaluate = new_label(function);
            try branch_if_equal(gpa, function, slot, values.undefined_value, evaluate);
            try branch_if_equal(gpa, function, slot, values.null_value, evaluate);
            try jump(gpa, function, done);
            try place(gpa, function, evaluate);
        },
        .@"&&", .@"||" => {
            const test_slot = new_slot(function);
            try call_infallible(gpa, function, test_slot, "jsn_to_boolean", &.{slot});
            if (operator == .@"&&") {
                try branch_if_equal(gpa, function, test_slot, values.false_value, done);
            } else {
                try branch_if_equal(gpa, function, test_slot, values.true_value, done);
            }
            release_slots(function, test_slot);
        },
    }
}

//
// Appends code that evaluates `node` as a condition and goes to `false_label` when it is falsy,
// falling through when it is truthy. Comparisons, `!`, `&&` and `||` branch directly. A chain of
// one of `&&` and `||` takes one turn of a loop for each operand.
//
pub fn lower_condition(
    gpa: Allocator,
    function: *FunctionLowering,
    node: NodeIndex,
    false_label: ir.Label,
) Allocator.Error!void {
    try stack_guard.check(lower_context.node_of(function, node).location);
    const data = lower_context.node_of(function, node).data;
    switch (data) {
        .boolean_literal => |is_true| {
            if (!is_true) {
                try jump(gpa, function, false_label);
            }
            return;
        },
        .unary_expression => |fields| {
            if (fields.operator == .@"!") {
                const true_label = new_label(function);
                try lower_condition(gpa, function, fields.argument, true_label);
                try jump(gpa, function, false_label);
                try place(gpa, function, true_label);
                return;
            }
        },
        .logical_expression => |fields| {
            if (fields.operator != .@"??") {
                // The operands of the chain after its first, last to first.
                var operands: std.ArrayList(NodeIndex) = .empty;
                defer operands.deinit(gpa);
                var first = node;
                while (true) {
                    const inner = lower_context.node_of(function, first).data;
                    if (inner != .logical_expression or
                        inner.logical_expression.operator != fields.operator)
                    {
                        break;
                    }
                    try operands.append(gpa, inner.logical_expression.right);
                    first = inner.logical_expression.left;
                }
                if (fields.operator == .@"&&") {
                    try lower_condition(gpa, function, first, false_label);
                    while (operands.pop()) |operand| {
                        try lower_condition(gpa, function, operand, false_label);
                    }
                    return;
                }
                var next_label = new_label(function);
                const true_label = new_label(function);
                var operand = first;
                while (operands.pop()) |next| {
                    try lower_condition(gpa, function, operand, next_label);
                    try jump(gpa, function, true_label);
                    try place(gpa, function, next_label);
                    if (operands.items.len > 0) {
                        next_label = new_label(function);
                    }
                    operand = next;
                }
                try lower_condition(gpa, function, operand, false_label);
                try place(gpa, function, true_label);
                return;
            }
        },
        .binary_expression => |fields| {
            if (is_boolean_operator(fields.operator)) {
                const slot = new_slot(function);
                try lower_binary(gpa, function, fields, slot);
                try branch_if_equal(gpa, function, slot, values.false_value, false_label);
                release_slots(function, slot);
                return;
            }
        },
        else => {},
    }
    const slot = new_slot(function);
    try lower_expression(gpa, function, node, slot);
    try call_infallible(gpa, function, slot, "jsn_to_boolean", &.{slot});
    try branch_if_equal(gpa, function, slot, values.false_value, false_label);
    release_slots(function, slot);
}

//
// Appends code for `yield` or `yield*` into `destination`: the value sent back by the next call
// of next(), or the delegate's return value.
//
pub fn lower_yield(
    gpa: Allocator,
    function: *FunctionLowering,
    fields: syntax_tree.Yield,
    destination: ir.Slot,
) Allocator.Error!void {
    if (fields.argument) |argument| {
        try lower_expression(gpa, function, argument, destination);
    } else {
        try constant(gpa, function, destination, values.undefined_value);
    }
    if (fields.is_delegate) {
        try call(gpa, function, destination, "jsn_yield_delegate", &.{destination});
        return;
    }
    try call(gpa, function, destination, "jsn_yield", &.{destination});
}

test {
    _ = @import("lower-expressions.test.zig");
}
