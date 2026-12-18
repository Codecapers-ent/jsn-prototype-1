//
// Implements node:util in Zig: node's utilities, following lib/util.js and
// lib/internal/util.js from v26.15.0 as the JavaScript module in src/node/util.js wrote
// them. util.inspect and util.format call the runtime's inspect in src/runtime/inspect.zig
// and the console formatter directly, with the options object the JavaScript module built,
// so a custom inspect method sees the depth, the options and util.inspect itself as it did.
// The module was not protected by primordials, so the globals and methods it named, such as
// Object.defineProperty, Reflect.apply, Promise and process, are read where the
// JavaScript read them, and a program that replaces one changes this module as it changed
// the JavaScript. Each function holds the shared state, with the dependency values, the
// symbols and the module-level values, in its first slot, where JavaScript code cannot
// reach it. Node's deprecated isArray, the other is* functions, _extend, toUSVString
// (DEP0044 to DEP0060, DEP0175) and util.types.isNativeError (DEP0197) are left out, as
// they were. util.debuglog reads NODE_DEBUG from the initial environment, and
// util.styleText gives text without colors unless its validateStream option is false, as
// the JavaScript module gave. util.getCallSites validates its arguments as node
// validates them and gives an empty array, since jsn keeps no source positions for
// its frames, and util.setTraceSigInt records the flag in the runtime and writes no
// trace, since there is no call stack to print. node-modules.zig evaluates the module by calling
// evaluate_util here. docs/node-modules.md explains how native modules work.
//

