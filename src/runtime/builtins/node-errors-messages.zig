//
// The message functions of node's lib/internal/errors.js (v26.15.0), the functions its E()
// calls pass in place of a message string, translated one by one in the order the file
// defines them, with the helpers they call: determineSpecificType, formatList,
// addNumericalSeparator and inspectWithNoCustomRetry. getMessage in node-errors.zig calls a
// message function with the error being made as `this`, which each function here takes as
// `self`, and the arguments the error's constructor was given.
//
// The primordials the JavaScript calls, such as StringPrototypeEndsWith and ArrayIsArray, are
// the runtime's own operations here, so a program that changes String.prototype or Array does
// not change them, as node's primordials are copies made before a program runs.
//
// Departures, each noted at its place:
// - ERR_REQUIRE_ESM and ERR_TEST_FAILURE call hideInternalStackFrames, which replaces the
//   error's stack with the frames that are not node's. jsn's stacks hold no frames of node's
//   own code, so the call changes nothing and is left out.
// - ERR_REQUIRE_ASYNC_MODULE reads --experimental-print-required-tla, which jsn has no way to
//   set, so it is false, as it is by default in node. Its require stack is read from each
//   module's `parent`, where node reads the module's kFirstModuleParent, which jsn's
//   CommonJS modules keep as their parent. Its top-level await locations, which only node's
//   --experimental-print-required-tla gives, are not passed in jsn.
//

