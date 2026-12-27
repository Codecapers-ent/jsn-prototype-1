//
// Tests executable.zig: adding parts, owning buffers, reading ranges with zero gaps, writing
// the whole file and releasing the runtime image's pages as they are read.
//

const std = @import("std");
const builtin = @import("builtin");
const executable_module = @import("executable.zig");
const runtime_libraries = @import("runtime_libraries");

const testing = std.testing;
const Allocator = std.mem.Allocator;
const Executable = executable_module.Executable;

//
// Builds a file of a borrowed part at 2, an owned part at 6 and a size of 12.
//
fn build(gpa: Allocator, executable: *Executable) !void {
    executable.* = .{};
    errdefer executable_module.free_executable(gpa, executable);
    try executable_module.add_part(gpa, executable, 2, "ab");
    try executable_module.add_part(gpa, executable, 4, "");
    const owned = try gpa.dupe(u8, "cde");
    try executable_module.add_owned_part(gpa, executable, 6, owned);
    executable_module.extend_executable(executable, 12);
}

test "the parts read back with zeros between and after them" {
    var executable: Executable = undefined;
    try build(testing.allocator, &executable);
    defer executable_module.free_executable(testing.allocator, &executable);

    try testing.expectEqual(@as(usize, 2), executable.parts.items.len);
    try testing.expectEqual(@as(u64, 12), executable.size);
    const bytes = try executable_module.executable_bytes(testing.allocator, &executable);
    defer testing.allocator.free(bytes);
    try testing.expectEqualSlices(u8, "\x00\x00ab\x00\x00cde\x00\x00\x00", bytes);

    var buffer: [3]u8 = undefined;
    var next = executable_module.read_range(&executable, 0, 3, &buffer);
    try testing.expectEqualSlices(u8, "b\x00\x00", &buffer);
    try testing.expectEqual(@as(usize, 0), next);
    next = executable_module.read_range(&executable, next, 7, &buffer);
    try testing.expectEqualSlices(u8, "de\x00", &buffer);
    try testing.expectEqual(@as(usize, 1), next);
    next = executable_module.read_range(&executable, next, 9, &buffer);
    try testing.expectEqualSlices(u8, "\x00\x00\x00", &buffer);
    try testing.expectEqual(@as(usize, 2), next);

    var output: [12]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&output);
    try executable_module.write_executable(&executable, &writer);
    try testing.expectEqualSlices(u8, bytes, writer.buffered());
    var short_output: [4]u8 = undefined;
    var short_writer: std.Io.Writer = .fixed(&short_output);
    try testing.expectError(
        error.WriteFailed,
        executable_module.write_executable(&executable, &short_writer),
    );
}

test "the executable frees its parts when an allocation fails" {
    try testing.checkAllAllocationFailures(testing.allocator, build_and_free, .{});
}

//
// Builds the test file and frees it, for checkAllAllocationFailures.
//
fn build_and_free(gpa: Allocator) !void {
    var executable: Executable = undefined;
    try build(gpa, &executable);
    executable_module.free_executable(gpa, &executable);
}

//
// Checks that own_buffer keeps the buffer until free_executable, and frees the buffer itself
// when it cannot grow the list of owned buffers, so the testing allocator reports no leak on
// either path.
//
test "own_buffer keeps the buffer or frees it when the list cannot grow" {
    var executable: Executable = .{};
    const kept = try testing.allocator.dupe(u8, "kept");
    try executable_module.own_buffer(testing.allocator, &executable, kept);
    try testing.expectEqual(@as(usize, 1), executable.owned.items.len);
    executable_module.free_executable(testing.allocator, &executable);

    var failing = std.testing.FailingAllocator.init(testing.allocator, .{ .fail_index = 1 });
    const gpa = failing.allocator();
    var refused: Executable = .{};
    const buffer = try gpa.dupe(u8, "lost");
    try testing.expectError(
        error.OutOfMemory,
        executable_module.own_buffer(gpa, &refused, buffer),
    );
    try testing.expectEqual(@as(usize, 0), refused.owned.items.len);
    executable_module.free_executable(gpa, &refused);
}

//
// A writer with no buffer that records the longest slice it is handed at once and how many bytes
// it took in all, so a test can see how write_executable splits a large part.
//
const LargestWrite = struct {
    writer: std.Io.Writer,
    largest: usize,
    total: u64,

    fn drain(writer: *std.Io.Writer, data: []const []const u8, splat: usize) std.Io.Writer.Error!usize {
        const self: *LargestWrite = @fieldParentPtr("writer", writer);
        var consumed: usize = 0;
        for (data[0 .. data.len - 1]) |slice| {
            self.largest = @max(self.largest, slice.len);
            consumed += slice.len;
        }
        const last = data[data.len - 1];
        self.largest = @max(self.largest, last.len);
        consumed += last.len * splat;
        self.total += consumed;
        return consumed;
    }
};

test "write_executable hands the writer a large part a chunk at a time" {
    const gpa = testing.allocator;
    const length = executable_module.write_chunk_length * 2 + 5;
    const bytes = try gpa.alloc(u8, length);
    defer gpa.free(bytes);
    @memset(bytes, 0x90);

    var executable: Executable = .{};
    defer executable_module.free_executable(gpa, &executable);
    try executable_module.add_part(gpa, &executable, 16, bytes);
    executable_module.extend_executable(&executable, 16 + length + 3);

    var largest_write: LargestWrite = .{
        .writer = .{
            .vtable = &.{ .drain = LargestWrite.drain },
            .buffer = &.{},
        },
        .largest = 0,
        .total = 0,
    };
    try executable_module.write_executable(&executable, &largest_write.writer);
    try testing.expectEqual(executable.size, largest_write.total);
    try testing.expectEqual(executable_module.write_chunk_length, largest_write.largest);
}

