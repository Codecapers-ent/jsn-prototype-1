//
// Tests node-fetch-response.zig and node-fetch-body.zig through the NativeModules harness of
// node-modules.test.zig, which evaluates node:internal/globals/fetch with its real
// dependencies: Response's constructor, statics, getters, clone and errors, every body
// conversion over each kind of body, the filtered responses and network errors, and the
// multipart/form-data round trip through node-fetch-formdata-parser.zig.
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
const response_module = @import("node-fetch-response.zig");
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
fn settle(rt: *Runtime, value: Value) !Value {
    try testing.expectEqual(event_loop.Outcome.completed, event_loop.run_event_loop(rt));
    const record = promise.promise_of(value);
    try testing.expectEqual(object_layout.promise_state.fulfilled, record.state);
    return record.result;
}

//
// Runs the event loop and gives the promise's rejection reason, failing on a fulfilment.
//
fn settle_rejected(rt: *Runtime, value: Value) !Value {
    const noop = define.create_function(rt, ignore, text(rt, "noop"), 1);
    _ = try call(rt, value, "then", &.{ undefined_value, noop });
    const record = promise.promise_of(value);
    try testing.expectEqual(event_loop.Outcome.completed, event_loop.run_event_loop(rt));
    try testing.expectEqual(object_layout.promise_state.rejected, record.state);
    return record.result;
}

fn ignore(rt: *Runtime, native: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = rt;
    _ = native;
    return undefined_value;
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

test "Response's constructor, getters and text body" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const headers_init = try options_of(rt, &.{.{ "X-A", text(rt, "1") }});
    const init = try options_of(rt, &.{ .{ "status", number(201) }, .{ "statusText", text(rt, "Made") }, .{ "headers", headers_init } });
    const response = try construct(rt, "Response", &.{ text(rt, "hello"), init });
    try testing.expectEqual(number(201), try property(rt, response, "status"));
    try expect_text(rt, try property(rt, response, "statusText"), "Made");
    try testing.expectEqual(value_module.true_value, try property(rt, response, "ok"));
    try expect_text(rt, try property(rt, response, "type"), "default");
    try expect_text(rt, try property(rt, response, "url"), "");
    try testing.expectEqual(value_module.false_value, try property(rt, response, "redirected"));
    try testing.expectEqual(value_module.false_value, try property(rt, response, "bodyUsed"));
    const headers = try property(rt, response, "headers");
    try expect_text(rt, try call(rt, headers, "get", &.{text(rt, "content-type")}), "text/plain;charset=UTF-8");
    try expect_text(rt, try settle(rt, try call(rt, response, "text", &.{})), "hello");
    try testing.expectEqual(value_module.true_value, try property(rt, response, "bodyUsed"));
    const again = try settle_rejected(rt, try call(rt, response, "text", &.{}));
    try expect_text(rt, try property(rt, again, "message"), "Body is unusable: Body has already been read");
    try testing.expectError(error.Thrown, call(rt, response, "clone", &.{}));
    try expect_text(rt, try take_message(rt), "Response.clone: Body has already been consumed.");

    // A null body reads as empty, and its body getter gives null.
    const empty = try construct(rt, "Response", &.{null_value});
    try testing.expectEqual(null_value, try property(rt, empty, "body"));
    try expect_text(rt, try settle(rt, try call(rt, empty, "text", &.{})), "");
    const bytes_result = try settle(rt, try call(rt, try construct(rt, "Response", &.{}), "bytes", &.{}));
    try testing.expectEqual(number(0), try property(rt, bytes_result, "length"));
}

