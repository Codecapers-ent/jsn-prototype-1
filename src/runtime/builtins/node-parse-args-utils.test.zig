//
// Tests node-parse-args-utils.zig: the parseArgs helpers over lone and grouped short
// options, lone and valued long options, option-like values, own-property reads and
// default values, against a full runtime with the real primordials and the real
// validateObject from node:internal/errors standing as the module's dependencies, as
// evaluate_parse_args_utils receives them. Non-string arguments, inherited properties
// and replaced prototype methods are covered, because the JavaScript module behaved
// those through its primordials and own-property reads.
//

const std = @import("std");
const array_module = @import("../array.zig");
const define = @import("define.zig");
const function = @import("../function.zig");
const node_errors = @import("node-errors.zig");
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
// Makes the utils module state for a test runtime, from a fresh primordials object and
// the validateObject function of a fresh errors state, as the module's dependencies
// give them.
//
fn make_state(rt: *Runtime) !Value {
    const primordials = try node_primordials.__make_primordials(rt);
    const errors_state = try node_errors.create_errors(rt);
    const validate_object = try node_shared.state_get(rt, errors_state, "validateObject");
    return node_parse_args_utils.create_parse_args_utils(rt, primordials, validate_object);
}

//
// Returns a string value for ASCII text.
//
fn text(rt: *Runtime, bytes: []const u8) Value {
    return node_shared.text_value(rt, bytes);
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
// Makes an option configuration object with the given type and, when `short` is not
// empty, the given short option.
//
fn option_config(rt: *Runtime, option_type: []const u8, short: []const u8) Value {
    const made = plain(rt, &.{.{ .name = "type", .value = text(rt, option_type) }});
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
// Calls the helper `name` in the state with `arguments` and returns its value, failing
// the test when it throws.
//
fn call_helper(rt: *Runtime, state: Value, name: []const u8, arguments: []const Value) !Value {
    const made = try node_shared.state_get(rt, state, name);
    return function.call(rt, made, undefined_value, arguments);
}

//
// Calls the helper `name` in the state with `arguments` and returns the outcome, value
// or thrown value, for the cases that throw.
//
fn helper_outcome(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    arguments: []const Value,
) !test_runtime.Outcome {
    const made = try node_shared.state_get(rt, state, name);
    return test_runtime.outcome_of(rt, function.call(rt, made, undefined_value, arguments));
}

//
// Checks that the helper `name` called with `arguments` gives the boolean `expected`.
//
fn expect_bool(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    arguments: []const Value,
    expected: bool,
) !void {
    const held = try call_helper(rt, state, name, arguments);
    if (expected) {
        try testing.expectEqual(value_module.true_value, held);
    } else {
        try testing.expectEqual(value_module.false_value, held);
    }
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
// Makes a symbol with the description `description`, through the global Symbol.
//
fn symbol_of(rt: *Runtime, description: []const u8) !Value {
    const constructor = try node_shared.read_global(rt, "Symbol");
    return function.call(rt, constructor, undefined_value, &.{text(rt, description)});
}

test "parseArgs utils helpers keep their names, lengths and prototypes" {
    //
    // The eleven helpers are plain function declarations: named as exported, with the
    // lengths their parameters give them, each with a prototype and constructible, and
    // a new call returns the made object instead of the helper's answer. The export and
    // primordial name lists hold the JavaScript module's names in its order.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const lengths = [_]f64{ 2, 1, 1, 1, 1, 1, 2, 2, 3, 2, 3 };
    for (node_parse_args_utils.export_names, lengths) |name, length| {
        const made = try node_shared.state_get(rt, state, name);
        try expect_text(rt, try property(rt, made, "name"), name);
        const given = value_module.to_number_unchecked(try property(rt, made, "length"));
        try testing.expectEqual(length, given);
        try testing.expect(value_module.is_object(try property(rt, made, "prototype")));
        try testing.expect(object.is_constructor(made));
    }
    try testing.expectEqual(@as(usize, 11), node_parse_args_utils.export_names.len);
    try testing.expectEqualStrings(
        "findLongOptionForShort",
        node_parse_args_utils.export_names[0],
    );
    try testing.expectEqualStrings("optionsGetOwn", node_parse_args_utils.export_names[10]);
    try testing.expectEqual(@as(usize, 6), node_parse_args_utils.primordial_names.len);
    try testing.expectEqualStrings(
        "ArrayPrototypeFind",
        node_parse_args_utils.primordial_names[0],
    );
    try testing.expectEqualStrings(
        "StringPrototypeStartsWith",
        node_parse_args_utils.primordial_names[5],
    );
    const is_option_value = try node_shared.state_get(rt, state, "isOptionValue");
    const made = try function.construct(rt, is_option_value, &.{text(rt, "x")}, is_option_value);
    try testing.expect(value_module.is_object(made));
    const prototype = try property(rt, is_option_value, "prototype");
    try testing.expectEqual(prototype, try object.get_prototype_of(rt, made));
}

test "parseArgs utils objectGetOwn and optionsGetOwn read own properties only" {
    //
    // An own property is read, an inherited or missing one gives undefined, a symbol
    // property is read by its symbol, an own __proto__ property is read as data, and
    // null and undefined throw the hasOwnProperty TypeError. optionsGetOwn reads through
    // the option configuration and gives undefined when either level is missing or
    // inherited, and throws when the configuration is null.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const prototype = plain(rt, &.{.{ .name = "inherited", .value = number(1) }});
    const target = with_prototype(rt, prototype, &.{
        .{ .name = "own", .value = number(2) },
        .{ .name = "__proto__", .value = number(3) },
    });
    const own = try call_helper(rt, state, "objectGetOwn", &.{ target, text(rt, "own") });
    try testing.expectEqual(number(2), own);
    const inherited = try call_helper(
        rt,
        state,
        "objectGetOwn",
        &.{ target, text(rt, "inherited") },
    );
    try testing.expectEqual(undefined_value, inherited);
    const missing = try call_helper(rt, state, "objectGetOwn", &.{ target, text(rt, "nope") });
    try testing.expectEqual(undefined_value, missing);
    const proto = try call_helper(rt, state, "objectGetOwn", &.{ target, text(rt, "__proto__") });
    try testing.expectEqual(number(3), proto);
    const symbol = try symbol_of(rt, "key");
    const symbol_target = object.create_plain_object(rt);
    node_shared.define_data(rt, symbol_target, "plain", number(4), attribute.default_data);
    try object.set_property(rt, symbol_target, symbol, number(5));
    const by_symbol = try call_helper(rt, state, "objectGetOwn", &.{ symbol_target, symbol });
    try testing.expectEqual(number(5), by_symbol);
    const null_outcome = try helper_outcome(
        rt,
        state,
        "objectGetOwn",
        &.{ null_value, text(rt, "own") },
    );
    try expect_thrown(
        rt,
        null_outcome,
        "TypeError",
        "",
        "Cannot convert undefined or null to object",
    );
    const undefined_outcome = try helper_outcome(
        rt,
        state,
        "objectGetOwn",
        &.{ undefined_value, text(rt, "own") },
    );
    try expect_thrown(
        rt,
        undefined_outcome,
        "TypeError",
        "",
        "Cannot convert undefined or null to object",
    );
    const options_prototype = plain(rt, &.{
        .{ .name = "bar", .value = option_config(rt, "boolean", "b") },
    });
    const options = with_prototype(rt, options_prototype, &.{
        .{ .name = "foo", .value = option_config(rt, "string", "f") },
        .{ .name = "broken", .value = null_value },
    });
    const option_type = try call_helper(
        rt,
        state,
        "optionsGetOwn",
        &.{ options, text(rt, "foo"), text(rt, "type") },
    );
    try expect_text(rt, option_type, "string");
    const inherited_option = try call_helper(
        rt,
        state,
        "optionsGetOwn",
        &.{ options, text(rt, "bar"), text(rt, "type") },
    );
    try testing.expectEqual(undefined_value, inherited_option);
    const missing_option = try call_helper(
        rt,
        state,
        "optionsGetOwn",
        &.{ options, text(rt, "nope"), text(rt, "type") },
    );
    try testing.expectEqual(undefined_value, missing_option);
    const missing_prop = try call_helper(
        rt,
        state,
        "optionsGetOwn",
        &.{ options, text(rt, "foo"), text(rt, "multiple") },
    );
    try testing.expectEqual(undefined_value, missing_prop);
    const broken = try helper_outcome(
        rt,
        state,
        "optionsGetOwn",
        &.{ options, text(rt, "broken"), text(rt, "type") },
    );
    try expect_thrown(rt, broken, "TypeError", "", "Cannot convert undefined or null to object");
}

test "parseArgs utils isOptionValue and isOptionLikeValue" {
    //
    // Every value but null and undefined may be an option value, a dash-led string and
    // a symbol included. A value is option-like when its length is over one and its
    // first character is a dash, read as the JavaScript module read them: an array and
    // a boxed string answer through their string form, a number has no length over one,
    // and null and undefined are not option-like.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    try expect_bool(rt, state, "isOptionValue", &.{text(rt, "V")}, true);
    try expect_bool(rt, state, "isOptionValue", &.{text(rt, "-v")}, true);
    try expect_bool(rt, state, "isOptionValue", &.{text(rt, "--foo")}, true);
    try expect_bool(rt, state, "isOptionValue", &.{text(rt, "")}, true);
    try expect_bool(rt, state, "isOptionValue", &.{number(0)}, true);
    try expect_bool(rt, state, "isOptionValue", &.{value_module.false_value}, true);
    try expect_bool(rt, state, "isOptionValue", &.{try symbol_of(rt, "v")}, true);
    try expect_bool(rt, state, "isOptionValue", &.{null_value}, false);
    try expect_bool(rt, state, "isOptionValue", &.{undefined_value}, false);
    try expect_bool(rt, state, "isOptionValue", &.{}, false);
    try expect_bool(rt, state, "isOptionLikeValue", &.{text(rt, "-v")}, true);
    try expect_bool(rt, state, "isOptionLikeValue", &.{text(rt, "--")}, true);
    try expect_bool(rt, state, "isOptionLikeValue", &.{text(rt, "--foo")}, true);
    try expect_bool(rt, state, "isOptionLikeValue", &.{text(rt, "-")}, false);
    try expect_bool(rt, state, "isOptionLikeValue", &.{text(rt, "v")}, false);
    try expect_bool(rt, state, "isOptionLikeValue", &.{text(rt, "")}, false);
    try expect_bool(rt, state, "isOptionLikeValue", &.{null_value}, false);
    try expect_bool(rt, state, "isOptionLikeValue", &.{undefined_value}, false);
    try expect_bool(rt, state, "isOptionLikeValue", &.{number(12)}, false);
    const list = array_of(rt, &.{ text(rt, "-"), text(rt, "x") });
    try expect_bool(rt, state, "isOptionLikeValue", &.{list}, true);
    const length_only = plain(rt, &.{.{ .name = "length", .value = number(2) }});
    try expect_bool(rt, state, "isOptionLikeValue", &.{length_only}, false);
    const symbol_outcome = try helper_outcome(
        rt,
        state,
        "isOptionLikeValue",
        &.{try symbol_of(rt, "v")},
    );
    switch (symbol_outcome) {
        .value => |held| try testing.expectEqual(value_module.false_value, held),
        .thrown => return error.TestUnexpectedThrow,
    }
}

test "parseArgs utils lone short and long option checks" {
    //
    // '-f' is a lone short option and '--', '-xy' and 'f' are not; '--foo' and '--=x'
    // are lone long options and '--foo=bar', '--foo=' and '--' are not; '--foo=bar' and
    // '--foo=' are a long option and value and '--=x' is not. Null throws reading its
    // length, and a number gives false through its missing length.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    try expect_bool(rt, state, "isLoneShortOption", &.{text(rt, "-f")}, true);
    try expect_bool(rt, state, "isLoneShortOption", &.{text(rt, "--")}, false);
    try expect_bool(rt, state, "isLoneShortOption", &.{text(rt, "-xy")}, false);
    try expect_bool(rt, state, "isLoneShortOption", &.{text(rt, "f")}, false);
    try expect_bool(rt, state, "isLoneShortOption", &.{text(rt, "")}, false);
    try expect_bool(rt, state, "isLoneShortOption", &.{text(rt, "-=")}, true);
    try expect_bool(rt, state, "isLoneShortOption", &.{number(12)}, false);
    const null_short = try helper_outcome(rt, state, "isLoneShortOption", &.{null_value});
    try expect_thrown(
        rt,
        null_short,
        "TypeError",
        "",
        "Cannot read properties of null (reading 'length')",
    );
    const undefined_long = try helper_outcome(
        rt,
        state,
        "isLoneLongOption",
        &.{undefined_value},
    );
    try expect_thrown(
        rt,
        undefined_long,
        "TypeError",
        "",
        "Cannot read properties of undefined (reading 'length')",
    );
    try expect_bool(rt, state, "isLoneLongOption", &.{text(rt, "--foo")}, true);
    try expect_bool(rt, state, "isLoneLongOption", &.{text(rt, "--=x")}, true);
    try expect_bool(rt, state, "isLoneLongOption", &.{text(rt, "---")}, true);
    try expect_bool(rt, state, "isLoneLongOption", &.{text(rt, "--foo=bar")}, false);
    try expect_bool(rt, state, "isLoneLongOption", &.{text(rt, "--foo=")}, false);
    try expect_bool(rt, state, "isLoneLongOption", &.{text(rt, "--")}, false);
    try expect_bool(rt, state, "isLoneLongOption", &.{text(rt, "-foo")}, false);
    try expect_bool(rt, state, "isLoneLongOption", &.{text(rt, "foo")}, false);
    try expect_bool(rt, state, "isLongOptionAndValue", &.{text(rt, "--foo=bar")}, true);
    try expect_bool(rt, state, "isLongOptionAndValue", &.{text(rt, "--foo=")}, true);
    try expect_bool(rt, state, "isLongOptionAndValue", &.{text(rt, "---=x")}, true);
    try expect_bool(rt, state, "isLongOptionAndValue", &.{text(rt, "--foo")}, false);
    try expect_bool(rt, state, "isLongOptionAndValue", &.{text(rt, "--=x")}, false);
    try expect_bool(rt, state, "isLongOptionAndValue", &.{text(rt, "--")}, false);
    try expect_bool(rt, state, "isLongOptionAndValue", &.{number(123)}, false);
}

test "parseArgs utils findLongOptionForShort" {
    //
    // A configured short gives its long name, the first of two configurations with the
    // same short wins, an unconfigured short gives itself, inherited options and
    // inherited short properties are left out, a non-object options argument throws
    // validateObject's error, a null configuration throws reading its own properties,
    // and a string configuration simply has no short.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const options = plain(rt, &.{
        .{ .name = "foo", .value = option_config(rt, "string", "f") },
        .{ .name = "bar", .value = option_config(rt, "boolean", "b") },
        .{ .name = "again", .value = option_config(rt, "boolean", "f") },
        .{ .name = "plain", .value = option_config(rt, "boolean", "") },
    });
    const found = try call_helper(
        rt,
        state,
        "findLongOptionForShort",
        &.{ text(rt, "f"), options },
    );
    try expect_text(rt, found, "foo");
    const bar = try call_helper(rt, state, "findLongOptionForShort", &.{ text(rt, "b"), options });
    try expect_text(rt, bar, "bar");
    const unconfigured = try call_helper(
        rt,
        state,
        "findLongOptionForShort",
        &.{ text(rt, "z"), options },
    );
    try expect_text(rt, unconfigured, "z");
    const empty = plain(rt, &.{});
    const alone = try call_helper(rt, state, "findLongOptionForShort", &.{ text(rt, "a"), empty });
    try expect_text(rt, alone, "a");
    const numeric = try call_helper(
        rt,
        state,
        "findLongOptionForShort",
        &.{ number(1), options },
    );
    try testing.expectEqual(number(1), numeric);
    const config_prototype = plain(rt, &.{.{ .name = "short", .value = text(rt, "f") }});
    const inherited_short = with_prototype(rt, config_prototype, &.{
        .{ .name = "type", .value = text(rt, "string") },
    });
    const inherited_options = plain(rt, &.{.{ .name = "foo", .value = inherited_short }});
    const not_found = try call_helper(
        rt,
        state,
        "findLongOptionForShort",
        &.{ text(rt, "f"), inherited_options },
    );
    try expect_text(rt, not_found, "f");
    const options_prototype = plain(rt, &.{
        .{ .name = "foo", .value = option_config(rt, "string", "f") },
    });
    const child_options = with_prototype(rt, options_prototype, &.{});
    const child_found = try call_helper(
        rt,
        state,
        "findLongOptionForShort",
        &.{ text(rt, "f"), child_options },
    );
    try expect_text(rt, child_found, "f");
    const null_options = try helper_outcome(
        rt,
        state,
        "findLongOptionForShort",
        &.{ text(rt, "f"), null_value },
    );
    try expect_thrown(
        rt,
        null_options,
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        "The \"options\" argument must be of type object. Received null",
    );
    const array_options = try helper_outcome(
        rt,
        state,
        "findLongOptionForShort",
        &.{ text(rt, "f"), array_of(rt, &.{}) },
    );
    switch (array_options) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| {
            try expect_text(rt, try property(rt, thrown, "code"), "ERR_INVALID_ARG_TYPE");
        },
    }
    const null_config = plain(rt, &.{.{ .name = "foo", .value = null_value }});
    const null_found = try helper_outcome(
        rt,
        state,
        "findLongOptionForShort",
        &.{ text(rt, "f"), null_config },
    );
    try expect_thrown(
        rt,
        null_found,
        "TypeError",
        "",
        "Cannot convert undefined or null to object",
    );
    const string_config = plain(rt, &.{.{ .name = "foo", .value = text(rt, "x") }});
    const string_found = try call_helper(
        rt,
        state,
        "findLongOptionForShort",
        &.{ text(rt, "f"), string_config },
    );
    try expect_text(rt, string_found, "f");
}

