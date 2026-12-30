//
// Shared helpers for the native built-in Node.js modules that define globals, such as
// node:internal/globals/event-target and node:internal/encoding: making classes with
// WebIDL's enumerable methods and accessors, keeping each instance's state in a WeakMap only
// the module reaches, defining globals, and throwing node's errors from the constructors
// node:internal/errors exports. docs/node-modules.md explains how native modules work, and
// docs/builtin-internals.md how a built-in function works.
//

const std = @import("std");
const array = @import("../array.zig");
const collections = @import("collections.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const object = @import("../object.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const attribute = property_table.attribute;
const undefined_value = value_module.undefined_value;

//
// Makes the state object a native globals module shares between its constructors, methods
// and getters: a null-prototype object whose properties hold the module's WeakMaps and the
// values it took from its dependencies. Each function keeps it in its first slot, where
// JavaScript code cannot reach it.
//
pub fn make_state(rt: *Runtime) Value {
    const state = object.create_object(rt, value_module.null_value);
    assert(value_module.is_object(state));
    assert(object.get_prototype_of(rt, state) catch unreachable == value_module.null_value);
    return state;
}

//
// Stores `value` in the shared state under `name`, replacing any value held there, as a
// writable, enumerable, configurable property of the state object, which JavaScript code
// never sees.
//
pub fn state_set(rt: *Runtime, state: Value, name: []const u8, value: Value) void {
    assert(name.len > 0);
    assert(value_module.is_object(state));
    define_data(rt, state, name, value, attribute.default_data);
    assert(state_get(rt, state, name) catch unreachable == value);
}

//
// Returns the value the shared state holds under `name`.
//
pub fn state_get(rt: *Runtime, state: Value, name: []const u8) Thrown!Value {
    assert(name.len > 0);
    assert(value_module.is_object(state));
    return object.get_property(rt, state, define.key_of(rt, name));
}

//
// Returns the shared state a native function was made with, from its first slot.
//
pub fn state_of(call: *const define.NativeCall) Value {
    assert(value_module.is_object(call.callee));
    const state = define.slots_of(call.callee)[0];
    assert(value_module.is_object(state));
    return state;
}

//
// Makes a WeakMap for a module's instance state, as the JavaScript module made one at its
// top level.
//
pub fn make_weak_map(rt: *Runtime) Thrown!Value {
    const constructor = runtime_state.intrinsic(rt, .weak_map_constructor);
    assert(value_module.is_object(constructor));
    const made = try function.construct(rt, constructor, &.{}, constructor);
    assert(value_module.is_object(made));
    return made;
}

//
// The marks node keeps on an object with a private symbol, which jsn keeps in a WeakSet
// on the runtime: untransferable is markAsUntransferable's, uncloneable
// markAsUncloneable's.
//
pub const Mark = enum { untransferable, uncloneable };

//
// Returns the runtime's WeakSet of the objects marked with `mark`, making it the first
// time, from the intrinsic WeakSet so a program that replaced the global changes nothing.
//
pub fn marked_objects(rt: *Runtime, mark: Mark) Thrown!Value {
    const slot = switch (mark) {
        .untransferable => &rt.untransferable_objects,
        .uncloneable => &rt.uncloneable_objects,
    };
    if (slot.* == undefined_value) {
        const constructor = runtime_state.intrinsic(rt, .weak_set_constructor);
        assert(value_module.is_object(constructor));
        slot.* = try function.construct(rt, constructor, &.{}, constructor);
    }
    assert(value_module.is_object(slot.*));
    return slot.*;
}

//
// Calls the intrinsic WeakSet prototype method `name` on the set of `mark` with `item`.
//
pub fn call_marked(rt: *Runtime, mark: Mark, name: []const u8, item: Value) Thrown!Value {
    assert(name.len > 0);
    const set = try marked_objects(rt, mark);
    const prototype = runtime_state.intrinsic(rt, .weak_set_prototype);
    const method = try object.get_property(rt, prototype, define.key_of(rt, name));
    assert(value_module.is_object(method));
    return function.call(rt, method, set, &.{item});
}

//
// Returns whether `value` is an object marked with `mark`: a primitive never is.
//
pub fn is_marked(rt: *Runtime, mark: Mark, value: Value) Thrown!bool {
    if (!value_module.is_object(value)) {
        return false;
    }
    return conversions.to_boolean(try call_marked(rt, mark, "has", value));
}

//
// Makes a Map, as the JavaScript module made one for its tables and listener lists.
//
pub fn make_map(rt: *Runtime) Thrown!Value {
    const constructor = runtime_state.intrinsic(rt, .map_constructor);
    assert(value_module.is_object(constructor));
    const made = try function.construct(rt, constructor, &.{}, constructor);
    assert(value_module.is_object(made));
    return made;
}

//
// Calls the WeakMap prototype method `name` on `map` with `arguments` and returns what it
// returns, as the JavaScript module called the map it held. node's lib/ reaches its maps
// through primordials (SafeWeakMap and WeakMapPrototypeGet), which a program cannot change, so
// this calls the built-in method itself, never what WeakMap.prototype holds now.
//
pub fn call_weak_map(
    rt: *Runtime,
    map: Value,
    name: []const u8,
    arguments: []const Value,
) Thrown!Value {
    assert(name.len > 0);
    assert(value_module.is_object(map));
    const methods = [_]struct { name: []const u8, body: *const define.NativeBody }{
        .{ .name = "get", .body = collections.weak_map_get },
        .{ .name = "set", .body = collections.weak_map_set },
        .{ .name = "has", .body = collections.weak_map_has },
        .{ .name = "delete", .body = collections.weak_map_delete },
    };
    for (methods) |method| {
        if (std.mem.eql(u8, method.name, name)) {
            return call_primordial(rt, method.body, map, arguments);
        }
    }
    unreachable;
}

//
// Calls the Map prototype method `name` on `map` with `arguments` and returns what it
// returns, the built-in method itself, as node's primordials (SafeMap) call it.
//
pub fn call_map(
    rt: *Runtime,
    map: Value,
    name: []const u8,
    arguments: []const Value,
) Thrown!Value {
    assert(name.len > 0);
    assert(value_module.is_object(map));
    const methods = [_]struct { name: []const u8, body: *const define.NativeBody }{
        .{ .name = "get", .body = collections.map_get },
        .{ .name = "set", .body = collections.map_set },
        .{ .name = "has", .body = collections.map_has },
        .{ .name = "delete", .body = collections.map_delete },
        .{ .name = "clear", .body = collections.map_clear },
        .{ .name = "forEach", .body = collections.map_for_each },
        .{ .name = "entries", .body = collections.map_entries },
        .{ .name = "keys", .body = collections.map_keys },
        .{ .name = "values", .body = collections.map_values },
    };
    for (methods) |method| {
        if (std.mem.eql(u8, method.name, name)) {
            return call_primordial(rt, method.body, map, arguments);
        }
    }
    unreachable;
}

//
// Runs the built-in method `body` with `this` and `arguments`, as calling its function object
// would, without reading the function from a prototype a program can change.
//
pub fn call_primordial(
    rt: *Runtime,
    body: *const define.NativeBody,
    this: Value,
    arguments: []const Value,
) Thrown!Value {
    const call: define.NativeCall = .{
        .callee = value_module.undefined_value,
        .this = this,
        .arguments = arguments,
        .new_target = value_module.undefined_value,
    };
    return body(rt, &call);
}

//
// Returns property `name` of `target`, as reading it in JavaScript does.
//
pub fn property(rt: *Runtime, target: Value, name: []const u8) Thrown!Value {
    assert(name.len > 0);
    return conversions.get_value_property(rt, target, define.key_of(rt, name));
}

//
// Assigns `value` to property `name` of `target`, as an assignment in JavaScript does.
//
pub fn set_property(rt: *Runtime, target: Value, name: []const u8, value: Value) Thrown!void {
    assert(name.len > 0);
    assert(value_module.is_object(target));
    try object.set_property(rt, target, define.key_of(rt, name), value);
}

//
// Defines property `name` of `target` with `value` and `attributes`, replacing a property
// of that name when there is one, as Object.defineProperty does for a configurable one.
//
pub fn define_data(
    rt: *Runtime,
    target: Value,
    name: []const u8,
    value: Value,
    attributes: u64,
) void {
    assert(name.len > 0);
    assert(value_module.is_object(target));
    const descriptor = object.data_descriptor(value, attributes);
    object.define_property_or_throw(rt, target, define.key_of(rt, name), &descriptor) catch {
        runtime_state.fatal(rt, "Fatal: a native module could not define a property.");
    };
}

//
// Calls property `name` of `target` with `target` as `this` and `arguments`, as a method
// call in JavaScript does, and returns what it returns.
//
pub fn call_method(
    rt: *Runtime,
    target: Value,
    name: []const u8,
    arguments: []const Value,
) Thrown!Value {
    assert(name.len > 0);
    const method = try property(rt, target, name);
    return function.call(rt, method, target, arguments);
}

//
// Reads the global `name` as an identifier read does: the global object's property, or a
// ReferenceError when the global object has no such property, so a program that deletes or
// replaces a global changes what a native module reads, as it changed the JavaScript.
//
pub fn read_global(rt: *Runtime, name: []const u8) Thrown!Value {
    assert(name.len > 0);
    const global = runtime_state.intrinsic(rt, .global_object);
    assert(value_module.is_object(global));
    const key = define.key_of(rt, name);
    if (!try object.has_property(rt, global, key)) {
        return errors.throw_reference_error_name(rt, "", name, " is not defined");
    }
    return object.get_property(rt, global, key);
}

//
// Defines the global `name` with `value`, writable and configurable, enumerable when
// `enumerable` is set, as node gives its globals: a class is not enumerable, a function
// such as atob is.
//
pub fn define_global(rt: *Runtime, name: []const u8, value: Value, enumerable: bool) void {
    assert(name.len > 0);
    assert(value_module.is_object(value));
    const global = runtime_state.intrinsic(rt, .global_object);
    assert(value_module.is_object(global));
    var attributes = attribute.writable | attribute.configurable;
    if (enumerable) {
        attributes |= attribute.enumerable;
    }
    define.define_value(rt, global, name, value, attributes);
}

//
// Makes an error with one of node's error constructors, such as ERR_INVALID_ARG_TYPE from
// node:internal/errors, and returns it without throwing, for the places the JavaScript
// changed the error's message before throwing it.
//
pub fn make_node_error(rt: *Runtime, constructor: Value, arguments: []const Value) Thrown!Value {
    assert(value_module.is_object(constructor));
    const made = try function.construct(rt, constructor, arguments, constructor);
    assert(value_module.is_object(made));
    return made;
}

//
// Throws an error made with one of node's error constructors, as the JavaScript threw
// `new ERR_INVALID_ARG_TYPE(...)`.
//
pub fn throw_node_error(rt: *Runtime, constructor: Value, arguments: []const Value) Thrown {
    const made = try make_node_error(rt, constructor, arguments);
    assert(value_module.is_object(made));
    return runtime_state.throw_value(rt, made);
}

//
// Throws the ERR_INVALID_THIS error for `type_name`, as a getter or method of a class does
// on an object the class did not make. The constructor comes from the shared state, where
// the module put node:internal/errors' export.
//
pub fn throw_invalid_this(rt: *Runtime, state: Value, type_name: []const u8) Thrown {
    assert(type_name.len > 0);
    const constructor = try state_get(rt, state, "ERR_INVALID_THIS");
    const name = string.string_from_latin1(rt, type_name);
    return throw_node_error(rt, constructor, &.{name});
}

//
// Returns the state object `this` holds in the WeakMap the shared state keeps under
// `map_name`, or throws ERR_INVALID_THIS for `type_name` when the map holds no state for
// `this`, as the JavaScript module's state lookup did.
//
pub fn instance_state(
    rt: *Runtime,
    state: Value,
    map_name: []const u8,
    this: Value,
    type_name: []const u8,
) Thrown!Value {
    assert(map_name.len > 0);
    assert(type_name.len > 0);
    if (!value_module.is_object(this)) {
        return throw_invalid_this(rt, state, type_name);
    }
    const map = try state_get(rt, state, map_name);
    const held = try call_weak_map(rt, map, "get", &.{this});
    if (held == undefined_value) {
        return throw_invalid_this(rt, state, type_name);
    }
    assert(value_module.is_object(held));
    return held;
}

//
// Makes a class: a constructor with its prototype and the shared state in the constructor's
// first slot. The caller defines the prototype's Symbol.toStringTag with define_tag once
// its methods and accessors are on, in the order the JavaScript class defined them.
// `parent` is the constructor's own prototype, the class it extends or 0 for
// Function.prototype, and `prototype` is the
// prototype object the caller made with the right prototype of its own. The constructor's
// `prototype` property and the prototype's `constructor` are defined as a class defines
// them.
//
pub fn create_class(
    rt: *Runtime,
    comptime body: define.NativeBody,
    name: []const u8,
    length: u32,
    prototype: Value,
    parent: Value,
    state: Value,
) Value {
    assert(name.len > 0);
    assert(value_module.is_object(prototype));
    assert(value_module.is_object(state));
    const constructor = define.create_constructor(rt, body, name, length, prototype, parent);
    define.slots_of(constructor)[0] = state;
    assert(define.slots_of(constructor)[0] == state);
    return constructor;
}

//
// create_class for a class whose constructor's code the executable keeps only when the program
// or kept runtime code names the class by `name` (define.kept_code, docs/tree-shaking.md). An
// instance, and so the prototype's `constructor`, can come only from a call of the
// constructor, which needs the class itself, so the class's name is the one name it is reached
// by. Making the class names nothing: its name is a label. `place` is the caller's @src().
//
pub inline fn create_kept_class(
    rt: *Runtime,
    comptime body: define.NativeBody,
    comptime name: []const u8,
    length: u32,
    prototype: Value,
    parent: Value,
    state: Value,
    comptime place: std.builtin.SourceLocation,
) Value {
    comptime assert(name.len > 0);
    assert(value_module.is_object(prototype));
    assert(value_module.is_object(state));
    // As define.create_constructor makes a constructor, with the kept code.
    const constructor = function.create_native_function(
        rt,
        define.kept_code(name, body, place),
        define.key_of(rt, runtime_state.label(name)),
        length,
        .{ .constructor = true, .prototype = parent },
    );
    object.define_property_with_attributes(rt, constructor, runtime_state.name_value(rt, .prototype), prototype, 0);
    object.define_builtin_property(rt, prototype, runtime_state.name_value(rt, .constructor), constructor);
    define.slots_of(constructor)[0] = state;
    assert(define.slots_of(constructor)[0] == state);
    return constructor;
}

//
// create_class with the constructor's code given as `code`, for a class whose code is kept by
// names of its own, as the zlib binding's brotli and zstd classes are (define.kept_codes_of_names).
// `name` should be a label, since making the class must name nothing.
//
pub fn create_class_of_code(
    rt: *Runtime,
    code: define.CompiledFunction,
    name: []const u8,
    length: u32,
    prototype: Value,
    parent: Value,
    state: Value,
) Value {
    assert(name.len > 0);
    assert(value_module.is_object(prototype));
    assert(value_module.is_object(state));
    // As define.create_constructor makes a constructor, with the given code.
    const constructor = function.create_native_function(
        rt,
        code,
        define.key_of(rt, name),
        length,
        .{ .constructor = true, .prototype = parent },
    );
    object.define_property_with_attributes(rt, constructor, runtime_state.name_value(rt, .prototype), prototype, 0);
    object.define_builtin_property(rt, prototype, runtime_state.name_value(rt, .constructor), constructor);
    define.slots_of(constructor)[0] = state;
    assert(define.slots_of(constructor)[0] == state);
    return constructor;
}

//
// Throws the TypeError a class constructor throws when called without `new`, naming the
// class `name`, and returns normally when the call has a new.target.
//
pub fn require_new(rt: *Runtime, call: *const define.NativeCall, name: []const u8) Thrown!void {
    assert(name.len > 0);
    if (call.new_target != undefined_value) {
        assert(value_module.is_object(call.new_target));
        return;
    }
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, "Class constructor ");
    errors.append_text(rt, &message, name);
    errors.append_text(rt, &message, " cannot be invoked without 'new'");
    return errors.throw_built(rt, .type_error, &message);
}

