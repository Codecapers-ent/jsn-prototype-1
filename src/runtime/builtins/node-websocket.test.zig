//
// Tests of node-websocket.zig, undici's WebSocket class with constants.js and util.js: the
// helpers of util.js, and the WebSocket class against a node:http server on the loopback
// address that answers the upgrade and sends frames of every kind, compressed ones included,
// while it reads the client's masked frames. The expected log is what node v26.15.0 gives
// for the same program, with the port in place.
//

const std = @import("std");
const define = @import("define.zig");
const event_loop = @import("../event-loop.zig");
const node_fetch_formdata_parser = @import("node-fetch-formdata-parser.zig");
const node_modules_test = @import("node-modules.test.zig");
const node_shared = @import("node-shared.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const test_runtime = @import("../test-runtime.zig");
const u = @import("node-undici-shared.zig");
const value_module = @import("../value.zig");
const websocket = @import("node-websocket.zig");

const testing = std.testing;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;
const null_value = value_module.null_value;

test "util.js's frame and status checks follow undici's" {
    try testing.expect(websocket.is_valid_status_code(1000));
    try testing.expect(!websocket.is_valid_status_code(1004));
    try testing.expect(!websocket.is_valid_status_code(1005));
    try testing.expect(!websocket.is_valid_status_code(1006));
    try testing.expect(websocket.is_valid_status_code(1014));
    try testing.expect(!websocket.is_valid_status_code(1015));
    try testing.expect(websocket.is_valid_status_code(3000));
    try testing.expect(websocket.is_valid_status_code(4999));
    try testing.expect(!websocket.is_valid_status_code(5000));
    try testing.expect(websocket.is_control_frame(0x8));
    try testing.expect(websocket.is_control_frame(0x9));
    try testing.expect(websocket.is_control_frame(0xA));
    try testing.expect(!websocket.is_control_frame(0x1));
    try testing.expect(websocket.is_continuation_frame(0x0));
    try testing.expect(websocket.is_text_binary_frame(0x2));
    try testing.expect(websocket.is_valid_opcode(0x0));
    try testing.expect(!websocket.is_valid_opcode(0x3));
}

test "util.js's subprotocol, window bits, extension and URL helpers follow undici's" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    _ = modules.export_of("node:internal/globals/fetch", "WebSocket");
    try testing.expect(websocket.is_valid_subprotocol(rt, u.text(rt, "chat.v2")));
    try testing.expect(!websocket.is_valid_subprotocol(rt, u.text(rt, "")));
    try testing.expect(!websocket.is_valid_subprotocol(rt, u.text(rt, "a b")));
    try testing.expect(!websocket.is_valid_subprotocol(rt, u.text(rt, "a,b")));
    try testing.expect(websocket.is_valid_client_window_bits(rt, u.text(rt, "15")));
    try testing.expect(websocket.is_valid_client_window_bits(rt, u.text(rt, "8")));
    try testing.expect(!websocket.is_valid_client_window_bits(rt, u.text(rt, "16")));
    try testing.expect(!websocket.is_valid_client_window_bits(rt, u.text(rt, "1x")));
    try testing.expect(!websocket.is_valid_client_window_bits(rt, u.text(rt, "")));
    const parsed = try websocket.parse_extensions(rt, u.text(rt, "permessage-deflate; server_max_window_bits=10 ; client_no_context_takeover"));
    try testing.expect(u.is_text(rt, try u.call(rt, parsed, "get", &.{u.text(rt, "server_max_window_bits")}), "10"));
    try testing.expect(u.truthy(try u.call(rt, parsed, "has", &.{u.text(rt, "client_no_context_takeover")})));
    const record = try websocket.get_url_record(rt, u.text(rt, "http://example.com/x"), undefined_value);
    try testing.expect(u.is_text(rt, try u.get(rt, record, "protocol"), "ws:"));
    const secure = try websocket.get_url_record(rt, u.text(rt, "https://example.com/x"), undefined_value);
    try testing.expect(u.is_text(rt, try u.get(rt, secure, "protocol"), "wss:"));
    for ([_][]const u8{ "ftp://example.com/", "ws://example.com/#frag", "not a url" }) |bad| {
        try testing.expectError(error.Thrown, websocket.get_url_record(rt, u.text(rt, bad), undefined_value));
        const caught = u.take_exception(rt);
        try testing.expect(u.is_text(rt, try u.get(rt, caught, "name"), "SyntaxError"));
    }
    try testing.expectEqual(@as(f64, 65535), try websocket.convert_to_int_clamp(rt, u.number(70000), 16));
    try testing.expectEqual(@as(f64, 0), try websocket.convert_to_int_clamp(rt, u.number(-5), 16));
    try testing.expectEqual(@as(f64, 2), try websocket.convert_to_int_clamp(rt, u.number(2.5), 16));
    try testing.expectEqual(@as(f64, 4), try websocket.convert_to_int_clamp(rt, u.number(3.5), 16));
    try testing.expectEqual(@as(f64, 0), try websocket.convert_to_int_clamp(rt, u.number(std.math.nan(f64)), 16));
}

