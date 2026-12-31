//
// Implements node:internal/errors in Zig, translated function by function from node's
// lib/internal/errors.js (v26.15.0), together with the validators of
// lib/internal/validators.js that jsn's built-in modules import from this module. The coded
// error classes of errors.js's E() calls are in the table of node-errors-codes.zig and their
// message functions in node-errors-messages.zig; this file makes the classes from them
// (makeNodeErrorWithCode, makeNodeErrorForHideStackFrame, makeSystemErrorWithCode and
// SystemError), and translates hideStackFrames, AbortError, aggregateTwoErrors,
// NodeAggregateError, genericNodeError, the exception classes UVException,
// UVExceptionWithHostPort, ErrnoException, ExceptionWithHostPort, DNSException and
// ConnResetException, uvErrmapGet over node-uv-errors.zig, isStackOverflowError,
// fatalExceptionStackEnhancers, determineSpecificType and formatList. Where node's
// JavaScript reads a primordial, this file uses the runtime's own operation or built-in body,
// never the global object at call time. Each function or class holds the shared module state
// in its first slot, the state where every export is kept under its name. node-modules.zig
// evaluates the module by calling evaluate_errors here. docs/node-modules.md explains how
// built-in modules work and how this one is built, under "Errors with a code".
//

const std = @import("std");
const array_module = @import("../array.zig");
const array_builtins = @import("array.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const error_builtins = @import("error.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const inspect_module = @import("../inspect.zig");
const iteration = @import("../iteration.zig");
const iterator_builtins = @import("iterator.zig");
const node_modules = @import("node-modules.zig");
const node_shared = @import("node-shared.zig");
const node_uv_errors = @import("node-uv-errors.zig");
const object = @import("../object.zig");
const object_builtins = @import("object.zig");
const object_layout = @import("../object-layout.zig");
const operators = @import("../operators.zig");
const platform_module = @import("../platform.zig");
const promise = @import("../promise.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const stack_limit = @import("../stack-limit.zig");
const string = @import("../string.zig");
const symbol = @import("../symbol.zig");
const value_module = @import("../value.zig");
const codes_table = @import("node-errors-codes.zig");
const messages = @import("node-errors-messages.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const attribute = property_table.attribute;
const undefined_value = value_module.undefined_value;
const null_value = value_module.null_value;

//
// The export names of node:internal/errors, the order evaluate_errors fills their cells in.
// The first ones are the names jsn's modules first imported, the validators of
// lib/internal/validators.js and `inspect` among them; the ones after `codes` are the rest
// of errors.js's module.exports that jsn's modules use.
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
    "ERR_BROTLI_INVALID_PARAM",
    "ERR_ZSTD_INVALID_PARAM",
    "codes",
    "aggregateTwoErrors",
    "NodeAggregateError",
    "ConnResetException",
    "DNSException",
    "determineSpecificType",
    "ErrnoException",
    "ExceptionWithHostPort",
    "fatalExceptionStackEnhancers",
    "formatList",
    "hideStackFrames",
    "isStackOverflowError",
    "kIsNodeError",
    "SystemError",
    "uvErrmapGet",
    "UVException",
    "UVExceptionWithHostPort",
};

//
// Fills node:internal/errors' exports from the shared state create_errors makes, in the
// order export_names gives. The module has no dependencies: what errors.js requires lazily
// is read through lazy_require when it is first needed.
//
pub fn evaluate_errors(rt: *Runtime, index: u64) Thrown!void {
    const state = try create_errors(rt);
    rt.node_errors_state = state;
    assert(value_module.is_object(state));
    assert(export_names.len == 100);
    for (export_names) |name| {
        const value = try node_shared.state_get(rt, state, name);
        assert(value != value_module.empty_value);
        try node_modules.set_export(rt, index, name, value);
    }
}

//
// Makes every export of node:internal/errors, keeping each in the shared state under its
// export name, and returns the state, in the order errors.js and then validators.js make
// them: kIsNodeError, `codes`, SystemError and the E() calls first, then the module's other
// functions and classes, then the validators. The base classes are the runtime's own error
// constructors, as node's primordials are the constructors as they were before a program ran.
//
pub fn create_errors(rt: *Runtime) Thrown!Value {
    const state = node_shared.make_state(rt);
    assert(value_module.is_object(state));
    // const kIsNodeError = Symbol('kIsNodeError'): kept on the runtime too, for the stack
    // header defaultPrepareStackTrace writes for a coded error.
    if (rt.node_is_node_error == undefined_value) {
        rt.node_is_node_error = symbol.create_symbol(rt, string.string_from_latin1(rt, "kIsNodeError"));
    }
    node_shared.state_set(rt, state, "kIsNodeError", rt.node_is_node_error);
    const codes = object.create_plain_object(rt);
    node_shared.state_set(rt, state, "codes", codes);
    const system_error = create_system_error(rt, state);
    node_shared.state_set(rt, state, "SystemError", system_error);
    const hide = make_function(rt, state, hide_stack_frames_body, "hideStackFrames", 1);
    node_shared.state_set(rt, state, "hideStackFrames", hide);
    for (codes_table.entries, 0..) |entry, index| {
        try define_code(rt, state, codes, index);
        const made = try object.get_property(rt, codes, define.key_of(rt, entry.code));
        node_shared.state_set(rt, state, entry.code, made);
    }
    const aggregate_two_fn = make_arrow(rt, state, aggregate_two_errors_body, "aggregateTwoErrors", 2);
    node_shared.state_set(rt, state, "aggregateTwoErrors", aggregate_two_fn);
    node_shared.state_set(rt, state, "NodeAggregateError", try create_node_aggregate_error(rt, state));
    const writable_fn = make_function(rt, state, is_error_stack_trace_limit_writable_body, "isErrorStackTraceLimitWritable", 0);
    node_shared.state_set(rt, state, "isErrorStackTraceLimitWritable", writable_fn);
    const uv_errmap_get_fn = make_function(rt, state, uv_errmap_get_body, "uvErrmapGet", 1);
    node_shared.state_set(rt, state, "uvErrmapGet", uv_errmap_get_fn);
    // const uvUnmappedError = ['UNKNOWN', 'unknown error'];
    const unmapped = try messages.array_of(rt, &.{ messages.text(rt, "UNKNOWN"), messages.text(rt, "unknown error") });
    node_shared.state_set(rt, state, "uvUnmappedError", unmapped);
    node_shared.state_set(rt, state, "UVException", try create_error_class(rt, state, uv_exception_constructor, "UVException", 1));
    node_shared.state_set(rt, state, "UVExceptionWithHostPort", try create_error_class(rt, state, uv_exception_with_host_port_constructor, "UVExceptionWithHostPort", 4));
    node_shared.state_set(rt, state, "ErrnoException", try create_error_class(rt, state, errno_exception_constructor, "ErrnoException", 3));
    node_shared.state_set(rt, state, "ExceptionWithHostPort", try create_error_class(rt, state, exception_with_host_port_constructor, "ExceptionWithHostPort", 5));
    node_shared.state_set(rt, state, "DNSException", try create_error_class(rt, state, dns_exception_constructor, "DNSException", 3));
    node_shared.state_set(rt, state, "ConnResetException", try create_error_class(rt, state, conn_reset_exception_constructor, "ConnResetException", 1));
    const overflow_fn = make_function(rt, state, is_stack_overflow_error_body, "isStackOverflowError", 1);
    node_shared.state_set(rt, state, "isStackOverflowError", overflow_fn);
    // const kEnhanceStackBeforeInspector = Symbol('kEnhanceStackBeforeInspector');
    const enhance = symbol.create_symbol(rt, string.string_from_latin1(rt, "kEnhanceStackBeforeInspector"));
    node_shared.state_set(rt, state, "kEnhanceStackBeforeInspector", enhance);
    node_shared.state_set(rt, state, "fatalExceptionStackEnhancers", try create_fatal_exception_stack_enhancers(rt, state));
    node_shared.state_set(rt, state, "AbortError", try create_abort_error(rt, state));
    const generic = make_function(rt, state, generic_node_error_body, "genericNodeError", 2);
    node_shared.state_set(rt, state, "genericNodeError", try hide_stack_frames(rt, generic));
    const determine = make_function(rt, state, determine_specific_type_body, "determineSpecificType", 1);
    node_shared.state_set(rt, state, "determineSpecificType", determine);
    // describeReceived is the name jsn's modules first imported determineSpecificType by.
    node_shared.state_set(rt, state, "describeReceived", determine);
    const format_list_fn = make_function(rt, state, format_list_body, "formatList", 1);
    node_shared.state_set(rt, state, "formatList", format_list_fn);
    try create_validators(rt, state);
    try create_inspect(rt, state);
    assert(value_module.is_object(state));
    return state;
}

//
// Makes a function declaration of the module: constructible, with a writable prototype
// object, holding the shared state in its first slot.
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
// Makes an arrow function or a method of an object literal of the module: not
// constructible, with no prototype, named `name` (empty for an arrow passed as an argument),
// holding `slot` in its first slot.
//
pub fn make_arrow(rt: *Runtime, slot: Value, comptime body: define.NativeBody, name: []const u8, length: u32) Value {
    const made = define.create_function(rt, body, string.string_from_latin1(rt, name), length);
    define.slots_of(made)[0] = slot;
    assert(!object.is_constructor(made));
    return made;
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
// Runs `call_result`'s error branch as a JavaScript catch clause catches: takes the thrown
// value from the runtime and returns it. A return completion passing through is not caught.
//
pub fn caught(rt: *Runtime, thrown: Thrown) Thrown!Value {
    if (rt.pending_is_return != 0) {
        return thrown;
    }
    return promise.take_exception(rt);
}

//
// ErrorCaptureStackTrace(target, constructorOpt): the primordial Error.captureStackTrace.
//
pub fn error_capture_stack_trace(rt: *Runtime, target: Value, constructor_opt: Value) Thrown!void {
    const error_constructor = runtime_state.intrinsic(rt, .error_constructor);
    _ = try node_shared.call_primordial(rt, &error_builtins.capture_stack_trace, error_constructor, &.{ target, constructor_opt });
}

//
// Error.stackTraceLimit of the primordial Error, read as a property.
//
pub fn stack_trace_limit(rt: *Runtime) Thrown!Value {
    return node_shared.property(rt, runtime_state.intrinsic(rt, .error_constructor), "stackTraceLimit");
}

//
// Error.stackTraceLimit = value, on the primordial Error.
//
pub fn set_stack_trace_limit(rt: *Runtime, value: Value) Thrown!void {
    try node_shared.set_property(rt, runtime_state.intrinsic(rt, .error_constructor), "stackTraceLimit", value);
}

//
// hideStackFrames(fn): wraps `fn` in wrappedFn, which calls it with its own `this` and
// arguments and, when it throws, recaptures the error's stack from wrappedFn when
// Error.stackTraceLimit is truthy before throwing it on; wrappedFn.withoutStackTrace is `fn`.
//
pub fn hide_stack_frames(rt: *Runtime, fn_value: Value) Thrown!Value {
    // function wrappedFn(...args): a function declaration, constructible with a prototype.
    const wrapped = function.create_native_function(rt, define.native_code(wrapped_fn_body), string.string_from_latin1(rt, "wrappedFn"), 0, .{ .constructor = true });
    const prototype = object.create_plain_object(rt);
    object.define_property_with_attributes(rt, wrapped, runtime_state.name_value(rt, .prototype), prototype, attribute.writable);
    object.define_builtin_property(rt, prototype, runtime_state.name_value(rt, .constructor), wrapped);
    define.slots_of(wrapped)[0] = fn_value;
    try node_shared.set_property(rt, wrapped, "withoutStackTrace", fn_value);
    return wrapped;
}

//
// The hideStackFrames export: hide_stack_frames(fn).
//
pub fn hide_stack_frames_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const wrapped = try hide_stack_frames(rt, argument(call, 0));
    return node_shared.finish_construct(made, wrapped);
}

//
// function wrappedFn(...args) { try { return ReflectApply(fn, this, args); } catch (error) {
// Error.stackTraceLimit && ErrorCaptureStackTrace(error, wrappedFn); throw error; } }
//
pub fn wrapped_fn_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const fn_value = define.slots_of(call.callee)[0];
    const this = if (made == undefined_value) call.this else made;
    const result = function.call(rt, fn_value, this, call.arguments) catch |thrown| {
        const error_value = try caught(rt, thrown);
        if (conversions.to_boolean(try stack_trace_limit(rt))) {
            try error_capture_stack_trace(rt, error_value, call.callee);
        }
        return runtime_state.throw_value(rt, error_value);
    };
    return node_shared.finish_construct(made, result);
}

//
// Steps a SafeArrayIterator over `iterator`, an array iterator the runtime made, into a new
// array: %ArrayIteratorPrototype%.next called as the primordial, so a program's change to
// the iterator prototype is not seen.
//
pub fn safe_array_iterator_list(rt: *Runtime, iterator: Value) Thrown!Value {
    const list = node_shared.make_array(rt);
    while (true) {
        const result = try node_shared.call_primordial(rt, &iterator_builtins.array_iterator_next, iterator, &.{});
        if (conversions.to_boolean(try node_shared.property(rt, result, "done"))) {
            return list;
        }
        array_module.append(rt, list, try node_shared.property(rt, result, "value"));
    }
}

//
// new SafeArrayIterator(iterable): ArrayPrototypeSymbolIterator(iterable), the array
// iterator the primordial Array.prototype.values gives.
//
pub fn new_safe_array_iterator(rt: *Runtime, iterable: Value) Thrown!Value {
    return node_shared.call_primordial(rt, &array_builtins.values, iterable, &.{});
}

//
// super(new SafeArrayIterator(...), message) of an AggregateError: the error made from
// `new_target` with the message, then the errors list stepped from the iterator, in the
// order the AggregateError constructor takes them.
//
pub fn construct_aggregate_error(rt: *Runtime, new_target: Value, iterator: Value, message: Value) Thrown!Value {
    const aggregate = runtime_state.intrinsic(rt, .aggregate_error_constructor);
    const call: NativeCall = .{
        .callee = aggregate,
        .this = undefined_value,
        .arguments = &.{ iterator, message },
        .new_target = new_target,
    };
    const made = try error_builtins.create_from_call(rt, &call, .aggregate_error, 1);
    const list = try safe_array_iterator_list(rt, iterator);
    object.define_builtin_property(rt, made, runtime_state.name_value(rt, .errors), list);
    return made;
}

//
// const aggregateTwoErrors = (innerError, outerError) => { ... }: `outerError` with
// `innerError` pushed onto its errors when it is an AggregateError already, otherwise a new
// AggregateError of the two with outerError's message and code, made with no stack frames
// and its stack captured from aggregateTwoErrors when Error.stackTraceLimit can be set;
// `innerError || outerError` when one is missing or they are the same.
//
pub fn aggregate_two_errors(rt: *Runtime, aggregate_two: Value, inner_error: Value, outer_error: Value) Thrown!Value {
    if (conversions.to_boolean(inner_error) and conversions.to_boolean(outer_error) and !operators.strictly_equal(rt, inner_error, outer_error)) {
        if (try object.is_array_or_throw(rt, try node_shared.property(rt, outer_error, "errors"))) {
            const list = try node_shared.property(rt, outer_error, "errors");
            _ = try node_shared.call_primordial(rt, &array_builtins.push, list, &.{inner_error});
            return outer_error;
        }
        const aggregate = runtime_state.intrinsic(rt, .aggregate_error_constructor);
        var err = undefined_value;
        if (try is_error_stack_trace_limit_writable(rt)) {
            const limit = try stack_trace_limit(rt);
            try set_stack_trace_limit(rt, value_module.from_number(0));
            const iterator = try new_safe_array_iterator(rt, try messages.array_of(rt, &.{ outer_error, inner_error }));
            err = try construct_aggregate_error(rt, aggregate, iterator, try node_shared.property(rt, outer_error, "message"));
            try set_stack_trace_limit(rt, limit);
            try error_capture_stack_trace(rt, err, aggregate_two);
        } else {
            const iterator = try new_safe_array_iterator(rt, try messages.array_of(rt, &.{ outer_error, inner_error }));
            err = try construct_aggregate_error(rt, aggregate, iterator, try node_shared.property(rt, outer_error, "message"));
        }
        try node_shared.set_property(rt, err, "code", try node_shared.property(rt, outer_error, "code"));
        return err;
    }
    return if (conversions.to_boolean(inner_error)) inner_error else outer_error;
}

//
// The aggregateTwoErrors export.
//
pub fn aggregate_two_errors_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return aggregate_two_errors(rt, call.callee, argument(call, 0), argument(call, 1));
}