//
// Returns the prototype a `new` call's object gets: new.target's `prototype` property when
// it is an object, and `fallback` when it is not, as OrdinaryCreateFromConstructor does
// with the intrinsic a class would fall back to.
//
pub fn prototype_from_new_target(
    rt: *Runtime,
    call: *const define.NativeCall,
    fallback: Value,
) Thrown!Value {
    assert(value_module.is_object(call.new_target));
    assert(value_module.is_object(fallback));
    const given = try property(rt, call.new_target, "prototype");
    if (value_module.is_object(given)) {
        return given;
    }
    return fallback;
}

//
// Defines a method named `name` on `prototype`, as define_method_on does, whose code the
// executable holds only when the program or a kept part of the runtime names it, as it holds a
// built-in method (define.member, docs/tree-shaking.md). The method is defined either way, so
// listing the object's keys and printing it are as in node; a method whose code was left out
// throws if called, which nothing does, since nothing names it. It returns nothing, since a
// function stored anywhere else could be called under another name: `place`, the call's
// @src(), tells its code apart from other methods of that name.
//
pub inline fn define_kept_method(
    rt: *Runtime,
    prototype: Value,
    comptime name: []const u8,
    comptime body: define.NativeBody,
    length: u32,
    state: Value,
    enumerable: bool,
    comptime place: std.builtin.SourceLocation,
) void {
    const Member = define.member(name, body, place);
    define_method_code_on(rt, prototype, &Member.text, define.member_code_or_left_out(Member), length, state, enumerable);
}

