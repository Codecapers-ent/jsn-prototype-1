//
// Makes function objects and calls them: closures of compiled functions (from their
// FunctionInfo, captured environment and home object), native built-in functions (Zig functions
// with the compiled-function signature), bound functions and class constructors. [[Call]] and
// [[Construct]] dispatch here: a compiled generator, async function or async generator is not
// run directly but starts a coroutine object (generator.zig, async-function.zig).
//

const std = @import("std");
const builtin = @import("builtin");
const async_function = @import("async-function.zig");
const conversions = @import("conversions.zig");
const errors = @import("errors.zig");
const stack_limit = @import("stack-limit.zig");
const function_info = @import("function-info.zig");
const generator = @import("generator.zig");
const module_records = @import("module-records.zig");
const intern = @import("intern.zig");
const object = @import("object.zig");
const object_layout = @import("object-layout.zig");
const property_table = @import("property-table.zig");
const proxy = @import("proxy.zig");
const runtime_state = @import("runtime-state.zig");
const string = @import("string.zig");
const symbol = @import("symbol.zig");
const value_array = @import("value-array.zig");
const value_module = @import("value.zig");

const assert = std.debug.assert;
const CompiledFunction = function_info.CompiledFunction;
const FunctionInfo = function_info.FunctionInfo;
const FunctionKind = function_info.FunctionKind;
const FunctionObject = object_layout.FunctionObject;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const attribute = property_table.attribute;
const object_flag = object_layout.object_flag;

//
// The most arguments a call passes, so a spread of a huge array throws a RangeError like V8
// does instead of exhausting memory.
//
pub const argument_count_max: u64 = 65535 * 16;

//
// Returns the function object of a function value.
//
pub fn function_of(value: Value) *FunctionObject {
    assert(object_layout.class_of(value) == .function);
    return object_layout.layout_of(FunctionObject, value);
}

//
// Returns the FunctionInfo of a compiled function, or null for a native one.
//
pub fn info_of(value: Value) ?*const FunctionInfo {
    const layout = function_of(value);
    if (layout.info == 0) {
        return null;
    }
    return @ptrFromInt(layout.info);
}

//
// Returns the prototype intrinsic a function of a kind gets.
//
pub fn prototype_intrinsic_of_kind(kind: FunctionKind) runtime_state.Intrinsic {
    if (function_info.is_generator_kind(kind)) {
        return .generator_function_prototype;
    }
    if (function_info.is_async_generator_kind(kind)) {
        return .async_generator_function_prototype;
    }
    if (function_info.is_async_kind(kind)) {
        return .async_function_prototype;
    }
    return .function_prototype;
}

//
// Allocates a function object with its code, flags and prototype, without properties.
//
pub fn allocate_function(rt: *Runtime, prototype: Value, code: u64, flags: u32) *FunctionObject {
    const made = object.allocate_object(rt, FunctionObject, .function, prototype);
    made.object.header.flags |= object_flag.callable | flags;
    made.code = code;
    made.home_object = value_module.undefined_value;
    made.field_initializer = value_module.undefined_value;
    made.slots = @splat(value_module.undefined_value);
    return made;
}

//
// Defines a function's `length` and `name`, in that order, non-writable, non-enumerable and
// configurable.
//
pub fn define_length_and_name(rt: *Runtime, function_value: Value, length: u32, name: Value) void {
    object.define_property_with_attributes(
        rt,
        function_value,
        runtime_state.name_value(rt, .length),
        value_module.from_number(@floatFromInt(length)),
        attribute.configurable,
    );
    object.define_property_with_attributes(rt, function_value, runtime_state.name_value(rt, .name), name, attribute.configurable);
}

//
// The kinds of function whose closures share a prototype: a plain function's is
// Function.prototype, and an async function's, a generator's and an async generator's are their
// own. Each has a runtime function of its own that makes its closures, so a program that makes
// none of a kind holds nothing of that kind's built-ins (docs/tree-shaking.md).
//
pub const ClosureGroup = enum { plain, async_function, generator, async_generator };

//
// The group of the function kind `kind`.
//
pub fn closure_group_of(kind: FunctionKind) ClosureGroup {
    if (function_info.is_generator_kind(kind)) return .generator;
    if (function_info.is_async_generator_kind(kind)) return .async_generator;
    if (function_info.is_async_kind(kind)) return .async_function;
    return .plain;
}

