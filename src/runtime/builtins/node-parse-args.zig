//
// Implements node:internal/util/parse_args/parse_args in Zig: node's util.parseArgs,
// following lib/internal/util/parse_args/parse_args.js from v26.15.0 as jsn's JavaScript
// copy of it stood. The primordials the JavaScript module destructured, the validators
// and error constructors it imported from node:internal/errors and the helpers it
// imported from node:internal/util/parse_args/utils are captured in a shared state
// object when the module evaluates and called from there, and property reads and writes
// go through the same lookups the JavaScript made, so getters, proxies and replaced
// prototype methods behave as they did, and replacing Array.prototype.push and its kin
// after this module evaluates changes none of the parsing, as the primordials kept the
// JavaScript module's parsing unchanged. Without an `args` option it parses the
// program's arguments, process.argv from index 1, since a compiled program's argv holds
// no script. node-modules.zig evaluates the module by
// calling evaluate_parse_args here. docs/node-modules.md explains how built-in modules
// work.
//

const std = @import("std");
const array_module = @import("../array.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const node_modules = @import("node-modules.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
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
const null_value = value_module.null_value;
const undefined_value = value_module.undefined_value;

//
// The primordial names the JavaScript module destructured from node:internal/primordials,
// in the order it destructured them, which is the order create_parse_args reads them
// from the primordials object into the shared state.
//
pub const primordial_names = [_][]const u8{
    "ArrayPrototypeForEach",
    "ArrayPrototypeMap",
    "ArrayPrototypePush",
    "ArrayPrototypePushApply",
    "ArrayPrototypeShift",
    "ArrayPrototypeSlice",
    "ArrayPrototypeUnshiftApply",
    "ObjectEntries",
    "ObjectPrototypeHasOwnProperty",
    "StringPrototypeCharAt",
    "StringPrototypeIndexOf",
    "StringPrototypeSlice",
    "StringPrototypeStartsWith",
};

//
// The names the JavaScript module imported from node:internal/errors, in the order its
// two import statements listed them: the validators first and the error constructors
// after the utils import. evaluate_parse_args takes each from the dependency's exports
// into a state object create_parse_args copies from.
//
pub const error_names = [_][]const u8{
    "validateArray",
    "validateBoolean",
    "validateBooleanArray",
    "validateObject",
    "validateString",
    "validateStringArray",
    "validateUnion",
    "ERR_INVALID_ARG_VALUE",
    "ERR_PARSE_ARGS_INVALID_OPTION_VALUE",
    "ERR_PARSE_ARGS_UNEXPECTED_POSITIONAL",
    "ERR_PARSE_ARGS_UNKNOWN_OPTION",
};

//
// The names the JavaScript module imported from node:internal/util/parse_args/utils, in
// the order its import statement listed them. evaluate_parse_args takes each from the
// dependency's exports into a state object create_parse_args copies from.
//
pub const utils_names = [_][]const u8{
    "findLongOptionForShort",
    "isLoneLongOption",
    "isLoneShortOption",
    "isLongOptionAndValue",
    "isOptionValue",
    "isOptionLikeValue",
    "isShortOptionAndValue",
    "isShortOptionGroup",
    "useDefaultValueOption",
    "objectGetOwn",
    "optionsGetOwn",
};

//
// Fills node:internal/util/parse_args/parse_args' export, the parseArgs function. The
// dependencies are node:internal/primordials first, whose default export is the object
// the JavaScript destructured, node:internal/errors second and
// node:internal/util/parse_args/utils third, the order the module table lists them.
//
pub fn evaluate_parse_args(rt: *Runtime, index: u64) Thrown!void {
    const primordials = try node_modules.dependency_export(rt, index, 0, "default");
    assert(value_module.is_object(primordials));
    const errors_state = node_shared.make_state(rt);
    for (error_names) |name| {
        const held = try node_modules.dependency_export(rt, index, 1, name);
        assert(object.is_callable(held));
        node_shared.state_set(rt, errors_state, name, held);
    }
    const utils_state = node_shared.make_state(rt);
    for (utils_names) |name| {
        const held = try node_modules.dependency_export(rt, index, 2, name);
        assert(object.is_callable(held));
        node_shared.state_set(rt, utils_state, name, held);
    }
    const state = try create_parse_args(rt, primordials, errors_state, utils_state);
    assert(value_module.is_object(state));
    const parse_args_fn = try node_shared.state_get(rt, state, "parseArgs");
    assert(object.is_callable(parse_args_fn));
    assert(!object.is_constructor(parse_args_fn));
    try node_modules.set_export(rt, index, "parseArgs", parse_args_fn);
}

//
// Makes the parseArgs function, sharing one state object holding the primordials the
// JavaScript module destructured, the validators and error constructors it imported from
// node:internal/errors, the helpers it imported from the utils module and the frozen
// empty object its default parameter took, and returns the state. The destructuring
// reads run in the JavaScript module's order, then the imports are copied from the state
// objects holding them, then the empty object is made and frozen through the global
// Object, as the JavaScript module read Object.freeze when it evaluated, so a program
// that replaced the global Object before this module evaluates gets the replacement's
// freeze called on the empty object, as it did there. parseArgs is not constructible and
// has length zero and no prototype property, as the arrow function with a defaulted
// parameter was.
//
pub fn create_parse_args(
    rt: *Runtime,
    primordials: Value,
    errors_state: Value,
    utils_state: Value,
) Thrown!Value {
    assert(value_module.is_object(primordials));
    assert(value_module.is_object(errors_state));
    assert(value_module.is_object(utils_state));
    const state = node_shared.make_state(rt);
    for (primordial_names) |name| {
        const held = try node_shared.property(rt, primordials, name);
        assert(object.is_callable(held));
        node_shared.state_set(rt, state, name, held);
    }
    for (error_names) |name| {
        const held = try node_shared.state_get(rt, errors_state, name);
        assert(object.is_callable(held));
        node_shared.state_set(rt, state, name, held);
    }
    for (utils_names) |name| {
        const held = try node_shared.state_get(rt, utils_state, name);
        assert(object.is_callable(held));
        node_shared.state_set(rt, state, name, held);
    }
    const empty = object.create_object(rt, null_value);
    assert(value_module.is_object(empty));
    const object_constructor = try node_shared.read_global(rt, "Object");
    const freeze = try get_named(rt, object_constructor, "freeze");
    const frozen = try function.call(rt, freeze, object_constructor, &.{empty});
    node_shared.state_set(rt, state, "kEmptyObject", frozen);
    const parse_args_fn = define.create_function(
        rt,
        parse_args_body,
        define.key_of(rt, "parseArgs"),
        0,
    );
    define.slots_of(parse_args_fn)[0] = state;
    assert(object.is_callable(parse_args_fn));
    assert(!object.is_constructor(parse_args_fn));
    node_shared.state_set(rt, state, "parseArgs", parse_args_fn);
    assert(value_module.is_object(state));
    return state;
}

//
// Returns the value the shared state holds under `name`: a primordial, a validator, an
// error constructor or a utils helper.
//
pub fn module_value(rt: *Runtime, state: Value, name: []const u8) Thrown!Value {
    assert(value_module.is_object(state));
    assert(name.len > 0);
    return node_shared.state_get(rt, state, name);
}

//
// Calls the function the shared state holds under `name`, a primordial, a validator or a
// utils helper, with undefined as `this` and `arguments`, as the JavaScript module
// called its destructured and imported values, and returns what it returns.
//
pub fn call_module_value(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    arguments: []const Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(name.len > 0);
    const callee = try module_value(rt, state, name);
    return function.call(rt, callee, undefined_value, arguments);
}

//
// Returns property `key` of `target`, converting `key` to a property key first, as
// indexing in JavaScript does: a string, symbol or number key stays itself, and any
// other key converts through ToPrimitive and ToString.
//
pub fn get_key(rt: *Runtime, target: Value, key: Value) Thrown!Value {
    assert(target != value_module.empty_value);
    assert(key != value_module.exception_value);
    const property_key = try conversions.to_property_key(rt, key);
    assert(object.is_property_key(property_key));
    return conversions.get_value_property(rt, target, property_key);
}

//
// Assigns `value` to property `key` of `target`, converting `key` to a property key
// first, as an assignment in JavaScript does in a module's strict mode, so a frozen or
// accessor-only property throws.
//
pub fn set_key(rt: *Runtime, target: Value, key: Value, value: Value) Thrown!void {
    assert(value_module.is_object(target));
    assert(key != value_module.exception_value);
    const property_key = try conversions.to_property_key(rt, key);
    assert(object.is_property_key(property_key));
    try object.set_property(rt, target, property_key, value);
}

//
// Returns property `name` of `target`, as reading it in JavaScript does.
//
pub fn get_named(rt: *Runtime, target: Value, name: []const u8) Thrown!Value {
    assert(name.len > 0);
    assert(target != value_module.empty_value);
    return node_shared.property(rt, target, name);
}

//
// Assigns `value` to property `name` of `target`, as an assignment in JavaScript does in
// a module's strict mode.
//
pub fn set_named(rt: *Runtime, target: Value, name: []const u8, value: Value) Thrown!void {
    assert(name.len > 0);
    assert(value_module.is_object(target));
    try node_shared.set_property(rt, target, name, value);
}

//
// Returns the value destructuring property `index` of `target` gives, as the
// `({ 0: longOption, 1: optionConfig })` parameters of the JavaScript module's entries
// callbacks read them, throwing the TypeError destructuring null or undefined throws.
// ObjectEntries gives entry arrays, so the throw is for a primordials object whose
// ObjectEntries a program replaced before this module evaluated.
//
pub fn destructure_index(rt: *Runtime, target: Value, index: u32) Thrown!Value {
    assert(target != value_module.empty_value);
    assert(index <= 1);
    if (target == null_value) {
        if (index == 0) {
            return errors.throw_type_error(
                rt,
                "Cannot destructure property '0' of 'null' as it is null.",
            );
        }
        return errors.throw_type_error(
            rt,
            "Cannot destructure property '1' of 'null' as it is null.",
        );
    }
    if (target == undefined_value) {
        if (index == 0) {
            return errors.throw_type_error(
                rt,
                "Cannot destructure property '0' of 'undefined' as it is undefined.",
            );
        }
        return errors.throw_type_error(
            rt,
            "Cannot destructure property '1' of 'undefined' as it is undefined.",
        );
    }
    return get_key(rt, target, value_module.from_number(@floatFromInt(index)));
}

//
// Returns whether `first` and `second` are strictly equal, as === compares them.
//
pub fn strict_equal(rt: *Runtime, first: Value, second: Value) bool {
    assert(first != value_module.empty_value);
    assert(second != value_module.exception_value);
    const equal = operators.strictly_equal(rt, first, second);
    if (first == second) {
        assert(equal or value_module.is_number(first));
    }
    return equal;
}

//
// Returns whether `value` is truthy, as a condition in JavaScript reads it.
//
pub fn is_truthy(value: Value) bool {
    assert(value != value_module.empty_value);
    assert(value != value_module.exception_value);
    const truthy = conversions.to_boolean(value);
    if (value == value_module.true_value) {
        assert(truthy);
    }
    if (value == value_module.false_value) {
        assert(!truthy);
    }
    return truthy;
}

//
// Returns the boolean value of `held`, for storing a flag the JavaScript module held as
// a boolean value.
//
pub fn bool_value(held: bool) Value {
    if (held) {
        return value_module.true_value;
    }
    return value_module.false_value;
}

//
// Returns the number value of `held`, for an index the JavaScript module held as a
// number.
//
pub fn number_value(held: f64) Value {
    const made = value_module.from_number(held);
    assert(value_module.is_number(made));
    assert(value_module.to_number_unchecked(made) == held);
    return made;
}

//
// Converts `value` to a string as a template substitution does, so a symbol throws and
// an object's toString runs, and returns the string.
//
pub fn text_of(rt: *Runtime, value: Value) Thrown!Value {
    assert(value != value_module.exception_value);
    const held = try conversions.to_string(rt, value);
    assert(value_module.is_string(held));
    return held;
}

//
// Returns the strings in `parts` joined end to end, as a template literal joined its
// pieces and substitutions. Each part is a string already, converted where the template
// evaluated it, in the template's order.
//
pub fn join_text(rt: *Runtime, parts: []const Value) Thrown!Value {
    assert(parts.len > 0);
    var joined = parts[0];
    assert(value_module.is_string(joined));
    for (parts[1..]) |part| {
        assert(value_module.is_string(part));
        joined = try string.concat(rt, joined, part);
    }
    assert(value_module.is_string(joined));
    return joined;
}

//
// Returns whether `target` holds `key` as an own property, through the
// ObjectPrototypeHasOwnProperty primordial the JavaScript module called ObjectHasOwn.
// Null and undefined throw, as the primordial throws on them.
//
pub fn has_own(rt: *Runtime, state: Value, target: Value, key: Value) Thrown!bool {
    assert(value_module.is_object(state));
    assert(key != value_module.exception_value);
    const held = try call_module_value(
        rt,
        state,
        "ObjectPrototypeHasOwnProperty",
        &.{ target, key },
    );
    return is_truthy(held);
}

//
// Returns the character at `index` of `target` as the StringPrototypeCharAt primordial
// gives it, converting `target` to a string as that method does.
//
pub fn char_at(rt: *Runtime, state: Value, target: Value, index: Value) Thrown!Value {
    assert(value_module.is_object(state));
    assert(index != value_module.exception_value);
    const held = try call_module_value(rt, state, "StringPrototypeCharAt", &.{ target, index });
    assert(value_module.is_string(held));
    return held;
}

//
// Returns `target` from `start` on as the StringPrototypeSlice primordial gives it,
// converting `target` to a string as that method does.
//
pub fn slice_from(rt: *Runtime, state: Value, target: Value, start: Value) Thrown!Value {
    assert(value_module.is_object(state));
    assert(start != value_module.exception_value);
    const held = try call_module_value(rt, state, "StringPrototypeSlice", &.{ target, start });
    assert(value_module.is_string(held));
    return held;
}

//
// Returns `target` from `start` to `end` as the StringPrototypeSlice primordial gives
// it, converting `target` to a string as that method does.
//
pub fn slice_between(
    rt: *Runtime,
    state: Value,
    target: Value,
    start: Value,
    end: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(start != value_module.exception_value);
    assert(end != value_module.exception_value);
    const held = try call_module_value(
        rt,
        state,
        "StringPrototypeSlice",
        &.{ target, start, end },
    );
    assert(value_module.is_string(held));
    return held;
}

//
// Returns whether `target` starts with `prefix` as the StringPrototypeStartsWith
// primordial returns, converting `target` to a string as that method does.
//
pub fn starts_with(rt: *Runtime, state: Value, target: Value, prefix: []const u8) Thrown!bool {
    assert(value_module.is_object(state));
    assert(prefix.len > 0);
    const held = try call_module_value(
        rt,
        state,
        "StringPrototypeStartsWith",
        &.{ target, node_shared.text_value(rt, prefix) },
    );
    return is_truthy(held);
}

//
// Adds `value` at the end of `list` through the ArrayPrototypePush primordial, as the
// JavaScript module added to its tokens, positionals and expanded groups, so a replaced
// Array.prototype.push changes none of them.
//
pub fn push_value(rt: *Runtime, state: Value, list: Value, value: Value) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(list));
    _ = try call_module_value(rt, state, "ArrayPrototypePush", &.{ list, value });
}

