//
// undici's lib/core/errors.js, as node v26.15.0 bundles it (undici 8.14.1): UndiciError and
// the errors that extend it, and the three that extend Error itself. Each class's
// constructor runs its super chain as undici's does: Error with the message (and the
// options where undici passes them), then each class's own assignments from the base
// down. Each has undici's static Symbol.hasInstance, true for an object whose
// Symbol.for('undici.error.<code>') getter gives true, except Socks5ProxyError, which has
// none. docs/fetch.md explains the design.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const function = @import("../function.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const symbol_builtins = @import("symbol.zig");
const value_module = @import("../value.zig");
const u = @import("node-undici-shared.zig");

const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const attribute = @import("../property-table.zig").attribute;

//
// The shape of each class's own constructor.
//
const Shape = enum { undici, message, informational, socket, web_assembly, http_parser, retry, response, proxy, socks5 };

const Spec = struct {
    name: []const u8,
    // Index of the parent class in `specs`, or null for Error.
    parent: ?usize,
    shape: Shape,
    // The name the constructor sets, or null when it sets none.
    own_name: ?[]const u8,
    default_message: ?[]const u8,
    code: []const u8,
    // The key of Symbol.for that its getter and Symbol.hasInstance use, or null for none.
    key: ?[]const u8,
};

