//
// Implements node:internal/errors in Zig: node's errors with a code, such as
// ERR_INVALID_ARG_TYPE, with the messages node gives them, for the built-in modules to
// throw, together with describeReceived, genericNodeError, AbortError, the validators
// and inspect. Each error constructor is a class extending Error, TypeError or
// RangeError, holding its code, its base constructor and which message format it uses
// in a state object only this file reaches, in the first slot of the constructor and of
// its toString method, as the closure variables of the JavaScript module held them. The
// other functions hold the shared module state in their first slot, where the module's
// other exports are kept for the validators to throw through. inspect is the runtime's
// own, in src/runtime/inspect.zig, so the module has no dependencies. node-modules.zig evaluates the module by
// calling evaluate_errors here. docs/node-modules.md explains how built-in modules work.
//

const std = @import("std");
const array_module = @import("../array.zig");
const bigint = @import("../bigint.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const inspect_module = @import("../inspect.zig");
const node_modules = @import("node-modules.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const operators = @import("../operators.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const symbol = @import("../symbol.zig");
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
// The export names of node:internal/errors, in the order the JavaScript module exported
// them, which is the order evaluate_errors fills their cells in.
//
pub const export_names = [_][]const u8{
    "describeReceived",
    "ERR_INVALID_ARG_TYPE",
    "ERR_OUT_OF_RANGE",
    "ERR_INVALID_ARG_VALUE",
    "ERR_UNHANDLED_ERROR",
    "ERR_MISSING_ARGS",
    "ERR_INVALID_THIS",
    "ERR_ILLEGAL_CONSTRUCTOR",
    "ERR_ENCODING_NOT_SUPPORTED",
    "ERR_ENCODING_INVALID_ENCODED_DATA",
    "ERR_FALSY_VALUE_REJECTION",
    "ERR_INVALID_MIME_SYNTAX",
    "ERR_PARSE_ARGS_INVALID_OPTION_VALUE",
    "ERR_PARSE_ARGS_UNEXPECTED_POSITIONAL",
    "ERR_PARSE_ARGS_UNKNOWN_OPTION",
    "ERR_THROTTLED",
    "ERR_BUFFER_OUT_OF_BOUNDS",
    "ERR_INVALID_BUFFER_SIZE",
    "ERR_INVALID_STATE",
    "genericNodeError",
    "validateBuffer",
    "ERR_UNKNOWN_ENCODING",
    "AbortError",
    "validateNumber",
    "validateInteger",
    "validateString",
    "validateOneOf",
    "validateArray",
    "validateStringArray",
    "validateBooleanArray",
    "validateUnion",
    "validateBoolean",
    "validateFunction",
    "kValidateObjectNone",
    "kValidateObjectAllowNullable",
    "kValidateObjectAllowArray",
    "kValidateObjectAllowFunction",
    "kValidateObjectAllowObjects",
    "kValidateObjectAllowObjectsAndNull",
    "validateObject",
    "validateAbortSignal",
    "validateThisInternalField",
    "validateUint32",
    "isErrorStackTraceLimitWritable",
    "kEnhanceStackBeforeInspector",
    "ERR_INVALID_RETURN_VALUE",
    "ERR_CONSTRUCT_CALL_REQUIRED",
    "ERR_AMBIGUOUS_ARGUMENT",
    "ERR_PERFORMANCE_INVALID_TIMESTAMP",
    "ERR_PERFORMANCE_MEASURE_INVALID_OPTIONS",
    "inspect",
    "ERR_NOT_IN_SINGLE_EXECUTABLE_APPLICATION",
    "ERR_TRACE_EVENTS_CATEGORY_REQUIRED",
    "ERR_WORKER_MESSAGING_ERRORED",
    "ERR_WORKER_MESSAGING_FAILED",
    "ERR_WORKER_MESSAGING_SAME_THREAD",
    "ERR_WORKER_MESSAGING_TIMEOUT",
    "ERR_SOCKET_ALREADY_BOUND",
    "ERR_SOCKET_BAD_BUFFER_SIZE",
    "ERR_SOCKET_BAD_PORT",
    "ERR_SOCKET_BAD_TYPE",
    "ERR_SOCKET_DGRAM_IS_CONNECTED",
    "ERR_SOCKET_DGRAM_NOT_CONNECTED",
    "ERR_SOCKET_DGRAM_NOT_RUNNING",
    "ERR_IP_BLOCKED",
    "ERR_INVALID_FD_TYPE",
    "ERR_INVALID_MODULE_SPECIFIER",
    "ERR_MODULE_NOT_FOUND",
    "ERR_UNSUPPORTED_DIR_IMPORT",
    "ERR_UNSUPPORTED_RESOLVE_REQUEST",
    "ERR_IPC_CHANNEL_CLOSED",
    "ERR_IPC_DISCONNECTED",
    "ERR_INVALID_HANDLE_TYPE",
    "ERR_WORKER_NOT_RUNNING",
    "ERR_WORKER_PATH",
    "ERR_WORKER_UNSERIALIZABLE_ERROR",
    "ERR_WORKER_INIT_FAILED",
    "ERR_WORKER_INVALID_EXEC_ARGV",
    "ERR_NOT_BUILDING_SNAPSHOT",
    "ERR_BUFFER_TOO_LARGE",
    "ERR_TRAILING_JUNK_AFTER_STREAM_END",
    "codes",
};

//
// Which message an error constructor builds from its arguments, one for each format
// function the JavaScript module passed to its makeNodeError. The number is kept in the
// constructor's state object, so one constructor body serves every coded error.
//
pub const Format = enum(u8) {
    invalid_arg_type,
    out_of_range,
    invalid_arg_value,
    unhandled_error,
    missing_args,
    invalid_this,
    illegal_constructor,
    encoding_not_supported,
    encoding_invalid_encoded_data,
    falsy_value_rejection,
    invalid_mime_syntax,
    parse_args_invalid_option_value,
    parse_args_unexpected_positional,
    parse_args_unknown_option,
    throttled,
    buffer_out_of_bounds,
    invalid_buffer_size,
    invalid_state,
    unknown_encoding,
    invalid_return_value,
    construct_call_required,
    ambiguous_argument,
    performance_invalid_timestamp,
    performance_measure_invalid_options,
    not_in_single_executable_application,
    trace_events_category_required,
    worker_messaging_errored,
    worker_messaging_failed,
    worker_messaging_same_thread,
    worker_messaging_timeout,
    socket_already_bound,
    socket_bad_buffer_size,
    socket_bad_port,
    socket_bad_type,
    socket_dgram_is_connected,
    socket_dgram_not_connected,
    socket_dgram_not_running,
    ip_blocked,
    invalid_fd_type,
    invalid_module_specifier,
    module_not_found,
    unsupported_dir_import,
    unsupported_resolve_request,
    ipc_channel_closed,
    ipc_disconnected,
    invalid_handle_type,
    worker_not_running,
    worker_path,
    worker_unserializable_error,
    worker_init_failed,
    worker_invalid_exec_argv,
    not_building_snapshot,
    buffer_too_large,
    trailing_junk_after_stream_end,
    message_template,
    http2_invalid_setting_value,
    http2_stream_cancel,
    import_attribute_unsupported,
    invalid_char,
};

//
// Fills node:internal/errors' exports from the shared state create_errors makes, in the
// order the JavaScript module exported them. The module has no dependencies: inspect
// comes from the runtime.
//
pub fn evaluate_errors(rt: *Runtime, index: u64) Thrown!void {
    const state = try create_errors(rt);
    assert(value_module.is_object(state));
    assert(export_names.len == 82);
    for (export_names) |name| {
        const value = try node_shared.state_get(rt, state, name);
        assert(value != value_module.empty_value);
        try node_modules.set_export(rt, index, name, value);
    }
}

//
// Makes every export of node:internal/errors, in the order the JavaScript module
// defined them, keeping each in the shared state under its export name, and returns the
// state. The base constructors Error, TypeError and RangeError are read from the global
// object as each class is defined, as the JavaScript module read them, so a program
// that replaced one before this module evaluates gets classes extending the replacement.
//
pub fn create_errors(rt: *Runtime) Thrown!Value {
    const state = node_shared.make_state(rt);
    assert(value_module.is_object(state));
    const describe = make_function(rt, state, describe_received_body, "describeReceived", 1);
    node_shared.state_set(rt, state, "describeReceived", describe);
    const invalid_arg_type = try make_node_error(
        rt,
        state,
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        .invalid_arg_type,
    );
    node_shared.state_set(rt, state, "ERR_INVALID_ARG_TYPE", invalid_arg_type);
    const out_of_range = try make_node_error(
        rt,
        state,
        "RangeError",
        "ERR_OUT_OF_RANGE",
        .out_of_range,
    );
    node_shared.state_set(rt, state, "ERR_OUT_OF_RANGE", out_of_range);
    const invalid_arg_value = try make_node_error(
        rt,
        state,
        "TypeError",
        "ERR_INVALID_ARG_VALUE",
        .invalid_arg_value,
    );
    node_shared.state_set(rt, state, "ERR_INVALID_ARG_VALUE", invalid_arg_value);
    const unhandled = try make_node_error(
        rt,
        state,
        "Error",
        "ERR_UNHANDLED_ERROR",
        .unhandled_error,
    );
    node_shared.state_set(rt, state, "ERR_UNHANDLED_ERROR", unhandled);
    const missing_args = try make_node_error(
        rt,
        state,
        "TypeError",
        "ERR_MISSING_ARGS",
        .missing_args,
    );
    node_shared.state_set(rt, state, "ERR_MISSING_ARGS", missing_args);
    const invalid_this = try make_node_error(
        rt,
        state,
        "TypeError",
        "ERR_INVALID_THIS",
        .invalid_this,
    );
    node_shared.state_set(rt, state, "ERR_INVALID_THIS", invalid_this);
    const illegal = try make_node_error(
        rt,
        state,
        "TypeError",
        "ERR_ILLEGAL_CONSTRUCTOR",
        .illegal_constructor,
    );
    node_shared.state_set(rt, state, "ERR_ILLEGAL_CONSTRUCTOR", illegal);
    const encoding_not_supported = try make_node_error(
        rt,
        state,
        "RangeError",
        "ERR_ENCODING_NOT_SUPPORTED",
        .encoding_not_supported,
    );
    node_shared.state_set(rt, state, "ERR_ENCODING_NOT_SUPPORTED", encoding_not_supported);
    const encoding_invalid = try make_node_error(
        rt,
        state,
        "TypeError",
        "ERR_ENCODING_INVALID_ENCODED_DATA",
        .encoding_invalid_encoded_data,
    );
    node_shared.state_set(rt, state, "ERR_ENCODING_INVALID_ENCODED_DATA", encoding_invalid);
    const falsy = try make_node_error(
        rt,
        state,
        "Error",
        "ERR_FALSY_VALUE_REJECTION",
        .falsy_value_rejection,
    );
    node_shared.state_set(rt, state, "ERR_FALSY_VALUE_REJECTION", falsy);
    const invalid_mime = try make_node_error(
        rt,
        state,
        "TypeError",
        "ERR_INVALID_MIME_SYNTAX",
        .invalid_mime_syntax,
    );
    node_shared.state_set(rt, state, "ERR_INVALID_MIME_SYNTAX", invalid_mime);
    const parse_invalid_value = try make_node_error(
        rt,
        state,
        "TypeError",
        "ERR_PARSE_ARGS_INVALID_OPTION_VALUE",
        .parse_args_invalid_option_value,
    );
    node_shared.state_set(rt, state, "ERR_PARSE_ARGS_INVALID_OPTION_VALUE", parse_invalid_value);
    const parse_positional = try make_node_error(
        rt,
        state,
        "TypeError",
        "ERR_PARSE_ARGS_UNEXPECTED_POSITIONAL",
        .parse_args_unexpected_positional,
    );
    node_shared.state_set(rt, state, "ERR_PARSE_ARGS_UNEXPECTED_POSITIONAL", parse_positional);
    const parse_unknown = try make_node_error(
        rt,
        state,
        "TypeError",
        "ERR_PARSE_ARGS_UNKNOWN_OPTION",
        .parse_args_unknown_option,
    );
    node_shared.state_set(rt, state, "ERR_PARSE_ARGS_UNKNOWN_OPTION", parse_unknown);
    const throttled = try make_node_error(rt, state, "Error", "ERR_THROTTLED", .throttled);
    node_shared.state_set(rt, state, "ERR_THROTTLED", throttled);
    const buffer_bounds = try make_node_error(
        rt,
        state,
        "RangeError",
        "ERR_BUFFER_OUT_OF_BOUNDS",
        .buffer_out_of_bounds,
    );
    node_shared.state_set(rt, state, "ERR_BUFFER_OUT_OF_BOUNDS", buffer_bounds);
    const buffer_size = try make_node_error(
        rt,
        state,
        "RangeError",
        "ERR_INVALID_BUFFER_SIZE",
        .invalid_buffer_size,
    );
    node_shared.state_set(rt, state, "ERR_INVALID_BUFFER_SIZE", buffer_size);
    const invalid_state = try make_node_error(
        rt,
        state,
        "Error",
        "ERR_INVALID_STATE",
        .invalid_state,
    );
    node_shared.state_set(rt, state, "ERR_INVALID_STATE", invalid_state);
    const invalid_state_type = try make_node_error(
        rt,
        state,
        "TypeError",
        "ERR_INVALID_STATE",
        .invalid_state,
    );
    try node_shared.set_property(rt, invalid_state, "TypeError", invalid_state_type);
    const invalid_state_range = try make_node_error(
        rt,
        state,
        "RangeError",
        "ERR_INVALID_STATE",
        .invalid_state,
    );
    try node_shared.set_property(rt, invalid_state, "RangeError", invalid_state_range);
    const generic = make_function(rt, state, generic_node_error_body, "genericNodeError", 2);
    node_shared.state_set(rt, state, "genericNodeError", generic);
    const validate_buffer_fn = make_function(rt, state, validate_buffer_body, "validateBuffer", 1);
    node_shared.state_set(rt, state, "validateBuffer", validate_buffer_fn);
    const unknown_encoding = try make_node_error(
        rt,
        state,
        "TypeError",
        "ERR_UNKNOWN_ENCODING",
        .unknown_encoding,
    );
    node_shared.state_set(rt, state, "ERR_UNKNOWN_ENCODING", unknown_encoding);
    const abort_error = try create_abort_error(rt, state);
    node_shared.state_set(rt, state, "AbortError", abort_error);
    const validate_number_fn = make_function(rt, state, validate_number_body, "validateNumber", 2);
    node_shared.state_set(rt, state, "validateNumber", validate_number_fn);
    const validate_integer_fn = make_function(
        rt,
        state,
        validate_integer_body,
        "validateInteger",
        2,
    );
    node_shared.state_set(rt, state, "validateInteger", validate_integer_fn);
    const validate_string_fn = make_function(rt, state, validate_string_body, "validateString", 2);
    node_shared.state_set(rt, state, "validateString", validate_string_fn);
    const validate_one_of_fn = make_function(rt, state, validate_one_of_body, "validateOneOf", 3);
    node_shared.state_set(rt, state, "validateOneOf", validate_one_of_fn);
    const validate_array_fn = make_function(rt, state, validate_array_body, "validateArray", 2);
    node_shared.state_set(rt, state, "validateArray", validate_array_fn);
    const validate_string_array_fn = make_function(
        rt,
        state,
        validate_string_array_body,
        "validateStringArray",
        2,
    );
    node_shared.state_set(rt, state, "validateStringArray", validate_string_array_fn);
    const validate_boolean_array_fn = make_function(
        rt,
        state,
        validate_boolean_array_body,
        "validateBooleanArray",
        2,
    );
    node_shared.state_set(rt, state, "validateBooleanArray", validate_boolean_array_fn);
    const validate_union_fn = make_function(rt, state, validate_union_body, "validateUnion", 3);
    node_shared.state_set(rt, state, "validateUnion", validate_union_fn);
    const validate_boolean_fn = make_function(
        rt,
        state,
        validate_boolean_body,
        "validateBoolean",
        2,
    );
    node_shared.state_set(rt, state, "validateBoolean", validate_boolean_fn);
    const validate_function_fn = make_function(
        rt,
        state,
        validate_function_body,
        "validateFunction",
        2,
    );
    node_shared.state_set(rt, state, "validateFunction", validate_function_fn);
    node_shared.state_set(rt, state, "kValidateObjectNone", value_module.from_number(0));
    node_shared.state_set(rt, state, "kValidateObjectAllowNullable", value_module.from_number(1));
    node_shared.state_set(rt, state, "kValidateObjectAllowArray", value_module.from_number(2));
    node_shared.state_set(rt, state, "kValidateObjectAllowFunction", value_module.from_number(4));
    node_shared.state_set(rt, state, "kValidateObjectAllowObjects", value_module.from_number(6));
    node_shared.state_set(rt, state, "kValidateObjectAllowObjectsAndNull", value_module.from_number(7));
    const validate_object_fn = make_function(rt, state, validate_object_body, "validateObject", 2);
    node_shared.state_set(rt, state, "validateObject", validate_object_fn);
    const validate_abort_fn = make_function(
        rt,
        state,
        validate_abort_signal_body,
        "validateAbortSignal",
        2,
    );
    node_shared.state_set(rt, state, "validateAbortSignal", validate_abort_fn);
    const validate_this_fn = make_function(rt, state, validate_this_internal_field_body, "validateThisInternalField", 3);
    node_shared.state_set(rt, state, "validateThisInternalField", validate_this_fn);
    const validate_uint32_fn = make_function(rt, state, validate_uint32_body, "validateUint32", 2);
    node_shared.state_set(rt, state, "validateUint32", validate_uint32_fn);
    const writable_fn = make_function(rt, state, is_error_stack_trace_limit_writable_body, "isErrorStackTraceLimitWritable", 0);
    node_shared.state_set(rt, state, "isErrorStackTraceLimitWritable", writable_fn);
    // const kEnhanceStackBeforeInspector = Symbol('kEnhanceStackBeforeInspector'): the key of
    // the function node:events puts on an unhandled 'error' event's error, which the
    // fatalExceptionStackEnhancers.beforeInspector of errors.js calls before the error is
    // printed.
    const enhance = symbol.create_symbol(rt, string.string_from_latin1(rt, "kEnhanceStackBeforeInspector"));
    node_shared.state_set(rt, state, "kEnhanceStackBeforeInspector", enhance);
    const invalid_return = try make_node_error(
        rt,
        state,
        "TypeError",
        "ERR_INVALID_RETURN_VALUE",
        .invalid_return_value,
    );
    node_shared.state_set(rt, state, "ERR_INVALID_RETURN_VALUE", invalid_return);
    const construct_call = try make_node_error(
        rt,
        state,
        "TypeError",
        "ERR_CONSTRUCT_CALL_REQUIRED",
        .construct_call_required,
    );
    node_shared.state_set(rt, state, "ERR_CONSTRUCT_CALL_REQUIRED", construct_call);
    const ambiguous = try make_node_error(
        rt,
        state,
        "TypeError",
        "ERR_AMBIGUOUS_ARGUMENT",
        .ambiguous_argument,
    );
    node_shared.state_set(rt, state, "ERR_AMBIGUOUS_ARGUMENT", ambiguous);
    const invalid_timestamp = try make_node_error(
        rt,
        state,
        "TypeError",
        "ERR_PERFORMANCE_INVALID_TIMESTAMP",
        .performance_invalid_timestamp,
    );
    node_shared.state_set(rt, state, "ERR_PERFORMANCE_INVALID_TIMESTAMP", invalid_timestamp);
    const invalid_measure = try make_node_error(
        rt,
        state,
        "TypeError",
        "ERR_PERFORMANCE_MEASURE_INVALID_OPTIONS",
        .performance_measure_invalid_options,
    );
    node_shared.state_set(rt, state, "ERR_PERFORMANCE_MEASURE_INVALID_OPTIONS", invalid_measure);
    const not_in_sea = try make_node_error(
        rt,
        state,
        "Error",
        "ERR_NOT_IN_SINGLE_EXECUTABLE_APPLICATION",
        .not_in_single_executable_application,
    );
    node_shared.state_set(rt, state, "ERR_NOT_IN_SINGLE_EXECUTABLE_APPLICATION", not_in_sea);
    const category_required = try make_node_error(
        rt,
        state,
        "TypeError",
        "ERR_TRACE_EVENTS_CATEGORY_REQUIRED",
        .trace_events_category_required,
    );
    node_shared.state_set(rt, state, "ERR_TRACE_EVENTS_CATEGORY_REQUIRED", category_required);
    const worker_errors = [_]struct { name: []const u8, format: Format }{
        .{ .name = "ERR_WORKER_MESSAGING_ERRORED", .format = .worker_messaging_errored },
        .{ .name = "ERR_WORKER_MESSAGING_FAILED", .format = .worker_messaging_failed },
        .{ .name = "ERR_WORKER_MESSAGING_SAME_THREAD", .format = .worker_messaging_same_thread },
        .{ .name = "ERR_WORKER_MESSAGING_TIMEOUT", .format = .worker_messaging_timeout },
    };
    for (worker_errors) |entry| {
        const made = try make_node_error(rt, state, "Error", entry.name, entry.format);
        node_shared.state_set(rt, state, entry.name, made);
    }
    // The errors node:dgram throws, in the order node:internal/errors defines
    // them, each with node's base class.
    const socket_errors = [_]struct { name: []const u8, base: []const u8, format: Format }{
        .{ .name = "ERR_SOCKET_ALREADY_BOUND", .base = "Error", .format = .socket_already_bound },
        .{ .name = "ERR_SOCKET_BAD_BUFFER_SIZE", .base = "TypeError", .format = .socket_bad_buffer_size },
        .{ .name = "ERR_SOCKET_BAD_PORT", .base = "RangeError", .format = .socket_bad_port },
        .{ .name = "ERR_SOCKET_BAD_TYPE", .base = "TypeError", .format = .socket_bad_type },
        .{ .name = "ERR_SOCKET_DGRAM_IS_CONNECTED", .base = "Error", .format = .socket_dgram_is_connected },
        .{ .name = "ERR_SOCKET_DGRAM_NOT_CONNECTED", .base = "Error", .format = .socket_dgram_not_connected },
        .{ .name = "ERR_SOCKET_DGRAM_NOT_RUNNING", .base = "Error", .format = .socket_dgram_not_running },
        .{ .name = "ERR_IP_BLOCKED", .base = "Error", .format = .ip_blocked },
        .{ .name = "ERR_INVALID_FD_TYPE", .base = "TypeError", .format = .invalid_fd_type },
    };
    for (socket_errors) |entry| {
        const made = try make_node_error(rt, state, entry.base, entry.name, entry.format);
        node_shared.state_set(rt, state, entry.name, made);
    }
    // The module loader's errors, which module.findPackageJSON throws, with the base
    // classes node's lib/internal/errors.js gives them.
    const loader_errors = [_]struct { base: []const u8, name: []const u8, format: Format }{
        .{ .base = "TypeError", .name = "ERR_INVALID_MODULE_SPECIFIER", .format = .invalid_module_specifier },
        .{ .base = "Error", .name = "ERR_MODULE_NOT_FOUND", .format = .module_not_found },
        .{ .base = "Error", .name = "ERR_UNSUPPORTED_DIR_IMPORT", .format = .unsupported_dir_import },
        .{ .base = "TypeError", .name = "ERR_UNSUPPORTED_RESOLVE_REQUEST", .format = .unsupported_resolve_request },
    };
    for (loader_errors) |entry| {
        const made = try make_node_error(rt, state, entry.base, entry.name, entry.format);
        node_shared.state_set(rt, state, entry.name, made);
    }
    // The errors of node's child_process IPC channel, cluster and Worker, with the base
    // class each E() call in lib/internal/errors.js gives it.
    const process_errors = [_]struct { name: []const u8, base: []const u8, format: Format }{
        .{ .name = "ERR_IPC_CHANNEL_CLOSED", .base = "Error", .format = .ipc_channel_closed },
        .{ .name = "ERR_IPC_DISCONNECTED", .base = "Error", .format = .ipc_disconnected },
        .{ .name = "ERR_INVALID_HANDLE_TYPE", .base = "TypeError", .format = .invalid_handle_type },
        .{ .name = "ERR_WORKER_NOT_RUNNING", .base = "Error", .format = .worker_not_running },
        .{ .name = "ERR_WORKER_PATH", .base = "TypeError", .format = .worker_path },
        .{
            .name = "ERR_WORKER_UNSERIALIZABLE_ERROR",
            .base = "Error",
            .format = .worker_unserializable_error,
        },
        .{ .name = "ERR_WORKER_INIT_FAILED", .base = "Error", .format = .worker_init_failed },
        .{
            .name = "ERR_WORKER_INVALID_EXEC_ARGV",
            .base = "Error",
            .format = .worker_invalid_exec_argv,
        },
    };
    for (process_errors) |entry| {
        const made = try make_node_error(rt, state, entry.base, entry.name, entry.format);
        node_shared.state_set(rt, state, entry.name, made);
    }
    // The error lib/internal/v8/startup_snapshot.js throws when a program not building a
    // startup snapshot adds a snapshot callback.
    const not_building = try make_node_error(rt, state, "Error", "ERR_NOT_BUILDING_SNAPSHOT", .not_building_snapshot);
    node_shared.state_set(rt, state, "ERR_NOT_BUILDING_SNAPSHOT", not_building);
    const buffer_too_large = try make_node_error(rt, state, "RangeError", "ERR_BUFFER_TOO_LARGE", .buffer_too_large);
    node_shared.state_set(rt, state, "ERR_BUFFER_TOO_LARGE", buffer_too_large);
    const trailing_junk = try make_node_error(rt, state, "TypeError", "ERR_TRAILING_JUNK_AFTER_STREAM_END", .trailing_junk_after_stream_end);
    node_shared.state_set(rt, state, "ERR_TRAILING_JUNK_AFTER_STREAM_END", trailing_junk);
    try create_codes(rt, state);
    const inspect_fn = define.create_function(rt, inspect_body, define.key_of(rt, "inspect"), 1);
    assert(object.is_callable(inspect_fn));
    assert(!object.is_constructor(inspect_fn));
    node_shared.state_set(rt, state, "inspect", inspect_fn);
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
// Makes one coded error class: a subclass of the global constructor `base_name` whose
// instances carry `code` and whose message `format` builds from the constructor's
// arguments. The class takes its base's name, read from the base after the class is
// made as the JavaScript module read it, so an instance's constructor.name is, say,
// TypeError, and its toString gives "Name [code]: message".
//
pub fn make_node_error(
    rt: *Runtime,
    state: Value,
    base_name: []const u8,
    code: []const u8,
    format: Format,
) Thrown!Value {
    assert(base_name.len > 0);
    assert(code.len > 0);
    assert(value_module.is_object(state));
    const base = try node_shared.read_global(rt, base_name);
    const class_state = node_shared.make_state(rt);
    node_shared.state_set(rt, class_state, "moduleState", state);
    node_shared.state_set(rt, class_state, "code", text(rt, code));
    node_shared.state_set(rt, class_state, "base", base);
    const format_number = value_module.from_number(@floatFromInt(@intFromEnum(format)));
    node_shared.state_set(rt, class_state, "format", format_number);
    const prototype = try class_prototype(rt, base);
    const parent = try class_parent(rt, base);
    const constructor = node_shared.create_class(
        rt,
        node_error_constructor,
        base_name,
        0,
        prototype,
        parent,
        class_state,
    );
    _ = node_shared.define_method_on(
        rt,
        prototype,
        "toString",
        node_error_to_string,
        0,
        class_state,
        false,
    );
    const name = try node_shared.property(rt, base, "name");
    node_shared.define_data(rt, constructor, "name", name, attribute.configurable);
    assert(object.is_constructor(constructor));
    return constructor;
}

//
// Returns the prototype object of a class extending `base`: an object whose prototype
// is the base's prototype property when that is an object, Object.prototype when it is
// not, and null when the base is null, as a class definition makes it. Reading the
// prototype property runs a getter the base carries, as the class definition did.
//
pub fn class_prototype(rt: *Runtime, base: Value) Thrown!Value {
    assert(base != value_module.empty_value);
    assert(base != value_module.exception_value);
    if (base == value_module.null_value) {
        return object.create_object(rt, value_module.null_value);
    }
    var prototype = try node_shared.property(rt, base, "prototype");
    if (!value_module.is_object(prototype)) {
        prototype = runtime_state.intrinsic(rt, .object_prototype);
    }
    assert(value_module.is_object(prototype));
    return object.create_object(rt, prototype);
}

//
// Returns the constructor a class extending `base` has as its own prototype: the base
// itself, or 0 for Function.prototype when the base is null. A base that is neither
// throws the TypeError a class definition throws for it.
//
pub fn class_parent(rt: *Runtime, base: Value) Thrown!Value {
    assert(base != value_module.empty_value);
    assert(base != value_module.exception_value);
    if (base == value_module.null_value) {
        return 0;
    }
    if (!object.is_constructor(base)) {
        return errors.throw_type_error(
            rt,
            "Class extends value is not a constructor or null",
        );
    }
    assert(value_module.is_object(base));
    return base;
}

//
// The constructor of a coded error class: builds the message from the arguments with
// the class's format, makes the error with the base constructor and the call's
// new.target, as super(message) did, and assigns the code. Called without new it
// throws naming NodeError, the class binding's name in the JavaScript module.
//
pub fn node_error_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "NodeError");
    const class_state = node_shared.state_of(call);
    const format = try format_of(rt, class_state);
    const code = try node_shared.state_get(rt, class_state, "code");
    const message = switch (format) {
        .message_template => try template_message(rt, code, call.arguments),
        else => try format_message(rt, format, call.arguments),
    };
    const base = try node_shared.state_get(rt, class_state, "base");
    const made = try function.construct(rt, base, &.{message}, call.new_target);
    if (!value_module.is_object(made)) {
        return errors.throw_type_error(
            rt,
            "Derived constructors may only return object or undefined",
        );
    }
    try set_message_function_properties(rt, format, call.arguments, made);
    try node_shared.set_property(rt, made, "code", code);
    try set_url_property(rt, format, call.arguments, made);
    assert(value_module.is_object(made));
    return made;
}

//
// Gives the error `made` the url property the message functions of ERR_MODULE_NOT_FOUND
// and ERR_UNSUPPORTED_DIR_IMPORT set on it with setOwnProperty: ERR_MODULE_NOT_FOUND's third
// argument as a string when it is truthy, and ERR_UNSUPPORTED_DIR_IMPORT's third argument as
// it is. node's class field puts code on the error before the message function runs, so
// url follows code, as it does here. Other formats set nothing.
//
pub fn set_url_property(rt: *Runtime, format: Format, arguments: []const Value, made: Value) Thrown!void {
    assert(value_module.is_object(made));
    const exact_url = argument_at(arguments, 2);
    switch (format) {
        .module_not_found => {
            if (conversions.to_boolean(exact_url)) {
                const url_text = try to_text(rt, exact_url);
                node_shared.define_data(rt, made, "url", url_text, attribute.default_data);
            }
        },
        .unsupported_dir_import => {
            node_shared.define_data(rt, made, "url", exact_url, attribute.default_data);
        },
        else => {},
    }
}

//
// Returns which message format the coded error class holding `class_state` builds.
//
pub fn format_of(rt: *Runtime, class_state: Value) Thrown!Format {
    assert(value_module.is_object(class_state));
    const held = try node_shared.state_get(rt, class_state, "format");
    assert(value_module.is_number(held));
    const number = value_module.to_number_unchecked(held);
    assert(number >= 0);
    // The last format is the largest, whichever was added last.
    const last = @typeInfo(Format).@"enum".fields.len - 1;
    assert(number <= @as(f64, @floatFromInt(last)));
    assert(number <= @as(f64, @floatFromInt(@intFromEnum(Format.invalid_char))));
    return @enumFromInt(@as(u8, @intFromFloat(number)));
}

//
// A coded error's toString: "Name [code]: message", reading name and message from
// `this`, as the class method did, with the code the class was made with.
//
pub fn node_error_to_string(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const class_state = node_shared.state_of(call);
    const name = try node_shared.property(rt, call.this, "name");
    const code = try node_shared.state_get(rt, class_state, "code");
    const message = try node_shared.property(rt, call.this, "message");
    assert(value_module.is_string(code));
    return join_pieces(rt, &.{
        try to_text(rt, name),
        text(rt, " ["),
        code,
        text(rt, "]: "),
        try to_text(rt, message),
    });
}

//
// Makes the AbortError class, extending the global Error read as the class is defined,
// holding the shared state and the base constructor in its state object for its
// constructor to throw ERR_INVALID_ARG_TYPE through and to make the error with.
//
pub fn create_abort_error(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const base = try node_shared.read_global(rt, "Error");
    const class_state = node_shared.make_state(rt);
    node_shared.state_set(rt, class_state, "moduleState", state);
    node_shared.state_set(rt, class_state, "base", base);
    const prototype = try class_prototype(rt, base);
    const parent = try class_parent(rt, base);
    const constructor = node_shared.create_class(
        rt,
        abort_error_constructor,
        "AbortError",
        0,
        prototype,
        parent,
        class_state,
    );
    assert(object.is_constructor(constructor));
    assert(value_module.is_object(prototype));
    return constructor;
}

//
// The AbortError constructor: an Error with the given message, or "The operation was
// aborted", and the options given to the Error constructor for its cause, carrying the
// code ABORT_ERR and the name AbortError as assigned properties. Options that are
// neither undefined nor of type object throw ERR_INVALID_ARG_TYPE before the error is
// made, as the JavaScript constructor checked them before super.
//
pub fn abort_error_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "AbortError");
    const class_state = node_shared.state_of(call);
    var message = argument(call, 0);
    if (message == undefined_value) {
        message = text(rt, "The operation was aborted");
    }
    const options = argument(call, 1);
    if (options != undefined_value) {
        if (!has_type_object(options)) {
            const state = try node_shared.state_get(rt, class_state, "moduleState");
            const name = text(rt, "options");
            return throw_invalid_arg_type(rt, state, name, text(rt, "Object"), options);
        }
    }
    const base = try node_shared.state_get(rt, class_state, "base");
    const made = try function.construct(rt, base, &.{ message, options }, call.new_target);
    if (!value_module.is_object(made)) {
        return errors.throw_type_error(
            rt,
            "Derived constructors may only return object or undefined",
        );
    }
    try node_shared.set_property(rt, made, "code", text(rt, "ABORT_ERR"));
    try node_shared.set_property(rt, made, "name", text(rt, "AbortError"));
    assert(value_module.is_object(made));
    return made;
}

