//
// undici's lib/dispatcher/client-h1.js, as node v26.15.0 bundles it (undici 8.14.1): the
// HTTP/1.1 connection a Client keeps on a socket. connectH1 attaches the Parser to the
// socket and returns the context the Client writes requests through; writeH1 sends a
// request's head and body; the Parser reads responses and hands them to the request.
//
// Where undici runs llhttp compiled to WebAssembly and llhttp calls back into the Parser
// (on_message_begin, on_status, on_header_field, on_header_value, on_headers_complete,
// on_body and on_message_complete), jsn runs its native HTTP/1.1 parser from
// node-http-core.zig and calls the same Parser methods, with the same return codes, for
// each event it reads: a head calls onMessageBegin, onStatus, onHeaderField and
// onHeaderValue for each pair and onHeadersComplete; a body piece calls onBody; trailers
// call onHeaderField and onHeaderValue; the end calls onMessageComplete. A method that
// returns llhttp's PAUSED stops the reading, and the bytes not yet read go back on the
// socket with unshift, as undici puts them back from llhttp's error position. Because the
// native parser reads a whole head before it reports it, onMessageBegin runs when the
// head is complete rather than at its first byte. undici's optional Milo parser
// (useMilo) is npm-only and not in node's bundle, so it is left out as node leaves it.
// docs/fetch.md explains the design.
//

const std = @import("std");
const define = @import("define.zig");
const node_http = @import("node-http.zig");
const core = @import("node-http-core.zig");
const node_net = @import("node-net.zig");
const node_shared = @import("node-shared.zig");
const native_resource = @import("../native-resource.zig");
const object = @import("../object.zig");
const operators = @import("../operators.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");
const errors = @import("node-undici-errors.zig");
const request_module = @import("node-undici-request.zig");
const timers = @import("node-undici-timers.zig");
const util = @import("node-undici-util.zig");
const u = @import("node-undici-shared.zig");

const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = u.argument;
const undefined_value = u.undefined_value;
const null_value = u.null_value;
const true_value = u.true_value;
const false_value = u.false_value;

const h1_symbols = [_][2][]const u8{
    .{ "h1.kIdleSocketValidation", "kIdleSocketValidation" },
    .{ "h1.kIdleSocketValidationTimeout", "kIdleSocketValidationTimeout" },
    .{ "h1.kSocketUsed", "kSocketUsed" },
    .{ "h1.kIdleSince", "kIdleSince" },
    .{ "h1.kTypeOfService", "kTypeOfService" },
};

// llhttp's constants.ERROR codes the Parser uses.
const error_ok: f64 = 0;
const error_cb_message_begin: f64 = 16;
const error_cb_headers_complete: f64 = 17;
const error_cb_message_complete: f64 = 18;
const error_paused: f64 = 21;
const error_paused_upgrade: f64 = 22;
const error_user: f64 = 24;

const use_fast_timer: u32 = 1;
const timeout_headers: u32 = 2 | use_fast_timer;
const timeout_body: u32 = 4 | use_fast_timer;
const timeout_keep_alive: u32 = 8;

pub fn setup(rt: *Runtime, state: Value) Thrown!void {
    try u.make_symbols(rt, state, &h1_symbols);
    node_shared.state_set(rt, state, "h1.currentParser", null_value);
    const parser = try u.make_class(rt, state, construct_parser, "Parser", 3, try u.global(rt, "Object"));
    try u.method(rt, state, parser, "setTimeout", parser_set_timeout_method, 2);
    try u.method(rt, state, parser, "resume", parser_resume_method, 0);
    try u.method(rt, state, parser, "readMore", parser_read_more_method, 0);
    try u.method(rt, state, parser, "execute", parser_execute_method, 1);
    try u.method(rt, state, parser, "finish", parser_finish_method, 0);
    try u.method(rt, state, parser, "destroy", parser_destroy_method, 0);
    node_shared.state_set(rt, state, "H1Parser", parser);
    const writer = try u.make_class(rt, state, construct_async_writer, "AsyncWriter", 1, try u.global(rt, "Object"));
    try u.method(rt, state, writer, "onLengthMismatch", writer_on_length_mismatch, 0);
    try u.method(rt, state, writer, "write", writer_write_method, 1);
    try u.method(rt, state, writer, "end", writer_end_method, 0);
    try u.method(rt, state, writer, "destroy", writer_destroy_method, 1);
    node_shared.state_set(rt, state, "AsyncWriter", writer);
}

fn noop(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    _ = rt;
    _ = call_info;
    return undefined_value;
}

fn noop_function(rt: *Runtime, state: Value) Value {
    return node_shared.make_plain_function(rt, noop, "noop", 0, state);
}

fn assert_true(rt: *Runtime, state: Value, value: bool) Thrown!void {
    _ = try u.invoke(rt, try u.held(rt, state, "assert"), undefined_value, &.{u.boolean(value)});
}

fn assert_message(rt: *Runtime, state: Value, value: bool, message: []const u8) Thrown!void {
    _ = try u.invoke(rt, try u.held(rt, state, "assert"), undefined_value, &.{ u.boolean(value), u.text(rt, message) });
}

fn num_of(rt: *Runtime, state: Value, target: Value, name: []const u8) Thrown!f64 {
    return u.num(try u.sget(rt, state, target, name));
}

fn running_of(rt: *Runtime, state: Value, client: Value) Thrown!f64 {
    return u.num(try u.sget(rt, state, client, "kRunning"));
}

fn current_request(rt: *Runtime, state: Value, client: Value) Thrown!Value {
    const queue = try u.sget(rt, state, client, "kQueue");
    const index: u64 = @intFromFloat(try num_of(rt, state, client, "kRunningIdx"));
    if (index >= try u.length_of(rt, queue)) return undefined_value;
    return u.at(rt, queue, index);
}

//
// client[kQueue][client[kRunningIdx]++] = null
//
fn clear_running_request(rt: *Runtime, state: Value, client: Value) Thrown!void {
    const queue = try u.sget(rt, state, client, "kQueue");
    const index = try num_of(rt, state, client, "kRunningIdx");
    try u.sput(rt, state, client, "kRunningIdx", u.number(index + 1));
    try object.set_property(rt, queue, u.number(index), null_value);
}

fn call_resume(rt: *Runtime, state: Value, client: Value) Thrown!void {
    _ = try u.invoke(rt, try u.sget(rt, state, client, "kResume"), undefined_value, &.{});
}

fn socket_error(rt: *Runtime, state: Value, message: []const u8, socket: Value) Thrown!Value {
    return errors.make(rt, state, "SocketError", &.{ u.text(rt, message), try util.get_socket_info(rt, socket) });
}

fn informational(rt: *Runtime, state: Value, message: []const u8) Thrown!Value {
    return errors.make(rt, state, "InformationalError", &.{u.text(rt, message)});
}

fn refresh_timeout(rt: *Runtime, timeout: Value) Thrown!void {
    if (u.truthy(timeout) and u.truthy(try u.get(rt, timeout, "refresh"))) _ = try u.call(rt, timeout, "refresh", &.{});
}

fn concat_buffers(rt: *Runtime, state: Value, first: Value, second: Value) Thrown!Value {
    const list = u.array(rt);
    try u.push(rt, list, first);
    try u.push(rt, list, second);
    return u.call(rt, try u.held(rt, state, "Buffer"), "concat", &.{list});
}

fn empty_buffer(rt: *Runtime, state: Value) Thrown!Value {
    return u.call(rt, try u.held(rt, state, "Buffer"), "alloc", &.{u.number(0)});
}

// ---------------------------------------------------------------------------------------
// Parser

// The native parser `ptr` holds, in a native resource, which gives its buffers back when
// destroy releases it or the collector does once a program drops the parser first.
fn native_parser(rt: *Runtime, self: Value) Thrown!?*core.Parser {
    const ptr = try u.get(rt, self, "ptr");
    if (u.nullish(ptr)) return null;
    const native = native_resource.get(node_http.NativeParser, ptr) orelse return null;
    return &native.parser;
}

pub fn construct_parser(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    try node_shared.require_new(rt, call_info, "Parser");
    const prototype = try node_shared.prototype_from_new_target(rt, call_info, try u.get(rt, try u.held(rt, state, "H1Parser"), "prototype"));
    const self = object.create_object(rt, prototype);
    const client = argument(call_info, 0);
    const socket = argument(call_info, 1);
    const resource = native_resource.create(rt, node_http.NativeParser, .{ .parser = core.Parser.init(.{
        .kind = .response,
        .max_header_size = std.math.maxInt(u32),
        .max_header_pairs = 0,
        .lenient = false,
    }) });
    try u.put(rt, self, "ptr", resource);
    try u.put(rt, self, "client", client);
    try u.put(rt, self, "socket", socket);
    try u.put(rt, self, "timeout", null_value);
    try u.put(rt, self, "timeoutWeakRef", try u.construct_global(rt, "WeakRef", &.{self}));
    try u.put(rt, self, "timeoutValue", null_value);
    try u.put(rt, self, "timeoutType", null_value);
    try u.put(rt, self, "statusCode", u.number(0));
    try u.put(rt, self, "statusText", u.text(rt, ""));
    try u.put(rt, self, "upgrade", false_value);
    try u.put(rt, self, "headers", u.array(rt));
    try u.put(rt, self, "headersSize", u.number(0));
    try u.put(rt, self, "headersMaxSize", try u.sget(rt, state, client, "kMaxHeadersSize"));
    try u.put(rt, self, "shouldKeepAlive", false_value);
    try u.put(rt, self, "paused", false_value);
    try u.put(rt, self, "resume", u.closure(rt, bound_resume, "bound resume", 0, state, self));
    try u.put(rt, self, "bytesRead", u.number(0));
    try u.put(rt, self, "keepAlive", u.text(rt, ""));
    try u.put(rt, self, "contentLength", u.number(-1));
    try u.put(rt, self, "hasTransferEncoding", false_value);
    try u.put(rt, self, "connection", u.text(rt, ""));
    try u.put(rt, self, "maxResponseSize", try u.sget(rt, state, client, "kMaxResponseSize"));
    try u.put(rt, self, "inMessage", false_value);
    return self;
}

fn parser_set_timeout_method(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    try parser_set_timeout(rt, node_shared.state_of(call_info), call_info.this, argument(call_info, 0), @intFromFloat(u.num(argument(call_info, 1))));
    return undefined_value;
}

fn timeout_type_of(rt: *Runtime, self: Value) Thrown!u32 {
    const value = try u.get(rt, self, "timeoutType");
    if (!value_module.is_number(value)) return 0;
    return @intFromFloat(u.num(value));
}

fn parser_set_timeout(rt: *Runtime, state: Value, self: Value, delay: Value, kind: u32) Thrown!void {
    const current_value = try u.get(rt, self, "timeoutValue");
    if (!operators.strictly_equal(rt, delay, current_value) or ((kind & use_fast_timer) ^ (try timeout_type_of(rt, self) & use_fast_timer)) != 0) {
        const timeout = try u.get(rt, self, "timeout");
        if (u.truthy(timeout)) {
            try timers.clear_timeout(rt, state, timeout);
            try u.put(rt, self, "timeout", null_value);
        }
        if (u.truthy(delay)) {
            const callback = node_shared.make_plain_function(rt, on_parser_timeout, "onParserTimeout", 1, state);
            if ((kind & use_fast_timer) != 0) {
                try u.put(rt, self, "timeout", try timers.set_fast_timeout(rt, state, callback, u.num(delay), try u.get(rt, self, "timeoutWeakRef")));
            } else {
                const made = try u.invoke(rt, try u.global(rt, "setTimeout"), undefined_value, &.{ callback, delay, try u.get(rt, self, "timeoutWeakRef") });
                try u.put(rt, self, "timeout", made);
                if (!u.nullish(made)) _ = try u.call(rt, made, "unref", &.{});
            }
        }
        try u.put(rt, self, "timeoutValue", delay);
    } else {
        try refresh_timeout(rt, try u.get(rt, self, "timeout"));
    }
    try u.put(rt, self, "timeoutType", u.number(@floatFromInt(kind)));
}