test "parseArgs utils short option group and value checks" {
    //
    // '-ab' is a group when a is not a string option and '-fb' is not when f is one;
    // '-fFILE' is a short option and value only when f is a string option.
    // isShortOptionAndValue validates options before reading the argument, while
    // isShortOptionGroup validates only once its length and dash checks pass, so a
    // short argument with null options gives false there and throws here.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const options = plain(rt, &.{
        .{ .name = "foo", .value = option_config(rt, "string", "f") },
        .{ .name = "bar", .value = option_config(rt, "boolean", "b") },
    });
    const empty = plain(rt, &.{});
    try expect_bool(rt, state, "isShortOptionGroup", &.{ text(rt, "-ab"), empty }, true);
    try expect_bool(rt, state, "isShortOptionGroup", &.{ text(rt, "-fb"), options }, false);
    try expect_bool(rt, state, "isShortOptionGroup", &.{ text(rt, "-bf"), options }, true);
    try expect_bool(rt, state, "isShortOptionGroup", &.{ text(rt, "-bfb"), options }, true);
    try expect_bool(rt, state, "isShortOptionGroup", &.{ text(rt, "-a"), empty }, false);
    try expect_bool(rt, state, "isShortOptionGroup", &.{ text(rt, "--ab"), empty }, false);
    try expect_bool(rt, state, "isShortOptionGroup", &.{ text(rt, "ab"), empty }, false);
    try expect_bool(rt, state, "isShortOptionGroup", &.{ text(rt, "-zb"), options }, true);
    try expect_bool(rt, state, "isShortOptionGroup", &.{ text(rt, "-a"), null_value }, false);
    const group_null = try helper_outcome(
        rt,
        state,
        "isShortOptionGroup",
        &.{ text(rt, "-ab"), null_value },
    );
    try expect_thrown(
        rt,
        group_null,
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        "The \"options\" argument must be of type object. Received null",
    );
    try expect_bool(rt, state, "isShortOptionAndValue", &.{ text(rt, "-fFILE"), options }, true);
    try expect_bool(rt, state, "isShortOptionAndValue", &.{ text(rt, "-bFILE"), options }, false);
    try expect_bool(rt, state, "isShortOptionAndValue", &.{ text(rt, "-zFILE"), options }, false);
    try expect_bool(rt, state, "isShortOptionAndValue", &.{ text(rt, "-f"), options }, false);
    try expect_bool(rt, state, "isShortOptionAndValue", &.{ text(rt, "--foo"), options }, false);
    try expect_bool(rt, state, "isShortOptionAndValue", &.{ text(rt, "fFILE"), options }, false);
    const value_null = try helper_outcome(
        rt,
        state,
        "isShortOptionAndValue",
        &.{ text(rt, "ab"), null_value },
    );
    try expect_thrown(
        rt,
        value_null,
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        "The \"options\" argument must be of type object. Received null",
    );
    const group_arg_null = try helper_outcome(
        rt,
        state,
        "isShortOptionGroup",
        &.{ null_value, options },
    );
    try expect_thrown(
        rt,
        group_arg_null,
        "TypeError",
        "",
        "Cannot read properties of null (reading 'length')",
    );
}

