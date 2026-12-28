//
// Holds an executable the linker has made as a list of parts: byte slices at file offsets, with
// zeros in every gap between them. A part either borrows bytes that outlive the executable, such
// as the runtime image jsn embeds, or owns a buffer the executable frees, so the linker copies
// only the bytes it changes and main.zig streams the parts to the file. A part that borrows the
// runtime image built into the compiler is read a piece at a time through part_bytes, which keeps
// the pages it has read from counting toward the compile's memory, so the compile's peak memory
// does not grow by the runtime's size. It also describes the
// segments the format writers turn into program headers, load commands or section headers.
//

const std = @import("std");
const builtin = @import("builtin");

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
    // The bytes, borrowed or owned by the executable.
    //
    bytes: []const u8,

    //
    // Whether the bytes are read-only pages of the compiler's own file, the runtime image built
    // into it, which the readers below take through part_bytes a piece at a time, so the pages
    // they read do not stay counted in the compile's memory. Reading them so changes no byte, only
    // how much memory the compile holds.
    //
    releasable: bool = false,

    //
    // The changes to make to the bytes as they are read, in offset order: the relocations of the
    // runtime's code and data that the linker works out for where the runtime lands, so a part
    // can borrow the runtime package's bytes unchanged. Borrowed.
    //
    patches: []const Patch = &.{},

    //
    // For a releasable part, the read-only bytes of the compiler's own file the part's bytes lie
    // in, which may all be released: the reader lets go of every page wholly inside them that it
    // has read, even one that holds bytes of other parts, which the system reads again from the
    // file when they are needed. Empty to release only pages wholly inside the part's own bytes.
    //
    release_bounds: []const u8 = &.{},
};

//
// One change to a part's bytes, made as they are read.
//
pub const Patch = struct {
    //
    // The offset in the part of the first byte it changes.
    //
    offset: u32,

    //
    // How many bytes it changes, at most 8.
    //
    size: u8,

    //
    // The new bytes, little-endian, in the low `size` bytes.
    //
    value: u64,
};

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
    // The patch lists the executable owns, which parts point into.
    //
    owned_patches: std.ArrayList([]Patch) = .empty,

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
    for (executable.owned_patches.items) |patches| {
        gpa.free(patches);
    }
    executable.owned_patches.deinit(gpa);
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
// Adds a part that borrows `bytes` at `offset`, as add_part does, and that is released as it is
// read. `bytes` must be read-only memory of the compiler's own file, such as the runtime image
// built into it, which the system can read again from the file.
//
pub fn add_releasable_part(
    gpa: Allocator,
    executable: *Executable,
    offset: u64,
    bytes: []const u8,
) Allocator.Error!void {
    try add_part(gpa, executable, offset, bytes);
    if (bytes.len > 0) {
        executable.parts.items[executable.parts.items.len - 1].releasable = true;
    }
}

//
// Adds a releasable part, as add_releasable_part does, whose bytes `patches` change as they are
// read and whose reads release pages anywhere in `release_bounds`, which holds `bytes`.
//
pub fn add_patched_part(
    gpa: Allocator,
    executable: *Executable,
    offset: u64,
    bytes: []const u8,
    patches: []const Patch,
    release_bounds: []const u8,
) Allocator.Error!void {
    assert(@intFromPtr(bytes.ptr) >= @intFromPtr(release_bounds.ptr));
    assert(@intFromPtr(bytes.ptr) + bytes.len <= @intFromPtr(release_bounds.ptr) + release_bounds.len);

    try add_releasable_part(gpa, executable, offset, bytes);
    if (bytes.len > 0) {
        const part = &executable.parts.items[executable.parts.items.len - 1];
        part.patches = patches;
        part.release_bounds = release_bounds;
    }
}

//
// Is the most bytes of a releasable part that write_executable and the other readers take at
// once, so a compile holds no more than this much of the runtime image in memory at a time.
//
pub const release_chunk_length: usize = 256 * 1024;

//
// Gives the part's bytes from `start` for `buffer.len` bytes. A part that is not releasable gives
// a slice of its own bytes. A releasable part gives `buffer`, filled with its bytes by
// copy_built_in, and then lets go of the pages read so far with release_read_bytes, so a reader
// that takes the part a piece at a time holds about one piece of it in memory.
//
pub fn part_bytes(part: *const Part, start: usize, buffer: []u8) []const u8 {
    assert(start + buffer.len <= part.bytes.len);

    const bytes = part.bytes[start..][0..buffer.len];
    if (!part.releasable and part.patches.len == 0) {
        return bytes;
    }
    if (part.releasable) {
        copy_built_in(bytes, buffer);
        release_read_bytes(part, start, start + buffer.len);
    } else {
        @memcpy(buffer, bytes);
    }
    apply_patches(part.patches, start, buffer);
    return buffer;
}

