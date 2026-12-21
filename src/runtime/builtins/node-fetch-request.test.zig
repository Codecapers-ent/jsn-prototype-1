//
// Tests node-fetch-request.zig through the NativeModules harness of node-modules.test.zig,
// which evaluates node:internal/globals/fetch with its real dependencies: Request's
// constructor steps and their errors, its getters, clone, its body, the signal that
// follows another, the internal helpers fetch uses and inspect. Each expected value is
// what node v26.15.0 gives for the same program.
//

const std = @import("std");
const define = @import("define.zig");
const event_loop = @import("../event-loop.zig");
const function = @import("../function.zig");
const node_modules_test = @import("node-modules.test.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const promise = @import("../promise.zig");
const request_module = @import("node-fetch-request.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;
const null_value = value_module.null_value;

fn text(rt: *Runtime, bytes: []const u8) Value {
    return string.string_from_latin1(rt, bytes);
}

fn number(value: f64) Value {
    return value_module.from_number(value);
}

fn property(rt: *Runtime, target: Value, name: []const u8) !Value {
    return object.get_property(rt, target, define.key_of(rt, name));
}

fn call(rt: *Runtime, target: Value, name: []const u8, arguments: []const Value) !Value {
    return function.call(rt, try property(rt, target, name), target, arguments);
}

fn expect_text(rt: *Runtime, value: Value, expected: []const u8) !void {
    if (!value_module.is_string(value) or !string.equals_latin1(rt, value, expected)) {
        return error.TestUnexpectedResult;
    }
}

fn take_message(rt: *Runtime) !Value {
    const thrown = rt.pending_exception;
    rt.pending_exception = undefined_value;
    return property(rt, thrown, "message");
}

//
// Runs the event loop and gives the promise's fulfilled value, failing on a rejection.
//

//
// Runs the event loop and gives the promise's fulfilled value, failing on a rejection.
//
fn settle(rt: *Runtime, value: Value) !Value {
    try testing.expectEqual(event_loop.Outcome.completed, event_loop.run_event_loop(rt));
    const record = promise.promise_of(value);
    try testing.expectEqual(object_layout.promise_state.fulfilled, record.state);
    return record.result;
}

fn options_of(rt: *Runtime, pairs: []const struct { []const u8, Value }) !Value {
    const made = object.create_plain_object(rt);
    for (pairs) |pair| try node_shared.set_property(rt, made, pair[0], pair[1]);
    return made;
}

fn construct(rt: *Runtime, class_name: []const u8, arguments: []const Value) !Value {
    const class = try node_shared.read_global(rt, class_name);
    return function.construct(rt, class, arguments, class);
}

//
// Constructs a Request that must throw, and checks the error's message.
//
fn expect_refused(rt: *Runtime, arguments: []const Value, expected: []const u8) !void {
    try testing.expectError(error.Thrown, construct(rt, "Request", arguments));
    try expect_text(rt, try take_message(rt), expected);
}

fn init_with(rt: *Runtime, name: []const u8, value: Value) !Value {
    return options_of(rt, &.{.{ name, value }});
}

//
// A ReadableStream holding the bytes of "st", then closed.
//
fn byte_stream(rt: *Runtime) !Value {
    const source = object.create_plain_object(rt);
    try node_shared.set_property(rt, source, "start", define.create_function(rt, start_stream, text(rt, "start"), 1));
    return construct(rt, "ReadableStream", &.{source});
}

fn start_stream(rt: *Runtime, native: *const define.NativeCall) runtime_state.Thrown!Value {
    const controller = define.argument(native, 0);
    const encoder_class = try node_shared.read_global(rt, "TextEncoder");
    const encoder = try function.construct(rt, encoder_class, &.{}, encoder_class);
    const bytes = try node_shared.call_method(rt, encoder, "encode", &.{text(rt, "st")});
    _ = try node_shared.call_method(rt, controller, "enqueue", &.{bytes});
    _ = try node_shared.call_method(rt, controller, "close", &.{});
    return undefined_value;
}

test "Request's defaults and getters" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const request = try construct(rt, "Request", &.{text(rt, "http://example.com/a?b#c")});
    try expect_text(rt, try property(rt, request, "method"), "GET");
    try expect_text(rt, try property(rt, request, "url"), "http://example.com/a?b#c");
    try expect_text(rt, try property(rt, request, "destination"), "");
    try expect_text(rt, try property(rt, request, "referrer"), "about:client");
    try expect_text(rt, try property(rt, request, "referrerPolicy"), "");
    try expect_text(rt, try property(rt, request, "mode"), "cors");
    try expect_text(rt, try property(rt, request, "credentials"), "same-origin");
    try expect_text(rt, try property(rt, request, "cache"), "default");
    try expect_text(rt, try property(rt, request, "redirect"), "follow");
    try expect_text(rt, try property(rt, request, "integrity"), "");
    try testing.expectEqual(value_module.false_value, try property(rt, request, "keepalive"));
    try testing.expectEqual(value_module.false_value, try property(rt, request, "isReloadNavigation"));
    try testing.expectEqual(value_module.false_value, try property(rt, request, "isHistoryNavigation"));
    try expect_text(rt, try property(rt, request, "duplex"), "half");
    try testing.expectEqual(null_value, try property(rt, request, "body"));
    try testing.expectEqual(value_module.false_value, try property(rt, request, "bodyUsed"));
    try testing.expectEqual(value_module.false_value, try property(rt, try property(rt, request, "signal"), "aborted"));
    const headers_class = try node_shared.read_global(rt, "Headers");
    try testing.expectEqual(try property(rt, headers_class, "prototype"), try object.get_prototype_of(rt, try property(rt, request, "headers")));
    const class = try node_shared.read_global(rt, "Request");
    try testing.expectEqual(number(1), try property(rt, class, "length"));
    try testing.expect(modules.export_of("node:internal/globals/fetch", "Request") == class);
    // The getters brand check.
    const getter = try node_shared.call_method(rt, try node_shared.read_global(rt, "Object"), "getOwnPropertyDescriptor", &.{ try property(rt, class, "prototype"), text(rt, "method") });
    try testing.expectError(error.Thrown, function.call(rt, try property(rt, getter, "get"), object.create_plain_object(rt), &.{}));
    try expect_text(rt, try take_message(rt), "Illegal invocation");
    // The prototype's `attribute`, which undici's defineProperties makes.
    const descriptor = try node_shared.call_method(rt, try node_shared.read_global(rt, "Object"), "getOwnPropertyDescriptor", &.{ try property(rt, class, "prototype"), text(rt, "attribute") });
    try testing.expectEqual(value_module.true_value, try property(rt, descriptor, "enumerable"));
    try testing.expectEqual(value_module.false_value, try property(rt, descriptor, "writable"));
    // getRequestState gives undefined for a value that is not a Request.
    try testing.expectEqual(undefined_value, try request_module.get_request_state(rt, node_shared.make_state(rt), number(1)));
}

test "Request's constructor refusals" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const url = text(rt, "http://a");
    try expect_refused(rt, &.{}, "Request constructor: 1 argument required, but 0 found.");
    const class = try node_shared.read_global(rt, "Request");
    try testing.expectError(error.Thrown, function.call(rt, class, undefined_value, &.{url}));
    try expect_text(rt, try take_message(rt), "Class constructor Request cannot be invoked without 'new'");
    try expect_refused(rt, &.{text(rt, "nope")}, "Failed to parse URL from nope");
    try expect_refused(rt, &.{text(rt, "http://u:p@a/")}, "Request cannot be constructed from a URL that includes credentials: http://u:p@a/");
    try expect_refused(rt, &.{ url, number(5) }, "undefined: Expected 5 to be one of: Null, Undefined, Object.");
    try expect_refused(rt, &.{ url, try init_with(rt, "window", number(1)) }, "'window' option 'client' must be null");
    try expect_refused(rt, &.{ url, try init_with(rt, "mode", text(rt, "navigate")) }, "Request constructor: invalid request mode navigate.");
    try expect_refused(rt, &.{ url, try init_with(rt, "mode", text(rt, "bad")) }, "undefined: bad is not an accepted type. Expected one of navigate, same-origin, no-cors, cors.");
    try expect_refused(rt, &.{ url, try init_with(rt, "cache", text(rt, "only-if-cached")) }, "'only-if-cached' can be set only with 'same-origin' mode");
    try expect_refused(rt, &.{ url, try init_with(rt, "method", text(rt, "a b")) }, "'a b' is not a valid HTTP method.");
    try expect_refused(rt, &.{ url, try init_with(rt, "method", text(rt, "connect")) }, "'connect' HTTP method is unsupported.");
    try expect_refused(rt, &.{ url, try options_of(rt, &.{ .{ "method", text(rt, "GET") }, .{ "body", text(rt, "x") } }) }, "Request with GET/HEAD method cannot have body.");
    try expect_refused(rt, &.{ url, try init_with(rt, "referrer", text(rt, "::")) }, "Referrer \"::\" is not a valid URL.");
    try expect_refused(rt, &.{ url, try options_of(rt, &.{ .{ "mode", text(rt, "no-cors") }, .{ "method", text(rt, "PUT") } }) }, "'PUT is unsupported in no-cors mode.");
    try expect_refused(rt, &.{ url, try init_with(rt, "signal", number(5)) }, "RequestInit: Expected signal (\"5\") to be an instance of AbortSignal.");
    try expect_refused(rt, &.{ url, try options_of(rt, &.{ .{ "method", text(rt, "POST") }, .{ "body", try byte_stream(rt) } }) }, "RequestInit: duplex option is required when sending a body.");
    try expect_refused(rt, &.{ url, try options_of(rt, &.{ .{ "method", text(rt, "POST") }, .{ "body", try byte_stream(rt) }, .{ "duplex", text(rt, "half") }, .{ "mode", text(rt, "no-cors") } }) }, "If request is made from ReadableStream, mode should be \"same-origin\" or \"cors\"");
}

