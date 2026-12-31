//
// Lowers class declarations and expressions as ECMA-262's ClassDefinitionEvaluation does: the
// class scope with the inner name in its TDZ, a new private name for each `#name`, the heritage,
// the constructor function and prototype from jsn_class_create, then each element in source order
// (methods and accessors defined, private methods kept, computed field keys evaluated once), the
// inner name, the instance initializer that defines private methods and fields on each new
// object, and the static initializer that runs static fields and static blocks with `this` the
// constructor.
//

const std = @import("std");
const ir = @import("ir.zig");
const stack_guard = @import("stack-guard.zig");
const syntax_tree = @import("syntax-tree.zig");
const scope_analysis = @import("scope-analysis.zig");
const lower_builder = @import("lower-builder.zig");
const lower_context = @import("lower-context.zig");
const lower_expressions = @import("lower-expressions.zig");
const lower_functions = @import("lower-functions.zig");
const lower_statements = @import("lower-statements.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const NodeIndex = syntax_tree.NodeIndex;
const FunctionLowering = lower_context.FunctionLowering;
const ModuleLowering = lower_context.ModuleLowering;
const NameSource = lower_expressions.NameSource;
const no_index = scope_analysis.no_index;
const values = ir.values;
const call = lower_context.call;
const call_infallible = lower_context.call_infallible;
const constant = lower_context.constant;
const move = lower_context.move;
const new_slot = lower_context.new_slot;
const new_slots = lower_context.new_slots;
const slot_mark = lower_context.slot_mark;
const release_slots = lower_context.release_slots;

//
// What an initializer function of a class runs.
//
pub const InitializerBody = union(enum) {
    //
    // The instance initializer: the instance private methods, then the instance fields, of the
    // class node.
    //
    instance: NodeIndex,

    //
    // The static initializer: the static fields and static blocks of the class node.
    //
    static: NodeIndex,

    //
    // One static block: its statements.
    //
    static_block: syntax_tree.NodeList,
};

//
// The slots a class evaluation keeps while it defines the elements.
//
pub const ClassSlots = struct {
    //
    // The constructor.
    //
    constructor: ir.Slot,

    //
    // The prototype.
    //
    prototype: ir.Slot,

    //
    // A property key.
    //
    key: ir.Slot,

    //
    // A method or value.
    //
    value: ir.Slot,

    //
    // A method kind number.
    //
    kind: ir.Slot,
};

//
// Appends a class declaration: the class, then its outer binding initialized to it.
//
pub fn lower_class_declaration(
    gpa: Allocator,
    function: *FunctionLowering,
    node: NodeIndex,
) Allocator.Error!void {
    const class = lower_context.node_of(function, node).data.class_declaration;
    const id = class.id.?;
    const binding = function.module.analysis.node_map[id];
    assert(binding != no_index);
    const mark = slot_mark(function);
    const value = new_slot(function);
    try lower_class(gpa, function, node, value, .{
        .static = lower_expressions.identifier_name(function, id),
    });
    try lower_context.initialize_binding(gpa, function, binding, value);
    release_slots(function, mark);
}

//
// Appends the evaluation of the class `node` (a declaration or expression) into `destination`,
// named from `name` when it has no name of its own.
//
pub fn lower_class(
    gpa: Allocator,
    function: *FunctionLowering,
    node: NodeIndex,
    destination: ir.Slot,
    name: NameSource,
) Allocator.Error!void {
    try stack_guard.check(lower_context.node_of(function, node).location);
    const data = lower_context.node_of(function, node).data;
    var class: syntax_tree.Class = undefined;
    switch (data) {
        .class_declaration, .class_expression => |fields| class = fields,
        else => unreachable,
    }
    const scope = function.module.analysis.node_map[node];
    assert(scope != no_index);
    var effective_name = name;
    if (class.id != null) {
        effective_name = .{ .static = lower_expressions.identifier_name(function, class.id.?) };
    }
    const mark = slot_mark(function);
    const scope_mark = try lower_statements.open_scope(gpa, function, scope);
    try create_private_names(gpa, function, scope);
    const slots: ClassSlots = .{
        .constructor = new_slot(function),
        .prototype = new_slot(function),
        .key = new_slot(function),
        .value = new_slot(function),
        .kind = new_slot(function),
    };
    const parent = new_slot(function);
    if (class.super_class) |super_class| {
        try lower_expressions.lower_expression(gpa, function, super_class, parent);
    } else {
        try constant(gpa, function, parent, values.empty_value);
    }
    try create_constructor(gpa, function, class, effective_name, parent, slots.constructor);
    try lower_context.load_string(gpa, function, slots.key, "prototype");
    try call(
        gpa,
        function,
        slots.prototype,
        "jsn_get_property",
        &.{ slots.constructor, slots.key },
    );
    for (syntax_tree.node_list_items(function.module.tree, class.body)) |element| {
        try define_element(gpa, function, element, slots);
    }
    var binding = lower_context.scope_at(function, scope).first_binding;
    while (binding != no_index) {
        const record = lower_context.binding_at(function, binding);
        if (record.kind == .class_name) {
            try lower_context.initialize_binding(gpa, function, binding, slots.constructor);
        }
        binding = record.next_in_scope;
    }
    if (has_initializer(function, class, false)) {
        const info = try compile_initializer(
            gpa,
            function.module,
            scope + 1,
            .{ .instance = node },
        );
        try lower_functions.emit_closure(gpa, function, info, slots.prototype, .none, slots.value, .class_field_initializer);
        try call_infallible(gpa, function, null, "jsn_class_set_field_initializer", &.{
            slots.constructor,
            slots.value,
        });
    }
    if (has_initializer(function, class, true)) {
        const info = try compile_initializer(gpa, function.module, scope + 2, .{ .static = node });
        try lower_functions.emit_closure(
            gpa,
            function,
            info,
            slots.constructor,
            .none,
            slots.value,
            .class_field_initializer,
        );
        try emit_call_with_this(gpa, function, slots.value, slots.constructor);
    }
    try move(gpa, function, destination, slots.constructor);
    lower_statements.close_scope(function, scope, scope_mark);
    release_slots(function, mark);
}

//
// Appends the creation of a new private name for each private name binding of class scope
// `scope`, described as `#name`.
//
pub fn create_private_names(
    gpa: Allocator,
    function: *FunctionLowering,
    scope: u32,
) Allocator.Error!void {
    var description: std.ArrayList(u8) = .empty;
    defer description.deinit(gpa);
    var binding = lower_context.scope_at(function, scope).first_binding;
    while (binding != no_index) {
        const record = lower_context.binding_at(function, binding);
        if (record.kind == .private_name) {
            description.clearRetainingCapacity();
            try description.append(gpa, '#');
            try description.appendSlice(gpa, record.name);
            const mark = slot_mark(function);
            const value = new_slot(function);
            const first = try lower_context.load_bytes_arguments(gpa, function, description.items);
            try call_infallible(gpa, function, value, "jsn_private_name_create", &.{
                first,
                first + 1,
            });
            try lower_context.initialize_binding(gpa, function, binding, value);
            release_slots(function, mark);
        }
        binding = record.next_in_scope;
    }
}

//
// Returns the `constructor` method of `class`, or null.
//
pub fn find_constructor(function: *const FunctionLowering, class: syntax_tree.Class) ?NodeIndex {
    for (syntax_tree.node_list_items(function.module.tree, class.body)) |element| {
        const data = lower_context.node_of(function, element).data;
        if (data == .method_definition and data.method_definition.kind == .constructor) {
            return data.method_definition.value;
        }
    }
    return null;
}

//
// Appends jsn_class_create for `class` with the parent in `parent` into `destination`: the
// constructor compiled from the class's `constructor` method, or the default constructor, named
// from `name`.
//
pub fn create_constructor(
    gpa: Allocator,
    function: *FunctionLowering,
    class: syntax_tree.Class,
    name: NameSource,
    parent: ir.Slot,
    destination: ir.Slot,
) Allocator.Error!void {
    const module = function.module;
    var static_name: []const u8 = "";
    if (name == .static) {
        static_name = name.static;
    }
    var kind: lower_context.FunctionKind = .base_constructor;
    if (class.super_class != null) {
        kind = .derived_constructor;
    }
    const mark = slot_mark(function);
    const info = new_slot(function);
    const constructor_info = new_slot(function);
    if (find_constructor(function, class)) |method| {
        const fields = lower_context.node_of(function, method).data.function_expression;
        const scope = module.analysis.node_map[method];
        assert(scope != no_index);
        const data = try lower_functions.compile_function(gpa, module, .{
            .scope = scope,
            .kind = kind,
            .name = static_name,
            .params = fields.params,
            .body = .{ .block = fields.body },
            .source_start = class.source_start,
            .source_end = class.source_end,
        });
        try lower_context.load_data_address(gpa, function, info, data);
        try move(gpa, function, constructor_info, info);
    } else {
        const data = try class_name_info_blob(gpa, module, kind, static_name);
        try lower_context.set_function_source(
            gpa,
            module,
            data,
            class.source_start,
            class.source_end,
        );
        try lower_context.load_data_address(gpa, function, info, data);
        try constant(gpa, function, constructor_info, 0);
    }
    const environment = try lower_context.current_environment(gpa, function, function.scope);
    try call(gpa, function, destination, "jsn_class_create", &.{
        info,
        parent,
        constructor_info,
        environment,
    });
    if (name == .computed) {
        const prefix = new_slot(function);
        try constant(gpa, function, prefix, name.computed.prefix);
        try call_infallible(gpa, function, null, "jsn_function_set_name", &.{
            destination,
            name.computed.key,
            prefix,
        });
    }
    release_slots(function, mark);
}

//
// Adds a FunctionInfo record with no code, of `kind` and named `name`, for a class with the
// default constructor, whose name jsn_class_create reads from it, and returns its blob.
//
pub fn class_name_info_blob(
    gpa: Allocator,
    module: *ModuleLowering,
    kind: lower_context.FunctionKind,
    name: []const u8,
) Allocator.Error!ir.DataId {
    const offsets = lower_context.function_info_offsets;
    const size = std.mem.alignForward(usize, offsets.name + name.len, 8);
    const bytes = try gpa.alloc(u8, size);
    var is_owned = true;
    errdefer if (is_owned) gpa.free(bytes);
    @memset(bytes, 0);
    const flags = lower_context.function_flags.is_strict;
    std.mem.writeInt(u32, bytes[offsets.kind..][0..4], @intFromEnum(kind), .little);
    std.mem.writeInt(u32, bytes[offsets.flags..][0..4], flags, .little);
    std.mem.writeInt(u32, bytes[offsets.name_length..][0..4], @intCast(name.len), .little);
    @memcpy(bytes[offsets.name..][0..name.len], name);
    const data = try lower_context.add_data_blob(gpa, module, bytes, 8);
    is_owned = false;
    assert(module.data_blobs.items[data].bytes.len == size);
    return data;
}

//
// Appends what class element `element` does while the class is defined: a method or accessor
// defined on the prototype or constructor (a private one kept in its binding, or added to the
// constructor when static), a computed field key evaluated into its hidden binding.
//
pub fn define_element(
    gpa: Allocator,
    function: *FunctionLowering,
    element: NodeIndex,
    slots: ClassSlots,
) Allocator.Error!void {
    const data = lower_context.node_of(function, element).data;
    switch (data) {
        .method_definition => |method| {
            if (method.kind == .constructor) {
                return;
            }
            try define_method(gpa, function, element, method, slots);
        },
        .property_definition => |field| {
            if (!field.is_computed) {
                return;
            }
            const binding = function.module.analysis.node_map[element];
            assert(binding != no_index);
            try lower_expressions.lower_expression(gpa, function, field.key, slots.key);
            try call(gpa, function, slots.key, "jsn_to_property_key", &.{slots.key});
            try lower_context.initialize_binding(gpa, function, binding, slots.key);
        },
        .static_block => {},
        else => unreachable,
    }
}

//
// Appends the definition of the method, getter or setter `method` of element `element`.
//
pub fn define_method(
    gpa: Allocator,
    function: *FunctionLowering,
    element: NodeIndex,
    method: syntax_tree.MethodDefinition,
    slots: ClassSlots,
) Allocator.Error!void {
    var home = slots.prototype;
    if (method.is_static) {
        home = slots.constructor;
    }
    var method_kind: lower_functions.MethodKind = .method;
    var kind_number: u64 = 0;
    var prefix: u64 = 0;
    switch (method.kind) {
        .get => {
            method_kind = .getter;
            kind_number = 1;
            prefix = 1;
        },
        .set => {
            method_kind = .setter;
            kind_number = 2;
            prefix = 2;
        },
        .method => {},
        .constructor => unreachable,
    }
    const key_node = lower_context.node_of(function, method.key).data;
    if (key_node == .private_identifier) {
        const private_name = lower_context.string_of(function, key_node.private_identifier);
        var description: std.ArrayList(u8) = .empty;
        defer description.deinit(gpa);
        try description.append(gpa, '#');
        try description.appendSlice(gpa, private_name);
        try lower_functions.lower_method_value(gpa, function, method.value, slots.value, .{
            .name = .{ .static = description.items },
            .home_object = home,
            .kind = method_kind,
        });
        if (!method.is_static) {
            const hidden = function.module.analysis.node_map[element];
            assert(hidden != no_index);
            try lower_context.initialize_binding(gpa, function, hidden, slots.value);
            return;
        }
        const name_binding = function.module.analysis.node_map[method.key];
        assert(name_binding != no_index);
        try lower_context.read_binding(gpa, function, slots.key, name_binding, no_index);
        try constant(gpa, function, slots.kind, kind_number);
        try call(gpa, function, null, "jsn_private_define_method", &.{
            slots.constructor,
            slots.key,
            slots.value,
            slots.kind,
        });
        return;
    }
    var name = try lower_expressions.lower_property_key(
        gpa,
        function,
        method.key,
        method.is_computed,
        slots.key,
    );
    if (name == .computed) {
        name.computed.prefix = prefix;
    }
    try lower_functions.lower_method_value(gpa, function, method.value, slots.value, .{
        .name = name,
        .home_object = home,
        .kind = method_kind,
    });
    try constant(gpa, function, slots.kind, kind_number);
    try call(gpa, function, null, "jsn_define_method", &.{
        home,
        slots.key,
        slots.value,
        slots.kind,
    });
}

//
// Returns whether `class` needs its instance initializer (instance fields or instance private
// methods), or with `is_static` its static initializer (static fields or static blocks).
//
pub fn has_initializer(
    function: *const FunctionLowering,
    class: syntax_tree.Class,
    is_static: bool,
) bool {
    for (syntax_tree.node_list_items(function.module.tree, class.body)) |element| {
        const data = lower_context.node_of(function, element).data;
        switch (data) {
            .property_definition => |field| {
                if (field.is_static == is_static) {
                    return true;
                }
            },
            .method_definition => |method| {
                if (!is_static and !method.is_static and
                    lower_context.node_of(function, method.key).data == .private_identifier)
                {
                    return true;
                }
            },
            .static_block => {
                if (is_static) {
                    return true;
                }
            },
            else => unreachable,
        }
    }
    return false;
}

//
// Appends a call of the function in `callee` with `this` and no arguments.
//
pub fn emit_call_with_this(
    gpa: Allocator,
    function: *FunctionLowering,
    callee: ir.Slot,
    this: ir.Slot,
) Allocator.Error!void {
    const mark = slot_mark(function);
    const count = new_slot(function);
    const pointer = new_slot(function);
    try constant(gpa, function, count, 0);
    try constant(gpa, function, pointer, 0);
    try call(gpa, function, null, "jsn_call", &.{ callee, this, count, pointer });
    release_slots(function, mark);
}

//
// Compiles an initializer function of a class, a class field initializer whose own scope is
// `scope`, running `body`, and returns the blob of its FunctionInfo record.
//
pub fn compile_initializer(
    gpa: Allocator,
    module: *ModuleLowering,
    scope: u32,
    body: InitializerBody,
) Allocator.Error!ir.DataId {
    assert(module.analysis.scopes.items[scope].function == scope);

    const id = try lower_context.reserve_function(gpa, module);
    var function: FunctionLowering = undefined;
    lower_context.init_function_lowering(&function, module, scope, .class_field_initializer);
    defer lower_context.deinit_function_lowering(gpa, &function);
    var is_built = false;
    errdefer if (!is_built) lower_builder.deinit_builder(gpa, &function.builder);
    const node = module.analysis.scopes.items[scope].node;
    const scopes = try lower_functions.emit_prologue(gpa, &function, .{
        .scope = scope,
        .kind = .class_field_initializer,
        .name = "",
        .params = .{
            .start = 0,
            .count = 0,
        },
        .body = .{ .expression = node },
    });
    switch (body) {
        .instance => |class_node| try emit_instance_elements(gpa, &function, class_node),
        .static => |class_node| try emit_static_elements(gpa, &function, class_node),
        .static_block => |statements| {
            try lower_statements.lower_statement_list(gpa, &function, statements);
        },
    }
    const result = new_slot(&function);
    try constant(gpa, &function, result, values.undefined_value);
    try lower_functions.emit_function_return(gpa, &function, result);
    lower_functions.close_prologue(&function, scope, scopes);
    try lower_context.finish_function(gpa, &function, id);
    is_built = true;
    return lower_context.function_info_blob(gpa, module, id, .class_field_initializer, lower_context.function_flags.is_strict, 0, "");
}

//
// Appends the body of the instance initializer of class `class_node`: each instance private
// method added to `this`, then each instance field defined on `this` in source order.
//
pub fn emit_instance_elements(
    gpa: Allocator,
    function: *FunctionLowering,
    class_node: NodeIndex,
) Allocator.Error!void {
    const class = __class_of(function, class_node);
    const elements = syntax_tree.node_list_items(function.module.tree, class.body);
    const mark = slot_mark(function);
    const first = new_slots(function, 3);
    for (elements) |element| {
        const data = lower_context.node_of(function, element).data;
        if (data != .method_definition or data.method_definition.is_static) {
            continue;
        }
        const method = data.method_definition;
        const hidden = function.module.analysis.node_map[element];
        if (hidden == no_index) {
            continue;
        }
        var kind_number: u64 = 0;
        if (method.kind == .get) {
            kind_number = 1;
        } else if (method.kind == .set) {
            kind_number = 2;
        }
        const name_binding = function.module.analysis.node_map[method.key];
        try lower_context.read_binding(gpa, function, first, name_binding, no_index);
        try lower_context.read_binding(gpa, function, first + 1, hidden, no_index);
        try constant(gpa, function, first + 2, kind_number);
        try call(gpa, function, null, "jsn_private_define_method", &.{
            ir.parameter_slots.this,
            first,
            first + 1,
            first + 2,
        });
    }
    for (elements) |element| {
        const data = lower_context.node_of(function, element).data;
        if (data == .property_definition and !data.property_definition.is_static) {
            try emit_field(gpa, function, element, data.property_definition);
        }
    }
    release_slots(function, mark);
}

//
// Appends the body of the static initializer of class `class_node`: each static field defined on
// `this` (the constructor) and each static block called with it, in source order.
//
pub fn emit_static_elements(
    gpa: Allocator,
    function: *FunctionLowering,
    class_node: NodeIndex,
) Allocator.Error!void {
    const class = __class_of(function, class_node);
    const mark = slot_mark(function);
    const block = new_slot(function);
    for (syntax_tree.node_list_items(function.module.tree, class.body)) |element| {
        const data = lower_context.node_of(function, element).data;
        switch (data) {
            .property_definition => |field| {
                if (field.is_static) {
                    try emit_field(gpa, function, element, field);
                }
            },
            .static_block => |statements| {
                const scope = function.module.analysis.node_map[element];
                assert(scope != no_index);
                const info = try compile_initializer(gpa, function.module, scope, .{
                    .static_block = statements,
                });
                const this = ir.parameter_slots.this;
                try lower_functions.emit_closure(gpa, function, info, this, .none, block, .class_field_initializer);
                try emit_call_with_this(gpa, function, block, ir.parameter_slots.this);
            },
            .method_definition => {},
            else => unreachable,
        }
    }
    release_slots(function, mark);
}

//
// Returns the Class fields of class node `class_node`.
//
pub fn __class_of(function: *const FunctionLowering, class_node: NodeIndex) syntax_tree.Class {
    const data = lower_context.node_of(function, class_node).data;
    switch (data) {
        .class_declaration, .class_expression => |fields| return fields,
        else => unreachable,
    }
}

//
// Appends the definition of field `field` (element `element`) on `this`: its key (a computed
// key from its hidden binding, a private name from its binding), then its initializer's value
// (named after the key) or undefined.
//
pub fn emit_field(
    gpa: Allocator,
    function: *FunctionLowering,
    element: NodeIndex,
    field: syntax_tree.PropertyDefinition,
) Allocator.Error!void {
    const mark = slot_mark(function);
    const key = new_slot(function);
    const value = new_slot(function);
    var description: std.ArrayList(u8) = .empty;
    defer description.deinit(gpa);
    var name: NameSource = undefined;
    const key_data = lower_context.node_of(function, field.key).data;
    var is_private = false;
    if (field.is_computed) {
        const hidden = function.module.analysis.node_map[element];
        try lower_context.read_binding(gpa, function, key, hidden, no_index);
        name = .{
            .computed = .{
                .key = key,
                .prefix = 0,
            },
        };
    } else if (key_data == .private_identifier) {
        is_private = true;
        const name_binding = function.module.analysis.node_map[field.key];
        try lower_context.read_binding(gpa, function, key, name_binding, no_index);
        try description.append(gpa, '#');
        try description.appendSlice(
            gpa,
            lower_context.string_of(function, key_data.private_identifier),
        );
        name = .{ .static = description.items };
    } else {
        name = try lower_expressions.lower_property_key(gpa, function, field.key, false, key);
    }
    if (field.value) |initializer| {
        try lower_expressions.lower_named_expression(gpa, function, initializer, value, name);
    } else {
        try constant(gpa, function, value, values.undefined_value);
    }
    if (is_private) {
        try call(
            gpa,
            function,
            null,
            "jsn_private_define",
            &.{ ir.parameter_slots.this, key, value },
        );
    } else {
        try call(gpa, function, null, "jsn_define_data_property", &.{
            ir.parameter_slots.this,
            key,
            value,
        });
    }
    release_slots(function, mark);
}

test {
    _ = @import("lower-classes.test.zig");
}