//
// define_method_on with the code `code`, for define_kept_method and the classes whose code is
// kept by names of their own (create_class_of_code).
//
pub fn define_method_code_on(
    rt: *Runtime,
    prototype: Value,
    name: []const u8,
    code: define.CompiledFunction,
    length: u32,
    state: Value,
    enumerable: bool,
) void {
    assert(name.len > 0);
    assert(value_module.is_object(prototype));
    assert(value_module.is_object(state));
    const key = define.key_of(rt, name);
    const made = function.create_native_function(rt, code, key, length, .{});
    define.slots_of(made)[0] = state;
    var attributes = attribute.writable | attribute.configurable;
    if (enumerable) {
        attributes |= attribute.enumerable;
    }
    object.define_property_with_attributes(rt, prototype, key, made, attributes);
}

//
// Defines a method named `name` on a class prototype, enumerable when `enumerable` is
// set, as WebIDL defines a class's methods enumerable and a plain class does not, holding
// the shared state in the function's first slot. Returns the function.
//
pub fn define_method_on(
    rt: *Runtime,
    prototype: Value,
    name: []const u8,
    comptime body: define.NativeBody,
    length: u32,
    state: Value,
    enumerable: bool,
) Value {
    assert(name.len > 0);
    assert(value_module.is_object(prototype));
    assert(value_module.is_object(state));
    const key = define.key_of(rt, name);
    const made = define.create_function(rt, body, key, length);
    define.slots_of(made)[0] = state;
    var attributes = attribute.writable | attribute.configurable;
    if (enumerable) {
        attributes |= attribute.enumerable;
    }
    object.define_property_with_attributes(rt, prototype, key, made, attributes);
    assert(define.slots_of(made)[0] == state);
    return made;
}

