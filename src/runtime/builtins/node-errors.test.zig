//
// Tests node-errors.zig: the exports of node:internal/errors against a full runtime,
// made through create_errors as evaluate_errors makes them: the coded error classes
// and their messages, describeReceived, genericNodeError, AbortError, the validators,
// the kValidateObject constants and inspect.
//

const std = @import("std");
const array_module = @import("../array.zig");
const bigint = @import("../bigint.zig");
const define = @import("define.zig");
const errors_module = @import("../errors.zig");
const function = @import("../function.zig");
const node_errors = @import("node-errors.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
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
    return object.get_property(rt, target, define.key_of(rt, name));
}

//
// Returns the text of a Latin-1 string value, failing the test when it is not one.
//
fn text_of(rt: *Runtime, value: Value) ![]const u8 {
    try testing.expect(value_module.is_string(value));
    const units = string.units_of(rt, value);
    try testing.expect(units.latin1 != null);
    return units.latin1.?;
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
fn number(value: f64) Value {
    return value_module.from_number(value);
}

//
// Returns the export `name` from the shared state create_errors made.
//
fn export_of(rt: *Runtime, state: Value, name: []const u8) !Value {
    return node_shared.state_get(rt, state, name);
}

//
// Calls `callee` with `arguments`, failing the test when it throws, and returns what
// it returned.
//
fn call_value(rt: *Runtime, callee: Value, arguments: []const Value) !Value {
    const outcome = test_runtime.outcome_of(
        rt,
        function.call(rt, callee, undefined_value, arguments),
    );
    switch (outcome) {
        .value => |value| return value,
        .thrown => return error.TestUnexpectedThrow,
    }
}

//
// Calls `callee` with `arguments`, failing the test when it returns, and returns the
// value it threw.
//
fn call_thrown(rt: *Runtime, callee: Value, arguments: []const Value) !Value {
    const outcome = test_runtime.outcome_of(
        rt,
        function.call(rt, callee, undefined_value, arguments),
    );
    switch (outcome) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| return thrown,
    }
}

//
// Constructs `constructor` with `arguments`, failing the test when it throws, and
// returns the error it made.
//
fn construct_value(rt: *Runtime, constructor: Value, arguments: []const Value) !Value {
    const outcome = test_runtime.outcome_of(
        rt,
        function.construct(rt, constructor, arguments, constructor),
    );
    switch (outcome) {
        .value => |value| return value,
        .thrown => return error.TestUnexpectedThrow,
    }
}

//
// Checks an error value carries the name, code and message given.
//
fn expect_error(
    rt: *Runtime,
    error_value: Value,
    name: []const u8,
    code: []const u8,
    message: []const u8,
) !void {
    try testing.expect(value_module.is_object(error_value));
    try testing.expectEqualStrings(name, try text_of(rt, try property(rt, error_value, "name")));
    try testing.expectEqualStrings(code, try text_of(rt, try property(rt, error_value, "code")));
    const actual = try property(rt, error_value, "message");
    try testing.expectEqualStrings(message, try text_of(rt, actual));
}

//
// Checks constructing the export `name` with `arguments` makes an error with the base
// name, code and message given, whose toString gives "Name [code]: message".
//
fn expect_constructed(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    arguments: []const Value,
    base_name: []const u8,
    code: []const u8,
    message: []const u8,
) !void {
    const constructor = try export_of(rt, state, name);
    const made = try construct_value(rt, constructor, arguments);
    try expect_error(rt, made, base_name, code, message);
    const prototype = try property(rt, constructor, "prototype");
    try testing.expectEqual(prototype, try object.get_prototype_of(rt, made));
    const to_string = try property(rt, prototype, "toString");
    const outcome = test_runtime.outcome_of(rt, function.call(rt, to_string, made, &.{}));
    switch (outcome) {
        .value => |value| {
            var buffer: [512]u8 = undefined;
            const expected = try std.fmt.bufPrint(
                &buffer,
                "{s} [{s}]: {s}",
                .{ base_name, code, message },
            );
            try testing.expectEqualStrings(expected, try text_of(rt, value));
        },
        .thrown => return error.TestUnexpectedThrow,
    }
}

//
// Checks calling the validator export `name` with `arguments` throws an error with
// the name, code and message given.
//
fn expect_validator_throws(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    arguments: []const Value,
    error_name: []const u8,
    code: []const u8,
    message: []const u8,
) !void {
    const validator = try export_of(rt, state, name);
    const thrown = try call_thrown(rt, validator, arguments);
    try expect_error(rt, thrown, error_name, code, message);
}

//
// Checks calling the validator export `name` with `arguments` returns undefined.
//
fn expect_validator_passes(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    arguments: []const Value,
) !void {
    const validator = try export_of(rt, state, name);
    const returned = try call_value(rt, validator, arguments);
    try testing.expectEqual(undefined_value, returned);
}

//
// Returns an array holding `values`.
//
fn array_of(rt: *Runtime, values: []const Value) Value {
    return array_module.create_array_from(rt, values);
}

//
// Returns an object holding `values` under `names`, in order.
//
fn object_with(rt: *Runtime, names: []const []const u8, values: []const Value) Value {
    const made = object.create_plain_object(rt);
    for (names, values) |name, value| {
        node_shared.define_data(rt, made, name, value, 7);
    }
    return made;
}

//
// Returns the descriptor of property `name` of `target`, failing when it has none.
//
fn descriptor_of(rt: *Runtime, target: Value, name: []const u8) !object.PropertyDescriptor {
    var descriptor: object.PropertyDescriptor = .{};
    const found = try object.get_own_property(rt, target, define.key_of(rt, name), &descriptor);
    try testing.expect(found);
    return descriptor;
}

//
// Checks a data descriptor's value and its writable, enumerable and configurable bits.
//
fn expect_data_descriptor(
    descriptor: object.PropertyDescriptor,
    value: Value,
    writable: bool,
    enumerable: bool,
    configurable: bool,
) !void {
    try testing.expect(!object.is_accessor_descriptor(&descriptor));
    try testing.expectEqual(value, descriptor.value);
    const fields = object.descriptor_field;
    try testing.expectEqual(writable, descriptor.fields & fields.writable != 0);
    try testing.expectEqual(enumerable, descriptor.fields & fields.enumerable != 0);
    try testing.expectEqual(configurable, descriptor.fields & fields.configurable != 0);
}

