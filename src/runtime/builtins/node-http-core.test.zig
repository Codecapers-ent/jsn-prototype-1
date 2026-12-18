//
// Tests node-http-core.zig: the method and status tables against the Node.js
// v26.15.0 values, header name and value validation in strict and lenient
// modes, the known-field merge classification and joining rules, every
// serializer helper with its refusal cases, and the incremental parser for
// requests and responses: start lines, headers, content-length, chunked
// and close-delimited bodies, trailers, no-body statuses, HEAD and CONNECT
// framing, upgrades, 100-continue, keep-alive decisions, pipelining,
// byte-at-a-time feeding, size and pair limits, lenient mode, end of file
// handling, llhttp failure reasons and codes, and allocation failure at
// every allocation point of the allocating entry points.
//
const std = @import("std");
const core = @import("node-http-core.zig");

const testing = std.testing;
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;

//
// Feeds bytes to a parser and returns the next event, so a test states the
// wire input and the event it expects in two lines. The caller frees the
// event with core.event_deinit.
//
fn feed_next(parser: *core.Parser, bytes: []const u8) !core.Event {
    assert(bytes.len > 0);
    assert(parser.max_header_size > 0);
    try parser.feed(testing.allocator, bytes);
    return parser.next_event(testing.allocator);
}

//
// Reads the next event and checks it is a head, returning the event for the
// caller to inspect and free.
//
fn expect_head(parser: *core.Parser) !core.Event {
    assert(parser.max_header_size > 0);
    assert(parser.state != .failed);
    const event = try parser.next_event(testing.allocator);
    try testing.expect(event == .head);
    return event;
}

//
// Reads the next event and checks it is a body piece with the expected
// bytes, then frees it.
//
fn expect_body(parser: *core.Parser, expected: []const u8) !void {
    assert(expected.len > 0);
    assert(parser.max_header_size > 0);
    var event = try parser.next_event(testing.allocator);
    defer core.event_deinit(testing.allocator, &event);
    try testing.expect(event == .body);
    try testing.expectEqualStrings(expected, event.body);
}

//
// Reads the next event and checks it is message_complete.
//
fn expect_complete(parser: *core.Parser) !void {
    assert(parser.max_header_size > 0);
    assert(parser.state != .failed);
    var event = try parser.next_event(testing.allocator);
    defer core.event_deinit(testing.allocator, &event);
    try testing.expect(event == .message_complete);
}

//
// Reads the next event and checks it is the none event, meaning the parser
// needs more bytes or has switched protocol.
//
fn expect_none(parser: *core.Parser) !void {
    assert(parser.max_header_size > 0);
    assert(parser.buffer_offset <= parser.buffer.items.len);
    var event = try parser.next_event(testing.allocator);
    defer core.event_deinit(testing.allocator, &event);
    try testing.expect(event == .none);
}

//
// Feeds a whole input to a fresh parser of the given kind and checks the
// first event is a parse failure with the expected llhttp reason and code,
// so the failure table tests state one input per line.
//
fn expect_parse_failure(
    kind: core.ParserKind,
    input: []const u8,
    reason: []const u8,
    code: []const u8,
) !void {
    assert(input.len > 0);
    assert(code.len > 0);
    var parser = core.Parser.init(.{
        .kind = kind,
    });
    defer parser.deinit(testing.allocator);
    var event = try feed_next(&parser, input);
    defer core.event_deinit(testing.allocator, &event);
    if (event == .head) {
        var second = try parser.next_event(testing.allocator);
        defer core.event_deinit(testing.allocator, &second);
        try testing.expect(second == .parse_error);
        try testing.expectEqualStrings(reason, second.parse_error.reason);
        try testing.expectEqualStrings(code, second.parse_error.code);
        return;
    }
    try testing.expect(event == .parse_error);
    try testing.expectEqualStrings(reason, event.parse_error.reason);
    try testing.expectEqualStrings(code, event.parse_error.code);
    try expect_none(&parser);
}

//
// Checks a rendered byte string equals the expected wire text and frees it,
// so serializer tests state the expected output in one line.
//
fn expect_rendered(rendered: []u8, expected: []const u8) !void {
    assert(expected.len > 0);
    assert(rendered.len >= 0);
    defer testing.allocator.free(rendered);
    try testing.expectEqualStrings(expected, rendered);
}

test "methods table matches Node.js http.METHODS" {
    try testing.expectEqual(@as(usize, 35), core.methods.len);
    try testing.expectEqualStrings("ACL", core.methods[0]);
    try testing.expectEqualStrings("GET", core.methods[6]);
    try testing.expectEqualStrings("M-SEARCH", core.methods[10]);
    try testing.expectEqualStrings("QUERY", core.methods[24]);
    try testing.expectEqualStrings("UNSUBSCRIBE", core.methods[34]);
    var index: u64 = 1;
    while (index < core.methods.len) {
        const order = std.mem.order(u8, core.methods[index - 1], core.methods[index]);
        try testing.expect(order == .lt);
        index += 1;
    }
    for (core.methods) |method| {
        try testing.expect(core.is_known_method(method));
    }
    try testing.expect(!core.is_known_method("get"));
    try testing.expect(!core.is_known_method("FROBNICATE"));
    try testing.expect(!core.is_known_method(""));
    try testing.expect(!core.is_known_method("GET "));
    try testing.expect(!core.is_known_method("PRI"));
}

test "status codes table matches Node.js http.STATUS_CODES" {
    try testing.expectEqual(@as(usize, 63), core.status_codes.len);
    try testing.expectEqualStrings("Continue", core.status_text(100).?);
    try testing.expectEqualStrings("Switching Protocols", core.status_text(101).?);
    try testing.expectEqualStrings("Early Hints", core.status_text(103).?);
    try testing.expectEqualStrings("OK", core.status_text(200).?);
    try testing.expectEqualStrings("I'm a Teapot", core.status_text(418).?);
    try testing.expectEqualStrings("URI Too Long", core.status_text(414).?);
    try testing.expectEqualStrings(
        "Network Authentication Required",
        core.status_text(511).?,
    );
    try testing.expect(core.status_text(199) == null);
    try testing.expect(core.status_text(306) == null);
    try testing.expect(core.status_text(600) == null);
    try testing.expect(core.status_text(0) == null);
    var index: u64 = 1;
    while (index < core.status_codes.len) {
        try testing.expect(core.status_codes[index - 1].code < core.status_codes[index].code);
        index += 1;
    }
    for (core.status_codes) |entry| {
        try testing.expectEqualStrings(entry.text, core.status_text(entry.code).?);
        try testing.expect(core.is_valid_header_value(entry.text));
    }
}

test "token validation follows the checkIsHttpToken table" {
    try testing.expect(core.is_http_token_char('a'));
    try testing.expect(core.is_http_token_char('Z'));
    try testing.expect(core.is_http_token_char('9'));
    for ("!#$%&'*+-.^_`|~") |byte| {
        try testing.expect(core.is_http_token_char(byte));
    }
    for ("\"(),/:;<=>?@[\\]{} \t") |byte| {
        try testing.expect(!core.is_http_token_char(byte));
    }
    try testing.expect(!core.is_http_token_char(0));
    try testing.expect(!core.is_http_token_char(0x1f));
    try testing.expect(!core.is_http_token_char(0x7f));
    try testing.expect(!core.is_http_token_char(0x80));
    try testing.expect(!core.is_http_token_char(0xff));
    var token_count: u32 = 0;
    for (core.valid_token_chars) |allowed| {
        if (allowed) {
            token_count += 1;
        }
    }
    try testing.expectEqual(@as(u32, 77), token_count);
    try testing.expect(core.check_is_http_token("Content-Length"));
    try testing.expect(core.check_is_http_token("!#$%&'*+-.^_`|~09AZaz"));
    try testing.expect(core.check_is_http_token("a"));
    try testing.expect(!core.check_is_http_token(""));
    try testing.expect(!core.check_is_http_token("a b"));
    try testing.expect(!core.check_is_http_token("a:b"));
    try testing.expect(!core.check_is_http_token("a\tb"));
    try testing.expect(!core.check_is_http_token("\xc3\xa9"));
}

