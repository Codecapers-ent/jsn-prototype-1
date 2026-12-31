//
// Implements node:internal/typescript-decorators in Zig: the helpers a TypeScript class
// with decorators calls when it runs, as TypeScript's own output calls tslib's
// __esDecorate and __runInitializers. It decorates the class the way TC39's decorators
// proposal and TypeScript do: a method, getter or setter decorator can replace the
// function, a field decorator can return an initializer, an accessor decorator can
// replace the getter and the setter and add an initializer, and a class decorator can
// replace the class. Only a module the TypeScript parser wrote the import of can import
// it. The globals Object and Symbol are read at call time, and the methods the
// JavaScript module called on the values it was given (map, forEach, push, unshift,
// startsWith and call) are read from those values at call time too, so a program that
// replaces one changes this module as it changed the JavaScript. node-modules.zig
// evaluates the module by calling evaluate_typescript_decorators here.
// docs/typescript-decorators.md explains how it works, and docs/node-modules.md how
// native modules work.
//

const std = @import("std");
const array = @import("../array.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const iteration = @import("../iteration.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const operators = @import("../operators.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const attribute = property_table.attribute;
const empty_value = value_module.empty_value;
const null_value = value_module.null_value;
const undefined_value = value_module.undefined_value;

//
// The nine functions the module exports, in the order the JavaScript module exported
// them, which evaluate_typescript_decorators fills the export cells from and the tests
// call without a module around them.
//
pub const DecoratorFunctions = struct {
    //
    // Starts the decoration of one class from its evaluated decorators.
    //
    prepare: Value,

    //
    // superclass(state, superclass, elementDecorators).
    //
    superclass: Value,

    //
    // checkSuperclass(superclass).
    //
    check_superclass: Value,

    //
    // Decorates a class and each of its decorated elements.
    //
    decorate: Value,

    //
    // Gives a decorated field or accessor its value through its initializers.
    //
    initialize: Value,

    //
    // Runs the instance methods' extra initializers on a new instance.
    //
    start_instance: Value,

    //
    // Runs the last decorated instance field's extra initializers on an instance.
    //
    end_instance: Value,

    //
    // Runs the last decorated static field's and the class's extra initializers.
    //
    finish_class: Value,

    //
    // Returns the function a decorated private method has after decorating.
    //
    private_method: Value,

    //
    // Calls the getter a decorated private getter or accessor has after decorating.
    //
    private_get: Value,

    //
    // Calls the setter a decorated private setter or accessor has after decorating.
    //
    private_set: Value,
};

//
// Fills node:internal/typescript-decorators' exports: prepare, superclass, checkSuperclass,
// decorate, initialize,
// startInstance, endInstance, finishClass, privateMethod, privateGet and privateSet,
// the functions the TypeScript parser's generated code calls. The module has no
// dependencies, as the JavaScript module imported no module.
//
pub fn evaluate_typescript_decorators(rt: *Runtime, index: u64) Thrown!void {
    const node_modules = @import("node-modules.zig");
    const state = node_shared.make_state(rt);
    const functions = create_functions(rt, state);
    assert(object.is_callable(functions.prepare));
    assert(object.is_callable(functions.private_set));
    try node_modules.set_export(rt, index, "prepare", functions.prepare);
    try node_modules.set_export(rt, index, "superclass", functions.superclass);
    try node_modules.set_export(rt, index, "checkSuperclass", functions.check_superclass);
    try node_modules.set_export(rt, index, "decorate", functions.decorate);
    try node_modules.set_export(rt, index, "initialize", functions.initialize);
    try node_modules.set_export(rt, index, "startInstance", functions.start_instance);
    try node_modules.set_export(rt, index, "endInstance", functions.end_instance);
    try node_modules.set_export(rt, index, "finishClass", functions.finish_class);
    try node_modules.set_export(rt, index, "privateMethod", functions.private_method);
    try node_modules.set_export(rt, index, "privateGet", functions.private_get);
    try node_modules.set_export(rt, index, "privateSet", functions.private_set);
}

//
// Makes the nine exported functions as plain functions, constructible with a prototype
// object as the JavaScript module's function declarations were, holding the shared
// state in each function's first slot. Their names and lengths are the declarations'
// names and parameter counts.
//
pub fn create_functions(rt: *Runtime, state: Value) DecoratorFunctions {
    assert(value_module.is_object(state));
    const functions: DecoratorFunctions = .{
        .prepare = node_shared.make_plain_function(rt, prepare_body, "prepare", 2, state),
        .superclass = node_shared.make_plain_function(rt, superclass_body, "superclass", 3, state),
        .check_superclass = node_shared.make_plain_function(
            rt,
            check_superclass_body,
            "checkSuperclass",
            1,
            state,
        ),
        .decorate = node_shared.make_plain_function(rt, decorate_body, "decorate", 3, state),
        .initialize = node_shared.make_plain_function(rt, initialize_body, "initialize", 4, state),
        .start_instance = node_shared.make_plain_function(
            rt,
            start_instance_body,
            "startInstance",
            2,
            state,
        ),
        .end_instance = node_shared.make_plain_function(
            rt,
            end_instance_body,
            "endInstance",
            2,
            state,
        ),
        .finish_class = node_shared.make_plain_function(
            rt,
            finish_class_body,
            "finishClass",
            2,
            state,
        ),
        .private_method = node_shared.make_plain_function(
            rt,
            private_method_body,
            "privateMethod",
            2,
            state,
        ),
        .private_get = node_shared.make_plain_function(
            rt,
            private_get_body,
            "privateGet",
            3,
            state,
        ),
        .private_set = node_shared.make_plain_function(
            rt,
            private_set_body,
            "privateSet",
            4,
            state,
        ),
    };
    assert(object.is_callable(functions.prepare));
    assert(object.is_callable(functions.decorate));
    return functions;
}

//
// Returns property `name` of `target`, as reading it in JavaScript does, for a target
// of any type, so a primitive target reads through its prototype and undefined or
// null throws the TypeError a property read of them throws.
//
pub fn property_value(rt: *Runtime, target: Value, name: []const u8) Thrown!Value {
    assert(name.len > 0);
    assert(target != empty_value);
    return node_shared.property(rt, target, name);
}

//
// Returns the property of `target` keyed by `key_value`, converted to a property key
// as a computed member read converts it, for a target of any type.
//
pub fn property_key_value(rt: *Runtime, target: Value, key_value: Value) Thrown!Value {
    assert(target != empty_value);
    assert(key_value != empty_value);
    const key = try conversions.to_property_key(rt, key_value);
    return conversions.get_value_property(rt, target, key);
}

//
// Assigns `value` to property `name` of `target` as an assignment in strict code
// does, throwing a TypeError when the assignment fails, for a target of any type: a
// primitive target is wrapped for the assignment and stays the receiver, so a setter
// on its prototype runs with the primitive as `this`.
//
pub fn assign_named(rt: *Runtime, target: Value, name: []const u8, value: Value) Thrown!void {
    assert(name.len > 0);
    assert(target != empty_value);
    assert(value != empty_value);
    try assign_key(rt, target, define.key_of(rt, name), value);
}

//
// Assigns `value` to the property of `target` keyed by `key_value`, converted to a
// property key as a computed member assignment converts it, as an assignment in
// strict code does.
//
pub fn assign_key_value(rt: *Runtime, target: Value, key_value: Value, value: Value) Thrown!void {
    assert(target != empty_value);
    assert(key_value != empty_value);
    assert(value != empty_value);
    const key = try conversions.to_property_key(rt, key_value);
    try assign_key(rt, target, key, value);
}

//
// Assigns `value` to the property of `target` keyed by the property key `key`, as an
// assignment in strict code does, for a target of any type.
//
pub fn assign_key(rt: *Runtime, target: Value, key: Value, value: Value) Thrown!void {
    assert(object.is_property_key(key));
    assert(target != empty_value);
    assert(value != empty_value);
    if (value_module.is_nullish(target)) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, "Cannot set properties of ");
        errors.append_value(rt, &message, target);
        errors.append_text(rt, &message, " (setting '");
        errors.append_key(rt, &message, key);
        errors.append_text(rt, &message, "')");
        return errors.throw_built(rt, .type_error, &message);
    }
    if (value_module.is_object(target)) {
        try object.set_property(rt, target, key, value);
        return;
    }
    const wrapper = conversions.create_wrapper(rt, target);
    assert(value_module.is_object(wrapper));
    if (!try object.set(rt, wrapper, key, value, target)) {
        return errors.throw_read_only_assignment(rt, key, target);
    }
}

