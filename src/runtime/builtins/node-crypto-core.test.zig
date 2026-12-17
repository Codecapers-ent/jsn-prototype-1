//
// Tests node-crypto-core.zig against known-answer vectors: every hash of
// "abc" as Node.js v26.15.0 computes it, the RFC vectors for HMAC, PBKDF2,
// HKDF, scrypt, AES-CCM and ChaCha20-Poly1305, the FIPS 197 AES block
// examples, the NIST SP 800-38A mode examples and AES-GCM examples, and
// round trips through every cipher mode with the input split into chunks, so
// the streaming state of each mode is exercised across chunk boundaries.
//
const std = @import("std");
const core = @import("node-crypto-core.zig");

const testing = std.testing;

//
// Decodes a hexadecimal string into out and returns the filled slice, so a
// test writes keys, initial vectors and messages in the form the published
// vectors use.
//
fn bytes_from_hex(out: []u8, hex: []const u8) []u8 {
    const decoded = std.fmt.hexToBytes(out, hex) catch unreachable;
    return decoded;
}

//
// Checks that actual bytes equal the bytes a hexadecimal string spells, the
// form every known-answer vector in this file is written in.
//
fn expect_hex(actual: []const u8, expected_hex: []const u8) !void {
    var expected: [512]u8 = undefined;
    const expected_bytes = bytes_from_hex(&expected, expected_hex);
    try testing.expectEqualSlices(u8, expected_bytes, actual);
}

//
// Holds the result of running one cipher operation in a test: the output
// bytes in a fixed buffer, their count, and the authentication tag with its
// length for the authenticated modes.
//
const CipherRun = struct {
    //
    // The output bytes the operation wrote, valid up to output_length.
    //
    output: [512]u8,
    //
    // The count of valid output bytes.
    //
    output_length: usize,
    //
    // The authentication tag an encryption produced, zero-padded past
    // tag_length. Zero for modes without a tag.
    //
    tag: [16]u8,
    //
    // The tag length in force for the operation.
    //
    tag_length: u32,
};

//
// Runs one cipher operation over input in chunks of chunk_size bytes and
// returns its output and tag. The associated data, expected tag, tag length
// and padding setting let one helper serve every mode test; a null associated
// data skips set_aad and a null expected tag skips set_auth_tag.
//
fn run_cipher(
    encrypting: bool,
    mode: core.CipherMode,
    key: []const u8,
    iv: []const u8,
    aad: ?[]const u8,
    input: []const u8,
    chunk_size: usize,
    tag_length: u32,
    expected_tag: ?[]const u8,
    auto_padding: bool,
) !CipherRun {
    var cipher = if (encrypting)
        try core.Cipher.init_encrypt(mode, key, iv, testing.allocator)
    else
        try core.Cipher.init_decrypt(mode, key, iv, testing.allocator);
    defer cipher.deinit();
    cipher.set_auto_padding(auto_padding);
    if (core.cipher_mode_is_aead(mode)) {
        try cipher.set_tag_length(tag_length);
    }
    if (aad) |aad_bytes| {
        if (core.cipher_mode_is_aead(mode)) {
            cipher.set_aad(aad_bytes);
        }
    }
    if (expected_tag) |tag_bytes| {
        cipher.set_auth_tag(tag_bytes);
    }
    var run = CipherRun{
        .output = [_]u8{0} ** 512,
        .output_length = 0,
        .tag = [_]u8{0} ** 16,
        .tag_length = tag_length,
    };
    var offset: usize = 0;
    while (offset < input.len) {
        const chunk = input[offset..][0..@min(chunk_size, input.len - offset)];
        var chunk_out: [512]u8 = undefined;
        const written = cipher.update(chunk, &chunk_out);
        @memcpy(run.output[run.output_length..][0..written], chunk_out[0..written]);
        run.output_length += written;
        offset += chunk.len;
    }
    var final_out: [64]u8 = undefined;
    const final_written = try cipher.final(&final_out);
    @memcpy(
        run.output[run.output_length..][0..final_written],
        final_out[0..final_written],
    );
    run.output_length += final_written;
    if (core.cipher_mode_is_aead(mode) and encrypting) {
        run.tag = cipher.auth_tag();
    }
    return run;
}

//
// Returns the output bytes of a cipher run as a slice, for comparison
// against a vector or a round-trip input.
//
fn run_output(run: *const CipherRun) []const u8 {
    return run.output[0..run.output_length];
}

test "every hash algorithm digests abc as node does" {
    const cases = [_]struct {
        algorithm: core.HashAlgorithm,
        digest_hex: []const u8,
    }{
        .{ .algorithm = .md5, .digest_hex = "900150983cd24fb0d6963f7d28e17f72" },
        .{ .algorithm = .sha1, .digest_hex = "a9993e364706816aba3e25717850c26c9cd0d89d" },
        .{
            .algorithm = .sha224,
            .digest_hex = "23097d223405d8228642a477bda255b32aadbce4bda0b3f7e36c9da7",
        },
        .{
            .algorithm = .sha256,
            .digest_hex = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
        },
        .{
            .algorithm = .sha384,
            .digest_hex = "cb00753f45a35e8bb5a03d699ac65007272c32ab0eded1631a8b605a43ff5bed" ++
                "8086072ba1e7cc2358baeca134c825a7",
        },
        .{
            .algorithm = .sha512,
            .digest_hex = "ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a" ++
                "2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f",
        },
        .{
            .algorithm = .sha512_224,
            .digest_hex = "4634270f707b6a54daae7530460842e20e37ed265ceee9a43e8924aa",
        },
        .{
            .algorithm = .sha512_256,
            .digest_hex = "53048e2681941ef99b2e29b76b4c7dabe4c2d0c634fc6d46e0e2f13107e7af23",
        },
        .{
            .algorithm = .sha3_224,
            .digest_hex = "e642824c3f8cf24ad09234ee7d3c766fc9a3a5168d0c94ad73b46fdf",
        },
        .{
            .algorithm = .sha3_256,
            .digest_hex = "3a985da74fe225b2045c172d6bd390bd855f086e3e9d525b46bfe24511431532",
        },
        .{
            .algorithm = .sha3_384,
            .digest_hex = "ec01498288516fc926459f58e2c6ad8df9b473cb0fc08c2596da7cf0e49be" ++
                "4b298d88cea927ac7f539f1edf228376d25",
        },
        .{
            .algorithm = .sha3_512,
            .digest_hex = "b751850b1a57168a5693cd924b6b096e08f621827444f70d884f5d0240d2712e" ++
                "10e116e9192af3c91a7ec57647e3934057340b4cf408d5a56592f8274eec53f0",
        },
        .{ .algorithm = .shake128, .digest_hex = "5881092dd818bf5cf8a3ddb793fbcba7" },
        .{
            .algorithm = .shake256,
            .digest_hex = "483366601360a8771c6863080cc4114d8db44530f8f1e1ee4f94ea37e78b5739",
        },
        .{
            .algorithm = .blake2b512,
            .digest_hex = "ba80a53f981c4d0d6a2797b69f12f6e94c212f14685ac4b74b12bb6fdbffa2d" ++
                "17d87c5392aab792dc252d5de4533cc9518d38aa8dbf1925ab92386edd4009923",
        },
        .{
            .algorithm = .blake2s256,
            .digest_hex = "508c5e8c327c14e2e1a72ba34eeb452f37458b209ed63a294d999b4c86675982",
        },
        .{ .algorithm = .ripemd160, .digest_hex = "8eb208f7e05d987a9b044a8e98c6b087f15a0bfc" },
    };
    for (cases) |case| {
        var digest: [64]u8 = undefined;
        const digest_length = core.hash_digest_length(case.algorithm);
        try testing.expectEqual(digest_length * 2, case.digest_hex.len);
        core.hash_once(case.algorithm, "abc", digest[0..digest_length]);
        try expect_hex(digest[0..digest_length], case.digest_hex);
    }
}

