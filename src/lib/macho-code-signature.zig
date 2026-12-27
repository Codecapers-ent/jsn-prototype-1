//
// Writes the ad-hoc code signature that ends a Mach-O executable, laid out as Zig's linker
// (src/link/MachO/CodeSignature.zig) and Apple's ld write it for an executable with no
// entitlements: a SuperBlob holding one CodeDirectory, which lists the SHA-256 hash of every
// 4 KiB page of the file before the signature. macOS on Apple silicon runs only signed code, and
// an ad-hoc signature is made from the file alone, with no certificate.
//
// Every field of the signature is big-endian, as the kernel and codesign read it.
//

const std = @import("std");
const builtin = @import("builtin");
const executable_module = @import("executable.zig");

const assert = std.debug.assert;
const macho = std.macho;
const Executable = executable_module.Executable;
const Sha256 = std.crypto.hash.sha2.Sha256;

//
// The name the signature gives the executable. Zig's linker uses the output file name, but the
// compiler writes the file bytes before it knows that name, and one fixed name keeps the bytes of
// an executable the same wherever it is written.
//
pub const code_signature_identifier = "jsn-executable";

//
// The size of each page the code directory hashes. 4 KiB is the page size Apple's codesign tool
// uses on both processors, and the kernel checks a signature of 4 KiB pages on aarch64 too, where
// a memory page is 16 KiB. One page size keeps the signature the same for both targets.
//
pub const code_signature_page_size: u64 = 4096;

//
// The size of one page hash: a whole SHA-256 digest, the hash CS_HASHTYPE_SHA256 names.
//
const hash_size = Sha256.digest_length;

//
// The size of everything before the page hashes: the SuperBlob header, its one BlobIndex, the
// CodeDirectory header and the identifier with its terminating zero byte.
//
pub const code_signature_header_size: u64 = @sizeOf(macho.SuperBlob) + @sizeOf(macho.BlobIndex) +
    @sizeOf(macho.CodeDirectory) + code_signature_identifier.len + 1;

//
// The offset of the CodeDirectory from the start of the SuperBlob: right after the SuperBlob
// header and its one BlobIndex.
//
const code_directory_offset: u32 = @sizeOf(macho.SuperBlob) + @sizeOf(macho.BlobIndex);

//
// The fewest pages one task hashes. A file of fewer than twice this many pages is hashed on the
// calling thread alone, as starting a thread costs more than hashing 1 MiB.
//
pub const code_signature_task_page_min: u64 = 256;

//
// The most tasks the pages are hashed on at once. Hashing is most of the time a compile for macOS
// takes on a processor with no SHA-256 instructions, such as the Intel processors of the macOS
// runners, and 8 tasks keep every core of those machines busy.
//
pub const code_signature_task_max: u64 = 8;

//
// The signature is written by copying the native structs after swapping their bytes, so the
// compiler must run on a little-endian machine, and the structs must have the sizes Apple's
// cs_blobs.h gives, with no padding between fields.
//
comptime {
    assert(builtin.cpu.arch.endian() == .little);
    assert(@sizeOf(macho.SuperBlob) == 12);
    assert(@sizeOf(macho.BlobIndex) == 8);
    assert(@sizeOf(macho.CodeDirectory) == 88);
    assert(std.math.isPowerOfTwo(code_signature_page_size));
    assert(hash_size == 32);
    assert(code_signature_task_page_min >= 1);
    assert(code_signature_task_max >= 1);
}

//
// Returns the number of pages the code directory hashes for a file whose signature starts at
// `code_limit`, counting the last part page as a whole one, so the size and the writer agree.
//
pub fn code_signature_page_count(code_limit: u64) u64 {
    assert(code_limit > 0);
    const page_count = std.math.divCeil(u64, code_limit, code_signature_page_size) catch
        unreachable;
    assert(page_count * code_signature_page_size >= code_limit);
    return page_count;
}

//
// Returns the number of bytes the file keeps for the signature of the `code_limit` bytes before
// it, so the Mach-O layout knows the file size before anything is written. The size is rounded up
// to 8 bytes as Zig's linker rounds it, and the bytes past the signature itself are zero.
//
pub fn code_signature_size(code_limit: u64) u64 {
    const unrounded_size = code_signature_header_size +
        code_signature_page_count(code_limit) * hash_size;
    const size = std.mem.alignForward(u64, unrounded_size, 8);
    assert(size >= unrounded_size);
    assert(size % 8 == 0);
    return size;
}

