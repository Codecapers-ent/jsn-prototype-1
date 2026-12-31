//
// Tests node-typescript-decorators.zig: the state prepare makes and its property
// order, decorating public and private methods, getters, setters, fields, accessors
// and the class in four passes with decorators applied last first, the context and
// access objects each decorator is given and their copies, addInitializer and its
// done flag, initializer and extra initializer timing, Symbol.metadata, the private
// helpers, and the TypeErrors the JavaScript module threw, against a full runtime
// with classes, decorators and initializers made by hand.
//

const std = @import("std");
const decorators_module = @import("node-typescript-decorators.zig");
const array = @import("../array.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const attribute = property_table.attribute;
const false_value = value_module.false_value;
const null_value = value_module.null_value;
const true_value = value_module.true_value;
const undefined_value = value_module.undefined_value;

//
// Returns a string value for ASCII text.
//
fn text(rt: *Runtime, bytes: []const u8) Value {
    return node_shared.text_value(rt, bytes);
}

//
// Returns a number value.
//
fn number(value: f64) Value {
    return value_module.from_number(value);
}

//
// Returns an array holding `values` in order.
//
fn array_of(rt: *Runtime, values: []const Value) Value {
    const made = array.create_array(rt, 0);
    for (values) |value| {
        array.append(rt, made, value);
    }
    return made;
}

//
// Returns property `name` of `target`, as reading it in JavaScript does.
//
fn property(rt: *Runtime, target: Value, name: []const u8) !Value {
    return node_shared.property(rt, target, name);
}

//
// Returns element `index` of `list`, as reading it in JavaScript does.
//
fn element(rt: *Runtime, list: Value, index: u64) !Value {
    return node_shared.array_at(rt, list, index);
}

//
// Calls `callee` with `this` and `arguments` and returns what it returns.
//
fn call(rt: *Runtime, callee: Value, this: Value, arguments: []const Value) !Value {
    return function.call(rt, callee, this, arguments);
}

//
// Checks that `value` is the string `expected`.
//
fn expect_text(rt: *Runtime, value: Value, expected: []const u8) !void {
    try testing.expect(value_module.is_string(value));
    try testing.expect(string.equals_latin1(rt, value, expected));
}

//
// Checks that `value` is the number `expected`.
//
fn expect_number(value: Value, expected: f64) !void {
    try testing.expect(value_module.is_number(value));
    try testing.expectEqual(expected, value_module.to_number_unchecked(value));
}

//
// Checks that the own keys of `target` are `expected`, in property order.
//
fn expect_keys(rt: *Runtime, target: Value, expected: []const []const u8) !void {
    const keys = try object.own_property_keys(rt, target);
    try testing.expectEqual(expected.len, object.keys_of(keys).len);
    for (expected, object.keys_of(keys)) |name, key| {
        try expect_text(rt, object.key_to_value(rt, key), name);
    }
}

//
// Checks that `result` threw an error named `name` with the message `message`.
//
fn expect_thrown(
    rt: *Runtime,
    result: runtime_state.Thrown!Value,
    name: []const u8,
    message: []const u8,
) !void {
    const outcome = test_runtime.outcome_of(rt, result);
    switch (outcome) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| {
            try testing.expect(value_module.is_object(thrown));
            try expect_text(rt, try property(rt, thrown, "name"), name);
            try expect_text(rt, try property(rt, thrown, "message"), message);
        },
    }
}


//
// Checks that `result`, a call returning no value, threw an error named `name`
// with the message `message`.
//
fn expect_thrown_void(
    rt: *Runtime,
    result: runtime_state.Thrown!void,
    name: []const u8,
    message: []const u8,
) !void {
    if (result) {
        return error.TestExpectedThrow;
    } else |_| {
        const thrown = rt.pending_exception;
        rt.pending_exception = undefined_value;
        try testing.expect(value_module.is_object(thrown));
        try expect_text(rt, try property(rt, thrown, "name"), name);
        try expect_text(rt, try property(rt, thrown, "message"), message);
    }
}

//
// Makes the nine exported functions with a fresh shared state, as evaluating the
// module makes them.
//
fn make_functions(rt: *Runtime) decorators_module.DecoratorFunctions {
    const state = node_shared.make_state(rt);
    return decorators_module.create_functions(rt, state);
}

//
// The body of a class made by hand, which returns undefined.
//
fn class_body(rt: *Runtime, call_value: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = rt;
    _ = call_value;
    return undefined_value;
}

//
// Makes a class value named `name`: a plain function with a prototype object, as a
// class declaration makes, holding a fresh state in its first slot.
//
fn make_class(rt: *Runtime, name: []const u8) Value {
    const state = node_shared.make_state(rt);
    return node_shared.make_plain_function(rt, class_body, name, 0, state);
}

//
// Returns the prototype object of a class made by make_class.
//
fn prototype_of(rt: *Runtime, class_value: Value) !Value {
    return property(rt, class_value, "prototype");
}

//
// Makes a holder for a recorder: a state object with the log array given, so
// several recorders can write into one log in call order.
//
fn make_holder(rt: *Runtime, log: Value) Value {
    const holder = node_shared.make_state(rt);
    node_shared.state_set(rt, holder, "log", log);
    node_shared.state_set(rt, holder, "returnValue", undefined_value);
    node_shared.state_set(rt, holder, "extra", undefined_value);
    node_shared.state_set(rt, holder, "captured", undefined_value);
    node_shared.state_set(rt, holder, "target", undefined_value);
    return holder;
}

//
// Returns a fresh log array and a holder writing into it, through `log`.
//
fn make_log_holder(rt: *Runtime, log: *Value) Value {
    log.* = array.create_array(rt, 0);
    return make_holder(rt, log.*);
}

//
// Adds one entry to the holder's log: the label, the `this` value and each argument
// of the call, in that order.
//
fn record_log(
    rt: *Runtime,
    holder: Value,
    label: Value,
    this: Value,
    arguments: []const Value,
) !void {
    const entry = array.create_array(rt, 0);
    array.append(rt, entry, label);
    array.append(rt, entry, this);
    for (arguments) |argument_value| {
        array.append(rt, entry, argument_value);
    }
    const log = try property(rt, holder, "log");
    array.append(rt, log, entry);
}

//
// Records the call in the holder's log under the label in the function's second
// slot and returns the value in its third slot, as a decorator, an extra
// initializer or a replacement function returning a fixed value does.
//
fn record_return_body(
    rt: *Runtime,
    call_value: *const define.NativeCall,
) runtime_state.Thrown!Value {
    const holder = define.slots_of(call_value.callee)[0];
    const label = define.slots_of(call_value.callee)[1];
    try record_log(rt, holder, label, call_value.this, call_value.arguments);
    return define.slots_of(call_value.callee)[2];
}

//
// Records the call and returns its first argument plus the number in the function's
// third slot, as a field initializer transforming the field's value does.
//
fn initializer_body(
    rt: *Runtime,
    call_value: *const define.NativeCall,
) runtime_state.Thrown!Value {
    const holder = define.slots_of(call_value.callee)[0];
    const label = define.slots_of(call_value.callee)[1];
    try record_log(rt, holder, label, call_value.this, call_value.arguments);
    const value = value_module.to_number_unchecked(define.argument(call_value, 0));
    const amount = value_module.to_number_unchecked(define.slots_of(call_value.callee)[2]);
    return number(value + amount);
}

//
// Records the call and throws a TypeError, as a decorator or initializer that
// throws does.
//
fn throw_body(rt: *Runtime, call_value: *const define.NativeCall) runtime_state.Thrown!Value {
    const holder = define.slots_of(call_value.callee)[0];
    const label = define.slots_of(call_value.callee)[1];
    try record_log(rt, holder, label, call_value.this, call_value.arguments);
    return errors.throw_type_error(rt, "the recorder threw");
}

//
// Records the call, adds the holder's extra initializer through the context's
// addInitializer, keeps that addInitializer in the holder for a test to call later,
// and returns the value in the function's third slot, as a decorator that requests
// an extra initializer does.
//
fn add_extra_body(
    rt: *Runtime,
    call_value: *const define.NativeCall,
) runtime_state.Thrown!Value {
    const holder = define.slots_of(call_value.callee)[0];
    const label = define.slots_of(call_value.callee)[1];
    try record_log(rt, holder, label, call_value.this, call_value.arguments);
    const context = define.argument(call_value, 1);
    const add_initializer = try property(rt, context, "addInitializer");
    node_shared.state_set(rt, holder, "captured", add_initializer);
    const extra = try property(rt, holder, "extra");
    if (extra != undefined_value) {
        _ = try function.call(rt, add_initializer, undefined_value, &.{extra});
    }
    return define.slots_of(call_value.callee)[2];
}

//
// Records the call, changes its context's kind and its access object's has
// function, and returns undefined, as a decorator that changes its copy does.
//
fn mutate_context_body(
    rt: *Runtime,
    call_value: *const define.NativeCall,
) runtime_state.Thrown!Value {
    const holder = define.slots_of(call_value.callee)[0];
    const label = define.slots_of(call_value.callee)[1];
    try record_log(rt, holder, label, call_value.this, call_value.arguments);
    const context = define.argument(call_value, 1);
    try decorators_module.assign_named(rt, context, "kind", text(rt, "mutated"));
    const access = try property(rt, context, "access");
    try decorators_module.assign_named(rt, access, "has", undefined_value);
    return undefined_value;
}

//
// Makes a recording function with `body`, writing into `holder`'s log under
// `label` and returning `return_value`, named as a function declaration of that
// label would be.
//
fn make_recorder(
    rt: *Runtime,
    holder: Value,
    label: []const u8,
    comptime body: define.NativeBody,
    return_value: Value,
) Value {
    const made = define.create_function(rt, body, text(rt, label), 2);
    define.slots_of(made)[0] = holder;
    define.slots_of(made)[1] = text(rt, label);
    define.slots_of(made)[2] = return_value;
    return made;
}

//
// Returns how many entries the log holds.
//
fn log_length(rt: *Runtime, log: Value) !u64 {
    return node_shared.array_length(rt, log);
}

//
// Returns entry `index` of the log.
//
fn log_entry(rt: *Runtime, log: Value, index: u64) !Value {
    return element(rt, log, index);
}

//
// Checks that the log's entry labels are `expected`, in call order.
//
fn expect_log_labels(rt: *Runtime, log: Value, expected: []const []const u8) !void {
    try testing.expectEqual(@as(u64, @intCast(expected.len)), try log_length(rt, log));
    for (expected, 0..) |label, index| {
        const entry = try log_entry(rt, log, @intCast(index));
        try expect_text(rt, try element(rt, entry, 0), label);
    }
}