//
// Makes a closure of a compiled function of any kind, for the runtime's own callers that do not
// know the kind, which keeps the built-ins of every kind.
//
pub fn create_function(rt: *Runtime, info: *const FunctionInfo, environment: u64, home_object: Value) Value {
    return switch (closure_group_of(function_info.kind_of(info))) {
        inline else => |group| create_closure(rt, info, environment, home_object, group),
    };
}

//
// Makes a closure of a compiled function whose kind is in `group`: jsn_function_create and the
// other closure functions. A normal function gets a `prototype` object whose `constructor` is the
// function; a generator or async generator gets a `prototype` object that inherits from the
// generator prototype.
//
pub inline fn create_closure(
    rt: *Runtime,
    info: *const FunctionInfo,
    environment: u64,
    home_object: Value,
    comptime group: ClosureGroup,
) Value {
    const kind = function_info.kind_of(info);
    assert(closure_group_of(kind) == group);
    var flags: u32 = 0;
    if (function_info.is_constructor_kind(kind)) {
        flags |= object_flag.constructor;
    }
    const prototype = runtime_state.intrinsic(rt, switch (group) {
        .plain => .function_prototype,
        .async_function => .async_function_prototype,
        .generator => .generator_function_prototype,
        .async_generator => .async_generator_function_prototype,
    });
    // A generator, async function or async generator is called through its coroutine, which the
    // code that makes one keeps (coroutines).
    if (group != .plain) std.mem.doNotOptimizeAway(&kept_coroutines);
    const made = allocate_function(rt, prototype, info.code_address, flags);
    made.info = @intFromPtr(info);
    made.environment = environment;
    made.home_object = home_object;
    const function_value = object_layout.value_of_object(&made.object);
    const name = object.key_from_bytes(rt, function_info.name_of(info));
    define_length_and_name(rt, function_value, info.length, object.key_to_value(rt, name));
    if (kind == .normal) {
        const instance_prototype = object.create_plain_object(rt);
        object.define_builtin_property(rt, instance_prototype, runtime_state.name_value(rt, .constructor), function_value);
        object.define_property_with_attributes(rt, function_value, runtime_state.name_value(rt, .prototype), instance_prototype, attribute.writable);
    }
    if (group == .generator or group == .async_generator) {
        const parent = if (group == .generator)
            runtime_state.intrinsic(rt, .generator_prototype)
        else
            runtime_state.intrinsic(rt, .async_generator_prototype);
        const instance_prototype = object.create_object(rt, parent);
        object.define_property_with_attributes(rt, function_value, runtime_state.name_value(rt, .prototype), instance_prototype, attribute.writable);
    }
    return function_value;
}

//
// Makes the closure of a module body with top-level await, an async function the runtime calls
// itself and never hands to the program: a module's code has no `arguments` and its `this` is
// undefined, so nothing can see the function object or its [[Prototype]]. It takes
// Function.prototype rather than %AsyncFunction.prototype%, which keeps the iterator area.
// call_module_function reaches it through `coroutines`, which the code of a module with
// top-level await keeps, since every top-level await and `await using` calls jsn_module_await and
// every `for await` calls jsn_get_async_iterator (docs/tree-shaking.md).
//
pub fn create_async_module_closure(rt: *Runtime, info: *const FunctionInfo) Value {
    const kind = function_info.kind_of(info);
    assert(closure_group_of(kind) == .async_function);
    assert(!function_info.is_constructor_kind(kind));
    const made = allocate_function(rt, runtime_state.intrinsic(rt, .function_prototype), info.code_address, 0);
    made.info = @intFromPtr(info);
    made.environment = 0;
    made.home_object = value_module.undefined_value;
    const function_value = object_layout.value_of_object(&made.object);
    const name = object.key_from_bytes(rt, function_info.name_of(info));
    define_length_and_name(rt, function_value, info.length, object.key_to_value(rt, name));
    return function_value;
}