//
// describeReceived(value): how node describes a value it did not expect, for the
// messages of ERR_INVALID_ARG_TYPE and the modules that import it.
//
pub fn describe_received_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    _ = node_shared.state_of(call);
    const described = try describe_received(rt, argument(call, 0));
    assert(value_module.is_string(described));
    return node_shared.finish_construct(made, described);
}

//
// Returns how node describes a value it did not expect: its type and value for a
// primitive, a function's name, an object's constructor name when it has one, and the
// inspected form otherwise. A long string is cut to 25 code units and an ellipsis.
//
pub fn describe_received(rt: *Runtime, value: Value) Thrown!Value {
    assert(value != value_module.empty_value);
    assert(value != value_module.exception_value);
    if (value == value_module.null_value) {
        return text(rt, "null");
    }
    if (value == undefined_value) {
        return text(rt, "undefined");
    }
    if (value_module.is_bigint(value)) {
        return join_pieces(rt, &.{
            text(rt, "type bigint ("),
            try to_text(rt, value),
            text(rt, "n)"),
        });
    }
    if (value_module.is_number(value)) {
        const number = value_module.to_number_unchecked(value);
        if (number == 0) {
            if (std.math.signbit(number)) {
                return text(rt, "type number (-0)");
            }
            return text(rt, "type number (0)");
        }
        return join_pieces(rt, &.{
            text(rt, "type number ("),
            try to_text(rt, value),
            text(rt, ")"),
        });
    }
    if (value_module.is_boolean(value)) {
        return join_pieces(rt, &.{
            text(rt, "type boolean ("),
            try to_text(rt, value),
            text(rt, ")"),
        });
    }
    if (value_module.is_symbol(value)) {
        const shown = try call_global(rt, "String", &.{value});
        return join_pieces(rt, &.{
            text(rt, "type symbol ("),
            try to_text(rt, shown),
            text(rt, ")"),
        });
    }
    if (object.is_callable(value)) {
        const name = try node_shared.property(rt, value, "name");
        return join_pieces(rt, &.{
            text(rt, "function "),
            try to_text(rt, name),
        });
    }
    if (node_shared.has_object_type(value)) {
        const constructor = try node_shared.property(rt, value, "constructor");
        if (conversions.to_boolean(constructor)) {
            const key = define.key_of(rt, "name");
            if (try operators.has_property_operator(rt, key, constructor)) {
                const again = try node_shared.property(rt, value, "constructor");
                const name = try node_shared.property(rt, again, "name");
                return join_pieces(rt, &.{
                    text(rt, "an instance of "),
                    try to_text(rt, name),
                });
            }
        }
        return inspect_one(rt, value);
    }
    assert(value_module.is_string(value));
    var shown = value;
    if (string.length_of(shown) > 28) {
        shown = try join_pieces(rt, &.{
            string.substring(rt, shown, 0, 25),
            text(rt, "..."),
        });
    }
    if (!contains_unit(rt, shown, '\'')) {
        return join_pieces(rt, &.{
            text(rt, "type string ('"),
            shown,
            text(rt, "')"),
        });
    }
    const quoted = try call_global_method(rt, "JSON", "stringify", &.{shown});
    return join_pieces(rt, &.{
        text(rt, "type string ("),
        try to_text(rt, quoted),
        text(rt, ")"),
    });
}