//
// Returns property `prop` of `obj` when it is an own property and undefined otherwise,
// by calling the objectGetOwn helper the JavaScript module imported from the utils
// module.
//
pub fn object_get_own(rt: *Runtime, state: Value, obj: Value, prop: Value) Thrown!Value {
    assert(value_module.is_object(state));
    assert(prop != value_module.exception_value);
    return call_module_value(rt, state, "objectGetOwn", &.{ obj, prop });
}

//
// Returns the own property named `name` of `obj`, or undefined when `obj` does not hold
// it as an own property, by calling the imported objectGetOwn helper.
//
pub fn object_get_own_named(
    rt: *Runtime,
    state: Value,
    obj: Value,
    name: []const u8,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(name.len > 0);
    return object_get_own(rt, state, obj, node_shared.text_value(rt, name));
}

//
// Returns property `name` of the option configuration `options` holds under
// `long_option`, or undefined when either is not an own property, by calling the
// optionsGetOwn helper the JavaScript module imported from the utils module.
//
pub fn options_get_own(
    rt: *Runtime,
    state: Value,
    options: Value,
    long_option: Value,
    name: []const u8,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(name.len > 0);
    const prop = node_shared.text_value(rt, name);
    return call_module_value(rt, state, "optionsGetOwn", &.{ options, long_option, prop });
}

