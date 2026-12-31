//
// Lowers functions of every kind: compiles each function, arrow function and method into an IR
// function of its own with its FunctionInfo record, and emits the closure creation where the
// function is defined. A compiled function's prologue reads the environment its closure was
// created with when it uses captured bindings from outside, creates its own environment, keeps
// `this`, `new.target`, the home object and the function itself where its arrow functions can read
// them, creates the arguments object, binds the parameters (defaults, patterns and rest in their
// own scope when they need one), creates its hoisted functions and, for a generator whose
// parameters are not simple, suspends until the first next(). `super(...)` is lowered here too.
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
const lower_statements = @import("lower-statements.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const NodeIndex = syntax_tree.NodeIndex;
const NodeList = syntax_tree.NodeList;
const FunctionLowering = lower_context.FunctionLowering;
const ModuleLowering = lower_context.ModuleLowering;
const FunctionKind = lower_context.FunctionKind;
const NameSource = lower_expressions.NameSource;
const no_index = scope_analysis.no_index;
const values = ir.values;
const call = lower_context.call;
const call_infallible = lower_context.call_infallible;
const constant = lower_context.constant;
const move = lower_context.move;
const place = lower_context.place;
const new_label = lower_context.new_label;
const new_slot = lower_context.new_slot;
const new_slots = lower_context.new_slots;
const slot_mark = lower_context.slot_mark;
const release_slots = lower_context.release_slots;
const branch_if_equal = lower_context.branch_if_equal;
const branch_if_not_equal = lower_context.branch_if_not_equal;

//
// The kinds of method an object literal or class defines.
//
pub const MethodKind = enum {
    method,
    getter,
    setter,
};

//
// What a method's closure needs besides its node: its name, the slot holding its home object and
// its kind.
//
pub const MethodOptions = struct {
    //
    // The method's name.
    //
    name: NameSource,

    //
    // The slot holding the object `super` looks up from in the method.
    //
    home_object: ir.Slot,

    //
    // Method, getter or setter.
    //
    kind: MethodKind,
};

//
// The body of a function to compile: the statements of a block, or the expression of an arrow
// function with an expression body.
//
pub const FunctionBody = union(enum) {
    //
    // The BlockStatement node.
    //
    block: NodeIndex,

    //
    // The expression whose value the arrow function returns.
    //
    expression: NodeIndex,
};

//
// The scopes a function's prologue opens, which close_prologue closes once the body is done.
//
pub const PrologueScopes = struct {
    //
    // The slot mark open_scope returned for the function's own scope.
    //
    function_mark: u32,

    //
    // The scope of a body whose parameters have expressions, or no_index.
    //
    body_scope: u32,

    //
    // The slot mark open_scope returned for the body scope.
    //
    body_mark: u32,
};

//
// Everything compile_function needs to know about a function.
//
pub const FunctionSpec = struct {
    //
    // The function's scope in the analysis.
    //
    scope: u32,

    //
    // Its kind.
    //
    kind: FunctionKind,

    //
    // Its name, for the FunctionInfo record.
    //
    name: []const u8,

    //
    // Its parameters.
    //
    params: NodeList,

    //
    // Its body.
    //
    body: FunctionBody,

    //
    // The byte offsets in the module's source of its source text, for
    // Function.prototype.toString, or 0 and 0 for none.
    //
    source_start: u32 = 0,
    source_end: u32 = 0,

    //
    // Whether it is non-strict code, from its node's is_non_strict.
    //
    is_non_strict: bool = false,
};

//
// Returns the kind of a function expression or declaration: normal, generator, async or async
// generator.
//
pub fn function_kind(fields: syntax_tree.Function) FunctionKind {
    if (fields.is_async and fields.is_generator) {
        return .async_generator;
    }
    if (fields.is_async) {
        return .async_function;
    }
    if (fields.is_generator) {
        return .generator;
    }
    return .normal;
}

//
// Returns the kind of a method of `fields` and `kind`.
//
pub fn method_function_kind(fields: syntax_tree.Function, kind: MethodKind) FunctionKind {
    switch (kind) {
        .getter => return .getter,
        .setter => return .setter,
        .method => {},
    }
    if (fields.is_async and fields.is_generator) {
        return .async_generator_method;
    }
    if (fields.is_async) {
        return .async_method;
    }
    if (fields.is_generator) {
        return .generator_method;
    }
    return .method;
}

//
// Returns ECMA-262's ExpectedArgumentCount of a parameter list: the parameters before the first
// with a default or the rest parameter.
//
pub fn expected_argument_count(tree: *const syntax_tree.Tree, params: NodeList) u32 {
    var count: u32 = 0;
    for (syntax_tree.node_list_items(tree, params)) |param| {
        const data = syntax_tree.node_at(tree, param).data;
        if (data == .assignment_pattern or data == .rest_element) {
            break;
        }
        count += 1;
    }
    return count;
}

//
// Returns the FunctionInfo flags of a function: whether it is strict mode code, whether its
// parameter list is simple, whether it has an arguments object.
//
pub fn function_info_flags(module: *const ModuleLowering, spec: FunctionSpec) u32 {
    var flags: u32 = 0;
    if (!spec.is_non_strict) {
        flags |= lower_context.function_flags.is_strict;
    }
    if (scope_analysis.is_simple_parameter_list(module.tree, spec.params)) {
        flags |= lower_context.function_flags.has_simple_parameters;
    }
    var binding = module.analysis.scopes.items[spec.scope].first_binding;
    while (binding != no_index) {
        const record = &module.analysis.bindings.items[binding];
        if (record.kind == .arguments_object) {
            flags |= lower_context.function_flags.uses_arguments;
        }
        binding = record.next_in_scope;
    }
    return flags;
}

//
// Compiles the function `spec` describes into a new IR function of the module and returns the
// blob of its FunctionInfo record.
//
pub fn compile_function(
    gpa: Allocator,
    module: *ModuleLowering,
    spec: FunctionSpec,
) Allocator.Error!ir.DataId {
    try stack_guard.check_here();
    assert(module.analysis.scopes.items[spec.scope].function == spec.scope);

    const id = try lower_context.reserve_function(gpa, module);
    var function: FunctionLowering = undefined;
    lower_context.init_function_lowering(&function, module, spec.scope, spec.kind);
    function.is_non_strict = spec.is_non_strict;
    defer lower_context.deinit_function_lowering(gpa, &function);
    var is_built = false;
    errdefer if (!is_built) lower_builder.deinit_builder(gpa, &function.builder);

    const scopes = try emit_prologue(gpa, &function, spec);
    switch (spec.body) {
        .block => |block| {
            const statements = lower_context.node_of(&function, block).data.block_statement;
            try lower_statements.lower_statement_list(gpa, &function, statements);
            const result = new_slot(&function);
            try constant(gpa, &function, result, values.undefined_value);
            try emit_function_return(gpa, &function, result);
        },
        .expression => |expression| {
            const result = new_slot(&function);
            try lower_expressions.lower_expression(gpa, &function, expression, result);
            try emit_function_return(gpa, &function, result);
        },
    }
    close_prologue(&function, spec.scope, scopes);
    try lower_context.finish_function(gpa, &function, id);
    is_built = true;
    const flags = function_info_flags(module, spec);
    const length = expected_argument_count(module.tree, spec.params);
    const data = try lower_context.function_info_blob(
        gpa,
        module,
        id,
        spec.kind,
        flags,
        length,
        spec.name,
    );
    try lower_context.set_function_source(gpa, module, data, spec.source_start, spec.source_end);
    return data;
}

//
// Appends the prologue of the function `spec` describes: the closure environment, the function's
// own scope with its hidden values, the arguments object and the parameters, then the body scope
// and the hoisted functions. Returns the scopes it opened. A generator runs its prologue at its
// first next(), as the runtime starts a generator's code there, unless binds_parameters_at_call
// says its call runs it.
//
pub fn emit_prologue(
    gpa: Allocator,
    function: *FunctionLowering,
    spec: FunctionSpec,
) Allocator.Error!PrologueScopes {
    const scope = lower_context.scope_at(function, spec.scope);
    if (scope.needs_closure_environment) {
        function.closure_environment = new_slot(function);
        try call_infallible(
            gpa,
            function,
            function.closure_environment,
            "jsn_function_environment",
            &.{ir.parameter_slots.callee},
        );
    }
    if (spec.kind == .derived_constructor) {
        try constant(gpa, function, ir.parameter_slots.this, values.empty_value);
        function.module.is_derived_constructor[spec.scope] = true;
    }
    // OrdinaryCallBindThis: a non-strict function called with undefined or null as `this` gets
    // the global object, and with a primitive gets it as an object. An arrow function has no
    // `this` of its own.
    if (spec.is_non_strict and spec.kind != .arrow and spec.kind != .async_arrow) {
        try call(gpa, function, ir.parameter_slots.this, "jsn_non_strict_this", &.{ir.parameter_slots.this});
    }
    var scopes: PrologueScopes = .{
        .function_mark = try lower_statements.open_scope(gpa, function, spec.scope),
        .body_scope = no_index,
        .body_mark = 0,
    };
    try initialize_function_values(gpa, function, spec.scope);
    try bind_parameters(gpa, function, spec.params);
    var var_scope = spec.scope;
    if (spec.body == .block) {
        const body_scope = function.module.analysis.node_map[spec.body.block];
        if (body_scope != no_index) {
            scopes.body_scope = body_scope;
            scopes.body_mark = try lower_statements.open_scope(gpa, function, body_scope);
            try copy_parameter_values(gpa, function, spec.scope, body_scope);
            var_scope = body_scope;
        }
    }
    try lower_statements.instantiate_functions(gpa, function, var_scope);
    if (binds_parameters_at_call(function.module, spec)) {
        try call_infallible(gpa, function, null, "jsn_generator_start", &.{});
    }
    return scopes;
}

//
// Returns whether the function `spec` describes is a generator or async generator whose
// parameter list is not simple. Its call runs the prologue, which binds the parameters, on the
// generator's coroutine up to the jsn_generator_start call at the prologue's end, so an error in
// a default or a pattern is thrown by the call, as EvaluateGeneratorBody orders it; the runtime
// decides the same from the FunctionInfo's simple-parameters flag. A simple parameter list binds
// nothing anyone could see, so such a generator runs its whole prologue at its first next().
//
pub fn binds_parameters_at_call(module: *const ModuleLowering, spec: FunctionSpec) bool {
    switch (spec.kind) {
        .generator, .async_generator, .generator_method, .async_generator_method => {},
        else => return false,
    }
    return !scope_analysis.is_simple_parameter_list(module.tree, spec.params);
}

//
// Closes the scopes emit_prologue opened for the function whose own scope is `scope`.
//
pub fn close_prologue(function: *FunctionLowering, scope: u32, scopes: PrologueScopes) void {
    if (scopes.body_scope != no_index) {
        lower_statements.close_scope(function, scopes.body_scope, scopes.body_mark);
    }
    lower_statements.close_scope(function, scope, scopes.function_mark);
}

//
// Appends the initialization of the hidden bindings function scope `scope` keeps for its arrow
// functions (`this`, `new.target`, the home object, the function itself) and of its arguments
// object.
//
pub fn initialize_function_values(
    gpa: Allocator,
    function: *FunctionLowering,
    scope: u32,
) Allocator.Error!void {
    var binding = lower_context.scope_at(function, scope).first_binding;
    while (binding != no_index) {
        const record = lower_context.binding_at(function, binding);
        const mark = slot_mark(function);
        switch (record.kind) {
            .this_value => try lower_context.initialize_binding(
                gpa,
                function,
                binding,
                ir.parameter_slots.this,
            ),
            .new_target => try lower_context.initialize_binding(
                gpa,
                function,
                binding,
                ir.parameter_slots.new_target,
            ),
            .active_function => try lower_context.initialize_binding(
                gpa,
                function,
                binding,
                ir.parameter_slots.callee,
            ),
            .home_object => {
                const home = new_slot(function);
                try call_infallible(
                    gpa,
                    function,
                    home,
                    "jsn_function_home_object",
                    &.{ir.parameter_slots.callee},
                );
                try lower_context.initialize_binding(gpa, function, binding, home);
            },
            .arguments_object => {
                const object = new_slot(function);
                const node = lower_context.scope_at(function, scope).node;
                if (scope_analysis.mapped_arguments_function(function.module.tree, node)) |fields| {
                    try emit_mapped_arguments(gpa, function, scope, fields.params, object);
                } else {
                    // Any other function's arguments object is unmapped, and its `callee`
                    // throws, in non-strict code too when the parameter list is not simple.
                    try call_infallible(gpa, function, object, "jsn_arguments_create", &.{
                        ir.parameter_slots.argument_count,
                        ir.parameter_slots.arguments,
                        ir.parameter_slots.callee,
                    });
                }
                try lower_context.initialize_binding(gpa, function, binding, object);
            },
            else => {},
        }
        release_slots(function, mark);
        binding = record.next_in_scope;
    }
}

//
// Appends the creation of the mapped arguments object of the function of scope `scope`, whose
// simple parameter list is `params`, into `destination`, with jsn_arguments_create_mapped. Its
// map, a data blob of little-endian u32s, holds the parameter count, then for each parameter the
// index of the parameter's binding in the function's environment, where
// capture_mapped_parameters put it. A parameter whose name a later parameter repeats maps
// nothing (0xFFFFFFFF), since CreateMappedArgumentsObject maps each name to the last parameter of
// that name.
//
pub fn emit_mapped_arguments(
    gpa: Allocator,
    function: *FunctionLowering,
    scope: u32,
    params: NodeList,
    destination: ir.Slot,
) Allocator.Error!void {
    const items = syntax_tree.node_list_items(function.module.tree, params);
    const mark = slot_mark(function);
    if (items.len == 0) {
        // With no parameter there is nothing to map, and no environment holds the parameters.
        const none = new_slot(function);
        try constant(gpa, function, none, 0);
        try call_infallible(gpa, function, destination, "jsn_arguments_create_mapped", &.{
            ir.parameter_slots.argument_count,
            ir.parameter_slots.arguments,
            ir.parameter_slots.callee,
            none,
            none,
        });
        release_slots(function, mark);
        return;
    }
    const bytes = try gpa.alloc(u8, 4 + 4 * items.len);
    defer gpa.free(bytes);
    @memset(bytes, 0xFF);
    std.mem.writeInt(u32, bytes[0..4], @intCast(items.len), .little);
    for (items, 0..) |param, index| {
        const binding = function.module.analysis.node_map[param];
        assert(binding != no_index);
        var is_repeated = false;
        for (items[index + 1 ..]) |later| {
            if (function.module.analysis.node_map[later] == binding) {
                is_repeated = true;
            }
        }
        if (is_repeated) {
            continue;
        }
        const record = lower_context.binding_at(function, binding);
        assert(record.is_captured);
        std.mem.writeInt(u32, bytes[4 + 4 * index ..][0..4], record.environment_index, .little);
    }
    const data = try lower_context.byte_blob(gpa, function.module, bytes);
    const map = new_slot(function);
    try lower_context.load_data_address(gpa, function, map, data);
    const environment = function.module.environment_slots[scope];
    assert(environment != no_index);
    try call_infallible(gpa, function, destination, "jsn_arguments_create_mapped", &.{
        ir.parameter_slots.argument_count,
        ir.parameter_slots.arguments,
        ir.parameter_slots.callee,
        environment,
        map,
    });
    release_slots(function, mark);
}

//
// Appends code that copies the arguments into `count` consecutive slots from `first`: argument i
// when the caller passed more than i, else undefined.
//
pub fn load_arguments(
    gpa: Allocator,
    function: *FunctionLowering,
    first: ir.Slot,
    count: u32,
) Allocator.Error!void {
    const done = new_label(function);
    var index: u32 = 0;
    while (index < count) : (index += 1) {
        try constant(gpa, function, first + index, values.undefined_value);
    }
    index = 0;
    while (index < count) : (index += 1) {
        try branch_if_equal(gpa, function, ir.parameter_slots.argument_count, index, done);
        try lower_builder.emit_load_field(
            gpa,
            &function.builder,
            first + index,
            ir.parameter_slots.arguments,
            8 * index,
        );
    }
    try place(gpa, function, done);
}

//
// Appends the binding of the parameters `params`: the arguments in order, a pattern or default
// for each where it has one, and the rest of the arguments in an array for a rest parameter.
//
pub fn bind_parameters(
    gpa: Allocator,
    function: *FunctionLowering,
    params: NodeList,
) Allocator.Error!void {
    const items = syntax_tree.node_list_items(function.module.tree, params);
    if (items.len == 0) {
        return;
    }
    const mark = slot_mark(function);
    const count: u32 = @intCast(items.len);
    const first = new_slots(function, count);
    try load_arguments(gpa, function, first, count);
    for (items, 0..) |param, index| {
        const slot = first + @as(u32, @intCast(index));
        const data = lower_context.node_of(function, param).data;
        switch (data) {
            .identifier => {
                const binding = function.module.analysis.node_map[param];
                assert(binding != no_index);
                try lower_context.initialize_binding(gpa, function, binding, slot);
            },
            .rest_element => |target| {
                const start = new_slot(function);
                try constant(gpa, function, start, index);
                try call_infallible(gpa, function, slot, "jsn_rest_array", &.{
                    ir.parameter_slots.argument_count,
                    ir.parameter_slots.arguments,
                    start,
                });
                try lower_patterns.bind_pattern(gpa, function, target, slot, .initialize);
            },
            else => try lower_patterns.bind_pattern(gpa, function, param, slot, .initialize),
        }
    }
    release_slots(function, mark);
}

//
// Appends the copy of each parameter's value into the var binding of the same name in the body
// scope `body_scope` of a function whose parameters have expressions, as ECMA-262 initializes
// such a var.
//
pub fn copy_parameter_values(
    gpa: Allocator,
    function: *FunctionLowering,
    parameter_scope: u32,
    body_scope: u32,
) Allocator.Error!void {
    var binding = lower_context.scope_at(function, body_scope).first_binding;
    while (binding != no_index) {
        const record = lower_context.binding_at(function, binding);
        if (record.kind == .var_binding and record.shadowed != no_index) {
            const parameter = lower_context.binding_at(function, record.shadowed);
            if (parameter.scope == parameter_scope and parameter.kind == .parameter) {
                const mark = slot_mark(function);
                const value = new_slot(function);
                try lower_context.read_binding(gpa, function, value, record.shadowed, no_index);
                try lower_context.initialize_binding(gpa, function, binding, value);
                release_slots(function, mark);
            }
        }
        binding = record.next_in_scope;
    }
}

//
// Appends the return of the value in `value` from the current function, through every finally
// block and iterator it leaves.
//
pub fn emit_function_return(
    gpa: Allocator,
    function: *FunctionLowering,
    value: ir.Slot,
) Allocator.Error!void {
    try lower_statements.emit_exit(gpa, function, .{
        .kind = .return_statement,
        .target = no_index,
    }, value);
}

//
// Appends the final return of `value` once no finally block or iterator is left: a derived
// constructor returns its `this` instead of undefined.
//
pub fn emit_final_return(
    gpa: Allocator,
    function: *FunctionLowering,
    value: ir.Slot,
) Allocator.Error!void {
    if (function.kind == .derived_constructor) {
        const done = new_label(function);
        try branch_if_not_equal(gpa, function, value, values.undefined_value, done);
        try lower_expressions.lower_this(gpa, function, value);
        try place(gpa, function, done);
    }
    try lower_builder.emit_return(gpa, &function.builder, value);
}

//
// Returns the name a function expression, arrow function or declaration gets: its own name, else
// the static name from where it stands, else the empty name.
//
pub fn static_function_name(
    function: *const FunctionLowering,
    own: ?NodeIndex,
    name: NameSource,
) []const u8 {
    if (own) |id| {
        return lower_expressions.identifier_name(function, id);
    }
    switch (name) {
        .static => |text| return text,
        else => return "",
    }
}

//
// The runtime function that makes a closure of a function of kind `kind`: one for plain
// functions and one each for async functions, generators and async generators, whose prototypes
// come from built-ins of their own, so a program holds those only when it makes such a function
// (docs/tree-shaking.md).
//
pub fn closure_function_of(kind: FunctionKind) []const u8 {
    return switch (kind) {
        .generator, .generator_method => "jsn_generator_function_create",
        .async_generator, .async_generator_method => "jsn_async_generator_function_create",
        .async_function, .async_arrow, .async_method, .async_module_body => "jsn_async_function_create",
        .normal, .arrow, .method, .getter, .setter, .base_constructor, .derived_constructor, .class_field_initializer, .module_body => "jsn_function_create",
    };
}

//
// Appends the creation of a closure of the function whose FunctionInfo is `info`, of kind
// `kind`, in the current environment, with home object `home_object` (a slot, or null for none),
// into `destination`, then names it from a computed key when `name` is one.
//
pub fn emit_closure(
    gpa: Allocator,
    function: *FunctionLowering,
    info: ir.DataId,
    home_object: ?ir.Slot,
    name: NameSource,
    destination: ir.Slot,
    kind: FunctionKind,
) Allocator.Error!void {
    const mark = slot_mark(function);
    const info_slot = new_slot(function);
    try lower_context.load_data_address(gpa, function, info_slot, info);
    const environment = try lower_context.current_environment(gpa, function, function.scope);
    var home: ir.Slot = undefined;
    if (home_object) |slot| {
        home = slot;
    } else {
        home = new_slot(function);
        try constant(gpa, function, home, values.undefined_value);
    }
    try call_infallible(
        gpa,
        function,
        destination,
        closure_function_of(kind),
        &.{ info_slot, environment, home },
    );
    switch (name) {
        .computed => |computed| {
            const prefix = new_slot(function);
            try constant(gpa, function, prefix, computed.prefix);
            try call_infallible(
                gpa,
                function,
                null,
                "jsn_function_set_name",
                &.{ destination, computed.key, prefix },
            );
        },
        else => {},
    }
    release_slots(function, mark);
}

//
// Appends the creation of the closure of a function expression or arrow function `node` into
// `destination`, named from `name` when it has no name of its own.
//
pub fn lower_function_value(
    gpa: Allocator,
    function: *FunctionLowering,
    node: NodeIndex,
    destination: ir.Slot,
    name: NameSource,
) Allocator.Error!void {
    const scope = function.module.analysis.node_map[node];
    assert(scope != no_index);
    const data = lower_context.node_of(function, node).data;
    var spec: FunctionSpec = undefined;
    var effective_name = name;
    switch (data) {
        .function_expression, .function_declaration => |fields| {
            if (fields.id != null) {
                effective_name = .none;
            }
            spec = .{
                .scope = scope,
                .kind = function_kind(fields),
                .name = static_function_name(function, fields.id, name),
                .params = fields.params,
                .body = .{ .block = fields.body },
                .source_start = fields.source_start,
                .source_end = fields.source_end,
                .is_non_strict = fields.is_non_strict,
            };
        },
        .arrow_function_expression => |fields| {
            var kind: FunctionKind = .arrow;
            if (fields.is_async) {
                kind = .async_arrow;
            }
            var body: FunctionBody = .{ .block = fields.body };
            if (fields.is_expression) {
                body = .{ .expression = fields.body };
            }
            spec = .{
                .scope = scope,
                .kind = kind,
                .name = static_function_name(function, null, name),
                .params = fields.params,
                .body = body,
                .source_start = fields.source_start,
                .source_end = fields.source_end,
                .is_non_strict = fields.is_non_strict,
            };
        },
        else => unreachable,
    }
    const info = try compile_function(gpa, function.module, spec);
    try emit_closure(gpa, function, info, null, effective_name, destination, spec.kind);
}

//
// Appends the creation of the closure of a method, getter or setter whose FunctionExpression is
// `node` into `destination`, with its home object and name from `options`.
//
pub fn lower_method_value(
    gpa: Allocator,
    function: *FunctionLowering,
    node: NodeIndex,
    destination: ir.Slot,
    options: MethodOptions,
) Allocator.Error!void {
    const scope = function.module.analysis.node_map[node];
    assert(scope != no_index);
    const fields = lower_context.node_of(function, node).data.function_expression;
    var name_buffer: std.ArrayList(u8) = .empty;
    defer name_buffer.deinit(gpa);
    var name: []const u8 = "";
    switch (options.name) {
        .static => |text| {
            switch (options.kind) {
                .getter => try name_buffer.appendSlice(gpa, "get "),
                .setter => try name_buffer.appendSlice(gpa, "set "),
                .method => {},
            }
            try name_buffer.appendSlice(gpa, text);
            name = name_buffer.items;
        },
        else => {},
    }
    const kind = method_function_kind(fields, options.kind);
    const info = try compile_function(gpa, function.module, .{
        .scope = scope,
        .kind = kind,
        .name = name,
        .params = fields.params,
        .body = .{ .block = fields.body },
        .source_start = fields.source_start,
        .source_end = fields.source_end,
        .is_non_strict = fields.is_non_strict,
    });
    try emit_closure(gpa, function, info, options.home_object, options.name, destination, kind);
}

//
// Appends `super(arguments)` into `destination`: calls the parent constructor through the active
// function with the current new.target, binds `this` to the new object (a ReferenceError when
// `this` was already bound), then runs the class's field initializers on it and gives it as the
// value. The fields come after the binding, as SuperCall orders them, so a second super() call
// throws without running the initializers again.
//
pub fn lower_super_call(
    gpa: Allocator,
    function: *FunctionLowering,
    arguments: NodeList,
    destination: ir.Slot,
) Allocator.Error!void {
    const mark = slot_mark(function);
    const active = new_slot(function);
    const new_target = new_slot(function);
    const result = new_slot(function);
    _ = try lower_expressions.lower_function_value(
        gpa,
        function,
        .active_function,
        ir.parameter_slots.callee,
        active,
    );
    _ = try lower_expressions.lower_function_value(
        gpa,
        function,
        .new_target,
        ir.parameter_slots.new_target,
        new_target,
    );
    if (lower_expressions.has_spread(function, arguments)) {
        const array = new_slot(function);
        try lower_expressions.lower_argument_array(gpa, function, arguments, array);
        try call(gpa, function, result, "jsn_super_call_spread", &.{ active, new_target, array });
    } else {
        const first = try lower_expressions.lower_argument_slots(gpa, function, arguments);
        const count = new_slot(function);
        const pointer = new_slot(function);
        try constant(gpa, function, count, arguments.count);
        try lower_expressions.load_arguments_pointer(
            gpa,
            function,
            pointer,
            first,
            arguments.count,
        );
        try call(gpa, function, result, "jsn_super_call", &.{ active, new_target, count, pointer });
    }
    const current = new_slot(function);
    const target = try lower_expressions.lower_function_value(
        gpa,
        function,
        .this_value,
        ir.parameter_slots.this,
        current,
    );
    const unbound = new_label(function);
    try branch_if_equal(gpa, function, current, values.empty_value, unbound);
    try lower_context.throw_with_message(
        gpa,
        function,
        "jsn_throw_reference_error",
        "Super constructor may only be called once",
    );
    try place(gpa, function, unbound);
    const binding = lower_expressions.find_function_value_binding(function, target, .this_value);
    if (binding == no_index) {
        try move(gpa, function, ir.parameter_slots.this, result);
    } else {
        try lower_context.initialize_binding(gpa, function, binding, result);
    }
    try call(gpa, function, null, "jsn_initialize_fields", &.{ active, result });
    try move(gpa, function, destination, result);
    release_slots(function, mark);
}

test {
    _ = @import("lower-functions.test.zig");
}