//
// Calls prepare with the class decorators and element decorators given and returns
// the state it makes.
//
fn prepare_state(
    rt: *Runtime,
    functions: decorators_module.DecoratorFunctions,
    class_decorators: Value,
    element_decorators: Value,
) !Value {
    return call(rt, functions.prepare, undefined_value, &.{
        class_decorators,
        element_decorators,
    });
}

//
// Returns a record of one decorated element: its kind, name and whether it is
// static, as the generated code writes it.
//
fn record_of(rt: *Runtime, kind: []const u8, name: []const u8, is_static: bool) Value {
    var static_value = false_value;
    if (is_static) {
        static_value = true_value;
    }
    return array_of(rt, &.{ text(rt, kind), text(rt, name), static_value });
}

//
// Defines `value` on `target` under `name` writable and configurable, as a class
// defines a method.
//
fn define_method_value(rt: *Runtime, target: Value, name: []const u8, value: Value) void {
    node_shared.define_data(
        rt,
        target,
        name,
        value,
        attribute.writable | attribute.configurable,
    );
}

test "the exported functions have the declarations' names, lengths and prototypes" {
    //
    // Each export is a plain function of its declaration's name and parameter
    // count, with a writable prototype object whose constructor is the function,
    // and calling one with new gives the object new makes when the body returns a
    // value that is no object, and the body's object when it returns one.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const functions = make_functions(rt);
    const made = [_]Value{
        functions.prepare,       functions.decorate,    functions.initialize,
        functions.start_instance, functions.end_instance, functions.finish_class,
        functions.private_method, functions.private_get,  functions.private_set,
        functions.superclass,    functions.check_superclass,
    };
    const names = [_][]const u8{
        "prepare", "decorate", "initialize", "startInstance", "endInstance",
        "finishClass", "privateMethod", "privateGet", "privateSet", "superclass",
        "checkSuperclass",
    };
    const lengths = [_]f64{ 2, 3, 4, 2, 2, 2, 2, 3, 4, 3, 1 };
    for (made, names, lengths) |exported, name, length| {
        try expect_text(rt, try property(rt, exported, "name"), name);
        try expect_number(try property(rt, exported, "length"), length);
        const prototype = try property(rt, exported, "prototype");
        try testing.expect(value_module.is_object(prototype));
        try testing.expectEqual(exported, try property(rt, prototype, "constructor"));
        var descriptor: object.PropertyDescriptor = .{};
        const key = define.key_of(rt, "prototype");
        try testing.expect(try object.get_own_property(rt, exported, key, &descriptor));
        try testing.expect(descriptor.fields & object.descriptor_field.writable != 0);
        try testing.expect(descriptor.fields & object.descriptor_field.enumerable == 0);
        try testing.expect(descriptor.fields & object.descriptor_field.configurable == 0);
    }
    const empty = array.create_array(rt, 0);
    const constructed = try function.construct(
        rt,
        functions.prepare,
        &.{ empty, empty },
        functions.prepare,
    );
    try testing.expect(value_module.is_object(constructed));
    try expect_keys(rt, constructed, &.{
        "classDecorators", "elementDecorators", "records", "value", "functions",
        "initializers", "extraInitializers", "staticExtraInitializers",
        "instanceExtraInitializers", "classExtraInitializers", "previous",
        "lastStatic", "lastInstance",
    });
    const state = try prepare_state(rt, functions, empty, empty);
    const initialized = try function.construct(
        rt,
        functions.start_instance,
        &.{ constructed, state },
        functions.start_instance,
    );
    try testing.expect(value_module.is_object(initialized));
    try testing.expect(initialized != constructed);
}

test "prepare makes the state in the object literal's order with mapped lists" {
    //
    // The state holds the decorators it was given, empty records, functions and
    // previous lists, an undefined value and last fields, and one empty initializer
    // list and one empty extra initializer list for each element, made by mapping
    // the element decorators so a hole in them stays a hole in the lists.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const functions = make_functions(rt);
    const class_decorators = array_of(rt, &.{text(rt, "sealed")});
    const element_decorators = array.create_array(rt, 0);
    try node_shared.array_set(rt, element_decorators, 1, array.create_array(rt, 0));
    try node_shared.array_set(rt, element_decorators, 2, array.create_array(rt, 0));
    const state = try prepare_state(rt, functions, class_decorators, element_decorators);
    try expect_keys(rt, state, &.{
        "classDecorators", "elementDecorators", "records", "value", "functions",
        "initializers", "extraInitializers", "staticExtraInitializers",
        "instanceExtraInitializers", "classExtraInitializers", "previous",
        "lastStatic", "lastInstance",
    });
    try testing.expectEqual(class_decorators, try property(rt, state, "classDecorators"));
    try testing.expectEqual(element_decorators, try property(rt, state, "elementDecorators"));
    try expect_number(try property(rt, try property(rt, state, "records"), "length"), 0);
    try testing.expectEqual(undefined_value, try property(rt, state, "value"));
    try expect_number(try property(rt, try property(rt, state, "functions"), "length"), 0);
    const initializers = try property(rt, state, "initializers");
    const extra_initializers = try property(rt, state, "extraInitializers");
    try expect_number(try property(rt, initializers, "length"), 3);
    try expect_number(try property(rt, extra_initializers, "length"), 3);
    const index_key = object.index_key(0);
    try testing.expect(!try object.has_property(rt, initializers, index_key));
    try testing.expect(!try object.has_property(rt, extra_initializers, index_key));
    const first = try element(rt, initializers, 1);
    const second = try element(rt, extra_initializers, 1);
    try testing.expect(first != second);
    try expect_number(try property(rt, first, "length"), 0);
    try testing.expectEqual(undefined_value, try property(rt, state, "lastStatic"));
    try testing.expectEqual(undefined_value, try property(rt, state, "lastInstance"));
    const prototype = try object.get_prototype_of(rt, state);
    try testing.expectEqual(runtime_state.intrinsic(rt, .object_prototype), prototype);
    try expect_thrown(
        rt,
        function.call(
            rt,
            functions.prepare,
            undefined_value,
            &.{ class_decorators, undefined_value },
        ),
        "TypeError",
        "Cannot read properties of undefined (reading 'map')",
    );
}

test "a public method is decorated last first with fresh context copies" {
    //
    // The last decorator runs first and changes its context and access copies, the
    // first decorator then sees the context as it was made, kind, name, static,
    // private, access, metadata and addInitializer in that order, with has and get
    // access functions and no set. Each decorator is called with the decorators
    // list as this and the method's current function, a returned function replaces
    // the method keeping its attributes, and addInitializer after decoration
    // throws the JavaScript module's message.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const functions = make_functions(rt);
    var log: Value = undefined_value;
    const holder = make_log_holder(rt, &log);
    const class_value = make_class(rt, "C");
    const prototype = try prototype_of(rt, class_value);
    const original = make_recorder(rt, holder, "original", record_return_body, number(1));
    define_method_value(rt, prototype, "add", original);
    const replacement = make_recorder(rt, holder, "replacement", record_return_body, number(2));
    const observer = make_recorder(rt, holder, "observer", add_extra_body, replacement);
    const mutator = make_recorder(rt, holder, "mutator", mutate_context_body, undefined_value);
    const extra = make_recorder(rt, holder, "extra", record_return_body, undefined_value);
    node_shared.state_set(rt, holder, "extra", extra);
    const decorators = array_of(rt, &.{ observer, mutator });
    const state = try prepare_state(
        rt,
        functions,
        array.create_array(rt, 0),
        array_of(rt, &.{decorators}),
    );
    const records = array_of(rt, &.{record_of(rt, "method", "add", false)});
    const decorated = try call(rt, functions.decorate, undefined_value, &.{
        class_value, state, records,
    });
    try testing.expectEqual(undefined_value, decorated);
    try expect_log_labels(rt, log, &.{ "mutator", "observer" });
    const mutator_entry = try log_entry(rt, log, 0);
    const observer_entry = try log_entry(rt, log, 1);
    try testing.expectEqual(decorators, try element(rt, mutator_entry, 1));
    try testing.expectEqual(original, try element(rt, mutator_entry, 2));
    try testing.expectEqual(original, try element(rt, observer_entry, 2));
    const context = try element(rt, observer_entry, 3);
    try expect_keys(rt, context, &.{
        "kind", "name", "static", "private", "access", "metadata", "addInitializer",
    });
    try expect_text(rt, try property(rt, context, "kind"), "method");
    try expect_text(rt, try property(rt, context, "name"), "add");
    try testing.expectEqual(false_value, try property(rt, context, "static"));
    try testing.expectEqual(false_value, try property(rt, context, "private"));
    try testing.expectEqual(undefined_value, try property(rt, context, "metadata"));
    const access = try property(rt, context, "access");
    try expect_keys(rt, access, &.{ "has", "get" });
    const has = try property(rt, access, "has");
    const get = try property(rt, access, "get");
    try expect_text(rt, try property(rt, has, "name"), "has");
    try expect_number(try property(rt, has, "length"), 1);
    try expect_text(rt, try property(rt, get, "name"), "");
    try expect_number(try property(rt, get, "length"), 1);
    const add_initializer = try property(rt, context, "addInitializer");
    try expect_text(rt, try property(rt, add_initializer, "name"), "");
    try expect_number(try property(rt, add_initializer, "length"), 1);
    try testing.expect(!try object.has_property(
        rt,
        add_initializer,
        define.key_of(rt, "prototype"),
    ));
    try testing.expectEqual(replacement, try property(rt, prototype, "add"));
    var descriptor: object.PropertyDescriptor = .{};
    const key = define.key_of(rt, "add");
    try testing.expect(try object.get_own_property(rt, prototype, key, &descriptor));
    try testing.expect(descriptor.fields & object.descriptor_field.writable != 0);
    try testing.expect(descriptor.fields & object.descriptor_field.enumerable == 0);
    try testing.expect(descriptor.fields & object.descriptor_field.configurable != 0);
    try testing.expectEqual(class_value, try property(rt, state, "value"));
    const receiver = object.create_plain_object(rt);
    _ = try call(rt, functions.start_instance, undefined_value, &.{ receiver, state });
    try expect_log_labels(rt, log, &.{ "mutator", "observer", "extra" });
    const extra_entry = try log_entry(rt, log, 2);
    try testing.expectEqual(receiver, try element(rt, extra_entry, 1));
    try testing.expectEqual(@as(u64, 2), try node_shared.array_length(rt, extra_entry));
    try expect_thrown(
        rt,
        function.call(rt, add_initializer, undefined_value, &.{extra}),
        "TypeError",
        "Cannot add initializers after decoration has completed",
    );
    try expect_thrown(
        rt,
        function.call(rt, add_initializer, undefined_value, &.{number(42)}),
        "TypeError",
        "Cannot add initializers after decoration has completed",
    );
}