//
// Defines property `name` of the fresh object `target` with `value`, writable,
// enumerable and configurable, as an object literal defines it. The target must not
// hold the property yet, so the properties of a made object keep the order the
// JavaScript object literal listed them in.
//
pub fn define_field(rt: *Runtime, target: Value, name: []const u8, value: Value) void {
    assert(name.len > 0);
    assert(value_module.is_object(target));
    assert(value != empty_value);
    node_shared.define_data(rt, target, name, value, attribute.default_data);
}

//
// Returns whether `value` is the string `text`, as a strict equality check against a
// string literal answers, for the kind strings a record holds.
//
pub fn is_text(rt: *Runtime, value: Value, text: []const u8) bool {
    assert(text.len > 0);
    assert(value != empty_value);
    if (!value_module.is_string(value)) {
        return false;
    }
    return string.equals_latin1(rt, value, text);
}

//
// Returns whether `value` is truthy, as a condition in JavaScript tests it.
//
pub fn is_truthy(value: Value) bool {
    assert(value != empty_value);
    assert(value != value_module.exception_value);
    return conversions.to_boolean(value);
}

//
// Returns `value` as a boolean value, as the private flag of a context holds the
// result of the startsWith call the JavaScript module made.
//
pub fn boolean_value(condition: bool) Value {
    if (condition) {
        return value_module.true_value;
    }
    return value_module.false_value;
}

//
// Calls the method `name` of `target` with `target` as `this` and `arguments`, as a
// method call in JavaScript does, reading the method from the target at call time,
// and returns what it returns.
//
pub fn call_member(
    rt: *Runtime,
    target: Value,
    name: []const u8,
    arguments: []const Value,
) Thrown!Value {
    assert(name.len > 0);
    assert(target != empty_value);
    return node_shared.call_method(rt, target, name, arguments);
}

//
// One read of the global Object and one of its methods, held together so a caller can
// read them before it works out the call's arguments, in the order the JavaScript
// module read them.
//
pub const ObjectMethod = struct {
    //
    // The value the global Object held when it was read, the call's `this`.
    //
    object_value: Value,

    //
    // The method read from the global Object.
    //
    method: Value,
};

//
// Reads the global Object and its method `name`, as a call of Object.name starts by
// reading them, throwing a ReferenceError when the program deleted the global.
//
pub fn read_object_method(rt: *Runtime, name: []const u8) Thrown!ObjectMethod {
    assert(name.len > 0);
    const object_value = try node_shared.read_global(rt, "Object");
    assert(object_value != empty_value);
    const method = try property_value(rt, object_value, name);
    const read: ObjectMethod = .{
        .object_value = object_value,
        .method = method,
    };
    assert(read.method == method);
    return read;
}

//
// Calls an Object method read by read_object_method with `arguments`, with the
// global Object it was read from as `this`, and returns what it returns.
//
pub fn call_object_method(
    rt: *Runtime,
    read: ObjectMethod,
    arguments: []const Value,
) Thrown!Value {
    assert(read.object_value != empty_value);
    assert(read.method != empty_value);
    return function.call(rt, read.method, read.object_value, arguments);
}

//
// Calls the global Object's method `name` with `arguments`, reading the global and
// the method at call time as the JavaScript module read them, and returns what it
// returns.
//
pub fn object_method(
    rt: *Runtime,
    name: []const u8,
    arguments: []const Value,
) Thrown!Value {
    assert(name.len > 0);
    const read = try read_object_method(rt, name);
    assert(read.object_value != empty_value);
    return call_object_method(rt, read, arguments);
}

//
// Returns a copy of `source` as an object spread makes one: a plain object holding
// each own enumerable property of the source, string keys and symbol keys in
// property order, read from the source as the copy is made. A context and its access
// object are copied this way for each decorator, so a decorator changing its copy
// changes no other decorator's.
//
pub fn spread_copy(rt: *Runtime, source: Value) Thrown!Value {
    assert(source != empty_value);
    const made = object.create_plain_object(rt);
    assert(value_module.is_object(made));
    if (value_module.is_nullish(source)) {
        return made;
    }
    const target = try conversions.to_object(rt, source);
    const keys = try object.own_property_keys(rt, target);
    for (object.keys_of(keys)) |key| {
        var descriptor: object.PropertyDescriptor = .{};
        if (!try object.get_own_property(rt, target, key, &descriptor)) {
            continue;
        }
        if (descriptor.fields & object.descriptor_field.enumerable == 0) {
            continue;
        }
        const value = try object.get(rt, target, key, target);
        try object.create_data_property_or_throw(rt, made, key, value);
    }
    assert(value_module.is_object(made));
    return made;
}

