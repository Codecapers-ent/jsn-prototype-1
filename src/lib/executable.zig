//
// Holds an executable the linker has made as a list of parts: byte slices at file offsets, with
// zeros in every gap between them. A part either borrows bytes that outlive the executable, such
// as the runtime image jsn embeds, or owns a buffer the executable frees, so the linker copies
// only the bytes it changes and main.zig streams the parts to the file. It also describes the
// segments the format writers turn into program headers, load commands or section headers.
//

const std = @import("std");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;

//
// One run of bytes at a file offset.
//
pub const Part = struct {
    //
    // The file offset of the first byte.
    //
    offset: u64,

    //
    // The bytes, borrowed or owned by the executable. For a part with a source they are the
    // unread span of the source's buffer that the file bytes belong in, so they give the part's
    // length and position but not its bytes.
    //
    bytes: []const u8,

    //
    // The file the part's bytes are read from as they are written, or null for a part whose
    // bytes are in memory.
    //
    source: ?*Source = null,
};

//
// A file that parts of an executable are copied from as the executable is written, so the
// compiler need not hold them in memory: the runtime library's machine code, which is most of
// every executable. `base` is the buffer whose index is the file offset, read_at fills `buffer`
// from a file offset and gives false when it cannot, and `failed` notes such a failure, which
// write_executable reports.
//
pub const Source = struct {
    base: [*]const u8,
    context: *anyopaque,
    read_at: *const fn (context: *anyopaque, offset: u64, buffer: []u8) bool,
    failed: bool = false,
};

//
// Gives the part's bytes from `start` for `buffer.len` bytes: a slice of the part's own bytes, or
// `buffer` filled from its source, zeros where the source cannot be read.
//
pub fn part_bytes(part: *const Part, start: usize, buffer: []u8) []const u8 {
    assert(start + buffer.len <= part.bytes.len);
    const source = part.source orelse return part.bytes[start..][0..buffer.len];
    const offset = @intFromPtr(part.bytes.ptr) - @intFromPtr(source.base) + start;
    if (!source.read_at(source.context, offset, buffer)) {
        source.failed = true;
        @memset(buffer, 0);
    }
    return buffer;
}

//
// A run of the file the loader maps into memory with one protection.
//
pub const Segment = struct {
    //
    // The name the formats that name segments give it, at most 8 bytes.
    //
    name: []const u8,

    //
    // The file offset of the segment's first byte, a multiple of the page size.
    //
    file_offset: u64,

    //
    // How many bytes of the segment the file holds.
    //
    file_size: u64,

    //
    // The address of the segment's first byte, a multiple of the page size, at the same distance
    // from the image base as file_offset is from the start of the file.
    //
    address: u64,

    //
    // How many bytes the segment takes in memory: file_size and the zeros after it.
    //
    memory_size: u64,

    //
    // Whether the program writes to the segment.
    //
    is_writable: bool,

    //
    // Whether the segment holds machine code.
    //
    is_executable: bool,
};

//
// An executable as parts. free_executable frees the owned buffers and the lists.
//
pub const Executable = struct {
    //
    // The parts, in file offset order, none overlapping another.
    //
    parts: std.ArrayList(Part) = .empty,

    //
    // The buffers the executable owns, which parts point into.
    //
    owned: std.ArrayList([]u8) = .empty,

    //
    // The size of the file, at least the end of the last part.
    //
    size: u64 = 0,
};

//
// Frees every buffer `executable` owns and its lists.
//
pub fn free_executable(gpa: Allocator, executable: *Executable) void {
    assert(executable.parts.items.len <= executable.parts.capacity);

    for (executable.owned.items) |buffer| {
        gpa.free(buffer);
    }
    executable.owned.deinit(gpa);
    executable.parts.deinit(gpa);
    executable.* = undefined;
}

//
// Adds a part that borrows `bytes` at `offset`, after every part already added. Empty bytes add
// nothing.
//
pub fn add_part(
    gpa: Allocator,
    executable: *Executable,
    offset: u64,
    bytes: []const u8,
) Allocator.Error!void {
    assert(offset >= executable.size);

    if (bytes.len == 0) {
        return;
    }
    try executable.parts.append(gpa, .{
        .offset = offset,
        .bytes = bytes,
    });
    executable.size = offset + bytes.len;
    assert(executable.size > offset);
}

//
// Adds a part at `offset` whose bytes are the span `bytes` of the source's buffer, read from the
// source's file as the executable is written, after every part already added.
//
pub fn add_source_part(
    gpa: Allocator,
    executable: *Executable,
    offset: u64,
    bytes: []const u8,
    source: *Source,
) Allocator.Error!void {
    assert(offset >= executable.size);
    assert(@intFromPtr(bytes.ptr) >= @intFromPtr(source.base));

    if (bytes.len == 0) {
        return;
    }
    try executable.parts.append(gpa, .{
        .offset = offset,
        .bytes = bytes,
        .source = source,
    });
    executable.size = offset + bytes.len;
}