test "header name and value validation matches Node.js" {
    try testing.expect(core.is_valid_header_name("X-Test"));
    try testing.expect(core.is_valid_header_name("host"));
    try testing.expect(!core.is_valid_header_name(""));
    try testing.expect(!core.is_valid_header_name("bad name"));
    try testing.expect(!core.is_valid_header_name("bad:name"));
    try testing.expect(core.is_valid_header_value(""));
    try testing.expect(core.is_valid_header_value("ok value"));
    try testing.expect(core.is_valid_header_value("a\tb"));
    try testing.expect(core.is_valid_header_value(" a "));
    try testing.expect(core.is_valid_header_value("caf\xe9"));
    try testing.expect(core.is_valid_header_value("\x80\xff"));
    try testing.expect(!core.is_valid_header_value("a\rb"));
    try testing.expect(!core.is_valid_header_value("a\nb"));
    try testing.expect(!core.is_valid_header_value("a\x00b"));
    try testing.expect(!core.is_valid_header_value("a\x01b"));
    try testing.expect(!core.is_valid_header_value("a\x1fb"));
    try testing.expect(!core.is_valid_header_value("a\x7fb"));
    try testing.expect(core.is_valid_header_value_lenient(""));
    try testing.expect(core.is_valid_header_value_lenient("a\x01b"));
    try testing.expect(core.is_valid_header_value_lenient("a\x1fb"));
    try testing.expect(core.is_valid_header_value_lenient("a\x7fb"));
    try testing.expect(core.is_valid_header_value_lenient("a\x80b"));
    try testing.expect(!core.is_valid_header_value_lenient("a\x00b"));
    try testing.expect(!core.is_valid_header_value_lenient("a\rb"));
    try testing.expect(!core.is_valid_header_value_lenient("a\nb"));
    try testing.expect(!core.check_invalid_header_char("ok", false));
    try testing.expect(core.check_invalid_header_char("a\x02b", false));
    try testing.expect(!core.check_invalid_header_char("a\x02b", true));
    try testing.expect(core.check_invalid_header_char("a\x00b", true));
}

test "ascii and trimming helpers" {
    try testing.expectEqual(@as(u8, 'a'), core.ascii_lower_byte('A'));
    try testing.expectEqual(@as(u8, 'z'), core.ascii_lower_byte('Z'));
    try testing.expectEqual(@as(u8, 'a'), core.ascii_lower_byte('a'));
    try testing.expectEqual(@as(u8, '0'), core.ascii_lower_byte('0'));
    try testing.expectEqual(@as(u8, 0x80), core.ascii_lower_byte(0x80));
    try testing.expect(core.ascii_equal_ignore_case("Content-Length", "content-length"));
    try testing.expect(core.ascii_equal_ignore_case("", ""));
    try testing.expect(!core.ascii_equal_ignore_case("host", "hosts"));
    try testing.expect(!core.ascii_equal_ignore_case("host", "hos"));
    try testing.expect(!core.ascii_equal_ignore_case("host", "h0st"));
    try testing.expectEqual(@as(?u8, 0), core.hex_digit_value('0'));
    try testing.expectEqual(@as(?u8, 9), core.hex_digit_value('9'));
    try testing.expectEqual(@as(?u8, 10), core.hex_digit_value('a'));
    try testing.expectEqual(@as(?u8, 15), core.hex_digit_value('F'));
    try testing.expect(core.hex_digit_value('g') == null);
    try testing.expect(core.hex_digit_value(' ') == null);
    try testing.expect(core.is_space_or_tab(' '));
    try testing.expect(core.is_space_or_tab('\t'));
    try testing.expect(!core.is_space_or_tab('\r'));
    try testing.expect(!core.is_space_or_tab('a'));
    try testing.expectEqualStrings("v w", core.trim_space_tab(" \t v w \t "));
    try testing.expectEqualStrings("", core.trim_space_tab(" \t "));
    try testing.expectEqualStrings("v", core.trim_space_tab("v"));
    try testing.expectEqualStrings("", core.trim_space_tab(""));
    try testing.expect(core.is_word_byte('a'));
    try testing.expect(core.is_word_byte('Z'));
    try testing.expect(core.is_word_byte('5'));
    try testing.expect(core.is_word_byte('_'));
    try testing.expect(!core.is_word_byte('-'));
    try testing.expect(!core.is_word_byte(' '));
    try testing.expect(core.value_has_word("100-continue", "100-continue"));
    try testing.expect(core.value_has_word("x, 100-continue, y", "100-continue"));
    try testing.expect(core.value_has_word("100-CONTINUE", "100-continue"));
    try testing.expect(!core.value_has_word("x100-continue", "100-continue"));
    try testing.expect(!core.value_has_word("100-continuex", "100-continue"));
    try testing.expect(!core.value_has_word("100", "100-continue"));
    try testing.expect(!core.value_has_word("", "100-continue"));
}

test "known field merge classification matches IncomingMessage" {
    try testing.expectEqual(@as(usize, 37), core.known_fields.len);
    const first_wins = [_][]const u8{
        "age",                 "host",          "from",
        "etag",                "server",        "referer",
        "expires",             "location",      "user-agent",
        "retry-after",         "content-type",  "max-forwards",
        "authorization",       "last-modified", "content-length",
        "if-modified-since",   "proxy-authorization",
        "if-unmodified-since",
    };
    for (first_wins) |name| {
        try testing.expectEqual(core.MergeKind.first_wins, core.header_merge_kind(name));
    }
    const join_comma = [_][]const u8{
        "date",            "vary",             "origin",
        "expect",          "accept",           "upgrade",
        "if-match",        "connection",       "cache-control",
        "if-none-match",   "accept-encoding",  "accept-language",
        "x-forwarded-for", "content-encoding", "x-forwarded-host",
        "transfer-encoding", "x-forwarded-proto",
    };
    for (join_comma) |name| {
        try testing.expectEqual(core.MergeKind.join_comma, core.header_merge_kind(name));
    }
    try testing.expectEqual(core.MergeKind.join_semicolon, core.header_merge_kind("cookie"));
    try testing.expectEqual(core.MergeKind.array, core.header_merge_kind("set-cookie"));
    try testing.expectEqual(core.MergeKind.join_comma, core.header_merge_kind("x-custom"));
    try testing.expectEqual(core.MergeKind.first_wins, core.header_merge_kind("HOST"));
    try testing.expectEqual(core.MergeKind.array, core.header_merge_kind("Set-Cookie"));
    try testing.expectEqualStrings("host", core.known_field("Host").?.name);
    try testing.expectEqualStrings("etag", core.known_field("ETag").?.name);
    try testing.expect(core.known_field("x-custom") == null);
    try testing.expectEqualStrings(", ", core.merge_separator(.join_comma).?);
    try testing.expectEqualStrings("; ", core.merge_separator(.join_semicolon).?);
    try testing.expect(core.merge_separator(.first_wins) == null);
    try testing.expect(core.merge_separator(.array) == null);
}

test "join_header_values applies the merge rules" {
    const joined = try core.join_header_values(
        testing.allocator,
        "accept",
        &.{ "text/html", "application/json" },
        false,
    );
    try expect_rendered(joined.?, "text/html, application/json");
    const cookie = try core.join_header_values(
        testing.allocator,
        "Cookie",
        &.{ "a=1", "b=2" },
        false,
    );
    try expect_rendered(cookie.?, "a=1; b=2");
    const first = try core.join_header_values(
        testing.allocator,
        "host",
        &.{ "one.example", "two.example" },
        false,
    );
    try expect_rendered(first.?, "one.example");
    const duplicated = try core.join_header_values(
        testing.allocator,
        "host",
        &.{ "one.example", "two.example" },
        true,
    );
    try expect_rendered(duplicated.?, "one.example, two.example");
    const unknown = try core.join_header_values(
        testing.allocator,
        "x-custom",
        &.{ "a", "b", "c" },
        false,
    );
    try expect_rendered(unknown.?, "a, b, c");
    const single = try core.join_header_values(
        testing.allocator,
        "x-custom",
        &.{"only"},
        false,
    );
    try expect_rendered(single.?, "only");
    const array = try core.join_header_values(
        testing.allocator,
        "set-cookie",
        &.{ "a=1", "b=2" },
        false,
    );
    try testing.expect(array == null);
    const empty = try core.join_header_values(testing.allocator, "accept", &.{}, false);
    try testing.expect(empty == null);
}

test "header lookup and token helpers" {
    const fields = [_]core.HeaderField{
        .{
            .name = "Host",
            .value = "example.com",
        },
        .{
            .name = "Connection",
            .value = "keep-alive, Upgrade",
        },
        .{
            .name = "Connection",
            .value = "close",
        },
        .{
            .name = "Expect",
            .value = "100-continue",
        },
        .{
            .name = "Upgrade",
            .value = "websocket",
        },
    };
    try testing.expectEqualStrings("example.com", core.find_header_value(&fields, "host").?);
    try testing.expectEqualStrings("keep-alive, Upgrade", core.find_header_value(
        &fields,
        "CONNECTION",
    ).?);
    try testing.expect(core.find_header_value(&fields, "x-absent") == null);
    try testing.expect(core.header_value_has_token("keep-alive, Upgrade", "upgrade"));
    try testing.expect(core.header_value_has_token("keep-alive,Upgrade", "KEEP-ALIVE"));
    try testing.expect(core.header_value_has_token("  chunked\t", "chunked"));
    try testing.expect(!core.header_value_has_token("xchunked", "chunked"));
    try testing.expect(!core.header_value_has_token("chunked2", "chunked"));
    try testing.expect(!core.header_value_has_token("", "chunked"));
    try testing.expect(core.header_fields_have_token(&fields, "connection", "close"));
    try testing.expect(core.header_fields_have_token(&fields, "connection", "upgrade"));
    try testing.expect(!core.header_fields_have_token(&fields, "connection", "banana"));
    try testing.expect(core.expects_continue(&fields));
    try testing.expect(core.is_upgrade_request(&fields));
    const no_upgrade_field = [_]core.HeaderField{
        .{
            .name = "Connection",
            .value = "Upgrade",
        },
    };
    try testing.expect(!core.is_upgrade_request(&no_upgrade_field));
    const no_connection = [_]core.HeaderField{
        .{
            .name = "Upgrade",
            .value = "websocket",
        },
    };
    try testing.expect(!core.is_upgrade_request(&no_connection));
    const expect_other = [_]core.HeaderField{
        .{
            .name = "Expect",
            .value = "banana",
        },
    };
    try testing.expect(!core.expects_continue(&expect_other));
    try testing.expect(!core.expects_continue(&.{}));
}