const std = @import("std");
const array_module = @import("../array.zig");
const console = @import("console.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const inspect_module = @import("../inspect.zig");
const iteration = @import("../iteration.zig");
const node_modules = @import("node-modules.zig");
const node_os = @import("node-os.zig");
const node_uv_errors = @import("node-uv-errors.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const operators = @import("../operators.zig");
const platform_module = @import("../platform.zig");
const promise = @import("../promise.zig");
const property_table = @import("../property-table.zig");
const regexp_builtins = @import("regexp.zig");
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
const undefined_value = value_module.undefined_value;

//
// A method read from a global object, with the global object it is called on, as a member
// call on a global such as Object.defineProperty reads the method before its arguments
// are worked out and then calls it with the global as `this`.
//
pub const GlobalMethod = struct {
    //
    // The global object the method was read from.
    //
    owner: Value,

    //
    // The method value read from the global object.
    //
    method: Value,
};

//
// The sequences one styleText format entry gives: the sequence that opens the style, the
// sequence that closes it, and whether a closing sequence already in the text is kept
// before the opening sequence is put back.
//
pub const StyleCodes = struct {
    //
    // The escape sequence that opens the style.
    //
    open_sequence: Value,

    //
    // The escape sequence that closes the style.
    //
    close_sequence: Value,

    //
    // Whether a closing sequence in the text stays, for the dim and bold styles.
    //
    keep_close: bool,
};

//
// One entry of util.inspect.colors: the color name and the two codes its array holds, the
// code that opens the color and the code that closes it.
//
pub const ColorEntry = struct {
    //
    // The color name, a key of util.inspect.colors.
    //
    name: []const u8,

    //
    // The code that opens the color.
    //
    open_code: f64,

    //
    // The code that closes the color.
    //
    close_code: f64,
};

//
// The entries of util.inspect.colors in node's order, each array holding the opening and
// closing codes. The default foreground code is 39 and the default background code is 49,
// which close the foreground and background colors.
//
pub const color_entries = [_]ColorEntry{
    .{
        .name = "reset",
        .open_code = 0,
        .close_code = 0,
    },
    .{
        .name = "bold",
        .open_code = 1,
        .close_code = 22,
    },
    .{
        .name = "dim",
        .open_code = 2,
        .close_code = 22,
    },
    .{
        .name = "italic",
        .open_code = 3,
        .close_code = 23,
    },
    .{
        .name = "underline",
        .open_code = 4,
        .close_code = 24,
    },
    .{
        .name = "blink",
        .open_code = 5,
        .close_code = 25,
    },
    .{
        .name = "inverse",
        .open_code = 7,
        .close_code = 27,
    },
    .{
        .name = "hidden",
        .open_code = 8,
        .close_code = 28,
    },
    .{
        .name = "strikethrough",
        .open_code = 9,
        .close_code = 29,
    },
    .{
        .name = "doubleunderline",
        .open_code = 21,
        .close_code = 24,
    },
    .{
        .name = "black",
        .open_code = 30,
        .close_code = 39,
    },
    .{
        .name = "red",
        .open_code = 31,
        .close_code = 39,
    },
    .{
        .name = "green",
        .open_code = 32,
        .close_code = 39,
    },
    .{
        .name = "yellow",
        .open_code = 33,
        .close_code = 39,
    },
    .{
        .name = "blue",
        .open_code = 34,
        .close_code = 39,
    },
    .{
        .name = "magenta",
        .open_code = 35,
        .close_code = 39,
    },
    .{
        .name = "cyan",
        .open_code = 36,
        .close_code = 39,
    },
    .{
        .name = "white",
        .open_code = 37,
        .close_code = 39,
    },
    .{
        .name = "bgBlack",
        .open_code = 40,
        .close_code = 49,
    },
    .{
        .name = "bgRed",
        .open_code = 41,
        .close_code = 49,
    },
    .{
        .name = "bgGreen",
        .open_code = 42,
        .close_code = 49,
    },
    .{
        .name = "bgYellow",
        .open_code = 43,
        .close_code = 49,
    },
    .{
        .name = "bgBlue",
        .open_code = 44,
        .close_code = 49,
    },
    .{
        .name = "bgMagenta",
        .open_code = 45,
        .close_code = 49,
    },
    .{
        .name = "bgCyan",
        .open_code = 46,
        .close_code = 49,
    },
    .{
        .name = "bgWhite",
        .open_code = 47,
        .close_code = 49,
    },
    .{
        .name = "framed",
        .open_code = 51,
        .close_code = 54,
    },
    .{
        .name = "overlined",
        .open_code = 53,
        .close_code = 55,
    },
    .{
        .name = "gray",
        .open_code = 90,
        .close_code = 39,
    },
    .{
        .name = "redBright",
        .open_code = 91,
        .close_code = 39,
    },
    .{
        .name = "greenBright",
        .open_code = 92,
        .close_code = 39,
    },
    .{
        .name = "yellowBright",
        .open_code = 93,
        .close_code = 39,
    },
    .{
        .name = "blueBright",
        .open_code = 94,
        .close_code = 39,
    },
    .{
        .name = "magentaBright",
        .open_code = 95,
        .close_code = 39,
    },
    .{
        .name = "cyanBright",
        .open_code = 96,
        .close_code = 39,
    },
    .{
        .name = "whiteBright",
        .open_code = 97,
        .close_code = 39,
    },
    .{
        .name = "bgGray",
        .open_code = 100,
        .close_code = 49,
    },
    .{
        .name = "bgRedBright",
        .open_code = 101,
        .close_code = 49,
    },
    .{
        .name = "bgGreenBright",
        .open_code = 102,
        .close_code = 49,
    },
    .{
        .name = "bgYellowBright",
        .open_code = 103,
        .close_code = 49,
    },
    .{
        .name = "bgBlueBright",
        .open_code = 104,
        .close_code = 49,
    },
    .{
        .name = "bgMagentaBright",
        .open_code = 105,
        .close_code = 49,
    },
    .{
        .name = "bgCyanBright",
        .open_code = 106,
        .close_code = 49,
    },
    .{
        .name = "bgWhiteBright",
        .open_code = 107,
        .close_code = 49,
    },
};

//
// One alias of util.inspect.colors: the alias name defined as an accessor and the color
// name its getter and setter reach.
//
pub const ColorAlias = struct {
    //
    // The color name the alias reaches.
    //
    target: []const u8,

    //
    // The alias name defined on util.inspect.colors.
    //
    alias: []const u8,
};

//
// The aliases of util.inspect.colors in node's order, each an accessor that reaches the
// color it aliases, so changing one changes the other.
//
pub const color_aliases = [_]ColorAlias{
    .{
        .target = "gray",
        .alias = "grey",
    },
    .{
        .target = "gray",
        .alias = "blackBright",
    },
    .{
        .target = "bgGray",
        .alias = "bgGrey",
    },
    .{
        .target = "bgGray",
        .alias = "bgBlackBright",
    },
    .{
        .target = "dim",
        .alias = "faint",
    },
    .{
        .target = "strikethrough",
        .alias = "crossedout",
    },
    .{
        .target = "strikethrough",
        .alias = "strikeThrough",
    },
    .{
        .target = "strikethrough",
        .alias = "crossedOut",
    },
    .{
        .target = "hidden",
        .alias = "conceal",
    },
    .{
        .target = "inverse",
        .alias = "swapColors",
    },
    .{
        .target = "inverse",
        .alias = "swapcolors",
    },
    .{
        .target = "doubleunderline",
        .alias = "doubleUnderline",
    },
};

//
// Fills node:util's exports with the values create_util makes, in the order the module
// description lists them. The dependencies are node:internal/errors,
// node:internal/warnings, node:util/types, node:internal/util/comparisons,
// node:internal/util/debounce, node:internal/util/throttle, node:internal/mime,
// node:internal/util/parse_args/parse_args, node:internal/util/diff and node:timers, in
// that order. node:timers is imported for its evaluation alone, as the JavaScript module
// imported it, and AbortError is not read, as the JavaScript module imported it without
// using it.
//
pub fn evaluate_util(rt: *Runtime, index: u64) Thrown!void {
    const state = node_shared.make_state(rt);
    const error_names = [_][]const u8{
        "ERR_FALSY_VALUE_REJECTION", "ERR_INVALID_ARG_TYPE", "ERR_INVALID_ARG_VALUE",
        "ERR_OUT_OF_RANGE",          "kValidateObjectAllowArray", "validateAbortSignal",
        "validateBoolean",           "validateFunction",     "validateInteger",
        "validateNumber",            "validateObject",       "validateOneOf",
        "validateString",
    };
    for (error_names) |name| {
        const value = try node_modules.dependency_export(rt, index, 0, name);
        node_shared.state_set(rt, state, name, value);
    }
    const emit_warning = try node_modules.dependency_export(rt, index, 1, "emitWarning");
    node_shared.state_set(rt, state, "emitWarning", emit_warning);
    const types = try node_modules.dependency_export(rt, index, 2, "default");
    node_shared.state_set(rt, state, "types", types);
    const deep_equal = try node_modules.dependency_export(rt, index, 3, "isDeepStrictEqual");
    node_shared.state_set(rt, state, "deepStrictEqual", deep_equal);
    const partial_name = "isPartialStrictEqual";
    const partial = try node_modules.dependency_export(rt, index, 3, partial_name);
    node_shared.state_set(rt, state, partial_name, partial);
    const debounce = try node_modules.dependency_export(rt, index, 4, "default");
    node_shared.state_set(rt, state, "debounce", debounce);
    const throttle = try node_modules.dependency_export(rt, index, 5, "default");
    node_shared.state_set(rt, state, "throttle", throttle);
    const mime_type = try node_modules.dependency_export(rt, index, 6, "MIMEType");
    node_shared.state_set(rt, state, "MIMEType", mime_type);
    const mime_params = try node_modules.dependency_export(rt, index, 6, "MIMEParams");
    node_shared.state_set(rt, state, "MIMEParams", mime_params);
    const parse_args = try node_modules.dependency_export(rt, index, 7, "parseArgs");
    node_shared.state_set(rt, state, "parseArgs", parse_args);
    const diff = try node_modules.dependency_export(rt, index, 8, "diff");
    node_shared.state_set(rt, state, "diff", diff);
    const default_object = try create_util(rt, state);
    assert(value_module.is_object(default_object));
    assert(try module_value(rt, state, "default") == default_object);
    const export_names = [_][]const u8{
        "inspect",          "format",         "formatWithOptions",
        "stripVTControlCharacters",           "styleText",
        "inherits",         "callbackify",    "promisify",
        "deprecate",        "debuglog",       "debug",
        "convertProcessSignalToExitCode",     "getSystemErrorMap",
        "getSystemErrorName",                 "getSystemErrorMessage",
        "parseEnv",                           "isDeepStrictEqual",                  "isPartialDeepStrictEqual",
        "markPromiseAsHandled",               "aborted",
        "transferableAbortSignal",            "transferableAbortController",
        "types",            "debounce",       "throttle",
        "MIMEType",         "MIMEParams",     "parseArgs",
        "diff",             "TextEncoder",    "TextDecoder",
        "getCallSites",     "setTraceSigInt", "_errnoException",
        "_exceptionWithHostPort",             "default",
    };
    for (export_names) |name| {
        const value = try module_value(rt, state, name);
        assert(value != value_module.empty_value);
        try node_modules.set_export(rt, index, name, value);
    }
}

//
// Returns the value the shared state holds under `name`.
//
pub fn module_value(rt: *Runtime, state: Value, name: []const u8) Thrown!Value {
    assert(value_module.is_object(state));
    assert(name.len > 0);
    return node_shared.state_get(rt, state, name);
}

//
// Stores `value` in a state object under `name`, for the shared module state and for one
// made function's own state alike.
//
pub fn set_state_value(rt: *Runtime, state: Value, name: []const u8, value: Value) void {
    assert(value_module.is_object(state));
    assert(name.len > 0);
    node_shared.state_set(rt, state, name, value);
}

//
// Returns the value a made function's state holds under `name`.
//
pub fn held_value(rt: *Runtime, held: Value, name: []const u8) Thrown!Value {
    assert(value_module.is_object(held));
    assert(name.len > 0);
    return node_shared.state_get(rt, held, name);
}

//
// Calls the function the shared state holds under `name`, from a dependency, with
// `arguments` and undefined as `this`, as the JavaScript module called its imports, and
// returns what it returns.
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
// Makes a function that is not constructible and has no prototype, as an arrow function
// or an object literal method is, holding `held` in its first slot as the closure
// variables of the JavaScript module held its values.
//
pub fn make_closure_function(
    rt: *Runtime,
    comptime body: define.NativeBody,
    name: []const u8,
    length: u32,
    held: Value,
) Value {
    assert(value_module.is_object(held));
    assert(length <= 3);
    const made = define.create_function(rt, body, node_shared.text_value(rt, name), length);
    define.slots_of(made)[0] = held;
    assert(object.is_callable(made));
    assert(!object.is_constructor(made));
    return made;
}

//
// Makes a function with an async function's prototype, name and length and no prototype
// of its own, holding `state` in its first slot, for aborted, which the JavaScript module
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
    assert(name.len > 0);
    assert(value_module.is_object(state));
    const prototype = runtime_state.intrinsic(rt, .async_function_prototype);
    const options: function.NativeOptions = .{
        .prototype = prototype,
    };
    const code = define.native_code(body);
    const name_key = define.key_of(rt, name);
    const made = function.create_native_function(rt, code, name_key, length, options);
    define.slots_of(made)[0] = state;
    assert(object.is_callable(made));
    assert(!object.is_constructor(made));
    return made;
}

//
// Reads method `method_name` from the global `global_name`, as a member expression on a
// global reads it before the call's arguments are worked out, and returns both for
// call_global_method.
//
pub fn global_method(
    rt: *Runtime,
    global_name: []const u8,
    method_name: []const u8,
) Thrown!GlobalMethod {
    assert(global_name.len > 0);
    assert(method_name.len > 0);
    const owner = try node_shared.read_global(rt, global_name);
    const method = try conversions.get_value_property(rt, owner, define.key_of(rt, method_name));
    assert(method != value_module.empty_value);
    assert(owner != value_module.empty_value);
    return .{
        .owner = owner,
        .method = method,
    };
}

//
// Calls a method global_method read, with the global object as `this` and `arguments`,
// and returns what it returns.
//
pub fn call_global_method(
    rt: *Runtime,
    held: GlobalMethod,
    arguments: []const Value,
) Thrown!Value {
    assert(held.owner != value_module.empty_value);
    assert(held.method != value_module.empty_value);
    return function.call(rt, held.method, held.owner, arguments);
}

//
// Assigns `value` to property `key` of `target` as an assignment in strict code does,
// throwing a TypeError when the assignment fails, for a target of any type: a primitive
// target is wrapped for the assignment and stays the receiver, so a setter on its
// prototype runs with the primitive as `this` and a read-only property throws.
//
pub fn assign_value(rt: *Runtime, target: Value, key: Value, value: Value) Thrown!void {
    assert(object.is_property_key(key));
    assert(target != value_module.empty_value);
    assert(value != value_module.empty_value);
    if (value_module.is_nullish(target)) {
        return errors.throw_property_of_nullish(rt, target, key, "set");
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
// Assigns `value` to property `name` of `target`, as an assignment in the JavaScript
// module did.
//
pub fn assign_named(rt: *Runtime, target: Value, name: []const u8, value: Value) Thrown!void {
    assert(name.len > 0);
    assert(target != value_module.empty_value);
    try assign_value(rt, target, define.key_of(rt, name), value);
}

//
// Returns property `key` of `target`, as reading it in JavaScript does, wrapping a
// primitive target and throwing for null and undefined.
//
pub fn property_value(rt: *Runtime, target: Value, key: Value) Thrown!Value {
    assert(object.is_property_key(key));
    assert(target != value_module.empty_value);
    return conversions.get_value_property(rt, target, key);
}

//
// Returns whether `left` and `right` are strictly equal, as `===` in the JavaScript
// module compared them, so equal strings made apart compare equal and NaN compares
// unequal to itself.
//
pub fn strictly_equal(rt: *Runtime, left: Value, right: Value) bool {
    assert(left != value_module.empty_value);
    assert(right != value_module.empty_value);
    return operators.strictly_equal(rt, left, right);
}

//
// Copies the own enumerable properties of `source` onto `target` as a spread does, in
// own-keys order, reading each value and defining it as a writable, enumerable,
// configurable data property. A null or undefined source copies no property.
//
pub fn copy_data_properties(rt: *Runtime, target: Value, source: Value) Thrown!void {
    assert(value_module.is_object(target));
    assert(source != value_module.empty_value);
    if (value_module.is_nullish(source)) {
        return;
    }
    const from = try conversions.to_object(rt, source);
    assert(value_module.is_object(from));
    const keys = try object.own_property_keys(rt, from);
    for (object.keys_of(keys)) |key| {
        var descriptor: object.PropertyDescriptor = .{};
        if (!try object.get_own_property(rt, from, key, &descriptor)) {
            continue;
        }
        if (descriptor.fields & object.descriptor_field.enumerable == 0) {
            continue;
        }
        const value = try object.get_property(rt, from, key);
        try object.create_data_property_or_throw(rt, target, key, value);
    }
}

//
// Makes an error with the constructor the shared state holds under `name`, from
// node:internal/errors, and returns it without throwing it.
//
pub fn make_node_error(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    arguments: []const Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(name.len > 0);
    const constructor = try module_value(rt, state, name);
    const made = try function.construct(rt, constructor, arguments, constructor);
    assert(made != value_module.empty_value);
    return made;
}

//
// Throws an error made with the constructor the shared state holds under `name`, as the
// JavaScript threw `new ERR_INVALID_ARG_TYPE(...)` and its kin.
//
pub fn throw_node_error(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    arguments: []const Value,
) Thrown {
    assert(value_module.is_object(state));
    assert(name.len > 0);
    const made = try make_node_error(rt, state, name, arguments);
    assert(made != value_module.empty_value);
    return runtime_state.throw_value(rt, made);
}

//
// Throws ERR_INVALID_ARG_TYPE for argument `name`, which must be of type `expected` and
// received `actual`, as the JavaScript module threw it in inherits, markPromiseAsHandled,
// aborted and transferableAbortSignal.
//
pub fn throw_invalid_arg_type(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    expected: []const u8,
    actual: Value,
) Thrown {
    assert(name.len > 0);
    assert(expected.len > 0);
    const arguments = [_]Value{
        node_shared.text_value(rt, name),
        node_shared.text_value(rt, expected),
        actual,
    };
    return throw_node_error(rt, state, "ERR_INVALID_ARG_TYPE", &arguments);
}

//
// Makes every value node:util gives, in the order the JavaScript module made them, keeps
// each in the shared state under its export name or the name the module held it by, and
// returns the default export object. The dependency values are already in the state, as
// evaluate_util put them there. TextEncoder and TextDecoder are read from globalThis
// where the JavaScript module destructured them, near its end, so the globals the module
// holds are the ones in place when it evaluates.
//
pub fn create_util(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    try create_symbols(rt, state);
    try create_default_options(rt, state);
    try create_inspect(rt, state);
    try create_colors(rt, state);
    try create_styles(rt, state);
    const format = node_shared.make_plain_function(rt, format_body, "format", 0, state);
    set_state_value(rt, state, "format", format);
    const format_with_options = node_shared.make_plain_function(
        rt,
        format_with_options_body,
        "formatWithOptions",
        1,
        state,
    );
    set_state_value(rt, state, "formatWithOptions", format_with_options);
    try create_ansi_pattern(rt, state);
    const strip = node_shared.make_plain_function(
        rt,
        strip_vt_control_characters_body,
        "stripVTControlCharacters",
        1,
        state,
    );
    set_state_value(rt, state, "stripVTControlCharacters", strip);
    try create_hex_pattern(rt, state);
    const style_text = node_shared.make_plain_function(rt, style_text_body, "styleText", 3, state);
    set_state_value(rt, state, "styleText", style_text);
    const inherits = node_shared.make_plain_function(rt, inherits_body, "inherits", 2, state);
    set_state_value(rt, state, "inherits", inherits);
    const on_rejected = make_closure_function(
        rt,
        callbackify_on_rejected_body,
        "callbackifyOnRejected",
        2,
        state,
    );
    set_state_value(rt, state, "callbackifyOnRejected", on_rejected);
    const callbackify = node_shared.make_plain_function(
        rt,
        callbackify_body,
        "callbackify",
        1,
        state,
    );
    set_state_value(rt, state, "callbackify", callbackify);
    const signals = node_os.make_constant_group(rt, rt.platform.os, &node_os.signal_constants);
    _ = try object.set_integrity_level(rt, signals, true);
    set_state_value(rt, state, "signals", signals);
    const object_constructor = runtime_state.intrinsic(rt, .object_constructor);
    const keys_key = define.key_of(rt, "keys");
    const object_keys = try conversions.get_value_property(rt, object_constructor, keys_key);
    set_state_value(rt, state, "ObjectKeys", object_keys);
    const convert = node_shared.make_plain_function(
        rt,
        convert_process_signal_to_exit_code_body,
        "convertProcessSignalToExitCode",
        1,
        state,
    );
    set_state_value(rt, state, "convertProcessSignalToExitCode", convert);
    const parse_env = node_shared.make_plain_function(rt, parse_env_body, "parseEnv", 1, state);
    set_state_value(rt, state, "parseEnv", parse_env);
    const call_sites = node_shared.make_plain_function(
        rt,
        get_call_sites_body,
        "getCallSites",
        0,
        state,
    );
    set_state_value(rt, state, "getCallSites", call_sites);
    const trace_sig_int = node_shared.make_plain_function(
        rt,
        set_trace_sig_int_body,
        "setTraceSigInt",
        1,
        state,
    );
    set_state_value(rt, state, "setTraceSigInt", trace_sig_int);
    const errno_exception_fn = node_shared.make_plain_function(
        rt,
        errno_exception_body,
        "_errnoException",
        0,
        state,
    );
    set_state_value(rt, state, "_errnoException", errno_exception_fn);
    const host_port_fn = node_shared.make_plain_function(
        rt,
        exception_with_host_port_body,
        "_exceptionWithHostPort",
        0,
        state,
    );
    set_state_value(rt, state, "_exceptionWithHostPort", host_port_fn);
    const error_map = node_shared.make_plain_function(
        rt,
        get_system_error_map_body,
        "getSystemErrorMap",
        0,
        state,
    );
    set_state_value(rt, state, "getSystemErrorMap", error_map);
    const error_name = node_shared.make_plain_function(
        rt,
        get_system_error_name_body,
        "getSystemErrorName",
        1,
        state,
    );
    set_state_value(rt, state, "getSystemErrorName", error_name);
    const error_message = node_shared.make_plain_function(
        rt,
        get_system_error_message_body,
        "getSystemErrorMessage",
        1,
        state,
    );
    set_state_value(rt, state, "getSystemErrorMessage", error_message);
    try create_promisify(rt, state);
    try create_codes_warned(rt, state);
    const deprecate = node_shared.make_plain_function(rt, deprecate_body, "deprecate", 3, state);
    set_state_value(rt, state, "deprecate", deprecate);
    try initialize_debug_env_from_platform(rt, state);
    const string_prototype = runtime_state.intrinsic(rt, .string_prototype);
    const upper_key = define.key_of(rt, "toUpperCase");
    const to_upper_case = try conversions.get_value_property(rt, string_prototype, upper_key);
    set_state_value(rt, state, "stringToUpperCase", to_upper_case);
    const noop = make_closure_function(rt, debug_noop_body, "noop", 0, state);
    set_state_value(rt, state, "debugNoop", noop);
    const debuglog = node_shared.make_plain_function(rt, debuglog_body, "debuglog", 2, state);
    set_state_value(rt, state, "debuglog", debuglog);
    set_state_value(rt, state, "debug", debuglog);
    const deep = node_shared.make_plain_function(
        rt,
        is_deep_strict_equal_body,
        "isDeepStrictEqual",
        3,
        state,
    );
    set_state_value(rt, state, "isDeepStrictEqual", deep);
    const partial = node_shared.make_plain_function(
        rt,
        is_partial_deep_strict_equal_body,
        "isPartialDeepStrictEqual",
        2,
        state,
    );
    set_state_value(rt, state, "isPartialDeepStrictEqual", partial);
    const mark = node_shared.make_plain_function(
        rt,
        mark_promise_as_handled_body,
        "markPromiseAsHandled",
        1,
        state,
    );
    set_state_value(rt, state, "markPromiseAsHandled", mark);
    const aborted = make_async_function(rt, aborted_body, "aborted", 2, state);
    set_state_value(rt, state, "aborted", aborted);
    const transferable_signal = node_shared.make_plain_function(
        rt,
        transferable_abort_signal_body,
        "transferableAbortSignal",
        1,
        state,
    );
    set_state_value(rt, state, "transferableAbortSignal", transferable_signal);
    const transferable_controller = node_shared.make_plain_function(
        rt,
        transferable_abort_controller_body,
        "transferableAbortController",
        0,
        state,
    );
    set_state_value(rt, state, "transferableAbortController", transferable_controller);
    try read_text_coders(rt, state);
    const default_object = try make_default_object(rt, state);
    assert(value_module.is_object(default_object));
    set_state_value(rt, state, "default", default_object);
    return default_object;
}

//
// Makes the three symbols the JavaScript module made at its top level, in its order: the
// registered custom inspect and custom promisify symbols through the global Symbol.for,
// read for each, and the custom promisify arguments symbol through the global Symbol.
//
pub fn create_symbols(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    const inspect_key = node_shared.text_value(rt, "nodejs.util.inspect.custom");
    const inspect_for = try global_method(rt, "Symbol", "for");
    const inspect_symbol = try call_global_method(rt, inspect_for, &.{inspect_key});
    set_state_value(rt, state, "kCustomInspectSymbol", inspect_symbol);
    const promisify_key = node_shared.text_value(rt, "nodejs.util.promisify.custom");
    const promisify_for = try global_method(rt, "Symbol", "for");
    const promisify_symbol = try call_global_method(rt, promisify_for, &.{promisify_key});
    set_state_value(rt, state, "kCustomPromisifiedSymbol", promisify_symbol);
    const symbol_global = try node_shared.read_global(rt, "Symbol");
    const description = node_shared.text_value(rt, "customPromisifyArgs");
    const arguments_symbol = try function.call(rt, symbol_global, undefined_value, &.{description});
    assert(arguments_symbol != value_module.empty_value);
    set_state_value(rt, state, "kCustomPromisifyArgsSymbol", arguments_symbol);
}

//
// Makes util.inspect's default options object with node's keys in node's order and seals
// it through the global Object.seal, keeping what seal gives as the options, as the
// JavaScript module kept it. The object is sealed, so its values can change and its keys
// cannot.
//
pub fn create_default_options(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    const options = object.create_plain_object(rt);
    const data_attributes = attribute.default_data;
    node_shared.define_data(rt, options, "showHidden", value_module.false_value, data_attributes);
    const depth = value_module.from_number(2);
    node_shared.define_data(rt, options, "depth", depth, data_attributes);
    node_shared.define_data(rt, options, "colors", value_module.false_value, data_attributes);
    node_shared.define_data(rt, options, "customInspect", value_module.true_value, data_attributes);
    node_shared.define_data(rt, options, "showProxy", value_module.false_value, data_attributes);
    const max_array = value_module.from_number(100);
    node_shared.define_data(rt, options, "maxArrayLength", max_array, data_attributes);
    const max_string = value_module.from_number(10000);
    node_shared.define_data(rt, options, "maxStringLength", max_string, data_attributes);
    const break_length = value_module.from_number(80);
    node_shared.define_data(rt, options, "breakLength", break_length, data_attributes);
    const compact = value_module.from_number(3);
    node_shared.define_data(rt, options, "compact", compact, data_attributes);
    node_shared.define_data(rt, options, "sorted", value_module.false_value, data_attributes);
    node_shared.define_data(rt, options, "getters", value_module.false_value, data_attributes);
    const numeric = value_module.false_value;
    node_shared.define_data(rt, options, "numericSeparator", numeric, data_attributes);
    const seal = try global_method(rt, "Object", "seal");
    const sealed = try call_global_method(rt, seal, &.{options});
    assert(sealed != value_module.empty_value);
    set_state_value(rt, state, "inspectDefaultOptions", sealed);
}

//
// Makes util.inspect and the stylize function its options carry, assigns the custom
// inspect symbol as inspect.custom, keeps inspect as the runtime's inspect function for
// a custom inspect method's third argument, and defines inspect.defaultOptions as an
// accessor through the global Object.defineProperty, in the JavaScript module's order.
// The accessor is not enumerable and not configurable, as defineProperty makes it from
// the descriptor the module gave.
//
pub fn create_inspect(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    const stylize = node_shared.make_plain_function(
        rt,
        stylize_no_color_body,
        "stylizeNoColor",
        1,
        state,
    );
    set_state_value(rt, state, "stylizeNoColor", stylize);
    const inspect = node_shared.make_plain_function(rt, inspect_body, "inspect", 2, state);
    set_state_value(rt, state, "inspect", inspect);
    const custom_symbol = try module_value(rt, state, "kCustomInspectSymbol");
    try assign_named(rt, inspect, "custom", custom_symbol);
    rt.inspect_function = inspect;
    const define_property = try global_method(rt, "Object", "defineProperty");
    const descriptor = object.create_plain_object(rt);
    const getter = make_closure_function(rt, default_options_getter, "get", 0, state);
    const setter = make_closure_function(rt, default_options_setter, "set", 1, state);
    node_shared.define_data(rt, descriptor, "get", getter, attribute.default_data);
    node_shared.define_data(rt, descriptor, "set", setter, attribute.default_data);
    const name = node_shared.text_value(rt, "defaultOptions");
    _ = try call_global_method(rt, define_property, &.{ inspect, name, descriptor });
    assert(object.is_callable(inspect));
}

//
// The getter of inspect.defaultOptions: the sealed default options object itself, so a
// program changing a value on it changes the defaults later inspect calls take.
//
pub fn default_options_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = node_shared.state_of(call);
    const options = try module_value(rt, state, "inspectDefaultOptions");
    assert(options != value_module.empty_value);
    return options;
}

//
// The setter of inspect.defaultOptions: validates the given options as an object and
// assigns them onto the default options through the global Object.assign, giving what
// assign gives. The default options are sealed, so assigning a key they do not hold
// throws, and assigning a held key changes its value.
//
pub fn default_options_setter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = node_shared.state_of(call);
    const options = argument(call, 0);
    const name = node_shared.text_value(rt, "options");
    _ = try call_module_value(rt, state, "validateObject", &.{ options, name });
    const assign = try global_method(rt, "Object", "assign");
    const defaults = try module_value(rt, state, "inspectDefaultOptions");
    const assigned = try call_global_method(rt, assign, &.{ defaults, options });
    assert(assigned != value_module.empty_value);
    return assigned;
}

//
// stylizeNoColor(text): the stylize function util.inspect's options carry, giving the
// text unchanged, since jsn's inspect has no colors.
//
pub fn stylize_no_color_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    assert(value_module.is_object(call.callee));
    return node_shared.finish_construct(made, argument(call, 0));
}