test "Request's init members, methods and referrers" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const url = text(rt, "http://a");
    const windowless = try construct(rt, "Request", &.{ url, try init_with(rt, "window", null_value) });
    try expect_text(rt, try property(rt, windowless, "mode"), "cors");
    const cached = try construct(rt, "Request", &.{ url, try options_of(rt, &.{ .{ "cache", text(rt, "only-if-cached") }, .{ "mode", text(rt, "same-origin") } }) });
    try expect_text(rt, try property(rt, cached, "cache"), "only-if-cached");
    const methods = [_]struct { []const u8, []const u8 }{ .{ "post", "POST" }, .{ "Delete", "DELETE" }, .{ "custom", "custom" }, .{ "query", "QUERY" }, .{ "PATCH", "PATCH" } };
    for (methods) |pair| {
        const made = try construct(rt, "Request", &.{ url, try init_with(rt, "method", text(rt, pair[0])) });
        try expect_text(rt, try property(rt, made, "method"), pair[1]);
    }
    const headers_init = try options_of(rt, &.{.{ "X-A", text(rt, "1") }});
    const init = try options_of(rt, &.{
        .{ "method", text(rt, "POST") },          .{ "body", text(rt, "hi") },              .{ "headers", headers_init },
        .{ "referrer", text(rt, "") },             .{ "referrerPolicy", text(rt, "origin") }, .{ "credentials", text(rt, "omit") },
        .{ "redirect", text(rt, "manual") },       .{ "integrity", text(rt, "sha") },         .{ "keepalive", value_module.true_value },
        .{ "priority", text(rt, "high") },         .{ "dispatcher", undefined_value },
    });
    const posted = try construct(rt, "Request", &.{ url, init });
    const posted_headers = try property(rt, posted, "headers");
    try expect_text(rt, try call(rt, posted_headers, "get", &.{text(rt, "content-type")}), "text/plain;charset=UTF-8");
    try expect_text(rt, try call(rt, posted_headers, "get", &.{text(rt, "x-a")}), "1");
    try expect_text(rt, try property(rt, posted, "referrer"), "");
    try expect_text(rt, try property(rt, posted, "referrerPolicy"), "origin");
    try expect_text(rt, try property(rt, posted, "credentials"), "omit");
    try expect_text(rt, try property(rt, posted, "redirect"), "manual");
    try expect_text(rt, try property(rt, posted, "integrity"), "sha");
    try testing.expectEqual(value_module.true_value, try property(rt, posted, "keepalive"));
    const other = try construct(rt, "Request", &.{ url, try init_with(rt, "referrer", text(rt, "http://other/x")) });
    try expect_text(rt, try property(rt, other, "referrer"), "http://other/x");
    const about = try construct(rt, "Request", &.{ url, try init_with(rt, "referrer", text(rt, "about:client")) });
    try expect_text(rt, try property(rt, about, "referrer"), "about:client");
    const no_cors = try construct(rt, "Request", &.{ url, try init_with(rt, "mode", text(rt, "no-cors")) });
    try expect_text(rt, try property(rt, no_cors, "mode"), "no-cors");
    const from_headers = try construct(rt, "Request", &.{ url, try init_with(rt, "headers", try construct(rt, "Headers", &.{try options_of(rt, &.{.{ "a", text(rt, "1") }})})) });
    try expect_text(rt, try call(rt, try property(rt, from_headers, "headers"), "get", &.{text(rt, "a")}), "1");
    // An init on a Request input copies the input's headers into the new list.
    const keyed = try construct(rt, "Request", &.{ url, try init_with(rt, "headers", try options_of(rt, &.{.{ "x-k", text(rt, "v") }})) });
    const kept = try construct(rt, "Request", &.{ keyed, try init_with(rt, "cache", text(rt, "no-store")) });
    try expect_text(rt, try call(rt, try property(rt, kept, "headers"), "get", &.{text(rt, "x-k")}), "v");
    try expect_text(rt, try property(rt, kept, "cache"), "no-store");
    // Setting patch warns once, through process.emitWarning.
    _ = try construct(rt, "Request", &.{ url, try init_with(rt, "method", text(rt, "patch")) });
    _ = try construct(rt, "Request", &.{ url, try init_with(rt, "method", text(rt, "patch")) });
}

