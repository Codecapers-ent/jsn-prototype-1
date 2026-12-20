//
// Keeps the order node:ffi lists a library's symbols and functions in. node keeps both in
// std::unordered_map<std::string, ...> and lists them by walking the map, so the order a
// program sees (lib.symbols, lib.getSymbols(), lib.functions, lib.getFunctions()) is the
// iteration order of libstdc++'s hash table, the C++ library node's Linux build uses. This
// file reproduces that table's layout: std::hash<std::string> (_Hash_bytes with seed
// 0xc70f6907), the prime rehash policy with a maximum load factor of 1 and its list of
// bucket counts, new nodes put at the start of their bucket, and rehashing that keeps
// libstdc++'s list order. clear() keeps the bucket count, as libstdc++'s does.
//
// node's macOS and Windows builds use libc++ and Microsoft's library, whose tables iterate
// in other orders; jsn lists in libstdc++'s order on every system, which docs/ffi.md notes
// as a departure.
//

const std = @import("std");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;

//
// libstdc++'s std::hash<std::string>: _Hash_bytes(bytes, length, 0xc70f6907), a variant of
// MurmurHash64A.
//
pub fn hash_bytes(bytes: []const u8) u64 {
    const multiplier: u64 = (@as(u64, 0xc6a4a793) << 32) + 0x5bd1e995;
    const seed: u64 = 0xc70f6907;
    const aligned = bytes.len & ~@as(usize, 7);
    var hash: u64 = seed ^ (@as(u64, bytes.len) *% multiplier);
    var position: usize = 0;
    while (position < aligned) : (position += 8) {
        const word = std.mem.readInt(u64, bytes[position..][0..8], .little);
        const data = shift_mix(word *% multiplier) *% multiplier;
        hash ^= data;
        hash *%= multiplier;
    }
    const rest = bytes.len & 7;
    if (rest != 0) {
        var data: u64 = 0;
        var index = rest;
        while (index > 0) {
            index -= 1;
            data = (data << 8) + bytes[aligned + index];
        }
        hash ^= data;
        hash *%= multiplier;
    }
    hash = shift_mix(hash) *% multiplier;
    hash = shift_mix(hash);
    return hash;
}

fn shift_mix(value: u64) u64 {
    return value ^ (value >> 47);
}

//
// The bucket counts of libstdc++'s _Prime_rehash_policy: its small-count table, then the
// primes it picks from, up to the counts a library's names could need.
//
const fast_buckets = [_]u64{ 2, 2, 2, 3, 5, 5, 7, 7, 11, 11, 11, 11, 13, 13 };