fn bound_resume(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    try parser_resume(rt, node_shared.state_of(call_info), u.context_of(call_info));
    return undefined_value;
}

fn parser_resume_method(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    try parser_resume(rt, node_shared.state_of(call_info), call_info.this);
    return undefined_value;
}

fn parser_resume(rt: *Runtime, state: Value, self: Value) Thrown!void {
    const socket = try u.get(rt, self, "socket");
    if (u.truthy(try u.get(rt, socket, "destroyed")) or !u.truthy(try u.get(rt, self, "paused"))) return;
    try assert_true(rt, state, !u.nullish(try u.get(rt, self, "ptr")));
    try assert_true(rt, state, try u.held(rt, state, "h1.currentParser") == null_value);
    try assert_true(rt, state, try timeout_type_of(rt, self) == timeout_body);
    try refresh_timeout(rt, try u.get(rt, self, "timeout"));
    try u.put(rt, self, "paused", false_value);
    var chunk = try u.call(rt, socket, "read", &.{});
    if (!u.truthy(chunk)) chunk = try empty_buffer(rt, state);
    try parser_execute(rt, state, self, chunk);
    try parser_read_more(rt, state, self);
}

fn parser_read_more_method(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    try parser_read_more(rt, node_shared.state_of(call_info), call_info.this);
    return undefined_value;
}

fn parser_read_more(rt: *Runtime, state: Value, self: Value) Thrown!void {
    while (!u.truthy(try u.get(rt, self, "paused")) and u.truthy(try u.get(rt, self, "ptr"))) {
        const chunk = try u.call(rt, try u.get(rt, self, "socket"), "read", &.{});
        if (chunk == null_value) break;
        try parser_execute(rt, state, self, chunk);
    }
}

fn parser_execute_method(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    try parser_execute(rt, node_shared.state_of(call_info), call_info.this, argument(call_info, 0));
    return undefined_value;
}

//
// The outcome of reading events: llhttp's return code and the bytes from where reading
// stopped, which llhttp_get_error_pos points at.
//
const Outcome = struct {
    code: f64,
    reason: []const u8 = "",
    code_name: ?[]const u8 = null,
    data: Value = undefined_value,
};

fn parser_execute(rt: *Runtime, state: Value, self: Value, chunk: Value) Thrown!void {
    try assert_true(rt, state, try u.held(rt, state, "h1.currentParser") == null_value);
    try assert_true(rt, state, !u.nullish(try u.get(rt, self, "ptr")));
    try assert_true(rt, state, !u.truthy(try u.get(rt, self, "paused")));
    const socket = try u.get(rt, self, "socket");
    execute_try(rt, state, self, chunk) catch {
        const failure = u.take_exception(rt);
        try util.destroy(rt, state, socket, failure);
    };
}

fn execute_try(rt: *Runtime, state: Value, self: Value, chunk: Value) Thrown!void {
    const parser = (try native_parser(rt, self)).?;
    const gpa = runtime_state.system_allocator(rt);
    if (!parser.finished) {
        var bytes = node_http.view_bytes(rt, chunk);
        defer bytes.deinit(gpa);
        parser.feed(gpa, bytes.items) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    }
    node_shared.state_set(rt, state, "h1.currentParser", self);
    const outcome = read_events(rt, state, self) catch |failure| {
        node_shared.state_set(rt, state, "h1.currentParser", null_value);
        return failure;
    };
    node_shared.state_set(rt, state, "h1.currentParser", null_value);
    if (outcome.code != error_ok) {
        if (outcome.code == error_paused_upgrade) {
            try on_upgrade(rt, state, self, outcome.data);
        } else if (outcome.code == error_paused) {
            // llhttp stops at the pause and undici puts the bytes it did not read back on
            // the socket, so the socket's 'end' waits for them: take them out of the native
            // parser the same way.
            try u.put(rt, self, "paused", true_value);
            const unread = try take_leftover_buffer(rt, state, parser);
            _ = try u.call(rt, try u.get(rt, self, "socket"), "unshift", &.{unread});
        } else {
            return u.throw_value(rt, try create_error(rt, state, self, outcome));
        }
    }
}

fn leftover_buffer(rt: *Runtime, state: Value, parser: *core.Parser) Thrown!Value {
    return node_net.buffer_from_bytes(rt, state, parser.leftover());
}

fn take_leftover_buffer(rt: *Runtime, state: Value, parser: *core.Parser) Thrown!Value {
    const gpa = runtime_state.system_allocator(rt);
    const bytes = parser.take_leftover(gpa) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    defer gpa.free(bytes);
    return node_net.buffer_from_bytes(rt, state, bytes);
}

fn callback_code(value: Value) f64 {
    if (!value_module.is_number(value)) return 0;
    return u.num(value);
}

//
// llhttp_execute: reads events from the native parser and calls the Parser's callbacks,
// stopping at a pause, an upgrade or an error.
//
fn read_events(rt: *Runtime, state: Value, self: Value) Thrown!Outcome {
    const gpa = runtime_state.system_allocator(rt);
    while (true) {
        const parser = (try native_parser(rt, self)) orelse return .{ .code = error_ok };
        if (!u.truthy(try u.get(rt, self, "inMessage"))) {
            const client = try u.get(rt, self, "client");
            const request = try current_request(rt, state, client);
            if (!u.nullish(request)) {
                var method = try node_http.string_bytes(rt, try u.get(rt, request, "method"));
                defer method.deinit(gpa);
                if (method.items.len > 0) parser.expect_response(method.items);
            }
        }
        var event = parser.next_event(gpa) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
        defer core.event_deinit(gpa, &event);
        switch (event) {
            .none => return .{ .code = error_ok },
            .head => |head| {
                try u.put(rt, self, "inMessage", true_value);
                if (callback_code(try on_message_begin(rt, state, self)) == -1) {
                    return .{ .code = error_cb_message_begin, .reason = "`on_message_begin` callback error", .data = try leftover_buffer(rt, state, parser) };
                }
                try on_status(rt, self, try node_net.buffer_from_bytes(rt, state, head.status_message orelse ""));
                for (head.headers) |pair| {
                    try on_header_field(rt, state, self, try node_net.buffer_from_bytes(rt, state, pair.name));
                    try on_header_value(rt, state, self, try node_net.buffer_from_bytes(rt, state, pair.value));
                }
                const code = callback_code(try on_headers_complete(rt, state, self, head.status_code, head.upgrade, head.keep_alive));
                if (code == -1) return .{ .code = error_cb_headers_complete, .reason = "User callback error", .data = try leftover_buffer(rt, state, parser) };
                if (code == 2) return .{ .code = error_paused_upgrade, .data = try take_leftover_buffer(rt, state, parser) };
                if (code == error_paused) return .{ .code = error_paused };
            },
            .body => |bytes| {
                const code = callback_code(try on_body(rt, state, self, try node_net.buffer_from_bytes(rt, state, bytes)));
                if (code == -1) return .{ .code = error_user, .reason = "Span callback error in on_body", .data = try leftover_buffer(rt, state, parser) };
                if (code == error_paused) return .{ .code = error_paused };
            },
            .trailers => |pairs| {
                for (pairs) |pair| {
                    try on_header_field(rt, state, self, try node_net.buffer_from_bytes(rt, state, pair.name));
                    try on_header_value(rt, state, self, try node_net.buffer_from_bytes(rt, state, pair.value));
                }
            },
            .message_complete => {
                try u.put(rt, self, "inMessage", false_value);
                const code = callback_code(try on_message_complete(rt, state, self));
                if (code == -1) return .{ .code = error_cb_message_complete, .reason = "`on_message_complete` callback error", .data = try leftover_buffer(rt, state, (try native_parser(rt, self)) orelse parser) };
                if (code == error_paused) return .{ .code = error_paused };
            },
            .parse_error => |failure| {
                var reason = failure.reason;
                if (reason.len == 0 and std.mem.eql(u8, failure.code, "HPE_INVALID_EOF_STATE")) reason = "Invalid EOF state";
                return .{ .code = 1, .reason = reason, .code_name = failure.code, .data = try leftover_buffer(rt, state, parser) };
            },
        }
    }
}

fn parser_finish_method(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    return parser_finish(rt, node_shared.state_of(call_info), call_info.this);
}

//
// finish(): the peer closed the connection. Reads what is still buffered, then tells the
// native parser that no more bytes come, as llhttp_finish does.
//
fn parser_finish(rt: *Runtime, state: Value, self: Value) Thrown!Value {
    try assert_true(rt, state, try u.held(rt, state, "h1.currentParser") == null_value);
    try assert_true(rt, state, !u.nullish(try u.get(rt, self, "ptr")));
    if (u.truthy(try u.get(rt, self, "paused"))) {
        while (true) {
            try u.put(rt, self, "paused", false_value);
            var data = try u.call(rt, try u.get(rt, self, "socket"), "read", &.{});
            if (!u.truthy(data)) data = try empty_buffer(rt, state);
            try parser_execute(rt, state, self, data);
            if (!(u.truthy(try u.get(rt, self, "paused")) and u.num(try u.get(rt, data, "length")) > 0)) break;
        }
        if (u.truthy(try u.get(rt, self, "paused"))) try u.put(rt, self, "paused", false_value);
    }
    const parser = (try native_parser(rt, self)) orelse return null_value;
    parser.finish();
    node_shared.state_set(rt, state, "h1.currentParser", self);
    const outcome = read_events(rt, state, self) catch |failure| {
        node_shared.state_set(rt, state, "h1.currentParser", null_value);
        return failure;
    };
    node_shared.state_set(rt, state, "h1.currentParser", null_value);
    if (outcome.code == error_ok) return null_value;
    if (outcome.code == error_paused or outcome.code == error_paused_upgrade) {
        try u.put(rt, self, "paused", true_value);
        return null_value;
    }
    var empty = outcome;
    empty.data = try empty_buffer(rt, state);
    return create_error(rt, state, self, empty);
}

//
// createError(ret, data). undici's constants.ERROR maps names to codes, so
// constants.ERROR[ret] is undefined and the error's code stays undefined, as in node.
//
fn create_error(rt: *Runtime, state: Value, self: Value, outcome: Outcome) Thrown!Value {
    const content_length = u.num(try u.get(rt, self, "contentLength"));
    const bytes_read = u.num(try u.get(rt, self, "bytesRead"));
    if (content_length != -1 and bytes_read != content_length) {
        return errors.make(rt, state, "ResponseContentLengthMismatchError", &.{});
    }
    var message = u.text(rt, "");
    if (outcome.reason.len > 0) {
        message = try u.concat(rt, &.{ u.text(rt, "Response does not match the HTTP/1.1 protocol ("), u.text(rt, outcome.reason), u.text(rt, ")") });
    }
    return errors.make(rt, state, "HTTPParserError", &.{ message, undefined_value, outcome.data });
}

fn parser_destroy_method(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    try parser_destroy(rt, node_shared.state_of(call_info), call_info.this);
    return undefined_value;
}

fn parser_destroy(rt: *Runtime, state: Value, self: Value) Thrown!void {
    try assert_true(rt, state, try u.held(rt, state, "h1.currentParser") == null_value);
    try assert_true(rt, state, !u.nullish(try u.get(rt, self, "ptr")));
    native_resource.release(rt, try u.get(rt, self, "ptr"));
    try u.put(rt, self, "ptr", null_value);
    const timeout = try u.get(rt, self, "timeout");
    if (u.truthy(timeout)) try timers.clear_timeout(rt, state, timeout);
    try u.put(rt, self, "timeout", null_value);
    try u.put(rt, self, "timeoutValue", null_value);
    try u.put(rt, self, "timeoutType", null_value);
    try u.put(rt, self, "paused", false_value);
}

fn on_status(rt: *Runtime, self: Value, buffer: Value) Thrown!void {
    try u.put(rt, self, "statusText", try u.call(rt, buffer, "toString", &.{}));
}

