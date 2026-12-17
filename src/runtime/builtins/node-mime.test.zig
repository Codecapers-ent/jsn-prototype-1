//
// Tests node-mime.zig: the MIMEParams and MIMEType classes, their names, lengths,
// key order and descriptors, parsing a MIME type string with its parameters,
// reading and writing parameters, the entries, keys and values generators, the
// type and subtype accessors, and the errors each of them throws, against a full
// runtime. Mock error constructors standing in for node:internal/errors' exports
// record the arguments they were constructed with and build the message node's
// error definitions build from them, so a test checks both.
//

const std = @import("std");
const node_mime = @import("node-mime.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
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
const undefined_value = value_module.undefined_value;

//
// Returns property `name` of `target`, failing the test when reading it throws.
//
fn property(rt: *Runtime, target: Value, name: []const u8) !Value {
    return node_shared.property(rt, target, name);
}

//
// Returns a string value for Latin-1 text.
//
fn text(rt: *Runtime, bytes: []const u8) Value {
    return node_shared.text_value(rt, bytes);
}

//
// Checks that `value` is a string with the Latin-1 text `expected`.
//
fn expect_text(rt: *Runtime, value: Value, expected: []const u8) !void {
    try testing.expect(value_module.is_string(value));
    try testing.expect(string.equals_latin1(rt, value, expected));
}

//
// Checks that `value` is a string with the code units `expected`.
//
fn expect_units(rt: *Runtime, value: Value, expected: []const u16) !void {
    try testing.expect(value_module.is_string(value));
    const wanted = string.string_from_utf16(rt, expected);
    try testing.expect(string.equals(rt, value, wanted));
}

//
// Returns the result of calling method `name` of `target` with `arguments`,
// failing the test when the call throws.
//
fn call_method(rt: *Runtime, target: Value, name: []const u8, arguments: []const Value) !Value {
    return node_shared.call_method(rt, target, name, arguments);
}

//
// Returns the instance `new constructor(arguments)` gives, failing the test when
// constructing throws.
//
fn construct(rt: *Runtime, constructor: Value, arguments: []const Value) !Value {
    return function.construct(rt, constructor, arguments, constructor);
}

//
// Returns the value calling `callee` with `this` and `arguments` threw, failing the
// test when the call returns instead, and clears the pending exception.
//
fn thrown_of_call(
    rt: *Runtime,
    callee: Value,
    this: Value,
    arguments: []const Value,
) !Value {
    try testing.expectError(error.Thrown, function.call(rt, callee, this, arguments));
    const thrown = rt.pending_exception;
    rt.pending_exception = undefined_value;
    return thrown;
}

//
// Returns the value constructing `constructor` with `arguments` threw, failing the
// test when constructing returns instead, and clears the pending exception.
//
fn thrown_of_construct(rt: *Runtime, constructor: Value, arguments: []const Value) !Value {
    const made = function.construct(rt, constructor, arguments, constructor);
    try testing.expectError(error.Thrown, made);
    const thrown = rt.pending_exception;
    rt.pending_exception = undefined_value;
    return thrown;
}

//
// Checks that `thrown` is an error with the code `code`, or no code when `code` is
// null, and the message `message`.
//
fn expect_error(rt: *Runtime, thrown: Value, code: ?[]const u8, message: []const u8) !void {
    try testing.expect(value_module.is_object(thrown));
    try expect_text(rt, try property(rt, thrown, "message"), message);
    const held_code = try property(rt, thrown, "code");
    if (code) |expected| {
        try expect_text(rt, held_code, expected);
    } else {
        try testing.expectEqual(undefined_value, held_code);
    }
}

//
// The body of a mock node error constructor: gives the new error the code the
// holder in its first slot names, the arguments it was constructed with under
// arg0, arg1 and arg2 with their count, and the message node's definition builds
// from those arguments: "Illegal constructor" with none, and the MIME syntax
// message, naming the invalid index when it is not -1, with three.
//
fn mock_error_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const holder = node_shared.state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    var target = made;
    if (target == undefined_value) {
        target = object.create_plain_object(rt);
    }
    const attributes = property_table.attribute.default_data;
    const code = try node_shared.state_get(rt, holder, "code");
    node_shared.define_data(rt, target, "code", code, attributes);
    node_shared.define_data(rt, target, "name", text(rt, "TypeError"), attributes);
    const count = value_module.from_number(@floatFromInt(call.arguments.len));
    node_shared.define_data(rt, target, "argCount", count, attributes);
    const names = [_][]const u8{ "arg0", "arg1", "arg2" };
    for (names, 0..) |name, index| {
        node_shared.define_data(rt, target, name, define.argument(call, index), attributes);
    }
    var message = text(rt, "Illegal constructor");
    if (call.arguments.len == 3) {
        message = try string.concat(rt, text(rt, "The MIME syntax for a "), call.arguments[0]);
        message = try string.concat(rt, message, text(rt, " in \""));
        message = try string.concat(rt, message, call.arguments[1]);
        message = try string.concat(rt, message, text(rt, "\" is invalid"));
        const index = try conversions.to_number(rt, call.arguments[2]);
        if (index != -1) {
            message = try string.concat(rt, message, text(rt, " at "));
            const index_text = try conversions.to_string(rt, call.arguments[2]);
            message = try string.concat(rt, message, index_text);
        }
    }
    node_shared.define_data(rt, target, "message", message, attributes);
    return node_shared.finish_construct(made, target);
}

//
// Returns a mock node error constructor giving errors with the code `code`.
//
fn mock_error_constructor(rt: *Runtime, state: Value, code: []const u8) Value {
    const holder = node_shared.make_state(rt);
    node_shared.state_set(rt, holder, "code", text(rt, code));
    node_shared.state_set(rt, holder, "moduleState", state);
    return node_shared.make_plain_function(rt, mock_error_body, code, 0, holder);
}

//
// Makes the module state and classes the way evaluate_mime does, with mock error
// constructors standing in for node:internal/errors' exports, and returns the
// state, which holds the classes under MIMEParams and MIMEType.
//
fn make_classes(rt: *Runtime) !Value {
    const state = try node_mime.make_empty_module_state(rt);
    const illegal = mock_error_constructor(rt, state, "ERR_ILLEGAL_CONSTRUCTOR");
    node_shared.state_set(rt, state, "ERR_ILLEGAL_CONSTRUCTOR", illegal);
    const invalid = mock_error_constructor(rt, state, "ERR_INVALID_MIME_SYNTAX");
    node_shared.state_set(rt, state, "ERR_INVALID_MIME_SYNTAX", invalid);
    _ = node_mime.create_mime_params_class(rt, state);
    _ = node_mime.create_mime_type_class(rt, state);
    return state;
}

//
// Returns the MIMEParams class the module state holds.
//
fn params_class(rt: *Runtime, state: Value) !Value {
    return node_shared.state_get(rt, state, "MIMEParams");
}

//
// Returns the MIMEType class the module state holds.
//
fn type_class(rt: *Runtime, state: Value) !Value {
    return node_shared.state_get(rt, state, "MIMEType");
}

//
// Returns a MIMEType instance parsed from the Latin-1 string `given`, failing the
// test when constructing throws.
//
fn make_type(rt: *Runtime, state: Value, given: []const u8) !Value {
    const constructor = try type_class(rt, state);
    return construct(rt, constructor, &.{text(rt, given)});
}

//
// Returns a MIMEParams instance holding no entries, failing the test when
// constructing throws.
//
fn make_params(rt: *Runtime, state: Value) !Value {
    const constructor = try params_class(rt, state);
    return construct(rt, constructor, &.{});
}

//
// Returns the descriptor of property `key` of `target`, a string or symbol value,
// as Object.getOwnPropertyDescriptor gives it.
//
fn descriptor_of(rt: *Runtime, target: Value, key: Value) !Value {
    const object_constructor = try node_shared.read_global(rt, "Object");
    const get_descriptor = try property(rt, object_constructor, "getOwnPropertyDescriptor");
    return function.call(rt, get_descriptor, object_constructor, &.{ target, key });
}

//
// Checks that property `name` of `target` is a data property with the writable,
// enumerable and configurable attributes given, and returns its value.
//
fn expect_data_descriptor(
    rt: *Runtime,
    target: Value,
    name: []const u8,
    writable: bool,
    enumerable: bool,
    configurable: bool,
) !Value {
    const descriptor = try descriptor_of(rt, target, text(rt, name));
    try testing.expect(value_module.is_object(descriptor));
    try testing.expectEqual(
        value_module.from_boolean(writable),
        try property(rt, descriptor, "writable"),
    );
    try testing.expectEqual(
        value_module.from_boolean(enumerable),
        try property(rt, descriptor, "enumerable"),
    );
    try testing.expectEqual(
        value_module.from_boolean(configurable),
        try property(rt, descriptor, "configurable"),
    );
    return property(rt, descriptor, "value");
}

//
// Checks that the own keys of `target` are the string keys `names` in order,
// followed by the symbol keys `symbols` in order, as Reflect.ownKeys gives them.
//
fn expect_own_keys(
    rt: *Runtime,
    target: Value,
    names: []const []const u8,
    symbols: []const Value,
) !void {
    const reflect = try node_shared.read_global(rt, "Reflect");
    const own_keys = try property(rt, reflect, "ownKeys");
    const keys = try function.call(rt, own_keys, reflect, &.{target});
    const length = try node_shared.array_length(rt, keys);
    try testing.expectEqual(@as(u64, @intCast(names.len + symbols.len)), length);
    for (names, 0..) |name, index| {
        const key = try node_shared.array_at(rt, keys, @intCast(index));
        try expect_text(rt, key, name);
    }
    for (symbols, 0..) |symbol, offset| {
        const index = names.len + offset;
        const key = try node_shared.array_at(rt, keys, @intCast(index));
        try testing.expectEqual(symbol, key);
    }
}

//
// Checks that `value` is a function with the name `name` and length `length`.
//
fn expect_function(rt: *Runtime, value: Value, name: []const u8, length: f64) !void {
    try testing.expect(object.is_callable(value));
    try expect_text(rt, try property(rt, value, "name"), name);
    const held_length = try conversions.to_number(rt, try property(rt, value, "length"));
    try testing.expectEqual(length, held_length);
}