const std = @import("std");
const builtin = @import("builtin");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const function = @import("../function.zig");
const inspect_module = @import("../inspect.zig");
const node_path = @import("node-path.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const operators = @import("../operators.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");
const codes_table = @import("node-errors-codes.zig");

const assert = std.debug.assert;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const attribute = property_table.attribute;
const undefined_value = value_module.undefined_value;
const null_value = value_module.null_value;

//
// What a failed internal assertion throws: the module's ERR_INTERNAL_ASSERTION with the
// message, as lib/internal/assert.js throws it. Set by node-errors.zig, which owns the codes.
//
pub const AssertionThrower = *const fn (rt: *Runtime, module_state: Value, message: Value) Thrown;

//
// Everything a message function needs besides its arguments: the error being made, the
// module's shared state and how to throw a failed assertion.
//
pub const Context = struct {
    //
    // The error being made, `this` in the JavaScript message function.
    //
    self: Value,
    //
    // The shared state of node:internal/errors.
    //
    module_state: Value,
    //
    // Throws ERR_INTERNAL_ASSERTION, for assert() in a message function.
    //
    fail: AssertionThrower,
};

//
// Calls message function `which` with `arguments`, as getMessage's ReflectApply(msg, self,
// args) does, and returns what it returns.
//
pub fn call(rt: *Runtime, context: Context, which: codes_table.MessageFunction, arguments: []const Value) Thrown!Value {
    const a = arguments;
    return switch (which) {
        .access_denied => access_denied(rt, context, a),
        .buffer_out_of_bounds => buffer_out_of_bounds(rt, a),
        .debugger_startup_error => debugger_startup_error(rt, context, a),
        .encoding_invalid_encoded_data => encoding_invalid_encoded_data(rt, context, a),
        .falsy_value_rejection => falsy_value_rejection(rt, context, a),
        .http2_invalid_setting_value => http2_invalid_setting_value(rt, context, a),
        .http2_stream_cancel => http2_stream_cancel(rt, context, a),
        .import_attribute_unsupported => import_attribute_unsupported(rt, a),
        .internal_assertion => internal_assertion(rt, a),
        .invalid_address_family => invalid_address_family(rt, context, a),
        .invalid_arg_type => invalid_arg_type(rt, context, a),
        .invalid_arg_value => invalid_arg_value(rt, a),
        .invalid_char => invalid_char(rt, a),
        .invalid_file_url_path => invalid_file_url_path(rt, context, a),
        .invalid_mime_syntax => invalid_mime_syntax(rt, a),
        .invalid_module_specifier => invalid_module_specifier(rt, a),
        .invalid_package_config => invalid_package_config(rt, a),
        .invalid_package_target => invalid_package_target(rt, context, a),
        .invalid_return_property => invalid_return_property(rt, a, "Expected a valid "),
        .invalid_return_property_value => invalid_return_property(rt, a, "Expected "),
        .invalid_return_value => invalid_return_value(rt, a),
        .invalid_url => invalid_url(rt, context, a),
        .invalid_url_scheme => invalid_url_scheme(rt, context, a),
        .ip_blocked => ip_blocked(rt, a),
        .missing_args => missing_args(rt, context, a),
        .module_not_found => module_not_found(rt, context, a),
        .out_of_range => out_of_range(rt, context, a),
        .package_import_not_defined => package_import_not_defined(rt, a),
        .package_map_external_file => package_map_external_file(rt, a),
        .package_map_invalid => package_map_invalid(rt, a),
        .package_map_key_not_found => package_map_key_not_found(rt, a),
        .package_path_not_exported => package_path_not_exported(rt, a),
        .parse_args_unknown_option => parse_args_unknown_option(rt, a),
        .require_async_module => require_async_module(rt, context, a),
        .require_esm => require_esm(rt, a),
        .require_esm_race_condition => require_esm_race_condition(rt, a),
        .socket_bad_port => socket_bad_port(rt, context, a),
        .test_failure => test_failure(rt, context, a),
        .tls_alpn_callback_invalid_result => tls_alpn_callback_invalid_result(rt, a),
        .tls_cert_altname_invalid => tls_cert_altname_invalid(rt, context, a),
        .unhandled_error => unhandled_error(rt, a),
        .unsupported_dir_import => unsupported_dir_import(rt, context, a),
        .unsupported_esm_url_scheme => unsupported_esm_url_scheme(rt, a),
        .vm_module_link_failure => vm_module_link_failure(rt, context, a),
        .worker_invalid_exec_argv => worker_invalid_exec_argv(rt, a),
        .worker_path => worker_path(rt, a),
    };
}

//
// E('ERR_ACCESS_DENIED', function(msg, permission = '', resource = '')): keeps the
// permission and resource on the error and gives the message as it was passed.
//
pub fn access_denied(rt: *Runtime, context: Context, a: []const Value) Thrown!Value {
    const permission = default_of(at(a, 1), text(rt, ""));
    const resource = default_of(at(a, 2), text(rt, ""));
    try set(rt, context.self, "permission", permission);
    try set(rt, context.self, "resource", resource);
    return at(a, 0);
}

//
// E('ERR_BUFFER_OUT_OF_BOUNDS', (name = undefined) => ...).
//
pub fn buffer_out_of_bounds(rt: *Runtime, a: []const Value) Thrown!Value {
    const name = at(a, 0);
    if (conversions.to_boolean(name)) {
        return join(rt, &.{ text(rt, "\""), try str(rt, name), text(rt, "\" is outside of buffer bounds") });
    }
    return text(rt, "Attempt to access memory outside buffer bounds");
}

//
// E('ERR_DEBUGGER_STARTUP_ERROR', function(message, details = undefined)): copies the
// details onto the error with ObjectAssign.
//
pub fn debugger_startup_error(rt: *Runtime, context: Context, a: []const Value) Thrown!Value {
    const details = at(a, 1);
    if (details != undefined_value) {
        const object_builtins = @import("object.zig");
        _ = try node_shared.call_primordial(rt, &object_builtins.assign, undefined_value, &.{ context.self, details });
    }
    return at(a, 0);
}

//
// E('ERR_ENCODING_INVALID_ENCODED_DATA', function(encoding, ret)).
//
pub fn encoding_invalid_encoded_data(rt: *Runtime, context: Context, a: []const Value) Thrown!Value {
    try set(rt, context.self, "errno", at(a, 1));
    return join(rt, &.{ text(rt, "The encoded data was not valid for encoding "), try str(rt, at(a, 0)) });
}

//
// E('ERR_FALSY_VALUE_REJECTION', function(reason)).
//
pub fn falsy_value_rejection(rt: *Runtime, context: Context, a: []const Value) Thrown!Value {
    try set(rt, context.self, "reason", at(a, 0));
    return text(rt, "Promise was rejected with falsy value");
}

//
// E('ERR_HTTP2_INVALID_SETTING_VALUE', function(name, actual, min = undefined, max = undefined)).
//
pub fn http2_invalid_setting_value(rt: *Runtime, context: Context, a: []const Value) Thrown!Value {
    const actual = at(a, 1);
    try set(rt, context.self, "actual", actual);
    const min = at(a, 2);
    if (min != undefined_value) {
        try set(rt, context.self, "min", min);
        try set(rt, context.self, "max", at(a, 3));
    }
    return join(rt, &.{ text(rt, "Invalid value for setting \""), try str(rt, at(a, 0)), text(rt, "\": "), try str(rt, actual) });
}

//
// E('ERR_HTTP2_STREAM_CANCEL', function(error)): reads the cause's message twice, once for
// its type and once for the text, as the JavaScript does.
//
pub fn http2_stream_cancel(rt: *Runtime, context: Context, a: []const Value) Thrown!Value {
    const cause = at(a, 0);
    var message = text(rt, "The pending stream has been canceled");
    if (conversions.to_boolean(cause)) {
        try set(rt, context.self, "cause", cause);
        const cause_message = try get(rt, cause, "message");
        if (value_module.is_string(cause_message)) {
            const again = try get(rt, cause, "message");
            message = try join(rt, &.{ message, text(rt, " (caused by: "), try str(rt, again), text(rt, ")") });
        }
    }
    return message;
}

//
// E('ERR_IMPORT_ATTRIBUTE_UNSUPPORTED', function error(attribute, value, url = undefined)).
//
pub fn import_attribute_unsupported(rt: *Runtime, a: []const Value) Thrown!Value {
    const url = at(a, 2);
    const head = try join(rt, &.{
        text(rt, "Import attribute \""),
        try str(rt, at(a, 0)),
        text(rt, "\" with value \""),
        try str(rt, at(a, 1)),
        text(rt, "\" is not supported"),
    });
    if (url == undefined_value) {
        return head;
    }
    return join(rt, &.{ head, text(rt, " in "), try str(rt, url) });
}

//
// The text ERR_INTERNAL_ASSERTION puts after the message.
//
pub const internal_assertion_suffix = "This is caused by either a bug in Node.js " ++
    "or incorrect usage of Node.js internals.\n" ++
    "Please open an issue with this stack trace at " ++
    "https://github.com/nodejs/node/issues\n";

//
// E('ERR_INTERNAL_ASSERTION', (message) => ...).
//
pub fn internal_assertion(rt: *Runtime, a: []const Value) Thrown!Value {
    const message = at(a, 0);
    const suffix = text(rt, internal_assertion_suffix);
    if (message == undefined_value) {
        return suffix;
    }
    return join(rt, &.{ try str(rt, message), text(rt, "\n"), suffix });
}

//
// E('ERR_INVALID_ADDRESS_FAMILY', function(addressType, host, port)).
//
pub fn invalid_address_family(rt: *Runtime, context: Context, a: []const Value) Thrown!Value {
    const host = at(a, 1);
    const port = at(a, 2);
    try set(rt, context.self, "host", host);
    try set(rt, context.self, "port", port);
    return join(rt, &.{
        text(rt, "Invalid address family: "),
        try str(rt, at(a, 0)),
        text(rt, " "),
        try str(rt, host),
        text(rt, ":"),
        try str(rt, port),
    });
}

//
// The kTypes list of the module: the names ERR_INVALID_ARG_TYPE writes as "of type".
//
pub const k_types = [_][]const u8{ "string", "function", "number", "object", "Function", "Object", "boolean", "bigint", "symbol" };

//
// E('ERR_INVALID_ARG_TYPE', (name, expected, actual) => ...).
//
pub fn invalid_arg_type(rt: *Runtime, context: Context, a: []const Value) Thrown!Value {
    const name = at(a, 0);
    var expected = at(a, 1);
    const actual = at(a, 2);
    try check(rt, context, value_module.is_string(name), "'name' must be a string");
    if (!try object.is_array_or_throw(rt, expected)) {
        expected = try array_of(rt, &.{expected});
    }
    var message = text(rt, "The ");
    if (ends_with(rt, name, " argument")) {
        message = try join(rt, &.{ message, name, text(rt, " ") });
    } else {
        const kind = if (includes(rt, name, '.')) "property" else "argument";
        message = try join(rt, &.{ message, text(rt, "\""), name, text(rt, "\" "), text(rt, kind), text(rt, " ") });
    }
    message = try join(rt, &.{ message, text(rt, "must be ") });
    const types = node_shared.make_array(rt);
    const instances = node_shared.make_array(rt);
    const other = node_shared.make_array(rt);
    // for (const value of expected): the array iterator reads the length and each element in
    // turn.
    var index: u64 = 0;
    while (index < try length_of(rt, expected)) : (index += 1) {
        const value = try node_shared.array_at(rt, expected, index);
        try check(rt, context, value_module.is_string(value), "All expected entries have to be of type string");
        if (in_types(rt, value)) {
            _ = try node_shared.array_push(rt, types, try lower_case(rt, value));
        } else if (is_class_name(rt, value)) {
            _ = try node_shared.array_push(rt, instances, value);
        } else {
            try check(rt, context, !string.equals_latin1(rt, value, "object"), "The value \"object\" should be written as \"Object\"");
            _ = try node_shared.array_push(rt, other, value);
        }
    }
    if (try length_of(rt, instances) > 0) {
        const position = try index_of_text(rt, types, "object");
        if (position) |found| {
            _ = try node_shared.array_remove_at(rt, types, found);
            _ = try node_shared.array_push(rt, instances, text(rt, "Object"));
        }
    }
    const type_count = try length_of(rt, types);
    const instance_count = try length_of(rt, instances);
    const other_count = try length_of(rt, other);
    if (type_count > 0) {
        const lead = if (type_count > 1) "one of type" else "of type";
        message = try join(rt, &.{ message, text(rt, lead), text(rt, " "), try format_list(rt, types, text(rt, "or")) });
        if (instance_count > 0 or other_count > 0) {
            message = try join(rt, &.{ message, text(rt, " or ") });
        }
    }
    if (instance_count > 0) {
        message = try join(rt, &.{ message, text(rt, "an instance of "), try format_list(rt, instances, text(rt, "or")) });
        if (other_count > 0) {
            message = try join(rt, &.{ message, text(rt, " or ") });
        }
    }
    if (other_count > 0) {
        if (other_count > 1) {
            message = try join(rt, &.{ message, text(rt, "one of "), try format_list(rt, other, text(rt, "or")) });
        } else {
            const first = try node_shared.array_at(rt, other, 0);
            if (!string.equals(rt, try lower_case(rt, first), first)) {
                message = try join(rt, &.{ message, text(rt, "an ") });
            }
            message = try join(rt, &.{ message, try str(rt, first) });
        }
    }
    return join(rt, &.{ message, text(rt, ". Received "), try determine_specific_type(rt, actual) });
}

//
// E('ERR_INVALID_ARG_VALUE', (name, value, reason = 'is invalid') => ...).
//
pub fn invalid_arg_value(rt: *Runtime, a: []const Value) Thrown!Value {
    const name = at(a, 0);
    const reason = default_of(at(a, 2), text(rt, "is invalid"));
    var inspected = try inspect(rt, at(a, 1), .default);
    if (string.length_of(inspected) > 128) {
        inspected = try join(rt, &.{ string.substring(rt, inspected, 0, 128), text(rt, "...") });
    }
    const name_text = try coerced_text(rt, name);
    const kind = if (includes(rt, name_text, '.')) "property" else "argument";
    return join(rt, &.{
        text(rt, "The "),
        text(rt, kind),
        text(rt, " '"),
        try str(rt, name),
        text(rt, "' "),
        try str(rt, reason),
        text(rt, ". Received "),
        inspected,
    });
}

//
// E('ERR_INVALID_CHAR', (name, field = undefined) => ...).
//
pub fn invalid_char(rt: *Runtime, a: []const Value) Thrown!Value {
    var message = try join(rt, &.{ text(rt, "Invalid character in "), try str(rt, at(a, 0)) });
    const field = at(a, 1);
    if (field != undefined_value) {
        message = try join(rt, &.{ message, text(rt, " [\""), try str(rt, field), text(rt, "\"]") });
    }
    return message;
}

//
// E('ERR_INVALID_FILE_URL_PATH', function(reason, input)).
//
pub fn invalid_file_url_path(rt: *Runtime, context: Context, a: []const Value) Thrown!Value {
    try set(rt, context.self, "input", at(a, 1));
    return join(rt, &.{ text(rt, "File URL path "), try str(rt, at(a, 0)) });
}

//
// E('ERR_INVALID_MIME_SYNTAX', (production, str, invalidIndex) => ...).
//
pub fn invalid_mime_syntax(rt: *Runtime, a: []const Value) Thrown!Value {
    const invalid_index = at(a, 2);
    var tail = text(rt, "");
    if (!operators.strictly_equal(rt, invalid_index, value_module.from_number(-1))) {
        tail = try join(rt, &.{ text(rt, " at "), try str(rt, invalid_index) });
    }
    const head = try join(rt, &.{
        text(rt, "The MIME syntax for a "),
        try str(rt, at(a, 0)),
        text(rt, " in \""),
        try str(rt, at(a, 1)),
        text(rt, "\" is invalid"),
    });
    return join(rt, &.{ head, tail });
}

//
// E('ERR_INVALID_MODULE_SPECIFIER', (request, reason, base = undefined) => ...).
//
pub fn invalid_module_specifier(rt: *Runtime, a: []const Value) Thrown!Value {
    const base = at(a, 2);
    return join(rt, &.{
        text(rt, "Invalid module \""),
        try str(rt, at(a, 0)),
        text(rt, "\" "),
        try str(rt, at(a, 1)),
        try when(rt, base, " imported from ", ""),
    });
}

//
// E('ERR_INVALID_PACKAGE_CONFIG', (path, base, message) => ...).
//
pub fn invalid_package_config(rt: *Runtime, a: []const Value) Thrown!Value {
    return join(rt, &.{
        text(rt, "Invalid package config "),
        try str(rt, at(a, 0)),
        try when(rt, at(a, 1), " while importing ", ""),
        try when(rt, at(a, 2), ". ", ""),
    });
}

//
// E('ERR_INVALID_PACKAGE_TARGET', (pkgPath, key, target, isImport = false, base = undefined) => ...).
//
pub fn invalid_package_target(rt: *Runtime, context: Context, a: []const Value) Thrown!Value {
    const package_path = at(a, 0);
    const key = at(a, 1);
    const target = at(a, 2);
    const is_import = default_of(at(a, 3), value_module.false_value);
    const base = at(a, 4);
    // const relError = typeof target === 'string' && !isImport && target.length &&
    //   !StringPrototypeStartsWith(target, './');
    var rel_error = false;
    if (value_module.is_string(target) and !conversions.to_boolean(is_import)) {
        if (string.length_of(target) > 0) {
            rel_error = !starts_with(rt, target, "./");
        }
    }
    const rel_text = if (rel_error) "; targets must start with \"./\"" else "";
    const base_text = try when(rt, base, " imported from ", "");
    if (value_module.is_string(key) and string.equals_latin1(rt, key, ".")) {
        try check(rt, context, is_import == value_module.false_value, "");
        return join(rt, &.{
            text(rt, "Invalid \"exports\" main target "),
            try str(rt, try json_stringify(rt, target)),
            text(rt, " defined in the package config "),
            try str(rt, package_path),
            text(rt, "package.json"),
            base_text,
            text(rt, rel_text),
        });
    }
    const kind = if (conversions.to_boolean(is_import)) "imports" else "exports";
    return join(rt, &.{
        text(rt, "Invalid \""),
        text(rt, kind),
        text(rt, "\" target "),
        try str(rt, try json_stringify(rt, target)),
        text(rt, " defined for '"),
        try str(rt, key),
        text(rt, "' in the package config "),
        try str(rt, package_path),
        text(rt, "package.json"),
        base_text,
        text(rt, rel_text),
    });
}

//
// E('ERR_INVALID_RETURN_PROPERTY', (input, name, prop, value) => ...) and
// ERR_INVALID_RETURN_PROPERTY_VALUE, which differ only in their opening words.
//
pub fn invalid_return_property(rt: *Runtime, a: []const Value, opening: []const u8) Thrown!Value {
    return join(rt, &.{
        text(rt, opening),
        try str(rt, at(a, 0)),
        text(rt, " to be returned for the \""),
        try str(rt, at(a, 2)),
        text(rt, "\" from the \""),
        try str(rt, at(a, 1)),
        text(rt, "\" hook but got "),
        try determine_specific_type(rt, at(a, 3)),
        text(rt, "."),
    });
}

//
// E('ERR_INVALID_RETURN_VALUE', (input, name, value) => ...).
//
pub fn invalid_return_value(rt: *Runtime, a: []const Value) Thrown!Value {
    const kind = try determine_specific_type(rt, at(a, 2));
    return join(rt, &.{
        text(rt, "Expected "),
        try str(rt, at(a, 0)),
        text(rt, " to be returned from the \""),
        try str(rt, at(a, 1)),
        text(rt, "\" function but got "),
        kind,
        text(rt, "."),
    });
}

//
// E('ERR_INVALID_URL', function(input, base = null)): keeps the input, and the base when it
// is neither null nor undefined, and leaves the URL out of the message.
//
pub fn invalid_url(rt: *Runtime, context: Context, a: []const Value) Thrown!Value {
    try set(rt, context.self, "input", at(a, 0));
    const base = default_of(at(a, 1), null_value);
    if (base != null_value and base != undefined_value) {
        try set(rt, context.self, "base", base);
    }
    return text(rt, "Invalid URL");
}

//
// E('ERR_INVALID_URL_SCHEME', (expected) => ...).
//
pub fn invalid_url_scheme(rt: *Runtime, context: Context, a: []const Value) Thrown!Value {
    var expected = at(a, 0);
    if (value_module.is_string(expected)) {
        expected = try array_of(rt, &.{expected});
    }
    const length = try get(rt, expected, "length");
    try check(rt, context, try operators.compare(rt, .less_equal, length, value_module.from_number(2)), "");
    const two = operators.strictly_equal(rt, try get(rt, expected, "length"), value_module.from_number(2));
    const result = if (two)
        try join(rt, &.{ text(rt, "one of scheme "), try str(rt, try get(rt, expected, "0")), text(rt, " or "), try str(rt, try get(rt, expected, "1")) })
    else
        try join(rt, &.{ text(rt, "of scheme "), try str(rt, try get(rt, expected, "0")) });
    return join(rt, &.{ text(rt, "The URL must be "), result });
}

//
// E('ERR_IP_BLOCKED', function(ip)).
//
pub fn ip_blocked(rt: *Runtime, a: []const Value) Thrown!Value {
    return join(rt, &.{ text(rt, "IP("), try str(rt, at(a, 0)), text(rt, ") is blocked by net.BlockList") });
}

//
// E('ERR_MISSING_ARGS', (...args) => ...): each name quoted, a list of names joined with
// " or ", and the whole joined with formatList.
//
pub fn missing_args(rt: *Runtime, context: Context, a: []const Value) Thrown!Value {
    try check(rt, context, a.len > 0, "At least one arg needs to be specified");
    const wrapped = node_shared.make_array(rt);
    for (a) |name| {
        if (try object.is_array_or_throw(rt, name)) {
            // ArrayPrototypeJoin(ArrayPrototypeMap(a, wrap), ' or '): map keeps a hole as a
            // hole, which join writes as nothing.
            const mapped = node_shared.make_array(rt);
            const count = try length_of(rt, name);
            var index: u64 = 0;
            while (index < count) : (index += 1) {
                const key = object.key_from_number(rt, @floatFromInt(index));
                if (try object.has_property(rt, name, key)) {
                    const element = try object.get_property(rt, name, key);
                    try node_shared.array_set(rt, mapped, index, try quote(rt, element));
                } else {
                    try node_shared.set_property(rt, mapped, "length", value_module.from_number(@floatFromInt(index + 1)));
                }
            }
            _ = try node_shared.array_push(rt, wrapped, try join_array(rt, mapped, " or "));
        } else {
            _ = try node_shared.array_push(rt, wrapped, try quote(rt, name));
        }
    }
    const plural = if (a.len > 1) "s" else "";
    const message = try join(rt, &.{ text(rt, "The "), try format_list(rt, wrapped, text(rt, "and")), text(rt, " argument"), text(rt, plural) });
    return join(rt, &.{ message, text(rt, " must be specified") });
}

//
// The wrap of ERR_MISSING_ARGS: `"${a}"`.
//
pub fn quote(rt: *Runtime, value: Value) Thrown!Value {
    return join(rt, &.{ text(rt, "\""), try str(rt, value), text(rt, "\"") });
}

//
// E('ERR_MODULE_NOT_FOUND', function(path, base, exactUrl)): keeps the exact URL as the
// error's own url, as setOwnProperty defines it, when it is truthy.
//
pub fn module_not_found(rt: *Runtime, context: Context, a: []const Value) Thrown!Value {
    const exact_url = at(a, 2);
    if (conversions.to_boolean(exact_url)) {
        try set_own_property(rt, context.self, "url", try str(rt, exact_url));
    }
    const kind = if (conversions.to_boolean(exact_url)) "module" else "package";
    return join(rt, &.{
        text(rt, "Cannot find "),
        text(rt, kind),
        text(rt, " '"),
        try str(rt, at(a, 0)),
        text(rt, "' imported from "),
        try str(rt, at(a, 1)),
    });
}

//
// E('ERR_OUT_OF_RANGE', (str, range, input, replaceDefaultBoolean = false) => ...).
//
pub fn out_of_range(rt: *Runtime, context: Context, a: []const Value) Thrown!Value {
    const name = at(a, 0);
    const range = at(a, 1);
    const input = at(a, 2);
    const replace_default = default_of(at(a, 3), value_module.false_value);
    try check(rt, context, conversions.to_boolean(range), "Missing \"range\" argument");
    var message = if (conversions.to_boolean(replace_default))
        name
    else
        try join(rt, &.{ text(rt, "The value of \""), try str(rt, name), text(rt, "\" is out of range.") });
    var received = undefined_value;
    if (is_integer(input) and @abs(value_module.to_number_unchecked(input)) > 4294967296.0) {
        received = try add_numerical_separator(rt, try conversions.to_string(rt, input));
    } else if (value_module.is_bigint(input)) {
        received = try conversions.to_string(rt, input);
        const bigint = @import("../bigint.zig");
        const above = bigint.compare_with_number(input, 4294967296.0);
        const below = bigint.compare_with_number(input, -4294967296.0);
        const large = (above != null and above.? == .gt) or (below != null and below.? == .lt);
        if (large) {
            received = try add_numerical_separator(rt, received);
        }
        received = try join(rt, &.{ received, text(rt, "n") });
    } else {
        received = try inspect(rt, input, .default);
    }
    // msg += ...: the + of a string converts the other side with ToPrimitive, then ToString.
    message = try plus_text(rt, message);
    return join(rt, &.{ message, text(rt, " It must be "), try str(rt, range), text(rt, ". Received "), received });
}

//
// E('ERR_PACKAGE_IMPORT_NOT_DEFINED', (specifier, packagePath, base) => ...).
//
pub fn package_import_not_defined(rt: *Runtime, a: []const Value) Thrown!Value {
    const package_path = at(a, 1);
    var in_package = text(rt, "");
    if (conversions.to_boolean(package_path)) {
        in_package = try join(rt, &.{ text(rt, " in package "), try str(rt, package_path), text(rt, "package.json") });
    }
    return join(rt, &.{
        text(rt, "Package import specifier \""),
        try str(rt, at(a, 0)),
        text(rt, "\" is not defined"),
        in_package,
        text(rt, " imported from "),
        try str(rt, at(a, 2)),
    });
}

//
// E('ERR_PACKAGE_MAP_EXTERNAL_FILE', (specifier, parentPath, configPath) => ...).
//
pub fn package_map_external_file(rt: *Runtime, a: []const Value) Thrown!Value {
    return join(rt, &.{
        text(rt, "Cannot resolve \""),
        try str(rt, at(a, 0)),
        text(rt, "\" from \""),
        try str(rt, at(a, 1)),
        text(rt, "\": file is not within any package defined in "),
        try str(rt, at(a, 2)),
    });
}

//
// E('ERR_PACKAGE_MAP_INVALID', (configPath, reason) => ...).
//
pub fn package_map_invalid(rt: *Runtime, a: []const Value) Thrown!Value {
    return join(rt, &.{ text(rt, "Invalid package-map.json at \""), try str(rt, at(a, 0)), text(rt, "\": "), try str(rt, at(a, 1)) });
}

//
// E('ERR_PACKAGE_MAP_KEY_NOT_FOUND', (key, configPath) => ...).
//
pub fn package_map_key_not_found(rt: *Runtime, a: []const Value) Thrown!Value {
    return join(rt, &.{
        text(rt, "Package key \""),
        try str(rt, at(a, 0)),
        text(rt, "\" referenced in dependencies but not defined in "),
        try str(rt, at(a, 1)),
    });
}

//
// E('ERR_PACKAGE_PATH_NOT_EXPORTED', (pkgPath, subpath, base = undefined) => ...).
//
pub fn package_path_not_exported(rt: *Runtime, a: []const Value) Thrown!Value {
    const package_path = at(a, 0);
    const subpath = at(a, 1);
    const base_text = try when(rt, at(a, 2), " imported from ", "");
    if (value_module.is_string(subpath) and string.equals_latin1(rt, subpath, ".")) {
        return join(rt, &.{ text(rt, "No \"exports\" main defined in "), try str(rt, package_path), text(rt, "package.json"), base_text });
    }
    return join(rt, &.{
        text(rt, "Package subpath '"),
        try str(rt, subpath),
        text(rt, "' is not defined by \"exports\" in "),
        try str(rt, package_path),
        text(rt, "package.json"),
        base_text,
    });
}

//
// E('ERR_PARSE_ARGS_UNKNOWN_OPTION', (option, allowPositionals) => ...).
//
pub fn parse_args_unknown_option(rt: *Runtime, a: []const Value) Thrown!Value {
    const option = at(a, 0);
    var suggestion = text(rt, "");
    if (conversions.to_boolean(at(a, 1))) {
        suggestion = try join(rt, &.{
            text(rt, ". To specify a positional argument starting with a '-', place it at the end of the command after '--', as in '-- "),
            try str(rt, try json_stringify(rt, option)),
        });
    }
    return join(rt, &.{ text(rt, "Unknown option '"), try str(rt, option), text(rt, "'"), suggestion });
}

//
// E('ERR_REQUIRE_ASYNC_MODULE', function(filename, parent, locations)). See the header for
// what jsn has of the options and module fields it reads.
//
pub fn require_async_module(rt: *Runtime, context: Context, a: []const Value) Thrown!Value {
    const filename = at(a, 0);
    const parent = at(a, 1);
    var message = text(rt, "require() cannot be used on an ESM graph with top-level await. Use import() instead.");
    // !getOptionValue('--experimental-print-required-tla'), which jsn cannot set.
    message = try join(rt, &.{ message, text(rt, " To see where the top-level await comes from, use --experimental-print-required-tla.") });
    if (conversions.to_boolean(filename)) {
        message = try join(rt, &.{ message, text(rt, "\nRequired module: "), try str(rt, filename) });
    }
    if (conversions.to_boolean(parent)) {
        // getRequireStack(parent) of lib/internal/modules/helpers.js.
        const require_stack = node_shared.make_array(rt);
        var cursor = parent;
        while (conversions.to_boolean(cursor)) {
            var name = try get(rt, cursor, "filename");
            if (!conversions.to_boolean(name)) {
                name = try get(rt, cursor, "id");
            }
            _ = try node_shared.array_push(rt, require_stack, name);
            cursor = try get(rt, cursor, "parent");
        }
        if (try length_of(rt, require_stack) > 0) {
            message = try join(rt, &.{ message, text(rt, "\nRequire stack:\n- "), try join_array(rt, require_stack, "\n- ") });
        }
        try define_hidden(rt, context.self, "requireStack", require_stack);
    }
    return message;
}

//
// E('ERR_REQUIRE_ESM', function(filename, hasEsmSyntax, parentPath = null, packageJsonPath = null)).
// See the header for hideInternalStackFrames.
//
pub fn require_esm(rt: *Runtime, a: []const Value) Thrown!Value {
    const filename = at(a, 0);
    const has_esm_syntax = at(a, 1);
    const parent_path = default_of(at(a, 2), null_value);
    const package_json_path = default_of(at(a, 3), null_value);
    var message = try join(rt, &.{
        text(rt, "require() of ES Module "),
        try str(rt, filename),
        try when(rt, parent_path, " from ", ""),
        text(rt, " not supported."),
    });
    if (!conversions.to_boolean(package_json_path)) {
        if (ends_with(rt, try coerced_text(rt, filename), ".mjs")) {
            message = try join(rt, &.{
                message,
                text(rt, "\nInstead change the require of "),
                try str(rt, filename),
                text(rt, " to a dynamic import() which is available in all CommonJS modules."),
            });
        }
        return message;
    }
    var basename = try path_basename(rt, filename);
    if (conversions.to_boolean(parent_path)) {
        if (string.equals(rt, basename, try path_basename(rt, parent_path))) {
            basename = filename;
        }
    }
    if (conversions.to_boolean(has_esm_syntax)) {
        return join(rt, &.{
            message,
            text(rt, "\nInstead change the require of "),
            try str(rt, basename),
            text(rt, " in "),
            try str(rt, parent_path),
            text(rt, " to a dynamic import() which is available in all CommonJS modules."),
        });
    }
    return join(rt, &.{
        message,
        text(rt, "\n"),
        try str(rt, basename),
        text(rt, " is treated as an ES module file as it is a .js file whose nearest parent package.json contains \"type\": \"module\" which declares all .js files in that package scope as ES modules.\nInstead either rename "),
        try str(rt, basename),
        text(rt, " to end in .cjs, change the requiring code to use dynamic import() which is available in all CommonJS modules, or change \"type\": \"module\" to \"type\": \"commonjs\" in "),
        try str(rt, package_json_path),
        text(rt, " to treat all .js files as CommonJS (using .mjs for all ES modules instead).\n"),
    });
}

//
// path.basename of `path`, as require('path').basename gives it for the platform jsn runs on.
//
pub fn path_basename(rt: *Runtime, path: Value) Thrown!Value {
    try node_path.validate_string(rt, path, "path");
    const gpa = runtime_state.system_allocator(rt);
    const units = try node_path.units_of_value(rt, path);
    defer gpa.free(units);
    const windows = builtin.os.tag == .windows;
    const base = try node_path.basename_units(rt, units, null, windows);
    defer gpa.free(base);
    return node_path.value_of_units(rt, base);
}

//
// E('ERR_REQUIRE_ESM_RACE_CONDITION', (filename, parentFilename, isForAsyncLoaderHookWorker) => ...).
//
pub fn require_esm_race_condition(rt: *Runtime, a: []const Value) Thrown!Value {
    const parent = at(a, 1);
    var from = text(rt, " ");
    if (conversions.to_boolean(parent)) {
        from = try join(rt, &.{ try str(rt, parent), text(rt, " in ") });
    }
    const thread = if (conversions.to_boolean(at(a, 2))) "loader hook worker thread" else "non-loader-hook thread";
    return join(rt, &.{
        text(rt, "Cannot require() ES Module "),
        try str(rt, at(a, 0)),
        text(rt, " because it is not yet fully loaded.\nThis may be caused by a race condition if the module is simultaneously dynamically import()-ed via Promise.all().\nTry await-ing the import() sequentially in a loop instead.\n (From "),
        from,
        text(rt, thread),
        text(rt, ")"),
    });
}

//
// E('ERR_SOCKET_BAD_PORT', (name, port, allowZero = true) => ...).
//
pub fn socket_bad_port(rt: *Runtime, context: Context, a: []const Value) Thrown!Value {
    const allow_zero = default_of(at(a, 2), value_module.true_value);
    try check(rt, context, value_module.is_boolean(allow_zero), "The 'allowZero' argument must be of type boolean.");
    const operator = if (conversions.to_boolean(allow_zero)) ">=" else ">";
    return join(rt, &.{
        try str(rt, at(a, 0)),
        text(rt, " should be "),
        text(rt, operator),
        text(rt, " 0 and < 65536. Received "),
        try determine_specific_type(rt, at(a, 1)),
        text(rt, "."),
    });
}

//
// E('ERR_TEST_FAILURE', function(error, failureType)). See the header for
// hideInternalStackFrames.
//
pub fn test_failure(rt: *Runtime, context: Context, a: []const Value) Thrown!Value {
    const failure = at(a, 0);
    const failure_type = at(a, 1);
    try check(rt, context, value_module.is_string(failure_type) or value_module.is_symbol(failure_type), "The 'failureType' argument must be of type string or symbol.");
    // let msg = error?.message ?? error;
    var message = failure;
    if (failure != null_value and failure != undefined_value) {
        const read = try get(rt, failure, "message");
        if (read != null_value and read != undefined_value) {
            message = read;
        }
    }
    if (!value_module.is_string(message)) {
        message = try inspect_with_no_custom_retry(rt, message);
    }
    try set(rt, context.self, "failureType", failure_type);
    try set(rt, context.self, "cause", failure);
    return message;
}

//
// E('ERR_TLS_ALPN_CALLBACK_INVALID_RESULT', (value, protocols) => ...): calls the protocols'
// own join, as the JavaScript does.
//
pub fn tls_alpn_callback_invalid_result(rt: *Runtime, a: []const Value) Thrown!Value {
    const value = try str(rt, at(a, 0));
    const joined = try node_shared.call_method(rt, at(a, 1), "join", &.{text(rt, ", ")});
    return join(rt, &.{
        text(rt, "ALPN callback returned a value ("),
        value,
        text(rt, ") that did not match any of the client's offered protocols ("),
        try str(rt, joined),
        text(rt, ")"),
    });
}

//
// E('ERR_TLS_CERT_ALTNAME_INVALID', function(reason, host, cert)).
//
pub fn tls_cert_altname_invalid(rt: *Runtime, context: Context, a: []const Value) Thrown!Value {
    const reason = at(a, 0);
    try set(rt, context.self, "reason", reason);
    try set(rt, context.self, "host", at(a, 1));
    try set(rt, context.self, "cert", at(a, 2));
    return join(rt, &.{ text(rt, "Hostname/IP does not match certificate's altnames: "), try str(rt, reason) });
}

//
// E('ERR_UNHANDLED_ERROR', (err = undefined) => ...).
//
pub fn unhandled_error(rt: *Runtime, a: []const Value) Thrown!Value {
    const err = at(a, 0);
    const message = text(rt, "Unhandled error.");
    if (err == undefined_value) {
        return message;
    }
    return join(rt, &.{ message, text(rt, " ("), try str(rt, err), text(rt, ")") });
}

//
// E('ERR_UNSUPPORTED_DIR_IMPORT', function(path, base, exactUrl)): keeps the exact URL as the
// error's own url, as setOwnProperty defines it.
//
pub fn unsupported_dir_import(rt: *Runtime, context: Context, a: []const Value) Thrown!Value {
    try set_own_property(rt, context.self, "url", at(a, 2));
    return join(rt, &.{
        text(rt, "Directory import '"),
        try str(rt, at(a, 0)),
        text(rt, "' is not supported resolving ES modules imported from "),
        try str(rt, at(a, 1)),
    });
}

//
// E('ERR_UNSUPPORTED_ESM_URL_SCHEME', (url, supported) => ...).
//
pub fn unsupported_esm_url_scheme(rt: *Runtime, a: []const Value) Thrown!Value {
    const url = at(a, 0);
    var message = try join(rt, &.{
        text(rt, "Only URLs with a scheme in: "),
        try format_list(rt, at(a, 1), text(rt, "and")),
        text(rt, " are supported by the default ESM loader"),
    });
    if (builtin.os.tag == .windows) {
        const protocol = try get(rt, url, "protocol");
        const length = try get(rt, protocol, "length");
        if (operators.strictly_equal(rt, length, value_module.from_number(2))) {
            message = try join(rt, &.{ message, text(rt, ". On Windows, absolute paths must be valid file:// URLs") });
        }
    }
    return join(rt, &.{ message, text(rt, ". Received protocol '"), try str(rt, try get(rt, url, "protocol")), text(rt, "'") });
}

//
// E('ERR_VM_MODULE_LINK_FAILURE', function(message, cause)).
//
pub fn vm_module_link_failure(rt: *Runtime, context: Context, a: []const Value) Thrown!Value {
    try set(rt, context.self, "cause", at(a, 1));
    return at(a, 0);
}

//
// E('ERR_WORKER_INVALID_EXEC_ARGV', (errors, msg = 'invalid execArgv flags') => ...).
//
pub fn worker_invalid_exec_argv(rt: *Runtime, a: []const Value) Thrown!Value {
    const reason = default_of(at(a, 1), text(rt, "invalid execArgv flags"));
    return join(rt, &.{
        text(rt, "Initiated Worker with "),
        try str(rt, reason),
        text(rt, ": "),
        try join_array(rt, at(a, 0), ", "),
    });
}

//
// E('ERR_WORKER_PATH', (filename) => ...).
//
pub fn worker_path(rt: *Runtime, a: []const Value) Thrown!Value {
    const filename = at(a, 0);
    const filename_text = try coerced_text(rt, filename);
    const file_hint = if (starts_with(rt, filename_text, "file://")) " Wrap file:// URLs with `new URL`." else "";
    const data_hint = if (starts_with(rt, filename_text, "data:text/javascript")) " Wrap data: URLs with `new URL`." else "";
    return join(rt, &.{
        text(rt, "The worker script or module filename must be an absolute path or a relative path starting with './' or '../'."),
        text(rt, file_hint),
        text(rt, data_hint),
        text(rt, " Received \""),
        try str(rt, filename),
        text(rt, "\""),
    });
}

//
// determineSpecificType(value): how a type-mismatch message names the value received.
//
pub fn determine_specific_type(rt: *Runtime, value: Value) Thrown!Value {
    if (value == null_value) {
        return text(rt, "null");
    }
    if (value == undefined_value) {
        return text(rt, "undefined");
    }
    if (value_module.is_bigint(value)) {
        return join(rt, &.{ text(rt, "type bigint ("), try str(rt, value), text(rt, "n)") });
    }
    if (value_module.is_number(value)) {
        const number = value_module.to_number_unchecked(value);
        if (number == 0) {
            return text(rt, if (std.math.signbit(number)) "type number (-0)" else "type number (0)");
        }
        if (std.math.isNan(number)) {
            return text(rt, "type number (NaN)");
        }
        if (number == std.math.inf(f64)) {
            return text(rt, "type number (Infinity)");
        }
        if (number == -std.math.inf(f64)) {
            return text(rt, "type number (-Infinity)");
        }
        return join(rt, &.{ text(rt, "type number ("), try str(rt, value), text(rt, ")") });
    }
    if (value_module.is_boolean(value)) {
        return text(rt, if (value == value_module.true_value) "type boolean (true)" else "type boolean (false)");
    }
    if (value_module.is_symbol(value)) {
        // String(value) gives a symbol's descriptive string, Symbol(description).
        const symbol_builtins = @import("symbol.zig");
        return join(rt, &.{ text(rt, "type symbol ("), try symbol_builtins.symbol_descriptive_string(rt, value), text(rt, ")") });
    }
    if (object.is_callable(value)) {
        return join(rt, &.{ text(rt, "function "), try str(rt, try get(rt, value, "name")) });
    }
    if (value_module.is_object(value)) {
        // const name = value.constructor?.name, read once.
        const constructor = try get(rt, value, "constructor");
        var name = undefined_value;
        if (constructor != null_value and constructor != undefined_value) {
            name = try get(rt, constructor, "name");
        }
        if (value_module.is_string(name) and string.length_of(name) > 0) {
            return join(rt, &.{ text(rt, "an instance of "), name });
        }
        return inspect(rt, value, .depth_minus_one);
    }
    assert(value_module.is_string(value));
    var shown = value;
    if (string.length_of(shown) > 28) {
        shown = try join(rt, &.{ string.substring(rt, shown, 0, 25), text(rt, "...") });
    }
    if (!includes(rt, shown, '\'')) {
        return join(rt, &.{ text(rt, "type string ('"), shown, text(rt, "')") });
    }
    return join(rt, &.{ text(rt, "type string ("), try str(rt, try json_stringify(rt, shown)), text(rt, ")") });
}

//
// formatList(array, type = 'and'): "A", "A and B", "A, B, and C" or, past three, the first
// ones joined with ", " and the last after ", and ".
//
pub fn format_list(rt: *Runtime, list: Value, kind: Value) Thrown!Value {
    const length = try length_of(rt, list);
    switch (length) {
        0 => return text(rt, ""),
        1 => return str(rt, try node_shared.array_at(rt, list, 0)),
        2 => return join(rt, &.{ try str(rt, try node_shared.array_at(rt, list, 0)), text(rt, " "), try str(rt, kind), text(rt, " "), try str(rt, try node_shared.array_at(rt, list, 1)) }),
        3 => return join(rt, &.{
            try str(rt, try node_shared.array_at(rt, list, 0)),
            text(rt, ", "),
            try str(rt, try node_shared.array_at(rt, list, 1)),
            text(rt, ", "),
            try str(rt, kind),
            text(rt, " "),
            try str(rt, try node_shared.array_at(rt, list, 2)),
        }),
        else => {
            const head = node_shared.make_array(rt);
            var index: u64 = 0;
            while (index + 1 < length) : (index += 1) {
                _ = try node_shared.array_push(rt, head, try node_shared.array_at(rt, list, index));
            }
            const last = try node_shared.array_at(rt, list, try length_of(rt, list) - 1);
            return join(rt, &.{ try join_array(rt, head, ", "), text(rt, ", "), try str(rt, kind), text(rt, " "), try str(rt, last) });
        },
    }
}

//
// addNumericalSeparator(val): a _ between each group of three digits, a leading minus kept.
//
pub fn add_numerical_separator(rt: *Runtime, value: Value) Thrown!Value {
    assert(value_module.is_string(value));
    var result = text(rt, "");
    var index = string.length_of(value);
    const units = string.units_of(rt, value);
    const start: u32 = if (index > 0 and string.unit_at(units, 0) == '-') 1 else 0;
    while (index >= start + 4) : (index -= 3) {
        result = try join(rt, &.{ text(rt, "_"), string.substring(rt, value, index - 3, index), result });
    }
    return join(rt, &.{ string.substring(rt, value, 0, index), result });
}

//
// inspectWithNoCustomRetry(obj): inspect, and when that throws, inspect again with
// customInspect off.
//
pub fn inspect_with_no_custom_retry(rt: *Runtime, value: Value) Thrown!Value {
    return inspect(rt, value, .default) catch {
        rt.pending_exception = undefined_value;
        return inspect(rt, value, .no_custom_inspect);
    };
}

//
// The options the module's inspect calls pass.
//
pub const InspectOptions = enum {
    //
    // inspect(value).
    //
    default,
    //
    // inspect(value, { depth: -1 }).
    //
    depth_minus_one,
    //
    // inspect(value, { customInspect: false }).
    //
    no_custom_inspect,
};

//
// Inspects `value` as lib/internal/util/inspect.js's inspect does with `options`.
//
pub fn inspect(rt: *Runtime, value: Value, options: InspectOptions) Thrown!Value {
    const gpa = runtime_state.system_allocator(rt);
    var shown: inspect_module.Text = .empty;
    defer shown.deinit(gpa);
    switch (options) {
        .default => try inspect_module.inspect_with_depth(rt, &shown, value, inspect_module.default_depth),
        .depth_minus_one => {
            const settings = object.create_plain_object(rt);
            node_shared.define_data(rt, settings, "depth", value_module.from_number(-1), attribute.default_data);
            try inspect_module.inspect_with_options(rt, &shown, value, settings);
        },
        .no_custom_inspect => {
            const settings = object.create_plain_object(rt);
            node_shared.define_data(rt, settings, "customInspect", value_module.false_value, attribute.default_data);
            try inspect_module.inspect_with_options(rt, &shown, value, settings);
        },
    }
    return string.string_from_wtf8(rt, shown.items);
}

//
// Throws ERR_INTERNAL_ASSERTION with `message` unless `condition` holds, as assert() of
// lib/internal/assert.js does. An empty message stands for an assert() given none.
//
pub fn check(rt: *Runtime, context: Context, condition: bool, message: []const u8) Thrown!void {
    if (condition) {
        return;
    }
    const given = if (message.len == 0) undefined_value else text(rt, message);
    return context.fail(rt, context.module_state, given);
}

//
// The argument at `index`, or undefined past the end.
//
pub fn at(arguments: []const Value, index: usize) Value {
    if (index < arguments.len) {
        return arguments[index];
    }
    return undefined_value;
}

//
// A default parameter: `fallback` when the argument is undefined.
//
pub fn default_of(given: Value, fallback: Value) Value {
    if (given == undefined_value) {
        return fallback;
    }
    return given;
}

//
// The string of `bytes`, the module's own words.
//
pub fn text(rt: *Runtime, bytes: []const u8) Value {
    return string.string_from_wtf8(rt, bytes);
}

//
// A template substitution: ToString, which throws for a symbol.
//
pub fn str(rt: *Runtime, value: Value) Thrown!Value {
    return conversions.to_string(rt, value);
}

//
// The string a String.prototype method sees as `this`: ToString after RequireObjectCoercible,
// as StringPrototypeIncludes and the others do.
//
pub fn coerced_text(rt: *Runtime, value: Value) Thrown!Value {
    if (value == null_value or value == undefined_value) {
        const errors = @import("../errors.zig");
        return errors.throw_type_error(rt, "String.prototype method called on null or undefined");
    }
    return conversions.to_string(rt, value);
}

//
// The string `message` += turns into: ToPrimitive, then ToString.
//
pub fn plus_text(rt: *Runtime, value: Value) Thrown!Value {
    if (value_module.is_string(value)) {
        return value;
    }
    const primitive = try conversions.to_primitive(rt, value, .default);
    return conversions.to_string(rt, primitive);
}

//
// `${base ? `${lead}${base}` : otherwise}`, the conditional the messages use.
//
pub fn when(rt: *Runtime, value: Value, lead: []const u8, otherwise: []const u8) Thrown!Value {
    if (conversions.to_boolean(value)) {
        return join(rt, &.{ text(rt, lead), try str(rt, value) });
    }
    return text(rt, otherwise);
}

//
// Joins string pieces, as a template literal does.
//
pub fn join(rt: *Runtime, pieces: []const Value) Thrown!Value {
    var joined = text(rt, "");
    for (pieces) |piece| {
        assert(value_module.is_string(piece));
        joined = try string.concat(rt, joined, piece);
    }
    return joined;
}

//
// ArrayPrototypeJoin(list, separator): null and undefined elements give nothing.
//
pub fn join_array(rt: *Runtime, list: Value, separator: []const u8) Thrown!Value {
    const length = try length_of(rt, list);
    var joined = text(rt, "");
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        if (index > 0) {
            joined = try string.concat(rt, joined, text(rt, separator));
        }
        const element = try node_shared.array_at(rt, list, index);
        if (element != null_value and element != undefined_value) {
            joined = try string.concat(rt, joined, try str(rt, element));
        }
    }
    return joined;
}