//
// inspect(value, opts, depth, colors): the value as node's util.inspect gives it, through
// the runtime's inspect with the options object the JavaScript module built: stylize and
// a copy of the current default options, the legacy depth and colors arguments when they
// are given and not undefined, showHidden from a boolean opts, and each own enumerable
// key of an opts object that the defaults hold or that is stylize, with the opts object
// itself kept as userOptions when a key is none of those, for a custom inspect method to
// see. The other options keep their defaults in the runtime's inspect, which reads the
// depth and customInspect options from this object.
//
pub fn inspect_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    assert(object.is_callable(call.callee));
    const state = node_shared.state_of(call);
    const context = object.create_plain_object(rt);
    const stylize = try module_value(rt, state, "stylizeNoColor");
    node_shared.define_data(rt, context, "stylize", stylize, attribute.default_data);
    const defaults = try module_value(rt, state, "inspectDefaultOptions");
    try copy_data_properties(rt, context, defaults);
    if (call.arguments.len > 1) {
        try inspect_apply_options(rt, state, context, call);
    }
    const gpa = runtime_state.system_allocator(rt);
    var text: inspect_module.Text = .empty;
    defer text.deinit(gpa);
    try inspect_module.inspect_with_options(rt, &text, argument(call, 0), context);
    const inspected = string.string_from_wtf8(rt, text.items);
    assert(value_module.is_string(inspected));
    return node_shared.finish_construct(made, inspected);
}

//
// Applies inspect's options arguments to the options object being built, in the
// JavaScript module's order: the legacy depth and colors arguments first, then a boolean
// opts as showHidden, and otherwise the own enumerable keys of a truthy opts through the
// global Object.keys, each key in turn.
//
pub fn inspect_apply_options(
    rt: *Runtime,
    state: Value,
    context: Value,
    call: *const NativeCall,
) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(context));
    assert(call.arguments.len > 1);
    if (call.arguments.len > 2) {
        if (argument(call, 2) != undefined_value) {
            try assign_named(rt, context, "depth", argument(call, 2));
        }
        if (call.arguments.len > 3) {
            if (argument(call, 3) != undefined_value) {
                try assign_named(rt, context, "colors", argument(call, 3));
            }
        }
    }
    const options = argument(call, 1);
    if (value_module.is_boolean(options)) {
        try assign_named(rt, context, "showHidden", options);
        return;
    }
    if (!conversions.to_boolean(options)) {
        return;
    }
    const keys_method = try global_method(rt, "Object", "keys");
    const keys = try call_global_method(rt, keys_method, &.{options});
    const record = try iteration.get_iterator(rt, keys, false);
    while (true) {
        const key = try iteration.step(rt, record);
        if (key == value_module.empty_value) {
            break;
        }
        inspect_options_key(rt, state, context, options, key) catch |thrown| {
            iteration.close_on_throw(rt, record);
            return thrown;
        };
    }
}

//
// Applies one key of inspect's opts object to the options object being built: a key the
// default options hold, through the global Object.hasOwn read for this key, or the
// stylize key, takes the opts value for that key, and any other key keeps the opts
// object itself as userOptions when userOptions is still undefined.
//
pub fn inspect_options_key(
    rt: *Runtime,
    state: Value,
    context: Value,
    options: Value,
    key: Value,
) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(context));
    assert(key != value_module.empty_value);
    const has_own = try global_method(rt, "Object", "hasOwn");
    const defaults = try module_value(rt, state, "inspectDefaultOptions");
    const held = try call_global_method(rt, has_own, &.{ defaults, key });
    var known = conversions.to_boolean(held);
    if (!known) {
        known = strictly_equal(rt, key, node_shared.text_value(rt, "stylize"));
    }
    if (known) {
        const context_key = try conversions.to_property_key(rt, key);
        const options_key = try conversions.to_property_key(rt, key);
        const value = try property_value(rt, options, options_key);
        try assign_value(rt, context, context_key, value);
        return;
    }
    const user_options = try node_shared.property(rt, context, "userOptions");
    if (user_options == undefined_value) {
        try assign_named(rt, context, "userOptions", options);
    }
}

//
// Makes util.inspect.colors, a null-prototype object holding each color's code array in
// node's order, assigns it as inspect.colors, and defines each alias as an accessor on
// it, in the JavaScript module's order.
//
pub fn create_colors(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    const colors = object.create_object(rt, value_module.null_value);
    for (color_entries) |entry| {
        const codes = array_module.create_array_from(rt, &.{
            value_module.from_number(entry.open_code),
            value_module.from_number(entry.close_code),
        });
        node_shared.define_data(rt, colors, entry.name, codes, attribute.default_data);
    }
    const inspect = try module_value(rt, state, "inspect");
    try assign_named(rt, inspect, "colors", colors);
    for (color_aliases) |entry| {
        try define_color_alias(rt, state, entry.target, entry.alias);
    }
    assert(value_module.is_object(colors));
}

//
// Defines one alias of util.inspect.colors as an accessor through the global
// Object.defineProperty, configurable and not enumerable, whose getter and setter reach
// the color the alias names on whatever object they are called on. inspect.colors is
// read for the definition, as the JavaScript module read it for each alias.
//
pub fn define_color_alias(
    rt: *Runtime,
    state: Value,
    target: []const u8,
    alias: []const u8,
) Thrown!void {
    assert(value_module.is_object(state));
    assert(target.len > 0);
    assert(alias.len > 0);
    const define_property = try global_method(rt, "Object", "defineProperty");
    const inspect = try module_value(rt, state, "inspect");
    const colors = try node_shared.property(rt, inspect, "colors");
    const held = node_shared.make_state(rt);
    set_state_value(rt, held, "target", node_shared.text_value(rt, target));
    const getter = make_closure_function(rt, color_alias_getter, "get", 0, held);
    const setter = make_closure_function(rt, color_alias_setter, "set", 1, held);
    const descriptor = object.create_plain_object(rt);
    node_shared.define_data(rt, descriptor, "get", getter, attribute.default_data);
    node_shared.define_data(rt, descriptor, "set", setter, attribute.default_data);
    const configurable = value_module.true_value;
    node_shared.define_data(rt, descriptor, "configurable", configurable, attribute.default_data);
    const enumerable = value_module.false_value;
    node_shared.define_data(rt, descriptor, "enumerable", enumerable, attribute.default_data);
    const alias_name = node_shared.text_value(rt, alias);
    _ = try call_global_method(rt, define_property, &.{ colors, alias_name, descriptor });
}

//
// The getter of a util.inspect.colors alias: the color it aliases on the object it is
// called on.
//
pub fn color_alias_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const held = node_shared.state_of(call);
    const target = try held_value(rt, held, "target");
    assert(value_module.is_string(target));
    const key = try conversions.to_property_key(rt, target);
    return property_value(rt, call.this, key);
}

//
// The setter of a util.inspect.colors alias: assigns the given value to the color it
// aliases on the object it is called on, and gives undefined.
//
pub fn color_alias_setter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const held = node_shared.state_of(call);
    const target = try held_value(rt, held, "target");
    assert(value_module.is_string(target));
    const key = try conversions.to_property_key(rt, target);
    try assign_value(rt, call.this, key, argument(call, 0));
    return undefined_value;
}

//
// Makes util.inspect.styles through the global Object.assign onto a null-prototype
// object, assigns what assign gives as inspect.styles, and assigns the regexp style's
// colors array on the highlight function, in the JavaScript module's order. Node colors
// a regular expression's groups when it inspects with colors; jsn's inspect has no
// colors, so the regexp style gives its text unchanged.
//
pub fn create_styles(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    const highlight = node_shared.make_plain_function(
        rt,
        highlight_regexp_body,
        "highlightRegExp",
        1,
        state,
    );
    set_state_value(rt, state, "highlightRegExp", highlight);
    const target = object.create_object(rt, value_module.null_value);
    const source = object.create_plain_object(rt);
    const style_entries = [_][2][]const u8{
        .{ "special", "cyan" },
        .{ "number", "yellow" },
        .{ "bigint", "yellow" },
        .{ "boolean", "yellow" },
        .{ "undefined", "grey" },
        .{ "null", "bold" },
        .{ "string", "green" },
        .{ "symbol", "green" },
        .{ "date", "magenta" },
    };
    for (style_entries) |entry| {
        const style = node_shared.text_value(rt, entry[1]);
        node_shared.define_data(rt, source, entry[0], style, attribute.default_data);
    }
    node_shared.define_data(rt, source, "regexp", highlight, attribute.default_data);
    const module_style = node_shared.text_value(rt, "underline");
    node_shared.define_data(rt, source, "module", module_style, attribute.default_data);
    const assign = try global_method(rt, "Object", "assign");
    const styles = try call_global_method(rt, assign, &.{ target, source });
    const inspect = try module_value(rt, state, "inspect");
    try assign_named(rt, inspect, "styles", styles);
    const read_styles = try node_shared.property(rt, inspect, "styles");
    const regexp_style = try node_shared.property(rt, read_styles, "regexp");
    const color_names = [_][]const u8{ "green", "red", "yellow", "cyan", "magenta" };
    var colors: [color_names.len]Value = undefined;
    for (color_names, 0..) |name, position| {
        colors[position] = node_shared.text_value(rt, name);
    }
    const colors_array = array_module.create_array_from(rt, &colors);
    try assign_named(rt, regexp_style, "colors", colors_array);
    assert(value_module.is_object(highlight));
}

//
// highlightRegExp(regexpString): the regexp style of util.inspect.styles, giving the
// text unchanged, since jsn's inspect has no colors.
//
pub fn highlight_regexp_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    assert(value_module.is_object(call.callee));
    return node_shared.finish_construct(made, argument(call, 0));
}

//
// Gives the text util.format gives for `arguments`, through the console formatter
// console.log uses: a first string's directives take the next values, and the remaining
// values follow, a space before each.
//
pub fn format_arguments_value(rt: *Runtime, arguments: []const Value) Thrown!Value {
    assert(arguments.len <= 0xffff_ffff);
    const gpa = runtime_state.system_allocator(rt);
    var text: inspect_module.Text = .empty;
    defer text.deinit(gpa);
    try console.format_arguments(rt, &text, arguments);
    const formatted = string.string_from_wtf8(rt, text.items);
    assert(value_module.is_string(formatted));
    return formatted;
}

//
// format(...args): the text node's util.format gives for its arguments.
//
pub fn format_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    assert(value_module.is_object(call.callee));
    const formatted = try format_arguments_value(rt, call.arguments);
    return node_shared.finish_construct(made, formatted);
}

//
// formatWithOptions(inspectOptions, ...args): validates inspectOptions as an object, an
// array counting as one, and gives the text util.format gives for the remaining
// arguments. The options take no further part, as they took none in the JavaScript
// module, whose formatter kept node's defaults.
//
pub fn format_with_options_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    assert(object.is_callable(call.callee));
    const state = node_shared.state_of(call);
    const allow_array = try module_value(rt, state, "kValidateObjectAllowArray");
    const name = node_shared.text_value(rt, "inspectOptions");
    const arguments = [_]Value{ argument(call, 0), name, allow_array };
    _ = try call_module_value(rt, state, "validateObject", &arguments);
    var rest: []const Value = &.{};
    if (call.arguments.len > 1) {
        rest = call.arguments[1..];
    }
    const formatted = try format_arguments_value(rt, rest);
    assert(value_module.is_string(formatted));
    return node_shared.finish_construct(made, formatted);
}

//
// Makes the regular expression stripVTControlCharacters removes matches of, from node's
// lib/internal/util/inspect.js, through the global RegExp the JavaScript module
// constructed it with, and keeps it in the shared state.
//
pub fn create_ansi_pattern(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    const regexp_global = try node_shared.read_global(rt, "RegExp");
    const pattern = node_shared.text_value(
        rt,
        "(?:\\u001B\\][\\s\\S]*?(?:\\u0007|\\u001B\\u005C|\\u009C))" ++
            "|[\\u001B\\u009B][[\\]()#;?]*" ++
            "(?:\\d{1,4}(?:[;:]\\d{0,4})*)?" ++
            "[\\dA-PR-TZcf-nq-uy=><~]",
    );
    const flags = node_shared.text_value(rt, "g");
    const made = try function.construct(rt, regexp_global, &.{ pattern, flags }, regexp_global);
    assert(made != value_module.empty_value);
    set_state_value(rt, state, "ansi", made);
}

//
// stripVTControlCharacters(str): validates str as a string, gives it unchanged when it
// holds neither escape nor the control sequence introducer, through its indexOf, and
// otherwise gives it with every VT control sequence removed, through its replace with
// the module's pattern.
//
pub fn strip_vt_control_characters_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    assert(object.is_callable(call.callee));
    const state = node_shared.state_of(call);
    const text = argument(call, 0);
    const name = node_shared.text_value(rt, "str");
    _ = try call_module_value(rt, state, "validateString", &.{ text, name });
    const escape = node_shared.text_value(rt, "\u{001b}");
    const escape_at = try node_shared.call_method(rt, text, "indexOf", &.{escape});
    var unchanged = strictly_equal(rt, escape_at, value_module.from_number(-1));
    if (unchanged) {
        const introducer = string.string_from_utf16(rt, &.{0x009b});
        const introducer_at = try node_shared.call_method(rt, text, "indexOf", &.{introducer});
        unchanged = strictly_equal(rt, introducer_at, value_module.from_number(-1));
    }
    if (unchanged) {
        return node_shared.finish_construct(made, text);
    }
    const ansi = try module_value(rt, state, "ansi");
    const empty = node_shared.text_value(rt, "");
    const stripped = try node_shared.call_method(rt, text, "replace", &.{ ansi, empty });
    assert(stripped != value_module.empty_value);
    return node_shared.finish_construct(made, stripped);
}

//
// Makes the regular expression a hex color is checked against, as the literal in the
// JavaScript module made it, from the intrinsic RegExp prototype, and keeps it in the
// shared state.
//
pub fn create_hex_pattern(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    const prototype = runtime_state.intrinsic(rt, .regexp_prototype);
    const source = node_shared.text_value(rt, "^#(?:[0-9a-fA-F]{3}|[0-9a-fA-F]{6})$");
    const flags = node_shared.text_value(rt, "");
    const made = try regexp_builtins.create_regexp(rt, prototype, source, flags);
    assert(value_module.is_object(made));
    set_state_value(rt, state, "hexColorRegExp", made);
}

