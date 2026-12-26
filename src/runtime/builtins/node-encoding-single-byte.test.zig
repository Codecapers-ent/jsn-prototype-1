//
// Tests node-encoding-single-byte.zig, node:internal/encoding/single-byte: the tables
// unpacked as getEncoding unpacks them, the supported set, and the decoders
// createSinglebyteDecoder makes and caches, through the native module harness.
//

const std = @import("std");
const function = @import("../function.zig");
const node_encoding_util_test = @import("node-encoding-util.test.zig");
const node_encoding_util = @import("node-encoding-util.zig");
const node_modules_test = @import("node-modules.test.zig");
const node_shared = @import("node-shared.zig");
const single_byte = @import("node-encoding-single-byte.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;
const text = test_runtime.text;

//
// Returns the code points the table of `name` gives its 256 bytes.
//
fn table_of(name: []const u8) [256]u16 {
    var map: [256]u16 = undefined;
    single_byte.unpack_table(single_byte.table_index(name).?, &map);
    return map;
}

test "the tables unpack to the Encoding Standard's code points" {
    try testing.expectEqual(@as(usize, 27), single_byte.encodings.len);
    const windows_1252 = table_of("windows-1252");
    try testing.expectEqual(@as(u16, 0x41), windows_1252[0x41]);
    try testing.expectEqual(@as(u16, 0x20ac), windows_1252[0x80]);
    try testing.expectEqual(@as(u16, 0x81), windows_1252[0x81]);
    try testing.expectEqual(@as(u16, 0x178), windows_1252[0x9f]);
    try testing.expectEqual(@as(u16, 0xff), windows_1252[0xff]);
    const koi8_r = table_of("koi8-r");
    try testing.expectEqual(@as(u16, 0x2500), koi8_r[0x80]);
    try testing.expectEqual(@as(u16, 0x42a), koi8_r[0xff]);
    // iso-8859-3 leaves 0xa5 unmapped, and windows-1252 maps every byte.
    try testing.expectEqual(@as(u16, 0xfffd), table_of("iso-8859-3")[0xa5]);
    try testing.expect(single_byte.has_unmapped(single_byte.table_index("iso-8859-3").?));
    try testing.expect(!single_byte.has_unmapped(single_byte.table_index("windows-1252").?));
    var user: [256]u16 = undefined;
    single_byte.user_defined_table(&user);
    try testing.expectEqual(@as(u16, 0x7f), user[0x7f]);
    try testing.expectEqual(@as(u16, 0xf780), user[0x80]);
    try testing.expectEqual(@as(u16, 0xf7ff), user[0xff]);
    try testing.expect(single_byte.is_supported("iso-8859-8-i"));
    try testing.expect(single_byte.is_supported("x-user-defined"));
    try testing.expect(!single_byte.is_supported("utf-8"));
    try testing.expect(single_byte.table_index("gbk") == null);
}

test "the module's exports check, unpack and decode as single-byte.js does" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const path = "node:internal/encoding/single-byte";
    const is_single = modules.export_of(path, "isSinglebyteEncoding");
    try testing.expectEqual(value_module.true_value, try function.call(rt, is_single, undefined_value, &.{text(rt, "koi8-u")}));
    try testing.expectEqual(value_module.false_value, try function.call(rt, is_single, undefined_value, &.{text(rt, "utf-16le")}));
    try testing.expectEqual(value_module.false_value, try function.call(rt, is_single, undefined_value, &.{value_module.from_number(1)}));
    const get_encoding = modules.export_of(path, "getEncoding");
    const map = try function.call(rt, get_encoding, undefined_value, &.{text(rt, "windows-1252")});
    try testing.expectEqual(@as(usize, 512), node_encoding_util.view_bytes(map).len);
    const missing = test_runtime.outcome_of(rt, function.call(rt, get_encoding, undefined_value, &.{text(rt, "nope")}));
    try testing.expect(missing == .thrown);
    const create = modules.export_of(path, "createSinglebyteDecoder");
    const loose = try function.call(rt, create, undefined_value, &.{ text(rt, "windows-1252"), value_module.false_value });
    try testing.expectEqual(loose, try function.call(rt, create, undefined_value, &.{ text(rt, "windows-1252"), value_module.false_value }));
    const fast_buffer = modules.export_of("node:internal/buffer", "FastBuffer");
    const bytes = try node_encoding_util_test.uint8_array_of(rt, "A\x80\xff");
    const buffer = try function.construct(rt, fast_buffer, &.{bytes}, fast_buffer);
    const decoded = try function.call(rt, loose, undefined_value, &.{buffer});
    try testing.expectEqual(@as(u32, 3), string.length_of(decoded));
    try testing.expectEqual(@as(u16, 0x20ac), string.unit_at(string.units_of(rt, decoded), 1));
    const ascii = try function.construct(rt, fast_buffer, &.{try node_encoding_util_test.uint8_array_of(rt, "hi")}, fast_buffer);
    try testing.expect(string.equals_latin1(rt, try function.call(rt, loose, undefined_value, &.{ascii}), "hi"));
    const none = try function.construct(rt, fast_buffer, &.{}, fast_buffer);
    try testing.expectEqual(@as(u32, 0), string.length_of(try function.call(rt, loose, undefined_value, &.{none})));
    // iso-8859-8-i shares iso-8859-8's decoder, and a fatal one throws at an unmapped byte,
    // naming the encoding it was first made for.
    const fatal = try function.call(rt, create, undefined_value, &.{ text(rt, "iso-8859-8"), value_module.true_value });
    try testing.expectEqual(fatal, try function.call(rt, create, undefined_value, &.{ text(rt, "iso-8859-8-i"), value_module.true_value }));
    const hole = try function.construct(rt, fast_buffer, &.{try node_encoding_util_test.uint8_array_of(rt, "\xa1")}, fast_buffer);
    const thrown = test_runtime.outcome_of(rt, function.call(rt, fatal, undefined_value, &.{hole}));
    try testing.expect(thrown == .thrown);
    const message = try node_shared.property(rt, thrown.thrown, "message");
    try testing.expect(string.equals_latin1(rt, message, "The encoded data was not valid for encoding iso-8859-8"));
    const holes_loose = try function.call(rt, create, undefined_value, &.{ text(rt, "iso-8859-8"), value_module.false_value });
    const replaced = try function.call(rt, holes_loose, undefined_value, &.{hole});
    try testing.expectEqual(@as(u16, 0xfffd), string.unit_at(string.units_of(rt, replaced), 0));
    try testing.expect(single_byte.holds_replacement(rt, replaced));
    try testing.expect(!single_byte.holds_replacement(rt, text(rt, "abc")));
}