test "every body kind and conversion" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    // Bytes, read back as an ArrayBuffer.
    const values = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, values, number(104));
    _ = try node_shared.array_push(rt, values, number(105));
    const bytes = try construct(rt, "Uint8Array", &.{values});
    const from_bytes = try construct(rt, "Response", &.{bytes});
    const buffer = try settle(rt, try call(rt, from_bytes, "arrayBuffer", &.{}));
    try testing.expectEqual(number(2), try property(rt, buffer, "byteLength"));
    // A DataView over an ArrayBuffer, read as bytes.
    const view = try construct(rt, "DataView", &.{try property(rt, bytes, "buffer")});
    const view_bytes = try settle(rt, try call(rt, try construct(rt, "Response", &.{view}), "bytes", &.{}));
    try testing.expectEqual(number(2), try property(rt, view_bytes, "length"));
    // A Blob keeps its type, and blob() gives the Content-Type back.
    const parts = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, parts, text(rt, "blob!"));
    const blob = try construct(rt, "Blob", &.{ parts, try options_of(rt, &.{.{ "type", text(rt, "text/x;a=\"b c\"") }}) });
    const from_blob = try construct(rt, "Response", &.{blob});
    const read_blob = try settle(rt, try call(rt, from_blob, "blob", &.{}));
    try testing.expectEqual(number(5), try property(rt, read_blob, "size"));
    try expect_text(rt, try property(rt, read_blob, "type"), "text/x;a=\"b c\"");
    // URLSearchParams, read back as text and as FormData.
    const params = try construct(rt, "URLSearchParams", &.{text(rt, "a=1&b=2")});
    const from_params = try construct(rt, "Response", &.{params});
    const form = try settle(rt, try call(rt, from_params, "formData", &.{}));
    try expect_text(rt, try call(rt, form, "get", &.{text(rt, "b")}), "2");
    // JSON, with a byte order mark the text conversion drops.
    const with_bom = string.string_from_utf16(rt, &[_]u16{ 0xfeff, '{', '"', 'k', '"', ':', '4', '}' });
    const json = try settle(rt, try call(rt, try construct(rt, "Response", &.{with_bom}), "json", &.{}));
    try testing.expectEqual(number(4), try property(rt, json, "k"));
    const plain = try settle(rt, try call(rt, try construct(rt, "Response", &.{text(rt, "{\"k\":3}")}), "json", &.{}));
    try testing.expectEqual(number(3), try property(rt, plain, "k"));
    // Text that is not JSON rejects with a SyntaxError; text/plain is not form data.
    const bad_json = try settle_rejected(rt, try call(rt, try construct(rt, "Response", &.{text(rt, "{bad")}), "json", &.{}));
    try expect_text(rt, try property(rt, try property(rt, bad_json, "constructor"), "name"), "SyntaxError");
    const not_form = try settle_rejected(rt, try call(rt, try construct(rt, "Response", &.{text(rt, "x")}), "formData", &.{}));
    try expect_text(rt, try property(rt, not_form, "message"), "Content-Type was not one of \"multipart/form-data\" or \"application/x-www-form-urlencoded\".");
    // textStream gives a decoded stream, an empty one for no body.
    const stream = try call(rt, try construct(rt, "Response", &.{text(rt, "s")}), "textStream", &.{});
    const reader = try call(rt, stream, "getReader", &.{});
    const first = try settle(rt, try call(rt, reader, "read", &.{}));
    try expect_text(rt, try property(rt, first, "value"), "s");
    const empty_stream = try call(rt, try construct(rt, "Response", &.{}), "textStream", &.{});
    const empty_read = try settle(rt, try call(rt, try call(rt, empty_stream, "getReader", &.{}), "read", &.{}));
    try testing.expectEqual(value_module.true_value, try property(rt, empty_read, "done"));
    // A body read from a ReadableStream the caller made.
    const source = try construct(rt, "Response", &.{text(rt, "streamed")});
    const piped = try construct(rt, "Response", &.{try property(rt, source, "body")});
    try expect_text(rt, try settle(rt, try call(rt, piped, "text", &.{})), "streamed");
}

