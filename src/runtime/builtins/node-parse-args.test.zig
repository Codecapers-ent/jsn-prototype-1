//
// Tests node-parse-args.zig: node's util.parseArgs over boolean, string and multiple
// options, short groups, long options with inline values, negated booleans, defaults,
// positionals, the option terminator and tokens, with the strict-mode errors and the
// configuration validation, against a full runtime with the real primordials, the real
// validators and error constructors from node:internal/errors and the real utils helpers
// standing as the module's dependencies, as evaluate_parse_args receives them.
// Inherited properties, non-string arguments, getter order and replaced prototype
// methods are covered, because the JavaScript module behaved for those through its
// primordials and own-property reads.
//

const std = @import("std");
const array_module = @import("../array.zig");
const define = @import("define.zig");
const function = @import("../function.zig");
const node_errors = @import("node-errors.zig");
const node_parse_args = @import("node-parse-args.zig");
const node_parse_args_utils = @import("node-parse-args-utils.zig");
const node_primordials = @import("node-primordials.zig");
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
const null_value = value_module.null_value;
const undefined_value = value_module.undefined_value;

//
// One field of an object a test builds: its name and the value it holds.
//
const Field = struct {
    //
    // The field's name.
    //
    name: []const u8,

    //
    // The field's value.
    //
    value: Value,
};

//
// Makes the parseArgs module state for a test runtime, from a fresh primordials object,
// a fresh errors state and a fresh utils state, as the module's dependencies give them.
//
fn make_state(rt: *Runtime) !Value {
    install_process(rt, &.{"/bin/program"});
    const primordials = try node_primordials.__make_primordials(rt);
    const errors_state = try node_errors.create_errors(rt);
    const validate_object = try node_shared.state_get(rt, errors_state, "validateObject");
    const utils_state = try node_parse_args_utils.create_parse_args_utils(
        rt,
        primordials,
        validate_object,
    );
    return node_parse_args.create_parse_args(rt, primordials, errors_state, utils_state);
}

//
// Defines a global process whose argv holds `argv`, which parseArgs reads when no args
// option is given.
//
fn install_process(rt: *Runtime, argv: []const []const u8) void {
    const process = object.create_plain_object(rt);
    const list = node_shared.make_array(rt);
    for (argv) |item| {
        array_module.append(rt, list, text(rt, item));
    }
    node_shared.define_data(rt, process, "argv", list, 7);
    node_shared.define_global(rt, "process", process, false);
}

//
// Returns a string value for ASCII text.
//
fn text(rt: *Runtime, bytes: []const u8) Value {
    return node_shared.text_value(rt, bytes);
}

//
// Returns a string value for UTF-8 text outside ASCII.
//
fn unicode_text(rt: *Runtime, bytes: []const u8) Value {
    return string.string_from_wtf8(rt, bytes);
}

//
// Returns a number value.
//
fn number(held: f64) Value {
    return value_module.from_number(held);
}

//
// Makes a plain object holding `fields` as enumerable own properties in order.
//
fn plain(rt: *Runtime, fields: []const Field) Value {
    const made = object.create_plain_object(rt);
    for (fields) |field| {
        node_shared.define_data(rt, made, field.name, field.value, attribute.default_data);
    }
    return made;
}

//
// Makes an object with `prototype` holding `fields` as enumerable own properties.
//
fn with_prototype(rt: *Runtime, prototype: Value, fields: []const Field) Value {
    const made = object.create_object(rt, prototype);
    for (fields) |field| {
        node_shared.define_data(rt, made, field.name, field.value, attribute.default_data);
    }
    return made;
}

//
// Makes an array holding `values` in order.
//
fn array_of(rt: *Runtime, values: []const Value) Value {
    return array_module.create_array_from(rt, values);
}

//
// Makes an array of strings from ASCII text pieces.
//
fn texts(rt: *Runtime, pieces: []const []const u8) Value {
    const made = node_shared.make_array(rt);
    for (pieces) |piece| {
        array_module.append(rt, made, text(rt, piece));
    }
    return made;
}

//
// Makes an option configuration object holding `fields` in order, starting with its
// type when the caller puts it first as node's examples do.
//
fn option(rt: *Runtime, fields: []const Field) Value {
    return plain(rt, fields);
}

//
// Makes a boolean option configuration, with a short option when `short` is not empty.
//
fn boolean_option(rt: *Runtime, short: []const u8) Value {
    const made = option(rt, &.{.{ .name = "type", .value = text(rt, "boolean") }});
    if (short.len > 0) {
        node_shared.define_data(rt, made, "short", text(rt, short), attribute.default_data);
    }
    return made;
}

//
// Makes a string option configuration, with a short option when `short` is not empty.
//
fn string_option(rt: *Runtime, short: []const u8) Value {
    const made = option(rt, &.{.{ .name = "type", .value = text(rt, "string") }});
    if (short.len > 0) {
        node_shared.define_data(rt, made, "short", text(rt, short), attribute.default_data);
    }
    return made;
}

//
// Returns property `name` of `target`, failing the test when reading it throws.
//
fn property(rt: *Runtime, target: Value, name: []const u8) !Value {
    return object.get_property(rt, target, define.key_of(rt, name));
}

//
// Calls parseArgs from the state with `config` and returns the result, failing the test
// when it throws.
//
fn parse(rt: *Runtime, state: Value, config: Value) !Value {
    const parse_args = try node_shared.state_get(rt, state, "parseArgs");
    return function.call(rt, parse_args, undefined_value, &.{config});
}

//
// Calls parseArgs from the state with `config` and returns the outcome, value or thrown
// value, for the cases that throw.
//
fn parse_outcome(rt: *Runtime, state: Value, config: Value) !test_runtime.Outcome {
    const parse_args = try node_shared.state_get(rt, state, "parseArgs");
    return test_runtime.outcome_of(
        rt,
        function.call(rt, parse_args, undefined_value, &.{config}),
    );
}


//
// Turns a void internal result into an Outcome, taking the pending exception when one
// was thrown, for the helpers that return no value.
//
fn outcome_void(rt: *Runtime, result: runtime_state.Thrown!void) test_runtime.Outcome {
    result catch {
        const thrown = rt.pending_exception;
        rt.pending_exception = undefined_value;
        return .{ .thrown = thrown };
    };
    return .{ .value = undefined_value };
}
//
// Checks that `value` is the string `expected`.
//
fn expect_text(rt: *Runtime, value: Value, expected: []const u8) !void {
    try testing.expect(string.equals_latin1(rt, value, expected));
}

//
// Checks that `outcome` threw an error with the name, code and message given, the code
// left unchecked when it is empty.
//
fn expect_thrown(
    rt: *Runtime,
    outcome: test_runtime.Outcome,
    name: []const u8,
    code: []const u8,
    message: []const u8,
) !void {
    switch (outcome) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| {
            try testing.expect(value_module.is_object(thrown));
            try expect_text(rt, try property(rt, thrown, "name"), name);
            if (code.len > 0) {
                try expect_text(rt, try property(rt, thrown, "code"), code);
            }
            try expect_text(rt, try property(rt, thrown, "message"), message);
        },
    }
}

//
// Returns the own enumerable string keys of `target` in order, through Object.keys.
//
fn keys_of(rt: *Runtime, target: Value) !Value {
    const object_constructor = try node_shared.read_global(rt, "Object");
    return node_shared.call_method(rt, object_constructor, "keys", &.{target});
}

//
// Checks that the own enumerable string keys of `target` are exactly `expected` in
// order.
//
fn expect_keys(rt: *Runtime, target: Value, expected: []const []const u8) !void {
    const keys = try keys_of(rt, target);
    try testing.expectEqual(@as(u64, @intCast(expected.len)), array_module.length_of(keys));
    for (expected, 0..) |name, index| {
        try expect_text(rt, array_module.dense_elements_of(keys)[index], name);
    }
}

//
// Checks that `list`, an array of strings, holds exactly `expected` in order.
//
fn expect_text_list(rt: *Runtime, list: Value, expected: []const []const u8) !void {
    try testing.expectEqual(@as(u64, @intCast(expected.len)), array_module.length_of(list));
    for (expected, 0..) |piece, index| {
        try expect_text(rt, array_module.dense_elements_of(list)[index], piece);
    }
}

//
// Checks one token object: its key order and its kind, name, rawName and index, with
// the name and rawName left unchecked when empty, for positional and terminator tokens.
//
fn expect_token(
    rt: *Runtime,
    token: Value,
    kind: []const u8,
    name: []const u8,
    raw_name: []const u8,
    index: f64,
) !void {
    try expect_text(rt, try property(rt, token, "kind"), kind);
    if (name.len > 0) {
        try expect_text(rt, try property(rt, token, "name"), name);
    }
    if (raw_name.len > 0) {
        try expect_text(rt, try property(rt, token, "rawName"), raw_name);
    }
    const given = value_module.to_number_unchecked(try property(rt, token, "index"));
    try testing.expectEqual(index, given);
}

//
// The getter a recording property runs: it adds its name to the recorded list its
// holder holds and returns the value its holder holds, so a test reads the order the
// module read the properties in.
//
fn recording_getter_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const holder = define.slots_of(call.callee)[0];
    const recorded = try node_shared.state_get(rt, holder, "recorded");
    const name = try node_shared.state_get(rt, holder, "name");
    array_module.append(rt, recorded, name);
    return node_shared.state_get(rt, holder, "value");
}

//
// Defines an enumerable accessor property `name` on `target` whose getter records the
// read in `recorded` and returns `value`.
//
fn define_recording(
    rt: *Runtime,
    target: Value,
    name: []const u8,
    value: Value,
    recorded: Value,
) void {
    const holder = node_shared.make_state(rt);
    node_shared.state_set(rt, holder, "recorded", recorded);
    node_shared.state_set(rt, holder, "name", text(rt, name));
    node_shared.state_set(rt, holder, "value", value);
    const getter = define.create_function(rt, recording_getter_body, define.key_of(rt, "get"), 0);
    define.slots_of(getter)[0] = holder;
    object.define_accessor_with_attributes(
        rt,
        target,
        define.key_of(rt, name),
        getter,
        undefined_value,
        attribute.enumerable | attribute.configurable,
    );
}