//
// Returns whether the string `value` holds the code unit `unit`, as includes did for
// the one character the JavaScript module searched for.
//
pub fn contains_unit(rt: *Runtime, value: Value, unit: u16) bool {
    assert(value_module.is_string(value));
    assert(unit > 0);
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
// Joins the elements of the list `items` as node's messages join choices: "a", "a or
// b", or "a, b, or c", with `last` before the final element. The list is one this file
// made, and its elements convert as a join and a template substitution convert them.
//
pub fn join_choices(rt: *Runtime, items: Value, last: []const u8) Thrown!Value {
    assert(value_module.is_object(items));
    assert(last.len > 0);
    const elements = array_module.dense_elements_of(items);
    assert(elements.len > 0);
    if (elements.len > 2) {
        const head = try join_values(rt, elements[0 .. elements.len - 1], ", ");
        return join_pieces(rt, &.{
            head,
            text(rt, ", "),
            text(rt, last),
            text(rt, " "),
            try to_text(rt, elements[elements.len - 1]),
        });
    }
    var separator: [8]u8 = undefined;
    const joined_separator = std.fmt.bufPrint(&separator, " {s} ", .{last}) catch unreachable;
    assert(joined_separator.len == last.len + 2);
    return join_values(rt, elements, joined_separator);
}

//
// Joins `elements` with `separator` between them, as Array.prototype.join does: null
// and undefined give empty text, and every other element converts to a string.
//
pub fn join_values(rt: *Runtime, elements: []const Value, separator: []const u8) Thrown!Value {
    assert(separator.len > 0);
    var joined = text(rt, "");
    for (elements, 0..) |element, index| {
        if (index > 0) {
            joined = try join_pieces(rt, &.{ joined, text(rt, separator) });
        }
        if (element != value_module.null_value) {
            if (element != undefined_value) {
                joined = try join_pieces(rt, &.{ joined, try to_text(rt, element) });
            }
        }
    }
    assert(value_module.is_string(joined));
    return joined;
}

//
// Returns the message of ERR_INVALID_ARG_TYPE for the argument or property `name`,
// which must be one of `expected`, a type name, a class name or other wording, or a
// list of them, and received `actual`. The expected list is read element by element,
// and each element is sorted into types, instances and other wording, as node writes
// them, with Object moving to the instances when a class is named too.
//
pub fn invalid_arg_type_message(
    rt: *Runtime,
    name: Value,
    expected: Value,
    actual: Value,
) Thrown!Value {
    assert(name != value_module.empty_value);
    assert(expected != value_module.empty_value);
    var expected_list = expected;
    if (!try is_array_value(rt, expected)) {
        expected_list = node_shared.make_array(rt);
        array_module.append(rt, expected_list, expected);
    }
    const head = try invalid_arg_type_head(rt, name);
    const types = node_shared.make_array(rt);
    const instances = node_shared.make_array(rt);
    const other = node_shared.make_array(rt);
    var index: u64 = 0;
    while (index < try node_shared.array_length(rt, expected_list)) : (index += 1) {
        const wanted = try element_at(rt, expected_list, index);
        if (type_name_of(rt, wanted)) |lowered| {
            array_module.append(rt, types, text(rt, lowered));
        } else {
            const wanted_text = try to_text(rt, wanted);
            if (is_class_name(rt, wanted_text)) {
                array_module.append(rt, instances, wanted);
            } else {
                array_module.append(rt, other, wanted);
            }
        }
    }
    const settled_types = try move_object_to_instances(rt, types, instances);
    const parts = node_shared.make_array(rt);
    const type_elements = array_module.dense_elements_of(settled_types);
    if (type_elements.len > 1) {
        const choices = try join_choices(rt, settled_types, "or");
        const part = try join_pieces(rt, &.{ text(rt, "one of type "), choices });
        array_module.append(rt, parts, part);
    } else if (type_elements.len == 1) {
        const part = try join_pieces(rt, &.{
            text(rt, "of type "),
            try to_text(rt, type_elements[0]),
        });
        array_module.append(rt, parts, part);
    }
    if (array_module.length_of(instances) > 0) {
        const choices = try join_choices(rt, instances, "or");
        const part = try join_pieces(rt, &.{ text(rt, "an instance of "), choices });
        array_module.append(rt, parts, part);
    }
    const other_elements = array_module.dense_elements_of(other);
    if (other_elements.len > 1) {
        const choices = try join_choices(rt, other, "or");
        const part = try join_pieces(rt, &.{ text(rt, "one of "), choices });
        array_module.append(rt, parts, part);
    } else if (other_elements.len == 1) {
        const first = other_elements[0];
        const lowered = try node_shared.call_method(rt, first, "toLowerCase", &.{});
        if (!operators.strictly_equal(rt, lowered, first)) {
            const part = try join_pieces(rt, &.{ text(rt, "an "), try to_text(rt, first) });
            array_module.append(rt, parts, part);
        } else {
            array_module.append(rt, parts, first);
        }
    }
    const wanted_text = try join_values(rt, array_module.dense_elements_of(parts), " or ");
    const described = try describe_received(rt, actual);
    return join_pieces(rt, &.{
        head,
        text(rt, "must be "),
        wanted_text,
        text(rt, ". Received "),
        described,
    });
}

//
// Returns the opening of an ERR_INVALID_ARG_TYPE message for `name`: the name as it is
// when it ends in " argument", and otherwise the quoted name and whether it names a
// property, when it holds a dot, or an argument. The endsWith and includes calls read
// the methods of `name`, as the JavaScript module called them.
//
pub fn invalid_arg_type_head(rt: *Runtime, name: Value) Thrown!Value {
    assert(name != value_module.empty_value);
    assert(name != value_module.exception_value);
    const suffix = text(rt, " argument");
    const ends = try node_shared.call_method(rt, name, "endsWith", &.{suffix});
    if (conversions.to_boolean(ends)) {
        return join_pieces(rt, &.{
            text(rt, "The "),
            try to_text(rt, name),
            text(rt, " "),
        });
    }
    const name_text = try to_text(rt, name);
    const dotted = try node_shared.call_method(rt, name, "includes", &.{text(rt, ".")});
    var kind = text(rt, "argument");
    if (conversions.to_boolean(dotted)) {
        kind = text(rt, "property");
    }
    assert(value_module.is_string(kind));
    return join_pieces(rt, &.{
        text(rt, "The \""),
        name_text,
        text(rt, "\" "),
        kind,
        text(rt, " "),
    });
}

//
// Returns the lower-case form of `value` when it is one of the type names
// ERR_INVALID_ARG_TYPE writes as "of type ...", and null when it is not. The names are
// the ones the JavaScript module listed, Function and Object among them.
//
pub fn type_name_of(rt: *Runtime, value: Value) ?[]const u8 {
    assert(value != value_module.empty_value);
    if (!value_module.is_string(value)) {
        return null;
    }
    const names = [_][2][]const u8{
        .{ "string", "string" },
        .{ "function", "function" },
        .{ "number", "number" },
        .{ "object", "object" },
        .{ "Function", "function" },
        .{ "Object", "object" },
        .{ "boolean", "boolean" },
        .{ "bigint", "bigint" },
        .{ "symbol", "symbol" },
    };
    for (names) |name| {
        if (string.equals_latin1(rt, value, name[0])) {
            return name[1];
        }
    }
    return null;
}

//
// Returns whether the string `value` is a class name as ERR_INVALID_ARG_TYPE reads one:
// a capital letter followed by letters and digits only.
//
pub fn is_class_name(rt: *Runtime, value: Value) bool {
    assert(value_module.is_string(value));
    const units = string.units_of(rt, value);
    const length = string.units_length(units);
    if (length == 0) {
        return false;
    }
    const first = string.unit_at(units, 0);
    if (first < 'A') {
        return false;
    }
    if (first > 'Z') {
        return false;
    }
    var index: usize = 1;
    while (index < length) : (index += 1) {
        const unit = string.unit_at(units, index);
        const capital = unit >= 'A' and unit <= 'Z';
        const small = unit >= 'a' and unit <= 'z';
        const digit = unit >= '0' and unit <= '9';
        if (!capital) {
            if (!small) {
                if (!digit) {
                    return false;
                }
            }
        }
    }
    return true;
}

//
// Moves "object" out of the `types` list into the `instances` list as "Object", when
// a class is named among the instances, and returns the types list to write. With no
// instance, or no "object" among the types, the types list is returned as it is.
//
pub fn move_object_to_instances(rt: *Runtime, types: Value, instances: Value) Thrown!Value {
    assert(value_module.is_object(types));
    assert(value_module.is_object(instances));
    if (array_module.length_of(instances) == 0) {
        return types;
    }
    const elements = array_module.dense_elements_of(types);
    var position: ?usize = null;
    for (elements, 0..) |element, index| {
        if (value_module.is_string(element)) {
            if (string.equals_latin1(rt, element, "object")) {
                position = index;
                break;
            }
        }
    }
    const found = position orelse {
        return types;
    };
    const settled = node_shared.make_array(rt);
    for (elements, 0..) |element, index| {
        if (index != found) {
            array_module.append(rt, settled, element);
        }
    }
    array_module.append(rt, instances, text(rt, "Object"));
    assert(array_module.length_of(settled) + 1 == elements.len);
    return settled;
}

//
// Puts a _ between each group of three digits of the number text `value`, as node
// writes a large number it received, keeping a leading minus with the first group.
//
pub fn add_numerical_separator(rt: *Runtime, value: Value) Thrown!Value {
    assert(value_module.is_string(value));
    const length = string.length_of(value);
    assert(length > 0);
    var start: u32 = 0;
    const units = string.units_of(rt, value);
    if (string.unit_at(units, 0) == '-') {
        start = 1;
    }
    var result = text(rt, "");
    var index = length;
    while (index >= start + 4) : (index -= 3) {
        const group = string.substring(rt, value, index - 3, index);
        result = try join_pieces(rt, &.{ text(rt, "_"), group, result });
    }
    const head = string.substring(rt, value, 0, index);
    const joined = try join_pieces(rt, &.{ head, result });
    assert(value_module.is_string(joined));
    return joined;
}

//
// Returns the message of ERR_OUT_OF_RANGE for `name`, which must be in `range` and
// received `input`: a large integer or BigInt with _ between its digit groups, and any
// other value inspected.
//
pub fn out_of_range_message(rt: *Runtime, name: Value, range: Value, input: Value) Thrown!Value {
    assert(name != value_module.empty_value);
    assert(range != value_module.empty_value);
    var received = undefined_value;
    const integer = try call_global_method(rt, "Number", "isInteger", &.{input});
    var large_integer = false;
    if (conversions.to_boolean(integer)) {
        const magnitude = try call_global_method(rt, "Math", "abs", &.{input});
        const limit = value_module.from_number(4294967296);
        large_integer = try operators.compare(rt, .greater, magnitude, limit);
    }
    if (large_integer) {
        const shown = try call_global(rt, "String", &.{input});
        received = try add_numerical_separator(rt, try to_text(rt, shown));
    } else if (value_module.is_bigint(input)) {
        const shown = try call_global(rt, "String", &.{input});
        received = try to_text(rt, shown);
        const above = bigint.compare_with_number(input, 4294967296.0);
        const below = bigint.compare_with_number(input, -4294967296.0);
        var large = false;
        if (above) |order| {
            if (order == .gt) {
                large = true;
            }
        }
        if (below) |order| {
            if (order == .lt) {
                large = true;
            }
        }
        if (large) {
            received = try add_numerical_separator(rt, received);
        }
        received = try join_pieces(rt, &.{ received, text(rt, "n") });
    } else {
        received = try inspect_one(rt, input);
    }
    assert(value_module.is_string(received));
    return join_pieces(rt, &.{
        text(rt, "The value of \""),
        try to_text(rt, name),
        text(rt, "\" is out of range. It must be "),
        try to_text(rt, range),
        text(rt, ". Received "),
        received,
    });
}

//
// Builds the message a coded error class of `format` gives its constructor's
// `arguments`, as the format function the JavaScript module passed to makeNodeError
// built it. One format gives the argument itself, for a message the caller wrote in
// full, and the Error constructor converts what it is given.
//
pub fn format_message(rt: *Runtime, format: Format, arguments: []const Value) Thrown!Value {
    assert(arguments.len <= 0xffff_ffff);
    const first = argument_at(arguments, 0);
    const second = argument_at(arguments, 1);
    const third = argument_at(arguments, 2);
    switch (format) {
        .invalid_arg_type => {
            return invalid_arg_type_message(rt, first, second, third);
        },
        .out_of_range => {
            return out_of_range_message(rt, first, second, third);
        },
        .invalid_arg_value => {
            return invalid_arg_value_message(rt, first, second, third);
        },
        .unhandled_error => {
            if (first == undefined_value) {
                return text(rt, "Unhandled error.");
            }
            return join_pieces(rt, &.{
                text(rt, "Unhandled error. ("),
                try to_text(rt, first),
                text(rt, ")"),
            });
        },
        .missing_args => {
            return missing_args_message(rt, arguments);
        },
        .invalid_this => {
            return join_pieces(rt, &.{
                text(rt, "Value of \"this\" must be of type "),
                try to_text(rt, first),
            });
        },
        .illegal_constructor => {
            return text(rt, "Illegal constructor");
        },
        .encoding_not_supported => {
            return join_pieces(rt, &.{
                text(rt, "The \""),
                try to_text(rt, first),
                text(rt, "\" encoding is not supported"),
            });
        },
        .encoding_invalid_encoded_data => {
            return join_pieces(rt, &.{
                text(rt, "The encoded data was not valid for encoding "),
                try to_text(rt, first),
            });
        },
        .falsy_value_rejection => {
            return text(rt, "Promise was rejected with falsy value");
        },
        .invalid_mime_syntax => {
            return invalid_mime_message(rt, first, second, third);
        },
        .parse_args_invalid_option_value => {
            return first;
        },
        .parse_args_unexpected_positional => {
            return join_pieces(rt, &.{
                text(rt, "Unexpected argument '"),
                try to_text(rt, first),
                text(rt, "'. This command does not take positional arguments"),
            });
        },
        .parse_args_unknown_option => {
            return unknown_option_message(rt, first, second);
        },
        .throttled => {
            return text(rt, "The call was dropped by the throttled function");
        },
        .buffer_out_of_bounds => {
            if (conversions.to_boolean(first)) {
                return join_pieces(rt, &.{
                    text(rt, "\""),
                    try to_text(rt, first),
                    text(rt, "\" is outside of buffer bounds"),
                });
            }
            return text(rt, "Attempt to access memory outside buffer bounds");
        },
        .invalid_buffer_size => {
            return join_pieces(rt, &.{
                text(rt, "Buffer size must be a multiple of "),
                try to_text(rt, first),
            });
        },
        .invalid_state => {
            return join_pieces(rt, &.{
                text(rt, "Invalid state: "),
                try to_text(rt, first),
            });
        },
        .unknown_encoding => {
            return join_pieces(rt, &.{
                text(rt, "Unknown encoding: "),
                try to_text(rt, first),
            });
        },
        .invalid_return_value => {
            return join_pieces(rt, &.{
                text(rt, "Expected instance of "),
                try to_text(rt, first),
                text(rt, " to be returned from the \""),
                try to_text(rt, second),
                text(rt, "\" function but got "),
                try describe_received(rt, third),
                text(rt, "."),
            });
        },
        .construct_call_required => {
            return join_pieces(rt, &.{
                text(rt, "Class constructor "),
                try to_text(rt, first),
                text(rt, " cannot be invoked without `new`"),
            });
        },
        .ambiguous_argument => {
            return first;
        },
        .performance_invalid_timestamp => {
            return join_pieces(rt, &.{
                try to_text(rt, first),
                text(rt, " is not a valid timestamp"),
            });
        },
        .performance_measure_invalid_options => {
            return try to_text(rt, first);
        },
        .not_in_single_executable_application => {
            return text(rt, "Operation cannot be invoked when not in a single-executable application");
        },
        .trace_events_category_required => {
            return text(rt, "At least one category is required");
        },
        .worker_messaging_errored => {
            return text(rt, "The destination thread threw an error while processing the message");
        },
        .worker_messaging_failed => {
            return text(rt, "Cannot find the destination thread or listener");
        },
        .worker_messaging_same_thread => {
            return text(rt, "Cannot sent a message to the same thread");
        },
        .worker_messaging_timeout => {
            return text(rt, "Sending a message to another thread timed out");
        },
        .ipc_channel_closed => {
            return text(rt, "Channel closed");
        },
        .ipc_disconnected => {
            return text(rt, "IPC channel is already disconnected");
        },
        .invalid_handle_type => {
            return text(rt, "This handle type cannot be sent");
        },
        .socket_already_bound => {
            return text(rt, "Socket is already bound");
        },
        .socket_bad_buffer_size => {
            return text(rt, "Buffer size must be a positive integer");
        },
        .socket_bad_port => {
            // allowZero defaults to true, as node's format function's default
            // parameter gives it, and chooses the operator in the message.
            var operator: []const u8 = ">=";
            if (third != undefined_value and !conversions.to_boolean(third)) {
                operator = ">";
            }
            return join_pieces(rt, &.{
                try to_text(rt, first),
                text(rt, " should be "),
                text(rt, operator),
                text(rt, " 0 and < 65536. Received "),
                try describe_received(rt, second),
                text(rt, "."),
            });
        },
        .socket_bad_type => {
            return text(rt, "Bad socket type specified. Valid types are: udp4, udp6");
        },
        .socket_dgram_is_connected => {
            return text(rt, "Already connected");
        },
        .socket_dgram_not_connected => {
            return text(rt, "Not connected");
        },
        .socket_dgram_not_running => {
            return text(rt, "Not running");
        },
        .not_building_snapshot => {
            return text(rt, "Operation cannot be invoked when not building startup snapshot");
        },
        .buffer_too_large => {
            return join_pieces(rt, &.{
                text(rt, "Cannot create a Buffer larger than "),
                try to_text(rt, first),
                text(rt, " bytes"),
            });
        },
        .trailing_junk_after_stream_end => {
            return text(rt, "Trailing junk found after the end of the compressed stream");
        },
        .ip_blocked => {
            return join_pieces(rt, &.{
                text(rt, "IP("),
                try to_text(rt, first),
                text(rt, ") is blocked by net.BlockList"),
            });
        },
        .invalid_fd_type => {
            return join_pieces(rt, &.{
                text(rt, "Unsupported fd type: "),
                try to_text(rt, first),
            });
        },
        .invalid_module_specifier => {
            // `Invalid module "${request}" ${reason}${base ? ` imported from ${base}` : ''}`
            const head = try join_pieces(rt, &.{
                text(rt, "Invalid module \""),
                try to_text(rt, first),
                text(rt, "\" "),
                try to_text(rt, second),
            });
            if (!conversions.to_boolean(third)) {
                return head;
            }
            return join_pieces(rt, &.{ head, text(rt, " imported from "), try to_text(rt, third) });
        },
        .module_not_found => {
            // `Cannot find ${exactUrl ? 'module' : 'package'} '${path}' imported from ${base}`
            const kind = if (conversions.to_boolean(third)) "module" else "package";
            return join_pieces(rt, &.{
                text(rt, "Cannot find "),
                text(rt, kind),
                text(rt, " '"),
                try to_text(rt, first),
                text(rt, "' imported from "),
                try to_text(rt, second),
            });
        },
        .unsupported_dir_import => {
            return join_pieces(rt, &.{
                text(rt, "Directory import '"),
                try to_text(rt, first),
                text(rt, "' is not supported resolving ES modules imported from "),
                try to_text(rt, second),
            });
        },
        .message_template => {
            // The template formats read the error's code, so node_error_constructor
            // builds their message with template_message instead.
            unreachable;
        },
        .http2_invalid_setting_value => {
            // `Invalid value for setting "${name}": ${actual}`
            return join_pieces(rt, &.{
                text(rt, "Invalid value for setting \""),
                try to_text(rt, first),
                text(rt, "\": "),
                try to_text(rt, second),
            });
        },
        .http2_stream_cancel => {
            // 'The pending stream has been canceled', with ` (caused by: ${error.message})`
            // when the error's message is a string.
            if (!conversions.to_boolean(first)) {
                return text(rt, "The pending stream has been canceled");
            }
            const cause_message = try node_shared.property(rt, first, "message");
            if (!value_module.is_string(cause_message)) {
                return text(rt, "The pending stream has been canceled");
            }
            return join_pieces(rt, &.{
                text(rt, "The pending stream has been canceled (caused by: "),
                cause_message,
                text(rt, ")"),
            });
        },
        .import_attribute_unsupported => {
            // `Import attribute "${attribute}" with value "${value}" is not supported`, with
            // ` in ${url}` when the url is not undefined.
            const head = try join_pieces(rt, &.{
                text(rt, "Import attribute \""),
                try to_text(rt, first),
                text(rt, "\" with value \""),
                try to_text(rt, second),
                text(rt, "\" is not supported"),
            });
            if (third == undefined_value) {
                return head;
            }
            return join_pieces(rt, &.{ head, text(rt, " in "), try to_text(rt, third) });
        },
        .invalid_char => {
            // `Invalid character in ${name}`, with ` ["${field}"]` when field is given.
            if (second == undefined_value) {
                return join_pieces(rt, &.{ text(rt, "Invalid character in "), try to_text(rt, first) });
            }
            return join_pieces(rt, &.{
                text(rt, "Invalid character in "),
                try to_text(rt, first),
                text(rt, " [\""),
                try to_text(rt, second),
                text(rt, "\"]"),
            });
        },
        .unsupported_resolve_request => {
            // 'Failed to resolve module specifier "%s" from "%s": ...', which the loader
            // formats with two strings.
            return join_pieces(rt, &.{
                text(rt, "Failed to resolve module specifier \""),
                try to_text(rt, first),
                text(rt, "\" from \""),
                try to_text(rt, second),
                text(rt, "\": Invalid relative URL or base scheme is not hierarchical."),
            });
        },
        .worker_not_running => {
            return text(rt, "Worker instance not running");
        },
        .worker_path => {
            return worker_path_message(rt, first);
        },
        .worker_unserializable_error => {
            return text(rt, "Serializing an uncaught exception failed");
        },
        .worker_init_failed => {
            return join_pieces(rt, &.{
                text(rt, "Worker initialization failure: "),
                try to_text(rt, first),
            });
        },
        .worker_invalid_exec_argv => {
            // (errors, msg = 'invalid execArgv flags'): the errors joined with ", ".
            var reason = text(rt, "invalid execArgv flags");
            if (second != undefined_value) {
                reason = try to_text(rt, second);
            }
            const joined = try node_shared.call_method(rt, first, "join", &.{text(rt, ", ")});
            return join_pieces(rt, &.{
                text(rt, "Initiated Worker with "),
                reason,
                text(rt, ": "),
                try to_text(rt, joined),
            });
        },
    }
}

//
// Returns the message of ERR_WORKER_PATH for `filename`: node's sentence on what a worker
// filename must be, with a hint for a file: or data: URL given as a string, and the
// filename received.
//
pub fn worker_path_message(rt: *Runtime, filename: Value) Thrown!Value {
    const name = try to_text(rt, filename);
    var file_hint = text(rt, "");
    var data_hint = text(rt, "");
    if (starts_with_text(rt, name, "file://")) {
        file_hint = text(rt, " Wrap file:// URLs with `new URL`.");
    }
    if (starts_with_text(rt, name, "data:text/javascript")) {
        data_hint = text(rt, " Wrap data: URLs with `new URL`.");
    }
    return join_pieces(rt, &.{
        text(rt, "The worker script or module filename must be an absolute path or a " ++
            "relative path starting with './' or '../'."),
        file_hint,
        data_hint,
        text(rt, " Received \""),
        name,
        text(rt, "\""),
    });
}

//
// Returns whether the string `value` starts with the Latin-1 bytes `prefix`, as
// StringPrototypeStartsWith asks.
//
pub fn starts_with_text(rt: *Runtime, value: Value, prefix: []const u8) bool {
    assert(value_module.is_string(value));
    const units = string.units_of(rt, value);
    if (units.latin1) |own| {
        return std.mem.startsWith(u8, own, prefix);
    }
    const wide = units.utf16.?;
    if (wide.len < prefix.len) {
        return false;
    }
    for (prefix, wide[0..prefix.len]) |byte, unit| {
        if (unit != byte) {
            return false;
        }
    }
    return true;
}

//
// Returns argument `index` of a constructor call, or undefined when the call passed
// fewer, as a parameter with no argument reads.
//
pub fn argument_at(arguments: []const Value, index: usize) Value {
    assert(index <= 3);
    if (index < arguments.len) {
        return arguments[index];
    }
    return undefined_value;
}

//
// Returns the message of ERR_INVALID_ARG_VALUE for the argument or property `name`,
// which received `value` and is invalid for `reason`, or "is invalid" with no reason.
// The value is inspected and cut to 128 code units and an ellipsis when longer.
//
pub fn invalid_arg_value_message(
    rt: *Runtime,
    name: Value,
    value: Value,
    reason_given: Value,
) Thrown!Value {
    assert(name != value_module.empty_value);
    var reason = reason_given;
    if (reason == undefined_value) {
        reason = text(rt, "is invalid");
    }
    var shown = try inspect_one(rt, value);
    if (string.length_of(shown) > 128) {
        shown = try join_pieces(rt, &.{
            string.substring(rt, shown, 0, 128),
            text(rt, "..."),
        });
    }
    const dotted = try node_shared.call_method(rt, name, "includes", &.{text(rt, ".")});
    var kind = text(rt, "argument");
    if (conversions.to_boolean(dotted)) {
        kind = text(rt, "property");
    }
    assert(value_module.is_string(shown));
    return join_pieces(rt, &.{
        text(rt, "The "),
        kind,
        text(rt, " '"),
        try to_text(rt, name),
        text(rt, "' "),
        try to_text(rt, reason),
        text(rt, ". Received "),
        shown,
    });
}

//
// Returns the message of ERR_MISSING_ARGS naming each argument in `names` that must be
// specified, quoted, as a list of one, two, or more with "and" before the last.
//
pub fn missing_args_message(rt: *Runtime, names: []const Value) Thrown!Value {
    assert(names.len <= 0xffff_ffff);
    const quoted = node_shared.make_array(rt);
    for (names) |name| {
        const piece = try join_pieces(rt, &.{
            text(rt, "\""),
            try to_text(rt, name),
            text(rt, "\""),
        });
        array_module.append(rt, quoted, piece);
    }
    const elements = array_module.dense_elements_of(quoted);
    var list = text(rt, "");
    if (elements.len == 0) {
        list = text(rt, ", and undefined arguments");
    } else if (elements.len == 1) {
        list = try join_pieces(rt, &.{ try to_text(rt, elements[0]), text(rt, " argument") });
    } else if (elements.len == 2) {
        list = try join_pieces(rt, &.{
            try to_text(rt, elements[0]),
            text(rt, " and "),
            try to_text(rt, elements[1]),
            text(rt, " arguments"),
        });
    } else {
        const head = try join_values(rt, elements[0 .. elements.len - 1], ", ");
        list = try join_pieces(rt, &.{
            head,
            text(rt, ", and "),
            try to_text(rt, elements[elements.len - 1]),
            text(rt, " arguments"),
        });
    }
    assert(value_module.is_string(list));
    return join_pieces(rt, &.{ text(rt, "The "), list, text(rt, " must be specified") });
}

//
// Returns the message of ERR_INVALID_MIME_SYNTAX for a `production` in `str`, naming
// the index where the syntax failed unless the index is -1.
//
pub fn invalid_mime_message(
    rt: *Runtime,
    production: Value,
    str: Value,
    invalid_index: Value,
) Thrown!Value {
    assert(production != value_module.empty_value);
    var at = text(rt, "");
    const minus_one = value_module.from_number(-1);
    if (!operators.strictly_equal(rt, invalid_index, minus_one)) {
        at = try join_pieces(rt, &.{ text(rt, " at "), try to_text(rt, invalid_index) });
    }
    assert(value_module.is_string(at));
    return join_pieces(rt, &.{
        text(rt, "The MIME syntax for a "),
        try to_text(rt, production),
        text(rt, " in \""),
        try to_text(rt, str),
        text(rt, "\" is invalid"),
        at,
    });
}

//
// Returns the message of ERR_PARSE_ARGS_UNKNOWN_OPTION for `option`, with the wording
// that points at `--` when positional arguments are allowed, quoting the option as
// JSON there.
//
pub fn unknown_option_message(rt: *Runtime, option: Value, allow_positionals: Value) Thrown!Value {
    assert(option != value_module.empty_value);
    var suggest = text(rt, "");
    if (conversions.to_boolean(allow_positionals)) {
        const quoted = try call_global_method(rt, "JSON", "stringify", &.{option});
        suggest = try join_pieces(rt, &.{
            text(rt, ". To specify a positional argument starting with a '-', place it at "),
            text(rt, "the end of the command after '--', as in '-- "),
            try to_text(rt, quoted),
        });
    }
    assert(value_module.is_string(suggest));
    return join_pieces(rt, &.{
        text(rt, "Unknown option '"),
        try to_text(rt, option),
        text(rt, "'"),
        suggest,
    });
}

//
// genericNodeError(message, errorProperties): an Error with the given message and the
// extra properties assigned onto it, as node's genericNodeError makes one. The Error
// constructor and Object.assign are read from the global object at call time, as the
// JavaScript module read them.
//
pub fn generic_node_error_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    _ = node_shared.state_of(call);
    const error_constructor = try node_shared.read_global(rt, "Error");
    const message = argument(call, 0);
    const error_value = try function.construct(
        rt,
        error_constructor,
        &.{message},
        error_constructor,
    );
    const properties = argument(call, 1);
    const object_global = try node_shared.read_global(rt, "Object");
    _ = try node_shared.call_method(rt, object_global, "assign", &.{ error_value, properties });
    assert(error_value != value_module.empty_value);
    return node_shared.finish_construct(made, error_value);
}