test "the exports are made in the JavaScript module's order with its names and lengths" {
    //
    // Every export is present in file order, the plain functions and classes carry the
    // name and length their declarations gave them, the coded classes extend their
    // base, and the kValidateObject constants hold node's bits.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try node_errors.create_errors(rt);
    const expected_names = [_][]const u8{
        "describeReceived",                    "ERR_INVALID_ARG_TYPE",
        "ERR_OUT_OF_RANGE",                    "ERR_INVALID_ARG_VALUE",
        "ERR_UNHANDLED_ERROR",                 "ERR_MISSING_ARGS",
        "ERR_INVALID_THIS",                    "ERR_ILLEGAL_CONSTRUCTOR",
        "ERR_ENCODING_NOT_SUPPORTED",          "ERR_ENCODING_INVALID_ENCODED_DATA",
        "ERR_FALSY_VALUE_REJECTION",           "ERR_INVALID_MIME_SYNTAX",
        "ERR_PARSE_ARGS_INVALID_OPTION_VALUE", "ERR_PARSE_ARGS_UNEXPECTED_POSITIONAL",
        "ERR_PARSE_ARGS_UNKNOWN_OPTION",       "ERR_THROTTLED",
        "ERR_BUFFER_OUT_OF_BOUNDS",            "ERR_INVALID_BUFFER_SIZE",
        "ERR_INVALID_STATE",                   "genericNodeError",
        "validateBuffer",                      "ERR_UNKNOWN_ENCODING",
        "AbortError",                          "validateNumber",
        "validateInteger",                     "validateString",
        "validateOneOf",                       "validateArray",
        "validateStringArray",                 "validateBooleanArray",
        "validateUnion",                       "validateBoolean",
        "validateFunction",                    "kValidateObjectNone",
        "kValidateObjectAllowNullable",        "kValidateObjectAllowArray",
        "kValidateObjectAllowFunction",        "kValidateObjectAllowObjects",
        "kValidateObjectAllowObjectsAndNull",
        "validateObject",                      "validateAbortSignal",
        "validateThisInternalField",
        "validateUint32",                      "isErrorStackTraceLimitWritable",
        "kEnhanceStackBeforeInspector",
        "ERR_INVALID_RETURN_VALUE",            "ERR_CONSTRUCT_CALL_REQUIRED",
        "ERR_AMBIGUOUS_ARGUMENT",              "ERR_PERFORMANCE_INVALID_TIMESTAMP",
        "ERR_PERFORMANCE_MEASURE_INVALID_OPTIONS", "inspect",
        "ERR_NOT_IN_SINGLE_EXECUTABLE_APPLICATION", "ERR_TRACE_EVENTS_CATEGORY_REQUIRED",
        "ERR_WORKER_MESSAGING_ERRORED",        "ERR_WORKER_MESSAGING_FAILED",
        "ERR_WORKER_MESSAGING_SAME_THREAD",    "ERR_WORKER_MESSAGING_TIMEOUT",
        "ERR_SOCKET_ALREADY_BOUND",            "ERR_SOCKET_BAD_BUFFER_SIZE",
        "ERR_SOCKET_BAD_PORT",                 "ERR_SOCKET_BAD_TYPE",
        "ERR_SOCKET_DGRAM_IS_CONNECTED",       "ERR_SOCKET_DGRAM_NOT_CONNECTED",
        "ERR_SOCKET_DGRAM_NOT_RUNNING",        "ERR_IP_BLOCKED",
        "ERR_INVALID_FD_TYPE",
        "ERR_INVALID_MODULE_SPECIFIER",        "ERR_MODULE_NOT_FOUND",
        "ERR_UNSUPPORTED_DIR_IMPORT",          "ERR_UNSUPPORTED_RESOLVE_REQUEST",
        "ERR_IPC_CHANNEL_CLOSED",              "ERR_IPC_DISCONNECTED",
        "ERR_INVALID_HANDLE_TYPE",
        "ERR_WORKER_NOT_RUNNING",              "ERR_WORKER_PATH",
        "ERR_WORKER_UNSERIALIZABLE_ERROR",     "ERR_WORKER_INIT_FAILED",
        "ERR_WORKER_INVALID_EXEC_ARGV", "ERR_NOT_BUILDING_SNAPSHOT",
        "ERR_BUFFER_TOO_LARGE",                "ERR_TRAILING_JUNK_AFTER_STREAM_END",
        "ERR_BROTLI_INVALID_PARAM",            "ERR_ZSTD_INVALID_PARAM",
        "codes",                               "aggregateTwoErrors",
        "NodeAggregateError",                  "ConnResetException",
        "DNSException",                        "determineSpecificType",
        "ErrnoException",                      "ExceptionWithHostPort",
        "fatalExceptionStackEnhancers",        "formatList",
        "hideStackFrames",                     "isStackOverflowError",
        "kIsNodeError",                        "SystemError",
        "uvErrmapGet",                         "UVException",
        "UVExceptionWithHostPort",
    };
    try testing.expectEqual(expected_names.len, node_errors.export_names.len);
    for (expected_names, node_errors.export_names) |expected, actual| {
        try testing.expectEqualStrings(expected, actual);
        const value = try export_of(rt, state, actual);
        try testing.expect(value != undefined_value);
    }
    // Node's own names and lengths, as `node --expose-internals` shows them: the validators
    // and genericNodeError are hideStackFrames' wrappedFn, whose withoutStackTrace is the
    // function it wraps, an anonymous arrow function for a validator.
    const lengths = [_]struct { name: []const u8, shown: []const u8, length: f64, inner: f64 = -1 }{
        .{ .name = "describeReceived", .shown = "determineSpecificType", .length = 1 },
        .{ .name = "determineSpecificType", .shown = "determineSpecificType", .length = 1 },
        .{ .name = "genericNodeError", .shown = "wrappedFn", .length = 0, .inner = 2 },
        .{ .name = "validateBuffer", .shown = "wrappedFn", .length = 0, .inner = 1 },
        .{ .name = "AbortError", .shown = "AbortError", .length = 0 },
        .{ .name = "validateNumber", .shown = "wrappedFn", .length = 0, .inner = 2 },
        .{ .name = "validateInteger", .shown = "wrappedFn", .length = 0, .inner = 2 },
        .{ .name = "validateString", .shown = "wrappedFn", .length = 0, .inner = 2 },
        .{ .name = "validateOneOf", .shown = "wrappedFn", .length = 0, .inner = 3 },
        .{ .name = "validateArray", .shown = "wrappedFn", .length = 0, .inner = 2 },
        .{ .name = "validateStringArray", .shown = "wrappedFn", .length = 0, .inner = 2 },
        .{ .name = "validateBooleanArray", .shown = "wrappedFn", .length = 0, .inner = 2 },
        .{ .name = "validateUnion", .shown = "validateUnion", .length = 3 },
        .{ .name = "validateBoolean", .shown = "wrappedFn", .length = 0, .inner = 2 },
        .{ .name = "validateFunction", .shown = "wrappedFn", .length = 0, .inner = 2 },
        .{ .name = "validateObject", .shown = "wrappedFn", .length = 0, .inner = 2 },
        .{ .name = "validateAbortSignal", .shown = "wrappedFn", .length = 0, .inner = 2 },
        .{ .name = "validateThisInternalField", .shown = "wrappedFn", .length = 0, .inner = 3 },
        .{ .name = "validateUint32", .shown = "wrappedFn", .length = 0, .inner = 2 },
        .{ .name = "isErrorStackTraceLimitWritable", .shown = "isErrorStackTraceLimitWritable", .length = 0 },
        .{ .name = "inspect", .shown = "inspect", .length = 2 },
        .{ .name = "aggregateTwoErrors", .shown = "aggregateTwoErrors", .length = 2 },
        .{ .name = "NodeAggregateError", .shown = "NodeAggregateError", .length = 2 },
        .{ .name = "ConnResetException", .shown = "ConnResetException", .length = 1 },
        .{ .name = "DNSException", .shown = "DNSException", .length = 3 },
        .{ .name = "ErrnoException", .shown = "ErrnoException", .length = 3 },
        .{ .name = "ExceptionWithHostPort", .shown = "ExceptionWithHostPort", .length = 5 },
        .{ .name = "formatList", .shown = "formatList", .length = 1 },
        .{ .name = "hideStackFrames", .shown = "hideStackFrames", .length = 1 },
        .{ .name = "isStackOverflowError", .shown = "isStackOverflowError", .length = 1 },
        .{ .name = "SystemError", .shown = "SystemError", .length = 2 },
        .{ .name = "uvErrmapGet", .shown = "uvErrmapGet", .length = 1 },
        .{ .name = "UVException", .shown = "UVException", .length = 1 },
        .{ .name = "UVExceptionWithHostPort", .shown = "UVExceptionWithHostPort", .length = 4 },
    };
    for (lengths) |entry| {
        const value = try export_of(rt, state, entry.name);
        const name = try property(rt, value, "name");
        try testing.expectEqualStrings(entry.shown, try text_of(rt, name));
        const length = try property(rt, value, "length");
        try testing.expectEqual(entry.length, value_module.to_number_unchecked(length));
        // aggregateTwoErrors is an arrow function; the others are declarations or classes.
        try testing.expectEqual(!std.mem.eql(u8, entry.name, "aggregateTwoErrors"), object.is_constructor(value));
        if (entry.inner >= 0) {
            const inner = try property(rt, value, "withoutStackTrace");
            try testing.expectEqual(entry.inner, value_module.to_number_unchecked(try property(rt, inner, "length")));
            // An arrow function, or genericNodeError's named function expression.
            const inner_name = try text_of(rt, try property(rt, inner, "name"));
            try testing.expectEqualStrings(if (entry.inner == 2 and std.mem.eql(u8, entry.name, "genericNodeError")) "genericNodeError" else "", inner_name);
        }
    }
    const enhance_key = try export_of(rt, state, "kEnhanceStackBeforeInspector");
    try testing.expect(value_module.is_symbol(enhance_key));
    const shown = try test_runtime.call_value(rt, "Symbol.prototype.toString", enhance_key, &.{});
    try testing.expectEqualStrings("Symbol(kEnhanceStackBeforeInspector)", try text_of(rt, shown));
    const inspect_fn = try export_of(rt, state, "inspect");
    try testing.expect(object.is_constructor(inspect_fn));
    try testing.expect(value_module.is_object(try property(rt, inspect_fn, "prototype")));
    const aggregate_two = try export_of(rt, state, "aggregateTwoErrors");
    try testing.expect(!object.is_constructor(aggregate_two));
    const describe = try export_of(rt, state, "describeReceived");
    try testing.expect(object.is_constructor(describe));
    const constants = [_]struct { name: []const u8, value: f64 }{
        .{ .name = "kValidateObjectNone", .value = 0 },
        .{ .name = "kValidateObjectAllowNullable", .value = 1 },
        .{ .name = "kValidateObjectAllowArray", .value = 2 },
        .{ .name = "kValidateObjectAllowFunction", .value = 4 },
        .{ .name = "kValidateObjectAllowObjects", .value = 6 },
        .{ .name = "kValidateObjectAllowObjectsAndNull", .value = 7 },
    };
    for (constants) |entry| {
        const value = try export_of(rt, state, entry.name);
        try testing.expectEqual(entry.value, value_module.to_number_unchecked(value));
    }
    const type_error = runtime_state.intrinsic(rt, .type_error_constructor);
    const range_error = runtime_state.intrinsic(rt, .range_error_constructor);
    const error_constructor = runtime_state.intrinsic(rt, .error_constructor);
    const bases = [_]struct { name: []const u8, base: Value, base_name: []const u8 }{
        .{ .name = "ERR_INVALID_ARG_TYPE", .base = type_error, .base_name = "TypeError" },
        .{ .name = "ERR_OUT_OF_RANGE", .base = range_error, .base_name = "RangeError" },
        .{ .name = "ERR_UNHANDLED_ERROR", .base = error_constructor, .base_name = "Error" },
        .{ .name = "AbortError", .base = error_constructor, .base_name = "AbortError" },
    };
    for (bases) |entry| {
        const constructor = try export_of(rt, state, entry.name);
        try testing.expectEqual(entry.base, try object.get_prototype_of(rt, constructor));
        const base_prototype = try property(rt, entry.base, "prototype");
        const prototype = try property(rt, constructor, "prototype");
        try testing.expectEqual(base_prototype, try object.get_prototype_of(rt, prototype));
        // makeNodeErrorWithCode's classes are named NodeError, as their class binding is.
        const name = try property(rt, constructor, "name");
        const wanted = if (std.mem.eql(u8, entry.base_name, "AbortError")) "AbortError" else "NodeError";
        try testing.expectEqualStrings(wanted, try text_of(rt, name));
        const length = try property(rt, constructor, "length");
        try testing.expectEqual(@as(f64, 0), value_module.to_number_unchecked(length));
    }
    const invalid_state = try export_of(rt, state, "ERR_INVALID_STATE");
    const type_variant = try property(rt, invalid_state, "TypeError");
    const range_variant = try property(rt, invalid_state, "RangeError");
    try testing.expectEqual(type_error, try object.get_prototype_of(rt, type_variant));
    try testing.expectEqual(range_error, try object.get_prototype_of(rt, range_variant));
    const variant_descriptor = try descriptor_of(rt, invalid_state, "TypeError");
    try expect_data_descriptor(variant_descriptor, type_variant, true, true, true);
}