//
// Makes a symbol with the description `description`, through the global Symbol.
//
fn symbol_of(rt: *Runtime, description: []const u8) !Value {
    const constructor = try node_shared.read_global(rt, "Symbol");
    return function.call(rt, constructor, undefined_value, &.{text(rt, description)});
}

test "parseArgs keeps its name, length and arrow form" {
    //
    // parseArgs is named, has length zero because its parameter has a default, has no
    // prototype property and is not constructible, as the arrow function was. The frozen
    // empty object the default takes has a null prototype and is frozen. The name lists
    // hold the JavaScript module's imports in its order.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const parse_args = try node_shared.state_get(rt, state, "parseArgs");
    try expect_text(rt, try property(rt, parse_args, "name"), "parseArgs");
    const length = value_module.to_number_unchecked(try property(rt, parse_args, "length"));
    try testing.expectEqual(@as(f64, 0), length);
    try testing.expect(!object.is_constructor(parse_args));
    const has_prototype = try node_shared.call_method(
        rt,
        parse_args,
        "hasOwnProperty",
        &.{text(rt, "prototype")},
    );
    try testing.expectEqual(value_module.false_value, has_prototype);
    const constructed = test_runtime.outcome_of(
        rt,
        function.construct(rt, parse_args, &.{}, parse_args),
    );
    switch (constructed) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| {
            try expect_text(rt, try property(rt, thrown, "name"), "TypeError");
        },
    }
    const empty = try node_shared.state_get(rt, state, "kEmptyObject");
    try testing.expectEqual(null_value, try object.get_prototype_of(rt, empty));
    const object_constructor = try node_shared.read_global(rt, "Object");
    const frozen = try node_shared.call_method(rt, object_constructor, "isFrozen", &.{empty});
    try testing.expectEqual(value_module.true_value, frozen);
    try testing.expectEqual(@as(usize, 13), node_parse_args.primordial_names.len);
    try testing.expectEqualStrings(
        "ArrayPrototypeForEach",
        node_parse_args.primordial_names[0],
    );
    try testing.expectEqual(@as(usize, 11), node_parse_args.error_names.len);
    try testing.expectEqualStrings("validateArray", node_parse_args.error_names[0]);
    try testing.expectEqualStrings(
        "ERR_PARSE_ARGS_UNKNOWN_OPTION",
        node_parse_args.error_names[10],
    );
    try testing.expectEqual(@as(usize, 11), node_parse_args.utils_names.len);
    try testing.expectEqualStrings("findLongOptionForShort", node_parse_args.utils_names[0]);
    try testing.expectEqualStrings("optionsGetOwn", node_parse_args.utils_names[10]);
}

test "parseArgs with no config and with defaulted settings" {
    //
    // No config, an undefined config and an empty config parse no arguments into empty
    // values and positionals, with values first and positionals second and no tokens
    // key. Null settings take their defaults, inherited settings are left out, and a
    // null config throws reading its own properties.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const parse_args = try node_shared.state_get(rt, state, "parseArgs");
    const no_config = try function.call(rt, parse_args, undefined_value, &.{});
    try expect_keys(rt, no_config, &.{ "values", "positionals" });
    const values = try property(rt, no_config, "values");
    try testing.expectEqual(null_value, try object.get_prototype_of(rt, values));
    try expect_keys(rt, values, &.{});
    const positionals = try property(rt, no_config, "positionals");
    try testing.expectEqual(@as(u64, 0), array_module.length_of(positionals));
    const array_prototype = runtime_state.intrinsic(rt, .array_prototype);
    try testing.expectEqual(array_prototype, try object.get_prototype_of(rt, positionals));
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    try testing.expectEqual(object_prototype, try object.get_prototype_of(rt, no_config));
    const undefined_config = try parse(rt, state, undefined_value);
    try expect_keys(rt, undefined_config, &.{ "values", "positionals" });
    const empty_config = try parse(rt, state, plain(rt, &.{}));
    try expect_keys(rt, try property(rt, empty_config, "values"), &.{});
    const null_settings = try parse(rt, state, plain(rt, &.{
        .{ .name = "args", .value = null_value },
        .{ .name = "strict", .value = null_value },
        .{ .name = "allowPositionals", .value = null_value },
        .{ .name = "tokens", .value = null_value },
        .{ .name = "allowNegative", .value = null_value },
        .{ .name = "options", .value = null_value },
    }));
    try expect_keys(rt, null_settings, &.{ "values", "positionals" });
    const config_prototype = plain(rt, &.{
        .{ .name = "args", .value = texts(rt, &.{"--foo"}) },
        .{
            .name = "options",
            .value = plain(rt, &.{.{ .name = "foo", .value = boolean_option(rt, "") }}),
        },
    });
    const inherited = try parse(rt, state, with_prototype(rt, config_prototype, &.{}));
    try expect_keys(rt, try property(rt, inherited, "values"), &.{});
    const null_config = try parse_outcome(rt, state, null_value);
    try expect_thrown(
        rt,
        null_config,
        "TypeError",
        "",
        "Cannot convert undefined or null to object",
    );
    const number_config = try parse_outcome(rt, state, number(1));
    switch (number_config) {
        .value => |held| try expect_keys(rt, held, &.{ "values", "positionals" }),
        .thrown => return error.TestUnexpectedThrow,
    }
}

test "parseArgs parses boolean, string and multiple options with positionals" {
    //
    // The example the smoke test runs: a short boolean, a multiple string given twice
    // in its two forms and a positional, with the values in first-stored order. The
    // arguments array, the options and the config are left as they were.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const options = plain(rt, &.{
        .{ .name = "verbose", .value = boolean_option(rt, "v") },
        .{
            .name = "name",
            .value = option(rt, &.{
                .{ .name = "type", .value = text(rt, "string") },
                .{ .name = "default", .value = text(rt, "none") },
            }),
        },
        .{
            .name = "tag",
            .value = option(rt, &.{
                .{ .name = "type", .value = text(rt, "string") },
                .{ .name = "multiple", .value = value_module.true_value },
            }),
        },
    });
    const args = texts(rt, &.{ "-v", "--tag", "a", "--tag=b", "file" });
    const config = plain(rt, &.{
        .{ .name = "args", .value = args },
        .{ .name = "options", .value = options },
        .{ .name = "allowPositionals", .value = value_module.true_value },
    });
    const result = try parse(rt, state, config);
    const values = try property(rt, result, "values");
    try expect_keys(rt, values, &.{ "verbose", "tag", "name" });
    try testing.expectEqual(value_module.true_value, try property(rt, values, "verbose"));
    try expect_text_list(rt, try property(rt, values, "tag"), &.{ "a", "b" });
    try expect_text(rt, try property(rt, values, "name"), "none");
    try expect_text_list(rt, try property(rt, result, "positionals"), &.{"file"});
    try testing.expectEqual(@as(u64, 5), array_module.length_of(args));
    try expect_keys(rt, options, &.{ "verbose", "name", "tag" });
    try expect_keys(rt, config, &.{ "args", "options", "allowPositionals" });
    const repeated = try parse(rt, state, plain(rt, &.{
        .{ .name = "args", .value = texts(rt, &.{ "--name", "a", "--name", "b" }) },
        .{ .name = "options", .value = options },
    }));
    try expect_text(rt, try property(rt, try property(rt, repeated, "values"), "name"), "b");
}

test "parseArgs tokens carry kind, name, rawName, index, value and inlineValue" {
    //
    // With tokens asked for, the result gains a tokens key after positionals and each
    // option token holds its six fields in order, value and inlineValue present even
    // when undefined; positional and terminator tokens hold their fields in order; and
    // the index counts arguments, a taken value counting as its own argument and group
    // members sharing their group's index.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const options = plain(rt, &.{
        .{ .name = "foo", .value = string_option(rt, "f") },
        .{ .name = "verbose", .value = boolean_option(rt, "v") },
    });
    const result = try parse(rt, state, plain(rt, &.{
        .{
            .name = "args",
            .value = texts(rt, &.{ "--foo", "bar", "pos", "-v", "--", "x" }),
        },
        .{ .name = "options", .value = options },
        .{ .name = "allowPositionals", .value = value_module.true_value },
        .{ .name = "tokens", .value = value_module.true_value },
    }));
    try expect_keys(rt, result, &.{ "values", "positionals", "tokens" });
    const tokens = try property(rt, result, "tokens");
    try testing.expectEqual(@as(u64, 5), array_module.length_of(tokens));
    const elements = array_module.dense_elements_of(tokens);
    try expect_keys(
        rt,
        elements[0],
        &.{ "kind", "name", "rawName", "index", "value", "inlineValue" },
    );
    try expect_token(rt, elements[0], "option", "foo", "--foo", 0);
    try expect_text(rt, try property(rt, elements[0], "value"), "bar");
    try testing.expectEqual(value_module.false_value, try property(rt, elements[0], "inlineValue"));
    try expect_keys(rt, elements[1], &.{ "kind", "index", "value" });
    try expect_token(rt, elements[1], "positional", "", "", 2);
    try expect_text(rt, try property(rt, elements[1], "value"), "pos");
    try expect_token(rt, elements[2], "option", "verbose", "-v", 3);
    try testing.expectEqual(undefined_value, try property(rt, elements[2], "value"));
    try testing.expectEqual(undefined_value, try property(rt, elements[2], "inlineValue"));
    try expect_keys(rt, elements[3], &.{ "kind", "index" });
    try expect_token(rt, elements[3], "option-terminator", "", "", 4);
    try expect_token(rt, elements[4], "positional", "", "", 5);
    try expect_text(rt, try property(rt, elements[4], "value"), "x");
    const no_tokens = try parse(rt, state, plain(rt, &.{
        .{ .name = "args", .value = texts(rt, &.{"-v"}) },
        .{ .name = "options", .value = options },
        .{ .name = "tokens", .value = value_module.false_value },
    }));
    try expect_keys(rt, no_tokens, &.{ "values", "positionals" });
    const empty_tokens = try parse(rt, state, plain(rt, &.{
        .{ .name = "args", .value = texts(rt, &.{}) },
        .{ .name = "tokens", .value = value_module.true_value },
    }));
    try testing.expectEqual(
        @as(u64, 0),
        array_module.length_of(try property(rt, empty_tokens, "tokens")),
    );
}