//
// An array of `values`.
//
pub fn array_of(rt: *Runtime, values: []const Value) Thrown!Value {
    const made = node_shared.make_array(rt);
    for (values) |value| {
        _ = try node_shared.array_push(rt, made, value);
    }
    return made;
}

//
// A list's length, ToLength of its length property.
//
pub fn length_of(rt: *Runtime, list: Value) Thrown!u64 {
    return node_shared.array_length(rt, list);
}

//
// The position of the string `wanted` in `list`, ArrayPrototypeIndexOf's strict equality.
//
pub fn index_of_text(rt: *Runtime, list: Value, wanted: []const u8) Thrown!?u64 {
    const length = try length_of(rt, list);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const element = try node_shared.array_at(rt, list, index);
        if (value_module.is_string(element) and string.equals_latin1(rt, element, wanted)) {
            return index;
        }
    }
    return null;
}

//
// ArrayPrototypeIncludes(kTypes, value).
//
pub fn in_types(rt: *Runtime, value: Value) bool {
    if (!value_module.is_string(value)) {
        return false;
    }
    for (k_types) |name| {
        if (string.equals_latin1(rt, value, name)) {
            return true;
        }
    }
    return false;
}

//
// RegExpPrototypeExec(/^[A-Z][a-zA-Z0-9]*$/, value) !== null for a string value.
//
pub fn is_class_name(rt: *Runtime, value: Value) bool {
    assert(value_module.is_string(value));
    const units = string.units_of(rt, value);
    const length = string.units_length(units);
    if (length == 0) {
        return false;
    }
    const first = string.unit_at(units, 0);
    if (first < 'A' or first > 'Z') {
        return false;
    }
    var index: usize = 1;
    while (index < length) : (index += 1) {
        const unit = string.unit_at(units, index);
        const letter = (unit >= 'A' and unit <= 'Z') or (unit >= 'a' and unit <= 'z');
        if (!letter and !(unit >= '0' and unit <= '9')) {
            return false;
        }
    }
    return true;
}