//
// Makes a class of the module extending `base`, holding the shared state and the base in
// its class state, as create_class makes one.
//
pub fn create_class_of(
    rt: *Runtime,
    state: Value,
    base: Value,
    comptime body: define.NativeBody,
    name: []const u8,
    length: u32,
) Thrown!Value {
    const class_state = node_shared.make_state(rt);
    node_shared.state_set(rt, class_state, "moduleState", state);
    node_shared.state_set(rt, class_state, "base", base);
    const prototype = try class_prototype(rt, base);
    const parent = try class_parent(rt, base);
    return node_shared.create_class(rt, body, name, length, prototype, parent, class_state);
}

//
// The prototype object of a class.
//
pub fn prototype_of_class(rt: *Runtime, class: Value) Value {
    return object.get_property(rt, class, runtime_state.name_value(rt, .prototype)) catch unreachable;
}

//
// Makes `class <name> extends Error { constructor... get ['constructor']() { return Error; } }`,
// the shape of UVException and the other exception classes.
//
pub fn create_error_class(rt: *Runtime, state: Value, comptime body: define.NativeBody, name: []const u8, length: u32) Thrown!Value {
    const base = runtime_state.intrinsic(rt, .error_constructor);
    const class = try create_class_of(rt, state, base, body, name, length);
    const class_state = define.slots_of(class)[0];
    define_getter(rt, prototype_of_class(rt, class), runtime_state.name_value(rt, .constructor), base_getter, class_state);
    return class;
}

//
// The module state of a class constructor's call.
//
pub fn module_state_of(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return node_shared.state_get(rt, node_shared.state_of(call), "moduleState");
}

//
// super(...arguments) of a class of the module that extends the primordial Error.
//
pub fn super_error(rt: *Runtime, call: *const NativeCall, arguments: []const Value) Thrown!Value {
    const made = try function.construct(rt, runtime_state.intrinsic(rt, .error_constructor), arguments, call.new_target);
    assert(value_module.is_object(made));
    return made;
}

//
// Makes `class NodeAggregateError extends AggregateError`, with the [kIsNodeError] getter and
// the `constructor` getter that gives AggregateError, in the class body's order.
//
pub fn create_node_aggregate_error(rt: *Runtime, state: Value) Thrown!Value {
    const base = runtime_state.intrinsic(rt, .aggregate_error_constructor);
    const class = try create_class_of(rt, state, base, node_aggregate_error_constructor, "NodeAggregateError", 2);
    const class_state = define.slots_of(class)[0];
    const prototype = prototype_of_class(rt, class);
    define_getter(rt, prototype, rt.node_is_node_error, is_node_error_getter, class_state);
    define_getter(rt, prototype, runtime_state.name_value(rt, .constructor), base_getter, class_state);
    return class;
}

//
// NodeAggregateError's constructor(errors, message): super(new SafeArrayIterator(errors),
// message); this.code = errors[0]?.code;
//
pub fn node_aggregate_error_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "NodeAggregateError");
    const errors_value = argument(call, 0);
    const iterator = try new_safe_array_iterator(rt, errors_value);
    const made = try construct_aggregate_error(rt, call.new_target, iterator, argument(call, 1));
    const first = try node_shared.property(rt, errors_value, "0");
    const code = if (first == null_value or first == undefined_value) undefined_value else try node_shared.property(rt, first, "code");
    try node_shared.set_property(rt, made, "code", code);
    return made;
}

//
// isPermissionModelError(err): typeof err !== 'number' && err.code && err.code ===
// 'ERR_ACCESS_DENIED', giving the value the && chain gives.
//
pub fn is_permission_model_error(rt: *Runtime, err: Value) Thrown!Value {
    if (value_module.is_number(err)) {
        return value_module.false_value;
    }
    const code = try node_shared.property(rt, err, "code");
    if (!conversions.to_boolean(code)) {
        return code;
    }
    const again = try node_shared.property(rt, err, "code");
    return value_module.from_boolean(value_module.is_string(again) and string.equals_latin1(rt, again, "ERR_ACCESS_DENIED"));
}

//
// The uv binding's errmap: uvBinding.errmap ??= uvBinding.getErrorMap(), a Map from each
// code of node-uv-errors.zig on the system jsn runs on to its [name, message], built once in
// the table's order as node's GetErrMap builds it, and kept in the module state.
//
pub fn uv_errmap(rt: *Runtime, state: Value) Thrown!Value {
    var descriptor: object.PropertyDescriptor = .{};
    if (try object.get_own_property(rt, state, define.key_of(rt, "uvErrmap"), &descriptor)) {
        return descriptor.value;
    }
    const map = try node_shared.make_map(rt);
    for (node_uv_errors.uv_errors) |entry| {
        const pair = try messages.array_of(rt, &.{ messages.text(rt, entry.name), messages.text(rt, entry.message) });
        const code: f64 = @floatFromInt(node_uv_errors.code_on(entry, rt.platform.os));
        _ = try node_shared.call_map(rt, map, "set", &.{ value_module.from_number(code), pair });
    }
    node_shared.state_set(rt, state, "uvErrmap", map);
    return map;
}

//
// uvErrmapGet(name): MapPrototypeGet(uvBinding.errmap, name).
//
pub fn uv_errmap_get(rt: *Runtime, state: Value, name: Value) Thrown!Value {
    const map = try uv_errmap(rt, state);
    return node_shared.call_map(rt, map, "get", &.{name});
}

//
// The uvErrmapGet export.
//
pub fn uv_errmap_get_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const entry = try uv_errmap_get(rt, node_shared.state_of(call), argument(call, 0));
    return node_shared.finish_construct(made, entry);
}

//
// The uv binding's UV_<name> constant, the code of the libuv error `name` on this system.
//
pub fn uv_constant(rt: *Runtime, name: []const u8) Value {
    for (node_uv_errors.uv_errors) |entry| {
        if (std.mem.eql(u8, entry.name, name)) {
            return value_module.from_number(@floatFromInt(node_uv_errors.code_on(entry, rt.platform.os)));
        }
    }
    unreachable;
}

//
// const { 0: code, 1: uvmsg } = uvErrmapGet(err) || uvUnmappedError;
//
pub fn uv_code_and_message(rt: *Runtime, state: Value, err: Value) Thrown![2]Value {
    var entry = try uv_errmap_get(rt, state, err);
    if (!conversions.to_boolean(entry)) {
        entry = try node_shared.state_get(rt, state, "uvUnmappedError");
    }
    return .{ try node_shared.property(rt, entry, "0"), try node_shared.property(rt, entry, "1") };
}

//
// getSystemErrorName(err) of lib/internal/util.js, which DNSException reads through
// lazyInternalUtil(): the name uvErrmapGet gives, or `Unknown system error ${err}`.
//
pub fn internal_util_get_system_error_name(rt: *Runtime, state: Value, err: Value) Thrown!Value {
    const entry = try uv_errmap_get(rt, state, err);
    if (conversions.to_boolean(entry)) {
        return node_shared.property(rt, entry, "0");
    }
    return messages.join(rt, &.{ messages.text(rt, "Unknown system error "), try messages.str(rt, err) });
}

//
// util.getSystemErrorName(err), through `util ??= require('util')`, as ErrnoException and
// ExceptionWithHostPort call it: read from node:util's exports object at each call.
//
pub fn util_get_system_error_name(rt: *Runtime, util: Value, err: Value) Thrown!Value {
    return node_shared.call_method(rt, util, "getSystemErrorName", &.{err});
}