test "getter, setter, field and accessor decorators replace and initialize" {
    //
    // A getter decorator is given the getter and a setter decorator the setter,
    // each with the access functions of its kind, and a returned function replaces
    // it keeping the accessor's attributes. A field decorator is given undefined
    // and its returned initializers run in decorator order on the field's value.
    // An accessor decorator is given the getter and setter together and can
    // replace both and add an initializer, which runs with the field's value.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const functions = make_functions(rt);
    var log: Value = undefined_value;
    const holder = make_log_holder(rt, &log);
    const class_value = make_class(rt, "C");
    const prototype = try prototype_of(rt, class_value);
    const old_getter = make_recorder(rt, holder, "oldGetter", record_return_body, number(10));
    const new_getter = make_recorder(rt, holder, "newGetter", record_return_body, number(11));
    object.define_accessor_with_attributes(
        rt,
        prototype,
        define.key_of(rt, "size"),
        old_getter,
        undefined_value,
        attribute.configurable,
    );
    const old_setter = make_recorder(rt, holder, "oldSetter", record_return_body, undefined_value);
    const new_setter = make_recorder(rt, holder, "newSetter", record_return_body, undefined_value);
    object.define_accessor_with_attributes(
        rt,
        prototype,
        define.key_of(rt, "label"),
        undefined_value,
        old_setter,
        attribute.configurable,
    );
    const field_init_first = make_recorder(
        rt,
        holder,
        "fieldInitFirst",
        initializer_body,
        number(1),
    );
    const field_init_second = make_recorder(
        rt,
        holder,
        "fieldInitSecond",
        initializer_body,
        number(10),
    );
    const accessor_old_get = make_recorder(
        rt,
        holder,
        "accessorOldGet",
        record_return_body,
        number(20),
    );
    const accessor_old_set = make_recorder(
        rt,
        holder,
        "accessorOldSet",
        record_return_body,
        undefined_value,
    );
    object.define_accessor_with_attributes(
        rt,
        prototype,
        define.key_of(rt, "count"),
        accessor_old_get,
        accessor_old_set,
        attribute.configurable,
    );
    const accessor_new_get = make_recorder(
        rt,
        holder,
        "accessorNewGet",
        record_return_body,
        number(21),
    );
    const accessor_init = make_recorder(rt, holder, "accessorInit", initializer_body, number(100));
    const accessor_result = object.create_plain_object(rt);
    node_shared.define_data(rt, accessor_result, "get", accessor_new_get, attribute.default_data);
    node_shared.define_data(rt, accessor_result, "init", accessor_init, attribute.default_data);
    const getter_decorator = make_recorder(
        rt,
        holder,
        "getterDecorator",
        record_return_body,
        new_getter,
    );
    const setter_decorator = make_recorder(
        rt,
        holder,
        "setterDecorator",
        record_return_body,
        new_setter,
    );
    const field_decorator_first = make_recorder(
        rt,
        holder,
        "fieldDecoratorFirst",
        record_return_body,
        field_init_first,
    );
    const field_decorator_second = make_recorder(
        rt,
        holder,
        "fieldDecoratorSecond",
        record_return_body,
        field_init_second,
    );
    const accessor_decorator = make_recorder(
        rt,
        holder,
        "accessorDecorator",
        record_return_body,
        accessor_result,
    );
    const element_decorators = array_of(rt, &.{
        array_of(rt, &.{getter_decorator}),
        array_of(rt, &.{setter_decorator}),
        array_of(rt, &.{ field_decorator_first, field_decorator_second }),
        array_of(rt, &.{accessor_decorator}),
    });
    const state = try prepare_state(rt, functions, array.create_array(rt, 0), element_decorators);
    const records = array_of(rt, &.{
        record_of(rt, "getter", "size", false),
        record_of(rt, "setter", "label", false),
        record_of(rt, "field", "factor", false),
        record_of(rt, "accessor", "count", false),
    });
    _ = try call(rt, functions.decorate, undefined_value, &.{ class_value, state, records });
    try expect_log_labels(rt, log, &.{
        "getterDecorator", "setterDecorator", "accessorDecorator",
        "fieldDecoratorSecond", "fieldDecoratorFirst",
    });
    const getter_entry = try log_entry(rt, log, 0);
    try testing.expectEqual(old_getter, try element(rt, getter_entry, 2));
    const getter_context = try element(rt, getter_entry, 3);
    try expect_keys(rt, try property(rt, getter_context, "access"), &.{ "has", "get" });
    const setter_entry = try log_entry(rt, log, 1);
    try testing.expectEqual(old_setter, try element(rt, setter_entry, 2));
    const setter_context = try element(rt, setter_entry, 3);
    try expect_keys(rt, try property(rt, setter_context, "access"), &.{ "has", "set" });
    const accessor_entry = try log_entry(rt, log, 2);
    const pair = try element(rt, accessor_entry, 2);
    try expect_keys(rt, pair, &.{ "get", "set" });
    try testing.expectEqual(accessor_old_get, try property(rt, pair, "get"));
    try testing.expectEqual(accessor_old_set, try property(rt, pair, "set"));
    const accessor_context = try element(rt, accessor_entry, 3);
    try expect_keys(rt, try property(rt, accessor_context, "access"), &.{ "has", "get", "set" });
    const field_entry = try log_entry(rt, log, 3);
    try testing.expectEqual(undefined_value, try element(rt, field_entry, 2));
    const field_context = try element(rt, field_entry, 3);
    try expect_keys(rt, try property(rt, field_context, "access"), &.{ "has", "get", "set" });
    var descriptor: object.PropertyDescriptor = .{};
    try testing.expect(try object.get_own_property(
        rt,
        prototype,
        define.key_of(rt, "size"),
        &descriptor,
    ));
    try testing.expectEqual(new_getter, descriptor.getter);
    try testing.expectEqual(undefined_value, descriptor.setter);
    try testing.expect(try object.get_own_property(
        rt,
        prototype,
        define.key_of(rt, "label"),
        &descriptor,
    ));
    try testing.expectEqual(undefined_value, descriptor.getter);
    try testing.expectEqual(new_setter, descriptor.setter);
    try testing.expect(try object.get_own_property(
        rt,
        prototype,
        define.key_of(rt, "count"),
        &descriptor,
    ));
    try testing.expectEqual(accessor_new_get, descriptor.getter);
    try testing.expectEqual(accessor_old_set, descriptor.setter);
    const receiver = object.create_plain_object(rt);
    const field_value = try call(rt, functions.initialize, undefined_value, &.{
        receiver, state, number(2), number(3),
    });
    try expect_number(field_value, 14);
    const accessor_value = try call(rt, functions.initialize, undefined_value, &.{
        receiver, state, number(3), number(5),
    });
    try expect_number(accessor_value, 105);
    try expect_log_labels(rt, log, &.{
        "getterDecorator", "setterDecorator", "accessorDecorator",
        "fieldDecoratorSecond", "fieldDecoratorFirst",
        "fieldInitFirst", "fieldInitSecond", "accessorInit",
    });
    const init_entry = try log_entry(rt, log, 5);
    try testing.expectEqual(receiver, try element(rt, init_entry, 1));
    try expect_number(try element(rt, init_entry, 2), 3);
}

test "the four passes, previous fields and extra initializer timing" {
    //
    // Static methods and accessors are decorated first, then instance ones, then
    // static fields and instance fields, whatever order the records are in. The
    // static methods' extra initializers run at the end of decorate on the class,
    // the instance methods' at startInstance, a field's extra initializers when
    // the next field of its staticness is initialized or at the end, and the
    // class's last at finishClass.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const functions = make_functions(rt);
    var log: Value = undefined_value;
    const holder = make_log_holder(rt, &log);
    const class_value = make_class(rt, "C");
    const prototype = try prototype_of(rt, class_value);
    const method = make_recorder(rt, holder, "method", record_return_body, undefined_value);
    define_method_value(rt, class_value, "sm", method);
    define_method_value(rt, prototype, "im", method);
    object.define_accessor_with_attributes(
        rt,
        prototype,
        define.key_of(rt, "ia"),
        method,
        method,
        attribute.configurable,
    );
    object.define_accessor_with_attributes(
        rt,
        class_value,
        define.key_of(rt, "sa"),
        method,
        method,
        attribute.configurable,
    );
    const labels = [_][]const u8{
        "instanceField", "staticMethod", "instanceMethod",
        "staticField", "instanceAccessor", "staticAccessor",
    };
    const element_decorators = array.create_array(rt, 0);
    for (labels) |label| {
        const extra_holder = make_holder(rt, log);
        const extra_label = try std.mem.concat(
            testing.allocator,
            u8,
            &.{ label, "Extra" },
        );
        defer testing.allocator.free(extra_label);
        const extra = make_recorder(
            rt,
            extra_holder,
            extra_label,
            record_return_body,
            undefined_value,
        );
        node_shared.state_set(rt, extra_holder, "extra", extra);
        const decorator = make_recorder(rt, extra_holder, label, add_extra_body, undefined_value);
        array.append(rt, element_decorators, array_of(rt, &.{decorator}));
    }
    const class_extra_holder = make_holder(rt, log);
    const class_extra = make_recorder(
        rt,
        class_extra_holder,
        "classExtra",
        record_return_body,
        undefined_value,
    );
    node_shared.state_set(rt, class_extra_holder, "extra", class_extra);
    const class_decorator = make_recorder(
        rt,
        class_extra_holder,
        "classDecorator",
        add_extra_body,
        undefined_value,
    );
    const state = try prepare_state(
        rt,
        functions,
        array_of(rt, &.{class_decorator}),
        element_decorators,
    );
    const records = array_of(rt, &.{
        record_of(rt, "field", "f", false),
        record_of(rt, "method", "sm", true),
        record_of(rt, "method", "im", false),
        record_of(rt, "field", "sf", true),
        record_of(rt, "accessor", "ia", false),
        record_of(rt, "accessor", "sa", true),
    });
    _ = try call(rt, functions.decorate, undefined_value, &.{ class_value, state, records });
    try expect_log_labels(rt, log, &.{
        "staticMethod", "staticAccessor", "instanceMethod", "instanceAccessor",
        "staticField", "instanceField", "classDecorator", "staticMethodExtra",
    });
    const previous = try property(rt, state, "previous");
    try testing.expectEqual(undefined_value, try element(rt, previous, 0));
    try testing.expectEqual(undefined_value, try element(rt, previous, 3));
    try expect_number(try element(rt, previous, 4), 0);
    try expect_number(try element(rt, previous, 5), 3);
    try expect_number(try property(rt, state, "lastStatic"), 5);
    try expect_number(try property(rt, state, "lastInstance"), 4);
    const static_value = try call(rt, functions.initialize, undefined_value, &.{
        class_value, state, number(3), number(7),
    });
    try expect_number(static_value, 7);
    _ = try call(rt, functions.finish_class, undefined_value, &.{ class_value, state });
    const receiver = object.create_plain_object(rt);
    _ = try call(rt, functions.start_instance, undefined_value, &.{ receiver, state });
    _ = try call(rt, functions.initialize, undefined_value, &.{
        receiver, state, number(0), number(1),
    });
    _ = try call(rt, functions.initialize, undefined_value, &.{
        receiver, state, number(4), number(2),
    });
    _ = try call(rt, functions.end_instance, undefined_value, &.{ receiver, state });
    try expect_log_labels(rt, log, &.{
        "staticMethod", "staticAccessor", "instanceMethod", "instanceAccessor",
        "staticField", "instanceField", "classDecorator", "staticMethodExtra",
        "staticAccessorExtra", "classExtra", "instanceMethodExtra",
        "instanceFieldExtra", "instanceAccessorExtra",
    });
    const finish_entry = try log_entry(rt, log, 8);
    try testing.expectEqual(class_value, try element(rt, finish_entry, 1));
    const start_entry = try log_entry(rt, log, 10);
    try testing.expectEqual(receiver, try element(rt, start_entry, 1));
}