test "parseArgs expands short option groups" {
    //
    // '-abfFILE' is a, b and f with the value FILE, '-abf' with a following value is a,
    // b and f taking it, a repeated boolean in a group collects when multiple, and an
    // unknown group member throws in strict mode naming its short form. Group members
    // share the group's index.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const options = plain(rt, &.{
        .{ .name = "a", .value = boolean_option(rt, "a") },
        .{ .name = "b", .value = boolean_option(rt, "b") },
        .{ .name = "foo", .value = string_option(rt, "f") },
        .{ .name = "c", .value = boolean_option(rt, "c") },
    });
    const grouped = try parse(rt, state, plain(rt, &.{
        .{ .name = "args", .value = texts(rt, &.{ "-abfFILE", "-c" }) },
        .{ .name = "options", .value = options },
        .{ .name = "tokens", .value = value_module.true_value },
    }));
    const values = try property(rt, grouped, "values");
    try expect_keys(rt, values, &.{ "a", "b", "foo", "c" });
    try expect_text(rt, try property(rt, values, "foo"), "FILE");
    const tokens = try property(rt, grouped, "tokens");
    const elements = array_module.dense_elements_of(tokens);
    try testing.expectEqual(@as(u64, 4), array_module.length_of(tokens));
    try expect_token(rt, elements[0], "option", "a", "-a", 0);
    try expect_token(rt, elements[1], "option", "b", "-b", 0);
    try expect_token(rt, elements[2], "option", "foo", "-f", 0);
    try expect_text(rt, try property(rt, elements[2], "value"), "FILE");
    try testing.expectEqual(value_module.true_value, try property(rt, elements[2], "inlineValue"));
    try expect_token(rt, elements[3], "option", "c", "-c", 1);
    const trailing = try parse(rt, state, plain(rt, &.{
        .{ .name = "args", .value = texts(rt, &.{ "-abf", "FILE" }) },
        .{ .name = "options", .value = options },
        .{ .name = "tokens", .value = value_module.true_value },
    }));
    const trailing_tokens = array_module.dense_elements_of(try property(rt, trailing, "tokens"));
    try expect_token(rt, trailing_tokens[2], "option", "foo", "-f", 0);
    try expect_text(rt, try property(rt, trailing_tokens[2], "value"), "FILE");
    try testing.expectEqual(
        value_module.false_value,
        try property(rt, trailing_tokens[2], "inlineValue"),
    );
    const multiple_options = plain(rt, &.{
        .{
            .name = "verbose",
            .value = option(rt, &.{
                .{ .name = "type", .value = text(rt, "boolean") },
                .{ .name = "short", .value = text(rt, "v") },
                .{ .name = "multiple", .value = value_module.true_value },
            }),
        },
    });
    const repeated = try parse(rt, state, plain(rt, &.{
        .{ .name = "args", .value = texts(rt, &.{"-vv"}) },
        .{ .name = "options", .value = multiple_options },
    }));
    const collected = try property(rt, try property(rt, repeated, "values"), "verbose");
    try testing.expectEqual(@as(u64, 2), array_module.length_of(collected));
    try testing.expectEqual(value_module.true_value, array_module.dense_elements_of(collected)[0]);
    try testing.expectEqual(value_module.true_value, array_module.dense_elements_of(collected)[1]);
    const unknown = try parse_outcome(rt, state, plain(rt, &.{
        .{ .name = "args", .value = texts(rt, &.{"-az"}) },
        .{ .name = "options", .value = options },
    }));
    try expect_thrown(
        rt,
        unknown,
        "TypeError",
        "ERR_PARSE_ARGS_UNKNOWN_OPTION",
        "Unknown option '-z'",
    );
}

test "parseArgs long and short option values in their written forms" {
    //
    // '--foo=bar', '--foo=' and '-f=x' give their inline values, '--=x' is a lone long
    // option named '=x', a lone '-' is positional, and everything after '--' is
    // positional even when it looks like an option.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const options = plain(rt, &.{
        .{ .name = "foo", .value = string_option(rt, "f") },
        .{ .name = "verbose", .value = boolean_option(rt, "v") },
    });
    const inline_result = try parse(rt, state, plain(rt, &.{
        .{ .name = "args", .value = texts(rt, &.{"--foo=bar"}) },
        .{ .name = "options", .value = options },
    }));
    try expect_text(rt, try property(rt, try property(rt, inline_result, "values"), "foo"), "bar");
    const empty_value = try parse(rt, state, plain(rt, &.{
        .{ .name = "args", .value = texts(rt, &.{"--foo="}) },
        .{ .name = "options", .value = options },
    }));
    try expect_text(rt, try property(rt, try property(rt, empty_value, "values"), "foo"), "");
    const short_equals = try parse(rt, state, plain(rt, &.{
        .{ .name = "args", .value = texts(rt, &.{"-f=x"}) },
        .{ .name = "options", .value = options },
    }));
    try expect_text(rt, try property(rt, try property(rt, short_equals, "values"), "foo"), "=x");
    const equals_name = try parse(rt, state, plain(rt, &.{
        .{ .name = "args", .value = texts(rt, &.{"--=x"}) },
        .{ .name = "options", .value = plain(rt, &.{}) },
        .{ .name = "strict", .value = value_module.false_value },
    }));
    const equals_values = try property(rt, equals_name, "values");
    try expect_keys(rt, equals_values, &.{"=x"});
    try testing.expectEqual(value_module.true_value, try property(rt, equals_values, "=x"));
    const lone_dash = try parse(rt, state, plain(rt, &.{
        .{ .name = "args", .value = texts(rt, &.{"-"}) },
        .{ .name = "options", .value = options },
        .{ .name = "allowPositionals", .value = value_module.true_value },
        .{ .name = "tokens", .value = value_module.true_value },
    }));
    try expect_text_list(rt, try property(rt, lone_dash, "positionals"), &.{"-"});
    const dash_tokens = array_module.dense_elements_of(try property(rt, lone_dash, "tokens"));
    try expect_token(rt, dash_tokens[0], "positional", "", "", 0);
    const terminated = try parse(rt, state, plain(rt, &.{
        .{ .name = "args", .value = texts(rt, &.{ "-v", "--", "--x", "-y" }) },
        .{ .name = "options", .value = options },
        .{ .name = "allowPositionals", .value = value_module.true_value },
        .{ .name = "tokens", .value = value_module.true_value },
    }));
    try expect_text_list(rt, try property(rt, terminated, "positionals"), &.{ "--x", "-y" });
    const terminated_tokens = array_module.dense_elements_of(
        try property(rt, terminated, "tokens"),
    );
    const terminated_count = array_module.length_of(try property(rt, terminated, "tokens"));
    try testing.expectEqual(@as(u64, 4), terminated_count);
    try expect_token(rt, terminated_tokens[1], "option-terminator", "", "", 1);
    try expect_token(rt, terminated_tokens[2], "positional", "", "", 2);
    try expect_token(rt, terminated_tokens[3], "positional", "", "", 3);
    const dash_value = try parse(rt, state, plain(rt, &.{
        .{ .name = "args", .value = texts(rt, &.{ "--foo", "-" }) },
        .{ .name = "options", .value = options },
    }));
    try expect_text(rt, try property(rt, try property(rt, dash_value, "values"), "foo"), "-");
    const inline_dash = try parse(rt, state, plain(rt, &.{
        .{ .name = "args", .value = texts(rt, &.{"--foo=-x"}) },
        .{ .name = "options", .value = options },
    }));
    try expect_text(rt, try property(rt, try property(rt, inline_dash, "values"), "foo"), "-x");
}

test "parseArgs negated boolean options with allowNegative" {
    //
    // '--no-foo' stores false under foo and renames its token, over a default of true;
    // a negated option that is unknown or configured as a string is an unknown option
    // in strict mode; a negated option with a value is a boolean given an argument;
    // without strict mode a negated string option stores false; and without
    // allowNegative the negated name is stored as written when strict mode is off.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const boolean_options = plain(rt, &.{
        .{
            .name = "foo",
            .value = option(rt, &.{
                .{ .name = "type", .value = text(rt, "boolean") },
                .{ .name = "default", .value = value_module.true_value },
            }),
        },
    });
    const negated = try parse(rt, state, plain(rt, &.{
        .{ .name = "args", .value = texts(rt, &.{"--no-foo"}) },
        .{ .name = "options", .value = boolean_options },
        .{ .name = "allowNegative", .value = value_module.true_value },
        .{ .name = "tokens", .value = value_module.true_value },
    }));
    try testing.expectEqual(
        value_module.false_value,
        try property(rt, try property(rt, negated, "values"), "foo"),
    );
    const negated_tokens = array_module.dense_elements_of(try property(rt, negated, "tokens"));
    try expect_token(rt, negated_tokens[0], "option", "foo", "--no-foo", 0);
    const string_options = plain(rt, &.{.{ .name = "foo", .value = string_option(rt, "") }});
    const negated_string = try parse_outcome(rt, state, plain(rt, &.{
        .{ .name = "args", .value = texts(rt, &.{"--no-foo"}) },
        .{ .name = "options", .value = string_options },
        .{ .name = "allowNegative", .value = value_module.true_value },
    }));
    try expect_thrown(
        rt,
        negated_string,
        "TypeError",
        "ERR_PARSE_ARGS_UNKNOWN_OPTION",
        "Unknown option '--no-foo'",
    );
    const negated_unknown = try parse_outcome(rt, state, plain(rt, &.{
        .{ .name = "args", .value = texts(rt, &.{"--no-bar"}) },
        .{ .name = "options", .value = boolean_options },
        .{ .name = "allowNegative", .value = value_module.true_value },
    }));
    try expect_thrown(
        rt,
        negated_unknown,
        "TypeError",
        "ERR_PARSE_ARGS_UNKNOWN_OPTION",
        "Unknown option '--no-bar'",
    );
    const negated_value = try parse_outcome(rt, state, plain(rt, &.{
        .{ .name = "args", .value = texts(rt, &.{"--no-foo=bar"}) },
        .{ .name = "options", .value = boolean_options },
        .{ .name = "allowNegative", .value = value_module.true_value },
    }));
    try expect_thrown(
        rt,
        negated_value,
        "TypeError",
        "ERR_PARSE_ARGS_INVALID_OPTION_VALUE",
        "Option '--foo' does not take an argument",
    );
    const negated_loose = try parse(rt, state, plain(rt, &.{
        .{ .name = "args", .value = texts(rt, &.{"--no-foo"}) },
        .{ .name = "options", .value = string_options },
        .{ .name = "allowNegative", .value = value_module.true_value },
        .{ .name = "strict", .value = value_module.false_value },
    }));
    try testing.expectEqual(
        value_module.false_value,
        try property(rt, try property(rt, negated_loose, "values"), "foo"),
    );
    const not_allowed = try parse(rt, state, plain(rt, &.{
        .{ .name = "args", .value = texts(rt, &.{"--no-foo"}) },
        .{ .name = "options", .value = boolean_options },
        .{ .name = "strict", .value = value_module.false_value },
    }));
    const not_allowed_values = try property(rt, not_allowed, "values");
    try expect_keys(rt, not_allowed_values, &.{ "no-foo", "foo" });
    const not_allowed_value = try property(rt, not_allowed_values, "no-foo");
    try testing.expectEqual(value_module.true_value, not_allowed_value);
    const configured_negated = plain(rt, &.{
        .{ .name = "no-foo", .value = boolean_option(rt, "") },
        .{ .name = "foo", .value = boolean_option(rt, "") },
    });
    const direct = try parse(rt, state, plain(rt, &.{
        .{ .name = "args", .value = texts(rt, &.{"--no-foo"}) },
        .{ .name = "options", .value = configured_negated },
        .{ .name = "allowNegative", .value = value_module.true_value },
    }));
    const direct_values = try property(rt, direct, "values");
    try expect_keys(rt, direct_values, &.{"foo"});
    try testing.expectEqual(value_module.false_value, try property(rt, direct_values, "foo"));
}