test "shake digests the empty string and squeezes a chosen length" {
    var digest128: [16]u8 = undefined;
    core.hash_once(.shake128, "", &digest128);
    try expect_hex(&digest128, "7f9c2ba4e88f827d616045507605853e");
    var digest256: [32]u8 = undefined;
    core.hash_once(.shake256, "", &digest256);
    try expect_hex(
        &digest256,
        "46b9dd2b0ba88d13233b3feb743eeb243fcd52ea62b81b82b50c27646ed5762f",
    );
    var long_digest: [32]u8 = undefined;
    core.hash_once(.shake128, "", &long_digest);
    try expect_hex(
        &long_digest,
        "7f9c2ba4e88f827d616045507605853ed73b8093f6efbc88eb1a6eacfa66ef26",
    );
    try testing.expectEqual(@as(u32, 16), core.hash_digest_length(.shake128));
    try testing.expectEqual(@as(u32, 32), core.hash_digest_length(.shake256));
}

test "ripemd160 matches the published vectors" {
    const cases = [_]struct {
        message: []const u8,
        digest_hex: []const u8,
    }{
        .{ .message = "", .digest_hex = "9c1185a5c5e9fc54612808977ee8f548b2258d31" },
        .{ .message = "a", .digest_hex = "0bdc9d2d256b3ee9daae347be6f4dc835a467ffe" },
        .{ .message = "abc", .digest_hex = "8eb208f7e05d987a9b044a8e98c6b087f15a0bfc" },
        .{
            .message = "message digest",
            .digest_hex = "5d0689ef49d2fae572b881b123a85ffa21595f36",
        },
        .{
            .message = "abcdefghijklmnopqrstuvwxyz",
            .digest_hex = "f71c27109c692c1b56bbdceb5b9d2865b3708dbc",
        },
        .{
            .message = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789",
            .digest_hex = "b0e20b6e3116640286ed3a87a5713079b21f5189",
        },
    };
    for (cases) |case| {
        var digest: [20]u8 = undefined;
        core.hash_once(.ripemd160, case.message, &digest);
        try expect_hex(&digest, case.digest_hex);
    }
}

test "a hasher takes split updates and copies fork the stream" {
    var hasher = core.Hasher.init(.sha256);
    hasher.update("a");
    var forked = hasher.copy();
    hasher.update("bc");
    forked.update("bd");
    var digest: [32]u8 = undefined;
    hasher.final(&digest);
    try expect_hex(
        &digest,
        "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
    );
    var forked_digest: [32]u8 = undefined;
    forked.final(&forked_digest);
    var expected: [32]u8 = undefined;
    core.hash_once(.sha256, "abd", &expected);
    try testing.expectEqualSlices(u8, &expected, &forked_digest);
}

test "hash names resolve through the aliases node accepts" {
    const cases = [_]struct {
        name: []const u8,
        algorithm: core.HashAlgorithm,
    }{
        .{ .name = "md5", .algorithm = .md5 },
        .{ .name = "MD5", .algorithm = .md5 },
        .{ .name = "md5WithRSAEncryption", .algorithm = .md5 },
        .{ .name = "sha1", .algorithm = .sha1 },
        .{ .name = "SHA-1", .algorithm = .sha1 },
        .{ .name = "ssl3-sha1", .algorithm = .sha1 },
        .{ .name = "RSA-SHA1", .algorithm = .sha1 },
        .{ .name = "sha224", .algorithm = .sha224 },
        .{ .name = "sha2-224", .algorithm = .sha224 },
        .{ .name = "sha256", .algorithm = .sha256 },
        .{ .name = "sha-256", .algorithm = .sha256 },
        .{ .name = "SHA2-256", .algorithm = .sha256 },
        .{ .name = "RSA-SHA256", .algorithm = .sha256 },
        .{ .name = "sha256WithRSAEncryption", .algorithm = .sha256 },
        .{ .name = "sha384", .algorithm = .sha384 },
        .{ .name = "sha512", .algorithm = .sha512 },
        .{ .name = "sha512WithRSAEncryption", .algorithm = .sha512 },
        .{ .name = "sha512-224", .algorithm = .sha512_224 },
        .{ .name = "sha-512/224", .algorithm = .sha512_224 },
        .{ .name = "RSA-SHA512/224", .algorithm = .sha512_224 },
        .{ .name = "sha512-256", .algorithm = .sha512_256 },
        .{ .name = "sha2-512/256", .algorithm = .sha512_256 },
        .{ .name = "sha3-224", .algorithm = .sha3_224 },
        .{ .name = "sha3-256", .algorithm = .sha3_256 },
        .{ .name = "RSA-SHA3-384", .algorithm = .sha3_384 },
        .{ .name = "id-rsassa-pkcs1-v1_5-with-sha3-512", .algorithm = .sha3_512 },
        .{ .name = "shake128", .algorithm = .shake128 },
        .{ .name = "shake-256", .algorithm = .shake256 },
        .{ .name = "blake2b512", .algorithm = .blake2b512 },
        .{ .name = "blake2b-512", .algorithm = .blake2b512 },
        .{ .name = "blake2s256", .algorithm = .blake2s256 },
        .{ .name = "blake2s-256", .algorithm = .blake2s256 },
        .{ .name = "ripemd160", .algorithm = .ripemd160 },
        .{ .name = "ripemd-160", .algorithm = .ripemd160 },
        .{ .name = "ripemd", .algorithm = .ripemd160 },
        .{ .name = "rmd160", .algorithm = .ripemd160 },
        .{ .name = "RSA-RIPEMD160", .algorithm = .ripemd160 },
        .{ .name = "ripemd160WithRSA", .algorithm = .ripemd160 },
    };
    for (cases) |case| {
        try testing.expectEqual(
            @as(?core.HashAlgorithm, case.algorithm),
            core.hash_algorithm_from_name(case.name),
        );
    }
    const unknown = [_][]const u8{
        "",
        "sm3",
        "keccak-256",
        "md5-sha1",
        "sha256-192",
        "sha512/256",
        "sha3_256",
        "blake2b",
        "not-a-hash",
    };
    for (unknown) |name| {
        try testing.expectEqual(
            @as(?core.HashAlgorithm, null),
            core.hash_algorithm_from_name(name),
        );
    }
}