test "a class decorator can replace the class" {
    //
    // The class decorators run after the elements, last first, given the class and
    // a context of kind, name, metadata and addInitializer with no static, private
    // or access. A returned function becomes the state's value, the static
    // methods' extra initializers run on it, and the class's extra initializers
    // run on it at finishClass.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const functions = make_functions(rt);
    var log: Value = undefined_value;
    const holder = make_log_holder(rt, &log);
    const class_value = make_class(rt, "Original");
    const replacement = make_class(rt, "Replacement");
    const method = make_recorder(rt, holder, "method", record_return_body, undefined_value);
    define_method_value(rt, class_value, "sm", method);
    const static_holder = make_holder(rt, log);
    const static_extra = make_recorder(
        rt,
        static_holder,
        "staticExtra",
        record_return_body,
        undefined_value,
    );
    node_shared.state_set(rt, static_holder, "extra", static_extra);
    const static_decorator = make_recorder(
        rt,
        static_holder,
        "staticDecorator",
        add_extra_body,
        undefined_value,
    );
    const class_holder = make_holder(rt, log);
    const class_extra = make_recorder(
        rt,
        class_holder,
        "classExtra",
        record_return_body,
        undefined_value,
    );
    node_shared.state_set(rt, class_holder, "extra", class_extra);
    const replacer = make_recorder(rt, class_holder, "replacer", add_extra_body, replacement);
    const observer = make_recorder(rt, holder, "observer", record_return_body, undefined_value);
    const state = try prepare_state(
        rt,
        functions,
        array_of(rt, &.{ observer, replacer }),
        array_of(rt, &.{array_of(rt, &.{static_decorator})}),
    );
    const records = array_of(rt, &.{record_of(rt, "method", "sm", true)});
    _ = try call(rt, functions.decorate, undefined_value, &.{ class_value, state, records });
    try expect_log_labels(rt, log, &.{
        "staticDecorator", "replacer", "observer", "staticExtra",
    });
    const replacer_entry = try log_entry(rt, log, 1);
    try testing.expectEqual(class_value, try element(rt, replacer_entry, 2));
    const context = try element(rt, replacer_entry, 3);
    try expect_keys(rt, context, &.{ "kind", "name", "metadata", "addInitializer" });
    try expect_text(rt, try property(rt, context, "kind"), "class");
    try expect_text(rt, try property(rt, context, "name"), "Original");
    try testing.expectEqual(undefined_value, try property(rt, context, "metadata"));
    const observer_entry = try log_entry(rt, log, 2);
    try testing.expectEqual(replacement, try element(rt, observer_entry, 2));
    try testing.expectEqual(replacement, try property(rt, state, "value"));
    const static_entry = try log_entry(rt, log, 3);
    try testing.expectEqual(replacement, try element(rt, static_entry, 1));
    _ = try call(rt, functions.finish_class, undefined_value, &.{ class_value, state });
    try expect_log_labels(rt, log, &.{
        "staticDecorator", "replacer", "observer", "staticExtra", "classExtra",
    });
    const class_entry = try log_entry(rt, log, 4);
    try testing.expectEqual(replacement, try element(rt, class_entry, 1));
}

//
// Decorates one element of `kind` named x on a fresh class with one decorator
// returning `result`, and returns what decorate did, for the invalid result tests.
//
fn decorate_one_result(
    rt: *Runtime,
    functions: decorators_module.DecoratorFunctions,
    kind: []const u8,
    result: Value,
) runtime_state.Thrown!Value {
    var log: Value = undefined_value;
    const holder = make_log_holder(rt, &log);
    const class_value = make_class(rt, "C");
    const prototype = try prototype_of(rt, class_value);
    const method = make_recorder(rt, holder, "method", record_return_body, undefined_value);
    if (std.mem.eql(u8, kind, "method") or std.mem.eql(u8, kind, "field")) {
        define_method_value(rt, prototype, "x", method);
    } else {
        object.define_accessor_with_attributes(
            rt,
            prototype,
            define.key_of(rt, "x"),
            method,
            method,
            attribute.configurable,
        );
    }
    const decorator = make_recorder(rt, holder, "decorator", record_return_body, result);
    const state = try prepare_state(
        rt,
        functions,
        array.create_array(rt, 0),
        array_of(rt, &.{array_of(rt, &.{decorator})}),
    );
    const records = array_of(rt, &.{record_of(rt, kind, "x", false)});
    return function.call(rt, functions.decorate, undefined_value, &.{
        class_value, state, records,
    });
}

test "invalid decorator results throw the JavaScript module's TypeErrors" {
    //
    // A method, getter, setter, field or class decorator returning a value that is
    // neither undefined nor a function throws Function expected, an accessor
    // decorator returning a value that is neither undefined nor an object, a
    // function included, throws Object expected, and an accessor result holding a
    // get, set or init that is neither undefined nor a function throws Function
    // expected. addInitializer given a value that is no function throws Function
    // expected while decoration is still running.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const functions = make_functions(rt);
    try expect_thrown(
        rt,
        decorate_one_result(rt, functions, "method", number(42)),
        "TypeError",
        "Function expected",
    );
    try expect_thrown(
        rt,
        decorate_one_result(rt, functions, "getter", text(rt, "x")),
        "TypeError",
        "Function expected",
    );
    try expect_thrown(
        rt,
        decorate_one_result(rt, functions, "setter", null_value),
        "TypeError",
        "Function expected",
    );
    try expect_thrown(
        rt,
        decorate_one_result(rt, functions, "field", true_value),
        "TypeError",
        "Function expected",
    );
    try expect_thrown(
        rt,
        decorate_one_result(rt, functions, "accessor", number(42)),
        "TypeError",
        "Object expected",
    );
    try expect_thrown(
        rt,
        decorate_one_result(rt, functions, "accessor", null_value),
        "TypeError",
        "Object expected",
    );
    var log: Value = undefined_value;
    const holder = make_log_holder(rt, &log);
    const function_result = make_recorder(
        rt,
        holder,
        "functionResult",
        record_return_body,
        undefined_value,
    );
    try expect_thrown(
        rt,
        decorate_one_result(rt, functions, "accessor", function_result),
        "TypeError",
        "Object expected",
    );
    const bad_get = object.create_plain_object(rt);
    node_shared.define_data(rt, bad_get, "get", number(42), attribute.default_data);
    try expect_thrown(
        rt,
        decorate_one_result(rt, functions, "accessor", bad_get),
        "TypeError",
        "Function expected",
    );
    const bad_set = object.create_plain_object(rt);
    node_shared.define_data(rt, bad_set, "set", number(42), attribute.default_data);
    try expect_thrown(
        rt,
        decorate_one_result(rt, functions, "accessor", bad_set),
        "TypeError",
        "Function expected",
    );
    const bad_init = object.create_plain_object(rt);
    node_shared.define_data(rt, bad_init, "init", number(42), attribute.default_data);
    try expect_thrown(
        rt,
        decorate_one_result(rt, functions, "accessor", bad_init),
        "TypeError",
        "Function expected",
    );
    const empty_result = object.create_plain_object(rt);
    _ = try decorate_one_result(rt, functions, "accessor", empty_result);
    _ = try decorate_one_result(rt, functions, "method", undefined_value);
    const class_value = make_class(rt, "C");
    const bad_class_decorator = make_recorder(
        rt,
        holder,
        "badClassDecorator",
        record_return_body,
        number(42),
    );
    const class_state = try prepare_state(
        rt,
        functions,
        array_of(rt, &.{bad_class_decorator}),
        array.create_array(rt, 0),
    );
    try expect_thrown(
        rt,
        function.call(rt, functions.decorate, undefined_value, &.{
            class_value, class_state, array.create_array(rt, 0),
        }),
        "TypeError",
        "Function expected",
    );
}