pub const specs = [_]Spec{
    .{ .name = "UndiciError", .parent = null, .shape = .undici, .own_name = "UndiciError", .default_message = null, .code = "UND_ERR", .key = "undici.error.UND_ERR" },
    .{ .name = "ConnectTimeoutError", .parent = 0, .shape = .message, .own_name = "ConnectTimeoutError", .default_message = "Connect Timeout Error", .code = "UND_ERR_CONNECT_TIMEOUT", .key = "undici.error.UND_ERR_CONNECT_TIMEOUT" },
    .{ .name = "HeadersTimeoutError", .parent = 0, .shape = .message, .own_name = "HeadersTimeoutError", .default_message = "Headers Timeout Error", .code = "UND_ERR_HEADERS_TIMEOUT", .key = "undici.error.UND_ERR_HEADERS_TIMEOUT" },
    .{ .name = "HeadersOverflowError", .parent = 0, .shape = .message, .own_name = "HeadersOverflowError", .default_message = "Headers Overflow Error", .code = "UND_ERR_HEADERS_OVERFLOW", .key = "undici.error.UND_ERR_HEADERS_OVERFLOW" },
    .{ .name = "BodyTimeoutError", .parent = 0, .shape = .message, .own_name = "BodyTimeoutError", .default_message = "Body Timeout Error", .code = "UND_ERR_BODY_TIMEOUT", .key = "undici.error.UND_ERR_BODY_TIMEOUT" },
    .{ .name = "InvalidArgumentError", .parent = 0, .shape = .message, .own_name = "InvalidArgumentError", .default_message = "Invalid Argument Error", .code = "UND_ERR_INVALID_ARG", .key = "undici.error.UND_ERR_INVALID_ARG" },
    .{ .name = "InvalidReturnValueError", .parent = 0, .shape = .message, .own_name = "InvalidReturnValueError", .default_message = "Invalid Return Value Error", .code = "UND_ERR_INVALID_RETURN_VALUE", .key = "undici.error.UND_ERR_INVALID_RETURN_VALUE" },
    .{ .name = "AbortError", .parent = 0, .shape = .message, .own_name = "AbortError", .default_message = "The operation was aborted", .code = "UND_ERR_ABORT", .key = "undici.error.UND_ERR_ABORT" },
    .{ .name = "RequestAbortedError", .parent = 7, .shape = .message, .own_name = "AbortError", .default_message = "Request aborted", .code = "UND_ERR_ABORTED", .key = "undici.error.UND_ERR_ABORTED" },
    .{ .name = "InformationalError", .parent = 0, .shape = .informational, .own_name = "InformationalError", .default_message = "Request information", .code = "UND_ERR_INFO", .key = "undici.error.UND_ERR_INFO" },
    .{ .name = "RequestContentLengthMismatchError", .parent = 0, .shape = .message, .own_name = "RequestContentLengthMismatchError", .default_message = "Request body length does not match content-length header", .code = "UND_ERR_REQ_CONTENT_LENGTH_MISMATCH", .key = "undici.error.UND_ERR_REQ_CONTENT_LENGTH_MISMATCH" },
    .{ .name = "ResponseContentLengthMismatchError", .parent = 0, .shape = .message, .own_name = "ResponseContentLengthMismatchError", .default_message = "Response body length does not match content-length header", .code = "UND_ERR_RES_CONTENT_LENGTH_MISMATCH", .key = "undici.error.UND_ERR_RES_CONTENT_LENGTH_MISMATCH" },
    .{ .name = "ClientDestroyedError", .parent = 0, .shape = .message, .own_name = "ClientDestroyedError", .default_message = "The client is destroyed", .code = "UND_ERR_DESTROYED", .key = "undici.error.UND_ERR_DESTROYED" },
    .{ .name = "ClientClosedError", .parent = 0, .shape = .message, .own_name = "ClientClosedError", .default_message = "The client is closed", .code = "UND_ERR_CLOSED", .key = "undici.error.UND_ERR_CLOSED" },
    .{ .name = "SocketError", .parent = 0, .shape = .socket, .own_name = "SocketError", .default_message = "Socket error", .code = "UND_ERR_SOCKET", .key = "undici.error.UND_ERR_SOCKET" },
    .{ .name = "NotSupportedError", .parent = 0, .shape = .message, .own_name = "NotSupportedError", .default_message = "Not supported error", .code = "UND_ERR_NOT_SUPPORTED", .key = "undici.error.UND_ERR_NOT_SUPPORTED" },
    .{ .name = "BalancedPoolMissingUpstreamError", .parent = 0, .shape = .message, .own_name = "MissingUpstreamError", .default_message = "No upstream has been added to the BalancedPool", .code = "UND_ERR_BPL_MISSING_UPSTREAM", .key = "undici.error.UND_ERR_BPL_MISSING_UPSTREAM" },
    .{ .name = "WebAssemblyNotSupportedError", .parent = null, .shape = .web_assembly, .own_name = null, .default_message = "WebAssembly is not supported in this environment, but is required for HTTP/1 parsing", .code = "ERR_WEBASSEMBLY_NOT_SUPPORTED", .key = "undici.error.ERR_WEBASSEMBLY_NOT_SUPPORTED" },
    .{ .name = "HTTPParserError", .parent = null, .shape = .http_parser, .own_name = "HTTPParserError", .default_message = null, .code = "", .key = "undici.error.UND_ERR_HTTP_PARSER" },
    .{ .name = "ResponseExceededMaxSizeError", .parent = 0, .shape = .message, .own_name = "ResponseExceededMaxSizeError", .default_message = "Response content exceeded max size", .code = "UND_ERR_RES_EXCEEDED_MAX_SIZE", .key = "undici.error.UND_ERR_RES_EXCEEDED_MAX_SIZE" },
    .{ .name = "RequestRetryError", .parent = 0, .shape = .retry, .own_name = "RequestRetryError", .default_message = "Request retry error", .code = "UND_ERR_REQ_RETRY", .key = "undici.error.UND_ERR_REQ_RETRY" },
    .{ .name = "ResponseError", .parent = 0, .shape = .response, .own_name = "ResponseError", .default_message = "Response error", .code = "UND_ERR_RESPONSE", .key = "undici.error.UND_ERR_RESPONSE" },
    .{ .name = "SecureProxyConnectionError", .parent = 0, .shape = .proxy, .own_name = "SecureProxyConnectionError", .default_message = "Secure Proxy Connection failed", .code = "UND_ERR_PRX_TLS", .key = "undici.error.UND_ERR_PRX_TLS" },
    .{ .name = "ProxyConnectionError", .parent = 0, .shape = .proxy, .own_name = "ProxyConnectionError", .default_message = "Proxy Connection failed", .code = "UND_ERR_PRX_CONN", .key = "undici.error.UND_ERR_PRX_CONN" },
    .{ .name = "MaxRedirectsError", .parent = 0, .shape = .message, .own_name = "MaxRedirectsError", .default_message = "max redirects", .code = "UND_ERR_REDIRECT_MAX", .key = "undici.error.UND_ERR_REDIRECT_MAX" },
    .{ .name = "MaxOriginsReachedError", .parent = 0, .shape = .message, .own_name = "MaxOriginsReachedError", .default_message = "Maximum allowed origins reached", .code = "UND_ERR_MAX_ORIGINS_REACHED", .key = "undici.error.UND_ERR_MAX_ORIGINS_REACHED" },
    .{ .name = "Socks5ProxyError", .parent = 0, .shape = .socks5, .own_name = "Socks5ProxyError", .default_message = "SOCKS5 proxy error", .code = "UND_ERR_SOCKS5", .key = null },
    .{ .name = "MessageSizeExceededError", .parent = 0, .shape = .message, .own_name = "MessageSizeExceededError", .default_message = "Max decompressed message size exceeded", .code = "UND_ERR_WS_MESSAGE_SIZE_EXCEEDED", .key = "undici.error.UND_ERR_WS_MESSAGE_SIZE_EXCEEDED" },
};