test "keep-alive and no-body status helpers" {
    const none = [_]core.HeaderField{};
    const close = [_]core.HeaderField{
        .{
            .name = "Connection",
            .value = "close",
        },
    };
    const keep = [_]core.HeaderField{
        .{
            .name = "Connection",
            .value = "keep-alive",
        },
    };
    try testing.expect(core.determine_keep_alive(1, 1, &none));
    try testing.expect(!core.determine_keep_alive(1, 1, &close));
    try testing.expect(core.determine_keep_alive(1, 1, &keep));
    try testing.expect(!core.determine_keep_alive(1, 0, &none));
    try testing.expect(core.determine_keep_alive(1, 0, &keep));
    try testing.expect(!core.determine_keep_alive(1, 0, &close));
    try testing.expect(!core.determine_keep_alive(0, 9, &keep));
    try testing.expect(core.determine_keep_alive(2, 0, &none));
    try testing.expect(core.is_informational_status(100));
    try testing.expect(core.is_informational_status(199));
    try testing.expect(!core.is_informational_status(200));
    try testing.expect(!core.is_informational_status(99));
    try testing.expect(core.status_has_no_body(100));
    try testing.expect(core.status_has_no_body(101));
    try testing.expect(core.status_has_no_body(204));
    try testing.expect(core.status_has_no_body(304));
    try testing.expect(!core.status_has_no_body(200));
    try testing.expect(!core.status_has_no_body(205));
    try testing.expect(core.response_has_no_body(200, "HEAD"));
    try testing.expect(core.response_has_no_body(204, "GET"));
    try testing.expect(!core.response_has_no_body(200, "GET"));
    try testing.expect(!core.response_has_no_body(200, "head"));
}

test "serializer renders status and request lines" {
    try expect_rendered(
        try core.render_status_line(testing.allocator, 1, 1, 200, null),
        "HTTP/1.1 200 OK\r\n",
    );
    try expect_rendered(
        try core.render_status_line(testing.allocator, 1, 0, 404, null),
        "HTTP/1.0 404 Not Found\r\n",
    );
    try expect_rendered(
        try core.render_status_line(testing.allocator, 1, 1, 299, null),
        "HTTP/1.1 299 \r\n",
    );
    try expect_rendered(
        try core.render_status_line(testing.allocator, 1, 1, 200, "All Good"),
        "HTTP/1.1 200 All Good\r\n",
    );
    try expect_rendered(
        try core.render_status_line(testing.allocator, 1, 1, 200, ""),
        "HTTP/1.1 200 \r\n",
    );
    try testing.expectError(
        error.InvalidStatusCode,
        core.render_status_line(testing.allocator, 1, 1, 99, null),
    );
    try testing.expectError(
        error.InvalidStatusCode,
        core.render_status_line(testing.allocator, 1, 1, 1000, null),
    );
    try testing.expectError(
        error.InvalidVersion,
        core.render_status_line(testing.allocator, 2, 0, 200, null),
    );
    try testing.expectError(
        error.InvalidVersion,
        core.render_status_line(testing.allocator, 1, 2, 200, null),
    );
    try testing.expectError(
        error.InvalidStatusMessage,
        core.render_status_line(testing.allocator, 1, 1, 200, "bad\r\nInjected: x"),
    );
    try expect_rendered(
        try core.render_request_line(testing.allocator, "GET", "/x?y=1", 1, 1),
        "GET /x?y=1 HTTP/1.1\r\n",
    );
    try expect_rendered(
        try core.render_request_line(testing.allocator, "FROBNICATE", "*", 1, 0),
        "FROBNICATE * HTTP/1.0\r\n",
    );
    try testing.expectError(
        error.InvalidMethod,
        core.render_request_line(testing.allocator, "BAD METHOD", "/", 1, 1),
    );
    try testing.expectError(
        error.InvalidMethod,
        core.render_request_line(testing.allocator, "", "/", 1, 1),
    );
    try testing.expectError(
        error.InvalidUrl,
        core.render_request_line(testing.allocator, "GET", "", 1, 1),
    );
    try testing.expectError(
        error.InvalidUrl,
        core.render_request_line(testing.allocator, "GET", "/a b", 1, 1),
    );
    try testing.expectError(
        error.InvalidUrl,
        core.render_request_line(testing.allocator, "GET", "/caf\xe9", 1, 1),
    );
    try testing.expectError(
        error.InvalidVersion,
        core.render_request_line(testing.allocator, "GET", "/", 0, 9),
    );
}

test "serializer renders header lines blocks trailers and chunks" {
    try expect_rendered(
        try core.render_header_line(testing.allocator, .{
            .name = "Content-Type",
            .value = "text/plain",
        }),
        "Content-Type: text/plain\r\n",
    );
    try expect_rendered(
        try core.render_header_line(testing.allocator, .{
            .name = "X-Empty",
            .value = "",
        }),
        "X-Empty: \r\n",
    );
    try testing.expectError(
        error.InvalidHeaderName,
        core.render_header_line(testing.allocator, .{
            .name = "Bad Name",
            .value = "v",
        }),
    );
    try testing.expectError(
        error.InvalidHeaderValue,
        core.render_header_line(testing.allocator, .{
            .name = "X-A",
            .value = "v\r\nInjected: x",
        }),
    );
    const fields = [_]core.HeaderField{
        .{
            .name = "Host",
            .value = "example.com",
        },
        .{
            .name = "Accept",
            .value = "*/*",
        },
    };
    try expect_rendered(
        try core.render_header_block(testing.allocator, &fields),
        "Host: example.com\r\nAccept: */*\r\n\r\n",
    );
    try expect_rendered(try core.render_header_block(testing.allocator, &.{}), "\r\n");
    const bad_fields = [_]core.HeaderField{
        .{
            .name = "Host",
            .value = "example.com",
        },
        .{
            .name = "Bad Name",
            .value = "v",
        },
    };
    try testing.expectError(
        error.InvalidHeaderName,
        core.render_header_block(testing.allocator, &bad_fields),
    );
    const trailers = [_]core.HeaderField{
        .{
            .name = "X-Checksum",
            .value = "abc",
        },
    };
    try expect_rendered(
        try core.render_trailers(testing.allocator, &trailers),
        "X-Checksum: abc\r\n\r\n",
    );
    try expect_rendered(try core.render_trailers(testing.allocator, &.{}), "\r\n");
    try expect_rendered(
        try core.render_final_chunk(testing.allocator, &trailers),
        "0\r\nX-Checksum: abc\r\n\r\n",
    );
    try expect_rendered(try core.render_final_chunk(testing.allocator, &.{}), "0\r\n\r\n");
    try expect_rendered(
        try core.render_chunk(testing.allocator, "hello", null),
        "5\r\nhello\r\n",
    );
    try expect_rendered(
        try core.render_chunk(testing.allocator, "0123456789", null),
        "a\r\n0123456789\r\n",
    );
    try expect_rendered(try core.render_chunk(testing.allocator, "", null), "0\r\n\r\n");
    try expect_rendered(
        try core.render_chunk(testing.allocator, "abc", "foo=bar;baz"),
        "3;foo=bar;baz\r\nabc\r\n",
    );
    try testing.expectError(
        error.InvalidChunkExtension,
        core.render_chunk(testing.allocator, "abc", "foo bar"),
    );
    try testing.expect(core.is_valid_chunk_extension("foo"));
    try testing.expect(core.is_valid_chunk_extension("foo=bar"));
    try testing.expect(core.is_valid_chunk_extension("foo=\"a b\""));
    try testing.expect(core.is_valid_chunk_extension("foo=bar;baz=qux"));
    try testing.expect(!core.is_valid_chunk_extension(""));
    try testing.expect(!core.is_valid_chunk_extension(" foo=bar"));
    try testing.expect(!core.is_valid_chunk_extension("foo=bar;"));
    try testing.expect(!core.is_valid_chunk_extension("foo="));
    try testing.expect(!core.is_valid_chunk_extension("foo=\"open"));
    try testing.expect(!core.is_valid_chunk_extension("=bar"));
}