//
// UVException's constructor(ctx): the message `${code}: ${ctx.message || uvmsg},
// ${ctx.syscall}` with the path and dest, then every other key of ctx copied onto the error,
// then code, path and dest.
//
pub fn uv_exception_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "UVException");
    const state = try module_state_of(rt, call);
    const ctx = argument(call, 0);
    const pair = try uv_code_and_message(rt, state, try node_shared.property(rt, ctx, "errno"));
    const code = pair[0];
    const uvmsg = pair[1];
    var ctx_message = try node_shared.property(rt, ctx, "message");
    if (!conversions.to_boolean(ctx_message)) {
        ctx_message = uvmsg;
    }
    var message = try messages.join(rt, &.{
        try messages.str(rt, code),
        messages.text(rt, ": "),
        try messages.str(rt, ctx_message),
        messages.text(rt, ", "),
        try messages.str(rt, try node_shared.property(rt, ctx, "syscall")),
    });
    var path = undefined_value;
    var dest = undefined_value;
    if (conversions.to_boolean(try node_shared.property(rt, ctx, "path"))) {
        path = try node_shared.call_method(rt, try node_shared.property(rt, ctx, "path"), "toString", &.{});
        message = try messages.join(rt, &.{ message, messages.text(rt, " '"), try messages.str(rt, path), messages.text(rt, "'") });
    }
    if (conversions.to_boolean(try node_shared.property(rt, ctx, "dest"))) {
        dest = try node_shared.call_method(rt, try node_shared.property(rt, ctx, "dest"), "toString", &.{});
        message = try messages.join(rt, &.{ message, messages.text(rt, " -> '"), try messages.str(rt, dest), messages.text(rt, "'") });
    }
    const made = try super_error(rt, call, &.{message});
    // for (const prop of ObjectKeys(ctx)) { ... this[prop] = ctx[prop]; }
    const keys = try node_shared.call_primordial(rt, &object_builtins.keys, undefined_value, &.{ctx});
    const record = try iteration.get_iterator(rt, keys, false);
    while (true) {
        const prop = try iteration.step(rt, record);
        if (prop == value_module.empty_value) {
            break;
        }
        copy_context_key(rt, made, ctx, prop) catch |thrown| {
            iteration.close_on_throw(rt, record);
            return thrown;
        };
    }
    try node_shared.set_property(rt, made, "code", code);
    if (conversions.to_boolean(path)) {
        try node_shared.set_property(rt, made, "path", path);
    }
    if (conversions.to_boolean(dest)) {
        try node_shared.set_property(rt, made, "dest", dest);
    }
    return made;
}

//
// One turn of UVException's loop: a key other than message, path and dest is copied from
// the context onto the error, by assignment.
//
pub fn copy_context_key(rt: *Runtime, made: Value, ctx: Value, prop: Value) Thrown!void {
    for ([_][]const u8{ "message", "path", "dest" }) |skipped| {
        if (value_module.is_string(prop) and string.equals_latin1(rt, prop, skipped)) {
            return;
        }
    }
    const key = try conversions.to_property_key(rt, prop);
    const value = try conversions.get_value_property(rt, ctx, key);
    try object.set_property(rt, made, try conversions.to_property_key(rt, prop), value);
}

//
// The ` ${address}:${port}` or ` ${address}` of the host and port exceptions: the first when
// `port && port > 0`, the second when the address is truthy, and empty otherwise.
//
pub fn host_port_details(rt: *Runtime, address: Value, port: Value) Thrown!Value {
    if (conversions.to_boolean(port) and try operators.compare(rt, .greater, port, value_module.from_number(0))) {
        return messages.join(rt, &.{ messages.text(rt, " "), try messages.str(rt, address), messages.text(rt, ":"), try messages.str(rt, port) });
    }
    if (conversions.to_boolean(address)) {
        return messages.join(rt, &.{ messages.text(rt, " "), try messages.str(rt, address) });
    }
    return messages.text(rt, "");
}

//
// UVExceptionWithHostPort's constructor(err, syscall, address, port).
//
pub fn uv_exception_with_host_port_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "UVExceptionWithHostPort");
    const state = try module_state_of(rt, call);
    const err = argument(call, 0);
    const syscall = argument(call, 1);
    const address = argument(call, 2);
    const port = argument(call, 3);
    const pair = try uv_code_and_message(rt, state, err);
    const message = try messages.join(rt, &.{
        try messages.str(rt, syscall),
        messages.text(rt, " "),
        try messages.str(rt, pair[0]),
        messages.text(rt, ": "),
        try messages.str(rt, pair[1]),
    });
    const details = try host_port_details(rt, address, port);
    const made = try super_error(rt, call, &.{try messages.join(rt, &.{ message, details })});
    try node_shared.set_property(rt, made, "code", pair[0]);
    try node_shared.set_property(rt, made, "errno", err);
    try node_shared.set_property(rt, made, "syscall", syscall);
    try node_shared.set_property(rt, made, "address", address);
    if (conversions.to_boolean(port)) {
        try node_shared.set_property(rt, made, "port", port);
    }
    return made;
}

//
// ErrnoException's constructor(err, syscall, original): the code util.getSystemErrorName
// gives, and the message `${syscall} ${code} ${original}`, or without the original when it
// is falsy.
//
pub fn errno_exception_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "ErrnoException");
    const err = argument(call, 0);
    const syscall = argument(call, 1);
    const original = argument(call, 2);
    const util = try lazy_require(rt, "node:util", "default");
    const code = try util_get_system_error_name(rt, util, err);
    var message = try messages.join(rt, &.{ try messages.str(rt, syscall), messages.text(rt, " "), try messages.str(rt, code) });
    if (conversions.to_boolean(original)) {
        message = try messages.join(rt, &.{ message, messages.text(rt, " "), try messages.str(rt, original) });
    }
    const made = try super_error(rt, call, &.{message});
    try node_shared.set_property(rt, made, "errno", err);
    try node_shared.set_property(rt, made, "code", code);
    try node_shared.set_property(rt, made, "syscall", syscall);
    return made;
}

//
// ExceptionWithHostPort's constructor(err, syscall, address, port, additional): a permission
// model error's code and message, or the code util.getSystemErrorName gives with the host,
// port and the local address in `additional`.
//
pub fn exception_with_host_port_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "ExceptionWithHostPort");
    const err = argument(call, 0);
    const syscall = argument(call, 1);
    const address = argument(call, 2);
    const port = argument(call, 3);
    const additional = argument(call, 4);
    const util = try lazy_require(rt, "node:util", "default");
    var code = undefined_value;
    var details = messages.text(rt, "");
    if (conversions.to_boolean(try is_permission_model_error(rt, err))) {
        code = try node_shared.property(rt, err, "code");
        details = try messages.join(rt, &.{ messages.text(rt, " "), try messages.str(rt, try node_shared.property(rt, err, "message")) });
    } else {
        code = try util_get_system_error_name(rt, util, err);
        details = try host_port_details(rt, address, port);
        if (conversions.to_boolean(additional)) {
            details = try messages.join(rt, &.{ details, messages.text(rt, " - Local ("), try messages.str(rt, additional), messages.text(rt, ")") });
        }
    }
    const message = try messages.join(rt, &.{ try messages.str(rt, syscall), messages.text(rt, " "), try messages.str(rt, code), details });
    const made = try super_error(rt, call, &.{message});
    try node_shared.set_property(rt, made, "errno", err);
    try node_shared.set_property(rt, made, "code", code);
    try node_shared.set_property(rt, made, "syscall", syscall);
    try node_shared.set_property(rt, made, "address", address);
    if (conversions.to_boolean(port)) {
        try node_shared.set_property(rt, made, "port", port);
    }
    return made;
}

//
// DNSException's constructor(code, syscall, hostname): a libuv error number becomes its
// name, ENOTFOUND for EAI_NODATA and EAI_NONAME, and is kept as errno; a permission model
// error gives its code.
//
pub fn dns_exception_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "DNSException");
    const state = try module_state_of(rt, call);
    var code = argument(call, 0);
    const syscall = argument(call, 1);
    const hostname = argument(call, 2);
    var errno = undefined_value;
    if (value_module.is_number(code)) {
        errno = code;
        if (operators.strictly_equal(rt, code, uv_constant(rt, "EAI_NODATA")) or operators.strictly_equal(rt, code, uv_constant(rt, "EAI_NONAME"))) {
            code = messages.text(rt, "ENOTFOUND");
        } else {
            code = try internal_util_get_system_error_name(rt, state, code);
        }
    } else if (conversions.to_boolean(try is_permission_model_error(rt, code))) {
        code = try node_shared.property(rt, code, "code");
    }
    var message = try messages.join(rt, &.{ try messages.str(rt, syscall), messages.text(rt, " "), try messages.str(rt, code) });
    if (conversions.to_boolean(hostname)) {
        message = try messages.join(rt, &.{ message, messages.text(rt, " "), try messages.str(rt, hostname) });
    }
    const made = try super_error(rt, call, &.{message});
    try node_shared.set_property(rt, made, "errno", errno);
    try node_shared.set_property(rt, made, "code", code);
    try node_shared.set_property(rt, made, "syscall", syscall);
    if (conversions.to_boolean(hostname)) {
        try node_shared.set_property(rt, made, "hostname", hostname);
    }
    return made;
}

//
// ConnResetException's constructor(msg, options): super(msg, options); this.code =
// 'ECONNRESET';
//
pub fn conn_reset_exception_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "ConnResetException");
    const made = try super_error(rt, call, &.{ argument(call, 0), argument(call, 1) });
    try node_shared.set_property(rt, made, "code", messages.text(rt, "ECONNRESET"));
    return made;
}

//
// function overflowStack() { overflowStack(); }: recurses until the runtime's stack check
// throws its RangeError. The recursive call is never a tail call, so each turn takes a frame.
//
pub fn overflow_stack(rt: *Runtime) Thrown!void {
    try stack_limit.check_stack(rt);
    try @call(.never_tail, overflow_stack, .{rt});
}

//
// isStackOverflowError(err): reads the name and message of the engine's stack overflow
// error once, by overflowing the stack, then gives `err && err.name === name && err.message
// === message`.
//
pub fn is_stack_overflow_error(rt: *Runtime, state: Value, err: Value) Thrown!Value {
    var descriptor: object.PropertyDescriptor = .{};
    const held = try object.get_own_property(rt, state, define.key_of(rt, "maxStack_ErrorMessage"), &descriptor);
    if (!held or descriptor.value == undefined_value) {
        if (overflow_stack(rt)) |_| {} else |thrown| {
            const overflow = try caught(rt, thrown);
            node_shared.state_set(rt, state, "maxStack_ErrorMessage", try node_shared.property(rt, overflow, "message"));
            node_shared.state_set(rt, state, "maxStack_ErrorName", try node_shared.property(rt, overflow, "name"));
        }
    }
    if (!conversions.to_boolean(err)) {
        return err;
    }
    const name = try node_shared.state_get(rt, state, "maxStack_ErrorName");
    if (!operators.strictly_equal(rt, try node_shared.property(rt, err, "name"), name)) {
        return value_module.false_value;
    }
    const message = try node_shared.state_get(rt, state, "maxStack_ErrorMessage");
    return value_module.from_boolean(operators.strictly_equal(rt, try node_shared.property(rt, err, "message"), message));
}

//
// The isStackOverflowError export.
//
pub fn is_stack_overflow_error_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const result = try is_stack_overflow_error(rt, node_shared.state_of(call), argument(call, 0));
    return node_shared.finish_construct(made, result);
}

//
// Makes fatalExceptionStackEnhancers, the object literal with the methods beforeInspector and
// afterInspector, enumerable as an object literal defines them.
//
pub fn create_fatal_exception_stack_enhancers(rt: *Runtime, state: Value) Thrown!Value {
    const enhancers = object.create_plain_object(rt);
    try object.create_data_property_or_throw(rt, enhancers, define.key_of(rt, "beforeInspector"), make_arrow(rt, state, before_inspector_body, "beforeInspector", 1));
    try object.create_data_property_or_throw(rt, enhancers, define.key_of(rt, "afterInspector"), make_arrow(rt, state, after_inspector_body, "afterInspector", 1));
    return enhancers;
}