test "parseArgs strict mode errors" {
    //
    // An unknown option, a string option without its value, a boolean option with a
    // value, an option-like value after a string option in its long and short forms, a
    // '--' taken as a value and an unexpected positional each throw node's error with
    // node's message, the unknown-option message gaining the positional advice when
    // positionals are allowed.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const options = plain(rt, &.{
        .{ .name = "foo", .value = string_option(rt, "f") },
        .{ .name = "verbose", .value = boolean_option(rt, "v") },
    });
    const unknown = try parse_outcome(rt, state, plain(rt, &.{
        .{ .name = "args", .value = texts(rt, &.{"--nope"}) },
        .{ .name = "options", .value = options },
    }));
    try expect_thrown(
        rt,
        unknown,
        "TypeError",
        "ERR_PARSE_ARGS_UNKNOWN_OPTION",
        "Unknown option '--nope'",
    );
    const unknown_positional = try parse_outcome(rt, state, plain(rt, &.{
        .{ .name = "args", .value = texts(rt, &.{"--nope"}) },
        .{ .name = "options", .value = options },
        .{ .name = "allowPositionals", .value = value_module.true_value },
    }));
    try expect_thrown(
        rt,
        unknown_positional,
        "TypeError",
        "ERR_PARSE_ARGS_UNKNOWN_OPTION",
        "Unknown option '--nope'. To specify a positional argument starting with a " ++
            "'-', place it at the end of the command after '--', as in '-- \"--nope\"",
    );
    const missing = try parse_outcome(rt, state, plain(rt, &.{
        .{ .name = "args", .value = texts(rt, &.{"--foo"}) },
        .{ .name = "options", .value = options },
    }));
    try expect_thrown(
        rt,
        missing,
        "TypeError",
        "ERR_PARSE_ARGS_INVALID_OPTION_VALUE",
        "Option '-f, --foo <value>' argument missing",
    );
    const missing_no_short = try parse_outcome(rt, state, plain(rt, &.{
        .{ .name = "args", .value = texts(rt, &.{"-f"}) },
        .{ .name = "options", .value = plain(rt, &.{
            .{ .name = "f", .value = string_option(rt, "") },
        }) },
    }));
    try expect_thrown(
        rt,
        missing_no_short,
        "TypeError",
        "ERR_PARSE_ARGS_INVALID_OPTION_VALUE",
        "Option '--f <value>' argument missing",
    );
    const boolean_value = try parse_outcome(rt, state, plain(rt, &.{
        .{ .name = "args", .value = texts(rt, &.{"--verbose=bar"}) },
        .{ .name = "options", .value = options },
    }));
    try expect_thrown(
        rt,
        boolean_value,
        "TypeError",
        "ERR_PARSE_ARGS_INVALID_OPTION_VALUE",
        "Option '-v, --verbose' does not take an argument",
    );
    const ambiguous_long = try parse_outcome(rt, state, plain(rt, &.{
        .{ .name = "args", .value = texts(rt, &.{ "--foo", "--verbose" }) },
        .{ .name = "options", .value = options },
    }));
    try expect_thrown(
        rt,
        ambiguous_long,
        "TypeError",
        "ERR_PARSE_ARGS_INVALID_OPTION_VALUE",
        "Option '--foo' argument is ambiguous.\n" ++
            "Did you forget to specify the option argument for '--foo'?\n" ++
            "To specify an option argument starting with a dash use '--foo=-XYZ'.",
    );
    const ambiguous_short = try parse_outcome(rt, state, plain(rt, &.{
        .{ .name = "args", .value = texts(rt, &.{ "-f", "-v" }) },
        .{ .name = "options", .value = options },
    }));
    try expect_thrown(
        rt,
        ambiguous_short,
        "TypeError",
        "ERR_PARSE_ARGS_INVALID_OPTION_VALUE",
        "Option '-f' argument is ambiguous.\n" ++
            "Did you forget to specify the option argument for '-f'?\n" ++
            "To specify an option argument starting with a dash use " ++
            "'--foo=-XYZ' or '-f-XYZ'.",
    );
    const ambiguous_terminator = try parse_outcome(rt, state, plain(rt, &.{
        .{ .name = "args", .value = texts(rt, &.{ "--foo", "--", "x" }) },
        .{ .name = "options", .value = options },
        .{ .name = "allowPositionals", .value = value_module.true_value },
    }));
    try expect_thrown(
        rt,
        ambiguous_terminator,
        "TypeError",
        "ERR_PARSE_ARGS_INVALID_OPTION_VALUE",
        "Option '--foo' argument is ambiguous.\n" ++
            "Did you forget to specify the option argument for '--foo'?\n" ++
            "To specify an option argument starting with a dash use '--foo=-XYZ'.",
    );
    const positional = try parse_outcome(rt, state, plain(rt, &.{
        .{ .name = "args", .value = texts(rt, &.{"file"}) },
        .{ .name = "options", .value = options },
    }));
    try expect_thrown(
        rt,
        positional,
        "TypeError",
        "ERR_PARSE_ARGS_UNEXPECTED_POSITIONAL",
        "Unexpected argument 'file'. This command does not take positional arguments",
    );
}

test "parseArgs without strict mode stores what was written" {
    //
    // Unknown long, valued and short options are stored under their written names, a
    // short group of unknown options expands, a boolean option given a value stores
    // the string, a string option without a value stores true, positionals are allowed
    // unless allowPositionals is false, and an option-like value is taken.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const loose = try parse(rt, state, plain(rt, &.{
        .{
            .name = "args",
            .value = texts(rt, &.{ "--nope", "--alsono=1", "-z", "-yq", "file" }),
        },
        .{ .name = "options", .value = plain(rt, &.{}) },
        .{ .name = "strict", .value = value_module.false_value },
        .{ .name = "tokens", .value = value_module.true_value },
    }));
    const values = try property(rt, loose, "values");
    try expect_keys(rt, values, &.{ "nope", "alsono", "z", "y", "q" });
    try testing.expectEqual(value_module.true_value, try property(rt, values, "nope"));
    try expect_text(rt, try property(rt, values, "alsono"), "1");
    try expect_text_list(rt, try property(rt, loose, "positionals"), &.{"file"});
    const tokens = array_module.dense_elements_of(try property(rt, loose, "tokens"));
    try expect_token(rt, tokens[3], "option", "y", "-y", 3);
    try expect_token(rt, tokens[4], "option", "q", "-q", 3);
    try expect_token(rt, tokens[5], "positional", "", "", 4);
    const options = plain(rt, &.{
        .{ .name = "foo", .value = string_option(rt, "f") },
        .{ .name = "verbose", .value = boolean_option(rt, "v") },
    });
    const boolean_value = try parse(rt, state, plain(rt, &.{
        .{ .name = "args", .value = texts(rt, &.{"--verbose=bar"}) },
        .{ .name = "options", .value = options },
        .{ .name = "strict", .value = value_module.false_value },
    }));
    try expect_text(
        rt,
        try property(rt, try property(rt, boolean_value, "values"), "verbose"),
        "bar",
    );
    const missing_value = try parse(rt, state, plain(rt, &.{
        .{ .name = "args", .value = texts(rt, &.{"--foo"}) },
        .{ .name = "options", .value = options },
        .{ .name = "strict", .value = value_module.false_value },
    }));
    try testing.expectEqual(
        value_module.true_value,
        try property(rt, try property(rt, missing_value, "values"), "foo"),
    );
    const option_like = try parse(rt, state, plain(rt, &.{
        .{ .name = "args", .value = texts(rt, &.{ "--foo", "--verbose" }) },
        .{ .name = "options", .value = options },
        .{ .name = "strict", .value = value_module.false_value },
    }));
    try expect_text(
        rt,
        try property(rt, try property(rt, option_like, "values"), "foo"),
        "--verbose",
    );
    const no_positionals = try parse_outcome(rt, state, plain(rt, &.{
        .{ .name = "args", .value = texts(rt, &.{"file"}) },
        .{ .name = "options", .value = options },
        .{ .name = "strict", .value = value_module.false_value },
        .{ .name = "allowPositionals", .value = value_module.false_value },
    }));
    try expect_thrown(
        rt,
        no_positionals,
        "TypeError",
        "ERR_PARSE_ARGS_UNEXPECTED_POSITIONAL",
        "Unexpected argument 'file'. This command does not take positional arguments",
    );
    const unknown_short_value = try parse(rt, state, plain(rt, &.{
        .{ .name = "args", .value = texts(rt, &.{"-zFILE"}) },
        .{ .name = "options", .value = plain(rt, &.{}) },
        .{ .name = "strict", .value = value_module.false_value },
    }));
    try expect_keys(
        rt,
        try property(rt, unknown_short_value, "values"),
        &.{ "z", "F", "I", "L", "E" },
    );
}