test "parse failure message matches Node.js form" {
    const failure = core.ParseFailure{
        .reason = "Expected HTTP/, RTSP/ or ICE/",
        .code = "HPE_INVALID_CONSTANT",
    };
    try expect_rendered(
        try core.parse_failure_message(testing.allocator, failure),
        "Parse Error: Expected HTTP/, RTSP/ or ICE/",
    );
    const eof_failure = core.ParseFailure{
        .reason = "",
        .code = "HPE_INVALID_EOF_STATE",
    };
    try expect_rendered(
        try core.parse_failure_message(testing.allocator, eof_failure),
        "Parse Error",
    );
}

test "parser reads a simple request with a content-length body" {
    var parser = core.Parser.init(.{
        .kind = .request,
    });
    defer parser.deinit(testing.allocator);
    var event = try feed_next(
        &parser,
        "POST /submit?a=1 HTTP/1.1\r\nHost: example.com\r\n" ++
            "Content-Length: 5\r\nX-A: \t v w \t\r\n\r\nhello",
    );
    defer core.event_deinit(testing.allocator, &event);
    try testing.expect(event == .head);
    const head = event.head;
    try testing.expectEqual(core.ParserKind.request, head.kind);
    try testing.expectEqualStrings("POST", head.method.?);
    try testing.expectEqualStrings("/submit?a=1", head.url.?);
    try testing.expectEqual(@as(u16, 0), head.status_code);
    try testing.expect(head.status_message == null);
    try testing.expectEqual(@as(u8, 1), head.version_major);
    try testing.expectEqual(@as(u8, 1), head.version_minor);
    try testing.expectEqual(@as(usize, 3), head.headers.len);
    try testing.expectEqualStrings("Host", head.headers[0].name);
    try testing.expectEqualStrings("example.com", head.headers[0].value);
    try testing.expectEqualStrings("v w", head.headers[2].value);
    try testing.expectEqual(core.BodyFraming.content_length, head.framing);
    try testing.expectEqual(@as(?u64, 5), head.content_length);
    try testing.expect(head.keep_alive);
    try testing.expect(!head.upgrade);
    try testing.expect(!head.expect_continue);
    try expect_body(&parser, "hello");
    try expect_complete(&parser);
    try expect_none(&parser);
}

test "parser reads a request with no body and empty header values" {
    var parser = core.Parser.init(.{
        .kind = .request,
    });
    defer parser.deinit(testing.allocator);
    var event = try feed_next(
        &parser,
        "\r\nGET / HTTP/1.1\r\nHost: a\r\nX-Empty:\r\nX-Spaces: \t\r\n\r\n",
    );
    defer core.event_deinit(testing.allocator, &event);
    try testing.expect(event == .head);
    try testing.expectEqual(core.BodyFraming.none, event.head.framing);
    try testing.expectEqual(@as(usize, 3), event.head.headers.len);
    try testing.expectEqualStrings("", event.head.headers[1].value);
    try testing.expectEqualStrings("", event.head.headers[2].value);
    try expect_complete(&parser);
}

test "parser handles pipelined requests and byte at a time feeding" {
    var parser = core.Parser.init(.{
        .kind = .request,
    });
    defer parser.deinit(testing.allocator);
    const wire = "GET /one HTTP/1.1\r\nHost: a\r\n\r\n" ++
        "POST /two HTTP/1.1\r\nHost: a\r\nContent-Length: 3\r\n\r\nabc" ++
        "GET /three HTTP/1.0\r\n\r\n";
    for (wire) |byte| {
        try parser.feed(testing.allocator, &.{byte});
    }
    var first = try expect_head(&parser);
    defer core.event_deinit(testing.allocator, &first);
    try testing.expectEqualStrings("/one", first.head.url.?);
    try expect_complete(&parser);
    var second = try expect_head(&parser);
    defer core.event_deinit(testing.allocator, &second);
    try testing.expectEqualStrings("/two", second.head.url.?);
    try expect_body(&parser, "abc");
    try expect_complete(&parser);
    var third = try expect_head(&parser);
    defer core.event_deinit(testing.allocator, &third);
    try testing.expectEqualStrings("/three", third.head.url.?);
    try testing.expect(!third.head.keep_alive);
    try expect_complete(&parser);
    try expect_none(&parser);
}

test "parser splits body events at feed boundaries" {
    var parser = core.Parser.init(.{
        .kind = .request,
    });
    defer parser.deinit(testing.allocator);
    var event = try feed_next(
        &parser,
        "POST / HTTP/1.1\r\nHost: a\r\nContent-Length: 6\r\n\r\nab",
    );
    defer core.event_deinit(testing.allocator, &event);
    try testing.expect(event == .head);
    try expect_body(&parser, "ab");
    try expect_none(&parser);
    try parser.feed(testing.allocator, "cd");
    try expect_body(&parser, "cd");
    try parser.feed(testing.allocator, "efGET /next HTTP/1.1\r\nHost: a\r\n\r\n");
    try expect_body(&parser, "ef");
    try expect_complete(&parser);
    var next = try expect_head(&parser);
    defer core.event_deinit(testing.allocator, &next);
    try testing.expectEqualStrings("/next", next.head.url.?);
    try expect_complete(&parser);
}

test "parser reads chunked bodies with extensions and trailers" {
    var parser = core.Parser.init(.{
        .kind = .request,
    });
    defer parser.deinit(testing.allocator);
    var event = try feed_next(
        &parser,
        "POST / HTTP/1.1\r\nHost: a\r\nTransfer-Encoding: gzip, chunked\r\n\r\n" ++
            "3;foo=bar\r\nabc\r\n2\r\nde\r\n0\r\nX-Trailer: t\r\nX-Two: 2\r\n\r\n",
    );
    defer core.event_deinit(testing.allocator, &event);
    try testing.expect(event == .head);
    try testing.expectEqual(core.BodyFraming.chunked, event.head.framing);
    try expect_body(&parser, "abc");
    try expect_body(&parser, "de");
    var trailers = try parser.next_event(testing.allocator);
    defer core.event_deinit(testing.allocator, &trailers);
    try testing.expect(trailers == .trailers);
    try testing.expectEqual(@as(usize, 2), trailers.trailers.len);
    try testing.expectEqualStrings("X-Trailer", trailers.trailers[0].name);
    try testing.expectEqualStrings("t", trailers.trailers[0].value);
    try expect_complete(&parser);
}

test "parser reads chunked bodies split across feeds" {
    var parser = core.Parser.init(.{
        .kind = .response,
    });
    defer parser.deinit(testing.allocator);
    var event = try feed_next(
        &parser,
        "HTTP/1.1 200 OK\r\nTransfer-Encoding: Chunked\r\n\r\nA\r\n0123",
    );
    defer core.event_deinit(testing.allocator, &event);
    try testing.expect(event == .head);
    try expect_body(&parser, "0123");
    try parser.feed(testing.allocator, "456789\r");
    try expect_body(&parser, "456789");
    try expect_none(&parser);
    try parser.feed(testing.allocator, "\n0\r\n\r\n");
    try expect_complete(&parser);
}

test "parser reads responses and interim responses" {
    var parser = core.Parser.init(.{
        .kind = .response,
    });
    defer parser.deinit(testing.allocator);
    var interim = try feed_next(
        &parser,
        "HTTP/1.1 103 Early Hints\r\nLink: </style.css>; rel=preload\r\n\r\n" ++
            "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nhi",
    );
    defer core.event_deinit(testing.allocator, &interim);
    try testing.expect(interim == .head);
    try testing.expectEqual(@as(u16, 103), interim.head.status_code);
    try testing.expectEqualStrings("Early Hints", interim.head.status_message.?);
    try testing.expectEqual(core.BodyFraming.none, interim.head.framing);
    try expect_complete(&parser);
    var final = try expect_head(&parser);
    defer core.event_deinit(testing.allocator, &final);
    try testing.expectEqual(@as(u16, 200), final.head.status_code);
    try testing.expectEqualStrings("OK", final.head.status_message.?);
    try testing.expect(final.head.method == null);
    try testing.expect(final.head.url == null);
    try expect_body(&parser, "hi");
    try expect_complete(&parser);
}

test "parser frames no-body responses" {
    var parser = core.Parser.init(.{
        .kind = .response,
    });
    defer parser.deinit(testing.allocator);
    parser.expect_response("HEAD");
    var head_response = try feed_next(
        &parser,
        "HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\n" ++
            "HTTP/1.1 204 No Content\r\nContent-Length: 5\r\n\r\n" ++
            "HTTP/1.1 304 Not Modified\r\nContent-Length: 5\r\n\r\n",
    );
    defer core.event_deinit(testing.allocator, &head_response);
    try testing.expect(head_response == .head);
    try testing.expectEqual(core.BodyFraming.none, head_response.head.framing);
    try testing.expectEqual(@as(?u64, 5), head_response.head.content_length);
    try expect_complete(&parser);
    var no_content = try expect_head(&parser);
    defer core.event_deinit(testing.allocator, &no_content);
    try testing.expectEqual(@as(u16, 204), no_content.head.status_code);
    try testing.expectEqual(core.BodyFraming.none, no_content.head.framing);
    try expect_complete(&parser);
    var not_modified = try expect_head(&parser);
    defer core.event_deinit(testing.allocator, &not_modified);
    try testing.expectEqual(@as(u16, 304), not_modified.head.status_code);
    try expect_complete(&parser);
    try expect_none(&parser);
}