//
// validateBuffer(buffer, name): throws ERR_INVALID_ARG_TYPE unless `buffer` is a
// Buffer, a TypedArray or a DataView, which ArrayBuffer.isView reports, read from the
// global object at call time as the JavaScript module read it.
//
pub fn validate_buffer_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const buffer = argument(call, 0);
    var name = argument(call, 1);
    if (name == undefined_value) {
        name = text(rt, "buffer");
    }
    const array_buffer = try node_shared.read_global(rt, "ArrayBuffer");
    const view = try node_shared.call_method(rt, array_buffer, "isView", &.{buffer});
    if (!conversions.to_boolean(view)) {
        const expected = node_shared.make_array(rt);
        array_module.append(rt, expected, text(rt, "Buffer"));
        array_module.append(rt, expected, text(rt, "TypedArray"));
        array_module.append(rt, expected, text(rt, "DataView"));
        return throw_invalid_arg_type(rt, state, name, expected, buffer);
    }
    assert(value_module.is_object(buffer));
    return node_shared.finish_construct(made, undefined_value);
}

//
// inspect(value, depth or options): `value` as node's util.inspect gives it, from the
// runtime's own inspect. A
// number is how many levels of nested objects are shown in full instead of node's
// default of 2, and an object is util.inspect's options.
//
pub fn inspect_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const value = argument(call, 0);
    const second = argument(call, 1);
    const gpa = runtime_state.system_allocator(rt);
    var shown: inspect_module.Text = .empty;
    defer shown.deinit(gpa);
    if (value_module.is_object(second)) {
        try inspect_module.inspect_with_options(rt, &shown, value, second);
    } else {
        const depth = inspect_module.depth_limit_of(second);
        try inspect_module.inspect_with_depth(rt, &shown, value, depth);
    }
    const made = string.string_from_wtf8(rt, shown.items);
    assert(value_module.is_string(made));
    return made;
}