test "parseArgs default values fill unset options in options order" {
    //
    // String, boolean and multiple defaults are stored for options the arguments left
    // unset, after the stored values and in the options entries' order; a given value
    // replaces the default; a multiple default array is the configuration's own array;
    // an option named __proto__ stores neither a given value nor a default; and an
    // option named constructor stores on the null-prototype values object.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const tag_default = texts(rt, &.{"a"});
    const options = plain(rt, &.{
        .{
            .name = "name",
            .value = option(rt, &.{
                .{ .name = "type", .value = text(rt, "string") },
                .{ .name = "default", .value = text(rt, "none") },
            }),
        },
        .{
            .name = "verbose",
            .value = option(rt, &.{
                .{ .name = "type", .value = text(rt, "boolean") },
                .{ .name = "default", .value = value_module.true_value },
            }),
        },
        .{
            .name = "tag",
            .value = option(rt, &.{
                .{ .name = "type", .value = text(rt, "string") },
                .{ .name = "multiple", .value = value_module.true_value },
                .{ .name = "default", .value = tag_default },
            }),
        },
        .{
            .name = "level",
            .value = option(rt, &.{
                .{ .name = "type", .value = text(rt, "boolean") },
                .{ .name = "multiple", .value = value_module.true_value },
                .{ .name = "default", .value = array_of(rt, &.{value_module.false_value}) },
            }),
        },
    });
    const defaulted = try parse(rt, state, plain(rt, &.{
        .{ .name = "args", .value = texts(rt, &.{"--verbose"}) },
        .{ .name = "options", .value = options },
    }));
    const values = try property(rt, defaulted, "values");
    try expect_keys(rt, values, &.{ "verbose", "name", "tag", "level" });
    try expect_text(rt, try property(rt, values, "name"), "none");
    try testing.expectEqual(tag_default, try property(rt, values, "tag"));
    const level = try property(rt, values, "level");
    try testing.expectEqual(@as(u64, 1), array_module.length_of(level));
    try testing.expectEqual(value_module.false_value, array_module.dense_elements_of(level)[0]);
    const overridden = try parse(rt, state, plain(rt, &.{
        .{ .name = "args", .value = texts(rt, &.{ "--tag", "b", "--name", "x" }) },
        .{ .name = "options", .value = options },
    }));
    const overridden_values = try property(rt, overridden, "values");
    try expect_text_list(rt, try property(rt, overridden_values, "tag"), &.{"b"});
    try expect_text(rt, try property(rt, overridden_values, "name"), "x");
    const proto_options = object.create_plain_object(rt);
    node_shared.define_data(
        rt,
        proto_options,
        "__proto__",
        option(rt, &.{
            .{ .name = "type", .value = text(rt, "boolean") },
            .{ .name = "default", .value = value_module.true_value },
        }),
        attribute.default_data,
    );
    node_shared.define_data(
        rt,
        proto_options,
        "constructor",
        boolean_option(rt, ""),
        attribute.default_data,
    );
    const proto_result = try parse(rt, state, plain(rt, &.{
        .{ .name = "args", .value = texts(rt, &.{ "--__proto__", "--constructor" }) },
        .{ .name = "options", .value = proto_options },
    }));
    const proto_values = try property(rt, proto_result, "values");
    try expect_keys(rt, proto_values, &.{"constructor"});
    try testing.expectEqual(null_value, try object.get_prototype_of(rt, proto_values));
    const proto_default = try parse(rt, state, plain(rt, &.{
        .{ .name = "args", .value = texts(rt, &.{}) },
        .{ .name = "options", .value = proto_options },
    }));
    try expect_keys(rt, try property(rt, proto_default, "values"), &.{});
    const integer_options = plain(rt, &.{
        .{ .name = "a", .value = boolean_option(rt, "") },
        .{ .name = "10", .value = boolean_option(rt, "") },
        .{ .name = "2", .value = boolean_option(rt, "") },
    });
    const integer_result = try parse(rt, state, plain(rt, &.{
        .{ .name = "args", .value = texts(rt, &.{ "--a", "--10", "--2" }) },
        .{ .name = "options", .value = integer_options },
    }));
    try expect_keys(rt, try property(rt, integer_result, "values"), &.{ "2", "10", "a" });
}

test "parseArgs validates the configuration in order" {
    //
    // The settings are validated in the JavaScript module's order through the errors
    // module's validators, then each option configuration in entries order: its type,
    // its short, its multiple flag and its default against the type and multiple flag.
    // Inherited type, short, multiple and default properties are left out.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const bad_args = try parse_outcome(rt, state, plain(rt, &.{
        .{ .name = "args", .value = text(rt, "--foo") },
        .{ .name = "strict", .value = text(rt, "yes") },
    }));
    try expect_thrown(
        rt,
        bad_args,
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        "The \"args\" argument must be an instance of Array. Received type string ('--foo')",
    );
    const bad_strict = try parse_outcome(rt, state, plain(rt, &.{
        .{ .name = "args", .value = texts(rt, &.{}) },
        .{ .name = "strict", .value = text(rt, "yes") },
    }));
    try expect_thrown(
        rt,
        bad_strict,
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        "The \"strict\" argument must be of type boolean. Received type string ('yes')",
    );
    const bad_positionals = try parse_outcome(rt, state, plain(rt, &.{
        .{ .name = "allowPositionals", .value = number(1) },
    }));
    switch (bad_positionals) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| {
            try expect_text(rt, try property(rt, thrown, "code"), "ERR_INVALID_ARG_TYPE");
            const message = try property(rt, thrown, "message");
            try testing.expect(string.equals_latin1(
                rt,
                message,
                "The \"allowPositionals\" argument must be of type boolean. " ++
                    "Received type number (1)",
            ));
        },
    }
    const bad_tokens = try parse_outcome(rt, state, plain(rt, &.{
        .{ .name = "tokens", .value = text(rt, "yes") },
    }));
    switch (bad_tokens) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| {
            try expect_text(rt, try property(rt, thrown, "code"), "ERR_INVALID_ARG_TYPE");
        },
    }
    const bad_negative = try parse_outcome(rt, state, plain(rt, &.{
        .{ .name = "allowNegative", .value = text(rt, "yes") },
    }));
    switch (bad_negative) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| {
            try expect_text(rt, try property(rt, thrown, "code"), "ERR_INVALID_ARG_TYPE");
        },
    }
    const bad_options = try parse_outcome(rt, state, plain(rt, &.{
        .{ .name = "options", .value = texts(rt, &.{"foo"}) },
    }));
    switch (bad_options) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| {
            try expect_text(rt, try property(rt, thrown, "code"), "ERR_INVALID_ARG_TYPE");
        },
    }
    const bad_config = try parse_outcome(rt, state, plain(rt, &.{
        .{
            .name = "options",
            .value = plain(rt, &.{.{ .name = "foo", .value = text(rt, "boolean") }}),
        },
    }));
    switch (bad_config) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| {
            try expect_text(rt, try property(rt, thrown, "code"), "ERR_INVALID_ARG_TYPE");
        },
    }
    const bad_type = try parse_outcome(rt, state, plain(rt, &.{
        .{
            .name = "options",
            .value = plain(rt, &.{
                .{
                    .name = "foo",
                    .value = option(rt, &.{.{ .name = "type", .value = text(rt, "number") }}),
                },
            }),
        },
    }));
    try expect_thrown(
        rt,
        bad_type,
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        "The \"options.foo.type\" property must be ('string|boolean'). " ++
            "Received type string ('number')",
    );
    const missing_type = try parse_outcome(rt, state, plain(rt, &.{
        .{
            .name = "options",
            .value = plain(rt, &.{.{ .name = "foo", .value = plain(rt, &.{}) }}),
        },
    }));
    try expect_thrown(
        rt,
        missing_type,
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        "The \"options.foo.type\" property must be ('string|boolean'). Received undefined",
    );
    const bad_short = try parse_outcome(rt, state, plain(rt, &.{
        .{
            .name = "options",
            .value = plain(rt, &.{
                .{
                    .name = "foo",
                    .value = option(rt, &.{
                        .{ .name = "type", .value = text(rt, "boolean") },
                        .{ .name = "short", .value = text(rt, "ab") },
                    }),
                },
            }),
        },
    }));
    try expect_thrown(
        rt,
        bad_short,
        "TypeError",
        "ERR_INVALID_ARG_VALUE",
        "The property 'options.foo.short' must be a single character. Received 'ab'",
    );
    const short_type = try parse_outcome(rt, state, plain(rt, &.{
        .{
            .name = "options",
            .value = plain(rt, &.{
                .{
                    .name = "foo",
                    .value = option(rt, &.{
                        .{ .name = "type", .value = text(rt, "boolean") },
                        .{ .name = "short", .value = number(1) },
                    }),
                },
            }),
        },
    }));
    try expect_thrown(
        rt,
        short_type,
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        "The \"options.foo.short\" property must be of type string. Received type number (1)",
    );
    const bad_multiple = try parse_outcome(rt, state, plain(rt, &.{
        .{
            .name = "options",
            .value = plain(rt, &.{
                .{
                    .name = "foo",
                    .value = option(rt, &.{
                        .{ .name = "type", .value = text(rt, "boolean") },
                        .{ .name = "multiple", .value = text(rt, "yes") },
                    }),
                },
            }),
        },
    }));
    try expect_thrown(
        rt,
        bad_multiple,
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        "The \"options.foo.multiple\" property must be of type boolean. " ++
            "Received type string ('yes')",
    );
    const bad_default = try parse_outcome(rt, state, plain(rt, &.{
        .{
            .name = "options",
            .value = plain(rt, &.{
                .{
                    .name = "foo",
                    .value = option(rt, &.{
                        .{ .name = "type", .value = text(rt, "string") },
                        .{ .name = "default", .value = number(1) },
                    }),
                },
            }),
        },
    }));
    try expect_thrown(
        rt,
        bad_default,
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        "The \"options.foo.default\" property must be of type string. Received type number (1)",
    );
    const bad_default_array = try parse_outcome(rt, state, plain(rt, &.{
        .{
            .name = "options",
            .value = plain(rt, &.{
                .{
                    .name = "foo",
                    .value = option(rt, &.{
                        .{ .name = "type", .value = text(rt, "string") },
                        .{ .name = "multiple", .value = value_module.true_value },
                        .{ .name = "default", .value = text(rt, "a") },
                    }),
                },
            }),
        },
    }));
    try expect_thrown(
        rt,
        bad_default_array,
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        "The \"options.foo.default\" property must be an instance of Array. " ++
            "Received type string ('a')",
    );
    const bad_default_element = try parse_outcome(rt, state, plain(rt, &.{
        .{
            .name = "options",
            .value = plain(rt, &.{
                .{
                    .name = "foo",
                    .value = option(rt, &.{
                        .{ .name = "type", .value = text(rt, "boolean") },
                        .{ .name = "multiple", .value = value_module.true_value },
                        .{
                            .name = "default",
                            .value = array_of(rt, &.{ value_module.true_value, text(rt, "x") }),
                        },
                    }),
                },
            }),
        },
    }));
    try expect_thrown(
        rt,
        bad_default_element,
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        "The \"options.foo.default[1]\" property must be of type boolean. " ++
            "Received type string ('x')",
    );
    const bad_boolean_default = try parse_outcome(rt, state, plain(rt, &.{
        .{
            .name = "options",
            .value = plain(rt, &.{
                .{
                    .name = "foo",
                    .value = option(rt, &.{
                        .{ .name = "type", .value = text(rt, "boolean") },
                        .{ .name = "default", .value = text(rt, "yes") },
                    }),
                },
            }),
        },
    }));
    switch (bad_boolean_default) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| {
            try expect_text(rt, try property(rt, thrown, "code"), "ERR_INVALID_ARG_TYPE");
        },
    }
    const config_prototype = plain(rt, &.{
        .{ .name = "type", .value = text(rt, "boolean") },
        .{ .name = "short", .value = text(rt, "ab") },
        .{ .name = "default", .value = number(1) },
    });
    const inherited_type = try parse_outcome(rt, state, plain(rt, &.{
        .{
            .name = "options",
            .value = plain(rt, &.{
                .{ .name = "foo", .value = with_prototype(rt, config_prototype, &.{}) },
            }),
        },
    }));
    try expect_thrown(
        rt,
        inherited_type,
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        "The \"options.foo.type\" property must be ('string|boolean'). Received undefined",
    );
    const inherited_rest = try parse(rt, state, plain(rt, &.{
        .{ .name = "args", .value = texts(rt, &.{"--foo"}) },
        .{
            .name = "options",
            .value = plain(rt, &.{
                .{
                    .name = "foo",
                    .value = with_prototype(rt, config_prototype, &.{
                        .{ .name = "type", .value = text(rt, "boolean") },
                    }),
                },
            }),
        },
    }));
    try testing.expectEqual(
        value_module.true_value,
        try property(rt, try property(rt, inherited_rest, "values"), "foo"),
    );
    const inherited_option = try parse_outcome(rt, state, plain(rt, &.{
        .{ .name = "args", .value = texts(rt, &.{"--foo"}) },
        .{
            .name = "options",
            .value = with_prototype(
                rt,
                plain(rt, &.{.{ .name = "foo", .value = boolean_option(rt, "") }}),
                &.{},
            ),
        },
    }));
    try expect_thrown(
        rt,
        inherited_option,
        "TypeError",
        "ERR_PARSE_ARGS_UNKNOWN_OPTION",
        "Unknown option '--foo'",
    );
}