//
// Defines an accessor named `name` on a class prototype, enumerable when `enumerable` is
// set, as WebIDL defines a class's attributes enumerable and a plain class does not, with
// a getter and, when `setter` is given, a setter, each holding the shared state in its
// first slot.
//
pub fn define_accessor_on(
    rt: *Runtime,
    prototype: Value,
    name: []const u8,
    comptime getter: define.NativeBody,
    comptime setter: ?define.NativeBody,
    state: Value,
    enumerable: bool,
) void {
    assert(name.len > 0);
    assert(value_module.is_object(prototype));
    assert(value_module.is_object(state));
    const key = define.key_of(rt, name);
    const getter_function = define.create_function(
        rt,
        getter,
        define.accessor_name(rt, key, "get "),
        0,
    );
    define.slots_of(getter_function)[0] = state;
    var setter_function = undefined_value;
    if (setter) |body| {
        setter_function = define.create_function(
            rt,
            body,
            define.accessor_name(rt, key, "set "),
            1,
        );
        define.slots_of(setter_function)[0] = state;
    }
    var attributes = attribute.configurable;
    if (enumerable) {
        attributes |= attribute.enumerable;
    }
    object.define_accessor_with_attributes(
        rt,
        prototype,
        key,
        getter_function,
        setter_function,
        attributes,
    );
}