test "digest and block lengths match the algorithms" {
    try testing.expectEqual(@as(u32, 16), core.hash_digest_length(.md5));
    try testing.expectEqual(@as(u32, 20), core.hash_digest_length(.sha1));
    try testing.expectEqual(@as(u32, 64), core.hash_digest_length(.sha512));
    try testing.expectEqual(@as(u32, 20), core.hash_digest_length(.ripemd160));
    try testing.expectEqual(@as(u32, 64), core.hash_block_length(.sha256));
    try testing.expectEqual(@as(u32, 128), core.hash_block_length(.sha512));
    try testing.expectEqual(@as(u32, 136), core.hash_block_length(.sha3_256));
    try testing.expectEqual(@as(u32, 168), core.hash_block_length(.shake128));
    try testing.expectEqual(@as(u32, 128), core.hash_block_length(.blake2b512));
    try testing.expectEqual(@as(u32, 64), core.hash_block_length(.blake2s256));
}

test "hmac matches the published vectors" {
    var mac: [32]u8 = undefined;
    core.hmac_once(
        .sha256,
        "key",
        "The quick brown fox jumps over the lazy dog",
        &mac,
    );
    try expect_hex(
        &mac,
        "f7bc83f430538424b13298e6aa6fb143ef4d59a14946175997479dbc2d1a3cd8",
    );
    var sha1_mac: [20]u8 = undefined;
    var hmac = core.Hmac.init(.sha1, "Jefe");
    hmac.update("what do ya ");
    hmac.update("want for nothing?");
    hmac.final(&sha1_mac);
    try expect_hex(&sha1_mac, "effcdf6ae5eb2fa2d27416d5f184df9c259a7c79");
    const long_key = [_]u8{0xaa} ** 131;
    core.hmac_once(
        .sha256,
        &long_key,
        "Test Using Larger Than Block-Size Key - Hash Key First",
        &mac,
    );
    try expect_hex(
        &mac,
        "60e431591ee0b67f0d8a26aacbf5b77f8e0bc6213728c5140546040f0ee37f54",
    );
}

test "pbkdf2 matches the published vectors" {
    var derived: [32]u8 = undefined;
    core.pbkdf2(.sha256, "password", "salt", 1, &derived);
    try expect_hex(
        &derived,
        "120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b",
    );
    core.pbkdf2(.sha256, "password", "salt", 4096, &derived);
    try expect_hex(
        &derived,
        "c5e478d59288c841aa530db6845c4c8d962893a001ce4e11a4963873aa98134a",
    );
    var long_derived: [25]u8 = undefined;
    core.pbkdf2(
        .sha1,
        "passwordPASSWORDpassword",
        "saltSALTsaltSALTsaltSALTsaltSALTsalt",
        4096,
        &long_derived,
    );
    try expect_hex(
        &long_derived,
        "3d2eec4fe41c849b80c8d83662c0e44a8b291a964cf2f07038",
    );
}

test "hkdf matches RFC 5869 test case 1" {
    var input_keying_material: [22]u8 = undefined;
    @memset(&input_keying_material, 0x0b);
    var salt: [13]u8 = undefined;
    _ = bytes_from_hex(&salt, "000102030405060708090a0b0c");
    var info: [10]u8 = undefined;
    _ = bytes_from_hex(&info, "f0f1f2f3f4f5f6f7f8f9");
    var derived: [42]u8 = undefined;
    core.hkdf(.sha256, &input_keying_material, &salt, &info, &derived);
    try expect_hex(
        &derived,
        "3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf" ++
            "34007208d5b887185865",
    );
    var empty_salt_derived: [32]u8 = undefined;
    var zero_salt_derived: [32]u8 = undefined;
    core.hkdf(.sha256, "input", "", "info", &empty_salt_derived);
    core.hkdf(.sha256, "input", &[_]u8{0} ** 32, "info", &zero_salt_derived);
    try testing.expectEqualSlices(u8, &zero_salt_derived, &empty_salt_derived);
}

test "scrypt matches the RFC 7914 vectors" {
    var derived: [64]u8 = undefined;
    try core.scrypt(testing.allocator, "", "", 16, 1, 1, &derived);
    try expect_hex(
        &derived,
        "77d6576238657b203b19ca42c18a0497f16b4844e3074ae8dfdffa3fede21442f" ++
            "cd0069ded0948f8326a753a0fc81f17e8d3e0fb2e0d3628cf35e20c38d18906",
    );
    try core.scrypt(testing.allocator, "password", "NaCl", 1024, 8, 16, &derived);
    try expect_hex(
        &derived,
        "fdbabe1c9d3472007856e7190d01e9fe7c6ad7cbc8237830e77376634b373162" ++
            "2eaf30d92e22a3886ff109279d9830dac727afb94a83ee6d8360cbdfa2cc0640",
    );
}