//
// Returns `value` inspected with node's default options, as the one-argument inspect
// call in the JavaScript module gave it, for the messages that show a received value.
//
pub fn inspect_one(rt: *Runtime, value: Value) Thrown!Value {
    assert(value != value_module.empty_value);
    assert(value != value_module.exception_value);
    const gpa = runtime_state.system_allocator(rt);
    var shown: inspect_module.Text = .empty;
    defer shown.deinit(gpa);
    try inspect_module.inspect_with_depth(rt, &shown, value, inspect_module.default_depth);
    const made = string.string_from_wtf8(rt, shown.items);
    assert(value_module.is_string(made));
    return made;
}

//
// validateNumber(value, name, min, max): throws ERR_INVALID_ARG_TYPE unless `value` is
// a number, and ERR_OUT_OF_RANGE when it is below `min`, above `max`, or NaN with a
// bound given. A bound that is null or undefined does not count.
//
pub fn validate_number_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const value = argument(call, 0);
    const name = argument(call, 1);
    const min = argument(call, 2);
    const max = argument(call, 3);
    if (!value_module.is_number(value)) {
        return throw_invalid_arg_type(rt, state, name, text(rt, "number"), value);
    }
    const has_min = min != value_module.null_value and min != undefined_value;
    const has_max = max != value_module.null_value and max != undefined_value;
    var out_of_range = false;
    if (has_min) {
        if (try operators.compare(rt, .less, value, min)) {
            out_of_range = true;
        }
    }
    if (!out_of_range) {
        if (has_max) {
            if (try operators.compare(rt, .greater, value, max)) {
                out_of_range = true;
            }
        }
    }
    if (!out_of_range) {
        if (has_min or has_max) {
            const nan = try call_global_method(rt, "Number", "isNaN", &.{value});
            if (conversions.to_boolean(nan)) {
                out_of_range = true;
            }
        }
    }
    if (out_of_range) {
        const range = try number_range_text(rt, min, max, has_min, has_max);
        return throw_out_of_range(rt, state, name, range, value);
    }
    assert(value_module.is_number(value));
    return node_shared.finish_construct(made, undefined_value);
}