//
// Writes into `signature` the ad-hoc code signature of the first `code_limit` bytes of
// `executable`, the whole file before the signature, so macOS accepts the executable.
// `text_segment_size` is the file size of the __TEXT segment, which the code directory names as
// the executable segment of the main program.
// `signature` must be exactly code_signature_size(code_limit) long. The pages are hashed on
// up to code_signature_task_count(page count) tasks at once, which `io` runs.
//
pub fn write_code_signature(
    io: std.Io,
    signature: []u8,
    executable: *const Executable,
    code_limit: u64,
    text_segment_size: u64,
) void {
    assert(signature.len == code_signature_size(code_limit));
    assert(code_limit <= std.math.maxInt(u32));
    assert(text_segment_size <= code_limit);

    const page_count = code_signature_page_count(code_limit);
    const blob_size: u32 = @intCast(code_signature_header_size + page_count * hash_size);
    const identifier_offset: u32 = @sizeOf(macho.CodeDirectory);
    const super_blob: macho.SuperBlob = .{
        .magic = macho.CSMAGIC_EMBEDDED_SIGNATURE,
        .length = blob_size,
        .count = 1,
    };
    const blob_index: macho.BlobIndex = .{
        .type = macho.CSSLOT_CODEDIRECTORY,
        .offset = code_directory_offset,
    };
    const code_directory: macho.CodeDirectory = .{
        .magic = macho.CSMAGIC_CODEDIRECTORY,
        .length = blob_size - code_directory_offset,
        .version = macho.CS_SUPPORTSEXECSEG,
        .flags = macho.CS_ADHOC | macho.CS_LINKER_SIGNED,
        .hashOffset = identifier_offset + code_signature_identifier.len + 1,
        .identOffset = identifier_offset,
        .nSpecialSlots = 0,
        .nCodeSlots = @intCast(page_count),
        .codeLimit = @intCast(code_limit),
        .hashSize = hash_size,
        .hashType = macho.CS_HASHTYPE_SHA256,
        .platform = 0,
        .pageSize = std.math.log2_int(u64, code_signature_page_size),
        .spare2 = 0,
        .scatterOffset = 0,
        .teamOffset = 0,
        .spare3 = 0,
        .codeLimit64 = 0,
        .execSegBase = 0,
        .execSegLimit = text_segment_size,
        .execSegFlags = macho.CS_EXECSEG_MAIN_BINARY,
    };

    var offset: u64 = 0;
    offset = __write_code_signature_struct(macho.SuperBlob, &super_blob, signature, offset);
    offset = __write_code_signature_struct(macho.BlobIndex, &blob_index, signature, offset);
    assert(offset == code_directory_offset);
    offset = __write_code_signature_struct(
        macho.CodeDirectory,
        &code_directory,
        signature,
        offset,
    );
    @memcpy(signature[offset..][0..code_signature_identifier.len], code_signature_identifier);
    offset += code_signature_identifier.len;
    signature[offset] = 0;
    offset += 1;
    assert(offset == code_directory_offset + code_directory.hashOffset);

    const hashes = signature[offset..][0 .. page_count * hash_size];
    __write_code_signature_hashes(io, hashes, executable, code_limit);
    offset += hashes.len;
    assert(offset == blob_size);
    @memset(signature[offset..], 0);
}

//
// Returns how many tasks hash the `page_count` pages of a signature: one per
// code_signature_task_page_min pages, at least 1 and at most code_signature_task_max.
//
pub fn code_signature_task_count(page_count: u64) u64 {
    assert(page_count >= 1);

    const task_count = std.math.clamp(
        page_count / code_signature_task_page_min,
        1,
        code_signature_task_max,
    );
    assert(task_count <= page_count);
    return task_count;
}