//
// Fills `values` from iterating `source`, as an array destructuring pattern fills its
// names: each step's value in order, undefined past the end of the iterator, and the
// iterator closed when the pattern takes fewer values than it holds. A throw from a
// step or from the values around it closes the iterator and passes on.
//
pub fn destructure(rt: *Runtime, source: Value, values: []Value) Thrown!void {
    assert(source != empty_value);
    assert(values.len > 0);
    const record = try iteration.get_iterator(rt, source, false);
    var done = false;
    for (values) |*slot| {
        if (done) {
            slot.* = undefined_value;
            continue;
        }
        const stepped = iteration.step(rt, record) catch |err| {
            iteration.close_on_throw(rt, record);
            return err;
        };
        if (stepped == empty_value) {
            done = true;
            slot.* = undefined_value;
            continue;
        }
        slot.* = stepped;
    }
    if (!done) {
        try iteration.close_iterator(rt, record);
    }
    assert(values[0] != empty_value);
}

//
// Returns `value` when it is a function or undefined, as a decorator's result must
// be, and throws a TypeError with the JavaScript module's message for any other
// value.
//
pub fn accept_value(rt: *Runtime, value: Value) Thrown!Value {
    assert(value != empty_value);
    assert(value != value_module.exception_value);
    if (value == undefined_value) {
        return value;
    }
    if (!object.is_callable(value)) {
        return errors.throw_type_error(rt, "Function expected");
    }
    assert(object.is_callable(value));
    return value;
}

//
// Gives the function `value` the name `name`, with `prefix` such as "get" before it
// when a prefix is given, by defining its name property configurable as the
// JavaScript module defined it, and returns the function. A private element's
// function is named this way, since moving it into the record left it unnamed.
//
pub fn set_function_name(rt: *Runtime, value: Value, name: Value, prefix: Value) Thrown!Value {
    assert(value != empty_value);
    assert(name != empty_value);
    assert(prefix != empty_value);
    var full_name = name;
    if (prefix != undefined_value) {
        const prefix_text = try conversions.to_string(rt, prefix);
        const name_text = try conversions.to_string(rt, name);
        const spaced = try string.concat(
            rt,
            prefix_text,
            node_shared.text_value(rt, " "),
        );
        full_name = try string.concat(rt, spaced, name_text);
    }
    assert(full_name != empty_value);
    const read = try read_object_method(rt, "defineProperty");
    const descriptor = object.create_plain_object(rt);
    define_field(rt, descriptor, "configurable", value_module.true_value);
    define_field(rt, descriptor, "value", full_name);
    const name_key = node_shared.text_value(rt, "name");
    _ = try call_object_method(rt, read, &.{ value, name_key, descriptor });
    return value;
}

//
// Returns the metadata object of a class whose base class is `parent`, when
// Symbol.metadata exists: a new object whose prototype is the base class's metadata,
// or null when the base class has none. Returns undefined when the global Symbol is
// absent, is no function, or holds no truthy metadata property, as the JavaScript
// module's check of typeof Symbol and Symbol.metadata answered. The global Symbol
// and its metadata property are read again for the base class's metadata, as the
// JavaScript module read them again there.
//
pub fn metadata_for(rt: *Runtime, parent: Value) Thrown!Value {
    assert(parent != empty_value);
    const global = runtime_state.intrinsic(rt, .global_object);
    assert(value_module.is_object(global));
    const symbol_key = define.key_of(rt, "Symbol");
    if (!try object.has_property(rt, global, symbol_key)) {
        return undefined_value;
    }
    const symbol_value = try object.get_property(rt, global, symbol_key);
    if (!object.is_callable(symbol_value)) {
        return undefined_value;
    }
    const metadata = try property_value(rt, symbol_value, "metadata");
    if (!is_truthy(metadata)) {
        return undefined_value;
    }
    var inherited = null_value;
    if (!value_module.is_nullish(parent)) {
        const symbol_again = try node_shared.read_global(rt, "Symbol");
        const metadata_again = try property_value(rt, symbol_again, "metadata");
        inherited = try property_key_value(rt, parent, metadata_again);
    }
    var prototype = inherited;
    if (value_module.is_nullish(inherited)) {
        prototype = null_value;
    }
    assert(prototype != empty_value);
    return object_method(rt, "create", &.{prototype});
}

//
// Returns Symbol.metadata as the JavaScript module read it when it defines the
// metadata on the decorated class, reading the global Symbol at that moment, so a
// decorator that replaced Symbol or its metadata property changes the key defined.
//
pub fn symbol_metadata_key(rt: *Runtime) Thrown!Value {
    const symbol_value = try node_shared.read_global(rt, "Symbol");
    assert(symbol_value != empty_value);
    const key = try property_value(rt, symbol_value, "metadata");
    assert(key != empty_value);
    return key;
}

//
// Calls each of `initializers` on `receiver`, passing each the value the one before
// returned, iterating the list as a for-of loop iterates it and calling each
// initializer through its call property as the JavaScript module called it, and
// returns the last value. A field's value passes through its decorators'
// initializers this way.
//
pub fn run_initializers(
    rt: *Runtime,
    receiver: Value,
    initializers: Value,
    value: Value,
) Thrown!Value {
    assert(receiver != empty_value);
    assert(initializers != empty_value);
    assert(value != empty_value);
    const record = try iteration.get_iterator(rt, initializers, false);
    var current = value;
    while (true) {
        const initializer = iteration.step(rt, record) catch |err| {
            iteration.close_on_throw(rt, record);
            return err;
        };
        if (initializer == empty_value) {
            break;
        }
        current = call_member(rt, initializer, "call", &.{ receiver, current }) catch |err| {
            iteration.close_on_throw(rt, record);
            return err;
        };
    }
    assert(current != empty_value);
    return current;
}

//
// Calls each of `extra_initializers` on `receiver` with no argument, iterating the
// list as a for-of loop iterates it and calling each initializer through its call
// property, as context.addInitializer asked for them to run.
//
pub fn run_extra_initializers(
    rt: *Runtime,
    receiver: Value,
    extra_initializers: Value,
) Thrown!void {
    assert(receiver != empty_value);
    assert(extra_initializers != empty_value);
    const record = try iteration.get_iterator(rt, extra_initializers, false);
    while (true) {
        const initializer = iteration.step(rt, record) catch |err| {
            iteration.close_on_throw(rt, record);
            return err;
        };
        if (initializer == empty_value) {
            break;
        }
        _ = call_member(rt, initializer, "call", &.{receiver}) catch |err| {
            iteration.close_on_throw(rt, record);
            return err;
        };
    }
}