test "parseArgs non-string arguments and unicode options" {
    //
    // Numbers and booleans in args are positional, an object with a length of two is
    // positional, null throws reading its length, a symbol throws converting it to a
    // string, and a non-string positional throws the unexpected-positional error with
    // its written form. A short option outside ASCII works, a long option name outside
    // ASCII works, and a short option of two code units is rejected.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const length_object = plain(rt, &.{.{ .name = "length", .value = number(2) }});
    const result = try parse(rt, state, plain(rt, &.{
        .{
            .name = "args",
            .value = array_of(rt, &.{ number(123), value_module.true_value, length_object }),
        },
        .{ .name = "options", .value = plain(rt, &.{}) },
        .{ .name = "allowPositionals", .value = value_module.true_value },
        .{ .name = "tokens", .value = value_module.true_value },
    }));
    const positionals = try property(rt, result, "positionals");
    try testing.expectEqual(@as(u64, 3), array_module.length_of(positionals));
    try testing.expectEqual(number(123), array_module.dense_elements_of(positionals)[0]);
    try testing.expectEqual(length_object, array_module.dense_elements_of(positionals)[2]);
    const unexpected = try parse_outcome(rt, state, plain(rt, &.{
        .{ .name = "args", .value = array_of(rt, &.{number(123)}) },
        .{ .name = "options", .value = plain(rt, &.{}) },
    }));
    try expect_thrown(
        rt,
        unexpected,
        "TypeError",
        "ERR_PARSE_ARGS_UNEXPECTED_POSITIONAL",
        "Unexpected argument '123'. This command does not take positional arguments",
    );
    const null_arg = try parse_outcome(rt, state, plain(rt, &.{
        .{ .name = "args", .value = array_of(rt, &.{null_value}) },
        .{ .name = "options", .value = plain(rt, &.{}) },
    }));
    try expect_thrown(
        rt,
        null_arg,
        "TypeError",
        "",
        "Cannot read properties of null (reading 'length')",
    );
    const symbol_arg = try parse_outcome(rt, state, plain(rt, &.{
        .{ .name = "args", .value = array_of(rt, &.{try symbol_of(rt, "x")}) },
        .{ .name = "options", .value = plain(rt, &.{}) },
        .{ .name = "allowPositionals", .value = value_module.true_value },
    }));
    switch (symbol_arg) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| {
            try expect_text(rt, try property(rt, thrown, "name"), "TypeError");
        },
    }
    const e_option = option(rt, &.{
        .{ .name = "type", .value = text(rt, "boolean") },
        .{ .name = "short", .value = unicode_text(rt, "é") },
    });
    const unicode_options = object.create_plain_object(rt);
    node_shared.define_data(rt, unicode_options, "e", e_option, attribute.default_data);
    try object.set_property(
        rt,
        unicode_options,
        object.key_from_string(rt, unicode_text(rt, "café")),
        string_option(rt, ""),
    );
    const unicode = try parse(rt, state, plain(rt, &.{
        .{
            .name = "args",
            .value = array_of(rt, &.{
                unicode_text(rt, "-é"),
                unicode_text(rt, "--café=☕"),
            }),
        },
        .{ .name = "options", .value = unicode_options },
    }));
    const unicode_values = try property(rt, unicode, "values");
    try testing.expectEqual(value_module.true_value, try property(rt, unicode_values, "e"));
    const cafe_key = object.key_from_string(rt, unicode_text(rt, "café"));
    const cafe_value = try object.get_property(rt, unicode_values, cafe_key);
    try testing.expect(string.equals(rt, cafe_value, unicode_text(rt, "☕")));
    const emoji_short = try parse_outcome(rt, state, plain(rt, &.{
        .{
            .name = "options",
            .value = plain(rt, &.{
                .{
                    .name = "e",
                    .value = option(rt, &.{
                        .{ .name = "type", .value = text(rt, "boolean") },
                        .{ .name = "short", .value = unicode_text(rt, "😀") },
                    }),
                },
            }),
        },
    }));
    switch (emoji_short) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| {
            try expect_text(rt, try property(rt, thrown, "code"), "ERR_INVALID_ARG_VALUE");
        },
    }
}

test "parseArgs reads config and option properties in order" {
    //
    // The config settings are read in the JavaScript module's order, args first and
    // options last, each through its own-property getter; an option configuration's
    // type, short, multiple and default are read in that order during validation.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const recorded = node_shared.make_array(rt);
    const config = object.create_plain_object(rt);
    define_recording(rt, config, "args", texts(rt, &.{"--foo"}), recorded);
    define_recording(rt, config, "strict", value_module.true_value, recorded);
    define_recording(rt, config, "allowPositionals", value_module.false_value, recorded);
    define_recording(rt, config, "tokens", value_module.false_value, recorded);
    define_recording(rt, config, "allowNegative", value_module.false_value, recorded);
    const options = plain(rt, &.{.{ .name = "foo", .value = boolean_option(rt, "") }});
    define_recording(rt, config, "options", options, recorded);
    const result = try parse(rt, state, config);
    try testing.expectEqual(
        value_module.true_value,
        try property(rt, try property(rt, result, "values"), "foo"),
    );
    try expect_text_list(
        rt,
        recorded,
        &.{ "args", "strict", "allowPositionals", "tokens", "allowNegative", "options" },
    );
    const option_recorded = node_shared.make_array(rt);
    const foo_config = object.create_plain_object(rt);
    define_recording(rt, foo_config, "type", text(rt, "string"), option_recorded);
    define_recording(rt, foo_config, "short", text(rt, "f"), option_recorded);
    define_recording(rt, foo_config, "multiple", value_module.false_value, option_recorded);
    define_recording(rt, foo_config, "default", text(rt, "x"), option_recorded);
    const option_result = try parse(rt, state, plain(rt, &.{
        .{ .name = "args", .value = texts(rt, &.{}) },
        .{
            .name = "options",
            .value = plain(rt, &.{.{ .name = "foo", .value = foo_config }}),
        },
    }));
    try expect_text(
        rt,
        try property(rt, try property(rt, option_result, "values"), "foo"),
        "x",
    );
    const reads = array_module.dense_elements_of(option_recorded);
    try testing.expect(array_module.length_of(option_recorded) >= 4);
    try expect_text(rt, reads[0], "type");
    try expect_text(rt, reads[1], "short");
    try expect_text(rt, reads[2], "multiple");
    try expect_text(rt, reads[3], "default");
}