//
// beforeInspector(error): sets error.stack to what error[kEnhanceStackBeforeInspector]()
// gives when that is a function, ignoring an error it throws, and gives error.stack.
//
pub fn before_inspector_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const error_value = argument(call, 0);
    const key = try node_shared.state_get(rt, state, "kEnhanceStackBeforeInspector");
    if (!object.is_callable(try conversions.get_value_property(rt, error_value, key))) {
        return node_shared.property(rt, error_value, "stack");
    }
    enhance_stack(rt, error_value, key) catch |thrown| {
        _ = try caught(rt, thrown);
    };
    return node_shared.property(rt, error_value, "stack");
}

//
// The try block of beforeInspector: error.stack = error[kEnhanceStackBeforeInspector]();
//
pub fn enhance_stack(rt: *Runtime, error_value: Value, key: Value) Thrown!void {
    const method = try conversions.get_value_property(rt, error_value, key);
    const stack = try function.call(rt, method, error_value, &.{});
    try node_shared.set_property(rt, error_value, "stack", stack);
}

//
// The useColors of afterInspector: false on a Windows older than 10.0.14393, whose console
// does not take ANSI escapes, as getOSInformation()[2] split at its dots gives the version.
//
pub fn windows_console_takes_colors(rt: *Runtime) Thrown!bool {
    if (rt.platform.os != .windows) {
        return true;
    }
    var buffer: [256]u8 = undefined;
    const release = platform_module.system_release(&rt.platform, &buffer) orelse "";
    // ArrayPrototypeMap(StringPrototypeSplit(info[2], '.', 3), Number)
    var parts = std.mem.splitScalar(u8, release, '.');
    var ver: [3]f64 = .{ std.math.nan(f64), std.math.nan(f64), std.math.nan(f64) };
    var count: usize = 0;
    while (parts.next()) |part| {
        if (count == 3) {
            break;
        }
        ver[count] = try conversions.to_number(rt, string.string_from_wtf8(rt, part));
        count += 1;
    }
    return !(ver[0] != 10 or ver[2] < 14393);
}

//
// afterInspector(error): error inspected with colors where the standard error stream takes
// them, customInspect off and a depth of at least 5, or the original stack when inspecting
// throws.
//
pub fn after_inspector_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const error_value = argument(call, 0);
    const original_stack = try node_shared.property(rt, error_value, "stack");
    const use_colors = try windows_console_takes_colors(rt);
    const inspect = try node_shared.state_get(rt, state, "inspect");
    const default_options = try inspect_default_options(rt, state);
    const default_colors = try node_shared.property(rt, default_options, "colors");
    var colors = value_module.from_boolean(use_colors);
    if (use_colors) {
        const util_colors = try lazy_require(rt, "node:internal/util/colors", "default");
        const process = try lazy_require(rt, "node:internal/globals/process", "default");
        colors = try node_shared.call_method(rt, util_colors, "shouldColorize", &.{try node_shared.property(rt, process, "stderr")});
        if (!conversions.to_boolean(colors)) {
            colors = default_colors;
        }
    }
    return after_inspector_try(rt, state, inspect, error_value, colors) catch |thrown| {
        _ = try caught(rt, thrown);
        return original_stack;
    };
}

//
// The try block of afterInspector: inspect(error, { colors, customInspect: false, depth:
// MathMax(inspect.defaultOptions.depth, 5) }).
//
pub fn after_inspector_try(rt: *Runtime, state: Value, inspect: Value, error_value: Value, colors: Value) Thrown!Value {
    const options = object.create_plain_object(rt);
    try object.create_data_property_or_throw(rt, options, define.key_of(rt, "colors"), colors);
    try object.create_data_property_or_throw(rt, options, define.key_of(rt, "customInspect"), value_module.false_value);
    const depth = try node_shared.property(rt, try inspect_default_options(rt, state), "depth");
    const depth_number = try conversions.to_number(rt, depth);
    const most = if (std.math.isNan(depth_number)) depth_number else @max(depth_number, 5);
    try object.create_data_property_or_throw(rt, options, define.key_of(rt, "depth"), value_module.from_number(most));
    return function.call(rt, inspect, undefined_value, &.{ error_value, options });
}

//
// Makes the AbortError class, extending the primordial Error.
//
pub fn create_abort_error(rt: *Runtime, state: Value) Thrown!Value {
    const base = runtime_state.intrinsic(rt, .error_constructor);
    return create_class_of(rt, state, base, abort_error_constructor, "AbortError", 0);
}

//
// AbortError's constructor(message = 'The operation was aborted', options = undefined):
// options that are neither undefined nor of type object throw ERR_INVALID_ARG_TYPE before
// super(message, options), then code and name are assigned.
//
pub fn abort_error_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "AbortError");
    const state = try module_state_of(rt, call);
    const message = messages.default_of(argument(call, 0), messages.text(rt, "The operation was aborted"));
    const options = argument(call, 1);
    if (options != undefined_value and !is_type_object(options)) {
        const invalid = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE");
        return node_shared.throw_node_error(rt, invalid, &.{ messages.text(rt, "options"), messages.text(rt, "Object"), options });
    }
    const made = try super_error(rt, call, &.{ message, options });
    try node_shared.set_property(rt, made, "code", messages.text(rt, "ABORT_ERR"));
    try node_shared.set_property(rt, made, "name", messages.text(rt, "AbortError"));
    return made;
}

//
// function genericNodeError(message, errorProperties) { const err = new Error(message);
// ObjectAssign(err, errorProperties); return err; }, which create_errors wraps with
// hideStackFrames.
//
pub fn generic_node_error_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const error_constructor = runtime_state.intrinsic(rt, .error_constructor);
    const err = try function.construct(rt, error_constructor, &.{argument(call, 0)}, error_constructor);
    _ = try node_shared.call_primordial(rt, &object_builtins.assign, undefined_value, &.{ err, argument(call, 1) });
    return node_shared.finish_construct(made, err);
}

//
// The determineSpecificType export.
//
pub fn determine_specific_type_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const described = try messages.determine_specific_type(rt, argument(call, 0));
    return node_shared.finish_construct(made, described);
}

//
// The formatList export: formatList(array, type = 'and').
//
pub fn format_list_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const kind = messages.default_of(argument(call, 1), messages.text(rt, "and"));
    const listed = try messages.format_list(rt, argument(call, 0), kind);
    return node_shared.finish_construct(made, listed);
}

//
// isErrorStackTraceLimitWritable() of lib/internal/errors.js.
//
pub fn is_error_stack_trace_limit_writable_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const writable = try is_error_stack_trace_limit_writable(rt);
    return node_shared.finish_construct(made, value_module.from_boolean(writable));
}

//
// Whether `value` has the type "object": null, or an object that is not callable.
//
pub fn is_type_object(value: Value) bool {
    return value == null_value or node_shared.has_object_type(value);
}

//
// throw new ERR_X.HideStackFramesError(...arguments), the class validators.js destructures
// from codes when it loads.
//
pub fn throw_hidden(rt: *Runtime, state: Value, code: []const u8, arguments: []const Value) Thrown {
    const codes = try node_shared.state_get(rt, state, "codes");
    const class = try node_shared.property(rt, codes, code);
    const hidden = try node_shared.property(rt, class, "HideStackFramesError");
    return node_shared.throw_node_error(rt, hidden, arguments);
}

//
// Calls the validator export `name` of the module state, as validators.js calls its own
// wrapped validators.
//
pub fn call_validator(rt: *Runtime, state: Value, name: []const u8, arguments: []const Value) Thrown!void {
    const validator = try node_shared.state_get(rt, state, name);
    _ = try function.call(rt, validator, undefined_value, arguments);
}

//
// `${name}[${i}]`, the name of an element for the array validators.
//
pub fn element_name(rt: *Runtime, name: Value, index: u64) Thrown!Value {
    return messages.join(rt, &.{
        try messages.str(rt, name),
        messages.text(rt, "["),
        try messages.str(rt, value_module.from_number(@floatFromInt(index))),
        messages.text(rt, "]"),
    });
}

//
// value[i] for the array validators' loops.
//
pub fn element_at(rt: *Runtime, value: Value, index: u64) Thrown!Value {
    const key = try conversions.to_property_key(rt, value_module.from_number(@floatFromInt(index)));
    return conversions.get_value_property(rt, value, key);
}

//
// i < value.length for the array validators' loops, reading the length each time round.
//
pub fn below_length(rt: *Runtime, value: Value, index: u64) Thrown!bool {
    const length = try node_shared.property(rt, value, "length");
    return operators.compare(rt, .less, value_module.from_number(@floatFromInt(index)), length);
}

//
// Makes the validators jsn's modules import from this module, each a hideStackFrames-wrapped
// arrow function of lib/internal/validators.js but validateUnion, a plain function
// declaration there, and the kValidateObject constants.
//
pub fn create_validators(rt: *Runtime, state: Value) Thrown!void {
    const Validator = struct { name: []const u8, body: define.NativeBody, length: u32 };
    const validators = [_]Validator{
        .{ .name = "validateInteger", .body = validate_integer_body, .length = 2 },
        .{ .name = "validateUint32", .body = validate_uint32_body, .length = 2 },
        .{ .name = "validateString", .body = validate_string_body, .length = 2 },
        .{ .name = "validateNumber", .body = validate_number_body, .length = 2 },
        .{ .name = "validateOneOf", .body = validate_one_of_body, .length = 3 },
        .{ .name = "validateBoolean", .body = validate_boolean_body, .length = 2 },
        .{ .name = "validateObject", .body = validate_object_body, .length = 2 },
        .{ .name = "validateArray", .body = validate_array_body, .length = 2 },
        .{ .name = "validateStringArray", .body = validate_string_array_body, .length = 2 },
        .{ .name = "validateBooleanArray", .body = validate_boolean_array_body, .length = 2 },
        .{ .name = "validateBuffer", .body = validate_buffer_body, .length = 1 },
        .{ .name = "validateAbortSignal", .body = validate_abort_signal_body, .length = 2 },
        .{ .name = "validateFunction", .body = validate_function_body, .length = 2 },
        .{ .name = "validateThisInternalField", .body = validate_this_internal_field_body, .length = 3 },
    };
    inline for (validators) |validator| {
        const arrow = make_arrow(rt, state, validator.body, "", validator.length);
        node_shared.state_set(rt, state, validator.name, try hide_stack_frames(rt, arrow));
    }
    node_shared.state_set(rt, state, "validateUnion", make_function(rt, state, validate_union_body, "validateUnion", 3));
    node_shared.state_set(rt, state, "kValidateObjectNone", value_module.from_number(0));
    node_shared.state_set(rt, state, "kValidateObjectAllowNullable", value_module.from_number(1));
    node_shared.state_set(rt, state, "kValidateObjectAllowArray", value_module.from_number(2));
    node_shared.state_set(rt, state, "kValidateObjectAllowFunction", value_module.from_number(4));
    node_shared.state_set(rt, state, "kValidateObjectAllowObjects", value_module.from_number(6));
    node_shared.state_set(rt, state, "kValidateObjectAllowObjectsAndNull", value_module.from_number(7));
}

//
// NumberIsInteger(value) for a number.
//
pub fn number_is_integer(value: Value) bool {
    const number = value_module.to_number_unchecked(value);
    return std.math.isFinite(number) and @trunc(number) == number;
}

//
// `>= ${min} && <= ${max}`, the range of validateInteger and validateUint32.
//
pub fn between_text(rt: *Runtime, min: Value, max: Value) Thrown!Value {
    return messages.join(rt, &.{ messages.text(rt, ">= "), try messages.str(rt, min), messages.text(rt, " && <= "), try messages.str(rt, max) });
}