//
// The body of a recording toString method: appends the label its holder names to
// the holder's log array and gives the text its holder names, so a test sees when
// a conversion ran and what it gave.
//
fn recording_to_string_body(
    rt: *Runtime,
    call: *const define.NativeCall,
) runtime_state.Thrown!Value {
    const holder = node_shared.state_of(call);
    const log = try node_shared.state_get(rt, holder, "log");
    const label = try node_shared.state_get(rt, holder, "label");
    _ = try node_shared.array_push(rt, log, label);
    return node_shared.state_get(rt, holder, "result");
}

//
// Returns an object whose toString appends `label` to the array `log` and gives
// the string `result`, so a test sees the order conversions ran in.
//
fn recording_value(
    rt: *Runtime,
    state: Value,
    log: Value,
    label: []const u8,
    result: []const u8,
) Value {
    const holder = node_shared.make_state(rt);
    node_shared.state_set(rt, holder, "log", log);
    node_shared.state_set(rt, holder, "label", text(rt, label));
    node_shared.state_set(rt, holder, "result", text(rt, result));
    node_shared.state_set(rt, holder, "moduleState", state);
    const made = object.create_plain_object(rt);
    const to_string = node_shared.make_plain_function(
        rt,
        recording_to_string_body,
        "toString",
        0,
        holder,
    );
    const attributes = property_table.attribute.writable | property_table.attribute.configurable;
    node_shared.define_data(rt, made, "toString", to_string, attributes);
    return made;
}

//
// Checks that the array `log` holds the labels `expected` in order.
//
fn expect_log(rt: *Runtime, log: Value, expected: []const []const u8) !void {
    const length = try node_shared.array_length(rt, log);
    try testing.expectEqual(@as(u64, @intCast(expected.len)), length);
    for (expected, 0..) |label, index| {
        const held = try node_shared.array_at(rt, log, @intCast(index));
        try expect_text(rt, held, label);
    }
}

test "MIMEParams and MIMEType have the names, lengths, keys and descriptors of classes" {
    //
    // Both classes are functions inheriting from Function.prototype with a
    // prototype inheriting from Object.prototype, their own keys and their
    // prototypes' own keys are in the order the JavaScript class definitions and
    // the module's defineProperty calls made them, methods and accessors are not
    // enumerable, Symbol.iterator is the entries function, each toJSON is its
    // class's toString function, and instances hold no own keys.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_classes(rt);
    const params = try params_class(rt, state);
    const mime_type = try type_class(rt, state);
    try expect_function(rt, params, "MIMEParams", 0);
    try expect_function(rt, mime_type, "MIMEType", 1);
    const function_prototype = runtime_state.intrinsic(rt, .function_prototype);
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    try testing.expectEqual(function_prototype, try object.get_prototype_of(rt, params));
    try testing.expectEqual(function_prototype, try object.get_prototype_of(rt, mime_type));
    const params_prototype = try property(rt, params, "prototype");
    const type_prototype = try property(rt, mime_type, "prototype");
    try testing.expectEqual(object_prototype, try object.get_prototype_of(rt, params_prototype));
    try testing.expectEqual(object_prototype, try object.get_prototype_of(rt, type_prototype));
    const iterator_symbol = runtime_state.well_known_symbol(rt, .iterator);
    try expect_own_keys(rt, params, &.{ "length", "name", "prototype" }, &.{});
    try expect_own_keys(rt, mime_type, &.{ "length", "name", "prototype", "parse" }, &.{});
    try expect_own_keys(rt, params_prototype, &.{
        "constructor", "delete", "get",     "has",      "set",
        "entries",     "keys",   "values",  "toString", "toJSON",
    }, &.{iterator_symbol});
    try expect_own_keys(rt, type_prototype, &.{
        "constructor", "type", "subtype", "essence", "params", "toString", "toJSON",
    }, &.{});
    _ = try expect_data_descriptor(rt, params, "length", false, false, true);
    _ = try expect_data_descriptor(rt, params, "name", false, false, true);
    _ = try expect_data_descriptor(rt, params, "prototype", false, false, false);
    _ = try expect_data_descriptor(rt, mime_type, "prototype", false, false, false);
    const parse = try expect_data_descriptor(rt, mime_type, "parse", true, false, true);
    try expect_function(rt, parse, "parse", 1);
    const constructor_key = try expect_data_descriptor(
        rt,
        params_prototype,
        "constructor",
        true,
        false,
        true,
    );
    try testing.expectEqual(params, constructor_key);
    const type_constructor_key = try expect_data_descriptor(
        rt,
        type_prototype,
        "constructor",
        true,
        false,
        true,
    );
    try testing.expectEqual(mime_type, type_constructor_key);
    const methods = [_]struct {
        name: []const u8,
        length: f64,
    }{
        .{
            .name = "delete",
            .length = 1,
        },
        .{
            .name = "get",
            .length = 1,
        },
        .{
            .name = "has",
            .length = 1,
        },
        .{
            .name = "set",
            .length = 2,
        },
        .{
            .name = "entries",
            .length = 0,
        },
        .{
            .name = "keys",
            .length = 0,
        },
        .{
            .name = "values",
            .length = 0,
        },
        .{
            .name = "toString",
            .length = 0,
        },
    };
    for (methods) |method| {
        const held = try expect_data_descriptor(
            rt,
            params_prototype,
            method.name,
            true,
            false,
            true,
        );
        try expect_function(rt, held, method.name, method.length);
    }
    const params_to_string = try property(rt, params_prototype, "toString");
    const params_to_json = try expect_data_descriptor(
        rt,
        params_prototype,
        "toJSON",
        true,
        false,
        true,
    );
    try testing.expectEqual(params_to_string, params_to_json);
    const iterator_descriptor = try descriptor_of(rt, params_prototype, iterator_symbol);
    try testing.expectEqual(
        value_module.true_value,
        try property(rt, iterator_descriptor, "writable"),
    );
    try testing.expectEqual(
        value_module.false_value,
        try property(rt, iterator_descriptor, "enumerable"),
    );
    try testing.expectEqual(
        value_module.true_value,
        try property(rt, iterator_descriptor, "configurable"),
    );
    const entries = try property(rt, params_prototype, "entries");
    try testing.expectEqual(entries, try property(rt, iterator_descriptor, "value"));
    const type_to_string = try expect_data_descriptor(
        rt,
        type_prototype,
        "toString",
        true,
        false,
        true,
    );
    try expect_function(rt, type_to_string, "toString", 0);
    const type_to_json = try expect_data_descriptor(
        rt,
        type_prototype,
        "toJSON",
        true,
        false,
        true,
    );
    try testing.expectEqual(type_to_string, type_to_json);
    const accessors = [_]struct {
        name: []const u8,
        has_setter: bool,
    }{
        .{
            .name = "type",
            .has_setter = true,
        },
        .{
            .name = "subtype",
            .has_setter = true,
        },
        .{
            .name = "essence",
            .has_setter = false,
        },
        .{
            .name = "params",
            .has_setter = false,
        },
    };
    for (accessors) |accessor| {
        const descriptor = try descriptor_of(rt, type_prototype, text(rt, accessor.name));
        try testing.expectEqual(
            value_module.false_value,
            try property(rt, descriptor, "enumerable"),
        );
        try testing.expectEqual(
            value_module.true_value,
            try property(rt, descriptor, "configurable"),
        );
        const getter = try property(rt, descriptor, "get");
        var getter_name: []const u8 = "get type";
        if (std.mem.eql(u8, accessor.name, "subtype")) {
            getter_name = "get subtype";
        }
        if (std.mem.eql(u8, accessor.name, "essence")) {
            getter_name = "get essence";
        }
        if (std.mem.eql(u8, accessor.name, "params")) {
            getter_name = "get params";
        }
        try expect_function(rt, getter, getter_name, 0);
        const setter = try property(rt, descriptor, "set");
        if (accessor.has_setter) {
            var setter_name: []const u8 = "set type";
            if (std.mem.eql(u8, accessor.name, "subtype")) {
                setter_name = "set subtype";
            }
            try expect_function(rt, setter, setter_name, 1);
        } else {
            try testing.expectEqual(undefined_value, setter);
        }
    }
    const params_instance = try make_params(rt, state);
    try expect_own_keys(rt, params_instance, &.{}, &.{});
    try testing.expectEqual(
        params_prototype,
        try object.get_prototype_of(rt, params_instance),
    );
    const type_instance = try make_type(rt, state, "text/plain");
    try expect_own_keys(rt, type_instance, &.{}, &.{});
    try testing.expectEqual(type_prototype, try object.get_prototype_of(rt, type_instance));
    const held_params = try property(rt, type_instance, "params");
    try testing.expectEqual(params_prototype, try object.get_prototype_of(rt, held_params));
}

test "the parameter generator methods are generator functions" {
    //
    // Entries, keys and values inherit from GeneratorFunction.prototype, each holds
    // a writable prototype object inheriting from Generator.prototype with no own
    // keys, and calling one with new throws, as a generator method is no
    // constructor.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_classes(rt);
    const params = try params_class(rt, state);
    const prototype = try property(rt, params, "prototype");
    const generator_function_prototype = runtime_state.intrinsic(
        rt,
        .generator_function_prototype,
    );
    const generator_prototype = runtime_state.intrinsic(rt, .generator_prototype);
    const names = [_][]const u8{ "entries", "keys", "values" };
    for (names) |name| {
        const method = try property(rt, prototype, name);
        try testing.expectEqual(
            generator_function_prototype,
            try object.get_prototype_of(rt, method),
        );
        try expect_own_keys(rt, method, &.{ "length", "name", "prototype" }, &.{});
        const held = try expect_data_descriptor(rt, method, "prototype", true, false, false);
        try testing.expectEqual(generator_prototype, try object.get_prototype_of(rt, held));
        try expect_own_keys(rt, held, &.{}, &.{});
        const thrown = try thrown_of_construct(rt, method, &.{});
        var message: []const u8 = "entries is not a constructor";
        if (std.mem.eql(u8, name, "keys")) {
            message = "keys is not a constructor";
        }
        if (std.mem.eql(u8, name, "values")) {
            message = "values is not a constructor";
        }
        try expect_error(rt, thrown, null, message);
    }
    const get_method = try property(rt, prototype, "get");
    const get_thrown = try thrown_of_construct(rt, get_method, &.{});
    try expect_error(rt, get_thrown, null, "get is not a constructor");
}