//
// What a call of a generator, an async function or an async generator runs: it makes the
// generator object, or starts the async function and gives its promise.
//
pub const Coroutines = struct {
    //
    // Makes a generator or async generator object for a call (generator.create_generator).
    //
    create_generator: *const @TypeOf(generator.create_generator),

    //
    // Starts an async function for a call (async_function.start_async_function).
    //
    start_async_function: *const @TypeOf(async_function.start_async_function),

    //
    // Resumes a coroutine waiting in an await, for the promise reaction job that settles it
    // (async_function.resume_after_await).
    //
    resume_after_await: *const @TypeOf(async_function.resume_after_await),

    //
    // Makes the closure of a module body with top-level await (create_async_module_closure).
    //
    create_async_module_closure: *const @TypeOf(create_async_module_closure),

    //
    // ExecuteAsyncModule, which evaluating a module with top-level await, or one that imports
    // such a module, runs (module_records.execute_async_module).
    //
    execute_async_module: *const @TypeOf(module_records.execute_async_module),
};

//
// The coroutine functions, which the code that makes or runs a generator, an async function or an
// async generator keeps: create_closure for those kinds, generator.create_generator,
// async_function.start_async_function, and jsn_await, jsn_module_await and
// jsn_get_async_iterator, which an async function's or an async module's code calls. A program
// that makes none holds no generator objects, async functions or the promises and iterators they
// make, though every call goes through call_function, every promise job through the reaction
// jobs and every module's evaluation through module_records (docs/tree-shaking.md).
//
pub const kept_coroutines: Coroutines = .{
    .create_generator = &generator.create_generator,
    .start_async_function = &async_function.start_async_function,
    .resume_after_await = &async_function.resume_after_await,
    .create_async_module_closure = &create_async_module_closure,
    .execute_async_module = &module_records.execute_async_module,
};

//
// The coroutine functions, for call_function, in a section whose references keep nothing in the
// runtime package, so the slot is null when the executable holds no code that makes such a
// function, and then none exists. A var, so the compiler cannot read the value it starts with in
// its place.
//
pub var coroutines: ?*const Coroutines linksection(coroutines_section) = &kept_coroutines;

//
// The section of `coroutines`.
//
const coroutines_section = if (builtin.os.tag == .freestanding) ".data.rel.ro.jsn_weak.coroutines" else switch (builtin.object_format) {
    .macho => "__DATA,__data",
    .coff => ".data",
    else => ".data",
};

//
// The coroutine functions, which exist whenever a generator, an async function or an async
// generator does.
//
pub fn coroutine_calls() *const Coroutines {
    // Read through a volatile pointer, so the optimizer cannot put the value the slot starts
    // with in its place.
    const slot: *const volatile ?*const Coroutines = &coroutines;
    return slot.*.?;
}

//
// Options of create_native_function.
//
pub const NativeOptions = struct {
    //
    // Whether `new` may call it.
    //
    constructor: bool = false,

    //
    // The function's [[Prototype]], or 0 for Function.prototype.
    //
    prototype: Value = 0,
};

//
// Makes a native built-in function: Zig code with the compiled-function signature, a name and a
// length.
//
pub fn create_native_function(rt: *Runtime, code: CompiledFunction, name: Value, length: u32, options: NativeOptions) Value {
    var flags: u32 = object_flag.native;
    if (options.constructor) {
        flags |= object_flag.constructor;
    }
    var prototype = options.prototype;
    if (prototype == 0) {
        prototype = runtime_state.intrinsic(rt, .function_prototype);
    }
    const made = allocate_function(rt, prototype, @intFromPtr(code), flags);
    const function_value = object_layout.value_of_object(&made.object);
    define_length_and_name(rt, function_value, length, name);
    return function_value;
}