//
// styleText(format, text, options): validates text, the options and whether the stream
// is validated, in node's order, then works through the format entries, a name or an
// array of names through the global Array.isArray, checking each against
// util.inspect.colors and building the opening and closing escape sequences, with a
// closing sequence already in the text given its opening sequence back. With
// validateStream, which defaults to true, node colors the text only for a stream that
// shows colors, which jsn cannot tell yet, so the text is given as it is, as node gives
// it when the output is not a terminal; the format entries are still checked. With
// validateStream false the colored text is given.
//
pub fn style_text_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    assert(object.is_callable(call.callee));
    const state = node_shared.state_of(call);
    const format = argument(call, 0);
    const text = argument(call, 1);
    const options = argument(call, 2);
    var validate_stream = undefined_value;
    if (!value_module.is_nullish(options)) {
        validate_stream = try node_shared.property(rt, options, "validateStream");
    }
    if (value_module.is_nullish(validate_stream)) {
        validate_stream = value_module.true_value;
    }
    const text_name = node_shared.text_value(rt, "text");
    _ = try call_module_value(rt, state, "validateString", &.{ text, text_name });
    if (options != undefined_value) {
        const options_name = node_shared.text_value(rt, "options");
        _ = try call_module_value(rt, state, "validateObject", &.{ options, options_name });
    }
    const stream_name = node_shared.text_value(rt, "options.validateStream");
    _ = try call_module_value(rt, state, "validateBoolean", &.{ validate_stream, stream_name });
    const is_array = try global_method(rt, "Array", "isArray");
    const format_is_array = try call_global_method(rt, is_array, &.{format});
    var format_array = format;
    if (!conversions.to_boolean(format_is_array)) {
        format_array = array_module.create_array_from(rt, &.{format});
    }
    const inspect = try module_value(rt, state, "inspect");
    const colors = try node_shared.property(rt, inspect, "colors");
    const held = node_shared.make_state(rt);
    set_state_value(rt, held, "moduleState", state);
    set_state_value(rt, held, "colors", colors);
    set_state_value(rt, held, "skipColorize", validate_stream);
    set_state_value(rt, held, "openCodes", node_shared.text_value(rt, ""));
    set_state_value(rt, held, "closeCodes", node_shared.text_value(rt, ""));
    set_state_value(rt, held, "processedText", text);
    const record = try iteration.get_iterator(rt, format_array, false);
    while (true) {
        const key = try iteration.step(rt, record);
        if (key == value_module.empty_value) {
            break;
        }
        style_text_key(rt, held, key) catch |thrown| {
            iteration.close_on_throw(rt, record);
            return thrown;
        };
    }
    if (conversions.to_boolean(validate_stream)) {
        return node_shared.finish_construct(made, text);
    }
    const open_codes = try held_value(rt, held, "openCodes");
    const processed = try held_value(rt, held, "processedText");
    const close_codes = try held_value(rt, held, "closeCodes");
    const open_text = try conversions.to_string(rt, open_codes);
    const processed_text = try conversions.to_string(rt, processed);
    const close_text = try conversions.to_string(rt, close_codes);
    const first = try string.concat(rt, open_text, processed_text);
    const colored = try string.concat(rt, first, close_text);
    assert(value_module.is_string(colored));
    return node_shared.finish_construct(made, colored);
}

//
// Applies one format entry of styleText to the sequences and text being built: "none"
// takes no part, a hex color is checked against the module's pattern and, unless coloring
// is skipped, opens with its red, green and blue sequence, and any other entry takes its
// codes from util.inspect.colors, throwing through validateOneOf with the color names
// when the entry holds no codes there. The opening sequence goes after the ones already
// built, the closing sequence before them, and a closing sequence already in the text is
// given the opening sequence back.
//
pub fn style_text_key(rt: *Runtime, held: Value, key: Value) Thrown!void {
    assert(value_module.is_object(held));
    assert(key != value_module.empty_value);
    if (strictly_equal(rt, key, node_shared.text_value(rt, "none"))) {
        return;
    }
    const state = try held_value(rt, held, "moduleState");
    if (value_module.is_string(key)) {
        const first = try property_value(rt, key, object.index_key(0));
        if (strictly_equal(rt, first, node_shared.text_value(rt, "#"))) {
            try style_text_hex_key(rt, held, state, key);
            return;
        }
    }
    const colors = try held_value(rt, held, "colors");
    const key_property = try conversions.to_property_key(rt, key);
    const codes = try property_value(rt, colors, key_property);
    if (!conversions.to_boolean(codes)) {
        try style_text_unknown_key(rt, state, key);
    }
    const style = try codes_to_style(rt, codes);
    try style_text_apply(rt, held, style.open_sequence, style.close_sequence, style.keep_close);
}

//
// Throws for a styleText format entry that holds no codes in util.inspect.colors,
// through validateOneOf with the entry, "format" and the own property names of
// util.inspect.colors read again, as the JavaScript module read them for the error. When
// validateOneOf gives without throwing, the caller goes on with the codes it found, as
// the JavaScript module went on.
//
pub fn style_text_unknown_key(rt: *Runtime, state: Value, key: Value) Thrown!void {
    assert(value_module.is_object(state));
    assert(key != value_module.empty_value);
    const names_method = try global_method(rt, "Object", "getOwnPropertyNames");
    const inspect = try module_value(rt, state, "inspect");
    const colors = try node_shared.property(rt, inspect, "colors");
    const names = try call_global_method(rt, names_method, &.{colors});
    const format_name = node_shared.text_value(rt, "format");
    _ = try call_module_value(rt, state, "validateOneOf", &.{ key, format_name, names });
}

//
// Applies a hex color format entry of styleText: checks it against the module's pattern
// through the pattern's test, throwing ERR_INVALID_ARG_VALUE when it is no hex color,
// and unless coloring is skipped, opens with the sequence of its red, green and blue
// parts and closes with the default foreground sequence.
//
pub fn style_text_hex_key(rt: *Runtime, held: Value, state: Value, key: Value) Thrown!void {
    assert(value_module.is_object(held));
    assert(value_module.is_object(state));
    assert(value_module.is_string(key));
    const pattern = try module_value(rt, state, "hexColorRegExp");
    const matched = try node_shared.call_method(rt, pattern, "test", &.{key});
    if (!conversions.to_boolean(matched)) {
        const reason = node_shared.text_value(
            rt,
            "must be a valid hex color (#RGB or #RRGGBB)",
        );
        const format_name = node_shared.text_value(rt, "format");
        return throw_node_error(
            rt,
            state,
            "ERR_INVALID_ARG_VALUE",
            &.{ format_name, key, reason },
        );
    }
    const skip = try held_value(rt, held, "skipColorize");
    if (conversions.to_boolean(skip)) {
        return;
    }
    const parts = try hex_to_rgb(rt, state, key);
    const open_sequence = try hex_open_sequence(rt, parts);
    const close_sequence = node_shared.text_value(rt, "\u{001b}[39m");
    try style_text_apply(rt, held, open_sequence, close_sequence, false);
}

//
// Adds one style's sequences to the ones styleText is building and gives a closing
// sequence already in the text its opening sequence back, in node's order: the opening
// sequence after the ones built, the closing sequence before them, then the text.
//
pub fn style_text_apply(
    rt: *Runtime,
    held: Value,
    open_sequence: Value,
    close_sequence: Value,
    keep_close: bool,
) Thrown!void {
    assert(value_module.is_object(held));
    assert(value_module.is_string(open_sequence));
    assert(value_module.is_string(close_sequence));
    const open_codes = try held_value(rt, held, "openCodes");
    const longer_open = try operators.add(rt, open_codes, open_sequence);
    set_state_value(rt, held, "openCodes", longer_open);
    const close_codes = try held_value(rt, held, "closeCodes");
    const longer_close = try operators.add(rt, close_sequence, close_codes);
    set_state_value(rt, held, "closeCodes", longer_close);
    const processed = try held_value(rt, held, "processedText");
    const replaced = try replace_close_code(
        rt,
        processed,
        close_sequence,
        open_sequence,
        keep_close,
    );
    set_state_value(rt, held, "processedText", replaced);
}

//
// Gives the sequences a color's codes make: the opening sequence from the first code,
// the closing sequence from the second, read in that order, and whether a closing
// sequence in the text is kept, which the dim and bold codes do.
//
pub fn codes_to_style(rt: *Runtime, codes: Value) Thrown!StyleCodes {
    assert(codes != value_module.empty_value);
    const escape = node_shared.text_value(rt, "\u{001b}[");
    const ending = node_shared.text_value(rt, "m");
    const open_code = try property_value(rt, codes, object.index_key(0));
    const open_start = try operators.add(rt, escape, open_code);
    const open_sequence = try operators.add(rt, open_start, ending);
    const close_code = try property_value(rt, codes, object.index_key(1));
    const close_start = try operators.add(rt, escape, close_code);
    const close_sequence = try operators.add(rt, close_start, ending);
    var keep_close = strictly_equal(rt, open_code, value_module.from_number(2));
    if (!keep_close) {
        keep_close = strictly_equal(rt, open_code, value_module.from_number(1));
    }
    assert(value_module.is_string(open_sequence));
    assert(value_module.is_string(close_sequence));
    return .{
        .open_sequence = open_sequence,
        .close_sequence = close_sequence,
        .keep_close = keep_close,
    };
}

//
// Gives `text` with the opening sequence put back after each closing sequence in it that
// more text follows, keeping the closing sequence itself when `keep_close` is set, as
// node's replaceCloseCode does through the text's indexOf and slice. A closing sequence
// at the very end of the text is left as it is.
//
pub fn replace_close_code(
    rt: *Runtime,
    text: Value,
    close_sequence: Value,
    open_sequence: Value,
    keep_close: bool,
) Thrown!Value {
    assert(text != value_module.empty_value);
    assert(value_module.is_string(close_sequence));
    assert(value_module.is_string(open_sequence));
    const close_length = try node_shared.property(rt, close_sequence, "length");
    var index = try node_shared.call_method(rt, text, "indexOf", &.{close_sequence});
    if (strictly_equal(rt, index, value_module.from_number(-1))) {
        return text;
    }
    var result = node_shared.text_value(rt, "");
    var last_index = value_module.from_number(0);
    var replacement = open_sequence;
    if (keep_close) {
        replacement = try string.concat(rt, close_sequence, open_sequence);
    }
    while (true) {
        const after_close = try operators.add(rt, index, close_length);
        const text_length = try node_shared.property(rt, text, "length");
        const more_follows = try operators.compare(rt, .less, after_close, text_length);
        if (!more_follows) {
            break;
        }
        const piece = try node_shared.call_method(rt, text, "slice", &.{ last_index, index });
        const with_piece = try operators.add(rt, piece, replacement);
        result = try operators.add(rt, result, with_piece);
        last_index = after_close;
        const search = [_]Value{ close_sequence, last_index };
        index = try node_shared.call_method(rt, text, "indexOf", &search);
        if (strictly_equal(rt, index, value_module.from_number(-1))) {
            break;
        }
    }
    const tail = try node_shared.call_method(rt, text, "slice", &.{last_index});
    const replaced = try operators.add(rt, result, tail);
    assert(replaced != value_module.empty_value);
    return replaced;
}

//
// Gives the red, green and blue parts of a hex color as the three values destructuring
// hexToRgb's array gives: the digits of a short color doubled, a long color's digits as
// they are, each pair read in base 16 through the array map and Number.parseInt the
// JavaScript module used.
//
pub fn hex_to_rgb(rt: *Runtime, state: Value, hex: Value) Thrown![3]Value {
    assert(value_module.is_object(state));
    assert(value_module.is_string(hex));
    const length = try node_shared.property(rt, hex, "length");
    var digits = undefined_value;
    if (strictly_equal(rt, length, value_module.from_number(4))) {
        digits = try doubled_hex_digits(rt, hex);
    } else {
        digits = try node_shared.call_method(rt, hex, "slice", &.{value_module.from_number(1)});
    }
    const held = node_shared.make_state(rt);
    set_state_value(rt, held, "digits", digits);
    const starts = array_module.create_array_from(rt, &.{
        value_module.from_number(0),
        value_module.from_number(2),
        value_module.from_number(4),
    });
    const component = make_closure_function(rt, hex_component_body, "", 1, held);
    const parts = try node_shared.call_method(rt, starts, "map", &.{component});
    const values = try destructure_three_values(rt, parts);
    assert(values[0] != value_module.empty_value);
    return values;
}

//
// Gives the digits of a short hex color doubled, as hexToRgb built them from the
// color's three digits in order.
//
pub fn doubled_hex_digits(rt: *Runtime, hex: Value) Thrown!Value {
    assert(value_module.is_string(hex));
    var digits = node_shared.text_value(rt, "");
    const positions = [_]u32{ 1, 2, 3 };
    for (positions) |position| {
        const digit = try property_value(rt, hex, object.index_key(position));
        const first = try operators.add(rt, digits, digit);
        digits = try operators.add(rt, first, digit);
    }
    assert(value_module.is_string(digits));
    return digits;
}

//
// The map callback hexToRgb reads one part of a hex color with: the two digits at the
// given start, through the digits' slice and the global Number.parseInt in base 16.
//
pub fn hex_component_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const held = node_shared.state_of(call);
    const digits = try held_value(rt, held, "digits");
    const start = argument(call, 0);
    const parse_int = try global_method(rt, "Number", "parseInt");
    const slice = try node_shared.property(rt, digits, "slice");
    const end = try operators.add(rt, start, value_module.from_number(2));
    const pair = try function.call(rt, slice, digits, &.{ start, end });
    const part = try call_global_method(rt, parse_int, &.{ pair, value_module.from_number(16) });
    assert(part != value_module.empty_value);
    return part;
}

//
// Gives the first three values iterating `source` gives, as destructuring three names
// from it does: undefined for each name the iterator ends before, and the iterator
// closed when it has more to give after the third value.
//
pub fn destructure_three_values(rt: *Runtime, source: Value) Thrown![3]Value {
    assert(source != value_module.empty_value);
    var values = [_]Value{ undefined_value, undefined_value, undefined_value };
    const record = try iteration.get_iterator(rt, source, false);
    var position: u64 = 0;
    var ended = false;
    while (position < 3) : (position += 1) {
        if (ended) {
            break;
        }
        const value = try iteration.step(rt, record);
        if (value == value_module.empty_value) {
            ended = true;
        } else {
            values[@intCast(position)] = value;
        }
    }
    if (!ended) {
        try iteration.close_iterator(rt, record);
    }
    assert(values[0] != value_module.empty_value);
    return values;
}

//
// Gives the opening sequence of a hex color from its red, green and blue parts, as the
// template in styleText built it, converting each part to text in order.
//
pub fn hex_open_sequence(rt: *Runtime, parts: [3]Value) Thrown!Value {
    assert(parts[0] != value_module.empty_value);
    assert(parts[2] != value_module.empty_value);
    var sequence = node_shared.text_value(rt, "\u{001b}[38;2;");
    const positions = [_]u64{ 0, 1, 2 };
    for (positions) |position| {
        if (position > 0) {
            sequence = try string.concat(rt, sequence, node_shared.text_value(rt, ";"));
        }
        const part = try conversions.to_string(rt, parts[@intCast(position)]);
        sequence = try string.concat(rt, sequence, part);
    }
    const ending = node_shared.text_value(rt, "m");
    const opened = try string.concat(rt, sequence, ending);
    assert(value_module.is_string(opened));
    return opened;
}