fn index_of(comptime name: []const u8) usize {
    for (specs, 0..) |spec, index| {
        if (std.mem.eql(u8, spec.name, name)) return index;
    }
    @compileError("no such undici error");
}

//
// Defines the classes and keeps each in the state by its name.
//
pub fn create_error_classes(rt: *Runtime, state: Value) Thrown!void {
    for (specs, 0..) |spec, index| {
        const parent = if (spec.parent) |parent_index| try node_shared.state_get(rt, state, specs[parent_index].name) else try u.global(rt, "Error");
        const class = try u.make_class(rt, state, construct_error, spec.name, 0, parent);
        define.slots_of(class)[1] = value_module.from_number(@floatFromInt(index));
        if (spec.key) |key| {
            const symbol = symbol_builtins.registered_symbol(rt, string.string_from_latin1(rt, key));
            const getter = define.create_function(rt, is_marked, define.symbol_function_name(rt, symbol, "get "), 0);
            object.define_accessor_with_attributes(rt, try u.get(rt, class, "prototype"), symbol, getter, u.undefined_value, attribute.configurable);
            const has_instance_key = runtime_state.well_known_symbol(rt, .has_instance);
            const has_instance = define.create_function(rt, has_instance_body, define.symbol_function_name(rt, has_instance_key, ""), 1);
            define.slots_of(has_instance)[1] = symbol;
            object.define_property_with_attributes(rt, class, has_instance_key, has_instance, attribute.writable | attribute.configurable);
        }
        node_shared.state_set(rt, state, spec.name, class);
    }
}

pub fn is_marked(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    _ = rt;
    _ = call_info;
    return u.true_value;
}

//
// static [Symbol.hasInstance](instance): instance && instance[key] === true.
//
pub fn has_instance_body(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const instance = u.argument(call_info, 0);
    if (!u.truthy(instance)) return instance;
    const key = define.slots_of(call_info.callee)[1];
    const found = try object.get_property(rt, try conversions.to_object(rt, instance), key);
    return u.boolean(found == u.true_value);
}

//
// The constructor of every class: Error, then each class's assignments from the base
// down to new.target's class.
//
pub fn construct_error(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const index: usize = @intFromFloat(value_module.to_number_unchecked(define.slots_of(call_info.callee)[1]));
    const spec = specs[index];
    if (call_info.new_target == u.undefined_value) {
        try node_shared.require_new(rt, call_info, spec.name);
    }
    // The chain of classes, the base first.
    var chain: [4]usize = undefined;
    var depth: usize = 0;
    var current: ?usize = index;
    while (current) |at| : (current = specs[at].parent) {
        chain[depth] = at;
        depth += 1;
    }
    const root = specs[chain[depth - 1]];
    const message = u.argument(call_info, 0);
    const error_constructor = runtime_state.intrinsic(rt, .error_constructor);
    // The arguments Error gets: the message as the root passes it, with the options of
    // UndiciError and InformationalError, as their super(message, options) passes them.
    var error_arguments: [2]Value = .{ message, u.undefined_value };
    var count: usize = 1;
    switch (spec.shape) {
        .web_assembly => {
            error_arguments[0] = if (u.truthy(message)) message else u.text(rt, spec.default_message.?);
        },
        .undici, .informational => {
            error_arguments[1] = u.argument(call_info, 1);
            count = 2;
        },
        .proxy => {
            // super(message, { cause, ...options })
            const cause = u.argument(call_info, 0);
            error_arguments[0] = u.argument(call_info, 1);
            var options = u.argument(call_info, 2);
            if (options == u.undefined_value) options = u.plain(rt);
            const cause_object = u.plain(rt);
            try u.put(rt, cause_object, "cause", cause);
            error_arguments[1] = try u.spread(rt, &.{ cause_object, options });
            count = 2;
        },
        else => {
            // The message reaches Error through UndiciError's super(message, options), whose
            // options are undefined.
            if (root.shape == .undici) count = 2;
        },
    }
    _ = &count;
    const made = try function.construct(rt, error_constructor, error_arguments[0..count], call_info.new_target);
    var level = depth;
    while (level > 0) {
        level -= 1;
        try assign_own(rt, made, specs[chain[level]], call_info, level == 0);
    }
    return made;
}