test "FormData bodies round trip through the multipart parser" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const form = try construct(rt, "FormData", &.{});
    _ = try call(rt, form, "append", &.{ text(rt, "f\"x"), text(rt, "v\r\nw\rz\n") });
    const parts = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, parts, text(rt, "data"));
    _ = try call(rt, form, "append", &.{ text(rt, "file"), try construct(rt, "Blob", &.{ parts, try options_of(rt, &.{.{ "type", text(rt, "text/plain") }}) }), text(rt, "a.txt") });
    _ = try call(rt, form, "append", &.{ text(rt, "untyped"), try construct(rt, "Blob", &.{parts}) });
    const response = try construct(rt, "Response", &.{form});
    const content_type = try call(rt, try property(rt, response, "headers"), "get", &.{text(rt, "content-type")});
    const buffer = try settle(rt, try call(rt, response, "arrayBuffer", &.{}));
    const echo = try construct(rt, "Response", &.{ buffer, try options_of(rt, &.{.{ "headers", try options_of(rt, &.{.{ "content-type", content_type }}) }}) });
    const back = try settle(rt, try call(rt, echo, "formData", &.{}));
    try expect_text(rt, try call(rt, back, "get", &.{text(rt, "f\"x")}), "v\r\nw\r\nz\r\n");
    const file = try call(rt, back, "get", &.{text(rt, "file")});
    try expect_text(rt, try property(rt, file, "name"), "a.txt");
    try expect_text(rt, try property(rt, file, "type"), "text/plain");
    const untyped = try call(rt, back, "get", &.{text(rt, "untyped")});
    try expect_text(rt, try property(rt, untyped, "type"), "application/octet-stream");

    // A multipart body that breaks the grammar fails with the cause named.
    const broken_headers = try options_of(rt, &.{.{ "content-type", text(rt, "multipart/form-data; boundary=zzzzzzzzzzzzzzzzzzzzzzzzzzzz") }});
    const cases = [_]struct { body: []const u8, cause: []const u8 }{
        .{ .body = "nothing here", .cause = "no boundary found in multipart body" },
        .{ .body = "--zzzzzzzzzzzzzzzzzzzzzzzzzzzzXX", .cause = "expected CRLF" },
        .{ .body = "--zzzzzzzzzzzzzzzzzzzzzzzzzzzz\r\nContent-Type: a\r\n\r\nbody\r\n--zzzzzzzzzzzzzzzzzzzzzzzzzzzz--", .cause = "header name is null" },
        .{ .body = "--zzzzzzzzzzzzzzzzzzzzzzzzzzzz\r\nContent-Disposition: inline\r\n", .cause = "expected form-data for content-disposition header" },
        .{ .body = "--zzzzzzzzzzzzzzzzzzzzzzzzzzzz\r\nBad Name: x\r\n", .cause = "header name does not match the field-name token production" },
        .{ .body = "--zzzzzzzzzzzzzzzzzzzzzzzzzzzz\r\nContent-Disposition: form-data; name=\"a\r\n", .cause = "Closing quote not found" },
        .{ .body = "--zzzzzzzzzzzzzzzzzzzzzzzzzzzz\r\nContent-Disposition: form-data; name*=latin1'en'x\r\n", .cause = "unknown charset, expected utf-8" },
        .{ .body = "--zzzzzzzzzzzzzzzzzzzzzzzzzzzz\r\nContent-Disposition: form-data; name=\"a\"\r\n\r\nno end", .cause = "expected boundary after body" },
    };
    for (cases) |case| {
        const failing = try construct(rt, "Response", &.{ text(rt, case.body), try options_of(rt, &.{.{ "headers", broken_headers }}) });
        const reason = try settle_rejected(rt, try call(rt, failing, "formData", &.{}));
        try expect_text(rt, try property(rt, reason, "message"), "Failed to parse body as FormData.");
        try expect_text(rt, try property(rt, try property(rt, reason, "cause"), "message"), case.cause);
    }
    // An extended name in UTF-8, a token value, a base64 body and a filename.
    const good = "--zzzzzzzzzzzzzzzzzzzzzzzzzzzz\r\nContent-Disposition: form-data; name*=UTF-8''%C3%A9; filename=f.bin\r\nContent-Type: app/x \r\nContent-Transfer-Encoding: base64\r\nX-Other: ignored\r\n\r\naGk=\r\n--zzzzzzzzzzzzzzzzzzzzzzzzzzzz\r\nContent-Disposition: form-data; name=plain\r\n\r\nvalue\r\n--zzzzzzzzzzzzzzzzzzzzzzzzzzzz--";
    const parsed = try settle(rt, try call(rt, try construct(rt, "Response", &.{ text(rt, good), try options_of(rt, &.{.{ "headers", broken_headers }}) }), "formData", &.{}));
    try expect_text(rt, try call(rt, parsed, "get", &.{text(rt, "plain")}), "value");
    const keys = try call(rt, parsed, "keys", &.{});
    const first_key = try property(rt, try call(rt, keys, "next", &.{}), "value");
    try testing.expectEqual(@as(u32, 1), string.length_of(first_key));
    const decoded_file = try call(rt, parsed, "get", &.{first_key});
    try testing.expectEqual(number(2), try property(rt, decoded_file, "size"));
    try expect_text(rt, try property(rt, decoded_file, "type"), "app/x");
    const missing = try construct(rt, "Response", &.{ text(rt, "x"), try options_of(rt, &.{.{ "headers", try options_of(rt, &.{.{ "content-type", text(rt, "multipart/form-data") }}) }}) });
    const missing_reason = try settle_rejected(rt, try call(rt, missing, "formData", &.{}));
    try expect_text(rt, try property(rt, try property(rt, missing_reason, "cause"), "message"), "missing boundary in content-type header");
}