//
// inherits(ctor, superCtor): throws ERR_INVALID_ARG_TYPE when either is null or
// undefined or superCtor holds no prototype, and otherwise defines super_ on ctor as a
// writable, configurable, not enumerable property holding superCtor, through the global
// Object.defineProperty, and sets the prototype of ctor.prototype to superCtor.prototype
// through the global Object.setPrototypeOf, reading both prototypes for the call.
//
pub fn inherits_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    assert(object.is_callable(call.callee));
    const state = node_shared.state_of(call);
    const constructor = argument(call, 0);
    const super_constructor = argument(call, 1);
    if (value_module.is_nullish(constructor)) {
        return throw_invalid_arg_type(rt, state, "ctor", "Function", constructor);
    }
    if (value_module.is_nullish(super_constructor)) {
        const name = "superCtor";
        return throw_invalid_arg_type(rt, state, name, "Function", super_constructor);
    }
    const super_prototype = try node_shared.property(rt, super_constructor, "prototype");
    if (super_prototype == undefined_value) {
        const name = "superCtor.prototype";
        return throw_invalid_arg_type(rt, state, name, "Object", super_prototype);
    }
    const define_property = try global_method(rt, "Object", "defineProperty");
    const descriptor = object.create_plain_object(rt);
    node_shared.define_data(rt, descriptor, "value", super_constructor, attribute.default_data);
    const writable = value_module.true_value;
    node_shared.define_data(rt, descriptor, "writable", writable, attribute.default_data);
    const configurable = value_module.true_value;
    node_shared.define_data(rt, descriptor, "configurable", configurable, attribute.default_data);
    const super_name = node_shared.text_value(rt, "super_");
    _ = try call_global_method(rt, define_property, &.{ constructor, super_name, descriptor });
    const set_prototype = try global_method(rt, "Object", "setPrototypeOf");
    const prototype = try node_shared.property(rt, constructor, "prototype");
    const read_super_prototype = try node_shared.property(rt, super_constructor, "prototype");
    _ = try call_global_method(rt, set_prototype, &.{ prototype, read_super_prototype });
    return node_shared.finish_construct(made, undefined_value);
}

//
// callbackifyOnRejected(reason, cb): calls cb with the reason, or with an
// ERR_FALSY_VALUE_REJECTION holding the reason as its reason property when the reason is
// falsy, and gives what cb gives.
//
pub fn callbackify_on_rejected(
    rt: *Runtime,
    state: Value,
    reason: Value,
    callback: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(reason != value_module.empty_value);
    assert(callback != value_module.empty_value);
    var given = reason;
    if (!conversions.to_boolean(reason)) {
        const error_value = try make_node_error(rt, state, "ERR_FALSY_VALUE_REJECTION", &.{});
        try assign_named(rt, error_value, "reason", reason);
        given = error_value;
    }
    const called = try function.call(rt, callback, undefined_value, &.{given});
    assert(called != value_module.empty_value);
    return called;
}

//
// The callbackifyOnRejected function itself, as the arrow function in the JavaScript
// module was, calling callbackify_on_rejected with its arguments.
//
pub fn callbackify_on_rejected_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = node_shared.state_of(call);
    const reason = argument(call, 0);
    const callback = argument(call, 1);
    return callbackify_on_rejected(rt, state, reason, callback);
}

//
// callbackify(original): validates original as a function and gives a callbackified
// function holding original's own property descriptors, with its length one more and
// its name given the Callbackified ending when they hold a number and a string, as the
// JavaScript module made it.
//
pub fn callbackify_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    assert(object.is_callable(call.callee));
    const state = node_shared.state_of(call);
    const original = argument(call, 0);
    const name = node_shared.text_value(rt, "original");
    _ = try call_module_value(rt, state, "validateFunction", &.{ original, name });
    const held = node_shared.make_state(rt);
    set_state_value(rt, held, "moduleState", state);
    set_state_value(rt, held, "original", original);
    const callbackified = node_shared.make_plain_function(
        rt,
        callbackified_body,
        "callbackified",
        0,
        held,
    );
    _ = try copy_descriptors(rt, original, callbackified, true);
    assert(object.is_callable(callbackified));
    return node_shared.finish_construct(made, callbackified);
}

//
// Copies the own property descriptors of `original` onto `target` as callbackify and
// promisify did: the descriptors through the global Object.getOwnPropertyDescriptors,
// the length and name descriptors adjusted first when `adjust` is set, each descriptor
// given a null prototype through the global Object.setPrototypeOf read for each, and the
// descriptors defined through the global Object.defineProperties, whose result is
// given.
//
pub fn copy_descriptors(
    rt: *Runtime,
    original: Value,
    target: Value,
    adjust: bool,
) Thrown!Value {
    assert(original != value_module.empty_value);
    assert(value_module.is_object(target));
    const get_descriptors = try global_method(rt, "Object", "getOwnPropertyDescriptors");
    const descriptors = try call_global_method(rt, get_descriptors, &.{original});
    if (adjust) {
        try adjust_callbackified_descriptors(rt, descriptors);
    }
    const values_method = try global_method(rt, "Object", "values");
    const values = try call_global_method(rt, values_method, &.{descriptors});
    const record = try iteration.get_iterator(rt, values, false);
    while (true) {
        const descriptor = try iteration.step(rt, record);
        if (descriptor == value_module.empty_value) {
            break;
        }
        set_descriptor_prototype(rt, descriptor) catch |thrown| {
            iteration.close_on_throw(rt, record);
            return thrown;
        };
    }
    const define_properties = try global_method(rt, "Object", "defineProperties");
    const defined = try call_global_method(rt, define_properties, &.{ target, descriptors });
    assert(defined != value_module.empty_value);
    return defined;
}

//
// Adjusts the length and name descriptors callbackify copies: the length value one more
// when it holds a number, and the name value given the Callbackified ending when it
// holds a string, reading and assigning each descriptor's value as the JavaScript module
// did.
//
pub fn adjust_callbackified_descriptors(rt: *Runtime, descriptors: Value) Thrown!void {
    assert(descriptors != value_module.empty_value);
    const length_descriptor = try node_shared.property(rt, descriptors, "length");
    const length_value = try node_shared.property(rt, length_descriptor, "value");
    if (value_module.is_number(length_value)) {
        const longer = value_module.to_number_unchecked(length_value) + 1;
        const longer_value = value_module.from_number(longer);
        try assign_named(rt, length_descriptor, "value", longer_value);
    }
    const name_descriptor = try node_shared.property(rt, descriptors, "name");
    const name_value = try node_shared.property(rt, name_descriptor, "value");
    if (value_module.is_string(name_value)) {
        const ending = node_shared.text_value(rt, "Callbackified");
        const longer_name = try string.concat(rt, name_value, ending);
        try assign_named(rt, name_descriptor, "value", longer_name);
    }
}

//
// Gives one descriptor a null prototype through the global Object.setPrototypeOf, read
// for this descriptor as the loop in the JavaScript module read it for each.
//
pub fn set_descriptor_prototype(rt: *Runtime, descriptor: Value) Thrown!void {
    assert(descriptor != value_module.empty_value);
    const set_prototype = try global_method(rt, "Object", "setPrototypeOf");
    _ = try call_global_method(rt, set_prototype, &.{ descriptor, value_module.null_value });
}

//
// One call of a callbackified function: takes the last argument as the callback through
// the arguments array's pop, validates it as a function, binds it to this call's `this`
// through its bind, calls original with the remaining arguments and this `this` through
// the global Reflect.apply, and queues the callback with process.nextTick with null and
// the result, or with the rejection reason, through the promise's then, as node does.
//
pub fn callbackified_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    assert(object.is_callable(call.callee));
    const held = node_shared.state_of(call);
    const state = try held_value(rt, held, "moduleState");
    const arguments = array_module.create_array_from(rt, call.arguments);
    const maybe_callback = try node_shared.call_method(rt, arguments, "pop", &.{});
    const name = node_shared.text_value(rt, "last argument");
    _ = try call_module_value(rt, state, "validateFunction", &.{ maybe_callback, name });
    const callback = try node_shared.call_method(rt, maybe_callback, "bind", &.{call.this});
    const apply = try global_method(rt, "Reflect", "apply");
    const original = try held_value(rt, held, "original");
    const applied = try call_global_method(rt, apply, &.{ original, call.this, arguments });
    const on_fulfilled = make_callbackified_handler(
        rt,
        state,
        callback,
        callbackified_fulfilled_body,
    );
    const on_rejected = make_callbackified_handler(
        rt,
        state,
        callback,
        callbackified_rejected_body,
    );
    _ = try node_shared.call_method(rt, applied, "then", &.{ on_fulfilled, on_rejected });
    return node_shared.finish_construct(made, undefined_value);
}

//
// Makes one handler of a callbackified call's promise, an arrow function of length 1
// holding the module state and the bound callback, as the arrow functions in the
// JavaScript module held them.
//
pub fn make_callbackified_handler(
    rt: *Runtime,
    state: Value,
    callback: Value,
    comptime body: define.NativeBody,
) Value {
    assert(value_module.is_object(state));
    assert(callback != value_module.empty_value);
    const held = node_shared.make_state(rt);
    set_state_value(rt, held, "moduleState", state);
    set_state_value(rt, held, "callback", callback);
    const made = make_closure_function(rt, body, "", 1, held);
    assert(object.is_callable(made));
    return made;
}

//
// The fulfillment handler of a callbackified call, node's
// `(ret) => process.nextTick(cb, null, ret)`: calls the global process's nextTick with the
// bound callback, null and the result.
//
pub fn callbackified_fulfilled_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const held = node_shared.state_of(call);
    const callback = try held_value(rt, held, "callback");
    return next_tick(rt, &.{ callback, value_module.null_value, argument(call, 0) });
}

//
// The rejection handler of a callbackified call, node's
// `(rej) => process.nextTick(callbackifyOnRejected, rej, cb)`: calls the global process's
// nextTick with the module's callbackifyOnRejected, the reason and the bound callback.
//
pub fn callbackified_rejected_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const held = node_shared.state_of(call);
    const state = try held_value(rt, held, "moduleState");
    const on_rejected = try module_value(rt, state, "callbackifyOnRejected");
    const callback = try held_value(rt, held, "callback");
    return next_tick(rt, &.{ on_rejected, argument(call, 0), callback });
}

//
// Calls `process.nextTick(...arguments)` on the global process, read when called, as node's
// util.js reads the global `process`.
//
pub fn next_tick(rt: *Runtime, arguments: []const Value) Thrown!Value {
    assert(arguments.len > 0);
    const process = try node_shared.read_global(rt, "process");
    const given = try node_shared.call_method(rt, process, "nextTick", arguments);
    assert(given != value_module.empty_value);
    return given;
}

//
// Makes util.promisify and assigns the custom promisify symbol as promisify.custom, as
// the JavaScript module assigned it after the function declaration.
//
pub fn create_promisify(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    const promisify = node_shared.make_plain_function(rt, promisify_body, "promisify", 1, state);
    set_state_value(rt, state, "promisify", promisify);
    const custom_symbol = try module_value(rt, state, "kCustomPromisifiedSymbol");
    try assign_named(rt, promisify, "custom", custom_symbol);
    assert(object.is_callable(promisify));
}

//
// promisify(original): validates original as a function, gives original's custom
// promisified form when it holds a truthy one under the custom symbol, read twice and
// validated, with the symbol defined on it as a not enumerable, not writable,
// configurable property holding itself, through the global Object.defineProperty, whose
// result is given. Otherwise gives a promisified function with original's prototype,
// the custom symbol defined on it the same way, and original's own property descriptors,
// in the JavaScript module's order, giving what Object.defineProperties gives.
//
pub fn promisify_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    assert(object.is_callable(call.callee));
    const state = node_shared.state_of(call);
    const original = argument(call, 0);
    const name = node_shared.text_value(rt, "original");
    _ = try call_module_value(rt, state, "validateFunction", &.{ original, name });
    const custom_symbol = try module_value(rt, state, "kCustomPromisifiedSymbol");
    const custom = try property_value(rt, original, custom_symbol);
    if (conversions.to_boolean(custom)) {
        const custom_function = try property_value(rt, original, custom_symbol);
        const custom_name = node_shared.text_value(rt, "util.promisify.custom");
        const arguments = [_]Value{ custom_function, custom_name };
        _ = try call_module_value(rt, state, "validateFunction", &arguments);
        const defined = try define_custom_promisified(rt, custom_function, custom_symbol);
        return node_shared.finish_construct(made, defined);
    }
    const arguments_symbol = try module_value(rt, state, "kCustomPromisifyArgsSymbol");
    const argument_names = try property_value(rt, original, arguments_symbol);
    const held = node_shared.make_state(rt);
    set_state_value(rt, held, "moduleState", state);
    set_state_value(rt, held, "original", original);
    set_state_value(rt, held, "argumentNames", argument_names);
    const promisified = node_shared.make_plain_function(rt, promisified_body, "fn", 0, held);
    const set_prototype = try global_method(rt, "Object", "setPrototypeOf");
    const get_prototype = try global_method(rt, "Object", "getPrototypeOf");
    const prototype = try call_global_method(rt, get_prototype, &.{original});
    _ = try call_global_method(rt, set_prototype, &.{ promisified, prototype });
    _ = try define_custom_promisified(rt, promisified, custom_symbol);
    const defined = try copy_descriptors(rt, original, promisified, false);
    assert(defined != value_module.empty_value);
    return node_shared.finish_construct(made, defined);
}

//
// Defines the custom promisify symbol on `target` as a not enumerable, not writable,
// configurable property holding target itself, through the global
// Object.defineProperty, and gives what defineProperty gives.
//
pub fn define_custom_promisified(rt: *Runtime, target: Value, symbol: Value) Thrown!Value {
    assert(target != value_module.empty_value);
    assert(symbol != value_module.empty_value);
    const define_property = try global_method(rt, "Object", "defineProperty");
    const descriptor = object.create_plain_object(rt);
    node_shared.define_data(rt, descriptor, "value", target, attribute.default_data);
    const enumerable = value_module.false_value;
    node_shared.define_data(rt, descriptor, "enumerable", enumerable, attribute.default_data);
    const writable = value_module.false_value;
    node_shared.define_data(rt, descriptor, "writable", writable, attribute.default_data);
    const configurable = value_module.true_value;
    node_shared.define_data(rt, descriptor, "configurable", configurable, attribute.default_data);
    const defined = try call_global_method(rt, define_property, &.{ target, symbol, descriptor });
    assert(defined != value_module.empty_value);
    return defined;
}

//
// One call of a promisified function: gives a promise from the global Promise, whose
// executor adds the callback to the arguments, calls original with this call's `this`
// and the arguments, and warns through emitWarning with DEP0174 when original gives a
// promise, as util.types.isPromise read from the types object tells.
//
pub fn promisified_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    assert(object.is_callable(call.callee));
    const held = node_shared.state_of(call);
    const state = try held_value(rt, held, "moduleState");
    const arguments = array_module.create_array_from(rt, call.arguments);
    const executor_held = node_shared.make_state(rt);
    set_state_value(rt, executor_held, "moduleState", state);
    set_state_value(rt, executor_held, "original", try held_value(rt, held, "original"));
    const argument_names = try held_value(rt, held, "argumentNames");
    set_state_value(rt, executor_held, "argumentNames", argument_names);
    set_state_value(rt, executor_held, "arguments", arguments);
    set_state_value(rt, executor_held, "this", call.this);
    const executor = make_closure_function(rt, promisified_executor_body, "", 2, executor_held);
    const promise_global = try node_shared.read_global(rt, "Promise");
    const given = try function.construct(rt, promise_global, &.{executor}, promise_global);
    assert(given != value_module.empty_value);
    return node_shared.finish_construct(made, given);
}