//
// Answers whether the element a public access object was made for is in the object
// it is given, as the in operator answers, with the element's name held in the
// function's first slot.
//
pub fn access_has_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const name = define.slots_of(call.callee)[0];
    assert(name != empty_value);
    const target = argument(call, 0);
    assert(target != empty_value);
    const found = try operators.has_property_operator(rt, name, target);
    return boolean_value(found);
}

//
// Returns the element a public access object was made for from the object it is
// given, read by the element's name held in the function's first slot.
//
pub fn access_get_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const name = define.slots_of(call.callee)[0];
    assert(name != empty_value);
    const target = argument(call, 0);
    assert(target != empty_value);
    return property_key_value(rt, target, name);
}

//
// Assigns the value it is given to the element a public access object was made for
// on the object it is given, by the element's name held in the function's first
// slot, as an assignment in strict code assigns it, and returns undefined.
//
pub fn access_set_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const name = define.slots_of(call.callee)[0];
    assert(name != empty_value);
    const target = argument(call, 0);
    const value = argument(call, 1);
    assert(target != empty_value);
    assert(value != empty_value);
    try assign_key_value(rt, target, name, value);
    return undefined_value;
}

//
// Makes one function of a public access object, holding the element's name in its
// first slot where JavaScript code cannot reach it. The has function is named has,
// as the object literal named it, and the get and set functions are unnamed, as
// assigning them to the access object left them.
//
pub fn make_access_function(
    rt: *Runtime,
    comptime body: define.NativeBody,
    name: Value,
    function_name: []const u8,
    length: u32,
) Value {
    assert(name != empty_value);
    assert(length >= 1);
    const name_value = node_shared.text_value(rt, function_name);
    const made = define.create_function(rt, body, name_value, length);
    define.slots_of(made)[0] = name;
    assert(define.slots_of(made)[0] == name);
    assert(object.is_callable(made));
    return made;
}

//
// Returns what the context's access holds for an element that is not private, read
// by its name: has always, get unless the element is a setter, and set for a setter,
// a field and an accessor, defined and assigned in that order as the JavaScript
// module built the object.
//
pub fn public_access(rt: *Runtime, kind: Value, name: Value) Thrown!Value {
    assert(kind != empty_value);
    assert(name != empty_value);
    const access = object.create_plain_object(rt);
    const has = make_access_function(rt, access_has_body, name, "has", 1);
    define_field(rt, access, "has", has);
    if (!is_text(rt, kind, "setter")) {
        const get = make_access_function(rt, access_get_body, name, "", 1);
        try assign_named(rt, access, "get", get);
    }
    if (is_text(rt, kind, "setter") or is_text(rt, kind, "field") or
        is_text(rt, kind, "accessor"))
    {
        const set = make_access_function(rt, access_set_body, name, "", 2);
        try assign_named(rt, access, "set", set);
    }
    assert(value_module.is_object(access));
    return access;
}

//
// Returns what the context's access holds for a private element, from the functions
// the class wrote into its record: has always, get unless the element is a setter,
// and set for a setter, a field and an accessor, the record's own functions in that
// order.
//
pub fn private_access(rt: *Runtime, kind: Value, has: Value, get: Value, set: Value) Thrown!Value {
    assert(kind != empty_value);
    assert(has != empty_value);
    assert(get != empty_value);
    assert(set != empty_value);
    const access = object.create_plain_object(rt);
    define_field(rt, access, "has", has);
    if (!is_text(rt, kind, "setter")) {
        try assign_named(rt, access, "get", get);
    }
    if (is_text(rt, kind, "setter") or is_text(rt, kind, "field") or
        is_text(rt, kind, "accessor"))
    {
        try assign_named(rt, access, "set", set);
    }
    assert(value_module.is_object(access));
    return access;
}

//
// Adds the initializer it is given to the extra initializers of the decoration that
// made it, held with the decoration's done flag in the object in the function's
// first slot. Every addInitializer of one apply_decorators call shares that object,
// as the JavaScript closures shared the done variable and the list, so the flag the
// call sets when it finishes is the flag each of them checks, and a call that throws
// leaves the flag unset for a retained addInitializer to keep adding. Throws a
// TypeError with the JavaScript module's messages when decoration has completed, or
// when the value given is no function, checking the flag first.
//
pub fn add_initializer_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = define.slots_of(call.callee)[0];
    assert(value_module.is_object(held));
    const done = try property_value(rt, held, "done");
    if (is_truthy(done)) {
        return errors.throw_type_error(
            rt,
            "Cannot add initializers after decoration has completed",
        );
    }
    const initializer = argument(call, 0);
    assert(initializer != empty_value);
    if (!object.is_callable(initializer)) {
        return errors.throw_type_error(rt, "Function expected");
    }
    const extra_initializers = try property_value(rt, held, "extraInitializers");
    assert(extra_initializers != empty_value);
    _ = try call_member(rt, extra_initializers, "push", &.{initializer});
    return undefined_value;
}

//
// Makes the addInitializer function of one decorator's context, unnamed and of
// length 1 as the arrow function the JavaScript module assigned was, holding the
// decoration's shared done flag and extra initializers in its first slot.
//
pub fn make_add_initializer(rt: *Runtime, held: Value) Value {
    assert(value_module.is_object(held));
    const made = define.create_function(
        rt,
        add_initializer_body,
        node_shared.text_value(rt, ""),
        1,
    );
    define.slots_of(made)[0] = held;
    assert(define.slots_of(made)[0] == held);
    assert(object.is_callable(made));
    return made;
}