test "Request's body, clone and a Request input" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const url = text(rt, "http://a");
    const posted = try construct(rt, "Request", &.{ url, try options_of(rt, &.{ .{ "method", text(rt, "POST") }, .{ "body", text(rt, "hi") } }) });
    const copied = try construct(rt, "Request", &.{posted});
    try expect_text(rt, try property(rt, copied, "method"), "POST");
    try expect_text(rt, try property(rt, copied, "url"), "http://a/");
    try testing.expectEqual(value_module.true_value, try property(rt, posted, "bodyUsed"));
    try expect_text(rt, try settle(rt, try call(rt, copied, "text", &.{})), "hi");
    try testing.expectEqual(value_module.true_value, try property(rt, copied, "bodyUsed"));
    try expect_refused(rt, &.{posted}, "Cannot construct a Request with a Request object that has already been used.");
    try testing.expectError(error.Thrown, call(rt, posted, "clone", &.{}));
    try expect_text(rt, try take_message(rt), "unusable");
    const put = try construct(rt, "Request", &.{ url, try options_of(rt, &.{ .{ "method", text(rt, "PUT") }, .{ "body", text(rt, "zz") } }) });
    const cloned = try call(rt, put, "clone", &.{});
    try expect_text(rt, try property(rt, cloned, "method"), "PUT");
    try expect_text(rt, try settle(rt, try call(rt, cloned, "text", &.{})), "zz");
    try expect_text(rt, try settle(rt, try call(rt, put, "text", &.{})), "zz");
    const streamed = try construct(rt, "Request", &.{ url, try options_of(rt, &.{ .{ "method", text(rt, "POST") }, .{ "body", try byte_stream(rt) }, .{ "duplex", text(rt, "half") } }) });
    try testing.expect(value_module.is_object(try property(rt, streamed, "body")));
    try expect_text(rt, try settle(rt, try call(rt, streamed, "text", &.{})), "st");
    // A body getter on a Request with no body.
    const plain = try construct(rt, "Request", &.{url});
    try expect_text(rt, try settle(rt, try call(rt, plain, "text", &.{})), "");
    const inspected = try node_shared.call_method(rt, try node_shared.read_global(rt, "Object"), "keys", &.{plain});
    try testing.expectEqual(number(0), try property(rt, inspected, "length"));
}