//
// SetFunctionName for a computed key: sets the `name` the function was made with to the key's
// text, a symbol's as "[description]", with "get " or "set " before it for prefix 1 or 2.
//
pub fn set_function_name(rt: *Runtime, function_value: Value, key: Value, prefix: u64) Thrown!void {
    assert(prefix <= 2);
    var name = runtime_state.name_value(rt, .empty);
    if (value_module.is_symbol(key)) {
        const description = symbol.description_of(key);
        if (description != value_module.undefined_value) {
            name = try string.concat(rt, string.string_from_latin1(rt, "["), description);
            name = try string.concat(rt, name, string.string_from_latin1(rt, "]"));
        }
    } else {
        name = object.key_to_value(rt, key);
    }
    if (prefix == 1) {
        name = try string.concat(rt, string.string_from_latin1(rt, "get "), name);
    }
    if (prefix == 2) {
        name = try string.concat(rt, string.string_from_latin1(rt, "set "), name);
    }
    const table = object_layout.object_of(function_value).properties;
    const position = property_table.find_entry(rt, table, runtime_state.name_value(rt, .name)) orelse {
        object.define_property_with_attributes(rt, function_value, runtime_state.name_value(rt, .name), name, attribute.configurable);
        return;
    };
    property_table.entries_of(table)[position].value = name;
}

//
// [[Call]]: calls a value with `this` and arguments. Throws a TypeError when it is not callable.
//
pub fn call(rt: *Runtime, callee: Value, this: Value, arguments: []const Value) Thrown!Value {
    if (!object.is_callable(callee)) {
        return errors.throw_not_callable(rt, callee, "function");
    }
    switch (object_layout.class_of(callee)) {
        .function => {
            return call_function(rt, callee, this, arguments);
        },
        .bound_function => {
            return __call_bound(rt, callee, arguments);
        },
        .proxy => {
            return proxy.ops().call(rt, callee, this, arguments);
        },
        else => {
            return errors.throw_not_callable(rt, callee, "function");
        },
    }
}

//
// Calls a function object: native code directly, a class constructor never, a compiled
// generator or async function through its coroutine object, any other compiled code directly.
//
pub fn call_function(rt: *Runtime, callee: Value, this: Value, arguments: []const Value) Thrown!Value {
    const layout = function_of(callee);
    if (layout.object.header.flags & object_flag.class_constructor != 0) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, "Class constructor ");
        errors.append_string(rt, &message, try name_of(rt, callee));
        errors.append_text(rt, &message, " cannot be invoked without 'new'");
        return errors.throw_built(rt, .type_error, &message);
    }
    if (layout.info != 0) {
        const kind = function_info.kind_of(@ptrFromInt(layout.info));
        if (function_info.is_generator_kind(kind)) {
            return coroutine_calls().create_generator(rt, callee, this, arguments, false);
        }
        if (function_info.is_async_generator_kind(kind)) {
            return coroutine_calls().create_generator(rt, callee, this, arguments, true);
        }
        if (function_info.is_async_kind(kind)) {
            return coroutine_calls().start_async_function(rt, callee, this, arguments);
        }
    }
    return invoke_code(rt, callee, this, arguments, value_module.undefined_value);
}

//
// Runs a function object's machine code with the compiled-function signature.
//
pub fn invoke_code(rt: *Runtime, callee: Value, this: Value, arguments: []const Value, new_target: Value) Thrown!Value {
    try stack_limit.check_stack(rt);
    const layout = function_of(callee);
    const code: CompiledFunction = @ptrFromInt(layout.code);
    const empty: [1]Value = .{value_module.undefined_value};
    var argument_pointer: [*]const Value = &empty;
    if (arguments.len > 0) {
        argument_pointer = arguments.ptr;
    }
    const result = code(rt, callee, this, arguments.len, argument_pointer, new_target);
    return runtime_state.checked(result);
}

//
// Returns a function's `name` as a string, or the empty string when it has none.
//
pub fn name_of(rt: *Runtime, function_value: Value) Thrown!Value {
    const table = object_layout.object_of(function_value).properties;
    const position = property_table.find_entry(rt, table, runtime_state.name_value(rt, .name)) orelse {
        return runtime_state.name_value(rt, .empty);
    };
    const entry = property_table.entries_of(table)[position];
    if (entry.attributes & attribute.accessor != 0) {
        return runtime_state.name_value(rt, .empty);
    }
    if (!value_module.is_string(entry.value)) {
        return runtime_state.name_value(rt, .empty);
    }
    return entry.value;
}

//
// Calls a bound function: its target with the bound `this` and the bound arguments before the
// call's own.
//
pub fn __call_bound(rt: *Runtime, callee: Value, arguments: []const Value) Thrown!Value {
    const bound = object_layout.layout_of(object_layout.BoundFunctionObject, callee);
    const combined = try __bound_arguments(rt, bound, arguments);
    return call(rt, bound.target, bound.bound_this, combined);
}