//
// Throws an error made with the node error constructor the shared state holds under
// `name`, with `arguments`, as the JavaScript module threw `new ERR_...( ... )`, so the
// message and code are the errors module's.
//
pub fn throw_from_state(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    arguments: []const Value,
) Thrown {
    assert(value_module.is_object(state));
    assert(name.len > 0);
    const constructor = try module_value(rt, state, name);
    assert(object.is_constructor(constructor));
    return node_shared.throw_node_error(rt, constructor, arguments);
}

//
// Makes a callback function holding `holder` in its first slot, not constructible, with
// length one and no name, as the arrow functions the JavaScript module passed to
// ArrayPrototypeMap and ArrayPrototypeForEach were. The holder is a state object holding
// the shared state and the closure variables the arrow function read and wrote.
//
pub fn make_callback(
    rt: *Runtime,
    comptime body: define.NativeBody,
    holder: Value,
) Value {
    assert(value_module.is_object(holder));
    const made = define.create_function(rt, body, node_shared.text_value(rt, ""), 1);
    define.slots_of(made)[0] = holder;
    assert(object.is_callable(made));
    assert(!object.is_constructor(made));
    return made;
}

//
// Defines property `name` of `target` with `value` as an object literal defines it:
// writable, enumerable and configurable. The target must not hold the property yet.
//
pub fn define_field(rt: *Runtime, target: Value, name: []const u8, value: Value) void {
    assert(name.len > 0);
    assert(value_module.is_object(target));
    node_shared.define_data(rt, target, name, value, attribute.default_data);
}

//
// Makes an option token object with the fields the JavaScript module's object literal
// gave it, in its order: kind, name, rawName, index, value and inlineValue, the last
// two present even when undefined.
//
pub fn make_option_token(
    rt: *Runtime,
    name: Value,
    raw_name: Value,
    index: f64,
    value: Value,
    inline_value: Value,
) Value {
    assert(name != value_module.exception_value);
    assert(raw_name != value_module.exception_value);
    const token = object.create_plain_object(rt);
    define_field(rt, token, "kind", node_shared.text_value(rt, "option"));
    define_field(rt, token, "name", name);
    define_field(rt, token, "rawName", raw_name);
    define_field(rt, token, "index", number_value(index));
    define_field(rt, token, "value", value);
    define_field(rt, token, "inlineValue", inline_value);
    assert(value_module.is_object(token));
    return token;
}

//
// Makes a positional token object with the fields the JavaScript module's object literal
// gave it, in its order: kind, index and value.
//
pub fn make_positional_token(rt: *Runtime, index: f64, value: Value) Value {
    assert(value != value_module.exception_value);
    assert(index >= 0);
    const token = object.create_plain_object(rt);
    define_field(rt, token, "kind", node_shared.text_value(rt, "positional"));
    define_field(rt, token, "index", number_value(index));
    define_field(rt, token, "value", value);
    assert(value_module.is_object(token));
    return token;
}

