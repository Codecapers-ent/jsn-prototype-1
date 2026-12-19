//
// Tests executable.zig: adding parts, owning buffers, reading ranges with zero gaps and writing
// the whole file.
//

const std = @import("std");
const executable_module = @import("executable.zig");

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

//
// A source that reads from `file`, a byte string standing for the runtime library file, and
// fails for any read that reaches past `readable`.
//
const TestSource = struct {
    file: []const u8,
    readable: usize,

    fn read_at(context: *anyopaque, offset: u64, buffer: []u8) bool {
        const source: *TestSource = @ptrCast(@alignCast(context));
        if (offset + buffer.len > source.readable) {
            return false;
        }
        @memcpy(buffer, source.file[@intCast(offset)..][0..buffer.len]);
        return true;
    }
};

test "a part with a source is read from the source when read back and written" {
    const gpa = testing.allocator;
    var unread: [8]u8 = @splat(0xaa);
    var context: TestSource = .{ .file = "01234567", .readable = 8 };
    var source: executable_module.Source = .{
        .base = &unread,
        .context = &context,
        .read_at = TestSource.read_at,
    };
    var executable: Executable = .{};
    defer executable_module.free_executable(gpa, &executable);
    try executable_module.add_part(gpa, &executable, 0, "ab");
    try executable_module.add_source_part(gpa, &executable, 4, unread[3..7], &source);
    try executable_module.add_source_part(gpa, &executable, 8, unread[0..0], &source);
    executable_module.extend_executable(&executable, 10);
    try testing.expectEqual(@as(usize, 2), executable.parts.items.len);

    const bytes = try executable_module.executable_bytes(gpa, &executable);
    defer gpa.free(bytes);
    try testing.expectEqualSlices(u8, "ab\x00\x003456\x00\x00", bytes);

    var written: [16]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&written);
    try executable_module.write_executable(&executable, &writer);
    try testing.expectEqualSlices(u8, "ab\x00\x003456\x00\x00", writer.buffered());
    try testing.expect(!source.failed);

    // A source that cannot be read gives zeros when read back, and writing reports it.
    context.readable = 4;
    var buffer: [4]u8 = undefined;
    _ = executable_module.read_range(&executable, 0, 4, &buffer);
    try testing.expectEqualSlices(u8, "\x00\x00\x00\x00", &buffer);
    try testing.expect(source.failed);
    var refused: std.Io.Writer = .fixed(&written);
    try testing.expectError(error.WriteFailed, executable_module.write_executable(&executable, &refused));
}