const primes = [_]u64{
    2,          3,          5,          7,          11,         13,         17,         19,
    23,         29,         31,         37,         41,         43,         47,         53,
    59,         61,         67,         71,         73,         79,         83,         89,
    97,         103,        109,        113,        127,        137,        139,        149,
    157,        167,        179,        193,        199,        211,        227,        241,
    257,        277,        293,        313,        337,        359,        383,        409,
    439,        467,        503,        541,        577,        619,        661,        709,
    761,        823,        887,        953,        1031,       1109,       1193,       1289,
    1381,       1493,       1613,       1741,       1879,       2029,       2179,       2357,
    2549,       2753,       2971,       3209,       3469,       3739,       4027,       4349,
    4703,       5087,       5503,       5953,       6427,       6949,       7517,       8123,
    8783,       9497,       10273,      11113,      12011,      12983,      14033,      15173,
    16411,      17749,      19183,      20753,      22447,      24281,      26267,      28411,
    30727,      33223,      35933,      38873,      42043,      45481,      49201,      53201,
    57557,      62233,      67307,      72817,      78779,      85229,      92203,      99733,
    107897,     116731,     126271,     136607,     147793,     159871,     172933,     187091,
    202409,     218971,     236897,     256279,     277261,     299951,     324503,     351061,
    379787,     410857,     444487,     480881,     520241,     562841,     608903,     658753,
    712697,     771049,     834181,     902483,     976369,     1056323,    1142821,    1236397,
    1337629,    1447153,    1565659,    1693859,    1832561,    1982627,    2144977,    2320627,
    2510653,    2716249,    2938679,    3179303,    3439651,    3721303,    4026031,    4355707,
    4712381,    5098259,    5515729,    5967347,    6456007,    6984629,    7556579,    8175383,
    8844859,    9569143,    10352717,   11200489,   12117689,   13109983,   14183539,   15345007,
    16601593,   17961079,   19431899,   21023161,   22744717,   24607243,   26622317,   28802401,
    31160981,   33712729,   36473443,   39460231,   42691603,   46187573,   49969847,   54061849,
    58488943,   63278561,   68460391,   74066549,   80131819,   86693767,   93793069,   101473717,
    109783337,  118773397,  128499677,  139022417,  150406843,  162723577,  176048909,  190465427,
    206062531,  222936881,  241193053,  260944219,  282312799,  305431229,  330442829,  357502601,
    386778277,  418451333,  452718089,  489790921,  529899637,  573292817,  620239453,  671030513,
    725980837,  785430967,  849749479,  919334987,  994618837,  1076067617, 1164186217, 1259520799,
    1362662261, 1474249943, 1594975441, 1725587117, 1866894511, 2019773507, 2185171673, 2364114217,
    2557710269, 2767159799, 2993761039, 3238918481, 3504151727, 3791104843, 4101556399, 4294967291,
};