//
// Hands `buffer`, allocated with `gpa`, to the executable, which frees it with the executable.
// It frees `buffer` at once when it cannot keep it.
//
pub fn own_buffer(gpa: Allocator, executable: *Executable, buffer: []u8) Allocator.Error!void {
    assert(executable.owned.items.len <= executable.owned.capacity);

    executable.owned.append(gpa, buffer) catch |err| {
        gpa.free(buffer);
        return err;
    };
}

//
// Adds `buffer`, allocated with `gpa`, as a part at `offset` that the executable owns.
//
pub fn add_owned_part(
    gpa: Allocator,
    executable: *Executable,
    offset: u64,
    buffer: []u8,
) Allocator.Error!void {
    assert(offset >= executable.size);

    try own_buffer(gpa, executable, buffer);
    try add_part(gpa, executable, offset, buffer);
}

//
// Grows the file to `size` bytes, with zeros after the last part.
//
pub fn extend_executable(executable: *Executable, size: u64) void {
    assert(size >= executable.size);
    executable.size = size;
    assert(executable.size == size);
}

//
// Copies the file's bytes from `offset` into `buffer`, zeros where no part is, so a writer can
// hash the file a page at a time. `first_part` is the index of a part that ends after `offset` or
// any part before it, and the function returns the index to pass for the next range.
//
pub fn read_range(
    executable: *const Executable,
    first_part: usize,
    offset: u64,
    buffer: []u8,
) usize {
    assert(offset + buffer.len <= executable.size);

    @memset(buffer, 0);
    const parts = executable.parts.items;
    var index = first_part;
    while (index < parts.len and parts[index].offset + parts[index].bytes.len <= offset) {
        index += 1;
    }
    const end = offset + buffer.len;
    var scan = index;
    while (scan < parts.len and parts[scan].offset < end) : (scan += 1) {
        const part = parts[scan];
        const start = @max(part.offset, offset);
        const stop = @min(part.offset + part.bytes.len, end);
        const target = buffer[start - offset .. stop - offset];
        const bytes = part_bytes(&part, start - part.offset, target);
        if (bytes.ptr != target.ptr) {
            @memcpy(target, bytes);
        }
    }
    assert(index <= parts.len);
    return index;
}

//
// Is the most bytes of one part that write_executable hands the writer at once. A single write of
// a whole 100 MiB executable takes about 0.66 s on the Windows runner, while the same bytes
// written 8 MiB at a time take about 0.03 s, and the smaller writes cost nothing on the other
// platforms.
//
pub const write_chunk_length: usize = 8 * 1024 * 1024;

//
// Is the most bytes of a part with a source that write_executable reads and writes at once, so
// the copy holds little memory.
//
pub const source_chunk_length: usize = 256 * 1024;

//
// Writes the whole file to `writer`: each part in turn, with zeros in the gaps and after the last
// part.
//
pub fn write_executable(
    executable: *const Executable,
    writer: *std.Io.Writer,
) std.Io.Writer.Error!void {
    assert(executable.size > 0);

    var offset: u64 = 0;
    var source_buffer: [source_chunk_length]u8 = undefined;
    for (executable.parts.items) |*part| {
        assert(part.offset >= offset);
        try writer.splatByteAll(0, @intCast(part.offset - offset));
        var written: usize = 0;
        const chunk_length: usize = if (part.source == null) write_chunk_length else source_chunk_length;
        while (written < part.bytes.len) {
            const chunk_end = @min(written + chunk_length, part.bytes.len);
            if (part.source) |source| {
                const chunk = part_bytes(part, written, source_buffer[0 .. chunk_end - written]);
                if (source.failed) {
                    return error.WriteFailed;
                }
                try writer.writeAll(chunk);
            } else {
                try writer.writeAll(part.bytes[written..chunk_end]);
            }
            written = chunk_end;
        }
        offset = part.offset + part.bytes.len;
    }
    try writer.splatByteAll(0, @intCast(executable.size - offset));
}

//
// Returns the whole file in one buffer the caller owns, for the tests and for tools that need it
// whole.
//
pub fn executable_bytes(gpa: Allocator, executable: *const Executable) Allocator.Error![]u8 {
    const bytes = try gpa.alloc(u8, @intCast(executable.size));
    _ = read_range(executable, 0, 0, bytes);
    assert(bytes.len == executable.size);
    return bytes;
}

test {
    _ = @import("executable.test.zig");
}
