//
// Tests property-table.zig.
//

const std = @import("std");
const object = @import("object.zig");
const property_table = @import("property-table.zig");
const symbol = @import("symbol.zig");
const test_runtime = @import("test-runtime.zig");
const value_module = @import("value.zig");

const testing = std.testing;
const undefined_value = value_module.undefined_value;

test "allocate_table makes small tables without an index and large ones with one" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const small = property_table.allocate_table(rt, 4);
    try testing.expectEqual(@as(u32, 4), property_table.header_of(small).capacity);
    try testing.expectEqual(@as(u32, 0), property_table.header_of(small).index_capacity);
    try testing.expectEqual(@as(usize, 4), property_table.entries_of(small).len);
    const large = property_table.allocate_table(rt, 9);
    try testing.expectEqual(@as(u32, 32), property_table.header_of(large).index_capacity);
    try testing.expectEqual(@as(usize, 32), property_table.index_of(large).len);
}

test "key_hash hashes strings, symbols and index keys" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const a = object.key_from_bytes(rt, "alpha");
    try testing.expectEqual(property_table.key_hash(rt, a), property_table.key_hash(rt, object.key_from_bytes(rt, "alpha")));
    const index = object.index_key(7);
    try testing.expectEqual(property_table.key_hash(rt, index), property_table.key_hash(rt, object.index_key(7)));
    try testing.expect(property_table.key_hash(rt, object.index_key(7)) != property_table.key_hash(rt, object.index_key(8)));
}

test "find_entry, add_entry, remove_entry and live_count on a linear table" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const key_a = object.key_from_bytes(rt, "a");
    const key_b = object.key_from_bytes(rt, "b");
    try testing.expectEqual(@as(?u32, null), property_table.find_entry(rt, 0, key_a));
    try testing.expectEqual(@as(u32, 0), property_table.live_count(0));
    var table = property_table.add_entry(rt, 0, key_a, value_module.from_number(1), undefined_value, 0);
    try testing.expect(table != 0);
    table = property_table.add_entry(rt, table, key_b, value_module.from_number(2), undefined_value, 0);
    try testing.expectEqual(@as(?u32, 0), property_table.find_entry(rt, table, key_a));
    try testing.expectEqual(@as(?u32, 1), property_table.find_entry(rt, table, key_b));
    try testing.expectEqual(@as(?u32, null), property_table.find_entry(rt, table, object.key_from_bytes(rt, "c")));
    try testing.expectEqual(@as(u32, 2), property_table.live_count(table));
    property_table.remove_entry(table, 0);
    try testing.expectEqual(@as(u32, 1), property_table.live_count(table));
    try testing.expectEqual(@as(?u32, null), property_table.find_entry(rt, table, key_a));
    try testing.expectEqual(undefined_value, property_table.entries_of(table)[0].value);
}

test "add_entry rebuilds a full table, keeps order and builds an index past the linear limit" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var table: u64 = 0;
    var index: u32 = 0;
    while (index < 40) : (index += 1) {
        table = property_table.add_entry(rt, table, object.index_key(index), value_module.from_number(@floatFromInt(index)), undefined_value, 0);
    }
    try testing.expect(property_table.header_of(table).index_capacity > 0);
    try testing.expectEqual(@as(u32, 40), property_table.live_count(table));
    index = 0;
    while (index < 40) : (index += 1) {
        const position = property_table.find_entry(rt, table, object.index_key(index)).?;
        try testing.expectEqual(index, position);
    }
    try testing.expectEqual(@as(?u32, null), property_table.find_entry(rt, table, object.index_key(1000)));
    // Deleted entries are dropped by a rebuild, and the rest keep their order.
    property_table.remove_entry(table, 0);
    property_table.remove_entry(table, 5);
    const rebuilt = property_table.rebuild_table(rt, table, 64);
    try testing.expectEqual(@as(u32, 38), property_table.live_count(rebuilt));
    try testing.expectEqual(@as(?u32, 0), property_table.find_entry(rt, rebuilt, object.index_key(1)));
    try testing.expectEqual(@as(?u32, null), property_table.find_entry(rt, rebuilt, object.index_key(5)));
    // A small rebuild without an index.
    const small = property_table.rebuild_table(rt, property_table.add_entry(rt, 0, object.index_key(3), undefined_value, undefined_value, 0), 4);
    try testing.expectEqual(@as(?u32, 0), property_table.find_entry(rt, small, object.index_key(3)));
}

test "a full table with few live entries rebuilds to at least four" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var table: u64 = 0;
    var index: u32 = 0;
    while (index < 4) : (index += 1) {
        table = property_table.add_entry(rt, table, object.index_key(index), undefined_value, undefined_value, 0);
    }
    index = 0;
    while (index < 4) : (index += 1) property_table.remove_entry(table, index);
    table = property_table.add_entry(rt, table, object.index_key(9), undefined_value, undefined_value, 0);
    try testing.expectEqual(@as(u32, 4), property_table.header_of(table).capacity);
    try testing.expectEqual(@as(u32, 1), property_table.live_count(table));
}

test "symbol keys hash through the symbol" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const iterator = test_runtime.lookup(rt, "Symbol.iterator");
    try testing.expectEqual(symbol.hash_of(iterator), property_table.key_hash(rt, iterator));
}