//
// Returns the bound arguments followed by a call's arguments, in a value array kept alive by
// the stack while the call runs.
//
pub fn __bound_arguments(rt: *Runtime, bound: *const object_layout.BoundFunctionObject, arguments: []const Value) Thrown![]const Value {
    if (bound.bound_argument_count == 0) {
        return arguments;
    }
    const total = bound.bound_argument_count + arguments.len;
    if (total > argument_count_max) {
        return errors.throw_range_error(rt, "Maximum call stack size exceeded");
    }
    const cell = value_array.allocate_value_array(rt, total);
    const values = value_array.values_of(cell);
    @memcpy(values[0..bound.bound_argument_count], value_array.values_of(bound.bound_arguments)[0..bound.bound_argument_count]);
    @memcpy(values[bound.bound_argument_count..], arguments);
    return values;
}

//
// BoundFunctionCreate: a function that calls `target` with `bound_this` and `bound_arguments`
// first. Its prototype is the target's and it is a constructor when the target is.
//
pub fn create_bound_function(rt: *Runtime, target: Value, bound_this: Value, bound_arguments: []const Value) Thrown!Value {
    const prototype = try object.get_prototype_of(rt, target);
    const made = object.allocate_object(rt, object_layout.BoundFunctionObject, .bound_function, prototype);
    made.object.header.flags |= object_flag.callable;
    if (object.is_constructor(target)) {
        made.object.header.flags |= object_flag.constructor;
    }
    made.target = target;
    made.bound_this = bound_this;
    made.bound_argument_count = bound_arguments.len;
    if (bound_arguments.len > 0) {
        made.bound_arguments = value_array.value_array_from(rt, bound_arguments);
    }
    return object_layout.value_of_object(&made.object);
}

//
// [[Construct]]: `new callee(...arguments)` with a new.target. Throws a TypeError when the
// callee is not a constructor.
//
pub fn construct(rt: *Runtime, callee: Value, arguments: []const Value, new_target: Value) Thrown!Value {
    if (!object.is_constructor(callee)) {
        return errors.throw_not_callable(rt, callee, "constructor");
    }
    assert(object.is_constructor(new_target));
    switch (object_layout.class_of(callee)) {
        .function => {
            return construct_function(rt, callee, arguments, new_target);
        },
        .bound_function => {
            const bound = object_layout.layout_of(object_layout.BoundFunctionObject, callee);
            const combined = try __bound_arguments(rt, bound, arguments);
            var target_new_target = new_target;
            if (new_target == callee) {
                target_new_target = bound.target;
            }
            return construct(rt, bound.target, combined, target_new_target);
        },
        .proxy => {
            return proxy.ops().construct(rt, callee, arguments, new_target);
        },
        else => {
            return errors.throw_not_callable(rt, callee, "constructor");
        },
    }
}

//
// Constructs with a function object. A native constructor makes its own object from new.target.
// A derived class constructor gets `this` from super() and returns it. Any other constructor
// gets a new ordinary object from new.target's prototype, with the class's fields defined
// first, and returns it unless its code returns an object.
//
pub fn construct_function(rt: *Runtime, callee: Value, arguments: []const Value, new_target: Value) Thrown!Value {
    const layout = function_of(callee);
    if (layout.object.header.flags & object_flag.native != 0) {
        return invoke_code(rt, callee, value_module.undefined_value, arguments, new_target);
    }
    if (layout.object.header.flags & object_flag.derived != 0) {
        const result = try invoke_code(rt, callee, value_module.empty_value, arguments, new_target);
        if (value_module.is_object(result)) {
            return result;
        }
        if (result == value_module.empty_value) {
            return errors.throw_reference_error(rt, "Must call super constructor in derived class before accessing 'this' or returning from derived constructor");
        }
        return errors.throw_type_error(rt, "Derived constructors may only return object or undefined");
    }
    const prototype = try prototype_from_constructor(rt, new_target, .object_prototype);
    const this = object.create_object(rt, prototype);
    try initialize_fields(rt, callee, this);
    const result = try invoke_code(rt, callee, this, arguments, new_target);
    if (value_module.is_object(result)) {
        return result;
    }
    return this;
}