fn on_message_begin(rt: *Runtime, state: Value, self: Value) Thrown!Value {
    const socket = try u.get(rt, self, "socket");
    const client = try u.get(rt, self, "client");
    if (u.truthy(try u.get(rt, socket, "destroyed"))) return u.number(-1);
    if (try running_of(rt, state, client) == 0) {
        try util.destroy(rt, state, socket, try socket_error(rt, state, "bad response", socket));
        return u.number(-1);
    }
    const request = try current_request(rt, state, client);
    if (!u.truthy(request)) return u.number(-1);
    _ = try u.call(rt, request, "onResponseStarted", &.{});
    return u.number(0);
}

fn on_header_field(rt: *Runtime, state: Value, self: Value, buffer: Value) Thrown!void {
    const headers = try u.get(rt, self, "headers");
    const len = try u.length_of(rt, headers);
    if ((len & 1) == 0) {
        try u.push(rt, headers, buffer);
    } else {
        try object.set_property(rt, headers, u.number(@floatFromInt(len - 1)), try concat_buffers(rt, state, try u.at(rt, headers, len - 1), buffer));
    }
    try track_header(rt, state, self, u.num(try u.get(rt, buffer, "length")));
}

fn lower_name(rt: *Runtime, key: Value) Thrown!Value {
    return util.header_name_to_string(rt, key);
}

fn on_header_value(rt: *Runtime, state: Value, self: Value, buffer: Value) Thrown!void {
    const headers = try u.get(rt, self, "headers");
    var len = try u.length_of(rt, headers);
    const is_continuation = (len & 1) == 0;
    if ((len & 1) == 1) {
        try u.push(rt, headers, buffer);
        len += 1;
    } else {
        try object.set_property(rt, headers, u.number(@floatFromInt(len - 1)), try concat_buffers(rt, state, try u.at(rt, headers, len - 1), buffer));
    }
    const key = try u.at(rt, headers, len - 2);
    const key_length = u.num(try u.get(rt, key, "length"));
    if (key_length == 10) {
        const name = try lower_name(rt, key);
        for ([_][]const u8{ "keepAlive", "connection" }, [_][]const u8{ "keep-alive", "connection" }) |field_name, header| {
            if (!u.is_text(rt, name, header)) continue;
            const current = try u.get(rt, self, field_name);
            const empty = string.units_length(string.units_of(rt, current)) == 0;
            try u.put(rt, self, field_name, try u.concat(rt, &.{ current, u.text(rt, if (is_continuation or empty) "" else ","), try u.call(rt, buffer, "toString", &.{}) }));
        }
    } else if (key_length == 14 and u.is_text(rt, try lower_name(rt, key), "content-length")) {
        var content_length = u.num(try u.get(rt, self, "contentLength"));
        if (content_length == -1) content_length = 0;
        const count = try u.length_of(rt, buffer);
        var index: u64 = 0;
        while (index < count) : (index += 1) content_length = content_length * 10 + (u.num(try u.at(rt, buffer, index)) - 0x30);
        try u.put(rt, self, "contentLength", u.number(content_length));
    } else if (key_length == 17 and u.is_text(rt, try lower_name(rt, key), "transfer-encoding")) {
        try u.put(rt, self, "hasTransferEncoding", true_value);
    }
    try track_header(rt, state, self, u.num(try u.get(rt, buffer, "length")));
}

fn track_header(rt: *Runtime, state: Value, self: Value, len: f64) Thrown!void {
    const size = u.num(try u.get(rt, self, "headersSize")) + len;
    try u.put(rt, self, "headersSize", u.number(size));
    if (size >= u.num(try u.get(rt, self, "headersMaxSize"))) {
        try util.destroy(rt, state, try u.get(rt, self, "socket"), try errors.make(rt, state, "HeadersOverflowError", &.{}));
    }
}

fn on_upgrade(rt: *Runtime, state: Value, self: Value, head: Value) Thrown!void {
    const upgrade = try u.get(rt, self, "upgrade");
    const client = try u.get(rt, self, "client");
    const socket = try u.get(rt, self, "socket");
    const headers = try u.get(rt, self, "headers");
    const status_code = try u.get(rt, self, "statusCode");
    const status_text = try u.get(rt, self, "statusText");
    try assert_true(rt, state, u.truthy(upgrade));
    try assert_true(rt, state, operators.strictly_equal(rt, try u.sget(rt, state, client, "kSocket"), socket));
    try assert_true(rt, state, !u.truthy(try u.get(rt, socket, "destroyed")));
    try assert_true(rt, state, !u.truthy(try u.get(rt, self, "paused")));
    try assert_true(rt, state, (try u.length_of(rt, headers) & 1) == 0);
    const request = try current_request(rt, state, client);
    try assert_true(rt, state, u.truthy(request));
    try assert_true(rt, state, u.truthy(try u.get(rt, request, "upgrade")) or u.is_text(rt, try u.get(rt, request, "method"), "CONNECT"));
    try u.put(rt, self, "statusCode", u.number(0));
    try u.put(rt, self, "statusText", u.text(rt, ""));
    try u.put(rt, self, "shouldKeepAlive", false_value);
    try u.put(rt, self, "headers", u.array(rt));
    try u.put(rt, self, "headersSize", u.number(0));
    _ = try u.call(rt, socket, "unshift", &.{head});
    try parser_destroy(rt, state, try u.sget(rt, state, socket, "kParser"));
    try u.sput(rt, state, socket, "kParser", null_value);
    try u.sput(rt, state, socket, "kClient", null_value);
    try u.sput(rt, state, socket, "kError", null_value);
    _ = try util.remove_all_listeners(rt, state, socket);
    try u.sput(rt, state, client, "kSocket", null_value);
    try u.sput(rt, state, client, "kHTTPContext", null_value);
    try clear_running_request(rt, state, client);
    const targets = u.array(rt);
    try u.push(rt, targets, client);
    _ = try u.call(rt, client, "emit", &.{ u.text(rt, "disconnect"), try u.sget(rt, state, client, "kUrl"), targets, try informational(rt, state, "upgrade") });
    _ = u.call(rt, request, "onRequestUpgrade", &.{ status_code, headers, socket, status_text }) catch {
        const failure = u.take_exception(rt);
        try util.error_request(rt, state, client, request, failure);
        try util.destroy(rt, state, socket, failure);
    };
    try call_resume(rt, state, client);
}

fn test_connection_token(rt: *Runtime, connection: Value, token: []const u8) Thrown!bool {
    // /(?:^|,)[\t ]*<token>[\t ]*(?:,|$)/i
    const parts = try u.call(rt, connection, "split", &.{u.text(rt, ",")});
    const count = try u.length_of(rt, parts);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        var part = try u.at(rt, parts, index);
        part = try u.call(rt, part, "replace", &.{ try u.construct_global(rt, "RegExp", &.{ u.text(rt, "^[\\t ]+|[\\t ]+$"), u.text(rt, "g") }), u.text(rt, "") });
        if (u.is_text(rt, try u.call(rt, part, "toLowerCase", &.{}), token)) return true;
    }
    return false;
}

fn on_headers_complete(rt: *Runtime, state: Value, self: Value, status: u16, upgrade: bool, should_keep_alive: bool) Thrown!Value {
    const client = try u.get(rt, self, "client");
    const socket = try u.get(rt, self, "socket");
    const status_code: f64 = @floatFromInt(status);
    if (u.truthy(try u.get(rt, socket, "destroyed"))) return u.number(-1);
    if (try running_of(rt, state, client) == 0) {
        try util.destroy(rt, state, socket, try socket_error(rt, state, "bad response", socket));
        return u.number(-1);
    }
    const request = try current_request(rt, state, client);
    if (!u.truthy(request)) return u.number(-1);
    try assert_true(rt, state, !u.truthy(try u.get(rt, self, "upgrade")));
    try assert_true(rt, state, u.num(try u.get(rt, self, "statusCode")) < 200);
    if (status_code == 100) {
        try util.destroy(rt, state, socket, try socket_error(rt, state, "bad response", socket));
        return u.number(-1);
    }
    if (upgrade and !u.truthy(try u.get(rt, request, "upgrade"))) {
        try util.destroy(rt, state, socket, try socket_error(rt, state, "bad upgrade", socket));
        return u.number(-1);
    }
    try assert_true(rt, state, try timeout_type_of(rt, self) == timeout_headers);
    try u.put(rt, self, "statusCode", u.number(status_code));
    const method = try u.get(rt, request, "method");
    const is_head = u.is_text(rt, method, "HEAD");
    var keep_alive = should_keep_alive;
    if (!keep_alive and is_head and !u.truthy(try u.sget(rt, state, socket, "kReset"))) {
        const connection = try u.get(rt, self, "connection");
        keep_alive = try test_connection_token(rt, connection, "keep-alive") and !try test_connection_token(rt, connection, "close");
    }
    try u.put(rt, self, "shouldKeepAlive", u.boolean(keep_alive));
    if (is_head or status_code == 204 or status_code == 304) {
        if (!is_head and (u.num(try u.get(rt, self, "contentLength")) > 0 or u.truthy(try u.get(rt, self, "hasTransferEncoding")))) {
            try u.put(rt, self, "shouldKeepAlive", false_value);
        }
        try u.put(rt, self, "contentLength", u.number(-1));
    }
    if (status_code >= 200) {
        const request_timeout = try u.get(rt, request, "bodyTimeout");
        const body_timeout = if (!u.nullish(request_timeout)) request_timeout else try u.sget(rt, state, client, "kBodyTimeout");
        try parser_set_timeout(rt, state, self, body_timeout, timeout_body);
    }
    if (u.is_text(rt, method, "CONNECT")) {
        try assert_true(rt, state, try running_of(rt, state, client) == 1);
        try u.put(rt, self, "upgrade", true_value);
        return u.number(2);
    }
    if (upgrade) {
        try assert_true(rt, state, try running_of(rt, state, client) == 1);
        try u.put(rt, self, "upgrade", true_value);
        return u.number(2);
    }
    try assert_true(rt, state, (try u.length_of(rt, try u.get(rt, self, "headers")) & 1) == 0);
    const headers = try u.get(rt, self, "headers");
    try u.put(rt, self, "headers", u.array(rt));
    try u.put(rt, self, "headersSize", u.number(0));

    if (u.truthy(try u.get(rt, self, "shouldKeepAlive")) and u.truthy(try u.sget(rt, state, client, "kPipelining"))) {
        const keep_alive_header = try u.get(rt, self, "keepAlive");
        const keep_alive_timeout = if (u.truthy(keep_alive_header)) try util.parse_keep_alive_timeout(rt, keep_alive_header) else null_value;
        if (!u.nullish(keep_alive_timeout)) {
            const timeout = @min(u.num(keep_alive_timeout) - try num_of(rt, state, client, "kKeepAliveTimeoutThreshold"), try num_of(rt, state, client, "kKeepAliveMaxTimeout"));
            if (timeout <= 0) {
                try u.sput(rt, state, socket, "kReset", true_value);
            } else {
                try u.sput(rt, state, client, "kKeepAliveTimeoutValue", u.number(timeout));
            }
        } else {
            try u.sput(rt, state, client, "kKeepAliveTimeoutValue", try u.sget(rt, state, client, "kKeepAliveDefaultTimeout"));
        }
    } else {
        try u.sput(rt, state, socket, "kReset", true_value);
    }

    const pause = try u.call(rt, request, "onResponseStart", &.{ u.number(status_code), headers, try u.get(rt, self, "resume"), try u.get(rt, self, "statusText") }) == false_value;
    if (u.truthy(try u.get(rt, request, "aborted"))) return u.number(-1);
    if (is_head) return u.number(1);
    if (status_code < 200) return u.number(1);
    if (u.truthy(try u.sget(rt, state, socket, "kBlocking"))) {
        try u.sput(rt, state, socket, "kBlocking", false_value);
        try call_resume(rt, state, client);
    }
    return u.number(if (pause) error_paused else 0);
}