test "Request's signal follows the given one" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const url = text(rt, "http://a");
    const controller = try construct(rt, "AbortController", &.{});
    const signal = try property(rt, controller, "signal");
    const first = try construct(rt, "Request", &.{ url, try init_with(rt, "signal", signal) });
    const second = try construct(rt, "Request", &.{ url, try init_with(rt, "signal", signal) });
    const third = try construct(rt, "Request", &.{ url, try init_with(rt, "signal", signal) });
    const cloned = try call(rt, first, "clone", &.{});
    // Removing one follower leaves the rest following.
    const state = define.slots_of(try node_shared.read_global(rt, "Request"))[0];
    try request_module.remove_request_abort_listener(rt, state, third);
    try request_module.remove_request_abort_listener(rt, state, third);
    _ = try call(rt, controller, "abort", &.{text(rt, "why")});
    const first_signal = try property(rt, first, "signal");
    try testing.expectEqual(value_module.true_value, try property(rt, first_signal, "aborted"));
    try expect_text(rt, try property(rt, first_signal, "reason"), "why");
    try testing.expectEqual(value_module.true_value, try property(rt, try property(rt, second, "signal"), "aborted"));
    try testing.expectEqual(value_module.true_value, try property(rt, try property(rt, cloned, "signal"), "aborted"));
    try testing.expectEqual(value_module.false_value, try property(rt, try property(rt, third, "signal"), "aborted"));
    // An aborted signal gives an aborted one at once.
    const early = try construct(rt, "AbortController", &.{});
    _ = try call(rt, early, "abort", &.{text(rt, "pre")});
    const aborted = try construct(rt, "Request", &.{ url, try init_with(rt, "signal", try property(rt, early, "signal")) });
    try expect_text(rt, try property(rt, try property(rt, aborted, "signal"), "reason"), "pre");
    const nulled = try construct(rt, "Request", &.{ url, try init_with(rt, "signal", null_value) });
    try testing.expectEqual(value_module.false_value, try property(rt, try property(rt, nulled, "signal"), "aborted"));
    // A single follower removed stops the source's listener.
    const lone_controller = try construct(rt, "AbortController", &.{});
    const lone = try construct(rt, "Request", &.{ url, try init_with(rt, "signal", try property(rt, lone_controller, "signal")) });
    try request_module.remove_request_abort_listener(rt, state, lone);
    _ = try call(rt, lone_controller, "abort", &.{});
    try testing.expectEqual(value_module.false_value, try property(rt, try property(rt, lone, "signal"), "aborted"));
}