//
// GetPrototypeFromConstructor: new.target's `prototype` when it is an object, else the
// intrinsic default of the constructor's realm.
//
pub fn prototype_from_constructor(rt: *Runtime, constructor: Value, comptime default: runtime_state.Intrinsic) Thrown!Value {
    return prototype_from_constructor_in(rt, constructor, comptime runtime_state.area_of(default), default);
}

//
// GetPrototypeFromConstructor for a default picked at run time from the intrinsics of `area`.
//
pub fn prototype_from_constructor_in(
    rt: *Runtime,
    constructor: Value,
    comptime area: runtime_state.Area,
    default: runtime_state.Intrinsic,
) Thrown!Value {
    const prototype = try object.get_named(rt, constructor, .prototype);
    if (value_module.is_object(prototype)) {
        return prototype;
    }
    try check_function_realm(rt, constructor);
    return runtime_state.intrinsic_in(rt, area, default);
}

//
// GetFunctionRealm: jsn has one realm, so the only effect is its TypeError for a revoked proxy
// found by following proxies and bound functions to their targets.
//
pub fn check_function_realm(rt: *Runtime, constructor: Value) Thrown!void {
    var current = constructor;
    while (true) {
        if (object_layout.is_class(current, .proxy)) {
            const target = proxy.target_of(current);
            if (target == value_module.null_value) {
                return errors.throw_type_error(rt, "Cannot get the realm of a proxy that has been revoked");
            }
            current = target;
        } else if (object_layout.is_class(current, .bound_function)) {
            current = object_layout.layout_of(object_layout.BoundFunctionObject, current).target;
        } else {
            break;
        }
    }
    assert(!object_layout.is_class(current, .proxy));
}

//
// InitializeInstanceElements: runs a class constructor's field initializer on a new object.
//
pub fn initialize_fields(rt: *Runtime, constructor: Value, this: Value) Thrown!void {
    if (object_layout.class_of(constructor) != .function) {
        return;
    }
    const initializer = function_of(constructor).field_initializer;
    if (initializer == value_module.undefined_value) {
        return;
    }
    _ = try call(rt, initializer, this, &.{});
}

//
// Throws the TypeError of ClassDefinitionEvaluation for a superclass that is no constructor.
//
pub fn check_superclass(rt: *Runtime, parent: Value) Thrown!void {
    if (object.is_constructor(parent)) {
        return;
    }
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, "Class extends value ");
    errors.append_value(rt, &message, parent);
    errors.append_text(rt, &message, " is not a constructor or null");
    return errors.throw_built(rt, .type_error, &message);
}

//
// Throws the TypeError of ClassDefinitionEvaluation for a superclass whose `prototype` is
// `prototype`, neither an object nor null.
//
pub fn check_superclass_prototype(rt: *Runtime, prototype: Value) Thrown!void {
    if (value_module.is_object(prototype) or prototype == value_module.null_value) {
        return;
    }
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, "Class extends value does not have valid prototype property ");
    errors.append_value(rt, &message, prototype);
    return errors.throw_built(rt, .type_error, &message);
}

//
// ClassDefinitionEvaluation's constructor and prototype: makes the class's prototype object
// (inheriting from the parent's prototype) and its constructor function (inheriting from the
// parent), links them, and names the constructor after the class. `parent` is the empty marker
// when the class has no `extends`.
//
pub fn create_class(rt: *Runtime, class_info: *const FunctionInfo, parent: Value, constructor_info: ?*const FunctionInfo, environment: u64) Thrown!Value {
    var prototype_parent = runtime_state.intrinsic(rt, .object_prototype);
    var constructor_parent = runtime_state.intrinsic(rt, .function_prototype);
    const derived = parent != value_module.empty_value;
    if (derived) {
        if (parent == value_module.null_value) {
            prototype_parent = value_module.null_value;
        } else {
            try check_superclass(rt, parent);
            prototype_parent = try object.get_named(rt, parent, .prototype);
            try check_superclass_prototype(rt, prototype_parent);
            constructor_parent = parent;
        }
    }
    const prototype = object.create_object(rt, prototype_parent);
    var flags: u32 = object_flag.constructor | object_flag.class_constructor;
    if (derived) {
        flags |= object_flag.derived;
    }
    var code: u64 = 0;
    var length: u32 = 0;
    if (constructor_info) |info| {
        code = info.code_address;
        length = info.length;
    } else {
        flags |= object_flag.native;
        code = @intFromPtr(&default_class_constructor);
    }
    const made = allocate_function(rt, constructor_parent, code, flags);
    if (constructor_info) |info| {
        made.info = @intFromPtr(info);
    }
    made.environment = environment;
    made.home_object = prototype;
    const constructor = object_layout.value_of_object(&made.object);
    const name = object.key_from_bytes(rt, function_info.name_of(class_info));
    define_length_and_name(rt, constructor, length, object.key_to_value(rt, name));
    object.define_property_with_attributes(rt, constructor, runtime_state.name_value(rt, .prototype), prototype, 0);
    object.define_builtin_property(rt, prototype, runtime_state.name_value(rt, .constructor), constructor);
    return constructor;
}

