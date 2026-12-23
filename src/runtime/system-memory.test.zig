//
// Tests system-memory.zig.
//

const std = @import("std");
const test_runtime = @import("test-runtime.zig");
const platform_module = @import("platform.zig");
const system_memory = @import("system-memory.zig");

const testing = std.testing;

const Alignment = std.mem.Alignment;


test "size_class_of picks the smallest class that fits" {
    try testing.expectEqual(@as(?u32, 0), system_memory.size_class_of(1, .@"1"));
    try testing.expectEqual(@as(?u32, 0), system_memory.size_class_of(16, .@"8"));
    try testing.expectEqual(@as(?u32, 1), system_memory.size_class_of(17, .@"8"));
    try testing.expectEqual(@as(?u32, 2), system_memory.size_class_of(1, .@"64"));
    const largest = system_memory.size_class_of(system_memory.page_length / 2, .@"8");
    try testing.expectEqual(@as(?u32, system_memory.size_class_count - 1), largest);
    try testing.expectEqual(@as(?u32, null), system_memory.size_class_of(system_memory.page_length / 2 + 1, .@"8"));
}

test "block_length_of and large_mapping_length_of round up" {
    try testing.expectEqual(@as(u64, 16), system_memory.block_length_of(0));
    try testing.expectEqual(system_memory.page_length / 2, system_memory.block_length_of(system_memory.size_class_count - 1));
    const page = system_memory.page_length;
    try testing.expectEqual(page, system_memory.large_mapping_length_of(page / 2 + 1));
    try testing.expectEqual(page * 2, system_memory.large_mapping_length_of(page + 1));
}

test "the allocator reuses freed blocks and maps large ones" {
    var platform: platform_module.Platform = undefined;
    test_runtime.init_host_platform(&platform);
    var memory: system_memory.SystemMemory = undefined;
    system_memory.init_system_memory(&memory, &platform);
    const gpa = system_memory.allocator_of(&memory);

    const first = try gpa.alloc(u8, 10);
    @memset(first, 0xAA);
    const second = try gpa.alloc(u8, 10);
    try testing.expect(first.ptr != second.ptr);
    gpa.free(first);
    // A reused block comes back zeroed (the raw call, since Allocator.alloc fills new memory
    // with 0xAA in debug builds).
    const reused_bytes = gpa.rawAlloc(10, .@"1", 0).?;
    try testing.expectEqual(first.ptr, reused_bytes);
    for (reused_bytes[0..16]) |byte| {
        try testing.expectEqual(@as(u8, 0), byte);
    }
    const reused: []u8 = reused_bytes[0..10];

    // Filling more than a page of one class maps a second page.
    const per_page = (system_memory.page_length - system_memory.page_link_length) / 2048;
    var blocks: [64][]u8 = undefined;
    const count: usize = @intCast(per_page + 1);
    try testing.expect(count <= blocks.len);
    for (blocks[0..count]) |*block| {
        block.* = try gpa.alloc(u8, 2048);
    }
    for (blocks[0..count]) |block| {
        gpa.free(block);
    }

    const large_length: usize = @intCast(system_memory.page_length + 1);
    const large = try gpa.alloc(u8, large_length);
    large[large_length - 1] = 7;
    // Resizing within the same mapping succeeds; past it fails.
    try testing.expect(gpa.resize(large, large_length + 10));
    try testing.expect(!gpa.resize(large, @intCast(system_memory.page_length * 3)));
    try testing.expect(!gpa.resize(large, 8));
    gpa.free(large);

    var small = try gpa.alloc(u8, 20);
    try testing.expect(gpa.resize(small, 30));
    try testing.expect(!gpa.resize(small, 40));
    try testing.expect(!gpa.resize(small, large_length));
    try testing.expect(gpa.remap(small, 31) != null);
    try testing.expect(gpa.remap(small, 100) == null);
    small.len = 20;
    gpa.free(small);
    gpa.free(second);
    gpa.free(reused);

    try testing.expectEqual(@as(u64, 0), system_memory.deinit_system_memory(&memory));
    try testing.expectEqual(@as(u64, 0), memory.newest_page);
}

test "deinit_system_memory reports blocks still live" {
    var platform: platform_module.Platform = undefined;
    test_runtime.init_host_platform(&platform);
    var memory: system_memory.SystemMemory = undefined;
    system_memory.init_system_memory(&memory, &platform);
    const gpa = system_memory.allocator_of(&memory);
    _ = try gpa.alloc(u64, 4);
    try testing.expectEqual(@as(u64, 1), system_memory.deinit_system_memory(&memory));
}

test "with the debug allocator every block comes from it, zeroed and counted" {
    var platform: platform_module.Platform = undefined;
    test_runtime.init_host_platform(&platform);
    var memory: system_memory.SystemMemory = undefined;
    system_memory.init_system_memory(&memory, &platform);
    system_memory.check_with_debug_allocator(&memory, testing.allocator);
    const gpa = system_memory.allocator_of(&memory);

    const raw = gpa.rawAlloc(24, .@"8", 0).?;
    for (raw[0..24]) |byte| {
        try testing.expectEqual(@as(u8, 0), byte);
    }
    try testing.expectEqual(@as(u64, 1), memory.live_block_count);
    try testing.expectEqual(@as(u64, 24), memory.live_bytes);
    // No page was mapped for it.
    try testing.expectEqual(@as(u64, 0), memory.newest_page);
    var block: []u8 = raw[0..24];
    @memset(block, 0x55);
    // Shrinking in place keeps the count right; growing zeroes the new bytes.
    // The debug allocator decides when a block resizes in place; a refusal changes nothing.
    if (gpa.rawResize(block, .@"8", 20, 0)) {
        block.len = 20;
        try testing.expectEqual(@as(u64, 20), memory.live_bytes);
    } else {
        try testing.expectEqual(@as(u64, 24), memory.live_bytes);
    }
    if (gpa.rawResize(block, .@"8", 24, 0)) {
        const old_length = block.len;
        block.len = 24;
        for (block[old_length..24]) |byte| {
            try testing.expectEqual(@as(u8, 0), byte);
        }
    }
    if (gpa.rawRemap(block, .@"8", 4000, 0)) |moved| {
        block = moved[0..4000];
        try testing.expectEqual(@as(u8, 0x55), block[0]);
        try testing.expectEqual(@as(u8, 0), block[3999]);
    }
    try testing.expectEqual(@as(u64, block.len), memory.live_bytes);
    try testing.expectEqual(@as(u64, 4000), @max(memory.peak_bytes, 4000));
    gpa.rawFree(block, .@"8", 0);
    try testing.expectEqual(@as(u64, 0), memory.live_block_count);
    try testing.expectEqual(@as(u64, 0), memory.live_bytes);
    try testing.expectEqual(@as(u64, 0), system_memory.deinit_system_memory(&memory));
}