test "parseArgs utils useDefaultValueOption" {
    //
    // A default is used when the configuration holds an own default that is not
    // undefined and values holds undefined under the long name; a stored false, zero or
    // empty string counts as set, an inherited default or an undefined default is not
    // used and values is not read for it, an inherited value counts as set, and a null
    // default is used.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const with_default = plain(rt, &.{
        .{ .name = "type", .value = text(rt, "string") },
        .{ .name = "default", .value = text(rt, "x") },
    });
    const empty_values = object.create_object(rt, null_value);
    try expect_bool(
        rt,
        state,
        "useDefaultValueOption",
        &.{ text(rt, "foo"), with_default, empty_values },
        true,
    );
    const stored = plain(rt, &.{.{ .name = "foo", .value = value_module.false_value }});
    try expect_bool(
        rt,
        state,
        "useDefaultValueOption",
        &.{ text(rt, "foo"), with_default, stored },
        false,
    );
    const stored_zero = plain(rt, &.{.{ .name = "foo", .value = number(0) }});
    try expect_bool(
        rt,
        state,
        "useDefaultValueOption",
        &.{ text(rt, "foo"), with_default, stored_zero },
        false,
    );
    const no_default = option_config(rt, "string", "");
    try expect_bool(
        rt,
        state,
        "useDefaultValueOption",
        &.{ text(rt, "foo"), no_default, null_value },
        false,
    );
    const undefined_default = plain(rt, &.{
        .{ .name = "type", .value = text(rt, "string") },
        .{ .name = "default", .value = undefined_value },
    });
    try expect_bool(
        rt,
        state,
        "useDefaultValueOption",
        &.{ text(rt, "foo"), undefined_default, null_value },
        false,
    );
    const null_default = plain(rt, &.{
        .{ .name = "type", .value = text(rt, "string") },
        .{ .name = "default", .value = null_value },
    });
    try expect_bool(
        rt,
        state,
        "useDefaultValueOption",
        &.{ text(rt, "foo"), null_default, empty_values },
        true,
    );
    const config_prototype = plain(rt, &.{.{ .name = "default", .value = text(rt, "x") }});
    const inherited_default = with_prototype(rt, config_prototype, &.{
        .{ .name = "type", .value = text(rt, "string") },
    });
    try expect_bool(
        rt,
        state,
        "useDefaultValueOption",
        &.{ text(rt, "foo"), inherited_default, empty_values },
        false,
    );
    const values_prototype = plain(rt, &.{.{ .name = "foo", .value = text(rt, "y") }});
    const inherited_values = with_prototype(rt, values_prototype, &.{});
    try expect_bool(
        rt,
        state,
        "useDefaultValueOption",
        &.{ text(rt, "foo"), with_default, inherited_values },
        false,
    );
    const null_values = try helper_outcome(
        rt,
        state,
        "useDefaultValueOption",
        &.{ text(rt, "foo"), with_default, null_value },
    );
    try expect_thrown(
        rt,
        null_values,
        "TypeError",
        "",
        "Cannot read properties of null (reading 'foo')",
    );
}