test "a decorator that throws leaves addInitializer able to add" {
    //
    // The done flag is set only when applying the decorators finishes, so when a
    // decorator throws after adding an extra initializer, the addInitializer it
    // kept still adds another, the decorators before it do not run, and the state's
    // value stays undefined.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const functions = make_functions(rt);
    var log: Value = undefined_value;
    const holder = make_log_holder(rt, &log);
    const class_value = make_class(rt, "C");
    const prototype = try prototype_of(rt, class_value);
    const method = make_recorder(rt, holder, "method", record_return_body, undefined_value);
    define_method_value(rt, prototype, "im", method);
    const extra_holder = make_holder(rt, log);
    const first_extra = make_recorder(
        rt,
        extra_holder,
        "firstExtra",
        record_return_body,
        undefined_value,
    );
    node_shared.state_set(rt, extra_holder, "extra", first_extra);
    const thrower = make_recorder(
        rt,
        extra_holder,
        "thrower",
        add_extra_throw_body,
        undefined_value,
    );
    const observer = make_recorder(rt, holder, "observer", record_return_body, undefined_value);
    const state = try prepare_state(
        rt,
        functions,
        array.create_array(rt, 0),
        array_of(rt, &.{array_of(rt, &.{ observer, thrower })}),
    );
    const records = array_of(rt, &.{record_of(rt, "method", "im", false)});
    try expect_thrown(
        rt,
        function.call(rt, functions.decorate, undefined_value, &.{ class_value, state, records }),
        "TypeError",
        "the recorder threw",
    );
    const captured = try property(rt, extra_holder, "captured");
    const second_extra = make_recorder(
        rt,
        holder,
        "secondExtra",
        record_return_body,
        undefined_value,
    );
    const added = try call(rt, captured, undefined_value, &.{second_extra});
    try testing.expectEqual(undefined_value, added);
    try expect_thrown(
        rt,
        function.call(rt, captured, undefined_value, &.{number(42)}),
        "TypeError",
        "Function expected",
    );
    const receiver = object.create_plain_object(rt);
    _ = try call(rt, functions.start_instance, undefined_value, &.{ receiver, state });
    try expect_log_labels(rt, log, &.{ "thrower", "firstExtra", "secondExtra" });
    try testing.expectEqual(undefined_value, try property(rt, state, "value"));
}

//
// Records the call, adds the holder's extra initializer through the context's
// addInitializer, keeps that addInitializer in the holder, and throws, as a
// decorator that requests an extra initializer and then throws does.
//
fn add_extra_throw_body(
    rt: *Runtime,
    call_value: *const define.NativeCall,
) runtime_state.Thrown!Value {
    const holder = define.slots_of(call_value.callee)[0];
    const label = define.slots_of(call_value.callee)[1];
    try record_log(rt, holder, label, call_value.this, call_value.arguments);
    const context = define.argument(call_value, 1);
    const add_initializer = try property(rt, context, "addInitializer");
    node_shared.state_set(rt, holder, "captured", add_initializer);
    const extra = try property(rt, holder, "extra");
    _ = try function.call(rt, add_initializer, undefined_value, &.{extra});
    return errors.throw_type_error(rt, "the recorder threw");
}

test "private elements keep their functions in the state" {
    //
    // A private method, getter, setter and accessor are decorated from the
    // functions in their records, named for the element with get or set before the
    // name, with the record's has, get and set functions as the context's access.
    // The descriptor each leaves in the state's functions is what privateMethod
    // returns and privateGet and privateSet call on the receiver, and a private
    // field leaves an empty descriptor there.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const functions = make_functions(rt);
    var log: Value = undefined_value;
    const holder = make_log_holder(rt, &log);
    const class_value = make_class(rt, "C");
    const has = make_recorder(rt, holder, "has", record_return_body, true_value);
    const get = make_recorder(rt, holder, "get", record_return_body, number(1));
    const set = make_recorder(rt, holder, "set", record_return_body, undefined_value);
    const method = make_recorder(rt, holder, "method", record_return_body, number(2));
    const method_replacement = make_recorder(
        rt,
        holder,
        "methodReplacement",
        record_return_body,
        number(3),
    );
    const getter = make_recorder(rt, holder, "getter", record_return_body, number(4));
    const setter = make_recorder(rt, holder, "setter", record_return_body, undefined_value);
    const accessor_get = make_recorder(rt, holder, "accessorGet", record_return_body, number(5));
    const accessor_set = make_recorder(
        rt,
        holder,
        "accessorSet",
        record_return_body,
        undefined_value,
    );
    const accessor_replacement_get = make_recorder(
        rt,
        holder,
        "accessorReplacementGet",
        record_return_body,
        number(6),
    );
    const accessor_result = object.create_plain_object(rt);
    node_shared.define_data(
        rt,
        accessor_result,
        "get",
        accessor_replacement_get,
        attribute.default_data,
    );
    const field_init = make_recorder(rt, holder, "fieldInit", initializer_body, number(10));
    const decorators = [_]Value{
        make_recorder(rt, holder, "methodDecorator", record_return_body, method_replacement),
        make_recorder(rt, holder, "getterDecorator", record_return_body, undefined_value),
        make_recorder(rt, holder, "setterDecorator", record_return_body, undefined_value),
        make_recorder(rt, holder, "accessorDecorator", record_return_body, accessor_result),
        make_recorder(rt, holder, "fieldDecorator", record_return_body, field_init),
    };
    const element_decorators = array.create_array(rt, 0);
    for (decorators) |decorator| {
        array.append(rt, element_decorators, array_of(rt, &.{decorator}));
    }
    const state = try prepare_state(rt, functions, array.create_array(rt, 0), element_decorators);
    const records = array_of(rt, &.{
        array_of(rt, &.{
            text(rt, "method"), text(rt, "#m"), false_value, has, get, null_value, method,
        }),
        array_of(rt, &.{
            text(rt, "getter"), text(rt, "#g"), false_value, has, get, null_value, getter,
        }),
        array_of(rt, &.{
            text(rt, "setter"), text(rt, "#s"), false_value, has, null_value, set, setter,
        }),
        array_of(rt, &.{
            text(rt, "accessor"), text(rt, "#a"), false_value, has, get, set,
            accessor_get, accessor_set,
        }),
        array_of(rt, &.{
            text(rt, "field"), text(rt, "#f"), false_value, has, get, set,
        }),
    });
    _ = try call(rt, functions.decorate, undefined_value, &.{ class_value, state, records });
    try expect_text(rt, try property(rt, method, "name"), "#m");
    try expect_text(rt, try property(rt, getter, "name"), "get #g");
    try expect_text(rt, try property(rt, setter, "name"), "set #s");
    try expect_text(rt, try property(rt, accessor_get, "name"), "get #a");
    try expect_text(rt, try property(rt, accessor_set, "name"), "set #a");
    const method_entry = try log_entry(rt, log, 0);
    const context = try element(rt, method_entry, 3);
    try testing.expectEqual(true_value, try property(rt, context, "private"));
    try expect_text(rt, try property(rt, context, "name"), "#m");
    const access = try property(rt, context, "access");
    try expect_keys(rt, access, &.{ "has", "get" });
    try testing.expectEqual(has, try property(rt, access, "has"));
    try testing.expectEqual(get, try property(rt, access, "get"));
    const setter_entry = try log_entry(rt, log, 2);
    const setter_access = try property(rt, try element(rt, setter_entry, 3), "access");
    try expect_keys(rt, setter_access, &.{ "has", "set" });
    try testing.expectEqual(set, try property(rt, setter_access, "set"));
    const state_functions = try property(rt, state, "functions");
    try expect_keys(rt, try element(rt, state_functions, 0), &.{"value"});
    try expect_keys(rt, try element(rt, state_functions, 1), &.{"get"});
    try expect_keys(rt, try element(rt, state_functions, 2), &.{"set"});
    try expect_keys(rt, try element(rt, state_functions, 3), &.{ "get", "set" });
    try expect_keys(rt, try element(rt, state_functions, 4), &.{});
    const returned = try call(rt, functions.private_method, undefined_value, &.{
        state, number(0),
    });
    try testing.expectEqual(method_replacement, returned);
    const receiver = object.create_plain_object(rt);
    const gotten = try call(rt, functions.private_get, undefined_value, &.{
        state, number(1), receiver,
    });
    try expect_number(gotten, 4);
    const set_result = try call(rt, functions.private_set, undefined_value, &.{
        state, number(2), receiver, number(9),
    });
    try testing.expectEqual(undefined_value, set_result);
    const accessor_gotten = try call(rt, functions.private_get, undefined_value, &.{
        state, number(3), receiver,
    });
    try expect_number(accessor_gotten, 6);
    _ = try call(rt, functions.private_set, undefined_value, &.{
        state, number(3), receiver, number(8),
    });
    const field_value = try call(rt, functions.initialize, undefined_value, &.{
        receiver, state, number(4), number(1),
    });
    try expect_number(field_value, 11);
    try expect_log_labels(rt, log, &.{
        "methodDecorator", "getterDecorator", "setterDecorator",
        "accessorDecorator", "fieldDecorator", "getter", "setter",
        "accessorReplacementGet", "accessorSet", "fieldInit",
    });
    const getter_call = try log_entry(rt, log, 5);
    try testing.expectEqual(receiver, try element(rt, getter_call, 1));
    const setter_call = try log_entry(rt, log, 6);
    try expect_number(try element(rt, setter_call, 2), 9);
}

test "public access reads, writes and tests by name" {
    //
    // The access object of a public field has, gets and sets the element by name
    // on the object it is given, in the prototype chain for has and get, as an
    // assignment in strict code for set, and throws the errors a property read, an
    // assignment and the in operator throw for a target they cannot work on.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const access = try decorators_module.public_access(rt, text(rt, "field"), text(rt, "count"));
    try expect_keys(rt, access, &.{ "has", "get", "set" });
    const has = try property(rt, access, "has");
    const get = try property(rt, access, "get");
    const set = try property(rt, access, "set");
    try expect_text(rt, try property(rt, set, "name"), "");
    try expect_number(try property(rt, set, "length"), 2);
    const parent = object.create_plain_object(rt);
    node_shared.define_data(rt, parent, "count", number(3), attribute.default_data);
    const target = object.create_object(rt, parent);
    try testing.expectEqual(true_value, try call(rt, has, undefined_value, &.{target}));
    try expect_number(try call(rt, get, undefined_value, &.{target}), 3);
    const assigned = try call(rt, set, undefined_value, &.{ target, number(4) });
    try testing.expectEqual(undefined_value, assigned);
    try expect_number(try property(rt, target, "count"), 4);
    try expect_number(try property(rt, parent, "count"), 3);
    const empty = object.create_plain_object(rt);
    try testing.expectEqual(false_value, try call(rt, has, undefined_value, &.{empty}));
    try testing.expectEqual(undefined_value, try call(rt, get, undefined_value, &.{empty}));
    try expect_thrown(
        rt,
        function.call(rt, has, undefined_value, &.{number(42)}),
        "TypeError",
        "Cannot use 'in' operator to search for 'count' in 42",
    );
    try expect_thrown(
        rt,
        function.call(rt, get, undefined_value, &.{null_value}),
        "TypeError",
        "Cannot read properties of null (reading 'count')",
    );
    try expect_thrown(
        rt,
        function.call(rt, set, undefined_value, &.{ undefined_value, number(1) }),
        "TypeError",
        "Cannot set properties of undefined (setting 'count')",
    );
    const frozen = object.create_plain_object(rt);
    node_shared.define_data(rt, frozen, "count", number(1), attribute.configurable);
    try expect_thrown(
        rt,
        function.call(rt, set, undefined_value, &.{ frozen, number(2) }),
        "TypeError",
        "Cannot assign to read only property 'count' of object '#<Object>'",
    );
    const setter_access = try decorators_module.public_access(
        rt,
        text(rt, "setter"),
        text(rt, "count"),
    );
    try expect_keys(rt, setter_access, &.{ "has", "set" });
    const method_access = try decorators_module.public_access(
        rt,
        text(rt, "method"),
        text(rt, "count"),
    );
    try expect_keys(rt, method_access, &.{ "has", "get" });
}