//
// One class's own assignments after its super call.
//
fn assign_own(rt: *Runtime, made: Value, spec: Spec, call_info: *const NativeCall, is_leaf: bool) Thrown!void {
    // A class above the leaf ran with the message the leaf passed it.
    var message = u.argument(call_info, 0);
    if (spec.shape == .proxy) message = u.argument(call_info, 1);
    if (!is_leaf) {
        // UndiciError, or AbortError under RequestAbortedError, gets super(message).
        if (spec.shape == .undici) {
            try u.put(rt, made, "name", u.text(rt, spec.own_name.?));
            try u.put(rt, made, "code", u.text(rt, spec.code));
            return;
        }
    }
    switch (spec.shape) {
        .undici => {
            try u.put(rt, made, "name", u.text(rt, spec.own_name.?));
            try u.put(rt, made, "code", u.text(rt, spec.code));
        },
        .message, .informational, .retry, .response, .proxy => {
            try u.put(rt, made, "name", u.text(rt, spec.own_name.?));
            try u.put(rt, made, "message", if (u.truthy(message)) message else u.text(rt, spec.default_message.?));
            try u.put(rt, made, "code", u.text(rt, spec.code));
            switch (spec.shape) {
                .retry => {
                    const details = u.argument(call_info, 2);
                    try u.put(rt, made, "statusCode", u.argument(call_info, 1));
                    try u.put(rt, made, "data", try u.get(rt, details, "data"));
                    try u.put(rt, made, "headers", try u.get(rt, details, "headers"));
                },
                .response => {
                    const details = u.argument(call_info, 2);
                    try u.put(rt, made, "statusCode", u.argument(call_info, 1));
                    try u.put(rt, made, "body", try u.get(rt, details, "body"));
                    var truncated = try u.get(rt, details, "bodyTruncated");
                    if (truncated == u.undefined_value) truncated = u.false_value;
                    try u.put(rt, made, "bodyTruncated", truncated);
                    try u.put(rt, made, "headers", try u.get(rt, details, "headers"));
                },
                .proxy => try u.put(rt, made, "cause", u.argument(call_info, 0)),
                else => {},
            }
        },
        .socket => {
            try u.put(rt, made, "name", u.text(rt, spec.own_name.?));
            try u.put(rt, made, "message", if (u.truthy(message)) message else u.text(rt, spec.default_message.?));
            try u.put(rt, made, "code", u.text(rt, spec.code));
            try u.put(rt, made, "socket", u.argument(call_info, 1));
        },
        .socks5 => {
            try u.put(rt, made, "name", u.text(rt, spec.own_name.?));
            try u.put(rt, made, "message", if (u.truthy(message)) message else u.text(rt, spec.default_message.?));
            const code = u.argument(call_info, 1);
            try u.put(rt, made, "code", if (u.truthy(code)) code else u.text(rt, spec.code));
        },
        .web_assembly => try u.put(rt, made, "code", u.text(rt, spec.code)),
        .http_parser => {
            try u.put(rt, made, "name", u.text(rt, spec.own_name.?));
            const code = u.argument(call_info, 1);
            try u.put(rt, made, "code", if (u.truthy(code)) try u.concat(rt, &.{ u.text(rt, "HPE_"), code }) else u.undefined_value);
            const data = u.argument(call_info, 2);
            try u.put(rt, made, "data", if (u.truthy(data)) try u.call(rt, data, "toString", &.{}) else u.undefined_value);
        },
    }
}

//
// new <name>(arguments) for the class the state keeps.
//
pub fn make(rt: *Runtime, state: Value, comptime name: []const u8, arguments: []const Value) Thrown!Value {
    comptime _ = index_of(name);
    const class = try node_shared.state_get(rt, state, name);
    return function.construct(rt, class, arguments, class);
}

pub fn throw(rt: *Runtime, state: Value, comptime name: []const u8, message: []const u8) Thrown {
    return u.throw_value(rt, try make(rt, state, name, &.{u.text(rt, message)}));
}