//
// Makes an option-terminator token object with the fields the JavaScript module's object
// literal gave it, in its order: kind and index.
//
pub fn make_terminator_token(rt: *Runtime, index: f64) Value {
    assert(index >= 0);
    const token = object.create_plain_object(rt);
    define_field(rt, token, "kind", node_shared.text_value(rt, "option-terminator"));
    define_field(rt, token, "index", number_value(index));
    assert(value_module.is_object(token));
    return token;
}

//
// getMainArgs(): the arguments parseArgs parses when no `args` option is given,
// ArrayPrototypeSlice of the global process.argv from index 1. node slices from 2, to
// leave out node and the script, or from 1 when --eval or --print gave the program; a
// compiled program's argv holds its executable and no script, and jsn has no --eval, so
// the program's arguments start at 1.
//
pub fn get_main_args(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const process = try node_shared.read_global(rt, "process");
    const argv = try conversions.get_value_property(rt, process, define.key_of(rt, "argv"));
    return call_module_value(rt, state, "ArrayPrototypeSlice", &.{ argv, number_value(1) });
}

//
// Throws for a possible usage error in strict mode, as checkOptionLikeValue did: when
// the option token's value was not given inline and looks like an option itself, as in
// `--port --verbose` with port a string option, the value is ambiguous and
// ERR_PARSE_ARGS_INVALID_OPTION_VALUE is thrown with the example that matches how the
// option was written, short or long.
//
pub fn check_option_like_value(rt: *Runtime, state: Value, token: Value) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(token));
    const inline_value = try get_named(rt, token, "inlineValue");
    if (is_truthy(inline_value)) {
        return;
    }
    const value = try get_named(rt, token, "value");
    const like = try call_module_value(rt, state, "isOptionLikeValue", &.{value});
    if (!is_truthy(like)) {
        return;
    }
    const raw_name = try get_named(rt, token, "rawName");
    var example = undefined_value;
    if (try starts_with(rt, state, raw_name, "--")) {
        example = try join_text(rt, &.{
            node_shared.text_value(rt, "'"),
            try text_of(rt, raw_name),
            node_shared.text_value(rt, "=-XYZ'"),
        });
    } else {
        const name = try get_named(rt, token, "name");
        example = try join_text(rt, &.{
            node_shared.text_value(rt, "'--"),
            try text_of(rt, name),
            node_shared.text_value(rt, "=-XYZ' or '"),
            try text_of(rt, raw_name),
            node_shared.text_value(rt, "-XYZ'"),
        });
    }
    assert(value_module.is_string(example));
    const message = try join_text(rt, &.{
        node_shared.text_value(rt, "Option '"),
        try text_of(rt, raw_name),
        node_shared.text_value(
            rt,
            "' argument is ambiguous.\nDid you forget to specify the option argument for '",
        ),
        try text_of(rt, raw_name),
        node_shared.text_value(
            rt,
            "'?\nTo specify an option argument starting with a dash use ",
        ),
        example,
        node_shared.text_value(rt, "."),
    });
    return throw_from_state(
        rt,
        state,
        "ERR_PARSE_ARGS_INVALID_OPTION_VALUE",
        &.{message},
    );
}

//
// Throws for a usage error in strict mode, as checkOptionUsage did: an option the
// configuration does not hold is ERR_PARSE_ARGS_UNKNOWN_OPTION, with a negated boolean
// option `--no-foo` allowed when allowNegative is set and foo is configured as a
// boolean; a string option without a string value and a boolean option with a value
// are ERR_PARSE_ARGS_INVALID_OPTION_VALUE, naming the option with its short form when
// it has one. The configuration and token properties are read in the JavaScript
// module's order.
//
pub fn check_option_usage(
    rt: *Runtime,
    state: Value,
    config: Value,
    token: Value,
) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(config));
    assert(value_module.is_object(token));
    var token_name = try get_named(rt, token, "name");
    const options = try get_named(rt, config, "options");
    if (!try has_own(rt, state, options, token_name)) {
        const allow_negative = try get_named(rt, config, "allowNegative");
        var negated = false;
        if (is_truthy(allow_negative)) {
            if (try starts_with(rt, state, token_name, "no-")) {
                negated = true;
            }
        }
        if (negated) {
            token_name = try slice_from(rt, state, token_name, number_value(3));
            const negated_options = try get_named(rt, config, "options");
            var unknown = false;
            if (!try has_own(rt, state, negated_options, token_name)) {
                unknown = true;
            } else {
                const negated_type = try options_get_own(
                    rt,
                    state,
                    negated_options,
                    token_name,
                    "type",
                );
                if (!strict_equal(rt, negated_type, node_shared.text_value(rt, "boolean"))) {
                    unknown = true;
                }
            }
            if (unknown) {
                const raw_name = try get_named(rt, token, "rawName");
                const allow_positionals = try get_named(rt, config, "allowPositionals");
                return throw_from_state(
                    rt,
                    state,
                    "ERR_PARSE_ARGS_UNKNOWN_OPTION",
                    &.{ raw_name, allow_positionals },
                );
            }
        } else {
            const raw_name = try get_named(rt, token, "rawName");
            const allow_positionals = try get_named(rt, config, "allowPositionals");
            return throw_from_state(
                rt,
                state,
                "ERR_PARSE_ARGS_UNKNOWN_OPTION",
                &.{ raw_name, allow_positionals },
            );
        }
    }
    const short_options = try get_named(rt, config, "options");
    const short = try options_get_own(rt, state, short_options, token_name, "short");
    var short_and_long = undefined_value;
    if (is_truthy(short)) {
        short_and_long = try join_text(rt, &.{
            node_shared.text_value(rt, "-"),
            try text_of(rt, short),
            node_shared.text_value(rt, ", --"),
            try text_of(rt, token_name),
        });
    } else {
        short_and_long = try join_text(rt, &.{
            node_shared.text_value(rt, "--"),
            try text_of(rt, token_name),
        });
    }
    assert(value_module.is_string(short_and_long));
    const type_options = try get_named(rt, config, "options");
    const option_type = try options_get_own(rt, state, type_options, token_name, "type");
    if (strict_equal(rt, option_type, node_shared.text_value(rt, "string"))) {
        const value = try get_named(rt, token, "value");
        if (!value_module.is_string(value)) {
            const message = try join_text(rt, &.{
                node_shared.text_value(rt, "Option '"),
                short_and_long,
                node_shared.text_value(rt, " <value>' argument missing"),
            });
            return throw_from_state(
                rt,
                state,
                "ERR_PARSE_ARGS_INVALID_OPTION_VALUE",
                &.{message},
            );
        }
    }
    if (strict_equal(rt, option_type, node_shared.text_value(rt, "boolean"))) {
        const value = try get_named(rt, token, "value");
        if (value != null_value) {
            if (value != undefined_value) {
                const message = try join_text(rt, &.{
                    node_shared.text_value(rt, "Option '"),
                    short_and_long,
                    node_shared.text_value(rt, "' does not take an argument"),
                });
                return throw_from_state(
                    rt,
                    state,
                    "ERR_PARSE_ARGS_INVALID_OPTION_VALUE",
                    &.{message},
                );
            }
        }
    }
}