//
// Applies `decorators`, last first, to the element `context_in` describes, whose
// current functions are in `descriptor`, as tslib's __esDecorate does. A field's and
// an accessor's initializers go in `initializers`, and context.addInitializer's in
// `extra_initializers`. Each decorator is called with the decorators list as `this`,
// the element's current value and a fresh copy of the context with a fresh copy of
// its access object and its own addInitializer, so a decorator changing its context
// changes no other decorator's. The done flag every addInitializer checks is set
// only when the whole call finishes, so a decorator that throws leaves it unset.
//
pub fn apply_decorators(
    rt: *Runtime,
    descriptor: Value,
    decorators: Value,
    context_in: Value,
    initializers: Value,
    extra_initializers: Value,
) Thrown!void {
    assert(descriptor != empty_value);
    assert(decorators != empty_value);
    assert(context_in != empty_value);
    assert(initializers != empty_value);
    assert(extra_initializers != empty_value);
    const kind = try property_value(rt, context_in, "kind");
    var key_name: []const u8 = "value";
    if (is_text(rt, kind, "getter")) {
        key_name = "get";
    } else {
        if (is_text(rt, kind, "setter")) {
            key_name = "set";
        }
    }
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "done", value_module.false_value);
    node_shared.state_set(rt, held, "extraInitializers", extra_initializers);
    const length = try property_value(rt, decorators, "length");
    var index = try conversions.to_number(rt, length) - 1;
    while (index >= 0) {
        const context = try spread_copy(rt, context_in);
        const access = try property_value(rt, context_in, "access");
        if (access != undefined_value) {
            const access_again = try property_value(rt, context_in, "access");
            const access_copy = try spread_copy(rt, access_again);
            try assign_named(rt, context, "access", access_copy);
        }
        const add_initializer = make_add_initializer(rt, held);
        try assign_named(rt, context, "addInitializer", add_initializer);
        var value = undefined_value;
        if (is_text(rt, kind, "accessor")) {
            const getter = try property_value(rt, descriptor, "get");
            const setter = try property_value(rt, descriptor, "set");
            const pair = object.create_plain_object(rt);
            define_field(rt, pair, "get", getter);
            define_field(rt, pair, "set", setter);
            value = pair;
        } else {
            value = try property_value(rt, descriptor, key_name);
        }
        const decorator = try property_key_value(
            rt,
            decorators,
            value_module.from_number(index),
        );
        const result = try function.call(rt, decorator, decorators, &.{ value, context });
        if (is_text(rt, kind, "accessor")) {
            try apply_accessor_result(rt, descriptor, initializers, result);
        } else {
            const replacement = try accept_value(rt, result);
            if (replacement != undefined_value) {
                if (is_text(rt, kind, "field")) {
                    _ = try call_member(rt, initializers, "unshift", &.{replacement});
                } else {
                    try assign_named(rt, descriptor, key_name, replacement);
                }
            }
        }
        index -= 1;
    }
    node_shared.state_set(rt, held, "done", value_module.true_value);
    assert(try property_value(rt, held, "done") == value_module.true_value);
}

//
// Applies an accessor decorator's result to `descriptor` and `initializers`: an
// undefined result changes no function, an object result replaces the getter, the
// setter and adds the initializer it holds, read and checked in that order, and any
// other result, a function included, throws a TypeError with the JavaScript
// module's message.
//
pub fn apply_accessor_result(
    rt: *Runtime,
    descriptor: Value,
    initializers: Value,
    result: Value,
) Thrown!void {
    assert(descriptor != empty_value);
    assert(initializers != empty_value);
    assert(result != empty_value);
    if (result == undefined_value) {
        return;
    }
    if (!value_module.is_object(result) or object.is_callable(result)) {
        return errors.throw_type_error(rt, "Object expected");
    }
    const getter = try accept_value(rt, try property_value(rt, result, "get"));
    if (getter != undefined_value) {
        try assign_named(rt, descriptor, "get", getter);
    }
    const setter = try accept_value(rt, try property_value(rt, result, "set"));
    if (setter != undefined_value) {
        try assign_named(rt, descriptor, "set", setter);
    }
    const initializer = try accept_value(rt, try property_value(rt, result, "init"));
    if (initializer != undefined_value) {
        _ = try call_member(rt, initializers, "unshift", &.{initializer});
    }
    assert(value_module.is_object(result));
}

//
// Returns a new empty array, as the callback prepare maps the element decorators
// with returns one for each element. Unnamed and of length 0, as that arrow function
// was.
//
pub fn empty_array_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = call;
    const made = array.create_array(rt, 0);
    assert(value_module.is_object(made));
    assert(array.length_of(made) == 0);
    return made;
}


//
// Makes the callback prepare maps the element decorators with, unnamed and of
// length 0 as the arrow function was. Each map call gets its own callback, as the
// JavaScript module wrote two arrow functions.
//
pub fn make_empty_array_callback(rt: *Runtime) Value {
    const made = define.create_function(
        rt,
        empty_array_body,
        node_shared.text_value(rt, ""),
        0,
    );
    assert(object.is_callable(made));
    assert(value_module.is_object(made));
    return made;
}

//
// Starts the decoration of one class: `classDecorators` are its class decorators
// and `elementDecorators` holds each decorated element's, in the order of the
// class's records, all evaluated before the class, where the class's declaration
// stands. Returns the state object the other helpers share, its properties in the
// order the JavaScript object literal listed them: the decorators, the records and
// the decorated class value decorate fills in, the private elements' functions, a
// list of initializers and of extra initializers for each element made by mapping
// the element decorators, the extra initializers of the static methods, the
// instance methods and the class, which decorated field comes before each one, and
// which static and instance fields come last.
//
pub fn prepare_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const class_decorators = argument(call, 0);
    const element_decorators = argument(call, 1);
    assert(class_decorators != empty_value);
    const state = object.create_plain_object(rt);
    define_field(rt, state, "classDecorators", class_decorators);
    define_field(rt, state, "elementDecorators", undefined_value);
    define_field(rt, state, "records", array.create_array(rt, 0));
    define_field(rt, state, "value", undefined_value);
    define_field(rt, state, "functions", array.create_array(rt, 0));
    define_field(rt, state, "initializers", undefined_value);
    define_field(rt, state, "extraInitializers", undefined_value);
    try keep_element_decorators(rt, state, element_decorators);
    define_field(rt, state, "staticExtraInitializers", array.create_array(rt, 0));
    define_field(rt, state, "instanceExtraInitializers", array.create_array(rt, 0));
    define_field(rt, state, "classExtraInitializers", array.create_array(rt, 0));
    define_field(rt, state, "previous", array.create_array(rt, 0));
    define_field(rt, state, "lastStatic", undefined_value);
    define_field(rt, state, "lastInstance", undefined_value);
    assert(value_module.is_object(state));
    return node_shared.finish_construct(made, state);
}