fn on_body(rt: *Runtime, state: Value, self: Value, buffer: Value) Thrown!Value {
    const client = try u.get(rt, self, "client");
    const socket = try u.get(rt, self, "socket");
    const status_code = u.num(try u.get(rt, self, "statusCode"));
    const max_response_size = u.num(try u.get(rt, self, "maxResponseSize"));
    if (u.truthy(try u.get(rt, socket, "destroyed"))) return u.number(-1);
    const request = try current_request(rt, state, client);
    try assert_true(rt, state, u.truthy(request));
    try assert_true(rt, state, try timeout_type_of(rt, self) == timeout_body);
    try refresh_timeout(rt, try u.get(rt, self, "timeout"));
    try assert_true(rt, state, status_code >= 200);
    const length = u.num(try u.get(rt, buffer, "length"));
    const bytes_read = u.num(try u.get(rt, self, "bytesRead"));
    if (max_response_size > -1 and bytes_read + length > max_response_size) {
        try util.destroy(rt, state, socket, try errors.make(rt, state, "ResponseExceededMaxSizeError", &.{}));
        return u.number(-1);
    }
    try u.put(rt, self, "bytesRead", u.number(bytes_read + length));
    if (try u.call(rt, request, "onResponseData", &.{buffer}) == false_value) return u.number(error_paused);
    return u.number(0);
}

fn on_message_complete(rt: *Runtime, state: Value, self: Value) Thrown!Value {
    const client = try u.get(rt, self, "client");
    const socket = try u.get(rt, self, "socket");
    const status_code = u.num(try u.get(rt, self, "statusCode"));
    const upgrade = u.truthy(try u.get(rt, self, "upgrade"));
    const headers = try u.get(rt, self, "headers");
    const content_length = u.num(try u.get(rt, self, "contentLength"));
    const bytes_read = u.num(try u.get(rt, self, "bytesRead"));
    const should_keep_alive = u.truthy(try u.get(rt, self, "shouldKeepAlive"));
    if (u.truthy(try u.get(rt, socket, "destroyed")) and (status_code == 0 or should_keep_alive)) return u.number(-1);
    if (upgrade) return u.number(0);
    try assert_true(rt, state, status_code >= 100);
    try assert_true(rt, state, (try u.length_of(rt, headers) & 1) == 0);
    const request = try current_request(rt, state, client);
    try assert_true(rt, state, u.truthy(request));
    try u.put(rt, self, "statusCode", u.number(0));
    try u.put(rt, self, "statusText", u.text(rt, ""));
    try u.put(rt, self, "bytesRead", u.number(0));
    try u.put(rt, self, "contentLength", u.number(-1));
    try u.put(rt, self, "hasTransferEncoding", false_value);
    try u.put(rt, self, "keepAlive", u.text(rt, ""));
    try u.put(rt, self, "connection", u.text(rt, ""));
    try u.put(rt, self, "headers", u.array(rt));
    try u.put(rt, self, "headersSize", u.number(0));
    if (status_code < 200) return u.number(0);
    if (content_length != -1 and bytes_read != content_length) {
        try util.destroy(rt, state, socket, try errors.make(rt, state, "ResponseContentLengthMismatchError", &.{}));
        return u.number(-1);
    }
    _ = try u.call(rt, request, "onResponseEnd", &.{headers});
    try clear_running_request(rt, state, client);
    try u.sput(rt, state, socket, "h1.kSocketUsed", u.boolean(u.num(try u.sget(rt, state, client, "kPending")) == 0));
    if (u.truthy(try u.sget(rt, state, socket, "kWriting"))) {
        try assert_true(rt, state, try running_of(rt, state, client) == 0);
        try util.destroy(rt, state, socket, try informational(rt, state, "reset"));
        return u.number(error_paused);
    } else if (!should_keep_alive) {
        try util.destroy(rt, state, socket, try informational(rt, state, "reset"));
        return u.number(error_paused);
    } else if (u.truthy(try u.sget(rt, state, socket, "kReset")) and try running_of(rt, state, client) == 0) {
        try util.destroy(rt, state, socket, try informational(rt, state, "reset"));
        return u.number(error_paused);
    } else {
        const pipelining = try u.sget(rt, state, client, "kPipelining");
        if (u.nullish(pipelining) or (value_module.is_number(pipelining) and u.num(pipelining) == 1)) {
            _ = try u.invoke(rt, try u.global(rt, "setImmediate"), undefined_value, &.{try u.sget(rt, state, client, "kResume")});
        } else {
            try call_resume(rt, state, client);
        }
    }
    return u.number(0);
}

fn on_parser_timeout(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const parser = try u.call(rt, argument(call_info, 0), "deref", &.{});
    if (!u.truthy(parser)) return undefined_value;
    const socket = try u.get(rt, parser, "socket");
    const timeout_type = try timeout_type_of(rt, parser);
    const client = try u.get(rt, parser, "client");
    const paused = u.truthy(try u.get(rt, parser, "paused"));
    if (timeout_type == timeout_headers) {
        if (!u.truthy(try u.sget(rt, state, socket, "kWriting")) or u.truthy(try u.get(rt, socket, "writableNeedDrain")) or try running_of(rt, state, client) > 1) {
            try assert_message(rt, state, !paused, "cannot be paused while waiting for headers");
            try util.destroy(rt, state, socket, try errors.make(rt, state, "HeadersTimeoutError", &.{}));
        }
    } else if (timeout_type == timeout_body) {
        if (!paused) try util.destroy(rt, state, socket, try errors.make(rt, state, "BodyTimeoutError", &.{}));
    } else if (timeout_type == timeout_keep_alive) {
        try assert_true(rt, state, try running_of(rt, state, client) == 0 and u.truthy(try u.sget(rt, state, client, "kKeepAliveTimeoutValue")));
        try util.destroy(rt, state, socket, try informational(rt, state, "socket idle timeout"));
    }
    return undefined_value;
}

// ---------------------------------------------------------------------------------------
// connectH1

//
// connectH1(client, socket): the context { version, defaultPipelining, write, resume,
// destroy, destroyed, busy } the Client keeps in kHTTPContext.
//
pub fn connect_h1(rt: *Runtime, state: Value, client: Value, socket: Value) Thrown!Value {
    try u.sput(rt, state, client, "kSocket", socket);
    const errored = try u.get(rt, socket, "errored");
    if (u.truthy(errored)) return u.throw_value(rt, errored);
    if (u.truthy(try u.get(rt, socket, "destroyed"))) return errors.throw(rt, state, "SocketError", "destroyed");
    try u.sput(rt, state, socket, "kNoRef", false_value);
    try u.sput(rt, state, socket, "kWriting", false_value);
    try u.sput(rt, state, socket, "kReset", false_value);
    try u.sput(rt, state, socket, "kBlocking", false_value);
    try u.sput(rt, state, socket, "h1.kIdleSocketValidation", u.number(0));
    try u.sput(rt, state, socket, "h1.kIdleSocketValidationTimeout", null_value);
    try u.sput(rt, state, socket, "h1.kSocketUsed", false_value);
    try u.sput(rt, state, socket, "kParser", try u.construct(rt, try u.held(rt, state, "H1Parser"), &.{ client, socket, undefined_value }));
    _ = try util.add_listener(rt, state, socket, "error", node_shared.make_plain_function(rt, on_http_socket_error, "onHttpSocketError", 1, state));
    _ = try util.add_listener(rt, state, socket, "readable", node_shared.make_plain_function(rt, on_http_socket_readable, "onHttpSocketReadable", 0, state));
    _ = try util.add_listener(rt, state, socket, "end", node_shared.make_plain_function(rt, on_http_socket_end, "onHttpSocketEnd", 0, state));
    _ = try util.add_listener(rt, state, socket, "close", node_shared.make_plain_function(rt, on_http_socket_close, "onHttpSocketClose", 0, state));
    try u.sput(rt, state, socket, "kClosed", false_value);
    _ = try u.call(rt, socket, "on", &.{ u.text(rt, "close"), node_shared.make_plain_function(rt, on_socket_close, "onSocketClose", 0, state) });

    const context_record = u.plain(rt);
    try u.put(rt, context_record, "client", client);
    try u.put(rt, context_record, "socket", socket);
    const context = u.plain(rt);
    try u.put(rt, context, "version", u.text(rt, "h1"));
    try u.put(rt, context, "defaultPipelining", u.number(1));
    try u.put(rt, context, "write", u.closure(rt, context_write, "write", 1, state, context_record));
    try u.put(rt, context, "resume", u.closure(rt, context_resume, "resume", 0, state, context_record));
    try u.put(rt, context, "destroy", u.closure(rt, context_destroy, "destroy", 2, state, context_record));
    const getter = u.closure(rt, context_destroyed, "get destroyed", 0, state, context_record);
    const attribute = @import("../property-table.zig").attribute;
    object.define_accessor_with_attributes(rt, context, define.key_of(rt, "destroyed"), getter, undefined_value, attribute.enumerable | attribute.configurable);
    try u.put(rt, context, "busy", u.closure(rt, context_busy, "busy", 1, state, context_record));
    return context;
}

fn context_write(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const record = u.context_of(call_info);
    return u.boolean(try write_h1(rt, node_shared.state_of(call_info), try u.get(rt, record, "client"), argument(call_info, 0)));
}

fn context_resume(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const record = u.context_of(call_info);
    try resume_h1(rt, node_shared.state_of(call_info), try u.get(rt, record, "client"));
    return undefined_value;
}

fn context_destroy(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const socket = try u.get(rt, u.context_of(call_info), "socket");
    const callback = argument(call_info, 1);
    if (u.truthy(try u.sget(rt, state, socket, "kClosed"))) {
        try u.queue_microtask(rt, callback);
    } else {
        _ = try u.call(rt, socket, "on", &.{ u.text(rt, "close"), callback });
        _ = try u.call(rt, socket, "destroy", &.{argument(call_info, 0)});
    }
    return undefined_value;
}

fn context_destroyed(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    return u.get(rt, try u.get(rt, u.context_of(call_info), "socket"), "destroyed");
}

fn context_busy(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const record = u.context_of(call_info);
    const socket = try u.get(rt, record, "socket");
    const client = try u.get(rt, record, "client");
    const request = argument(call_info, 0);
    if (u.truthy(try u.sget(rt, state, socket, "kWriting")) or u.truthy(try u.sget(rt, state, socket, "kReset")) or
        u.truthy(try u.sget(rt, state, socket, "kBlocking")) or try num_of(rt, state, socket, "h1.kIdleSocketValidation") == 1)
    {
        return true_value;
    }
    if (u.truthy(request)) {
        const running = try running_of(rt, state, client);
        if (running > 0 and !u.truthy(try u.get(rt, request, "idempotent"))) return true_value;
        if (running > 0 and (u.truthy(try u.get(rt, request, "upgrade")) or u.is_text(rt, try u.get(rt, request, "method"), "CONNECT"))) return true_value;
        const body = try u.get(rt, request, "body");
        if (running > 0) {
            const length = try util.body_length(rt, state, body);
            const not_zero = !(value_module.is_number(length) and u.num(length) == 0);
            if (not_zero and (try util.is_stream(rt, body) or try util.is_async_iterable(rt, body) or try util.is_form_data_like(rt, body))) return true_value;
        }
    }
    return false_value;
}

fn on_http_socket_error(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const self = call_info.this;
    const failure = argument(call_info, 0);
    const parser = try u.sget(rt, state, self, "kParser");
    if (u.is_text(rt, try u.get(rt, failure, "code"), "ECONNRESET") and u.truthy(try u.get(rt, parser, "statusCode")) and !u.truthy(try u.get(rt, parser, "shouldKeepAlive"))) {
        const parser_error = try parser_finish(rt, state, parser);
        if (u.truthy(parser_error)) {
            try u.sput(rt, state, self, "kError", parser_error);
            _ = try u.invoke(rt, try u.sget(rt, state, try u.sget(rt, state, self, "kClient"), "kOnError"), undefined_value, &.{parser_error});
        }
        return undefined_value;
    }
    try u.sput(rt, state, self, "kError", failure);
    try util.destroy(rt, state, self, undefined_value);
    _ = try u.invoke(rt, try u.sget(rt, state, try u.sget(rt, state, self, "kClient"), "kOnError"), undefined_value, &.{failure});
    return undefined_value;
}