//
// Stores an option token's value in `values`, as storeOption did: an option named
// `__proto__` is left out; a negated boolean `--no-foo` with no value stores false
// under foo and renames the token to foo, which the tokens a caller asked for then
// show; a value of null or undefined stores true, preserving the writer's intent for
// the caller to deal with rather than the configured type; and a multiple option
// collects its values in an array, made at its first value and pushed to after, through
// the ArrayPrototypePush primordial. `values` has a null prototype, so reading it for a
// multiple option's array needs no own-property check.
//
pub fn store_option(
    rt: *Runtime,
    state: Value,
    token: Value,
    options: Value,
    values: Value,
    allow_negative: Value,
) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(token));
    assert(value_module.is_object(values));
    var long_option = try get_named(rt, token, "name");
    var option_value = try get_named(rt, token, "value");
    if (strict_equal(rt, long_option, node_shared.text_value(rt, "__proto__"))) {
        return;
    }
    var negated = false;
    if (is_truthy(allow_negative)) {
        if (try starts_with(rt, state, long_option, "no-")) {
            if (option_value == undefined_value) {
                negated = true;
            }
        }
    }
    if (negated) {
        long_option = try slice_from(rt, state, long_option, number_value(3));
        try set_named(rt, token, "name", long_option);
        option_value = value_module.false_value;
    }
    var new_value = option_value;
    if (new_value == null_value) {
        new_value = value_module.true_value;
    }
    if (new_value == undefined_value) {
        new_value = value_module.true_value;
    }
    const multiple = try options_get_own(rt, state, options, long_option, "multiple");
    if (is_truthy(multiple)) {
        const current = try get_key(rt, values, long_option);
        if (is_truthy(current)) {
            const held = try get_key(rt, values, long_option);
            try push_value(rt, state, held, new_value);
        } else {
            const collected = array_module.create_array_from(rt, &.{new_value});
            try set_key(rt, values, long_option, collected);
        }
    } else {
        try set_key(rt, values, long_option, new_value);
    }
}

//
// Stores a default value in `values` under `long_option`, as storeDefaultOption did,
// leaving an option named `__proto__` out.
//
pub fn store_default_option(
    rt: *Runtime,
    long_option: Value,
    option_value: Value,
    values: Value,
) Thrown!void {
    assert(long_option != value_module.exception_value);
    assert(value_module.is_object(values));
    if (strict_equal(rt, long_option, node_shared.text_value(rt, "__proto__"))) {
        return;
    }
    try set_key(rt, values, long_option, option_value);
}

//
// The callback ArrayPrototypeMap runs over the arguments after an option terminator,
// holding a state object with the next token index in its first slot, as the arrow
// function in the JavaScript module closed over the index variable it incremented for
// each positional argument it made a token for.
//
pub fn map_positional_callback_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = define.slots_of(call.callee)[0];
    assert(value_module.is_object(holder));
    const held = try node_shared.state_get(rt, holder, "index");
    assert(value_module.is_number(held));
    const index = value_module.to_number_unchecked(held) + 1;
    node_shared.state_set(rt, holder, "index", number_value(index));
    const token = make_positional_token(rt, index, argument(call, 0));
    assert(value_module.is_object(token));
    return token;
}

