//
// Tests for node-zlib.zig's own tables: the operation list and the
// export names agree with the module table, and the constants table
// holds node's entries in order. Behaviour is covered by the examples
// and smoke tests against node.
//

const std = @import("std");
const node_zlib = @import("node-zlib.zig");
const constants_module = @import("node-zlib-constants.zig");

const testing = std.testing;

test "operations cover the classes in order" {
    try testing.expectEqual(@as(usize, 11), node_zlib.operations.len);
    try testing.expectEqualStrings("Deflate", node_zlib.operations[0].class_name);
    try testing.expect(node_zlib.is_compression("gzip"));
    try testing.expect(!node_zlib.is_compression("gunzip"));
}

test "constants table holds node entries" {
    const table = constants_module.constants_table;
    try testing.expectEqual(@as(usize, 172), table.len);
    try testing.expectEqualStrings("Z_NO_FLUSH", table[0].name);
    try testing.expectEqual(@as(f64, 0), table[0].value);
}

test "export names hold node order" {
    try testing.expectEqual(@as(usize, 56), node_zlib.export_names.len);
    try testing.expectEqualStrings("crc32", node_zlib.export_names[0]);
    try testing.expectEqualStrings("ZipEntry", node_zlib.export_names[48]);
    try testing.expectEqualStrings(
        "setMaxZipContentSize",
        node_zlib.export_names[55],
    );
}

test "params ids follow node" {
    try testing.expect(node_zlib.params_id_is_valid("brotliCompress", 8));
    try testing.expect(!node_zlib.params_id_is_valid("brotliCompress", 9));
    try testing.expect(node_zlib.params_id_is_valid("brotliDecompress", 1));
    try testing.expect(node_zlib.params_id_is_valid("zstdCompress", 100));
    try testing.expect(node_zlib.params_id_is_valid("zstdCompress", 402));
    try testing.expect(!node_zlib.params_id_is_valid("zstdCompress", 108));
    try testing.expect(node_zlib.params_id_is_valid("zstdDecompress", 100));
    try testing.expect(!node_zlib.params_id_is_valid("zstdDecompress", 101));
}

test "cp437 table covers the high bytes" {
    try testing.expectEqual(@as(usize, 128), node_zlib.cp437_high.len);
    try testing.expectEqual(@as(u16, 0x0398), node_zlib.cp437_high[0xe9 - 0x80]);
}