//
// Defines a static method named `name` on a class constructor, as a static method of a
// class is defined: not enumerable, holding the shared state in the function's first
// slot. Returns the function.
//
pub fn define_static_method(
    rt: *Runtime,
    constructor: Value,
    name: []const u8,
    comptime body: define.NativeBody,
    length: u32,
    state: Value,
) Value {
    assert(name.len > 0);
    assert(value_module.is_object(constructor));
    return define_method_on(rt, constructor, name, body, length, state, false);
}

//
// Defines Symbol.toStringTag on a class prototype with the class's name, not writable,
// not enumerable and configurable, as the JavaScript modules defined it.
//
pub fn define_tag(rt: *Runtime, prototype: Value, name: []const u8) void {
    assert(name.len > 0);
    assert(value_module.is_object(prototype));
    define.define_string_tag(rt, prototype, name);
}

//
// Returns whether `value` is an object, functions included, as `typeof value === "object"`
// with null left out, or `value instanceof Object` for the values the modules check.
//
pub fn is_object_value(value: Value) bool {
    return value_module.is_object(value);
}

//
// Returns whether `value` is a function, as `typeof value === "function"` does.
//
pub fn is_function_value(rt: *Runtime, value: Value) bool {
    _ = rt;
    return object.is_callable(value);
}