test "scrypt rejects parameters outside the ranges" {
    var derived: [32]u8 = undefined;
    try testing.expectError(
        error.InvalidParameters,
        core.scrypt(testing.allocator, "password", "salt", 1, 8, 1, &derived),
    );
    try testing.expectError(
        error.InvalidParameters,
        core.scrypt(testing.allocator, "password", "salt", 3, 8, 1, &derived),
    );
    try testing.expectError(
        error.InvalidParameters,
        core.scrypt(testing.allocator, "password", "salt", 16, 0, 1, &derived),
    );
    try testing.expectError(
        error.InvalidParameters,
        core.scrypt(testing.allocator, "password", "salt", 16, 8, 0, &derived),
    );
    try testing.expectError(
        error.InvalidParameters,
        core.scrypt(testing.allocator, "password", "salt", 1 << 30, 8, 1, &derived),
    );
}

//
// Runs scrypt with the allocator a checkAllAllocationFailures test passes,
// so every allocation failure point in scrypt is exercised.
//
fn scrypt_with_allocator(gpa: std.mem.Allocator) !void {
    var derived: [32]u8 = undefined;
    try core.scrypt(gpa, "password", "salt", 16, 1, 1, &derived);
}

test "scrypt frees its working memory at every allocation failure" {
    try testing.checkAllAllocationFailures(
        testing.allocator,
        scrypt_with_allocator,
        .{},
    );
}

test "aes blocks match the FIPS 197 examples at each key size" {
    var input: [16]u8 = undefined;
    _ = bytes_from_hex(&input, "00112233445566778899aabbccddeeff");
    const cases = [_]struct {
        bits: core.AesKeyBits,
        key_hex: []const u8,
        output_hex: []const u8,
    }{
        .{
            .bits = .bits128,
            .key_hex = "000102030405060708090a0b0c0d0e0f",
            .output_hex = "69c4e0d86a7b0430d8cdb78070b4c55a",
        },
        .{
            .bits = .bits192,
            .key_hex = "000102030405060708090a0b0c0d0e0f1011121314151617",
            .output_hex = "dda97ca4864cdfe06eaf70a0ec0d7191",
        },
        .{
            .bits = .bits256,
            .key_hex = "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f",
            .output_hex = "8ea2b7ca516745bfeafc49904b496089",
        },
    };
    for (cases) |case| {
        var key: [32]u8 = undefined;
        const key_bytes = bytes_from_hex(&key, case.key_hex);
        var encrypted: [16]u8 = undefined;
        core.aes_encrypt_block(case.bits, key_bytes, &input, &encrypted);
        try expect_hex(&encrypted, case.output_hex);
        var decrypted: [16]u8 = undefined;
        core.aes_decrypt_block(case.bits, key_bytes, &encrypted, &decrypted);
        try testing.expectEqualSlices(u8, &input, &decrypted);
        try testing.expectEqual(
            @as(u32, @intCast(key_bytes.len)),
            core.aes_key_length(case.bits),
        );
        try testing.expectEqual(
            @as(?core.AesKeyBits, case.bits),
            core.aes_key_bits_from_length(@intCast(key_bytes.len)),
        );
    }
    try testing.expectEqual(
        @as(?core.AesKeyBits, null),
        core.aes_key_bits_from_length(20),
    );
}

test "aes modes match the NIST SP 800-38A examples" {
    var key: [16]u8 = undefined;
    _ = bytes_from_hex(&key, "2b7e151628aed2a6abf7158809cf4f3c");
    var iv: [16]u8 = undefined;
    _ = bytes_from_hex(&iv, "000102030405060708090a0b0c0d0e0f");
    var message: [64]u8 = undefined;
    _ = bytes_from_hex(
        &message,
        "6bc1bee22e409f96e93d7e117393172a" ++
            "ae2d8a571e03ac9c9eb76fac45af8e51" ++
            "30c81c46a35ce411e5fbc1191a0a52ef" ++
            "f69f2445df4f9b17ad2b417be66c3710",
    );
    const cases = [_]struct {
        mode: core.CipherMode,
        iv_bytes: []const u8,
        output_hex: []const u8,
    }{
        .{
            .mode = .ecb,
            .iv_bytes = "",
            .output_hex = "3ad77bb40d7a3660a89ecaf32466ef97" ++
                "f5d3d58503b9699de785895a96fdbaaf" ++
                "43b1cd7f598ece23881b00e3ed030688" ++
                "7b0c785e27e8ad3f8223207104725dd4",
        },
        .{
            .mode = .cbc,
            .iv_bytes = &iv,
            .output_hex = "7649abac8119b246cee98e9b12e9197d" ++
                "5086cb9b507219ee95db113a917678b2" ++
                "73bed6b8e3c1743b7116e69e22229516" ++
                "3ff1caa1681fac09120eca307586e1a7",
        },
        .{
            .mode = .ctr,
            .iv_bytes = &iv,
            .output_hex = "3b3fd92eb72dad20333449f8e83cfb4a" ++
                "010c041999e03f36448624483e582d0e" ++
                "a62293cfa6df74535c354181168774df" ++
                "2d55a54706273c50d7b4f8a8cddc6ed7",
        },
        .{
            .mode = .cfb,
            .iv_bytes = &iv,
            .output_hex = "3b3fd92eb72dad20333449f8e83cfb4a" ++
                "c8a64537a0b3a93fcde3cdad9f1ce58b" ++
                "26751f67a3cbb140b1808cf187a4f4df" ++
                "c04b05357c5d1c0eeac4c66f9ff7f2e6",
        },
        .{
            .mode = .cfb8,
            .iv_bytes = &iv,
            .output_hex = "3b79424c9c0dd436bace9e0ed4586a4f" ++
                "32b9ded50ae3ba69d472e88267fb5052" ++
                "70cbad1e257691f7c47c5038297edda3" ++
                "2ff26d0ed19174096161ecc14086dd62",
        },
        .{
            .mode = .cfb1,
            .iv_bytes = &iv,
            .output_hex = "68b3a264f838f5f8c3101070d1ab4c2e" ++
                "22e7f950383a0b71ade4fad0095cb188" ++
                "a57972c3c1882615f7511411fbebf119" ++
                "3997069704fc1d1f27028434c99e60f4",
        },
        .{
            .mode = .ofb,
            .iv_bytes = &iv,
            .output_hex = "3b3fd92eb72dad20333449f8e83cfb4a" ++
                "7789508d16918f03f53c52dac54ed825" ++
                "9740051e9c5fecf64344f7a82260edcc" ++
                "304c6528f659c77866a510d9c1d6ae5e",
        },
    };
    for (cases) |case| {
        const encrypted = try run_cipher(
            true,
            case.mode,
            &key,
            case.iv_bytes,
            null,
            &message,
            7,
            16,
            null,
            false,
        );
        try expect_hex(run_output(&encrypted), case.output_hex);
        const decrypted = try run_cipher(
            false,
            case.mode,
            &key,
            case.iv_bytes,
            null,
            run_output(&encrypted),
            5,
            16,
            null,
            false,
        );
        try testing.expectEqualSlices(u8, &message, run_output(&decrypted));
    }
}

