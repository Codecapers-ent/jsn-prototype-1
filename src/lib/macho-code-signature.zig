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

const assert = std.debug.assert;
const macho = std.macho;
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
// Writes into `signature` the ad-hoc code signature of `signed_bytes`, the whole file before the
// signature, so macOS accepts the executable. `text_segment_size` is the file size of the __TEXT
// segment, which the code directory names as the executable segment of the main program.
// `signature` must be exactly code_signature_size(signed_bytes.len) long.
//
pub fn write_code_signature(
    signature: []u8,
    signed_bytes: []const u8,
    text_segment_size: u64,
) void {
    assert(signature.len == code_signature_size(signed_bytes.len));
    assert(signed_bytes.len <= std.math.maxInt(u32));
    assert(text_segment_size <= signed_bytes.len);

    const page_count = code_signature_page_count(signed_bytes.len);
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
        .codeLimit = @intCast(signed_bytes.len),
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

    //
    // Each page hash covers 4 KiB of the file, and the last one covers what is left before the
    // signature.
    //
    var page_index: u64 = 0;
    while (page_index < page_count) : (page_index += 1) {
        const page_start = page_index * code_signature_page_size;
        const page_end = @min(page_start + code_signature_page_size, signed_bytes.len);
        Sha256.hash(
            signed_bytes[page_start..page_end],
            signature[offset..][0..hash_size],
            .{},
        );
        offset += hash_size;
    }
    assert(offset == blob_size);
    @memset(signature[offset..], 0);
}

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