test "calling either class without new throws" {
    //
    // A class constructor called as a function throws the TypeError naming it, for
    // MIMEParams and MIMEType alike.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_classes(rt);
    const params = try params_class(rt, state);
    const thrown_params = try thrown_of_call(rt, params, undefined_value, &.{});
    try expect_error(
        rt,
        thrown_params,
        null,
        "Class constructor MIMEParams cannot be invoked without 'new'",
    );
    const mime_type = try type_class(rt, state);
    const given = text(rt, "text/plain");
    const thrown_type = try thrown_of_call(rt, mime_type, undefined_value, &.{given});
    try expect_error(
        rt,
        thrown_type,
        null,
        "Class constructor MIMEType cannot be invoked without 'new'",
    );
}

test "MIMEType.parse parses type, subtype and parameters as node does" {
    //
    // Each string parses to an instance whose toString, type, subtype and essence
    // are the expected ones: whitespace is skipped and trimmed where the parser
    // trims it, type, subtype and parameter names are lowercased, a parameter
    // without a value or with an invalid name or value is left out, the first
    // parameter of a name wins, quoted values are unescaped, and values are
    // written back quoted when they hold a code point outside the token class.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_classes(rt);
    const mime_type = try type_class(rt, state);
    const parse = try property(rt, mime_type, "parse");
    const cases = [_]struct {
        given: []const u8,
        written: []const u8,
        type_name: []const u8,
        subtype_name: []const u8,
    }{
        .{
            .given = "text/plain",
            .written = "text/plain",
            .type_name = "text",
            .subtype_name = "plain",
        },
        .{
            .given = " TEXT/PLAIN ",
            .written = "text/plain",
            .type_name = "text",
            .subtype_name = "plain",
        },
        .{
            .given = "\ttext/plain\r\n",
            .written = "text/plain",
            .type_name = "text",
            .subtype_name = "plain",
        },
        .{
            .given = "text/plain;charset=utf-8",
            .written = "text/plain;charset=utf-8",
            .type_name = "text",
            .subtype_name = "plain",
        },
        .{
            .given = "text/plain; charset = utf-8",
            .written = "text/plain",
            .type_name = "text",
            .subtype_name = "plain",
        },
        .{
            .given = "text/plain;charset=\"utf-8\"",
            .written = "text/plain;charset=utf-8",
            .type_name = "text",
            .subtype_name = "plain",
        },
        .{
            .given = "text/plain;a=b;c=d",
            .written = "text/plain;a=b;c=d",
            .type_name = "text",
            .subtype_name = "plain",
        },
        .{
            .given = "text/plain;a=b;a=c",
            .written = "text/plain;a=b",
            .type_name = "text",
            .subtype_name = "plain",
        },
        .{
            .given = "text/plain;A=B",
            .written = "text/plain;a=B",
            .type_name = "text",
            .subtype_name = "plain",
        },
        .{
            .given = "text/plain;a",
            .written = "text/plain",
            .type_name = "text",
            .subtype_name = "plain",
        },
        .{
            .given = "text/plain;a;",
            .written = "text/plain",
            .type_name = "text",
            .subtype_name = "plain",
        },
        .{
            .given = "text/plain;a=",
            .written = "text/plain",
            .type_name = "text",
            .subtype_name = "plain",
        },
        .{
            .given = "text/plain;a=;b=c",
            .written = "text/plain;b=c",
            .type_name = "text",
            .subtype_name = "plain",
        },
        .{
            .given = "text/plain;a=\"\"",
            .written = "text/plain;a=\"\"",
            .type_name = "text",
            .subtype_name = "plain",
        },
        .{
            .given = "text/plain;a=\"b c\"",
            .written = "text/plain;a=\"b c\"",
            .type_name = "text",
            .subtype_name = "plain",
        },
        .{
            .given = "text/plain;a=b c",
            .written = "text/plain;a=\"b c\"",
            .type_name = "text",
            .subtype_name = "plain",
        },
        .{
            .given = "text/plain;a=b ",
            .written = "text/plain;a=b",
            .type_name = "text",
            .subtype_name = "plain",
        },
        .{
            .given = "text/plain;a= b",
            .written = "text/plain;a=\" b\"",
            .type_name = "text",
            .subtype_name = "plain",
        },
        .{
            .given = "text/plain; a =b",
            .written = "text/plain",
            .type_name = "text",
            .subtype_name = "plain",
        },
        .{
            .given = "text/plain;=b",
            .written = "text/plain",
            .type_name = "text",
            .subtype_name = "plain",
        },
        .{
            .given = "text/plain;a b=c",
            .written = "text/plain",
            .type_name = "text",
            .subtype_name = "plain",
        },
        .{
            .given = "text/plain;a=\"b\\\"c\"",
            .written = "text/plain;a=\"b\\\"c\"",
            .type_name = "text",
            .subtype_name = "plain",
        },
        .{
            .given = "text/plain;a=\"b\\\\\"",
            .written = "text/plain;a=\"b\\\\\"",
            .type_name = "text",
            .subtype_name = "plain",
        },
        .{
            .given = "text/plain;a=\"b",
            .written = "text/plain;a=b",
            .type_name = "text",
            .subtype_name = "plain",
        },
        .{
            .given = "text/plain;a=\"b\\",
            .written = "text/plain;a=\"b\\\\\"",
            .type_name = "text",
            .subtype_name = "plain",
        },
        .{
            .given = "text/plain;a=\"b\"junk;c=d",
            .written = "text/plain;a=b;c=d",
            .type_name = "text",
            .subtype_name = "plain",
        },
        .{
            .given = "text/plain;a=\"\x01\";b=c",
            .written = "text/plain;b=c",
            .type_name = "text",
            .subtype_name = "plain",
        },
        .{
            .given = "text/plain;a=\x01;b=c",
            .written = "text/plain;b=c",
            .type_name = "text",
            .subtype_name = "plain",
        },
        .{
            .given = "text/plain;a=b\x7f",
            .written = "text/plain",
            .type_name = "text",
            .subtype_name = "plain",
        },
        .{
            .given = "text/plain;a=\xe9",
            .written = "text/plain;a=\"\xe9\"",
            .type_name = "text",
            .subtype_name = "plain",
        },
        .{
            .given = "text/plain;a=\t b \t",
            .written = "text/plain;a=\"\t b\"",
            .type_name = "text",
            .subtype_name = "plain",
        },
        .{
            .given = "text/plain;;a=b",
            .written = "text/plain;a=b",
            .type_name = "text",
            .subtype_name = "plain",
        },
        .{
            .given = "text/plain;",
            .written = "text/plain",
            .type_name = "text",
            .subtype_name = "plain",
        },
        .{
            .given = "text/plain; ",
            .written = "text/plain",
            .type_name = "text",
            .subtype_name = "plain",
        },
        .{
            .given = "text/plain ;a=b",
            .written = "text/plain;a=b",
            .type_name = "text",
            .subtype_name = "plain",
        },
        .{
            .given = "text/plain\t;a=b",
            .written = "text/plain;a=b",
            .type_name = "text",
            .subtype_name = "plain",
        },
        .{
            .given = "text/plain;a==b",
            .written = "text/plain;a=\"=b\"",
            .type_name = "text",
            .subtype_name = "plain",
        },
        .{
            .given = "text/plain;a=b=c",
            .written = "text/plain;a=\"b=c\"",
            .type_name = "text",
            .subtype_name = "plain",
        },
        .{
            .given = "text/plain;foo=bar; foo=baz",
            .written = "text/plain;foo=bar",
            .type_name = "text",
            .subtype_name = "plain",
        },
        .{
            .given = "application/vnd.x+y-z_1.2",
            .written = "application/vnd.x+y-z_1.2",
            .type_name = "application",
            .subtype_name = "vnd.x+y-z_1.2",
        },
        .{
            .given = "text/plain;charset=UTF-8;boundary=----=_Part_1",
            .written = "text/plain;charset=UTF-8;boundary=\"----=_Part_1\"",
            .type_name = "text",
            .subtype_name = "plain",
        },
        .{
            .given = "text/plain;a=\"b;c\"",
            .written = "text/plain;a=\"b;c\"",
            .type_name = "text",
            .subtype_name = "plain",
        },
        .{
            .given = "text/plain;a = \"b\"",
            .written = "text/plain",
            .type_name = "text",
            .subtype_name = "plain",
        },
        .{
            .given = "text/plain;a= \"b\"",
            .written = "text/plain;a=\" \\\"b\\\"\"",
            .type_name = "text",
            .subtype_name = "plain",
        },
        .{
            .given = "text/plain;a='b'",
            .written = "text/plain;a='b'",
            .type_name = "text",
            .subtype_name = "plain",
        },
        .{
            .given = "text/plain;a=b\nc",
            .written = "text/plain",
            .type_name = "text",
            .subtype_name = "plain",
        },
        .{
            .given = "text/plain;a=b\r\n",
            .written = "text/plain;a=b",
            .type_name = "text",
            .subtype_name = "plain",
        },
        .{
            .given = "text/plain;a=\"b\tc\"",
            .written = "text/plain;a=\"b\tc\"",
            .type_name = "text",
            .subtype_name = "plain",
        },
        .{
            .given = "text/plain;a=\"b\" ",
            .written = "text/plain;a=b",
            .type_name = "text",
            .subtype_name = "plain",
        },
    };
    for (cases) |case| {
        const made = try function.call(rt, parse, mime_type, &.{text(rt, case.given)});
        try testing.expect(value_module.is_object(made));
        try expect_text(rt, try call_method(rt, made, "toString", &.{}), case.written);
        try expect_text(rt, try property(rt, made, "type"), case.type_name);
        try expect_text(rt, try property(rt, made, "subtype"), case.subtype_name);
        const essence = try property(rt, made, "essence");
        const joined = try string.concat(rt, text(rt, case.type_name), text(rt, "/"));
        const wanted = try string.concat(rt, joined, text(rt, case.subtype_name));
        try testing.expect(string.equals(rt, essence, wanted));
    }
}