// ---------------------------------------------------------------------------------------
// The server

fn log(rt: *Runtime, state: Value, line: Value) Thrown!void {
    try u.push(rt, try u.held(rt, state, "log"), line);
}

fn log_text(rt: *Runtime, state: Value) ![]u8 {
    const joined = try u.call(rt, try u.held(rt, state, "log"), "join", &.{u.text(rt, "\n")});
    const units = string.units_of(rt, joined);
    const length = string.units_length(units);
    const bytes = try testing.allocator.alloc(u8, length);
    for (bytes, 0..) |*byte, position| byte.* = @intCast(string.unit_at(units, position) & 0xff);
    return bytes;
}

//
// A Buffer of `bytes`.
//
fn buffer_of(rt: *Runtime, bytes: []const u8) Thrown!Value {
    const list = u.array(rt);
    for (bytes) |byte| try u.push(rt, list, u.number(@floatFromInt(byte)));
    return u.call(rt, try node_shared.read_global(rt, "Buffer"), "from", &.{list});
}

//
// An unmasked server frame.
//
fn frame(rt: *Runtime, opcode: u8, payload: []const u8, fin: bool, rsv1: bool) Thrown!Value {
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(testing.allocator);
    bytes.append(testing.allocator, (if (fin) @as(u8, 0x80) else 0) | (if (rsv1) @as(u8, 0x40) else 0) | opcode) catch unreachable;
    if (payload.len < 126) {
        bytes.append(testing.allocator, @intCast(payload.len)) catch unreachable;
    } else {
        bytes.append(testing.allocator, 126) catch unreachable;
        var length: [2]u8 = undefined;
        std.mem.writeInt(u16, &length, @intCast(payload.len), .big);
        bytes.appendSlice(testing.allocator, &length) catch unreachable;
    }
    bytes.appendSlice(testing.allocator, payload) catch unreachable;
    return buffer_of(rt, bytes.items);
}

fn on_upgrade(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const req = u.argument(call_info, 0);
    const socket = u.argument(call_info, 1);
    const headers = try u.get(rt, req, "headers");
    try log(rt, state, try u.concat(rt, &.{
        u.text(rt, "upgrade "),
        try u.get(rt, headers, "sec-websocket-version"),
        u.text(rt, " "),
        try u.get(rt, headers, "sec-websocket-protocol"),
        u.text(rt, " "),
        try u.get(rt, headers, "sec-websocket-extensions"),
    }));
    const crypto = try u.held(rt, state, "crypto");
    const key = try u.concat(rt, &.{ try u.get(rt, headers, "sec-websocket-key"), u.text(rt, websocket.uid) });
    const accept = try u.call(rt, try u.call(rt, try u.call(rt, crypto, "createHash", &.{u.text(rt, "sha1")}), "update", &.{key}), "digest", &.{u.text(rt, "base64")});
    _ = try u.call(rt, socket, "write", &.{try u.concat(rt, &.{
        u.text(rt, "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: "),
        accept,
        u.text(rt, "\r\nSec-WebSocket-Protocol: chat\r\nSec-WebSocket-Extensions: permessage-deflate\r\n\r\n"),
    })});
    node_shared.state_set(rt, state, "socket", socket);
    node_shared.state_set(rt, state, "pending", try buffer_of(rt, &.{}));
    _ = try u.call(rt, socket, "on", &.{ u.text(rt, "data"), node_shared.make_plain_function(rt, on_server_data, "", 1, state) });
    return undefined_value;
}