//
// The executor of a promisified call's promise: adds the callback to the arguments
// through the array's push, calls original through the global Reflect.apply, and warns
// when the result is a promise. The types object's isPromise is read before original is
// called, as the member call in the JavaScript module read it before its argument was
// worked out, and is called with the types object as `this`.
//
pub fn promisified_executor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const held = node_shared.state_of(call);
    const state = try held_value(rt, held, "moduleState");
    set_state_value(rt, held, "resolve", argument(call, 0));
    set_state_value(rt, held, "reject", argument(call, 1));
    const arguments = try held_value(rt, held, "arguments");
    const callback = make_closure_function(rt, promisified_callback_body, "", 1, held);
    _ = try node_shared.call_method(rt, arguments, "push", &.{callback});
    const types = try module_value(rt, state, "types");
    const is_promise = try node_shared.property(rt, types, "isPromise");
    const apply = try global_method(rt, "Reflect", "apply");
    const original = try held_value(rt, held, "original");
    const this_value = try held_value(rt, held, "this");
    const result = try call_global_method(rt, apply, &.{ original, this_value, arguments });
    const given_promise = try function.call(rt, is_promise, types, &.{result});
    if (conversions.to_boolean(given_promise)) {
        const message = node_shared.text_value(
            rt,
            "Calling promisify on a function that returns a Promise is likely a mistake.",
        );
        const warning_name = node_shared.text_value(rt, "DeprecationWarning");
        const code = node_shared.text_value(rt, "DEP0174");
        _ = try call_module_value(rt, state, "emitWarning", &.{ message, warning_name, code });
    }
    return undefined_value;
}

//
// The callback a promisified call adds: rejects with a truthy error, giving what reject
// gives, and otherwise resolves with the first value, or with an object holding the
// values under the argument names when names were given and more than one value came,
// reading the values array's length and the names as the JavaScript module read them.
//
pub fn promisified_callback_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const held = node_shared.state_of(call);
    const error_value = argument(call, 0);
    if (conversions.to_boolean(error_value)) {
        const reject = try held_value(rt, held, "reject");
        const rejected = try function.call(rt, reject, undefined_value, &.{error_value});
        assert(rejected != value_module.empty_value);
        return rejected;
    }
    var rest: []const Value = &.{};
    if (call.arguments.len > 1) {
        rest = call.arguments[1..];
    }
    const values = array_module.create_array_from(rt, rest);
    const argument_names = try held_value(rt, held, "argumentNames");
    const resolve = try held_value(rt, held, "resolve");
    if (argument_names != undefined_value) {
        const length = try node_shared.property(rt, values, "length");
        const many = try operators.compare(rt, .greater, length, value_module.from_number(1));
        if (many) {
            const resolved = try promisified_named_values(rt, argument_names, values);
            _ = try function.call(rt, resolve, undefined_value, &.{resolved});
            return undefined_value;
        }
    }
    const first = try property_value(rt, values, object.index_key(0));
    _ = try function.call(rt, resolve, undefined_value, &.{first});
    return undefined_value;
}

//
// Makes the object a promisified callback resolves with when argument names were given:
// each name read from the names by its index, as a property key, holding the value read
// from the values at that index, for as many names as the names' length, read for each
// turn of the loop, gives.
//
pub fn promisified_named_values(
    rt: *Runtime,
    argument_names: Value,
    values: Value,
) Thrown!Value {
    assert(argument_names != undefined_value);
    assert(value_module.is_object(values));
    const resolved = object.create_plain_object(rt);
    var index: u64 = 0;
    while (true) {
        const length = try node_shared.property(rt, argument_names, "length");
        const within = try operators.compare(
            rt,
            .less,
            value_module.from_number(@floatFromInt(index)),
            length,
        );
        if (!within) {
            break;
        }
        const name = try property_value(rt, argument_names, object.index_key(@intCast(index)));
        const key = try conversions.to_property_key(rt, name);
        const value = try property_value(rt, values, object.index_key(@intCast(index)));
        try assign_value(rt, resolved, key, value);
        index += 1;
    }
    assert(value_module.is_object(resolved));
    return resolved;
}

//
// Makes the set of deprecation codes already warned about, through the global Set the
// JavaScript module constructed it with, and keeps it in the shared state. Each code
// warns once across every deprecated function the module makes.
//
pub fn create_codes_warned(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    const set_global = try node_shared.read_global(rt, "Set");
    const made = try function.construct(rt, set_global, &.{}, set_global);
    assert(made != value_module.empty_value);
    set_state_value(rt, state, "codesWarned", made);
}

//
// deprecate(fn, msg, code, options): destructures modifyPrototype from the options,
// defaulting to an empty object and to true, before validating code as a string when it
// is given, and gives a deprecated function that warns once and then calls or constructs
// fn. With modifyPrototype, the deprecated function's prototype is fn, its prototype
// property is fn.prototype when fn holds one, read twice, and its length is defined from
// fn's length descriptor spread into a new object, through the global Object methods in
// the JavaScript module's order.
//
pub fn deprecate_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    assert(object.is_callable(call.callee));
    const state = node_shared.state_of(call);
    var options = argument(call, 3);
    if (options == undefined_value) {
        options = object.create_plain_object(rt);
    }
    var modify_prototype = try node_shared.property(rt, options, "modifyPrototype");
    if (modify_prototype == undefined_value) {
        modify_prototype = value_module.true_value;
    }
    const code = argument(call, 2);
    if (code != undefined_value) {
        const name = node_shared.text_value(rt, "code");
        _ = try call_module_value(rt, state, "validateString", &.{ code, name });
    }
    const held = node_shared.make_state(rt);
    set_state_value(rt, held, "moduleState", state);
    set_state_value(rt, held, "fn", argument(call, 0));
    set_state_value(rt, held, "msg", argument(call, 1));
    set_state_value(rt, held, "code", code);
    set_state_value(rt, held, "warned", value_module.false_value);
    const deprecated = node_shared.make_plain_function(rt, deprecated_body, "deprecated", 0, held);
    if (conversions.to_boolean(modify_prototype)) {
        try deprecate_modify_prototype(rt, deprecated, argument(call, 0));
    }
    assert(object.is_callable(deprecated));
    return node_shared.finish_construct(made, deprecated);
}

//
// Points a deprecated function at fn as modifyPrototype asks: its prototype set to fn,
// its prototype property assigned fn.prototype when fn holds a truthy one, and its
// length defined from a spread of fn's length descriptor, through the global Object
// methods in the JavaScript module's order.
//
pub fn deprecate_modify_prototype(rt: *Runtime, deprecated: Value, fn_value: Value) Thrown!void {
    assert(object.is_callable(deprecated));
    assert(fn_value != value_module.empty_value);
    const set_prototype = try global_method(rt, "Object", "setPrototypeOf");
    _ = try call_global_method(rt, set_prototype, &.{ deprecated, fn_value });
    const prototype = try node_shared.property(rt, fn_value, "prototype");
    if (conversions.to_boolean(prototype)) {
        const read_prototype = try node_shared.property(rt, fn_value, "prototype");
        try assign_named(rt, deprecated, "prototype", read_prototype);
    }
    const define_property = try global_method(rt, "Object", "defineProperty");
    const get_descriptor = try global_method(rt, "Object", "getOwnPropertyDescriptor");
    const length_name = node_shared.text_value(rt, "length");
    const descriptor = try call_global_method(rt, get_descriptor, &.{ fn_value, length_name });
    const spread = object.create_plain_object(rt);
    try copy_data_properties(rt, spread, descriptor);
    _ = try call_global_method(rt, define_property, &.{ deprecated, length_name, spread });
}

//
// One call of a deprecated function: warns on the first call only, through emitWarning
// as a DeprecationWarning with the code when one was given and the code has not warned
// before, marking the call and the code as warned before the warning is emitted, and
// then constructs fn with the arguments and this call's new.target through the global
// Reflect.construct, or calls fn with this call's `this` and the arguments through the
// global Reflect.apply, giving what fn gives.
//
pub fn deprecated_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    assert(object.is_callable(call.callee));
    const held = node_shared.state_of(call);
    const warned = try held_value(rt, held, "warned");
    if (!conversions.to_boolean(warned)) {
        set_state_value(rt, held, "warned", value_module.true_value);
        try emit_deprecation_warning(rt, held);
    }
    const fn_value = try held_value(rt, held, "fn");
    const arguments = array_module.create_array_from(rt, call.arguments);
    if (call.new_target != undefined_value) {
        const construct = try global_method(rt, "Reflect", "construct");
        const given = try call_global_method(
            rt,
            construct,
            &.{ fn_value, arguments, call.new_target },
        );
        return node_shared.finish_construct(made, given);
    }
    const apply = try global_method(rt, "Reflect", "apply");
    const given = try call_global_method(rt, apply, &.{ fn_value, call.this, arguments });
    assert(given != value_module.empty_value);
    return node_shared.finish_construct(made, given);
}

//
// Emits a deprecated function's warning through emitWarning: with the code when one was
// given, once for that code across the module, adding the code to the warned set through
// its has and add before emitting, and without a code otherwise.
//
pub fn emit_deprecation_warning(rt: *Runtime, held: Value) Thrown!void {
    assert(value_module.is_object(held));
    const state = try held_value(rt, held, "moduleState");
    const message = try held_value(rt, held, "msg");
    const code = try held_value(rt, held, "code");
    const warning_name = node_shared.text_value(rt, "DeprecationWarning");
    if (code == undefined_value) {
        _ = try call_module_value(rt, state, "emitWarning", &.{ message, warning_name });
        return;
    }
    const codes_warned = try module_value(rt, state, "codesWarned");
    const has_code = try node_shared.call_method(rt, codes_warned, "has", &.{code});
    if (conversions.to_boolean(has_code)) {
        return;
    }
    _ = try node_shared.call_method(rt, codes_warned, "add", &.{code});
    const arguments = [_]Value{ message, warning_name, code };
    _ = try call_module_value(rt, state, "emitWarning", &arguments);
}

//
// initializeDebugEnv(debugEnv): sets up the module-level state debuglog reads, from
// `debug_env`, the initial value of the NODE_DEBUG environment variable. node calls it
// while it starts, before user code runs; jsn calls it when the module is evaluated,
// with the value the platform gives for the process's initial environment, so a
// program that sets process.env.NODE_DEBUG does not change it, as in node. debugImpls is
// an object with no prototype. When debugEnv is set and not empty, the characters
// |\{}()[]^$+?. are escaped, each * becomes .* and each comma $|^, and testEnabled tests
// a section against the RegExp ^...$ with the i flag, made with the RegExp constructor
// and tested with RegExp.prototype.exec as jsn's runtime first defined them, as node's
// primordials are; otherwise no section is enabled. A value that does not fit in
// debug_env_limit bytes is treated as not set.
//
pub const debug_env_limit = 4096;

pub fn initialize_debug_env(rt: *Runtime, state: Value, debug_env: ?[]const u8) Thrown!void {
    assert(value_module.is_object(state));
    const impls = object.create_object(rt, value_module.null_value);
    set_state_value(rt, state, "debugImpls", impls);
    set_state_value(rt, state, "debugEnvRegex", undefined_value);
    const env = debug_env orelse return;
    if (env.len == 0) {
        return;
    }
    assert(env.len <= debug_env_limit);
    var buffer: [debug_env_limit * 2 + 2]u8 = undefined;
    var length: usize = 0;
    buffer[length] = '^';
    length += 1;
    for (env) |byte| {
        switch (byte) {
            '|', '\\', '{', '}', '(', ')', '[', ']', '^', '$', '+', '?', '.' => {
                buffer[length] = '\\';
                buffer[length + 1] = byte;
                length += 2;
            },
            '*' => {
                buffer[length] = '.';
                buffer[length + 1] = '*';
                length += 2;
            },
            ',' => {
                buffer[length] = '$';
                buffer[length + 1] = '|';
                buffer[length + 2] = '^';
                length += 3;
            },
            else => {
                buffer[length] = byte;
                length += 1;
            },
        }
    }
    buffer[length] = '$';
    length += 1;
    const pattern = node_shared.text_value(rt, buffer[0..length]);
    const flags = node_shared.text_value(rt, "i");
    const constructor = runtime_state.intrinsic(rt, .regexp_constructor);
    const regex = try function.construct(rt, constructor, &.{ pattern, flags }, constructor);
    assert(value_module.is_object(regex));
    set_state_value(rt, state, "debugEnvRegex", regex);
}

//
// Reads the initial value of NODE_DEBUG from the platform and calls initialize_debug_env
// with it.
//
pub fn initialize_debug_env_from_platform(rt: *Runtime, state: Value) Thrown!void {
    var buffer: [debug_env_limit]u8 = undefined;
    const name = "NODE_DEBUG";
    const env = platform_module.environment_variable(&rt.platform, name, &buffer);
    try initialize_debug_env(rt, state, env);
}

//
// testEnabled(str): whether NODE_DEBUG names section `set`: RegExp.prototype.exec of the
// regex initialize_debug_env made gives something other than null, and false when
// NODE_DEBUG was not set.
//
pub fn test_enabled(rt: *Runtime, state: Value, set: Value) Thrown!bool {
    assert(value_module.is_object(state));
    const regex = try module_value(rt, state, "debugEnvRegex");
    if (regex == undefined_value) {
        return false;
    }
    const exec = runtime_state.intrinsic(rt, .regexp_prototype_exec);
    const matched = try function.call(rt, exec, regex, &.{set});
    return matched != value_module.null_value;
}

//
// emitWarningIfNeeded(set): warns through process.emitWarning, read where the
// JavaScript read it, that NODE_DEBUG set to http or http2 can expose sensitive data.
//
pub fn emit_warning_if_needed(rt: *Runtime, set: Value) Thrown!void {
    const sections = [_][]const u8{ "HTTP", "HTTP2" };
    const lower_names = [_][]const u8{ "http", "http2" };
    for (sections, lower_names) |section, lower| {
        if (!conversions.same_value(rt, node_shared.text_value(rt, section), set)) {
            continue;
        }
        var buffer: [200]u8 = undefined;
        const text = std.fmt.bufPrint(&buffer, "Setting the NODE_DEBUG environment variable " ++
            "to '{s}' can expose sensitive data (such as passwords, tokens and " ++
            "authentication headers) in the resulting log.", .{lower}) catch unreachable;
        const process = try node_shared.read_global(rt, "process");
        const message = node_shared.text_value(rt, text);
        _ = try node_shared.call_method(rt, process, "emitWarning", &.{message});
        return;
    }
}

//
// debuglogImpl(enabled, set): the function debugImpls holds for section `set`, made the
// first time: when the section is enabled, a function named debug that reads
// process.pid now and warns for HTTP and HTTP2, and otherwise the module's noop.
//
pub fn debuglog_impl(rt: *Runtime, state: Value, enabled: bool, set: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const impls = try module_value(rt, state, "debugImpls");
    const key = try conversions.to_property_key(rt, set);
    const existing = try conversions.get_value_property(rt, impls, key);
    if (existing == undefined_value) {
        var made: Value = undefined;
        if (enabled) {
            const process = try node_shared.read_global(rt, "process");
            const pid = try conversions.get_value_property(rt, process, define.key_of(rt, "pid"));
            try emit_warning_if_needed(rt, set);
            const held = node_shared.make_state(rt);
            set_state_value(rt, held, "moduleState", state);
            set_state_value(rt, held, "set", set);
            set_state_value(rt, held, "pid", pid);
            made = node_shared.make_plain_function(rt, debug_impl_body, "debug", 0, held);
        } else {
            made = try module_value(rt, state, "debugNoop");
        }
        try assign_value(rt, impls, key, made);
    }
    return conversions.get_value_property(rt, impls, key);
}