fn on_http_socket_readable(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const parser = try u.sget(rt, state, call_info.this, "kParser");
    if (!u.nullish(parser)) try parser_read_more(rt, state, parser);
    return undefined_value;
}

fn on_http_socket_end(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const self = call_info.this;
    const parser = try u.sget(rt, state, self, "kParser");
    if (u.truthy(try u.get(rt, parser, "statusCode")) and !u.truthy(try u.get(rt, parser, "shouldKeepAlive"))) {
        const parser_error = try parser_finish(rt, state, parser);
        if (u.truthy(parser_error)) try util.destroy(rt, state, self, parser_error);
        return undefined_value;
    }
    try util.destroy(rt, state, self, try socket_error(rt, state, "other side closed", self));
    return undefined_value;
}

fn on_http_socket_close(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const self = call_info.this;
    const parser = try u.sget(rt, state, self, "kParser");
    try clear_idle_socket_validation(rt, state, self);
    if (u.truthy(parser)) {
        if (!u.truthy(try u.sget(rt, state, self, "kError")) and u.truthy(try u.get(rt, parser, "statusCode")) and !u.truthy(try u.get(rt, parser, "shouldKeepAlive"))) {
            const finished = try parser_finish(rt, state, parser);
            try u.sput(rt, state, self, "kError", if (u.truthy(finished)) finished else try u.sget(rt, state, self, "kError"));
        }
        try parser_destroy(rt, state, try u.sget(rt, state, self, "kParser"));
        try u.sput(rt, state, self, "kParser", null_value);
    }
    var failure = try u.sget(rt, state, self, "kError");
    if (!u.truthy(failure)) failure = try socket_error(rt, state, "closed", self);
    const client = try u.sget(rt, state, self, "kClient");
    try u.sput(rt, state, client, "kSocket", null_value);
    try u.sput(rt, state, client, "kHTTPContext", null_value);
    if (u.truthy(try u.get(rt, client, "destroyed"))) {
        try assert_true(rt, state, u.num(try u.sget(rt, state, client, "kPending")) == 0);
        const requests = try u.call(rt, try u.sget(rt, state, client, "kQueue"), "splice", &.{try u.sget(rt, state, client, "kRunningIdx")});
        const count = try u.length_of(rt, requests);
        var index: u64 = 0;
        while (index < count) : (index += 1) try util.error_request(rt, state, client, try u.at(rt, requests, index), failure);
    } else if (try running_of(rt, state, client) > 0 and !u.is_text(rt, try u.get(rt, failure, "code"), "UND_ERR_INFO")) {
        const request = try current_request(rt, state, client);
        try clear_running_request(rt, state, client);
        try util.error_request(rt, state, client, request, failure);
    }
    try u.sput(rt, state, client, "kPendingIdx", try u.sget(rt, state, client, "kRunningIdx"));
    try assert_true(rt, state, try running_of(rt, state, client) == 0);
    const targets = u.array(rt);
    try u.push(rt, targets, client);
    _ = try u.call(rt, client, "emit", &.{ u.text(rt, "disconnect"), try u.sget(rt, state, client, "kUrl"), targets, failure });
    try call_resume(rt, state, client);
    return undefined_value;
}

fn on_socket_close(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    try u.sput(rt, node_shared.state_of(call_info), call_info.this, "kClosed", true_value);
    return undefined_value;
}

fn clear_idle_socket_validation(rt: *Runtime, state: Value, socket: Value) Thrown!void {
    const pending = try u.sget(rt, state, socket, "h1.kIdleSocketValidationTimeout");
    if (u.truthy(pending)) {
        _ = try u.invoke(rt, try u.global(rt, "clearImmediate"), undefined_value, &.{pending});
        try u.sput(rt, state, socket, "h1.kIdleSocketValidationTimeout", null_value);
    }
    try u.sput(rt, state, socket, "h1.kIdleSocketValidation", u.number(0));
}

fn schedule_idle_socket_validation(rt: *Runtime, state: Value, client: Value, socket: Value) Thrown!void {
    try u.sput(rt, state, socket, "h1.kIdleSocketValidation", u.number(1));
    const context = u.plain(rt);
    try u.put(rt, context, "client", client);
    try u.put(rt, context, "socket", socket);
    try u.sput(rt, state, socket, "h1.kIdleSocketValidationTimeout", try u.invoke(rt, try u.global(rt, "setImmediate"), undefined_value, &.{u.closure(rt, idle_validation_done, "", 0, state, context)}));
}

fn idle_validation_done(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const context = u.context_of(call_info);
    const client = try u.get(rt, context, "client");
    const socket = try u.get(rt, context, "socket");
    try u.sput(rt, state, socket, "h1.kIdleSocketValidationTimeout", null_value);
    try u.sput(rt, state, socket, "h1.kIdleSocketValidation", u.number(2));
    if (operators.strictly_equal(rt, try u.sget(rt, state, client, "kSocket"), socket) and !u.truthy(try u.get(rt, socket, "destroyed"))) {
        try call_resume(rt, state, client);
    }
    return undefined_value;
}

fn performance_now(rt: *Runtime, state: Value) Thrown!f64 {
    return u.num(try u.call(rt, try u.held(rt, state, "perfHooksPerformance"), "now", &.{}));
}

fn is_idle_socket_expired(rt: *Runtime, state: Value, socket: Value) Thrown!bool {
    const parser = try u.sget(rt, state, socket, "kParser");
    if (try timeout_type_of(rt, parser) != timeout_keep_alive) return false;
    const timeout_value = try u.get(rt, parser, "timeoutValue");
    if (!(value_module.is_number(timeout_value) and u.num(timeout_value) > 0)) return false;
    return try performance_now(rt, state) - try num_of(rt, state, socket, "h1.kIdleSince") >= u.num(timeout_value);
}

fn read_more_socket(rt: *Runtime, state: Value, socket: Value) Thrown!void {
    try parser_read_more(rt, state, try u.sget(rt, state, socket, "kParser"));
}

fn resume_h1(rt: *Runtime, state: Value, client: Value) Thrown!void {
    const socket = try u.sget(rt, state, client, "kSocket");
    if (!u.truthy(socket) or u.truthy(try u.get(rt, socket, "destroyed"))) return;
    const size = u.num(try u.sget(rt, state, client, "kSize"));
    if (size == 0) {
        if (!u.truthy(try u.sget(rt, state, socket, "kNoRef")) and u.truthy(try u.get(rt, socket, "unref"))) {
            _ = try u.call(rt, socket, "unref", &.{});
            try u.sput(rt, state, socket, "kNoRef", true_value);
        }
    } else if (u.truthy(try u.sget(rt, state, socket, "kNoRef")) and u.truthy(try u.get(rt, socket, "ref"))) {
        _ = try u.call(rt, socket, "ref", &.{});
        try u.sput(rt, state, socket, "kNoRef", false_value);
    }
    const running = try running_of(rt, state, client);
    const pending = u.num(try u.sget(rt, state, client, "kPending"));
    if (running == 0 and pending > 0 and try is_idle_socket_expired(rt, state, socket)) {
        try util.destroy(rt, state, socket, try informational(rt, state, "socket idle timeout"));
        return;
    }
    if (running == 0 and pending > 0 and u.truthy(try u.sget(rt, state, socket, "h1.kSocketUsed"))) {
        const validation = try num_of(rt, state, socket, "h1.kIdleSocketValidation");
        if (validation == 0) {
            try schedule_idle_socket_validation(rt, state, client, socket);
            try read_more_socket(rt, state, socket);
            return;
        }
        if (validation == 1) {
            try read_more_socket(rt, state, socket);
            return;
        }
    }
    if (running == 0) {
        try read_more_socket(rt, state, socket);
        if (u.truthy(try u.get(rt, socket, "destroyed"))) return;
    }
    const parser = try u.sget(rt, state, socket, "kParser");
    if (u.num(try u.sget(rt, state, client, "kSize")) == 0) {
        if (try timeout_type_of(rt, parser) != timeout_keep_alive) {
            try u.sput(rt, state, socket, "h1.kIdleSince", u.number(try performance_now(rt, state)));
            try parser_set_timeout(rt, state, parser, try u.sget(rt, state, client, "kKeepAliveTimeoutValue"), timeout_keep_alive);
        }
    } else if (try running_of(rt, state, client) > 0 and u.num(try u.get(rt, parser, "statusCode")) < 200) {
        if (try timeout_type_of(rt, parser) != timeout_headers) {
            const request = try current_request(rt, state, client);
            const request_timeout = try u.get(rt, request, "headersTimeout");
            const headers_timeout = if (!u.nullish(request_timeout)) request_timeout else try u.sget(rt, state, client, "kHeadersTimeout");
            try parser_set_timeout(rt, state, parser, headers_timeout, timeout_headers);
        }
    }
}

fn should_send_content_length(rt: *Runtime, method: Value) bool {
    for ([_][]const u8{ "GET", "HEAD", "OPTIONS", "TRACE", "CONNECT" }) |name| {
        if (u.is_text(rt, method, name)) return false;
    }
    return true;
}

fn set_type_of_service(rt: *Runtime, state: Value, socket: Value, request: Value) Thrown!void {
    if (!u.is_function(rt, try u.get(rt, socket, "setTypeOfService"))) return;
    const type_of_service = try u.get(rt, request, "typeOfService");
    if (type_of_service == undefined_value) return;
    if (operators.strictly_equal(rt, try u.sget(rt, state, socket, "h1.kTypeOfService"), type_of_service)) return;
    set_type_of_service_try(rt, state, socket, type_of_service) catch {
        _ = u.take_exception(rt);
    };
}

fn set_type_of_service_try(rt: *Runtime, state: Value, socket: Value, type_of_service: Value) Thrown!void {
    _ = try u.call(rt, socket, "setTypeOfService", &.{type_of_service});
    try u.sput(rt, state, socket, "h1.kTypeOfService", type_of_service);
}

fn invalid_content_type(rt: *Runtime, state: Value, client: Value, request: Value) Thrown!bool {
    try util.error_request(rt, state, client, request, try errors.make(rt, state, "InvalidArgumentError", &.{u.text(rt, "invalid content-type header")}));
    return false;
}