//
// Returns the range wording of validateNumber's ERR_OUT_OF_RANGE: ">= min", "<= max",
// or both joined with " && ", for the bounds that count.
//
pub fn number_range_text(
    rt: *Runtime,
    min: Value,
    max: Value,
    has_min: bool,
    has_max: bool,
) Thrown!Value {
    assert(has_min or has_max);
    var range = text(rt, "");
    if (has_min) {
        range = try join_pieces(rt, &.{ range, text(rt, ">= "), try to_text(rt, min) });
    }
    if (has_min) {
        if (has_max) {
            range = try join_pieces(rt, &.{ range, text(rt, " && ") });
        }
    }
    if (has_max) {
        range = try join_pieces(rt, &.{ range, text(rt, "<= "), try to_text(rt, max) });
    }
    assert(value_module.is_string(range));
    return range;
}

//
// validateInteger(value, name, min, max): throws ERR_INVALID_ARG_TYPE unless `value`
// is a number, and ERR_OUT_OF_RANGE unless it is an integer between `min` and `max`,
// which default to Number.MIN_SAFE_INTEGER and Number.MAX_SAFE_INTEGER read from the
// global Number at call time, as the parameter defaults read them.
//
pub fn validate_integer_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const value = argument(call, 0);
    const name = argument(call, 1);
    var min = argument(call, 2);
    if (min == undefined_value) {
        const number_global = try node_shared.read_global(rt, "Number");
        min = try node_shared.property(rt, number_global, "MIN_SAFE_INTEGER");
    }
    var max = argument(call, 3);
    if (max == undefined_value) {
        const number_global = try node_shared.read_global(rt, "Number");
        max = try node_shared.property(rt, number_global, "MAX_SAFE_INTEGER");
    }
    if (!value_module.is_number(value)) {
        return throw_invalid_arg_type(rt, state, name, text(rt, "number"), value);
    }
    const integer = try call_global_method(rt, "Number", "isInteger", &.{value});
    if (!conversions.to_boolean(integer)) {
        return throw_out_of_range(rt, state, name, text(rt, "an integer"), value);
    }
    var out_of_range = try operators.compare(rt, .less, value, min);
    if (!out_of_range) {
        out_of_range = try operators.compare(rt, .greater, value, max);
    }
    if (out_of_range) {
        const range = try join_pieces(rt, &.{
            text(rt, ">= "),
            try to_text(rt, min),
            text(rt, " && <= "),
            try to_text(rt, max),
        });
        return throw_out_of_range(rt, state, name, range, value);
    }
    assert(value_module.is_number(value));
    return node_shared.finish_construct(made, undefined_value);
}

//
// validateUint32(value, name, positive = false) of lib/internal/validators.js: a number, an
// integer, and at least 1 when `positive` is truthy or 0 otherwise and at most 4294967295,
// with ERR_INVALID_ARG_TYPE or ERR_OUT_OF_RANGE in that order.
//
pub fn validate_uint32_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const value = argument(call, 0);
    const name = argument(call, 1);
    if (!value_module.is_number(value)) {
        return throw_invalid_arg_type(rt, state, name, text(rt, "number"), value);
    }
    const number = value_module.to_number_unchecked(value);
    if (!std.math.isFinite(number) or @trunc(number) != number) {
        return throw_out_of_range(rt, state, name, text(rt, "an integer"), value);
    }
    const min: f64 = if (conversions.to_boolean(argument(call, 2))) 1 else 0;
    const max: f64 = 4_294_967_295;
    if (number < min or number > max) {
        const range = try join_pieces(rt, &.{
            text(rt, ">= "),
            try to_text(rt, value_module.from_number(min)),
            text(rt, " && <= "),
            try to_text(rt, value_module.from_number(max)),
        });
        return throw_out_of_range(rt, state, name, range, value);
    }
    return node_shared.finish_construct(made, undefined_value);
}

//
// isErrorStackTraceLimitWritable() of lib/internal/errors.js: whether Error.stackTraceLimit
// can be set: when Error has no such own property, whether Error is extensible, and
// otherwise its descriptor's writable, or whether it has a setter. Node first gives false
// while it builds a startup snapshot; jsn never builds one, so that check is left out.
//
pub fn is_error_stack_trace_limit_writable_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const error_class = runtime_state.intrinsic(rt, .error_constructor);
    var descriptor: object.PropertyDescriptor = .{};
    const found = try object.get_own_property(rt, error_class, define.key_of(rt, "stackTraceLimit"), &descriptor);
    if (!found) {
        return node_shared.finish_construct(made, value_module.from_boolean(try object.is_extensible(rt, error_class)));
    }
    const descriptor_field = object.descriptor_field;
    const writable = if (descriptor.fields & descriptor_field.has_writable != 0)
        descriptor.fields & descriptor_field.writable != 0
    else
        descriptor.setter != undefined_value;
    return node_shared.finish_construct(made, value_module.from_boolean(writable));
}

//
// validateString(value, name): throws ERR_INVALID_ARG_TYPE unless `value` is a string.
//
pub fn validate_string_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const value = argument(call, 0);
    if (!value_module.is_string(value)) {
        const name = argument(call, 1);
        return throw_invalid_arg_type(rt, state, name, text(rt, "string"), value);
    }
    assert(value_module.is_string(value));
    return node_shared.finish_construct(made, undefined_value);
}

//
// validateOneOf(value, name, oneOf): throws ERR_INVALID_ARG_VALUE unless `value` is
// one of the choices in `oneOf`, listing the choices in the message, strings quoted.
// The includes, map and join calls read the methods of `oneOf` and of the mapped list,
// as the JavaScript module called them.
//
pub fn validate_one_of_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const value = argument(call, 0);
    const name = argument(call, 1);
    const one_of = argument(call, 2);
    const included = try node_shared.call_method(rt, one_of, "includes", &.{value});
    if (!conversions.to_boolean(included)) {
        const callback = define.create_function(rt, choice_text_body, text(rt, ""), 1);
        assert(object.is_callable(callback));
        const mapped = try node_shared.call_method(rt, one_of, "map", &.{callback});
        const allowed = try node_shared.call_method(rt, mapped, "join", &.{text(rt, ", ")});
        const reason = try operators.add(rt, text(rt, "must be one of: "), allowed);
        return throw_invalid_arg_value(rt, state, name, value, reason);
    }
    assert(one_of != value_module.empty_value);
    return node_shared.finish_construct(made, undefined_value);
}

//
// The callback validateOneOf maps its choices with: a string choice quoted, and any
// other choice as String(choice) gives it, read from the global object at call time.
//
pub fn choice_text_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const choice = argument(call, 0);
    assert(choice != value_module.empty_value);
    if (value_module.is_string(choice)) {
        return join_pieces(rt, &.{ text(rt, "'"), choice, text(rt, "'") });
    }
    const shown = try call_global(rt, "String", &.{choice});
    assert(shown != value_module.empty_value);
    return shown;
}

//
// validateArray(value, name, minLength): throws ERR_INVALID_ARG_TYPE unless `value` is
// an array, and ERR_INVALID_ARG_VALUE when it holds fewer than `minLength` elements,
// which defaults to 0.
//
pub fn validate_array_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const value = argument(call, 0);
    const name = argument(call, 1);
    var min_length = argument(call, 2);
    if (min_length == undefined_value) {
        min_length = value_module.from_number(0);
    }
    try validate_array(rt, state, value, name, min_length);
    assert(value_module.is_object(value));
    return node_shared.finish_construct(made, undefined_value);
}