test "each coded error class builds node's message and carries its code" {
    //
    // Every ERR_ constructor, constructed with sample arguments, gives an error with
    // its base's name, its code as an enumerable assigned property, node's message and
    // the "Name [code]: message" toString.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try node_errors.create_errors(rt);
    try expect_constructed(
        rt,
        state,
        "ERR_INVALID_ARG_TYPE",
        &.{ text(rt, "x"), text(rt, "string"), number(1) },
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        "The \"x\" argument must be of type string. Received type number (1)",
    );
    try expect_constructed(
        rt,
        state,
        "ERR_OUT_OF_RANGE",
        &.{ text(rt, "x"), text(rt, ">= 0"), number(-1) },
        "RangeError",
        "ERR_OUT_OF_RANGE",
        "The value of \"x\" is out of range. It must be >= 0. Received -1",
    );
    try expect_constructed(
        rt,
        state,
        "ERR_INVALID_ARG_VALUE",
        &.{ text(rt, "x"), number(1) },
        "TypeError",
        "ERR_INVALID_ARG_VALUE",
        "The argument 'x' is invalid. Received 1",
    );
    try expect_constructed(
        rt,
        state,
        "ERR_UNHANDLED_ERROR",
        &.{},
        "Error",
        "ERR_UNHANDLED_ERROR",
        "Unhandled error.",
    );
    try expect_constructed(
        rt,
        state,
        "ERR_UNHANDLED_ERROR",
        &.{text(rt, "boom")},
        "Error",
        "ERR_UNHANDLED_ERROR",
        "Unhandled error. (boom)",
    );
    try expect_constructed(
        rt,
        state,
        "ERR_MISSING_ARGS",
        &.{ text(rt, "a"), text(rt, "b"), text(rt, "c") },
        "TypeError",
        "ERR_MISSING_ARGS",
        "The \"a\", \"b\", and \"c\" arguments must be specified",
    );
    try expect_constructed(
        rt,
        state,
        "ERR_INVALID_THIS",
        &.{text(rt, "Foo")},
        "TypeError",
        "ERR_INVALID_THIS",
        "Value of \"this\" must be of type Foo",
    );
    try expect_constructed(
        rt,
        state,
        "ERR_ILLEGAL_CONSTRUCTOR",
        &.{},
        "TypeError",
        "ERR_ILLEGAL_CONSTRUCTOR",
        "Illegal constructor",
    );
    try expect_constructed(
        rt,
        state,
        "ERR_ENCODING_NOT_SUPPORTED",
        &.{text(rt, "utf-99")},
        "RangeError",
        "ERR_ENCODING_NOT_SUPPORTED",
        "The \"utf-99\" encoding is not supported",
    );
    try expect_constructed(
        rt,
        state,
        "ERR_ENCODING_INVALID_ENCODED_DATA",
        &.{ text(rt, "utf8"), number(1) },
        "TypeError",
        "ERR_ENCODING_INVALID_ENCODED_DATA",
        "The encoded data was not valid for encoding utf8",
    );
    try expect_constructed(
        rt,
        state,
        "ERR_FALSY_VALUE_REJECTION",
        &.{value_module.null_value},
        "Error",
        "ERR_FALSY_VALUE_REJECTION",
        "Promise was rejected with falsy value",
    );
    try expect_constructed(
        rt,
        state,
        "ERR_INVALID_MIME_SYNTAX",
        &.{ text(rt, "type"), text(rt, "x/y z"), number(3) },
        "TypeError",
        "ERR_INVALID_MIME_SYNTAX",
        "The MIME syntax for a type in \"x/y z\" is invalid at 3",
    );
    try expect_constructed(
        rt,
        state,
        "ERR_INVALID_MIME_SYNTAX",
        &.{ text(rt, "type"), text(rt, "x"), number(-1) },
        "TypeError",
        "ERR_INVALID_MIME_SYNTAX",
        "The MIME syntax for a type in \"x\" is invalid",
    );
    try expect_constructed(
        rt,
        state,
        "ERR_PARSE_ARGS_INVALID_OPTION_VALUE",
        &.{text(rt, "a message of its own")},
        "TypeError",
        "ERR_PARSE_ARGS_INVALID_OPTION_VALUE",
        "a message of its own",
    );
    try expect_constructed(
        rt,
        state,
        "ERR_PARSE_ARGS_INVALID_OPTION_VALUE",
        &.{number(42)},
        "TypeError",
        "ERR_PARSE_ARGS_INVALID_OPTION_VALUE",
        "42",
    );
    try expect_constructed(
        rt,
        state,
        "ERR_PARSE_ARGS_UNEXPECTED_POSITIONAL",
        &.{text(rt, "foo")},
        "TypeError",
        "ERR_PARSE_ARGS_UNEXPECTED_POSITIONAL",
        "Unexpected argument 'foo'. This command does not take positional arguments",
    );
    try expect_constructed(
        rt,
        state,
        "ERR_PARSE_ARGS_UNKNOWN_OPTION",
        &.{ text(rt, "--foo"), value_module.true_value },
        "TypeError",
        "ERR_PARSE_ARGS_UNKNOWN_OPTION",
        "Unknown option '--foo'. To specify a positional argument starting with a " ++
            "'-', place it at the end of the command after '--', as in '-- \"--foo\"",
    );
    try expect_constructed(
        rt,
        state,
        "ERR_PARSE_ARGS_UNKNOWN_OPTION",
        &.{ text(rt, "--foo"), value_module.false_value },
        "TypeError",
        "ERR_PARSE_ARGS_UNKNOWN_OPTION",
        "Unknown option '--foo'",
    );
    try expect_constructed(
        rt,
        state,
        "ERR_THROTTLED",
        &.{},
        "Error",
        "ERR_THROTTLED",
        "The call was dropped by the throttled function",
    );
    try expect_constructed(
        rt,
        state,
        "ERR_BUFFER_OUT_OF_BOUNDS",
        &.{},
        "RangeError",
        "ERR_BUFFER_OUT_OF_BOUNDS",
        "Attempt to access memory outside buffer bounds",
    );
    try expect_constructed(
        rt,
        state,
        "ERR_BUFFER_OUT_OF_BOUNDS",
        &.{text(rt, "buf")},
        "RangeError",
        "ERR_BUFFER_OUT_OF_BOUNDS",
        "\"buf\" is outside of buffer bounds",
    );
    try expect_constructed(
        rt,
        state,
        "ERR_INVALID_BUFFER_SIZE",
        &.{number(8)},
        "RangeError",
        "ERR_INVALID_BUFFER_SIZE",
        "Buffer size must be a multiple of 8",
    );
    try expect_constructed(
        rt,
        state,
        "ERR_INVALID_STATE",
        &.{text(rt, "bad")},
        "Error",
        "ERR_INVALID_STATE",
        "Invalid state: bad",
    );
    try expect_constructed(
        rt,
        state,
        "ERR_UNKNOWN_ENCODING",
        &.{text(rt, "utf-99")},
        "TypeError",
        "ERR_UNKNOWN_ENCODING",
        "Unknown encoding: utf-99",
    );
    const socket_cases = [_]struct {
        name: []const u8,
        base: []const u8,
        message: []const u8,
    }{
        .{ .name = "ERR_SOCKET_ALREADY_BOUND", .base = "Error", .message = "Socket is already bound" },
        .{
            .name = "ERR_SOCKET_BAD_BUFFER_SIZE",
            .base = "TypeError",
            .message = "Buffer size must be a positive integer",
        },
        .{
            .name = "ERR_SOCKET_BAD_TYPE",
            .base = "TypeError",
            .message = "Bad socket type specified. Valid types are: udp4, udp6",
        },
        .{ .name = "ERR_SOCKET_DGRAM_IS_CONNECTED", .base = "Error", .message = "Already connected" },
        .{ .name = "ERR_SOCKET_DGRAM_NOT_CONNECTED", .base = "Error", .message = "Not connected" },
        .{ .name = "ERR_SOCKET_DGRAM_NOT_RUNNING", .base = "Error", .message = "Not running" },
    };
    for (socket_cases) |entry| {
        try expect_constructed(rt, state, entry.name, &.{}, entry.base, entry.name, entry.message);
    }
    try expect_constructed(
        rt,
        state,
        "ERR_SOCKET_BAD_PORT",
        &.{ text(rt, "Port"), number(70000) },
        "RangeError",
        "ERR_SOCKET_BAD_PORT",
        "Port should be >= 0 and < 65536. Received type number (70000).",
    );
    try expect_constructed(
        rt,
        state,
        "ERR_SOCKET_BAD_PORT",
        &.{ text(rt, "Port"), number(0), value_module.false_value },
        "RangeError",
        "ERR_SOCKET_BAD_PORT",
        "Port should be > 0 and < 65536. Received type number (0).",
    );
    try expect_constructed(
        rt,
        state,
        "ERR_IP_BLOCKED",
        &.{text(rt, "127.0.0.1")},
        "Error",
        "ERR_IP_BLOCKED",
        "IP(127.0.0.1) is blocked by net.BlockList",
    );
    try expect_constructed(
        rt,
        state,
        "ERR_INVALID_FD_TYPE",
        &.{text(rt, "TCP")},
        "TypeError",
        "ERR_INVALID_FD_TYPE",
        "Unsupported fd type: TCP",
    );
    const invalid_state = try export_of(rt, state, "ERR_INVALID_STATE");
    const type_variant = try property(rt, invalid_state, "TypeError");
    const made = try construct_value(rt, type_variant, &.{text(rt, "bad")});
    try expect_error(rt, made, "TypeError", "ERR_INVALID_STATE", "Invalid state: bad");
    const range_variant = try property(rt, invalid_state, "RangeError");
    const range_made = try construct_value(rt, range_variant, &.{text(rt, "bad")});
    try expect_error(rt, range_made, "RangeError", "ERR_INVALID_STATE", "Invalid state: bad");
    const constructor = try export_of(rt, state, "ERR_INVALID_ARG_TYPE");
    const instance = try construct_value(
        rt,
        constructor,
        &.{ text(rt, "x"), text(rt, "string"), number(1) },
    );
    const code_descriptor = try descriptor_of(rt, instance, "code");
    const code_value = try property(rt, instance, "code");
    try expect_data_descriptor(code_descriptor, code_value, true, true, true);
    const name_descriptor = try descriptor_of(rt, constructor, "name");
    const constructor_name = try property(rt, constructor, "name");
    try expect_data_descriptor(name_descriptor, constructor_name, false, false, true);
    const prototype_descriptor = try descriptor_of(rt, constructor, "prototype");
    const prototype = try property(rt, constructor, "prototype");
    try expect_data_descriptor(prototype_descriptor, prototype, false, false, false);
    const to_string = try property(rt, prototype, "toString");
    const to_string_descriptor = try descriptor_of(rt, prototype, "toString");
    try expect_data_descriptor(to_string_descriptor, to_string, true, false, true);
    const to_string_name = try property(rt, to_string, "name");
    try testing.expectEqualStrings("toString", try text_of(rt, to_string_name));
    const thrown = try call_thrown(rt, constructor, &.{});
    try testing.expectEqualStrings(
        "Class constructor NodeError cannot be invoked without 'new'",
        try text_of(rt, try property(rt, thrown, "message")),
    );
}