//
// Returns whether `value` has the type "object" and is not null, as
// `typeof value === "object" && value !== null` does: a function is not one, although it
// is an object inside the runtime.
//
pub fn has_object_type(value: Value) bool {
    if (!value_module.is_object(value)) {
        return false;
    }
    return !object.is_callable(value);
}

//
// Converts `value` to a string as a template substitution does, so a symbol throws and an
// object's toString runs, and returns the string.
//
pub fn to_string_value(rt: *Runtime, value: Value) Thrown!Value {
    const text = try conversions.to_string(rt, value);
    assert(value_module.is_string(text));
    return text;
}

//
// Returns the string of `text`, a Latin-1 string value of the module's own words.
//
pub fn text_value(rt: *Runtime, text: []const u8) Value {
    const made = string.string_from_latin1(rt, text);
    assert(value_module.is_string(made));
    return made;
}

//
// Makes an empty array, as the JavaScript module made one for a list it keeps.
//
pub fn make_array(rt: *Runtime) Value {
    const made = array.create_array(rt, 0);
    assert(value_module.is_object(made));
    assert(array.length_of(made) == 0);
    return made;
}

//
// Returns how many elements the array `list` holds, from its length property, so an array
// a program made and handed over counts as JavaScript counts it.
//
pub fn array_length(rt: *Runtime, list: Value) Thrown!u64 {
    assert(value_module.is_object(list));
    const length = try property(rt, list, "length");
    const count = try conversions.to_length(rt, length);
    assert(count >= 0);
    return @intFromFloat(count);
}