//
// Keeps `element_decorators` in the state of a class, with an empty list of initializers and of
// extra initializers for each element, made by mapping them.
//
pub fn keep_element_decorators(rt: *Runtime, state: Value, element_decorators: Value) Thrown!void {
    assert(value_module.is_object(state));
    assert(element_decorators != empty_value);
    define_field(rt, state, "elementDecorators", element_decorators);
    const initializers_callback = make_empty_array_callback(rt);
    const initializers = try call_member(
        rt,
        element_decorators,
        "map",
        &.{initializers_callback},
    );
    define_field(rt, state, "initializers", initializers);
    const extra_callback = make_empty_array_callback(rt);
    const extra_initializers = try call_member(rt, element_decorators, "map", &.{extra_callback});
    define_field(rt, state, "extraInitializers", extra_initializers);
}

//
// Returns `superclass`, the second argument, as the `extends` of a decorated class, once it has
// kept the element decorators, the third argument, in the state prepare made, the first. The
// arguments are evaluated in order, so the superclass comes before the element decorators, as in
// TypeScript.
//
pub fn superclass_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = argument(call, 0);
    try keep_element_decorators(rt, state, argument(call, 2));
    return argument(call, 1);
}

//
// Returns its argument, the superclass of a decorated class, once it has thrown the TypeError the
// class's definition would throw for it. TypeScript evaluates the elements' decorators in the
// class, after that error, and jsn before the class. A `prototype` with a getter is left to the
// definition, so the getter runs once.
//
pub fn check_superclass_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const superclass = argument(call, 0);
    if (superclass == value_module.null_value) {
        return superclass;
    }
    try function.check_superclass(rt, superclass);
    if (object_layout.class_of(superclass) == .proxy) {
        return superclass;
    }
    var descriptor: object.PropertyDescriptor = .{};
    const key = define.key_of(rt, "prototype");
    if (!try object.get_own_property(rt, superclass, key, &descriptor)) {
        return superclass;
    }
    if (object.is_data_descriptor(&descriptor)) {
        try function.check_superclass_prototype(rt, descriptor.value);
    }
    return superclass;
}

//
// Returns which of the four passes decorate applies element decorators in the
// element of `record` belongs to, as the proposal and TypeScript order them: the
// static methods and accessors, the instance ones, the static fields and the
// instance fields.
//
pub fn pass_of(rt: *Runtime, record: Value) Thrown!Value {
    assert(record != empty_value);
    const kind = try property_key_value(rt, record, value_module.from_number(0));
    var pass: f64 = 0;
    if (is_text(rt, kind, "field")) {
        pass = 2;
    }
    const is_static = try property_key_value(rt, record, value_module.from_number(2));
    if (!is_truthy(is_static)) {
        pass += 1;
    }
    assert(pass >= 0);
    assert(pass <= 3);
    return value_module.from_number(pass);
}

//
// Notes one record in the state note_previous is filling, held in the function's
// first slot with the last static and instance fields seen: which decorated field
// or accessor of the same staticness comes before this one, so its extra
// initializers run once that one's value is set, and this one as the last of its
// staticness. A record of any other kind is passed over.
//
pub fn note_previous_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = define.slots_of(call.callee)[0];
    assert(value_module.is_object(held));
    const record = argument(call, 0);
    const index = argument(call, 1);
    assert(record != empty_value);
    assert(index != empty_value);
    const kind = try property_key_value(rt, record, value_module.from_number(0));
    if (!is_text(rt, kind, "field") and !is_text(rt, kind, "accessor")) {
        return undefined_value;
    }
    const state = try property_value(rt, held, "state");
    const previous = try property_value(rt, state, "previous");
    const is_static = try property_key_value(rt, record, value_module.from_number(2));
    if (is_truthy(is_static)) {
        const last_static = try property_value(rt, held, "lastStatic");
        try assign_key_value(rt, previous, index, last_static);
        node_shared.state_set(rt, held, "lastStatic", index);
    } else {
        const last_instance = try property_value(rt, held, "lastInstance");
        try assign_key_value(rt, previous, index, last_instance);
        node_shared.state_set(rt, held, "lastInstance", index);
    }
    return undefined_value;
}

//
// Notes which decorated field or accessor comes before each one in `records`, of
// the same staticness, in the state's previous list, and which comes last of each
// staticness in the state's lastStatic and lastInstance, by walking the records
// with their forEach method as the JavaScript module walked them.
//
pub fn note_previous(rt: *Runtime, state: Value, records: Value) Thrown!void {
    assert(state != empty_value);
    assert(records != empty_value);
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "state", state);
    node_shared.state_set(rt, held, "lastStatic", undefined_value);
    node_shared.state_set(rt, held, "lastInstance", undefined_value);
    const callback = define.create_function(
        rt,
        note_previous_body,
        node_shared.text_value(rt, ""),
        2,
    );
    define.slots_of(callback)[0] = held;
    _ = try call_member(rt, records, "forEach", &.{callback});
    const last_static = try property_value(rt, held, "lastStatic");
    try assign_named(rt, state, "lastStatic", last_static);
    const last_instance = try property_value(rt, held, "lastInstance");
    try assign_named(rt, state, "lastInstance", last_instance);
}

//
// Returns the descriptor a decorated element starts from: an empty object for a
// field, the functions a private element's class wrote into its record named for
// the element, or what the class or its prototype holds under the element's name,
// an empty object when it holds no such property. The record is destructured again
// here, as the JavaScript module destructured it again.
//
pub fn descriptor_of(rt: *Runtime, record: Value, target: Value) Thrown!Value {
    assert(record != empty_value);
    assert(target != empty_value);
    var values: [8]Value = undefined;
    try destructure(rt, record, &values);
    const kind = values[0];
    const name = values[1];
    const first = values[6];
    const second = values[7];
    if (is_text(rt, kind, "field")) {
        return object.create_plain_object(rt);
    }
    const starts = try call_member(
        rt,
        name,
        "startsWith",
        &.{node_shared.text_value(rt, "#")},
    );
    if (is_truthy(starts)) {
        const descriptor = object.create_plain_object(rt);
        if (is_text(rt, kind, "method")) {
            const named = try set_function_name(rt, first, name, undefined_value);
            define_field(rt, descriptor, "value", named);
            return descriptor;
        }
        if (is_text(rt, kind, "getter")) {
            const prefix = node_shared.text_value(rt, "get");
            const named = try set_function_name(rt, first, name, prefix);
            define_field(rt, descriptor, "get", named);
            return descriptor;
        }
        if (is_text(rt, kind, "setter")) {
            const prefix = node_shared.text_value(rt, "set");
            const named = try set_function_name(rt, first, name, prefix);
            define_field(rt, descriptor, "set", named);
            return descriptor;
        }
        const get_prefix = node_shared.text_value(rt, "get");
        const named_getter = try set_function_name(rt, first, name, get_prefix);
        define_field(rt, descriptor, "get", named_getter);
        const set_prefix = node_shared.text_value(rt, "set");
        const named_setter = try set_function_name(rt, second, name, set_prefix);
        define_field(rt, descriptor, "set", named_setter);
        assert(value_module.is_object(descriptor));
        return descriptor;
    }
    const read = try read_object_method(rt, "getOwnPropertyDescriptor");
    const descriptor = try call_object_method(rt, read, &.{ target, name });
    if (value_module.is_nullish(descriptor)) {
        return object.create_plain_object(rt);
    }
    assert(descriptor != empty_value);
    return descriptor;
}