test "a missing public element is defined with default attributes" {
    //
    // When the prototype holds no property of the element's name, the descriptor
    // starts empty, so defining the decorated method back gives it the attributes
    // Object.defineProperty gives a new property from a descriptor of a value
    // alone: not writable, not enumerable and not configurable. A public field is
    // defined nowhere by decorate.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const functions = make_functions(rt);
    var log: Value = undefined_value;
    const holder = make_log_holder(rt, &log);
    const class_value = make_class(rt, "C");
    const prototype = try prototype_of(rt, class_value);
    const replacement = make_recorder(
        rt,
        holder,
        "replacement",
        record_return_body,
        undefined_value,
    );
    const decorator = make_recorder(rt, holder, "decorator", record_return_body, replacement);
    const field_decorator = make_recorder(
        rt,
        holder,
        "fieldDecorator",
        record_return_body,
        undefined_value,
    );
    const state = try prepare_state(
        rt,
        functions,
        array.create_array(rt, 0),
        array_of(rt, &.{
            array_of(rt, &.{decorator}),
            array_of(rt, &.{field_decorator}),
        }),
    );
    const records = array_of(rt, &.{
        record_of(rt, "method", "missing", false),
        record_of(rt, "field", "factor", false),
    });
    _ = try call(rt, functions.decorate, undefined_value, &.{ class_value, state, records });
    const entry = try log_entry(rt, log, 0);
    try testing.expectEqual(undefined_value, try element(rt, entry, 2));
    var descriptor: object.PropertyDescriptor = .{};
    try testing.expect(try object.get_own_property(
        rt,
        prototype,
        define.key_of(rt, "missing"),
        &descriptor,
    ));
    try testing.expectEqual(replacement, descriptor.value);
    try testing.expect(descriptor.fields & object.descriptor_field.writable == 0);
    try testing.expect(descriptor.fields & object.descriptor_field.enumerable == 0);
    try testing.expect(descriptor.fields & object.descriptor_field.configurable == 0);
    try testing.expect(!try object.has_property(rt, prototype, define.key_of(rt, "factor")));
    try testing.expect(!try object.has_property(rt, class_value, define.key_of(rt, "factor")));
}

test "metadata is undefined while Symbol.metadata does not exist" {
    //
    // The runtime gives Symbol no metadata property, so contexts hold undefined
    // metadata and decorate defines no metadata on the class, for a base class and
    // for a class whose prototype is another class alike.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const functions = make_functions(rt);
    const symbol_constructor = test_runtime.lookup(rt, "Symbol");
    try testing.expectEqual(undefined_value, try property(rt, symbol_constructor, "metadata"));
    const parent = make_class(rt, "Parent");
    const class_value = make_class(rt, "C");
    _ = try object.set_prototype_of(rt, class_value, parent);
    const state = try prepare_state(
        rt,
        functions,
        array.create_array(rt, 0),
        array.create_array(rt, 0),
    );
    _ = try call(rt, functions.decorate, undefined_value, &.{
        class_value, state, array.create_array(rt, 0),
    });
    try testing.expectEqual(class_value, try property(rt, state, "value"));
    const metadata = try decorators_module.metadata_for(rt, parent);
    try testing.expectEqual(undefined_value, metadata);
    const null_metadata = try decorators_module.metadata_for(rt, null_value);
    try testing.expectEqual(undefined_value, null_metadata);
}

test "metadata inherits from the base class when Symbol.metadata exists" {
    //
    // With Symbol.metadata set to a symbol, a class's metadata is a new object
    // whose prototype is its base class's metadata, the same object in every
    // context of the class, defined on the class a class decorator replaced the
    // class with, enumerable, writable and configurable. A base class's metadata
    // has a null prototype.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const functions = make_functions(rt);
    var log: Value = undefined_value;
    const holder = make_log_holder(rt, &log);
    const symbol_constructor = test_runtime.lookup(rt, "Symbol");
    const metadata_key = try call(
        rt,
        symbol_constructor,
        undefined_value,
        &.{text(rt, "metadata")},
    );
    try testing.expect(value_module.is_symbol(metadata_key));
    try decorators_module.assign_named(rt, symbol_constructor, "metadata", metadata_key);
    const parent = make_class(rt, "Parent");
    const parent_metadata = object.create_plain_object(rt);
    node_shared.define_data(rt, parent_metadata, "inherited", number(1), attribute.default_data);
    var parent_descriptor = object.data_descriptor(parent_metadata, attribute.default_data);
    try object.define_property_or_throw(rt, parent, metadata_key, &parent_descriptor);
    const class_value = make_class(rt, "C");
    _ = try object.set_prototype_of(rt, class_value, parent);
    const prototype = try prototype_of(rt, class_value);
    const method = make_recorder(rt, holder, "method", record_return_body, undefined_value);
    define_method_value(rt, prototype, "im", method);
    const element_decorator = make_recorder(
        rt,
        holder,
        "elementDecorator",
        record_return_body,
        undefined_value,
    );
    const replacement = make_class(rt, "Replacement");
    const class_decorator = make_recorder(
        rt,
        holder,
        "classDecorator",
        record_return_body,
        replacement,
    );
    const state = try prepare_state(
        rt,
        functions,
        array_of(rt, &.{class_decorator}),
        array_of(rt, &.{array_of(rt, &.{element_decorator})}),
    );
    const records = array_of(rt, &.{record_of(rt, "method", "im", false)});
    _ = try call(rt, functions.decorate, undefined_value, &.{ class_value, state, records });
    const element_context = try element(rt, try log_entry(rt, log, 0), 3);
    const class_context = try element(rt, try log_entry(rt, log, 1), 3);
    const metadata = try property(rt, element_context, "metadata");
    try testing.expect(value_module.is_object(metadata));
    try testing.expectEqual(metadata, try property(rt, class_context, "metadata"));
    try testing.expectEqual(parent_metadata, try object.get_prototype_of(rt, metadata));
    try expect_number(try property(rt, metadata, "inherited"), 1);
    try testing.expectEqual(replacement, try property(rt, state, "value"));
    var descriptor: object.PropertyDescriptor = .{};
    try testing.expect(!try object.get_own_property(rt, class_value, metadata_key, &descriptor));
    try testing.expect(try object.get_own_property(rt, replacement, metadata_key, &descriptor));
    try testing.expectEqual(metadata, descriptor.value);
    try testing.expect(descriptor.fields & object.descriptor_field.writable != 0);
    try testing.expect(descriptor.fields & object.descriptor_field.enumerable != 0);
    try testing.expect(descriptor.fields & object.descriptor_field.configurable != 0);
    const base_metadata = try decorators_module.metadata_for(rt, null_value);
    try testing.expect(value_module.is_object(base_metadata));
    try testing.expectEqual(null_value, try object.get_prototype_of(rt, base_metadata));
    const orphan_metadata = try decorators_module.metadata_for(rt, undefined_value);
    try testing.expectEqual(null_value, try object.get_prototype_of(rt, orphan_metadata));
    const function_metadata = try decorators_module.metadata_for(
        rt,
        runtime_state.intrinsic(rt, .function_prototype),
    );
    try testing.expectEqual(null_value, try object.get_prototype_of(rt, function_metadata));
    const primitive_parent = object.create_plain_object(rt);
    var primitive_descriptor = object.data_descriptor(number(42), attribute.default_data);
    try object.define_property_or_throw(rt, primitive_parent, metadata_key, &primitive_descriptor);
    try expect_thrown(
        rt,
        decorators_module.metadata_for(rt, primitive_parent),
        "TypeError",
        "Object prototype may only be an Object or null: 42",
    );
}

test "metadata stays undefined for a replaced or deleted Symbol" {
    //
    // A global Symbol that is no function, or a function whose metadata property
    // is falsy, gives no metadata, and deleting the global Symbol gives none
    // either, as the typeof check in the JavaScript module answered.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const global = runtime_state.intrinsic(rt, .global_object);
    const symbol_key = define.key_of(rt, "Symbol");
    const original = try property(rt, global, "Symbol");
    try object.set_property(rt, global, symbol_key, object.create_plain_object(rt));
    try testing.expectEqual(
        undefined_value,
        try decorators_module.metadata_for(rt, null_value),
    );
    var log: Value = undefined_value;
    const holder = make_log_holder(rt, &log);
    const fake_symbol = make_recorder(
        rt,
        holder,
        "fakeSymbol",
        record_return_body,
        undefined_value,
    );
    node_shared.define_data(rt, fake_symbol, "metadata", false_value, attribute.default_data);
    try object.set_property(rt, global, symbol_key, fake_symbol);
    try testing.expectEqual(
        undefined_value,
        try decorators_module.metadata_for(rt, null_value),
    );
    try object.set_property(rt, global, symbol_key, original);
    try testing.expect(try object.delete(rt, global, symbol_key));
    try testing.expectEqual(
        undefined_value,
        try decorators_module.metadata_for(rt, null_value),
    );
}