//
// (value, name, min = NumberMIN_SAFE_INTEGER, max = NumberMAX_SAFE_INTEGER) => { ... } of
// validateInteger.
//
pub fn validate_integer_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const value = argument(call, 0);
    const name = argument(call, 1);
    const min = messages.default_of(argument(call, 2), value_module.from_number(-9007199254740991));
    const max = messages.default_of(argument(call, 3), value_module.from_number(9007199254740991));
    if (!value_module.is_number(value)) {
        return throw_hidden(rt, state, "ERR_INVALID_ARG_TYPE", &.{ name, messages.text(rt, "number"), value });
    }
    if (!number_is_integer(value)) {
        return throw_hidden(rt, state, "ERR_OUT_OF_RANGE", &.{ name, messages.text(rt, "an integer"), value });
    }
    if (try operators.compare(rt, .less, value, min) or try operators.compare(rt, .greater, value, max)) {
        return throw_hidden(rt, state, "ERR_OUT_OF_RANGE", &.{ name, try between_text(rt, min, max), value });
    }
    return undefined_value;
}

//
// (value, name, positive = false) => { ... } of validateUint32.
//
pub fn validate_uint32_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const value = argument(call, 0);
    const name = argument(call, 1);
    const positive = messages.default_of(argument(call, 2), value_module.false_value);
    if (!value_module.is_number(value)) {
        return throw_hidden(rt, state, "ERR_INVALID_ARG_TYPE", &.{ name, messages.text(rt, "number"), value });
    }
    if (!number_is_integer(value)) {
        return throw_hidden(rt, state, "ERR_OUT_OF_RANGE", &.{ name, messages.text(rt, "an integer"), value });
    }
    const min = value_module.from_number(if (conversions.to_boolean(positive)) 1 else 0);
    // 2 ** 32 === 4294967296
    const max = value_module.from_number(4_294_967_295);
    if (try operators.compare(rt, .less, value, min) or try operators.compare(rt, .greater, value, max)) {
        return throw_hidden(rt, state, "ERR_OUT_OF_RANGE", &.{ name, try between_text(rt, min, max), value });
    }
    return undefined_value;
}

//
// (value, name) => { ... } of validateString.
//
pub fn validate_string_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const value = argument(call, 0);
    if (!value_module.is_string(value)) {
        return throw_hidden(rt, node_shared.state_of(call), "ERR_INVALID_ARG_TYPE", &.{ argument(call, 1), messages.text(rt, "string"), value });
    }
    return undefined_value;
}

//
// (value, name, min = undefined, max) => { ... } of validateNumber: ERR_OUT_OF_RANGE below
// min, above max, or NaN with a bound given, a bound of null or undefined not counting.
//
pub fn validate_number_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const value = argument(call, 0);
    const name = argument(call, 1);
    const min = argument(call, 2);
    const max = argument(call, 3);
    if (!value_module.is_number(value)) {
        return throw_hidden(rt, state, "ERR_INVALID_ARG_TYPE", &.{ name, messages.text(rt, "number"), value });
    }
    const has_min = min != null_value and min != undefined_value;
    const has_max = max != null_value and max != undefined_value;
    var out_of_range = has_min and try operators.compare(rt, .less, value, min);
    if (!out_of_range) {
        out_of_range = has_max and try operators.compare(rt, .greater, value, max);
    }
    if (!out_of_range) {
        out_of_range = (has_min or has_max) and std.math.isNan(value_module.to_number_unchecked(value));
    }
    if (out_of_range) {
        const range = try messages.join(rt, &.{
            if (has_min) try messages.join(rt, &.{ messages.text(rt, ">= "), try messages.str(rt, min) }) else messages.text(rt, ""),
            messages.text(rt, if (has_min and has_max) " && " else ""),
            if (has_max) try messages.join(rt, &.{ messages.text(rt, "<= "), try messages.str(rt, max) }) else messages.text(rt, ""),
        });
        return throw_hidden(rt, state, "ERR_OUT_OF_RANGE", &.{ name, range, value });
    }
    return undefined_value;
}

//
// (value, name, oneOf) => { ... } of validateOneOf: the choices quoted when they are strings
// and converted with String otherwise, joined with ", ".
//
pub fn validate_one_of_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const value = argument(call, 0);
    const one_of = argument(call, 2);
    const included = try node_shared.call_primordial(rt, &array_builtins.includes, one_of, &.{value});
    if (!conversions.to_boolean(included)) {
        const callback = make_arrow(rt, undefined_value, choice_text_body, "", 1);
        const mapped = try node_shared.call_primordial(rt, &array_builtins.map, one_of, &.{callback});
        const allowed = try node_shared.call_primordial(rt, &array_builtins.join, mapped, &.{messages.text(rt, ", ")});
        const reason = try operators.add(rt, messages.text(rt, "must be one of: "), allowed);
        return throw_hidden(rt, node_shared.state_of(call), "ERR_INVALID_ARG_VALUE", &.{ argument(call, 1), value, reason });
    }
    return undefined_value;
}

//
// (v) => (typeof v === 'string' ? `'${v}'` : String(v)), validateOneOf's map callback.
//
pub fn choice_text_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const choice = argument(call, 0);
    if (value_module.is_string(choice)) {
        return messages.join(rt, &.{ messages.text(rt, "'"), choice, messages.text(rt, "'") });
    }
    return function.call(rt, runtime_state.intrinsic(rt, .string_constructor), undefined_value, &.{choice});
}

//
// (value, name) => { ... } of validateBoolean.
//
pub fn validate_boolean_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const value = argument(call, 0);
    if (!value_module.is_boolean(value)) {
        return throw_hidden(rt, node_shared.state_of(call), "ERR_INVALID_ARG_TYPE", &.{ argument(call, 1), messages.text(rt, "boolean"), value });
    }
    return undefined_value;
}

//
// (kValidateObjectX & options) === 0, the bitwise AND converting options as `&` does.
//
pub fn option_clear(rt: *Runtime, flag: f64, options: Value) Thrown!bool {
    const masked = try operators.numeric(rt, .bitwise_and, value_module.from_number(flag), options);
    return value_module.is_number(masked) and value_module.to_number_unchecked(masked) == 0;
}

//
// (value, name, options = kValidateObjectNone) => { ... } of validateObject.
//
pub fn validate_object_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const value = argument(call, 0);
    const name = argument(call, 1);
    const options = messages.default_of(argument(call, 2), value_module.from_number(0));
    const expected = messages.text(rt, "Object");
    if (value_module.is_number(options) and value_module.to_number_unchecked(options) == 0) {
        if (value == null_value or try object.is_array_or_throw(rt, value)) {
            return throw_hidden(rt, state, "ERR_INVALID_ARG_TYPE", &.{ name, expected, value });
        }
        if (!is_type_object(value)) {
            return throw_hidden(rt, state, "ERR_INVALID_ARG_TYPE", &.{ name, expected, value });
        }
    } else {
        const throw_on_nullable = try option_clear(rt, 1, options);
        if (throw_on_nullable and value == null_value) {
            return throw_hidden(rt, state, "ERR_INVALID_ARG_TYPE", &.{ name, expected, value });
        }
        const throw_on_array = try option_clear(rt, 2, options);
        if (throw_on_array and try object.is_array_or_throw(rt, value)) {
            return throw_hidden(rt, state, "ERR_INVALID_ARG_TYPE", &.{ name, expected, value });
        }
        const throw_on_function = try option_clear(rt, 4, options);
        if (!is_type_object(value) and (throw_on_function or !object.is_callable(value))) {
            return throw_hidden(rt, state, "ERR_INVALID_ARG_TYPE", &.{ name, expected, value });
        }
    }
    return undefined_value;
}

//
// (value, name, minLength = 0) => { ... } of validateArray.
//
pub fn validate_array_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const value = argument(call, 0);
    const name = argument(call, 1);
    const min_length = messages.default_of(argument(call, 2), value_module.from_number(0));
    if (!try object.is_array_or_throw(rt, value)) {
        return throw_hidden(rt, state, "ERR_INVALID_ARG_TYPE", &.{ name, messages.text(rt, "Array"), value });
    }
    if (try operators.compare(rt, .less, try node_shared.property(rt, value, "length"), min_length)) {
        const reason = try messages.join(rt, &.{ messages.text(rt, "must have a length of at least "), try messages.str(rt, min_length) });
        return throw_hidden(rt, state, "ERR_INVALID_ARG_VALUE", &.{ name, value, reason });
    }
    return undefined_value;
}

//
// (value, name) => { ... } of validateStringArray: validateArray, then each element read
// as the loop reads it, the failing one read again for the error.
//
pub fn validate_string_array_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const value = argument(call, 0);
    const name = argument(call, 1);
    try call_validator(rt, state, "validateArray", &.{ value, name });
    var index: u64 = 0;
    while (try below_length(rt, value, index)) : (index += 1) {
        if (!value_module.is_string(try element_at(rt, value, index))) {
            const element_name_value = try element_name(rt, name, index);
            return throw_hidden(rt, state, "ERR_INVALID_ARG_TYPE", &.{ element_name_value, messages.text(rt, "string"), try element_at(rt, value, index) });
        }
    }
    return undefined_value;
}

//
// (value, name) => { ... } of validateBooleanArray: value[i] !== true && value[i] !== false
// reads an element up to twice, and the failing one once more for the error.
//
pub fn validate_boolean_array_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const value = argument(call, 0);
    const name = argument(call, 1);
    try call_validator(rt, state, "validateArray", &.{ value, name });
    var index: u64 = 0;
    while (try below_length(rt, value, index)) : (index += 1) {
        if (try element_at(rt, value, index) != value_module.true_value and try element_at(rt, value, index) != value_module.false_value) {
            const element_name_value = try element_name(rt, name, index);
            return throw_hidden(rt, state, "ERR_INVALID_ARG_TYPE", &.{ element_name_value, messages.text(rt, "boolean"), try element_at(rt, value, index) });
        }
    }
    return undefined_value;
}

//
// (buffer, name = 'buffer') => { ... } of validateBuffer, isArrayBufferView being a typed
// array or a DataView, as ArrayBuffer.isView checks it.
//
pub fn validate_buffer_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const buffer = argument(call, 0);
    const name = messages.default_of(argument(call, 1), messages.text(rt, "buffer"));
    const is_view = value_module.is_object(buffer) and
        (object_layout.class_of(buffer) == .typed_array or object_layout.class_of(buffer) == .data_view);
    if (!is_view) {
        const expected = try messages.array_of(rt, &.{ messages.text(rt, "Buffer"), messages.text(rt, "TypedArray"), messages.text(rt, "DataView") });
        return throw_hidden(rt, node_shared.state_of(call), "ERR_INVALID_ARG_TYPE", &.{ name, expected, buffer });
    }
    return undefined_value;
}

//
// (signal, name) => { ... } of validateAbortSignal: undefined, or an object with an aborted
// property found by `in`.
//
pub fn validate_abort_signal_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const signal = argument(call, 0);
    if (signal != undefined_value and (signal == null_value or !is_type_object(signal) or
        !try operators.has_property_operator(rt, define.key_of(rt, "aborted"), signal)))
    {
        return throw_hidden(rt, node_shared.state_of(call), "ERR_INVALID_ARG_TYPE", &.{ argument(call, 1), messages.text(rt, "AbortSignal"), signal });
    }
    return undefined_value;
}

//
// (value, name) => { ... } of validateFunction.
//
pub fn validate_function_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const value = argument(call, 0);
    if (!object.is_callable(value)) {
        return throw_hidden(rt, node_shared.state_of(call), "ERR_INVALID_ARG_TYPE", &.{ argument(call, 1), messages.text(rt, "Function"), value });
    }
    return undefined_value;
}

//
// (object, fieldKey, className) => { ... } of validateThisInternalField: ERR_INVALID_THIS
// unless `object` is an object, not null, with an own property fieldKey, which the
// primordial Object.prototype.hasOwnProperty checks.
//
pub fn validate_this_internal_field_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const target = argument(call, 0);
    if (!is_type_object(target) or target == null_value or
        !conversions.to_boolean(try node_shared.call_primordial(rt, &object_builtins.has_own_property, target, &.{argument(call, 1)})))
    {
        return throw_hidden(rt, node_shared.state_of(call), "ERR_INVALID_THIS", &.{argument(call, 2)});
    }
    return undefined_value;
}