//
// writeH1(client, request): sends the request's head and body, or fails the request.
//
fn write_h1(rt: *Runtime, state: Value, client: Value, request: Value) Thrown!bool {
    const method = try u.get(rt, request, "method");
    const path = try u.get(rt, request, "path");
    const host = try u.get(rt, request, "host");
    const upgrade = try u.get(rt, request, "upgrade");
    const blocking = try u.get(rt, request, "blocking");
    const reset = try u.get(rt, request, "reset");
    var body = try u.get(rt, request, "body");
    const headers = try u.get(rt, request, "headers");
    var content_length = try u.get(rt, request, "contentLength");
    var expects_payload = false;
    for ([_][]const u8{ "PUT", "POST", "PATCH", "QUERY", "PROPFIND", "PROPPATCH" }) |name| {
        if (u.is_text(rt, method, name)) expects_payload = true;
    }
    if (try util.is_form_data_like(rt, body)) {
        const extracted = try @import("node-fetch-body.zig").extract_body(rt, state, body, false);
        const body_stream = extracted.body;
        const content_type = extracted.type;
        if (u.nullish(try u.get(rt, request, "contentType"))) {
            try u.push(rt, headers, u.text(rt, "content-type"));
            try u.push(rt, headers, content_type);
        }
        body = try u.get(rt, body_stream, "stream");
        content_length = try u.get(rt, body_stream, "length");
    } else if (try util.is_blob_like(rt, body) and u.nullish(try u.get(rt, request, "contentType"))) {
        const content_type = try u.get(rt, body, "type");
        if (u.truthy(content_type)) {
            const content_type_value = try @import("../conversions.zig").to_string(rt, content_type);
            if (!util.is_valid_header_value(rt, content_type_value)) return invalid_content_type(rt, state, client, request);
            try u.push(rt, headers, u.text(rt, "content-type"));
            try u.push(rt, headers, content_type_value);
        }
    }
    if (u.truthy(body) and u.is_function(rt, try u.get(rt, body, "read"))) _ = try u.call(rt, body, "read", &.{u.number(0)});
    const body_length = try util.body_length(rt, state, body);
    if (!u.nullish(body_length)) content_length = body_length;
    if (content_length == null_value) content_length = try u.get(rt, request, "contentLength");
    if (value_module.is_number(content_length) and u.num(content_length) == 0 and !expects_payload) content_length = null_value;
    const request_content_length = try u.get(rt, request, "contentLength");
    if (should_send_content_length(rt, method) and value_module.is_number(content_length) and u.num(content_length) > 0 and
        request_content_length != null_value and !operators.strictly_equal(rt, request_content_length, content_length))
    {
        if (u.truthy(try u.sget(rt, state, client, "kStrictContentLength"))) {
            try util.error_request(rt, state, client, request, try errors.make(rt, state, "RequestContentLengthMismatchError", &.{}));
            return false;
        }
        _ = try u.call(rt, try u.global(rt, "process"), "emitWarning", &.{try errors.make(rt, state, "RequestContentLengthMismatchError", &.{})});
    }
    const socket = try u.sget(rt, state, client, "kSocket");
    try clear_idle_socket_validation(rt, state, socket);

    const abort_context = u.plain(rt);
    try u.put(rt, abort_context, "client", client);
    try u.put(rt, abort_context, "request", request);
    try u.put(rt, abort_context, "body", body);
    try u.put(rt, abort_context, "socket", socket);
    const abort = u.closure(rt, abort_request, "abort", 1, state, abort_context);
    _ = u.call(rt, request, "onRequestStart", &.{ abort, null_value }) catch {
        const failure = u.take_exception(rt);
        try util.error_request(rt, state, client, request, failure);
    };
    if (u.truthy(try u.get(rt, request, "aborted"))) return false;
    if (u.is_text(rt, method, "HEAD")) try u.sput(rt, state, socket, "kReset", true_value);
    if (u.truthy(upgrade) or u.is_text(rt, method, "CONNECT")) try u.sput(rt, state, socket, "kReset", true_value);
    if (!u.nullish(reset)) try u.sput(rt, state, socket, "kReset", reset);
    if (u.truthy(try u.sget(rt, state, client, "kMaxRequests"))) {
        const counter = try num_of(rt, state, socket, "kCounter") + 1;
        try u.sput(rt, state, socket, "kCounter", u.number(counter));
        if (counter >= try num_of(rt, state, client, "kMaxRequests")) try u.sput(rt, state, socket, "kReset", true_value);
    }
    if (u.truthy(blocking)) try u.sput(rt, state, socket, "kBlocking", true_value);
    try set_type_of_service(rt, state, socket, request);

    var header = try u.concat(rt, &.{ method, u.text(rt, " "), path, u.text(rt, " HTTP/1.1\r\n") });
    if (value_module.is_string(host)) {
        header = try u.concat(rt, &.{ header, u.text(rt, "host: "), host, u.text(rt, "\r\n") });
    } else {
        header = try u.concat(rt, &.{ header, try u.sget(rt, state, client, "kHostHeader") });
    }
    if (u.truthy(upgrade)) {
        header = try u.concat(rt, &.{ header, u.text(rt, "connection: upgrade\r\nupgrade: "), upgrade, u.text(rt, "\r\n") });
    } else if (u.truthy(try u.sget(rt, state, client, "kPipelining")) and !u.truthy(try u.sget(rt, state, socket, "kReset"))) {
        header = try u.concat(rt, &.{ header, u.text(rt, "connection: keep-alive\r\n") });
    } else {
        header = try u.concat(rt, &.{ header, u.text(rt, "connection: close\r\n") });
    }
    const array_class = try u.global(rt, "Array");
    if (u.truthy(try u.call(rt, array_class, "isArray", &.{headers}))) {
        const count = try u.length_of(rt, headers);
        var n: u64 = 0;
        while (n < count) : (n += 2) {
            const key = try u.at(rt, headers, n);
            const val = try u.at(rt, headers, n + 1);
            if (u.truthy(try u.call(rt, array_class, "isArray", &.{val}))) {
                const values = try u.length_of(rt, val);
                var i: u64 = 0;
                while (i < values) : (i += 1) header = try u.concat(rt, &.{ header, key, u.text(rt, ": "), try u.at(rt, val, i), u.text(rt, "\r\n") });
            } else {
                header = try u.concat(rt, &.{ header, key, u.text(rt, ": "), val, u.text(rt, "\r\n") });
            }
        }
    }
    if (try request_module.subscribed(rt, state, "sendHeaders")) {
        const message = u.plain(rt);
        try u.put(rt, message, "request", request);
        try u.put(rt, message, "headers", header);
        try u.put(rt, message, "socket", socket);
        try request_module.publish(rt, state, "sendHeaders", message);
    }
    const write = WriteArguments{ .abort = abort, .client = client, .request = request, .socket = socket, .content_length = content_length, .header = header, .expects_payload = expects_payload };
    const zero_length = value_module.is_number(body_length) and u.num(body_length) == 0;
    if (!u.truthy(body) or zero_length) {
        try write_buffer(rt, state, write, null_value);
    } else if (try util.is_buffer(rt, state, body)) {
        try write_buffer(rt, state, write, body);
    } else if (try util.is_blob_like(rt, body)) {
        if (u.is_function(rt, try u.get(rt, body, "stream"))) {
            try write_iterable(rt, state, write, try u.call(rt, body, "stream", &.{}));
        } else {
            try write_blob(rt, state, write, body);
        }
    } else if (try util.is_stream(rt, body)) {
        try write_stream(rt, state, write, body);
    } else if (try util.is_iterable(rt, body)) {
        try write_iterable(rt, state, write, body);
    } else {
        try assert_true(rt, state, false);
    }
    return true;
}

const WriteArguments = struct {
    abort: Value,
    client: Value,
    request: Value,
    socket: Value,
    content_length: Value,
    header: Value,
    expects_payload: bool,
};

fn abort_request(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const context = u.context_of(call_info);
    const request = try u.get(rt, context, "request");
    if (u.truthy(try u.get(rt, request, "aborted")) or u.truthy(try u.get(rt, request, "completed"))) return undefined_value;
    var failure = argument(call_info, 0);
    if (!u.truthy(failure)) failure = try errors.make(rt, state, "RequestAbortedError", &.{});
    try util.error_request(rt, state, try u.get(rt, context, "client"), request, failure);
    try util.destroy(rt, state, try u.get(rt, context, "body"), undefined_value);
    try util.destroy(rt, state, try u.get(rt, context, "socket"), try informational(rt, state, "aborted"));
    return undefined_value;
}

fn call_abort(rt: *Runtime, abort: Value, failure: Value) Thrown!void {
    _ = try u.invoke(rt, abort, undefined_value, &.{failure});
}

fn write_text(rt: *Runtime, socket: Value, text_value: Value) Thrown!Value {
    return u.call(rt, socket, "write", &.{ text_value, u.text(rt, "latin1") });
}

fn write_buffer(rt: *Runtime, state: Value, write: WriteArguments, body: Value) Thrown!void {
    write_buffer_try(rt, state, write, body) catch {
        const failure = u.take_exception(rt);
        try call_abort(rt, write.abort, failure);
    };
}

fn write_buffer_try(rt: *Runtime, state: Value, write: WriteArguments, body: Value) Thrown!void {
    const socket = write.socket;
    if (!u.truthy(body)) {
        if (value_module.is_number(write.content_length) and u.num(write.content_length) == 0) {
            _ = try write_text(rt, socket, try u.concat(rt, &.{ write.header, u.text(rt, "content-length: 0\r\n\r\n") }));
        } else {
            try assert_message(rt, state, write.content_length == null_value, "no body must not have content length");
            _ = try write_text(rt, socket, try u.concat(rt, &.{ write.header, u.text(rt, "\r\n") }));
        }
    } else if (try util.is_buffer(rt, state, body)) {
        try assert_message(rt, state, operators.strictly_equal(rt, write.content_length, try u.get(rt, body, "byteLength")), "buffer body must have content length");
        _ = try u.call(rt, socket, "cork", &.{});
        _ = try write_text(rt, socket, try u.concat(rt, &.{ write.header, u.text(rt, "content-length: "), write.content_length, u.text(rt, "\r\n\r\n") }));
        _ = try u.call(rt, socket, "write", &.{body});
        _ = try u.call(rt, socket, "uncork", &.{});
        _ = try u.call(rt, write.request, "onBodySent", &.{body});
        if (!write.expects_payload and try u.get(rt, write.request, "reset") != false_value) try u.sput(rt, state, socket, "kReset", true_value);
    }
    _ = try u.call(rt, write.request, "onRequestSent", &.{});
    try call_resume(rt, state, write.client);
}

fn write_context(rt: *Runtime, write: WriteArguments) Thrown!Value {
    const context = u.plain(rt);
    try u.put(rt, context, "abort", write.abort);
    try u.put(rt, context, "socket", write.socket);
    try u.put(rt, context, "request", write.request);
    try u.put(rt, context, "contentLength", write.content_length);
    try u.put(rt, context, "client", write.client);
    try u.put(rt, context, "expectsPayload", u.boolean(write.expects_payload));
    try u.put(rt, context, "header", write.header);
    return context;
}

//
// writeStream(abort, body, client, request, socket, contentLength, header, expectsPayload).
//
fn write_stream(rt: *Runtime, state: Value, write: WriteArguments, body: Value) Thrown!void {
    try assert_message(rt, state, !(value_module.is_number(write.content_length) and u.num(write.content_length) == 0) or try running_of(rt, state, write.client) == 0, "stream body cannot be pipelined");
    const context = try write_context(rt, write);
    try u.put(rt, context, "finished", false_value);
    try u.put(rt, context, "body", body);
    try u.put(rt, context, "writer", try u.construct(rt, try u.held(rt, state, "AsyncWriter"), &.{try write_context(rt, write)}));
    const on_data = u.closure(rt, stream_on_data, "onData", 1, state, context);
    const on_drain = u.closure(rt, stream_on_drain, "onDrain", 0, state, context);
    const on_close = u.closure(rt, stream_on_close, "onClose", 0, state, context);
    const on_finished = u.closure(rt, stream_on_finished, "onFinished", 1, state, context);
    try u.put(rt, context, "onData", on_data);
    try u.put(rt, context, "onDrain", on_drain);
    try u.put(rt, context, "onClose", on_close);
    try u.put(rt, context, "onFinished", on_finished);
    var chained = try u.call(rt, body, "on", &.{ u.text(rt, "data"), on_data });
    chained = try u.call(rt, chained, "on", &.{ u.text(rt, "end"), on_finished });
    chained = try u.call(rt, chained, "on", &.{ u.text(rt, "error"), on_finished });
    _ = try u.call(rt, chained, "on", &.{ u.text(rt, "close"), on_close });
    if (u.truthy(try u.get(rt, body, "resume"))) _ = try u.call(rt, body, "resume", &.{});
    _ = try u.call(rt, try u.call(rt, write.socket, "on", &.{ u.text(rt, "drain"), on_drain }), "on", &.{ u.text(rt, "error"), on_finished });
    const set_immediate = try u.global(rt, "setImmediate");
    var error_emitted = try u.get(rt, body, "errorEmitted");
    if (u.nullish(error_emitted)) error_emitted = try u.get(rt, body, "errored");
    var end_emitted = try u.get(rt, body, "endEmitted");
    if (u.nullish(end_emitted)) end_emitted = try u.get(rt, body, "readableEnded");
    if (u.truthy(error_emitted)) {
        _ = try u.invoke(rt, set_immediate, undefined_value, &.{ on_finished, try u.get(rt, body, "errored") });
    } else if (u.truthy(end_emitted)) {
        _ = try u.invoke(rt, set_immediate, undefined_value, &.{ on_finished, null_value });
    }
    var close_emitted = try u.get(rt, body, "closeEmitted");
    if (u.nullish(close_emitted)) close_emitted = try u.get(rt, body, "closed");
    if (u.truthy(close_emitted)) _ = try u.invoke(rt, set_immediate, undefined_value, &.{on_close});
}