//
// Makes the changes of `patches`, sorted by offset, that fall in the bytes `buffer` holds, which
// start at `start` in their part. A patch that only partly falls in them changes the bytes that
// do.
//
pub fn apply_patches(patches: []const Patch, start: usize, buffer: []u8) void {
    if (patches.len == 0) return;
    const end = start + buffer.len;
    // The first patch that could reach `start`: one that starts at most 7 bytes before it.
    var low: usize = 0;
    var high: usize = patches.len;
    while (low < high) {
        const middle = low + (high - low) / 2;
        if (@as(usize, patches[middle].offset) + 8 <= start) {
            low = middle + 1;
        } else {
            high = middle;
        }
    }
    var index = low;
    while (index < patches.len and patches[index].offset < end) : (index += 1) {
        const patch = patches[index];
        const patch_start: usize = patch.offset;
        // A patch that lies wholly in the copied range, as nearly all do, is one store.
        if (patch_start >= start and patch_start + patch.size <= end) {
            const at = patch_start - start;
            switch (patch.size) {
                4 => {
                    std.mem.writeInt(u32, buffer[at..][0..4], @truncate(patch.value), .little);
                    continue;
                },
                8 => {
                    std.mem.writeInt(u64, buffer[at..][0..8], patch.value, .little);
                    continue;
                },
                else => {},
            }
        }
        var byte: usize = 0;
        while (byte < patch.size) : (byte += 1) {
            const at = @as(usize, patch.offset) + byte;
            if (at < start or at >= end) continue;
            buffer[at - start] = @truncate(patch.value >> @intCast(8 * byte));
        }
    }
}

//
// Copies `source`, bytes of the runtime image built into the compiler, into `target`. On macOS it
// reads them through mach_vm_read, which copies the pages of the compiler's file into a new
// region without mapping them where the image lies, and gives the region back with
// vm_deallocate, since macOS keeps every page of the image that is read in place counted in the
// process's resident size, whatever madvise or msync is told (CI's macOS runners showed both
// leaving it unchanged). mach_vm_read copies small reads through the process's own mapping, so
// the readers take 64 KiB or more at a time. Where mach_vm_read fails, it copies the bytes in
// place, and the compile goes on holding more memory, with every byte the same. Elsewhere it
// copies the bytes in place, and release_read_bytes lets go of them.
//
fn copy_built_in(source: []const u8, target: []u8) void {
    assert(source.len == target.len);

    if (builtin.os.tag == .macos and source.len > 0) {
        const page_size = std.heap.pageSize();
        const first = std.mem.alignBackward(usize, @intFromPtr(source.ptr), page_size);
        const end = std.mem.alignForward(usize, @intFromPtr(source.ptr) + source.len, page_size);
        const task = std.c.mach_task_self();
        var region: std.c.vm_offset_t = 0;
        var region_length: std.c.mach_msg_type_number_t = 0;
        if (std.c.mach_vm_read(task, first, end - first, &region, &region_length) == 0) {
            const copy: [*]const u8 = @ptrFromInt(region);
            @memcpy(target, copy[@intFromPtr(source.ptr) - first ..][0..source.len]);
            _ = std.c.vm_deallocate(task, region, region_length);
            return;
        }
    }
    @memcpy(target, source);
}

//
// Releases the pages of a releasable part that lie wholly inside its bytes, from the page that
// holds byte `start` up to the page that holds byte `stop`, which a reader still needs. A reader
// that has read the part's bytes up to `stop` calls it, and calls with a later `start` and `stop`
// as it goes on, so each page is released once, after its last byte has been read. A part that is
// not releasable is left as it is.
//
pub fn release_read_bytes(part: *const Part, start: usize, stop: usize) void {
    assert(start <= stop);
    assert(stop <= part.bytes.len);

    if (!part.releasable) {
        return;
    }
    const area = if (part.release_bounds.len > 0) part.release_bounds else part.bytes;
    const into = @intFromPtr(part.bytes.ptr) - @intFromPtr(area.ptr);
    const range = released_range(
        @intFromPtr(area.ptr),
        area.len,
        into + start,
        into + stop,
        std.heap.pageSize(),
    );
    if (range.length > 0) {
        release_pages(range.address, range.length);
    }
}