//
// Writes the hash of every page of the first `code_limit` bytes of `executable` into `hashes`, one
// after another. The pages are
// split into code_signature_task_count runs of the same length but the last. Each run but the first
// is hashed by a task `io` runs at the same time as the calling thread, which hashes the first run,
// or by the calling thread when `io` cannot start another task.
//
pub fn __write_code_signature_hashes(
    io: std.Io,
    hashes: []u8,
    executable: *const Executable,
    code_limit: u64,
) void {
    const page_count = code_signature_page_count(code_limit);
    assert(hashes.len == page_count * hash_size);

    const task_count = code_signature_task_count(page_count);
    const task_page_count = std.math.divCeil(u64, page_count, task_count) catch unreachable;
    assert((task_count - 1) * task_page_count < page_count);

    const hash_pages = __write_code_signature_hash_pages;
    var group: std.Io.Group = .init;
    var task_index: u64 = 1;
    while (task_index < task_count) : (task_index += 1) {
        const first_page = task_index * task_page_count;
        const end_page = @min(first_page + task_page_count, page_count);
        const arguments = .{ hashes, executable, code_limit, first_page, end_page };
        group.concurrent(io, hash_pages, arguments) catch @call(.auto, hash_pages, arguments);
    }
    hash_pages(hashes, executable, code_limit, 0, @min(task_page_count, page_count));

    //
    // Hashing reaches no cancelation point, so a cancel only reaches the await, once every task is
    // done. The cancel is passed on to the caller's next cancelation point.
    //
    group.await(io) catch io.recancel();
}

//
// Writes the hashes of the pages from `first_page` up to `end_page` of the first `code_limit`
// bytes of `executable` into their places in `hashes`. Each page hash covers 4 KiB of the file,
// and the last page covers what is left before the signature. The pages are copied out of the
// executable's parts code_signature_block_pages at a time into a buffer first, with zeros where
// no part is, since read_range takes the runtime image built into the compiler 64 KiB or more at
// a time to keep its pages out of the compile's memory on macOS (copy_built_in in executable.zig).
//
pub fn __write_code_signature_hash_pages(
    hashes: []u8,
    executable: *const Executable,
    code_limit: u64,
    first_page: u64,
    end_page: u64,
) void {
    assert(first_page < end_page);
    assert(end_page * hash_size <= hashes.len);

    var block: [code_signature_block_pages * code_signature_page_size]u8 = undefined;
    var part_index: usize = 0;
    var block_first = first_page;
    while (block_first < end_page) {
        const block_end = @min(block_first + code_signature_block_pages, end_page);
        const block_start = block_first * code_signature_page_size;
        const block_stop = @min(block_end * code_signature_page_size, code_limit);
        assert(block_start < block_stop);
        const bytes = block[0 .. block_stop - block_start];
        part_index = executable_module.read_range(executable, part_index, block_start, bytes);
        var page_index = block_first;
        while (page_index < block_end) : (page_index += 1) {
            const page_start = (page_index - block_first) * code_signature_page_size;
            const page_stop = @min(page_start + code_signature_page_size, bytes.len);
            assert(page_start < page_stop);
            const page = bytes[page_start..page_stop];
            Sha256.hash(page, hashes[page_index * hash_size ..][0..hash_size], .{});
        }
        block_first = block_end;
    }
}

//
// How many 4 KiB pages __write_code_signature_hash_pages reads at once: 64 KiB, enough for
// copy_built_in to read the runtime image's pages on macOS without mapping them in place.
//
pub const code_signature_block_pages: u64 = 16;

//
// Copies `value` into `signature` at `offset` with the bytes of every field swapped, from the
// compiler's little-endian order to the big-endian order the kernel reads, and returns the
// offset after it, so write_code_signature can lay the headers one after another.
//
pub fn __write_code_signature_struct(
    comptime Struct: type,
    value: *const Struct,
    signature: []u8,
    offset: u64,
) u64 {
    assert(offset + @sizeOf(Struct) <= signature.len);

    var big_endian_value = value.*;
    std.mem.byteSwapAllFields(Struct, &big_endian_value);
    @memcpy(signature[offset..][0..@sizeOf(Struct)], std.mem.asBytes(&big_endian_value));
    const end = offset + @sizeOf(Struct);
    assert(end > offset);
    return end;
}

test {
    _ = @import("macho-code-signature.test.zig");
}