test "MIMEType.parse gives null for a string with no valid type and subtype" {
    //
    // A string with an empty or invalid type or subtype, no slash, or a subtype
    // holding a code point outside the token class before its trailing whitespace
    // parses to null, including one holding a code point above 0xFF.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_classes(rt);
    const mime_type = try type_class(rt, state);
    const parse = try property(rt, mime_type, "parse");
    const cases = [_][]const u8{
        "text/pl ain",
        "text/ plain",
        "text /plain",
        "/plain",
        "text/",
        "text",
        "text/;a=b",
        "",
        " ",
        "text/plain/extra",
        "te\x01xt/plain",
        "text/pl\x01ain",
        "text/plain x",
        "t\xe9xt/plain",
    };
    for (cases) |given| {
        const made = try function.call(rt, parse, mime_type, &.{text(rt, given)});
        try testing.expectEqual(value_module.null_value, made);
    }
    const wide = string.string_from_utf16(rt, &.{ 't', 'e', 'x', 't', '/', 0x0100 });
    const made_wide = try function.call(rt, parse, mime_type, &.{wide});
    try testing.expectEqual(value_module.null_value, made_wide);
    const no_argument = try function.call(rt, parse, mime_type, &.{});
    try testing.expectEqual(value_module.null_value, no_argument);
    const number_argument = try function.call(
        rt,
        parse,
        mime_type,
        &.{value_module.from_number(42)},
    );
    try testing.expectEqual(value_module.null_value, number_argument);
}

test "the MIMEType constructor throws ERR_INVALID_MIME_SYNTAX with node's arguments" {
    //
    // An invalid type or subtype throws the error constructor with the production,
    // the whole string and the offset of the first invalid code point, or -1 when
    // the production was empty or the string ended inside it, giving node's
    // message.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_classes(rt);
    const mime_type = try type_class(rt, state);
    const cases = [_]struct {
        given: []const u8,
        production: []const u8,
        index: f64,
        message: []const u8,
    }{
        .{
            .given = "bad",
            .production = "type",
            .index = -1,
            .message = "The MIME syntax for a type in \"bad\" is invalid",
        },
        .{
            .given = "/plain",
            .production = "type",
            .index = -1,
            .message = "The MIME syntax for a type in \"/plain\" is invalid",
        },
        .{
            .given = "text/",
            .production = "subtype",
            .index = -1,
            .message = "The MIME syntax for a subtype in \"text/\" is invalid",
        },
        .{
            .given = "te xt/plain",
            .production = "type",
            .index = 2,
            .message = "The MIME syntax for a type in \"te xt/plain\" is invalid at 2",
        },
        .{
            .given = "text/pl ain",
            .production = "subtype",
            .index = 2,
            .message = "The MIME syntax for a subtype in \"text/pl ain\" is invalid at 2",
        },
        .{
            .given = "",
            .production = "type",
            .index = -1,
            .message = "The MIME syntax for a type in \"\" is invalid",
        },
        .{
            .given = "text/plain x",
            .production = "subtype",
            .index = 5,
            .message = "The MIME syntax for a subtype in \"text/plain x\" is invalid at 5",
        },
        .{
            .given = "t\xe9xt/plain",
            .production = "type",
            .index = 1,
            .message = "The MIME syntax for a type in \"t\xe9xt/plain\" is invalid at 1",
        },
    };
    for (cases) |case| {
        const thrown = try thrown_of_construct(rt, mime_type, &.{text(rt, case.given)});
        try expect_error(rt, thrown, "ERR_INVALID_MIME_SYNTAX", case.message);
        try expect_text(rt, try property(rt, thrown, "arg0"), case.production);
        try expect_text(rt, try property(rt, thrown, "arg1"), case.given);
        const index = try conversions.to_number(rt, try property(rt, thrown, "arg2"));
        try testing.expectEqual(case.index, index);
        const count = try conversions.to_number(rt, try property(rt, thrown, "argCount"));
        try testing.expectEqual(@as(f64, 3), count);
    }
    const no_argument = try thrown_of_construct(rt, mime_type, &.{});
    try expect_error(
        rt,
        no_argument,
        "ERR_INVALID_MIME_SYNTAX",
        "The MIME syntax for a type in \"undefined\" is invalid",
    );
}

test "the MIMEType constructor converts its string, then checks its second argument" {
    //
    // The first argument is converted to a string as a template substitution
    // converts it, so an object's toString runs and a symbol throws. A second
    // argument of null or undefined is accepted, any other second argument throws
    // ERR_ILLEGAL_CONSTRUCTOR after the conversion and before the string is
    // parsed, and further arguments are ignored.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_classes(rt);
    const mime_type = try type_class(rt, state);
    const log = node_shared.make_array(rt);
    const given = recording_value(rt, state, log, "convert", "text/plain");
    const made = try construct(rt, mime_type, &.{ given, value_module.null_value });
    try expect_text(rt, try call_method(rt, made, "toString", &.{}), "text/plain");
    try expect_log(rt, log, &.{"convert"});
    const html = text(rt, "text/html");
    const undefined_second = try construct(rt, mime_type, &.{ html, undefined_value });
    try expect_text(rt, try property(rt, undefined_second, "subtype"), "html");
    const css = text(rt, "text/css");
    const extra = try construct(rt, mime_type, &.{ css, undefined_value, text(rt, "x") });
    try expect_text(rt, try property(rt, extra, "subtype"), "css");
    const illegal_values = [_]Value{
        value_module.from_number(0),
        text(rt, ""),
        value_module.false_value,
        object.create_plain_object(rt),
    };
    for (illegal_values) |second| {
        const thrown = try thrown_of_construct(rt, mime_type, &.{ text(rt, "text/plain"), second });
        try expect_error(rt, thrown, "ERR_ILLEGAL_CONSTRUCTOR", "Illegal constructor");
        const count = try conversions.to_number(rt, try property(rt, thrown, "argCount"));
        try testing.expectEqual(@as(f64, 0), count);
    }
    const bad_log = node_shared.make_array(rt);
    const bad_given = recording_value(rt, state, bad_log, "convert", "not a mime type");
    const thrown_bad = try thrown_of_construct(
        rt,
        mime_type,
        &.{ bad_given, object.create_plain_object(rt) },
    );
    try expect_error(rt, thrown_bad, "ERR_ILLEGAL_CONSTRUCTOR", "Illegal constructor");
    try expect_log(rt, bad_log, &.{"convert"});
    const symbol_constructor = try node_shared.read_global(rt, "Symbol");
    const symbol_value = try function.call(
        rt,
        symbol_constructor,
        undefined_value,
        &.{text(rt, "given")},
    );
    const thrown_symbol = try thrown_of_construct(rt, mime_type, &.{symbol_value});
    const symbol_message = try property(rt, thrown_symbol, "message");
    try testing.expect(value_module.is_string(symbol_message));
    const parse = try property(rt, mime_type, "parse");
    const thrown_parse = try thrown_of_call(rt, parse, mime_type, &.{symbol_value});
    const parse_message = try property(rt, thrown_parse, "message");
    try testing.expect(string.equals(rt, symbol_message, parse_message));
}

test "MIMEParams holds entries in order, lowercasing names as ASCII" {
    //
    // A new MIMEParams holds no entries and stringifies to the empty string.
    // Setting, getting, checking and deleting lowercase the name as ASCII, a name
    // set again keeps its place, a deleted name set again goes last, getting a
    // missing name gives null, and names and values are converted to strings.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_classes(rt);
    const params = try make_params(rt, state);
    try expect_text(rt, try call_method(rt, params, "toString", &.{}), "");
    try testing.expectEqual(
        value_module.null_value,
        try call_method(rt, params, "get", &.{text(rt, "charset")}),
    );
    try testing.expectEqual(
        value_module.false_value,
        try call_method(rt, params, "has", &.{text(rt, "charset")}),
    );
    const set_result = try call_method(
        rt,
        params,
        "set",
        &.{ text(rt, "Charset"), text(rt, "UTF-8") },
    );
    try testing.expectEqual(undefined_value, set_result);
    _ = try call_method(rt, params, "set", &.{ text(rt, "boundary"), text(rt, "abc") });
    try expect_text(
        rt,
        try call_method(rt, params, "get", &.{text(rt, "CHARSET")}),
        "UTF-8",
    );
    try testing.expectEqual(
        value_module.true_value,
        try call_method(rt, params, "has", &.{text(rt, "Boundary")}),
    );
    try expect_text(
        rt,
        try call_method(rt, params, "toString", &.{}),
        "charset=UTF-8;boundary=abc",
    );
    _ = try call_method(rt, params, "set", &.{ text(rt, "charset"), text(rt, "latin1") });
    try expect_text(
        rt,
        try call_method(rt, params, "toString", &.{}),
        "charset=latin1;boundary=abc",
    );
    const delete_result = try call_method(rt, params, "delete", &.{text(rt, "CHARSET")});
    try testing.expectEqual(undefined_value, delete_result);
    try testing.expectEqual(
        value_module.null_value,
        try call_method(rt, params, "get", &.{text(rt, "charset")}),
    );
    _ = try call_method(rt, params, "set", &.{ text(rt, "charset"), text(rt, "utf-8") });
    try expect_text(
        rt,
        try call_method(rt, params, "toString", &.{}),
        "boundary=abc;charset=utf-8",
    );
    _ = try call_method(rt, params, "delete", &.{text(rt, "missing")});
    try expect_text(
        rt,
        try call_method(rt, params, "toString", &.{}),
        "boundary=abc;charset=utf-8",
    );
    _ = try call_method(
        rt,
        params,
        "set",
        &.{ value_module.from_number(42), value_module.from_number(7) },
    );
    try expect_text(rt, try call_method(rt, params, "get", &.{text(rt, "42")}), "7");
    const log = node_shared.make_array(rt);
    const name_value = recording_value(rt, state, log, "name", "X-Name");
    const held_value = recording_value(rt, state, log, "value", "held");
    _ = try call_method(rt, params, "set", &.{ name_value, held_value });
    try expect_log(rt, log, &.{ "name", "value" });
    try expect_text(rt, try call_method(rt, params, "get", &.{text(rt, "x-name")}), "held");
    _ = try call_method(rt, params, "set", &.{ text(rt, "empty"), text(rt, "") });
    try expect_text(rt, try call_method(rt, params, "get", &.{text(rt, "empty")}), "");
    const written = try call_method(rt, params, "toString", &.{});
    try expect_text(rt, written, "boundary=abc;charset=utf-8;42=7;x-name=held;empty=\"\"");
    const ignored = try construct(rt, try params_class(rt, state), &.{text(rt, "ignored")});
    try expect_text(rt, try call_method(rt, ignored, "toString", &.{}), "");
}