test "released_range gives the whole pages inside the bytes read so far" {
    const page: usize = 4096;
    // Bytes from the middle of one page to the middle of the fifth, read in three steps.
    const base = 0x10000 + 100;
    const length = 4 * page;
    const first = executable_module.released_range(base, length, 0, page, page);
    try testing.expectEqual(@as(usize, 0), first.length);
    const second = executable_module.released_range(base, length, page, 3 * page, page);
    try testing.expectEqual(@as(usize, 0x11000), second.address);
    try testing.expectEqual(2 * page, second.length);
    const last = executable_module.released_range(base, length, 3 * page, length, page);
    try testing.expectEqual(@as(usize, 0x13000), last.address);
    try testing.expectEqual(page, last.length);
    // The partial pages at either end are never released.
    const whole = executable_module.released_range(base, length, 0, length, page);
    try testing.expectEqual(@as(usize, 0x11000), whole.address);
    try testing.expectEqual(3 * page, whole.length);
    // Bytes that fill no whole page release nothing, nor does a read that has not left its page.
    try testing.expectEqual(@as(usize, 0), executable_module.released_range(base, 100, 0, 100, page).length);
    try testing.expectEqual(@as(usize, 0), executable_module.released_range(0x20000, length, 10, 20, page).length);
    // Page-aligned bytes are released to their end.
    const aligned = executable_module.released_range(0x20000, length, 0, length, page);
    try testing.expectEqual(@as(usize, 0x20000), aligned.address);
    try testing.expectEqual(length, aligned.length);
}

//
// Whether each page of `bytes` that lies wholly inside it is mapped in this process, read from
// /proc/self/pagemap, whose bit 63 for a page says it is present. Counts the present pages.
//
fn present_pages(bytes: []const u8) !usize {
    const page_size = std.heap.pageSize();
    const first = std.mem.alignForward(usize, @intFromPtr(bytes.ptr), page_size);
    const end = std.mem.alignBackward(usize, @intFromPtr(bytes.ptr) + bytes.len, page_size);
    const io = testing.io;
    const file = try std.Io.Dir.openFileAbsolute(io, "/proc/self/pagemap", .{});
    defer file.close(io);
    var present: usize = 0;
    var address = first;
    while (address < end) : (address += page_size) {
        var entry: [8]u8 = undefined;
        const read = try file.readPositionalAll(io, &entry, address / page_size * 8);
        try testing.expectEqual(@as(usize, 8), read);
        if (std.mem.readInt(u64, &entry, .little) >> 63 == 1) {
            present += 1;
        }
    }
    return present;
}

test "a releasable part of the built-in runtime is written whole and its pages let go" {
    const gpa = testing.allocator;
    const image = runtime_libraries.x86_64;
    var executable: Executable = .{};
    defer executable_module.free_executable(gpa, &executable);
    try executable_module.add_part(gpa, &executable, 0, "head");
    try executable_module.add_releasable_part(gpa, &executable, 8, image);
    try executable_module.add_releasable_part(gpa, &executable, 8 + image.len, "");
    try testing.expectEqual(@as(usize, 2), executable.parts.items.len);
    try testing.expect(!executable.parts.items[0].releasable);
    try testing.expect(executable.parts.items[1].releasable);

    // Written a release chunk at a time, every byte the same as the image's.
    const written = try gpa.alloc(u8, @intCast(executable.size));
    defer gpa.free(written);
    var largest_write: LargestWrite = .{
        .writer = .{
            .vtable = &.{ .drain = LargestWrite.drain },
            .buffer = &.{},
        },
        .largest = 0,
        .total = 0,
    };
    try executable_module.write_executable(&executable, &largest_write.writer);
    try testing.expectEqual(executable.size, largest_write.total);
    try testing.expectEqual(executable_module.release_chunk_length, largest_write.largest);
    var fixed: std.Io.Writer = .fixed(written);
    try executable_module.write_executable(&executable, &fixed);
    try testing.expectEqualSlices(u8, "head\x00\x00\x00\x00", written[0..8]);
    try testing.expectEqualSlices(u8, image, written[8..]);

    // Read back after the release, the bytes are still the image's.
    const read_back = try executable_module.executable_bytes(gpa, &executable);
    defer gpa.free(read_back);
    try testing.expectEqualSlices(u8, written, read_back);

    // On Linux the image's pages are dropped from this process once written: touch them all,
    // write the part, and count the pages still mapped.
    if (builtin.os.tag == .linux) {
        var sum: u8 = 0;
        for (image) |byte| sum +%= byte;
        std.mem.doNotOptimizeAway(sum);
        const page_count = image.len / std.heap.pageSize();
        try testing.expect(try present_pages(image) >= page_count - 1);
        var discard: std.Io.Writer.Discarding = .init(&.{});
        try executable_module.write_executable(&executable, &discard.writer);
        try testing.expectEqual(@as(usize, 0), try present_pages(image));
    }
}

test "release_read_bytes leaves a part that is not releasable in memory" {
    const gpa = testing.allocator;
    const bytes = try gpa.alignedAlloc(u8, .fromByteUnits(std.heap.page_size_min), 4 * std.heap.pageSize());
    defer gpa.free(bytes);
    @memset(bytes, 0x5a);
    var executable: Executable = .{};
    defer executable_module.free_executable(gpa, &executable);
    try executable_module.add_part(gpa, &executable, 0, bytes);
    executable_module.release_read_bytes(&executable.parts.items[0], 0, bytes.len);
    // A release would have emptied these anonymous pages; they keep their bytes.
    for (bytes) |byte| try testing.expectEqual(@as(u8, 0x5a), byte);
}