//
// Processes `args` into tokens, as argsToTokens did: option tokens with their value
// when one was taken, positional tokens and an option-terminator token for a bare
// '--', after which every remaining argument is positional. A short option group is
// expanded back into the remaining arguments, so its members share the group's index,
// and a string option in the middle of a group takes the rest of the group as its
// value. The remaining arguments are a copy taken through the ArrayPrototypeSlice
// primordial and shifted through ArrayPrototypeShift, and the checks for each argument
// run in the JavaScript module's order through the imported utils helpers, so a
// non-string argument behaves as it behaved there: a number is positional and null
// throws reading its length.
//
pub fn args_to_tokens(
    rt: *Runtime,
    state: Value,
    args: Value,
    options: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(args != value_module.exception_value);
    const tokens = node_shared.make_array(rt);
    var index: f64 = -1;
    var group_count: f64 = 0;
    const remaining = try call_module_value(rt, state, "ArrayPrototypeSlice", &.{args});
    assert(value_module.is_object(remaining));
    while (true) {
        const remaining_length = try get_named(rt, remaining, "length");
        const has_remaining = try operators.compare(
            rt,
            .greater,
            remaining_length,
            number_value(0),
        );
        if (!has_remaining) {
            break;
        }
        const arg = try call_module_value(rt, state, "ArrayPrototypeShift", &.{remaining});
        const next_arg = try get_key(rt, remaining, number_value(0));
        if (group_count > 0) {
            group_count -= 1;
        } else {
            index += 1;
        }
        if (strict_equal(rt, arg, node_shared.text_value(rt, "--"))) {
            try push_value(rt, state, tokens, make_terminator_token(rt, index));
            const holder = node_shared.make_state(rt);
            node_shared.state_set(rt, holder, "index", number_value(index));
            const callback = make_callback(rt, map_positional_callback_body, holder);
            const mapped = try call_module_value(
                rt,
                state,
                "ArrayPrototypeMap",
                &.{ remaining, callback },
            );
            const held_index = try node_shared.state_get(rt, holder, "index");
            assert(value_module.is_number(held_index));
            index = value_module.to_number_unchecked(held_index);
            _ = try call_module_value(
                rt,
                state,
                "ArrayPrototypePushApply",
                &.{ tokens, mapped },
            );
            break;
        }
        const lone_short = try call_module_value(rt, state, "isLoneShortOption", &.{arg});
        if (is_truthy(lone_short)) {
            const short_option = try char_at(rt, state, arg, number_value(1));
            const long_option = try call_module_value(
                rt,
                state,
                "findLongOptionForShort",
                &.{ short_option, options },
            );
            var value = undefined_value;
            var inline_value = undefined_value;
            const option_type = try options_get_own(rt, state, options, long_option, "type");
            if (strict_equal(rt, option_type, node_shared.text_value(rt, "string"))) {
                const usable = try call_module_value(rt, state, "isOptionValue", &.{next_arg});
                if (is_truthy(usable)) {
                    value = try call_module_value(
                        rt,
                        state,
                        "ArrayPrototypeShift",
                        &.{remaining},
                    );
                    inline_value = value_module.false_value;
                }
            }
            const token = make_option_token(rt, long_option, arg, index, value, inline_value);
            try push_value(rt, state, tokens, token);
            if (value != null_value) {
                if (value != undefined_value) {
                    index += 1;
                }
            }
            continue;
        }
        const short_group = try call_module_value(
            rt,
            state,
            "isShortOptionGroup",
            &.{ arg, options },
        );
        if (is_truthy(short_group)) {
            const expanded = node_shared.make_array(rt);
            var at: f64 = 1;
            while (true) {
                const arg_length = try get_named(rt, arg, "length");
                const inside = try operators.compare(rt, .less, number_value(at), arg_length);
                if (!inside) {
                    break;
                }
                const short_option = try char_at(rt, state, arg, number_value(at));
                const long_option = try call_module_value(
                    rt,
                    state,
                    "findLongOptionForShort",
                    &.{ short_option, options },
                );
                const option_type = try options_get_own(
                    rt,
                    state,
                    options,
                    long_option,
                    "type",
                );
                var well_formed = false;
                if (!strict_equal(rt, option_type, node_shared.text_value(rt, "string"))) {
                    well_formed = true;
                } else {
                    const length_now = try get_named(rt, arg, "length");
                    const last = try operators.numeric(
                        rt,
                        .subtract,
                        length_now,
                        number_value(1),
                    );
                    if (strict_equal(rt, number_value(at), last)) {
                        well_formed = true;
                    }
                }
                if (well_formed) {
                    const piece = try join_text(rt, &.{
                        node_shared.text_value(rt, "-"),
                        try text_of(rt, short_option),
                    });
                    try push_value(rt, state, expanded, piece);
                } else {
                    const rest = try slice_from(rt, state, arg, number_value(at));
                    const piece = try join_text(rt, &.{
                        node_shared.text_value(rt, "-"),
                        try text_of(rt, rest),
                    });
                    try push_value(rt, state, expanded, piece);
                    break;
                }
                at += 1;
            }
            _ = try call_module_value(
                rt,
                state,
                "ArrayPrototypeUnshiftApply",
                &.{ remaining, expanded },
            );
            const expanded_length = try get_named(rt, expanded, "length");
            assert(value_module.is_number(expanded_length));
            group_count = value_module.to_number_unchecked(expanded_length);
            continue;
        }
        const short_and_value = try call_module_value(
            rt,
            state,
            "isShortOptionAndValue",
            &.{ arg, options },
        );
        if (is_truthy(short_and_value)) {
            const short_option = try char_at(rt, state, arg, number_value(1));
            const long_option = try call_module_value(
                rt,
                state,
                "findLongOptionForShort",
                &.{ short_option, options },
            );
            const value = try slice_from(rt, state, arg, number_value(2));
            const raw_name = try join_text(rt, &.{
                node_shared.text_value(rt, "-"),
                try text_of(rt, short_option),
            });
            const token = make_option_token(
                rt,
                long_option,
                raw_name,
                index,
                value,
                value_module.true_value,
            );
            try push_value(rt, state, tokens, token);
            continue;
        }
        const lone_long = try call_module_value(rt, state, "isLoneLongOption", &.{arg});
        if (is_truthy(lone_long)) {
            const long_option = try slice_from(rt, state, arg, number_value(2));
            var value = undefined_value;
            var inline_value = undefined_value;
            const option_type = try options_get_own(rt, state, options, long_option, "type");
            if (strict_equal(rt, option_type, node_shared.text_value(rt, "string"))) {
                const usable = try call_module_value(rt, state, "isOptionValue", &.{next_arg});
                if (is_truthy(usable)) {
                    value = try call_module_value(
                        rt,
                        state,
                        "ArrayPrototypeShift",
                        &.{remaining},
                    );
                    inline_value = value_module.false_value;
                }
            }
            const token = make_option_token(rt, long_option, arg, index, value, inline_value);
            try push_value(rt, state, tokens, token);
            if (value != null_value) {
                if (value != undefined_value) {
                    index += 1;
                }
            }
            continue;
        }
        const long_and_value = try call_module_value(
            rt,
            state,
            "isLongOptionAndValue",
            &.{arg},
        );
        if (is_truthy(long_and_value)) {
            const equal_index = try call_module_value(
                rt,
                state,
                "StringPrototypeIndexOf",
                &.{ arg, node_shared.text_value(rt, "=") },
            );
            const long_option = try slice_between(rt, state, arg, number_value(2), equal_index);
            const value_start = try operators.add(rt, equal_index, number_value(1));
            const value = try slice_from(rt, state, arg, value_start);
            const raw_name = try join_text(rt, &.{
                node_shared.text_value(rt, "--"),
                try text_of(rt, long_option),
            });
            const token = make_option_token(
                rt,
                long_option,
                raw_name,
                index,
                value,
                value_module.true_value,
            );
            try push_value(rt, state, tokens, token);
            continue;
        }
        try push_value(rt, state, tokens, make_positional_token(rt, index, arg));
    }
    assert(value_module.is_object(tokens));
    return tokens;
}