test "describeReceived writes a value as node writes it" {
    //
    // Null, undefined, each primitive kind, a function, an object with a constructor
    // name, an object with none, and strings short, long and holding a quote.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try node_errors.create_errors(rt);
    const describe = try export_of(rt, state, "describeReceived");
    const cases = [_]struct { value: Value, expected: []const u8 }{
        .{ .value = value_module.null_value, .expected = "null" },
        .{ .value = undefined_value, .expected = "undefined" },
        .{ .value = bigint.from_integer(rt, 10), .expected = "type bigint (10n)" },
        .{ .value = number(-0.0), .expected = "type number (-0)" },
        .{ .value = number(0), .expected = "type number (0)" },
        .{ .value = number(1.5), .expected = "type number (1.5)" },
        .{ .value = value_module.true_value, .expected = "type boolean (true)" },
        .{ .value = text(rt, "hi"), .expected = "type string ('hi')" },
        .{ .value = text(rt, "it's"), .expected = "type string (\"it's\")" },
        .{
            .value = text(rt, "aaaaaaaaaaaaaaaaaaaaaaaaaaaaa"),
            .expected = "type string ('aaaaaaaaaaaaaaaaaaaaaaaaa...')",
        },
    };
    for (cases) |case| {
        const described = try call_value(rt, describe, &.{case.value});
        try testing.expectEqualStrings(case.expected, try text_of(rt, described));
    }
    const symbol_constructor = test_runtime.lookup(rt, "Symbol");
    const symbol = try call_value(rt, symbol_constructor, &.{text(rt, "x")});
    const symbol_described = try call_value(rt, describe, &.{symbol});
    try testing.expectEqualStrings("type symbol (Symbol(x))", try text_of(rt, symbol_described));
    const validate_string = try export_of(rt, state, "validateString");
    const function_described = try call_value(rt, describe, &.{validate_string});
    try testing.expectEqualStrings(
        "function wrappedFn",
        try text_of(rt, function_described),
    );
    const plain = object_with(rt, &.{"a"}, &.{number(1)});
    const plain_described = try call_value(rt, describe, &.{plain});
    try testing.expectEqualStrings("an instance of Object", try text_of(rt, plain_described));
    const list = array_of(rt, &.{number(1)});
    const list_described = try call_value(rt, describe, &.{list});
    try testing.expectEqualStrings("an instance of Array", try text_of(rt, list_described));
    const bare = object.create_object(rt, value_module.null_value);
    const bare_described = try call_value(rt, describe, &.{bare});
    const inspect_fn = try export_of(rt, state, "inspect");
    const inspected = try call_value(rt, inspect_fn, &.{bare});
    try testing.expectEqualStrings(try text_of(rt, inspected), try text_of(rt, bare_described));
}

test "ERR_INVALID_ARG_TYPE sorts the expected list as node writes it" {
    //
    // Type names, class names and other wording, alone and mixed, a property name, a
    // name ending in " argument", and Object moving among the instances.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try node_errors.create_errors(rt);
    const constructor = try export_of(rt, state, "ERR_INVALID_ARG_TYPE");
    const cases = [_]struct { arguments: []const Value, message: []const u8 }{
        .{
            .arguments = &.{
                text(rt, "options.x"),
                array_of(rt, &.{ text(rt, "string"), text(rt, "number") }),
                value_module.true_value,
            },
            .message = "The \"options.x\" property must be one of type string or " ++
                "number. Received type boolean (true)",
        },
        .{
            .arguments = &.{
                text(rt, "x"),
                array_of(rt, &.{
                    text(rt, "Buffer"),
                    text(rt, "TypedArray"),
                    text(rt, "DataView"),
                }),
                number(1),
            },
            .message = "The \"x\" argument must be an instance of Buffer, TypedArray, " ++
                "or DataView. Received type number (1)",
        },
        .{
            .arguments = &.{
                text(rt, "x"),
                array_of(rt, &.{ text(rt, "object"), text(rt, "Buffer") }),
                number(1),
            },
            .message = "The \"x\" argument must be an instance of Buffer or Object. " ++
                "Received type number (1)",
        },
        .{
            .arguments = &.{ text(rt, "the first argument"), text(rt, "Function"), number(1) },
            .message = "The the first argument must be of type function. " ++
                "Received type number (1)",
        },
        .{
            .arguments = &.{
                text(rt, "x"),
                array_of(rt, &.{ text(rt, "a string"), text(rt, "an object") }),
                number(1),
            },
            .message = "The \"x\" argument must be one of a string or an object. " ++
                "Received type number (1)",
        },
        .{
            .arguments = &.{ text(rt, "x"), text(rt, "Iterable"), number(1) },
            .message = "The \"x\" argument must be an instance of Iterable. " ++
                "Received type number (1)",
        },
        .{
            .arguments = &.{ text(rt, "x"), text(rt, "('a'|'b')"), number(1) },
            .message = "The \"x\" argument must be ('a'|'b'). Received type number (1)",
        },
        .{
            .arguments = &.{
                text(rt, "x"),
                array_of(rt, &.{ text(rt, "string"), text(rt, "Buffer"), text(rt, "a thing") }),
                value_module.null_value,
            },
            .message = "The \"x\" argument must be of type string or an instance of " ++
                "Buffer or a thing. Received null",
        },
        .{
            .arguments = &.{
                text(rt, "x"),
                array_of(rt, &.{ text(rt, "string"), text(rt, "number"), text(rt, "boolean") }),
                value_module.null_value,
            },
            .message = "The \"x\" argument must be one of type string, number, or " ++
                "boolean. Received null",
        },
    };
    for (cases) |case| {
        const made = try construct_value(rt, constructor, case.arguments);
        try expect_error(rt, made, "TypeError", "ERR_INVALID_ARG_TYPE", case.message);
    }
}

test "ERR_OUT_OF_RANGE and ERR_INVALID_ARG_VALUE show the received value" {
    //
    // A large integer and a large BigInt with digit groups, a small BigInt, a property
    // name with a reason, and an inspected value cut at 128 code units.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try node_errors.create_errors(rt);
    try expect_constructed(
        rt,
        state,
        "ERR_OUT_OF_RANGE",
        &.{ text(rt, "x"), text(rt, ">= 0"), number(123456789012) },
        "RangeError",
        "ERR_OUT_OF_RANGE",
        "The value of \"x\" is out of range. It must be >= 0. Received 123_456_789_012",
    );
    const big = bigint.from_integer(rt, -123456789012);
    try expect_constructed(
        rt,
        state,
        "ERR_OUT_OF_RANGE",
        &.{ text(rt, "x"), text(rt, ">= 0"), big },
        "RangeError",
        "ERR_OUT_OF_RANGE",
        "The value of \"x\" is out of range. It must be >= 0. Received -123_456_789_012n",
    );
    try expect_constructed(
        rt,
        state,
        "ERR_OUT_OF_RANGE",
        &.{ text(rt, "x"), text(rt, ">= 0"), bigint.from_integer(rt, 5) },
        "RangeError",
        "ERR_OUT_OF_RANGE",
        "The value of \"x\" is out of range. It must be >= 0. Received 5n",
    );
    try expect_constructed(
        rt,
        state,
        "ERR_INVALID_ARG_VALUE",
        &.{ text(rt, "a.b"), text(rt, "v"), text(rt, "must be ok") },
        "TypeError",
        "ERR_INVALID_ARG_VALUE",
        "The property 'a.b' must be ok. Received 'v'",
    );
    const constructor = try export_of(rt, state, "ERR_INVALID_ARG_VALUE");
    const long = text(rt, "a" ** 200);
    const made = try construct_value(rt, constructor, &.{ text(rt, "x"), long });
    const message = try text_of(rt, try property(rt, made, "message"));
    const opening = "The argument 'x' is invalid. Received '";
    try testing.expect(std.mem.startsWith(u8, message, opening));
    try testing.expect(std.mem.endsWith(u8, message, "..."));
    try testing.expectEqual(opening.len + 127 + 3, message.len);
    try expect_constructed(
        rt,
        state,
        "ERR_MISSING_ARGS",
        &.{text(rt, "a")},
        "TypeError",
        "ERR_MISSING_ARGS",
        "The \"a\" argument must be specified",
    );
    try expect_constructed(
        rt,
        state,
        "ERR_MISSING_ARGS",
        &.{ text(rt, "a"), text(rt, "b") },
        "TypeError",
        "ERR_MISSING_ARGS",
        "The \"a\" and \"b\" arguments must be specified",
    );
    // With no arguments, the message function's assertion throws ERR_INTERNAL_ASSERTION.
    const missing = try export_of(rt, state, "ERR_MISSING_ARGS");
    const outcome = test_runtime.outcome_of(rt, function.construct(rt, missing, &.{}, missing));
    switch (outcome) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| {
            try testing.expectEqualStrings("ERR_INTERNAL_ASSERTION", try text_of(rt, try property(rt, thrown, "code")));
            const assertion = try text_of(rt, try property(rt, thrown, "message"));
            try testing.expect(std.mem.startsWith(u8, assertion, "At least one arg needs to be specified\nThis is caused by"));
        },
    }
}