//
// function validateUnion(value, name, union): not wrapped by hideStackFrames, but throwing
// the HideStackFramesError class all the same, as validators.js destructured it.
//
pub fn validate_union_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const value = argument(call, 0);
    const union_value = argument(call, 2);
    const included = try node_shared.call_primordial(rt, &array_builtins.includes, union_value, &.{value});
    if (!conversions.to_boolean(included)) {
        const joined = try node_shared.call_primordial(rt, &array_builtins.join, union_value, &.{messages.text(rt, "|")});
        const expected = try messages.join(rt, &.{ messages.text(rt, "('"), try messages.str(rt, joined), messages.text(rt, "')") });
        return throw_hidden(rt, node_shared.state_of(call), "ERR_INVALID_ARG_TYPE", &.{ argument(call, 1), expected, value });
    }
    return node_shared.finish_construct(made, undefined_value);
}

//
// Makes the inspect export, which jsn's modules call where node's call
// require('internal/util/inspect').inspect, and the default options its own inspect uses
// when node:util is not in the program.
//
pub fn create_inspect(rt: *Runtime, state: Value) Thrown!void {
    const defaults = object.create_plain_object(rt);
    const Default = struct { name: []const u8, value: Value };
    const values = [_]Default{
        .{ .name = "showHidden", .value = value_module.false_value },
        .{ .name = "depth", .value = value_module.from_number(2) },
        .{ .name = "colors", .value = value_module.false_value },
        .{ .name = "customInspect", .value = value_module.true_value },
        .{ .name = "showProxy", .value = value_module.false_value },
        .{ .name = "maxArrayLength", .value = value_module.from_number(100) },
        .{ .name = "maxStringLength", .value = value_module.from_number(10000) },
        .{ .name = "breakLength", .value = value_module.from_number(80) },
        .{ .name = "compact", .value = value_module.from_number(3) },
        .{ .name = "sorted", .value = value_module.false_value },
        .{ .name = "getters", .value = value_module.false_value },
        .{ .name = "numericSeparator", .value = value_module.false_value },
    };
    for (values) |entry| {
        try object.create_data_property_or_throw(rt, defaults, define.key_of(rt, entry.name), entry.value);
    }
    // ObjectSeal({ ... })
    _ = try object.set_integrity_level(rt, defaults, false);
    node_shared.state_set(rt, state, "inspectDefaultOptions", defaults);
    const stylize = make_function(rt, state, stylize_no_color_body, "stylizeNoColor", 1);
    node_shared.state_set(rt, state, "stylizeNoColor", stylize);
    node_shared.state_set(rt, state, "inspect", make_function(rt, state, inspect_body, "inspect", 2));
}

//
// The default options node's inspect starts from: util.inspect.defaultOptions once node:util
// is in the program, which is lib/internal/util/inspect.js's own object, and otherwise this
// module's copy, which no program can reach.
//
pub fn inspect_default_options(rt: *Runtime, state: Value) Thrown!Value {
    if (object.is_callable(rt.inspect_function)) {
        return node_shared.property(rt, rt.inspect_function, "defaultOptions");
    }
    return node_shared.state_get(rt, state, "inspectDefaultOptions");
}

//
// function stylizeNoColor(str) { return str; }
//
pub fn stylize_no_color_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    return node_shared.finish_construct(made, argument(call, 0));
}

//
// inspect(value, opts) of lib/internal/util/inspect.js. Node's modules share that one
// function, so once node:util is in the program this calls util.inspect itself. Otherwise it
// builds inspect's context as the JavaScript does: stylize, the default options, the legacy
// depth and colors arguments, showHidden from a boolean opts, and each own enumerable key of
// a truthy opts that the defaults hold or that is stylize, the opts kept as userOptions for
// any other key; null maxArrayLength and maxStringLength become Infinity; then the runtime's
// inspect formats the value with that context.
//
pub fn inspect_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    if (object.is_callable(rt.inspect_function)) {
        const shown = try function.call(rt, rt.inspect_function, undefined_value, call.arguments);
        return node_shared.finish_construct(made, shown);
    }
    const state = node_shared.state_of(call);
    const ctx = object.create_plain_object(rt);
    const defaults = try node_shared.state_get(rt, state, "inspectDefaultOptions");
    try object.create_data_property_or_throw(rt, ctx, define.key_of(rt, "stylize"), try node_shared.state_get(rt, state, "stylizeNoColor"));
    for ([_][]const u8{ "showHidden", "depth", "colors", "customInspect", "showProxy", "maxArrayLength", "maxStringLength", "breakLength", "compact", "sorted", "getters", "numericSeparator" }) |name| {
        try object.create_data_property_or_throw(rt, ctx, define.key_of(rt, name), try node_shared.property(rt, defaults, name));
    }
    if (call.arguments.len > 1) {
        if (call.arguments.len > 2) {
            if (argument(call, 2) != undefined_value) {
                try node_shared.set_property(rt, ctx, "depth", argument(call, 2));
            }
            if (call.arguments.len > 3 and argument(call, 3) != undefined_value) {
                try node_shared.set_property(rt, ctx, "colors", argument(call, 3));
            }
        }
        const opts = argument(call, 1);
        if (value_module.is_boolean(opts)) {
            try node_shared.set_property(rt, ctx, "showHidden", opts);
        } else if (conversions.to_boolean(opts)) {
            const opt_keys = try node_shared.call_primordial(rt, &object_builtins.keys, undefined_value, &.{opts});
            const count = try node_shared.array_length(rt, opt_keys);
            var index: u64 = 0;
            while (index < count) : (index += 1) {
                const key = try node_shared.array_at(rt, opt_keys, index);
                const known = conversions.to_boolean(try node_shared.call_primordial(rt, &object_builtins.has_own_property, defaults, &.{key}));
                if (known or string.equals_latin1(rt, key, "stylize")) {
                    const property_key = try conversions.to_property_key(rt, key);
                    try object.set_property(rt, ctx, property_key, try conversions.get_value_property(rt, opts, property_key));
                } else if (try node_shared.property(rt, ctx, "userOptions") == undefined_value) {
                    try node_shared.set_property(rt, ctx, "userOptions", opts);
                }
            }
        }
    }
    for ([_][]const u8{ "maxArrayLength", "maxStringLength" }) |name| {
        if (try node_shared.property(rt, ctx, name) == null_value) {
            try node_shared.set_property(rt, ctx, name, value_module.from_number(std.math.inf(f64)));
        }
    }
    const gpa = runtime_state.system_allocator(rt);
    var shown: inspect_module.Text = .empty;
    defer shown.deinit(gpa);
    try inspect_module.inspect_with_options(rt, &shown, argument(call, 0), ctx);
    return node_shared.finish_construct(made, string.string_from_wtf8(rt, shown.items));
}

//
// The base class an E() call names, as the module's primordials and its own SystemError
// give it.
//
pub fn base_class(rt: *Runtime, state: Value, base: codes_table.Base) Thrown!Value {
    return switch (base) {
        .Error => runtime_state.intrinsic(rt, .error_constructor),
        .TypeError => runtime_state.intrinsic(rt, .type_error_constructor),
        .RangeError => runtime_state.intrinsic(rt, .range_error_constructor),
        .SyntaxError => runtime_state.intrinsic(rt, .syntax_error_constructor),
        .URIError => runtime_state.intrinsic(rt, .uri_error_constructor),
        .SystemError => node_shared.state_get(rt, state, "SystemError"),
    };
}

//
// The name of a class an E() call names, which E reads as clazz.name to key the class it
// makes for it.
//
pub fn base_name(base: codes_table.Base) []const u8 {
    return @tagName(base);
}

//
// E(sym, val, def, ...otherClasses) for the entry at `index`: makes the code's class, the
// classes for its other classes and its HideStackFramesError classes, and assigns the class
// to codes[sym]. messages.set(sym, val) is the entry itself.
//
pub fn define_code(rt: *Runtime, state: Value, codes: Value, index: usize) Thrown!void {
    const entry = codes_table.entries[index];
    const def = try base_class(rt, state, entry.base);
    const err_class = if (entry.base == .SystemError)
        make_system_error_with_code(rt, state, index)
    else
        try make_node_error_with_code(rt, state, def, index);
    if (entry.others.len != 0) {
        for (entry.others) |other| {
            const clazz = try base_class(rt, state, other);
            const made = try make_node_error_with_code(rt, state, clazz, index);
            try node_shared.set_property(rt, err_class, base_name(other), made);
            if (entry.hide_stack_frames) {
                const held = try node_shared.property(rt, err_class, base_name(other));
                const hidden = try make_node_error_for_hide_stack_frame(rt, state, held, clazz);
                try node_shared.set_property(rt, held, "HideStackFramesError", hidden);
            }
        }
    }
    if (entry.hide_stack_frames) {
        const hidden = try make_node_error_for_hide_stack_frame(rt, state, err_class, def);
        try node_shared.set_property(rt, err_class, "HideStackFramesError", hidden);
    }
    try node_shared.set_property(rt, codes, entry.code, err_class);
}

//
// getExpectedArgumentLength(msg): how many of util.format's %d, %f, %i, %j, %o, %O and %s
// the message string holds, as the global /%[dfijoOs]/g counts its matches.
//
pub fn expected_argument_length(message: []const u8) usize {
    var count: usize = 0;
    var index: usize = 0;
    while (index + 1 < message.len) {
        if (message[index] == '%' and std.mem.indexOfScalar(u8, "dfijoOs", message[index + 1]) != null) {
            count += 1;
            index += 2;
        } else {
            index += 1;
        }
    }
    return count;
}

//
// makeNodeErrorWithCode(Base, key): the NodeError class for the entry at `index`, extending
// `base`. Its prototype has the `constructor` getter that gives Base, the [kIsNodeError]
// getter and toString, in the order the class body defines them.
//
pub fn make_node_error_with_code(rt: *Runtime, state: Value, base: Value, index: usize) Thrown!Value {
    const class_state = node_shared.make_state(rt);
    node_shared.state_set(rt, class_state, "moduleState", state);
    node_shared.state_set(rt, class_state, "index", value_module.from_number(@floatFromInt(index)));
    node_shared.state_set(rt, class_state, "base", base);
    const prototype = try class_prototype(rt, base);
    const parent = try class_parent(rt, base);
    const constructor = node_shared.create_class(rt, node_error_constructor, "NodeError", 0, prototype, parent, class_state);
    define_getter(rt, prototype, runtime_state.name_value(rt, .constructor), base_getter, class_state);
    define_getter(rt, prototype, rt.node_is_node_error, is_node_error_getter, class_state);
    node_shared.define_kept_method(rt, prototype, "toString", node_error_to_string, 0, class_state, false, @src());
    return constructor;
}

//
// Defines a getter of a class body, `get [key]() {...}`, on `target`: not enumerable,
// configurable, named "get " and the key, holding `class_state` in its first slot.
//
pub fn define_getter(rt: *Runtime, target: Value, key: Value, comptime body: define.NativeBody, class_state: Value) void {
    const getter = define.create_function(rt, body, define.accessor_name(rt, key, "get "), 0);
    define.slots_of(getter)[0] = class_state;
    var descriptor: object.PropertyDescriptor = .{
        .getter = getter,
        .fields = object.descriptor_field.has_get | object.descriptor_field.has_set |
            object.descriptor_field.has_enumerable | object.descriptor_field.has_configurable |
            object.descriptor_field.configurable,
    };
    object.define_property_or_throw(rt, target, key, &descriptor) catch unreachable;
}

//
// The entry index a class state holds.
//
pub fn index_of_class(rt: *Runtime, class_state: Value) Thrown!usize {
    const held = try node_shared.state_get(rt, class_state, "index");
    const number = value_module.to_number_unchecked(held);
    assert(number >= 0 and number < codes_table.entries.len);
    return @intFromFloat(number);
}