//
// Validates one option's configuration, as the entries callback in parseArgs did: the
// configuration is an object, its own `type` is 'string' or 'boolean', its own `short`
// when present is a single character, its own `multiple` when present is a boolean, and
// its own `default` when not undefined matches the type and the multiple flag, each
// through the validators from node:internal/errors so the messages and codes are theirs,
// in the JavaScript module's order.
//
pub fn validate_option_config(
    rt: *Runtime,
    state: Value,
    long_option: Value,
    option_config: Value,
) Thrown!void {
    assert(value_module.is_object(state));
    assert(long_option != value_module.exception_value);
    const prefix = try join_text(rt, &.{
        node_shared.text_value(rt, "options."),
        try text_of(rt, long_option),
    });
    _ = try call_module_value(rt, state, "validateObject", &.{ option_config, prefix });
    const option_type = try object_get_own_named(rt, state, option_config, "type");
    const type_name = try join_text(rt, &.{ prefix, node_shared.text_value(rt, ".type") });
    const union_values = array_module.create_array_from(rt, &.{
        node_shared.text_value(rt, "string"),
        node_shared.text_value(rt, "boolean"),
    });
    _ = try call_module_value(
        rt,
        state,
        "validateUnion",
        &.{ option_type, type_name, union_values },
    );
    if (try has_own(rt, state, option_config, node_shared.text_value(rt, "short"))) {
        const short_option = try get_named(rt, option_config, "short");
        const short_name = try join_text(rt, &.{ prefix, node_shared.text_value(rt, ".short") });
        _ = try call_module_value(
            rt,
            state,
            "validateString",
            &.{ short_option, short_name },
        );
        const short_length = try get_named(rt, short_option, "length");
        if (!strict_equal(rt, short_length, number_value(1))) {
            const reason = node_shared.text_value(rt, "must be a single character");
            return throw_from_state(
                rt,
                state,
                "ERR_INVALID_ARG_VALUE",
                &.{ short_name, short_option, reason },
            );
        }
    }
    const multiple_option = try object_get_own_named(rt, state, option_config, "multiple");
    if (try has_own(rt, state, option_config, node_shared.text_value(rt, "multiple"))) {
        const multiple_name = try join_text(rt, &.{
            prefix,
            node_shared.text_value(rt, ".multiple"),
        });
        _ = try call_module_value(
            rt,
            state,
            "validateBoolean",
            &.{ multiple_option, multiple_name },
        );
    }
    const default_value = try object_get_own_named(rt, state, option_config, "default");
    if (default_value != undefined_value) {
        var validator_name: ?[]const u8 = null;
        if (strict_equal(rt, option_type, node_shared.text_value(rt, "string"))) {
            if (is_truthy(multiple_option)) {
                validator_name = "validateStringArray";
            } else {
                validator_name = "validateString";
            }
        } else {
            if (strict_equal(rt, option_type, node_shared.text_value(rt, "boolean"))) {
                if (is_truthy(multiple_option)) {
                    validator_name = "validateBooleanArray";
                } else {
                    validator_name = "validateBoolean";
                }
            }
        }
        const default_name = try join_text(rt, &.{
            prefix,
            node_shared.text_value(rt, ".default"),
        });
        if (validator_name) |name| {
            _ = try call_module_value(rt, state, name, &.{ default_value, default_name });
        } else {
            return errors.throw_type_error(rt, "validator is not a function");
        }
    }
}

//
// The callback ArrayPrototypeForEach runs over the options entries to validate each
// configuration, holding the shared state in its first slot, as the arrow function in
// the JavaScript module closed over the module's imports: it destructures the entry
// into the long option name and its configuration and validates the configuration.
//
pub fn validate_option_callback_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = define.slots_of(call.callee)[0];
    assert(value_module.is_object(state));
    const long_option = try destructure_index(rt, argument(call, 0), 0);
    const option_config = try destructure_index(rt, argument(call, 0), 1);
    try validate_option_config(rt, state, long_option, option_config);
    return undefined_value;
}

//
// Processes one token into the result, as the tokens callback in parseArgs did: an
// option token is checked in strict mode and stored, a positional token is collected
// when positionals are allowed and throws ERR_PARSE_ARGS_UNEXPECTED_POSITIONAL when they
// are not, and an option-terminator token does neither. The holder holds the shared
// state, the bundled parse configuration, the options, the result, and the strict and
// allowPositionals values the arrow function closed over.
//
pub fn process_token(rt: *Runtime, holder: Value, token: Value) Thrown!void {
    assert(value_module.is_object(holder));
    assert(value_module.is_object(token));
    const state = try node_shared.state_get(rt, holder, "moduleState");
    assert(value_module.is_object(state));
    const kind = try get_named(rt, token, "kind");
    if (strict_equal(rt, kind, node_shared.text_value(rt, "option"))) {
        const strict = try node_shared.state_get(rt, holder, "strict");
        if (is_truthy(strict)) {
            const parse_config = try node_shared.state_get(rt, holder, "parseConfig");
            try check_option_usage(rt, state, parse_config, token);
            try check_option_like_value(rt, state, token);
        }
        const options = try node_shared.state_get(rt, holder, "options");
        const result = try node_shared.state_get(rt, holder, "result");
        const values = try get_named(rt, result, "values");
        const parse_config = try node_shared.state_get(rt, holder, "parseConfig");
        const allow_negative = try get_named(rt, parse_config, "allowNegative");
        try store_option(rt, state, token, options, values, allow_negative);
    } else {
        if (strict_equal(rt, kind, node_shared.text_value(rt, "positional"))) {
            const allow_positionals = try node_shared.state_get(rt, holder, "allowPositionals");
            if (!is_truthy(allow_positionals)) {
                const value = try get_named(rt, token, "value");
                return throw_from_state(
                    rt,
                    state,
                    "ERR_PARSE_ARGS_UNEXPECTED_POSITIONAL",
                    &.{value},
                );
            }
            const result = try node_shared.state_get(rt, holder, "result");
            const positionals = try get_named(rt, result, "positionals");
            const value = try get_named(rt, token, "value");
            try push_value(rt, state, positionals, value);
        }
    }
}

//
// The callback ArrayPrototypeForEach runs over the tokens, holding the holder
// process_token reads in its first slot, as the arrow function in the JavaScript module
// closed over the parse configuration, the options, the result and the strict and
// allowPositionals values.
//
pub fn process_token_callback_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = define.slots_of(call.callee)[0];
    assert(value_module.is_object(holder));
    try process_token(rt, holder, argument(call, 0));
    return undefined_value;
}

//
// Fills in one option's default value when it takes one, as the defaults callback in
// parseArgs did: the imported useDefaultValueOption decides from the configuration and
// the values collected so far, and the default is stored when it returns true. The
// holder holds the shared state and the result.
//
pub fn apply_default_option(
    rt: *Runtime,
    holder: Value,
    long_option: Value,
    option_config: Value,
) Thrown!void {
    assert(value_module.is_object(holder));
    assert(long_option != value_module.exception_value);
    const state = try node_shared.state_get(rt, holder, "moduleState");
    assert(value_module.is_object(state));
    const result = try node_shared.state_get(rt, holder, "result");
    const values = try get_named(rt, result, "values");
    const must_set = try call_module_value(
        rt,
        state,
        "useDefaultValueOption",
        &.{ long_option, option_config, values },
    );
    if (is_truthy(must_set)) {
        const default_value = try object_get_own_named(rt, state, option_config, "default");
        const held_values = try get_named(rt, result, "values");
        try store_default_option(rt, long_option, default_value, held_values);
    }
}