//
// The function debuglogImpl makes for an enabled section: writes "<set> <pid>: <message>"
// and a newline to process.stderr, with the arguments formatted by formatWithOptions and
// the pid by inspect, both with colors set to what internal/util/colors' shouldColorize
// gives for process.stderr, which is false in jsn. Gives undefined.
//
pub fn debug_impl_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const held = node_shared.state_of(call);
    const state = try held_value(rt, held, "moduleState");
    const set = try held_value(rt, held, "set");
    const pid = try held_value(rt, held, "pid");
    const options = object.create_plain_object(rt);
    const colors = value_module.false_value;
    node_shared.define_data(rt, options, "colors", colors, attribute.default_data);
    const gpa = runtime_state.system_allocator(rt);
    const arguments = gpa.alloc(Value, call.arguments.len + 1) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    defer gpa.free(arguments);
    arguments[0] = options;
    @memcpy(arguments[1..], call.arguments);
    const message = try call_module_value(rt, state, "formatWithOptions", arguments);
    const pid_options = object.create_plain_object(rt);
    node_shared.define_data(rt, pid_options, "colors", colors, attribute.default_data);
    const colored_pid = try call_module_value(rt, state, "inspect", &.{ pid, pid_options });
    const template = node_shared.text_value(rt, "%s %s: %s\n");
    const format_arguments = [_]Value{ template, set, colored_pid, message };
    const line = try call_module_value(rt, state, "format", &format_arguments);
    const process = try node_shared.read_global(rt, "process");
    const stderr = try conversions.get_value_property(rt, process, define.key_of(rt, "stderr"));
    _ = try node_shared.call_method(rt, stderr, "write", &.{line});
    return node_shared.finish_construct(made, undefined_value);
}

//
// The module's noop, the arrow function debugImpls holds for a section that is not
// enabled: gives undefined.
//
pub fn debug_noop_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    _ = rt;
    return undefined_value;
}

//
// debuglog(set, cb): gives a logger function, with an enabled accessor defined through the
// global Object.defineProperty, enumerable and configurable. The logger's state holds
// set, cb, enabled, which is undefined until init runs, and debug, the function the
// first call of the logger replaces with debuglogImpl's. The arguments are not validated,
// as node does not validate them.
//
pub fn debuglog_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    assert(object.is_callable(call.callee));
    const state = node_shared.state_of(call);
    const held = node_shared.make_state(rt);
    set_state_value(rt, held, "moduleState", state);
    set_state_value(rt, held, "set", argument(call, 0));
    set_state_value(rt, held, "cb", argument(call, 1));
    set_state_value(rt, held, "enabled", undefined_value);
    set_state_value(rt, held, "debug", undefined_value);
    set_state_value(rt, held, "tested", value_module.false_value);
    const logger = make_closure_function(rt, logger_body, "logger", 0, held);
    const define_property = try global_method(rt, "Object", "defineProperty");
    const getter = make_closure_function(rt, logger_enabled_getter, "get", 0, held);
    const descriptor = object.create_plain_object(rt);
    node_shared.define_data(rt, descriptor, "get", getter, attribute.default_data);
    const configurable = value_module.true_value;
    node_shared.define_data(rt, descriptor, "configurable", configurable, attribute.default_data);
    const enumerable = value_module.true_value;
    node_shared.define_data(rt, descriptor, "enumerable", enumerable, attribute.default_data);
    const enabled_name = node_shared.text_value(rt, "enabled");
    _ = try call_global_method(rt, define_property, &.{ logger, enabled_name, descriptor });
    assert(object.is_callable(logger));
    return node_shared.finish_construct(made, logger);
}

//
// init(): upper-cases set with String.prototype.toUpperCase as jsn's runtime first defined
// it, which throws for undefined and null, and sets enabled to testEnabled(set).
//
pub fn debuglog_init(rt: *Runtime, held: Value) Thrown!void {
    const state = try held_value(rt, held, "moduleState");
    const to_upper_case = try module_value(rt, state, "stringToUpperCase");
    const set = try function.call(rt, to_upper_case, try held_value(rt, held, "set"), &.{});
    set_state_value(rt, held, "set", set);
    const enabled = try test_enabled(rt, state, set);
    set_state_value(rt, held, "enabled", value_module.from_boolean(enabled));
}

//
// One call of a debuglog logger: gives undefined when enabled is false. Otherwise the
// first call runs init, replaces debug with debuglogImpl's function and, when cb is a
// function, defines an enabled accessor on that function, enumerable and configurable,
// whose getter gives enabled, and calls cb with it; every call then gives what debug
// gives for the arguments.
//
pub fn logger_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const held = node_shared.state_of(call);
    if (try held_value(rt, held, "enabled") == value_module.false_value) {
        return undefined_value;
    }
    var debug = try held_value(rt, held, "debug");
    if (debug == undefined_value) {
        try debuglog_init(rt, held);
        const state = try held_value(rt, held, "moduleState");
        const enabled = try held_value(rt, held, "enabled") == value_module.true_value;
        debug = try debuglog_impl(rt, state, enabled, try held_value(rt, held, "set"));
        set_state_value(rt, held, "debug", debug);
        const cb = try held_value(rt, held, "cb");
        if (object.is_callable(cb)) {
            const define_property = try global_method(rt, "Object", "defineProperty");
            const getter = make_closure_function(rt, debug_enabled_getter, "get", 0, held);
            const descriptor = object.create_plain_object(rt);
            node_shared.define_data(rt, descriptor, "get", getter, attribute.default_data);
            const yes = value_module.true_value;
            node_shared.define_data(rt, descriptor, "configurable", yes, attribute.default_data);
            node_shared.define_data(rt, descriptor, "enumerable", yes, attribute.default_data);
            const enabled_name = node_shared.text_value(rt, "enabled");
            const define_arguments = [_]Value{ debug, enabled_name, descriptor };
            _ = try call_global_method(rt, define_property, &define_arguments);
            _ = try function.call(rt, cb, undefined_value, &.{debug});
        }
    }
    return function.call(rt, debug, undefined_value, call.arguments);
}

//
// The getter of a debuglog logger's enabled property: runs init the first time and gives
// enabled.
//
pub fn logger_enabled_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const held = node_shared.state_of(call);
    if (try held_value(rt, held, "tested") == value_module.false_value) {
        try debuglog_init(rt, held);
        set_state_value(rt, held, "tested", value_module.true_value);
    }
    return held_value(rt, held, "enabled");
}

//
// The getter of the enabled property a logger's first call defines on debuglogImpl's
// function when cb is a function: gives enabled.
//
pub fn debug_enabled_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const held = node_shared.state_of(call);
    return held_value(rt, held, "enabled");
}

//
// convertProcessSignalToExitCode(signalCode): 128 plus the number os.constants.signals
// gives signalCode, after validateOneOf checks signalCode is one of its keys, read with
// Object.keys as jsn's runtime first defined it, as node's primordial ObjectKeys is.
// node reads the signals from its constants binding, the frozen object os.constants.signals
// holds; jsn makes a frozen table with the same signals for the system when the module is
// evaluated, since node:os depends on node:util through node:buffer.
//
pub fn convert_process_signal_to_exit_code_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const signal_code = argument(call, 0);
    const signals = try module_value(rt, state, "signals");
    const keys = try call_module_value(rt, state, "ObjectKeys", &.{signals});
    const name = node_shared.text_value(rt, "signalCode");
    _ = try call_module_value(rt, state, "validateOneOf", &.{ signal_code, name, keys });
    const key = try conversions.to_property_key(rt, signal_code);
    const signal = try conversions.get_value_property(rt, signals, key);
    const sum = try operators.add(rt, value_module.from_number(128), signal);
    return node_shared.finish_construct(made, sum);
}

//
// Checks `err` as node's getSystemErrorName and getSystemErrorMessage do: validateNumber
// names it "err", and a number that is not a negative safe integer throws
// ERR_OUT_OF_RANGE. Returns the integer.
//
pub fn validate_system_error(rt: *Runtime, state: Value, err: Value) Thrown!f64 {
    const name = node_shared.text_value(rt, "err");
    _ = try call_module_value(rt, state, "validateNumber", &.{ err, name });
    assert(value_module.is_number(err));
    const number = value_module.to_number_unchecked(err);
    const is_safe_integer = std.math.isFinite(number) and @trunc(number) == number and
        @abs(number) <= 9007199254740991;
    if (number >= 0 or !is_safe_integer) {
        const range = node_shared.text_value(rt, "a negative integer");
        return throw_node_error(rt, state, "ERR_OUT_OF_RANGE", &.{ name, range, err });
    }
    return number;
}

//
// getSystemErrorName(err): validates err, then gives the name node's error map holds for
// it, from node-uv-errors.zig for the system jsn runs on, or "Unknown system error <err>".
//
pub fn get_system_error_name_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const err = argument(call, 0);
    const number = try validate_system_error(rt, state, err);
    const code: i64 = @intFromFloat(number);
    if (node_uv_errors.find_by_code(code, rt.platform.os)) |entry| {
        return node_shared.finish_construct(made, node_shared.text_value(rt, entry.name));
    }
    const prefix = node_shared.text_value(rt, "Unknown system error ");
    const text_value = try operators.add(rt, prefix, err);
    return node_shared.finish_construct(made, text_value);
}

//
// getSystemErrorMessage(err): validates err, then gives the message uv_strerror_r gives
// for it on the system jsn runs on. Node's binding reads err as a 32-bit integer, which
// saturates on the systems node builds for, so a code past that range is clamped here.
//
pub fn get_system_error_message_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const number = try validate_system_error(rt, state, argument(call, 0));
    const lowest: f64 = @floatFromInt(std.math.minInt(i32));
    const code: i32 = @intFromFloat(@max(number, lowest));
    var buffer: [50]u8 = undefined;
    const message = node_uv_errors.message_for(code, rt.platform.os, &buffer);
    return node_shared.finish_construct(made, node_shared.text_value(rt, message));
}

//
// getSystemErrorMap(): a new Map from each code of node-uv-errors.zig on the system jsn
// runs on to a [name, message] array, built in the table's order as node's GetErrMap
// builds it.
//
pub fn get_system_error_map_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const map = try node_shared.make_map(rt);
    for (node_uv_errors.uv_errors) |entry| {
        const pair = node_shared.make_array(rt);
        array_module.append(rt, pair, node_shared.text_value(rt, entry.name));
        array_module.append(rt, pair, node_shared.text_value(rt, entry.message));
        const code: f64 = @floatFromInt(node_uv_errors.code_on(entry, rt.platform.os));
        const key = value_module.from_number(code);
        _ = try node_shared.call_map(rt, map, "set", &.{ key, pair });
    }
    return node_shared.finish_construct(made, map);
}

//
// parseEnv(content): validates content with validateString and gives the keys and values
// node's Dotenv::ParseContent finds in it, from src/node_dotenv.cc in v26.15.0, as a
// null-prototype object with the keys in the byte order of node's std::map. The content
// is read as UTF-8 with lone surrogates replaced, as node's Utf8Value reads it.
//
pub fn parse_env_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const content = argument(call, 0);
    const content_name = node_shared.text_value(rt, "content");
    _ = try call_module_value(rt, state, "validateString", &.{ content, content_name });
    assert(value_module.is_string(content));
    const gpa = runtime_state.system_allocator(rt);
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var bytes: std.ArrayList(u8) = .empty;
    string.append_utf8(rt, &bytes, arena, content, true) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    var store: DotenvStore = .{ .arena = arena };
    parse_dotenv_content(&store, bytes.items) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    std.mem.sort(DotenvEntry, store.entries.items, {}, dotenv_entry_less);
    const result = object.create_object(rt, value_module.null_value);
    for (store.entries.items) |entry| {
        const key = try conversions.to_property_key(rt, string.string_from_wtf8(rt, entry.key));
        const value = string.string_from_wtf8(rt, entry.value);
        try assign_value(rt, result, key, value);
    }
    return node_shared.finish_construct(made, result);
}

//
// One key and value of node's Dotenv store.
//
pub const DotenvEntry = struct {
    key: []const u8,
    value: []const u8,
};

//
// node's Dotenv store, a std::map from key to value: insert_or_assign replaces the value
// of a key already there and adds any other key.
//
pub const DotenvStore = struct {
    arena: std.mem.Allocator,
    entries: std.ArrayList(DotenvEntry) = .empty,

    pub fn insert_or_assign(self: *DotenvStore, key: []const u8, value: []const u8) !void {
        for (self.entries.items) |*entry| {
            if (std.mem.eql(u8, entry.key, key)) {
                entry.value = value;
                return;
            }
        }
        try self.entries.append(self.arena, .{ .key = key, .value = value });
    }
};

//
// Orders two store entries by their keys' bytes, as std::map<std::string> orders them.
//
pub fn dotenv_entry_less(context: void, left: DotenvEntry, right: DotenvEntry) bool {
    _ = context;
    return std.mem.order(u8, left.key, right.key) == .lt;
}

//
// trim_spaces: `input` without the spaces, tabs and newlines at its start and end.
//
pub fn dotenv_trim_spaces(input: []const u8) []const u8 {
    return std.mem.trim(u8, input, " \t\n");
}

//
// Dotenv::ParseContent: fills `store` from `input`, line by line, with node's handling of
// comments, export prefixes, quotes, double-quoted \n escapes and lines with no equals
// sign.
//
pub fn parse_dotenv_content(store: *DotenvStore, input: []const u8) !void {
    var lines: std.ArrayList(u8) = .empty;
    for (input) |byte| {
        if (byte != '\r') {
            try lines.append(store.arena, byte);
        }
    }
    var content: []const u8 = dotenv_trim_spaces(lines.items);
    while (content.len > 0) {
        if (content[0] == '\n' or content[0] == '#') {
            if (std.mem.indexOfScalar(u8, content, '\n')) |newline| {
                content = content[newline + 1 ..];
            } else {
                content = content[content.len..];
            }
            continue;
        }
        const equal_or_newline = std.mem.indexOfAny(u8, content, "=\n");
        if (equal_or_newline == null or content[equal_or_newline.?] == '\n') {
            if (equal_or_newline) |found| {
                content = content[found + 1 ..];
                content = dotenv_trim_spaces(content);
                continue;
            }
            break;
        }
        const equal = equal_or_newline.?;
        var key = content[0..equal];
        content = content[equal + 1 ..];
        key = dotenv_trim_spaces(key);
        if (content.len == 0 or content[0] == '\n') {
            try store.insert_or_assign(key, "");
            continue;
        }
        content = dotenv_trim_spaces(content);
        if (key.len == 0) {
            continue;
        }
        if (std.mem.startsWith(u8, key, "export ")) {
            key = key[7..];
            key = dotenv_trim_spaces(key);
        }
        if (content.len == 0) {
            try store.insert_or_assign(key, "");
            break;
        }
        if (content[0] == '"') {
            if (std.mem.indexOfScalarPos(u8, content, 1, content[0])) |closing_quote| {
                const quoted = content[1..closing_quote];
                var expanded: std.ArrayList(u8) = .empty;
                var index: usize = 0;
                while (index < quoted.len) {
                    if (index + 1 < quoted.len and quoted[index] == '\\' and quoted[index + 1] == 'n') {
                        try expanded.append(store.arena, '\n');
                        index += 2;
                    } else {
                        try expanded.append(store.arena, quoted[index]);
                        index += 1;
                    }
                }
                try store.insert_or_assign(key, expanded.items);
                if (std.mem.indexOfScalarPos(u8, content, closing_quote + 1, '\n')) |newline| {
                    content = content[newline + 1 ..];
                } else {
                    content = content[content.len..];
                }
                continue;
            }
        }
        if (content[0] == '\'' or content[0] == '"' or content[0] == '`') {
            const closing = std.mem.indexOfScalarPos(u8, content, 1, content[0]);
            if (closing) |closing_quote| {
                try store.insert_or_assign(key, content[1..closing_quote]);
                if (std.mem.indexOfScalarPos(u8, content, closing_quote + 1, '\n')) |newline| {
                    content = content[newline + 1 ..];
                } else {
                    content = content[content.len..];
                }
                continue;
            }
            if (std.mem.indexOfScalar(u8, content, '\n')) |newline| {
                try store.insert_or_assign(key, content[0..newline]);
                content = content[newline + 1 ..];
            } else {
                try store.insert_or_assign(key, content);
                break;
            }
        } else {
            if (std.mem.indexOfScalar(u8, content, '\n')) |newline| {
                var value = content[0..newline];
                if (std.mem.indexOfScalar(u8, value, '#')) |hash| {
                    value = value[0..hash];
                }
                try store.insert_or_assign(key, dotenv_trim_spaces(value));
                content = content[newline + 1 ..];
            } else {
                var value = content;
                if (std.mem.indexOfScalar(u8, value, '#')) |hash| {
                    value = content[0..hash];
                }
                try store.insert_or_assign(key, dotenv_trim_spaces(value));
                content = content[content.len..];
            }
        }
        content = dotenv_trim_spaces(content);
    }
}