test "genericNodeError, AbortError and inspect give node's values" {
    //
    // genericNodeError assigns its properties onto an Error, AbortError carries its
    // code, name, default message and cause and refuses options of the wrong type, and
    // inspect writes a value with node's default options and a depth.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try node_errors.create_errors(rt);
    const generic = try export_of(rt, state, "genericNodeError");
    const properties = object_with(
        rt,
        &.{ "code", "extra" },
        &.{ text(rt, "X"), number(1) },
    );
    const made = try call_value(rt, generic, &.{ text(rt, "m"), properties });
    try testing.expectEqualStrings("m", try text_of(rt, try property(rt, made, "message")));
    try testing.expectEqualStrings("Error", try text_of(rt, try property(rt, made, "name")));
    try testing.expectEqualStrings("X", try text_of(rt, try property(rt, made, "code")));
    try testing.expectEqual(@as(f64, 1), value_module.to_number_unchecked(
        try property(rt, made, "extra"),
    ));
    const code_descriptor = try descriptor_of(rt, made, "code");
    const assigned_code = try property(rt, made, "code");
    try expect_data_descriptor(code_descriptor, assigned_code, true, true, true);
    const bare = try call_value(rt, generic, &.{number(42)});
    try testing.expectEqualStrings("42", try text_of(rt, try property(rt, bare, "message")));
    const abort_error = try export_of(rt, state, "AbortError");
    const aborted = try construct_value(rt, abort_error, &.{});
    try expect_error(rt, aborted, "AbortError", "ABORT_ERR", "The operation was aborted");
    const name_descriptor = try descriptor_of(rt, aborted, "name");
    const assigned_name = try property(rt, aborted, "name");
    try expect_data_descriptor(name_descriptor, assigned_name, true, true, true);
    const options = object_with(rt, &.{"cause"}, &.{number(42)});
    const with_cause = try construct_value(rt, abort_error, &.{ undefined_value, options });
    try expect_error(rt, with_cause, "AbortError", "ABORT_ERR", "The operation was aborted");
    try testing.expectEqual(@as(f64, 42), value_module.to_number_unchecked(
        try property(rt, with_cause, "cause"),
    ));
    const custom = try construct_value(
        rt,
        abort_error,
        &.{ text(rt, "stopped"), value_module.null_value },
    );
    try expect_error(rt, custom, "AbortError", "ABORT_ERR", "stopped");
    const outcome = test_runtime.outcome_of(
        rt,
        function.construct(rt, abort_error, &.{ text(rt, "m"), number(5) }, abort_error),
    );
    switch (outcome) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| {
            try expect_error(
                rt,
                thrown,
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"options\" argument must be of type object. Received type number (5)",
            );
        },
    }
    const function_options = test_runtime.outcome_of(
        rt,
        function.construct(rt, abort_error, &.{ text(rt, "m"), generic }, abort_error),
    );
    switch (function_options) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| {
            try testing.expectEqualStrings(
                "ERR_INVALID_ARG_TYPE",
                try text_of(rt, try property(rt, thrown, "code")),
            );
        },
    }
    const no_new = try call_thrown(rt, abort_error, &.{});
    try testing.expectEqualStrings(
        "Class constructor AbortError cannot be invoked without 'new'",
        try text_of(rt, try property(rt, no_new, "message")),
    );
    const other = try export_of(rt, state, "ERR_INVALID_STATE");
    const subclassed = try function.construct(rt, abort_error, &.{}, other);
    const other_prototype = try property(rt, other, "prototype");
    try testing.expectEqual(other_prototype, try object.get_prototype_of(rt, subclassed));
    const inspect_fn = try export_of(rt, state, "inspect");
    const shown = try call_value(rt, inspect_fn, &.{text(rt, "x")});
    try testing.expectEqualStrings("'x'", try text_of(rt, shown));
    const nested = object_with(rt, &.{"a"}, &.{object_with(rt, &.{"b"}, &.{number(1)})});
    // A number as opts is a truthy object with no keys to node's inspect, so it changes
    // nothing; the legacy third argument is the depth.
    const number_opts = try call_value(rt, inspect_fn, &.{ nested, number(0) });
    try testing.expectEqualStrings("{ a: { b: 1 } }", try text_of(rt, number_opts));
    const shallow = try call_value(rt, inspect_fn, &.{ nested, undefined_value, number(0) });
    try testing.expectEqualStrings("{ a: [Object] }", try text_of(rt, shallow));
    const with_options = object_with(rt, &.{"depth"}, &.{number(0)});
    const by_options = try call_value(rt, inspect_fn, &.{ nested, with_options });
    try testing.expectEqualStrings("{ a: [Object] }", try text_of(rt, by_options));
}

test "the number, string, boolean and function validators throw node's errors" {
    //
    // validateNumber with each bound and NaN, validateInteger with its defaults and
    // bounds, and validateString, validateBoolean and validateFunction, passing and
    // failing.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try node_errors.create_errors(rt);
    try expect_validator_passes(rt, state, "validateNumber", &.{ number(1), text(rt, "n") });
    try expect_validator_passes(
        rt,
        state,
        "validateNumber",
        &.{ number(std.math.nan(f64)), text(rt, "n") },
    );
    try expect_validator_throws(
        rt,
        state,
        "validateNumber",
        &.{ text(rt, "x"), text(rt, "n") },
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        "The \"n\" argument must be of type number. Received type string ('x')",
    );
    try expect_validator_throws(
        rt,
        state,
        "validateNumber",
        &.{ number(-1), text(rt, "n"), number(0) },
        "RangeError",
        "ERR_OUT_OF_RANGE",
        "The value of \"n\" is out of range. It must be >= 0. Received -1",
    );
    try expect_validator_throws(
        rt,
        state,
        "validateNumber",
        &.{ number(11), text(rt, "n"), undefined_value, number(10) },
        "RangeError",
        "ERR_OUT_OF_RANGE",
        "The value of \"n\" is out of range. It must be <= 10. Received 11",
    );
    try expect_validator_throws(
        rt,
        state,
        "validateNumber",
        &.{ number(11), text(rt, "n"), number(0), number(10) },
        "RangeError",
        "ERR_OUT_OF_RANGE",
        "The value of \"n\" is out of range. It must be >= 0 && <= 10. Received 11",
    );
    try expect_validator_throws(
        rt,
        state,
        "validateNumber",
        &.{ number(std.math.nan(f64)), text(rt, "n"), number(0) },
        "RangeError",
        "ERR_OUT_OF_RANGE",
        "The value of \"n\" is out of range. It must be >= 0. Received NaN",
    );
    try expect_validator_passes(rt, state, "validateInteger", &.{ number(1), text(rt, "n") });
    try expect_validator_throws(
        rt,
        state,
        "validateInteger",
        &.{ text(rt, "x"), text(rt, "n") },
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        "The \"n\" argument must be of type number. Received type string ('x')",
    );
    try expect_validator_throws(
        rt,
        state,
        "validateInteger",
        &.{ number(1.5), text(rt, "n") },
        "RangeError",
        "ERR_OUT_OF_RANGE",
        "The value of \"n\" is out of range. It must be an integer. Received 1.5",
    );
    try expect_validator_throws(
        rt,
        state,
        "validateInteger",
        &.{ number(11), text(rt, "n"), number(0), number(10) },
        "RangeError",
        "ERR_OUT_OF_RANGE",
        "The value of \"n\" is out of range. It must be >= 0 && <= 10. Received 11",
    );
    try expect_validator_throws(
        rt,
        state,
        "validateInteger",
        &.{ number(9007199254740992), text(rt, "n") },
        "RangeError",
        "ERR_OUT_OF_RANGE",
        "The value of \"n\" is out of range. It must be >= -9007199254740991 && " ++
            "<= 9007199254740991. Received 9_007_199_254_740_992",
    );
    try expect_validator_passes(rt, state, "validateString", &.{ text(rt, "x"), text(rt, "s") });
    try expect_validator_throws(
        rt,
        state,
        "validateString",
        &.{ number(1), text(rt, "s") },
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        "The \"s\" argument must be of type string. Received type number (1)",
    );
    try expect_validator_passes(
        rt,
        state,
        "validateBoolean",
        &.{ value_module.true_value, text(rt, "b") },
    );
    try expect_validator_throws(
        rt,
        state,
        "validateBoolean",
        &.{ number(1), text(rt, "b") },
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        "The \"b\" argument must be of type boolean. Received type number (1)",
    );
    const validate_string = try export_of(rt, state, "validateString");
    try expect_validator_passes(
        rt,
        state,
        "validateFunction",
        &.{ validate_string, text(rt, "f") },
    );
    try expect_validator_throws(
        rt,
        state,
        "validateFunction",
        &.{ number(1), text(rt, "f") },
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        "The \"f\" argument must be of type function. Received type number (1)",
    );
}

test "the choice, array and buffer validators throw node's errors" {
    //
    // validateOneOf and validateUnion listing their choices, validateArray and its
    // length, the string and boolean array validators naming the element, and
    // validateBuffer with a view and without one.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try node_errors.create_errors(rt);
    const choices = array_of(
        rt,
        &.{ text(rt, "a"), text(rt, "b"), number(1), value_module.null_value },
    );
    try expect_validator_passes(
        rt,
        state,
        "validateOneOf",
        &.{ text(rt, "a"), text(rt, "x"), choices },
    );
    try expect_validator_throws(
        rt,
        state,
        "validateOneOf",
        &.{ text(rt, "c"), text(rt, "x"), choices },
        "TypeError",
        "ERR_INVALID_ARG_VALUE",
        "The argument 'x' must be one of: 'a', 'b', 1, null. Received 'c'",
    );
    const union_choices = array_of(rt, &.{ text(rt, "a"), text(rt, "b") });
    try expect_validator_passes(
        rt,
        state,
        "validateUnion",
        &.{ text(rt, "b"), text(rt, "x"), union_choices },
    );
    try expect_validator_throws(
        rt,
        state,
        "validateUnion",
        &.{ text(rt, "c"), text(rt, "x"), union_choices },
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        "The \"x\" argument must be ('a|b'). Received type string ('c')",
    );
    const one = array_of(rt, &.{number(1)});
    try expect_validator_passes(rt, state, "validateArray", &.{ one, text(rt, "a") });
    try expect_validator_throws(
        rt,
        state,
        "validateArray",
        &.{ number(1), text(rt, "a") },
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        "The \"a\" argument must be an instance of Array. Received type number (1)",
    );
    try expect_validator_throws(
        rt,
        state,
        "validateArray",
        &.{ one, text(rt, "a"), number(2) },
        "TypeError",
        "ERR_INVALID_ARG_VALUE",
        "The argument 'a' must have a length of at least 2. Received [ 1 ]",
    );
    const strings = array_of(rt, &.{ text(rt, "a"), text(rt, "b") });
    try expect_validator_passes(rt, state, "validateStringArray", &.{ strings, text(rt, "a") });
    const mixed_strings = array_of(rt, &.{ text(rt, "a"), number(1) });
    try expect_validator_throws(
        rt,
        state,
        "validateStringArray",
        &.{ mixed_strings, text(rt, "a") },
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        "The \"a[1]\" argument must be of type string. Received type number (1)",
    );
    try expect_validator_throws(
        rt,
        state,
        "validateStringArray",
        &.{ number(1), text(rt, "a") },
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        "The \"a\" argument must be an instance of Array. Received type number (1)",
    );
    const booleans = array_of(rt, &.{ value_module.true_value, value_module.false_value });
    try expect_validator_passes(rt, state, "validateBooleanArray", &.{ booleans, text(rt, "a") });
    const mixed_booleans = array_of(rt, &.{ value_module.true_value, number(1) });
    try expect_validator_throws(
        rt,
        state,
        "validateBooleanArray",
        &.{ mixed_booleans, text(rt, "a") },
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        "The \"a[1]\" argument must be of type boolean. Received type number (1)",
    );
    const uint8_array = test_runtime.lookup(rt, "Uint8Array");
    const view = try construct_value(rt, uint8_array, &.{number(1)});
    try expect_validator_passes(rt, state, "validateBuffer", &.{view});
    const array_buffer = test_runtime.lookup(rt, "ArrayBuffer");
    const buffer = try construct_value(rt, array_buffer, &.{number(1)});
    const data_view = test_runtime.lookup(rt, "DataView");
    const data = try construct_value(rt, data_view, &.{buffer});
    try expect_validator_passes(rt, state, "validateBuffer", &.{ data, text(rt, "buf") });
    try expect_validator_throws(
        rt,
        state,
        "validateBuffer",
        &.{number(1)},
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        "The \"buffer\" argument must be an instance of Buffer, TypedArray, or " ++
            "DataView. Received type number (1)",
    );
    try expect_validator_throws(
        rt,
        state,
        "validateBuffer",
        &.{ buffer, text(rt, "buf") },
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        "The \"buf\" argument must be an instance of Buffer, TypedArray, or " ++
            "DataView. Received an instance of ArrayBuffer",
    );
}