//
// StringPrototypeToLowerCase of a string.
//
pub fn lower_case(rt: *Runtime, value: Value) Thrown!Value {
    const string_methods = @import("string-methods.zig");
    return node_shared.call_primordial(rt, &string_methods.to_lower_case, value, &.{});
}

//
// StringPrototypeEndsWith of a string and an ASCII suffix.
//
pub fn ends_with(rt: *Runtime, value: Value, suffix: []const u8) bool {
    assert(value_module.is_string(value));
    const units = string.units_of(rt, value);
    const length = string.units_length(units);
    if (length < suffix.len) {
        return false;
    }
    for (suffix, 0..) |byte, offset| {
        if (string.unit_at(units, length - suffix.len + offset) != byte) {
            return false;
        }
    }
    return true;
}

//
// StringPrototypeStartsWith of a string and an ASCII prefix.
//
pub fn starts_with(rt: *Runtime, value: Value, prefix: []const u8) bool {
    assert(value_module.is_string(value));
    const units = string.units_of(rt, value);
    if (string.units_length(units) < prefix.len) {
        return false;
    }
    for (prefix, 0..) |byte, offset| {
        if (string.unit_at(units, offset) != byte) {
            return false;
        }
    }
    return true;
}

//
// StringPrototypeIncludes of a string and one code unit.
//
pub fn includes(rt: *Runtime, value: Value, unit: u16) bool {
    assert(value_module.is_string(value));
    const units = string.units_of(rt, value);
    const length = string.units_length(units);
    var index: usize = 0;
    while (index < length) : (index += 1) {
        if (string.unit_at(units, index) == unit) {
            return true;
        }
    }
    return false;
}