//
// Decorates the element of the state's records at `index` on `class_value`, with
// the class's `metadata`: builds the context the decorators are given, kind, name,
// static, private, access and metadata in that order, applies the element's
// decorators to its descriptor, and puts the result back, in the state's functions
// for a private element or defined on the class or its prototype for a public one
// that is no field. A method's extra initializers go with the static or instance
// methods', a field's and an accessor's with the element's own.
//
pub fn decorate_element(
    rt: *Runtime,
    class_value: Value,
    state: Value,
    metadata: Value,
    index: Value,
) Thrown!void {
    assert(class_value != empty_value);
    assert(state != empty_value);
    assert(metadata != empty_value);
    assert(index != empty_value);
    const records = try property_value(rt, state, "records");
    const record = try property_key_value(rt, records, index);
    var values: [6]Value = undefined;
    try destructure(rt, record, &values);
    const kind = values[0];
    const name = values[1];
    const is_static = values[2];
    const has = values[3];
    const get = values[4];
    const set = values[5];
    const is_private = try call_member(
        rt,
        name,
        "startsWith",
        &.{node_shared.text_value(rt, "#")},
    );
    var target = class_value;
    if (!is_truthy(is_static)) {
        target = try property_value(rt, class_value, "prototype");
    }
    const descriptor = try descriptor_of(rt, record, target);
    const context = object.create_plain_object(rt);
    define_field(rt, context, "kind", kind);
    define_field(rt, context, "name", name);
    define_field(rt, context, "static", is_static);
    define_field(rt, context, "private", is_private);
    var access = undefined_value;
    if (is_truthy(is_private)) {
        access = try private_access(rt, kind, has, get, set);
    } else {
        access = try public_access(rt, kind, name);
    }
    define_field(rt, context, "access", access);
    define_field(rt, context, "metadata", metadata);
    const all_extra = try property_value(rt, state, "extraInitializers");
    var extra_initializers = try property_key_value(rt, all_extra, index);
    if (!is_text(rt, kind, "field") and !is_text(rt, kind, "accessor")) {
        if (is_truthy(is_static)) {
            extra_initializers = try property_value(rt, state, "staticExtraInitializers");
        } else {
            extra_initializers = try property_value(rt, state, "instanceExtraInitializers");
        }
    }
    const element_decorators = try property_value(rt, state, "elementDecorators");
    const decorators = try property_key_value(rt, element_decorators, index);
    const all_initializers = try property_value(rt, state, "initializers");
    const initializers = try property_key_value(rt, all_initializers, index);
    try apply_decorators(
        rt,
        descriptor,
        decorators,
        context,
        initializers,
        extra_initializers,
    );
    if (is_truthy(is_private)) {
        const functions = try property_value(rt, state, "functions");
        try assign_key_value(rt, functions, index, descriptor);
        return;
    }
    if (!is_text(rt, kind, "field")) {
        const read = try read_object_method(rt, "defineProperty");
        _ = try call_object_method(rt, read, &.{ target, name, descriptor });
    }
    assert(descriptor != empty_value);
}

//
// Decorates one record in the pass decorate is running, held with the class, the
// state and the metadata in the object in the function's first slot, when the
// record's pass is that pass, and passes over the records of the other passes.
//
pub fn decorate_pass_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = define.slots_of(call.callee)[0];
    assert(value_module.is_object(held));
    const record = argument(call, 0);
    const index = argument(call, 1);
    assert(record != empty_value);
    assert(index != empty_value);
    const pass = try property_value(rt, held, "pass");
    const record_pass = try pass_of(rt, record);
    if (record_pass == pass) {
        const class_value = try property_value(rt, held, "classValue");
        const state = try property_value(rt, held, "state");
        const metadata = try property_value(rt, held, "metadata");
        try decorate_element(rt, class_value, state, metadata, index);
    }
    return undefined_value;
}

//
// Decorates the class `classValue` from its first static block, before its static
// fields get their values: each element of `records`, one for each decorated
// element with its kind, name, whether it is static and, for a private one, the
// functions that reach it, in four passes, then the class itself. The decorated
// class goes in the state's value, the metadata is defined on it when there is
// metadata, and the static methods' extra initializers run last, on the decorated
// class. Returns undefined.
//
pub fn decorate_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const class_value = argument(call, 0);
    const state = argument(call, 1);
    const records = argument(call, 2);
    assert(class_value != empty_value);
    assert(state != empty_value);
    assert(records != empty_value);
    try assign_named(rt, state, "records", records);
    try note_previous(rt, state, records);
    const parent = try object_method(rt, "getPrototypeOf", &.{class_value});
    const metadata = try metadata_for(rt, parent);
    var pass: f64 = 0;
    while (pass < 4) {
        const held = node_shared.make_state(rt);
        node_shared.state_set(rt, held, "classValue", class_value);
        node_shared.state_set(rt, held, "state", state);
        node_shared.state_set(rt, held, "metadata", metadata);
        node_shared.state_set(rt, held, "pass", value_module.from_number(pass));
        const callback = define.create_function(
            rt,
            decorate_pass_body,
            node_shared.text_value(rt, ""),
            2,
        );
        define.slots_of(callback)[0] = held;
        _ = try call_member(rt, records, "forEach", &.{callback});
        pass += 1;
    }
    const descriptor = object.create_plain_object(rt);
    define_field(rt, descriptor, "value", class_value);
    const class_decorators = try property_value(rt, state, "classDecorators");
    const length = try property_value(rt, class_decorators, "length");
    const has_decorators = try operators.compare(
        rt,
        .greater,
        length,
        value_module.from_number(0),
    );
    if (has_decorators) {
        const decorators = try property_value(rt, state, "classDecorators");
        const context = object.create_plain_object(rt);
        define_field(rt, context, "kind", node_shared.text_value(rt, "class"));
        const class_name = try property_value(rt, class_value, "name");
        define_field(rt, context, "name", class_name);
        define_field(rt, context, "metadata", metadata);
        const class_extra = try property_value(rt, state, "classExtraInitializers");
        try apply_decorators(
            rt,
            descriptor,
            decorators,
            context,
            array.create_array(rt, 0),
            class_extra,
        );
    }
    const decorated = try property_value(rt, descriptor, "value");
    try assign_named(rt, state, "value", decorated);
    if (metadata != undefined_value) {
        const read = try read_object_method(rt, "defineProperty");
        const value = try property_value(rt, state, "value");
        const key = try symbol_metadata_key(rt);
        const metadata_descriptor = object.create_plain_object(rt);
        define_field(rt, metadata_descriptor, "enumerable", value_module.true_value);
        define_field(rt, metadata_descriptor, "configurable", value_module.true_value);
        define_field(rt, metadata_descriptor, "writable", value_module.true_value);
        define_field(rt, metadata_descriptor, "value", metadata);
        _ = try call_object_method(rt, read, &.{ value, key, metadata_descriptor });
    }
    const value = try property_value(rt, state, "value");
    const static_extra = try property_value(rt, state, "staticExtraInitializers");
    try run_extra_initializers(rt, value, static_extra);
    return node_shared.finish_construct(made, undefined_value);
}

