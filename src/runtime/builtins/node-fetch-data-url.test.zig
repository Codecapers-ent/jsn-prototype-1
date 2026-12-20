//
// Tests node-fetch-data-url.zig: the MIME type parser and serializer, the HTTP quoted
// string reader, percent decoding, forgiving base64, header value splitting and the
// MIME type extraction of a Content-Type list, against undici's results.
//

const std = @import("std");
const data_url = @import("node-fetch-data-url.zig");
const node_shared = @import("node-shared.zig");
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

fn serialized(rt: *Runtime, input: []const u8) !?Value {
    const record = try data_url.parse_mime_type_value(rt, text(rt, input)) orelse return null;
    return try data_url.serialize_mime_type(rt, record);
}

fn expect_serialized(rt: *Runtime, input: []const u8, expected: []const u8) !void {
    const result = (try serialized(rt, input)).?;
    try testing.expect(string.equals_latin1(rt, result, expected));
}

test "MIME types parse and serialize as undici's do" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try expect_serialized(rt, " Text/HTML ; Charset=\"utf-8\" ; x=1", "text/html;charset=utf-8;x=1");
    try expect_serialized(rt, "a/b;k=\"v w\\\\\\\"\"", "a/b;k=\"v w\\\\\\\"\"");
    try expect_serialized(rt, "a/b;bad name=1;k=;=v;k2", "a/b");
    try expect_serialized(rt, "a/b;k=1;k=2", "a/b;k=1");
    try expect_serialized(rt, "a/b;k=\"open", "a/b;k=open");
    try expect_serialized(rt, "a/b;k=\"x\\", "a/b;k=\"x\\\\\"");
    try testing.expect((try serialized(rt, "nosubtype")) == null);
    try testing.expect((try serialized(rt, "a/")) == null);
    try testing.expect((try serialized(rt, "a b/c")) == null);
    try testing.expect((try serialized(rt, "/c")) == null);
}

test "percent decoding, forgiving base64 and the base64 suffix" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const gpa = runtime_state.system_allocator(rt);
    const decoded = data_url.percent_decode(rt, "a%20b%zz%4");
    defer gpa.free(decoded);
    try testing.expectEqualStrings("a b%zz%4", decoded);
    const units = [_]u16{ 'a', 'G', 'V', 's', ' ', 'b', 'G', '8', '=' };
    const base64 = data_url.forgiving_base64(rt, &units).?;
    defer gpa.free(base64);
    try testing.expectEqualStrings("hello", base64);
    try testing.expect(data_url.forgiving_base64(rt, &[_]u16{ 'a', 'b', 'c', 'd', 'e' }) == null);
    try testing.expect(data_url.forgiving_base64(rt, &[_]u16{ 'a', '*', 'c', 'd' }) == null);
    try testing.expect(data_url.forgiving_base64(rt, &[_]u16{ 'a', 0x100 }) == null);
    try testing.expect(data_url.ends_with_base64(&[_]u16{ 't', ';', ' ', 'B', 'a', 'S', 'e', '6', '4' }));
    try testing.expect(!data_url.ends_with_base64(&[_]u16{ 't', 'b', 'a', 's', 'e', '6', '4' }));
    const utf8 = data_url.utf8_of_units(rt, &[_]u16{ 0xe9, 0xd83d, 0xde00, 0xd800 });
    defer gpa.free(utf8);
    try testing.expectEqualStrings("\xc3\xa9\xf0\x9f\x98\x80\xef\xbf\xbd", utf8);
}

test "header values split on commas outside quotes and MIME types are extracted" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const values = try data_url.getting_decoding_splitting(rt, text(rt, " a , \"b,c\" d ,e"));
    try testing.expectEqual(@as(u64, 3), try node_shared.array_length(rt, values));
    try testing.expect(string.equals_latin1(rt, try node_shared.array_at(rt, values, 1), "\"b,c\" d"));
    const extracted = (try data_url.extract_mime_type(rt, text(rt, "text/html;charset=gbk, */*, text/html"))).?;
    try testing.expect(string.equals_latin1(rt, try data_url.serialize_mime_type(rt, extracted), "text/html;charset=gbk"));
    const changed = (try data_url.extract_mime_type(rt, text(rt, "text/html;charset=gbk, text/plain"))).?;
    try testing.expect(string.equals_latin1(rt, try data_url.serialize_mime_type(rt, changed), "text/plain"));
    try testing.expect((try data_url.extract_mime_type(rt, text(rt, "nothing"))) == null);
    try testing.expect((try data_url.extract_mime_type(rt, value_module.null_value)) == null);
}