test "ecb and cbc padding round trips and rejects bad padding" {
    const key = [_]u8{0x2b} ** 24;
    const iv = [_]u8{0x07} ** 16;
    const message = "hello, padded world";
    const encrypted = try run_cipher(
        true,
        .cbc,
        &key,
        &iv,
        null,
        message,
        3,
        16,
        null,
        true,
    );
    try testing.expectEqual(@as(usize, 32), encrypted.output_length);
    const decrypted = try run_cipher(
        false,
        .cbc,
        &key,
        &iv,
        null,
        run_output(&encrypted),
        1,
        16,
        null,
        true,
    );
    try testing.expectEqualSlices(u8, message, run_output(&decrypted));
    var corrupted = encrypted.output;
    corrupted[encrypted.output_length - 1] ^= 0xff;
    try testing.expectError(
        error.InvalidPadding,
        run_cipher(
            false,
            .cbc,
            &key,
            &iv,
            null,
            corrupted[0..encrypted.output_length],
            16,
            16,
            null,
            true,
        ),
    );
    try testing.expectError(
        error.InvalidPadding,
        run_cipher(false, .ecb, &key, "", null, "short", 5, 16, null, true),
    );
    try testing.expectError(
        error.InvalidLength,
        run_cipher(true, .ecb, &key, "", null, "short", 5, 16, null, false),
    );
    const empty_encrypted = try run_cipher(
        true,
        .ecb,
        &key,
        "",
        null,
        "",
        1,
        16,
        null,
        true,
    );
    try testing.expectEqual(@as(usize, 16), empty_encrypted.output_length);
    const empty_decrypted = try run_cipher(
        false,
        .ecb,
        &key,
        "",
        null,
        run_output(&empty_encrypted),
        16,
        16,
        null,
        true,
    );
    try testing.expectEqual(@as(usize, 0), empty_decrypted.output_length);
}

test "aes-gcm matches the NIST examples and verifies its tag" {
    const zero_key = [_]u8{0} ** 16;
    const zero_iv = [_]u8{0} ** 12;
    const empty_run = try run_cipher(
        true,
        .gcm,
        &zero_key,
        &zero_iv,
        null,
        "",
        1,
        16,
        null,
        true,
    );
    try testing.expectEqual(@as(usize, 0), empty_run.output_length);
    try expect_hex(&empty_run.tag, "58e2fccefa7e3061367f1d57a4e7455a");
    const zero_message = [_]u8{0} ** 16;
    const block_run = try run_cipher(
        true,
        .gcm,
        &zero_key,
        &zero_iv,
        null,
        &zero_message,
        5,
        16,
        null,
        true,
    );
    try expect_hex(run_output(&block_run), "0388dace60b6a392f328c2b971b2fe78");
    try expect_hex(&block_run.tag, "ab6e47d42cec13bdf53a67b21257bddf");
    const decrypted = try run_cipher(
        false,
        .gcm,
        &zero_key,
        &zero_iv,
        null,
        run_output(&block_run),
        3,
        16,
        &block_run.tag,
        true,
    );
    try testing.expectEqualSlices(u8, &zero_message, run_output(&decrypted));
    var wrong_tag = block_run.tag;
    wrong_tag[0] ^= 1;
    try testing.expectError(
        error.AuthenticationFailed,
        run_cipher(
            false,
            .gcm,
            &zero_key,
            &zero_iv,
            null,
            run_output(&block_run),
            16,
            16,
            &wrong_tag,
            true,
        ),
    );
}

test "aes-256-gcm with associated data matches the NIST example" {
    var key: [32]u8 = undefined;
    _ = bytes_from_hex(
        &key,
        "feffe9928665731c6d6a8f9467308308feffe9928665731c6d6a8f9467308308",
    );
    var iv: [12]u8 = undefined;
    _ = bytes_from_hex(&iv, "cafebabefacedbaddecaf888");
    var aad: [20]u8 = undefined;
    _ = bytes_from_hex(&aad, "feedfacedeadbeeffeedfacedeadbeefabaddad2");
    var message: [60]u8 = undefined;
    _ = bytes_from_hex(
        &message,
        "d9313225f88406e5a55909c5aff5269a86a7a9531534f7da2e4c303d8a318a72" ++
            "1c3c0c95956809532fcf0e2449a6b525b16aedf5aa0de657ba637b39",
    );
    const encrypted = try run_cipher(
        true,
        .gcm,
        &key,
        &iv,
        &aad,
        &message,
        13,
        16,
        null,
        true,
    );
    try expect_hex(
        run_output(&encrypted),
        "522dc1f099567d07f47f37a32a84427d643a8cdcbfe5c0c97598a2bd2555d1aa" ++
            "8cb08e48590dbb3da7b08b1056828838c5f61e6393ba7a0abcc9f662",
    );
    try expect_hex(&encrypted.tag, "76fc6ece0f4e1768cddf8853bb2d551b");
    const decrypted = try run_cipher(
        false,
        .gcm,
        &key,
        &iv,
        &aad,
        run_output(&encrypted),
        7,
        16,
        &encrypted.tag,
        true,
    );
    try testing.expectEqualSlices(u8, &message, run_output(&decrypted));
}