//
// NumberIsInteger(value).
//
pub fn is_integer(value: Value) bool {
    if (!value_module.is_number(value)) {
        return false;
    }
    const number = value_module.to_number_unchecked(value);
    return std.math.isFinite(number) and @trunc(number) == number;
}

//
// JSONStringify(value).
//
pub fn json_stringify(rt: *Runtime, value: Value) Thrown!Value {
    const json = @import("json.zig");
    return node_shared.call_primordial(rt, &json.stringify, undefined_value, &.{value});
}

//
// Reads property `name`.
//
pub fn get(rt: *Runtime, target: Value, name: []const u8) Thrown!Value {
    return node_shared.property(rt, target, name);
}

//
// Assigns property `name`, as `this.name = value` does.
//
pub fn set(rt: *Runtime, target: Value, name: []const u8, value: Value) Thrown!void {
    return node_shared.set_property(rt, target, name, value);
}

//
// setOwnProperty(obj, key, value) of lib/internal/util.js: an enumerable, writable,
// configurable own data property, defined.
//
pub fn set_own_property(rt: *Runtime, target: Value, name: []const u8, value: Value) Thrown!void {
    var descriptor = object.data_descriptor(value, attribute.default_data);
    try object.define_property_or_throw(rt, target, define.key_of(rt, name), &descriptor);
}

//
// ObjectDefineProperty with a non-enumerable, writable, configurable value.
//
pub fn define_hidden(rt: *Runtime, target: Value, name: []const u8, value: Value) Thrown!void {
    var descriptor = object.data_descriptor(value, attribute.writable | attribute.configurable);
    try object.define_property_or_throw(rt, target, define.key_of(rt, name), &descriptor);
}

test {
    _ = @import("node-errors-messages.test.zig");
}