test "MIMEParams.set throws ERR_INVALID_MIME_SYNTAX for a bad name, then a bad value" {
    //
    // An empty name, a name holding a code point outside the HTTP token class and a
    // value holding a code point outside the HTTP quoted-string token class throw
    // with the production, the lowercased name or the value, and the offset of the
    // first invalid code point. The name is checked before the value, after both
    // are converted, and a tab or a code point up to 0xFF is a valid value.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_classes(rt);
    const params = try make_params(rt, state);
    const prototype = try property(rt, try params_class(rt, state), "prototype");
    const set_method = try property(rt, prototype, "set");
    const cases = [_]struct {
        name: []const u8,
        value: []const u8,
        production: []const u8,
        held: []const u8,
        index: f64,
        message: []const u8,
    }{
        .{
            .name = "",
            .value = "x",
            .production = "parameter name",
            .held = "",
            .index = -1,
            .message = "The MIME syntax for a parameter name in \"\" is invalid",
        },
        .{
            .name = "Bad Name",
            .value = "x",
            .production = "parameter name",
            .held = "bad name",
            .index = 3,
            .message = "The MIME syntax for a parameter name in \"bad name\" is invalid at 3",
        },
        .{
            .name = "a=b",
            .value = "x",
            .production = "parameter name",
            .held = "a=b",
            .index = 1,
            .message = "The MIME syntax for a parameter name in \"a=b\" is invalid at 1",
        },
        .{
            .name = "ok",
            .value = "a\x01b",
            .production = "parameter value",
            .held = "a\x01b",
            .index = 1,
            .message = "The MIME syntax for a parameter value in \"a\x01b\" is invalid at 1",
        },
        .{
            .name = "ok",
            .value = "\x7f",
            .production = "parameter value",
            .held = "\x7f",
            .index = 0,
            .message = "The MIME syntax for a parameter value in \"\x7f\" is invalid at 0",
        },
        .{
            .name = "bad name",
            .value = "\x01",
            .production = "parameter name",
            .held = "bad name",
            .index = 3,
            .message = "The MIME syntax for a parameter name in \"bad name\" is invalid at 3",
        },
    };
    for (cases) |case| {
        const thrown = try thrown_of_call(
            rt,
            set_method,
            params,
            &.{ text(rt, case.name), text(rt, case.value) },
        );
        try expect_error(rt, thrown, "ERR_INVALID_MIME_SYNTAX", case.message);
        try expect_text(rt, try property(rt, thrown, "arg0"), case.production);
        try expect_text(rt, try property(rt, thrown, "arg1"), case.held);
        const index = try conversions.to_number(rt, try property(rt, thrown, "arg2"));
        try testing.expectEqual(case.index, index);
    }
    const log = node_shared.make_array(rt);
    const name_value = recording_value(rt, state, log, "name", "bad name");
    const held_value = recording_value(rt, state, log, "value", "\x01");
    const thrown_order = try thrown_of_call(rt, set_method, params, &.{ name_value, held_value });
    try expect_error(
        rt,
        thrown_order,
        "ERR_INVALID_MIME_SYNTAX",
        "The MIME syntax for a parameter name in \"bad name\" is invalid at 3",
    );
    try expect_log(rt, log, &.{ "name", "value" });
    _ = try call_method(rt, params, "set", &.{ text(rt, "tab"), text(rt, "a\tb") });
    _ = try call_method(rt, params, "set", &.{ text(rt, "high"), text(rt, "\xe9") });
    try expect_text(
        rt,
        try call_method(rt, params, "toString", &.{}),
        "tab=\"a\tb\";high=\"\xe9\"",
    );
    const wide_name = string.string_from_utf16(rt, &.{ 'a', 0x0100 });
    const thrown_wide = try thrown_of_call(
        rt,
        set_method,
        params,
        &.{ wide_name, text(rt, "x") },
    );
    const wide_index = try conversions.to_number(rt, try property(rt, thrown_wide, "arg2"));
    try testing.expectEqual(@as(f64, 1), wide_index);
    const wide_value = string.string_from_utf16(rt, &.{0x0100});
    const thrown_value = try thrown_of_call(
        rt,
        set_method,
        params,
        &.{ text(rt, "ok"), wide_value },
    );
    const value_index = try conversions.to_number(rt, try property(rt, thrown_value, "arg2"));
    try testing.expectEqual(@as(f64, 0), value_index);
    try expect_text(
        rt,
        try call_method(rt, params, "toString", &.{}),
        "tab=\"a\tb\";high=\"\xe9\"",
    );
}

test "MIMEParams.toString quotes values outside the token class" {
    //
    // A value of token code points is written as it is, the empty value as two
    // quotes, and any other value in quotes with its quotes and backslashes
    // escaped, pairs joined by semicolons with no spaces.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_classes(rt);
    const params = try make_params(rt, state);
    const entries = [_][2][]const u8{
        .{ "token", "!#$%&'*+-.^_`|~09AZaz" },
        .{ "empty", "" },
        .{ "space", "a b" },
        .{ "quote", "a\"b" },
        .{ "solidus", "a\\b" },
        .{ "both", "\"\\" },
        .{ "equals", "a=b" },
        .{ "semicolon", "a;b" },
        .{ "comma", "a,b" },
        .{ "brackets", "(a)[b]{c}<d>@e" },
    };
    for (entries) |entry| {
        _ = try call_method(rt, params, "set", &.{ text(rt, entry[0]), text(rt, entry[1]) });
    }
    const written = try call_method(rt, params, "toString", &.{});
    try expect_text(
        rt,
        written,
        "token=!#$%&'*+-.^_`|~09AZaz;empty=\"\";space=\"a b\";quote=\"a\\\"b\";" ++
            "solidus=\"a\\\\b\";both=\"\\\"\\\\\";equals=\"a=b\";semicolon=\"a;b\";" ++
            "comma=\"a,b\";brackets=\"(a)[b]{c}<d>@e\"",
    );
}

//
// Returns the result of calling next on iterator `iterator` with `argument_value`,
// failing the test when the call throws.
//
fn iterator_next(rt: *Runtime, iterator: Value, argument_value: Value) !Value {
    return call_method(rt, iterator, "next", &.{argument_value});
}

//
// Checks that iterator result `result` holds the pair `name` and `value` and is
// not done.
//
fn expect_entry(rt: *Runtime, result: Value, name: []const u8, value: []const u8) !void {
    try testing.expectEqual(value_module.false_value, try property(rt, result, "done"));
    const pair = try property(rt, result, "value");
    try testing.expectEqual(@as(u64, 2), try node_shared.array_length(rt, pair));
    try expect_text(rt, try node_shared.array_at(rt, pair, 0), name);
    try expect_text(rt, try node_shared.array_at(rt, pair, 1), value);
}

//
// Checks that iterator result `result` is done and holds `value`.
//
fn expect_done(rt: *Runtime, result: Value, value: Value) !void {
    try testing.expectEqual(value_module.true_value, try property(rt, result, "done"));
    try testing.expectEqual(value, try property(rt, result, "value"));
}

test "entries, keys and values generate the parameters in order" {
    //
    // Each generator yields the parameters as they are reached, so a parameter set
    // or deleted during iteration shows as the map's iterator shows it, the
    // generator's prototype is the method's prototype object, and its Symbol.iterator
    // gives the generator itself.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_classes(rt);
    const params = try make_params(rt, state);
    _ = try call_method(rt, params, "set", &.{ text(rt, "a"), text(rt, "1") });
    _ = try call_method(rt, params, "set", &.{ text(rt, "b"), text(rt, "2") });
    const prototype = try property(rt, try params_class(rt, state), "prototype");
    const entries_method = try property(rt, prototype, "entries");
    const entries = try call_method(rt, params, "entries", &.{});
    try testing.expectEqual(
        try property(rt, entries_method, "prototype"),
        try object.get_prototype_of(rt, entries),
    );
    const iterator_symbol = runtime_state.well_known_symbol(rt, .iterator);
    const iterator_method = try object.get_property(rt, entries, iterator_symbol);
    const itself = try function.call(rt, iterator_method, entries, &.{});
    try testing.expectEqual(entries, itself);
    try expect_entry(rt, try iterator_next(rt, entries, undefined_value), "a", "1");
    _ = try call_method(rt, params, "set", &.{ text(rt, "c"), text(rt, "3") });
    _ = try call_method(rt, params, "delete", &.{text(rt, "b")});
    try expect_entry(rt, try iterator_next(rt, entries, undefined_value), "c", "3");
    try expect_done(rt, try iterator_next(rt, entries, undefined_value), undefined_value);
    try expect_done(rt, try iterator_next(rt, entries, undefined_value), undefined_value);
    const keys = try call_method(rt, params, "keys", &.{});
    const first_key = try iterator_next(rt, keys, undefined_value);
    try testing.expectEqual(value_module.false_value, try property(rt, first_key, "done"));
    try expect_text(rt, try property(rt, first_key, "value"), "a");
    const second_key = try iterator_next(rt, keys, undefined_value);
    try expect_text(rt, try property(rt, second_key, "value"), "c");
    try expect_done(rt, try iterator_next(rt, keys, undefined_value), undefined_value);
    const values = try call_method(rt, params, "values", &.{});
    const first_value = try iterator_next(rt, values, undefined_value);
    try expect_text(rt, try property(rt, first_value, "value"), "1");
    const second_value = try iterator_next(rt, values, undefined_value);
    try expect_text(rt, try property(rt, second_value, "value"), "3");
    try expect_done(rt, try iterator_next(rt, values, undefined_value), undefined_value);
    const through_symbol = try function.call(
        rt,
        try object.get_property(rt, params, iterator_symbol),
        params,
        &.{},
    );
    try expect_entry(rt, try iterator_next(rt, through_symbol, undefined_value), "a", "1");
    const empty = try make_params(rt, state);
    const empty_entries = try call_method(rt, empty, "entries", &.{});
    try expect_done(rt, try iterator_next(rt, empty_entries, undefined_value), undefined_value);
}