test "aes-gcm takes other iv lengths, key sizes and tag lengths" {
    const zero_key = [_]u8{0} ** 16;
    const short_iv = [_]u8{0} ** 8;
    const short_iv_run = try run_cipher(
        true,
        .gcm,
        &zero_key,
        &short_iv,
        null,
        "hi",
        1,
        16,
        null,
        true,
    );
    try expect_hex(run_output(&short_iv_run), "1519");
    try expect_hex(&short_iv_run.tag, "2c96f361bdb4516ead505ed8bfbf51ad");
    const key192 = [_]u8{0} ** 24;
    const iv12 = [_]u8{0} ** 12;
    const run192 = try run_cipher(
        true,
        .gcm,
        &key192,
        &iv12,
        null,
        "hi",
        2,
        16,
        null,
        true,
    );
    try expect_hex(run_output(&run192), "f08e");
    try expect_hex(&run192.tag, "5a87c79d16dacb37ec1fd7d93b20e525");
    const short_tag_run = try run_cipher(
        true,
        .gcm,
        &zero_key,
        &iv12,
        "aad",
        "message",
        3,
        8,
        null,
        true,
    );
    const decrypted = try run_cipher(
        false,
        .gcm,
        &zero_key,
        &iv12,
        "aad",
        run_output(&short_tag_run),
        2,
        8,
        short_tag_run.tag[0..8],
        true,
    );
    try testing.expectEqualSlices(u8, "message", run_output(&decrypted));
    try testing.expect(core.cipher_tag_length_is_valid(.gcm, 4));
    try testing.expect(!core.cipher_tag_length_is_valid(.gcm, 5));
    try testing.expect(!core.cipher_tag_length_is_valid(.gcm, 17));
}

test "aes-ccm matches the RFC 3610 packet vector" {
    var key: [16]u8 = undefined;
    _ = bytes_from_hex(&key, "c0c1c2c3c4c5c6c7c8c9cacbcccdcecf");
    var iv: [13]u8 = undefined;
    _ = bytes_from_hex(&iv, "00000003020100a0a1a2a3a4a5");
    var aad: [8]u8 = undefined;
    _ = bytes_from_hex(&aad, "0001020304050607");
    var message: [23]u8 = undefined;
    _ = bytes_from_hex(&message, "08090a0b0c0d0e0f101112131415161718191a1b1c1d1e");
    const encrypted = try run_cipher(
        true,
        .ccm,
        &key,
        &iv,
        &aad,
        &message,
        4,
        8,
        null,
        true,
    );
    try expect_hex(
        run_output(&encrypted),
        "588c979a61c663d2f066d0c2c0f989806d5f6b61dac384",
    );
    try expect_hex(encrypted.tag[0..8], "17e8d12cfdf926e0");
    const decrypted = try run_cipher(
        false,
        .ccm,
        &key,
        &iv,
        &aad,
        run_output(&encrypted),
        6,
        8,
        encrypted.tag[0..8],
        true,
    );
    try testing.expectEqualSlices(u8, &message, run_output(&decrypted));
    var wrong_tag = encrypted.tag;
    wrong_tag[7] ^= 1;
    try testing.expectError(
        error.AuthenticationFailed,
        run_cipher(
            false,
            .ccm,
            &key,
            &iv,
            &aad,
            run_output(&encrypted),
            23,
            8,
            wrong_tag[0..8],
            true,
        ),
    );
}

test "aes-ccm round trips without associated data at other sizes" {
    const key = [_]u8{0x11} ** 32;
    const iv = [_]u8{0x22} ** 7;
    const message = "ccm message of some length, split across chunks";
    const encrypted = try run_cipher(
        true,
        .ccm,
        &key,
        &iv,
        null,
        message,
        9,
        4,
        null,
        true,
    );
    const decrypted = try run_cipher(
        false,
        .ccm,
        &key,
        &iv,
        null,
        run_output(&encrypted),
        11,
        4,
        encrypted.tag[0..4],
        true,
    );
    try testing.expectEqualSlices(u8, message, run_output(&decrypted));
    try testing.expect(core.cipher_tag_length_is_valid(.ccm, 6));
    try testing.expect(!core.cipher_tag_length_is_valid(.ccm, 5));
    try testing.expect(!core.cipher_tag_length_is_valid(.ccm, 2));
}

//
// Runs an AES-CCM encryption with the allocator a checkAllAllocationFailures
// test passes, so every allocation failure point in the CCM buffering is
// exercised and the buffers are freed on each path.
//
fn ccm_with_allocator(gpa: std.mem.Allocator) !void {
    var cipher = try core.Cipher.init_encrypt(
        .ccm,
        &[_]u8{0x33} ** 16,
        &[_]u8{0x44} ** 12,
        gpa,
    );
    defer cipher.deinit();
    cipher.set_aad("associated data");
    var out: [128]u8 = undefined;
    _ = cipher.update("a message that CCM buffers whole", &out);
    _ = try cipher.final(&out);
}

test "aes-ccm frees its buffers at every allocation failure" {
    try testing.checkAllAllocationFailures(
        testing.allocator,
        ccm_with_allocator,
        .{},
    );
}

test "aes-ccm checks a declared plaintext length" {
    var cipher = try core.Cipher.init_encrypt(
        .ccm,
        &[_]u8{0x55} ** 16,
        &[_]u8{0x66} ** 12,
        testing.allocator,
    );
    defer cipher.deinit();
    cipher.set_plaintext_length(10);
    cipher.set_aad("aad");
    var out: [64]u8 = undefined;
    _ = cipher.update("short", &out);
    try testing.expectError(error.InvalidLength, cipher.final(&out));
}