test "validateObject and validateAbortSignal take node's options" {
    //
    // Each kValidateObject bit letting its value through and refusing it without the
    // bit, and validateAbortSignal with undefined, a signal-like object, and values
    // that read as no signal.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try node_errors.create_errors(rt);
    const plain = object.create_plain_object(rt);
    try expect_validator_passes(rt, state, "validateObject", &.{ plain, text(rt, "o") });
    try expect_validator_throws(
        rt,
        state,
        "validateObject",
        &.{ value_module.null_value, text(rt, "o") },
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        "The \"o\" argument must be of type object. Received null",
    );
    try expect_validator_passes(
        rt,
        state,
        "validateObject",
        &.{ value_module.null_value, text(rt, "o"), number(1) },
    );
    const list = array_of(rt, &.{});
    try expect_validator_throws(
        rt,
        state,
        "validateObject",
        &.{ list, text(rt, "o") },
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        "The \"o\" argument must be of type object. Received an instance of Array",
    );
    try expect_validator_passes(rt, state, "validateObject", &.{ list, text(rt, "o"), number(2) });
    const validate_string = try export_of(rt, state, "validateString");
    try expect_validator_throws(
        rt,
        state,
        "validateObject",
        &.{ validate_string, text(rt, "o") },
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        "The \"o\" argument must be of type object. Received function wrappedFn",
    );
    try expect_validator_passes(
        rt,
        state,
        "validateObject",
        &.{ validate_string, text(rt, "o"), number(4) },
    );
    try expect_validator_passes(
        rt,
        state,
        "validateObject",
        &.{ list, text(rt, "o"), number(6) },
    );
    try expect_validator_throws(
        rt,
        state,
        "validateObject",
        &.{ number(1), text(rt, "o"), number(7) },
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        "The \"o\" argument must be of type object. Received type number (1)",
    );
    try expect_validator_throws(
        rt,
        state,
        "validateObject",
        &.{ undefined_value, text(rt, "o"), number(7) },
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        "The \"o\" argument must be of type object. Received undefined",
    );
    try expect_validator_passes(
        rt,
        state,
        "validateAbortSignal",
        &.{ undefined_value, text(rt, "s") },
    );
    const signal = object_with(rt, &.{"aborted"}, &.{value_module.false_value});
    try expect_validator_passes(rt, state, "validateAbortSignal", &.{ signal, text(rt, "s") });
    try expect_validator_passes(rt, state, "validateThisInternalField", &.{ signal, text(rt, "aborted"), text(rt, "Thing") });
    try expect_validator_passes(rt, state, "validateUint32", &.{ number(0), text(rt, "n") });
    try expect_validator_throws(rt, state, "validateUint32", &.{ text(rt, "1"), text(rt, "n") }, "TypeError", "ERR_INVALID_ARG_TYPE", "The \"n\" argument must be of type number. Received type string ('1')");
    try expect_validator_throws(rt, state, "validateUint32", &.{ number(1.5), text(rt, "n") }, "RangeError", "ERR_OUT_OF_RANGE", "The value of \"n\" is out of range. It must be an integer. Received 1.5");
    try expect_validator_throws(rt, state, "validateUint32", &.{ number(0), text(rt, "n"), value_module.true_value }, "RangeError", "ERR_OUT_OF_RANGE", "The value of \"n\" is out of range. It must be >= 1 && <= 4294967295. Received 0");
    try expect_validator_throws(rt, state, "validateUint32", &.{ number(4294967296), text(rt, "n") }, "RangeError", "ERR_OUT_OF_RANGE", "The value of \"n\" is out of range. It must be >= 0 && <= 4294967295. Received 4294967296");
    const writable = try function.call(rt, try export_of(rt, state, "isErrorStackTraceLimitWritable"), undefined_value, &.{});
    try testing.expectEqual(value_module.true_value, writable);
    try expect_validator_throws(
        rt,
        state,
        "validateThisInternalField",
        &.{ plain, text(rt, "aborted"), text(rt, "Thing") },
        "TypeError",
        "ERR_INVALID_THIS",
        "Value of \"this\" must be of type Thing",
    );
    try expect_validator_throws(
        rt,
        state,
        "validateThisInternalField",
        &.{ value_module.null_value, text(rt, "aborted"), text(rt, "Thing") },
        "TypeError",
        "ERR_INVALID_THIS",
        "Value of \"this\" must be of type Thing",
    );
    try expect_validator_throws(
        rt,
        state,
        "validateAbortSignal",
        &.{ plain, text(rt, "s") },
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        "The \"s\" argument must be an instance of AbortSignal. " ++
            "Received an instance of Object",
    );
    try expect_validator_throws(
        rt,
        state,
        "validateAbortSignal",
        &.{ value_module.null_value, text(rt, "s") },
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        "The \"s\" argument must be an instance of AbortSignal. Received null",
    );
    try expect_validator_throws(
        rt,
        state,
        "validateAbortSignal",
        &.{ validate_string, text(rt, "s") },
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        "The \"s\" argument must be an instance of AbortSignal. " ++
            "Received function wrappedFn",
    );
}

test "the plain functions return an object under new, as function declarations do" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try node_errors.create_errors(rt);
    const validate_string = try export_of(rt, state, "validateString");
    const made = try construct_value(rt, validate_string, &.{ text(rt, "x"), text(rt, "s") });
    try testing.expect(value_module.is_object(made));
    const prototype = try property(rt, validate_string, "prototype");
    try testing.expectEqual(prototype, try object.get_prototype_of(rt, made));
    const describe = try export_of(rt, state, "describeReceived");
    const described = try construct_value(rt, describe, &.{number(1)});
    try testing.expect(value_module.is_object(described));
    const describe_prototype = try property(rt, describe, "prototype");
    try testing.expectEqual(describe_prototype, try object.get_prototype_of(rt, described));
}

test "the module loader's errors give node's messages and url properties" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try node_errors.create_errors(rt);
    const specifier = try export_of(rt, state, "ERR_INVALID_MODULE_SPECIFIER");
    const with_base = try construct_value(rt, specifier, &.{ text(rt, "x"), text(rt, "is bad"), text(rt, "/a.js") });
    try expect_error(rt, with_base, "TypeError", "ERR_INVALID_MODULE_SPECIFIER", "Invalid module \"x\" is bad imported from /a.js");
    const without_base = try construct_value(rt, specifier, &.{ text(rt, "x"), text(rt, "is bad") });
    try expect_error(rt, without_base, "TypeError", "ERR_INVALID_MODULE_SPECIFIER", "Invalid module \"x\" is bad");
    const not_found = try export_of(rt, state, "ERR_MODULE_NOT_FOUND");
    const module_missing = try construct_value(rt, not_found, &.{ text(rt, "/b.js"), text(rt, "/a.js"), text(rt, "file:///b.js") });
    try expect_error(rt, module_missing, "Error", "ERR_MODULE_NOT_FOUND", "Cannot find module '/b.js' imported from /a.js");
    try testing.expectEqualStrings("file:///b.js", try text_of(rt, try property(rt, module_missing, "url")));
    const package_missing = try construct_value(rt, not_found, &.{ text(rt, "p"), text(rt, "/a.js"), value_module.null_value });
    try expect_error(rt, package_missing, "Error", "ERR_MODULE_NOT_FOUND", "Cannot find package 'p' imported from /a.js");
    try testing.expectEqual(undefined_value, try property(rt, package_missing, "url"));
    const directory = try export_of(rt, state, "ERR_UNSUPPORTED_DIR_IMPORT");
    const directory_import = try construct_value(rt, directory, &.{ text(rt, "/d"), text(rt, "/a.js"), text(rt, "file:///d") });
    try expect_error(rt, directory_import, "Error", "ERR_UNSUPPORTED_DIR_IMPORT", "Directory import '/d' is not supported resolving ES modules imported from /a.js");
    try testing.expectEqualStrings("file:///d", try text_of(rt, try property(rt, directory_import, "url")));
    const request = try export_of(rt, state, "ERR_UNSUPPORTED_RESOLVE_REQUEST");
    const unsupported = try construct_value(rt, request, &.{ text(rt, "./x"), text(rt, "data:") });
    try expect_error(rt, unsupported, "TypeError", "ERR_UNSUPPORTED_RESOLVE_REQUEST", "Failed to resolve module specifier \"./x\" from \"data:\": Invalid relative URL or base scheme is not hierarchical.");
}