test "the parameter generators wait, and return and throw as generators do" {
    //
    // Calling a generator method on another value gives a generator without
    // throwing; its first next throws the receiver TypeError, return before the
    // first next gives the return value done, and throw before the first next
    // throws its argument. Return and throw after a yield finish the generator,
    // throw naming the missing throw method of the map's iterator, and a finished
    // generator answers next, return and throw as a finished generator does.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_classes(rt);
    const params = try make_params(rt, state);
    _ = try call_method(rt, params, "set", &.{ text(rt, "a"), text(rt, "1") });
    const prototype = try property(rt, try params_class(rt, state), "prototype");
    const entries_method = try property(rt, prototype, "entries");
    const other = object.create_plain_object(rt);
    const bad = try function.call(rt, entries_method, other, &.{});
    try testing.expect(value_module.is_object(bad));
    const bad_next = try property(rt, bad, "next");
    const thrown_bad = try thrown_of_call(rt, bad_next, bad, &.{});
    try expect_error(rt, thrown_bad, null, "Receiver must be an instance of class MIMEParams");
    try expect_done(rt, try iterator_next(rt, bad, undefined_value), undefined_value);
    const returned_early = try function.call(rt, entries_method, other, &.{});
    const early_result = try call_method(
        rt,
        returned_early,
        "return",
        &.{value_module.from_number(7)},
    );
    try expect_done(rt, early_result, value_module.from_number(7));
    try expect_done(rt, try iterator_next(rt, returned_early, undefined_value), undefined_value);
    const thrown_early = try function.call(rt, entries_method, other, &.{});
    const marker = text(rt, "marker");
    const throw_method = try property(rt, thrown_early, "throw");
    const thrown_marker = try thrown_of_call(rt, throw_method, thrown_early, &.{marker});
    try testing.expectEqual(marker, thrown_marker);
    const returned = try call_method(rt, params, "entries", &.{});
    try expect_entry(rt, try iterator_next(rt, returned, undefined_value), "a", "1");
    const return_result = try call_method(rt, returned, "return", &.{value_module.from_number(9)});
    try expect_done(rt, return_result, value_module.from_number(9));
    try expect_done(rt, try iterator_next(rt, returned, undefined_value), undefined_value);
    const return_again = try call_method(rt, returned, "return", &.{value_module.from_number(10)});
    try expect_done(rt, return_again, value_module.from_number(10));
    const thrown_into = try call_method(rt, params, "entries", &.{});
    try expect_entry(rt, try iterator_next(rt, thrown_into, undefined_value), "a", "1");
    const into_throw = try property(rt, thrown_into, "throw");
    const thrown_missing = try thrown_of_call(rt, into_throw, thrown_into, &.{marker});
    const missing_message = try property(rt, thrown_missing, "message");
    try testing.expect(value_module.is_string(missing_message));
    const missing_text = "The iterator does not provide a 'throw' method";
    var message_matches = string.equals_latin1(rt, missing_message, missing_text);
    if (string.equals_latin1(rt, missing_message, missing_text ++ ".")) {
        message_matches = true;
    }
    try testing.expect(message_matches);
    try expect_done(rt, try iterator_next(rt, thrown_into, undefined_value), undefined_value);
    const finished_throw = try property(rt, thrown_into, "throw");
    const thrown_finished = try thrown_of_call(rt, finished_throw, thrown_into, &.{marker});
    try testing.expectEqual(marker, thrown_finished);
}

test "a generator's prototype comes from the method's prototype property" {
    //
    // Replacing entries.prototype makes the next generator inherit from the
    // replacement, and a prototype that is no object falls back to
    // Generator.prototype, as calling a generator function makes its generator.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_classes(rt);
    const params = try make_params(rt, state);
    const prototype = try property(rt, try params_class(rt, state), "prototype");
    const entries_method = try property(rt, prototype, "entries");
    const original = try property(rt, entries_method, "prototype");
    const replacement = object.create_plain_object(rt);
    try node_shared.set_property(rt, entries_method, "prototype", replacement);
    const replaced = try call_method(rt, params, "entries", &.{});
    try testing.expectEqual(replacement, try object.get_prototype_of(rt, replaced));
    try node_shared.set_property(rt, entries_method, "prototype", value_module.from_number(42));
    const fallen_back = try call_method(rt, params, "entries", &.{});
    const generator_prototype = runtime_state.intrinsic(rt, .generator_prototype);
    try testing.expectEqual(generator_prototype, try object.get_prototype_of(rt, fallen_back));
    try node_shared.set_property(rt, entries_method, "prototype", original);
    const restored = try call_method(rt, params, "entries", &.{});
    try testing.expectEqual(original, try object.get_prototype_of(rt, restored));
}

test "MIMEParams methods throw on a receiver the class did not make" {
    //
    // Delete, get, has, set and toString throw the receiver TypeError on an object
    // the class did not make and on a primitive, and name MIMEParams for undefined
    // and null, before converting any argument.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_classes(rt);
    const prototype = try property(rt, try params_class(rt, state), "prototype");
    const names = [_][]const u8{ "delete", "get", "has", "set", "toString" };
    const receivers = [_]Value{
        object.create_plain_object(rt),
        text(rt, "receiver"),
        value_module.from_number(1),
        value_module.true_value,
    };
    for (names) |name| {
        const method = try property(rt, prototype, name);
        for (receivers) |receiver| {
            const thrown = try thrown_of_call(
                rt,
                method,
                receiver,
                &.{ text(rt, "a"), text(rt, "b") },
            );
            try expect_error(
                rt,
                thrown,
                null,
                "Receiver must be an instance of class MIMEParams",
            );
        }
        const thrown_undefined = try thrown_of_call(rt, method, undefined_value, &.{text(rt, "a")});
        try expect_error(
            rt,
            thrown_undefined,
            null,
            "Cannot read properties of undefined (reading 'MIMEParams')",
        );
        const null_receiver = value_module.null_value;
        const thrown_null = try thrown_of_call(rt, method, null_receiver, &.{text(rt, "a")});
        try expect_error(
            rt,
            thrown_null,
            null,
            "Cannot read properties of null (reading 'MIMEParams')",
        );
    }
    const log = node_shared.make_array(rt);
    const given = recording_value(rt, state, log, "convert", "a");
    const get_method = try property(rt, prototype, "get");
    const other = object.create_plain_object(rt);
    _ = try thrown_of_call(rt, get_method, other, &.{given});
    try expect_log(rt, log, &.{});
    const mime_type = try make_type(rt, state, "text/plain");
    const thrown_type_receiver = try thrown_of_call(rt, get_method, mime_type, &.{text(rt, "a")});
    try expect_error(
        rt,
        thrown_type_receiver,
        null,
        "Receiver must be an instance of class MIMEParams",
    );
}

test "the type and subtype accessors read, write and validate" {
    //
    // The getters give the lowercased type and subtype, the setters convert,
    // validate against the HTTP token class and store the value lowercased, and
    // essence and toString follow the new values while the parameters stay.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_classes(rt);
    const made = try make_type(rt, state, "text/plain;charset=utf-8");
    try node_shared.set_property(rt, made, "type", text(rt, "Application"));
    try expect_text(rt, try property(rt, made, "type"), "application");
    try node_shared.set_property(rt, made, "subtype", text(rt, "JSON"));
    try expect_text(rt, try property(rt, made, "subtype"), "json");
    try expect_text(rt, try property(rt, made, "essence"), "application/json");
    try expect_text(
        rt,
        try call_method(rt, made, "toString", &.{}),
        "application/json;charset=utf-8",
    );
    const prototype = try property(rt, try type_class(rt, state), "prototype");
    const type_descriptor = try descriptor_of(rt, prototype, text(rt, "type"));
    const type_setter = try property(rt, type_descriptor, "set");
    const cases = [_]struct {
        given: []const u8,
        production: []const u8,
        index: f64,
        message: []const u8,
    }{
        .{
            .given = "",
            .production = "type",
            .index = -1,
            .message = "The MIME syntax for a type in \"\" is invalid",
        },
        .{
            .given = "bad type",
            .production = "type",
            .index = 3,
            .message = "The MIME syntax for a type in \"bad type\" is invalid at 3",
        },
        .{
            .given = "a/b",
            .production = "type",
            .index = 1,
            .message = "The MIME syntax for a type in \"a/b\" is invalid at 1",
        },
    };
    for (cases) |case| {
        const thrown = try thrown_of_call(rt, type_setter, made, &.{text(rt, case.given)});
        try expect_error(rt, thrown, "ERR_INVALID_MIME_SYNTAX", case.message);
        try expect_text(rt, try property(rt, thrown, "arg0"), case.production);
        const index = try conversions.to_number(rt, try property(rt, thrown, "arg2"));
        try testing.expectEqual(case.index, index);
    }
    try expect_text(rt, try property(rt, made, "type"), "application");
    const subtype_descriptor = try descriptor_of(rt, prototype, text(rt, "subtype"));
    const subtype_setter = try property(rt, subtype_descriptor, "set");
    const thrown_subtype = try thrown_of_call(
        rt,
        subtype_setter,
        made,
        &.{text(rt, "bad subtype")},
    );
    try expect_error(
        rt,
        thrown_subtype,
        "ERR_INVALID_MIME_SYNTAX",
        "The MIME syntax for a subtype in \"bad subtype\" is invalid at 3",
    );
    const log = node_shared.make_array(rt);
    const given = recording_value(rt, state, log, "convert", "Text");
    _ = try function.call(rt, type_setter, made, &.{given});
    try expect_log(rt, log, &.{"convert"});
    try expect_text(rt, try property(rt, made, "type"), "text");
    const params = try property(rt, made, "params");
    try testing.expectEqual(params, try property(rt, made, "params"));
    try expect_text(rt, try call_method(rt, params, "get", &.{text(rt, "charset")}), "utf-8");
}