test "parser reads a close-delimited response body" {
    var parser = core.Parser.init(.{
        .kind = .response,
    });
    defer parser.deinit(testing.allocator);
    var event = try feed_next(&parser, "HTTP/1.0 200 OK\r\n\r\nhello ");
    defer core.event_deinit(testing.allocator, &event);
    try testing.expect(event == .head);
    try testing.expectEqual(core.BodyFraming.until_close, event.head.framing);
    try testing.expect(!event.head.keep_alive);
    try expect_body(&parser, "hello ");
    try parser.feed(testing.allocator, "world");
    try expect_body(&parser, "world");
    try expect_none(&parser);
    parser.finish();
    try expect_complete(&parser);
    try expect_none(&parser);
}

test "parser reports upgrade and CONNECT tunnels with leftover" {
    var parser = core.Parser.init(.{
        .kind = .request,
    });
    defer parser.deinit(testing.allocator);
    var event = try feed_next(
        &parser,
        "GET /chat HTTP/1.1\r\nHost: a\r\nConnection: Upgrade\r\n" ++
            "Upgrade: websocket\r\n\r\nTUNNEL-BYTES",
    );
    defer core.event_deinit(testing.allocator, &event);
    try testing.expect(event == .head);
    try testing.expect(event.head.upgrade);
    try testing.expectEqual(core.BodyFraming.tunnel, event.head.framing);
    try testing.expect(!event.head.keep_alive);
    try expect_complete(&parser);
    try expect_none(&parser);
    try testing.expectEqualStrings("TUNNEL-BYTES", parser.leftover());
    const taken = try parser.take_leftover(testing.allocator);
    defer testing.allocator.free(taken);
    try testing.expectEqualStrings("TUNNEL-BYTES", taken);
    try testing.expectEqualStrings("", parser.leftover());

    var connect_parser = core.Parser.init(.{
        .kind = .request,
    });
    defer connect_parser.deinit(testing.allocator);
    var connect = try feed_next(
        &connect_parser,
        "CONNECT example.com:443 HTTP/1.1\r\nHost: a\r\n\r\nTLS",
    );
    defer core.event_deinit(testing.allocator, &connect);
    try testing.expect(connect == .head);
    try testing.expect(connect.head.upgrade);
    try testing.expectEqualStrings("example.com:443", connect.head.url.?);
    try expect_complete(&connect_parser);
    try testing.expectEqualStrings("TLS", connect_parser.leftover());

    var response_parser = core.Parser.init(.{
        .kind = .response,
    });
    defer response_parser.deinit(testing.allocator);
    response_parser.expect_response("CONNECT");
    var tunnel = try feed_next(
        &response_parser,
        "HTTP/1.1 200 Connection Established\r\n\r\nTLS",
    );
    defer core.event_deinit(testing.allocator, &tunnel);
    try testing.expect(tunnel == .head);
    try testing.expect(tunnel.head.upgrade);
    try expect_complete(&response_parser);
    try testing.expectEqualStrings("TLS", response_parser.leftover());

    var switching_parser = core.Parser.init(.{
        .kind = .response,
    });
    defer switching_parser.deinit(testing.allocator);
    var switching = try feed_next(
        &switching_parser,
        "HTTP/1.1 101 Switching Protocols\r\nConnection: Upgrade\r\n" ++
            "Upgrade: websocket\r\n\r\nFRAMES",
    );
    defer core.event_deinit(testing.allocator, &switching);
    try testing.expect(switching == .head);
    try testing.expect(switching.head.upgrade);
    try expect_complete(&switching_parser);
    try testing.expectEqualStrings("FRAMES", switching_parser.leftover());
}

test "parser reports 100-continue expectation and keep-alive" {
    var parser = core.Parser.init(.{
        .kind = .request,
    });
    defer parser.deinit(testing.allocator);
    var event = try feed_next(
        &parser,
        "POST / HTTP/1.1\r\nHost: a\r\nExpect: 100-continue\r\n" ++
            "Content-Length: 0\r\nConnection: close\r\n\r\n",
    );
    defer core.event_deinit(testing.allocator, &event);
    try testing.expect(event == .head);
    try testing.expect(event.head.expect_continue);
    try testing.expect(!event.head.keep_alive);
    try expect_complete(&parser);

    var old_parser = core.Parser.init(.{
        .kind = .request,
    });
    defer old_parser.deinit(testing.allocator);
    var old = try feed_next(
        &old_parser,
        "GET / HTTP/1.0\r\nConnection: keep-alive\r\n\r\n",
    );
    defer core.event_deinit(testing.allocator, &old);
    try testing.expect(old == .head);
    try testing.expect(old.head.keep_alive);
    try testing.expect(!old.head.expect_continue);
    try expect_complete(&old_parser);
}

test "parser accepts HTTP/0.9 and HTTP/2.0 start lines as llhttp does" {
    var parser = core.Parser.init(.{
        .kind = .request,
    });
    defer parser.deinit(testing.allocator);
    var event = try feed_next(&parser, "GET /old\r\n\r\n");
    defer core.event_deinit(testing.allocator, &event);
    try testing.expect(event == .head);
    try testing.expectEqual(@as(u8, 0), event.head.version_major);
    try testing.expectEqual(@as(u8, 9), event.head.version_minor);
    try testing.expect(!event.head.keep_alive);
    try expect_complete(&parser);

    var two_parser = core.Parser.init(.{
        .kind = .request,
    });
    defer two_parser.deinit(testing.allocator);
    var two = try feed_next(&two_parser, "GET / HTTP/2.0\r\nHost: a\r\n\r\n");
    defer core.event_deinit(testing.allocator, &two);
    try testing.expect(two == .head);
    try testing.expectEqual(@as(u8, 2), two.head.version_major);
    try expect_complete(&two_parser);

    var rtsp_parser = core.Parser.init(.{
        .kind = .response,
    });
    defer rtsp_parser.deinit(testing.allocator);
    var rtsp = try feed_next(
        &rtsp_parser,
        "RTSP/1.0 200 OK\r\nContent-Length: 0\r\n\r\n",
    );
    defer core.event_deinit(testing.allocator, &rtsp);
    try testing.expect(rtsp == .head);
    try testing.expectEqual(@as(u16, 200), rtsp.head.status_code);
    try expect_complete(&rtsp_parser);
}

test "parser keeps the HEAD recording through interim responses" {
    var parser = core.Parser.init(.{
        .kind = .response,
    });
    defer parser.deinit(testing.allocator);
    parser.expect_response("HEAD");
    var interim = try feed_next(
        &parser,
        "HTTP/1.1 100 Continue\r\n\r\nHTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\n",
    );
    defer core.event_deinit(testing.allocator, &interim);
    try testing.expect(interim == .head);
    try testing.expectEqual(@as(u16, 100), interim.head.status_code);
    try expect_complete(&parser);
    var final = try expect_head(&parser);
    defer core.event_deinit(testing.allocator, &final);
    try testing.expectEqual(core.BodyFraming.none, final.head.framing);
    try expect_complete(&parser);
}