//
// The constructor of NodeError, with the three bodies makeNodeErrorWithCode chooses from by
// the message: a function message makes the error with no message, defines code as the
// class field does, then defines the message getMessage gives; a string message checks the
// argument count first, then makes the error with the message, formatted when it takes
// arguments, and defines code.
//
pub fn node_error_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "NodeError");
    const class_state = node_shared.state_of(call);
    const state = try node_shared.state_get(rt, class_state, "moduleState");
    const index = try index_of_class(rt, class_state);
    const entry = codes_table.entries[index];
    const base = try node_shared.state_get(rt, class_state, "base");
    const key = messages.text(rt, entry.code);
    switch (entry.message) {
        .function => {
            const made = try function.construct(rt, base, &.{}, call.new_target);
            try define_code_field(rt, made, key);
            const message = try get_message(rt, state, index, call.arguments, made);
            var descriptor = object.data_descriptor(message, attribute.writable | attribute.configurable);
            try object.define_property_or_throw(rt, made, runtime_state.name_value(rt, .message), &descriptor);
            return made;
        },
        .text => |template| {
            const expected = expected_argument_length(template);
            try check_argument_length(rt, state, entry.code, call.arguments.len, expected);
            var message = messages.text(rt, template);
            if (expected != 0) {
                message = try format_message(rt, message, call.arguments);
            }
            const made = try function.construct(rt, base, &.{message}, call.new_target);
            try define_code_field(rt, made, key);
            return made;
        },
    }
}

//
// The class field `code = key`, which CreateDataPropertyOrThrow defines on the new error.
//
pub fn define_code_field(rt: *Runtime, made: Value, key: Value) Thrown!void {
    try object.create_data_property_or_throw(rt, made, define.key_of(rt, "code"), key);
}

//
// assert(args.length === expectedLength, ...) of the constructor and of getMessage.
//
pub fn check_argument_length(rt: *Runtime, state: Value, code: []const u8, given: usize, expected: usize) Thrown!void {
    if (given == expected) {
        return;
    }
    return throw_length_assertion(rt, state, code, given, expected);
}

//
// Throws ERR_INTERNAL_ASSERTION with the text the module's argument-count assertions give.
//
pub fn throw_length_assertion(rt: *Runtime, state: Value, code: []const u8, given: usize, expected: usize) Thrown {
    var buffer: [256]u8 = undefined;
    const message = std.fmt.bufPrint(
        &buffer,
        "Code: {s}; The provided arguments length ({d}) does not match the required ones ({d}).",
        .{ code, given, expected },
    ) catch unreachable;
    return throw_internal_assertion(rt, state, messages.text(rt, message));
}

//
// assert() of lib/internal/assert.js failing: throws new ERR_INTERNAL_ASSERTION(message),
// read from the module's codes as lazyError reads it.
//
pub fn throw_internal_assertion(rt: *Runtime, state: Value, message: Value) Thrown {
    const codes = try node_shared.state_get(rt, state, "codes");
    const constructor = try node_shared.property(rt, codes, "ERR_INTERNAL_ASSERTION");
    const made = try function.construct(rt, constructor, &.{message}, constructor);
    return runtime_state.throw_value(rt, made);
}

//
// util.format(msg, ...args), through lib/internal/util/inspect.js's format.
//
pub fn format_message(rt: *Runtime, template: Value, arguments: []const Value) Thrown!Value {
    const node_util = @import("node-util.zig");
    const gpa = runtime_state.system_allocator(rt);
    var with_template: std.ArrayList(Value) = .empty;
    defer with_template.deinit(gpa);
    runtime_state.root_values(rt, &with_template.items);
    defer runtime_state.unroot_values(rt, &with_template.items);
    with_template.append(gpa, template) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    with_template.appendSlice(gpa, arguments) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    return node_util.format_arguments_value(rt, with_template.items);
}

//
// getMessage(key, args, self) for the entry at `index`: calls a message function with the
// error as `this`, after checking it has at least as many arguments as the function's
// length, or formats a message string after checking the count of its placeholders.
//
pub fn get_message(rt: *Runtime, state: Value, index: usize, arguments: []const Value, self: Value) Thrown!Value {
    const entry = codes_table.entries[index];
    switch (entry.message) {
        .function => |which| {
            if (entry.function_length > arguments.len) {
                return throw_length_assertion(rt, state, entry.code, arguments.len, entry.function_length);
            }
            const context: messages.Context = .{ .self = self, .module_state = state, .fail = throw_internal_assertion };
            return messages.call(rt, context, which, arguments);
        },
        .text => |template| {
            const expected = expected_argument_length(template);
            try check_argument_length(rt, state, entry.code, arguments.len, expected);
            if (arguments.len == 0) {
                return messages.text(rt, template);
            }
            return format_message(rt, messages.text(rt, template), arguments);
        },
    }
}

//
// The index of the entry whose code is `key`, as messages.get(key) finds it, or null.
//
pub fn index_of_code(rt: *Runtime, key: Value) ?usize {
    if (!value_module.is_string(key)) {
        return null;
    }
    for (codes_table.entries, 0..) |entry, index| {
        if (string.equals_latin1(rt, key, entry.code)) {
            return index;
        }
    }
    return null;
}

//
// get ['constructor']() { return Base; } of NodeError and HideStackFramesError.
//
pub fn base_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return node_shared.state_get(rt, node_shared.state_of(call), "base");
}

//
// get [kIsNodeError]() { return true; }
//
pub fn is_node_error_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    _ = call;
    return value_module.true_value;
}

//
// toString() { return `${this.name} [${key}]: ${this.message}`; }
//
pub fn node_error_to_string(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const class_state = node_shared.state_of(call);
    const entry = codes_table.entries[try index_of_class(rt, class_state)];
    const name = try node_shared.property(rt, call.this, "name");
    const message = try node_shared.property(rt, call.this, "message");
    return messages.join(rt, &.{
        try messages.str(rt, name),
        messages.text(rt, " ["),
        messages.text(rt, entry.code),
        messages.text(rt, "]: "),
        try messages.str(rt, message),
    });
}

//
// makeNodeErrorForHideStackFrame(Base, clazz): the HideStackFramesError class extending
// `base`, whose constructor makes the error with Error.stackTraceLimit at 0 when it can set
// it, and whose `constructor` getter gives `clazz`.
//
pub fn make_node_error_for_hide_stack_frame(rt: *Runtime, state: Value, base: Value, clazz: Value) Thrown!Value {
    const class_state = node_shared.make_state(rt);
    node_shared.state_set(rt, class_state, "moduleState", state);
    node_shared.state_set(rt, class_state, "parent", base);
    node_shared.state_set(rt, class_state, "base", clazz);
    const prototype = try class_prototype(rt, base);
    const parent = try class_parent(rt, base);
    const constructor = node_shared.create_class(rt, hide_stack_frames_constructor, "HideStackFramesError", 0, prototype, parent, class_state);
    define_getter(rt, prototype, runtime_state.name_value(rt, .constructor), base_getter, class_state);
    return constructor;
}

//
// HideStackFramesError's constructor(...args): sets Error.stackTraceLimit to 0 around
// super(...args) when isErrorStackTraceLimitWritable() says it can. A super call that throws
// leaves the limit at 0, as the JavaScript does.
//
pub fn hide_stack_frames_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "HideStackFramesError");
    const class_state = node_shared.state_of(call);
    const parent = try node_shared.state_get(rt, class_state, "parent");
    if (try is_error_stack_trace_limit_writable(rt)) {
        const error_constructor = runtime_state.intrinsic(rt, .error_constructor);
        const limit = try node_shared.property(rt, error_constructor, "stackTraceLimit");
        try node_shared.set_property(rt, error_constructor, "stackTraceLimit", value_module.from_number(0));
        const made = try function.construct(rt, parent, call.arguments, call.new_target);
        try node_shared.set_property(rt, error_constructor, "stackTraceLimit", limit);
        return made;
    }
    return function.construct(rt, parent, call.arguments, call.new_target);
}

//
// makeSystemErrorWithCode(key): class NodeError extends SystemError, whose constructor(ctx)
// calls super(key, ctx).
//
pub fn make_system_error_with_code(rt: *Runtime, state: Value, index: usize) Value {
    const system_error = node_shared.state_get(rt, state, "SystemError") catch unreachable;
    const class_state = node_shared.make_state(rt);
    node_shared.state_set(rt, class_state, "moduleState", state);
    node_shared.state_set(rt, class_state, "index", value_module.from_number(@floatFromInt(index)));
    node_shared.state_set(rt, class_state, "base", system_error);
    const prototype = class_prototype(rt, system_error) catch unreachable;
    return node_shared.create_class(rt, system_error_with_code_constructor, "NodeError", 1, prototype, system_error, class_state);
}

//
// The constructor(ctx) of a SystemError code's class: super(key, ctx).
//
pub fn system_error_with_code_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "NodeError");
    const class_state = node_shared.state_of(call);
    const entry = codes_table.entries[try index_of_class(rt, class_state)];
    const system_error = try node_shared.state_get(rt, class_state, "base");
    return function.construct(rt, system_error, &.{ messages.text(rt, entry.code), argument(call, 0) }, call.new_target);
}

//
// Makes the SystemError class, extending Error, with its toString and its
// [nodejs.util.inspect.custom] method.
//
pub fn create_system_error(rt: *Runtime, state: Value) Value {
    const base = runtime_state.intrinsic(rt, .error_constructor);
    const prototype = class_prototype(rt, base) catch unreachable;
    const constructor = node_shared.create_class(rt, system_error_constructor, "SystemError", 2, prototype, base, state);
    node_shared.define_kept_method(rt, prototype, "toString", system_error_to_string, 0, state, false, @src());
    const custom = symbol_registry_for(rt, "nodejs.util.inspect.custom");
    const method = define.create_function(rt, system_error_inspect, define.accessor_name(rt, custom, ""), 2);
    define.slots_of(method)[0] = state;
    object.define_property_with_attributes(rt, prototype, custom, method, attribute.writable | attribute.configurable);
    return constructor;
}

//
// SymbolFor(key): the registry's symbol for `key`.
//
pub fn symbol_registry_for(rt: *Runtime, key: []const u8) Value {
    const symbol_builtins = @import("symbol.zig");
    return symbol_builtins.registered_symbol(rt, string.string_from_latin1(rt, key));
}

//
// SystemError's constructor(key, context).
//
pub fn system_error_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "SystemError");
    const state = node_shared.state_of(call);
    const key = argument(call, 0);
    const context = argument(call, 1);
    const made = try function.construct(rt, runtime_state.intrinsic(rt, .error_constructor), &.{}, call.new_target);
    var prefix = undefined_value;
    if (index_of_code(rt, key)) |index| {
        prefix = try get_message(rt, state, index, &.{}, made);
    }
    var message = try messages.join(rt, &.{
        try messages.str(rt, prefix),
        messages.text(rt, ": "),
        try messages.str(rt, try node_shared.property(rt, context, "syscall")),
        messages.text(rt, " returned "),
        try messages.str(rt, try node_shared.property(rt, context, "code")),
        messages.text(rt, " ("),
        try messages.str(rt, try node_shared.property(rt, context, "message")),
        messages.text(rt, ")"),
    });
    if (try node_shared.property(rt, context, "path") != undefined_value) {
        message = try messages.join(rt, &.{ message, messages.text(rt, " "), try messages.str(rt, try node_shared.property(rt, context, "path")) });
    }
    if (try node_shared.property(rt, context, "dest") != undefined_value) {
        message = try messages.join(rt, &.{ message, messages.text(rt, " => "), try messages.str(rt, try node_shared.property(rt, context, "dest")) });
    }
    try node_shared.set_property(rt, made, "code", key);
    // ObjectDefineProperties defines the string keys in order, then the symbol.
    try define_value(rt, made, runtime_state.name_value(rt, .name), messages.text(rt, "SystemError"), attribute.writable | attribute.configurable);
    try define_value(rt, made, runtime_state.name_value(rt, .message), message, attribute.writable | attribute.configurable);
    try define_value(rt, made, define.key_of(rt, "info"), context, attribute.enumerable | attribute.configurable);
    try define_context_accessor(rt, made, "errno", context, context_getter, context_setter);
    try define_context_accessor(rt, made, "syscall", context, context_getter, context_setter);
    try define_value(rt, made, rt.node_is_node_error, value_module.true_value, attribute.configurable);
    if (try node_shared.property(rt, context, "path") != undefined_value) {
        try define_context_accessor(rt, made, "path", context, context_path_getter, context_path_setter);
    }
    if (try node_shared.property(rt, context, "dest") != undefined_value) {
        try define_context_accessor(rt, made, "dest", context, context_path_getter, context_path_setter);
    }
    return made;
}