//
// The client's frames, unmasked, as they arrive.
//
fn on_server_data(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const socket = try u.held(rt, state, "socket");
    const buffer_class = try node_shared.read_global(rt, "Buffer");
    const list = u.array(rt);
    try u.push(rt, list, try u.held(rt, state, "pending"));
    try u.push(rt, list, u.argument(call_info, 0));
    const joined = try u.call(rt, buffer_class, "concat", &.{list});
    const bytes = node_fetch_formdata_parser.bytes_of(joined);
    var offset: usize = 0;
    while (offset + 2 <= bytes.len) {
        const opcode = bytes[offset] & 0x0f;
        var length: usize = bytes[offset + 1] & 0x7f;
        var position = offset + 2;
        if (length == 126) {
            length = std.mem.readInt(u16, bytes[position..][0..2], .big);
            position += 2;
        }
        if (position + 4 + length > bytes.len) break;
        const mask = bytes[position..][0..4];
        position += 4;
        const body = testing.allocator.alloc(u8, length) catch unreachable;
        defer testing.allocator.free(body);
        for (body, 0..) |*byte, index| byte.* = bytes[position + index] ^ mask[index & 3];
        offset = position + length;
        if (opcode == 8) {
            const code = std.mem.readInt(u16, body[0..2], .big);
            var line: [64]u8 = undefined;
            try log(rt, state, u.text(rt, std.fmt.bufPrint(&line, "server close {d} {s}", .{ code, body[2..] }) catch unreachable));
            _ = try u.call(rt, socket, "end", &.{try frame(rt, 8, body[0..2], true, false)});
        } else if (opcode == 10) {
            var line: [64]u8 = undefined;
            try log(rt, state, u.text(rt, std.fmt.bufPrint(&line, "server pong {s}", .{body}) catch unreachable));
        } else if (opcode == 1) {
            var line: [64]u8 = undefined;
            try log(rt, state, u.text(rt, std.fmt.bufPrint(&line, "server got 1 {s}", .{body}) catch unreachable));
            if (std.mem.eql(u8, body, "go")) {
                _ = try u.call(rt, socket, "write", &.{try frame(rt, 1, "hi", true, false)});
                _ = try u.call(rt, socket, "write", &.{try frame(rt, 2, &.{ 1, 2, 3 }, true, false)});
                _ = try u.call(rt, socket, "write", &.{try frame(rt, 1, "fr", false, false)});
                _ = try u.call(rt, socket, "write", &.{try frame(rt, 9, "p", true, false)});
                _ = try u.call(rt, socket, "write", &.{try frame(rt, 0, "ag", true, false)});
                // "zipped text", deflated with a sync flush and the tail taken off, as node's
                // zlib gives it.
                _ = try u.call(rt, socket, "write", &.{try frame(rt, 1, &.{ 170, 202, 44, 40, 72, 77, 81, 40, 73, 173, 40, 1, 0 }, true, true)});
                _ = try u.call(rt, socket, "write", &.{try frame(rt, 1, &([_]u8{'b'} ** 300), true, false)});
            }
        } else {
            var line: std.ArrayList(u8) = .empty;
            defer line.deinit(testing.allocator);
            line.appendSlice(testing.allocator, "server got 2 ") catch unreachable;
            for (body, 0..) |byte, index| {
                if (index > 0) line.append(testing.allocator, ',') catch unreachable;
                line.print(testing.allocator, "{d}", .{byte}) catch unreachable;
            }
            try log(rt, state, u.text(rt, line.items));
        }
    }
    node_shared.state_set(rt, state, "pending", try u.call(rt, joined, "subarray", &.{u.number(@floatFromInt(offset))}));
    return undefined_value;
}