test "parser request failures carry llhttp reasons and codes" {
    try expect_parse_failure(
        .request,
        "FROBNICATE / HTTP/1.1\r\nHost: a\r\n\r\n",
        "Invalid method encountered",
        "HPE_INVALID_METHOD",
    );
    try expect_parse_failure(
        .request,
        "get / HTTP/1.1\r\nHost: a\r\n\r\n",
        "Invalid method encountered",
        "HPE_INVALID_METHOD",
    );
    try expect_parse_failure(
        .request,
        "G@T / HTTP/1.1\r\nHost: a\r\n\r\n",
        "Invalid method encountered",
        "HPE_INVALID_METHOD",
    );
    try expect_parse_failure(
        .request,
        "GET\t/ HTTP/1.1\r\nHost: a\r\n\r\n",
        "Expected space after method",
        "HPE_INVALID_METHOD",
    );
    try expect_parse_failure(
        .request,
        "PRI * HTTP/2.0\r\n\r\n",
        "Pause on PRI/Upgrade",
        "HPE_PAUSED_H2_UPGRADE",
    );
    try expect_parse_failure(
        .request,
        "GET  HTTP/1.1\r\nHost: a\r\n\r\n",
        "Unexpected char in url schema",
        "HPE_INVALID_URL",
    );
    try expect_parse_failure(
        .request,
        "GET /x\x01y HTTP/1.1\r\nHost: a\r\n\r\n",
        "Invalid char in url path",
        "HPE_INVALID_URL",
    );
    try expect_parse_failure(
        .request,
        "GET / HTTP/1.2\r\nHost: a\r\n\r\n",
        "Invalid HTTP version",
        "HPE_INVALID_VERSION",
    );
    try expect_parse_failure(
        .request,
        "GET / HTTP/12.34\r\nHost: a\r\n\r\n",
        "Expected dot",
        "HPE_INVALID_VERSION",
    );
    try expect_parse_failure(
        .request,
        "GET / HTTP/1\r\nHost: a\r\n\r\n",
        "Expected dot",
        "HPE_INVALID_VERSION",
    );
    try expect_parse_failure(
        .request,
        "GET / HTTP/1.1\nHost: a\n\n",
        "Expected CRLF after version",
        "HPE_INVALID_VERSION",
    );
    try expect_parse_failure(
        .request,
        "GET / HTTP/1.1\r\nHost a\r\n\r\n",
        "Invalid header token",
        "HPE_INVALID_HEADER_TOKEN",
    );
    try expect_parse_failure(
        .request,
        "GET / HTTP/1.1\r\nHost : a\r\n\r\n",
        "Invalid header token",
        "HPE_INVALID_HEADER_TOKEN",
    );
    try expect_parse_failure(
        .request,
        "GET / HTTP/1.1\r\nHost: a\r\nX-A: one\r\n two\r\n\r\n",
        "Unexpected whitespace after header value",
        "HPE_INVALID_HEADER_TOKEN",
    );
    try expect_parse_failure(
        .request,
        "GET / HTTP/1.1\r\nHost: a\r\nX-A: a\x01b\r\n\r\n",
        "Invalid header value char",
        "HPE_INVALID_HEADER_TOKEN",
    );
    try expect_parse_failure(
        .request,
        "GET / HTTP/1.1\r\nHost: a\r\nX-A: a\x7fb\r\n\r\n",
        "Invalid header value char",
        "HPE_INVALID_HEADER_TOKEN",
    );
    try expect_parse_failure(
        .request,
        "POST / HTTP/1.1\r\nHost: a\r\nContent-Length: 3\r\n" ++
            "Content-Length: 3\r\n\r\nabc",
        "Duplicate Content-Length",
        "HPE_UNEXPECTED_CONTENT_LENGTH",
    );
    try expect_parse_failure(
        .request,
        "POST / HTTP/1.1\r\nHost: a\r\nContent-Length: 3, 3\r\n\r\nabc",
        "Invalid character in Content-Length",
        "HPE_INVALID_CONTENT_LENGTH",
    );
    try expect_parse_failure(
        .request,
        "POST / HTTP/1.1\r\nHost: a\r\nContent-Length: +3\r\n\r\nabc",
        "Invalid character in Content-Length",
        "HPE_INVALID_CONTENT_LENGTH",
    );
    try expect_parse_failure(
        .request,
        "POST / HTTP/1.1\r\nHost: a\r\n" ++
            "Content-Length: 99999999999999999999999\r\n\r\nabc",
        "Content-Length overflow",
        "HPE_INVALID_CONTENT_LENGTH",
    );
    try expect_parse_failure(
        .request,
        "POST / HTTP/1.1\r\nHost: a\r\nTransfer-Encoding: chunked\r\n" ++
            "Content-Length: 3\r\n\r\n",
        "Content-Length can't be present with Transfer-Encoding",
        "HPE_INVALID_CONTENT_LENGTH",
    );
    try expect_parse_failure(
        .request,
        "POST / HTTP/1.1\r\nHost: a\r\nTransfer-Encoding: gzip\r\n\r\nabc",
        "Request has invalid `Transfer-Encoding`",
        "HPE_INVALID_TRANSFER_ENCODING",
    );
    try expect_parse_failure(
        .request,
        "POST / HTTP/1.1\r\nHost: a\r\nTransfer-Encoding: chunked, gzip\r\n\r\n",
        "Invalid `Transfer-Encoding` header value",
        "HPE_INVALID_TRANSFER_ENCODING",
    );
}

test "parser chunk failures carry llhttp reasons and codes" {
    const head = "POST / HTTP/1.1\r\nHost: a\r\nTransfer-Encoding: chunked\r\n\r\n";
    var parser = core.Parser.init(.{
        .kind = .request,
    });
    defer parser.deinit(testing.allocator);
    var event = try feed_next(&parser, head ++ "Z\r\nabc\r\n");
    defer core.event_deinit(testing.allocator, &event);
    try testing.expect(event == .head);
    var failure = try parser.next_event(testing.allocator);
    defer core.event_deinit(testing.allocator, &failure);
    try testing.expect(failure == .parse_error);
    try testing.expectEqualStrings(
        "Invalid character in chunk size",
        failure.parse_error.reason,
    );
    try testing.expectEqualStrings("HPE_INVALID_CHUNK_SIZE", failure.parse_error.code);

    var extension_parser = core.Parser.init(.{
        .kind = .request,
    });
    defer extension_parser.deinit(testing.allocator);
    var extension_head = try feed_next(&extension_parser, head ++ "3; foo=bar\r\nabc\r\n");
    defer core.event_deinit(testing.allocator, &extension_head);
    try testing.expect(extension_head == .head);
    var extension_failure = try extension_parser.next_event(testing.allocator);
    defer core.event_deinit(testing.allocator, &extension_failure);
    try testing.expect(extension_failure == .parse_error);
    try testing.expectEqualStrings(
        "Invalid character in chunk extensions",
        extension_failure.parse_error.reason,
    );
    try testing.expectEqualStrings("HPE_STRICT", extension_failure.parse_error.code);

    var crlf_parser = core.Parser.init(.{
        .kind = .request,
    });
    defer crlf_parser.deinit(testing.allocator);
    var crlf_head = try feed_next(&crlf_parser, head ++ "3\r\nabcXX0\r\n\r\n");
    defer core.event_deinit(testing.allocator, &crlf_head);
    try testing.expect(crlf_head == .head);
    try expect_body(&crlf_parser, "abc");
    var crlf_failure = try crlf_parser.next_event(testing.allocator);
    defer core.event_deinit(testing.allocator, &crlf_failure);
    try testing.expect(crlf_failure == .parse_error);
    try testing.expectEqualStrings(
        "Expected LF after chunk data",
        crlf_failure.parse_error.reason,
    );
    try testing.expectEqualStrings("HPE_STRICT", crlf_failure.parse_error.code);
}

test "parser response failures carry llhttp reasons and codes" {
    try expect_parse_failure(
        .response,
        "HELLO\r\n\r\n",
        "Expected HTTP/, RTSP/ or ICE/",
        "HPE_INVALID_CONSTANT",
    );
    try expect_parse_failure(
        .response,
        "HTTP/1.1 99 Weird\r\nContent-Length: 0\r\n\r\n",
        "Invalid status code",
        "HPE_INVALID_STATUS",
    );
    try expect_parse_failure(
        .response,
        "HTTP/1.1 1000 Weird\r\nContent-Length: 0\r\n\r\n",
        "Invalid response status",
        "HPE_INVALID_STATUS",
    );
    try expect_parse_failure(
        .response,
        "HTTP/1.3 200 OK\r\nContent-Length: 0\r\n\r\n",
        "Invalid HTTP version",
        "HPE_INVALID_VERSION",
    );
    var parser = core.Parser.init(.{
        .kind = .response,
    });
    defer parser.deinit(testing.allocator);
    var event = try feed_next(
        &parser,
        "HTTP/1.1 204 No Content\r\nContent-Length: 5\r\n\r\nhello",
    );
    defer core.event_deinit(testing.allocator, &event);
    try testing.expect(event == .head);
    try expect_complete(&parser);
    var failure = try parser.next_event(testing.allocator);
    defer core.event_deinit(testing.allocator, &failure);
    try testing.expect(failure == .parse_error);
    try testing.expectEqualStrings(
        "Expected HTTP/, RTSP/ or ICE/",
        failure.parse_error.reason,
    );
}

test "parser enforces the head size limit" {
    var parser = core.Parser.init(.{
        .kind = .request,
        .max_header_size = 64,
    });
    defer parser.deinit(testing.allocator);
    var event = try feed_next(
        &parser,
        "GET / HTTP/1.1\r\nHost: a\r\nX-Long: " ++ "a" ** 64 ++ "\r\n\r\n",
    );
    defer core.event_deinit(testing.allocator, &event);
    try testing.expect(event == .parse_error);
    try testing.expectEqualStrings("Header overflow", event.parse_error.reason);
    try testing.expectEqualStrings("HPE_HEADER_OVERFLOW", event.parse_error.code);

    var partial_parser = core.Parser.init(.{
        .kind = .request,
        .max_header_size = 32,
    });
    defer partial_parser.deinit(testing.allocator);
    var partial = try feed_next(&partial_parser, "GET /" ++ "a" ** 64);
    defer core.event_deinit(testing.allocator, &partial);
    try testing.expect(partial == .parse_error);
    try testing.expectEqualStrings("Header overflow", partial.parse_error.reason);

    var default_parser = core.Parser.init(.{
        .kind = .request,
        .max_header_size = 0,
    });
    defer default_parser.deinit(testing.allocator);
    try testing.expectEqual(core.max_header_size_default, default_parser.max_header_size);
    try testing.expectEqual(@as(u32, 16384), core.max_header_size_default);
    try testing.expectEqual(@as(u32, 1000), core.max_header_pairs_default);
}