test "chacha20-poly1305 matches the RFC 8439 example" {
    var key: [32]u8 = undefined;
    _ = bytes_from_hex(
        &key,
        "808182838485868788898a8b8c8d8e8f909192939495969798999a9b9c9d9e9f",
    );
    var iv: [12]u8 = undefined;
    _ = bytes_from_hex(&iv, "070000004041424344454647");
    var aad: [12]u8 = undefined;
    _ = bytes_from_hex(&aad, "50515253c0c1c2c3c4c5c6c7");
    const message = "Ladies and Gentlemen of the class of '99: If I could " ++
        "offer you only one tip for the future, sunscreen would be it.";
    const encrypted = try run_cipher(
        true,
        .chacha20_poly1305,
        &key,
        &iv,
        &aad,
        message,
        17,
        16,
        null,
        true,
    );
    try expect_hex(
        run_output(&encrypted),
        "d31a8d34648e60db7b86afbc53ef7ec2a4aded51296e08fea9e2b5a736ee62d" ++
            "63dbea45e8ca9671282fafb69da92728b1a71de0a9e060b2905d6a5b67ecd3b" ++
            "3692ddbd7f2d778b8c9803aee328091b58fab324e4fad675945585808b4831d" ++
            "7bc3ff4def08e4b7a9de576d26586cec64b6116",
    );
    try expect_hex(&encrypted.tag, "1ae10b594f09e26a7e902ecbd0600691");
    const decrypted = try run_cipher(
        false,
        .chacha20_poly1305,
        &key,
        &iv,
        &aad,
        run_output(&encrypted),
        9,
        16,
        &encrypted.tag,
        true,
    );
    try testing.expectEqualSlices(u8, message, run_output(&decrypted));
    var wrong_tag = encrypted.tag;
    wrong_tag[15] ^= 1;
    try testing.expectError(
        error.AuthenticationFailed,
        run_cipher(
            false,
            .chacha20_poly1305,
            &key,
            &iv,
            &aad,
            run_output(&encrypted),
            64,
            16,
            &wrong_tag,
            true,
        ),
    );
}

test "raw chacha20 matches the RFC 8439 block example" {
    var key: [32]u8 = undefined;
    _ = bytes_from_hex(
        &key,
        "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f",
    );
    var iv: [16]u8 = undefined;
    _ = bytes_from_hex(&iv, "01000000000000090000004a00000000");
    const zeroes = [_]u8{0} ** 64;
    const encrypted = try run_cipher(
        true,
        .chacha20,
        &key,
        &iv,
        null,
        &zeroes,
        13,
        16,
        null,
        true,
    );
    try expect_hex(
        run_output(&encrypted),
        "10f1e7e4d13b5915500fdd1fa32071c4c7d1f4c733c068030422aa9ac3d46c4e" ++
            "d2826446079faa0914c2d705d98b02a2b5129cd1de164eb9cbd083e8a2503c4e",
    );
    const decrypted = try run_cipher(
        false,
        .chacha20,
        &key,
        &iv,
        null,
        run_output(&encrypted),
        64,
        16,
        null,
        true,
    );
    try testing.expectEqualSlices(u8, &zeroes, run_output(&decrypted));
}

test "cipher init rejects key and initial vector lengths the mode forbids" {
    const gpa = testing.allocator;
    try testing.expectError(
        error.InvalidKeyLength,
        core.Cipher.init_encrypt(.cbc, &[_]u8{0} ** 20, &[_]u8{0} ** 16, gpa),
    );
    try testing.expectError(
        error.InvalidIvLength,
        core.Cipher.init_encrypt(.ecb, &[_]u8{0} ** 16, &[_]u8{0} ** 16, gpa),
    );
    try testing.expectError(
        error.InvalidIvLength,
        core.Cipher.init_encrypt(.ctr, &[_]u8{0} ** 16, &[_]u8{0} ** 8, gpa),
    );
    try testing.expectError(
        error.InvalidIvLength,
        core.Cipher.init_encrypt(.ccm, &[_]u8{0} ** 16, &[_]u8{0} ** 14, gpa),
    );
    try testing.expectError(
        error.InvalidIvLength,
        core.Cipher.init_encrypt(.gcm, &[_]u8{0} ** 16, "", gpa),
    );
    try testing.expectError(
        error.InvalidKeyLength,
        core.Cipher.init_encrypt(.chacha20, &[_]u8{0} ** 16, &[_]u8{0} ** 16, gpa),
    );
    try testing.expectError(
        error.InvalidIvLength,
        core.Cipher.init_decrypt(
            .chacha20_poly1305,
            &[_]u8{0} ** 32,
            &[_]u8{0} ** 16,
            gpa,
        ),
    );
    var cipher = try core.Cipher.init_encrypt(
        .ccm,
        &[_]u8{0} ** 16,
        &[_]u8{0} ** 12,
        gpa,
    );
    defer cipher.deinit();
    try testing.expectError(error.InvalidTagLength, cipher.set_tag_length(5));
    try cipher.set_tag_length(6);
    try testing.expectEqual(@as(u32, 6), cipher.tag_length);
}

test "timing safe equality compares contents and lengths" {
    try testing.expect(core.timing_safe_equal("secret", "secret"));
    try testing.expect(core.timing_safe_equal("", ""));
    try testing.expect(!core.timing_safe_equal("secret", "secreu"));
    try testing.expect(!core.timing_safe_equal("secret", "secrets"));
    try testing.expect(!core.timing_safe_equal("secrets", "secret"));
}

test "uuid formatting sets the version and variant bits" {
    var bytes: [16]u8 = undefined;
    for (&bytes, 0..) |*byte, index| {
        byte.* = @intCast(index);
    }
    var out: [36]u8 = undefined;
    core.format_uuid(&bytes, &out);
    try testing.expectEqualStrings(
        "00010203-0405-4607-8809-0a0b0c0d0e0f",
        &out,
    );
    core.format_uuid_v7(1700000000000, &bytes, &out);
    try testing.expectEqualStrings(
        "018bcfe5-6800-7607-8809-0a0b0c0d0e0f",
        &out,
    );
    core.format_uuid_v7(0, &[_]u8{0xff} ** 16, &out);
    try testing.expectEqualStrings(
        "00000000-0000-7fff-bfff-ffffffffffff",
        &out,
    );
}

//
// Counts the draws the deterministic random mock below has served, so a test
// can check both the rejection path and that a range of one draws no bytes.
// A file-scope counter is the only channel a fill function with no context
// parameter offers the test.
//
var random_mock_draws: u32 = 0;