fn stream_on_data(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const context = u.context_of(call_info);
    if (u.truthy(try u.get(rt, context, "finished"))) return undefined_value;
    const self = call_info.this;
    stream_on_data_try(rt, context, self, argument(call_info, 0)) catch {
        const failure = u.take_exception(rt);
        try util.destroy(rt, state, self, failure);
    };
    return undefined_value;
}

fn stream_on_data_try(rt: *Runtime, context: Value, self: Value, chunk: Value) Thrown!void {
    if (!u.truthy(try u.call(rt, try u.get(rt, context, "writer"), "write", &.{chunk})) and u.truthy(try u.get(rt, self, "pause"))) {
        _ = try u.call(rt, self, "pause", &.{});
    }
}

fn stream_on_drain(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const context = u.context_of(call_info);
    if (u.truthy(try u.get(rt, context, "finished"))) return undefined_value;
    const body = try u.get(rt, context, "body");
    if (u.truthy(try u.get(rt, body, "resume"))) _ = try u.call(rt, body, "resume", &.{});
    return undefined_value;
}

fn stream_on_close(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const context = u.context_of(call_info);
    try u.queue_microtask(rt, u.closure(rt, stream_remove_error_listener, "", 0, state, context));
    if (!u.truthy(try u.get(rt, context, "finished"))) {
        try u.put(rt, context, "closeError", try errors.make(rt, state, "RequestAbortedError", &.{}));
        try u.queue_microtask(rt, u.closure(rt, stream_finish_with_close_error, "", 0, state, context));
    }
    return undefined_value;
}

fn stream_remove_error_listener(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const context = u.context_of(call_info);
    _ = try u.call(rt, try u.get(rt, context, "body"), "removeListener", &.{ u.text(rt, "error"), try u.get(rt, context, "onFinished") });
    return undefined_value;
}

fn stream_finish_with_close_error(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const context = u.context_of(call_info);
    _ = try u.invoke(rt, try u.get(rt, context, "onFinished"), undefined_value, &.{try u.get(rt, context, "closeError")});
    return undefined_value;
}

fn stream_on_finished(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const context = u.context_of(call_info);
    if (u.truthy(try u.get(rt, context, "finished"))) return undefined_value;
    try u.put(rt, context, "finished", true_value);
    var failure = argument(call_info, 0);
    const socket = try u.get(rt, context, "socket");
    const client = try u.get(rt, context, "client");
    const body = try u.get(rt, context, "body");
    const writer = try u.get(rt, context, "writer");
    try assert_true(rt, state, u.truthy(try u.get(rt, socket, "destroyed")) or (u.truthy(try u.sget(rt, state, socket, "kWriting")) and try running_of(rt, state, client) <= 1));
    _ = try u.call(rt, try u.call(rt, socket, "off", &.{ u.text(rt, "drain"), try u.get(rt, context, "onDrain") }), "off", &.{ u.text(rt, "error"), try u.get(rt, context, "onFinished") });
    var chained = try u.call(rt, body, "removeListener", &.{ u.text(rt, "data"), try u.get(rt, context, "onData") });
    chained = try u.call(rt, chained, "removeListener", &.{ u.text(rt, "end"), try u.get(rt, context, "onFinished") });
    _ = try u.call(rt, chained, "removeListener", &.{ u.text(rt, "close"), try u.get(rt, context, "onClose") });
    if (!u.truthy(failure)) {
        _ = u.call(rt, writer, "end", &.{}) catch {
            failure = u.take_exception(rt);
        };
    }
    _ = try u.call(rt, writer, "destroy", &.{failure});
    if (u.truthy(failure) and (!u.is_text(rt, try u.get(rt, failure, "code"), "UND_ERR_INFO") or !u.is_text(rt, try u.get(rt, failure, "message"), "reset"))) {
        try util.destroy(rt, state, body, failure);
    } else {
        try util.destroy(rt, state, body, undefined_value);
    }
    return undefined_value;
}

//
// async writeBlob(...): reads the Blob whole, then writes it after the head.
//
fn write_blob(rt: *Runtime, state: Value, write: WriteArguments, body: Value) Thrown!void {
    const frame = try u.make_frame(rt);
    const context = try write_context(rt, write);
    try u.put(rt, frame, "context", context);
    try u.put(rt, frame, "body", body);
    write_blob_start(rt, state, frame, write, body) catch {
        const failure = u.take_exception(rt);
        try blob_abort(rt, frame, failure);
    };
}

fn blob_abort(rt: *Runtime, frame: Value, failure: Value) Thrown!void {
    const context = try u.get(rt, frame, "context");
    call_abort(rt, try u.get(rt, context, "abort"), failure) catch {
        try u.async_throw(rt, frame);
        return;
    };
    try u.async_return(rt, frame, undefined_value);
}

fn write_blob_start(rt: *Runtime, state: Value, frame: Value, write: WriteArguments, body: Value) Thrown!void {
    if (!u.nullish(write.content_length) and !operators.strictly_equal(rt, write.content_length, try u.get(rt, body, "size"))) {
        return u.throw_value(rt, try errors.make(rt, state, "RequestContentLengthMismatchError", &.{}));
    }
    try u.await_value(rt, state, try u.call(rt, body, "arrayBuffer", &.{}), blob_read, blob_failed, frame);
}

fn blob_failed(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    try blob_abort(rt, u.context_of(call_info), argument(call_info, 0));
    return undefined_value;
}

fn blob_read(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const frame = u.context_of(call_info);
    blob_write(rt, state, frame, argument(call_info, 0)) catch {
        const failure = u.take_exception(rt);
        try blob_abort(rt, frame, failure);
        return undefined_value;
    };
    try u.async_return(rt, frame, undefined_value);
    return undefined_value;
}

fn blob_write(rt: *Runtime, state: Value, frame: Value, array_buffer: Value) Thrown!void {
    const context = try u.get(rt, frame, "context");
    const socket = try u.get(rt, context, "socket");
    const request = try u.get(rt, context, "request");
    const buffer = try u.call(rt, try u.held(rt, state, "Buffer"), "from", &.{array_buffer});
    _ = try u.call(rt, socket, "cork", &.{});
    _ = try write_text(rt, socket, try u.concat(rt, &.{ try u.get(rt, context, "header"), u.text(rt, "content-length: "), try u.get(rt, context, "contentLength"), u.text(rt, "\r\n\r\n") }));
    _ = try u.call(rt, socket, "write", &.{buffer});
    _ = try u.call(rt, socket, "uncork", &.{});
    _ = try u.call(rt, request, "onBodySent", &.{buffer});
    _ = try u.call(rt, request, "onRequestSent", &.{});
    if (!u.truthy(try u.get(rt, context, "expectsPayload")) and try u.get(rt, request, "reset") != false_value) try u.sput(rt, state, socket, "kReset", true_value);
    try call_resume(rt, state, try u.get(rt, context, "client"));
}

//
// async writeIterable(...): for await (const chunk of body), waiting for 'drain' when a
// write returns false. The frame keeps the iterator, whether it is a sync iterator whose
// values are awaited, and the drain callback.
//
fn write_iterable(rt: *Runtime, state: Value, write: WriteArguments, body: Value) Thrown!void {
    try assert_message(rt, state, !(value_module.is_number(write.content_length) and u.num(write.content_length) == 0) or try running_of(rt, state, write.client) == 0, "iterator body cannot be pipelined");
    const frame = try u.make_frame(rt);
    try u.put(rt, frame, "callback", null_value);
    try u.put(rt, frame, "socket", write.socket);
    const on_drain = u.closure(rt, iterable_on_drain, "onDrain", 0, state, frame);
    try u.put(rt, frame, "onDrain", on_drain);
    _ = try u.call(rt, try u.call(rt, write.socket, "on", &.{ u.text(rt, "close"), on_drain }), "on", &.{ u.text(rt, "drain"), on_drain });
    try u.put(rt, frame, "writer", try u.construct(rt, try u.held(rt, state, "AsyncWriter"), &.{try write_context(rt, write)}));
    iterable_open(rt, state, frame, body) catch {
        const failure = u.take_exception(rt);
        try iterable_catch(rt, state, frame, failure);
        return;
    };
    try iterable_next(rt, state, frame);
}

fn iterable_on_drain(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const frame = u.context_of(call_info);
    const callback = try u.get(rt, frame, "callback");
    if (u.truthy(callback)) {
        try u.put(rt, frame, "callback", null_value);
        _ = try u.invoke(rt, callback, undefined_value, &.{});
    }
    return undefined_value;
}

fn iterable_open(rt: *Runtime, state: Value, frame: Value, body: Value) Thrown!void {
    _ = state;
    const async_key = runtime_state.well_known_symbol(rt, .async_iterator);
    const method = try object.get_property(rt, try @import("../conversions.zig").to_object(rt, body), async_key);
    if (!u.nullish(method)) {
        try u.put(rt, frame, "iterator", try u.invoke(rt, method, body, &.{}));
        try u.put(rt, frame, "sync", false_value);
    } else {
        const sync_method = try object.get_property(rt, try @import("../conversions.zig").to_object(rt, body), runtime_state.well_known_symbol(rt, .iterator));
        try u.put(rt, frame, "iterator", try u.invoke(rt, sync_method, body, &.{}));
        try u.put(rt, frame, "sync", true_value);
    }
    const iterator = try u.get(rt, frame, "iterator");
    if (!value_module.is_object(iterator)) return @import("../errors.zig").throw_type_error(rt, "Result of the Symbol.asyncIterator method is not an object");
    try u.put(rt, frame, "next", try u.get(rt, iterator, "next"));
}

fn iterable_next(rt: *Runtime, state: Value, frame: Value) Thrown!void {
    const step = u.invoke(rt, try u.get(rt, frame, "next"), try u.get(rt, frame, "iterator"), &.{}) catch {
        const failure = u.take_exception(rt);
        try iterable_catch(rt, state, frame, failure);
        return;
    };
    if (u.truthy(try u.get(rt, frame, "sync"))) {
        try iterable_step(rt, state, frame, step);
    } else {
        try u.await_value(rt, state, step, iterable_stepped, iterable_rejected, frame);
    }
}

fn iterable_stepped(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    try iterable_step(rt, node_shared.state_of(call_info), u.context_of(call_info), argument(call_info, 0));
    return undefined_value;
}

fn iterable_rejected(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    try iterable_catch(rt, node_shared.state_of(call_info), u.context_of(call_info), argument(call_info, 0));
    return undefined_value;
}

fn iterable_step(rt: *Runtime, state: Value, frame: Value, step: Value) Thrown!void {
    if (!value_module.is_object(step)) {
        const failure = try u.construct_global(rt, "TypeError", &.{u.text(rt, "Iterator result is not an object")});
        try iterable_catch(rt, state, frame, failure);
        return;
    }
    const done = u.get(rt, step, "done") catch {
        try iterable_catch(rt, state, frame, u.take_exception(rt));
        return;
    };
    if (u.truthy(done)) {
        try iterable_finish(rt, state, frame);
        return;
    }
    const value = u.get(rt, step, "value") catch {
        try iterable_catch(rt, state, frame, u.take_exception(rt));
        return;
    };
    if (u.truthy(try u.get(rt, frame, "sync"))) {
        // CreateAsyncFromSyncIterator awaits each value.
        try u.await_value(rt, state, value, iterable_value, iterable_rejected, frame);
    } else {
        try iterable_chunk(rt, state, frame, value);
    }
}

fn iterable_value(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    try iterable_chunk(rt, node_shared.state_of(call_info), u.context_of(call_info), argument(call_info, 0));
    return undefined_value;
}

