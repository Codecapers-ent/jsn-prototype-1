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