//
// Releases every page wholly inside `bytes`, read-only memory of the compiler's own file, such as
// the runtime package's tables the linker has finished reading, so they no longer count in the
// compile's memory. The system reads them again from the file if they are needed.
//
pub fn release_built_in(bytes: []const u8) void {
    const range = released_range(@intFromPtr(bytes.ptr), bytes.len, 0, bytes.len, std.heap.pageSize());
    if (range.length > 0) {
        release_pages(range.address, range.length);
    }
}

//
// A run of whole pages for release_pages: its first address and its length in bytes, zero when
// there is nothing to release.
//
pub const PageRange = struct {
    //
    // The address of the first page, a multiple of the page size.
    //
    address: usize,

    //
    // The number of bytes, a multiple of the page size.
    //
    length: usize,
};

//
// Gives the pages release_read_bytes releases for bytes at `base` of `length` bytes, read from
// `start` up to `stop`, with pages of `page_size` bytes: the pages wholly inside the bytes, from
// the page that holds `start` up to the page that holds `stop`, which is still being read. Pages
// that reach outside the bytes are never released, since other data may share them. It is pub
// for the tests.
//
pub fn released_range(
    base: usize,
    length: usize,
    start: usize,
    stop: usize,
    page_size: usize,
) PageRange {
    assert(start <= stop);
    assert(stop <= length);
    assert(std.math.isPowerOfTwo(page_size));

    const first_whole = std.mem.alignForward(usize, base, page_size);
    const end_whole = std.mem.alignBackward(usize, base + length, page_size);
    const from = @max(first_whole, std.mem.alignBackward(usize, base + start, page_size));
    const to = @min(end_whole, std.mem.alignBackward(usize, base + stop, page_size));
    if (from >= to) {
        return .{ .address = from, .length = 0 };
    }
    return .{ .address = from, .length = to - from };
}

//
// Tells the system that the read-only pages from `address` for `length` bytes, both multiples of
// the page size, will not be read again soon, so it may drop them from memory. On Linux that is
// madvise with MADV_DONTNEED, which unmaps the pages of a private file mapping, so they are read
// again from the file. On Windows it is VirtualUnlock, which removes pages that are not locked
// from the process's working set. On macOS there is nothing to release, since copy_built_in never
// maps the pages in place. Each is advice: where the system refuses it, the pages stay in memory
// and the compile goes on, holding more memory, with every byte the same.
//
fn release_pages(address: usize, length: usize) void {
    assert(address % std.heap.pageSize() == 0);
    assert(length % std.heap.pageSize() == 0);

    switch (builtin.os.tag) {
        .linux => {
            const pointer: [*]align(std.heap.page_size_min) u8 = @ptrFromInt(address);
            std.posix.madvise(pointer, length, std.posix.MADV.DONTNEED) catch {};
        },
        .macos => {},
        .windows => {
            _ = VirtualUnlock(@ptrFromInt(address), length);
        },
        else => {},
    }
}

//
// Windows's VirtualUnlock, which the standard library does not declare. Called on pages that are
// not locked, it removes them from the process's working set and returns false with
// ERROR_NOT_LOCKED, which release_pages ignores.
//
extern "kernel32" fn VirtualUnlock(
    address: ?*anyopaque,
    size: usize,
) callconv(.winapi) std.os.windows.BOOL;

//
// Hands `patches`, allocated with `gpa`, to the executable, which frees it with the executable.
// It frees `patches` at once when it cannot keep it.
//
pub fn own_patches(gpa: Allocator, executable: *Executable, patches: []Patch) Allocator.Error!void {
    executable.owned_patches.append(gpa, patches) catch |err| {
        gpa.free(patches);
        return err;
    };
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
        const bytes = part_bytes(&part, @intCast(start - part.offset), target);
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
// Writes the whole file to `writer`: each part in turn, with zeros in the gaps and after the last
// part.
//
pub fn write_executable(
    executable: *const Executable,
    writer: *std.Io.Writer,
) std.Io.Writer.Error!void {
    assert(executable.size > 0);

    var offset: u64 = 0;
    var buffer: [release_chunk_length]u8 = undefined;
    for (executable.parts.items) |*part| {
        assert(part.offset >= offset);
        try writer.splatByteAll(0, @intCast(part.offset - offset));
        const is_copied = part.releasable or part.patches.len > 0;
        const chunk_length = if (is_copied) release_chunk_length else write_chunk_length;
        var written: usize = 0;
        while (written < part.bytes.len) {
            const chunk_end = @min(written + chunk_length, part.bytes.len);
            if (is_copied) {
                try writer.writeAll(part_bytes(part, written, buffer[0 .. chunk_end - written]));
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