//
// ObjectDefineProperty of a data property with `attributes`.
//
pub fn define_value(rt: *Runtime, target: Value, key: Value, value: Value, attributes: u64) Thrown!void {
    var descriptor = object.data_descriptor(value, attributes);
    try object.define_property_or_throw(rt, target, key, &descriptor);
}

//
// Defines an enumerable, configurable accessor `name` on a SystemError whose getter and
// setter read and write the same property of its context. The getter is the method `get`
// and the setter the arrow function `set`, as the descriptors write them.
//
pub fn define_context_accessor(
    rt: *Runtime,
    target: Value,
    name: []const u8,
    context: Value,
    comptime getter_body: define.NativeBody,
    comptime setter_body: define.NativeBody,
) Thrown!void {
    const key = define.key_of(rt, name);
    const getter = define.create_function(rt, getter_body, define.key_of(rt, "get"), 0);
    define.slots_of(getter)[0] = context;
    define.slots_of(getter)[1] = key;
    const setter = define.create_function(rt, setter_body, define.key_of(rt, "set"), 1);
    define.slots_of(setter)[0] = context;
    define.slots_of(setter)[1] = key;
    var descriptor: object.PropertyDescriptor = .{
        .getter = getter,
        .setter = setter,
        .fields = object.descriptor_field.has_get | object.descriptor_field.has_set |
            object.descriptor_field.has_enumerable | object.descriptor_field.enumerable |
            object.descriptor_field.has_configurable | object.descriptor_field.configurable,
    };
    try object.define_property_or_throw(rt, target, key, &descriptor);
}

//
// get() { return context.errno; }, and the same for syscall.
//
pub fn context_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const slots = define.slots_of(call.callee);
    return object.get_property(rt, slots[0], slots[1]);
}

//
// set: (value) => { context.errno = value; }, and the same for syscall.
//
pub fn context_setter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const slots = define.slots_of(call.callee);
    _ = try object.set(rt, slots[0], slots[1], argument(call, 0), slots[0]);
    return undefined_value;
}

//
// get() { return context.path != null ? context.path.toString() : context.path; }, and the
// same for dest.
//
pub fn context_path_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const slots = define.slots_of(call.callee);
    const held = try object.get_property(rt, slots[0], slots[1]);
    if (held != null_value and held != undefined_value) {
        const again = try object.get_property(rt, slots[0], slots[1]);
        return node_shared.call_method(rt, again, "toString", &.{});
    }
    return object.get_property(rt, slots[0], slots[1]);
}

//
// set: (value) => { context.path = value ? lazyBuffer().from(value.toString()) : undefined; },
// and the same for dest.
//
pub fn context_path_setter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const slots = define.slots_of(call.callee);
    const value = argument(call, 0);
    var stored = undefined_value;
    if (conversions.to_boolean(value)) {
        const buffer = try lazy_require(rt, "node:buffer", "Buffer");
        const shown = try node_shared.call_method(rt, value, "toString", &.{});
        stored = try node_shared.call_method(rt, buffer, "from", &.{shown});
    }
    _ = try object.set(rt, slots[0], slots[1], stored, slots[0]);
    return undefined_value;
}

//
// toString() { return `${this.name} [${this.code}]: ${this.message}`; } of SystemError.
//
pub fn system_error_to_string(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return messages.join(rt, &.{
        try messages.str(rt, try node_shared.property(rt, call.this, "name")),
        messages.text(rt, " ["),
        try messages.str(rt, try node_shared.property(rt, call.this, "code")),
        messages.text(rt, "]: "),
        try messages.str(rt, try node_shared.property(rt, call.this, "message")),
    });
}

//
// [SymbolFor('nodejs.util.inspect.custom')](recurseTimes, ctx): inspects the error with the
// context's options, getters on and customInspect off.
//
pub fn system_error_inspect(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    // { ...ctx, getters: true, customInspect: false }: a spread, then two data properties.
    const options = object.create_plain_object(rt);
    _ = try @import("../exports.zig").__copy_data_properties(rt, options, argument(call, 1), &.{});
    try object.create_data_property_or_throw(rt, options, define.key_of(rt, "getters"), value_module.true_value);
    try object.create_data_property_or_throw(rt, options, define.key_of(rt, "customInspect"), value_module.false_value);
    const inspect = try node_shared.state_get(rt, state, "inspect");
    return function.call(rt, inspect, undefined_value, &.{ call.this, options });
}

//
// require(path)[name] for a module the module reads lazily, as lib/internal/errors.js reads
// require('buffer').Buffer when it first needs it. jsn compiles the modules a program can
// load ahead of time, so the module must be in the program and evaluated; when it is not,
// this throws the error jsn throws for a module it did not compile.
//
pub fn lazy_require(rt: *Runtime, path: []const u8, name: []const u8) Thrown!Value {
    const exports_elements = @import("../exports-elements.zig");
    const module_records = @import("../module-records.zig");
    const program_info = @import("../program-info.zig");
    const program = rt.program.?;
    var index: u64 = 0;
    while (index < program.module_count) : (index += 1) {
        if (std.mem.eql(u8, program_info.path_of(module_records.info_of(rt, index)), path)) {
            const cell = try node_modules.export_cell(rt, index, name);
            if (cell.* != value_module.empty_value) {
                return cell.*;
            }
        }
    }
    return exports_elements.throw_not_compiled(rt, .{ .path = path });
}

//
// The shared state of node:internal/errors, which must have evaluated: every module that makes
// coded errors depends on it.
//
pub fn module_state(rt: *Runtime) Value {
    const state = rt.node_errors_state;
    assert(value_module.is_object(state));
    return state;
}

//
// new codes[code](...arguments): a coded error, made as node's modules make one.
//
pub fn make_code(rt: *Runtime, code: []const u8, arguments: []const Value) Thrown!Value {
    const codes = try node_shared.state_get(rt, module_state(rt), "codes");
    const constructor = try node_shared.property(rt, codes, code);
    return function.construct(rt, constructor, arguments, constructor);
}

//
// throw new codes[code](...arguments).
//
pub fn throw_code(rt: *Runtime, code: []const u8, arguments: []const Value) Thrown {
    return runtime_state.throw_value(rt, try make_code(rt, code, arguments));
}

//
// getMessage(key, args, self) of node:internal/errors for a key given as a value, as the other
// modules call it: undefined for a key with no message, as messages.get gives it.
//
pub fn get_message_of(rt: *Runtime, key: Value, arguments: []const Value, self: Value) Thrown!Value {
    const index = index_of_code(rt, key) orelse return undefined_value;
    return get_message(rt, module_state(rt), index, arguments, self);
}

//
// isErrorStackTraceLimitWritable(): false while building a snapshot, which jsn never does;
// otherwise whether Error.stackTraceLimit is a writable data property or has a setter, or,
// when Error has no such own property, whether Error is extensible.
//
pub fn is_error_stack_trace_limit_writable(rt: *Runtime) Thrown!bool {
    const error_constructor = runtime_state.intrinsic(rt, .error_constructor);
    var descriptor: object.PropertyDescriptor = .{};
    if (!try object.get_own_property(rt, error_constructor, define.key_of(rt, "stackTraceLimit"), &descriptor)) {
        return object.is_extensible(rt, error_constructor);
    }
    if (descriptor.fields & object.descriptor_field.has_writable != 0) {
        return descriptor.fields & object.descriptor_field.writable != 0;
    }
    return descriptor.setter != undefined_value;
}

//
// Calls method `method` of the global `name`, read at call time. Nothing in this module uses
// it; node-globals-process.zig still calls it, so it stays until that module reads the
// primordial it means.
//
pub fn call_global_method(
    rt: *Runtime,
    name: []const u8,
    method: []const u8,
    arguments: []const Value,
) Thrown!Value {
    const target = try node_shared.read_global(rt, name);
    return node_shared.call_method(rt, target, method, arguments);
}

//
// Calls the export `name` of node:internal/errors with `arguments`, as a module that imports
// it calls it, for Zig code that has no import of its own.
//
pub fn call_export(rt: *Runtime, name: []const u8, arguments: []const Value) Thrown!Value {
    const callee = try node_shared.state_get(rt, module_state(rt), name);
    return function.call(rt, callee, undefined_value, arguments);
}

//
// new <name>(...arguments) for the class export `name` of node:internal/errors.
//
pub fn construct_export(rt: *Runtime, name: []const u8, arguments: []const Value) Thrown!Value {
    const constructor = try node_shared.state_get(rt, module_state(rt), name);
    return function.construct(rt, constructor, arguments, constructor);
}

//
// new AbortError(message, options).
//
pub fn make_abort_error(rt: *Runtime, message: Value, options: Value) Thrown!Value {
    return construct_export(rt, "AbortError", &.{ message, options });
}

//
// aggregateTwoErrors(innerError, outerError).
//
pub fn call_aggregate_two_errors(rt: *Runtime, inner_error: Value, outer_error: Value) Thrown!Value {
    return call_export(rt, "aggregateTwoErrors", &.{ inner_error, outer_error });
}

//
// new NodeAggregateError(errors, message).
//
pub fn make_node_aggregate_error(rt: *Runtime, errors_value: Value, message: Value) Thrown!Value {
    return construct_export(rt, "NodeAggregateError", &.{ errors_value, message });
}

//
// genericNodeError(message, errorProperties).
//
pub fn generic_node_error(rt: *Runtime, message: Value, error_properties: Value) Thrown!Value {
    return call_export(rt, "genericNodeError", &.{ message, error_properties });
}

//
// new UVException(ctx).
//
pub fn make_uv_exception(rt: *Runtime, ctx: Value) Thrown!Value {
    return construct_export(rt, "UVException", &.{ctx});
}

//
// new UVExceptionWithHostPort(err, syscall, address, port).
//
pub fn make_uv_exception_with_host_port(rt: *Runtime, err: Value, syscall: Value, address: Value, port: Value) Thrown!Value {
    return construct_export(rt, "UVExceptionWithHostPort", &.{ err, syscall, address, port });
}

//
// new ErrnoException(err, syscall, original).
//
pub fn make_errno_exception(rt: *Runtime, err: Value, syscall: Value, original: Value) Thrown!Value {
    return construct_export(rt, "ErrnoException", &.{ err, syscall, original });
}

//
// new ExceptionWithHostPort(err, syscall, address, port, additional).
//
pub fn make_exception_with_host_port(rt: *Runtime, err: Value, syscall: Value, address: Value, port: Value, additional: Value) Thrown!Value {
    return construct_export(rt, "ExceptionWithHostPort", &.{ err, syscall, address, port, additional });
}

//
// new DNSException(code, syscall, hostname).
//
pub fn make_dns_exception(rt: *Runtime, code: Value, syscall: Value, hostname: Value) Thrown!Value {
    return construct_export(rt, "DNSException", &.{ code, syscall, hostname });
}

//
// new ConnResetException(msg, options).
//
pub fn make_conn_reset_exception(rt: *Runtime, message: Value, options: Value) Thrown!Value {
    return construct_export(rt, "ConnResetException", &.{ message, options });
}

//
// determineSpecificType(value).
//
pub fn determine_specific_type(rt: *Runtime, value: Value) Thrown!Value {
    return messages.determine_specific_type(rt, value);
}

//
// formatList(array, type).
//
pub fn format_list(rt: *Runtime, list: Value, kind: Value) Thrown!Value {
    return call_export(rt, "formatList", &.{ list, kind });
}

//
// isStackOverflowError(err).
//
pub fn stack_overflow_error(rt: *Runtime, err: Value) Thrown!Value {
    return is_stack_overflow_error(rt, module_state(rt), err);
}

//
// uvErrmapGet(name).
//
pub fn uv_errmap_entry(rt: *Runtime, name: Value) Thrown!Value {
    return uv_errmap_get(rt, module_state(rt), name);
}


test {
    _ = @import("node-errors.test.zig");
}