fn iterable_chunk(rt: *Runtime, state: Value, frame: Value, chunk: Value) Thrown!void {
    const wrote = iterable_write(rt, state, frame, chunk) catch {
        const failure = u.take_exception(rt);
        try iterable_close_then_catch(rt, state, frame, failure);
        return;
    };
    if (wrote) {
        try iterable_next(rt, state, frame);
        return;
    }
    const wait = iterable_wait_for_drain(rt, state, frame) catch {
        try iterable_close_then_catch(rt, state, frame, u.take_exception(rt));
        return;
    };
    try u.await_value(rt, state, wait, iterable_drained, iterable_drain_failed, frame);
}

fn iterable_write(rt: *Runtime, state: Value, frame: Value, chunk: Value) Thrown!bool {
    const socket = try u.get(rt, frame, "socket");
    const socket_failure = try u.sget(rt, state, socket, "kError");
    if (u.truthy(socket_failure)) return u.throw_value(rt, socket_failure);
    return u.truthy(try u.call(rt, try u.get(rt, frame, "writer"), "write", &.{chunk}));
}

fn iterable_wait_for_drain(rt: *Runtime, state: Value, frame: Value) Thrown!Value {
    return u.construct_global(rt, "Promise", &.{u.closure(rt, drain_executor, "", 2, state, frame)});
}

fn drain_executor(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const frame = u.context_of(call_info);
    try assert_true(rt, state, try u.get(rt, frame, "callback") == null_value);
    const socket_failure = try u.sget(rt, state, try u.get(rt, frame, "socket"), "kError");
    if (u.truthy(socket_failure)) {
        _ = try u.invoke(rt, argument(call_info, 1), undefined_value, &.{socket_failure});
    } else {
        try u.put(rt, frame, "callback", argument(call_info, 0));
    }
    return undefined_value;
}

fn iterable_drained(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    try iterable_next(rt, node_shared.state_of(call_info), u.context_of(call_info));
    return undefined_value;
}

fn iterable_drain_failed(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    try iterable_close_then_catch(rt, node_shared.state_of(call_info), u.context_of(call_info), argument(call_info, 0));
    return undefined_value;
}

//
// A throw inside the for await body closes the iterator (AsyncIteratorClose), awaiting
// its return() and keeping the original throw, before the catch block runs.
//
fn iterable_close_then_catch(rt: *Runtime, state: Value, frame: Value, failure: Value) Thrown!void {
    try u.put(rt, frame, "pendingError", failure);
    const iterator = try u.get(rt, frame, "iterator");
    const return_method = u.get(rt, iterator, "return") catch {
        _ = u.take_exception(rt);
        try iterable_catch(rt, state, frame, failure);
        return;
    };
    if (u.nullish(return_method)) {
        try iterable_catch(rt, state, frame, failure);
        return;
    }
    const result = u.invoke(rt, return_method, iterator, &.{}) catch {
        _ = u.take_exception(rt);
        try iterable_catch(rt, state, frame, failure);
        return;
    };
    if (u.truthy(try u.get(rt, frame, "sync"))) {
        try iterable_catch(rt, state, frame, failure);
        return;
    }
    try u.await_value(rt, state, result, iterable_closed, iterable_closed, frame);
}

fn iterable_closed(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const frame = u.context_of(call_info);
    try iterable_catch(rt, node_shared.state_of(call_info), frame, try u.get(rt, frame, "pendingError"));
    return undefined_value;
}

fn iterable_finish(rt: *Runtime, state: Value, frame: Value) Thrown!void {
    _ = u.call(rt, try u.get(rt, frame, "writer"), "end", &.{}) catch {
        try iterable_catch(rt, state, frame, u.take_exception(rt));
        return;
    };
    try iterable_finally(rt, frame);
    try u.async_return(rt, frame, undefined_value);
}

fn iterable_catch(rt: *Runtime, state: Value, frame: Value, failure: Value) Thrown!void {
    _ = state;
    _ = u.call(rt, try u.get(rt, frame, "writer"), "destroy", &.{failure}) catch {
        const thrown = u.take_exception(rt);
        try iterable_finally(rt, frame);
        promise_reject(rt, frame, thrown) catch {};
        return;
    };
    try iterable_finally(rt, frame);
    try u.async_return(rt, frame, undefined_value);
}

fn promise_reject(rt: *Runtime, frame: Value, reason: Value) Thrown!void {
    @import("../promise.zig").reject_promise(rt, try u.get(rt, frame, "promise"), reason);
}

fn iterable_finally(rt: *Runtime, frame: Value) Thrown!void {
    const socket = try u.get(rt, frame, "socket");
    const on_drain = try u.get(rt, frame, "onDrain");
    _ = try u.call(rt, try u.call(rt, socket, "off", &.{ u.text(rt, "close"), on_drain }), "off", &.{ u.text(rt, "drain"), on_drain });
}

// ---------------------------------------------------------------------------------------
// AsyncWriter

pub fn construct_async_writer(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    try node_shared.require_new(rt, call_info, "AsyncWriter");
    const prototype = try node_shared.prototype_from_new_target(rt, call_info, try u.get(rt, try u.held(rt, state, "AsyncWriter"), "prototype"));
    const self = object.create_object(rt, prototype);
    const given = argument(call_info, 0);
    const socket = try u.get(rt, given, "socket");
    try u.put(rt, self, "socket", socket);
    try u.put(rt, self, "request", try u.get(rt, given, "request"));
    try u.put(rt, self, "contentLength", try u.get(rt, given, "contentLength"));
    try u.put(rt, self, "client", try u.get(rt, given, "client"));
    try u.put(rt, self, "bytesWritten", u.number(0));
    try u.put(rt, self, "expectsPayload", try u.get(rt, given, "expectsPayload"));
    try u.put(rt, self, "header", try u.get(rt, given, "header"));
    try u.put(rt, self, "abort", try u.get(rt, given, "abort"));
    try u.put(rt, self, "lengthMismatch", false_value);
    try u.sput(rt, state, socket, "kWriting", true_value);
    return self;
}

fn writer_on_length_mismatch(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const self = call_info.this;
    try u.sput(rt, state, try u.get(rt, self, "socket"), "kReset", true_value);
    if (!u.truthy(try u.get(rt, self, "lengthMismatch"))) {
        try u.put(rt, self, "lengthMismatch", true_value);
        _ = try u.call(rt, try u.global(rt, "process"), "emitWarning", &.{try errors.make(rt, state, "RequestContentLengthMismatchError", &.{})});
    }
    return undefined_value;
}

fn refresh_headers_timeout(rt: *Runtime, state: Value, socket: Value) Thrown!void {
    const parser = try u.sget(rt, state, socket, "kParser");
    const timeout = try u.get(rt, parser, "timeout");
    if (u.truthy(timeout) and try timeout_type_of(rt, parser) == timeout_headers) try refresh_timeout(rt, timeout);
}

fn writer_write_method(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const self = call_info.this;
    var chunk = argument(call_info, 0);
    const socket = try u.get(rt, self, "socket");
    const request = try u.get(rt, self, "request");
    const content_length = try u.get(rt, self, "contentLength");
    const client = try u.get(rt, self, "client");
    const bytes_written = u.num(try u.get(rt, self, "bytesWritten"));
    const expects_payload = u.truthy(try u.get(rt, self, "expectsPayload"));
    const header = try u.get(rt, self, "header");
    const socket_failure = try u.sget(rt, state, socket, "kError");
    if (u.truthy(socket_failure)) return u.throw_value(rt, socket_failure);
    if (u.truthy(try u.get(rt, socket, "destroyed"))) return false_value;
    const buffer_class = try u.held(rt, state, "Buffer");
    var len = if (try operators.instance_of(rt, chunk, try u.global(rt, "Uint8Array")))
        u.num(try u.get(rt, chunk, "byteLength"))
    else
        u.num(try u.call(rt, buffer_class, "byteLength", &.{chunk}));
    if (len == 0) return true_value;
    if (content_length != null_value and bytes_written + len > u.num(content_length)) {
        if (u.truthy(try u.sget(rt, state, client, "kStrictContentLength"))) {
            return u.throw_value(rt, try errors.make(rt, state, "RequestContentLengthMismatchError", &.{}));
        }
        _ = try u.call(rt, self, "onLengthMismatch", &.{});
        const remaining = u.num(content_length) - bytes_written;
        if (remaining == 0) return true_value;
        const source = if (value_module.is_string(chunk)) try u.call(rt, buffer_class, "from", &.{chunk}) else chunk;
        chunk = try u.call(rt, source, "subarray", &.{ u.number(0), u.number(remaining) });
        len = remaining;
    }
    _ = try u.call(rt, socket, "cork", &.{});
    if (bytes_written == 0) {
        if (!expects_payload and try u.get(rt, request, "reset") != false_value) try u.sput(rt, state, socket, "kReset", true_value);
        if (content_length == null_value) {
            _ = try write_text(rt, socket, try u.concat(rt, &.{ header, u.text(rt, "transfer-encoding: chunked\r\n") }));
        } else {
            _ = try write_text(rt, socket, try u.concat(rt, &.{ header, u.text(rt, "content-length: "), content_length, u.text(rt, "\r\n\r\n") }));
        }
    }
    if (content_length == null_value) {
        _ = try write_text(rt, socket, try u.concat(rt, &.{ u.text(rt, "\r\n"), try u.call(rt, u.number(len), "toString", &.{u.number(16)}), u.text(rt, "\r\n") }));
    }
    try u.put(rt, self, "bytesWritten", u.number(u.num(try u.get(rt, self, "bytesWritten")) + len));
    const ret = try u.call(rt, socket, "write", &.{chunk});
    _ = try u.call(rt, socket, "uncork", &.{});
    _ = try u.call(rt, request, "onBodySent", &.{chunk});
    if (!u.truthy(ret)) try refresh_headers_timeout(rt, state, socket);
    return ret;
}

fn writer_end_method(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const self = call_info.this;
    const socket = try u.get(rt, self, "socket");
    const content_length = try u.get(rt, self, "contentLength");
    const client = try u.get(rt, self, "client");
    const bytes_written = u.num(try u.get(rt, self, "bytesWritten"));
    const expects_payload = u.truthy(try u.get(rt, self, "expectsPayload"));
    const header = try u.get(rt, self, "header");
    _ = try u.call(rt, try u.get(rt, self, "request"), "onRequestSent", &.{});
    try u.sput(rt, state, socket, "kWriting", false_value);
    const socket_failure = try u.sget(rt, state, socket, "kError");
    if (u.truthy(socket_failure)) return u.throw_value(rt, socket_failure);
    if (u.truthy(try u.get(rt, socket, "destroyed"))) return undefined_value;
    if (bytes_written == 0) {
        if (expects_payload) {
            _ = try write_text(rt, socket, try u.concat(rt, &.{ header, u.text(rt, "content-length: 0\r\n\r\n") }));
        } else {
            _ = try write_text(rt, socket, try u.concat(rt, &.{ header, u.text(rt, "\r\n") }));
        }
    } else if (content_length == null_value) {
        _ = try write_text(rt, socket, u.text(rt, "\r\n0\r\n\r\n"));
    }
    if (content_length != null_value and bytes_written != u.num(content_length)) {
        if (u.truthy(try u.sget(rt, state, client, "kStrictContentLength"))) {
            return u.throw_value(rt, try errors.make(rt, state, "RequestContentLengthMismatchError", &.{}));
        }
        _ = try u.call(rt, self, "onLengthMismatch", &.{});
    }
    try refresh_headers_timeout(rt, state, socket);
    try call_resume(rt, state, client);
    return undefined_value;
}

fn writer_destroy_method(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const self = call_info.this;
    const failure = argument(call_info, 0);
    try u.sput(rt, state, try u.get(rt, self, "socket"), "kWriting", false_value);
    if (u.truthy(failure)) {
        try assert_message(rt, state, try running_of(rt, state, try u.get(rt, self, "client")) <= 1, "pipeline should only contain this request");
        try call_abort(rt, try u.get(rt, self, "abort"), failure);
    }
    return undefined_value;
}

test {
    _ = std;
}