test "parseArgs utils helpers keep working when prototype methods are replaced" {
    //
    // The primordials were captured when the module state was made, so replacing
    // String.prototype.charAt, String.prototype.startsWith, String.prototype.includes,
    // Object.prototype.hasOwnProperty, Object.entries and Array.prototype.find after
    // that changes none of the helpers, as it changed none of the JavaScript module's.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const replacement = try node_shared.state_get(rt, state, "isOptionValue");
    const string_prototype = runtime_state.intrinsic(rt, .string_prototype);
    try node_shared.set_property(rt, string_prototype, "charAt", replacement);
    try node_shared.set_property(rt, string_prototype, "startsWith", replacement);
    try node_shared.set_property(rt, string_prototype, "includes", replacement);
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    try node_shared.set_property(rt, object_prototype, "hasOwnProperty", replacement);
    const object_constructor = try node_shared.read_global(rt, "Object");
    try node_shared.set_property(rt, object_constructor, "entries", replacement);
    const array_prototype = runtime_state.intrinsic(rt, .array_prototype);
    try node_shared.set_property(rt, array_prototype, "find", replacement);
    try expect_bool(rt, state, "isLoneShortOption", &.{text(rt, "-f")}, true);
    try expect_bool(rt, state, "isLoneLongOption", &.{text(rt, "--foo")}, true);
    try expect_bool(rt, state, "isLongOptionAndValue", &.{text(rt, "--foo=bar")}, true);
    try expect_bool(rt, state, "isOptionLikeValue", &.{text(rt, "-x")}, true);
    const target = plain(rt, &.{.{ .name = "own", .value = number(1) }});
    const missing = try call_helper(rt, state, "objectGetOwn", &.{ target, text(rt, "nope") });
    try testing.expectEqual(undefined_value, missing);
    const options = plain(rt, &.{.{ .name = "foo", .value = option_config(rt, "string", "f") }});
    const found = try call_helper(
        rt,
        state,
        "findLongOptionForShort",
        &.{ text(rt, "f"), options },
    );
    try expect_text(rt, found, "foo");
    try expect_bool(rt, state, "isShortOptionAndValue", &.{ text(rt, "-fFILE"), options }, true);
}