//
// isDeepStrictEqual(a, b, skipPrototype): gives what node:internal/util/comparisons'
// isDeepStrictEqual gives for the three arguments, called with undefined as `this`.
//
pub fn is_deep_strict_equal_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    assert(object.is_callable(call.callee));
    const state = node_shared.state_of(call);
    const arguments = [_]Value{ argument(call, 0), argument(call, 1), argument(call, 2) };
    const equal = try call_module_value(rt, state, "deepStrictEqual", &arguments);
    assert(equal != value_module.empty_value);
    return node_shared.finish_construct(made, equal);
}

//
// isPartialDeepStrictEqual(a, b): gives what node:internal/util/comparisons'
// isPartialStrictEqual gives for the two arguments, called with undefined as `this`.
//
pub fn is_partial_deep_strict_equal_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    assert(object.is_callable(call.callee));
    const state = node_shared.state_of(call);
    const arguments = [_]Value{ argument(call, 0), argument(call, 1) };
    const equal = try call_module_value(rt, state, "isPartialStrictEqual", &arguments);
    assert(equal != value_module.empty_value);
    return node_shared.finish_construct(made, equal);
}

//
// markPromiseAsHandled(promise): throws ERR_INVALID_ARG_TYPE when util.types.isPromise,
// read from the types object, tells the value is no promise, and otherwise calls the
// promise's then with undefined and an empty handler, so its rejection is handled, and
// gives undefined.
//
pub fn mark_promise_as_handled_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    assert(object.is_callable(call.callee));
    const state = node_shared.state_of(call);
    const promise_value = argument(call, 0);
    const types = try module_value(rt, state, "types");
    const is_promise = try node_shared.property(rt, types, "isPromise");
    const given_promise = try function.call(rt, is_promise, types, &.{promise_value});
    if (!conversions.to_boolean(given_promise)) {
        return throw_invalid_arg_type(rt, state, "promise", "Promise", promise_value);
    }
    const handler = make_closure_function(rt, mark_promise_handler_body, "", 0, state);
    _ = try node_shared.call_method(rt, promise_value, "then", &.{ undefined_value, handler });
    return node_shared.finish_construct(made, undefined_value);
}

//
// The empty handler markPromiseAsHandled gives a promise's then: gives undefined for
// the rejection reason it is called with.
//
pub fn mark_promise_handler_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    _ = rt;
    return undefined_value;
}

//
// aborted(signal, resource): the async function the JavaScript module declared, giving
// a promise for every outcome: a rejection with what the body throws, and otherwise a
// promise adopting the body's result, as an async function's promise does.
//
pub fn aborted_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = node_shared.state_of(call);
    const outer = promise.create_intrinsic_promise(rt);
    if (aborted_inner(rt, state, call)) |value| {
        promise.resolve_promise(rt, outer, value);
    } else |_| {
        const reason = promise.take_exception(rt);
        promise.reject_promise(rt, outer, reason);
    }
    assert(promise.is_promise(outer));
    return outer;
}

//
// Runs the body of aborted: throws ERR_INVALID_ARG_TYPE for an undefined signal,
// validates the signal and the resource, an array or a function counting as the resource
// object, gives undefined when the signal has already aborted, and otherwise gives the
// promise of the global Promise.withResolvers, resolving when the signal aborts through
// its addEventListener with a once option, the resolve function itself as the listener.
//
pub fn aborted_inner(rt: *Runtime, state: Value, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(state));
    assert(value_module.is_object(call.callee));
    const signal = argument(call, 0);
    if (signal == undefined_value) {
        return throw_invalid_arg_type(rt, state, "signal", "AbortSignal", signal);
    }
    const signal_name = node_shared.text_value(rt, "signal");
    _ = try call_module_value(rt, state, "validateAbortSignal", &.{ signal, signal_name });
    const allow_array = try module_value(rt, state, "kValidateObjectAllowArray");
    const flags = try conversions.to_int32(rt, allow_array) | 4;
    const resource_name = node_shared.text_value(rt, "resource");
    const resource_arguments = [_]Value{
        argument(call, 1),
        resource_name,
        value_module.from_number(@floatFromInt(flags)),
    };
    _ = try call_module_value(rt, state, "validateObject", &resource_arguments);
    const aborted = try node_shared.property(rt, signal, "aborted");
    if (conversions.to_boolean(aborted)) {
        return undefined_value;
    }
    const with_resolvers = try global_method(rt, "Promise", "withResolvers");
    const resolvers = try call_global_method(rt, with_resolvers, &.{});
    const promise_value = try node_shared.property(rt, resolvers, "promise");
    const resolve = try node_shared.property(rt, resolvers, "resolve");
    const options = object.create_plain_object(rt);
    node_shared.define_data(rt, options, "once", value_module.true_value, attribute.default_data);
    const event_name = node_shared.text_value(rt, "abort");
    _ = try node_shared.call_method(
        rt,
        signal,
        "addEventListener",
        &.{ event_name, resolve, options },
    );
    assert(promise_value != value_module.empty_value);
    return promise_value;
}

//
// transferableAbortSignal(signal): gives the signal itself when its constructor is the
// global AbortSignal, read for the comparison, or it is an instance of the global
// AbortSignal, read again for the instance check, and otherwise throws
// ERR_INVALID_ARG_TYPE. Node marks the signal for transfer to a worker; jsn has no
// workers, so it is the ordinary signal, as the JavaScript module gave.
//
pub fn transferable_abort_signal_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    assert(object.is_callable(call.callee));
    const state = node_shared.state_of(call);
    const signal = argument(call, 0);
    var constructor = undefined_value;
    if (!value_module.is_nullish(signal)) {
        constructor = try node_shared.property(rt, signal, "constructor");
    }
    const abort_signal = try node_shared.read_global(rt, "AbortSignal");
    var transferable = strictly_equal(rt, constructor, abort_signal);
    if (!transferable) {
        const read_abort_signal = try node_shared.read_global(rt, "AbortSignal");
        transferable = try operators.instance_of(rt, signal, read_abort_signal);
    }
    if (!transferable) {
        return throw_invalid_arg_type(rt, state, "signal", "AbortSignal", signal);
    }
    assert(signal != value_module.empty_value);
    return node_shared.finish_construct(made, signal);
}

//
// transferableAbortController(): gives a new controller from the global
// AbortController, read for the construction. Node marks it for transfer to a worker;
// jsn has no workers, so it is the ordinary controller, as the JavaScript module gave.
//
pub fn transferable_abort_controller_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    assert(value_module.is_object(call.callee));
    const controller_global = try node_shared.read_global(rt, "AbortController");
    const controller = try function.construct(rt, controller_global, &.{}, controller_global);
    assert(controller != value_module.empty_value);
    return node_shared.finish_construct(made, controller);
}

//
// Reads TextEncoder and TextDecoder from globalThis in that order, as the destructuring
// in the JavaScript module read them, and keeps them in the shared state for the exports
// and the default object.
//
pub fn read_text_coders(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    const global_this = try node_shared.read_global(rt, "globalThis");
    const encoder = try node_shared.property(rt, global_this, "TextEncoder");
    set_state_value(rt, state, "TextEncoder", encoder);
    const decoder = try node_shared.property(rt, global_this, "TextDecoder");
    set_state_value(rt, state, "TextDecoder", decoder);
    assert(encoder != value_module.empty_value);
    assert(decoder != value_module.empty_value);
}

//
// The name of the system error the negative code `err` names on this system,
// validating err as getSystemErrorName validates it, or "Unknown system error
// <err>" for a code the table holds no name for. The error constructors
// _errnoException and _exceptionWithHostPort name their code with it.
//
pub fn system_error_name(rt: *Runtime, state: Value, err: Value) Thrown!Value {
    assert(value_module.is_object(state));
    assert(err != value_module.empty_value);
    const number = try validate_system_error(rt, state, err);
    const code: i64 = @intFromFloat(number);
    if (node_uv_errors.find_by_code(code, rt.platform.os)) |entry| {
        return node_shared.text_value(rt, entry.name);
    }
    const prefix = node_shared.text_value(rt, "Unknown system error ");
    return operators.add(rt, prefix, err);
}

//
// Makes node's system error object for _errnoException: an Error whose message is
// the syscall, the error name and, when `original` is truthy, the original text,
// with errno, code and syscall as writable, enumerable, configurable properties
// in that order, as node makes it.
//
pub fn errno_exception(
    rt: *Runtime,
    state: Value,
    err: Value,
    syscall: Value,
    original: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(err != value_module.empty_value);
    const code_name = try system_error_name(rt, state, err);
    var message = try conversions.to_string(rt, syscall);
    message = try string.concat(rt, message, node_shared.text_value(rt, " "));
    message = try string.concat(rt, message, code_name);
    if (conversions.to_boolean(original)) {
        message = try string.concat(rt, message, node_shared.text_value(rt, " "));
        const original_text = try conversions.to_string(rt, original);
        message = try string.concat(rt, message, original_text);
    }
    const error_constructor = try node_shared.read_global(rt, "Error");
    const made = try function.construct(rt, error_constructor, &.{message}, error_constructor);
    assert(value_module.is_object(made));
    try assign_named(rt, made, "errno", err);
    try assign_named(rt, made, "code", code_name);
    try assign_named(rt, made, "syscall", syscall);
    assert(value_module.is_object(made));
    return made;
}

//
// _errnoException(err, syscall, original): node's system error for the negative
// code `err`, as the internal errors module makes it for a failed call.
//
pub fn errno_exception_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    assert(object.is_callable(call.callee));
    const state = node_shared.state_of(call);
    const error_value = try errno_exception(
        rt,
        state,
        argument(call, 0),
        argument(call, 1),
        argument(call, 2),
    );
    assert(value_module.is_object(error_value));
    return node_shared.finish_construct(made, error_value);
}

//
// Makes node's system error object for _exceptionWithHostPort: the errno exception
// whose original text is the address and port, or the address alone, with address
// always assigned, port assigned when it is truthy, and the local address named in
// the message when it is truthy, as node makes it for a failed connection. The
// code property of `err` is read first, as node reads it, so a null or undefined
// err throws for that read before the code is validated.
//
pub fn exception_with_host_port(
    rt: *Runtime,
    state: Value,
    err: Value,
    syscall: Value,
    address: Value,
    port: Value,
    local_address: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(err != value_module.empty_value);
    _ = try node_shared.property(rt, err, "code");
    var details = undefined_value;
    if (conversions.to_boolean(port)) {
        const address_text = try conversions.to_string(rt, address);
        const colon = node_shared.text_value(rt, ":");
        const joined = try string.concat(rt, address_text, colon);
        const port_text = try conversions.to_string(rt, port);
        details = try string.concat(rt, joined, port_text);
    } else {
        if (conversions.to_boolean(address)) {
            details = address;
        }
    }
    const made = try errno_exception(rt, state, err, syscall, details);
    try assign_named(rt, made, "address", address);
    if (conversions.to_boolean(port)) {
        try assign_named(rt, made, "port", port);
    }
    if (conversions.to_boolean(local_address)) {
        const message = try node_shared.property(rt, made, "message");
        var longer = try string.concat(rt, message, node_shared.text_value(rt, " - Local ("));
        const local_text = try conversions.to_string(rt, local_address);
        longer = try string.concat(rt, longer, local_text);
        longer = try string.concat(rt, longer, node_shared.text_value(rt, ")"));
        try assign_named(rt, made, "message", longer);
    }
    assert(value_module.is_object(made));
    return made;
}

//
// _exceptionWithHostPort(err, syscall, address, port, localAddress): node's system
// error for a failed connection to an address and port.
//
pub fn exception_with_host_port_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    assert(object.is_callable(call.callee));
    const state = node_shared.state_of(call);
    const error_value = try exception_with_host_port(
        rt,
        state,
        argument(call, 0),
        argument(call, 1),
        argument(call, 2),
        argument(call, 3),
        argument(call, 4),
    );
    assert(value_module.is_object(error_value));
    return node_shared.finish_construct(made, error_value);
}

//
// setTraceSigInt(enable): records whether a trace is wanted when SIGINT arrives
// and gives undefined, as node gives. jsn keeps no call stack to print, so no
// trace is written when the signal arrives; the flag is recorded in the runtime.
//
pub fn set_trace_sig_int_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    assert(object.is_callable(call.callee));
    rt.trace_sig_int = conversions.to_boolean(argument(call, 0));
    return node_shared.finish_construct(made, undefined_value);
}

//
// getCallSites(frameCount, options): validates the options and the frame count as
// node validates them, the options first, and gives the call sites. jsn keeps no
// source positions for its frames, as console.trace's missing stack records, so
// the array is empty where node gives one object per frame.
//
pub fn get_call_sites_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    assert(object.is_callable(call.callee));
    const state = node_shared.state_of(call);
    var frame_count = argument(call, 0);
    var options = argument(call, 1);
    if (options == undefined_value) {
        if (frame_count == value_module.null_value or node_shared.has_object_type(frame_count)) {
            options = frame_count;
            frame_count = undefined_value;
        }
    }
    if (options == undefined_value) {
        options = object.create_plain_object(rt);
    }
    const options_name = node_shared.text_value(rt, "options");
    _ = try call_module_value(rt, state, "validateObject", &.{ options, options_name });
    const source_map = try node_shared.property(rt, options, "sourceMap");
    if (source_map != undefined_value) {
        const source_map_name = node_shared.text_value(rt, "options.sourceMap");
        _ = try call_module_value(
            rt,
            state,
            "validateBoolean",
            &.{ source_map, source_map_name },
        );
    }
    if (frame_count != undefined_value) {
        const frame_name = node_shared.text_value(rt, "frameCount");
        const arguments = [_]Value{
            frame_count,
            frame_name,
            value_module.from_number(1),
            value_module.from_number(200),
        };
        _ = try call_module_value(rt, state, "validateInteger", &arguments);
    }
    const sites = node_shared.make_array(rt);
    assert(array_module.length_of(sites) == 0);
    return node_shared.finish_construct(made, sites);
}

//
// Makes the default export object with node's keys in the order the object literal in
// the JavaScript module listed them, each a writable, enumerable, configurable data
// property holding the value the shared state holds under that name.
//
pub fn make_default_object(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const default_object = object.create_plain_object(rt);
    const names = [_][]const u8{
        "_errnoException",   "_exceptionWithHostPort",
        "callbackify",       "convertProcessSignalToExitCode",
        "debug",             "debuglog",
        "deprecate",         "format",         "styleText",
        "formatWithOptions", "getCallSites",   "getSystemErrorMap",
        "getSystemErrorName",                  "getSystemErrorMessage",
        "inherits",          "inspect",
        "isDeepStrictEqual", "isPartialDeepStrictEqual",
        "markPromiseAsHandled",                "promisify",
        "stripVTControlCharacters",            "transferableAbortSignal",
        "transferableAbortController",         "aborted",
        "types",             "parseEnv",       "parseArgs",
        "TextDecoder",       "TextEncoder",    "MIMEType",
        "MIMEParams",        "diff",           "debounce",
        "throttle",          "setTraceSigInt",
    };
    for (names) |name| {
        const value = try module_value(rt, state, name);
        assert(value != value_module.empty_value);
        node_shared.define_data(rt, default_object, name, value, attribute.default_data);
    }
    assert(value_module.is_object(default_object));
    return default_object;
}

test {
    _ = @import("node-util.test.zig");
}
