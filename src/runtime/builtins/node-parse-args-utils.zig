//
// Implements node:internal/util/parse_args/utils in Zig: the helpers of node's
// util.parseArgs, following lib/internal/util/parse_args/utils.js from v26.15.0 as jsn's
// JavaScript copy of it stood. The primordials the JavaScript module destructured and the
// validateObject function it imported from node:internal/errors are captured in a shared
// state object when the module evaluates and called from there, and property reads go
// through the same lookups the JavaScript made, so getters, proxies and replaced
// prototype methods behave as they did, and replacing String.prototype.charAt and its
// kin after this module evaluates changes none of these helpers, as the primordials kept
// the JavaScript module's helpers unchanged. node-modules.zig evaluates the module by
// calling evaluate_parse_args_utils here. docs/node-modules.md explains how built-in
// modules work.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const node_modules = @import("node-modules.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const operators = @import("../operators.zig");
const runtime_state = @import("../runtime-state.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const null_value = value_module.null_value;
const undefined_value = value_module.undefined_value;

//
// The export names of node:internal/util/parse_args/utils, in the order the JavaScript
// module exported them, which is the order evaluate_parse_args_utils fills their cells
// in.
//
pub const export_names = [_][]const u8{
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
// The primordial names the JavaScript module destructured from node:internal/primordials,
// in the order it destructured them, which is the order create_parse_args_utils reads
// them from the primordials object into the shared state.
//
pub const primordial_names = [_][]const u8{
    "ArrayPrototypeFind",
    "ObjectEntries",
    "ObjectPrototypeHasOwnProperty",
    "StringPrototypeCharAt",
    "StringPrototypeIncludes",
    "StringPrototypeStartsWith",
};

//
// Fills node:internal/util/parse_args/utils' exports from the shared state
// create_parse_args_utils makes, in the order the JavaScript module exported them. The
// dependencies are node:internal/primordials first, whose default export is the object
// the JavaScript destructured, and node:internal/errors second, for validateObject, the
// order the JavaScript module imported them.
//
pub fn evaluate_parse_args_utils(rt: *Runtime, index: u64) Thrown!void {
    const primordials = try node_modules.dependency_export(rt, index, 0, "default");
    const validate_object = try node_modules.dependency_export(rt, index, 1, "validateObject");
    assert(value_module.is_object(primordials));
    assert(object.is_callable(validate_object));
    const state = try create_parse_args_utils(rt, primordials, validate_object);
    assert(value_module.is_object(state));
    assert(export_names.len == 11);
    for (export_names) |name| {
        const made = try node_shared.state_get(rt, state, name);
        assert(object.is_callable(made));
        assert(object.is_constructor(made));
        try node_modules.set_export(rt, index, name, made);
    }
}

//
// Makes the eleven helper functions, sharing one state object holding the primordials the
// JavaScript module destructured and the validateObject function it imported, and
// returns the state. The destructuring reads run in the JavaScript module's order, and
// each function is a plain function holding the state in its first slot, as a function
// declaration made it, with the length its parameters give it.
//
pub fn create_parse_args_utils(
    rt: *Runtime,
    primordials: Value,
    validate_object: Value,
) Thrown!Value {
    assert(value_module.is_object(primordials));
    assert(object.is_callable(validate_object));
    const state = node_shared.make_state(rt);
    for (primordial_names) |name| {
        const held = try node_shared.property(rt, primordials, name);
        assert(object.is_callable(held));
        node_shared.state_set(rt, state, name, held);
    }
    node_shared.state_set(rt, state, "validateObject", validate_object);
    const object_get_own_fn = make_function(rt, state, object_get_own_body, "objectGetOwn", 2);
    node_shared.state_set(rt, state, "objectGetOwn", object_get_own_fn);
    const options_get_own_fn = make_function(rt, state, options_get_own_body, "optionsGetOwn", 3);
    node_shared.state_set(rt, state, "optionsGetOwn", options_get_own_fn);
    const is_option_value_fn = make_function(rt, state, is_option_value_body, "isOptionValue", 1);
    node_shared.state_set(rt, state, "isOptionValue", is_option_value_fn);
    const is_option_like_fn = make_function(
        rt,
        state,
        is_option_like_value_body,
        "isOptionLikeValue",
        1,
    );
    node_shared.state_set(rt, state, "isOptionLikeValue", is_option_like_fn);
    const is_lone_short_fn = make_function(
        rt,
        state,
        is_lone_short_option_body,
        "isLoneShortOption",
        1,
    );
    node_shared.state_set(rt, state, "isLoneShortOption", is_lone_short_fn);
    const is_lone_long_fn = make_function(
        rt,
        state,
        is_lone_long_option_body,
        "isLoneLongOption",
        1,
    );
    node_shared.state_set(rt, state, "isLoneLongOption", is_lone_long_fn);
    const is_long_and_value_fn = make_function(
        rt,
        state,
        is_long_option_and_value_body,
        "isLongOptionAndValue",
        1,
    );
    node_shared.state_set(rt, state, "isLongOptionAndValue", is_long_and_value_fn);
    const is_short_group_fn = make_function(
        rt,
        state,
        is_short_option_group_body,
        "isShortOptionGroup",
        2,
    );
    node_shared.state_set(rt, state, "isShortOptionGroup", is_short_group_fn);
    const is_short_and_value_fn = make_function(
        rt,
        state,
        is_short_option_and_value_body,
        "isShortOptionAndValue",
        2,
    );
    node_shared.state_set(rt, state, "isShortOptionAndValue", is_short_and_value_fn);
    const find_long_fn = make_function(
        rt,
        state,
        find_long_option_for_short_body,
        "findLongOptionForShort",
        2,
    );
    node_shared.state_set(rt, state, "findLongOptionForShort", find_long_fn);
    const use_default_fn = make_function(
        rt,
        state,
        use_default_value_option_body,
        "useDefaultValueOption",
        3,
    );
    node_shared.state_set(rt, state, "useDefaultValueOption", use_default_fn);
    assert(value_module.is_object(state));
    return state;
}

//
// Makes a plain function of the module, as a function declaration made one: constructible,
// with a writable prototype object, holding the shared state in its first slot.
//
pub fn make_function(
    rt: *Runtime,
    state: Value,
    comptime body: define.NativeBody,
    name: []const u8,
    length: u32,
) Value {
    assert(name.len > 0);
    assert(value_module.is_object(state));
    const made = node_shared.make_plain_function(rt, body, name, length, state);
    assert(object.is_callable(made));
    assert(object.is_constructor(made));
    return made;
}

//
// Returns the value the shared state holds under `name`: a primordial or validateObject.
//
pub fn module_value(rt: *Runtime, state: Value, name: []const u8) Thrown!Value {
    assert(value_module.is_object(state));
    assert(name.len > 0);
    return node_shared.state_get(rt, state, name);
}

//
// Calls the function the shared state holds under `name`, a primordial or validateObject,
// with undefined as `this` and `arguments`, as the JavaScript module called its
// destructured and imported values, and returns what it returns.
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
// Returns property `name` of `target`, as reading it in JavaScript does.
//
pub fn get_named(rt: *Runtime, target: Value, name: []const u8) Thrown!Value {
    assert(name.len > 0);
    assert(target != value_module.empty_value);
    return node_shared.property(rt, target, name);
}

//
// Returns the value destructuring property `index` of `target` gives, as the
// `({ 1: optionConfig })` parameter of the JavaScript module's find callback read it,
// throwing the TypeError destructuring null or undefined throws. ObjectEntries gives
// entry arrays, so the throw is for a primordials object whose ObjectEntries a program
// replaced before this module evaluated.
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
// Returns the boolean value of `held`, for returning a yes-or-no answer to JavaScript.
//
pub fn bool_value(held: bool) Value {
    if (held) {
        return value_module.true_value;
    }
    return value_module.false_value;
}

//
// Returns whether `target` holds `key` as an own property, through the
// ObjectPrototypeHasOwnProperty primordial the JavaScript module called ObjectHasOwn, so
// an own hasOwnProperty property of `target` and a replaced
// Object.prototype.hasOwnProperty change the answer no more than they changed the
// JavaScript module's. Null and undefined throw, as the primordial throws on them.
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
// gives it, converting `target` to a string as that method does, so a number or an
// object with a toString gives what it gave the JavaScript module, and a symbol
// throws as it threw there.
//
pub fn char_at(rt: *Runtime, state: Value, target: Value, index: u32) Thrown!Value {
    assert(value_module.is_object(state));
    assert(index <= 1);
    const held = try call_module_value(
        rt,
        state,
        "StringPrototypeCharAt",
        &.{ target, value_module.from_number(@floatFromInt(index)) },
    );
    assert(value_module.is_string(held));
    return held;
}

//
// Returns property `prop` of `obj` when `obj` holds it as an own property, and undefined
// when it does not, as objectGetOwn did. The read itself is an ordinary property read,
// so an own accessor property runs its getter.
//
pub fn object_get_own(rt: *Runtime, state: Value, obj: Value, prop: Value) Thrown!Value {
    assert(value_module.is_object(state));
    assert(prop != value_module.exception_value);
    if (try has_own(rt, state, obj, prop)) {
        return get_key(rt, obj, prop);
    }
    return undefined_value;
}

//
// Returns property `prop` of the option configuration `options` holds under
// `long_option`, when both are own properties, and undefined otherwise, as
// optionsGetOwn did.
//
pub fn options_get_own(
    rt: *Runtime,
    state: Value,
    options: Value,
    long_option: Value,
    prop: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(prop != value_module.exception_value);
    if (try has_own(rt, state, options, long_option)) {
        const option_config = try get_key(rt, options, long_option);
        return object_get_own(rt, state, option_config, prop);
    }
    return undefined_value;
}

//
// Returns whether `value` may be used as an option value, as isOptionValue did: every
// value but null and undefined may, a value starting with a dash included, because the
// Open Group Utility Conventions give the argument after an option as its argument even
// when it starts with a dash.
//
pub fn is_option_value(value: Value) bool {
    assert(value != value_module.empty_value);
    assert(value != value_module.exception_value);
    if (value == null_value) {
        return false;
    }
    if (value == undefined_value) {
        return false;
    }
    return true;
}

//
// Returns whether `value` looks like an option rather than an option's argument, as
// isOptionLikeValue did: a value whose length is over one and whose first character is
// a dash. Null and undefined do not, and the length read and the character read are the
// JavaScript module's, in its order, so a value with a length getter runs it and a
// number gives its answer through its string form.
//
pub fn is_option_like_value(rt: *Runtime, state: Value, value: Value) Thrown!bool {
    assert(value_module.is_object(state));
    assert(value != value_module.exception_value);
    if (value == null_value) {
        return false;
    }
    if (value == undefined_value) {
        return false;
    }
    const length = try get_named(rt, value, "length");
    const over_one = try operators.compare(
        rt,
        .greater,
        length,
        value_module.from_number(1),
    );
    if (!over_one) {
        return false;
    }
    const first = try char_at(rt, state, value, 0);
    return strict_equal(rt, first, node_shared.text_value(rt, "-"));
}

//
// Returns whether `arg` is just a short option, as isLoneShortOption did: its length is
// exactly two, its first character is a dash and its second is not. Reading the length
// of null or undefined throws, as it threw in the JavaScript module.
//
pub fn is_lone_short_option(rt: *Runtime, state: Value, arg: Value) Thrown!bool {
    assert(value_module.is_object(state));
    assert(arg != value_module.exception_value);
    const length = try get_named(rt, arg, "length");
    if (!strict_equal(rt, length, value_module.from_number(2))) {
        return false;
    }
    const first = try char_at(rt, state, arg, 0);
    if (!strict_equal(rt, first, node_shared.text_value(rt, "-"))) {
        return false;
    }
    const second = try char_at(rt, state, arg, 1);
    return !strict_equal(rt, second, node_shared.text_value(rt, "-"));
}

//
// Returns whether `arg` is a lone long option, as isLoneLongOption did: its length is
// over two, it starts with two dashes and it holds no equals sign from the fourth
// character on, so '--=x' is a lone long option named '=x' and '--foo=bar' is not one.
// The starts-with and includes reads are the primordials, in the JavaScript module's
// order.
//
pub fn is_lone_long_option(rt: *Runtime, state: Value, arg: Value) Thrown!bool {
    assert(value_module.is_object(state));
    assert(arg != value_module.exception_value);
    const length = try get_named(rt, arg, "length");
    const over_two = try operators.compare(
        rt,
        .greater,
        length,
        value_module.from_number(2),
    );
    if (!over_two) {
        return false;
    }
    const starts = try call_module_value(
        rt,
        state,
        "StringPrototypeStartsWith",
        &.{ arg, node_shared.text_value(rt, "--") },
    );
    if (!is_truthy(starts)) {
        return false;
    }
    const includes = try call_module_value(
        rt,
        state,
        "StringPrototypeIncludes",
        &.{ arg, node_shared.text_value(rt, "="), value_module.from_number(3) },
    );
    return !is_truthy(includes);
}

//
// Returns whether `arg` is a long option and its value in one argument, as
// isLongOptionAndValue did: its length is over two, it starts with two dashes and it
// holds an equals sign from the fourth character on, so '--foo=' is one and '--=x' is
// not.
//
pub fn is_long_option_and_value(rt: *Runtime, state: Value, arg: Value) Thrown!bool {
    assert(value_module.is_object(state));
    assert(arg != value_module.exception_value);
    const length = try get_named(rt, arg, "length");
    const over_two = try operators.compare(
        rt,
        .greater,
        length,
        value_module.from_number(2),
    );
    if (!over_two) {
        return false;
    }
    const starts = try call_module_value(
        rt,
        state,
        "StringPrototypeStartsWith",
        &.{ arg, node_shared.text_value(rt, "--") },
    );
    if (!is_truthy(starts)) {
        return false;
    }
    const includes = try call_module_value(
        rt,
        state,
        "StringPrototypeIncludes",
        &.{ arg, node_shared.text_value(rt, "="), value_module.from_number(3) },
    );
    return is_truthy(includes);
}

//
// Returns whether `arg` is a short option group, as isShortOptionGroup did: longer than
// two characters, starting with one dash and not two, and its first short option is not
// configured as a string option, because '-fb' with f a string option is f with the
// value 'b' and '-bf' is a group. An unconfigured first short option counts as a group,
// and the caller sorts out what follows. Finding the first short option's long name
// validates `options`, as findLongOptionForShort does, but only once the length and
// dash checks have passed.
//
pub fn is_short_option_group(
    rt: *Runtime,
    state: Value,
    arg: Value,
    options: Value,
) Thrown!bool {
    assert(value_module.is_object(state));
    assert(arg != value_module.exception_value);
    const length = try get_named(rt, arg, "length");
    const at_most_two = try operators.compare(
        rt,
        .less_equal,
        length,
        value_module.from_number(2),
    );
    if (at_most_two) {
        return false;
    }
    const first = try char_at(rt, state, arg, 0);
    if (!strict_equal(rt, first, node_shared.text_value(rt, "-"))) {
        return false;
    }
    const second = try char_at(rt, state, arg, 1);
    if (strict_equal(rt, second, node_shared.text_value(rt, "-"))) {
        return false;
    }
    const first_short = try char_at(rt, state, arg, 1);
    const long_option = try find_long_option_for_short(rt, state, first_short, options);
    const option_type = try options_get_own(
        rt,
        state,
        options,
        long_option,
        node_shared.text_value(rt, "type"),
    );
    return !strict_equal(rt, option_type, node_shared.text_value(rt, "string"));
}

//
// Returns whether `arg` is a short string option followed by its value in one argument,
// as isShortOptionAndValue did: `options` is validated first, before `arg` is read at
// all, and then the length and dash checks run and the first short option must be
// configured as a string option.
//
pub fn is_short_option_and_value(
    rt: *Runtime,
    state: Value,
    arg: Value,
    options: Value,
) Thrown!bool {
    assert(value_module.is_object(state));
    assert(arg != value_module.exception_value);
    _ = try call_module_value(
        rt,
        state,
        "validateObject",
        &.{ options, node_shared.text_value(rt, "options") },
    );
    const length = try get_named(rt, arg, "length");
    const at_most_two = try operators.compare(
        rt,
        .less_equal,
        length,
        value_module.from_number(2),
    );
    if (at_most_two) {
        return false;
    }
    const first = try char_at(rt, state, arg, 0);
    if (!strict_equal(rt, first, node_shared.text_value(rt, "-"))) {
        return false;
    }
    const second = try char_at(rt, state, arg, 1);
    if (strict_equal(rt, second, node_shared.text_value(rt, "-"))) {
        return false;
    }
    const first_short = try char_at(rt, state, arg, 1);
    const long_option = try find_long_option_for_short(rt, state, first_short, options);
    const option_type = try options_get_own(
        rt,
        state,
        options,
        long_option,
        node_shared.text_value(rt, "type"),
    );
    return strict_equal(rt, option_type, node_shared.text_value(rt, "string"));
}

//
// Returns the long option name configured with the short option `short_option`, as
// findLongOptionForShort did: `options` is validated, its entries are taken through the
// ObjectEntries primordial, and the first entry whose configuration holds `short_option`
// as an own `short` property gives its name. When no entry matches, or the matching
// entry's name is null or undefined, the short option itself is the answer, so an
// unconfigured short option is stored under its own character.
//
pub fn find_long_option_for_short(
    rt: *Runtime,
    state: Value,
    short_option: Value,
    options: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(short_option != value_module.exception_value);
    _ = try call_module_value(
        rt,
        state,
        "validateObject",
        &.{ options, node_shared.text_value(rt, "options") },
    );
    const entries = try call_module_value(rt, state, "ObjectEntries", &.{options});
    assert(value_module.is_object(entries));
    const callback = define.create_function(
        rt,
        find_long_option_callback_body,
        node_shared.text_value(rt, ""),
        1,
    );
    define.slots_of(callback)[0] = state;
    define.slots_of(callback)[1] = short_option;
    assert(object.is_callable(callback));
    assert(!object.is_constructor(callback));
    const entry = try call_module_value(
        rt,
        state,
        "ArrayPrototypeFind",
        &.{ entries, callback },
    );
    if (entry == null_value) {
        return short_option;
    }
    if (entry == undefined_value) {
        return short_option;
    }
    const long_option = try get_key(rt, entry, value_module.from_number(0));
    if (long_option == null_value) {
        return short_option;
    }
    if (long_option == undefined_value) {
        return short_option;
    }
    return long_option;
}

//
// The callback ArrayPrototypeFind runs for findLongOptionForShort, holding the shared
// state and the short option in its first two slots, as the arrow function in the
// JavaScript module closed over them: it destructures the entry's configuration and
// returns whether the configuration's own `short` property is the short option. It is
// not constructible and has length one, as the arrow function was.
//
pub fn find_long_option_callback_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = define.slots_of(call.callee)[0];
    const short_option = define.slots_of(call.callee)[1];
    assert(value_module.is_object(state));
    assert(short_option != value_module.exception_value);
    const option_config = try destructure_index(rt, argument(call, 0), 1);
    const held = try object_get_own(
        rt,
        state,
        option_config,
        node_shared.text_value(rt, "short"),
    );
    return bool_value(strict_equal(rt, held, short_option));
}

//
// Returns whether the option `long_option` takes its default value, as
// useDefaultValueOption did: its configuration holds an own `default` property whose
// value is not undefined, and `values` holds undefined under the long name, which is
// read only when there is a default to use.
//
pub fn use_default_value_option(
    rt: *Runtime,
    state: Value,
    long_option: Value,
    option_config: Value,
    values: Value,
) Thrown!bool {
    assert(value_module.is_object(state));
    assert(long_option != value_module.exception_value);
    const default_value = try object_get_own(
        rt,
        state,
        option_config,
        node_shared.text_value(rt, "default"),
    );
    if (default_value == undefined_value) {
        return false;
    }
    const current = try get_key(rt, values, long_option);
    return current == undefined_value;
}

//
// objectGetOwn(obj, prop): the own property `prop` of `obj`, or undefined when `obj`
// does not hold it as an own property.
//
pub fn object_get_own_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const held = try object_get_own(rt, state, argument(call, 0), argument(call, 1));
    return node_shared.finish_construct(made, held);
}