test "Request's inspect, settings object and same origin" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const request = try construct(rt, "Request", &.{text(rt, "http://a/")});
    const util = modules.export_of("node:util", "inspect");
    const shown = try function.call(rt, util, undefined_value, &.{ request, try init_with(rt, "colors", value_module.false_value) });
    const units = string.units_of(rt, shown);
    try testing.expect(string.units_length(units) > 20);
    const state = define.slots_of(try node_shared.read_global(rt, "Request"))[0];
    const settings = try node_shared.state_get(rt, state, "settingsObject");
    try testing.expectEqual(undefined_value, try property(rt, settings, "baseUrl"));
    try testing.expectEqual(undefined_value, try property(rt, settings, "origin"));
    const one = try construct(rt, "URL", &.{text(rt, "http://a:1/x")});
    const two = try construct(rt, "URL", &.{text(rt, "http://a:1/y")});
    const three = try construct(rt, "URL", &.{text(rt, "http://b/")});
    try testing.expect(try request_module.same_origin(rt, one, two));
    try testing.expect(!try request_module.same_origin(rt, one, three));
    const opaque_one = try options_of(rt, &.{.{ "origin", text(rt, "null") }});
    try testing.expect(try request_module.same_origin(rt, opaque_one, opaque_one));
    // fromInnerRequest and cloneRequest, as fetch uses them.
    const record = try request_module.record_of(rt, state, request);
    const inner = try property(rt, record, "state");
    const cloned = try request_module.clone_request(rt, state, inner);
    const made = try request_module.from_inner_request(rt, state, cloned, undefined_value, try property(rt, request, "signal"), text(rt, "immutable"));
    try expect_text(rt, try property(rt, made, "url"), "http://a/");
    try testing.expectError(error.Thrown, call(rt, try property(rt, made, "headers"), "set", &.{ text(rt, "a"), text(rt, "b") }));
    try expect_text(rt, try take_message(rt), "immutable");
}