//
// Returns element `index` of `list`, as reading it in JavaScript does.
//
pub fn array_at(rt: *Runtime, list: Value, index: u64) Thrown!Value {
    assert(value_module.is_object(list));
    assert(index <= 0xffff_ffff);
    return object.get_property(rt, list, object.index_key(@intCast(index)));
}

//
// Assigns `value` to element `index` of `list`, as an assignment in JavaScript does.
//
pub fn array_set(rt: *Runtime, list: Value, index: u64, value: Value) Thrown!void {
    assert(value_module.is_object(list));
    assert(index <= 0xffff_ffff);
    try object.set_property(rt, list, object.index_key(@intCast(index)), value);
}

//
// Adds `value` at the end of the array `list`, as push does, and returns the new length.
//
pub fn array_push(rt: *Runtime, list: Value, value: Value) Thrown!u64 {
    assert(value_module.is_object(list));
    const length = try array_length(rt, list);
    try array_set(rt, list, length, value);
    assert(try array_length(rt, list) == length + 1);
    return length + 1;
}

//
// Removes element `index` of the array `list`, moving the elements after it down one, as
// splice(index, 1) does, and returns the element removed.
//
pub fn array_remove_at(rt: *Runtime, list: Value, index: u64) Thrown!Value {
    assert(value_module.is_object(list));
    const length = try array_length(rt, list);
    assert(index < length);
    const removed = try array_at(rt, list, index);
    var at = index;
    while (at + 1 < length) : (at += 1) {
        try array_set(rt, list, at, try array_at(rt, list, at + 1));
    }
    try set_property(rt, list, "length", value_module.from_number(@floatFromInt(length - 1)));
    assert(try array_length(rt, list) == length - 1);
    return removed;
}

//
// Returns a copy of the array `list`, as slice() makes, holding the same elements.
//
pub fn array_copy(rt: *Runtime, list: Value) Thrown!Value {
    assert(value_module.is_object(list));
    const length = try array_length(rt, list);
    const copy = make_array(rt);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        _ = try array_push(rt, copy, try array_at(rt, list, index));
    }
    assert(try array_length(rt, copy) == length);
    return copy;
}

//
// Makes a function with an async function's prototype, name and length and no prototype
// of its own, holding `state` in its first slot, for a function the JavaScript module
// declared async. Its body gives a promise for every outcome, as an async function's
// body does.
//
pub fn make_async_function(
    rt: *Runtime,
    comptime body: define.NativeBody,
    name: []const u8,
    length: u32,
    state: Value,
) Value {
    return make_async_function_of_code(rt, define.native_code(body), name, length, state);
}

//
// make_async_function with the code `code`, such as the code define.kept_codes_of_names gives a
// function the executable keeps only when something names it (docs/tree-shaking.md).
//
pub fn make_async_function_of_code(
    rt: *Runtime,
    code: define.CompiledFunction,
    name: []const u8,
    length: u32,
    state: Value,
) Value {
    assert(name.len > 0);
    assert(value_module.is_object(state));
    const prototype = runtime_state.intrinsic(rt, .async_function_prototype);
    const options: function.NativeOptions = .{
        .prototype = prototype,
    };
    const name_key = define.key_of(rt, name);
    const made = function.create_native_function(rt, code, name_key, length, options);
    define.slots_of(made)[0] = state;
    assert(object.is_callable(made));
    assert(!object.is_constructor(made));
    return made;
}