//
// Checks the import attribute errors in the codes object build node's messages, with and
// without the URL that ERR_IMPORT_ATTRIBUTE_UNSUPPORTED's message function takes, and carry
// their codes, with TypeError as their base.
//
test "the import attribute errors give node's messages" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try node_errors.create_errors(rt);
    const codes = try export_of(rt, state, "codes");
    const cases = [_]struct { code: []const u8, arguments: []const []const u8, message: []const u8 }{
        .{
            .code = "ERR_IMPORT_ATTRIBUTE_MISSING",
            .arguments = &.{ "file:///a.json", "type", "json" },
            .message = "Module \"file:///a.json\" needs an import attribute of \"type: json\"",
        },
        .{
            .code = "ERR_IMPORT_ATTRIBUTE_TYPE_INCOMPATIBLE",
            .arguments = &.{ "file:///a.js", "json" },
            .message = "Module \"file:///a.js\" is not of type \"json\"",
        },
        .{
            .code = "ERR_IMPORT_ATTRIBUTE_UNSUPPORTED",
            .arguments = &.{ "mode", "fast", "file:///a.js" },
            .message = "Import attribute \"mode\" with value \"fast\" is not supported in file:///a.js",
        },
        .{
            .code = "ERR_IMPORT_ATTRIBUTE_UNSUPPORTED",
            .arguments = &.{ "type", "css" },
            .message = "Import attribute \"type\" with value \"css\" is not supported",
        },
    };
    for (cases) |case| {
        var arguments: [3]Value = undefined;
        for (case.arguments, 0..) |argument_text, position| {
            arguments[position] = text(rt, argument_text);
        }
        const constructor = try property(rt, codes, case.code);
        const made = try construct_value(rt, constructor, arguments[0..case.arguments.len]);
        try expect_error(rt, made, "TypeError", case.code, case.message);
    }
}

test "a coded class's prototype has the constructor getter, kIsNodeError and toString" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try node_errors.create_errors(rt);
    const constructor = try export_of(rt, state, "ERR_INVALID_ARG_TYPE");
    const prototype = try property(rt, constructor, "prototype");
    const keys = try object.own_property_keys(rt, prototype);
    try testing.expectEqual(@as(u64, 3), keys.count);
    var descriptor: object.PropertyDescriptor = .{};
    try testing.expect(try object.get_own_property(rt, prototype, define.key_of(rt, "constructor"), &descriptor));
    try testing.expect(object.is_accessor_descriptor(&descriptor));
}

//
// Returns the own property names of `target` joined with commas, as
// Object.getOwnPropertyNames(target).join() gives them.
//
fn own_names(rt: *Runtime, target: Value) ![]const u8 {
    const names = try test_runtime.call_value(rt, "Object.getOwnPropertyNames", undefined_value, &.{target});
    return text_of(rt, try test_runtime.call_value(rt, "Array.prototype.join", names, &.{}));
}

//
// Returns the own enumerable keys of `target` joined with commas, as Object.keys(target).join()
// gives them.
//
fn own_keys(rt: *Runtime, target: Value) ![]const u8 {
    const names = try test_runtime.call_value(rt, "Object.keys", undefined_value, &.{target});
    return text_of(rt, try test_runtime.call_value(rt, "Array.prototype.join", names, &.{}));
}

//
// Returns the message of a value made or thrown.
//
fn message_of(rt: *Runtime, value: Value) ![]const u8 {
    return text_of(rt, try property(rt, value, "message"));
}

test "a validator throws its code's HideStackFramesError and keeps the stack in place" {
    //
    // node --expose-internals: validateString(1, 'n') throws an error whose prototype is
    // ERR_INVALID_ARG_TYPE.HideStackFramesError's, an instance of ERR_INVALID_ARG_TYPE whose
    // constructor reads as TypeError, with its own keys stack, code and message, and the
    // stack header "TypeError [ERR_INVALID_ARG_TYPE]: ...".
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try node_errors.create_errors(rt);
    const thrown = try call_thrown(rt, try export_of(rt, state, "validateString"), &.{ number(1), text(rt, "n") });
    const message = "The \"n\" argument must be of type string. Received type number (1)";
    try expect_error(rt, thrown, "TypeError", "ERR_INVALID_ARG_TYPE", message);
    const class = try export_of(rt, state, "ERR_INVALID_ARG_TYPE");
    const hidden = try property(rt, class, "HideStackFramesError");
    try testing.expectEqual(try property(rt, hidden, "prototype"), try object.get_prototype_of(rt, thrown));
    try testing.expectEqual(runtime_state.intrinsic(rt, .type_error_constructor), try property(rt, thrown, "constructor"));
    try testing.expectEqualStrings("stack,code,message", try own_names(rt, thrown));
    const stack = try text_of(rt, try property(rt, thrown, "stack"));
    try testing.expect(std.mem.startsWith(u8, stack, "TypeError [ERR_INVALID_ARG_TYPE]: " ++ message));
    try testing.expectEqualStrings("stack,code,message", try own_names(rt, thrown));
    // validateUnion is not wrapped, but throws the same class.
    const union_thrown = try call_thrown(rt, try export_of(rt, state, "validateUnion"), &.{ number(3), text(rt, "n"), array_of(rt, &.{ text(rt, "a"), text(rt, "b") }) });
    try testing.expectEqualStrings("The \"n\" argument must be ('a|b'). Received type number (3)", try message_of(rt, union_thrown));
    try testing.expectEqual(try property(rt, hidden, "prototype"), try object.get_prototype_of(rt, union_thrown));
    // hideStackFrames(fn) gives wrappedFn, which calls fn with its arguments.
    const wrapped = try call_value(rt, try export_of(rt, state, "hideStackFrames"), &.{try export_of(rt, state, "formatList")});
    try testing.expectEqualStrings("wrappedFn", try text_of(rt, try property(rt, wrapped, "name")));
    try testing.expectEqual(try export_of(rt, state, "formatList"), try property(rt, wrapped, "withoutStackTrace"));
    const listed = try call_value(rt, wrapped, &.{array_of(rt, &.{ text(rt, "a"), text(rt, "b") })});
    try testing.expectEqualStrings("a and b", try text_of(rt, listed));
}

test "the validators take node's options, conversions and wording" {
    //
    // The results node --expose-internals gives for internal/validators.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try node_errors.create_errors(rt);
    const object_message = "The \"o\" argument must be of type object. Received ";
    var buffer: [256]u8 = undefined;
    try expect_validator_throws(rt, state, "validateObject", &.{ array_of(rt, &.{}), text(rt, "o"), number(1) }, "TypeError", "ERR_INVALID_ARG_TYPE", try std.fmt.bufPrint(&buffer, "{s}an instance of Array", .{object_message}));
    try expect_validator_throws(rt, state, "validateObject", &.{ value_module.null_value, text(rt, "o"), number(-0.0) }, "TypeError", "ERR_INVALID_ARG_TYPE", try std.fmt.bufPrint(&buffer, "{s}null", .{object_message}));
    // A BigInt option throws the TypeError `&` throws for mixing it with a number.
    const big = bigint.from_integer(rt, 1);
    const mixed = try call_thrown(rt, try export_of(rt, state, "validateObject"), &.{ number(1), text(rt, "o"), big });
    try testing.expectEqualStrings("Cannot mix BigInt and other types, use explicit conversions", try message_of(rt, mixed));
    const arrow = try export_of(rt, state, "aggregateTwoErrors");
    try expect_validator_passes(rt, state, "validateObject", &.{ arrow, text(rt, "o"), number(4) });
    try expect_validator_passes(rt, state, "validateObject", &.{ value_module.null_value, text(rt, "o"), text(rt, "1") });
    const description = text(rt, "s");
    const symbol_choice = try test_runtime.call_value(rt, "Symbol", undefined_value, &.{description});
    try expect_validator_throws(rt, state, "validateOneOf", &.{ number(3), text(rt, "n"), array_of(rt, &.{ text(rt, "a"), number(2), symbol_choice }) }, "TypeError", "ERR_INVALID_ARG_VALUE", "The argument 'n' must be one of: 'a', 2, Symbol(s). Received 3");
    try expect_validator_throws(rt, state, "validateUint32", &.{ number(0), text(rt, "n"), number(1) }, "RangeError", "ERR_OUT_OF_RANGE", "The value of \"n\" is out of range. It must be >= 1 && <= 4294967295. Received 0");
    try expect_validator_throws(rt, state, "validateNumber", &.{ number(std.math.nan(f64)), text(rt, "n"), value_module.null_value, number(3) }, "RangeError", "ERR_OUT_OF_RANGE", "The value of \"n\" is out of range. It must be <= 3. Received NaN");
    try expect_validator_throws(rt, state, "validateThisInternalField", &.{ object.create_plain_object(rt), text(rt, "k"), text(rt, "Klass") }, "TypeError", "ERR_INVALID_THIS", "Value of \"this\" must be of type Klass");
    try expect_validator_passes(rt, state, "validateThisInternalField", &.{ object_with(rt, &.{"k"}, &.{number(1)}), text(rt, "k"), text(rt, "Klass") });
    try expect_validator_throws(rt, state, "validateStringArray", &.{ array_of(rt, &.{ text(rt, "a"), number(1) }), text(rt, "arr") }, "TypeError", "ERR_INVALID_ARG_TYPE", "The \"arr[1]\" argument must be of type string. Received type number (1)");
    try expect_validator_throws(rt, state, "validateBooleanArray", &.{ array_of(rt, &.{ value_module.true_value, text(rt, "x") }), text(rt, "arr") }, "TypeError", "ERR_INVALID_ARG_TYPE", "The \"arr[1]\" argument must be of type boolean. Received type string ('x')");
    try expect_validator_throws(rt, state, "validateBuffer", &.{text(rt, "x")}, "TypeError", "ERR_INVALID_ARG_TYPE", "The \"buffer\" argument must be an instance of Buffer, TypedArray, or DataView. Received type string ('x')");
    try expect_validator_throws(rt, state, "validateAbortSignal", &.{ object.create_plain_object(rt), text(rt, "s") }, "TypeError", "ERR_INVALID_ARG_TYPE", "The \"s\" argument must be an instance of AbortSignal. Received an instance of Object");
}