test "parseArgs keeps working when prototype methods are replaced" {
    //
    // The primordials and helpers were captured when the module state was made, so
    // replacing the Array and String prototype methods, Object.entries and
    // Object.prototype.hasOwnProperty after that changes none of the parsing, groups
    // and the option terminator included, as it changed none of the JavaScript
    // module's.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const replacement = try node_shared.state_get(rt, state, "parseArgs");
    const array_prototype = runtime_state.intrinsic(rt, .array_prototype);
    const array_names = [_][]const u8{
        "forEach", "map", "push", "shift", "slice", "unshift", "find",
    };
    for (array_names) |name| {
        try node_shared.set_property(rt, array_prototype, name, replacement);
    }
    const string_prototype = runtime_state.intrinsic(rt, .string_prototype);
    const string_names = [_][]const u8{ "charAt", "indexOf", "slice", "startsWith", "includes" };
    for (string_names) |name| {
        try node_shared.set_property(rt, string_prototype, name, replacement);
    }
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    try node_shared.set_property(rt, object_prototype, "hasOwnProperty", replacement);
    const object_constructor = try node_shared.read_global(rt, "Object");
    try node_shared.set_property(rt, object_constructor, "entries", replacement);
    const options = plain(rt, &.{
        .{ .name = "a", .value = boolean_option(rt, "a") },
        .{ .name = "foo", .value = string_option(rt, "f") },
    });
    const result = try parse(rt, state, plain(rt, &.{
        .{
            .name = "args",
            .value = texts(rt, &.{ "-afFILE", "--foo=bar", "--", "x" }),
        },
        .{ .name = "options", .value = options },
        .{ .name = "allowPositionals", .value = value_module.true_value },
        .{ .name = "tokens", .value = value_module.true_value },
    }));
    const values = try property(rt, result, "values");
    try testing.expectEqual(value_module.true_value, try property(rt, values, "a"));
    try expect_text(rt, try property(rt, values, "foo"), "bar");
    try expect_text_list(rt, try property(rt, result, "positionals"), &.{"x"});
    try testing.expectEqual(
        @as(u64, 5),
        array_module.length_of(try property(rt, result, "tokens")),
    );
}

test "parseArgs direct helpers" {
    //
    // The Zig helpers under parseArgs: the token makers and their key order, the main
    // arguments as a fresh copy of process.argv from index 1, storing options and
    // defaults, the strict-mode checks, tokenising, validating one configuration,
    // processing one token, applying one default, and the value, text and state helpers
    // they are built from.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const option_token = node_parse_args.make_option_token(
        rt,
        text(rt, "foo"),
        text(rt, "--foo"),
        0,
        undefined_value,
        undefined_value,
    );
    try expect_keys(
        rt,
        option_token,
        &.{ "kind", "name", "rawName", "index", "value", "inlineValue" },
    );
    const positional_token = node_parse_args.make_positional_token(rt, 2, text(rt, "file"));
    try expect_keys(rt, positional_token, &.{ "kind", "index", "value" });
    const terminator_token = node_parse_args.make_terminator_token(rt, 1);
    try expect_keys(rt, terminator_token, &.{ "kind", "index" });
    const first_main = try node_parse_args.get_main_args(rt, state);
    const second_main = try node_parse_args.get_main_args(rt, state);
    try testing.expect(first_main != second_main);
    try testing.expectEqual(@as(u64, 0), array_module.length_of(first_main));
    const process = try node_shared.read_global(rt, "process");
    const argv = try property(rt, process, "argv");
    array_module.append(rt, argv, text(rt, "--flag"));
    array_module.append(rt, argv, text(rt, "file"));
    const given_main = try node_parse_args.get_main_args(rt, state);
    try expect_text_list(rt, given_main, &.{ "--flag", "file" });
    try testing.expectEqual(value_module.true_value, node_parse_args.bool_value(true));
    try testing.expectEqual(value_module.false_value, node_parse_args.bool_value(false));
    try testing.expectEqual(number(3), node_parse_args.number_value(3));
    try testing.expect(node_parse_args.is_truthy(text(rt, "x")));
    try testing.expect(!node_parse_args.is_truthy(text(rt, "")));
    try testing.expect(node_parse_args.strict_equal(rt, text(rt, "x"), text(rt, "x")));
    try testing.expect(!node_parse_args.strict_equal(rt, null_value, undefined_value));
    const joined = try node_parse_args.join_text(rt, &.{ text(rt, "a"), text(rt, "b") });
    try expect_text(rt, joined, "ab");
    const converted = try node_parse_args.text_of(rt, number(12));
    try expect_text(rt, converted, "12");
    const symbol_text = test_runtime.outcome_of(
        rt,
        node_parse_args.text_of(rt, try symbol_of(rt, "x")),
    );
    switch (symbol_text) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| {
            try expect_text(rt, try property(rt, thrown, "name"), "TypeError");
        },
    }
    const target = plain(rt, &.{.{ .name = "own", .value = number(1) }});
    try testing.expect(try node_parse_args.has_own(rt, state, target, text(rt, "own")));
    try testing.expect(!try node_parse_args.has_own(rt, state, target, text(rt, "nope")));
    try expect_text(
        rt,
        try node_parse_args.char_at(rt, state, text(rt, "-f"), number(1)),
        "f",
    );
    try expect_text(
        rt,
        try node_parse_args.slice_from(rt, state, text(rt, "--foo"), number(2)),
        "foo",
    );
    try expect_text(
        rt,
        try node_parse_args.slice_between(rt, state, text(rt, "--foo=bar"), number(2), number(5)),
        "foo",
    );
    try testing.expect(try node_parse_args.starts_with(rt, state, text(rt, "--foo"), "--"));
    try testing.expect(!try node_parse_args.starts_with(rt, state, text(rt, "-foo"), "--"));
    const list = node_shared.make_array(rt);
    try node_parse_args.push_value(rt, state, list, text(rt, "x"));
    try expect_text_list(rt, list, &.{"x"});
    try testing.expectEqual(
        number(1),
        try node_parse_args.get_key(rt, target, text(rt, "own")),
    );
    try node_parse_args.set_key(rt, target, text(rt, "added"), number(2));
    try testing.expectEqual(number(2), try property(rt, target, "added"));
    try testing.expectEqual(number(1), try node_parse_args.get_named(rt, target, "own"));
    try node_parse_args.set_named(rt, target, "named", number(3));
    try testing.expectEqual(number(3), try property(rt, target, "named"));
    const own_read = try node_parse_args.object_get_own(rt, state, target, text(rt, "own"));
    try testing.expectEqual(number(1), own_read);
    const own_named = try node_parse_args.object_get_own_named(rt, state, target, "own");
    try testing.expectEqual(number(1), own_named);
    const options = plain(rt, &.{
        .{ .name = "foo", .value = string_option(rt, "f") },
        .{ .name = "verbose", .value = boolean_option(rt, "v") },
    });
    const option_type = try node_parse_args.options_get_own(
        rt,
        state,
        options,
        text(rt, "foo"),
        "type",
    );
    try expect_text(rt, option_type, "string");
    const held = try node_parse_args.module_value(rt, state, "validateObject");
    try testing.expect(object.is_callable(held));
    const entries = try node_parse_args.call_module_value(rt, state, "ObjectEntries", &.{options});
    try testing.expectEqual(@as(u64, 2), array_module.length_of(entries));
    const thrown = outcome_void(
        rt,
        node_parse_args.throw_from_state(
            rt,
            state,
            "ERR_PARSE_ARGS_UNKNOWN_OPTION",
            &.{ text(rt, "--nope"), value_module.false_value },
        ),
    );
    try expect_thrown(
        rt,
        thrown,
        "TypeError",
        "ERR_PARSE_ARGS_UNKNOWN_OPTION",
        "Unknown option '--nope'",
    );
    const holder = node_shared.make_state(rt);
    const callback = node_parse_args.make_callback(
        rt,
        node_parse_args.process_token_callback_body,
        holder,
    );
    try testing.expect(!object.is_constructor(callback));
    try expect_text(rt, try property(rt, callback, "name"), "");
    const callback_length = value_module.to_number_unchecked(try property(rt, callback, "length"));
    try testing.expectEqual(@as(f64, 1), callback_length);
    const defined = object.create_plain_object(rt);
    node_parse_args.define_field(rt, defined, "field", number(4));
    try expect_keys(rt, defined, &.{"field"});
    const entry = array_of(rt, &.{ text(rt, "foo"), number(9) });
    try expect_text(rt, try node_parse_args.destructure_index(rt, entry, 0), "foo");
    const null_entry = test_runtime.outcome_of(
        rt,
        node_parse_args.destructure_index(rt, null_value, 0),
    );
    try expect_thrown(
        rt,
        null_entry,
        "TypeError",
        "",
        "Cannot destructure property '0' of 'null' as it is null.",
    );
    const undefined_entry = test_runtime.outcome_of(
        rt,
        node_parse_args.destructure_index(rt, undefined_value, 1),
    );
    try expect_thrown(
        rt,
        undefined_entry,
        "TypeError",
        "",
        "Cannot destructure property '1' of 'undefined' as it is undefined.",
    );
}