test "MIMEType getters, setters and toString throw on another receiver" {
    //
    // Each getter and toString throws the private member TypeError naming the
    // member it reads first, each setter validates its value before the receiver
    // and then throws the private member write TypeError, and undefined and null
    // receivers are named in the message.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_classes(rt);
    const prototype = try property(rt, try type_class(rt, state), "prototype");
    const other = object.create_plain_object(rt);
    const getters = [_]struct {
        name: []const u8,
        member: []const u8,
    }{
        .{
            .name = "type",
            .member = "#type",
        },
        .{
            .name = "subtype",
            .member = "#subtype",
        },
        .{
            .name = "essence",
            .member = "#type",
        },
        .{
            .name = "params",
            .member = "#parameters",
        },
    };
    for (getters) |getter| {
        const descriptor = try descriptor_of(rt, prototype, text(rt, getter.name));
        const get_function = try property(rt, descriptor, "get");
        const thrown = try thrown_of_call(rt, get_function, other, &.{});
        var message: []const u8 = "Cannot read private member #type from an object " ++
            "whose class did not declare it";
        if (std.mem.eql(u8, getter.member, "#subtype")) {
            message = "Cannot read private member #subtype from an object " ++
                "whose class did not declare it";
        }
        if (std.mem.eql(u8, getter.member, "#parameters")) {
            message = "Cannot read private member #parameters from an object " ++
                "whose class did not declare it";
        }
        try expect_error(rt, thrown, null, message);
        const thrown_undefined = try thrown_of_call(rt, get_function, undefined_value, &.{});
        var undefined_message: []const u8 = "Cannot read properties of undefined " ++
            "(reading '#type')";
        if (std.mem.eql(u8, getter.member, "#subtype")) {
            undefined_message = "Cannot read properties of undefined (reading '#subtype')";
        }
        if (std.mem.eql(u8, getter.member, "#parameters")) {
            undefined_message = "Cannot read properties of undefined (reading '#parameters')";
        }
        try expect_error(rt, thrown_undefined, null, undefined_message);
        const thrown_primitive = try thrown_of_call(rt, get_function, text(rt, "x"), &.{});
        try expect_error(rt, thrown_primitive, null, message);
    }
    const to_string = try property(rt, prototype, "toString");
    const thrown_to_string = try thrown_of_call(rt, to_string, other, &.{});
    try expect_error(
        rt,
        thrown_to_string,
        null,
        "Cannot read private member #type from an object whose class did not declare it",
    );
    const setters = [_]struct {
        name: []const u8,
        member: []const u8,
    }{
        .{
            .name = "type",
            .member = "#type",
        },
        .{
            .name = "subtype",
            .member = "#subtype",
        },
    };
    for (setters) |setter| {
        const descriptor = try descriptor_of(rt, prototype, text(rt, setter.name));
        const set_function = try property(rt, descriptor, "set");
        const thrown = try thrown_of_call(rt, set_function, other, &.{text(rt, "text")});
        var message: []const u8 = "Cannot write private member #type to an object " ++
            "whose class did not declare it";
        if (std.mem.eql(u8, setter.member, "#subtype")) {
            message = "Cannot write private member #subtype to an object " ++
                "whose class did not declare it";
        }
        try expect_error(rt, thrown, null, message);
        const thrown_invalid = try thrown_of_call(
            rt,
            set_function,
            other,
            &.{text(rt, "bad value")},
        );
        const code = try property(rt, thrown_invalid, "code");
        try expect_text(rt, code, "ERR_INVALID_MIME_SYNTAX");
        const thrown_undefined = try thrown_of_call(
            rt,
            set_function,
            undefined_value,
            &.{text(rt, "text")},
        );
        var undefined_message: []const u8 = "Cannot set properties of undefined " ++
            "(setting '#type')";
        if (std.mem.eql(u8, setter.member, "#subtype")) {
            undefined_message = "Cannot set properties of undefined (setting '#subtype')";
        }
        try expect_error(rt, thrown_undefined, null, undefined_message);
        const thrown_null = try thrown_of_call(
            rt,
            set_function,
            value_module.null_value,
            &.{text(rt, "text")},
        );
        var null_message: []const u8 = "Cannot set properties of null (setting '#type')";
        if (std.mem.eql(u8, setter.member, "#subtype")) {
            null_message = "Cannot set properties of null (setting '#subtype')";
        }
        try expect_error(rt, thrown_null, null, null_message);
    }
    const params = try make_params(rt, state);
    const type_descriptor = try descriptor_of(rt, prototype, text(rt, "type"));
    const type_getter = try property(rt, type_descriptor, "get");
    const thrown_params_receiver = try thrown_of_call(rt, type_getter, params, &.{});
    try expect_error(
        rt,
        thrown_params_receiver,
        null,
        "Cannot read private member #type from an object whose class did not declare it",
    );
}

test "a MIMEType's parameters are the same object, parsed on first use" {
    //
    // The params getter gives the same MIMEParams instance on every read, changes
    // through it show in the MIMEType's string, and a parameter string the parser
    // leaves entries out of gives only the entries it kept, once they are read.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_classes(rt);
    const made = try make_type(rt, state, "text/plain;a=b;a=c;bad;empty=");
    const params = try property(rt, made, "params");
    try testing.expectEqual(params, try property(rt, made, "params"));
    try expect_text(rt, try call_method(rt, params, "toString", &.{}), "a=b");
    _ = try call_method(rt, params, "set", &.{ text(rt, "d"), text(rt, "e f") });
    try expect_text(
        rt,
        try call_method(rt, made, "toString", &.{}),
        "text/plain;a=b;d=\"e f\"",
    );
    _ = try call_method(rt, params, "delete", &.{text(rt, "a")});
    _ = try call_method(rt, params, "delete", &.{text(rt, "d")});
    try expect_text(rt, try call_method(rt, made, "toString", &.{}), "text/plain");
}

test "MIMEType.toString uses the MIMEParams toString it captured" {
    //
    // Replacing MIMEParams.prototype.toString after the module evaluated changes
    // what calling toString on the parameters gives, and not what the MIMEType's
    // toString gives, as the JavaScript method called the function it captured.
    // JSON.stringify gives each class's string through its toJSON.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_classes(rt);
    const made = try make_type(rt, state, "text/plain;a=b");
    const params = try property(rt, made, "params");
    const json = try node_shared.read_global(rt, "JSON");
    const stringify = try property(rt, json, "stringify");
    const type_json = try function.call(rt, stringify, json, &.{made});
    try expect_text(rt, type_json, "\"text/plain;a=b\"");
    const params_json = try function.call(rt, stringify, json, &.{params});
    try expect_text(rt, params_json, "\"a=b\"");
    const prototype = try property(rt, try params_class(rt, state), "prototype");
    const log = node_shared.make_array(rt);
    const holder = node_shared.make_state(rt);
    node_shared.state_set(rt, holder, "log", log);
    node_shared.state_set(rt, holder, "label", text(rt, "replaced"));
    node_shared.state_set(rt, holder, "result", text(rt, "replaced"));
    const replacement = node_shared.make_plain_function(
        rt,
        recording_to_string_body,
        "toString",
        0,
        holder,
    );
    try node_shared.set_property(rt, prototype, "toString", replacement);
    try expect_text(rt, try call_method(rt, params, "toString", &.{}), "replaced");
    try expect_log(rt, log, &.{"replaced"});
    try expect_text(rt, try call_method(rt, made, "toString", &.{}), "text/plain;a=b");
    try expect_log(rt, log, &.{"replaced"});
}

test "constructing with another new.target uses its prototype" {
    //
    // Reflect.construct with a new.target whose prototype inherits from the
    // class's prototype gives an instance inheriting from that prototype, as a
    // subclass constructor's instance does, still holding its state; a new.target
    // whose prototype is no object falls back to Object.prototype. MIMEType.parse
    // gives an instance of MIMEType itself whatever its receiver is.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_classes(rt);
    const reflect = try node_shared.read_global(rt, "Reflect");
    const reflect_construct = try property(rt, reflect, "construct");
    const mime_type = try type_class(rt, state);
    const type_prototype = try property(rt, mime_type, "prototype");
    const subclass_prototype = object.create_object(rt, type_prototype);
    const holder = node_shared.make_state(rt);
    const new_target = node_shared.make_plain_function(
        rt,
        recording_to_string_body,
        "Subclass",
        0,
        holder,
    );
    try node_shared.set_property(rt, new_target, "prototype", subclass_prototype);
    const arguments = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, arguments, text(rt, "text/plain;a=b"));
    const made = try function.call(
        rt,
        reflect_construct,
        reflect,
        &.{ mime_type, arguments, new_target },
    );
    try testing.expectEqual(subclass_prototype, try object.get_prototype_of(rt, made));
    try expect_text(rt, try property(rt, made, "type"), "text");
    const params = try property(rt, made, "params");
    const params_prototype = try property(rt, try params_class(rt, state), "prototype");
    try testing.expectEqual(params_prototype, try object.get_prototype_of(rt, params));
    try node_shared.set_property(rt, new_target, "prototype", value_module.from_number(42));
    const fallen_back = try function.call(
        rt,
        reflect_construct,
        reflect,
        &.{ mime_type, arguments, new_target },
    );
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    try testing.expectEqual(object_prototype, try object.get_prototype_of(rt, fallen_back));
    try testing.expectEqual(undefined_value, try property(rt, fallen_back, "essence"));
    const essence_descriptor = try descriptor_of(rt, type_prototype, text(rt, "essence"));
    const essence_getter = try property(rt, essence_descriptor, "get");
    const essence = try function.call(rt, essence_getter, fallen_back, &.{});
    try expect_text(rt, essence, "text/plain");
    const params_class_value = try params_class(rt, state);
    const empty_arguments = node_shared.make_array(rt);
    const made_params = try function.call(
        rt,
        reflect_construct,
        reflect,
        &.{ params_class_value, empty_arguments, new_target },
    );
    try testing.expectEqual(object_prototype, try object.get_prototype_of(rt, made_params));
    const set_method = try property(rt, params_prototype, "set");
    _ = try function.call(rt, set_method, made_params, &.{ text(rt, "a"), text(rt, "b") });
    const to_string_method = try property(rt, params_prototype, "toString");
    const written = try function.call(rt, to_string_method, made_params, &.{});
    try expect_text(rt, written, "a=b");
    const parse = try property(rt, mime_type, "parse");
    const parsed = try function.call(rt, parse, new_target, &.{text(rt, "text/html")});
    try testing.expectEqual(type_prototype, try object.get_prototype_of(rt, parsed));
}