test "aggregateTwoErrors and NodeAggregateError give node's errors" {
    //
    // node --expose-internals: aggregateTwoErrors(a, b) is an AggregateError of [b, a] with
    // b's message and code, own keys stack, message, errors and code; an AggregateError
    // outer error takes the inner one onto its errors; a missing or same error gives
    // innerError || outerError. NodeAggregateError's prototype holds only constructor among
    // its names, and its stack header carries the code.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try node_errors.create_errors(rt);
    const error_constructor = runtime_state.intrinsic(rt, .error_constructor);
    const a = try construct_value(rt, error_constructor, &.{text(rt, "a")});
    const b = try construct_value(rt, error_constructor, &.{text(rt, "b")});
    try object.set_property(rt, b, define.key_of(rt, "code"), text(rt, "B"));
    const aggregate_two = try export_of(rt, state, "aggregateTwoErrors");
    const made = try call_value(rt, aggregate_two, &.{ a, b });
    try testing.expectEqualStrings("AggregateError", try text_of(rt, try property(rt, made, "name")));
    try testing.expectEqualStrings("b", try message_of(rt, made));
    try testing.expectEqualStrings("B", try text_of(rt, try property(rt, made, "code")));
    const list = try property(rt, made, "errors");
    try testing.expectEqual(b, try node_shared.array_at(rt, list, 0));
    try testing.expectEqual(a, try node_shared.array_at(rt, list, 1));
    try testing.expectEqualStrings("stack,message,errors,code", try own_names(rt, made));
    const c = try construct_value(rt, error_constructor, &.{text(rt, "c")});
    try testing.expectEqual(made, try call_value(rt, aggregate_two, &.{ c, made }));
    try testing.expectEqual(@as(u64, 3), try node_shared.array_length(rt, list));
    try testing.expectEqual(b, try call_value(rt, aggregate_two, &.{ undefined_value, b }));
    try testing.expectEqual(a, try call_value(rt, aggregate_two, &.{ a, value_module.null_value }));
    try testing.expectEqual(a, try call_value(rt, aggregate_two, &.{ a, a }));
    const node_aggregate = try export_of(rt, state, "NodeAggregateError");
    const aggregated = try construct_value(rt, node_aggregate, &.{ array_of(rt, &.{ b, a }), text(rt, "msg") });
    try testing.expectEqualStrings("msg", try message_of(rt, aggregated));
    try testing.expectEqualStrings("B", try text_of(rt, try property(rt, aggregated, "code")));
    try testing.expectEqualStrings("stack,message,errors,code", try own_names(rt, aggregated));
    try testing.expectEqual(runtime_state.intrinsic(rt, .aggregate_error_constructor), try property(rt, aggregated, "constructor"));
    try testing.expectEqualStrings("constructor", try own_names(rt, try property(rt, node_aggregate, "prototype")));
    const stack = try text_of(rt, try property(rt, aggregated, "stack"));
    try testing.expect(std.mem.startsWith(u8, stack, "AggregateError [B]: msg"));
}

test "the exception classes build node's messages and properties" {
    //
    // The values node --expose-internals gives for UVException, UVExceptionWithHostPort,
    // DNSException, ConnResetException, uvErrmapGet and formatList.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try node_errors.create_errors(rt);
    const enoent = node_errors.uv_constant(rt, "ENOENT");
    const refused = node_errors.uv_constant(rt, "ECONNREFUSED");
    const ctx = object_with(rt, &.{ "errno", "syscall", "path", "dest", "extra", "message" }, &.{ enoent, text(rt, "open"), text(rt, "/x"), text(rt, "/y"), number(1), text(rt, "") });
    const uv = try construct_value(rt, try export_of(rt, state, "UVException"), &.{ctx});
    try testing.expectEqualStrings("ENOENT: no such file or directory, open '/x' -> '/y'", try message_of(rt, uv));
    try testing.expectEqualStrings("errno,syscall,extra,code,path,dest", try own_keys(rt, uv));
    try testing.expectEqual(runtime_state.intrinsic(rt, .error_constructor), try property(rt, uv, "constructor"));
    const unknown_ctx = object_with(rt, &.{ "errno", "syscall", "message" }, &.{ number(12345), text(rt, "x"), text(rt, "custom") });
    const unknown = try construct_value(rt, try export_of(rt, state, "UVException"), &.{unknown_ctx});
    try testing.expectEqualStrings("UNKNOWN: custom, x", try message_of(rt, unknown));
    const host_port = try construct_value(rt, try export_of(rt, state, "UVExceptionWithHostPort"), &.{ refused, text(rt, "connect"), text(rt, "127.0.0.1"), number(80) });
    try testing.expectEqualStrings("connect ECONNREFUSED: connection refused 127.0.0.1:80", try message_of(rt, host_port));
    try testing.expectEqualStrings("code,errno,syscall,address,port", try own_keys(rt, host_port));
    const no_port = try construct_value(rt, try export_of(rt, state, "UVExceptionWithHostPort"), &.{ refused, text(rt, "connect"), text(rt, "::1") });
    try testing.expectEqualStrings("connect ECONNREFUSED: connection refused ::1", try message_of(rt, no_port));
    try testing.expectEqualStrings("code,errno,syscall,address", try own_keys(rt, no_port));
    const dns = try export_of(rt, state, "DNSException");
    const not_found = try construct_value(rt, dns, &.{ node_errors.uv_constant(rt, "EAI_NONAME"), text(rt, "getaddrinfo"), text(rt, "example.invalid") });
    try testing.expectEqualStrings("getaddrinfo ENOTFOUND example.invalid", try message_of(rt, not_found));
    try testing.expectEqualStrings("errno,code,syscall,hostname", try own_keys(rt, not_found));
    const query = try construct_value(rt, dns, &.{ refused, text(rt, "query") });
    try testing.expectEqualStrings("query ECONNREFUSED", try message_of(rt, query));
    try testing.expectEqualStrings("errno,code,syscall", try own_keys(rt, query));
    const by_name = try construct_value(rt, dns, &.{ text(rt, "ESERVFAIL"), text(rt, "queryA"), text(rt, "h") });
    try testing.expectEqualStrings("queryA ESERVFAIL h", try message_of(rt, by_name));
    try testing.expectEqual(undefined_value, try property(rt, by_name, "errno"));
    const unknown_dns = try construct_value(rt, dns, &.{ number(-99999), text(rt, "q") });
    try testing.expectEqualStrings("q Unknown system error -99999", try message_of(rt, unknown_dns));
    const reset = try construct_value(rt, try export_of(rt, state, "ConnResetException"), &.{ text(rt, "socket hang up"), object_with(rt, &.{"cause"}, &.{number(1)}) });
    try testing.expectEqualStrings("socket hang up", try message_of(rt, reset));
    try testing.expectEqualStrings("code", try own_keys(rt, reset));
    try testing.expectEqual(number(1), try property(rt, reset, "cause"));
    const get = try export_of(rt, state, "uvErrmapGet");
    const entry = try call_value(rt, get, &.{enoent});
    try testing.expectEqualStrings("ENOENT", try text_of(rt, try node_shared.array_at(rt, entry, 0)));
    try testing.expectEqualStrings("no such file or directory", try text_of(rt, try node_shared.array_at(rt, entry, 1)));
    try testing.expectEqual(entry, try call_value(rt, get, &.{enoent}));
    try testing.expectEqual(undefined_value, try call_value(rt, get, &.{number(1)}));
    const format_list = try export_of(rt, state, "formatList");
    try testing.expectEqualStrings("", try text_of(rt, try call_value(rt, format_list, &.{array_of(rt, &.{})})));
    try testing.expectEqualStrings("a, b, or c", try text_of(rt, try call_value(rt, format_list, &.{ array_of(rt, &.{ text(rt, "a"), text(rt, "b"), text(rt, "c") }), text(rt, "or") })));
    try testing.expectEqualStrings("a, b, c, and d", try text_of(rt, try call_value(rt, format_list, &.{array_of(rt, &.{ text(rt, "a"), text(rt, "b"), text(rt, "c"), text(rt, "d") })})));
}

test "isStackOverflowError, beforeInspector, genericNodeError and AbortError give node's values" {
    //
    // isStackOverflowError(err) is true for the engine's stack overflow error, false for
    // another RangeError, and gives a falsy argument back; beforeInspector sets the stack
    // the error's kEnhanceStackBeforeInspector function gives; genericNodeError assigns
    // the properties; AbortError's own keys are code and name.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try node_errors.create_errors(rt);
    const is_overflow = try export_of(rt, state, "isStackOverflowError");
    const overflow = errors_module.create_error(rt, .range_error, "Maximum call stack size exceeded");
    try testing.expectEqual(value_module.true_value, try call_value(rt, is_overflow, &.{overflow}));
    const other = errors_module.create_error(rt, .range_error, "x");
    try testing.expectEqual(value_module.false_value, try call_value(rt, is_overflow, &.{other}));
    try testing.expectEqual(number(0), try call_value(rt, is_overflow, &.{number(0)}));
    try testing.expectEqual(value_module.null_value, try call_value(rt, is_overflow, &.{value_module.null_value}));
    const enhancers = try export_of(rt, state, "fatalExceptionStackEnhancers");
    try testing.expectEqualStrings("beforeInspector,afterInspector", try own_keys(rt, enhancers));
    const before = try property(rt, enhancers, "beforeInspector");
    try testing.expect(!object.is_constructor(before));
    const error_constructor = runtime_state.intrinsic(rt, .error_constructor);
    const plain = try construct_value(rt, error_constructor, &.{text(rt, "z")});
    const plain_stack = try text_of(rt, try call_value(rt, before, &.{plain}));
    try testing.expect(std.mem.startsWith(u8, plain_stack, "Error: z"));
    const generic = try export_of(rt, state, "genericNodeError");
    const made = try call_value(rt, generic, &.{ text(rt, "m"), object_with(rt, &.{ "code", "a" }, &.{ text(rt, "X"), number(1) }) });
    try testing.expectEqualStrings("m", try message_of(rt, made));
    try testing.expectEqualStrings("code,a", try own_keys(rt, made));
    try testing.expectEqual(try property(rt, error_constructor, "prototype"), try object.get_prototype_of(rt, made));
    const abort_error = try export_of(rt, state, "AbortError");
    const aborted = try construct_value(rt, abort_error, &.{});
    try testing.expectEqualStrings("code,name", try own_keys(rt, aborted));
    try testing.expectEqualStrings("constructor", try own_names(rt, try property(rt, abort_error, "prototype")));
    const with_null = try construct_value(rt, abort_error, &.{ text(rt, "m"), value_module.null_value });
    try testing.expectEqualStrings("m", try message_of(rt, with_null));
}