test "the instance and class helpers do no work when there is none" {
    //
    // startInstance, endInstance and finishClass return undefined when no extra
    // initializers were added and no decorated field or accessor was seen, and
    // initialize with no initializers returns the value it was given. Reading a
    // private element that was never decorated throws, and initializing from a
    // list that is no iterable throws.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const functions = make_functions(rt);
    const class_value = make_class(rt, "C");
    const state = try prepare_state(
        rt,
        functions,
        array.create_array(rt, 0),
        array_of(rt, &.{array.create_array(rt, 0)}),
    );
    const records = array_of(rt, &.{record_of(rt, "field", "f", false)});
    _ = try call(rt, functions.decorate, undefined_value, &.{ class_value, state, records });
    const receiver = object.create_plain_object(rt);
    try testing.expectEqual(
        undefined_value,
        try call(rt, functions.start_instance, undefined_value, &.{ receiver, state }),
    );
    try testing.expectEqual(
        undefined_value,
        try call(rt, functions.end_instance, undefined_value, &.{ receiver, state }),
    );
    try testing.expectEqual(
        undefined_value,
        try call(rt, functions.finish_class, undefined_value, &.{ class_value, state }),
    );
    try expect_number(
        try call(rt, functions.initialize, undefined_value, &.{
            receiver, state, number(0), number(42),
        }),
        42,
    );
    try expect_thrown(
        rt,
        function.call(rt, functions.private_method, undefined_value, &.{ state, number(0) }),
        "TypeError",
        "Cannot read properties of undefined (reading 'value')",
    );
    try expect_thrown(
        rt,
        function.call(rt, functions.private_get, undefined_value, &.{ state, number(0), receiver }),
        "TypeError",
        "Cannot read properties of undefined (reading 'get')",
    );
    try expect_thrown(
        rt,
        function.call(rt, functions.initialize, undefined_value, &.{
            receiver, state, number(9), number(1),
        }),
        "TypeError",
        "undefined is not iterable",
    );
}

test "the methods the JavaScript module called are read from the values" {
    //
    // prepare maps the element decorators with their own map method, called with
    // them as this, and addInitializer pushes with the extra initializers list's
    // own push method, so a program that replaced either changes this module as it
    // changed the JavaScript.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const functions = make_functions(rt);
    var log: Value = undefined_value;
    const holder = make_log_holder(rt, &log);
    const mapped = array_of(rt, &.{array.create_array(rt, 0)});
    const map = make_recorder(rt, holder, "map", record_return_body, mapped);
    const element_decorators = object.create_plain_object(rt);
    node_shared.define_data(rt, element_decorators, "map", map, attribute.default_data);
    const state = try prepare_state(rt, functions, array.create_array(rt, 0), element_decorators);
    try testing.expectEqual(mapped, try property(rt, state, "initializers"));
    try testing.expectEqual(mapped, try property(rt, state, "extraInitializers"));
    try expect_log_labels(rt, log, &.{ "map", "map" });
    const map_entry = try log_entry(rt, log, 0);
    try testing.expectEqual(element_decorators, try element(rt, map_entry, 1));
    const callback = try element(rt, map_entry, 2);
    const second_map_entry = try log_entry(rt, log, 1);
    try testing.expect(callback != try element(rt, second_map_entry, 2));
    try testing.expect(!try object.has_property(rt, callback, define.key_of(rt, "prototype")));
    try expect_text(rt, try property(rt, callback, "name"), "");
    try expect_number(try property(rt, callback, "length"), 0);
    try expect_number(try property(rt, try call(rt, callback, undefined_value, &.{}), "length"), 0);
    const class_value = make_class(rt, "C");
    const prototype = try prototype_of(rt, class_value);
    const method = make_recorder(rt, holder, "method", record_return_body, undefined_value);
    define_method_value(rt, prototype, "im", method);
    const push = make_recorder(rt, holder, "push", record_return_body, number(1));
    const extra_holder = make_holder(rt, log);
    const extra = make_recorder(rt, holder, "extra", record_return_body, undefined_value);
    node_shared.state_set(rt, extra_holder, "extra", extra);
    const decorator = make_recorder(rt, extra_holder, "decorator", add_extra_body, undefined_value);
    const decorate_state = try prepare_state(
        rt,
        functions,
        array.create_array(rt, 0),
        array_of(rt, &.{array_of(rt, &.{decorator})}),
    );
    const instance_extra = try property(rt, decorate_state, "instanceExtraInitializers");
    node_shared.define_data(rt, instance_extra, "push", push, attribute.default_data);
    const records = array_of(rt, &.{record_of(rt, "method", "im", false)});
    _ = try call(rt, functions.decorate, undefined_value, &.{
        class_value, decorate_state, records,
    });
    try expect_log_labels(rt, log, &.{ "map", "map", "decorator", "push" });
    const push_entry = try log_entry(rt, log, 3);
    try testing.expectEqual(instance_extra, try element(rt, push_entry, 1));
    try testing.expectEqual(extra, try element(rt, push_entry, 2));
    try expect_number(try property(rt, instance_extra, "length"), 0);
}

test "a spread copy holds the own enumerable properties in order" {
    //
    // String and symbol keys are copied in property order, a getter is read as
    // the copy is made, a property that is not enumerable is left out, inherited
    // properties are left out, and spreading undefined or null gives an empty
    // plain object.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var log: Value = undefined_value;
    const holder = make_log_holder(rt, &log);
    const parent = object.create_plain_object(rt);
    node_shared.define_data(rt, parent, "inherited", number(1), attribute.default_data);
    const source = object.create_object(rt, parent);
    node_shared.define_data(rt, source, "first", number(2), attribute.default_data);
    const getter = make_recorder(rt, holder, "getter", record_return_body, number(3));
    object.define_accessor_with_attributes(
        rt,
        source,
        define.key_of(rt, "second"),
        getter,
        undefined_value,
        attribute.enumerable | attribute.configurable,
    );
    node_shared.define_data(rt, source, "hidden", number(4), attribute.configurable);
    const symbol_constructor = test_runtime.lookup(rt, "Symbol");
    const key = try call(rt, symbol_constructor, undefined_value, &.{text(rt, "key")});
    var descriptor = object.data_descriptor(number(5), attribute.default_data);
    try object.define_property_or_throw(rt, source, key, &descriptor);
    const copy = try decorators_module.spread_copy(rt, source);
    const copy_keys = try object.own_property_keys(rt, copy);
    try testing.expectEqual(@as(usize, 3), object.keys_of(copy_keys).len);
    try expect_text(rt, object.key_to_value(rt, object.keys_of(copy_keys)[0]), "first");
    try expect_text(rt, object.key_to_value(rt, object.keys_of(copy_keys)[1]), "second");
    try testing.expectEqual(key, object.keys_of(copy_keys)[2]);
    try expect_number(try property(rt, copy, "first"), 2);
    try expect_number(try property(rt, copy, "second"), 3);
    const copied_symbol = try decorators_module.property_key_value(rt, copy, key);
    try expect_number(copied_symbol, 5);
    try testing.expect(!try object.has_property(rt, copy, define.key_of(rt, "hidden")));
    try testing.expect(!try object.has_property(rt, copy, define.key_of(rt, "inherited")));
    try expect_log_labels(rt, log, &.{"getter"});
    const empty_copy = try decorators_module.spread_copy(rt, undefined_value);
    try expect_keys(rt, empty_copy, &.{});
    const null_copy = try decorators_module.spread_copy(rt, null_value);
    try expect_keys(rt, null_copy, &.{});
    try testing.expectEqual(
        runtime_state.intrinsic(rt, .object_prototype),
        try object.get_prototype_of(rt, copy),
    );
}

//
// Returns the next value of the counting iterator in the holder: an object of the
// count and a done flag, done once the count reaches the holder's limit.
//
fn counting_next_body(
    rt: *Runtime,
    call_value: *const define.NativeCall,
) runtime_state.Thrown!Value {
    const holder = define.slots_of(call_value.callee)[0];
    const label = define.slots_of(call_value.callee)[1];
    try record_log(rt, holder, label, call_value.this, call_value.arguments);
    const count = value_module.to_number_unchecked(try property(rt, holder, "count"));
    const limit = value_module.to_number_unchecked(try property(rt, holder, "limit"));
    const result = object.create_plain_object(rt);
    if (count >= limit) {
        node_shared.define_data(rt, result, "done", true_value, attribute.default_data);
        node_shared.define_data(rt, result, "value", undefined_value, attribute.default_data);
        return result;
    }
    node_shared.state_set(rt, holder, "count", number(count + 1));
    node_shared.define_data(rt, result, "done", false_value, attribute.default_data);
    node_shared.define_data(rt, result, "value", number(count), attribute.default_data);
    return result;
}

//
// Makes an iterable whose iterator counts to `limit` and records its next and
// return calls in `holder`'s log, as a custom iterable a destructuring or a for-of
// loop closes.
//
fn make_counting_iterable(rt: *Runtime, holder: Value, limit: f64) Value {
    node_shared.state_set(rt, holder, "count", number(0));
    node_shared.state_set(rt, holder, "limit", number(limit));
    const iterator = object.create_plain_object(rt);
    const next = make_recorder(rt, holder, "next", counting_next_body, undefined_value);
    node_shared.define_data(rt, iterator, "next", next, attribute.default_data);
    const return_function = make_recorder(
        rt,
        holder,
        "return",
        record_return_body,
        object.create_plain_object(rt),
    );
    node_shared.define_data(rt, iterator, "return", return_function, attribute.default_data);
    const iterable = object.create_plain_object(rt);
    const iterator_method = make_recorder(
        rt,
        holder,
        "iterator",
        record_return_body,
        iterator,
    );
    const key = runtime_state.well_known_symbol(rt, .iterator);
    var descriptor = object.data_descriptor(iterator_method, attribute.default_data);
    object.define_property_or_throw(rt, iterable, key, &descriptor) catch unreachable;
    return iterable;
}

test "destructuring fills, leaves undefined and closes the iterator" {
    //
    // Taking fewer values than an iterator holds closes it, taking values past
    // its end leaves the rest undefined without closing it, and a record array
    // destructures into its items.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var log: Value = undefined_value;
    const holder = make_log_holder(rt, &log);
    const iterable = make_counting_iterable(rt, holder, 5);
    var values: [3]Value = undefined;
    try decorators_module.destructure(rt, iterable, &values);
    try expect_number(values[0], 0);
    try expect_number(values[1], 1);
    try expect_number(values[2], 2);
    try expect_log_labels(rt, log, &.{ "iterator", "next", "next", "next", "return" });
    var short_log: Value = undefined_value;
    const short_holder = make_log_holder(rt, &short_log);
    const short_iterable = make_counting_iterable(rt, short_holder, 1);
    var short_values: [3]Value = undefined;
    try decorators_module.destructure(rt, short_iterable, &short_values);
    try expect_number(short_values[0], 0);
    try testing.expectEqual(undefined_value, short_values[1]);
    try testing.expectEqual(undefined_value, short_values[2]);
    try expect_log_labels(rt, short_log, &.{ "iterator", "next", "next" });
    const record = record_of(rt, "method", "add", true);
    var record_values: [3]Value = undefined;
    try decorators_module.destructure(rt, record, &record_values);
    try expect_text(rt, record_values[0], "method");
    try expect_text(rt, record_values[1], "add");
    try testing.expectEqual(true_value, record_values[2]);
}