// ---------------------------------------------------------------------------------------
// The client

fn on_listening(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const server = try u.held(rt, state, "server");
    const port = try u.get(rt, try u.call(rt, server, "address", &.{}), "port");
    const url = try u.concat(rt, &.{ u.text(rt, "ws://127.0.0.1:"), port, u.text(rt, "/path") });
    const protocols = u.array(rt);
    try u.push(rt, protocols, u.text(rt, "chat"));
    const class = try u.held(rt, state, "WebSocket");
    const ws = try u.construct(rt, class, &.{ url, protocols });
    node_shared.state_set(rt, state, "ws", ws);
    try log(rt, state, try u.concat(rt, &.{ u.text(rt, "readyState "), try u.get(rt, ws, "readyState"), u.text(rt, " "), try u.get(rt, ws, "url"), u.text(rt, " "), try u.get(rt, ws, "binaryType") }));
    _ = u.call(rt, ws, "send", &.{u.text(rt, "early")}) catch {
        const caught = u.take_exception(rt);
        try log(rt, state, try u.concat(rt, &.{ u.text(rt, "early "), try u.get(rt, caught, "name"), u.text(rt, " "), try u.get(rt, caught, "message") }));
    };
    try u.put(rt, ws, "binaryType", u.text(rt, "arraybuffer"));
    try u.put(rt, ws, "onopen", node_shared.make_plain_function(rt, on_open, "", 0, state));
    try u.put(rt, ws, "onmessage", node_shared.make_plain_function(rt, on_message, "", 1, state));
    try u.put(rt, ws, "onerror", node_shared.make_plain_function(rt, on_error, "", 1, state));
    try u.put(rt, ws, "onclose", node_shared.make_plain_function(rt, on_close, "", 1, state));
    return undefined_value;
}

fn on_open(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const ws = try u.held(rt, state, "ws");
    try log(rt, state, try u.concat(rt, &.{ u.text(rt, "open "), try u.get(rt, ws, "protocol"), u.text(rt, " "), try u.get(rt, ws, "extensions"), u.text(rt, " "), try u.get(rt, ws, "readyState") }));
    _ = try u.call(rt, ws, "send", &.{u.text(rt, "go")});
    const view = try u.construct_global(rt, "Uint8Array", &.{u.number(2)});
    try u.put(rt, view, "0", u.number(9));
    try u.put(rt, view, "1", u.number(8));
    _ = try u.call(rt, ws, "send", &.{view});
    const second = try u.construct_global(rt, "Uint8Array", &.{u.number(2)});
    try u.put(rt, second, "0", u.number(7));
    try u.put(rt, second, "1", u.number(6));
    _ = try u.call(rt, ws, "send", &.{try u.get(rt, second, "buffer")});
    const parts = u.array(rt);
    try u.push(rt, parts, u.text(rt, "blob"));
    _ = try u.call(rt, ws, "send", &.{try u.construct_global(rt, "Blob", &.{parts})});
    try log(rt, state, try u.concat(rt, &.{ u.text(rt, "buffered "), try u.get(rt, ws, "bufferedAmount") }));
    return undefined_value;
}

fn on_message(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const ws = try u.held(rt, state, "ws");
    const event = u.argument(call_info, 0);
    const data = try u.get(rt, event, "data");
    var shown = data;
    if (value_module.is_string(data)) {
        if (string.length_of(data) > 20) shown = try u.concat(rt, &.{ u.text(rt, "long "), try u.get(rt, data, "length") });
    } else {
        const array_class = try u.global(rt, "Array");
        const view = try u.construct_global(rt, "Uint8Array", &.{data});
        shown = try u.call(rt, try u.call(rt, array_class, "from", &.{view}), "join", &.{u.text(rt, ",")});
    }
    try log(rt, state, try u.concat(rt, &.{ u.text(rt, "message "), shown, u.text(rt, " "), try u.get(rt, event, "origin") }));
    const count = u.num(try u.held(rt, state, "count")) + 1;
    node_shared.state_set(rt, state, "count", u.number(count));
    if (count == 5) {
        _ = u.call(rt, ws, "close", &.{u.number(1001)}) catch {
            const caught = u.take_exception(rt);
            try log(rt, state, try u.concat(rt, &.{ u.text(rt, "close "), try u.get(rt, caught, "name"), u.text(rt, " "), try u.get(rt, caught, "message") }));
        };
        _ = try u.call(rt, ws, "close", &.{ u.number(1000), u.text(rt, "done") });
        try log(rt, state, try u.concat(rt, &.{ u.text(rt, "closing "), try u.get(rt, ws, "readyState") }));
    }
    return undefined_value;
}