test "parseArgs utils direct helpers" {
    //
    // The Zig helpers under the exported functions: the boolean and equality results,
    // the own-property and character reads through the captured primordials, the
    // destructuring read with its TypeError messages, and the state reads and calls.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    try testing.expect(node_parse_args_utils.is_option_value(text(rt, "-x")));
    try testing.expect(!node_parse_args_utils.is_option_value(null_value));
    try testing.expect(!node_parse_args_utils.is_option_value(undefined_value));
    try testing.expectEqual(value_module.true_value, node_parse_args_utils.bool_value(true));
    try testing.expectEqual(value_module.false_value, node_parse_args_utils.bool_value(false));
    try testing.expect(node_parse_args_utils.is_truthy(text(rt, "x")));
    try testing.expect(!node_parse_args_utils.is_truthy(text(rt, "")));
    try testing.expect(!node_parse_args_utils.is_truthy(number(0)));
    try testing.expect(node_parse_args_utils.strict_equal(rt, text(rt, "x"), text(rt, "x")));
    try testing.expect(node_parse_args_utils.strict_equal(rt, number(0), number(-0.0)));
    const nan = number(std.math.nan(f64));
    try testing.expect(!node_parse_args_utils.strict_equal(rt, nan, nan));
    try testing.expect(!node_parse_args_utils.strict_equal(rt, null_value, undefined_value));
    const target = plain(rt, &.{.{ .name = "own", .value = number(7) }});
    try testing.expect(try node_parse_args_utils.has_own(rt, state, target, text(rt, "own")));
    try testing.expect(!try node_parse_args_utils.has_own(rt, state, target, text(rt, "nope")));
    const character = try node_parse_args_utils.char_at(rt, state, text(rt, "-f"), 1);
    try expect_text(rt, character, "f");
    const by_key = try node_parse_args_utils.get_key(rt, target, text(rt, "own"));
    try testing.expectEqual(number(7), by_key);
    const by_name = try node_parse_args_utils.get_named(rt, target, "own");
    try testing.expectEqual(number(7), by_name);
    const entry = array_of(rt, &.{ text(rt, "foo"), number(9) });
    const entry_name = try node_parse_args_utils.destructure_index(rt, entry, 0);
    try expect_text(rt, entry_name, "foo");
    const entry_value = try node_parse_args_utils.destructure_index(rt, entry, 1);
    try testing.expectEqual(number(9), entry_value);
    const null_entry = test_runtime.outcome_of(
        rt,
        node_parse_args_utils.destructure_index(rt, null_value, 1),
    );
    try expect_thrown(
        rt,
        null_entry,
        "TypeError",
        "",
        "Cannot destructure property '1' of 'null' as it is null.",
    );
    const undefined_entry = test_runtime.outcome_of(
        rt,
        node_parse_args_utils.destructure_index(rt, undefined_value, 0),
    );
    try expect_thrown(
        rt,
        undefined_entry,
        "TypeError",
        "",
        "Cannot destructure property '0' of 'undefined' as it is undefined.",
    );
    const held = try node_parse_args_utils.module_value(rt, state, "validateObject");
    try testing.expect(object.is_callable(held));
    const entries = try node_parse_args_utils.call_module_value(
        rt,
        state,
        "ObjectEntries",
        &.{target},
    );
    try testing.expectEqual(@as(u64, 1), array_module.length_of(entries));
    const made = node_parse_args_utils.make_function(
        rt,
        state,
        node_parse_args_utils.is_option_value_body,
        "isOptionValue",
        1,
    );
    try testing.expect(object.is_constructor(made));
    try expect_text(rt, try property(rt, made, "name"), "isOptionValue");
}