//
// optionsGetOwn(options, longOption, prop): property `prop` of the option configuration
// `options` holds under `longOption`, or undefined when either is not an own property.
//
pub fn options_get_own_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const held = try options_get_own(
        rt,
        state,
        argument(call, 0),
        argument(call, 1),
        argument(call, 2),
    );
    return node_shared.finish_construct(made, held);
}

//
// isOptionValue(value): whether `value` may be used as an option value, which every
// value but null and undefined may.
//
pub fn is_option_value_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    _ = node_shared.state_of(call);
    const held = is_option_value(argument(call, 0));
    return node_shared.finish_construct(made, bool_value(held));
}

//
// isOptionLikeValue(value): whether `value` looks like an option rather than an
// option's argument.
//
pub fn is_option_like_value_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const held = try is_option_like_value(rt, state, argument(call, 0));
    return node_shared.finish_construct(made, bool_value(held));
}

//
// isLoneShortOption(arg): whether `arg` is just a short option, such as '-f'.
//
pub fn is_lone_short_option_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const held = try is_lone_short_option(rt, state, argument(call, 0));
    return node_shared.finish_construct(made, bool_value(held));
}

//
// isLoneLongOption(arg): whether `arg` is a lone long option, such as '--foo'.
//
pub fn is_lone_long_option_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const held = try is_lone_long_option(rt, state, argument(call, 0));
    return node_shared.finish_construct(made, bool_value(held));
}