test "parser drops header pairs past the pair limit but frames with them" {
    var parser = core.Parser.init(.{
        .kind = .request,
        .max_header_pairs = 2,
    });
    defer parser.deinit(testing.allocator);
    var event = try feed_next(
        &parser,
        "POST / HTTP/1.1\r\nHost: a\r\nX-One: 1\r\nContent-Length: 3\r\n\r\nabc",
    );
    defer core.event_deinit(testing.allocator, &event);
    try testing.expect(event == .head);
    try testing.expectEqual(@as(usize, 2), event.head.headers.len);
    try testing.expectEqual(core.BodyFraming.content_length, event.head.framing);
    try expect_body(&parser, "abc");
    try expect_complete(&parser);

    var unlimited_parser = core.Parser.init(.{
        .kind = .request,
        .max_header_pairs = 0,
    });
    defer unlimited_parser.deinit(testing.allocator);
    var unlimited = try feed_next(
        &unlimited_parser,
        "GET / HTTP/1.1\r\nHost: a\r\nX-One: 1\r\nX-Two: 2\r\n\r\n",
    );
    defer core.event_deinit(testing.allocator, &unlimited);
    try testing.expect(unlimited == .head);
    try testing.expectEqual(@as(usize, 3), unlimited.head.headers.len);
    try expect_complete(&unlimited_parser);
}

test "parser lenient mode accepts folded and bare line feed input" {
    var parser = core.Parser.init(.{
        .kind = .request,
        .lenient = true,
    });
    defer parser.deinit(testing.allocator);
    var event = try feed_next(
        &parser,
        "GET / HTTP/1.1\nHost : a\nX-A: one\n two\nX-B: a\x01b\n\n",
    );
    defer core.event_deinit(testing.allocator, &event);
    try testing.expect(event == .head);
    try testing.expectEqual(@as(usize, 3), event.head.headers.len);
    try testing.expectEqualStrings("a", event.head.headers[0].value);
    try testing.expectEqualStrings("one two", event.head.headers[1].value);
    try testing.expectEqualStrings("a\x01b", event.head.headers[2].value);
    try expect_complete(&parser);
}

test "parser end of file handling" {
    var empty_parser = core.Parser.init(.{
        .kind = .request,
    });
    defer empty_parser.deinit(testing.allocator);
    empty_parser.finish();
    try expect_none(&empty_parser);

    var headers_parser = core.Parser.init(.{
        .kind = .request,
    });
    defer headers_parser.deinit(testing.allocator);
    try headers_parser.feed(testing.allocator, "GET / HTTP/1.1\r\nHost: a\r\n");
    try expect_none(&headers_parser);
    headers_parser.finish();
    var headers_failure = try headers_parser.next_event(testing.allocator);
    defer core.event_deinit(testing.allocator, &headers_failure);
    try testing.expect(headers_failure == .parse_error);
    try testing.expectEqualStrings("", headers_failure.parse_error.reason);
    try testing.expectEqualStrings(
        "HPE_INVALID_EOF_STATE",
        headers_failure.parse_error.code,
    );

    var body_parser = core.Parser.init(.{
        .kind = .request,
    });
    defer body_parser.deinit(testing.allocator);
    var body_head = try feed_next(
        &body_parser,
        "POST / HTTP/1.1\r\nHost: a\r\nContent-Length: 5\r\n\r\nab",
    );
    defer core.event_deinit(testing.allocator, &body_head);
    try testing.expect(body_head == .head);
    try expect_body(&body_parser, "ab");
    body_parser.finish();
    var body_failure = try body_parser.next_event(testing.allocator);
    defer core.event_deinit(testing.allocator, &body_failure);
    try testing.expect(body_failure == .parse_error);
    try testing.expectEqualStrings("HPE_INVALID_EOF_STATE", body_failure.parse_error.code);
}

test "parser reset and event deinit are safe to repeat" {
    var parser = core.Parser.init(.{
        .kind = .request,
        .max_header_size = 128,
    });
    defer parser.deinit(testing.allocator);
    var failure = try feed_next(&parser, "NOPE / HTTP/1.1\r\n\r\n");
    defer core.event_deinit(testing.allocator, &failure);
    try testing.expect(failure == .parse_error);
    core.event_deinit(testing.allocator, &failure);
    try testing.expect(failure == .none);
    parser.reset(testing.allocator);
    try testing.expectEqual(@as(u32, 128), parser.max_header_size);
    var event = try feed_next(&parser, "GET / HTTP/1.1\r\nHost: a\r\n\r\n");
    defer core.event_deinit(testing.allocator, &event);
    try testing.expect(event == .head);
    try expect_complete(&parser);
    var none_event: core.Event = .none;
    core.event_deinit(testing.allocator, &none_event);
    try testing.expect(none_event == .none);
}

test "header pairs deinit frees an owned list" {
    const pairs = try testing.allocator.alloc(core.HeaderPair, 2);
    pairs[0] = .{
        .name = try testing.allocator.dupe(u8, "X-One"),
        .value = try testing.allocator.dupe(u8, "1"),
    };
    pairs[1] = .{
        .name = try testing.allocator.dupe(u8, "X-Two"),
        .value = try testing.allocator.dupe(u8, "2"),
    };
    core.header_pairs_deinit(testing.allocator, pairs);
    const empty = try testing.allocator.alloc(core.HeaderPair, 0);
    core.header_pairs_deinit(testing.allocator, empty);
}

//
// Renders a status line and frees it, for the allocation failure sweep.
//
fn render_status_and_free(gpa: Allocator) !void {
    assert(core.status_codes.len == 63);
    assert(core.methods.len == 35);
    const rendered = try core.render_status_line(gpa, 1, 1, 200, null);
    gpa.free(rendered);
}

//
// Renders a request line and frees it, for the allocation failure sweep.
//
fn render_request_and_free(gpa: Allocator) !void {
    assert(core.methods.len == 35);
    assert(core.status_codes.len == 63);
    const rendered = try core.render_request_line(gpa, "GET", "/path", 1, 1);
    gpa.free(rendered);
}

//
// Renders a header block and frees it, for the allocation failure sweep.
//
fn render_block_and_free(gpa: Allocator) !void {
    assert(core.max_header_size_default == 16384);
    assert(core.max_header_pairs_default == 1000);
    const fields = [_]core.HeaderField{
        .{
            .name = "Host",
            .value = "example.com",
        },
        .{
            .name = "Accept",
            .value = "*/*",
        },
    };
    const rendered = try core.render_header_block(gpa, &fields);
    gpa.free(rendered);
}

//
// Renders a chunk with trailers and frees both, for the allocation failure
// sweep.
//
fn render_chunk_and_free(gpa: Allocator) !void {
    assert(core.hex_digit_value('a') == 10);
    assert(core.is_valid_chunk_extension("foo=bar"));
    const chunk = try core.render_chunk(gpa, "hello", "foo=bar");
    defer gpa.free(chunk);
    const trailers = [_]core.HeaderField{
        .{
            .name = "X-Trailer",
            .value = "t",
        },
    };
    const final = try core.render_final_chunk(gpa, &trailers);
    gpa.free(final);
}

//
// Joins header values and frees the result, for the allocation failure
// sweep.
//
fn join_and_free(gpa: Allocator) !void {
    assert(core.known_fields.len == 37);
    assert(core.methods.len == 35);
    const joined = try core.join_header_values(gpa, "accept", &.{ "a", "b" }, false);
    gpa.free(joined.?);
}

//
// Builds a parse failure message and frees it, for the allocation failure
// sweep.
//
fn message_and_free(gpa: Allocator) !void {
    assert(core.methods.len == 35);
    assert(core.status_codes.len == 63);
    const failure = core.ParseFailure{
        .reason = "Header overflow",
        .code = "HPE_HEADER_OVERFLOW",
    };
    const message = try core.parse_failure_message(gpa, failure);
    gpa.free(message);
}

//
// Parses a chunked request with trailers through every event and frees
// each one, for the allocation failure sweep. The parser is freed on every
// path, including the path where an allocation fails part way through.
//
fn parse_and_free(gpa: Allocator) !void {
    assert(core.methods.len == 35);
    assert(core.status_codes.len == 63);
    var parser = core.Parser.init(.{
        .kind = .request,
    });
    defer parser.deinit(gpa);
    try parser.feed(
        gpa,
        "POST / HTTP/1.1\r\nHost: a\r\nTransfer-Encoding: chunked\r\n\r\n" ++
            "3\r\nabc\r\n0\r\nX-Trailer: t\r\n\r\n",
    );
    var steps: u32 = 0;
    while (steps < 16) {
        steps += 1;
        var event = try parser.next_event(gpa);
        const is_none = event == .none;
        core.event_deinit(gpa, &event);
        if (is_none) {
            break;
        }
    }
    assert(steps <= 16);
}