test "the code point classes match the MIME Sniffing standard" {
    //
    // HTTP whitespace is space, tab, line feed and carriage return; an HTTP token
    // code point is the listed punctuation, a digit or an ASCII letter; an HTTP
    // quoted-string token code point is tab, printable ASCII or a code point from
    // 0x80 to 0xFF. Every token code point is a quoted-string token code point.
    //
    const whitespace = [_]u16{ 0x09, 0x0A, 0x0D, 0x20 };
    for (0..0x300) |index| {
        const unit: u16 = @intCast(index);
        var expected_whitespace = false;
        for (whitespace) |held| {
            if (unit == held) {
                expected_whitespace = true;
            }
        }
        try testing.expectEqual(expected_whitespace, node_mime.is_http_whitespace(unit));
        var expected_token = false;
        if (unit >= '0' and unit <= '9') {
            expected_token = true;
        }
        if (unit >= 'A' and unit <= 'Z') {
            expected_token = true;
        }
        if (unit >= 'a' and unit <= 'z') {
            expected_token = true;
        }
        const punctuation = "!#$%&'*+-.^_`|~";
        for (punctuation) |held| {
            if (unit == held) {
                expected_token = true;
            }
        }
        try testing.expectEqual(expected_token, node_mime.is_http_token(unit));
        var expected_quoted = false;
        if (unit == 0x09) {
            expected_quoted = true;
        }
        if (unit >= 0x20 and unit <= 0x7E) {
            expected_quoted = true;
        }
        if (unit >= 0x80 and unit <= 0xFF) {
            expected_quoted = true;
        }
        try testing.expectEqual(
            expected_quoted,
            node_mime.is_http_quoted_string_token(unit),
        );
        if (expected_token) {
            try testing.expect(expected_quoted);
        }
    }
}

test "find_invalid, ascii_lower and the value encoding helpers" {
    //
    // find_invalid gives the offset of the first code unit outside a class in a
    // range, or -1; ascii_lower lowercases ASCII capitals and leaves every other
    // code unit, wide ones included, as it was; escaping and encoding a parameter
    // value follow the rules MIMEParams.toString writes by.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const token_class: u32 = 1;
    const quoted_class: u32 = 2;
    try testing.expectEqual(
        @as(i64, -1),
        node_mime.find_invalid(rt, text(rt, "abc"), 0, 3, token_class),
    );
    try testing.expectEqual(
        @as(i64, 1),
        node_mime.find_invalid(rt, text(rt, "a c"), 0, 3, token_class),
    );
    try testing.expectEqual(
        @as(i64, -1),
        node_mime.find_invalid(rt, text(rt, "a c"), 0, 3, quoted_class),
    );
    try testing.expectEqual(
        @as(i64, 1),
        node_mime.find_invalid(rt, text(rt, "xxa c"), 2, 5, token_class),
    );
    try testing.expectEqual(
        @as(i64, -1),
        node_mime.find_invalid(rt, text(rt, ""), 0, 0, token_class),
    );
    const wide = string.string_from_utf16(rt, &.{ 'A', 0x0130, 'Z', 0xD83D, 0xDE00 });
    try testing.expectEqual(@as(i64, 1), node_mime.find_invalid(rt, wide, 0, 5, quoted_class));
    try expect_units(rt, node_mime.ascii_lower(rt, wide), &.{ 'a', 0x0130, 'z', 0xD83D, 0xDE00 });
    const already = text(rt, "already-lower");
    try testing.expectEqual(already, node_mime.ascii_lower(rt, already));
    try expect_text(rt, node_mime.ascii_lower(rt, text(rt, "AbC-XYz")), "abc-xyz");
    try expect_text(rt, node_mime.ascii_lower(rt, text(rt, "")), "");
    try expect_text(
        rt,
        try node_mime.escape_quote_or_solidus(rt, text(rt, "a\"b\\c")),
        "a\\\"b\\\\c",
    );
    try expect_text(rt, try node_mime.escape_quote_or_solidus(rt, text(rt, "abc")), "abc");
    try expect_text(rt, try node_mime.encode_parameter_value(rt, text(rt, "")), "\"\"");
    try expect_text(rt, try node_mime.encode_parameter_value(rt, text(rt, "abc")), "abc");
    try expect_text(
        rt,
        try node_mime.encode_parameter_value(rt, text(rt, "a b")),
        "\"a b\"",
    );
}

test "parse_type_and_subtype and parse_parameters give their pieces directly" {
    //
    // The type and subtype parser gives the lowercased parts and where the
    // parameters sit, or the failed production and its invalid offset; the
    // parameter parser fills a map from a range of a string, keeping the first
    // parameter of a name; collecting a quoted value unescapes it and leaves the
    // position past its closing quote.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const parsed = node_mime.parse_type_and_subtype(rt, text(rt, " Text/PLAIN ;a=b "));
    try testing.expect(parsed.ok);
    try expect_text(rt, parsed.type_value, "text");
    try expect_text(rt, parsed.subtype_value, "plain");
    try testing.expectEqual(@as(u32, 13), parsed.params_start);
    try testing.expectEqual(@as(u32, 16), parsed.params_end);
    const no_params = node_mime.parse_type_and_subtype(rt, text(rt, "text/plain"));
    try testing.expect(no_params.ok);
    try testing.expectEqual(@as(u32, 11), no_params.params_start);
    try testing.expectEqual(@as(u32, 10), no_params.params_end);
    const failed = node_mime.parse_type_and_subtype(rt, text(rt, "text/pl ain"));
    try testing.expect(!failed.ok);
    try testing.expectEqualStrings("subtype", failed.production);
    try testing.expectEqual(@as(i64, 2), failed.invalid_index);
    const map = try node_shared.make_map(rt);
    const given = text(rt, "a=b;A=c;bad;d=\"e f\";empty=");
    try node_mime.parse_parameters(rt, given, 0, string.length_of(given), map);
    const size = try node_shared.property(rt, map, "size");
    try testing.expectEqual(@as(f64, 2), try conversions.to_number(rt, size));
    try expect_text(rt, try node_shared.call_map(rt, map, "get", &.{text(rt, "a")}), "b");
    try expect_text(rt, try node_shared.call_map(rt, map, "get", &.{text(rt, "d")}), "e f");
    const quoted = text(rt, "\"a\\\"b\";c=d");
    var position: u32 = 0;
    const collected = try node_mime.collect_quoted_value(
        rt,
        quoted,
        &position,
        string.length_of(quoted),
    );
    try expect_text(rt, collected, "a\"b");
    try testing.expectEqual(@as(u32, 6), position);
    const unterminated = text(rt, "\"ab\\");
    var end_position: u32 = 0;
    const collected_end = try node_mime.collect_quoted_value(
        rt,
        unterminated,
        &end_position,
        string.length_of(unterminated),
    );
    try expect_text(rt, collected_end, "ab\\");
    try testing.expectEqual(@as(u32, 4), end_position);
}

test "wide and lone-surrogate names and values follow the code unit rules" {
    //
    // A name holding a code point above 0xFF never matches a parameter, a value
    // holding one is rejected by set and left out by parsing, and ASCII lowering
    // leaves wide code units in a name as they were when it is looked up.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_classes(rt);
    const params = try make_params(rt, state);
    _ = try call_method(rt, params, "set", &.{ text(rt, "a"), text(rt, "b") });
    const wide_name = string.string_from_utf16(rt, &.{ 'A', 0x0100 });
    try testing.expectEqual(
        value_module.null_value,
        try call_method(rt, params, "get", &.{wide_name}),
    );
    try testing.expectEqual(
        value_module.false_value,
        try call_method(rt, params, "has", &.{wide_name}),
    );
    _ = try call_method(rt, params, "delete", &.{wide_name});
    try expect_text(rt, try call_method(rt, params, "toString", &.{}), "a=b");
    const lone = string.string_from_utf16(rt, &.{0xD800});
    const prototype = try property(rt, try params_class(rt, state), "prototype");
    const set_method = try property(rt, prototype, "set");
    const thrown = try thrown_of_call(rt, set_method, params, &.{ text(rt, "ok"), lone });
    const index = try conversions.to_number(rt, try property(rt, thrown, "arg2"));
    try testing.expectEqual(@as(f64, 0), index);
    const given = string.string_from_utf16(
        rt,
        &.{ 't', 'e', 'x', 't', '/', 'p', 'l', 'a', 'i', 'n', ';', 'a', '=', 0x0100 },
    );
    const mime_type = try type_class(rt, state);
    const made = try construct(rt, mime_type, &.{given});
    try expect_text(rt, try call_method(rt, made, "toString", &.{}), "text/plain");
}