test "Response's statics, clone and errors" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const class = try node_shared.read_global(rt, "Response");
    const json = try call(rt, class, "json", &.{ try options_of(rt, &.{.{ "a", number(1) }}), try options_of(rt, &.{.{ "status", number(202) }}) });
    try testing.expectEqual(number(202), try property(rt, json, "status"));
    const parsed = try settle(rt, try call(rt, json, "json", &.{}));
    try testing.expectEqual(number(1), try property(rt, parsed, "a"));
    const redirect = try call(rt, class, "redirect", &.{ text(rt, "http://example.com/x#frag"), number(301) });
    try expect_text(rt, try call(rt, try property(rt, redirect, "headers"), "get", &.{text(rt, "location")}), "http://example.com/x#frag");
    const failed = try call(rt, class, "error", &.{});
    try expect_text(rt, try property(rt, failed, "type"), "error");
    try testing.expectEqual(number(0), try property(rt, failed, "status"));
    const original = try construct(rt, "Response", &.{text(rt, "abc")});
    const copy = try call(rt, original, "clone", &.{});
    try expect_text(rt, try settle(rt, try call(rt, original, "text", &.{})), "abc");
    try expect_text(rt, try settle(rt, try call(rt, copy, "text", &.{})), "abc");

    const cases = [_]struct { init: []const u8, message: []const u8 }{
        .{ .init = "status99", .message = "init[\"status\"] must be in the range of 200 to 599, inclusive." },
        .{ .init = "status204", .message = "Response constructor: Invalid response status code 204" },
        .{ .init = "statusText", .message = "Invalid statusText" },
    };
    for (cases) |case| {
        var init: Value = undefined;
        if (std.mem.eql(u8, case.init, "status99")) {
            init = try options_of(rt, &.{.{ "status", number(99) }});
        } else if (std.mem.eql(u8, case.init, "status204")) {
            init = try options_of(rt, &.{.{ "status", number(204) }});
        } else {
            init = try options_of(rt, &.{.{ "statusText", text(rt, "a\nb") }});
        }
        try testing.expectError(error.Thrown, construct(rt, "Response", &.{ text(rt, "x"), init }));
        try expect_text(rt, try take_message(rt), case.message);
    }
    try testing.expectError(error.Thrown, construct(rt, "Response", &.{ null_value, number(5) }));
    try expect_text(rt, try take_message(rt), "undefined: Expected 5 to be one of: Null, Undefined, Object.");
    try testing.expectError(error.Thrown, call(rt, class, "redirect", &.{ text(rt, "http://a"), number(200) }));
    try expect_text(rt, try take_message(rt), "Invalid status code 200");
    try testing.expectError(error.Thrown, call(rt, class, "redirect", &.{text(rt, "::bad")}));
    try expect_text(rt, try take_message(rt), "Failed to parse URL from ::bad");
    try testing.expectError(error.Thrown, call(rt, class, "json", &.{}));
    try expect_text(rt, try take_message(rt), "Response.json: 1 argument required, but 0 found.");
    try testing.expectError(error.Thrown, call(rt, class, "json", &.{undefined_value}));
    try expect_text(rt, try take_message(rt), "Value is not JSON serializable");
    const getter = try property(rt, try property(rt, class, "prototype"), "clone");
    try testing.expectError(error.Thrown, function.call(rt, getter, object.create_plain_object(rt), &.{}));
    try expect_text(rt, try take_message(rt), "Illegal invocation");
    const rejected = try settle_rejected(rt, try function.call(rt, try property(rt, try property(rt, class, "prototype"), "text"), object.create_plain_object(rt), &.{}));
    try expect_text(rt, try property(rt, rejected, "message"), "Illegal invocation");
}

test "network errors and filtered responses" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const response_class = try node_shared.read_global(rt, "Response");
    const state = define.slots_of(response_class)[0];
    const failure = try response_module.make_network_error(rt, text(rt, "boom"));
    try testing.expect(try response_module.is_network_error(rt, failure));
    try expect_text(rt, try property(rt, try property(rt, failure, "error"), "message"), "boom");
    const reason = try construct(rt, "Error", &.{text(rt, "kept")});
    try node_shared.set_property(rt, reason, "name", text(rt, "AbortError"));
    const aborted = try response_module.make_network_error(rt, reason);
    try testing.expectEqual(value_module.true_value, try property(rt, aborted, "aborted"));
    try testing.expectEqual(reason, try property(rt, aborted, "error"));
    const inner = try response_module.make_response(rt, object.create_plain_object(rt));
    try node_shared.set_property(rt, inner, "statusText", text(rt, "OK"));
    const kinds = [_][]const u8{ "basic", "cors", "opaque", "opaqueredirect" };
    for (kinds) |kind| {
        const filtered = try response_module.filter_response(rt, state, inner, kind);
        try expect_text(rt, try property(rt, filtered, "type"), kind);
        try testing.expectEqual(inner, try property(rt, filtered, "internalResponse"));
        try node_shared.set_property(rt, filtered, "cacheState", text(rt, "local"));
        try expect_text(rt, try property(rt, inner, "cacheState"), "local");
        const cloned = try response_module.clone_response(rt, state, filtered);
        try expect_text(rt, try property(rt, cloned, "type"), kind);
    }
    const wrapped = try response_module.from_inner_response(rt, state, inner, "immutable");
    try expect_text(rt, try property(rt, wrapped, "statusText"), "OK");
}