//
// Takes parser leftover and frees it, for the allocation failure sweep.
//
fn take_leftover_and_free(gpa: Allocator) !void {
    assert(core.methods.len == 35);
    assert(core.status_codes.len == 63);
    var parser = core.Parser.init(.{
        .kind = .request,
    });
    defer parser.deinit(gpa);
    try parser.feed(gpa, "CONNECT example.com:443 HTTP/1.1\r\nHost: a\r\n\r\nTLS");
    var event = try parser.next_event(gpa);
    core.event_deinit(gpa, &event);
    var complete = try parser.next_event(gpa);
    core.event_deinit(gpa, &complete);
    const leftover = try parser.take_leftover(gpa);
    gpa.free(leftover);
}

test "allocation failure at every allocation point" {
    try testing.checkAllAllocationFailures(testing.allocator, render_status_and_free, .{});
    try testing.checkAllAllocationFailures(testing.allocator, render_request_and_free, .{});
    try testing.checkAllAllocationFailures(testing.allocator, render_block_and_free, .{});
    try testing.checkAllAllocationFailures(testing.allocator, render_chunk_and_free, .{});
    try testing.checkAllAllocationFailures(testing.allocator, join_and_free, .{});
    try testing.checkAllAllocationFailures(testing.allocator, message_and_free, .{});
    try testing.checkAllAllocationFailures(testing.allocator, parse_and_free, .{});
    try testing.checkAllAllocationFailures(
        testing.allocator,
        take_leftover_and_free,
        .{},
    );
}

test "internal helpers read lines versions and framing notes directly" {
    var output: std.ArrayList(u8) = .empty;
    defer output.deinit(testing.allocator);
    try core.__append_bytes(testing.allocator, &output, "x");
    try core.__append_version(testing.allocator, &output, 1, 1);
    try core.__append_header_line(testing.allocator, &output, .{
        .name = "X-A",
        .value = "v",
    });
    try testing.expectEqualStrings("xHTTP/1.1X-A: v\r\n", output.items);
    try testing.expectError(
        error.InvalidVersion,
        core.__append_version(testing.allocator, &output, 2, 0),
    );
    try testing.expectError(
        error.InvalidHeaderName,
        core.__append_header_line(testing.allocator, &output, .{
            .name = "Bad Name",
            .value = "v",
        }),
    );

    const version = core.__read_version("1.1 rest");
    try testing.expect(version.failure == null);
    try testing.expectEqual(@as(u8, 1), version.major);
    try testing.expectEqual(@as(u8, 1), version.minor);
    try testing.expectEqual(@as(u64, 3), version.rest_index);
    try testing.expect(core.__read_version("1.2").failure != null);
    try testing.expect(core.__read_version("12").failure != null);
    try testing.expect(core.__read_version("x.1").failure != null);

    var parser = core.Parser.init(.{
        .kind = .request,
    });
    defer parser.deinit(testing.allocator);
    try parser.feed(testing.allocator, "GET / HTTP/1.1\r\nHost: a\r\n");
    const line = core.__peek_line(&parser).?;
    try testing.expectEqualStrings("GET / HTTP/1.1", line.text);
    try testing.expect(!line.bare_lf);
    try testing.expect(core.__partial_start_failure(&parser) == null);
    const start_outcome = try core.__read_start_line(&parser, testing.allocator);
    try testing.expect(start_outcome == null);
    try testing.expectEqual(core.ParserState.headers, parser.state);
    const header_outcome = try core.__read_header_line(&parser, testing.allocator, false);
    try testing.expect(header_outcome == null);
    try testing.expectEqual(@as(usize, 1), parser.pending_headers.items.len);
    const collected = try core.__collect_pair(&parser, testing.allocator, false, "X-A", "v");
    try testing.expect(collected);
    try testing.expectEqual(@as(usize, 2), parser.pending_headers.items.len);
    try testing.expect(core.__note_header(&parser, "Content-Length", "3") == null);
    try testing.expect(parser.content_length_seen);
    const duplicate = core.__note_header(&parser, "Content-Length", "3").?;
    try testing.expectEqualStrings("Duplicate Content-Length", duplicate.reason);
    var head_event = try core.__finish_head(&parser, testing.allocator);
    defer core.event_deinit(testing.allocator, &head_event);
    try testing.expect(head_event == .head);
    try testing.expectEqual(core.BodyFraming.content_length, head_event.head.framing);
    core.__clear_message(&parser, testing.allocator);
    core.__free_pending(&parser, testing.allocator);
    try testing.expect(parser.pending_method == null);

    var garbage_parser = core.Parser.init(.{
        .kind = .response,
    });
    defer garbage_parser.deinit(testing.allocator);
    try garbage_parser.feed(testing.allocator, "HELLO");
    const partial = core.__partial_start_failure(&garbage_parser).?;
    try testing.expectEqualStrings("Expected HTTP/, RTSP/ or ICE/", partial.reason);

    var request_parser = core.Parser.init(.{
        .kind = .request,
    });
    defer request_parser.deinit(testing.allocator);
    const request_failure = try core.__read_request_line(
        &request_parser,
        testing.allocator,
        "GET /x HTTP/1.1",
    );
    try testing.expect(request_failure == null);
    try testing.expectEqualStrings("GET", request_parser.pending_method.?);
    core.__clear_message(&request_parser, testing.allocator);

    var status_parser = core.Parser.init(.{
        .kind = .response,
    });
    defer status_parser.deinit(testing.allocator);
    const status_failure = try core.__read_status_line(
        &status_parser,
        testing.allocator,
        "HTTP/1.1 200 OK",
    );
    try testing.expect(status_failure == null);
    try testing.expectEqual(@as(u16, 200), status_parser.pending_status_code);
    core.__clear_message(&status_parser, testing.allocator);
}

test "internal helpers read body pieces and failures directly" {
    var parser = core.Parser.init(.{
        .kind = .request,
    });
    defer parser.deinit(testing.allocator);
    try parser.feed(testing.allocator, "abcdef");
    core.__consume(&parser, 2);
    try testing.expectEqualStrings("cdef", parser.leftover());
    core.__compact(&parser);
    try testing.expectEqualStrings("cdef", parser.leftover());
    try testing.expectEqual(@as(u64, 0), parser.buffer_offset);
    parser.state = .body_content_length;
    parser.body_remaining = 3;
    var piece = (try core.__read_body_piece(&parser, testing.allocator)).?;
    defer core.event_deinit(testing.allocator, &piece);
    try testing.expectEqualStrings("cde", piece.body);
    try testing.expect(parser.complete_pending);

    var close_parser = core.Parser.init(.{
        .kind = .response,
    });
    defer close_parser.deinit(testing.allocator);
    try close_parser.feed(testing.allocator, "tail");
    close_parser.state = .body_until_close;
    var close_piece = (try core.__read_close_body_piece(&close_parser, testing.allocator)).?;
    defer core.event_deinit(testing.allocator, &close_piece);
    try testing.expectEqualStrings("tail", close_piece.body);

    var chunk_parser = core.Parser.init(.{
        .kind = .request,
    });
    defer chunk_parser.deinit(testing.allocator);
    try chunk_parser.feed(testing.allocator, "3\r\nabc\r\n0\r\n\r\n");
    chunk_parser.state = .body_chunk_size;
    const size_outcome = try core.__read_chunk_size(&chunk_parser, testing.allocator);
    try testing.expect(size_outcome == null);
    try testing.expectEqual(core.ParserState.body_chunk_data, chunk_parser.state);
    var chunk_piece = (try core.__read_chunk_piece(&chunk_parser, testing.allocator)).?;
    defer core.event_deinit(testing.allocator, &chunk_piece);
    try testing.expectEqualStrings("abc", chunk_piece.body);
    const crlf_outcome = try core.__read_chunk_crlf(&chunk_parser, testing.allocator);
    try testing.expect(crlf_outcome == null);
    try testing.expectEqual(core.ParserState.body_chunk_size, chunk_parser.state);

    var fail_parser = core.Parser.init(.{
        .kind = .request,
    });
    defer fail_parser.deinit(testing.allocator);
    var failure = core.__fail(&fail_parser, testing.allocator, "Reason", "HPE_TEST");
    defer core.event_deinit(testing.allocator, &failure);
    try testing.expect(failure == .parse_error);
    try testing.expectEqual(core.ParserState.failed, fail_parser.state);

    var eof_parser = core.Parser.init(.{
        .kind = .request,
    });
    defer eof_parser.deinit(testing.allocator);
    eof_parser.finish();
    var eof_failure = core.__fail_eof(&eof_parser, testing.allocator);
    defer core.event_deinit(testing.allocator, &eof_failure);
    try testing.expectEqualStrings("HPE_INVALID_EOF_STATE", eof_failure.parse_error.code);

    var overflow_parser = core.Parser.init(.{
        .kind = .request,
    });
    defer overflow_parser.deinit(testing.allocator);
    var overflow = core.__fail_header_overflow(&overflow_parser, testing.allocator);
    defer core.event_deinit(testing.allocator, &overflow);
    try testing.expectEqualStrings("Header overflow", overflow.parse_error.reason);
}