fn on_error(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    try log(rt, node_shared.state_of(call_info), u.text(rt, "error event"));
    return undefined_value;
}

fn on_close(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const ws = try u.held(rt, state, "ws");
    const event = u.argument(call_info, 0);
    try log(rt, state, try u.concat(rt, &.{
        u.text(rt, "close "),   try u.get(rt, event, "code"),
        u.text(rt, " "),        try u.get(rt, event, "reason"),
        u.text(rt, " "),        try u.get(rt, event, "wasClean"),
        u.text(rt, " "),        try u.get(rt, ws, "readyState"),
    }));
    _ = try u.call(rt, try u.held(rt, state, "server"), "close", &.{});
    return undefined_value;
}

const expected_template =
    \\readyState 0 ws://127.0.0.1:{d}/path blob
    \\early InvalidStateError Sent before connected.
    \\upgrade 13 chat permessage-deflate; client_max_window_bits
    \\open chat permessage-deflate 1
    \\buffered 10
    \\server got 1 go
    \\server got 2 9,8
    \\server got 2 7,6
    \\server got 2 98,108,111,98
    \\message hi ws://127.0.0.1:{d}
    \\message 1,2,3 ws://127.0.0.1:{d}
    \\message frag ws://127.0.0.1:{d}
    \\server pong p
    \\message zipped text ws://127.0.0.1:{d}
    \\message long 300 ws://127.0.0.1:{d}
    \\close InvalidAccessError invalid code
    \\closing 2
    \\server close 1000 done
    \\close 1000  true 3
;

test "a WebSocket opens, sends, receives every kind of frame, compressed ones too, and closes as node's does" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const state = node_shared.make_state(rt);
    node_shared.state_set(rt, state, "log", u.array(rt));
    node_shared.state_set(rt, state, "count", u.number(0));
    node_shared.state_set(rt, state, "WebSocket", modules.export_of("node:internal/globals/fetch", "WebSocket"));
    node_shared.state_set(rt, state, "crypto", modules.export_of("node:crypto", "default"));
    const http = modules.export_of("node:http", "default");
    const server = try u.call(rt, http, "createServer", &.{});
    node_shared.state_set(rt, state, "server", server);
    _ = try u.call(rt, server, "on", &.{ u.text(rt, "upgrade"), node_shared.make_plain_function(rt, on_upgrade, "", 3, state) });
    _ = try u.call(rt, server, "listen", &.{ u.number(0), u.text(rt, "127.0.0.1"), node_shared.make_plain_function(rt, on_listening, "", 0, state) });
    try testing.expectEqual(event_loop.Outcome.completed, event_loop.run_event_loop(rt));
    const url = try u.get(rt, try u.held(rt, state, "ws"), "url");
    const port_text = try u.call(rt, try u.call(rt, url, "split", &.{u.text(rt, ":")}), "at", &.{u.number(2)});
    const port_number: u32 = @intFromFloat(u.num(try u.call(rt, try u.global(rt, "Number"), "parseInt", &.{port_text})));
    var expected_buffer: [2048]u8 = undefined;
    const expected = std.fmt.bufPrint(&expected_buffer, expected_template, .{ port_number, port_number, port_number, port_number, port_number, port_number }) catch unreachable;
    const logged = try log_text(rt, state);
    defer testing.allocator.free(logged);
    try testing.expectEqualStrings(expected, logged);
}