//
// Throws as validateArray does, for validateArray itself and for the array validators
// that call it first, as the JavaScript module called its own validateArray.
//
pub fn validate_array(
    rt: *Runtime,
    state: Value,
    value: Value,
    name: Value,
    min_length: Value,
) Thrown!void {
    assert(value_module.is_object(state));
    assert(min_length != value_module.empty_value);
    if (!try is_array_value(rt, value)) {
        return throw_invalid_arg_type(rt, state, name, text(rt, "Array"), value);
    }
    const length = try node_shared.property(rt, value, "length");
    if (try operators.compare(rt, .less, length, min_length)) {
        const reason = try join_pieces(rt, &.{
            text(rt, "must have a length of at least "),
            try to_text(rt, min_length),
        });
        return throw_invalid_arg_value(rt, state, name, value, reason);
    }
    assert(value_module.is_object(value));
}

//
// validateStringArray(value, name): throws as validateArray does unless `value` is an
// array, and ERR_INVALID_ARG_TYPE naming the element unless every element is a string.
// The length is read again for each element, as the loop in the JavaScript module read
// it, and a failing element is read again for the error.
//
pub fn validate_string_array_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const value = argument(call, 0);
    const name = argument(call, 1);
    try validate_array(rt, state, value, name, value_module.from_number(0));
    var index: u64 = 0;
    while (try index_below_length(rt, value, index)) : (index += 1) {
        const element = try element_at(rt, value, index);
        if (!value_module.is_string(element)) {
            const again = try element_at(rt, value, index);
            const element_name = try element_name_text(rt, name, index);
            return throw_invalid_arg_type(rt, state, element_name, text(rt, "string"), again);
        }
    }
    assert(value_module.is_object(value));
    return node_shared.finish_construct(made, undefined_value);
}

//
// validateBooleanArray(value, name): throws as validateArray does unless `value` is an
// array, and ERR_INVALID_ARG_TYPE naming the element unless every element is true or
// false. An element that is not true is read again for the false check, and a failing
// element once more for the error, as the JavaScript module read it.
//
pub fn validate_boolean_array_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const value = argument(call, 0);
    const name = argument(call, 1);
    try validate_array(rt, state, value, name, value_module.from_number(0));
    var index: u64 = 0;
    while (try index_below_length(rt, value, index)) : (index += 1) {
        const element = try element_at(rt, value, index);
        if (element != value_module.true_value) {
            const again = try element_at(rt, value, index);
            if (again != value_module.false_value) {
                const failing = try element_at(rt, value, index);
                const element_name = try element_name_text(rt, name, index);
                const expected = text(rt, "boolean");
                return throw_invalid_arg_type(rt, state, element_name, expected, failing);
            }
        }
    }
    assert(value_module.is_object(value));
    return node_shared.finish_construct(made, undefined_value);
}

//
// Returns whether `index` is below the length of `value`, reading the length property
// for the comparison, as the array validators' loops read it each time round.
//
pub fn index_below_length(rt: *Runtime, value: Value, index: u64) Thrown!bool {
    assert(value_module.is_object(value));
    assert(index <= 0x001f_ffff_ffff_ffff);
    const length = try node_shared.property(rt, value, "length");
    const index_value = value_module.from_number(@floatFromInt(index));
    return operators.compare(rt, .less, index_value, length);
}

//
// Returns element `index` of `value`, as reading it in JavaScript does.
//
pub fn element_at(rt: *Runtime, value: Value, index: u64) Thrown!Value {
    assert(value_module.is_object(value));
    assert(index <= 0x001f_ffff_ffff_ffff);
    if (index <= 0xffff_ffff) {
        return node_shared.array_at(rt, value, index);
    }
    var buffer: [24]u8 = undefined;
    const key = std.fmt.bufPrint(&buffer, "{d}", .{index}) catch unreachable;
    assert(key.len > 0);
    return node_shared.property(rt, value, key);
}

//
// Returns the name of element `index` of the argument `name`, as "name[index]", for
// the errors the array validators throw.
//
pub fn element_name_text(rt: *Runtime, name: Value, index: u64) Thrown!Value {
    assert(name != value_module.empty_value);
    assert(index <= 0x001f_ffff_ffff_ffff);
    var buffer: [24]u8 = undefined;
    const digits = std.fmt.bufPrint(&buffer, "{d}", .{index}) catch unreachable;
    assert(digits.len > 0);
    return join_pieces(rt, &.{
        try to_text(rt, name),
        text(rt, "["),
        text(rt, digits),
        text(rt, "]"),
    });
}

//
// validateUnion(value, name, union): throws ERR_INVALID_ARG_TYPE unless `value` is one
// of the strings in `union`, naming them joined with | in the message. The includes
// and join calls read the methods of `union`, as the JavaScript module called them.
//
pub fn validate_union_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const value = argument(call, 0);
    const name = argument(call, 1);
    const union_value = argument(call, 2);
    const included = try node_shared.call_method(rt, union_value, "includes", &.{value});
    if (!conversions.to_boolean(included)) {
        const joined = try node_shared.call_method(rt, union_value, "join", &.{text(rt, "|")});
        const expected = try join_pieces(rt, &.{
            text(rt, "('"),
            try to_text(rt, joined),
            text(rt, "')"),
        });
        return throw_invalid_arg_type(rt, state, name, expected, value);
    }
    assert(union_value != value_module.empty_value);
    return node_shared.finish_construct(made, undefined_value);
}

//
// validateBoolean(value, name): throws ERR_INVALID_ARG_TYPE unless `value` is a
// boolean.
//
pub fn validate_boolean_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const value = argument(call, 0);
    if (!value_module.is_boolean(value)) {
        const name = argument(call, 1);
        return throw_invalid_arg_type(rt, state, name, text(rt, "boolean"), value);
    }
    assert(value_module.is_boolean(value));
    return node_shared.finish_construct(made, undefined_value);
}

//
// validateFunction(value, name): throws ERR_INVALID_ARG_TYPE unless `value` is a
// function.
//
pub fn validate_function_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const value = argument(call, 0);
    if (!object.is_callable(value)) {
        const name = argument(call, 1);
        return throw_invalid_arg_type(rt, state, name, text(rt, "Function"), value);
    }
    assert(value_module.is_object(value));
    return node_shared.finish_construct(made, undefined_value);
}

//
// validateObject(value, name, options): throws ERR_INVALID_ARG_TYPE unless `value` is
// an object, with `options` saying which other values count: null with
// kValidateObjectAllowNullable, an array with kValidateObjectAllowArray, and a function
// with kValidateObjectAllowFunction. The option bits are read with the bitwise
// conversion only where the JavaScript module's condition reached them.
//
pub fn validate_object_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const value = argument(call, 0);
    const name = argument(call, 1);
    var options = argument(call, 2);
    if (options == undefined_value) {
        options = value_module.from_number(0);
    }
    var invalid = false;
    if (value == value_module.null_value) {
        if (try option_bit_clear(rt, options, 1)) {
            invalid = true;
        }
    }
    if (!invalid) {
        if (try is_array_value(rt, value)) {
            if (try option_bit_clear(rt, options, 2)) {
                invalid = true;
            }
        }
    }
    if (!invalid) {
        if (value != value_module.null_value) {
            if (!node_shared.has_object_type(value)) {
                if (!object.is_callable(value)) {
                    invalid = true;
                } else if (try option_bit_clear(rt, options, 4)) {
                    invalid = true;
                }
            }
        }
    }
    if (invalid) {
        return throw_invalid_arg_type(rt, state, name, text(rt, "Object"), value);
    }
    assert(options != value_module.empty_value);
    return node_shared.finish_construct(made, undefined_value);
}

//
// Returns whether the `flag` bit of the validateObject `options` is clear, converting
// the options as the bitwise AND in the JavaScript module converted them.
//
pub fn option_bit_clear(rt: *Runtime, options: Value, flag: i32) Thrown!bool {
    assert(flag > 0);
    assert(options != value_module.empty_value);
    const converted = try conversions.to_int32(rt, options);
    return converted & flag == 0;
}

//
// validateAbortSignal(signal, name): throws ERR_INVALID_ARG_TYPE unless `signal` is
// undefined or an object holding an aborted property, as an AbortSignal does.
//
pub fn validate_abort_signal_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const signal = argument(call, 0);
    const name = argument(call, 1);
    if (signal != undefined_value) {
        var invalid = false;
        if (signal == value_module.null_value) {
            invalid = true;
        } else if (!has_type_object(signal)) {
            invalid = true;
        } else {
            const key = define.key_of(rt, "aborted");
            if (!try operators.has_property_operator(rt, key, signal)) {
                invalid = true;
            }
        }
        if (invalid) {
            return throw_invalid_arg_type(rt, state, name, text(rt, "AbortSignal"), signal);
        }
    }
    assert(signal != value_module.empty_value);
    return node_shared.finish_construct(made, undefined_value);
}

//
// validateThisInternalField(object, fieldKey, className) of node's
// lib/internal/validators.js: throws ERR_INVALID_THIS naming className unless `object` is
// an object, not null, with an own property fieldKey.
//
pub fn validate_this_internal_field_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const target = argument(call, 0);
    var valid = has_type_object(target) and target != value_module.null_value;
    if (valid) {
        const key = try conversions.to_property_key(rt, argument(call, 1));
        var descriptor: object.PropertyDescriptor = .{};
        valid = try object.get_own_property(rt, target, key, &descriptor);
    }
    if (!valid) {
        const invalid_this = try node_shared.state_get(rt, state, "ERR_INVALID_THIS");
        return node_shared.throw_node_error(rt, invalid_this, &.{argument(call, 2)});
    }
    return node_shared.finish_construct(made, undefined_value);
}

//
// Returns whether `value` has the type "object", null included and functions left
// out, as typeof value === "object" reports it.
//
pub fn has_type_object(value: Value) bool {
    assert(value != value_module.empty_value);
    assert(value != value_module.exception_value);
    if (value == value_module.null_value) {
        return true;
    }
    return node_shared.has_object_type(value);
}

//
// Throws ERR_INVALID_ARG_TYPE for `name`, which must be `expected` and received
// `actual`, made with the constructor the shared state holds.
//
pub fn throw_invalid_arg_type(
    rt: *Runtime,
    state: Value,
    name: Value,
    expected: Value,
    actual: Value,
) Thrown {
    assert(value_module.is_object(state));
    assert(name != value_module.empty_value);
    const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE");
    return node_shared.throw_node_error(rt, constructor, &.{ name, expected, actual });
}

//
// Throws ERR_OUT_OF_RANGE for `name`, which must be in `range` and received `input`,
// made with the constructor the shared state holds.
//
pub fn throw_out_of_range(
    rt: *Runtime,
    state: Value,
    name: Value,
    range: Value,
    input: Value,
) Thrown {
    assert(value_module.is_object(state));
    assert(name != value_module.empty_value);
    const constructor = try node_shared.state_get(rt, state, "ERR_OUT_OF_RANGE");
    return node_shared.throw_node_error(rt, constructor, &.{ name, range, input });
}

//
// Throws ERR_INVALID_ARG_VALUE for `name`, which received `value` and is invalid for
// `reason`, made with the constructor the shared state holds.
//
pub fn throw_invalid_arg_value(
    rt: *Runtime,
    state: Value,
    name: Value,
    value: Value,
    reason: Value,
) Thrown {
    assert(value_module.is_object(state));
    assert(name != value_module.empty_value);
    const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_VALUE");
    return node_shared.throw_node_error(rt, constructor, &.{ name, value, reason });
}

//
// Returns whether `value` is an array through the global Array read at call time and
// its isArray property, as the JavaScript module read Array.isArray.
//
pub fn is_array_value(rt: *Runtime, value: Value) Thrown!bool {
    assert(value != value_module.empty_value);
    assert(value != value_module.exception_value);
    const checked = try call_global_method(rt, "Array", "isArray", &.{value});
    return conversions.to_boolean(checked);
}

//
// Calls the global `name`, read at call time as an identifier read does, with
// `arguments` and undefined as `this`, and returns what it returns.
//
pub fn call_global(rt: *Runtime, name: []const u8, arguments: []const Value) Thrown!Value {
    assert(name.len > 0);
    assert(arguments.len <= 0xffff_ffff);
    const callee = try node_shared.read_global(rt, name);
    return function.call(rt, callee, undefined_value, arguments);
}

//
// Calls method `method` of the global `name`, read at call time as the JavaScript
// module read it, with the global as `this`, and returns what it returns.
//
pub fn call_global_method(
    rt: *Runtime,
    name: []const u8,
    method: []const u8,
    arguments: []const Value,
) Thrown!Value {
    assert(name.len > 0);
    assert(method.len > 0);
    const target = try node_shared.read_global(rt, name);
    return node_shared.call_method(rt, target, method, arguments);
}

//
// Returns the string of `bytes`, Latin-1 text of the module's own wording.
//
pub fn text(rt: *Runtime, bytes: []const u8) Value {
    const made = string.string_from_latin1(rt, bytes);
    assert(value_module.is_string(made));
    assert(string.length_of(made) == bytes.len);
    return made;
}

//
// Converts `value` to a string as a template substitution does, so a symbol throws and
// an object's toString runs, and returns the string.
//
pub fn to_text(rt: *Runtime, value: Value) Thrown!Value {
    assert(value != value_module.empty_value);
    assert(value != value_module.exception_value);
    const converted = try node_shared.to_string_value(rt, value);
    assert(value_module.is_string(converted));
    return converted;
}

