//
// Tests the ad-hoc code signature by reading every field back in big-endian order, as the kernel
// and codesign read it, and by hashing every page of the signed bytes again and comparing the
// hashes with the ones in the code directory.
//

const std = @import("std");
const code_signature = @import("macho-code-signature.zig");

const macho = std.macho;
const expectEqual = std.testing.expectEqual;
const expectEqualSlices = std.testing.expectEqualSlices;
const expectEqualStrings = std.testing.expectEqualStrings;
const Sha256 = std.crypto.hash.sha2.Sha256;

//
// Reads the big-endian u32 at `offset` of `bytes`, the way the kernel reads a signature field.
//
fn read_big_u32(bytes: []const u8, offset: u64) u32 {
    return std.mem.readInt(u32, bytes[offset..][0..4], .big);
}

//
// Reads the big-endian u64 at `offset` of `bytes`, the way the kernel reads a signature field.
//
fn read_big_u64(bytes: []const u8, offset: u64) u64 {
    return std.mem.readInt(u64, bytes[offset..][0..8], .big);
}

//
// Checks the page count at the edges of a page: a part page counts as a whole one, and an exact
// multiple of the page size fills its last page.
//
test "code_signature_page_count counts every part page" {
    try expectEqual(1, code_signature.code_signature_page_count(1));
    try expectEqual(1, code_signature.code_signature_page_count(4096));
    try expectEqual(2, code_signature.code_signature_page_count(4097));
    try expectEqual(2, code_signature.code_signature_page_count(8192));
}

//
// Checks the size against the sum of its parts: 12 bytes of SuperBlob, 8 of BlobIndex, 88 of
// CodeDirectory, 15 of identifier and 32 per page, rounded up to 8 bytes.
//
test "code_signature_size adds the headers and one hash per page" {
    try expectEqual(123, code_signature.code_signature_header_size);
    try expectEqual(160, code_signature.code_signature_size(1));
    try expectEqual(160, code_signature.code_signature_size(4096));
    try expectEqual(192, code_signature.code_signature_size(4097));
    try expectEqual(123 + 32 * 3 + 5, code_signature.code_signature_size(3 * 4096));
}

//
// Signs bytes that end part way into their third page, then reads back the SuperBlob, its
// BlobIndex, every field of the CodeDirectory, the identifier and each page hash, and checks the
// rounding bytes after the signature are zero. The hashes are worked out again here from the
// signed bytes, so a wrong page boundary or a hash of the wrong bytes fails the test.
//
test "write_code_signature writes a signature the kernel reads back" {
    var signed_bytes: [2 * 4096 + 100]u8 = undefined;
    for (&signed_bytes, 0..) |*byte, index| {
        byte.* = @truncate(index * 7 + 3);
    }
    var signature: [224]u8 = undefined;
    @memset(&signature, 0xaa);
    try expectEqual(signature.len, code_signature.code_signature_size(signed_bytes.len));
    code_signature.write_code_signature(&signature, &signed_bytes, 0x2000);

    const blob_size = 123 + 3 * 32;
    try expectEqual(macho.CSMAGIC_EMBEDDED_SIGNATURE, read_big_u32(&signature, 0));
    try expectEqual(blob_size, read_big_u32(&signature, 4));
    try expectEqual(1, read_big_u32(&signature, 8));
    try expectEqual(macho.CSSLOT_CODEDIRECTORY, read_big_u32(&signature, 12));
    try expectEqual(20, read_big_u32(&signature, 16));

    const directory = signature[20..];
    try expectEqual(macho.CSMAGIC_CODEDIRECTORY, read_big_u32(directory, 0));
    try expectEqual(blob_size - 20, read_big_u32(directory, 4));
    try expectEqual(macho.CS_SUPPORTSEXECSEG, read_big_u32(directory, 8));
    try expectEqual(macho.CS_ADHOC | macho.CS_LINKER_SIGNED, read_big_u32(directory, 12));
    const hash_offset = read_big_u32(directory, 16);
    try expectEqual(88 + 15, hash_offset);
    try expectEqual(88, read_big_u32(directory, 20));
    try expectEqual(0, read_big_u32(directory, 24));
    try expectEqual(3, read_big_u32(directory, 28));
    try expectEqual(signed_bytes.len, read_big_u32(directory, 32));
    try expectEqual(32, directory[36]);
    try expectEqual(macho.CS_HASHTYPE_SHA256, directory[37]);
    try expectEqual(0, directory[38]);
    try expectEqual(12, directory[39]);
    try expectEqual(0, read_big_u32(directory, 40));
    try expectEqual(0, read_big_u32(directory, 44));
    try expectEqual(0, read_big_u32(directory, 48));
    try expectEqual(0, read_big_u32(directory, 52));
    try expectEqual(0, read_big_u64(directory, 56));
    try expectEqual(0, read_big_u64(directory, 64));
    try expectEqual(0x2000, read_big_u64(directory, 72));
    try expectEqual(macho.CS_EXECSEG_MAIN_BINARY, read_big_u64(directory, 80));
    try expectEqualStrings("jsn-executable", directory[88..102]);
    try expectEqual(0, directory[102]);

    const page_ends = [3]u64{ 4096, 8192, signed_bytes.len };
    var page_start: u64 = 0;
    for (page_ends, 0..) |page_end, page_index| {
        var expected_hash: [32]u8 = undefined;
        Sha256.hash(signed_bytes[page_start..page_end], &expected_hash, .{});
        try expectEqualSlices(
            u8,
            &expected_hash,
            directory[hash_offset + page_index * 32 ..][0..32],
        );
        page_start = page_end;
    }
    try expectEqualSlices(u8, &.{ 0, 0, 0, 0, 0 }, signature[blob_size..]);
}

//
// Checks one page of signed bytes gets one hash, and that a byte changed in the signed bytes
// changes that hash, so the signature covers every byte before it.
//
test "write_code_signature hashes every signed byte" {
    var signed_bytes = [_]u8{0x11} ** 100;
    var first_signature: [160]u8 = undefined;
    code_signature.write_code_signature(&first_signature, &signed_bytes, 100);
    signed_bytes[99] = 0x12;
    var second_signature: [160]u8 = undefined;
    code_signature.write_code_signature(&second_signature, &signed_bytes, 100);

    try expectEqual(1, read_big_u32(&first_signature, 20 + 28));
    try expectEqualSlices(u8, first_signature[0..123], second_signature[0..123]);
    try expectEqual(false, std.mem.eql(u8, first_signature[123..155], second_signature[123..155]));
}

//
// Writes a BlobIndex whose fields have distinct bytes and checks each field comes out with its
// most significant byte first, at the offset given, and that the returned offset is just past it.
//
test "__write_code_signature_struct writes the fields big-endian" {
    var signature = [_]u8{0} ** 12;
    const blob_index: macho.BlobIndex = .{
        .type = 0x01020304,
        .offset = 0x05060708,
    };
    const end = code_signature.__write_code_signature_struct(
        macho.BlobIndex,
        &blob_index,
        &signature,
        2,
    );
    try expectEqual(10, end);
    try expectEqualSlices(u8, &.{ 0, 0, 1, 2, 3, 4, 5, 6, 7, 8, 0, 0 }, &signature);
}