//
// A map from names to values that iterates as libstdc++'s unordered_map<std::string, V>
// does. Nodes are kept in one list, as libstdc++ keeps them; each bucket holds the index of
// the node before its first node, or `before_begin` for the bucket whose first node is the
// list's first.
//
pub fn OrderedMap(comptime V: type) type {
    return struct {
        const Self = @This();

        const none: u32 = std.math.maxInt(u32);
        const before_begin: u32 = std.math.maxInt(u32) - 1;

        pub const Node = struct {
            name: []u8,
            hash: u64,
            value: V,
            next: u32,
        };

        nodes: std.ArrayList(Node) = .empty,
        free: std.ArrayList(u32) = .empty,
        buckets: std.ArrayList(u32) = .empty,
        first: u32 = none,
        count: u64 = 0,
        next_resize: u64 = 0,

        //
        // Frees the map's memory.
        //
        pub fn deinit(map: *Self, gpa: Allocator) void {
            map.clear(gpa);
            map.nodes.deinit(gpa);
            map.free.deinit(gpa);
            map.buckets.deinit(gpa);
        }

        fn bucket_count(map: *const Self) u64 {
            if (map.buckets.items.len == 0) {
                return 1;
            }
            return map.buckets.items.len;
        }

        //
        // Returns the value held under `name`, or null.
        //
        pub fn get(map: *const Self, name: []const u8) ?*V {
            var index = map.first;
            while (index != none) {
                const node = &map.nodes.items[index];
                if (std.mem.eql(u8, node.name, name)) {
                    return &node.value;
                }
                index = node.next;
            }
            return null;
        }

        //
        // Adds `value` under `name` unless the name is held already, as emplace does, and
        // returns whether it was added.
        //
        pub fn put(map: *Self, gpa: Allocator, name: []const u8, value: V) Allocator.Error!bool {
            if (map.get(name) != null) {
                return false;
            }
            const hash = hash_bytes(name);
            if (map.need_rehash()) |count| {
                try map.rehash(gpa, count);
            }
            const owned = try gpa.dupe(u8, name);
            errdefer gpa.free(owned);
            var index: u32 = undefined;
            if (map.free.pop()) |reused| {
                index = reused;
                map.nodes.items[index] = .{ .name = owned, .hash = hash, .value = value, .next = none };
            } else {
                index = @intCast(map.nodes.items.len);
                try map.nodes.append(gpa, .{ .name = owned, .hash = hash, .value = value, .next = none });
            }
            if (map.buckets.items.len == 0) {
                try map.buckets.append(gpa, none);
            }
            map.insert_bucket_begin(hash % map.bucket_count(), index);
            map.count += 1;
            return true;
        }

        fn need_rehash(map: *Self) ?u64 {
            const elements = map.count + 1;
            if (elements <= map.next_resize) {
                return null;
            }
            const minimum_base: u64 = if (map.next_resize == 0) 11 else 0;
            const minimum = @max(elements, minimum_base);
            if (minimum >= map.bucket_count()) {
                return map.next_bucket(@max(minimum + 1, map.bucket_count() * 2));
            }
            map.next_resize = map.bucket_count();
            return null;
        }

        fn next_bucket(map: *Self, wanted: u64) u64 {
            if (wanted < fast_buckets.len) {
                if (wanted == 0) {
                    return 1;
                }
                map.next_resize = fast_buckets[wanted];
                return fast_buckets[wanted];
            }
            for (primes) |prime| {
                if (prime >= wanted) {
                    map.next_resize = prime;
                    return prime;
                }
            }
            map.next_resize = std.math.maxInt(u64);
            return primes[primes.len - 1];
        }

        fn link_after(map: *Self, before: u32) *u32 {
            if (before == before_begin) {
                return &map.first;
            }
            return &map.nodes.items[before].next;
        }

        fn insert_bucket_begin(map: *Self, bucket: u64, index: u32) void {
            const node = &map.nodes.items[index];
            const start = map.buckets.items[bucket];
            if (start != none) {
                const link = map.link_after(start);
                node.next = link.*;
                link.* = index;
                return;
            }
            node.next = map.first;
            map.first = index;
            if (node.next != none) {
                const following = map.nodes.items[node.next].hash % map.bucket_count();
                map.buckets.items[following] = index;
            }
            map.buckets.items[bucket] = before_begin;
        }

        fn rehash(map: *Self, gpa: Allocator, count: u64) Allocator.Error!void {
            var buckets: std.ArrayList(u32) = .empty;
            try buckets.appendNTimes(gpa, none, count);
            var index = map.first;
            map.first = none;
            var begin_bucket: u64 = 0;
            while (index != none) {
                const node = &map.nodes.items[index];
                const next = node.next;
                const bucket = node.hash % count;
                if (buckets.items[bucket] == none) {
                    node.next = map.first;
                    map.first = index;
                    buckets.items[bucket] = before_begin;
                    if (node.next != none) {
                        buckets.items[begin_bucket] = index;
                    }
                    begin_bucket = bucket;
                } else {
                    const start = buckets.items[bucket];
                    const link = if (start == before_begin) &map.first else &map.nodes.items[start].next;
                    node.next = link.*;
                    link.* = index;
                }
                index = next;
            }
            map.buckets.deinit(gpa);
            map.buckets = buckets;
        }

        //
        // Removes every entry, keeping the bucket count, as clear() does.
        //
        pub fn clear(map: *Self, gpa: Allocator) void {
            var index = map.first;
            while (index != none) {
                const node = &map.nodes.items[index];
                gpa.free(node.name);
                index = node.next;
            }
            map.nodes.clearRetainingCapacity();
            map.free.clearRetainingCapacity();
            @memset(map.buckets.items, none);
            map.first = none;
            map.count = 0;
        }

        //
        // Walks the entries in iteration order.
        //
        pub const Iterator = struct {
            map: *const Self,
            index: u32,

            pub fn next(walk: *Iterator) ?*const Node {
                if (walk.index == none) {
                    return null;
                }
                const node = &walk.map.nodes.items[walk.index];
                walk.index = node.next;
                return node;
            }
        };

        pub fn iterator(map: *const Self) Iterator {
            return .{ .map = map, .index = map.first };
        }
    };
}

test {
    _ = @import("ffi-hash-order.test.zig");
}