test "parseArgs direct storing, checking and tokenising helpers" {
    //
    // store_option collects multiple values, negates, and leaves __proto__ out;
    // store_default_option leaves __proto__ out; the strict checks throw their errors
    // and pass a well-formed token; args_to_tokens tokenises a group and a terminator;
    // validate_option_config accepts a good configuration and rejects a bad type;
    // process_token stores an option and a positional; and apply_default_option fills
    // a default.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const options = plain(rt, &.{
        .{
            .name = "tag",
            .value = option(rt, &.{
                .{ .name = "type", .value = text(rt, "string") },
                .{ .name = "multiple", .value = value_module.true_value },
            }),
        },
        .{ .name = "foo", .value = boolean_option(rt, "") },
    });
    const values = object.create_object(rt, null_value);
    const first_tag = node_parse_args.make_option_token(
        rt,
        text(rt, "tag"),
        text(rt, "--tag"),
        0,
        text(rt, "a"),
        value_module.false_value,
    );
    try node_parse_args.store_option(
        rt,
        state,
        first_tag,
        options,
        values,
        value_module.false_value,
    );
    const second_tag = node_parse_args.make_option_token(
        rt,
        text(rt, "tag"),
        text(rt, "--tag"),
        2,
        text(rt, "b"),
        value_module.false_value,
    );
    try node_parse_args.store_option(
        rt,
        state,
        second_tag,
        options,
        values,
        value_module.false_value,
    );
    try expect_text_list(rt, try property(rt, values, "tag"), &.{ "a", "b" });
    const negated_token = node_parse_args.make_option_token(
        rt,
        text(rt, "no-foo"),
        text(rt, "--no-foo"),
        4,
        undefined_value,
        undefined_value,
    );
    try node_parse_args.store_option(
        rt,
        state,
        negated_token,
        options,
        values,
        value_module.true_value,
    );
    try testing.expectEqual(value_module.false_value, try property(rt, values, "foo"));
    try expect_text(rt, try property(rt, negated_token, "name"), "foo");
    const proto_token = node_parse_args.make_option_token(
        rt,
        text(rt, "__proto__"),
        text(rt, "--__proto__"),
        5,
        undefined_value,
        undefined_value,
    );
    try node_parse_args.store_option(
        rt,
        state,
        proto_token,
        options,
        values,
        value_module.false_value,
    );
    try expect_keys(rt, values, &.{ "tag", "foo" });
    try node_parse_args.store_default_option(rt, text(rt, "bar"), number(1), values);
    try testing.expectEqual(number(1), try property(rt, values, "bar"));
    try node_parse_args.store_default_option(rt, text(rt, "__proto__"), number(2), values);
    try expect_keys(rt, values, &.{ "tag", "foo", "bar" });
    const parse_config = plain(rt, &.{
        .{ .name = "args", .value = texts(rt, &.{}) },
        .{ .name = "strict", .value = value_module.true_value },
        .{ .name = "options", .value = options },
        .{ .name = "allowPositionals", .value = value_module.false_value },
        .{ .name = "allowNegative", .value = value_module.false_value },
    });
    const good_token = node_parse_args.make_option_token(
        rt,
        text(rt, "foo"),
        text(rt, "--foo"),
        0,
        undefined_value,
        undefined_value,
    );
    try node_parse_args.check_option_usage(rt, state, parse_config, good_token);
    try node_parse_args.check_option_like_value(rt, state, good_token);
    const unknown_token = node_parse_args.make_option_token(
        rt,
        text(rt, "nope"),
        text(rt, "--nope"),
        0,
        undefined_value,
        undefined_value,
    );
    const unknown_outcome = outcome_void(
        rt,
        node_parse_args.check_option_usage(rt, state, parse_config, unknown_token),
    );
    try expect_thrown(
        rt,
        unknown_outcome,
        "TypeError",
        "ERR_PARSE_ARGS_UNKNOWN_OPTION",
        "Unknown option '--nope'",
    );
    const like_token = node_parse_args.make_option_token(
        rt,
        text(rt, "tag"),
        text(rt, "--tag"),
        0,
        text(rt, "-x"),
        value_module.false_value,
    );
    const like_outcome = outcome_void(
        rt,
        node_parse_args.check_option_like_value(rt, state, like_token),
    );
    switch (like_outcome) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| {
            const code = try property(rt, thrown, "code");
            try expect_text(rt, code, "ERR_PARSE_ARGS_INVALID_OPTION_VALUE");
        },
    }
    const group_options = plain(rt, &.{
        .{ .name = "a", .value = boolean_option(rt, "a") },
        .{ .name = "foo", .value = string_option(rt, "f") },
    });
    const tokens = try node_parse_args.args_to_tokens(
        rt,
        state,
        texts(rt, &.{ "-afFILE", "--", "x" }),
        group_options,
    );
    try testing.expectEqual(@as(u64, 4), array_module.length_of(tokens));
    const token_elements = array_module.dense_elements_of(tokens);
    try expect_token(rt, token_elements[0], "option", "a", "-a", 0);
    try expect_token(rt, token_elements[1], "option", "foo", "-f", 0);
    try expect_token(rt, token_elements[2], "option-terminator", "", "", 1);
    try expect_token(rt, token_elements[3], "positional", "", "", 2);
    try node_parse_args.validate_option_config(
        rt,
        state,
        text(rt, "foo"),
        string_option(rt, "f"),
    );
    const bad_config = outcome_void(
        rt,
        node_parse_args.validate_option_config(
            rt,
            state,
            text(rt, "foo"),
            option(rt, &.{.{ .name = "type", .value = text(rt, "number") }}),
        ),
    );
    switch (bad_config) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| {
            try expect_text(rt, try property(rt, thrown, "code"), "ERR_INVALID_ARG_TYPE");
        },
    }
    const result = plain(rt, &.{
        .{ .name = "values", .value = object.create_object(rt, null_value) },
        .{ .name = "positionals", .value = node_shared.make_array(rt) },
    });
    const token_holder = node_shared.make_state(rt);
    node_shared.state_set(rt, token_holder, "moduleState", state);
    node_shared.state_set(rt, token_holder, "parseConfig", parse_config);
    node_shared.state_set(rt, token_holder, "options", options);
    node_shared.state_set(rt, token_holder, "result", result);
    node_shared.state_set(rt, token_holder, "strict", value_module.true_value);
    node_shared.state_set(rt, token_holder, "allowPositionals", value_module.true_value);
    try node_parse_args.process_token(rt, token_holder, good_token);
    try node_parse_args.process_token(
        rt,
        token_holder,
        node_parse_args.make_positional_token(rt, 1, text(rt, "file")),
    );
    try node_parse_args.process_token(
        rt,
        token_holder,
        node_parse_args.make_terminator_token(rt, 2),
    );
    try testing.expectEqual(
        value_module.true_value,
        try property(rt, try property(rt, result, "values"), "foo"),
    );
    try expect_text_list(rt, try property(rt, result, "positionals"), &.{"file"});
    const default_holder = node_shared.make_state(rt);
    node_shared.state_set(rt, default_holder, "moduleState", state);
    node_shared.state_set(rt, default_holder, "result", result);
    const default_config = option(rt, &.{
        .{ .name = "type", .value = text(rt, "string") },
        .{ .name = "default", .value = text(rt, "x") },
    });
    try node_parse_args.apply_default_option(
        rt,
        default_holder,
        text(rt, "name"),
        default_config,
    );
    try expect_text(rt, try property(rt, try property(rt, result, "values"), "name"), "x");
    const direct = try node_parse_args.parse_args(rt, state, plain(rt, &.{
        .{ .name = "args", .value = texts(rt, &.{"--foo"}) },
        .{ .name = "options", .value = options },
    }));
    try testing.expectEqual(
        value_module.true_value,
        try property(rt, try property(rt, direct, "values"), "foo"),
    );
}

test "parseArgs edge cases from node's behaviour" {
    //
    // '--no-' negates an option with an empty name, '---' is an option named '-',
    // negated and plain occurrences collect together for a multiple boolean, the first
    // of two configurations with the same short wins, a value may hold further equals
    // signs, and a hole in args throws reading the length of undefined.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const empty_name_options = object.create_plain_object(rt);
    try node_parse_args.set_key(rt, empty_name_options, text(rt, ""), boolean_option(rt, ""));
    const negated_empty = try parse(rt, state, plain(rt, &.{
        .{ .name = "args", .value = texts(rt, &.{"--no-"}) },
        .{ .name = "options", .value = empty_name_options },
        .{ .name = "allowNegative", .value = value_module.true_value },
    }));
    const negated_values = try property(rt, negated_empty, "values");
    try expect_keys(rt, negated_values, &.{""});
    const empty_value = try node_parse_args.get_key(rt, negated_values, text(rt, ""));
    try testing.expectEqual(value_module.false_value, empty_value);
    const dash_options = plain(rt, &.{.{ .name = "-", .value = boolean_option(rt, "") }});
    const dash_name = try parse(rt, state, plain(rt, &.{
        .{ .name = "args", .value = texts(rt, &.{"---"}) },
        .{ .name = "options", .value = dash_options },
    }));
    try testing.expectEqual(
        value_module.true_value,
        try property(rt, try property(rt, dash_name, "values"), "-"),
    );
    const multiple_options = plain(rt, &.{
        .{
            .name = "foo",
            .value = option(rt, &.{
                .{ .name = "type", .value = text(rt, "boolean") },
                .{ .name = "multiple", .value = value_module.true_value },
            }),
        },
    });
    const collected = try parse(rt, state, plain(rt, &.{
        .{ .name = "args", .value = texts(rt, &.{ "--foo", "--no-foo", "--foo" }) },
        .{ .name = "options", .value = multiple_options },
        .{ .name = "allowNegative", .value = value_module.true_value },
    }));
    const collected_values = try property(rt, try property(rt, collected, "values"), "foo");
    try testing.expectEqual(@as(u64, 3), array_module.length_of(collected_values));
    const collected_elements = array_module.dense_elements_of(collected_values);
    try testing.expectEqual(value_module.true_value, collected_elements[0]);
    try testing.expectEqual(value_module.false_value, collected_elements[1]);
    try testing.expectEqual(value_module.true_value, collected_elements[2]);
    const duplicate_options = plain(rt, &.{
        .{ .name = "foo", .value = string_option(rt, "f") },
        .{ .name = "bar", .value = string_option(rt, "f") },
    });
    const duplicate = try parse(rt, state, plain(rt, &.{
        .{ .name = "args", .value = texts(rt, &.{ "-f", "x" }) },
        .{ .name = "options", .value = duplicate_options },
    }));
    const duplicate_values = try property(rt, duplicate, "values");
    try expect_keys(rt, duplicate_values, &.{"foo"});
    try expect_text(rt, try property(rt, duplicate_values, "foo"), "x");
    const equals_value = try parse(rt, state, plain(rt, &.{
        .{ .name = "args", .value = texts(rt, &.{"--foo=a=b"}) },
        .{
            .name = "options",
            .value = plain(rt, &.{.{ .name = "foo", .value = string_option(rt, "") }}),
        },
    }));
    try expect_text(
        rt,
        try property(rt, try property(rt, equals_value, "values"), "foo"),
        "a=b",
    );
    const sparse_args = node_shared.make_array(rt);
    try node_shared.array_set(rt, sparse_args, 1, text(rt, "x"));
    const sparse = try parse_outcome(rt, state, plain(rt, &.{
        .{ .name = "args", .value = sparse_args },
        .{ .name = "options", .value = plain(rt, &.{}) },
        .{ .name = "allowPositionals", .value = value_module.true_value },
    }));
    try expect_thrown(
        rt,
        sparse,
        "TypeError",
        "",
        "Cannot read properties of undefined (reading 'length')",
    );
}
