//
// Tests node-fetch-body.zig's pieces that the Response tests in node-fetch-response.test.zig
// do not reach through a Response: the async iterable body, the closing of a controller
// that is already closed, and safelyExtractBody's checks.
//

const std = @import("std");
const body = @import("node-fetch-body.zig");
const define = @import("define.zig");
const event_loop = @import("../event-loop.zig");
const function = @import("../function.zig");
const node_modules_test = @import("node-modules.test.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const promise = @import("../promise.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;

fn text(rt: *Runtime, bytes: []const u8) Value {
    return string.string_from_latin1(rt, bytes);
}

fn property(rt: *Runtime, target: Value, name: []const u8) !Value {
    return object.get_property(rt, target, define.key_of(rt, name));
}

fn call(rt: *Runtime, target: Value, name: []const u8, arguments: []const Value) !Value {
    return function.call(rt, try property(rt, target, name), target, arguments);
}

test "an async iterable body, a locked stream and a closed controller" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const response_class = try node_shared.read_global(rt, "Response");
    const state = define.slots_of(response_class)[0];
    // A Readable stream from node:stream is an async iterable of Buffers.
    const readable = modules.export_of("node:stream", "Readable");
    const chunks = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, chunks, text(rt, "ab"));
    _ = try node_shared.array_push(rt, chunks, text(rt, ""));
    _ = try node_shared.array_push(rt, chunks, text(rt, "cd"));
    const source = try call(rt, readable, "from", &.{chunks});
    const response = try function.construct(rt, response_class, &.{source}, response_class);
    const read = try call(rt, response, "text", &.{});
    try testing.expectEqual(event_loop.Outcome.completed, event_loop.run_event_loop(rt));
    const record = promise.promise_of(read);
    try testing.expectEqual(object_layout.promise_state.fulfilled, record.state);
    try testing.expect(string.equals_latin1(rt, record.result, "abcd"));
    try testing.expectError(error.Thrown, body.extract_body(rt, state, source, true));
    rt.pending_exception = value_module.undefined_value;

    // A locked stream fails safelyExtractBody's assertion.
    const stream_class = try node_shared.read_global(rt, "ReadableStream");
    const stream = try function.construct(rt, stream_class, &.{}, stream_class);
    _ = try call(rt, stream, "getReader", &.{});
    try testing.expectError(error.Thrown, body.safely_extract_body(rt, state, stream, false));
    rt.pending_exception = value_module.undefined_value;
    const fresh = try function.construct(rt, stream_class, &.{}, stream_class);
    const extracted = try body.safely_extract_body(rt, state, fresh, false);
    try testing.expectEqual(fresh, try property(rt, extracted.body, "stream"));
}