//
// The constructor of a class without one: a base class makes its object from new.target and
// defines its fields; a derived class passes its arguments to the parent constructor, then
// defines its fields on the result.
//
pub fn default_class_constructor(rt: *Runtime, callee: Value, this: Value, argument_count: u64, arguments: [*]const Value, new_target: Value) callconv(.c) Value {
    _ = this;
    return runtime_state.result_of(__default_class_constructor(rt, callee, arguments[0..argument_count], new_target));
}

//
// The work of default_class_constructor.
//
pub fn __default_class_constructor(rt: *Runtime, callee: Value, arguments: []const Value, new_target: Value) Thrown!Value {
    assert(new_target != value_module.undefined_value);
    if (function_of(callee).object.header.flags & object_flag.derived != 0) {
        return super_call(rt, callee, new_target, arguments);
    }
    const prototype = try prototype_from_constructor(rt, new_target, .object_prototype);
    const this = object.create_object(rt, prototype);
    try initialize_fields(rt, callee, this);
    return this;
}

//
// super(...arguments) in a derived class constructor: constructs with the parent constructor
// and new.target, then defines the class's fields on the result, which becomes `this`.
//
pub fn super_call(rt: *Runtime, active_function: Value, new_target: Value, arguments: []const Value) Thrown!Value {
    const result = try super_construct(rt, active_function, new_target, arguments);
    try initialize_fields(rt, active_function, result);
    return result;
}

//
// The first steps of SuperCall: constructs with the parent of the active function and
// new.target, and gives the new object without defining the class's fields on it. Compiled
// `super(...)` binds `this` to the result first, so a second call throws its ReferenceError
// before any field initializer runs, and then defines the fields with jsn_initialize_fields.
//
pub fn super_construct(rt: *Runtime, active_function: Value, new_target: Value, arguments: []const Value) Thrown!Value {
    const parent = try object.get_prototype_of(rt, active_function);
    if (!object.is_constructor(parent)) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, "Super constructor ");
        errors.append_value(rt, &message, parent);
        errors.append_text(rt, &message, " of anonymous class is not a constructor");
        return errors.throw_built(rt, .type_error, &message);
    }
    return construct(rt, parent, arguments, new_target);
}

//
// Returns the string of a function name given as bytes, interned, for built-ins.
//
pub fn native_name(rt: *Runtime, bytes: []const u8) Value {
    return intern.intern_wtf8(rt, bytes);
}

//
// Returns the arguments of a native call as a slice.
//
pub fn arguments_slice(argument_count: u64, arguments: [*]const Value) []const Value {
    assert(argument_count <= argument_count_max);
    if (argument_count == 0) {
        return &.{};
    }
    return arguments[0..argument_count];
}

//
// Returns argument `index` of a native call, or undefined when the call passed fewer.
//
pub fn argument_at(arguments: []const Value, index: usize) Value {
    if (index < arguments.len) {
        return arguments[index];
    }
    return value_module.undefined_value;
}

//
// Calls a value's method by key with arguments: Invoke.
//
pub fn invoke(rt: *Runtime, target: Value, key: Value, arguments: []const Value) Thrown!Value {
    const method = try conversions.get_value_property(rt, target, key);
    return call(rt, method, target, arguments);
}

test {
    _ = @import("function.test.zig");
}