//
// Gives the decorated field or accessor at `index` its value on `receiver`, from
// the field's own `value` through its decorators' initializers, after the extra
// initializers of the decorated field before it, and returns the value the
// initializers leave.
//
pub fn initialize_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const receiver = argument(call, 0);
    const state = argument(call, 1);
    const index = argument(call, 2);
    const value = argument(call, 3);
    assert(receiver != empty_value);
    assert(state != empty_value);
    assert(index != empty_value);
    assert(value != empty_value);
    const all_previous = try property_value(rt, state, "previous");
    const previous = try property_key_value(rt, all_previous, index);
    if (previous != undefined_value) {
        const all_extra = try property_value(rt, state, "extraInitializers");
        const extra_initializers = try property_key_value(rt, all_extra, previous);
        try run_extra_initializers(rt, receiver, extra_initializers);
    }
    const all_initializers = try property_value(rt, state, "initializers");
    const initializers = try property_key_value(rt, all_initializers, index);
    const result = try run_initializers(rt, receiver, initializers, value);
    assert(result != empty_value);
    return node_shared.finish_construct(made, result);
}

//
// Runs the instance methods' extra initializers on `receiver`, from a private field
// the class starts with, and returns undefined.
//
pub fn start_instance_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const receiver = argument(call, 0);
    const state = argument(call, 1);
    assert(receiver != empty_value);
    assert(state != empty_value);
    const extra_initializers = try property_value(rt, state, "instanceExtraInitializers");
    try run_extra_initializers(rt, receiver, extra_initializers);
    return node_shared.finish_construct(made, undefined_value);
}

//
// Runs the extra initializers of the last decorated instance field on `receiver`,
// from a private field the class ends with, when the class has a decorated instance
// field or accessor, and returns undefined.
//
pub fn end_instance_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const receiver = argument(call, 0);
    const state = argument(call, 1);
    assert(receiver != empty_value);
    assert(state != empty_value);
    const last_instance = try property_value(rt, state, "lastInstance");
    if (last_instance != undefined_value) {
        const all_extra = try property_value(rt, state, "extraInitializers");
        const extra_initializers = try property_key_value(rt, all_extra, last_instance);
        try run_extra_initializers(rt, receiver, extra_initializers);
    }
    return node_shared.finish_construct(made, undefined_value);
}

//
// Runs the extra initializers of the last decorated static field on `classValue`
// and the class's on the decorated class, from the static block the class ends
// with, and returns undefined.
//
pub fn finish_class_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const class_value = argument(call, 0);
    const state = argument(call, 1);
    assert(class_value != empty_value);
    assert(state != empty_value);
    const last_static = try property_value(rt, state, "lastStatic");
    if (last_static != undefined_value) {
        const all_extra = try property_value(rt, state, "extraInitializers");
        const extra_initializers = try property_key_value(rt, all_extra, last_static);
        try run_extra_initializers(rt, class_value, extra_initializers);
    }
    const value = try property_value(rt, state, "value");
    const class_extra = try property_value(rt, state, "classExtraInitializers");
    try run_extra_initializers(rt, value, class_extra);
    return node_shared.finish_construct(made, undefined_value);
}

//
// Returns the descriptor the decorated private element at `index` left in the
// state's functions, which the private helpers read their function from.
//
pub fn private_descriptor(rt: *Runtime, state: Value, index: Value) Thrown!Value {
    assert(state != empty_value);
    assert(index != empty_value);
    const functions = try property_value(rt, state, "functions");
    const descriptor = try property_key_value(rt, functions, index);
    assert(descriptor != empty_value);
    return descriptor;
}

//
// Returns the function a decorated private method's getter returns, the function
// its decorators gave it.
//
pub fn private_method_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = argument(call, 0);
    const index = argument(call, 1);
    assert(state != empty_value);
    assert(index != empty_value);
    const descriptor = try private_descriptor(rt, state, index);
    const value = try property_value(rt, descriptor, "value");
    assert(value != empty_value);
    return node_shared.finish_construct(made, value);
}

//
// Calls the getter a decorated private getter or accessor has after decorating, on
// `receiver` through the getter's call property, and returns what it returns.
//
pub fn private_get_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = argument(call, 0);
    const index = argument(call, 1);
    const receiver = argument(call, 2);
    assert(state != empty_value);
    assert(index != empty_value);
    assert(receiver != empty_value);
    const descriptor = try private_descriptor(rt, state, index);
    const getter = try property_value(rt, descriptor, "get");
    const result = try call_member(rt, getter, "call", &.{receiver});
    assert(result != empty_value);
    return node_shared.finish_construct(made, result);
}

//
// Calls the setter a decorated private setter or accessor has after decorating, on
// `receiver` with `value` through the setter's call property, and returns
// undefined.
//
pub fn private_set_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = argument(call, 0);
    const index = argument(call, 1);
    const receiver = argument(call, 2);
    const value = argument(call, 3);
    assert(state != empty_value);
    assert(index != empty_value);
    assert(receiver != empty_value);
    assert(value != empty_value);
    const descriptor = try private_descriptor(rt, state, index);
    const setter = try property_value(rt, descriptor, "set");
    _ = try call_member(rt, setter, "call", &.{ receiver, value });
    return node_shared.finish_construct(made, undefined_value);
}

test {
    _ = @import("node-typescript-decorators.test.zig");
}