//
// Makes a plain function as a function declaration or expression makes one: constructible,
// with a writable prototype object whose constructor is the function, holding the shared
// state in its first slot. The JavaScript modules' own functions were these, so a native
// replacement keeps `new` working on them as it did.
//
pub fn make_plain_function(
    rt: *Runtime,
    comptime body: define.NativeBody,
    name: []const u8,
    length: u32,
    state: Value,
) Value {
    return make_plain_function_of_code(rt, define.native_code(body), name, length, state);
}

//
// make_plain_function with the code `code`, such as the code define.kept_code gives a function
// the executable keeps only when something names it (docs/tree-shaking.md).
//
pub fn make_plain_function_of_code(
    rt: *Runtime,
    code: define.CompiledFunction,
    name: []const u8,
    length: u32,
    state: Value,
) Value {
    assert(value_module.is_object(state));
    const made = function.create_native_function(
        rt,
        code,
        text_value(rt, name),
        length,
        .{ .constructor = true },
    );
    const prototype = object.create_plain_object(rt);
    object.define_property_with_attributes(
        rt,
        made,
        runtime_state.name_value(rt, .prototype),
        prototype,
        attribute.writable,
    );
    object.define_builtin_property(rt, prototype, runtime_state.name_value(rt, .constructor), made);
    define.slots_of(made)[0] = state;
    assert(define.slots_of(made)[0] == state);
    return made;
}

//
// make_plain_function for a function a module exports or stores on an object under `name`,
// whose code the executable keeps only when the program or kept runtime code names it under
// one of `names` (define.kept_code_of_names, docs/tree-shaking.md). The function's own name is
// a label, since making it names nothing; `place` is the caller's @src(), which tells it apart
// from other functions of the same name. A function reached under more than its own name lists
// each name in `names`.
//
pub inline fn make_kept_function(
    rt: *Runtime,
    comptime name: []const u8,
    comptime names: []const []const u8,
    comptime body: define.NativeBody,
    length: u32,
    state: Value,
    comptime place: std.builtin.SourceLocation,
) Value {
    return make_plain_function_of_code(
        rt,
        define.kept_code_of_names(names, body, place),
        runtime_state.label(name),
        length,
        state,
    );
}

//
// `names`, each as a label (runtime_state.label), for a table of export names or state keys
// that must name nothing, so the linker keeps a function of one of those names only when
// something else names it.
//
pub fn labels(comptime names: []const []const u8) [names.len][]const u8 {
    comptime var made: [names.len][]const u8 = undefined;
    inline for (names, 0..) |name, index| made[index] = comptime runtime_state.label(name);
    return made;
}

//
// Makes the object a `new` call of a plain function returns, reading new.target's
// prototype before the body runs as OrdinaryCreateFromConstructor does, or returns
// undefined for a plain call. A plain function's body calls this first and hands the
// result to finish_construct with its own result.
//
pub fn begin_construct(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    if (call.new_target == undefined_value) {
        return undefined_value;
    }
    assert(value_module.is_object(call.new_target));
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    const prototype = try prototype_from_new_target(rt, call, object_prototype);
    assert(value_module.is_object(prototype));
    return object.create_object(rt, prototype);
}

//
// Returns what a plain function call returns: the body's result for a plain call, and for
// a `new` call the object begin_construct made, unless the body returned an object.
//
pub fn finish_construct(made: Value, result: Value) Value {
    assert(result != value_module.empty_value);
    assert(result != value_module.exception_value);
    if (made == undefined_value) {
        return result;
    }
    assert(value_module.is_object(made));
    if (value_module.is_object(result)) {
        return result;
    }
    return made;
}

test {
    _ = @import("node-shared.test.zig");
}
