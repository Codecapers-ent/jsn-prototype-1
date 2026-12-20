//
// Tests ffi-hash-order.zig against libstdc++: the hashes and iteration orders below are what a
// g++ build of std::unordered_map<std::string, int> gave for the same keys.
//

const std = @import("std");
const hash_order = @import("ffi-hash-order.zig");

const testing = std.testing;

test "hash_bytes gives libstdc++'s std::hash<std::string>" {
    try testing.expectEqual(@as(u64, 0x553e93901e462a6e), hash_order.hash_bytes(""));
    try testing.expectEqual(@as(u64, 0x454ddee488c1ed6b), hash_order.hash_bytes("a"));
    try testing.expectEqual(@as(u64, 0x32d82bf8ed3dba39), hash_order.hash_bytes("abc"));
    try testing.expectEqual(@as(u64, 0x783db3e38db898bb), hash_order.hash_bytes("abcdefgh"));
    try testing.expectEqual(@as(u64, 0xb4ec9257851c8aaf), hash_order.hash_bytes("abcdefghi"));
    try testing.expectEqual(@as(u64, 0x6d5e14f5aef3a14e), hash_order.hash_bytes("add_i32_longer_name"));
}

fn expect_order(map: anytype, expected: []const []const u8) !void {
    var iterator = map.iterator();
    var index: usize = 0;
    while (iterator.next()) |node| {
        try testing.expect(index < expected.len);
        try testing.expectEqualStrings(expected[index], node.name);
        index += 1;
    }
    try testing.expectEqual(expected.len, index);
}

test "three names iterate as libstdc++'s table does" {
    const gpa = testing.allocator;
    var map: hash_order.OrderedMap(u32) = .{};
    defer map.deinit(gpa);
    for ([_][]const u8{ "getpid", "abs", "strlen" }, 0..) |name, index| {
        try testing.expect(try map.put(gpa, name, @intCast(index)));
    }
    try testing.expect(!try map.put(gpa, "abs", 9));
    try testing.expectEqual(@as(u32, 1), map.get("abs").?.*);
    try testing.expect(map.get("nope") == null);
    try expect_order(&map, &.{ "strlen", "abs", "getpid" });
    try testing.expectEqual(@as(usize, 13), map.buckets.items.len);
}

test "a rehash to 29 buckets keeps libstdc++'s order" {
    const gpa = testing.allocator;
    var map: hash_order.OrderedMap(u32) = .{};
    defer map.deinit(gpa);
    const names = [_][]const u8{
        "add_i32", "sub", "mul", "div", "a", "bb", "ccc", "dddd", "eeeee", "ffffff", "ggggggg",
        "hhhhhhhh", "iiiiiiiii", "jjjjjjjjjj", "k", "l", "m",
    };
    for (names, 0..) |name, index| {
        _ = try map.put(gpa, name, @intCast(index));
    }
    try expect_order(&map, &.{
        "l", "jjjjjjjjjj", "add_i32", "ccc", "sub", "a", "dddd", "ggggggg", "hhhhhhhh", "m", "mul",
        "bb", "eeeee", "k", "div", "ffffff", "iiiiiiiii",
    });
    try testing.expectEqual(@as(usize, 29), map.buckets.items.len);
}

test "a rehash to 59 buckets keeps libstdc++'s order" {
    const gpa = testing.allocator;
    var map: hash_order.OrderedMap(u32) = .{};
    defer map.deinit(gpa);
    var text: [16]u8 = undefined;
    var index: u32 = 0;
    while (index < 40) : (index += 1) {
        const name = try std.fmt.bufPrint(&text, "sym{d}", .{index * 7});
        _ = try map.put(gpa, name, index);
    }
    try expect_order(&map, &.{
        "sym259", "sym273", "sym252", "sym245", "sym238", "sym231", "sym224", "sym217", "sym63",
        "sym56",  "sym147", "sym161", "sym21",  "sym196", "sym210", "sym70",  "sym7",   "sym84",
        "sym91",  "sym0",   "sym266", "sym35",  "sym182", "sym98",  "sym49",  "sym105", "sym203",
        "sym112", "sym119", "sym126", "sym133", "sym175", "sym77",  "sym14",  "sym140", "sym28",
        "sym154", "sym42",  "sym168", "sym189",
    });
    try testing.expectEqual(@as(usize, 59), map.buckets.items.len);
}

test "clear keeps the bucket count, as libstdc++'s clear does" {
    const gpa = testing.allocator;
    var map: hash_order.OrderedMap(u32) = .{};
    defer map.deinit(gpa);
    for ([_][]const u8{ "x", "y", "z" }) |name| {
        _ = try map.put(gpa, name, 0);
    }
    map.clear(gpa);
    try expect_order(&map, &.{});
    for ([_][]const u8{ "w", "v" }) |name| {
        _ = try map.put(gpa, name, 0);
    }
    try expect_order(&map, &.{ "v", "w" });
    try testing.expectEqual(@as(usize, 13), map.buckets.items.len);
}