//
// Fills bytes with a fixed sequence per draw: the first draw is all ones, so
// a masked candidate for a small range lands at or above the range and
// random_int_below rejects it; later draws hold the value seven in the first
// byte and zeros elsewhere.
//
fn random_mock_fill(bytes: []u8) void {
    random_mock_draws += 1;
    if (random_mock_draws == 1) {
        @memset(bytes, 0xff);
    } else {
        @memset(bytes, 0);
        bytes[0] = 7;
    }
}

test "random int below rejects out-of-range draws and draws none for one" {
    random_mock_draws = 0;
    try testing.expectEqual(@as(u64, 0), core.random_int_below(1, random_mock_fill));
    try testing.expectEqual(@as(u32, 0), random_mock_draws);
    try testing.expectEqual(@as(u64, 7), core.random_int_below(10, random_mock_fill));
    try testing.expectEqual(@as(u32, 2), random_mock_draws);
    random_mock_draws = 1;
    try testing.expectEqual(
        @as(u64, 7),
        core.random_int_below(1 << 63, random_mock_fill),
    );
    try testing.expectEqual(@as(u32, 2), random_mock_draws);
}

test "aes-ccm encodes a long associated data length as node does" {
    const aad = try testing.allocator.alloc(u8, 70000);
    defer testing.allocator.free(aad);
    for (aad, 0..) |*byte, index| {
        byte.* = @intCast(index % 251);
    }
    var key: [16]u8 = undefined;
    for (&key, 0..) |*byte, index| {
        byte.* = @intCast(index);
    }
    const iv = [_]u8{0} ** 12;
    const encrypted = try run_cipher(
        true,
        .ccm,
        &key,
        &iv,
        aad,
        "hello ccm",
        4,
        16,
        null,
        true,
    );
    try expect_hex(run_output(&encrypted), "1cd8b9872893a6173e");
    try expect_hex(&encrypted.tag, "5521528fe94cb6f29cd2be16192ce25c");
    const key192 = [_]u8{0} ** 24;
    const iv11 = [_]u8{0} ** 11;
    const run192 = try run_cipher(
        true,
        .ccm,
        &key192,
        &iv11,
        "aad",
        "hello",
        2,
        12,
        null,
        true,
    );
    try expect_hex(run_output(&run192), "858cb8b8ac");
    try expect_hex(run192.tag[0..12], "aa4f108f5a91acc6ebb6acd9");
}

test "aes-gcm takes a sixty byte initial vector as node does" {
    const key = [_]u8{0} ** 16;
    const iv = [_]u8{0} ** 60;
    const encrypted = try run_cipher(
        true,
        .gcm,
        &key,
        &iv,
        null,
        "hi",
        1,
        16,
        null,
        true,
    );
    try expect_hex(run_output(&encrypted), "89e5");
    try expect_hex(&encrypted.tag, "b8669b7eec5579d748b39534112e57ab");
}

test "chacha20-poly1305 truncates its tag as node does" {
    const key = [_]u8{0} ** 32;
    const iv = [_]u8{0} ** 12;
    const encrypted = try run_cipher(
        true,
        .chacha20_poly1305,
        &key,
        &iv,
        null,
        "hi",
        2,
        8,
        null,
        true,
    );
    try expect_hex(run_output(&encrypted), "f76e");
    try expect_hex(encrypted.tag[0..8], "56f7749344f44b6a");
    const decrypted = try run_cipher(
        false,
        .chacha20_poly1305,
        &key,
        &iv,
        null,
        run_output(&encrypted),
        1,
        8,
        encrypted.tag[0..8],
        true,
    );
    try testing.expectEqualSlices(u8, "hi", run_output(&decrypted));
}

test "every aes mode round trips at 192-bit and 256-bit key sizes" {
    const modes = [_]core.CipherMode{
        .ecb, .cbc, .ctr, .cfb, .cfb8, .cfb1, .ofb, .gcm, .ccm,
    };
    const message = "a message long enough to cross several blocks!!";
    for ([_]u32{ 24, 32 }) |key_length| {
        var key: [32]u8 = undefined;
        for (&key, 0..) |*byte, index| {
            byte.* = @intCast(index * 7 + key_length);
        }
        for (modes) |mode| {
            var iv: [16]u8 = undefined;
            for (&iv, 0..) |*byte, index| {
                byte.* = @intCast(index * 3 + 1);
            }
            var iv_slice: []const u8 = &iv;
            if (mode == .ecb) {
                iv_slice = "";
            }
            if (mode == .gcm or mode == .ccm) {
                iv_slice = iv[0..12];
            }
            const encrypted = try run_cipher(
                true,
                mode,
                key[0..key_length],
                iv_slice,
                "associated",
                message,
                6,
                16,
                null,
                true,
            );
            var expected_tag: ?[]const u8 = null;
            if (core.cipher_mode_is_aead(mode)) {
                expected_tag = &encrypted.tag;
            }
            const decrypted = try run_cipher(
                false,
                mode,
                key[0..key_length],
                iv_slice,
                "associated",
                run_output(&encrypted),
                8,
                16,
                expected_tag,
                true,
            );
            try testing.expectEqualSlices(u8, message, run_output(&decrypted));
        }
    }
}

test "update transforms in place when input and output share an address" {
    var buffer = [_]u8{0} ** 128;
    const message = "in-place message for gcm and ccm";
    @memcpy(buffer[0..message.len], message);
    var cipher = try core.Cipher.init_encrypt(
        .gcm,
        &[_]u8{0x09} ** 16,
        &[_]u8{0x08} ** 12,
        testing.allocator,
    );
    defer cipher.deinit();
    cipher.set_aad("aad");
    const written = cipher.update(buffer[0..message.len], &buffer);
    try testing.expectEqual(message.len, written);
    var final_out: [32]u8 = undefined;
    _ = try cipher.final(&final_out);
    const tag = cipher.auth_tag();
    var decipher = try core.Cipher.init_decrypt(
        .gcm,
        &[_]u8{0x09} ** 16,
        &[_]u8{0x08} ** 12,
        testing.allocator,
    );
    defer decipher.deinit();
    decipher.set_aad("aad");
    decipher.set_auth_tag(&tag);
    _ = decipher.update(buffer[0..message.len], &buffer);
    _ = try decipher.final(&final_out);
    try testing.expectEqualSlices(u8, message, buffer[0..message.len]);
}