//
// Joins the string pieces into one string, as a template literal with those pieces and
// substitutions converted to strings gives. Each piece is a string value already.
//
pub fn join_pieces(rt: *Runtime, pieces: []const Value) Thrown!Value {
    assert(pieces.len > 0);
    var joined = pieces[0];
    assert(value_module.is_string(joined));
    for (pieces[1..]) |piece| {
        assert(value_module.is_string(piece));
        joined = try string.concat(rt, joined, piece);
    }
    assert(value_module.is_string(joined));
    return joined;
}

//
// The messages of the coded errors node's lib/internal/errors.js gives as a string with
// %s placeholders, keyed by code. node formats such a message with util.format, passing
// the error's arguments.
//
pub const message_templates = [_]struct { code: []const u8, base: []const u8, template: []const u8 }{
    .{ .code = "ERR_EVENT_RECURSION", .base = "Error", .template = "The event \"%s\" is already being dispatched" },
    .{ .code = "ERR_HTTP2_ALTSVC_INVALID_ORIGIN", .base = "TypeError", .template = "HTTP/2 ALTSVC frames require a valid origin" },
    .{ .code = "ERR_HTTP2_ALTSVC_LENGTH", .base = "TypeError", .template = "HTTP/2 ALTSVC frames are limited to 16382 bytes" },
    .{ .code = "ERR_HTTP2_CONNECT_AUTHORITY", .base = "Error", .template = ":authority header is required for CONNECT requests" },
    .{ .code = "ERR_HTTP2_CONNECT_PATH", .base = "Error", .template = "The :path header is forbidden for CONNECT requests" },
    .{ .code = "ERR_HTTP2_CONNECT_SCHEME", .base = "Error", .template = "The :scheme header is forbidden for CONNECT requests" },
    .{ .code = "ERR_HTTP2_GOAWAY_SESSION", .base = "Error", .template = "New streams cannot be created after receiving a GOAWAY" },
    .{ .code = "ERR_HTTP2_HEADERS_AFTER_RESPOND", .base = "Error", .template = "Cannot specify additional headers after response initiated" },
    .{ .code = "ERR_HTTP2_HEADERS_SENT", .base = "Error", .template = "Response has already been initiated." },
    .{ .code = "ERR_HTTP2_HEADER_SINGLE_VALUE", .base = "TypeError", .template = "Header field \"%s\" must only have a single value" },
    .{ .code = "ERR_HTTP2_INFO_STATUS_NOT_ALLOWED", .base = "RangeError", .template = "Informational status codes cannot be used" },
    .{ .code = "ERR_HTTP2_INVALID_CONNECTION_HEADERS", .base = "TypeError", .template = "HTTP/1 Connection specific headers are forbidden: \"%s\"" },
    .{ .code = "ERR_HTTP2_INVALID_HEADER_VALUE", .base = "TypeError", .template = "Invalid value \"%s\" for header \"%s\"" },
    .{ .code = "ERR_HTTP2_INVALID_INFO_STATUS", .base = "RangeError", .template = "Invalid informational status code: %s" },
    .{ .code = "ERR_HTTP2_INVALID_ORIGIN", .base = "TypeError", .template = "HTTP/2 ORIGIN frames require a valid origin" },
    .{ .code = "ERR_HTTP2_INVALID_PACKED_SETTINGS_LENGTH", .base = "RangeError", .template = "Packed settings length must be a multiple of six" },
    .{ .code = "ERR_HTTP2_INVALID_PSEUDOHEADER", .base = "TypeError", .template = "\"%s\" is an invalid pseudoheader or is used incorrectly" },
    .{ .code = "ERR_HTTP2_INVALID_SESSION", .base = "Error", .template = "The session has been destroyed" },
    .{ .code = "ERR_HTTP2_INVALID_STREAM", .base = "Error", .template = "The stream has been destroyed" },
    .{ .code = "ERR_HTTP2_MAX_PENDING_SETTINGS_ACK", .base = "Error", .template = "Maximum number of pending settings acknowledgements" },
    .{ .code = "ERR_HTTP2_NESTED_PUSH", .base = "Error", .template = "A push stream cannot initiate another push stream." },
    .{ .code = "ERR_HTTP2_NO_MEM", .base = "Error", .template = "Out of memory" },
    .{ .code = "ERR_HTTP2_NO_SOCKET_MANIPULATION", .base = "Error", .template = "HTTP/2 sockets should not be directly manipulated (e.g. read and written)" },
    .{ .code = "ERR_HTTP2_ORIGIN_LENGTH", .base = "TypeError", .template = "HTTP/2 ORIGIN frames are limited to 16382 bytes" },
    .{ .code = "ERR_HTTP2_OUT_OF_STREAMS", .base = "Error", .template = "No stream ID is available because maximum stream ID has been reached" },
    .{ .code = "ERR_HTTP2_PAYLOAD_FORBIDDEN", .base = "Error", .template = "Responses with %s status must not have a payload" },
    .{ .code = "ERR_HTTP2_PING_CANCEL", .base = "Error", .template = "HTTP2 ping cancelled" },
    .{ .code = "ERR_HTTP2_PING_LENGTH", .base = "RangeError", .template = "HTTP2 ping payload must be 8 bytes" },
    .{ .code = "ERR_HTTP2_PSEUDOHEADER_NOT_ALLOWED", .base = "TypeError", .template = "Cannot set HTTP/2 pseudo-headers" },
    .{ .code = "ERR_HTTP2_PUSH_DISABLED", .base = "Error", .template = "HTTP/2 client has disabled push streams" },
    .{ .code = "ERR_HTTP2_SEND_FILE", .base = "Error", .template = "Directories cannot be sent" },
    .{ .code = "ERR_HTTP2_SEND_FILE_NOSEEK", .base = "Error", .template = "Offset or length can only be specified for regular files" },
    .{ .code = "ERR_HTTP2_SESSION_ERROR", .base = "Error", .template = "Session closed with error code %s" },
    .{ .code = "ERR_HTTP2_SETTINGS_CANCEL", .base = "Error", .template = "HTTP2 session settings canceled" },
    .{ .code = "ERR_HTTP2_SOCKET_BOUND", .base = "Error", .template = "The socket is already bound to an Http2Session" },
    .{ .code = "ERR_HTTP2_SOCKET_UNBOUND", .base = "Error", .template = "The socket has been disconnected from the Http2Session" },
    .{ .code = "ERR_HTTP2_STATUS_101", .base = "Error", .template = "HTTP status code 101 (Switching Protocols) is forbidden in HTTP/2" },
    .{ .code = "ERR_HTTP2_STATUS_INVALID", .base = "RangeError", .template = "Invalid status code: %s" },
    .{ .code = "ERR_HTTP2_STREAM_ERROR", .base = "Error", .template = "Stream closed with error code %s" },
    .{ .code = "ERR_HTTP2_STREAM_SELF_DEPENDENCY", .base = "Error", .template = "A stream cannot depend on itself" },
    .{ .code = "ERR_HTTP2_TOO_MANY_CUSTOM_SETTINGS", .base = "Error", .template = "Number of custom settings exceeds MAX_ADDITIONAL_SETTINGS" },
    .{ .code = "ERR_HTTP2_TOO_MANY_INVALID_FRAMES", .base = "Error", .template = "Too many invalid HTTP/2 frames" },
    .{ .code = "ERR_HTTP2_TOO_MANY_ORIGINS", .base = "Error", .template = "The server sent more ORIGIN frames than the allowed number of %s" },
    .{ .code = "ERR_HTTP2_TRAILERS_ALREADY_SENT", .base = "Error", .template = "Trailing headers have already been sent" },
    .{ .code = "ERR_HTTP2_TRAILERS_NOT_READY", .base = "Error", .template = "Trailing headers cannot be sent until after the wantTrailers event is emitted" },
    .{ .code = "ERR_HTTP2_UNSUPPORTED_PROTOCOL", .base = "Error", .template = "protocol \"%s\" is unsupported." },
    .{ .code = "ERR_IMPORT_ATTRIBUTE_MISSING", .base = "TypeError", .template = "Module \"%s\" needs an import attribute of \"%s: %s\"" },
    .{ .code = "ERR_IMPORT_ATTRIBUTE_TYPE_INCOMPATIBLE", .base = "TypeError", .template = "Module \"%s\" is not of type \"%s\"" },
    .{ .code = "ERR_INVALID_HTTP_TOKEN", .base = "TypeError", .template = "%s must be a valid HTTP token [\"%s\"]" },
    .{ .code = "ERR_SOCKET_CLOSED", .base = "Error", .template = "Socket is closed" },
    .{ .code = "ERR_STREAM_WRITE_AFTER_END", .base = "Error", .template = "write after end" },
};

//
// Builds the message of an error whose message is a template: the template alone when
// no arguments are given, and otherwise util.format(template, ...arguments), as node's
// getMessage builds it.
//
pub fn template_message(rt: *Runtime, code: Value, arguments: []const Value) Thrown!Value {
    const node_util = @import("node-util.zig");
    var code_bytes: std.ArrayList(u8) = .empty;
    defer code_bytes.deinit(runtime_state.system_allocator(rt));
    string.append_utf8(rt, &code_bytes, runtime_state.system_allocator(rt), code, true) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    for (message_templates) |entry| {
        if (!std.mem.eql(u8, entry.code, code_bytes.items)) {
            continue;
        }
        if (arguments.len == 0) {
            return text(rt, entry.template);
        }
        var with_template: std.ArrayList(Value) = .empty;
        defer with_template.deinit(runtime_state.system_allocator(rt));
        runtime_state.root_values(rt, &with_template.items);
        defer runtime_state.unroot_values(rt, &with_template.items);
        with_template.append(runtime_state.system_allocator(rt), text(rt, entry.template)) catch {
            runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
        };
        with_template.appendSlice(runtime_state.system_allocator(rt), arguments) catch {
            runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
        };
        return node_util.format_arguments_value(rt, with_template.items);
    }
    unreachable;
}

//
// Sets what the message functions of ERR_HTTP2_INVALID_SETTING_VALUE and
// ERR_HTTP2_STREAM_CANCEL set on the error they build: actual, then min and max when min
// is given, and the cause when the error given is truthy.
//
pub fn set_message_function_properties(rt: *Runtime, format: Format, arguments: []const Value, made: Value) Thrown!void {
    switch (format) {
        .http2_invalid_setting_value => {
            try node_shared.set_property(rt, made, "actual", argument_at(arguments, 1));
            if (argument_at(arguments, 2) != undefined_value) {
                try node_shared.set_property(rt, made, "min", argument_at(arguments, 2));
                try node_shared.set_property(rt, made, "max", argument_at(arguments, 3));
            }
        },
        .http2_stream_cancel => {
            const cause = argument_at(arguments, 0);
            if (conversions.to_boolean(cause)) {
                try node_shared.set_property(rt, made, "cause", cause);
            }
        },
        else => {},
    }
}

//
// Makes node's codes object: every coded error class of the module by code, with the
// classes node:http2 throws, which the module gives only through codes. An error node
// defines with a second base class, ERR_HTTP2_INVALID_SETTING_VALUE with RangeError and
// ERR_STREAM_WRITE_AFTER_END with TypeError, holds that class under the base's name, as
// node's makeNodeErrorWithCode gives it.
//
pub fn create_codes(rt: *Runtime, state: Value) Thrown!void {
    const codes = object.create_plain_object(rt);
    for (export_names) |name| {
        if (!std.mem.startsWith(u8, name, "ERR_")) {
            continue;
        }
        const held = try node_shared.state_get(rt, state, name);
        node_shared.define_data(rt, codes, name, held, attribute.default_data);
    }
    for (message_templates) |entry| {
        const made = try make_node_error(rt, state, entry.base, entry.code, .message_template);
        node_shared.define_data(rt, codes, entry.code, made, attribute.default_data);
        if (std.mem.eql(u8, entry.code, "ERR_STREAM_WRITE_AFTER_END")) {
            const variant = try make_node_error(rt, state, "TypeError", entry.code, .message_template);
            node_shared.define_data(rt, made, "TypeError", variant, attribute.default_data);
        }
    }
    const setting = try make_node_error(rt, state, "TypeError", "ERR_HTTP2_INVALID_SETTING_VALUE", .http2_invalid_setting_value);
    const setting_range = try make_node_error(rt, state, "RangeError", "ERR_HTTP2_INVALID_SETTING_VALUE", .http2_invalid_setting_value);
    node_shared.define_data(rt, setting, "RangeError", setting_range, attribute.default_data);
    node_shared.define_data(rt, codes, "ERR_HTTP2_INVALID_SETTING_VALUE", setting, attribute.default_data);
    const cancel = try make_node_error(rt, state, "Error", "ERR_HTTP2_STREAM_CANCEL", .http2_stream_cancel);
    node_shared.define_data(rt, codes, "ERR_HTTP2_STREAM_CANCEL", cancel, attribute.default_data);
    const unsupported = try make_node_error(rt, state, "TypeError", "ERR_IMPORT_ATTRIBUTE_UNSUPPORTED", .import_attribute_unsupported);
    node_shared.define_data(rt, codes, "ERR_IMPORT_ATTRIBUTE_UNSUPPORTED", unsupported, attribute.default_data);
    const invalid_char = try make_node_error(rt, state, "TypeError", "ERR_INVALID_CHAR", .invalid_char);
    node_shared.define_data(rt, codes, "ERR_INVALID_CHAR", invalid_char, attribute.default_data);
    node_shared.state_set(rt, state, "codes", codes);
}

test {
    _ = @import("node-errors.test.zig");
}