//
// isLongOptionAndValue(arg): whether `arg` is a long option and its value in one
// argument, such as '--foo=bar'.
//
pub fn is_long_option_and_value_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const held = try is_long_option_and_value(rt, state, argument(call, 0));
    return node_shared.finish_construct(made, bool_value(held));
}

//
// isShortOptionGroup(arg, options): whether `arg` is a short option group, such as
// '-ab' when a is not a string option.
//
pub fn is_short_option_group_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const held = try is_short_option_group(rt, state, argument(call, 0), argument(call, 1));
    return node_shared.finish_construct(made, bool_value(held));
}

//
// isShortOptionAndValue(arg, options): whether `arg` is a short string option followed
// by its value in one argument, such as '-fFILE' when f is a string option.
//
pub fn is_short_option_and_value_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const held = try is_short_option_and_value(rt, state, argument(call, 0), argument(call, 1));
    return node_shared.finish_construct(made, bool_value(held));
}

//
// findLongOptionForShort(shortOption, options): the long option name configured with
// `shortOption`, or `shortOption` itself when none is.
//
pub fn find_long_option_for_short_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const held = try find_long_option_for_short(rt, state, argument(call, 0), argument(call, 1));
    return node_shared.finish_construct(made, held);
}

//
// useDefaultValueOption(longOption, optionConfig, values): whether the option
// `longOption` takes the default value its configuration holds.
//
pub fn use_default_value_option_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const held = try use_default_value_option(
        rt,
        state,
        argument(call, 0),
        argument(call, 1),
        argument(call, 2),
    );
    return node_shared.finish_construct(made, bool_value(held));
}

test {
    _ = @import("node-parse-args-utils.test.zig");
}