//
// The callback ArrayPrototypeForEach runs over the options entries to fill in default
// values, holding the holder apply_default_option reads in its first slot, as the arrow
// function in the JavaScript module closed over the result: it destructures the entry
// into the long option name and its configuration.
//
pub fn apply_default_callback_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = define.slots_of(call.callee)[0];
    assert(value_module.is_object(holder));
    const long_option = try destructure_index(rt, argument(call, 0), 0);
    const option_config = try destructure_index(rt, argument(call, 0), 1);
    try apply_default_option(rt, holder, long_option, option_config);
    return undefined_value;
}

//
// Parses `config` as parseArgs did: an undefined config takes the frozen empty object,
// each setting is read as an own property of the config with its default when the read
// gives null or undefined, the configuration is validated through the validators from
// node:internal/errors in the JavaScript module's order, the arguments become tokens,
// the tokens become the values and positionals of a plain result object whose values
// object has a null prototype, with the tokens added after positionals when they were
// asked for, and default values fill in the options the arguments left unset, in the
// options entries' order. Inherited config and option properties are left out, because
// every read of them is an own-property read.
//
pub fn parse_args(rt: *Runtime, state: Value, given_config: Value) Thrown!Value {
    assert(value_module.is_object(state));
    assert(given_config != value_module.exception_value);
    var config = given_config;
    if (config == undefined_value) {
        config = try module_value(rt, state, "kEmptyObject");
    }
    const given_args = try object_get_own_named(rt, state, config, "args");
    var args = given_args;
    if (args == null_value) {
        args = try get_main_args(rt, state);
    }
    if (args == undefined_value) {
        args = try get_main_args(rt, state);
    }
    const given_strict = try object_get_own_named(rt, state, config, "strict");
    var strict = given_strict;
    if (strict == null_value) {
        strict = value_module.true_value;
    }
    if (strict == undefined_value) {
        strict = value_module.true_value;
    }
    const given_positionals = try object_get_own_named(rt, state, config, "allowPositionals");
    var allow_positionals = given_positionals;
    if (allow_positionals == null_value) {
        allow_positionals = bool_value(!is_truthy(strict));
    }
    if (allow_positionals == undefined_value) {
        allow_positionals = bool_value(!is_truthy(strict));
    }
    const given_tokens = try object_get_own_named(rt, state, config, "tokens");
    var return_tokens = given_tokens;
    if (return_tokens == null_value) {
        return_tokens = value_module.false_value;
    }
    if (return_tokens == undefined_value) {
        return_tokens = value_module.false_value;
    }
    const given_negative = try object_get_own_named(rt, state, config, "allowNegative");
    var allow_negative = given_negative;
    if (allow_negative == null_value) {
        allow_negative = value_module.false_value;
    }
    if (allow_negative == undefined_value) {
        allow_negative = value_module.false_value;
    }
    const given_options = try object_get_own_named(rt, state, config, "options");
    var options = given_options;
    if (options == null_value) {
        options = object.create_object(rt, null_value);
    }
    if (options == undefined_value) {
        options = object.create_object(rt, null_value);
    }
    const parse_config = object.create_plain_object(rt);
    define_field(rt, parse_config, "args", args);
    define_field(rt, parse_config, "strict", strict);
    define_field(rt, parse_config, "options", options);
    define_field(rt, parse_config, "allowPositionals", allow_positionals);
    define_field(rt, parse_config, "allowNegative", allow_negative);
    _ = try call_module_value(
        rt,
        state,
        "validateArray",
        &.{ args, node_shared.text_value(rt, "args") },
    );
    _ = try call_module_value(
        rt,
        state,
        "validateBoolean",
        &.{ strict, node_shared.text_value(rt, "strict") },
    );
    _ = try call_module_value(
        rt,
        state,
        "validateBoolean",
        &.{ allow_positionals, node_shared.text_value(rt, "allowPositionals") },
    );
    _ = try call_module_value(
        rt,
        state,
        "validateBoolean",
        &.{ return_tokens, node_shared.text_value(rt, "tokens") },
    );
    _ = try call_module_value(
        rt,
        state,
        "validateBoolean",
        &.{ allow_negative, node_shared.text_value(rt, "allowNegative") },
    );
    _ = try call_module_value(
        rt,
        state,
        "validateObject",
        &.{ options, node_shared.text_value(rt, "options") },
    );
    const entries = try call_module_value(rt, state, "ObjectEntries", &.{options});
    assert(value_module.is_object(entries));
    const validate_callback = make_callback(rt, validate_option_callback_body, state);
    _ = try call_module_value(
        rt,
        state,
        "ArrayPrototypeForEach",
        &.{ entries, validate_callback },
    );
    const tokens = try args_to_tokens(rt, state, args, options);
    assert(value_module.is_object(tokens));
    const result = object.create_plain_object(rt);
    const values = object.create_object(rt, null_value);
    define_field(rt, result, "values", values);
    define_field(rt, result, "positionals", node_shared.make_array(rt));
    if (is_truthy(return_tokens)) {
        try set_named(rt, result, "tokens", tokens);
    }
    const token_holder = node_shared.make_state(rt);
    node_shared.state_set(rt, token_holder, "moduleState", state);
    node_shared.state_set(rt, token_holder, "parseConfig", parse_config);
    node_shared.state_set(rt, token_holder, "options", options);
    node_shared.state_set(rt, token_holder, "result", result);
    node_shared.state_set(rt, token_holder, "strict", strict);
    node_shared.state_set(rt, token_holder, "allowPositionals", allow_positionals);
    const token_callback = make_callback(rt, process_token_callback_body, token_holder);
    _ = try call_module_value(
        rt,
        state,
        "ArrayPrototypeForEach",
        &.{ tokens, token_callback },
    );
    const default_entries = try call_module_value(rt, state, "ObjectEntries", &.{options});
    assert(value_module.is_object(default_entries));
    const default_holder = node_shared.make_state(rt);
    node_shared.state_set(rt, default_holder, "moduleState", state);
    node_shared.state_set(rt, default_holder, "result", result);
    const default_callback = make_callback(rt, apply_default_callback_body, default_holder);
    _ = try call_module_value(
        rt,
        state,
        "ArrayPrototypeForEach",
        &.{ default_entries, default_callback },
    );
    assert(value_module.is_object(result));
    return result;
}

//
// parseArgs(config): parses the arguments the config gives, or no arguments when it
// gives none, into values and positionals, with tokens when the config requests them.
// The config parameter defaults to the frozen empty object, so the function has length
// zero, and it is not constructible, as the arrow function was.
//
pub fn parse_args_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    assert(value_module.is_object(state));
    const result = try parse_args(rt, state, argument(call, 0));
    assert(value_module.is_object(result));
    return result;
}

test {
    _ = @import("node-parse-args.test.zig");
}