test "running initializers closes the iterator when one throws" {
    //
    // Each initializer is called through its call property on the receiver with
    // the value so far, and when one throws the iterator is closed and the throw
    // passes on, so the initializers after it do not run.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var log: Value = undefined_value;
    const holder = make_log_holder(rt, &log);
    const iterable = make_counting_iterable(rt, holder, 5);
    const receiver = object.create_plain_object(rt);
    try expect_thrown(
        rt,
        decorators_module.run_initializers(rt, receiver, iterable, number(1)),
        "TypeError",
        "undefined is not a function",
    );
    try expect_log_labels(rt, log, &.{ "iterator", "next", "return" });
    const first = make_recorder(rt, holder, "first", initializer_body, number(1));
    const thrower = make_recorder(rt, holder, "thrower", throw_body, undefined_value);
    const last = make_recorder(rt, holder, "last", initializer_body, number(100));
    const initializers = array_of(rt, &.{ first, thrower, last });
    try expect_thrown(
        rt,
        decorators_module.run_initializers(rt, receiver, initializers, number(1)),
        "TypeError",
        "the recorder threw",
    );
    try expect_log_labels(rt, log, &.{ "iterator", "next", "return", "first", "thrower" });
    const extra = make_recorder(rt, holder, "extra", record_return_body, undefined_value);
    try decorators_module.run_extra_initializers(rt, receiver, array_of(rt, &.{extra}));
    const extra_entry = try log_entry(rt, log, 5);
    try testing.expectEqual(receiver, try element(rt, extra_entry, 1));
}

test "the small helpers answer as the JavaScript expressions did" {
    //
    // accept_value returns a function or undefined and throws for other values,
    // set_function_name names a function with and without a prefix, pass_of gives
    // the four passes, and the text, truthiness and boolean helpers answer as
    // strict equality, a condition and a boolean result do.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var log: Value = undefined_value;
    const holder = make_log_holder(rt, &log);
    const function_value = make_recorder(rt, holder, "named", record_return_body, undefined_value);
    try testing.expectEqual(
        function_value,
        try decorators_module.accept_value(rt, function_value),
    );
    try testing.expectEqual(
        undefined_value,
        try decorators_module.accept_value(rt, undefined_value),
    );
    try expect_thrown(
        rt,
        decorators_module.accept_value(rt, object.create_plain_object(rt)),
        "TypeError",
        "Function expected",
    );
    const renamed = try decorators_module.set_function_name(
        rt,
        function_value,
        text(rt, "#x"),
        undefined_value,
    );
    try testing.expectEqual(function_value, renamed);
    try expect_text(rt, try property(rt, function_value, "name"), "#x");
    _ = try decorators_module.set_function_name(
        rt,
        function_value,
        text(rt, "#x"),
        text(rt, "get"),
    );
    try expect_text(rt, try property(rt, function_value, "name"), "get #x");
    var descriptor: object.PropertyDescriptor = .{};
    try testing.expect(try object.get_own_property(
        rt,
        function_value,
        define.key_of(rt, "name"),
        &descriptor,
    ));
    try testing.expect(descriptor.fields & object.descriptor_field.configurable != 0);
    try testing.expect(descriptor.fields & object.descriptor_field.writable == 0);
    try testing.expect(descriptor.fields & object.descriptor_field.enumerable == 0);
    try expect_number(
        try decorators_module.pass_of(rt, record_of(rt, "method", "m", true)),
        0,
    );
    try expect_number(
        try decorators_module.pass_of(rt, record_of(rt, "accessor", "a", false)),
        1,
    );
    try expect_number(
        try decorators_module.pass_of(rt, record_of(rt, "field", "f", true)),
        2,
    );
    try expect_number(
        try decorators_module.pass_of(rt, record_of(rt, "field", "f", false)),
        3,
    );
    try testing.expect(decorators_module.is_text(rt, text(rt, "field"), "field"));
    try testing.expect(!decorators_module.is_text(rt, text(rt, "method"), "field"));
    try testing.expect(!decorators_module.is_text(rt, number(1), "field"));
    try testing.expect(decorators_module.is_truthy(text(rt, "x")));
    try testing.expect(!decorators_module.is_truthy(text(rt, "")));
    try testing.expect(!decorators_module.is_truthy(number(0)));
    try testing.expectEqual(true_value, decorators_module.boolean_value(true));
    try testing.expectEqual(false_value, decorators_module.boolean_value(false));
    const target = object.create_plain_object(rt);
    try decorators_module.assign_named(rt, target, "count", number(1));
    try expect_number(try decorators_module.property_value(rt, target, "count"), 1);
    try decorators_module.assign_key_value(rt, target, text(rt, "count"), number(2));
    try expect_number(try decorators_module.property_key_value(rt, target, text(rt, "count")), 2);
    try expect_thrown_void(
        rt,
        decorators_module.assign_named(rt, text(rt, "abc"), "count", number(1)),
        "TypeError",
        "Cannot create property 'count' on string 'abc'",
    );
    const has = make_recorder(rt, holder, "has", record_return_body, true_value);
    const get = make_recorder(rt, holder, "get", record_return_body, number(1));
    const set = make_recorder(rt, holder, "set", record_return_body, undefined_value);
    const private_method_access = try decorators_module.private_access(
        rt,
        text(rt, "method"),
        has,
        get,
        set,
    );
    try expect_keys(rt, private_method_access, &.{ "has", "get" });
    const private_setter_access = try decorators_module.private_access(
        rt,
        text(rt, "setter"),
        has,
        get,
        set,
    );
    try expect_keys(rt, private_setter_access, &.{ "has", "set" });
    const private_field_access = try decorators_module.private_access(
        rt,
        text(rt, "field"),
        has,
        get,
        set,
    );
    try expect_keys(rt, private_field_access, &.{ "has", "get", "set" });
    try testing.expectEqual(has, try property(rt, private_field_access, "has"));
}

test "static public and private elements are decorated on the class" {
    //
    // A static public method is read from the class and defined back on the class,
    // not its prototype, with the context's static flag set, and a static private
    // method leaves its descriptor in the state's functions for privateMethod.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const functions = make_functions(rt);
    var log: Value = undefined_value;
    const holder = make_log_holder(rt, &log);
    const class_value = make_class(rt, "C");
    const prototype = try prototype_of(rt, class_value);
    const original = make_recorder(rt, holder, "original", record_return_body, number(1));
    const replacement = make_recorder(
        rt,
        holder,
        "replacement",
        record_return_body,
        number(2),
    );
    define_method_value(rt, class_value, "sm", original);
    const has = make_recorder(rt, holder, "has", record_return_body, true_value);
    const get = make_recorder(rt, holder, "get", record_return_body, undefined_value);
    const private_method = make_recorder(
        rt,
        holder,
        "privateMethod",
        record_return_body,
        number(3),
    );
    const public_decorator = make_recorder(
        rt,
        holder,
        "publicDecorator",
        record_return_body,
        replacement,
    );
    const private_decorator = make_recorder(
        rt,
        holder,
        "privateDecorator",
        record_return_body,
        undefined_value,
    );
    const state = try prepare_state(
        rt,
        functions,
        array.create_array(rt, 0),
        array_of(rt, &.{
            array_of(rt, &.{public_decorator}),
            array_of(rt, &.{private_decorator}),
        }),
    );
    const records = array_of(rt, &.{
        record_of(rt, "method", "sm", true),
        array_of(rt, &.{
            text(rt, "method"), text(rt, "#pm"), true_value, has, get, null_value,
            private_method,
        }),
    });
    _ = try call(rt, functions.decorate, undefined_value, &.{ class_value, state, records });
    try testing.expectEqual(replacement, try property(rt, class_value, "sm"));
    try testing.expect(!try object.has_property(rt, prototype, define.key_of(rt, "sm")));
    const public_context = try element(rt, try log_entry(rt, log, 0), 3);
    try testing.expectEqual(true_value, try property(rt, public_context, "static"));
    try testing.expectEqual(false_value, try property(rt, public_context, "private"));
    const private_context = try element(rt, try log_entry(rt, log, 1), 3);
    try testing.expectEqual(true_value, try property(rt, private_context, "static"));
    try testing.expectEqual(true_value, try property(rt, private_context, "private"));
    const returned = try call(
        rt,
        functions.private_method,
        undefined_value,
        &.{ state, number(1) },
    );
    try testing.expectEqual(private_method, returned);
    try expect_text(rt, try property(rt, private_method, "name"), "#pm");
}

test "superclass keeps the element decorators and returns the superclass" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const functions = make_functions(rt);
    const empty = array.create_array(rt, 0);
    const state = try prepare_state(rt, functions, empty, empty);
    const parent = object.create_plain_object(rt);
    const element_decorators = array_of(rt, &.{ array.create_array(rt, 0), array.create_array(rt, 0) });
    const returned = try call(rt, functions.superclass, undefined_value, &.{
        state,
        parent,
        element_decorators,
    });
    try testing.expectEqual(parent, returned);
    try testing.expectEqual(element_decorators, try property(rt, state, "elementDecorators"));
    for ([_][]const u8{ "initializers", "extraInitializers" }) |name| {
        try testing.expectEqual(2, array.length_of(try property(rt, state, name)));
    }
    const none = try call(rt, functions.superclass, undefined_value, &.{ state, null_value, empty });
    try testing.expectEqual(null_value, none);
}

test "checkSuperclass throws what the class's definition would and runs no getter" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const check = make_functions(rt).check_superclass;
    const constructor = test_runtime.lookup(rt, "Map");
    try testing.expectEqual(constructor, try call(rt, check, undefined_value, &.{constructor}));
    try testing.expectEqual(null_value, try call(rt, check, undefined_value, &.{null_value}));
    try expect_thrown(
        rt,
        call(rt, check, undefined_value, &.{value_module.from_number(1)}),
        "TypeError",
        "Class extends value 1 is not a constructor or null",
    );
}
